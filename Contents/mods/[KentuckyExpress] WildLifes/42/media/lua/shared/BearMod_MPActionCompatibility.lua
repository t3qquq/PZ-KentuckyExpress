-- MP-only native ActionGroup backing. Does not change movement ownership.
require "BearMod_Config"
BearMod.MPActionCompatibility = BearMod.MPActionCompatibility or {}
local C = BearMod.MPActionCompatibility
local known = setmetatable({}, { __mode = "k" })
local cursor = 0

function C.prepare(animal)
    if not (isClient() or isServer()) or not animal then return end
    local kind = animal:getAnimalType()
    if kind ~= "bearmale" and kind ~= "bearfemale" and kind ~= "bearcub" then return end
    -- No native pig/HorseMod variables are touched. Marker is local on each PC.
    animal:setVariable("BearModNativeActionVisual", true)
    if known[animal] then return end
    known[animal] = true
    if BearMod.isDebug("RENDER") then
        print("BMACTION_COMPAT version=1 id=" .. tostring(animal:getAnimalID())
            .. " animset=" .. tostring(animal:GetAnimSetName())
            .. " root=" .. tostring(animal:getCurrentActionContextStateName())
            .. " client=" .. tostring(isClient()) .. " server=" .. tostring(isServer()))
    end
end

local function prepareLoaded()
    if not (isClient() or isServer()) then return end
    local cell = getCell()
    local animals = cell and cell:getAnimals()
    if not animals or animals:size() == 0 then cursor = 0; return end
    local count = animals:size()
    for i = 1, math.min(count, 128) do
        cursor = cursor % count
        C.prepare(animals:get(cursor))
        cursor = cursor + 1
    end
end

Events.OnTick.Add(prepareLoaded)
