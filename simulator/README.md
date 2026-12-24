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
| Local match income | Opening payments and three subsequent turns matched at both 60% and 330%. The match percentage scales base income before flat unit-class modifiers apply. A unit with negative adjusted income contributes zero. |
| Backwaters, fog enabled | The initial visibility of both players and native standability, movement compatibility, terrain cost and impassability queries for 900 tiles matched. |
| Backwaters, fog enabled, native movement and recruitment | The capture and recruitment transitions matched, including 27,000 geometry checks and both tile and unit visibility queries. The engine retains origin and destination visibility through a moving verb. Newly recruited sight appears after the action settles. |
| Fog refresh after scripted mutations | 21,600 tile queries across both visibility APIs matched on Backwaters. Scripted spawn, relocation and removal retained the published mask. An explicit `updateFogOfWar()` published the changes on the next frame. Clearing Lua caches and refreshing obstacles left the mask intact. |
| Controlled fog ambush | Requested movement into an unseen forest occupant produces the original ambush verb, stops on the preceding tile, spends the turn, resets facing and sets the expected flag. The replay preserves the captured fog mask and pending sight from the scripted spawns. The known difference is the order counter at the first cache-clear snapshot. |
| Native metadata catalog | All 131 class tables, 26 groove definitions and 19 terrain definitions were queried. The exported bundle can use the native metadata, including four groove cost arrays that differ from the modpacker configuration. |
| Controlled native probes | A lethal infantry attack, its automatic death verb and ranged combat against an air unit matched. |
| Controlled healing, summoning and reinforcement | Both Mercia groove tiers, Valder's spawning and skeleton buff, and reinforcement matched the captured tactical changes. Three orders still differ by one in the native order counter. The latter is compared explicitly by replay. |
| Manual tier-two grooves | Human-selected tier-two healing, summoning and the intervening turn transition matched every compared field, including the order counter. |
| Controlled tornado displacement | All 10 comparisons matched across tier one, tier two and a tier-two collision, including three verb reports and three transitions to the next turn. The neutral structure beside the collision site retained its full health in the native game. |
| Equipment and consumables | 40 item definitions were queried. Seventy direct equipment query comparisons matched, including stacked class modifiers, passive and weapon damage, counterattack restrictions and ranged damage reduction. The pickup actions matched tactical state changes and damage queries. A scripted equipment pickup followed by a delayed end-turn command also matched the next-turn state and order counter. Its first cache-clear snapshot occurs after the turn order was submitted. The native engine rejected a forced ordinary drop order, and the human action menu offered only attack and wait. The direct Lua drop API produced a new shared item ID. |
| Local weather and scripted forecasts | A fixed sandstorm lasted through three seat changes. In a second match, all 12 immediate and next-frame weather queries and six transitions matched. A day-zero change to ash took effect immediately. Snow replaced tomorrow's wind forecast, and rain still arrived on the following day. The earlier rain-to-wind trace also matched all five turn transitions. |
| Victory and deferred triggers | A human-selected attack on the enemy HQ and a Lua-dispatched lethal attack on the enemy commander each matched five transitions through death, elimination, victory and event completion. The scripted order deferred defeat until end of turn. Empty turns increment the order counter once, as do submitted unit orders. |
| Four-player free-for-all elimination | All 14 comparisons matched on a native Delistrie Crossing trace, including the opening turn and a chained order and turn transition. The defeated seat was skipped before its troops and HQ were removed. Its production buildings became neutral and regained full health. Death reports, repeated elimination callbacks, and the next player's state matched. |
| Two-versus-two victory | All eight transitions matched on a native Ripcurrent trace. The default commander-loss trigger eliminated both members of the defeated team. The remaining opponents each received a victory callback, and the game ended with the defeated team's other units still present. |
| Native random queries | 60 samples matched across five seeds, including negative values. The implementation uses XXH64 and the standard MT19937 initialization from the two words of the digest. |
| Steam-free runtime | The packaged runtime and two agent matches passed inside a network-disabled filesystem sandbox. |

These are differential observations for the tested actions and positions.
Combat at higher movement ranges, additional ambush outcomes, visibility after diverse moves and location-based fog overrides,
more complicated grooves, further unit class modifiers,
specialized abilities, automatic weather in campaign modes, custom team objectives, transport
edge cases and custom triggers require additional comparisons. The adapter
fails on unknown native gameplay APIs. A successful replay of a limited trace
only establishes the behavior covered by that trace.

