-- Exercise per-slot dispatch and save/restore without a running game engine.
local actingPlayer = 0
local decisions = {1, 0, 1, 1}
local prompts = 0
local calls = {}
local saved = {mapCounters={{id=7, value=9}}}
local Wargroove = {
    getNumPlayers = function() return 3 end,
    isHuman = function(player) return player == 0 end,
    isConquestMode = function() return false end,
    getCurrentPlayerId = function() return actingPlayer end,
    getTurnNumber = function() return 1 end,
    showDialogueBox = function(_, _, _, _, choices)
        assert(#choices == 2)
        prompts = prompts + 1
    end,
    getSelectedDecision = function() return assert(decisions[prompts]) end
}
local Events = {
    startSession = function(state) saved = state end,
    getMatchState = function()
        local result = {mapCounters={}}
        for _, counter in ipairs(saved.mapCounters) do
            result.mapCounters[#result.mapCounters+1] = counter
        end
        return result
    end,
    doCheckEvents = function() end
}
local function agent(name)
    return {id=name, name=name, controller={playTurn=function(player)
        calls[#calls+1] = name .. ':' .. player
    end}}
end
package.loaded['wargroove/wargroove'] = Wargroove
package.loaded['wargroove/events'] = Events
package.loaded['schnitty_ai/roster'] = {agent('Vanguard'), agent('Second'), {id='builtin',name='Built-in AI'}}
local init = assert(loadfile('schnitty_ai/assets_src/lua/initialized/schnitty_ai_init.lua'))()
init.init()
Events.startSession(saved)
Events.doCheckEvents('startOfMatch')
assert(prompts == 4)
Events.doCheckEvents('startOfTurn') -- human slot
actingPlayer = 1
Events.doCheckEvents('startOfTurn')
Events.doCheckEvents('startOfTurn') -- duplicate event
actingPlayer = 2
Events.doCheckEvents('startOfTurn') -- native AI
assert(#calls == 1 and calls[1] == 'Second:1')
local matchState = Events.getMatchState()
assert(#matchState.mapCounters == 3)
assert(matchState.mapCounters[1].id == 7 and matchState.mapCounters[1].value == 9)
Events.startSession(matchState)
assert(#saved.mapCounters == 1, 'Roster counters must stay out of the map trigger context')
actingPlayer = 1
Events.doCheckEvents('startOfTurn')
actingPlayer = 2
Events.doCheckEvents('startOfTurn')
assert(prompts == 4, 'Restored choices must not show another prompt')
assert(#calls == 2 and calls[2] == 'Second:1')
print('Roster selection, native fallback, and saved-match restoration passed.')
