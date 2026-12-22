local Wargroove = require "wargroove/wargroove"
local Events = require "wargroove/events"
local Roster = require "schnitty_ai/roster"

local SchnittyAI = {}
local installed = false
local lastTurn = nil
local running = false
local selected = {}

-- Match counters are serialized by the game's save system. Reserve a range
-- far away from ordinary map-editor counter IDs for the roster choices.
local selectionCounterBase = 1398030592
local maxPlayers = 8

local function choiceIndex(playerId)
    local index = selected[playerId]
    if index and Roster[index] then
        return index
    end
    local prompt = "Choose the AI for Player " .. tostring(playerId + 1) .. "."
    -- The stock decision dialogue supports two choices. Show successive
    -- options for larger rosters, ending with a choice between the last two.
    for i = 1, #Roster - 1 do
        local nextName = i == #Roster - 1 and Roster[i + 1].name or "More agents"
        Wargroove.showDialogueBox("neutral", "mercia", prompt, "", {Roster[i].name, nextName},
            "standard", true, "AI selection", "")
        local decision = Wargroove.getSelectedDecision()
        if decision ~= 1 then
            selected[playerId] = i
            return i
        end
    end
    selected[playerId] = #Roster
    return #Roster
end

local function choosePlayers()
    for player = 0, math.min(maxPlayers, Wargroove.getNumPlayers(true)) - 1 do
        if not Wargroove.isHuman(player) then
            local index = choiceIndex(player)
            print("[schnitty_ai] Player " .. (player + 1) .. " selected " .. Roster[index].name)
        end
    end
end

function SchnittyAI.init()
    if installed then
        return
    end
    installed = true

    -- Store selections in the native match save, keeping our counters out of
    -- the map editor's ordinary trigger context.
    local originalStart = Events.startSession
    Events.startSession = function(matchState)
        selected = {}
        lastTurn = nil
        local restored = {}
        for key, value in pairs(matchState) do restored[key] = value end
        restored.mapCounters = {}
        for _, counter in ipairs(matchState.mapCounters or {}) do
            local player = counter.id - selectionCounterBase
            if player >= 0 and player < maxPlayers and Roster[counter.value] then
                selected[player] = counter.value
            else
                restored.mapCounters[#restored.mapCounters + 1] = counter
            end
        end
        return originalStart(restored)
    end
    local originalSave = Events.getMatchState
    Events.getMatchState = function()
        local state = originalSave()
        for player = 0, maxPlayers - 1 do
            if selected[player] then
                state.mapCounters[#state.mapCounters + 1] = {id=selectionCounterBase + player, value=selected[player]}
            end
        end
        return state
    end

    local original = Events.doCheckEvents
    Events.doCheckEvents = function(state)
        original(state)
        if Wargroove.isConquestMode() then
            return
        end
        if state == "startOfMatch" then
            lastTurn = nil
            choosePlayers()
            return
        end
        if state ~= "startOfTurn" or running then
            return
        end
        local player = Wargroove.getCurrentPlayerId()
        if player < 0 or Wargroove.isHuman(player) then
            return
        end
        local turn = tostring(Wargroove.getTurnNumber()) .. ":" .. tostring(player)
        if lastTurn == turn then
            return
        end
        lastTurn = turn
        running = true
        local index = choiceIndex(player)
        local agent = Roster[index]
        if agent.controller then
            print("[schnitty_ai] " .. agent.name .. " planning " .. turn)
            local ok, err = pcall(agent.controller.playTurn, player)
            if not ok then
                print("[schnitty_ai] delegated remaining actions after error: " .. tostring(err))
            end
        else
            print("[schnitty_ai] " .. agent.name .. " playing " .. turn)
        end
        running = false
    end
    print("[schnitty_ai] installed roster of " .. #Roster .. " choices")
end

return SchnittyAI
