--***********************************************************************
-- Railroader / RR_ServerSightWall -- the sight wall, the server half (2026-10-06).
-- The rule, the shape and why it needs objects: shared/Railroader/RR_SightWall.lua.
--
-- The server lays the walls as real objects and TRANSMITS them (transmitCompleteItemToClients
-- appends on both ends), so the server's own LOS (ServerLOS -- zombie spotting here), every
-- client's vision and every client's movement read the same flags. It LIFTS them locally and
-- tells the clients by command, by TAG: an index named by the server can be another object on a
-- client, whose parked-wall blockers are its own (see the shared header). Walls found in the save
-- are adopted when their square loads, and kept or lifted by the next reconcile -- a lift of one
-- reaches the clients that streamed the chunk in with it the same way.
--------------------------------------------------------------------------

if isClient() or not isServer() then return end

require("Railroader/RR_SightWall")
require("Railroader/RR_Body")

RR = RR or {}
if not (RR and RR.WorldObj) then require("Railroader/RR_WorldObj") end   -- stale-handle-safe removal
local S = {}
RR.ServerSightWall = S

local SW = RR.SightWall

-- who is IN a caboose (RR_SightWall.peopleOn): the server's deck latch (RR_ServerTrain.deckHold), one
-- entry per player recognised on a car, counted only IN ITS CABIN OR A DOORWAY (|u| within the end
-- wall's outer face) -- a man on a platform or a stair is outside the walls (owner, 2026-10-09)
SW.peopleOn = function(id)
    local decks = RR.ServerTrain and RR.ServerTrain.decks
    if not (decks and id ~= nil) then return false end
    local I = RR.CarInterior
    for _, d in pairs(decks) do
        if d and d.id == id then
            local u = d.rec and d.rec.units and d.rec.units[d.i]
            local g = u and I and I.geom(u.kind)
            if not (g and I.isEnd and I.isEnd(g)) then return true end
            if math.abs(tonumber(d.u) or 99) <= (g.wallOut or g.halfLen) then return true end
        end
    end
    return false
end

S.st = SW.newState()
S.sent, S.dups, S.stale = 0, 0, 0

local recs = {}
local pending = {}

local function squareAt(x, y, z)
    local cell = getCell()
    if not cell then return nil end
    local ok, sq = pcall(function() return cell:getGridSquare(x, y, z) end)
    if ok then return sq end
    return nil
end

local function hasCar(sq)
    local ok, v = pcall(function() return sq:getVehicleContainer() end)
    return ok and v ~= nil
end

-- hasModData() FIRST (run 4 #12, 2026-10-22): getModData() CREATES a table on an object that has none
-- (IsoObject.java:993, the live jar agrees), and this runs on every object of every square the server
-- loads -- so it was handing a fresh empty table to every floor and wall of the county as the train
-- streamed it in. Our tag makes the table non-empty, so hasModData() false is the same answer: no tag.
local function tagOfObj(o, tag)
    if not o:hasModData() then return nil end
    return o:getModData()[tag]
end

local function sideOf(o)
    local ok, s = pcall(tagOfObj, o, SW.TAG)
    if not ok then return nil end
    if SW.isKind(s) then return s end          -- a sight wall (W/N) or the room (cW/cN/R)
    return nil
end

local function spriteOf(o)
    local ok, n = pcall(function() return o:getSpriteName() end)
    if ok then return n end
    return nil
end

local io = {}

-- roomSquare(x, y, z): the square a ROOF goes on is one level up, where nothing may exist yet.
-- Built with createNewGridSquare(x, y, z, true) -- what vanilla carpentry calls
-- (ISBuildingObject.lua:111) -- and NOT getOrCreateGridSquare (2026-10-08, 36 stack traces in
-- one session): that one builds a square even where the CHUNK is not loaded, with
-- `square.chunk == null`, and AddTileObject then throws inside PathfindNative.squareChanged
-- ("Cannot read field loadedBits because square.chunk is null"). createNewGridSquare returns
-- nil there instead (IsoCell.createNewGridSquare: getChunkForGridSquare / ServerMap.getChunk),
-- so the roof tile is simply owed and laid on a later pass, once that ground has streamed in.
local function roomSquare(x, y, z)
    local sq = squareAt(x, y, z)
    if sq then return sq end
    local cell = getCell()
    if not (cell and cell.createNewGridSquare) then return nil end
    local ok, s2 = pcall(function() return cell:createNewGridSquare(x, y, z, true) end)
    if ok then return s2 end
    return nil
end

-- chunked(sq): the square belongs to a loaded chunk. AddTileObject on one that does not throws
-- in native pathfinding (see roomSquare), so nothing is laid there.
local function chunked(sq)
    local ok, c = pcall(function() return sq:getChunk() end)
    return ok and c ~= nil
end

function io.lay(w)
    local sq = SW.above(w.side) and roomSquare(w.x, w.y, w.z) or squareAt(w.x, w.y, w.z)
    if not sq or not chunked(sq) or hasCar(sq) then return nil end
    local sprite = SW.SPRITE[w.side]
    local o = nil
    local ok = pcall(function()
        o = IsoObject.new(sq, sprite, sprite)          -- THREE arguments (hard rule 1)
        o:getModData()[SW.TAG] = w.side
        sq:AddTileObject(o)
    end)
    if not ok then return nil end
    pcall(function() o:transmitCompleteItemToClients() end)
    if SW.above(w.side) then SW.roofCheck(sq) end      -- the column's haveRoof (RR_SightWall.ROOF_RAIN)
    return o
end

function io.lift(k, h)
    if not h then return end
    local sq = squareAt(h.x, h.y, h.z)
    if sq and h.obj then RR.WorldObj.remove(sq, h.obj) end
    pending[#pending + 1] = { x = h.x, y = h.y, z = h.z, s = h.side }
end

function io.flush()
    if #pending == 0 then return end
    local batch = {}
    for i, e in ipairs(pending) do batch[i] = e; pending[i] = nil end
    pcall(function() sendServerCommand("RailroaderSight", "lift", { e = batch }) end)
    S.sent = S.sent + #batch
end

function S.tick()
    if not (RR.Body and RR.Body.records) then return end
    RR.Body.records(recs)
    SW.step(S.st, recs, getTimestampMs() / 1000, io)
end

function S.onLoadSquare(sq)
    if not sq then return end
    local dups, stale = nil, nil
    -- only the square's objects WITH modData -- one walk shared by every handler (RR_WorldObj, #12)
    for _, o in ipairs(RR.WorldObj.modObjects(sq)) do
        local side = o and sideOf(o)
        if side then
            local name = spriteOf(o)
            if SW.staleSprite(side, name) then
                stale = stale or {}; stale[#stale + 1] = { o = o, s = side, sp = name }
            else
                local r = SW.adopt(S.st, sq:getX(), sq:getY(), sq:getZ(), side, o)
                if r == "dup" then dups = dups or {}; dups[#dups + 1] = { o = o, s = side } end
            end
        end
    end
    if stale then
        -- saved with a superseded sprite (the old occluding roof): off here, and the clients are
        -- told AT ONCE and by sprite, so the lift can never reach the new one the next pass lays
        local batch = {}
        for _, d in ipairs(stale) do
            RR.WorldObj.remove(sq, d.o)
            SW.dropStale(S.st, sq:getX(), sq:getY(), sq:getZ(), d.s, d.o)    -- a dead handle under its key
            batch[#batch + 1] = { x = sq:getX(), y = sq:getY(), z = sq:getZ(), s = d.s, sp = d.sp }
            S.stale = S.stale + 1
        end
        pcall(function() sendServerCommand("RailroaderSight", "lift", { e = batch }) end)
        S.st.dirty = true
    end
    if dups then
        for _, d in ipairs(dups) do
            RR.WorldObj.remove(sq, d.o)
            S.dups = S.dups + 1
        end
        -- a client that streamed the duplicate in keeps it until the key is lifted: the lift
        -- command removes EVERY tagged object of that side on the square, the duplicate with it
    end
end

-- the sprite knob's relay (RR.SightWall.setSprites, /rrsight): every held object on a superseded sprite
-- comes off here through RR.WorldObj, and the clients are told AT ONCE and BY SPRITE -- the onLoadSquare
-- rule for a stale roof: the lift names the OLD sprite, so it can never reach the new object the next
-- pass lays and transmits on the same square. Never by index (the shared header).
SW.relayHooks.server = function()
    local batch = {}
    for _, d in ipairs(SW.restale(S.st, spriteOf)) do
        if not d.dead then                                   -- a pooled handle: judged when its square loads
            local sq = squareAt(d.h.x, d.h.y, d.h.z)
            if sq and d.h.obj then RR.WorldObj.remove(sq, d.h.obj) end
            batch[#batch + 1] = { x = d.h.x, y = d.h.y, z = d.h.z, s = d.h.side, sp = d.sp }
            S.stale = S.stale + 1
        end
    end
    if #batch > 0 then
        pcall(function() sendServerCommand("RailroaderSight", "lift", { e = batch }) end)
        S.sent = S.sent + #batch
    end
    return #batch
end

local function objectsAt(x, y, z)
    local sq = squareAt(x, y, z)
    if not sq then return nil end
    local out = {}
    pcall(function()
        local objs = sq:getObjects()
        for i = 0, objs:size() - 1 do out[#out + 1] = objs:get(i) end
    end)
    return out
end

-- a third /rrdump line (Task 3.G): the sprites standing, and whether OUR tiles exist on this server
function S.dumpSprites()
    local rs = {}
    if RR.Body and RR.Body.records then RR.Body.records(rs) end
    return "sight walls (sprites): " .. SW.censusLine(SW.spriteCensus(rs, objectsAt, sideOf, spriteOf))
           .. " | " .. SW.liveTileLine()
end

function S.dumpLine()          -- a line of /rrdump
    local st = S.st
    return string.format("sight walls: enabled=%s loco=%s cars=%s held=%d wanted=%d laid=%d lifted=%d failed=%d adopted=%d dups=%d oldsprite=%d sent=%d%s",
        tostring(SW.enabled), tostring(SW.LOCO), tostring(SW.CARS), st.haveN, st.lastWanted,
        st.laid, st.lifted, st.failed, st.adopted, st.dups + S.dups, S.stale, S.sent,
        st.pending and " (retrying unloaded squares)" or "")
end

-- a second /rrdump line (phase 6): the glass and the caboose's ends, and the sledgehammer guard
function S.dumpPhase()
    local recs = {}
    if RR.Body and RR.Body.records then RR.Body.records(recs) end
    local line = "sight walls (phase 6): " .. SW.phaseLine(S.st, recs)
    if RR.DestroyGuard and RR.DestroyGuard.line then line = line .. " | " .. RR.DestroyGuard.line() end
    return line
end

Events.OnTick.Add(RR.Prof and RR.Prof.wrap("SightWall.tick", S.tick) or S.tick)
-- through the one dispatcher (RR_EventGate, 2026-11-04): the railway corridor, and modData objects only
do
    local fn = RR.Prof and RR.Prof.wrap("SightWall.onLoadSquare", S.onLoadSquare) or S.onLoadSquare
    if RR.EventGate and RR.EventGate.onSquare then RR.EventGate.onSquare("ServerSightWall", fn, { modOnly = true })
    else Events.LoadGridsquare.Add(fn) end
end

print("[Railroader] RR_ServerSightWall.lua: loaded OK (standing cars and a parked empty loco block sight, server)")

S.io = io           -- for the harness: the square-level operations, driven directly
return S
