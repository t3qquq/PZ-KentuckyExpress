--***********************************************************************
-- Railroader / RR_Trucks  -- the two trucks (bogies) as their own entities (Task 3.C)
--
-- WHAT IT DOES. The locomotive's trucks swivel to point along the rail UNDER THEM while
-- the carbody rides the chord between them, the way a real long-frame loco takes a curve.
-- Purely visual: nothing here touches the drive, the collider, the crush sweep or any
-- saved state.
--
-- WHY IT IS THREE ENTITIES AND NOT ONE MESH WITH THREE BONES. Because B42 gives Lua no
-- way to move a bone. Every bone-transform method lives on AnimationPlayer, which is not
-- in Kahlua's exposed whitelist and carries zero @LuaMethod, so `getAnimationPlayer()`
-- hands back a handle with nothing callable on it; model-script attachments are static
-- per SCRIPT, fixed at load, not per instance and not per frame. Verified 2026-07-21, and
-- re-verified when this was written -- see docs/ENGINE_NOTES.md, "Lua cannot drive
-- individual bones". A separate entity is not the cheap way round the problem, it is the
-- only way.
--
-- LIFECYCLE, and why it is the cheapest one available:
--   * spawn with the loco, despawn with it, and sweep any stray rr_truck on load.
--   * NOTHING IS PERSISTED. A truck holds no state that cannot be recomputed from the
--     loco's own route + distance in one line, so a save/reload just builds two fresh
--     ones. That is strictly less code than a modData round-trip AND strictly more
--     robust: there is no version of this that can load wrong.
--   * every filter that already knows about our animals works on these too, because they
--     are `rr_`-prefixed: RR_Crush skips them, the obstacle sweep skips them, the animal
--     context menu and the V radial refuse them, the joypad interact ignores them.
--
-- THE PIN. Position is the rail point at (loco distance +/- halfWheelbase) -- which is
-- exactly the point the carbody's chord is drawn between, so the truck cannot drift out
-- from under the pin it carries. It is NOT centre + hw*forward: on a corner the chord is
-- shorter than the arc, and that difference is the overhang a real loco has.
--
-- NO setZ TRICKERY. The truck mesh has its origin on the RAILHEAD, like the body's, so
-- both models take the same Z and there is nothing to raise. (Raising an IsoAnimal by Z
-- crashes the game -- docs/ENGINE_NOTES.md. It would have been the obvious thing to try.)
--
-- ==== MULTIPLAYER (merge step M5) -- NO NETCODE, AND THE REASON IS ONE ENGINE LINE ====
--
-- A truck holds no state, so there is nothing to synchronise: every client can derive
-- both of them from the consist state it already receives. What had to be settled is
-- whether an `IsoAnimal` built by a CLIENT becomes the engine's business -- because if
-- it did, two clients would each conjure a pair the other could see.
--
--     IsoAnimal.init(breed)  (IsoAnimal.java:1534, read out of the live 42.20.2 jar)
--         if (GameServer.server) {
--             AnimalInstanceManager.getInstance().add(this, allocateID());
--         }
--
-- Network registration happens ON THE SERVER AND NOWHERE ELSE. An animal created by
-- `addAnimal` on a connected client gets no onlineID, is never entered in
-- AnimalInstanceManager, is never written into an AnimalUpdatePacket, and cannot be
-- deleted by the server's `deleted` list (which is looked up by onlineID). It is a
-- purely local model. AnimalPopulationManager likewise stands down on a client -- every
-- one of its methods opens `if (!this.client)` -- so nothing virtualises or saves it
-- either. So: each client builds its own pair, and nobody else ever sees them.
--
-- THE CO-OP HOST IS THE THIRD CASE and it is the one that needs a line of code. There
-- `GameServer.server` is true in the same process, so the host's own pair DOES register
-- and DOES replicate -- and a remote client that then spawned its own would draw four
-- trucks. Hence ADOPTION (`adoptNear`): in multiplayer, `onSpawn` first looks for an
-- unowned rr_truck already standing at a target point and takes that one over instead of
-- making a second. Singleplayer never reaches it (the branch is gated on RR.MPClient).
--
-- WHICH FRAME THE TRUCKS ARE DRAWN IN. They must land in the SAME frame as the carbody,
-- whatever that frame is, or they slide out from under their own locomotive. In
-- singleplayer the body is posed by RR_TrainEntity.applyPose, which adds the record's
-- world offset AND the RR_Calibrate per-direction render offset -- so the trucks add
-- both. On a connected client the body is posed by RR_MPClient.poseOneUnit, which adds
-- NEITHER, so the trucks add neither: `rec.calib == false` says so, set once where the
-- client record is built. (That the multiplayer body is drawn without the calibration at
-- all is a real gap and it is the BODY's, not the trucks' -- recorded in
-- docs/MP_MERGE_LOG.md under M5 rather than fixed from inside this file.)
--
-- AND ONE THING THAT IS COSMETIC AND IS SAID OUT LOUD RATHER THAN DISCOVERED LATER:
-- the yaw is a FILTER WITH MEMORY (MAX_YAW_VS_BODY, YAW_PER_TILE, and the chase that
-- carries `t.heading` from frame to frame). Two clients that started watching at
-- different points of the same curve converge on the same angle by different paths, so
-- for a second or so their screens disagree by a few degrees on a part 40 pixels tall.
-- There is no shared state to fix that with and no reason to add one.
--***********************************************************************

print("[Railroader] RR_Trucks.lua: loading...")
require("Railroader/RR_Spline")
require("Railroader/RR_Body")
require("Railroader/RR_Truck")

local Trucks = {}
Trucks.TYPE    = "rr_truck"
Trucks.enabled = true       -- master on/off. false => the loco draws without trucks.
Trucks._breed  = nil        -- cached breed object
-- How near a target point an unowned rr_truck has to be standing before we take it over
-- instead of building one (multiplayer only -- see ADOPTION in the header). Two tiles:
-- comfortably inside the half-wheelbase, so the front point can never adopt the rear
-- truck, and comfortably outside one tick of travel at line speed.
Trucks.ADOPT_RADIUS = 2.0

