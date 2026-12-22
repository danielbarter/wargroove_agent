local Wargroove = require "wargroove/wargroove"
local ConfiguredCosts = require "schnitty_ai/game_rules"

local Pathfinding = {}
local directions = {{x=0,y=-1}, {x=1,y=0}, {x=0,y=1}, {x=-1,y=0}}

function Pathfinding.key(pos, width)
    return pos.x + pos.y * width
end

function Pathfinding.distance(a, b)
    return math.abs(a.x - b.x) + math.abs(a.y - b.y)
end

function Pathfinding.neighbours(pos, size)
    local result = {}
    for facing, delta in ipairs(directions) do
        local x, y = pos.x + delta.x, pos.y + delta.y
        if x >= 0 and y >= 0 and x < size.x and y < size.y then
            result[#result + 1] = {x=x, y=y, facing=facing-1}
        end
    end
    return result
end

-- Build a movement cost lookup from the installation's terrain definitions.
function Pathfinding.tileCost(board, class, pos)
    local terrain = board.terrain[Pathfinding.key(pos, board.size.x)]
    local costs = ConfiguredCosts.terrain[terrain]
    local cost = costs and costs[class.movementType]
    if not cost or cost <= 0 or cost >= 99 then
        return nil
    end
    if not Wargroove.canStandAt(class.id, pos) then
        return nil
    end
    return cost
end

-- Dijkstra search bounded by the unit's movement budget. Players' own units
-- may be crossed but any occupied tile (other than the start) is not an endpoint.
function Pathfinding.reachable(board, unit, ignoreUnits)
    local size, width = board.size, board.size.x
    local start = {x=unit.pos.x, y=unit.pos.y, facing=unit.pos.facing or 0}
    local startKey = Pathfinding.key(start, width)
    local budget = math.max(0, unit.unitClass.moveRange or 0)
    local reached = {[startKey] = {pos=start, cost=0, path={}}}
    local queue = {reached[startKey]}
    local settled = {}
    local destinations = {}
    while #queue > 0 do
        local bestIndex = 1
        for i = 2, #queue do
            if queue[i].cost < queue[bestIndex].cost then
                bestIndex = i
            end
        end
        local current = table.remove(queue, bestIndex)
        local key = Pathfinding.key(current.pos, width)
        if not settled[key] then
            settled[key] = true
            if key == startKey or not board.occupants[key] or ignoreUnits then
                destinations[#destinations + 1] = current
            end
            for _, pos in ipairs(Pathfinding.neighbours(current.pos, size)) do
                local nextKey = Pathfinding.key(pos, width)
                local occupant = board.occupants[nextKey]
                local passable = ignoreUnits or not occupant or Wargroove.areAllies(unit.playerId, occupant.playerId)
                local step = passable and Pathfinding.tileCost(board, unit.unitClass, pos)
                local cost = step and current.cost + step
                if cost and cost <= budget and (not reached[nextKey] or cost < reached[nextKey].cost) then
                    local path = {}
                    if #current.path == 0 then
                        path[1] = start
                    else
                        for i, point in ipairs(current.path) do
                            path[i] = point
                        end
                    end
                    path[#path + 1] = pos
                    local candidate = {pos=pos, cost=cost, path=path}
                    reached[nextKey] = candidate
                    queue[#queue + 1] = candidate
                end
            end
        end
    end
    return destinations
end

return Pathfinding
