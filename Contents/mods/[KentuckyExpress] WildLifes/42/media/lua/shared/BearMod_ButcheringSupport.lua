require "Definitions/animal/ButcheringUtil"
require "Definitions/animal/BearDefinitions"
require "BearMod_Config"

local DEBUG_BUTCHERING = BearMod.isDebug("BUTCHERING")
local systemPrint = print
local function print(...)
    if DEBUG_BUTCHERING then systemPrint(...) end
end

BearModButchering = BearModButchering or {}

if not BearModButchering.supportLoaded then
    BearModButchering.supportLoaded = true
    print("BMBUTCH support_loaded")
end

local BEAR_TYPES = {
    bearmale = true,
    bearfemale = true,
    bearcub = true,
}

local DEFAULT_SIZE = {
    bearmale = 1.0,
    bearfemale = 1.0,
    bearcub = 0.5,
}

local DEFAULT_BLOOD = {
    bearmale = 2200,
    bearfemale = 1600,
    bearcub = 300,
}

local function getModData(corpse)
    if not corpse or not corpse.getModData then return nil end
    local ok, data = pcall(function() return corpse:getModData() end)
    if not ok then return nil end
    return data
end

function BearModButchering.isBearCorpse(corpse)
    local data = getModData(corpse)
    if not data then return false, nil, nil end

    local animalType = string.lower(tostring(
        data["BearModOriginalAnimalType"] or data["AnimalType"] or ""))
    return BEAR_TYPES[animalType] == true, animalType, data
end

function BearModButchering.isBearAnimal(animal)
    if not animal or not animal.getAnimalType then return false, nil end
    local animalType
    local ok = pcall(function()
        animalType = string.lower(tostring(animal:getAnimalType() or ""))
    end)
    return ok and BEAR_TYPES[animalType] == true, animalType
end

-- The dedicated skeleton model now uses the same Bear37 rig and corpse pose as
-- the original body. Keep the original IsoDeadBody and only force its atlas to
-- rebuild after vanilla butchering sets skeleton=true/changeRotStage.
function BearModButchering.refreshBearSkeleton(corpse, reason)
    if not corpse or not instanceof(corpse, "IsoDeadBody") then return false end

    local isBear, animalType, data = BearModButchering.isBearCorpse(corpse)
    if not isBear then return false end

    local skeleton = false
    local skeletonOk = pcall(function() skeleton = corpse:isAnimalSkeleton() end)
    if not skeletonOk or not skeleton then return false end
    data["BearModSkeletonRenderVersion"] = 1
    corpse:invalidateCorpse()
    corpse:setInvalidateNextRender(true)
    if corpse.transmitModData then corpse:transmitModData() end
    print("BMBUTCH skeleton_refresh type=" .. tostring(animalType)
        .. " reason=" .. tostring(reason))
    return true
end

-- Compatibility aliases for queued actions and older saves/scripts.
function BearModButchering.replaceSkeletonWithProxy(corpse, reason)
    return BearModButchering.refreshBearSkeleton(corpse, reason)
end

function BearModButchering.applySkeletonAnimSet(corpse, reason)
    return BearModButchering.refreshBearSkeleton(corpse, reason)
end

-- Inventory drop, hook removal and save loading each reconstruct an animal
-- corpse.  Force the native corpse atlas to be rebuilt after Bear37 metadata is
-- restored so the renderer selects the deadbody pose instead of a cached live
-- Walk/Idle pose.
function BearModButchering.restoreBearCorpseRender(corpse, reason)
    if not corpse or not instanceof(corpse, "IsoDeadBody") then return false end
    local isBear, animalType, data = BearModButchering.isBearCorpse(corpse)
    if not isBear then return false end

    data["BearModCorpsePoseVersion"] = 1
    corpse:invalidateCorpse()
    corpse:setInvalidateNextRender(true)
    if corpse.transmitModData then corpse:transmitModData() end
    print("BMBUTCH corpse_pose_restored type=" .. tostring(animalType)
        .. " reason=" .. tostring(reason))
    return true
end

-- Build 42 writes these values when an IsoAnimal becomes an IsoDeadBody.
-- Bears killed before the butchering definitions existed can be missing them,
-- and inventory corpse items preserve that old/incomplete modData.  Fill only
-- absent values so rot, bleeding, road-kill and already-butchered state survive.
function BearModButchering.normalizeCorpse(corpse)
    local isBear, animalType, data = BearModButchering.isBearCorpse(corpse)
    if not isBear then return false end

    local changed = false
    local function setMissing(key, value)
        if data[key] == nil then
            data[key] = value
            changed = true
        end
    end

    setMissing("AnimalBreed", "brown")
    setMissing("animalSize", DEFAULT_SIZE[animalType])
    setMissing("corpseSize", DEFAULT_SIZE[animalType])
    setMissing("corpseLength", DEFAULT_SIZE[animalType])
    setMissing("animalTrailerSize", DEFAULT_SIZE[animalType])
    setMissing("meatRatio", 1.0)
    setMissing("BloodQty", DEFAULT_BLOOD[animalType])
    setMissing("animalRotStage", 0)
    setMissing("roadKill", false)
    setMissing("isbaby", animalType == "bearcub")

    -- Never restore meat to a corpse that has already become a skeleton.
    if data["skeleton"] == nil and data["parts"] == nil then
        data["parts"] = true
        changed = true
    end
    if data["skeleton"] == nil and data["leather"] == nil then
        data["leather"] = true
        changed = true
    end

    local skeleton = false
    pcall(function() skeleton = corpse:isAnimalSkeleton() end)
    if skeleton then
        if data["BearModSkeletonRenderVersion"] ~= 1 then
            BearModButchering.refreshBearSkeleton(corpse, "normalize")
        end
    elseif changed or data["BearModCorpsePoseVersion"] ~= 1 then
        BearModButchering.restoreBearCorpseRender(corpse, "normalize")
    end
    return true, changed
end

-- Ensure all newly-created bear bodies receive the same compatibility pass,
-- even if another mod or an older save supplies only part of the modData.
if not BearModButchering.originalSetAnimalBodyData then
    BearModButchering.originalSetAnimalBodyData = setAnimalBodyData
    setAnimalBodyData = function(died, modData)
        BearModButchering.originalSetAnimalBodyData(died, modData)
        local animalType = string.lower(tostring(modData and modData["AnimalType"] or ""))
        if BEAR_TYPES[animalType] then
            -- The vanilla function has just populated authoritative corpse
            -- values; only repair fields it missed.
            if modData["AnimalBreed"] == nil then modData["AnimalBreed"] = "brown" end
            if modData["animalSize"] == nil then modData["animalSize"] = DEFAULT_SIZE[animalType] end
            if modData["corpseSize"] == nil then modData["corpseSize"] = DEFAULT_SIZE[animalType] end
            if modData["meatRatio"] == nil then modData["meatRatio"] = 1.0 end
            if modData["BloodQty"] == nil then modData["BloodQty"] = DEFAULT_BLOOD[animalType] end
            if modData["skeleton"] == nil and modData["parts"] == nil then modData["parts"] = true end
            if modData["skeleton"] == nil and modData["leather"] == nil then modData["leather"] = true end
        end
    end
end

return BearModButchering
