--***********************************************************************
-- Railroader / RR_ServerCaboose -- the caboose on a dedicated server (Task 3.F phase 9, 2026-10-15).
-- Design and the owner's decisions: docs/ROLLING_STOCK_DESIGN.md §16.15. The singleplayer adapter is
-- client/Railroader/RR_CabooseFixClient.lua; the rules are the pure shared/Railroader/RR_CabooseFix.lua.
-- RR_ServerTrain's main chunk is near Lua's 200-locals ceiling, so the caboose's server half lives here.
--
-- 9-0: the INSTRUMENT -- which seating data this server holds (RR_SeatingProbe), printed once the
-- server has started and in /rrdump.
--
-- 9a: THE CONTAINERS' ANCHOR -- one hidden object per caboose carrying the two cabinets, the fridge,
-- the body buffer (rrcbbodies) and the sink's tank (a FluidContainer component). On a server it is
-- ours to lay, by the rule every server-laid object of this mod keeps (RR_ServerHold's header):
--   * a square's objects are addressed BY INDEX on the wire (ContainerID: square, object index,
--     container index), so the anchor is NEVER re-sent in place: a move is a removal (the clients
--     told FIRST, while it still stands where they have it) and an add (the clients told AFTER);
--   * every container is put on it BEFORE it is transmitted, and the TANK AFTER (2026-10-15, the testbed's
--     "SyncIsoObject: index=2 is invalid" every ~30 tiles and the "wet" parked-wall blocker of 9a, both
--     found here): a world object that gains a FluidContainer is registered with the entity manager, and
--     GameEntityManager.RegisterEntity calls isoObject.sync() at once -- a SyncIsoObject addressed by the
--     object's INDEX on its square, sent to every client. Sent before the object itself, a client either
--     has no object at that index (the warning) or has ANOTHER one there -- our parked-wall blocker -- and
--     IsoObject.syncFluidContainerReceive CREATES the tank on it. So the object goes to the clients without
--     its tank and the tank follows (that same sync then lands on the right object and builds it there);
--     a move parks the tank on a holder (GameEntityFactory.TransferComponent, the water kept) for the
--     length of the removal and the add. (This replaced a wrong note: "AddComponent syncs nothing".)
--   * a handle is never trusted across a chunk cycle: the anchor is re-found BY TAG (rrFixBox = the
--     car's animal id), and an unloaded square is never evidence of loss -- it waits;
--   * the server never hides anything (doRender is not serialized): each client hides what arrives
--     (RR_CabooseFixClient's multiplayer half).
-- WHEN IT MOVES (owner's decision 1, §16.15): on a LEASH like the hold -- only when the car is LEASH
-- tiles away -- and exactly onto the car's square once it has stood SETTLE seconds. A move changes
-- the anchor's address; on the leash that is rare, and a stop puts it where a standing caboose's
-- cabinets, sink and fridge are used. Persisted on the car's animal: rrFixBoxX / Y / Z (SAVE FORMAT).
-- A world carried over from singleplayer arrives with its anchor near the car; it is adopted by tag.
-- A DELETED caboose's anchor is emptied onto the ground beside it, as a boxcar's hold is
-- (RR_ServerHold.dump calls SC.dump). The tank's fluid is lost with the tank.
--
--   RR.ServerCaboose.ANCHOR    live; false = no anchor work at all (the 9-0 server)
--   RR.ServerCaboose.LEASH     tiles a rolling caboose may drag it before it moves
--------------------------------------------------------------------------

if isClient() or not isServer() then return end

require("Railroader/RR_SeatingProbe")
require("Railroader/RR_CabooseFix")
require("Railroader/RR_CarDoor")
require("Railroader/RR_Body")
require("Railroader/RR_Hold")
require("Railroader/RR_CarInterior")
require("Railroader/RR_CaboosePower")
require("Railroader/RR_TankPower")

RR = RR or {}
if not (RR and RR.WorldObj) then require("Railroader/RR_WorldObj") end   -- stale-handle-safe removal
local SC = {}
RR.ServerCaboose = SC

local F = RR.CabooseFix

SC.ANCHOR = true
SC.LEASH = 30            -- tiles (RR_Hold.C.LEASH's number and reason: each carry re-sends the cargo)
SC.SETTLE = 1.0          -- s standing before the anchor is put exactly under the car
SC.WIDE_WAITS = 50       -- passes a missing anchor is looked for while some ground round it is unloaded
SC.SPRITE = "industry_railroad_05_54"     -- singleplayer's anchor tile: bare attachedFloor
SC.BODIES_TYPE = "rrcbbodies"            -- SAVE FORMAT (RR_CabooseFixClient.BODIES_TYPE)
SC.MD_X, SC.MD_Y, SC.MD_Z = "rrFixBoxX", "rrFixBoxY", "rrFixBoxZ"   -- SAVE FORMAT
SC.cars = {}             -- car id -> { bound, ax, ay, az, stood, waits }
SC.stats = { built = 0, adopted = 0, moved = 0, refitted = 0, lost = 0, deferred = 0, dumped = 0, dumpedItems = 0 }

local function say(fmt, ...) print("[Railroader] caboose (server): " .. string.format(fmt, ...)) end

local function sqAt(x, y, z)
    local sq
    pcall(function() sq = getCell():getGridSquare(x, y, z) end)
    return sq
end

local function boxTag(o)
    local v
    pcall(function() if o:hasModData() then v = o:getModData()[F.BOX_TAG] end end)
    return v
end

-- find(sq, id) -> the anchor of car `id` on this square
local function find(sq, id)
    if not sq then return nil end
    local found
    pcall(function()
        local objs = sq:getObjects()
        for k = 0, objs:size() - 1 do
            local o = objs:get(k)
            if boxTag(o) == id then found = o; return end
        end
    end)
    return found
end

-- findNear(x, y, z, r, id) -> o, sq, unloaded   (unloaded = squares in the box not loaded)
local function findNear(x, y, z, r, id)
    local unloaded = 0
    for dx = -r, r do
        for dy = -r, r do
            local sq = sqAt(x + dx, y + dy, z)
            if not sq then unloaded = unloaded + 1
            else
                local o = find(sq, id)
                if o then return o, sq, unloaded end
            end
        end
    end
    return nil, nil, unloaded
end
SC.findNear = findNear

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

-- the car's DRAWN pose: the frame singleplayer's anchor follows and a client looks for it in
local function poseOf(rec, i, u)
    local p = RR.Body and RR.Body.trainPose and RR.Body.trainPose(rec, i)
    return p and RR.CarDoor.drawnPose(p, u.f == true, {}) or nil
end

local function bodiesOf(o)
    local c
    pcall(function()
        for k = 0, o:getContainerCount() - 1 do
            local x = o:getContainerByIndex(k)
            if x and x:getType() == SC.BODIES_TYPE then c = x; return end
        end
    end)
    return c
end

-- the anchor's container types in order, and which container is which locker: by TYPE and the order
-- within it (RR_CabooseFix.lockerSlots), never by index -- an anchor built before the cupboards carries the
-- body buffer where an index map would look for cupboard 1
local function typesOf(o)
    local t = {}
    pcall(function()
        for k = 0, o:getContainerCount() - 1 do
            local c = o:getContainerByIndex(k)
            t[#t + 1] = c and c:getType() or false
        end
    end)
    return t
end
SC.typesOf = typesOf

-- dress(o, sq, lockers): capacities, kept out of the loot roll, the square they belong to
local function dress(o, sq, lockers)
    pcall(function()
        local slots = F.lockerSlots(lockers, typesOf(o))
        for i, spec in ipairs(lockers) do
            local k = slots[i]
            if k then o:getContainerByIndex(k - 1):setCapacity(spec.capacity or 40) end
        end
        for k = 0, o:getContainerCount() - 1 do
            local c = o:getContainerByIndex(k)
            c:setExplored(true)
            if sq then c:setSourceGrid(sq) end
        end
    end)
end

-- fit(o, sq, kind) -> true when a CONTAINER was added: the lockers (in their order, the first as the
-- object's container) and the body buffer. An anchor built by singleplayer before a pass that added one of
-- these gets it here, exactly as RR_CabooseFixClient's ensure* do. The tank is fitTank's (see the header).
local function fit(o, sq, kind)
    local lockers = F.lockers(kind) or {}
    local changed = false
    local _, missing = F.lockerSlots(lockers, typesOf(o))
    for _, k in ipairs(missing) do
        local spec = lockers[k]
        local ok = pcall(function()
            local c = ItemContainer.new(spec.type, sq, o)
            if o:getContainerCount() == 0 then o:setContainer(c) else o:addSecondaryContainer(c) end
        end)
        if ok then changed = true end
    end
    if not bodiesOf(o) then
        if pcall(function() o:addSecondaryContainer(ItemContainer.new(SC.BODIES_TYPE, sq, o)) end) then changed = true end
    end
    dress(o, sq, lockers)
    return changed
end
SC.fit = fit

-- fitTank(o, kind) -> true when the tank was ADDED. Called once the object is on the clients: the engine's
-- own sync (RegisterEntity -> sync) then brings it to them on the right object.
SC.stats.tankParked = 0
local function hasTank(o)
    local has = false
    pcall(function() has = o:hasComponent(ComponentType.FluidContainer) end)
    return has
end
local function fitTank(o, kind)
    local t = F.tank(kind)
    if not t or hasTank(o) then return false end
    local ok = pcall(function()
        local f = ComponentType.FluidContainer:CreateComponent()
        f:setCapacity(t.capacity or 40)
        if t.name then f:setContainerName(t.name) end
        f:setInputLocked(false)
        f:setCanPlayerEmpty(true)
        GameEntityFactory.AddComponent(o, false, f)
    end)
    if not ok then say("could not give the anchor its water tank") end
    return ok
end
SC.fitTank = fitTank
-- parkTank(o, sq) -> a holder carrying the tank (water and all), or nil; unparkTank(o, h) puts it back
local function parkTank(o, sq)
    if not hasTank(o) then return nil end
    local h
    local ok = pcall(function()
        h = IsoObject.new(sq, SC.SPRITE, SC.SPRITE)       -- never added to a square: a holder, not an object
        GameEntityFactory.TransferComponent(o, h, ComponentType.FluidContainer)
    end)
    if not (ok and h) then return nil end
    SC.stats.tankParked = SC.stats.tankParked + 1
    return h
end
local function unparkTank(o, h)
    if h then pcall(function() GameEntityFactory.TransferComponent(h, o, ComponentType.FluidContainer) end) end
end
SC.parkTank, SC.unparkTank = parkTank, unparkTank

local function setTile(st, u, x, y, z)
    st.ax, st.ay, st.az = x, y, z
    carMdSet(u, SC.MD_X, x); carMdSet(u, SC.MD_Y, y); carMdSet(u, SC.MD_Z, z)
end

local function build(st, u, sq)
    local o
    local ok, err = pcall(function()
        o = IsoObject.new(sq, SC.SPRITE, SC.SPRITE)     -- THREE arguments (hard rule 1)
        o:getModData()[F.BOX_TAG] = u.id
        sq:AddTileObject(o)
    end)
    if not (ok and o) then say("car %s: could not build the anchor -- %s", tostring(u.id), tostring(err)); return nil end
    fit(o, sq, u.kind)
    tellAdd(o)                                           -- AFTER every container...
    fitTank(o, u.kind)                                   -- ...and the tank after the object (header)
    SC.stats.built = SC.stats.built + 1
    setTile(st, u, sq:getX(), sq:getY(), sq:getZ())
    return o
end

-- bind(st, u, tile) -> true once the anchor is known in the world (adopted or built)
local function bind(st, u, tile)
    local rx, ry, rz = tonumber(carMdGet(u, SC.MD_X)), tonumber(carMdGet(u, SC.MD_Y)), tonumber(carMdGet(u, SC.MD_Z))
    if rx and not sqAt(rx, ry, rz) then SC.stats.deferred = SC.stats.deferred + 1; return false end
    if not sqAt(tile.x, tile.y, tile.z) then SC.stats.deferred = SC.stats.deferred + 1; return false end
    local o, osq
    if rx then o, osq = findNear(rx, ry, rz, 1, u.id) end
    if not o then
        -- singleplayer drags it up to its LEASH behind a rolling car with nobody aboard, this server up
        -- to SC.LEASH -- the wider of the two (the mutation run found the search a server leash short)
        local unloaded
        o, osq, unloaded = findNear(tile.x, tile.y, tile.z, math.max(F.C.LEASH or 20, SC.LEASH) + 1, u.id)
        if not o and unloaded > 0 and (st.waits or 0) < SC.WIDE_WAITS then
            st.waits = (st.waits or 0) + 1
            SC.stats.deferred = SC.stats.deferred + 1
            return false
        end
    end
    if o then
        local h = parkTank(o, osq)
        if fit(o, osq, u.kind) then
            -- re-sent as a removal and an add, never in place (the containers' indices are new)
            tellRemove(osq, o)
            RR.WorldObj.remove(osq, o)
            osq:AddTileObject(o)
            tellAdd(o)
            SC.stats.refitted = SC.stats.refitted + 1
        end
        unparkTank(o, h)
        if fitTank(o, u.kind) then SC.stats.refitted = SC.stats.refitted + 1 end
        setTile(st, u, osq:getX(), osq:getY(), osq:getZ())
        SC.stats.adopted = SC.stats.adopted + 1
    else
        if rx then
            say("car %s: its anchor was not found at %d,%d -- making a new, EMPTY one", tostring(u.id), rx, ry)
            SC.stats.lost = SC.stats.lost + 1
        end
        if not build(st, u, sqAt(tile.x, tile.y, tile.z)) then return false end
    end
    st.bound, st.waits = true, 0
    return true
end
SC.bind = bind

local function move(st, u, o, from, to)
    if not RR.WorldObj.alive(from, o) then st.bound = false; return false end   -- a pooled handle
    local h = parkTank(o, from)                          -- the tank waits out the move (header)
    tellRemove(from, o)                                  -- the clients first
    from:RemoveTileObject(o)
    local ok = pcall(function()
        o:setSquare(to)
        for k = 0, o:getContainerCount() - 1 do o:getContainerByIndex(k):setSourceGrid(to) end
        to:AddTileObject(o)
    end)
    if not ok then
        unparkTank(o, h)
        say("car %s: FAULT -- the anchor could not be moved", tostring(u.id)); st.bound = false; return false
    end
    tellAdd(o)
    unparkTank(o, h)                                     -- after the object: its sync lands on it
    setTile(st, u, to:getX(), to:getY(), to:getZ())
    SC.stats.moved = SC.stats.moved + 1
    return true
end

--------------------------------------------------------------------------
-- 9b: THE PIECES -- the bunk and the two chairs (owner's decision: as in singleplayer, §16.9). Hidden
-- vanilla-class objects on OUR tiles (rr_caboose_01_*, tiledef 4817 -- a dedicated server loads it) on the
-- level-0 square under each piece, tag `rrFix` = "<car id>:<key>" (SAVE FORMAT), laid while the caboose
-- STANDS (after RR_CabooseFix.C.SETTLE) and lifted the tick it rolls -- so a piece's address never changes
-- under a man using it. Laid = AddTileObject then told; lifted = told FIRST, then removed. A piece saved
-- in the world (a server restart, a world carried over from singleplayer) is recorded as LOOSE when its
-- square loads, and ADOPTED by the next pass that wants it on that square with that sprite, or removed.
--------------------------------------------------------------------------
SC.PIECES = true
SC.pieces = {}           -- tag -> { obj, sq, car, x, y, z, sprite }
SC.loose = {}            -- tag -> { obj, sq } found on a loaded square, not yet ours
SC.stats.piecesLaid, SC.stats.piecesLifted, SC.stats.piecesAdopted, SC.stats.piecesSwept = 0, 0, 0, 0

local function pieceTag(o)
    local v
    pcall(function() if o:hasModData() then v = o:getModData()[F.TAG] end end)
    return v
end

local function layPiece(w, carId)
    local sq = sqAt(w.x, w.y, w.z)
    if not sq then return false end
    local o
    local ok, err = pcall(function()
        o = IsoObject.new(sq, w.sprite, w.sprite)        -- THREE arguments (hard rule 1)
        o:getModData()[F.TAG] = w.tag
        sq:AddTileObject(o)
    end)
    if not (ok and o) then say("could not lay %s -- %s", tostring(w.tag), tostring(err)); return false end
    tellAdd(o)
    SC.pieces[w.tag] = { obj = o, sq = sq, car = carId, x = w.x, y = w.y, z = w.z, sprite = w.sprite }
    SC.stats.piecesLaid = SC.stats.piecesLaid + 1
    return true
end

local function liftPiece(tag)
    local h = SC.pieces[tag]
    SC.pieces[tag] = nil
    if not (h and h.obj and h.sq) then return end
    if RR.WorldObj.alive(h.sq, h.obj) then
        tellRemove(h.sq, h.obj)                          -- the clients first
        RR.WorldObj.remove(h.sq, h.obj)
    end
    SC.stats.piecesLifted = SC.stats.piecesLifted + 1
end
SC.liftPiece = liftPiece

-- the loose pieces of car `id`: adopted when wanted exactly where they stand, else removed
local function settleLoose(id, want)
    for tag, l in pairs(SC.loose) do
        local car = F.parseTag(tag)
        if car == id then
            SC.loose[tag] = nil
            local w = want[tag]
            local sprite
            pcall(function() sprite = l.obj:getSpriteName() end)
            if w and not SC.pieces[tag] and l.sq:getX() == w.x and l.sq:getY() == w.y and l.sq:getZ() == w.z
               and sprite == w.sprite and RR.WorldObj.alive(l.sq, l.obj) then
                SC.pieces[tag] = { obj = l.obj, sq = l.sq, car = id, x = w.x, y = w.y, z = w.z, sprite = w.sprite }
                SC.stats.piecesAdopted = SC.stats.piecesAdopted + 1
            elseif RR.WorldObj.alive(l.sq, l.obj) then
                tellRemove(l.sq, l.obj)
                RR.WorldObj.remove(l.sq, l.obj)
                SC.stats.piecesSwept = SC.stats.piecesSwept + 1
            end
        end
    end
end

local wantScratch, haveScratch, adds, drops = {}, {}, {}, {}
local function piecesFor(u, pose, standing, st)
    local want = wantScratch
    for k in pairs(want) do want[k] = nil end
    if standing and (st.stood or 0) >= (F.C.SETTLE or 1) and not u.wreck then
        F.plan(u.id, u.kind, pose, RR.CarInterior.toWorld, want)
    end
    settleLoose(u.id, want)
    for k in pairs(haveScratch) do haveScratch[k] = nil end
    for tag, h in pairs(SC.pieces) do
        if h.car == u.id then
            if RR.WorldObj.alive(h.sq, h.obj) then haveScratch[tag] = h else SC.pieces[tag] = nil end
        end
    end
    for k = #adds, 1, -1 do adds[k] = nil end
    for k = #drops, 1, -1 do drops[k] = nil end
    F.reconcile(haveScratch, want, adds, drops)
    for _, tag in ipairs(drops) do liftPiece(tag) end
    for _, tag in ipairs(adds) do layPiece(want[tag], u.id) end
end

function SC.onLoadSquare(sq)
    if not (SC.PIECES and sq) then return end
    -- only the square's objects WITH modData -- one walk shared by every handler (RR_WorldObj, #12)
    for _, o in ipairs(RR.WorldObj.modObjects(sq)) do
        local tag = pieceTag(o)
        if tag ~= nil then
            local h = SC.pieces[tag]
            if not (h and h.obj == o) then SC.loose[tag] = { obj = o, sq = sq } end
        end
    end
end

--------------------------------------------------------------------------
-- 9c: THE ELECTRICITY ON A SERVER (owner's decision 2, §16.15). The rules are RR_CaboosePower's; this is
-- the server's binding of them, singleplayer's (RR_CaboosePowerClient) re-done where the server owns the
-- facts: the battery is booked HERE (game hours onto rrCbCharge / rrCbLamps / rrCbFridge / rrCbAt on the
-- car's animal -- the same save keys), the source is the server's (the axle by its speed, a running
-- generator under the car by RR_TankPower's square rule, grid held false), the FRIDGE is the anchor's
-- (9a) -- cold while it runs, and the age vanilla's Food.update gave its food (server-only: Food.java:381)
-- handed back by vanilla's own FridgeFactor / FoodRotSpeed and told to the clients (sendItemStats), and
-- the caboose's share goes into the generator's fuel bill (IsoGenerator burns only on the server). Every
-- client is told the state as the per-car field `cb` (RR_CaboosePower.wire) -- only when it changes --
-- and draws its own lamps, lit windows and panel from it. A panel switch is `cbpower { car, what }`
-- from a man IN that cabin (the server's deck latch).
--------------------------------------------------------------------------
SC.POWER = true
SC.GROUND_MS = 1000      -- real ms between generator probes of the squares under a standing car
SC.GEN_SCAN_MS = 2000    -- real ms between scans for a generator while none is known
SC.GEN_APPLY_MS = 500    -- real ms between bills: every caboose's share, summed per generator
SC.CREDIT_HOURS = 0.25   -- game hours of fridge running handed back to its food at once (see powerFor)
SC.power = {}            -- car id -> { st, animal, src, ground, groundAt, seen, wired, gen, genScanAt }
SC.gens = {}             -- "x,y,z" -> { g, rec, ours, parts }
SC.stats.booked, SC.stats.credited, SC.stats.wireSent, SC.stats.toggles, SC.stats.genSets = 0, 0, 0, 0, 0
SC.stats.toggleRefused = 0

local P = RR.CaboosePower
local function kindOf(u) return RR.Consist and RR.Consist.KINDS and RR.Consist.KINDS[u.kind or ""] end
local function hasPower(u)
    local K = kindOf(u)
    return K ~= nil and (K.fixturePanel ~= nil or K.cabinLamps ~= nil)
end
local function nowMs() return getTimestampMs and getTimestampMs() or 0 end
local function sandbox(name, dflt)
    local v
    pcall(function() v = SandboxVars and SandboxVars[name] end)
    return tonumber(v) or dflt
end

function SC.powerEntry(u)
    local e = SC.power[u.id]
    if e and e.animal == u.animal and u.animal ~= nil then return e end
    if not u.animal then return nil end
    local md
    pcall(function() md = u.animal:getModData() end)
    if not md then return nil end
    e = { st = P.read(md), animal = u.animal, src = "battery", wired = nil }
    SC.power[u.id] = e
    return e
end

local function groundPowered(u, pose)
    local K = kindOf(u)
    if not (K and pose) then return false end
    local half = (K.bodyLength or 10) * 0.5
    local wid = (K.bodyWidth or 3) * 0.5 - 0.3
    local z = math.floor((tonumber(pose.z) or 0) + 0.001)
    local allowExt = RR.TankPower.allowExterior()
    local seen = {}
    local uu = -half
    while uu <= half + 1e-6 do
        for _, ww in ipairs({ -wid, 0, wid }) do
            local x, y = RR.CarInterior.toWorld(pose, uu, ww)
            local tx, ty = math.floor(x), math.floor(y)
            local key = tx .. "," .. ty
            if not seen[key] then
                seen[key] = true
                local sq = sqAt(tx, ty, z)
                if sq and RR.TankPower.squarePowered(sq, allowExt, true) then return true end
            end
        end
        uu = uu + 1
    end
    return false
end
SC.groundPowered = groundPowered

-- the fridge: the anchor's container of type rrcbfridge (9a)
local function fridgeOf(u)
    local st = SC.cars[u.id]
    if not (st and st.bound and st.ax) then return nil end
    local o = findNear(st.ax, st.ay, st.az, 1, u.id)
    if not o then return nil end
    local c
    pcall(function()
        for k = 0, o:getContainerCount() - 1 do
            local x = o:getContainerByIndex(k)
            if x and x:getType() == "rrcbfridge" then c = x; return end
        end
    end)
    return c
end
SC.fridgeOf = fridgeOf

-- tankResync(player, args) -- run 4 #16 (2026-10-22): a client says its copy of car `args.car`'s anchor carries
-- NO water tank (every sink click there found nothing; the tank reaches a client only through the engine's
-- registration sync, addressed by the object's INDEX on its square, and one client in the logs held the anchor
-- without it while another, the same second, had it). The tank is parked and put back -- the engine syncs it
-- again, as after a move -- and the asker is told the server's index of the anchor and the square's objects,
-- which his client compares with its own list (RR_CabooseFixClient prints MISMATCH when they differ).
-- Rate-limited per car (SC.RESYNC_MS).
SC.RESYNC_MS = 3000
SC.stats.tankResync, SC.stats.tankResyncRefused = 0, 0
SC._resyncAt = {}
function SC.tankResync(player, args)
    local id = args and args.car
    local st = id ~= nil and SC.cars[id]
    local now = getTimestampMs and getTimestampMs() or 0
    if not (st and st.bound and st.ax) or now - (SC._resyncAt[id] or -1e9) < SC.RESYNC_MS then
        SC.stats.tankResyncRefused = SC.stats.tankResyncRefused + 1
        return false
    end
    SC._resyncAt[id] = now
    local o, sq = findNear(st.ax, st.ay, st.az, 1, id)
    if not o then SC.stats.tankResyncRefused = SC.stats.tankResyncRefused + 1; return false end
    -- o:sync() -- SyncIsoObject, the object's fluid container in it, to every client (vanilla's own server Lua
    -- calls it: ClientCommands.lua, hutch:sync()). NOT a park and unpark of the tank: GameEntity.addComponent
    -- registers -- and so syncs -- only an entity NOT yet in the entity manager (GameEntity.java:270), and the
    -- anchor already is; the first build of this re-sync did exactly that and sent nothing (testbed 2026-10-22:
    -- five asks, the tank never arrived, "tank: MISSING" in the client's report)
    local okS = pcall(function() o:sync() end)
    if okS then SC.stats.tankResync = SC.stats.tankResync + 1 else SC.stats.tankResyncRefused = SC.stats.tankResyncRefused + 1 end
    local names, idx = {}, -1
    pcall(function()
        local objs = sq:getObjects()
        for k = 0, objs:size() - 1 do
            local x = objs:get(k)
            if x == o then idx = k end
            names[#names + 1] = tostring(x:getSpriteName())
        end
    end)
    say("car %s: %s says its anchor has no water tank -- re-synced (index %d on %d,%d: %s)", tostring(id),
        tostring(player and player:getUsername()), idx, sq:getX(), sq:getY(), table.concat(names, ", "))
    pcall(function()
        sendServerCommand(player, "RailroaderMP", "cbtank", { car = id, x = sq:getX(), y = sq:getY(), z = sq:getZ(),
                                                              idx = idx, n = #names, objs = table.concat(names, ",") })
    end)
    return true
end

local function creditItem(it, days)
    local ok = pcall(function()
        if it:isFrozen() then return end
        it:updateAge()
        local a = it:getAge() - days
        if a < 0 then a = 0 end
        it:setAge(a)
    end)
    if ok then
        SC.stats.credited = SC.stats.credited + 1
        pcall(function() sendItemStats(it) end)          -- the clients see the food's new age
    end
end
local function eachItem(cont, fn)
    local items = cont:getItems()
    for k = 0, items:size() - 1 do
        local it = items:get(k)
        if it then
            fn(it)
            if instanceof(it, "InventoryContainer") then
                local inner
                pcall(function() inner = it:getInventory() end)
                if inner then
                    local ii = inner:getItems()
                    for j = 0, ii:size() - 1 do local x = ii:get(j); if x then fn(x) end end
                end
            end
        end
    end
end
function SC.creditFridge(cont, e, hours)
    local days = P.ageCredit(hours, sandbox("FridgeFactor", 3), sandbox("FoodRotSpeed", 3))
    local seen, now = e.seen, {}
    eachItem(cont, function(it)
        local id
        pcall(function() id = it:getID() end)
        if id == nil then return end
        now[id] = true
        if days > 0 and instanceof(it, "Food") and (seen == nil or seen[id]) then creditItem(it, days) end
    end)
    e.seen = now
end

-- the generator's bill (singleplayer's, RR_CaboosePowerClient's header): the nearest running one in range
local function genKey(g)
    local sq = g and g:getSquare()
    if not sq then return nil end
    return sq:getX() .. "," .. sq:getY() .. "," .. sq:getZ()
end
local function genAlive(g)
    if not g then return false end
    local ok, v = pcall(function() return g:getSquare() ~= nil and g:getObjectIndex() ~= -1 and g:isActivated() end)
    return ok and v == true
end
local function findGenerator(u, pose)
    local K = kindOf(u)
    if not (K and pose) then return nil end
    local R = math.ceil(sandbox("GeneratorTileRange", 20) + (K.bodyLength or 10) * 0.5)
    local cx, cy = math.floor(pose.x), math.floor(pose.y)
    local z = math.floor((tonumber(pose.z) or 0) + 0.001)
    local best, bd = nil, nil
    for dy = -R, R do
        for dx = -R, R do
            local d2 = dx * dx + dy * dy
            if d2 <= R * R and (not bd or d2 < bd) then
                local sq = sqAt(cx + dx, cy + dy, z)
                local g = sq and sq:getGenerator()
                if g and genAlive(g) then best, bd = g, d2 end
            end
        end
    end
    return best
end
local genSum = {}
local function genCollect(u, e, pose, t)
    if not (e and e.src == "ground") then e.gen = nil; return end
    if not genAlive(e.gen) then
        e.gen = nil
        if e.genScanAt == nil or t - e.genScanAt >= SC.GEN_SCAN_MS then
            e.genScanAt = t
            e.gen = findGenerator(u, pose)
        end
    end
    local key = e.gen and genKey(e.gen)
    if not key then return end
    local raw, parts = P.genLoad(e.st)
    -- keyed by CAR: every record is passed over every few ticks and the bill is applied on a timer, so a
    -- caboose counted twice between two applies must not double its share
    local s = genSum[key] or { g = e.gen, byCar = {}, parts = {} }
    s.byCar[u.id] = raw
    for _, q in ipairs(parts) do s.parts[q] = true end
    genSum[key] = s
end
function SC.genApply()
    local mult = sandbox("GeneratorFuelConsumption", 1)
    for key, s in pairs(genSum) do
        if not SC.gens[key] then
            SC.gens[key] = { g = s.g }
            pcall(function() s.g:setSurroundingElectricity() end)
        end
    end
    for key, rec in pairs(SC.gens) do
        local s = genSum[key]
        local ours = 0
        if s then for _, v in pairs(s.byCar) do ours = ours + v end end
        rec.parts = s and s.parts or {}
        if mult > 0 and genAlive(rec.g) then
            local cur
            pcall(function() cur = rec.g:getTotalPowerUsing() / mult end)
            if cur then
                local total, nrec = P.genAccount(rec.rec, cur, ours)
                if math.abs(total - cur) > 1e-6 then
                    pcall(function() rec.g:setTotalPowerUsing(total) end)
                    SC.stats.genSets = SC.stats.genSets + 1
                end
                rec.rec = nrec
            end
        end
        rec.ours = ours
        if ours <= 0 then SC.gens[key] = nil end
    end
    for k in pairs(genSum) do genSum[k] = nil end
end

-- tell(rec, u): the car's `cb` to every client -- a train's by its `unit` event, a cut's by its packet
local function tell(rec, u)
    SC.stats.wireSent = SC.stats.wireSent + 1
    local ST = RR.ServerTrain
    if not ST then return end
    if rec.isCut then
        if ST.cutChanged then pcall(ST.cutChanged, rec) end
    elseif ST.sendUnit then
        pcall(ST.sendUnit, rec, u)
    end
end
local function wireNow(rec, u, e)
    local w = P.wire(e.st, e.src, e.fireR)
    local key = P.wireKey(w)
    if key ~= e.wired then
        e.wired = key
        u.cb = w
        tell(rec, u)
    end
end

local function powerFor(rec, u, pose)
    local e = SC.powerEntry(u)
    if not e then return end
    local t = nowMs()
    local v = rec.isCut and 0 or math.abs((rec.drive and rec.drive.v) or 0)
    local axle = P.axle(v, u.wreck ~= nil)
    local ground = false
    if not axle then
        if e.groundAt == nil or t - e.groundAt >= SC.GROUND_MS then
            e.ground = groundPowered(u, pose)
            e.groundAt = t
        end
        ground = e.ground == true
    else
        e.groundAt = nil
    end
    local st = e.st
    local cont = fridgeOf(u)
    local H
    pcall(function() H = getGameTime():getWorldAgeHours() end)
    H = tonumber(H)
    -- a switched-on fridge whose container is not here yet: book nothing (the food would lose the hours)
    if H and not (st.fridge and not cont) then
        if st.at == nil then st.at = H end
        local dt = H - st.at
        if dt < 0 then dt = 0 end
        local powered = P.step(st, dt, axle, ground)
        st.at = H
        e.src = P.source(st, axle, ground)
        if cont then
            pcall(function() cont:setCustomTemperature((st.fridge and e.src ~= "none") and P.C.COLD or 0) end)
            -- the food's age is handed back in BATCHES of CREDIT_HOURS (and when the fridge goes off): each
            -- credit is a sendItemStats per food item to every client, and per pass it was ten a second
            -- (testbed 2026-10-15: 5609 credits in eight minutes)
            e.creditH = (e.creditH or 0) + (st.fridge and powered or 0)
            if e.creditH >= SC.CREDIT_HOURS or (not st.fridge and e.creditH > 0) then
                SC.creditFridge(cont, e, e.creditH)
                e.creditH = 0
            end
        end
        if dt > 0 then SC.stats.booked = SC.stats.booked + 1 end
        pcall(function() P.write(u.animal:getModData(), st) end)
    end
    wireNow(rec, u, e)
    genCollect(u, e, pose, t)
end

-- toggle(player, { car, what }) -> ok: a panel switch from a man IN that caboose's cabin (the deck latch:
-- on this car, |u| within the end wall's outer face -- the sight walls' own "in the cabin" rule)
function SC.toggle(player, args)
    local what = args and args.what
    if what ~= "lamps" and what ~= "fridge" then return false end
    local ST = RR.ServerTrain
    local rec, i, u
    -- (not `ST and ST.findCar and ST.findCar(...)`: an `and` expression keeps only the FIRST of its values)
    if ST and ST.findCar then rec, i, u = ST.findCar(args.car) end
    if not (rec and u and hasPower(u)) then SC.stats.toggleRefused = SC.stats.toggleRefused + 1; return false end
    local d = ST.onDeck and ST.onDeck(player)
    local g = RR.CarInterior.geom(u.kind)
    if not (d and d.id == u.id and g and math.abs(tonumber(d.u) or 99) <= (g.wallOut or g.halfLen or 0)) then
        SC.stats.toggleRefused = SC.stats.toggleRefused + 1
        print(string.format("[Railroader] caboose (server): panel switch refused for %s -- not in the cabin of car %s",
            tostring(player:getUsername()), tostring(args.car)))
        return false
    end
    local e = SC.powerEntry(u)
    if not e then return false end
    e.st[what] = not e.st[what]
    pcall(function() P.write(u.animal:getModData(), e.st) end)
    SC.stats.toggles = SC.stats.toggles + 1
    wireNow(rec, u, e)
    return true
end

--------------------------------------------------------------------------
-- 9d: THE STOVE ON A SERVER (owner's decision 3, §16.15, and his 2026-10-15 pick: COLD ON A LEASH).
-- A hidden vanilla IsoFireplace (our tile, container rrcbstove, tag rrFixStove = the car's id -- the
-- singleplayer object, SAVE FORMAT) laid by the server like the anchor and followed the same way: on
-- SC.LEASH while the car rolls, exactly under the drawn stove once she has stood SC.SETTLE. Its CONTENTS
-- ride in it, so the pot is in the loot panel on the move as the cabinets are.
-- THE FIRE IS THE OBJECT'S ONLY WHILE IT STANDS WHERE IT WAS PUT. The tick the car leaves that state the
-- object is put out (setLit(false), told to every client by STATE) and the record takes the fire over --
-- lit and fuel (RR_CabooseFix.fireRead / fireBurn, vanilla's minutes), persisted on the car's animal; at
-- the next stop it is handed back (setFuelAmount, setLit, STATE). Meanwhile:
--   * the BODY's warmth is the server's: RR_ServerShelter binds RR_Shelter's stove to SC.stoveHeat
--     (lit, fuel, the DRAWN stove's point), and while the real stove burns it is MIRRORED by an
--     IsoHeatSource on its own square -- IsoFireplace.update returns on a server before it makes one
--     (IsoFireplace.java :401-408), so without the mirror a burning stove warmed a client's moodle and
--     nobody's body;
--   * every client draws the fire's light and sound itself from the car's `cb.t` (the radius) --
--     RR_CabooseFixClient's virtual fire, at the drawn stove, while the real object is cold.
-- Knob (live): RR.ServerCaboose.STOVE (false = no stove on a server, 9c's server).
--------------------------------------------------------------------------
SC.STOVE = true
SC.STOVE_MD_X, SC.STOVE_MD_Y, SC.STOVE_MD_Z = "rrFixStoveX", "rrFixStoveY", "rrFixStoveZ"   -- SAVE FORMAT
SC.stoves = {}           -- car id -> { bound, x, y, z, waits, heat }
SC.stats.stoveBuilt, SC.stats.stoveAdopted, SC.stats.stoveMoved, SC.stats.stoveTaken = 0, 0, 0, 0
SC.stats.stoveGiven, SC.stats.stoveBurnt, SC.stats.stoveLost = 0, 0, 0

local function stoveTag(o)
    local v
    pcall(function() if o:hasModData() then v = o:getModData()[F.STOVE_TAG] end end)
    return v
end
local function findStoveOn(sq, id)
    if not sq then return nil end
    local found
    pcall(function()
        local objs = sq:getObjects()
        for k = 0, objs:size() - 1 do
            local o = objs:get(k)
            if stoveTag(o) == id then found = o; return end
        end
    end)
    return found
end
local function findStoveNear(x, y, z, r, id)
    local unloaded = 0
    for dx = -r, r do
        for dy = -r, r do
            local sq = sqAt(x + dx, y + dy, z)
            if not sq then unloaded = unloaded + 1
            else
                local o = findStoveOn(sq, id)
                if o then return o, sq, unloaded end
            end
        end
    end
    return nil, nil, unloaded
end
SC.findStoveNear = findStoveNear

local function setStoveTile(s, u, x, y, z)
    s.x, s.y, s.z = x, y, z
    carMdSet(u, SC.STOVE_MD_X, x); carMdSet(u, SC.STOVE_MD_Y, y); carMdSet(u, SC.STOVE_MD_Z, z)
end

local function buildStove(s, u, sq, spec)
    local o
    local ok, err = pcall(function()
        o = IsoFireplace.new(getCell(), sq, getSprite(spec.sprite))
        o:getModData()[F.STOVE_TAG] = u.id
        sq:AddTileObject(o)
        local c = o:getContainer()
        if c then c:setExplored(true) end
    end)
    if not (ok and o) then say("car %s: could not build the stove -- %s", tostring(u.id), tostring(err)); return nil end
    tellAdd(o)
    SC.stats.stoveBuilt = SC.stats.stoveBuilt + 1
    setStoveTile(s, u, sq:getX(), sq:getY(), sq:getZ())
    return o
end

-- bindStove(s, u, tile, spec) -> true once the stove is known in the world (adopted or built): the
-- anchor's rule -- the saved tile, then a search as wide as the leash, an unloaded square waits
local function bindStove(s, u, tile, spec)
    local rx, ry, rz = tonumber(carMdGet(u, SC.STOVE_MD_X)), tonumber(carMdGet(u, SC.STOVE_MD_Y)), tonumber(carMdGet(u, SC.STOVE_MD_Z))
    if rx and not sqAt(rx, ry, rz) then return false end
    if not sqAt(tile.x, tile.y, tile.z) then return false end
    local o, osq
    if rx then o, osq = findStoveNear(rx, ry, rz, 1, u.id) end
    if not o then
        local unloaded
        o, osq, unloaded = findStoveNear(tile.x, tile.y, tile.z, math.max(F.C.LEASH or 20, SC.LEASH) + 1, u.id)
        if not o and unloaded > 0 and (s.waits or 0) < SC.WIDE_WAITS then
            s.waits = (s.waits or 0) + 1
            return false
        end
    end
    if o then
        setStoveTile(s, u, osq:getX(), osq:getY(), osq:getZ())
        SC.stats.stoveAdopted = SC.stats.stoveAdopted + 1
    else
        if rx then
            say("car %s: its stove was not found at %d,%d -- making a new, EMPTY one", tostring(u.id), rx, ry)
            SC.stats.stoveLost = SC.stats.stoveLost + 1
        end
        if not buildStove(s, u, sqAt(tile.x, tile.y, tile.z), spec) then return false end
    end
    s.bound, s.waits = true, 0
    return true
end

local function moveStove(s, u, o, from, to)
    if not RR.WorldObj.alive(from, o) then s.bound = false; return false end   -- a pooled handle
    tellRemove(from, o)                                  -- the clients first
    from:RemoveTileObject(o)
    local ok = pcall(function()
        o:setSquare(to)
        local c = o:getContainer()
        if c then c:setSourceGrid(to) end
        to:AddTileObject(o)
    end)
    if not ok then say("car %s: FAULT -- the stove could not be moved", tostring(u.id)); s.bound = false; return false end
    tellAdd(o)
    setStoveTile(s, u, to:getX(), to:getY(), to:getZ())
    SC.stats.stoveMoved = SC.stats.stoveMoved + 1
    return true
end

local function objFire(o)
    local lit, fuel = false, 0
    pcall(function() lit = o:isLit() == true; fuel = o:getFuelAmount() end)
    return lit, tonumber(fuel) or 0
end
local function sendState(o)
    pcall(function() o:sendObjectChange(IsoObjectChange.STATE) end)
end

-- the mirror: an IsoHeatSource on the real stove's square while it burns (see the header)
local function heatMirror(s, o, sq, lit, fuel)
    local cell = getCell()
    if lit and sq and cell then
        local r = F.fireRadius(fuel)
        local h = s.heat
        if h and (s.hx ~= sq:getX() or s.hy ~= sq:getY() or s.hz ~= sq:getZ()) then
            pcall(function() cell:removeHeatSource(h) end); h = nil; s.heat = nil
        end
        if not h then
            pcall(function()
                h = IsoHeatSource.new(sq:getX(), sq:getY(), sq:getZ(), r, RR.Shelter and RR.Shelter.STOVE_C or 35)
                cell:addHeatSource(h)
            end)
            s.heat, s.hx, s.hy, s.hz = h, sq:getX(), sq:getY(), sq:getZ()
        elseif s.hr ~= r then
            pcall(function() h:setRadius(r) end)
        end
        s.hr = r
    elseif s.heat then
        local h = s.heat
        s.heat = nil
        if cell then pcall(function() cell:removeHeatSource(h) end) end
    end
end

-- the fire record of car u (on its power entry; read from the car's animal the first time)
local function fireOf(e, u)
    if e.fire == nil then
        local md
        pcall(function() md = u.animal:getModData() end)
        e.fire = (md and F.fireRead(md)) or false
    end
    return e.fire or nil
end
local function fireSave(u, fs)
    pcall(function() F.fireWrite(u.animal:getModData(), fs) end)
end

local function stoveFor(rec, u, pose, standing, st)
    local spec = F.stove(u.kind)
    if not spec then return end
    local e = SC.powerEntry(u)
    if not e then return end
    local tile = F.stoveTile(u.kind, pose, RR.CarInterior.toWorld)
    if not tile then return end
    local s = SC.stoves[u.id]
    if not s then s = {}; SC.stoves[u.id] = s end
    local fs = fireOf(e, u)
    local H
    pcall(function() H = getGameTime():getWorldAgeHours() end)
    H = tonumber(H)
    -- the record's fire burns whatever happens to the object (unloaded ground included)
    if fs and fs.lit and H then
        if fs.at and H > fs.at then
            local burnt = F.fireBurn(fs, H - fs.at)
            if burnt > 0 then SC.stats.stoveBurnt = SC.stats.stoveBurnt + burnt; fireSave(u, fs) end
        end
        fs.at = H
    end
    local o, osq
    if s.bound or bindStove(s, u, tile, spec) then
        o, osq = findStoveNear(s.x, s.y, s.z, 1, u.id)
        if not o then s.bound = false end
    end
    local placed = standing and (st.stood or 0) >= SC.SETTLE and not u.wreck
    if o then
        if osq:getX() ~= s.x or osq:getY() ~= s.y then setStoveTile(s, u, osq:getX(), osq:getY(), osq:getZ()) end
        if not placed then
            -- the object's fire becomes the record's (and a fire lit on it by a late action too)
            local lit, fuel = objFire(o)
            if lit then
                fs = fs or { lit = false, fuel = 0, acc = 0 }
                fs.lit, fs.fuel, fs.acc, fs.at = true, math.floor(fuel), 0, H   -- burning from now
                pcall(function() o:setLit(false) end)
                sendState(o)
                e.fire = fs
                fireSave(u, fs)
                SC.stats.stoveTaken = SC.stats.stoveTaken + 1
            end
        end
        local slack = placed and 0 or SC.LEASH
        if F.anchorPlan({ x = s.x, y = s.y, z = s.z }, tile, slack) == "move" then
            local to = sqAt(tile.x, tile.y, tile.z)
            if to and moveStove(s, u, o, osq, to) then osq = to end
        end
        local exact = osq:getX() == tile.x and osq:getY() == tile.y and osq:getZ() == tile.z
        if placed and exact and fs then
            -- the stop: the record hands its fire back to the object
            pcall(function()
                o:setFuelAmount(math.floor(fs.fuel or 0))
                o:setLit(fs.lit == true)
                if fs.lit then local c = o:getContainer(); if c then c:addItemsToProcessItems() end end
            end)
            sendState(o)
            e.fire, fs = false, nil
            fireSave(u, nil)
            SC.stats.stoveGiven = SC.stats.stoveGiven + 1
        end
        local lit, fuel = objFire(o)
        heatMirror(s, o, osq, lit and placed and exact, fuel)
        if fs and fs.lit then e.fireR = F.fireRadius(fs.fuel)
        elseif lit then e.fireR = F.fireRadius(fuel)
        else e.fireR = nil end
    else
        heatMirror(s, nil, nil, false, 0)
        e.fireR = (fs and fs.lit) and F.fireRadius(fs.fuel) or nil
    end
    wireNow(rec, u, e)
end
SC.stoveFor = stoveFor

-- stoveHeat(carId) -> lit, fuel, wx, wy: RR_Shelter's stove binding on a server -- the DRAWN stove's
-- point, and the fire's fuel from whoever owns it (the record on the move, the object at a stop)
function SC.stoveHeat(id)
    if not SC.STOVE then return nil end
    local ST = RR.ServerTrain
    local rec, i, u
    if ST and ST.findCar then rec, i, u = ST.findCar(id) end
    if not (rec and u) then return nil end
    local spec = F.stove(u.kind)
    local e = SC.power[u.id]
    if not (spec and e and e.fireR) then return false end
    local fuel
    local fs = e.fire
    if fs and fs.lit then fuel = fs.fuel
    else
        local s = SC.stoves[u.id]
        local o = s and s.bound and findStoveNear(s.x, s.y, s.z, 1, u.id)
        if o then local _, f = objFire(o); fuel = f end
    end
    fuel = fuel or F.fuelForRadius(e.fireR)
    local pose = poseOf(rec, i, u)
    if not pose then return true, fuel, nil, nil end
    local wx, wy = RR.CarInterior.toWorld(pose, spec.u or 0, spec.w or 0)
    return true, fuel, wx, wy
end

--------------------------------------------------------------------------
-- 10d: WHAT RR_CabooseSpawnWork FILLS (server/RR_ServerCabooseSpawn's io). nil / false while the object is
-- not in the world yet -- the work waits and asks again, exactly as singleplayer's binding does.
--   containerFor(u, key) -> the anchor's locker `key` (RR_KindCB.fixtureLockers: cabinetP / cabinetN /
--                           fridge), or the stove's own container for key "stove"
--   addWater(u, litres)  -> true once the anchor carries its tank; IsoObject.addFluid syncs it itself
--                           (IsoObject:2777-2786 -> sync())
--------------------------------------------------------------------------
local function anchorObj(u)
    local st = u and SC.cars[u.id]
    if not (st and st.bound and st.ax) then return nil end
    return (findNear(st.ax, st.ay, st.az, 1, u.id))
end
function SC.containerFor(u, key)
    if not (u and key) then return nil end
    if key == "stove" then
        local s = SC.stoves[u.id]
        local o = s and s.bound and findStoveNear(s.x, s.y, s.z, 1, u.id)
        local c
        if o then pcall(function() c = o:getContainer() end) end
        return c
    end
    local o = anchorObj(u)
    if not o then return nil end
    local lockers = F.lockers(u.kind) or {}
    local slots = F.lockerSlots(lockers, typesOf(o))
    for k, spec in ipairs(lockers) do
        if spec.key == key then
            local c
            if slots[k] then pcall(function() c = o:getContainerByIndex(slots[k] - 1) end) end
            return c
        end
    end
    return nil
end
function SC.addWater(u, litres)
    local o = anchorObj(u)
    if not (o and hasTank(o)) then return false end
    if (tonumber(litres) or 0) > 0 then
        pcall(function() o:addFluid(FluidType.Water, litres) end)
    end
    return true
end

--------------------------------------------------------------------------
-- 9e: THE BODIES (owner's decision 4, §16.15: as in singleplayer). A zombie killed in the cabin LIES on the
-- floor while the caboose stands; the client that sees her move off asks the server (`carcorpse`, 5d's
-- command -- every client that sees it asks, and a second ask finds no body: not a miss), and the body goes
-- into the anchor's hidden body buffer (`rrcbbodies`, no capacity, nobody's loot) as an item tagged
-- rrFloorBody = the car's id + rrFloorU / rrFloorW (where on the floor it lay; SAVE FORMAT, singleplayer's
-- keys). When she stands again and the anchor is under her, every tagged body is laid back where it lay.
--   LAID AT THE FLOOR'S HEIGHT, NOT THE GROUND'S: IsoGridSquare.tryAddCorpseToWorld stands a body on the
--   square's own height and SENDS it to the clients (GameServer.sendCorpse) before anybody can lift it, and
--   a corpse's z travels as a FLOAT in its save() -- so the steps are done here in vanilla's order with
--   setZ(floor) BEFORE sendCorpse (the Lua global, LuaManager:3650). tryAddCorpseToWorld is the fallback.
-- Knob (live): RR.ServerCaboose.BODIES (false = 5d's rule: into the hold, never laid back).
--------------------------------------------------------------------------
SC.BODIES = true
SC.stats.bodiesIn, SC.stats.bodiesOut, SC.stats.bodiesGround, SC.stats.bodiesDup = 0, 0, 0, 0
SC.MD_FLOOR = "rrFloorBody"      -- SAVE FORMAT (RR_CarBoarders.MD_FLOOR)

-- bodiesFor(u) -> the caboose's body buffer on its anchor, or nil (no anchor bound / not loaded)
function SC.bodiesFor(u)
    local st = u and SC.cars[u.id]
    if not (st and st.bound and st.ax) then return nil end
    local o = findNear(st.ax, st.ay, st.az, 1, u.id)
    return o and bodiesOf(o) or nil
end
function SC.takesBodies(u)
    return SC.BODIES and u ~= nil and F.lockers(u.kind) ~= nil and RR.CarInterior.isEnd(RR.CarInterior.geom(u.kind) or {}) == true
end
function SC.noteDup() SC.stats.bodiesDup = SC.stats.bodiesDup + 1 end

-- every client that sees her move off asks for the same body, and the server cannot tell a floor body from
-- one on the ground by its z (its copy of a boarder's corpse lies at 0) -- so an ask at a point a body was
-- just taken from is a REPEAT, or the second ask would take the corpse lying on the ground beside it
SC.REPEAT_MS, SC.REPEAT_R = 10000, 0.75
SC.recent = {}           -- car id -> { { x, y, t } ... }
function SC.isRepeat(u, x, y)
    local list = SC.recent[u.id]
    if not list then return false end
    local now = nowMs()
    for k = #list, 1, -1 do
        local r = list[k]
        if now - r.t > SC.REPEAT_MS then table.remove(list, k)
        elseif (r.x - x) ^ 2 + (r.y - y) ^ 2 <= SC.REPEAT_R * SC.REPEAT_R then return true end
    end
    return false
end
function SC.noteTaken(u, x, y)
    local list = SC.recent[u.id] or {}
    SC.recent[u.id] = list
    list[#list + 1] = { x = x, y = y, t = nowMs() }
end

-- stowBody(u, pose, body) -> true when the body went into the buffer
function SC.stowBody(u, pose, body)
    local c = SC.bodiesFor(u)
    if not c then return false end
    local lu, lw = RR.CarInterior.toLocal(pose, body:getX(), body:getY())
    -- a body that lay past the wall is laid back INSIDE the car (RR_EndBoard.bodyPoint, run 4 #10)
    local g = RR.CarInterior.geom(u.kind)
    if g and RR.EndBoard and RR.EndBoard.bodyPoint then lu, lw = RR.EndBoard.bodyPoint(g, lu, lw) end
    local item
    pcall(function() item = body:becomeCorpseItem(false) end)      -- false: RemoveCorpseFromMap to the clients
    if not item then return false end
    pcall(function()
        local md = item:getModData()
        md[SC.MD_FLOOR], md.rrFloorU, md.rrFloorW = u.id, lu, lw
    end)
    pcall(function() c:AddItem(item) end)
    pcall(function() sendAddItemToContainer(c, item) end)
    SC.stats.bodiesIn = SC.stats.bodiesIn + 1
    return true
end

local function layAtFloor(item, sq, x, y, z)
    local dead = item:loadCorpseFromByteData(nil)
    dead:setX(x); dead:setY(y); dead:setZ(z)
    dead:setSquare(sq); dead:setCurrent(sq)
    dead:setDoRender(true)
    sq:addCorpse(dead, false)
    sendCorpse(dead)
    pcall(function() getCell():addToProcessItemsRemove(item) end)
    return dead
end

-- unstow(u, pose): every tagged body in the buffer laid back where it lay (the car stands, the anchor under her)
local backList = {}
local function unstow(u, pose, c)
    local g = RR.CarInterior.geom(u.kind)
    if not (g and c) then return 0 end
    for k = #backList, 1, -1 do backList[k] = nil end
    pcall(function()
        local its = c:getItems()
        for k = 0, its:size() - 1 do
            local it = its:get(k)
            local md = it:getModData()
            if md and md[SC.MD_FLOOR] == u.id then backList[#backList + 1] = { it = it, md = md } end
        end
    end)
    local n = 0
    for _, e in ipairs(backList) do
        local lu, lw = tonumber(e.md.rrFloorU) or 0, tonumber(e.md.rrFloorW) or 0
        local x, y = RR.CarInterior.toWorld(pose, lu, lw)
        local lz = math.floor((tonumber(pose.z) or 0) + 0.001)
        local sq = sqAt(math.floor(x), math.floor(y), lz)
        if sq then
            e.md[SC.MD_FLOOR], e.md.rrFloorU, e.md.rrFloorW = nil, nil, nil
            local cont = c                                   -- captured before Remove (Remove clears it)
            pcall(function() cont:Remove(e.it) end)
            pcall(function() sendRemoveItemFromContainer(cont, e.it) end)
            local ok = pcall(layAtFloor, e.it, sq, x, y, RR.CarInterior.standZ(g, pose, lu, lw))
            if ok then
                n = n + 1
            else
                local okG, body = pcall(function() return sq:tryAddCorpseToWorld(e.it, x - math.floor(x), y - math.floor(y)) end)
                if okG and body then
                    SC.stats.bodiesGround = SC.stats.bodiesGround + 1
                else
                    e.md[SC.MD_FLOOR], e.md.rrFloorU, e.md.rrFloorW = u.id, lu, lw   -- back into the buffer
                    pcall(function() cont:AddItem(e.it) end)
                    pcall(function() sendAddItemToContainer(cont, e.it) end)
                end
            end
        end
    end
    for k = #backList, 1, -1 do backList[k] = nil end
    if n > 0 then
        SC.stats.bodiesOut = SC.stats.bodiesOut + n
        say("car %s stands -- %d body(ies) laid back on its cabin floor", tostring(u.id), n)
    end
    return n
end
SC.unstow = unstow

--------------------------------------------------------------------------
-- update(rec, dt): one pass over a train or a standing cut (RR_ServerHold.update calls it, on the
-- hold's cadence: every RR_ServerHold.EVERY sim ticks, dt in seconds).
--------------------------------------------------------------------------
function SC.update(rec, dt)
    if not (SC.ANCHOR and rec and rec.units and F) then return end
    SC.updateBody(rec, dt)
    -- the generator's bill: once every GEN_APPLY_MS for ALL the records passed since (never per record --
    -- a record with no caboose would read as "nothing powered" and take the share off)
    if SC.POWER and nowMs() - (SC.genAt or 0) >= SC.GEN_APPLY_MS then
        SC.genAt = nowMs()
        pcall(SC.genApply)
    end
end
function SC.updateBody(rec, dt)
    local hi = RR.Train and RR.Train.headIndex and RR.Train.headIndex(rec)
    local v = rec.isCut and 0 or math.abs((rec.drive and rec.drive.v) or 0)
    local standing = F.standing(v)
    for i, u in ipairs(rec.units) do
        if i ~= hi and u.id ~= nil and u.animal and F.lockers(u.kind) then
            local st = SC.cars[u.id]
            if not st then st = { stood = 0 }; SC.cars[u.id] = st end
            st.stood = standing and ((st.stood or 0) + (dt or 0)) or 0
            local pose = poseOf(rec, i, u)
            if pose and SC.PIECES and F.fixtures(u.kind) then piecesFor(u, pose, standing, st) end
            if pose and SC.POWER and hasPower(u) then powerFor(rec, u, pose) end
            if pose and SC.STOVE and hasPower(u) and F.stove(u.kind) then stoveFor(rec, u, pose, standing, st) end
            if pose then
                local tile = { x = math.floor(pose.x), y = math.floor(pose.y), z = math.floor((pose.z or 0) + 0.001) }
                if st.bound or bind(st, u, tile) then
                    local o, osq = findNear(st.ax, st.ay, st.az, 1, u.id)
                    if not o then
                        st.bound = false                 -- unloaded or gone: bind decides next pass
                    else
                        if osq:getX() ~= st.ax or osq:getY() ~= st.ay then setTile(st, u, osq:getX(), osq:getY(), osq:getZ()) end
                        local slack = (standing and st.stood >= SC.SETTLE) and 0 or SC.LEASH
                        if F.anchorPlan({ x = st.ax, y = st.ay, z = st.az }, tile, slack) == "move" then
                            local to = sqAt(tile.x, tile.y, tile.z)
                            if to then move(st, u, o, osq, to) end
                        end
                        -- 9e: standing, the anchor under her -- the bodies taken off her floor go back on it
                        if SC.BODIES and slack == 0 and st.ax == tile.x and st.ay == tile.y then
                            local c = bodiesOf(o)
                            local has = false
                            if c then pcall(function() has = c:getItems():size() > 0 end) end
                            if has then unstow(u, pose, c) end
                        end
                    end
                end
            end
        end
    end
end

--------------------------------------------------------------------------
-- dump(id, kind, pose, md) -> items put down: a DELETED caboose's anchor (owner, 2026-09-27's rule for
-- a boxcar's hold, carried over). Called from RR_ServerHold.dump with the same arguments.
--------------------------------------------------------------------------
function SC.dump(id, kind, pose, md)
    if not (id and pose and F.lockers(kind)) then return 0 end
    local g = RR.CarInterior.geom(kind)
    local cx, cy, cz = math.floor(pose.x), math.floor(pose.y), math.floor(pose.z or 0)
    local objs = {}
    local function take(sq)
        local o = find(sq, id)
        if o then objs[#objs + 1] = { o = o, sq = sq } end
        local so = findStoveOn(sq, id)                   -- 9d: the stove's contents go down with the rest
        if so then objs[#objs + 1] = { o = so, sq = sq } end
    end
    local r = math.ceil((g and g.halfLen) or 6) + 2
    for dx = -r, r do for dy = -r, r do take(sqAt(cx + dx, cy + dy, cz)) end end
    local ax, ay, az = md and tonumber(md[SC.MD_X]), md and tonumber(md[SC.MD_Y]), md and tonumber(md[SC.MD_Z])
    if ax and (math.abs(ax - cx) > r or math.abs(ay - cy) > r or az ~= cz) then
        for dx = -1, 1 do for dy = -1, 1 do take(sqAt(ax + dx, ay + dy, az)) end end
    end
    local sx, sy, sz = md and tonumber(md[SC.STOVE_MD_X]), md and tonumber(md[SC.STOVE_MD_Y]), md and tonumber(md[SC.STOVE_MD_Z])
    if sx and (math.abs(sx - cx) > r or math.abs(sy - cy) > r or sz ~= cz) then
        for dx = -1, 1 do for dy = -1, 1 do take(sqAt(sx + dx, sy + dy, sz)) end end
    end
    local s9 = SC.stoves[id]
    if s9 then heatMirror(s9, nil, nil, false, 0); SC.stoves[id] = nil end
    local items = {}
    for _, e in ipairs(objs) do
        pcall(function()
            for k = 0, e.o:getContainerCount() - 1 do
                local c = e.o:getContainerByIndex(k)
                local its = c:getItems()
                for j = its:size() - 1, 0, -1 do items[#items + 1] = { c = c, it = its:get(j) } end
            end
        end)
        tellRemove(e.sq, e.o)
        pcall(function() e.o:removeAllContainers() end)
        RR.WorldObj.remove(e.sq, e.o)
    end
    local sp = RR.Hold.spec(kind)
    local laid = 0
    for k, e in ipairs(items) do
        local lu, lw = RR.Hold.dumpLocal(g, (sp and sp.sections) or 2, k)
        local wx, wy = RR.CarInterior.toWorld(pose, lu, lw)
        local tx, ty = math.floor(wx), math.floor(wy)
        local sq = sqAt(tx, ty, cz) or sqAt(cx, cy, cz)
        if sq and pcall(function()
            e.c:Remove(e.it)
            sq:AddWorldInventoryItem(e.it, wx - tx, wy - ty, 0.0)
        end) then laid = laid + 1 end
    end
    SC.cars[id] = nil
    if #objs > 0 then
        SC.stats.dumped = SC.stats.dumped + 1
        SC.stats.dumpedItems = SC.stats.dumpedItems + laid
        say("car %s deleted: its cabinets / fridge / tank taken out, %d of %d item(s) put down beside it",
            tostring(id), laid, #items)
    end
    return laid
end

-- dumpLines(out): /rrdump
function SC.dumpLines(out)
    out[#out + 1] = "caboose (phase 9): " .. RR.SeatingProbe.line() .. (SC.seatingFixed and " (loaded by hand at start)" or "")
    local np, nlo = 0, 0
    for _ in pairs(SC.pieces) do np = np + 1 end
    for _ in pairs(SC.loose) do nlo = nlo + 1 end
    out[#out + 1] = string.format("caboose pieces (9b): enabled=%s held %d loose %d; laid %d lifted %d adopted %d swept %d",
        tostring(SC.PIECES), np, nlo, SC.stats.piecesLaid, SC.stats.piecesLifted, SC.stats.piecesAdopted, SC.stats.piecesSwept)
    local pw = {}
    for id, e in pairs(SC.power) do
        pw[#pw + 1] = string.format("%s: %s %d%% lamps=%s fridge=%s wire=[%s]", tostring(id), tostring(e.src),
            P.percent(e.st), tostring(e.st.lamps), tostring(e.st.fridge), tostring(e.wired))
    end
    out[#out + 1] = string.format("caboose power (9c): enabled=%s [%s]; booked %d, food credited %d, wire sent %d, switches %d (refused %d), generator bills set %d",
        tostring(SC.POWER), table.concat(pw, "; "), SC.stats.booked, SC.stats.credited, SC.stats.wireSent,
        SC.stats.toggles, SC.stats.toggleRefused, SC.stats.genSets)
    local sl = {}
    for id, s9 in pairs(SC.stoves) do
        local objLine = "NOT BOUND"
        if s9.bound then
            local o = findStoveNear(s9.x, s9.y, s9.z, 1, id)
            if o then
                local lit, fuel = objFire(o)
                objLine = string.format("object %s,%s %s fuel %d", tostring(s9.x), tostring(s9.y), lit and "LIT" or "cold", fuel)
            else objLine = "object NOT FOUND" end
        end
        local e = SC.power[id]
        local fs = e and e.fire
        sl[#sl + 1] = string.format("%s: %s; record %s; heat mirror %s; wire t=%s", tostring(id), objLine,
            fs and string.format("owns the fire (%s, fuel %d)", fs.lit and "lit" or "out", fs.fuel or 0) or "-",
            s9.heat and ("r" .. tostring(s9.hr)) or "off", tostring(e and e.fireR))
    end
    out[#out + 1] = string.format("caboose stove (9d): enabled=%s [%s]; built %d adopted %d moved %d LOST %d;"
        .. " fire taken on departure %d, handed back at a stop %d, minutes burnt on the move %d",
        tostring(SC.STOVE), table.concat(sl, "; "), SC.stats.stoveBuilt, SC.stats.stoveAdopted, SC.stats.stoveMoved,
        SC.stats.stoveLost, SC.stats.stoveTaken, SC.stats.stoveGiven, SC.stats.stoveBurnt)
    local bl = {}
    for id, st9 in pairs(SC.cars) do
        if st9.bound then
            local c = SC.bodiesFor({ id = id })
            local n = 0
            if c then pcall(function() n = c:getItems():size() end) end
            bl[#bl + 1] = string.format("%s: %s", tostring(id), c and (n .. " in the buffer") or "no buffer")
        end
    end
    out[#out + 1] = string.format("caboose bodies (9e): enabled=%s [%s]; into the buffer %d, laid back on the floor %d"
        .. " (on the ground %d), repeated asks %d", tostring(SC.BODIES), table.concat(bl, "; "), SC.stats.bodiesIn,
        SC.stats.bodiesOut, SC.stats.bodiesGround, SC.stats.bodiesDup)
    local s = SC.stats
    local list = {}
    for id, st in pairs(SC.cars) do
        list[#list + 1] = string.format("%s:%s", tostring(id),
            st.bound and string.format("anchor %s,%s,%s", tostring(st.ax), tostring(st.ay), tostring(st.az)) or "NOT BOUND")
    end
    out[#out + 1] = string.format("caboose anchors (9a): enabled=%s leash=%d [%s]; built %d adopted %d refitted %d moved %d"
        .. " deferred %d LOST %d deleted %d (%d items put down)",
        tostring(SC.ANCHOR), SC.LEASH, table.concat(list, ", "), s.built, s.adopted, s.refitted, s.moved,
        s.deferred, s.lost, s.dumped, s.dumpedItems)
    -- every anchor of each caboose this server has, round its saved tile: more than one IS a defect
    for id, st in pairs(SC.cars) do
        if st.ax then
            local seen = {}
            for dx = -35, 35 do
                for dy = -35, 35 do
                    local sq = sqAt(st.ax + dx, st.ay + dy, st.az)
                    local objs = sq and sq:getObjects()
                    if objs then
                        for k = 0, objs:size() - 1 do
                            if boxTag(objs:get(k)) == id then
                                seen[#seen + 1] = string.format("%d,%d idx %d", sq:getX(), sq:getY(), k)
                            end
                        end
                    end
                end
            end
            out[#out + 1] = string.format("  caboose %s: %d anchor(s) on the server [%s]", tostring(id), #seen,
                table.concat(seen, "; "))
        end
    end
end

-- 9b: OUR SEATS ON A DEDICATED SERVER. SeatingManager.init() reads every mod's common/media/seating.txt
-- once, at GameServer:601 -- BEFORE the server's mods are loaded (:646, :1396) -- so a dedicated server
-- knew vanilla's seats and not ours (the 9-0 probe, testbed 2026-10-15: positions {0 0 0 0 0 0 0 0}),
-- while ISRestAction:waitToStart asks SeatingManager where to sit on the server too. Both calls used here
-- are public: initModData(mod) reads our file, mergeAfterEditing() re-merges every mod's tilesets.
-- Only when the probe says ours is missing, so a process that has it is never given a second copy.
SC.SEATING_FIX = true
SC.seatingFixed = false
function SC.fixSeating()
    local ids, counts = RR.SeatingProbe.read()
    if not ids or not SC.SEATING_FIX then return false end          -- no SeatingManager here: nothing to fix
    if RR.SeatingProbe.verdict(ids, counts) then return false end
    local ok, err = pcall(function()
        local SM = SeatingManager.getInstance()
        local mod = getModInfoByID(RR.SeatingProbe.MOD_ID)
        if not mod then error("getModInfoByID(" .. RR.SeatingProbe.MOD_ID .. ") answered nil") end
        SM:initModData(mod)
        SM:mergeAfterEditing()
    end)
    SC.seatingFixed = ok == true
    print("[Railroader] caboose (phase 9): seating -- our seating.txt loaded by hand on this server: "
          .. (ok and "done" or ("FAILED -- " .. tostring(err))) .. "; now " .. RR.SeatingProbe.line())
    return ok == true
end

function SC.onServerStarted()
    print("[Railroader] caboose (phase 9): " .. RR.SeatingProbe.line())
    pcall(SC.fixSeating)
end

Events.OnServerStarted.Add(SC.onServerStarted)
-- through the one dispatcher (RR_EventGate, 2026-11-04): only squares in the railway corridor, and
-- only those with an object carrying modData -- the only ones this handler reads
if RR.EventGate and RR.EventGate.onSquare then RR.EventGate.onSquare("ServerCaboose", SC.onLoadSquare, { modOnly = true })
else Events.LoadGridsquare.Add(SC.onLoadSquare) end

print("[Railroader] RR_ServerCaboose.lua: loaded OK (the caboose's server half: 9-0 seating probe, 9a anchor, 9b furniture, 9c power, 9d stove)")

return SC
