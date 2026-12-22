local Wargroove = require "wargroove/wargroove"
local Events = require "wargroove/events"
local Controller = require "strong_ai/controller"

local StrongAI = {}
local installed = false
local lastTurn = nil
local running = false

function StrongAI.init()
    if installed then
        return
    end
    installed = true
    local original = Events.doCheckEvents
    Events.doCheckEvents = function(state)
        original(state)
        if state == "startOfMatch" then
            lastTurn = nil
        end
        if state ~= "startOfTurn" or running then
            return
        end
        local player = Wargroove.getCurrentPlayerId()
        if player < 0 or Wargroove.isHuman(player) or Wargroove.isConquestMode() then
            return
        end
        local turn = tostring(Wargroove.getTurnNumber()) .. ":" .. tostring(player)
        if lastTurn == turn then
            return
        end
        lastTurn = turn
        running = true
        print("[Strong AI] planning " .. turn)
        local ok, err = pcall(Controller.playTurn, player)
        running = false
        if not ok then
            print("[Strong AI] delegated remaining actions after error: " .. tostring(err))
        end
    end
    print("[Strong AI] installed turn hook")
end

return StrongAI
