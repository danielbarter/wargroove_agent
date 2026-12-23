# Headless tactical simulation

The simulator is for developing fair `schnitty_ai` agents on a machine without
Steam. It loads the original Lua modding modules from a locally exported rule
bundle. Lua 5.3 and 5.4 are the only runtime dependencies. An agent's archived
controller and helper files are loaded using the same module names as in the
mod. See the repository README for setup and match commands.

## Fidelity

The target is agreement with every observable tactical state update in the
installed game. The installed executable is used locally to collect reference
observations. Replay starts independently from each recorded pre-action state
to expose later discrepancies even when an earlier transition differs.

The native engine moves actors before calling the Lua verb entry point. The
trace records their paths so replay can recover the origin. The immediate
`reportVerbUsed` callback sometimes sees cached unit data, including stale
ownership or health and missing recruits. The tracing mod also records the
first natural cache clear following a verb, plus stable end-of-unit-turn and
end-of-turn observations. Replay requires a stable observation after each verb.

The simulator uses the installed combat equations, critical-hit predicates,
verb scripts, trigger processing, and Lua unit callbacks. Its own adapter is
responsible for movement, legal action generation, the native query surface,
unit and player mutations, visibility, the turn lifecycle, and scheduling
coroutines without presentation delays.

## Calibration evidence

The following local observations were collected using Steam build 19410034 and
an isolated integration-test prefix. The captured map and original game assets
are local generated inputs and are excluded from the repository.

| Reference case | Evidence |
| --- | --- |
| Brightfall Plains, Vanguard vs built-in AI | 48 completed orders, nine turn changes, and recorded base-damage queries matched. The test process closed during the final action, so the incomplete observation is reported separately. |
| Brimouth Channel, local human controls | Six orders and four turn changes matched, including recruiting a wagon, loading a commander, regeneration in transport, and unloading. |
| Backwaters, fog enabled | The initial visibility of both players and native standability, movement compatibility, terrain cost and impassability queries for 900 tiles matched. |
| Native metadata catalog | All 131 class tables, 26 groove definitions and 19 terrain definitions were queried. The exported bundle can use the native metadata, including four groove cost arrays that differ from the modpacker configuration. |
| Controlled native probes | A lethal infantry attack, its automatic death verb and ranged combat against an air unit matched. |
| Native random queries | 60 samples matched across five seeds, including negative values. The implementation uses XXH64 and the standard MT19937 initialization from the two words of the digest. |
| Steam-free runtime | The transition regression suite and two agent matches passed inside a network-disabled filesystem sandbox containing only the simulator, agent archives, rule bundle and Lua runtime. |

These are differential observations for the tested actions and positions.
Combat at higher movement ranges, fog ambushes, visibility after diverse moves,
more complicated grooves, unit class modifiers,
specialized abilities, weather changes, game-ending transitions, transport
edge cases and custom triggers require additional comparisons. The adapter
fails on unknown native gameplay APIs. A successful replay of a limited trace
only establishes the behavior covered by that trace.

## Running comparisons

```sh
tools/simulate.sh --replay simulation-results/live.jsonl
```

A replay reports JSONL records for native queries, orders, turn changes, errors
and missing stable observations. Each comparison includes the differing field
paths and expected and actual values. A nonzero exit code indicates a failed or
incomplete comparison. Use `--limit N` for an intentionally limited diagnostic
run. The `--oracle-damage` diagnostic uses reference base-damage queries to
isolate other rules and must be enabled explicitly.

The generated `.sim-data/manifest.json` records the installation build and
hashes of the exported files. Use a fresh bundle when the game updates.
Capture the catalog using the tracing build from the same game version.

## Standalone benchmark inputs

`simulator/scenarios.lua` supplies a small original symmetric training fixture.
Use `--state` to initialize from a user's own captured tactical snapshot. The
snapshot includes the terrain, units, players, weather, turn and native map
geometry when that observation is available. The benchmark reports matches
that reach the configured turn limit as censored outcomes.

The native AI is implemented within the game executable. For agent comparisons,
the standalone benchmark uses the archived Lua strategy plus the selectable
shared greedy fallback. The native AI remains available in the actual
`schnitty_ai` roster for local integration testing.
