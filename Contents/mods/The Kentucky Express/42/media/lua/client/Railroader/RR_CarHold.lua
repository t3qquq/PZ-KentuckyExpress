--***********************************************************************
-- Railroader / RR_CarHold -- A BOXCAR'S HOLD IN THE WORLD (singleplayer).
--
-- The adapter over the pure RR_Hold (owner, 2026-09-24; docs/ROLLING_STOCK_DESIGN.md §4.3a).
-- A car whose kind declares `hold` carries SECTIONS (ten) ItemContainers of 100 units.
--
-- WHERE THE ITEMS LIVE. PZ anchors item persistence to a square (IsoAnimal.save writes no
-- inventory -- the cab locker's lesson), so the containers always sit on a real IsoObject on
-- a real square, hidden:
--   * CLOSED (the car rolls, or nobody is near): all of them on ONE anchor object under the
--     car's centre, carried along when the car has left it FOLLOW_SLACK tiles behind -- an
--     AddTileObject per carry, not per tick. Not reachable; the loot panel never shows it.
--   * OPEN (the car stands -- a derailed one too -- and a man is within DEPLOY_R): each
--     container is HANDED to its own section object on the square under section i of the
--     deck. Handed, not copied: IsoObject.setContainer writes c.parent and nothing else, and
--     an item points at its ItemContainer. Proven in game with the RR_SpikeHold stand
--     (2026-09-24): save/reload and chunk cycles in both states, nothing lost or doubled.
--   THE ORDER IS THE WHOLE TRICK (removeFromWorld / addToWorld walk the object's containers
--   through processItems): a section goes into the world FIRST and is handed its container
--   AFTER; on the way back the container is taken OFF first and the section removed AFTER.
--
-- WHO SEES IT. The loot panel scans the 3x3 around a player and would offer any section in
-- it -- through the plating included. So every "rrhold" button vanilla adds is dropped at the
-- "buttonsAdded" stage and ours are added by RR_Hold.reach: from the deck the sections beside
-- him, from a doorway whose door is OPEN the sections it looks onto, nowhere else. The
-- transfer action checks list MEMBERSHIP, never distance (ISInventoryTransferAction:isValid),
-- and luautils.walkToContainer is told not to walk a man to a hold section -- its square is
-- under the car, and the rule already said he reaches it.
--
-- ON THE DECK THE GROUND IS OUT OF REACH (owner, 2026-09-24): while a man stands in a car
-- (or climbs in or out) the loot panel keeps only the hold -- no floor, no corpse under the
-- car, no container under or beside it -- and every action that puts a thing on the ground
-- or takes one off it is refused (installGroundGuard: the transfer to or from the floor, Drop,
-- a world item picked up, 3D placement, a corpse lifted), with one halo.
-- THE CAR'S FLOOR IS NOT THE GROUND (owner, 2026-10-03, part XIV): on a STANDING car's deck he may
-- put a thing down on that car's floor and take it back -- the loot panel keeps its floor button
-- (titled "Car floor", filtered to that floor), Drop and 3D placement land on the deck, and the ground
-- under it stays out of reach. The rules are RR_DeckItemsClient's; the guard asks them.
--
-- HIDDEN by setDoRender(false) (never alpha, per-frame scratch -- RR_ParkedWall 2026-08-13),
-- re-asserted on every bind and on LoadGridsquare (doRender is not serialized).
--
-- PERSISTED on the car's own animal: rrHoldX/Y/Z (the anchor's tile) and rrHoldOpen. Objects
-- are tagged rrHoldA = car id (anchor), rrHoldS = car id + rrHoldI = index (sections), and
-- are always re-found BY TAG on a remembered square -- a Lua handle is a corpse after a chunk
-- cycle.
--
-- ON A CONNECTED CLIENT (step 5b, 2026-09-27, ROLLING_STOCK_DESIGN part XII): the SERVER owns the
-- hold (server/RR_ServerHold.lua) -- it lays the sections out while the car stands and takes them
-- in while it rolls, and every client is sent the objects. This file then only FINDS them (by tag,
-- a tile of slack round RR_Hold.sectionTiles), HIDES them (doRender is not on the wire) and puts
-- the ones this player reaches into his loot panel by RR_Hold.reach -- the same rule. Nothing is
-- built, moved or saved here in multiplayer. Since 2026-11-05 they are found by the engine's own
-- events (arrived / about to be removed / streamed in) and only CHECKED each pass; the search by
-- tag is a slow backstop for a standing car (CH.MP_INDEX, which says why).
-- A DELETED CAR'S CARGO IS PUT DOWN BESIDE IT (owner, 2026-09-27; CH.dumpUnit, called by
-- RR.Cars.deleteLast and RR.Cuts.delete; the server's own is RR_ServerHold.dump).
-- NOT HERE, named: cargo mass.
--
--   RR.CarHold.report()     every hold car: open?, anchor, each section, what you can reach
--   RR.CarHold.enabled      live knob; false = holds stay closed (and are closed now)
--***********************************************************************

RR = RR or {}
if not (RR and RR.WorldObj) then require("Railroader/RR_WorldObj") end   -- stale-handle-safe removal
local CH = {}
RR.CarHold = CH

