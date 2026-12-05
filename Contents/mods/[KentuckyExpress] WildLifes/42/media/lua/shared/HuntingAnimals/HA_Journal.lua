--[[
    Hunting Animals in the Hunting skill's field journal (Hunting's HuntingGoals.lua): a page for every
    species, its notes, the challenge sets that need this mod's animals, and the place of a kill on the
    Real USA map (the state).

    Notes open with kills, all from tools/catalog.json (HA_Catalog.lua):
      seen      where it lives (habitat)
      1 kill    how it behaves (the behaviour text)
      3 kills   its range: the states, and whether it lives on the vanilla Kentucky map
      5 kills   what butchering gives
    The species' name is the catalog's name (HA_Catalog.lua); the breed names are only qualifiers
    ("Gray" + type "Wolf (Male)": the game shows "<breed> <type>").
]]

require "HuntingAnimals/HA_Catalog"
if not Hunting then pcall(require, "Hunting/HuntingCore") end
pcall(require, "Hunting/HuntingGoals")
if not (Hunting and Hunting.registerGroup and Hunting.registerChallenge) then return end

local HA = HuntingAnimals

local STATE_NAMES = {
    AL = "Alabama", AZ = "Arizona", AR = "Arkansas", CA = "California", CO = "Colorado", CT = "Connecticut",
    DE = "Delaware", FL = "Florida", GA = "Georgia", ID = "Idaho", IL = "Illinois", IN = "Indiana", IA = "Iowa",
    KS = "Kansas", KY = "Kentucky", LA = "Louisiana", ME = "Maine", MD = "Maryland", MA = "Massachusetts",
    MI = "Michigan", MN = "Minnesota", MS = "Mississippi", MO = "Missouri", MT = "Montana", NE = "Nebraska",
    NV = "Nevada", NH = "New Hampshire", NJ = "New Jersey", NM = "New Mexico", NY = "New York",
    NC = "North Carolina", ND = "North Dakota", OH = "Ohio", OK = "Oklahoma", OR = "Oregon", PA = "Pennsylvania",
    RI = "Rhode Island", SC = "South Carolina", SD = "South Dakota", TN = "Tennessee", TX = "Texas", UT = "Utah",
    VT = "Vermont", VA = "Virginia", WA = "Washington", WV = "West Virginia", WI = "Wisconsin", WY = "Wyoming",
}
HA.STATE_NAMES = STATE_NAMES

local function rangeText(c)
    local r = c.range or {}
    local where
    if r[1] == "ALL" then
        where = getText("IGUI_HA_RangeAll")
    elseif r[1] == "EAST" then
        where = getText("IGUI_HA_RangeEast")
    else
        local names = {}
        for _, code in ipairs(r) do names[#names + 1] = STATE_NAMES[code] or code end
        where = table.concat(names, ", ")
    end
    return getText("IGUI_HA_Range", where) .. " " .. getText(c.kentucky and "IGUI_HA_OnKentucky" or "IGUI_HA_NotKentucky")
end

-- ========================================================================== pages

for id, c in pairs(HA.catalog or {}) do
    local notes = {}                       -- functions: the translations are read when the page is shown
    if c.habitat then notes[#notes + 1] = { at = 0, text = function() return getText("IGUI_HA_Habitat", c.habitat) end } end
    local bt = HA.behaviourText and HA.behaviourText[c.behaviour]
    if bt then notes[#notes + 1] = { at = 1, text = bt } end
    notes[#notes + 1] = { at = 3, text = function() return rangeText(c) end }
    if c.butcher then notes[#notes + 1] = { at = 5, text = function() return getText("IGUI_HA_Butcher", c.butcher) end } end
    -- the catalog's name: the breed names are only the qualifier now ("Gray" + "Wolf (Male)"), as the
    -- game shows an animal as "<breed> <type>"
    local function name()
        return c.name or id
    end
    Hunting.registerGroup(id, { name = name, notes = notes, family = c.group })
end

-- ========================================================================== challenge sets

local function ch(id, groups, xp, need)
    Hunting.registerChallenge({ id = "ha_" .. id, name = "IGUI_HA_Ch_" .. id, desc = "IGUI_HA_ChD_" .. id,
        groups = groups, xp = xp, need = need })
end

ch("bigthree", { { "blackbear", "grizzly" }, "cougar", "graywolf" }, 200)
ch("bothbears", { "blackbear", "grizzly" }, 150)
ch("deer", { "deer", "muledeer", "elk", "moose" }, 200)
ch("highcountry", { "bighorn", "mountaingoat" }, 150)
ch("plains", { "bison", "pronghorn", "jackrabbit" }, 150)
ch("swamp", { "alligator", "feralhog", "javelina" }, 150)
ch("upland", { "wildturkey", "pheasant", "ruffedgrouse", "bobwhite", "mourningdove" }, 120)
ch("waterfowl", { "mallard", "canadagoose" }, 60)
ch("furbearers", { "redfox", "coyote", "bobcat", "beaver", "muskrat" }, 120)
ch("smallgame", { "graysquirrel", "rabbit", "groundhog", "opossum", "armadillo", "porcupine" }, 80, 5)
ch("grandslam", { "deer", "muledeer", "elk", "moose", "pronghorn", "bighorn", "mountaingoat", "bison" }, 400)

local PREDATORS = { "graywolf", "coyote", "cougar", "bobcat", "redfox", "blackbear", "grizzly", "alligator" }
Hunting.registerChallenge({ id = "ha_predators", name = "IGUI_HA_Ch_predators", desc = "IGUI_HA_ChD_predators", xp = 150,
    test = function(j)
        local n = 0
        for _, g in ipairs(PREDATORS) do
            local s = j.sp and j.sp[g]
            n = n + (s and s.k or 0)
        end
        return math.min(n, 10), 10
    end })

-- every species of this mod and the game's deer, rabbit and raccoon
Hunting.registerChallenge({ id = "ha_naturalist", name = "IGUI_HA_Ch_naturalist", desc = "IGUI_HA_ChD_naturalist", xp = 1000,
    test = function(j)
        local have, need = 0, 0
        local list = { "deer", "rabbit", "raccoon" }
        for id, _ in pairs(HA.catalog or {}) do list[#list + 1] = id end
        for _, g in ipairs(list) do
            need = need + 1
            local s = j.sp and j.sp[g]
            if s and (s.k or 0) > 0 then have = have + 1 end
        end
        return have, need
    end })

-- ========================================================================== the place of a kill

-- the state on the Real USA map (HA_Spawns.lua, server side; in single player both sides have it).
-- Hunting's own hook names the nearest Real USA town first when it can.
Hunting.addPlaceHook(function(x, y)
    local S = HA.Spawns
    if not S or not S.region then return nil end
    local state, country = S.region(x, y)
    if country and state and STATE_NAMES[state] then return STATE_NAMES[state] end
    return nil
end)
