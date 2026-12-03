--***********************************************************************
-- Railroader / RR_ServerHold -- A BOXCAR'S HOLD ON A DEDICATED SERVER (step 5b, 2026-09-27).
--
-- ROLLING_STOCK_DESIGN part XII, audit H1-H9, the owner's decisions 12.4.2 and 12.4 (5b cargo).
-- The singleplayer adapter is client/Railroader/RR_CarHold.lua; the rules are the pure
-- shared/Railroader/RR_Hold.lua, the same for both: ten sections of 100 units, one per tile of
-- the deck, reached from the deck or from a doorway whose door is open, never through the plating.
--
-- WHAT IS DIFFERENT ON A SERVER, AND WHY.
--   * THE SERVER DECIDES, NOBODY'S DISTANCE DOES (decision 12.4.2). The hold is laid out while the
--     car STANDS (after RR_Hold.C.SETTLE) and taken in while it ROLLS -- never because a player
--     walked up or away. A client puts an item into a section by its ADDRESS (ContainerID: the
--     square, the object's index on it, the container's index -- read out of the engine,
--     ContainerID.java:131/429), so the only safe moment to change an address is one nobody is
--     using: a standing car's sections never move.
--   * THE ANCHOR EXISTS ONLY WHILE THE HOLD IS IN. Singleplayer keeps an empty anchor while the
--     sections are out; here it is removed on the lay-out and made again on the take-in, because
--     a client learns an object by `transmitCompleteItemToClients` (appended at the END of its
--     square's list) and forgets one by `transmitRemoveItemFromSquareOnClients` (by index) -- an
--     object re-sent in place would sit at another index on the clients than on the server, and
--     the next removal on that square would take the wrong object off their screens. Add and
--     remove, never re-send.
--   * THE ORDER IS SINGLEPLAYER'S, AND IT IS THE WHOLE TRICK (proven in game with the stand,
--     2026-09-24): a section goes into the world FIRST and is handed its container AFTER; on the
--     way back the container comes OFF first and the section is removed AFTER. The clients are
--     told before each removal (the object still stands where they have it) and after each add.
--   * A CLOSED HOLD FOLLOWS ON A LEASH (RR_Hold.C.LEASH, 30 tiles; the cab locker's number and
--     reason): each carry sends the whole cargo to every client, so it is not done every four
--     tiles as in singleplayer.
--   * THE SERVER NEVER HIDES ANYTHING: doRender is not serialized. Each client hides what it finds
--     (RR_CarHold's multiplayer pass).
--   * A DELETED CAR'S CARGO IS PUT DOWN BESIDE IT (owner, 2026-09-27): /rrcar del, /rrcar cutdel and
--     the car sweep call dump(), which takes every hold object of that car out of the world and lays
--     each item on the ground at RR_Hold.dumpLocal. AddWorldInventoryItem transmits on a server by
--     itself (IsoGridSquare:6440).
--
-- PERSISTED on the car's own animal, singleplayer's keys: rrHoldX/Y/Z (the anchor's tile, while the
-- hold is in) and rrHoldOpen. Objects are tagged rrHoldA = car id (anchor), rrHoldS = car id +
-- rrHoldI = index (sections) and are always re-found BY TAG -- a handle is a corpse after a chunk
-- cycle. A world carried from singleplayer with its hold OUT arrives with an empty anchor beside the
-- sections; the first bind here takes that anchor out.
--
--   RR.ServerHold.enabled       live; false = holds stay as they are (nothing laid out or taken in)
--   RR.ServerHold.dumpFor(u)    the one /rrdump line of a car's hold
--***********************************************************************

if isClient() or not isServer() then return end

require("Railroader/RR_Hold")
require("Railroader/RR_CarInterior")
require("Railroader/RR_CarDoor")
require("Railroader/RR_Body")
require("Railroader/RR_Consist")

if not (RR and RR.WorldObj) then require("Railroader/RR_WorldObj") end   -- stale-handle-safe removal
local SH = {}
RR.ServerHold = SH

SH.enabled = true
SH.EVERY = 6            -- sim ticks between passes over a record (10 Hz; a hold is not a per-frame fact)
SH.SPRITE = "industry_railroad_05_54"      -- singleplayer's, and the cab locker's
SH.TAG_A, SH.TAG_S, SH.TAG_I = "rrHoldA", "rrHoldS", "rrHoldI"
SH.MD_X, SH.MD_Y, SH.MD_Z, SH.MD_OPEN = "rrHoldX", "rrHoldY", "rrHoldZ", "rrHoldOpen"
SH.REOPEN_D = 1.5       -- tiles: a laid-out hold whose car has been put somewhere else is taken in
SH.cars = {}            -- car id -> state
SH.stats = { deploys = 0, stows = 0, carries = 0, created = 0, lost = 0, deferred = 0,
             dumped = 0, dumpedItems = 0, strayAnchors = 0, moved = 0, wide = 0, waits = 0, merged = 0, sweeps = 0 }

local function H() return RR.Hold end
local function Int() return RR.CarInterior end

local function say(fmt, ...)
    if select("#", ...) > 0 then print("[Railroader] server hold: " .. string.format(fmt, ...))
    else print("[Railroader] server hold: " .. tostring(fmt)) end
end

local function sqAt(x, y, z)
    local sq
    pcall(function() sq = getCell():getGridSquare(x, y, z) end)
    return sq
end

local function tag(o, key)
    local v
    pcall(function() if o:hasModData() then v = o:getModData()[key] end end)
    return v
end

-- find(sq, key, id, idx) -> the object on this square tagged key == id (and rrHoldI == idx)
local function find(sq, key, id, idx)
    if not sq then return nil end
    local found
    pcall(function()
        local objs = sq:getObjects()
        for k = 0, objs:size() - 1 do
            local o = objs:get(k)
            if tag(o, key) == id and (idx == nil or tag(o, SH.TAG_I) == idx) then found = o; return end
        end
    end)
    return found
end

-- findNear(x, y, z, r, key, id, idx) -> o, sq   (the first match in the (2r+1)^2 box)
local function findNear(x, y, z, r, key, id, idx)
    for dx = -r, r do
        for dy = -r, r do
            local sq = sqAt(x + dx, y + dy, z)
            local o = sq and find(sq, key, id, idx)
            if o then return o, sq end
        end
    end
    return nil
end

local function dress(c, cap, sq)
    pcall(function()
        c:setCapacity(cap)
        c:setExplored(true)                 -- keep ItemPicker's loot roll out of it
        if sq then c:setSourceGrid(sq) end
    end)
end

local function newContainer(sq, o, cap)
    local c = ItemContainer.new(H().C.TYPE, sq, o)
    dress(c, cap, sq)
    return c
end

local function newObject(sq)
    return IsoObject.new(sq, SH.SPRITE, SH.SPRITE)     -- THREE arguments (hard rule 1)
end

local function attach(o, c)
    if o:getContainerCount() == 0 then o:setContainer(c) else o:addSecondaryContainer(c) end
end

local function tellAdd(o) pcall(function() o:transmitCompleteItemToClients() end) end
local function tellRemove(sq, o) pcall(function() sq:transmitRemoveItemFromSquareOnClients(o) end) end

local function carMdSet(u, key, val)
    if u.animal then pcall(function() u.animal:getModData()[key] = val end) end
end
local function carMdGet(u, key)
    local v
    if u.animal then pcall(function() v = u.animal:getModData()[key] end) end
    return v
end

-- the car's DRAWN pose (a car taken on the other way round faces back) -- the frame the sections
-- are laid out in, the same one a client looks for them in
local function poseOf(rec, i, u, out)
    local p = RR.Body and RR.Body.trainPose and RR.Body.trainPose(rec, i)
    return RR.CarDoor.drawnPose(p, u.f == true, out)
end

local noHold = {}
local function stateFor(u)
    local st = SH.cars[u.id]
    if st and st.kind == u.kind then return st end
    if noHold[u.kind or ""] then return nil end
    local sp = H().spec(u.kind)
    local g = Int().geom(u.kind)
    if not (sp and g) then noHold[u.kind or ""] = true; return nil end
    if not st then st = { id = u.id, open = false, stood = 0 }; SH.cars[u.id] = st end
    st.kind, st.g, st.n, st.cap = u.kind, g, sp.sections, sp.capacity
    return st
end
SH.stateFor = stateFor

local function setAnchorTile(st, u, x, y, z)
    st.ax, st.ay, st.az = x, y, z
    carMdSet(u, SH.MD_X, x); carMdSet(u, SH.MD_Y, y); carMdSet(u, SH.MD_Z, z)
end

--------------------------------------------------------------------------
-- WHERE THE SECTIONS ARE (defect 20, run 4, 2026-10-21/22). A laid-out hold's sections stand where
-- they were PUT; they do not move with the car. Three things move a STANDING car under its hold --
-- a strike that derails it (the wreck pose: ~1.5 tiles off and ~22 deg round), the lift back onto
-- the rails, and a coupling that takes a cut into a train -- and the taking-in used to look for the
-- sections at the car's NEW pose with one tile of slack, handing an EMPTY container to every one it
-- missed: on the testbed five of ten on three cars, the cargo left lying in section objects nobody
-- looked for again. Singleplayer never had it: its stow walks st.secSq, the tiles it laid them on.
-- So, in this order: (1) the tile each section was laid on (st.laid); (2) the car's pose, as
-- before; (3) a WIDE search, the car's length round both, for anything still missing; (4) a square
-- in any of those that is NOT LOADED makes the taking-in WAIT (an unloaded chunk is not evidence of
-- loss -- the cab locker's rule); (5) only a section that is nowhere in loaded ground gets an empty
-- container, said as such. A section of this car the wide search finds and no index claims (an
-- orphan of the old fault, or a duplicate) is a STRAY: its cargo goes into its index's container.
--------------------------------------------------------------------------
SH.WIDE_PAD = 2         -- tiles past the car's half-length that the wide search covers
SH.WAIT_PASSES = 10     -- passes (1 s) between two tries of a taking-in that waits for the ground

local function counts(st)
    local c = st.cnt
    if not c then c = { moved = 0, wide = 0, waits = 0, merged = 0, lost = 0 }; st.cnt = c end
    return c
end

-- wideSweep(st, centres) -> found (list of { o, sq, i }: every section of this car there), unloaded
-- (the first square of that ground that is not loaded, or nil)
local function wideSweep(st, centres)
    local r = math.ceil((st.g and st.g.halfLen) or 7) + SH.WIDE_PAD
    SH.stats.sweeps = SH.stats.sweeps + 1
    local seen, found, unloaded = {}, {}, nil
    for _, c in ipairs(centres) do
        for dx = -r, r do
            for dy = -r, r do
                local x, y = c.x + dx, c.y + dy
                local key = x .. ":" .. y .. ":" .. c.z
                if not seen[key] then
                    seen[key] = true
                    local sq = sqAt(x, y, c.z)
                    if not sq then
                        unloaded = unloaded or { x = x, y = y, z = c.z }
                    else
                        pcall(function()
                            local objs = sq:getObjects()
                            for k = 0, objs:size() - 1 do
                                local o = objs:get(k)
                                if tag(o, SH.TAG_S) == st.id then
                                    found[#found + 1] = { o = o, sq = sq, i = tonumber(tag(o, SH.TAG_I)) }
                                end
                            end
                        end)
                    end
                end
            end
        end
    end
    return found, unloaded
end

local function notLoaded(st, i, t, where)
    st.waitWhy = string.format("%s square %d,%d,%d (%s) is not loaded",
        i and ("section " .. i .. "'s") or "a", t.x, t.y, t.z, where)
    return nil
end

-- locate(st, pose, sweep) -> out, n, extra, unloaded
--   out[i] = { sq, s, where = "laid" | "pose" | nil, moved }; n = how many found NEAR (laid / pose);
--   extra = every OTHER section of this car the wide search found ({ o, sq, i }); unloaded = a
--   square of that search not loaded. nil = WAIT, st.waitWhy says which square.
--   sweep: nil = never; "missing" = when a section is missing near, or a stray is known; "always".
local function locate(st, pose, sweep)
    st.secSq = H().sectionTiles(st.g, st.n, pose, st.secSq or {})
    local out, n, used = {}, 0, {}
    for i = 1, st.n do
        local t, l = st.secSq[i], st.laid and st.laid[i]
        local s, sq, where
        if l then
            if not sqAt(l.x, l.y, l.z) then return notLoaded(st, i, l, "where it was laid out") end
            s, sq = findNear(l.x, l.y, l.z, 1, SH.TAG_S, st.id, i)
            if s then where = "laid" end
        end
        if not s then
            if not sqAt(t.x, t.y, t.z) then return notLoaded(st, i, t, "under the car") end
            s, sq = findNear(t.x, t.y, t.z, 1, SH.TAG_S, st.id, i)
            if s then where = "pose" end
        end
        local e = { sq = sq or sqAt(t.x, t.y, t.z), s = s, where = where }
        if s then
            n = n + 1; used[s] = true
            e.moved = math.abs(sq:getX() - t.x) > 1 or math.abs(sq:getY() - t.y) > 1
        end
        out[i] = e
    end
    local extra, unloaded = {}, nil
    if sweep == "always" or (sweep and (n < st.n or st.wideNext)) then
        local centres = { { x = math.floor(pose.x), y = math.floor(pose.y), z = math.floor(pose.z or 0) } }
        if st.lc then centres[2] = st.lc end
        local found
        found, unloaded = wideSweep(st, centres)
        for _, f in ipairs(found) do if not used[f.o] then extra[#extra + 1] = f end end
    end
    return out, n, extra, unloaded
end

-- fill(out, extra, n) -> n: a missing section taken from what the wide search found, by its index
local function fill(out, extra, n)
    for k = #extra, 1, -1 do
        local f = extra[k]
        local e = f.i and out[f.i]
        if e and not e.s then
            e.s, e.sq, e.where, e.moved = f.o, f.sq, "wide", true
            n = n + 1
            table.remove(extra, k)
        end
    end
    return n
end

-- mergeStrays(st, extra, conts) -> items: each stray's cargo into container conts[its index] (the
-- last one for an index the kind does not have), the stray told off the clients and removed. The
-- caller sends the object carrying `conts` AFTER this, so the moved items need no packets of their own.
local function mergeStrays(st, extra, conts)
    local moved = 0
    for _, f in ipairs(extra) do
        local into = conts[(f.i and conts[f.i]) and f.i or #conts]
        local n = 0
        pcall(function()
            for k = 0, f.o:getContainerCount() - 1 do
                local sc = f.o:getContainerByIndex(k)
                local its = sc:getItems()
                for j = its:size() - 1, 0, -1 do
                    local it = its:get(j)
                    sc:Remove(it)
                    into:AddItem(it)
                    n = n + 1
                end
            end
        end)
        tellRemove(f.sq, f.o)
        pcall(function() f.o:removeAllContainers() end)
        RR.WorldObj.remove(f.sq, f.o)
        moved = moved + n
        say("car %s: a STRAY section %s at %d,%d (an orphan of an earlier fault, or a duplicate) emptied into the hold: %d item(s)",
            tostring(st.id), tostring(f.i), f.sq:getX(), f.sq:getY(), n)
    end
    if #extra > 0 then
        counts(st).merged = counts(st).merged + moved
        SH.stats.merged = SH.stats.merged + moved
    end
    return moved
end

local function anchorConts(o)
    local out = {}
    for k = 0, o:getContainerCount() - 1 do out[k + 1] = o:getContainerByIndex(k) end
    return out
end

local function waitFor(st)
    SH.stats.deferred = SH.stats.deferred + 1
    st.retry = SH.WAIT_PASSES
    if st.waitSaid ~= st.waitWhy then
        st.waitSaid = st.waitWhy
        counts(st).waits = counts(st).waits + 1
        SH.stats.waits = SH.stats.waits + 1
        say("car %s: taking the hold in WAITS -- %s; nothing is replaced, it is tried again",
            tostring(st.id), tostring(st.waitWhy))
    end
    return false
end

-- sections(st, pose) -> list[i] = { sq, s } for the sections standing (s nil where missing), and how
-- many were found; nil when a section square is not loaded (no wide search: a quick read)
local function sections(st, pose)
    local out, n = locate(st, pose, nil)
    return out, n or 0
end

local function keepLaid(st, out, pose)
    st.laid = st.laid or {}
    for i = 1, st.n do
        local e, t = out[i], st.secSq[i]
        local sq = e and e.s and e.sq
        local l = st.laid[i] or {}
        l.x, l.y, l.z = sq and sq:getX() or t.x, sq and sq:getY() or t.y, sq and sq:getZ() or t.z
        st.laid[i] = l
    end
    for k = st.n + 1, #st.laid do st.laid[k] = nil end
    st.lc = { x = math.floor(pose.x), y = math.floor(pose.y), z = math.floor(pose.z or 0) }
end

local function anchorOf(st)
    if not st.ax then return nil end
    local o, sq = findNear(st.ax, st.ay, st.az, 1, SH.TAG_A, st.id)
    return o, sq
end

--------------------------------------------------------------------------
-- bind(st, u, pose) -> true once the car's hold is known in the world: its sections (laid out) or
-- its anchor (taken in), or a fresh anchor with empty containers for a car that never had a hold.
-- An unloaded square is not evidence of loss (the cab locker's rule): it waits.
--------------------------------------------------------------------------
local function bind(st, u, pose)
    local cx, cy, cz = math.floor(pose.x), math.floor(pose.y), math.floor(pose.z or 0)
    if not sqAt(cx, cy, cz) then return false end
    local rx, ry, rz = tonumber(carMdGet(u, SH.MD_X)), tonumber(carMdGet(u, SH.MD_Y)), tonumber(carMdGet(u, SH.MD_Z))
    if rx and not sqAt(rx, ry, rz) then SH.stats.deferred = SH.stats.deferred + 1; return false end
    -- the wide search ALWAYS, here and only here: a bind happens once a session per car, and it is
    -- what finds the cargo an older build left behind in a section nobody looked for (defect 20)
    local secs, nSec, extra, unloaded = locate(st, pose, "always")
    if not secs then SH.stats.deferred = SH.stats.deferred + 1; return false end
    local o, osq
    if rx then o, osq = findNear(rx, ry, rz, 1, SH.TAG_A, st.id) end
    if not o then o, osq = findNear(cx, cy, cz, 2, SH.TAG_A, st.id) end
    if nSec > 0 then
        nSec = fill(secs, extra, nSec)
        if nSec < st.n and unloaded then
            st.waitWhy = string.format("a square %d,%d,%d round the car is not loaded", unloaded.x, unloaded.y, unloaded.z)
            SH.stats.deferred = SH.stats.deferred + 1
            return false
        end
        -- LAID OUT. A singleplayer save keeps an empty anchor beside the sections; here the anchor
        -- exists only while the hold is in, so an EMPTY one goes. One carrying containers is a
        -- fault and stays where it is, said out loud.
        if o then
            if o:getContainerCount() == 0 then
                tellRemove(osq, o); RR.WorldObj.remove(osq, o)
                SH.stats.strayAnchors = SH.stats.strayAnchors + 1
            else
                say("car %s: FAULT -- sections out AND an anchor carrying %d container(s); both kept",
                    tostring(st.id), o:getContainerCount())
            end
        end
        if nSec < st.n then
            say("car %s: FAULT -- the hold is out with %d of %d sections present; the rest are nowhere in loaded ground",
                tostring(st.id), nSec, st.n)
        end
        keepLaid(st, secs, pose)
        st.wideNext = #extra > 0 or nil     -- a stray left over: the taking-in empties it
        st.open, st.ax, st.ay, st.az = true, nil, nil, nil
        st.px, st.py = pose.x, pose.y
    else
        if not o then
            if rx then
                say("car %s: its anchor was not found at %d,%d -- making a new, EMPTY one", tostring(st.id), rx, ry)
                SH.stats.lost = SH.stats.lost + 1
            end
            local sq = sqAt(cx, cy, cz)
            o = newObject(sq)
            o:getModData()[SH.TAG_A] = st.id
            sq:AddTileObject(o)
            for _ = 1, st.n do attach(o, newContainer(sq, o, st.cap)) end
            if #extra > 0 then mergeStrays(st, extra, anchorConts(o)) end
            tellAdd(o)
            osq = sq
            SH.stats.created = SH.stats.created + 1
        else
            local have = o:getContainerCount()
            if have < st.n or #extra > 0 then
                for _ = have + 1, st.n do attach(o, newContainer(osq, o, st.cap)) end
                tellRemove(osq, o); RR.WorldObj.remove(osq, o)
                if #extra > 0 then mergeStrays(st, extra, anchorConts(o)) end
                osq:AddTileObject(o); tellAdd(o)       -- re-sent as a remove and an add, never in place
            end
            for k = 0, o:getContainerCount() - 1 do dress(o:getContainerByIndex(k), st.cap, osq) end
        end
        st.open = false
        setAnchorTile(st, u, osq:getX(), osq:getY(), osq:getZ())
    end
    carMdSet(u, SH.MD_OPEN, st.open)
    st.bound = true
    return true
end
SH.bind = bind

--------------------------------------------------------------------------
-- deploy(st, u, pose): the anchor's containers HANDED to ten sections under the deck; the anchor goes.
--------------------------------------------------------------------------
local function deploy(st, u, pose)
    local o, asq = anchorOf(st)
    if not o then st.bound = false; return false end
    -- the squares UNDER THE CAR, never a neighbour where some older section happens to stand
    local tiles = H().sectionTiles(st.g, st.n, pose, st.secSq or {})
    st.secSq = tiles
    local secs = {}
    for i = 1, st.n do
        local sq = sqAt(tiles[i].x, tiles[i].y, tiles[i].z)
        if not sq then SH.stats.deferred = SH.stats.deferred + 1; return false end
        secs[i] = { sq = sq }
    end
    local held = {}
    for k = 0, o:getContainerCount() - 1 do held[#held + 1] = o:getContainerByIndex(k) end
    while #held < st.n do held[#held + 1] = newContainer(asq, o, st.cap) end
    tellRemove(asq, o)                    -- the clients first, while it still stands where they have it
    o:removeAllContainers()               -- OFF first ...
    asq:RemoveTileObject(o)               -- ... THEN the anchor goes
    for i = 1, st.n do
        local sq, c = secs[i].sq, held[i]
        local okS = pcall(function()
            local s = newObject(sq)
            local md = s:getModData()
            md[SH.TAG_S] = st.id
            md[SH.TAG_I] = i
            sq:AddTileObject(s)           -- in the world FIRST ...
            s:setContainer(c)             -- ... THEN handed the container
            dress(c, st.cap, sq)
            -- more containers than the kind declares (an older, bigger hold): kept, on the last
            -- section, never dropped -- stow gathers every container of every section
            if i == st.n then
                for k = st.n + 1, #held do s:addSecondaryContainer(held[k]); dress(held[k], st.cap, sq) end
            end
            tellAdd(s)
        end)
        if not okS then
            say("car %s: FAULT -- section %d could not be placed", tostring(st.id), i)
            SH.stats.lost = SH.stats.lost + 1
        end
    end
    st.open, st.ax, st.ay, st.az = true, nil, nil, nil
    carMdSet(u, SH.MD_X, nil); carMdSet(u, SH.MD_Y, nil); carMdSet(u, SH.MD_Z, nil)
    carMdSet(u, SH.MD_OPEN, true)
    st.px, st.py = pose.x, pose.y
    keepLaid(st, secs, pose)              -- where they stand now, whatever moves the car after
    SH.stats.deploys = SH.stats.deploys + 1
    return true
end
SH.deploy = deploy

--------------------------------------------------------------------------
-- stow(st, u, pose): a fresh anchor under the car's centre, every section's container handed to it
-- in section order, the sections gone.
--------------------------------------------------------------------------
local function stow(st, u, pose)
    if (st.retry or 0) > 0 then st.retry = st.retry - 1; return false end
    local secs, nNear, extra, unloaded = locate(st, pose, "missing")
    if not secs then return waitFor(st) end
    local n = fill(secs, extra, nNear)
    if n < st.n and unloaded then
        st.waitWhy = string.format("%d section(s) not found near, and a square %d,%d,%d round the car is not loaded",
            st.n - n, unloaded.x, unloaded.y, unloaded.z)
        return waitFor(st)
    end
    local cx, cy, cz = math.floor(pose.x), math.floor(pose.y), math.floor(pose.z or 0)
    local asq = sqAt(cx, cy, cz)
    if not asq then st.waitWhy = "the square under the car is not loaded"; return waitFor(st) end
    -- said once per taking-in: where the sections were sought and where they were found
    local nMoved, nWide, first = 0, 0, nil
    for i = 1, st.n do
        local e = secs[i]
        if e.s and e.moved then
            if e.where == "wide" then nWide = nWide + 1 else nMoved = nMoved + 1 end
            first = first or i
        end
    end
    if first then
        local e, t = secs[first], st.secSq[first]
        say("car %s: the car was moved while its hold was out -- %d section(s) taken in from where they were laid, %d found by the wide search (section %d: sought under the car at %d,%d, found at %d,%d)",
            tostring(st.id), nMoved, nWide, first, t.x, t.y, e.sq:getX(), e.sq:getY())
        local c = counts(st)
        c.moved, c.wide = c.moved + nMoved, c.wide + nWide
        SH.stats.moved, SH.stats.wide = SH.stats.moved + nMoved, SH.stats.wide + nWide
    end
    local o = newObject(asq)
    o:getModData()[SH.TAG_A] = st.id
    asq:AddTileObject(o)
    local more = {}
    for i = 1, st.n do
        local e = secs[i]
        local c
        if e.s then
            local all = {}
            for k = 0, e.s:getContainerCount() - 1 do all[#all + 1] = e.s:getContainerByIndex(k) end
            c = all[1]
            for k = 2, #all do more[#more + 1] = all[k] end
            tellRemove(e.sq, e.s)
            e.s:removeAllContainers()     -- OFF first ...
            e.sq:RemoveTileObject(e.s)    -- ... THEN the section goes
        end
        if not c then
            c = newContainer(asq, o, st.cap)
            SH.stats.lost = SH.stats.lost + 1
            counts(st).lost = counts(st).lost + 1
            say("car %s: FAULT -- section %d is NOWHERE (not where it was laid, not under the car, not in the loaded ground round either); an empty container stands in for it",
                tostring(st.id), i)
        end
        attach(o, c)
        dress(c, st.cap, asq)
    end
    for _, c in ipairs(more) do attach(o, c); dress(c, st.cap, asq) end
    if #extra > 0 then mergeStrays(st, extra, anchorConts(o)) end
    tellAdd(o)
    st.laid, st.lc, st.wideNext, st.waitSaid, st.retry = nil, nil, nil, nil, nil
    st.open = false
    setAnchorTile(st, u, cx, cy, cz)
    carMdSet(u, SH.MD_OPEN, false)
    SH.stats.stows = SH.stats.stows + 1
    return true
end
SH.stow = stow

-- follow(st, u, pose): a closed hold's anchor carried on toward the car, past the LEASH only
local function follow(st, u, pose)
    local cx, cy, cz = math.floor(pose.x), math.floor(pose.y), math.floor(pose.z or 0)
    if not H().lagging(st.ax, st.ay, st.az, cx, cy, cz, H().C.LEASH) then return end
    local to = sqAt(cx, cy, cz)
    if not to then return end
    local o, from = anchorOf(st)
    if not o then st.bound = false; return end
    tellRemove(from, o)
    from:RemoveTileObject(o)
    o:setSquare(to)
    for k = 0, o:getContainerCount() - 1 do o:getContainerByIndex(k):setSourceGrid(to) end
    to:AddTileObject(o)
    tellAdd(o)
    setAnchorTile(st, u, cx, cy, cz)
    SH.stats.carries = SH.stats.carries + 1
end

--------------------------------------------------------------------------
-- update(rec, dt): one pass over a train or a standing cut (RR_ServerTrain calls it every EVERY
-- sim ticks, dt = that many ticks in seconds).
--------------------------------------------------------------------------
local poseScratch = {}
local tilesScratch = {}
-- displaced(st, pose) -> true when a laid section no longer stands within the one tile of slack a
-- client looks for it in (RR_CarHold's multiplayer pass) at the car's pose now. A wreck slides 1.5
-- tiles -- exactly REOPEN_D, so the centre test alone sat on its own threshold -- and turns ~22 deg,
-- which carries the end sections two and three tiles: the ones the testbed lost (defect 20).
local function displaced(st, pose)
    if not st.laid then return false end
    local tiles = H().sectionTiles(st.g, st.n, pose, tilesScratch)
    for i = 1, st.n do
        local l, t = st.laid[i], tiles[i]
        if l and t and (math.abs(l.x - t.x) > 1 or math.abs(l.y - t.y) > 1) then return true end
    end
    return false
end
SH.displaced = displaced

function SH.update(rec, dt)
    -- Task 3.F phase 9a: a caboose's containers' anchor rides on the hold's cadence (RR_ServerCaboose)
    if RR.ServerCaboose and RR.ServerCaboose.update then pcall(RR.ServerCaboose.update, rec, dt) end
    if not (SH.enabled and rec and rec.units and H() and Int() and RR.CarDoor) then return end
    local units = rec.units
    local hi = RR.Train and RR.Train.headIndex and RR.Train.headIndex(rec)
    local v = rec.isCut and 0 or math.abs((rec.drive and rec.drive.v) or 0)
    local standing = v < ((Int().C and Int().C.V_STAND) or 0.05)
    for i = 1, #units do
        local u = units[i]
        if i ~= hi and u.animal and u.id ~= nil then
            local st = stateFor(u)
            local pose = st and poseOf(rec, i, u, poseScratch)
            if st and pose then
                st.stood = standing and ((st.stood or 0) + (dt or 0)) or 0
                if st.bound or bind(st, u, pose) then
                    local want = H().serverWant(standing, st.stood, st.open)
                    if want and st.open and st.px then
                        local mx, my = pose.x - st.px, pose.y - st.py
                        if mx * mx + my * my > SH.REOPEN_D * SH.REOPEN_D or displaced(st, pose) then
                            stow(st, u, pose)
                            st.stood = 0          -- laid out again where it now is, a SETTLE later
                            want = false
                        end
                    end
                    if want and not st.open then deploy(st, u, pose)
                    elseif st.open and not want then stow(st, u, pose) end
                    if not st.open then follow(st, u, pose) end
                end
            end
        end
    end
end

--------------------------------------------------------------------------
-- dump(id, kind, pose, md) -> items put down: a DELETED car's hold (owner, 2026-09-27). Every hold
-- object tagged with this car within the car's length of its centre -- and at the anchor tile its
-- save remembers -- is taken out of the world (the clients told first), and each item is laid on
-- the ground beside the car (RR_Hold.dumpLocal). `md` is the car animal's modData, read BEFORE the
-- animal is removed; `pose` its last pose (an item needs somewhere to fall, a wrong heading only
-- moves where).
--------------------------------------------------------------------------
function SH.dump(id, kind, pose, md)
    if not (id and pose and H() and Int()) then return 0 end
    -- Task 3.F phase 9a: a caboose's cabinets / fridge / tank go down beside it too (RR_ServerCaboose)
    local cab = 0
    if RR.ServerCaboose and RR.ServerCaboose.dump then
        local okC, n = pcall(RR.ServerCaboose.dump, id, kind, pose, md)
        if okC then cab = n or 0 end
    end
    local g = Int().geom(kind)
    local sp = H().spec(kind)
    if not (g and sp) then return 0 end
    local cx, cy, cz = math.floor(pose.x), math.floor(pose.y), math.floor(pose.z or 0)
    local r = math.ceil(g.halfLen) + 2
    local objs = {}
    local function take(sq)
        if not sq then return end
        pcall(function()
            local list = sq:getObjects()
            for k = list:size() - 1, 0, -1 do
                local o = list:get(k)
                if tag(o, SH.TAG_A) == id or tag(o, SH.TAG_S) == id then objs[#objs + 1] = { o = o, sq = sq } end
            end
        end)
    end
    for dx = -r, r do for dy = -r, r do take(sqAt(cx + dx, cy + dy, cz)) end end
    local ax, ay, az = md and tonumber(md[SH.MD_X]), md and tonumber(md[SH.MD_Y]), md and tonumber(md[SH.MD_Z])
    if ax and (math.abs(ax - cx) > r or math.abs(ay - cy) > r or az ~= cz) then
        for dx = -1, 1 do for dy = -1, 1 do take(sqAt(ax + dx, ay + dy, az)) end end
    end
    local items = {}
    for _, e in ipairs(objs) do
        local conts = {}
        pcall(function()
            for k = 0, e.o:getContainerCount() - 1 do conts[#conts + 1] = e.o:getContainerByIndex(k) end
        end)
        tellRemove(e.sq, e.o)
        pcall(function() e.o:removeAllContainers() end)
        RR.WorldObj.remove(e.sq, e.o)
        for _, c in ipairs(conts) do
            pcall(function()
                local its = c:getItems()
                for k = its:size() - 1, 0, -1 do items[#items + 1] = { c = c, it = its:get(k) } end
            end)
        end
    end
    local laid = 0
    for k, e in ipairs(items) do
        local lu, lw = H().dumpLocal(g, sp.sections, k)
        local wx, wy = Int().toWorld(pose, lu, lw)
        local tx, ty = math.floor(wx), math.floor(wy)
        local sq = sqAt(tx, ty, cz) or sqAt(cx, cy, cz)
        if sq and pcall(function()
            e.c:Remove(e.it)
            sq:AddWorldInventoryItem(e.it, wx - tx, wy - ty, 0.0)
        end) then laid = laid + 1 end
    end
    SH.cars[id] = nil
    if #objs > 0 or laid > 0 then
        SH.stats.dumped = SH.stats.dumped + 1
        SH.stats.dumpedItems = SH.stats.dumpedItems + laid
        say("car %s deleted: %d hold object(s) taken out, %d of %d item(s) put down beside it",
            tostring(id), #objs, laid, #items)
    end
    return laid + cab
end

-- dumpUnit(rec, i): the same, for a unit of a record the caller is about to take a car out of
function SH.dumpUnit(rec, i)
    local u = rec and rec.units and rec.units[i]
    if not u then return 0 end
    local pose = poseOf(rec, i, u, {})
    if not pose and u.animal then
        pcall(function() pose = { x = u.animal:getX(), y = u.animal:getY(), z = u.animal:getZ(), dirX = 1, dirY = 0 } end)
    end
    local md
    if u.animal then pcall(function() md = u.animal:getModData() end) end
    return SH.dump(u.id, u.kind, pose, md)
end

-- dumpAnimal(a): the same for a car BODY nobody owns (the car sweep) -- its kind read off its type
function SH.dumpAnimal(a)
    if not a then return 0 end
    local ty, id, md, pose
    pcall(function()
        ty, id, md = a:getAnimalType(), a:getAnimalID(), a:getModData()
        pose = { x = a:getX(), y = a:getY(), z = a:getZ(), dirX = 1, dirY = 0 }
    end)
    local kind
    for k, K in pairs((RR.Consist and RR.Consist.KINDS) or {}) do
        if K.animal ~= nil and K.animal == ty then kind = k end
    end
    if not (kind and id and pose) then return 0 end
    return SH.dump(id, kind, pose, md)
end

-- dumpFor(u) -> " hold=..." for /rrdump (empty for a car with no hold)
-- containers(rec, i, u) -> list[k] = section k's container (nil where a section is missing), st --
-- nil unless the hold is LAID OUT (a standing car). Step 5d: where the server puts a boarder's body.
function SH.containers(rec, i, u)
    local st = stateFor(u)
    if not (st and st.open) then return nil end
    local pose = poseOf(rec, i, u, {})
    local secs = pose and sections(st, pose)
    if not secs then return nil end
    local out = {}
    for k = 1, st.n do
        local s = secs[k] and secs[k].s
        if s then pcall(function() out[k] = s:getContainer() end) end
    end
    return out, st
end

-- bagFor(rec, i, u) -> list[k] = the hold's container k, wherever the hold is now (the anchor's
-- containers while it is in, the sections' while it is out), binding it first if it is new. Step 5e:
-- where the loot of a replaced vanilla car goes. Items put in must be told to the clients by the
-- caller (sendAddItemToContainer): the object carrying the container was sent when it was made.
function SH.bagFor(rec, i, u)
    local st = stateFor(u)
    if not st then return nil end
    local pose = poseOf(rec, i, u, {})
    if not pose then return nil end
    if not st.bound and not bind(st, u, pose) then return nil end
    if st.open then return (SH.containers(rec, i, u)) end
    local o = anchorOf(st)
    if not o then return nil end
    local out = {}
    for k = 0, o:getContainerCount() - 1 do out[k + 1] = o:getContainerByIndex(k) end
    return out
end

function SH.dumpFor(u)
    local st = u and SH.cars[u.id]
    if not st then return "" end
    if not st.bound then return " hold=NOT BOUND" .. (st.waitWhy and (" (" .. st.waitWhy .. ")") or "") end
    -- defect 20's counters: sections taken in from where they were laid after the car moved, found
    -- by the wide search, taking-ins that waited for the ground, items from strays, and LOST
    local c = st.cnt
    local tail = c and string.format(" [moved %d, wide %d, waits %d, merged %d item(s), LOST %d]",
        c.moved, c.wide, c.waits, c.merged, c.lost) or " [moved 0, wide 0, waits 0, merged 0 item(s), LOST 0]"
    if st.open then
        local waiting = st.waitSaid and (" WAITING: " .. st.waitSaid) or ""
        return string.format(" hold=OUT(%d sections)", st.n) .. tail .. waiting
    end
    return string.format(" hold=in(anchor %s,%s,%s)", tostring(st.ax), tostring(st.ay), tostring(st.az)) .. tail
end

function SH.report()
    local s = SH.stats
    print(string.format("[Railroader] server holds: enabled=%s -- laid out %d, taken in %d, anchor carried %d,"
        .. " anchors made %d, deferred %d, LOST %d, stray anchors removed %d, cars dumped %d (%d items);"
        .. " taken in after the car moved %d, by the wide search %d, waits for the ground %d, items from strays %d",
        tostring(SH.enabled), s.deploys, s.stows, s.carries, s.created, s.deferred, s.lost, s.strayAnchors,
        s.dumped, s.dumpedItems, s.moved, s.wide, s.waits, s.merged))
end

print("[Railroader] RR_ServerHold.lua: loaded OK (a boxcar's hold on the server)")

return SH
