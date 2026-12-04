--***********************************************************************
-- Railroader / RR_DeckItemsWork -- THINGS ON A CAR'S FLOOR: the vanilla wrappers and the sweep into
-- the hold. ONE definition for both processes (the RR_VanillaCarsWork shape, 2026-09-28): nothing
-- here runs until a process binds W.io and calls W.install().
--   singleplayer (and the client half in multiplayer)  client/Railroader/RR_DeckItemsClient.lua
--   a dedicated server                                  server/Railroader/RR_ServerDeckItems.lua
-- The rules and the numbers are the pure RR_DeckItems; the owner's decisions are in its header and
-- in docs/ROLLING_STOCK_DESIGN.md part XIV.
--
-- PUTTING A THING DOWN. Every way vanilla puts an item on the ground ends in ONE shared function,
-- ISTransferAction.GetDropItemOffset (Drop, a drag to the floor, a weapon dropped to equip another,
-- and on a server TransactionProcessor's own transfer): its third answer is the `height` handed to
-- IsoGridSquare.AddWorldInventoryItem. For a man on a standing car's deck it answers a point on the
-- deck at the deck's height, and tags the item with the car's id. The square it is asked about is
-- picked by getNotFullFloorSquare -- the shared copy here, the client's own copy
-- (ISInventoryTransferAction) in RR_DeckItemsClient -- held to squares that reach the deck.
-- 3D placement (ISDropWorldItemAction) carries its own height; its complete() is wrapped to TAG an
-- item that lands on a deck. A SLEEPING BAG is a moveable: canPlaceMoveable lets only a bag onto a
-- deck (and nothing onto the squares under a deck from outside it), isFreeTile looks past OUR hidden
-- objects (the parked wall's bollards carry BlocksPlacement), and placeMoveableInternal lifts the
-- new object by renderYOffset and tags it. canPickUpMoveable refuses a bag on a deck to anybody not
-- on that deck -- the plating is between them.
--
-- THE SWEEP. W.watch(rec, i, u, standing, pose), called every tick by the binding for every car with
-- a hold, sweeps the deck the tick the car stops standing (RR_DeckItems.watch): every world item at
-- deck height or tagged with the car, every bag tagged with it -> the hold, by RR_DeckItems.plan;
-- no room -> out of an open door, else over capacity into the nearest section.
--   removal of a world item is vanilla's own (ISTransferAction:transferItem's floor branch):
--   transmitRemoveItemFromSquare, removeWorldObject, setWorldItem(nil). A bag goes by
--   transmitRemoveItemFromSquare, which removes a multi-tile object whole (IsoGridSquare:6316).
--
-- io (bound by the process):
--   deckOf(chr) -> rec, i, u, g, pose   the STANDING car whose deck this character is on
--   deckAt(x, y, z) -> rec, i, u, g, pose   the standing car whose deck this point is on
--   findCar(id) -> rec, i, u            a car by its animal id, anywhere
--   poseOf(rec, i, u) -> pose           the car's drawn pose (RR_CarDoor.drawnPose frame)
--   square(x, y, z), containers(rec, i, u) -> list | nil, doorOpen(u, side)
--   added(c, item)                      a server tells the clients (sendAddItemToContainer)
--   tagged(obj)                         a server tells the clients a modData change
--   told(rec, i, u, pose, s)            a sweep happened: s = { n, held, spilled, over, bags }
--***********************************************************************

require "Railroader/RR_DeckItems"

RR = RR or {}
local W = {}
RR.DeckItemsWork = W

W.enabled = true          -- live: false = the floor of a car is out of reach again (the 2026-09-24 rule)
W.io = nil
W.state = {}              -- car id -> { stood = pose }
W.pending = {}            -- "x,y,z" -> first seen ms: squares carrying a tagged thing to look at later
W.ORPHAN_WAIT_MS = 60000  -- a tagged thing whose car is nowhere is put on the ground after this long
W.OUR_TAGS = { "rrWall", "rrHoldA", "rrHoldS", "rrFloor" }    -- hidden objects isFreeTile looks past
W.stats = { drops = 0, placed = 0, bags = 0, refused = 0, sweeps = 0, held = 0, spilled = 0,
            over = 0, lowered = 0, orphans = 0, noHold = 0 }

local function DI() return RR.DeckItems end
local function Int() return RR.CarInterior end
local function TAG() return DI().C.TAG end

local function say(fmt, ...)
    if select("#", ...) > 0 then print("[Railroader] deck items: " .. string.format(fmt, ...))
    else print("[Railroader] deck items: " .. tostring(fmt)) end
end
W.say = say

local function nowMs() return getTimestampMs and getTimestampMs() or 0 end

-- modData reads that never ALLOCATE a table on an object that has none
local function mdOf(o, key)
    if o:hasModData() then return o:getModData()[key] end
    return nil
end
local function tagOf(o)
    if not o then return nil end
    local ok, v = pcall(mdOf, o, TAG())
    return ok and v or nil
end
W.tagOf = tagOf

local function setTag(o, id)
    pcall(function() o:getModData()[TAG()] = id end)
end
W.setTag = setTag

-- flags(item) -> the RR_DeckItems.allowed input for this item
function W.flags(item)
    local f = {}
    pcall(function()
        local t = item:getType()
        f.corpse = (t == "CorpseMale" or t == "CorpseFemale" or t == "CorpseAnimal")
    end)
    pcall(function() f.animal = instanceof(item, "AnimalInventoryItem") == true end)
    pcall(function() f.generator = string.find(item:getFullType(), ".Generator", 1, true) ~= nil end)
    pcall(function()
        if ItemTag and ItemTag.GENERATOR and item:hasTag(ItemTag.GENERATOR) and item:getWorldObjectSprite() then
            f.generator = true
        end
    end)
    pcall(function() f.radio = instanceof(item, "Radio") == true end)
    return f
end

function W.allowedItem(item)
    return item ~= nil and DI().allowed(W.flags(item))
end

local function deckOf(chr)
    if not (W.enabled and W.io and W.io.deckOf and chr) then return nil end
    return W.io.deckOf(chr)
end
W.deckOf = deckOf

-- deckSquare(chr, g, pose, test) -> the square a man on a deck drops onto: his own, then the eight
-- round it, each one reaching the deck and passing vanilla's own test
function W.deckSquare(chr, g, pose, test)
    local cur = chr:getCurrentSquare()
    local cx, cy, cz = math.floor(chr:getX()), math.floor(chr:getY()), math.floor(chr:getZ())
    if cur and DI().dropPoint(g, pose, cur:getX(), cur:getY(), 0.5, 0.5) and test(cur) then return cur end
    for dy = -1, 1 do
        for dx = -1, 1 do
            if dx ~= 0 or dy ~= 0 then
                local sq = W.io.square(cx + dx, cy + dy, cz)
                if sq and DI().dropPoint(g, pose, cx + dx, cy + dy, 0.5, 0.5) and test(sq) then return sq end
            end
        end
    end
    return nil
end

-- moveables ---------------------------------------------------------------------------------------
local function propsOf(o)
    local p = nil
    pcall(function() p = o:getSprite():getProperties() end)
    return p
end

local function has(props, key)
    local v = false
    pcall(function() v = props:has(key) == true end)
    return v
end
local function get(props, key)
    local v = nil
    pcall(function() v = props:get(key) end)
    return v
end

-- `bed` is a FLAG (IsoFlagType.bed, index 53), not a property: PropertyContainer.has(String) looks
-- only at the key/value properties (PropertyContainer:187) and answers false for it, every time.
-- So it is asked by the enum -- vanilla's own way (IsoGridSquare:4031).
local function bedFlag() return IsoFlagType and IsoFlagType.bed or nil end
function W.hasBed(props)
    local f = bedFlag()
    if not (props and f) then return false end
    return has(props, f)
end

-- isBagProps(sprite props) -> a sleeping bag we let onto a deck
function W.isBagProps(props)
    if not props then return false end
    return DI().isBag(W.hasBed(props), get(props, "CustomItem"))
end

-- squareHasBed(sq): the cheap gate before walking a square's objects for a bag
function W.squareHasBed(sq)
    local f = bedFlag()
    if not (sq and f) then return false end
    local v = false
    pcall(function() v = sq:has(f) == true end)
    return v
end

local function isOurs(o)
    if not o then return false end
    for _, k in ipairs(W.OUR_TAGS) do
        local ok, v = pcall(mdOf, o, k)
        if ok and v ~= nil then return true end
    end
    return false
end

-- freeIgnoringOurs(sq): vanilla's isFreeTile with OUR hidden objects taken out of it
function W.freeIgnoringOurs(sq)
    local objs = sq:getObjects()
    for k = 0, objs:size() - 1 do
        local o = objs:get(k)
        local p = propsOf(o)
        if p and not isOurs(o) then
            local cutOrTree = has(p, IsoFlagType and IsoFlagType.canBeCut or "canBeCut") or has(p, "tree")
            local blocks = has(p, "BlocksPlacement") and not has(p, IsoFlagType and IsoFlagType.canBeRemoved or "canBeRemoved")
            if blocks or cutOrTree then return false end
        end
    end
    return true
end

-- tileClear(g, pose, lu, lw): a bag tile centred at (lu, lw) in the car's frame may lie there. Across
-- the car its centre is kept PAD off the side walls (as before); ALONG it, when the kind carries
-- cargo against the end walls (walkLen, the boxcar's crates, owner 2026-10-04), the WHOLE tile must
-- be on the free floor -- a bag is drawn over its tile, and a centre test lets half of it lie inside
-- the crates. A kind with no cargo keeps the centre test to its end walls.
function W.tileClear(g, pose, lu, lw)
    local I = Int()
    local pad = DI().C.PAD
    if math.abs(lw) > g.halfWid - pad then return false end
    local L = I.walkHalf(g)
    if L < g.halfLen then
        local ext = 0.5 * (math.abs(pose.dirX or 1) + math.abs(pose.dirY or 0))
        return math.abs(lu) + ext <= L + 1e-6
    end
    return math.abs(lu) <= L - pad
end

-- gridOnDeck(props, sq, g, pose): every tile of this moveable's sprite grid may lie on the deck
function W.gridOnDeck(self, sq, g, pose)
    local tiles = {}
    local okGrid = pcall(function()
        if self.isMultiSprite and self.sprite then
            local grid = self.sprite:getSpriteGrid()
            local sx = sq:getX() - grid:getSpriteGridPosX(self.sprite)
            local sy = sq:getY() - grid:getSpriteGridPosY(self.sprite)
            for x = 0, grid:getWidth() - 1 do
                for y = 0, grid:getHeight() - 1 do
                    if grid:getSprite(x, y) then tiles[#tiles + 1] = { sx + x, sy + y } end
                end
            end
        end
    end)
    if not okGrid or #tiles == 0 then tiles = { { sq:getX(), sq:getY() } } end
    local I = Int()
    for _, t in ipairs(tiles) do
        local lu, lw = I.toLocal(pose, t[1] + 0.5, t[2] + 0.5)
        if not W.tileClear(g, pose, lu, lw) then return false end
    end
    return true
end

-- tileOnDeck(sq, g, pose): this one tile's centre is on the deck (a grid member's own test)
function W.tileOnDeck(sq, g, pose)
    local lu, lw = Int().toLocal(pose, sq:getX() + 0.5, sq:getY() + 0.5)
    return W.tileClear(g, pose, lu, lw)
end

-- the vanilla wrappers --------------------------------------------------------------------------
W._freeIgnore = false

local function installTransfer()
    local T = ISTransferAction
    if not T or T._rrDeck then return end
    T._rrDeck = true
    local origOffset = T.GetDropItemOffset
    T.GetDropItemOffset = function(character, square, item)
        local _, _, u, g, pose = deckOf(character)
        if g and square and (item == nil or W.allowedItem(item)) then
            local r1, r2 = 0.5, 0.5
            pcall(function() r1, r2 = ZombRandFloat(0.0, 1.0), ZombRandFloat(0.0, 1.0) end)
            local xo, yo = DI().dropPoint(g, pose, square:getX(), square:getY(), r1, r2)
            if xo then
                if item then setTag(item, u.id) end
                W.stats.drops = W.stats.drops + 1
                return xo, yo, DI().zoff(g, pose, square:getZ())
            end
        end
        -- a thing once on a car's floor and put down anywhere else is not that car's any more
        if item and tagOf(item) ~= nil then setTag(item, nil) end
        return origOffset(character, square, item)
    end
    local origSquare = T.getNotFullFloorSquare
    if origSquare then
        T.getNotFullFloorSquare = function(self, character, item, destContainer)
            local _, _, _, g, pose = deckOf(character)
            if g then
                return W.deckSquare(character, g, pose, function(sq)
                    return T:canDropOnFloor(sq, character) and T:floorHasRoomFor(sq, character, item, destContainer)
                end)
            end
            return origSquare(self, character, item, destContainer)
        end
    end
end

local function installMoveables()
    local P = ISMoveableSpriteProps
    if not P or P._rrDeck then return end
    P._rrDeck = true
    local origCan, origFree, origPlace = P.canPlaceMoveable, P.isFreeTile, P.placeMoveableInternal
    local origPick = P.canPickUpMoveable
    P.canPlaceMoveable = function(self, chr, sq, item)
        if not (W.enabled and W.io and sq) then return origCan(self, chr, sq, item) end
        local _, _, _, g, pose = deckOf(chr)
        if g then
            local p = nil
            pcall(function() p = self.sprite:getProperties() end)
            if not (W.isBagProps(p) and W.gridOnDeck(self, sq, g, pose)) then
                W.stats.refused = W.stats.refused + 1
                return false
            end
            W._freeIgnore = true
            local ok, r = pcall(origCan, self, chr, sq, item)
            W._freeIgnore = false
            if ok and r then self.yOffsetCursor = DI().liftPx(g) end
            return (ok and r) and true or false
        end
        -- from outside a car nothing goes onto the squares under its deck: it would stand UNDER it
        if W.io.deckAt then
            local rec = W.io.deckAt(sq:getX() + 0.5, sq:getY() + 0.5, nil)
            if rec then return false end
        end
        return origCan(self, chr, sq, item)
    end
    -- THE PLACEMENT ITSELF ASKS THE INTERNAL TEST, NOT canPlaceMoveable (owner in game 2026-10-03:
    -- the bar ran out and the bag stayed in the inventory). ISMoveableSpriteProps:placeMoveable checks
    -- every tile of the bag with canPlaceMoveableInternal directly, so OUR hidden objects must be
    -- looked past here too -- or the cursor says yes and the placement says no, in silence.
    local origInt = P.canPlaceMoveableInternal
    if origInt then
        P.canPlaceMoveableInternal = function(self, chr, sq, item, ...)
            if W.enabled and W.io and sq and not W._freeIgnore then
                local _, _, _, g, pose = deckOf(chr)
                if g then
                    local p = nil
                    pcall(function() p = self.sprite:getProperties() end)
                    if not (W.isBagProps(p) and W.tileOnDeck(sq, g, pose)) then return false end
                    W._freeIgnore = true
                    local ok, r = pcall(origInt, self, chr, sq, item, ...)
                    W._freeIgnore = false
                    return (ok and r) and true or false
                end
            end
            return origInt(self, chr, sq, item, ...)
        end
    end
    P.isFreeTile = function(self, sq)
        if W._freeIgnore and sq then return W.freeIgnoringOurs(sq) end
        return origFree(self, sq)
    end
    P.placeMoveableInternal = function(self, chr, sq, item, spriteName)
        local r = origPlace(self, chr, sq, item, spriteName)
        local _, _, u, g = deckOf(chr)
        if g and sq then W.liftNew(sq, spriteName, u.id, g)
        elseif sq then W.untagNew(sq, spriteName) end
        return r
    end
    if origPick then
        P.canPickUpMoveable = function(self, chr, sq, obj, ...)
            local id = obj and tagOf(obj)
            if W.enabled and id ~= nil then
                local _, _, u = deckOf(chr)
                if not (u and u.id == id) then return false end
            end
            return origPick(self, chr, sq, obj, ...)
        end
    end
end

-- untagNew(sq, spriteName): a bag placed anywhere but a deck is nobody's floor
function W.untagNew(sq, spriteName)
    local objs = sq:getObjects()
    for k = 0, objs:size() - 1 do
        local o = objs:get(k)
        local name = nil
        pcall(function() name = o:getSpriteName() end)
        if name == spriteName and tagOf(o) ~= nil then
            setTag(o, nil)
            if W.io.tagged then W.io.tagged(o) end
        end
    end
end

-- liftNew(sq, spriteName, id, g): the bag just placed on a deck square -- lifted onto the deck, tagged
function W.liftNew(sq, spriteName, id, g)
    local objs = sq:getObjects()
    local px = DI().liftPx(g)
    for k = 0, objs:size() - 1 do
        local o = objs:get(k)
        local name = nil
        pcall(function() name = o:getSpriteName() end)
        if name == spriteName and tagOf(o) == nil and not instanceof(o, "IsoWorldInventoryObject") then
            setTag(o, id)
            pcall(function() o:setRenderYOffset(px) end)
            if W.io.tagged then W.io.tagged(o) end
            W.stats.placed = W.stats.placed + 1
        end
    end
end

local function installPlace3D()
    local D = ISDropWorldItemAction
    if not D or D._rrDeck or not D.complete then return end
    D._rrDeck = true
    local orig = D.complete
    D.complete = function(self, ...)
        if W.enabled and W.io and W.io.deckAt and self.sq and self.item then
            local x = self.sq:getX() + (tonumber(self.xoffset) or 0)
            local y = self.sq:getY() + (tonumber(self.yoffset) or 0)
            local z = self.sq:getZ() + (tonumber(self.zoffset) or 0)
            local _, _, u = W.io.deckAt(x, y, z)
            if u then setTag(self.item, u.id)
            elseif tagOf(self.item) ~= nil then setTag(self.item, nil) end
        end
        return orig(self, ...)
    end
end

function W.install()
    installTransfer()
    installMoveables()
    installPlace3D()
end

-- the sweep ---------------------------------------------------------------------------------------
local sqScratch = {}

-- floats(sq, z): a world item at z is up off the ground of its square (on a floor, not under it)
function W.floats(sq, z)
    return (tonumber(z) or 0) - sq:getZ() > DI().C.Z_TOL
end

-- collect(g, pose, id, out) -> out (entries), missing (squares not loaded)
function W.collect(g, pose, id, out)
    out = out or {}
    local I = Int()
    local missing = 0
    for _, t in ipairs(DI().squares(g, pose, sqScratch)) do
        local sq = W.io.square(t.x, t.y, t.z)
        if not sq then
            missing = missing + 1
        else
            local wobs = sq:getWorldObjects()
            for k = 0, wobs:size() - 1 do
                local wo = wobs:get(k)
                local item = wo and wo:getItem()
                if item then
                    local x, y, z = wo:getWorldPosX(), wo:getWorldPosY(), wo:getWorldPosZ()
                    local lu, lw = DI().isOn(g, pose, x, y, z)
                    if lu or (tagOf(item) == id and W.floats(sq, z)) then
                        if not lu then lu, lw = I.toLocal(pose, x, y) end
                        out[#out + 1] = { kind = "item", sq = sq, wo = wo, item = item, lu = lu, lw = lw }
                    end
                end
            end
            local objs = sq:getObjects()
            for k = 0, objs:size() - 1 do
                local o = objs:get(k)
                if tagOf(o) == id and not instanceof(o, "IsoWorldInventoryObject") then
                    local p = propsOf(o)
                    local gp = p and get(p, "SpriteGridPos")
                    local lu, lw = I.toLocal(pose, sq:getX() + 0.5, sq:getY() + 0.5)
                    out[#out + 1] = { kind = "bag", sq = sq, obj = o, lu = lu, lw = lw,
                                      primary = (gp == nil or gp == "0,0"),
                                      itemType = p and get(p, "CustomItem") }
                end
            end
        end
    end
    return out, missing
end

local function weightOf(item)
    local w = 0
    pcall(function() w = item:getUnequippedWeight() end)
    if not w or w <= 0 then pcall(function() w = item:getWeight() end) end
    return tonumber(w) or 0
end

local function freeOf(c)
    local f = nil
    pcall(function() f = c:getAvailableWeightCapacity() end)
    if f == nil then pcall(function() f = c:getCapacity() - c:getCapacityWeight() end) end
    return tonumber(f) or 0
end

local function orderFor(g, n)
    local H = RR.Hold
    return function(lu)
        local o = {}
        for i = 1, n do o[i] = i end
        table.sort(o, function(a, b)
            local da, db = math.abs(H.sectionU(g, n, a) - lu), math.abs(H.sectionU(g, n, b) - lu)
            if da ~= db then return da < db end
            return a < b
        end)
        return o
    end
end

-- off the floor: a world item out of the world the way vanilla takes one off the ground
function W.takeItem(e)
    pcall(function() e.sq:transmitRemoveItemFromSquare(e.wo) end)
    pcall(function() e.sq:removeWorldObject(e.wo) end)
    pcall(function() e.item:setWorldItem(nil) end)
end

function W.takeBag(e)
    pcall(function()
        if e.sq:getObjects():contains(e.obj) then e.sq:transmitRemoveItemFromSquare(e.obj) end
    end)
end

local function intoContainer(c, item)
    local ok = pcall(function() c:AddItem(item) end)
    if ok and W.io.added then W.io.added(c, item) end
    return ok
end

-- ground(x, y, z, item): put it on the ground at a world point (a spill, a lowering)
function W.ground(x, y, z, item)
    local sq = W.io.square(math.floor(x), math.floor(y), math.floor(z or 0))
    if not sq then return false end
    local xo, yo = x - math.floor(x), y - math.floor(y)
    local h = 0
    pcall(function() h = sq:getApparentZ(xo, yo) - sq:getZ() end)
    return pcall(function() sq:AddWorldInventoryItem(item, xo, yo, h) end)
end

-- sweep(rec, i, u, pose, why) -> s = { n, held, spilled, over, bags, lowered }
function W.sweep(rec, i, u, pose, why)
    local s = { n = 0, held = 0, spilled = 0, over = 0, bags = 0, lowered = 0 }
    local g = Int().geom(u.kind)
    if not (g and pose and W.io) then return s end
    local entries, missing = W.collect(g, pose, u.id, {})
    -- what each entry becomes in the hold: the item itself, or the bag's own item
    local planned = {}
    for _, e in ipairs(entries) do
        if e.kind == "item" then
            e.inv, e.w = e.item, weightOf(e.item)
            planned[#planned + 1] = e
        elseif e.primary and e.itemType then
            local it = nil
            pcall(function() it = instanceItem(e.itemType) end)
            if it then
                e.inv, e.w = it, weightOf(it)
                planned[#planned + 1] = e
            end
        end
    end
    if #entries == 0 then return s end
    s.n = #planned
    local conts = W.io.containers(rec, i, u)
    local n = conts and #conts or 0
    if n == 0 then
        -- no hold to be had (its ground is not loaded): everything goes down onto the track
        W.stats.noHold = W.stats.noHold + 1
        for _, e in ipairs(entries) do
            if e.kind == "item" then W.takeItem(e) else W.takeBag(e) end
        end
        for _, e in ipairs(planned) do
            setTag(e.inv, nil)
            local x, y = Int().toWorld(pose, e.lu, e.lw)
            if W.ground(x, y, pose.z or 0, e.inv) then s.lowered = s.lowered + 1 end
        end
        W.stats.lowered = W.stats.lowered + s.lowered
        say("car %s moved off (%s) with no hold to be had: %d thing(s) put down on the track", tostring(u.id), tostring(why), s.lowered)
        if W.io.told then W.io.told(rec, i, u, pose, s) end
        return s
    end
    local free = {}
    for k = 1, n do free[k] = conts[k] and freeOf(conts[k]) or -1 end
    local order = orderFor(g, n)
    local assign = DI().plan(planned, free, order)
    local open = function(side) return W.io.doorOpen and W.io.doorOpen(u, side) or false end
    local k = 0
    for j, e in ipairs(planned) do
        if e.kind == "item" then W.takeItem(e) else W.takeBag(e); s.bags = s.bags + 1 end
        setTag(e.inv, nil)
        local into = assign[j] and conts[assign[j]] or nil
        if into then
            intoContainer(into, e.inv)
            s.held = s.held + 1
        else
            -- spilled only out of a SIDE doorway: a car with none (the caboose -- end doors, Task 3.F
            -- phase 4) keeps the overflow in its nearest section, as a boxcar with its doors shut does
            local side = (g.doors and #g.doors > 0) and DI().spillSide(open, e.lw) or nil
            local done = false
            if side then
                k = k + 1
                local su, sw = DI().spillLocal(g, side, e.lu, k)
                local x, y = Int().toWorld(pose, su, sw)
                done = W.ground(x, y, pose.z or 0, e.inv)
                if done then s.spilled = s.spilled + 1 end
            end
            if not done then
                -- both doors shut (or no ground): into the nearest section, over its capacity
                for _, sec in ipairs(order(e.lu)) do
                    if conts[sec] then intoContainer(conts[sec], e.inv); s.over = s.over + 1; break end
                end
            end
        end
    end
    -- the other tiles of a bag (its primary took the whole object with it; anything left goes too)
    for _, e in ipairs(entries) do if e.kind == "bag" and not e.primary then W.takeBag(e) end end
    W.stats.sweeps = W.stats.sweeps + 1
    W.stats.held, W.stats.spilled, W.stats.over = W.stats.held + s.held, W.stats.spilled + s.spilled, W.stats.over + s.over
    W.stats.bags = W.stats.bags + s.bags
    say("car %s moved off (%s): %d thing(s) off the floor -> hold %d, out of the door %d, over capacity %d%s",
        tostring(u.id), tostring(why), s.n, s.held, s.spilled, s.over,
        (missing > 0) and string.format(" (%d square(s) of its deck not loaded)", missing) or "")
    if W.io.told then W.io.told(rec, i, u, pose, s) end
    return s
end

-- watch(rec, i, u, standing, pose): the per-tick hook. Sweeps once, the tick the car stops standing.
function W.watch(rec, i, u, standing, pose)
    if not (W.enabled and W.io and u and u.id ~= nil) then return nil end
    local st = W.state[u.id]
    if not st then st = {}; W.state[u.id] = st end
    st.seen = nowMs()
    local due = DI().watch(st, standing, pose)
    if due then return W.sweep(rec, i, u, due, standing and "moved while standing" or "moved off") end
    return nil
end

-- forget cars not seen for a while (their state is cheap, but the table must not grow for ever)
function W.prune(ms)
    local now = nowMs()
    for id, st in pairs(W.state) do
        if st.seen and now - st.seen > (ms or 10000) then W.state[id] = nil end
    end
end

-- ORPHANS. A tagged thing whose car is not standing over it any more: the car moved off while that
-- square was not loaded. When its square loads it is queued (onLoadSquare), and settled later --
-- never at load time, when the car's own record may not be back yet.
local function key3(x, y, z) return x .. "," .. y .. "," .. z end

-- squareHit(sq): a tagged thing on it -- named, not a closure: this runs for every square streamed in
-- (perf, 2026-10-27; it was two closures a square, its own and squareHasBed's)
local function squareHit(sq)
    local wobs = sq:getWorldObjects()
    for k = 0, wobs:size() - 1 do
        local it = wobs:get(k):getItem()
        if it and tagOf(it) ~= nil then return true end
    end
    local f = bedFlag()
    if f and sq:has(f) == true then
        local objs = sq:getObjects()
        for k = 0, objs:size() - 1 do
            if tagOf(objs:get(k)) ~= nil then return true end
        end
    end
    return false
end
function W.onLoadSquare(sq)
    if not (W.enabled and W.io and sq) then return end
    local ok, hit = pcall(squareHit, sq)
    if ok and hit then
        local k = key3(sq:getX(), sq:getY(), sq:getZ())
        if not W.pending[k] then W.pending[k] = nowMs() end
    end
end

-- settle(): look at the queued squares. A thing still on a standing deck stays; one whose car is found
-- goes into that car's hold; one whose car is nowhere after ORPHAN_WAIT_MS goes down on the ground.
function W.settle()
    if not (W.enabled and W.io) then return end
    local now = nowMs()
    for k, t0 in pairs(W.pending) do
        local x, y, z = k:match("^(-?%d+),(-?%d+),(-?%d+)$")
        x, y, z = tonumber(x), tonumber(y), tonumber(z)
        local sq = x and W.io.square(x, y, z)
        local done = true
        if sq then done = W.settleSquare(sq, now - t0 >= W.ORPHAN_WAIT_MS) end
        if done then W.pending[k] = nil end
    end
end

function W.settleSquare(sq, late)
    local all = true
    local list = {}
    pcall(function()
        local wobs = sq:getWorldObjects()
        for k = 0, wobs:size() - 1 do
            local wo = wobs:get(k)
            local it = wo:getItem()
            local id = it and tagOf(it)
            if id ~= nil then list[#list + 1] = { kind = "item", wo = wo, item = it, id = id } end
        end
        local objs = sq:getObjects()
        for k = 0, objs:size() - 1 do
            local o = objs:get(k)
            local id = tagOf(o)
            if id ~= nil and not instanceof(o, "IsoWorldInventoryObject") then list[#list + 1] = { kind = "bag", obj = o, id = id } end
        end
    end)
    for _, e in ipairs(list) do
        e.sq = sq
        local x, y, z
        if e.kind == "item" then x, y, z = e.wo:getWorldPosX(), e.wo:getWorldPosY(), e.wo:getWorldPosZ()
        else x, y, z = sq:getX() + 0.5, sq:getY() + 0.5, nil end
        local up
        if e.kind == "item" then up = W.floats(sq, z)
        else
            local ry = 0
            pcall(function() ry = e.obj:getRenderYOffset() end)
            up = (tonumber(ry) or 0) > 0.5
        end
        local _, _, du = W.io.deckAt(x, y, z)
        if not up then
            -- on the ground: a thing that once lay on a floor and was put down here by hand
            if e.kind == "item" then setTag(e.item, nil)
            else setTag(e.obj, nil); if W.io.tagged then W.io.tagged(e.obj) end end
        elseif du and du.id == e.id then
            -- where it belongs
        else
            local rec, i, u = W.io.findCar(e.id)
            local pose = rec and W.io.poseOf(rec, i, u)
            local conts = pose and W.io.containers(rec, i, u)
            if conts and #conts > 0 then
                W.orphanIntoHold(e, conts, Int().geom(u.kind), #conts)
            elseif late then
                W.orphanDown(e)
            else
                all = false
            end
        end
    end
    return all
end

function W.orphanIntoHold(e, conts, g, n)
    local inv = e.item
    if e.kind == "item" then
        e.lu, e.lw = 0, 0
        W.takeItem(e)
    else
        local p = propsOf(e.obj)
        local gp = p and get(p, "SpriteGridPos")
        local t = p and get(p, "CustomItem")
        W.takeBag(e)
        if not (t and (gp == nil or gp == "0,0")) then return end
        pcall(function() inv = instanceItem(t) end)
    end
    if not inv then return end
    setTag(inv, nil)
    local free = {}
    for k = 1, n do free[k] = conts[k] and freeOf(conts[k]) or -1 end
    local order = g and orderFor(g, n) or function() local o = {}; for k = 1, n do o[k] = k end; return o end
    local a = DI().plan({ { lu = 0, w = weightOf(inv) } }, free, order)[1]
    local c = conts[a or order(0)[1]]
    if c then intoContainer(c, inv) end
    W.stats.orphans = W.stats.orphans + 1
    say("a thing left on the floor of car %s where it no longer stands: into its hold", tostring(e.id))
end

function W.orphanDown(e)
    if e.kind == "item" then
        local x, y = e.wo:getWorldPosX(), e.wo:getWorldPosY()
        W.takeItem(e)
        setTag(e.item, nil)
        W.ground(x, y, e.sq:getZ(), e.item)
    else
        setTag(e.obj, nil)
        pcall(function() e.obj:setRenderYOffset(0) end)
        if W.io.tagged then W.io.tagged(e.obj) end
    end
    W.stats.lowered = W.stats.lowered + 1
    say("a thing tagged for car %s, which is nowhere: put down on the ground", tostring(e.id))
end

print("[Railroader] RR_DeckItemsWork.lua: loaded OK (the floor of a car: wrappers and the sweep)")

return W
