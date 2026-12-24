local Rules=require 'simulator.rules'
local Game=require 'simulator.game'
local Util=require 'simulator.util'
local Json=require 'simulator.json'
local Random=require 'simulator.random'

local Test={}

local function fixture(fog)
    local terrain={}
    for i=1,9*5 do terrain[i]='plains' end
    return {width=9,height=5,terrain=terrain,turn=1,currentPlayer=0,seed=1,fog=fog,
        players={{id=0,team=0,money=500},{id=1,team=1,money=100}},
        units={
            {id=1,unitClassId='commander_mercia',playerId=0,pos={x=1,y=1},health=35},
            {id=2,unitClassId='city',playerId=-1,pos={x=2,y=1}},
            {id=3,unitClassId='soldier',playerId=0,pos={x=1,y=3}},
            {id=4,unitClassId='city',playerId=-1,pos={x=2,y=3}},
            {id=5,unitClassId='commander_valder',playerId=1,pos={x=7,y=1},health=40},
            {id=6,unitClassId='hq',playerId=1,pos={x=8,y=4}},
            {id=7,unitClassId='barracks',playerId=0,pos={x=0,y=4}},
            {id=8,unitClassId='wagon',playerId=0,pos={x=0,y=2}}
        }}
end

local function order(game,id,verb,pos,target,param)
    local ok,why=game:apply({unitId=id,verb=verb,pos=pos,targetPos=target,param=param or ''})
    assert(ok,why)
end

