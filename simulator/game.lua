local Util = require 'simulator.util'
local createNative = require 'simulator.native'
local createLoader = require 'simulator.loader'
local Visibility = require 'simulator.visibility'
local Random = require 'simulator.random'
local Game = {}
Game.__index = Game

local directions = {{x=0,y=-1},{x=1,y=0},{x=0,y=1},{x=-1,y=0}}
local emptyMatchState = {mapFlags={},mapCounters={},campaignFlags={},triggersFired={},party={},campaignCutscenes={},creditsToPlay=''}
local rawUnitDefaults = {health=100,hadTurn=false,inTransport=false,transportedBy=-1,grooveCharge=0,grooveId='',miniGrooveId='',
    garrisonClassId='',state={},loadedUnits={},recruits={},recruitDiscounts={},recruitDiscountMultiplier=0,damageTakenPercent=100,
    rangedDamageTakenPercent=100,canBeAttacked=true,canBeAttackedFromDistance=true,attackerId=-1,attackerPlayerId=-1,
    attackerUnitClass='',stunned=false,tentacled=false,blessings={},itemId='',items={},itemDropNumber=0,factionOverride='',attachedFlagId=-1,
    canChargeGroove=true,killedByLosing=false,merchantDiscountMultiplier=0,merchantDiscounts={},underwater=false}

