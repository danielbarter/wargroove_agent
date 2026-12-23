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
  --matches N       Number of games, alternating seats (default 1)
  --max-turns N     Round limit, outcomes at limit are censored (default 40)
  --seed N          First scenario seed (defaults to captured seed or 1)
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
local keys={['--data']='data',['--p1']='p1',['--p2']='p2',['--matches']='matches',['--max-turns']='maxTurns',['--seed']='seed', ['--state']='state',['--trace']='trace',['--fallback']='fallback',['--replay']='replay',['--limit']='limit'}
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
    local counts=require('simulator.replay').run(options.data,options.replay,tonumber(options.limit),options.oracleDamage)
    os.exit(counts.comparisons+counts.queryChecks>0 and counts.errors==0 and counts.mismatching==0 and counts.weaponMismatches==0
        and counts.queryMismatches==0 and counts.skipped==0 and 0 or 1)
end
local rules=Rules.load(options.data)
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
local policies={controller(options.p1),controller(options.p2)}
local results={wins={0,0},censored=0,errors=0,matches=0,actions=0}
local traceFile=options.trace and assert(io.open(options.trace,'w'))
local sequence=0
local function emit(value) print(Json.encode(value)) end
for match=1,options.matches do
    local swap=not options.fixedSides and match%2==0
    local seats=swap and {2,1} or {1,2}
    local seed=options.seed+math.floor((match-1)/2)
    local state=initial and Util.copy(initial) or Scenarios.training(seed)
    state.seed=seed
    local game
    local started=os.clock()
    local ok,err=pcall(function()
        game=Game.new(rules,state,{logger=options.verbose and function(...) local fields={}; for j=1,select('#',...) do fields[j]=tostring(select(j,...)) end; io.stderr:write(table.concat(fields,' '),'\n') end or nil,
            trace=traceFile and function(event,action,snapshot)
                sequence=sequence+1
                traceFile:write(Json.encode({source='headless',sequence=sequence,match=match,event=event,action=action,state=snapshot}),'\n')
            end or nil})
        while not game.done and game.turn<=options.maxTurns do
            local seat=game.currentPlayer+1
            assert(seat==1 or seat==2,'Benchmark CLI currently expects two players (engine accepts arbitrary match states)')
            policies[seats[seat]](game)
            game:finishTurn()
        end
    end)
    local record={event='match',match=match,seed=seed,player1=swap and options.p2 or options.p1,player2=swap and options.p1 or options.p2,
        seconds=os.clock()-started,actions=game and game.actionCount or 0,rejected=game and game.rejected or 0,turn=game and game.turn or 0}
    if not ok then record.status='error'; record.error=tostring(err); results.errors=results.errors+1
    elseif game.done and game.winner~=nil then
        record.status='complete'; record.winner=game.winner; record.winningAgent=seats[game.winner+1]
        results.wins[record.winningAgent]=results.wins[record.winningAgent]+1
    else record.status='censored'; results.censored=results.censored+1 end
    results.matches=results.matches+1; results.actions=results.actions+record.actions
    emit(record)
end
if traceFile then traceFile:close() end
results.event='summary'; results.agents={options.p1,options.p2}; results.gameBuild=rules.raw.build
emit(results)
if results.errors>0 then os.exit(1) end
