-- Wolf meat is a full-size 0.5-weight cut. Keep its hunger and macronutrients
-- controlled by one sandbox value so lowering satiety cannot leave hidden OP calories.

WolfPredatorNutrition = WolfPredatorNutrition or {}

local LEGACY_HUNGER_PERCENT = 60.0
local DEFAULT_HUNGER_PERCENT = 30.0
local LEGACY_CALORIES = 360.0
local LEGACY_LIPIDS = 14.0
local LEGACY_PROTEINS = 55.0

local function clamp(value, low, high)
    return math.max(low, math.min(high, tonumber(value) or low))
end

function WolfPredatorNutrition.configuredHungerPercent()
    local value = DEFAULT_HUNGER_PERCENT
    local ok = pcall(function()
        -- [KentuckyExpress] Fixed in WolfPredatorConfig.FIXED (sandbox option removed).
        local fixed = WolfPredatorConfig and WolfPredatorConfig.FIXED
        value = tonumber(fixed and fixed.WolfMeatHungerPercent) or DEFAULT_HUNGER_PERCENT
    end)
    if not ok then value = DEFAULT_HUNGER_PERCENT end
    return clamp(value, 5.0, 80.0)
end

function WolfPredatorNutrition.apply(item, hungerPercent)
    if not item then return nil end
    local percent = clamp(hungerPercent, 5.0, 80.0)
    local factor = percent / LEGACY_HUNGER_PERCENT
    local baseHunger = -percent / 100.0

    pcall(function()
        item:setBaseHunger(baseHunger)
        item:setHungChange(baseHunger)
    end)
    pcall(function() item:setCalories(LEGACY_CALORIES * factor) end)
    pcall(function() item:setLipids(LEGACY_LIPIDS * factor) end)
    pcall(function() item:setProteins(LEGACY_PROTEINS * factor) end)
    pcall(function() item:setCarbohydrates(0.0) end)
    return percent
end

function WolfPredatorNutrition.onCreate(item)
    return WolfPredatorNutrition.apply(item, WolfPredatorNutrition.configuredHungerPercent())
end

return WolfPredatorNutrition
