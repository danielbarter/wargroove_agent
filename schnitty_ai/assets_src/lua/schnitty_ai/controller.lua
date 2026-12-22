local Wargroove = require "wargroove/wargroove"
local Combat = require "wargroove/combat"
local Attack = require "verbs/attack"
local Capture = require "verbs/capture"
local Recruit = require "verbs/recruit"
local Paths = require "schnitty_ai/pathfinding"
local Rules = require "schnitty_ai/game_rules"
local Controller = {}

local function classRules(unit)
    return Rules.classes[unit.unitClassId] or Rules.classes[unit.unitClass.aliasId] or {}
end

local function hasVerb(unit, verb)
    local verbs = classRules(unit).verbs or {}
    return verbs[verb] == true
end

local function income(unit)
    return classRules(unit).income or 0
end

local function isHQ(unit)
    return unit.unitClassId == "hq" or unit.unitClass.isHQ == true
end

local function value(unit)
    local class = unit.unitClass
    if class.isCommander then return 2200 end
    if isHQ(unit) then return 2400 end
    if class.isStructure then
        return income(unit) > 0 and 350 or 260
    end
    return math.max(75, class.cost or 0)
end


local function ready(unit)
    return not unit.hadTurn and not unit.inTransport and not unit.stunned and not unit.tentacled and unit.health > 0
end

local function visibleUnit(player, unit)
    return unit.playerId == player or Wargroove.areAllies(player, unit.playerId)
        or (Wargroove.canAIPlayerSeeTile(player, unit.pos) and Wargroove.canPlayerSeeUnit(player, unit.id))
end

