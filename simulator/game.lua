local Util = require 'simulator.util'
local createNative = require 'simulator.native'
local createLoader = require 'simulator.loader'
local Visibility = require 'simulator.visibility'
local Random = require 'simulator.random'
local EventState = require 'simulator.event_state'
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
        incomePercent=snapshot.incomePercent or 100,
        geometry=Util.copy(snapshot.geometry),visibilityCache={},observedDamage=Util.copy(snapshot.weaponDamage or {}),oracleDamage=options.oracleDamage==true,
        classModifiers={},weatherSchedule={},pendingEliminations={},pendingSightUnits={},fogRefreshPending=snapshot.fogRefreshPending==true,
        nextId=snapshot.nextId or 1,orderId=snapshot.orderId or -1,done=snapshot.done==true,winner=snapshot.winner,
        actionCount=0,rejected=0,trace=options.trace,observeResult=options.observeResult,ready=false,processingDeaths={}},Game)
    assert(#self.terrain==self.width*self.height,'Terrain dimensions do not match snapshot')
    assert(type(self.incomePercent)=='number' and self.incomePercent>=0 and self.incomePercent%1==0,'Invalid income percentage')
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
        player.money=player.money or 0; player.eliminated=player.eliminated==true
        player.opponents=nil
        self.players[player.id]=player; self.playerOrder[#self.playerOrder+1]=player.id
    end
    table.sort(self.playerOrder)
    for id,modifiers in pairs(snapshot.classModifiers or {}) do self.classModifiers[tonumber(id)]=Util.copy(modifiers) end
    for turn,weather in pairs(snapshot.weatherSchedule or {}) do self.weatherSchedule[tonumber(turn)]=weather end
    for _, data in ipairs(snapshot.units or {}) do
        local u=Util.copy(rawUnitDefaults)
        for key,value in pairs(data) do u[key]=Util.copy(value) end
        self:initializeUnit(u,data)
        self.units[u.id]=u; self.nextId=math.max(self.nextId,u.id+1)
        if not snapshot.classModifiersIncludeItems and u.itemId~='' then
            local item=rules:item(u.itemId)
            if item and item.unitClassModifierId then
                local list=self.classModifiers[u.id] or {}
                list[#list+1]=item.unitClassModifierId
                self.classModifiers[u.id]=list
            end
        end
    end
    for _, item in ipairs(snapshot.items or {}) do
        local data=Util.copy(item)
        data.itemId=assert(data.itemId or data.id,'Map item lacks its native ID')
        data.id=nil
        self.items[data.itemId]=data
        self.nextId=math.max(self.nextId,data.itemId+1)
    end
    if snapshot.pendingEliminations then
        for _,id in ipairs(snapshot.pendingEliminations) do self.pendingEliminations[id]=true end
    else
        for _,unit in pairs(self.units) do
            if self.players[unit.playerId] and self.players[unit.playerId].eliminated and unit.health>0 then
                self.pendingEliminations[unit.playerId]=true
            end
        end
    end
    for _, item in ipairs(snapshot.gizmos or {}) do self.gizmos[Util.key(item.pos,self.width)]=Util.copy(item) end
    for _, location in ipairs(snapshot.locations or {}) do self.locations[location.id]=Util.copy(location) end
    if self.fog and snapshot.fogCache then
        self.deferredVisibility={}
        for player,tiles in pairs(snapshot.fogCache) do
            local visible={}
            for key,value in ipairs(tiles) do if value then visible[key]=true end end
            self.deferredVisibility[tonumber(player)]=visible
        end
    end
    for _,id in ipairs(snapshot.pendingSightUnits or {}) do self.pendingSightUnits[id]=true end
    self:reindex()
    self.api=createNative(self)
    self.loader=createLoader(rules.directory .. '/lua',self.api,options.logger,function() self:advanceFrame() end)
    self.Wargroove=self.loader.require('wargroove/wargroove')
    self.Combat=self.loader.require('wargroove/combat')
    self.Events=self.loader.require('wargroove/events')
    self.ready=true
    self.Wargroove.setTurnInfo(self.turn,self.currentPlayer)
    self.Wargroove.setDifficulty(snapshot.damageMultiplier or 1)
    self.Wargroove.clearCaches()
    local matchState=Util.copy(snapshot.matchState or emptyMatchState)
    self.rosterCounters=EventState.takeRosterCounters(matchState)
    self.Events.startSession(matchState)
    EventState.restore(self.Events,snapshot.pendingEvents,Util.copy)
    for name,class in pairs(snapshot.metaUnitClasses or {}) do self.Wargroove.setMetaUnitClass(name,Util.copy(class)) end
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

function Game:reindex(updatedId)
    self.occupancy={}
    self.visibilityCache={}
    for id,u in pairs(self.units) do
        if not u.inTransport and self:inBounds(u.pos) then
            local key=Util.key(u.pos,self.width)
            local previous=self.occupancy[key]
            -- Some installed verbs commit a simultaneous permutation as a
            -- sequence of unit updates. A destination can temporarily hold
            -- two records until the remaining updates or deaths complete.
            assert(not previous or self.inAction, 'Two units occupy the same tile')
            if not previous or id==updatedId or (previous~=updatedId and id<previous) then
                self.occupancy[key]=id
            end
        end
    end
end

function Game:commit(unit,engineMovement)
    local raw=Util.copy(unit)
    raw.unitClass=nil; raw.hasBeenKilled=nil; raw.verbUsed=nil; raw.interactionUsed=nil
    raw.pos=Util.position(raw.pos)
    local class=self.rules:class(raw.unitClassId)
    if raw.playerId<0 and class.isNeutraliseable then raw.health=class.maxHealth end
    -- Lua's setHealth also writes attribution to its cached unit table.
    -- The native unit retains its previous death attribution on nonlethal
    -- updates, including heals and recaptures of neutralized buildings.
    local previous=self.units[raw.id]
    if self.fog and previous and not engineMovement and (not Util.same(previous.pos,raw.pos)
        or previous.playerId~=raw.playerId or previous.unitClassId~=raw.unitClassId
        or previous.inTransport~=raw.inTransport or (previous.health>0)~=(raw.health>0)) then
        self:deferVisibility()
    end
    if previous and raw.health>0 then
        raw.attackerId=previous.attackerId
        raw.attackerPlayerId=previous.attackerPlayerId
        raw.attackerUnitClass=previous.attackerUnitClass
    end
    self.units[raw.id]=raw
    self:reindex(raw.id)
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
    if self.fog and owner>=0 and self:inBounds(unit.pos) then
        self:deferVisibility()
        self.pendingSightUnits[id]=true
    end
    self.units[id]=unit; self:reindex(); return id
end

function Game:remove(id)
    local unit=self.units[id]
    if self.fog and unit and unit.health>0 and unit.playerId>=0 and self:inBounds(unit.pos) then
        self:deferVisibility()
    end
    self.pendingSightUnits[id]=nil
    self.units[id]=nil; self.classModifiers[id]=nil; self:reindex()
end

function Game:setWeather(weather,daysAhead)
    local turn=self.turn+(daysAhead or 0)
    assert(turn>=self.turn and turn%1==0,'Invalid weather schedule')
    if turn==self.turn then
        self.weather=weather
    else
        self.weatherSchedule[turn]=weather
    end
end

function Game:spawnItem(itemType,pos)
    local id=self.nextId
    self.nextId=id+1
    local definition=self.rules:item(itemType)
    if not definition then return end
    self.items[id]={itemId=id,type=itemType,pos={x=pos.x,y=pos.y},isConsumable=definition.isConsumable==true,
        unitTypeRestriction=Util.copy(definition.unitTypeRestriction or {})}
end

function Game:setHeldItem(id,itemType)
    local unit=assert(self.units[id],'Unknown item holder')
    if itemType=='' then
        local previous=self.rules:item(unit.itemId)
        if previous and previous.unitClassModifierId then self:popClassModifier(id,previous.unitClassModifierId) end
    else
        local item=self.rules:item(itemType)
        if not item then return end
        if item.unitClassModifierId then self:pushClassModifier(id,item.unitClassModifierId) end
    end
    unit.itemId=itemType
    local cached=self.Wargroove.getUnitById(id)
    if cached then cached.itemId=itemType end
    self.visibilityCache={}
end

function Game:allies(a,b)
    return a==b or (self.players[a] and self.players[b] and self.players[a].team==self.players[b].team)
end

function Game:enemies(a,b)
    return a>=0 and b>=0 and not self:allies(a,b)
end

function Game:visibilityFor(player)
    if self.actionVisibility and self.actionVisibility[player] then return self.actionVisibility[player] end
    if self.deferredVisibility and self.deferredVisibility[player] then return self.deferredVisibility[player] end
    if not self.visibilityCache[player] then self.visibilityCache[player]=Visibility.forPlayer(self,player) end
    return self.visibilityCache[player]
end

function Game:deferVisibility()
    if self.deferredVisibility then return end
    local visible={}
    for _,player in ipairs(self.playerOrder) do visible[player]=Util.copy(self:visibilityFor(player)) end
    self.deferredVisibility=visible
end

function Game:refreshVisibility()
    self.fogRefreshPending=false
    self.pendingSightUnits={}
    self.deferredVisibility=nil
    self.visibilityCache={}
    if self.actionVisibility then
        for _,player in ipairs(self.playerOrder) do self.actionVisibility[player]=Visibility.forPlayer(self,player) end
    end
end

function Game:advanceFrame()
    if self.fogRefreshPending then self:refreshVisibility() end
end

function Game:visible(player,pos)
    if not self:inBounds(pos) then return false end
    if not self.fog then return true end
    if player < 0 then player=self.currentPlayer end
    return self:visibilityFor(player)[Util.key(pos,self.width)]==true
end

function Game:movementCost(classId,pos,unit)
    if not self:inBounds(pos) then return nil end
    if self.playableBounds then
        local b=self.playableBounds
        if pos.x<b.left or pos.x>b.right or pos.y<b.top or pos.y>b.bottom then return nil end
    end
    if self.geometry and self.geometry.impassable[Util.key(pos,self.width)] then return nil end
    local class=unit and self:unitClass(unit) or self.rules:class(classId)
    local terrain=self:terrainAt(pos)
    local costs=(terrain.biomeMovementCosts or {})[self.biome] or terrain.movementCost or {}
    local cost=costs[class.movementType]
    if cost and cost > 0 and cost < 99 then return class.ignoresTerrain and 1 or cost end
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

-- Fog hides movable opponents from the path planner. Structures remain
-- represented on the map even when their surrounding terrain is concealed.
function Game:knownOccupant(player,pos)
    local id=self:unitAt(pos)
    local unit=self.units[id]
    if unit and self:enemies(player,unit.playerId) and not self:unitClass(unit).isStructure
        and not self:visible(player,pos) then return nil end
    return id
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
            local occupant=self:knownOccupant(unit.playerId,node.pos)
            if occupant==unit.id or (not occupant and self:canStandAt(unit.unitClassId,node.pos)) then results[key]=node end
            for _, pos in ipairs(self:neighbors(node.pos)) do
                local nextKey=Util.key(pos,self.width)
                local other=self.units[self:knownOccupant(unit.playerId,pos)]
                local step=self:movementCost(unit.unitClassId,pos,unit)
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
    self.winner=math.min(self.winner or id,id)
    self.players[id].victorious=true
    if self.observeResult then self.observeResult('giveVictory',id,self:snapshot(true)) end
end

function Game:eliminate(id)
    if self.players[id] and not self.players[id].eliminated then
        self.players[id].eliminated=true
        for _,unit in pairs(self.units) do
            if unit.playerId==id and unit.health>0 then self.pendingEliminations[id]=true; break end
        end
    end
    local alive={}
    for _, p in ipairs(self.playerOrder) do if not self.players[p].eliminated then alive[#alive+1]=p end end
    if self.observeResult then self.observeResult('eliminate',id,self:snapshot(true)) end
    if #self.triggers==0 and #alive==1 then self:giveVictory(alive[1]) end
end

function Game:cleanupEliminations(observeSettled)
    while not self.done and next(self.pendingEliminations) do
        local pending=self.pendingEliminations
        self.pendingEliminations={}
        local any=false
        for _,unit in pairs(self.units) do
            if pending[unit.playerId] then
                unit.health=0
                unit.killedByLosing=true
                any=true
            end
        end
        if any then
            self.Wargroove.clearCaches()
            self:processDeaths()
            self.Wargroove.clearCaches()
            if observeSettled then observeSettled(self:snapshot(true)) end
            self:checkEvents('endOfUnitTurn')
        end
    end
end

function Game:processDeaths()
    local queued={}
    local function report(unit)
        if self:inBounds(unit.pos) then
            self.Wargroove.reportUnitDeath(unit.id,unit.attackerId,unit.attackerPlayerId,unit.attackerUnitClass)
        end
    end
    local function execute(id)
        local unit=self.units[id]
        if not unit then return end
        local verbId=self.rules:class(unit.unitClassId).deathVerbId or 'default_death'
        local verb=self:verb(verbId)
        verb:executeEntry(id,verbId,Util.copy(unit.pos),tostring(unit.attackerId),{},true,false)
        self.loader.scheduler.drain()
    end
    for _, id in ipairs(Util.sortedKeys(self.units)) do
        local u=self.units[id]
        if u and u.health<=0 and not self.processingDeaths[id] then
            self.processingDeaths[id]=true
            local class=self.rules:class(u.unitClassId)
            if class.isNeutraliseable then
                report(u)
                u.playerId=-1; u.health=class.maxHealth
                self.processingDeaths[id]=nil
            else
                queued[#queued+1]=id
                if #queued==1 then execute(id) end
            end
        end
    end
    -- Further death scripts run in reverse queue order while dead entities
    -- remain queryable. The native engine then reports and removes them.
    for index=#queued,2,-1 do execute(queued[index]) end
    for index=#queued,1,-1 do
        local id=queued[index]
        local unit=self.units[id]
        if unit then
            local class=self.rules:class(unit.unitClassId)
            report(unit)
            if #self.triggers==0 and (class.isCommander or class.isHQ) then self:eliminate(unit.playerId) end
            self:remove(id)
        end
        self.processingDeaths[id]=nil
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
    if not class.isStructure and next(self.items) then add('pickup') end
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
        local other=self.units[self:knownOccupant(unit.playerId,pos)]
        local step=self:movementCost(unit.unitClassId,pos,unit)
        if Util.distance(path[i-1],pos)~=1 or not step or not self:canCross(unit,other) then return false end
        cost=cost+step
    end
    local occupant=self:knownOccupant(unit.playerId,endPos)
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

function Game:validate(action,internal)
    if self.done then return nil,'match complete' end
    local unit=self.units[action.unitId]
    if not unit or unit.playerId~=self.currentPlayer or unit.hadTurn or unit.inTransport or unit.health<=0 then return nil,'unit cannot act' end
    if not self:inBounds(action.pos) then return nil,'destination outside map' end
    if not Util.contains(self:availableVerbs(unit),action.verb) and not (internal and action.verb=='ambushed') then
        return nil,'unavailable verb'
    end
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
        targetPos={x=endPos.x,y=endPos.y}
    end
    if not action.ignoreRange then
        local targetType=verb:getTargetType()
        if targetType and not selfTarget then
            local targetFound=false
            if action.targetPos then
                local range=math.min(verb:getMaximumRange(actor,endPos),self.width+self.height)
                for _,target in ipairs(W.getTargetsInRangeAfterMove(actor,endPos,endPos,range,targetType)) do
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

function Game:ambushOrder(action,validated)
    if not self.fog or action.verb=='ambushed' then return nil end
    local unit=self.units[action.unitId]
    local path=validated.path
    local lastSafe=1
    for i=2,#path do
        local pos=path[i]
        local occupant=self.units[self:unitAt(pos)]
        if occupant and (not self:canCross(unit,occupant) or i==#path) then
            local shortened={}
            for j=1,lastSafe do shortened[j]=Util.copy(path[j]) end
            local destination=shortened[#shortened]
            return {unitId=unit.id,verb='ambushed',pos=destination,targetPos=destination,param='ok',path=shortened,usesTurn=true,
                scripted=action.scripted,executingScript=action.executingScript,requestedOrder=Util.copy(action)}
        end
        if not occupant and self:canStandAt(unit.unitClassId,pos) then lastSafe=i end
    end
end

-- Run the installed pre-execution callback with explicit agent choices. The
-- separate Lua session keeps selection state and cancellation local to planning.
function Game:prepareAction(action,choose)
    local unit=self.units[action.unitId]
    if self.done or not unit or unit.playerId~=self.currentPlayer or unit.hadTurn or unit.inTransport or unit.health<=0 then
        return nil,'unit cannot act'
    end
    if not self:inBounds(action.pos) or not Util.contains(self:availableVerbs(unit),action.verb) then
        return nil,'invalid verb or destination'
    end
    local path=self:actionPath(action,unit)
    if not path then return nil,'unreachable destination' end
    local definition=self.rules.raw.verbs[action.verb]
    local prepared=Util.copy(action)
    prepared.path=path
    if not definition.preExecute then
        local valid,reason=self:validate(prepared)
        if not valid then return nil,reason end
        return prepared
    end
    local planning=Game.new(self.rules,self:snapshot())
    local actor=planning.Wargroove.getUnitById(unit.id)
    local verb=planning:verb(action.verb)
    local target=definition.targetted and action.targetPos or nil
    local param=action.param or ''
    if not verb:canExecute(actor,action.pos,target,param) then return nil,'verb cannot execute' end
    local selection={actor=actor,verb=verb,endPos=action.pos,target=target,param=param}
    selection.choose=function(kind,options)
        local value=choose(kind,Util.copy(options))
        if value==nil then return nil end
        for _,option in ipairs(options) do
            if value==option or (kind=='target' and type(value)=='table' and Util.same(value,option)) then
                return Util.copy(option)
            end
        end
        error('Invalid '..kind..' selection')
    end
    planning.selection=selection
    local thread=coroutine.create(function() return verb:preExecute(actor,target,param,action.pos) end)
    for frame=1,10000 do
        if frame>1 then planning:advanceFrame() end
        local ok,shouldExecute,executionParam=coroutine.resume(thread,1000)
        if not ok then error(shouldExecute,0) end
        if coroutine.status(thread)=='dead' then
            if not shouldExecute then return nil,'selection cancelled' end
            prepared.param=executionParam or param
            prepared.targetPos=selection.target or action.targetPos
            local valid,reason=planning:validate(prepared)
            if not valid then return nil,reason end
            return prepared
        end
    end
    error('Unfinished verb preparation')
end

function Game:apply(action,observeSettled,internal,observeReport)
    local validated,reason=self:validate(action,internal)
    if not validated then self.rejected=self.rejected+1; return false,reason end
    local ambush=self:ambushOrder(action,validated)
    if ambush then
        action=ambush
        validated=assert(self:validate(action,true))
    end
    if self.trace then self.trace('before',action,self:snapshot(true)) end
    self.inAction=true
    local previousScript=self.executingScript
    self.executingScript=action.executingScript
    if self.executingScript==nil then self.executingScript=action.scripted==true end
    local W=self.Wargroove
    local id=action.unitId
    local usesTurn=action.usesTurn~=false
    -- The native verb sees the union of visibility at the original and
    -- destination positions. Ownership and spawns refresh on the next frame.
    local previousVisibility=self.actionVisibility
    if self.fog then
        local visible={}
        for _,player in ipairs(self.playerOrder) do
            visible[player]=Util.copy(self:visibilityFor(player))
        end
        self.actionVisibility=visible
    end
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
        self:commit(actor,true)
        if self.actionVisibility and not self.pendingSightUnits[id] then
            for _,player in ipairs(self.playerOrder) do
                if self:allies(player,actor.playerId) then
                    Visibility.addUnit(self,actor,self.actionVisibility[player])
                end
            end
        end
    end
    if self.units[id] then W.clearCaches() end
    -- Script dispatch commits on the first ordinary suspension. An immediate
    -- native cutscene takes control before that command reaches the queue.
    -- Synchronous and player-selected verbs report usage before submission.
    local previousEntry=self.scriptEntry
    local entry=action.scripted and {} or nil
    self.scriptEntry=entry
    local suspended=validated.verb:executeEntry(id,action.verb,validated.targetPos,action.param or '',validated.path,usesTurn,false)
    self.scriptEntry=previousEntry
    local delayed=entry and suspended
    if delayed and not entry.cinematic then self.orderId=self.orderId+1 end
    self.loader.scheduler.drain()
    if observeReport then observeReport(self.orderId) end
    if not delayed then self.orderId=self.orderId+1 end
    self:processDeaths()
    for _,unit in pairs(self.units) do unit.startPos=Util.position(unit.pos) end
    W.clearCaches()
    self.inAction=false; self.actionCount=self.actionCount+1
    self.executingScript=previousScript
    if observeSettled then observeSettled(self:snapshot(true)) end
    if not action.scripted then
        self:checkEvents('endOfUnitTurn')
        self:cleanupEliminations()
    end
    self.actionVisibility=previousVisibility
    if not action.scripted and not previousVisibility then self:refreshVisibility() end
    if self.trace then self.trace('after',action,self:snapshot(true)) end
    return true
end

function Game:requestAction(selectable,destinations,targets,verb,usesTurn,ignoreRange,ignoreSpeed,param)
    if #targets==0 then targets={false} end
    for _, id in ipairs(selectable) do
        for _, pos in ipairs(destinations) do
            for _, target in ipairs(targets) do
                local ok=self:apply({unitId=id,pos=pos,targetPos=target or nil,verb=verb,param=param or '',usesTurn=usesTurn,
                    ignoreRange=ignoreRange,ignoreTerrainSpeed=ignoreSpeed,scripted=true})
                if ok then return true end
            end
        end
    end
    return false
end

function Game:appendUnloadActions(result,actor,endPos,path,verb)
    if not verb:canExecuteAnywhere(actor) or not verb:canExecuteAt(actor,endPos) then return end
    local placements,occupied,targets={},{},{}
    for _,id in ipairs(actor.loadedUnits) do
        targets[id]=verb:getTargets(actor,endPos,tostring(id))
    end
    local function addFrom(start)
        for i=start,#actor.loadedUnits do
            local id=actor.loadedUnits[i]
            for _,target in ipairs(targets[id]) do
                local key=Util.key(target,self.width)
                if not occupied[key] then
                    placements[id]=target; occupied[key]=true
                    result[#result+1]={unitId=actor.id,verb='unload',pos=Util.copy(endPos),targetPos=Util.copy(target),
                        param=verb:targetsToString(placements),path=Util.copy(path)}
                    addFrom(i+1)
                    placements[id]=nil; occupied[key]=nil
                end
            end
        end
    end
    addFrom(1)
end

function Game:legalActions(choose,allowedVerbs)
    if self.done then return {} end
    local result={}
    self.Wargroove.clearCaches()
    local defaultPreparation=self.loader.require('wargroove/verb').preExecute
    for _, id in ipairs(Util.sortedKeys(self.units)) do
        local unit=self.units[id]
        if unit.playerId==self.currentPlayer and not unit.hadTurn and not unit.inTransport and unit.health>0 then
            local actor=self.Wargroove.getUnitById(id)
            local reachable=self:reachable(unit)
            local verbs=self:availableVerbs(unit)
            if allowedVerbs then
                local filtered={}
                for _,verb in ipairs(verbs) do
                    if allowedVerbs[verb] then filtered[#filtered+1]=verb end
                end
                verbs=filtered
            end
            for _, key in ipairs(Util.sortedKeys(reachable)) do
                local destination=reachable[key]
                local endPos=destination.pos
                for _, verbId in ipairs(verbs) do
                    local verb=self:verb(verbId)
                    local targetType=verb:getTargetType()
                    local definition=self.rules.raw.verbs[verbId]
                    local selfTarget=not definition.targetted and not definition.preExecute
                    local params=verbId=='recruit' and unit.recruits or {''}
                    if verbId=='unload' then
                        self:appendUnloadActions(result,actor,endPos,destination.path,verb)
                        goto nextVerb
                    end
                    for _, param in ipairs(params) do
                        if verb:canExecuteAnywhere(actor) and verb:canExecuteAt(actor,endPos) then
                            local targets=selfTarget and {endPos} or (targetType and verb:getTargets(actor,endPos,param) or {false})
                            for _, target in ipairs(targets) do
                                if verb:canExecute(actor,endPos,not selfTarget and (target or nil) or nil,param) then
                                    local executionParam=param
                                    if verbId=='groove_raise_dead' then executionParam=target.x..','..target.y end
                                    local action={unitId=id,verb=verbId,pos=Util.copy(endPos),targetPos=target and Util.copy(target) or nil,
                                        param=executionParam,path=Util.copy(destination.path)}
                                    if definition.preExecute and verb.preExecute~=defaultPreparation and verbId~='groove_raise_dead' then
                                        local firstTarget=not definition.targetted and target
                                        action=self:prepareAction(action,function(kind,options)
                                            if choose then return choose(action,kind,options) end
                                            if kind=='target' and firstTarget then
                                                local preferred=firstTarget
                                                firstTarget=nil
                                                for _,option in ipairs(options) do
                                                    if Util.same(preferred,option) then return option end
                                                end
                                            end
                                            return options[1]
                                        end)
                                    end
                                    if action then result[#result+1]=action end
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
                    ::nextVerb::
                end
            end
        end
    end
    return result
end

function Game:submitEndTurn()
    if not self.done then self.orderId=self.orderId+1 end
end

function Game:finishTurn(orderAlreadyCounted,observeStart)
    if self.done then return end
    -- The native end-of-turn callback observes the submitted turn order's ID.
    -- Replay can start at that callback with the increment already recorded.
    if not orderAlreadyCounted then self:submitEndTurn() end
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
    if self.weatherSchedule[self.turn] then
        self.weather=self.weatherSchedule[self.turn]
        self.weatherSchedule[self.turn]=nil
    end
    for _, id in ipairs(self.playerOrder) do if not self.players[id].eliminated then self.currentPlayer=id; break end end
    ::startTurn::
    self:startTurn(observeStart)
end

function Game:startTurn(observeStart)
    local W=self.Wargroove
    local player=self.players[self.currentPlayer]
    local income=0
    for _, id in ipairs(Util.sortedKeys(self.units)) do
        local u=self.units[id]
        u.hadTurn=false
        u.startPos=Util.position(u.pos)
        if u.playerId==self.currentPlayer then
            local class=self:unitClass(u)
            u.health=math.min(class.maxHealth,u.health+(class.regeneration or 0))
            local baseIncome=self.rules:class(u.unitClassId).income or 0
            local modifier=(class.income or 0)-baseIncome
            local scaled=math.floor(baseIncome*self.incomePercent/100)
            income=income+math.max(0,scaled+modifier)
        end
    end
    player.money=player.money+income
    W.setTurnInfo(self.turn,self.currentPlayer); W.clearCaches()
    for _, id in ipairs(Util.sortedKeys(self.units)) do
        if self.units[id].playerId==self.currentPlayer then
            self.loader.scheduler.run(function() W:doOnTurn(id) end)
            self.loader.scheduler.drain()
        end
    end
    self.loader.scheduler.drain()
    self:processDeaths()
    self:refreshVisibility()
    if observeStart then observeStart(self:snapshot(true)) end
    if self.trace then self.trace('startOfTurn',nil,self:snapshot(true)) end
    self:checkEvents('startOfTurn')
    self:cleanupEliminations()
end

function Game:beginMatch(observeStart,rosterCounters)
    self:checkEvents('startOfMatch')
    if rosterCounters then self.rosterCounters=Util.copy(rosterCounters) end
    if not self.done then self:startTurn(observeStart) end
end

function Game:playAgent(directory)
    local controller=self.loader.agent(directory)
    local thread=coroutine.create(function() controller.playTurn(self.currentPlayer) end)
    local count=0
    while coroutine.status(thread)~='dead' do
        local ok,err=coroutine.resume(thread,1000)
        if not ok then error(err,0) end
        count=count+1; if count>100000 then error('Agent yielded too many times') end
        if coroutine.status(thread)~='dead' then self:advanceFrame() end
    end
end

function Game:snapshot(detailed)
    local units,players,items,gizmos,locations={},{},{},{},{}
    for _, id in ipairs(Util.sortedKeys(self.units)) do units[#units+1]=Util.copy(self.units[id]) end
    for _, id in ipairs(self.playerOrder) do players[#players+1]=Util.copy(self.players[id]) end
    for _, id in ipairs(Util.sortedKeys(self.items)) do items[#items+1]=Util.copy(self.items[id]) end
    for _, key in ipairs(Util.sortedKeys(self.gizmos)) do gizmos[#gizmos+1]=Util.copy(self.gizmos[key]) end
    for _, id in ipairs(Util.sortedKeys(self.locations)) do locations[#locations+1]=Util.copy(self.locations[id]) end
    local matchState=self.Events.getMatchState()
    for _,counter in ipairs(self.rosterCounters) do matchState.mapCounters[#matchState.mapCounters+1]=Util.copy(counter) end
    local snapshot={width=self.width,height=self.height,terrain=Util.copy(self.terrain),units=units,players=players,items=items,gizmos=gizmos,locations=locations,
        turn=self.turn,currentPlayer=self.currentPlayer,seed=self.seed,rngEnabled=self.rngEnabled,fog=self.fog,weather=self.weather,
        killRewardMultiplier=self.killRewardMultiplier,incomePercent=self.incomePercent,blessings=Util.copy(self.blessings),playerCounters=Util.copy(self.playerCounters),
        metaLocations=Util.copy(self.metaLocations),damageMultiplier=self.Wargroove.getDamageMultiplier(),
        geometry=Util.copy(self.geometry),networkVersion=self.networkVersion,biome=self.biome,
        done=self.done,winner=self.winner,nextId=self.nextId,orderId=self.orderId,matchState=EventState.normalizeMatchState(matchState),triggers=Util.copy(self.triggers)}
    snapshot.pendingEvents=EventState.capture(self.Events,Util.copy)
    snapshot.pendingEliminations=Util.sortedKeys(self.pendingEliminations)
    local publishedVisibility=self.actionVisibility or self.deferredVisibility
    if publishedVisibility then
        snapshot.fogCache={}
        for player,visible in pairs(publishedVisibility) do
            local tiles={}
            for key=1,self.width*self.height do tiles[key]=visible[key]==true end
            snapshot.fogCache[tostring(player)]=tiles
        end
        snapshot.pendingSightUnits=Util.sortedKeys(self.pendingSightUnits)
    end
    if self.fogRefreshPending then snapshot.fogRefreshPending=true end
    snapshot.metaUnitClasses={}
    for _,name in ipairs({'last_death','last_recruit'}) do
        snapshot.metaUnitClasses[name]=Util.copy(self.Wargroove.getMetaUnitClass(name))
    end
    snapshot.classModifiers={}
    for id,modifiers in pairs(self.classModifiers) do snapshot.classModifiers[tostring(id)]=Util.copy(modifiers) end
    snapshot.classModifiersIncludeItems=true
    snapshot.weatherSchedule={}
    for turn,weather in pairs(self.weatherSchedule) do snapshot.weatherSchedule[tostring(turn)]=weather end
    if detailed then
        snapshot.nativeUnitOrder=self.api.getAllUnits()
        for _,player in ipairs(players) do player.opponents=self.api.getNumberOfOpponents(player.id) end
        snapshot.terrainDefence={}
        snapshot.skyDefence={}
        snapshot.counterModifier={}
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
                snapshot.skyDefence[key]=self.Wargroove.getSkyDefenceAt(pos)
                snapshot.counterModifier[key]=self.Wargroove.getCounterModifierAt(pos)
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
