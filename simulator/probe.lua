-- Controlled gameplay probes for the isolated reference installation.
-- Included only with SCHNITTY_PROBE=1 and SCHNITTY_TRACE=1.
local Wargroove=require 'wargroove/wargroove'
local Events=require 'wargroove/events'
local Json=require 'schnitty_ai/sim_json'
local suite=require 'schnitty_ai/sim_probe_suite'
local Probe={}
local caseIndex=0
local lastTurn=nil

local function empty(class,pos)
    return Wargroove.getUnitIdAt(pos)==-1 and Wargroove.canStandAt(class,pos)
end

local function findPair(first,second,distance)
    local size=Wargroove.getMapSize()
    for y=1,size.y-2 do
        for x=1,size.x-distance-2 do
            local a,b={x=x,y=y},{x=x+distance,y=y}
            if Wargroove.getTerrainNameAt(a)=='plains' and Wargroove.getTerrainNameAt(b)=='plains'
                and empty(first,a) and empty(second,b) then return a,b end
        end
    end
    error('No empty plains pair for '..first..' and '..second)
end

local function spawn(player,class,pos,health,charge)
    local id=Wargroove.spawnUnit(player,pos,class,false)
    Wargroove.waitFrame()
    Wargroove.clearCaches()
    local unit=assert(Wargroove.getUnitById(id))
    if health then unit.health=health end
    if charge then unit.grooveCharge=charge end
    Wargroove.updateUnit(unit)
    Wargroove.clearCaches()
    return id
end

local function action(label,id,verb,pos,target,param)
    print('SCHNITTY_PROBE_START '..label)
    Wargroove.unitAction({id},{pos},target and {target} or {},verb,true,false,false,param or '')
    Wargroove.waitFrame()
    Wargroove.doLuaDeathCheck(id)
    Wargroove.refreshObstacles()
    Wargroove.waitFrame()
    Wargroove.clearCaches()
    local unit=Wargroove.getUnitById(id)
    print('SCHNITTY_PROBE_RESULT '..Json.encode({name=label,spent=unit==nil or unit.hadTurn}))
end

