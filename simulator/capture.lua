-- Opt-in mod hook for collecting the original engine's observable tactical
-- states and actual executed verb paths. It performs read-only queries.
local Wargroove = require 'wargroove/wargroove'
local Events = require 'wargroove/events'
local Verb = require 'wargroove/verb'
local Json = require 'schnitty_ai/sim_json'
local Catalog = require 'schnitty_ai/sim_catalog'
local Capture = {}
local sequence=0
local pending=nil
local installed=false
local lastReported=nil
local catalogEmitted=false
local classModifiers={}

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
    local state={gameBuild=Catalog.build,width=size.x,height=size.y,terrain={},terrainDefence={},units={},players={},classes={},unitClasses={},classModifiers={},weaponDamage={},visibility={},playerVisibility={},unitVisibility={},locations={},
        turn=Wargroove.getTurnNumber(),currentPlayer=Wargroove.getCurrentPlayerId(),weather=Wargroove.getCurrentWeather(),
        networkVersion=Wargroove.getNetworkVersion(),biome=Wargroove.getBiome(),rngEnabled=Wargroove.isRNGEnabled(),fog=false,
        orderId=Wargroove.getOrderId(),killRewardMultiplier=Wargroove.getKillRewardMultiplier()}
    for player=0,Wargroove.getNumPlayers(true)-1 do
        state.players[#state.players+1]={id=player,team=Wargroove.getPlayerTeam(player),money=Wargroove.getMoney(player),
            childOf=Wargroove.getPlayerChildOf(player),human=Wargroove.isHuman(player),victorious=Wargroove.isPlayerVictorious(player)}
        state.visibility[tostring(player)]={}
        state.playerVisibility[tostring(player)]={}
        state.unitVisibility[tostring(player)]={}
    end
    local locationIds={}
    for y=0,size.y-1 do
        for x=0,size.x-1 do
            local pos={x=x,y=y}; local key=x+y*size.x+1
            state.terrain[key]=Wargroove.getTerrainNameAt(pos)
            state.terrainDefence[key]=Wargroove.getTerrainDefenceAt(pos)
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
    for _,id in ipairs(Wargroove.getAllUnitIds()) do
        local unit=Wargroove.getUnitById(id)
        if unit then
            units[#units+1]=unit
            state.units[#state.units+1]=clean(unit)
            state.classes[unit.unitClassId]=clean(Wargroove.getUnitClass(unit.unitClassId))
            state.unitClasses[tostring(id)]=clean(unit.unitClass)
            for _,p in ipairs(state.players) do
                state.unitVisibility[tostring(p.id)][tostring(id)]=Wargroove.canPlayerSeeUnit(p.id,id)
            end
            if classModifiers[tostring(id)] then state.classModifiers[tostring(id)]=clean(classModifiers[tostring(id)]) end
        end
    end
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
    state.matchState=clean(Events.getMatchState())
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
        local catalog={build=Catalog.build,classes={},grooves={},terrains={},recruitable={},standAt={},random={}}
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
    -- Record which wrapped operations advance the native order counter.
    -- Most mutations leave it untouched, so emit only observed changes.
    for _,name in ipairs({'unitAction','changeMoney','setMoney','unlockAchievement','startCombat',
        'doLuaDeathCheck','spawnUnit','updateUnit','waitTime','waitFrame'}) do
        local original=Wargroove[name]
        Wargroove[name]=function(...)
            if sequence==0 then return original(...) end
            local before=Wargroove.getOrderId()
            local result=table.pack(original(...))
            local after=Wargroove.getOrderId()
            if before~=after then print('SCHNITTY_ORDER_ID '..name..' '..before..' '..after) end
            return table.unpack(result,1,result.n)
        end
    end
    local originalClear=Wargroove.clearCaches
    local originalPush=Wargroove.pushUnitClassModifier
    Wargroove.pushUnitClassModifier=function(id,modifier)
        local result=originalPush(id,modifier)
        local key=tostring(id)
        classModifiers[key]=classModifiers[key] or {}
        classModifiers[key][#classModifiers[key]+1]=modifier
        return result
    end
    local originalPop=Wargroove.popUnitClassModifier
    Wargroove.popUnitClassModifier=function(id,modifier)
        local result=originalPop(id,modifier)
        local key=tostring(id)
        local list=classModifiers[key] or {}
        for i=#list,1,-1 do if list[i]==modifier then table.remove(list,i); break end end
        if #list==0 then classModifiers[key]=nil end
        return result
    end
    Wargroove.clearCaches=function(...)
        local result=originalClear(...)
        if pending then
            local action=pending; pending=nil
            emit('before',action)
            lastReported=nil
        elseif lastReported then
            emit('settled',lastReported)
            lastReported=nil
        end
        return result
    end
    local originalExecute=Verb.doExecuteEntry
    Verb.doExecuteEntry=function(self,id,verb,isGroove,target,param,path,usesTurn,telegraph)
        pending={unitId=id,verb=verb,targetPos=target,param=param,path=path,pos=path and path[#path],usesTurn=usesTurn,isGroove=isGroove}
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
        if state=='startOfMatch' then lastReported=nil; catalogEmitted=false end
        if state=='startOfTurn' and not catalogEmitted then
            emitCatalog()
            catalogEmitted=true
        end
        if state=='startOfMatch' or state=='startOfTurn' or state=='endOfTurn' or state=='endOfUnitTurn' or state=='endOfMatch' then emit(state) end
        if state=='endOfUnitTurn' or state=='endOfTurn' then lastReported=nil end
        return originalEvents(state)
    end
    print('SCHNITTY_TRACE_ENABLED')
end

return Capture