local function makeBoard(player)
    local size = Wargroove.getMapSize()
    local board = {size=size, terrain={}, occupants={}, ours={}, enemies={}, goals={}, neutral={}, player=player, riskCache={}}
    for y = 0, size.y - 1 do
        for x = 0, size.x - 1 do
            board.terrain[x+y*size.x] = Wargroove.getTerrainNameAt({x=x,y=y})
        end
    end
    for _, id in ipairs(Wargroove.getAllUnitIds()) do
        local unit = Wargroove.getUnitById(id)
        if unit and unit.health > 0 and not unit.inTransport and unit.pos.x >= 0 and unit.pos.y >= 0
                and unit.pos.x < size.x and unit.pos.y < size.y and visibleUnit(player, unit) then
            board.occupants[Paths.key(unit.pos, size.x)] = unit
            if unit.playerId == player then
                board.ours[#board.ours + 1] = unit
            elseif Wargroove.areEnemies(player, unit.playerId) then
                board.enemies[#board.enemies + 1] = unit
                board.goals[#board.goals + 1] = unit
            elseif Wargroove.isNeutral(unit.playerId) and unit.unitClass.canBeCaptured then
                board.neutral[#board.neutral + 1] = unit
                board.goals[#board.goals + 1] = unit
            end
        end
    end
    local byId = function(a,b) return a.id < b.id end
    table.sort(board.ours, byId)
    table.sort(board.enemies, byId)
    table.sort(board.goals, byId)
    table.sort(board.neutral, byId)
    return board
end

local function maximumAttackRange(unit)
    local range = 0
    for _, weapon in ipairs(unit.unitClass.weapons or {}) do
        range = math.max(range, weapon.maxRange or 0)
    end
    return range
end

-- Upper estimate of enemy reply damage from next-turn positions. Only visible
-- enemy units are included. The engine's weapon matrix supplies base damage.
local function buildThreats(board)
    local threats = {}
    for _, enemy in ipairs(board.enemies) do
        if enemy.unitClass.canAttack and not enemy.tentacled and not enemy.inTransport then
            local range = maximumAttackRange(enemy)
            if range > 0 then
                threats[#threats+1] = {unit=enemy, range=range, positions=Paths.reachable(board, enemy, true)}
            end
        end
    end
    return threats
end

local function threatAt(board, threats, unit, pos, remainingHealth, killedEnemy)
    local damages = {}
    local shields = unit.unitClass.inAir and Wargroove.getSkyDefenceAt(pos) or Wargroove.getTerrainDefenceAt(pos)
    local defenderEffect = math.max(0, remainingHealth) / 100
    for _, threat in ipairs(threats) do
        local enemy = threat.unit
        if enemy.id ~= killedEnemy and Paths.distance(enemy.pos, pos) <= (enemy.unitClass.moveRange or 0) + threat.range then
            local best = 0
            for _, weapon in ipairs(enemy.unitClass.weapons or {}) do
                local baseDamage = Wargroove.getWeaponDamage(weapon, enemy, unit)
                if baseDamage and baseDamage > 0.001 then
                    for _, destination in ipairs(threat.positions) do
                        local delta = {x=pos.x-destination.pos.x,y=pos.y-destination.pos.y}
                        if Combat:canUseWeapon(weapon, destination.cost > 0, delta, destination.pos.facing) then
                            local crit = math.min(1.3, enemy.unitClass.passiveMultiplier or 1)
                            local damage = Combat:solveDamage(baseDamage, enemy.health/100, defenderEffect, shields*0.1, 0.5, crit, 1)
                            best = math.max(best, damage)
                            break
                        end
                    end
                end
            end
            if best > 0 then damages[#damages + 1] = best end
        end
    end
    table.sort(damages, function(a,b) return a > b end)
    -- Discount successive replies: enemies cannot all attack unobstructed.
    return (damages[1] or 0) + 0.70*(damages[2] or 0) + 0.45*(damages[3] or 0)
end

local function riskCost(board, threats, unit, pos, remainingHealth, killedEnemy)
    if remainingHealth <= 0 then return 0 end
    local key = table.concat({unit.id, Paths.key(pos, board.size.x), remainingHealth, killedEnemy or -1}, ":")
    local previous = board.riskCache[key]
    if previous ~= nil then return previous end
    local maximum = unit.unitClass.maxHealth or 100
    local danger = threatAt(board, threats, unit, pos, remainingHealth, killedEnemy)
    local threatened = math.min(danger, remainingHealth) / maximum
    local cost = value(unit) * threatened * 0.55
    if danger >= remainingHealth then
        cost = cost + value(unit) * (unit.unitClass.isCommander and 1.8 or 0.25)
    elseif unit.unitClass.isCommander and remainingHealth - danger < maximum * 0.40 then
        cost = cost + value(unit) * 0.35
    end
    board.riskCache[key] = cost
    return cost
end

local function canCapture(unit)
    return hasVerb(unit, "capture")
end

local function captureValue(target)
    local goldIncome = income(target)
    if goldIncome > 0 or target.unitClassId == "city" or target.unitClassId == "water_city" then
        return 300 + goldIncome * math.max(1, 4 - Wargroove.getTurnNumber() * 0.25)
    end
    if target.unitClassId == "barracks" then return 420 end
    return 210
end

local function objectiveDistance(board, unit, pos)
    local best = math.huge
    for _, target in ipairs(board.goals) do
        if not Wargroove.isNeutral(target.playerId) or canCapture(unit) then
            local distance = Paths.distance(pos, target.pos)
            if Wargroove.isNeutral(target.playerId) then
                distance = distance * 0.75
            elseif target.unitClass.isCommander or isHQ(target) then
                distance = distance * 0.85
            end
            best = math.min(best, distance)
        end
    end
    return best
end

local function hasChargedGroove(unit)
    if unit.grooveId and unit.grooveId ~= "" then
        local groove = Wargroove.getGroove(unit.grooveId)
        return groove and groove.grooveCost and unit.grooveCharge >= groove.grooveCost[1]
    end
    return false
end

local function scoreAttack(board, threats, unit, target, destination, riskBefore)
    if not Attack:canExecute(unit, destination.pos, target.pos, "") then return nil end
    local result = Combat:solveCombat(unit.id, target.id, destination.path, "average")
    if not result.attackerAttacked then return nil end
    local damage = math.max(0, target.health - math.max(0, result.defenderHealth))
    local retaliation = math.max(0, unit.health - math.max(0, result.attackerHealth))
    local killed = result.defenderHealth <= 0
    local ownLoss = value(unit) * retaliation / (unit.unitClass.maxHealth or 100)
    local gain = value(target) * damage / (target.unitClass.maxHealth or 100)
    if killed then gain = gain + 0.30 * value(target) end
    if killed and (target.unitClass.isCommander or isHQ(target)) then gain = gain + 10000 end
    if result.attackerHealth <= 0 then ownLoss = ownLoss + value(unit) * 0.45 end
    local risk = riskCost(board, threats, unit, destination.pos, result.attackerHealth, killed and target.id or nil)
    local score = gain - 1.10*ownLoss - 0.75*risk + 0.55*riskBefore
    if not killed and hasChargedGroove(unit) then score = score - 135 end
    return {unit=unit, target=target, pos=destination.pos, verb="attack", param="", score=score,
        damage=damage, retaliation=retaliation, gain=gain, killed=killed, risk=risk}
end

local function candidateKey(candidate, width)
    return table.concat({candidate.unit.id, candidate.verb, Paths.key(candidate.pos, width),
        candidate.target and candidate.target.id or -1, candidate.param or ""}, ":")
end

local function addCandidate(candidates, candidate, tried, board)
    if candidate then
        candidate.key = candidateKey(candidate, board.size.x)
        if not tried[candidate.key] then candidates[#candidates+1] = candidate end
    end
end

local function tacticalCandidates(board, threats, tried)
    local candidates = {}
    for _, unit in ipairs(board.ours) do
        if ready(unit) and not unit.unitClass.isStructure then
            local range = maximumAttackRange(unit)
            local capture = canCapture(unit)
            local canAttack = range > 0 and unit.unitClass.canAttack
            if capture or canAttack then
                local riskBefore = riskCost(board, threats, unit, unit.pos, unit.health)
                local charged = hasChargedGroove(unit)
                local distanceBefore = objectiveDistance(board, unit, unit.pos)
                for _, destination in ipairs(Paths.reachable(board, unit, false)) do
                    if capture then
                        for _, target in ipairs(board.neutral) do
                            if Paths.distance(destination.pos, target.pos) == 1 and Capture:canExecute(unit, destination.pos, target.pos, "") then
                                local risk = riskCost(board, threats, unit, destination.pos, unit.health)
                                local score = captureValue(target) - 0.85*risk + 0.35*riskBefore
                                if charged then score = score - 120 end
                                addCandidate(candidates, {unit=unit,target=target,pos=destination.pos,verb="capture",param="",score=score}, tried, board)
                            end
                        end
                    end
                    if canAttack then
                        for _, target in ipairs(board.enemies) do
                            if Paths.distance(destination.pos, target.pos) <= range then
                                addCandidate(candidates, scoreAttack(board, threats, unit, target, destination, riskBefore), tried, board)
                            end
                        end
                    end
                    -- Preserve special abilities for the native planner. Standard
                    -- troops can advance or retreat when there is a clear gain.
                    if destination.cost > 0 and not charged and distanceBefore < math.huge then
                        local distance = objectiveDistance(board, unit, destination.pos)
                        local risk = riskCost(board, threats, unit, destination.pos, unit.health)
                        local progress = math.max(-4, math.min(6, distanceBefore-distance))
                        local score = progress*13 + 0.65*riskBefore - 0.85*risk
                        if unit.unitClass.isCommander then score = score - 25 end
                        if score > 25 then
                            addCandidate(candidates, {unit=unit,pos=destination.pos,verb="wait",param="",score=score}, tried, board)
                        end
                    end
                end
            end
        end
    end
    return candidates
end

-- For each target evaluate complementary attacks from different units and
-- different endpoints. The actual game state is refreshed after the first
-- order, so the next attack will be evaluated against the true remaining HP.
local function scoreCombinedAttacks(candidates)
    local groups = {}
    for _, candidate in ipairs(candidates) do
        if candidate.verb == "attack" and not candidate.killed and candidate.damage > 0 then
            local id = candidate.target.id
            groups[id] = groups[id] or {}
            local group = groups[id]
            local previous = group[candidate.unit.id]
            if not previous or candidate.score > previous.score then group[candidate.unit.id] = candidate end
        end
    end
    for _, candidate in ipairs(candidates) do
        if candidate.verb == "attack" and not candidate.killed then
            local group = groups[candidate.target.id] or {}
            local bestBonus = 0
            for _, other in pairs(group) do
                if other.unit.id ~= candidate.unit.id and Paths.distance(other.pos, candidate.pos) > 0
                        and candidate.damage + other.damage >= candidate.target.health then
                    local bonus = value(candidate.target)*0.24 + math.max(0, other.score)*0.25
                    if candidate.target.unitClass.isCommander or isHQ(candidate.target) then bonus = bonus + 650 end
                    bestBonus = math.max(bestBonus, bonus)
                end
            end
            candidate.combinationBonus = bestBonus
        end
    end
    for _, candidate in ipairs(candidates) do
        candidate.score = candidate.score + (candidate.combinationBonus or 0)
    end
end

local function choose(candidates)
    local best = nil
    for _, candidate in ipairs(candidates) do
        if candidate.score > 26 and (not best or candidate.score > best.score) then best = candidate end
    end
    return best
end

local function recruitOpening(board, tried)
    -- Early economy: a capture-capable infantry unit has high value while
    -- several neutral properties remain and the army has too few capturers.
    if Wargroove.getTurnNumber() > 4 or #board.neutral < 2 then return nil end
    local capturers = 0
    for _, unit in ipairs(board.ours) do
        if not unit.unitClass.isStructure and canCapture(unit) then capturers = capturers + 1 end
    end
    if capturers >= math.min(4, #board.neutral) then return nil end
    local candidates = {}
    for _, base in ipairs(board.ours) do
        if ready(base) and base.unitClass.isStructure and hasVerb(base, "recruit") then
            for _, pos in ipairs(Paths.neighbours(base.pos, board.size)) do
                if not board.occupants[Paths.key(pos, board.size.x)] and Recruit:canExecute(base, base.pos, pos, "soldier") then
                    local distance = math.huge
                    for _, target in ipairs(board.neutral) do distance = math.min(distance, Paths.distance(pos,target.pos)) end
                    local candidate = {unit=base,pos=base.pos,targetPos=pos,verb="recruit",param="soldier",score=125-distance*5}
                    -- The target position distinguishes different spawn tiles.
                    candidate.key = tostring(base.id)..":recruit:"..Paths.key(pos,board.size.x)
                    if not tried[candidate.key] then candidates[#candidates+1] = candidate end
                end
            end
        end
    end
    return choose(candidates)
end

function Controller.chooseAction(player, tried)
    local board = makeBoard(player)
    local threats = buildThreats(board)
    local candidates = tacticalCandidates(board, threats, tried)
    scoreCombinedAttacks(candidates)
    local best = choose(candidates)
    local recruit = recruitOpening(board, tried)
    if recruit and (not best or recruit.score > best.score) then best = recruit end
    return best
end

function Controller.playTurn(player)
    local tried = {}
    local count = 0
    local budget = math.min(80, #Wargroove.getAllUnitIdsForPlayer(player, false) + 12)
    while count < budget and Wargroove.getCurrentPlayerId() == player and not Wargroove.isHuman(player) do
        Wargroove.clearCaches()
        local action = Controller.chooseAction(player, tried)
        if not action then break end
        tried[action.key] = true
        local unit = action.unit
        local targets = action.targetPos and {action.targetPos} or (action.target and {action.target.pos} or {})
        print(string.format("[schnitty_ai] %s unit=%d to=%d,%d score=%.1f", action.verb, unit.id, action.pos.x, action.pos.y, action.score))
        Wargroove.unitAction({unit.id}, {action.pos}, targets, action.verb, true, false, false, action.param)
        Wargroove.waitFrame()
        Wargroove.doLuaDeathCheck(unit.id)
        Wargroove.refreshObstacles()
        -- The native death check changes the engine's execution state. The
        -- stock trigger dispatcher yields here before issuing the next action.
        Wargroove.waitFrame()
        Wargroove.clearCaches()
        local updated = Wargroove.getUnitById(unit.id)
        if updated then
            print(string.format("[schnitty_ai] result unit=%d at=%d,%d spent=%s", updated.id,
                updated.pos.x, updated.pos.y, tostring(updated.hadTurn)))
        end
        count = count + 1
    end
    print("[schnitty_ai] tactical requests=" .. count)
end

return Controller
