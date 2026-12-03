--***********************************************************************
-- Railroader / RR_SwitchPlace  (put a turnout sprite on a BARE fork)
--
-- Some switches sit where the vanilla map has no turnout tile. Those RR_TrackGraph
-- switches carry a `place` field -- either a single sprite:
--     place = { x, y, z, sprite = "industry_railroad_05_52" }
-- or, for a turnout that is drawn as a MULTI-tile graphic (e.g. Стрелка 2 = _54 + _55),
-- a list placed at per-tile offsets from (x,y):
--     place = { x, y, z, sprites = { {sprite=".._54", dx=0, dy=0}, {sprite=".._55", dx=0, dy=-1} } }
-- This module drops those sprites into the world as their chunks stream in, so the
-- switch is VISIBLE and the context menu can anchor. Idempotent: it never adds a
-- second copy, whether or not the tiles persisted into the save.
--
-- Grounded in B42: sq:AddTileObject(IsoObject.new(sq, "<sprite>", "<sprite>")).
-- Injected via Events.LoadGridsquare as the world loads (SP; MP would also need a
-- transmit).
--
-- THE THREE-ARGUMENT CONSTRUCTOR IS NOT A STYLE CHOICE -- THE TWO-ARGUMENT ONE SHIPS A
-- CRASH (player report, 6l20a, 2026-08-10: "with a shovel in my inventory the switches
-- at Muldraugh Railyard give an error message and can't be moved; drop the shovel and
-- they work"). He was exactly right, and the fault was ours.
--
--     IsoObject(IsoGridSquare, String)            <- what this file used to call
--         this.sprite = IsoSprite.CreateSprite(IsoSpriteManager.instance);
--         this.sprite.LoadFramesNoDirPageSimple(tile);
--         this.square = square;
--
-- It never sets `tile`, never sets `spriteName`, and builds an ANONYMOUS sprite --
-- `new IsoSprite(manager)` leaves `name` null and `id` at its default 20000000 instead
-- of taking the registered tile out of the sprite manager. The tile DRAWS (the frames
-- are loaded), so nothing looks wrong. But the object cannot say what it is:
-- `getSprite():getName()` is nil, and `getSpriteName()` -- which falls back to the
-- sprite's name -- is nil too.
--
-- B42 builds the world context menu in JAVA now, and its per-object pass reads exactly
-- that (ISWorldObjectContextMenuLogic.java:445-451):
--
--     if (doSquare && playerInv.getFirstRecurse(i -> i.hasTag(ItemTag.CLEAR_ASHES)) != null
--             && v.getSprite() != null) {
--         String spriteName = v.getSprite().getName();
--         if (spriteName == null) spriteName = v.getSpriteName();
--         if (spriteName.equals("floors_burnt_01_1") || ...        // <-- NPE
--
-- A SHOVEL carries `base:clearashes` (with diggrave/digplow/takedirt/takedung), so
-- carrying one is what opens that branch -- which is why the bug looked like it was
-- about shovels. It is not: it is about an object of ours with no sprite name. The
-- throw happens in `fetch`, i.e. in ISWorldObjectContextMenu.createMenu:186-188, which
-- is BEFORE the `triggerEvent("OnFillWorldObjectContextMenu", ...)` at :213 that every
-- menu of ours hangs off. So the whole right-click died and the switch entry with it --
-- no Lua of ours could have caught it. "All the other switches work" is the proof: the
-- 16 switches that sit on a REAL vanilla turnout tile were never touched by this file.
--
-- Two more things the same defect was quietly costing, both fixed by the same line:
--   * PERSISTENCE. IsoObject.save writes `sprite.id` (:1322) -- 20000000 for an
--     anonymous sprite -- and IsoObject.load resolves it through the id map (:1044),
--     which has no such entry. So every save/reload of the chunk turned our turnout
--     into a spriteless GHOST, and `hasSprite` (which asks for a name) could not see
--     it, so we placed another one on top. One dead object per chunk load, for as long
--     as the save lived. `sweepGhosts` below clears what those builds left behind.
--   * OUR OWN MENU. RR_SwitchMenu.findSwitchObject matches turnout tiles by sprite
--     name, so it never recognised our placed sprite either; the menu only worked
--     through the exact-`place`-tile branch, and the survivor was turned to face the
--     first object on the square instead of the points.
--
--     IsoObject(IsoGridSquare, String tile, String name)     <- what we call now
--         this.sprite = IsoSpriteManager.instance.getSprite(tile);   // the REAL one
--         this.tile = tile; this.spriteName = tile; this.name = name;
--
-- (`name` is the object name, not the sprite -- it is not serialized, and an unknown
-- one falls back to the plain IsoObject factory at save time, IsoObject:691-694. The
-- mod already places its diesel tanks this way, RR_ServiceDepot:245.)
--***********************************************************************

print("[Railroader] RR_SwitchPlace.lua: loading...")
require("Railroader/RR_TrackGraph")

local SwitchPlace = {}

-- Index each TARGET TILE "x,y,z" -> sprite name, for an O(1) per-square lookup
-- (LoadGridsquare fires for every square that streams in, so this must be cheap).
-- A multi-tile `sprites` list expands to one entry per offset tile.
local INDEX
local XS = {}     -- the x columns any tile stands in: a number test before the string key (run 4 #12)
local function index()
    if INDEX then return INDEX end
    INDEX = {}
    XS = {}
    if not (RR.TrackGraph and RR.TrackGraph.defs) then return INDEX end
    local function add(x, y, z, sprite)
        INDEX[math.floor(x) .. "," .. math.floor(y) .. "," .. math.floor(z or 0)] = sprite
        XS[math.floor(x)] = true
    end
    for _, def in pairs(RR.TrackGraph.defs) do
        for _, sw in ipairs(def.switches or {}) do
            local p = sw.place
            if p then
                if p.sprite then add(p.x, p.y, p.z, p.sprite) end
                if p.sprites then
                    for _, s in ipairs(p.sprites) do
                        add(p.x + (s.dx or 0), p.y + (s.dy or 0), p.z, s.sprite)
                    end
                end
            end
        end
    end
    return INDEX
end

-- The tile name of an object, nil-safe. getSpriteName() rather than
-- getSprite():getName() because the object's own field is the one that survives a
-- constructor that left the sprite anonymous (see the header) -- and for an ordinary
-- map object it falls through to the sprite's name anyway (IsoObject:2242-2244).
local function spriteNameOf(o)
    if not o then return nil end
    local n
    if o.getSpriteName then n = o:getSpriteName() end
    if n then return n end
    local spr = o:getSprite()
    return (spr and spr:getName()) or nil
end

local function hasSprite(sq, sprite)
    local objs = sq:getObjects()
    for i = 0, objs:size() - 1 do
        if spriteNameOf(objs:get(i)) == sprite then return true end
    end
    return false
end

--------------------------------------------------------------------------
-- sweepGhosts(sq): clear the spriteless leftovers of the builds up to 1.1.1.
--
-- Those placed a turnout whose sprite id could not be resolved on reload (header), so
-- a save that has been through this tile carries one invisible, nameless IsoObject per
-- chunk load -- and, being nameless, none of them was ever recognised, so they stacked.
-- They cost a little save and a little RecalcAllWithNeighbours each; nothing reads them.
--
-- DELIBERATELY NARROW, because removing a world object is not a thing to do on a guess:
-- only on the ~45 squares this file itself writes to, and only for an object that has
-- NO SPRITE AT ALL and no container. Everything vanilla puts on a rail tile has a
-- sprite, and the only spriteless objects that can be there are the ones we made.
--------------------------------------------------------------------------
local swept = 0
local function sweepGhosts(sq, key)
    local objs = sq:getObjects()
    local doomed
    for i = 0, objs:size() - 1 do
        local o = objs:get(i)
        if o and o:getSprite() == nil and not o:getContainer() then
            doomed = doomed or {}
            doomed[#doomed + 1] = o
        end
    end
    if not doomed then return end
    for _, o in ipairs(doomed) do
        pcall(function() sq:RemoveTileObject(o) end)
    end
    swept = swept + #doomed
    print("[Railroader] switch tile " .. key .. ": removed " .. #doomed
          .. " spriteless leftover object(s) from an older build (" .. swept .. " so far).")
end

function SwitchPlace.onLoadSquare(sq)
    if RR.MP and RR.MP.blocked() then return end     -- client-side AddTileObject = desync (RR_MP)
    if not sq then return end
    local idx = index()
    -- a column with no switch tile in it (almost every square streamed in) builds no string (run 4 #12)
    if not XS[math.floor(sq:getX())] then return end
    local key = math.floor(sq:getX()) .. "," .. math.floor(sq:getY()) .. "," .. math.floor(sq:getZ())
    local sprite = idx[key]
    if not sprite then return end
    pcall(function() sweepGhosts(sq, key) end)
    if hasSprite(sq, sprite) then return end
    sq:AddTileObject(IsoObject.new(sq, sprite, sprite))
    print("[Railroader] placed switch sprite '" .. sprite .. "' at " .. key)
end

if RR and RR.EventGate then RR.EventGate.onSquare("SwitchPlace", SwitchPlace.onLoadSquare) else Events.LoadGridsquare.Add(SwitchPlace.onLoadSquare) end

-- reindex(): a mod registered or removed its track (RR_TrackReg, PUBLIC_API §3.12), so its switches'
-- `place` tiles join (or leave) the index. The index is built at the FIRST LoadGridsquare, i.e.
-- while the world loads and before OnRailroaderRegisterTrack fires -- so without this a mod's own
-- turnout tiles were never drawn in singleplayer (Mano, 2026-10-21). Squares already loaded get
-- their tile now; the rest get it as they stream in.
function SwitchPlace.reindex()
    INDEX = nil
    if RR.MP and RR.MP.blocked() then return end
    local cell = getCell and getCell()
    if not cell then return end
    for key in pairs(index()) do
        local x, y, z = key:match("^(%-?%d+),(%-?%d+),(%-?%d+)$")
        if x then
            local sq = cell:getGridSquare(tonumber(x), tonumber(y), tonumber(z))
            if sq then pcall(SwitchPlace.onLoadSquare, sq) end
        end
    end
end
if RR and RR.TrackReg and RR.TrackReg.onChange then
    RR.TrackReg.onChange(function() SwitchPlace.reindex() end)
end

RR = RR or {}
RR.SwitchPlace = SwitchPlace
print("[Railroader] RR_SwitchPlace.lua: loaded OK")
return SwitchPlace