CH.enabled = true
CH.HIDE = true
CH.SPRITE = "industry_railroad_05_54"      -- bare attachedFloor (the cab locker's tile)
CH.TAG_A, CH.TAG_S, CH.TAG_I = "rrHoldA", "rrHoldS", "rrHoldI"
CH.MD_X, CH.MD_Y, CH.MD_Z, CH.MD_OPEN = "rrHoldX", "rrHoldY", "rrHoldZ", "rrHoldOpen"
CH.WIDE_R = 10          -- tiles: the last search for a lost anchor before a new one is made
CH.FORGET_S = 5.0       -- s: a car not seen this long is dropped from the table (objects stay)
CH.REOPEN_D = 1.5       -- tiles: an open hold whose car has moved this far is re-laid where it is

CH.MP = true            -- live: false stands the hold down on a connected client (the 5a behaviour)
CH.MP_EVERY = 0.5       -- s: how often a connected client looks for the server's sections
-- THE MULTIPLAYER PASS WAS AN 11-14 ms HITCH EVERY HALF SECOND (2026-11-05, the MP testbed's profile:
-- `RR_CarHold OnTick` 0.5-1.7 ms a frame on average, worst 13-28 ms, standing and rolling alike). Every
-- 0.5 s it looked for every section of every car on the 3x3 squares round its tile (and for the anchor on
-- the 5x5 round the car's centre), walking each square's objects and reading two tags off each -- ~1400
-- engine calls a car, and while a train rolls the server has taken every hold IN, so all of it searched
-- for objects that did not exist. The engine already says when one of them comes and goes: a transmitted
-- object fires OnObjectAdded on the client (AddItemToMapPacket.processClient:107), its removal fires
-- OnObjectAboutToBeRemoved (IsoGridSquare.RemoveTileObject:6115, which RemoveItemFromSquarePacket calls),
-- and a square streamed in fires LoadGridsquare. So the sections and anchors are INDEXED by those three
-- (mpSecs / mpAnc), a pass only checks that each indexed object is still on its square and still ours,
-- and the old search is a BACKSTOP: only for a STANDING car (its rigid pose unmoved since the last pass)
-- whose sections are not all known, and at most every MP_MISS_EVERY seconds -- counted from when it
-- stopped, since the server lays a hold out only after it has stood RR_Hold.C.SETTLE.
-- The index also hides an anchor wherever it arrives: one the server carried on its 30-tile leash used to
-- stay drawn on a client (the search only looked round the car's centre) -- a known edge of 5b, closed.
-- CH.MP_INDEX = false -> the 3x3 search for every section every pass, as before (for an A/B).
CH.MP_INDEX = true
CH.MP_MISS_EVERY = 3.0  -- s: the backstop search of a standing car whose sections are not all known
CH.MP_MOVE_EPS = 0.05   -- tiles: a car whose rigid pose moved more than this since the last pass rolls
CH.mpStats = { noted = 0, forgot = 0, stale = 0, checks = 0, searches = 0, found = 0, ancSearches = 0 }
CH.cars = {}            -- car id -> state
CH.stats = { deploys = 0, stows = 0, carries = 0, created = 0, refreshes = 0,
             lost = 0, padded = 0, deferred = 0, edges = 0 }

local function H() return RR.Hold end
local function Int() return RR.CarInterior end

local function mp() return RR.MPClient ~= nil end
local function blocked()
    if mp() then return CH.MP == false end
    if RR.MP and RR.MP.blocked and RR.MP.blocked() then return true end
    return false
end

local function say(fmt, ...)
    if select("#", ...) > 0 then print("[Railroader] hold: " .. string.format(fmt, ...))
    else print("[Railroader] hold: " .. tostring(fmt)) end
end

local function nowMs() return getTimestampMs and getTimestampMs() or 0 end

local function sqAt(x, y, z)
    local cell = getCell()
    return cell and cell:getGridSquare(x, y, z) or nil
end

-- modData reads that never ALLOCATE a table on an object that has none
local function mdGet(o, key)
    if o:hasModData() then return o:getModData()[key] end
    return nil
end
local function tag(o, key)
    local ok, v = pcall(mdGet, o, key)
    return ok and v or nil
end

local function setDR(o) o:setDoRender(false) end
local function hide(o)
    if o and CH.HIDE then pcall(setDR, o) end
end

-- the squares we have hidden something on: "x,y,z" -> true (onLoadSquare's index)
local claimed, claimCount = {}, 0
local function key3(x, y, z) return x .. "," .. y .. "," .. z end          -- for the report
-- a NUMBER, not "x,y,z": onLoadSquare asks it for every square streamed in (thousands a second), and a
-- string per square is garbage per square (run 4 #12). z may be negative (basements).
local function nkey(x, y, z) return ((math.floor(x) * 100000) + math.floor(y)) * 64 + (math.floor(z) + 32) end
local function claim(x, y, z)
    local k = nkey(x, y, z)
    if not claimed[k] then claimed[k] = true; claimCount = claimCount + 1 end
end

-- the car ------------------------------------------------------------------------------------
-- its DRAWN pose, RR_CarInteriorClient's rule: a car turned end for end faces back
local function carPose(u, out)
    local p = u.pose
    if not (p and p.x) then return nil end
    out = out or {}
    out.x, out.y, out.z = p.x, p.y, p.z or 0
    if u.f == true then out.dirX, out.dirY = -(p.dirX or 1), -(p.dirY or 0)
    else out.dirX, out.dirY = p.dirX or 1, p.dirY or 0 end
    return out
end

local function standing(rec)
    if rec.isCut then return true end
    local v = rec.drive and rec.drive.v or 0
    local lim = (Int() and Int().C.V_STAND) or 0.05
    return math.abs(v) < lim
end

-- through RR.Cars.mdOf: a car out of the loaded ground (a virtual car) keeps its row
local function carMd(u)
    if RR.Cars and RR.Cars.mdOf then return RR.Cars.mdOf(u) end
    if not u.animal then return nil end
    local md = nil
    pcall(function() md = u.animal:getModData() end)
    return md
end
local function carMdSet(u, key, val)
    local md = carMd(u)
    if md then md[key] = val end
end
local function carMdGet(u, key)
    local md = carMd(u)
    return md and md[key] or nil
end

-- objects on one square ----------------------------------------------------------------------
-- find(sq, key, id, idx) -> the object tagged key == id (and rrHoldI == idx when given)
local function find(sq, key, id, idx)
    if not sq then return nil end
    local objs = sq:getObjects()
    for k = 0, objs:size() - 1 do
        local o = objs:get(k)
        if tag(o, key) == id and (idx == nil or tag(o, CH.TAG_I) == idx) then return o end
    end
    return nil
end

local function dress(c, cap, sq)
    c:setCapacity(cap)
    c:setExplored(true)                 -- keep ItemPicker's loot roll out of it
    if sq then c:setSourceGrid(sq) end
end

local function newContainer(sq, o, cap)
    local c = ItemContainer.new(H().C.TYPE, sq, o)
    dress(c, cap, sq)
    return c
end

local function newObject(sq)
    return IsoObject.new(sq, CH.SPRITE, CH.SPRITE)     -- THREE arguments (hard rule 1)
end

-- attach(o, c): the first container is `container`, the rest are secondaries, in order
local function attach(o, c)
    if o:getContainerCount() == 0 then o:setContainer(c) else o:addSecondaryContainer(c) end
end

-- the section squares for a pose: out[i] = { x, y, z }
local function sectionTiles(st, pose, out)
    return H().sectionTiles(st.g, st.n, pose, out)       -- RR_Hold's, the server's rule too (5b)
end

-- the anchor ---------------------------------------------------------------------------------
local function anchorOf(st)
    if not st.ax then return nil end
    return find(sqAt(st.ax, st.ay, st.az), CH.TAG_A, st.id)
end

local function searchAnchor(st, cx, cy, cz, r)
    for x = cx - r, cx + r do
        for y = cy - r, cy + r do
            local sq = sqAt(x, y, cz)
            local o = sq and find(sq, CH.TAG_A, st.id)
            if o then return o, x, y end
        end
    end
    return nil
end

local function setAnchorTile(st, u, x, y, z)
    st.ax, st.ay, st.az = x, y, z
    claim(x, y, z)
    carMdSet(u, CH.MD_X, x); carMdSet(u, CH.MD_Y, y); carMdSet(u, CH.MD_Z, z)
end

-- bind(st, u, pose) -> true once the car's hold has been found (or made) in the world
local function bind(st, u, pose)
    local cx, cy, cz = math.floor(pose.x), math.floor(pose.y), math.floor(pose.z or 0)
    local rx, ry, rz = tonumber(carMdGet(u, CH.MD_X)), tonumber(carMdGet(u, CH.MD_Y)), tonumber(carMdGet(u, CH.MD_Z))
    -- wait for the ground: an unloaded chunk is not evidence of loss (the cab locker's rule)
    if not sqAt(cx, cy, cz) then return false end
    if rx and not sqAt(rx, ry, rz) then return false end
    local slack = H().C.FOLLOW_SLACK + 1
    local o, ax, ay, az = nil, nil, nil, nil
    if rx then o, ax, ay = searchAnchor(st, rx, ry, rz, 1); az = rz end
    if not o then o, ax, ay = searchAnchor(st, cx, cy, cz, slack); az = cz end
    -- the sections, wherever the car's own pose puts them (an open hold saved open)
    st.secSq = sectionTiles(st, pose, st.secSq or {})
    local nSec = 0
    for i = 1, st.n do
        local t = st.secSq[i]
        local s = find(sqAt(t.x, t.y, t.z), CH.TAG_S, st.id, i)
        if s then nSec = nSec + 1; hide(s); claim(t.x, t.y, t.z) end
    end
    if not o and rx then
        o, ax, ay = searchAnchor(st, cx, cy, cz, CH.WIDE_R)
        az = cz
        if not o then say("car %s: its anchor was not found at %d,%d or near it -- making a new one",
                          tostring(st.id), rx, ry) end
    end
    if not o then
        local sq = sqAt(cx, cy, cz)
        o = newObject(sq)
        o:getModData()[CH.TAG_A] = st.id
        hide(o)
        sq:AddTileObject(o)
        ax, ay, az = cx, cy, cz
        CH.stats.created = CH.stats.created + 1
        -- a fresh car has a closed hold: every container on the anchor, empty
        if nSec == 0 then
            for _ = 1, st.n do attach(o, newContainer(sq, o, st.cap)) end
        end
        say("car %s: hold made at %d,%d,%d (%d x %d units)", tostring(st.id), cx, cy, cz, st.n, st.cap)
    end
    hide(o)
    setAnchorTile(st, u, ax, ay, az)
    st.open = nSec > 0
    if st.open then st.px, st.py = pose.x, pose.y end
    if nSec > 0 and nSec < st.n then
        say("car %s: FAULT -- the hold is open with %d of %d sections present", tostring(st.id), nSec, st.n)
    end
    if not st.open then
        -- a closed hold with fewer containers than the kind declares is padded, never trimmed
        local sq = sqAt(ax, ay, az)
        local have = o:getContainerCount()
        if have < st.n then
            for _ = have + 1, st.n do attach(o, newContainer(sq, o, st.cap)) end
            CH.stats.padded = CH.stats.padded + (st.n - have)
        end
        for k = 0, o:getContainerCount() - 1 do dress(o:getContainerByIndex(k), st.cap, sq) end
    end
    carMdSet(u, CH.MD_OPEN, st.open)
    st.bound = true
    return true
end

-- open / close -------------------------------------------------------------------------------
local function refreshLoot()
    local p = getPlayer()
    if not p then return end
    local pd = getPlayerData(p:getPlayerNum() or 0)
    local page = pd and pd.lootInventory
    if page then
        CH.stats.refreshes = CH.stats.refreshes + 1
        pcall(function() page:refreshBackpacks() end)
    end
end

local function deploy(st, u, pose)
    local o = anchorOf(st)
    if not o then st.bound = false; return false end
    local tiles = sectionTiles(st, pose, st.secSq or {})
    local sqs = {}
    for i = 1, st.n do
        sqs[i] = sqAt(tiles[i].x, tiles[i].y, tiles[i].z)
        if not sqs[i] then CH.stats.deferred = CH.stats.deferred + 1; return false end
    end
    st.secSq = tiles
    local held = {}
    for k = 0, o:getContainerCount() - 1 do held[#held + 1] = o:getContainerByIndex(k) end
    local asq = sqAt(st.ax, st.ay, st.az)
    while #held < st.n do
        local c = newContainer(asq, o, st.cap)
        held[#held + 1] = c
        CH.stats.padded = CH.stats.padded + 1
    end
    o:removeAllContainers()
    for i = 1, st.n do
        local sq, c = sqs[i], held[i]
        local okS = pcall(function()
            local s = newObject(sq)
            local md = s:getModData()
            md[CH.TAG_S] = st.id
            md[CH.TAG_I] = i
            hide(s)
            sq:AddTileObject(s)          -- in the world FIRST ...
            s:setContainer(c)            -- ... THEN handed the container
            dress(c, st.cap, sq)
            hide(s)
        end)
        if not okS then
            -- give every container not yet handed over back to the anchor, and stop
            for k = i, st.n do attach(o, held[k]); held[k]:setSourceGrid(asq) end
            say("car %s: FAULT -- section %d could not be placed; the rest stay on the anchor", tostring(st.id), i)
            break
        end
        claim(tiles[i].x, tiles[i].y, tiles[i].z)
    end
    for k = st.n + 1, #held do attach(o, held[k]) end   -- more than the kind declares: keep them
    st.open = true
    st.px, st.py = pose.x, pose.y
    carMdSet(u, CH.MD_OPEN, true)
    CH.stats.deploys = CH.stats.deploys + 1
    refreshLoot()
    return true
end

local function stow(st, u)
    local o = anchorOf(st)
    if not o then st.bound = false; return false end
    local secs = {}
    for i = 1, st.n do
        local t = st.secSq and st.secSq[i]
        local sq = t and sqAt(t.x, t.y, t.z)
        if t and not sq then CH.stats.deferred = CH.stats.deferred + 1; return false end
        secs[i] = { sq = sq, s = sq and find(sq, CH.TAG_S, st.id, i) }
    end
    local asq = sqAt(st.ax, st.ay, st.az)
    -- the anchor must be empty to take them back IN ORDER; anything already on it stays first
    for i = 1, st.n do
        local e = secs[i]
        local c = nil
        if e.s then
            c = e.s:getContainer()
            e.s:removeAllContainers()     -- OFF first ...
            e.sq:RemoveTileObject(e.s)    -- ... THEN the section goes
        end
        if not c then
            c = newContainer(asq, o, st.cap)
            CH.stats.lost = CH.stats.lost + 1
            say("car %s: FAULT -- section %d was missing; an empty container stands in for it", tostring(st.id), i)
        end
        attach(o, c)
        c:setSourceGrid(asq)
    end
    hide(o)
    st.open = false
    carMdSet(u, CH.MD_OPEN, false)
    CH.stats.stows = CH.stats.stows + 1
    refreshLoot()
    return true
end

-- carry the closed hold's anchor on toward the car's centre -- or, when the car's own ground is not
-- loaded (a car far down a long train: the window is +-52 tiles round the PLAYER), with the player
-- while it rolls and to the window's edge toward the car when it stands: RR_Hold.followTile, the one
-- rule the caboose's anchor and the body buffer ask too (Drew's report, 2026-10-26 -- the caboose's
-- cabinets stayed in a chunk the car never stood in again).
local function sqLoaded(x, y, z) return sqAt(x, y, z) ~= nil end
local function follow(st, u, pose, moving, close, px, py, pz)
    local cx, cy, cz = math.floor(pose.x), math.floor(pose.y), math.floor(pose.z or 0)
    local tx, ty, tz, mode = H().followTile(cx, cy, cz, px, py, pz, moving, close, sqLoaded, st.ax, st.ay)
    if not tx then return end
    if mode == "edge" then
        if not H().edgeLagging(st.ax, st.ay, st.az, tx, ty, tz) then return end
    elseif not H().lagging(st.ax, st.ay, st.az, tx, ty, tz) then return end
    local to, from = sqAt(tx, ty, tz), sqAt(st.ax, st.ay, st.az)
    if not (to and from) then return end
    local o = find(from, CH.TAG_A, st.id)
    if not o then st.bound = false; return end
    from:RemoveTileObject(o)
    o:setSquare(to)
    for k = 0, o:getContainerCount() - 1 do o:getContainerByIndex(k):setSourceGrid(to) end
    to:AddTileObject(o)
    hide(o)
    setAnchorTile(st, u, tx, ty, tz)
    CH.stats.carries = CH.stats.carries + 1
    if mode == "edge" then CH.stats.edges = CH.stats.edges + 1 end
end

-- the tick -----------------------------------------------------------------------------------
local recs, poseScratch = {}, {}
local reachScratch = {}
local lastReachSig, lastReachN, lastInside = 0, 0, false

local noHold = {}      -- kinds known to have no hold (no spec table built for them per tick)
local function stateFor(u)
    local st = CH.cars[u.id]
    if st and st.kind == u.kind then return st end
    if noHold[u.kind or ""] then return nil end
    local sp = H().spec(u.kind)
    local g = Int().geom(u.kind)
    if not (sp and g) then noHold[u.kind or ""] = true; return nil end
    if not st then
        st = { id = u.id, open = false }
        CH.cars[u.id] = st
    end
    st.kind, st.g, st.n, st.cap = u.kind, g, sp.sections, sp.capacity
    return st
end

-- collect(list) -> n: every loaded car whose kind has a hold, as list[k] = { rec, u, st }.
-- The entries are reused tables: no allocation per tick once the list has grown (v1.0.1).
local function collect(list)
    local n = 0
    if not (RR.Body and RR.Body.records and RR.Cars and RR.Cars.isCar) then return 0 end
    RR.Body.records(recs)
    for _, rec in ipairs(recs) do
        local units = rec.units
        if units then
            for i = 1, #units do
                local u = units[i]
                if (u.animal or u.virt) and u.id ~= nil and RR.Cars.isCar(rec, i) == true then
                    local st = stateFor(u)
                    if st then
                        n = n + 1
                        local e = list[n] or {}
                        e.rec, e.u, e.st = rec, u, st
                        list[n] = e
                    end
                end
            end
        end
    end
    for k = n + 1, #list do list[k].rec, list[k].u, list[k].st = nil, nil, nil end
    return n
end
local cars = {}

-- reachFor(p, u, st, pose, out) -> the section indices this player can reach on this car
local doorU = nil
local function doorOpen(side)
    if RR.CarDoor and RR.CarDoor.passable then return RR.CarDoor.passable(doorU, side) end
    return true
end
local function reachFor(p, u, st, pose, out)
    local lu, lw = Int().toLocal(pose, p:getX(), p:getY())
    local cur = RR.CarInteriorClient and RR.CarInteriorClient.cur
    local inside = cur ~= nil and cur.id == u.id
    doorU = u
    local r = H().reach(st.g, st.n, lu, lw, inside, doorOpen, out)
    doorU = nil
    return r
end

-- THE MULTIPLAYER PASS (5b): find the server's sections, hide them, and say when what this player
-- reaches changed (the loot panel is rebuilt on a square or facing change only). A car's pose here
-- is RR_Body.trainPose -- the RIGID one the server measured too -- in the drawn frame.
local mpLast = 0
local function mpPose(rec, i, u, out)
    return RR.CarDoor.drawnPose(RR.Body.trainPose(rec, i), u.f == true, out)
end

-- THE INDEX (2026-11-05, CH.MP_INDEX above): car id -> { [k] = section object }, car id -> anchor object.
-- Filled by the engine's own events, emptied by them, checked by the pass; a handle is never trusted
-- without that check (a chunk unload takes an object out of the world with no event, and the engine pools
-- it -- RR_WorldObj's rule).
local mpSecs, mpAnc = {}, {}
-- the three tags in one read (a tagged object is ours; everything else answers nil, nil, nil)
local function holdTagsRaw(o)
    if not o:hasModData() then return nil end
    local md = o:getModData()
    return md[CH.TAG_S], md[CH.TAG_I], md[CH.TAG_A]
end
local function holdTags(o)
    local ok, s, i, a = pcall(holdTagsRaw, o)
    if not ok then return nil end
    return s, i, a
end
local function squareOf(o) return o:getSquare() end
local function claimSq(o)
    local ok, sq = pcall(squareOf, o)
    if ok and sq then claim(sq:getX(), sq:getY(), sq:getZ()) end
end
-- noteHold(o) -> true when o is a hold object of ours: hidden and (on a connected client) indexed
local function noteHold(o)
    if not o then return false end
    local s, k, a = holdTags(o)
    if s == nil and a == nil then return false end
    hide(o)
    if mp() then
        if s ~= nil and k ~= nil then
            local t = mpSecs[s]
            if not t then t = {}; mpSecs[s] = t end
            t[k] = o
        elseif a ~= nil then
            mpAnc[a] = o
        end
        CH.mpStats.noted = CH.mpStats.noted + 1
        claimSq(o)
    end
    return true
end
-- mpKnown() -> sections, anchors in the index (the report's numbers; the harness reads them)
function CH.mpKnown()
    local nS, nA = 0, 0
    for _, t in pairs(mpSecs) do for _ in pairs(t) do nS = nS + 1 end end
    for _ in pairs(mpAnc) do nA = nA + 1 end
    return nS, nA
end
function CH.onObjectAdded(o)
    if not (o and mp() and CH.MP ~= false and CH.MP_INDEX ~= false) then return end
    noteHold(o)
end
-- a removal the engine announces is taken out of the index AND out of what the loot panel is handed
-- (CH.reachable reads st.mpSec) at once: a server taking a hold in must not leave this client offering a
-- section that is gone for the half second until the next pass
function CH.onObjectRemoved(o)
    if not (o and mp()) then return end
    local s, k, a = holdTags(o)
    if s ~= nil and k ~= nil then
        local t = mpSecs[s]
        if t and t[k] == o then t[k] = nil; CH.mpStats.forgot = CH.mpStats.forgot + 1 end
        local st = CH.cars[s]
        if st and st.mpSec and st.mpSec[k] == o then st.mpSec[k] = nil end
    elseif a ~= nil and mpAnc[a] == o then
        mpAnc[a] = nil
        CH.mpStats.forgot = CH.mpStats.forgot + 1
    end
end
-- onList(list, o): o is in the engine list (contains on a Java list; a walk on a test stub)
local function onList(list, o)
    if list.contains then return list:contains(o) == true end
    for i = 0, list:size() - 1 do if list:get(i) == o then return true end end
    return false
end
-- holdAlive(o, s, k, a): still on its square's list and still tagged as that section / anchor
local function holdAliveRaw(o, s, k, a)
    local sq = o:getSquare()
    if not sq then return false end
    if not onList(sq:getObjects(), o) then return false end
    if not o:hasModData() then return false end
    local md = o:getModData()
    if s ~= nil then return md[CH.TAG_S] == s and md[CH.TAG_I] == k end
    return md[CH.TAG_A] == a
end
local function holdAlive(o, s, k, a)
    local ok, r = pcall(holdAliveRaw, o, s, k, a)
    return ok and r == true
end
-- the old search for one section: the 3x3 round its tile (the server measured a moment ago)
local function searchSection(st, k)
    local t = st.secSq and st.secSq[k]
    if not t then return nil end
    for dx = -1, 1 do
        for dy = -1, 1 do
            local sq = sqAt(t.x + dx, t.y + dy, t.z)
            local o = sq and find(sq, CH.TAG_S, st.id, k)
            if o then claim(t.x + dx, t.y + dy, t.z); return o end
        end
    end
    return nil
end
-- the anchor of a hold the server has just taken in stands under the car's centre
local function searchAnchorMP(st, pose)
    local cx, cy, cz = math.floor(pose.x), math.floor(pose.y), math.floor(pose.z or 0)
    local found = nil
    for dx = -2, 2 do
        for dy = -2, 2 do
            local sq = sqAt(cx + dx, cy + dy, cz)
            local a = sq and find(sq, CH.TAG_A, st.id)
            if a then hide(a); claim(cx + dx, cy + dy, cz); found = found or a end
        end
    end
    return found
end

local function mpScanOld(st, pose)
    local n = 0
    for k = 1, st.n do
        local o = searchSection(st, k)
        if o then hide(o); n = n + 1 end
        st.mpSec[k] = o
    end
    searchAnchorMP(st, pose)
    return n
end

local function mpScanIndexed(st, pose, now)
    local S = CH.mpStats
    local moved = false
    if st.mpPx ~= nil then
        local dx, dy = pose.x - st.mpPx, pose.y - st.mpPy
        local eps = CH.MP_MOVE_EPS or 0.05
        moved = dx * dx + dy * dy > eps * eps
    end
    st.mpPx, st.mpPy = pose.x, pose.y
    -- a car that rolled: the server has its hold in (or is taking it in) -- nothing to look for. The
    -- backstop's clocks start again from here, which is the whole rule: a rolling car restarts them on
    -- every pass, so it is never searched, and a car that has just stopped waits the stand the server waits
    -- for (SETTLE) before the first search
    if moved then st.mpMissAt, st.mpAncAt = now, now end
    local idx = mpSecs[st.id]
    local n, missing = 0, 0
    for k = 1, st.n do
        local o = idx and idx[k]
        if o then
            S.checks = S.checks + 1
            if holdAlive(o, st.id, k, nil) then hide(o)
            else idx[k] = nil; o = nil; S.stale = S.stale + 1 end
        end
        if o then n = n + 1 else missing = missing + 1 end
        st.mpSec[k] = o
    end
    local every = (CH.MP_MISS_EVERY or 3.0) * 1000
    if missing > 0 and (st.mpMissAt == nil or now - st.mpMissAt >= every) then
        st.mpMissAt = now
        S.searches = S.searches + 1
        for k = 1, st.n do
            if not st.mpSec[k] then
                local o = searchSection(st, k)
                if o then
                    noteHold(o)                     -- hidden, and in the index from now on
                    st.mpSec[k] = o
                    n = n + 1
                    S.found = S.found + 1
                end
            end
        end
    end
    -- the anchor exists only while the hold is IN: indexed by the same events; searched for round the
    -- car's centre only as the same slow backstop, and only while no section stands
    if n == 0 then
        local a = mpAnc[st.id]
        if a then
            S.checks = S.checks + 1
            if holdAlive(a, nil, nil, st.id) then hide(a) else mpAnc[st.id] = nil; a = nil; S.stale = S.stale + 1 end
        end
        if not a and (st.mpAncAt == nil or now - st.mpAncAt >= every) then
            st.mpAncAt = now
            S.ancSearches = S.ancSearches + 1
            local f = searchAnchorMP(st, pose)
            if f then noteHold(f) end
        end
    end
    return n
end

local function mpScan(st, rec, i, u, now)
    local pose = mpPose(rec, i, u, poseScratch)
    if not pose then return end
    st.secSq = sectionTiles(st, pose, st.secSq or {})
    st.mpSec = st.mpSec or {}
    local n
    if CH.MP_INDEX ~= false then n = mpScanIndexed(st, pose, now or nowMs())
    else n = mpScanOld(st, pose) end
    st.open = n > 0
    st.bound = true
end

function CH.mpTick(p)
    local now = nowMs()
    local rescan = now - mpLast >= CH.MP_EVERY * 1000
    if rescan then mpLast = now end
    local sig, nReach = 0, 0
    local seated = RR.Ride and RR.Ride.current
    local nCars = collect(cars)
    for k = 1, nCars do
        local e = cars[k]
        local rec, u, st = e.rec, e.u, e.st
        local i = nil
        for j, x in ipairs(rec.units) do if x == u then i = j; break end end
        if i then
            st.seen = now
            if rescan or not st.bound then mpScan(st, rec, i, u, now) end
            if st.open and not seated then
                local pose = mpPose(rec, i, u, poseScratch)
                if pose then
                    local r = reachFor(p, u, st, pose, reachScratch)
                    for j = 1, #r do
                        nReach = nReach + 1
                        sig = (sig * 131 + (st.id % 100003) * 17 + r[j]) % 2147483647
                    end
                end
            end
        end
    end
    if sig ~= lastReachSig or nReach ~= lastReachN then
        lastReachSig, lastReachN = sig, nReach
        refreshLoot()
    end
    for id, st in pairs(CH.cars) do
        if st.seen and now - st.seen > CH.FORGET_S * 1000 then CH.cars[id] = nil end
    end
    -- the index may hold a car no record lists (its objects arrived first, or it was forgotten above and
    -- its chunk went with it): on the rescan, whatever of it is no longer in the world goes
    if rescan then
        local dead = nil
        for id, t in pairs(mpSecs) do
            if not CH.cars[id] then
                local keep = false
                for k, o in pairs(t) do
                    if holdAlive(o, id, k, nil) then keep = true else dead = dead or {}; dead[#dead + 1] = { t = t, k = k } end
                end
                if not keep then dead = dead or {}; dead[#dead + 1] = { id = id } end
            end
        end
        for id, o in pairs(mpAnc) do
            if not CH.cars[id] and not holdAlive(o, nil, nil, id) then dead = dead or {}; dead[#dead + 1] = { anc = id } end
        end
        if dead then
            for _, d in ipairs(dead) do
                if d.t then d.t[d.k] = nil elseif d.id ~= nil then mpSecs[d.id] = nil else mpAnc[d.anc] = nil end
            end
        end
    end
end

function CH.tick()
    -- no car near any player (RR_Near, 2026-11-04): a hold far away has its sections and its anchor in
    -- unloaded ground, nothing to lay out, take in or follow; the next near tick picks every car up again
    -- (its states are refreshed before the forget pass below, so none is dropped for the gap)
    local N = RR.Near
    if N and N.idle() then return end
    if not (H() and Int()) then return end
    local p = getPlayer()
    if blocked() or not p then return end
    if mp() then return CH.mpTick(p) end
    local now = nowMs()
    local px, py = p:getX(), p:getY()
    local pz = (p.getZ and p:getZ()) or 0
    local aboardId = RR.CarInteriorClient and RR.CarInteriorClient.cur and RR.CarInteriorClient.cur.id
    local seated = RR.Ride and RR.Ride.current
    local sig, nReach = 0, 0
    local nCars = collect(cars)
    for k = 1, nCars do
        local e = cars[k]
        local rec, u, st = e.rec, e.u, e.st
        local pose = carPose(u, poseScratch)
        if pose then
            st.seen = now
            if st.bound or bind(st, u, pose) then
                local dx, dy = px - pose.x, py - pose.y
                local want = CH.enabled and H().wantOpen(standing(rec), math.sqrt(dx * dx + dy * dy), st.open)
                -- an open hold whose car has been put somewhere else while standing (a wreck
                -- lifted back onto the rails) closes, and opens again where the car now is
                if want and st.open and st.px then
                    local mx, my = pose.x - st.px, pose.y - st.py
                    if mx * mx + my * my > CH.REOPEN_D * CH.REOPEN_D then want = false end
                end
                if want and not st.open then deploy(st, u, pose)
                elseif st.open and not want then stow(st, u) end
                if not st.open then follow(st, u, pose, not standing(rec), aboardId == u.id, px, py, pz)
                elseif not seated then
                    local r = reachFor(p, u, st, pose, reachScratch)
                    for j = 1, #r do
                        nReach = nReach + 1
                        sig = (sig * 131 + (st.id % 100003) * 17 + r[j]) % 2147483647
                    end
                end
            end
        end
    end
    -- the loot panel rebuilds when he changes square or facing; a door sliding open, a climb
    -- or the hold opening changes what he reaches without either, so say so
    local ins = CH.insideCar(p)
    if sig ~= lastReachSig or nReach ~= lastReachN or ins ~= lastInside then
        lastReachSig, lastReachN, lastInside = sig, nReach, ins
        refreshLoot()
    end
    for id, st in pairs(CH.cars) do
        if st.seen and now - st.seen > CH.FORGET_S * 1000 then CH.cars[id] = nil end
    end
end

-- containers(u) -> the car's hold as a list of ItemContainers in SECTION ORDER (1 = the first
-- tile of the deck), or nil and why. Binds the hold first (a fresh car gets its anchor and its
-- empty containers here). Open or closed, the list is the same containers -- a section hands
-- its container to the deck, it does not copy it. For a caller that loads a car in one go
-- (RR_VanillaCarsPlace: the vanilla crates' loot, Part XI V-2c).
function CH.containers(u)
    if mp() then return nil, "multiplayer: the server owns the hold (RR_ServerHold)" end
    if blocked() or not (H() and Int()) then return nil, "no hold here (multiplayer, or modules missing)" end
    local st = u and u.id ~= nil and stateFor(u)
    if not st then return nil, "this car has no hold" end
    local pose = carPose(u, {})
    if not pose then return nil, "the car has no pose yet" end
    if not st.bound and not bind(st, u, pose) then return nil, "its ground is not loaded" end
    local out = {}
    if st.open then
        for i = 1, st.n do
            local t = st.secSq and st.secSq[i]
            local o = t and find(sqAt(t.x, t.y, t.z), CH.TAG_S, st.id, i)
            out[i] = o and o:getContainer() or nil
        end
    else
        local o = anchorOf(st)
        if not o then return nil, "its anchor was not found" end
        for k = 0, o:getContainerCount() - 1 do out[k + 1] = o:getContainerByIndex(k) end
    end
    return out
end

-- the loot panel -----------------------------------------------------------------------------
local function isHold(c)
    local t = nil
    pcall(function() t = c and c:getType() end)
    return H() ~= nil and t == H().C.TYPE
end
CH.isHold = isHold

local function isFloorC(c)
    local t = nil
    pcall(function() t = c and c:getType() end)
    return t == "floor"
end

-- insideCar(p): is this player on a car's deck (or climbing in or out of one)?
function CH.insideCar(p)
    local Cl = RR.CarInteriorClient
    if not (Cl and p) or p ~= getPlayer() then return false end
    return Cl.cur ~= nil or Cl.climb ~= nil
end

-- THE GROUND GUARD. Every way of putting a thing on the ground or taking one off it goes
-- through one of these timed actions; each is refused while he is on a deck, with one halo
-- at most every GUARD_SAY_S. The loot panel above already hides the floor, but a queued
-- action, a drag, the Drop entry, a world item or a corpse clicked under the deck do not
-- ask the panel.
CH.GUARD_SAY_S = 2.0
CH.guarded = 0
local lastSay = 0
local function refuseGround(p, key)
    CH.guarded = CH.guarded + 1
    local now = nowMs()
    if now - lastSay > CH.GUARD_SAY_S * 1000 and HaloTextHelper then
        lastSay = now
        pcall(HaloTextHelper.addBadText, p, getText(key or "IGUI_RR_HoldNoGround"))
    end
    return false
end

-- THE CAR'S FLOOR IS NOT THE GROUND (owner, 2026-10-03, ROLLING_STOCK_DESIGN part XIV): a man on a
-- STANDING car's deck may put a thing down on its floor and take it back (RR_DeckItemsClient decides
-- what lies on which floor). The ground under the deck stays out of reach. test(self, p) -> nil to let
-- the action run, or the halo key it is refused with.
local function DIC() return RR.DeckItemsClient end
local function deckOK() return RR.DeckItemsWork and RR.DeckItemsWork.enabled and DIC() ~= nil end

local function guardValid(cls, test)
    if not (cls and cls.isValid) or cls._rrHoldGuard then return end
    cls._rrHoldGuard = true
    local orig = cls.isValid
    cls.isValid = function(self, ...)
        local p = self.character
        if CH.enabled and not blocked() and p then
            local key = test(self, p)
            if key then return refuseGround(p, key) end
        end
        return orig(self, ...)
    end
end

local function insideOnly(self, p) return CH.insideCar(p) and "IGUI_RR_HoldNoGround" or nil end

-- a transfer to or from the floor
local function transferTest(self, p)
    local src, dst = isFloorC(self.srcContainer), isFloorC(self.destContainer)
    if not (src or dst) then return nil end
    local inside = CH.insideCar(p)
    if not deckOK() then return inside and "IGUI_RR_HoldNoGround" or nil end
    if src then
        local wo = nil
        pcall(function() wo = self.item:getWorldItem() end)
        if wo and not DIC().mayTouch(p, wo) then return "IGUI_RR_HoldNoGround" end
        if inside and not wo then return "IGUI_RR_HoldNoGround" end
    end
    if dst and inside then
        -- (owner, 2026-10-03) thrown down in a car = into the hold: newInventoryTransferAction
        -- already redirected it to a section; a transfer still aimed at the floor found no room
        if not RR.DeckItemsWork.deckOf(p) then return "IGUI_RR_HoldNoGround" end
        return "IGUI_RR_HoldFull"
    end
    return nil
end

-- a world item picked up off the ground (or off a car's floor)
local function grabTest(self, p)
    if not deckOK() then return insideOnly(self, p) end
    if self.item and not DIC().mayTouch(p, self.item) then return "IGUI_RR_HoldNoGround" end
    return nil
end

-- the 3D placement cursor: onto his own car's floor only, at its height
local function placeTest(self, p)
    if not CH.insideCar(p) then return nil end
    if not deckOK() or not self.sq then return "IGUI_RR_HoldNoGround" end
    local x = self.sq:getX() + (tonumber(self.xoffset) or 0)
    local y = self.sq:getY() + (tonumber(self.yoffset) or 0)
    local z = self.sq:getZ() + (tonumber(self.zoffset) or 0)
    if not RR.DeckItemsWork.allowedItem(self.item) then return "IGUI_RR_DeckNoPlace" end
    if not DIC().mayPlaceAt(p, self.item, x, y, z) then return "IGUI_RR_HoldNoGround" end
    return nil
end

-- a corpse: the one on the GROUND under the car stays out of reach; one lying on the car's own floor,
-- at about his height (a zombie killed in the caboose, owner 2026-10-15), is his to lift
CH.CORPSE_DZ = 0.3
local function corpseZ(b) return b:getZ() end
local function corpseTest(self, p)
    if not CH.insideCar(p) then return nil end
    local b = self.corpseBody
    local ok, bz = false, nil
    if b then ok, bz = pcall(corpseZ, b) end
    if ok and bz and math.abs((tonumber(bz) or 0) - (tonumber(p:getZ()) or 0)) <= CH.CORPSE_DZ then return nil end
    return "IGUI_RR_HoldNoGround"
end
CH.corpseTest = corpseTest

function CH.installGroundGuard()
    guardValid(ISInventoryTransferAction, transferTest)
    guardValid(ISGrabItemAction, grabTest)          -- a world item picked up
    guardValid(ISDropWorldItemAction, placeTest)    -- the 3D placement cursor
    guardValid(ISExtendedPlacementAction, insideOnly) -- moving a placed item
    guardValid(ISGrabCorpseAction, corpseTest)      -- a corpse lifted from under the car
    -- the Drop entry: said once at the click, not by the action a tick later
    if ISInventoryPaneContextMenu and ISInventoryPaneContextMenu.dropItem and not CH._dropWrapped then
        CH._dropWrapped = true
        local origDrop = ISInventoryPaneContextMenu.dropItem
        ISInventoryPaneContextMenu.dropItem = function(item, player)
            local p = getSpecificPlayer(player)
            if CH.enabled and not blocked() and CH.insideCar(p) then
                if not (deckOK() and RR.DeckItemsWork.deckOf(p)) then return refuseGround(p) end
                if not CH.pickSection(p, item) then return refuseGround(p, "IGUI_RR_HoldFull") end
            end
            return origDrop(item, player)
        end
    end
    -- THROWN DOWN IN A CAR GOES INTO THE HOLD (owner, 2026-10-03): every way vanilla throws a thing
    -- out of his inventory or a bag he carries onto the floor -- Drop, a drag onto the floor -- builds
    -- its transfer here. On a standing car's deck the floor becomes the nearest hold section with
    -- room. (Placing a thing with the 3D cursor and laying out a sleeping bag still put it ON the
    -- floor, RR_DeckItems -- and those are what slide into the hold when the car moves off.)
    local U = ISInventoryTransferUtil
    if U and U.newInventoryTransferAction and not CH._xferWrapped then
        CH._xferWrapped = true
        local origNew = U.newInventoryTransferAction
        U.newInventoryTransferAction = function(character, item, src, dest, ...)
            if CH.enabled and not blocked() and isFloorC(dest) and CH.insideCar(character)
               and deckOK() and RR.DeckItemsWork.deckOf(character) then
                local c = CH.pickSection(character, item)
                if c then dest = c; CH.redirected = (CH.redirected or 0) + 1 end
            end
            return origNew(character, item, src, dest, ...)
        end
    end
end

-- reachable(p, add) -> add = { {c, i, d}, ... }: every hold section this player reaches now, on
-- every open hold (d = how far along the car the section is from him). The loot panel's buttons,
-- and since 2026-10-03 where a thing he throws down in a car goes (part XIV: the hold is the car's
-- floor in the loot panel).
function CH.reachable(p, add)
    add = add or {}
    if not (CH.enabled and p and not (RR.Ride and RR.Ride.current) and H() and Int()) then return add end
    local nCars = collect(cars)
    for j = 1, nCars do
        local u, st = cars[j].u, cars[j].st
        local pose = nil
        if st.bound and st.open and st.secSq then
            if mp() then
                local rec, i = cars[j].rec, nil
                for x, v in ipairs(rec.units) do if v == u then i = x; break end end
                pose = i and mpPose(rec, i, u, poseScratch) or nil
            else
                pose = carPose(u, poseScratch)
            end
        end
        if pose then
            local lu = Int().toLocal(pose, p:getX(), p:getY())
            for _, k in ipairs(reachFor(p, u, st, pose, reachScratch)) do
                local s
                if mp() then s = st.mpSec and st.mpSec[k]
                else
                    local t = st.secSq[k]
                    s = t and find(sqAt(t.x, t.y, t.z), CH.TAG_S, st.id, k)
                end
                local c = s and s:getContainer()
                if c then add[#add + 1] = { c = c, i = k, d = math.abs(H().sectionU(st.g, st.n, k) - lu) } end
            end
        end
    end
    return add
end

-- pickSection(p, item) -> the reachable section nearest him with room for it, or nil
function CH.pickSection(p, item)
    local best = nil
    for _, e in ipairs(CH.reachable(p, {})) do
        local room = false
        pcall(function() room = e.c:hasRoomFor(p, item) == true end)
        if room and (not best or e.d < best.d) then best = e end
    end
    return best and best.c or nil
end

local function onRefresh(page, stage)
    if stage ~= "buttonsAdded" then return end
    if not (page and page.backpacks and page.onCharacter == false and H() and Int()) then return end
    if blocked() then return end
    local p = getSpecificPlayer(page.player or 0)
    if not p then return end
    -- ours to add: every section this player reaches, on every open hold
    local add = CH.reachable(p, {})
    -- the caboose's cabinets and fridge (Task 3.F phase 4): on ONE hidden anchor under the car, shown
    -- only to a man aboard that caboose (RR_CabooseFixClient.lootFor) -- and every anchor's buttons
    -- are dropped below, so nobody standing beside one sees a car's cupboards in the 3x3
    local fix = RR.CabooseFixClient
    local fixAdd = (fix and fix.lootFor) and fix.lootFor(p, {}) or {}
    -- ON THE DECK THE GROUND IS OUT OF REACH (owner, 2026-09-24): no floor, no corpse under
    -- the car, no container under or beside it -- only the hold. Vanilla's own buttons for
    -- all of those go; ours stay.
    local inside = CH.enabled and CH.insideCar(p)
    local doomed, keep, floorAt = {}, #add + #fixAdd, nil
    local dic = deckOK() and DIC() or nil
    for i = 1, #page.backpacks do
        local c = page.backpacks[i] and page.backpacks[i].inventory
        -- part XIV: on a standing car's deck its FLOOR stays (filtered to that floor by
        -- RR_DeckItemsClient), and so does a bag lying on it; from the ground a bag on a deck goes
        -- unless he reaches it from an open doorway
        local keepIt
        if dic then keepIt = dic.keepButton(p, c, inside) else keepIt = not inside end
        doomed[i] = isHold(c) or (fix and fix.isOurs and fix.isOurs(c))
                    or (RR.BodyBuffer and RR.BodyBuffer.isOurs(c)) or not keepIt
        if not doomed[i] then keep = keep + 1 end
        if not floorAt and isFloorC(c) then floorAt = i end
    end
    -- vanilla nil-indexes an empty list (:1902): with nothing else to show, the floor button
    -- stays -- and the transfer guard below refuses anything moved to or from it
    if keep == 0 then
        if not floorAt then return end
        doomed[floorAt] = false
    end
    local changed = false
    for i = #page.backpacks, 1, -1 do
        if doomed[i] then
            local b = page.backpacks[i]
            pcall(function() page.containerButtonPanel:removeChild(b) end)
            if page.buttonPool then table.insert(page.buttonPool, b) end
            table.remove(page.backpacks, i)
            changed = true
        end
    end
    local icon = ContainerButtonIcons and ContainerButtonIcons.crate or nil
    for _, e in ipairs(add) do
        local name = getText("IGUI_RR_HoldSection", e.i)
        if pcall(function() page:addContainerButton(e.c, icon, name, name) end) then changed = true end
    end
    for _, e in ipairs(fixAdd) do
        if pcall(function() page:addContainerButton(e.c, nil, e.name, e.name) end) then changed = true end
    end
    if not changed then return end
    for i, b in ipairs(page.backpacks) do
        pcall(function() b:setY(((i - 1) * page.buttonSize) - 1) end)
    end
end

-- a hold section's square is under the car: the rule above already decided he reaches it,
-- so vanilla must not walk him to it (luautils.walkToContainer: DistToProper < 2 or a path)
local function wrapWalk()
    if CH._walkWrapped or not (luautils and luautils.walkToContainer) then return end
    CH._walkWrapped = true
    local orig = luautils.walkToContainer
    luautils.walkToContainer = function(container, playerNum)
        if CH.enabled and isHold(container) then return true end
        return orig(container, playerNum)
    end
end

-- THE CLICK LANDED ON THE MIRRORED CONTAINER (owner, 2026-10-12: in the middle of a caboose, a click on
-- the top container button selected the bottom one, the second the second from the bottom). Vanilla's
-- ISInventoryPage.onBackpackMouseUp selects TWICE with the same button object: ISButton.onMouseUp ->
-- onclick -> selectContainer -> refreshBackpacks, and then `page:onBackpackClick(self)` again. The refresh
-- recycles every button through the pool, so the second call reads whatever container that OBJECT holds
-- now. Vanilla rebuilds in the same order and never notices; our onRefresh above drops the buttons of
-- the containers vanilla finds under the car and re-adds ours, which reshuffles the objects -- and the
-- second selection lands elsewhere. So the click remembers the container it was pressed on, and the
-- second half (the drop and the select) goes to the button holding THAT container.
CH.FIX_CLICK = true
CH.stats.clicksHeld = 0
function CH.wrapBackpackClick()
    if CH._clickWrapped or not (ISInventoryPage and ISInventoryPage.onBackpackMouseUp and ISButton) then return end
    CH._clickWrapped = true
    local orig = ISInventoryPage.onBackpackMouseUp
    ISInventoryPage.onBackpackMouseUp = function(self, x, y)
        if not CH.FIX_CLICK then return orig(self, x, y) end
        if not self.pressed and not ISMouseDrag.dragging then return end
        local inv = self.inventory
        ISButton.onMouseUp(self, x, y)
        local page = self.parent and self.parent.parent
        if not page then return end
        local b = self
        if self.inventory ~= inv then
            b = nil
            for _, bb in ipairs(page.backpacks or {}) do
                if bb.inventory == inv then b = bb; break end
            end
            CH.stats.clicksHeld = CH.stats.clicksHeld + 1
            if not b then return end
        end
        if page:dropItemsInContainer(b) then return end
        page:onBackpackClick(b)
    end
end
CH.wrapBackpackClick()

-- a square streamed in: every hold object of ours on it comes back DRAWN (doRender is not saved) and is
-- hidden again -- and on a connected client indexed (CH.MP_INDEX: a section the server laid out while this
-- client was elsewhere arrives with its chunk, not as a transmitted object). Only the square's modData
-- objects are looked at (RR_WorldObj.modObjects, the list the gate's dispatcher has just walked; the
-- handler is registered modOnly, so a square with none never reaches here). It used to look only at the
-- squares this session had claimed -- which a fresh load has none of, so a hold object nothing re-bound
-- stayed drawn.
function CH.onLoadSquare(sq)
    if not sq then return end
    local list = RR.WorldObj.modObjects(sq)          -- required at the top of this file
    for k = 1, #list do noteHold(list[k]) end
end

-- THE CARGO OF A DELETED CAR (owner, 2026-09-27): every hold object of this car -- the sections
-- under its deck, the anchor its save remembers -- out of the world, and each item put down beside
-- the car at RR_Hold.dumpLocal. Singleplayer's; the server's is RR_ServerHold.dump.
function CH.dumpUnit(rec, i)
    if mp() or not (H() and Int()) then return 0 end
    local u = rec and rec.units and rec.units[i]
    if not (u and u.id ~= nil) then return 0 end
    local g, sp = Int().geom(u.kind), H().spec(u.kind)
    local pose = carPose(u, {})
    if not (g and sp and pose) then return 0 end
    local cx, cy, cz = math.floor(pose.x), math.floor(pose.y), math.floor(pose.z or 0)
    local r = math.ceil(g.halfLen) + 2
    local objs = {}
    local function take(sq)
        if not sq then return end
        local list = sq:getObjects()
        for k = list:size() - 1, 0, -1 do
            local o = list:get(k)
            if tag(o, CH.TAG_A) == u.id or tag(o, CH.TAG_S) == u.id then objs[#objs + 1] = { o = o, sq = sq } end
        end
    end
    for dx = -r, r do for dy = -r, r do pcall(take, sqAt(cx + dx, cy + dy, cz)) end end
    local ax, ay, az = tonumber(carMdGet(u, CH.MD_X)), tonumber(carMdGet(u, CH.MD_Y)), tonumber(carMdGet(u, CH.MD_Z))
    if ax and (math.abs(ax - cx) > r or math.abs(ay - cy) > r or az ~= cz) then
        for dx = -1, 1 do for dy = -1, 1 do pcall(take, sqAt(ax + dx, ay + dy, az)) end end
    end
    local items = {}
    for _, e in ipairs(objs) do
        local conts = {}
        for k = 0, e.o:getContainerCount() - 1 do conts[#conts + 1] = e.o:getContainerByIndex(k) end
        pcall(function() e.o:removeAllContainers() end)
        RR.WorldObj.remove(e.sq, e.o)
        for _, c in ipairs(conts) do
            local its = c:getItems()
            for k = its:size() - 1, 0, -1 do items[#items + 1] = { c = c, it = its:get(k) } end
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
    CH.cars[u.id] = nil
    if #objs > 0 or laid > 0 then
        say("car %s deleted: %d hold object(s) taken out, %d of %d item(s) put down beside it",
            tostring(u.id), #objs, laid, #items)
    end
    return laid
end

-- report -------------------------------------------------------------------------------------
local function drawnOf(o)
    local d = nil
    pcall(function() d = o:getDoRender() end)
    return d and "YES -- VISIBLE" or "no"
end

local function contLine(c)
    local n, w = -1, -1
    pcall(function() n = c:getItems():size(); w = c:getCapacityWeight() end)
    return string.format("%d item(s), %.1f/%d", n, w, c:getCapacity())
end

function CH.report()
    print(string.format("[Railroader] boxcar holds (%s): enabled=%s blocked=%s  %d car(s) tracked, %d claimed square(s)",
        mp() and "multiplayer -- the server owns them" or "singleplayer", tostring(CH.enabled), tostring(blocked()), (function() local n = 0 for _ in pairs(CH.cars) do n = n + 1 end return n end)(), claimCount))
    local s = CH.stats
    print(string.format("  this session: opened %d, closed %d, anchor carried %d (of which kept with the player, the car far: %d), "
        .. "anchors made %d, loot refreshes %d, deferred (ground not loaded) %d, padded %d, LOST sections %d",
        s.deploys, s.stows, s.carries, s.edges or 0, s.created, s.refreshes, s.deferred, s.padded, s.lost))
    print(string.format("  container-button clicks held on the container pressed (the vanilla double select): %d",
        s.clicksHeld or 0))
    if mp() then
        local m = CH.mpStats
        local nS, nA = CH.mpKnown()
        print(string.format("  multiplayer index (MP_INDEX=%s): %d section(s) and %d anchor(s) known; noted %d, forgotten on removal %d, "
            .. "stale %d of %d checks; backstop searches %d (found %d), anchor searches %d",
            tostring(CH.MP_INDEX ~= false), nS, nA, m.noted, m.forgot, m.stale, m.checks, m.searches, m.found, m.ancSearches))
    end
    if not (H() and Int()) then print("  (RR_Hold or RR_CarInterior not loaded)"); return end
    local p = getPlayer()
    local list = {}
    local n = collect(list)
    for j = 1, n do
        local rec, u, st = list[j].rec, list[j].u, list[j].st
        local pose = carPose(u, {})
        local o = anchorOf(st)
        print(string.format("  car %s (%s): %s, %s, anchor %s at %s -- %s, drawn=%s, %d container(s) on it",
            tostring(st.id), tostring(u.kind), st.bound and "bound" or "NOT BOUND",
            st.open and "OPEN" or "closed", o and "present" or "MISSING",
            st.ax and key3(st.ax, st.ay, st.az) or "?", standing(rec) and "standing" or "rolling",
            o and drawnOf(o) or "n/a", o and o:getContainerCount() or -1))
        if o and not st.open then
            local w = 0
            for k = 0, o:getContainerCount() - 1 do
                pcall(function() w = w + o:getContainerByIndex(k):getCapacityWeight() end)
            end
            print(string.format("    closed hold carries %.1f of %d units", w, st.n * st.cap))
        end
        if st.open and st.secSq then
            for k = 1, st.n do
                local t = st.secSq[k]
                local sq = sqAt(t.x, t.y, t.z)
                local sec = sq and find(sq, CH.TAG_S, st.id, k)
                local c = sec and sec:getContainer()
                print(string.format("    section %2d at %s: %s%s", k, key3(t.x, t.y, t.z),
                    sq and (sec and ("drawn=" .. drawnOf(sec) .. ", ") or "MISSING") or "not loaded",
                    c and contLine(c) or ""))
            end
        end
        if p and pose then
            local r = reachFor(p, u, st, pose, {})
            print("    you reach: " .. (#r > 0 and ("section(s) " .. table.concat(r, ", ")) or "nothing")
                .. (st.open and "" or " (the hold is closed)"))
        end
    end
    if n == 0 then print("  no car with a hold is loaded") end
end

Events.OnTick.Add(CH.tick)
Events.OnRefreshInventoryWindowContainers.Add(onRefresh)
if RR and RR.EventGate then RR.EventGate.onSquare("CarHold", CH.onLoadSquare, { modOnly = true }) else Events.LoadGridsquare.Add(CH.onLoadSquare) end
if Events.OnObjectAdded then Events.OnObjectAdded.Add(CH.onObjectAdded) end
if Events.OnObjectAboutToBeRemoved then Events.OnObjectAboutToBeRemoved.Add(CH.onObjectRemoved) end
Events.OnGameStart.Add(wrapWalk)
Events.OnGameStart.Add(CH.wrapBackpackClick)
Events.OnGameStart.Add(function() CH.installGroundGuard() end)

print("[Railroader] RR_CarHold.lua: loaded OK (a boxcar's hold, singleplayer)")

return CH
