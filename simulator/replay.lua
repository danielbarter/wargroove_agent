local Rules=require 'simulator.rules'
local Game=require 'simulator.game'
local Json=require 'simulator.json'
local Util=require 'simulator.util'
local Random=require 'simulator.random'

-- Each transition starts with an independent observed state. The game's
-- verb entry hook runs after movement, while the report hook can still
-- see cached entities. Reconstruct pre-movement position using the path
-- and compare against the first stable observation after the verb.
local Replay={}
local transient={unitClass=true,hasBeenKilled=true,verbUsed=true,interactionUsed=true}

local function indexById(list)
    local result={}
    for _,value in ipairs(list or {}) do result[value.id]=value end
    return result
end

local function compare(expected,actual)
    local differences={}
    local function diff(path,want,got,subset)
        if type(want)=='number' and type(got)=='number' and math.abs(want-got)<0.000001 then return end
        if type(want)=='table' and type(got)=='table' then
            for k,v in pairs(want) do diff(path..'.'..k,v,got[k],subset) end
            if not subset then
                for k,v in pairs(got) do
                    if want[k]==nil then diff(path..'.'..k,nil,v) end
                end
            end
        elseif want~=got then
            differences[#differences+1]={path=path,expected=want==nil and Json.null or want,actual=got==nil and Json.null or got}
        end
    end
    for _,name in ipairs({'width','height','terrain','terrainDefence','skyDefence','counterModifier','turn','currentPlayer','weather','rngEnabled','fog',
        'visibility','playerVisibility','unitVisibility','locations','items','gizmos','matchState','triggers','networkVersion','biome',
        'seed','killRewardMultiplier','damageMultiplier','weatherSchedule','classModifiersIncludeItems','orderId','done','winner'}) do
        if expected[name]~=nil then diff(name,expected[name],actual[name]) end
    end
    if expected.classes then diff('classes',expected.classes,actual.classes) end
    if expected.unitClasses then diff('unitClasses',expected.unitClasses,actual.unitClasses) end
    if expected.classModifiers then diff('classModifiers',expected.classModifiers,actual.classModifiers) end
    if expected.weaponDamage then diff('weaponDamage',expected.weaponDamage,actual.weaponDamage) end
    if expected.players then
        diff('players',indexById(expected.players),indexById(actual.players),true)
    end
    if expected.units then
        local expectedUnits,actualUnits=indexById(expected.units),indexById(actual.units)
        for _,id in ipairs(Util.sortedKeys(expectedUnits)) do
            local unit,other=expectedUnits[id],actualUnits[id]
            if not other then diff('units.'..id,unit,nil) else
                for key,value in pairs(unit) do
                    if not transient[key] then diff('units.'..id..'.'..key,value,other[key]) end
                end
            end
        end
        for _,id in ipairs(Util.sortedKeys(actualUnits)) do if not expectedUnits[id] then diff('units.'..id,nil,actualUnits[id]) end end
    end
    table.sort(differences,function(a,b) return a.path<b.path end)
    return differences
end

local function restoreOrigin(state,action,reference)
    if not action.path or #action.path<2 then return end
    local unit=assert(indexById(state.units)[action.unitId])
    local origin=action.path[1]
    local original=reference and indexById(reference.units)[unit.id]
    local facing=original and original.pos.facing or unit.startPos.facing
    unit.pos={x=origin.x,y=origin.y,facing=facing}
end

local function weaponDifferences(game,observation)
    local count=0
    local examples={}
    for key,actual in pairs(observation.weaponDamage or {}) do
        local a,weapon,d=key:match('^(%d+)/([^/]+)/(%d+)$')
        if a and game.units[tonumber(a)] and game.units[tonumber(d)] then
            local predicted=game:weaponDamage(weapon,game.units[tonumber(a)],game.units[tonumber(d)],false)
            if math.abs(predicted-actual)>0.000001 then
                count=count+1
                if #examples<4 then examples[#examples+1]={key=key,expected=actual,actual=predicted} end
            end
        end
    end
    return count,examples
end

function Replay.run(dataDirectory,tracePath,limit,oracleDamage)
    local rules=Rules.load(dataDirectory)
    local records={}
    for line in io.lines(tracePath) do records[#records+1]=Json.decode(line) end
    local counts={event='summary',comparisons=0,matching=0,mismatching=0,errors=0,differences=0,weaponMismatches=0,
        skipped=0,orders=0,turnTransitions=0,deathTransitions=0,queryChecks=0,queryMismatches=0}
    local function isDeath(record)
        if not record or record.event~='before' or not record.action then return false end
        local unit=indexById(record.state.units)[record.action.unitId]
        if not unit or unit.health>0 then return false end
        return record.action.verb==(rules:class(unit.unitClassId).deathVerbId or 'default_death')
    end
    local function stableObservation(index)
        local record=records[index]
        local after=records[index+1]
        if not after or after.event~='after' or after.action.unitId~=record.action.unitId or after.action.verb~=record.action.verb then return nil end
        if record.source=='headless' then return after end
        -- A lethal verb can immediately dispatch native death scripts.
        -- Follow those callbacks through to their first settled state.
        local nextIndex=index+2
        while isDeath(records[nextIndex]) do
            local deathAfter=records[nextIndex+1]
            if not deathAfter or deathAfter.event~='after' then return nil end
            nextIndex=nextIndex+2
        end
        return records[nextIndex]
    end
    local function checkQueries(record)
        local outcome={event='native_queries',sequence=record.sequence}
        local ok,err=pcall(function()
            local s=record.state
            local game=Game.new(rules,s,{oracleDamage=oracleDamage})
            local actual=game:snapshot(true)
            -- These fields are independently evaluated by the headless adapter.
            local expected={classes=s.classes,unitClasses=s.unitClasses,weaponDamage=s.weaponDamage,terrainDefence=s.terrainDefence,
                skyDefence=s.skyDefence,counterModifier=s.counterModifier,
                visibility=s.visibility,playerVisibility=s.playerVisibility,unitVisibility=s.unitVisibility}
            local differences=compare(expected,actual)
            local checks=0
            if s.geometry then
                for key=1,s.width*s.height do
                    local pos={x=(key-1)%s.width,y=math.floor((key-1)/s.width)}
                    local function query(path,want,got)
                        checks=checks+1
                        if want~=got then differences[#differences+1]={path=path,expected=want,actual=got} end
                    end
                    for movement,id in pairs(s.geometry.representatives) do
                        query('standable.'..movement..'.'..key,s.geometry.standable[movement][key],game.api.canStandAt(id,pos))
                        query('compatible.'..movement..'.'..key,s.geometry.compatible[movement][key],game.api.hasCompatibleMovementType(id,pos))
                    end
                    query('terrainMovementCost.'..key,s.geometry.movementCost[key],game.api.getTerrainMovementCostAt(pos))
                    query('terrainImpassable.'..key,s.geometry.impassable[key],game.api.isTerrainImpassableAt(pos))
                end
            end
            local randomChecks=0
            for _,sampleSet in ipairs(record.randomSamples or {}) do
                for _,sample in ipairs(sampleSet.samples) do
                    randomChecks=randomChecks+1
                    local predicted=Random.value(sampleSet.seed,sample.input)
                    if math.abs(predicted-sample.value)>1e-12 then
                        differences[#differences+1]={path='random.'..sampleSet.seed..'.'..sample.input,expected=sample.value,actual=predicted}
                    end
                end
            end
            local directChecks=0
            local equipment
            for _,query in ipairs(record.nativeQueries or {}) do
                if query.case=='itemDefinition' then
                    directChecks=directChecks+1
                    local available,value=pcall(function() return game.api.getItem(query.id) end)
                    local results=compare({items=query.item and {query.item} or {}},{items=available and value and {value} or {}})
                    for _,difference in ipairs(results) do
                        difference.path='itemDefinition.'..query.id..'.'..difference.path
                        differences[#differences+1]=difference
                    end
                    if available~=query.success then
                        differences[#differences+1]={path='itemDefinition.'..query.id..'.available',expected=query.success,actual=available}
                    end
                elseif query.case=='setModifier' then
                    directChecks=directChecks+1
                    local available=pcall(function() game.api.setUnitModifier(query.id,'MoveRange',query.value,query.duration) end)
                    if available~=query.success then
                        differences[#differences+1]={path='setUnitModifier',expected=query.success,actual=available}
                    end
                elseif query.case=='equippedItem' and query.unitId then
                    local id=query.unitId
                    local meleeId=query.meleeId or id+1
                    local rangedId=query.rangedId or id+2
                    if query.label=='baseline' then
                        -- The probe spawns the holder, melee opponent and
                        -- ranged opponent consecutively before its queries.
                        local inMatch=false
                        for _,candidate in ipairs(records) do
                            if candidate==record then inMatch=true
                            elseif inMatch and candidate.event=='startOfMatch' then break
                            elseif inMatch and candidate.event=='before' and candidate.action.unitId==id then
                                local state=Util.copy(candidate.state)
                                local units=indexById(state.units)
                                assert(units[id].unitClassId=='soldier' and units[meleeId].unitClassId=='soldier'
                                    and units[rangedId].unitClassId=='archer','Equipment probe actor layout changed')
                                state.classModifiers=state.classModifiers or {}
                                state.classModifiers[tostring(id)]=nil
                                units[id].itemId=''
                                equipment=Game.new(rules,state)
                                break
                            end
                        end
                        if not equipment then
                            directChecks=directChecks+1
                            differences[#differences+1]={path='equippedItem.initialState',expected=true,actual=false}
                        end
                    elseif equipment then
                        if query.label=='unequipped' then equipment.api.unequipItem(id)
                        else equipment.api.equipItem(id,query.label) end
                    end
                    if equipment then
                        local holder=equipment.units[id]
                        local melee=equipment.units[meleeId]
                        local ranged=equipment.units[rangedId]
                        local class=equipment:unitClass(holder)
                        local sword=class.weaponIds[1]
                        local enemySword=equipment:unitClass(melee).weaponIds[1]
                        local bow=equipment:unitClass(ranged).weaponIds[1]
                        local actual={held=holder.itemId,health=holder.health,moveRange=class.moveRange,
                            passiveMultiplier=class.passiveMultiplier,
                            canCounterAttack=equipment.api.getWeapon(sword,holder.unitClassId,id).canCounterAttack,
                            damage=equipment:weaponDamage(sword,holder,melee,false),
                            meleeDamage=equipment:weaponDamage(enemySword,melee,holder,false),
                            rangedDamage=equipment:weaponDamage(bow,ranged,holder,false),
                            nearRangedDamage=equipment.api.getWeaponDamage(bow,ranged.id,id,ranged.pos.x-1,ranged.pos.y),
                            farMeleeDamage=equipment.api.getWeaponDamage(enemySword,melee.id,id,melee.pos.x+3,melee.pos.y)}
                        for field,value in pairs(actual) do
                            local expected=query[field]
                            if expected~=nil then
                                directChecks=directChecks+1
                                if value~=expected and (type(value)~='number' or math.abs(value-expected)>=1e-6) then
                                    differences[#differences+1]={path='equippedItem.'..query.label..'.'..field,expected=expected,actual=value}
                                end
                            end
                        end
                    end
                end
            end
            outcome.directChecks=directChecks
            outcome.randomChecks=randomChecks
            outcome.geometryChecks=checks
            outcome.differences=differences
            outcome.status=#differences==0 and 'match' or 'mismatch'
            counts.queryMismatches=counts.queryMismatches+#differences
        end)
        counts.queryChecks=counts.queryChecks+1
        if not ok then outcome.status='error'; outcome.error=tostring(err); counts.errors=counts.errors+1 end
        print(Json.encode(outcome))
    end
    local function compareTransition(before,after,kind)
        local action=before.action and Util.copy(before.action)
        local outcome={event='comparison',sequence=before.sequence,observedAt=after.sequence,transition=kind,
            verb=action and action.verb,unitId=action and action.unitId}
        local ok,err=pcall(function()
            local initial=Util.copy(before.state)
            local expected=Util.copy(after.state)
            if kind=='order' and before.source~='headless' then
                restoreOrigin(initial,action)
                if after.event=='before' then restoreOrigin(expected,after.action,initial) end
            end
            local game=Game.new(rules,initial,{oracleDamage=oracleDamage})
            local count,examples=weaponDifferences(game,initial)
            counts.weaponMismatches=counts.weaponMismatches+count
            outcome.weaponMismatches=count
            if count>0 then outcome.weaponExamples=examples end
            local settled
            if kind=='order' then
                local actor=assert(game.units[action.unitId])
                action.pos=action.pos or actor.pos
                local observeSettled
                if after.event=='settled' or after.event=='endOfUnitTurn' then
                    observeSettled=function(snapshot) settled=snapshot end
                end
                local applied,reason=game:apply(action.requestedOrder or action,observeSettled,action.verb=='ambushed')
                assert(applied,'Observed order was rejected: '..tostring(reason))
            elseif kind=='death' then
                game:processDeaths()
            else
                game:finishTurn()
            end
            local differences=compare(expected,settled or game:snapshot(true))
            outcome.differences=differences
            outcome.status=#differences==0 and count==0 and 'match' or 'mismatch'
            counts.differences=counts.differences+#differences
        end)
        counts.comparisons=counts.comparisons+1
        if kind=='order' then counts.orders=counts.orders+1
        elseif kind=='death' then counts.deathTransitions=counts.deathTransitions+1
        else counts.turnTransitions=counts.turnTransitions+1 end
        if not ok then outcome.status='error'; outcome.error=tostring(err); counts.errors=counts.errors+1
        elseif outcome.status=='match' then counts.matching=counts.matching+1
        else counts.mismatching=counts.mismatching+1 end
        print(Json.encode(outcome))
    end
    for i,record in ipairs(records) do
        local after=records[i+1]
        if record.event=='startOfMatch' or (i==1 and record.event=='startOfTurn') then
            checkQueries(record)
        elseif record.event=='before' then
            local stable=stableObservation(i)
            if stable and stable.state.turn==record.state.turn and stable.state.currentPlayer==record.state.currentPlayer
                and (stable.event=='before' or stable.event=='endOfUnitTurn' or stable.event=='endOfTurn' or stable.event=='settled'
                    or stable.source=='headless') then
                compareTransition(record,stable,isDeath(record) and 'death' or 'order')
            else
                counts.skipped=counts.skipped+1
                print(Json.encode({event='skipped',sequence=record.sequence,reason='Missing stable observation after verb'}))
            end
        elseif record.event=='endOfTurn' and after and after.event=='startOfTurn' then
            compareTransition(record,after,'turn')
        end
        if limit and counts.comparisons>=limit then break end
    end
    print(Json.encode(counts))
    return counts
end

return Replay
