--***********************************************************************
-- Railroader / RR_CabooseFixClient  --  the caboose's working furniture, the engine half (SP)
--
-- The rules are shared/Railroader/RR_CabooseFix.lua; the design and the spike that settled it are
-- docs/ROLLING_STOCK_DESIGN.md §16.9. SINGLEPLAYER (and a co-op host) only for now: a connected
-- client stands down -- a square's objects are addressed BY INDEX on the wire, so laying our own would
-- shift the server's (the car floor's lesson), and the server half is phase 9.
--
-- What this file does, every OnTick (cheap) and in full every RECONCILE seconds:
--   * THE PIECES: under every standing caboose, after SETTLE, a hidden vanilla object per fixture (the
--     bunk -- a goodBed bed, the two chairs) on its level-0 square: IsoObject.new(sq, s, s) with THREE
--     arguments (the two-argument form leaves the object nameless -- CLAUDE.md hard rule 1), tagged
--     `rrFix` = "<car id>:<key>", setDoRender(false). Lifted the moment the car rolls. Re-hidden on
--     LoadGridsquare (doRender is not saved); a saved one is ADOPTED by its tag, never laid twice.
--   * THE CONTAINERS (cabinets, fridge): ONE hidden anchor object per caboose on the car's own
--     level-0 square, carrying them all, following the car standing or rolling (the cab locker's
--     mechanism, RR_CabLocker) -- so they are reachable on the move. Shown in the loot panel only to a
--     man aboard THAT caboose (RR_CarHold's onRefresh asks lootFor).
--   * THE CLICK: ISWorldObjectContextMenu.createMenu is wrapped -- the cursor's ray (IsoUtils.XToIso
--     adds 3*z) against the kind's fixtureBoxes; the piece hit highest gets its object put first into
--     worldobjects and vanilla builds the menu itself. If vanilla never called createMenu (nothing
--     picked over the car), the next tick opens it from OnRightMouseUp (the fallback).
--   * REST / SLEEP: vanilla walks him to the piece over level-0 squares, i.e. into the wall (spike);
--     for our objects the walk is skipped and the action starts in place.
--   * NOT MOVEABLE: ISMoveableSpriteProps.fromObject answers an empty props for our objects -- no
--     Pick up, no Disassemble, no Rotate, whatever the vanilla sprite carries.
--   * THE STOVE (second pass, 2026-10-11): a hidden vanilla IsoFireplace (our tile rr_caboose_01_8,
--     container rrcbstove) on its own square under the drawn stove, FOLLOWING the car while she stands,
--     while somebody is aboard or while it burns -- vanilla's fuel, fire, light, heat and cooking. Tag
--     `rrFixStove` = car id (a save format).
--   * THE SINK: a FluidContainer (40 L, empty at birth) on the containers' anchor -- vanilla's Drink /
--     Fill / Wash / Empty / Add fluid. A click on the stove / sink box puts that object into worldobjects.
--   * vanilla's walks to a fire / water object (walkAdj, walkAdjObject, walkToCampfire, onDisplayInfo) are
--     skipped for OUR stove and tank while he is aboard that caboose; and nobody else is offered them
--     (onPreFill strikes the tank out of vanilla's fetch, onFill removes the stove's option).
--***********************************************************************

require("Railroader/RR_CabooseFix")

RR = RR or {}
if not (RR and RR.WorldObj) then require("Railroader/RR_WorldObj") end   -- stale-handle-safe removal
if not (RR and RR.Hold) then require("Railroader/RR_Hold") end           -- followTile: where a follower goes
local C = {}
RR.CabooseFixClient = C

local F = RR.CabooseFix

C.enabled = true
C.RECONCILE = 0.25        -- s between full passes
C.ORPHAN_GRACE = 10       -- s after load before an object whose car has no record is swept
C.counts = { laid = 0, lifted = 0, adopted = 0, orphans = 0, spike = 0, menuHits = 0, fallback = 0,
             rests = 0, sleeps = 0, boxBuilt = 0, boxMoved = 0, notMoveable = 0, tanks = 0,
             stoveBuilt = 0, stoveMoved = 0, walksSkipped = 0, outsideHidden = 0, eSitSkipped = 0 }

local function say(fmt, ...) print("[Railroader] caboose fixtures: " .. string.format(fmt, ...)) end

local function connected() return isClient() == true end
local function blocked()
    if connected() then return true end
    if RR.MP and RR.MP.blocked and RR.MP.blocked() then return true end
    return false
