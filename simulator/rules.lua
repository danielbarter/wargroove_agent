local Util = require 'simulator.util'
local Json = require 'simulator.json'
local Rules = {}
Rules.__index = Rules
local classFields={'id','aliasId','canAttack','canBeActivated','canBeCaptured','canReinforce','cost','critConditionId',
    'inAir','inWater','isAttackable','isCommander','isDamagingParentUnit','isRecruitable','isStructure','loadCapacity',
    'maxGroove','maxHealth','moveRange','movementType','passiveMultiplier','recruitingCostMultiplier','reinforceMultiplier',
    'resourceCost','tags','transportTags','verbCostMultiplier','weaponIds'}
local weaponFields={'id','blockedByEnemies','canAttackAir','canAttackSubmerged','canCounterAttack','canMoveAndAttack',
    'directionality','horizontalAndVerticalExtraWidth','horizontalAndVerticalOnly','maxRange','minRange','terrainExclusion','unitIdWhenAttacking'}

local function selectFields(value,fields)
    local result={}
    for _,field in ipairs(fields) do result[field]=Util.copy(value[field]) end
    return result
end

-- The exported fields are gameplay parameters from the local installation.
-- Runtime-specific fields can be calibrated directly from captured class tables.
function Rules.load(directory)
    local raw = assert(loadfile(directory .. '/rules.lua', 't', {}))()
    local rules=setmetatable({raw=raw, directory=directory, observedClasses={}, observedWeapons={}, classCache={}, weaponCache={}, damageCache={},catalog=nil}, Rules)
    local file=io.open(directory..'/catalog.json','r')
    if file then
        rules.catalog=Json.decode(file:read('*a')); file:close()
        assert(rules.catalog.build==raw.build,'Native catalog and rule bundle have different game builds')
        for _,class in pairs(rules.catalog.classes) do rules:observe(class) end
    end
    return rules
end