--------------------------------------------------------------------------
-- THE DRAWN HEADING OF A WRECK, AND THE TWO REASONS TO WRITE IT THAT THIS FILE DID NOT
-- HAVE (owner, in game 2026-09-03: *"derail her, run 20-30 tiles away, come back, and
-- one bogie is standing at a big angle to the carbody"*).
--
-- On the rails the heading is written every frame and nothing can go wrong for longer
-- than a frame. On a WRECK it is written ONCE -- a frozen non-iso angle re-written sixty
-- times a second keeps the engine's turning state machine awake on a model that has no
-- turning clip, which is the FPS collapse of MP beta 2026-08-21 (the full note is by
-- RR_MPClient.WRECK_FACING_ONCE). That optimisation arrived here carrying only ONE of
-- its three reasons to write -- "our own heading changed" -- and on a wreck our heading
-- never changes, so the latch was permanent and NOTHING could ever put the model back.
--
-- What moves it in the meantime is the engine, and a walk away and back is the cheapest
-- way to make it happen:
--
--   * the drawn yaw is `animPlayer.angle`, chased every frame toward `targetAngle`, which
--     `postUpdateAnimating` re-derives from the character's `forwardDirection`
--     (IsoGameCharacter:10833 -> AnimationPlayer.updateForwardDirection:734). Our call is
--     the only thing that sets BOTH to the wreck's angle.
--   * `setTargetAndCurrentDirection` turns the model only `if (hasAnimationPlayer())`
--     (IsoGameCharacter:2957) -- so a write made while the object has no animation player
--     is swallowed, and the old latch marked it written anyway.
--   * `IsoWorld.sceneCullAnimals` (:2531) takes the MODEL away and gives it back as the
--     origin point leaves and re-enters the screen, and it judges EVERY ANIMAL SEPARATELY
--     -- the two trucks' origins are ~11 tiles apart, which is exactly why the report says
--     ONE bogie and not both.
--   * and if she ever goes through a save/virtualise round trip, an IsoAnimal's facing is
--     serialised as an EIGHT-WAY ordinal and restored with `setForwardIsoDirection` alone
--     (IsoAnimal.save:1309 / load:1412) -- no exact vector at all. A wreck's yaw is
--     DERAIL_YAW_DEG (22 deg) off the rails, i.e. as far from the nearest of the eight as
--     an angle can get, so that snap alone is the whole reported symptom.
--
-- THE CARBODY IS THE CONTROL GROUP AND IS WHY THIS WAS FINDABLE: RR_TrainEntity.applyPose
-- writes the body's heading every tick unconditionally, wreck or not, so the hull always
-- heals and only the bogies stay wrong. That asymmetry IS the owner's screenshot.
--
-- So the rule here is now the one RR_MPClient and RR_ServerTrain already carry, from the
-- same defect (T): write when our heading changed, when the object is not the one we
-- wrote to, when the write never landed, and -- twice a second -- when the MODEL says it
-- is pointing somewhere else. `FACING_CHECK_FRAMES = 0` disables the heartbeat (leaving
-- the identity half), which is what makes this an A/B rather than a hope.
--------------------------------------------------------------------------
Trucks.FACING_CHECK_FRAMES = 30     -- ticks between correctness checks (0 = off)
Trucks.FACING_TOLERANCE    = 2.0    -- deg: further than this and the model is re-told
Trucks.facingFixes         = 0      -- how often the check has had to correct a model
Trucks.UNCULL_CHECK        = true   -- 2026-11-05: a model a cull handed back is told its heading at once (faceWrite 2b)
Trucks.uncullWrites        = 0      -- how often that happened

--------------------------------------------------------------------------
-- Resolve (and cache) a real breed. A nil breed NPEs inside IsoAnimal.init.
--------------------------------------------------------------------------
-- Defect (N): the per-tick half of the combat shield (see spawnTruck below and the full
-- note in RR_TrainEntity.suppressAI).  Declared here because a Lua local referenced above
-- its own definition compiles to a nil global; pcall(f, arg) keeps the tick allocation-free.
local function setShootableOff(a) a:setShootable(false) end

Trucks._breeds = {}          -- per animal type: the trucks' and the couplers'
local function truckBreed(atype)
    atype = atype or Trucks.TYPE
    if Trucks._breeds[atype] then return Trucks._breeds[atype] end
    local adef = AnimalDefinitions and AnimalDefinitions.getDef(atype)
    if not adef then return nil end
    local ok, breed = pcall(function() return adef:getRandomBreed() end)
    if ok then Trucks._breeds[atype] = breed end
    return Trucks._breeds[atype]
end

--------------------------------------------------------------------------
-- Spawn one truck entity at a world point.
--------------------------------------------------------------------------
local function spawnTruck(cell, x, y, z, atype)
    atype = atype or Trucks.TYPE
    local breed = truckBreed(atype)
    if not breed then return nil end
    local animal
    local ok = pcall(function()
        animal = addAnimal(cell, math.floor(x), math.floor(y), math.floor(z),
                           atype, breed)
    end)
    if not ok or not animal then return nil end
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
    -- IsoAnimal keeps its own huntable health that godMod does NOT protect, and a truck
    -- stands where cars get thrown and zombies get run over. setIsInvincible (the IsoAnimal
    -- setter) writes the field; setInvincible (the IsoGameCharacter one) is capability-gated
    -- and silently forces it back to false for a plain animal. Same trap as the loco.
    pcall(function() animal:setIsInvincible(true) end)
    -- Hold the wander AI. Unlike a collider segment we WANT blockMovement: a truck has no
    -- push to preserve (collidable=false), so the strongest available brake on the AI is
    -- the right one. It auto-clears after ~8 s in BaseAnimalBehavior.wanderIdle, so it is
    -- re-asserted every tick in update() below, exactly as the loco does it.
    local behavior
    pcall(function() behavior = animal:getBehavior() end)
    if behavior then pcall(function() behavior:setBlockMovement(true) end) end
    -- SIZE, and this is the pair the defect was SEEN on (owner, 2026-08-15). rr_truck
    -- declares 0.7, but that was only a base the engine multiplied by a per-animal gene
    -- (0.80..1.20 once doMutation has had its go), and a truck is rebuilt on every load,
    -- so the two rolled afresh each time and could end up half again the size of each
    -- other -- side by side, where the eye has a reference. New trucks no longer carry
    -- the gene (RR_TruckDefinitions); this catches one built before that landed, and
    -- costs one comparison when there is nothing to correct. See RR_AnimalSize.
    if RR.AnimalSize then pcall(RR.AnimalSize.normalize, animal) end
    -- Not huntable, not petted, not talked to: the rr_ prefix already keeps our menus off
    -- it, and setNpc suppresses the bump-fall the player would otherwise take walking into
    -- one (IsoMovingObject.separate gates that on !isNpc). Inert otherwise -- nothing in
    -- B42 simulates an AIComponent.
    pcall(function() animal:setNpc(true) end)
    return animal, behavior
end

--------------------------------------------------------------------------
-- Where the trucks belong THIS tick, in world coords, with the same calibration and
-- world offset the carbody got.
--
-- Returns two tables { x, y, z, dirX, dirY, heading }, front (the +distance end) first.
--
-- A DERAILED loco is off the spline entirely: its body sits at a frozen pose with no rail
-- under it, so the trucks are hung off the BODY frame instead and share its heading. A
-- wreck is rigid -- articulating it would be the one moment the effect looks like a bug.
--------------------------------------------------------------------------
-- The distance the BODY was actually drawn at. In singleplayer that is simply the
-- record's, because RR_TrainEntity draws the pose it has just computed from it. On a
-- connected client the drawn pose is interpolated / extrapolated / blended / rolled back,
-- and `rec.distance` is the local sim's -- the two differ by up to a segment. M2 stamped
-- the distance onto the pose for exactly this class of consumer (RR_MPClient.splinePose),
-- so read it from there when it is there. A singleplayer pose carries no `d`.
local function poseDistance(rec, pose)
    if pose and pose.d ~= nil then return pose.d end
    return rec.distance
end

-- Speed, for the chase budget. `rec.speed` is RR_TrainEntity's mirror of drive.v and does
-- not exist on a client record, where drive.v is the live one.
local function speedOf(rec)
    if rec.speed ~= nil then return rec.speed end
    return (rec.drive and rec.drive.v) or 0
end

local function truckTargets(rec, pose)
    pose = pose or rec.lastPose
    if not pose then return nil end

    local size = 0.7
    if rec.animal then pcall(function() size = rec.animal:getAnimalSize() end) end
    local hw = RR.Body.halfWheelbase(size)

    -- `_posFallback` IS "I COULD NOT PUT THIS TRAIN ON MY COPY OF THE RAILS", and until
    -- 2026-08-24 this function was the last thing on the client that had not been told
    -- (owner, in-game: the locomotive came back from a walk with NO BOGIES, and the log
    -- showed our own two sweeps fighting -- "a bogie was gone ... rebuilding the pair
    -- (#27)" alternating with "swept 2 stray invisible rr_ animal(s) standing more than 40
    -- tiles from any locomotive", twice a second, for ever).
    --
    -- The body and the bogies are placed from DIFFERENT SOURCES, and that is deliberate
    -- and right: the carbody comes off the wire, the trucks off route+mileage, which is
    -- what lets them swivel under her. It is only sound while the two agree. RR_MPClient
    -- sets `_posFallback` at exactly the moment they stop agreeing -- the snapshot
    -- position is further than ROUTE_TOL from this client's spline point for that mileage
    -- -- and from then on it draws the BODY in world space (`poseAt`: `if e._posFallback
    -- or not e.route then return worldPoseAt(...)`). This function went on asking the
    -- route. The gap between the two answers is not a tile or two: defect (T) is the whole
    -- lesson -- one mileage read on a route built from the other end is the width of the
    -- county -- so the trucks were built far enough away to be classed as strays and
    -- deleted, which made the pair "lost", which rebuilt them in the same wrong place.
    --
    -- The rule is the file's own, already written down for a consist's trailing units: a
    -- pose that did not come off the rails carries no `d`, and units built from one fall
    -- back to a straight-line offset from the body. Same rule, one line up the chain.
    if rec.derailed or not rec.route or rec._posFallback then
        local fx, fy = pose.dirX or 0, pose.dirY or -1
        if fx == 0 and fy == 0 then fx, fy = 0, -1 end
        local h = RR.Geom.heading2d(0, 0, fx, fy)
        local out = {}
        for i, sign in ipairs({ 1, -1 }) do
            out[i] = { x = pose.x + sign * hw * fx, y = pose.y + sign * hw * fy, z = pose.z,
                       dirX = fx, dirY = fy, heading = h }
        end
        return out[1], out[2]
    end

    local axle = RR.Body.truckAxleHalf(size)
    local f, r = RR.Spline.truckPoses(rec.route, poseDistance(rec, pose), hw, axle)

    -- The world offset the demo route carries, and then the per-direction render alignment
    -- offset. Both are taken from the BODY: the calibration exists to put the drawn model on
    -- the drawn rails, and a truck that calibrated itself off its own heading would slide
    -- against the frame it belongs to every time the two disagreed -- i.e. on every corner,
    -- which is the only place anybody will be looking.
    --   `rec.calib == false` is a client record, whose body is posed by RR_MPClient with
    --   neither offset applied; the trucks follow the body, not the rails. See the header.
    local ox, oy, oz = (rec.ox or 0), (rec.oy or 0), (rec.oz or 0)
    if rec.calib ~= false and RR.Calib and RR.Calib.offsetFor then
        local cx, cy, cz = RR.Calib.offsetFor(pose.dirX or 0, pose.dirY or 0)
        ox, oy, oz = ox + cx, oy + cy, oz + (cz or 0)
    end
    for _, p in ipairs({ f, r }) do
        p.x, p.y, p.z = p.x + ox, p.y + oy, p.z + oz
    end
    return f, r
end

--------------------------------------------------------------------------
-- owned(): every rr_truck any live record already holds, as a set keyed by the animal
-- itself. Used by the adoption pass so two records (or the two ends of one) cannot claim
-- the same entity.
--------------------------------------------------------------------------
local function owned()
    local out = {}
    local active = (RR and RR.TrainEntity and RR.TrainEntity.active) or {}
    for _, rec in ipairs(active) do
        if rec.trucks then
            for _, t in ipairs(rec.trucks) do
                if t.animal then out[t.animal] = true end
            end
        end
        for _, c in pairs(rec.lcouplers or {}) do
            if c.animal then out[c.animal] = true end
        end
    end
    return out
end

--------------------------------------------------------------------------
-- adoptNear(cell, t, taken): an rr_truck already standing within ADOPT_RADIUS of this
-- target point that nobody owns -- or nil.
--
-- MULTIPLAYER ONLY (see ADOPTION in the header): on a co-op host the host's own pair is
-- registered for network sync and arrives on every other client as a real animal, so a
-- remote client must take those over rather than build a second pair beside them. On a
-- dedicated server no rr_truck exists server-side at all and this always returns nil,
-- which is the ordinary case and costs one walk of the cell's animal list per spawn.
--------------------------------------------------------------------------
local function adoptNear(cell, t, taken, atype)
    atype = atype or Trucks.TYPE
    local list = cell:getAnimals()
    if not list then return nil end
    local best, bestD2
    for i = 0, list:size() - 1 do
        local a = list:get(i)
        local ty; pcall(function() ty = a:getAnimalType() end)
        if ty == atype and not taken[a] then
            local dx, dy = a:getX() - t.x, a:getY() - t.y
            local d2 = dx * dx + dy * dy
            if d2 <= Trucks.ADOPT_RADIUS * Trucks.ADOPT_RADIUS and (not bestD2 or d2 < bestD2) then
                best, bestD2 = a, d2
            end
        end
    end
    return best
end

--------------------------------------------------------------------------
-- onSpawn: build the pair. Called from RR_TrainEntity right after the loco is posed --
-- and, on a connected client, from RR_MPClient the first time a record gets a pose.
-- `pose` overrides rec.lastPose for the callers that hand their own drawn pose in.
--------------------------------------------------------------------------
function Trucks.onSpawn(rec, pose)
    if not (Trucks.enabled and rec and rec.animal and RR.Body and RR.Spline) then return end
    Trucks.onRemove(rec)                                  -- never leave a pair behind
    if not (AnimalDefinitions and AnimalDefinitions.getDef(Trucks.TYPE)) then
        print("[Railroader] RR_Trucks: rr_truck type not defined; the loco will draw without trucks")
        return
    end
    local cell = getCell()
    if not cell then return end
    local f, r = truckTargets(rec, pose)
    if not f then return end

    local taken = RR.MPClient and owned() or nil
    rec.trucks = {}
    for _, t in ipairs({ f, r }) do
        local a, behavior
        if taken then
            a = adoptNear(cell, t, taken)
            if a then
                taken[a] = true
                pcall(function() behavior = a:getBehavior() end)
                if behavior then pcall(function() behavior:setBlockMovement(true) end) end
            end
        end
        if not a then a, behavior = spawnTruck(cell, t.x, t.y, t.z) end
        if a then
            -- heading = nil means "no previous frame": the first pin takes the geometric
            -- heading as it is instead of sweeping into it from due east.
            table.insert(rec.trucks, { animal = a, behavior = behavior, heading = nil })
        end
    end
    if #rec.trucks ~= 2 then
        print("[Railroader] RR_Trucks: spawned " .. #rec.trucks .. " of 2 trucks")
    end
    Trucks.spawnCouplers(rec, cell, pose, taken)
end

--------------------------------------------------------------------------
-- The heading write, and the four reasons for it. See the note by FACING_CHECK_FRAMES.
--
-- Named locals and pcall(f, args) throughout -- no per-frame closure (the v1.0.1 rule),
-- which is also why the write itself stopped being one.
--------------------------------------------------------------------------
local function setFace(a, dx, dy) a:setTargetAndCurrentDirection(dx, dy) end
local function readAnimPlayer(a) return a:hasAnimationPlayer() end
local function readAnimDeg(a) return a:getAnimAngle() end

-- faceDrift(a, dx, dy) -> degrees the DRAWN model is away from the heading we mean, or
-- nil when it cannot be read. `getAnimAngle` is the AnimationPlayer's own angle
-- (IsoGameCharacter:2998) -- the model, not `getDirectionAngle`'s vector, and the
-- difference between those two is the difference between measuring the thing a player
-- looks at and measuring our own bookkeeping. RR.Trucks.report() printed only the second
-- one until today, which is why it read +0.00 deg over a visibly folded bogie.
local function faceDrift(a, dx, dy)
    if not (a and RR.Body and RR.Body.facingOffDeg) then return nil end
    local got, deg = pcall(readAnimDeg, a)
    if not got then return nil end
    return RR.Body.facingOffDeg(deg, dx, dy)
end

-- faceWrite(t, a, dx, dy, noUncull) -> should this tick write the frozen heading?
-- noUncull: the caller reads the model's own angle every tick anyway (RR_BodyPieces' FACE_TICK on a moving
-- piece) -- a strictly stronger check than (2b), so (2b)'s per-frame engine call is skipped
local function faceWrite(t, a, dx, dy, noUncull)
    -- (1) IS THIS EVEN THE OBJECT WE WROTE TO? A chunk cycle, a re-adopt or a rebuild
    --     hands us a different Java object, and every latch below reasons about the OLD
    --     one. A fresh object also means a fresh AnimationPlayer, pooled and reset to
    --     angle 0 -- which is what a bogie pointing due east actually is.
    if t._faceAnimal ~= a then return true end
    -- (2) DID THE LAST WRITE LAND? setTargetAndCurrentDirection turns the model only
    --     `if (hasAnimationPlayer())`, so a write made in the frame the model was away is
    --     swallowed in silence. Marking it written anyway is how one dropped call became
    --     permanent.
    if not t._facingLanded then return true end
    -- (2b) THE MODEL CAME BACK (testbed 2026-11-05, under Viewpoint, walking her walkway at speed: "the middle
    --     segment turned perpendicular to the rest of the body for a moment, several times"). A cull takes the
    --     model and its AnimationPlayer away and hands back a fresh one at angle 0 -- on the SAME object, so (1)
    --     cannot see it, and on a straight nothing else wrote until the heartbeat below: 30 frames, 1.5 s at a
    --     3D view's 20 fps, a body piece standing across her. Absent at the last call and present now = write.
    if Trucks.UNCULL_CHECK ~= false and not noUncull then
        local okP, has = pcall(readAnimPlayer, a)
        if okP then
            local had = t._hadPlayer
            t._hadPlayer = has and true or false
            if has and had == false then
                Trucks.uncullWrites = (Trucks.uncullWrites or 0) + 1
                return true
            end
        end
    end
    -- (3) has our own heading moved? (On a wreck: never. On the rails this is the only
    --     branch that ever runs, and it runs every frame.)
    if t._wroteDirX == nil then return true end
    if math.abs(t._wroteDirX - dx) > 1e-6 or math.abs(t._wroteDirY - dy) > 1e-6 then return true end
    -- (4) THE HEARTBEAT: twice a second, ask the MODEL where it is pointing and tell it
    --     again if it disagrees. This writes when the model is WRONG, which on a healthy
    --     locomotive is never -- so it cannot reinstate the per-frame cost the latch was
    --     put here to remove.
    local every = Trucks.FACING_CHECK_FRAMES or 0
    if every <= 0 then return false end
    t._faceCheck = (t._faceCheck or 0) + 1
    if t._faceCheck < every then return false end
    t._faceCheck = 0
    local off = faceDrift(a, dx, dy)
    t._faceOff = off
    if off and off > (Trucks.FACING_TOLERANCE or 2.0) then
        Trucks.facingFixes = (Trucks.facingFixes or 0) + 1
        -- SAID OUT LOUD, and throttled, for the reason the start-attempt incident
        -- (2026-08-10) settled: a report arrives as a console.txt, and a silent counter is
        -- a number nobody knows to ask for. The first few name the mechanism; a writer
        -- fighting us every check would otherwise fill the log.
        local n = Trucks.facingFixes
        if n <= 5 or n % 120 == 0 then
            print(string.format("[Railroader] a bogie's drawn heading did not stick -- the"
                  .. " model reads %.2f deg off the frame; re-writing it (fix #%d).", off, n))
        end
        return true
    end
    return false
end

-- faceDone(t, a, dx, dy): record what was written, ON WHICH OBJECT, and whether it landed.
local function faceDone(t, a, dx, dy)
    t._faceAnimal = a
    t._wroteDirX, t._wroteDirY = dx, dy
    t._faceCheck = 0
    local got, ready = pcall(readAnimPlayer, a)
    t._facingLanded = (got and ready) and true or false
end

-- per-frame writes as named functions through pcall(f, args): no closure a frame (the v1.0.1 rule --
-- until 2026-11-04 this update built two closures a truck a frame, three more in singleplayer)
-- the position in one engine call where the engine takes it (RR_Cars.writePos, 2026-11-05)
local function truckPos(a, x, y, z)
    local C = RR.Cars
    if C and C.writePos then return C.writePos(a, x, y, z) end
    a:setX(x); a:setY(y); a:setZ(z)
end
local function truckAlpha(a)
    a:setAlphaAndTarget(0, 1.0)
    a:setAlphaAndTarget(1, 1.0)
    a:setAlphaAndTarget(2, 1.0)
    a:setAlphaAndTarget(3, 1.0)
end
local function truckBlock(b) b:setBlockMovement(true) end

--------------------------------------------------------------------------
-- A STANDING LOCOMOTIVE'S TRUCKS ARE NOT RE-POSED EVERY FRAME (2026-11-04, the per-frame toll; the MP
-- client's profile: `render/trucks` 0.4-0.5 ms of every frame). While her pose, mileage, route and state are
-- what the last full pose was made from and both trucks have arrived at their heading (the chase runs even at
-- a stand: `t._conv`), a frame only keeps each truck's FACING by the lean rule (faceWrite: a new object, a
-- write that did not land, the heartbeat that reads the model) and holds its 3D piece (RR_BodyPieces.hold).
-- Nothing moves a bogie (on the rails) between our writes -- its 3D PIECE stands lifted and IS pulled down by
-- the engine on every update, so BP.hold writes the piece's position each frame; its alpha is pinned every frame elsewhere (RR_TrainEntity's
-- pinVisibility, RR_MPClient.pinAlphaAll); blockMovement and the shield come with the full pose every
-- STILL_FULL_EVERY frames. Knob Trucks.STILL = false -> every frame a full pose, as before.
--------------------------------------------------------------------------
Trucks.STILL = true
Trucks.STILL_FULL_EVERY = 15
Trucks.stillSkips, Trucks.stillFull = 0, 0

local function trucksStill(rec, pose)
    if not Trucks.STILL then return false end
    local s = rec._trkStill
    if not (s and pose) then return false end
    if pose.x ~= s.x or pose.y ~= s.y or pose.z ~= s.z or pose.dirX ~= s.dx or pose.dirY ~= s.dy or pose.d ~= s.d then
        return false
    end
    if rec.route ~= s.route or (rec.derailed and true or false) ~= s.der or rec.trucks ~= s.tr
       or rec.ox ~= s.ox or rec.oy ~= s.oy then return false end
    local v = (rec.drive and rec.drive.v) or 0
    if v > 1e-9 or v < -1e-9 then return false end
    for i, t in ipairs(rec.trucks) do
        if t.animal ~= s[i] or t._conv ~= true then return false end
    end
    s.age = (s.age or 0) + 1
    if s.age >= (Trucks.STILL_FULL_EVERY or 15) then return false end
    return true
end

local function trucksKeep(rec, pose)
    local s = rec._trkStill or {}
    rec._trkStill = s
    s.x, s.y, s.z, s.dx, s.dy, s.d = pose.x, pose.y, pose.z, pose.dirX, pose.dirY, pose.d
    s.route, s.der, s.tr = rec.route, (rec.derailed and true or false), rec.trucks
    s.ox, s.oy = rec.ox, rec.oy
    local n = #rec.trucks
    for i = 1, n do s[i] = rec.trucks[i].animal end
    for i = n + 1, #s do s[i] = nil end
    s.age = 0
end

local function trucksHold(rec)
    local BPm = RR.BodyPieces
    for _, t in ipairs(rec.trucks) do
        local a = t.animal
        if a and t.heading then
            local dx, dy = RR.Truck.dirFrom(t.heading)
            if faceWrite(t, a, dx, dy) then
                pcall(setFace, a, dx, dy)
                faceDone(t, a, dx, dy)
            end
            if BPm then
                if BPm.hold then pcall(BPm.hold, a)
                elseif BPm.mirror then pcall(BPm.mirror, a) end
            end
        end
    end
    Trucks.stillSkips = Trucks.stillSkips + 1
end

--------------------------------------------------------------------------
-- update: re-pin both trucks. Called every tick from RR_TrainEntity.onTick AFTER the
-- loco's own pose has been applied (rec.lastPose must be this tick's).
--------------------------------------------------------------------------
function Trucks.update(rec, dt, drawnPose)
    if not rec then return end
    -- Switched off mid-session (console): take the pair away rather than leave two trucks
    -- standing where the loco last was. Switching back on re-spawns them on the next spawn
    -- or reload; RR.Trucks.setEnabled does both halves at once.
    if not Trucks.enabled then
        if rec.trucks then Trucks.onRemove(rec) end
        return
    end
    if not rec.trucks then return end
    local pose = drawnPose or rec.lastPose
    if trucksStill(rec, pose) then trucksHold(rec); return end
    local f, r = truckTargets(rec, pose)
    if not f then return end
    local targets = { f, r }

    local bodyH = pose and RR.Geom.heading2d(0, 0, pose.dirX or 0, pose.dirY or 0)
    local rate = RR.Truck.chaseRate(speedOf(rec))

    for i, t in ipairs(rec.trucks) do
        local want = targets[i]
        local a = t.animal
        if a and want then
            -- Aim at the rail, but no further from the body than a locomotive can fold
            -- (MAX_YAW_VS_BODY -- see RR_Truck: the honest 22.5 degrees our 45-degree rail
            -- kinks ask for is not a thing any truck does).
            local target = RR.Truck.targetHeading(bodyH, want.heading)
            -- Chase it at a budget measured in travel, not in seconds -- the geometry
            -- crosses a node in 2.8 tiles however fast the loco is going, so a per-second
            -- limit fell behind above ~7 m/s and did its turning after the corner.
            t.heading = RR.Truck.stepHeading(t.heading, target, dt, rate)
            -- ...and clamp what is actually DRAWN, because the body turns too: through a
            -- corner it sweeps 45 degrees over its wheelbase, and a truck still catching up
            -- would open the same folded angle from the other side.
            t.heading = RR.Truck.targetHeading(bodyH, t.heading)
            -- arrived (exact: stepHeading returns the target, targetHeading keeps an angle inside
            -- the limit) -- a still frame (above) waits for it
            t._conv = (t.heading == target)
            if bodyH then
                local yaw = math.abs(RR.Truck.yawVsBody(bodyH, t.heading))
                if yaw > (t.peakYaw or 0) then t.peakYaw = yaw end
            end
            local dx, dy = RR.Truck.dirFrom(t.heading)

            -- setForce, not setX (MP beta defect (V), 2026-08-22). A bogie is a local
            -- object on no wire, so the engine has no network target to drag it to and
            -- it was never the one visibly fought over -- but a bare setX leaves lastX
            -- and nextX behind for ANY IsoMovingObject, and the engine's movement
            -- resolution then has a phantom step to undo. Written the same way as the
            -- carbody and the rider so all three agree; see RR_MPClient.writeBodyForce.
            if RR.MPClient and RR.MPClient.writeBody then
                RR.MPClient.writeBody(a, want.x, want.y, want.z)
            else
                -- Singleplayer: RR_MPClient is not loaded at all.
                pcall(truckPos, a, want.x, want.y, want.z)
            end
            -- ...and the same rule as the body while she is a wreck: a frozen heading is
            -- written ONCE, not sixty times a second -- and "once" means once per OBJECT,
            -- once the write has landed, and never against a model that has since been
            -- turned by somebody else. All four reasons are in faceWrite above; the note
            -- by FACING_CHECK_FRAMES is why the first version of this had only one of them
            -- and left a bogie standing at an angle for the rest of the session. Live
            -- behaviour is untouched: outside a derailment this writes every frame exactly
            -- as before, because reason (3) is true on every frame she moves.
            local frozen = rec.derailed
                and (not RR.MPClient or RR.MPClient.WRECK_FACING_ONCE ~= false)
            if (not frozen) or faceWrite(t, a, dx, dy) then
                pcall(setFace, a, dx, dy)
                faceDone(t, a, dx, dy)
            end
            -- Defeat the inherited character culling, exactly as the loco does. A model's
            -- render alpha is judged by TestIfSeen against its ORIGIN SQUARE alone, and a
            -- truck's origin is ~5 tiles from the cab -- so without this the trucks would
            -- fade out on their own whenever that one square fell outside the driver's
            -- vision cone, which is most of the time when he is looking the other way.
            -- All four indices, not IsoPlayer.getPlayerIndex()'s one: the cull walks
            -- 0..numPlayers-1 and the arrays are float[4] by construction, so in split
            -- screen the other player's zero would decide for both. Same reasoning, and
            -- the same shape, as RR_TrainEntity.pinAlpha.
            pcall(truckAlpha, a)
            -- setBlockMovement auto-clears after ~8 s; re-assert it like the loco's.
            if t.behavior then pcall(truckBlock, t.behavior) end
            -- ... and the combat shield with it (defect (N)): a truck is its own animal and
            -- is aimed at separately.  pcall(f, arg), no per-frame closure.
            if t.animal then pcall(setShootableOff, t.animal) end
            -- Under a 3D renderer a piece is drawn in its place (RR_BodyPieces.mirror; the
            -- carrier goes headless). LAST, after every write of this frame.
            if RR.BodyPieces and RR.BodyPieces.mirror then pcall(RR.BodyPieces.mirror, a) end
        end
    end
    -- the baseline a still frame compares against (above)
    if pose then trucksKeep(rec, pose); Trucks.stillFull = Trucks.stillFull + 1 end
end

--------------------------------------------------------------------------
-- HER TWO COUPLERS (owner, 2026-09-27: *"у локомотива надо так же обрабатывать сцепку
-- отдельным мешем, как и у вагонов, чтобы делать её прозрачной на изломах путей"*).
--
-- A car's couplers have been their own entities since 3.B-1 and FADE OUT on a node, where the
-- two bodies swing apart and a knuckle would stand in the air (RR_ConsistPose, VIS_*). Hers were
-- baked into the carbody, so at a loco<->car joint across a 45-degree kink the car's knuckle
-- faded and hers stood on, pointing at nothing. tools/split_trucks.py now cuts them out
-- (RR_LocoCoupler.fbx, one mesh, the rear drawn turned end for end) and they live here, with
-- the trucks' lifecycle: built with the pair, removed with it, swept with it, never persisted.
--
-- WHERE, AND IT IS THE CAR RULE: with nothing coupled at an end the coupler stands on her own
-- axis at COUPLER_MESH_Y (the knuckle's inner end, on the pilot face -- exactly where the baked
-- one stood), visible. At a COUPLED end it lies on the line between the two end sills that
-- RR_ConsistPose already draws the car's coupler on, at the same distance from her sill, and it
-- takes the SAME visibility the car's partner coupler takes -- so the pair fades as one.
-- At a COUPLED end she is drawn RR_ConsistPose's COUPLER_CLOSE toward the car, as a car's
-- coupler is (owner, 2026-10-07): her coupler is the car's own mesh since make_loco_coupler.py,
-- and without the close her knuckle stood short of the car's while two cars' knuckles met.
-- Trucks.COUPLER_CLOSE overrides it for her alone (nil = the cars' value, 0 = the old station).
--
-- THE SLOTS MUST BE THIS FRAME'S. RR_Cars.drawCars stamps rec._cplStamp after it solves; a
-- stamp this function has already consumed means nobody solved this frame (a bare locomotive,
-- a train whose cars did not draw) and the couplers stand rigid on her axis. Hence the callers
-- run this AFTER the cars: RR_TrainEntity after Cars.update, RR_MPClient after Cars.draw --
-- one frame late at 20 m/s is a third of a tile, which is what the rider-camera lesson is.
--------------------------------------------------------------------------
Trucks.COUPLER_TYPE   = "rr_lcoupler"
Trucks.COUPLERS       = true          -- false = no coupler entities (the knuckles are then gone)
-- Mesh units along Y from her origin to the coupler model's origin: tools/split_trucks.py's
-- COUPLER_MESH_Y (the suite pins the two together). World = this * RENDER_MULT * size.
Trucks.COUPLER_MESH_Y = 7.8357
Trucks.COUPLER_CLOSE  = nil       -- nil = RR.ConsistPose.COUPLER_CLOSE; live

local function couplerReach(rec)
    local size = 0.7
    if rec.animal then pcall(function() size = rec.animal:getAnimalSize() end) end
    return Trucks.COUPLER_MESH_Y * (RR.Body.RENDER_MULT or 1.5) * size
end

function Trucks.spawnCouplers(rec, cell, pose, taken)
    Trucks.removeCouplers(rec)
    if not (Trucks.COUPLERS and rec and rec.animal) then return end
    if not (AnimalDefinitions and AnimalDefinitions.getDef(Trucks.COUPLER_TYPE)) then
        if not Trucks._cplWarned then
            Trucks._cplWarned = true
            print("[Railroader] RR_Trucks: rr_lcoupler type not defined (a new model row needs a GAME"
                  .. " RESTART) -- the locomotive draws without her couplers")
        end
        return
    end
    cell = cell or getCell()
    pose = pose or rec.lastPose
    if not (cell and pose) then return end
    local W = couplerReach(rec)
    local c, s = pose.dirX or 1, pose.dirY or 0
    rec.lcouplers = {}
    for k, sign in ipairs({ 1, -1 }) do
        local t = { x = pose.x + sign * W * c, y = pose.y + sign * W * s }
        local a, behavior
        if taken then
            a = adoptNear(cell, t, taken, Trucks.COUPLER_TYPE)
            if a then
                taken[a] = true
                pcall(function() behavior = a:getBehavior() end)
                if behavior then pcall(function() behavior:setBlockMovement(true) end) end
            end
        end
        if not a then a, behavior = spawnTruck(cell, t.x, t.y, pose.z or 0, Trucks.COUPLER_TYPE) end
        if a then rec.lcouplers[k] = { animal = a, behavior = behavior, vis = 1 } end
    end
    Trucks.spawnCabParts(rec, cell, pose, taken)
end

--------------------------------------------------------------------------
-- HER CAB'S INSIDE AND ITS TWO DOORS (Task 3.H W0, 2026-11-01; docs/LOCO_WALK_DESIGN.md). Built by
-- tools/make_loco_cab.py from the artist's set: the body's own cab shell now has open windows and
-- door openings, and these three models stand in it -- their own texture (a model carries one
-- material, her atlas is full), so their own entities, rigid on her body. They live in rec.lcouplers
-- as entries 3..5 (`fixed`), so everything that already walks her couplers -- the MP client's
-- owned list, its square repair and lost-part rebuild, the shields, the paused pin, the removal --
-- carries them with no code of its own.
--   along / lat: mesh metres off her origin -- along her nose (model -Y), across = model +X = her left,
--   world (dirY, -dirX) (x CAB_LAT_SIGN).
-- The doors stand SHUT for now (they swing in W3). They take the carbody's cut-away alpha, so the
-- inside goes with the carbody when she is cut away for a man standing behind her.
--------------------------------------------------------------------------
Trucks.CAB_PARTS = {
    { type = "rr_lcabint", along = 3.7397, lat = 0.0 },       -- the cab's centre (0, -3.7397)
    { type = "rr_ldoorf",  along = 4.7323, lat = 1.4580, door = "F" },    -- door F's hinge (+X, her left)
    { type = "rr_ldoorr",  along = 2.7464, lat = -1.4641, door = "R" },   -- door R's hinge (-X, her right)
    -- THE ENGINEER'S SWIVEL SEAT (owner, 2026-11-02): cushion, post, back and its two uprights, cut
    -- out of the inside by make_loco_cab.py, origin on the post's axis. It turns round with the man
    -- when the reverser is thrown (swivelYaw).
    { type = "rr_lseate",  along = 3.5709, lat = -1.1502, swivel = true },
}
Trucks.CAB = true           -- false = no cab parts (the openings then show daylight through her)
Trucks.CAB_LAT_SIGN = 1      -- model +X = world (dirY, -dirX) = her LEFT, the cars' frame (owner in game
                             -- 2026-11-01: the stand is on the right towards the short hood -- the artist's
                             -- -X). One build tried -1 over a mirrored set; both were wrong together.

-- A BROKEN DOOR IN ISO (Task 3.H W3, owner 2026-11-02): iso draws her old closed cab, its doors
-- painted on, and no door models -- so a door the zombies broke is shown by a BLACK PLATE in the
-- doorway's shape just outside the painted door (tools/make_glow_panes.py doorgap: the artist's leaf
-- rectangle, 6 mm off the wall's outer face, origin on the hinge like the door's). One animal per broken
-- door, iso only (under 3D the door model is simply gone, the doorway open), rigid on her.
Trucks.GAP_PARTS = {
    { type = "rr_lgapf", along = 4.7323, lat = 1.4580, door = "F" },
    { type = "rr_lgapr", along = 2.7464, lat = -1.4641, door = "R" },
}
Trucks.GAPS = true          -- false = no black plate (the broken door then still reads as painted in iso)

local function cabTypeSet()
    local out = {}
    for _, p in ipairs(Trucks.CAB_PARTS) do out[p.type] = true end
    for _, p in ipairs(Trucks.GAP_PARTS) do out[p.type] = true end
    return out
end
Trucks.CAB_TYPES = cabTypeSet()

-- swivelYaw(rec, dx, dy) -> the seat's facing: her heading, turned round with the reverser at the
-- driver's own rate (RR_Ride.FACE_TURN_DEG_S), on the real clock. The angle is kept RELATIVE to her
-- body (0 or pi), so a corner turns the seat with her at once and only the swivel is rate-limited.
-- The rule (Drive.faceSign + Drive.seatSwivel) is the one the man in it turns by, so the two agree --
-- on a connected client too, where rec.reverser is the server's for a train somebody else drives.
Trucks.SEAT_TURN_DEG_S = nil          -- nil = the driver's rate; 0 = snap
function Trucks.swivelYaw(rec, dx, dy)
    local Drive = RR.Drive
    if not (Drive and Drive.faceSign and Drive.seatSwivel and Drive.turnFacing) then return dx, dy end
    local sign = Drive.faceSign(rec.reverser, rec._seatSign)
    rec._seatSign = sign
    local target, pref = Drive.seatSwivel(sign)
    local now = getTimestampMs and getTimestampMs() or 0
    local dt = rec._seatT and (now - rec._seatT) / 1000 or 0
    if dt > 0.1 then dt = 0.1 end
    rec._seatT = now
    local rate = Trucks.SEAT_TURN_DEG_S
    if rate == nil then rate = (RR.Ride and RR.Ride.FACE_TURN_DEG_S) or 600 end
    rec._seatRel = Drive.turnFacing(rec._seatRel, target, dt, rate, pref)
    local a = math.atan2 and math.atan2(dy, dx) or math.atan(dy, dx)
    a = a + rec._seatRel
    return math.cos(a), math.sin(a)
end

local function cabPoint(rec, pose, part)
    local size = 0.7
    if rec.animal then pcall(function() size = rec.animal:getAnimalSize() end) end
    local S = (RR.Body.RENDER_MULT or 1.5) * size
    local c, s = pose.dirX or 1, pose.dirY or 0
    local u, w = part.along * S, part.lat * S * (Trucks.CAB_LAT_SIGN or 1)
    return (pose.x or 0) + u * c + w * s, (pose.y or 0) + u * s - w * c
end
Trucks.cabPoint = cabPoint

-- doorPose(rec, part, x, y, dx, dy) -> x, y, dx, dy: a cab door model turned by how far it is open
-- (RR_CarDoor.swingFacing -- the caboose's own swing, the same frame: model +X = her left) and shaken
-- under a blow (RR_DoorDamage's shake: across the shut leaf is along her, along the leaf across her).
-- The door's state is RR_LocoDoorsClient's (her unit, Task 3.H W3).
function Trucks.doorPose(rec, part, x, y, dx, dy)
    local L, D = RR.LocoDoorsClient, RR.CarDoor
    if not (part.door and L and L.pose and D and D.swingFacing) then return x, y, dx, dy end
    local spec, u, st = L.pose(rec, part.door)
    if not (spec and u) then return x, y, dx, dy end
    local fx, fy = D.swingFacing(dx, dy, u, spec)
    local sh = st and st.shake
    if sh and sh.on then
        local du, dw = sh.w or 0, (sh.u or 0) * (Trucks.CAB_LAT_SIGN or 1)
        x, y = x + du * dx + dw * dy, y + du * dy - dw * dx
        local a = math.rad(sh.a or 0)
        if a ~= 0 then
            local c, sn = math.cos(a), math.sin(a)
            fx, fy = fx * c - fy * sn, fx * sn + fy * c
        end
    end
    return x, y, fx, fy
end

-- ONLY UNDER A 3D RENDERER (owner, 2026-11-02): in iso her body is the old closed one (RR_LocoBody =
-- the pre-cab mesh, painted glass and doors -- tools/make_loco_cab.py --iso-body), so the inside, the
-- doors and the seat would be four animals nobody can see, each updated by the engine every frame and
-- pinned by us every tick. They exist while RR.View.caps().splitBody is true -- the same capability that
-- swaps her body for the open pieces (RR_BodyPieces) -- and poseCouplers builds / removes them the
-- moment the renderer changes (Viewpoint switches on a key). No RR_View = drawn (fail open, the old way).
-- Knob: Trucks.CAB_ISO = true keeps them in iso too.
Trucks.CAB_ISO = false
-- The meshes are lowered by PIECE_LIFT_MESH (make_loco_cab.py CAB_LOWERED), so this must stay true:
-- false draws the inside sunk 5 mesh metres (an A/B only).
Trucks.CAB_LIFT = true
Trucks.CAB_LOST = true          -- rebuild the cab parts when a chunk unload has taken one (2026-11-04)
function Trucks._size(rec)
    local size = 0.7
    if rec and rec.animal then pcall(function() size = rec.animal:getAnimalSize() end) end
    return size
end
function Trucks.cabWanted()
    if not Trucks.CAB then return false end
    if Trucks.CAB_ISO then return true end
    local V = RR.View
    if not (V and V.caps) then return true end
    local ok, c = pcall(V.caps)
    return ok and c and c.splitBody == true or false
end

function Trucks.removeCabParts(rec)
    if not (rec and rec.lcouplers) then return end
    for k = 3, 2 + #Trucks.CAB_PARTS do
        local c = rec.lcouplers[k]
        if c and c.animal then
            pcall(function() c.animal:setSceneCulled(true) end)
            pcall(function() c.animal:removeFromWorld() end)
            pcall(function() c.animal:removeFromSquare() end)
        end
        rec.lcouplers[k] = nil
    end
    rec._cabOn = false
end

function Trucks.spawnCabParts(rec, cell, pose, taken)
    if not (Trucks.CAB and rec and rec.animal and rec.lcouplers and cell and pose) then return end
    rec._cabOn = Trucks.cabWanted()
    if not rec._cabOn then return end
    rec._seatRel, rec._seatT = nil, nil        -- the seat comes in already turned the reverser's way
    for i, part in ipairs(Trucks.CAB_PARTS) do
        if AnimalDefinitions and AnimalDefinitions.getDef(part.type) then
            local x, y = cabPoint(rec, pose, part)
            local t = { x = x, y = y }
            local a, behavior
            if taken then
                a = adoptNear(cell, t, taken, part.type)
                if a then
                    taken[a] = true
                    pcall(function() behavior = a:getBehavior() end)
                    if behavior then pcall(function() behavior:setBlockMovement(true) end) end
                end
            end
            if not a then a, behavior = spawnTruck(cell, x, y, pose.z or 0, part.type) end
            if a then rec.lcouplers[2 + i] = { animal = a, behavior = behavior, vis = 1, fixed = part } end
        elseif not Trucks._cabWarned then
            Trucks._cabWarned = true
            print("[Railroader] RR_Trucks: " .. part.type .. " type not defined (a new model row needs a GAME"
                  .. " RESTART) -- her cab draws without its inside and doors")
        end
    end
end

-- Her iso door plates live in rec.lcouplers under the keys "gapF" / "gapR" (gapKey), so everything that
-- walks her couplers by pairs -- removeCouplers, the paused alpha pin, the orphan sweep's owned list, the
-- MP client's -- carries them with no code of its own; the index loops (1..2, 3..) never meet them.
local function gapKey(door) return "gap" .. tostring(door) end
Trucks.gapKey = gapKey

-- gapWanted(rec, part): iso (no door models), this process owns her doors, and that door is broken
function Trucks.gapWanted(rec, part)
    if not (Trucks.GAPS and Trucks.CAB) or Trucks.cabWanted() then return false end
    local L = RR.LocoDoorsClient
    if not (L and L.active and L.active() and L.isGone) then return false end
    return L.isGone(rec, part.door) == true
end

function Trucks.removeCouplers(rec)
    if not (rec and rec.lcouplers) then return end
    for _, c in pairs(rec.lcouplers) do
        if c.animal then
            -- the model before the object, as onRemove below explains
            pcall(function() c.animal:setSceneCulled(true) end)
            pcall(function() c.animal:removeFromWorld() end)
            pcall(function() c.animal:removeFromSquare() end)
        end
    end
    rec.lcouplers = nil
end

-- couplerTargets(rec, pose) -> front, rear: { x, y, dx, dy, vis }. Rigid on her axis unless
-- RR_Cars solved her joints THIS frame. Reused tables: this runs per frame.
local CPL_F = { x = 0, y = 0, dx = 1, dy = 0, vis = 1 }
local CPL_R = { x = 0, y = 0, dx = -1, dy = 0, vis = 1 }
function Trucks.couplerTargets(rec, pose)
    local W = couplerReach(rec)
    local x, y = pose.x or 0, pose.y or 0
    local c, s = pose.dirX or 1, pose.dirY or 0
    CPL_F.x, CPL_F.y, CPL_F.dx, CPL_F.dy, CPL_F.vis = x + W * c, y + W * s, c, s, 1
    CPL_R.x, CPL_R.y, CPL_R.dx, CPL_R.dy, CPL_R.vis = x - W * c, y - W * s, -c, -s, 1
    local stamp = rec._cplStamp
    local S = rec._poseSlots
    if stamp ~= nil and stamp ~= rec._cplSeen and S and rec.units and #rec.units > 1
       and RR.Cars and RR.Cars.headIndex then
        rec._cplSeen = stamp
        local hi = RR.Cars.headIndex(rec)
        local n = #rec.units
        local h = hi and S[hi]
        if h and h.hb then
            local hb = h.hb
            local close = Trucks.COUPLER_CLOSE
            if close == nil then close = (RR.ConsistPose and RR.ConsistPose.COUPLER_CLOSE) or 0 end
            local k = W - hb + close
            -- A JOINT WITH A WRECK (finding #13, owner 21.10): her coupler there stays rigid on her
            -- own axis -- her own end of her own body, wreck or not -- and is SHOWN, as the car's
            -- coupler beside it is (RR_Cars marks the joint wreckJoint each frame it solves).
            -- RR.Cars.WRECK_COUPLERS = false hides both (the 3.0 rc1 look).
            local wreckVis = (RR.Cars.wreckCouplerVis and RR.Cars.wreckCouplerVis()) or 1
            if hi > 1 and h.wreckJoint then
                CPL_F.vis = wreckVis
            elseif hi > 1 then
                -- the joint in front of her: on the sills' line, her sill + (W - hb + close) along it
                local fx, fy = x + hb * c, y + hb * s
                CPL_F.dx, CPL_F.dy = h.cfdx, h.cfdy
                CPL_F.x, CPL_F.y = fx + k * h.cfdx, fy + k * h.cfdy
                CPL_F.vis = h.vis or 1
            end
            if hi < n and S[hi + 1] and S[hi + 1].wreckJoint then
                CPL_R.vis = wreckVis
            elseif hi < n and S[hi + 1] then
                local rx, ry = x - hb * c, y - hb * s
                CPL_R.dx, CPL_R.dy = h.crdx, h.crdy
                CPL_R.x, CPL_R.y = rx + k * h.crdx, ry + k * h.crdy
                CPL_R.vis = S[hi + 1].vis or 1
            end
        end
    end
    return CPL_F, CPL_R
end

local function alphaAll(a, v)
    a:setAlphaAndTarget(0, v)
    a:setAlphaAndTarget(1, v)
    a:setAlphaAndTarget(2, v)
    a:setAlphaAndTarget(3, v)
end
local function blockMoveOn(b) b:setBlockMovement(true) end
local function writeXYZ(a, x, y, z) return truckPos(a, x, y, z) end

-- poseGaps(rec, pose, z, lift, lvl): build / remove / pin the plates (from poseCouplers)
function Trucks.poseGaps(rec, pose, z, lift, lvl)
    local cell = getCell and getCell()
    local BPc = RR.BodyPieces
    for _, part in ipairs(Trucks.GAP_PARTS) do
        local want = Trucks.gapWanted(rec, part)
        local key = gapKey(part.door)
        local cp = rec.lcouplers[key]
        if want and not cp and cell and AnimalDefinitions and AnimalDefinitions.getDef(part.type) then
            local x, y = cabPoint(rec, pose, part)
            local a, behavior = spawnTruck(cell, x, y, z, part.type)
            if a then
                cp = { animal = a, behavior = behavior, vis = 1, gap = part }
                rec.lcouplers[key] = cp
            end
        elseif not want and cp then
            local a = cp.animal
            if a then
                pcall(function() a:setSceneCulled(true) end)
                pcall(function() a:removeFromWorld() end)
                pcall(function() a:removeFromSquare() end)
            end
            rec.lcouplers[key] = nil
            cp = nil
        end
        local a = cp and cp.animal
        if a then
            local x, y = cabPoint(rec, pose, part)
            pcall(writeXYZ, a, x, y, z + lift)
            if BPc and BPc.holdLifted then BPc.holdLifted(a, lvl, x, y) end
            local dx, dy = pose.dirX or 1, pose.dirY or 0
            if faceWrite(cp, a, dx, dy) then
                pcall(setFace, a, dx, dy)
                faceDone(cp, a, dx, dy)
            end
            cp.vis = rec._cutAlpha or 1
            pcall(alphaAll, a, cp.vis)
            if cp.behavior then pcall(blockMoveOn, cp.behavior) end
            pcall(setShootableOff, a)
        end
    end
end

-- poseCouplers(rec, dt, pose): re-pin both. See the note above for who calls it and when.
function Trucks.poseCouplers(rec, dt, drawnPose)
    if not (rec and rec.lcouplers) then return end
    if not (Trucks.enabled and Trucks.COUPLERS) then Trucks.removeCouplers(rec); return end
    local pose = drawnPose or rec.lastPose
    -- the renderer changed: build or remove the cab parts (one compare a tick)
    local wantCab = Trucks.cabWanted()
    if pose and wantCab ~= (rec._cabOn == true) then
        if wantCab then Trucks.spawnCabParts(rec, getCell and getCell(), pose)
        else Trucks.removeCabParts(rec) end
        rec._cabOn = wantCab
    end
    if not pose then return end
    local f, r = Trucks.couplerTargets(rec, pose)
    local z = pose.z or 0
    for k = 1, 2 do
        local want = (k == 1) and f or r
        local cp = rec.lcouplers[k]
        local a = cp and cp.animal
        if a then
            if RR.MPClient and RR.MPClient.writeBody then
                RR.MPClient.writeBody(a, want.x, want.y, z)
            else
                pcall(writeXYZ, a, want.x, want.y, z)
            end
            -- a wreck's heading is written once per object, as the trucks' is (faceWrite)
            local frozen = rec.derailed
                and (not RR.MPClient or RR.MPClient.WRECK_FACING_ONCE ~= false)
            if (not frozen) or faceWrite(cp, a, want.dx, want.dy) then
                pcall(setFace, a, want.dx, want.dy)
                faceDone(cp, a, want.dx, want.dy)
            end
            cp.vis = want.vis
            pcall(alphaAll, a, want.vis)
            if cp.behavior then pcall(blockMoveOn, cp.behavior) end
            pcall(setShootableOff, a)
        end
    end
    -- the cab parts: rigid on her, facing as she does, at the carbody's cut-away alpha -- and STANDING
    -- pieceLift ABOVE HER (2026-11-02): their meshes are lowered by RR_Body.PIECE_LIFT_MESH like a body
    -- piece's, so under Viewpoint every vertex follows the terrain relief under itself, as her pieces' do
    -- (the inside took the relief under the cab's centre and its ceiling poked through her roof).
    -- Held from falling and handed the carrier-level square for their light (RR_BodyPieces.holdLifted).
    local vis = rec._cutAlpha or 1
    local cabLift = Trucks.CAB_LIFT and RR.Body.pieceLift and RR.Body.pieceLift(Trucks._size(rec)) or 0
    local BPc = RR.BodyPieces
    local lvl = BPc and BPc.carrierLevel and BPc.carrierLevel(rec.animal)
    -- while the dome burns, every cab model reads its light from the dome's own cell (BP.pinLight)
    local dmx, dmy, dmz
    if BPc and BPc.domeCell then dmx, dmy, dmz = BPc.domeCell(rec) end
    -- A CAB PART A CHUNK UNLOAD TOOK NEVER CAME BACK (owner, 2026-11-04: both doors and the inside gone
    -- after a walk to the caboose and back). They stand pieceLift ABOVE her, the engine drops a lifted
    -- animal with its chunk, and nothing rebuilt them -- the bogies are on the rails and come back by
    -- themselves. The body pieces' rule (RR_BodyPieces: off every moving list of its column on
    -- LOST_CHECKS checks in a row) now covers the cab parts too: the set is rebuilt in place.
    local check = false
    if Trucks.CAB_LOST and BPc and BPc.inWorld and rec._cabOn then
        rec._cabLostTick = (rec._cabLostTick or 0) + 1
        if rec._cabLostTick >= (BPc.LOST_EVERY or 30) then rec._cabLostTick = 0; check = true end
    end
    local cabLost = false
    for k = 3, 2 + #Trucks.CAB_PARTS do
        local cp = rec.lcouplers[k]
        if check then
            local there = cp and cp.animal and BPc.inWorld(cp.animal)
            if cp == nil or cp.animal == nil or there == false then
                rec._cabLostChecks = (rec._cabLostChecks or 0) + 1
                if rec._cabLostChecks >= (BPc.LOST_CHECKS or 2) then cabLost = true end
                break
            elseif k == 2 + #Trucks.CAB_PARTS then
                rec._cabLostChecks = 0
            end
        end
    end
    if cabLost then
        rec._cabLostChecks = 0
        Trucks.cabRebuilt = (Trucks.cabRebuilt or 0) + 1
        print("[Railroader] RR_Trucks: a cab part (inside / door / seat) left the world -- rebuilding them (#"
              .. Trucks.cabRebuilt .. ")")
        Trucks.removeCabParts(rec)
        Trucks.spawnCabParts(rec, getCell and getCell(), pose)
    end
    for k = 3, 2 + #Trucks.CAB_PARTS do
        local cp = rec.lcouplers[k]
        local a = cp and cp.animal
        if a and cp.fixed then
            local x, y = cabPoint(rec, pose, cp.fixed)
            if RR.MPClient and RR.MPClient.writeBody then
                RR.MPClient.writeBody(a, x, y, z + cabLift)
            else
                pcall(writeXYZ, a, x, y, z + cabLift)
            end
            if BPc and BPc.holdLifted then BPc.holdLifted(a, lvl, x, y) end
            if dmx and BPc.pinLight then BPc.pinLight(a, lvl, x, y, dmx, dmy, dmz) end
            local dx, dy = pose.dirX or 1, pose.dirY or 0
            local frozen = rec.derailed
                and (not RR.MPClient or RR.MPClient.WRECK_FACING_ONCE ~= false)
            if cp.fixed.swivel and not frozen then dx, dy = Trucks.swivelYaw(rec, dx, dy) end
            if cp.fixed.door then
                -- W3: the door swings (on a wreck too: it is a door, not a part of her frame)
                local nx, ny
                nx, ny, dx, dy = Trucks.doorPose(rec, cp.fixed, x, y, dx, dy)
                if nx ~= x or ny ~= y then
                    x, y = nx, ny
                    if RR.MPClient and RR.MPClient.writeBody then RR.MPClient.writeBody(a, x, y, z + cabLift)
                    else pcall(writeXYZ, a, x, y, z + cabLift) end
                end
            end
            if (not frozen) or faceWrite(cp, a, dx, dy) then
                pcall(setFace, a, dx, dy)
                faceDone(cp, a, dx, dy)
            end
            -- a door the zombies broke is GONE (the caboose's rule): held at alpha 0, the doorway open
            local pv = vis
            if cp.fixed.door and RR.LocoDoorsClient and RR.LocoDoorsClient.isGone
               and RR.LocoDoorsClient.isGone(rec, cp.fixed.door) then pv = 0 end
            cp.vis = pv
            pcall(alphaAll, a, pv)
            if cp.behavior then pcall(blockMoveOn, cp.behavior) end
            pcall(setShootableOff, a)
        end
    end
    Trucks.poseGaps(rec, pose, z, cabLift, lvl)
end

-- pinCouplers(rec): the paused half of the anti-cull pin, at the visibility last given.
function Trucks.pinCouplers(rec)
    if RR.BodyPieces and RR.BodyPieces.pin then pcall(RR.BodyPieces.pin, rec) end
    if not (rec and rec.lcouplers) then return end
    for _, cp in pairs(rec.lcouplers) do
        if cp.animal then pcall(alphaAll, cp.animal, cp.vis or 1) end
    end
end

--------------------------------------------------------------------------
-- onRemove: despawn the pair (from TrainEntity.clear / derail teardown / respawn).
--------------------------------------------------------------------------
function Trucks.onRemove(rec)
    -- Task 3.G item 1: her body pieces live and die with the trucks -- ABOVE the early return,
    -- or a record with no trucks (Trucks.enabled false) would keep its pieces (harness_bodypieces)
    if RR.BodyPieces and RR.BodyPieces.onRemove then pcall(RR.BodyPieces.onRemove, rec) end
    if not (rec and rec.trucks) then return end
    for _, t in ipairs(rec.trucks) do
        if t.animal then
            -- The MODEL first (see sweepOrphans for the chain): removeFromWorld takes the
            -- object out of currentCell.getObjectList(), which is the list sceneCullAnimals
            -- walks -- after that nothing will ever call setSceneCulled on it and
            -- ModelManager keeps drawing it. A bogie removed the old way left its mesh
            -- standing on the rails.
            if RR.BodyPieces and RR.BodyPieces.forget then pcall(RR.BodyPieces.forget, t.animal) end
            pcall(function() t.animal:setSceneCulled(true) end)
            pcall(function() t.animal:removeFromWorld() end)
            pcall(function() t.animal:removeFromSquare() end)
        end
    end
    rec.trucks = nil
    Trucks.removeCouplers(rec)
end

--------------------------------------------------------------------------
-- sweepOrphans: remove stray rr_truck animals no live loco owns.
--
-- A truck is a real IsoAnimal, so PZ saves and reloads it whether we want that or not --
-- and on reload nothing re-pins it, so it would sit in the world where the loco used to
-- be while a fresh pair spawns under the real one. We cannot stop the engine persisting
-- them; we can refuse to adopt them. Anything of our type that is not in a current
-- rec.trucks pair is garbage, including everything a pre-3.C save has never heard of.
-- Called from RR_TrainEntity.reacquire (on load and on the periodic scan), like the
-- collider's sweep.
--------------------------------------------------------------------------
function Trucks.sweepOrphans()
    local cell = getCell()
    if not cell then return 0 end
    local list = cell:getAnimals()
    if not list then return 0 end

    local owned = {}
    local active = (RR and RR.TrainEntity and RR.TrainEntity.active) or {}
    for _, rec in ipairs(active) do
        if rec.trucks then
            for _, t in ipairs(rec.trucks) do
                if t.animal then
                    local id; pcall(function() id = t.animal:getAnimalID() end)
                    if id then owned[id] = true end
                end
            end
        end
        for _, c in pairs(rec.lcouplers or {}) do
            if c.animal then
                local id; pcall(function() id = c.animal:getAnimalID() end)
                if id then owned[id] = true end
            end
        end
    end

    local n = 0
    for i = 0, list:size() - 1 do
        local a = list:get(i)
        local ty; pcall(function() ty = a:getAnimalType() end)
        if ty == Trucks.TYPE or ty == Trucks.COUPLER_TYPE or (ty and Trucks.CAB_TYPES[ty]) then
            local id; pcall(function() id = a:getAnimalID() end)
            if not (id and owned[id]) then
                -- DROP THE MODEL BEFORE THE OBJECT, or the sweep leaves behind exactly what
                -- it was written to clear (owner's symptom, 2026-08-17):
                --   sceneCullAnimals() walks currentCell.getObjectList()  (IsoWorld:2536)
                --   removeFromWorld() -> getObjectList().remove(this)     (IsoAnimal:1234)
                --   setSceneCulled(true) -> ModelManager.Remove          (IsoGameCharacter:1893)
                -- An object out of the world is never visited by the culler again, so its
                -- model is never unregistered and goes on being drawn with nothing behind it.
                pcall(function() a:setSceneCulled(true) end)
                pcall(function() a:removeFromWorld() end)
                pcall(function() a:removeFromSquare() end)
                n = n + 1
            end
        end
    end
    if n > 0 then print("[Railroader] trucks: swept " .. n .. " orphaned truck(s) / coupler(s)") end
    if RR.BodyPieces and RR.BodyPieces.sweepOrphans then pcall(RR.BodyPieces.sweepOrphans) end
    return n
end

--------------------------------------------------------------------------
-- Console: turn the whole thing on or off on a live world, both halves. Off despawns
-- every pair (the next tick would anyway); on builds one under each loco immediately, so
-- the switch does not wait for a reload. The point of it is A/B: look at a corner with
-- the trucks articulated and again with them off, without restarting.
--------------------------------------------------------------------------
function Trucks.setEnabled(v)
    Trucks.enabled = v and true or false
    local active = (RR and RR.TrainEntity and RR.TrainEntity.active) or {}
    for _, rec in ipairs(active) do
        if Trucks.enabled then Trucks.onSpawn(rec) else Trucks.onRemove(rec) end
    end
    if not Trucks.enabled then Trucks.sweepOrphans() end
    print("[Railroader] truck articulation " .. (Trucks.enabled and "ON" or "off")
          .. " (" .. #active .. " loco(s))")
end

--------------------------------------------------------------------------
-- Console: is the articulation actually doing anything? Prints each truck's yaw
-- against the carbody -- 0 on a straight, and it should swing several degrees either
-- side while a corner passes under the loco.
--------------------------------------------------------------------------
-- The PEAK column is the tuning instrument: drive a corner, then call this. It is the
-- largest yaw either truck reached since the last report, so it says whether the clamp is
-- what you are looking at (peak == MAX_YAW_VS_BODY, the corner is being absorbed) or the
-- geometry is (peak below it, the rails never asked for that much). Reading it resets it.
function Trucks.report()
    local active = (RR and RR.TrainEntity and RR.TrainEntity.active) or {}
    print(string.format("[Railroader] trucks: enabled=%s, %d loco(s); clamp %.1f deg vs body, "
          .. "chase %.0f deg/tile (floor %.0f deg/s)",
          tostring(Trucks.enabled), #active, RR.Truck.MAX_YAW_VS_BODY,
          RR.Truck.YAW_PER_TILE, RR.Truck.MIN_YAW_RATE))
    print(string.format("  facing: check every %d tick(s), tolerance %.1f deg, %d correction(s) made;"
          .. " models handed back by a cull and re-told at once %d (UNCULL_CHECK=%s)",
          Trucks.FACING_CHECK_FRAMES or 0, Trucks.FACING_TOLERANCE or 0, Trucks.facingFixes or 0,
          Trucks.uncullWrites or 0, tostring(Trucks.UNCULL_CHECK)))
    print(string.format("  still frames (standing, both trucks settled): %d held, %d full poses%s",
          Trucks.stillSkips or 0, Trucks.stillFull or 0, Trucks.STILL and "" or "  (Trucks.STILL off)"))
    for i, rec in ipairs(active) do
        local pose = rec.lastPose
        local bh = pose and RR.Geom.heading2d(0, 0, pose.dirX or 0, pose.dirY or 0)
        local n = rec.trucks and #rec.trucks or 0
        print(string.format("  loco #%d: %s, %d truck(s), speed %.2f m/s%s",
              i, tostring(rec.label or rec.routeId), n, rec.speed or 0,
              rec.derailed and " [DERAILED -- rigid]" or ""))
        -- SIZE, and it is here because a report of "one truck is bigger" could not be
        -- answered without it (owner, 2026-08-15). Every rr_ type declares
        -- minSize = maxSize, and every comment in this mod says the live size is that
        -- number -- but AnimalData.getMaxSize() returns `adef.maxSize * the maxSize
        -- GENE's allele` (:1751), and our three types inherit the cow's gene list, so
        -- the declared value is only a BASE. Each animal rolls its own allele in
        -- 0.85..0.95, and a truck is rebuilt (hence re-rolled) on every load. Print
        -- what the engine actually has, beside what the definition asked for.
        local locoSize
        if rec.animal then pcall(function() locoSize = rec.animal:getAnimalSize() end) end
        if locoSize then
            print(string.format("    size: body %.4f (declared 0.7, ratio %.3f)",
                  locoSize, locoSize / 0.7))
        end
        if rec.trucks and bh then
            for k, t in ipairs(rec.trucks) do
                local ts
                if t.animal then pcall(function() ts = t.animal:getAnimalSize() end) end
                print(string.format("    truck %s: yaw vs body %+6.2f deg   (peak since last report %5.2f)"
                      .. "   size %s%s",
                      k == 1 and "front" or "rear ",
                      t.heading and RR.Truck.yawVsBody(bh, t.heading) or 0,
                      t.peakYaw or 0,
                      ts and string.format("%.4f", ts) or "?",
                      (ts and locoSize) and string.format(" (%.1f%% of the body)", ts / locoSize * 100) or ""))
                -- ...AND THE SAME QUESTION PUT TO THE MODEL, which is the column that was
                -- missing when a bogie stood visibly folded under a wreck and every number
                -- above it read healthy. The line above is OUR heading; this one is the
                -- AnimationPlayer's own angle against the heading we mean to have written.
                -- On a locomotive that is being drawn it must read ~0; anything above
                -- FACING_TOLERANCE is the model disagreeing with us and is the defect.
                -- "model unread" is not a fault by itself: a truck whose model the scene
                -- cull has taken away has no animation player to ask.
                if t.animal and t.heading then
                    local dx, dy = RR.Truck.dirFrom(t.heading)
                    local off = faceDrift(t.animal, dx, dy)
                    print(string.format("             model %s   (landed=%s, wrote-to-this-object=%s)",
                          off and string.format("%5.2f deg off our heading", off) or "unread",
                          tostring(t._facingLanded and true or false),
                          tostring(t._faceAnimal == t.animal)))
                end
                t.peakYaw = 0
            end
        end
        -- her couplers (2026-09-27): where they stand and how visible -- "her knuckle stands in
        -- the air on a node" and "it faded as designed" look alike from outside the game
        if rec.lcouplers then
            for k = 1, 2 do
                local cp = rec.lcouplers[k]
                local a = cp and cp.animal
                local ax, ay
                if a then pcall(function() ax, ay = a:getX(), a:getY() end) end
                print(string.format("    coupler %s: %s  visibility %.2f",
                      k == 1 and "front" or "rear ",
                      ax and string.format("at (%.2f, %.2f)", ax, ay) or "MISSING",
                      (cp and cp.vis) or 0))
            end
            for k = 3, 2 + #Trucks.CAB_PARTS do
                local cp = rec.lcouplers[k]
                local part = Trucks.CAB_PARTS[k - 2]
                local a = cp and cp.animal
                local ax, ay, wx, wy
                if a then pcall(function() ax, ay = a:getX(), a:getY() end) end
                if rec.lastPose then wx, wy = cabPoint(rec, rec.lastPose, part) end
                print(string.format("    cab part %-10s: %s  visibility %.2f%s", part.type,
                      ax and string.format("at (%.2f, %.2f)", ax, ay) or "MISSING", (cp and cp.vis) or 0,
                      (ax and wx) and string.format(", %.2f off where it belongs", math.sqrt((ax - wx) ^ 2 + (ay - wy) ^ 2)) or ""))
            end
        else
            print(string.format("    couplers: none (COUPLERS=%s; a missing rr_lcoupler type needs a game restart)",
                  tostring(Trucks.COUPLERS)))
        end
    end
end

-- Shared with RR_BodyPieces (Task 3.G item 1): one spawn (the shield, the AI brake, the size) and
-- one facing bookkeeping, not a copy of either.
Trucks._spawn     = spawnTruck
Trucks._faceWrite = faceWrite
Trucks._faceDone  = faceDone

RR = RR or {}
RR.Trucks = Trucks
print("[Railroader] RR_Trucks.lua: loaded OK (RR.Trucks.report() = truck yaw vs body AND vs the drawn model; "
      .. "RR.Trucks.setEnabled(false) = A/B against the old rigid look).")

return Trucks
