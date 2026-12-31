-- [KentuckyExpress] Fuel-burning lanterns warm the people around them.
--
-- A lit hurricane lantern (all metals) or propane lantern is a small heat source while it is
--   * held in either hand,
--   * hung on a belt slot (vanilla has no slot for lanterns, added below), or
--   * standing on the ground (KentuckyExpress_LanternGround.lua, vanilla always puts it out).
-- The strength is the same in all three cases. Electric lanterns give no heat.
--
-- Strength: a small campfire. The lantern's own square is held at a fixed, sandbox-set
-- temperature below freezing (hurricane -15 C, propane -10 C by default) however cold it is
-- outside, and the squares next to it sit halfway to the surrounding air. Staying below 0 C
-- is deliberate: vanilla only takes health away while the air is below 0 C, so a lantern
-- slows the cold down but never replaces warm clothing.
-- Vanilla only uses a heat source that is warmer than the air and never adds them up, so a
-- lantern cannot cool a warm room and lanterns do not stack.
--
-- Runs on every side: body temperature is simulated by the server (or SP), while the client
-- copy only keeps the thermometer in agreement. IsoHeatSource cannot be moved, so the source
-- is replaced whenever its carrier changes square, and dropped as soon as nobody needs it
-- (the server never cleans up heat sources by itself).

require "TimedActions/ISBaseTimedAction"

KELantern = KELantern or {}

local LOG = "[KE][Lantern] "
local PROPANE = "Base.Lantern_Propane"
local COMFORT = 22          -- C, the temperature vanilla insulation pulls towards
local HEAT_RADIUS = 2       -- squares: full on the lantern's square, half next to it
local GROUND_SCAN_MS = 250    -- ground lanterns do not move, carried ones are followed every tick

KELantern.MOD_DATA = "KELanternGround"

function KELantern.side()
    return isServer() and "server" or (isClient() and "client" or "sp")
end

function KELantern.log(text)
    print(LOG .. KELantern.side() .. " " .. text)
end

-- Items -----------------------------------------------------------------------------------

function KELantern.isPropane(item)
    return item:getFullType() == PROPANE
end

function KELantern.isLantern(item)
    return KELantern.isPropane(item) or item:hasTag(ItemTag.LIT_LANTERN) or item:hasTag(ItemTag.UNLIT_LANTERN)
end

-- Lit while carried. The ground state is kept in the mod data table instead.
function KELantern.isLit(item)
    return (KELantern.isPropane(item) or item:hasTag(ItemTag.LIT_LANTERN)) and item:isEmittingLight()
end

function KELantern.findOnGround(id, x, y, z)
    local square = getSquare(x, y, z)
    if not square then return nil, nil end
    local objects = square:getWorldObjects()
    for i = 0, objects:size() - 1 do
        local object = objects:get(i)
        local item = object:getItem()
        if item and item:getID() == id and KELantern.isLantern(item) then
            return item, object
        end
    end
    return nil, nil
end

function KELantern.groundTable()
    return ModData.getOrCreate(KELantern.MOD_DATA)
end

function KELantern.isGroundLit(id)
    return KELantern.groundTable()[tostring(id)] ~= nil
end

local function isUsableFire(item)
    return item:hasTag(ItemTag.START_FIRE) and (not item:IsDrainable() or item:getCurrentUses() > 0)
end

function KELantern.findFire(character)
    return character:getInventory():getFirstEvalRecurse(isUsableFire)
end

-- Heat ------------------------------------------------------------------------------------

local function clamp(value, low, high)
    return math.max(low, math.min(high, value))
end

-- Temperature on the lantern's own square. The options count degrees below zero.
local function centerTemperature(propane)
    local options = SandboxVars.KELantern
    return -(propane and options.PropaneBelowZero or options.HurricaneBelowZero)
end

-- Same steps as ClimateManager.getAirTemperatureForSquare, without the heat sources. Reading
-- the vanilla value instead would feed the lantern's own output back into itself.
local function surroundingAir(square, indoors)
    local climate = getClimateManager()
    local air = climate:getTemperature()
    if not indoors then
        return Temperature.WindchillCelsiusKph(air, climate:getWindspeedKph())
    end
    if getWorld():isHydroPowerOn() or air >= COMFORT then return COMFORT end
    local gap = COMFORT - air
    if square:getZ() >= 1 then gap = gap * 0.85 end
    return air + gap * (0.4 + 0.2 * clamp(climate:getDayLightStrength(), 0, 1))
end

-- Returns the IsoHeatSource temperature, or nil when there is nothing to warm up.
-- IsoCell adds clamp(air - 30) to a source's temperature, so that is taken out here.
local function sourceTemperature(square, propane)
    local target = centerTemperature(propane)
    local indoors = square:isInARoom()
    local air = surroundingAir(square, indoors)
    if air >= target then return nil end
    local correction = indoors and clamp(air - 30, -7, 7) or clamp(air - 30, -15, 5)
    return math.floor(target - correction + 0.5), air, target
