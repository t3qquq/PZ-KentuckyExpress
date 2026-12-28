-- [KentuckyExpress] Lantern menus and the light of lanterns burning on the ground.

if isServer() then return end

require "KentuckyExpress_LanternHeat"
require "Hotbar/ISHotbarAttachDefinition"
require "TimedActions/ISDropWorldItemAction"
require "ISUI/ISInventoryPaneContextMenu"
require "ISUI/ISWorldObjectContextMenu"

local LIGHT_RADIUS = 8
local LIGHT_R, LIGHT_G, LIGHT_B = 0.9, 0.7, 0.4
local LIGHT_MS = 500

-- Belt slots --------------------------------------------------------------------------------

local BELT_LOCATIONS = { SmallBeltLeft = "Walkie Belt Left", SmallBeltRight = "Walkie Belt Right" }

local function allowOnBelt()
    local count = 0
    for _, slot in ipairs(ISHotbarAttachDefinition) do
        local location = BELT_LOCATIONS[slot.type]
        if location then
            slot.attachments[KELantern.ATTACHMENT_TYPE] = location
            count = count + 1
        end
    end
    KELantern.log("belt slots accepting lanterns: " .. count)
end

allowOnBelt()

-- Putting a lit lantern on the ground keeps it burning ---------------------------------------
-- Only the light / put out options change the state, however the lantern gets there:
--   * "drop", dragging it out of the window or onto the floor container all call dropItem,
--   * "put in container" with the floor selected calls onPutItems,
--   * "place item" queues an ISDropWorldItemAction for the chosen spot.

local function canPlaceLit(character, item)
    return KELantern.isLit(item) and item:getContainer() == character:getInventory()
        and not character:getVehicle() and not getCore():isTutorial()
end

local vanillaDropItem = ISInventoryPaneContextMenu.dropItem
ISInventoryPaneContextMenu.dropItem = function(item, player)
    local character = getSpecificPlayer(player)
    local square = character:getCurrentSquare()
    if square and canPlaceLit(character, item) then
        ISTimedActionQueue.add(KELanternPlaceLitAction:new(character, item:getID(),
            square:getX(), square:getY(), square:getZ(),
            0.5, 0.5, square:getApparentZ(0.5, 0.5) - square:getZ(), 0))
        return
    end
    vanillaDropItem(item, player)
end

local vanillaPutItems = ISInventoryPaneContextMenu.onPutItems
ISInventoryPaneContextMenu.onPutItems = function(items, player)
    if getPlayerLoot(player).inventory:getType() ~= "floor" then
        vanillaPutItems(items, player)
        return
    end
    local character = getSpecificPlayer(player)
    local others = {}
    for _, item in ipairs(ISInventoryPane.getActualItems(items)) do
        if not item:isFavorite() and canPlaceLit(character, item) then
            ISInventoryPaneContextMenu.dropItem(item, player)
        else
            table.insert(others, item)
        end
    end
    vanillaPutItems(others, player)
end

-- MP reads the parameter names of new() to rebuild an action on the server: keep the vanilla ones.
local vanillaDropWorldNew = ISDropWorldItemAction.new
function ISDropWorldItemAction:new(character, item, sq, xoffset, yoffset, zoffset, rotation, isMultiple)
    if canPlaceLit(character, item) then
        return KELanternPlaceLitAction:new(character, item:getID(), sq:getX(), sq:getY(), sq:getZ(),
            xoffset, yoffset, zoffset, rotation)
    end
    return vanillaDropWorldNew(self, character, item, sq, xoffset, yoffset, zoffset, rotation, isMultiple)
end

-- Lighting / putting out a lantern on the ground --------------------------------------------

local function onToggle(character, item, light)
    local object = item:getWorldItem()
    local square = object and object:getSquare()
    if square and luautils.walkAdj(character, square) then
        ISTimedActionQueue.add(KELanternToggleGroundAction:new(
            character, item:getID(), square:getX(), square:getY(), square:getZ(), light))
    end
end

local function disable(option, textKey)
    option.notAvailable = true
    option.onSelect = nil
    local tooltip = ISToolTip:new()
    tooltip:initialise()
    tooltip.description = getText(textKey)
    option.toolTip = tooltip
end

local function addToggleOption(context, character, item)
    if KELantern.isGroundLit(item:getID()) then
        context:addOption(getText("ContextMenu_KELantern_Extinguish"), character, onToggle, item, false)
        return
    end
    local option = context:addOption(getText("ContextMenu_KELantern_Light"), character, onToggle, item, true)
    if item:getCurrentUses() <= 0 then
        disable(option, "ContextMenu_KELantern_NoFuel")
    elseif not KELantern.isPropane(item) and not KELantern.findFire(character) then
        disable(option, "ContextMenu_KELantern_NoFire")
    end
end

local function onWorldMenu(player, context, worldobjects, test)
    local seen, lanterns = {}, {}
    for _, object in ipairs(worldobjects) do
        local square = object:getSquare()
        if square and not seen[square] then
            seen[square] = true
            local items = square:getWorldObjects()
            for i = 0, items:size() - 1 do
                local item = items:get(i):getItem()
                if item and KELantern.isLantern(item) then table.insert(lanterns, item) end
            end
        end
    end
    if #lanterns == 0 then return end
    if test then return ISWorldObjectContextMenu.setTest() end
    local character = getSpecificPlayer(player)
    if character:getVehicle() then return end
    for _, item in ipairs(lanterns) do addToggleOption(context, character, item) end
end

local function onInventoryMenu(player, context, items)
    local actual = ISInventoryPane.getActualItems(items)
    if #actual ~= 1 then return end
    local item = actual[1]
    local character = getSpecificPlayer(player)
    if item:getWorldItem() and KELantern.isLantern(item) and not character:getVehicle() then
        addToggleOption(context, character, item)
    end
end

Events.OnFillWorldObjectContextMenu.Add(onWorldMenu)
Events.OnFillInventoryObjectContextMenu.Add(onInventoryMenu)

-- Light -------------------------------------------------------------------------------------

local lights = {}       -- [key] = { light, square }
local nextLight = 0

local function updateLights()
    local now = getTimestampMs()
    if now < nextLight then return end
    nextLight = now + LIGHT_MS

    local ground = KELantern.groundTable()
    local stale = {}
    for key, shown in pairs(lights) do
        local entry = ground[key]
        if not entry or getSquare(entry.x, entry.y, entry.z) ~= shown.square then table.insert(stale, key) end
    end
    for _, key in ipairs(stale) do
        getCell():removeLamppost(lights[key].light)
        lights[key] = nil
    end
    for key, entry in pairs(ground) do
        local square = not lights[key] and getSquare(entry.x, entry.y, entry.z)
        if square then
            local light = IsoLightSource.new(entry.x, entry.y, entry.z, LIGHT_R, LIGHT_G, LIGHT_B, LIGHT_RADIUS)
            getCell():addLamppost(light)
            lights[key] = { light = light, square = square }
        end
    end
end

Events.OnTick.Add(updateLights)

-- Server state ------------------------------------------------------------------------------

local function onReceive(key, data)
    if key ~= KELantern.MOD_DATA then return end
    ModData.add(key, data or {})
end

local function requestState()
    if isClient() then ModData.request(KELantern.MOD_DATA) end
end

Events.OnReceiveGlobalModData.Add(onReceive)
Events.OnGameStart.Add(requestState)
