--[[
    Fletcher: maker's marks (0.13). A bow or crossbow you craft is signed with your character's name and a quality from
    your Archery level at the time: "Made by Augustus Roslin (fine)" in its tooltip. Quality changes the bow a little
    (F.QUALITY: hit chance, damage, how fast it wears). Found launchers, and ones crafted before marks existed, have no
    mark and keep their usual stats (they count as sound). A story or another mod can mark one through the API
    (Fletcher.setMaker: a named bowyer's bow).
      md.fl_maker    the maker's name, as they signed it
      md.fl_quality  "rough" | "sound" | "fine" | "masterwork"
    The tooltip isn't relied on to survive a save: F.refreshMakerTooltip puts it back from the mod data (on the held bow
    each stat sync, Gear.lua F.applyBowSkill; on every launcher an inventory window shows, FletchLookRefresh.lua).
]]
require "Fletcher/Core"
local F = Fletcher

-- by the crafter's Archery level when it was made; hit adds to the hit chance, damage and wear multiply (wear: the
-- one-in-N condition loss chance, so above 1 wears slower)
F.QUALITY = {
    rough      = { order = 1, upTo = 2,  hit = -3, damage = 1.0,  wear = 0.8 },
    sound      = { order = 2, upTo = 5,  hit = 0,  damage = 1.0,  wear = 1.0 },
    fine       = { order = 3, upTo = 8,  hit = 2,  damage = 1.0,  wear = 1.25 },
    masterwork = { order = 4, upTo = 10, hit = 4,  damage = 1.05, wear = 1.5 },
}
F.QUALITY_ORDER = { "rough", "sound", "fine", "masterwork" }

--- The quality a crafter of this Archery level makes
function F.qualityFor(level)
    level = math.max(0, math.min(10, level or 0))
    for _, id in ipairs(F.QUALITY_ORDER) do
        if level <= F.QUALITY[id].upTo then return id end
    end
    return "masterwork"
end

--- This launcher's quality def (nil: no mark, usual stats)
function F.quality(bow)
    if not (bow and bow.getModData) then return nil end
    local q = bow:getModData().fl_quality
    return q and F.QUALITY[q] or nil
end

--- A character's name as they'd sign it
function F.signature(character)
    local d = character and character.getDescriptor and character:getDescriptor()
    if not d then return nil end
    local name = (tostring(d:getForename() or "") .. " " .. tostring(d:getSurname() or "")):gsub("^%s+", ""):gsub("%s+$", "")
    return name ~= "" and name or nil
end

--- The tooltip line for a marked launcher, or nil
function F.makerTooltip(bow)
    local md = bow and bow.getModData and bow:getModData()
    if not md then return nil end
    local made
    if md.fl_maker then
        local q = md.fl_quality and F.QUALITY[md.fl_quality] and md.fl_quality or "sound"
        made = getText("IGUI_Fletcher_MadeBy", md.fl_maker, getText("IGUI_Fletcher_Quality_" .. q))
    end
    -- its wood (Woods.lua), before the maker: "Red maple. Made by ..."
    local wood = F.woodOf and F.woodOf(bow)
    if wood then
        local w = F.woodLine and F.woodLine(wood) or getText("IGUI_Fletcher_WoodLine", F.woodName(wood))
        return made and (w .. " " .. made) or w
    end
    return made
end

function F.refreshMakerTooltip(bow)
    local t = F.makerTooltip(bow)
    if t and bow:getTooltip() ~= t then bow:setTooltip(t) end
end

--- Mark a launcher: its maker's name and quality (quality nil: from the maker's Archery level, or sound)
function F.setMaker(bow, name, quality, character)
    if not (bow and bow.getModData and F.isLauncher and F.isLauncher(bow)) then return false end
    local md = bow:getModData()
    md.fl_maker = name and tostring(name) or nil
    if quality and F.QUALITY[quality] then md.fl_quality = quality
    elseif character then md.fl_quality = F.qualityFor(F.level(character))
    else md.fl_quality = "sound" end
    md.fl_skillKey = nil                                 -- (its stats are worked out again: Gear.lua F.applyBowSkill)
    if not isServer() then F.refreshMakerTooltip(bow) end
    return true
end

--- A launcher just crafted by this character (Seasoning.lua's F.OnCreate.markWood)
function F.markMaker(bow, character)
    return F.setMaker(bow, F.signature(character), nil, character)
end

return F
