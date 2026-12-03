--***********************************************************************
-- Railroader / RR_WorldObj -- the ONE safe way to remove or move an object we put on a square
-- (owner, 2026-10-14: holes in the ground -- floors gone -- 10-20 tiles from where the train
-- had stood, at two places on the map; a car's wheels drop into them).
--
-- THE ENGINE FACT. A plain IsoObject is POOLED. When a chunk unloads, WorldReuserThread
-- .reuseGridSquares (:121) calls reset() on every object whose class is exactly IsoObject and
-- pushes it into CellLoader.isoObjectCache; CellLoader (:230/:300) pops from that cache to build
-- the objects -- FLOORS first of all -- of the next chunk that streams in. reset() nulls the
-- modData table and the square (IsoObject:2108/:2144). Every hidden object of ours (parked wall,
-- sight walls, the room's roof, floor markers, hold sections, the cab locker, the caboose's
-- anchors) is exactly an IsoObject, so a handle we keep across an unload becomes, a moment later,
-- somebody else's floor somewhere in the loaded area.
--
-- THE TRAP. IsoGridSquare.RemoveTileObject(obj) (one argument) asks safelyRemove, and that path
-- (IsoObjectUtils.safelyRemoveTileObjectFromSquare) removes the object from ITS OWN square,
-- `object.square`, and never looks at the square the call was made on. So `sq:RemoveTileObject(h)`
-- with a stale handle took a floor off a square tens of tiles away: a black, physics-less hole.
-- A MOVE (RemoveTileObject + setSquare + AddTileObject) was worse still: it carried that floor
-- under the train.
--
-- THE RULE. An object is ours to touch only while it is (1) in that square's object list and (2)
-- still carries an rr* modData key -- a reset object has no modData at all. remove() and alive()
-- below check both; nothing in the tree may remove or move a STORED handle without them.
--***********************************************************************

RR = RR or {}
local W = {}
RR.WorldObj = W

W.stats = { removed = 0, refused = 0 }

-- owned(o): the object still carries one of our modData keys (a pooled, reset object does not)
function W.owned(o)
    if not o then return false end
    local ok, res = pcall(function()
        if o.hasModData and not o:hasModData() then return false end
        local md = o:getModData()
        if not md then return false end
        for k in pairs(md) do
            if type(k) == "string" and string.sub(k, 1, 2) == "rr" then return true end
        end
        return false
    end)
    return ok and res == true
end

-- on(sq, o): the object is in that square's object (or special-object) list
function W.on(sq, o)
    if not (sq and o) then return false end
    -- walked with size/get (not contains) so the same code runs on a Java list and a test stub
    local function has(list)
        if not list then return false end
        for i = 0, list:size() - 1 do if list:get(i) == o then return true end end
        return false
    end
    local ok, res = pcall(function()
        if has(sq:getObjects()) then return true end
        return sq.getSpecialObjects ~= nil and has(sq:getSpecialObjects())
    end)
    return ok and res == true
end

-- alive(sq, o): ours, and standing on `sq` (sq nil = on whatever square it says it is on)
function W.alive(sq, o)
    if not o then return false end
    if sq == nil then
        local ok, s = pcall(function() return o:getSquare() end)
        if not ok or s == nil then return false end
        sq = s
    end
    return W.on(sq, o) and W.owned(o)
end

-- remove(sq, o) -> true when it was removed. Refuses (and counts it) anything that is not ours on
-- that square any more. Always the two-argument form on the square that holds it.
function W.remove(sq, o)
    if not W.alive(sq, o) then
        if o then W.stats.refused = W.stats.refused + 1 end
        return false
    end
    if sq == nil then sq = o:getSquare() end
    -- A square whose chunk has gone (unloaded under us -- a teleport, a fast run) still lists the
    -- object, but RemoveTileObject throws there (PolygonalMap2.squareChanged -> PathfindNative reads
    -- square.chunk, NPE, owner 2026-10-16). It leaves with its chunk; every caller already sweeps
    -- its tagged ghosts when a square loads again. Refused and counted, never called.
    local cok, chunk = pcall(function() return sq:getChunk() end)
    if cok and chunk == nil then          -- (a square with no such method is a test stub: carry on)
        W.stats.noChunk = (W.stats.noChunk or 0) + 1
        return false
    end
    local ok = pcall(function() sq:RemoveTileObject(o, false) end)
    if ok then W.stats.removed = W.stats.removed + 1 end
    W._moSq = nil                         -- the square changed: modObjects must look again
    return ok
end

-- modObjects(sq) -> list: the objects of the square that carry ANY modData (run 4 #12, 2026-10-22). Every
-- Events.LoadGridsquare handler of ours looks for its own tag, and each used to walk the whole object
-- list asking every object -- 3-4 walks of every square streamed in, ~9 % of a server's time while a
-- train runs into map nobody has seen. Our tags only ever sit on objects with modData, and those are a
-- handful on the whole map, so the walk is done ONCE per square and every handler reads the (almost
-- always empty) result. Memoised for one frame by the square's identity: the same square cannot load
-- twice in a frame, and a removal through W.remove drops the memo. The list is REUSED -- read it, do not
-- keep it or write to it. W.MOD_OBJECTS = false -> every object is returned (the old walk, for an A/B).
W.MOD_OBJECTS = true
W._mo, W._moSq, W._moFrame, W._frame = {}, nil, -1, 0
W.moWalks, W.moHits = 0, 0
local function hasMod(o) return o:hasModData() end
function W._fastWalk(objs, n, out)
    for i = 0, n - 1 do
        local o = objs:get(i)
        if o and o:hasModData() then out[#out + 1] = o end
    end
end
function W.modObjects(sq)
    local okO, objs = pcall(sq and sq.getObjects, sq)
    if not (okO and objs) then objs = nil end
    local okN, n = false, 0
    if objs then okN, n = pcall(objs.size, objs) end
    if not okN then n = 0 end
    -- the memo also checks the object count: cheap, and it keeps a square that changed under us honest
    if sq ~= nil and sq == W._moSq and W._moFrame == W._frame and n == W._moN then return W._mo end
    local out = W._mo
    for k = #out, 1, -1 do out[k] = nil end
    W._moSq, W._moFrame, W._moN = sq, W._frame, n
    if not objs then return out end
    W.moWalks = W.moWalks + 1
    -- ONE pcall around the walk, not two per object (the walk runs for every square streamed in): an
    -- engine object always answers hasModData; anything that cannot (a test stub) makes the whole walk
    -- fall back to the careful per-object loop below, which hands such an object over (fail open).
    if W.MOD_OBJECTS ~= false and pcall(W._fastWalk, objs, n, out) then
        W.moHits = W.moHits + #out
        return out
    end
    for k = #out, 1, -1 do out[k] = nil end
    for i = 0, n - 1 do
        local okG, o = pcall(objs.get, objs, i)
        if okG and o then
            if W.MOD_OBJECTS == false then
                out[#out + 1] = o
            else
                local okM, m = pcall(hasMod, o)
                if m or not okM then out[#out + 1] = o end
            end
        end
    end
    W.moHits = W.moHits + #out
    return out
end
if Events and Events.OnTick then Events.OnTick.Add(function() W._frame = W._frame + 1 end) end

print("[Railroader] RR_WorldObj.lua: loaded OK (stale handles never remove somebody else's floor)")
