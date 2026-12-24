local Util = {}

function Util.copy(value)
    if type(value) ~= 'table' then return value end
    local result = {}
    for key, item in pairs(value) do
        if type(item) ~= 'function' then result[key] = Util.copy(item) end
    end
    return result
end

function Util.position(pos)
    return {x=pos.x, y=pos.y, facing=pos.facing or 0}
end

function Util.same(a, b)
    return a and b and a.x == b.x and a.y == b.y
end

function Util.distance(a, b)
    return math.abs(a.x-b.x) + math.abs(a.y-b.y)
end

function Util.key(pos, width)
    return pos.x + pos.y * width + 1
end

function Util.sortedKeys(value)
    local keys = {}
    for key in pairs(value) do keys[#keys+1] = key end
    table.sort(keys)
    return keys
end

function Util.contains(values, value)
    for _, entry in ipairs(values or {}) do
        if entry == value then return true end
    end
    return false
end

function Util.clamp(value, low, high)
    return math.max(low, math.min(high, value))
end

function Util.round(value)
    return math.floor(value + 0.5)
end

-- The only legal action scheduler clock in this headless runtime. It drains
-- the game's existing resumable Lua callbacks without wall-clock delays.
function Util.resumable(advanceFrame)
    local stack = {}
    local module = {}
    local activeFloor = 0
    local function resume(thread,index,...)
        local previousFloor=activeFloor
        activeFloor=index-1
        local ok,err=coroutine.resume(thread,...)
        activeFloor=previousFloor
        if not ok then error(err,0) end
        if coroutine.status(thread)~='dead' then
            table.insert(stack,index,thread)
            return true
        end
        return false
    end
    function module.run(callback)
        local thread = coroutine.create(callback)
        return resume(thread,#stack+1)
    end
    function module.resumeExecution(time)
        local index=#stack
        assert(index>activeFloor,'No suspended action')
        local thread=table.remove(stack,index)
        if advanceFrame then advanceFrame() end
        return resume(thread,index,time)
    end
    function module.drain()
        local count = 0
        while #stack > activeFloor do
            module.resumeExecution(1000)
            count = count + 1
            if count > 10000 then error('Unfinished Lua action (yield limit reached)') end
        end
    end
    return module
end

return Util
