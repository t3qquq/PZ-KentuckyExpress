-- Build 42.20.4 GameServer loads translations before loadMods(), then emits
-- OnGameBoot after loading shared/server Lua. Refresh once at that safe point
-- only if this mod's translations are missing. Never reload on gameplay ticks.
local attempted = false
local keys = {
    "IGUI_AnimalType_bearmale",
    "IGUI_AnimalType_bearfemale",
    "IGUI_AnimalType_bearcub",
    "IGUI_Breed_brown",
}

local function missingCount()
    local count = 0
    for _, key in ipairs(keys) do
        if not getTextOrNull(key) then count = count + 1 end
    end
    return count
end

local function afterModsLoaded()
    if attempted or not isServer() then return end
    attempted = true
    local ok, err = pcall(function()
        local before = missingCount()
        if before == 0 then return end
        -- Public engine loader preserves the configured language/fallback stack
        -- and normal mod ordering; no private translation maps are mutated.
        Translator.loadFiles()
        local remaining = missingCount()
        print("BMTRANSLATION phase=server_boot reloaded=true missingBefore="
            .. tostring(before) .. " missingAfter=" .. tostring(remaining))
    end)
    if not ok then
        print("BMTRANSLATION phase=server_boot result=error detail=" .. tostring(err))
    end
end

Events.OnGameBoot.Add(afterModsLoaded)
