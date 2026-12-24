#!/usr/bin/env python3
"""Prepare a local, Steam-free rule bundle from the installed modding kit.

The bundled Lua scripts are the user's original installed files. Graphics,
levels, audio and the game executable are not needed by the simulation runtime.
"""
import argparse
import csv
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import sys


def load_yaml():
    try:
        import yaml
    except ModuleNotFoundError:
        for candidate in sorted(Path('/nix/store').glob('*-python3.*-pyyaml-*/lib/python*/site-packages')):
            if (candidate / 'yaml').is_dir():
                sys.path.append(str(candidate))
                break
        import yaml
    return yaml


def lua(value):
    if value is None:
        return 'nil'
    if isinstance(value, bool):
        return 'true' if value else 'false'
    if isinstance(value, (int, float)):
        return repr(value)
    if isinstance(value, str):
        return json.dumps(value, ensure_ascii=False)
    if isinstance(value, list):
        return '{' + ','.join(lua(x) for x in value) + '}'
    if isinstance(value, dict):
        return '{' + ','.join(f'[{lua(k)}]={lua(v)}' for k, v in sorted(value.items(), key=lambda item: str(item[0]))) + '}'
    raise TypeError(type(value))


def game_build(root):
    path = root.parent.parent / 'appmanifest_1346020.acf'
    if path.is_file():
        match = re.search(r'"buildid"\s+"(\d+)"', path.read_text())
        if match:
            return match.group(1)
    return 'unknown'


def collect_rules(root):
    yaml = load_yaml()
    original = root / 'modpacker_bin/original_assets'
    config = original / 'config/gameplay'

    def read(path):
        return yaml.safe_load(path.read_text()) or {}

    classes, weapons = {}, {}
    # Only computational fields are retained. Faction art and localization
    # definitions have no bearing on the state-transition model.
    class_fields = '''id cost resourceCost movement moveRange damageMultiplier aiPriority
        weapons verbs tags passiveMultiplier sightRange canSeeOverTerrain isCommander grooveId
        miniGrooveId grooveChargeConfig isStructure canReinforce canBeReinforced canBeCaptured
        isNeutraliseable garrisonUnit income regeneration recruitTags isRecruitable maxHealth
        isHQ isAttackable isHidden isSpawnable aliasId critConditionId transportTags loadCapacity
        cargoSpace canAttack canBeActivated verbCostMultiplier recruitingCostMultiplier
        reinforceMultiplier maxGroove damageTakenPercent isDamagingParentUnit canBeAttacked
        canBeAttackedFromDistance unitClassModifiers deathVerbId turnStartVerb ignoresObstacles
        damageParentUnit treatAsNeutralObstacle appearsInLists'''.split()
    weapon_fields = '''id rangeMin rangeMax canMoveAndAttack baseDamage tagDamageOverwrite
        canCounterAttack canAttackAir canAttackSubmerged terrainExclusion directionality
        horizontalAndVerticalOnly horizontalAndVerticalExtraWidth blockedByEnemies
        unitIdWhenAttacking'''.split()
    for group in ('units', 'structures'):
        for path in sorted((config / group).rglob('*.yaml')):
            data = read(path)
            for definition in data.get('unitClasses', []):
                classes[definition['id']] = {k: definition[k] for k in class_fields if k in definition}
            for definition in data.get('weapons', []):
                weapons[definition['id']] = {k: definition[k] for k in weapon_fields if k in definition}
    terrain_fields = ('id', 'defenceBonus', 'movementCost', 'movementGroupType', 'sightBonus',
                      'visionBlocking', 'fowCover', 'cantStop', 'biomeMovementCosts')
    terrains = {t['id']: {k: t[k] for k in terrain_fields if k in t} for t in read(config / 'terrains.yaml')['terrains']}
    weather_ids = {w['id']: True for w in read(config / 'weather.yaml')['weather']}
    grooves = {g['id']: {k: g[k] for k in ('id', 'grooveCostTier1', 'grooveCostTier2', 'verb') if k in g}
               for g in read(config / 'grooves.yaml')['grooves']}
    verbs = {v['id']: {k: v[k] for k in ('id', 'scriptName', 'preExecute', 'targetted', 'directTarget', 'isBasicAttack', 'hasResourceCost') if k in v}
             for v in read(config / 'verbs.yaml')['verbs']}
    charge = {g['id']: g.get('chargeBy', {}) for g in read(config / 'groove_charge_configs.yaml')['groove_charge_configs']}
    modifiers, items = {}, {}
    item_fields = ('id', 'cost', 'crystalCost', 'isConsumable', 'isLiability', 'unitClassModifierId', 'unitTypeRestriction')
    for path in [config / 'unit_class_modifiers.yaml', *sorted((config / 'items').rglob('*.yaml'))]:
        data = read(path)
        for modifier in data.get('unitClassModifiers', []):
            modifiers[modifier['id']] = modifier
        for item in data.get('items', []):
            items[item['id']] = {key: item[key] for key in item_fields if key in item}
    with (original / 'matrix/damage_matrix.csv').open(newline='') as stream:
        reader = csv.reader(stream)
        columns = next(reader)[1:]
        damage = {row[0]: {key: float(val) for key, val in zip(columns, row[1:]) if key and val.strip()}
                  for row in reader if row and row[0].strip()}
    return {'build': game_build(root), 'classes': classes, 'weapons': weapons, 'terrains': terrains,
            'grooves': grooves, 'verbs': verbs, 'charge': charge, 'damage': damage, 'modifiers': modifiers,
            'items': items, 'weatherIds': weather_ids}


