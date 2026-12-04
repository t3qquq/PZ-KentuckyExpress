-- Immersive Snow: console commands for testing, any time of the year (SP or the host; in MP the
-- server's weather wins).
--
-- ISnow.snow(level): the snow level 0..1 held, as ISnow.groundCover gives it (the mod's snow on the
-- ground: the depth is level x SnowDepth, 35 cm by default, so 1 is the deepest; the prints, the
-- wading and the Viewpoint add-on all follow it). The game itself lays its snow tiles out of winter
-- only with Core.setForceSnow (FBORenderSnow.SnowGrid.init), which pins its own cover at 0.7 (a
-- cover of our own set over that made the two fight and the chunks never settled: no snow at all,
-- seen in game 2026-10-20), so the tiles stay as at 0.7 whatever the level. ISnow.snow(nil): the
-- snow back to the weather; ISnow.snow(): what is on.
--
-- ISnow.weather(tempC[, snowfall[, wind]]): the climate's admin values (as the debug climate
-- panel): temperature in C, snowfall 0..1 (precipitation as snow; 0 none), wind 0..1.
-- ISnow.weather(nil): the weather its own again.

require "ImmersiveSnow/ISnow_Config"

local held = nil                 -- the level held, or nil
local baseCover = ISnow.groundCover

function ISnow.groundCover()
    if held then return held end
    return baseCover()
end

function ISnow.snow(...)
    local n = select("#", ...)
    local level = ...
    local depth = ISnow.opt("SnowDepth") or 35
    if n == 0 then
        local s = string.format("[ImmersiveSnow] snow: level %.2f (%s), SnowDepth %s cm, on the ground %.0f cm",
            ISnow.groundCover(), held and "held by ISnow.snow" or "the weather's", tostring(depth), ISnow.groundCover() * depth)
        print(s)
        return s
    end
    if level == nil or (tonumber(level) or 0) <= 0 then
        held = nil
        getCore():setForceSnow(false)
        print("[ImmersiveSnow] snow: back to the weather")
        return nil
    end
    held = math.min(1, tonumber(level))
    getCore():setForceSnow(true)
    local s = string.format("[ImmersiveSnow] snow: level %.2f, %.0f cm on the ground (SnowDepth %d cm at level 1)", held, held * depth, depth)
    print(s)
    return s
end

function ISnow.weather(temp, snowfall, wind)
    local cm = getClimateManager()
    local function float(id, on, v)
        local c = cm:getClimateFloat(id)
        c:setEnableAdmin(on)
        if on then c:setAdminValue(v) end
    end
    if temp == nil then
        for _, id in ipairs({ ClimateManager.FLOAT_TEMPERATURE, ClimateManager.FLOAT_PRECIPITATION_INTENSITY,
                ClimateManager.FLOAT_CLOUD_INTENSITY, ClimateManager.FLOAT_WIND_INTENSITY }) do
            float(id, false)
        end
        cm:getClimateBool(ClimateManager.BOOL_IS_SNOW):setEnableAdmin(false)
        print("[ImmersiveSnow] weather: its own again")
        return nil
    end
    snowfall = math.max(0, math.min(1, tonumber(snowfall) or 0))
    float(ClimateManager.FLOAT_TEMPERATURE, true, tonumber(temp))
    float(ClimateManager.FLOAT_PRECIPITATION_INTENSITY, true, snowfall)
    float(ClimateManager.FLOAT_CLOUD_INTENSITY, true, snowfall > 0 and math.max(0.6, snowfall) or 0.3)
    if wind ~= nil then float(ClimateManager.FLOAT_WIND_INTENSITY, true, math.max(0, math.min(1, tonumber(wind)))) end
    local b = cm:getClimateBool(ClimateManager.BOOL_IS_SNOW)
    b:setEnableAdmin(true)
    b:setAdminValue(true)
    local s = string.format("[ImmersiveSnow] weather: %.0f C, snowfall %.2f%s", tonumber(temp), snowfall,
        wind ~= nil and string.format(", wind %.2f", tonumber(wind)) or "")
    print(s)
    return s
end