local function sampleRandom()
    -- Exercise known seeds in a controlled test, independent of the saved
    -- match's original random seed. Each query is deterministic in the engine.
    local inputs={'','a','b','ab','ba','abc','hello','0','1','123456789','schnitty_ai','test:0:1:'}
    for _,seed in ipairs({0,1,12345,-1}) do
        Wargroove.setMatchSeed(seed)
        local samples={}
        for _,input in ipairs(inputs) do samples[#samples+1]={input=input,value=Wargroove.pseudoRandomFromString(input)} end
        print('SCHNITTY_RNG_SAMPLE '..Json.encode({seed=seed,samples=samples}))
    end
    Wargroove.setMatchSeed(12345)
    print('SCHNITTY_PROBE_SEED 12345')
end

local function mercia(player,tier)
    local a,b=findPair('commander_mercia','soldier',1)
    local charge=Wargroove.getGroove('heal_aura').grooveCost[tier]
    local id=spawn(player,'commander_mercia',a,25,charge)
    spawn(player,'soldier',b,25)
    action('Mercia groove tier '..tier,id,'groove_heal_aura',a,a)
end

local function valder(player,tier)
    local a,b=findPair('commander_valder','soldier',1)
    local charge=Wargroove.getGroove('raise_dead').grooveCost[tier]
    local id=spawn(player,'commander_valder',a,100,charge)
    local param=b.x..','..b.y
    if tier==2 then
        for _,delta in ipairs({{x=-1,y=0},{x=0,y=-1},{x=0,y=1}}) do
            local c={x=a.x+delta.x,y=a.y+delta.y}
            if empty('soldier',c) then param=param..';'..c.x..','..c.y; break end
        end
    end
    action('Valder groove tier '..tier,id,'groove_raise_dead',a,b,param)
end

local function ambush(player)
    local size=Wargroove.getMapSize()
    for y=2,size.y-3 do
        for x=2,size.x-3 do
            local target={x=x,y=y}
            local origin={x=x-2,y=y}
            local middle={x=x-1,y=y}
            if Wargroove.getTerrainNameAt(target)=='forest' and not Wargroove.canAIPlayerSeeTile(player,target)
                and Wargroove.getTerrainNameAt(origin)=='plains' and Wargroove.getTerrainNameAt(middle)=='plains'
                and empty('soldier',origin) and empty('soldier',middle) and empty('soldier',target) then
                local id=spawn(player,'soldier',origin,100)
                local blocker=spawn(1-player,'soldier',target,100)
                Wargroove.waitTime(0.1)
                print('SCHNITTY_PROBE_AMBUSH '..Json.encode({actor=id,blocker=blocker,origin=origin,target=target,
                    concealed=not Wargroove.canAIPlayerSeeTile(player,target)}))
                Wargroove.trackCameraTo(origin)
                action('fog ambush',id,'wait',target,nil)
                return
            end
        end
    end
    error('No empty concealed forest ambush pair')
end

local function fogRefresh(player)
    local size=Wargroove.getMapSize()
    local pos
    for y=2,size.y-3 do
        for x=2,size.x-3 do
            local candidate={x=x,y=y}
            if Wargroove.getTerrainNameAt(candidate)=='plains' and empty('soldier',candidate)
                and not Wargroove.canAIPlayerSeeTile(player,candidate) then
                pos=candidate
                break
            end
        end
        if pos then break end
    end
    assert(pos,'Fog probe needs an unseen plains tile')
    local function observe(phase,id,destination)
        local ai,human={},{}
        for y=0,size.y-1 do
            for x=0,size.x-1 do
                local tile={x=x,y=y}
                ai[#ai+1]=Wargroove.canAIPlayerSeeTile(player,tile)
                human[#human+1]=Wargroove.canPlayerSeeTile(player,tile)
            end
        end
        print('SCHNITTY_NATIVE_QUERY '..Json.encode({case='fogRefresh',phase=phase,player=player,pos=pos,unitId=id,
            destination=destination,ai=ai,human=human}))
    end
    observe('beforeSpawn')
    local id=Wargroove.spawnUnit(player,pos,'soldier',false)
    observe('afterSpawn',id)
    Wargroove.waitFrame()
    Wargroove.clearCaches()
    observe('afterFrame',id)
    Wargroove.refreshObstacles()
    observe('afterObstacles',id)
    Wargroove.updateFogOfWar()
    observe('afterRefresh',id)
    Wargroove.waitFrame()
    observe('afterRefreshFrame',id)
    local destination
    for y=size.y-3,2,-1 do
        for x=size.x-3,2,-1 do
            local candidate={x=x,y=y}
            if Wargroove.getTerrainNameAt(candidate)=='plains' and empty('soldier',candidate)
                and not Wargroove.canAIPlayerSeeTile(player,candidate) then
                destination=candidate
                break
            end
        end
        if destination then break end
    end
    assert(destination,'Fog probe needs a second unseen plains tile')
    local unit=Wargroove.getUnitById(id)
    destination.facing=unit.pos.facing
    unit.pos=destination
    Wargroove.updateUnit(unit)
    observe('afterMove',id,destination)
    Wargroove.waitFrame()
    observe('afterMoveFrame',id)
    Wargroove.updateFogOfWar()
    Wargroove.waitFrame()
    observe('afterMoveRefresh',id)
    Wargroove.removeUnit(id)
    observe('afterRemove',id)
    Wargroove.waitFrame()
    observe('afterRemoveFrame',id)
    Wargroove.updateFogOfWar()
    Wargroove.waitFrame()
    observe('afterRemoveRefresh',id)
end

local function findLayout(layout)
    local size=Wargroove.getMapSize()
    for y=1,size.y-2 do
        for x=1,size.x-2 do
            local positions={}
            for _,tile in ipairs(layout) do
                local pos={x=x+tile.x,y=y+tile.y}
                if pos.x<0 or pos.y<0 or pos.x>=size.x or pos.y>=size.y or
                    not empty(tile.class,pos) then break end
                positions[#positions+1]=pos
            end
            if #positions==#layout then return positions end
        end
    end
    error('No valid probe layout')
end

local function tenri(player,tier,collision)
    local layout={{x=0,y=0,class='commander_tenri'},{x=1,y=0,class='soldier'},
        {x=3,y=0,class='soldier'}}
    if tier==2 then
        layout[#layout+1]={x=4,y=0,class='soldier'}
        layout[#layout+1]={x=5,y=0,class='soldier'}
        layout[#layout+1]={x=3,y=1,class='soldier'}
        layout[#layout+1]={x=3,y=2,class='soldier'}
    end
    local positions=findLayout(layout)
    local id=spawn(player,'commander_tenri',positions[1],100,Wargroove.getGroove('tornado').grooveCost[tier])
    local moved=spawn(1-player,'soldier',positions[2],100)
    if tier==2 then
        spawn(1-player,'soldier',positions[4],100)
        spawn(player,'soldier',positions[6],100)
        if collision then spawn(1-player,'soldier',positions[5],100) end
    end
    local dest=positions[3]
    action('Tenri tornado tier '..tier..(collision and ' collision' or ''),id,'groove_tornado',positions[1],
        positions[2],moved..';'..dest.x..','..dest.y)
end

local basicCases={
    function(player) mercia(player,2) end,
    function(player) valder(player,1) end,
    function(player) valder(player,2) end,
    function(player)
        local a,b=findPair('soldier','city',1)
        local id=spawn(player,'soldier',a,45)
        spawn(player,'city',b,100)
        action('reinforcement',id,'reinforce',a,nil)
    end,
    function(player)
        local a,b=findPair('soldier','soldier',1)
        local id=spawn(player,'soldier',a,100)
        spawn(1-player,'soldier',b,30)
        action('lethal infantry combat',id,'attack',a,b)
    end,
    function(player)
        local a,b=findPair('archer','harpy',2)
        local id=spawn(player,'archer',a,100)
        spawn(1-player,'harpy',b,100)
        action('ranged combat against air',id,'attack',a,b)
    end,
    function(player) mercia(player,1) end
}

local displacementCases={
    function(player) tenri(player,1,false) end,
    function(player) tenri(player,2,false) end,
    function(player) tenri(player,2,true) end
}
local function prepareCommander(player)
    for _,unit in ipairs(Wargroove.getAllUnitsForPlayer(player,false)) do
        if unit.unitClass.isCommander then
            unit.grooveCharge=Wargroove.getGroove(unit.grooveId).grooveCost[2]
            Wargroove.updateUnit(unit)
            Wargroove.clearCaches()
            print('SCHNITTY_PROBE_MANUAL '..Json.encode({unitId=unit.id,pos=unit.pos,grooveId=unit.grooveId}))
            return
        end
    end
    error('No commander for manual probe')
end

local modifierUnits={}
local function sampleModifiers(label)
    Wargroove.clearCaches()
    local samples={}
    for _,id in ipairs(modifierUnits) do
        local unit=Wargroove.getUnitById(id)
        if unit then
            local ok,query0=pcall(Wargroove.getUnitModifier,id,'MoveRange',0)
            local ok4,query4=pcall(Wargroove.getUnitModifier,id,'MoveRange',4)
            samples[#samples+1]={id=id,player=unit.playerId,moveRange=unit.unitClass.moveRange,
                queryAvailable=ok and ok4,query0=ok and query0 or nil,query4=ok4 and query4 or nil,
                queryError=not ok and tostring(query0) or nil}
        end
    end
    print('SCHNITTY_NATIVE_QUERY '..Json.encode({case='unitModifiers',label=label,player=Wargroove.getCurrentPlayerId(),
        turn=Wargroove.getTurnNumber(),samples=samples,weather=Wargroove.getCurrentWeather()}))
end

local function querySetup(player)
    local a,b=findPair('soldier','soldier',1)
    modifierUnits[1]=spawn(player,'soldier',a,100)
    modifierUnits[2]=spawn(1-player,'soldier',b,100)
    sampleModifiers('baseline')
    local function setModifier(id,value,duration)
        local ok,err=pcall(Wargroove.setUnitModifier,id,'MoveRange',value,duration)
        print('SCHNITTY_NATIVE_QUERY '..Json.encode({case='setModifier',id=id,value=value,duration=duration,
            success=ok,error=not ok and tostring(err) or nil}))
    end
    setModifier(modifierUnits[1],2,1)
    setModifier(modifierUnits[2],-4,2)
    Wargroove.waitFrame()
    sampleModifiers('applied')
    setModifier(modifierUnits[1],1,2)
    Wargroove.waitFrame()
    sampleModifiers('second modifier')
    for _,entry in ipairs({{'rain',0},{'windy',1}}) do
        local ok,err=pcall(Wargroove.setWeather,entry[1],entry[2])
        print('SCHNITTY_NATIVE_QUERY '..Json.encode({case='setWeather',weather=entry[1],daysAhead=entry[2],
            success=ok,error=not ok and tostring(err) or nil}))
    end
    Wargroove.waitFrame()
    sampleModifiers('weather scheduled')

    for _,itemId in ipairs({'small_healing_potion','hiking_boots','money_bag','axe','potion01'}) do
        local ok,item=pcall(Wargroove.getItem,itemId)
        print('SCHNITTY_NATIVE_QUERY '..Json.encode({case='itemDefinition',id=itemId,success=ok,
            item=ok and item or nil,error=not ok and tostring(item) or nil}))
    end
    local origin,target=findPair('soldier','soldier',1)
    local holder=spawn(player,'soldier',origin,50)
    for _,itemId in ipairs({'money_bag','axe','hiking_boots'}) do
        local ok,err=pcall(function()
            Wargroove.spawnItemAt(itemId,target)
            Wargroove.waitFrame()
            Wargroove.clearCaches()
            local mapItemId=Wargroove.getMapItemIdAt(target.x,target.y)
            local item=Wargroove.getMapItemById(mapItemId)
            print('SCHNITTY_NATIVE_QUERY '..Json.encode({case='mapItem',id=itemId,mapItemId=mapItemId,item=item}))
            if item then
                local unit=Wargroove.getUnitById(holder)
                Wargroove.pickupItem(unit,mapItemId)
                Wargroove.waitFrame()
                Wargroove.clearCaches()
                unit=Wargroove.getUnitById(holder)
                print('SCHNITTY_NATIVE_QUERY '..Json.encode({case='pickupItem',id=itemId,held=unit.itemId,items=unit.items,
                    mapItemId=Wargroove.getMapItemIdAt(target.x,target.y)}))
                if unit.itemId~='' then
                    Wargroove.dropItem(unit,target)
                    Wargroove.waitFrame()
                    Wargroove.clearCaches()
                    unit=Wargroove.getUnitById(holder)
                    print('SCHNITTY_NATIVE_QUERY '..Json.encode({case='dropItem',id=itemId,held=unit.itemId,items=unit.items,
                        item=Wargroove.getMapItemAt(target)}))
                    Wargroove.consumeItemAt(target)
                    Wargroove.clearCaches()
                end
            end
        end)
        if not ok then print('SCHNITTY_NATIVE_QUERY '..Json.encode({case='itemError',id=itemId,error=tostring(err)})) end
    end
end
local function queryTurn() sampleModifiers('next turn') end
local itemHolder
local function itemSample(label,holder,soldier,archer)
    Wargroove.clearCaches()
    local unit=assert(Wargroove.getUnitById(holder))
    local enemy=assert(Wargroove.getUnitById(soldier))
    local ranged=assert(Wargroove.getUnitById(archer))
    print('SCHNITTY_NATIVE_QUERY '..Json.encode({case='equippedItem',label=label,unitId=holder,meleeId=soldier,rangedId=archer,
        held=unit.itemId,items=unit.items,
        health=unit.health,moveRange=unit.unitClass.moveRange,passiveMultiplier=unit.unitClass.passiveMultiplier,
        canCounterAttack=unit.unitClass.weapons[1].canCounterAttack,
        damage=Wargroove.getWeaponDamage(unit.unitClass.weapons[1],unit,enemy),
        meleeDamage=Wargroove.getWeaponDamage(enemy.unitClass.weapons[1],enemy,unit),
        rangedDamage=Wargroove.getWeaponDamage(ranged.unitClass.weapons[1],ranged,unit),
        nearRangedDamage=Wargroove.getWeaponDamage(ranged.unitClass.weapons[1],ranged,
            {id=unit.id,pos={x=ranged.pos.x-1,y=ranged.pos.y}}),
        farMeleeDamage=Wargroove.getWeaponDamage(enemy.unitClass.weapons[1],enemy,
            {id=unit.id,pos={x=enemy.pos.x+3,y=enemy.pos.y}})}))
end
local function itemPickup(player)
    local positions=findLayout({{x=0,y=0,class='soldier'},{x=1,y=0,class='soldier'},
        {x=2,y=0,class='archer'},{x=0,y=1,class='soldier'}})
    itemHolder=spawn(player,'soldier',positions[1],50)
    local soldier=spawn(1-player,'soldier',positions[2],100)
    local archer=spawn(1-player,'archer',positions[3],100)
    itemSample('baseline',itemHolder,soldier,archer)
    for _,item in ipairs({'scouts_ring','whetstone','heros_sword','long_bow','shield'}) do
        Wargroove.clearCaches()
        Wargroove.equipItem(Wargroove.getUnitById(itemHolder),item)
        Wargroove.waitFrame()
        itemSample(item,itemHolder,soldier,archer)
    end
    Wargroove.unequipItem(Wargroove.getUnitById(itemHolder))
    Wargroove.waitFrame()
    itemSample('unequipped',itemHolder,soldier,archer)
    Wargroove.spawnItemAt('scouts_ring',positions[4])
    Wargroove.waitFrame()
    Wargroove.clearCaches()
    action('map item pickup',itemHolder,'pickup',positions[1],positions[4])
end
local function itemConsume(player)
    local a,b=findPair('soldier','soldier',1)
    local id=spawn(player,'soldier',a,25)
    Wargroove.spawnItemAt('small_healing_potion',b)
    Wargroove.waitFrame()
    Wargroove.clearCaches()
    action('consumable pickup',id,'pickup',a,b)
end
local function itemDrop()
    local unit=assert(Wargroove.getUnitById(itemHolder))
    print('SCHNITTY_PROBE_MANUAL_DROP '..Json.encode({unitId=unit.id,pos=unit.pos,itemId=unit.itemId}))
end

local function incomeModifiers(player)
    local ids={}
    for _,unit in ipairs(Wargroove.getAllUnitsForPlayer(player,false)) do
        local producesIncome=unit.unitClassId=='hq' or unit.unitClassId=='city' or unit.unitClassId=='water_city'
        local noIncome=unit.unitClass.isCommander or unit.unitClassId=='barracks'
        if (player==0 and noIncome) or (player~=0 and producesIncome) then
            Wargroove.pushUnitClassModifier(unit.id,'thiefs_hand')
            ids[#ids+1]=unit.id
            if #ids==2 then break end
        end
    end
    assert(#ids==2,'Income probe needs two units of the selected kind')
    print('SCHNITTY_PROBE_INCOME '..Json.encode({player=player,units=ids}))
end

local function terminalCombat(player,unitClass,opponent)
    opponent=opponent or 1-player
    local victim
    for _,unit in ipairs(Wargroove.getAllUnitsForPlayer(opponent,false)) do
        if (unitClass=='commander' and unit.unitClass.isCommander) or unit.unitClassId==unitClass then
            victim=unit
            break
        end
    end
    assert(victim,'No victory probe target')
    local origin
    for _,delta in ipairs({{x=-1,y=0},{x=0,y=-1},{x=1,y=0},{x=0,y=1}}) do
        local pos={x=victim.pos.x+delta.x,y=victim.pos.y+delta.y}
        if empty('soldier',pos) then origin=pos; break end
    end
    assert(origin,'No adjacent attacker position')
    local attacker=spawn(player,'soldier',origin,100)
    local a,b=findPair('soldier','drone',1)
    spawn(opponent,'soldier',a,80)
    spawn(opponent,'drone',b,100)
    Wargroove.clearCaches()
    victim=assert(Wargroove.getUnitById(victim.id))
    victim.health=1
    Wargroove.updateUnit(victim)
    Wargroove.clearCaches()
    if suite=='victory_script' or suite=='victory_team' then
        action('terminal '..unitClass..' attack',attacker,'attack',origin,victim.pos)
    else
        print('SCHNITTY_PROBE_MANUAL_TERMINAL '..Json.encode({actor=attacker,origin=origin,target=victim.id,pos=victim.pos}))
    end
end
local function teamCombat(player)
    for opponent=0,Wargroove.getNumPlayers(true)-1 do
        if Wargroove.areEnemies(player,opponent) then
            for _,unit in ipairs(Wargroove.getAllUnitsForPlayer(opponent,false)) do
                if unit.health>0 and unit.unitClass.isCommander then
                    terminalCombat(player,'commander',opponent)
                    return
                end
            end
        end
    end
    error('No opposing commander for team probe')
end
local function weatherSequence()
    for _,change in ipairs({{'windy',1},{'rain',2},{'snow',1},{'ash',0}}) do
        local before=Wargroove.getCurrentWeather()
        Wargroove.setWeather(change[1],change[2])
        local immediate=Wargroove.getCurrentWeather()
        Wargroove.waitFrame()
        print('SCHNITTY_NATIVE_QUERY '..Json.encode({case='setWeather',success=true,weather=change[1],daysAhead=change[2],
            before=before,immediate=immediate,afterFrame=Wargroove.getCurrentWeather()}))
    end
end

local function traceOrderClock()
    local scheduler=require 'wargroove/resumable'
    local frame,lastOrder=0,nil
    local reported=false
    local function mark(stage)
        local orderId=Wargroove.getOrderId()
        print('SCHNITTY_ORDER_PHASE '..Json.encode({stage=stage,orderId=orderId,frame=frame,
            round=Wargroove.getTurnNumber(),seat=Wargroove.getCurrentPlayerId(),script=Wargroove.isExecutingScript()}))
        lastOrder=orderId
    end
    local resume=scheduler.resumeExecution
    scheduler.resumeExecution=function(time)
        frame=frame+1
        if lastOrder~=Wargroove.getOrderId() then mark('resume') end
        local suspended=resume(time)
        if not suspended then mark('completed') end
        if not suspended and reported then
            reported=false
            print('SCHNITTY_OBSERVATION_PHASE coroutineComplete')
            Wargroove.clearCaches()
        end
        return suspended
    end
    for _,name in ipairs({'unitAction','reportVerbUsed','doLuaDeathCheck'}) do
        local original=Wargroove[name]
        Wargroove[name]=function(...)
            mark(name..'.enter')
            local result=table.pack(original(...))
            mark(name..'.exit')
            if name=='reportVerbUsed' then reported=true end
            return table.unpack(result,1,result.n)
        end
    end
    local onEvent=Events.doCheckEvents
    Events.doCheckEvents=function(event)
        mark(event..'.begin')
        local result=onEvent(event)
        mark(event..'.complete')
        return result
    end
end

local function clockWithoutScene(player)
    -- Isolate the first suspension by yielding a frame at the cutscene call.
    local original=Wargroove.playGrooveCutscene
    Wargroove.playGrooveCutscene=function(...)
        Wargroove.playGrooveCutscene=original
        print('SCHNITTY_CLOCK_CONTROL frameOnly')
        Wargroove.waitFrame()
    end
    mercia(player,1)
end

local function clockWait(player)
    local source=findPair('soldier','soldier',1)
    local id=spawn(player,'soldier',source,100)
    action('stationary wait',id,'wait',source,nil)
end

local cases=({displacement=displacementCases,manual={prepareCommander,prepareCommander},
    queries={querySetup,queryTurn,queryTurn,queryTurn,queryTurn,queryTurn},
    fog_refresh={fogRefresh},
    income={incomeModifiers,incomeModifiers},
    weather={weatherSequence},
    order_clock={function(player) mercia(player,1) end,function(player) mercia(player,2) end,clockWithoutScene,clockWait},
    items={itemPickup,itemConsume,itemDrop},victory={function(player) terminalCombat(player,'commander') end},
    victory_hq={function(player) terminalCombat(player,'hq') end},
    victory_team={teamCombat,teamCombat},
    victory_script={function(player) terminalCombat(player,'commander') end}})[suite] or basicCases

function Probe.init()
    if suite=='order_clock' then traceOrderClock() end
    local original=Events.doCheckEvents
    local probeTeam
    Events.doCheckEvents=function(state)
        original(state)
        if state~='startOfTurn' then return end
        local player=Wargroove.getCurrentPlayerId()
        local turn=Wargroove.getTurnNumber()..':'..player
        if turn==lastTurn then return end
        lastTurn=turn
        if suite=='victory_team' then
            local team=Wargroove.getPlayerTeam(player)
            probeTeam=probeTeam or team
            if team~=probeTeam then return end
        end
        caseIndex=caseIndex+1
        if caseIndex>#cases then
            if caseIndex==#cases+1 then print('SCHNITTY_PROBE_FINISHED') end
            return
        end
        if caseIndex==1 then sampleRandom() end
        Wargroove.setMoney(player,5000)
        -- Some native verbs return control to the match after their own
        -- coroutine completes. Advance the probe index before dispatch so
        -- the next player's turn can exercise the next independent case.
        local selected=cases[caseIndex]
        if suite=='1' and caseIndex==1 and not Wargroove.canAIPlayerSeeTile(player,{x=0,y=0}) then selected=ambush end
        local ok,err=pcall(selected,player)
        if not ok then print('SCHNITTY_PROBE_ERROR '..tostring(err)) end
    end
end

return Probe
