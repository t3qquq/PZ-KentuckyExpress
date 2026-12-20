--[[
    Fletcher: wood species. A bow stave cut from a standing tree (right-click it with an axe and a sharp knife: client
    Fletcher/Woods menu, FletcherCutStaveAction below) is that tree's wood, and so is everything made from it: the
    seasoned stave (FL_SeasonBowStave / FL_SeasonLongbowStave: F.OnCreate.copyWood), the limbs and the bow (Seasoning.lua
    F.OnCreate.markWood). The wood changes the bow a little (F.WOODS: damage, range, how fast it wears), on top of
    seasoning and its maker's quality. Staves carved from a long stick or a log, and every bow from before this, are
    mixed hardwood: no wood, the usual stats.
      md.fl_wood   the wood's id (F.WOODS)
    Kentucky's own trees (the eleven the game has) run from tough dogwood and redbud down to soft pine and hemlock.
    Osage orange, yew and hickory don't grow in the game's woods: they come from a story or another mod
    (Fletcher.setWood: an old bowyer's stave, an import). Names: IGUI_Fletcher_Wood_<id>.
]]
require "Fletcher/Core"
local F = Fletcher

-- damage (x), range (+ tiles), wear (x the one-in-N condition loss chance: above 1 wears slower)
F.WOODS = F.WOODS or {}
local W = F.WOODS
W.osage      = { order = 1,  damage = 1.12, range = 2,  wear = 1.4,  rare = true }
W.yew        = { order = 2,  damage = 1.10, range = 3,  wear = 1.25, rare = true }
W.hickory    = { order = 3,  damage = 1.06, range = 1,  wear = 1.6,  rare = true }
W.dogwood    = { order = 4,  damage = 1.05, range = 1,  wear = 1.3 }
W.redbud     = { order = 5,  damage = 1.04, range = 1,  wear = 1.1 }
W.redmaple   = { order = 6,  damage = 1.03, range = 1,  wear = 1.15 }
W.holly      = { order = 7,  damage = 1.02, range = 0,  wear = 1.2 }
W.hawthorn   = { order = 8,  damage = 1.0,  range = 0,  wear = 1.35 }
W.yellowwood = { order = 9,  damage = 1.0,  range = 0,  wear = 1.0 }
W.silverbell = { order = 10, damage = 0.98, range = 0,  wear = 0.95 }
W.riverbirch = { order = 11, damage = 0.96, range = -1, wear = 0.9 }
W.linden     = { order = 12, damage = 0.92, range = -1, wear = 0.8 }
W.pine       = { order = 13, damage = 0.9,  range = -2, wear = 0.75 }
W.hemlock    = { order = 14, damage = 0.9,  range = -2, wear = 0.75 }

-- the game's trees (their sprite sheets e_<name>[JUMBO...]_1) and their wood
F.TREE_WOOD = {
    americanholly = "holly", americanlinden = "linden", canadianhemlock = "hemlock", carolinasilverbell = "silverbell",
    cockspurhawthorn = "hawthorn", dogwood = "dogwood", easternredbud = "redbud", redmaple = "redmaple",
    riverbirch = "riverbirch", virginiapine = "pine", yellowwood = "yellowwood",
}

-- a stave or limbs carries its wood in its name ("Red Maple Bow Stave"); a bow, in its tooltip (MakerMark.lua)
F.WOOD_NAMED = { ["Fletcher.BowStave"] = true, ["Fletcher.BowStaveSeasoned"] = true, ["Fletcher.LongbowStave"] = true,
                 ["Fletcher.LongbowStaveSeasoned"] = true, ["Fletcher.RecurveLimbs"] = true }

-- cutting a stave from a tree: a tree gives one every F.STAVE_CUT.everyHours
F.STAVE_CUT = {
    everyHours = 72,
    kinds = {
        bow = { item = "Fletcher.BowStave", carving = 2, ticks = 400, xp = 10 },
        longbow = { item = "Fletcher.LongbowStave", carving = 4, ticks = 800, xp = 15, recipe = "FL_CarveLongbowStave" },
    },
}

--- Add a wood (another mod's): def = { damage, range, wear, name }. False if taken
function F.registerWood(id, def)
    if type(id) ~= "string" or type(def) ~= "table" or W[id] then return false end
    def.order, def.damage, def.range, def.wear = def.order or 100, def.damage or 1, def.range or 0, def.wear or 1
    W[id] = def
    return true
end

function F.woodName(id)
    local d = W[id or ""]
    if d and d.name then return d.name end
    return getText("IGUI_Fletcher_Wood_" .. tostring(id))
end

--- A wood's effect in one line ("Damage +5%, range +1 tiles, durability +30%"), or nil: shown on the tree's menu,
--- on staves and limbs, and on a bow's tooltip, so a player can tell the woods apart before cutting
function F.woodSpec(id)
    local dmg, rng, wear = F.woodSpecParts(id)
    if not dmg then return nil end
    return getText("IGUI_Fletcher_WoodSpec", dmg, rng, wear)
end

--- A wood's three figures as text ("+5%", "+1", "+30%"), or nil
function F.woodSpecParts(id)
    local d = W[id or ""]
    if not d then return nil end
    local function pct(v)
        local p = math.floor((v - 1) * 100 + 0.5)
        return (p > 0 and "+" or "") .. tostring(p) .. "%"
    end
    return pct(d.damage), (d.range > 0 and "+" or "") .. tostring(d.range), pct(d.wear)
end

--- The woods the game's trees give (not the rare ones), best first
function F.woodList()
    local ids = {}
    for id, d in pairs(W) do
        if not d.rare then ids[#ids + 1] = id end
    end
    table.sort(ids, function(a, b) return W[a].order < W[b].order end)
    return ids
end

--- A wood's tooltip line: its name and effect ("Dogwood wood. Damage +5%, ...")
function F.woodLine(id)
    local spec = F.woodSpec(id)
    if not spec then return nil end
    return getText("IGUI_Fletcher_WoodLine", F.woodName(id)) .. " " .. spec
end

--- A stave's or limbs' tooltip with its wood's effect, after the item's own description (client: the server has no
--- translations). Called when an inventory window lists it (FletchLookRefresh.lua)
function F.refreshWoodTooltip(item)
    local id = F.woodOf(item)
    if not (id and F.WOOD_NAMED[item:getFullType()]) then return end
    local line = F.woodLine(id)
    local base = item:getScriptItem():getTooltip()
    if base and base ~= "" then line = getText(base) .. " " .. line end
    if item:getTooltip() ~= line then item:setTooltip(line) end
end

--- An item's wood id, or nil (mixed hardwood)
function F.woodOf(item)
    if not (item and item.getModData) then return nil end
    local id = item:getModData().fl_wood
    return id and W[id] and id or nil
end

--- An item's wood def, or nil
function F.woodDef(item)
    local id = F.woodOf(item)
    return id and W[id] or nil
end

--- The wood a tree gives (a standing IsoTree), or nil
function F.treeWood(tree)
    local sp = tree and tree.getSprite and tree:getSprite()
    local name = sp and sp:getName()
    local key = name and name:match("^e_([a-z]+)")
    return key and F.TREE_WOOD[key] or nil
end

--- A stave's or limbs' name with its wood ("Red Maple Bow Stave")
function F.nameWood(item)
    local id = F.woodOf(item)
    if not (id and F.WOOD_NAMED[item:getFullType()]) then return end
    item:setName(getText("IGUI_Fletcher_WoodName", F.woodName(id), item:getScriptItem():getDisplayName()))
    item:setCustomName(true)
end

--- Give an item a wood (a story's stave, another mod). False if it isn't a wood
function F.setWood(item, id)
    if not (item and item.getModData and W[id or ""]) then return false end
    local md = item:getModData()
    md.fl_wood = id
    md.fl_skillKey = nil                                         -- (a bow: its stats again, Gear.lua)
    F.nameWood(item)
    if F.isLauncher and F.isLauncher(item) and F.refreshMakerTooltip and not isServer() then F.refreshMakerTooltip(item) end
    return true
end

--- The wood of what went into a craft (the first input with one), or nil
function F.woodIn(items)
    for _, it in ipairs(items) do
        local id = F.woodOf(it)
        if id then return id end
    end
    return nil
end

-- ------------------------------------------------------------------------------------------- cutting a stave
local tags = {}
local function hasTool(inv, tag)
    tags[tag] = tags[tag] or ItemTag.get(ResourceLocation.of(tag))     -- (hasTag takes an ItemTag)
    local t = tags[tag]
    return inv:getFirstEvalRecurse(function(it) return it:hasTag(t) and not it:isBroken() end) ~= nil
end

--- Can this character cut a stave of this kind ("bow" / "longbow") from the tree on (x, y, z) now? true, or false + why
--- (a translation key)
function F.canCutStave(character, x, y, z, kind)
    local k = F.STAVE_CUT.kinds[kind or ""]
    local sq = getCell():getGridSquare(x, y, z)
    local tree = sq and sq:getTree()
    if not (k and tree and F.treeWood(tree)) then return false, "IGUI_Fletcher_CutStave_NoTree" end
    local inv = character:getInventory()
    if not hasTool(inv, "base:choptree") then return false, "IGUI_Fletcher_CutStave_NoAxe" end
    if not hasTool(inv, "base:sharpknife") then return false, "IGUI_Fletcher_CutStave_NoKnife" end
    if character:getPerkLevel(Perks.Carving) < k.carving then return false, "IGUI_Fletcher_CutStave_Skill" end
    if k.recipe and not character:isRecipeKnown(k.recipe) then return false, "IGUI_Fletcher_CutStave_Recipe" end
    local last = tree:hasModData() and tree:getModData().fl_staveAt
    if last and getGameTime():getWorldAgeHours() - last < F.STAVE_CUT.everyHours then return false, "IGUI_Fletcher_CutStave_Cut" end
    return true
end

--- Cut it (where items are decided: single player or the server). Returns the stave
function F.cutStave(character, x, y, z, kind)
    local k = F.STAVE_CUT.kinds[kind or ""]
    local sq = getCell():getGridSquare(x, y, z)
    local tree = sq and sq:getTree()
    local wood = tree and F.treeWood(tree)
    if not (k and wood) then return nil end
    local stave = instanceItem(k.item)
    F.setWood(stave, wood)
    character:getInventory():AddItem(stave)
    if isServer() and sendAddItemToContainer then sendAddItemToContainer(character:getInventory(), stave) end
    tree:getModData().fl_staveAt = getGameTime():getWorldAgeHours()
    if isServer() and tree.transmitModData then tree:transmitModData() end
    if addXp then addXp(character, Perks.Carving, k.xp) else character:getXp():AddXP(Perks.Carving, k.xp) end
    return stave
end

FletcherCutStaveAction = ISBaseTimedAction:derive("FletcherCutStaveAction")

function FletcherCutStaveAction:new(character, x, y, z, kind)
    local o = ISBaseTimedAction.new(self, character)
    o.x, o.y, o.z, o.kind = x, y, z, kind
    o.stopOnWalk, o.stopOnRun = true, true
    o.maxTime = o:getDuration()
    return o
end

function FletcherCutStaveAction:isValid()
    return F.canCutStave(self.character, self.x, self.y, self.z, self.kind) == true
end

function FletcherCutStaveAction:waitToStart()
    self.character:faceLocation(self.x, self.y)
    return self.character:shouldBeTurning()
end

function FletcherCutStaveAction:start()
    self:setActionAnim("SawLog")
    self.sound = self.character:playSound("Sawing")
end

function FletcherCutStaveAction:update()
    self.character:faceLocation(self.x, self.y)
    self.character:setMetabolicTarget(Metabolics.HeavyWork)
end

function FletcherCutStaveAction:stop()
    if self.sound then self.character:stopOrTriggerSound(self.sound) end
    ISBaseTimedAction.stop(self)
end

function FletcherCutStaveAction:perform()
    if self.sound then self.character:stopOrTriggerSound(self.sound) end
    ISBaseTimedAction.perform(self)
end

function FletcherCutStaveAction:complete()
    F.cutStave(self.character, self.x, self.y, self.z, self.kind)
    return true
end

function FletcherCutStaveAction:getDuration()
    if self.character:isTimedActionInstant() then return 1 end
    local k = F.STAVE_CUT.kinds[self.kind or ""]
    return k and k.ticks or 400
end

--- Walk to the tree and cut (the menu's option)
function F.queueCutStave(character, tree, kind)
    local sq = tree:getSquare()
    if luautils and luautils.walkAdj then luautils.walkAdj(character, sq, true) end
    ISTimedActionQueue.add(FletcherCutStaveAction:new(character, sq:getX(), sq:getY(), sq:getZ(), kind))
end

return F
