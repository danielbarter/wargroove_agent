#!/usr/bin/env python3
"""Freeze named strategies and stage/publish selectable agent rosters."""
import argparse
import base64
from datetime import datetime, timezone
import hashlib
import json
import os
from pathlib import Path
import re
import shlex
import shutil
import subprocess
import sys
import tarfile
import tempfile

REPO = Path(__file__).resolve().parents[1]
AGENTS = Path(os.environ.get('WARGROOVE_AGENTS_DIR', REPO / 'agents'))
RELEASES = Path(os.environ.get('WARGROOVE_RELEASES_DIR', REPO / 'releases'))
MOD = REPO / 'schnitty_ai'


def steam_game():
    steam = Path(os.environ.get('STEAM_ROOT', Path.home() / '.local/share/Steam'))
    return Path(os.environ.get('WARGROOVE_ROOT', steam / 'steamapps/common/Wargroove 2'))


def slug(name):
    if not re.fullmatch(r'[A-Za-z0-9][A-Za-z0-9 _-]{0,39}', name):
        raise ValueError('Choose a name of 1–40 letters, numbers, spaces, hyphens or underscores.')
    key = re.sub(r'[^a-z0-9]+', '_', name.lower()).strip('_')
    if key in {'builtin', 'built_in', 'all', 'latest'}:
        raise ValueError(f'{name!r} is reserved.')
    return key


def now():
    return datetime.now(timezone.utc).isoformat(timespec='seconds')


def digest(path):
    return hashlib.sha256(path.read_bytes()).hexdigest()


def git_revision():
    result = subprocess.run(['git', 'rev-parse', 'HEAD'], cwd=REPO, capture_output=True, text=True)
    return result.stdout.strip() if result.returncode == 0 else None


def game_build(game):
    manifest = game.parent.parent / 'appmanifest_1346020.acf'
    if manifest.is_file():
        match = re.search(r'"buildid"\s+"([0-9]+)"', manifest.read_text())
        if match:
            return match.group(1)
    return None


def write_json(path, data):
    path.write_text(json.dumps(data, indent=2) + '\n')


def load_agent(key):
    directory = AGENTS / key
    if not (directory / 'agent.json').is_file():
        raise ValueError(f'Unknown agent {key!r}. Run tools/agents.py list to see saved names.')
    metadata = json.loads((directory / 'agent.json').read_text())
    files = {str(file.relative_to(directory / 'modules')): digest(file)
             for file in sorted((directory / 'modules').rglob('*.lua'))}
    if files != metadata['files']:
        raise ValueError(f'Archived agent {metadata["name"]!r} has changed. Save revised code under a new name.')
    return metadata, directory / 'modules'


def save(name):
    key = slug(name)
    destination = AGENTS / key
    if destination.exists():
        raise ValueError(f'Agent {name!r} already exists. Choose a new name for the next version.')
    AGENTS.mkdir(parents=True, exist_ok=True)
    game = steam_game()
    # The game-rule generator uses PyYAML. On NixOS its installed package can
    # be imported directly even when it is outside the default Python path.
    try:
        import yaml  # noqa: F401
    except ModuleNotFoundError:
        for site in sorted(Path('/nix/store').glob('*-python3.*-pyyaml-*/lib/python*/site-packages')):
            if (site / 'yaml').is_dir():
                sys.path.append(str(site))
                break
    sys.dont_write_bytecode = True
    from generate_game_rules import generate

    with tempfile.TemporaryDirectory(prefix='.agent-', dir=AGENTS) as temporary:
        snapshot = Path(temporary) / key
        modules = snapshot / 'modules'
        shutil.copytree(MOD / 'assets_src/lua/schnitty_ai', modules,
                        ignore=shutil.ignore_patterns('roster.lua', '__pycache__'))
        generate(game / 'modpacker_bin/original_assets/config/gameplay', modules / 'game_rules.lua')
        if not (modules / 'controller.lua').is_file():
            raise ValueError('The working strategy must expose a controller.lua module.')
        metadata = {'id': key, 'name': name, 'created_at': now(), 'source_commit': git_revision(),
                    'game_build': game_build(game),
                    'files': {str(file.relative_to(modules)): digest(file) for file in sorted(modules.rglob('*.lua'))}}
        write_json(snapshot / 'agent.json', metadata)
        snapshot.rename(destination)
    print(f'Saved {name} in {destination}')


