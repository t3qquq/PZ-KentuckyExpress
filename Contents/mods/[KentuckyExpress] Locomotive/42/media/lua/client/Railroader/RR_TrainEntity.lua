--***********************************************************************
-- Railroader / RR_TrainEntity
--
-- Spawns a custom moving entity (B42 animal = IsoPlayer subclass) and drives it
-- along a route by SETTING its position from the spline every tick (animal AI is
-- suppressed). Two spawn modes:
--   * spawnOnRoute(id)  -> spawn at a REAL route's node[1] in TRUE world coords
--                          (Task 1.B; no player offset).
--   * spawnDemo()       -> spawn the hardcoded demo polyline OFFSET to the player
--                          (legacy vertical-slice test, when no real route exists).
--
-- Grounded in decompiled B42 (rev 964): IsoAnimal extends IsoPlayer (full
-- movement / 3D render / depth sort); global spawn addAnimal(cell,x,y,z,type,
-- breed)+addToWorld(); setForwardDirection(dx,dy) for facing; behavior
-- setBlockMovement(true) to hold the line (auto-clears ~8s -> re-assert per tick).
--***********************************************************************

print("[Railroader] RR_TrainEntity.lua: loading...")
require("Railroader/RR_Spline")
require("Railroader/RR_Body")
require("Railroader/RR_DemoRoute")
require("Railroader/RR_Routes")
require("Railroader/RR_TrackGraph")
require("Railroader/RR_Drive")
require("Railroader/RR_Engine")
require("Railroader/RR_Lights")
require("Railroader/RR_Rerail")
require("Railroader/RR_AnimalLife")
require("Railroader/RR_CrewInjury")
require("Railroader/RR_Train")          -- the route-end clamp and the end unit (4a-0)

local Spline    = RR.Spline
local DemoRoute = RR.DemoRoute
local Drive     = RR.Drive
local Engine    = RR.Engine
local Lights    = RR.Lights
local Rerail    = RR.Rerail
print("[Railroader] RR_TrainEntity.lua: loaded OK (Spline=" .. tostring(Spline ~= nil)
      .. " DemoRoute=" .. tostring(DemoRoute ~= nil) .. " Drive=" .. tostring(Drive ~= nil) .. ")")

local TrainEntity = {}
TrainEntity.active     = {}          -- list of { animal=, route=, routeId=, distance=, drive=, reverser=, throttle=, brakeInput=, ... }
TrainEntity.captured   = {}          -- in-session coord capture (J key) for authoring routes
TrainEntity.animalType = "rr_loco"   -- custom skinned-model type (Task 1.A-art); falls back to cow
TrainEntity.adopted    = {}          -- session set: animalId -> true (dedupe re-adoption on load; Task 1.G)

local ROUTE_DEMO = "@demo"           -- modData routeId sentinel for the offset demo polyline

-- Forward declaration: reanchor is defined lower (it uses onTick-era helpers) but is
-- called from spawn / reacquire above it, so the upvalue must exist first.
local reanchor

-- Defect (N): the per-tick half of the combat shield.  Defined UP HERE because a Lua
-- local referenced above its own definition compiles to a nil global -- the same rake
-- `leakWatch` in RR_Sound stepped on.  Named function + pcall(f, arg) so the tick
-- allocates nothing.
local function setShootableOff(a) a:setShootable(false) end

--------------------------------------------------------------------------
-- Suppress the animal's own wander/pathfinding. Kahlua cannot write Java fields,
-- so use setBlockMovement(true). It auto-clears after ~8s in
-- BaseAnimalBehavior.wanderIdle, so we re-assert it every tick (see onTick).
--------------------------------------------------------------------------
local function suppressAI(animal, behavior)
    -- GOD MODE IS THE FORCED OVERLOAD, AND THE ONE-ARGUMENT FORM NEVER WORKED (MP beta
    -- defect (N), 2026-08-18).  `setGodMod(b)` opens on
    -- `if (!Role.hasCapability(this, Capability.ToggleGodModHimself)) { cheats.set(GOD_MODE,
    -- FALSE); }` (IsoGameCharacter.java:12139-12145) and `Role.hasCapability` answers
    -- `isUsingDebugMode() || (target instanceof IsoPlayer && role != null && ...)`
    -- (Role.java:176-183) -- an IsoAnimal casts to IsoPlayer but carries no Role, so outside a
    -- `-debug` singleplayer session the call sets the flag to the OPPOSITE of what was asked.
    -- Exactly the trap `setInvincible` laid below, in the same line of code, for a year.
    -- `setGodMod(b, true)` skips the gate: the live jar reads
    -- `if (!isDead()) setGodModCheat(b)` (readclass, IsoGameCharacter.setGodMod(ZZ)V).
    -- ...AND A DEAD ANIMAL TAKES NO GOD MODE AT ALL, which is why the revive is up HERE now
    -- rather than at the bottom of this function where it used to sit: that same `(ZZ)V`
    -- opens on `if (!isDead())`, so a locomotive revived after the call stayed without god
    -- mode for the session. One definition of "is she dead, bring her back", shared with the
    -- server (Белка's co-op server, 2026-09-13 -- the server had no revive at all).
    do
        local revived, h, bh, still = RR.AnimalLife.revive(animal)
        if revived then
            local id
            pcall(function() id = animal:getAnimalID() end)
            print(RR.AnimalLife.line(id, "bind", h, bh, still))
        end
    end
    pcall(function() animal:setExtraInfoFlag(CheatType.GOD_MODE, true) end)  -- no damage/death interfering (player path)
    -- NOT A COMBAT TARGET.  This is what stops a melee swing near the locomotive THROWING THE
    -- SWINGER OUT OF THE GAME on a connected client.  `CombatManager.calculateHitListWeapon`
    -- takes any IsoGameCharacter in the arc and ours are that; the hit then reaches
    -- `HitReactionNetworkAI.CalcHitReactionWeapon` -> `calcHitDir` ->
    -- `getNextAnimationTranslationLength`, which asks the TARGET's animation for its deferred
    -- movement -- and our static one-bone mesh has none, so it dies either on a null
    -- `skinningData` or on `keyframeArray[-1]` in `AnimationClip.getTranslationLength`.  The
    -- exception lands in `IngameState.updateInternal` and the client leaves the world in the
    -- same frame.  `shootable` is a plain field with NO capability gate
    -- (IsoMovingObject.java:2202) and it is read in every hit-list builder
    -- (CombatManager.java:1832 / :2012 / calcValidTarget:1693), which is why it is here as
    -- well as god mode: `PlayerCheats.isSet` is itself gated on
    -- `Core.debug || GameClient.client || GameServer.server` (PlayerCheats.java:29), so god
    -- mode is a no-op in a plain singleplayer session and this line is the one that always
    -- holds.  Nothing in the engine ever sets it back for an animal (only IsoZombie's states do
    -- that, to zombies).
    pcall(function() animal:setShootable(false) end)
    -- IsoAnimal has its OWN huntable health that godMod does NOT protect -- only invincibility
    -- does (IsoAnimal.setHealth drops health only when !isInvincible, IsoAnimal.java:1192; a
    -- vehicle Hit() sets health 0, IsoAnimal.Hit). Use the IsoAnimal setter setIsInvincible --
    -- NOT setInvincible: the IsoGameCharacter setInvincible is capability-gated and SILENTLY
    -- FORCES the flag back to false for a plain animal (IsoGameCharacter.java:14128), which is
    -- why the loco still "died" after collisions. setIsInvincible writes the field directly.
    -- (isDead() for an animal is just health<=0 -- no BodyDamage -- so guarding health suffices.)
    -- Without this a thrown/wrecked car colliding with the loco drained its health to 0 over
    -- several hits -> isDead() -> the rider was ejected every tick (board/step-off loop, loco
    -- braked to a stop, could not re-board). A pre-fix loco that already died is revived at
    -- the TOP of this function now, before god mode (see there, and RR_AnimalLife).
    pcall(function() animal:setIsInvincible(true) end)
    if behavior then
        pcall(function() behavior:setBlockMovement(true) end)
    end
    -- SIZE. rr_loco declares minSize = maxSize = 0.7, and that is only a BASE -- the
    -- engine multiplies it by a per-animal `maxSize` gene (0.80..1.20 after mutation), so
    -- a locomotive has never actually been 0.7 and no two were the same. New animals no
    -- longer carry the gene (RR_LocoDefinitions), but one already in a save carries it
    -- inside itself, so it is corrected here -- at the one moment an animal becomes ours,
    -- which is both the spawn path and adoptAnimal. Full note in RR_AnimalSize.
    if RR.AnimalSize then pcall(RR.AnimalSize.normalize, animal) end
end

--------------------------------------------------------------------------
-- keepAlive(e): the per-tick half of the revive above, run BEFORE the tick's
-- `not e.animal:isDead()` gate. suppressAI only runs when an animal becomes ours, so a
-- locomotive whose animal died DURING a session -- through a path we have not found yet;
-- IsoGameCharacter.applyDamage writes `health -=` straight past the invincibility guard --
-- would otherwise stand silent until the next load. Singleplayer's own copy of what the
-- server's keepAlive does (Белка's co-op server, 2026-09-13): the RULE is RR_AnimalLife's,
-- only the adapter is repeated. After a revive the whole shield is re-applied, because god
-- mode handed to her while she was dead was dropped by the engine.
--------------------------------------------------------------------------
local function keepAlive(e)
    local a = e and e.animal
    if not (a and RR.AnimalLife and RR.AnimalLife.dead(a)) then
        if e then e._deadSaid = nil end
        return
    end
    local _, h, bh, still = RR.AnimalLife.revive(a)
    if still then
        if not e._deadSaid then
            e._deadSaid = true
            print(RR.AnimalLife.line(e.id, "tick", h, bh, true))
        end
        return
    end
    print(RR.AnimalLife.line(e.id, "tick", h, bh, false))
    e._deadSaid = nil
    suppressAI(a, e.behavior)
end

--------------------------------------------------------------------------
-- Half the truck-centre spacing for this loco, in tiles (cached per record). The
-- loco is a rigid body on two trucks, so its pose is the CHORD between the rail
-- points at distance +/- this -- that is what stops the body snapping through the
-- 45-degree kink where map rails turn. See RR.Spline.bodyPose / RR.Body.
--------------------------------------------------------------------------
local function halfWheelbase(rec)
    if rec.hw then return rec.hw end
    local size = 0.7
    if rec.animal then pcall(function() size = rec.animal:getAnimalSize() end) end
    rec.hw = (RR.Body and RR.Body.halfWheelbase(size)) or 0
    return rec.hw
end

