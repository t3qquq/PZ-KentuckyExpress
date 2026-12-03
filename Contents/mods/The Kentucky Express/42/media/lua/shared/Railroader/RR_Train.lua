--***********************************************************************
-- Railroader / RR_Train  --  THE RULES OF A TRAIN WITH CARS, with no engine call in them
--
-- Step 4 of Task 3.B-2 part 2, SUB-STEP 4a-0 (2026-09-21): a move with NO change of behaviour.
-- Design: docs/ROLLING_STOCK_DESIGN.md part X §10.5 ("what moves to shared/"), item 3.
--
-- WHAT THIS IS. The half of client/RR_Cars.lua that never touched the engine: which unit is
-- the locomotive, whether a car holds the train (off the rails, or dead), what the train
-- weighs, who pays for a strike and how it runs down the train, which side and which end a
-- car is thrown out to, the cascade of a HARD strike and of an open rail end, putting a car
-- back on, which unit leads a move, and where an open route clamps a train with cars on it.
-- Plus two small rules that lived in other client files and are the same kind of thing:
-- `leadUnit` (RR_ObstacleSweep) and the route-end clamp (RR_TrainEntity).
--
-- WHY IT IS IN shared/. The SECOND CALLER is the dedicated server (sub-steps 4a-4c): it has to
-- hold a train on a wrecked car, weigh it, debit the unit that struck, roll the same cascade
-- and clamp the same ends -- and this project has FOUR times paid for a rule fixed in a client
-- file and missing from the server one (RR_Crush against RR_ServerCollision; `tractionMult` in
-- defect (W); the derailed re-anchor in (BF); the dead animal in (BI)). The cure is the shape
-- used for RR_Calib, RR_Wreck.derailPose, RR_Engine.startAdvance, RR_API and RR_MPRules: THE
-- ADAPTER DUPLICATES, THE RULE DOES NOT. The server calls it since 4a (endClamp, leadUnit) and
-- 4c (mass, debitTrain, hardImpact, runOffEnd, wrecked / dead -- through RR_ServerTrain.ioFor);
-- the MP client's prediction calls mass / wrecked / dead.
--
-- WHAT STAYED IN THE ADAPTER, AND WHY. Everything that is a fact about a PROCESS and not about
-- a train: writing a car's state into its animal's modData, the dice (ZombRandFloat), sound,
-- halos, the console, and how a rigid pose is built (singleplayer adds the record's world
-- offset, the server does not have one). They arrive as the LAST ARGUMENT of any function that
-- needs one -- `io`, a table of callbacks, every one optional:
--
--   io.persistUnit(u)            save a car's own state (condition, wreck) -- ON CHANGE only
--   io.rnd() -> [0,1)            the dice (absent: 0.5, what RR_Cars answered with no engine)
--   io.unitPose(rec, u) -> pose  a unit's rigid pose, asked only when `u.rigid` is not there
--   io.zigzag() -> bool          the accordion knob (absent: Train.ZIGZAG)
--   io.log(line)                 a log line (absent: silent -- a rule does not print)
--   io.wreckSound(rec, lead, v)  cars came off and the locomotive did not: sound it at the lead
--   io.clearJob(u)               a car went back on: drop its re-railing job from the save
--
-- The dice are an argument for the reason RR_Wreck.cascade takes `rnd`: a rule that rolls its
-- own cannot be tested, and one that reads a global cannot be loaded without an engine.
--
-- THE RECORD. Every function takes a record shaped like a train: `units` in ROUTE ORDER (front
-- to back, offsets rising, the locomotive wherever she stands -- RR_Consist), `engine` for her
-- two condition nodes, `lastPose`, `drive`, `reverser`, `route`, `distance`. A standing CUT is
-- the same shape with no locomotive in it (headIndex nil), and a bare locomotive is a record
-- with no `units` at all -- for which every function here answers what it always did.
--
-- This file requires nothing from client/ or server/, and loads alone in tests/run_tests.lua.
--***********************************************************************

