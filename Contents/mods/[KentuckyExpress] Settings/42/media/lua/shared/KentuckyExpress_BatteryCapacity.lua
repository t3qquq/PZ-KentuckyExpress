-- [KentuckyExpress] Battery capacity multiplier (sandbox KEBattery.CapacityMultiplier).
--
-- Replaces the drain-observer approach of Battery Drain Multiplier (Workshop 3718216106).
-- Vanilla drains a battery device one "use" at a time and one use is the item's UseDelta:
--   flashlights / gun light : one use every 10 game minutes while in hand OR attached
--                             (belt, webbing) - DrainableComboItem.update / WeaponPart
--   radios / walkie-talkies : DeviceData power -= UseDelta / 60 per game minute
-- Dividing the script UseDelta by the multiplier gives the device more uses for the same
-- battery, so every drain path lasts N times longer with no per-frame correction.
-- Battery insert/remove copies the charge as a fraction, so batteries move between
-- devices without gaining or losing charge.
--
-- Runs on every side (SP, dedicated server, MP client) at OnLoadedTileDefinitions: sandbox
-- values are loaded by then (server/SP load map_sand.bin, MP clients receive them while
-- connecting) and no inventory item has been loaded yet. Both sides get the same UseDelta,
-- so the ItemStats sync between client and server stays consistent.
--
-- Notes:
--   * Inventory items do not save UseDelta (only the integer use count), so changing the
--     multiplier on an existing save rescales the shown charge of existing devices once.
--   * Radios save their own DeviceData UseDelta, so radios that already exist in a save keep
--     their old drain rate; radios created after the change use the new one.
--   * Car batteries are vehicle parts and are not touched.

local LOG = "[KE][BatteryCapacity] "

-- fullName -> original script UseDelta, so a second run (soft reset) never compounds.
local originalUseDelta = {}

local function getMultiplier()
    local settings = SandboxVars and SandboxVars.KEBattery
    local multiplier = settings and tonumber(settings.CapacityMultiplier)
    if not multiplier or multiplier <= 0 then
        print(LOG .. "SandboxVars.KEBattery.CapacityMultiplier missing or invalid: " .. tostring(multiplier))
        return nil
    end
    return multiplier
end

-- Devices that accept a battery: the kept input of every *InsertBattery* craft recipe.
-- Vanilla InsertBattery takes tags[base:flashlight;base:usesbattery]; mod devices with
-- their own InsertBattery recipe are picked up too. The battery itself is the destroyed
-- input and is skipped.
local function collectBatteryDevices()
    local devices = {}
    local recipes = getScriptManager():getAllCraftRecipes()
    for i = 0, recipes:size() - 1 do
        local recipe = recipes:get(i)
        local name = recipe:getName()
        if name and name:contains("InsertBattery") then
            local inputs = recipe:getInputs()
            for j = 0, inputs:size() - 1 do
                local input = inputs:get(j)
                if input:isKeep() then
                    local items = input:getPossibleInputItems()
                    for k = 0, items:size() - 1 do
                        local scriptItem = items:get(k)
                        devices[scriptItem:getFullName()] = scriptItem
                    end
                end
            end
        end
    end
    return devices
end

local function applyCapacity()
    local multiplier = getMultiplier()
    if not multiplier then return end

    local side = isServer() and "server" or (isClient() and "client" or "sp")
    local devices = collectBatteryDevices()
    local count = 0
    for fullName, scriptItem in pairs(devices) do
        local base = originalUseDelta[fullName]
        if base == nil then
            base = scriptItem:getUseDelta()
            originalUseDelta[fullName] = base
        end
        if base and base > 0 then
            -- maxUses = floor(1 / UseDelta): keep it >= 1 so a low multiplier on a mod
            -- item with a big UseDelta never ends up with zero uses.
            scriptItem:setUseDelta(math.min(base / multiplier, 1))
            count = count + 1
            print(LOG .. fullName .. " UseDelta " .. tostring(base) .. " -> " .. tostring(scriptItem:getUseDelta()))
        else
            print(LOG .. fullName .. " skipped, UseDelta=" .. tostring(base))
        end
    end
    print(LOG .. "applied side=" .. side .. " multiplier=" .. tostring(multiplier) .. " devices=" .. tostring(count))
end

Events.OnLoadedTileDefinitions.Add(applyCapacity)