end

local carriedSources = {}   -- [key] = { heat, square, temperature }
local groundSources = {}

local function removeSource(sources, key)
    local source = sources[key]
    if not source then return end
    getCell():removeHeatSource(source.heat)
    sources[key] = nil
end

local function updateSource(sources, key, square, propane)
    local temperature, air, target = sourceTemperature(square, propane)
    if not temperature then return false end
    local source = sources[key]
    if source and source.square == square then
        if source.temperature ~= temperature then
            source.heat:setTemperature(temperature)
            source.temperature = temperature
        end
        return true
    end
    if not source then
        KELantern.log("heat on key=" .. key .. " propane=" .. tostring(propane)
            .. " pos=" .. square:getX() .. "," .. square:getY() .. "," .. square:getZ()
            .. " air=" .. tostring(air) .. " target=" .. tostring(target))
    end
    removeSource(sources, key)
    local heat = IsoHeatSource.new(square:getX(), square:getY(), square:getZ(), HEAT_RADIUS, temperature)
    getCell():addHeatSource(heat)
    sources[key] = { heat = heat, square = square, temperature = temperature }
    return true
end

-- The strongest lit lantern a character carries: true = propane, false = hurricane, nil = none.
local function carriedLantern(character)
    local found = nil
    local function check(item)
        if item and KELantern.isLit(item) then
            local propane = KELantern.isPropane(item)
            if found == nil or centerTemperature(propane) > centerTemperature(found) then found = propane end
        end
    end
    check(character:getPrimaryHandItem())
    check(character:getSecondaryHandItem())
    local attached = character:getAttachedItems()
    for i = 0, attached:size() - 1 do
        check(attached:getItemByIndex(i))
    end
    return found
end

local function forEachPlayer(callback)
    if isServer() or isClient() then
        local players = getOnlinePlayers()
        if not players then return end
        for i = 0, players:size() - 1 do
            local player = players:get(i)
            callback(player, "player" .. tostring(player:getOnlineID()))
        end
    else
        for i = 0, getNumActivePlayers() - 1 do
            local player = getSpecificPlayer(i)
            if player then callback(player, "player" .. tostring(i)) end
        end
    end
end

local function dropStale(sources, wanted)
    local stale = {}
    for key, _ in pairs(sources) do
        if not wanted[key] then table.insert(stale, key) end
    end
    for _, key in ipairs(stale) do
        removeSource(sources, key)
        KELantern.log("heat off key=" .. key)
    end
end

-- Every tick: a source left on the previous square only gives half of its warmth, which in this
-- climate means tens of degrees less for somebody who is walking.
local function updateCarried()
    local wanted = {}
    forEachPlayer(function(player, key)
        if player:isDead() then return end
        local square = player:getCurrentSquare()
        if not square then return end
        local propane = carriedLantern(player)
        if propane ~= nil and updateSource(carriedSources, key, square, propane) then wanted[key] = true end
    end)
    dropStale(carriedSources, wanted)
end

local function updateGround()
    local wanted = {}
    for id, entry in pairs(KELantern.groundTable()) do
        local square = getSquare(entry.x, entry.y, entry.z)
        local key = "ground" .. id
        if square and updateSource(groundSources, key, square, entry.propane == true) then wanted[key] = true end
    end
    dropStale(groundSources, wanted)
end

local nextGroundScan = 0

local function updateHeat()
    updateCarried()
    local now = getTimestampMs()
    if now < nextGroundScan then return end
    nextGroundScan = now + GROUND_SCAN_MS
    updateGround()
end

Events.OnTick.Add(updateHeat)

-- Belt slots ------------------------------------------------------------------------------

-- Lanterns have their own attachment type, so only the two belt slots take them (added to the
-- slot definitions in KentuckyExpress_LanternClient.lua) and not the webbing slots on the chest.
-- They hang from the body points that vanilla uses for a walkie-talkie on the belt.
KELantern.ATTACHMENT_TYPE = "KELantern"

-- Lantern and walkie-talkie models share the same axes (origin at the base, +Y up), so the
-- lantern only has to be lowered to hang by its handle and pushed clear of the body.
-- The lantern hangs on the back of the hip (placed by hand in the attachment viewer). Both sides
-- mirror each other on the body. The numbers differ because the vanilla body points themselves
-- are not symmetrical: change both together.
local HANG_POINTS = {
    { name = "walkie_belt_left", offset = { -0.0429, -0.1003, 0.1262 }, rotate = { -16.82, 17.80, -1.85 } },
    { name = "walkie_belt_right", offset = { 0.0016, -0.1187, -0.1183 }, rotate = { -169.55, 39.56, 177.73 } },
}
local METALS = { "", "_Copper", "_Forged", "_Gold", "_Silver" }

