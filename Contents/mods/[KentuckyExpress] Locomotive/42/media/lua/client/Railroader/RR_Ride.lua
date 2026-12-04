--***********************************************************************
-- Railroader / RR_Ride  -- player seating + MANUAL DRIVE controls (Task 1.D)
--
-- Vanilla B42 has NO rideable system. This pins the player onto a moving custom
-- entity (camera tracks it, walking input blocked) using only Lua + verified
-- engine methods -- no BaseVehicle. Proven in the vertical slice; Task 1.D adds
-- the driver's controls on top of the same pin.
--
-- Seating (each grounded in decompiled B42):
--   * IsoPlayer:setBlockMovement(true)  -> freeze input-driven walking (exactly
--     what vanilla does while the world map / on-screen keyboard is open).
--   * Each tick, snap player x/y/z to the entity's current pose; camera follows.
--   * animal:setCollidable(false) so its separate() doesn't shove us off the seat.
--
-- Driving (writes the entity's RR_Drive control inputs; physics runs in
-- RR_TrainEntity.onTick):
--   E  board/leave (like a vehicle) -- see below.   L/K  legacy debug mount/dismount
--   W  throttle +1 notch    S  throttle -1 notch   (0=idle .. 8=Run 8)
--   R  reverser cycle F -> N -> R   (only near a standstill -- can't reverse a
--                                    rolling loco; realistic). Also turns the DRIVER
--                                    round: his default facing is the direction the
--                                    handle selects (travelFacing / Drive.faceSign).
--   Space (HOLD)  independent air brake  (ramps to full; release to release)
--   RMB (HOLD)  look toward the cursor (swings the driver's facing + vision cone);
--               release = face along the rails, the way the reverser points.
--               Reproduces vanilla free-look, which setBlockMovement disables (the
--               engine skips input turning while movement is blocked).
-- Mounting NO LONGER auto-departs -- the player drives (replaces old G auto-run;
-- G stays as a debug cruise when nobody is seated).
--
-- ON A CONTROLLER (Task 2.H): the same controls, on the DPad plus three buttons --
-- see client/RR_RideJoypad.lua and shared/RR_JoyMap.lua. Nothing about the cab is
-- re-implemented there: the pad calls Ride.control below, exactly as the keys do,
-- and its brake is OR-ed into the same e.brakeInput (as a LATCH, not a hold).
--
-- E-key board/leave (vehicle-like, the primary control):
--   * On foot: SINCE TASK 3.H W2 (2026-11-01) only at a cab DOOR, standing on her walkway
--     (RR_LocoWalkClient.onE) -- up a corner ladder first. The old boarding from the ground,
--     within MOUNT_REACH tiles OF THE LOCO'S DRAWN HULL (mountNearest), is kept only on a
--     connected client, where walking on her is W7.
--   * Seated, leaving: by the front or the rear door (the cab radial), onto that door's
--     landing (RR_LocoWalkClient.leaveBy); beside her as below where the walk does not run.
--   * Seated & stopped: step off -- placed a little to the SIDE of the loco by the
--     cab door, always on the CAMERA-FACING side (bottom of the iso screen) so the
--     body isn't hidden behind the hood.
--   * Seated & MOVING: cut throttle to idle + full service brake, then auto-step-off
--     the instant the loco comes to rest (pendingDismount, resolved in onTick).
--
-- WHAT WAS *NOT* TAKEN FROM RailroaderMP (merge step M4, 2026-08-15). Their netcode
-- landed here -- seats, the board lock, the release command, the sendControl posts --
-- but four of their edits change how the cab behaves for a player who is alone, and
-- none of the four is a synchronisation problem. ALL FOUR WERE PUT TO THE OWNER AND
-- ALL FOUR ARE DECLINED (2026-08-15): the cab stays exactly as singleplayer has it.
-- Written down so the next reader does not re-take them from a diff that looks
-- unfinished -- every one of them merges cleanly, so nothing else would stop it:
--
--   1. BOARDING A DERAILED LOCO IS REFUSED in their tree. Not taken, and it is the
--      one that would have contradicted a decision on the record: a wreck still
--      shelters you (Task 1.P), you can still sleep in her (Task 1.O), and her cab
--      container is reachable "the same way you climb into any wreck's cab" (owner,
--      Task 1.Q). Their fork is a multiplayer mod and can afford one rule; this file
--      has to be both. If MP wants it, it belongs on `RR.MPClient`, in M5 with the
--      rest of boarding.
--   2. A 5 km/h BOARDING GATE, and DRIVER_DISMOUNT_SPEED replacing the stop-first
--      courtesy. Not taken. The second half is the expensive one: theirs prints
--      "stop before leaving the driver seat" and returns, which DELETES the shipped
--      behaviour that E on a rolling locomotive cuts the throttle, applies the brake
--      and steps you off once she stands (pendingDismount) -- the whole reason the
--      debug K key is documented as "without E's stop-first courtesy". Their version
--      is written for PASSENGERS, who may step off a slow train and who do not exist
--      here yet (M5).
--   3. A HALO AND A LOG LINE ON EVERY REFUSED CONTROL, worded "Railroader profession
--      required". Not taken twice over: the wording has been wrong since Task 2.I
--      (the books qualify a driver too, and the cab already says so on boarding),
--      and a halo on every W press against a de-duplication gate that does not cover
--      this path is a spam channel.
--   4. AN "OUT OF ORDER" CASE IN Ride.startRefusal (condition <= IMMOBILIZE_AT).
--      Was deferred rather than refused -- a real gap of ours (the starter turns and
--      drains a bank that can never catch, the same diagnosis-hostile shape the
--      2026-08-10 start-logging work went after) waiting on M6, because the sentence
--      that names the state had to be written knowing whether it is terminal.
--      **DONE IN M6, and it is not terminal any more**: repair landed in both modes,
--      so a locomotive at zero is a wrench or a strip of tape away from turning over.
--      IGUI_RR_OutOfOrder was already shipped by the HUD alarm strip; see startRefusal.
--
-- A fifth, at the call site: pinRider's setTargetAndCurrentDirection is ours, not
-- their bare setForwardDirection -- and that one is settled on the decompile rather
-- than on preference, because their call is a strict subset of ours. Reasoning is
-- beside the code. All five are in docs/MP_MERGE_LOG.md.
--***********************************************************************

require("Railroader/RR_Drive")
require("Railroader/RR_Engine")
require("Railroader/RR_SeatHold")   -- riders stand on the cab floor; gravity is told otherwise
require("Railroader/RR_CabLoad")    -- an overloaded rider pays a car's fare: discomfort, no damage
local Drive  = RR and RR.Drive
local function rideAtan2(y, x) if math.atan2 then return math.atan2(y, x) end return math.atan(y, x) end
local Engine = RR and RR.Engine

local Ride = {}
Ride.current = nil     -- the active entity record from RR.TrainEntity.active
Ride.pendingDismount = false  -- E pressed while rolling: brake now, step off once stopped

local REVERSE_GATE = 0.2   -- m/s below which the reverser may be switched

--------------------------------------------------------------------------
-- dbg(): the E key's own instrument. Boarding is the one control that can refuse
-- for four different reasons and say nothing -- out of reach, no record, the wrong
-- loco, a request already in flight -- and "E does nothing" is what the player
-- reports. OFF by default; `RR.Ride.DEBUG_BOARD = true` in the console arms it.
-- Taken from RailroaderMP in M4, moved onto a module knob (the house shape --
-- RR.Collider.EJECT_PAD, RR.ParkedWall.enabled) rather than the new global it
-- arrived on, and deliberately NOT hung off RR.Debug: that gate also arms the
-- teleport keys, and a tester chasing a boarding report should not have to.
--------------------------------------------------------------------------
Ride.DEBUG_BOARD = false
local function dbg(fmt, ...)
    if Ride.DEBUG_BOARD then print(string.format("[Railroader] board: " .. fmt, ...)) end
end

--------------------------------------------------------------------------
-- nowMs(): wall-clock milliseconds for the board lock below. Nil when the global
-- is unavailable, which disables the lock rather than guessing at a clock.
--------------------------------------------------------------------------
local function nowMs()
    if not getTimestampMs then return nil end
    local ok, t = pcall(function() return getTimestampMs() end)
    if ok and t then return t end
    return nil
end

-- BOARD LOCK -- multiplayer only, and it cannot arm in singleplayer. On a client the
-- mount is not confirmed until the server answers (~100 ms), so E appears to do
-- nothing and the player taps it again -- which used to board and then instantly
-- alight (their field log: "re-seated" then "stepped off" 0.1-1 s later). E is
-- swallowed for BOARD_LOCK_MS after a board REQUEST, in both directions, so the
-- second tap can neither re-send nor undo it. `Ride._boardAt` is stamped only in the
-- RR.MPClient branch of mountNearest, so in solo the lock is never armed and E keeps
-- its immediate answer.
local BOARD_LOCK_MS = 1000

-- LEAVE LOCK -- multiplayer only, and the mirror of the board lock above (defect (AY),
-- owner 2026-08-29: *"press E a few times and she stops, he gets out, a red message
-- appears, and then he is put straight back into the cab"*).
--
-- `Ride.toggle` decides "board or leave" from `Ride.current` ALONE, and it has no memory
-- of a step-off already under way. While she brakes that is harmless -- the seat is still
-- taken, so every extra E just re-latches the same request. The moment `dismount` runs it
-- stops being harmless: `Ride.current` goes nil, and the NEXT press -- one the player made
-- before he saw himself step off -- is read as BOARD. That press then sets
-- `_boardPending`, which is precisely the flag that punches through RR_MPClient's
-- anti-re-seat grace, so the auto-mount that grace exists to suppress fires at once. He
-- was not dragged back in by a stale packet: the server did exactly what his own second
-- press asked for.
--
-- So a step-off is not finished when the body is on the ground -- it is finished when the
-- SERVER says the seat is free. Until then E means "I am still getting out" and re-sends
-- the release rather than asking for the seat back. Bounded, because a lost confirmation
-- must not lock a player out of his own locomotive: after LEAVE_CONFIRM_MS the leave is
-- forgotten and E boards again, which is this build's behaviour today.
local LEAVE_CONFIRM_MS = 3000

-- ...and the same rule the other way round: once the local sim reads stopped, wait this
-- long for the SERVER's number to agree before sending the release anyway. Without a
-- ceiling a frozen `_sV` -- an older server, a dead stream -- would latch the driver in
-- his seat for ever, which is a worse failure than the one it is guarding against.
local LEAVE_WAIT_MAX_MS = 3000

--------------------------------------------------------------------------
-- seatWorld: the world point the driver sits at THIS frame. The pose is the loco's
-- body CENTRE (the two-truck chord); the driver belongs in the CAB, which sits a
-- fixed offset toward one end (RR.Body.seatOffset -- longitudinal + lateral + lift,
-- body-local). We turn that body-local offset into world coords with the pose's
-- forward + right vectors (right = forward rotated -90, matching RR_Collider /
-- RR.Body.toLocal). The pose direction is fixed to the route (NOT flipped by the
-- reverser -- see RR_LightsRender.leadSign), so the cab end is stable when reversing.
-- The size-derived offset is constant per loco, so it's cached on the record.
--------------------------------------------------------------------------
local function seatOffsets(e)
    if e._seat then return e._seat end
    local size = 0.7
    if e.animal then pcall(function() size = e.animal:getAnimalSize() end) end
    local u, w, lift = 0, 0, 0
    if RR.Body and RR.Body.seatOffset then u, w, lift = RR.Body.seatOffset(size) end
    e._seat = { u = u, w = w, lift = lift, size = size }
    return e._seat
end

local function seatWorld(e, pose)
    -- The formula itself lives in the pure RR_Body (Body.seatWorld) -- it is the same
    -- answer the cab heat source and the cab dome light need, and three hand-written
    -- copies is how the dome light came to be lighting the long hood. Kept behind this
    -- local (and the cached size) so the per-tick call site is unchanged.
    --
    -- `e.seat` is 0 for the driver -- always, in singleplayer, because nothing here
    -- can set it otherwise -- and 1..n for a passenger, which only the netcode can
    -- assign (M5). Passing it means the server (RR_ServerTrain.pinSeats) and this
    -- client compute the same world point from the same shared function, which is
    -- what puts a seated body where every other client already draws it.
    local s = seatOffsets(e)
    if RR.Body and RR.Body.seatWorld then
        local x, y, z = RR.Body.seatWorld(pose, s.size, e and e.seat or 0)
        if x then return x, y, z end
    end
    -- Fallback: RR_Body failed to load, so there is no PASSENGER_SEATS table either
    -- and the driver's own offset is the only one that can be honoured.
    local fx, fy = pose.dirX or 0, pose.dirY or 0
    local rx, ry = -fy, fx                       -- right of travel
    return pose.x + s.u * fx + s.w * rx,
           pose.y + s.u * fy + s.w * ry,
           (pose.z or 0) + (s.lift or 0)
end

--------------------------------------------------------------------------
-- travelFacing: the driver's DEFAULT facing -- along the rails, in the direction the
-- REVERSER has selected. The pose above is always the +distance tangent (the loco has
-- no wrong way round), so running in REVERSE means the driver faces the other way down
-- that same tangent: negate it. The seat does NOT move -- the cab end is fixed to the
-- body, the man in it just turns round, which is what makes the pose stable when the
-- handle is thrown.
--
-- The rule itself is pure and unit-tested (Drive.faceSign); its one piece of memory --
-- NEUTRAL keeps the direction last selected, so centring the handle to start or shut
-- down the diesel doesn't spin the driver round -- rides on the record as _faceSign.
--------------------------------------------------------------------------
local function travelFacing(e, pose)
    local s = 1
    if Drive and Drive.faceSign then
        s = Drive.faceSign(e and e.reverser, e and e._faceSign)
        if e then e._faceSign = s end
    end
    return (pose.dirX or 0) * s, (pose.dirY or 0) * s
end

-- Engine start/stop (engine-start mechanic). Cranking = HOLD W while the engine
-- is off & seated (polled each tick, like the brake); shutting down = HOLD S with
-- the throttle already at idle. See onTick.
local SHUTDOWN_HOLD  = 1.4   -- s of holding S at notch 0 to shut the engine down
-- Published so the control stand can draw the latch as a progress bar rather than
-- keeping a second copy of the number (RR_DriveHud -> RR_HudModel.quadrant).
Ride.SHUTDOWN_HOLD = SHUTDOWN_HOLD
local START_GATE_MSG = 2.0   -- s between repeated "can't start yet" console hints

--------------------------------------------------------------------------
-- startEnv: the weather input to Engine.startChance -- COLD, and only cold. Pulled
-- from the live ClimateManager; missing data => ideal (no penalty). getTemperature()
-- is °C (verified in decompiled B42).
-- RAIN IS DELIBERATELY NOT READ (owner 2026-08-08, conductor ferreirajc87's report): a
-- diesel has no ignition system to soak, so damp weather cannot make it harder to start.
-- The isRaining() call that used to fill env.wet is gone; don't put it back.
--------------------------------------------------------------------------
-- external power for a JUMP-START ("прикур"): a running generator powering the
-- loco's square, OR live grid power inside a building (a depot shed that is a mapped
-- room, while the world's electricity is still on). No hardcoded depot list -- the
-- square answers for itself, so any powered building or generator qualifies. There
-- is no wayside charger on the branch; a flat bank is jumped, then the engine's own
-- generator brings it back once running.
local function hasExternalPower(e)
    local sq = e and e.animal and e.animal:getSquare()
    if not sq then return false end
    local powered = false
    pcall(function()
        -- A running generator powering the square. We go through the CHUNK's
        -- isGeneratorPoweringSquare, which is what haveElectricity() checks AFTER its
        -- exterior gate -- calling it directly means the jump works from a generator
        -- outdoors too, regardless of the allowExteriorGenerator sandbox option.
        local ch = sq.getChunk and sq:getChunk()
        if ch and ch.isGeneratorPoweringSquare
           and ch:isGeneratorPoweringSquare(sq:getX(), sq:getY(), sq:getZ()) then
            powered = true
        elseif sq:haveElectricity() then
            powered = true
        elseif sq.hasGridPower and sq:hasGridPower() and sq:getRoom() ~= nil then
            powered = true   -- live grid inside a building (a depot shed with a room)
        end
    end)
    return powered
end

local function startEnv(e)
    -- `pro` is the PROFESSION, not the licence: a self-taught driver who read the
    -- journal may start her, he is simply worse at it (RR_Engine START_BASE_SELF and
    -- the full drain per attempt). The two are separate fields on purpose -- a book
    -- must never quietly buy the professional's edge at the starter.
    local env = { licensed = Ride.isLicensed(e), pro = Ride.isPro(e),
                  externalPower = hasExternalPower(e) }
    pcall(function()
        local cm = getClimateManager()
        if cm then
            env.tempC = cm:getTemperature()
        end
    end)
    return env
end

--------------------------------------------------------------------------
-- drainEnv(e): the ONE field prime/crankTick read -- who is at the starter. The
-- table is reused rather than built per call, because these two run every tick for
-- the whole three-second start sequence and a fresh table each frame is exactly the
-- kind of per-frame allocation the v1.0.1 pass went looking for. Ride.isPro caches
-- the trait query on the record, so this costs one field read.
--------------------------------------------------------------------------
local DRAIN_ENV = { pro = false }
local function drainEnv(e)
    DRAIN_ENV.pro = Ride.isPro(e)
    return DRAIN_ENV
end

--------------------------------------------------------------------------
-- sayBad(key, fallback): tell the PLAYER (not the log) why the cab won't answer.
-- The vanilla channel for "you can't do that" is a red halo over the character's
-- head -- HaloTextHelper.addBadText(player, getText(key)) -- which is exactly how a
-- vehicle refuses you ("can't sleep in a moving car", ISVehicleMenu.lua). getText
-- returns the KEY itself when a translation is missing, so fall back to plain text.
-- Every caller is behind a de-dupe gate (e._licGate / e._crankGate), so a held key
-- can't spam the halo. print() stays as the log trail.
--------------------------------------------------------------------------
local function sayBad(key, fallback)
    local p = getPlayer()
    if not p then return end
    pcall(function()
        local txt = getText(key)
        if not txt or txt == "" or txt == key then txt = fallback end
        HaloTextHelper.addBadText(p, txt)
    end)
end

-- sayNote(key, fallback): the same channel in its NEUTRAL colour. A cancelled
-- shutdown is neither a refusal (addBadText, the red one) nor an achievement -- it is
-- the cab confirming a switch went back, which is what HaloTextHelper.addText is for.
local function sayNote(key, fallback)
    local p = getPlayer()
    if not p then return end
    pcall(function()
        local txt = getText(key)
        if not txt or txt == "" or txt == key then txt = fallback end
        HaloTextHelper.addText(p, txt)
    end)
end

--------------------------------------------------------------------------
-- THE PASSENGER SEAT SAYS SO NOW  (MP beta 2026-08-17, defect (I)).
--
-- The most expensive UX defect of the evening, and it cost fifteen minutes at the
-- start in front of everybody: a volunteer sat down as a PASSENGER, pressed W, and got
-- nothing. No refusal, no halo, no line on the panel, not even a packet -- the input
-- died on a bare `return` in the key handler below. It reads as "the mod is broken",
-- which is what it was reported as.
--
-- THE MESSAGE ALREADY EXISTED, IN BOTH LANGUAGES, AND WE NEVER LET IT BE EARNED.
-- `IGUI_RR_Reject_DriverSeat` ("You are not at the controls" / "Вы не за контроллером")
-- ships, and the SERVER sends it -- RR_ServerTrain rejects a control command from
-- anyone who is not `e.driver`. The client just swallowed the keypress before a packet
-- could go, so the server never got the chance to speak. So this refuses locally with
-- the same key: no round trip, and it also covers the starter, the lights and the horn,
-- which the server never sees at all.
--
-- WHERE IT IS ASKED. Not in the key handler -- that is where the old gate was, and it
-- is exactly why the CONTROLLER (RR_RideJoypad calls Ride.control directly), the cab
-- radial menu and the light switches all still worked from the passenger seat while
-- the keyboard did not. It is asked at the CHOKE POINTS instead: controlStep (every
-- throttle/reverser input, whatever pressed it), startRefusal (which the key, the
-- radial slice and the pad all consult), stopEngine, the two light switches and the
-- horn/bell. The rule itself is the pure RR_MPRules.mayWorkControls.
--
-- THROTTLED, because a refusal that floods is its own defect: a held key or a mashed
-- pad button would stack halos faster than they fade. One line per REFUSE_EVERY
-- seconds -- long enough not to nag, short enough that a second try answers again.
--------------------------------------------------------------------------
Ride.REFUSE_EVERY = 2.0        -- seconds between spoken seat refusals
local lastRefuseMs = 0

-- seatRefusal(e) -> translation key, or nil when this seat may work the controls.
function Ride.seatRefusal(e)
    if not e then return nil end
    local may = true
    if RR.MPRules and RR.MPRules.mayWorkControls then
        may = RR.MPRules.mayWorkControls(e.seat)
    else
        may = not e.passenger            -- shared module missing: the same answer
    end
    if may then return nil end
    return "IGUI_RR_Reject_DriverSeat"
end

-- refuseSeat(e) -> true if this input was refused (and, at most every REFUSE_EVERY,
-- said so). Callers read it as "stop here".
function Ride.refuseSeat(e)
    local key = Ride.seatRefusal(e)
    if not key then return false end
    local now = 0
    pcall(function() now = getTimestampMs() end)
    if now == 0 or (now - lastRefuseMs) >= Ride.REFUSE_EVERY * 1000 then
        lastRefuseMs = now
        sayBad(key, "You are not at the controls")
    end
    return true
end

--------------------------------------------------------------------------
-- isDriverOf(e) -> true when the player at THIS keyboard is the one working that cab's
-- controls. Not "is he aboard": the man in the second seat is aboard and works nothing.
--
-- IT EXISTS BECAUSE THAT DISTINCTION WAS COLLAPSED IN FOUR PLACES AND COST THE PASSENGER
-- HIS EARS (MP beta defect (BC), 2026-09-06). `RR_MPClient`'s horn and bell handlers
-- skipped the server's broadcast whenever `RR.Ride.current == e`, under a comment saying
-- "the driver's own client already played it locally" -- and `Ride.current` is set by
-- `mountRecord`, which is the same function for seat 0 and seat 3. So the one listener
-- standing next to the tifon was the one listener the sound was withheld from.
--
-- IT IS DERIVED, NOT RE-STATED: `seatRefusal` is already the single definition of "may
-- this seat work the controls" (defect (I)), so asking it here cannot drift from what
-- the throttle, the starter and the light switches ask. A second `not e.passenger`
-- written out by hand is exactly how the four copies above came to disagree.
--------------------------------------------------------------------------
function Ride.isDriverOf(e)
    if not e or Ride.current ~= e then return false end
    return Ride.seatRefusal(e) == nil
end

--------------------------------------------------------------------------
-- isLicensed(e): may the character in this cab work the loco? The ONE place the
-- engine-side query is read from; the pure model gets it as a boolean (RR_Engine
-- env.licensed).
--
-- IT IS NO LONGER JUST THE PROFESSION. Since the training system (RR_Training) the
-- answer is "the Railroader profession, OR the operating journal for THIS model,
-- read in her cab" -- see docs/TRAINING_DESIGN.md. Still binary: there is no
-- driving skill and no partial competence, only qualified or not.
--
-- Cached on the record, because it is asked every tick and the query walks the
-- character's knownRecipes. Two things clear that cache: boarding (mountRecord) and
-- finishing a book while already seated (RR_Licence.grant sets e.licensed = nil) --
-- which is exactly the case that must not need climbing out and back in.
--
-- An EMPTY cab (debug G cruise, no driver) is unrestricted: nobody to card.
--------------------------------------------------------------------------
-- (AU) A REFUSAL IS NEVER CACHED, and that is the rule rather than a patch.
--
-- The cache was dropped by `RR_Licence.invalidate()`, called from our takeover of
-- `ISReadABook:complete`. In MULTIPLAYER that takeover never runs on the client: a
-- timed action is performed by the SERVER on its own copy of the character
-- (NetTimedActionPacket.processServer -> NetTimedAction.perform -> complete), and the
-- client's recipe list is pushed DOWN afterwards by `sendSyncPlayerFields`. So the
-- permit arrived, `mayOperate` said yes, and the cab stayed dead on a `false` that
-- nothing was left to clear. Measured 2026-08-29, and the report built for the 2026-08-09
-- version of this defect printed it in one line:
--     RR_Operate_GP7=true(own:true)   may operate: true
--     cached on the record: e.licensed=false   RR_Ride.isLicensed(): false
--
-- The fix is not another invalidation hook. It is that the two answers are not
-- symmetrical: a permit can only ever be GAINED while a man sits in the seat -- by
-- finishing a book, by an admin's `teach`, by the profession backfill, by a server
-- sync we do not see. So caching `true` is free and caching `false` is a trap, and
-- every future path that grants one is healed by this without knowing about it.
-- A refusal is therefore re-asked, at most `LICENCE_RECHECK` ticks apart; the cost is
-- one `isRecipeActuallyKnown` per second on a cab the driver may not operate anyway.
Ride.LICENCE_RECHECK = 60        -- ticks between re-asks while the answer is NO (0 = never)

function Ride.isLicensed(e)
    if not e then return true end
    if e.licensed == false and (Ride.LICENCE_RECHECK or 0) > 0 then
        e._licRecheck = (e._licRecheck or 0) + 1
        if e._licRecheck >= Ride.LICENCE_RECHECK then
            e._licRecheck = 0
            e.licensed = nil          -- ask again below; a YES then sticks for good
        end
    end
    if e.licensed == nil then
        local L = RR and RR.Licence
        if L then
            e.licensed = L.mayOperate(getPlayer(), L.modelOf(e)) == true
        else
            -- RR_Licence missing (a load failure): fall back to the old profession-only
            -- rule rather than locking every cab. Fail open, loudly enough to log.
            local P = RR and RR.Profession
            e.licensed = (not P) or P.hasLicense(getPlayer()) == true
        end
    end
    return e.licensed == true
end

--------------------------------------------------------------------------
-- mayConsist(e): may the man in THIS seat pull a train with cars on (Task 3.B-2 part 2,
-- sub-step 3e)? The rule is RR_Training.mayConsist, reached through RR_Licence exactly as
-- coupling reaches it (RR_Cuts, 3c) -- this is the cache and nothing else, the same one
-- isLicensed keeps and with the same asymmetry ((AU), above): a YES sticks, a NO is re-asked
-- every LICENCE_RECHECK ticks, because a permit can only be GAINED while he sits here -- the
-- book finished in the seat, `teach`, a backfill -- and a cached refusal would leave the
-- throttle dead over a driver who has just read his way out of it.
--
-- Fails OPEN when RR_Licence is missing, like isLicensed: a load failure is not a rule,
-- and locking every train on it would be the worse bug. Said once, in the log.
--------------------------------------------------------------------------
function Ride.mayConsist(e)
    if not e then return true end
    if e.consistOk == false and (Ride.LICENCE_RECHECK or 0) > 0 then
        e._consistRecheck = (e._consistRecheck or 0) + 1
        if e._consistRecheck >= Ride.LICENCE_RECHECK then
            e._consistRecheck = 0
            e.consistOk = nil
        end
    end
    if e.consistOk == nil then
        local L = RR and RR.Licence
        if L and L.mayConsist then
            local ok, may = pcall(L.mayConsist, getPlayer())
            e.consistOk = (ok and may == true) and true or false
        else
            if not Ride._consistWarned then
                Ride._consistWarned = true
                print("[Railroader] ride: RR_Licence is not loaded -- trains with cars on may be "
                      .. "driven without the train-handling permit (a LOAD FAILURE)")
            end
            e.consistOk = true
        end
    end
    return e.consistOk == true
end

--------------------------------------------------------------------------
-- isPro(e): does the driver hold the PROFESSION (not merely a book)? This is the
-- one thing the books cannot buy -- it feeds RR_Engine env.pro, i.e. the better
-- start base and the halved battery drain per attempt. Cached beside the licence
-- and cleared with it.
--------------------------------------------------------------------------
function Ride.isPro(e)
    if not e then return false end
    if e.pro == nil then
        local L = RR and RR.Licence
        local P = RR and RR.Profession
        if L then
            e.pro = L.isPro(getPlayer()) == true
        else
            e.pro = (P ~= nil) and P.hasLicense(getPlayer()) == true or false
        end
    end
    return e.pro == true
end

-- E-key board/leave tunables.
-- MOUNT_REACH is measured from the DRAWN HULL (RR.Body.hullDistance), not from the
-- loco's centre: the body is ~15 tiles long, so a centre radius means one number has
-- to cover both "arm's length at the cab door" and "two car-lengths off the nose".
-- 2.0 = you must be standing beside/at the loco, roughly a car's reach. Against the
-- old 8-tile CENTRE radius (owner, 2026-07-30) at the live size 0.7 (hull 14.96 x 3.14):
-- alongside the flanks the reach drops from ~6.4 tiles off the body to 2, while off the
-- nose/tail it goes from ~0.5 (the centre radius barely cleared the hull ends) to a
-- consistent 2. Same 2 tiles everywhere, measured off the body you can see.
local MOUNT_REACH    = 2.0   -- tiles from the loco's hull within which E boards it
local DISMOUNT_SIDE  = 2.0   -- tiles: how far to the side of the loco to place the body
local DISMOUNT_SPEED = 0.15  -- m/s: at/below this the loco counts as stopped (auto step-off)
-- ...and the number the SERVER uses for the same judgement (RR_ServerTrain's
-- STOPPED_SPEED). Kept as its own constant rather than lowering DISMOUNT_SPEED for
-- everybody: 0.15 is shipped, in-game-verified singleplayer behaviour and there is no
-- multiplayer reason to re-time it. See dismountGate().
local MP_DISMOUNT_SPEED = 0.05

-- The speed at or below which THIS build lets a driver step off. One expression, because
-- the request (requestDismount) and the deferred step-off that fulfils it (onTick) have to
-- agree: a request gated on the server's number that was then fulfilled on ours would
-- release the seat in exactly the band the server refuses.
local function dismountGate()
    return (RR.MPClient and MP_DISMOUNT_SPEED) or DISMOUNT_SPEED
end

-- Published so the other ways aboard measure the SAME reach as the E key: the
-- world-menu entry and the controller's interact prompt (RR_BoardMenu).
Ride.MOUNT_REACH = MOUNT_REACH

-- THE BOARDING BAR (owner, 2026-09-18): climbing into the cab takes a moment, like getting
-- into a car, and ends on the cab door slamming shut. RR_BoardAction owns the bar; board()
-- below queues it. Both live: BOARD_TIME 0 = board instantly (the 2.1 behaviour), a nil or
-- empty BOARD_DOOR_SOUND = no door. maxTime units (1/48 s of real time at 1x): 60 ~ 1.25 s,
-- about vanilla's car-entry animation. Halved to 30 (~0.6 s) by the owner, 2026-11-02.
Ride.BOARD_TIME       = 30
Ride.BOARD_DOOR_SOUND = "MetalDoorClose"
-- The same door shuts behind him when he climbs OUT (owner, 2026-09-21). Played by dismount(),
-- the one function every way out of the seat goes through (E, K, the radial, the pad, the
-- netcode's quiet dismount), on the PLAYER's emitter like the boarding one. Nil or empty =
-- no door on the way out.
Ride.LEAVE_DOOR_SOUND = "MetalDoorClose"
-- HER CAB DOORS (Task 3.H W3, owner 2026-11-02): in through a door on her landing = the door opens, a
-- very short bar, he sits, it shuts (RR_BoardAction with a door); out through one = the mirror
-- (RR_LeaveCabAction). maxTime units (1/48 s at 1x): 72 ~ 1.5 s. 0 = no bar on the way out (the W2
-- instant step-off; the way in then takes BOARD_TIME). Both 24 (~0.5 s; 72 in the first cut, cut by the owner 2026-11-02).
Ride.DOOR_BOARD_TIME = 24
Ride.DOOR_LEAVE_TIME = 24
-- a zombie STANDS in that doorway (or on its landing): he forces his way out -- a longer bar, and at its end
-- the zombies there are knocked off their feet and he steps out over them (owner 2026-11-02: zombies at
-- both doors were a trap -- he cannot fight from the seat). ~1.5 s. 0 = refused, the first W5 rule.
Ride.DOOR_FORCE_TIME = 72
-- the door a W2 E-at-a-door named, for a board() reached through the seat menu (an addon's entry
-- opens it even with one seat); kept DOOR_WANT_MS real ms, so a stale one cannot reach another board
Ride.DOOR_WANT_MS = 5000

-- doorSound(p, snd): the cab door, on the PLAYER's emitter -- the one place both doors
-- (in and out) play it. Silent in MP (owner, 2026-09-21), and the engine has exactly one
-- gate there: CharacterSoundEmitter.playSound returns 0 for a character that isInvisible()
-- (an admin's invisibility, which is also why the server would not relay it). The ordinary
-- path is FMODSoundEmitter.playSound: local play + a PlaySound packet to everyone near.
-- An invisible player gets playSoundLocal instead (playSoundImpl -- gated only for a REMOTE
-- invisible body), so he hears his own door and nobody is told, which is what his
-- invisibility asks for. One log line per door, carrying the handle: a 0 there is the
-- engine refusing the name, and "invisible" names the other cause.
function Ride.doorSound(p, snd)
    if not (p and snd and snd ~= "") then return 0 end
    local inv = false
    pcall(function() inv = p:isInvisible() == true end)
    local ok, h = pcall(function()
        if inv then return p:playSoundLocal(snd) end
        return p:getEmitter():playSound(snd)
    end)
    h = (ok and tonumber(h)) or 0
    print(string.format("[Railroader] cab door: %s handle=%d%s", snd, h,
        inv and " (you are invisible: played for you only)" or ""))
    return h
end

--------------------------------------------------------------------------
-- placePlayerBeside: after leaving the cab, set the player down a little to the
-- SIDE of the loco (by the door), always on the CAMERA-FACING side so the body
-- isn't drawn behind the hood. PZ's iso projection puts screen-down at larger
-- (x+y), so of the two perpendiculars to the travel direction we pick the one
-- whose (x+y) is positive -- that points toward the viewer (bottom of screen).
--------------------------------------------------------------------------
local function placePlayerBeside(e)
    local p = getPlayer()
    local pose = e and e.lastPose
    if not p or not pose then return end

    -- unit travel direction (fall back to +Y if degenerate)
    local dx, dy = pose.dirX or 0, pose.dirY or 0
    local len = math.sqrt(dx * dx + dy * dy)
    if len < 1e-4 then dx, dy, len = 0, 1, 1 end
    dx, dy = dx / len, dy / len

    -- perpendicular to travel; flip to the viewer side (px+py > 0 = toward camera)
    local px, py = -dy, dx
    if (px + py) < 0 then px, py = -px, -py end

    -- Step off beside the CAB DOOR: shift the base point down the body by the seat's
    -- longitudinal offset (same end the driver rode), then out to the side.
    local su = (seatOffsets(e) or {}).u or 0
    local bx = pose.x + su * dx
    local by = pose.y + su * dy

    local tx = bx + px * DISMOUNT_SIDE
    local ty = by + py * DISMOUNT_SIDE
    local tz = pose.z or 0

    p:setX(tx); p:setY(ty); p:setZ(tz)
    pcall(function() p:setLastX(tx); p:setLastY(ty) end)  -- no visual slide from the seat
    -- Down from the CAB FLOOR onto the ground, with nothing left for updateFalling to turn
    -- into a landing: let go at the seat's z he would drop most of a level and take damage.
    if RR.SeatHold then RR.SeatHold.ground(p) end
    pcall(function() p:setForwardDirection(-px, -py) end)  -- turn to face the loco
    pcall(function() p:ensureOnTile() end)                 -- settle onto the square
end

--------------------------------------------------------------------------
-- mountRecord: seat the player onto a SPECIFIC active entity record and take its
-- controls. Shared by mountNearest (L key) and the reload auto-remount
-- (RR_TrainEntity.adoptAnimal, when the loco was saved with a rider aboard).
-- Sets e.rider = true so stashState persists the seated state into modData.
--------------------------------------------------------------------------
-- `seat` is 0 (or nil) for the DRIVER and 1..n for a passenger. Only the netcode can
-- ever pass anything but 0 -- every call in client/ is a driver boarding a cab -- so
-- `e.passenger` is false throughout singleplayer and the branches that read it are
-- unreachable there. Passenger boarding itself is M5.
function Ride.mountRecord(e, quiet, seat)
    local p = getPlayer()
    if not p or not e or not e.animal then return end
    Ride.current = e
    -- (AY) Whatever a step-off was still waiting for, he is in a seat again.
    Ride._leaving, Ride._leftAt = nil, nil
    e.seat      = seat or 0
    e.passenger = e.seat > 0
    e.rider = true                                          -- persisted via stashState -> modData (Task 1.G)
    pcall(function() p:setBlockMovement(true) end)          -- freeze walking input
    pcall(function() p:setCanShout(false) end)              -- Q = horn in the cab, not the vanilla yell
    -- Seated benefit: the driver is resting in his seat. B42 keys the "sitting" stat
    -- bonus off isResting() (the flag ISRestAction uses) -- 5x endurance regen
    -- (ZomboidGlobals.sittingEnduranceMultiplier) + ~1.5x slower fatigue accrual,
    -- applied by IsoPlayer.updateEndurance/updateStats_Awake. A pure bool -> no anim,
    -- so it doesn't fight the standing pin. The vanilla in-vehicle path is unreachable
    -- (it's gated on getVehicle()~=nil and !isAnimal(); our loco is an IsoAnimal).
    pcall(function() p:setIsResting(true) end)
    -- Shelter (Task 1.P): the cab has a roof. isResting above is HALF of vanilla's
    -- tent test -- RR_CabClimate supplies the other half (the "Shelter" bed marker),
    -- and together they stop the rain wetting the driver and let his clothes dry.
    -- Warmth is a separate channel entirely (a heat source on the cab tile, driven
    -- from RR_TrainEntity); see the RR_CabClimate header.
    if RR.CabClimate then pcall(function() RR.CabClimate.assertShelter(p) end) end
    -- Holding Q for a long horn would pop the vanilla gesture radial ("Emote"): that is
    -- refused by the ISEmoteRadialMenu.checkKey wrapper at the bottom of this file, NOT
    -- by unbinding the key any more (see the note there for why that came back).
    pcall(function() e.animal:setCollidable(false) end)     -- stop separate() shove
    -- Snap the player onto the seat immediately so a reload remount doesn't leave
    -- them a frame adrift (onTick re-pins every frame after this).
    local pose = e.lastPose
    if pose then
        local sx, sy, sz = seatWorld(e, pose)
        p:setX(sx); p:setY(sy); p:setZ(sz)
        -- sz is the CAB FLOOR, most of a level up: without the hold the engine starts
        -- dropping him the very next update (RR_SeatHold's header).
        if RR.SeatHold then RR.SeatHold.hold(p, sz) end
        -- Facing along the rails the way the reverser points -- boarding a loco that was
        -- saved in REVERSE must not show one frame of the driver looking the wrong way.
        local fx, fy = travelFacing(e, pose)
        pcall(function() p:setForwardDirection(fx, fy) end)
        -- the smoothed facing starts from here: boarding is a snap, not a turn from the last ride's angle
        e._faceA, e._faceT = rideAtan2(fy, fx), nil
    end
    -- Licence (Task 1.F): re-read it for whoever just climbed in. Boarding is NOT
    -- gated -- anyone can sit in the cab and look at the controls; only working them
    -- is. That reads friendlier than a silent "E does nothing" at the door, and the
    -- cab itself explains the rule (HUD + console tell you what you're missing).
    e.licensed = nil
    e.pro      = nil
    e.consistOk = nil        -- 3e: whoever sits down is asked afresh
    local licensed = Ride.isLicensed(e)

    if not quiet then
        if not licensed then
            sayBad("IGUI_RR_NoLicense", "You don't know how to run a locomotive")
            print("[Railroader] IN THE CAB -- but you don't know how to run a locomotive. "
                  .. "Read the operating manual for this model, in this cab -- or take the "
                  .. "Railroader profession.")
        else
            local off = e.engine and Engine and not e.engine.running
            if off then
                print("[Railroader] IN THE CAB. Engine OFF -- reverser to N, then HOLD W to start. Space=brake  E=leave.")
            else
                print("[Railroader] IN THE CAB. W/S=throttle  R=reverser(F/N/R)  Space=brake  hold S(idle)=stop engine  E=leave.")
            end
        end
    elseif RR.MPClient then
        -- The SAME quiet mount is the server's board CONFIRMATION on a client
        -- (RR_MPClient.apply -> mountRecord(quiet = true)), where the singleplayer
        -- wording below is a lie: it reads as though the player had never got off.
        -- Split rather than replaced -- in solo there is no server to confirm
        -- anything, and the only quiet mount there really is the reload re-seat.
        print(string.format("[Railroader] server confirmed seat %s (in the cab).",
              (e.seat and e.seat > 0) and ("passenger " .. tostring(e.seat)) or "driver"))
        -- SAY WHICH SEAT, out loud (MP beta 2026-08-17, defect (I)). A car passenger is
        -- told nothing and needs nothing, because he PICKED the seat and the dashboard
        -- simply is not there. Here the SERVER picks it -- "climb into the cab" gets the
        -- driver's seat if it is free and the lowest passenger seat otherwise -- so the
        -- one fact vanilla can take for granted is the one the player does not have.
        -- Said only for a passenger: the driver's tell is the control stand appearing,
        -- exactly as a car's dashboard is his.
        if e.seat and e.seat > 0 then
            local p = getPlayer()
            if p and HaloTextHelper then
                pcall(function()
                    local s = getText("IGUI_RR_Passenger")
                    if not s or s == "" or s == "IGUI_RR_Passenger" then
                        s = "PASSENGER - you are riding, not driving"
                    end
                    HaloTextHelper.addText(p, s)
                end)
            end
        end
    else
        print("[Railroader] reload: re-seated driver in the cab (was riding at save).")
    end
end

--------------------------------------------------------------------------
-- mountNearest: grab the closest spawned rail entity and take its controls.
-- Does NOT depart -- you drive it (set reverser Forward, notch up).
--   maxDist (tiles, optional): only board if a loco is within this range OF ITS HULL
--     (RR.Body.hullDistance -- 0 while you stand on the body itself), and stay
--     SILENT when nothing is close enough -- lets the E key fall through to vanilla
--     interaction when the player isn't by a loco. K/debug callers pass no maxDist =
--     board the nearest loco anywhere.
-- Returns true if it boarded.
--------------------------------------------------------------------------
-- Distance (tiles) from the player to a loco record's DRAWN HULL. The pose is the one
-- RR_TrainEntity applied this tick (rec.lastPose, calibration included), so the box is
-- where the model is. A record without a pose yet (spawned this frame) falls back to
-- centre distance less the hull half-length -- an under-estimate of the true gap in the
-- worst case (off a corner), never a bigger reach than the ends already have.
local function hullDistTo(p, e)
    if not e.animal then return nil end
    local dx = e.animal:getX() - p:getX()
    local dy = e.animal:getY() - p:getY()
    local size = 0.7
    pcall(function() size = e.animal:getAnimalSize() end)
    if e.lastPose and RR.Body and RR.Body.hullDistance then
        return (RR.Body.hullDistance(e.lastPose, size, p:getX(), p:getY()))
    end
    local d = math.sqrt(dx * dx + dy * dy)
    local half = 0
    if RR.Body and RR.Body.hullExtents then half = RR.Body.hullExtents(size) * 0.5 end
    return math.max(0, d - half)
end

-- nearestBoardable(maxDist): the record whose HULL is closest to the player, plus that
-- distance in tiles -- or nil if there is none (or none within maxDist). Split out of
-- mountNearest so a caller can ASK whether boarding is possible without doing it: the
-- context menu and the controller's on-screen prompt (RR_BoardMenu) have to answer that
-- question every time they are built, and they must answer it with the same measure the
-- E key uses, or the offer and the action would disagree.
-- hullDistOf(p, e): the same measure, for one record -- RR_BoardAction re-asks it every tick.
function Ride.hullDistOf(p, e)
    if not (p and e) then return nil end
    return hullDistTo(p, e)
end

function Ride.nearestBoardable(maxDist)
    local p = getPlayer()
    if not p then return nil end
    local active = RR.TrainEntity and RR.TrainEntity.active or {}
    local best, bestDist
    for _, e in ipairs(active) do
        local d = hullDistTo(p, e)
        if d and (not bestDist or d < bestDist) then best, bestDist = e, d end
    end
    if not best then return nil end
    if maxDist and bestDist > maxDist then return nil end
    return best, bestDist
end

--------------------------------------------------------------------------
-- (AY) THE STEP-OFF STILL IN FLIGHT. See LEAVE_CONFIRM_MS for the defect.
--------------------------------------------------------------------------
-- leaving(): the record this player is still getting OUT of, or nil. Self-expiring, so
-- nothing has to remember to clear it on a path nobody thought of -- a latch nobody lets
-- go of is the failure this register keeps recording.
function Ride.leaving()
    local e = Ride._leaving
    if not e then return nil end
    local t, now = Ride._leftAt, nowMs()
    if t and now and (now - t) > LEAVE_CONFIRM_MS then
        Ride._leaving, Ride._leftAt = nil, nil
        return nil
    end
    return e
end

-- leaveConfirmed(e): the server has said this player is not aboard. Called from
-- RR_MPClient's snapshot handler, which is the only place that fact arrives.
function Ride.leaveConfirmed(e)
    if e ~= nil and Ride._leaving ~= nil and Ride._leaving ~= e then return end
    Ride._leaving, Ride._leftAt = nil, nil
end

-- retryRelease(e): what E does while a step-off is unfinished. The player pressing it
-- again means "let me out", never "let me back in" -- so it re-sends the release and
-- re-arms the stale-packet grace, so the snapshots still naming him driver cannot seat
-- him during the retry. It deliberately does NOT arm `Ride._boardAt`: that lock is about
-- getting ON, and swallowing the next press here would take away the only control the
-- player has over the situation.
function Ride.retryRelease(e)
    if not (e and e.id and RR.MPClient) then return false end
    local p = getPlayer()
    if not p then return false end
    e._dismountAt = nowMs()
    print("[Railroader] still stepping off loco " .. tostring(e.id)
          .. " -- the server has not let go of the seat yet; release re-sent.")
    sendClientCommand(p, "RailroaderMP", "release", { id = e.id })
    return true
end

-- releaseRefused(id): the server said no to the release. This is the one reject with
-- nobody in the seat to hear it -- `Ride.current` is already nil by the time it lands --
-- so it is answered here rather than by the lever roll-back in RR_MPClient.
function Ride.releaseRefused(id)
    local e = Ride.leaving()
    if not e or (id and e.id ~= id) then return false end
    e._dismountAt, Ride._leftAt = nowMs(), nowMs()
    print("[Railroader] the server would not release the seat (she is still rolling on"
          .. " its clock) -- press E again to step off.")
    return true
end

-- leaveGuard(e): true when this record is one we are still getting out of, and the caller
-- must not board it. ONE definition, asked by both doors -- `board`, which every route
-- aboard goes through, and `mountNearest`, which has to ask before the seat menu pops or
-- the player is offered a choice of seats on a locomotive he is trying to leave.
local function leaveGuard(e)
    if not (RR.MPClient and e) then return false end
    if Ride.leaving() ~= e then return false end
    Ride.retryRelease(e)
    return true
end

-- boardingBar(): the boarding bar this player has queued or running, or nil. Checked
-- against the live queue rather than trusted, so a bar the queue dropped without calling
-- stop() cannot leave E swallowed for good.
function Ride.boardingBar()
    local a = Ride._boardBar
    if not a then return nil end
    local p = getPlayer()
    local q = p and ISTimedActionQueue and ISTimedActionQueue.getTimedActionQueue
              and ISTimedActionQueue.getTimedActionQueue(p)
    if q and q.queue then
        for _, x in ipairs(q.queue) do
            if x == a then return a end
        end
    end
    Ride._boardBar = nil
    return nil
end

-- leavingBar(): the same for the way out through a door (RR_LeaveCabAction, W3)
function Ride.leavingBar()
    local a = Ride._leaveBar
    if not a then return nil end
    local p = getPlayer()
    local q = p and ISTimedActionQueue and ISTimedActionQueue.getTimedActionQueue
              and ISTimedActionQueue.getTimedActionQueue(p)
    if q and q.queue then
        for _, x in ipairs(q.queue) do
            if x == a then return a end
        end
    end
    Ride._leaveBar = nil
    return nil
end

-- queueBoardBar(e, role): put RR_BoardAction on the player's queue. False when there is no
-- bar to be had (BOARD_TIME 0, or no timed-action machinery -- the harnesses), and board()
-- then seats at once, exactly as before.
-- wantedDoor(e) -> "F" / "R": the cab door this board goes through (W3) -- RR_LocoWalkClient.boardDoor
-- names it on the record, read for DOOR_WANT_MS (a seat menu may come between) and used once
local function wantedDoor(e)
    local door = nil
    if e._doorWant and e._doorWantAt and nowMs() - e._doorWantAt <= (Ride.DOOR_WANT_MS or 0) then
        door = e._doorWant
    end
    e._doorWant, e._doorWantAt = nil, nil
    return door
end

local function queueBoardBar(e, role)
    local door = wantedDoor(e)
    local t = Ride.BOARD_TIME
    if door then t = Ride.DOOR_BOARD_TIME or t end
    if not (t and t > 0 and RR_BoardAction and ISTimedActionQueue) then return false end
    local p = getPlayer()
    if not p then return false end
    if Ride.boardingBar() then return true end            -- already climbing in
    local a = RR_BoardAction:new(p, e, role, door)
    Ride._boardBar = a
    ISTimedActionQueue.add(a)
    return true
end

-- board(e): take a seat on a SPECIFIC record, by whichever route this build has.
--
-- Split out of mountNearest in M5, because the E key was not the only way in any more and
-- the other two were doing it wrong: RR_BoardMenu's context entry and the controller's
-- interact prompt both called mountRecord DIRECTLY, which on a connected client seats the
-- player locally without ever asking the server -- a seat the server does not know about,
-- with controls that are refused and a body the server keeps pinning wherever it likes.
-- One function now owns "become a passenger of this record", and every caller goes
-- through it, exactly as Ride.control owns the rules for every input device.
-- `role` ("driver" / "passenger" / nil) is multiplayer's only: solo has one seat, so it
-- is ignored on that branch rather than validated -- there is nothing for it to select
-- between, and a rule that only ever has one answer is a rule somebody has to maintain.
function Ride.board(e, role, now)
    if not e then return false end
    -- (AY) A step-off still awaiting the server's word is not an invitation to get back
    -- in. Asked HERE because this function owns "become a passenger of this record", and
    -- the context menu and the pad's interact prompt call it directly.
    if leaveGuard(e) then return true end
    if not now and queueBoardBar(e, role) then return true end   -- the bar; it calls back with now
    if RR.MPClient then
        -- The server owns seats: ask, do not seat. `_boardPending` marks the intent
        -- so RR_MPClient's auto-mount grace -- which suppresses a STALE pre-release
        -- packet that would re-seat a player who has just stepped off -- still lets a
        -- genuine re-board confirmation through. `_boardAt` arms the lock in toggle().
        e._boardPending = true
        Ride._boardAt = nowMs()
        dbg("board requested from the server (%s)", tostring(role or "any seat"))
        -- Task 3.H W7c: through her cab door (RR_BoardAction names it) -- the server seats him at its landing
        local door = e._doorBoarding
        e._doorBoarding = nil
        RR.MPClient.board(e, role, door)
        return true
    end
    Ride.mountRecord(e)
    return true
end

-- switchSeat(e, role): move between the two seats WITHOUT getting off (owner,
-- 2026-08-17; the cab radial's slice, vanilla's IGUI_SwitchSeat one mode along).
--
-- Separate from board() for one reason: board() arms the E lock (BOARD_LOCK_MS, so a
-- double-tap cannot fire two requests while one is in flight) and that lock is about
-- getting ON. A switch that armed it would swallow the next press of E -- the way OUT
-- of the cab -- for a whole second after a click that had nothing to do with it.
-- `_boardPending` is likewise not set: it exists to let a genuine re-board through the
-- stale-packet grace, and this player never left.
--
-- Nothing to do in singleplayer: one seat, and the slice that calls this is not built.
function Ride.switchSeat(e, role)
    if not (e and RR.MPClient and RR.MPClient.board) then return false end
    dbg("seat switch requested from the server (%s)", tostring(role or "?"))
    RR.MPClient.board(e, role)
    return true
end

function Ride.mountNearest(maxDist)
    local best, bestDist = Ride.nearestBoardable()      -- nearest anywhere; range checked below
    if not best then
        if not maxDist then print("[Railroader] no rail entity to mount (press O to spawn one first)") end
        return false
    end
    if maxDist and bestDist > maxDist then
        dbg("loco hull %.2f tiles away (reach %.1f) -- E falls through to vanilla",
            bestDist, maxDist)
        return false   -- loco too far: let E do its vanilla job
    end
    -- (AY) ...and before the seat menu, not after it: a player leaving her must not be
    -- offered a choice of seats.
    if leaveGuard(best) then return true end
    -- ASK WHICH SEAT, when there is more than one to ask about (owner, 2026-08-17).
    -- E used to send an unnamed board request and take the server's default, so the
    -- commonest way into the cab was the one that could not express an intention.
    -- showSeatMenu returns false when there is nothing to choose between -- the
    -- controls already taken, and ALWAYS in singleplayer, where there is one seat --
    -- so solo and the one-seat case board in a single press exactly as before.
    if RR.BoardMenu and RR.BoardMenu.showSeatMenu and RR.BoardMenu.showSeatMenu(best) then
        return true
    end
    return Ride.board(best)
end

--------------------------------------------------------------------------
-- dismount: hand control back to the player. Idle the throttle so the loco can't
-- run away unattended and release the brake the instant you step off -- the brake
-- is only held as part of the "stop a rolling loco, then step off" sequence
-- (requestDismount + onTick), so once the player is off, it comes back off (a
-- parked loco with throttle 0 stays put on its own resistance). The player is set
-- down beside the cab door on the camera-facing side (placePlayerBeside).
--------------------------------------------------------------------------
-- cancelShutdown(e): GETTING OUT IS NOT SHUTTING DOWN (AW, owner 2026-08-29:
-- *"in multiplayer, leaving the locomotive with E shuts her down"*).
--
-- The shutdown is a LATCH held for SHUTDOWN_HOLD (1.4 s), and the commonest way to
-- arm one by accident is the key that arms it: S is how the throttle is closed, and
-- at notch 0 and at rest one more tap of it is the shutdown rather than a ninth
-- notch-down. Press E inside that second and a half and the diesel dies just after
-- the driver is on the ground -- which reads as E having done it.
--
-- Singleplayer got away with it: `dismount` wiped `_stopping` and `updateEngineControls`
-- is not called again without a rider, so the latch simply died. MULTIPLAYER did not,
-- and the reason is the same one this register keeps recording -- the two ends of the
-- wire were not told the same thing. The client wiped its own two latches and sent
-- nothing but `release`; `stop` is a LEVEL, so the last thing the server had heard was
-- `stop = true`, and it counted out the remaining hold over an empty cab.
--
-- So the level is RETRACTED, out loud, and the state is pushed before the seat is given
-- up. The server drops both latches on `release` and again in `updateStart` -- three
-- shots at one rule -- and this is the half that also heals a client talking to a server
-- on an older build, exactly as the `rk` guard of defect (S) does.
--------------------------------------------------------------------------
--
-- ...AND SINCE 2026-09-19 THAT SENTENCE HAS A SECOND HALF: GETTING OUT IS NOT CANCELLING
-- ONE EITHER (owner, in game: *"shut her down, step out while the diesel's stop sound is
-- already playing -- the clip plays to the end, the diesel goes on running and she is not
-- shut down"*).
--
-- (AW) was written while the latch was SILENT, and its reading -- "a latch nobody chose
-- must not outlive the man" -- was right for a latch nobody could perceive. Four days
-- later (AZ) put the 11-second spin-down on at the PRESS and STOPPING on the quadrant,
-- and swallowed the second tap, for one stated reason: *an intention can only be read off
-- a press the player made knowing what the first one did.* He knows now. So a shutdown
-- that has begun is a COMMAND, not a hand on a switch: leaving the cab neither causes one
-- (AW's rule, intact -- E alone never stops her) nor retracts one. The two fixes met here
-- and nobody re-read the first in the light of the second; what the player got was the
-- sound of her dying over an idle that never stopped.
--
--   * on the E press (still aboard, maybe braking)  -> the latch is left alone and counts
--     out where it always did;
--   * on the step-off, SINGLEPLAYER -> it completes on the spot. Nothing ticks
--     updateEngineControls without a rider, and what is left of 1.4 s is not worth a
--     second clock: the spin-down has been playing since the press;
--   * on the step-off, MULTIPLAYER -> the `stop` level is NOT retracted, and the server
--     counts the rest of the hold out over the empty cab (RR_ServerTrain.updateStart).
--
-- The STARTER's latch still goes with the seat, exactly as before: that one really is a
-- hand on a switch, and a roll nobody is there to hear spends charge.
-- Knob: RR.Ride.LEAVE_FINISHES_SHUTDOWN = false restores (AW)'s cancel, live -- and even
-- then the clip is stopped now, which is the half that was a defect under either rule.
--------------------------------------------------------------------------
Ride.LEAVE_FINISHES_SHUTDOWN = true

local function cancelShutdown(e, steppedOff)
    if not e then return end
    local finishing = e._stopping and Ride.LEAVE_FINISHES_SHUTDOWN ~= false
                      and e.engine and e.engine.running
    if finishing then
        if steppedOff and not RR.MPClient then
            Engine.stop(e.engine)
            if RR.Sound and RR.Sound.engineStop then
                pcall(function() RR.Sound.engineStop(e) end)   -- consumes the claim: one clip
            end
            e._stopping, e._shutdownHold = nil, nil
            e._stopTries, e._stopAt = nil, nil
            print("[Railroader] left the cab during a shutdown he started -- it completes:"
                  .. " engine SHUT DOWN.")
        elseif steppedOff then
            print("[Railroader] left the cab during a shutdown he started -- the server"
                  .. " finishes it.")
        end
        -- Multiplayer, or still aboard: the latch stands. `_stopping` stays true, so the
        -- sendControl below states stop = true again -- i.e. nothing new on the wire.
        e._starting, e._startTries = nil, nil
        if RR.MPClient and RR.MPClient.sendControl then
            pcall(RR.MPClient.sendControl, e)
        end
        return
    end
    if e._stopping then
        print("[Railroader] leaving the cab: the shutdown is cancelled -- she stays running.")
    end
    if e._stopping and RR.Sound and RR.Sound.releaseShutdownClaim then
        -- The spin-down started at the latch; she is NOT going to stop, so let go of the
        -- claim -- otherwise the next real shutdown (or a stall) would be the silent one,
        -- which is the very defect the claim was added for.
        pcall(function() RR.Sound.releaseShutdownClaim(e) end)
    end
    e._stopping, e._shutdownHold = nil, nil
    e._stopTries, e._stopAt = nil, nil
    -- The starter goes with it, for the reason the server states in updateStart: a latch
    -- is a hand on a switch and there is about to be no hand. Nothing here spends charge
    -- -- the roll lives in updateEngineControls (solo) and updateStart (server).
    e._starting, e._startTries = nil, nil
    if RR.MPClient and RR.MPClient.sendControl then
        -- Ahead of the `release` packet, so the last control the server holds for this
        -- driver reads `stop = false`. sendControl is state-keyed, so this is one packet
        -- when a latch was up and none at all when it was not.
        pcall(RR.MPClient.sendControl, e)
    end
end

--------------------------------------------------------------------------
-- `skipRelease` is the netcode's: RR_MPClient calls dismount() when the SERVER has
-- already cleared the seat, and telling it again would race a fresh board. Nothing
-- in singleplayer passes it, so every branch below reads exactly as it did.
--
-- `opts.place == false` (2026-10-08, the public API's seat release): do NOT set him down
-- beside the locomotive and do not slam the cab door -- an interior mod is about to put
-- him somewhere else, and his coordinates are its to own. He is only lowered off the cab
-- floor to the level's floor, so the frame between this and the caller's move cannot
-- turn into a fall.
function Ride.dismount(skipRelease, opts)
    local noPlace = opts and opts.place == false
    -- Task 3.H W2: which door he leaves by (the cab radial's "Leave by the front / rear door",
    -- remembered by requestDismount while she brakes to a stand). Nil = RR_LocoWalkClient's default.
    local door = (opts and opts.door) or Ride._leaveDoor
    Ride._leaveDoor = nil
    local e = Ride.current
    local p = getPlayer()
    if p then
        pcall(function() p:setBlockMovement(false) end)
        -- THE LOOK LATCH GOES WITH THE SEAT (defect (AW)'s rule, one lever along).
        -- Nothing in the engine clears isAiming for us while movement is blocked, and
        -- once he is on his feet the input read owns it again -- but the frame he steps
        -- off with the button still down would leave him walking away permanently
        -- aiming, camera panned, weapon up.
        Ride.setLook(p, false)
        -- ...and the seated pose goes with it, or he would walk off sitting.
        if RR.SeatHold and RR.SeatHold.seatAnim then RR.SeatHold.seatAnim(p, false) end
        e._faceA, e._faceT = nil, nil      -- the next ride starts from his boarding facing, not this angle
        pcall(function() p:setCanShout(true) end)          -- restore the vanilla yell
        pcall(function() p:setIsResting(false) end)        -- end the seated rest bonus on step-off
        -- Off the loco = back out in the weather, the same tick (Task 1.P).
        if RR.CabClimate then pcall(function() RR.CabClimate.clearShelter(p) end) end
    end
    -- Task 3.H W4 (owner, 2026-11-02): out through her cab DOOR onto her walkway, NOTHING changes on the
    -- control stand -- she rolls on at the notch, reverser and brake he left, and back in the seat he
    -- drives on from them (RR_LocoWalkClient.keepsControls). Set down BESIDE her (a connected client,
    -- the knob off, an addon's noPlace) the old rule: the throttle idles, the brake comes off.
    local LWC = RR.LocoWalkClient
    local keepControls = (not noPlace) and e ~= nil and LWC ~= nil and LWC.keepsControls ~= nil
                         and LWC.keepsControls(e) == true
    if e and not keepControls then
        e.throttle   = 0         -- no drive force -> parked loco stays put (reverser kept)
        e.brakeInput = 0         -- release the brake as soon as we're off (it only held to stop us)
        e.brakePad = nil         -- ...and with it the pad's brake, which nothing else would clear
    end
    if e then
        e.rider      = false     -- clear persisted seated state (won't re-seat on reload)
        e.licensed   = nil       -- cab empty: re-read the licence for the next driver
        e.pro        = nil       -- ...and with it the profession flag the starter reads
        e._licGate   = nil
        -- (AW) Getting out of the cab is not switching her off -- and since 2026-09-19 it
        -- is not switching a shutdown he STARTED back on either. BEFORE the release
        -- packet below, so whatever the wire says about `stop` it says first.
        cancelShutdown(e, true)
        -- MULTIPLAYER ONLY, and kept in one block so singleplayer step-off is
        -- untouched. Tell the server the seat is free; drop the start/stop latches
        -- so a stale auto-remount cannot replay a held W/S as control commands and
        -- flip the server's engine (each flip played the catch/stop one-shot again --
        -- their "engine-off sound keeps playing after getting off" report); and stamp
        -- the moment, so RR_MPClient can recognise and discard a pre-release snapshot
        -- that would otherwise put the player straight back in the seat.
        if RR.MPClient then
            if e.id and not skipRelease then
                -- Task 3.H W7c: out through her cab DOOR (the walk runs here): the server lets him go at any
                -- speed, leaves the stand alone and opens / shuts that door; he is put on its landing below
                local wd = nil
                if not noPlace and LWC and LWC.walkable and LWC.walkable() then
                    wd = door or e._doorIn or LWC.LEAVE_DEFAULT
                end
                sendClientCommand(getPlayer(), "RailroaderMP", "release", { id = e.id, door = wd })
            end
            e._starting,   e._stopping  = nil, nil
            e._startTries, e._stopTries = nil, nil
            e._startWaitAt, e._stopAt   = nil, nil     -- (BH) the two give-up clocks
            e._boardPending = nil
            e._dismountAt = nowMs()
            e._leaveWaitAt = nil
            -- (AY) The step-off is not over until the server says the seat is free.
            -- `skipRelease` is the netcode's own call, made BECAUSE the server has
            -- already cleared it -- there is nothing left to wait for on that path.
            if not skipRelease then
                Ride._leaving, Ride._leftAt = e, nowMs()
            end
        end
        if e.animal then
            pcall(function() e.animal:setCollidable(true) end)
        end
    end
    -- Clear the seat BEFORE repositioning so onTick stops re-pinning the player onto
    -- the loco, then step them off to the side (uses e.lastPose, still valid here).
    Ride.pendingDismount = false
    Ride._boardAt = nil
    Ride.current = nil
    if e and noPlace then
        if p and RR.SeatHold then RR.SeatHold.ground(p) end
    elseif e then
        -- W2 (owner, 2026-11-01): out through a cab DOOR, onto that door's landing on her walkway --
        -- where this process runs the walk and she stands. Otherwise (a connected client until W7, a
        -- step-off at speed) beside her as before.
        local W = RR.LocoWalkClient
        if not (W and W.leaveBy and W.leaveBy(e, door)) then
            placePlayerBeside(e)
            if keepControls then e.throttle, e.brakeInput, e.brakePad = 0, 0, nil end   -- not on her after all
        end
        -- The cab door shuts behind him -- after the body is set down beside her, so the
        -- sound comes from where he now stands. Quiet when he left through one of her cab doors by
        -- RR_LeaveCabAction (W3): that door shuts with its own sound at the doorway.
        if not (opts and opts.quiet) then Ride.doorSound(p, Ride.LEAVE_DOOR_SOUND) end
    end
    print("[Railroader] " .. (noPlace and "left the seat (not placed: an addon moves him)."
                              or "stepped off beside the loco.")
          .. (skipRelease and " [auto: server seat cleared]" or ""))
end

--------------------------------------------------------------------------
-- requestDismount: the E key while seated. Stopped -> step off now. Rolling ->
-- cut throttle + full brake and defer the step-off to onTick, which fires it the
-- moment the loco falls under DISMOUNT_SPEED. Mirrors leaving a moving car.
--------------------------------------------------------------------------
function Ride.requestDismount(door)
    local e = Ride.current
    if not e then return end
    Ride._leaveDoor = door       -- W2: the door he chose (nil = the default); dismount() reads it
    -- (AW) The E press lets go of the STARTER at once, not only the step-off that follows
    -- it. A shutdown already begun is left to count out (2026-09-19, see cancelShutdown):
    -- he is still aboard, so updateEngineControls is still ticking it.
    cancelShutdown(e, false)
    local speed = math.abs((e.drive and e.drive.v) or 0)
    -- Task 3.H W4 (owner, 2026-11-02): where he walks on a moving loco he leaves by the door at ANY speed
    -- and nothing on the stand changes -- no courtesy stop (that is for a seat set down beside her)
    local LWC = RR.LocoWalkClient
    if LWC and LWC.walksMoving and LWC.walksMoving() then
        if not Ride.leaveByDoor(e, door) then Ride.dismount() end
        return
    end
    -- M5: on a connected client the SERVER decides whether the seat may be released, and
    -- its threshold is tighter than ours (RR_ServerTrain's STOPPED_SPEED 0.05 against this
    -- file's 0.15). In the band between them the client used to unseat locally and have the
    -- release refused -- leaving the player standing beside a locomotive the server still
    -- believed he was driving until RR_MPClient's 2 s dismount grace lapsed and re-seated
    -- him. Ask for the server's number when there is a server; the brake is already full on
    -- either way, so all this costs is a fraction of a second more of braking.
    if speed > dismountGate() then
        e.throttle = 0
        e.brakeInput = 1
        Ride.pendingDismount = true
        print("[Railroader] E: braking to a stop, then stepping off...")
    else
        if not Ride.leaveByDoor(e, door) then Ride.dismount() end
    end
end

--------------------------------------------------------------------------
-- leaveByDoor(e, door) -> true when the way out is the door bar (Task 3.H W3): the door opens, a
-- short bar while he is still seated, he stands on that door's landing, it shuts (RR_LeaveCabAction).
-- Only where the walk runs (singleplayer) and she stands; false = the caller steps him off at once.
-- dismount() reads Ride._leaveDoor, so the door is handed to the bar and cleared here.
--------------------------------------------------------------------------
function Ride.leaveByDoor(e, door)
    local W = RR.LocoWalkClient
    if not (e and W and W.walkable and W.walkable()) then return false end
    local t = Ride.DOOR_LEAVE_TIME
    if not (t and t > 0 and RR_LeaveCabAction and ISTimedActionQueue) then return false end
    if W.standing and not W.standing(e) and not (W.walksMoving and W.walksMoving()) then return false end
    local p = getPlayer()
    if not p then return false end
    door = door or Ride._leaveDoor or e._doorIn or W.LEAVE_DEFAULT
    if Ride.leavingBar() then return true end               -- already on the way out
    -- Task 3.H W5 (owner, 2026-11-02): a zombie STANDING in that doorway (or on its landing; a lying one he
    -- steps over) -- he forces his way out: the longer bar, the zombies there knocked down at its end
    -- (RR_LeaveCabAction `force`). With DOOR_FORCE_TIME 0 he stays seated and is told (the first W5 rule).
    local force = RR.LocoBoarders and RR.LocoBoarders.doorBlocked and RR.LocoBoarders.doorBlocked(e, door)
    if force and not ((Ride.DOOR_FORCE_TIME or 0) > 0) then
        Ride._leaveDoor = nil
        local s = getText and getText("IGUI_RR_LocoDoorBlocked") or nil
        if not s or s == "" or s == "IGUI_RR_LocoDoorBlocked" then s = "A zombie is in that doorway" end
        if HaloTextHelper and HaloTextHelper.addBadText then pcall(HaloTextHelper.addBadText, p, s) end
        print("[Railroader] leaving by door " .. tostring(door) .. " refused: a zombie is in that doorway")
        return true
    end
    Ride._leaveDoor = nil
    local a = RR_LeaveCabAction:new(p, e, door, force and true or nil)
    Ride._leaveBar = a
    ISTimedActionQueue.add(a)
    if force then
        local s = getText and getText("IGUI_RR_LocoForceOut") or nil
        if not s or s == "" or s == "IGUI_RR_LocoForceOut" then s = "Forcing your way past the zombies" end
        if HaloTextHelper and HaloTextHelper.addBadText then pcall(HaloTextHelper.addBadText, p, s) end
        print("[Railroader] forcing a way out of the cab by door " .. tostring(door) .. " (a zombie in the doorway)")
    else
        print("[Railroader] leaving the cab by door " .. tostring(door))
    end
    return true
end

--------------------------------------------------------------------------
-- toggle: the E key. On foot near a loco -> board; seated -> leave.
--------------------------------------------------------------------------
function Ride.toggle()
    -- Board lock (see BOARD_LOCK_MS). Never armed in singleplayer.
    local now = nowMs()
    if Ride._boardAt and now and (now - Ride._boardAt) < BOARD_LOCK_MS then
        -- SAID OUT LOUD, not through dbg() (2026-09-02). The swallow is correct and it
        -- is short -- at most BOARD_LOCK_MS, and a second press cannot extend it because
        -- this branch returns above mountNearest, which is the only thing that arms the
        -- stamp. But to the player it is indistinguishable from a dead key, and three
        -- separate reports of "E does nothing" have now cost days between them with
        -- nothing in any console.txt to tell a swallowed press from a broken one. A
        -- press is human-rate, so this cannot become a wall; it prints at most once per
        -- board request, and it names the wait rather than the key.
        print(string.format(
            "[Railroader] E: waiting for the server to seat you (%d ms of %d) -- "
            .. "press it again in a moment.",
            now - Ride._boardAt, BOARD_LOCK_MS))
        return
    end
    if Ride.current then
        -- W2 (owner, 2026-11-01): E in the seat still gets him out -- but by a DOOR he chooses: where
        -- the walk runs it opens the radial with the two doors (RR_CabMenu.showLeave). A press while
        -- that radial is open closes it (V's own toggle). Elsewhere (a connected client) as before.
        local W, CM = RR.LocoWalkClient, RR.CabMenu
        if W and W.walkable and W.walkable() and CM and CM.showLeave then
            CM.showLeave(Ride.current)
            return
        end
        Ride.requestDismount()
    elseif Ride.boardingBar() then
        -- Already climbing in: as in a car, E is ignored while entering.
        return
    elseif RR.CarInteriorClient and RR.CarInteriorClient.onE and RR.CarInteriorClient.onE() then
        -- A car's doorway (climb in / climb down), or he is standing in a car: that press was
        -- the car's (RR_CarInteriorClient). Asked before the cab, whose reach is 2 tiles off
        -- HER hull -- a car's doorway is mid-car, never within that of her cab door.
        return
    elseif RR.LocoWalkClient and RR.LocoWalkClient.walkable and RR.LocoWalkClient.walkable() then
        -- Task 3.H W2 (owner, 2026-11-01): THE ONLY WAY INTO HER CAB IS A DOOR. Up a corner ladder,
        -- along the walkway, E at a door on its landing = seated (RR_LocoWalkClient.onE). E on the
        -- ground beside her hull does nothing any more -- the MOUNT_REACH boarding is gone here.
        -- A player used to E from the ground (every build before W2) is TOLD the new way, once in a
        -- while, instead of meeting a key that went dead (RR_LocoWalkClient.hintGround).
        if not RR.LocoWalkClient.onE() and RR.LocoWalkClient.hintGround then
            RR.LocoWalkClient.hintGround(Ride.nearestBoardable(MOUNT_REACH))
        end
    else
        -- A connected client: walking on her is W7, so the old boarding from the ground stays.
        Ride.mountNearest(MOUNT_REACH)
    end
end

--------------------------------------------------------------------------
-- Reverser cycle F(+1) -> N(0) -> R(-1) -> F. Gated to a near-standstill.
--------------------------------------------------------------------------
local function cycleReverser(e)
    local speed = math.abs((e.drive and e.drive.v) or 0)
    if speed > REVERSE_GATE then
        print("[Railroader] stop before changing the reverser (still rolling).")
        return
    end
    -- The order itself is a RULE, so it lives in the pure module where it can be
    -- tested: N -> F -> R -> N, and see Drive.nextReverser for why it is not the
    -- lever's own sweep. The panel keeps the real F - N - R legend order.
    local r = Drive.nextReverser(e.reverser)
    e.reverser = r
    print("[Railroader] reverser -> " .. (Drive and Drive.reverserLabel(r) or tostring(r)))
end

--------------------------------------------------------------------------
-- Look-at-cursor while seated. Hold the look button (default RMB, matching vanilla
-- free-look) to turn the driver's facing -- and with it the VISION CONE, which reads
-- the AnimationPlayer angle = getLookAngleRadians() -- toward the mouse cursor. Our
-- setBlockMovement(true) otherwise disables this (the engine skips input-driven turning
-- while movement is blocked -- IsoPlayer.java:6310), so we drive the facing ourselves.
-- Released -> face along the rails (travel direction). Set LOOK_HOLD_LMB=true for LMB.
--------------------------------------------------------------------------
local LOOK_HOLD_LMB = false  -- false = hold Right Mouse to look at the cursor (matches vanilla free-look); true = Left Mouse
local LOOK_MIN_DIST = 0.25   -- tiles: ignore a cursor sitting on the seat (avoids jittery facing)

--------------------------------------------------------------------------
-- ...AND THE CAMERA GOES WITH HIM (owner, 2026-09-10). Holding the look button turned
-- the driver's FACING and his vision cone from the day the seat existed, and did not
-- move the CAMERA -- so "look down the line" showed him the same fifteen tiles it
-- always had. On foot and in a car that same button pans the view toward the cursor,
-- and the mod's whole contract is that a locomotive obeys the idioms a player already
-- knows.
--
-- ALL FOUR DOORS TO THAT PAN WERE SHUT, AND TWO OF THEM BY OUR OWN setBlockMovement.
-- PlayerCamera.update (PlayerCamera.java:126-235) has exactly four branches that write
-- rightClickTarget, in this order:
--   1. getOptionPanCameraWhileDriving && vehicle != null && > 1 km/h -- the car's
--      automatic look-ahead. `vehicle` is getVehicle(), nil for an IsoAnimal.
--   2. the joypad branch, which wants isAiming() or isLookingWhileInVehicle().
--   3. the PanCamera key -- guarded by `!player.isBlockMovement()`, i.e. by us.
--   4. getOptionPanCameraWhileAiming && player.isAiming() -- the mouse one, ours to
--      reach, and the only one that is not about a vehicle.
-- And isAiming() was false for ever, because the whole input read in IsoPlayer.update
-- sits under `if (!this.isBlockMovement() && !this.isNpc())` (:2334) -- the same wall
-- that once ate the facing and made lookFacing necessary in the first place.
--
-- SO WE SET THE FLAG AND THE ENGINE DOES THE REST. setIsAiming is a bare field write
-- (IsoGameCharacter:13745 -- `this.isAiming = isAiming;` and nothing else) that vanilla
-- Lua itself makes (FishingStates.lua:134). Branch 4 then pans with vanilla's own
-- numbers -- the same dead zone, the same x7, the same easing as on foot -- and it
-- honours the player's OWN "pan camera while aiming" option, which is why this is a
-- vanilla behaviour switched on rather than a camera of ours.
--
-- WHAT ELSE READS THE FLAG, checked rather than hoped: the vision cone does NOT
-- (LightingJNI.calculateVisionCone:490 never mentions aiming, and all three places
-- VisibilityPolygon2 reads it are behind `vehicle != null`); the inventory panel keeps
-- a collapsed panel collapsed while it is held (ISInventoryPage:1178, exactly as on
-- foot); and a driver holding a READY firearm will raise it (IsoPlayer:7220), which is
-- what a car's occupant does too.
--
-- WHAT THIS DOES NOT BUY, so nobody looks for it: branch 1, the car's automatic
-- look-ahead at speed. It wants a BaseVehicle, PlayerCamera is not exposed to Lua
-- (LuaManager.Exposer lists IsoCamera and not it, and Kahlua cannot index a class it
-- was never handed -- defect (BE)), and there is no third way in. A locomotive's driver
-- looks ahead by holding the button, like a man on foot.
--
-- THE FLAG IS A LATCH AND LATCHES HAVE TO BE LET GO OF (defect (AW), and (AZ) next to
-- it): nothing in the engine will clear this one for us, because the code that would
-- have is the code blockMovement skips. So it is written EVERY frame from pinRider --
-- not on the edge, because vanilla's own nullifyAiming() can clear it from under us
-- when a timed action starts, and an edge-triggered writer would then never re-assert
-- (which is defect (BF) in one field) -- and it is written FALSE by dismount, on every
-- way out of the seat.
--------------------------------------------------------------------------
Ride.FREE_LOOK_CAMERA = true   -- live: false = the 2.1 behaviour (facing only, no pan)

--------------------------------------------------------------------------
-- lookHeld: is the driver asking to look around THIS frame? One definition, because
-- two things read it -- which way he faces, and whether the camera pans.
--------------------------------------------------------------------------
local function lookHeld(e)
    -- The cab radial menu (RR_CabMenu, V) is picked with the mouse: while it is up, a
    -- held button is aiming at a SLICE, not at the world, so the driver must not swing
    -- around with it -- nor may the camera walk off the locomotive he is choosing from.
    if RR.CabMenu and RR.CabMenu.radialVisible() then return false end
    -- Asleep is not looking. The engine returns out of IsoPlayer.update long before any
    -- of this (:2292) so it could not matter today, but a sleeper who woke up aiming
    -- because a mouse button happened to be down would be this file's own latch bug.
    if RR.Sleep and RR.Sleep.isAsleep() then return false end
    -- THE RIGHT STICK LOOKS TOO (owner, 2026-09-22): a pad has no cursor, so its look is
    -- the stick itself, and while it is out he is "looking" exactly as with the mouse --
    -- which is what hands the engine isAiming, the one thing its joypad camera branch
    -- needs besides RB to pan (RR_JoyMap's header). Stick first: a centred stick is nil
    -- and costs one call.
    if RR.RideJoypad and RR.RideJoypad.lookDir and RR.RideJoypad.lookDir() then return true end
    local holding = false
    pcall(function()
        if LOOK_HOLD_LMB then holding = Mouse.isLeftDown() else holding = Mouse.isRightDown() end
    end)
    return holding == true
end

--------------------------------------------------------------------------
-- setLook: hand the engine the one flag branch 4 of the camera is waiting for. Written
-- every frame while seated (see above), never allocating a closure to do it.
--------------------------------------------------------------------------
Ride.looking = false
function Ride.setLook(p, on)
    if not p then return false end
    if Ride.FREE_LOOK_CAMERA == false then on = false end
    on = (on == true)
    pcall(p.setIsAiming, p, on)
    Ride.looking = on
    return on
end

--------------------------------------------------------------------------
-- lookFacing: the unit facing the seated driver should use THIS frame. While the
-- look button is held, points from the seat toward the world tile under the cursor
-- (screenToIso at the player's Z -- the vanilla mouse->world pattern, DiggingUtil.lua);
-- otherwise (and on any failure/degenerate vector) falls back to the travel heading.
--------------------------------------------------------------------------
-- THE TURN IS NOT A SNAP (owner, 2026-11-02): throwing the reverser turned the driver 180 degrees in
-- one frame. The facing we write is rate-limited toward the wanted one at FACE_TURN_DEG_S (a half
-- turn in 0.3 s), on the REAL clock (a client timer is never a count of OnTicks -- (BH)). While the
-- look button is held the gaze follows the cursor at once (a lagging free look reads as input lag);
-- letting go turns him back smoothly. A node's 45-degree corner turns the pose at ~300 deg/s at line
-- speed, inside the limit. Knob: FACE_TURN_DEG_S = 0 = the old snap. e._faceA = the angle written.
Ride.FACE_TURN_DEG_S = 600
function Ride.smoothFacing(e, fx, fy, looking)
    if not (e and fx and fy) or (fx == 0 and fy == 0) then return fx, fy end
    local want = rideAtan2(fy, fx)
    local now = getTimestampMs and getTimestampMs() or 0
    local dt = e._faceT and (now - e._faceT) / 1000 or 0
    if dt > 0.1 then dt = 0.1 end
    e._faceT = now
    local rate = looking and 0 or Ride.FACE_TURN_DEG_S
    local a = want
    if Drive and Drive.turnFacing then
        local pref = Drive.seatSwivel and select(2, Drive.seatSwivel(e._faceSign)) or nil
        a = Drive.turnFacing(e._faceA, want, dt, rate, pref)
    end
    e._faceA = a
    return math.cos(a), math.sin(a)
end

local function lookFacing(p, e, pose)
    local holding = lookHeld(e)
    if holding and RR.RideJoypad and RR.RideJoypad.lookDir then
        local sx, sy = RR.RideJoypad.lookDir()
        if sx then return sx, sy end          -- the stick is out: it wins over the mouse
    end
    if holding then
        local dx, dy
        local ok = pcall(function()
            local idx = p:getIndex()
            local mx = screenToIsoX(idx, getMouseX(), getMouseY(), p:getZ())
            local my = screenToIsoY(idx, getMouseX(), getMouseY(), p:getZ())
            dx, dy = mx - p:getX(), my - p:getY()
        end)
        if ok and dx then
            local len = math.sqrt(dx * dx + dy * dy)
            if len > LOOK_MIN_DIST then return dx / len, dy / len end
        end
    end
    return travelFacing(e, pose)
end

--------------------------------------------------------------------------
-- pinRider: snap the seated player onto the entity's current pose (+ re-assert the
-- movement/shout locks). Called from RR_TrainEntity.onTick THIS frame, right after
-- the loco pose is computed -- NOT from Ride.onTick. Reason: the camera tracks the
-- player's instantaneous getX() (IsoCamera), and the loco body also renders at its
-- instantaneous getX(); if we pinned the player in a separate OnTick handler that
-- runs BEFORE the loco advances (alphabetical load: RR_Ride < RR_TrainEntity), the
-- camera sat one frame behind the loco. That gap = v*dt, and since dt jitters frame
-- to frame, the loco visibly shuddered along the travel axis -- worse at speed
-- (bigger v*dt) and when zoomed out (lower/noisier FPS, small loco vs lots of
-- ground). Pinning after the pose in the same frame makes camera == loco == same
-- pose, so the loco is rock-steady relative to the camera.
--------------------------------------------------------------------------
function Ride.pinRider(e)
    local p = getPlayer()
    if not p or not e or not e.animal then return end
    -- Prefer the pose that was actually DRAWN this frame: on a client RR_MPClient
    -- interpolates the server snapshot and writes rec.renderPose per rendered frame,
    -- and pinning to the last tick's logic pose instead would leave the camera a
    -- frame behind the body it is riding. Never set in singleplayer, where lastPose
    -- IS the drawn pose (RR_TrainEntity applies it in the same tick), so this reads
    -- exactly as `e.lastPose` did.
    local pose = e.renderPose or e.lastPose
    if pose then
        local sx, sy, sz = seatWorld(e, pose)
        p:setX(sx); p:setY(sy); p:setZ(sz)
        -- ...and keep him THERE: sz is the cab floor, and updateFalling integrates gravity
        -- on every update. The hold stamps lastZ/llz and zeroes the fall state after this
        -- frame's fall, so the next one starts from rest (RR_SeatHold's header).
        if RR.SeatHold then RR.SeatHold.hold(p, sz) end
        -- Facing = cursor while the look button is held, else the travel heading.
        -- setTargetAndCurrentDirection snaps the model's AnimationPlayer angle directly
        -- (reliable for a manually-positioned / movement-blocked character -- plain
        -- setForwardDirection only sets the vector and its sync is gated while blocked;
        -- see ENGINE_NOTES). Fall back to setForwardDirection if unavailable.
        --
        -- M4: RailroaderMP replaces this pair with a bare setForwardDirection, on the
        -- grounds that one must not "force an AnimationPlayer transition on a
        -- movement-blocked player -- B42's player animset has no turning180 state in
        -- this path". SETTLED, NOT TAKEN (owner, 2026-08-15), and the decompile says
        -- their reason is backwards rather than merely unproven:
        --
        --   * THE TWO ARE NOT ALTERNATIVES. setTargetAndCurrentDirection
        --     (IsoGameCharacter:2957) *calls* setForwardDirection and then adds one
        --     guarded line. Theirs is a strict SUBSET of ours, so it cannot be the
        --     safer of the two.
        --   * THE LINE IT ADDS IS THE ONE THAT AVOIDS A TURN. AnimationPlayer
        --     .setTargetAndCurrentDirection (:727) is four assignments -- set the
        --     target angle, setAngleToTarget() so current becomes target immediately,
        --     and targetTwistAngle = 0. No state machine, nothing that can throw.
        --     The twist machinery they are worried about lives in the OTHER call,
        --     setTargetDirection (:713), which computes targetTwistAngle/excessTwist
        --     and is what the character update path feeds from forwardDirection. A
        --     bare setForwardDirection hands the facing to exactly that path.
        --     (`turning180` does not occur in AnimationPlayer at all.)
        --   * The pcall is still right: setForwardDirection THROWS
        --     IllegalStateException on a zero-length vector (:2970), for both forms.
        --
        -- The same question on the invisible collider segment (M1) is settled the
        -- other way round -- left as it is, because there the extra line snaps an
        -- angle on a body that is never drawn, and in solo we spawn no segments at
        -- all (Collider.useSegments = false). See docs/MP_MERGE_LOG.md (M4).
        local fx, fy = lookFacing(p, e, pose)
        fx, fy = Ride.smoothFacing(e, fx, fy, lookHeld(e))
        local ok = pcall(function() p:setTargetAndCurrentDirection(fx, fy) end)
        if not ok then pcall(function() p:setForwardDirection(fx, fy) end) end
    end
    -- ...and the camera goes the same way, through vanilla's own aiming pan. Written
    -- every frame, and written by the SAME test that turned him, so the view and the
    -- man can never disagree about whether he is looking.
    Ride.setLook(p, lookHeld(e))
    -- The seated pose (spike C, RR_SeatHold.seatAnim): every frame, like the look latch, so
    -- whatever clears an anim variable cannot stand him up for good.
    if RR.SeatHold and RR.SeatHold.cabPose then
        RR.SeatHold.cabPose(p, e.seat)      -- seated on a chair, or standing lifted onto her floor
    elseif RR.SeatHold and RR.SeatHold.seatAnim then
        RR.SeatHold.seatAnim(p, not RR.SeatHold.onChair or RR.SeatHold.onChair(e.seat))
    end
    pcall(function() p:setBlockMovement(true) end)   -- re-assert; some systems clear it
    pcall(function() p:setCanShout(false) end)       -- keep the yell muted while seated (Q=horn)
    pcall(function() p:setIsResting(true) end)       -- re-assert seated rest bonus (resetResting() can clear it)
    -- Re-assert the shelter marker too (Task 1.P): setBed is a bare field write, so
    -- re-stating it every tick is cheaper than reading it back, and it means nothing
    -- else that touches the bed field can quietly put the driver back out in the rain.
    if RR.CabClimate then pcall(function() RR.CabClimate.assertShelter(p) end) end
    -- ...and charge a claustrophobic driver for the steel box he is sitting in, exactly
    -- as vanilla charges him for a car (RR_CabClimate channel 3). Per frame on purpose:
    -- vanilla's dose is scaled by getThirtyFPSMultiplier(), not by game seconds. Guarded
    -- with pcall(f, arg) rather than pcall(function() ... end): passing the function by
    -- reference allocates nothing, which is what the v1.0.1 rule about per-frame closures
    -- was really about -- the closure was the cost, not the pcall.
    if RR.CabClimate and RR.CabClimate.claustro then pcall(RR.CabClimate.claustro, p) end
end

--------------------------------------------------------------------------
-- The second half of the seat hold, for the LOCAL player only. OnPlayerUpdate fires from
-- IsoPlayer.updateInternal2 (:2259), and IsoPlayer.updateInternal1 calls that BEFORE
-- super.update() -- where updateFalling runs (IsoGameCharacter:8942) -- so this is the one
-- place that can act ahead of the fall step itself.
--
-- It SWITCHES GRAVITY OFF for this update (RR_SeatHold.suspend: the climbing flag), because
-- in singleplayer a fast-forward frame is a whole fall long -- 0.67 s of it at x40, ~2 s
-- asleep -- and the owner heard him falling on every one (2026-09-15). onTickRelease puts
-- it back before the render, which reads the same flag for cutaways. Named functions, no
-- closure (v1.0.1).
--------------------------------------------------------------------------
function Ride.onPlayerUpdate(p)
    if not RR.SeatHold then return end
    if p ~= getPlayer() then return end
    -- out of the seat: never drawn sitting (RR_SeatHold.unseatStray, owner 2026-11-02)
    if not Ride.current then
        if RR.SeatHold.unseatStray then RR.SeatHold.unseatStray(p) end
        return
    end
    RR.SeatHold.hold(p, nil)
    RR.SeatHold.suspend(p)
end
if Events and Events.OnPlayerUpdate then Events.OnPlayerUpdate.Add(Ride.onPlayerUpdate) end

-- Unconditional on purpose: a flag set this update must come off before the render even if
-- the rider stepped off, the loco record went away, or pinRider never ran this tick. OnTick
-- fires after IsoWorld.update and before the render, whatever order its handlers run in.
function Ride.onTickRelease()
    if RR.SeatHold then RR.SeatHold.release() end
end
if Events and Events.OnTick then Events.OnTick.Add(Ride.onTickRelease) end

--------------------------------------------------------------------------
-- The overloaded rider (RR_CabLoad): vanilla charges a car's occupant DISCOMFORT for a heavy
-- load and spares him the pedestrian's health damage; both rules are spelled getVehicle(), so
-- ours got neither. This process answers "is he seated" and ticks the discomfort half ONCE per
-- engine frame -- its own OnTick handler and not pinRider, because the correction is computed
-- from the stat as we left it one frame ago and a second call in a frame would apply it twice.
-- NOT on a connected client: BodyDamage.Update returns at once there (BodyDamage:2120), the
-- SERVER runs it, and RR_ServerTrain does this work for its own copy of the player.
--------------------------------------------------------------------------
function Ride.seatedInCab(chr)
    return Ride.current ~= nil and chr ~= nil and chr == getPlayer()
end
if RR.CabLoad then RR.CabLoad.bindSeated(Ride.seatedInCab) end

function Ride.onTickCabLoad()
    local L = RR.CabLoad
    if not L or (isClient and isClient()) then return end
    L.beginFrame()
    if not Ride.current then return end
    local p = getPlayer()
    if p then L.tick(p) end
end
if Events and Events.OnTick then Events.OnTick.Add(Ride.onTickCabLoad) end

--------------------------------------------------------------------------
-- Seconds this tick (frame-rate independent), mirroring RR_TrainEntity's motion
-- step so the prime/crank/shutdown HOLD timers advance at the same real rate as the
-- physics -- capped (Drive.dtSim), because these are HELD-KEY timers: one 0.7 s
-- fast-forward tick must not swallow a whole 1.6 s crank.
--------------------------------------------------------------------------
local function dtNow()
    local mult = 0.8
    if getGameTime then pcall(function() mult = getGameTime():getMultiplier() end) end
    if Drive and Drive.dtSim then return Drive.dtSim(mult) end
    return mult / ((Drive and Drive.C and Drive.C.DT_PER_MULT) or 48)
end

--------------------------------------------------------------------------
-- FAST-FORWARD INTERLOCK -- the same contract vanilla gives a car driver.
--
-- PZ does not grey out the speed buttons when you get in a car: it lets you press
-- them and then snaps the speed back to 1 from the vehicle's own controller, every
-- frame the driver applies gas / reverse / brake (CarController.java:258 ->
-- UIManager.speedControls.SetCurrentGameSpeed(1); SetCurrentGameSpeed also resets
-- the GameTime multiplier). Parked with your hands off the controls, fast-forward
-- works fine -- that is how you wait in a car.
--
-- None of that machinery reaches us: our loco is an IsoAnimal, there is no
-- CarController, and a seated rider has setBlockMovement(true) so IsoPlayer's own
-- isJustMoved() kick-back never fires either. So we reproduce the rule here: rolling,
-- or a hand on the throttle / brake / starter (Drive.needsRealtime) => back to 1x.
-- Parked and idle => fast-forward from the cab stays legal.
--
-- getGameSpeed()/setGameSpeed() are the vanilla Lua globals (LuaManager -> SpeedControls);
-- in MP getCurrentGameSpeed() hard-returns 1, so this is a no-op there.
--------------------------------------------------------------------------
-- sayKey / sayDefault (Task 3.H W4): the man standing on her walkway is told in his own words, not "while
-- driving" -- RR_LocoWalkClient calls this through Ride.holdRealtime while she moves under him.
local function holdRealtime(e, sayKey, sayDefault)
    local eng = e.engine
    -- Phase-driven, not key-driven -- which is what lets the start sequence run on
    -- its own after a tap of W. `warmup` counts too: it is a 4 s timer, and letting
    -- x40 skip it would hand the player a free instant start.
    -- `not eng.running` first: once the diesel is alive there is no starter to hold, so
    -- no start-sequence timer may pin a parked, idling loco to 1x. (It did: tryStart
    -- consumed the crank timer but left primeTime standing, and this test read that as
    -- a hand on the starter forever after the first successful start.)
    local cranking = (eng ~= nil) and (not eng.running)
                     and (eng.phase == "priming" or eng.phase == "cranking"
                          or (eng.crankTime or 0) > 0 or (eng.primeTime or 0) > 0)
    -- Warm-up is the one RUNNING phase that still blocks it: a 4 s timer x40 would hand
    -- the player a free instant start.
    if eng ~= nil and eng.phase == "warmup" then cranking = true end
    local controls = { throttle = e.throttle, brakeInput = e.brakeInput, cranking = cranking }
    if not Drive.needsRealtime(e.drive, controls) then return end

    -- No de-dupe flag needed: we snap the speed to 1 on the very tick it goes up, so
    -- the >1 test is naturally edge-triggered -- it can only be true again if the
    -- player pressed a speed key again, which deserves the message again.
    pcall(function()
        if getGameSpeed and getGameSpeed() > 1 then
            setGameSpeed(1)                      -- also resets the GameTime multiplier
            sayBad(sayKey or "IGUI_RR_NoFastForward", sayDefault or "You can't fast-forward while driving")
            -- Say WHICH control is holding it. A parked, idle-looking cab that still
            -- refuses to fast-forward is indistinguishable from a broken interlock (it
            -- happened in the 20:12 field log: ~20 refusals at speed 0.0 / notch 0),
            -- and only the four inputs below can be responsible.
            local why = {}
            local v = math.abs((e.drive and e.drive.v) or 0)
            if v > (Drive.C.V_IDLE or 0.05) then why[#why + 1] = string.format("rolling (%.3f m/s)", v) end
            if (e.throttle or 0) ~= 0   then why[#why + 1] = "throttle at notch " .. tostring(e.throttle) end
            if (e.brakeInput or 0) ~= 0 then why[#why + 1] = "brake applied (Space held)" end
            if cranking                 then why[#why + 1] = "start sequence running (" .. tostring(eng and eng.phase) .. ")" end
            print("[Railroader] fast-forward cancelled -- " .. table.concat(why, " + ")
                  .. ". Stop the loco and let go of the controls to skip time from the cab.")
        end
    end)
end
Ride.holdRealtime = holdRealtime

--------------------------------------------------------------------------
-- Engine start/stop controls for the seated driver (engine-start mechanic):
--   * Engine OFF: HOLD W to crank. Gated by reverser-in-Neutral + a live battery;
--     after CRANK_TIME of continuous cranking a catch is rolled against
--     Engine.startChance (battery/cold/condition/fuel quality). Success -> warm-up; failure
--     -> keep cranking (battery keeps draining -> eventually a flat "click"). No
--     fuel = it cranks but never fires.
--   * Engine RUNNING: HOLD S with the throttle at idle (notch 0) to shut down.
-- Both are POLLED (isKeyDown) like the air brake -- OnKey* events only fire on edges.
-- Console hints are de-duped via e._crankGate so a held key doesn't spam the log.
--------------------------------------------------------------------------
--------------------------------------------------------------------------
-- attemptLine(e, f, roll, res): ONE line per press of the starter, printed whatever
-- the outcome -- the roll, the chance it was measured against, and the five factors
-- behind that chance.
--
-- WHY (2026-08-10, owner's report): a day-0 locomotive on a full battery missed ten
-- times running and flattened her bank, and the log said only "engine didn't catch"
-- ten times. Deciding whether an input was zero or the dice were merely cruel took a
-- hex dump of the save file to recover battery/condition/fuelQuality after the fact.
-- The odds turned out to be ~1 in 18000 -- but nothing in the log could have said so,
-- and the same silence would have hidden a real zero just as well. So the terms are
-- printed at the moment they are used. It costs one string per press of W.
--
-- `f` is RR_Engine's own breakdown (Engine.startFactors), so the numbers here cannot
-- drift from the ones the model rolled against.
--------------------------------------------------------------------------
local function attemptLine(e, f, roll, res)
    -- The sentence itself is Engine.attemptLine (2026-08-19), because the SERVER has
    -- to print the same one: in multiplayer the roll is resolved there and the driver
    -- reads the result on his own machine, so one wording lives in the model and both
    -- adapters call it. This wrapper is only "which attempt was that".
    return Engine.attemptLine(e._startTries or 1, f, roll, res)
end

--------------------------------------------------------------------------
-- startOutcome(e, res, n): WHAT ONE PRESS OF THE STARTER SOUNDS AND LOOKS LIKE.
--
-- One definition, called from both adapters -- the singleplayer resolve below, and
-- RR_MPClient's `startlog` handler, where the roll happened on the server and only
-- the numbers came back. Written on the day a missed catch cost an evening for the
-- second time (owner, 2026-09-05: *"every attempt was pure silence -- no sound, no
-- message at all"*, four real attempts and four refusals in the log).
--
-- **A MISS NOW SPEAKS, AND IT IS THE OLDEST OPEN GAP IN THIS MECHANIC.** CLAUDE.md has
-- carried it since 2026-08-10 in as many words -- *a failed catch is silent in-game (no
-- halo, and RR_StartFail, documented in RR_Sound as "failed catch", is wired only to the
-- flat-battery refusal)* -- and it is exactly why ten misses were once reported as *"the
-- start sequence resets after stage 1"*. The one-shot was written for this and never
-- called for it; `IGUI_RR_NoCatch` is the sentence.
--
-- Deliberately a BAD halo though a miss is not a refusal: the channel is not "you did
-- something wrong", it is "this is the answer to the thing you just did", and the
-- alternative -- a green halo for a locomotive that did not start -- is worse.
--
-- Multiplayer had none of this at all: `startlog` printed a line into console.txt and
-- stopped. That is the half a player never reads.
--------------------------------------------------------------------------
function Ride.startOutcome(e, res, n)
    if not e then return end
    if res == "started" then
        if RR.Sound and RR.Sound.engineCatch then pcall(function() RR.Sound.engineCatch(e) end) end
        print(string.format("[Railroader] engine STARTED on attempt %s -- warming up. "
                            .. "R=reverser, then W=throttle.", tostring(n or 1)))
    elseif res == "nofuel" then
        sayBad("IGUI_RR_NoFuel", "No fuel -- the engine won't fire")
        print("[Railroader] cranking... no fuel -- engine won't fire.")
    elseif res == "flat" then
        sayBad("IGUI_RR_BatteryFlat", "The battery is flat")
        if RR.Sound and RR.Sound.engineFail then pcall(function() RR.Sound.engineFail(e) end) end
        print("[Railroader] battery flat -- starter won't turn.")
    elseif res == "nolicense" then
        -- SEPARATED FROM "failed" ON PURPOSE (2026-08-10). Both used to print
        -- "engine didn't catch", so a qualification that had gone stale on one side
        -- of the model was indistinguishable in the log from ten unlucky rolls --
        -- and it fails EVERY time, which is exactly what a bad streak looks like.
        -- Reaching here is itself a bug: the gate above already asked the same
        -- question and let the starter turn.
        sayBad("IGUI_RR_NoLicense", "You don't know how to run a locomotive")
        print("[Railroader] INTERNAL: the catch was refused for lack of a QUALIFICATION, "
              .. "not by the roll -- the cab gate said yes and the pure model said no. "
              .. "Run RR.Licence.report() and RR.Ride.startReport().")
    else
        -- The prime survives, so the next tap goes straight to the starter.
        sayBad("IGUI_RR_NoCatch", "The engine didn't catch -- try again")
        if RR.Sound and RR.Sound.engineFail then pcall(function() RR.Sound.engineFail(e) end) end
        print("[Railroader] engine didn't catch -- press W to try again.")
    end
end

local function updateEngineControls(e, dt)
    local eng = e.engine
    if not eng or not Engine then return end
    -- A WRECK'S STARTER TURNS (owner, 2026-09-04). This used to be
    -- `if e.derailed then return end` -- the whole prime/crank/catch machine and the
    -- shutdown latch dead on a derailed locomotive, silently. It was a hard blocker on
    -- Task 2.M: the last phase of putting her back on the rails is worked from her cab
    -- with the diesel running, so refusing to start her refused the mechanic.
    --
    -- Nothing here can move her. The throttle, the reverser and the brake are refused at
    -- the input (`controlStep`, the key handler and the control poll all still return on
    -- `e.derailed`), and `RR_TrainEntity.tickDerailed` never calls Drive.step at all. What
    -- this restores is a diesel that idles, burns fuel, charges her bank, makes noise and
    -- can be shut down again -- which is what a locomotive lying in the ballast with a
    -- crew working round her ought to be doing.
    -- Licence gate (Task 1.F): an unlicensed driver can sit here all day. The starter
    -- never turns (so no battery is wasted proving it) and the throttle makes no power
    -- (clamped to notch 0 in RR_TrainEntity via Engine.maxNotch(eng, env)). The brake
    -- still works -- a runaway you can't stop would be a cruel bug, not a rule.
    if not Ride.isLicensed(e) then
        if e._licGate ~= true then
            sayBad("IGUI_RR_NoLicense", "You don't know how to run a locomotive")
            print("[Railroader] you don't know how to operate this locomotive -- read her "
                  .. "operating manual sitting in this cab, or take the Railroader profession.")
            e._licGate = true
        end
        return
    end
    e._licGate = nil

    if eng.running then
        -- Shut down. A TAP of S latches the sequence and it runs itself; a second tap
        -- aborts. Gated on a STOPPED loco at idle, which is what makes the tap safe:
        -- coming down from Run 8 is a burst of S presses, and without the stop gate the
        -- last one would kill the diesel by accident. The hold used to protect against
        -- that; the gate does now, and the radial covers the rare "shut down while
        -- rolling" case.
        if e._stopping then
            e._shutdownHold = (e._shutdownHold or 0) + dt
            if e._shutdownHold >= SHUTDOWN_HOLD then
                Engine.stop(eng)
                if RR.Sound and RR.Sound.engineStop then pcall(function() RR.Sound.engineStop(e) end) end
                e._shutdownHold, e._stopping = 0, nil
                print("[Railroader] engine SHUT DOWN.")
            end
        else
            e._shutdownHold = 0
        end
        e._crankGate = nil
        return
    end

    -- Engine off. The start sequence is LATCHED (e._starting), set by a tap of W or by
    -- the cab radial -- it is not polled from the key any more. Holding a key through a
    -- multi-second sequence the player cannot influence taught nothing and read as
    -- "W does nothing"; a tap is what everyone tries first. And once latched it is not
    -- unlatched by another tap (2026-08-21) -- only by the resolve, a refusal, or the
    -- driver/locomotive going away.
    if not e._starting then
        if (eng.crankTime or 0) > 0 or (eng.primeTime or 0) > 0
           or eng.phase == "cranking" or eng.phase == "priming" then
            -- The latch went while the starter was turning -- he stepped off, she
            -- derailed, or a refusal ended it. Stop the noise but KEEP the prime, so the
            -- next attempt goes straight to the starter (a primed system stays primed).
            -- The CRANK is zeroed (Engine.crankAbort, 2026-10-25): a broken crank banks
            -- nothing on the prototype, so the next tap turns her from zero -- until then
            -- it resumed from the very block where it had been cut off.
            Engine.crankAbort(eng)
            if RR.Sound and RR.Sound.crankStop then pcall(function() RR.Sound.crankStop(e) end) end
            if RR.Sound and RR.Sound.primeStop then pcall(function() RR.Sound.primeStop(e) end) end
        end
        e._crankGate = nil
        return
    end

    -- Refusals. Each one ends the attempt: with a tap there is no held key to keep
    -- retrying against, so a refusal has to be terminal and say why exactly once.
    local why = Ride.startRefusal(e)
    if why then
        sayBad(why, "The starter won't turn")
        print("[Railroader] start refused: " .. tostring(why))
        -- A refusal that lands WHILE the sequence runs (the reverser thrown out of N) is
        -- the starting contactors dropping out: the same click as a flat bank, so the
        -- cut reads as the interlock it is and not as the mod losing the start.
        local turning = eng.phase == "priming" or eng.phase == "cranking"
        if (why == "IGUI_RR_BatteryFlat" or turning) and RR.Sound and RR.Sound.engineFail then
            pcall(function() RR.Sound.engineFail(e) end)
        end
        e._starting = nil
        return
    end

    -- ONE TICK OF THE SEQUENCE, and the ladder itself is the model's (2026-08-19,
    -- Engine.startAdvance): FUEL PRIME first, as on a real EMD -- the electric pump
    -- hums for PRIME_TIME and only THEN does the starter engage -- then CRANK_TIME of
    -- the starter turning, then the catch. This used to be written out here, which is
    -- precisely why multiplayer had no start sequence at all: there was nothing for the
    -- server to call. Everything around the call is what an ADAPTER is for -- sound and
    -- the de-duped console hints here, a log line and a packet on the server.
    local step = Engine.startAdvance(eng, dt, drainEnv(e))

    if step == "priming" then
        if RR.Sound and RR.Sound.primeStart then pcall(function() RR.Sound.primeStart(e) end) end
        if e._crankGate ~= "prime" then
            print("[Railroader] FUEL PRIME -- fuel pump priming...")
            e._crankGate = "prime"
        end
        return
    end
    if RR.Sound and RR.Sound.primeStop then pcall(function() RR.Sound.primeStop(e) end) end
    if e._crankGate == "prime" then
        print("[Railroader] ENGINE START -- cranking...")
        e._crankGate = nil
    end
    if RR.Sound and RR.Sound.crankStart then pcall(function() RR.Sound.crankStart(e) end) end

    if step == "ready" then
        -- ONE env for the whole attempt: the diagnostic must describe the very inputs
        -- the roll was resolved against, not a second reading taken a line later.
        local env  = startEnv(e)
        local f    = Engine.startFactors(eng, env)
        local roll = 0.5
        pcall(function() roll = ZombRandFloat(0.0, 1.0) end)
        local res = Engine.tryStart(eng, env, roll)
        e._startTries = (e._startTries or 0) + 1
        print(attemptLine(e, f, roll, res))
        -- One tap = one attempt, whatever the outcome. That keeps the cost of a start
        -- countable (each attempt drains the battery) instead of a held key quietly
        -- burning the bank, and it gives the player a beat to read what happened.
        e._starting = nil
        if RR.Sound and RR.Sound.crankStop then pcall(function() RR.Sound.crankStop(e) end) end
        -- ONE DEFINITION OF WHAT AN OUTCOME SOUNDS LIKE, shared with the multiplayer
        -- adapter (Ride.startOutcome above): the roll happens on the server there, and
        -- a miss that speaks in solo and stays mute on a server is the same defect back
        -- in half the modes.
        Ride.startOutcome(e, res, e._startTries or 1)
        if res == "started" then e._startTries = 0 end
    end
end

--------------------------------------------------------------------------
-- Public start/stop. Shared by the W/S keys and by the cab radial menu, so the
-- two can never drift apart on what is allowed.
--
-- startRefusal(e) -> nil if the starter may turn, else the getText key saying why.
-- The radial uses it to label a dead slice; the key handler uses it for a halo.
--------------------------------------------------------------------------
function Ride.startRefusal(e)
    local eng = e and e.engine
    if not eng or not Engine then return "IGUI_RR_NoLicense" end
    -- The SEAT outranks everything about the machine (defect (I)): a passenger being
    -- told the battery is flat is being answered a question he did not ask. Putting it
    -- here rather than only in startEngine is what makes the cab radial's start slice
    -- label itself "You are not at the controls" and refuse -- the slice is built from
    -- this function's answer, so one line covers the key, the menu and the pad.
    local seat = Ride.seatRefusal(e)
    if seat then return seat end
    -- ...and everything after the seat is the MACHINE, which the server has to answer
    -- identically (2026-08-19). It used to be written out here and nowhere else, so
    -- RR_ServerTrain grew four gates of its own, in a different order, with no message
    -- attached to any of them. The list AND its order now live in the pure model, where
    -- the two adapters share one copy; only the seat -- a fact about a UI, not about a
    -- locomotive -- stays above it.
    --
    -- The OUT OF ORDER case (M6) is inside Engine.startRefusal now: at or below
    -- IMMOBILIZE_AT the pure model's startChance is already 0, so before it the starter
    -- turned, missed, turned, missed, and flattened a bank that could never have caught
    -- -- ten identical "engine didn't catch" lines and no way to tell a zero from a
    -- cruel streak, which is the exact shape the 2026-08-10 start-logging work ended.
    -- It waited for M6 because the message has to be written knowing whether the state
    -- is terminal, and since M6 it is not: a wrench (+0.05 a pass) or, failing that, one
    -- strip of duct tape lifts her off zero.
    return Engine.startRefusal(eng, {
        reverser = e.reverser or 0,
        cooldown = e._restartCooldown or 0,
        licensed = Ride.isLicensed(e) and true or false,
        env      = startEnv(e),
    })
end

--------------------------------------------------------------------------
-- RR.Ride.lookReport() -- console. Why the view does not pan when the look button is
-- held from the cab.
--
-- IT READS THE ENGINE AND NOT OUR BOOKKEEPING, which is this project's fourth-most
-- expensive lesson (hitReport, ParkedWall.report, facingReport, RR.Trucks.report all
-- printed our own record over a world that disagreed). `looking` is what we last
-- WROTE; `isAiming` is what the character actually carries; and the camera offset is
-- the OUTCOME -- if that pair of numbers is 0,0 while isAiming reads true, the flag
-- landed and the pan did not, which is a different bug entirely.
--
-- AND THE COMMONEST CAUSE IS NOT OURS. Branch 4 of PlayerCamera.update is guarded by
-- the player's own "Pan camera while aiming" option (Core:275, default ON). A player
-- who turned it off gets no pan on foot either -- so it is printed here rather than
-- left to be an afternoon.
--------------------------------------------------------------------------
function Ride.lookReport()
    local p = getPlayer()
    local seated = (Ride.current ~= nil) and (p ~= nil)
    local aiming, opt, ox, oy = nil, nil, nil, nil
    pcall(function() aiming = p:isAiming() end)
    pcall(function() opt = getCore():getOptionPanCameraWhileAiming() end)
    pcall(function() ox = IsoCamera.getRightClickOffX() end)
    pcall(function() oy = IsoCamera.getRightClickOffY() end)
    print(string.format("[Railroader] cab free-look: FREE_LOOK_CAMERA=%s  button=%s  "
        .. "seated=%s  held=%s",
        tostring(Ride.FREE_LOOK_CAMERA), LOOK_HOLD_LMB and "LMB" or "RMB",
        tostring(seated), tostring(Ride.current and lookHeld(Ride.current) or false)))
    print(string.format("  we wrote isAiming=%s  |  the character says %s  |  "
        .. "vanilla's option 'pan camera while aiming' = %s",
        tostring(Ride.looking), tostring(aiming), tostring(opt)))
    print(string.format("  camera offset now: (%s, %s)  -- nonzero while the button is "
        .. "held IS the feature working; zero with isAiming=true and the option on means "
        .. "the pan is being refused somewhere else",
        tostring(ox), tostring(oy)))
    if opt == false then
        print("  -> the option is OFF: this player gets no pan on foot either. Not a mod fault.")
    end
    print("  (the car's automatic look-ahead at speed is a different branch and needs a "
          .. "BaseVehicle -- a locomotive's driver looks ahead by holding the button)")
    return Ride.looking
end

--------------------------------------------------------------------------
-- RR.Ride.startReport() -- console. Everything that decides whether the diesel will
-- light off, WITHOUT spending a thing: no roll, no charge, no state touched. Answers
-- the question the 2026-08-10 report could not be answered from ("was that a bug or
-- bad luck?") before the battery is gone rather than after.
--
-- The last two lines are the ones that matter. `budget` is how many presses of the
-- starter the bank still affords, and `P(all miss)` is the chance that every one of
-- them misses -- i.e. the odds this locomotive strands you with a flat battery. If a
-- player reports being stranded and that number reads 0.005%, the dice did it; if it
-- reads 40%, the model did, and it is a design number to argue about, not a bug hunt.
--
-- Works from outside the cab too: with no argument it takes the loco you are riding,
-- else the first active one.
--------------------------------------------------------------------------
function Ride.startReport(e)
    e = e or Ride.current
    if not e and RR.TrainEntity and RR.TrainEntity.active then e = RR.TrainEntity.active[1] end
    local eng = e and e.engine
    if not eng or not Engine then print("[Railroader] start report: no locomotive."); return end

    local env    = startEnv(e)
    local f      = Engine.startFactors(eng, env)
    local budget = Engine.startBudget(eng, env)
    local why    = Ride.startRefusal(e)

    print("[Railroader] ---- start report ----")
    print(string.format("  engine    : phase=%s running=%s  fuel=%.1f/%.0f (%.0f%%)  battery=%.3f",
          Engine.phaseLabel(eng), tostring(eng.running == true), eng.fuel or 0,
          Engine.C.FUEL_CAP, ((eng.fuel or 0) / Engine.C.FUEL_CAP) * 100, eng.battery or 0))
    print(string.format("  machine   : engine=%.3f  frame=%.3f  diesel quality=%.3f  air=%s  external power=%s",
          eng.condition or 1, eng.frame or 1, eng.fuelQuality or 1,
          f.tempC and string.format("%.1f C", f.tempC) or "unknown (no climate read)",
          tostring(f.externalPower)))
    print(string.format("  driver    : licensed=%s  professional=%s  (cached on the record; "
          .. "RR.Licence.report() walks the whole chain)",
          tostring(Ride.isLicensed(e)), tostring(f.pro)))
    print(string.format("  factors   : base %.3f x batt %.3f x cond %.3f x diesel %.3f x cold %.3f",
          f.base, f.batt, f.cond, f.fq, f.cold))
    print(string.format("  CHANCE    : %.4f per attempt   (attempts since the last catch: %d)",
          f.chance, e._startTries or 0))
    print(string.format("  budget    : %d%s attempt(s) left in the bank before it drops under "
          .. "CRANK_MIN %.2f", budget.attempts, budget.capped and "+ (jumped: unlimited)" or "",
          Engine.C.CRANK_MIN))
    print(string.format("  P(all miss): %.4f%%  -- the odds of ending up stranded from here",
          budget.pAllMiss * 100))
    if why then
        print("  REFUSED   : " .. tostring(why) .. " -- the starter will not turn at all right now.")
    end

    -- MULTIPLAYER: SAY WHOSE NUMBERS THESE ARE (2026-08-19). Since the sequence moved
    -- to the server, everything above is this client's MIRROR of the machine, and the
    -- roll it would be measured against happens over there. Most of it is server truth
    -- already -- fuel, battery, condition and stale diesel all travel on the wire -- and
    -- the rest (air temperature, the licence, a generator on the ground) this client can
    -- read for itself. But it is a prediction, and a report that does not say so is the
    -- kind of instrument that gets believed at the wrong moment.
    --
    -- Under it, the LAST ATTEMPT AS THE SERVER ACTUALLY RESOLVED IT, kept by RR_MPClient
    -- from the `startlog` packet. That is the authoritative line, and having the two
    -- side by side is what tells a disagreement between the halves from bad luck --
    -- which is the same reason RR.Licence.report() prints the cached answer beside the
    -- live one, and the same lesson RR.TrainEntity.hitReport() had to learn on
    -- 2026-08-19: an instrument built on our own bookkeeping cannot find a bug whose
    -- shape is "our record and the world disagree".
    if RR.MPClient then
        print("  NOTE      : multiplayer -- the SERVER runs the sequence and rolls the "
              .. "catch. The lines above are this client's mirror of her state.")
        local a = e._lastAttempt
        if a then
            print("  server's last attempt: " .. Engine.attemptLine(a.n, a.f, a.roll, a.res))
        else
            print("  server's last attempt: none this session (press the starter once).")
        end
    end
end

-- STOP_SPEED: at or below this she counts as standing still for the shutdown. It is
-- the SERVER's number (RR_ServerTrain's STOPPED_SPEED), because the server re-checks
-- this exact gate before it will latch anything.
local STOP_SPEED = 0.05

-- canStop(e): may the shutdown be latched right now?
--
-- (AY)'S LESSON, IN A SECOND PLACE: TWO CLOCKS, NOT ONE NUMBER. On a connected client
-- the local sim PREDICTS and leads the server's by the transport delay -- defect (AC)
-- measured that lead at up to 0.30 s, which against the air brake's 1.58 m/s2 is
-- ~0.5 m/s, ten times this gate. So a client can be stopped while the server is still
-- rolling, and the server's own test (math.abs(e.drive.v) <= 0.05) then throws the
-- request away. It used to do so in silence, which is half of why this mechanic reads
-- as "sometimes she refuses to turn off".
--
-- So we ask BOTH clocks. `_sV` is the server's own speed, kept by RR_MPClient from the
-- snapshot; absent -- an older server, or no snapshot yet -- it reads 0, which is this
-- build's behaviour unchanged. There is deliberately no ceiling of the kind the step-off
-- has (LEAVE_WAIT_MAX_MS): a driver who cannot shut down yet is holding a locomotive
-- that is still moving, and one more second of brake is not a failure state.
--------------------------------------------------------------------------
-- Ride.brakeHeld(e): IS THE DRIVER ASKING FOR THE AIR BRAKE THIS FRAME -- from either
-- device, in either game mode, stated ONCE.
--
-- This exists because of the second half of MP beta defect (BG) (2026-09-09), and the
-- second half is the more expensive lesson. The pad's brake (a latch until 2026-09-22,
-- a HELD B since, as in a car -- RR_JoyMap's header) rides `e.brakePad`, OR-ed into
-- `e.brakeInput` -- and that OR was written in singleplayer's tick and NOWHERE ELSE.
-- `Ride.onTick` returns above it on a connected client (the server owns the sim there),
-- so multiplayer's own poll, in RR_MPClient, is a second copy of the same rule -- and it
-- read `Keyboard.isKeyDown(KEY_SPACE)` alone. So even with the file un-gated above, the
-- one control a pad player cannot do without would still have done nothing on a server.
--
-- That is (AR) four lines further up the very same block, met again in the very same
-- function: *"one rule, two branches, and the newer branch was missing a line"* -- and
-- the shape of RR_Crush/RR_ServerCollision and of `tractionMult` in defect (W). So the
-- rule is a function now, and both branches call it.
--
-- IT ALSO OWNS "A LATCHED PAD BRAKE DIES WITH THE WRECK". Singleplayer's derailed branch
-- clears `brakePad` and multiplayer's has no derailed branch at all (its poll is gated
-- `not e.derailed` and never reaches one), so a latch set before a crash survived the
-- re-railing and quietly applied the brake on a locomotive nobody had touched. Clearing
-- it here puts that rule where both callers pass through it instead of in one of them.
function Ride.brakeHeld(e)
    if e and e.derailed then e.brakePad = nil; return false end
    -- (v1.0.1) Called bare, not through pcall: isKeyDown cannot throw for a static key
    -- constant, and a per-tick `pcall(function() ... end)` allocates a closure a frame.
    return (Keyboard.isKeyDown(Keyboard.KEY_SPACE) or (e and e.brakePad)) and true or false
end

function Ride.canStop(e)
    local eng = e and e.engine
    if not eng or not eng.running then return false end
    if (e.throttle or 0) ~= 0 then return false end
    if math.abs((e.drive and e.drive.v) or 0) > STOP_SPEED then return false end
    if RR.MPClient and math.abs(e._sV or 0) > STOP_SPEED then return false end
    return true
end

-- startEngine(e): latch an attempt. A second call WHILE ONE IS RUNNING IS IGNORED --
-- the sequence runs to its own end, success or miss.
--
-- It used to abort (owner, 2026-08-21: "while the cycle runs, pressing W must not
-- stop it"). The abort was written for the HOLD-W era, where letting go was how you
-- gave up; with a TAP there is nothing to let go of, and the tap that lands during
-- the ~3.1 s of prime + crank is almost never "cancel" -- it is a driver who has
-- decided W did nothing and pressed it again. That read the machine's own delay as a
-- failure and then made it one: the pump fell silent mid-crank with no message, no
-- attempt logged and no charge spent, which is word for word how this mechanic was
-- mis-reported before ("the start sequence resets after stage 1").
--
-- ONE TAP IS STILL ONE ATTEMPT: extra taps neither queue a second attempt nor spend a
-- second helping of the bank, they are simply swallowed. The attempt ends where it
-- always did -- at the catch roll in updateEngineControls, or at a refusal, or when
-- the driver leaves the seat / she derails / her chunk goes (Ride.dismount and the
-- server's dropStart), which are the real "nobody is holding the starter" cases.
function Ride.startEngine(e)
    e = e or Ride.current
    local eng = e and e.engine
    if not eng or eng.running then return false end
    if e._starting then
        -- SWALLOWED, BUT NOT IN SILENCE (owner, 2026-09-05). This was a bare
        -- `return false`: a tap that landed during the sequence produced no line, no
        -- halo and no sound, so a HELD latch and a DEAD KEY looked identical -- which is
        -- what a stuck latch on a derailed locomotive looked like for an evening. The
        -- line names the phase, because that is the whole difference: `priming` /
        -- `cranking` is the machine working and the tap is correctly ignored; anything
        -- else is a latch nothing is counting down, and that is a defect.
        print(string.format("[Railroader] the starter is already engaged (phase %s)"
              .. " -- this press is ignored, the attempt runs to its own end.",
              tostring(eng.phase or "?")))
        return false
    end
    local why = Ride.startRefusal(e)
    if why then
        sayBad(why, "The starter won't turn")
        return false
    end
    e._starting = true
    e._startWaitAt = nil     -- (BH) a fresh request gets a fresh give-up clock in RR_MPClient
    print("[Railroader] starter engaged.")
    return true
end

-- stopEngine(e): latch a shutdown. Written to the same rule as Ride.startEngine, and
-- for the same reason (owner, 2026-09-02, on GreenPixelPlays' report *"sometimes the
-- locomotive refuses to turn off, I've tried S and the option in the vehicle menu"*).
--
-- IT USED TO BE A TOGGLE WEARING A COMMAND'S LABEL, AND NOTHING ANYWHERE SAID SO. The
-- second call cancelled the latch, Ride.canStop refused in silence, and the 1.4 s of
-- SHUTDOWN_HOLD had no sound, no halo and nothing on the control stand -- the quadrant
-- read IDLE, exactly as it does when no key was pressed at all. So: a driver coming down
-- from Run 8 taps S until the notch reads 0, one more tap arms the shutdown, nothing
-- appears to happen, he taps again -- or opens the radial and clicks a slice that still
-- says "Shut down the diesel" -- and CANCELS his own shutdown. An even number of tries
-- leaves her turning. That is the whole of "sometimes".
--
-- This is the STARTER's defect of 2026-08-21 in the other lever, and it takes the same
-- two answers. (1) The extra tap is SWALLOWED: a press landing inside those 1.4 s is
-- almost never "cancel", it is a driver who has decided the key did nothing. (2) The
-- machine ANSWERS AT THE PRESS -- Sound.engineShutdownBegin puts the 11-second spin-down
-- on immediately (the owner's own call: the player is told at once that the shutdown has
-- started, so he does not try again believing the button did nothing), and RR_HudModel's
-- quadrant reads STOPPING with a progress bar for the players a sound cannot reach --
-- which is not a hypothetical audience here, it is the one Task 2.O was asked for.
--
-- This REVERSES the (AW) note of 2026-08-29 ("a second tap of S still aborts it ...
-- letting go of it is a real intention"). That was written while the latch was invisible,
-- and an intention can only be read off a press the player made knowing what the first
-- one did. The deliberate cancel did not go away -- it moved to where a deliberate act
-- belongs, a named slice on the cab radial (Ride.cancelStop).
function Ride.stopEngine(e)
    e = e or Ride.current
    if not e then return false end
    if Ride.refuseSeat(e) then return false end     -- defect (I): the seat, out loud
    if e._stopping then return false end            -- already shutting down: let it finish
    if not Ride.canStop(e) then
        -- OUT LOUD. This branch was the silent one, and a refusal nobody hears is
        -- indistinguishable from a key that does not work -- which is what it was taken
        -- for. The wording is the radial's, so the two doors give one answer.
        sayBad("IGUI_RR_StopEngineBusy", "Come to a stop and close the throttle first")
        return false
    end
    e._stopping = true
    e._stopAt = nil          -- (BH) a fresh request gets a fresh give-up clock in RR_MPClient
    print("[Railroader] shutdown latched -- the diesel dies in "
          .. tostring(SHUTDOWN_HOLD) .. "s unless the cab menu cancels it.")
    if RR.Sound and RR.Sound.engineShutdownBegin then
        pcall(function() RR.Sound.engineShutdownBegin(e) end)
    end
    return true
end

-- cancelStop(e): the DELIBERATE cancel, and the only one left. Reached from the cab
-- radial, which swaps its slice to "Cancel shutdown" while a latch is up -- so the
-- player who means it is choosing a labelled entry rather than re-pressing a key that
-- appeared to do nothing. The spin-down claim goes with it, or the next shutdown would
-- be the silent one.
function Ride.cancelStop(e)
    e = e or Ride.current
    if not e or not e._stopping then return false end
    e._stopping, e._shutdownHold, e._stopTries = nil, nil, nil
    e._stopAt = nil                                  -- (BH) RR_MPClient's give-up clock
    if RR.Sound and RR.Sound.releaseShutdownClaim then
        pcall(function() RR.Sound.releaseShutdownClaim(e) end)
    end
    sayNote("IGUI_RR_ShutdownCancelled", "Shutdown cancelled -- she stays running")
    print("[Railroader] shutdown cancelled from the cab menu -- she stays running.")
    return true
end

--------------------------------------------------------------------------
-- Per-tick: poll the held brake, handle the pending step-off, and print a throttled
-- HUD. The POSITION pin lives in Ride.pinRider (driven from RR_TrainEntity.onTick,
-- same frame as the loco pose -- see pinRider for why). e.lastPose is written there
-- (already world-offset applied).
--------------------------------------------------------------------------
local function onTick()
    -- Relaxed for the netcode, exactly as M3 relaxed the four menus: blocked() reads
    -- true on a connected client the moment RR_MPClient exists, but with the netcode
    -- present the cab is not a legacy path -- it is the mode's whole point. Solo and
    -- co-op host are unchanged (RR.MPClient is nil there).
    if RR.MP and RR.MP.blocked() and not RR.MPClient then return end   -- no cab to sit in (RR_MP)
    local e = Ride.current
    if not e then return end
    local p = getPlayer()
    if not p or not e.animal then Ride.dismount(); return end
    -- The DEATH check is singleplayer's alone. On a client the animal is replicated and
    -- can transiently report isDead() from a stale health sync (the server owns life and
    -- death, and the locomotive is invincible there), which threw the player out of the
    -- seat right after every board. In solo nothing replicates, so this is the same test
    -- it always was, one line further down.
    if e.animal:isDead() and not RR.MPClient then Ride.dismount(); return end

    -- MULTIPLAYER: the server runs the engine and the controls, and RR_MPClient applies
    -- its snapshot. Running the local state machine below as well would be two
    -- simulations writing the same record. The one thing that must still resolve here is
    -- a deferred step-off, because the E key set it locally.
    if RR.MPClient then
        if Ride.pendingDismount then
            -- (AY) TWO CLOCKS, NOT ONE NUMBER. M5 made this gate match the server's
            -- threshold (MP_DISMOUNT_SPEED == RR_ServerTrain's STOPPED_SPEED) and went on
            -- measuring OUR speed against it -- and the client's prediction leads the
            -- server's sim by the transport delay, which defect (AC) measured at up to
            -- 0.30 s. Against the brake's 1.58 m/s2 that lead is ~0.5 m/s, ten times the
            -- gate: so the release was refused almost every time, the seat was never
            -- cleared, and the player was left standing beside a locomotive the server
            -- still believed he was driving. The number was right; the frame was not.
            --
            -- `_sV` is the server's own speed, on the wire since the fork and read here
            -- for the first time. Absent -- an older server, or no snapshot yet -- it
            -- reads 0, which is this build's behaviour unchanged.
            local gate = dismountGate()
            local mine = math.abs((e.drive and e.drive.v) or 0)
            local now  = nowMs()
            if mine <= gate then
                e._leaveWaitAt = e._leaveWaitAt or now
            else
                e._leaveWaitAt = nil
            end
            local waited = (e._leaveWaitAt ~= nil) and (now ~= nil)
                           and (now - e._leaveWaitAt) > LEAVE_WAIT_MAX_MS
            if mine <= gate and (math.abs(e._sV or 0) <= gate or waited) then
                if waited then
                    print(string.format("[Railroader] stepping off without the server's"
                          .. " agreement -- it still reads %.2f m/s after %d ms.",
                          math.abs(e._sV or 0), LEAVE_WAIT_MAX_MS))
                end
                Ride.dismount()
            end
        end
        return
    end

    -- ASLEEP IN THE CAB (RR_Sleep): the driver is aboard but out cold. Two things must
    -- stop, and both would otherwise be silent bugs:
    --   * the control polls below (Space / hold-W / hold-S are isKeyDown, not edges) --
    --     a key still down as the screen faded would go on cranking the starter or
    --     holding the brake for the whole night;
    --   * holdRealtime -- sleep runs the world at speed 3, and our fast-forward
    --     interlock would snap it back to 1x every tick, so the night would pass in
    --     real time. Skipping it entirely is safe here: nothing is driving.
    -- The pose pin stays (it lives in RR_TrainEntity.onTick -> pinRider), so the sleeper
    -- keeps his seat. Controls are left at rest rather than merely unread.
    if RR.Sleep and RR.Sleep.isAsleep() then
        e.throttle   = 0
        e.brakeInput = 0
        return
    end

    -- Pending step-off (E pressed while rolling): keep throttle idle + full brake,
    -- overriding the held-Space poll, and step off once we're under DISMOUNT_SPEED.
    if Ride.pendingDismount then
        e.throttle   = 0
        e.brakeInput = 1
        holdRealtime(e)       -- still rolling + full brake: no fast-forward through the stop
        if math.abs((e.drive and e.drive.v) or 0) <= DISMOUNT_SPEED then
            -- W3: by the door bar where the walk runs, which needs her standing (V_STAND); until then
            -- the brake keeps working and this block keeps asking
            local W = RR.LocoWalkClient
            if W and W.walkable and W.walkable() and RR_LeaveCabAction and (Ride.DOOR_LEAVE_TIME or 0) > 0 then
                if Ride.leavingBar() or Ride.leaveByDoor(e) then
                    Ride.pendingDismount = false
                end
            else
                Ride.dismount()   -- clears pendingDismount + Ride.current, places the body
            end
        end
        return
    end

    -- Derailed (Task 1.N step 6): terminal wreck -- don't poll the BRAKE. Leaving that poll
    -- active would re-apply a still-held Space into e.brakeInput every tick; since the
    -- driving pipeline (Drive.step) no longer runs to ramp it back down, the brake
    -- apply/squeal loop would then play forever. The pose pin + HUD live in
    -- RR_TrainEntity.tickDerailed, and E-to-leave is on the key edge (onKeyDown).
    --
    -- IT USED TO `return` HERE, AND THAT WAS THE THIRD AND LAST DOOR NAILED SHUT (owner,
    -- 2026-09-04, the second "I still cannot start a derailed locomotive"). One line below
    -- is `updateEngineControls`, which is what TICKS the prime/crank/catch sequence -- so
    -- even once the key reached `Ride.startEngine` and the latch was set, nothing ever
    -- counted it down. Three separate returns on one flag, in three files, each of them
    -- enough on its own; that is why the first two fixes changed nothing a player could
    -- see. **When a state has been used as a blanket refusal for a year, the gates are
    -- never in one place -- go and count them.**
    if e.derailed then
        e.brakeInput = 0
        e.brakePad = nil          -- the pad's brake dies with the wreck too (Task 2.H)
        updateEngineControls(e, dtNow())   -- the starter and the shutdown still run
        holdRealtime(e)                    -- ...and cranking still pins the clock to 1x
        return
    end

    -- Independent air brake = HOLD Space. Polled every tick (Keyboard.isKeyDown is
    -- the reliable held-state check; OnKey* events fire only on edges).
    -- (v1.0.1) Called direct, not through pcall: `pcall(function() ... end)` builds a fresh
    -- closure on EVERY tick, and Keyboard.isKeyDown cannot throw for a static key constant --
    -- this file already calls it bare at the Shift poll below, as does vanilla throughout.
    --
    -- (Task 2.H) ...OR the joypad's brake -- e.brakePad, written every tick by
    -- RR_RideJoypad from a HELD B (a latch until 2026-09-22). The two inputs are OR-ed
    -- rather than one overriding the other, so Space still stops the train while the
    -- pad holds the brake, and a player who has both devices in front of him can never
    -- end up with a brake he cannot apply. The field is transient: it is cleared on
    -- step-off and on derailment, and it is not
    -- one of the fields written to modData, so it cannot be restored on a loco whose
    -- driver has gone.
    e.brakeInput = Ride.brakeHeld(e) and 1 or 0

    -- Engine start/stop (hold W to crank when off, hold S at idle to shut down).
    updateEngineControls(e, dtNow())

    -- Fast-forward interlock (vanilla car parity): a rolling loco or a hand on the
    -- controls snaps the game back to 1x. Runs AFTER the inputs for this tick are in.
    holdRealtime(e)

    -- (v1.0.1) The once-a-second console HUD line was removed: it ran unconditionally for
    -- every second in the cab, formatting five numbers and a climate string into console.txt
    -- whether or not anyone was reading it. Everything it printed is on the control stand
    -- (Task 2.D) and, for the cab climate specifically, in RR.CabClimate.report().
end
Events.OnTick.Add(onTick)

--------------------------------------------------------------------------
-- Driving keys. Bound to OnKeyStartPressed -- it fires ONCE the moment a key
-- goes DOWN. (OnKeyPressed fires on key RELEASE in B42 -- verified in
-- GameKeyboard.java -- which is why an earlier build ignored held keys.)
-- Throttle/reverser are one step per press; the brake is held (polled in onTick).
--------------------------------------------------------------------------
--------------------------------------------------------------------------
-- isCabKey(key): is this one of the keys the control stand below answers?
--
-- A MOUSE BUTTON IS A KEY TO THIS EVENT, and that is why this exists (owner, 2026-09-14:
-- *"sitting in the cab as a passenger, every mouse click -- looking down the line, say --
-- pops up 'You are not at the controls'"*). UIManager.java fires OnKeyStartPressed with
-- 10000 for the left button (:734), 10001 for the right (:808) and 10000+n for the rest
-- (:724), so the seat gate below -- asked before the handler had looked at WHICH key it
-- was -- refused the passenger for every click, every Tab, every hotbar number. Holding
-- RMB to look (Task 2.R) is the commonest click in the cab, hence the report.
--
-- The refusal is right for a CONTROL (defect (I): a passenger pressing W must be told
-- whose lever it is) and wrong for anything else, so it is asked only for these. Every
-- key the dispatch below reads MUST be listed here, or a passenger's press of it goes
-- silent again -- the suite checks the two lists against each other. Q (horn) and L (bell)
-- live in RR_Sound, which tests its own key before asking the seat.
--------------------------------------------------------------------------
-- shiftDown(): the keyboard's Shift OR the engine's own modifier test (run 4 #8: one driver's Shift was
-- not seen by the first; the second is GameKeyboard's state, the same poll that fired the key event)
function Ride.shiftDown()
    local a, b = false, false
    pcall(function() a = Keyboard.isKeyDown(Keyboard.KEY_LSHIFT) or Keyboard.isKeyDown(Keyboard.KEY_RSHIFT) end)
    pcall(function() b = isShiftKeyDown() == true end)
    return (a or b) and true or false
end

function Ride.isCabKey(key)
    return key == Keyboard.KEY_F or key == Keyboard.KEY_W
        or key == Keyboard.KEY_S or key == Keyboard.KEY_R
end

local function onKeyDown(key)
    -- Asleep (RR_Sleep): swallow every cab key. Vanilla bails out of its own UI and
    -- interaction handlers on isAsleep() the same way (ISButtonPrompt, ISInventoryPane).
    if RR.Sleep and RR.Sleep.isAsleep() then return end
    if key == Keyboard.KEY_E then Ride.toggle();        return end   -- board / leave (vehicle-like)
    -- K = legacy "leave the cab NOW" (skips the stop-the-train courtesy E does). A dev
    -- escape hatch, gated: in the field a mis-hit K would drop the driver out of a moving
    -- locomotive. E is the player-facing way off.
    if key == Keyboard.KEY_K and RR.Debug and RR.Debug.isOn() then
        Ride.dismount(); return
    end
    -- (L was legacy debug-board; freed for the bell in RR_Sound. Board with E.)

    local e = Ride.current
    if not e then return end
    -- A PASSENGER is not at the controls: everything below this line is the driver's
    -- stand, including the light switches. Unreachable in singleplayer, where seat is
    -- always 0 (see mountRecord); E and K above are deliberately left open, because
    -- getting out is not a control.
    --
    -- THIS USED TO BE A BARE `if e.passenger then return end` AND THAT WAS DEFECT (I).
    -- Two things were wrong with it and only one is obvious. It was SILENT -- a
    -- volunteer pressed W into nothing and reported the mod as broken. And it was the
    -- ONLY place the question was asked, so the controller (RR_RideJoypad calls
    -- Ride.control directly), the cab radial's start and headlight slices and the horn
    -- all reached the control stand around it: the seat was not dead, it was
    -- selectively alive, which is worse than either. The gate now lives at the choke
    -- points themselves (controlStep / startRefusal / the light switches / the horn),
    -- so this line is only the early-out that saves the rest of the handler running --
    -- and it speaks, once every REFUSE_EVERY seconds.
    --
    -- ...BUT ONLY FOR A KEY THE STAND ANSWERS (2026-09-14): a mouse click arrives here as
    -- key 10000/10001, and asking the seat first put the refusal over a passenger's head
    -- every time he clicked to look down the line. See Ride.isCabKey.
    if not Ride.isCabKey(key) then return end
    -- THE DOME IS EVERYBODY'S IN THE CAB (owner, 2026-10-22): Shift+F from a PASSENGER switches it, ahead
    -- of the seat gate; in multiplayer it goes to the server as `cablight` (his control packet is refused
    -- at the seat). Everything else below stays the driver's.
    if key == Keyboard.KEY_F and e.passenger and Ride.shiftDown() and RR.LightsRender then
        RR.LightsRender.toggleCab(e)
        if RR.MPClient and RR.MPClient.sendCabLight then RR.MPClient.sendCabLight(e) end
        return
    end
    if Ride.refuseSeat(e) then return end

    -- LIGHTS (Task 1.K). F = the headlight's three-position switch, OFF -> DIM ->
    -- BRIGHT -> OFF; SHIFT+F = the cab dome light. Deliberately BEFORE the licence
    -- gate: flipping a light switch is not operating a locomotive, and a survivor who
    -- can't drive the thing should still be able to light the shed up with it.
    -- Which END the headlight burns on follows the reverser (RR_LightsRender.leadSign).
    if key == Keyboard.KEY_F then
        if not RR.LightsRender then return end
        local shift = false
        pcall(function()
            shift = Keyboard.isKeyDown(Keyboard.KEY_LSHIFT) or Keyboard.isKeyDown(Keyboard.KEY_RSHIFT)
        end)
        -- RUN 4 #8 (2026-10-22): a driver pressed what he took for Shift+F fourteen times and the log carries
        -- fourteen "headlight: ON/OFF" and not one "cab light" -- the Shift was not seen. The engine's own
        -- modifier test (isShiftKeyDown: GameKeyboard's state, the same poll that fired this key event) is
        -- asked as well, and every F press says what it read, so the next report names the cause.
        local gshift = false
        pcall(function() gshift = isShiftKeyDown() == true end)
        local ctrl = false
        pcall(function() ctrl = isCtrlKeyDown() == true end)
        Ride.fPresses = (Ride.fPresses or 0) + 1
        print(string.format("[Railroader] F pressed: Shift %s (keyboard %s, game %s), Ctrl %s -> %s",
            tostring(shift or gshift), tostring(shift), tostring(gshift), tostring(ctrl),
            (shift or gshift) and "the cab dome light" or "the headlight"))
        if shift or gshift then RR.LightsRender.toggleCab(e) else RR.LightsRender.cycleHead(e) end
        -- The lamps are server state in MP: tell it, or this client is the only one
        -- that can see the headlight it just switched on. No-op in solo.
        if RR.MPClient then RR.MPClient.sendControl(e) end
        return
    end

    -- NO DERAILMENT GATE HERE ANY MORE, and its absence is the fix (owner, 2026-09-04, the
    -- second report of "I still cannot start a derailed locomotive"). It read
    -- `if e.derailed then return end` and it stood ABOVE the dispatch, so W never reached
    -- `Ride.control` -- and `Ride.control` is the only road to the starter. Ungating the
    -- machine that RUNS the sequence, three files deep, changed nothing while the key that
    -- STARTS it was still being swallowed one line above the dispatch.
    --
    -- The rule now lives at the one choke point every device shares (controlStep, below),
    -- which is where the seat gate and the licence gate already live -- and it has to,
    -- because the pad and the cab radial never come through here at all.
    if key == Keyboard.KEY_W then     Ride.control(e, "up")
    elseif key == Keyboard.KEY_S then Ride.control(e, "down")
    elseif key == Keyboard.KEY_R then Ride.control(e, "reverser")
    end
end
Events.OnKeyStartPressed.Add(onKeyDown)

--------------------------------------------------------------------------
-- Ride.control(e, what): the throttle and the reverser, ONE step per call, for
-- ANY input device. what = "up" | "down" | "reverser".
--
-- Split out of the key handler for the joypad (Task 2.H step 2): a pad that
-- re-implemented the notch rules would be a second copy of the reverser interlock,
-- the starter latch, the shutdown gate and the throttle-up stall roll -- four rules
-- that would then drift apart, and the pad's copy is the one nobody here can test.
-- The keyboard branch above and RR_RideJoypad now call exactly this, so a control
-- either works on both or is broken on both.
--
-- Every gate stays inside, for the same reason: the caller must not be able to
-- forget one. Derailed swallows it, an unlicensed driver swallows it (so the HUD
-- can't show notches climbing on a loco that will never answer them), and a sleeping
-- one never gets here at all.
--
-- M4: RailroaderMP posts the resulting state to the server, and it does so with five
-- separate `sendControl` calls sprinkled through the branches of its key handler --
-- which in our tree is this function, because Task 2.H extracted it so the pad and
-- the keyboard share one copy of the rules. Sprinkling them here would reintroduce
-- exactly what that header forbids: a branch somebody can forget. So the step is
-- wrapped instead (Ride.control below), which posts ONCE per input event, from every
-- device, including the two branches that change state and return early -- the
-- starter and the shutdown, i.e. the two most important ones to get out.
--------------------------------------------------------------------------
local function controlStep(e, what)
    if not e then return end
    if RR.Sleep and RR.Sleep.isAsleep() then return end
    -- THE SEAT, first and out loud (defect (I)). Here rather than in the key handler
    -- so the controller -- which calls Ride.control directly -- cannot walk past it.
    if Ride.refuseSeat(e) then return end
    if not Ride.isLicensed(e) then return end

    -- With the engine OFF, "up" is the STARTER: a tap latches the sequence (prime ->
    -- crank -> catch roll) and it runs on its own to success or miss; a second tap
    -- during it is swallowed rather than aborting it (see Ride.startEngine). The throttle
    -- edge is swallowed while off so a tap cannot pre-load a notch that would lurch
    -- the moment the engine catches.
    local off = e.engine and Engine and not e.engine.running

    -- A WRECK TAKES THE STARTER AND THE SHUTDOWN AND NOTHING ELSE (owner, 2026-09-04).
    -- THE ONE CHOKE POINT, deliberately: the keyboard, the joypad and anything else all
    -- come through here, and the two gates above it are here for exactly that reason. The
    -- rule itself is in the pure model and unit-tested over every combination, because no
    -- harness loads this file -- which is how a blanket `if e.derailed then return end`
    -- sat above the starter's own branch through two rounds of "it still will not start".
    if e.derailed and not Engine.wreckInput(what, e.engine and e.engine.running, e.throttle) then
        return
    end
    if what == "up" then
        if off then Ride.startEngine(e); return end

        -- Reverser interlock. A real EMD control stand is mechanically interlocked:
        -- the throttle handle will not move with the reverser centred. Reproducing
        -- that is what stops the guaranteed first-drive trap -- the engine can only
        -- be started in NEUTRAL, so EVERY player arrives here, notches up and goes
        -- nowhere. Refusing the notch (rather than letting it climb against a dead
        -- drive) means the confusing state cannot be entered at all.
        --
        -- Silent while the on-panel hint is still teaching this, so the driver is not
        -- told off twice for one thing; once the hint has been retired, the halo is a
        -- useful reminder. See RR_HudModel.hint.
        if (e.reverser or 0) == 0 then
            if RR.HudHints and RR.HudHints.done("reverser") then
                sayBad("IGUI_RR_ReverserCentred", "Reverser is centred -- select F or R to move")
            end
            return
        end

        local before = e.throttle or 0
        e.throttle = math.min(8, before + 1)
        if e.throttle > before then
            -- A NOTCH UP CANCELS A PENDING STEP-OFF (owner, 2026-10-30). E while rolling
            -- latches `pendingDismount` (throttle 0, full brake, step off at rest); opening
            -- the throttle again is the driver changing his mind, so the latch goes and she
            -- drives on. Only here, after the reverser interlock and only when the notch
            -- really rose: a refused W (centred reverser, engine off, a wreck) cancels
            -- nothing. Both modes: in MP the release has not been sent yet while the latch
            -- is up, so this is local and sendControl (Ride.control) states the new levers.
            if Ride.pendingDismount and Ride.current == e then
                Ride.pendingDismount = false
                e._leaveWaitAt = nil
                e.brakeInput = (Ride.brakeHeld and Ride.brakeHeld(e)) and 1 or 0
                print("[Railroader] W: step-off cancelled -- driving on.")
            end
            print("[Railroader] throttle -> notch " .. e.throttle)
            -- Throttle-up stall (Task 1.N step 5): DEMANDING more power can kill a worn
            -- engine. Only below STALL_AT (healthy engines never roll this). On a stall the
            -- shared TrainEntity.stallEngine cuts power + sets the restart cool-down.
            -- NOT ON A CONNECTED CLIENT, AND THIS ONE BRICKED A LOCOMOTIVE (owner,
            -- 2026-08-19: *"after repairing I get 'Engine stalled, let it cool before
            -- restarting'"* -- for ever).
            --
            -- `stallEngine` sets `e._restartCooldown`, and the ONLY thing that counts it
            -- down is RR_TrainEntity.onTick (:1013) -- which stands down on a connected
            -- client. So in multiplayer the cool-down was set and never spent: the starter
            -- refused for the rest of the session, whatever the driver did to her. It also
            -- desynced her, because the roll happens here, locally: this client stopped
            -- its own copy of the engine while the server's went on running, and `eo` only
            -- travels when the SERVER's value changes -- so nothing would have corrected it
            -- until the next full snapshot.
            --
            -- The honest reading is that the low-condition stalls are a SINGLEPLAYER
            -- mechanic that multiplayer never grew: the server rolls neither the
            -- throttle-up stall nor the under-load one (`stallEngine` exists in no server
            -- file). Rolling it client-side is not a cheaper version of that, it is a
            -- desync with a brick attached. So it is switched off here until the server
            -- owns it, and the gap is written down rather than left as a surprise.
            local eng = e.engine
            local mpHere = (RR.MP and RR.MP.blocked() == true) or (RR.MPClient ~= nil)
            if not mpHere and eng and eng.running and (eng.condition or 1) < Engine.C.STALL_AT then
                local pd   = Engine.stallChanceThrottleUp(eng.condition)
                local roll = 1
                pcall(function() roll = ZombRandFloat(0.0, 1.0) end)
                if pd > 0 and roll < pd and RR.TrainEntity and RR.TrainEntity.stallEngine then
                    RR.TrainEntity.stallEngine(e, "throttle-up")
                end
            end
        end
    elseif what == "down" then
        if off then return end
        -- At idle AND stopped, "down" is the shutdown (a tap latches it). Everywhere
        -- else it is notch-down -- so a burst coming off Run 8 can never trip it.
        if (e.throttle or 0) == 0 then
            -- Straight in: stopEngine owns the gate AND says why it refused. Testing
            -- canStop out here as well is what made a refused shutdown silent -- the
            -- call never happened, so the one thing that can speak was never asked.
            Ride.stopEngine(e)
            return
        end
        e.throttle = math.max(0, (e.throttle or 0) - 1)
        print("[Railroader] throttle -> notch " .. e.throttle)
    elseif what == "reverser" then
        cycleReverser(e)
        if RR.HudHints then RR.HudHints.markFromState(e) end
    end
end

function Ride.control(e, what)
    controlStep(e, what)
    -- MULTIPLAYER: the server owns the control stand, so every input ends by stating
    -- the resulting state to it. Calling it after a REFUSED input costs nothing and is
    -- not merely tolerable: Client.sendControl builds a key out of the eight control
    -- fields and returns on `e._sentKey == key`, because control is STATE, not an event
    -- stream, and their own v1.0.2 note records what re-sending it cost (the server's
    -- 25/s flood guard rejecting a driver working the throttle, every rejection rolling
    -- the levers back). So an unchanged state sends no packet, and there is no need for
    -- a second copy of "did that change anything" out here. Nil in solo, where the whole
    -- line is one field read.
    if e and RR.MPClient then RR.MPClient.sendControl(e) end
end

--------------------------------------------------------------------------
-- F is DOUBLE-BOUND in vanilla (media/lua/shared/keyBinding.lua): it is both
-- "ToggleVehicleHeadlights" and "Equip/Turn On/Off Light Source". Which one you get
-- is decided in ItemBindingHandler.toggleLight -- it takes the headlight branch only
-- when playerObj:getVehicle() is a real BaseVehicle, and ours never is. So without
-- this patch, every press of F in our cab would ALSO strobe the flashlight in the
-- driver's hands, which is exactly the sort of thing that reads as a bug.
--
-- We take F for the locomotive ONLY while seated, and hand it straight back the
-- moment the driver steps off. Patched on OnGameStart, not at load: the vanilla
-- handler is a global that may not exist yet when this file runs.
--------------------------------------------------------------------------
local function claimLightKey()
    -- Relaxed for the netcode (M4), like the four menus in M3: with RR_MPClient present
    -- the cab is live, so F belongs to the driver in it. Unchanged in solo/host.
    if RR.MP and RR.MP.blocked() and not RR.MPClient then return end   -- stood down: F stays vanilla's
    if not ItemBindingHandler or ItemBindingHandler.rrPatched then return end
    local vanillaToggleLight = ItemBindingHandler.toggleLight
    ItemBindingHandler.toggleLight = function(key)
        if RR.Ride and RR.Ride.current then return end   -- in the cab: F is the loco's headlight
        return vanillaToggleLight(key)
    end
    ItemBindingHandler.rrPatched = true
end
Events.OnGameStart.Add(claimLightKey)

--------------------------------------------------------------------------
-- "WALK HERE" (Y) INTERLOCK -- disable the click-to-walk command while seated.
--
-- Pressing Y is the vanilla "WalkTo" binding: Java IsoPlayer.checkWalkTo() fires
-- the Lua event OnPressWalkTo, whose vanilla handler
-- (ISWorldObjectContextMenu.onWalkTo) opens a walk-to cursor and queues an
-- ISWalkToTimedAction. That is a PATHFINDING/timed-action route, NOT input-driven
-- walking, so our setBlockMovement(true) doesn't stop it -- the driver would path
-- straight out of the cab and off the moving loco.
--
-- Wrapping the global onWalkTo (the way we take the F key) would NOT work here:
-- Events.OnPressWalkTo.Add captured the function by VALUE at load, so the event
-- keeps calling the original even after a reassignment. Instead we REMOVE the
-- vanilla handler and register a guard that no-ops while seated (Ride.current set)
-- and otherwise passes straight through. Silent by design: checkWalkTo triggers the
-- event EVERY tick Y is held (isKeyDownInWorld == held, not an edge), so any halo/
-- print here would spam. Patched on OnGameStart so the vanilla handler is already
-- registered (and ISWorldObjectContextMenu.onWalkTo still holds its reference).
--------------------------------------------------------------------------
local function claimWalkToKey()
    -- Relaxed for the netcode (M4), same reasoning as claimLightKey above.
    if RR.MP and RR.MP.blocked() and not RR.MPClient then return end   -- stood down: walk-to stays vanilla's
    if not ISWorldObjectContextMenu or ISWorldObjectContextMenu.rrWalkToPatched then return end
    local vanillaOnWalkTo = ISWorldObjectContextMenu.onWalkTo
    if not vanillaOnWalkTo then return end
    local function guardedOnWalkTo(worldobjects, item, playerNum)
        if RR.Ride and RR.Ride.current then return end   -- in the cab: no "walk here"
        return vanillaOnWalkTo(worldobjects, item, playerNum)
    end
    pcall(function() Events.OnPressWalkTo.Remove(vanillaOnWalkTo) end)
    Events.OnPressWalkTo.Add(guardedOnWalkTo)
    ISWorldObjectContextMenu.rrWalkToPatched = true
end
Events.OnGameStart.Add(claimWalkToKey)
--------------------------------------------------------------------------
-- ...AND THE SAME INTERLOCK AT THE CHOKE POINT, because the guard above covers
-- ONE of the ways in (defect (AM), owner 2026-08-27, beta run 3).
--
-- Report: "sitting in the locomotive, press walk-here and the character walks
-- around OUTSIDE her, while the mod still thinks he is in the cab -- zombies do
-- not attack him, the buttons still answer as if he were seated, and he gets
-- teleported to her after she drives off."
--
-- Every clause of that is one state: `Ride.current` is still set. He is not half
-- out of the cab, he is fully in it as far as every rule in this mod is concerned
-- -- the controls, the zombie shield, the seat claim, the return trip -- while his
-- BODY is somewhere else. That is worse than either being in or being out.
--
-- `claimWalkToKey` above swaps the handler on `OnPressWalkTo`, which is the Y KEY
-- and nothing else. The right-click route never touches `onWalkTo`: vanilla builds
-- `ISWalkToTimedAction` directly at TWENTY-ODD sites in
-- `ISWorldObjectContextMenu.lua` alone (962, 1043, 1357, 1568, 1593, 2196, 2215,
-- 2255, ... ), one per world action that has to walk you somewhere first. Guarding
-- the entry points is the losing enumeration game this project already refused once
-- for obstacle props -- and it would still leave every other mod's queue open.
--
-- So the interlock goes where they all meet. A timed action whose `isValid` is
-- false is dropped by `ISTimedActionQueue`, so this stops one already walking as
-- well as one about to start -- which matters, because the queue can be filled
-- before he sits down.
--
-- Deliberately NOT a blanket clear of his action queue: a seated driver has real
-- business with timed actions -- he reads the operating manual in that seat (Task
-- 2.I is built on it) and he sleeps there (Task 1.O). Refusing the ONE action that
-- moves him is the whole rule; refusing all of them would take the cab's own
-- features away with it.
--------------------------------------------------------------------------
local function claimWalkToAction()
    if ISWalkToTimedAction == nil or ISWalkToTimedAction.rrSeatGuarded then return end
    local vanillaIsValid = ISWalkToTimedAction.isValid
    if type(vanillaIsValid) ~= "function" then return end
    ISWalkToTimedAction.isValid = function(self, ...)
        -- Only the man in OUR cab. Everyone else in the world walks as before --
        -- this is a global vanilla class and a companion mod's NPC uses it too.
        if RR.Ride and RR.Ride.current and self and self.character == getPlayer() then
            return false
        end
        return vanillaIsValid(self, ...)
    end
    ISWalkToTimedAction.rrSeatGuarded = true
end
Events.OnGameStart.Add(claimWalkToAction)

--------------------------------------------------------------------------
-- Q IS THE HORN IN THE CAB: THE GESTURE RADIAL ("Emote") STAYS SHUT WHILE SEATED.
-- Vanilla opens it from ISEmoteRadialMenu.onKeyRepeat after a 450 ms hold, and its
-- only exemption is `not playerObj:getVehicle()` -- nil on our IsoAnimal.
--
-- THIS USED TO UNBIND THE KEY (addKeyBinding("Emote", 0 ...) on boarding, restored
-- on step-off), AND IT CAME BACK TWICE OVER (owner, 2026-09-25):
--   * MainOptions:apply -> saveKeys -> writeKey re-registers EVERY binding from the
--     options screen (MainOptions.lua:3742), "Emote" = Q included. The locomotive's
--     volume lives on that screen now (RR_SoundOptions), so opening Options in the
--     cab -- exactly where a player tunes the horn -- put the menu back.
--   * a second mountRecord without a step-off (the MP seat confirmation, REF's board
--     wrappers) saved the already-zero key as the "original", and the step-off then
--     unbound gestures for the rest of the session.
-- So nothing touches the player's key bindings any more. checkKey is looked up by
-- name on every key event (ISEmoteRadialMenu:200/217/241), so a wrapper answers all
-- three -- press, hold, release -- and the Shout callout with them, which the seated
-- setCanShout(false) already mutes.
--------------------------------------------------------------------------
local function claimEmoteKey()
    if ISEmoteRadialMenu == nil or ISEmoteRadialMenu.rrSeatGuarded then return end
    local vanillaCheckKey = ISEmoteRadialMenu.checkKey
    if type(vanillaCheckKey) ~= "function" then return end
    ISEmoteRadialMenu.checkKey = function(key, ...)
        if RR.Ride and RR.Ride.current then return false end
        return vanillaCheckKey(key, ...)
    end
    ISEmoteRadialMenu.rrSeatGuarded = true
end
claimEmoteKey()
Events.OnGameStart.Add(claimEmoteKey)


print("[Railroader] drive controls ready. E=board/leave (K debug leave) W/S=throttle R=reverser Space(hold)=brake F=headlight (Shift+F=cab light) RMB(hold)=look.")
print("[Railroader] every press of the starter logs its roll, its chance and the five factors behind it -- RR.Ride.startReport() prints the same without spending charge.")

RR = RR or {}
RR.Ride = Ride

return Ride
