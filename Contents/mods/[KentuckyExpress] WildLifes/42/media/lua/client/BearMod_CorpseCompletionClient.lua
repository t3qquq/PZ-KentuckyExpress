require "BearMod_ClientPerf"
require "BearMod_Config"

-- IsoAnimal.update returns immediately when dead. If onground.enter runs
-- before DeadAnimalPacket arrives, its die() call cannot consume that packet
-- and execute() is not reached again. Retry the PUBLIC native completion only.
-- die() retains the server packet/staticMovingObjects ordering guard; this
-- module never creates a body, forces packet processing, or changes selectors.
local attempts = setmetatable({}, { __mode = "k" })
local nextScan, cursor = 0, 0
local function isBear(animal)
    local kind = animal:getAnimalType()
    return kind == "bearmale" or kind == "bearfemale" or kind == "bearcub"
end

local function complete(animal, now)
    if not animal:isExistInTheWorld() or not animal:isDead() then return end
    if animal:getCurrentActionContextStateName() ~= "onground"
        or animal:getCurrentStateName() ~= "AnimalOnGroundState" then return end
    local entry = attempts[animal]
    if not entry then
        entry = { count = 0, at = now }
        attempts[animal] = entry
    end
    -- Leave native timeout/recovery in charge if ordering remains unresolved.
    if entry.failed or entry.count >= 60 then return end
    entry.count = entry.count + 1
    local id, online = animal:getAnimalID(), animal:getOnlineID()
    local ok, err = pcall(function() animal:die() end)
    if not ok then
        entry.failed = true
        print("BMCORPSE_COMPLETE version=1 result=error animal=" .. tostring(id)
            .. " online=" .. tostring(online) .. " error=" .. tostring(err))
        return
    end
    local removed = not animal:isExistInTheWorld()
    if BearMod.isDebug("RENDER") and (entry.count == 1 or removed or entry.count == 60) then
        print("BMCORPSE_COMPLETE version=1 ms=" .. tostring(now)
            .. " animal=" .. tostring(id) .. " online=" .. tostring(online)
            .. " attempt=" .. tostring(entry.count) .. " ageMs=" .. tostring(now - entry.at)
            .. " result=" .. (removed and "native_completed" or "native_pending"))
    end
end

Events.OnTick.Add(BearMod.ClientPerf.wrap("CorpseCompletion.OnTick", function()
    if not isClient() then return end
    local now = getTimestampMs()
    if now < nextScan then return end
    nextScan = now + 100 -- Real-time network polling, NOT an animation timer.
    local cell = getCell()
    if not cell then return end
    local animals = cell:getAnimals()
    local count = animals and animals:size() or 0
    local candidates = {}
    for i = 1, math.min(count, 64) do
        cursor = cursor % count
        local animal = animals:get(cursor)
        cursor = cursor + 1
        if animal and isBear(animal) and animal:isDead() then
            candidates[#candidates + 1] = animal
        end
    end
    -- Completion removes actors: never mutate the Java list while iterating it.
    for i = 1, #candidates do complete(candidates[i], now) end
end))