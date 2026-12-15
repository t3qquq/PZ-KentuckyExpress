--***********************************************************************
-- Railroader / RR_Cuts  --  a CUT: cars left standing with no locomotive (SINGLEPLAYER)
--
-- Task 3.B-2 part 2, step 3, SUB-STEP 3a (2026-09-18): the cut as an entity, console only.
-- The design and the owner's six decisions are docs/ROLLING_STOCK_DESIGN.md part IX; what 3a
-- is and is not is ROADMAP's "3.B-2 PART 2 -- ORDER", item 3.
--
-- WHAT A CUT IS. An ordered list of 1..N cars with no locomotive, standing on the rails where
-- it was uncoupled. It is a RECORD shaped like a train's -- `units`, `route`, `distance`, unit i
-- at `distance - offset_i` (RR_Consist's one idea) -- with its FIRST CAR as unit 1 at offset 0.
-- Because it has that shape, the things that already know how to pose, wall and clamp the cars
-- of a train do the same for a cut, and none of them has a second copy for it:
--   * RR_Cars.update poses every unit rigidly (RR_Cars.firstCar = 1 for a cut), writes each
--     car's `u.rigid` -- the PHYSICAL pose RR_Body.trainPose answers -- and pins alpha;
--   * RR_Collider.update clamps anybody out of its bodies (RR_Body.trainEject);
--   * RR_ParkedWall.update lays the vehicle wall round every car (unit 1 by the car rule).
-- THE TICK IS EXACTLY THOSE THREE CALLS PLUS THE PAUSED ALPHA PIN -- rigid pose, wall, clamp,
-- anti-cull. No crush and no obstacle sweep: a cut does not move.
--
-- ITS ROUTE IS BUILT FROM A WORLD POINT, NEVER FROM A MILEAGE. The anchor is the rail point
-- under the first car and the heading of the train's route there; the route is rebuilt from it
-- by RR_TrackGraph.anchorRoute -- the same function RR_TrainEntity.reanchor calls, not a second
-- locator -- on the split and on every load. Defects (T) (a server start moved the locomotive
-- ten thousand tiles because a saved mileage has no direction) and (AB) (two processes number
-- the same rails from different origins) are why. Only a route with NO switch graph (the demo
-- route) keeps its saved distance: there the base route is always built forwards and the
-- mileage is portable, which is RR_TrainEntity.reanchor's own rule.
--
-- ONE OWNER PER CAR. A car belongs to a train or to a cut, never both, and the hand-over in
-- split() is one Lua call: the train's list is replaced by the front, the cut's units are NEW
-- tables (RR_Coupling.splitAt copies them), so nothing left in the train can go on writing a car
-- that has left it. `rrCarOf` on each car and on its trucks and couplers is re-tagged to the
-- cut in the same call. On load RR_Cars.onAdopt refuses to hand a train a car the registry
-- gives to a cut.
--
-- SAVE. Three pieces, all written in split() and never per tick:
--   * `rrConsist` on the FIRST car's animal, by the same codec a train uses (RR_Consist.encode;
--     nil for a cut of one, exactly as for a bare locomotive);
--   * `rrCarOf` on every car of the cut = the cut's id (its first car's animal id);
--   * the registry, `RR_World.rrCuts` (global ModData, the channel the depot flag and the switch
--     states use): the cut's car ids and kinds, its anchor, the tile it was last known on, the
--     route it stands on, and whether it is derailed.
-- THE REGISTRY IS WHAT MAKES AN UNLOADED CUT "WAITING" RATHER THAN "LOST" (the cab locker's
-- lesson, Task 1.Q): a cut is adopted when its first car's chunk streams in, and until then its
-- cars carry an `rrCarOf` naming a record nobody has adopted, which RR_Cars.sweepOrphans leaves
-- alone. A car state that is its own -- condition, wreck -- stays on the car's animal as always.
--
-- MULTIPLAYER (step 4d, 2026-09-23): THE SERVER OWNS THE CUTS. Every singleplayer entry point of this
-- file (split, meet, reacquire, delete, the tick) stands down on a connected client; RR_ServerTrain
-- keeps the server's cuts in the same shape, the same save keys and the same registry, and tells
-- each client about the ones near it on its own channel (`cut` / `cutgone`). What this file adds for
-- a connected client is the RECEIVING half: applyRemote / dropRemote build and drop a `remote`
-- record, and the parts stash carries a car's trucks across the hand-over (see "REMOTE CUTS").
--
-- THE GAME ACTION ON TOP OF split() IS SUB-STEP 3b (2026-09-18): "Uncouple" at the joint,
-- client/RR_Uncouple (menu, the one refusal state) + TimedActions/RR_UncoupleAction (one bar,
-- one halo), refusals in RR_Coupling.uncoupleRefusal. split() keeps its own refusals as the last
-- word (moving, a wreck, a car not streamed in) -- the action asks the rule first and split second.
--
-- COUPLING ON CONTACT IS SUB-STEP 3c (2026-09-18): Cuts.meet, called from RR_TrainEntity's
-- driving tick, finds the cut her tail (or nose) reaches along her own route and either takes it
-- on (merge -- the mirror of split's hand-over), or stops her at the coupler as at a buffer (3f,
-- no licence), or hands her the existing HARD rule at 8 m/s and over, the cut's struck car
-- derailing into it. Until 3c a train reversing into a cut passed through it: its wall blockers
-- carry no solidity flag and the obstacle sweep reads them as nothing, which is still true and is
-- why the contact is a 1D test of its own rather than the sweep.
--
-- SUB-STEPS 3d + 3g (2026-09-18): her tail OR her nose, the cut's first car OR its last -- all
-- four couple. The train's list is in ROUTE ORDER with her wherever she stands (the owner's
-- choice), so cars taken at her nose come first at negative offsets; a cut taken the other way
-- round goes on in the other order, each car turned end for end (`f`, kept in the codec). And
-- split() uncouples at her nose too: the part without her is the cut (RR_Coupling.cutSide).
--
-- SUB-STEP 3f (2026-09-18): a wreck refuses nothing in split() -- the cut is born derailed when it
-- carries one -- and a derailed cut is lifted by rerail() (console, and the -debug right-click).
-- NOT YET, AND WHERE IT IS: uncoupling a joint INSIDE a standing cut, and a cut's car
-- in the repair/inspect menu (RR_DieselFluidBridge walks trains only).
--
-- Console:  RR.Cuts.split([j])   RR.Cuts.report()   RR.Cuts.delete(id)
--***********************************************************************

print("[Railroader] RR_Cuts.lua: loading...")
require("Railroader/RR_Consist")
require("Railroader/RR_Coupling")
require("Railroader/RR_Spline")
require("Railroader/RR_Body")
require("Railroader/RR_TrackGraph")

RR = RR or {}
local Cuts = {}

Cuts.active  = {}      -- the standing cuts this session poses
Cuts.adopted = {}      -- session set: cut id -> true (dedupes re-adoption, and tells the orphan
                       -- sweep that this cut has been seen and has taken the cars it wanted)
Cuts.enabled = true
Cuts.V_SPLIT = 0.05    -- m/s: the train must be standing to be uncoupled
Cuts.MD_TAG  = "RR_World"
Cuts.REG_KEY = "rrCuts"

local function say(fmt, ...)
    if select("#", ...) > 0 then print("[RR.Cuts] " .. string.format(fmt, ...))
    else print("[RR.Cuts] " .. tostring(fmt)) end
end

local function blocked()
    if RR.MPClient then return true end
    if RR.MP and RR.MP.blocked and RR.MP.blocked() then return true end
    return false
end

--------------------------------------------------------------------------
-- The registry.
--------------------------------------------------------------------------
local function registry()
    local wd = nil
    pcall(function() wd = ModData.getOrCreate(Cuts.MD_TAG) end)
    if not wd then return nil end
    if type(wd[Cuts.REG_KEY]) ~= "table" then wd[Cuts.REG_KEY] = {} end
    return wd[Cuts.REG_KEY]
end
Cuts.registry = registry

-- (4a-0: WHAT a row holds, and its key, are RR_Coupling's -- writeCutRow / readCutRow /
-- clearCutRow / cutRowKey -- so the server's registry is the same rows; FETCHING the registry is
-- an engine call and stays here)
local function regKey(id) return RR.Coupling.cutRowKey(id) end