-- RR_Condition and RR_Wreck are deliberately NOT required: they are read as RR.Condition /
-- RR.Wreck at CALL time, behind the same guards RR_Cars always had (in the game every shared
-- file is loaded, so both are there). Requiring them here would change what a process that had
-- not loaded them does -- and 4a-0 changes nothing. It bit on the first run: harness_cars loads
-- RR_Condition late, and with it pulled in early a strike on her went to the frame.
require("Railroader/RR_Consist")
require("Railroader/RR_Drive")          -- the locomotive's own mass, read and never copied
require("Railroader/RR_Body")

RR = RR or {}

local Train = {}

-- The accordion (owner, 2026-09-16): even-numbered units go LEFT of the route and odd ones
-- right, so neighbours fold against each other. An adapter may carry its own live knob and
-- hand it in as io.zigzag (singleplayer's is RR.Cars.ZIGZAG); this is the default without one.
Train.ZIGZAG = true

local function half() return 0.5 end

local function log(io, line)
    if io and io.log then io.log(line) end
end

local function persistUnit(io, u)
    if io and io.persistUnit then io.persistUnit(u) end
end

--------------------------------------------------------------------------
-- headIndex(rec) -> the index of the LOCOMOTIVE in rec.units: 1 for a bare locomotive (no
-- units, or one), wherever she stands in a train -- the list is in ROUTE ORDER since sub-step
-- 3g, and cars coupled at her nose stand in front of her -- and NIL in a standing CUT, which
-- has no locomotive at all. Everything that walks "the cars of a record" walks every unit that
-- is not this one.
-- isCar(rec, i) -> true when unit i is a car (not her).
-- carNumber(rec, i) -> the number the PLAYER reads for unit i (Car 1, Car 2, ...): the cars in
-- route order, front to back, her not counted. Behind a bare locomotive it is i - 1.
--------------------------------------------------------------------------
function Train.headIndex(rec)
    local units = rec and rec.units
    if not (units and #units > 0) then return 1 end
    return RR.Consist.headIndex(units)
end

function Train.isCar(rec, i)
    return i ~= nil and i ~= Train.headIndex(rec)
end

-- hasCars(rec) -> is at least one car coupled to her? The 3e permit's first input
-- (RR_Engine.consistBlocked: env.cars). A car is any unit isCar answers true for, so a car
-- at her NOSE counts as well as one at her tail (the list is in route order since 3g); a bare
-- locomotive -- no unit list, or a list of one -- is false. ONE definition since step 4g:
-- singleplayer's RR_TrainEntity.hasCars, the server's tick and the MP client's prediction
-- all ask this, so the three cannot disagree about whether a train has cars on.
function Train.hasCars(rec)
    local units = rec and rec.units
    if not (units and #units > 1) then return false end
    for i = 1, #units do
        if Train.isCar(rec, i) then return true end
    end
    return false
end

function Train.carNumber(rec, i)
    local h = Train.headIndex(rec)
    if h == nil or i < h then return i end
    return i - 1
end

-- wrecked(rec) -> true when any CAR of the consist is off the rails (the head's own state
-- is rec.derailed). What the tick refuses to move the train on.
function Train.wrecked(rec)
    local units = rec and rec.units
    if not units then return false end
    local hi = Train.headIndex(rec)
    for i = 1, #units do
        if i ~= hi and units[i].wreck then return true end
    end
    return false
end

-- dead(rec) -> the index of the first CAR whose condition is 0, or nil. The other thing the
-- tick refuses to move the train on: a car at condition 0 holds the consist the way OUT OF
-- ORDER holds her. Reads the same field the cascade reads -- one number, two consumers.
function Train.dead(rec)
    local units = rec and rec.units
    if not (units and #units > 1) then return nil end
    local hi = Train.headIndex(rec)
    for i = 1, #units do
        if i ~= hi and (tonumber(units[i].condition) or 1) <= 0 then return i end
    end
    return nil
end

-- mass(rec) -> kg: the whole consist, for Drive.step's `controls.mass`. Her own mass is
-- RR_Drive.C.MASS -- read here, never written down -- and a bare locomotive answers exactly
-- that number, so the physics of a train of one is unchanged.
--
-- A STANDING CUT: its unit 1 is a CAR, and RR_Consist.trainMass counts the reference unit as
-- the head it is handed -- so for a cut the "head" handed in is that car's own kind mass, never
-- hers. Without this a cut of one 25 t car would weigh 114 t and every coupling would lose half
-- its speed.
function Train.mass(rec)
    if rec and rec.units and Train.headIndex(rec) == nil then
        return RR.Consist.trainMass(rec.units, RR.Consist.unitMassKg(rec.units[1], 0))
    end
    local head = RR.Drive and RR.Drive.C and RR.Drive.C.MASS or 0
    return RR.Consist.trainMass(rec and rec.units, head)
end

-- conditionOf(rec, i) -> the unit's condition as a repair reads it: hers from the engine,
-- a car's from the unit (1 when the car has never been debited).
function Train.conditionOf(rec, i)
    if not rec then return nil end
    if (i or 1) == Train.headIndex(rec) then return rec.engine and rec.engine.condition or nil end
    local u = rec.units and rec.units[i or 1]
    if not u then return nil end
    return tonumber(u.condition) or 1
end

--------------------------------------------------------------------------
-- STRIKES. The sweeps name a unit by INDEX.
--------------------------------------------------------------------------
-- debit(rec, i, dmg, io) -> the unit's condition afterwards. THE ONE PLACE a strike writes a
-- condition from: the head's is rec.engine (frame first, the engine through it), a car's is
-- u.condition, saved through io.persistUnit.
function Train.debit(rec, i, dmg, io)
    dmg = tonumber(dmg) or 0
    if not (rec and dmg > 0) then return nil end
    -- her index is headIndex (nil in a standing cut, whose unit 1 is a car)
    if (i or 1) == Train.headIndex(rec) then
        -- HER two nodes: the frame takes the hit and the engine takes what passes through
        -- it (RR_Condition.strike, REPAIR_DESIGN §2). Returns the engine, as it always did.
        if rec.engine and rec.engine.condition then
            if RR.Condition then
                RR.Condition.strike(rec.engine, dmg)
            else
                rec.engine.condition = math.max(0, rec.engine.condition - dmg)
            end
            return rec.engine.condition
        end
        return nil
    end
    local u = rec.units and rec.units[i]
    if not u then return nil end
    u.condition = math.max(0, (tonumber(u.condition) or 1) - dmg)
    persistUnit(io, u)
    return u.condition
end

-- debitTrain(rec, lead, dmg, io) -> the STRIKING unit's condition afterwards (3f-2). A strike's
-- damage runs down the train: RR_Wreck.spreadDamage decides each unit's share (x0.5 per unit
-- away from `lead`, both ways), and every share goes through debit -- so HER share lands in her
-- FRAME and passes to the engine by RR_Condition's rule, exactly as a blow she took herself.
-- A bare locomotive, or a train of one, is debit(rec, lead, dmg) exactly.
function Train.debitTrain(rec, lead, dmg, io)
    local units = rec and rec.units
    if not (units and #units > 1 and RR.Wreck and RR.Wreck.spreadDamage) then
        return Train.debit(rec, lead, dmg, io)
    end
    local out = nil
    for i, d in pairs(RR.Wreck.spreadDamage(#units, lead, dmg)) do
        local after = Train.debit(rec, i, d, io)
        if i == lead then out = after end
    end
    return out
end

-- repair(rec, i, gain, io) -> the unit's condition afterwards, or nil. THE ONE PLACE a repair
-- writes a CAR's condition from, the mirror of debit: clamped at 1, saved on the spot, so a
-- save between the pass and the next tick keeps it. Her index writes her engine condition, so
-- an adapter may call this for any unit. A dead car (condition 0) stops being dead the moment
-- this returns more than 0, which is the whole of "the train moves again after a repair pass".
function Train.repair(rec, i, gain, io)
    gain = tonumber(gain) or 0
    if not (rec and gain > 0) then return nil end
    if (i or 1) == Train.headIndex(rec) then
        -- her ENGINE (the M6 methods' node); her frame is welded by the node repair
        if rec.engine and rec.engine.condition then
            rec.engine.condition = math.min(1, rec.engine.condition + gain)
            return rec.engine.condition
        end
        return nil
    end
    local u = rec.units and rec.units[i]
    if not u then return nil end
    local from = tonumber(u.condition) or 1
    u.condition = math.min(1, from + gain)
    persistUnit(io, u)
    log(io, string.format("[Railroader] cars: unit %d (%s, id %s) repaired: condition %.3f -> %.3f%s",
          i, tostring(u.kind), tostring(u.id), from, u.condition,
          (from <= 0 and u.condition > 0) and " -- the car is no longer dead; the train may move" or ""))
    return u.condition
end

--------------------------------------------------------------------------
-- WRECKS.
--------------------------------------------------------------------------
-- sideOf(rec, i, io) -> +1 (right of the route) | -1: the accordion's side for unit i, by its
-- index -- odd right, even left -- for EVERY unit, the locomotive included (owner, 2026-09-19:
-- "the sides must alternate").
function Train.sideOf(rec, i, io)
    local zig = Train.ZIGZAG
    if io and io.zigzag then zig = io.zigzag() end
    return (zig and ((i or 1) % 2 == 0)) and -1 or 1
end

-- travelVec(rec) -> the world direction this train was moving (her pose heading times the
-- sign of travel), or nil. The sign is the tick's `_travelSign`, recorded BEFORE a contact
-- zeroes the speed; the reverser is the fallback.
function Train.travelVec(rec)
    if not rec then return nil end
    -- her PHYSICAL pose: rec.lastPose where the process has one (singleplayer, a client), else
    -- her unit's own u.wreck / u.rigid -- a dedicated server keeps no lastPose (step 4c, C4)
    local p = RR.Body.trainPose(rec)
    if not (p and p.dirX) then return nil end
    local s = rec._travelSign
    if s == nil then
        local v = (rec.drive and rec.drive.v) or 0
        if v > 0 then s = 1 elseif v < 0 then s = -1 else s = tonumber(rec.reverser) end
    end
    if not s or s == 0 then return nil end
    return p.dirX * s, p.dirY * s
end

-- derailUnit(rec, i, absV, towardX, towardY, io): freeze car i off the rails at
-- RR_Wreck.derailPose of its rigid pose -- the same offset and yaw the locomotive takes
-- (RR_Wreck.DERAIL_OFFSET / YAW_DEG), to its own side (sideOf).
--
-- WHICH END IS THROWN OUT: ALWAYS THE ONE AWAY FROM THE LOCOMOTIVE (owner, 2026-09-19, the rule
-- that replaced "the end that took the blow" the same day). The end nearest her stays by the
-- rails, whichever way the train was going -- which is also the end a locomotive couples to when
-- she comes to pull it. In a train that is decided by the car's place in it: an offset greater
-- than hers stands behind her (its -dir end is the far one), a smaller one stands at her nose
-- (its +dir end). A CUT has no locomotive of its own, so the caller names the side the
-- locomotive is NOT on: `toward` = a world vector pointing AWAY from the locomotive (for a cut a
-- train ran into, the direction that train was travelling). No `toward` in a cut = the old pose.
function Train.derailUnit(rec, i, absV, towardX, towardY, io)
    local u = rec and rec.units and rec.units[i]
    if not u or u.wreck then return false end
    local base = u.rigid or (io and io.unitPose and io.unitPose(rec, u)) or nil
    if not base then return false end
    local rnd01 = (io and io.rnd) or half
    local side = Train.sideOf(rec, i, io)
    local sign = nil
    local hi = Train.headIndex(rec)
    if hi and hi ~= i and rec.units[hi] then
        local ho = tonumber(rec.units[hi].offset) or 0
        sign = ((tonumber(u.offset) or 0) > ho) and -1 or 1
    elseif towardX and RR.Wreck and RR.Wreck.impactSign then
        sign = RR.Wreck.impactSign(base.dirX, base.dirY, towardX, towardY)
    end
    local w
    if RR.Wreck and RR.Wreck.derailPose then
        w = RR.Wreck.derailPose(base, side * (RR.Wreck.DERAIL_OFFSET or 1.5), side * (RR.Wreck.DERAIL_YAW_DEG or 22), rnd01(), sign)
    else
        w = { x = base.x, y = base.y, z = base.z or 0, dirX = base.dirX, dirY = base.dirY }
    end
    u.wreck = { x = w.x, y = w.y, z = w.z or base.z or 0, dirX = w.dirX, dirY = w.dirY }
    u.derailed = true
    persistUnit(io, u)
    log(io, string.format("[Railroader] cars: unit %d (%s, id %s) DERAILED at v=%.2f m/s -- the train is stuck until"
          .. " it is taken off (RR.Cars.detach) or lifted (RR.Cars.rerail)",
          i, tostring(u.kind), tostring(u.id), tonumber(absV) or 0))
    return true
end

--------------------------------------------------------------------------
-- hardImpact(rec, lead, absV, leadDecided, io) -> locoDerails, carsDerailed
--
-- Called once per HARD contact, with the index of the unit that struck and -- when that unit
-- is the locomotive -- HER answer from Obstacle.shouldDerailImpact. Runs RR_Wreck.cascade over
-- the consist and freezes every car it names; whether the LOCOMOTIVE comes off is handed back,
-- because her wreck is the adapter's to make (the settle slide, the sound, the persisted
-- pose). With no cars this is exactly `leadDecided`, so a bare locomotive behaves as she
-- always did.
--------------------------------------------------------------------------
-- `forced` (the open rail end, below): the lead's fate is DECIDED by the caller whichever unit
-- it is -- a car that runs off the end of the rails comes off by the end rule, not by CAR_V0.
local function strike(rec, lead, absV, leadDecided, forced, what, io)
    local units = rec and rec.units
    lead = lead or Train.headIndex(rec) or 1
    if not (units and #units > 1 and RR.Wreck and RR.Wreck.cascade) then
        return (lead == (Train.headIndex(rec) or 1)) and (leadDecided and true or false) or false, 0
    end
    local hi = Train.headIndex(rec)
    local rnd01 = (io and io.rnd) or half
    local decided = nil
    if lead == hi or forced then decided = leadDecided and true or false end
    local out, count = RR.Wreck.cascade(units, lead, absV, rnd01, decided)
    local carsOff = 0
    -- each car throws out its end AWAY from her (derailUnit reads its place in the train)
    for i = 1, #units do
        if i ~= hi and out[i] and Train.derailUnit(rec, i, absV, nil, nil, io) then carsOff = carsOff + 1 end
    end
    if count > 0 then
        log(io, string.format("[Railroader] cars: %s by unit %d at %.2f m/s -> %d unit(s) off the rails%s",
              what or "HARD strike", lead, tonumber(absV) or 0, count, (hi and out[hi]) and " (the locomotive among them)" or ""))
    end
    if carsOff > 0 and not (hi and out[hi]) and io and io.wreckSound then
        -- the wreck sound, at the unit that struck, not at her (when SHE comes off too, her own
        -- wreck makes the sound)
        io.wreckSound(rec, lead, absV)
    end
    return (hi and out[hi]) and true or false, carsOff
end

function Train.hardImpact(rec, lead, absV, leadDecided, io)
    return strike(rec, lead, absV, leadDecided, false, "HARD strike", io)
end

--------------------------------------------------------------------------
-- runOffEnd(rec, lead, absV, io) -> locoDerails, carsDerailed
--
-- THE UNIT THAT RUNS OFF AN OPEN RAIL END IS THE ONE THAT COMES OFF (owner, in game 2026-09-18).
-- The END unit -- the rear-most one when she backs off the route start, the front-most when she
-- runs off its end (endUnit below) -- comes off by the end rule, and the strike walks the train
-- from it by RR_Wreck.cascade exactly as a HARD strike does (the followers roll the ramp, which
-- is nothing below 8 m/s). Whether SHE comes off is handed back. A bare locomotive answers
-- true, the old rule exactly.
--------------------------------------------------------------------------
function Train.runOffEnd(rec, lead, absV, io)
    return strike(rec, lead, absV, true, true, "ran off an OPEN rail end", io)
end

--------------------------------------------------------------------------
-- rerailUnit(rec, i, io) -> true when car i was off the rails and is now on them.
--
-- THE ONE WAY A CAR GOES BACK ON (3f-3): the debug lift walks the train through it, and the
-- Task 2.M procedure's successful pull calls it for the one car it was worked on. Its job is
-- cleared with the wreck (io.clearJob) -- a job left standing on a car that is back on the
-- rails would offer the jack menu again at pass 18.
--
-- rerailCars(rec, io) -> how many cars were lifted: every wrecked car of the record.
--------------------------------------------------------------------------
function Train.rerailUnit(rec, i, io)
    local u = rec and rec.units and rec.units[i]
    if not (u and u.wreck) or i == Train.headIndex(rec) then return false end
    u.wreck, u.derailed = nil, nil
    persistUnit(io, u)
    if io and io.clearJob then io.clearJob(u) end
    u._rerailJob = nil
    return true
end

function Train.rerailCars(rec, io)
    local units = rec and rec.units
    if not units then return 0 end
    local hi = Train.headIndex(rec)
    local n = 0
    for i = 1, #units do
        if i ~= hi and units[i].wreck and Train.rerailUnit(rec, i, io) then n = n + 1 end
    end
    return n
end

--------------------------------------------------------------------------
-- brakeWatch(rec, brakeInput, absV, dt, massKg, notch) -> a log line, or nil
--
-- THE STOP IS MEASURED, NOT FELT (3.B-2 part 2, owner 2026-09-17), and since step 4c it is ONE
-- instrument in both processes: from the tick the brake is first applied above walking pace to
-- the tick she stands, the mileage, the seconds and the mass Drive.step was fed come back as one
-- line -- what actually happened, in the units the claim is made in. Singleplayer's tick and the
-- server's call it at the same point (right after Drive.step), so a `brake stop:` line in a
-- server log and one in a client's console.txt mean the same thing. One small table per brake
-- application, never per tick; released before a stop, it is dropped.
--------------------------------------------------------------------------
function Train.brakeWatch(rec, brakeInput, absV, dt, massKg, notch)
    local b = rec._brk
    if not b then
        if (brakeInput or 0) > 0 and absV > 1.0 then
            rec._brk = { d = rec.distance, v = absV, t = 0, mass = massKg, notch = notch or 0 }
        end
        return nil
    end
    b.t = b.t + (dt or 0)
    if absV < 1e-3 then
        rec._brk = nil
        local mph = (RR.Drive and RR.Drive.mph) and RR.Drive.mph(b.v) or b.v * 2.23694
        return string.format("[Railroader] brake stop: from %.1f mph (%.1f m/s) in %.1f tiles, %.1f s -- mass fed to"
              .. " Drive.step %.1f t, %d unit(s), throttle at application %d",
              mph, b.v, math.abs((rec.distance or 0) - b.d), b.t, (b.mass or 0) / 1000,
              (rec.units and #rec.units) or 1, b.notch)
    elseif (brakeInput or 0) == 0 then
        rec._brk = nil          -- released before a stop: nothing to say
    end
    return nil
end

--------------------------------------------------------------------------
-- THE LEADING UNIT (3.B-2 part 1). A train is swept at the END that is going into the
-- obstacle. The list is in ROUTE ORDER since sub-step 3g: forward the FRONT-MOST unit leads
-- (her, or a car coupled at her nose, at a negative offset), in reverse the REAR-MOST one.
-- With nothing in front of her unit 1 is her at offset 0.
-- leadUnit(rec, dd) -> index, offset   (dd: the signed move along the route this tick)
--------------------------------------------------------------------------
function Train.leadUnit(rec, dd)
    local n = RR.Body.trainUnits(rec)
    if n <= 1 then return 1, 0 end
    local i = ((dd or 0) >= 0) and 1 or n
    return i, (tonumber(rec.units[i].offset) or 0)
end

--------------------------------------------------------------------------
-- THE TRAIN MEETS THE END OF THE ROUTE, NOT THE LOCOMOTIVE (Task 3.B-1, and 3g for her nose).
-- `e.distance` is HER mileage. The cars behind her ride at lower distance, so a train backing
-- onto the START of an open route stops when its LAST unit's centre reaches it; the route END
-- is met by the FRONT-most unit, which with cars coupled at her nose is a car at a negative
-- offset, so she stops short of the end by its distance ahead of her. Both are 0 with no cars:
-- exactly the clamp a bare locomotive has always had. RR_Consist owns the two numbers.
--
-- endClamp(e) -> hitStart, hitEnd, clampD     (false, false, nil while she is inside the route)
-- The caller asks only for a route that is not looped.
--
-- endUnit(e, hitStart) -> the index of the unit AT that end: the rear-most when she backed off
-- the start, the front-most off the end. It is the unit an open rail end derails (runOffEnd).
--------------------------------------------------------------------------
function Train.endClamp(e)
    local tailMin, frontOff = 0, 0
    local units = e.units
    if units and #units > 1 then
        tailMin  = RR.Consist.tailOffset(units)
        frontOff = RR.Consist.frontOffset(units)
    end
    local headMax  = e.route.length + frontOff
    local hitStart = e.distance < tailMin
    local hitEnd   = e.distance > headMax
    if not (hitStart or hitEnd) then return false, false, nil end
    local clampD = hitStart and tailMin or headMax
    return hitStart, hitEnd, clampD
end

function Train.endUnit(e, hitStart)
    local nU = (e.units and #e.units > 1) and #e.units or 1
    local endUnit = hitStart and nU or 1
    return endUnit
end

--------------------------------------------------------------------------
-- trimOwned(units, ownerOf) -> units, notes          (step 4d, 2026-09-23)
--
-- ONE OWNER PER CAR, at the moment a train is adopted from its save. A car the cuts registry
-- gives to a standing cut cannot also be listed on a locomotive -- a save can only say both if it
-- was written between the two halves of an uncoupling (her consist and the registry are written in
-- the same call, so this is a crash, not a path). The train keeps everything up to the first such
-- car on each side of her and drops it and everything past it: an uncoupling takes the whole part
-- beyond the joint, and two records posing one car is the RR_Crush / RR_ServerCollision class of
-- defect inside a single process.
--
-- Singleplayer's RR_Cars.onAdopt has done this inline since sub-step 3a; it moved here in 4d so the
-- server, which now adopts cuts too, asks the same rule instead of a second copy of it. `ownerOf(id)`
-- is the adapter's lookup (the cut's id or nil). `notes` is nil when nothing was dropped, else one
-- entry per side: { i = index in the input, id = car id, cut = its owner, behind = true|false }.
-- The input list is never written.
--------------------------------------------------------------------------
function Train.trimOwned(units, ownerOf)
    local C = RR.Consist
    local hi = units and C and C.headIndex(units)
    if not (hi and ownerOf) then return units, nil end
    local lo, top = 1, #units
    local notes = nil
    for i = hi + 1, #units do
        local cid = ownerOf(units[i].id)
        if cid ~= nil then
            top = i - 1
            notes = notes or {}
            notes[#notes + 1] = { i = i, id = units[i].id, cut = cid, behind = true }
            break
        end
    end
    for i = hi - 1, 1, -1 do
        local cid = ownerOf(units[i].id)
        if cid ~= nil then
            lo = i + 1
            notes = notes or {}
            notes[#notes + 1] = { i = i, id = units[i].id, cut = cid, behind = false }
            break
        end
    end
    if not notes then return units, nil end
    local out = {}
    for k = lo, top do out[#out + 1] = units[k] end
    return out, notes
end

RR.Train = Train
return Train
