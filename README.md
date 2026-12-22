# Strong AI for Wargroove 2

A local multiplayer mod that adds a tactical agent to the game's computer-controlled players. The agent uses the regular game rules, gold, units, movement and combat. It queries enemy units only when the AI player's visibility permits it. The native AI handles the remaining orders, including specialized abilities and most recruitment.

## Play against the agent

The packed mod is installed in the Wargroove 2 Steam compatibility prefix on this machine. Start the game normally through Steam.

1. Choose **Multiplayer → Local**, then select a map.
2. In **Match Settings**, open **Mods**, select **Strong AI**, and toggle it on (green).
3. Choose your commander and select **Human** in the Control dropdown.
4. For the opponent, select **AI** in the Control dropdown. Start the match.

All computer-controlled players in the enabled match use the new planner. Normal game settings, including fog of war and income, apply. The mod is intended for local multiplayer matches.

## Agent behavior

- A bounded Dijkstra search identifies possible movement destinations from the game's terrain and class movement rules. The native action executor checks and executes the selected orders.
- The game's Lua combat solver predicts attacks and counterattacks. The planner values unit losses, remaining health, immediate kills and complementary attacks on the same target.
- The planner estimates reply damage from visible opponent units and penalizes exposing commanders and other valuable troops.
- The opening prioritizes capturing income-producing properties and recruiting infantry when additional capturers are needed.
- The planner refreshes the board after every submitted order. It delegates other actions to the regular AI, including most recruitment and grooves.

This is a first playable tactical agent. Its play strength has not been established through competitive testing against a human or a large set of maps. The planner uses heuristic threat estimates and paired attack lookahead. Complete turn-level search, long-range strategy, and specialized abilities can be improved in future versions.

## Build and install updates

From the repository root, run `tools/build_mod.sh`. The script stages the source, derives terrain movement costs and unit class metadata from the installed game's YAML, packs the mod with the shipped mod packer under an isolated Proton prefix, then installs the packed files in the Steam game's mod directory. It requires Python with PyYAML and uses the available Nix store dependency on this machine if needed.

The `WARGROOVE_MODS_DIR` environment variable can select a separate installation destination for testing. The core code is under `strong_ai/assets_src/lua/strong_ai/`, with the turn hook in `strong_ai/assets_src/lua/initialized/strong_ai_init.lua`.

## Verification

The installed version was tested in an isolated Wargroove 2 local multiplayer session on Brightfall Plains. The game loaded the mod, invoked the start-of-turn hook, executed capture, recruit, wait/move and attack orders across five AI turns, and handed control back to the human player. No combat statistics or player funds were modified directly by the mod. The game deducted normal recruitment costs. The test verified the action lifecycle and normal combat execution. It did not measure competitive win rate.

See [WARGROOVE_LUA_MODDING.md](WARGROOVE_LUA_MODDING.md) for the reverse-engineered Lua interface reference.