-- The net's switch list goes with the row so it remembers which points the cut holds: a WAITING
-- cut holds them through its row (RR_Coupling.switchLockedBy's `rows`, 2026-09-25).
local function switchesOf(c)
    local TG = RR.TrackGraph
    if not (TG and TG.switches and c and c.baseId) then return nil end
    local ok, list = pcall(TG.switches, c.baseId)
    return ok and list or nil
end

local function writeEntry(c)
    local reg = registry()
    if not reg then return end
    RR.Coupling.writeCutRow(reg, c, switchesOf(c))
end

local function dropEntry(id)
    local reg = registry()
    if reg then RR.Coupling.clearCutRow(reg, id) end
end

-- ownerOf(carId) -> the id of the cut that owns this car, or nil. The live records first, then
-- the registry (a cut whose chunk has not streamed in still owns its cars).
function Cuts.ownerOf(carId)
    if carId == nil then return nil end
    for _, c in ipairs(Cuts.active) do
        for _, u in ipairs(c.units) do
            if u.id == carId then return c.id end
        end
    end
    local reg = registry()
    if reg then
        for _, e in pairs(reg) do
            if type(e) == "table" and e.ids then
                for _, id in ipairs(e.ids) do
                    if id == carId then return e.id end
                end
            end
        end
    end
    return nil
end

--------------------------------------------------------------------------
-- The anchor, and the route rebuilt from it.
--------------------------------------------------------------------------
-- anchorAt(c, d): the rail point at the cut's first car -- the CENTRELINE, no calibration
-- offset (that is a render nudge, not a place) -- and the direction the route increases there.
local function anchorAt(c, d)
    local p = RR.Spline.sample(c.route, d)
    local dx, dy = p.dirX, p.dirY
    if not dx then
        local b = RR.Spline.bodyPose(c.route, d, 1)
        dx, dy = b.dirX, b.dirY
    end
    return { x = p.x + (c.ox or 0), y = p.y + (c.oy or 0), z = (p.z or 0) + (c.oz or 0),
             dirX = dx or 1, dirY = dy or 0 }
end

-- routeFromAnchor(c) -> true when the route was rebuilt from the world point. RR_TrackGraph
-- .anchorRoute is the one locator (RR_TrainEntity.reanchor calls it too).
--
-- A STANDING CUT NEVER MOVES EITHER (Task 3.E §3.3/§3.5, the same two guards as RR_TrainEntity's
-- reanchor): with no registered rail within OFF_GRAPH_TOL of its anchor -- a track mod removed,
-- or not registered yet -- it is STRANDED on a straight stub through its own anchor instead of
-- being carried to the nearest rail of ours; and a stranded cut takes a rebuilt route only when
-- it passes under the anchor. Every graph change re-tries a stranded cut (onGraphChange, below).
local function strandCut(c, dOff)
    local back = 0
    for _, u in ipairs(c.units or {}) do
        local o = tonumber(u.offset) or 0
        if o > back then back = o end
    end
    local a = c.anchor
    local route, sHere = RR.TrackExt.stub(a.x - (c.ox or 0), a.y - (c.oy or 0), 0, a.dirX or 1, a.dirY or 0,
                                          back + 15, 15)
    if not c.stranded then
        print(string.format("[Railroader] cuts: cut %s STRANDED at (%.1f, %.1f): no registered rail within %.1f tiles (nearest %.1f) -- it stays where it is",
              tostring(c.id), a.x, a.y, RR.TrackExt.C.OFF_GRAPH_TOL, tonumber(dOff) or -1))
    end
    c.route, c.distance, c.stranded = route, sHere, true
    c.routeStateKey = RR.TrackGraph.stateKey(c.baseId)
end

local function routeFromAnchor(c)
    local a = c.anchor
    if not (a and c.baseId and RR.TrackGraph and RR.TrackGraph.anchorRoute) then return false end
    local TE = RR.TrackExt
    local maxOff = TE and (c.derailed and TE.C.OFF_GRAPH_WRECK or TE.C.OFF_GRAPH_TOL) or nil
    local route, sHere, key = RR.TrackGraph.anchorRoute(c.baseId, a.x - (c.ox or 0), a.y - (c.oy or 0),
                                                        a.dirX, a.dirY, maxOff)
    if not route then
        if sHere == "offgraph" and TE then strandCut(c, key); return true end
        return false
    end
    if c.stranded and c.route and c.route.stub and TE and not TE.under(c.route, c.distance, route, sHere) then
        c.routeStateKey = key
        return true
    end
    c.route, c.distance, c.routeStateKey = route, sHere, key
    if c.stranded then
        c.stranded = nil
        print("[Railroader] cuts: cut " .. tostring(c.id) .. " back on registered track")
    end
    return true
end
Cuts.routeFromAnchor = routeFromAnchor

-- onGraphChange(): a mod's track was registered, replaced or withdrawn -- every STRANDED cut asks
-- again. A cut on rails keeps the route it has: it is standing, and that route is still exactly
-- where its cars are.
function Cuts.onGraphChange()
    for _, c in ipairs(Cuts.active or {}) do
        if c.stranded then pcall(routeFromAnchor, c) end
    end
end
if RR.TrackReg and RR.TrackReg.onChange then RR.TrackReg.onChange(function() Cuts.onGraphChange() end) end

local function persistCut(c)
    if RR.Cars and RR.Cars.persist then RR.Cars.persist(c) end   -- rrConsist on the first car
    writeEntry(c)
end
Cuts.persist = persistCut

--------------------------------------------------------------------------
-- rerail([id | cut]) -> the number of cars lifted (sub-step 3f)
--
-- Lift a derailed cut back onto the rails: every car of it off the rails goes back to its rigid
-- pose, and the cut stops being derailed, in the registry too. `id` is the cut's id; nothing
-- means the nearest derailed cut to the player. This is the DEBUG lift (the console, and the
-- right-click entry under -debug through RR_RerailMenu): no repair, no procedure -- re-railing
-- a car the Task 2.M way is not built. The cut's anchor does not move (it was always the rail
-- point at its first car), so nothing is re-routed.
--------------------------------------------------------------------------
function Cuts.rerail(id)
    local c = nil
    if type(id) == "table" then c = id
    elseif id ~= nil then
        for _, x in ipairs(Cuts.active) do if x.id == id or tostring(x.id) == tostring(id) then c = x end end
    else
        local px, py
        pcall(function() local p = getPlayer(); px, py = p:getX(), p:getY() end)
        local bestD = nil
        for _, x in ipairs(Cuts.active) do
            if x.derailed or (RR.Cars and RR.Cars.wrecked and RR.Cars.wrecked(x)) then
                local a = x.lastPose or x.anchor
                local d = (px and a) and ((a.x - px) ^ 2 + (a.y - py) ^ 2) or 0
                if not bestD or d < bestD then c, bestD = x, d end
            end
        end
    end
    if not c then say("no derailed cut%s", id ~= nil and (" with id " .. tostring(id)) or " loaded"); return 0 end
    if not (RR.Cars and RR.Cars.rerail) then return 0 end
    local n = RR.Cars.rerail(c)
    if n > 0 then say("cut %s is back on the rails (%d car(s) lifted)", tostring(c.id), n) end
    return n
end

--------------------------------------------------------------------------
-- split(j, [rec]) -> the new cut, or nil
--
-- Uncouple the train at joint j (between unit j and unit j+1): units j+1..n stay where they
-- stand, as a cut. `rec` defaults to the train the player sits in, else the nearest one. j
-- defaults to the last joint (the last car). The train must be standing.
--------------------------------------------------------------------------
local function nearestTrain()
    if RR.Ride and RR.Ride.current then return RR.Ride.current end
    local act = RR.TrainEntity and RR.TrainEntity.active
    if not act or #act == 0 then return nil end
    local p = nil
    pcall(function() p = getPlayer() end)
    if not p then return act[1] end
    local px, py = p:getX(), p:getY()
    local best, bestD = nil, nil
    for _, r in ipairs(act) do
        local lp = r.lastPose
        if lp then
            local d = (lp.x - px) ^ 2 + (lp.y - py) ^ 2
            if not bestD or d < bestD then best, bestD = r, d end
        end
    end
    return best or act[1]
end

