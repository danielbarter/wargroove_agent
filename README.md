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
