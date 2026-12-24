# schnitty_ai for Wargroove 2

A fair local multiplayer opponent mod. Each named agent is frozen as a historical strategy, and a packed roster can contain any selection of them. All agents use the game's regular units, gold, movement, combat and visibility rules.

## Build and play

List the saved agents.

```sh
tools/agents.py list
```

Build a roster containing Vanguard (the first working tactical agent), then install it on this machine for integration testing.

```sh
tools/build_mod.sh vanguard
```

Pass multiple saved names, in the desired menu order, to include multiple agents. Running `tools/build_mod.sh` without names includes every archived agent. The stock Built-in AI is always a runtime option, which also makes it possible to compare a custom agent with the game's original opponent.

The build command produces **`releases/latest.sh`**, a complete standalone installer, as well as a content-identified historical release directory that records the build date. It also installs the roster locally using the same installer.

### Steam Deck

1. Transfer `releases/latest.sh` to the Deck and switch to Desktop Mode.
2. With Wargroove 2 closed, open Konsole in the folder containing the file and run `bash latest.sh`.
3. Start Wargroove 2, choose **Multiplayer → Local**, select a map, then open **Mods** on the Match Settings screen. Toggle **schnitty_ai** on.
4. Select **Human** for your player and **AI** for each computer-controlled player. At match start, the game offers a selection dialog for each AI slot. Choose a named agent or Built-in AI.

The installer detects Steam's Proton prefix, including a game library on an SD card. Launch the game at least once on the Deck before installing. A different roster replaces the active schnitty_ai mod and keeps its previous packed files in `schnitty_ai-backups`, beside the game's mods directory. The runtime selections are saved with the match, so reloading the same roster restores them. Wargroove saves require the exact mod version used in that match. If you update during an unfinished match, reinstall its historical roster to resume it.

## Develop and preserve agents

The working implementation is in `schnitty_ai/assets_src/lua/schnitty_ai/`. When a new version is ready, save it under a new name.

```sh
tools/agents.py save "New Agent Name"
tools/build_mod.sh vanguard "New Agent Name"
```

Each `agents/<name>/` directory includes its exact controller/helper modules, the terrain and unit metadata generated from the installed game, and `agent.json` containing the source commit, game build, date and per-file SHA-256 checksums. Saved names cannot be overwritten by the save command. The build namespaces every selected agent's Lua modules so each has its own historical implementation and rules.

Every packed roster is retained under `releases/` with its standalone installer, source archive, and release manifest. `releases/latest.sh` is a normal file containing the most recent installer and can be copied by itself. To reinstall a historical roster, run its own `install.sh`.

The packer uses the shipped Windows executable through Proton in an isolated prefix. Python and PyYAML are required when saving a new agent, and the save tool finds the installed Nix store dependency on this machine if necessary. For alternate local integration targets, set `WARGROOVE_MODS_DIR` before building or running an installer. On a standard Steam Deck, no Python, packer or repository checkout is required to install the built artifact.

## Vanguard

The first playable tactical agent prioritizes capturing income-producing properties and recruiting infantry, enumerates movement destinations with bounded Dijkstra search, scores attacks and counterattacks with the game's combat solver, looks for complementary attacks, and penalizes exposure of valuable troops. The native AI handles specialized abilities and most recruitment.

Vanguard completed five turns and 16 agent orders, including capture, recruitment, movement and combat, in an isolated local match on Brightfall Plains. The roster build was also tested with Vanguard in Player 1 and Built-in AI in Player 2, including closing and resuming the match with both selections preserved. The standalone installer was tested against a temporary secondary Steam library. Installation on a physical Steam Deck and competitive win rate have yet to be tested.

See [WARGROOVE_LUA_MODDING.md](WARGROOVE_LUA_MODDING.md) for the Lua interface reference.

## Headless agent development

The simulator runs archived agents and the installed Lua gameplay modules in a
standalone Lua process. It requires Lua 5.3 or 5.4 at runtime. Export the
computational rule bundle once on the machine with Wargroove 2 installed.

```sh
tools/export_simulation.py .sim-data
tools/simulate.sh --self-test
tools/simulate.sh --p1 vanguard --p2 greedy --matches 10 --max-turns 40
tools/package_simulation.sh
```

Copy `simulation-results/schnitty-simulator.tar.gz` to the headless development
machine and extract it into an empty directory.

```sh
tar -xzf schnitty-simulator.tar.gz
tools/simulate.sh --self-test
tools/simulate.sh --p1 vanguard --p2 greedy --matches 10 --max-turns 40
```

The archive contains the simulator, archived agents and the local rule bundle.
The bundle contains the local installation's original Lua gameplay scripts and
computational definitions, plus a build identifier and file checksums. It is
generated locally and excluded from version control. The remote machine needs
no Steam installation, Proton, game executable, graphics or Python.

The benchmark rotates agents through the seats with the same seed in each
rotation. For a captured four-player position, use `--state FILE` and
`--p3 NAME --p4 NAME` to assign the additional seats. Extra seats default to
`greedy`.

Use `--weather sandstorm --income-percent 60` to run benchmarks with those
local match settings. These options change the initial weather and future
income payments. Captured balances and scripted forecasts stay in effect.
The weather option uses IDs from the local rule export. Refresh an older
bundle before selecting a preset.

It prints JSONL match outcomes and a summary. Matches that reach the round
limit are counted separately. Use `--trace FILE` to save tactical states and
actions, `--state FILE` to start from a captured position, and `--fallback none`
to measure an archived controller's actions by themselves. The default
`greedy` fallback is an independently implemented policy for orders the
archived controller leaves to the native AI in the real game.

### Validate against the real game

Use the opt-in tracing build on the local installation or an isolated test
prefix. Normal roster builds contain the same selectable agents without
simulation instrumentation.

```sh
SCHNITTY_TRACE=1 tools/build_mod.sh vanguard
# Play a local match with the tracing roster enabled.
tools/extract_sim_trace.py /path/to/Wargroove2/log.txt simulation-results/live.jsonl \
  --snapshot simulation-results/initial.json --catalog simulation-results/catalog.json
tools/simulate.sh --replay simulation-results/live.jsonl
```

For a match played with a different income setting, pass its value to the
extractor with `--income-percent`, such as `--income-percent 60`. The setting
is saved in the replay and starting snapshot. Older snapshots default to 100.

The native catalog contains the game's actual class, weapon and groove query
results. Some groove costs differ from the shipped modpacker definitions.
To use the catalog in a fresh rule bundle, run

```sh
tools/export_simulation.py simulation-results/calibrated-data \
  --catalog simulation-results/catalog.json --trace simulation-results/live.jsonl
tools/simulate.sh --data simulation-results/calibrated-data --replay simulation-results/live.jsonl
```

The replay compares each completed action against the first stable engine
observation, plus turn transitions and native query results. It reports
discrepancies and exits unsuccessfully on a mismatch or an incomplete trace.
The current implementation has matched recorded movement, capture, recruitment,
normal combat, counterattacks, regeneration, money, transport loading and
unloading, healing and summoning groove effects, and initial and post-action
fog-of-war and map-geometry observations from build 19410034. Native seeded
random queries also match the controlled reference samples. Three controlled
groove and reinforcement observations still differ in the native order
counter. A controlled fog ambush matches its unit state and published fog,
with a remaining order-counter discrepancy. The fidelity requirement is exact
tactical state transitions. Additional ambush cases, specialized abilities, further death
effects, map triggers and other advanced mechanics still need differential
coverage.

The full requirements and evidence for ongoing calibration are described in
[simulator/README.md](simulator/README.md).
