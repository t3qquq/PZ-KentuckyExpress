-- SINGLEPLAYER STAND-DOWN (added in the merge, M1 -- NOT in RailroaderMP).
-- Same reasoning as the head of RR_ServerTrain.lua, which carries the long note:
-- isClient() and isServer() are BOTH false in solo, and PZ loads media/lua/server/
-- there, so their bare guard let this file execute in singleplayer. It registers no
-- events (RR_ServerTrain drives it), so the cost was only a global that shadows
-- nothing -- but a server-authoritative collision module has no business existing in
-- a process with no server, and leaving it half-armed is how the next reader gets it
-- wrong. Dedicated server and co-op host behaviour are unchanged.
if isClient() or not isServer() then return end

-- Load banner, added in the merge -- see the note at the head of RR_ServerTrain.lua
-- for why these two files needed one and what its absence cost.
print("[Railroader] RR_ServerCollision.lua: loading...")

require("Railroader/RR_Body")
require("Railroader/RR_Obstacle")
require("Railroader/RR_Train")       -- leadUnit: which unit of the train goes into the obstacle (4b)
require("Railroader/RR_Condition")   -- the two-node strike (REPAIR_DESIGN §2), same rule as the client
-- M6: what is left of a car she hit, and where it lands. The threshold, the debris
-- table and the scatter geometry are pure and unit-tested; everything below is the
-- engine work of carrying them out.
require("Railroader/RR_Wreck")
-- Every animal this file takes out of the world goes through RR_AnimalLife.delete: the bare
-- removeFromWorld/removeFromSquare pair is a removal no CLIENT is told about, which leaves
-- each client holding its copy (`localhost_ru`, 2026-09-14 -- a hull with nothing under it).
require("Railroader/RR_AnimalLife")
-- A full stop hurts whoever sits in the cab (RR_CrewInjury, 2026-09-19): the server owns
-- the body, as it does for a car, and ships it with sendDamage.
require("Railroader/RR_CrewInjury")
local function dropAnimal(a) RR.AnimalLife.delete(a) end

local Collision = {}

-- v1.0.8 (SP v1.0.2 crush port): a loco keeps counting as "rolling" for
-- ROLL_GRACE seconds after dropping below V_ROLL, so a body it floored while
-- moving -- whose isOnFloor flag lands up to ~0.8 s later via the fall anim --
-- is still crushed when the loco brakes to a stop ON it. A loco parked long
-- enough for the grace to lapse is harmless to everything.
Collision.ROLL_GRACE = 1.0

--------------------------------------------------------------------------
-- V_KILL_ZOMBIE (owner, 2026-09-22): a STANDING zombie dies from this |v| up on a
-- server, instead of from Body.CRUSH.V_KILL (4 m/s). THE THIRD DELIBERATE SP/MP
-- DIVERGENCE, and the reason is the eject below: singleplayer's clamp stands aside
-- for a zombie above V_MIN (RR_Collider hands it to RR_Crush), so one knocked down
-- in the V_MIN..V_KILL band falls under the frame and the wheels finish it. Here
-- ejectZombies is the wall at ANY speed, so the knocked-down zombie is put back on
-- the nose face every tick and the train PUSHES it down the line instead. At 1.0
-- (= V_MIN) the knockdown band is empty: anything under a moving train dies, and
-- the crawler that survives a corner clip exists in singleplayer only.
-- ZOMBIES ONLY: the player crush and the car write-off still read Body.CRUSH.V_KILL.
-- Live; nil or >= V_KILL restores the old tiers exactly.
--------------------------------------------------------------------------
Collision.V_KILL_ZOMBIE = 1.0
Collision.EJECT_WHILE_ROLLING = false   -- 2026-09-28: the eject stands down at |v| >= V_KILL_ZOMBIE (Collision.update)
Collision.EJECT_LAST_STEP = true        -- 2026-11-04: the eject runs on a frame's last sim step only (Collision.update)

