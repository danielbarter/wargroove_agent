-- Controlled gameplay probes for the isolated reference installation.
-- Included only with SCHNITTY_PROBE=1 and SCHNITTY_TRACE=1.
local Wargroove=require 'wargroove/wargroove'
local Events=require 'wargroove/events'
local Json=require 'schnitty_ai/sim_json'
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

local cases={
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

function Probe.init()
    local original=Events.doCheckEvents
    Events.doCheckEvents=function(state)
        original(state)
        if state~='startOfTurn' then return end
        local player=Wargroove.getCurrentPlayerId()
        local turn=Wargroove.getTurnNumber()..':'..player
        if turn==lastTurn then return end
        lastTurn=turn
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
        local ok,err=pcall(cases[caseIndex],player)
        if not ok then print('SCHNITTY_PROBE_ERROR '..tostring(err)) end
    end
end

return Probe