## Running comparisons

```sh
tools/simulate.sh --replay simulation-results/live.jsonl
```

A replay reports JSONL records for native queries, orders, the opening turn, turn changes, errors
and missing stable observations. Each comparison includes the differing field
paths and expected and actual values. A nonzero exit code indicates a failed or
incomplete comparison. Use `--limit N` for an intentionally limited diagnostic
run. The `--oracle-damage` diagnostic uses reference base-damage queries to
isolate other rules and must be enabled explicitly.
For a nondefault local income setting, pass the chosen percentage to
`tools/extract_sim_trace.py --income-percent N`. Replay and AI benchmarks
read the value from the resulting state. Captures made without the option
use 100% unless the state already includes a percentage.
Replay checks the order counter when the game reports a verb and again when
the Lua cache refreshes. The summary counts the first checks in `reportChecks`.
For scripted orders, replay also checks the transition to the next turn.
When the first cache refresh occurs in the end-turn callback, the game has
already counted the end-turn command. Older traces lack the `cacheRefreshEvent`
field and can show a one-count difference at that point. Recapture those
orders with tracing enabled to identify the callback.

The standalone snapshot includes the original Lua event queues and last-death
and last-recruit class metadata. This preserves pending trigger input when an
agent branches a scripted action. The reference executable does not expose its
private Lua event queues through debug introspection, so replay reconstructs
deferred events from the observed scripted orders. The trace also records
elimination and victory callbacks and the subsequent completed event state.
Opening-turn replay uses the recorded `schnitty_ai` roster selections. Those
selections stay in the snapshot's reserved counters and outside the map's
trigger context.

The generated `.sim-data/manifest.json` records the installation build and
hashes of the exported files. Use a fresh bundle when the game updates.
Capture the catalog using the tracing build from the same game version.
The optional `--trace` argument to the exporter calibrates observed weapon
modifier damage. In build 19410034, the high-tier skeleton buff adds 0.5 to
the land and building base damage. The modpacker configuration lists 1.0.
The current calibration contains 224 native observations.

## Standalone benchmark inputs

`simulator/scenarios.lua` supplies a small original symmetric training fixture
with skirmish defeat and victory objectives evaluated by the Lua trigger module.
Use `--state` to initialize from a user's own captured tactical snapshot. The
snapshot includes the terrain, units, players, weather, turn and native map
geometry when that observation is available. The benchmark reports matches
that reach the configured turn limit as censored outcomes. Captured matches
can assign agents to additional seats with `--p3` through `--p8`. Every
victorious seat earns a win in the benchmark summary. Benchmark seats are
AI-controlled even when the starting position came from a human match. Native
replay uses the controller flags recorded in each observation.

`--weather ID` selects the initial weather from the installed build's exported
weather IDs. `--income-percent N` sets the percentage for future payments. Both
options apply to benchmarks and appear in the per-match JSONL record. Existing
weather changes scheduled by a map still take effect on their scheduled round.

The native AI is implemented within the game executable. For agent comparisons,
the standalone benchmark uses the archived Lua strategy plus the selectable
shared greedy fallback. The native AI remains available in the actual
`schnitty_ai` roster for local integration testing.

## Multi-step actions

Agent developers can use `game:prepareAction(action, choose)` to run the
installed verb's pre-execution callback with a choice function. The choice
function receives a kind (`target`, `recruit`, `item`, or `unload`) and the
available options. It returns one option or nil to cancel. Preparation runs
in an independent Lua session and returns the serialized action for
`game:apply`. The regression suite exercises two-placement drone and skeleton
grooves, recruitment via a groove and cancellation.

`game:legalActions(choose)` also prepares multi-step orders. Its optional
choice function receives the candidate action, kind and options. The default
uses the candidate's initial target when available and the first available
option at each subsequent decision. Multi-cargo unload enumerates distinct
cargo placements. Additional combinations can be explored with explicit
choices. More native comparisons are needed for the selection menus and
advanced verb execution.

An agent can pass a set of verb IDs as the second argument to
`game:legalActions` when its search only evaluates particular verbs.