end
-- TASK 3.F PHASE 9 (2026-10-15): ON A CONNECTED CLIENT, PIECE BY PIECE. The server lays what carries
-- an address (RR_ServerCaboose) and this client FINDS it by tag and HIDES it -- never builds, moves or
-- removes one (an object of ours on that square would shift the server's indices). What works here is
-- what a sub-step has delivered: MP_LIVE.box (9a: the cabinets, the fridge, the sink's tank),
-- .pieces (9b: the bunk and chairs), .panel (9c: the electrical panel), .stove (9d).
local function mpClient() return connected() and RR.MPClient ~= nil end
C.MP_LIVE = { box = true, pieces = true, panel = true, stove = true }
local function live(feature)
    if mpClient() then return C.MP_LIVE[feature] == true end
    return not blocked()
end
C.live, C.mpClient = live, mpClient

local function Int() return RR.CarInterior end

local function squareAt(x, y, z)
    local sq
    pcall(function() sq = getCell():getGridSquare(x, y, z) end)
    return sq
end

local function tagOf(o)
    local ok, v = pcall(function() return o:getModData()[F.TAG] end)
    return ok and v or nil
end
local function boxTagOf(o)
    local ok, v = pcall(function() return o:getModData()[F.BOX_TAG] end)
    return ok and v or nil
end
local function stoveTagOf(o)
    local ok, v = pcall(function() return o:getModData()[F.STOVE_TAG] end)
    return ok and v or nil
end
C.tagOf, C.boxTagOf, C.stoveTagOf = tagOf, boxTagOf, stoveTagOf

-- THE INSIDE IS REACHED FROM INSIDE (owner, 2026-10-15: standing on the platform with the door SHUT, a
-- click where a chair stands behind the wall offered "sit", and taking it put him through the shut door
-- onto the chair). Aboard (Cl.cur) covers the platforms and the stairs too; the furniture, the cabinets,
-- the fridge, the stove, the sink and the panel are the CABIN's -- reached from the cabin or the end
-- doorway (RR_CarInterior.viewOpen, decision 8's own line; the doorway exists only while its door is
-- passable). insideId(p) -> the car id while p stands there, else nil. Without Cl.where (an older
-- RR_CarInteriorClient) it falls back to aboard. Knob C.INSIDE_ONLY (false = aboard, the old rule).
C.INSIDE_ONLY = true
function C.insideId(p)
    local Cl = RR.CarInteriorClient
    local id = Cl and Cl.cur and Cl.cur.id
    if id == nil then return nil end
    if not C.INSIDE_ONLY or not Cl.where then return id end
    p = p or getPlayer()
    local ok, g, u, w, wid = pcall(Cl.where, p)
    if not (ok and g and u and w) then return nil end
    local I = RR.CarInterior
    if not (I and I.viewOpen and I.viewOpen(g, false, u, w)) then return nil end
    return wid or id
end
-- the car a piece / stove / anchor of ours belongs to, or nil
function C.pieceCar(o)
    if o == nil then return nil end
    local t = tagOf(o)
    if t ~= nil then
        local id = F.parseTag(t)
        return id
    end
    local s = stoveTagOf(o)
    if s ~= nil then return s end
    return boxTagOf(o)
end
-- refusedFrom(o, p): o is one of our cabin objects and p is not inside ITS cabin
function C.refusedFrom(o, p)
    if not (C.enabled and C.INSIDE_ONLY) then return false end
    local car = C.pieceCar(o)
    if car == nil then return false end
    return C.insideId(p) ~= car
end

-- alive(o): the object is IN THE WORLD now -- on a square and in that square's list. A handle we cached
-- before its chunk unloaded is a CORPSE (the cab locker's lesson, RR_CabLocker's header): the chunk comes
-- back as NEW Java objects carrying the saved contents, and the corpse is nobody's.
local function alive(o)
    if not o then return false end
    local ok, v = pcall(function() return o:getSquare() ~= nil and o:getObjectIndex() ~= -1 end)
    -- ...and still OURS: a plain IsoObject whose chunk unloaded is reset and pooled, and the
    -- next chunk to stream in builds a FLOOR out of it -- on a square, at an index (RR_WorldObj)
    return ok and v == true and RR.WorldObj.owned(o)
end
C.alive = alive

-- refind(h, tagFn, id) -> "found", obj | "wait" | "gone": where a follower whose handle is dead really
-- is. Its remembered square not loaded = WAIT -- an unloaded chunk is not evidence of loss, and building
-- a second one there is how the cabinets came back empty (owner, 2026-10-12). Loaded and carrying our
-- tag = the saved object, adopt it. Loaded and without it = really gone.
function C.refind(h, tagFn, id)
    local sq = squareAt(h.x, h.y, h.z)
    if not sq then return "wait" end
    local objs = sq:getObjects()
    for k = 0, objs:size() - 1 do
        local o = objs:get(k)
        if o and tagFn(o) == id then return "found", o end
    end
    return "gone"
end
C.counts.waits, C.counts.refound = 0, 0

-- the hidden objects' highlight: vanilla's own escape hatch (RR_CabLocker.markNoHighlight -- THE TRAP:
-- put it out first, then claim it)
local function claimHighlight(o, on)
    if not o then return end
    for pn = 0, 3 do
        pcall(function()
            if on then
                o:setHighlighted(pn, false, false)
                o:setOutlineHighlight(pn, false)
                o:setOutlineHlAttached(pn, false)
            end
            ISInventoryPage.OnObjectHighlighted(pn, o, on)
        end)
    end
end

local function hide(o) pcall(function() o:setDoRender(false) end) end

--------------------------------------------------------------------------
-- the cabooses: every unit of every record whose kind has fixtures. carPose = the DRAWN frame
--------------------------------------------------------------------------
local recs, cars = {}, {}
local function carPose(rec, i, u)
    local Body, Door = RR.Body, RR.CarDoor
    local bp = Body and Body.trainPose(rec, i)
    if not bp then return nil end
    return Door and Door.drawnPose(bp, u.f == true) or bp
end
local function speedOf(rec)
    if rec.isCut then return 0 end
    return (rec.drive and rec.drive.v) or 0
end
function C.cabooses(out)
    out = out or {}
    for k = #out, 1, -1 do out[k] = nil end
    if not (RR.Body and RR.Body.records) then return out end
    RR.Body.records(recs)
    for _, rec in ipairs(recs) do
        for i, u in ipairs(rec.units or {}) do
            if u.id ~= nil and u.kind and F.has(u.kind) then
                out[#out + 1] = { rec = rec, i = i, u = u }
            end
        end
    end
    return out
end
local function carById(id)
    for _, c in ipairs(C.cabooses(cars)) do
        if c.u.id == id then return c end
    end
    return nil
end

--------------------------------------------------------------------------
-- THE PIECES
--------------------------------------------------------------------------
C.have = {}           -- tag -> { obj, x, y, z, sprite, car }
C.restAt = {}         -- car id -> the time it came to rest
local wantScratch = {}

local function addPiece(w, carId)
    local sq = squareAt(w.x, w.y, w.z)
    if not sq then return false end
    local o
    local ok, err = pcall(function()
        o = IsoObject.new(sq, w.sprite, w.sprite)
        o:getModData()[F.TAG] = w.tag
        o:setDoRender(false)
        sq:AddTileObject(o)
    end)
    if not (ok and o) then say("could not lay %s on %d,%d,%d -- %s", w.tag, w.x, w.y, w.z, tostring(err)); return false end
    claimHighlight(o, true)
    C.have[w.tag] = { obj = o, x = w.x, y = w.y, z = w.z, sprite = w.sprite, car = carId }
    C.counts.laid = C.counts.laid + 1
    return true
end

local function liftPiece(tag)
    local h = C.have[tag]
    C.have[tag] = nil
    if not (h and h.obj) then return end
    claimHighlight(h.obj, false)
    local sq = h.obj:getSquare()
    if sq then RR.WorldObj.remove(sq, h.obj) end
    C.counts.lifted = C.counts.lifted + 1
end
C.liftPiece = liftPiece

local adds, drops, haveCar = {}, {}, {}
local function reconcileCar(c, now)
    local id = c.u.id
    local pose = carPose(c.rec, c.i, c.u)
    local want = wantScratch
    for k in pairs(want) do want[k] = nil end
    if pose and F.standing(speedOf(c.rec)) and not c.u.wreck then
        C.restAt[id] = C.restAt[id] or now
        if F.settled(C.restAt[id], now) and F.fixtures(c.u.kind) then
            F.plan(id, c.u.kind, pose, Int().toWorld, want)
        end
    else
        C.restAt[id] = nil
    end
    for k in pairs(haveCar) do haveCar[k] = nil end
    for tag, h in pairs(C.have) do
        if h.car == id then haveCar[tag] = h end
    end
    for k = #adds, 1, -1 do adds[k] = nil end
    for k = #drops, 1, -1 do drops[k] = nil end
    F.reconcile(haveCar, want, adds, drops)
    for _, tag in ipairs(drops) do liftPiece(tag) end
    for _, tag in ipairs(adds) do addPiece(want[tag], id) end
end

--------------------------------------------------------------------------
-- THE CONTAINERS' ANCHOR
--------------------------------------------------------------------------
C.box = {}            -- car id -> { obj, x, y, z }
C.BOX_SPRITE = "industry_railroad_05_54"   -- the cab locker's: bare attachedFloor, nothing else

-- the anchor's container types in order (1-based), and which container is which locker (by TYPE and the
-- order within it -- RR_CabooseFix.lockerSlots: an anchor built before a locker was added carries the body
-- buffer where an index map would look for it)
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
-- soundUp(cont, sound): vanilla's open / close sound on our container (RR_KindCB's `sound` = { open, close }).
-- Not saved with the container and our anchor's sprite carries none, so it is set on every match -- two
-- string compares -- and ISInventoryPage then plays it itself (selectContainer, the window opening / closing).
C.CONTAINER_SOUNDS = true
C.counts.soundsSet = 0
local function soundUp(cont, sound)
    if not (C.CONTAINER_SOUNDS and cont and sound) then return end
    pcall(function()
        if sound.open and cont:getOpenSound() ~= sound.open then
            cont:setOpenSound(sound.open); C.counts.soundsSet = C.counts.soundsSet + 1
        end
        if sound.close and cont:getCloseSound() ~= sound.close then cont:setCloseSound(sound.close) end
    end)
end
C.soundUp = soundUp
local function lockerConts(o, lockers)
    local out = {}
    if not (o and lockers) then return out end
    local slots = F.lockerSlots(lockers, typesOf(o))
    for i, spec in ipairs(lockers) do
        local k = slots[i]
        if k then
            local ok, c = pcall(function() return o:getContainerByIndex(k - 1) end)
            if ok and c then out[i] = c; soundUp(c, spec.sound) end
        end
    end
    return out
end
C.lockerConts = lockerConts

local function dressBox(o, sq, lockers)
    local conts = lockerConts(o, lockers)
    for k, spec in ipairs(lockers) do
        local cont = conts[k]
        if cont and spec then
            pcall(function()
                cont:setCapacity(spec.capacity or 40)
                cont:setExplored(true)
                if sq then cont:setSourceGrid(sq) end
            end)
        end
    end
    hide(o)
end

local function buildBox(c, tile)
    local lockers = F.lockers(c.u.kind)
    local sq = squareAt(tile.x, tile.y, tile.z)
    if not (lockers and sq) then return nil end
    local o
    local ok, err = pcall(function()
        o = IsoObject.new(sq, C.BOX_SPRITE, C.BOX_SPRITE)
        for k, spec in ipairs(lockers) do
            local cont = ItemContainer.new(spec.type, sq, o)
            if k == 1 then o:setContainer(cont) else o:addSecondaryContainer(cont) end
        end
        o:getModData()[F.BOX_TAG] = c.u.id
        o:setDoRender(false)
        sq:AddTileObject(o)
    end)
    if not (ok and o) then say("could not build the containers of %s -- %s", tostring(c.u.id), tostring(err)); return nil end
    dressBox(o, sq, lockers)
    claimHighlight(o, true)
    C.counts.boxBuilt = C.counts.boxBuilt + 1
    return o
end

-- THE SINK'S TANK (phase 4 second pass): a FluidContainer component on the anchor -- vanilla's own way of
-- giving a world object water (server/ClientCommands.lua addWaterContainer: CreateComponent +
-- GameEntityFactory.AddComponent); saved with the object. Added only when MISSING, so an anchor built before
-- this pass gets one and an existing tank keeps its water. Empty at birth (owner); any fluid may be poured in,
-- as into a vanilla barrel; Drink / Fill / Wash / Empty / Add fluid are vanilla's own menu.
function C.ensureTank(o, kind)
    local t = F.tank(kind)
    if not (t and o) then return false end
    local ok, has = pcall(function() return o:hasComponent(ComponentType.FluidContainer) end)
    if ok and has then return true end
    local done = pcall(function()
        local f = ComponentType.FluidContainer:CreateComponent()
        f:setCapacity(t.capacity or 40)
        if t.name then f:setContainerName(t.name) end
        f:setInputLocked(false)
        f:setCanPlayerEmpty(true)
        GameEntityFactory.AddComponent(o, false, f)
    end)
    if done then C.counts.tanks = C.counts.tanks + 1 else say("could not give the anchor its water tank") end
    return done
end

-- THE BODY BUFFER (owner, 2026-10-15): one more container on the anchor, type `rrcbbodies` (a SAVE
-- FORMAT), that nobody is shown: lootFor lists only the containers F.lockers names, RR_CarHold drops
-- every anchor container from vanilla's own scan (isOurs). The zombies lying on the cabin floor go into it
-- when the car moves off and come back out where they lay when it stands (RR_CarBoarders.stowBody /
-- unstowBodies) -- ANY number of them: ItemContainer.AddItem asks no capacity. Added when missing, so an
-- anchor built before this gets one.
C.BODIES_TYPE = "rrcbbodies"
local function findBodies(o)
    for k = 0, o:getContainerCount() - 1 do
        local c = o:getContainerByIndex(k)
        if c and c:getType() == C.BODIES_TYPE then return c end
    end
    return nil
end
function C.ensureBodies(o)
    if not o then return nil end
    local ok, c = pcall(findBodies, o)
    if ok and c then return c end
    local made = nil
    pcall(function()
        local sq = o:getSquare()
        made = ItemContainer.new(C.BODIES_TYPE, sq, o)
        made:setExplored(true)
        if sq then made:setSourceGrid(sq) end
        o:addSecondaryContainer(made)
    end)
    if made then C.counts.bodyBuffers = (C.counts.bodyBuffers or 0) + 1 end
    return made
end
-- ensureLockers(o, kind) -> the number of lockers ADDED: an anchor built before a locker existed (the four
-- cupboards, 2026-10-20) gets the missing ones, empty, once it is met. Singleplayer's own anchor only (a
-- connected client never builds -- the server's fit does it there).
C.counts.lockersAdded = 0
function C.ensureLockers(o, kind)
    local lockers = F.lockers(kind)
    if not (o and lockers) then return 0 end
    local _, missing = F.lockerSlots(lockers, typesOf(o))
    local n = 0
    for _, i in ipairs(missing) do
        local spec = lockers[i]
        local ok = pcall(function()
            local sq = o:getSquare()
            local cont = ItemContainer.new(spec.type, sq, o)
            if o:getContainerCount() == 0 then o:setContainer(cont) else o:addSecondaryContainer(cont) end
        end)
        if ok then n = n + 1 end
    end
    if n > 0 then
        dressBox(o, o:getSquare(), lockers)
        C.counts.lockersAdded = C.counts.lockersAdded + n
        say("an older anchor got %d new locker(s)", n)
    end
    return n
end

-- bodiesFor(id) -> the body buffer of caboose `id`, or nil (no anchor yet, or its ground not loaded)
function C.bodiesFor(id)
    local b = id ~= nil and C.box[id]
    if not (b and b.obj and alive(b.obj)) then return nil end
    return C.ensureBodies(b.obj)
end

local function moveBox(b, tile, lockers)
    local to = squareAt(tile.x, tile.y, tile.z)
    if not to then return false end
    if not RR.WorldObj.alive(nil, b.obj) then return false end   -- a pooled handle: never move it
    local ok = pcall(function()
        local from = b.obj:getSquare()
        if from then from:RemoveTileObject(b.obj, false) end
        b.obj:setSquare(to)
        to:AddTileObject(b.obj)
    end)
    if not ok then return false end
    dressBox(b.obj, to, lockers)
    b.x, b.y, b.z = tile.x, tile.y, tile.z
    C.counts.boxMoved = C.counts.boxMoved + 1
    C.win.moves = C.win.moves + 1
    return true
end

-- a follower whose handle is dead: wait for its ground, adopt the saved object, or forget it -> the
-- handle to use now, or false to do nothing this tick
local function revive(tbl, id, tagFn)
    local h = tbl[id]
    if not h or alive(h.obj) then return h end
    local st, o = C.refind(h, tagFn, id)
    if st == "wait" then C.counts.waits = C.counts.waits + 1; return false end
    if st == "found" then
        hide(o); claimHighlight(o, true)
        h.obj, h.tank, h.lockers = o, nil, nil
        C.counts.refound = C.counts.refound + 1
        return h
    end
    tbl[id] = nil
    return nil
end

-- WHERE A FOLLOWER GOES (player report, Drew, 2026-10-26: after a run with the caboose at the tail of
-- a 5-unit train the cabinets, fridge and sink were gone): the caboose's own square was ~59 tiles
-- behind the driver -- out of the +-52 window -- from the moment he climbed into the cab, so the anchor
-- on it was pooled with its chunk and nothing could move it after (a move needs both squares loaded);
-- the 2026-10-12 leash had the car's tile as its target. RR_Hold.followTile is the one rule (the
-- hold's anchor and the body buffer ask it too): the car's tile when somebody is aboard or the car is
-- within EDGE_R of the player; otherwise a point EDGE_R from the PLAYER toward the car, moved after him
-- on a leash of EDGE_GAIN -- a follower is never further than a chunk from loaded ground, behind a
-- rolling train or trailing a man who walked away from a standing car.
C.counts.edges = 0
local function loadedAt(x, y, z) return squareAt(x, y, z) ~= nil end
local function playerTile()
    local p = nil
    pcall(function() p = getSpecificPlayer(0) end)
    if not p then pcall(function() p = getPlayer() end) end
    if not (p and p.getX) then return nil end
    local x, y, z
    local ok = pcall(function() x, y, z = p:getX(), p:getY(), p:getZ() end)
    if not (ok and x and y) then return nil end
    return x, y, z or 0
end
-- followTarget(pose, standing, close) -> the tile table (scratch) and the mode, or nil
local targetScratch = {}
local function followTarget(pose, standing, close, h)
    local cx, cy, cz = math.floor(pose.x), math.floor(pose.y), math.floor((pose.z or 0) + 0.001)
    local px, py, pz = playerTile()
    local tx, ty, tz, mode = RR.Hold.followTile(cx, cy, cz, px, py, pz, not standing, close, loadedAt,
        h and h.x, h and h.y)
    if not tx then return nil end
    targetScratch.x, targetScratch.y, targetScratch.z = tx, ty, tz
    return targetScratch, mode, cx, cy, cz
end
-- followAct(h, tile, mode, slack, cx, cy, cz) -> "create" | "move" | "keep" for a follower h
local function followAct(h, tile, mode, slack, cx, cy, cz)
    if mode == "edge" then
        if not h then return "create" end
        if RR.Hold.edgeLagging(h.x, h.y, h.z, tile.x, tile.y, tile.z) then return "move" end
        return "keep"
    end
    return F.anchorPlan(h, tile, slack)
end

local function followBox(c, standing, close)
    local lockers = F.lockers(c.u.kind)
    if not lockers then return end
    local pose = carPose(c.rec, c.i, c.u)
    if not pose then return end
    local b = revive(C.box, c.u.id, boxTagOf)
    if b == false then return end
    local tile, mode, cx, cy, cz = followTarget(pose, standing, close, b)
    if not tile then return end
    local act = followAct(b, tile, mode, F.followSlack(standing, close), cx, cy, cz)
    if (act == "move" or act == "create") and mode == "edge" then C.counts.edges = C.counts.edges + 1 end
    if act == "create" then
        local o = buildBox(c, tile)
        if o then C.box[c.u.id] = { obj = o, x = tile.x, y = tile.y, z = tile.z } end
    elseif act == "move" then
        moveBox(b, tile, lockers)
    end
    b = C.box[c.u.id]
    -- once per anchor (a built one, an adopted one): a failure is said once and not retried every tick
    if b and b.obj and not b.tank then b.tank = C.ensureTank(b.obj, c.u.kind) or "failed" end
    if b and b.obj and not b.lockers then C.ensureLockers(b.obj, c.u.kind); b.lockers = true end
end

--------------------------------------------------------------------------
-- THE STOVE: a hidden vanilla IsoFireplace (our tile, container rrcbstove) that FOLLOWS the car on its own
-- square under the drawn stove (owner, 2026-10-11), on F.followSlack's leash like the anchor. Built
-- cold and empty. A move is RemoveTileObject + AddTileObject, and IsoObject.removeFromWorld stops the
-- object's emitter while IsoFireplace.removeFromWorld drops its light and heat source -- so a burning
-- stove's light, heat and sound are re-made by its own update() on the new square (the sound restarts
-- there: the cost of riding, and why a rolling stove keeps the rolling slack).
--------------------------------------------------------------------------
C.stove = {}          -- car id -> { obj, x, y, z }
local function buildStove(c, tile)
    local st = F.stove(c.u.kind)
    local sq = squareAt(tile.x, tile.y, tile.z)
    if not (st and sq) then return nil end
    local o
    local ok, err = pcall(function()
        o = IsoFireplace.new(getCell(), sq, getSprite(st.sprite))
        o:getModData()[F.STOVE_TAG] = c.u.id
        o:setDoRender(false)
        sq:AddTileObject(o)
        local cont = o:getContainer()
        if cont then cont:setExplored(true) end
    end)
    if not (ok and o) then say("could not build the stove of %s -- %s", tostring(c.u.id), tostring(err)); return nil end
    claimHighlight(o, true)
    C.counts.stoveBuilt = C.counts.stoveBuilt + 1
    return o
