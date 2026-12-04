require "BearMod_ButcheringSupport"
require "BearMod_Config"
require "BearMod_CorpsePacketDiagnostic"

local DEBUG_BUTCHERING = BearMod.isDebug("BUTCHERING")
local systemPrint = print
local function print(...)
    if DEBUG_BUTCHERING then systemPrint(...) end
end

-- Custom bear combat selects its authored death animation before calling the
-- native killed() method. Build 42 leaves that actor as a dead IsoAnimal for
-- this custom action group, while every butcher entry point accepts only an
-- IsoDeadBody / Base.CorpseAnimal. Convert it after the fall animation has had
-- time to play. This also repairs dead bears saved by older BearMod versions.
local CONVERT_DELAY_MS = 3200
local SCAN_INTERVAL_MS = 500
local firstSeenDead = {}
local nextScanAt = 0

local function animalId(animal)
    local id = nil
    pcall(function() id = animal:getAnimalID() end)
    return id
end

local function isDeadBear(animal)
    local isBear = BearModButchering.isBearAnimal(animal)
    if not isBear then return false end
    local dead = false
    pcall(function() dead = animal:isDead() or animal:getHealth() <= 0 end)
    return dead
end

local function wasReconstructedCorpse(animal)
    local data
    pcall(function() data = animal:getModData() end)
    return data and data["BearModCorpsePoseVersion"] == 1
end

local function convertWorldAnimal(animal)
    local id = animalId(animal)
    local square = animal:getSquare()
    if not square then return false end

    local body
    local ok, err = pcall(function()
        BearMod.CorpseDiagnostic.mark("migration_before_new", animal, nil)
        body = IsoDeadBody.new(animal, false, true)
        BearMod.CorpseDiagnostic.mark("migration_after_new", animal, body)
        BearModButchering.normalizeCorpse(body)
        body:invalidateCorpse()
        body:setInvalidateNextRender(true)
        if body.transmitModData then body:transmitModData() end
    end)
    if not ok or not body then
        print("BMBUTCH world_convert_failed id=" .. tostring(id)
            .. " error=" .. tostring(err))
        return false
    end

    if isServer() then
        pcall(function() removeAnimal(id) end)
        pcall(function()
            BearMod.CorpseDiagnostic.mark("migration_before_send", animal, body)
            sendCorpse(body)
            BearMod.CorpseDiagnostic.mark("migration_after_send", animal, body)
        end)
    end
    pcall(function()
        if animal:isExistInTheWorld() then animal:remove() end
    end)
    firstSeenDead[animal] = nil
    print("BMBUTCH world_converted id=" .. tostring(id)
        .. " type=" .. tostring(body:getModData()["AnimalType"])
        .. " parts=" .. tostring(body:getModData()["parts"])
        .. " size=" .. tostring(body:getModData()["animalSize"]))
    return true
end

local function collectPlayers()
    local result, seen = {}, {}
    local online = getOnlinePlayers and getOnlinePlayers()
    if online then
        for i = 0, online:size() - 1 do
            local player = online:get(i)
            if player and not seen[player] then
                seen[player] = true
                result[#result + 1] = player
            end
        end
    end
    local localPlayer = getSpecificPlayer and getSpecificPlayer(0)
    if localPlayer and not seen[localPlayer] then
        result[#result + 1] = localPlayer
    end
    return result
end

-- A dead IsoAnimal picked up before this fix becomes AnimalInventoryItem, not
-- CorpseAnimal. Recreate the exact corpse item using the same native sequence
-- as ISKillAnimalInInventory so the hook and context menu can see it.
local function migrateInventory(player)
    local inventory = player and player:getInventory()
    local items = inventory and inventory:getItems()
    if not items then return end

    for i = items:size() - 1, 0, -1 do
        local item = items:get(i)
        if instanceof(item, "AnimalInventoryItem") then
            local animal = item:getAnimal()
            if isDeadBear(animal) then
                local wasPrimary = player:getPrimaryHandItem() == item
                local wasSecondary = player:getSecondaryHandItem() == item
                local body, corpseItem
                local ok, err = pcall(function()
                    animal:setX(player:getX())
                    animal:setY(player:getY())
                    animal:setZ(player:getZ())
                    if player:getCurrentSquare() then
                        animal:setCurrentSquare(player:getCurrentSquare())
                    end
                    body = IsoDeadBody.new(animal, true, false)
                    BearModButchering.normalizeCorpse(body)
                    corpseItem = body:getItem()
                    BearModButchering.normalizeCorpse(corpseItem)
                    inventory:Remove(item)
                    sendRemoveItemFromContainer(inventory, item)
                    inventory:AddItem(corpseItem)
                    sendAddItemToContainer(inventory, corpseItem)
                    if wasPrimary then player:setPrimaryHandItem(corpseItem) end
                    if wasSecondary then player:setSecondaryHandItem(corpseItem) end
                end)
                if ok and corpseItem then
                    print("BMBUTCH inventory_converted type="
                        .. tostring(corpseItem:getModData()["AnimalType"])
                        .. " parts=" .. tostring(corpseItem:getModData()["parts"])
                        .. " size=" .. tostring(corpseItem:getModData()["animalSize"]))
                else
                    print("BMBUTCH inventory_convert_failed error=" .. tostring(err))
                end
            end
        end
    end
end

local function updateBearCorpses()
    if isClient() then return end
    local now = getTimestampMs()
    if now < nextScanAt then return end
    nextScanAt = now + SCAN_INTERVAL_MS

    for _, player in ipairs(collectPlayers()) do
        migrateInventory(player)
    end

    local cell = getCell and getCell()
    local animals = cell and cell:getAnimals()
    if not animals then return end
    local ready = {}
    for i = 0, animals:size() - 1 do
        local animal = animals:get(i)
        if isDeadBear(animal) and animal:getSquare() then
            -- A corpse item dropped back into the world may briefly be rebuilt
            -- as a dead IsoAnimal.  It has already played its death animation,
            -- so convert it immediately rather than showing Walk/Idle for the
            -- normal 3.2-second fresh-death grace period.
            if wasReconstructedCorpse(animal) then
                ready[#ready + 1] = animal
            else
                local seenAt = firstSeenDead[animal]
                if not seenAt then
                    firstSeenDead[animal] = now
                elseif now - seenAt >= CONVERT_DELAY_MS then
                    ready[#ready + 1] = animal
                end
            end
        end
    end
    for i = 1, #ready do convertWorldAnimal(ready[i]) end
end

Events.OnTick.Add(updateBearCorpses)
print("BMBUTCH corpse_migration_loaded")