def calibrate_modifiers(rules, trace_paths):
    """Infer additive weapon-domain changes from unmodified and modified queries."""
    baseline = {}
    observations = []
    for path in trace_paths:
        with path.open() as stream:
            for line in stream:
                state = json.loads(line)['state']
                if state.get('gameBuild', rules['build']) != rules['build']:
                    raise ValueError(f'{path} contains observations from a different game build')
                units = {str(unit['id']): unit for unit in state['units']}
                modifiers = state.get('classModifiers', {})
                if modifiers == []:
                    modifiers = {}
                if not isinstance(modifiers, dict):
                    raise ValueError(f'{path} contains an invalid class modifier map')
                for key, damage in state.get('weaponDamage', {}).items():
                    attacker_id, weapon_id, defender_id = key.split('/')
                    attacker = units[attacker_id]
                    defender = units[defender_id]
                    attacker_class = attacker['garrisonClassId'] or attacker['unitClassId']
                    defender_class = defender['unitClassId']
                    if modifiers.get(defender_id):
                        continue
                    identity = (attacker_class, weapon_id, defender_class)
                    stack = modifiers.get(attacker_id, [])
                    if not stack:
                        low, high = baseline.get(identity, (damage, damage))
                        baseline[identity] = min(low, damage), max(high, damage)
                        continue
                    if len(stack) != 1:
                        continue
                    modifier = rules['modifiers'].get(stack[0], {})
                    native_class = state['classes'][defender_class]
                    domain = ('buildings' if native_class['isStructure'] else
                              'air' if native_class['inAir'] else 'water' if native_class['inWater'] else 'land')
                    if domain not in modifier.get('baseDamage', {}):
                        continue
                    if any(modifier.get('tagDamage', {}).get(tag) for tag in native_class['tags']):
                        continue
                    observations.append((stack[0], domain, identity, damage))

    inferred = {}
    for modifier_id, domain, identity, damage in observations:
        low, high = baseline.get(identity, (0, 0))
        if low <= 0 or high - low > 1e-6:
            continue
        attacker_class, weapon_id, _ = identity
        weapon = rules['weapons'][weapon_id]
        base_damage = weapon.get('baseDamage', {})
        for ref in rules['classes'][attacker_class].get('weapons', []):
            if isinstance(ref, dict) and ref['id'] == weapon_id:
                base_damage = ref.get('baseDamage', base_damage)
        base = base_damage.get(domain, 0)
        if base > 0:
            value = round(base * (damage / low - 1), 5)
            inferred.setdefault((modifier_id, domain), []).append(value)

    changes = []
    for (modifier_id, domain), values in sorted(inferred.items()):
        if max(values) - min(values) > 1e-5:
            raise ValueError(f'Conflicting native modifier observations for {modifier_id}/{domain}')
        value = round(sum(values) / len(values), 5)
        previous = rules['modifiers'][modifier_id]['baseDamage'][domain]
        rules['modifiers'][modifier_id]['baseDamage'][domain] = value
        changes.append({'modifier': modifier_id, 'domain': domain, 'configured': previous,
                        'observed': value, 'samples': len(values)})
    return changes