end
local function moveStove(s, tile)
    local to = squareAt(tile.x, tile.y, tile.z)
    if not to then return false end
    local t0 = getTimestampMs()
    if not RR.WorldObj.alive(nil, s.obj) then return false end   -- a pooled handle: never move it
    local ok = pcall(function()
        local from = s.obj:getSquare()
        if from then from:RemoveTileObject(s.obj, false) end
        s.obj:setSquare(to)
        to:AddTileObject(s.obj)
    end)
    if not ok then return false end
    hide(s.obj)
    pcall(function() local cont = s.obj:getContainer(); if cont then cont:setSourceGrid(to) end end)
    s.x, s.y, s.z = tile.x, tile.y, tile.z
    C.counts.stoveMoved = C.counts.stoveMoved + 1
    C.win.moves = C.win.moves + 1
    -- phase 7, owner's point 4: the STOVE's own moves measured apart from the anchor's -- each one is a
    -- Remove + Add (27 squares recalculated, every player's LOS cache) and a fire-sound restart
    C.win.stoveMoves = (C.win.stoveMoves or 0) + 1
    C.win.stoveMs = (C.win.stoveMs or 0) + (getTimestampMs() - t0)
    return true
end
local function stoveLit(s)
    local ok, v = pcall(function() return s.obj:isLit() end)
    return ok and v == true
end
-- stoveHeat(carId) -> lit, fuel, wx, wy: is this caboose's stove burning, how much fuel, and the point of
-- the DRAWN stove in the world (RR_Shelter.bindStove, phase 7: the cabin's warmth is computed from the
-- drawn stove, not from the hidden object's tile, which a moving car leaves behind)
local stovePose, stoveRecs = {}, {}
local function stoveFuel(o) return o:isLit(), o:getFuelAmount() end
function C.stoveHeat(id)
    local s = C.stove[id]
    local ok, lit, fuel
    if mpClient() then
        -- 9d: on a client the fire is what the server says, the car's `cb.t` (its radius)
        local c = carById(id)
        local r = c and C.fireRadiusOf(c.u)
        if not r then return false end
        lit, fuel = true, F.fuelForRadius(r)
    else
        if not (s and s.obj) then return nil end
        ok, lit, fuel = pcall(stoveFuel, s.obj)
        if not (ok and lit) then return false end
    end
    local u = nil
    if RR.Body and RR.Body.records then
        local recs = RR.Body.records(stoveRecs)
        for _, rec in ipairs(recs) do
            for i, unit in ipairs(rec.units or {}) do
                if unit.id == id then u = unit; break end
            end
            if u then break end
        end
    end
    local st = u and F.stove(u.kind)
    local p = u and u.pose
    if not (st and p and p.x) then return true, fuel, nil, nil end
    stovePose.x, stovePose.y, stovePose.z = p.x, p.y, p.z or 0
    if u.f == true then stovePose.dirX, stovePose.dirY = -(p.dirX or 1), -(p.dirY or 0)
    else stovePose.dirX, stovePose.dirY = p.dirX or 1, p.dirY or 0 end
    local wx, wy = Int().toWorld(stovePose, st.u, st.w)
    return true, fuel, wx, wy
end
local function followStove(c, standing, aboard)
    if not F.stove(c.u.kind) then return end
    local s = revive(C.stove, c.u.id, stoveTagOf)
    if s == false then return end
    local pose = carPose(c.rec, c.i, c.u)
    if not pose then return end
    -- a burning stove keeps the close slack even with nobody aboard: its light and heat are the car's
    local close = aboard or (s ~= nil and stoveLit(s))
    local tile, mode, cx, cy, cz = followTarget(pose, standing, close, s)
    if not tile then return end
    -- under the DRAWN stove while it is the car's own ground; with the player / at the window's edge
    -- it rides on the anchor's tile (RR_Hold.followTile -- the same rule, Drew's report 2026-10-26)
    if mode == "car" then
        tile = F.stoveTile(c.u.kind, pose, Int().toWorld)
        if not tile then return end
    end
    local act = followAct(s, tile, mode, F.followSlack(standing, close), cx, cy, cz)
    if act == "create" then
        local o = buildStove(c, tile)
        if o then C.stove[c.u.id] = { obj = o, x = tile.x, y = tile.y, z = tile.z } end
    elseif act == "move" then
        moveStove(s, tile)
    end
end
C.followStove = followStove

--------------------------------------------------------------------------
-- adoption (LoadGridsquare): a saved piece or anchor is found by its tag; spike leftovers go
--------------------------------------------------------------------------
C.loadedAt = nil
function C.onLoadSquare(sq)
    if not sq then return end
    if mpClient() then return C.mpAdoptSquare(sq) end
    if blocked() then return end
    local doomed = nil
    -- only the square's objects WITH modData: one walk shared by every handler, and no getModData() on
    -- an object that has none (it CREATES a table there) -- RR_WorldObj.modObjects, run 4 #12
    for _, o in ipairs(RR.WorldObj.modObjects(sq)) do
        local tag = o and tagOf(o)
        local bt = o and boxTagOf(o)
        if tag then
            local carId = F.parseTag(tag)
            if C.have[tag] and C.have[tag].obj ~= o and alive(C.have[tag].obj) then
                doomed = doomed or {}; doomed[#doomed + 1] = o      -- a second one: the first stands
            else
                hide(o); claimHighlight(o, true)
                local name
                pcall(function() name = o:getSpriteName() end)
                C.have[tag] = { obj = o, x = sq:getX(), y = sq:getY(), z = sq:getZ(), sprite = name, car = carId }
                C.counts.adopted = C.counts.adopted + 1
            end
        elseif stoveTagOf(o) ~= nil then
            local st = stoveTagOf(o)
            local s = C.stove[st]
            if s and s.obj ~= o and alive(s.obj) then
                -- a second stove for one car: keep the first, its contents first moved over
                pcall(function()
                    local from, into = o:getContainer(), s.obj:getContainer()
                    local items = from:getItems()
                    for j = items:size() - 1, 0, -1 do
                        local it = items:get(j); from:Remove(it); into:AddItem(it)
                    end
                end)
                doomed = doomed or {}; doomed[#doomed + 1] = o
            else
                hide(o); claimHighlight(o, true)
                C.stove[st] = { obj = o, x = sq:getX(), y = sq:getY(), z = sq:getZ() }
            end
        elseif bt ~= nil then
            local b = C.box[bt]
            if b and b.obj ~= o and alive(b.obj) then
                -- a second anchor for one car: keep the first, its contents first moved over
                pcall(function()
                    -- matched by TYPE and the order within it (the body buffer by its type; a locker the
                    -- kept anchor lacks is added to it first)
                    local kind = (RR.KindCB and RR.KindCB.KIND) or "car_cb"   -- the one kind with an anchor
                    local lockers = F.lockers(kind) or {}
                    C.ensureLockers(b.obj, kind)
                    local fromC, intoC = lockerConts(o, lockers), lockerConts(b.obj, lockers)
                    local pairsList = {}
                    for i in ipairs(lockers) do pairsList[#pairsList + 1] = { fromC[i], intoC[i] } end
                    local fb = findBodies(o)
                    if fb then pairsList[#pairsList + 1] = { fb, C.ensureBodies(b.obj) } end
                    for _, pr in ipairs(pairsList) do
                        local from, into = pr[1], pr[2]
                        if from and into and into ~= from and into:getType() == from:getType() then
                            local items = from:getItems()
                            for j = items:size() - 1, 0, -1 do
                                local it = items:get(j); from:Remove(it); into:AddItem(it)
                            end
                        end
                    end
                end)
                doomed = doomed or {}; doomed[#doomed + 1] = o
            else
                hide(o); claimHighlight(o, true)
                C.box[bt] = { obj = o, x = sq:getX(), y = sq:getY(), z = sq:getZ() }
            end
        else
            local okS, spike = pcall(function() return o:getModData().rrFixSpike end)
            if okS and spike ~= nil then
                doomed = doomed or {}; doomed[#doomed + 1] = o      -- spike S-CB1's stand, retired
                C.counts.spike = C.counts.spike + 1
            end
        end
    end
    for _, o in ipairs(doomed or {}) do RR.WorldObj.remove(sq, o) end
end

--------------------------------------------------------------------------
-- THE MULTIPLAYER HALF (phase 9a): find and hide what the SERVER laid. The anchor arrives by
-- transmitCompleteItemToClients (OnObjectAdded) or with its chunk (LoadGridsquare), and is looked for
-- round each caboose every MP_SCAN_MS as a backstop. A piece or a stove of ours (a world carried over
-- from singleplayer) is hidden too, never used here until its sub-step.
--------------------------------------------------------------------------
C.MP_SCAN_MS = 500
C.counts.mpFound = 0
function C.mpAdopt(o, sq)
    if not o then return false end
    local bt = boxTagOf(o)
    if bt ~= nil then
        hide(o); claimHighlight(o, true)
        sq = sq or o:getSquare()
        local b = C.box[bt]
        if not (b and b.obj == o) then C.counts.mpFound = C.counts.mpFound + 1 end
        if sq then C.box[bt] = { obj = o, x = sq:getX(), y = sq:getY(), z = sq:getZ() } end
        return true
    end
    local t = tagOf(o)
    if t ~= nil then
        hide(o); claimHighlight(o, true)
        -- 9b: the bunk and the chairs are the server's -- known here so the cursor's ray finds them
        if live("pieces") then
            sq = sq or o:getSquare()
            local name
            pcall(function() name = o:getSpriteName() end)
            if sq then
                C.have[t] = { obj = o, x = sq:getX(), y = sq:getY(), z = sq:getZ(), sprite = name, car = F.parseTag(t) }
            end
        end
        return true
    end
    local stt = stoveTagOf(o)
    if stt ~= nil then
        hide(o); claimHighlight(o, true)
        -- 9d: the server's stove -- known here so the ray, the loot panel and the fire find it
        if live("stove") then
            sq = sq or o:getSquare()
            if sq then C.stove[stt] = { obj = o, x = sq:getX(), y = sq:getY(), z = sq:getZ() } end
        end
        return true
    end
    return false
end
function C.mpAdoptSquare(sq)
    if not sq then return end
    -- only the square's objects WITH modData: one walk shared by every handler, and no getModData() on
    -- an object that has none (it CREATES a table there) -- RR_WorldObj.modObjects, run 4 #12
    for _, o in ipairs(RR.WorldObj.modObjects(sq)) do C.mpAdopt(o, sq) end
end
function C.onObjectAdded(o)
    if not (C.enabled and mpClient()) then return end
    pcall(C.mpAdopt, o)
end
local mpLastScan = 0
function C.mpTick()
    local now = getTimestampMs()
    if now - mpLastScan < C.MP_SCAN_MS then return end
    mpLastScan = now
    for tag, h in pairs(C.have) do
        if not alive(h.obj) then C.have[tag] = nil end
    end
    for _, c in ipairs(C.cabooses(cars)) do
        local b = C.box[c.u.id]
        -- an anchor found WITHOUT its tank is asked for again at once, not at the first sink click
        if b and alive(b.obj) and C.hasTank and not C.hasTank(b.obj) and C.TANK_ASK_ON_SCAN then
            C.counts.tankMissingScan = (C.counts.tankMissingScan or 0) + 1
            C.askTank(c.u.id)
        end
        if not (b and alive(b.obj)) then
            local pose = carPose(c.rec, c.i, c.u)
            local spots = {}
            if b then spots[#spots + 1] = { b.x, b.y, b.z, 1 } end
            if pose then spots[#spots + 1] = { math.floor(pose.x), math.floor(pose.y), math.floor((pose.z or 0) + 0.001), 2 } end
            for _, s in ipairs(spots) do
                for dx = -s[4], s[4] do
                    for dy = -s[4], s[4] do
                        local sq = squareAt(s[1] + dx, s[2] + dy, s[3])
                        if sq then C.mpAdoptSquare(sq) end
                    end
                end
            end
        end
    end
end

--------------------------------------------------------------------------
-- 9d: THE VIRTUAL FIRE (a connected client). On a server the real stove burns only at a stop (and then
-- this client's copy of it lights, warms and crackles by itself -- IsoFireplace.update does that on a
-- client); on the move it rides cold on the leash and the fire is the car's record, told here as `cb.t`,
-- its radius. While the server says it burns and the real object here is cold, this client makes the
-- fire's light and sound itself AT THE DRAWN STOVE: vanilla's colour (IsoObject.fireColor) and radius,
-- vanilla's loop (FireplaceRunning). The light is re-made when it changes tile or radius (the lamps'
-- rule); the sound's emitter follows every frame. The body's warmth is not here -- it is the server's
-- (RR_ServerShelter); the moodle's heat is RR_ShelterClient's, through stoveHeat above.
-- Knob (live): RR.CabooseFixClient.FIRE (false = no virtual fire).
--------------------------------------------------------------------------
C.FIRE = true
C.FIRE_SOUND = "FireplaceRunning"
C.FIRE_COLOUR = { 0.51, 0.27, 0.18 }      -- IsoObject.fireColor (IsoObject.java:190)
C.FIRE_RETRY_MS = 2000                    -- a loop that would not start is retried this rarely
C.fires = {}                              -- car id -> { ls, lx, ly, lz, lr, em, h, tried }
C.counts.fireLights, C.counts.fireSounds = 0, 0

function C.fireRadiusOf(u)
    if not (u and u.cb and RR.CaboosePower) then return nil end
    local _, _, r = RR.CaboosePower.unwire(u.cb)
    return r
end

-- stovePlaced(c, pose, obj): the car stands (by this client's prediction AND by the server's speed) and
-- the stove object is on the square under the drawn stove -- where the server burns the real fire
-- WITHIN ONE TILE, not on it (testbed 2026-10-15: the left click opened the stove and the right click
-- found "NO object"): the server put it under ITS drawn stove and this client measures from its own
-- drawn pose -- when the stove's point lies near a tile edge the two floors land a tile apart. On the move
-- the leash keeps it up to SC.LEASH behind, so one tile still tells "at its place" from "trailing".
C.STOVE_PLACED_TOL = 1
C.stoveWhy = nil
function C.stovePlaced(c, pose, obj)
    if not (F.standing(speedOf(c.rec)) and F.standing(c.rec._sV or 0)) then C.stoveWhy = "she is rolling"; return false end
    local tile = F.stoveTile(c.u.kind, pose, Int().toWorld)
    local sq
    pcall(function() sq = obj:getSquare() end)
    if not (tile and sq) then C.stoveWhy = "no square"; return false end
    local tol = C.STOVE_PLACED_TOL or 0
    if sq:getZ() ~= tile.z or math.abs(sq:getX() - tile.x) > tol or math.abs(sq:getY() - tile.y) > tol then
        C.stoveWhy = string.format("the stove stands at %d,%d, its place here is %d,%d", sq:getX(), sq:getY(), tile.x, tile.y)
        return false
    end
    C.stoveWhy = nil
    return true
end

local function objLit(o) return o:isLit() == true end
local function fireOff(f)
    local cell = getCell()
    if f.ls and cell then local ls = f.ls; pcall(function() cell:removeLamppost(ls) end) end
    f.ls = nil
    if f.em and f.h then local em, h = f.em, f.h; pcall(function() em:stopSound(h) end) end
    f.em, f.h = nil, nil
end
C.fireOff = fireOff
local fireSeen = {}
function C.mpFire()
    for k in pairs(fireSeen) do fireSeen[k] = nil end
    if C.FIRE then
        local now = getTimestampMs()
        for _, c in ipairs(C.cabooses(cars)) do
            local id = c.u.id
            local r = C.fireRadiusOf(c.u)
            local spec = F.stove(c.u.kind)
            local s = C.stove[id]
            local okL, realLit = false, false
            if s and alive(s.obj) then okL, realLit = pcall(objLit, s.obj) end
            local pose = r and spec and carPose(c.rec, c.i, c.u)
            if pose and not (okL and realLit) then
                local wx, wy = Int().toWorld(pose, spec.u or 0, spec.w or 0)
                local z = math.floor((tonumber(pose.z) or 0) + 0.001)
                local tx, ty = math.floor(wx), math.floor(wy)
                local f = C.fires[id]
                if not f then f = {}; C.fires[id] = f end
                local cell = getCell()
                if cell and (not f.ls or f.lx ~= tx or f.ly ~= ty or f.lz ~= z or f.lr ~= r) then
                    if f.ls then local old = f.ls; pcall(function() cell:removeLamppost(old) end) end
                    local col = C.FIRE_COLOUR
                    local ls
                    pcall(function() ls = IsoLightSource.new(tx, ty, z, col[1], col[2], col[3], r) end)
                    if ls and not pcall(function() cell:addLamppost(ls) end) then ls = nil end
                    f.ls, f.lx, f.ly, f.lz, f.lr = ls, tx, ty, z, r
                    if ls then C.counts.fireLights = C.counts.fireLights + 1 end
                end
                if not f.em then pcall(function() f.em = getWorld():getFreeEmitter(wx, wy, z) end) end
                if f.em then
                    local em = f.em
                    pcall(function() em:setPos(wx, wy, z) end)
                    local playing = false
                    if f.h then pcall(function() playing = em:isPlaying(C.FIRE_SOUND) == true end) end
                    if not playing and (f.tried == nil or now - f.tried >= C.FIRE_RETRY_MS) then
                        f.tried = now
                        local h
                        pcall(function() h = em:playSoundLoopedImpl(C.FIRE_SOUND) end)
                        -- a handle of 0 is a loop that did not start (RR_Sound's rule) -- not "playing"
                        f.h = (h ~= nil and h ~= 0) and h or nil
                        if f.h then C.counts.fireSounds = C.counts.fireSounds + 1 end
                    end
                end
                fireSeen[id] = true
            end
        end
    end
    for id, f in pairs(C.fires) do
        if not fireSeen[id] then fireOff(f); C.fires[id] = nil end
    end
end

--------------------------------------------------------------------------
-- the tick
--------------------------------------------------------------------------
local acc, liveCars = 0, {}
-- THE COST, MEASURED (owner, 2026-10-10: heavy frame drops driving with a caboose coupled). Every anchor
-- move is a RemoveTileObject + AddTileObject -- RecalcAllWithNeighbours over 27 squares and every
-- player's LOS cache cleared -- so the rate of moves is the number to read. A window of WINDOW seconds:
-- moves, full passes and the milliseconds the tick spent, per second.
C.WINDOW = 5
C.win = { t0 = nil, moves = 0, ms = 0, ticks = 0, last = nil }
local function winTick(now, ms)
    local w = C.win
    w.t0 = w.t0 or now
    w.ms, w.ticks = w.ms + ms, w.ticks + 1
    if now - w.t0 >= C.WINDOW then
        local d = now - w.t0
        w.last = { moves = w.moves / d, ms = w.ms / d, perTick = w.ms / math.max(1, w.ticks), secs = d,
                   stoveMoves = (w.stoveMoves or 0) / d, stoveMs = (w.stoveMs or 0) / d }
        w.t0, w.moves, w.ms, w.ticks, w.stoveMoves, w.stoveMs = now, 0, 0, 0, 0, 0
    end
end
function C.tick()
    if C.enabled and mpClient() then
        pcall(C.mpFire)
        return C.mpTick()
    end
    if not C.enabled or blocked() then return end
    local t0 = getTimestampMs()
    C.tickBody(t0)
    winTick(getTimestampMs() / 1000, getTimestampMs() - t0)
end
function C.tickBody(t0)
    local now = t0 / 1000
    C.loadedAt = C.loadedAt or now
    local list = C.cabooses(cars)
    -- the followers follow every tick (three integer compares unless they have to move). Every move is a
    -- RemoveTileObject + AddTileObject, i.e. the engine recalculating 27 squares and every player's LOS
    -- cache (8.4 moves a second in the owner's run, 2026-10-10), so a rolling car with nobody aboard drags
    -- them on F.C.LEASH -- one move per LEASH tiles -- and never leaves them behind: that is what emptied
    -- the cabinets (owner, 2026-10-12; F.followSlack's header).
    local Cl = RR.CarInteriorClient
    local aboard = Cl and Cl.cur and Cl.cur.id
    for _, c in ipairs(list) do
        local standing = F.standing(speedOf(c.rec))
        local on = aboard == c.u.id
        followBox(c, standing, on)
        followStove(c, standing, on)
    end
    local dt = 0
    pcall(function() dt = getGameTime():getRealworldSecondsSinceLastUpdate() end)
    acc = acc + dt
    if acc < C.RECONCILE then return end
    acc = 0
    for k in pairs(liveCars) do liveCars[k] = nil end
    for _, c in ipairs(list) do
        liveCars[c.u.id] = true
        reconcileCar(c, now)
    end
    -- orphans: a piece whose car has no record any more (deleted, coupled into a train is still a
    -- record) -- after a grace from load, so a car not yet adopted keeps its pieces
    if now - C.loadedAt >= C.ORPHAN_GRACE then
        for tag, h in pairs(C.have) do
            if not liveCars[h.car] then liftPiece(tag); C.counts.orphans = C.counts.orphans + 1 end
        end
    end
end

--------------------------------------------------------------------------
-- the loot panel (asked by RR_CarHold's onRefresh): the anchor's containers, only for a man aboard
-- THAT caboose. lootFor(p, out) -> { { c, name } }; isOurs(cont) -> a container on any anchor.
--------------------------------------------------------------------------
-- THE FRIDGE'S BUTTON WEARS VANILLA'S FRIDGE ICON (owner, 2026-10-12). ISInventoryPage:addContainerButton
-- falls back on ContainerButtonIcons[container:getType()] when it is handed no texture (RR_CarHold adds ours
-- that way), and our type `rrcbfridge` (a save format) is in nobody's table -- so it drew the default box.
-- Vanilla's own fridge picture, the one its mini-fridge wears too, under our type.
pcall(require, "Definitions/ContainerButtonIcons")
function C.registerIcons()
    local T = ContainerButtonIcons
    if type(T) ~= "table" then return false end
    if T.rrcbfridge == nil and T.fridge ~= nil then T.rrcbfridge = T.fridge end
    -- the two tall cabinets (owner, 2026-10-20: they wore the default shelf): vanilla's wardrobe picture,
    -- Container_Cabinet -- a tall two-door cabinet. The cupboards with doors: vanilla's kitchen counter,
    -- Container_Counter -- a low cabinet with doors, the nearest vanilla has to a door-front cupboard.
    if T.rrcbcabinet == nil and (T.wardrobe or T.cabinet) ~= nil then T.rrcbcabinet = T.wardrobe or T.cabinet end
    if T.rrcbcupboard == nil and T.counter ~= nil then T.rrcbcupboard = T.counter end
    -- the toolboxes under the frame (owner, 2026-10-20): vanilla's tool cabinet picture
    if T.rrcbtoolbox == nil and (T.toolcabinet or T.crate) ~= nil then T.rrcbtoolbox = T.toolcabinet or T.crate end
    -- the stove (owner, 2026-10-15: it wore the default cupboard): vanilla's own wood-stove picture
    -- (ContainerButtonIcons.woodstove = the oven icon, as every vanilla stove and fireplace wears)
    if T.rrcbstove == nil and (T.woodstove or T.stove) ~= nil then T.rrcbstove = T.woodstove or T.stove end
    return T.rrcbfridge ~= nil and T.rrcbstove ~= nil and T.rrcbcabinet ~= nil and T.rrcbcupboard ~= nil
end
C.registerIcons()
Events.OnGameStart.Add(C.registerIcons)

function C.isOurs(cont)
    if not cont then return false end
    local ok, par = pcall(function() return cont:getParent() end)
    return ok and par ~= nil and (boxTagOf(par) ~= nil or stoveTagOf(par) ~= nil)
end
-- THE TOOLBOXES (owner, 2026-10-20): from the ground, beside a STANDING caboose, the toolbox of the side
-- he stands at (RR_CabooseFix.reachOutside, in the car's drawn frame). Not while aboard any car.
-- A DERAILED caboose too (owner, 2026-10-23): its wreck pose is a standing car, the anchor follows it,
-- and the box is where the re-railing kit is kept.
C.counts.toolboxShown = 0
local outCars = {}   -- its own scratch: C.carMoving rebuilds `cars` through carById
function C.outsideLootFor(p, out)
    out = out or {}
    if not (C.enabled and live("box") and p) then return out end
    local px, py = p:getX(), p:getY()
    local pz = (p.getZ and p:getZ()) or 0
    for _, c in ipairs(C.cabooses(outCars)) do
        local lockers = F.lockers(c.u.kind) or {}
        local any = false
        for _, spec in ipairs(lockers) do if F.isOutside(spec) then any = true; break end end
        local b = any and C.box[c.u.id]
        local pose = b and b.obj and carPose(c.rec, c.i, c.u)
        if pose and not C.carMoving(c.u.id)
           and math.abs(px - pose.x) < 8 and math.abs(py - pose.y) < 8 then
            local u, w = Int().toLocal(pose, px, py)
            local dz = pz - (tonumber(pose.z) or 0)
            local conts = nil
            for k, spec in ipairs(lockers) do
                if F.reachOutside(spec, u, w, dz) then
                    conts = conts or lockerConts(b.obj, lockers)
                    local cont = conts[k]
                    if cont then
                        local key = "IGUI_ContainerTitle_" .. tostring(spec.type)
                        out[#out + 1] = { c = cont, name = getTextOrNull(key) or tostring(spec.type) }
                        C.counts.toolboxShown = C.counts.toolboxShown + 1
                    end
                end
            end
        end
    end
    return out
end
function C.lootFor(p, out)
    out = out or {}
    if not C.enabled or not live("box") then return out end
    local Cl = RR.CarInteriorClient
    local id = Cl and Cl.cur and Cl.cur.id
    if id == nil then return C.outsideLootFor(p, out) end
    local b = id ~= nil and C.box[id]
    local c = id ~= nil and carById(id)
    if not c then return out end
    if C.insideId(p) ~= id then return out end      -- the cabin's containers, from the cabin only
    local lockers = F.lockers(c.u.kind) or {}
    local conts = (b and b.obj) and lockerConts(b.obj, lockers) or {}
    -- in the order they stand (RR_KindCB.fixtureList), numbered within the type in that order
    local order = F.listOrder(lockers, F.list(c.u.kind))
    local shown = {}
    for _, k in ipairs(order) do shown[#shown + 1] = lockers[k] end
    for j, k in ipairs(order) do
        local spec = lockers[k]
        local cont = conts[k]
        if cont and not F.isOutside(spec) then
            local key = "IGUI_ContainerTitle_" .. tostring(spec.type)
            local name = getTextOrNull(key) or tostring(spec.type)
            -- "Cabinet 2", "Cupboard 3": numbered within the type, a lone one (the fridge) is not
            local n, of = F.lockerOrdinal(shown, j)
            if of > 1 then name = name .. " " .. tostring(n) end
            out[#out + 1] = { c = cont, name = name }
        end
    end
    local s = C.stove[id]
    local sc = s and s.obj and s.obj:getContainer()
    if sc then
        local stv = F.stove(c.u.kind)
        soundUp(sc, stv and stv.sound)
        out[#out + 1] = { c = sc, name = getTextOrNull("IGUI_ContainerTitle_rrcbstove") or "rrcbstove" }
    end
    return out
end

-- FOR THE V RADIAL (RR_CabooseMenu, owner 2026-10-20): the bunk's hidden bed object of car `id` while it
-- stands laid and alive (nil on the move, before SETTLE, or on a client before the server's has arrived),
-- and whether that car is moving (her prediction or, on a client, the server's own speed)
function C.bunkFor(id)
    if id == nil or not live("pieces") then return nil end
    local h = C.have[F.tagValue(id, "bunk")]
    local o = h and h.obj or nil
    if o and not alive(o) then return nil end
    return o
end
C.MOVING_MPS = 0.05
function C.carMoving(id)
    local c = id ~= nil and carById(id)
    if not c then return false end
    local v = math.abs(speedOf(c.rec))
    local sv = math.abs(tonumber(c.rec._sV) or 0)
    return v > C.MOVING_MPS or sv > C.MOVING_MPS
end

--------------------------------------------------------------------------
-- THE CLICK
--------------------------------------------------------------------------
-- planPoint() -> x, y | nil: the PLAN point a 3D renderer's own mouse pick landed on (RR.View.mouseWorld,
-- Task 3.G stage 2). With one, the boxes are tested in plan (F.hitsAt) -- the iso ray below is built from
-- XToIso, which describes no screen under a 3D camera ("ray took 'nil'", owner 2026-10-29). Without one
-- (the game's own renderer) nothing changes. A field, not a local: this file's main chunk is near the
-- -debug local budget.
C.counts.planClicks = 0
C.counts.aimClicks = 0
C.counts.blindClicks = 0
function C.planPoint()
    local V = RR.View
    if not (V and V.mouseWorld) then return nil end
    return V.mouseWorld()
end

-- clickPlan(player) -> how, ... : RR.View.clickPlan -- "screen" (the iso ray below), "pick", x, y,
-- "aim", x, y, dx, dy (the crosshair: no pick is asked while a 3D renderer's mouse looks; measured in
-- game 2026-10-29, every right-click in the cabin went down the iso ray, which under a 3D camera
-- answered the OPPOSITE wall's piece or a narrow strip of the right one), or "none" (a 3D screen with
-- neither: nothing is answered rather than the wrong piece). A tree without RR_View is "screen".
C.AIM_REACH = 2.5    -- tiles along the crosshair's plan ray a piece may stand
function C.clickPlan(player)
    local V = RR.View
    if not (V and V.clickPlan) then return "screen" end
    return V.clickPlan(getSpecificPlayer(player))
end

-- the plan answer in the car's frame: { how, a, b, c, d } with a pick's (u, w) or the aim's origin and
-- direction, both through the same toLocal the boxes are in
function C.localPlan(pose, how, x, y, dx, dy)
    if how == "pick" then
        local u, w = Int().toLocal(pose, x, y)
        return u, w
    elseif how == "aim" then
        local u0, w0 = Int().toLocal(pose, x, y)
        local u1, w1 = Int().toLocal(pose, x + dx, y + dy)
        return u0, w0, u1 - u0, w1 - w0
    end
    return nil
end

function C.hitAt(player, sx, sy, all)
    local id = C.insideId(getSpecificPlayer(player))
    if id == nil then return nil end
    local c = carById(id)
    if not c then return nil end
    local boxes = F.boxes(c.u.kind)
    local pose = carPose(c.rec, c.i, c.u)
    if not (boxes and pose) then return nil end
    local zoom = getCore():getZoom(player)
    local base = tonumber(pose.z) or 0
    local function at(z)
        local wx = IsoUtils.XToIso(player, sx * zoom, sy * zoom, base + z)
        local wy = IsoUtils.YToIso(player, sx * zoom, sy * zoom, base + z)
        return Int().toLocal(pose, wx, wy)
    end
    -- a piece drawn with a side wall that is dissolved right now (the near tall cabinet) is not there to
    -- be clicked: its boxes are left out, so the click reaches what stands behind it
    local K = RR.Consist.KINDS[c.u.kind]
    local walls = K and K.fixtureWall
    local view = RR.CarInteriorClient and RR.CarInteriorClient.view
    if walls and view and view.id == id and view.parts then
        local use = C._boxScratch or {}
        C._boxScratch = use
        for k = #use, 1, -1 do use[k] = nil end
        for _, bx in ipairs(boxes) do
            local wall = walls[bx[1]]
            local part = wall and view.parts[wall]
            if not (part and (part.alpha or 1) < C.WALL_GONE) then use[#use + 1] = bx end
        end
        boxes = use
    end
    local how, px, py, pdx, pdy = C.clickPlan(player)
    if how == "none" then
        C.counts.blindClicks = C.counts.blindClicks + 1
        return all and {} or nil
    end
    if how == "pick" or how == "aim" then
        local found
        if how == "pick" then
            local pu, pw = C.localPlan(pose, how, px, py)
            found = F.hitsAt(boxes, pu, pw)
            C.counts.planClicks = C.counts.planClicks + 1
        else
            local u0, w0, du, dw = C.localPlan(pose, how, px, py, pdx, pdy)
            found = F.hitsAlong(boxes, u0, w0, du, dw, C.AIM_REACH)
            C.counts.aimClicks = C.counts.aimClicks + 1
        end
        if all then
            local list = {}
            for _, e in ipairs(found) do
                local r = C.resolveHit(c, id, pose, e.key, e.z)
                if r then list[#list + 1] = r end
            end
            return list
        end
        local e = found[1]
        if not e then return nil end
        return C.resolveHit(c, id, pose, e.key, e.z)
    end
    local u0, w0 = at(0)
    local u1, w1 = at(1)
    if all then
        -- every piece the ray crosses, front first (F.hits): the right-click menu carries the bunk drawn
        -- behind the tall cabinet too (owner, 2026-10-20)
        local list = {}
        for _, e in ipairs(F.hits(boxes, u0, w0, u1 - u0, w1 - w0)) do
            local r = C.resolveHit(c, id, pose, e.key, e.z)
            if r then list[#list + 1] = r end
        end
        return list
    end
    local key, z = F.hit(boxes, u0, w0, u1 - u0, w1 - w0)
    if not key then return nil end
    return C.resolveHit(c, id, pose, key, z)
end

-- clickAnswer(c, h) -> what the instrument line says a click resolved to (run 4 #22, 2026-10-22). "NO object
-- for key cupboard1 / cabinetP / fridge / table" read as a fault 60+ times a session and is not one: a cabinet,
-- the fridge and a cupboard are CONTAINERS on the anchor (a left click opens them, the loot panel lists them),
-- the table's box belongs to the crafting surface (found by proximity, nothing to click), and the bunk and the
-- chairs are lifted while she rolls. Only a piece MISSING on a standing car is named as one.
function C.clickAnswer(c, h)
    if h.obj then return "object, key " .. tostring(h.key) end
    if h.panel then return "panel" end
    local kind = c and c.u and c.u.kind
    if kind and F.isLockerKey(kind, h.key) then
        return "container on the anchor, key " .. tostring(h.key) .. " (a left click opens it)"
    end
    if h.key == "stove" then return "NO object for key stove" .. (C.stoveWhy and (" -- " .. C.stoveWhy) or "") end
    local isPiece = false
    for _, fx in ipairs(F.fixtures(kind) or {}) do if fx.key == h.key then isPiece = true end end
    if not isPiece and F.clickTarget(kind, h.key) == nil then return "no object by design, key " .. tostring(h.key) end
    if c and C.carMoving(c.u.id) then return "not laid while she rolls, key " .. tostring(h.key) end
    C.counts.pieceMissing = (C.counts.pieceMissing or 0) + 1
    return "NO object for key " .. tostring(h.key) .. " -- MISSING on a standing car (a fault)"
end

-- resolveHit(c, id, pose, key, z) -> { key, z, obj, panel, carId } or nil: what a click on piece `key` acts on
function C.resolveHit(c, id, pose, key, z)
    local h = C.have[F.tagValue(id, key)]
    local obj = h and h.obj or nil
    if obj and mpClient() and not alive(obj) then obj = nil end     -- lifted by the server, not yet pruned
    local tg = F.clickTarget(c.u.kind, key)
    if mpClient() then
        if (tg == "stove" and not live("stove")) or (tg == "panel" and not live("panel"))
           or (tg == nil and not F.isLockerKey(c.u.kind, key) and not live("pieces")) then return nil end
    end
    if tg == "stove" then
        obj = C.stove[id] and C.stove[id].obj or nil
        -- 9d: on a server the real stove is a fire only where it was put, at a stop; on the move it rides
        -- cold on the leash and its fire is the car's record -- Light / Add fuel / Put out there would act
        -- on an object tiles behind the car, so it answers nothing until she stands
        if obj and mpClient() and not C.stovePlaced(c, pose, obj) then obj = nil end
    end
    if tg == "tank" then obj = C.tankObj(c, id, pose) end
    return { key = key, z = z, obj = obj, panel = (tg == "panel"), carId = id }
end

-- tankObj(c, id, pose) -> the anchor a sink click acts on (run 4 #16, 2026-10-22). On a connected client the
-- handle could be a CORPSE (the server moves the anchor as a removal and an add) or the live object WITHOUT
-- its tank: the tank reaches a client only through the engine's index-addressed registration sync, and in
-- run 4 one client held the anchor tankless while another had the tank the same second. A dead handle is
-- re-found on the spot; a live one with no tank asks the server to sync it again (`cbtank`, at most once per
-- TANK_ASK_MS) and the answer is compared with this square's own list (onServerCommand below).
C.TANK_ASK_MS = 4000
C.TANK_ASK_ON_SCAN = true     -- the MP scan asks for a tankless anchor itself (false = only on a sink click)
C.counts.tankRefound, C.counts.tankMissing, C.counts.tankAsked = 0, 0, 0
C._tankAskAt = {}
local function hasTank(o)
    local ok, f = pcall(function() return o:getFluidContainer() end)
    return ok and f ~= nil
end
C.hasTank = hasTank
function C.tankObj(c, id, pose)
    local b = C.box[id]
    local obj = b and b.obj or nil
    if not mpClient() then return obj end
    if not alive(obj) then
        -- re-found now, not at the next MP_SCAN_MS scan: round the remembered tile and the car's centre
        local spots = {}
        if b then spots[#spots + 1] = { b.x, b.y, b.z, 1 } end
        if pose then spots[#spots + 1] = { math.floor(pose.x), math.floor(pose.y), math.floor((pose.z or 0) + 0.001), 2 } end
        for _, sp in ipairs(spots) do
            for dx = -sp[4], sp[4] do
                for dy = -sp[4], sp[4] do
                    local sq = squareAt(sp[1] + dx, sp[2] + dy, sp[3])
                    if sq then C.mpAdoptSquare(sq) end
                end
            end
        end
        b = C.box[id]
        obj = b and b.obj or nil
        if alive(obj) then C.counts.tankRefound = C.counts.tankRefound + 1 else obj = nil end
    end
    if obj and not hasTank(obj) then
        C.counts.tankMissing = C.counts.tankMissing + 1
        C.askTank(id)
    end
    return obj
end
-- askTank(id): the server is asked to send car `id`'s anchor again (o:sync()), at most once per TANK_ASK_MS.
-- WHY A CLIENT CAN HOLD THE ANCHOR WITHOUT ITS TANK (read in the decompile, 2026-10-22): the tank reaches a
-- client in SyncIsoObject, which is RELIABLE but NOT ordered (PacketTypes.java:479, reliability 2), while the
-- object itself comes in AddItemToMap, RELIABLE_ORDERED -- so the sync can overtake the object and land on an
-- index where the anchor is not yet (an "index is invalid" warning, or another object: 9a's wet blocker).
function C.askTank(id)
    local now = getTimestampMs()
    if now - (C._tankAskAt[id] or -1e9) < C.TANK_ASK_MS then return false end
    C._tankAskAt[id] = now
    C.counts.tankAsked = C.counts.tankAsked + 1
    local p = getPlayer()
    say("car %s: this client's anchor carries NO water tank -- the server is asked to sync it again", tostring(id))
    if p then pcall(sendClientCommand, p, "RailroaderMP", "cbtank", { car = id }) end
    return true
end
-- the server's answer to `cbtank`: its index of the anchor and its list of the square, beside ours
C.counts.tankIndexSame, C.counts.tankIndexDiff = 0, 0
function C.onServerCommand(module, command, args)
    if module ~= "RailroaderMP" or command ~= "cbtank" or type(args) ~= "table" then return end
    local sq = squareAt(tonumber(args.x) or 0, tonumber(args.y) or 0, tonumber(args.z) or 0)
    local mine, names, local_ = -1, {}, 0
    if sq then
        pcall(function()
            local objs = sq:getObjects()
            for k = 0, objs:size() - 1 do
                local o = objs:get(k)
                names[#names + 1] = tostring(o:getSpriteName())
                if boxTagOf(o) == args.car then mine = k end
                -- a parked-wall blocker is THIS client's own object (RR_ParkedWall keeps it at the end of the
                -- list); the server has none, so it is not a disagreement (testbed 2026-10-22: "2 of 3" against
                -- "2 of 4" read as MISMATCH over the same index)
                if o:hasModData() and o:getModData().rrWall ~= nil then local_ = local_ + 1 end
            end
        end)
    end
    local same = (mine == tonumber(args.idx)) and (#names - local_ == tonumber(args.n))
    if same then C.counts.tankIndexSame = C.counts.tankIndexSame + 1 else C.counts.tankIndexDiff = C.counts.tankIndexDiff + 1 end
    say("car %s: anchor tank re-sync -- server index %s of %s [%s], here %d of %d [%s] -- %s", tostring(args.car),
        tostring(args.idx), tostring(args.n), tostring(args.objs), mine, #names, table.concat(names, ","),
        same and "the lists agree" or "MISMATCH: the engine's sync lands on another object here")
end
if Events and Events.OnServerCommand then Events.OnServerCommand.Add(function(...) C.onServerCommand(...) end) end

-- (The hidden cabinet's CONTOUR is not drawn here: it is a mesh of the inside set since 2026-10-10 --
-- RR_KindCB INTERIOR_PARTS `line`, faded by RR_CarInteriorClient.lineAlpha. The UI-overlay version this
-- file carried for a day jiggled against the car while he walked, the camera's integer offset against
-- the models' smoothed one; it is deleted, not switched off.)
C.WALL_GONE = 0.5     -- a side wall drawn below this alpha does not hide (or catch) its cabinet
C.pending = nil
-- THE ELECTRICAL PANEL (phase 5): a click on its box carries no object -- the panel's switches are our
-- own menu entries (RR_CaboosePowerClient.addMenu), added from onFill while C.panelHit names the car.
C.panelHit = nil
C.origCreate = C.origCreate or ISWorldObjectContextMenu.createMenu
ISWorldObjectContextMenu.createMenu = function(player, worldobjects, x, y, test)
    C.pending = nil
    C.panelHit = nil
    if C.enabled and live("box") and type(worldobjects) == "table" and not (JoypadState.players[player + 1]) then
        local ok, h = pcall(C.hitAt, player, x, y)
        -- THE INSTRUMENT (9a, owner 2026-10-15: on a server the sink's tap opened the tank, its basin did
        -- not): which box the cursor's ray took and whether an object stands behind it -- one line per
        -- real right-click made from inside a caboose's cabin
        if not test and C.insideId(getSpecificPlayer(player)) ~= nil then
            local raw
            pcall(function()
                local id = C.insideId(getSpecificPlayer(player))
                local c = carById(id)
                local pose = c and carPose(c.rec, c.i, c.u)
                local boxes = c and F.boxes(c.u.kind)
                if pose and boxes then
                    local how = "ray"
                    local mode, px, py, pdx, pdy = C.clickPlan(player)
                    if mode == "pick" then
                        -- a 3D renderer's pick: the plan point, in the car's frame (stage 2)
                        local pu, pw = C.localPlan(pose, mode, px, py)
                        local e = F.hitsAt(boxes, pu, pw)[1]
                        raw = e and e.key or nil
                        how = string.format("pick at u=%.2f w=%.2f", pu, pw)
                    elseif mode == "aim" then
                        -- no pick (the mouse looks): the crosshair as the player's facing
                        local u0, w0, du, dw = C.localPlan(pose, mode, px, py, pdx, pdy)
                        local e = F.hitsAlong(boxes, u0, w0, du, dw, C.AIM_REACH)[1]
                        raw = e and e.key or nil
                        how = string.format("aim from u=%.2f w=%.2f along %.2f,%.2f", u0, w0, du, dw)
                    elseif mode == "none" then
                        how = "3D screen with no pick and no aim"
                    else
                        local zoom = getCore():getZoom(player)
                        local base = tonumber(pose.z) or 0
                        local function at(z)
                            return Int().toLocal(pose, IsoUtils.XToIso(player, x * zoom, y * zoom, base + z),
                                                       IsoUtils.YToIso(player, x * zoom, y * zoom, base + z))
                        end
                        local u0, w0 = at(0)
                        local u1, w1 = at(1)
                        raw = F.hit(boxes, u0, w0, u1 - u0, w1 - w0)
                    end
                    C.lastClick = string.format("%s took '%s' (heading %.2f,%.2f); answered: %s", how, tostring(raw),
                        pose.dirX or 0, pose.dirY or 0,
                        (ok and h) and C.clickAnswer(c, h) or "nothing (filtered here)")
                end
            end)
            -- one line per STATE (run 4 #22: 60+ lines a session), the count of repeats with the next one
            if C.lastClick then
                if C.lastClick == C._clickPrinted then C.counts.clickRepeats = (C.counts.clickRepeats or 0) + 1
                else
                    print("[Railroader] caboose fixtures: right-click -- " .. C.lastClick
                          .. (((C.counts.clickRepeats or 0) > 0) and string.format(" (the previous line %d more time(s))", C.counts.clickRepeats) or ""))
                    C._clickPrinted, C.counts.clickRepeats = C.lastClick, 0
                end
            end
        end
        -- EVERY piece under the cursor, front first (owner, 2026-10-20: the tall cabinet drawn over the bunk
        -- hid it from the right click): the front piece's object goes first into worldobjects as before, the
        -- ones behind it follow, so vanilla's menu offers Rest / Sleep on the bunk behind the cabinet too
        local okAll, list = pcall(C.hitAt, player, x, y, true)
        if not (okAll and type(list) == "table") then list = (ok and h) and { h } or {} end
        local pos, any = 1, false
        for _, e in ipairs(list) do
            if e.obj then
                local have = false
                -- the SAME object, or one carrying the same anchor tag: vanilla's own pick may already hold
                -- the anchor -- two objects of one tank were two "Water (Water tank)" entries (9a, owner)
                local ht = boxTagOf(e.obj)
                for _, o in ipairs(worldobjects) do
                    if o == e.obj or (ht ~= nil and boxTagOf(o) == ht) then have = true end
                end
                if not have then table.insert(worldobjects, pos, e.obj); pos = pos + 1 end
                any = true
            elseif e.panel and not test then
                C.panelHit = e.carId
                any = true
            end
        end
        if any and not test then
            C.counts.menuHits = C.counts.menuHits + 1
            if #list > 1 then C.counts.menuBehind = (C.counts.menuBehind or 0) + 1 end
        end
    end
    local ok, r = pcall(C.origCreate, player, worldobjects, x, y, test)
    C.panelHit = nil
    if not ok then error(r) end
    return r
end

local function onRightMouseUp(x, y)
    if not C.enabled or not live("box") then return end
    local Cl = RR.CarInteriorClient
    if Cl and Cl.cur then C.pending = { x = x, y = y } end
end
local function fallbackTick()
    local pd = C.pending
    if not pd then return end
    C.pending = nil
    local ok, h = pcall(C.hitAt, 0, pd.x, pd.y)
    if ok and h and h.panel and RR.CaboosePowerClient and RR.CaboosePowerClient.addMenu then
        -- the panel, and vanilla never built a menu: our own context menu, the panel alone in it
        C.counts.fallback = C.counts.fallback + 1
        pcall(function()
            local ctx = ISContextMenu.get(0, pd.x, pd.y)
            RR.CaboosePowerClient.addMenu(ctx, 0, h.carId)
        end)
        return
    end
    -- the front piece may carry no object (a tall cabinet is a container on the anchor): every object
    -- under the cursor, front first -- the bunk behind the cabinet (owner, 2026-10-20)
    local objs = {}
    local okAll, list = pcall(C.hitAt, 0, pd.x, pd.y, true)
    if okAll and type(list) == "table" then
        for _, e in ipairs(list) do if e.obj then objs[#objs + 1] = e.obj end end
    elseif ok and h and h.obj then objs[1] = h.obj end
    if #objs == 0 then return end
    C.counts.fallback = C.counts.fallback + 1
    pcall(function() ISContextManager.getInstance().createWorldMenu(0, objs[1], objs, pd.x, pd.y) end)
end

--------------------------------------------------------------------------
-- A LEFT CLICK OPENS IT (owner, 2026-10-12): vanilla opens a stove's or a cupboard's container on a left
-- click (ISObjectClickHandler.doClick -> getPlayerLoot(0):setNewContainer). It never reaches ours --
-- the picker skips a hidden object -- so the same ray as the right click (hitAt) names the piece under
-- the cursor and the loot window opens on its container: the stove, the two cabinets, the fridge.
-- OnMouseUp fires only when the UI did not take the click (UIManager). Not while dragging items (that
-- mouse-up is a drop), aiming, paused or out of the caboose.
--------------------------------------------------------------------------
C.LMB_OPENS = true
C.counts.lmbOpened = 0
function C.containerFor(id, kind, key)
    if key == nil or id == nil then return nil end
    local tg = F.clickTarget(kind, key)
    if tg == "stove" then
        local s = C.stove[id]
        local sc = s and alive(s.obj) and s.obj:getContainer() or nil
        local stv = F.stove(kind)
        soundUp(sc, stv and stv.sound)
        return sc
    end
    local b = C.box[id]
    if not (b and alive(b.obj)) then return nil end
    local lockers = F.lockers(kind) or {}
    for k, spec in ipairs(lockers) do
        if spec.key == key then return lockerConts(b.obj, lockers)[k] end
    end
    return nil
end
-- outsideHit(p, player, sx, sy) -> the container of the toolbox under the cursor that p, on the ground beside
-- a STANDING caboose, reaches (RR_CabooseFix.reachOutside) -- the ray against the box's own block
-- (RR_KindCB's `outside`), padded by OUT_CLICK_PAD: the box is small and low under the frame
C.OUT_CLICK_PAD = 0.15
local outHitCars, outBoxes = {}, {}
function C.outsideHit(p, player, sx, sy)
    if not (p and live("box")) then return nil end
    local px, py = p:getX(), p:getY()
    local pz = (p.getZ and p:getZ()) or 0
    local zoom = getCore():getZoom(player)
    for _, c in ipairs(C.cabooses(outHitCars)) do
        local lockers = F.lockers(c.u.kind) or {}
        local b = C.box[c.u.id]
        local pose = b and b.obj and carPose(c.rec, c.i, c.u)
        if pose and not C.carMoving(c.u.id)
           and math.abs(px - pose.x) < 8 and math.abs(py - pose.y) < 8 then
            local u, w = Int().toLocal(pose, px, py)
            local dz = pz - (tonumber(pose.z) or 0)
            for k = #outBoxes, 1, -1 do outBoxes[k] = nil end
            for k, spec in ipairs(lockers) do
                local o = spec.outside
                if o and F.reachOutside(spec, u, w, dz) then
                    outBoxes[#outBoxes + 1] = { k, o.u0, o.u1, o.w0, o.w1, o.z0, o.z1 }
                end
            end
            local how, ppx, ppy, pdx, pdy = "screen", nil, nil, nil, nil
            if #outBoxes > 0 then how, ppx, ppy, pdx, pdy = C.clickPlan(player) end
            if how == "aim" then
                -- the crosshair (no pick): the first box along his facing, within reach
                local u0, w0, du, dw = C.localPlan(pose, how, ppx, ppy, pdx, pdy)
                local e = F.hitsAlong(outBoxes, u0, w0, du, dw, C.AIM_REACH, C.OUT_CLICK_PAD)[1]
                if e then return lockerConts(b.obj, lockers)[e.key] end
            elseif how == "none" then
                -- a 3D screen with nothing to aim by: the iso ray would name a wrong box
            elseif how == "pick" then
                -- a 3D renderer's pick (stage 2): the toolbox hangs under the frame and the ROOF lies over
                -- it in plan, and no height is known -- so only a point OUTSIDE the cabin's side wall line
                -- counts (the box's outward face, 0.1 tile past the wall); a click on the roof above it opens
                -- nothing. The roof's eave over that strip is the residual (VIEWPOINT_DESIGN §3).
                local pu, pw = Int().toLocal(pose, ppx, ppy)
                local g = Int().geom and Int().geom(c.u.kind)
                local wallW = (g and g.halfWid) or 0
                local e = (math.abs(pw) >= wallW) and F.hitsAt(outBoxes, pu, pw, C.OUT_CLICK_PAD)[1] or nil
                if e then return lockerConts(b.obj, lockers)[e.key] end
            elseif #outBoxes > 0 then
                local base = tonumber(pose.z) or 0
                local function at(z)
                    return Int().toLocal(pose, IsoUtils.XToIso(player, sx * zoom, sy * zoom, base + z),
                                               IsoUtils.YToIso(player, sx * zoom, sy * zoom, base + z))
                end
                local u0, w0 = at(0)
                local u1, w1 = at(1)
                local k = F.hit(outBoxes, u0, w0, u1 - u0, w1 - w0, C.OUT_CLICK_PAD)
                if k then return lockerConts(b.obj, lockers)[k] end
            end
        end
    end
    return nil
end

function C.openAt(x, y)
    if not (C.enabled and C.LMB_OPENS) or not live("box") then return false end
    if ISMouseDrag and ISMouseDrag.dragging and #ISMouseDrag.dragging > 0 then return false end
    local p = getSpecificPlayer(0)
    if not p or p:isDead() or p:isAiming() then return false end
    local sc = UIManager and UIManager.getSpeedControls and UIManager.getSpeedControls()
    if sc and sc:getCurrentGameSpeed() == 0 then return false end
    local id = C.insideId(p)
    if id == nil then
        -- THE TOOLBOXES (owner, 2026-10-20): from the ground, a click on the drawn box opens it
        local ok, cont = pcall(C.outsideHit, p, 0, x, y)
        if ok and cont then return C.openContainer(cont) end
        return false
    end
    local c = carById(id)
    if not c then return false end
    local ok, h = pcall(C.hitAt, 0, x, y)
    if not (ok and h) then return false end
    -- THE PANEL: a left click flips the cabin lights (owner, 2026-10-12) -- only the lights; the fridge's
    -- switch stays on the panel's right-click menu
    if h.panel then
        if not live("panel") then return false end
        local pc = RR.CaboosePowerClient
        if pc and pc.toggle and pc.toggle(0, id, "lamps") then
            C.counts.lmbOpened = C.counts.lmbOpened + 1
            return true
        end
        return false
    end
    local cont = C.containerFor(id, c.u.kind, h.key)
    if not cont then return false end
    return C.openContainer(cont)
end
-- openContainer(cont): the loot window opened on `cont`, vanilla's doClick sequence and its open sound
function C.openContainer(cont)
    local panel = getPlayerLoot(0)
    if not panel then return false end
    -- vanilla's own sequence (ISObjectClickHandler.doClick); the button for it is selected when the
    -- panel lists it (RR_CarHold's onRefresh adds it from lootFor), else the container is set directly
    local button = nil
    for _, b in ipairs(panel.backpacks or {}) do if b.inventory == cont then button = b; break end end
    -- selectContainer plays the container's open sound itself; setNewContainer does not, so with the window
    -- already open the sound is asked for the way selectContainer asks (a closed window plays it on opening)
    if button then panel:selectContainer(button)
    else
        if panel.playContainerOpenCloseSounds and panel.inventoryPane and not panel.isCollapsed
           and panel.isReallyVisible and panel:isReallyVisible() then
            pcall(panel.playContainerOpenCloseSounds, panel, { inventory = cont })
        end
        panel:setNewContainer(cont)
    end
    panel:setVisible(true)
    panel.collapseCounter = 0
    if panel.isCollapsed then
        panel.isCollapsed = false
        panel:clearMaxDrawHeight()
        panel.collapseCounter = -30
    end
    C.counts.lmbOpened = C.counts.lmbOpened + 1
    return true
end

--------------------------------------------------------------------------
-- REST / SLEEP in place, and NOT MOVEABLE
--------------------------------------------------------------------------
local function ours(o) return o ~= nil and tagOf(o) ~= nil end
C.ours = ours

local function wrapVanilla()
    local M = ISWorldObjectContextMenu
    if M and not M.rrFixWrapped then
        M.rrFixWrapped = true
        local origRest = M.onRest
        M.onRest = function(bed, player)
            if C.refusedFrom(bed, getSpecificPlayer(player)) then
                C.counts.outsideRefused = (C.counts.outsideRefused or 0) + 1
                return
            end
            if C.enabled and ours(bed) then
                local p = getSpecificPlayer(player)
                if p then
                    C.counts.rests = C.counts.rests + 1
                    ISTimedActionQueue.add(ISRestAction:new(p, bed, true))
                end
                return
            end
            return origRest(bed, player)
        end
        local origConfirm = M.onConfirmSleep
        M.onConfirmSleep = function(this, button, player, bed)
            if C.refusedFrom(bed, getSpecificPlayer(player)) then
                M.sleepDialog = nil
                C.counts.outsideRefused = (C.counts.outsideRefused or 0) + 1
                return
            end
            if C.enabled and ours(bed) and button and button.internal == "YES" then
                M.sleepDialog = nil
                local p = getSpecificPlayer(player)
                if p then
                    C.counts.sleeps = C.counts.sleeps + 1
                    p:setVariable("ExerciseStarted", false)
                    p:setVariable("ExerciseEnded", true)
                    ISTimedActionQueue.clear(p)
                    M.onSleepWalkToComplete(player, bed)
                end
                return
            end
            return origConfirm(this, button, player, bed)
        end
    end
    -- E SAT HIM ON A CHAIR (owner, 2026-10-12: shutting the door from inside with E also sat him on the
    -- nearest chair). Vanilla's Interact key is Java's: IsoPlayer.doContext offers RestOnFurniture for a
    -- seat beside him -- our hidden chair -- and performContextualAction calls the Lua handler
    -- "SleepInBed" -> onRest, which the wrap above turns into an in-place rest. In a caboose E is ours
    -- (RR_CarInteriorClient.onE: the doors, the jump), so OUR pieces never take vanilla's E; sitting and
    -- sleeping stay on the right-click menu. Anybody else's furniture is vanilla's own.
    local H = ContextualActionHandlers
    if H and H.SleepInBed and not H.rrFixSitFiltered then
        H.rrFixSitFiltered = true
        local origSit = H.SleepInBed
        H.SleepInBed = function(action, playerObj, bed, a2, a3, a4)
            if C.enabled and C.E_SITS_OFF and ours(bed) then
                C.counts.eSitSkipped = C.counts.eSitSkipped + 1
                return
            end
            return origSit(action, playerObj, bed, a2, a3, a4)
        end
    end
    local P = ISMoveableSpriteProps
    if P and not P.rrFixWrapped then
        P.rrFixWrapped = true
        local origFrom = P.fromObject
        P.fromObject = function(o)
            if C.enabled and o and (tagOf(o) ~= nil or boxTagOf(o) ~= nil) then
                C.counts.notMoveable = C.counts.notMoveable + 1
                return P.new(nil)
            end
            return origFrom(o)
        end
    end
    -- a transfer to/from an anchor container must not walk him to its level-0 square
    if luautils and luautils.walkToContainer and not C.walkWrapped then
        C.walkWrapped = true
        local origWalk = luautils.walkToContainer
        luautils.walkToContainer = function(container, playerNum)
            if C.enabled and C.isOurs(container) then return true end
            return origWalk(container, playerNum)
        end
    end
    -- THE STOVE AND THE SINK: vanilla walks him adjacent to the object's level-0 square (into the wall, or
    -- off the car) before every fire / water action -- luautils.walkAdj (BBQ light / fuel / put out),
    -- luautils.walkAdjObject (drink / fill / wash / add fluid), ISCampingMenu.walkToCampfire (the loot
    -- window's fire buttons) and ISBBQMenu.onDisplayInfo. For OUR stove or tank, while he is aboard THAT
    -- caboose, the walk is skipped (keepActions honoured as vanilla does) and the action starts in place.
    -- Each wrap carries its own flag, so a table loaded after this file is wrapped on OnGameStart.
    if luautils and luautils.walkAdj and not C.walkAdjWrapped then
        C.walkAdjWrapped = true
        local orig = luautils.walkAdj
        luautils.walkAdj = function(playerObj, square, keepActions, excludeList)
            if C.enabled and C.mineSquare(square) then
                if not keepActions then ISTimedActionQueue.clear(playerObj) end
                C.counts.walksSkipped = C.counts.walksSkipped + 1
                return true
            end
            return orig(playerObj, square, keepActions, excludeList)
        end
    end
    if luautils and luautils.walkAdjObject and not C.walkObjWrapped then
        C.walkObjWrapped = true
        local orig = luautils.walkAdjObject
        luautils.walkAdjObject = function(playerObj, object, allowDiagonal, keepActions)
            if C.enabled and C.mine(object) then
                if not keepActions then ISTimedActionQueue.clear(playerObj) end
                C.counts.walksSkipped = C.counts.walksSkipped + 1
                return true
            end
            return orig(playerObj, object, allowDiagonal, keepActions)
        end
    end
    if ISCampingMenu and ISCampingMenu.walkToCampfire and not C.campWrapped then
        C.campWrapped = true
        local orig = ISCampingMenu.walkToCampfire
        ISCampingMenu.walkToCampfire = function(playerObj, square)
            if C.enabled and C.mineSquare(square) then
                C.counts.walksSkipped = C.counts.walksSkipped + 1
                return true
            end
            return orig(playerObj, square)
        end
    end
    if ISBBQMenu and ISBBQMenu.onDisplayInfo and not C.infoWrapped then
        C.infoWrapped = true
        local orig = ISBBQMenu.onDisplayInfo
        ISBBQMenu.onDisplayInfo = function(worldobjects, player, bbq)
            if C.enabled and C.mine(bbq) then
                local p = getSpecificPlayer(player)
                if p then
                    C.counts.walksSkipped = C.counts.walksSkipped + 1
                    ISTimedActionQueue.add(ISBBQInfoAction:new(p, bbq))
                end
                return
            end
            return orig(worldobjects, player, bbq)
        end
    end
    -- THE STOVE'S MENU THREW (owner's console, 2026-10-12): ISBBQMenu.lua:35 does
    -- `getTexture(bbq:getSpriteName()):splitIcon()` for the option's icon, and our tile
    -- rr_caboose_01_8 has no texture (the tiledef is never drawn), so getTexture is nil and the
    -- whole handler died -- no stove menu at all. ISWorldObjectContextMenuLogic calls this field
    -- BY NAME on every menu (LuaHelpers.callLuaClass), so the wrap reaches it: while it runs,
    -- getTexture answers our tile with vanilla's antique wood stove, the tile ours was cut from.
    if ISBBQMenu and ISBBQMenu.OnFillWorldObjectContextMenu and not C.bbqFillWrapped then
        C.bbqFillWrapped = true
        local orig = ISBBQMenu.OnFillWorldObjectContextMenu
        ISBBQMenu.OnFillWorldObjectContextMenu = function(player, context, worldobjects, test)
            local realGet = getTexture
            getTexture = function(name)
                if name == C.STOVE_SPRITE then return realGet(C.STOVE_ICON) end
                return realGet(name)
            end
            local ok, r = pcall(orig, player, context, worldobjects, test)
            getTexture = realGet
            if not ok then error(r) end
            return r
        end
    end
    -- THE TANK'S INFO WINDOW CLOSED AT ONCE (owner, 2026-10-12): ISFluidInfoUI:update and
    -- ISFluidTransferUI:validatePanel close an iso fluid panel when the player is more than
    -- ISFluidUtil.isoMaxPanelDist (2) tiles from the OWNER OBJECT's square -- and the tank's owner is
    -- the hidden anchor under the caboose's middle, 3-4 tiles from the sink. For OUR tank, while he is
    -- aboard that caboose, the range is lifted for the call (every other check of the panel runs).
    local function liftRange(owner, fn, ...)
        if not (C.enabled and C.mine(owner) and ISFluidUtil) then return fn(...) end
        local d = ISFluidUtil.isoMaxPanelDist
        ISFluidUtil.isoMaxPanelDist = 1e9
        local ok, r = pcall(fn, ...)
        ISFluidUtil.isoMaxPanelDist = d
        if not ok then error(r) end
        C.counts.panelsHeld = (C.counts.panelsHeld or 0) + 1
        return r
    end
    if ISFluidInfoUI and ISFluidInfoUI.update and not C.fluidInfoWrapped then
        C.fluidInfoWrapped = true
        local orig = ISFluidInfoUI.update
        ISFluidInfoUI.update = function(self, ...)
            return liftRange(self.owner, orig, self, ...)
        end
    end
    if ISFluidTransferUI and ISFluidTransferUI.validatePanel and not C.fluidTransferWrapped then
        C.fluidTransferWrapped = true
        local orig = ISFluidTransferUI.validatePanel
        ISFluidTransferUI.validatePanel = function(self, ...)
            local owner = nil
            pcall(function() owner = self.container and self.container:getOwner() end)
            return liftRange(owner, orig, self, ...)
        end
    end
end
C.E_SITS_OFF = true     -- false = vanilla's E sits him on our chair / bunk as on any other
C.STOVE_SPRITE = "rr_caboose_01_8"
C.STOVE_ICON = "appliances_cooking_01_16"

--------------------------------------------------------------------------
-- WHOSE IS IT: the car id an object of ours (the stove, the anchor) belongs to; mine(o) = it belongs to
-- the caboose the local player is aboard; mineSquare(sq) = such an object stands on that square
--------------------------------------------------------------------------
function C.ownerOf(o)
    if not o then return nil end
    local s = stoveTagOf(o)
    if s ~= nil then return s end
    return boxTagOf(o)
end
-- (inside its CABIN, not on its platform -- C.insideId; the stove's and the tank's menus go with it)
local function aboardId()
    return C.insideId()
end
function C.mine(o)
    local id = aboardId()
    if id == nil or o == nil then return false end
    local ok, own = pcall(C.ownerOf, o)
    return ok and own ~= nil and own == id
end
function C.mineSquare(sq)
    if aboardId() == nil or not sq then return false end
    local objs = sq:getObjects()
    for k = 0, objs:size() - 1 do
        if C.mine(objs:get(k)) then return true end
    end
    return false
end

--------------------------------------------------------------------------
-- FROM OUTSIDE THE CAR: the hidden stove and tank stand on level-0 squares under the car, and vanilla's
-- menus walk every object of a clicked square -- so a man on the ground beside her (or aboard another car)
-- must not be offered "Drink" from her tank or "Light fire" in her stove.
--   * the tank: OnPreFillWorldObjectContextMenu runs between vanilla's fetch and its menu entries; our
--     anchors that are not his are struck out of fetch.fluidcontainer and fetch.storeWater;
--   * the stove: vanilla's ISBBQMenu finds it itself, so its option is removed after it was added, by its
--     own label (bbq:getTileName()) -- our handler is registered on OnGameStart, after vanilla's.
--------------------------------------------------------------------------
local function strip(list)
    if type(list) ~= "table" then return 0 end
    local n, keep = 0, {}
    for _, o in ipairs(list) do
        if boxTagOf(o) ~= nil and not C.mine(o) then n = n + 1 else keep[#keep + 1] = o end
    end
    if n == 0 then return 0 end
    for k = #list, 1, -1 do list[k] = nil end
    for k, o in ipairs(keep) do list[k] = o end
    return n
end
-- stripTagged(list, key) -> how many objects carrying modData[key] were taken out of a fetch list
C.counts.blockersStruck = 0
function C.stripTagged(list, key)
    if type(list) ~= "table" then return 0 end
    local keep, n = {}, 0
    for _, o in ipairs(list) do
        local tagged = false
        pcall(function() tagged = o:hasModData() and o:getModData()[key] ~= nil end)
        if tagged then n = n + 1 else keep[#keep + 1] = o end
    end
    if n == 0 then return 0 end
    for k = #list, 1, -1 do list[k] = nil end
    for k, o in ipairs(keep) do list[k] = o end
    C.counts.blockersStruck = C.counts.blockersStruck + n
    return n
end
-- traceFluid(fetch, blockers): THE INSTRUMENT -- every object vanilla's fetch brought as a fluid container,
-- with its sprite, our tags and its index on its square (one line per real right-click that held one)
function C.traceFluid(fetch, blockers, ground)
    local rows = {}
    for _, lst in ipairs({ { "fluid", fetch.fluidcontainer }, { "store", fetch.storeWater } }) do
        if type(lst[2]) == "table" then
            for _, o in ipairs(lst[2]) do
                local s = lst[1] .. ":?"
                pcall(function()
                    local sq = o:getSquare()
                    local md = o:hasModData() and o:getModData() or {}
                    s = string.format("%s:%s@%s,%s idx %s box=%s wall=%s", lst[1], tostring(o:getSpriteName()),
                        sq and sq:getX() or "?", sq and sq:getY() or "?", sq and tostring(sq:getObjects():indexOf(o)) or "?",
                        tostring(md[F.BOX_TAG]), tostring(md.rrWall))
                end)
                rows[#rows + 1] = s
            end
        end
    end
    if #rows > 0 or (blockers or 0) > 0 then
        print(string.format("[Railroader] caboose fixtures: fluid fetch -- %s; parked-wall blockers struck %d; the ground's water struck %d",
            (#rows > 0) and table.concat(rows, " | ") or "none", blockers or 0, ground or 0))
    end
end
-- stripGround(list) -> how many objects that are NOT ours were taken out of a fetch list, asked only for a click
-- made from inside a caboose's cabin (run 4 #16): from there vanilla's fetch walks the level-0 squares under
-- the car and offered the puddles on the ballast (store:blends_natural / blends_street) beside our tank
C.counts.groundStruck = 0
function C.stripGround(list)
    if type(list) ~= "table" then return 0 end
    local keep, n = {}, 0
    for _, o in ipairs(list) do
        -- ours stays, and so does a thing lying ON the floor (a bottle put down there is a world item)
        local item = false
        pcall(function() item = instanceof(o, "IsoWorldInventoryObject") == true end)
        if boxTagOf(o) ~= nil or item then keep[#keep + 1] = o else n = n + 1 end
    end
    if n == 0 then return 0 end
    for k = #list, 1, -1 do list[k] = nil end
    for k, o in ipairs(keep) do list[k] = o end
    C.counts.groundStruck = C.counts.groundStruck + n
    return n
end
-- unStoreWater(list) -> how many of our anchors were taken out of vanilla's storeWater list
C.counts.unstored = 0
function C.unStoreWater(list)
    if type(list) ~= "table" then return 0 end
    local keep, n = {}, 0
    for _, o in ipairs(list) do
        if boxTagOf(o) ~= nil then n = n + 1 else keep[#keep + 1] = o end
    end
    if n == 0 then return 0 end
    for k = #list, 1, -1 do list[k] = nil end
    for k, o in ipairs(keep) do list[k] = o end
    C.counts.unstored = C.counts.unstored + n
    return n
end
-- dedupe(list) -> how many dropped: ONE entry per anchor tag in a fetch list -- the live one first (a second
-- object of the same tank, e.g. a stale handle beside the one vanilla picked, made a second menu entry)
C.counts.dupesDropped = 0
function C.dedupe(list)
    if type(list) ~= "table" then return 0 end
    local best, order, keep = {}, {}, {}
    for i, o in ipairs(list) do
        local bt = boxTagOf(o)
        if bt == nil then keep[#keep + 1] = { i = i, o = o }
        else
            local b = best[bt]
            if not b then best[bt] = { i = i, o = o }; order[#order + 1] = bt
            elseif not alive(b.o) and alive(o) then best[bt] = { i = i, o = o } end
        end
    end
    local n = 0
    for _, o in ipairs(list) do if boxTagOf(o) ~= nil then n = n + 1 end end
    n = n - #order
    if n <= 0 then return 0 end
    for _, bt in ipairs(order) do keep[#keep + 1] = best[bt] end
    table.sort(keep, function(a, c) return a.i < c.i end)
    for k = #list, 1, -1 do list[k] = nil end
    for k, e in ipairs(keep) do list[k] = e.o end
    C.counts.dupesDropped = C.counts.dupesDropped + n
    return n
end
function C.onPreFill(player, context, worldobjects, test)
    if not C.enabled or not live("box") then return end
    local fetch = ISWorldObjectContextMenu.fetchVars
    if not fetch then return end
    -- THE INSTRUMENT (9a, owner 2026-10-15: on a server, outside the car, the menu offered TWO "Water
    -- (Water tank)"): what vanilla's fetch brought of ours, and what was struck -- one line per click
    local seen, ids, distinct, objSeen = 0, {}, 0, {}
    for _, lst in ipairs({ fetch.fluidcontainer, fetch.storeWater }) do
        if type(lst) == "table" then
            for _, o in ipairs(lst) do
                local bt = boxTagOf(o)
                if bt ~= nil then
                    seen = seen + 1
                    if not objSeen[o] then objSeen[o] = true; distinct = distinct + 1 end
                    local sq = o.getSquare and o:getSquare()
                    ids[#ids + 1] = string.format("car %s at %s,%s obj %s alive=%s known=%s", tostring(bt),
                        sq and tostring(sq:getX()) or "?", sq and tostring(sq:getY()) or "?", tostring(o),
                        tostring(alive(o)), tostring(C.box[bt] and C.box[bt].obj == o))
                end
            end
        end
    end
    local n = strip(fetch.fluidcontainer) + strip(fetch.storeWater)
    C.counts.outsideHidden = C.counts.outsideHidden + n
    local dupes = C.dedupe(fetch.fluidcontainer) + C.dedupe(fetch.storeWater)
    -- THE TANK WAS OFFERED TWICE (9a, owner 2026-10-15; in the log the SAME object, once per list): our
    -- anchor carries a FluidContainer component AND has fluid, so vanilla's fetch puts it into BOTH
    -- fetch.fluidcontainer and fetch.storeWater, and the menu built a "Water (...)" entry from each. The
    -- fluid-container menu already offers drink / fill / wash (doFluidContainerMenu), so our anchor is
    -- taken OUT of storeWater -- one entry, nothing lost.
    local unstored = C.unStoreWater(fetch.storeWater)
    -- THE SECOND "Water (Water tank)" WAS A PARKED-WALL BLOCKER (owner 2026-10-15, the menu's own icon:
    -- signs_one-off_09_72): a blocker carrying a FluidContainer -- how it got one is being chased
    -- (RR_ParkedWall says so when it sees one). A blocker never holds water legitimately: out of both lists.
    local blockers = C.stripTagged(fetch.fluidcontainer, "rrWall") + C.stripTagged(fetch.storeWater, "rrWall")
    -- run 4 #16: from a caboose's cabin the ground's water (a puddle on the ballast under her) is not offered
    local ground = 0
    if not test and C.insideId(getSpecificPlayer(player)) ~= nil then
        ground = C.stripGround(fetch.storeWater) + C.stripGround(fetch.fluidcontainer)
    end
    -- the instrument: one line per click made from a cabin or holding something of ours (it printed on EVERY
    -- right-click with a puddle in reach -- 248 lines of "store:blends_street" in one session)
    if not test and (seen > 0 or blockers > 0 or ground > 0 or C.insideId(getSpecificPlayer(player)) ~= nil) then
        C.traceFluid(fetch, blockers, ground)
    end
    if seen > 0 and not test then
        -- `seen` counts list ENTRIES: our anchor stands in BOTH vanilla lists, so 2 entries of one object is the
        -- normal case and the menu shows ONE (taken out of storeWater); `objects` is the number that matters
        print(string.format("[Railroader] caboose fixtures: menu fetch held %d tank entr(ies) of ours = %d object(s) [%s]; struck %d; duplicates dropped %d; taken out of storeWater %d; inside cabin of: %s",
            seen, distinct, table.concat(ids, "; "), n, dupes, unstored, tostring(C.insideId())))
    end
end
-- THE TANK'S ICON (owner, 2026-10-12): vanilla's fluid-container entry takes its icon from the object's
-- own sprite (ISWorldObjectContextMenuLogic.doFluidContainerMenu: Texture.trygetTexture(spriteName)
-- :splitIcon()) -- and the anchor's sprite is a bare rail tile. The entry is found by the name vanilla gave
-- it (getFluidUiName) and handed our own steel water tank icon (tools/make_tank_icon.py -- the rain
-- barrel read as wood, owner 2026-10-12). Knob C.TANK_ICON: a texture path or an item icon ("Item_...")
-- used as it is, a TILE name cut to its icon; nil = vanilla's.
C.TANK_ICON = "media/textures/Item_RR_WaterTank.png"   -- ours, tools/make_tank_icon.py
function C.tankIcon(context, o)
    if not C.TANK_ICON then return false end
    local name
    pcall(function() name = o:getFluidUiName() end)
    local opt = name and context:getOptionFromName(name)
    if not opt then return false end
    -- an ITEM icon ("Item_...") is used as it is; a TILE name is cut to its icon, as vanilla does
    local ok, tex = pcall(function()
        local t = getTexture(C.TANK_ICON)
        if C.TANK_ICON:sub(1, 5) == "Item_" or C.TANK_ICON:find(".png", 1, true) then return t end
        return t:splitIcon()
    end)
    if ok and tex then opt.iconTexture = tex; return true end
    return false
end

-- a piece's own options (sit, rest, sleep...) reached from OUTSIDE its cabin: vanilla's fetch walks every
-- object of a clicked ground square, so a click near the car from the platform can still find a hidden
-- chair there without our ray. Every option whose target or argument is such a piece is removed.
-- an option argument may be a function, a Lua table, a boolean (a corpse's menu: onWalkTo and
-- friends, owner 2026-10-15) -- indexing those throws inside tagOf's pcall and Kahlua prints every
-- caught exception. Only a Java object (userdata) or a table carrying getModData is asked.
-- ...and not EVERY Java object either (testbed 2026-10-15, a right-click in the caboose: "Object tried to
-- call nil in pcall" from tagOf -- an option argument was a Java object with no getModData). A piece of
-- ours is an IsoObject; nothing else is asked.
local function taggable(v)
    local t = type(v)
    if t == "userdata" then
        local ok, isObj = pcall(instanceof, v, "IsoObject")
        return ok and isObj == true
    end
    return t == "table" and type(v.getModData) == "function"
end
C.taggable = taggable

function C.stripPieceOptions(context, player)
    if not (C.enabled and C.INSIDE_ONLY and context and type(context.options) == "table") then return 0 end
    local p = getSpecificPlayer(player)
    local names = {}
    for _, opt in pairs(context.options) do
        if type(opt) == "table" and opt.name then
            for _, v in ipairs({ opt.target, opt.param1, opt.param2, opt.param3, opt.param4 }) do
                if taggable(v) and tagOf(v) ~= nil and C.refusedFrom(v, p) then
                    names[#names + 1] = opt.name
                    break
                end
            end
        end
    end
    for _, n in ipairs(names) do context:removeOptionByName(n) end
    C.counts.outsideHidden = C.counts.outsideHidden + #names
    return #names
end

function C.onFill(player, context, worldobjects, test)
    if not C.enabled or not live("box") or test or not context or type(worldobjects) ~= "table" then return end
    if C.panelHit ~= nil and live("panel") and RR.CaboosePowerClient and RR.CaboosePowerClient.addMenu then
        pcall(RR.CaboosePowerClient.addMenu, context, player, C.panelHit)
    end
    C.stripPieceOptions(context, player)
    local seen = {}
    for _, w in ipairs(worldobjects) do
        local sq = w.getSquare and w:getSquare()
        if sq and not seen[sq] then
            seen[sq] = true
            local objs = sq:getObjects()
            for k = 0, objs:size() - 1 do
                local o = objs:get(k)
                if stoveTagOf(o) ~= nil and not C.mine(o) then
                    local name
                    pcall(function() name = o:getTileName() end)
                    if name and context:getOptionFromName(name) then
                        context:removeOptionByName(name)
                        C.counts.outsideHidden = C.counts.outsideHidden + 1
                    end
                elseif boxTagOf(o) ~= nil and C.mine(o) then
                    C.tankIcon(context, o)
                end
            end
        end
    end
end
C.wrapVanilla = wrapVanilla
wrapVanilla()
Events.OnGameStart.Add(wrapVanilla)
Events.OnPreFillWorldObjectContextMenu.Add(function(...) C.onPreFill(...) end)
Events.OnGameStart.Add(function()
    if C.fillAdded then return end
    C.fillAdded = true
    Events.OnFillWorldObjectContextMenu.Add(function(...) C.onFill(...) end)
end)

--------------------------------------------------------------------------
-- SITTING ON OUR PIECE (asked by RR_CarInteriorClient.walkEnd every tick).
-- Vanilla's sit puts him ONCE, on entering the state, at the object's square centre + its adjacent
-- offset (SeatingManager.getAdjacentPosition) -- standing in front of the seat -- and the sit-down
-- animation's ROOT MOTION then carries him onto it. Our drawn chair is anywhere inside that square, so
-- the whole thing is SHIFTED once, by (the piece's drawn point - the square's centre), on the first
-- sitting tick; after that his position is the animation's and nobody else's. (The first cut pinned him
-- to "drawn point + vanilla's offset" every tick, which held him at the START of the sit-down -- beside
-- the chair: owner, in game 2026-10-10.) The height is the tile's seating data (our tiles, floor
-- included) -- the renderer reads it off the object's square, not his z -- so his z stays on the floor.
-- sitPoint(p, cur, pose) -> x, y while he sits on one of THIS car's pieces (the zone walk leaves him
-- alone), else nil.
--------------------------------------------------------------------------
C.sitOff = nil        -- { obj } once the shift has been applied for this sitting
C.counts.sitPins = 0
function C.sitPoint(p, cur, pose)
    if not (C.enabled and p and cur and pose) then C.sitOff = nil; return nil end
    local sitting, obj = false, nil
    pcall(function() sitting = p:isSittingOnFurniture(); obj = p:getSitOnFurnitureObject() end)
    local tag = sitting and obj and tagOf(obj) or nil
    local carId, key = F.parseTag(tag)
    if not (tag and carId == cur.id) then C.sitOff = nil; return nil end
    local fx
    for _, f in ipairs(F.fixtures(cur.kind or "") or {}) do if f.key == key then fx = f end end
    local sq = obj:getSquare()
    if not (fx and sq) then return nil end
    if not (C.sitOff and C.sitOff.obj == obj) then
        local x, y = Int().toWorld(pose, fx.u or 0, fx.w or 0)
        C.sitOff = { obj = obj }
        C.counts.sitPins = C.counts.sitPins + 1
        return p:getX() + (x - (sq:getX() + 0.5)), p:getY() + (y - (sq:getY() + 0.5))
    end
    return p:getX(), p:getY()
end

--------------------------------------------------------------------------
-- report
--------------------------------------------------------------------------
function C.report()
    print(string.format("[Railroader] caboose fixtures: enabled=%s %s  laid %d lifted %d adopted %d orphans %d spike-leftovers %d"
        .. "  menu hits %d fallback %d  rest %d sleep %d  not-moveable %d  anchors built %d moved %d"
        .. "  tanks added %d  stoves built %d moved %d  walks skipped %d  hidden from outside %d"
        .. "  waited on unloaded ground %d  re-found after a reload %d  E-sits refused %d  refused from outside the cabin %d",
        tostring(C.enabled), mpClient() and "(MULTIPLAYER: the server's objects, found and hidden; live " ..
            (C.MP_LIVE.box and "box " or "") .. (C.MP_LIVE.pieces and "pieces " or "") ..
            (C.MP_LIVE.panel and "panel " or "") .. (C.MP_LIVE.stove and "stove" or "") .. ")"
            or (blocked() and "(STANDING DOWN: connected client / MP guard)" or ""),
        C.counts.laid, C.counts.lifted, C.counts.adopted, C.counts.orphans, C.counts.spike,
        C.counts.menuHits, C.counts.fallback, C.counts.rests, C.counts.sleeps, C.counts.notMoveable,
        C.counts.boxBuilt, C.counts.boxMoved, C.counts.tanks, C.counts.stoveBuilt, C.counts.stoveMoved,
        C.counts.walksSkipped, C.counts.outsideHidden, C.counts.waits, C.counts.refound, C.counts.eSitSkipped,
        C.counts.outsideRefused or 0))
    print(string.format("  clicks answered from a 3D renderer's pick (plan point, F.hitsAt): %d", C.counts.planClicks or 0))
    print(string.format("  clicks answered from a 3D renderer's crosshair (plan ray, F.hitsAlong): %d; on a 3D screen with neither (answered nothing): %d",
          C.counts.aimClicks or 0, C.counts.blindClicks or 0))
    -- Drew's report (2026-10-26): a follower whose car is further than EDGE_R from the player is kept
    -- EDGE_R from him toward the car, never out of the window -- RR_Hold.followTile
    print(string.format("  followers kept with the player, their car far (RR_Hold.followTile, EDGE_R %s): %d move(s)",
        tostring(RR.Hold and RR.Hold.C.EDGE_R), C.counts.edges or 0))
    -- phase 9-0: which seating data THIS process holds (compare with the server's /rrdump line)
    -- run 4 #16 / #22: the sink's tank and the click instrument
    print(string.format("  the sink's tank (run 4 #16): fluid windows kept open %d; anchor re-found on a click %d, found WITHOUT its tank %d (re-sync asked %d; server's list agreed %d, MISMATCH %d); the ground's water struck from the cabin %d; clicks %s piece MISSING on a standing car %d",
        C.counts.panelsHeld or 0, C.counts.tankRefound or 0, C.counts.tankMissing or 0, C.counts.tankAsked or 0,
        C.counts.tankIndexSame or 0, C.counts.tankIndexDiff or 0, C.counts.groundStruck or 0,
        "--", C.counts.pieceMissing or 0))
    if RR.SeatingProbe then print("  " .. RR.SeatingProbe.line()) end
    -- 9a: every anchor of ours this client can see round the player -- duplicates show here
    pcall(function()
        local p = getPlayer()
        local px, py, pz = math.floor(p:getX()), math.floor(p:getY()), math.floor(p:getZ())
        local found = {}
        for dx = -40, 40 do
            for dy = -40, 40 do
                local sq = squareAt(px + dx, py + dy, pz)
                if sq then
                    local objs = sq:getObjects()
                    for k = 0, objs:size() - 1 do
                        local o = objs:get(k)
                        local bt = boxTagOf(o)
                        if bt ~= nil then
                            local dr = true
                            pcall(function() dr = o:getDoRender() end)
                            found[#found + 1] = string.format("car %s at %d,%d,%d idx %d drawn=%s known=%s", tostring(bt),
                                sq:getX(), sq:getY(), sq:getZ(), k, tostring(dr), tostring(C.box[bt] and C.box[bt].obj == o))
                        end
                    end
                end
            end
        end
        print("  anchors seen within 40 tiles: " .. (#found > 0 and table.concat(found, " | ") or "none"))
    end)
    local now = getTimestampMs() / 1000
    local l = C.win.last
    print(l and string.format("  cost over the last %.0f s: anchor moves %.1f/s, tick %.2f ms/s (%.3f ms per tick)",
        l.secs, l.moves, l.ms, l.perTick) or "  cost: no window measured yet")
    if l then
        print(string.format("  of which the STOVE: %.1f moves/s, %.2f ms/s in Remove+Add (each restarts its fire sound)",
            l.stoveMoves or 0, l.stoveMs or 0))
    end
    for _, c in ipairs(C.cabooses(cars)) do
        local id = c.u.id
        local n = 0
        for _, h in pairs(C.have) do if h.car == id then n = n + 1 end end
        local b = C.box[id]
        local items = {}
        if b and b.obj then
            for k = 1, b.obj:getContainerCount() do
                local cont = b.obj:getContainerByIndex(k - 1)
                items[#items + 1] = string.format("%s %d/%d", tostring(cont:getType()),
                    cont:getItems():size(), cont:getCapacity())
            end
        end
        local rest = C.restAt[id]
        print(string.format("  caboose %s: %s, pieces laid %d  anchor %s  [%s]", tostring(id),
            rest and string.format("standing %.1f s", now - rest) or "ROLLING",
            n, b and string.format("at %d,%d,%d drawn=%s", b.x, b.y, b.z, tostring(b.obj:getDoRender())) or "none",
            table.concat(items, ", ")))
        local tank = "no anchor"
        if b and b.obj then
            local okT, line = pcall(function()
                local f = b.obj:getFluidContainer()
                if not f then return "MISSING" end
                local pf = f:getPrimaryFluid()
                return string.format("%.1f / %.0f L %s", f:getAmount(), f:getCapacity(),
                    pf and tostring(pf:getFluidTypeString()) or "(empty)")
            end)
            tank = okT and line or "unreadable"
        end
        local s = C.stove[id]
        local stove = "none"
        if s and s.obj then
            local okS, line = pcall(function()
                local cont = s.obj:getContainer()
                return string.format("at %d,%d,%d lit=%s fuel %d min  [%d items]  drawn=%s", s.x, s.y, s.z,
                    tostring(s.obj:isLit()), s.obj:getFuelAmount(), cont and cont:getItems():size() or -1,
                    tostring(s.obj:getDoRender()))
            end)
            stove = okS and line or "unreadable"
        end
        print(string.format("    tank: %s   stove: %s", tank, stove))
        if mpClient() then
            -- 9d: what the server says of the fire (cb.t) and what this client draws for it
            local unit
            for _, c in ipairs(C.cabooses(cars)) do if c.u.id == id then unit = c.u end end
            local f = C.fires[id]
            print(string.format("    fire (9d): server says %s; virtual here: light %s, sound %s",
                (unit and C.fireRadiusOf(unit)) and ("burning, radius " .. tostring(C.fireRadiusOf(unit))) or "cold",
                (f and f.ls) and string.format("at %d,%d r%d", f.lx, f.ly, f.lr) or "none",
                (f and f.h) and "playing" or "none"))
        end
        for tag, h in pairs(C.have) do
            if h.car == id then
                print(string.format("    %-14s %-32s at %d,%d,%d drawn=%s", tag, tostring(h.sprite), h.x, h.y, h.z,
                    tostring(h.obj and h.obj:getDoRender())))
            end
        end
    end
end

Events.OnTick.Add(function()
    if not C.enabled then return end
    -- no caboose near any player (RR_Near, 2026-11-04): its followers stand in unloaded ground and
    -- its pieces have nobody to serve; the fallback menu (a right-click of this frame) still runs
    local N = RR.Near
    if not (N and N.idle()) then C.tick() end
    fallbackTick()
end)
Events.OnRightMouseUp.Add(onRightMouseUp)
Events.OnMouseUp.Add(function(x, y) pcall(C.openAt, x, y) end)
if RR and RR.EventGate then RR.EventGate.onSquare("CabooseFix", C.onLoadSquare, { modOnly = true }) else Events.LoadGridsquare.Add(C.onLoadSquare) end
Events.OnObjectAdded.Add(C.onObjectAdded)

print("[Railroader] RR_CabooseFixClient loaded (the caboose's furniture: bunk, chairs, cabinets, fridge, stove, sink -- singleplayer)")
