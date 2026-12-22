# Wargroove 2 Lua modding interface

Reference for the Steam installation on this machine, app ID `1346020`, build ID `19410034` (inspected December 22, 2026). Based on the shipped Lua implementation, gameplay YAML and mod examples. Native functions are described to the extent visible in their Lua wrappers. The examples below are illustrative and have not been run in the game.

## Contents

- [Installation and source files](#1-where-the-interface-lives)
- [Mod layout and loading](#2-mod-layout-and-loading)
- [Data model and conventions](#3-data-model-and-conventions)
- [Engine API for inspecting and controlling the game](#4-engine-api-for-inspecting-and-controlling-the-game)
- [Verbs and abilities, including AI orders](#5-verbs-and-abilities)
- [Triggers and events](#6-triggers-and-events)
- [Combat and critical-hit rules](#7-combat-and-critical-hit-rules)
- [Unit lifecycle, buffs and blessings](#8-unit-lifecycle-buffs-and-blessings)
- [Coroutines, presentation and debugging](#9-coroutines-presentation-and-debugging)
- [Complete Wargroove module signature index](#10-complete-wargroove-module-signature-index)
- [Source references](#11-source-references)

## 1. Where the interface lives

The installation is at `~/.local/share/Steam/steamapps/common/Wargroove 2/`. The table lists the important directories and files under `modpacker_bin/`.

| Path | Contents |
| --- | --- |
| `original_assets/lua/wargroove/` | Engine API wrappers, base verb classes, combat calculations, event processing, unit callbacks and related modules. |
| `original_assets/lua/verbs/` | Implementations of attacks, recruitment, capture, movement-related actions, grooves, items and death effects. |
| `original_assets/lua/triggers/` | Map-editor actions, conditions and parameter accessors. |
| `original_assets/config/gameplay/` | YAML definitions for verbs, units, weapons, grooves, items, terrain, triggers and other gameplay configuration. |
| `template_mod/` | Mod skeleton with a manifest, asset pack definitions and sample trigger configuration. |
| `tolstoy_mod/` | Example mod demonstrating custom verbs, a groove, custom triggers, combat overrides and critical-hit conditions. |
| `wargroove-mod-packer.exe` | Windows mod-packing executable. |

The game runs Lua inside its Halley engine. The module `wargroove/wargroove` wraps an injected native `wargrooveAPI` object and removes that object from the global namespace after storing it locally. The game provides that binding and other dependencies such as `halley/functional`. An external standalone Lua process cannot use the game API without an equivalent host.

Lua modules return tables and use paths relative to the Lua asset directory, without the `.lua` suffix. The following imports are common.

```lua
local Wargroove = require "wargroove/wargroove"
local Verb = require "wargroove/verb"
local Combat = require "wargroove/combat"
local Events = require "wargroove/events"
```

Use `.` for functions defined with a dot (`Wargroove.getUnitById(id)`) and `:` for methods defined with a colon (`Combat:solveCombat(...)`, `verb:execute(...)`). Lua passes `self` implicitly for the latter.

## 2. Mod layout and loading

A Lua mod follows the asset hierarchy in the template. An example layout follows.

```text
MyMod/
  manifest.yaml
  asset_manifest.yaml
  assets_src/
    lua/
      initialized/
        my_triggers.lua
        my_rules.lua
      verbs/
        my_heal.lua
    config/
      gameplay/
        verbs.yaml
        units/
          my_soldier_changes.yaml
        triggers/
          actions.yaml
          conditions.yaml
      strings/
        en-GB.yaml
```

The manifest identifies the mod. Keep its ID stable across revisions.

```yaml
id: MyMod
name: "My Mod"
author: "Mod Author"
description: "Example Lua extensions."
```

The supplied `asset_manifest.yaml` includes a `~:binaryFile:lua` match under `modAssets`. Copy the template's pack configuration when starting a new mod. The packer executable contains the usage string `wargroove-mod-packer <mod path>`. Its template includes `manifest_out.yaml`, which illustrates packed output metadata and a `modAssets.dat` file. The packer is a Windows executable. Its invocation and output under Proton have not been tested here.

### Loading custom modules

- A verb's gameplay YAML supplies a `scriptName`, for example `verbs/my_heal`, referring to `assets_src/lua/verbs/my_heal.lua`.
- The example mod puts initialization modules in `assets_src/lua/initialized/`. Each returns a table containing an `init()` function. The example comments describe `init()` as being called when a map loads. This is the demonstrated route for registering triggers or modifying shared module tables.
- Core modules return mutable tables. The example mod replaces methods in the `Combat` table and modifies the table returned by `PassiveConditions.getPassiveConditions()`. Wrap existing methods when extending their behavior and use unique module names, since changes to shared tables can interact with other mods.
- Unit class, groove, item, and trigger YAML connects scripts to the game's data and UI. A Lua module on its own only supplies code.

## 3. Data model and conventions

### Positions, units and player IDs

| Value | Representation |
| --- | --- |
| Map position | `{x = 3, y = 5}`. Map coordinates start at zero. `getMapSize()` returns `{x = width, y = height}`. Some position objects also have `facing`. |
| Movement path | An ordered Lua array of position tables. The verb base implementation uses the final entry as the destination. |
| Unit instance | A table returned by `Wargroove.getUnitById(id)` or `Wargroove.getUnitAt(pos)`. |
| Unit ID | Numeric instance ID. A missing unit on a tile has ID `-1`. `getUnitById(-1)` returns `nil`. |
| Players | Numeric IDs starting at `0`. The trigger notation `P1` maps to ID `0`. The neutral player ID is `-1`. |
| Unit class | String ID (such as `soldier`) and its definition table from `getUnitClass(id, unitId)`. Passing an instance ID allows instance-specific class data and weapon definitions. |
| Location | A map-editor region with `id`, `positions` (array of tiles), `getArea()` and `setArea(area)` methods. A location of `nil` means the whole map in several query helpers. |
| Arrays | Lua arrays start at `1`. Trigger accessors deliberately use zero-based parameter indices. |

The following unit fields occur in the shipped scripts.

| Field | Meaning |
| --- | --- |
| `id`, `playerId`, `unitClassId` | Instance identity, owner and class ID. |
| `pos`, `startPos` | Current and starting positions. |
| `health` | Current health in the class's health units. Many standard classes have `maxHealth = 100`. |
| `unitClass` | Enriched class object, including weapon definitions. |
| `hadTurn` | Whether the unit has spent its turn. |
| `grooveId`, `miniGrooveId`, `grooveCharge` | Config IDs and absolute groove charge. |
| `state` | Array of custom key/value entries. |
| `inTransport`, `loadedUnits` | Transport status and array of transported unit IDs. |
| `itemId`, `recruits`, `blessings` | Held item, recruitable class IDs and applied blessings. |
| `attackerId`, `attackerPlayerId`, `attackerUnitClass` | Damage/death attribution. |

Unit class fields used in Lua include `id`, `cost`, `moveRange`, `maxHealth`, `isCommander`, `isStructure`, `isAttackable`, `weaponIds`, `weapons`, `tags`, `critConditionId`, `aliasId`, and `passiveMultiplier`. The native class tables need not use the same property names as YAML. For example, `rangeMin` and `rangeMax` in weapon YAML become `minRange` and `maxRange` in Lua.

Position facing used by combat code is numeric (`0` up, `1` right, `2` down, `3` left). The presentation override API `setFacingOverride` uses strings such as `"right"`.

### Reading game state

```lua
local playerId = Wargroove.getCurrentPlayerId()
local units = Wargroove.getAllUnitsForPlayer(playerId, false)
for _, unit in ipairs(units) do
    print(unit.id, unit.unitClassId, unit.pos.x, unit.pos.y, unit.health)
end
```

The core wrapper caches several engine queries, including unit tables, occupied tiles, terrain, teams and unit classes. The engine entry points clear caches at defined lifecycle boundaries. Keep long-lived references as IDs and retrieve tables in the current callback.

### Changing game state

A Lua edit to a unit table needs `Wargroove.updateUnit(unit)` or `Wargroove.updateUnits(units)` to send it to the engine. The base verb executor commits the acting unit at the end of a verb, and scripts normally commit any other modified units themselves.

```lua
local unit = Wargroove.getUnitById(unitId)
if unit then
    unit.hadTurn = false
    Wargroove.setUnitState(unit, "my_mod_charge", "2")
    Wargroove.updateUnit(unit)
end
```

`getUnitState(unit, key)` returns the stored value or `nil`. `setUnitState(unit, key, value)` edits an existing entry or appends `{key = key, value = value}` to `unit.state`. Shipped scripts use strings for custom values, calling `tonumber` where needed. A state table edit is local until committed. This example increments and commits a custom counter.

```lua
local count = tonumber(Wargroove.getUnitState(unit, "my_mod_count")) or 0
Wargroove.setUnitState(unit, "my_mod_count", tostring(count + 1))
Wargroove.updateUnit(unit)
```

`unit:setHealth(percent, attackerId, ignoreParenting)` accepts a **percentage in [0, 100]**, scales it by `unit.unitClass.maxHealth`, rounds, records attacker attribution, and can propagate to a parent unit. Supply `-1` for no attributed attacker. `unit.health` itself is the raw health value. For a max health of 200, `unit:setHealth(50, -1)` sets it to 100. The optional `ignoreParenting` defaults to `false`. `unit:setGroove(percent)` converts a tier-relative percentage to absolute charge. Both methods edit the unit table, so commit afterward.

## 4. Engine API for inspecting and controlling the game

The `Wargroove` module provides the central gameplay API. The signatures below omit the common `Wargroove.` prefix. An exhaustive signature index is provided in section 10, including engine callbacks and lower-level presentation functions.

### Map and units

| Function | Behavior |
| --- | --- |
| `getMapSize()` | Map dimensions. |
| `getAllUnitIds()` | IDs returned by the engine's unit enumeration, cached. |
| `getAllUnitIdsForPlayer(playerId, includeChildren)` | IDs belonging to a specified player, optionally including children. |
| `getAllUnitsForPlayer(playerId, includeChildren)` | Resolves those IDs to unit tables. |
| `getAllUnitsOfType(playerId, unitType)` | Unit tables for a class and player. |
| `getCommanderUnitsForPlayer(playerId)` | Commanders belonging to the player and its children. |
| `getUnitById(unitId)` | Enriched unit table or `nil`. |
| `getUnitAt(pos)`, `getUnitAtXY(x, y)` | Unit at a tile or `nil`. |
| `getUnitIdAt(pos)`, `getUnitIdAtXY(x, y)` | Occupant ID or `-1`. |
| `getUnitClass(unitClassId, unitId)` | Cached class definition, optionally specific to an instance. |
| `getWeapon(weaponId, unitClassId, unitId)` | Weapon definition, with instance-specific attributes if applicable. |
| `getTerrainNameAt(pos)`, `getTerrainByName(name)` | Terrain ID and definition. |
| `getTerrainDefenceAt(pos)`, `getSkyDefenceAt(pos)` | Terrain or air defence. |
| `getTerrainMovementCostAt(pos)` | Native terrain movement cost data. |
| `canStandAt(unitClassId, pos)` | Whether a class can stand on a tile. |
| `hasCompatibleMovementType(unitClassId, pos)` | Native movement compatibility check. |
| `isWater(pos)`, `isGround(pos)`, `isTerrainImpassableAt(pos)` | Terrain predicates. |
| `getLocationById(id)`, `getLocationByName(name)` | Editor location. A valid location ID/name is expected. |
| `getUnitsAtLocation(location)` | Units in an area, or all units when `location` is `nil`. |
| `getLocationIdsAt(x, y)` | Location IDs containing a tile. |
| `findPlaceInLocation(location, unitClassId)` | Candidate empty, standable positions sorted by squared distance from the location centre. Entries have `pos` and `dist`. |
| `getGizmoAt(pos)` | Gizmo object, enriched with `:getState()` and `:setState(state)` methods. |
| `getMapItemAt(pos)`, `getMapItemIdAt(x, y)` | Map item information and ID. Missing item IDs are `-1`. |

### Range and hypothetical movement

```lua
local positions = Wargroove.getTargetsInRange(unit.pos, 2, "unit")
for _, pos in ipairs(positions) do
    local other = Wargroove.getUnitAt(pos)
    if other and Wargroove.areEnemies(unit.playerId, other.playerId) then
        print(other.id)
    end
end
```

- `getTargetsInRange(pos, range, targetType)` returns in-bounds tile positions within Manhattan distance `abs(dx) + abs(dy) <= range`, including the centre when it matches the filter.
- `getTargetsInRangeSquare(pos, range, targetType)` uses the bounding square around the centre.
- Target types are `"all"`, `"unit"`, `"empty"` (neither unit nor map item), and `"item"`.
- `getTargetsInRangeAfterMove(unit, endPos, pos, range, targetType)` temporarily places a unit at `endPos` for the purposes of a range query.
- `pushUnitPos(unit, pos)` and `popUnitPos()` change and restore the cached unit position and tile occupancy. Always balance the stack, including any error paths. `popAllUnitPos()` restores all pushed positions.

These range helpers perform geometric enumeration. Reachability, movement costs, obstacles, fog, weapon minimum range and action-specific legality are additional checks. The exposed Lua wrapper has no general pathfinding or legal movement-range function verified in this installation. The base verb's `getTargetsInRange(unit, startPos, moveRange, strParam)` processes a list of candidate movement positions supplied to it by the engine.

### Mutations and action execution

| Function | Behavior |
| --- | --- |
| `updateUnit(unit, preventDeathReport)` | Commits edited instance state. `preventDeathReport` defaults to `false`. |
| `updateUnits(units)` | Commits a list of edited instances. |
| `spawnUnit(playerId, pos, unitType, turnSpent, startAnimation, startingState, factionOverride, ignoreBuffSpawns, skinColour, mapFacing)` | Creates a unit, invokes applicable spawn callbacks, refreshes blessings and returns its ID. Can yield. Optional values include empty animation, empty state table and facing `"right"`. |
| `spawnUnitInside(playerId, pos, unitType, startingState, factionOverride)` | Spawns inside an existing occupant. The wrapper yields. |
| `removeUnit(unitId)` | Removes an instance. |
| `doLuaDeathCheck(unitId, waitForContinue)` | Requests native death processing, defaulting the wait flag to `true`. |
| `startCombat(attacker, defender, path, combatType)` | Runs pre-combat hooks and calls the native combat action, passing instance IDs and a path. |
| `startCapture(attacker, defender, attackerPos)` | Runs pre-capture hooks and calls native capture. |
| `loadInTransport(transport, unit)`, `unloadFromTransport(transport, unit, position)` | Transport operations using unit objects. |
| `unitAction(selectableUnitIds, endPositions, targetPositions, action, usesTurn, ignoreRange, ignoreTerrainSpeed, param)` | Requests a game action for candidate unit IDs and destination/target positions. `action` is a verb ID and `param` is its string parameter. |
| `setTerrainType(pos, terrain, removeDecorations)` | Changes a tile's terrain. |
| `setLocationArea(id, area)`, `moveLocationTo(locationId, position)` | Change an editor region. |
| `setUnitModifier(id, stat, value, duration)` | Applies a native stat modifier (for example shipped scripts use `"MoveRange"`). |
| `pushUnitClassModifier(unitId, modifierId)`, `popUnitClassModifier(unitId, modifierId)` | Apply/remove configured unit class modifiers. |
| `refreshObstacles()` | Requests native obstacle refresh. |

One especially important interface for a scripted controller is `unitAction`. The shipped `triggers/actions.lua` uses this API for the map editor's “unit action” command. For example, a trigger action can request an attack as follows.

```lua
Wargroove.unitAction({unit.id}, {unit.pos}, {enemy.pos}, "attack",
    true, false, false, "")
Wargroove.waitFrame()
Wargroove.doLuaDeathCheck(unit.id)
Wargroove.refreshObstacles()
```

The engine determines how to execute the request using the supplied candidates and flags. The wrapper has no explicit success return, and its precise selection, pathfinding and completion behavior is native. The example assumes an attack that is valid from the current tile. A controller should check that the match is in the expected state after actions complete. `forceAction(...)` and `queueForceAction(...)` are also exported and are used by tutorial-style triggers to constrain player input. See `Actions.doForceAction` for their calling convention.

### Players, turn and economy

| Function | Behavior |
| --- | --- |
| `getTurnNumber()`, `getCurrentPlayerId()` | Turn information supplied by the engine through `setTurnInfo`. |
| `getNumPlayers(independentOnly)` | Number of players reported by the engine. |
| `isHuman(playerId)`, `isLocalPlayer(playerId)` | Human and local player predicates. |
| `getPlayerTeam(playerId)`, `getPlayerChildOf(playerId)` | Team and parent player data. |
| `areAllies(a, b)`, `areEnemies(a, b)`, `isNeutral(playerId)` | Team-based relations. `areEnemies` excludes neutral players. |
| `getMoney(playerId)` | Current funds. |
| `setMoney(playerId, value)`, `changeMoney(playerId, delta)` | Set or increment funds, rounded down. |
| `setPlayerTeam(playerId, teamId)` | Change team and invalidate the player cache. |
| `setPlayerSkipStatus(playerId, skip)` | Set the engine's skip status. |
| `canPlayerRecruit(player, unitClassId)` | Native recruitment eligibility. |
| `setAIProfile(player, profile)` | Set a configured AI profile. |
| `setAIRestriction(unitId, restriction, value)`, `hasAIRestriction(unitId, restriction)` | Native per-unit AI restrictions. |
| `giveVictory(playerId)`, `eliminate(playerId)` | Trigger scenario victory or elimination. |
| `getNumberOfOpponents(playerId)` | Opponent count from the engine. |

### Visibility, items and environment

| Function | Behavior |
| --- | --- |
| `canPlayerSeeTile(player, tile)`, `canPlayerSeeUnit(player, unitId)` | Player visibility. |
| `canAIPlayerSeeTile(player, tile)` | Uses the native AI-specific form of the tile visibility query. |
| `canCurrentlySeeTile(tile)`, `canCurrentlySeeArea(centre, radius)` | Current-view visibility predicates used by effects. |
| `revealFogOfWar(playerId, locationId, visible)`, `updateFogOfWar(matchseed)` | Modify/update fog. |
| `getItem(itemId)`, `getMapItemById(id)` | Item class and map-item instance lookup. |
| `getMapItemsAtLocation(location)` | Items in an area, or all map items for `nil`. |
| `pickupItem(unit, itemId)`, `equipItem(unit, itemId)`, `unequipItem(unit)`, `dropItem(unit, pos)` | Manipulate items via the engine. |
| `spawnItemAt(item, pos)`, `spawnItem(location, item)`, `consumeItemAt(pos)` | Map item mutations. |
| `getCurrentWeather()`, `setWeather(weather, daysAhead)`, `setDaytime(daytime)` | Weather and lighting/time controls. |
| `getBiome()` | Biome from engine state. |

## 5. Verbs and abilities

A verb is an action available to a unit. `wargroove/verb.lua` defines its base behavior and native entry points. A typical custom action is a new table inheriting from `Verb`, as in the following example.

```lua
local Wargroove = require "wargroove/wargroove"
local Verb = require "wargroove/verb"
local MyHeal = Verb:new()

function MyHeal:getTargetType()
    return "unit"
end

function MyHeal:getMaximumRange(unit, endPos)
    return 1
end

function MyHeal:canExecuteWithTarget(unit, endPos, targetPos, strParam)
    local target = Wargroove.getUnitAt(targetPos)
    return self:canSeeTarget(targetPos)
        and target ~= nil
        and target.id ~= unit.id
        and Wargroove.areAllies(unit.playerId, target.playerId)
        and not target.unitClass.isStructure
        and target.health < target.unitClass.maxHealth
end

function MyHeal:execute(unit, targetPos, strParam, path)
    local target = Wargroove.getUnitAt(targetPos)
    if target then
        local maximum = target.unitClass.maxHealth
        target.health = math.min(maximum, target.health + math.ceil(maximum * 0.1))
        Wargroove.updateUnit(target)
    end
end

return MyHeal
```

Register the script in `assets_src/config/gameplay/verbs.yaml`.

```yaml
verbs:
  - id: my_heal
    name: ui_unit_verbs_my_heal
    icon: ui/icons/unit_action_icon_attack.png
    targetColour: target
    targetOutlineColour: target_outline
    targetted: true
    directTarget: true
    scriptName: verbs/my_heal
```

`targetted` is the spelling in the shipped config. The icon here uses an existing game icon as a placeholder. The order of entries in the base `verbs.yaml` controls the action menu order. Add the verb to an existing class in `assets_src/config/gameplay/units/my_soldier_changes.yaml` using the demonstrated mod configuration syntax.

```yaml
modifyingUnitClasses:
  - id: soldier
    add:
      verbs:
        - my_heal
```

Localize the action in `assets_src/config/strings/en-GB.yaml`.

```yaml
en-GB:
  ui_unit_verbs_my_heal: "Field Dressing"
```

### Overridable verb methods

| Method | Purpose and default |
| --- | --- |
| `getTargetType()` | `nil` for a targetless verb or one of the range target types for a targeted verb. Default `nil`. |
| `getMaximumRange(unit, endPos)` | Maximum Manhattan range from destination. Default `0`. Some callers pass `nil` as `endPos`. |
| `canExecuteAnywhere(unit)` | Unit-level eligibility, default `true`. |
| `canExecuteAt(unit, endPos)` | Destination eligibility, default checks other occupancy when the tile is visible. |
| `canExecuteWithTarget(unit, endPos, targetPos, strParam)` | Action-specific target predicate, default `true`. |
| `getTargets(unit, endPos, strParam)` | Default calculates target positions after hypothetical movement and filters with target predicate. |
| `getTargetsInRange(unit, startPos, moveRange, strParam)` | Default returns target records `{pos, from}` where `from` is a list of candidate destinations. |
| `isInRange(unit, endPos, pos)` | Default checks maximum range. Can override for unusual targeting. |
| `getSplashTargets(unit, targetPos, endPos)` | Preview of other affected targets. Default empty table. |
| `getTargetArrows(unit, targetPos, endPos)` | Preview arrows. Default empty table. |
| `preExecute(unit, targetPos, strParam, endPos)` | Optional preparation before action execution. Returns a boolean and optional string parameter. Use `preExecute: true` in verb YAML when appropriate. |
| `execute(unit, targetPos, strParam, path, telegraph)` | Implements the actual gameplay effect. Default empty. Runs in a resumable coroutine. |
| `getCostAt(unit, endPos, targetPos)` | Action cost, default `0`. |
| `getDynamicName(unit, endPos, targetPos)` | Dynamic display name, default empty string. |
| `onPostUpdateUnit(unit, targetPos, strParam, path)` | Hook after base actor position and turn state update, before its final engine commit. |
| `shouldSetMetaLocations()` | Whether executor updates `last_unit` and `last_move_path`. Default `true`. |
| `generateOrders(unitId, canMove)` | Candidate AI orders. Default empty table. |
| `getScore(unitId, order)` | Score table for the AI. Default `{score = -1, introspection = {}}`. |

`canSeeTarget(targetPos)` uses `Wargroove.canPlayerSeeTile(-1, targetPos)`. Custom targeting predicates should apply the appropriate visibility check.

The native entry points end in `Entry`, for example `canExecuteEntry`, `preExecuteEntry`, and `executeEntry`. The base entry points resolve engine IDs to unit objects. The normal implementation of `canExecute` checks unit eligibility, destination eligibility, range and target eligibility. If the verb requires a target and none is supplied, it checks whether any valid target exists.

`doExecuteEntry` clears caches, invokes the custom `execute`, calls the unit-specific post-verb hook, retrieves the acting unit again, updates its position/facing and `hadTurn` from the move path and engine's `usesTurn` flag, calls `onPostUpdateUnit`, commits the actor, and reports the action for map triggers. Subclassing the base executor preserves these lifecycle steps.

### Grooves, items and other verbs

| Base module | Special behavior |
| --- | --- |
| `wargroove/verb` | Ordinary unit actions. |
| `wargroove/groove_verb` | Groove eligibility based on charge, current tier, charge consumption on post-update and AI score scaling. |
| `wargroove/mini_groove_verb` | Groove variant using `unit.miniGrooveId`. |
| `wargroove/item_verb` | Item action executor, map item consumption at path endpoint, shared item AI scoring. Inspect the specialized entry point for its lifecycle differences. |

A groove definition in `config/gameplay/grooves.yaml` supplies an ID, name, description, `grooveCostTier1`, `grooveCostTier2` and the verb ID. A unit class supplies `grooveId` (and a groove charge configuration). The corresponding `verbs.yaml` entry points to the Lua module derived from `GrooveVerb:new()`.

Useful groove methods include `getCurrentGrooveTier(unit)`, `canExecuteGroove(unit)`, `getGrooveId(unit)` and `consumeGroove(unit)`. `Wargroove.getGroove(id)` retrieves the config, whose `grooveCost` Lua array holds the tier costs. `getGroovePercentage(absoluteGroove, unit)` and `getAbsoluteGroove(percentageGroove, unit)` convert between charge and tier-relative percentages, where 100% is tier one and 200% is tier two. The default groove executor consumes the whole charge when finished.

The game has multiple item pathways. Consult `verbs/activate_item.lua`, `verbs/pickup.lua`, `wargroove/item_on_pickup.lua`, the actual item definition and the relevant `verbs/item_*.lua` implementation when extending an item.

### AI orders and scoring

For custom actions, the AI interface consists of candidate generation and scoring. Each candidate is a table of this form.

```lua
{
    targetPosition = targetPos,
    strParam = "",
    movePosition = destination,
    endPosition = destination
}
```

`movePosition` and `endPosition` are distinct fields used by actions that move again after using the verb. For ordinary actions they are commonly identical.

`getScore` returns a numeric score plus optional diagnostic components. For example, a stationary-only candidate generator for the healing verb could be implemented before its `return MyHeal`.

```lua
function MyHeal:generateOrders(unitId, canMove)
    local unit = Wargroove.getUnitById(unitId)
    local orders = {}
    for _, targetPos in ipairs(self:getTargets(unit, unit.pos, "")) do
        orders[#orders + 1] = {
            targetPosition = targetPos,
            strParam = "",
            movePosition = unit.pos,
            endPosition = unit.pos
        }
    end
    return orders
end

function MyHeal:getScore(unitId, order)
    local target = Wargroove.getUnitAt(order.targetPosition)
    if not target then
        return {score = -1, introspection = {}}
    end
    local maximum = target.unitClass.maxHealth
    local heal = math.min(maximum - target.health, math.ceil(maximum * 0.1))
    local score = heal / maximum
    return {score = score, introspection = {{key = "healing", value = score}}}
end
```

The example considers the unit's current tile only. Many shipped groove scripts consider candidate moves using `getTargetsInRange` and `getTargetsInRangeAfterMove`. Native AI helpers include `getAIUnitValue`, `getAIUnitValueWithHealth`, `getAILocationScore`, `getAIUnitRecruitScore`, `getBestUnitToRecruit`, `getAICanLookAhead`, `getAIBraveryBonus` and `getAIAttackBias`.

The Lua-source interface demonstrates customization of AI evaluation for individual verbs, scripted actions, restrictions and combat calculations. The native AI planner and turn scheduler are outside the inspected Lua source. A replacement AI controller would need to provide or otherwise obtain its own complete legal-action enumeration and integrate with the game's turn lifecycle.

## 6. Triggers and events

Map triggers are processed by `wargroove/events.lua`. Custom actions and conditions implemented in Lua can become available to map designers through YAML and an initialization module.

### Example custom trigger action

Implement the action in `assets_src/lua/initialized/my_triggers.lua`.

```lua
local Wargroove = require "wargroove/wargroove"
local Events = require "wargroove/events"
local Actions = {}

function Actions.init()
    Events.addToActionsList(Actions)
end

function Actions.populate(dst)
    dst["my_reset_turn"] = Actions.resetTurn
end

function Actions.resetTurn(context)
    local units = context:gatherUnits(2, 0, 1)
    for _, unit in ipairs(units) do
        unit.hadTurn = false
    end
    Wargroove.updateUnits(units)
end

return Actions
```

Declare the parameter types in `assets_src/config/gameplay/triggers/actions.yaml`.

```yaml
triggerActions:
  - id: my_reset_turn
    parameters:
      - type: unit_class_star
      - type: location_star
      - type: player_neutral_star
```

Add localization keys in `assets_src/config/strings/en-GB.yaml`.

```yaml
en-GB:
  trigger_action_name_my_reset_turn: "Reset Unit Turns"
  trigger_action_description_my_reset_turn: "Allows matching units to act again."
  trigger_action_readable_my_reset_turn: "Reset turns of {0} at {1} owned by {2}."
```

A custom condition uses `Events.addToConditionsList(Conditions)` in its `init()`, `Conditions.populate(dst)` to associate an ID with a function, and a callback returning a boolean. Its YAML root is `triggerConditions`, and localization keys are `trigger_condition_name_<id>`, `trigger_condition_description_<id>`, and `trigger_condition_readable_<id>`.

The shipped example implements both sides for storing and checking an arbitrary unit-state key. Its registration code is in `tolstoy_mod/assets_src/lua/initialized/actions.lua` and `conditions.lua`.

### Trigger context

Actions and conditions receive a `TriggerContext` object from `triggers/trigger_context.lua`. Parameter indices are zero-based and follow the YAML declaration order. `gatherUnits` takes **player, class, location indices**, hence `(2, 0, 1)` in the example.

| Context method | Result |
| --- | --- |
| `checkState(value)` | Whether the current engine event state equals the supplied string. |
| `getBoolean(i)`, `getInteger(i)`, `getString(i)` | Typed parameter conversion. |
| `getOperator(i)` | Comparison function, selected by parameter code (`==`, `~=`, `>`, `<`, `>=`, `<=`). |
| `getOperation(i)` | Set, add, subtract, multiply or divide function. |
| `getArithmeticOperation(i)`, `getBooleanOperation(i)` | Arithmetic and region Boolean-operation functions. |
| `getPlayerId(i)` | Converts `P1` to `0`, `current` to the trigger instance player, `neutral` to `-1`, `any` to `nil`. |
| `getUnitClass(i)`, `getLocation(i)`, `getItemClass(i)`, `getMapItem(i)` | Resolve a specified class, location or item. |
| `getVerb(i)`, `getTerrain(i)`, `getTeam(i)` | Other typed editor parameters. |
| `gatherUnits(playerIndex, unitClassIndex, locationIndex)` | Select matching units, including transported units. |
| `doGatherUnits(playerId, unitClass, location)` | Same operation using resolved values. |
| `gatherDeadUnits(playerIndex, unitClassIndex, locationIndex)` | Matching recent deaths. |
| `gatherItems(playerIndex, itemClassIndex, locationIndex)` | Matching map items. |
| `gatherVerbsUsed(playerIndex, unitClassIndex, locationIndex, verbIndex, targetIndex)` | Matching reported verb uses. |
| `gatherInteractionsUsed(playerIndex, unitClassIndex, locationIndex, targetIndex, verbIndex)` | Matching reported interactions. |
| `getMapFlag(i)`, `setMapFlag(i, value)`, `setMapFlagById(id, value)` | Map flags, exposed as booleans, stored numerically. |
| `getMapCounter(i)`, `setMapCounter(i, value)` | Map counters (default `0`). |
| `getCampaignFlag(i)`, `setCampaignFlag(i, value)` | Campaign flags. |

When selecting units, `doesPlayerMatch` matches the same ID, allied players, any player (`nil`), or negative IDs together. Use an explicit `unit.playerId == playerId` filter if you need exactly one owner. Unit class patterns include `*unit`, `*structure`, `*unit_structure`, `*commander`, and `*non_commander`. A class with an alias can match by alias.

### Event lifecycle

- `Events.startSession(matchState)` restores map flags, counters, campaign flags, party data and fired-trigger keys and builds the trigger function registries.
- `Events.getMatchState()` serializes the same match information.
- `Events.populateTriggerList()` loads native map triggers, built-in actions and conditions, then the additional registries populated by mods.
- `Wargroove.checkTriggers(state)` clears caches and enters `Events.checkEvents(state)`. The latter evaluates enabled triggers for their configured player instances and recurrence settings.
- Built-in conditions identify `startOfTurn`, `endOfTurn` and `endOfUnitTurn`. Other states tested in event dispatch are `startOfMatch`, `endOfMatch`, `startOfInteract` and `unitSelected`.
- `Events.runActions` calls enabled actions in sequence, yielding after each. Conditions return truthy or falsy values synchronously. Trigger action IDs and condition IDs must match their registered functions.
- Unit death, verb and interaction reports are tracked for event conditions. Built-in `unit_lost`, `unit_killed`, `unit_verb_used` and related conditions provide examples.

For a controller, a repeatable map trigger with a start-of-turn condition is one available entry point for a scripted turn routine. An end-of-unit-turn trigger can observe completed actions. The game engine decides when to call the event dispatcher. The shipped Lua modules do not expose a verified general-purpose per-frame callback or explicit `endTurn()` function.

## 7. Combat and critical-hit rules

`wargroove/combat.lua` is the Lua combat solver. It uses native weapon damage and terrain queries alongside Lua calculations, and supports actual combat and previews.

| Method | Purpose |
| --- | --- |
| `Combat:canUseWeapon(weapon, moved, delta, facing)` | Tests weapon range, movement restrictions, horizontal/vertical constraints and directionality. |
| `Combat:getBestWeapon(attacker, defender, delta, moved, facing)` | Returns the first applicable weapon with meaningful base damage, and its damage. |
| `Combat:getBaseDamage(attacker, defender, endPos)` | Base damage available from a hypothetical end position (requires facing). |
| `Combat:getDamage(attacker, defender, solveType, isCounter, attackerPos, defenderPos, attackerPath, isGroove, grooveWeaponIdOverride)` | Calculates the attack damage and critical indicator, subject to combat rules. |
| `Combat:solveDamage(weaponDamage, attackerEffectiveness, defenderEffectiveness, terrainDefenceBonus, randomValue, crit, multiplier)` | Numeric damage calculation for the supplied factors. |
| `Combat:solveRound(attacker, defender, solveType, isCounter, attackerPos, defenderPos, attackerPath)` | Returns resulting defender health and critical flag for one attack. |
| `Combat:solveCombat(attackerId, defenderId, attackerPath, solveType)` | Calculates a full attack and possible counterattack using native-backed unit state. |
| `Combat:getGrooveAttackerDamage(attacker, defender, solveType, attackerPos, defenderPos, attackerPath, weaponIdOverride)` | Estimate damage for a groove attack. |
| `Combat:getPassiveMultiplier(attacker, defender, attackerPos, defenderPos, path, isCounter, unitState)` | Evaluates the critical-hit condition and returns its multiplier or `1.0`. |

The combat source checks solve types `"random"`, `"average"`, `"crazy"`, `"simulationOptimistic"`, `"simulationPessimistic"` and `"aiSimulation"`. `solveCombat` returns fields including `attackerHealth`, `defenderHealth`, `attackerAttacked`, `defenderAttacked`, `hasCounter`, `hasAttackerCrit` and (when evaluated) `hasDefenderCrit`. The solver temporarily pushes the attacker's position from the supplied path, reapplies buffs for the hypothetical state, then restores the original position and buffs. It marks non-random solves as simulation via `Wargroove.setSimulating(true)`.

Use `Combat:solveCombat` to evaluate an attack and `Wargroove.startCombat` to actually request one. The solver computes results. Apply full verb targeting and movement legality checks before evaluating candidate attacks. The solver itself reads and briefly modifies cached state and can recalculate buffs.

### Critical-hit conditions

`wargroove/passive_conditions.lua` contains a registry returned by `getPassiveConditions()`. The key is the class's nonempty `aliasId`, otherwise its `critConditionId` if specified, otherwise its `unitClassId`. The callback receives a payload containing the following fields.

```text
attacker, defender, attackerPos, defenderPos, path, isCounter, unitState
```

Return `true` to use the attacker's configured `passiveMultiplier`. In a module under `lua/initialized/`, you can register a condition for a new class or replace an existing one.

```lua
local PassiveConditions = require "wargroove/passive_conditions"
local Rules = {}

function Rules.init()
    PassiveConditions:getPassiveConditions().my_class = function(payload)
        return payload.attacker.health == payload.attacker.unitClass.maxHealth
    end
end

return Rules
```

The example registers a condition keyed by `my_class`, which can match a class of that ID or a class configured with that critical-condition ID. Configure its `passiveMultiplier` in unit YAML. Predicates can be used repeatedly during tooltips and AI simulations, so avoid side effects in them.

The shipped example mod also demonstrates replacing `Combat.solveCombat` inside `init()`. For targeted changes, preserve the original result schema, position-stack handling, simulation flag and buff-recalculation behavior. A full replacement influences the game's predictions and actual resolution.

## 8. Unit lifecycle, buffs and blessings

`wargroove/wargroove.lua` dispatches a variety of callbacks, primarily on unit class IDs. These modules are useful for extending mechanics beyond a custom verb. Some expose a mutable function registry, while others only expose lookup functions. For those, an extension can wrap the getter or a higher-level dispatch point via initialization, preserving its existing behavior and calling convention.

| Module file under `lua/wargroove/` | Lookup or registry | Callback arguments |
| --- | --- | --- |
| `unit_pre_combat.lua` | `:getPreCombat(unitClassId)` | `(Wargroove, attacker, defender, isAttacker)` |
| `unit_post_combat.lua` | `:getPostCombat(unitClassId)` | `(Wargroove, unit, isAttacker, healthAfterCombat)` |
| `unit_pre_capture.lua` | `:getPreCapture(unitClassId)` | `(Wargroove, unit, playerId)` |
| `unit_post_capture.lua` | `:getPostCapture(unitClassId)` | `(Wargroove, unit, capturer, playerId)` |
| `unit_pre_verb.lua` | `:getPreVerb(unitClassId)` | `(Wargroove, unit, targetPos, strParam, path)` |
| `unit_post_verb.lua` | `:getPostVerb(unitClassId)` | `(Wargroove, unit, verb)` |
| `unit_on_turn.lua` | `:getOnTurn(unitClassId)` | `(Wargroove, unit)` |
| `unit_on_end_of_turn.lua` | `:getOnEndOfTurn(unitClassId)` | `(Wargroove, unit)` |
| `unit_state_conditional.lua` | `.getStateConditional(Wargroove, unit)` | `(Wargroove, unit, targetPos, strParam, path)` |
| `unit_buffs.lua` | `:getBuffs()`, `:getClearBuffs()` | `(Wargroove, unit)` |
| `unit_buff_spawns.lua` | `:getBuffSpawns()` | `(Wargroove, unit)` |
| `unit_buff_deaths.lua` | `:getBuffDeaths()` | `(Wargroove, unit)` |
| `item_on_pickup.lua` | `.getOnPickup(Wargroove, itemId)` | `(Wargroove, unit, targetPos, strParam, path)` |
| `player_blessings.lua` | `:getBlessing(Wargroove, blessingId)` | Condition/action functions typically `(Wargroove, playerId, unit)` for automatically applied effects. |

`Wargroove.prepareBuffs()` collects living units with registered application callbacks. `applyBuffs()` runs clear callbacks followed by apply callbacks. Buffs can be refreshed as caches are cleared and during combat simulations. A visual/status buff callback may therefore be called repeatedly. The generic `pushBuff(turns, unit, playerId, buffSpawnId, buffId, buffDeathId)` implementation creates an off-map `buff` unit linked to the target by custom state with a duration and callback IDs. `verbs/death_buff.lua` handles expiry and respawning for multi-turn buffs. Native unit modifiers and custom unit state are also used for temporary effects.

`registerPlayerBlessing(id, playerId)` registers a blessing and refreshes associated effects. `refreshPlayerBlessings()` iterates registered blessings and units, evaluates ID-suffixed `_condition` and `_action` callbacks, and records applied blessing IDs on the unit. There are additional scripted blessing effects in `player_blessings.lua`.

## 9. Coroutines, presentation and debugging

`wargroove/resumable.lua` runs action functions as Lua coroutines. The engine resumes suspended execution with a time value. `Wargroove.waitFrame()` yields once. `Wargroove.waitTime(seconds)` yields repeatedly while subtracting the supplied time increments. Calling these outside of a resumable action context may fail. Predicates and scoring functions should return directly.

The following presentation functions appear in verbs and trigger actions.

| Function | Purpose |
| --- | --- |
| `showMessage(message)`, `showDialogueBox(...)`, `showTutorialBox(...)` | Display game messages and dialogue. |
| `trackCameraTo(pos, noDelay)` | Track to a map position and yield while tracking. |
| `lockTrackCamera(unitId)`, `unlockTrackCamera()` | Follow a unit or restore free camera. |
| `spawnMapAnimation(pos, radius, name, sequence, layer, offset, facing)` | Spawn an existing animation asset if the relevant area is currently visible. Radius is used for visibility, with optional animation sequence, layer, offset and facing. |
| `playUnitAnimation(unitId, sequence, thenLoop)` | Play an animation sequence and optionally loop another (default `idle`). |
| `playUnitAnimationOnce(unitId, sequence)` | Play once. |
| `playMapSound(sound, pos)`, `playPositionlessSound(sound)` | Play positional or global audio. |
| `moveUnitToOverride(unitId, endPos, offsetX, offsetY, speed, interpolation)` | Scripted motion override. Interpolation defaults to `linear`. |
| `isLuaMoving(unitId)` | Check whether scripted movement is ongoing. |
| `playGrooveCutscene(unitId, tier, verb, commanderOverride)` | Play groove cutscene and yield once. |
| `setFacingOverride(unitId, newFacing)`, `unsetFacingOverride(unitId)` | Change/clear presentation facing. |
| `selectTarget()`, `waitingForSelectedTarget()`, `getSelectedTarget()` | Interactive target selection, used in pre-execution. |
| `displayTarget(targetPos)`, `clearDisplayTargets()` | Target indicators. |
| `openRecruitMenu(...)`, `recruitMenuIsOpen()`, `popRecruitedUnitClass()` | Asynchronous menu-style selection and result retrieval. |

The example mod's `pet.lua` illustrates waiting for scripted movement to complete. Pre-execution functions can yield while the player makes a selection and return the selection encoded as `strParam`. `Verb:parseTargets(strParam)` decodes semicolon-separated `x,y` pairs. `Wargroove.positionsToString` and `stringToPositions` encode/decode unit-ID-to-position maps.

The shipped scripts use `print(...)` and `Wargroove.tableToString(value)` for debugging. The serialization helper recursively visits tables and has no cycle protection. `randomInteger(str, min, max)`, `randomIntegerFromTable(values, min, max)` and `pseudoRandomFromString(str)` are native-backed seeded random helpers used by existing combat and effect scripts. Prefer stable inputs and explicit ordering for match logic that needs reproducible results. `Wargroove.isSimulating()` is useful when a callback is also used for an AI or preview computation.

The installed modding source verifies engine-mediated gameplay actions and queries. It does not establish the Lua runtime's access to filesystem APIs, network sockets, subprocesses, or external agent communication. Those capabilities, the mod installation/activation procedure under Proton and the behavior of native-only calls would require runtime testing.

## 10. Complete `Wargroove` module signature index

The following 329 exported functions were extracted from `original_assets/lua/wargroove/wargroove.lua` in this installation. The line numbers refer to the installed source file. The list includes internal engine entry points and cache helpers, as well as mod-facing functions. Signatures preserve the dot/colon calling convention. Consult the implementation for native argument and return-value details.

### Cache management, simulation and lifecycle dispatch

| Signature | Source line |
| --- | ---: |
| `Wargroove.clearUnitPositionCache()` | 59 |
| `Wargroove.clearPlayerCache()` | 63 |
| `Wargroove.setSimulating(newValue)` | 70 |
| `Wargroove.isSimulating()` | 74 |
| `Wargroove.prepareBuffs()` | 81 |
| `Wargroove.applyBuffs()` | 113 |
| `Wargroove.doPreCapture(unitId, playerId)` | 135 |
| `Wargroove.doPreCombat(attackerId, defenderId)` | 147 |
| `Wargroove:doPostCombat(unitId, isAttacker, healthAfterCombat)` | 169 |
| `Wargroove:doPostCapture(unitId, capturerId, playerId)` | 181 |
| `Wargroove:doOnTurn(unitId)` | 203 |
| `Wargroove:doOnEndOfTurn(unitId)` | 215 |
| `Wargroove.doPostVerb(unitId, verb)` | 227 |
| `Wargroove:doPreVerb(unitId, verb, targetPos, strParam, path)` | 239 |
| `Wargroove:doStateConditionals(unitId, verb, targetPos, strParam, path)` | 255 |
| `Wargroove.clearCaches()` | 271 |

### Unit data, teams, combat, spawning and money

| Signature | Source line |
| --- | ---: |
| `Wargroove.pushBuff(turns, unit, playerId, buffSpawnId, buffId, buffDeathId)` | 325 |
| `Wargroove.getWeapon(weaponId, unitClassId, unitId)` | 342 |
| `Wargroove.getAllUnitIds()` | 346 |
| `Wargroove.getUnitClass(unitClassId, unitId)` | 350 |
| `Wargroove.getGroovePercentage(absoluteGroove, unit)` | 368 |
| `Wargroove.getAbsoluteGroove(percentageGroove, unit)` | 383 |
| `Wargroove.getUnitById(unitId)` | 395 |
| `Wargroove.getUnitIdAtXY(x, y)` | 446 |
| `Wargroove.setUnitIdAtXY(x, y, unitId)` | 451 |
| `Wargroove.getUnitIdAt(pos)` | 457 |
| `Wargroove.getUnitAtXY(x, y)` | 462 |
| `Wargroove.getUnitAt(pos)` | 467 |
| `Wargroove.getMapItemIdAt(x, y)` | 471 |
| `Wargroove.getMapItemAt(pos)` | 475 |
| `Wargroove.getMapItemsAtLocation(location)` | 479 |
| `Wargroove.getGizmoAt(pos)` | 504 |
| `Wargroove.getPlayerTeam(playerId)` | 528 |
| `Wargroove.getPlayerChildOf(playerId)` | 532 |
| `Wargroove.setPlayerTeam(playerId, teamId)` | 537 |
| `Wargroove.setPlayerColour(playerId, colour)` | 543 |
| `Wargroove.setPlayerCommander(playerId, commander)` | 548 |
| `Wargroove.areAllies(playerId1, playerId2)` | 554 |
| `Wargroove.areEnemies(playerId1, playerId2)` | 559 |
| `Wargroove.isNeutral(playerId)` | 569 |
| `Wargroove.startCombat(attacker, defender, path, combatType)` | 574 |
| `Wargroove.startCapture(attacker, defender, attackerPos)` | 584 |
| `Wargroove.pickupItem(unit, itemId)` | 593 |
| `Wargroove.equipItem(unit, itemId)` | 598 |
| `Wargroove.unequipItem(unit)` | 602 |
| `Wargroove.dropItem(unit, pos)` | 606 |
| `Wargroove.getKillRewardMultiplier()` | 610 |
| `Wargroove.setKillRewardMultiplier(multiplier)` | 614 |
| `Wargroove.spawnUnit(playerId, pos, unitType, turnSpent, startAnimation, startingState, factionOverride, ignoreBuffSpawns, skinColour, mapFacing)` | 619 |
| `Wargroove.spawnUnitInside(playerId, pos, unitType, startingState, factionOverride)` | 639 |
| `Wargroove.updateUnit(unit, preventDeathReport)` | 647 |
| `Wargroove.updateUnits(units)` | 653 |
| `Wargroove.removeUnit(unitId)` | 661 |
| `Wargroove.doLuaDeathCheck(unitId, waitForContinue)` | 666 |
| `Wargroove.changeMoney(playerId, delta)` | 674 |
| `Wargroove.setMoney(playerId, value)` | 680 |
| `Wargroove.getMoney(playerId)` | 685 |
| `Wargroove.canStandAt(unitClass, pos)` | 690 |
| `Wargroove.hasCompatibleMovementType(unitClass, pos)` | 695 |
| `Wargroove.isWater(pos)` | 700 |
| `Wargroove.isGround(pos)` | 704 |
| `Wargroove.setPlayerSkipStatus(playerId, skip)` | 708 |

### Hypothetical positions, range, terrain and player units

| Signature | Source line |
| --- | ---: |
| `Wargroove.logAnalyticsAction(action, param1, param2, param3, amount)` | 712 |
| `Wargroove.pushUnitPos(unit, pos)` | 718 |
| `Wargroove.popAllUnitPos()` | 738 |
| `Wargroove.popUnitPos()` | 745 |
| `Wargroove.getTargetsInRangeAfterMove(unit, endPos, pos, range, targetType)` | 753 |
| `Wargroove.getTerrainTargetsAround(pos, terrainType)` | 760 |
| `Wargroove.getTargetsInRange(pos, range, targetType)` | 784 |
| `Wargroove.getTargetsInRangeSquare(pos, range, targetType)` | 816 |
| `Wargroove.getWeaponDamage(weapon, attacker, defender)` | 845 |
| `Wargroove.getWeaponDamageForceGround(weaponId, attacker, defender)` | 850 |
| `Wargroove.isAnybodyElseAt(unit, pos)` | 855 |
| `Wargroove.loadInTransport(transport, unit)` | 865 |
| `Wargroove.unloadFromTransport(transport, unit, position)` | 870 |
| `Wargroove.getTerrainByName(name)` | 874 |
| `Wargroove.getTerrainNameAt(pos)` | 878 |
| `Wargroove.getTerrainDefenceAt(pos)` | 882 |
| `Wargroove.isTerrainImpassableAt(pos)` | 886 |
| `Wargroove.getBaseSkyDefence()` | 890 |
| `Wargroove.getSkyDefenceAt(pos)` | 895 |
| `Wargroove.getTerrainMovementCostAt(pos)` | 899 |
| `Wargroove.getBaseTerrainDefenceAt(pos)` | 903 |
| `Wargroove.getValueFromCache(cache, cacheKey)` | 907 |
| `Wargroove.putValueIntoCache(cache, cacheKey, result)` | 916 |
| `Wargroove.setTerrainDefenceAt(pos, newDefence)` | 921 |
| `Wargroove.setSkyDefenceAt(pos, newDefence)` | 925 |
| `Wargroove.clearCounterModifiers()` | 929 |
| `Wargroove.setCounterModifierAt(pos, modifier)` | 933 |
| `Wargroove.getCounterModifierAt(pos)` | 937 |
| `Wargroove.getAllUnitIdsForPlayer(playerId, includeChildren)` | 946 |
| `Wargroove.getAllUnitsOfType(playerId, unitType)` | 950 |
| `Wargroove.getAllUnitsForPlayer(playerId, includeChildren)` | 955 |
| `Wargroove.getCommanderUnitsForPlayer(playerId)` | 960 |

### Configurations, locations, modifiers and blessings

| Signature | Source line |
| --- | ---: |
| `Wargroove.getCurrentWeather()` | 974 |
| `Wargroove.getGroove(grooveId)` | 979 |
| `Wargroove.getItem(itemId)` | 983 |
| `Wargroove.getMapItemById(id)` | 987 |
| `Wargroove.getMapTriggers()` | 991 |
| `Wargroove.rewardCrystals(amount)` | 995 |
| `Wargroove.setPlayerCounter(id, amount)` | 999 |
| `Wargroove.getPlayerCounter(id)` | 1003 |
| `Wargroove.checkConquestUnlock(id)` | 1007 |
| `Wargroove.unlockUnlock(id)` | 1011 |
| `Wargroove.unlockAchievement(id)` | 1015 |
| `Wargroove.getLocationById(locationId)` | 1020 |
| `Wargroove.getLocationByName(locationName)` | 1035 |
| `Wargroove.findPlaceInLocation(location, unitClassId)` | 1050 |
| `Wargroove.findCentreOfLocation(location)` | 1085 |
| `Wargroove.getLocationIdsAt(x, y)` | 1098 |
| `Wargroove.setMetaLocation(name, pos)` | 1102 |
| `Wargroove.setMetaLocationArea(name, area)` | 1109 |
| `Wargroove.setMetaUnitClass(name, unitClass)` | 1114 |
| `Wargroove.reportUnitRecruited(unitId, unitClass)` | 1118 |
| `Wargroove.reportItemPurchased(unitId, itemClass)` | 1122 |
| `Wargroove.getMetaUnitClass(name)` | 1127 |
| `Wargroove.setLocationArea(id, area)` | 1133 |
| `Wargroove.getUnitsAtLocation(location)` | 1138 |
| `Wargroove.getGizmosAtLocation(location)` | 1163 |
| `Wargroove.activateFlood(location, terrain)` | 1187 |
| `Wargroove.spawnItem(location, item)` | 1191 |
| `Wargroove.spawnItemAt(item, pos)` | 1195 |
| `Wargroove.consumeItemAt(pos)` | 1199 |
| `Wargroove.unitAction(selectableUnitIds, endPositions, targetPositions, action, usesTurn, ignoreRange, ignoreTerrainSpeed, param)` | 1203 |
| `Wargroove.setTerrainType(pos, terrain, removeDecorations)` | 1207 |
| `Wargroove.setUnitModifier(id, stat, value, duration)` | 1211 |
| `Wargroove.getUnitModifier(id, stat, value)` | 1215 |
| `Wargroove.pushUnitClassModifier(unitId, modifierId)` | 1219 |
| `Wargroove.popUnitClassModifier(unitId, modifierId)` | 1223 |
| `Wargroove.registerPlayerBlessing(id, playerId)` | 1227 |
| `Wargroove.refreshPlayerBlessings()` | 1232 |
| `Wargroove.doesUnitHaveBlessing(unit, blessingId)` | 1260 |
| `Wargroove.getBlessingFormation(blessingId)` | 1270 |
| `Wargroove.getBlessingFunds(blessingId)` | 1274 |

### Turn information, presentation, random values and visibility

| Signature | Source line |
| --- | ---: |
| `Wargroove.getTurnNumber()` | 1278 |
| `Wargroove.getCurrentPlayerId()` | 1283 |
| `Wargroove.startCutscene(id)` | 1288 |
| `Wargroove.giveVictory(playerId)` | 1293 |
| `Wargroove.eliminate(playerId)` | 1298 |
| `Wargroove.waitFrame()` | 1303 |
| `Wargroove.waitTime(time)` | 1308 |
| `Wargroove.getNumberOfOpponents(playerId)` | 1316 |
| `Wargroove.showMessage(string)` | 1321 |
| `Wargroove.showDialogueBox(expression, character, message, shout, decisions, type, instant, name, playerColour)` | 1326 |
| `Wargroove.showTutorialBox(icon, title, message, instant)` | 1331 |
| `Wargroove.showLocationBox(title, message, instant)` | 1336 |
| `Wargroove.playShout(shout, character)` | 1341 |
| `Wargroove.getMapVariables(id)` | 1347 |
| `Wargroove.trackCameraTo(pos, noDelay)` | 1352 |
| `Wargroove.lockTrackCamera(unitId)` | 1364 |
| `Wargroove.unlockTrackCamera()` | 1368 |
| `Wargroove.spawnMapAnimation(pos, radius, name, sequence, layer, offset, facing)` | 1372 |
| `Wargroove.spawnPaletteSwappedMapAnimation(pos, radius, name, playerId, sequence, layer, offset)` | 1378 |
| `Wargroove.playGrooveChargeUp(pos, playerId)` | 1384 |
| `Wargroove.playUnitAnimation(unitId, sequence, thenLoop)` | 1392 |
| `Wargroove.playItemAnimation(itemId, sequence)` | 1396 |
| `Wargroove.playUnitAnimationOnce(unitId, sequence)` | 1400 |
| `Wargroove.playUnitDeathAnimation(unitId)` | 1404 |
| `Wargroove.randomIntegerFromTable(values, min, max)` | 1408 |
| `Wargroove.randomInteger(str, min, max)` | 1416 |
| `Wargroove.pseudoRandomFromString(str)` | 1420 |
| `Wargroove.isRNGEnabled()` | 1424 |
| `Wargroove.canPlayerSeeTile(player, tile)` | 1428 |
| `Wargroove.canAIPlayerSeeTile(player, tile)` | 1432 |
| `Wargroove.canPlayerSeeUnit(player, unitId)` | 1436 |
| `Wargroove.canCurrentlySeeTile(tile)` | 1440 |
| `Wargroove.canCurrentlySeeArea(centre, radius)` | 1444 |
| `Wargroove.canPlayerRecruit(player, unitClassId)` | 1461 |

### AI configuration, tutorials, menus and effects

| Signature | Source line |
| --- | ---: |
| `Wargroove.setAIProfile(player, profile)` | 1466 |
| `Wargroove.setDaytime(daytime)` | 1470 |
| `Wargroove.setWeather(weather, daysAhead)` | 1474 |
| `Wargroove.setAIRestriction(unitId, restriction, value)` | 1479 |
| `Wargroove.hasAIRestriction(unitId, restriction)` | 1483 |
| `Wargroove.forceAction(selectableUnitIds, endPositions, targetPositions, action, autoEnd, expression, commander, dialogue, name)` | 1487 |
| `Wargroove.forceOpenTutorial(tutorialId, selectableTargets, expression, commander, dialogue, mapFlag, mapFlagValue, name)` | 1491 |
| `Wargroove.queueForceAction(selectableUnitIds, endPositions, targetPositions, action, autoEnd, expression, commander, dialogue, name)` | 1495 |
| `Wargroove.queueForceOpenTutorial(tutorialId, selectableTargets, expression, commander, dialogue, mapFlag, mapFlagValue, name)` | 1499 |
| `Wargroove.addTutorial(tutorialId, selectableTargets, mapFlag, mapFlagValue)` | 1503 |
| `Wargroove.playMapSound(sound, pos)` | 1507 |
| `Wargroove.playPositionlessSound(sound)` | 1511 |
| `Wargroove.playCutsceneSFX(sound, pos)` | 1515 |
| `Wargroove.playPositionlessCutsceneSFX(sound)` | 1519 |
| `Wargroove.openRecruitMenu(player, recruitBaseId, recruitBasePos, unitClassId, units, costMultiplier, unbannableUnits, factionOverride, discount)` | 1523 |
| `Wargroove.openItemPickMenu(player, items)` | 1527 |
| `Wargroove.recruitMenuIsOpen()` | 1531 |
| `Wargroove.popRecruitedUnitClass()` | 1535 |
| `Wargroove.openBlessingPickMenu(player, blessingGroup, number, title, type)` | 1539 |
| `Wargroove.blessingPickMenuIsOpen()` | 1543 |
| `Wargroove.popBlessingPicked()` | 1547 |
| `Wargroove.popAdditionalBlessingPicked()` | 1551 |
| `Wargroove:getBlessing(blessingId)` | 1555 |
| `Wargroove.itemPickMenuIsOpen()` | 1559 |
| `Wargroove.popItemPickedClass()` | 1563 |
| `Wargroove.openUnloadMenu(usedUnits)` | 1568 |
| `Wargroove.unloadMenuIsOpen()` | 1572 |
| `Wargroove.getUnloadedUnitId()` | 1576 |
| `Wargroove.getUnloadVerb()` | 1580 |
| `Wargroove.finishVerbPreExecute(shouldExecute, strParam)` | 1584 |
| `Wargroove.cancelVerbExecute()` | 1588 |
| `Wargroove.selectTarget()` | 1592 |
| `Wargroove.waitingForSelectedTarget()` | 1596 |
| `Wargroove.getSelectedTarget()` | 1600 |
| `Wargroove.setSelectedTarget(targetPos)` | 1604 |
| `Wargroove.clearSelectedTarget()` | 1608 |
| `Wargroove.displayTarget(targetPos)` | 1612 |
| `Wargroove.clearDisplayTargets()` | 1616 |
| `Wargroove.showMovementArrow()` | 1620 |
| `Wargroove.hideMovementArrow()` | 1624 |
| `Wargroove.getSelectedDecision()` | 1628 |
| `Wargroove.displayBuffVisualEffect(parentId, playerId, animation, startSequence, alpha, effectPositions, layer, offset, startSequenceIsLooping, swapPlayerColour)` | 1632 |
| `Wargroove.displayBuffVisualEffectAtPosition(parentId, position, playerId, animation, startSequence, alpha, effectPositions, layer, offset, startSequenceIsLooping)` | 1637 |
| `Wargroove.clearBuffVisualEffect(parentId)` | 1641 |
| `Wargroove.setBuffVisualEffectsOwner(oldParentId, newParentId)` | 1645 |
| `Wargroove.playBuffVisualEffectSequence(unitId, position, animation, newSequence)` | 1649 |
| `Wargroove.playBuffVisualEffectSequenceOnce(unitId, position, animation, newSequence)` | 1653 |

### AI scoring, scripted movement, cutscenes and interaction

| Signature | Source line |
| --- | ---: |
| `Wargroove.getBestUnitToRecruit(fromUnits, unbannableUnits)` | 1657 |
| `Wargroove.getAIUnitRecruitScore(unitClassId, position)` | 1661 |
| `Wargroove.getAILocationScore(unitClassId, position)` | 1665 |
| `Wargroove.getAIUnitValue(unitId, position)` | 1669 |
| `Wargroove.getAICanLookAhead(unitId)` | 1673 |
| `Wargroove.getAIUnitValueWithHealth(unitId, position, health)` | 1677 |
| `Wargroove.getAIBraveryBonus()` | 1681 |
| `Wargroove.getAIAttackBias()` | 1685 |
| `Wargroove.moveUnitToOverride(unitId, endPos, offsetX, offsetY, speed, interpolation)` | 1689 |
| `Wargroove.isLuaMoving(unitId)` | 1693 |
| `Wargroove.spawnUnitEffect(parentUnitId, referenceUnitId, name, sequence, startAnimation, inFront, paletteSwap)` | 1697 |
| `Wargroove.deleteUnitEffect(entityId, endAnimation)` | 1702 |
| `Wargroove.deleteUnitEffectByAnimation(parentUnitId, animation, endAnimation)` | 1706 |
| `Wargroove.hasUnitEffect(parentUnitId, animation)` | 1715 |
| `Wargroove.setIsUsingGroove(unitId, isUsing)` | 1719 |
| `Wargroove.setIsUsingItem(unitId, isUsing)` | 1723 |
| `Wargroove.playGrooveCutscene(unitId, tier, verb, commanderOverride)` | 1727 |
| `Wargroove.playGrooveCutsceneForCharacter(character)` | 1732 |
| `Wargroove.playIntroductionForCharacter(character, shout, name, title)` | 1738 |
| `Wargroove.playGrooveEffect()` | 1743 |
| `Wargroove.setVisibleOverride(unitId, visible)` | 1747 |
| `Wargroove.unsetVisibleOverride(unitId)` | 1751 |
| `Wargroove.setShadowVisible(unitId, visible)` | 1755 |
| `Wargroove.unsetShadowVisible(unitId)` | 1759 |
| `Wargroove.playCutscene(cutsceneId)` | 1763 |
| `Wargroove.isCutscenePlaying()` | 1772 |
| `Wargroove.setFacingOverride(unitId, newFacing)` | 1776 |
| `Wargroove.unsetFacingOverride(unitId)` | 1780 |
| `Wargroove.highlightLocation(location, highlightId, colour, hideOnSelection, hideOnAction, showOnUnitSelection, showOnEndPosSelection, showOnActionSelected)` | 1784 |
| `Wargroove.setLocationProperties(location, isAIObstacle, isObstacle, isInteractable)` | 1788 |
| `Wargroove.displayMovementGrid(target)` | 1792 |
| `Wargroove.hideMovementGrid()` | 1796 |
| `Wargroove.setProtagonist(unit, isProtagonist)` | 1800 |
| `Wargroove.openCodex(codexEntry)` | 1804 |
| `Wargroove.setCutsceneMode(active)` | 1808 |
| `Wargroove.isConquestMode()` | 1812 |
| `Wargroove.getConquestDifficulty()` | 1816 |

### Native callbacks, match state, objectives and remaining engine queries

| Signature | Source line |
| --- | ---: |
| `Wargroove.setTurnInfo(turnNumber, currentPlayerId)` | 1822 |
| `Wargroove.checkTriggers(state)` | 1830 |
| `Wargroove.checkConditions(conditions)` | 1839 |
| `Wargroove.runActions(actions)` | 1847 |
| `Wargroove.areIntroEventsSkippable()` | 1858 |
| `Wargroove.setMapFlag(flagId, value)` | 1862 |
| `Wargroove.reportUnitDeath(id, attackerId, attackerPlayerId, attackerUnitClass)` | 1869 |
| `Wargroove.reportVerbUsed(id, verb, isGrooveVerb, targetPos, strParam, path)` | 1884 |
| `Wargroove.reportInteractionUsed(id, verb, targetPos, path)` | 1891 |
| `Wargroove.isPlayerVictorious(playerId)` | 1898 |
| `Wargroove.getNumberOfStars()` | 1902 |
| `Wargroove.getNumberOfStarsAfterVictory(turnN)` | 1906 |
| `Wargroove.fulfillBonusObjective(bonusTriggerId)` | 1910 |
| `Wargroove.failBonusObjective(bonusTriggerId)` | 1914 |
| `Wargroove.resumeExecution(time)` | 1918 |
| `Wargroove.chooseFish(unitPos)` | 1925 |
| `Wargroove.chooseBird(unitPos)` | 1929 |
| `Wargroove.openFishingUI(unitPos, fishId, tier)` | 1933 |
| `Wargroove.isLocalPlayer(playerId)` | 1937 |
| `Wargroove.getNumPlayers(independentOnly)` | 1941 |
| `Wargroove.playCredits(creditsType)` | 1945 |
| `Wargroove.setMatchSeed(matchSeed)` | 1949 |
| `Wargroove.revealFogOfWar(playerId, locationId, visible)` | 1953 |
| `Wargroove.updateFogOfWar(matchseed)` | 1957 |
| `Wargroove.changeObjective(objective)` | 1961 |
| `Wargroove.showObjective()` | 1965 |
| `Wargroove.showConstantObjective()` | 1969 |
| `Wargroove.hideConstantObjective()` | 1973 |
| `Wargroove.updateConstantObjective(message, replacement, replacementTwo)` | 1977 |
| `Wargroove.moveLocationTo(locationId, position)` | 1981 |
| `Wargroove.setMapMusic(music, intensity)` | 1985 |
| `Wargroove.getMapSize()` | 1989 |
| `Wargroove.isHuman(playerId)` | 1993 |
| `Wargroove.setDifficulty(dmgMult)` | 1997 |
| `Wargroove.getDamageMultiplier()` | 2001 |
| `Wargroove.isExecutingScript()` | 2005 |
| `Wargroove.getNetworkVersion()` | 2009 |
| `Wargroove.setUnitState(unit, key, value)` | 2013 |
| `Wargroove.getUnitState(unit, key)` | 2027 |
| `Wargroove.notifyEvent(event, playerId)` | 2036 |
| `Wargroove.getOrderId()` | 2040 |
| `Wargroove.setThreatMap(unitId, threats)` | 2044 |
| `Wargroove.getBiome()` | 2048 |
| `Wargroove.getSplashEffect()` | 2052 |
| `Wargroove.fadeStage(direction, time, belowHUD)` | 2056 |
| `Wargroove.showMapUI(show)` | 2064 |
| `Wargroove.showInteractionsMenu(verbs)` | 2068 |
| `Wargroove.interactionsMenuIsOpen()` | 2072 |
| `Wargroove.getInteractionsVerb()` | 2076 |
| `Wargroove.setInteractTarget(targetPos)` | 2080 |
| `Wargroove.refreshObstacles()` | 2088 |
| `Wargroove.selectProtagonist()` | 2092 |
| `Wargroove.screenshake(duration, offset, speed)` | 2096 |
| `Wargroove.canRenameUnit(unitId)` | 2100 |
| `Wargroove.showRenameWindow(unitId)` | 2104 |

### Push/pull, utility functions and garbage collection

| Signature | Source line |
| --- | ---: |
| `Wargroove.isValidPushPullTarget(unit, pushCommanders)` | 2110 |
| `Wargroove.getPushPullResult(originPos, targetPos, direction, isPreview, pushCommanders)` | 2127 |
| `Wargroove.isPushPullBreakPosition(pos, unit)` | 2214 |
| `Wargroove.doesUnitHaveTag(unit, tags)` | 2259 |
| `Wargroove.untangleKraken(unit)` | 2272 |
| `Wargroove.processPushPullResult(pusher, pushResults, pushDamage, collisionDamage)` | 2305 |
| `Wargroove.batchProcessPushPullResult(pusher, pushResult, pushDamage, collisionDamage, speed)` | 2350 |
| `Wargroove.finalizeBatchPushPullResults(pusher, pushResults, pushDamage, collisionDamage)` | 2368 |
| `Wargroove.createTargetArrowFromPushPullResult(pushPullResult)` | 2395 |
| `Wargroove.getFacing(unit, targetPos)` | 2427 |
| `Wargroove.getTroopUnitClasses()` | 2439 |
| `Wargroove.isInList(value, list)` | 2443 |
| `Wargroove.indexInList(value, list)` | 2453 |
| `Wargroove.unitIdsToString(ids)` | 2463 |
| `Wargroove.stringToTable(str)` | 2476 |
| `Wargroove.stringToUnitIds(str)` | 2495 |
| `Wargroove.splitString(str, sep)` | 2514 |
| `Wargroove.positionsToString(positions)` | 2534 |
| `Wargroove.stringToPositions(strParam)` | 2549 |
| `Wargroove.tableToString(o)` | 2582 |
| `Wargroove.runGC(verbose)` | 2599 |
| `Wargroove.reportGC()` | 2613 |

## 11. Source references

Paths are relative to the installed `modpacker_bin/` directory. For implementation details, start with the following files.

- `original_assets/lua/wargroove/wargroove.lua` — Engine wrapper and unit data model.
- `original_assets/lua/wargroove/verb.lua` — Action interface and entry points.
- `original_assets/lua/wargroove/groove_verb.lua` — Groove charge and scoring.
- `original_assets/lua/wargroove/item_verb.lua` — Item action lifecycle.
- `original_assets/lua/wargroove/mini_groove_verb.lua` — Mini groove behavior.
- `original_assets/lua/wargroove/combat.lua` — Combat solver and damage predictions.
- `original_assets/lua/wargroove/passive_conditions.lua` — Critical-hit predicate registry.
- `original_assets/lua/wargroove/events.lua` — Trigger registration, dispatch and session state.
- `original_assets/lua/triggers/trigger_context.lua` — Trigger parameters and selectors.
- `original_assets/lua/triggers/actions.lua` — Built-in trigger actions, including `unitAction`.
- `original_assets/lua/triggers/conditions.lua` — Built-in trigger conditions.
- `original_assets/lua/verbs/attack.lua` — Attack targeting and engine execution.
- `original_assets/lua/verbs/recruit.lua` — Recruitment checks, pricing and spawning.
- `original_assets/lua/verbs/groove_heal_aura.lua` — Groove targeting and AI scoring.
- `original_assets/lua/wargroove/resumable.lua` — Coroutine scheduling.
- `original_assets/config/gameplay/verbs.yaml` — Verb configuration schema and existing definitions.
- `original_assets/config/gameplay/units/soldier.yaml` — Example base unit and weapon data.
- `template_mod/manifest.yaml` — Mod metadata skeleton.
- `template_mod/asset_manifest.yaml` — Packed asset groups.
- `tolstoy_mod/assets_src/lua/initialized/combat.lua` — Example shared combat method override.
- `tolstoy_mod/assets_src/lua/initialized/passive_conditions.lua` — Example critical-hit predicate override.
- `tolstoy_mod/assets_src/lua/initialized/actions.lua` — Example custom trigger action.
- `tolstoy_mod/assets_src/lua/initialized/conditions.lua` — Example custom trigger condition.
- `tolstoy_mod/assets_src/lua/verbs/pet.lua` — Example custom verb and scripted animation.
- `tolstoy_mod/assets_src/lua/verbs/groove_tolstoy.lua` — Example custom groove and AI orders.
- `tolstoy_mod/assets_src/config/gameplay/units/new_soldier.yaml` — Example existing-unit modification.

The installed `original_assets/license.txt` identifies the shipped modding assets as licensed under Creative Commons Attribution-NonCommercial 4.0 International (Chucklefish Wargroove 2 modding assets). This reference summarizes the interface and supplies original illustrative code.
