--***********************************************************************
-- Railroader / RR_SightWallClient -- the sight wall, the client half (2026-10-06).
-- The rule, the shape and why it needs objects: shared/Railroader/RR_SightWall.lua.
--
-- SINGLEPLAYER: this file OWNS the walls. Every tick it plans the standing records (cached:
-- re-planned only when a pose, a door, the cab's occupancy or a knob changed) and reconciles the
-- objects -- laid hidden (setDoRender(false), never alpha), never into a square a car stands on
-- (the black-screen defect (AT)). Walls standing in a save (she was parked when it was saved)
-- are ADOPTED when their square loads and kept or lifted by the next reconcile.
--
-- A CONNECTED CLIENT (the co-op host included) LAYS NOTHING. The server lays and transmits;
-- this file hides what arrives (OnObjectAdded, LoadGridsquare -- doRender is not serialized),
-- removes ours BY TAG when the server says so (RailroaderSight / lift -- never by index, see the
-- shared header), and still PLANS the records it sees, because the push-out off enclosed tiles
-- (RR_Body.trainEject) runs on this machine for the local player and the zombies it owns.
--
-- Knobs: RR.SightWall.enabled / .LOCO / .CARS / .EJECT, RR.SightWall.C.*.
-- Console: RR.SightWallClient.report()  (in RR.Report.all()).
--------------------------------------------------------------------------

require("Railroader/RR_SightWall")

RR = RR or {}
if not (RR and RR.WorldObj) then require("Railroader/RR_WorldObj") end   -- stale-handle-safe removal
local Cl = {}
RR.SightWallClient = Cl

local SW = RR.SightWall

-- who is IN a caboose (RR_SightWall.peopleOn): here, the local player IN ITS CABIN OR A DOORWAY --
-- RR_CarInteriorClient's `viewOpen`, decision 8's own line. NOT on a platform or a stair (owner,
-- 2026-10-09: the dark tiles came back the moment he stepped onto an end platform with the doors shut --
-- out there he is outside the walls, and there is nothing to hide from him). On a connected client the
-- walls are the server's (RR_ServerSightWall binds its own); this answer steers the push-out plan and the
-- light borrow -- and so it must also count ANOTHER player in that car (Task 3.F phase 9-0: the server
-- walls a caboose he sits in, and without a plan here this client drew it as a dark blot). That half is
-- RR_MPClient.remoteInCabin, stamped by the server's own rule while it holds remote deck walkers.
SW.peopleOn = function(id)
    if id == nil then return false end
    local c = RR.CarInteriorClient and RR.CarInteriorClient.cur
    if c ~= nil and c.id == id then
        local I = RR.CarInterior
        if not (I and I.isEnd and c.g and I.isEnd(c.g)) then return true end
        if c.viewOpen == true then return true end
    end
    local M = RR.MPClient
    return isClient() and M ~= nil and M.remoteInCabin ~= nil and M.remoteInCabin(id) == true
end

Cl.st = SW.newState()
Cl.hidden, Cl.liftedByServer, Cl.ghosts, Cl.stale = 0, 0, 0, 0
-- phase 9-0: what arrived from the server, BY KIND -- the roof (R) is built on the server one level up
-- with createNewGridSquare, and whether a client that has no square there accepts it was never seen;
-- report() prints this beside a direct look for a roof over the local player
Cl.hiddenBy = {}

local recs = {}
local function connected() return isClient() end

local function nowS() return getTimestampMs() / 1000 end

local function sideOf(o)
    local ok, md = pcall(function() return o:getModData() end)
    if not ok or not md then return nil end
    local s = md[SW.TAG]
    if SW.isKind(s) then return s end          -- a sight wall (W/N) or the room (cW/cN/R)
    return nil
end

local function hide(o)
    pcall(function() o:setDoRender(false) end)
end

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

-- the singleplayer io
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
        o:setDoRender(false)
        sq:AddTileObject(o)
    end)
    if not ok then return nil end
    if SW.above(w.side) then SW.roofCheck(sq) end      -- the column's haveRoof (no snow on our roof)
    return o
end

function io.lift(k, h)
    if not (h and h.obj) then return end
    local sq = squareAt(h.x, h.y, h.z)
    if sq then RR.WorldObj.remove(sq, h.obj) end
end

local function spriteOf(o)
    local ok, n = pcall(function() return o:getSpriteName() end)
    if ok then return n end
    return nil
