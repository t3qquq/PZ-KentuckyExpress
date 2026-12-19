--[[
    Fletcher: techniques. Small archery perks a character keeps for good, taught (a story's mentor, a Loose Ends boon,
    another mod) rather than levelled: F.teachTechnique(character, id). Kept in the character's mod data:
      md.fl_tech   { [id] = true }
      md.fl_techN  goes up by one with each one learned (a cheap key for the stat caches: Gear.lua, AimMark.lua)
    What each does (F.TECHNIQUES; another mod adds its own with F.registerTechnique):
      mul         multiplies shot stats (Gear.lua F.shotStats with a character: spreadMul, breakChance, ...)
      tired       how long a draw is held before the arm starts to shake (client/Fletcher/Bow.lua F.syncTired)
      sound       how far a shot is heard (the launcher's SoundRadius: Gear.lua F.applyBowSkill)
      quiverNock  how fast an arrow is nocked with a quiver worn (Gear.lua F.reloadFactor)
    Names and descriptions: IGUI_Fletcher_Tech_<id> and IGUI_Fletcher_Tech_<id>_Desc (or def.name / def.desc).
]]
require "Fletcher/Core"
local F = Fletcher

F.TECHNIQUES = F.TECHNIQUES or {}
F.TECHNIQUES.steady_draw   = { order = 1, mul = { spreadMul = 0.85 } }
F.TECHNIQUES.long_hold     = { order = 2, tired = 1.5 }
F.TECHNIQUES.quiet_nock    = { order = 3, sound = 0.6 }
F.TECHNIQUES.hip_nock      = { order = 4, quiverNock = 1.2 }
F.TECHNIQUES.saving_arrows = { order = 5, mul = { breakChance = 0.75 } }

--- Add a technique (another mod's): def = { name, desc, mul = { stat = x }, tired, sound, quiverNock }. False if taken
function F.registerTechnique(id, def)
    if type(id) ~= "string" or type(def) ~= "table" or F.TECHNIQUES[id] then return false end
    def.order = def.order or 100
    F.TECHNIQUES[id] = def
    return true
end

function F.techniqueName(id)
    local def = F.TECHNIQUES[id]
    if def and def.name then return def.name end
    return getText("IGUI_Fletcher_Tech_" .. tostring(id))
end

function F.techniqueDesc(id)
    local def = F.TECHNIQUES[id]
    if def and def.desc then return def.desc end
    return getText("IGUI_Fletcher_Tech_" .. tostring(id) .. "_Desc")
end

local function known(character)
    if not (character and character.getModData) then return nil end
    return character:getModData().fl_tech
end

function F.knowsTechnique(character, id)
    local t = known(character)
    return t ~= nil and t[id] == true
end

--- The techniques a character knows, in order
function F.techniquesOf(character)
    local out = {}
    for id in pairs(known(character) or {}) do if F.TECHNIQUES[id] then out[#out + 1] = id end end
    table.sort(out, function(a, b)
        local oa, ob = F.TECHNIQUES[a].order, F.TECHNIQUES[b].order
        if oa ~= ob then return oa < ob end
        return a < b
    end)
    return out
end

--- A number that changes whenever the character learns or forgets one (for caches)
function F.techKey(character)
    return character and character.getModData and character:getModData().fl_techN or 0
end

--- The product of a field (tired, sound, quiverNock) over what the character knows (1: none)
function F.techValue(character, field)
    local t = known(character)
    if not t then return 1 end
    local v = 1
    for id in pairs(t) do
        local def = F.TECHNIQUES[id]
        local x = def and def[field]
        if type(x) == "number" then v = v * x end
    end
    return v
end

local NONE = {}

--- Multiply shot stats by what the character knows (Gear.lua F.shotStats)
function F.applyTechniques(stats, character)
    local t = known(character)
    if not t then return stats end
    for id in pairs(t) do
        local def = F.TECHNIQUES[id]
        for k, m in pairs(def and def.mul or NONE) do
            if type(stats[k]) == "number" then stats[k] = stats[k] * m end
        end
    end
    return stats
end

local function changed(character)
    local md = character:getModData()
    md.fl_techN = (md.fl_techN or 0) + 1
    local held = character:getPrimaryHandItem()
    if held and F.bowDef and F.bowDef(held) then held:getModData().fl_skillKey = nil end    -- (its stats again)
end

--- Teach a technique. On a server the player's game is told too. True if it's new to them
function F.teachTechnique(character, id, quiet)
    if not (character and character.getModData and F.TECHNIQUES[id]) then return false end
    local md = character:getModData()
    if md.fl_tech and md.fl_tech[id] then return false end
    md.fl_tech = md.fl_tech or {}
    md.fl_tech[id] = true
    changed(character)
    if isServer() then
        sendServerCommand(character, "Fletcher", "technique", { id = id, quiet = quiet and true or nil })
    elseif not quiet and character.setHaloNote then
        character:setHaloNote(getText("IGUI_Fletcher_TechLearned", F.techniqueName(id)), 150, 220, 150, 400)
    end
    return true
end

--- Forget one (a story that takes it back, tests)
function F.forgetTechnique(character, id)
    local t = known(character)
    if not (t and t[id]) then return false end
    t[id] = nil
    changed(character)
    if isServer() then sendServerCommand(character, "Fletcher", "technique", { id = id, forget = true }) end
    return true
end

return F
