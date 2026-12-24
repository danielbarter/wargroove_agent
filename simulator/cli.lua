local Rules=require 'simulator.rules'
local Game=require 'simulator.game'
local Json=require 'simulator.json'
local Scenarios=require 'simulator.scenarios'
local Policies=require 'simulator.policies'
local Util=require 'simulator.util'

local function usage()
    print([[
Usage: tools/simulate.sh [options]
  --data DIR        Rule bundle exported by tools/export_simulation.py (default .sim-data)
  --p1 NAME         Archived agent name or greedy (default vanguard)
  --p2 NAME         Archived agent name or greedy (default greedy)
  --p3 ... --p8     Agents for additional captured player seats (default greedy)
  --matches N       Number of games, rotating seats (default 1)
  --max-turns N     Round limit, outcomes at limit are censored (default 40)
  --seed N          First scenario seed (defaults to captured seed or 1)
  --weather ID      Initial benchmark weather, with scheduled changes preserved
  --income-percent N Benchmark income percentage for future payments (default 100)
  --state FILE      Start from an exported JSON tactical snapshot
  --replay FILE     Compare recorded game actions against predicted state updates
  --self-test       Run the standalone transition regression checks
  --limit N         Limit the number of replay comparisons
  --oracle-damage   Replay with observed native damage values to isolate other rules
  --trace FILE      Record every applied order and before/after snapshots as JSONL
  --fallback none   Let the archived controller leave unspent units idle
  --fallback greedy Default, apply a shared original heuristic to remaining units
  --fixed-sides     Keep player assignments fixed instead of alternating them
  --verbose         Print engine and agent traces to stderr
]])
end

local options={data='.sim-data',p1='vanguard',p2='greedy',matches=1,maxTurns=40,fallback='greedy',fixedSides=false}
local keys={['--data']='data',['--matches']='matches',['--max-turns']='maxTurns',['--seed']='seed', ['--state']='state',['--trace']='trace',['--fallback']='fallback',['--replay']='replay',['--limit']='limit'}
keys['--weather']='weather'
keys['--income-percent']='incomePercent'
for seat=1,8 do keys['--p'..seat]='p'..seat end
local i=1
while i<=#arg do
    local name=arg[i]
    if name=='--help' or name=='-h' then usage(); os.exit(0) end
    if name=='--fixed-sides' then options.fixedSides=true
    elseif name=='--verbose' then options.verbose=true
    elseif name=='--oracle-damage' then options.oracleDamage=true
    elseif name=='--self-test' then options.selfTest=true
    else
        local key=assert(keys[name],'Unknown option '..name)
        i=i+1; options[key]=assert(arg[i],'Missing value for '..name)
    end
    i=i+1
end
for _,name in ipairs({'matches','maxTurns'}) do
    options[name]=assert(tonumber(options[name]),'Invalid '..name)
    assert(options[name]%1==0 and options[name]>0,name..' must be a positive integer')
end
if options.seed then
    options.seed=assert(tonumber(options.seed),'Invalid seed')
    assert(options.seed%1==0,'Seed must be an integer')
end
assert(options.fallback=='none' or options.fallback=='greedy','Invalid --fallback')
if options.selfTest then require('simulator.test').run(options.data); os.exit(0) end
if options.replay then
    assert(not options.weather and not options.incomePercent,'Benchmark overrides cannot change replay observations')
    local counts=require('simulator.replay').run(options.data,options.replay,tonumber(options.limit),options.oracleDamage)
    os.exit(counts.comparisons+counts.queryChecks>0 and counts.errors==0 and counts.mismatching==0 and counts.weaponMismatches==0
        and counts.queryMismatches==0 and counts.skipped==0 and 0 or 1)
end
local rules=Rules.load(options.data)
if options.weather then
    options.weather=options.weather:lower()
    assert(rules.raw.weatherIds,'Export a current rule bundle to select benchmark weather')
    assert(rules.raw.weatherIds[options.weather],'Unknown weather ID: '..options.weather)
end
if options.incomePercent then
    local percent=tonumber(options.incomePercent)
    assert(percent and percent>=0 and percent%1==0,'Income percentage must be a nonnegative integer')
    options.incomePercent=percent
end
local function readJson(path)
    local file=assert(io.open(path,'r')); local content=file:read('*a'); file:close(); return Json.decode(content)
