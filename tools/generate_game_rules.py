#!/usr/bin/env python3
"""Generate the small rule lookup used by the Lua planner from local game YAML."""
import argparse
import json
from pathlib import Path

import yaml


def lua_string(value):
    return json.dumps(value, ensure_ascii=True)


def generate(source, destination):
    terrain = yaml.safe_load((source / 'terrains.yaml').read_text())['terrains']
    unit_classes = {}
    for group in ('units', 'structures'):
        for file in sorted((source / group).rglob('*.yaml')):
            for definition in yaml.safe_load(file.read_text()).get('unitClasses', []):
                unit_classes[definition['id']] = definition
    lines = ['-- Generated from the installed Wargroove 2 gameplay definitions.', 'return {', '    terrain = {']
    for entry in terrain:
        costs = entry.get('movementCost') or {}
        encoded = ', '.join(f'[{lua_string(kind)}] = {int(cost)}' for kind, cost in sorted(costs.items()))
        lines.append(f'        [{lua_string(entry["id"])}] = {{{encoded}}},')
    lines.extend(['    },', '    classes = {'])
    for unit_id, definition in sorted(unit_classes.items()):
        verbs = ', '.join(f'[{lua_string(verb)}] = true' for verb in definition.get('verbs', []))
        income = int(definition.get('income', 0))
        lines.append(f'        [{lua_string(unit_id)}] = {{income = {income}, verbs = {{{verbs}}}}},')
    lines.extend(['    }', '}', ''])
    destination.parent.mkdir(parents=True, exist_ok=True)
    destination.write_text('\n'.join(lines))
    print(f'Generated rules for {len(terrain)} terrain types and {len(unit_classes)} unit classes.')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('gameplay_directory', type=Path)
    parser.add_argument('output', type=Path)
    args = parser.parse_args()
    generate(args.gameplay_directory, args.output)