end

-- removeTagged(x, y, z, side, sp): a connected client's removal, by tag (and, when the server
-- names one, only objects of that sprite -- a stale roof, never the new one laid beside it)
local function removeTagged(x, y, z, side, sp)
    local sq = squareAt(x, y, z)
    if not sq then return 0 end
    local objs = sq:getObjects()
    local found = {}
    for i = 0, objs:size() - 1 do
        local o = objs:get(i)
        if o and sideOf(o) == side and (sp == nil or spriteOf(o) == sp) then found[#found + 1] = o end
    end
    for _, o in ipairs(found) do RR.WorldObj.remove(sq, o) end
    return #found
end

-- the sprite knob's relay (RR.SightWall.setSprites): what this process LAID and holds, on a superseded
-- sprite, comes off through RR.WorldObj (a held handle may be a pooled corpse); the next pass relays it.
-- A connected client lays nothing -- the server's walls are relaid by the server, and lifted here by tag.
SW.relayHooks.client = function()
    if connected() then return 0 end
    local n = 0
    for _, d in ipairs(SW.restale(Cl.st, spriteOf)) do
        if not d.dead then                                   -- a pooled handle: judged when its square loads
            local sq = squareAt(d.h.x, d.h.y, d.h.z)
            if sq and RR.WorldObj.remove(sq, d.h.obj) then n = n + 1; Cl.stale = Cl.stale + 1 end
        end
    end
    return n
end

-- objectsAt(x, y, z) for the report's census: a Lua list of the square's objects, nil when not loaded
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

function Cl.tick()
    if not (RR.Body and RR.Body.records) then return end
    RR.Body.records(recs)
    local now = nowS()
    if connected() then
        SW.planAll(recs, now)                          -- for the push-out only
        return
    end
    if not SW.enabled then
        -- lift everything we hold; planAll clears the records' plans
        SW.step(Cl.st, recs, now, io)
        return
    end
    SW.step(Cl.st, recs, now, io)
end

function Cl.onLoadSquare(sq)
    if not sq then return end
    local dups = nil
    -- only the square's objects WITH modData: one walk shared by every handler, and no getModData() on
    -- an object that has none (it CREATES a table there) -- RR_WorldObj.modObjects, run 4 #12
    for _, o in ipairs(RR.WorldObj.modObjects(sq)) do
        local side = o and sideOf(o)
        if side then
            hide(o)
            if not connected() then
                if SW.staleSprite(side, spriteOf(o)) then
                    dups = dups or {}; dups[#dups + 1] = o          -- relaid by the next pass
                    Cl.stale = Cl.stale + 1
                    SW.dropStale(Cl.st, sq:getX(), sq:getY(), sq:getZ(), side, o)   -- a dead handle under its key
                else
                    local r = SW.adopt(Cl.st, sq:getX(), sq:getY(), sq:getZ(), side, o)
                    if r == "dup" then dups = dups or {}; dups[#dups + 1] = o end
                end
            end
        end
    end
    if dups then
        for _, o in ipairs(dups) do
            if RR.WorldObj.remove(sq, o) then Cl.ghosts = Cl.ghosts + 1 end
        end
    end
end

function Cl.onObjectAdded(o)
    local s = o and connected() and sideOf(o)
    if s then
        hide(o)
        Cl.hidden = Cl.hidden + 1
        Cl.hiddenBy[s] = (Cl.hiddenBy[s] or 0) + 1
        -- the server's roof / rain cover arrived: the engine does not recompute haveRoof for an object that
        -- arrives over the wire, and THIS client draws the snow (RR_SightWall.ROOF_RAIN)
        if SW.above(s) then pcall(function() SW.roofCheck(o:getSquare()) end) end
    end
end

function Cl.onServerCommand(module, command, args)
    if module ~= "RailroaderSight" then return end
    if command == "lift" and args and type(args.e) == "table" then
        for _, e in ipairs(args.e) do
            if e and e.x and e.y and e.z and e.s then
                Cl.liftedByServer = Cl.liftedByServer + removeTagged(e.x, e.y, e.z, e.s, e.sp)
            end
        end
    end
end

function Cl.report()
    local st = Cl.st
    print(string.format("[Railroader] sight walls: enabled=%s loco=%s cars=%s eject=%s mode=%s",
        tostring(SW.enabled), tostring(SW.LOCO), tostring(SW.CARS), tostring(SW.EJECT),
        connected() and "MP client (hide the server's, plan for the push-out)" or "own (singleplayer)"))
    if not connected() then
        print(string.format("  walls held %d (wanted %d)  laid %d  lifted %d  failed %d  adopted %d  duplicates removed %d  old-sprite objects removed %d%s",
            st.haveN, st.lastWanted, st.laid, st.lifted, st.failed, st.adopted, st.dups, Cl.stale,
            st.pending and "  -- some squares not loaded / under a car, retrying" or ""))
    else
        print(string.format("  hidden on arrival %d  removed on the server's word %d", Cl.hidden, Cl.liftedByServer))
        local kinds = {}
        for k, n in pairs(Cl.hiddenBy) do kinds[#kinds + 1] = k .. "=" .. n end
        table.sort(kinds)
        print("  arrived by kind: " .. (#kinds > 0 and table.concat(kinds, " ") or "none yet")
              .. "  (R = the room's roof, one level up)")
    end
    print(string.format("  rooms not laid beside a map building (the IsoTree NPE rule): %d  (knob ROOM_NEAR_MAP=%s)",
        SW.roomRefused or 0, tostring(SW.ROOM_NEAR_MAP)))
    RR.Body.records(recs)
    -- Task 3.G: the sprites actually standing, and whether our own tiles exist in this process
    print("  " .. SW.censusLine(SW.spriteCensus(recs, objectsAt, sideOf, spriteOf)))
    print("  " .. SW.liveTileLine())
    -- phase 6: the glass and the caboose's ends ("held" is what this process laid; on a connected
    -- client that is nothing -- the plan counts still say what the server was asked for)
    print("  " .. SW.phaseLine(Cl.st, recs))
    if RR.DestroyGuard and RR.DestroyGuard.line then print("  " .. RR.DestroyGuard.line()) end
    print(string.format("  light fix=%s: %d rr_ model(s) stand on walled tiles, %d lit from outside the wall this frame, %d frame-misses (no seen square in the ring), %d lit from unseen open ground instead",
        tostring(Cl.LIGHT_FIX), Cl.lightCands or 0, Cl.lightNow or 0, Cl.lightMisses or 0, Cl.lightFallbacks or 0))
    print(string.format("  lit from a square handed in by another module (caboose doors): %d this frame", Cl.borrowed or 0))
    RR.Body.records(recs)
    local now = nowS()
    for _, rec in ipairs(recs) do
        local nu = 0
        if rec._swUnits then for _ in pairs(rec._swUnits) do nu = nu + 1 end end
        local rest = rec._swRestAt and (now - rec._swRestAt) or nil
        print(string.format("  %s %s: speed %.2f  %s  occupied=%s  walled units %d  edges %d",
            rec.isCut and "cut" or "train", tostring(rec.id or rec.label or "?"), SW.speedOf(rec),
            rest and string.format("standing %.1f s", rest) or "MOVING",
            tostring(SW.occupied(rec)), nu, rec._swList and #rec._swList or 0))
    end
    -- the world under the player: is he on an enclosed tile, and is there a wall here
    local p = getPlayer()
    if p then
        local x, y, z = math.floor(p:getX()), math.floor(p:getY()), math.floor(p:getZ())
        local sq = p:getCurrentSquare()
        local wl, nl = false, false
        if sq then
            pcall(function()
                local pr = sq:getProperties()
                wl = pr:has(IsoFlagType.collideW); nl = pr:has(IsoFlagType.collideN)
            end)
        end
        local inside = nil
        for _, rec in ipairs(recs) do
            for i, u in pairs(rec._swUnits or {}) do
                if u.tiles[SW.tileKey(x, y)] then inside = string.format("unit %d%s", i, u.door[SW.tileKey(x, y)] and " (doorway)" or "") end
            end
        end
        -- phase 9-0: is there a ROOF object one level above him (ours, kind R)? Read off the world,
        -- not our bookkeeping -- on a connected client that is the server's roof having arrived
        local roof = "no square there"
        local up = squareAt(x, y, z + 1)
        if up then
            roof = "no"
            pcall(function()
                local objs = up:getObjects()
                for k = 0, objs:size() - 1 do
                    if sideOf(objs:get(k)) == "R" then roof = "YES" end
                end
            end)
        end
        -- the roof's rain cover (kind B, z+2) and what the ENGINE says about the roof square: no snow is
        -- drawn on it only while haveRoof is set there (RR_SightWall.ROOF_RAIN)
        local cover, upRoof = "no square there", "?"
        local up2 = squareAt(x, y, z + 2)
        if up2 then
            cover = "no"
            pcall(function()
                local objs = up2:getObjects()
                for k = 0, objs:size() - 1 do
                    if sideOf(objs:get(k)) == "B" then cover = "YES" end
                end
            end)
        end
        if up then pcall(function() upRoof = tostring(up:haveRoofFull() == true) end) end
        print(string.format("  you: %d,%d,%d  collideW=%s collideN=%s  enclosed tile: %s  roof over you: %s"
            .. "  rain cover: %s  roof square haveRoof=%s (roof checks %d, ROOF_RAIN=%s)",
            x, y, z, tostring(wl), tostring(nl), inside or "no", roof, cover, upRoof,
            SW.roofChecks or 0, tostring(SW.ROOF_RAIN)))
    end
end

--------------------------------------------------------------------------
-- THE MODELS WERE DRAWN DARK, AND THE CAUSE IS WHERE THEY TAKE THEIR LIGHT FROM (owner, in game
-- 2026-10-06: "a shut standing car is a dark car-shaped blot from outside").
--
-- A character model is lit by the square it STANDS ON and nothing else:
-- ModelInstance.PlayerData.updateLights (ModelInstance.java:596) reads
-- character.getCurrentSquare().interpolateLight(...) for the ambient, from IsoSprite's render
-- (:1747). Every unit's origin -- the body, its bogies, doors, plate -- is INSIDE its own wall,
-- i.e. on a square the player outside cannot see, and the lighting of an unseen square is the
-- fog-of-war dark computed natively. Nothing in Lua reaches that number.
--
-- What Lua does reach is WHICH square the model asks: IsoMovingObject.setCurrent is a bare
-- field write (:2043). So for the length of ONE RENDER, every rr_ animal whose own square is
-- walled and unseen is handed the nearest square OUTSIDE the wall on the player's side (one he
-- can see), and handed its own back afterwards:
--   * set from OnTick, registered LAST (from OnGameStart, after every file-load handler: the MP
--     client's square repair runs in its tick and must not see the borrowed square), and from
--     OnTickEvenPaused only while paused (the tick does not run then, the render does);
--   * given back from OnRenderTick, which fires after the whole world render
--     (GameWindow.java:713-772), i.e. before the next update -- whose first line copies
--     `current` into `square` (IsoMovingObject.update :1091), the field isExistInTheWorld and
--     RR_Cars.onGround read. The borrowed square never reaches either.
-- The unit the player stands in is left alone; every other one borrows (see lightApply). Knob RR.SightWallClient.LIGHT_FIX (false = the dark blot, for an A/B).
--------------------------------------------------------------------------
Cl.LIGHT_FIX = true
Cl.CAND_EVERY_MS = 500
Cl.lightCands, Cl.lightNow = 0, 0

local cands, nCand = {}, 0
local candAt = -1e12
local oA, oReal, oTgt, nOver = {}, {}, {}, 0

local function typeOf(a) return a:getAnimalType() end
local function posOf(a) return a:getX(), a:getY(), a:getZ() end
local function curOf(a) return a:getCurrentSquare() end
local function setCur(a, sq) a:setCurrent(sq) end
local function seenBy(sq, pi) return sq:isCouldSee(pi) end
local function animalsOf(cell) return cell:getAnimals() end

local function rebuildCands()
    for i = nCand, 1, -1 do cands[i] = nil end
    nCand = 0
    local any = false
    for _, rec in ipairs(recs) do if rec._swUnits then any = true; break end end
    if not any then return end
    local cell = getCell()
    if not cell then return end
    local ok, list = pcall(animalsOf, cell)
    if not (ok and list) then return end
    for i = 0, list:size() - 1 do
        local a = list:get(i)
        local okT, ty = pcall(typeOf, a)
        if okT and type(ty) == "string" and string.sub(ty, 1, 3) == "rr_" then
            local okP, x, y, z = pcall(posOf, a)
            if okP and x then
                local key = SW.tileKey(math.floor(x), math.floor(y))
                local found = nil
                for _, rec in ipairs(recs) do
                    for _, p in pairs(rec._swUnits or {}) do
                        if p.tiles[key] then found = p; break end
                    end
                    if found then break end
                end
                if found then
                    nCand = nCand + 1
                    cands[nCand] = { a = a, p = found, x = x, y = y, z = math.floor((z or 0) + 0.001) }
                end
            end
        end
    end
    Cl.lightCands = nCand
end

-- THE RING (second in-game look, 2026-10-06: "at a certain angle and distance it goes black
-- again"). The first cut tried only the two squares straight beside each model; seen from near
-- the end of a car, or past its corner, both of those can be hidden by the car itself, the borrow
-- was refused and the model went back to its own unseen square. So every unit keeps the ring of
-- open squares up to RING_DEPTH tiles outside its wall, and each model keeps that ring sorted by
-- distance from itself: each frame it borrows the NEAREST ring square the player can see.
Cl.RING_DEPTH = 2
Cl.RING_MAX = 48
Cl.lightMisses = 0

local function unitRing(p)
    if p.ring then return p.ring end
    local ring, seen = {}, {}
    local D = Cl.RING_DEPTH or 2
    for key in pairs(p.tiles) do
        local tx, ty = math.floor(key / 65536), key % 65536
        for dx = -D, D do
            for dy = -D, D do
                local k = SW.tileKey(tx + dx, ty + dy)
                if not p.tiles[k] and not seen[k] then
                    seen[k] = true
                    ring[#ring + 1] = { x = tx + dx, y = ty + dy }
                end
            end
        end
    end
    p.ring = ring
    return ring
end

local function candRing(c)
    if c.ring then return c.ring end
    local ring = unitRing(c.p)
    local tmp = {}
    for _, t in ipairs(ring) do
        local dx, dy = t.x + 0.5 - c.x, t.y + 0.5 - c.y
        tmp[#tmp + 1] = { t = t, d = dx * dx + dy * dy }
    end
    table.sort(tmp, function(a, b) return a.d < b.d end)
    local out = {}
    local max = Cl.RING_MAX or 48
    for k = 1, math.min(#tmp, max) do
        local sq = squareAt(tmp[k].t.x, tmp[k].t.y, c.z)
        if sq then out[#out + 1] = sq end
    end
    c.ring = out
    return out
end

function Cl.lightRestore()
    for i = 1, nOver do
        local a = oA[i]
        local ok, cur = pcall(curOf, a)
        if ok and cur == oTgt[i] then pcall(setCur, a, oReal[i]) end
        oA[i], oReal[i], oTgt[i] = nil, nil, nil
    end
    nOver = 0
end

-- A UNIT THE PLAYER IS NOT IN IS NEVER DARK (owner, 2026-10-07). Standing inside one shut car the
-- player sees no square outside it, so the ring of the NEXT car had nothing seen in it and that car
-- went black (the frame-miss). The rule now: the unit the player stands in keeps its own square
-- (its dark interior is accepted); every other walled unit borrows -- the nearest SEEN ring square,
-- else the nearest ring square that is not in a room (open ground, lit by the sky whether he sees
-- it or not), else the nearest ring square at all. Open or shut, seen or not.
local function inRoom(sq) return sq:isInARoom() end
Cl.lightFallbacks = 0

local function playerTileKey()
    local ok, p = pcall(getPlayer)
    if not (ok and p) then return nil end
    local okP, x, y = pcall(posOf, p)
    if not (okP and x) then return nil end
    return SW.tileKey(math.floor(x), math.floor(y))
end

-- OTHER MODULES MAY HAND A MODEL A SQUARE TO BE LIT FROM, through the same one-render borrow
-- (owner, 2026-10-28: "inside the caboose at night the door is black with the lamp on"). A
-- caboose's end door stands on its HINGE, in the end wall, i.e. on a square OUTSIDE the cabin's
-- room: by day the street light reaches it, at night only the cabin's sources would, and walls
-- keep them out. RR_CarInteriorClient registers a borrower that hands the door a cabin square.
-- A borrower is fn(out): it appends { a = animal, sq = square } pairs to `out`; an animal handed
-- out here is skipped by the sight-wall borrow below (one override per model per render).
Cl.borrowers = Cl.borrowers or {}
Cl.borrowed = 0
function Cl.addBorrower(name, fn) Cl.borrowers[name] = fn end
local extra, extraSet = {}, {}

local function applyExtra()
    for k in pairs(extraSet) do extraSet[k] = nil end
    for k = #extra, 1, -1 do extra[k] = nil end
    for _, fn in pairs(Cl.borrowers) do pcall(fn, extra) end
    local n = 0
    for _, e in ipairs(extra) do
        if e.a and e.sq and not extraSet[e.a] then
            local ok, real = pcall(curOf, e.a)
            if ok and real and real ~= e.sq and pcall(setCur, e.a, e.sq) then
                extraSet[e.a] = true
                nOver = nOver + 1
                oA[nOver], oReal[nOver], oTgt[nOver] = e.a, real, e.sq
                n = n + 1
            end
        end
    end
    Cl.borrowed = n
end

function Cl.lightApply()
    Cl.lightRestore()
    -- no unit near any player (RR_Near, 2026-11-04): nothing walled to light, and the candidates of
    -- the last near frame are dropped so their (now far, unloaded) models are not handed squares
    local N = RR.Near
    if N and N.idle() then nCand = 0; Cl.lightNow = 0; return end
    if Cl.LIGHT_FIX then applyExtra() end
    if not Cl.LIGHT_FIX or not SW.enabled or nCand == 0 then Cl.lightNow = nOver; return end
    local pKey = playerTileKey()
    for i = 1, nCand do
        local c = cands[i]
        local ok, real = pcall(curOf, c.a)
        if ok and real and not extraSet[c.a] and not (pKey and c.p.tiles[pKey]) then
            do
                local tgt, open, any = nil, nil, nil
                for _, sq in ipairs(candRing(c)) do
                    local okT, tSeen = pcall(seenBy, sq, 0)
                    if okT and tSeen then tgt = sq; break end
                    if not open then
                        local okR, r = pcall(inRoom, sq)
                        if okR and not r then open = sq end
                    end
                    any = any or sq
                end
                if not tgt then
                    Cl.lightMisses = Cl.lightMisses + 1
                    tgt = open or any
                    if tgt then Cl.lightFallbacks = Cl.lightFallbacks + 1 end
                end
                if tgt and tgt ~= real and pcall(setCur, c.a, tgt) then
                    nOver = nOver + 1
                    oA[nOver], oReal[nOver], oTgt[nOver] = c.a, real, tgt
                end
            end
        end
    end
    Cl.lightNow = nOver
end

local function lightPaused()
    local N = RR.Near
    if N and N.idle() then return end
    if isGamePaused and isGamePaused() then Cl.lightApply() end
end

local baseTick = Cl.tick
function Cl.tick()
    -- no unit near any player (RR_Near, 2026-11-04): no wall to lay or lift -- a wall standing round a
    -- far unit stays, exactly as it would with the tick running (its squares are not loaded)
    local N = RR.Near
    if N and N.idle() then return end
    baseTick()
    local t = getTimestampMs()
    if t - candAt >= (Cl.CAND_EVERY_MS or 500) then
        candAt = t
        if Cl.LIGHT_FIX then rebuildCands() else nCand = 0; Cl.lightCands = 0 end
    end
end

--------------------------------------------------------------------------
-- groundReport([r]): THE BLACK-TILE PROBE (owner, 2026-10-10: "black tiles -- deleted ground --
-- around the rails where she ran or stood, most of all where she stands now"). The log of that
-- session carried nothing, so this reads the WORLD on every square within `r` (default 12) of the
-- player, level 0, and prints only the squares that look wrong, with a census line at the end:
--   NOFLOOR      getFloor() is nil              -- the ground object really is gone
--   FLOORHIDDEN  the floor has doRender false   -- somebody hid the ground
--   HIDDEN=...   any other object with doRender false (sprite + rr tag): ours, or not
--   ROOM         the square is in a room / a player-built region (interior darkness)
--   UP=...       a level-1 square exists over it, with what stands there
--   UNSEEN       not couldSee for player 0 (fog, i.e. our sight walls or vanilla's cone)
-- Read-only, allocates freely (console only). Stand next to the black tiles and run it.
--------------------------------------------------------------------------
local function gpSprite(o)
    local ok, n = pcall(function() return o:getSpriteName() end)
    return (ok and n) or "?"
end

local function gpTag(o)
    local tag = nil
    pcall(function()
        local md = o:hasModData() and o:getModData()
        if md then
            for k, v in pairs(md) do
                if type(k) == "string" and string.sub(k, 1, 2) == "rr" then
                    tag = (tag and (tag .. ",") or "") .. k .. "=" .. tostring(v)
                end
            end
        end
    end)
    return tag
end

function Cl.groundReport(r)
    r = tonumber(r) or 12
    local p = getPlayer and getPlayer()
    if not p then print("  (no player)"); return end
    local px, py = math.floor(p:getX()), math.floor(p:getY())
    local cell = getCell()
    local n, bad = 0, 0
    local cnt = { nofloor = 0, floorHidden = 0, hidden = 0, room = 0, up = 0, unseen = 0 }
    local lines = {}
    for y = py - r, py + r do
        for x = px - r, px + r do
            local sq = cell:getGridSquare(x, y, 0)
            if sq then
                n = n + 1
                local flags = {}
                local floor = nil
                pcall(function() floor = sq:getFloor() end)
                if not floor then
                    flags[#flags + 1] = "NOFLOOR"; cnt.nofloor = cnt.nofloor + 1
                else
                    local okR, dr = pcall(function() return floor:getDoRender() end)
                    if okR and dr == false then
                        flags[#flags + 1] = "FLOORHIDDEN(" .. gpSprite(floor) .. ")"
                        cnt.floorHidden = cnt.floorHidden + 1
                    end
                end
                local objs = sq:getObjects()
                for i = 0, objs:size() - 1 do
                    local o = objs:get(i)
                    if o ~= floor then
                        local okR, dr = pcall(function() return o:getDoRender() end)
                        if okR and dr == false then
                            flags[#flags + 1] = "HIDDEN=" .. gpSprite(o) .. "[" .. (gpTag(o) or "no rr tag") .. "]"
                            cnt.hidden = cnt.hidden + 1
                        end
                    end
                end
                local okRoom, inRoomNow = pcall(function() return sq:isInARoom() end)
                if okRoom and inRoomNow then flags[#flags + 1] = "ROOM"; cnt.room = cnt.room + 1 end
                local up = cell:getGridSquare(x, y, 1)
                if up then
                    local uo, list = up:getObjects(), {}
                    for i = 0, uo:size() - 1 do list[#list + 1] = gpSprite(uo:get(i)) end
                    flags[#flags + 1] = "UP=[" .. table.concat(list, " ") .. "]"
                    cnt.up = cnt.up + 1
                end
                local okS, cs = pcall(function() return sq:isCouldSee(0) end)
                if okS and cs == false then cnt.unseen = cnt.unseen + 1 end
                -- UNSEEN alone is ordinary (behind you, behind a house), so it is printed only
                -- beside something else; the census still counts it.
                if #flags > 0 then
                    if okS and cs == false then flags[#flags + 1] = "UNSEEN" end
                    bad = bad + 1
                    local fl = floor and gpSprite(floor) or "-"
                    lines[#lines + 1] = string.format("  %d,%d  floor=%s  objs=%d  %s",
                        x, y, fl, objs:size(), table.concat(flags, " "))
                end
            end
        end
    end
    print(string.format("  ground probe: %d square(s) within %d of %d,%d -- %d flagged", n, r, px, py, bad))
    local cap = 80
    for i = 1, math.min(#lines, cap) do print(lines[i]) end
    if #lines > cap then print(string.format("  ... %d more not printed", #lines - cap)) end
    print(string.format("  census: NOFLOOR=%d FLOORHIDDEN=%d HIDDEN objects=%d ROOM=%d level-1 squares=%d unseen=%d",
        cnt.nofloor, cnt.floorHidden, cnt.hidden, cnt.room, cnt.up, cnt.unseen))
end

Events.OnGameStart.Add(function()
    Events.OnTick.Add(Cl.lightApply)
    Events.OnTickEvenPaused.Add(lightPaused)
    Events.OnRenderTick.Add(Cl.lightRestore)
end)

Events.OnTick.Add(RR.Prof and RR.Prof.wrap("SightWall.tick", Cl.tick) or Cl.tick)
if RR and RR.EventGate then RR.EventGate.onSquare("SightWall", Cl.onLoadSquare, { modOnly = true }) else Events.LoadGridsquare.Add(Cl.onLoadSquare) end
Events.OnObjectAdded.Add(Cl.onObjectAdded)
Events.OnServerCommand.Add(Cl.onServerCommand)

print("[Railroader] RR_SightWallClient.lua: loaded OK (a standing car blocks sight like a house wall)")

Cl.io = io          -- for the harness: the square-level operations, driven directly
return Cl