function Rules:class(id)
    if self.classCache[id] then return self.classCache[id] end
    local raw = assert(self.raw.classes[id], 'Unknown unit class: ' .. tostring(id))
    local class = Util.copy(raw)
    class.weaponIds = {}
    class.weapons = nil
    for _, ref in ipairs(raw.weapons or {}) do
        class.weaponIds[#class.weaponIds+1] = type(ref) == 'table' and ref.id or ref
    end
    class.movementType = raw.movement or 'walking'
    class.moveRange = raw.moveRange or 0
    class.maxHealth = raw.maxHealth or 100
    class.resourceCost = raw.resourceCost or 1
    class.cost = raw.cost or 100
    class.tags = raw.tags or {}
    class.aliasId = raw.aliasId or ''
    class.critConditionId = raw.critConditionId or ''
    class.passiveMultiplier = string.unpack('f', string.pack('f',raw.passiveMultiplier or 1))
    class.isCommander = raw.isCommander == true
    class.isStructure = raw.isStructure == true
    class.isHQ = raw.isHQ == true
    class.isAttackable = raw.isAttackable ~= false
    class.isRecruitable = raw.isRecruitable ~= false and not class.isCommander
    class.canAttack = raw.canAttack ~= false
    class.canBeActivated = raw.canBeActivated == true
    class.canReinforce = raw.canReinforce == true
    class.canBeCaptured = raw.canBeCaptured == true
    class.canBeReinforced = raw.canBeReinforced ~= false and not class.isStructure
    class.recruitingCostMultiplier = raw.recruitingCostMultiplier or 1
    class.reinforceMultiplier = raw.reinforceMultiplier or 1
    class.inAir = class.movementType == 'flying' or (class.movementType=='hovering' and Util.contains(class.tags,'type.air'))
    class.inWater = Util.contains(class.tags, 'type.water') or class.movementType == 'sailing' or class.movementType == 'river_sailing'
    class.isDamagingParentUnit = raw.isDamagingParentUnit == true or raw.damageParentUnit == true
    class.transportTags = raw.transportTags or {}
    class.loadCapacity = raw.loadCapacity or 0
    class.verbCostMultiplier = raw.verbCostMultiplier or 1
    local groove = self:groove(raw.grooveId)
    class.maxGroove = raw.maxGroove or (groove and groove.grooveCost[2]) or 0
    for key, value in pairs(self.observedClasses[id] or {}) do
        if key ~= 'weapons' then class[key] = Util.copy(value) end
    end
    self.classCache[id] = class
    return class
end

function Rules:weapon(id, classId)
    local key = classId .. '/' .. id
    if self.weaponCache[key] then return self.weaponCache[key] end
    local raw = assert(self.raw.weapons[id], 'Unknown weapon: ' .. tostring(id))
    local weapon = Util.copy(raw)
    for _, ref in ipairs(self.raw.classes[classId].weapons or {}) do
        if type(ref) == 'table' and ref.id == id then
            for key, value in pairs(ref) do weapon[key] = Util.copy(value) end
        end
    end
    weapon.minRange = weapon.rangeMin or 1
    weapon.maxRange = weapon.rangeMax or 1
    weapon.canMoveAndAttack = weapon.canMoveAndAttack == true
    weapon.canCounterAttack = weapon.canCounterAttack ~= false
    weapon.directionality = weapon.directionality or 'omni'
    weapon.horizontalAndVerticalOnly = weapon.horizontalAndVerticalOnly == true
    weapon.horizontalAndVerticalExtraWidth = weapon.horizontalAndVerticalExtraWidth or 0
    weapon.blockedByEnemies = weapon.blockedByEnemies == true
    weapon.terrainExclusion = weapon.terrainExclusion or {}
    weapon.unitIdWhenAttacking = weapon.unitIdWhenAttacking or ''
    weapon.canAttackAir = (weapon.baseDamage or {}).air ~= nil
    weapon.canAttackSubmerged = weapon.canAttackSubmerged == true
    for key, value in pairs(self.observedWeapons[classId .. '/' .. id] or {}) do weapon[key] = Util.copy(value) end
    self.weaponCache[key] = weapon
    return weapon
end

function Rules:modifiedClass(id,modifiers)
    local base=self:class(id)
    if not modifiers or #modifiers==0 then return base end
    local class=Util.copy(base)
    class.verbs=class.verbs or {}
    class.verbsToRemove={}
    for _,modifierId in ipairs(modifiers) do
        local modifier=assert((self.raw.modifiers or {})[modifierId],'Unknown unit class modifier '..modifierId)
        for _,field in ipairs({'moveRange','sightRange','regeneration','income','damageMultiplier','passiveMultiplier',
            'recruitingCostMultiplier','verbCostMultiplier','reinforceMultiplier','rangedDamageMultiplier'}) do
            if modifier[field] then
                local default=(field:match('Multiplier$') and 1 or 0)
                class[field]=(class[field] or default)+modifier[field]
            end
        end
        for _,field in ipairs({'canAttack','critConditionId','ignoresTerrain','conquestRegenerationException'}) do
            if modifier[field]~=nil then class[field]=modifier[field] end
        end
        for _,verb in ipairs(modifier.verbsToRemove or {}) do
            class.verbsToRemove[#class.verbsToRemove+1]=verb
        end
        for _,verb in ipairs(modifier.verbs or {}) do
            if not Util.contains(class.verbs,verb) then class.verbs[#class.verbs+1]=verb end
        end
    end
    class.moveRange=math.max(0,class.moveRange)
    return class
end

function Rules:modifiedWeapon(id,classId,modifiers)
    local base=self:weapon(id,classId)
    if not modifiers or #modifiers==0 then return base end
    local weapon=Util.copy(base)
    weapon.baseDamage=weapon.baseDamage or {}
    weapon.tagDamage={}
    for _,modifierId in ipairs(modifiers) do
        local modifier=assert((self.raw.modifiers or {})[modifierId],'Unknown unit class modifier '..modifierId)
        weapon.minRange=weapon.minRange+(modifier.rangeMin or 0)
        weapon.maxRange=weapon.maxRange+(modifier.rangeMax or 0)
        for _,field in ipairs({'canMoveAndAttack','canCounterAttack','canAttackAir'}) do
            if modifier[field]~=nil then weapon[field]=modifier[field] end
        end
        for _,field in ipairs({'baseDamage','tagDamage'}) do
            for domain,amount in pairs(modifier[field] or {}) do
                weapon[field][domain]=(weapon[field][domain] or 0)+amount
            end
        end
    end
    return weapon
end

function Rules:nativeClass(id,modifiers)
    return selectFields(self:modifiedClass(id,modifiers),classFields)
end

function Rules:nativeWeapon(id,classId,modifiers)
    return selectFields(self:modifiedWeapon(id,classId,modifiers),weaponFields)
end

function Rules:groove(id)
    local raw = self.raw.grooves[id]
    if not raw then return nil end
    local native=self.catalog and self.catalog.grooves[id]
    local costs=native and Util.copy(native.grooveCost) or {raw.grooveCostTier1,raw.grooveCostTier2 or raw.grooveCostTier1*2}
    return {id=id, grooveCost=costs, maxCharge=native and native.maxCharge or costs[2],verb=Util.copy(raw.verb)}
end

function Rules:item(id)
    local raw=(self.raw.items or {})[id]
    if not raw then return nil end
    if self.catalog and self.catalog.items then
        local actual=self.catalog.items[id]
        if not actual then return nil end
        local item=Util.copy(raw)
        item.cost=actual.cost
        item.crystalCost=actual.crystalCost
        return item
    end
    return raw
end

function Rules:recruits(classId)
    local tags = self.raw.classes[classId].recruitTags or {}
    local result = {}
    for _, id in ipairs(Util.sortedKeys(self.raw.classes)) do
        local class = self:class(id)
        if class.isRecruitable then
            for _, tag in ipairs(tags) do
                if Util.contains(class.tags, tag) then result[#result+1] = id; break end
            end
        end
    end
    return result
end

function Rules:observe(class)
    local id = class.id
    if not self.raw.classes[id] then error('Captured unknown class ' .. tostring(id)) end
    self.observedClasses[id] = Util.copy(class)
    self.classCache[id] = nil
    self.weaponCache = {}
    self.damageCache = {}
    for _, weapon in ipairs(class.weapons or {}) do self.observedWeapons[id .. '/' .. weapon.id] = Util.copy(weapon) end
end

-- Resolve damage from the matrix and the weapon's target-domain multiplier.
-- A native observation overrides the inferred result when available.
function Rules:damage(weaponId, attackerClass, defenderClass, forceGround, attackerModifiers, defenderModifiers)
    local key = weaponId .. '/' .. attackerClass .. '/' .. defenderClass .. '/' .. tostring(forceGround)
    local modified=(attackerModifiers and #attackerModifiers>0) or (defenderModifiers and #defenderModifiers>0)
    if not modified and self.damageCache[key] ~= nil then return self.damageCache[key] end
    local weapon = self:modifiedWeapon(weaponId, attackerClass,attackerModifiers)
    local attacker = self:modifiedClass(attackerClass,attackerModifiers)
    local defender = self:modifiedClass(defenderClass,defenderModifiers)
    local row = self.raw.damage[weapon.tagDamageOverwrite or attacker.aliasId]
        or self.raw.damage[attackerClass]
    if not row then
        for _, tag in ipairs(attacker.tags) do
            if self.raw.damage[tag] then row = self.raw.damage[tag]; break end
        end
    end
    if not row then return 0 end
    local value = row[defenderClass]
    if value == nil then
        for _, tag in ipairs(defender.tags) do
            if row[tag] ~= nil then value = row[tag]; break end
        end
    end
    local domain = defender.isStructure and 'buildings' or (defender.inAir and not forceGround and 'air' or (defender.inWater and 'water' or 'land'))
    local damageBonus=0
    for _,tag in ipairs(defender.tags) do
        if weapon.tagDamage and weapon.tagDamage[tag] then damageBonus=damageBonus+weapon.tagDamage[tag] end
    end
    local result = math.max(0,(value or 1)+damageBonus) * math.max(0,((weapon.baseDamage or {})[domain] or 0)) * math.max(0,defender.damageMultiplier or 1)
    if weapon.maxRange>1 then result=result*math.max(0,defender.rangedDamageMultiplier or 1) end
    -- The native query exposes a single-precision damage multiplier.
    result = string.unpack('f', string.pack('f', result))
    if not modified then self.damageCache[key] = result end
    return result
end

return Rules
