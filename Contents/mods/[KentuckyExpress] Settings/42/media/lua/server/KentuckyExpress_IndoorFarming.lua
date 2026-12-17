-- [KentuckyExpress] Indoor farming ignores sowing seasons (greenhouse behaviour).
--
-- With the vanilla sandbox option PlantGrowingSeasons enabled, a seed sown outside
-- its sowMonth gets "cursed" and dies, even when the plot is indoors.
-- This file makes the season checks pass for plots that vanilla already treats as
-- indoors (square:isOutside() == false), so any crop can be sown indoors all year.
-- Outdoor plots keep the full vanilla season rules.
--
-- Vanilla functions are wrapped, not replaced.

if isClient() then return end

require "Farming/SPlantGlobalObject"

local LOG = "[KE][IndoorFarming] "

local function seasonsEnabled()
    return getSandboxOptions():getOptionByName("PlantGrowingSeasons"):getValue() == true
end

-- Uses the same indoor test as vanilla SFarmingSystem (square:isOutside()).
-- Falls back to the saved "exterior" flag when the square is not loaded.
local function isIndoor(plant)
    if not plant then return false end
    local square = plant:getSquare()
    if square then return not square:isOutside() end
    return plant.exterior == false
end

-- Sowing month: indoors is always in season -> seed() does not curse the plant.
local vanilla_isSowMonth = SPlantGlobalObject.isSowMonth
function SPlantGlobalObject:isSowMonth()
    if seasonsEnabled() and isIndoor(self) then return true end
    return vanilla_isSowMonth(self)
end

-- Risk month: indoors never rolls the "risky month" curse.
local vanilla_isRiskMonth = SPlantGlobalObject.isRiskMonth
function SPlantGlobalObject:isRiskMonth()
    if seasonsEnabled() and isIndoor(self) then return false end
    return vanilla_isRiskMonth(self)
end

-- Bad month: indoors is never a bad month.
local vanilla_isBadMonth = SPlantGlobalObject.isBadMonth
function SPlantGlobalObject:isBadMonth()
    if seasonsEnabled() and isIndoor(self) then return false end
    return vanilla_isBadMonth(self)
end

-- Log every sowing so the result can be checked in the server console.
local vanilla_seed = SPlantGlobalObject.seed
function SPlantGlobalObject:seed(typeOfSeed, skill)
    vanilla_seed(self, typeOfSeed, skill)
    if seasonsEnabled() then
        print(LOG .. "seed type=" .. tostring(typeOfSeed)
            .. " pos=" .. tostring(self.x) .. "," .. tostring(self.y) .. "," .. tostring(self.z)
            .. " indoor=" .. tostring(isIndoor(self))
            .. " cursed=" .. tostring(self.cursed)
            .. " bonusYield=" .. tostring(self.bonusYield)
            .. " health=" .. tostring(self.health))
    end
end

print(LOG .. "loaded (indoor plots ignore sowing seasons)")