end
local initial=options.state and readJson(options.state)
options.seed=options.seed or (initial and initial.seed) or 1
local function slug(name) return name:lower():gsub('[^a-z0-9]+','_'):gsub('_+$','') end
local function controller(name)
    if name=='greedy' then return function(game) Policies.greedy(game) end end
    local directory='agents/'..slug(name)..'/modules'
    local file=assert(io.open(directory..'/controller.lua','r'),'Unknown archived agent '..name); file:close()
    return function(game)
        game:playAgent(directory)
        if options.fallback=='greedy' and not game.done then Policies.greedy(game) end
    end
end
local playerIds={}
for _,player in ipairs(initial and initial.players or {{id=0},{id=1}}) do
    playerIds[#playerIds+1]=player.id
end
table.sort(playerIds)
assert(#playerIds>=2 and #playerIds<=8,'Expected two to eight player seats')
for seat=#playerIds+1,8 do assert(not options['p'..seat],'Agent specified for a seat absent from the initial state') end
local names,policies,wins={},{},{}
for seat=1,#playerIds do
    names[seat]=options['p'..seat] or 'greedy'
    policies[seat]=controller(names[seat])
    wins[seat]=0
end
local results={wins=wins,censored=0,errors=0,matches=0,actions=0}
local traceFile=options.trace and assert(io.open(options.trace,'w'))
local sequence=0
local function emit(value) print(Json.encode(value)) end
for match=1,options.matches do
    local rotation=options.fixedSides and 0 or (match-1)%#playerIds
    local seats={}
    for index,id in ipairs(playerIds) do seats[id]=(index-1+rotation)%#playerIds+1 end
    local seed=options.seed+math.floor((match-1)/#playerIds)
    local state=initial and Util.copy(initial) or Scenarios.training(seed)
    state.seed=seed
    state.weather=options.weather or state.weather
    state.incomePercent=options.incomePercent or state.incomePercent
    for _,player in ipairs(state.players) do player.human=false end
    local game
    local started=os.clock()
    local ok,err=pcall(function()
        game=Game.new(rules,state,{logger=options.verbose and function(...) local fields={}; for j=1,select('#',...) do fields[j]=tostring(select(j,...)) end; io.stderr:write(table.concat(fields,' '),'\n') end or nil,
            trace=traceFile and function(event,action,snapshot)
                sequence=sequence+1
                traceFile:write(Json.encode({source='headless',sequence=sequence,match=match,event=event,action=action,state=snapshot}),'\n')
            end or nil})
        if state.captureEvent=='startOfMatch' then game:beginMatch()
        elseif state.captureEvent=='startOfTurn' then game:checkEvents('startOfTurn') end
        game:cleanupEliminations()
        while not game.done and game.turn<=options.maxTurns do
            policies[assert(seats[game.currentPlayer],'No agent for current player')](game)
            game:finishTurn()
        end
    end)
    local record={event='match',match=match,seed=seed,initialWeather=state.weather or 'sunny',incomePercent=state.incomePercent or 100,
        seconds=os.clock()-started,actions=game and game.actionCount or 0,rejected=game and game.rejected or 0,turn=game and game.turn or 0}
    for index,id in ipairs(playerIds) do record['player'..index]=names[seats[id]] end
    if not ok then record.status='error'; record.error=tostring(err); results.errors=results.errors+1
    elseif game.done and game.winner~=nil then
        record.status='complete'; record.winner=game.winner; record.winningAgent=seats[game.winner]
        local winners,winningAgents={},{}
        for _,id in ipairs(playerIds) do
            if game.players[id].victorious or id==game.winner then
                local agent=seats[id]
                winners[#winners+1]=id
                winningAgents[#winningAgents+1]=agent
                results.wins[agent]=results.wins[agent]+1
            end
        end
        if #playerIds>2 then record.winners=winners; record.winningAgents=winningAgents end
    else record.status='censored'; results.censored=results.censored+1 end
    results.matches=results.matches+1; results.actions=results.actions+record.actions
    emit(record)
end
if traceFile then traceFile:close() end
results.event='summary'; results.agents=names; results.gameBuild=rules.raw.build
emit(results)
if results.errors>0 then os.exit(1) end
