local Util = require 'simulator.util'
local compiledGameplay = {}

-- Load the installed, unmodified gameplay scripts into a per-match environment.
-- In-game mods receive their own module cache and resolve the same require paths.
local function create(root, api, logger, advanceFrame)
    local cache = {}
    local environment = setmetatable({wargrooveAPI=api, print=logger or function() end}, {__index=_G})
    environment._G = environment
    cache['halley/functional'] = {
        map=function(f, values)
            local result = {}
            for i, value in ipairs(values) do result[i] = f(value) end
            return result
        end,
        filter=function(f, values)
            local result = {}
            for _, value in ipairs(values) do if f(value) then result[#result+1] = value end end
            return result
        end
    }
    cache['wargroove/resumable'] = Util.resumable(advanceFrame)
    local agentCaches = {}
    local function loadModule(path, env)
        local chunk, err = loadfile(path, 't', env)
        if not chunk then error(err, 2) end
        return chunk() or true
    end
    local function loadGameplay(path)
        local compiled=compiledGameplay[path]
        if not compiled then
            local chunk,err=loadfile(path,'t')
            if not chunk then error(err,2) end
            compiled=string.dump(chunk)
            compiledGameplay[path]=compiled
        end
        local chunk,err=load(compiled,'@'..path,'b',environment)
        if not chunk then error(err,2) end
        return chunk() or true
    end
    function environment.require(name)
        if cache[name] ~= nil then return cache[name] end
        assert(name:match('^[%w_/-]+$'), 'Invalid gameplay module: ' .. name)
        local result = loadGameplay(root .. '/' .. name .. '.lua')
        cache[name] = result
        return result
    end
    local function agent(directory)
        if agentCaches[directory] then return agentCaches[directory] end
        local modules = {}
        local env = setmetatable({}, {__index=environment})
        env._G = env
        function env.require(name)
            local localName = name:match('^strong_ai/(.+)$') or name:match('^schnitty_ai/(.+)$')
            if not localName then return environment.require(name) end
            if modules[localName] == nil then
                assert(localName:match('^[%w_/-]+$'), 'Invalid agent module: ' .. localName)
                modules[localName] = loadModule(directory .. '/' .. localName .. '.lua', env)
            end
            return modules[localName]
        end
        local controller = loadModule(directory .. '/controller.lua', env)
        agentCaches[directory] = controller
        return controller
    end
    return {require=environment.require, agent=agent, scheduler=cache['wargroove/resumable']}
end

return create