def export(root, output, catalog_path=None, trace_paths=()):
    rules = collect_rules(root)
    original = root / 'modpacker_bin/original_assets'
    metadata = None
    if catalog_path:
        catalog = json.loads(catalog_path.read_text())
        if catalog['build'] != rules['build']:
            raise ValueError('Native metadata was captured from a different game build.')
        if set(catalog['classes']) != set(rules['classes']) or set(catalog['grooves']) != set(rules['grooves']):
            raise ValueError('Native metadata does not cover the exported classes and grooves.')
        metadata = {key: catalog[key] for key in ('build', 'classes', 'grooves', 'terrains')}
        if 'items' in catalog:
            metadata['items'] = catalog['items']
    calibration = calibrate_modifiers(rules, trace_paths)
    if output.exists() and any(output.iterdir()):
        raise ValueError(f'{output} is not empty. Choose a fresh directory for this rule bundle.')
    output.mkdir(parents=True, exist_ok=True)
    (output / 'rules.lua').write_text('return ' + lua(rules) + '\n')
    shutil.copytree(original / 'lua', output / 'lua')
    if metadata:
        # Only the build-level native query results belong in the rule bundle.
        # The trace's map-specific observations stay with the captured state.
        (output / 'catalog.json').write_text(json.dumps(metadata, separators=(',', ':')) + '\n')
    if (original / 'license.txt').is_file():
        shutil.copyfile(original / 'license.txt', output / 'license.txt')
    hashes = {str(path.relative_to(output)): hashlib.sha256(path.read_bytes()).hexdigest()
              for path in sorted(output.rglob('*')) if path.is_file()}
    (output / 'manifest.json').write_text(json.dumps({'game_build': rules['build'], 'files': hashes,
        'modifier_calibration': calibration,
        'reference_traces': {path.name: hashlib.sha256(path.read_bytes()).hexdigest() for path in trace_paths}}, indent=2) + '\n')
    print(f'Exported rules for {len(rules["classes"])} classes, {len(rules["weapons"])} weapons, '
          f'{len(rules["terrains"])} terrain types, {len(rules["verbs"])} verbs and {len(rules["items"])} items to {output}')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    steam = Path(os.environ.get('STEAM_ROOT', Path.home() / '.local/share/Steam'))
    parser.add_argument('output', type=Path)
    parser.add_argument('--game-root', type=Path, default=Path(os.environ.get('WARGROOVE_ROOT', steam / 'steamapps/common/Wargroove 2')))
    parser.add_argument('--catalog', type=Path, help='Native class, weapon and groove metadata captured by the tracing mod')
    parser.add_argument('--trace', type=Path, action='append', default=[],
                        help='Same-build extracted observations for calibrating native modifier damage (repeatable)')
    args = parser.parse_args()
    try:
        export(args.game_root, args.output, args.catalog, args.trace)
    except (OSError, ValueError, KeyError) as error:
        sys.exit(str(error))
