--***********************************************************************
-- Railroader / RR_Cars  --  cars behind the locomotive, in SINGLEPLAYER (Task 3.B-1)
--
-- WHAT IT DOES. A singleplayer record used to be a locomotive and nothing else. This file
-- gives it the same shape the server has had since the multiplayer merge: `rec.units`, a
-- head plus trailing units, each unit riding the SAME route at `rec.distance - offset`.
-- It spawns, poses, persists, re-binds and sweeps the car animals; the locomotive's own
-- pipeline (RR_TrainEntity) is untouched except for the calls into here.
--
-- ONE RULE, TWO ADAPTERS. Where a unit rides, how far behind the one in front it couples,
-- its wheelbase and where an open route end stops the train are RR_Consist's -- the pure
-- module RR_ServerTrain already stands on. This file and the server each DUPLICATE the
-- adapter (spawn an animal, write a pose) and neither carries the rule. The project's shape
-- for the eighth time (RR_Calib, RR_Wreck.derailPose, RR_Engine.startAdvance, RR_API, ...).
--
-- WHAT 3.B-1 IS AND IS NOT. The owner's phase table: a car RIDES -- no break on a curve, no
-- running into the locomotive, and a reload brings the consist back. It is NOT coupling as a
-- mechanic (a timed action, the train's mass in RR_Drive -- 3.B-2), the collider, crush and
-- obstacle sweep knowing about the car (3.B-2), a hold (3.B-3), an interior or art. In 3.B-1
-- the car is scenery: you walk through it, a zombie is not run over by it, a fence it
-- reverses into stays standing. The one physical fact it does carry is the route end: a
-- train backing to a buffer stops when the LAST unit's centre gets there (RR_Consist
-- .tailOffset), exactly the rule a bare locomotive has always had.
--
-- THE NODE (2026-09-15, owner's pick after the whole-net measurement). The fixed offset is
-- where a unit IS; where it is DRAWN comes from shared RR_ConsistPose:
--   * the car's TRUCKS are their own entities and stand on the rails (as the 800's do);
--   * the car's BODY may be turned over them so its end sills close up SIDEWAYS, never moving
--     along the track (a first, optimizing version made the car surge and stall -- see
--     RR_ConsistPose's header);
--   * the COUPLERS are their own entities and FADE OUT on a node, where they would have to
--     swing, and come back on the straight ("способ 1").
-- `RR.Consist.COUPLE_PIN` (live) scales the sideways correction: 0 = rigid, 1 = ends closed
-- sideways, 0.5 shipped (the owner's pick in game). The locomotive is never moved.
--
-- PERSISTENCE. A car is a real IsoAnimal, so PZ saves it with its chunk, and IsoAnimal.save
-- writes its `animalId` (IsoAnimal.java:1317) -- so the car is found again BY ID. The
-- composition is the head's `rrConsist` (RR_Consist.encode, the server's own key: one save
-- format in both modes), written only when it changes. Each car also carries `rrCarOf`, the
-- head's id, which is what lets the orphan sweep tell a car WAITING for a locomotive whose
-- chunk has not streamed in from a car nobody owns -- the cab locker's lesson, "an unloaded
-- chunk is not evidence of loss", in the other direction. Trucks and couplers are NEVER
-- persisted: they are rebuilt from the car, and whatever the engine saved of them is swept.
--
-- MULTIPLAYER: the OWNING half stands down. On a connected client the cars are the SERVER's
-- animals; nothing here may spawn, bind, save or sweep them. SINCE STEP 4a (2026-09-21) the
-- DRAWING half is shared: Cars.draw is called by RR_MPClient's render pass and draws a car
-- exactly as singleplayer does -- trucks and couplers as the client's own entities, ConsistPose,
-- the fade, `f` -- with the client's own body writer. The server still poses car bodies rigidly
-- (it draws nothing; the client's drawn pose is written over its replica).
--
-- 3.B-2 PART 1 -- THE CAR IS A BODY (2026-09-16; owner's decisions taken first, all six).
-- A car is now something the four sweeps see: RR_ObstacleSweep scans the LEADING unit of
-- the move (the last car when reversing), RR_Crush runs over what is under ANY unit,
-- RR_Collider.ejectIntruders walls off every unit, RR_ParkedWall lays blockers round every
-- standing unit. None of them reads a car's numbers from this file: they walk
-- RR_Body.trainUnits / trainPose / trainGauge, and this file's whole contribution is to keep
-- `u.rigid` -- the NOMINAL pose, square on the rails at the unit's own distance -- written
-- every tick. That is the PHYSICAL pose by the owner's decision (5): the DRAWN pose (`u.pose`,
-- moved sideways by COUPLE_PIN on a node) is for the eye and nothing physical reads it.
--
-- A CAR HAS A CONDITION AND CAN DERAIL (owner's decision (3-4), his own wording in
-- RR_Wreck.cascade's header). `u.condition` (1.0 new) is debited by every strike the car
-- itself makes, exactly as the locomotive's is (`Cars.debit` is the one place either is
-- written from a sweep). A HARD strike at/above 8 m/s puts the striking unit off the rails
-- -- the locomotive by her own deterministic rule, a car by the same threshold
-- (RR_Wreck.CASCADE.CAR_V0) -- and then walks down the train, each next unit rolling a
-- speed ramp shrunk by DECAY (RR_Wreck.cascade). A derailed car is
-- FROZEN at RR_Wreck.derailPose of its rigid pose (`u.wreck`, persisted on the car's own
-- animal, like the locomotive's on hers), its trucks ride rigidly with it, the couplers at
-- its joints hide, and THE TRAIN IS STUCK: RR_TrainEntity refuses to advance the distance
-- while any car is derailed, because a wreck in the consist is still coupled to it. The way
-- back in this slice is the console (`RR.Cars.rerail()`) or taking the car off
-- (`RR.Cars.deleteLast()` since sub-step 3a, which deletes it; detach() uncouples it into a
-- standing cut and refuses a wreck -- that is sub-step 3f); putting a CAR back on the rails
-- by the Task 2.M procedure is not built and is named as open in ROADMAP.
--
-- PERSISTENCE OF THE NEW STATE lives on the CAR animal, not on the head's `rrConsist`:
-- `rrCarCond`, and `rrCarDerailed` + `rrCarWX/WY/WZ/WDX/WDY`. The composition key stays the
-- shared codec (the server reads it), so a save written under this build is still readable
-- by the server -- which since 4c reads and writes the wreck keys too (RR_Consist.readUnit /
-- writeUnit), and puts them on the wire for the MP client (`c` / `w`, RR_Consist.encodeWire).
--
-- THE SERVER HALF (RR_ServerCollision) IS NOT CHANGED BY ANY OF THIS, and the difference is
-- written down rather than left to be rediscovered: there, only the collider chain is per
-- unit; crush, ejectZombies and obstacle still read the head's pose, there is no car
-- condition, and no cascade. A car on a dedicated server is still scenery.
--
-- 3.B-2 PART 2, STEPS 1-2 -- THE TRAIN HAS A MASS, AND A DEAD CAR HOLDS IT (2026-09-17;
-- owner's decisions, taken first). (1) `Cars.mass(rec)` is the consist's kg -- hers
-- (RR_Drive.C.MASS, never copied) plus every car's kind mass (RR_Consist.KINDS[*].mass,
-- tonnes; the dummy is an empty caboose, 25 t) -- summed by the pure RR_Consist.trainMass and
-- handed to Drive.step as `controls.mass`, a pure input beside tractionMult. Mass touches
-- ACCELERATION only, never V_MAX: four cars are slower to start and slower to stop, not slower
-- on the flat. (2) A car whose condition has reached 0 is DEAD (`Cars.dead(rec)` names the
-- first one) and holds the train exactly as a wrecked one does -- RR_TrainEntity refuses to
-- advance the distance, with its own halo (IGUI_RR_CarDead) so the player is told to REPAIR
-- rather than to lift. The WRENCH repairs a car (+0.05 a pass, the same point off the tool,
-- from the ground within reach of the CAR's hull -- defect (AQ) applies, never from the cab);
-- the TAPE refuses on a car, by a row in the pure RR_Repair table and not by a branch here.
-- `Cars.repair(rec, i, gain)` is the one place a repair writes a car's condition from, beside
-- `Cars.debit`. What a dead car does NOT do yet: it cannot be cut off (coupling/uncoupling is
-- step 3), so the whole train waits for the wrench.
--
-- THE SERVER HALF, AGAIN: RR_ServerTrain builds Drive.step's controls WITHOUT a mass (the
-- train on a server is as light as a bare locomotive, whatever is behind her), carries no
-- car condition, and therefore no dead car. Written into its own call site as well.
--
-- 3.B-2 PART 2, SUB-STEP 3a -- A CUT (2026-09-18). A record whose unit 1 is itself a car -- a
-- standing cut, client/RR_Cuts -- is posed, bound, pinned and swept by the same code as the
-- cars of a train: `Cars.headIndex(rec)` is nil for it (1 for a bare locomotive, wherever she
-- stands in a train since 3g), and everything below that walks "the cars of a record" skips it. The orphan sweep's list of owners is
-- RR_Body.records (trains AND cuts), and a car whose `rrCarOf` names a cut nobody has adopted
-- yet waits for it like a car waiting for its locomotive. detach() no longer deletes: it is
-- RR.Cuts.split(n - 1), and deleteLast() is the old behaviour under an honest name.
--
-- 3.B-2 PART 2, SUB-STEP 3c -- COUPLING ON CONTACT (2026-09-18). A train that backs onto a
-- standing cut takes it on (RR_Cuts.meet, from RR_TrainEntity's tick). What this file lends it:
-- `debit` (a rough coupling wears BOTH units at the joint, and a strike on a cut wears the car
-- it hit), `derailUnit` over the cut's own record (a hard strike puts the cut's first car off,
-- with RR_Wreck.cascade walking INTO the cut), `tagOwner` + `persist` (the atomic hand-over back
-- the other way), and `mass`, which now reads a cut's first car as a car. The server does none
-- of it (step 4; written at RR_ServerTrain.setConsist).
--
-- 3.B-2 PART 2, SUB-STEP 3e -- A TRAIN WANTS THE TRAIN-HANDLING PERMIT (2026-09-18). With a car
-- on (RR_TrainEntity.hasCars: any unit `isCar` answers true for) and a driver who does not hold
-- RR_Training.mayConsist (RR_Ride.mayConsist -> RR_Licence), RR_TrainEntity's tick hands
-- RR_Engine.maxNotch env.cars / env.consist and the throttle takes no position; the starter,
-- the reverser and the brake all still work, and uncoupling needs no permit at all. Server: not
-- yet (step 4; written at RR_ServerTrain.setConsist).
--
-- STEP 4, SUB-STEP 4a-0 -- THIS FILE IS AN ADAPTER NOW (2026-09-21). Every rule in it that never
-- touched the engine moved to shared/Railroader/RR_Train.lua, unchanged: headIndex / isCar /
-- carNumber, wrecked, dead, mass, conditionOf, debit / debitTrain, repair, sideOf, travelVec,
-- derailUnit, hardImpact / runOffEnd (the cascade) and rerailUnit. The reason is the second
-- caller -- the dedicated server, sub-steps 4a-4c -- and the four times this project has paid
-- for a rule fixed in a client file and missing from the server one. EVERY `RR.Cars.*` NAME AND
-- SIGNATURE IS STILL HERE (RR_TrainEntity, RR_Cuts, RR_ObstacleSweep, the menus, the re-railing
-- actions and add-ons call them); each is a thin wrapper that hands RR_Train this process's
-- side effects as one table, `IO` below: the save (persistUnit), the dice (ZombRandFloat),
-- sound, the console line, the re-railing job in a car's modData, how a rigid pose is built,
-- and the live ZIGZAG knob. What is LEFT here is what only a client can do: spawn, bind, pose
-- and sweep the animals, the parts, alpha, the console.
--
-- Console:  RR.Cars.help()   .attach([kind])   .detach()   .deleteLast()   .report()   .rerail()
--***********************************************************************

print("[Railroader] RR_Cars.lua: loading...")
require("Railroader/RR_Train")          -- the pure rules this file is the adapter of (4a-0)
require("Railroader/RR_Consist")
require("Railroader/RR_ConsistPose")
require("Railroader/RR_Drive")          -- the locomotive's own mass, read and never copied (3.B-2 part 2)
require("Railroader/RR_Spline")
require("Railroader/RR_Body")
require("Railroader/RR_Truck")

RR = RR or {}
local Cars = {}
local Train = RR.Train

-- THIS PROCESS'S SIDE EFFECTS, handed to RR_Train as the last argument of any rule that needs
-- one (RR_Train's header lists them). Filled in below, next to the locals each entry wraps; a
-- wrapper only reads it when it is CALLED, by which time the file has loaded.
local IO = {}

Cars.KIND       = "car_bx40"   -- what attach() couples by default (RR_Consist.KINDS)
Cars.enabled    = true
Cars.PARTS      = true        -- trucks and couplers as their own entities (false = body only)
-- A CASCADE FOLDS THE TRAIN LIKE AN ACCORDION (owner, in game 2026-09-16: *"при сходе
-- нескольких вагонов надо поворачивать их не на одинаковый угол, а на отражённый в другую
-- сторону -- чтобы они строились гармошкой"*). Every derailed unit is shoved and yawed by
-- RR_Wreck's one offset and one angle, but the SIDE alternates by the unit's index --
-- odd units (the locomotive is 1) to the right of travel, even ones to the left -- so
-- however many come off and whichever end the strike came from, neighbours fold against
-- each other. false = every wreck to the right, the locomotive's own way.
Cars.ZIGZAG     = true
Cars.BIND_EVERY = 1.0         -- s between attempts to bind cars that have not streamed in
Cars.V_ATTACH   = 0.05        -- m/s: she must be standing to have a car put behind her
-- HOW A STANDING CUT IS DRAWN (Task 3.B-2 part 2 sub-step 3a; risk 2 of ROLLING_STOCK_DESIGN
-- 9.4, DECIDED BY MEASUREMENT, 2026-09-18). The hypothesis going in was "a cut does not roll,
-- so draw it rigid" -- and the measurement said no. Loco + three cars on a 45-degree kink,
-- every 0.05 tile over 200 tiles, split at joint 1 and at joint 2, the cut drawn rigid (pin 0)
-- against the train's own COUPLE_PIN (0.5):
--   * the JUMP at the moment of the split (every end sill of every cut car, drawn in the train
--     vs drawn as a cut) is the same either way at worst -- 1.68 tiles at joint 1, 0.66 at
--     joint 2 -- because it is the first car losing its share of the joint in front, which no
--     pin can give back (p95 0.93 rigid / 1.17 pinned at joint 1, 0.61 / 0.60 at joint 2);
--   * the joint INSIDE a cut of two or more standing across a node opens 2.62 tiles sideways
--     rigid (p95 2.42) and 1.61 pinned (p95 1.29) -- half.
-- So a cut is drawn exactly as a train is: nil here means RR.Consist.COUPLE_PIN, live. A number
-- overrides it for the cut alone (0 = rigid), for an A/B. Its first car is the reference
-- ConsistPose never moves, as she is in a train. Physics never reads any of it (u.rigid).
Cars.CUT_PIN    = nil
Cars._breeds    = {}
-- THE LEDGER (MP run 4, finding #19, 2026-10-22): every part this process built (spawnPart), keyed by
-- its animal, until despawn takes it out. The world walks (sweepOrphans, RR_MPClient's part sweep) can
-- only see an animal that is still in the cell's list -- and a part the ENGINE took out of the world
-- (a chunk unload: IsoChunk.removeFromWorld calls removeFromWorld and never setSceneCulled, so the
-- model stays registered) is in no list at all while its model goes on being drawn. The ledger is the
-- one list that still has it. sweepLedger() despawns every entry no record and no stash holds.
Cars.ledger       = {}
Cars.ledgerSwept  = 0
Cars.LEDGER_SWEEP = true      -- live: false = no ledger sweep (the 3.0 rc1 behaviour, for an A/B)
Cars.partSteals   = 0         -- a car's set taken over from another record that held the same car

local MD_CAR  = RR.Consist.MD_CAR   -- "rrCar": on the CAR animal, this is one of ours (4a: named in RR_Consist)
local MD_HEAD = RR.Consist.MD_OF    -- "rrCarOf": on a CAR or PART animal, the head's (or a cut's) animal id
local MD_PART = "rrCarPart"   -- on a truck / coupler animal
-- (a car's OWN state -- rrCarCond, rrCarDerailed, rrCarW* -- is named and written by
-- RR_Consist.writeUnit / readUnit since 4a-0; this file keeps no second copy of those names)

--------------------------------------------------------------------------
-- Per-tick writes: named functions through pcall(f, args), no per-frame closure (v1.0.1).
--------------------------------------------------------------------------
-- ONE ENGINE CALL FOR A POSITION (2026-11-05, the cars' draw on the move: three calls a part a frame).
-- IsoMovingObject.setPosition(float, float, float) is setX, setY, setZ in that order (read in the live jar:
-- setPosition(FFF)V sits beside (FF)V and (Vector2)V). Which overload Kahlua binds for three numbers is
-- asked of the engine ONCE, on a real object: its z is moved half a level off first, so a binding that
-- took two of the three numbers cannot pass; the answer stands for the session. Anything that fails --
-- no such method (a test stub), a throw, a wrong read-back -- is the three calls, as before.
-- Cars.SET_POSITION = false -> the three calls always (for an A/B).
Cars.SET_POSITION = true
Cars._posMode = nil          -- nil = not asked yet; "one" = setPosition; "three" = setX / setY / setZ
local function posProbe(a, x, y, z)
    a:setZ(z + 0.5)
    a:setPosition(x, y, z)
    local gx, gy, gz = a:getX(), a:getY(), a:getZ()
    return math.abs(gx - x) < 1e-3 and math.abs(gy - y) < 1e-3 and math.abs(gz - z) < 1e-3
end
local function writePos(a, x, y, z)
    local m = Cars._posMode
    if m == "one" and Cars.SET_POSITION ~= false then a:setPosition(x, y, z); return end
    if m == nil and Cars.SET_POSITION ~= false then
        local ok, good = pcall(posProbe, a, x, y, z)
        Cars._posMode = (ok and good) and "one" or "three"
        print("[RR.Cars] a part's position is written with " .. ((Cars._posMode == "one")
            and "ONE call (IsoMovingObject.setPosition)" or "three calls (setX / setY / setZ)"))
        if Cars._posMode == "one" then return end
    end
    a:setX(x); a:setY(y); a:setZ(z)
end
-- the same writer for every other per-frame part of ours (RR_BodyPieces' pieces, her trucks and couplers in
-- RR_Trucks, the inside set, the cut-away's parts): all IsoAnimals, so the one answer holds for them. Raw --
-- the caller pcalls it, as it pcalled its own three calls.
Cars.writePos = writePos
-- every facing written is remembered by animal (the still path below re-writes it between full draws:
-- a model the engine re-creates comes back at angle 0, and the write is what puts it right)
local faceX, faceY = {}, {}
local function writeFace(a, dx, dy) a:setTargetAndCurrentDirection(dx, dy); faceX[a], faceY[a] = dx, dy end
-- LEAN PART WRITES (run 4 #12, 2026-10-22: `render/cars draw` was 3.7 ms of every client frame, ~10 engine
-- calls per part per frame). The shield (`setShootable(false)`) is a plain field of the object: set the
-- FIRST time an object is posed and again every SLOW_EVERY draws (a re-created object is a new key, so it
-- is shielded on its first frame -- defect (N)'s crash never gets a window). `setBlockMovement` is undone
-- by the engine only after 8 s of wandering (BaseAnimalBehavior), so every SLOW_EVERY draws holds it.
-- Cars.PART_WRITE_LEAN = false -> every call every frame, as before.
Cars.PART_WRITE_LEAN = true
Cars.SLOW_EVERY = 30
Cars._shot, Cars._blk, Cars._calls, Cars._slow, Cars._alphaN = {}, {}, 0, true, 4
local function setShootableOff(a)
    if Cars.PART_WRITE_LEAN and Cars._shot[a] and not Cars._slow then return end
    a:setShootable(false)
    Cars._shot[a] = true
end
local function blockMove(b)
    if Cars.PART_WRITE_LEAN and Cars._blk[b] and not Cars._slow then return end
    b:setBlockMovement(true)
    Cars._blk[b] = true
end
-- THE SLOW TICK IS EACH RECORD'S OWN (2026-11-05). It used to be one count of every draw (`_calls %
-- SLOW_EVERY == 0`): with N records drawn a frame and N dividing SLOW_EVERY -- a train and one standing
-- cut is two -- every multiple of 30 fell to the same record, and the other's parts had their shield and
-- blockMovement re-written only when the tables were emptied, ~25 s apart, against blockMovement's 8 s.
-- slowPeek(rec): the record's next draw is its slow tick; slowStep(rec): that draw is made (drawCars, or a
-- still frame that was not refused).
local function slowPeek(rec) return (rec._slowN or 0) + 1 >= math.max(1, Cars.SLOW_EVERY or 30) end
local function slowStep(rec)
    local due = slowPeek(rec)
    rec._slowN = due and 0 or ((rec._slowN or 0) + 1)
    return due
end
Cars.slowStep = slowStep        -- for the harness
-- The ACTIVE players' indices (the cull walks 0..numPlayers-1 -- the other slots are never read);
-- all four with PART_WRITE_LEAN off, as RR_TrainEntity.pinAlpha.
local function alphaSet(a, v)
    local n = Cars.PART_WRITE_LEAN and Cars._alphaN or 4
    for i = 0, n - 1 do a:setAlphaAndTarget(i, v) end
end

-- ONE pcall A PART (2026-11-05, the cars' draw on the move: `cars/full` 4.4 ms a frame in iso and 5.6-7.3
-- under Viewpoint with eight boxcars -- every part written through five pcalls: the position, the facing,
-- the alpha, the shield, blockMovement). writePart does the five in one, the SHIELD AND blockMovement
-- FIRST: a throw further on (no such thing has been seen -- the writes are field sets) must not cost a new
-- object its shield on its first frame (defect (N)). Each write is the one it replaces, the lean rules
-- included. Cars.FUSED_WRITES = false -> the five separate pcalls, as before (for an A/B; the harness
-- compares the two write for write).
Cars.FUSED_WRITES = true
local function writePartRaw(a, x, y, z, dx, dy, alpha, beh)
    setShootableOff(a)
    if beh then blockMove(beh) end
    writePos(a, x, y, z)
    writeFace(a, dx, dy)
    alphaSet(a, alpha)
end
local function writePart(a, x, y, z, dx, dy, alpha, beh)
    if Cars.FUSED_WRITES ~= false then
        pcall(writePartRaw, a, x, y, z, dx, dy, alpha, beh)
        return
    end
    pcall(writePos, a, x, y, z)
    pcall(writeFace, a, dx, dy)
    pcall(alphaSet, a, alpha)
    pcall(setShootableOff, a)
    if beh then pcall(blockMove, beh) end
end

local function say(fmt, ...)
    if select("#", ...) > 0 then print("[RR.Cars] " .. string.format(fmt, ...))
    else print("[RR.Cars] " .. tostring(fmt)) end
end

local function blocked()
    if RR.MPClient then return true end
    if RR.MP and RR.MP.blocked and RR.MP.blocked() then return true end
    return false
end

--------------------------------------------------------------------------
-- The head's geometry comes from RR_Body; a car's from RR_Consist.KINDS.
--------------------------------------------------------------------------
local function locoSize(rec)
    if rec._carLocoSize then return rec._carLocoSize end
    local s = 0.7
    if rec.animal then pcall(function() s = rec.animal:getAnimalSize() end) end
    rec._carLocoSize = s
    return s
end

local function headHalfCoupler(rec)
    local len = RR.Body.extents(locoSize(rec))
    return len * 0.5
end

local function headHalfWheelbase(rec)
    return RR.Body.halfWheelbase(locoSize(rec))
end

local function headId(rec)
    local id = nil
    if rec and rec.animal then pcall(function() id = rec.animal:getAnimalID() end) end
    return id
end

--------------------------------------------------------------------------
-- unitPose(rec, u): where a trailing unit stands this tick RIGIDLY, in WORLD coordinates --
-- the same construction RR_TrainEntity gives the locomotive (bodyPose + the record's world
-- offset + the per-direction calibration), so the car stands on the same rails the body does.
-- This is the reference RR_ConsistPose corrects; it is also where the trucks' rail points are.
--------------------------------------------------------------------------
function Cars.unitPose(rec, u, dRef)
    -- dRef: the head mileage the unit hangs off. Singleplayer passes nothing (rec.distance, as
    -- ever); a multiplayer client passes the mileage its RENDER pose carries (pose.d), which is
    -- interpolated and is not rec.distance (step 4a).
    local d = RR.Consist.unitDistance(rec.distance, u)
    if dRef then d = RR.Consist.unitDistance(dRef, u) end
    local hw = RR.Consist.halfWheelbase(u, headHalfWheelbase(rec))
    -- the lean body pose (Cars.LEAN_SPLINE): exactly bodyPose, a FRESH table as ever (every reader of
    -- u.rigid may keep it), with the unit's own segment hints for its three rail points
    local p
    if Cars.LEAN_SPLINE ~= false then
        local hs = u._bh
        if not hs then hs = { c = {}, f = {}, r = {} }; u._bh = hs end
        p = RR.Spline.bodyPoseInto(rec.route, d, hw, nil, hs)
    else
        p = RR.Spline.bodyPose(rec.route, d, hw)
    end
    p.x = p.x + (rec.ox or 0)
    p.y = p.y + (rec.oy or 0)
    p.z = (p.z or 0) + (rec.oz or 0)
    if RR.Calib and RR.Calib.offsetFor then
        local cx, cy, cz = RR.Calib.offsetFor(p.dirX or 0, p.dirY or 0)
        p.x, p.y, p.z = p.x + cx, p.y + cy, p.z + (cz or 0)
    end
    p.d = d
    return p
end

--------------------------------------------------------------------------
-- Animals.
--------------------------------------------------------------------------
-- breedFor(atype, kindName, want): the breed to hand addAnimal. A kind with LIVERIES (V-2b) is
-- painted by name through RR_Consist.breedFor -- the one rule the server calls too -- and never
-- given getRandomBreed(), which with several breeds is a random coat of paint. Cached per
-- (type, livery): a breed is a definition object, the same for every car of that paint.
local function breedFor(atype, kindName, want)
    local key = atype .. "|" .. tostring(kindName) .. "|" .. tostring(want)
    if Cars._breeds[key] then return Cars._breeds[key] end
    local adef = AnimalDefinitions and AnimalDefinitions.getDef(atype)
    if not adef then return nil end
    local b = nil
    pcall(function() b = RR.Consist.breedFor(adef, kindName, want) end)
    Cars._breeds[key] = b
    return b
end

-- skinOf(u) -> the livery (breed name) the car's own animal wears, or nil. Read off the ANIMAL,
-- not remembered on the unit: the engine saves the breed with the animal and replicates it, so
-- the animal is the one place it is always right -- after a reload, and on a client.
function Cars.skinOf(u)
    local a = u and u.animal
    if not a then return u and u.virt and u.virt.breed or nil end
    local name = nil
    pcall(function() name = a:getBreed():getName() end)
    return name
end

-- The combat shield every rr_ animal carries. setGodMod is the FORCED overload: the
-- one-argument form is capability-gated and writes the OPPOSITE of what was asked for an
-- animal (defect (N), full note in RR_TrainEntity.suppressAI). setIsInvincible, not
-- setInvincible, for the same kind of reason.
local function shield(a)
    pcall(function() a:setExtraInfoFlag(CheatType.GOD_MODE, true) end)
    pcall(function() a:setShootable(false) end)
    pcall(function() a:setIsInvincible(true) end)
    pcall(function() a:setNpc(true) end)
    if RR.AnimalSize then pcall(RR.AnimalSize.normalize, a) end
end
Cars.shieldAnimal = shield    -- RR_DeadUnitsClient revives a car, then shields it with this

local function spawnAnimal(atype, x, y, z, kindName, want, breed)
    breed = breed or breedFor(atype, kindName, want)
    if not breed then return nil end
    local a = nil
    local ok = pcall(function()
        a = addAnimal(getCell(), math.floor(x), math.floor(y), math.floor(z), atype, breed)
    end)
    if not ok or not a then return nil end
    pcall(function() a:addToWorld() end)
    shield(a)
    local beh = nil
    pcall(function() beh = a:getBehavior() end)
    if beh then pcall(blockMove, beh) end
    return a, beh
end

-- The MODEL before the object (RR_Trucks.sweepOrphans has the chain): an object taken out of
-- the world is never visited by sceneCullAnimals again, so its model would go on being drawn.
-- ...and (2026-09-22) the object is also told not to render and made transparent FIRST, a
-- second lock for the case met in game: three parts a rebuild had "removed" went on being drawn
-- on the rails until a relog. Whatever path keeps a model alive, a doRender=false object at
-- alpha 0 is not drawn by IsoObject.render.
local function despawn(a)
    if not a then return end
    if RR.BodyPieces and RR.BodyPieces.forget then pcall(RR.BodyPieces.forget, a) end   -- its pieces go with it
    Cars.ledger[a] = nil
    faceX[a], faceY[a] = nil, nil
    pcall(function() a:getModData()[MD_CAR] = false end)
    pcall(function() a:setDoRender(false) end)
    pcall(function() a:setAlphaAndTarget(0) end)
    pcall(function() a:setSceneCulled(true) end)
    pcall(function() a:removeFromWorld() end)
    pcall(function() a:removeFromSquare() end)
end

--------------------------------------------------------------------------
-- PARTS: two trucks and two couplers per car, local entities that hold no state.
--------------------------------------------------------------------------
local function removeParts(u)
    local P = u and u.parts
    if not P then return end
    for k = 1, 2 do
        if P.trucks[k] then despawn(P.trucks[k].animal) end
        if P.couplers[k] then despawn(P.couplers[k].animal) end
    end
    for _, dr in pairs(P.doors or {}) do despawn(dr.animal) end
    for _, w in pairs(P.walls or {}) do despawn(w.animal) end
    if P.plate then despawn(P.plate.animal) end
    if P.moniker then despawn(P.moniker.animal) end
    u.parts = nil
end

--------------------------------------------------------------------------
-- partsOffGround(u, body) -> true when this car's parts have to be built again NOW (owner, in game
-- 2026-09-24: *"the trucks turn up 1-10 s after the car does -- as if the body loads first and the
-- trucks later"*; RR.Cuts.report() read every missing one as `NO SQUARE culled=Y model=N`).
-- A truck is this client's own animal: when the player walks away its ground unloads and it loses
-- its square and its model, while the car's BODY is the server's and comes back by itself. The
-- parts were then rebuilt only by RR_MPClient's world walk, after PART_MISS_SWEEPS misses in a row
-- on a walk that runs every 5 s once the world is quiet -- i.e. seconds after the car was on
-- screen. A part that STOOD ON A SQUARE and has none now, under a body that does, is not a
-- flicker: it is off the ground for good and cannot be drawn, so it is rebuilt at once. Asked every
-- PART_SQUARE_EVERY draws per car (four cheap reads). A part never seen on a square is not judged
-- here -- the world walk's slower rule still covers it. `Cars.PART_SQUARE_EVERY = 0` = off.
--------------------------------------------------------------------------
Cars.PART_SQUARE_EVERY = 15
Cars.partGroundRebuilds = 0

function Cars.squareOf(a)
    local ok, sq = pcall(function() return a:getCurrentSquare() end)
    if not ok then return false end        -- unreadable: no verdict
    return sq
end

-- onGround(a) -> true / nil (off the ground) / false (no verdict). Read off `current`
-- (IsoMovingObject.getCurrentSquare) and THAT square's own moving-object list -- never
-- IsoAnimal.isExistInTheWorld (owner, in game 2026-10-22, run 4: the number plate blinked at every
-- kink, the far inner wall flickered across the first car, and the logs count up to 200 set
-- rebuilds a session). isExistInTheWorld is `square != null && square.getMovingObjects()
-- .contains(this)` (IsoAnimal.java:2385) over the `square` FIELD, which the engine copies from
-- `current` at the TOP of the character's update (IsoMovingObject.java:1091) while the list moves
-- with `current` in postupdate (:974, setMovingSquare): on the frame a part crosses a tile, `square`
-- is still the old square and the list is the new square's, so a part on its wheels read "not in
-- the world" once per tile crossing -- twice as often on a diagonal, which is why it showed at the
-- kinks -- and a check landing on that frame tore the whole set down and built it again (the
-- blink: every part of a car goes with the set, the plate and the walls included). Both real
-- losses read on `current`: a chunk unload nulls it outright (IsoChunk.java:3205, `obj.current =
-- obj.last = null`) and so does removeFromSquare; a part off the list of its own current square
-- is the stale-square case of 2026-09-24. The RR_CabClimate entry carries the same two-field fact.
function Cars.onGround(a)
    local sq = Cars.squareOf(a)
    if sq == false then return false end
    if not sq then return nil end
    local ok, inList = pcall(function() return sq:getMovingObjects():contains(a) end)
    if not ok then return false end
    return inList and true or nil
end

-- PART_OFF_CHECKS: a part has to read off the ground on this many checks IN A ROW (PART_SQUARE_EVERY
-- draws apart) before the set is rebuilt -- a real loss stays lost, a reading taken on one odd frame
-- does not. 1 = the old rule (a rebuild on the first reading), for an A/B.
Cars.PART_OFF_CHECKS = 2

-- partFacts(a) -> one line: what the WORLD says about a part found missing (2026-11-05, MP under Viewpoint:
-- a standing train's cars lost trucks, plates and doors while their bodies stayed, and nothing said who
-- had taken them). despawn() writes rrCar = false before anything else, so `ours=true` is our own
-- removal and `ours=false` the engine's; `inCell` is the cell's object set, `sq` / `onList` its current
-- square and that square's moving list, `culled` the scene cull. A diagnostic: called on a rebuild only.
local function factGet(f, a) local ok, v = pcall(f, a); if ok then return v end; return nil end
local function fMd(a) return a:getModData() end
local function fType(a) return a:getAnimalType() end
local function fX(a) return a:getX() end
local function fY(a) return a:getY() end
local function fZ(a) return a:getZ() end
local function fSq(a) return a:getCurrentSquare() end
local function fCulled(a) return a:isSceneCulled() end
local function fInCell(a) local c = getCell(); return c:getObjectList():contains(a) end
local function fOnList(sqa) return sqa.sq:getMovingObjects():contains(sqa.a) end
function Cars.partFacts(a)
    if not a then return "no object in the slot" end
    local md = factGet(fMd, a)
    local sq = factGet(fSq, a)
    local sqs = "none"
    if sq then
        local okS, sx, sy, sz = pcall(function() return sq:getX(), sq:getY(), sq:getZ() end)
        sqs = okS and string.format("%d,%d,%d", sx, sy, sz) or "?"
    end
    local onList = sq and factGet(fOnList, { sq = sq, a = a })
    return string.format("%s at %.1f,%.1f,%.2f ours=%s inCell=%s sq=%s onList=%s culled=%s",
        tostring(factGet(fType, a)), tonumber(factGet(fX, a)) or 0, tonumber(factGet(fY, a)) or 0,
        tonumber(factGet(fZ, a)) or 0, tostring(md ~= nil and md[MD_CAR] == false),
        tostring(factGet(fInCell, a)), sqs, tostring(onList), tostring(factGet(fCulled, a)))
end

function Cars.partsOffGround(u, body)
    local every = Cars.PART_SQUARE_EVERY or 0
    local P = u and u.parts
    if every <= 0 or not P then return false end
    u._partChk = (u._partChk or 0) + 1
    if u._partChk < every then return false end
    u._partChk = 0
    if not Cars.squareOf(body) then return false end      -- the car itself is not on the ground
    local off = nil
    for k = 1, 2 do
        for _, pr in ipairs({ P.trucks[k], P.couplers[k] }) do
            local pa = pr and pr.animal
            if pa then
                local g = Cars.onGround(pa)
                if g then pr.grounded = true; pr.offN = nil
                elseif g == nil and pr.grounded then
                    pr.offN = (pr.offN or 0) + 1
                    if pr.offN >= (Cars.PART_OFF_CHECKS or 1) then off = off or pr end
                end
            end
        end
    end
    if not off then return false end
    Cars.partGroundRebuilds = Cars.partGroundRebuilds + 1
    local n = Cars.partGroundRebuilds
    if n <= 5 or n % 100 == 0 then
        say(string.format("car %s: its trucks lost their ground while the car's body is back -- rebuilt at once (#%d) [%s]",
            tostring(u.id), n, Cars.partFacts(off.animal)))
    end
    return true
end

local function spawnPart(atype, x, y, z, hid, kindName, want, breed)
    local a, beh = spawnAnimal(atype, x, y, z, kindName, want, breed)
    if not a then return nil end
    pcall(function()
        local md = a:getModData()
        md[MD_PART] = true
        md[MD_HEAD] = hid
    end)
    Cars.ledger[a] = true
    return { animal = a, behavior = beh }
end

-- sameId(a, b): car ids reach a client as numbers and as strings (a wire field, a registry key)
local function sameId(a, b)
    if a == nil or b == nil then return false end
    return a == b or tostring(a) == tostring(b)
end

-- ONE SET PER CAR (MP run 4, finding #19, 2026-10-22). takeSet(u) -> the parts table another holder
-- has for THIS car, taken from it, or nil. The stash first (RR_Cuts: a car between two records), then
-- any other record's unit carrying the same id: a car listed by two records at once -- a stale
-- one-car cut beside the cut it was joined into, a train beside a cut a lost packet left standing --
-- used to give each its own set, both drawn, the stale one where the car no longer is. That record is
-- the one that will not draw it next: the set goes with the car to the record drawing it now.
local stealScratch = {}
local function takeSet(u)
    if u.id == nil then return nil end
    if RR.Cuts and RR.Cuts.takeParts then
        local P = RR.Cuts.takeParts(u.id)
        if P then return P end
    end
    local list = RR.Body and RR.Body.records and RR.Body.records(stealScratch) or nil
    for _, r in ipairs(list or {}) do
        for _, ou in ipairs(r.units or {}) do
            if ou ~= u and ou.parts and sameId(ou.id, u.id) then
                local P = ou.parts
                ou.parts = nil
                -- ...and that unit builds no set of its own again: two records taking one set in
                -- turns would be a set rebuilt or moved every frame (it changes when its record
                -- does -- RR_Cuts.claimCars takes the car out of it)
                ou._partsTaken = true
                Cars.partSteals = Cars.partSteals + 1
                if Cars.partSteals <= 5 or Cars.partSteals % 100 == 0 then
                    say(string.format("car %s: another record (%s) still held its parts -- they go with the car"
                        .. " (#%d; one set per car)", tostring(u.id), tostring(r.id), Cars.partSteals))
                end
                return P
            end
        end
    end
    return nil
end

local function ensureParts(rec, u, x, y, z)
    if u.parts or not Cars.PARTS or not u.animal or u._partsTaken then return end
    local K = RR.Consist.KINDS[u.kind or ""]
    if not (K and K.truckAnimal and K.couplerAnimal) then return end
    if not (AnimalDefinitions and AnimalDefinitions.getDef(K.truckAnimal) and AnimalDefinitions.getDef(K.couplerAnimal)) then
        if not Cars._partsWarned then
            Cars._partsWarned = true
            say("truck/coupler types are not defined (a new model row needs a GAME RESTART) -- the car draws as its body only")
        end
        return
    end
    local held = takeSet(u)
    if held then
        u.parts = held
        Cars.tagOwner(u, headId(rec))
        return
    end
    local hid = headId(rec)
    local P = { trucks = {}, couplers = {} }
    for k = 1, 2 do
        P.trucks[k] = spawnPart(K.truckAnimal, x, y, z, hid)
        P.couplers[k] = spawnPart(K.couplerAnimal, x, y, z, hid)
    end
    -- the sliding doors (RR_CarDoor, 2026-09-24): a kind with `carDoors` draws each door as its
    -- own part on the car's origin, slid along the car by how far it is open. Local like the
    -- trucks; the door's STATE is the car's (u.doors, saved on its animal by RR_CarDoorClient).
    if type(K.carDoors) == "table" then
        P.doors = {}
        for _, d in ipairs(K.carDoors) do
            if d.animal and AnimalDefinitions.getDef(d.animal) then
                -- a door is painted like the body it hangs on (its breed, read off the body)
                local pr = spawnPart(d.animal, x, y, z, hid, u.kind, Cars.skinOf(u))
                if pr then pr.spec = d; P.doors[d.side] = pr end
            end
        end
    end
    -- (the caboose's HINGED doors are carDoors of type "swing" since Task 3.F phase 2 and are
    -- built by the loop above: one list of a car's doors, posed by poseDoors)
    -- the NUMBER PLATE (owner, 2026-10-03): a part on the car's origin whose breed is the car's
    -- number (RR_Consist.numberOf / plateBreed). Local like the doors, holds no state: the number
    -- is a function of the car's id, so a rebuilt plate is the same plate.
    local pdef = K.numberAnimal and AnimalDefinitions.getDef(K.numberAnimal)
    if pdef then
        local b = nil
        pcall(function() b = RR.Consist.plateBreed(pdef, u.kind, u.id) end)
        if b then P.plate = spawnPart(K.numberAnimal, x, y, z, hid, nil, nil, b) end
    end
    -- HOLLOW BILL (owner, 2026-10-06): on SOME cars, one decal at one placement, both picked by
    -- the car's id (RR_Consist.monikerOf). Local like the plate and holds no state.
    local mty = RR.Consist.monikerOf and RR.Consist.monikerOf(u.kind, u.id)
    if mty and AnimalDefinitions.getDef(mty) then P.moniker = spawnPart(mty, x, y, z, hid) end
    u.parts = P
end

--------------------------------------------------------------------------
-- completeDecals(rec, u, x, y, z): A MISSING PLATE OR MONIKER IS BUILT IN PLACE (owner, in game
-- 2026-10-22, run 4: *"on the run before, some cars lost their number plates and they did not come
-- back until the game was restarted"*). A set whose truck or coupler spawn failed is caught by the
-- world walk (`not (t and t.animal ...)` reads a nil truck as lost) and rebuilt whole; a set whose
-- PLATE came back nil -- ensureParts keeps the set, and the walk's `if P.plate and ...` never
-- judges a plate that is not there -- stayed without one for the session, with nothing saying so
-- but `(NO PLATE)` in a report nobody ran. Only the decals are made here, never the set (a rebuild
-- is the blink above); asked right after each on-ground check (u._partChk back at 0), at most
-- DECAL_TRIES times per set so a spawn that keeps failing cannot loop, and the first failures are
-- said with the reason, because the cause has not been seen and the next log should name it.
--------------------------------------------------------------------------
Cars.DECAL_TRIES = 20
Cars.decalRespawns, Cars.decalFails = 0, 0
-- rebuildRunning(rec, u, x, y, z) -> true: ONLY THE RUNNING GEAR (run 5, owner 2026-10-24: "the number
-- plates on the boxcars disappear from time to time"). A part off the ground is a TRUCK or a COUPLER --
-- they stand tiles from the car's origin, out where the loaded ground ends -- while the plate, the
-- moniker, the doors and the walls stand ON the origin, i.e. on the body's own square, which partsOffGround
-- has just found loaded. Rebuilding the whole set blinked all of them every time (174 rebuilds in one
-- admin session). The trucks and couplers are made again; the rest is kept. false = could not (no kind
-- data, a spawn refused): the caller falls back to the whole set.
Cars.REBUILD_RUNNING_ONLY = true
Cars.runningRebuilds = 0
function Cars.rebuildRunning(rec, u, x, y, z)
    local P = u and u.parts
    local K = P and RR.Consist.KINDS[u.kind or ""]
    if not (K and K.truckAnimal and K.couplerAnimal) then return false end
    local hid = headId(rec)
    local fresh = { trucks = {}, couplers = {} }
    for k = 1, 2 do
        fresh.trucks[k] = spawnPart(K.truckAnimal, x, y, z, hid)
        fresh.couplers[k] = spawnPart(K.couplerAnimal, x, y, z, hid)
        if not (fresh.trucks[k] and fresh.couplers[k]) then
            for j = 1, k do
                if fresh.trucks[j] then despawn(fresh.trucks[j].animal) end
                if fresh.couplers[j] then despawn(fresh.couplers[j].animal) end
            end
            return false
        end
    end
    for k = 1, 2 do
        if P.trucks[k] then despawn(P.trucks[k].animal) end
        if P.couplers[k] then despawn(P.couplers[k].animal) end
        P.trucks[k], P.couplers[k] = fresh.trucks[k], fresh.couplers[k]
    end
    Cars.runningRebuilds = Cars.runningRebuilds + 1
    return true
end

local function completeDecals(rec, u, x, y, z)
    local P = u.parts
    if not P or u._partChk ~= 0 then return end
    local K = RR.Consist.KINDS[u.kind or ""]
    if not K or not AnimalDefinitions then return end
    if (P.decalTries or 0) >= (Cars.DECAL_TRIES or 0) then return end
    local hid = headId(rec)
    local pdef = K.numberAnimal and AnimalDefinitions.getDef(K.numberAnimal)
    if pdef and not P.plate then
        local b = nil
        pcall(function() b = RR.Consist.plateBreed(pdef, u.kind, u.id) end)
        P.decalTries = (P.decalTries or 0) + 1
        local pr = b and spawnPart(K.numberAnimal, x, y, z, hid, nil, nil, b) or nil
        if pr then
            P.plate = pr
            Cars.decalRespawns = Cars.decalRespawns + 1
            if Cars.decalRespawns <= 5 then
                say(string.format("car %s: its number plate was missing -- made again in place (#%d, try %d)",
                    tostring(u.id), Cars.decalRespawns, P.decalTries))
            end
        else
            Cars.decalFails = Cars.decalFails + 1
            if Cars.decalFails <= 5 then
                say(string.format("car %s: its number plate could not be built -- %s (type %s at %d,%d,%d; try %d of %d)",
                    tostring(u.id), b and "addAnimal returned nothing" or "plateBreed answered nil",
                    tostring(K.numberAnimal), math.floor(x or 0), math.floor(y or 0), math.floor(z or 0),
                    P.decalTries, Cars.DECAL_TRIES or 0))
            end
        end
    end
    local mty = RR.Consist.monikerOf and RR.Consist.monikerOf(u.kind, u.id)
    if mty and not P.moniker and AnimalDefinitions.getDef(mty) then
        P.decalTries = (P.decalTries or 0) + 1
        local pr = spawnPart(mty, x, y, z, hid)
        if pr then
            P.moniker = pr
            Cars.decalRespawns = Cars.decalRespawns + 1
        else
            Cars.decalFails = Cars.decalFails + 1
        end
    end
end

--------------------------------------------------------------------------
-- headIndex(rec) -> the index of the LOCOMOTIVE in rec.units: 1 for a bare locomotive (no
-- units, or one), wherever she stands in a train -- the list is in ROUTE ORDER since sub-step
-- 3g, and cars coupled at her nose stand in front of her -- and NIL in a standing CUT (RR_Cuts,
-- sub-step 3a), which has no locomotive at all. Everything below that walks "the cars of a
-- record" walks every unit that is not this one, so one file poses, binds, pins and sweeps the
-- cars of a train and of a cut alike, ahead of her or behind -- never a second copy of the
-- arithmetic for either.
-- isCar(rec, i) -> true when unit i is a car (not her).
-- carNumber(rec, i) -> the number the PLAYER reads for unit i (Car 1, Car 2, ...): the cars in
-- route order, front to back, her not counted. Behind a bare locomotive it is i - 1, which is
-- what every halo said before 3g.
--------------------------------------------------------------------------
-- (the rules are RR_Train's since 4a-0; these are the names everything calls)
function Cars.headIndex(rec) return Train.headIndex(rec) end
function Cars.isCar(rec, i) return Train.isCar(rec, i) end

-- bodyAlpha(u): the alpha a car's body (and its doors) is drawn at. Two owners, one per reason,
-- and the body takes the lower: u._intAlpha -- he is standing IN it (RR_CarInteriorClient) --
-- and u._cutAlpha -- it stands between him and the camera (RR_CutawayClient, 2026-09-25).
function Cars.bodyAlpha(u)
    local a = u._intAlpha or 1.0
    local c = u._cutAlpha or 1.0
    if c < a then return c end
    return a
end
function Cars.carNumber(rec, i) return Train.carNumber(rec, i) end

local function ensureUnits(rec)
    if not rec.units then rec.units = RR.Consist.single(headId(rec)) end
    rec.units[Cars.headIndex(rec) or 1].animal = rec.animal
    return rec.units
end

-- Written on a CHANGE of composition only. encode is nil at length one, which also clears
-- the key -- so a locomotive whose car was taken off saves exactly what she saved before 3.B.
local function persist(rec)
    if not (rec and rec.animal) then return end
    local enc = RR.Consist.encode(rec.units)
    pcall(function() rec.animal:getModData().rrConsist = enc end)
end

-- A car's OWN state -- condition and wreck -- on its OWN animal (3.B-2). Written on change
-- only (a strike, a derail, a re-rail), never per tick.
-- (4a-0: WHAT is written is RR_Consist.writeUnit / readUnit -- one save format for both modes;
-- fetching the animal's modData, and the pcall round it, are this process's)
local function persistUnit(u)
    if u and not u.animal and u.virt and u.virt.md then
        -- a VIRTUAL car (below) keeps its state in its row; nothing else is there to write to
        pcall(RR.Consist.writeUnit, u.virt.md, u)
        return
    end
    if not (u and u.animal) then return end
    pcall(function()
        RR.Consist.writeUnit(u.animal:getModData(), u)
    end)
end

IO.persistUnit = persistUnit

local function readUnit(u)
    if not (u and u.animal) then return end
    pcall(function()
        -- a wreck saved without a coordinate stands where its animal does (asked only then)
        RR.Consist.readUnit(u.animal:getModData(), u, function() return u.animal:getX(), u.animal:getY() end)
    end)
end


--------------------------------------------------------------------------
-- A VIRTUAL CAR (owner, 2026-10-26: "the 5th car went invisible"). THE STREAMED WINDOW IS ROUND
-- THE PLAYER (+-52 tiles, up to +-76 on a big screen) and a long train is longer than that from
-- her cab: the 5th boxcar of a GP7 stands 78 tiles behind the seat. When the chunk under such a
-- car unloads, AnimalPopulationManager.removeChunkFromWorld hands the animal to the native store
-- (n_addAnimal) AT THE PLACE IT STOOD, and nothing we write to the object afterwards reaches that
-- copy -- so the record rolled on, the body stayed behind (measured in the save: 125 tiles back),
-- and on the next load the car could not be found where it should be: no model, no trucks, but a
-- parked wall and a collider round its rigid pose, which never need the animal.
--
-- So a car whose body is about to leave the loaded ground WHILE THE TRAIN MOVES leaves it on our
-- terms: its modData is copied into a row of RR_World (`rrVirtCars`, keyed by the car id -- A SAVE
-- FORMAT), the body and its parts are removed, and the unit rides on as numbers (u.virt). Every
-- sweep already measures u.rigid, so the collider, the crush, the wall and the obstacle sweep do not
-- notice. When its place is deep enough in loaded ground it is made again: the same breed, the SAME
-- ANIMAL ID (IsoAnimal.setAnimalID -- the number plate, the hold, the caboose's furniture and the
-- body buffer are all keyed by it) and the modData back. A standing train is left to the engine:
-- there the body unloads where it stands and comes back where it stands.
--
-- A GENERATION (`rrCarGen` on the body, `gen` on the row) makes a copy the engine kept from an
-- earlier session recognisable: it is older than the row, and is removed on sight -- by bind() and
-- by the orphan sweep (same id, a different object). A body found FAR from its place on load (a
-- save written before this, like Drew's and the owner's) is taken the same way: its state copied,
-- the body removed, the car made again at its place.
--
-- Singleplayer only: the owning half. A dedicated server has the same window per player and does
-- not do this yet (written at RR_ServerTrain.setConsist's neighbour, MAX_REACH).
--------------------------------------------------------------------------
Cars.VIRTUAL   = true    -- live: false = the old behaviour (a body left behind stays behind)
-- THE TWO THRESHOLDS ARE MORE THAN A CHUNK APART (owner's in-game pass, 2026-10-26: two cars went
-- out and came back 50 times in eight minutes, some 20 frames apart). The loaded ground moves in steps
-- of a chunk (8 tiles) as the player crosses chunk lines, so a car at a FIXED distance behind the cab
-- sees its margin swing by up to 8 -- exactly the old gap (12 out / 20 back). VIRT_EDGE is measured
-- from the car's ORIGIN (what unloads under it is the body's square), VIRT_BACK from its ends, so the
-- gap is halfLen + 10 = ~17 tiles: a swing of one chunk can no longer cross both.
Cars.VIRT_EDGE = 10      -- tiles: a moving car whose ORIGIN is this close to unloaded ground is taken out
Cars.VIRT_BACK = 20      -- tiles: a virtual car comes back once its ENDS are this deep in loaded ground
Cars.VIRT_V    = 0.05    -- m/s: slower than this the train stands and the engine is left to it
Cars.VIRT_FAR  = 4       -- tiles: a body found further than this from its place on bind is a stale one
Cars.VIRT_OFF_CHECKS = 2 -- ticks in a row a body must read off the ground before it is called gone
Cars.virtStats = { out = 0, back = 0, stale = 0, legacy = 0, failed = 0, lastWhy = nil }

local function virtRows()
    local store = nil
    pcall(function() store = ModData.getOrCreate("RR_World") end)
    if not store then return nil end
    if type(store.rrVirtCars) ~= "table" then store.rrVirtCars = {} end
    return store.rrVirtCars
end
Cars.virtRows = virtRows

local function deepCopy(t, depth)
    depth = depth or 0
    if type(t) ~= "table" or depth > 8 then return t end
    local o = {}
    for k, v in pairs(t) do o[k] = deepCopy(v, depth + 1) end
    return o
end

-- mdOf(u): the car's own state table -- its animal's modData, or a virtual car's row. Every module
-- that keeps something ON the car (the hold's anchor tile, the body buffer) reads through this, so
-- a car out of the loaded ground keeps its bookkeeping (and its hold anchor keeps following).
function Cars.mdOf(u)
    if not u then return nil end
    if u.animal then
        local md = nil
        pcall(function() md = u.animal:getModData() end)
        return md
    end
    return u.virt and u.virt.md or nil
end

function Cars.isVirtual(u) return u ~= nil and u.virt ~= nil end

local function genOf(a)
    local g = 0
    pcall(function() g = tonumber(a:getModData().rrCarGen) or 0 end)
    return g
end

-- groundAround(p, hl, r): the car's ends plus r, and r either side, all on loaded ground
local function groundAround(p, hl, r)
    local cell = getCell()
    if not (cell and p and p.x) then return false end
    local c, s = p.dirX or 1, p.dirY or 0
    local z = math.floor(p.z or 0)
    local a = hl + r
    local pts = { p.x, p.y, p.x + c * a, p.y + s * a, p.x - c * a, p.y - s * a,
                  p.x - s * r, p.y + c * r, p.x + s * r, p.y - c * r }
    for k = 1, #pts, 2 do
        local sq = nil
        pcall(function() sq = cell:getGridSquare(math.floor(pts[k]), math.floor(pts[k + 1]), z) end)
        if not sq then return false end
    end
    return true
end
Cars.groundAround = groundAround

local function ownerOf(rec)
    if rec and rec.isCut then return rec.id end
    return headId(rec)
end

-- virtualize(rec, u, why): take the body out, keep the car as numbers
local function virtualize(rec, u, why)
    if not (u and u.animal and u.id ~= nil) then return false end
    local rows = virtRows()
    if not rows then return false end
    local md = nil
    pcall(function() md = deepCopy(u.animal:getModData()) end)
    md = md or {}
    local gen = (tonumber(md.rrCarGen) or 0) + 1
    md.rrCarGen = gen
    md[MD_CAR] = true
    pcall(RR.Consist.writeUnit, md, u)
    local row = { md = md, breed = Cars.skinOf(u), gen = gen, kind = u.kind }
    rows[tostring(u.id)] = row
    removeParts(u)
    despawn(u.animal)
    u.animal, u.behavior, u._offN = nil, nil, nil
    u.virt, u.gen = row, gen
    if rec and rec.isCut and rec.units and rec.units[1] == u then rec.animal, rec.behavior = nil, nil end
    Cars.virtStats.out = Cars.virtStats.out + 1
    Cars.virtStats.lastWhy = why
    say("car %s left the loaded ground (%s) -- it rides on as numbers until its place is loaded again (gen %s)",
        tostring(u.id), tostring(why), tostring(gen))
    return true
end
Cars.virtualize = virtualize

-- respawn(rec, u, place): make the body again at its place, with its own id and state
local function respawn(rec, u, place)
    local row = u.virt
    local K = RR.Consist.KINDS[u.kind or ""]
    if not (row and K and K.animal and place) then return false end
    local a, beh = spawnAnimal(K.animal, place.x, place.y, place.z or 0, u.kind, row.breed)
    if not a then
        Cars.virtStats.failed = Cars.virtStats.failed + 1
        return false
    end
    pcall(function() a:setAnimalID(u.id) end)
    pcall(function()
        local md = a:getModData()
        for k, v in pairs(row.md or {}) do md[k] = deepCopy(v) end
        md.rrCarGen = row.gen
        md[MD_CAR] = true
    end)
    Cars.ledger[a] = nil
    pcall(writePos, a, place.x, place.y, place.z or 0)
    if u.f == true then pcall(writeFace, a, -(place.dirX or 1), -(place.dirY or 0))
    else pcall(writeFace, a, place.dirX or 1, place.dirY or 0) end
    u.animal, u.behavior, u.gen = a, beh, row.gen
    u.virt = nil
    local rows = virtRows()
    if rows then rows[tostring(u.id)] = nil end
    persistUnit(u)
    local owner = ownerOf(rec)
    if owner ~= nil and Cars.tagOwner then Cars.tagOwner(u, owner) end
    if rec and rec.isCut and rec.units and rec.units[1] == u then rec.animal, rec.behavior = a, beh end
    Cars.virtStats.back = Cars.virtStats.back + 1
    say("car %s is back on loaded ground -- made again at its place (gen %s)", tostring(u.id), tostring(row.gen))
    return true
end

-- forgetVirt(u): the car is gone for good (deleted, its record removed): drop its row
function Cars.forgetVirt(u)
    if not (u and u.id ~= nil) then return end
    local rows = virtRows()
    if rows then rows[tostring(u.id)] = nil end
    u.virt = nil
end

--------------------------------------------------------------------------
-- bind(rec): find the animals of units that have not got one yet, by id.
--------------------------------------------------------------------------
local function bind(rec)
    rec._carBindT = 0
    local units = rec.units
    local hi = Cars.headIndex(rec)
    if not units then rec._carUnbound = nil; return end
    local want, nWant = {}, 0
    local rows = Cars.VIRTUAL and virtRows() or nil
    for i = 1, #units do
        local u = units[i]
        if i ~= hi and not u.animal and u.id ~= nil then
            -- a car that left the loaded ground in an earlier session: it is made again at its
            -- place (virtTick); a body found by its id now is a stale copy and is removed
            if rows and not u.virt and rows[tostring(u.id)] then
                u.virt = rows[tostring(u.id)]
                u.gen = tonumber(u.virt.gen) or 0
            end
            want[u.id] = u
            if not u.virt then nWant = nWant + 1 end
        end
    end
    if nWant == 0 and not rows then rec._carUnbound = nil; return end
    local list = nil
    pcall(function() list = getCell():getAnimals() end)
    if list then
        for i = 0, list:size() - 1 do
            local a = list:get(i)
            local id = nil
            pcall(function() id = a:getAnimalID() end)
            local u = (id ~= nil) and want[id] or nil
            -- only a car BODY may be bound as a car: a truck, a coupler, a door or anybody's cow
            -- can carry the same number (an engine id is a random number under 10000)
            if u then
                local md = nil
                pcall(function() md = a:getModData() end)
                if not (md and md[MD_CAR] == true) then u = nil end
            end
            if u and u.virt then
                -- an older copy of a car that rides as numbers: never bound, removed
                if genOf(a) < (tonumber(u.virt.gen) or 0) then
                    despawn(a)
                    Cars.virtStats.stale = Cars.virtStats.stale + 1
                    say("removed a stale copy of car %s (gen %s, the car is gen %s)", tostring(id), tostring(genOf(a)),
                        tostring(u.virt.gen))
                end
                u = nil
            end
            if u then
                u.animal = a
                pcall(function() u.behavior = a:getBehavior() end)
                shield(a)
                readUnit(u)
                u.gen = genOf(a)
                want[id] = nil
                nWant = nWant - 1
                -- LEFT BEHIND by an older build (the body unloaded while the train rolled on): the
                -- body is not where the car is. Its state is taken and it is made again at its place.
                if Cars.VIRTUAL and not u.wreck and rec.route then
                    local ok, place = pcall(Cars.unitPose, rec, u)
                    local ax, ay = nil, nil
                    pcall(function() ax, ay = a:getX(), a:getY() end)
                    if ok and place and ax then
                        local d = math.sqrt((ax - place.x) ^ 2 + (ay - place.y) ^ 2)
                        if d > (Cars.VIRT_FAR or 4) then
                            Cars.virtStats.legacy = Cars.virtStats.legacy + 1
                            say("car %s: its body was found %.1f tiles from its place (%.1f,%.1f vs %.1f,%.1f)",
                                tostring(id), d, ax, ay, place.x, place.y)
                            virtualize(rec, u, string.format("its body was found %.0f tiles from its place", d))
                        end
                    end
                end
            end
        end
    end
    rec._carUnbound = (nWant > 0) or nil
end

--------------------------------------------------------------------------
-- update(rec, dt) -- from RR_TrainEntity.onTick after the locomotive is posed, on the rails
-- and on a wreck alike. On a wreck the cars stay rigid on the rails (pin 0): she came off,
-- they did not, and a wreck is not a thing to be coupled to.
--------------------------------------------------------------------------
local function slotsFor(rec, n)
    local s = rec._poseSlots
    if not s then s = {}; rec._poseSlots = s end
    for i = #s + 1, n do s[i] = RR.ConsistPose.newSlot() end
    return s
end

local function speedOf(rec)
    return math.abs((rec.drive and rec.drive.v) or rec.speed or 0)
end

-- virtTick(rec): the owning half of the virtual car, after the cars are posed this tick
local function virtTick(rec)
    local hi = Cars.headIndex(rec)
    local moving = (not rec.isCut) and speedOf(rec) > (Cars.VIRT_V or 0.05)
    local hHalf = headHalfCoupler(rec)
    for i, u in ipairs(rec.units) do
        if i ~= hi then
            local place = u.wreck or u.rigid
            if place and place.x then
                local hl = RR.Consist.halfCoupler(u, hHalf) or 7
                if u.virt then
                    if groundAround(place, hl, Cars.VIRT_BACK or 20) then respawn(rec, u, place) end
                elseif u.animal and moving and not u.wreck then
                    if Cars.onGround(u.animal) == nil then
                        u._offN = (u._offN or 0) + 1
                    else
                        u._offN = nil
                    end
                    if (u._offN or 0) >= (Cars.VIRT_OFF_CHECKS or 2) then
                        virtualize(rec, u, "its chunk unloaded under it")
                    elseif not groundAround(place, 0, Cars.VIRT_EDGE or 10) then
                        virtualize(rec, u, "it came near the edge of the loaded ground")
                    end
                end
            end
        end
    end
end

-- THE TRUCK'S THREE RAIL POINTS WITHOUT A TABLE APIECE (2026-11-05): RR_Spline.pointExt is sampleExt's x, y
-- and nothing else (no table, no direction, no atan2), each point keeping its own segment hint on the truck
-- (it moves a fraction of a segment a frame, so the binary search is almost never run). Exactly the same
-- numbers -- run_tests holds the three samplers equal over the authored main and a looped route.
-- Cars.LEAN_SPLINE = false -> sampleExt as before, for an A/B (the harness compares the two write for write).
Cars.LEAN_SPLINE = true
-- One truck: on the rails at its own distance (the body's along-slide included), heading the
-- chord over its axles, clamped against the body and chased per tile like the locomotive's.
-- ox, oy: the world offset + the calibration for its CAR's drawn heading, bodyH that heading's angle and
-- rate the chase rate -- the same for both trucks of a car, so the caller works them out once a car.
local function poseTruck(rec, t, ds, z, dt, axle, flip, ox, oy, bodyH, rate)
    local a = t.animal
    if not a then return end
    local px, py, fx, fy, rx, ry
    if Cars.LEAN_SPLINE ~= false then
        local hs = t._hs
        if not hs then hs = { p = {}, f = {}, r = {} }; t._hs = hs end
        px, py = RR.Spline.pointExt(rec.route, ds, hs.p)
        fx, fy = RR.Spline.pointExt(rec.route, ds + axle, hs.f)
        rx, ry = RR.Spline.pointExt(rec.route, ds - axle, hs.r)
    else
        local p = RR.Spline.sampleExt(rec.route, ds)
        local f = RR.Spline.sampleExt(rec.route, ds + axle)
        local r = RR.Spline.sampleExt(rec.route, ds - axle)
        px, py, fx, fy, rx, ry = p.x, p.y, f.x, f.y, r.x, r.y
    end
    local railH = RR.Geom.heading2d(rx, ry, fx, fy)
    local target = RR.Truck.targetHeading(bodyH, railH)
    t.heading = RR.Truck.stepHeading(t.heading, target, dt, rate)
    t.heading = RR.Truck.targetHeading(bodyH, t.heading)
    -- SETTLED: the chase has arrived (stepHeading returns the target itself once within its budget,
    -- and targetHeading hands an angle inside the limit back unchanged, so this is exact). Even at a
    -- stand the chase runs at MIN_YAW_RATE, so a still frame (below) waits until it has arrived.
    t._conv = (t.heading == target)
    local hx, hy = RR.Truck.dirFrom(t.heading)
    if flip then hx, hy = -hx, -hy end             -- a car turned end for end (sub-step 3d)
    writePart(a, px + ox, py + oy, z, hx, hy, 1.0, t.behavior)
end
-- truckFrame(rec, bodyC, bodyS) -> ox, oy, bodyH: what both trucks of one car are posed against
local function truckFrame(rec, bodyC, bodyS)
    local ox, oy = rec.ox or 0, rec.oy or 0
    if RR.Calib and RR.Calib.offsetFor then
        local cx, cy = RR.Calib.offsetFor(bodyC, bodyS)
        ox, oy = ox + (cx or 0), oy + (cy or 0)
    end
    return ox, oy, RR.Geom.heading2d(0, 0, bodyC, bodyS)
end

local function poseCoupler(c, x, y, z, dx, dy, vis)
    local a = c.animal
    if not a then return end
    c.vis = vis
    c._px, c._py, c._pz = x, y, z          -- held by the still path (a coupler stands in the open gap)
    writePart(a, x, y, z, dx, dy, vis, c.behavior)
end

-- A WRECK'S COUPLERS (finding #13, owner's decision 21.10): shown, each on its own end of its own
-- body -- the slot's drawn pose, which on a wreck is the frozen wreck pose (pin 0) -- at the same
-- station a free end stands at (sill + cover/2), pointing out of that end. sign +1 = the front
-- (route frame), -1 = the rear. Cars.WRECK_COUPLERS = false hides them instead (the 3.0 rc1 look).
Cars.WRECK_COUPLERS = true
function Cars.wreckCouplerVis() return (Cars.WRECK_COUPLERS == false) and 0 or 1 end
local function poseEndCoupler(c, s, sign, z, vis)
    if not c then return end
    local k = (s.hb or 0) + (s.cover or 0) * 0.5
    poseCoupler(c, s.x + sign * k * s.c, s.y + sign * k * s.s, z, sign * s.c, sign * s.s, vis)
end

-- wrecked(rec) -> true when any CAR of the consist is off the rails (the head's own state
-- is rec.derailed). What RR_TrainEntity refuses to move the train on.
function Cars.wrecked(rec) return Train.wrecked(rec) end

-- dead(rec) -> the index of the first CAR whose condition is 0, or nil. The other thing
-- RR_TrainEntity refuses to move the train on (3.B-2 part 2): a car at condition 0 holds
-- the consist the way OUT OF ORDER holds her, until a wrench puts something back. Reads
-- the same field the cascade reads, so a car that is dead is also the one that comes off
-- most readily -- one number, two consumers.
function Cars.dead(rec) return Train.dead(rec) end

-- mass(rec) -> kg: the whole consist, for Drive.step's `controls.mass` (3.B-2 part 2).
-- Her own mass is RR_Drive.C.MASS -- read here, never written down -- and a bare
-- locomotive answers exactly that number, so the physics of a train of one is unchanged.
--
-- A STANDING CUT (sub-step 3c reads its mass for the momentum of a coupling): its unit 1 is a
-- CAR, and RR_Consist.trainMass counts unit 1 as the head it is handed -- so for a cut the
-- "head" handed in is that car's own kind mass, never hers. Without this a cut of one 25 t car
-- would weigh 114 t and every coupling would lose half its speed.
function Cars.mass(rec) return Train.mass(rec) end

-- conditionOf(rec, i) -> the unit's condition as a repair reads it: hers from the engine,
-- a car's from the unit (1 when the car has never been debited).
function Cars.conditionOf(rec, i) return Train.conditionOf(rec, i) end

-- A truck under a WRECKED car rides rigidly with the body, like the locomotive's on hers.
local function poseTruckRigid(t, w, along, z)
    local a = t.animal
    if not a then return end
    t.heading = RR.Geom.heading2d(0, 0, w.dirX or 1, w.dirY or 0)
    t._conv = true                          -- rigid: nothing to chase
    writePart(a, (w.x or 0) + (w.dirX or 0) * along, (w.y or 0) + (w.dirY or 0) * along, z,
              w.dirX or 1, w.dirY or 0, 1.0, t.behavior)
end

-- poseDecal(u, pr, p, flip, z): the number plate or the chalk moniker on the car's DRAWN origin,
-- facing with the body, at the body's alpha (the cut-away and the interior take it with the side
-- it is painted on)
local function poseDecal(u, pr, p, flip, z)
    local a = pr and pr.animal
    if not a then return end
    local fx, fy = p.dirX or 1, p.dirY or 0
    if flip then fx, fy = -fx, -fy end
    pr.alpha = Cars.bodyAlpha(u)
    writePart(a, p.x or 0, p.y or 0, z, fx, fy, pr.alpha, pr.behavior)
end

-- poseWalls(rec, u, P, p, flip, z): THE FAR INNER WALLS (owner, 2026-10-03). A kind with
-- `farWalls` draws the inner face of a side wall while the door on the OTHER side is open at all
-- (RR_CarDoor.farWallShown): through an open doorway the far wall then shows the inside of the car
-- -- the stand's wall, the texture a man inside sees -- instead of the back of its own lettered
-- outer skin (the riding body is cullFace NONE). Spawned when wanted, removed when the door shuts:
-- a shut car carries no extra animal. At the body's alpha, so the cut-away and the interior take
-- it with the body (inside, RR_CarInteriorClient draws its own walls).
Cars.FAR_WALLS = true      -- live: false = no inner walls (the mirrored skin, for an A/B)
local function poseWalls(rec, u, P, p, flip, z)
    local K = RR.Consist.KINDS[u.kind or ""]
    local spec = K and K.farWalls
    if not spec then return end
    local D = RR.CarDoor
    local fx, fy = p.dirX or 1, p.dirY or 0
    if flip then fx, fy = -fx, -fy end
    for _, w in ipairs(spec) do
        P.walls = P.walls or {}
        local pr = P.walls[w.side]
        local want = Cars.FAR_WALLS ~= false and D ~= nil and D.farWallShown(u, w.side)
        if want and not pr and w.animal and AnimalDefinitions and AnimalDefinitions.getDef(w.animal) then
            pr = spawnPart(w.animal, p.x or 0, p.y or 0, z, headId(rec))
            P.walls[w.side] = pr
        elseif not want and pr then
            despawn(pr.animal)
            P.walls[w.side] = nil
            pr = nil
        end
        local a = pr and pr.animal
        if a then
            pr.alpha = Cars.bodyAlpha(u)
            writePart(a, p.x or 0, p.y or 0, z, fx, fy, pr.alpha, pr.behavior)
        end
    end
end

-- poseDoors(u, P, p, flip, z): each door on the car's DRAWN origin, moved along the car's drawn
-- facing by how far it is open (RR_CarDoor.offset), facing with the body. Its alpha is the
-- interior's (u._doorAlpha[side], RR_CarInteriorClient: the near door dissolves while he is
-- inside, as the near wall does), else 1.
local function poseDoors(u, P, p, flip, z)
    local D = RR.CarDoor
    local fx, fy = p.dirX or 1, p.dirY or 0
    if flip then fx, fy = -fx, -fy end
    -- the pose the doors were written at, kept for their contour on a hidden wall
    -- (RR_CarDoorOutline reads it: one source, so the contour cannot drift off the model)
    local dp = P.doorPose
    if not dp then dp = {}; P.doorPose = dp end
    dp.x, dp.y, dp.z, dp.dirX, dp.dirY = p.x or 0, p.y or 0, z, fx, fy
    local da = u._doorAlpha
    for side, dr in pairs(P.doors) do
        local a = dr.animal
        if a then
            local wx, wy, wfx, wfy           -- the write, made once below (writePart)
            if D and D.isSwing(dr.spec) then
                -- A HINGED door (the caboose, Task 3.F phase 2): its mesh origin is the hinge in
                -- plan, so it stands at the car's drawn origin plus the hinge's (u, w) -- u along
                -- the drawn facing, w along (fy, -fx) -- AT THE CAR'S OWN z (never above it: a part
                -- is an IsoPlayer and the engine drops one standing over nothing; the first build
                -- stood the doors 0.46 up and every landing played a human cry, owner 2026-10-08),
                -- facing the drawn facing turned by how far open it is (RR_CarDoor.swingFacing).
                -- The drawn frame already carries `u.f`. At the body's alpha: the cut-away and the
                -- inside view take it with the body.
                local s = dr.spec
                local hu, hw = tonumber(s.u) or 0, tonumber(s.w) or 0
                -- a door shaking under a blow (phase 8, vanilla's Hit_Door in plan and yaw): across the
                -- shut leaf is along the car, along the leaf is across it
                local sh = u.doors and u.doors[side] and u.doors[side].shake
                local shA = 0
                if sh and sh.on then hu, hw, shA = hu + (sh.w or 0), hw + (sh.u or 0), math.rad(sh.a or 0) end
                wx, wy = (p.x or 0) + hu * fx + hw * fy, (p.y or 0) + hu * fy - hw * fx
                local sx, sy = D.swingFacing(fx, fy, u, s)
                if shA ~= 0 then
                    local c, sn = math.cos(shA), math.sin(shA)
                    sx, sy = sx * c - sy * sn, sx * sn + sy * c
                end
                wfx, wfy = sx, sy
                -- like a sliding door: the interior's (u._doorAlpha -- seen from inside, a door is drawn
                -- WITH ITS WALL, the far one shown, the near one gone), then the cut-away's. Phase 3's
                -- first cut took the body's alpha, so from inside the far door vanished with the body
                -- (owner, 2026-10-09)
                dr.alpha = (da and da[side]) or 1.0
                if u._cutAlpha and u._cutAlpha < dr.alpha then dr.alpha = u._cutAlpha end
            else
                local off = D and D.offset(u, dr.spec) or 0
                wx, wy, wfx, wfy = (p.x or 0) + fx * off, (p.y or 0) + fy * off, fx, fy
                dr.alpha = (da and da[side]) or 1.0
                -- the cut-away takes both doors with the body (RR_CutawayClient)
                if u._cutAlpha and u._cutAlpha < dr.alpha then dr.alpha = u._cutAlpha end
            end
            -- a door the zombies broke (Task 3.F phase 8) is not drawn: the part stays bound (so
            -- the part bookkeeping -- owned lists, the lost-part rebuild -- is untouched) and is
            -- held at alpha 0 here and by the pins until a new door is hung
            if D and D.isGone and D.isGone(u, side) then dr.alpha = 0 end
            writePart(a, wx, wy, z, wfx, wfy, dr.alpha, dr.behavior)
        end
    end
end

--------------------------------------------------------------------------
-- DRAW AND OWN ARE TWO HALVES (step 4a, 2026-09-21; ROLLING_STOCK_DESIGN 10.5 "Клиент MP",
-- audit E3 / E4 / E12). This function used to be the whole of Cars.update, and it stood down on
-- a connected client -- so in multiplayer a car was drawn rigid by RR_MPClient, with no trucks,
-- no couplers, no ConsistPose and its `f` flag read by nobody. It is now the DRAWING half: the
-- rigid poses, ConsistPose (COUPLE_PIN), the fade of the couplers, `f`, the trucks, a wreck's
-- rigid trucks -- things every process that draws a train needs and none owns. What is not in
-- it is the OWNING half, which stays in Cars.update and in singleplayer only: binding a car's
-- animal (bind, on its timer), spawning a body (attach), the save and the orphan sweep. A
-- multiplayer client binds its cars itself (RR_MPClient.rebindUnits) and never spawns a body --
-- the body is the server's animal.
--
--   headPose  -- HER drawn pose (singleplayer: rec.lastPose; a client: the render pose)
--   dRef      -- the mileage the cars hang off (singleplayer: rec.distance; a client: pose.d).
--                NIL means "no mileage to hang them off" -- a derailed train on a client, or a
--                pose that came off the world-space fallback -- and the cars are then laid out
--                behind her along her heading, each at its own offset, which is what the
--                server's pinWreck does with their bodies. Their trucks ride rigidly under them.
--   writeBody(rec, u, p, flip, z) -- how THIS process writes a car's body at its drawn pose p;
--                nil = it does not (the co-op host, whose server half already writes them).
-- A cut (no locomotive) is drawn by singleplayer only; there are no cuts on a server before 4d.
--------------------------------------------------------------------------
local function drawBodySP(rec, u, p, flip, z)
    local a = u.animal
    local dx, dy = p.dirX, p.dirY
    if flip then dx, dy = -p.dirX, -p.dirY end
    -- u._intAlpha: the car opened to a player standing in it (RR_CarInteriorClient owns the
    -- value, this file writes it -- one owner of the animal's alpha); nil = 1
    writePart(a, p.x, p.y, z, dx, dy, Cars.bodyAlpha(u), u.behavior)
end

-- a car laid behind her along her heading at its own offset (a car at her nose: ahead of her)
local function linePose(hp, u)
    local off = tonumber(u.offset) or 0
    local p = u._linePose or {}
    u._linePose = p
    local dx, dy = hp.dirX or 1, hp.dirY or 0
    p.x, p.y, p.z = (hp.x or 0) - dx * off, (hp.y or 0) - dy * off, hp.z or 0
    p.dirX, p.dirY, p.d = dx, dy, nil
    return p
end

local function activePlayers() return getNumActivePlayers() end
local function drawCars(rec, dt, headPose, dRef, writeBody)
    Cars._calls = Cars._calls + 1
    Cars._slow = slowStep(rec)
    -- no table of dead objects: emptied every 3000 draws -- counted as a DIFFERENCE, because the call that
    -- would land on a multiple of 3000 is a still frame fourteen times in fifteen at a stand
    if Cars._calls - (Cars._resetAt or 0) >= 3000 then
        Cars._resetAt = Cars._calls
        Cars._shot, Cars._blk, faceX, faceY = {}, {}, {}, {}
    end
    local okN, nP = pcall(activePlayers)
    Cars._alphaN = (okN and type(nP) == "number" and nP >= 1 and nP <= 4) and nP or 4
    local hi = Cars.headIndex(rec)          -- nil in a standing cut
    local lineMode = (hi ~= nil) and (dRef == nil)
    local units = rec.units
    local n = #units
    local slots = slotsFor(rec, n)
    local hHalf = headHalfCoupler(rec)
    local size = locoSize(rec)
    local hullL, hullW = RR.Body.hullExtents(size)
    local anyWreck = Cars.wrecked(rec)
    local ref = hi or 1
    local h = slots[ref]

    if hi ~= nil then
        -- the head: her drawn pose, never moved -- wherever she stands in the list (3g)
        local lp = headPose
        h.rx, h.ry, h.rc, h.rs = lp.x, lp.y, lp.dirX or 1, lp.dirY or 0
        h.hw, h.hb, h.wd = headHalfWheelbase(rec), hullL * 0.5, hullW * 0.5
        h.cover = hHalf - h.hb
    end
    -- the cars: rigid on the rails. `u.rigid` is THE PHYSICAL POSE (RR_Body.trainPose reads
    -- it for every sweep -- 3.B-2); a wrecked car is drawn and measured at its frozen `u.wreck`.
    -- In a CUT (no locomotive) unit 1 is a car too and is the reference ConsistPose never moves,
    -- exactly as she is in a train; the record's lastPose is then ITS physical pose, which is
    -- what RR_Body.trainPose(rec, 1) answers for every sweep.
    -- EVERY POSE HERE IS IN THE ROUTE FRAME (+ toward rising mileage), a car turned end for end
    -- (`u.f`, sub-step 3d) included: the joints, the walls and ConsistPose all measure the car
    -- the same way whichever way it points, and the turn is written into the drawn FACING only.
    for i = 1, n do
        if i ~= hi then
            local u = units[i]
            local p
            if lineMode then p = linePose(headPose, u) else p = Cars.unitPose(rec, u, dRef) end
            u.rigid = p
            local w = u.wreck
            local s = slots[i]
            if w then
                s.rx, s.ry, s.rc, s.rs = w.x, w.y, w.dirX, w.dirY
            else
                s.rx, s.ry, s.rc, s.rs = p.x, p.y, p.dirX, p.dirY
            end
            s.hw = RR.Consist.halfWheelbase(u, headHalfWheelbase(rec))
            s.hb = RR.Consist.halfBody(u, h.hb)
            s.wd = RR.Consist.halfWidth(u, h.wd)
            s.cover = RR.Consist.halfCoupler(u, hHalf) - s.hb
            u._rigidZ, u._dn = (w and w.z) or p.z or 0, p.d
        end
    end
    -- a cut's own physical pose is its first car's (see above)
    if hi == nil then rec.lastPose = units[1].wreck or units[1].rigid end

    local travel = nil
    if rec._carLastD ~= nil and dRef ~= nil then travel = math.abs(dRef - rec._carLastD) end
    rec._carLastD = dRef
    -- A WRECK COMING OR GOING SNAPS THE COUPLER FADE (MP run 4, finding #13, 2026-10-22). The fade
    -- chases its target per TILE OF TRAVEL, and a train that has just been put back on the rails is
    -- standing: a fade left at 0 by the wreck never came back (*"after re-railing her the couplers
    -- were gone"*). A change of state is a re-rail or a spawn in ConsistPose's own sense (its
    -- VIS_SNAP_TILES rule), so it is solved with no travel, i.e. snapped to the target.
    local wreckNow = (rec.derailed or anyWreck) and true or false
    if rec._carWreckState ~= nil and rec._carWreckState ~= wreckNow then travel = nil end
    rec._carWreckState = wreckNow
    local pin = RR.Consist.COUPLE_PIN or 0
    -- A STANDING CUT is drawn by its own knob (risk 2 of part IX §9.4, decided by measurement:
    -- see Cars.CUT_PIN; nil = COUPLE_PIN, which is what the measurement chose).
    if hi == nil and Cars.CUT_PIN ~= nil then pin = Cars.CUT_PIN end
    -- a wreck anywhere in the train tows nothing: every body is drawn where it physically is
    if rec.derailed or anyWreck then pin = 0 end
    RR.ConsistPose.solve(slots, n, pin, travel, ref)
    if hi ~= 1 then
        -- the FRONT-MOST unit is a car (a cut, or cars coupled at her nose): nothing is coupled
        -- in front of it, so its front coupler is a free one, standing past its front sill along
        -- its own axis and fully visible (solve never places the front-most unit's front coupler
        -- -- in a train with nothing ahead of her that is her pilot, not a model)
        local s1 = slots[1]
        local k = s1.hb + s1.cover * 0.5
        s1.cfx, s1.cfy, s1.cfdx, s1.cfdy = s1.x + k * s1.c, s1.y + k * s1.s, s1.c, s1.s
        s1.vis = 1
    end
    -- A JOINT WITH A WRECKED UNIT AT EITHER SIDE (slot i's joint is the pair between unit i-1 and
    -- unit i, whichever of them is her). Until 2026-10-22 its couplers were HIDDEN, by writing 0
    -- into the slot's `vis` -- the fade's own memory, which only travel brings back, so a train
    -- re-railed and standing kept its couplers hidden for good (finding #13). The owner's decision
    -- (21.10): a wreck SHOWS its couplers, each standing on its own end of its own body, turned with
    -- it -- rigid to the wreck pose, as its trucks are -- not on the joint line, which on a folded
    -- accordion is a line between two bodies lying apart. The flag is written fresh every frame and
    -- the fade's memory is never touched. Cars.WRECK_COUPLERS = false hides them (the old look).
    for i = 1, n do slots[i].wreckJoint = nil end
    if wreckNow then
        local function off(k) if k == hi then return rec.derailed and true or false end return units[k].wreck ~= nil end
        for i = 2, n do
            if off(i) or off(i - 1) then slots[i].wreckJoint = true end
        end
    end
    -- her own couplers (RR_Trucks.poseCouplers, 2026-09-27) read her slot and her neighbours'
    -- visibility off these slots -- but only a solve made THIS frame, which this stamp says
    if hi ~= nil then rec._cplStamp = (rec._cplStamp or 0) + 1 end

    local rate = nil           -- the trucks' chase rate: the record's speed, worked out once a draw
    for i = 1, n do
      if i ~= hi then
        local u = units[i]
        local s = slots[i]
        local z = u._rigidZ or 0
        -- Posed whether or not its animal is bound: the car BEHIND hangs off this pose.
        local p = u.pose or {}
        u.pose = p
        p.x, p.y, p.z, p.dirX, p.dirY, p.d = s.x, s.y, z, s.c, s.s, u._dn
        local flip = (u.f == true)
        local a = u.animal
        if a then
            if writeBody then writeBody(rec, u, p, flip, z) end
            ensureParts(rec, u, p.x, p.y, z)
            -- a still frame's lost-part check found a part off the ground (stillTick, u._partRebuild): that
            -- frame counted the check, so it is not counted twice here
            local rebuild = u._partRebuild
            u._partRebuild = nil
            if not rebuild then rebuild = Cars.partsOffGround(u, a) end
            if rebuild then
                if not (Cars.REBUILD_RUNNING_ONLY and Cars.rebuildRunning(rec, u, p.x, p.y, z)) then
                    removeParts(u)
                    ensureParts(rec, u, p.x, p.y, z)
                end
            end
            if u.parts then completeDecals(rec, u, p.x, p.y, z) end
        end
        local P = u.parts
        if P and u.wreck then
            poseTruckRigid(P.trucks[1], u.wreck, s.hw, z)
            poseTruckRigid(P.trucks[2], u.wreck, -s.hw, z)
            -- both ends of a wreck are wreck joints (or free): rigid on its own body, shown
            poseEndCoupler(P.couplers[1], s, 1, z, Cars.wreckCouplerVis())
            poseEndCoupler(P.couplers[2], s, -1, z, Cars.wreckCouplerVis())
        elseif P then
            if lineMode then
                -- no mileage to put a truck on the rails from: it rides rigidly under its body
                poseTruckRigid(P.trucks[1], p, s.hw, z)
                poseTruckRigid(P.trucks[2], p, -s.hw, z)
            else
            local K = RR.Consist.KINDS[u.kind or ""]
            local axle = (K and K.truckAxleHalf) or 0.9
            local ox, oy, bodyH = truckFrame(rec, s.c, s.s)
            if rate == nil then rate = RR.Truck.chaseRate(speedOf(rec)) end
            poseTruck(rec, P.trucks[1], u._dn + s.hw + s.af, z, dt, axle, flip, ox, oy, bodyH, rate)
            poseTruck(rec, P.trucks[2], u._dn - s.hw + s.ar, z, dt, axle, flip, ox, oy, bodyH, rate)
            end
            -- a sound car beside a wreck: the coupler at that joint stands on its own end too
            if s.wreckJoint then
                poseEndCoupler(P.couplers[1], s, 1, z, Cars.wreckCouplerVis())
            else
                poseCoupler(P.couplers[1], s.cfx, s.cfy, z, s.cfdx, s.cfdy, s.vis)
            end
            if i < n and slots[i + 1].wreckJoint then
                poseEndCoupler(P.couplers[2], s, -1, z, Cars.wreckCouplerVis())
            else
                local rearVis = (i < n) and slots[i + 1].vis or 1
                poseCoupler(P.couplers[2], s.crx, s.cry, z, s.crdx, s.crdy, rearVis)
            end
        end
        if P and P.doors then poseDoors(u, P, p, flip, z) end
        if P then poseWalls(rec, u, P, p, flip, z) end
        if P and P.plate then poseDecal(u, P.plate, p, flip, z) end
        if P and P.moniker then poseDecal(u, P.moniker, p, flip, z) end
      end
    end
    -- Task 3.G item 1: under a 3D renderer every car model here is drawn as pieces off what was
    -- just written (RR_BodyPieces.mirrorCars) -- after ALL of this frame's writes, or a piece lags
    if RR.BodyPieces and RR.BodyPieces.mirrorCars then pcall(RR.BodyPieces.mirrorCars, rec) end
end

--------------------------------------------------------------------------
-- A STANDING RECORD IS NOT RE-POSED EVERY TICK (2026-11-04, players' reports: "almost 20% of the frame
-- rate"; the owner's profile the same day: `cuts/cars pose` 3.2 ms a call for a yard's standing cut).
-- drawCars puts every body, truck, coupler, door, wall, plate and moniker of every car where it already
-- stands -- three spline samples a truck, the ConsistPose solve, five engine writes a part -- on every
-- tick, for a train or a cut that has not moved since the last one. So while NOTHING drawCars reads has
-- changed -- her pose and mileage, the composition, every unit's animal, parts, wreck pose, turn, the
-- cut-away's and the interior's alphas, every door shut or open and still and unshaken -- a tick between
-- full draws only re-writes what the engine can undo between our writes:
--   * every part's FACING (a model the engine re-creates, re-entering the screen, comes back at angle 0);
--   * every COUPLER's position too (a coupler stands in the open gap between two hulls, where a man may
--     walk through it);
-- and the per-frame alpha pin (Cars.pinAlpha, from OnTickEvenPaused) goes on as before. A full draw still
-- comes every STILL_FULL_EVERY ticks, on the shield / blockMovement clock (SLOW_EVERY) and on the lost-
-- part check's clock (PART_SQUARE_EVERY), so neither of those slows down. Her couplers read this tick's
-- solve off the slots (RR_Trucks.poseCouplers) -- the slots of the last full draw ARE this tick's, she
-- has not moved -- so the stamp is bumped as a full draw bumps it. Knob Cars.STILL_SKIP = false -> every
-- tick a full draw, as before.
--
-- AND A CONNECTED CLIENT'S RENDER PASS TOO (2026-11-04, the MP client's profile: `render/cuts` 2.0-5.2 ms
-- of every frame, `render/cars draw` up to 3.4 -- a yard's standing cuts re-drawn sixty times a second).
-- Cars.draw asks the same question with the RENDER pose and mileage it is handed (her pose there is the
-- interpolated one, not lastPose; a cut's mileage is its own). What a still frame skips is held elsewhere
-- on a client: every car body is put back where it was last drawn from the tick (RR_MPClient.repinBodies,
-- off `u._drawPose`), every part's alpha is pinned from the tick (pinAlphaAll), and a remote body's facing
-- is the engine's, copied from the server's object while it stands. Knob Cars.STILL_DRAW = false -> the
-- MP render pass draws in full every frame, as before.
-- Two more conditions came with it, and the first is true in singleplayer as well: a car's truck chases
-- its rail heading at MIN_YAW_RATE even at a stand, so a train that stops ON a node has trucks still
-- turning -- a still frame waits until every truck has arrived (`t._conv`), or the swing would finish in
-- jumps at each full draw. And under a 3D renderer the pieces are not re-mirrored on a still frame but
-- HELD (RR_BodyPieces.holdCars: the position, facing, glow, cell pin, the MP hold and the lost-piece check).
-- The position is in that list because the ENGINE moves a piece between our writes: it caps a lifted
-- character's z at its square's level + 0.99999 on every update (owner, 2026-11-05: parts sank into the
-- ground after a stop and flickered back on every full draw -- RR_BodyPieces.update has the note).
--------------------------------------------------------------------------
Cars.STILL_SKIP = true
Cars.STILL_DRAW = true
Cars.STILL_FULL_EVERY = 15
Cars.CLOCKS_ON_STILL = true      -- the lost-part check and the shield tick run ON a still frame (stillTick)
Cars.stillFull, Cars.stillSkips = 0, 0

-- WHY A RECORD WAS DRAWN IN FULL, COUNTED (2026-11-05, the MP run: `render/cars draw` 2.8 ms a frame on a
-- STANDING train -- a full draw's price on every frame -- and only the LAST refusal kept, in a report
-- nobody had run). Every full draw is booked under the reason stillTick gave ("rolling" and "her pose"
-- on the move; the three clocks -- full-draw, shield, lost-part -- are the expected ~1 in 8 at a stand;
-- anything else dominating a stand is the defect). A cut's reasons carry "cut ". Printed with every
-- client profiler block (RR_Prof EXTRA) and by RR.Cars.report().
Cars.whyN, Cars._winFull, Cars._winSkips = {}, 0, 0
local function noteWhy(rec)
    local w = Cars.stillWhy or "?"
    if Cars.headIndex and rec and Cars.headIndex(rec) == nil then w = "cut " .. w end
    Cars.whyN[w] = (Cars.whyN[w] or 0) + 1
end
function Cars.stillLine(reset)
    local full, skips = Cars.stillFull - Cars._winFull, Cars.stillSkips - Cars._winSkips
    local rows = {}
    for k, n in pairs(Cars.whyN) do rows[#rows + 1] = { k = k, n = n } end
    table.sort(rows, function(a, b) return a.n > b.n end)
    local s = {}
    for i = 1, math.min(#rows, 8) do s[#s + 1] = rows[i].k .. "=" .. rows[i].n end
    local line = string.format("[Railroader] prof: cars -- %d still frame(s), %d full draw(s); full draws by reason: %s",
        skips, full, (#s > 0) and table.concat(s, ", ") or "none")
    if reset then Cars.whyN, Cars._winFull, Cars._winSkips = {}, Cars.stillFull, Cars.stillSkips end
    return line
end
if RR.Prof and RR.Prof.addExtra then RR.Prof.addExtra("cars", Cars.stillLine) end

local function threeD()
    local V = RR.View
    if not (V and V.caps) then return false end
    local ok, caps = pcall(V.caps)
    return ok and caps and caps.splitBody == true or false
end

local function doorsSig(u)
    local ds = u.doors
    if not ds then return 0, true end
    local g = 0
    for side, d in pairs(ds) do
        if d.f ~= d.t then return 0, false end                 -- sliding / swinging: not still
        if d.shake and d.shake.on then return 0, false end     -- shaking under a blow: not still
        if d.gone then g = g + ((side < 0) and 1 or 2) end
        if d.f == 1 then g = g + ((side < 0) and 4 or 8) end
    end
    return g, true
end

-- seen(t): a part's animal the lean writes have already shielded (a NEW object -- a part rebuilt, a plate
-- made again in place -- is not, and its first frame must be a full draw: defect (N))
local function seen(t)
    local a = t and t.animal
    return a == nil or Cars._shot[a] == true
end
-- bodyToo: the BODY was written through this file (singleplayer's drawBodySP); a connected client's
-- body writer (RR_MPClient.drawCarBody) shields it itself, so this file has no record of it
local function partsSeen(u, bodyToo)
    if bodyToo and not seen(u) then return false end
    local P = u.parts
    if not P then return true end
    for k = 1, 2 do
        if not seen(P.trucks and P.trucks[k]) or not seen(P.couplers and P.couplers[k]) then return false end
    end
    for _, dr in pairs(P.doors or {}) do if not seen(dr) then return false end end
    for _, w in pairs(P.walls or {}) do if not seen(w) then return false end end
    return seen(P.plate) and seen(P.moniker)
end

-- trucksSettled(u): both of the car's trucks have arrived at their heading (poseTruck's `_conv`)
local function trucksSettled(u)
    local P = u.parts
    local tr = P and P.trucks
    if not tr then return true end
    for k = 1, 2 do
        local t = tr[k]
        if t and t.animal and t._conv ~= true then return false end
    end
    return true
end

-- stillOK(rec, hp, dRef, wb): nothing drawCars reads has changed since the full draw that stored
-- rec._still. hp / dRef are the head pose and mileage the draw is handed (singleplayer: lastPose and
-- the record's distance; a connected client: the render pose and its mileage); wb the body writer.
local function stillOK(rec, hp, dRef, wb)
    local s = rec._still
    if not s then return false, "no baseline" end
    if rec.route ~= s.route or dRef ~= s.d or (rec.derailed and true or false) ~= s.der then
        return false, "route / mileage / derailed"
    end
    if wb ~= s.wb or rec.ox ~= s.ox or rec.oy ~= s.oy or rec.oz ~= s.oz then
        return false, "the body writer / the world offset"
    end
    -- the live knobs drawCars reads: a change is drawn on the next tick, not 15 later
    if s.kw ~= Cars.WRECK_COUPLERS or s.kf ~= Cars.FAR_WALLS or s.kp ~= RR.Consist.COUPLE_PIN
       or s.kc ~= Cars.CUT_PIN or s.kparts ~= Cars.PARTS then return false, "a knob" end
    if Cars.headIndex(rec) ~= nil then
        local v = (rec.drive and rec.drive.v) or 0
        if v > 1e-9 or v < -1e-9 then return false, "rolling" end
        if not hp or hp.x ~= s.x or hp.y ~= s.y or hp.z ~= s.z or hp.dirX ~= s.dx or hp.dirY ~= s.dy then
            return false, "her pose"
        end
    end
    local units = rec.units
    if #units ~= s.n then return false, "the composition" end
    local hi = Cars.headIndex(rec)          -- her own unit is RR_TrainEntity's to shield, not this file's
    local bodyToo = (wb == drawBodySP)
    for i = 1, #units do
        local u, k = units[i], s[i]
        if not k or k.u ~= u or k.a ~= u.animal or k.P ~= u.parts or k.w ~= u.wreck or k.f ~= u.f or k.virt ~= u.virt then
            return false, "a unit's animal / parts / wreck / turn"
        end
        if k.off ~= u.offset or k.kind ~= u.kind then return false, "a unit's offset / kind" end
        if k.ca ~= u._cutAlpha or k.ia ~= u._intAlpha then return false, "a cut-away / interior alpha" end
        local da = u._doorAlpha
        if (da and da[-1]) ~= k.dl or (da and da[1]) ~= k.dr then return false, "a door's alpha" end
        local g, still = doorsSig(u)
        if not still or g ~= k.g then return false, "a door moving / shaking / broken" end
        if i ~= hi then
            if not partsSeen(u, bodyToo) then return false, "a part not shielded yet (a fresh object)" end
            if not trucksSettled(u) then return false, "a truck still turning" end
        end
    end
    return true, nil
end

-- stillKeep(rec, hp, dRef, wb): what the full draw just drew, for the next ticks to compare against
local function stillKeep(rec, hp, dRef, wb)
    local s = rec._still or {}
    rec._still = s
    s.route, s.d, s.der = rec.route, dRef, (rec.derailed and true or false)
    s.wb, s.ox, s.oy, s.oz = wb, rec.ox, rec.oy, rec.oz
    s.kw, s.kf, s.kp, s.kc, s.kparts = Cars.WRECK_COUPLERS, Cars.FAR_WALLS, RR.Consist.COUPLE_PIN, Cars.CUT_PIN, Cars.PARTS
    s.x, s.y, s.z, s.dx, s.dy = hp and hp.x, hp and hp.y, hp and hp.z, hp and hp.dirX, hp and hp.dirY
    local units = rec.units
    s.n = #units
    for i = 1, #units do
        local u = units[i]
        local k = s[i] or {}
        s[i] = k
        k.u, k.a, k.P, k.w, k.f, k.virt = u, u.animal, u.parts, u.wreck, u.f, u.virt
        k.off, k.kind = u.offset, u.kind
        k.ca, k.ia = u._cutAlpha, u._intAlpha
        local da = u._doorAlpha
        k.dl, k.dr = da and da[-1], da and da[1]
        local g, still = doorsSig(u)
        k.g = still and g or -1             -- drawn while a door moved: never a baseline to stand still on
    end
    for i = #units + 1, #s do s[i] = nil end
    rec._stillAge = 0
end

local function reface(t)
    local a = t and t.animal
    if a and faceX[a] then pcall(writeFace, a, faceX[a], faceY[a]) end
end
local function refaceUnit(u)
    local a = u.animal
    if a and faceX[a] then pcall(writeFace, a, faceX[a], faceY[a]) end
    local P = u.parts
    if not P then return end
    for k = 1, 2 do
        reface(P.trucks and P.trucks[k])
        local c = P.couplers and P.couplers[k]
        if c and c.animal and c._px then pcall(writePos, c.animal, c._px, c._py, c._pz) end
        reface(c)
    end
    for _, dr in pairs(P.doors or {}) do reface(dr) end
    for _, w in pairs(P.walls or {}) do reface(w) end
    reface(P.plate)
    reface(P.moniker)
end

-- shieldStill(rec, bodyToo): the slow tick of the lean writes on a STILL frame -- the shield and
-- blockMovement of every part (and, where this file writes the body -- singleplayer's drawBodySP -- of the
-- body), which a full draw would have written on the same tick. blockMovement has to come back within 8 s
-- (BaseAnimalBehavior), the slow tick is ~30 draws.
local function shieldOne(pr)
    local a = pr and pr.animal
    if not a then return end
    pcall(setShootableOff, a)
    if pr.behavior then pcall(blockMove, pr.behavior) end
end
local function shieldStill(rec, bodyToo)
    local was = Cars._slow
    Cars._slow = true
    local hi = Cars.headIndex(rec)
    for i, u in ipairs(rec.units) do
        if i ~= hi then
            if bodyToo and u.animal then shieldOne(u) end
            local P = u.parts
            if P then
                for k = 1, 2 do shieldOne(P.trucks and P.trucks[k]); shieldOne(P.couplers and P.couplers[k]) end
                for _, dr in pairs(P.doors or {}) do shieldOne(dr) end
                for _, w in pairs(P.walls or {}) do shieldOne(w) end
                shieldOne(P.plate)
                shieldOne(P.moniker)
            end
        end
    end
    Cars._slow = was
    Cars.stillShields = (Cars.stillShields or 0) + 1
end

-- pinDimmed(rec): a STILL tick re-writes the alpha of every part drawn below full opacity -- a body the
-- inside view or the cut-away has dissolved, a door, a far wall, a plate, a faded coupler. The full draw
-- wrote them from OnTick, AFTER the engine's world update, i.e. the last word before the render; the only
-- other pin (pinAlpha) runs from OnTickEvenPaused, which fires BEFORE that update, so the engine's own
-- per-frame visibility pass got the last word on a still tick and pulled a dissolved body back towards 1
-- (owner, 2026-11-06: standing in a boxcar in iso, its two near walls flickered instead of staying gone --
-- 3.1.1's still path). A part at 1 needs nothing: the engine pulls it to 1 itself, and pinAlpha holds it.
local function pinDimmed(rec)
    local hi = Cars.headIndex(rec)
    for i = 1, #rec.units do
        local u = rec.units[i]
        if i ~= hi and u.animal then
            local b = Cars.bodyAlpha(u)
            if b < 1 then pcall(alphaSet, u.animal, b) end
        end
        local P = u.parts
        if P then
            for k = 1, 2 do
                local c = P.couplers and P.couplers[k]
                if c and c.animal and c.vis and c.vis < 1 then pcall(alphaSet, c.animal, c.vis) end
            end
            for _, dr in pairs(P.doors or {}) do
                if dr.animal and dr.alpha and dr.alpha < 1 then pcall(alphaSet, dr.animal, dr.alpha) end
            end
            for _, w in pairs(P.walls or {}) do
                if w.animal and w.alpha and w.alpha < 1 then pcall(alphaSet, w.animal, w.alpha) end
            end
            local pl, mo = P.plate, P.moniker
            if pl and pl.animal and pl.alpha and pl.alpha < 1 then pcall(alphaSet, pl.animal, pl.alpha) end
            if mo and mo.animal and mo.alpha and mo.alpha < 1 then pcall(alphaSet, mo.animal, mo.alpha) end
        end
    end
end
Cars.STILL_PIN_DIMMED = true      -- live: false = the 3.1.1 still tick (no alpha write; the flicker)

-- stillTick(rec, hp, dRef, wb) -> true when this tick was handled without a full draw
local function stillTick(rec, hp, dRef, wb)
    -- PART_WRITE_LEAN = false is "every write every frame" (the old cost): no still ticks either
    if Cars.STILL_SKIP == false or Cars.PART_WRITE_LEAN == false then Cars.stillWhy = "knob off"; return false end
    -- under a 3D renderer the pieces are HELD on a still tick (RR_BodyPieces.holdCars); without that
    -- function, or with its knob off, a 3D frame is a full draw as before
    local td = threeD()
    local BPm = RR.BodyPieces
    if td and not (BPm and BPm.holdCars and BPm.STILL_HOLD ~= false) then
        Cars.stillWhy = "a 3D renderer"; return false
    end
    local s0 = rec._still
    if s0 and s0.td ~= td then Cars.stillWhy = "the renderer changed"; return false end
    local okS, why = stillOK(rec, hp, dRef, wb)
    if not okS then Cars.stillWhy = why; return false end
    rec._stillAge = (rec._stillAge or 0) + 1
    if rec._stillAge >= (Cars.STILL_FULL_EVERY or 15) then Cars.stillWhy = "the full-draw clock"; return false end
    -- THE TWO CLOCKS RUN ON THE STILL FRAME ITSELF (2026-11-05, the MP runs: at a stand "the lost-part
    -- check's clock" and "the shield clock" were most of the full draws -- 40-117 and 14-38 per 20 s --
    -- and a full draw of a long train is 5-10 ms, a still frame 0.6-3). Each used to refuse the still frame
    -- whenever it came round; the cars' lost-part clocks drift apart (each counts from its own rebuild), so a
    -- long train refused one still frame in three. Now the check is made here -- four reads a car -- and a
    -- full draw comes only when it finds a part off the ground; the shield is written here on its slow tick.
    -- Knob Cars.CLOCKS_ON_STILL = false: both refuse the still frame again, as before.
    local slowNow = slowPeek(rec)
    local every = Cars.PART_SQUARE_EVERY or 0
    local units = rec.units
    if Cars.CLOCKS_ON_STILL == false then
        if slowNow then Cars.stillWhy = "the shield clock"; return false end
        if every > 0 then
            for i = 1, #units do
                local u = units[i]
                if u.parts and u.animal and (u._partChk or 0) + 1 >= every then
                    Cars.stillWhy = "the lost-part check's clock"
                    return false
                end
            end
            for i = 1, #units do
                local u = units[i]
                if u.parts and u.animal then u._partChk = (u._partChk or 0) + 1 end
            end
        end
    else
        if every > 0 then
            for i = 1, #units do
                local u = units[i]
                if u.parts and u.animal then
                    if Cars.partsOffGround(u, u.animal) then
                        u._partRebuild = true              -- drawCars rebuilds it on the full draw
                        Cars.stillWhy = "a part off the ground"
                        return false
                    end
                    -- the decal check that follows each on-ground check (u._partChk back at 0)
                    local p = u.pose
                    if u._partChk == 0 and u.parts and p then completeDecals(rec, u, p.x, p.y, u._rigidZ or 0) end
                end
            end
        end
        if slowNow then shieldStill(rec, wb == drawBodySP) end
    end
    Cars._calls = Cars._calls + 1
    slowStep(rec)
    for i = 1, #units do refaceUnit(units[i]) end
    if Cars.STILL_PIN_DIMMED ~= false then pinDimmed(rec) end
    if td then pcall(BPm.holdCars, rec) end
    if Cars.headIndex(rec) ~= nil then rec._cplStamp = (rec._cplStamp or 0) + 1 end
    Cars.stillSkips = Cars.stillSkips + 1
    return true
end

-- fullDraw(rec, dt, hp, dRef, wb): a full draw and the baseline the next ticks compare against
local function fullDraw(rec, dt, hp, dRef, wb)
    drawCars(rec, dt, hp, dRef, wb)
    -- a cut's own pose is written by the draw (its first car's); her pose is the one handed in
    stillKeep(rec, (Cars.headIndex(rec) ~= nil) and hp or rec.lastPose, dRef, wb)
    rec._still.td = threeD()
    Cars.stillFull = Cars.stillFull + 1
end

-- draw(rec, dt, headPose, dRef, writeBody): the drawing half, for a multiplayer client
-- (RR_MPClient's render pass, after her pose -- where RR.Trucks.update is). No MP guard: it
-- spawns no body, binds nothing and saves nothing, which is what the guard is for. A record
-- that has not moved is a still frame here as in singleplayer (above; knob Cars.STILL_DRAW).
-- profT0() / profAdd(name, t0): the still frames' and the full draws' costs APART, while the profiler is
-- armed ("cars/still", "cars/full": a "/" in the name, so they are not counted twice under the caller's
-- section) -- a still frame re-writes every part's facing, and whether the 2.8 ms of 2026-11-05 was
-- full draws or expensive still frames is the question these two numbers answer
local function profT0()
    local P = RR.Prof
    if P and P._hooked and P.enabled then return P.t0() end
    return nil
end
local function profAdd(name, t0) if t0 then RR.Prof.add(name, t0) end end

function Cars.draw(rec, dt, headPose, dRef, writeBody)
    if not (Cars.enabled and rec and rec.units and rec.route and headPose) then return end
    local t0 = profT0()
    if Cars.STILL_DRAW ~= false then
        if stillTick(rec, headPose, dRef, writeBody) then profAdd("cars/still", t0); return end
        noteWhy(rec)
    end
    fullDraw(rec, dt, headPose, dRef, writeBody)
    profAdd("cars/full", t0)
end

-- update(rec, dt): singleplayer's whole tick for the cars -- draw, then own.
function Cars.update(rec, dt)
    if not (Cars.enabled and rec and rec.units and rec.route) then return end
    local hi = Cars.headIndex(rec)          -- nil in a standing cut
    -- a train needs a car and her own pose this tick; a cut needs one car
    if hi ~= nil and not (#rec.units > 1 and rec.lastPose) then return end
    if blocked() then return end
    local t0 = profT0()
    if not stillTick(rec, rec.lastPose, rec.distance, drawBodySP) then
        noteWhy(rec)
        fullDraw(rec, dt, rec.lastPose, rec.distance, drawBodySP)
        profAdd("cars/full", t0)
    else
        profAdd("cars/still", t0)
    end
    if rec._carUnbound then
        rec._carBindT = (rec._carBindT or 0) + (dt or 0)
        if rec._carBindT >= (Cars.BIND_EVERY or 1) then bind(rec) end
    end
    if Cars.VIRTUAL then virtTick(rec) end
end

-- dropParts(rec): take every car's trucks and couplers out of this client's world -- they are
-- local entities nothing else will ever collect. A multiplayer client calls it when it drops a
-- record; the bodies are the server's and are left alone.
function Cars.dropParts(rec)
    if not (rec and rec.units) then return end
    for _, u in ipairs(rec.units) do removeParts(u) end
    rec._poseSlots, rec._carLastD = nil, nil
end

-- pinAlpha(rec): the paused half of the anti-cull pin (RR_TrainEntity.pinVisibility). A
-- coupler is pinned at the visibility it was last given, not at 1.
function Cars.pinAlpha(rec)
    if not (rec and rec.units) then return end
    local hi = Cars.headIndex(rec)
    for i = 1, #rec.units do
        local u = rec.units[i]
        if i ~= hi and u.animal then pcall(alphaSet, u.animal, Cars.bodyAlpha(u)) end
        local P = u.parts
        if P then
            for k = 1, 2 do
                if P.trucks[k] and P.trucks[k].animal then pcall(alphaSet, P.trucks[k].animal, 1.0) end
                local c = P.couplers[k]
                if c and c.animal then pcall(alphaSet, c.animal, c.vis or 1.0) end
            end
            for _, dr in pairs(P.doors or {}) do
                if dr.animal then pcall(alphaSet, dr.animal, dr.alpha or 1.0) end
            end
            for _, w in pairs(P.walls or {}) do
                if w.animal then pcall(alphaSet, w.animal, w.alpha or 1.0) end
            end
            if P.plate and P.plate.animal then pcall(alphaSet, P.plate.animal, P.plate.alpha or 1.0) end
            if P.moniker and P.moniker.animal then pcall(alphaSet, P.moniker.animal, P.moniker.alpha or 1.0) end
        end
    end
end

-- tailOffset(rec): what an open route START is clamped against. 0 for a bare locomotive,
-- which is exactly the clamp RR_TrainEntity had before cars existed.
function Cars.tailOffset(rec)
    if not (rec and rec.units and #rec.units > 1) then return 0 end
    return RR.Consist.tailOffset(rec.units)
end

-- frontOffset(rec): what an open route END is clamped against -- the first unit's offset, 0
-- with nothing in front of her and negative with cars coupled at her nose (sub-step 3g).
function Cars.frontOffset(rec)
    if not (rec and rec.units and #rec.units > 1) then return 0 end
    return RR.Consist.frontOffset(rec.units)
end

--------------------------------------------------------------------------
-- onAdopt(rec, md) -- from RR_TrainEntity.adoptAnimal, AFTER the re-anchor: the distance
-- the units hang off is the one it has just restored.
--------------------------------------------------------------------------
function Cars.onAdopt(rec, md)
    if not (rec and md and md.rrConsist) then return end
    local hid = headId(rec)
    local units = RR.Consist.decode(md.rrConsist, hid)
    local ok, why = RR.Consist.check(units)
    if not ok then
        print("[Railroader] cars: the saved consist of loco " .. tostring(hid)
              .. " is malformed (" .. tostring(why) .. ") -- keeping the locomotive alone")
        return
    end
    -- ONE OWNER PER CAR (sub-step 3a). A car the cuts registry names belongs to that cut, and
    -- a save can only list it here as well if it was written between the two halves of a split
    -- (the locomotive's consist and the registry are written in the same call, so this is a
    -- crash, not a path). Keep the train up to the first such car and drop the rest: a split
    -- takes the whole tail, and two records posing one car is the RR_Crush/RR_ServerCollision
    -- class of defect in a single process.
    -- With cars in front of her (sub-step 3g) the same rule runs outward on BOTH sides of her.
    local cut = false
    local hi = RR.Consist.headIndex(units)
    if not hi then
        print("[Railroader] cars: the saved consist of loco " .. tostring(hid) .. " has no locomotive in it -- keeping her alone")
        return
    end
    -- (the rule is RR_Train.trimOwned since 4d -- the server adopts cuts too and asks the same one)
    if RR.Cuts and RR.Cuts.ownerOf then
        local notes
        units, notes = Train.trimOwned(units, RR.Cuts.ownerOf)
        for _, n in ipairs(notes or {}) do
            print(string.format("[Railroader] cars: loco %s lists car %s at unit %d, but the cuts registry"
                  .. " gives it to cut %s -- the train drops it and everything %s it", tostring(hid),
                  tostring(n.id), n.i, tostring(n.cut), n.behind and "behind" or "in front of"))
            cut = true
        end
    end
    rec.units = units
    units[RR.Consist.headIndex(units)].animal = rec.animal
    rec._poseSlots, rec._carLastD = nil, nil
    rec._carUnbound = (#units > 1) or nil
    bind(rec)
    if cut then persist(rec) end
    print(string.format("[Railroader] cars: re-adopted a consist of %d unit(s) behind loco %s%s",
          #units, tostring(hid),
          rec._carUnbound and " -- a car has not streamed in yet; binding it as it arrives" or ""))
end

--------------------------------------------------------------------------
-- onRemove(rec) -- from RR_TrainEntity.clear: never leave a car behind a locomotive that is gone.
--------------------------------------------------------------------------
function Cars.onRemove(rec)
    if not (rec and rec.units) then return end
    local hi = Cars.headIndex(rec)
    local head = hi and rec.units[hi]
    for i = #rec.units, 1, -1 do
        if i ~= hi then
            removeParts(rec.units[i])
            despawn(rec.units[i].animal)
            Cars.forgetVirt(rec.units[i])
        end
        rec.units[i] = nil
    end
    if head then rec.units[1] = head end
    rec._poseSlots = nil
end

--------------------------------------------------------------------------
-- sweepOrphans() -- from RR_TrainEntity.reacquire. A car nobody owns is removed; a car whose
-- locomotive has not been ADOPTED yet is left alone, because on a fresh load a car 15 tiles
-- behind her can stream in before she does. Trucks and couplers follow the same rule, and
-- since they are never persisted, every one the engine saved is swept once her head is back.
--------------------------------------------------------------------------
local function isCarType(ty)
    return ty ~= nil and string.sub(ty, 1, 7) == "rr_car_"
end
local function isPart(a)
    local p = false
    pcall(function() p = a:getModData()[MD_PART] == true end)
    return p
end

-- Every record with cars -- trains AND standing cuts -- through RR_Body.records, the one list
-- of "which records have bodies" (a second pair of loops here is how the cuts' cars would be
-- swept as orphans the day somebody forgot one of them).
local recScratch = {}
local function ownedIds()
    local owned = {}
    local active = RR.Body.records(recScratch)
    for _, rec in ipairs(active) do
        if rec.units then
            local hi = Cars.headIndex(rec)
            for i = 1, #rec.units do
                local u = rec.units[i]
                if i ~= hi and u.id ~= nil then owned[u.id] = u end
                local P = u.parts
                if P then
                    for k = 1, 2 do
                        for _, part in ipairs({ P.trucks[k], P.couplers[k] }) do
                            if part and part.animal then
                                local id = nil
                                pcall(function() id = part.animal:getAnimalID() end)
                                if id ~= nil then owned[id] = true end
                            end
                        end
                    end
                    for _, dr in pairs(P.doors or {}) do
                        local id = nil
                        if dr.animal then pcall(function() id = dr.animal:getAnimalID() end) end
                        if id ~= nil then owned[id] = true end
                    end
                    for _, w in pairs(P.walls or {}) do
                        local id = nil
                        if w.animal then pcall(function() id = w.animal:getAnimalID() end) end
                        if id ~= nil then owned[id] = true end
                    end
                    for _, dc in pairs({ plate = P.plate, moniker = P.moniker }) do
                        if dc and dc.animal then
                            local id = nil
                            pcall(function() id = dc.animal:getAnimalID() end)
                            if id ~= nil then owned[id] = true end
                        end
                    end
                end
            end
        end
    end
    return owned
end

-- A car's `rrCarOf` names the record that owns it: a locomotive's animal id, or -- since
-- sub-step 3a -- a standing CUT's id (its first car's animal id, RR_Cuts). "That record has
-- been adopted and did not take this car" is what makes a car an orphan; a record that has not
-- been adopted YET is a chunk that has not streamed in, which is not evidence of loss.
local function headAdopted(head)
    if head == nil then return false end
    local ta = RR.TrainEntity and RR.TrainEntity.adopted
    if ta and ta[head] then return true end
    local ca = RR.Cuts and RR.Cuts.adopted
    if ca and ca[head] then return true end
    return false
end

function Cars.sweepOrphans()
    if blocked() then return 0 end
    local owned = ownedIds()
    local list = nil
    pcall(function() list = getCell():getAnimals() end)
    if not list then return 0 end
    -- Collected first and removed after the walk, like every sweep in this tree.
    local doomed, why = {}, {}
    for i = 0, list:size() - 1 do
        local a = list:get(i)
        local ty = nil
        pcall(function() ty = a:getAnimalType() end)
        if isCarType(ty) then
            local id = nil
            pcall(function() id = a:getAnimalID() end)
            local ou = (id ~= nil) and owned[id] or nil
            -- A SECOND OBJECT WITH AN OWNED CAR'S ID (the virtual car, above): the unit rides as
            -- numbers, or is bound to another body -- this one is an old copy the engine kept
            if type(ou) == "table" and not isPart(a) and (ou.virt ~= nil or (ou.animal ~= nil and not sameId(ou.animal, a))) then
                doomed[#doomed + 1] = a
                why[#why + 1] = tostring(ty) .. " stale copy of car " .. tostring(id)
                Cars.virtStats.stale = Cars.virtStats.stale + 1
                ou = true
            end
            if not ou then
                local head, part = nil, false
                pcall(function()
                    local md = a:getModData()
                    head = md and md[MD_HEAD]
                    part = md ~= nil and md[MD_PART] == true
                end)
                -- A PART (truck, coupler, door, wall, plate, moniker) is never persisted: it is
                -- rebuilt when its car binds, so one no record owns is a ghost whatever its tag
                -- says. Waiting for its head is the CAR's rule; a part whose tag names a record
                -- that no longer exists (a far wall before tagOwner covered walls) would wait
                -- for ever (2026-10-07).
                if part or head == nil or headAdopted(head) then
                    doomed[#doomed + 1] = a
                    -- name what goes (Drew's log, 2026-10-26: 1-2 swept every few seconds for a whole
                    -- session, the type never said -- something keeps making them)
                    why[#why + 1] = tostring(ty) .. (part and " part" or "") .. " of " .. tostring(head)
                        .. (id ~= nil and (" id " .. tostring(id)) or "")
                end
            end
        end
    end
    for _, a in ipairs(doomed) do despawn(a) end
    if #doomed > 0 then print("[Railroader] cars: swept " .. #doomed .. " orphaned car animal(s): " .. table.concat(why, "; ")) end
    pcall(Cars.sweepLedger)
    return #doomed
end

--------------------------------------------------------------------------
-- heldParts(out) -> out: every part ANIMAL a record or the stash holds (keyed by the object). The
-- one statement of "this part has an owner", read by the ledger sweep and the census.
--------------------------------------------------------------------------
local heldScratch = {}
local function addSet(out, P)
    if not P then return end
    for k = 1, 2 do
        if P.trucks and P.trucks[k] and P.trucks[k].animal then out[P.trucks[k].animal] = true end
        if P.couplers and P.couplers[k] and P.couplers[k].animal then out[P.couplers[k].animal] = true end
    end
    for _, dr in pairs(P.doors or {}) do if dr.animal then out[dr.animal] = true end end
    for _, w in pairs(P.walls or {}) do if w.animal then out[w.animal] = true end end
    if P.plate and P.plate.animal then out[P.plate.animal] = true end
    if P.moniker and P.moniker.animal then out[P.moniker.animal] = true end
end
function Cars.heldParts(out)
    out = out or {}
    local list = RR.Body and RR.Body.records and RR.Body.records(heldScratch) or {}
    for _, rec in ipairs(list) do
        for _, u in ipairs(rec.units or {}) do addSet(out, u.parts) end
    end
    if RR.Cuts and RR.Cuts.stashedAnimals then RR.Cuts.stashedAnimals(out) end
    return out
end

-- sweepLedger() -> n: every part this process built that nothing holds any more, despawned --
-- in the world or out of it (see Cars.ledger). An entry that no longer carries our part mark is a
-- stale handle (the object is no longer ours to touch) and is only dropped from the ledger.
function Cars.sweepLedger()
    if Cars.LEDGER_SWEEP == false then return 0 end
    local held = Cars.heldParts({})
    local doomed, stale = {}, {}
    for a in pairs(Cars.ledger) do
        if not held[a] then
            local mine = false
            pcall(function() mine = a:getModData()[MD_PART] == true end)
            if mine then doomed[#doomed + 1] = a else stale[#stale + 1] = a end
        end
    end
    for _, a in ipairs(stale) do Cars.ledger[a] = nil end
    for _, a in ipairs(doomed) do despawn(a) end
    if #doomed > 0 then
        Cars.ledgerSwept = Cars.ledgerSwept + #doomed
        say(string.format("swept %d part(s) no car holds (ledger; %d this session) -- a part the world walk"
            .. " cannot see is one the engine took out of the world with its model still drawn",
            #doomed, Cars.ledgerSwept))
    end
    return #doomed
end

--------------------------------------------------------------------------
-- partCensus() -> { types = { [ty] = { world, held, orphan } }, orphan, ledger, ledgerOut, leak }.
-- The INSTRUMENT for finding #19: every car part in the cell's list by type against how many of them
-- a record holds (ORPHAN = in the world, held by nobody), and the ledger's entries that are out of
-- the world: held (a record will rebuild them) or not (LEAK -- a model nobody can see to remove).
--------------------------------------------------------------------------
function Cars.partCensus()
    local held = Cars.heldParts({})
    local inCell = {}
    local res = { types = {}, orphan = 0, ledger = 0, ledgerOut = 0, leak = 0 }
    local list = nil
    pcall(function() list = getCell():getAnimals() end)
    local n = 0
    if list then pcall(function() n = list:size() end) end
    for i = 0, n - 1 do
        local a = list:get(i)
        local ty = nil
        pcall(function() ty = a:getAnimalType() end)
        if RR.Consist.isPartType and RR.Consist.isPartType(ty) then
            inCell[a] = true
            local t = res.types[ty]
            if not t then t = { world = 0, held = 0, orphan = 0 }; res.types[ty] = t end
            t.world = t.world + 1
            if held[a] then t.held = t.held + 1 else t.orphan = t.orphan + 1; res.orphan = res.orphan + 1 end
        end
    end
    for a in pairs(Cars.ledger) do
        res.ledger = res.ledger + 1
        if not inCell[a] then
            res.ledgerOut = res.ledgerOut + 1
            if not held[a] then res.leak = res.leak + 1 end
        end
    end
    return res
end

-- censusLines() -> { string, ... }: the census as Cars.report() and RR.MPClient.report() print it
function Cars.censusLines()
    local c = Cars.partCensus()
    local out = {}
    local names = {}
    for ty in pairs(c.types) do names[#names + 1] = ty end
    table.sort(names)
    local cols = {}
    for _, ty in ipairs(names) do
        local t = c.types[ty]
        cols[#cols + 1] = string.format("%s %d/%d%s", ty, t.held, t.world, t.orphan > 0 and (" ORPHAN " .. t.orphan) or "")
    end
    out[1] = string.format("  car parts in the world (held/total by type): %s",
        #cols > 0 and table.concat(cols, ", ") or "none")
    out[2] = string.format("  part ledger: %d built and not removed, %d out of the world (%d held, %d LEAK)"
        .. "; ledger sweep took %d, sets moved to the car's own record %d%s",
        c.ledger, c.ledgerOut, c.ledgerOut - c.leak, c.leak, Cars.ledgerSwept, Cars.partSteals,
        (c.orphan > 0 or c.leak > 0) and "  <-- ORPHAN: parts no car holds (finding #19)" or "")
    out[3] = string.format("  on-ground rebuilds of a whole set %d (a part off its current square's list on %d checks in a row)"
        .. "; plates/monikers made again in place %d, decal spawns that failed %d",
        Cars.partGroundRebuilds, Cars.PART_OFF_CHECKS or 1, Cars.decalRespawns, Cars.decalFails)
    return out, c
end

--------------------------------------------------------------------------
-- STRIKES AND WRECKS (3.B-2 part 1). The sweeps name a unit by INDEX (1 = the head).
--------------------------------------------------------------------------
-- debit(rec, i, dmg) -> the unit's condition afterwards. THE ONE PLACE a sweep writes a
-- condition from: the head's is rec.engine.condition (what it always was), a car's is
-- u.condition, persisted on its animal.
function Cars.debit(rec, i, dmg) return Train.debit(rec, i, dmg, IO) end

-- debitTrain(rec, lead, dmg) -> the STRIKING unit's condition afterwards (3f-2). A strike's
-- damage runs down the train: RR_Wreck.spreadDamage decides each unit's share (x0.5 per unit
-- away from `lead`, both ways), and every share goes through debit -- so HER share lands in her
-- FRAME and passes to the engine by RR_Condition's rule, exactly as a blow she took herself.
-- A bare locomotive, or a train of one, is debit(rec, lead, dmg) exactly. Every strike site
-- calls this: the HARD block, the sweep's car/barrier hits, and a cut a train ran into.
function Cars.debitTrain(rec, lead, dmg) return Train.debitTrain(rec, lead, dmg, IO) end

-- repair(rec, i, gain) -> the unit's condition afterwards, or nil. THE ONE PLACE a repair
-- writes a CAR's condition from (3.B-2 part 2), the mirror of debit: clamped at 1, persisted
-- on the car's animal on the spot, so a save between the pass and the next tick keeps it.
-- Unit 1 writes her engine condition, so an adapter may call this for any unit -- but the
-- locomotive's own repair action keeps its proven `eng.condition = plan.to` write and only
-- comes here for a car. A dead car (condition 0) stops being dead the moment this returns
-- more than 0, which is the whole of "the train moves again after a wrench pass".
function Cars.repair(rec, i, gain) return Train.repair(rec, i, gain, IO) end

local function rnd01()
    local r = 0.5
    pcall(function() r = ZombRandFloat(0, 1) end)
    return r
end

-- the rest of this process's side effects (see `IO` at the top, and RR_Train's header)
IO.rnd      = rnd01
IO.unitPose = function(rec, u) return Cars.unitPose(rec, u) end
IO.zigzag   = function() return Cars.ZIGZAG end
IO.log      = function(line) print(line) end
-- cars came off and she did not: the wreck sound, at the unit that struck (its own animal)
IO.wreckSound = function(rec, lead, absV)
    if not (RR.Sound and RR.Sound.hardImpact) then return end
    local hit = rec.units[lead] and rec.units[lead].animal or nil
    pcall(function() RR.Sound.hardImpact(rec, absV, true, nil, hit) end)
end
-- a car went back on: its re-railing job (rrJobStage/Pass/Fails on the car's own animal) goes
IO.clearJob = function(u)
    if u.animal and RR.Rerail and RR.Rerail.clearJob then
        pcall(function() RR.Rerail.clearJob(u.animal:getModData()) end)
    end
end

-- sideOf(rec, i) -> +1 (right of the route) | -1: the accordion's side for unit i, by its
-- index -- odd right, even left -- for EVERY unit, the locomotive included (owner, 2026-09-19:
-- "the sides must alternate"). She used to go right whatever her index, which put her on the
-- same side as her neighbour whenever cars stood at her nose.
function Cars.sideOf(rec, i) return Train.sideOf(rec, i, IO) end

-- travelVec(rec) -> the world direction this train was moving (her pose heading times the
-- sign of travel), or nil. The sign is RR_TrainEntity's `_travelSign`, recorded BEFORE a contact
-- zeroes the speed; the reverser is the fallback.
function Cars.travelVec(rec) return Train.travelVec(rec) end

-- derailUnit(rec, i, absV, towardX, towardY): freeze car i off the rails at RR_Wreck.derailPose
-- of its rigid pose -- the same offset and yaw the locomotive takes (RR_Wreck.DERAIL_OFFSET/
-- YAW_DEG), to its own side (sideOf).
--
-- WHICH END IS THROWN OUT: ALWAYS THE ONE AWAY FROM THE LOCOMOTIVE (owner, 2026-09-19, the rule
-- that replaced "the end that took the blow" the same day). The end nearest her stays by the
-- rails, whichever way the train was going -- which is also the end a locomotive couples to when
-- she comes to pull it. In a train that is decided by the car's place in it: an offset greater
-- than hers stands behind her (its -dir end is the far one), a smaller one stands at her nose
-- (its +dir end). A CUT has no locomotive of its own, so the caller names the side the
-- locomotive is NOT on: `toward` = a world vector pointing AWAY from the locomotive (for a cut a
-- train ran into, the direction that train was travelling). No `toward` in a cut = the old pose.
function Cars.derailUnit(rec, i, absV, towardX, towardY)
    return Train.derailUnit(rec, i, absV, towardX, towardY, IO)
end

--------------------------------------------------------------------------
-- hardImpact(rec, lead, absV, leadDecided) -> locoDerails, carsDerailed
--
-- Called by RR_TrainEntity once per HARD contact, with the index of the unit that struck
-- and -- when that unit is the locomotive -- HER answer from Obstacle.shouldDerailImpact.
-- Runs RR_Wreck.cascade over the consist and freezes every car it names; whether the
-- LOCOMOTIVE comes off is handed back, because her wreck is RR_TrainEntity.derail's to make
-- (the settle slide, the sound, the persisted pose). With no cars this is exactly
-- `leadDecided`, so a bare locomotive behaves as she always did.
--------------------------------------------------------------------------
-- (the cascade, the `forced` lead of an open rail end and the rule for the wreck sound are
-- RR_Train's; the sound itself is IO.wreckSound above)
function Cars.hardImpact(rec, lead, absV, leadDecided)
    return Train.hardImpact(rec, lead, absV, leadDecided, IO)
end

--------------------------------------------------------------------------
-- runOffEnd(rec, lead, absV) -> locoDerails, carsDerailed
--
-- THE UNIT THAT RUNS OFF AN OPEN RAIL END IS THE ONE THAT COMES OFF (owner, in game 2026-09-18:
-- *"сходит с рельс не тот вагон, который достиг конца, а локомотив, даже когда он за несколько
-- вагонов до конца"*). RR_TrainEntity's broken-end rule derailed HER whatever reached the end.
-- Now the END unit -- the rear-most one when she backs off the route start, the front-most when
-- she runs off its end (the list is in route order) -- comes off by the end rule, and the strike
-- walks the train from it by RR_Wreck.cascade exactly as a HARD strike does (the followers roll
-- the ramp, which is nothing below 8 m/s). Whether SHE comes off is handed back: her wreck is
-- RR_TrainEntity.derail's to make. A bare locomotive answers true, the old rule exactly.
--------------------------------------------------------------------------
function Cars.runOffEnd(rec, lead, absV)
    return Train.runOffEnd(rec, lead, absV, IO)
end

-- rerail([rec]): lift every wrecked CAR of the driven train back onto its rigid pose. A
-- recovery tool like RR.TrainEntity.forceRerail -- console only, no repair, no procedure.
function Cars.rerail(rec)
    local asked = rec
    rec = rec or (RR.Ride and RR.Ride.current) or (RR.TrainEntity and RR.TrainEntity.active and RR.TrainEntity.active[1])
    -- THE CONSOLE'S NO-ARGUMENT CALL REACHES A STANDING CUT TOO (sub-step 3f): when the train at
    -- hand has no car off the rails, the nearest derailed cut is the one meant.
    if asked == nil and not (rec and Cars.wrecked(rec)) and RR.Cuts and RR.Cuts.rerail then
        return RR.Cuts.rerail()
    end
    local units = rec and rec.units
    local hi = Cars.headIndex(rec)
    -- a CUT has no locomotive (headIndex nil), so a cut of ONE car is still a car to lift
    if not (units and #units > ((hi == nil) and 0 or 1)) then say("no cars behind her"); return 0 end
    local n = Train.rerailCars(rec, IO)
    if n > 0 then say("%d car(s) lifted back onto the rails (condition untouched)", n) end
    if rec.isCut and n > 0 then Cars.cutLifted(rec) end
    return n
end

-- cutLifted(c): a lifted cut is no longer derailed, in its record and in the registry (3f).
function Cars.cutLifted(c)
    c.derailed = Cars.wrecked(c) and true or false
    if RR.Cuts and RR.Cuts.persist then RR.Cuts.persist(c) end
end

--------------------------------------------------------------------------
-- rerailUnit(rec, i, [quiet]) -> true when car i was off the rails and is now on them.
--
-- THE ONE WAY A CAR GOES BACK ON (3f-3): the debug lift above walks the train through it, and
-- the Task 2.M procedure's successful pull calls it for the one car it was worked on. Its job
-- (rrJobStage/Pass/Fails on the car's own animal) is cleared with the wreck -- a job left
-- standing on a car that is back on the rails would offer the jack menu again at pass 18.
--------------------------------------------------------------------------
function Cars.rerailUnit(rec, i, quiet)
    if not Train.rerailUnit(rec, i, IO) then return false end
    -- a lifted cut is no longer derailed, in its record and in the registry: the registry is
    -- this process's, so it stays here (`quiet`: the caller lifts several and says so once)
    if not quiet and rec.isCut then Cars.cutLifted(rec) end
    return true
end

--------------------------------------------------------------------------
-- Console.
--------------------------------------------------------------------------
local function leadRec()
    if RR.Ride and RR.Ride.current then return RR.Ride.current end
    local act = RR.TrainEntity and RR.TrainEntity.active
    return act and act[1]
end

-- attach([kind], [skin]): `skin` is a livery name the kind declares (V-2b); nil or unknown = the
-- kind's default.
function Cars.attach(kind, skin)
    if blocked() then
        say("MP guard / connected client: in 3.B-1 a car is coupled in singleplayer only")
        return nil
    end
    -- a person's word: "caboose", "cb", "bx40"... (RR_Consist.KIND_ALIASES, the server's list too)
    kind = (RR.Consist.resolveKind and RR.Consist.resolveKind(kind)) or kind or Cars.KIND
    local k = RR.Consist.KINDS[kind]
    if not (k and k.bodyLength and k.animal) then
        say("no car kind '%s' with geometry in RR_Consist.KINDS", tostring(kind))
        return nil
    end
    if not (AnimalDefinitions and AnimalDefinitions.getDef(k.animal)) then
        say("animal type '%s' is not defined -- its definitions file is not loaded, and a new"
            .. " model row also needs a GAME RESTART, not a save reload", k.animal)
        return nil
    end
    local rec = leadRec()
    if not (rec and rec.animal and rec.route and rec.lastPose) then
        say("no locomotive -- walk up to her first")
        return nil
    end
    if rec.derailed then say("she is derailed"); return nil end
    local v = math.abs((rec.drive and rec.drive.v) or rec.speed or 0)
    if v > (Cars.V_ATTACH or 0.05) then say("she is moving (%.2f m/s) -- stop her first", v); return nil end

    local units = ensureUnits(rec)
    local u = RR.Consist.append(units, kind, nil, headHalfCoupler(rec))
    local tail = RR.Consist.unitDistance(rec.distance, u) - (RR.Consist.halfCoupler(u, 0) or 0)
    if not rec.route.looped and tail < 0 then
        units[#units] = nil
        say("no room behind her: the car's rear coupler would stand %.1f tiles past the end of the track", -tail)
        return nil
    end
    local p = Cars.unitPose(rec, u)
    local a, beh = spawnAnimal(k.animal, p.x, p.y, p.z, kind, skin)
    if not a then
        units[#units] = nil
        say("addAnimal failed for '%s'", k.animal)
        return nil
    end
    Cars.claimId(a)
    pcall(function() u.id = a:getAnimalID() end)
    u.animal, u.behavior = a, beh
    u.condition = 1.0
    local hid = headId(rec)
    pcall(function()
        local md = a:getModData()
        md[MD_CAR] = true
        md[MD_HEAD] = hid
    end)
    persistUnit(u)
    local okC, why = RR.Consist.check(units)
    if not okC then
        units[#units] = nil
        despawn(a)
        say("REFUSED -- the consist would be malformed: %s", tostring(why))
        return nil
    end
    persist(rec)
    Cars.update(rec, 0)
    say("coupled a %s behind %s: unit %d, %.2f tiles behind her centre (car id %s, livery %s)",
        kind, tostring(rec.label or "the locomotive"), #units, u.offset, tostring(u.id),
        tostring(Cars.skinOf(u) or "-"))
    return u
end

-- detach(): UNCOUPLE the last car and leave it standing on the rails as a cut of one (Task
-- 3.B-2 part 2 sub-step 3a) -- exactly RR.Cuts.split(n - 1). Until 3a this REMOVED the car from
-- the world, which is what an "uncouple" was not; that is deleteLast() now, under its own name.
function Cars.detach()
    if blocked() then say("MP guard / connected client: nothing to do here"); return false end
    local rec = leadRec()
    if not (rec and rec.units and #rec.units > 1) then say("nothing is coupled behind her"); return false end
    if not (RR.Cuts and RR.Cuts.split) then say("RR_Cuts is not loaded"); return false end
    return RR.Cuts.split(#rec.units - 1, rec) ~= nil
end

-- deleteLast(): take the last car off AND DELETE IT from the world (animal, trucks, couplers).
-- A debug tool with an honest name -- the pre-3a detach().
function Cars.deleteLast()
    if blocked() then say("MP guard / connected client: nothing to do here"); return false end
    local rec = leadRec()
    if not (rec and rec.units and #rec.units > 1) then say("nothing is coupled behind her"); return false end
    local k = #rec.units
    if k == Cars.headIndex(rec) then k = 1 end     -- nothing behind her: the car at her nose (3g)
    local u = rec.units[k]
    -- 5b (owner, 2026-09-27): its cargo is put down beside it, before it leaves the train
    if RR.CarHold and RR.CarHold.dumpUnit then pcall(RR.CarHold.dumpUnit, rec, k) end
    table.remove(rec.units, k)
    rec._poseSlots, rec._carLastD = nil, nil
    removeParts(u)
    despawn(u.animal)
    Cars.forgetVirt(u)
    persist(rec)
    say("DELETED the last car (id %s) from the world; %d unit(s) left", tostring(u.id), #rec.units)
    return true
end

--------------------------------------------------------------------------
-- For RR_Cuts: the adapter pieces a standing cut needs, so it spawns, binds, tags and
-- persists nothing by a second copy of this file's code.
--------------------------------------------------------------------------
Cars.persist     = function(rec) persist(rec) end
Cars.persistUnit = function(u) persistUnit(u) end
Cars.headHalfCoupler = function(rec) return headHalfCoupler(rec) end   -- her centre to coupler (3c)
Cars.rnd01       = function() return rnd01() end                       -- the cascade's dice (3c)
Cars.persistUnit = function(u) persistUnit(u) end
Cars.removeParts = function(u) removeParts(u) end
Cars.despawnPart = function(a) despawn(a) end
-- isOwnPart(a): a truck or coupler THIS client built (spawnPart's modData mark). The part sweep
-- takes only these: a part that carries no mark is not ours to judge.
Cars.isOwnPart = function(a)
    local mine = false
    pcall(function() mine = a:getModData()[MD_PART] == true end)
    return mine
end
Cars.despawn     = function(a) despawn(a) end

-- spawnBody(kind, skin, x, y, z) -> animal, behavior: a car's BODY animal, painted, shielded and
-- tagged as a car -- what attach() does for the body, for a caller that builds its own record
-- (RR_Cuts.spawnStanding: the vanilla boxcars replaced by ours, Part XI V-2c). The caller owns
-- the unit, the owner tag (tagOwner) and the save (Cars.saveUnit).
function Cars.spawnBody(kind, skin, x, y, z)
    local k = RR.Consist.KINDS[kind or ""]
    if not (k and k.animal) then return nil end
    local a, beh = spawnAnimal(k.animal, x, y, z, kind, skin)
    if not a then return nil end
    Cars.claimId(a)
    pcall(function() a:getModData()[MD_CAR] = true end)
    return a, beh
end

-- claimId(a): give a car BODY our own id (RR_Consist.nextAnimalId -- the engine's is a random
-- number under 10000 and two cars can share it). Parts keep theirs: nothing finds a part by id.
function Cars.claimId(a)
    local store = nil
    pcall(function() store = ModData.getOrCreate("RR_World") end)
    if not (a and store) then return nil end
    local id = RR.Consist.nextAnimalId(store)
    pcall(function() a:setAnimalID(id) end)
    return id
end
Cars.saveUnit = function(u) persistUnit(u) end

-- tagOwner(u, ownerId): write `rrCarOf` on a car and on its trucks and couplers -- the one
-- statement of "which record this car belongs to", read by sweepOrphans.
function Cars.tagOwner(u, ownerId)
    if not u then return end
    if u.animal then pcall(function() u.animal:getModData()[MD_HEAD] = ownerId end) end
    local P = u.parts
    if P then
        for k = 1, 2 do
            for _, part in ipairs({ P.trucks[k], P.couplers[k] }) do
                if part and part.animal then
                    pcall(function() part.animal:getModData()[MD_HEAD] = ownerId end)
                end
            end
        end
        for _, dr in pairs(P.doors or {}) do
            if dr.animal then pcall(function() dr.animal:getModData()[MD_HEAD] = ownerId end) end
        end

        -- the far walls too (2026-10-07): left out when they arrived, a wall kept the id of the
        -- cut it was built for, and once that cut was coupled away no record of that id was ever
        -- adopted again -- so the sweep waited for it forever and every reload left the wall
        -- standing at its eight-way saved facing (visible on a kink, where the car is not)
        for _, w in pairs(P.walls or {}) do
            if w.animal then pcall(function() w.animal:getModData()[MD_HEAD] = ownerId end) end
        end
        for _, dc in pairs({ plate = P.plate, moniker = P.moniker }) do
            if dc and dc.animal then
                pcall(function() dc.animal:getModData()[MD_HEAD] = ownerId end)
            end
        end
    end
end

-- bindCut(rec, animal): a cut is adopted the moment its FIRST car streams in; that car is its
-- animal. Shield it, read its own state back, and bind the rest by id as a train's are.
function Cars.bindCut(rec, animal)
    local u1 = rec and rec.units and rec.units[1]
    if not (u1 and animal) then return end
    u1.animal = animal
    pcall(function() u1.behavior = animal:getBehavior() end)
    shield(animal)
    readUnit(u1)
    rec._poseSlots, rec._carLastD = nil, nil
    bind(rec)
end

-- stopDistance(drive, mass) -> tiles: the full-brake stop the pure model predicts from this
-- drive state, run offline on a COPY (nothing moves). `mass` nil = the bare locomotive.
local function stopDistance(drive, mass)
    local D = RR.Drive
    local st = { v = drive.v or 0, brakeLevel = drive.brakeLevel or 0, notchEff = 0 }
    if math.abs(st.v) <= 0.05 then return 0 end
    local ctl = { reverser = 0, throttle = 0, brakeInput = 1, tractionMult = 1, mass = mass }
    local d = 0
    for _ = 1, 60 * 180 do
        d = d + D.step(st, ctl, 1 / 60)
        if math.abs(st.v) < 1e-3 then break end
    end
    return math.abs(d)
end

-- stopLine(rec) -> one line: the mass the LAST TICK actually fed Drive.step (unknown until she
-- has ticked once), and the full-brake stop the model predicts from her CURRENT speed with that
-- mass beside the same stop light engine. Read next to the `brake stop:` line RR_TrainEntity
-- prints when she actually stands: it is what turns "the braking distance feels the same" into
-- two numbers (owner, 2026-09-17).
function Cars.stopLine(rec)
    local D = RR.Drive
    if not (D and D.step and rec and rec.drive) then return "Drive.step: (no drive state)" end
    local fed = rec._massKg
    local v0 = math.abs(rec.drive.v or 0)
    return string.format("Drive.step is fed %s t%s | full-brake stop from the current %.1f mph: %.1f tiles"
           .. " (light engine would be %.1f)",
           fed and string.format("%.1f", fed / 1000) or "?", fed and " (last tick)" or " (she has not ticked yet)",
           D.mph(v0), stopDistance(rec.drive, fed or Cars.mass(rec)), stopDistance(rec.drive, nil))
end

-- report(): the WORLD beside our records. Per car: bound or not, how far the animal stands
-- from the pose we wrote (drift), how far the body is drawn off its trucks, the end-sill gap
-- to the unit in front, and each coupler's visibility -- because "the car breaks away on a
-- node" and "the coupler faded out as designed" look alike from outside the game.
function Cars.report()
    local P = RR.ConsistPose
    print("[Railroader] --- cars (Task 3.B-1) ---")
    print(string.format("  enabled=%s parts=%s default kind=%s coupler gap=%.2f%s", tostring(Cars.enabled),
          tostring(Cars.PARTS), tostring(Cars.KIND), RR.Consist.COUPLER_GAP or 0,
          blocked() and "  [MP guard: this client does not own cars]" or ""))
    print(string.format("  COUPLE_PIN=%.2f (0 rigid on the rails, 1 end sills closed sideways) | coupler fades %.0f..%.0f deg"
          .. " or %.2f..%.2f tiles sideways, hides %.2f/tile, returns %.2f/tile",
          RR.Consist.COUPLE_PIN or 0, P.VIS_DEG0, P.VIS_DEG1, P.VIS_SIDE0, P.VIS_SIDE1,
          P.VIS_DOWN_PER_TILE, P.VIS_UP_PER_TILE))
    print(string.format("  standing records (STILL_SKIP=%s, a full draw every %d ticks): full draws %d, still ticks %d"
          .. " (facings and couplers re-written only)", tostring(Cars.STILL_SKIP ~= false), Cars.STILL_FULL_EVERY or 0,
          Cars.stillFull or 0, Cars.stillSkips or 0))
    print("  last reason a standing record was fully drawn: " .. tostring(Cars.stillWhy or "none yet"))
    print("  since the last profiler block: " .. Cars.stillLine(false):gsub("^%[Railroader%] prof: cars %-%- ", ""))
    -- finding #19: the world's car parts against what the records hold (ORPHAN / LEAK = phantoms)
    local okC, lines = pcall(Cars.censusLines)
    if okC and lines then for _, l in ipairs(lines) do print(l) end end
    do
        local vs = Cars.virtStats
        local nRows = 0
        for _ in pairs(virtRows() or {}) do nRows = nRows + 1 end
        print(string.format("  virtual cars (out of the loaded ground): VIRTUAL=%s edge %s / back %s tiles | rows %s | taken out %s,"
              .. " made again %s, stale copies removed %s, left-behind bodies recovered %s, respawns failed %s%s",
              tostring(Cars.VIRTUAL), tostring(Cars.VIRT_EDGE), tostring(Cars.VIRT_BACK), tostring(nRows), tostring(vs.out),
              tostring(vs.back), tostring(vs.stale), tostring(vs.legacy), tostring(vs.failed), vs.lastWhy and (" | last: " .. vs.lastWhy) or ""))
    end
    print(string.format("  wreck couplers: %s", (Cars.WRECK_COUPLERS == false) and "hidden (WRECK_COUPLERS=false)"
          or "shown, rigid on each wreck's own ends (finding #13)"))
    local active = (RR.TrainEntity and RR.TrainEntity.active) or {}
    for n, rec in ipairs(active) do
        local units = rec.units
        if not (units and #units > 1) then
            print(string.format("  loco #%d: no cars", n))
        else
            print(string.format("  loco #%d: %d unit(s), distance %.2f, tail offset %.2f%s", n, #units,
                  rec.distance or 0, RR.Consist.tailOffset(units),
                  rec._carUnbound and " -- UNBOUND car(s), waiting for a chunk" or ""))
            -- the train's mass, as Drive.step divides by it; a kind with no mass is named,
            -- because a car that weighs nothing is a table entry somebody forgot
            local headKg = RR.Drive and RR.Drive.C and RR.Drive.C.MASS or 0
            local weightless = 0
            local hi = Cars.headIndex(rec)
            for i = 1, #units do
                if i ~= hi and RR.Consist.unitMassKg(units[i], headKg) <= 0 then weightless = weightless + 1 end
            end
            local deadI = Cars.dead(rec)
            print(string.format("    train mass %.1f t = loco %.1f t + %d car(s) (%.1f t)%s%s",
                  Cars.mass(rec) / 1000, headKg / 1000, #units - 1, (Cars.mass(rec) - headKg) / 1000,
                  weightless > 0 and string.format(" -- %d car(s) of a kind with NO mass in RR_Consist.KINDS", weightless) or "",
                  deadI and string.format(" | DEAD: unit %d is at condition 0 -- the train is held until a wrench pass", deadI) or ""))
            print("    " .. Cars.stopLine(rec))
            local slots = rec._poseSlots
            print(string.format("    route order, front to back: the locomotive is unit %d of %d%s", hi or 0, #units,
                  (hi and hi > 1) and string.format(" -- %d car(s) coupled at her NOSE", hi - 1) or ""))
            for i = 1, #units do
              if i ~= hi then
                local u = units[i]
                local num = RR.Consist.numberOf(u.kind, u.id)
                local mty = RR.Consist.monikerOf(u.kind, u.id)
                local line = string.format("    unit %d (car %d, %s): %s livery=%s number=%s%s moniker=%s%s id=%s offset=%.2f animal=%s parts=%s cond=%.2f%s%s%s", i,
                      Cars.carNumber(rec, i), (hi and i < hi) and "AHEAD" or "behind", tostring(u.kind),
                      tostring(Cars.skinOf(u) or "-"),
                      RR.Consist.markingOf(u.kind, u.id, u) or "-",
                      (num and u.parts and not u.parts.plate) and " (NO PLATE)" or "",
                      mty and (mty:match("(%d+)$") and ("placement " .. mty:match("(%d+)$")) or mty) or "-",
                      (mty and u.parts and not u.parts.moniker) and " (NOT DRAWN)" or "",
                      tostring(u.id), u.offset or 0, u.animal and "bound" or (u.virt and ("VIRTUAL gen " .. tostring(u.virt.gen)) or "NOT BOUND"), u.parts and "yes" or "no",
                      tonumber(u.condition) or 1,
                      ((tonumber(u.condition) or 1) <= 0) and " DEAD" or "",
                      u.wreck and string.format(" DERAILED at (%.1f,%.1f)", u.wreck.x or 0, u.wreck.y or 0) or "",
                      u.f and " TURNED (f)" or "")
                if u.animal and u.pose then
                    local ax, ay = nil, nil
                    pcall(function() ax, ay = u.animal:getX(), u.animal:getY() end)
                    if ax then
                        line = line .. string.format(" drift %.3f", math.sqrt((ax - u.pose.x) ^ 2 + (ay - u.pose.y) ^ 2))
                    end
                end
                print(line)
                -- a caboose's hinged doors (Task 3.F): where each one STANDS and which way it FACES
                -- (read off its animal, not off our pose), how far from the hinge the kind says it
                -- hangs on, and how far open the state says it is
                local K = RR.Consist.KINDS[u.kind or ""]
                local Dm = RR.CarDoor
                if K and K.carDoors and Dm then
                    local ds = (u.parts and u.parts.doors) or {}
                    local bits = {}
                    for _, h in ipairs(K.carDoors) do
                        if Dm.isSwing(h) then
                            local pr = ds[h.side]
                            local hx, hy, hz, ang = nil, nil, nil, nil
                            if pr and pr.animal then
                                pcall(function() hx, hy, hz = pr.animal:getX(), pr.animal:getY(), pr.animal:getZ() end)
                                pcall(function() ang = pr.animal:getAnimAngle() end)
                            end
                            local want = ""
                            if hx and u.pose then
                                local fx, fy = u.pose.dirX or 1, u.pose.dirY or 0
                                if u.f then fx, fy = -fx, -fy end
                                local wx = u.pose.x + h.u * fx + h.w * fy
                                local wy = u.pose.y + h.u * fy - h.w * fx
                                local sx, sy = Dm.swingFacing(fx, fy, u, h)
                                -- the MODEL's own angle against the facing we mean (RR_Body.facingOffDeg, the
                                -- trucks' instrument): a swinging leaf that is not turning reads large here
                                local off = (ang and RR.Body and RR.Body.facingOffDeg) and RR.Body.facingOffDeg(ang, sx, sy)
                                want = string.format(" off its hinge %.3f, model %s off the swing",
                                    math.sqrt((hx - wx) ^ 2 + (hy - wy) ^ 2),
                                    off and string.format("%.1f deg", off) or "?")
                            end
                            bits[#bits + 1] = string.format("%s %.0f%% open (going %s)%s", Dm.name(h),
                                Dm.frac(u, h.side) * 100, Dm.isOpen(u, h.side) and "open" or "shut",
                                hx and string.format(" at (%.2f,%.2f,%.3f)%s", hx, hy, hz or 0, want) or " NOT DRAWN")
                        end
                    end
                    if #bits > 0 then print("      hinged doors: " .. table.concat(bits, " | ")) end
                end
                local s = slots and slots[i]
                if s and i > 1 then
                    local L = slots[i - 1]
                    local gx = (L.x - L.hb * L.c) - (s.x + s.hb * s.c)
                    local gy = (L.y - L.hb * L.s) - (s.y + s.hb * s.s)
                    print(string.format("      body over its trucks: front %+.2f rear %+.2f sideways, slide %+.2f along"
                          .. " | end sills vs unit %d: %.2f apart (coupled %.2f) | overlap %+.2f",
                          s.lf, s.lr, s.af, i - 1, math.sqrt(gx * gx + gy * gy), L.cover + s.cover,
                          P.penetration(L.x, L.y, L.c, L.s, L.hb, L.wd, s.x, s.y, s.c, s.s, s.hb, s.wd)))
                    print(string.format("      front coupler: visibility %.2f (target %.2f, bodies %.1f deg apart)",
                          s.vis or 1, s.visTarget or 1, s.swing or 0))
                end
              end
            end
        end
    end
    if #active == 0 then print("  no active locomotives") end
    local owned = ownedIds()
    local strays = 0
    local list = nil
    pcall(function() list = getCell():getAnimals() end)
    if list then
        for i = 0, list:size() - 1 do
            local a = list:get(i)
            local ty, id = nil, nil
            pcall(function() ty = a:getAnimalType(); id = a:getAnimalID() end)
            if isCarType(ty) and not (id ~= nil and owned[id]) then strays = strays + 1 end
        end
    end
    print("  rr_car_ animals in the loaded cell that no record owns: " .. strays)
end

function Cars.help()
    say("---- Task 3.B-1: one car rides behind the locomotive (singleplayer) ----")
    say("  RR.Cars.attach()     couple a %s behind the standing locomotive", tostring(Cars.KIND))
    say("  RR.Cars.attach(\"caboose\")  ...or a named kind: box | bx40 | caboose (cb) | a kind id")
    say("  RR.Cars.detach()     uncouple the last car: it stays on the rails as a cut (= RR.Cuts.split(n-1))")
    say("  RR.Cars.deleteLast() take the last car off and DELETE it from the world (debug)")
    say("  RR.Cuts.split(j)     uncouple at joint j: units j+1..n stay standing as a cut; RR.Cuts.report()")
    say("  RR.Cars.report()     units, mass, drift, condition (DEAD at 0), body over its trucks, end gap, coupler visibility")
    say("  RR.Cars.rerail()     lift every derailed car back onto the rails (recovery tool)")
    say("  RR.Cars.mass(rec)    the train's kg as Drive.step divides by it; a dead car (cond 0) holds the train --")
    say("                       repair it with a WRENCH from the ground at the car (tape refuses)")
    say("  RR.Consist.COUPLE_PIN = 0..1   rigid .. corrected (live)")
    say("  Then drive Muldraugh -> Valley Station and back, save, reload.")
end

RR.Cars = Cars
print("[Railroader] RR_Cars.lua: loaded OK (Task 3.B-1 -- RR.Cars.help())")
return Cars
