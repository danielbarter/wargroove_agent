local Util = require 'simulator.util'
local Policies = {}
local greedyVerbs={capture=true,attack=true,recruit=true,wait=true,reinforce=true}

local function value(game,unit)
    local class=game.rules:class(unit.unitClassId)
    if class.isCommander or class.isHQ then return 2500 end
    return math.max(100,class.cost)
end

local function goalDistance(game,unit,pos)
    local distance=math.huge
    local class=game.rules:class(unit.unitClassId)
    for _,other in pairs(game.units) do
        if game:visible(unit.playerId,other.pos) and (game:enemies(unit.playerId,other.playerId) or (other.playerId<0 and Util.contains(class.verbs,'capture'))) then
            distance=math.min(distance,Util.distance(pos,other.pos))
        end
    end
    return distance
end

local function score(game,action)
    local unit=game.units[action.unitId]
    local target=action.targetPos and game.units[game:unitAt(action.targetPos)]
    if action.verb=='capture' and target then return 500+(game.rules:class(target.unitClassId).income or 0)*2 end
    if action.verb=='attack' and target then
        local result=game.Combat:solveCombat(unit.id,target.id,action.path,'average')
        local gain=(target.health-math.max(0,result.defenderHealth))*value(game,target)/100
        local loss=(unit.health-math.max(0,result.attackerHealth))*value(game,unit)/100
        if result.defenderHealth<=0 then gain=gain+value(game,target)*0.35 end
        if result.attackerHealth<=0 then loss=loss+value(game,unit)*0.4 end
        return gain-loss*1.1
    end
    if action.verb=='recruit' then
        local class=game.rules:class(action.param)
        local distance=goalDistance(game,unit,action.targetPos)
        return 100 + (action.param=='soldier' and 45 or class.cost*0.015)-math.min(30,distance)*2
    end
    if action.verb=='wait' then
        local old,new=goalDistance(game,unit,unit.pos),goalDistance(game,unit,action.pos)
        local progress=old<math.huge and old-new or 0
        return progress*8+(game:terrainAt(action.pos).defenceBonus or 0)*1.5
    end
    if action.verb=='reinforce' then return (100-unit.health)*value(game,unit)*0.004 end
    return -math.huge
end

function Policies.greedy(game)
    local budget=#Util.sortedKeys(game.units)+10
    for _=1,budget do
        if game.done then return end
        local best,bestScore=nil,-math.huge
        for _,action in ipairs(game:legalActions(nil,greedyVerbs)) do
            local candidate=score(game,action)
            if candidate>bestScore then best,bestScore=action,candidate end
        end
        if not best or bestScore<0 then return end
        local ok,err=game:apply(best)
        if not ok then error('Generated illegal order: '..tostring(err)) end
    end
end

return Policies
