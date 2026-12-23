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
