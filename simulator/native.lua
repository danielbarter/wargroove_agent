local Util = require 'simulator.util'

-- Native functions required by the installed Lua gameplay code. Presentation
-- calls are explicitly inert; unknown gameplay calls fail instead of inventing
-- behavior. Original Lua wrappers and verb implementations remain in use.
local function create(game)
    local api = {}
    local rules = game.rules
    local function player(id) return assert(game.players[id], 'Unknown player ' .. tostring(id)) end
    local function unit(id) return assert(game.units[id], 'Unknown unit ' .. tostring(id)) end
    local function terrain(pos) return game:terrainAt(pos) end
    local function ids(filter)
        local result = {}
        for _, id in ipairs(Util.sortedKeys(game.units)) do
            if not filter or filter(game.units[id]) then result[#result+1] = id end
        end
        return result
    end
    api.isApiReady = function() return game.ready == true end
    api.getAllUnits = function() return ids() end
    api.getAllUnitsForPlayer = function(id, includeChildren)
        return ids(function(u) return u.playerId == id or (includeChildren and game.players[u.playerId] and game.players[u.playerId].childOf == id) end)
    end
    api.getAllUnitsOfType = function(id, class) return ids(function(u) return u.playerId == id and u.unitClassId == class end) end
    api.getUnitById = function(id) local u = game.units[tonumber(id)]; return u and Util.copy(u) end
    api.getUnitIdAt = function(x,y) return game:unitAt({x=x,y=y}) or -1 end
    api.getUnitClass = function(id,unitId) return rules:nativeClass(id,game.classModifiers[unitId]) end
    api.getWeapon = function(id, class,unitId) return rules:nativeWeapon(id,class,game.classModifiers[unitId]) end
    api.pushUnitClassModifier = function(id,modifier) game:pushClassModifier(id,modifier) end
    api.popUnitClassModifier = function(id,modifier) game:popClassModifier(id,modifier) end
    api.getGroove = function(id)
        local groove=rules:groove(id)
        if groove then return {id=id,grooveCost=groove.grooveCost,maxCharge=groove.maxCharge} end
    end
    api.getAllMapItems = function() return Util.sortedKeys(game.items) end
    api.getMapItemById = function(id) return Util.copy(game.items[id]) end
    api.getMapItemIdAt = function(x,y)
        for _, id in ipairs(Util.sortedKeys(game.items)) do if Util.same(game.items[id].pos,{x=x,y=y}) then return id end end
        return -1
    end
    api.getItem = function(id)
        local item=rules:item(id)
        if item then return {id=id,cost=item.cost or 0,crystalCost=item.crystalCost or 0} end
    end
    api.spawnItemAt = function(item,pos) game:spawnItem(item,pos) end
    api.consumeItemAt = function(pos)
        local id=api.getMapItemIdAt(pos.x,pos.y)
        game.items[id]=nil
    end
    api.pickupItem = function(unitId,itemId)
        local item=assert(game.items[itemId],'Unknown map item')
        if not item.isConsumable then game:setHeldItem(unitId,item.type) end
        game.items[itemId]=nil
    end
    api.equipItem = function(unitId,itemType) game:setHeldItem(unitId,itemType) end
    api.unequipItem = function(unitId) game:setHeldItem(unitId,'') end
    api.dropItem = function(unitId,pos)
        local held=unit(unitId).itemId
        if held~='' then
            game:spawnItem(held,pos)
            game:setHeldItem(unitId,'')
        end
    end
    api.getGizmoAt = function(pos) return Util.copy(game.gizmos[Util.key(pos,game.width)]) end
    api.getAllGizmos = function()
        local result={}
        for _, key in ipairs(Util.sortedKeys(game.gizmos)) do result[#result+1]=Util.copy(game.gizmos[key].pos) end
        return result
    end
    api.getGizmoState = function(pos) local g=game.gizmos[Util.key(pos,game.width)]; return g and g.state end
    api.setGizmoState = function(pos,state) assert(game.gizmos[Util.key(pos,game.width)]).state=state end
    api.getPlayerTeam = function(id) return id < 0 and -1 or player(id).team end
    api.getPlayerChildOf = function(id) return id < 0 and -1 or player(id).childOf end
    api.setPlayerTeam = function(id,team) player(id).team=team; game.visibilityCache={} end
    api.getMoney = function(id) return player(id).money end
    api.setMoney = function(id,money) player(id).money=money end
    api.getMapSize = function() return {x=game.width,y=game.height} end
    api.getTerrainNameAt = function(pos) return game:terrainName(pos) end
    api.getTerrainByName = function(name)
        local t=assert(rules.raw.terrains[name], 'Unknown terrain '..tostring(name))
        return {name=name,defence=t.defenceBonus or 0}
    end
    api.getTerrainDefenceAt = function(pos) return terrain(pos).defenceBonus or 0 end
    api.getTerrainMovementCostAt = function(pos) return (terrain(pos).movementCost or {}).walking or 100 end
    api.canStandAt = function(class,pos) return game:canStandAt(type(class)=='table' and class.id or class,pos) end
    api.hasCompatibleMovementType = function(class,pos)
        local movement=rules:class(type(class)=='table' and class.id or class).movementType
        local group=({walking='land',riding='land',wheels='land',airphibious='land',flying='air',hovering='air',sailing='water',river_sailing='water'})[movement]
        return movement=='amphibious' or (group~=nil and Util.contains(terrain(pos).movementGroupType,group))
    end
    api.isTerrainImpassableAt = function(pos) return game.geometry and game.geometry.impassable[Util.key(pos,game.width)]==true or false end
    api.isWater = function(pos) return Util.contains(terrain(pos).movementGroupType,'water') or Util.contains(terrain(pos).movementGroupType,'sea') end
    api.isGround = function(pos) return Util.contains(terrain(pos).movementGroupType,'land') end
    api.setTerrainType = function(pos,name)
        assert(game:inBounds(pos) and rules.raw.terrains[name]); game.terrain[Util.key(pos,game.width)]=name
        game.visibilityCache={}
    end
    api.getPlayerBlessings = function() return Util.copy(game.blessings) end
    api.registerPlayerBlessing = function(id,playerId) game.blessings[#game.blessings+1]={id=id,playerId=playerId} end
    api.getCurrentWeather = function() return game.weather end
    api.setWeather = function(weather,daysAhead) game:setWeather(weather,daysAhead) end
    api.getBiome = function() return game.biome end
    api.getNetworkVersion = function() return game.networkVersion end
    api.getNumPlayers = function() return #game.playerOrder end
    api.getNumberOfOpponents = function(id)
        local count=0
        for _, other in ipairs(game.playerOrder) do if not game.players[other].eliminated and game:enemies(id,other) then count=count+1 end end
        return count
    end
    api.isHuman = function(id) return game.players[id] and game.players[id].human == true or false end
    api.isConquestMode = function() return false end
    api.isLocalPlayer = function() return true end
    api.isExecutingScript = function() return game.executingScript == true end
    api.isPlayerVictorious = function(id) return game.players[id] and game.players[id].victorious == true or false end
    api.canPlayerSeeTile = function(id,pos) return game:visible(id,pos) end
    -- Native unit visibility is separate from fog tile visibility. Reference
    -- queries return true for ordinary map units on concealed tiles.
    api.canPlayerSeeUnit = function(id,unitId) local u=game.units[unitId]; return u~=nil and not u.inTransport end
    api.canCurrentlySeeTile = function(pos) return game:visible(game.currentPlayer,pos) end
    api.updateFogOfWar = function() if game.fog then game.fogRefreshPending=true end end
    api.canPlayerRecruit = function(id,class) return not player(id).eliminated and rules:class(class).isRecruitable end
    api.getWeaponDamage = function(weaponId, attackerId, defenderId)
        return game:weaponDamage(weaponId,unit(attackerId),unit(defenderId),false)
    end
    api.getWeaponDamageForceGround = function(weaponId, attackerId, defenderId)
        return game:weaponDamage(weaponId,unit(attackerId),unit(defenderId),true)
    end
    api.getKillRewardMultiplier = function() return game.killRewardMultiplier end
    api.setKillRewardMultiplier = function(value) game.killRewardMultiplier=value end
    api.getMapTriggers = function() return game.triggers end
    api.getMapVariables = function() error('Unsupported native map variable query') end
    api.getLocationIdsAt = function(posX,posY)
        local result={}
        for id, location in pairs(game.locations) do
            for _, pos in ipairs(location.positions or {}) do if pos.x==posX and pos.y==posY then result[#result+1]=id; break end end
        end
        table.sort(result); return result
    end
    api.getLocationById = function(id) return Util.copy(game.locations[id]) end
    api.getLocationByName = function(name)
        for _, location in pairs(game.locations) do if location.name==name then return Util.copy(location) end end
    end
    api.setLocation = function(id,area) assert(game.locations[id]).positions=Util.copy(area) end
    api.setMetaLocation = function(name,area) game.metaLocations[name]=Util.copy(area) end
    api.updateUnit = function(u) game:commit(u) end
    api.spawnUnit = function(owner,pos,class,spent,_,state,faction,skin,facing) return game:spawn(owner,pos,class,spent,state,faction,skin,facing) end
    api.removeUnit = function(id) game:remove(id) end
    api.startCombat = function(attacker,defender,path,solveType) game:resolveCombat(attacker,defender,path,solveType) end
    api.startCapture = function(attacker,defender,pos) game:resolveCapture(attacker,defender,pos) end
    api.doLuaDeathCheck = function() game:processDeaths() end
    api.unitAction = function(selectable,destinations,targets,verb,usesTurn,ignoreRange,ignoreSpeed,param)
        return game:requestAction(selectable,destinations,targets,verb,usesTurn,ignoreRange,ignoreSpeed,param)
    end
    api.giveVictory = function(id) game:giveVictory(id) end
    api.eliminate = function(id) game:eliminate(id) end
    api.setPlayerSkipStatus = function(id,skip) player(id).skip=skip end
    api.setPlayerCounter = function(id,value) game.playerCounters[id]=value end
    api.getPlayerCounter = function(id) return game.playerCounters[id] or 0 end
    api.getOrderId = function() return game.orderId end
    api.setMatchSeed = function(seed) game.seed=seed end
    api.isRNGEnabled = function() return game.rngEnabled end
    api.pseudoRandomFromString = function(value) return game:randomFromString(value) end
    local function selection() return assert(game.selection,'No active verb preparation') end
    api.selectTarget = function()
        local s=selection()
        s.target=s.choose('target',s.verb:getTargets(s.actor,s.endPos,s.param))
    end
    api.waitingForSelectedTarget = function() return false end
    api.getSelectedTarget = function() return selection().target end
    api.setSelectedTarget = function(pos) selection().target=pos end
    api.clearSelectedTarget = function() selection().target=nil end
    api.openItemPickMenu = function(_,items)
        selection().item=selection().choose('item',items)
    end
    api.itemPickMenuIsOpen = function() return false end
    api.popItemPickedClass = function() return selection().item end
    api.openRecruitMenu = function(player,_,_,_,classes,multiplier,unbannable,_,discount)
        local choices={}
        for _,class in ipairs(classes) do
            local cost=math.max(0,math.floor(rules:class(class).cost*multiplier+0.5)-(discount or 0))
            if (api.canPlayerRecruit(player,class) or Util.contains(unbannable,class)) and cost<=api.getMoney(player) then
                choices[#choices+1]=class
            end
        end
        selection().recruit=selection().choose('recruit',choices)
    end
    api.recruitMenuIsOpen = function() return false end
    api.popRecruitedUnitClass = function() return selection().recruit end
    api.openUnloadMenu = function(usedUnits)
        local s=selection()
        local choices={'wait'}
        for _,id in ipairs(s.actor.loadedUnits) do
            if not Util.contains(usedUnits,id) and s.verb:canExecuteWithAnyTarget(s.actor,s.endPos,tostring(id)) then
                choices[#choices+1]=id
            end
        end
        s.unload=s.choose('unload',choices)
        if type(s.unload)=='number' then s.param=tostring(s.unload) end
    end
    api.unloadMenuIsOpen = function() return false end
    api.getUnloadVerb = function()
        local choice=selection().unload
        return choice==nil and 'cancel' or choice=='wait' and 'wait' or 'unload'
    end
    api.getUnloadedUnitId = function() return tonumber(selection().unload) or -1 end
    api.loadInTransport = function(transportId,unitId)
        local t,u=unit(transportId),unit(unitId)
        t.loadedUnits[#t.loadedUnits+1]=unitId; u.inTransport=true; u.transportedBy=transportId
        u.pos={x=-100,y=-100,facing=0}; game:reindex()
    end
    api.unloadFromTransport = function(transportId,unitId,pos)
        local t,u=unit(transportId),unit(unitId)
        for i,id in ipairs(t.loadedUnits) do if id==unitId then table.remove(t.loadedUnits,i); break end end
        u.inTransport=false; u.transportedBy=-1; u.pos=Util.position(pos); game:reindex()
    end
    api.getAllUnitIds = api.getAllUnits
    api.areIntroEventsSkippable = function() return false end
    -- Presentation and analytics are outside the observable tactical state.
    local inert = {'playMapSound','playPositionlessSound','spawnMapAnimation','spawnPaletteSwappedMapAnimation',
        'playUnitAnimation','playUnitAnimationOnce','playUnitDeathAnimation','playItemAnimationOnce','trackCameraTo',
        'lockTrackCamera','unlockTrackCamera','setFacingOverride','unsetFacingOverride',
        'playGrooveEffect','setIsUsingGroove','setIsUsingItem','playPositionlessCutsceneSFX','playCutsceneSFX',
        'displayBuffVisualEffect','displayBuffVisualEffectAtPosition','clearBuffVisualEffect','setBuffVisualEffectsOwner',
        'playBuffVisualEffectSequence','playBuffVisualEffectSequenceOnce','refreshObstacles','notifyEvent',
        'logAnalyticsAction','reportUnitRecruited','reportItemPurchased','unlockAchievement','clearDisplayTargets',
        'displayTarget','showMovementArrow','hideMovementArrow','setVisibleOverride','unsetVisibleOverride',
        'setShadowVisible','unsetShadowVisible','screenshake','showMessage','showMapUI','setThreatMap',
        'moveUnitToOverride','deleteUnitEffect','deleteUnitEffectByAnimation'}
    for _, name in ipairs(inert) do api[name]=function() end end
    api.playGrooveCutscene=function()
        if game.scriptEntry then game.scriptEntry.cinematic=true end
    end
    -- Animation effects have their own handles. The installed scripts commit
    -- displacement to the actual unit position with updateUnit or post-update.
    local nextEffectId=1
    api.spawnUnitEffect=function()
        local id=nextEffectId
        nextEffectId=nextEffectId+1
        return id
    end
    api.isCameraTracking = function() return false end
    api.isLuaMoving = function() return false end
    return setmetatable(api,{__index=function(_,name) error('Unimplemented native gameplay API: ' .. name,2) end})
end

return create