function Test.run(data)
    local rules=Rules.load(data)
    local checks=0
    local function equal(actual,expected,label)
        assert(actual==expected,label..': expected '..tostring(expected)..', got '..tostring(actual))
        checks=checks+1
    end
    local terminalState=fixture(false)
    terminalState.units[3].pos={x=6,y=1}
    terminalState.units[5].health=1
    terminalState.triggers={
        {id='test_defeat',enabled=true,players={0,1},recurring='oncePerPlayer',conditions={
            {id='unit_lost',enabled=true,parameters={'commander_valder','current','-1'}}},
            actions={{id='eliminate',enabled=true,parameters={'current'}}}},
        {id='test_victory',enabled=true,players={1,0},recurring='oncePerPlayer',conditions={
            {id='number_of_opponents',enabled=true,parameters={'current','0','0'}}},
            actions={{id='victory',enabled=true,parameters={'current'}}}},
    }
    local results={}
    local terminal=Game.new(rules,terminalState,{observeResult=function(operation,player,snapshot)
        results[#results+1]={operation=operation,player=player,done=snapshot.done}
    end})
    local terminalSettled
    assert(terminal:apply({unitId=3,verb='attack',pos={x=6,y=1},targetPos={x=7,y=1}},function(snapshot) terminalSettled=snapshot end))
    equal(terminalSettled.done,false,'Settled verb precedes victory events')
    equal(terminal.winner,0,'Commander loss trigger awards victory')
    equal(results[1].operation,'eliminate','Death triggers elimination first')
    equal(results[2].operation,'giveVictory','Victory follows elimination')
    equal(results[2].done,true,'Victory callback observes terminal state')
    equal(#terminal:legalActions(),0,'Terminal position offers no orders')
    local scripted=Game.new(rules,terminalState)
    assert(scripted:requestAction({3},{{x=6,y=1}},{{x=7,y=1}},'attack',true,false,false,''))
    equal(scripted.done,false,'Script-dispatched attack defers trigger evaluation')
    local pending=scripted:snapshot()
    equal(#pending.pendingEvents.deaths,1,'Pending death survives settled script action')
    equal(pending.metaUnitClasses.last_death.id,'commander_valder','Death metadata identifies lost unit class')
    local deferred=Game.new(rules,Json.decode(Json.encode(pending)))
    deferred:finishTurn()
    equal(deferred.winner,0,'Restored pending death triggers victory at end of turn')
    equal(deferred.turn,1,'Terminal end-of-turn event prevents round transition')
    equal(deferred.orderId,pending.orderId+1,'End-turn command increments order counter')
    local multiplayer=Util.copy(terminalState)
    multiplayer.players[3]={id=2,team=2,money=100}
    multiplayer.players[4]={id=3,team=3,money=100}
    multiplayer.units[2].playerId=1
    multiplayer.units[2].health=57
    multiplayer.units[9]={id=9,unitClassId='soldier',playerId=1,pos={x=5,y=0}}
    multiplayer.units[10]={id=10,unitClassId='drone',playerId=1,pos={x=2,y=0}}
    multiplayer.units[11]={id=11,unitClassId='soldier',playerId=0,pos={x=3,y=0}}
    multiplayer.units[12]={id=12,unitClassId='commander_mercia',playerId=2,pos={x=4,y=4}}
    multiplayer.units[13]={id=13,unitClassId='commander_valder',playerId=3,pos={x=8,y=0}}
    local four=Game.new(rules,multiplayer)
    assert(four:requestAction({3},{{x=6,y=1}},{{x=7,y=1}},'attack',true,false,false,''))
    local nextTurn
    four:finishTurn(false,function(snapshot) nextTurn=snapshot end)
    equal(nextTurn.currentPlayer,2,'Defeated player is skipped in four-player match')
    equal(nextTurn.players[2].eliminated,true,'Elimination precedes cleanup at next turn')
    equal(nextTurn.pendingEliminations[1],1,'Saved start-of-turn state preserves pending elimination')
    equal(four.done,false,'Other opponents keep match active')
    equal(four.units[6],nil,'Defeated HQ is removed')
    equal(four.units[9],nil,'Defeated soldier is removed')
    equal(four.units[10],nil,'Defeated drone is removed')
    equal(four.units[11].health,100,'Defeated drone does not damage its neighbors')
    equal(four.units[2].playerId,-1,'Defeated city becomes neutral')
    equal(four.units[2].health,100,'Neutralized city recovers full health')
    equal(four.units[2].killedByLosing,true,'Neutralized city retains defeat marker')
    equal(four.Wargroove.getMetaUnitClass('last_death').id,'hq','Deferred removal reports HQ after later unit IDs')
    local resumed=Game.new(rules,Json.decode(Json.encode(nextTurn)))
    resumed:checkEvents('startOfTurn')
    resumed:cleanupEliminations()
    equal(Json.encode(resumed:snapshot()),Json.encode(four:snapshot()),'Pending elimination survives snapshot round trip')
    local teamState=Util.copy(multiplayer)
    teamState.players[3].team=1
    teamState.players[4].team=0
    teamState.triggers[1].players={1,1,1,1}
    teamState.triggers[1].conditions[1].parameters[1]='*commander'
    teamState.triggers[2].players={1,1,1,1}
    local teamResults={}
    local team=Game.new(rules,teamState,{observeResult=function(operation,player,snapshot)
        teamResults[#teamResults+1]={operation=operation,player=player,opponents=snapshot.players[1].opponents}
    end})
    assert(team:requestAction({3},{{x=6,y=1}},{{x=7,y=1}},'attack',true,false,false,''))
    team:finishTurn()
    equal(teamResults[1].opponents,1,'One opposing seat remains after first elimination')
    equal(teamResults[2].player,2,'Losing an allied commander eliminates the other seat')
    equal(teamResults[2].opponents,0,'Both opposing seats have been eliminated')
    equal(teamResults[3].operation,'giveVictory','Victory follows both eliminations')
    equal(teamResults[4].player,3,'Second allied seat receives its own victory')
    equal(team.players[0].victorious,true,'First allied seat is victorious')
    equal(team.players[3].victorious,true,'Second allied seat is victorious')
    equal(team.units[12].health,100,'Terminal elimination leaves defeated units in place')
    local customVictory=Game.new(rules,teamState)
    customVictory:giveVictory(3)
    customVictory:giveVictory(0)
    equal(customVictory:snapshot().winner,0,'Winner field uses the first victorious seat in player order')
    local emptyTurn=Game.new(rules,fixture(false))
    emptyTurn:finishTurn()
    equal(emptyTurn.orderId,0,'Empty turn advances native order counter')
    emptyTurn:finishTurn(true)
    equal(emptyTurn.orderId,0,'Replay from end-turn callback preserves submitted order counter')
    local difficulty=fixture(false)
    difficulty.damageMultiplier=0.5
    difficulty.players[1].human=true
    difficulty.players[2].human=true
    difficulty.units[3].pos={x=6,y=1}
    difficulty.units[5].unitClassId='soldier'
    difficulty.units[5].health=100
    local manualCombat=Game.new(rules,difficulty)
    local scriptCombat=Game.new(rules,difficulty)
    order(manualCombat,3,'attack',{x=6,y=1},{x=7,y=1})
    assert(scriptCombat:requestAction({3},{{x=6,y=1}},{{x=7,y=1}},'attack',true,false,false,''))
    equal(manualCombat.units[5].health>scriptCombat.units[5].health,true,'Human damage setting applies to manual combat')
    local game=Game.new(rules,fixture(false))
    order(game,1,'capture',{x=1,y=1},{x=2,y=1})
    equal(game.units[2].health,17,'Capture rounds down')
    equal(game.units[2].playerId,0,'Capture transfers ownership')
    equal(game.units[2].hadTurn,true,'Captured structure has spent its turn')
    equal(game.units[1].grooveCharge,10,'Commander capture charge')
    order(game,3,'capture',{x=1,y=3},{x=2,y=3})
    equal(game.units[1].grooveCharge,14,'Allied capture charge')
    local money=game.players[0].money
    local invalid=game:apply({unitId=7,verb='recruit',pos={x=0,y=4},targetPos={x=0,y=2},param='soldier'})
    equal(invalid,false,'Occupied recruit target rejected')
    equal(game.players[0].money,money,'Rejected order leaves money intact')
    order(game,7,'recruit',{x=0,y=4},{x=1,y=4},'soldier')
    equal(game.players[0].money,money-100,'Recruit cost')
    equal(game.units[9].hadTurn,true,'New recruit has spent its turn')
    game:finishTurn()
    equal(game.currentPlayer,1,'Turn advances to next player')
    equal(game.players[1].money,200,'Structure income')
    equal(game.units[5].health,45,'Commander regeneration')
    equal(game.units[1].hadTurn,false,'Native turn reset includes both sides')
    game:finishTurn()
    equal(game.turn,2,'Round advances after last player')
    equal(game.units[2].health,27,'Owned city regeneration')
    local economy=fixture(false)
    economy.incomePercent=60
    economy.units[2].playerId=0
    economy.units[4].playerId=0
    local economyGame=Game.new(rules,economy)
    economyGame:beginMatch(nil,{{id=1398030592,value=1}})
    equal(economyGame.players[0].money,620,'Configured income applies to the opening turn')
    local economyCopy=Game.new(rules,Json.decode(Json.encode(economyGame:snapshot())))
    equal(#economyCopy.Events.getMatchState().mapCounters,0,'Recorded roster choices stay out of the tactical trigger context')
    equal(economyCopy:snapshot().matchState.mapCounters[1].value,1,'Recorded roster choice survives snapshot restore')
    economyCopy:finishTurn()
    equal(economyCopy.players[1].money,160,'Saved income percentage applies to the next turn')
    if (rules.raw.modifiers or {}).thiefs_hand then
        economy.classModifiers={['1']={'thiefs_hand'},['2']={'thiefs_hand'},['4']={'thiefs_hand'}}
        local modified=Game.new(rules,economy)
        modified:beginMatch()
        equal(modified.players[0].money,600,'Income modifiers are applied after scaling and cannot create a negative payment')
        economy.incomePercent=330
        local raised=Game.new(rules,economy)
        raised:beginMatch()
        equal(raised.players[0].money,1140,'Flat income modifiers retain their amount at higher income settings')
    end
    equal(game.units[1].health,40,'Commander regeneration at own turn')

    local transport=Game.new(rules,fixture(false))
    order(transport,1,'load',{x=0,y=1},{x=0,y=2})
    equal(transport.units[1].inTransport,true,'Load sets cargo flag')
    equal(transport.units[1].pos.x,-100,'Cargo off-map position')
    equal(transport.units[8].loadedUnits[1],1,'Transport cargo list')
    transport:finishTurn(); transport:finishTurn()
    equal(transport.units[1].health,40,'Regeneration in transport')
    local unload
    for _,action in ipairs(transport:legalActions()) do
        if action.unitId==8 and action.verb=='unload' and Util.same(action.pos,{x=0,y=2}) and Util.same(action.targetPos,{x=1,y=2}) then
            unload=action; break
        end
    end
    assert(unload,'Expected unload order in legal actions')
    assert(transport:apply(unload))
    equal(transport.units[1].inTransport,false,'Unload clears cargo flag')
    equal(transport.units[1].startPos.x,1,'Unload resets native movement origin')
    equal(#transport.units[8].loadedUnits,0,'Unload removes cargo from transport')
    local cargoState=fixture(false)
    for _,index in ipairs({1,3}) do
        cargoState.units[index].pos={x=-100,y=-100}
        cargoState.units[index].inTransport=true
        cargoState.units[index].transportedBy=8
    end
    cargoState.units[8].loadedUnits={1,3}
    local cargo=Game.new(rules,cargoState)
    local unloadBoth
    for _,action in ipairs(cargo:legalActions()) do
        if action.unitId==8 and action.verb=='unload' and Util.same(action.pos,{x=0,y=2}) then
            local positions=cargo.Wargroove.stringToPositions(action.param)
            if Util.same(positions[1],{x=0,y=1}) and Util.same(positions[3],{x=1,y=2}) then
                unloadBoth=action
                break
            end
        end
    end
    assert(unloadBoth,'Expected combined cargo placement among legal actions')
    assert(cargo:apply(unloadBoth))
    equal(cargo.units[1].inTransport,false,'Combined unload releases first unit')
    equal(cargo.units[3].inTransport,false,'Combined unload releases second unit')
    equal(#cargo.units[8].loadedUnits,0,'Combined unload clears cargo list')
    local clone=Game.new(rules,transport:snapshot())
    equal(Json.encode(clone:snapshot()),Json.encode(transport:snapshot()),'Tactical state round trip')

    local combat=Game.new(rules,fixture(false))
    equal(combat:weaponDamage('merciaSword',combat.units[1],combat.units[6],false),
        string.unpack('f',string.pack('f',0.35)),'HQ damage multiplier')
    equal(combat:weaponDamage('citybow',combat.units[2],combat.units[4],false),
        string.unpack('f',string.pack('f',0.2)),'Garrison damage matrix')
    local healState=fixture(false)
    healState.units[1].grooveCharge=100
    healState.units[3].health=25
    local healing=Game.new(rules,healState)
    order(healing,1,'groove_heal_aura',{x=1,y=1},{x=1,y=1})
    equal(healing.units[1].health,85,'Groove self healing')
    equal(healing.units[3].health,75,'Groove allied healing')
    equal(healing.units[1].grooveCharge,0,'Groove charge consumed')
    equal(healing.units[3].attackerId,-1,'Healing preserves native attribution')
    equal(healing.orderId,0,'Manual groove commits one order after execution')
    local function scriptClock(charge,frameOnly)
        local state=Util.copy(healState)
        state.units[1].grooveCharge=charge
        local game=Game.new(rules,state)
        if frameOnly then game.Wargroove.playGrooveCutscene=game.Wargroove.waitFrame end
        local reported,settled
        assert(game:apply({unitId=1,verb='groove_heal_aura',pos={x=1,y=1},targetPos={x=1,y=1},scripted=true},
            function(snapshot) settled=snapshot.orderId end,false,function(order) reported=order end))
        game:finishTurn()
        return reported,settled,game.orderId
    end
    local charges=rules:groove('heal_aura').grooveCost
    local reported,settled,nextRound=scriptClock(charges[1],false)
    equal(reported,-1,'An immediate scripted cutscene retains the caller order through verb reporting')
    equal(settled,-1,'An immediate scripted cutscene preserves the parent counter at coroutine completion')
    equal(nextRound,0,'Turn submission advances the counter after a scripted cutscene')
    reported,settled,nextRound=scriptClock(charges[2],false)
    equal(reported,0,'A suspended charge-up commits before verb reporting')
    equal(settled,0,'A later cutscene keeps the charge-up order ID')
    equal(nextRound,1,'Charge-up and end-turn commands each advance the counter')
    equal(scriptClock(charges[1],true),0,'Replacing the initial cutscene with a frame advances the same verb on resume')
    local idle=Game.new(rules,fixture(false))
    assert(idle:apply({unitId=3,verb='wait',pos=idle.units[3].pos,scripted=true},nil,false,function(order) reported=order end))
    equal(reported,-1,'Synchronous scripted wait reports before committing')
    equal(idle.orderId,0,'Synchronous scripted wait commits once')
    local summonState=fixture(false)
    summonState.units[1].unitClassId='commander_valder'
    summonState.units[1].grooveCharge=rules:groove('raise_dead').grooveCost[2]
    local summoning=Game.new(rules,summonState)
    local summonOrder={unitId=1,verb='groove_raise_dead',pos={x=1,y=1}}
    local beforePreparation=Json.encode(summoning:snapshot())
    local cancelled=summoning:prepareAction(summonOrder,function() return nil end)
    equal(cancelled,nil,'Cancelling pre-execution yields no order')
    equal(Json.encode(summoning:snapshot()),beforePreparation,'Cancelling leaves the match state intact')
    local targets={{x=1,y=0},{x=0,y=1}}
    local selectionIndex=0
    local summon,reason=summoning:prepareAction(summonOrder,function(kind,options)
        assert(kind=='target' and #options>0)
        selectionIndex=selectionIndex+1
        return targets[selectionIndex]
    end)
    assert(summon,reason)
    equal(summon.param,'1,0;0,1','Original pre-execution serializes both summon choices')
    equal(Json.encode(summoning:snapshot()),beforePreparation,'Preparation leaves the match state intact')
    assert(summoning:apply(summon))
    equal(summoning.units[summoning:unitAt(targets[1])].unitClassId,'soldier','Prepared groove spawns first unit')
    equal(summoning.units[summoning:unitAt(targets[2])].unitClassId,'soldier','Prepared groove spawns second unit')
    local droneState=fixture(false)
    droneState.units[1].unitClassId='commander_koji'
    droneState.units[1].grooveCharge=rules:groove('drone_bombs').grooveCost[1]
    local drones=Game.new(rules,droneState)
    selectionIndex=0
    local droneOrder,droneReason=drones:prepareAction({unitId=1,verb='groove_drone_bombs',pos={x=1,y=1}},function(kind,options)
        assert(kind=='target')
        selectionIndex=selectionIndex+1
        if selectionIndex==2 then
            for _,option in ipairs(options) do assert(not Util.same(option,targets[1])) end
        end
        return targets[selectionIndex]
    end)
    assert(droneOrder,droneReason)
    equal(droneOrder.param,'1,0;0,1','Original drone pre-execution serializes both placements')
    local generatedDrone
    for _,action in ipairs(drones:legalActions()) do
        if action.verb=='groove_drone_bombs' and Util.same(action.pos,{x=1,y=1}) and action.param~='' then
            generatedDrone=action
            break
        end
    end
    assert(generatedDrone,'Expected a prepared drone groove among legal actions')
    equal(#drones:verb('groove_drone_bombs'):parseTargets(generatedDrone.param),2,'Generated drone order contains both placements')
    assert(drones:apply(droneOrder))
    equal(drones.units[drones:unitAt(targets[1])].unitClassId,'drone','Prepared drone groove spawns first unit')
    equal(drones.units[drones:unitAt(targets[2])].unitClassId,'drone','Prepared drone groove spawns second unit')
    local recruitState=fixture(false)
    recruitState.units[1].unitClassId='commander_nuru'
    recruitState.units[1].grooveCharge=rules:groove('teleport_beam').grooveCost[1]
    local recruitGroove=Game.new(rules,recruitState)
    local recruitOrder,recruitReason=recruitGroove:prepareAction({unitId=1,verb='groove_teleport_beam',pos={x=1,y=1}},function(kind)
        if kind=='recruit' then return 'soldier' end
        assert(kind=='target')
        return targets[1]
    end)
    assert(recruitOrder,recruitReason)
    equal(recruitOrder.param,'soldier','Original recruit groove serializes selected class')
    assert(recruitGroove:apply(recruitOrder))
    equal(recruitGroove.players[0].money,400,'Prepared recruit groove consumes class cost')
    equal(recruitGroove.units[recruitGroove:unitAt(targets[1])].unitClassId,'soldier','Prepared recruit groove spawns selected class')
    local tornadoState=fixture(false)
    tornadoState.units={
        {id=1,unitClassId='commander_tenri',playerId=0,pos={x=2,y=2},grooveCharge=rules:groove('tornado').grooveCost[2]},
        {id=2,unitClassId='soldier',playerId=1,pos={x=3,y=2}},
        {id=3,unitClassId='soldier',playerId=1,pos={x=6,y=2}},
        {id=4,unitClassId='soldier',playerId=0,pos={x=5,y=3}},
        {id=5,unitClassId='commander_valder',playerId=1,pos={x=8,y=4}},
        {id=6,unitClassId='city',playerId=-1,pos={x=4,y=2}}
    }
    local tornado=Game.new(rules,tornadoState)
    local tornadoOrder,tornadoReason=tornado:prepareAction({unitId=1,verb='groove_tornado',pos={x=2,y=2},
        targetPos={x=3,y=2}},function(kind)
        assert(kind=='target')
        return {x=5,y=2}
    end)
    assert(tornadoOrder,tornadoReason)
    equal(tornadoOrder.param,'2;5,2','Original tornado preparation serializes unit and destination')
    assert(tornado:apply(tornadoOrder))
    equal(tornado.units[2].pos.x,5,'Tornado teleports selected unit')
    equal(tornado.units[3].pos.x,7,'Tornado pushes adjacent enemy away')
    equal(tornado.units[4].pos.y,4,'Tornado pushes adjacent friendly unit away')
    equal(tornado.units[6].health,100,'Neutral city health is preserved during tornado')
    equal(tornado.units[1].grooveCharge,0,'Tornado consumes groove charge')
    local spinState=fixture(false)
    spinState.units={
        {id=1,unitClassId='commander_lytra',playerId=0,pos={x=4,y=2},grooveCharge=rules:groove('spin').grooveCost[1]},
        {id=2,unitClassId='soldier',playerId=1,pos={x=4,y=1}},
        {id=3,unitClassId='soldier',playerId=0,pos={x=4,y=3}},
        {id=4,unitClassId='commander_valder',playerId=1,pos={x=8,y=4}}
    }
    local spin=Game.new(rules,spinState)
    local spinTargets={{x=4,y=1},{x=4,y=3}}
    selectionIndex=0
    local spinOrder,spinReason=spin:prepareAction({unitId=1,verb='groove_spin',pos={x=4,y=2}},function(kind)
        assert(kind=='target')
        selectionIndex=selectionIndex+1
        return spinTargets[selectionIndex]
    end)
    assert(spinOrder,spinReason)
    assert(spin:apply(spinOrder))
    equal(spin:unitAt(spinTargets[1]),3,'Spin rotates friendly unit into former enemy position')
    equal(spin:unitAt(spinTargets[2]),2,'Spin rotates enemy into former friendly position')
    equal(spin.units[3].health,100,'Spin preserves friendly health')
    equal(spin.units[2].health<100,true,'Spin applies damage to enemy')
    local dashState=fixture(false)
    dashState.units={
        {id=1,unitClassId='commander_ryota',playerId=0,pos={x=2,y=2},grooveCharge=rules:groove('dash').grooveCost[1]},
        {id=2,unitClassId='soldier',playerId=1,pos={x=3,y=2}},
        {id=3,unitClassId='commander_valder',playerId=1,pos={x=8,y=4}}
    }
    local dash=Game.new(rules,dashState)
    local dashOrder,dashReason=dash:prepareAction({unitId=1,verb='groove_dash',pos={x=2,y=2}},function(kind)
        assert(kind=='target')
        return {x=5,y=2}
    end)
    assert(dashOrder,dashReason)
    equal(dashOrder.param,'5,2','Dash can finish after selecting the last destination')
    local generatedDash=false
    for _,action in ipairs(dash:legalActions()) do
        if action.verb=='groove_dash' and action.param~='' then generatedDash=true; break end
    end
    equal(generatedDash,true,'Dash order generation uses its specialized target query')
    assert(dash:apply(dashOrder))
    equal(dash.units[1].pos.x,5,'Dash moves actor to final selected position')
    equal(dash.units[2].health<100,true,'Dash damages unit on its path')
    local reinforceState=fixture(false)
    reinforceState.units[3].health=45
    reinforceState.units[4].playerId=0
    local reinforcement=Game.new(rules,reinforceState)
    local reinforce
    for _,action in ipairs(reinforcement:legalActions()) do
        if action.unitId==3 and action.verb=='reinforce' and Util.same(action.pos,{x=1,y=3}) then
            reinforce=action
            break
        end
    end
    assert(reinforce,'Expected reinforcement order in legal actions')
    equal(Util.same(reinforce.targetPos,reinforce.pos),true,'Reinforcement targets actor destination')
    assert(reinforcement:apply(reinforce))
    equal(reinforcement.units[3].health,100,'Reinforcement restores unit health')
    equal(reinforcement.units[4].health,45,'Reinforcement consumes city health')
    equal(reinforcement.players[0].money,445,'Reinforcement costs gold')
    equal(reinforcement.units[3].hadTurn,true,'Reinforcement consumes unit turn')
    local fogState=fixture(true)
    fogState.terrain[Util.key({x=3,y=1},fogState.width)]='forest'
    local fogGame=Game.new(rules,fogState)
    equal(fogGame:visible(0,{x=3,y=1}),false,'Nonadjacent forest conceals visibility')
    equal(fogGame:visible(1,{x=7,y=1}),true,'Own position visible')
    local movingState=fixture(true)
    movingState.units={movingState.units[1],movingState.units[5]}
    local moving=Game.new(rules,movingState)
    local originSight={x=0,y=1}
    equal(moving:visible(0,originSight),true,'Origin tile visible before moving')
    equal(moving.api.canPlayerSeeUnit(0,5),true,'Native unit visibility query is independent of tile fog')
    local settled
    assert(moving:apply({unitId=1,verb='wait',pos={x=4,y=1}},function(snapshot) settled=snapshot end))
    equal(settled.visibility['0'][Util.key(originSight,moving.width)],true,'Moving retains origin visibility during the verb')
    equal(Game.new(rules,settled):visible(0,originSight),true,'Saved movement snapshot retains published origin sight')
    equal(moving:visible(0,originSight),false,'Origin visibility refreshes after the verb')
    local fogSpawn=Game.new(rules,movingState)
    local concealed={x=8,y=4}
    equal(fogSpawn:visible(0,concealed),false,'Fog starts concealed at spawn tile')
    local fogUnitId=fogSpawn.Wargroove.spawnUnit(0,concealed,'soldier',false)
    equal(fogSpawn.Wargroove.canAIPlayerSeeTile(0,concealed),false,'Lua spawn leaves published fog unchanged')
    fogSpawn.loader.scheduler.run(fogSpawn.Wargroove.waitFrame)
    fogSpawn.loader.scheduler.drain()
    fogSpawn.Wargroove.clearCaches()
    equal(fogSpawn:visible(0,concealed),false,'An ordinary script frame retains deferred sight')
    fogSpawn.Wargroove.updateFogOfWar()
    equal(fogSpawn:visible(0,concealed),false,'Explicit refresh waits for the next frame')
    local fogClone=Game.new(rules,Json.decode(Json.encode(fogSpawn:snapshot())))
    equal(fogClone:visible(0,concealed),false,'Snapshot preserves published fog until refresh')
    fogClone.loader.scheduler.run(fogClone.Wargroove.waitFrame)
    fogClone.loader.scheduler.drain()
    equal(fogClone.Wargroove.canPlayerSeeTile(0,concealed),true,'Next frame publishes queued fog update after restore')
    local relocated={x=8,y=0}
    local fogUnit=fogClone.Wargroove.getUnitById(fogUnitId)
    fogUnit.pos=relocated
    fogClone.Wargroove.updateUnit(fogUnit)
    equal(fogClone:visible(0,concealed),true,'Script relocation retains sight at its previous position')
    equal(fogClone:visible(0,relocated),false,'Script relocation defers sight at its destination')
    fogClone.Wargroove.updateFogOfWar()
    fogClone:advanceFrame()
    equal(fogClone:visible(0,concealed),false,'Fog refresh removes sight at the previous position')
    equal(fogClone:visible(0,relocated),true,'Fog refresh adds sight at the new position')
    fogClone.Wargroove.removeUnit(fogUnitId)
    equal(fogClone:visible(0,relocated),true,'Script removal retains sight until refresh')
    fogClone.Wargroove.updateFogOfWar()
    fogClone:advanceFrame()
    equal(fogClone:visible(0,relocated),false,'Fog refresh removes sight from the removed unit')
    local ambushState=fixture(true)
    ambushState.units={
        {id=1,unitClassId='soldier',playerId=0,pos={x=2,y=2}},
        {id=2,unitClassId='soldier',playerId=1,pos={x=4,y=2}}
    }
    ambushState.terrain[Util.key({x=4,y=2},ambushState.width)]='forest'
    local ambush=Game.new(rules,ambushState)
    equal(ambush:visible(0,{x=4,y=2}),false,'Forest opponent concealed from path planning')
    equal(ambush:knownOccupant(0,{x=4,y=2}),nil,'Concealed opponent is not a known obstacle')
    order(ambush,1,'wait',{x=4,y=2})
    equal(ambush.units[1].pos.x,3,'Ambush stops movement before concealed enemy')
    equal(ambush.units[1].pos.facing,0,'Native ambush destination resets facing')
    equal(ambush.units[1].hadTurn,true,'Ambush consumes the acting unit turn')
    equal(ambush.units[1].state[1].key,'ambushed','Native ambush verb sets the unit flag')
    equal(ambush.units[1].health,100,'Ordinary ambush preserves actor health')
    local weather=Game.new(rules,fixture(false))
    weather.api.setWeather('rain',0)
    weather.api.setWeather('windy',1)
    equal(weather.weather,'rain','Zero-day weather change takes effect immediately')
    local weatherCopy=Game.new(rules,weather:snapshot())
    equal(weatherCopy.weatherSchedule[2],'windy','Snapshot preserves scheduled weather')
    weather:finishTurn()
    equal(weather.weather,'rain','Weather remains fixed between players on the same day')
    weather:finishTurn()
    equal(weather.weather,'windy','Scheduled weather takes effect on the next round')
    local forecast=Game.new(rules,fixture(false))
    local W=forecast.Wargroove
    W.setWeather('windy',1)
    W.setWeather('rain',2)
    W.setWeather('snow',1)
    equal(W.getCurrentWeather(),'sunny','Future weather changes preserve the present weather')
    W.setWeather('ash',0)
    equal(W.getCurrentWeather(),'ash','Immediate weather changes are visible to the calling Lua script')
    forecast:finishTurn()
    equal(forecast.weather,'ash','Immediate weather covers the remaining seat in the round')
    forecast:finishTurn()
    equal(forecast.weather,'snow','Last request for a future day replaces the previous one')
    local later=Game.new(rules,Json.decode(Json.encode(forecast:snapshot())))
    later:finishTurn()
    equal(later.weather,'snow','Restored weather stays fixed while seats rotate')
    later:finishTurn()
    equal(later.weather,'rain','A later scheduled day survives an earlier replacement and save')
    equal(next(later.weatherSchedule),nil,'Consumed forecasts leave the saved queue')
    if rules.raw.items then
        local itemGame=Game.new(rules,fixture(false))
        local dropPos={x=1,y=4}
        local holderPos={x=1,y=3}
        itemGame.api.spawnItemAt('scouts_ring',dropPos)
        equal(itemGame.api.getMapItemIdAt(dropPos.x,dropPos.y),9,'Map item has a native shared sequence ID')
        equal(itemGame.api.getMapItemById(9).itemId,9,'Map item exposes its native item ID')
        order(itemGame,3,'pickup',holderPos,dropPos)
        equal(itemGame.units[3].itemId,'scouts_ring','Pickup equips map item')
        equal(itemGame.api.getMapItemIdAt(dropPos.x,dropPos.y),-1,'Pickup removes map item')
        equal(itemGame:unitClass(itemGame.units[3]).moveRange,5,'Held item applies movement modifier')
        itemGame:finishTurn(); itemGame:finishTurn()
        equal(Util.contains(itemGame:availableVerbs(itemGame.units[3]),'drop'),false,'Native item holder has no ordinary drop order')
        itemGame.api.dropItem(3,dropPos)
        equal(itemGame.units[3].itemId,'','Drop clears held item')
        equal(itemGame:unitClass(itemGame.units[3]).moveRange,4,'Drop removes movement modifier')
        equal(itemGame.api.getMapItemIdAt(dropPos.x,dropPos.y),10,'Drop creates a new map item ID')
        local itemCopy=Game.new(rules,itemGame:snapshot())
        equal(itemCopy.api.getMapItemById(10).type,'scouts_ring','Map item snapshot round trip')
        local potionState=fixture(false)
        potionState.units[3].health=25
        local potion=Game.new(rules,potionState)
        potion.api.spawnItemAt('small_healing_potion',dropPos)
        order(potion,3,'pickup',holderPos,dropPos)
        equal(potion.units[3].health,100,'Original consumable callback heals unit')
        equal(potion.units[3].itemId,'','Consumable pickup does not equip an item')
        equal(potion.api.getMapItemIdAt(dropPos.x,dropPos.y),-1,'Consumable pickup removes map item')
        local equipState=fixture(false)
        equipState.units={
            {id=1,unitClassId='soldier',playerId=0,pos={x=3,y=2},health=50},
            {id=2,unitClassId='soldier',playerId=1,pos={x=4,y=2}},
            {id=3,unitClassId='archer',playerId=1,pos={x=5,y=2}}
        }
        local equipment=Game.new(rules,equipState)
        for _,item in ipairs({'scouts_ring','whetstone','heros_sword','long_bow','shield'}) do
            equipment.api.equipItem(1,item)
        end
        local holder=equipment.units[1]
        local sword=equipment:unitClass(holder).weaponIds[1]
        local bow=equipment:unitClass(equipment.units[3]).weaponIds[1]
        equal(equipment:unitClass(holder).moveRange,5,'Simultaneous equipment modifiers retain earlier movement bonus')
        equal(equipment:unitClass(holder).passiveMultiplier,2.5,'Whetstone critical multiplier matches native query')
        equal(equipment.api.getWeapon(sword,'soldier',1).canCounterAttack,false,'Long bow disables counterattacks')
        equal(equipment.api.getWeapon(sword,'soldier',1).canAttackAir,false,'Damage modifier preserves melee air-target restriction')
        equal(math.abs(equipment:weaponDamage(sword,holder,equipment.units[2],false)-1.9250000715256)<1e-6,true,
            'Stacked weapon damage matches native query')
        equal(math.abs(equipment:weaponDamage(bow,equipment.units[3],holder,false)-0.26249998807907)<1e-6,true,
            'Shield ranged damage matches native query')
        equipment.api.unequipItem(1)
        equal(equipment:unitClass(holder).moveRange,5,'Unequip removes only the current item modifier')
        equal(math.abs(equipment:weaponDamage(bow,equipment.units[3],holder,false)-0.52499997615814)<1e-6,true,
            'Unequip removes ranged damage reduction')
        local equipmentCopy=Game.new(rules,equipment:snapshot())
        equal(Json.encode(equipmentCopy:snapshot()),Json.encode(equipment:snapshot()),'Equipment modifier stack survives snapshot')
    end
    equal(string.format('%016x',Random.hash('')),'ef46db3751d8e999','XXH64 empty input')
    equal(string.format('%016x',Random.hash(string.rep('1234567890',100))),'d1d66f6db90c6ddf','XXH64 long input')
    local samples={
        {0,'',0.8506863117218},{0,'a',0.8166132569313},{1,'ab',0.76575088500977},
        {12345,'hello',0.8599551320076},{-1,'b',0.94530522823334},{-417400086,'hello',0.81390130519867}
    }
    for _,sample in ipairs(samples) do
        equal(math.abs(Random.value(sample[1],sample[2])-sample[3])<1e-12,true,'Native seeded random sample')
    end
    print(Json.encode({event='self_test',checks=checks,status='pass'}))
end

return Test