local function allowAttach(fullType)
    local item = getScriptManager():getItem(fullType)
    if not item then
        KELantern.log("ERROR item script missing: " .. fullType)
        return
    end
    item:DoParam("AttachmentType = " .. KELantern.ATTACHMENT_TYPE)
end

local function addHangPoints(modelName)
    local model = getScriptManager():getModelScript(modelName)
    if not model then
        KELantern.log("ERROR model script missing: " .. modelName)
        return
    end
    for _, point in ipairs(HANG_POINTS) do
        if not model:getAttachmentById(point.name) then
            local attachment = ModelAttachment.new(point.name)
            attachment:getOffset():set(point.offset[1], point.offset[2], point.offset[3])
            attachment:getRotate():set(point.rotate[1], point.rotate[2], point.rotate[3])
            model:addAttachment(attachment)
        end
    end
end

local function setupBelt()
    allowAttach(PROPANE)
    addHangPoints("Base.Lantern_Propane_HandleUp")
    addHangPoints("Base.Lantern_Propane_HandleUpOn")
    for _, metal in ipairs(METALS) do
        allowAttach("Base.Lantern_Hurricane" .. metal)
        allowAttach("Base.Lantern_Hurricane" .. metal .. "Lit")
        addHangPoints("Base.Lantern_Hurricane" .. metal .. "_HandleUp")
        addHangPoints("Base.Lantern_Hurricane" .. metal .. "_HandleUpOn")
    end
    KELantern.log("belt attachment ready")
end

Events.OnGameBoot.Add(setupBelt)

-- Timed actions ---------------------------------------------------------------------------
-- MP rebuilds these on the server from the constructor's parameter names, so they only carry
-- plain values, and complete() (server / SP only) does the work.

local function startLowAnim(action)
    action:setActionAnim("Loot")
    action.character:SetVariable("LootPosition", "Low")
    action:setOverrideHandModels(nil, nil)
end

KELanternPlaceLitAction = ISBaseTimedAction:derive("KELanternPlaceLitAction")

function KELanternPlaceLitAction:isValid()
    if isServer() then return true end
    local item = self.character:getInventory():getItemWithID(self.itemId)
    local current = self.character:getCurrentSquare()
    local square = getSquare(self.x, self.y, self.z)
    if not item or not current or not square or self.character:getVehicle() then return false end
    if square ~= current and (not square:isAdjacentTo(current) or square:isBlockedTo(current)) then return false end
    return square:getTotalWeightOfItemsOnFloor() + item:getUnequippedWeight() <= 50
end

function KELanternPlaceLitAction:start()
    startLowAnim(self)
end

function KELanternPlaceLitAction:perform()
    -- Attached items are replicated by their owner's client, as in vanilla dropItem.
    if self.lantern then
        self.character:removeAttachedItem(self.lantern)
        self.lantern:setAttachedSlot(-1)
        self.lantern:setAttachedSlotType(nil)
        self.lantern:setAttachedToModel(nil)
    end
    ISInventoryPage.renderDirty = true
    ISBaseTimedAction.perform(self)
end

function KELanternPlaceLitAction:complete()
    return KELantern.placeLit(self.character, self.itemId, self.x, self.y, self.z,
        self.xoffset, self.yoffset, self.zoffset, self.rotation)
end

function KELanternPlaceLitAction:getDuration()
    if self.character:isTimedActionInstant() then return 1 end
    return 20
end

function KELanternPlaceLitAction:new(character, itemId, x, y, z, xoffset, yoffset, zoffset, rotation)
    local o = ISBaseTimedAction.new(self, character)
    o.itemId = itemId
    o.x = x
    o.y = y
    o.z = z
    o.xoffset = xoffset
    o.yoffset = yoffset
    o.zoffset = zoffset
    o.rotation = rotation
    o.lantern = character:getInventory():getItemWithID(itemId)
    o.stopOnWalk = true
    o.stopOnRun = true
    o.maxTime = o:getDuration()
    return o
end

KELanternToggleGroundAction = ISBaseTimedAction:derive("KELanternToggleGroundAction")

function KELanternToggleGroundAction:isValid()
    if isServer() then return true end
    return KELantern.findOnGround(self.itemId, self.x, self.y, self.z) ~= nil
end

function KELanternToggleGroundAction:start()
    startLowAnim(self)
end

function KELanternToggleGroundAction:perform()
    ISBaseTimedAction.perform(self)
end

function KELanternToggleGroundAction:complete()
    return KELantern.setGroundLit(self.character, self.itemId, self.x, self.y, self.z, self.light)
end

function KELanternToggleGroundAction:getDuration()
    if self.character:isTimedActionInstant() then return 1 end
    return 40
end

function KELanternToggleGroundAction:new(character, itemId, x, y, z, light)
    local o = ISBaseTimedAction.new(self, character)
    o.itemId = itemId
    o.x = x
    o.y = y
    o.z = z
    o.light = light
    o.stopOnWalk = true
    o.stopOnRun = true
    o.maxTime = o:getDuration()
    return o
end
