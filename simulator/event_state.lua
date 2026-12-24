-- Persist the original Lua event queues across independently loaded sessions.
-- Native trace builds can omit this observation if debug metadata is unavailable.
local EventState = {}
-- Reserved by schnitty_ai's match-start agent selector.
local selectionCounterBase=1398030592
local queues = {
    {field='deaths',callback='reportUnitDeath',upvalue='pendingDeadUnits'},
    {field='verbs',callback='reportVerbUsed',upvalue='pendingVerbsUsed'},
    {field='interactions',callback='reportInteractionUsed',upvalue='pendingInteractionsUsed'},
}

local function queueTables(events)
    if not debug or not debug.getupvalue then return nil end
    local result={}
    for _,queue in ipairs(queues) do
        local callback=events[queue.callback]
        for index=1,math.huge do
            local name,value=debug.getupvalue(callback,index)
            if not name then break end
            if name==queue.upvalue then
                result[queue.field]=value
                break
            end
        end
        if not result[queue.field] then return nil end
    end
    return result
end

function EventState.capture(events,copy)
    local tables=queueTables(events)
    if not tables then return nil end
    local result={}
    for field,entries in pairs(tables) do
        result[field]={}
        for index,unit in ipairs(entries) do
            local entry=copy(unit)
            entry.unitClass=copy(unit.unitClass)
            result[field][index]=entry
        end
    end
    return result
end

function EventState.restore(events,state,copy)
    if not state then return end
    local tables=assert(queueTables(events),'Original Lua event queues are unavailable')
    for field,entries in pairs(tables) do
        for index=#entries,1,-1 do entries[index]=nil end
        for index,entry in ipairs(state[field] or {}) do entries[index]=copy(entry) end
    end
end

function EventState.takeRosterCounters(state)
    local counters,roster={},{}
    for _,counter in ipairs(state.mapCounters or {}) do
        if type(counter.id)=='number' and counter.id>=selectionCounterBase and counter.id<selectionCounterBase+8 then
            roster[#roster+1]=counter
        else
            counters[#counters+1]=counter
        end
    end
    state.mapCounters=counters
    return roster
end

-- The original event module serializes these sets by iterating Lua hash
-- tables. Their array order varies between otherwise identical sessions.
function EventState.normalizeMatchState(state)
    if not state then return nil end
    for _,field in ipairs({'mapFlags','mapCounters','campaignFlags'}) do
        if state[field] then
            table.sort(state[field],function(a,b)
                if type(a.id)==type(b.id) then return a.id<b.id end
                return type(a.id)<type(b.id)
            end)
        end
    end
    if state.triggersFired then table.sort(state.triggersFired) end
    return state
end

return EventState
