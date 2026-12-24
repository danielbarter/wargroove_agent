-- Opt-in mod hook for collecting the original engine's observable tactical
-- states and actual executed verb paths. It performs read-only queries.
local Wargroove = require 'wargroove/wargroove'
local Events = require 'wargroove/events'
local Verb = require 'wargroove/verb'
local Json = require 'schnitty_ai/sim_json'
local Catalog = require 'schnitty_ai/sim_catalog'
local EventState = require 'schnitty_ai/sim_event_state'
local Capture = {}
local sequence=0
local pending=nil
local installed=false
local lastReported=nil
local catalogEmitted=false
local classModifiers={}
local heldItems={}
local weatherSchedule={}
local matchResultPending=false
local pendingRequest=nil
local eliminatedPlayers={}

local function observeModifier(id,modifier,remove)
    if not modifier then return end
    local key=tostring(id)
    local list=classModifiers[key] or {}
    if remove then
        for i=#list,1,-1 do
            if list[i]==modifier then table.remove(list,i); break end
        end
    else
        list[#list+1]=modifier
    end
    classModifiers[key]=#list>0 and list or nil
end

local function observeItem(id,item,remove)
    observeModifier(id,(Catalog.itemModifiers or {})[item],remove)
    heldItems[tostring(id)]=remove and '' or item
end

local function clean(value,visited)
    local kind=type(value)
    if kind=='string' or kind=='boolean' or kind=='number' then return value end
    if kind~='table' then return nil end
    visited=visited or {}
    if visited[value] then return nil end
    visited[value]=true
    local result={}
    for key, child in pairs(value) do
        if (type(key)=='string' or type(key)=='number') and key~='unitClass' then
            local item=clean(child,visited)
            if item~=nil then result[key]=item end
        end
    end
    visited[value]=nil
    return result
end

local function snapshot()
    local size=Wargroove.getMapSize()
    local state={gameBuild=Catalog.build,width=size.x,height=size.y,terrain={},terrainDefence={},skyDefence={},counterModifier={},units={},players={},classes={},unitClasses={},classModifiers={},weaponDamage={},visibility={},playerVisibility={},unitVisibility={},locations={},
        turn=Wargroove.getTurnNumber(),currentPlayer=Wargroove.getCurrentPlayerId(),weather=Wargroove.getCurrentWeather(),
        networkVersion=Wargroove.getNetworkVersion(),biome=Wargroove.getBiome(),rngEnabled=Wargroove.isRNGEnabled(),fog=false,
        orderId=Wargroove.getOrderId(),killRewardMultiplier=Wargroove.getKillRewardMultiplier(),
        damageMultiplier=Wargroove.getDamageMultiplier(),done=false}
    for player=0,Wargroove.getNumPlayers(true)-1 do
        local victorious=Wargroove.isPlayerVictorious(player)
        state.players[#state.players+1]={id=player,team=Wargroove.getPlayerTeam(player),money=Wargroove.getMoney(player),
            childOf=Wargroove.getPlayerChildOf(player),human=Wargroove.isHuman(player),victorious=victorious,
            opponents=Wargroove.getNumberOfOpponents(player),eliminated=eliminatedPlayers[player]==true}
        if victorious then
            state.done=true
            if state.winner==nil then state.winner=player end
        end
        state.visibility[tostring(player)]={}
        state.playerVisibility[tostring(player)]={}
        state.unitVisibility[tostring(player)]={}
    end
    state.weatherSchedule={}
    for turn,weather in pairs(weatherSchedule) do
        if turn>state.turn then state.weatherSchedule[tostring(turn)]=weather end
    end
    local locationIds={}
    for y=0,size.y-1 do
        for x=0,size.x-1 do
            local pos={x=x,y=y}; local key=x+y*size.x+1
            state.terrain[key]=Wargroove.getTerrainNameAt(pos)
            state.terrainDefence[key]=Wargroove.getTerrainDefenceAt(pos)
            state.skyDefence[key]=Wargroove.getSkyDefenceAt(pos)
            state.counterModifier[key]=Wargroove.getCounterModifierAt(pos)
            for _,p in ipairs(state.players) do
                local visible=Wargroove.canAIPlayerSeeTile(p.id,pos)
                state.visibility[tostring(p.id)][key]=visible
                state.playerVisibility[tostring(p.id)][key]=Wargroove.canPlayerSeeTile(p.id,pos)
                state.fog=state.fog or not visible
            end
            for _,id in ipairs(Wargroove.getLocationIdsAt(x,y) or {}) do locationIds[id]=true end
        end
    end
    for id in pairs(locationIds) do local loc=Wargroove.getLocationById(id); if loc then state.locations[#state.locations+1]=clean(loc) end end
    local units={}
    local pendingEliminations={}
    local allIds=Wargroove.getAllUnitIds()
    for _,id in ipairs(allIds) do
        local unit=Wargroove.getUnitById(id)
        if unit then
            local key=tostring(id)
            if heldItems[key]==nil then observeItem(id,unit.itemId or '',false) end
            units[#units+1]=unit
            state.units[#state.units+1]=clean(unit)
            if eliminatedPlayers[unit.playerId] and unit.health>0 then pendingEliminations[unit.playerId]=true end
            state.classes[unit.unitClassId]=clean(Wargroove.getUnitClass(unit.unitClassId))
            state.unitClasses[tostring(id)]=clean(unit.unitClass)
            for _,p in ipairs(state.players) do
                state.unitVisibility[tostring(p.id)][tostring(id)]=Wargroove.canPlayerSeeUnit(p.id,id)
            end
            if classModifiers[tostring(id)] then state.classModifiers[tostring(id)]=clean(classModifiers[tostring(id)]) end
        end
    end
    -- Record iteration order separately to diagnose multi-unit death reports.
    state.nativeUnitOrder=clean(allIds)
    state.pendingEliminations={}
    for id in pairs(pendingEliminations) do state.pendingEliminations[#state.pendingEliminations+1]=id end
    table.sort(state.pendingEliminations)
    table.sort(state.units,function(a,b) return a.id<b.id end)
    for _,a in ipairs(units) do
        if a.health>0 then
            local class=a.unitClass
            if a.garrisonClassId and a.garrisonClassId~='' then class=Wargroove.getUnitClass(a.garrisonClassId); state.classes[a.garrisonClassId]=clean(class) end
            for _,weapon in ipairs(class.weapons or {}) do
                for _,d in ipairs(units) do
                    if a.id~=d.id and d.health>0 and d.pos.x>=0 and d.pos.y>=0 then
                        local ok,damage=pcall(Wargroove.getWeaponDamage,weapon,a,d)
                        if ok and type(damage)=='number' then state.weaponDamage[a.id..'/'..weapon.id..'/'..d.id]=damage end
                    end
                end
            end
        end
    end
    state.items=clean(Wargroove.getMapItemsAtLocation(nil))
    state.gizmos=clean(Wargroove.getGizmosAtLocation(nil))
    state.triggers=clean(Wargroove.getMapTriggers())
    state.matchState=EventState.normalizeMatchState(clean(Events.getMatchState()))
    state.pendingEvents=EventState.capture(Events,clean)
    state.metaUnitClasses={}
    for _,name in ipairs({'last_death','last_recruit'}) do state.metaUnitClasses[name]=clean(Wargroove.getMetaUnitClass(name)) end
    if Catalog.itemModifiers then state.classModifiersIncludeItems=true end
    return state
end

local function emit(kind, action)
    sequence=sequence+1
    local ok,state=pcall(snapshot)
    if ok then
        print('SCHNITTY_TRACE '..Json.encode({sequence=sequence,event=kind,action=clean(action),state=state}))
    else
        print('SCHNITTY_TRACE_ERROR '..tostring(state))
    end
end

local function emitCatalog()
    local ok, result=pcall(function()
        local catalog={build=Catalog.build,classes={},grooves={},terrains={},items={},recruitable={},standAt={},random={}}
        local representatives={}
        for _,id in ipairs(Catalog.classes) do
            local class=Wargroove.getUnitClass(id)
            if class then
                catalog.classes[id]=clean(class)
                local previous=representatives[class.movementType]
                if not previous or class.moveRange>previous.moveRange then representatives[class.movementType]=class end
            end
        end
        for _,id in ipairs(Catalog.grooves) do catalog.grooves[id]=clean(Wargroove.getGroove(id)) end
        for _,id in ipairs(Catalog.terrains) do catalog.terrains[id]=clean(Wargroove.getTerrainByName(id)) end
        for _,id in ipairs(Catalog.items or {}) do catalog.items[id]=clean(Wargroove.getItem(id)) end
        for player=0,Wargroove.getNumPlayers(true)-1 do
            local recruitable={}
            for _,id in ipairs(Catalog.classes) do recruitable[id]=Wargroove.canPlayerRecruit(player,id) end
            catalog.recruitable[tostring(player)]=recruitable
        end
        for _,str in ipairs({'','a','b','ab','ba','abc','hello','0','1','123456789','schnitty_ai','test:0:1:'}) do
            catalog.random[#catalog.random+1]={input=str,value=Wargroove.pseudoRandomFromString(str)}
        end
        local size=Wargroove.getMapSize()
        local geometry={width=size.x,height=size.y,terrain={},impassable={},movementCost={},standable={},compatible={},representatives={}}
        for movement,class in pairs(representatives) do
            geometry.representatives[movement]=class.id
            geometry.standable[movement]={}
            geometry.compatible[movement]={}
        end
        for y=0,size.y-1 do
            for x=0,size.x-1 do
                local pos={x=x,y=y}
                local key=x+y*size.x+1
                geometry.terrain[key]=Wargroove.getTerrainNameAt(pos)
                geometry.impassable[key]=Wargroove.isTerrainImpassableAt(pos)
                geometry.movementCost[key]=Wargroove.getTerrainMovementCostAt(pos)
                for movement,class in pairs(representatives) do
                    geometry.standable[movement][key]=Wargroove.canStandAt(class.id,pos)
                    geometry.compatible[movement][key]=Wargroove.hasCompatibleMovementType(class.id,pos)
                end
            end
        end
        print('SCHNITTY_GEOMETRY '..Json.encode(geometry))
        return catalog
    end)
    if ok then print('SCHNITTY_CATALOG '..Json.encode(result))
    else print('SCHNITTY_CATALOG_ERROR '..tostring(result)) end
end

function Capture.init()
    if installed then return end
    installed=true
    for _,name in ipairs({'eliminate','giveVictory'}) do
        local original=Wargroove[name]
        Wargroove[name]=function(player)
            print('SCHNITTY_MATCH_RESULT '..Json.encode({operation=name,player=player,orderId=Wargroove.getOrderId()}))
            local result=original(player)
            if name=='eliminate' then eliminatedPlayers[player]=true end
            matchResultPending=true
            emit('matchResult',{operation=name,player=player})
            return result
        end
    end
    local originalDeath=Wargroove.reportUnitDeath
    Wargroove.reportUnitDeath=function(id,attackerId,attackerPlayerId,attackerUnitClass)
        local reported=originalDeath(id,attackerId,attackerPlayerId,attackerUnitClass)
        if reported then
            print('SCHNITTY_DEATH_REPORT '..Json.encode({unitId=id,attackerId=attackerId,attackerPlayerId=attackerPlayerId,
                attackerUnitClass=attackerUnitClass,orderId=Wargroove.getOrderId()}))
        end
        return reported
    end
    -- Record which wrapped operations advance the native order counter.
    -- Most mutations leave it untouched, so emit only observed changes.
    for _,name in ipairs({'unitAction','changeMoney','setMoney','unlockAchievement','startCombat',
        'doLuaDeathCheck','spawnUnit','updateUnit','waitTime','waitFrame'}) do
        local original=Wargroove[name]
        Wargroove[name]=function(...)
            if sequence==0 then return original(...) end
            if name=='unitAction' then
                local selectable,_,_,verb=...
                pendingRequest={selectable=clean(selectable),verb=verb}
            end
            local before=Wargroove.getOrderId()
            local result=table.pack(original(...))
            local after=Wargroove.getOrderId()
            if before~=after then
                local duration=name=='waitTime' and (' '..tostring(select(1,...))) or ''
                print('SCHNITTY_ORDER_ID '..name..' '..before..' '..after..duration)
            end
            return table.unpack(result,1,result.n)
        end
    end
    local originalClear=Wargroove.clearCaches
    -- A suspended scripted verb can leave a report pending until the next
    -- engine command. Identify the callback initiating that cache refresh.
    local nextEvent
    local originalCheck=Wargroove.checkTriggers
    Wargroove.checkTriggers=function(state)
        nextEvent=state
        local result=originalCheck(state)
        nextEvent=nil
        return result
    end
    local originalWeather=Wargroove.setWeather
    Wargroove.setWeather=function(weather,daysAhead)
        local result=originalWeather(weather,daysAhead)
        if daysAhead and daysAhead>0 then weatherSchedule[Wargroove.getTurnNumber()+daysAhead]=weather end
        return result
    end
    local originalPush=Wargroove.pushUnitClassModifier
    Wargroove.pushUnitClassModifier=function(id,modifier)
        local result=originalPush(id,modifier)
        observeModifier(id,modifier,false)
        return result
    end
    local originalPop=Wargroove.popUnitClassModifier
    Wargroove.popUnitClassModifier=function(id,modifier)
        local result=originalPop(id,modifier)
        observeModifier(id,modifier,true)
        return result
    end
    local originalEquip=Wargroove.equipItem
    Wargroove.equipItem=function(unit,item)
        local result=originalEquip(unit,item)
        observeItem(unit.id,item,false)
        return result
    end
    local originalPickup=Wargroove.pickupItem
    Wargroove.pickupItem=function(unit,itemId)
        local item=Wargroove.getMapItemById(itemId)
        local result=originalPickup(unit,itemId)
        if item and not item.isConsumable then observeItem(unit.id,item.type,false) end
        return result
    end
    local originalUnequip=Wargroove.unequipItem
    Wargroove.unequipItem=function(unit)
        local item=heldItems[tostring(unit.id)] or unit.itemId
        local result=originalUnequip(unit)
        observeItem(unit.id,item,true)
        return result
    end
    local originalDrop=Wargroove.dropItem
    Wargroove.dropItem=function(unit,pos)
        local item=heldItems[tostring(unit.id)] or unit.itemId
        local result=originalDrop(unit,pos)
        observeItem(unit.id,item,true)
        return result
    end
    Wargroove.clearCaches=function(...)
        local boundary=nextEvent
        nextEvent=nil
        local result=originalClear(...)
        if pending then
            local action=pending; pending=nil
            emit('before',action)
            lastReported=nil
        elseif lastReported then
            lastReported.cacheRefreshEvent=boundary
            emit('settled',lastReported)
            lastReported=nil
        end
        return result
    end
    local originalExecute=Verb.doExecuteEntry
    Verb.doExecuteEntry=function(self,id,verb,isGroove,target,param,path,usesTurn,telegraph)
        pending={unitId=id,verb=verb,targetPos=target,param=param,path=path,pos=path and path[#path],usesTurn=usesTurn,isGroove=isGroove}
        if pendingRequest and (pendingRequest.verb==verb or verb=='ambushed') then
            for _,actor in ipairs(pendingRequest.selectable) do
                if actor==id then pending.scripted=true; pendingRequest=nil; break end
            end
        end
        pending.executingScript=Wargroove.isExecutingScript()
        return originalExecute(self,id,verb,isGroove,target,param,path,usesTurn,telegraph)
    end
    local originalReport=Wargroove.reportVerbUsed
    Wargroove.reportVerbUsed=function(id,verb,isGroove,target,param,path)
        local result=originalReport(id,verb,isGroove,target,param,path)
        lastReported={unitId=id,verb=verb,targetPos=target,param=param,path=path,pos=path and path[#path],isGroove=isGroove}
        emit('after',lastReported)
        return result
    end
    local originalEvents=Events.doCheckEvents
    Events.doCheckEvents=function(state)
        if state=='startOfMatch' then
            lastReported=nil; catalogEmitted=false; weatherSchedule={}; classModifiers={}; heldItems={}
            matchResultPending=false; pendingRequest=nil
            eliminatedPlayers={}
        end
        if state=='startOfTurn' or state=='endOfTurn' then pendingRequest=nil end
        if state=='startOfTurn' and not catalogEmitted then
            emitCatalog()
            catalogEmitted=true
        end
        if state=='startOfMatch' or state=='startOfTurn' or state=='endOfTurn' or state=='endOfUnitTurn' or state=='endOfMatch' then emit(state) end
        if state=='endOfUnitTurn' or state=='endOfTurn' then lastReported=nil end
        local result=originalEvents(state)
        if matchResultPending then
            matchResultPending=false
            emit('eventComplete',{state=state})
        end
        return result
    end
    print('SCHNITTY_TRACE_ENABLED')
end

return Capture