function Game.new(rules, snapshot, options)
    options=options or {}
    local self=setmetatable({rules=rules,width=assert(snapshot.width),height=assert(snapshot.height),terrain=Util.copy(snapshot.terrain),
        units={},players={},playerOrder={},occupancy={},items={},gizmos={},locations={},metaLocations=Util.copy(snapshot.metaLocations or {}),blessings=Util.copy(snapshot.blessings or {}),
        triggers=Util.copy(snapshot.triggers or {}),playerCounters=Util.copy(snapshot.playerCounters or {}),turn=snapshot.turn or 1,currentPlayer=snapshot.currentPlayer or 0,
        seed=snapshot.seed or 1,rngEnabled=snapshot.rngEnabled==true,weather=snapshot.weather or 'sunny',fog=snapshot.fog==true,
        networkVersion=snapshot.networkVersion or '',biome=snapshot.biome or '',killRewardMultiplier=snapshot.killRewardMultiplier or 0,
        geometry=Util.copy(snapshot.geometry),visibilityCache={},observedDamage=Util.copy(snapshot.weaponDamage or {}),oracleDamage=options.oracleDamage==true,
        classModifiers={},
        nextId=snapshot.nextId or 1,orderId=snapshot.orderId or -1,done=snapshot.done==true,winner=snapshot.winner,
        actionCount=0,rejected=0,trace=options.trace,ready=false,processingDeaths={}},Game)
    assert(#self.terrain==self.width*self.height,'Terrain dimensions do not match snapshot')
    if self.geometry then
        assert(self.geometry.width==self.width and self.geometry.height==self.height,'Geometry dimensions do not match snapshot')
        local bounds={left=self.width,top=self.height,right=-1,bottom=-1}
        for key,standable in ipairs(self.geometry.standable.flying or {}) do
            if standable then
                local x,y=(key-1)%self.width,math.floor((key-1)/self.width)
                bounds.left=math.min(bounds.left,x); bounds.right=math.max(bounds.right,x)
                bounds.top=math.min(bounds.top,y); bounds.bottom=math.max(bounds.bottom,y)
            end
        end
        assert(bounds.right>=bounds.left and bounds.bottom>=bounds.top,'No playable map area in geometry')
        self.playableBounds=bounds
    end
    for _, p in ipairs(snapshot.players) do
        local player=Util.copy(p); player.team=player.team or player.id; player.childOf=player.childOf or -1
        player.money=player.money or 0; self.players[player.id]=player; self.playerOrder[#self.playerOrder+1]=player.id
    end
    table.sort(self.playerOrder)
    for id,modifiers in pairs(snapshot.classModifiers or {}) do self.classModifiers[tonumber(id)]=Util.copy(modifiers) end
    for _, data in ipairs(snapshot.units or {}) do
        local u=Util.copy(rawUnitDefaults)
        for key,value in pairs(data) do u[key]=Util.copy(value) end
        self:initializeUnit(u,data)
        self.units[u.id]=u; self.nextId=math.max(self.nextId,u.id+1)
    end
    for _, item in ipairs(snapshot.items or {}) do self.items[item.id]=Util.copy(item) end
    for _, item in ipairs(snapshot.gizmos or {}) do self.gizmos[Util.key(item.pos,self.width)]=Util.copy(item) end
    for _, location in ipairs(snapshot.locations or {}) do self.locations[location.id]=Util.copy(location) end
    self:reindex()
    self.api=createNative(self)
    self.loader=createLoader(rules.directory .. '/lua',self.api,options.logger)
    self.Wargroove=self.loader.require('wargroove/wargroove')
    self.Combat=self.loader.require('wargroove/combat')
    self.Events=self.loader.require('wargroove/events')
    self.ready=true
    self.Wargroove.setTurnInfo(self.turn,self.currentPlayer)
    self.Wargroove.clearCaches()
    self.Events.startSession(Util.copy(snapshot.matchState or emptyMatchState))
    return self
end

function Game:initializeUnit(unit, data)
    local class=self.rules:class(unit.unitClassId)
    unit.pos=Util.position(assert(unit.pos))
    unit.startPos=Util.position(data.startPos or unit.pos)
    if data.health==nil then unit.health=class.maxHealth end
    if data.recruits==nil then unit.recruits=self.rules:recruits(unit.unitClassId) end
    if data.garrisonClassId==nil then unit.garrisonClassId=class.garrisonUnit or '' end
    if data.grooveId==nil then unit.grooveId=class.grooveId or '' end
    if data.miniGrooveId==nil then unit.miniGrooveId=class.miniGrooveId or '' end
end

function Game:unitClass(unit)
    return self.rules:modifiedClass(unit.unitClassId,self.classModifiers[unit.id])
end

function Game:pushClassModifier(id,modifier)
    assert(self.units[id],'Unknown modifier recipient')
    assert((self.rules.raw.modifiers or {})[modifier],'Unknown unit class modifier '..modifier)
    local list=self.classModifiers[id] or {}
    list[#list+1]=modifier
    self.classModifiers[id]=list
    self.visibilityCache={}
end

function Game:popClassModifier(id,modifier)
    local list=self.classModifiers[id] or {}
    for index=#list,1,-1 do
        if list[index]==modifier then table.remove(list,index); break end
    end
    self.classModifiers[id]=#list>0 and list or nil
    self.visibilityCache={}
end

function Game:inBounds(pos)
    return pos and pos.x >= 0 and pos.y >= 0 and pos.x < self.width and pos.y < self.height
end

function Game:terrainName(pos)
    assert(self:inBounds(pos),'Terrain query outside map: '..tostring(pos and pos.x)..','..tostring(pos and pos.y))
    return self.terrain[Util.key(pos,self.width)]
end

function Game:terrainAt(pos)
    return assert(self.rules.raw.terrains[self:terrainName(pos)],'Unknown terrain')
end

function Game:unitAt(pos)
    return self:inBounds(pos) and self.occupancy[Util.key(pos,self.width)] or nil
end

function Game:reindex()
    self.occupancy={}
    self.visibilityCache={}
    for id,u in pairs(self.units) do
        if not u.inTransport and self:inBounds(u.pos) then
            local key=Util.key(u.pos,self.width)
            assert(not self.occupancy[key] or self.occupancy[key]==id, 'Two units occupy the same tile')
            self.occupancy[key]=id
        end
    end
end

function Game:commit(unit)
    local raw=Util.copy(unit)
    raw.unitClass=nil; raw.hasBeenKilled=nil; raw.verbUsed=nil; raw.interactionUsed=nil
    raw.pos=Util.position(raw.pos)
    -- Lua's setHealth also writes attribution to its cached unit table.
    -- The native unit retains its previous death attribution on nonlethal
    -- updates, including heals and recaptures of neutralized buildings.
    local previous=self.units[raw.id]
    if previous and raw.health>0 then
        raw.attackerId=previous.attackerId
        raw.attackerPlayerId=previous.attackerPlayerId
        raw.attackerUnitClass=previous.attackerUnitClass
    end
    self.units[raw.id]=raw
    self:reindex()
end

function Game:spawn(owner,pos,classId,spent,state,faction,skin,facing)
    local prefix,suffix=classId:match('^([^:]+):(.+)$')
    if prefix then classId=suffix; faction=prefix end
    local id=self.nextId; self.nextId=id+1
    local data={id=id,playerId=owner,unitClassId=classId,pos=Util.position(pos),hadTurn=spent==true,state=state or {},factionOverride=faction or ''}
    local facingNames={up=0,right=1,down=2,left=3}
    data.pos.facing=facingNames[facing] or data.pos.facing
    if skin and skin~='undefined' then data.skinColour=skin end
    local unit=Util.copy(rawUnitDefaults)
    for key,value in pairs(data) do unit[key]=Util.copy(value) end
    self:initializeUnit(unit,data)
    self.units[id]=unit; self:reindex(); return id
end

function Game:remove(id)
    self.units[id]=nil; self.classModifiers[id]=nil; self:reindex()
end

function Game:allies(a,b)
    return a==b or (self.players[a] and self.players[b] and self.players[a].team==self.players[b].team)
end

function Game:enemies(a,b)
    return a>=0 and b>=0 and not self:allies(a,b)
end

function Game:visible(player,pos)
    if not self:inBounds(pos) then return false end
    if not self.fog then return true end
    if player < 0 then player=self.currentPlayer end
    if not self.visibilityCache[player] then self.visibilityCache[player]=Visibility.forPlayer(self,player) end
    return self.visibilityCache[player][Util.key(pos,self.width)]==true
end

function Game:movementCost(classId,pos)
    if not self:inBounds(pos) then return nil end
    if self.playableBounds then
        local b=self.playableBounds
        if pos.x<b.left or pos.x>b.right or pos.y<b.top or pos.y>b.bottom then return nil end
    end
    if self.geometry and self.geometry.impassable[Util.key(pos,self.width)] then return nil end
    local class=self.rules:class(classId)
    local terrain=self:terrainAt(pos)
    local costs=(terrain.biomeMovementCosts or {})[self.biome] or terrain.movementCost or {}
    local cost=costs[class.movementType]
    if cost and cost > 0 and cost < 99 then return cost end
    return nil
end

function Game:canStandAt(classId,pos)
    return self:movementCost(classId,pos)~=nil
        and not Util.contains(self:terrainAt(pos).cantStop,self.rules:class(classId).movementType)
end

function Game:canCross(unit,other)
    local class=self:unitClass(unit)
    return not other or self:allies(unit.playerId,other.playerId) or class.inAir or class.ignoresObstacles==true
end

function Game:neighbors(pos)
    local result={}
    for facing,delta in ipairs(directions) do
        local p={x=pos.x+delta.x,y=pos.y+delta.y,facing=facing-1}
        if self:inBounds(p) then result[#result+1]=p end
    end
    return result
end

function Game:reachable(unit)
    local start=Util.position(unit.pos)
    local startKey=Util.key(start,self.width)
    local nodes={[startKey]={pos=start,cost=0,path={start}}}
    local queue={nodes[startKey]}
    local settled,results={},{}
    local maxMove=self:unitClass(unit).moveRange
    while #queue>0 do
        local best=1
        for i=2,#queue do if queue[i].cost<queue[best].cost then best=i end end
        local node=table.remove(queue,best)
        local key=Util.key(node.pos,self.width)
        if not settled[key] then
            settled[key]=true
            local occupant=self:unitAt(node.pos)
            if occupant==unit.id or (not occupant and self:canStandAt(unit.unitClassId,node.pos)) then results[key]=node end
            for _, pos in ipairs(self:neighbors(node.pos)) do
                local nextKey=Util.key(pos,self.width)
                local other=self.units[self:unitAt(pos)]
                local step=self:movementCost(unit.unitClassId,pos)
                if step and self:canCross(unit,other) then
                    local cost=node.cost+step
                    if cost<=maxMove and (not nodes[nextKey] or cost<nodes[nextKey].cost) then
                        local path=Util.copy(node.path); path[#path+1]=pos
                        local nextNode={pos=pos,cost=cost,path=path}; nodes[nextKey]=nextNode; queue[#queue+1]=nextNode
                    end
                end
            end
        end
    end
    return results
end

function Game:weaponDamage(weaponId,attacker,defender,forceGround)
    local observed=self.observedDamage[tostring(attacker.id)..'/'..weaponId..'/'..tostring(defender.id)]
    if self.oracleDamage and observed~=nil and not forceGround then return observed end
    local classId=attacker.unitClassId
    if attacker.garrisonClassId and attacker.garrisonClassId~='' then classId=attacker.garrisonClassId end
    return self.rules:damage(weaponId,classId,defender.unitClassId,forceGround,self.classModifiers[attacker.id],self.classModifiers[defender.id])
end

function Game:randomFromString(value)
    return Random.value(self.seed,value)
end

function Game:charge(unit, event)
    if not unit then return end
    local class=self.rules:class(unit.unitClassId)
    if class.isStructure then return end
    local function addCharge(recipient, configId)
        if recipient.grooveId=='' or not recipient.canChargeGroove then return end
        local config=self.rules.raw.charge[configId] or {}
        local groove=self.rules:groove(recipient.grooveId)
        if groove then recipient.grooveCharge=math.min(groove.grooveCost[2],recipient.grooveCharge+(config[event] or 0)) end
    end
    addCharge(unit,class.grooveChargeConfig or 'default')
    for id,other in pairs(self.units) do
        if id~=unit.id and other.playerId==unit.playerId and self.rules:class(other.unitClassId).isCommander then
            addCharge(other,'default')
            -- Keep the existing Lua unit cache coherent with native state.
            local cached=self.Wargroove.getUnitById(id)
            if cached then cached.grooveCharge=other.grooveCharge end
        end
    end
end

function Game:resolveCombat(attackerId,defenderId,path,solveType)
    local W=self.Wargroove
    local result=self.Combat:solveCombat(attackerId,defenderId,path,solveType or 'average')
    assert(result.attackerAttacked,'Native attack script found no attack')
    local attacker=W.getUnitById(attackerId); local defender=W.getUnitById(defenderId)
    attacker.health=math.max(0,result.attackerHealth); defender.health=math.max(0,result.defenderHealth)
    if defender.health<=0 then
        defender.attackerId=attackerId; defender.attackerPlayerId=attacker.playerId; defender.attackerUnitClass=attacker.unitClassId
    end
    if attacker.health<=0 then
        attacker.attackerId=defenderId; attacker.attackerPlayerId=defender.playerId; attacker.attackerUnitClass=defender.unitClassId
    end
    self:charge(attacker,'attack'); if result.defenderAttacked then self:charge(defender,'counter') end
    if defender.health<=0 then self:charge(attacker,'kill') end
    if attacker.health<=0 then self:charge(defender,'kill') end
    W.updateUnit(attacker,true); W.updateUnit(defender,true)
    W:doPostCombat(attackerId,true,attacker.health); W:doPostCombat(defenderId,false,defender.health)
    self.lastCombat=Util.copy(result)
end

function Game:resolveCapture(attackerId,defenderId,pos)
    local W=self.Wargroove
    local attacker=W.getUnitById(attackerId); local defender=W.getUnitById(defenderId)
    defender.playerId=attacker.playerId; defender.health=math.max(1,math.floor(attacker.health*0.5))
    defender.hadTurn=true
    self:charge(attacker,'capture')
    W.updateUnit(defender); W.updateUnit(attacker)
    W:doPostCapture(defenderId,attackerId,attacker.playerId)
end

function Game:giveVictory(id)
    self.done=true
    self.winner=self.winner or id
    self.players[id].victorious=true
end

function Game:eliminate(id)
    if self.players[id] then self.players[id].eliminated=true end
    local alive={}
    for _, p in ipairs(self.playerOrder) do if not self.players[p].eliminated then alive[#alive+1]=p end end
    if #alive==1 then self:giveVictory(alive[1]) end
end

function Game:processDeaths()
    for _, id in ipairs(Util.sortedKeys(self.units)) do
        local u=self.units[id]
        if u and u.health<=0 and not self.processingDeaths[id] then
            self.processingDeaths[id]=true
            local class=self.rules:class(u.unitClassId)
            if self:inBounds(u.pos) then
                self.Wargroove.reportUnitDeath(id,u.attackerId,u.attackerPlayerId,u.attackerUnitClass)
            end
            if class.isNeutraliseable then
                u.playerId=-1; u.health=class.maxHealth
            else
                local verbId=class.deathVerbId or 'default_death'
                local verb=self:verb(verbId)
                verb:executeEntry(id,verbId,Util.copy(u.pos),tostring(u.attackerId),{},true,false)
                self.loader.scheduler.drain()
                if #self.triggers==0 and (class.isCommander or class.isHQ) then self:eliminate(u.playerId) end
                self:remove(id)
            end
            self.processingDeaths[id]=nil
        end
    end
    self:reindex()
end

function Game:checkEvents(state)
    self.Wargroove.clearCaches()
    self.Events.checkEvents(state)
    self.loader.scheduler.drain()
    self:processDeaths()
    self.Wargroove.clearCaches()
end

function Game:verb(id)
    local definition=assert(self.rules.raw.verbs[id],'Unknown action: '..tostring(id))
    return self.loader.require(assert(definition.scriptName,'Action has no Lua module: '..id))
end

function Game:availableVerbs(unit)
    local class=self:unitClass(unit)
    local result,seen={},{}
    local function add(id)
        if id and not seen[id] and self.rules.raw.verbs[id] and not Util.contains(class.verbsToRemove,id) then
            result[#result+1]=id; seen[id]=true
        end
    end
    local hasAttack=false
    for _, verb in ipairs(class.verbs or {}) do
        add(verb)
        if self.rules.raw.verbs[verb] and self.rules.raw.verbs[verb].isBasicAttack then hasAttack=true end
    end
    if not class.isStructure then add('wait') end
    if class.canAttack and not hasAttack and #class.weaponIds>0 then add('attack') end
    if class.canBeReinforced and not class.isStructure then add('reinforce') end
    for _, id in ipairs({unit.grooveId,unit.miniGrooveId}) do
        local groove=self.rules:groove(id)
        if groove and unit.grooveCharge>=groove.grooveCost[1] then
            if type(groove.verb)=='table' then for _, v in ipairs(groove.verb) do add(v) end else add(groove.verb) end
        end
    end
    return result
end

function Game:validatePath(unit,path,endPos,ignoreSpeed)
    if not path or #path==0 then return Util.same(unit.pos,endPos) end
    if not Util.same(path[1],unit.pos) or not Util.same(path[#path],endPos) then return false end
    local cost=0
    for i=2,#path do
        local pos=path[i]
        local other=self.units[self:unitAt(pos)]
        local step=self:movementCost(unit.unitClassId,pos)
        if Util.distance(path[i-1],pos)~=1 or not step or not self:canCross(unit,other) then return false end
        cost=cost+step
    end
    local occupant=self:unitAt(endPos)
    return (occupant==unit.id or (not occupant and self:canStandAt(unit.unitClassId,endPos)))
        and (ignoreSpeed or cost<=self:unitClass(unit).moveRange)
end

function Game:actionPath(action,unit)
    if action.path then
        if self:validatePath(unit,action.path,action.pos,action.ignoreTerrainSpeed) then return Util.copy(action.path) end
        return nil
    end
    local node=self:reachable(unit)[Util.key(action.pos,self.width)]
    return node and node.path
end

function Game:validate(action)
    if self.done then return nil,'match complete' end
    local unit=self.units[action.unitId]
    if not unit or unit.playerId~=self.currentPlayer or unit.hadTurn or unit.inTransport or unit.health<=0 then return nil,'unit cannot act' end
    if not self:inBounds(action.pos) then return nil,'destination outside map' end
    if not Util.contains(self:availableVerbs(unit),action.verb) then return nil,'unavailable verb' end
    local path=self:actionPath(action,unit)
    if not path then return nil,'unreachable destination' end
    local endPos=Util.position(path[#path] or unit.pos)
    local W=self.Wargroove
    W.clearCaches()
    local actor=W.getUnitById(unit.id)
    local verb=self:verb(action.verb)
    local definition=self.rules.raw.verbs[action.verb]
    local selfTarget=not definition.targetted and not definition.preExecute
    local targetPos=action.targetPos
    if selfTarget then
        if targetPos and not Util.same(targetPos,endPos) then return nil,'untargeted verb uses the destination tile' end
        targetPos=endPos
    end
    if not action.ignoreRange then
        local targetType=verb:getTargetType()
        if targetType and not selfTarget then
            local targetFound=false
            if action.targetPos then
                for _,target in ipairs(W.getTargetsInRangeAfterMove(actor,endPos,endPos,verb:getMaximumRange(actor,endPos),targetType)) do
                    if Util.same(target,action.targetPos) then targetFound=true; break end
                end
            end
            if not targetFound then return nil,'invalid target' end
        end
        if action.verb=='unload' then
            local targets=W.stringToPositions(action.param or '')
            local used={}
            local count=0
            for id,target in pairs(targets) do
                local key=Util.key(target,self.width)
                if not Util.contains(unit.loadedUnits,id) or used[key] or not self:inBounds(target)
                    or not verb:canExecute(actor,endPos,target,tostring(id)) then return nil,'invalid unload placement' end
                used[key]=true; count=count+1
            end
            if count==0 then return nil,'unload requires at least one transported unit' end
        elseif action.verb=='groove_raise_dead' then
            local targets=verb:parseTargets(action.param or '')
            local positions={}
            local tier=verb:getCurrentGrooveTier(actor)
            if #targets==0 or #targets>tier then return nil,'invalid summon count' end
            for _,target in ipairs(targets) do
                local key=Util.key(target,self.width)
                if positions[key] or not self:inBounds(target) or Util.same(target,endPos)
                    or not verb:canExecute(actor,endPos,target,'') then return nil,'invalid summon placement' end
                positions[key]=true
            end
        elseif not verb:canExecute(actor,endPos,not selfTarget and targetPos or nil,action.param or '') then
            return nil,'verb cannot execute'
        end
    end
    return {path=path,verb=verb,unit=actor,endPos=endPos,targetPos=targetPos}
end

function Game:apply(action)
    local validated,reason=self:validate(action)
    if not validated then self.rejected=self.rejected+1; return false,reason end
    if self.trace then self.trace('before',action,self:snapshot(true)) end
    self.inAction=true
    local W=self.Wargroove
    local id=action.unitId
    local usesTurn=action.usesTurn~=false
    W:doPreVerb(id,action.verb,validated.targetPos,action.param or '',validated.path)
    self.loader.scheduler.drain()
    W:doStateConditionals(id,action.verb,validated.targetPos,action.param or '',validated.path)
    self.loader.scheduler.drain()
    -- The native engine has already moved the actor when Lua executes a verb.
    local actor=W.getUnitById(id)
    local path=validated.path
    if #path>1 then
        local last,previous=path[#path],path[#path-1]
        local facing=last.x>previous.x and 1 or last.x<previous.x and 3 or last.y>previous.y and 2 or 0
        actor.pos={x=last.x,y=last.y,facing=facing}
        W.updateUnit(actor)
    end
    if self.units[id] then W.clearCaches() end
    validated.verb:executeEntry(id,action.verb,validated.targetPos,action.param or '',validated.path,usesTurn,false)
    self.loader.scheduler.drain()
    self.orderId=self.orderId+1
    self:processDeaths()
    for _,unit in pairs(self.units) do unit.startPos=Util.position(unit.pos) end
    W.clearCaches()
    self.inAction=false; self.actionCount=self.actionCount+1
    self:checkEvents('endOfUnitTurn')
    if self.trace then self.trace('after',action,self:snapshot(true)) end
    return true
end

function Game:requestAction(selectable,destinations,targets,verb,usesTurn,ignoreRange,ignoreSpeed,param)
    if #targets==0 then targets={false} end
    for _, id in ipairs(selectable) do
        for _, pos in ipairs(destinations) do
            for _, target in ipairs(targets) do
                local ok=self:apply({unitId=id,pos=pos,targetPos=target or nil,verb=verb,param=param or '',usesTurn=usesTurn,
                    ignoreRange=ignoreRange,ignoreTerrainSpeed=ignoreSpeed})
                if ok then return true end
            end
        end
    end
    return false
end

function Game:legalActions()
    local result={}
    self.Wargroove.clearCaches()
    for _, id in ipairs(Util.sortedKeys(self.units)) do
        local unit=self.units[id]
        if unit.playerId==self.currentPlayer and not unit.hadTurn and not unit.inTransport and unit.health>0 then
            local actor=self.Wargroove.getUnitById(id)
            local reachable=self:reachable(unit)
            for _, key in ipairs(Util.sortedKeys(reachable)) do
                local destination=reachable[key]
                local endPos=destination.pos
                for _, verbId in ipairs(self:availableVerbs(unit)) do
                    local verb=self:verb(verbId)
                    local targetType=verb:getTargetType()
                    local definition=self.rules.raw.verbs[verbId]
                    local selfTarget=not definition.targetted and not definition.preExecute
                    local params=verbId=='recruit' and unit.recruits or {''}
                    if verbId=='unload' then
                        params={}
                        for _,loadedId in ipairs(unit.loadedUnits) do params[#params+1]=tostring(loadedId) end
                    end
                    for _, param in ipairs(params) do
                        if verb:canExecuteAnywhere(actor) and verb:canExecuteAt(actor,endPos) then
                            local targets=selfTarget and {endPos} or (targetType and self.Wargroove.getTargetsInRangeAfterMove(actor,endPos,endPos,verb:getMaximumRange(actor,endPos),targetType) or {false})
                            for _, target in ipairs(targets) do
                                if verb:canExecute(actor,endPos,not selfTarget and (target or nil) or nil,param) then
                                    local executionParam=param
                                    if verbId=='unload' then executionParam=param..':'..target.x..','..target.y end
                                    if verbId=='groove_raise_dead' then executionParam=target.x..','..target.y end
                                    result[#result+1]={unitId=id,verb=verbId,pos=Util.copy(endPos),targetPos=target and Util.copy(target) or nil,param=executionParam,path=Util.copy(destination.path)}
                                    if verbId=='groove_raise_dead' and verb:getCurrentGrooveTier(actor)==2 then
                                        for _,second in ipairs(targets) do
                                            if not Util.same(target,second) and verb:canExecute(actor,endPos,second,'') then
                                                local pairParam=executionParam..';'..second.x..','..second.y
                                                result[#result+1]={unitId=id,verb=verbId,pos=Util.copy(endPos),targetPos=Util.copy(target),param=pairParam,path=Util.copy(destination.path)}
                                            end
                                        end
                                    end
                                end
                            end
                        end
                    end
                end
            end
        end
    end
    return result
end

function Game:finishTurn()
    if self.done then return end
    if self.trace then self.trace('endOfTurn',nil,self:snapshot(true)) end
    local W=self.Wargroove
    for _, id in ipairs(Util.sortedKeys(self.units)) do
        if self.units[id].playerId==self.currentPlayer then
            self.loader.scheduler.run(function() W:doOnEndOfTurn(id) end)
            self.loader.scheduler.drain()
        end
    end
    self:processDeaths()
    self:checkEvents('endOfTurn')
    if self.done then return end
    for _, id in ipairs(self.playerOrder) do
        -- turn sequence follows the actual player IDs loaded into this state.
        if id>self.currentPlayer and not self.players[id].eliminated then self.currentPlayer=id; goto startTurn end
    end
    self.turn=self.turn+1
    for _, id in ipairs(self.playerOrder) do if not self.players[id].eliminated then self.currentPlayer=id; break end end
    ::startTurn::
    local player=self.players[self.currentPlayer]
    for _, id in ipairs(Util.sortedKeys(self.units)) do
        local u=self.units[id]
        u.hadTurn=false
        u.startPos=Util.position(u.pos)
        if u.playerId==self.currentPlayer then
            local class=self:unitClass(u)
            u.health=math.min(class.maxHealth,u.health+(class.regeneration or 0))
            player.money=player.money+(class.income or 0)
        end
    end
    W.setTurnInfo(self.turn,self.currentPlayer); W.clearCaches()
    for _, id in ipairs(Util.sortedKeys(self.units)) do
        if self.units[id].playerId==self.currentPlayer then
            self.loader.scheduler.run(function() W:doOnTurn(id) end)
            self.loader.scheduler.drain()
        end
    end
    self.loader.scheduler.drain()
    self:processDeaths()
    self.visibilityCache={}
    self:checkEvents('startOfTurn')
    if self.trace then self.trace('startOfTurn',nil,self:snapshot(true)) end
end

function Game:playAgent(directory)
    local controller=self.loader.agent(directory)
    local thread=coroutine.create(function() controller.playTurn(self.currentPlayer) end)
    local count=0
    while coroutine.status(thread)~='dead' do
        local ok,err=coroutine.resume(thread,1000)
        if not ok then error(err,0) end
        count=count+1; if count>100000 then error('Agent yielded too many times') end
    end
end

function Game:snapshot(detailed)
    local units,players,items,gizmos,locations={},{},{},{},{}
    for _, id in ipairs(Util.sortedKeys(self.units)) do units[#units+1]=Util.copy(self.units[id]) end
    for _, id in ipairs(self.playerOrder) do players[#players+1]=Util.copy(self.players[id]) end
    for _, id in ipairs(Util.sortedKeys(self.items)) do items[#items+1]=Util.copy(self.items[id]) end
    for _, key in ipairs(Util.sortedKeys(self.gizmos)) do gizmos[#gizmos+1]=Util.copy(self.gizmos[key]) end
    for _, id in ipairs(Util.sortedKeys(self.locations)) do locations[#locations+1]=Util.copy(self.locations[id]) end
    local snapshot={width=self.width,height=self.height,terrain=Util.copy(self.terrain),units=units,players=players,items=items,gizmos=gizmos,locations=locations,
        turn=self.turn,currentPlayer=self.currentPlayer,seed=self.seed,rngEnabled=self.rngEnabled,fog=self.fog,weather=self.weather,
        killRewardMultiplier=self.killRewardMultiplier,blessings=Util.copy(self.blessings),playerCounters=Util.copy(self.playerCounters),
        metaLocations=Util.copy(self.metaLocations),
        geometry=Util.copy(self.geometry),networkVersion=self.networkVersion,biome=self.biome,
        done=self.done,winner=self.winner,nextId=self.nextId,orderId=self.orderId,matchState=self.Events.getMatchState(),triggers=Util.copy(self.triggers)}
    snapshot.classModifiers={}
    for id,modifiers in pairs(self.classModifiers) do snapshot.classModifiers[tostring(id)]=Util.copy(modifiers) end
    if detailed then
        snapshot.terrainDefence={}
        snapshot.visibility={}
        snapshot.playerVisibility={}
        snapshot.unitVisibility={}
        snapshot.classes={}
        snapshot.unitClasses={}
        snapshot.weaponDamage={}
        for _,id in ipairs(self.playerOrder) do
            snapshot.visibility[tostring(id)]={}
            snapshot.playerVisibility[tostring(id)]={}
            snapshot.unitVisibility[tostring(id)]={}
        end
        for y=0,self.height-1 do
            for x=0,self.width-1 do
                local pos={x=x,y=y}
                local key=Util.key(pos,self.width)
                snapshot.terrainDefence[key]=self.Wargroove.getTerrainDefenceAt(pos)
                for _,id in ipairs(self.playerOrder) do
                    snapshot.visibility[tostring(id)][key]=self.Wargroove.canAIPlayerSeeTile(id,pos)
                    snapshot.playerVisibility[tostring(id)][key]=self.Wargroove.canPlayerSeeTile(id,pos)
                end
            end
        end
        for _,u in ipairs(units) do
            local class=self.Wargroove.getUnitClass(u.unitClassId,u.id)
            snapshot.classes[u.unitClassId]=Util.copy(self.Wargroove.getUnitClass(u.unitClassId))
            snapshot.unitClasses[tostring(u.id)]=Util.copy(class)
            for _,id in ipairs(self.playerOrder) do
                snapshot.unitVisibility[tostring(id)][tostring(u.id)]=self.Wargroove.canPlayerSeeUnit(id,u.id)
            end
            if u.garrisonClassId~='' then
                class=self.Wargroove.getUnitClass(u.garrisonClassId)
                snapshot.classes[u.garrisonClassId]=Util.copy(class)
            end
            if u.health>0 then
                for _,weapon in ipairs(class.weapons) do
                    for _,target in ipairs(units) do
                        if target.id~=u.id and target.health>0 and self:inBounds(target.pos) then
                            local key=u.id..'/'..weapon.id..'/'..target.id
                            snapshot.weaponDamage[key]=self:weaponDamage(weapon.id,u,target,false)
                        end
                    end
                end
            end
        end
    end
    return snapshot
end

return Game