--------------------------------------------------------------------------
-- v1.0.3 (car pass-through fix, FINAL FORM v1.0.3d): the server used to SMASH a
-- struck car but never MOVE it, and the per-tick 0.8 bleed lost to a held high
-- throttle (tractive effort at Run 8 balanced the bleed at ~0.18 m/s) -- so the
-- loco crept THROUGH the car (owner report: "持续高油门会慢慢穿过汽车").
--
-- Two server-side ways to MOVE the car were tried and BOTH failed (spike
-- RR_SpikeVehicleMove, 2026-08):
--   * applyImpulseGeneric / setActiveInBullet -- the dedicated server keeps a
--     parked car's Bullet body ASLEEP ("applyImpulseGeneric! ... isActive:
--     false") and never steps it, so the force is dropped and the car never
--     moves (the SP client can shove cars because its physics is live);
--   * vehicle:setX/setY -- succeeds (getX/getY change immediately) but the
--     server's own vehicle update overwrites the write within a tick (the
--     spike's 60-tick RECHECK shows the car back on its old square).
--
-- FINAL FALLBACK: a struck car stays on the rails -- wreck it ONCE and HARD-STOP
-- the loco at it. The stop holds while the car is in the probe (probing at ANY
-- speed, so a stopped loco cannot lurch through on the next throttle tick) and
-- releases automatically when the car leaves the probe (a player tows/pushes
-- the wreck off, or it is removed). No pass-through, no physics dependency.
--
-- v1.0.3d (relative-speed damage + car-vs-train): condition damage now uses the
-- RELATIVE closing speed (loco speed minus the car's speed along the rails), not
-- the loco's own speed -- a car moving WITH the loco barely dents it, a parked or
-- oncoming car hits full force. The CAR takes condition damage too (0 at a 5 km/h
-- crawl, full wreck at 60 km/h closing speed). A car that DRIVES INTO the loco
-- (body overlap -- side/rear hits, not the nose probe) is damaged once and
-- STOPPED: a MOVING car's Bullet body is active, so the outward impulse actually
-- lands (the parked-car impulse was dropped -- see above). The stop re-applies
-- every tick while the car stays against the loco, so a driver mashing the
-- throttle cannot push through.

local function noteErr(e, tag, err)
    local seen = Collision._errs or {}
    Collision._errs = seen
    local key = tostring((e and e.id) or "?")
    if not seen[key] then
        seen[key] = true
        print("[Railroader] RR_ServerCollision " .. tag .. " failed: " .. tostring(err))
    end
end

local function safe(tag, fn, e)
    local ok, err = pcall(fn)
    if not ok then noteErr(e, tag, err) end
    return ok
end

--------------------------------------------------------------------------
-- v1.0.2 defensive pass: the old version called every engine API bare inside a
-- single outer pcall (RR_ServerTrain.stepOnce). One unavailable call on the
-- dedicated server (e.g. z:Kill(nil,...)) threw EVERY tick and the pcall
-- silently swallowed it -- no eject, no crush, no obstacle sweep at all ("zombies
-- and players walk through, no damage"). Now every engine interaction is wrapped
-- individually (same style as the SP client RR_Crush), and the first failure per
-- loco is PRINTED so a residual problem shows in the server log instead of dying
-- silently. A slow/stationary loco is a wall again too (ejectZombies): the server
-- never spawned the invisible rr_collider segments, so below V_MIN nothing held
-- bodies out of the hull.
--------------------------------------------------------------------------

--------------------------------------------------------------------------
-- v1.0.2 (engine-phase wall): the hard eject sweep alone cannot stop a zombie --
-- the zombie AI / movement resolution runs AFTER Lua OnTick, so a teleport-eject
-- is overwritten before it replicates and the body walks straight through (the
-- reported "zombies still pass through"). The SP mod solved the same problem with
-- the invisible rr_collider segment chain: those animals are collidable with
-- blockMovement=false, so the ENGINE's separate() push -- which runs inside the
-- character movement resolution, exactly like vehicle collision -- shoves zombies
-- and remote players out of the hull every tick, in the phase that sticks. We
-- spawn the chain on the server (invisible by design: static blank model, zero
-- shadow, silent) and pin it every sim tick alongside the loco.
--------------------------------------------------------------------------
--------------------------------------------------------------------------
-- M2: THE WALL IS PER UNIT, NOT PER TRAIN. The chain is the train's physical
-- extent, so a consist whose trailing cars had no chain would be walk-through
-- along most of its length -- the exact defect this whole mechanism exists to
-- fix, reintroduced at the far end. `Wall.segments` is therefore keyed by the
-- UNIT's animal id; for a consist of length one that key IS `e.id`, so nothing
-- about today's locomotive changed.
--
-- The CRUSH and OBSTACLE sweeps below are deliberately NOT extended to trailing
-- units in this step: what a boxcar does to a zombie, or to a fence, is rolling
-- stock design (Task 3.B) with owner's decisions of its own, and M2 changes the
-- shape of the container and nothing about the game. Being a wall is not a
-- gameplay decision -- being solid is what a physical object already is.
--
-- STEP 4b (2026-09-21) REVERSES BOTH HALVES OF THAT, AS THE OWNER DECIDED FOR THE CAR:
--   * THE CRUSH, THE ZOMBIE EJECT AND A CAR DRIVING INTO HER FLANK WALK EVERY UNIT
--     (audit B1, B2): `inside` is RR_Body.trainContains and the eject is RR_Body.trainEject
--     -- singleplayer's own two functions, joint rule (JOINT_PASSABLE) included -- over
--     each unit's PHYSICAL pose (`u.rigid`, which applyPose writes for every unit, hers
--     too, before this pass runs). A zombie under a car dies like one under her, and is
--     on the driver's tally the same way (creditKill).
--   * THE OBSTACLE PROBE IS THE LEADING UNIT'S (audit B3): RR_Train.leadUnit -- forward
--     the front-most unit, in reverse the rear-most -- and the slab, the car probe and the
--     outward stop are measured by THAT unit's gauge. Backing a train with cars into a
--     buffer now stops it when the LAST CAR gets there (owner saw her do it on the testbed
--     2026-09-21: only she stopped).
--   * A CAR HAS NO COLLIDER CHAIN (audit B5, owner's decision 6): the chain is built for
--     the head unit alone. A player is held off a car by the keep-out clamp on his own
--     client (RR_MPClient.ejectLocalPlayer, trainEject), a zombie by the eject below, a
--     vehicle by every client's tile wall. If a second player can walk into a car on
--     the first one's screen, the chain comes back -- with a grid by the car's gauge,
--     which RR_Body does not have yet (segmentGrid is the locomotive's).
-- STEP 4c (2026-09-22): WHAT A STRIKE COSTS AND WHO COMES OFF IS PER UNIT TOO (audit B4, E9).
-- The unit that struck pays and the blow runs down the train x0.5 (RR_Train.debitTrain, her
-- share into her frame) -- stopHard, carImpact and the car written off at the nose alike. Who
-- comes off is RR_Train.hardImpact: her deterministic rule only when SHE struck, a leading car
-- at 8 m/s, the rest by the cascade, each car to its own side with its far end out, the state
-- written through RR_ServerTrain.ioFor (the car's own save, the `unit` event). The `impact`
-- event names the car that struck (`u`, absent for her) and the contact point (`x`/`y`), so a
-- client hears the crash at the car. There is no concrete BARRIER class on a server (it
-- flattens everything but rolling stock), so singleplayer's barrier strike has no counterpart.
--------------------------------------------------------------------------
local Wall = { segments = {} }   -- UNIT animal id -> { animal, along, lateral }[]

--------------------------------------------------------------------------
-- Collision.where(unitId) -> n, x, y, spread: WHERE THE CHAIN ACTUALLY IS.
--
-- Read from the ANIMALS, never from the pose we last wrote them (2026-08-22, defect
-- (D)). Standing beside a ghost that evening, `ghostReport` named sixteen collider
-- segments at (9214,14131) with the locomotive 256 tiles away -- and from a client
-- there is no telling whether the SERVER left them there or whether it moved its own
-- copies and this client was never told. `/rrdump` could not answer because it printed
-- nothing about the chain at all. Now it does, from the same side that owns them.
--
-- `spread` is the reason the count is not enough: a chain bunched into one square is a
-- chain that was built and never posed, and a chain strung 18 tiles along the body is a
-- healthy one. The first of those was on screen in the 22.08 reading and nobody could
-- say which it was.
--------------------------------------------------------------------------
function Collision.where(unitId)
    local segs = Wall.segments[unitId]
    if not segs or #segs == 0 then return 0 end
    local n, sx, sy = 0, 0, 0
    local minx, maxx, miny, maxy
    for _, seg in ipairs(segs) do
        local a = seg.animal
        local x, y
        if a then pcall(function() x, y = a:getX(), a:getY() end) end
        if x then
            n = n + 1; sx = sx + x; sy = sy + y
            if not minx or x < minx then minx = x end
            if not maxx or x > maxx then maxx = x end
            if not miny or y < miny then miny = y end
            if not maxy or y > maxy then maxy = y end
        end
    end
    if n == 0 then return 0 end
    local spread = math.max((maxx or 0) - (minx or 0), (maxy or 0) - (miny or 0))
    return n, sx / n, sy / n, spread
end

local function wallBreed()
    local adef = AnimalDefinitions and AnimalDefinitions.getDef("rr_collider")
    if not adef then return nil end
    local ok, breed = pcall(function() return adef:getRandomBreed() end)
    if ok then return breed end
    return nil
end

-- units(e): the consist, or the bare head for a record that predates M2 / was
-- built by something that does not know about units. Fail-safe by construction --
-- a missing list must cost the trailing cars their wall, never the locomotive hers.
local function units(e)
    if e and e.units and #e.units > 0 then return e.units end
    if e and e.animal then return { { id = e.id, animal = e.animal } } end
    return {}
end

local function buildChain(e, u)
    if not (u and u.animal and u.id ~= nil) then return end
    if Wall.segments[u.id] then return end
    local breed = wallBreed()
    if not breed then return end
    local cell = getCell()
    if not cell then return end
    local size = 0.7
    pcall(function() size = u.animal:getAnimalSize() end)
    local grid = RR.Body.segmentGrid(size)
    local segs = {}
    local px, py, pz = u.animal:getX(), u.animal:getY(), u.animal:getZ()
    for _, slot in ipairs(grid) do
        local animal
        local ok = pcall(function()
            animal = addAnimal(cell, math.floor(px), math.floor(py), math.floor(pz or 0), "rr_collider", breed)
        end)
        if ok and animal then
            pcall(function() animal:addToWorld() end)
                    -- Defect (N): NOT A COMBAT TARGET, and god mode is the FORCED overload.  A melee
            -- swing that lands on one of our animals on a connected client walks
            -- CombatManager -> HitReactionNetworkAI.CalcHitReactionWeapon -> calcHitDir ->
            -- getNextAnimationTranslationLength, which reads the TARGET's animation clips --
            -- a static one-bone mesh has none, the throw reaches IngameState.updateInternal
            -- and the client leaves the world in the same frame.  `setGodMod(true)` alone can
            -- NEVER have shielded it: the one-argument form is capability-gated and forces the
            -- flag to false for an animal.  Full note in RR_TrainEntity.suppressAI.
            pcall(function() animal:setExtraInfoFlag(CheatType.GOD_MODE, true) end)
            pcall(function() animal:setShootable(false) end)
            pcall(function() animal:setIsInvincible(true) end)
            pcall(function() animal:setExtraInfoFlag(CheatType.INVISIBLE, true) end)
            -- Stop the player tripping/failing over the segments (SP did the same:
            -- overlapping several segments at once would otherwise fire setBumpFall).
            pcall(function() animal:setNpc(true) end)
            pcall(function()
                local md = animal:getModData()
                md.rrWall = true
                -- rrWallLoco stays the TRAIN id so dropWalls still finds every
                -- segment of a train in one pass (including a previous session's,
                -- which is what that function is for). rrWallUnit records which
                -- unit it belongs to; nothing reads it yet, and a save written
                -- before M2 simply lacks it.
                md.rrWallLoco = e.id
                md.rrWallUnit = u.id
            end)
            segs[#segs + 1] = { animal = animal, along = slot.along, lateral = slot.lateral }
        end
    end
    Wall.segments[u.id] = segs
    print("[Railroader] wall segments: " .. tostring(#segs) .. " for unit " .. tostring(u.id)
          .. " of loco " .. tostring(e.id))
end

-- THE HEAD ONLY (step 4b, owner's decision 6). A chain round a car was built with the
-- LOCOMOTIVE's grid (segmentGrid is keyed to her render size), i.e. the wrong gauge -- and a
-- car needs none: see the header. A previous session's car chains still in the save are
-- removed by dropWalls (same rrWallLoco) and sweepOrphanWalls (not in a live chain).
function Collision.onSpawn(e)
    if not (e and e.animal) then return end
    local list = units(e)
    buildChain(e, list[RR.Body.headIndex(e)] or list[1])
end

-- wallSegmentsFor(u): read-only view of one unit's chain (diagnostics + the
-- harness). Not used by the sweep itself.
function Collision.wallSegmentsFor(u)
    return u and Wall.segments[u.id] or nil
end

local function pinChain(e, u)
    local segs = u and Wall.segments[u.id]
    if not segs then return end
    -- Each unit is pinned around ITS OWN pose (applyPose stamps u.pose every sim
    -- tick). The head falls back to e.pose so a record built without units still
    -- walls the locomotive.
    local pose = u.pose or e.pose
    if not pose then return end
    local fx, fy = pose.dirX or 0, pose.dirY or -1
    if fx == 0 and fy == 0 then fx, fy = 0, -1 end
    local rx, ry = -fy, fx
    for _, s in ipairs(segs) do
        local x = pose.x + s.along * fx + s.lateral * rx
        local y = pose.y + s.along * fy + s.lateral * ry
        safe("pinWall", function()
            s.animal:setX(x); s.animal:setY(y); s.animal:setZ(pose.z or 0)
            s.animal:setTargetAndCurrentDirection(fx, fy)
        end, e)
    end
end

local function pinWall(e)
    for _, u in ipairs(units(e)) do pinChain(e, u) end
end

-- A DERAILED LOCOMOTIVE STILL HAS TO CARRY HER CHAIN, and until 2026-08-21 she did not.
--
-- `pinWall` is called from `Collision.update`, and the server skips that entirely for a
-- derailed record -- so the sixteen invisible `rr_collider` segments stayed exactly where
-- they last were, strung along the ON-RAILS hull, while the locomotive slid 1.5 tiles
-- sideways and yawed away from them. They are real characters in the world, so the engine
-- went on shoving the player off them with `separate()` -- on ground he now walks over,
-- next to a locomotive that is visibly somewhere else.
--
-- Owner's report is the shape of that exactly (2026-08-21): *"it is not the FPS -- that
-- stays 55-60 -- the picture judders when the character MOVES, and only NEAR the derailed
-- loco; run away and it is smooth."* Three CPU samples say the same thing from the other
-- side: the client does LESS work while juddering (168% of a core against 214% when
-- clear) because it is being blocked rather than made to draw, and the SERVER halves --
-- 8.7% to 2.0% -- which is precisely the pinning it stopped doing.
--
-- Exposed rather than kept local because the derailed branch of the tick has to reach it,
-- and `Collision.update` is the wrong door: it would drag the crush and the obstacle sweep
-- in with it, and a wreck must run neither.
function Collision.pinWall(e)
    pinWall(e)
end

function Collision.removeWall(e)
    if not e then return end
    for _, u in ipairs(units(e)) do
        local segs = u.id ~= nil and Wall.segments[u.id]
        if segs then
            Wall.segments[u.id] = nil
            for _, s in ipairs(segs) do
                dropAnimal(s.animal)
            end
        end
    end
end

--------------------------------------------------------------------------
-- dropWalls(e): remove every rr_collider animal in the loaded cell that claims
-- this loco as its owner, whether or not it is part of the CURRENT chain.
-- Called before re-creating a fresh chain (restart adopt / chunk re-bind): a
-- PREVIOUS session's rr_collider segments are persisted in the save with the
-- same rrWallLoco, and if they are left alone they linger as invisible
-- blockers beside the re-created chain ("重启后原地留下碰撞箱").
--------------------------------------------------------------------------
function Collision.dropWalls(e)
    if not (e and e.id) then return end
    local cell = getCell()
    local list = cell and cell:getAnimals()
    if not list then return end
    for index = 0, list:size() - 1 do
        local w = list:get(index)
        local wm = w and w:getModData()
        if wm and wm.rrWall and wm.rrWallLoco == e.id then
            dropAnimal(w)
        end
    end
end

--------------------------------------------------------------------------
-- sweepOrphanWalls: remove rr_collider segments whose owner loco is gone (crash
-- leftovers, re-saves, deduped duplicates). MEMBERSHIP check, not just owner:
-- only the animals in the LIVE chains (Wall.segments) are ours -- after a
-- restart / re-bind, old-session rr_collider animals persist in the save with
-- the same rrWallLoco, and an owner-exists test would keep them forever as
-- invisible blockers. Called from RR_ServerTrain on start and periodically
-- alongside reacquire.
--------------------------------------------------------------------------
function Collision.sweepOrphanWalls()
    local cell = getCell()
    local animals = cell and cell:getAnimals()
    if not animals then return end
    local owned = {}
    for _, segs in pairs(Wall.segments) do
        for _, s in ipairs(segs) do
            local id
            if s.animal then pcall(function() id = s.animal:getAnimalID() end) end
            if id then owned[id] = true end
        end
    end
    local victims = {}
    for i = 0, animals:size() - 1 do
        local a = animals:get(i)
        local md = a and a:getModData()
        if md and md.rrWall then
            local id
            pcall(function() id = a:getAnimalID() end)
            if not (id and owned[id]) then victims[#victims + 1] = a end
        end
    end
    for _, a in ipairs(victims) do
        print("[Railroader] removing orphan wall segment " .. tostring(a:getAnimalID()))
        dropAnimal(a)
    end
end

-- A RECORD WITH NO ANIMAL IS ASKED NOTHING (2026-09-24: a standing cut whose first car LEFT the
-- loaded cell still gets its zombies ejected every tick, and `e.animal:getAnimalSize()` on its nil
-- animal threw inside this pcall EVERY TICK -- Kahlua prints a caught exception's whole stack, so it
-- was 20 MB of server log in half an hour, and a pcall is not an answer). 0.7 is every breed's size.
local function size(e)
    local a = e and e.animal
    if not a then return 0.7 end
    local v = 0.7
    pcall(function() v = a:getAnimalSize() end)
    return v
end

-- inside(e, obj) -> i, u, w : the unit of the TRAIN whose bbox holds the object (4b, audit
-- B1), with the object in that unit's frame; nil when none does. RR_Body.trainContains is
-- singleplayer's crush question; for a bare locomotive it is exactly the old Body.contains
-- over her pose. The circle test first (RR_Body.trainReach round her centre, as RR_Crush
-- culls) so a crowd far from the train costs one multiply per body.
local function nearTrain(e, x, y)
    local hp = RR.Body.trainPose(e)
    if not hp then return false end
    local r = RR.Body.trainReach(e, size(e)) + 2
    local dx, dy = x - hp.x, y - hp.y
    return dx * dx + dy * dy <= r * r
end

local function inside(e, obj)
    if not obj then return nil end
    local x, y = obj:getX(), obj:getY()
    if not nearTrain(e, x, y) then return nil end
    return RR.Body.trainContains(e, size(e), x, y)
end

-- reachCircle(e) -> cx, cy, r2 : nearTrain's circle, measured ONCE per sweep (2026-09-28, the
-- slow-server chase). The zombie list is the SERVER's whole list -- every loaded area of every
-- player -- and ejectZombies/crush walk it every sim step (60/s), ejectCut once per standing
-- cut. Measured with RR_Prof on the owner's run: those two sweeps were 97-99 % of a server
-- frame that had fallen to ~2 frames/s, because each zombie paid trainPose + trainReach +
-- a pcall'd getAnimalSize, and in ejectZombies an isDead closure and carHeld (every unit's
-- geometry) BEFORE the distance cull. Now a far zombie costs two getters and a multiply.
local function reachCircle(e)
    local hp = RR.Body.trainPose(e)
    if not hp then return nil end
    local r = RR.Body.trainReach(e, size(e)) + 2
    return hp.x, hp.y, r * r
end
Collision.reachCircle = reachCircle

-- unitCircles(e, out) -> out : ONE circle PER UNIT, {x1, y1, r1^2, x2, ...} (2026-09-28, second
-- pass). reachCircle is centred on HER and reaches the far end of the train, so with four cars
-- behind her it is ~70 tiles in radius -- 15 000 square tiles -- and in a horde hundreds of
-- zombies nowhere near a hull still paid the per-unit geometry, 60 times a second (RR_Prof:
-- step/trains>collision 13 ms a step in a crowd against 1 ms on empty track). A circle round
-- each unit (its centre-to-coupler half-length + the same 2-tile pad) holds every point any of
-- the tests below can answer yes for; the union is a few percent of the big one.
local function unitCircles(e, out)
    out = out or {}
    for k = #out, 1, -1 do out[k] = nil end
    local n = RR.Body.trainUnits(e)
    local sz = size(e)
    for i = 1, math.max(1, n) do
        local p = RR.Body.trainPose(e, n > 1 and i or nil)
        local g = RR.Body.trainGauge(e, n > 1 and i or nil, sz)
        if p then
            local r = ((g and g.hl) or 9) + 2
            out[#out + 1] = p.x; out[#out + 1] = p.y; out[#out + 1] = r * r
        end
    end
    return out
end
Collision.unitCircles = unitCircles

local function nearAny(C, x, y)
    for k = 1, #C, 3 do
        local dx, dy = x - C[k], y - C[k + 1]
        if dx * dx + dy * dy <= C[k + 2] then return true end
    end
    return false
end
Collision.nearAny = nearAny

-- impact(e, kind, downed, absV, derailed, wrecked, unit, x, y). STEP 4c (E9): `unit` is the index
-- of the unit that struck and (x, y) the contact point; the event carries `u` = that unit's animal
-- id (ABSENT when it is her -- the old event, byte for byte) and `x`/`y`, so a client plays the
-- crash AT THE CAR and at the contact, as singleplayer has since 2026-09-16 -- a car that meets a
-- railcar is a train's length from her emitter.
local function impact(e, kind, downed, absV, derailed, wrecked, unit, x, y)
    safe("impact", function()
        -- SPEED AND THE DERAIL FLAG TRAVEL WITH THE EVENT (2026-08-19). They did not, and
        -- the client answered with `Sound.hardImpact(e, 0, false)` -- a hardcoded zero.
        -- `Cfg.hardImpactLayers(absSpeed, derailed)` picks its layers from exactly those
        -- two, so every hit in multiplayer sounded like a shunt at walking pace and a
        -- derailment made no bang at all. A dedicated server has no audio, so anything the
        -- mix needs has to be data on the wire -- the same reason the crush's `downed`
        -- flag is here.
        local args = { id = e.id, kind = kind, v = absV, dr = derailed and true or false }
        -- THE SPEED FIX OF 2026-08-19 WAS MADE ON ONE CALLER AND THE OTHERS KEPT THE
        -- DEFECT. The note above is about `hard`; the three "vehicle" sites went on
        -- sending no speed at all, so `Cfg.hardImpactLayers(0, false)` picked its
        -- QUIETEST tier and a car rammed at 15 m/s on a dedicated server sounded like a
        -- shunt at walking pace -- reported as "the car has no destruction sound"
        -- (owner, 2026-08-23). They pass it now, and `wr` says the car was actually
        -- written off, which adds the derailment's own debris collapse on top.
        if wrecked then args.wr = true end
        -- v1.0.8: a DOWNED crush kill (body pulped on the ground) flags the event
        -- so every client can play the blood-splatter squelch -- a dedicated
        -- server has no audio, so the foley travels as data.
        if downed then args.downed = true end
        if unit and unit ~= RR.Train.headIndex(e) then
            local u = e.units and e.units[unit]
            if u and u.id ~= nil then args.u = u.id end
        end
        if x and y then args.x, args.y = x, y end
        sendServerCommand("RailroaderMP", "impact", args)
    end, e)
end
Collision.impactEvent = impact

local function aboard(e, p)
    local onlineId = p and p:getOnlineID()
    if onlineId and (onlineId == e.driver or (e.passengers and e.passengers[onlineId])) then return true end
    -- A man this train is HOLDING A SEAT FOR is not under it (2026-10-13, the paused-server
    -- death): he logs back in on the seat he left, and until the claim hands it back he is a
    -- body standing inside her hull. RR_ServerTrain seats him the same tick when he is at
    -- the seat; this is the belt for every other moment of a pending claim.
    if e._claims then
        local name
        pcall(function() name = p:getUsername() end)
        if name and e._claims[name] then return true end
    end
    -- run 4 #21: a man who has just jumped off this train is spared it until his copy here has
    -- caught up with where his client put him down (ServerTrain.jumpSpared)
    if RR.ServerTrain and RR.ServerTrain.jumpSpared and RR.ServerTrain.jumpSpared(e, p) then return true end
    -- Task 3.H W7b: a man walking on HER walkway (latched by his claim), or just jumped off her
    if RR.ServerLocoWalk and RR.ServerLocoWalk.spares and RR.ServerLocoWalk.spares(e, p) then return true end
    -- 5c-1: a man on a car's deck is IN it, not under it -- the footprint test is 2D
    return RR.ServerTrain and RR.ServerTrain.onDeck and RR.ServerTrain.onDeck(p) ~= nil or false
end

--------------------------------------------------------------------------
-- ejectTarget: nearest-hull-edge push for a body centre at (ox, oy) -- the SP
-- RR_Collider.ejectIntruders algorithm ported to the server (least penetration:
-- sideways vs off-the-end, EJECT_MARGIN). Returns nx, ny, or nil when the body
-- is not inside the oriented footprint. The keep-out box is inflated by
-- RR.Body.REPEL_EXTRA (zombies only -- this is the zombie sweep's eject target;
-- remote players are walled by the engine-phase segments, see pinWall).
-- CORRECTED 2026-09-28 (step 5d, audit Z7): this used to say "the server is authoritative for
-- remote players and zombies" -- it is not. A zombie is MOVED by the client that owns it, and a
-- position the server writes is overwritten by that owner's next packet (~100 ms, ENGINE_NOTES);
-- the owner's own clamp is RR_MPClient.ejectOwnedZombies. What a write here does is a brief yank.
-- The OWNER of a player likewise needs the client-side twin (RR_MPClient.ejectLocalPlayer).
--------------------------------------------------------------------------
-- STEP 4b (audit B2): the clamp is RR_Body.trainEject -- singleplayer's RR_Collider over every
-- unit, the joint rule with it (a body on a coupling goes BESIDE the train, never along it into
-- the next unit, and with JOINT_PASSABLE the gap between two hulls is open ground). For a bare
-- locomotive it is the arithmetic that stood here, line for line: the least-penetration face,
-- the target ON the test boundary (margin 0 -- the old +0.15 was the SP v1.0.2 sawtooth), and
-- the pad REPEL_EXTRA, which our RR_Body declines on purpose (nil = 0).
-- `sz` is her render size, read ONCE per sweep by the caller (run 4 #12: size() is a pcall'd Java call,
-- and it was paid per zombie).
local function ejectTarget(e, sz, ox, oy, oz)
    local pose = RR.Body.trainPose(e)
    if not pose then return nil end
    if oz ~= nil and (pose.z or 0) ~= nil and math.abs(oz - (pose.z or 0)) >= 1 then return nil end
    return RR.Body.trainEject(e, sz, ox, oy, RR.Body.REPEL_EXTRA or 0, 0)
end

--------------------------------------------------------------------------
-- ejectZombies: the wall at ANY speed. The server never spawned the invisible
-- rr_collider push segments, so without this a body stands inside the hull and
-- rides along (or walks straight through). crush() runs first and kills/knocks
-- down; this ejects whatever is still inside. TWO-PHASE like crush: setX changes
-- square membership and would invalidate the iteration.
--------------------------------------------------------------------------
-- carHeld(e, z): 5d (audit Z4) -- a zombie on one of this record's car decks at deck height, or on
-- the ground in front of an OPEN doorway, is the car's business (RR_CarBoarders on its owner holds
-- it there): the clamp would throw a boarder off the deck and the ones at the sill back to the pad
-- every tick. The server has no boarder state, so it asks the geometry -- RR_CarBoard.carHolds.
Collision.CAR_BOARDERS = true
Collision.carHeldSkips = 0
-- carHeldPrep(e, out) -> out: THE PER-UNIT HALF OF carHeld, measured ONCE per sweep (run 4 #12,
-- 2026-10-22). Every car's geometry, drawn pose, half-width and doors were re-derived for EVERY zombie
-- near the train -- and drawnPose builds a table each time -- while none of it can change inside one
-- sweep (a sweep moves bodies, never cars or doors). The rows are reused; the per-zombie half below is
-- the same questions in the same order.
local function carHeldPrep(e, out)
    out = out or {}
    out.n = 0
    local Int, Bd, D = RR.CarInterior, RR.CarBoard, RR.CarDoor
    out.off = not (Collision.CAR_BOARDERS and Int and Bd and D and Bd.carHolds)
    if out.off then return out end
    -- the server's copy of a zombie stands at z 0 (its z is a byte on the wire): a STANDING car's
    -- deck and a caboose's zones are judged by the plane (RR_CarBoard.carHolds `flat`)
    out.flat = Collision.CAR_FLAT and Collision.standing(e)
    local Eb = RR.EndBoard
    for i, u in ipairs(e.units or {}) do
        local g = Int.geom(u.kind)
        if g then
            local pose = D.drawnPose(RR.Body.trainPose(e, i), u.f == true)
            if pose then
                local hw = (RR.Consist and RR.Consist.halfWidth and RR.Consist.halfWidth(u, 1.5)) or 1.5
                local op, on = D.passable(u, 1), D.passable(u, -1)
                if Int.isEnd and Int.isEnd(g) and Eb then op, on = Eb.endOpen(u) end
                local k = out.n + 1
                local row = out[k] or {}
                out[k] = row
                row.g, row.pose, row.hw, row.op, row.on = g, pose, hw, op, on
                out.n = k
            end
        end
    end
    return out
end

local function carHeldWith(prep, e, z)
    if prep.off then return false end
    -- Task 3.F phase 8: a zombie RIDING a caboose (latched by RR_ServerEndBoard when it moved off)
    local SEB = RR.ServerEndBoard
    if SEB and SEB.latchedTo and SEB.latchedTo(e, z) then return true end
    -- Task 3.H W7e: a zombie on HER zones (by the plane) or riding her
    local SLW = RR.ServerLocoWalk
    if SLW and SLW.holdsZombie and SLW.holdsZombie(e, z) then return true end
    local x, y, zz = z:getX(), z:getY(), z:getZ()
    local Bd, Int = RR.CarBoard, RR.CarInterior
    for k = 1, prep.n do
        local r = prep[k]
        if Bd.carHolds(r.g, r.pose, x, y, zz, r.hw, r.op, r.on, Int, prep.flat) then
            return true
        end
    end
    return false
end

local function carHeld(e, z)
    return carHeldWith(carHeldPrep(e), e, z)
end
-- CAR_FLAT: false = the 5d rule (z within 0.2 of the deck), which never matches a server's copy
Collision.CAR_FLAT = true
function Collision.standing(e)
    if e.isCut then return true end
    local V = (RR.CarInterior and RR.CarInterior.C and RR.CarInterior.C.V_STAND) or 0.05
    return math.abs((e.drive and e.drive.v) or 0) < V
end
Collision.carHeld = carHeld

-- isDead / carHeld through pcall(f, args), not a closure a zombie (run 4 #12: v1.0.1's rule, met again on
-- the one loop that runs over a crowd sixty times a second)
local function zombieIsDead(z) return z:isDead() end

local function ejectBody(e)
    local cell = getCell()
    local zombies = cell and cell:getZombieList()
    if not zombies then return end
    local C = unitCircles(e, Collision._circE)
    Collision._circE = C
    if #C == 0 then return end
    local prep = carHeldPrep(e, Collision._heldPrep)
    Collision._heldPrep = prep
    local sz = size(e)
    local victims = {}
    for i = 0, zombies:size() - 1 do
        local z = zombies:get(i)
        local zx, zy
        if z then zx, zy = z:getX(), z:getY() end
        if z and nearAny(C, zx, zy) then
            local okD, d = pcall(zombieIsDead, z)
            local dead = true
            if okD then dead = d else noteErr(e, "zombieDead", d) end
            -- WHERE IT WOULD GO is asked BEFORE whether a car holds it (run 4 #12): a victim needs both
            -- answers, so the order cannot change who is moved -- and most of a crowd is outside every
            -- hull, where the first answer is a cheap no. `carHeldSkips` therefore counts the bodies a
            -- car kept that the clamp WOULD have moved (before, every live body near the train was asked).
            if not dead then
                local nx, ny = ejectTarget(e, sz, zx, zy, z:getZ())
                if nx then
                    local okH, h = pcall(carHeldWith, prep, e, z)
                    local held = false
                    if okH then held = h else noteErr(e, "carHeld", h) end
                    if held then
                        Collision.carHeldSkips = Collision.carHeldSkips + 1
                    else
                        victims[#victims + 1] = { z = z, nx = nx, ny = ny }
                    end
                end
            end
        end
    end
    for _, v in ipairs(victims) do
        safe("ejectZombie", function()
            v.z:setX(v.nx); v.z:setY(v.ny)
            v.z:setNextX(v.nx); v.z:setNextY(v.ny)
            -- v1.0.8 (SP EJECT_SYNC_LAST): re-stamp where it came FROM so nothing
            -- rolls back to a position inside the hull.
            v.z:setLastX(v.nx); v.z:setLastY(v.ny)
        end, e)
    end
end

-- ejectZombies(e): one sweep inside RR_Body's sweep memo (run 4 #12). The memo is opened and CLOSED
-- here around a pcall, so a sweep that throws cannot leave it open for a caller whose records have
-- moved since (RR_Body.sweepBegin's header). The failure is logged once per record, as safe() does.
local function ejectZombies(e)
    local B = RR.Body
    if B.sweepBegin then B.sweepBegin() end
    local ok, err = pcall(ejectBody, e)
    if B.sweepEnd then B.sweepEnd() end
    if not ok then noteErr(e, "ejectZombies", err) end
end

--------------------------------------------------------------------------
-- creditKill: put the body on the DRIVER's tally, as a car does (2026-08-19).
--
-- Naming a killer does NOT count him. The engine increments zombieKills in exactly
-- three places -- the weapon path (IsoGameCharacter:6205), onHitByVehicleApplyDamage
-- (:12752, i.e. BaseVehicle only) and the networked ADD_ZOMBIE_KILL change (:10665)
-- -- and in the two real ones the CALLER writes it just before the kill. Neither
-- dieNetwork nor Kill does it for us, so until now a driver could flatten a horde and
-- watch his counter stand still. The client half of this lives in RR_Crush.creditKill
-- and carries the long note; the two paths never both run (a connected client stands
-- down in RR_TrainEntity.onTick, this file stands down off a server).
--
-- TWO WRITES, and both are needed for the same reason vanilla's weapon path increments
-- on the server AND on the attacking client: they are different objects.
--   * setZombieKills on OUR copy -- the server's player, which is what it saves;
--   * sendObjectChange(ADD_ZOMBIE_KILL) -- the ONE thing that enum exists for. Nothing
--     in the engine or in vanilla Lua ever sends it (grep: it occurs only in
--     IsoObjectChange itself and in IsoGameCharacter's save/loadChange), so it is the
--     hook left for exactly this. ObjectChangePacket.write branches on IsoPlayer and
--     ships a PlayerID, and parseObjectChange type 1 resolves it back and calls
--     loadChange -> setZombieKills+1, so the number the DRIVER sees on his own screen
--     is the one that moves. Server-side only: sendObjectChange logs "can only be
--     called on the server" and does nothing on a client.
-- Counted only on the body actually being dead -- the kill above runs under `safe`
-- and a throw must not bill anybody -- and once per body, since a dead zombie leaves
-- the sweep on the next tick.
--------------------------------------------------------------------------
local function creditKill(e, killer, z)
    if not killer then return end
    local dead = true
    pcall(function() dead = z:isDead() end)
    if not dead then return end
    safe("creditKill", function()
        killer:setZombieKills(killer:getZombieKills() + 1)
        if IsoObjectChange then
            killer:sendObjectChange(IsoObjectChange.ADD_ZOMBIE_KILL)
        end
    end, e)
end

--------------------------------------------------------------------------
-- killZombie: on a DEDICATED SERVER a kill must go through z:dieNetwork() or the
-- clients never see the death (reference: Military Tool Kit server kills zombies
-- with zombie:dieNetwork(killer, nil, bGory, nil) -- "dieNetwork mata com
-- sincronização de rede"). z:Kill(nil,...) is the SP client path; server-side it
-- can throw OR silently leave the client unaware. We knock the body down, kill
-- through dieNetwork (crediting the driver when present), and belt-and-braces
-- force the networked death if the body is still alive.
--------------------------------------------------------------------------
-- v1.0.8 (SP v1.0.2): a DOWNED kill is always the gory one -- a wheel does not
-- need speed help (vanilla's car kills a prone body gory at any impact speed) --
-- and a body already on the floor is in the right pose: re-knocking it would
-- restart the fall under the wheels.
--------------------------------------------------------------------------
local function killZombie(e, z, speed, policy, downed)
    local function zombieDead()
        local dead = true
        pcall(function() dead = z:isDead() end)
        return dead
    end
    local killer
    if e.driver then
        safe("killZombieKiller", function() killer = getPlayerByOnlineID(e.driver) end, e)
    end
    local bGory = (downed and true) or speed >= policy.V_GORE
    local ok = safe("killZombie", function()
        if not downed then z:knockDown(false) end
        z:dieNetwork(killer, nil, bGory, nil)
    end, e)
    if not ok or not zombieDead() then
        safe("killZombieFallback", function()
            z:setHealth(0)
            z:dieNetwork(killer, nil, bGory, nil)
        end, e)
    end
    creditKill(e, killer, z)
end

--------------------------------------------------------------------------
-- isDown(z): is this zombie already on the ground (under the wheels rather than
-- against the frame)? Reads only REAL engine state -- the floor flag is an ANIM
-- event that lands late (staggerAndFall.xml SetOnFloor at TimePc 0.5), so keying
-- on isKnockedDown would collapse the knockdown tier into "everything dies";
-- keying on the floor spends the fall (a corner-clip can clear the footprint and
-- survive as a crawler -- the designed outcome).
--------------------------------------------------------------------------
local function isDown(z)
    local down = false
    pcall(function()
        down = z:isOnFloor() or z:isCrawling() or z:isGettingUp()
    end)
    return down and true or false
end

--------------------------------------------------------------------------
-- runOverFoley(z, speed, downed): vanilla run-over blood, applied JUST BEFORE
-- dieNetwork (the body is still alive, so its own emitter is still up). This is
-- the same call a car makes; it self-gates on speed, so a DOWNED kill is booked
-- at V_GORE -- the wheel does not care how slowly it arrived. The squelch sound
-- travels as the impact event's `downed` flag (a dedicated server has no audio);
-- each client plays it locally.
--------------------------------------------------------------------------
local function runOverFoley(z, speed, downed)
    local bloodV = downed and math.max(speed, (RR.Body.CRUSH.V_GORE or 8)) or speed
    pcall(function() z:addBloodFromVehicleImpact(bloodV) end)
end

local function crush(e, dt)
    local speed = math.abs(e.drive.v or 0)
    local policy = RR.Body.CRUSH
    -- v1.0.8 (SP v1.0.2): the rolling gate is V_ROLL, not V_MIN, with a
    -- ROLL_GRACE timer. Between V_ROLL and V_MIN the loco still runs over a body
    -- that is already DOWN (crushEffect -> "gib" at any rolling speed); it just
    -- is not fast enough to floor a standing one ("none" -> falls through to the
    -- keep-out eject exactly as before). Fully parked (and past the grace): no
    -- crush at all, and the stale contact set is dropped so the next real hit
    -- knocks down again instead of being skipped as "already struck".
    local rolling = speed >= policy.V_ROLL
    if rolling then
        e._rollGrace = Collision.ROLL_GRACE
    else
        local g = (e._rollGrace or 0) - (dt or 0)
        e._rollGrace = (g > 0) and g or 0
    end
    local grace = (not rolling) and (e._rollGrace or 0) > 0
    if not (rolling or grace) then
        e._struck = nil
        return
    end
    local cell = getCell()
    local zombies = cell and cell:getZombieList()
    if zombies then
        -- TWO-PHASE (crash fix, server log "Index N out of bounds for length N"):
        -- dieNetwork removes the zombie from the cell list immediately, so killing
        -- inside the iteration loop throws IndexOutOfBounds on the next get() and
        -- aborts crush every tick. Collect inside bodies first, then apply.
        local victims = {}
        local C = unitCircles(e, Collision._circC)
        Collision._circC = C
        local sz = size(e)
        for i = 0, (#C > 0 and zombies:size() or 0) - 1 do
            local z = zombies:get(i)
            local zx, zy
            if z then zx, zy = z:getX(), z:getY() end
            if z and nearAny(C, zx, zy) then
                local okD, d = pcall(zombieIsDead, z)          -- no closure a zombie (run 4 #12)
                local dead = true
                if okD then dead = d else noteErr(e, "zombieDead", d) end
                -- Task 3.F phase 8: a zombie riding a caboose lying is ON it, not under it
                local rides = RR.ServerEndBoard and RR.ServerEndBoard.latchedTo and RR.ServerEndBoard.latchedTo(e, z)
                -- Task 3.H W7e: ...and one riding HER lying (latched by RR_ServerLocoWalk when she moved off)
                if not rides and RR.ServerLocoWalk and RR.ServerLocoWalk.latchedTo then rides = RR.ServerLocoWalk.latchedTo(e, z) end
                if not dead and not rides and RR.Body.trainContains(e, sz, zx, zy) then victims[#victims + 1] = z end
            end
        end
        local struck = e._struck or {}
        local seen = {}
        for _, z in ipairs(victims) do
            local id
            pcall(function() id = z:getID() end)
            if id then seen[id] = true end
            local down = isDown(z)
            -- Inside the grace the loco has already stopped, so |v| alone would
            -- read "none". A body it stopped ON was still run over, so the DOWNED
            -- policy is evaluated at the threshold speed; standing bodies keep
            -- the real |v| and are therefore untouched by a standstill.
            local effAv = (down and grace) and policy.V_ROLL or speed
            local effect = RR.Body.crushEffect(effAv, down)
            -- V_KILL_ZOMBIE (above): no knockdown band on a server, it becomes a push.
            local vz = Collision.V_KILL_ZOMBIE
            if effect == "knockdown" and vz and speed >= vz then effect = "kill" end
            if effect == "kill" or effect == "gib" then
                runOverFoley(z, speed, down)
                killZombie(e, z, speed, policy, down)
                impact(e, "crush", down)
            elseif effect == "knockdown" then
                if not (id and struck[id]) then
                    if id then struck[id] = true end
                    safe("knockDown", function() z:knockDown(false) end, e)
                    impact(e, "crush", false)
                end
            end
        end
        -- Forget bodies no longer under the loco so a fresh contact re-triggers.
        for id in pairs(struck) do
            if not seen[id] then struck[id] = nil end
        end
        e._struck = struck
    end
    -- Players: only a standing-speed kill (V_KILL) can crush a player -- the
    -- downed tiers do not apply (a player is never knocked down by the loco).
    local players = getOnlinePlayers()
    if players and speed >= policy.V_KILL then
        for i = 0, players:size() - 1 do
            local p = players:get(i)
            if p and not aboard(e, p) and p:getHealth() > 0 and inside(e, p) then
                -- `transmitStats()` USED TO BE THE SECOND LINE HERE AND IT HAS NEVER
                -- EXISTED (2026-08-22). Not on IsoPlayer, not on IsoGameCharacter, not
                -- anywhere up the chain -- the string does not occur in a single class
                -- file of the shipped 42.20.2 jar (checked with tools/mp_spike/readclass.py
                -- and then by scanning every constant pool in projectzomboid.jar). So this
                -- block threw on EVERY player it ran over, from the fork onwards.
                --
                -- The kill itself was never in doubt: `setHealth(0)` is the line above and
                -- it runs first, which is why the beta evening of 2026-08-17 got its
                -- "Anna Karenina" while the log carried an error nobody read. What the
                -- throw cost was the log line, and the year of not knowing.
                --
                -- Deleted rather than replaced. Nothing verified does what it claimed to
                -- do, and inventing a sync call here would be the same mistake again --
                -- the death demonstrably reaches the victim's own client without it. IF a
                -- report ever says a crushed player stays alive on his own screen, THAT is
                -- when to go looking for a real sync, with the jar open.
                safe("playerKill", function()
                    p:setHealth(0)
                end, e)
                impact(e, "crush", false)
            end
        end
    end
    local animals = cell and cell:getAnimals()
    -- Still gated on V_MIN, NOT the sweep's V_ROLL: wild animals have no
    -- down/standing tiers -- anything in the box is roadkill, and an inching
    -- loco must not start killing deer.
    if animals and IsoDeadBody and speed >= policy.V_MIN then
        local victims = {}
        for i = 0, animals:size() - 1 do
            local a = animals:get(i)
            local t = a and a:getAnimalType() or ""
            if a and not a:isDead() and string.sub(t, 1, 3) ~= "rr_" and inside(e, a) then
                victims[#victims + 1] = a
            end
        end
        for _, a in ipairs(victims) do
            safe("roadkill", function()
                a:setIsRoadKill(true)
                a:addBloodFromVehicleImpact(speed)
                IsoDeadBody.new(a, false)
            end, e)
            impact(e, "crush", false)
        end
    end
end

--------------------------------------------------------------------------
-- smashBleed(obj) -- what breaking THIS costs the locomotive, out of the ONE shared rule
-- (RR.Obstacle.smashDv). It used to be the literal 0.98 written three times below -- a
-- second, hard-coded copy of DV.SMASH that nothing connected to the pure module, i.e. the
-- exact divergence this project has now paid for three times (RR_Crush against this file's
-- own downed-body tiers; `tractionMult` in defect (W); the derailed re-anchor in (BF)).
-- Left alone, grading vegetation in `shared/` would have made one tree on the rails cost
-- 0.4 % in singleplayer and 2 % on a server, for no reason anybody could have found later.
--------------------------------------------------------------------------
local function smashBleed(obj)
    local info = { kind = "other" }
    if instanceof(obj, "IsoTree") then
        info.kind, info.tree = "tree", true
        pcall(function() info.treeSize = obj:getSize() end)
    end
    return (RR.Obstacle and RR.Obstacle.smashDv(info)) or 0.02
end

local function breakObject(e, obj, sq)
    if instanceof(obj, "IsoThumpable") then
        safe("thumpable", function()
            obj:Damage(5000)
            obj:animalHit(e.animal)
        end, e)
    elseif instanceof(obj, "IsoDoor") then safe("door", function() obj:destroy() end, e)
    elseif instanceof(obj, "IsoWindow") then safe("window", function() obj:smashWindow() end, e)
    elseif instanceof(obj, "IsoTree") then safe("tree", function() obj:toppleTree(e.animal) end, e)
    else safe("removeObject", function() sq:transmitRemoveItemFromSquare(obj) end, e) end
end

--------------------------------------------------------------------------
-- blocksMovement(o): per-OBJECT solidity, the proven-safe B42 read (mirrors
-- RR_ObstacleSweep.blocksMovement). v1.0.3e: the old string read
-- props:has("solid") throws or fails on wall sprites in this build, which is
-- why the loco phased straight through map walls and player-built walls.
--------------------------------------------------------------------------
--------------------------------------------------------------------------
-- GATES: the server's half of RR_Obstacle's gate rule (owner, 2026-09-23). The DECISION
-- is the pure module's -- this only reads the world -- so a locomotive that goes through
-- an open gate in singleplayer goes through the same gate here. That symmetry is the
-- point of putting the rule in shared/: four times now this project has paid for a rule
-- fixed in a client file and missing from the server one (RR_Crush vs this file's crush
-- tiers, `tractionMult` in defect (W), the derailed re-anchor in (BF), the animal shield).
--
-- ONE THING THE CLIENT NEEDS AND THIS DOES NOT: the GATE.PAD that spares the fence
-- section beside the opening. The client probes CONTINUOUS points across the gauge, so
-- its outermost probe reaches a few centimetres past the opening into the neighbouring
-- square; this probes RR_Body.noseTilesBox, i.e. tile CENTRES, and a tile centre is never
-- within PAD of a boundary. Measured on the shipped numbers: crossing a correctly built
-- gate the server's slab takes the three middle squares and not the fence.
--------------------------------------------------------------------------
local function gateAt(sq)
    local out
    pcall(function()
        local objs = sq and sq:getObjects()
        if not objs then return end
        for oi = 0, objs:size() - 1 do
            local o = objs:get(oi)
            if o and (instanceof(o, "IsoDoor") or instanceof(o, "IsoThumpable")) then
                local sp = o:getSprite()
                local pr = sp and sp:getProperties()
                if pr then
                    local kind
                    if pr:has("DoubleDoor") then kind = "double"
                    elseif pr:has("GarageDoor") then kind = "garage" end
                    if kind then
                        local first
                        if kind == "double" then first = IsoDoor.getDoubleDoorObject(o, 1)
                        else                       first = IsoDoor.getGarageDoorFirst(o) end
                        local asq = first and first:getSquare()
                        if asq then
                            out = { kind = kind, open = o:IsOpen(), north = o:getNorth(),
                                    ax = asq:getX(), ay = asq:getY() }
                            return
                        end
                    end
                end
            end
        end
    end)
    return out
end

-- gatePass(sq, tx, ty, ctx) -> may she have this square because an open gate covers it?
local function gatePass(sq, tx, ty, ctx)
    local Obs = RR.Obstacle
    local G   = Obs and Obs.GATE
    if not (G and G.ENABLED and ctx) then return false end
    local gate = gateAt(sq)
    if not gate then return false end
    if not Obs.gatePassable(gate, ctx) then return false end
    return Obs.gateCovers(gate, tx + 0.5, ty + 0.5, 0)
end

local function blocksMovement(o)
    local blocks = false
    pcall(function()
        local pr = o and o:getProperties()
        if not pr then return end
        blocks = pr:has(IsoFlagType.solid) or pr:has(IsoFlagType.solidtrans)
              or pr:has(IsoFlagType.collideN) or pr:has(IsoFlagType.collideW)
    end)
    return blocks
end

--------------------------------------------------------------------------
-- hasRailSprite(sq): any industry_railroad_* sprite on the square (rail floor,
-- switches and metal railcar walls all carry the tileset prefix).
--------------------------------------------------------------------------
local function hasRailSprite(sq)
    local hit = false
    pcall(function()
        local objs = sq and sq:getObjects()
        if not objs then return end
        for oi = 0, objs:size() - 1 do
            local o = objs:get(oi)
            local sp = o and o:getSprite()
            local nm = sp and sp:getName()
            if nm and string.sub(nm, 1, 17) == "industry_railroad" then hit = true; return end
        end
    end)
    return hit
end

--------------------------------------------------------------------------
-- railcarStandIn(sq, obj): rolling stock, or the wall sprites the dev/builders
-- use to SIMULATE parked freight cars on the rails (SP railcarOn): an
-- industry_railroad_* blocking body, or a carpentry_01_16 boxcar wall standing
-- on a rail square. Everything else that blocks is flattened, not stopped.
--------------------------------------------------------------------------
local function railcarStandIn(sq, obj)
    local sp = obj and obj:getSprite()
    local nm = sp and sp:getName()
    if not nm then return false end
    if string.sub(nm, 1, 17) == "industry_railroad" then return true end
    if nm == "carpentry_01_16" then return hasRailSprite(sq) end
    return false
end

-- trainIO(e): the server's RR_Train adapter (RR_ServerTrain.ioFor -- the save, the `unit` event,
-- the dice, the wreck sound). Read at call time: this file loads before RR_ServerTrain.
local function trainIO(e)
    local ST = RR.ServerTrain
    return (ST and ST.ioFor) and ST.ioFor(e) or nil
end

-- stopHard(e, lead, cx, cy). STEP 4c (audit B4): THE UNIT THAT STRUCK PAYS, AND THE BLOW RUNS DOWN
-- THE TRAIN -- RR_Train.debitTrain (x0.5 per unit away from `lead`, both ways; her share into her
-- FRAME through RR_Condition.strike). Who comes off is RR_Train.hardImpact: HER deterministic rule
-- only when she struck, a leading car deterministically at 8 m/s, the rest by the cascade's
-- shrinking chance, each car to its own side (the accordion) with its far end out. Singleplayer's
-- HARD block, line for line. With no cars it is exactly the old rule. `lead` defaults to her.
local function stopHard(e, lead, cx, cy)
    local speed = math.abs(e.drive.v or 0)
    e.drive.v = 0
    local hi = RR.Train.headIndex(e) or 1
    lead = lead or hi
    local io = trainIO(e)
    RR.Train.debitTrain(e, lead, RR.Obstacle.impactDamage(RR.Obstacle.CLASS.HARD, speed), io)
    local wasDerailed = e.derailed
    -- whose car was ALREADY off before this strike: a rider's "derailed" is his own car's (2026-10-23)
    local CI = RR.CrewInjury
    local carsWere = CI and CI.wasDerailed and CI.hurts(speed) and CI.wasDerailed(e) or nil
    local willDerail = (lead == hi)
        and RR.Obstacle.shouldDerailImpact(RR.Obstacle.CLASS.HARD, speed, e.engine and e.engine.frame) or false
    willDerail = RR.Train.hardImpact(e, lead, speed, willDerail, io)
    if willDerail then
        e.derailed = true
        -- v1.0.5 (derail = dead engine): kill the prime mover the tick the loco
        -- leaves the rails, so the state stream carries engineOn=false and every
        -- client silences the engine hum on the wreck. Matches the SP rule
        -- (RR_TrainEntity.derail); before this an MP wreck sat there idling.
        if e.engine and RR.Engine and RR.Engine.stop then
            pcall(function() RR.Engine.stop(e.engine) end)
        end
        -- ...and PUT HER WHERE A WRECK GOES. Setting the flag was all this did until
        -- 2026-08-19, which left her stopped square on the rails with DERAILED under the
        -- panel (owner, in game). See ServerTrain.wreck.
        if RR.ServerTrain and RR.ServerTrain.wreck then
            pcall(function() RR.ServerTrain.wreck(e) end)
        end
    end
    -- THE CREW (RR_CrewInjury): a full stop from `speed`, a quarter more if this strike
    -- is what took her off the rails. Every tick she leans on the railcar afterwards
    -- starts from rest, under the threshold, so it bites once per contact.
    if RR.CrewInjury and RR.CrewInjury.hurtCrew and RR.CrewInjury.hurts(speed) then
        RR.CrewInjury.hurtCrew(RR.CrewInjury.crewOnline(e), speed,
            (e.derailed and not wasDerailed) and true or false, "hard impact")
        -- ...and whoever rides her CARS (2026-10-23): the same stop, no cab round him.
        local ST = RR.ServerTrain
        if RR.CrewInjury.deckRidersOnline and ST and ST.decks then
            local riders, idx = RR.CrewInjury.deckRidersOnline(e, ST.decks)
            RR.CrewInjury.hurtRiders(e, riders, idx, carsWere, speed, "hard impact, riding a car")
        end
        -- Task 3.H W7d: whoever walks on HER, no cab round him
        if RR.ServerLocoWalk and RR.ServerLocoWalk.hurtWalkers then
            RR.ServerLocoWalk.hurtWalkers(e, speed, (e.derailed and not wasDerailed) and true or false, "hard impact")
        end
    end
    -- The speed is the one captured at the top, BEFORE `e.drive.v` was zeroed -- the
    -- sound tier is chosen from it, and reading it after would always say "stopped".
    impact(e, "hard", nil, speed, e.derailed and true or false, nil, lead, cx, cy)
end
-- STEP 4e: a train that meets a standing cut and may not couple (no permit, a train too long, a
-- lying cut met faster than a walk, a car not streamed in) or meets it at 8 m/s and over stops AS
-- AT A BUFFER -- RR_ServerTrain's coupling asks THIS function, singleplayer's shape (RR_Cuts.meet
-- hands its stop to RR_TrainEntity's HARD block), so a cut is not a second copy of the HARD rule.
Collision.stopHard = stopHard

-- vehicleAhead(e, pose, sign, g): the car probe half a tile past the coupler face of the unit
-- whose pose and gauge are handed in -- the LEADING unit (4b, B3); `g.hl`/`g.wl` are her
-- Body.extents halves when she leads, so a bare locomotive probes exactly where she did.
local function vehicleAhead(e, pose, sign, g)
    local hl, hwl = g.hl, g.wl
    local fx, fy = pose.dirX or 0, pose.dirY or -1
    local rx, ry = -fy, fx
    local cell = getCell()
    if not cell then return nil end
    for _, lateral in ipairs({ 0, hwl, -hwl }) do
        local x = math.floor(pose.x + fx * sign * (hl + 0.5) + rx * lateral)
        local y = math.floor(pose.y + fy * sign * (hl + 0.5) + ry * lateral)
        local sq = cell:getGridSquare(x, y, math.floor(pose.z or 0))
        local car
        if sq then safe("vehicleContainer", function() car = sq:getVehicleContainer() end, e) end
        if car then return car end
    end
    return nil
end

--------------------------------------------------------------------------
-- carSeen(e, car): has this car object already been wrecked? Keyed by the car
-- OBJECT (Kahlua == is reliable for the same Java vehicle); a wreck's REPLACED
-- object is latched too (setSmashed returns a fresh vehicle). The list lives
-- only while the car is in the probe -- obstacle() clears it when the car clears.
--------------------------------------------------------------------------
local function carSeen(e, car)
    if not e._hitCars then return false end
    for i = 1, #e._hitCars do
        if e._hitCars[i] == car then return true end
    end
    return false
end

--------------------------------------------------------------------------
-- carAlong(e, car): the car's speed projected on the loco's forward axis
-- (m/s, + = moving WITH the loco). getCurrentSpeedKmHour is signed server-side
-- (official server scripts use it); the heading is a coarse IsoDirections
-- projection. Returns 0 for a parked car (dot term vanishes either way).
--------------------------------------------------------------------------
local function carAlong(e, car)
    local kmh = 0
    safe("carSpeed", function() kmh = car:getCurrentSpeedKmHour() or 0 end, e)
    local vc = (kmh or 0) / 3.6
    local fx, fy = e.pose.dirX or 0, e.pose.dirY or -1
    local dot = 0
    pcall(function()
        local dir = car:getDir()
        local ddx, ddy
        if     dir == IsoDirections.N  then ddx, ddy = 0, -1
        elseif dir == IsoDirections.NE then ddx, ddy = 0.7071, -0.7071
        elseif dir == IsoDirections.E  then ddx, ddy = 1, 0
        elseif dir == IsoDirections.SE then ddx, ddy = 0.7071, 0.7071
        elseif dir == IsoDirections.S  then ddx, ddy = 0, 1
        elseif dir == IsoDirections.SW then ddx, ddy = -0.7071, 0.7071
        elseif dir == IsoDirections.W  then ddx, ddy = -1, 0
        elseif dir == IsoDirections.NW then ddx, ddy = -0.7071, -0.7071
        end
        if ddx then dot = ddx * fx + ddy * fy end
    end)
    return vc * dot
end

--------------------------------------------------------------------------
-- relSpeed(e, car): closing speed along the rail axis (m/s). When the heading
-- probe failed (dot == 0), fall back to the worst case |loco| + |car| -- never
-- UNDER-damages; a parked car still resolves to exactly |loco speed|.
--------------------------------------------------------------------------
local function relSpeed(e, car)
    local vt = e.drive.v or 0
    local along = carAlong(e, car)
    if along == 0 then
        local kmh = 0
        safe("carSpeed", function() kmh = car:getCurrentSpeedKmHour() or 0 end, e)
        return math.abs(vt) + math.abs(kmh or 0) / 3.6
    end
    return math.abs(vt - along)
end

--------------------------------------------------------------------------
-- carImpactFrac(relS): fraction of the CAR's condition lost, 0 below a 5 km/h
-- crawl -> 1.0 (full wreck) at a 60 km/h closing speed. The loco is 110 t; the
-- car takes almost all of a collision's energy, so its curve is much steeper
-- than the loco's VEHICLE impactDamage (which stays 1-3%).
--------------------------------------------------------------------------
local function carImpactFrac(relS)
    local v = relS or 0
    if v <= 5 / 3.6 then return 0 end
    local t = math.min(1, (v - 5 / 3.6) / ((60 - 5) / 3.6))
    return t
end

--------------------------------------------------------------------------
-- carImpact(e, car, relS): apply ONE relative-speed impact to both vehicles --
-- the loco debits its condition through RR.Obstacle.impactDamage(VEHICLE, relS);
-- the car loses carImpactFrac of EVERY part's condition (full wreck at/above the
-- 60 km/h tier: setSmashed + parts to 0, the old behaviour). Impact event once.
-- Returns the (possibly NEW, setSmashed-replaced) car for the latch.
--------------------------------------------------------------------------
-- 4c (B4): `unit` is the unit the car hit (the leading one on the nose probe, the one
-- trainContains named in the body); it pays and the blow runs down the train (debitTrain).
local function carImpact(e, car, relS, unit)
    local dmg = RR.Obstacle.impactDamage(RR.Obstacle.CLASS.VEHICLE, relS) or 0
    if dmg > 0 then
        RR.Train.debitTrain(e, unit or RR.Train.headIndex(e) or 1, dmg, trainIO(e))
    end
    local frac = carImpactFrac(relS)
    local target = car
    if frac >= 1 then
        local newCar = car
        safe("smashed", function() newCar = car:setSmashed("Front") or car end, e)
        target = (newCar ~= nil and newCar ~= car) and newCar or car
        if target == car then
            for i = 0, car:getPartCount() - 1 do
                local part = car:getPartByIndex(i)
                safe("part", function() part:setCondition(0) end, e)
            end
        end
    elseif frac > 0 then
        for i = 0, car:getPartCount() - 1 do
            local part = car:getPartByIndex(i)
            safe("part", function()
                part:setCondition(math.max(0, (part:getCondition() or 0) * (1 - frac)))
            end, e)
        end
    end
    local cx, cy
    pcall(function() cx, cy = car:getX(), car:getY() end)
    impact(e, "vehicle", nil, relS, false, frac >= 1, unit, cx, cy)
    return target
end

--------------------------------------------------------------------------
-- stopCar(e, car): cancel a MOVING car's velocity with an impulse outward from
-- the loco body (least-penetration edge -- the same choice as ejectTarget), so a
-- car driving into the loco is stopped and pushed clear. A MOVING car's Bullet
-- body is ACTIVE, so unlike the parked-car case the impulse actually lands.
-- Re-applied every tick by the callers while the car stays against the loco.
--------------------------------------------------------------------------
-- 4b: `i` is the UNIT the car is against (the one trainContains named, or the leading unit
-- on the nose probe), so the push is outward from THAT body, measured by its own gauge. nil =
-- her, whose gauge is her Body.extents halves exactly as before.
local function stopCar(e, car, i)
    local kmh = 0
    safe("carSpeed", function() kmh = car:getCurrentSpeedKmHour() or 0 end, e)
    local vc = math.abs(kmh or 0) / 3.6
    if vc <= 0.4 then return end                    -- parked/creep: nothing to stop
    local pose = RR.Body.trainPose(e, i)
    local g = RR.Body.trainGauge(e, i, size(e))
    if not (pose and g) then return end
    local mass = 1000
    safe("carMass", function() mass = car:getFudgedMass() or 1000 end, e)
    local fx, fy = pose.dirX or 0, pose.dirY or -1
    if fx == 0 and fy == 0 then fx, fy = 0, -1 end
    local rx, ry = -fy, fx
    local hl, hw = g.hl, g.wl
    local bias = RR.Body.LAT_BIAS or 0
    local ox, oy, oz
    safe("carPos", function() ox, oy, oz = car:getX(), car:getY(), car:getZ() end, e)
    if not ox then return end
    local dx, dy = ox - pose.x, oy - pose.y
    local pf = dx * fx + dy * fy
    local pr = dx * rx + dy * ry - bias
    local nx, ny
    if (hw - math.abs(pr)) <= (hl - math.abs(pf)) then
        nx, ny = ((pr >= 0) and 1 or -1) * rx, ((pr >= 0) and 1 or -1) * ry
    else
        nx, ny = ((pf >= 0) and 1 or -1) * fx, ((pf >= 0) and 1 or -1) * fy
    end
    safe("carStop", function()
        car:applyImpulseGeneric(ox, oy, oz, nx, ny, 0, mass * vc * 1.2)
    end, e)
end

--========================================================================
-- M6 -- DESTROYING A CAR ON THE CROSSING.
--
-- The decision, its measurements and the mode divergence it accepts are in
-- RR_Wreck's header and in docs/MULTIPLAYER_ORIGIN.md §9. Everything here is the
-- engine half: drop the wreckage, empty the containers, kill whoever is in it, and
-- then hand the car to permanentlyRemove(), which is the one operation on a
-- BaseVehicle a server is allowed to perform and have stick.
--
-- ORDER IS LOAD-BEARING AND EACH STEP IS A MEASUREMENT, NOT A PRECAUTION:
--   1. occupants  -- permanentlyRemove EXITS them ALIVE (measured, MP_TESTBED §3),
--                    standing where the car was, i.e. under the locomotive with
--                    their fate left to the crush sweep on the next tick. That is
--                    not a rule anybody chose; kill them here, explicitly.
--   2. spill      -- container contents die WITH the car (also measured). Quietly
--                    eating a player's loot is not part of any of this.
--   3. debris     -- vanilla's own burnt-car table, one pass.
--   4. remove     -- and it replicates by itself; we relay nothing.
--========================================================================

-- dropAt(e, x, y, z, i, n, item, type): put one thing on the ground `i` of `n` along
-- the body, using the pure scatter. `item` (an InventoryItem, for spilled cargo) wins
-- over `type` (a string, for rolled debris). A square that does not resolve falls back
-- to the impact square rather than dropping the object on the floor of the world.
local function dropAt(e, cx, cy, cz, i, n, item, itype, fallbackSq)
    local fx, fy = 0, -1
    if e and e.pose then fx, fy = e.pose.dirX or 0, e.pose.dirY or -1 end
    local dx, dy = RR.Wreck.scatter(i, n, fx, fy)
    local wx, wy = cx + dx, cy + dy
    local tx, ty = math.floor(wx), math.floor(wy)
    -- AddWorldInventoryItem's x/y are IN-SQUARE offsets in [0,1), so the fractional
    -- part of the scattered world position is exactly what it wants: the item lands
    -- where the geometry put it rather than in the corner of a tile.
    local ox, oy = wx - tx, wy - ty
    local sq
    safe("wreckSquare", function() sq = getCell():getGridSquare(tx, ty, math.floor(cz or 0)) end, e)
    if not sq then
        -- The scattered tile is not loaded (the far end of a six-tile spread can sit
        -- in a chunk nobody is standing in). Fall back to the impact square, middled
        -- rather than offset, so the piece exists somewhere real instead of nowhere.
        sq, ox, oy = fallbackSq, 0.5, 0.5
    end
    if not sq then return false end
    local ok = false
    safe("wreckDrop", function()
        if item then sq:AddWorldInventoryItem(item, ox, oy, 0.0)
        else sq:AddWorldInventoryItem(itype, ox, oy, 0.0) end
        ok = true
    end, e)
    return ok
end

-- killOccupants(e, car): the driver and every passenger, before the removal.
-- Same two calls the crush pass already uses on a player caught under the hull
-- (setHealth(0) + transmitStats) -- one shape for "the locomotive killed you", so a
-- server operator reading a death has one behaviour to understand rather than two.
local function killOccupants(e, car)
    local victims = {}
    local function add(ch)
        if not ch then return end
        for _, v in ipairs(victims) do if v == ch then return end end
        victims[#victims + 1] = ch
    end
    -- getCharacter(seat) is the vanilla accessor (ISVehicleMenu, ISEnterVehicle) and
    -- is present in the shipped 42.20.2 jar; the Passenger struct's `character` field
    -- is not something Lua is meant to reach into. Seat 0 IS the driver's, so getDriver
    -- and the loop overlap -- hence the dedup, which is not defensive tidiness: the
    -- count goes in the log line and a doubled one would misdescribe the event.
    safe("wreckDriver", function() add(car:getDriver()) end, e)
    safe("wreckPassengers", function()
        local n = car:getMaxPassengers() or 0
        for i = 0, n - 1 do add(car:getCharacter(i)) end
    end, e)
    local killed = 0
    for _, ch in ipairs(victims) do
        local alive = true
        pcall(function() alive = (ch:getHealth() or 0) > 0 end)
        if alive then
            -- The guarded twin of the call deleted above, and the guard is the
            -- interesting part: somebody already suspected `transmitStats` might not be
            -- there and wrote `if ch.transmitStats then` HERE while leaving the other
            -- site bare. So one copy threw loudly for a year and the other was a silent
            -- no-op, and neither told anybody the method does not exist. A guard around
            -- a call you are unsure of hides the answer; reading the jar gives it.
            safe("wreckKill", function()
                ch:setHealth(0)
            end, e)
            killed = killed + 1
        end
    end
    return killed
end

-- spillContents(e, car, cx, cy, cz, sq): every item in every part container, laid out
-- along the body. Walks the container by INDEX into a copy first -- dropping mutates
-- the list being walked, which is the trap the removal spike hit and recorded.
local function spillContents(e, car, cx, cy, cz, sq)
    local loot = {}
    local parts = 0
    safe("wreckParts", function() parts = car:getPartCount() or 0 end, e)
    for i = 0, parts - 1 do
        local part, cont
        safe("wreckPart", function() part = car:getPartByIndex(i) end, e)
        if part then safe("wreckCont", function() cont = part:getItemContainer() end, e) end
        if cont then
            local items, n = nil, 0
            safe("wreckItems", function() items = cont:getItems(); n = items and items:size() or 0 end, e)
            for k = 0, n - 1 do
                local it
                safe("wreckItem", function() it = items:get(k) end, e)
                if it then loot[#loot + 1] = { item = it, cont = cont } end
            end
        end
    end
    for i, row in ipairs(loot) do
        if dropAt(e, cx, cy, cz, i, #loot, row.item, nil, sq) then
            safe("wreckRemove", function() row.cont:Remove(row.item) end, e)
        end
    end
    return #loot
end

--------------------------------------------------------------------------
-- destroyCar(e, car, relS) -> true if the car was removed.
-- Called from the two places a car and a locomotive meet -- the nose probe and the
-- body overlap -- so a car that drives into her flank at speed is destroyed by the
-- same rule that destroys one she runs into. The reverse griefing case is accepted
-- and is deliberate: she also deletes a car parked too close, which is what makes
-- the drawn gauge load-bearing.
--------------------------------------------------------------------------
local function destroyCar(e, car, relS)
    local policy = RR.Body.CRUSH or {}
    if not RR.Wreck.destroys(relS, policy.V_KILL) then return false end
    local cx, cy, cz, sq
    safe("wreckPos", function() cx, cy, cz = car:getX(), car:getY(), car:getZ() end, e)
    safe("wreckSq", function() sq = car:getSquare() end, e)
    if not (cx and sq) then return false end
    local killed = killOccupants(e, car)
    local spilled = spillContents(e, car, cx, cy, cz, sq)
    local debris = RR.Wreck.rollDebris(function(n) return ZombRand(n) end)
    for i, t in ipairs(debris) do dropAt(e, cx, cy, cz, i, #debris, nil, t, sq) end
    local removed = false
    safe("wreckRemove", function() car:permanentlyRemove(); removed = true end, e)
    if removed then
        print(string.format(
            "[Railroader] car DESTROYED at (%.1f, %.1f) by loco %s at %.2f m/s"
            .. " -- %d occupant(s) killed, %d item(s) spilled, %d piece(s) of debris",
            cx, cy, tostring(e and e.id), relS or 0, killed, spilled, #debris))
    end
    return removed
end

--------------------------------------------------------------------------
-- eachVehicle(cell, fn): iterate every vehicle in the cell, whatever
-- collection IsoCell.getVehicles() returns in this B42 build. 42.16 and
-- earlier returned an ArrayList (size/get(i)); since 42.17 it returns a
-- java.util.Set, which has NO get(i) -- the old `vehicles:get(i)` loop threw
-- "Object tried to call nil in pcall" every tick a loco was active. Support
-- both shapes (plus a plain Lua-table fallback), all through pcall.
--------------------------------------------------------------------------
local function eachVehicle(cell, fn)
    if not (cell and cell.getVehicles and fn) then return end
    local ok, vehicles = pcall(function() return cell:getVehicles() end)
    if not ok or not vehicles then return end
    if vehicles.size and vehicles.get then
        -- size()/get(i) on the cell's own ArrayList cannot throw for 0..size-1; the per-car closures
        -- this used to build were the bulk of a sweep's cost in a town (run 4 #12)
        local okN, n = pcall(vehicles.size, vehicles)
        if not okN then return end
        for i = 0, (n or 0) - 1 do
            local okV, v = pcall(vehicles.get, vehicles, i)
            if okV and v then fn(v) end
        end
        return
    end
    if vehicles.iterator then
        local it
        pcall(function() it = vehicles:iterator() end)
        if it and it.hasNext and it.next then
            while true do
                local has = false
                pcall(function() has = it:hasNext() end)
                if not has then break end
                local v
                pcall(function() v = it:next() end)
                if v then fn(v) end
            end
            return
        end
    end
    if type(vehicles) == "table" then
        for _, v in pairs(vehicles) do
            if v then fn(v) end
        end
    end
end

--------------------------------------------------------------------------
-- bodyCarSeen(e, car): has this car already been damaged for the current overlap?
--
-- MOVED ABOVE ITS CALLER IN M6, AND THAT IS A BUG FIX RATHER THAN TIDYING. It was
-- declared with `local function` BELOW carBodyHit, so inside carBodyHit the name was
-- not a local in scope and compiled as a GLOBAL read -- nil at run time. The first car
-- ever to overlap a locomotive's body on a server therefore threw "attempt to call a
-- nil value (global 'bodyCarSeen')" inside the safe() wrapper, which prints once per
-- locomotive and then swallows it: no impact damage, no outward stop, for the whole
-- session. It has been in the tree since M1 and nothing could have caught it -- the
-- nose probe (the path every test drives) never reaches this function, and a car
-- driving into the FLANK of a parked locomotive is the one case only a second player
-- can arrange. Found while wiring the M6 removal into the same call site.
--------------------------------------------------------------------------
local function bodyCarSeen(e, car)
    if not e._bodyCars then return false end
    for i = 1, #e._bodyCars do
        if e._bodyCars[i] == car then return true end
    end
    return false
end

--------------------------------------------------------------------------
-- carBodyHit(e): a car that DRIVES INTO the loco BODY (side/rear -- the nose
-- probe only covers ahead). Damage once per car (latch); the outward stop
-- re-applies every tick while the car overlaps and is still moving, so it can
-- never push through. The latch clears when no car overlaps the body.
--------------------------------------------------------------------------
local function carBodyHit(e)
    local cell = getCell()
    if not cell then return end
    local any = false
    local gone = {}
    -- ONE CULL PER SWEEP, NOT A TRAIN'S GEOMETRY PER CAR (run 4 #12, 2026-10-22, the fourth solo run). This
    -- walks EVERY vehicle the server has loaded, sixty times a second, and each one paid three pcall
    -- closures in eachVehicle plus nearTrain's trainPose + trainReach + size: driving into a town nobody
    -- had streamed, `step/trains>collision>carbody` went from 29 ms to 2.4 s in twenty seconds (worst 63 ms
    -- a step) and the server fell to 7.8 frames/s. Now a far car costs two getters and the per-unit circles
    -- ejectBody already uses -- which hold every point trainContains can answer yes for, so the cars that
    -- reach `inside` are the same and every decision below is unchanged. Collision.CARBODY_CULL = false ->
    -- the old walk, for an A/B.
    local C
    if Collision.CARBODY_CULL ~= false then
        C = unitCircles(e, Collision._circV)
        Collision._circV = C
        if #C == 0 then return end
    end
    eachVehicle(cell, function(v)
        if C and not nearAny(C, v:getX(), v:getY()) then return end
        local unit = inside(e, v)
        if unit then
            -- M6: at or above V_KILL the car is destroyed rather than merely dented,
            -- and that is checked BEFORE the damage/latch bookkeeping -- there is no
            -- point smashing parts on an object about to stop existing, and a latch
            -- entry pointing at a removed vehicle is a stale handle we would carry
            -- for as long as the loco sat there. Note that eachVehicle is walking the
            -- cell's own collection, so the removal is deferred to after the walk.
            if RR.Wreck.destroys(relSpeed(e, v), (RR.Body.CRUSH or {}).V_KILL) then
                gone[#gone + 1] = v
                return
            end
            any = true
            if not bodyCarSeen(e, v) then
                local rs = relSpeed(e, v)
                if rs > 0.3 then
                    local target = carImpact(e, v, rs, unit)
                    e._bodyCars = e._bodyCars or {}
                    e._bodyCars[#e._bodyCars + 1] = target or v
                    if target and target ~= v then e._bodyCars[#e._bodyCars + 1] = v end
                end
            end
            stopCar(e, v, unit)
        end
    end)
    for _, v in ipairs(gone) do
        local rs = relSpeed(e, v)
        -- destroyCar returning true IS the car being written off, so `wrecked` is not a
        -- guess here.
        if destroyCar(e, v, rs) then impact(e, "vehicle", nil, rs, false, true) end
    end
    if not any then e._bodyCars = nil end
end

-- isFuelStand(o): our bulk tank, by its tag. hasModData() FIRST (run 4 #12, 2026-10-22): this runs on
-- every object of the squares ahead of her nose, every sim step, and getModData() CREATES a table on
-- an object that has none (IsoObject.java:993) -- so a train handed one to every floor, rail and bush
-- along the line. The tag makes the tank's table non-empty, so the answer is the same.
local function isFuelStand(o)
    if not o:hasModData() then return false end
    local md = o:getModData()
    return (md and md.rrFuelStand) and true or false
end

local function obstacle(e)
    local speed = math.abs(e.drive.v or 0)
    local sign = (e.drive.v or 0) >= 0 and 1 or -1
    -- THE UNIT THAT GOES INTO THE OBSTACLE (4b, audit B3): RR_Train.leadUnit, the rule
    -- singleplayer's sweep asks -- forward the front-most unit, in reverse the rear-most.
    -- Everything below is measured off ITS physical pose and gauge; with no cars it is her,
    -- at her own numbers. What the strike COSTS is still hers alone (stopHard, carImpact):
    -- the unit that pays and the cascade are 4c.
    local lead = RR.Train.leadUnit(e, e.drive.v or 0)
    local lp = RR.Body.trainPose(e, lead)
    local lg = RR.Body.trainGauge(e, lead, size(e))
    if not (lp and lg) then return end
    -- Car probe runs at ANY speed (v1.0.3c): after the hard stop the loco sits at
    -- speed 0, but the next throttle tick would accelerate it INTO the car unless
    -- the hold is re-applied every tick. Probing before the speed gate keeps it.
    local car = vehicleAhead(e, lp, sign, lg)
    if car then
        -- M6: at or above V_KILL she does not stop at the car, she deletes it -- the
        -- rule the threshold states, *if it would kill a person it destroys a car*.
        -- The loco keeps her speed and rolls on, which is the whole point: below the
        -- threshold anybody could close the line by parking across it. She still pays
        -- for the hit (impactDamage on the VEHICLE class, through carImpact's own
        -- debit) before the wreck is cleared.
        local rs = relSpeed(e, car)
        if RR.Wreck.destroys(rs, (RR.Body.CRUSH or {}).V_KILL) then
            if destroyCar(e, car, rs) then
                -- She pays for the hit exactly once. The debit is inside the success
                -- branch on purpose: the fall-through below reaches carImpact, which
                -- debits the same class itself, and a locomotive charged twice for one
                -- car is a slow leak nobody would ever attribute to this line.
                local dmg = RR.Obstacle.impactDamage(RR.Obstacle.CLASS.VEHICLE, rs) or 0
                if dmg > 0 then RR.Train.debitTrain(e, lead, dmg, trainIO(e)) end
                impact(e, "vehicle", nil, rs, false, true, lead)
                e._hitCars = nil     -- the object is gone; a latch on it would be stale
                return
            end
            -- Removal refused (an API that is not there in this build): fall through
            -- to the hard stop rather than letting her phase through the car, which
            -- is the one outcome that reads as a broken mod.
        end
        -- First contact: ONE relative-speed impact (latched by object; a
        -- setSmashed-replaced car is latched too). While the car stays in the
        -- probe the loco HARD-STOPS at it -- the server cannot move a PARKED car
        -- (spike: setX reverts, impulse is dropped) -- and a MOVING car driving
        -- into the loco is stopped outward every tick (its body is active).
        if not carSeen(e, car) then
            local target = carImpact(e, car, relSpeed(e, car), lead)
            e._hitCars = e._hitCars or {}
            e._hitCars[#e._hitCars + 1] = target or car
            if target and target ~= car then e._hitCars[#e._hitCars + 1] = car end
        end
        stopCar(e, car, lead)
        e.drive.v = 0
        return
    end
    e._hitCars = nil   -- car cleared (towed/removed): re-arm the latch, release
    if speed <= 0.05 then return end
    local cell = getCell()
    if not cell then return end
    -- THE WHOLE WIDTH OF THE HULL, NOT ONE SQUARE (owner, 2026-09-14). This probed a single
    -- tile on the centreline, so on a server a fence or a row of concrete barriers lost its
    -- middle tile and the two outer ones stayed standing on the rails -- while singleplayer's
    -- sweep has always covered the drawn gauge. RR.Body.noseTiles is the slab just past the
    -- coupler, centreline first; one object is broken per square per tick, as before.
    local z = math.floor(lp.z or 0)
    -- the slab past the LEADING unit's coupler, as wide as its hull (g.hl / g.wh are her
    -- Body.extents / hullExtents halves when she leads -- RR_Body.noseTiles exactly)
    local tiles = RR.Body.noseTilesBox(lp, lg.hl, lg.wh, sign)
    -- The gate rule's context: the rail tangent at the leading unit, its centreline and
    -- its gauge half-width -- the same three numbers singleplayer's sweep hands the pure
    -- module, so both ends answer the same question about the same gate.
    local gctx = { dirX = lp.dirX, dirY = lp.dirY, cx = lp.x, cy = lp.y, halfW = lg.wh }
    local struck, hx, hy = false, nil, nil
    for ti = 1, #tiles do
        local t = tiles[ti]
        -- The old single probe's square. The fuel tank keeps its old rule exactly: it
        -- stops her only on the centreline, and a flank never breaks it -- it is the only
        -- diesel in the world.
        local centre = math.abs(t.w or 0) < 0.5
        local sq = cell:getGridSquare(t.x, t.y, z)
        local objects = sq and sq:getObjects()
        if objects then
            for i = 0, objects:size() - 1 do
                local obj = objects:get(i)
                if obj and isFuelStand(obj) then
                    if centre then stopHard(e, lead, t.x + 0.5, t.y + 0.5); return end
                    break
                end
                -- isThumpable() false = scenery on purpose (another mod's track): not a
                -- target, and not read further (RR_Obstacle.thumpableBreaks, the one rule).
                local inert = false
                if obj and instanceof(obj, "IsoThumpable") then
                    local flag
                    pcall(function() flag = obj:isThumpable() end)
                    inert = not RR.Obstacle.thumpableBreaks(flag)
                end
                local smash = obj and not inert and (instanceof(obj, "IsoThumpable") or instanceof(obj, "IsoDoor")
                    or instanceof(obj, "IsoWindow") or instanceof(obj, "IsoTree"))
                if obj and not smash and not inert then
                    local props = obj:getSprite() and obj:getSprite():getProperties()
                    smash = props and props:has("HitByCar")
                end
                -- AN OPEN GATE SHE IS ENTITLED TO DRIVE THROUGH IS NOT AN OBSTACLE
                -- (2026-09-23). Placed here rather than inside gateAt's own branch so a
                -- gate that is shut, not square to the rails, or whose opening is not on
                -- them falls through and is smashed exactly as it was.
                if smash and gatePass(sq, t.x, t.y, gctx) then smash = false end
                if smash then
                    local bleed = smashBleed(obj)
                    breakObject(e, obj, sq); e.drive.v = e.drive.v * (1 - bleed)
                    if not struck then hx, hy = t.x + 0.5, t.y + 0.5 end
                    struck = true
                    break
                end
                -- v1.0.3e (walls/buildings): per-object flag read (see blocksMovement)
                -- -- NOT props:has("solid"), which fails in this build and let the loco
                -- pass through every wall. A blocking railcar stand-in (dev's parked
                -- freight-car walls) is a HARD stop; any other blocker is flattened
                -- ("the loco flattens everything except rolling stock", SP policy).
                if obj and blocksMovement(obj) then
                    if railcarStandIn(sq, obj) then stopHard(e, lead, t.x + 0.5, t.y + 0.5); return end
                    local bleed = smashBleed(obj)
                    breakObject(e, obj, sq)
                    pcall(function() sq:RecalcAllWithNeighbours(true) end)
                    e.drive.v = e.drive.v * (1 - bleed)
                    if not struck then hx, hy = t.x + 0.5, t.y + 0.5 end
                    struck = true
                    break
                end
            end
        end
    end
    -- One sound per tick however many squares went down: a three-tile fence is one crash.
    -- THE SPEED AND THE POINT TRAVEL WITH IT (2026-10-25, run 6 logs): this was the one caller
    -- still sending neither, so every fence or sapling felled on a server played the quietest
    -- tier ("object at 0.0 m/s") at her emitter. `speed` is the speed she met it at, before
    -- the bleed; the point is the first square broken.
    if struck then impact(e, "object", nil, speed, false, false, lead, hx, hy) end
end

function Collision.update(e, pose, dt, noWrite)
    -- One authoritative collision pass per sim tick, called from
    -- RR_ServerTrain.stepOnce with the CURRENT sim pose. Order: pin the
    -- invisible engine-phase wall first (it must exist before any eject
    -- targets are computed), then run the four subsystems independently --
    -- each is pcall-isolated so one failing API (or an API that exists only
    -- in some B42 builds) can never silently skip the others.
    e.pose = pose
    -- RUN 4 #12 (2026-10-22): `step/trains>collision` was ONE number -- 8.6 ms a sim step at the worst
    -- of the run, and nothing said which of the five parts below it was. Each part is timed under its
    -- own name now (RR_Prof: a name with a "/" is a sub-section and does not count twice in the total).
    local P = RR.Prof
    local pt = P and P.t0()
    -- noWrite (run 4 #12): a step whose writes the engine never sees (RR_ServerTrain.writeStep) -- the
    -- chain is pinned on the frame's writing steps only
    if not noWrite then pinWall(e) end
    if pt then P.add("step/trains>collision>pinwall", pt); pt = P.t0() end
    -- Each subsystem is independent: a failure in one must not skip the others.
    safe("crush", function() crush(e, dt) end, e)
    if pt then P.add("step/trains>collision>crush", pt); pt = P.t0() end
    -- NOT WHILE ROLLING (2026-09-28, the slow-server chase, option A). At |v| >= V_KILL_ZOMBIE the
    -- crush above kills every zombie inside the bbox, and the eject box (RR_Body.trainEject, with
    -- REPEL_EXTRA unset) lies inside that bbox -- so the eject found nothing to move and still walked
    -- the server's whole zombie list, 60 times a second. It stands for a parked or creeping train,
    -- which is the only time it ever moved anybody. EJECT_WHILE_ROLLING = true restores it (A/B).
    -- AND ONCE PER SERVER FRAME, NOT PER SIM STEP (2026-11-04, the per-frame toll; the MP event 5 server
    -- profile: collision>eject the largest single section, ~0.45 ms a step, six steps a frame). The engine
    -- moves a zombie once per server frame (IsoWorld.update), and our frame's six sim steps all run inside
    -- one OnTick -- so steps 1..5 met exactly the zombies step 6 meets, each walking the zombie list for
    -- nothing. Only the frame's LAST step ejects (RR_ServerTrain._stepsLeft = 0), against the pose she ends
    -- the frame in, which is the only pose anybody is shown. A step outside the frame loop (a command) has
    -- no count and ejects as before. Collision.EJECT_LAST_STEP = false -> every step, the old cost (A/B).
    local lastStep = true
    if Collision.EJECT_LAST_STEP ~= false and RR.ServerTrain then
        local left = RR.ServerTrain._stepsLeft
        lastStep = (left == nil or left <= 0)
    end
    local vz = Collision.V_KILL_ZOMBIE
    if lastStep and (Collision.EJECT_WHILE_ROLLING or not vz or math.abs((e.drive and e.drive.v) or 0) < vz) then
        safe("ejectZombies", function() ejectZombies(e) end, e)
    end
    if pt then P.add("step/trains>collision>eject", pt); pt = P.t0() end
    safe("carBodyHit", function() carBodyHit(e) end, e)
    if pt then P.add("step/trains>collision>carbody", pt); pt = P.t0() end
    safe("obstacle", function() obstacle(e) end, e)
    if pt then P.add("step/trains>collision>obstacle", pt) end
end

-- ejectCut(c): a STANDING CUT (step 4d) is a body too -- the zombies it stands on are put outside
-- it every sim tick, by the same ejectZombies over the same RR_Body.trainEject (a cut is a record
-- shaped like a train, its first car answering trainPose from `lastPose`). No crush and no obstacle
-- probe: a cut does not move. Players are their own clients' (RR_MPClient.clampLocalPlayer).
function Collision.ejectCut(c)
    if not (c and c.lastPose) then return end
    safe("ejectCut", function() ejectZombies(c) end, c)
end

RR.ServerCollision = Collision
print("[Railroader] RR_ServerCollision.lua: loaded OK -- parked-loco walls, server side.")
return Collision