def available():
    return sorted(path.parent.name for path in AGENTS.glob('*/agent.json'))


def stage(destination, names):
    keys = available() if not names else [slug(name) for name in names]
    if not keys:
        raise ValueError('No saved agents. Run tools/agents.py save NAME first.')
    if len(set(keys)) != len(keys):
        raise ValueError('Select each agent at most once.')
    selected = [load_agent(key) for key in keys]
    destination.mkdir(parents=True)
    game = steam_game()
    lua = destination / 'assets_src/lua'
    shutil.copytree(MOD / 'assets_src/lua/initialized', lua / 'initialized')
    registry = ['-- Generated from the selected frozen agent snapshots.', 'return {']
    for meta, modules in selected:
        key = meta['id']
        target = lua / 'schnitty_ai/agents' / key
        shutil.copytree(modules, target)
        # Each archived controller retains its original code. Namespace its
        # mod-local imports in the packed roster so agents use their own modules.
        for file in target.rglob('*.lua'):
            source = file.read_text()
            source = re.sub(r'(\brequire\s*\(?\s*["\'])(?:strong_ai|schnitty_ai)/',
                            rf'\g<1>schnitty_ai/agents/{key}/', source)
            file.write_text(source)
        registry.append(f'    {{id={json.dumps(key)}, name={json.dumps(meta["name"])}, '
                        f'controller=require "schnitty_ai/agents/{key}/controller"}},')
    registry.append('    {id="builtin", name="Built-in AI"},')
    registry.append('}')
    (lua / 'schnitty_ai/roster.lua').write_text('\n'.join(registry) + '\n')
    if os.environ.get('SCHNITTY_TRACE') == '1':
        from export_simulation import collect_rules, lua as lua_literal
        rules = collect_rules(game)
        catalog = {key: sorted(rules[key]) for key in ('classes', 'grooves', 'terrains', 'items')}
        catalog['itemModifiers'] = {key: item['unitClassModifierId'] for key, item in rules['items'].items()
                                    if item.get('unitClassModifierId')}
        catalog['build'] = rules['build']
        (lua / 'schnitty_ai/sim_catalog.lua').write_text('return ' + lua_literal(catalog) + '\n')
        shutil.copyfile(REPO / 'simulator/capture.lua', lua / 'initialized/simulator_trace.lua')
        shutil.copyfile(REPO / 'simulator/json.lua', lua / 'schnitty_ai/sim_json.lua')
        shutil.copyfile(REPO / 'simulator/event_state.lua', lua / 'schnitty_ai/sim_event_state.lua')
        probe_suite = os.environ.get('SCHNITTY_PROBE')
        if probe_suite in ('1', 'displacement', 'manual', 'queries', 'items', 'fog_refresh', 'income', 'weather', 'order_clock',
                           'victory', 'victory_hq', 'victory_script', 'victory_team'):
            shutil.copyfile(REPO / 'simulator/probe.lua', lua / 'initialized/simulator_probe.lua')
            (lua / 'schnitty_ai/sim_probe_suite.lua').write_text('return ' + lua_literal(probe_suite) + '\n')
    agent_names = ', '.join(meta['name'] for meta, _ in selected)
    description = f'Choose an agent for each AI player at match start. Included agents: {agent_names}, Built-in AI.'
    (destination / 'manifest.yaml').write_text('id: schnitty_ai\nname: "schnitty_ai"\nauthor: "Local"\n'
                                               f'description: {json.dumps(description)}\n')
    shutil.copyfile(game / 'modpacker_bin/template_mod/asset_manifest.yaml', destination / 'asset_manifest.yaml')
    write_json(destination.parent / 'roster.json', {'mod_id': 'schnitty_ai', 'mod_name': 'schnitty_ai', 'agents': [meta for meta, _ in selected], 'game_build': game_build(game),
                                                      'source_commit': git_revision()})
    with tarfile.open(destination.parent / 'source.tar.gz', 'w:gz') as archive:
        for name in ('manifest.yaml', 'asset_manifest.yaml', 'assets_src'):
            archive.add(destination / name, arcname=name)
    print(f'Building roster: {agent_names} (plus Built-in AI)')


