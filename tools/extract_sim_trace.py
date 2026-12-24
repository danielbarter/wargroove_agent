#!/usr/bin/env python3
"""Extract observation records from a trace-enabled Wargroove Lua log."""
import argparse
import json
from pathlib import Path
import re
import sys


def extract(log, output, snapshot, catalog_path=None, income_percent=None):
    records = []
    errors = []
    match_seed = None
    catalog = None
    geometry = None
    next_id = 1
    match_records = []
    random_samples = []
    native_queries = []
    pending_ambush = None
    pending_script = None
    eliminated_players = set()
    death_reports = []
    weather_schedule = {}
    for line in log.read_text(errors='replace').splitlines():
        seed = re.search(r'Starting lua service with match seed: (-?\d+)', line)
        if seed:
            match_seed = int(seed.group(1))
            geometry = None
            next_id = 1
            match_records = []
            random_samples = []
            native_queries = []
            pending_ambush = None
            pending_script = None
            eliminated_players = set()
            death_reports = []
            weather_schedule = {}
        probe_seed = re.search(r'SCHNITTY_PROBE_SEED (-?\d+)', line)
        if probe_seed:
            match_seed = int(probe_seed.group(1))
        if 'SCHNITTY_TRACE_ERROR ' in line:
            errors.append(line.partition('SCHNITTY_TRACE_ERROR ')[2])
        if 'SCHNITTY_CATALOG_ERROR ' in line:
            errors.append(line.partition('SCHNITTY_CATALOG_ERROR ')[2])
        if 'SCHNITTY_CATALOG ' in line:
            catalog = json.loads(line.partition('SCHNITTY_CATALOG ')[2])
            if match_seed is not None and catalog.get('random'):
                random_samples.append({'seed': match_seed, 'samples': catalog['random']})
        if 'SCHNITTY_RNG_SAMPLE ' in line:
            random_samples.append(json.loads(line.partition('SCHNITTY_RNG_SAMPLE ')[2]))
        if 'SCHNITTY_PROBE_AMBUSH ' in line:
            pending_ambush = json.loads(line.partition('SCHNITTY_PROBE_AMBUSH ')[2])
        if 'SCHNITTY_PROBE_START ' in line:
            pending_script = {}
        if 'SCHNITTY_CLOCK_CONTROL frameOnly' in line and match_records and match_records[-1]['event'] == 'before':
            match_records[-1]['action']['frameInsteadOfCutscene'] = True
        ai_order = re.search(r'\[Strong AI\] (\S+) unit=(\d+) to=', line)
        if ai_order:
            pending_script = {'verb': ai_order.group(1), 'unitId': int(ai_order.group(2))}
        if 'SCHNITTY_PROBE_RESULT ' in line or '[Strong AI] result unit=' in line:
            pending_script = None
        if 'SCHNITTY_DEATH_REPORT ' in line:
            death_reports.append(json.loads(line.partition('SCHNITTY_DEATH_REPORT ')[2]))
        if 'SCHNITTY_NATIVE_QUERY ' in line:
            query = json.loads(line.partition('SCHNITTY_NATIVE_QUERY ')[2])
            native_queries.append(query)
            if query.get('case') == 'setWeather' and query.get('success') and match_records:
                turn = match_records[-1]['state']['turn'] + query['daysAhead']
                if query['daysAhead'] > 0:
                    weather_schedule[turn] = query['weather']
        if 'SCHNITTY_GEOMETRY ' in line:
            geometry = json.loads(line.partition('SCHNITTY_GEOMETRY ')[2])
            for record in match_records:
                record['state']['geometry'] = geometry
        if 'SCHNITTY_TRACE ' in line:
            record = json.loads(line.partition('SCHNITTY_TRACE ')[2])
            sequence = record.get('sequence')
            previous = match_records[-1].get('sequence') if match_records else None
            if isinstance(previous, int) and isinstance(sequence, int) and sequence != previous + 1:
                errors.append(f"Trace sequence jumped from {previous} to {sequence} at {record['event']}")
            state = record['state']
            if income_percent is not None:
                state['incomePercent'] = income_percent
            if death_reports:
                record['deathReports'] = death_reports
                death_reports = []
            if record['event'] == 'startOfMatch':
                eliminated_players.clear()
            if record['event'] == 'matchResult' and record['action']['operation'] == 'eliminate':
                eliminated_players.add(record['action']['player'])
            for player in state['players']:
                player.setdefault('eliminated', player['id'] in eliminated_players)
            if record['event'] in ('startOfMatch', 'startOfTurn', 'endOfTurn'):
                pending_script = None
            if pending_script is not None and record['event'] == 'before':
                action = record['action']
                if all(action.get(key) == value or (key == 'verb' and action.get(key) == 'ambushed')
                       for key, value in pending_script.items()):
                    action['scripted'] = True
                    pending_script = None
            if pending_ambush and record['event'] == 'before' and record['action']['unitId'] == pending_ambush['actor']:
                record['action']['requestedOrder'] = {'unitId': pending_ambush['actor'], 'verb': 'wait',
                                                       'pos': pending_ambush['target'], 'param': '', 'scripted': True}
                if state['fog'] and match_records and state['visibility'] == match_records[-1]['state']['visibility']:
                    state['fogCache'] = state['visibility']
                    state['pendingSightUnits'] = sorted((pending_ambush['actor'], pending_ambush['blocker']))
                pending_ambush = None
            next_id = max(next_id, max((unit['id'] + 1 for unit in state['units']), default=1),
                          max((item['itemId'] + 1 for item in state.get('items', [])), default=1))
            state['nextId'] = next_id
            if weather_schedule and 'weatherSchedule' not in state:
                state['weatherSchedule'] = {str(turn): weather for turn, weather in weather_schedule.items()
                                            if turn > state['turn']}
            if match_seed is not None:
                state['seed'] = match_seed
            if geometry:
                state['geometry'] = geometry
            if not match_records:
                record['randomSamples'] = random_samples
                record['nativeQueries'] = native_queries
            match_records.append(record)
            records.append(record)
    if not records:
        raise ValueError('No trace records found in the game log. Enable the trace build before starting a match.')
    output.parent.mkdir(parents=True, exist_ok=True)
    with output.open('w') as stream:
        for record in records:
            stream.write(json.dumps(record, separators=(',', ':')) + '\n')
    if snapshot:
        initial = next((record for record in records if record['event'] == 'startOfTurn'), records[0])
        initial_state = dict(initial['state'], captureEvent=initial['event'])
        snapshot.parent.mkdir(parents=True, exist_ok=True)
        snapshot.write_text(json.dumps(initial_state, separators=(',', ':')) + '\n')
    if catalog_path:
        if catalog is None:
            raise ValueError('No native class catalog was captured in the game log.')
        catalog_path.parent.mkdir(parents=True, exist_ok=True)
        catalog_path.write_text(json.dumps(catalog, separators=(',', ':')) + '\n')
    print(f'Extracted {len(records)} observations ({sum(r["event"] == "before" for r in records)} executed-verb starts), {len(errors)} capture errors.')
    for error in errors[:5]:
        print(error, file=sys.stderr)
    if errors:
        sys.exit(1)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('log', type=Path)
    parser.add_argument('output', type=Path)
    parser.add_argument('--snapshot', type=Path)
    parser.add_argument('--catalog', type=Path)
    parser.add_argument('--income-percent', type=int, help='Income setting selected in the recorded local match')
    args = parser.parse_args()
    if args.income_percent is not None and args.income_percent < 0:
        parser.error('--income-percent must be nonnegative')
    try:
        extract(args.log, args.output, args.snapshot, args.catalog, args.income_percent)
    except (OSError, ValueError) as error:
        sys.exit(str(error))