function Cuts.split(j, rec)
    if blocked() then say("MP guard / connected client: a cut exists in singleplayer only (step 4)"); return nil end
    if not Cuts.enabled then say("RR.Cuts.enabled is false"); return nil end
    rec = rec or nearestTrain()
    local units = rec and rec.units
    if not (rec and units and #units > 1) then say("no train with a car behind her"); return nil end
    j = tonumber(j) or (#units - 1)
    -- A WRECK REFUSES NOTHING HERE (sub-step 3f, owner 2026-09-18: "any joint, always";
    -- decision 6): a derailed car is cut off by hand at an ordinary uncoupling's price, and so
    -- is a train whose locomotive is off the rails. The cars keep their frozen wreck poses
    -- (u.wreck, on their own animals) and the cut below is BORN DERAILED when any of them is.
    local v = math.abs((rec.drive and rec.drive.v) or rec.speed or 0)
    if v > (Cuts.V_SPLIT or 0.05) then say("she is moving (%.2f m/s) -- stop her first", v); return nil end
    -- the side of the joint that stays is RR_Coupling.cutSide's: behind her, or -- cars
    -- coupled at her nose, sub-step 3g -- in front of her (`ahead`)
    local front, tail, ahead = RR.Coupling.splitAt(units, j)
    if not front then say("REFUSED -- %s", tostring(tail)); return nil end
    local u1 = tail[1]
    if not u1.animal then say("REFUSED -- car %s has not streamed in (its chunk is not loaded)", tostring(u1.id)); return nil end
    if u1.id == nil then say("REFUSED -- the first car of the cut has no animal id"); return nil end
    local d1 = RR.Consist.unitDistance(rec.distance, ahead and units[1] or units[j + 1])

    local c = {
        isCut = true, id = u1.id, units = tail,
        baseId = rec.baseId, routeId = rec.routeId,
        route = rec.route, distance = d1,
        ox = rec.ox or 0, oy = rec.oy or 0, oz = rec.oz or 0,
        speed = 0, drive = { v = 0 },
        animal = u1.animal, behavior = u1.behavior,
        derailed = false, label = "cut:" .. tostring(u1.id),
    }
    -- born derailed when it carries a wreck (3f): coupling to it is refused until it is lifted
    for _, u in ipairs(tail) do if u.wreck then c.derailed = true end end
    c.anchor = anchorAt(c, d1)
    local fromGraph = routeFromAnchor(c)

    -- THE HAND-OVER, in one call. The train's wall is NOT torn down here: its six-compare gate
    -- sees the unit count change and re-lays hers on its next tick, and a square both walls
    -- hold in between is counted, not flagged (RR_ParkedWall.claim), so her teardown cannot
    -- open a hole in the cut's.
    rec.units = front
    rec._poseSlots, rec._carLastD = nil, nil
    if RR.Cars and RR.Cars.persist then RR.Cars.persist(rec) end
    for _, u in ipairs(tail) do
        u._gauge = nil
        if RR.Cars and RR.Cars.tagOwner then RR.Cars.tagOwner(u, c.id) end
    end
    table.insert(Cuts.active, c)
    Cuts.adopted[c.id] = true
    -- its wall goes up on its first tick, not a SETTLE later: it has been standing all along
    c.wallRest = (RR.ParkedWall and RR.ParkedWall.SETTLE) or 0
    if RR.Cars and RR.Cars.update then RR.Cars.update(c, 0) end
    persistCut(c)
    say("uncoupled at joint %d: the train keeps %d unit(s); cut %s stands %s her with %d car(s) on '%s'"
        .. " at (%.1f, %.1f)%s%s", j, #front, tostring(c.id), ahead and "IN FRONT OF" or "behind", #tail,
        tostring(c.baseId or c.routeId),
        c.anchor.x, c.anchor.y, fromGraph and "" or " (no switch graph: its mileage is kept)",
        c.derailed and " -- DERAILED (it carries a wreck; lift it with RR.Cuts.rerail)" or "")
    return c
end

--------------------------------------------------------------------------
-- spawnStanding(spec) -> the new cut, or nil and why            (Part XI, V-2c, 2026-09-25)
--
-- A standing cut made FROM NOTHING -- the vanilla boxcars replaced by ours. spec:
--   { baseId = "main", x = , y = , hx = , hy = , cars = { { kind = , skin = }, ... } }
-- (x, y) is the FIRST car's centre on the authored polyline (the route frame, no calibration);
-- (hx, hy) points out of the cut through it, so the route is built increasing that way and
-- the other cars stand behind it, one coupled spacing each (RR_Consist.append, as a train's).
-- The route comes from the WORLD point through RR_TrackGraph.anchorRoute, never a mileage
-- (defects (T) / (AB)). Everything after the bodies are made is split()'s hand-over: owner
-- tags, the registry row, rrConsist on the first car, the wall on its first tick.
--------------------------------------------------------------------------
function Cuts.spawnStanding(spec)
    if blocked() then return nil, "multiplayer: a cut is made in singleplayer only" end
    if not (spec and spec.cars and #spec.cars >= 1) then return nil, "no cars" end
    if not (RR.TrackGraph and RR.TrackGraph.anchorRoute and RR.Cars and RR.Cars.spawnBody) then
        return nil, "RR_TrackGraph / RR_Cars not loaded"
    end
    local baseId = spec.baseId or "main"
    local route, sHere = RR.TrackGraph.anchorRoute(baseId, spec.x, spec.y, spec.hx, spec.hy)
    if not route then return nil, string.format("no track at (%.1f, %.1f)", spec.x, spec.y) end
    local units = {}
    for i, car in ipairs(spec.cars) do
        if i == 1 then units[1] = RR.Consist.newUnit(car.kind, nil, 0)
        else RR.Consist.append(units, car.kind, nil, nil) end
    end
    local c = {
        isCut = true, units = units, baseId = baseId, routeId = baseId,
        route = route, distance = sHere, ox = 0, oy = 0, oz = 0,
        speed = 0, drive = { v = 0 }, derailed = false,
    }
    for i, u in ipairs(units) do
        local p = RR.Cars.unitPose(c, u)
        local a, beh = RR.Cars.spawnBody(u.kind, spec.cars[i].skin, p.x, p.y, p.z)
        if not a then
            for _, v in ipairs(units) do if v.animal then RR.Cars.despawn(v.animal) end end
            return nil, string.format("addAnimal failed for car %d at (%.1f, %.1f)", i, p.x, p.y)
        end
        u.animal, u.behavior, u.condition = a, beh, 1.0
        pcall(function() u.id = a:getAnimalID() end)
    end
    local u1 = units[1]
    if u1.id == nil then
        for _, v in ipairs(units) do RR.Cars.despawn(v.animal) end
        return nil, "the first car has no animal id"
    end
    c.id, c.animal, c.behavior, c.label = u1.id, u1.animal, u1.behavior, "cut:" .. tostring(u1.id)
    c.anchor = anchorAt(c, sHere)
    routeFromAnchor(c)
    for _, u in ipairs(units) do
        RR.Cars.tagOwner(u, c.id)
        RR.Cars.saveUnit(u)
    end
    table.insert(Cuts.active, c)
    Cuts.adopted[c.id] = true
    c.wallRest = (RR.ParkedWall and RR.ParkedWall.SETTLE) or 0
    if RR.Cars.update then RR.Cars.update(c, 0) end
    persistCut(c)
    say("stood a new cut %s of %d car(s) on '%s' at (%.1f, %.1f)", tostring(c.id), #units,
        tostring(baseId), c.anchor.x, c.anchor.y)
    return c
end

--------------------------------------------------------------------------
-- join(front, back) -> front, or nil and why                     (Part XI, 2026-09-25)
--
-- Couple two STANDING cuts that already stand coupler to coupler: `back` behind `front`, i.e.
-- farther along the direction front's units run (higher offsets). The vanilla boxcars are
-- replaced one car at a time, each as a cut of its own, and each is joined to the neighbours of
-- its planned cut that already stand -- the last one leaves exactly the cut a whole-string
-- conversion made. Nothing moves: back's cars keep their world places, their offsets are
-- re-based onto front's (RR_Consist.spacing, the rule append uses), and the join is REFUSED when
-- back's first car does not stand where that rule would put it (JOIN_TOL) -- two cuts that merely
-- happen to be near each other are not coupled. The hand-over is merge()'s: owner tags,
-- rrConsist moved to front's first car, back's wall, record, adoption and registry row gone.
--------------------------------------------------------------------------
Cuts.JOIN_TOL = 0.5       -- tiles

function Cuts.join(front, back)
    if blocked() then return nil, "multiplayer" end
    if not (front and back and front.isCut and back.isCut and front ~= back) then return nil, "not two cuts" end
    local lastF, firstB = front.units[#front.units], back.units[1]
    if not (lastF and firstB) then return nil, "an empty cut" end
    local sp = RR.Consist.spacing(RR.Consist.halfCoupler(lastF, 0) or 0, RR.Consist.halfCoupler(firstB, 0) or 0,
                                  RR.Consist.COUPLER_GAP)
    local base = (tonumber(lastF.offset) or 0) + sp - (tonumber(firstB.offset) or 0)
    local want = RR.Cars.unitPose(front, { kind = firstB.kind, offset = (tonumber(firstB.offset) or 0) + base })
    local have = RR.Cars.unitPose(back, firstB)
    local off = math.sqrt((want.x - have.x) ^ 2 + (want.y - have.y) ^ 2)
    if off > Cuts.JOIN_TOL then
        return nil, string.format("they do not stand coupler to coupler (%.2f tiles out)", off)
    end
    for _, u in ipairs(back.units) do
        u.offset = (tonumber(u.offset) or 0) + base
        u._gauge = nil
        front.units[#front.units + 1] = u
        if RR.Cars.tagOwner then RR.Cars.tagOwner(u, front.id) end
    end
    if firstB.animal then pcall(function() firstB.animal:getModData().rrConsist = nil end) end
    front.derailed = (front.derailed or back.derailed) and true or false
    front._poseSlots, front._carLastD = nil, nil
    if RR.ParkedWall and RR.ParkedWall.drop then RR.ParkedWall.drop(back) end
    for k, cc in ipairs(Cuts.active) do
        if cc == back then table.remove(Cuts.active, k); break end
    end
    Cuts.adopted[back.id] = nil
    dropEntry(back.id)
    back._merged = true
    if RR.Cars.update then RR.Cars.update(front, 0) end
    persistCut(front)
    say("joined cut %s behind cut %s: %d car(s) now", tostring(back.id), tostring(front.id), #front.units)
    return front
end

--------------------------------------------------------------------------
-- COUPLING ON CONTACT (Task 3.B-2 part 2, sub-step 3c, 2026-09-18; decision 4).
--
-- meet(e, d0, d1) -> nil | result        -- from RR_TrainEntity's driving tick, AFTER the
--                                          obstacle sweep (so an obstacle short of the cut
--                                          stops her first) and BEFORE the pose, the cars,
--                                          the collider, the crush and the wall (so what is
--                                          drawn and walled this tick is the train as it is
--                                          after the contact). The suite pins that order.
--
-- ONE DIMENSION ALONG THE TRAIN'S ROUTE. Each cut's two end coupler faces -- its first car's
-- front, its last car's rear -- are WORLD points (sampled on the cut's own route, the one built
-- from its anchor) and are projected onto the TRAIN's built route through RR_TrackGraph
-- .locateSeg / cum / segLen, the projection the graph already uses; the cut's own mileage is
-- never carried over, because the same rails carry other numbers on other routes (defects (T),
-- (AB)). A face farther than RR_Coupling.SWITCH_ON_ROUTE from the train's polyline is not on
-- her track -- a switch set the other way leaves the cut on another route, and nothing touches.
-- The projection is cached per cut and redone only when the train's route TABLE changes (a
-- switch thrown, a reversal re-anchor): a cut does not move, so neither do its two numbers.
--
-- WHICH END MET WHICH. Moving down her route (reversing: unit i rides at `distance - offset`,
-- so the tail is the low end) her TAIL face meets the cut's HIGHER face; moving up, her NOSE
-- meets its LOWER face. The contact is RR_Coupling.contact/touches -- the gap reached 0 THIS
-- tick -- and the earliest one wins. Then RR_Coupling.contactOutcome says what it becomes:
--   couple -- below V_HARD, the driver holds mayConsist, either end of hers on either end of
--             the cut (3c tail/first car, 3d the cut's far end, 3g her nose):
--             merge (atomic, below), speed by momentum, a rough one wears both units at the
--             joint and sounds a strike there, a clean one a knuckle. ONE halo.
--   stop   -- 3f (a derailed cut), a car not streamed in, or no licence (her nose and the
--             cut's far end were stops until 3d + 3g; they couple now): she stands at the coupler AS AT A BUFFER. The result is handed
--             back shaped exactly like the obstacle sweep's HARD stop, so RR_TrainEntity's own
--             HARD block debits the striking unit, runs the cascade and plays the foley -- one
--             HARD rule, not a second copy for cuts. The car she hit is debited the same (a
--             strike is symmetric; a vanilla railcar has no condition to debit).
--   hard   -- at or over V_HARD: no coupling, the same HARD result -- and the cut's struck car
--             comes off too, RR_Wreck.cascade walking INTO the cut from it (the same pure
--             function that walks the train). The cut becomes derailed, in the registry too.
-- The cut side of a strike is applied ONCE per contact, on the train's own latch
-- (`e._hardImpactDone`, set by the HARD block and cleared the tick she is not stopped): holding
-- the throttle against a cut is tiny re-contacts, and none of them may wear it again.
--
-- THE LICENCE is asked of the man in the seat, at the moment of contact: RR.Ride.isDriverOf(e)
-- (seat 0, the local player) and RR_Licence.mayConsist -- RR_Training.mayConsist's first
-- reader. No second copy of the rule. No driver (the debug cruise) is no licence.
--
-- MULTIPLAYER: nothing here runs on a connected client (blocked()). The server has its own cuts
-- (4d) and couples onto them itself (4e, RR_ServerTrain CutSys.meet) through the same pure rules;
-- a connected client is only told (RR_MPClient: `coupled`, `couplestop`).
--------------------------------------------------------------------------
Cuts.V_COUPLE_SAY = 3000     -- ms between two halos of the same kind to one driver
Cuts.COUPLE_CLACK = "RR_Clack2"          -- the knuckle closing: our own rail-joint clack...
Cuts.COUPLE_THUMP = "ZombieThumpMetal"   -- ...under vanilla's dull blow on heavy steel
Cuts.COUPLE_CLACK_VOL = 1.0
Cuts.COUPLE_THUMP_VOL = 0.35

-- why -> { halo key, English fallback, the console's words (with the future sub-step) }
-- (her nose -- 3g -- and the cut's far end -- 3d -- were stops here until 2026-09-18: both
-- couple now, and their rows and strings are deleted, not switched off)
local STOP_KEY = {
    derailed = { "IGUI_RR_CoupleDerailed",  "Those cars are off the rails - couple onto them only at a walk",
                 "a derailed cut couples only at a walk (3f-3)" },
    unbound  = { nil, nil, "a car of the cut has not streamed in yet" },
    reach    = { "IGUI_RR_CoupleReach", "The train would be too long - it stands at the coupler",
                 "the coupled train would be longer than RR_Coupling.MAX_REACH" },
    merge    = { nil, nil, "the coupled train would be malformed" },
    licence  = { "IGUI_RR_CoupleNoLicence", "The train stands at the coupler - coupling cars is in Air Brake and Train Handling Rules",
                 "the driver may not work a consist (RR_Training.mayConsist)" },
    hard     = { nil, nil, "too fast to couple: the HARD rule" },
}
Cuts.STOP_KEY = STOP_KEY

local function nowMs()
    local t = 0
    pcall(function() t = getTimestampMs() end)
    return t or 0
end

local function sayDriver(e, key, fallback, arg)
    if not key then return end
    if not (RR.Ride and RR.Ride.isDriverOf and RR.Ride.isDriverOf(e)) then return end
    e._cutSaid = e._cutSaid or {}
    local now = nowMs()
    if (e._cutSaid[key] or -1e12) + (Cuts.V_COUPLE_SAY or 3000) > now then return end
    e._cutSaid[key] = now
    pcall(function()
        local p = getPlayer()
        if not p then return end
        local txt
        if arg ~= nil then txt = getText(key, arg) else txt = getText(key) end
        if not txt or txt == "" or txt == key then txt = fallback end
        if key == "IGUI_RR_Coupled" then HaloTextHelper.addText(p, txt)
        else HaloTextHelper.addBadText(p, txt) end
    end)
end

-- the console line for a stop: once per cut per reason, until the train stands clear of every cut
local function logStop(e, c, why, v)
    e._cutLogged = e._cutLogged or {}
    local k = tostring(c.id) .. ":" .. tostring(why)
    if e._cutLogged[k] then return end
    e._cutLogged[k] = true
    local t = STOP_KEY[why]
    print(string.format("[Railroader] cuts: the train met cut %s at %.2f m/s and STOPS at the coupler -- %s",
          tostring(c.id), math.abs(v or 0), t and t[3] or tostring(why)))
end

-- THE GEOMETRY OF A CONTACT IS RR_Coupling's SINCE 4a-0: faceOnRoute (a world point as a mileage
-- on her route, extended past an open end -- it was `mileageOn` here), projectCut (the cut's two
-- faces on the train's route, cached per route table -- it was `project`) and findContact (which
-- cut this tick's move reaches). The server's tick asks the same question in sub-step 4e.
-- Cuts.project keeps its name: the report and the harness call it.
function Cuts.project(e, c) return RR.Coupling.projectCut(e, c) end

local function cutDerailed(c)
    if c.derailed then return true end
    return (RR.Cars and RR.Cars.wrecked and RR.Cars.wrecked(c)) and true or false
end

local function cutUnbound(c)
    -- a virtual car (RR_Cars: out of the loaded ground, riding as numbers) is a car the record
    -- has: it is tagged and posed when it is made again
    for _, u in ipairs(c.units) do if not (u.animal or u.virt) then return true end end
    return false
end

local function mayConsist(e)
    if not (RR.Ride and RR.Ride.isDriverOf and RR.Ride.isDriverOf(e)) then return false end
    local L = RR.Licence
    if not (L and L.mayConsist) then
        -- a load failure, not a rule: the house answer (RR_Ride.isLicensed) is to fail OPEN, loudly
        if not Cuts._licWarned then
            Cuts._licWarned = true
            print("[Railroader] cuts: RR_Licence is not loaded -- coupling is allowed without a licence (a LOAD FAILURE)")
        end
        return true
    end
    local ok, may = pcall(L.mayConsist, getPlayer())
    return ok and may == true
end

local function headIdOf(e)
    local id = nil
    if e and e.animal then pcall(function() id = e.animal:getAnimalID() end) end
    return id
end

--------------------------------------------------------------------------
-- merge(e, c, reversed, atNose) -> the units taken on, or nil, why. THE HAND-OVER, in one call, the mirror of
-- split(): mergeAt's NEW unit tables go on the end of the train's list, every car and its parts
-- is re-tagged to her, her composition is saved, the cut's composition key comes off its first
-- car, the cut's wall comes down, its registry row and its record go. Nothing of the cut's
-- record is written after this, so it cannot go on posing a car the train now owns.
--
-- BOTH ENDS, BOTH WAYS ROUND (sub-steps 3d + 3g, 2026-09-18): `atNose` puts the cars in front of
-- her (the list is in route order, so they go before units[1] and she moves down the list), and
-- `reversed` -- the cut's first car at the LOW end of her route, i.e. the cut pointing against
-- it -- takes its cars in the other order, each turned end for end (`u.f`, toggled by mergeAt).
--------------------------------------------------------------------------
function Cuts.merge(e, c, reversed, atNose)
    if not e.units then
        e.units = RR.Consist.single(headIdOf(e))
        e.units[1].animal = e.animal
    end
    local hh = (RR.Cars and RR.Cars.headHalfCoupler) and RR.Cars.headHalfCoupler(e) or 0
    local added, why = RR.Coupling.mergeAt(e.units, c.units, reversed and true or false, hh, nil, atNose and true or false)
    if not added then return nil, why end
    local hid = headIdOf(e)
    local oldFirst = c.units[1] and c.units[1].animal
    local merged = {}
    if atNose then
        for _, u in ipairs(added) do merged[#merged + 1] = u end
        for _, u in ipairs(e.units) do merged[#merged + 1] = u end
    else
        for _, u in ipairs(e.units) do merged[#merged + 1] = u end
        for _, u in ipairs(added) do merged[#merged + 1] = u end
    end
    e.units = merged
    for _, u in ipairs(added) do
        u._gauge = nil
        if RR.Cars and RR.Cars.tagOwner then RR.Cars.tagOwner(u, hid) end
        -- a wreck turned end for end by mergeAt: its frozen pose is saved in the new frame
        if u.wreck and reversed and RR.Cars and RR.Cars.persistUnit then
            RR.Cars.persistUnit(u)
        end
    end
    e._poseSlots, e._carLastD = nil, nil
    if RR.Cars and RR.Cars.persist then RR.Cars.persist(e) end
    if oldFirst then pcall(function() oldFirst:getModData().rrConsist = nil end) end
    if RR.ParkedWall and RR.ParkedWall.drop then RR.ParkedWall.drop(c) end
    for k, cc in ipairs(Cuts.active) do
        if cc == c then table.remove(Cuts.active, k); break end
    end
    Cuts.adopted[c.id] = nil
    dropEntry(c.id)
    c._merged = true
    return added
end

-- the cut side of a strike: debit the car she hit; at V_HARD, derail it and cascade into the cut
-- knockBackJobs(c, absV): a train that ran into a cut without coupling shoves every car of it,
-- and a car half-way through re-railing loses what the shove undid (3f-3, owner 2026-09-19;
-- RR_Rerail.knockBack says what). The job is the three keys on the car's own animal.
local function knockBackJobs(c, absV)
    local Rr, Cp = RR.Rerail, RR.Coupling
    if not (Rr and Rr.knockBack and Cp and Cp.impactTier) then return end
    local tier = Cp.impactTier(absV)
    for _, u in ipairs(c.units) do
        local md = nil
        if u.animal then pcall(function() md = u.animal:getModData() end) end
        if md and md[Rr.KEY_STAGE] ~= nil then
            local before = Rr.readJob(md)
            local after = Rr.knockBack(before, tier)
            if after then
                Rr.writeJob(md, after)
                print(string.format("[Railroader] cuts: car %s shoved at %.2f m/s (%s) -- its re-railing"
                      .. " goes back from phase %d pass %d to phase %d", tostring(u.id), absV, tier,
                      before.stage, before.pass, after.stage))
                local p = nil
                pcall(function() p = getPlayer() end)
                if p then
                    pcall(function()
                        local t = getText("IGUI_RR_Rerail_KnockedBack", after.stage)
                        if not t or t == "IGUI_RR_Rerail_KnockedBack" then
                            t = "The car was knocked off - re-railing is back to phase " .. after.stage
                        end
                        HaloTextHelper.addBadText(p, t)
                    end)
                end
            end
        end
    end
end
Cuts.knockBackJobs = knockBackJobs

local function strikeCut(e, c, idx, absV, outcome)
    if e._hardImpactDone then return end        -- the same contact, pressed: nothing new
    local Obs = RR.Obstacle
    local dmg = (Obs and Obs.impactDamage and Obs.CLASS) and Obs.impactDamage(Obs.CLASS.HARD, absV) or 0
    -- the struck cut: the blow runs down the cut from the car she hit (3f-2)
    if dmg > 0 and RR.Cars and RR.Cars.debitTrain then RR.Cars.debitTrain(c, idx, dmg) end
    knockBackJobs(c, absV)
    if outcome ~= "hard" or not (RR.Wreck and RR.Wreck.cascade and RR.Cars and RR.Cars.derailUnit) then return end
    local rnd = RR.Cars.rnd01 or function() return 0.5 end
    local out, count = RR.Wreck.cascade(c.units, idx, absV, rnd, nil)
    local off = 0
    for i = 1, #c.units do
        -- the STRUCK cut: each car throws out its end AWAY from the locomotive that hit it, i.e.
        -- the end pointing the way that train was travelling (owner, 2026-09-19)
        local tx, ty = nil, nil
        if RR.Cars.travelVec then tx, ty = RR.Cars.travelVec(e) end
        if out[i] and RR.Cars.derailUnit(c, i, absV, tx, ty) then off = off + 1 end
    end
    if off > 0 then
        c.derailed = true
        writeEntry(c)
    end
    print(string.format("[Railroader] cuts: cut %s struck at %.2f m/s on its car %d -> %d of its car(s) off the rails",
          tostring(c.id), absV, idx, count))
end

function Cuts.meet(e, d0, d1)
    if blocked() or not Cuts.enabled then return nil end
    if #Cuts.active == 0 or not (e and e.route and d0 and d1) then return nil end
    local dd = d1 - d0
    if math.abs(dd) < 1e-9 then return nil end
    -- her own centre-to-coupler length is a fact about her ANIMAL (its render size), so it is
    -- measured here; which cut the move reaches, and where, is RR_Coupling.findContact (4a-0)
    local hh = (RR.Cars and RR.Cars.headHalfCoupler) and RR.Cars.headHalfCoupler(e) or 0
    local C = RR.Coupling
    local hit = RR.Coupling.findContact(e, Cuts.active, d0, d1, hh)
    if not hit then
        e._cutLogged = nil                      -- clear of every cut: a later stop may speak again
        return nil
    end
    local c, pr, bestD = hit.cut, hit.proj, hit.dContact
    local atTail = hit.atTail
    local v = (e.drive and e.drive.v) or e.speed or 0
    local absV = math.abs(v)
    local nearFirst, jx, jy
    if atTail then nearFirst, jx, jy = pr.hiFirst, pr.hiX, pr.hiY
    else nearFirst, jx, jy = pr.loFirst, pr.loX, pr.loY end
    local s = { speed = absV, cutDerailed = cutDerailed(c), cutUnbound = cutUnbound(c), licensed = true }
    -- THE LENGTH LIMIT, in singleplayer too (owner, 2026-09-25): the train this coupling would
    -- make, measured by RR_Coupling.withinReach over MAX_REACH -- the server's `fits` row, the
    -- same merge the coupling below would do (mergeAt writes nothing)
    do
        local units0 = e.units or RR.Consist.single(headIdOf(e))
        local added0 = C.mergeAt(units0, c.units, pr.hiFirst ~= true, hh, nil, not atTail)
        if added0 then s.fits = C.withinReach(C.joinAt(units0, added0, not atTail), C.MAX_REACH) end
    end
    -- the licence is read only when it is the one thing left to decide
    if C.contactOutcome(s) == "couple" then s.licensed = mayConsist(e) end
    local outcome, why, tier, wear = C.contactOutcome(s)

    if outcome == "couple" then
        local M = (RR.Cars and RR.Cars.mass) and RR.Cars.mass(e) or 0
        local m = (RR.Cars and RR.Cars.mass) and RR.Cars.mass(c) or 0
        local nOld = (e.units and #e.units) or 1
        -- the cut points against her route when its first car's face is the LOW one (3d)
        local reversed = (pr.hiFirst ~= true)
        local added, whyM = Cuts.merge(e, c, reversed, not atTail)
        if added then
            local vAfter = C.postSpeed(v, M, m)
            -- the two units at the joint: her old end unit and the cut car now beside it
            local jA, jB
            if atTail then jA, jB = nOld, nOld + 1 else jA, jB = #added, #added + 1 end
            if tier == "rough" and RR.Cars and RR.Cars.debit then
                RR.Cars.debit(e, jA, wear)
                RR.Cars.debit(e, jB, wear)
            end
            if RR.Sound then
                if tier == "rough" and RR.Sound.hardImpact then
                    pcall(RR.Sound.hardImpact, e, absV, false, nil, nil, jx, jy, nil)
                elseif RR.Sound.oneShotAt then
                    pcall(RR.Sound.oneShotAt, e, Cuts.COUPLE_CLACK, Cuts.COUPLE_CLACK_VOL, jx, jy, nil)
                    pcall(RR.Sound.oneShotAt, e, Cuts.COUPLE_THUMP, Cuts.COUPLE_THUMP_VOL, jx, jy, nil)
                end
            end
            sayDriver(e, "IGUI_RR_Coupled", "Coupled - " .. #added .. " car(s)", #added)
            print(string.format("[Railroader] cuts: COUPLED cut %s (%d car(s)) at her %s%s at %.2f m/s -- %s%s; speed %.2f -> %.2f m/s"
                  .. " (train %.1f t + cut %.1f t); the train is %d unit(s)",
                  tostring(c.id), #added, atTail and "TAIL" or "NOSE", reversed and ", its cars turned end for end" or "",
                  absV, tier,
                  (tier == "rough") and string.format(", wear %.3f to units %d and %d", wear, jA, jB) or "",
                  v, vAfter, M / 1000, m / 1000, #e.units))
            return { coupled = true, distance = bestD, v = vAfter, cutId = c.id, tier = tier, n = #added,
                     wear = wear, jointX = jx, jointY = jy, atNose = not atTail, reversed = reversed }
        end
        -- a refused merge is a stop at the coupler, never a pass-through
        why, outcome = "merge", "stop"
        print("[Railroader] cuts: coupling to cut " .. tostring(c.id) .. " REFUSED -- " .. tostring(whyM))
    end

    -- stop or hard: she stands at the coupler, and the HARD rule answers for her side
    local idx = nearFirst and 1 or #c.units
    strikeCut(e, c, idx, absV, outcome)
    if outcome == "stop" then
        logStop(e, c, why, v)
        local t = STOP_KEY[why]
        if t then sayDriver(e, t[1], t[2], why == "reach" and C.MAX_REACH or nil) end
    end
    local Obs = RR.Obstacle
    return { stopped = true, distance = bestD,
             impactClass = (Obs and Obs.CLASS and Obs.CLASS.HARD) or "HARD",
             impactV = absV, impactUnit = atTail and ((e.units and #e.units) or 1) or 1,
             impactX = jx, impactY = jy, impactVia = "cut " .. tostring(c.id), impactFlags = tostring(why),
             impactW = 0, impactHalfW = 0, impactSprites = "", cutId = c.id, outcome = outcome }
end

--------------------------------------------------------------------------
-- The tick: rigid pose, wall, clamp -- and the alpha pin, paused or not.
--------------------------------------------------------------------------
function Cuts.tickOne(c, dt)
    -- timed by part only while the profiler is armed (RR_Prof; Zomboid/Lua/RR_prof.txt in singleplayer)
    local P = RR.Prof
    local timed = P and P._hooked and P.enabled
    local t = timed and P.now() or nil
    if RR.Cars and RR.Cars.update then RR.Cars.update(c, dt) end          -- rigid pose, alpha
    if timed then P.add("cuts/cars pose", t); t = P.now() end
    if RR.Collider and RR.Collider.update then RR.Collider.update(c, dt) end -- keep-out clamp
    if timed then P.add("cuts/collider", t); t = P.now() end
    if RR.ParkedWall and RR.ParkedWall.update then RR.ParkedWall.update(c, dt) end
    if timed then P.add("cuts/parked wall", t) end
end

local function simDt()
    local mult = 0.8
    pcall(function() mult = getGameTime():getMultiplier() end)
    if RR.Drive and RR.Drive.dtSim then return RR.Drive.dtSim(mult) end
    return 1 / 60
end

-- A CUT NO PLAYER IS NEAR IS NOT POSED EVERY TICK (owner's profile, 2026-10-27: driving through
-- the yards with ten standing cuts adopted, `cuts/cars pose` cost ~1 ms per cut per frame while
-- only three or four of their cars were in the loaded cell). A cut stands still and its bodies
-- outside the streamed window (+-52 round the player) are not drawn, so posing them buys nothing.
-- Farther than FAR_WINDOW + its own length from every local player it is ticked only every
-- FAR_EVERY ticks (binding, the wall's catch-up, the virtual-car bookkeeping still run), and its
-- alpha is not pinned. FAR_SKIP = false -> every cut every tick, as before.
Cuts.FAR_SKIP = true
Cuts.FAR_WINDOW = 80
Cuts.FAR_EVERY = 60
Cuts.farSkips, Cuts.farTicks = 0, 0
local tickN = 0

local function playerPoints(out)
    local n = 0
    for k = 0, 3 do
        local p
        if k == 0 then p = getPlayer and getPlayer() or nil
        else
            local ok, q = pcall(getSpecificPlayer, k)
            p = ok and q or nil
        end
        if p then
            local okX, x = pcall(p.getX, p)
            local okY, y = pcall(p.getY, p)
            if okX and okY and x and y then
                n = n + 1
                out[2 * n - 1], out[2 * n] = x, y
            end
        end
    end
    return n
end
local ptsBuf = {}

-- isFar(c, pts, n): true when a cut stands farther than FAR_WINDOW + its own length from every
-- player. No pose yet, or no player seen -> not far (tick it as before).
function Cuts.isFar(c, pts, n)
    local lp = c and c.lastPose
    if not (lp and lp.x and lp.y) or n == 0 then return false end
    local lim = Cuts.FAR_WINDOW + 8 * #(c.units or {})
    local lim2 = lim * lim
    for k = 1, n do
        local dx, dy = pts[2 * k - 1] - lp.x, pts[2 * k] - lp.y
        if dx * dx + dy * dy <= lim2 then return false end
    end
    return true
end

local function onTick()
    if blocked() or not Cuts.enabled then return end
    if #Cuts.active == 0 then return end
    local dt = simDt()
    tickN = tickN + 1
    local n = Cuts.FAR_SKIP and playerPoints(ptsBuf) or 0
    local every = math.max(1, Cuts.FAR_EVERY or 60)
    for _, c in ipairs(Cuts.active) do
        c._far = (n > 0) and Cuts.isFar(c, ptsBuf, n) or false
        if c._far and (tickN % every) ~= 0 then
            Cuts.farSkips = Cuts.farSkips + 1
        else
            if c._far then Cuts.farTicks = Cuts.farTicks + 1 end
            Cuts.tickOne(c, dt)
        end
    end
end

local function onTickEvenPaused()
    if blocked() or #Cuts.active == 0 then return end
    for _, c in ipairs(Cuts.active) do
        if not c._far and RR.Cars and RR.Cars.pinAlpha then RR.Cars.pinAlpha(c) end
    end
end

if Events then
    if Events.OnTick then Events.OnTick.Add(onTick) end
    if Events.OnTickEvenPaused then Events.OnTickEvenPaused.Add(onTickEvenPaused) end
end

--------------------------------------------------------------------------
-- reacquire() -- from RR_TrainEntity.reacquire, BEFORE the car orphan sweep. A registered cut
-- is adopted when its FIRST car is in the loaded cell; one whose first car is not waits.
--------------------------------------------------------------------------
local function kindOfAnimal(a)
    local ty = nil
    pcall(function() ty = a:getAnimalType() end)
    for name, k in pairs(RR.Consist.KINDS) do
        if k.animal == ty then return name end
    end
    return nil
end

local function adoptOne(a, e)
    local md = nil
    pcall(function() md = a:getModData() end)
    local units
    local row = RR.Coupling.readCutRow(e)          -- the registry row, read by its one codec (4a-0)
    if md and md.rrConsist then
        units = RR.Consist.decode(md.rrConsist, e.id)
    else
        local kind = row.firstKind or kindOfAnimal(a) or "car_bx40"
        units = { RR.Consist.newUnit(kind, e.id, 0) }
    end
    local ok, why = RR.Consist.check(units)
    if not ok then
        print("[Railroader] cuts: the saved composition of cut " .. tostring(e.id) .. " is malformed ("
              .. tostring(why) .. ") -- leaving it waiting")
        return false
    end
    if units[1].kind == "loco" then
        print("[Railroader] cuts: cut " .. tostring(e.id) .. " decodes with a locomotive at its head -- leaving it")
        return false
    end
    local c = {
        isCut = true, id = e.id, units = units,
        baseId = row.baseId, routeId = row.routeId,
        route = nil, distance = row.distance,
        ox = row.ox, oy = row.oy, oz = row.oz,
        anchor = row.anchor,
        speed = 0, drive = { v = 0 },
        animal = a, derailed = row.derailed, label = "reloaded cut:" .. tostring(e.id),
    }
    -- the base route, for a route with no switch graph -- then the ANCHOR, which is the authority
    if RR.TrainEntity and RR.TrainEntity.buildRouteFor then
        c.route = RR.TrainEntity.buildRouteFor(e.routeId)
    end
    local fromGraph = routeFromAnchor(c)
    if not c.route then
        print("[Railroader] cuts: cut " .. tostring(e.id) .. " stands on unknown route '"
              .. tostring(e.routeId) .. "' -- leaving it waiting")
        return false
    end
    if RR.Cars and RR.Cars.bindCut then RR.Cars.bindCut(c, a) end
    if RR.Cars and RR.Cars.wrecked and RR.Cars.wrecked(c) then c.derailed = true end
    table.insert(Cuts.active, c)
    Cuts.adopted[c.id] = true
    if RR.Cars and RR.Cars.update then RR.Cars.update(c, 0) end
    -- a session that ended with it standing left its wall in the save: a ghost, swept first
    if RR.ParkedWall and RR.ParkedWall.sweepGhosts then RR.ParkedWall.sweepGhosts(c) end
    writeEntry(c)
    print(string.format("[Railroader] cuts: re-adopted cut %s -- %d car(s) on '%s' at (%.1f, %.1f)%s%s",
          tostring(c.id), #units, tostring(c.baseId or c.routeId), c.anchor.x, c.anchor.y,
          fromGraph and "" or " (no switch graph: saved mileage)",
          c._carUnbound and " -- a car has not streamed in yet; binding it as it arrives" or ""))
    return true
end

function Cuts.reacquire()
    if blocked() or not Cuts.enabled then return 0 end
    local reg = registry()
    if not reg then return 0 end
    local want, nWant = {}, 0
    for _, e in pairs(reg) do
        if type(e) == "table" and e.id ~= nil and not Cuts.adopted[e.id] then
            want[e.id] = e
            nWant = nWant + 1
        end
    end
    if nWant == 0 then return 0 end
    local list = nil
    pcall(function() list = getCell():getAnimals() end)
    if not list then return 0 end
    local found = {}
    for i = 0, list:size() - 1 do
        local a = list:get(i)
        local id = nil
        pcall(function() id = a:getAnimalID() end)
        if id ~= nil and want[id] then
            -- a car BODY only: any animal can carry the same random engine id
            local md = nil
            pcall(function() md = a:getModData() end)
            if md and md.rrCar == true then found[#found + 1] = { a = a, e = want[id] } end
        end
    end
    local n = 0
    for _, f in ipairs(found) do
        if adoptOne(f.a, f.e) then n = n + 1 end
    end
    return n
end

--------------------------------------------------------------------------
-- delete(id): remove a cut from the world -- its cars, their parts, its wall and its registry
-- row. A debug tool; nothing in play calls it.
--------------------------------------------------------------------------
function Cuts.delete(id)
    -- G5 (step 4d): on a connected client a cut is the SERVER's -- its bodies are replicas this
    -- client did not make, and taking them out here would only blank them on one screen while the
    -- server went on posing them. The server's verb is /rrcar cutdel.
    if blocked() then
        say("a cut on a server is the server's -- use /rrcar cutdel (admin)")
        return false
    end
    for k, c in ipairs(Cuts.active) do
        if id == nil or c.id == id then
            if RR.ParkedWall and RR.ParkedWall.drop then RR.ParkedWall.drop(c) end
            -- 5b (owner, 2026-09-27): every car's cargo is put down beside it first
            if RR.CarHold and RR.CarHold.dumpUnit then
                for i = 1, #c.units do pcall(RR.CarHold.dumpUnit, c, i) end
            end
            for _, u in ipairs(c.units) do
                if RR.Cars then
                    RR.Cars.removeParts(u)
                    RR.Cars.despawn(u.animal)
                    if RR.Cars.forgetVirt then RR.Cars.forgetVirt(u) end
                end
            end
            table.remove(Cuts.active, k)
            Cuts.adopted[c.id] = nil
            dropEntry(c.id)
            say("DELETED cut %s (%d car(s)) from the world", tostring(c.id), #c.units)
            return true
        end
    end
    say("no standing cut %s in this session", tostring(id))
    return false
end

--------------------------------------------------------------------------
-- REMOTE CUTS: a CONNECTED CLIENT's copy of the server's (step 4d, decision 5). The server owns a
-- cut on a server; this client is told about one by S->C `cut` -- its ANCHOR in world coordinates
-- and its whole composition with each car's state -- when it comes within FAR_RANGE and on every
-- change, and `cutgone` when it leaves the band or goes. The record is built HERE because its
-- shape is this file's (`isCut`, `units`, `route`, `distance`, `anchor`), marked `remote = true`,
-- and kept in Cuts.active -- so RR_Body.records hands it to the switch menu's lock, the inspect /
-- repair menu, the wall's owners and the orphan-part sweep with no second list. Nothing in the
-- singleplayer half touches it: every SP entry point stands down on a connected client (blocked()).
-- RR_MPClient draws it (RR_Cars.draw), lays its wall and clamps the local player against it.
--
-- THE ROUTE IS REBUILT FROM THE ANCHOR, never from the server's mileage ((T), (AB)): the same
-- routeFromAnchor a singleplayer cut is loaded with. `d` is kept only for a route with no graph.
--
-- THE PARTS OUTLIVE THE HAND-OVER. A car's trucks and couplers are this client's own entities, hung
-- on the unit; an uncoupling reaches this client as a `consist` event (the train loses the cars)
-- and a `cut` packet (the cut gains them), in that order. Tearing the parts down on the first and
-- building them again on the second is a car standing without trucks for a frame or more -- so a
-- car that LEAVES a record puts its parts in a short-lived stash (stashParts), the record that
-- takes it next picks them up (takeParts), and whatever nobody claims within STASH_MS is removed.
--------------------------------------------------------------------------
Cuts.partStash = {}
-- 1500 (run 5, was 5000): the hand-over is the next packet of the same server tick; a set nobody
-- claims stood frozen where the car had been for up to 5 s -- the "ghosts flicker 5-10 s" report
Cuts.STASH_MS  = 1500
Cuts.remoteMade, Cuts.remoteDropped = 0, 0

function Cuts.stashParts(u)
    if not (u and u.parts and u.id ~= nil) then return false end
    -- NEVER OVER ANOTHER SET (MP run 4, finding #19): a car let go by two records in a row (a stale
    -- one-car cut and the cut it was joined into) used to overwrite the first set with the second,
    -- and the first was then held by nobody and removed by nobody -- a phantom on the rails. The set
    -- already waiting is the older one: it goes, the newer one waits.
    local old = Cuts.partStash[u.id]
    if old and old.parts and old.parts ~= u.parts and RR.Cars and RR.Cars.removeParts then
        RR.Cars.removeParts({ parts = old.parts })
        Cuts.stashDoubles = (Cuts.stashDoubles or 0) + 1
    end
    Cuts.partStash[u.id] = { parts = u.parts, at = nowMs() }
    u.parts = nil
    return true
end

--------------------------------------------------------------------------
-- claimCars(rec) -> n: A CAR BELONGS TO ONE RECORD (MP run 4, finding #19, 2026-10-22). The record
-- `rec` has just been told by the server that it holds these cars (a `cut` packet, a `consist` event,
-- a full packet's `u`); any OTHER record on this client still listing one of them is stale -- the
-- packet that would have taken the car off it was lost, reordered or never sent (in run 4 a client
-- held three one-car cuts beside the cut they had been joined into). Left alone, both records drew
-- the car: each its own set of parts, the stale one where the car no longer stands, and the body
-- pulled between them. So the car is taken out of the other record now, its parts going to `rec`'s
-- unit (or out of the world, if that unit has its own set). A stale REMOTE CUT is dropped whole: a
-- cut is coupled and joined only whole, so one that lists a car somebody else now has is a record
-- the server has already let go of -- and if it was not, dropping it changes the count `ready`
-- carries, and the server answers a mismatch by describing its cuts again. A TRAIN loses just that
-- unit, and its composition key is cleared so its next full packet rebuilds it. The newest word
-- wins, which is the server's own order. Never on singleplayer's records: one owner by construction.
--------------------------------------------------------------------------
Cuts.claimed = 0
local claimScratch = {}
function Cuts.claimCars(rec)
    if not (rec and rec.units and RR.Body and RR.Body.records) then return 0 end
    local mine = {}
    local hiMine = RR.Consist.headIndex(rec.units)
    for i, u in ipairs(rec.units) do
        if i ~= hiMine and u.id ~= nil then mine[tostring(u.id)] = u end
    end
    local n = 0
    local list = RR.Body.records(claimScratch)
    local stale = {}
    for _, r in ipairs(list) do
        if r ~= rec and r.units then
            local hi = RR.Consist.headIndex(r.units)
            local hit = false
            for i = #r.units, 1, -1 do
                local ou = r.units[i]
                local nu = (i ~= hi and ou.id ~= nil) and mine[tostring(ou.id)] or nil
                if nu then
                    hit = true
                    if ou.parts then
                        if not nu.parts then nu.parts = ou.parts
                        elseif RR.Cars and RR.Cars.removeParts then RR.Cars.removeParts(ou) end
                        ou.parts = nil
                    end
                    if nu.animal == nil then nu.animal = ou.animal end
                    n = n + 1
                    print(string.format("[Railroader] cars: car %s was still listed by %s %s -- it is %s's now"
                        .. " (one record per car)", tostring(ou.id), r.isCut and "cut" or "loco", tostring(r.id),
                        tostring(rec.id)))
                    if not r.isCut then table.remove(r.units, i) end
                end
            end
            if hit and r.isCut and r.remote then stale[#stale + 1] = r
            elseif hit then r._poseSlots, r._carLastD, r._consistKey = nil, nil, nil end
        end
    end
    for _, r in ipairs(stale) do Cuts.dropRemote(r.id) end
    Cuts.claimed = Cuts.claimed + n
    return n
end

function Cuts.takeParts(id)
    local s = (id ~= nil) and Cuts.partStash[id] or nil
    if not s then return nil end
    Cuts.partStash[id] = nil
    return s.parts
end

-- expireStash(now): the parts nobody took, out of this client's world (a dropped record's parts are
-- local entities nothing else will ever collect -- RR_Trucks' header, the same fact)
function Cuts.expireStash(now)
    now = now or nowMs()
    local doomed = nil
    for id, s in pairs(Cuts.partStash) do
        if now - (s.at or 0) > (Cuts.STASH_MS or 5000) then
            doomed = doomed or {}
            doomed[#doomed + 1] = id
        end
    end
    for _, id in ipairs(doomed or {}) do
        local s = Cuts.partStash[id]
        Cuts.partStash[id] = nil
        if s and RR.Cars and RR.Cars.removeParts then RR.Cars.removeParts({ parts = s.parts }) end
    end
end

-- stashed(a) -> true when this animal is a part waiting in the stash (the orphan-part sweep asks)
function Cuts.stashedAnimals(out)
    out = out or {}
    for _, s in pairs(Cuts.partStash) do
        local P = s.parts
        if P then
            for k = 1, 2 do
                if P.trucks[k] and P.trucks[k].animal then out[P.trucks[k].animal] = true end
                if P.couplers[k] and P.couplers[k].animal then out[P.couplers[k].animal] = true end
            end
            for _, dr in pairs(P.doors or {}) do if dr.animal then out[dr.animal] = true end end

            for _, w in pairs(P.walls or {}) do if w.animal then out[w.animal] = true end end
            if P.plate and P.plate.animal then out[P.plate.animal] = true end
            if P.moniker and P.moniker.animal then out[P.moniker.animal] = true end
        end
    end
    return out
end

function Cuts.remoteCount()
    local n = 0
    for _, c in ipairs(Cuts.active) do if c.remote then n = n + 1 end end
    return n
end

local function shieldRemote(a)
    pcall(function() a:setExtraInfoFlag(CheatType.GOD_MODE, true) end)
    pcall(function() a:setShootable(false) end)
    pcall(function() a:setIsInvincible(true) end)
end

-- applyRemote(args, find) -> the cut record. `find(id)` is RR_MPClient's own lookup (our type AND
-- our id, defect (D)'s rule).
function Cuts.applyRemote(args, find)
    if not (args and args.id ~= nil and type(args.u) == "table" and #args.u > 0) then return nil end
    local c = nil
    for _, x in ipairs(Cuts.active) do
        if x.id == args.id then c = x; break end
    end
    local units = RR.Consist.decode(args.u, nil)
    local key = RR.Consist.key(units)
    local anchor = { x = tonumber(args.x) or 0, y = tonumber(args.y) or 0, z = tonumber(args.z) or 0,
                     dirX = tonumber(args.dx) or 1, dirY = tonumber(args.dy) or 0 }
    local new = (c == nil)
    local changed = new or (c._key ~= key)
    if new then
        c = { isCut = true, remote = true, id = args.id, units = units,
              baseId = args.rid, routeId = args.route, route = nil,
              distance = tonumber(args.d) or 0, ox = 0, oy = 0, oz = 0, anchor = anchor,
              speed = 0, drive = { v = 0 }, label = "remote cut:" .. tostring(args.id) }
    else
        if c._key ~= key then
            -- a changed composition: a car still in the cut keeps its unit (its animal, its parts,
            -- its facing state); one that left puts its parts in the stash
            local old = {}
            for _, ou in ipairs(c.units) do if ou.id ~= nil then old[ou.id] = ou end end
            for i, nu in ipairs(units) do
                local ou = old[nu.id]
                if ou then
                    ou.offset, ou.kind, ou.f = nu.offset, nu.kind, nu.f
                    units[i] = ou
                    old[nu.id] = nil
                end
            end
            for _, ou in pairs(old) do Cuts.stashParts(ou) end
            c.units = units
            c._poseSlots, c._carLastD = nil, nil
        end
        local a0 = c.anchor or {}
        if math.abs((a0.x or 0) - anchor.x) + math.abs((a0.y or 0) - anchor.y) > 0.01 then
            c.anchor, c.route = anchor, nil
        end
        c.baseId, c.routeId = args.rid, args.route
    end
    c._key, c.version = key, args.v
    for i, u in ipairs(c.units) do
        RR.Consist.readWire(u, args.u[i])
        if not u.animal and find and u.id ~= nil then
            u.animal = find(u.id)
            if u.animal then shieldRemote(u.animal) end
        end
        if not u.parts then u.parts = Cuts.takeParts(u.id) end
    end
    c.animal = c.units[1] and c.units[1].animal or nil
    if not c.route then
        if not routeFromAnchor(c) then
            if RR.TrainEntity and RR.TrainEntity.buildRouteFor then c.route = RR.TrainEntity.buildRouteFor(c.routeId) end
            if not c.route and RR.Routes and RR.Routes.exists and RR.Routes.exists(c.routeId) then
                c.route = RR.Routes.get(c.routeId)
            end
            c.distance = tonumber(args.d) or c.distance
        end
    end
    c.derailed = (args.dr and true) or ((RR.Cars and RR.Cars.wrecked and RR.Cars.wrecked(c)) and true) or false
    if new then
        table.insert(Cuts.active, c)
    end
    -- finding #19: these cars are this cut's now -- out of any other record still listing them
    if changed then Cuts.claimCars(c) end
    if new then
        -- its wall goes up on its first pass, not a SETTLE later: it has been standing all along
        c.wallRest = (RR.ParkedWall and RR.ParkedWall.SETTLE) or 0
        Cuts.remoteMade = Cuts.remoteMade + 1
        print(string.format("[Railroader] cuts: the server describes cut %s -- %d car(s) on '%s' at (%.1f, %.1f)%s%s",
              tostring(c.id), #c.units, tostring(c.baseId or c.routeId), anchor.x, anchor.y,
              c.route and "" or " -- NO ROUTE (unknown net?)", c.derailed and " DERAILED" or ""))
    end
    return c
end

-- dropRemote(id) -> true when a remote cut was dropped: its wall down, its parts to the stash (a
-- coupling in 4e hands them to the train), the record out of the list.
function Cuts.dropRemote(id)
    for k, c in ipairs(Cuts.active) do
        if c.remote and (c.id == id or tostring(c.id) == tostring(id)) then
            if RR.ParkedWall and RR.ParkedWall.drop then pcall(RR.ParkedWall.drop, c) end
            for _, u in ipairs(c.units) do Cuts.stashParts(u) end
            table.remove(Cuts.active, k)
            Cuts.remoteDropped = Cuts.remoteDropped + 1
            return true
        end
    end
    return false
end

--------------------------------------------------------------------------
-- report(): the RECORD beside the REGISTRY beside the WORLD, per cut -- because the class of
-- defect here is those three disagreeing (a cut the registry lists and nobody adopted, a car
-- the record thinks it has and the cell does not, an anchor that drifted from the rails).
--------------------------------------------------------------------------
local function idList(t)
    local out = {}
    for i, v in ipairs(t or {}) do out[i] = tostring(v) end
    return table.concat(out, ",")
end

function Cuts.report()
    print("[Railroader] --- standing cuts (Task 3.B-2 part 2, sub-step 3a; the server's since 4d) ---")
    print(string.format("  enabled=%s  CUT_PIN=%s  active=%d%s", tostring(Cuts.enabled),
          tostring(RR.Cars and RR.Cars.CUT_PIN), #Cuts.active,
          blocked() and string.format("  [connected client: the cuts are the SERVER's -- %d described to us,"
              .. " %d dropped, %d stashed part set(s); the server's own view is /rrdump]",
              Cuts.remoteMade or 0, Cuts.remoteDropped or 0, (function() local n = 0
                  for _ in pairs(Cuts.partStash or {}) do n = n + 1 end return n end)()) or ""))
    local nFar = 0
    for _, c in ipairs(Cuts.active) do if c._far then nFar = nFar + 1 end end
    print(string.format("  far from every player now: %d of %d (FAR_SKIP=%s, window %d, every %d ticks); "
          .. "ticks skipped %d, far ticks run %d", nFar, #Cuts.active, tostring(Cuts.FAR_SKIP),
          Cuts.FAR_WINDOW or 0, Cuts.FAR_EVERY or 0, Cuts.farSkips or 0, Cuts.farTicks or 0))
    -- a connected client has no registry of the server's: its rows live in the SERVER's ModData
    local reg = (not blocked()) and registry() or nil
    local seen = {}
    local mkCars, mkDrawn, mkAll = 0, 0, 0
    for n, c in ipairs(Cuts.active) do
        seen[c.id] = true
        local a = c.anchor or {}
        print(string.format("  cut #%d id=%s: %d car(s) on '%s' (route %s, %.1f tiles, distance %.2f)%s",
              n, tostring(c.id), #c.units, tostring(c.baseId or c.routeId),
              c.routeStateKey and "rebuilt from the anchor" or "base route, saved mileage",
              (c.route and c.route.length) or 0, c.distance or 0, c.derailed and "  DERAILED" or ""))
        print(string.format("    anchor (%.2f, %.2f, %.2f) heading (%.3f, %.3f)", a.x or 0, a.y or 0, a.z or 0,
              a.dirX or 0, a.dirY or 0))
        if c.route and RR.Spline then
            local p = RR.Spline.sample(c.route, c.distance or 0)
            local off = math.sqrt((p.x + (c.ox or 0) - (a.x or 0)) ^ 2 + (p.y + (c.oy or 0) - (a.y or 0)) ^ 2)
            print(string.format("    the route at its distance is %.3f tiles from the anchor%s", off,
                  off > 0.5 and "  <- MISMATCH: the record and its anchor disagree" or ""))
        end
        for i, u in ipairs(c.units) do
            -- the chalk moniker (2026-10-06): which placement the rule gives this car, and whether
            -- its decal stands -- "I saw it on one car of thirty-eight" is a count, not a feeling
            local mty = RR.Consist.monikerOf and RR.Consist.monikerOf(u.kind, u.id)
            if mty then
                mkCars = mkCars + 1
                if u.parts and u.parts.moniker and u.parts.moniker.animal then mkDrawn = mkDrawn + 1 end
            end
            mkAll = mkAll + 1
            local line = string.format("    unit %d: %s id=%s offset=%.2f animal=%s parts=%s cond=%.2f%s moniker=%s", i,
                  tostring(u.kind), tostring(u.id), u.offset or 0, u.animal and "bound" or "NOT BOUND",
                  u.parts and "yes" or "no", tonumber(u.condition) or 1,
                  u.wreck and " DERAILED" or "",
                  mty and (string.match(mty, "(%d+)$") and ("placement " .. string.match(mty, "(%d+)$")) or mty)
                      .. ((u.parts and not u.parts.moniker) and " (NOT DRAWN)" or "") or "-")
            if u.animal and u.pose then
                local ax, ay, owner = nil, nil, nil
                pcall(function() ax, ay = u.animal:getX(), u.animal:getY() end)
                pcall(function() owner = u.animal:getModData()[RR.Cars and RR.Cars.MD_HEAD or "rrCarOf"] end)
                if ax then line = line .. string.format(" drift %.3f", math.sqrt((ax - u.pose.x) ^ 2 + (ay - u.pose.y) ^ 2)) end
                -- (a REMOTE cut's rrCarOf is the server's to write, and a server-side modData write
                -- does not reach this client's copy -- so there a stale value is not a fault)
                if owner ~= c.id then
                    line = line .. "  rrCarOf=" .. tostring(owner)
                         .. (c.remote and " (this client's stale copy; the server's is in /rrdump)" or " <- NOT this cut")
                end
            end
            print(line)
            -- WHERE ITS PARTS ARE (2026-09-24: after a load one cut stood without trucks for 10-20 s
            -- and the log could not say why). Each truck and coupler: in the world or not, and where.
            local P = u.parts
            if P then
                local bits = {}
                for k = 1, 2 do
                    for _, pr in ipairs({ { "truck", P.trucks and P.trucks[k] }, { "coupler", P.couplers and P.couplers[k] } }) do
                        local pa = pr[2] and pr[2].animal
                        local px, py, sq = nil, nil, nil
                        -- and whether the engine will DRAW it: present-but-invisible is its own class
                        local dr, al, cu, mo = "?", "?", "?", "?"
                        if pa then
                            pcall(function() px, py = pa:getX(), pa:getY(); sq = pa:getCurrentSquare() end)
                            pcall(function() dr = pa:getDoRender() and "y" or "N" end)
                            pcall(function() al = string.format("%.2f", pa:getAlpha(0)) end)
                            pcall(function() cu = pa:isSceneCulled() and "Y" or "n" end)
                            pcall(function() mo = pa:hasActiveModel() and "y" or "N" end)
                        end
                        bits[#bits + 1] = string.format("%s%d %s", pr[1], k,
                            not pa and "NONE" or ((px and string.format("(%.1f,%.1f)%s", px, py, sq and "" or " NO SQUARE") or "?")
                                .. string.format(" draw=%s a=%s culled=%s model=%s", dr, al, cu, mo)))
                    end
                end
                print("      parts: " .. table.concat(bits, " | "))
            end
        end
        local e = reg and reg[regKey(c.id)]
        if c.remote then
            print(string.format("    remote: the server's cut, version %s -- its row is in the server's registry (/rrdump)",
                  tostring(c.version)))
        elseif not e then
            print("    registry: NO ROW -- this cut would not be found again after a reload")
        else
            local ids = {}
            for i, u in ipairs(c.units) do ids[i] = u.id end
            local same = idList(ids) == idList(e.ids)
            print(string.format("    registry: ids [%s] anchor (%.2f, %.2f) last tile (%s, %s, %s) derailed=%s%s",
                  idList(e.ids), tonumber(e.x) or 0, tonumber(e.y) or 0, tostring(e.tx), tostring(e.ty),
                  tostring(e.tz), tostring(e.derailed), same and "" or "  <- MISMATCH with the record"))
        end
    end
    local waiting = 0
    if reg then
        for _, e in pairs(reg) do
            if type(e) == "table" and e.id ~= nil and not seen[e.id] then
                waiting = waiting + 1
                print(string.format("  WAITING cut id=%s: %d car(s) [%s], last seen at tile (%s, %s, %s) -- its first"
                      .. " car's chunk is not loaded", tostring(e.id), e.ids and #e.ids or 0, idList(e.ids),
                      tostring(e.tx), tostring(e.ty), tostring(e.tz)))
            end
        end
    elseif not blocked() then
        print("  registry: not readable (no global ModData in this process)")
    end
    if #Cuts.active == 0 and waiting == 0 then print("  no cuts") end
    if mkAll > 0 then
        print(string.format("  Hollow Bill: %d of %d standing car(s) carry it (%d drawn) -- share %.2f, on ONE side of a marked car",
              mkCars, mkAll, mkDrawn, tonumber(RR.Consist.MONIKER_SHARE)
                  or (RR.Consist.KINDS.car_bx40 and RR.Consist.KINDS.car_bx40.moniker and RR.Consist.KINDS.car_bx40.moniker.share) or 0))
    end
end

function Cuts.help()
    say("---- sub-step 3a: a cut is an entity (singleplayer, console only) ----")
    say("  RR.Cuts.split([j])   uncouple the train you sit in (or the nearest) at joint j (default: the last car)")
    say("  RR.Cuts.report()     every cut: anchor, route, cars, bound or not, beside its registry row")
    say("  RR.Cuts.delete(id)   remove a cut from the world (debug)")
    say("  RR.Cars.detach()     = RR.Cuts.split(n - 1)")
    say("---- sub-step 3c: back her onto a cut and it couples (<= 1.8 m/s clean, < 8 m/s rough) ----")
    say("  needs RR_Training.mayConsist: RR.Licence.teach(\"consist\") / RR.Licence.forget()")
end

RR.Cuts = Cuts

--------------------------------------------------------------------------
-- "EVERY RECORD WITH BODIES", FOR THIS PROCESS (step 4, sub-step 4a-0). RR_Body.records takes a
-- source binding (RR.API.bind's shape); the client's is the pair it has always read -- trains
-- first, then standing cuts -- each looked up at CALL time, because both `active` tables are
-- replaced under us. Bound from this file because a standing cut is what made the list plural.
-- The result is exactly what the unbound fallback answers, so nothing changes in singleplayer;
-- what the binding buys is that a dedicated server can bind ITS two lists (sub-step 4d) without a
-- second list of "records with bodies" anywhere.
--------------------------------------------------------------------------
Cuts.recordSource = {
    who = "client",
    lists = {
        function() return RR.TrainEntity and RR.TrainEntity.active end,
        function() return RR.Cuts and RR.Cuts.active end,
    },
}
if RR.Body and RR.Body.bindRecords then RR.Body.bindRecords(Cuts.recordSource) end

print("[Railroader] RR_Cuts.lua: loaded OK (Task 3.B-2 part 2 sub-step 3a -- RR.Cuts.help())")
return Cuts