--------------------------------------------------------------------------
-- Distance -> the pose we actually render/collide with: the rigid-body (two-truck)
-- pose, in WORLD coords (route-local + the record's world offset).
--------------------------------------------------------------------------
local function poseFor(rec, distance)
    local pose = Spline.bodyPose(rec.route, distance, halfWheelbase(rec))
    pose.x = pose.x + (rec.ox or 0)
    pose.y = pose.y + (rec.oy or 0)
    pose.z = pose.z + (rec.oz or 0)
    return pose
end

--------------------------------------------------------------------------
-- Snap an entity onto a pose produced by the spline.
--------------------------------------------------------------------------
local function applyPose(animal, pose)
    -- Per-direction render alignment offset (RR_Calibrate tool). World tiles.
    -- Mutates the pose table so RR_Ride (reads e.lastPose) keeps the rider aligned.
    if RR.Calib then
        local ox, oy, oz = RR.Calib.offsetFor(pose.dirX or 0, pose.dirY or 0)
        pose.x = pose.x + ox
        pose.y = pose.y + oy
        pose.z = pose.z + (oz or 0)
    end
    animal:setX(pose.x)
    animal:setY(pose.y)
    animal:setZ(pose.z)
    -- Face the spline direction. setForwardDirection alone only sets the direction
    -- VECTOR; the visible 3D model yaw comes from the AnimationPlayer's angle
    -- (getAnimAngle -> animPlayer.getAngle()), which is normally synced from
    -- forwardDirection by the character's update path -- but that path is gated for
    -- our AI-suppressed, manually-positioned animal, so the model wouldn't turn at
    -- route corners. setTargetAndCurrentDirection sets the vector AND snaps the
    -- AnimationPlayer angle directly (IsoGameCharacter:2957; guards hasAnimationPlayer),
    -- so the box rotates to match the rails immediately. Snapping suits a rigid train.
    animal:setTargetAndCurrentDirection(pose.dirX, pose.dirY)
end

--------------------------------------------------------------------------
-- pinAlpha(animal): hold one of our entities at full opacity, for EVERY player.
--
-- A character's render alpha is judged by IsoGameCharacter.TestIfSeen against its ORIGIN
-- POINT alone -- one square, judged for an 18-tile body -- and updateSeenVisibility
-- (IsoGameCharacter.java:9223-9233) only ever writes the ZERO; nothing there writes it
-- back. IsoPlayer.updateLOS does the same from the other side (:5762). So the pin is what
-- keeps the hull drawn when the driver is looking the other way, and it is why
-- IsoGameCharacter.render's two alpha gates (isAlphaAndTargetZero :6533, isAlphaZero
-- :6537) never fire on us.
--
-- ALL FOUR INDICES, not the current one. The no-argument setAlphaAndTarget resolves to
-- IsoPlayer.getPlayerIndex() (IsoObject.java:1772-1775), i.e. ONE player -- correct in
-- singleplayer and half-blind in split screen, where the engine walks 0..numPlayers-1 and
-- the OTHER player's zero is what the cull would read. The backing arrays are `new
-- float[4]` at construction (IsoObject.java:296), so 0..3 is always in range and there is
-- no numPlayers lookup to get wrong.
--
-- Called through pcall(f, arg) rather than pcall(function() ... end): this runs per tick
-- per entity, and the closure form allocates one every frame (the v1.0.1 rule).
--------------------------------------------------------------------------
local function setAlphaFull(animal)
    animal:setAlphaAndTarget(0, 1.0)
    animal:setAlphaAndTarget(1, 1.0)
    animal:setAlphaAndTarget(2, 1.0)
    animal:setAlphaAndTarget(3, 1.0)
end

local function pinAlpha(animal)
    if not animal then return end
    pcall(setAlphaFull, animal)
end

-- pinBody(e): the same pin for her CARBODY, at the alpha the cut-away asks for. RR_CutawayClient
-- owns e._cutAlpha (nil = 1): a player standing behind her while she stands dissolves the body
-- away and her frame is drawn in its place (2026-09-25). One owner of the value, one writer of
-- the animal -- a second writer beside this pin would be setBed with two owners again.
local function setAlphaTo(animal, v)
    animal:setAlphaAndTarget(0, v)
    animal:setAlphaAndTarget(1, v)
    animal:setAlphaAndTarget(2, v)
    animal:setAlphaAndTarget(3, v)
end

local function pinBody(e)
    local animal = e and e.animal
    if not animal then return end
    pcall(setAlphaTo, animal, e._cutAlpha or 1.0)
end

--------------------------------------------------------------------------
-- Persistence (Task 1.G). The loco is a REAL IsoAnimal, so PZ saves & reloads it
-- on its own -- BUT its load path (IsoAnimal.load) restores only an 8-way
-- IsoDirections facing and nothing re-drives it, so after a reload the loco sits
-- at the right SPOT yet rotated wrong (not along the rails) and inert. The fix is
-- data, not a Java hook: stash the route id + signed distance (+ world offset for
-- the demo route) into the animal's modData -- which IsoAnimal.save/load DOES
-- round-trip -- and on load re-adopt the orphaned animal back into `active`
-- (see reacquire). onTick then snaps it to the exact spline pose again, which
-- restores the correct rail-aligned facing and driving. Keys are rr*-prefixed to
-- avoid clobbering vanilla animal modData (skinned/AnimalType/...).
--------------------------------------------------------------------------
local function stashState(e)
    if not e.animal then return end
    local md = e.animal:getModData()
    md.rrLoco     = true
    md.rrRouteId  = e.routeId
    md.rrDistance = e.distance
    md.rrOx       = e.ox
    md.rrOy       = e.oy
    md.rrOz       = e.oz
    md.rrReverser = e.reverser
    md.rrRider    = e.rider and true or false   -- was the player seated as driver at save? (re-mount on reload)
    -- The exact facing vector we posed with this tick. PZ's IsoAnimal.load restores
    -- only an 8-way IsoDirections facing -- too coarse to re-pick a branch's travel
    -- sign on reload -- so the tangent we actually rendered is the authority reanchor
    -- reads back (see adoptAnimal). rrDistance alone is NOT enough on a switch route:
    -- it is an arc length on the per-loco through-route, meaningless on the base route.
    if e.lastPose then
        md.rrDirX = e.lastPose.dirX
        md.rrDirY = e.lastPose.dirY
    end
    -- Engine start state (engine-start mechanic): persist so a loco saved running
    -- reloads running, and fuel/battery survive across sessions.
    if e.engine then
        md.rrEngineOn = e.engine.running and true or false
        md.rrFuel     = e.engine.fuel
        md.rrBattery  = e.engine.battery
        -- Rolled at world spawn (RR_Spawn: stale diesel / how well the unit was
        -- kept), so they must round-trip too -- otherwise a reload would silently
        -- hand the player a fresh-fuel, mint-condition loco.
        md.rrFuelQ    = e.engine.fuelQuality
        md.rrCond     = e.engine.condition   -- the ENGINE (the key keeps its name: old saves)
        md.rrFrame    = e.engine.frame       -- the FRAME (REPAIR_DESIGN §7); absent on an old save = 1.0
    end
    -- Derailment (Task 1.N step 6): a derailed loco is TERMINAL -- persist the flag AND the
    -- frozen off-rail pose so reacquire restores the exact wreck spot/facing and never resumes
    -- driving. Distance/route are meaningless once off the rails, so the pose IS the state.
    md.rrDerailed = e.derailed and true or false
    if e.derailed and e.derailPose then
        md.rrDerailX  = e.derailPose.x
        md.rrDerailY  = e.derailPose.y
        md.rrDerailZ  = e.derailPose.z
        md.rrDerailDX = e.derailPose.dirX
        md.rrDerailDY = e.derailPose.dirY
    end
    -- RE-RAILING WORK IN PROGRESS (Task 2.M). Three numbers and nothing else, and they
    -- live on the LOCOMOTIVE because that is where the work physically is: jack her up,
    -- walk away, and she stays jacked. The tools are NOT held by the job (RR_Rerail's
    -- header carries the argument), so there is no item list to serialise -- which is
    -- also why an interruption can never strand a jack behind somebody.
    --
    -- SAVED PER PASS, so the worst an interruption costs is one pass. PERSISTENCE WAS
    -- BUILT FIRST for this mechanic, deliberately: work that does not survive a chunk
    -- unload looks like work that runs for the whole five minutes of a short test. The
    -- cab locker learned that the expensive way (Task 1.Q -- a cached handle pointing at
    -- a discarded square) and there is no reason to learn it twice.
    --
    -- THE THREE KEY NAMES LIVE IN RR_Rerail AND NOWHERE ELSE (writeJob/readJob/clearJob).
    -- They are a save format: this function writes them and adoptAnimal, eight hundred
    -- lines below, reads them back, and a rename that reached one and not the other would
    -- lose every job in progress in every save without a word. Same rule as the cab
    -- locker's `TYPE = "rrcab"`.
    if e.job then Rerail.writeJob(md, e.job) end
    -- Light switches (Task 1.K). Persisting these is the whole point of the battery
    -- drain: park at dusk with the headlight on, save, come back tomorrow to a loco
    -- that won't crank. Without the round-trip the mistake would silently un-make
    -- itself on reload.
    if e.lightState then
        md.rrHead      = e.lightState.head or 0
        md.rrCabLight  = e.lightState.cab and true or false
    end
    -- Cooling-water temperature (Task 1.P). Worth a round-trip because the block cools
    -- over ~40 minutes of game time: park a hot loco, reload, and it should still be
    -- warm enough to heat the cab -- not reset to the temperature of the air.
    if e.cab and e.cab.waterC then md.rrWaterC = e.cab.waterC end
    -- Cab locker (storage in the cab). Only the TILE is ours to persist: the items
    -- themselves ride in a real world container that the chunk saves at full fidelity,
    -- so all a reload needs is where to go looking. See RR_CabLocker's header for why
    -- the coordinates must survive even when the box's chunk is unloaded -- without
    -- them a reacquire cannot tell "not streamed in yet" from "gone" and would build
    -- a second locker.
    if e.box then
        md.rrBoxX = e.box.x
        md.rrBoxY = e.box.y
        md.rrBoxZ = e.box.z
    end
end

--------------------------------------------------------------------------
-- Core spawn: put one entity on a BUILT route at (ox,oy,oz) offset, at signed
-- distance opts.distance along the route (default 0 = node[1]) and with the
-- engine state opts.engine (default a fresh cold full-tank one).
-- Returns the active record, or nil on failure. Shared by all spawn modes.
--------------------------------------------------------------------------
local function spawnEntityOnBuiltRoute(route, ox, oy, oz, label, routeId, opts)
    local player = getPlayer()
    if not player then return nil end
    opts = opts or {}
    local cell  = getCell()
    local dist  = opts.distance or 0
    -- Spawn tile = the CENTRE point at that distance (the rigid-body pose needs the
    -- animal's size, which only exists once it is spawned -- onTick/applyPose below
    -- immediately re-poses it properly).
    local start = Spline.sample(route, dist)
    local sx, sy, sz = start.x + ox, start.y + oy, (start.z or 0) + oz

    -- Resolve type + a real breed (nil breed NPEs inside IsoAnimal.init).
    local animalType = TrainEntity.animalType
    local adef = AnimalDefinitions.getDef(animalType)
    if not adef then
        print("[Railroader] type '" .. tostring(animalType) .. "' not defined; falling back to cow")
        animalType = "cow"
        adef = AnimalDefinitions.getDef(animalType)
        if not adef then print("[Railroader] cow def missing too; abort"); return nil end
    end
    local breed = adef:getRandomBreed()

    local animal = addAnimal(cell, math.floor(sx), math.floor(sy), math.floor(sz),
                             animalType, breed)
    if not animal then
        print("[Railroader] addAnimal returned nil (water/chickenpocalypse guard?)")
        return nil
    end
    animal:addToWorld()   -- register on the grid square (risk #1)
    local behavior = animal:getBehavior()
    suppressAI(animal, behavior)

    local rec = {
        animal   = animal,
        behavior = behavior,
        route    = route,
        routeId  = routeId,              -- for modData persistence / re-adoption (Task 1.G)
        baseId   = routeId,              -- base route for the switch graph (RR_TrackGraph)
        distance = dist,
        -- Drive-loop state (Task 1.D). Spawns PARKED & idle: reverser Neutral,
        -- throttle 0, no brake. Physics lives in the pure RR_Drive module; the
        -- control inputs below are written by G (debug cruise) or RR_Ride (manual).
        drive      = Drive.newState(),   -- { v (m/s), brakeLevel }
        -- Engine spawns COLD. The driver must crank it (hold W in the cab); until
        -- running, throttle delivers no power (see onTick's effective-throttle gate).
        -- Fuel/battery/fuel-age come from the caller: the world spawn (RR_Depot)
        -- rolls them from RR_Spawn, while the debug spawns get a fresh full tank.
        engine     = opts.engine or Engine.newState(),
        reverser   = 0,                  -- -1 R / 0 N / +1 F
        throttle   = 0,                  -- 0 (idle) .. 8 (Run 8)
        brakeInput = 0,                  -- 0..1 requested independent brake
        speed      = 0,                  -- m/s, mirror of drive.v for HUD
        ox = ox, oy = oy, oz = oz,
        label = label,
    }
    table.insert(TrainEntity.active, rec)
    pcall(function() TrainEntity.adopted[animal:getAnimalID()] = true end)  -- own this loco this session
    -- Snap to the exact rigid-body pose right away (the addAnimal tile above is only
    -- the rounded centre point), so the loco is rail-aligned on the very first frame
    -- it is drawn -- it must not appear askew inside the shed and straighten later.
    local pose = poseFor(rec, rec.distance)
    applyPose(animal, pose)
    rec.lastPose = pose
    reanchor(rec)                                     -- adopt the switch-graph route (no-op if no graph)
    stashState(rec)                                   -- seed modData so a save right after spawn persists
    if RR.Sound then RR.Sound.onSpawn(rec) end        -- attach engine sound (Task 1.E)
    if RR.Collider then RR.Collider.onSpawn(rec) end  -- build the physical collider chain
    if RR.Trucks then RR.Trucks.onSpawn(rec) end      -- the two truck entities (Task 3.C)
    if RR.LightsRender then RR.LightsRender.onSpawn(rec) end  -- headlight/boards (Task 1.K)
    if RR.CabClimate then RR.CabClimate.onSpawn(rec) end      -- cab shelter/warmth (Task 1.P)
    if RR.CabLocker then RR.CabLocker.onSpawn(rec) end        -- storage in the cab (no coords: builds one)
    -- Vehicle keep-out under a PARKED loco (Task 2.L). Sweep first: our blockers are
    -- never persistent state, so anything tagged that is already there is a ghost, and
    -- a ghost stacked under a fresh blocker would double the objects on the square.
    if RR.ParkedWall then RR.ParkedWall.sweepGhosts(rec) end
    -- She is being FOUND for the first time, so she is owed her operating manual
    -- (Task 2.I). This is the only place that arms it: re-adopting a locomotive on
    -- load must never hand one to a cab the player has already been through.
    if RR.Licence then pcall(function() RR.Licence.armCabSeed(rec) end) end
    return rec
end

--------------------------------------------------------------------------
-- spawnOnRouteAt(id, distance, engine, label): spawn on a registered REAL route
-- in true world coords, `distance` tiles along it, with a caller-supplied engine
-- state. This is the WORLD spawn path (RR_Depot: the loco found in the shed) --
-- no teleport, no assumptions: the caller must already have the chunk loaded
-- (it only fires when the player is standing nearby).
--------------------------------------------------------------------------
function TrainEntity.spawnOnRouteAt(routeId, distance, engine, label)
    if RR.MP and RR.MP.blocked() then return nil end   -- connected client: never spawn (RR_MP)
    routeId = routeId or (RR.Routes and RR.Routes.DEFAULT_ID)
    if not (RR.Routes and RR.Routes.exists(routeId)) then
        print("[Railroader] no route '" .. tostring(routeId)
              .. "' registered. Capture coords with J, then edit RR_RealRoutes.lua.")
        return nil
    end
    local route = RR.Routes.get(routeId)
    return spawnEntityOnBuiltRoute(route, 0, 0, 0, label or ("route:" .. routeId), routeId,
                                   { distance = distance or 0, engine = engine })
end

--------------------------------------------------------------------------
-- spawnOnRoute(id): DEBUG spawn at node[1] of a real route, teleporting the
-- player beside it first (the loco lands at a fixed world point the player may
-- be chunks away from, and addAnimal/addToWorld need that chunk streamed in;
-- teleportTo is the vanilla debug-tool call). Fresh full tank, charged battery.
-- The real, in-game way a loco appears is RR_Depot (shed spawn on approach).
--------------------------------------------------------------------------
function TrainEntity.spawnOnRoute(routeId)
    routeId = routeId or (RR.Routes and RR.Routes.DEFAULT_ID)
    if not (RR.Routes and RR.Routes.exists(routeId)) then
        print("[Railroader] no route '" .. tostring(routeId) .. "' registered.")
        return nil
    end
    local s = RR.Routes.get(routeId).nodes[1]
    local player = getPlayer()
    if player then
        pcall(function() player:teleportTo(s.x + 3, s.y, s.z or 0) end)
    end
    local rec = TrainEntity.spawnOnRouteAt(routeId, 0, nil, "debug:" .. routeId)
    if rec then
        print("[Railroader] DEBUG-spawned COLD loco ON route '" .. routeId .. "' at world ("
              .. s.x .. "," .. s.y .. "," .. (s.z or 0) .. "); teleported player beside it."
              .. " E = board, then reverser N + HOLD W to start. (G = debug cruise.)")
    end
    return rec
end

--------------------------------------------------------------------------
-- spawnDemo(): legacy vertical-slice test. Spawns the demo polyline OFFSET to
-- the player (its route-local coords sit near (0,0), i.e. the map void).
--------------------------------------------------------------------------
function TrainEntity.spawnDemo(offsetToPlayer)
    local player = getPlayer()
    if not player then return nil end
    local route = DemoRoute.build()
    local start = route.nodes[1]
    local ox, oy, oz = 0, 0, 0
    if offsetToPlayer ~= false then
        ox, oy, oz = player:getX() - start.x, player:getY() - start.y, 0
    end
    local rec = spawnEntityOnBuiltRoute(route, ox, oy, oz, "demo", ROUTE_DEMO)
    if rec then
        print("[Railroader] spawned COLD demo entity (parked, offset to player). E = board, then N + HOLD W to start. (G = debug cruise.)")
    end
    return rec
end

--------------------------------------------------------------------------
-- spawn(): legacy debug spawn (real route if registered, else the offset demo).
-- No longer bound to a key: the loco now enters the world only through the depot
-- (RR_Depot -- it is standing in the shed when you first walk in). Kept for the
-- console / a route with no depot authored.
--------------------------------------------------------------------------
function TrainEntity.spawn()
    local id = RR.Routes and RR.Routes.DEFAULT_ID
    if RR.Routes and id and RR.Routes.exists(id) then
        return TrainEntity.spawnOnRoute(id)
    end
    print("[Railroader] no real route yet -> spawning offset DEMO. (Author one in RR_RealRoutes.lua.)")
    return TrainEntity.spawnDemo()
end

--------------------------------------------------------------------------
-- Seconds elapsed this tick, frame-rate INDEPENDENT (Task 1.D). getMultiplier()
-- ~= 0.8 * fpsMultiplier * gameSpeed, so /DT_PER_MULT (48) yields real seconds at
-- 1x game speed. Falls back to a 60fps/1x value off-engine.
--
-- TWO steps come out of it (RR_Drive.dtGame / dtSim):
--   * dtGame -- game time, scales with fast-forward: fuel, battery, warm-up.
--   * dtSim  -- capped at DT_MAX: physics, pose, collider, crush. Fast-forward (or a
--     frame hitch) would otherwise hand us a ~0.7 s step = a 20 m jump per tick, and
--     the crush/collider sweep only samples the footprint ONCE per tick -> the body
--     teleports through zombies and through route corners. While the loco is being
--     DRIVEN the game is held at 1x anyway (RR_Ride, mirroring CarController), so
--     the cap only ever bites on a hitch or on a driverless debug cruise.
--------------------------------------------------------------------------
local function currentMult()
    local gt = getGameTime and getGameTime()
    local mult = 0.8
    if gt then pcall(function() mult = gt:getMultiplier() end) end
    return mult
end

--------------------------------------------------------------------------
-- Rebuild the BUILT route a persisted loco was on. Real routes are re-registered
-- from RR_RealRoutes.lua every session, so RR.Routes.get resolves them; the demo
-- polyline is rebuilt from RR_DemoRoute. Returns nil if the id is unknown now
-- (e.g. a route the player deleted) -- caller then leaves that loco untouched.
--------------------------------------------------------------------------
local function buildRouteFor(routeId)
    if routeId == ROUTE_DEMO then return DemoRoute.build() end
    if RR.Routes and RR.Routes.exists(routeId) then return RR.Routes.get(routeId) end
    return nil
end

--------------------------------------------------------------------------
-- Re-adopt one loaded rr_loco animal that carries our modData back into `active`.
-- Idempotent per session via TrainEntity.adopted[animalId] (animalId persists
-- across reload, so a fresh Lua state -- i.e. a real save reload -- re-adopts,
-- while repeat scans in the same session don't duplicate). Snaps the loco to its
-- exact spline pose right away, which is what corrects the reload rotation.
--------------------------------------------------------------------------
local function adoptAnimal(animal)
    if not animal then return false end
    local md = animal:getModData()
    if not (md and md.rrLoco) then return false end        -- not one of ours
    local id = animal:getAnimalID()
    if TrainEntity.adopted[id] then return false end        -- already owned this session

    local routeId = md.rrRouteId or (RR.Routes and RR.Routes.DEFAULT_ID)
    local route   = buildRouteFor(routeId)
    if not route then
        print("[Railroader] reload: loco animalId=" .. tostring(id)
              .. " references unknown route '" .. tostring(routeId) .. "'; leaving it as-is.")
        return false
    end

    local behavior = animal:getBehavior()
    suppressAI(animal, behavior)

    -- Restore the engine's start state (engine-start mechanic). A loco saved with
    -- the engine RUNNING reloads running & warm (resumes parked, v=0, throttle 0
    -- like the drive state), so the driver isn't forced to re-crank on every load;
    -- fuel & battery carry over. A cold-saved loco reloads cold.
    local engine = Engine.newState()
    engine.fuel        = tonumber(md.rrFuel)    or engine.fuel
    engine.battery     = tonumber(md.rrBattery) or engine.battery
    engine.fuelQuality = tonumber(md.rrFuelQ)   or engine.fuelQuality
    engine.condition   = tonumber(md.rrCond)    or engine.condition
    engine.frame       = tonumber(md.rrFrame)   or 1.0   -- an old save: a sound frame
    -- Don't resume running an out-of-order loco (either node at 0): it would only stall on the
    -- first tick (immobilization stall, below) and honk its shutdown on load. Reloads cold.
    -- A DERAILED loco (Task 1.N step 6) is likewise dead: engine stays OFF on reload.
    if md.rrEngineOn and not md.rrDerailed
       and not Engine.engineDead(engine) then
        Engine.forceStart(engine)
    end

    -- Light switches come back exactly as they were left (Task 1.K) -- including a
    -- headlight left burning, which is the whole reason the battery drains.
    local lightState = Lights.newState()
    -- through normHead, not tonumber: a save written before 2026-08-26 can hold 2 (the
    -- old BRIGHT), which is no longer a position this switch has
    lightState.head = Lights.normHead(md.rrHead)
    lightState.cab  = md.rrCabLight and true or false

    local rec = {
        animal   = animal,
        behavior = behavior,
        route    = route,
        routeId  = routeId,
        baseId   = routeId,              -- base route for the switch graph (RR_TrackGraph)
        engine   = engine,
        distance = tonumber(md.rrDistance) or 0,
        -- Resume PARKED (v=0, throttle idle, no brake input) for safety: a loco
        -- that was cruising at save time won't lurch off the instant you load in.
        -- Reverser is preserved so the driver's last direction is remembered.
        drive      = Drive.newState(),
        reverser   = tonumber(md.rrReverser) or 0,
        throttle   = 0,
        brakeInput = 0,
        speed      = 0,
        ox = tonumber(md.rrOx) or 0,
        oy = tonumber(md.rrOy) or 0,
        oz = tonumber(md.rrOz) or 0,
        rider = md.rrRider and true or false,   -- restore seated-driver state (Task 1.G)
        lightState = lightState,                -- restore the light switches (Task 1.K)
        label = "reloaded:" .. tostring(routeId),
    }
    -- Derailment (Task 1.N step 6): a loco saved DERAILED comes back off the rails at its
    -- exact frozen pose, engine off, controls dead -- never resumes driving. The pose is the
    -- authority (route/distance are meaningless off-rail); fall back to the animal's own saved
    -- x,y if a coord is missing.
    if md.rrDerailed then
        rec.derailed  = true
        rec.derailPose = {
            x    = tonumber(md.rrDerailX)  or animal:getX(),
            y    = tonumber(md.rrDerailY)  or animal:getY(),
            z    = tonumber(md.rrDerailZ)  or (animal:getZ() or 0),
            dirX = tonumber(md.rrDerailDX) or 1,
            dirY = tonumber(md.rrDerailDY) or 0,
        }
    end
    if not route.looped then
        if rec.distance < 0 then rec.distance = 0
        elseif rec.distance > route.length then rec.distance = route.length end
    end
    -- RE-RAILING WORK IN PROGRESS (Task 2.M). Read back through the same normalise the
    -- write went through, so a save from a future version -- or a corrupted one -- lands
    -- the worker at a real stage instead of handing a menu a nil to index. Always set,
    -- never conditional: `Rerail.started` is what tells "no work banked" from "no field",
    -- and a record whose job is sometimes nil would make every caller ask twice.
    rec.job = Rerail.readJob(md)

    table.insert(TrainEntity.active, rec)
    TrainEntity.adopted[id] = true

    -- Re-anchor onto the switch graph from the animal's TRUE saved pose -- BEFORE we
    -- pose it. On a branch, rrDistance is an arc length measured on the per-loco
    -- through-route, so applying it to the freshly-built BASE route lands dozens of
    -- tiles off with the wrong tangent. The IsoAnimal's own saved x,y (+ the facing
    -- vector we stashed) is the authority: graphLocate re-derives the correct
    -- route/distance/orientation from it. This MUST run before any applyPose -- a pose
    -- applied here would overwrite getX/getForwardDirection, so reanchor would then
    -- locate from the already-corrupted point (that was the reload-drift bug). No-op
    -- without a graph, where rrDistance is portable and stays correct as-is.
    do
        local wx, wy = animal:getX() - (rec.ox or 0), animal:getY() - (rec.oy or 0)
        local fx, fy = tonumber(md.rrDirX), tonumber(md.rrDirY)
        if not fx then
            pcall(function() local d = animal:getForwardDirection(); if d then fx, fy = d:getX(), d:getY() end end)
        end
        -- THE CALIBRATION OFFSET COMES OFF FIRST (2026-10-19, Task 3.E): applyPose adds
        -- RR_Calib's per-direction nudge (up to half a tile) to every pose, so the animal stands
        -- off the rail by it. The server has taken it back off since defect (T)
        -- (reanchorFromWorld); singleplayer never did, which is harmless while the nearest
        -- other rail is tiles away and is not once a mod's track can lie 0.707 tiles across.
        if RR.Calib and RR.Calib.offsetFor and not (rec.derailed and rec.derailPose) then
            local cx, cy = RR.Calib.offsetFor(fx or 1, fy or 0)
            wx, wy = wx - (cx or 0), wy - (cy or 0)
        end
        reanchor(rec, wx, wy, fx, fy)
    end

    -- Now snap to the exact pose THIS tick so the facing is fixed immediately (don't wait for
    -- the next onTick pass). A DERAILED loco snaps to its FROZEN off-rail pose (not the spline,
    -- which would flash it back onto the rails for a frame); otherwise reanchor above already set
    -- rec.route / rec.distance to the branch the loco was actually on.
    local pose
    if rec.derailed and rec.derailPose then
        local dp = rec.derailPose
        pose = { x = dp.x, y = dp.y, z = dp.z, dirX = dp.dirX, dirY = dp.dirY }
    else
        pose = poseFor(rec, rec.distance)
    end
    applyPose(animal, pose)
    rec.lastPose = pose

    if RR.Sound then RR.Sound.onSpawn(rec) end
    if RR.Collider then RR.Collider.onSpawn(rec) end
    -- A re-adopted loco gets a FRESH pair of trucks (Task 3.C). They carry no state worth
    -- reloading -- position and heading both fall out of the route and the distance this
    -- record has just restored -- and the pair the previous session left behind is swept
    -- as an orphan a few lines later, in the same scan that adopted this loco.
    if RR.Trucks then RR.Trucks.onSpawn(rec) end
    -- The cars behind her (Task 3.B-1): her composition is in her own modData, and each car
    -- is found again by its animal id. AFTER the re-anchor above, because the cars hang off
    -- the distance it has just restored.
    if RR.Cars then RR.Cars.onAdopt(rec, md) end
    -- Re-adoption, not a fresh spawn: rebuild rather than onSpawn, because any light
    -- this loco had belongs to a session that is gone (the engine culls IsoLightSources
    -- whose tile leaves the loaded chunk map, and gives us no callback when it does).
    -- The switches themselves are NOT persisted yet -- a reloaded loco comes back dark.
    if RR.LightsRender then RR.LightsRender.rebuild(rec) end
    -- Cab climate (Task 1.P): the water temperature carries over, so a loco parked hot
    -- reloads hot. The heat source itself is NOT persisted (nothing world-side is) --
    -- onSpawn starts with none and the first reconcile places it.
    if RR.CabClimate then RR.CabClimate.onSpawn(rec, tonumber(md.rrWaterC)) end
    -- A locomotive from a save that predates the cab locker is owed her operating manual
    -- as well, ONCE -- she has never had a container for it to sit in, so her first locker
    -- is a first opening rather than a restock (Licence.armLegacyCabSeed carries the full
    -- argument). Must run BEFORE CabLocker.onSpawn: the reconcile that builds the locker
    -- reads the pending flag, and a debt armed after it would wait a whole extra load.
    -- Already-seeded locomotives are refused there, so this is a no-op on every load but
    -- the first.
    if RR.Licence then pcall(function() RR.Licence.armLegacyCabSeed(rec) end) end
    -- Cab locker: hand back the remembered tile, NOT a fresh build. If that chunk is
    -- still unloaded the reconcile waits instead of creating a second locker -- which
    -- is the whole reason the coordinates are persisted (RR_Locker.plan).
    if RR.CabLocker then
        RR.CabLocker.onSpawn(rec, tonumber(md.rrBoxX), tonumber(md.rrBoxY), tonumber(md.rrBoxZ))
    end
    -- Vehicle keep-out (Task 2.L). A session that ended with her parked left a wall
    -- standing in the save; it is re-derived from the pose, never restored, so what is
    -- there is a ghost. And alpha is NOT serialized (the cab locker's lesson), so an
    -- unswept ghost would be a VISIBLE signpost on the rails.
    if RR.ParkedWall then RR.ParkedWall.sweepGhosts(rec) end

    -- If the player was seated as driver at save time, put them back in the cab
    -- (setBlockMovement + camera pin + controls). rec.lastPose is set above, so the
    -- remount snaps them onto the seat rather than leaving them standing inside.
    if rec.rider and RR.Ride and RR.Ride.mountRecord then
        pcall(function() RR.Ride.mountRecord(rec, true) end)
    end

    print("[Railroader] re-adopted loco animalId=" .. tostring(id) .. " on route '" .. routeId
          .. "' at distance " .. string.format("%.1f", rec.distance) .. " (orientation restored).")
    return true
end

--------------------------------------------------------------------------
-- Scan the loaded cell for orphaned rr_loco animals and re-adopt them. Cheap
-- (usually 0-1 locos); runs on a ~1s interval from onTick + once on game start so
-- it fires after a reload once the loco's chunk has streamed in.
--------------------------------------------------------------------------
function TrainEntity.reacquire()
    if RR.MP and RR.MP.blocked() then return 0 end     -- connected client: don't adopt a
                                                       -- replicated rr_loco and start posing it
    local cell = getCell()
    if not cell then return 0 end
    local list = cell:getAnimals()
    if not list then return 0 end
    local n = 0
    for i = 0, list:size() - 1 do
        if adoptAnimal(list:get(i)) then n = n + 1 end
    end
    -- After (re-)adoption, cull stray collider segments left over from a prior
    -- session (they persist as animals but nothing re-pins them; see sweepOrphans).
    -- Runs every scan; owned/fresh segments are kept, so it's a no-op once clean.
    if RR.Collider and RR.Collider.sweepOrphans then pcall(RR.Collider.sweepOrphans) end
    -- Same for the truck entities (Task 3.C), and for the same reason: PZ persists them
    -- like any animal, nothing re-pins them, and the live loco has just been given a fresh
    -- pair. Runs after adoption so this session's own trucks are already owned.
    if RR.Trucks and RR.Trucks.sweepOrphans then pcall(RR.Trucks.sweepOrphans) end
    -- Standing cuts (Task 3.B-2 part 2 sub-step 3a) BEFORE the car sweep: a cut adopted in this
    -- scan owns its cars by the time the sweep asks, and one whose first car has not streamed
    -- in is still named by its cars' rrCarOf and left to wait.
    if RR.Cuts and RR.Cuts.reacquire then pcall(RR.Cuts.reacquire) end
    -- Cars (Task 3.B-1): unlike a truck a car IS persisted, so only one no locomotive owns is
    -- swept -- and one whose locomotive has not been adopted yet is left to wait for her.
    if RR.Cars and RR.Cars.sweepOrphans then pcall(RR.Cars.sweepOrphans) end
    return n
end

--------------------------------------------------------------------------
-- Re-anchor a loco's ACTIVE route on the switch graph, CENTRED on its current
-- world position and heading. Because the new route passes through the loco's exact
-- position (at arc sHere), swapping to it is always pose-continuous -- no teleport,
-- no "committed-past-the-fork" gate needed. This is also what makes a switch facing
-- AGAINST travel usable: re-anchoring once the loco is past it puts that switch on
-- the behind-walk, so backing up takes its branch (RR.TrackGraph.materializeThrough).
--
-- Called on the events that can change which rails are reachable: a switch thrown,
-- the loco reversing its travel direction, and spawn/reload. Optional wx,wy,fx,fy
-- override the position/facing (used on reload from the IsoAnimal's saved pose).
--------------------------------------------------------------------------
--
-- TWO GUARDS SINCE A MOD'S TRACK CAN COME AND GO (Task 3.E, docs/TRACK_EXTENSION_DESIGN.md §3.3,
-- §3.5 -- owner, 2026-10-19). Both are about one rule: a re-anchor NEVER MOVES HER.
--  * OFF THE GRAPH: no registered rail within OFF_GRAPH_TOL of where she stands (the mod that
--    owned her rails was removed, or has not registered yet) -- she is not taken to the nearest
--    rail of ours, however far; she is STRANDED where she is (TrainEntity.strand).
--  * NOT UNDER HER: a rebuild from her own route must pass where she stands, to UNDER_TOL. A
--    neighbouring parallel track is >= 0.707 tiles away, so a locate that picked it is refused
--    and she keeps the route she has.
-- Neither can fire on our track with no mod registered: she always stands on a rail of ours.
--------------------------------------------------------------------------
TrainEntity.reanchorRefused, TrainEntity.strandedCount = 0, 0
function reanchor(e, wx, wy, fx, fy)
    if not (e.baseId and RR.TrackGraph and RR.TrackGraph.has(e.baseId)) then return end
    local fromRoute = not wx
    local oldRoute, oldD = e.route, e.distance
    if not wx then
        if not e.route then return end
        local p = Spline.sample(e.route, e.distance or 0)
        wx, wy = p.x - (e.ox or 0), p.y - (e.oy or 0)
    end
    if not fx then
        fx = (e.lastPose and e.lastPose.dirX) or 1
        fy = (e.lastPose and e.lastPose.dirY) or 0
    end
    local TE = RR.TrackExt
    if TE then
        -- on the graph = a TRUCK point on a registered rail (TrackGraph.railGap says why trucks)
        local hw = halfWheelbase(e)
        local pts
        if fromRoute then
            local a, b = Spline.sample(e.route, (e.distance or 0) - hw), Spline.sample(e.route, (e.distance or 0) + hw)
            pts = { { x = wx, y = wy }, { x = a.x - (e.ox or 0), y = a.y - (e.oy or 0) }, { x = b.x - (e.ox or 0), y = b.y - (e.oy or 0) } }
        else
            pts = TE.trucks(wx, wy, fx, fy, hw)
        end
        local gap = RR.TrackGraph.railGap(e.baseId, pts)
        if gap > (e.derailed and TE.C.OFF_GRAPH_WRECK or TE.C.OFF_GRAPH_TOL) then
            TrainEntity.strand(e, wx, wy, fx, fy, fromRoute, gap)
            return
        end
    end
    -- locate + direction + build: RR_TrackGraph.anchorRoute, the one definition this and a
    -- standing cut (RR_Cuts, Task 3.B-2 part 2 sub-step 3a) both call
    local route, sHere, key = RR.TrackGraph.anchorRoute(e.baseId, wx, wy, fx, fy)
    if not route then return end
    if oldRoute and (fromRoute or oldRoute.stub) and TE and not TE.under(oldRoute, oldD, route, sHere) then
        e.routeStateKey = key                      -- asked and answered: not again until the graph moves
        TrainEntity.reanchorRefused = TrainEntity.reanchorRefused + 1
        print(string.format("[Railroader] re-anchor REFUSED -- the rebuilt route does not pass under her (%.2f, %.2f); she keeps her route",
              wx, wy))
        return
    end
    e.route         = route
    e.distance      = sHere
    e.routeStateKey = key
    if e.stranded then
        e.stranded = nil
        print(string.format("[Railroader] loco back on registered track at (%.1f, %.1f)", wx, wy))
    end
end

-- the reload path's call, reachable by the harness (a table field: this chunk is near Kahlua's local budget)
TrainEntity.reanchor = function(e, wx, wy, fx, fy) return reanchor(e, wx, wy, fx, fy) end

--------------------------------------------------------------------------
-- strand(e, wx, wy, fx, fy, fromRoute, dOff): STRANDED (Task 3.E §3.3, owner's pick (a)). She
-- stands where she is, does not move, and says why when the throttle is opened; the cab, the
-- engine and the save work as ever, and nothing is written that a later load would read
-- differently. With a route she already had (a graph change under a train standing on track that
-- went away) she KEEPS it -- it still describes exactly where her cars stand. With none worth
-- keeping (a load) she gets a straight stub through her own centre along her heading, long
-- enough for her consist (RR_TrackExt.stub). Either way every graph change re-tries the anchor,
-- and the first one that puts rails under her takes her back (reanchor, above).
--------------------------------------------------------------------------
function TrainEntity.strand(e, wx, wy, fx, fy, fromRoute, dOff)
    local was = e.stranded
    e.stranded = true
    e.routeStateKey = RR.TrackGraph.stateKey(e.baseId)
    if not (fromRoute and e.route) then
        local front, back = 0, 0
        for _, u in ipairs(e.units or {}) do
            local o = tonumber(u.offset) or 0
            if o > back then back = o end
            if -o > front then front = -o end
        end
        local route, sHere = RR.TrackExt.stub(wx, wy, 0, fx or 1, fy or 0,
                                              back + 15, front + 15)
        e.route, e.distance = route, sHere
    end
    if e.drive then e.drive.v = 0 end
    if not was then
        TrainEntity.strandedCount = TrainEntity.strandedCount + 1
        print(string.format("[Railroader] loco STRANDED at (%.1f, %.1f): no registered rail within %.1f tiles (nearest %.1f) -- she stays where she is",
              wx, wy, RR.TrackExt.C.OFF_GRAPH_TOL, tonumber(dOff) or -1))
    end
end
--------------------------------------------------------------------------
-- wheelsSetPoints(e) -> n: throw every switch under her that is set against the leg she rides
-- (RR_Coupling.pointsToSet), remembering the player's lever in RR_World.rrSprung, and spring back
-- every remembered switch nothing holds any more (RR_Coupling.springBack). The server's stepOnce
-- does the same through the same two rules. Saved like a throw from the menu, and heard like one.
-- A table field, not a local: this file's main chunk is near Kahlua's local budget.
--------------------------------------------------------------------------
TrainEntity._wheelScratch = {}
TrainEntity.wheelsThrown, TrainEntity.wheelsSprung = 0, 0
function TrainEntity.wheelsSetPoints(e)
    if not (RR.Coupling and RR.Coupling.pointsToSet and RR.Coupling.springBack) then return 0 end
    local function headHalfOf(rec)
        if RR.Cars and RR.Cars.headHalfCoupler and rec.animal then return RR.Cars.headHalfCoupler(rec) end
        return select(1, RR.Body.extents(0.7)) * 0.5
    end
    local wd
    pcall(function() wd = ModData.getOrCreate("RR_World") end)
    if not wd then return 0 end
    wd.rrSprung = wd.rrSprung or {}
    local sprung = wd.rrSprung
    local recs = RR.Body and RR.Body.records and RR.Body.records(TrainEntity._wheelScratch) or nil
    local function heard(sw)
        if ISRRThrowSwitch and ISRRThrowSwitch.throwSound and sw and sw.at then
            pcall(function()
                ISRRThrowSwitch.throwSound(getCell():getGridSquare(math.floor(sw.at.x),
                    math.floor(sw.at.y), math.floor(sw.at.z or 0)))
            end)
        end
    end
    local n = 0
    for _, t in ipairs(RR.Coupling.pointsToSet(e, headHalfOf, recs)) do
        local net = sprung[e.baseId] or {}
        sprung[e.baseId] = net
        if net[t.sw.id] == nil then net[t.sw.id] = RR.TrackGraph.getState(e.baseId, t.sw.id) end
        RR.TrackGraph.setState(e.baseId, t.sw.id, t.state)
        TrainEntity.wheelsThrown, n = TrainEntity.wheelsThrown + 1, n + 1
        print(string.format("[Railroader] switch '%s' (%s) pushed over to %s by the wheels (trailing move).",
              tostring(t.sw.id), tostring(e.baseId), t.state))
        heard(t.sw)
    end
    for _, b in ipairs(RR.Coupling.springBack(sprung, recs, headHalfOf)) do
        if b.state and RR.TrackGraph.getState(b.netId, b.swId) ~= b.state then
            RR.TrackGraph.setState(b.netId, b.swId, b.state)
            TrainEntity.wheelsSprung, n = TrainEntity.wheelsSprung + 1, n + 1
            print(string.format("[Railroader] switch '%s' (%s) sprang back to %s (the train is clear of the points).",
                  tostring(b.swId), tostring(b.netId), b.state))
            heard(b.sw)
        end
        if sprung[b.netId] then sprung[b.netId][b.swId] = nil end
    end
    if n > 0 and RR.SwitchPersist then pcall(RR.SwitchPersist.save) end
    return n
end

-- Published for RR_Cuts: a standing cut off a route with no switch graph (the demo route)
-- rebuilds its base route by the same lookup a reloaded locomotive does.
TrainEntity.buildRouteFor = function(routeId) return buildRouteFor(routeId) end

--------------------------------------------------------------------------
-- BROKEN (open) rail ends (Task 1.N step 6). A handful of authored end nodes carry
-- `open = true` in RR_RealRoutes.lua (cw_end, brandenburg, freight_terminal_2_end, ...) --
-- torn-up rails with no buffer. Reaching one AT SPEED derails; every other end clamp-stops.
--
-- The flag lives on route/edge NODE tables but does NOT survive RR_TrackGraph.materialize
-- (its push() copies only x/y/z/name), so a per-loco through-route loses it. We instead match
-- the reached endpoint against the authored open-end COORDINATES -- robust to materialization.
-- Built once (routes are registered at load, before any loco moves) and cached.
--------------------------------------------------------------------------
TrainEntity.DERAIL_OFFSET   = 1.5   -- tiles: small lateral off-rail shove for the frozen wreck pose
TrainEntity.DERAIL_YAW_DEG  = 22    -- deg: yaw the frozen heading off the rail line so the wreck sits
                                    -- at an ANGLE (jackknife), not merely shifted parallel. 0 = old parallel slide.
TrainEntity.DERAIL_SETTLE_TIME = 0.4  -- s: slide/rotate from the on-rail pose to the final wreck pose
                                      -- (ease-out lurch) instead of teleporting. 0 = instant snap.
-- WHERE THE BROKEN ENDS ARE -- moved to RR_Obstacle 2026-08-26 and DELETED here (the
-- WET_FAC rule), because the dedicated server needed the same answer and had none: she
-- reached the torn-off end of the Brandenburg branch, stopped, and could be driven back
-- (MP defect (AI)). The rule now has one definition and two callers, like RR_Calib and
-- RR_Engine.startAdvance. Do not re-add a private copy here.
local function isOpenEndNear(wx, wy)
    return RR.Obstacle and RR.Obstacle.isOpenEndNear and RR.Obstacle.isOpenEndNear(wx, wy) or false
end

--------------------------------------------------------------------------
-- derail(e, absV, cause): put a loco into the TERMINAL off-rails state (Task 1.N step 6).
-- Condition-INDEPENDENT (distinct from the Step-5 immobilize soft-lock): the loco DETACHES
-- from the spline and freezes at a dead off-rail pose (captured here = the current pose nudged
-- a little sideways off the rails), engine OFF, controls refuse (HUD DERAILED). It is an
-- IsoAnimal, so this is state + a small displacement + an impact one-shot -- NOT a deformed
-- mesh (a wreck mesh is a later art task, honest about the limit as the crush doc is about
-- ragdoll). The depot-spawn flag stays SET (no replacement). Idempotent.
--------------------------------------------------------------------------
function TrainEntity.derail(e, absV, cause)
    if not e or e.derailed then return end
    absV = absV or math.abs((e.drive and e.drive.v) or 0)
    -- Freeze at the current pose + a small lateral off-rail displacement (doc: state +
    -- displacement, not a mesh). poseFor gives a fresh table, so mutating it is safe.
    local pose = poseFor(e, e.distance)
    -- Capture the ON-RAILS pose (pre-displacement) as the START of the settle slide.
    local startPose = { x = pose.x, y = pose.y, z = pose.z, dirX = pose.dirX, dirY = pose.dirY }
    -- Shove her off to one side and yaw the frozen heading toward the side she went, so
    -- the wreck sits at an ANGLE instead of exactly parallel to the rails -- a real derail
    -- jackknifes, a pure lateral slide reads as "still on the line". A little random
    -- spread per wreck; dirX/dirY start as the exact rail tangent. Baked into
    -- e.derailPose (persisted), so a reload keeps this angle.
    --
    -- THE ARITHMETIC MOVED TO RR_Wreck.derailPose ON 2026-08-19 and is no longer ours
    -- alone: multiplayer set the derailed FLAG and left her square on the rails, because
    -- this lived in a client file the server never loads (owner, in game). The knobs below
    -- stay here and stay live; only the shape is shared. The inline fallback is kept for
    -- hard rule 2's failure mode -- a module that failed to parse must not cost
    -- singleplayer its wreck pose as well.
    local off = TrainEntity.DERAIL_OFFSET or 1.5
    local rx, ry = -(pose.dirY or 0), (pose.dirX or 0)      -- right of travel
    local rl = math.sqrt(rx * rx + ry * ry)
    if rl > 1e-6 then rx, ry = rx / rl, ry / rl else rx, ry = 1, 0 end
    if RR.Wreck and RR.Wreck.derailPose then
        local rnd
        pcall(function() rnd = ZombRandFloat(0, 1) end)
        -- to HER side of the accordion (RR_Cars.sideOf, by her index in the consist) and with
        -- her FRONT end, in the direction she was going, thrown out (owner, 2026-09-19)
        local hi = (RR.Cars and RR.Cars.headIndex and RR.Cars.headIndex(e)) or 1
        local side = (RR.Cars and RR.Cars.sideOf) and RR.Cars.sideOf(e, hi) or 1
        local sign = nil
        if RR.Cars and RR.Cars.travelVec and RR.Wreck.impactSign then
            local tx, ty = RR.Cars.travelVec(e)
            if tx then sign = RR.Wreck.impactSign(pose.dirX, pose.dirY, tx, ty) end
        end
        local w = RR.Wreck.derailPose(pose, off * side, (TrainEntity.DERAIL_YAW_DEG or 0) * side, rnd, sign)
        pose.x, pose.y, pose.z = w.x, w.y, w.z
        pose.dirX, pose.dirY = w.dirX, w.dirY
    else
        pose.x = pose.x + rx * off
        pose.y = pose.y + ry * off
        local fx, fy = pose.dirX or 0, pose.dirY or 0
        local yaw = math.rad(TrainEntity.DERAIL_YAW_DEG or 0)
        if yaw ~= 0 then
            pcall(function() yaw = yaw * ZombRandFloat(0.6, 1.15) end)
            local c, s = math.cos(yaw), math.sin(yaw)
            pose.dirX = fx * c - fy * s
            pose.dirY = fx * s + fy * c
        end
    end
    e.derailPose = pose
    -- Settle slide: animate startPose -> derailPose over DERAIL_SETTLE_TIME instead of snapping
    -- (a lurch off the rails reads better than a teleport). Transient (NOT persisted): a reload
    -- mid-slide just shows the final wreck pose. 0 => instant.
    local dur = TrainEntity.DERAIL_SETTLE_TIME or 0
    e.derailAnim = (dur > 0) and { t = 0, dur = dur, from = startPose } or nil
    e.derailed   = true
    -- A NEW WRECK IS A NEW JOB (Task 2.M). rerail() already voids the job, so on every
    -- path we ship today this is a no-op -- it is here so that a locomotive re-railed by
    -- some future route that forgets to clear it cannot start her second recovery halfway
    -- up the skid.
    e.job        = nil
    if e.drive then e.drive.v = 0; e.drive.brakeLevel = 0 end
    e.throttle   = 0
    -- Release the brake at the wreck. Drive.step no longer runs once derailed, so it can't ramp
    -- brakeLevel back down -- if the driver held Space at the moment of the derail it would stay
    -- "applied" forever and the brake apply/squeal LOOP (Sound.update reads e.drive.brakeLevel)
    -- would play non-stop. Zero both the input and the ramped level here; tickDerailed re-asserts
    -- them each tick so a still-held Space (RR_Ride keeps polling) can't re-apply it.
    e.brakeInput = 0
    -- Engine dies (organs fail). Same shutdown as a stall -- no shutdown honk here: the derail
    -- one-shot IS the sound event.
    if e.engine and Engine then Engine.stop(e.engine) end
    -- Derail one-shot: blast + metal-debris collapse layered on the speed tier (RR_Sound already
    -- supports the `derailed` flag). Reused for both triggers (impact + broken end).
    if RR.Sound and RR.Sound.hardImpact then
        pcall(function() RR.Sound.hardImpact(e, absV, true) end)
    end
    -- Zombie-audible half, scaled by the CAUSE (this is the only place that knows it):
    -- a strike hard enough to put 112 t on the ground is horn-loud, whereas running off a
    -- broken open end just drops the wheels into the ballast -- a grind, not a bang. Passing
    -- the contact class ("hard") vs nil is what selects DERAIL_IMPACT vs DERAIL_ALONE.
    if RR.Sound and RR.Sound.impactNoise then
        local kind = (cause == "hard impact") and "hard" or nil
        pcall(function() RR.Sound.impactNoise(e, kind, absV, nil, nil, nil, true) end)
    end
    stashState(e)   -- persist immediately so a save right after the wreck keeps it derailed
    print(string.format("[Railroader] DERAILED (%s) at v=%.2f m/s (%.0f km/h) -- terminal, off the rails.",
          tostring(cause or "?"), absV, absV * 3.6))
end

--------------------------------------------------------------------------
-- rerail(e): the exact inverse of derail() -- lift the loco back onto its rails at the
-- spot it left them and hand the controls back. This is a DEV/RECOVERY tool, not a
-- gameplay mechanic: derailment is terminal by design (Task 1.N step 6, owner decision A)
-- and a real re-railing mechanic -- a crane, a crew, hours of work -- is the deferred
-- owner-B plan. Its only caller in a shipping build is the debug-gated context-menu entry
-- (RR_RerailMenu) plus the console helper below.
--
-- e.distance is untouched by the wreck (derail freezes the POSE, not the mileage), so the
-- spline pose at e.distance is still the point where the wheels came off -- no search, no
-- nearest-node guess. Everything the wreck froze is put back at rest: the controls, the
-- brake ramp (see derail's note on the squeal loop), the once-per-contact HARD latch.
--
-- What it deliberately does NOT do: repair `condition`, refuel, or restart the diesel.
-- A hard impact debits condition (Step 5) and a derail kills the engine; re-railing is
-- about the rails alone. So a loco re-railed after a heavy hit can come back OUT OF ORDER
-- and refuse to crank -- that is the real state, and silently healing it here would hide
-- exactly the bug a tester is re-railing to look at. The current condition is logged so
-- the answer is in console.txt.
--------------------------------------------------------------------------
function TrainEntity.rerail(e)
    if not e or not e.derailed then return false end
    if not (e.animal and e.route) then return false end
    e.derailed   = false
    e.derailPose = nil
    e.derailAnim = nil          -- transient settle slide; nothing to un-animate
    e.throttle   = 0
    e.brakeInput = 0
    if e.drive then e.drive.v = 0; e.drive.brakeLevel = 0 end
    e.speed = 0
    e._hardImpactDone = false   -- re-arm the once-per-contact impact latch (derail set it)
    -- Back on the spline THIS instant rather than next tick: the collider chain, the rider
    -- pin and the crush sweep all hang off e.lastPose, so a frame posed at the wreck spot
    -- with `derailed` already false would drag them across the gap.
    local pose = poseFor(e, e.distance)
    applyPose(e.animal, pose)
    pinBody(e)
    e.lastPose = pose
    -- Drop the persisted wreck pose as well. stashState writes rrDerailed=false on its own,
    -- but it only REWRITES rrDerailX.. while derailed -- stale coords left in modData would
    -- be what a future reacquire snapped to if the flag ever came back.
    local md = e.animal:getModData()
    md.rrDerailX, md.rrDerailY, md.rrDerailZ   = nil, nil, nil
    md.rrDerailDX, md.rrDerailDY               = nil, nil
    -- THE JOB IS OVER, whichever door lifted her: the procedure's last pass, the debug
    -- back door, an admin. Task 2.M section 9 states it as "she has not been moved, or
    -- the job voids" -- and this function IS her being moved. Cleared on the record AND
    -- in modData, because stashState only ever WRITES these three while a job exists:
    -- left behind, they would be read back by the next reacquire as work banked on a
    -- locomotive that is standing on the rails.
    e.job = nil
    Rerail.clearJob(md)
    stashState(e)
    -- THE WHOLE TRAIN IS LIFTED (3.B-2): a wrecked car behind a re-railed locomotive would
    -- leave the train stuck exactly as before, which is not what anybody lifting her wants.
    if RR.Cars and RR.Cars.rerail then RR.Cars.rerail(e) end
    print(string.format(
        "[Railroader] RE-RAILED at d=%.2f (%.1f,%.1f) -- engine still OFF, condition %.2f.",
        e.distance or 0, pose.x or 0, pose.y or 0,
        (e.engine and e.engine.condition) or -1))
    return true
end

--------------------------------------------------------------------------
-- tickDerailed(e, dt): per-tick handling for a DERAILED loco. The driving pipeline is
-- SKIPPED (no Drive.step / ObstacleSweep / reanchor / end-clamp / throttle -- organs fail),
-- but we STILL applyPose the FROZEN pose so the alpha/cull pin, the collider pin and the
-- rider pin keep working against a frozen frame instead of vanishing (the animal would
-- otherwise drift off under its own AI). A copy is posed each tick so the per-direction
-- Calib offset applyPose adds can't accumulate into e.derailPose.
--------------------------------------------------------------------------
local function tickDerailed(e, dt, dtGame)
    if e.behavior then pcall(function() e.behavior:setBlockMovement(true) end) end
    local dp = e.derailPose
    if not dp then return end
    -- Settle slide (DERAIL_SETTLE_TIME): ease-out from the on-rail START pose to the final wreck
    -- pose over a few ticks, so the loco lurches off the rails instead of teleporting. dt is the
    -- capped sim step (fast-forward/hitch safe). Once done, e.derailAnim is cleared and every
    -- later tick poses the final wreck pose directly.
    local pose
    local anim = e.derailAnim
    if anim then
        anim.t = (anim.t or 0) + (dt or 0)
        local u = anim.t / (anim.dur or 1)
        if u >= 1 then u = 1; e.derailAnim = nil end
        local eu = 1 - (1 - u) * (1 - u)                       -- ease-out (fast then settle)
        local f  = anim.from
        local dx = f.dirX + (dp.dirX - f.dirX) * eu            -- nlerp the heading (small angle => fine)
        local dy = f.dirY + (dp.dirY - f.dirY) * eu
        local dl = math.sqrt(dx * dx + dy * dy)
        if dl > 1e-6 then dx, dy = dx / dl, dy / dl else dx, dy = dp.dirX, dp.dirY end
        pose = { x = f.x + (dp.x - f.x) * eu, y = f.y + (dp.y - f.y) * eu,
                 z = (f.z or 0) + ((dp.z or 0) - (f.z or 0)) * eu, dirX = dx, dirY = dy }
    else
        pose = { x = dp.x, y = dp.y, z = dp.z, dirX = dp.dirX, dirY = dp.dirY }
    end
    applyPose(e.animal, pose)
    pinBody(e)
    e.speed    = 0
    e.lastPose = pose
    -- Keep the controls dead against the frozen wreck. RR_Ride.onTick loads BEFORE us and may
    -- re-poll a still-held Space into e.brakeInput; force everything to rest here (before
    -- Sound.update, which reads e.drive.brakeLevel) so the brake apply/squeal loop stays silent.
    e.brakeInput = 0
    e.throttle   = 0
    if e.drive then
        e.drive.brakeLevel = 0
        -- AND THE **EFFECTIVE** NOTCH, which is the one everything downstream reads
        -- (owner, 2026-09-04: *"after the derail I started her and she sounded like she
        -- was at a high notch, and the gauges agreed -- the notch she was on when she came
        -- off"*). `throttle` is the HANDLE and `notchEff` is the engine answering it, ramped
        -- by `Drive.step` -- and Drive.step never runs on a wreck, so whatever the loadmeter
        -- was reading at the moment she left the rails was frozen there for ever. Nobody saw
        -- it while a wreck could not be started, because every consumer is gated on the
        -- diesel running: RR_Sound's engineMix and its zombie-noise radius, and the HUD's
        -- ammeter and rev counter (RR_HudModel.ampFrac / rpmFrac). Ungating the starter
        -- gave the frozen number a voice.
        e.drive.notchEff = 0
    end
    if RR.Ride and RR.Ride.current == e and RR.Ride.pinRider then
        RR.Ride.pinRider(e)
    end
    stashState(e)
    if RR.Sound then RR.Sound.update(e, dt) end        -- engine off => loops silenced, mix stays coherent
    -- The cars stay on the rails where they stood: she came off them, they did not. Posed
    -- BEFORE the collider, which walls every unit (3.B-2) -- same order as the driving path.
    if RR.Cars then RR.Cars.update(e, dt) end
    if RR.Collider then RR.Collider.update(e, dt) end  -- keep the collider pinned to the wreck
    if RR.Trucks then RR.Trucks.update(e, dt) end      -- ...and the trucks (rigid on a wreck)
    if RR.Trucks then RR.Trucks.poseCouplers(e, dt) end -- her couplers, after the cars' solve
    if RR.BodyPieces then RR.BodyPieces.update(e) end   -- a wreck's pieces lie with her (Task 3.G)
    -- A wreck is standing still by definition, so she gets the vehicle keep-out too
    -- (Task 2.L) -- a car should not drive through a derailed locomotive either.
    if RR.ParkedWall then RR.ParkedWall.update(e, dt) end
    -- dtGAME for the battery (2026-08-26), like fuel and the cooling water beneath:
    -- a burning lamp is a clock quantity, not a motion one, so it is not billed on
    -- the capped physics step. A wreck's lights still drain her -- she is dead on the
    -- ballast, not switched off.
    if RR.LightsRender then RR.LightsRender.update(e, dt, dtGame) end
    -- A RUNNING WRECK IS A RUNNING DIESEL (owner, 2026-09-04). Until the starter was
    -- ungated a derailed locomotive could not be turning, so this path never needed an
    -- engine tick; now that Task 2.M's pull is worked from her cab with the diesel
    -- running, leaving it out would make an idling wreck a perpetual-motion machine --
    -- no fuel burned, no bank charged, no stall when the tank runs dry, and a locomotive
    -- you could leave idling for a week to keep her battery topped up.
    --
    -- IDLE ONLY, and the difference from the driving path is not laziness: load is 0
    -- because the throttle is refused on a wreck, and the under-load stall roll cannot
    -- apply for the same reason (it is gated on `throttle > 0` up there). Warm-up runs,
    -- because a diesel that has just caught warms up wherever it is standing. dtGAME,
    -- like every other chemistry quantity here.
    local weng = e.engine
    if weng and Engine and weng.running then
        Engine.warmupTick(weng, dtGame)
        if Engine.runTick(weng, dtGame, 0) then
            Engine.stop(weng)
            if RR.Sound and RR.Sound.engineStall then
                pcall(function() RR.Sound.engineStall(e) end)
            end
            print("[Railroader] engine STALLED (out of fuel) on a derailed locomotive.")
        end
    end
    -- Cab shelter/warmth (Task 1.P) keeps running on a wreck: it is still a cab with a
    -- roof and a seat in it, and the block goes on giving up its heat for half an hour
    -- after the engine died. Same call as the driving path, so a driver who survived the
    -- derail can sit out the rain in it -- which is the same reason he is allowed to
    -- sleep in it (RR_SleepRules).
    if RR.CabClimate then RR.CabClimate.update(e, dtGame or dt) end
    -- The locker too, and on REAL dt: it is world-object churn, not simulation, so it
    -- must not reconcile forty times faster under fast-forward. A wreck is standing
    -- still, so this settles to a no-op after the first pass -- but it has to run at
    -- least once, or a loco that derailed before its first reconcile would never get
    -- one and the driver's stores would be unreachable.
    if RR.CabLocker then RR.CabLocker.update(e, dt) end
    if RR.LockerAccess then RR.LockerAccess.stamp() end   -- after pinRider; see the driving path
    -- No Crush: a stationary derailed loco is a wall, not a weapon.
end

--------------------------------------------------------------------------
-- Per-tick driver. Integrates each entity's physics (RR_Drive) into a signed 1D
-- distance and snaps it onto the spline pose. Open routes stop hard at the ends
-- (buffer stop): distance is clamped and speed zeroed so it can't "wind up".
--------------------------------------------------------------------------
local reacquireTick = 0
-- A WRECKED CAR HOLDS THE TRAIN (Task 3.B-2 part 1), AND SO DOES A DEAD ONE (part 2). The
-- driver is told in the vanilla refusal channel (the red halo, as RR_Ride.sayBad), no more
-- than once every three seconds while he holds the throttle against it -- a train that will
-- not move and says nothing is the dome-light lesson again. Two keys, because the two
-- states want two different things of the player: a wreck is LIFTED, a dead car is REPAIRED,
-- and one line for both would send him looking for the wrong tool.
-- `arg` (optional) is the car's NUMBER as the player reads it (Car 1 = the one behind her),
-- handed to getText as its %1 -- so a driver in the cab is told WHICH car to go and repair
-- (owner, 2026-09-17: the train is held, and the player has to be able to find the car).
local function sayStuck(e, key, fallback, arg)
    local now = (getTimestampMs and getTimestampMs()) or 0
    if (e._stuckSaid or -1e9) + 3000 > now then return end
    e._stuckSaid = now
    local p = getPlayer()
    if not p then return end
    pcall(function()
        local txt
        if arg ~= nil then txt = getText(key, arg) else txt = getText(key) end
        if not txt or txt == "" or txt == key then txt = fallback end
        HaloTextHelper.addBadText(p, txt)
    end)
end

-- crewHurt(e, v, derailed, why): a FULL STOP from v m/s has just happened to her -- hurt
-- whoever sits in her cab, the way a car crash hurts its occupants (RR_CrewInjury, owner
-- 2026-09-19). Singleplayer's crew is the one local rider; the server walks its own seat
-- list (RR_ServerCollision / RR_ServerTrain), and a connected client never runs this file's
-- tick. Below ~3 m/s it costs nothing, so a buffer met at a walk and a coupling are free.
-- carsWere (2026-10-23): CI.wasDerailed(e) taken BEFORE the strike derailed any car. The local
-- player riding one of her CARS (RR_CarInteriorClient.cur) is hurt from the same stop with no cab
-- round him (CI.hurtRiders). Unreachable in ordinary singleplayer -- she does not move with an
-- empty cab -- but the debug cruise (G) moves her, and the rule should be the server's one.
local crewScratch = { idx = {} }   -- idx: the rider's car index, kept apart from the array part
local function crewHurt(e, v, derailed, why, carsWere)
    local CI = RR.CrewInjury
    if not (CI and CI.hurtCrew) then return end
    local p = getPlayer()
    if not p then return end
    if e.rider and RR.Ride and RR.Ride.current == e then
        crewScratch[1] = p
        CI.hurtCrew(crewScratch, v, derailed, why)
        crewScratch[1] = nil
        return
    end
    -- Task 3.H W4 (owner, 2026-11-02): the man standing on HER walkway stops dead with her too -- the
    -- same rule, no cab round him, knocked down where he stands (RR_LocoWalkClient.hurtOnStop)
    local LWC = RR.LocoWalkClient
    if LWC and LWC.hurtOnStop and LWC.onHer and LWC.onHer(e) then
        LWC.hurtOnStop(e, v, derailed, why)
        return
    end
    local Cl = RR.CarInteriorClient
    local cur = Cl and Cl.cur
    local i = cur and CI.carIndex and CI.carIndex(e, cur.id)
    if i and CI.hurtRiders then
        crewScratch[1], crewScratch.idx[1] = p, i
        CI.hurtRiders(e, crewScratch, crewScratch.idx, carsWere, v, tostring(why) .. ", riding a car")
        crewScratch[1], crewScratch.idx[1] = nil, nil
    end
end
TrainEntity.crewHurt = crewHurt

-- hasCars(e): is at least one car coupled to her? A car is any unit that is not her; the
-- list is in route order since 3g, so this is true for cars at her nose as well as her tail.
-- A bare locomotive -- no unit list, or a list of one -- is false. The rule is
-- RR_Train.hasCars since step 4g (the server and the MP client ask the same function).
function TrainEntity.hasCars(e)
    return RR.Train.hasCars(e)
end

-- The consist halo (3e): names the book and says the cars can be cut off -- the two ways
-- out, in the order a player can take them. On sayStuck's clock, so a held W speaks once
-- every three seconds and not every tick.
local function sayConsist(e)
    sayStuck(e, "IGUI_RR_NoConsist",
             "Cars coupled: pulling a train is in Air Brake and Train Handling Rules. "
             .. "Uncouple the cars to run light")
end

--------------------------------------------------------------------------
-- A LOCOMOTIVE FAR FROM EVERY PLAYER, STANDING (2026-11-04, players' reports: "it passively causes lag
-- even when I'm not near the railroader"). Every record went through the WHOLE per-tick pipeline below --
-- pose, sound, cars, collider, trucks, body pieces, crush, parked wall, lights, cab heat, locker -- on
-- every frame of the session, wherever she stood: a train parked at the depot cost the player in
-- Louisville what it costs beside her. Far away and standing, nothing of that changes anything a player
-- can see or meet (her squares are not loaded; RR_Near's R is past the streamed cell and past our
-- loudest sound), and the parts that are TIME -- the diesel burning, warming, starving; the lamps
-- billing the battery; the cab water cooling -- keep running here, on the game clock, exactly as before.
-- The moment a player comes within RR_Near's reach the full pipeline takes her back at the same mileage
-- (nothing moved, so nothing jumps). A record that can move by itself -- rolling, or with power in a
-- direction (an empty cab left at notch with the reverser set) -- is never far-fast: it is simulated.
-- Knob TrainEntity.FAR_FAST = false = the old full pipeline for every record (an A/B).
--------------------------------------------------------------------------
TrainEntity.FAR_FAST = true
TrainEntity.FAR_STASH_EVERY = 30         -- ticks between modData stashes of a far record
TrainEntity.farTicks = 0

-- engineChem(e, eng, dtGame): the diesel's chemistry for one tick -- warm-up, fuel burn and the dry-tank
-- stall, and the worn engine's under-load stall. ONE definition for the full pipeline and the far one.
local function engineChem(e, eng, dtGame)
    -- Chemistry runs on GAME time: an idling loco left under x40
    -- fast-forward drinks its tank 40x faster, like a running car.
    Engine.warmupTick(eng, dtGame)
    local load = ((e.drive and e.drive.notchEff) or 0) / Drive.C.NOTCH_MAX
    if Engine.runTick(eng, dtGame, load) then  -- tank just ran dry
        Engine.stop(eng)
        if RR.Sound and RR.Sound.engineStall then pcall(function() RR.Sound.engineStall(e) end) end
        print("[Railroader] engine STALLED (out of fuel).")
    end
    -- Periodic UNDER-LOAD stall (Task 1.N step 5): a worn engine can die at
    -- random while pulling. ONLY while in traction (throttle > 0) and below
    -- STALL_AT -- an idling/coasting loco must never die on its own (that just
    -- annoys). The timer accrues GAME time of loaded running; every
    -- STALL_CHECK_PERIOD it rolls stallChancePerMin. reacquire still leaves eng
    -- valid here (we're inside `if eng.running`).
    if eng.running and (e.throttle or 0) > 0
       and (eng.condition or 1) < Engine.C.STALL_AT then
        e._stallTimer = (e._stallTimer or 0) + dtGame
        if e._stallTimer >= Engine.C.STALL_CHECK_PERIOD then
            e._stallTimer = 0
            local pd = Engine.stallChancePerMin(eng.condition)
            if pd > 0 and ZombRandFloat(0, 1) < pd then
                TrainEntity.stallEngine(e, "load")
            end
        end
    end
end

-- farStill(e): far from every player (RR_Near), nobody aboard, standing, and unable to move by herself
function TrainEntity.farStill(e)
    if TrainEntity.FAR_FAST == false or not e then return false end
    local N = RR.Near
    if not (N and N.rec) or N.rec(e) then return false end
    if e.rider or (RR.Ride and RR.Ride.current == e) then return false end
    if e.derailAnim then return false end                       -- a wreck still sliding off the rails
    local v = (e.drive and e.drive.v) or 0
    if v > 1e-6 or v < -1e-6 then return false end
    local eng = e.engine
    if eng and eng.running and not e.derailed and (e.throttle or 0) > 0 and (e.reverser or 0) ~= 0 then
        return false                                            -- power in a direction: she would move
    end
    return true
end

-- tickFar(e, dtGame): what time does to a far, standing locomotive -- nothing else
local function tickFar(e, dtGame)
    TrainEntity.farTicks = TrainEntity.farTicks + 1
    if (e._restartCooldown or 0) > 0 then
        e._restartCooldown = math.max(0, e._restartCooldown - dtGame)
    end
    local eng = e.engine
    local wasRunning = eng and eng.running
    if eng and eng.running and not e.derailed then engineChem(e, eng, dtGame) end
    if eng and eng.running and Engine.engineDead(eng) then
        Engine.stop(eng)
        if RR.Sound and RR.Sound.engineStop then pcall(function() RR.Sound.engineStop(e) end) end
    end
    if RR.LightsRender and RR.LightsRender.bill then RR.LightsRender.bill(e, dtGame) end
    if RR.CabClimate and RR.CabClimate.cool then RR.CabClimate.cool(e, dtGame) end
    e.speed = 0
    -- the save sees her a few ticks late at worst (a far record changes only by the clock), and at
    -- once when the diesel has just died
    e._farStash = (e._farStash or 0) - 1
    if e._farStash <= 0 or (wasRunning and not eng.running) then
        e._farStash = TrainEntity.FAR_STASH_EVERY
        stashState(e)
    end
end

local function onTick()
    -- The whole drive/pose/crush loop is client-side and unauthoritative (RR_MP). On a
    -- connected client with the netcode present the SERVER owns it (RR_ServerTrain) and
    -- RR_MPClient renders what it sends, so we stand down ahead of the RR_MP rule rather
    -- than through it: `blocked()` reads RR.MPClient too (RR_MP:101), but only via a cache
    -- that is filled once and cleared on OnGameStart -- and this must not depend on when
    -- that cache was taken. In solo RR.MPClient is nil (RR_MPClient returns on its first
    -- line), so this reads exactly as it did before.
    if RR.MPClient or (RR.MP and RR.MP.blocked()) then return end
    -- Re-adopt persisted locos after a reload / chunk stream-in (Task 1.G). Must
    -- run BEFORE the empty-active early-out: on load `active` is empty until we do.
    reacquireTick = reacquireTick + 1
    if reacquireTick >= 60 then
        reacquireTick = 0
        pcall(TrainEntity.reacquire)
    end

    if #TrainEntity.active == 0 then return end
    local mult   = currentMult()
    local dtGame = Drive.dtGame(mult)   -- clock time: fuel / battery / warm-up
    local dt     = Drive.dtSim(mult)    -- motion step, capped (see currentMult)
    -- timed by part only while the profiler is armed (RR_Prof; Zomboid/Lua/RR_prof.txt in
    -- singleplayer) -- the owner's 2026-10-27 profile had this whole tick at 7-20 ms while driving
    local P = RR.Prof
    local timed = P and P._hooked and P.enabled
    local tT = nil
    local function lap(name) if timed then P.add(name, tT); tT = P.now() end end
    for _, e in ipairs(TrainEntity.active) do
        if timed then tT = P.now() end
        -- The combat shield, re-asserted before the branch so a DERAILED loco keeps it too
        -- (defect (N)).  suppressAI runs once, at the moment an animal becomes ours; this
        -- covers the window before that -- a body streamed back in by the animal manager, or
        -- one whose adoption is a frame late -- and it costs one field write.
        -- pcall(f, arg) rather than pcall(closure): a per-frame closure is exactly what the
        -- v1.0.1 pass went round deleting.
        if e.animal then pcall(setShootableOff, e.animal) end
        -- A dead animal fails the gate below in SILENCE -- no drive, no warm-up, no pose.
        -- Brought back first, and said (Белка's co-op server, 2026-09-13).
        if e.animal then keepAlive(e) end
        if e.animal and TrainEntity.farStill(e) then
            -- far from every player and standing (RR_Near): the clock's part only -- see tickFar
            tickFar(e, dtGame)
        elseif e.animal and not e.animal:isDead() and e.derailed then
            -- TERMINAL off-rails state (Task 1.N step 6): skip the whole driving pipeline, just
            -- pin the frozen wreck pose (+ collider/rider/alpha). Same-depth elseif below keeps
            -- the driving branch un-re-indented.
            tickDerailed(e, dt, dtGame)
        elseif e.animal and not e.animal:isDead() then
            -- Re-assert AI suppression: setBlockMovement auto-clears after ~8s.
            if e.behavior then pcall(function() e.behavior:setBlockMovement(true) end) end

            -- Post-stall restart cool-down (Task 1.N step 5): tick down on GAME time so it
            -- also elapses under fast-forward. The starter is gated on it in RR_Ride.
            if (e._restartCooldown or 0) > 0 then
                e._restartCooldown = math.max(0, e._restartCooldown - dtGame)
            end

            -- Engine gate (engine-start mechanic): a running engine burns fuel by
            -- load, recharges its battery, and warms up (limiting power for a few
            -- seconds after catching). When NOT running the throttle delivers no
            -- tractive power at all -- but the loco can still coast and be braked,
            -- so an off engine on a grade will roll. Fuel exhaustion stalls it.
            local effThrottle = e.throttle or 0
            local eng = e.engine
            if eng then
                if eng.running then
                    -- the warm-up, the fuel burn, the dry-tank and the under-load stall (engineChem:
                    -- one definition with the far path above)
                    engineChem(e, eng, dtGame)
                    -- Licence gate (Task 1.F): an unlicensed driver in the seat gets notch
                    -- 0 -- a running loco still coasts and brakes under them, it just makes
                    -- no tractive power. An EMPTY cab (debug G cruise) is unrestricted.
                    -- IMMOBILIZATION (Task 1.N step 5): maxNotch ALSO returns 0 when condition
                    -- has fallen to 0, so a run-down loco makes no power even while the diesel
                    -- runs -- the immobilize gate lives inside maxNotch (pure), so this line
                    -- (already the running-throttle clamp) needs no change to honour it.
                    -- Ask RR_Ride rather than reading e.licensed raw: the cache is CLEARED
                    -- (set to nil) when the driver finishes an operating manual in the seat,
                    -- and a raw `~= false` read would score that nil as "licensed" for the
                    -- frames before something else repopulated it. isLicensed re-derives.
                    local env = e.rider and
                        { licensed = (not (RR.Ride and RR.Ride.isLicensed)) or RR.Ride.isLicensed(e) }
                        or nil
                    -- A TRAIN WANTS THE TRAIN-HANDLING PERMIT (Task 3.B-2 part 2, sub-step 3e;
                    -- owner decision 3b). With at least one car coupled -- ahead of her or behind,
                    -- the list is in route order -- and a driver who does not hold
                    -- RR_Training.mayConsist, maxNotch answers 0 (RR_Engine.consistBlocked): the
                    -- starter, the reverser and the brake all work, a rolling train coasts on,
                    -- and the one thing withheld is traction. Same empty-cab rule as the licence
                    -- above: no rider (debug G cruise), no env, no restriction. The halo is said
                    -- only while he holds the throttle open against it, like a wreck's.
                    if env then
                        env.cars    = TrainEntity.hasCars(e)
                        env.consist = (not env.cars) or (not (RR.Ride and RR.Ride.mayConsist))
                                      or RR.Ride.mayConsist(e)
                        if env.licensed and Engine.consistBlocked(env) and (e.throttle or 0) > 0 then
                            sayConsist(e)
                        end
                    end
                    effThrottle = math.min(effThrottle, Engine.maxNotch(eng, env))
                else
                    effThrottle = 0
                end
            end

            -- Condition traction debuff (Task 1.N step 5): a worn engine makes less tractive
            -- effort and can't reach line speed. tractionMult is 1.0 while healthy (cond >= 0.5),
            -- ramping to ~0.5 as condition dies (floored so it can always crawl home). Fed as a
            -- pure input into RR_Drive (scales force + caps V_MAX).
            local tractionMult = eng and Engine.tractionMult(eng.condition or 1) or 1.0
            -- THE TRAIN'S MASS (Task 3.B-2 part 2): the consist's kg -- hers plus every car's
            -- -- fed to RR_Drive as a pure input beside tractionMult. RR_Cars.mass answers
            -- RR_Drive.C.MASS for a bare locomotive, so without cars this is the old physics
            -- exactly; without RR_Cars at all, nil is the same answer inside Drive.step.
            local mass = (RR.Cars and RR.Cars.mass) and RR.Cars.mass(e) or nil
            -- THE TRIP STOP (Task 3.E C2): RR_TrackExt.tripControls -- no traction and the brake
            -- full until she stands, while a trip holds her
            local brakeEff = e.brakeInput
            if RR.TrackExt then effThrottle, brakeEff = RR.TrackExt.tripControls(e, effThrottle, brakeEff) end
            local controls = { reverser = e.reverser, throttle = effThrottle,
                               brakeInput = brakeEff, tractionMult = tractionMult,
                               mass = mass }
            local d0 = e.distance
            local delta = Drive.step(e.drive, controls, dt)
            -- which way she is going, recorded BEFORE a contact below zeroes the speed: a wreck
            -- throws out the end that took the blow (RR_Wreck.impactSign, owner 2026-09-19)
            if (e.drive.v or 0) > 0 then e._travelSign = 1 elseif (e.drive.v or 0) < 0 then e._travelSign = -1 end
            e.distance = e.distance + delta
            -- THE STOP IS MEASURED, NOT FELT (3.B-2 part 2 instrument, owner 2026-09-17: "the
            -- braking distance from 40 mph with four cars and light engine came out the same").
            -- The pure model says 105 tiles light and 192 with four cars from that speed, and
            -- the console held neither number, so the argument had nowhere to go. From the
            -- tick the brake is first applied above walking pace to the tick she stands, the
            -- mileage, the seconds and the mass Drive.step was fed are printed as ONE line --
            -- what actually happened, in the units the claim is made in. One small table per
            -- brake application, never per tick; released without a stop, it is dropped.
            e._massKg = Drive.massOf(controls)
            local absV = math.abs(e.drive.v or 0)
            -- (step 4c: the arithmetic is RR_Train.brakeWatch -- the server prints the same line)
            local brakeLine = RR.Train.brakeWatch(e, e.brakeInput, absV, dt, e._massKg, e.throttle)
            if brakeLine then print(brakeLine) end

            -- A DERAILED CAR IS STILL COUPLED TO HER (Task 3.B-2 part 1): while any car of
            -- the consist is off the rails the train does not advance, whatever the
            -- throttle says -- the distance stands, the speed is zero, and the sweep below
            -- sees no motion. Her own derailment is the other path (tickDerailed); this is
            -- the case where SHE is fine and something behind her is not. The way out is
            -- RR.Cars.rerail() / .detach() (RR_Cars' header).
            -- STRANDED (Task 3.E §3.3): no registered rail under her -- she stands until a
            -- registration puts one there (reanchor below re-tries on every graph change).
            if e.stranded then
                e.distance = d0
                e.drive.v  = 0
                delta      = 0
                if e.rider and (e.throttle or 0) > 0 then
                    sayStuck(e, "IGUI_RR_NoTrack", "There is no track under her - she cannot move")
                end
            elseif RR.Cars and RR.Cars.wrecked and RR.Cars.wrecked(e) then
                e.distance = d0
                e.drive.v  = 0
                delta      = 0
                if e.rider and (e.throttle or 0) > 0 then
                    sayStuck(e, "IGUI_RR_CarDerailed", "A car is off the rails - the train cannot move")
                end
            -- A DEAD CAR HOLDS THE TRAIN THE SAME WAY (Task 3.B-2 part 2, owner 2026-09-17):
            -- a car at condition 0 is held exactly as OUT OF ORDER holds her, and the halo
            -- names the remedy -- a weld at the car's frame, from the ground (REPAIR_DESIGN; the wrench until 2026-09-19),
            -- never the debug lift. Until coupling exists (step 3) the whole train waits.
            elseif RR.TrackExt and RR.TrackExt.tripAfter(e, d0, e.distance, e.throttle) then
                -- the trip stop caught her (C2): said in the halo and heard, never mistaken for a fault
                print(string.format("[Railroader] TRIP STOP at mileage %.1f (%.1f m/s) -- emergency brake",
                      e.distance or 0, math.abs(e.drive.v or 0)))
                if e.rider then
                    local p = getPlayer()
                    if p then
                        pcall(function()
                            local txt = getText("IGUI_RR_TripStop")
                            if not txt or txt == "" or txt == "IGUI_RR_TripStop" then txt = "Trip stop - emergency brake" end
                            HaloTextHelper.addBadText(p, txt)
                        end)
                    end
                end
                -- THE SOUND IS HER OWN BRAKE (owner, in game 2026-10-19: a separate one-shot of
                -- RR_BrakeApply -- a LOOPING clip -- was parked on a world emitter at the stop and
                -- never ended). tripControls hands Drive.step the full brake, so her apply/squeal
                -- layers play from her while she is held and RR_BrakeRelease when it comes off.
            elseif RR.Cars and RR.Cars.dead and RR.Cars.dead(e) then
                local deadI = RR.Cars.dead(e)
                local deadNo = (RR.Cars.carNumber and RR.Cars.carNumber(e, deadI)) or (deadI - 1)
                e.distance = d0
                e.drive.v  = 0
                delta      = 0
                if e.rider and (e.throttle or 0) > 0 then
                    sayStuck(e, "IGUI_RR_CarDead",
                             "Car " .. tostring(deadNo) .. " is broken down - the train cannot move. Weld its frame",
                             deadNo)
                end
            end

            -- Obstacles on the rails (Task 1.N):
            --   step 2 HARD  -- a solid tile / railcar / concrete under the leading edge
            --                   halts the loco AT contact (clamp distance, zero velocity),
            --                   no phasing through.
            --   step 3 SMASH -- a fence/gate/window/door is DESTROYED and the loco keeps
            --                   rolling, bleeding a small fraction of its speed (dvFrac);
            --                   distance is NOT clamped.
            -- Sub-samples the swept span so a thin obstacle between ticks is not skipped.
            -- Runs BEFORE pose/collider/crush so the outcome is what gets rendered.
            -- (Shove/wreck for cars land in a later step.)
            lap("train/drive")
            if RR.ObstacleSweep then
                local res = RR.ObstacleSweep.update(e, d0, e.distance, dt)
                -- A STANDING CUT ON HER ROUTE (Task 3.B-2 part 2, sub-step 3c): AFTER the sweep,
                -- so an obstacle short of the cut stops her first (the span handed over is the
                -- one the sweep left her), and BEFORE the pose, the cars, the collider, the crush
                -- and the wall below, so all of them see the train as the contact left it. A
                -- coupling hands back the contact point and the speed by momentum; any other
                -- contact comes back shaped like the sweep's HARD stop and goes through the HARD
                -- block below -- one rule for a buffer, a railcar and a cut she may not take.
                if RR.Cuts and RR.Cuts.meet then
                    local dEnd = (res and res.stopped) and res.distance or e.distance
                    local cres = RR.Cuts.meet(e, d0, dEnd)
                    if cres then res = cres end
                end
                if res and res.coupled then
                    e.distance = res.distance
                    e.drive.v  = res.v
                    delta      = e.distance - d0
                elseif res and res.stopped then
                    e.distance = res.distance
                    e.drive.v  = 0
                    delta      = e.distance - d0     -- keep moveSign/reanchor consistent
                elseif res and res.dvFrac and res.dvFrac > 0 then
                    -- Smashed something: shed a little speed, keep rolling (distance stands).
                    e.drive.v = e.drive.v * (1 - res.dvFrac)
                end

                -- HARD impact (railcar / another loco): apply CONDITION damage (Step 5) and, if
                -- the hit is strong enough, DERAIL (Step 6, owner decision A) -- ONCE per contact,
                -- using the speed AT impact. The _hardImpactDone latch is cleared the moment the
                -- loco is not HARD-stopped, so holding the throttle against a railcar (tiny lurches,
                -- ~0 damage) never re-drains condition -- only a genuine run-up does.
                -- Derail is DETERMINISTIC + condition-independent: |v| >= V_DERAIL_IMPACT (high) and
                -- CONFIRMED HARD inside the swept chord (Obs.shouldDerailImpact). No probabilistic
                -- roll (deferred to a future re-railing plan, owner B). The false-derail surface is
                -- exactly the sweep's HARD-detect quality (high threshold, anti-tunnel, no rr_ animals).
                local Obs = RR.Obstacle
                local hardStop = res and res.stopped and Obs and res.impactClass == Obs.CLASS.HARD
                if hardStop then
                    if not e._hardImpactDone then
                        local v    = res.impactV or 0
                        local lead = res.impactUnit or 1
                        local dmg  = Obs.impactDamage(Obs.CLASS.HARD, v)
                        -- THE STRIKING UNIT PAYS (3.B-2): her condition when she leads, the
                        -- car's own when a car does. RR_Cars.debit is the one writer; the
                        -- inline line is the bare-locomotive fallback for a tree without it.
                        if RR.Cars and RR.Cars.debit then
                            RR.Cars.debitTrain(e, lead, dmg)   -- ...and down the train (3f-2)
                        elseif dmg > 0 and e.engine and RR.Condition then
                            RR.Condition.strike(e.engine, dmg)
                        end
                        e._hardImpactDone = true
                        -- HER rule is deterministic and is hers to apply only when SHE struck.
                        -- A car that struck rolls (RR_Wreck.carDerailChance), and the strike
                        -- then walks the train with a shrinking chance (RR_Wreck.cascade,
                        -- through RR_Cars.hardImpact), which is what answers whether she
                        -- comes off at all. With no cars this is exactly the old line.
                        local headI = (RR.Cars and RR.Cars.headIndex and RR.Cars.headIndex(e)) or 1
                        -- her own frame lowers her threshold (REPAIR_DESIGN D9)
                        local willDerail = (lead == headI)
                            and Obs.shouldDerailImpact(Obs.CLASS.HARD, v, e.engine and e.engine.frame) or false
                        local carsWere = RR.CrewInjury and RR.CrewInjury.wasDerailed
                            and RR.CrewInjury.wasDerailed(e) or nil
                        if RR.Cars and RR.Cars.hardImpact then
                            willDerail = RR.Cars.hardImpact(e, lead, v, willDerail)
                        end
                        print(string.format(
                            "[Railroader] HARD impact: unit=%d v=%.2f m/s (%.0f km/h) dmg=%.3f engine=%.2f frame=%.2f%s",
                            lead, v, v * 3.6, dmg, (e.engine and e.engine.condition) or -1,
                            (e.engine and e.engine.frame) or -1,
                            willDerail and " -> DERAIL (>= V_DERAIL_IMPACT)" or ""))
                        -- THE CREW (RR_CrewInjury): the whole train stopped dead from v,
                        -- whichever unit struck, so the cab felt all of it; a quarter more
                        -- when SHE comes off. Once per contact, on the same latch.
                        crewHurt(e, v, willDerail, "hard impact", carsWere)
                        -- ALWAYS-ON trigger diagnostic (what did the sweep call HARD?): which scan
                        -- fired, which solidity flag, the world tile, and every sprite on it. Lets a
                        -- FALSE HARD (e.g. the loco's own switch/track read via HARD_USE_COLLIDE) be
                        -- identified from one crash, without the per-tick Sweep.debug spam.
                        local liveSize = -1
                        pcall(function() liveSize = e.animal:getAnimalSize() end)
                        print(string.format(
                            "[Railroader] HARD trigger: via=%s flags=%s tile(%.0f,%.0f) lat=%.2f/halfW=%.2f size=%.3f sprites=[%s]",
                            tostring(res.impactVia or "?"), tostring(res.impactFlags or "?"),
                            res.impactX or 0, res.impactY or 0,
                            res.impactW or 0, res.impactHalfW or 0, liveSize, tostring(res.impactSprites or "")))
                        if willDerail then
                            -- derail() plays the derail one-shot (blast + debris over the tier).
                            TrainEntity.derail(e, v, "hard impact")
                        elseif RR.Sound and RR.Sound.hardImpact then
                            -- Just the tiered crash foley -- no derail layer (once per contact).
                            -- At the STRIKING unit and the contact point (3.B-2): a car that
                            -- meets a railcar is a train-length from her emitter.
                            local hit = (lead ~= headI and e.units and e.units[lead] and e.units[lead].animal) or nil
                            pcall(function() RR.Sound.hardImpact(e, v, false, nil, hit, res.impactX, res.impactY, nil) end)
                        end
                    end
                else
                    e._hardImpactDone = false   -- moving / smashing / creep-stop: re-arm
                end
            end

            -- Immobilization STALL (Task 1.N step 5, owner 2026-07-24): the moment condition
            -- reaches 0 -- from a collision debit above (HARD/VEHICLE/BARRIER) or a debug set --
            -- a still-running diesel is SHUT DOWN, via the SAME path as a fuel stall / a driver's
            -- HOLD-S: Engine.stop + RR.Sound.engineStop. engineStop is a fire-and-forget one-shot
            -- on the loco's ANIMAL emitter (Sound.update only zeroes the world-emitter loops, never
            -- stopAll), so the multi-second shutdown spin-down PLAYS TO COMPLETION on its own.
            -- Guarded by eng.running so it fires exactly once (stop clears running); at condition 0
            -- startChance is 0, so it also can't be cranked back until a repair path exists.
            if eng and eng.running and Engine.engineDead(eng) then
                Engine.stop(eng)
                if RR.Sound and RR.Sound.engineStop then pcall(function() RR.Sound.engineStop(e) end) end
                -- Immobilization does NOT brake: the loco keeps its momentum and coasts (speed
                -- logged so an eventual halt can be told from the coast -- if it stops it was an
                -- external obstacle, not this).
                print(string.format("[Railroader] engine at 0 -> engine SHUT DOWN (out of order, coasting). speed=%.2f m/s",
                    (e.drive and e.drive.v) or 0))
            end

            -- Re-anchor the route on the switch graph when what's reachable can change:
            -- a switch was thrown, or the loco reversed its travel direction (the latter
            -- is how backing past a facing-against switch reaches its branch). Centred
            -- on the loco's position, so it never teleports (see reanchor).
            if e.baseId and RR.TrackGraph and RR.TrackGraph.has(e.baseId) then
                local moveSign = (delta > 1e-6) and 1 or ((delta < -1e-6) and -1 or 0)
                -- THE WHEELS SET THE POINTS first, on the route she is still riding: a switch
                -- she runs onto trailing, set against her, goes over to her leg -- so the
                -- rebuild below (a reversal, or the state change this causes) follows the rails
                -- she is on instead of re-seating everything past the points (owner, 2026-10-12).
                if moveSign ~= 0 then TrainEntity.wheelsSetPoints(e) end
                local stateChanged = RR.TrackGraph.stateKey(e.baseId) ~= e.routeStateKey
                local reversed = (moveSign ~= 0 and e.railDir and moveSign ~= e.railDir)
                if stateChanged or reversed then
                    reanchor(e)
                end
                if moveSign ~= 0 then e.railDir = moveSign end
            end

            if not e.route.looped then
                -- THE TRAIN MEETS THE BUFFER, NOT THE LOCOMOTIVE (Task 3.B-1). The cars ride
                -- BEHIND her, at lower distance, so a train backing onto the start of the route
                -- stops when its LAST unit's centre reaches it -- the rule a bare locomotive has
                -- always had, applied to the end of the train that is actually there. 0 with no
                -- cars, i.e. exactly the old clamp. RR_Consist.tailOffset owns the number.
                -- ...and the route END by the FRONT-most unit: with cars coupled at her nose
                -- (sub-step 3g) that is a car at a negative offset, so she stops short of the end
                -- by its distance ahead of her. 0 with nothing in front of her: the old clamp.
                -- (4a-0: the arithmetic is RR_Train.endClamp -- the server clamps the same ends.)
                local hitStart, hitEnd, clampD = RR.Train.endClamp(e)
                if hitStart or hitEnd then
                    -- BROKEN open rail end (Task 1.N step 6): reaching an authored open end while
                    -- moving derails; a buffered/normal end (or an open end at a crawl) clamp-stops
                    -- safely as before. Match the reached ENDPOINT (route centreline at the clamp,
                    -- + world offset) against the authored open-end coords -- the `open` node flag
                    -- doesn't survive graph materialization, so we go by coordinate.
                    local absV = math.abs(e.drive.v or 0)
                    local wasDerailed = e.derailed
                    local carsWere = (not wasDerailed and RR.CrewInjury and RR.CrewInjury.wasDerailed)
                        and RR.CrewInjury.wasDerailed(e) or nil
                    if not e.derailed and RR.Obstacle and RR.Obstacle.shouldDerailEnd(absV) then
                        -- the ROUTE's end, not the clamp: with a car behind her the clamp is
                        -- the car's offset, and the rail end is still at 0 (or at the length,
                        -- with a car at her nose)
                        local ep = Spline.sample(e.route, hitStart and 0 or e.route.length)
                        local ex = ep.x + (e.ox or 0)
                        local ey = ep.y + (e.oy or 0)
                        if isOpenEndNear(ex, ey) then
                            -- THE UNIT AT THAT END comes off, not her (owner, 2026-09-18): the rear-
                            -- most when she backs off the start, the front-most off the end; she
                            -- only if the cascade from it reaches her (RR_Cars.runOffEnd)
                            local endUnit = RR.Train.endUnit(e, hitStart)
                            local herOff = true
                            if RR.Cars and RR.Cars.runOffEnd then herOff = RR.Cars.runOffEnd(e, endUnit, absV) end
                            if herOff then TrainEntity.derail(e, absV, "broken rail end") end
                        end
                    end
                    -- THE CREW: the end of the rails is a full stop from absV, buffered or
                    -- open (RR_CrewInjury). Every tick she leans on it afterwards starts
                    -- from rest, under the threshold, so this bites once.
                    if not wasDerailed then
                        crewHurt(e, absV, e.derailed and true or false, "end of the rails", carsWere)
                    end
                    e.distance = clampD
                    e.drive.v  = 0
                end
            end
            e.speed = e.drive.v

            -- Rigid-body (two-truck) pose, already world-offset. Chording the rails
            -- between the trucks is what keeps the body from snapping through the
            -- 45-degree kink at a route corner (RR.Spline.bodyPose).
            lap("train/sweep+meet+hard")
            local pose = poseFor(e, e.distance)
            applyPose(e.animal, pose)
            -- Force full visibility (defeat inherited animal culling). A character's
            -- render alpha is judged by IsoGameCharacter.TestIfSeen against its ORIGIN
            -- point only (getX/getY = body centre): if that single square is behind the
            -- driver / outside his vision cone, updateSeenVisibility sets targetAlpha=0
            -- and the WHOLE 15-tile mesh fades out. Harmless while the driver sat ON the
            -- centre (dist~=0 => always "seen"), but any off-centre cab seat exposes it.
            -- setAlphaAndTarget pins both current + target to 1 each tick, overriding the
            -- cull before render. Two array writes; the engine runs TestIfSeen regardless,
            -- so this adds no LOS work. Collider segments stay invisible (not touched).
            pinBody(e)
            e.lastPose = pose          -- exposed for the rider probe (RR_Ride)
            -- Pin a seated driver to the loco THIS frame, right after the pose is set,
            -- so the camera (which tracks the player's instantaneous getX) and the loco
            -- share the SAME pose in the SAME frame. Pinning from RR_Ride's own OnTick
            -- ran a frame early (it loads before us) -> camera lagged the loco by v*dt ->
            -- speed-scaled jitter along the travel axis. See RR_Ride.pinRider.
            if RR.Ride and RR.Ride.current == e and RR.Ride.pinRider then
                RR.Ride.pinRider(e)
            end
            -- ...and a man STANDING on her walkway (Task 3.H W2), pinned where he stood while she
            -- moves, on the same pose in the same frame (RR_LocoWalkClient.pinFor)
            if RR.LocoWalkClient and RR.LocoWalkClient.pinFor then RR.LocoWalkClient.pinFor(e) end
            -- ...and the zombies riding her lying (Task 3.H W5, RR_LocoBoarders.pinFor), on that pose too
            if RR.LocoBoarders and RR.LocoBoarders.pinFor then RR.LocoBoarders.pinFor(e) end
            -- ...and her cut-away frame, opened for that man while she rolls (Task 3.H W4), on that pose too
            if RR.CutawayClient and RR.CutawayClient.followFor then RR.CutawayClient.followFor(e) end
            stashState(e)              -- keep modData current so a save at any moment persists (Task 1.G)
            lap("train/pose+rider+stash")
            if RR.Sound then RR.Sound.update(e, dt) end       -- drive the sound layer (Task 1.E)
            lap("train/sound")
            -- THE CARS BEFORE THE COLLIDER (3.B-2): RR_Cars.update writes each car's rigid
            -- pose for this tick, and the keep-out clamp and the crush now walk every unit
            -- (RR_Body.trainEject / trainContains) -- posed after them, a car would be
            -- walled where it stood LAST frame, v*dt behind, the rider-camera lesson.
            if RR.Cars then RR.Cars.update(e, dt) end         -- the cars behind her (Task 3.B-1)
            lap("train/cars")
            if RR.Collider then RR.Collider.update(e, dt) end -- re-pin collider segments
            lap("train/collider")
            if RR.Trucks then RR.Trucks.update(e, dt) end     -- re-pin the trucks (Task 3.C)
            -- her couplers AFTER the cars (they read this frame's ConsistPose solve)
            if RR.Trucks then RR.Trucks.poseCouplers(e, dt) end
            lap("train/trucks")
            -- Task 3.G item 1: her body as four pieces under a 3D renderer, off the pose just written
            if RR.BodyPieces then RR.BodyPieces.update(e) end
            lap("train/body pieces")
            if RR.Crush then RR.Crush.update(e, dt) end       -- run over zombies (Task 1.H)
            lap("train/crush")
            -- Vehicle keep-out (Task 2.L). The mirror of the sweep above: rolling, she
            -- is the subject and RR_ObstacleSweep answers for her; standing, she is the
            -- object and the wall does. This call is a float compare on every tick she
            -- is moving -- it lays and lifts tiles only on the state change.
            if RR.ParkedWall then RR.ParkedWall.update(e, dt) end
            lap("train/parked wall")
            -- headlight/boards (Task 1.K). TWO steps: `dt` places the sources and
            -- swaps the skin, `dtGame` spends the battery -- see the header of
            -- RR_LightsRender.update for why the lamp left the capped motion step.
            if RR.LightsRender then RR.LightsRender.update(e, dt, dtGame) end
            -- Cab shelter/warmth (Task 1.P). dtGAME, like fuel and the battery: the
            -- cooling water is chemistry, not motion, so it warms and cools at the
            -- fast-forwarded rate rather than the capped physics one.
            if RR.CabClimate then RR.CabClimate.update(e, dtGame) end
            lap("train/lights+cab")
            -- Cab locker: REAL dt, unlike the climate above. The water temperature is
            -- chemistry and belongs on game time; carrying a world object to the next
            -- tile is neither, and reconciling it at the fast-forwarded rate would just
            -- multiply AddTileObject/RecalcAllWithNeighbours for nothing.
            if RR.CabLocker then RR.CabLocker.update(e, dt) end
            -- LAST, and that is the point: the loot panel rebuilds itself whenever the
            -- player's square or FACING changes (ISInventoryPage:update:500-507), and
            -- pinRider above has just turned the driver. Stamping from RR_LockerAccess's
            -- own OnTick handler ran BEFORE this one (handlers fire in registration =
            -- file-load order, and RR_LockerAccess loads first), so it recorded the
            -- heading from before the turn while the UI read the one after -- and the
            -- panel rebuilt every frame through every curve. Same ordering trap as the
            -- old rider-camera jitter, same fix: do it here, after the pose.
            if RR.LockerAccess then RR.LockerAccess.stamp() end
        end
    end
end
Events.OnTick.Add(onTick)

--------------------------------------------------------------------------
-- THE ALPHA PIN HAS TO RUN WHILE THE GAME IS PAUSED TOO (owner, 2026-08-13: the body
-- mesh vanishes at some player positions, leaving the trucks and the ground behind it).
--
-- `updateSeenVisibility` (IsoGameCharacter.java:9217-9235) sets `targetAlpha = 0` for any
-- character whose ORIGIN POINT `TestIfSeen` cannot see -- one square, judged for an
-- 18-tile body -- and it only ever writes the 0; nothing there writes it back. Our answer
-- has always been to pin alpha to 1 after the pose, three times per tick (the driving
-- path, the wreck path, the re-rail). What was missed is that all three hang off
-- **`OnTick`, and `OnTick` does not fire while the game is paused**: `IngameState` calls
-- `this.onTick()` inside `if (!this.paused || GameClient.client)` (IngameState.java:1484
-- ff., the same block as `IsoWorld.update` and `AnimalController.update`), while rendering
-- carries on. `OnTickEvenPaused` is triggered unconditionally as the first statement of
-- `updateInternal` (IngameState.java:1311) -- that is what it is for.
--
-- Deliberately only the alpha, not the pose: everything else about a paused game is
-- supposed to stand still.
--
-- AND THIS IS NOT THE WHOLE OF THAT BUG. The paragraph that used to stand here claimed the
-- alpha also explained the "at SOME player positions" part, because the body and the two
-- trucks are separate entities with separate origin squares. That reasoning is sound and
-- the conclusion is wrong: the alpha is pinned every frame, paused or not, so it cannot be
-- the term that varies with where the player stands. The term that does is a SECOND,
-- independent test in the same engine pass -- see visReport below, which measures both and
-- says which one fired.
--------------------------------------------------------------------------
local function pinVisibility(e)
    pinBody(e)
    if e.trucks then
        for _, t in ipairs(e.trucks) do pinAlpha(t.animal) end
    end
    if RR.Trucks and RR.Trucks.pinCouplers then RR.Trucks.pinCouplers(e) end
    if RR.Cars then RR.Cars.pinAlpha(e) end
end

local function pinAlphaEvenPaused()
    if RR.MP and RR.MP.blocked() then return end
    -- a locomotive far from every player (RR_Near, 2026-11-04) is not on anybody's screen: the cull
    -- this pin defeats is a per-frame judgement of what the player SEES, and nobody sees her there
    local N = RR.Near
    for _, e in ipairs(TrainEntity.active) do
        if not N or N.rec(e) then pinVisibility(e) end
    end
end
Events.OnTickEvenPaused.Add(pinAlphaEvenPaused)

--------------------------------------------------------------------------
-- visReport(): WHY IS SHE NOT DRAWN. The instrument for "the body mesh disappears and the
-- trucks stay", which cost a day of reading because the two candidate causes look
-- identical from outside the game and only one of them is ours to fix.
--
-- Everything the engine decides about drawing one of our entities happens in ONE pass,
-- `IsoWorld.sceneCullAnimals()` (IsoWorld.java:2532-2584), run from `renderInternal` at the
-- top of every rendered frame -- INCLUDING while the game is paused. An animal keeps its
-- model only if BOTH of these hold, per player:
--
--   (1) its ORIGIN POINT projects inside the view plus a 100-pixel border:
--         screenX = IsoUtils.XToScreen(x, y, z, 0) - IsoCamera.getOffX(pn)
--         -100 <= screenX <= Core.getOffscreenWidth(pn) + 100      (and the same in Y)
--   (2) alpha != 0 (or its origin square is `isCouldSee`).
--
-- Fail either and it calls `setSceneCulled(true)` -> `ModelManager.Remove` -> there is no
-- model left to draw. Not a fade: the mesh is simply gone until the test passes again.
--
-- (2) IS OURS AND IS PINNED (pinAlpha above, every frame, every player index). (1) IS NOT.
-- The border is 100 unzoomed world pixels = 32 * Core.tileScale per tile = **1.56 tiles**,
-- while the carbody is drawn +/-9 tiles from that origin. So the whole hull vanishes the
-- moment its CENTRE scrolls 1.6 tiles past the edge of the screen, with up to seven tiles
-- of locomotive still plainly in view -- and the trucks, being separate entities with their
-- own origins five and a half tiles away, survive it. That is the floating-bogies picture
-- exactly, and it gets worse the further you zoom IN, because the test window is the
-- visible area and nothing else.
--
-- (1) IS A KNOWN, ACCEPTED LIMITATION -- owner's decision, 2026-08-13. No Lua widens that
-- window (the pass is inside the render, there is no hook between the cull and the draw,
-- re-adding the model is undone by the next frame's cull, and moving the origin moves the
-- mesh with it); the only cure is a SECOND entity carrying the carbody, the way the trucks
-- already are, and that is not worth the size of the fix for something seen only on foot,
-- zoomed in, standing off one end -- never from the cab. Do not re-open it as a bug. The
-- full write-up is in docs/ENGINE_NOTES.md.
--
-- So the report prints, per entity, the margin in TILES: how far the origin is from falling
-- out of the window, negative meaning it already has. Run it while she is invisible:
--   * a negative margin on the body and a positive one on a truck -> (1), the limitation.
--     That is the end of it; nothing here is broken.
--   * margins positive and alpha 0 -> (2), i.e. the pin above is not reaching her, which
--     IS a bug in this file.
--------------------------------------------------------------------------
local CULL_BORDER_PX = 100      -- IsoWorld.java:2544-2549, in unzoomed world pixels

-- One entity's screen-window margin, in tiles: the smallest of the four edges. Positive =
-- inside the window, negative = the engine has already taken the model away.
--
-- Measured through `isoToScreenX/Y` and `getPlayerScreen*` -- the same globals vanilla's own
-- world-space UI markers use -- rather than IsoUtils/IsoCamera/Core.getOffscreenWidth, which
-- are what the Java pass reads but are not part of the Lua surface we can rely on. The
-- conversion is exact: the engine works in UNZOOMED world pixels (32 * tileScale per tile)
-- and the screen is those times the display zoom, so the zoom factor is recovered by
-- measuring one tile and the 100-pixel border scales with it.
--
-- The SIGN is exact -- inside the window or out of it is the whole question -- while the
-- magnitude is a screen-axis measure, so on a 45-degree stretch a "tile" of margin is a
-- tile of movement along X or Y rather than along the rail. Do not read it as a distance
-- to drive; read it as how close she is to popping.
--
-- Raw engine calls throughout, so the caller reads it through a pcall.
--------------------------------------------------------------------------
local function cullMarginTiles(animal)
    local pn   = 0
    local x, y, z = animal:getX(), animal:getY(), animal:getZ()
    local ox, oy  = isoToScreenX(pn, 0, 0, 0), isoToScreenY(pn, 0, 0, 0)
    local pxX  = math.abs(isoToScreenX(pn, 1, 0, 0) - ox)     -- screen px per +1 world X
    local pxY  = math.abs(isoToScreenY(pn, 0, 1, 0) - oy)     -- screen px per +1 world Y
    if pxX <= 0 or pxY <= 0 then return nil end
    local zoomFac = pxX / (32 * Core.getTileScale())          -- screen px per world px
    local border  = CULL_BORDER_PX * zoomFac
    local sx, sy  = isoToScreenX(pn, x, y, z), isoToScreenY(pn, x, y, z)
    local L, W    = getPlayerScreenLeft(pn), getPlayerScreenWidth(pn)
    local T, H    = getPlayerScreenTop(pn),  getPlayerScreenHeight(pn)
    local m = (sx - (L - border)) / pxX
    local r = ((L + W + border) - sx) / pxX
    local t = (sy - (T - border)) / pxY
    local b = ((T + H + border) - sy) / pxY
    if r < m then m = r end
    if t < m then m = t end
    if b < m then m = b end
    return m
end

local function reportOne(label, animal)
    if not animal then print("  " .. label .. ": no animal") return end
    local a, ta, culled, hasModel, doRender, sq, couldSee
    pcall(function()
        a        = animal:getAlpha(0)
        ta       = animal:getTargetAlpha(0)
        culled   = animal:isSceneCulled()
        hasModel = animal:hasActiveModel()
        doRender = animal:getDoRender()
        sq       = animal:getCurrentSquare()
        couldSee = sq and sq:isCouldSee(0)
    end)
    local ok, margin = pcall(cullMarginTiles, animal)
    print(string.format(
        "  %-12s alpha=%.2f/%.2f  culled=%s model=%s doRender=%s square=%s couldSee=%s",
        label, a or -1, ta or -1, tostring(culled), tostring(hasModel),
        tostring(doRender), sq and "yes" or "NONE", tostring(couldSee)))
    if ok and margin then
        print(string.format(
            "  %-12s screen window: %+.2f tiles %s",
            "", margin,
            margin < 0 and "<<< ORIGIN IS OUTSIDE -- the engine has taken its model away"
                        or "(inside)"))
    else
        print("  " .. label .. ": screen window unreadable (" .. tostring(margin) .. ")")
    end
end

--------------------------------------------------------------------------
-- hitReport(): CAN A WEAPON STILL FIND HER (MP beta defect (N), 2026-08-18).
--
-- A swing that lands on one of our animals on a connected client throws the SWINGER out
-- of the game: CombatManager takes any IsoGameCharacter into the arc, and the reaction
-- ends in getNextAnimationTranslationLength, which asks the TARGET's animation for its
-- deferred movement -- a static one-bone mesh has no clips, and the exception lands in
-- IngameState.updateInternal. Two flags keep her out of the hit list, and they fail under
-- opposite conditions, so BOTH are printed here rather than assumed:
--
--   shootable  -- a plain field, no gate (IsoMovingObject.java:2202), read by every
--                 hit-list builder. Must read false EVERYWHERE, singleplayer included.
--   god mode   -- drops her a step earlier (removeTargetObjects, checkPVP), but
--                 PlayerCheats.isSet is gated on Core.debug || client || server, so
--                 `false` here is EXPECTED in a plain singleplayer session and is not a
--                 defect. In multiplayer -- the only place the crash lives -- it must be
--                 true, and a false there means the FORCED overload did not land.
--
-- This exists because "I swung and did not crash" and "the flag is set" are different
-- statements, and only the second one can be checked before somebody gets thrown out.
--------------------------------------------------------------------------
local function hitReportOne(label, animal)
    if not animal then print("  " .. label .. ": no animal") return end
    local shootable, god, invincible
    pcall(function()
        shootable  = animal:isShootable()
        god        = animal:isGodMod()
        invincible = animal:isInvincible()
    end)
    print(string.format("  %-12s shootable=%s  godMode=%s  invincible=%s%s",
        label, tostring(shootable), tostring(god), tostring(invincible),
        shootable == false and "" or "   <<< A WEAPON CAN STILL TARGET THIS"))
end

function TrainEntity.hitReport()
    print("[Railroader] --- can a weapon find her (defect (N)) ---")
    local mp = "singleplayer"
    if RR.MP and RR.MP.report then mp = "see RR.MP.report() for the mode" end
    print("  shootable MUST be false everywhere; godMode is a no-op in plain SP (" .. mp .. ").")
    local n = 0
    for _, e in ipairs(TrainEntity.active) do
        n = n + 1
        print("  loco #" .. n .. (e.derailed and " (DERAILED)" or ""))
        hitReportOne("body", e.animal)
        if e.trucks then
            for i, t in ipairs(e.trucks) do hitReportOne("truck " .. i, t.animal) end
        end
        -- The collider chain lives on the record as rec.segments (RR_Collider), and is
        -- normally EMPTY -- Collider.useSegments has been false since v1.0.2 -- but the
        -- knob is still live, so the report walks it rather than assuming.
        if type(e.segments) == "table" then
            for i, seg in ipairs(e.segments) do hitReportOne("collider " .. i, seg.animal) end
        end
    end
    if n == 0 then print("  no active locomotives") end

    -- AND THEN THE WORLD, because the records are not the world -- which is precisely how
    -- this instrument came to report "all clear" while an unshielded object stood in the
    -- same tile (2026-08-19). In multiplayer the collider chain is built by the SERVER and
    -- arrives here as animals no record of ours owns, so a report built on `active` cannot
    -- see them by construction. Same rule RR.ParkedWall.report already lives by: when the
    -- bug class is "our record and the world disagree", the instrument must read the world.
    local list
    pcall(function() list = getCell() and getCell():getAnimals() end)
    if not list then print("  world: no animal list on this client"); return end
    local total, exposed, byType = 0, 0, {}
    local cnt = 0
    pcall(function() cnt = list:size() end)
    for i = 0, cnt - 1 do
        local a
        pcall(function() a = list:get(i) end)
        if a then
            local ty
            pcall(function() ty = a:getAnimalType() end)
            if ty == "rr_loco" or ty == "rr_truck" or ty == "rr_collider" then
                total = total + 1
                local shootable
                pcall(function() shootable = a:isShootable() end)
                if shootable ~= false then
                    exposed = exposed + 1
                    byType[ty] = (byType[ty] or 0) + 1
                end
            end
        end
    end
    if exposed == 0 then
        print(string.format("  world: %d rr_ animal(s) in the cell, ALL shielded", total))
    else
        local parts = {}
        for ty, k in pairs(byType) do parts[#parts + 1] = ty .. " x" .. k end
        print(string.format("  world: %d rr_ animal(s) in the cell, %d STILL SHOOTABLE (%s)"
              .. " <<< a weapon can find these", total, exposed, table.concat(parts, ", ")))
    end
end

function TrainEntity.visReport()
    print("[Railroader] --- why she is (not) drawn ---")
    print("  cull border " .. CULL_BORDER_PX .. " px = "
          .. string.format("%.2f", CULL_BORDER_PX / (32 * Core.getTileScale()))
          .. " tiles; the carbody is drawn +/-9 tiles from its origin.")
    -- THE WINDOW ITSELF, for a point at the camera centre (spike S1 Q2,
    -- docs/ROLLING_STOCK_DESIGN.md 8.8). S1 measured the law margin = W - d, where d is an
    -- origin's distance from the camera centre; at d = 0 the margin IS W. The player stands
    -- at the camera centre when he is still, so the SAME function the entity margins below
    -- use gives W straight -- no disposable stand to restore and no second copy of the
    -- arithmetic that could disagree with the lines under it. A car's walls vanish from
    -- inside once W < half its length, which is the number this line exists to settle at
    -- the closest zoom. Free-look (RMB) pans the camera off the player, so read it standing.
    local pl = getPlayer()
    if pl then
        local okW, w = pcall(cullMarginTiles, pl)
        if okW and w then
            print(string.format("  window at this zoom: W = %.1f tiles from the camera centre to the"
                .. " nearest edge (stand still, no RMB)", w))
            print("    a model from inside a car vanishes once W < half the car: caboose 6.5,"
                .. " PS-1 8.5, business car 13 (ROLLING_STOCK_DESIGN 8.8)")
        else
            print("  window at this zoom: unreadable (" .. tostring(w) .. ")")
        end
    end
    local n = 0
    for _, e in ipairs(TrainEntity.active) do
        n = n + 1
        print("  loco #" .. n .. (e.derailed and " (DERAILED)" or ""))
        reportOne("body", e.animal)
        if e.trucks then
            for i, t in ipairs(e.trucks) do reportOne("truck " .. i, t.animal) end
        else
            print("  trucks: none")
        end
    end
    if n == 0 then print("  no active locomotives") end
end

-- After a save is loaded, try once as soon as the game is up (the periodic scan
-- in onTick is the safety net if the loco's chunk hasn't streamed in yet).
Events.OnGameStart.Add(function() pcall(TrainEntity.reacquire) end)

--------------------------------------------------------------------------
-- Remove all spawned entities (so you can re-run cleanly).
--------------------------------------------------------------------------
function TrainEntity.clear()
    for _, e in ipairs(TrainEntity.active) do
        if RR.Sound then RR.Sound.onRemove(e) end      -- stop loops + free emitter (Task 1.E)
        if RR.Collider then RR.Collider.onRemove(e) end -- despawn collider segments
        if RR.Trucks then RR.Trucks.onRemove(e) end     -- despawn the two trucks (Task 3.C)
        if RR.Cars then RR.Cars.onRemove(e) end         -- and every car behind her (Task 3.B-1)
        if RR.LightsRender then RR.LightsRender.onRemove(e) end  -- drop the light sources (Task 1.K)
        if RR.CabClimate then RR.CabClimate.onRemove(e) end      -- drop the cab heat source (Task 1.P)
        if RR.CabLocker then RR.CabLocker.onRemove(e) end        -- take the locker with it (never orphan a
                                                                 -- container full of loot on the rails)
        if RR.ParkedWall then RR.ParkedWall.onRemove(e) end      -- and never leave an invisible wall behind
                                                                 -- a locomotive that is gone (Task 2.L)
        if e.animal then
            -- Drop the persistence flag so a removed loco is NOT re-adopted next scan.
            pcall(function() e.animal:getModData().rrLoco = false end)
            pcall(function() e.animal:removeFromWorld(); e.animal:removeFromSquare() end)
        end
    end
    TrainEntity.active  = {}
    TrainEntity.adopted = {}   -- release session ownership so re-spawns can be re-adopted
    -- Debug convenience: clearing also forgets that the world's depot loco was ever
    -- spawned, so walking back into the shed re-spawns a fresh one (new fuel/battery
    -- rolls). Without this, P would permanently delete the only loco in the save.
    if RR.Depot and RR.Depot.forget then pcall(RR.Depot.forget) end
    print("[Railroader] cleared entities.")
end

--------------------------------------------------------------------------
-- stallEngine(e, reason): the engine DIES while running at low condition (Task 1.N step 5) --
-- a throttle-up stall or a periodic under-load stall (NOT the condition-0 out-of-order stop,
-- which is terminal). Shared outcome:
--   * Engine.stop -> tractive power gone; the loco COASTS, brakes still work.
--   * lever dropped to idle so the restart doesn't lurch the moment it catches.
--   * a 5-10 s RESTART COOL-DOWN before the starter will turn again (gated in RR_Ride); the
--     restart itself is the normal crank, whose catch chance already follows the gentle
--     conditionStartFactor curve (so at low condition it may take 1-2 attempts).
--   * the same shutdown one-shot as any stop (plays to completion on the animal emitter).
-- reason is just for the log. Cooldown is randomised per stall.
--------------------------------------------------------------------------
function TrainEntity.stallEngine(e, reason)
    local eng = e and e.engine
    if not (eng and eng.running and Engine) then return end
    Engine.stop(eng)
    e.throttle    = 0            -- drop the lever: restart from idle, no lurch
    e._stallTimer = 0
    local lo, hi = Engine.C.RESTART_COOL_MIN or 5, Engine.C.RESTART_COOL_MAX or 10
    local cd = lo
    pcall(function() cd = ZombRandFloat(lo, hi) end)
    e._restartCooldown = cd
    if RR.Sound and RR.Sound.engineStop then pcall(function() RR.Sound.engineStop(e) end) end
    if e.rider then
        pcall(function()
            local p = getPlayer()
            if p then HaloTextHelper.addBadText(p, getText("IGUI_RR_Stalled")) end
        end)
    end
    print(string.format("[Railroader] engine STALLED (%s, condition %.2f) -- cooling down %.1fs before restart.",
          tostring(reason), eng.condition or -1, cd))
end

--------------------------------------------------------------------------
-- G = DEBUG auto-cruise (drive with nobody in the cab). Manual driving from the
-- seat (RR_Ride, W/S/R/Space) writes the same control inputs. "Start" = reverser
-- Forward + notch 4; "Stop" = idle throttle + full brake (coasts/brakes to rest).
--------------------------------------------------------------------------
function TrainEntity.setMoving(on)
    for _, e in ipairs(TrainEntity.active) do
        if on then
            -- Debug bypass of the start mechanic: cruise should "just go", so skip
            -- the crank/warm-up and put the engine straight into full-power running.
            if e.engine and Engine then Engine.forceStart(e.engine) end
            e.reverser = 1; e.throttle = 4; e.brakeInput = 0
        else
            e.throttle = 0; e.brakeInput = 1     -- brake to a stop, keep reverser
        end
    end
    print("[Railroader] debug cruise " .. (on and "STARTED (notch 4 F)" or "STOPPED (braking)"))
end

function TrainEntity.toggleMoving()
    local any = false
    for _, e in ipairs(TrainEntity.active) do if (e.throttle or 0) > 0 then any = true; break end end
    TrainEntity.setMoving(not any)
end

--------------------------------------------------------------------------
-- DEBUG (Task 1.N step 6): force the ridden loco (else the first active one) into the
-- terminal DERAILED state from the console, to verify the frozen off-rail pose / engine off /
-- dead controls / HUD DERAILED / save-reload persistence without having to stage a real crash.
--   RR.TrainEntity.forceDerail()
--------------------------------------------------------------------------
function TrainEntity.forceDerail()
    local e = (RR.Ride and RR.Ride.current) or TrainEntity.active[1]
    if not e then print("[Railroader] forceDerail: no active loco."); return end
    TrainEntity.derail(e, math.abs((e.drive and e.drive.v) or 0), "debug")
end

--------------------------------------------------------------------------
-- DEBUG: the way back. Puts the ridden loco (else the first DERAILED one, else the first
-- active one) back on the rails at the point it left them -- the console twin of the
-- debug-gated "Put it back on the rails" context-menu entry (RR_RerailMenu), for when the
-- wreck is nowhere near a square you can right-click.
--   RR.TrainEntity.forceRerail()      -- the obvious loco
--   RR.TrainEntity.forceRerail(id)    -- a named one
--
-- ON A CONNECTED CLIENT IT NOW ASKS THE SERVER, AND THAT IS THE THIRD LOCK THAT SHUT ON
-- 2026-08-17 (defect (A)). This is the one recovery route that is UNGATED by design -- a
-- console helper cannot be hit by accident, and it is how a tester gets out of a hole. On
-- a client it called the LOCAL TrainEntity.rerail, which mutates a copy the client has no
-- authority over: it printed "RE-RAILED", sent nothing, and the next server snapshot put
-- the wreck straight back. A hatch that reports success and does nothing is worse than a
-- locked one, because it takes the search elsewhere. It routes to the same request the
-- menu entry uses; the SERVER validates the access level (RR_ServerTrain.isAdminPlayer,
-- name-based and therefore not affected by the isAdmin() identity trap), so a non-admin
-- typing this gets an honest "rejected" instead of a lie.
--
-- The nearest thing to the pattern already in the file: RerailMenu.perform, which has
-- branched on mpMode since the merge. This is that branch, one layer down.
--------------------------------------------------------------------------
function TrainEntity.forceRerail(id)
    local e
    if id ~= nil then
        for _, rec in ipairs(TrainEntity.active) do
            if tostring(rec.id) == tostring(id) then e = rec; break end
        end
        if not e then
            print("[Railroader] forceRerail: no loco with id " .. tostring(id) .. ".")
            return
        end
    else
        e = RR.Ride and RR.Ride.current
        if not (e and e.derailed) then
            e = nil
            for _, rec in ipairs(TrainEntity.active) do
                if rec.derailed then e = rec; break end
            end
        end
        e = e or TrainEntity.active[1]
    end
    if not e then print("[Railroader] forceRerail: no active loco."); return end
    if not e.derailed then
        -- she is on the rails; her CARS may not be (3.B-2)
        if RR.Cars and RR.Cars.wrecked and RR.Cars.wrecked(e) then
            RR.Cars.rerail(e)
            return
        end
        print("[Railroader] forceRerail: the loco is not derailed."); return
    end
    if RR.MPClient and RR.MPClient.requestRerail then
        print("[Railroader] forceRerail: asking the server (loco " .. tostring(e.id)
              .. ") -- the answer arrives as the next snapshot, or as a rejection.")
        RR.MPClient.requestRerail(e)
        return
    end
    TrainEntity.rerail(e)
end

--------------------------------------------------------------------------
-- Coord capture (Task 1.B authoring aid; precursor to the 1.C editor).
-- J: record the player's current tile and reprint the whole list in paste-ready
--    node form. H: clear the list. Copy the printed lines into RR_RealRoutes.lua.
--------------------------------------------------------------------------
local function round3(v) return math.floor(v * 1000 + 0.5) / 1000 end

-- Snap tolerances (tiles). ANY captured node within SNAP_RADIUS of an existing
-- authored line magnetises onto it -- so a branch START placed ~on its junction and
-- a branch END merging into another line both snap, while mid-branch nodes on new
-- rail never do (a 45-deg turnout is already ~0.7 tile clear one node out). Kept
-- TIGHT so it only fires when you deliberately stand on the line -- it can't grab a
-- parallel track. Shift+J forces a snap up to SNAP_FORCE_MAX to rescue a near miss.
local SNAP_RADIUS    = 0.1
local SNAP_FORCE_MAX = 2.0

-- projectPointOnPolyline: nearest point on a node list to (px,py). Returns qx,qy,dist.
local function projectPointOnPolyline(nodes, px, py)
    local bx, by, bd
    for i = 1, #nodes - 1 do
        local a, b = nodes[i], nodes[i + 1]
        local dx, dy = b.x - a.x, b.y - a.y
        local L2 = dx * dx + dy * dy
        local t = 0
        if L2 > 1e-9 then
            t = ((px - a.x) * dx + (py - a.y) * dy) / L2
            if t < 0 then t = 0 elseif t > 1 then t = 1 end
        end
        local qx, qy = a.x + t * dx, a.y + t * dy
        local ex, ey = qx - px, qy - py
        local d = math.sqrt(ex * ex + ey * ey)
        if (not bd) or d < bd then bd, bx, by = d, qx, qy end
    end
    return bx, by, bd
end

-- nearestAuthored: closest point across ALL authored geometry (registered routes +
-- every track-graph edge) to (px,py). Returns { x, y, d, id } or nil. This is what
-- lets a new branch magnetise onto an already-drawn line at a shared junction.
local function nearestAuthored(px, py)
    local best
    local function consider(id, nodes)
        if type(nodes) ~= "table" or #nodes < 2 then return end
        local x, y, d = projectPointOnPolyline(nodes, px, py)
        if x and ((not best) or d < best.d) then best = { x = x, y = y, d = d, id = id } end
    end
    if RR.Routes and RR.Routes.defs then
        for id, def in pairs(RR.Routes.defs) do consider(id, def and def.nodes) end
    end
    if RR.TrackGraph and RR.TrackGraph.defs and RR.TrackGraph.netEdges then
        for netId in pairs(RR.TrackGraph.defs) do
            for eid, nodes in pairs(RR.TrackGraph.netEdges(netId)) do consider(eid, nodes) end
        end
    end
    return best
end

-- railSpriteUnderFoot: name of a "railroad" sprite on the player's tile, or nil.
-- A centreline capture must be taken standing ON a rail; this flags an off-rail J.
local function railSpriteUnderFoot(p)
    local cell = getCell()
    if not cell then return nil end
    local sq = cell:getGridSquare(math.floor(p:getX()), math.floor(p:getY()),
                                  math.floor(p:getZ() + 0.5))
    if not sq then return nil end
    local objs = sq:getObjects()
    for i = 0, objs:size() - 1 do
        local spr = objs:get(i):getSprite()
        local name = spr and spr:getName() or nil
        if name and string.find(name, "railroad") then return name end
    end
    return nil
end

-- captureCoord(forceSnap): record the player's sub-tile position as a route node.
-- Any node within SNAP_RADIUS of an authored line auto-snaps onto it (junction start
-- or merge end); forceSnap (Shift+J) snaps up to SNAP_FORCE_MAX to rescue a near miss.
function TrainEntity.captureCoord(forceSnap)
    local p = getPlayer()
    if not p then return end
    -- Keep the SUB-TILE float: the whole point of standing centred between the
    -- rails is to trace the true centreline, so we must NOT floor to a tile corner.
    -- Round to 0.001 tile (well below what matters) purely to keep the paste tidy.
    local x = round3(p:getX())
    local y = round3(p:getY())
    local z = math.floor(p:getZ() + 0.5)           -- ground rails: keep z integral
    local rail = railSpriteUnderFoot(p)

    -- Magnetise onto existing geometry at a shared junction (branch start) or a merge
    -- (branch end). Tight radius: only a node deliberately placed on the line snaps.
    local near    = nearestAuthored(x, y)
    local snapped = false
    if near then
        local tol = forceSnap and SNAP_FORCE_MAX or SNAP_RADIUS
        if near.d <= tol then
            x, y, snapped = round3(near.x), round3(near.y), true
        end
    end

    table.insert(TrainEntity.captured, { x = x, y = y, z = z })
    if snapped then
        print(string.format("[Railroader] captured node #%d SNAPPED->'%s' (moved %.3f) at (%.3f, %.3f, %d)  rail=%s",
              #TrainEntity.captured, near.id, near.d, x, y, z, rail or "NONE"))
    else
        -- Only hint about a nearby authored line when it is close enough that a snap
        -- would make sense (a non-first node next to a junction it should merge into).
        local hint = ""
        if near and near.d <= SNAP_FORCE_MAX then
            hint = string.format("  [near '%s' %.2f away -- Shift+J to snap]", near.id, near.d)
        end
        print(string.format("[Railroader] captured node #%d at (%.3f, %.3f, %d)  rail=%s%s",
              #TrainEntity.captured, x, y, z, rail or "NONE <-- off-rail?", hint))
    end
    print("[Railroader] ----- paste into RR_RealRoutes.lua  nodes = { ... } -----")
    for _, c in ipairs(TrainEntity.captured) do
        print(string.format("        { x = %.3f, y = %.3f, z = %d },", c.x, c.y, c.z))
    end
    print("[Railroader] ----- end (" .. #TrainEntity.captured .. " nodes) -----")
end

function TrainEntity.clearCaptured()
    TrainEntity.captured = {}
    print("[Railroader] captured node list cleared.")
end

--------------------------------------------------------------------------
-- Tile/sprite dump (switch authoring aid). T: print the sprite name of every
-- IsoObject on the player's tile and its 8 neighbours, flagging railroad ones.
-- Stand ON or next to a switch stand to read off its exact sprite -- the index
-- encodes the facing, so this is how we learn the name of each of the two
-- orientations for both placement and the context-menu anchor.
--------------------------------------------------------------------------
function TrainEntity.dumpTiles()
    local p = getPlayer()
    if not p then return end
    local cell = getCell()
    if not cell then return end
    local px = math.floor(p:getX())
    local py = math.floor(p:getY())
    local pz = math.floor(p:getZ() + 0.5)
    print("[Railroader] ----- tile dump around (" .. px .. "," .. py .. "," .. pz .. ") -----")
    for dy = -1, 1 do
        for dx = -1, 1 do
            local sq = cell:getGridSquare(px + dx, py + dy, pz)
            if sq then
                local objs = sq:getObjects()
                for i = 0, objs:size() - 1 do
                    local o = objs:get(i)
                    local spr = o:getSprite()
                    local name = spr and spr:getName() or nil
                    if name then
                        local flag = string.find(name, "railroad") and "   <-- RAILROAD" or ""
                        print(string.format("  (%d,%d) obj[%d] %s%s", px + dx, py + dy, i, name, flag))
                    end
                end
            end
        end
    end
    print("[Railroader] ----- end tile dump -----")
end

--------------------------------------------------------------------------
-- Switch throw (debug; precursor to the context menu). N: toggle the switch
-- nearest the player between NORMAL (straight/main) and REVERSE (diverge onto the
-- branch). A loco approaching the fork picks up the new state and takes the chosen
-- track (see reanchor). State is persisted across reload (RR_SwitchPersist).
--------------------------------------------------------------------------
function TrainEntity.toggleNearestSwitch()
    if not RR.TrackGraph then print("[Railroader] no track graph loaded."); return end
    local p = getPlayer()
    if not p then return end
    local px, py = p:getX(), p:getY()
    local bestBase, bestSw, bestD
    for baseId, def in pairs(RR.TrackGraph.defs) do
        for _, sw in ipairs(def.switches) do
            local dx, dy = sw.at.x - px, sw.at.y - py
            local d = dx * dx + dy * dy
            if (not bestD) or d < bestD then bestD, bestBase, bestSw = d, baseId, sw end
        end
    end
    if not bestSw then print("[Railroader] no switches registered."); return end
    local nxt = (RR.TrackGraph.getState(bestBase, bestSw.id) == "reverse") and "normal" or "reverse"
    -- ONE DEFINITION of a hand throw, RR_SwitchMenu.throw (2026-10-19): the lock -- THE TRAIN HOLDS
    -- THE POINTS, for the debug key too (owner, 2026-09-18) -- the state, the lever remembered over
    -- the wheels', the save, the sound, the halo. The menu's bar and RR.API.requestThrowSwitch go
    -- through the same function.
    if not (RR.SwitchMenu and RR.SwitchMenu.throw) then
        print("[Railroader] RR_SwitchMenu is not loaded -- the lever cannot be thrown.")
        return
    end
    local okT, why = RR.SwitchMenu.throw(bestBase, bestSw.id, nxt, p)
    if not okT then
        print(string.format("[Railroader] switch '%s' (%s) NOT thrown -- %s", bestSw.id, bestBase, tostring(why)))
        return
    end
    print(string.format("[Railroader] switch '%s' (%s) -> %s  [%.0f tiles away]",
          bestSw.id, bestBase, nxt, math.sqrt(bestD)))
end

--------------------------------------------------------------------------
-- spawnAtSwitch(switchId, before): DEBUG console aid for testing a turnout far
-- from the depot. Teleports the player to just south of the switch and spawns a
-- WARM, forward-ready loco `before` tiles (default 40) before the fork, so you can
-- board (E), throttle up (W), throw the switch (N), and watch it take the branch.
--   RR.TrainEntity.spawnAtSwitch("s1")
--------------------------------------------------------------------------
function TrainEntity.spawnAtSwitch(switchId, before)
    before = before or 40
    if not RR.TrackGraph then print("[Railroader] no track graph."); return end
    local baseId, sw
    for bId, def in pairs(RR.TrackGraph.defs) do
        for _, s in ipairs(def.switches) do
            if s.id == switchId then baseId, sw = bId, s end
        end
    end
    if not sw then print("[Railroader] no switch '" .. tostring(switchId) .. "'."); return end
    local fd = RR.TrackGraph.forkDist(baseId, switchId)
    if not fd then print("[Railroader] cannot resolve fork distance."); return end
    local dist = math.max(0, fd - before)
    local p = getPlayer()
    -- "Before" the fork is at higher y (forward travel runs toward decreasing y),
    -- so drop the player just south of it where the loco's spawn tile streams in.
    if p then pcall(function() p:teleportTo(sw.at.x + 3, sw.at.y + before, sw.at.z or 0) end) end
    local engine = Engine.newState()
    Engine.forceStart(engine)
    local rec = TrainEntity.spawnOnRouteAt(baseId, dist, engine, "swtest:" .. switchId)
    if rec then rec.reverser = 1 end   -- reverser F: ready to drive forward at the fork
    print(string.format("[Railroader] spawned WARM loco %d tiles before switch '%s' (dist %.0f). "
          .. "E=board, W=throttle, N=throw switch.", before, switchId, dist))
    return rec
end

--------------------------------------------------------------------------
-- teleportToSwitch(switchId, before): bring BOTH the player and the loco to a
-- switch for testing (P key). If a loco already exists on that base route it is
-- re-placed `before` tiles (default 40) ahead of the fork, stopped and pointed
-- forward; otherwise a fresh warm loco is spawned there (spawnAtSwitch). The
-- player is dropped beside it unless they're seated (the rider pin follows).
--------------------------------------------------------------------------
function TrainEntity.teleportToSwitch(switchId, before)
    switchId = switchId or "s1"
    before   = before or 40
    if not RR.TrackGraph then print("[Railroader] no track graph."); return end
    local baseId, sw
    for bId, def in pairs(RR.TrackGraph.defs) do
        for _, s in ipairs(def.switches) do
            if s.id == switchId then baseId, sw = bId, s end
        end
    end
    if not sw then print("[Railroader] no switch '" .. tostring(switchId) .. "'."); return end
    local fd = RR.TrackGraph.forkDist(baseId, switchId)
    if not fd then print("[Railroader] cannot resolve fork distance."); return end
    local dist = math.max(0, fd - before)

    -- Find an existing loco on this base route.
    local rec
    for _, e in ipairs(TrainEntity.active) do
        if e.baseId == baseId and e.animal and not e.animal:isDead() then rec = e; break end
    end
    if not rec then
        return TrainEntity.spawnAtSwitch(switchId, before)   -- none yet: spawn one there
    end

    -- Re-place the existing loco `before` tiles before the fork, stopped, facing fwd.
    -- Put it on the depot-forward reference route at `dist` first, then re-anchor onto
    -- the per-loco graph route at that spot (fd/dist are arc lengths on that reference).
    local refRoute = RR.TrackGraph.buildActive(baseId)
    if refRoute then rec.route = refRoute; rec.distance = dist end
    rec.throttle   = 0
    rec.brakeInput = 0
    rec.reverser   = 1
    rec.railDir    = nil                       -- forget travel dir so the next move re-anchors clean
    if rec.drive then rec.drive.v = 0 end
    local pose = poseFor(rec, rec.distance)
    applyPose(rec.animal, pose)
    rec.lastPose = pose
    reanchor(rec)                              -- rebuild the switch-graph route centred here
    local pose2 = poseFor(rec, rec.distance)
    applyPose(rec.animal, pose2)
    rec.lastPose = pose2
    stashState(rec)

    -- Drop the player beside the loco (unless seated -- then the pin follows it).
    local p = getPlayer()
    if p and not (RR.Ride and RR.Ride.current == rec) then
        pcall(function() p:teleportTo(sw.at.x + 3, sw.at.y + before, sw.at.z or 0) end)
    end
    print(string.format("[Railroader] moved loco + player to switch '%s' (dist %.0f, %d tiles before fork).",
          switchId, dist, before))
    return rec
end

--------------------------------------------------------------------------
-- Debug keybinds -- ALL of them are gated on RR.Debug (off in a shipping/field build;
-- `RR.Debug.set(true)` in the console re-arms them). Driving keys live in RR_Ride and
-- are never gated.
--   G = debug cruise (auto-drive)   C = clear (also re-arms the depot spawn)
--   P = teleport player + loco to switch s1 (spawns one warm if none exists)
--   N = throw the nearest switch (NORMAL <-> REVERSE)   T = dump nearby tile sprites
--   J = capture player coord (author routes)   H = clear captured list
--   (O = teleport to the depot shed -- lives in RR_Depot, which also spawns the
--    loco there on approach; E = board and W/S/R/Space = driving live in RR_Ride)
--------------------------------------------------------------------------
local function onKey(key)
    if not (RR.Debug and RR.Debug.isOn()) then return end   -- field mode: no dev keys
    if key == Keyboard.KEY_G then TrainEntity.toggleMoving() end
    if key == Keyboard.KEY_P then TrainEntity.teleportToSwitch("s1") end
    if key == Keyboard.KEY_C then TrainEntity.clear() end
    if key == Keyboard.KEY_J then
        local force = Keyboard.isKeyDown(Keyboard.KEY_LSHIFT)
                      or Keyboard.isKeyDown(Keyboard.KEY_RSHIFT)
        TrainEntity.captureCoord(force)
    end
    if key == Keyboard.KEY_H then TrainEntity.clearCaptured() end
    if key == Keyboard.KEY_T then TrainEntity.dumpTiles() end
    if key == Keyboard.KEY_N then TrainEntity.toggleNearestSwitch() end
end
Events.OnKeyPressed.Add(onKey)
print("[Railroader] ready. Drive: E to board, then W/S throttle, R reverser, Space brake, F lights, Q horn, L bell."
      .. " (dev keys are gated -- RR.Debug.set(true) to re-arm)")

RR = RR or {}
RR.TrainEntity = TrainEntity

return TrainEntity