def publish(staging, packed):
    metadata = json.loads((staging / 'roster.json').read_text())
    files = {name: packed / name for name in ('mod.dat', 'modAssets.dat')}
    metadata['packed_sha256'] = {name: digest(path) for name, path in files.items()}
    names = ', '.join(agent['name'] for agent in metadata['agents'])
    template = (REPO / 'tools/install_bundle.sh.in').read_text()
    for token, value in {'@ROSTER@': shlex.quote(names), '@MANIFEST_SHA@': metadata['packed_sha256']['mod.dat'],
                         '@ASSETS_SHA@': metadata['packed_sha256']['modAssets.dat'],
                         '@MANIFEST_B64@': base64.encodebytes(files['mod.dat'].read_bytes()).decode().rstrip(),
                         '@ASSETS_B64@': base64.encodebytes(files['modAssets.dat'].read_bytes()).decode().rstrip()}.items():
        template = template.replace(token, value)
    metadata['installer_sha256'] = hashlib.sha256(template.encode()).hexdigest()
    checksum = hashlib.sha256((''.join(metadata['packed_sha256'].values()) + metadata['installer_sha256']).encode()).hexdigest()[:16]
    label = '_'.join(agent['id'] for agent in metadata['agents'])[:80].rstrip('_')
    release = RELEASES / f'{label}-{checksum}'
    metadata['created_at'] = now()
    RELEASES.mkdir(parents=True, exist_ok=True)
    if not release.exists():
        with tempfile.TemporaryDirectory(prefix='.release-', dir=RELEASES) as temporary:
            directory = Path(temporary) / 'bundle'
            directory.mkdir()
            (directory / 'install.sh').write_text(template)
            (directory / 'install.sh').chmod(0o755)
            shutil.copyfile(staging / 'source.tar.gz', directory / 'source.tar.gz')
            write_json(directory / 'release.json', metadata)
            directory.rename(release)
    elif digest(release / 'install.sh') != metadata['installer_sha256']:
        raise ValueError(f'Release hash collision at {release}')
    # latest.sh is a real standalone file, so copying it to a different device
    # works without following a repository-relative symlink.
    with tempfile.NamedTemporaryFile(prefix='.latest-', dir=RELEASES, delete=False) as temporary:
        temporary.write((release / 'install.sh').read_bytes())
        temporary_path = Path(temporary.name)
    temporary_path.chmod(0o755)
    temporary_path.replace(RELEASES / 'latest.sh')
    print(f'Saved release: {release}')
    print(f'Transfer to Steam Deck: {RELEASES / "latest.sh"}')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest='command', required=True)
    commands.add_parser('list', help='List the named historical agents')
    save_parser = commands.add_parser('save', help='Save the current working strategy under a new name')
    save_parser.add_argument('name')
    stage_parser = commands.add_parser('stage', help=argparse.SUPPRESS)
    stage_parser.add_argument('destination', type=Path)
    stage_parser.add_argument('names', nargs='*')
    release_parser = commands.add_parser('publish', help=argparse.SUPPRESS)
    release_parser.add_argument('staging', type=Path)
    release_parser.add_argument('packed', type=Path)
    args = parser.parse_args()
    if args.command == 'save':
        save(args.name)
    elif args.command == 'list':
        for key in available():
            meta, _ = load_agent(key)
            print(f'{key}: {meta["name"]} (saved {meta["created_at"]})')
    elif args.command == 'stage':
        stage(args.destination, args.names)
    elif args.command == 'publish':
        publish(args.staging, args.packed)


if __name__ == '__main__':
    try:
        main()
    except (ValueError, OSError) as error:
        sys.exit(str(error))
