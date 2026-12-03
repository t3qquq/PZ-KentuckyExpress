--***********************************************************************
-- Railroader / RR_SeatHold -- A SEATED BODY STANDS ON THE CAB FLOOR, AND GRAVITY IS TOLD
-- EVERY TICK THAT IT IS NOT FALLING.
--
-- WHY THIS FILE EXISTS (owner, 2026-09-14). The driver and every passenger were pinned at
-- the RAIL's z, i.e. at ground level under an 18-tile hull. Two symptoms, both of them the
-- same fact seen from outside: a timed action's progress bar (reading, eating) is drawn at
-- the body's screen point and hung under the locomotive, and in multiplayer the other
-- players saw a rider's LEGS sticking out beneath the frame. Body.seatWorld now lifts the
-- seat to the cab floor (RR_Body, SEAT_LIFT_FRAC -- measured off the mesh, in LEVELS).
--
-- A LIFTED CHARACTER FALLS, AND THE ENGINE IS RIGHT TO DROP HIM. IsoGameCharacter
-- .updateFalling (:9433-9474) integrates gravity on every update; an ordinary standing
-- character stays put only because getHeightAboveFloor() is 0. Raise him and the engine
-- accumulates lastFallSpeed, hangs him in the falling pose, lands him (DoLand -> fall
-- damage past noDamageThreshold, a drop of 0.5 of a level) and our next pin lifts him again:
-- the cycle the owner saw on 2026-09-08 with RR_SpikeF at z 0.2. The recipe that holds is
-- the one RailroaderExtendedFunction's walkway has used in game since its 0.97 calibration
-- (docs/ENGINE_NOTES.md, "A CHARACTER'S Z IS A FLOAT"): three z fields, and the fall state
-- killed, every frame.
--
-- WHERE IT HAS TO RUN, AND WHY A PIN ALONE IS NOT ENOUGH. updateFalling runs for THREE
-- different copies of a seated player and every one of them needs this:
--   * the LOCAL player (RR_Ride.pinRider / mountRecord), where the camera and the progress
--     bars are;
--   * every REMOTE player on an observer's client (RR_MPClient.pinOneRider): a remote
--     IsoPlayer goes updateInternal2 -> updateRemotePlayer -> return true -> super.update(),
--     and super.update() is where updateFalling lives -- so a remote rider falls on every
--     other screen too;
--   * the SERVER's copy (RR_ServerTrain.pinSeats), where damage is authoritative.
-- The reset is done AFTER the frame's updateFalling (our pins run from OnTick, which fires
-- after IsoWorld.update), so the next updateFalling always starts from lastFallSpeed 0: one
-- frame of gravity is 2.5 * dt^2 of a level (0.0007 at 60 fps) and our pin puts it back
-- before the render.
--
-- AND THAT ALONE WAS NOT ENOUGH IN SINGLEPLAYER, BECAUSE A FRAME IS NOT 1/60 s THERE (owner,
-- 2026-09-15: "during fast-forward in the cab I hear something like the character
-- falling"). updateFalling's dt is GameTime.getTimeDelta() = getMultiplier() / 0.8 / 60,
-- and the multiplier carries the speed button (SpeedControls: 5 / 20 / 40) times the
-- fpsMultiplier -- so at x40 and 60 fps ONE frame is 0.67 s of fall, at x40 and 30 fps
-- 1.33 s, and asleep (allPlayersAsleep -> 200 * 30/lockFPS) about 2.1 s. From rest, one
-- frame builds 5 * dt of speed -- past FallingConstants.isFallingThreshold (1.87, a
-- 0.35-level drop) from dt 0.37 s, i.e. the falling pose at x20 below ~54 fps -- and drops
-- 2.5 * dt^2, which past dt 0.61 s is more than the 0.92 we stand him at, i.e. a LANDING on
-- every frame at x40, and at impact 2 * h / dt it is a DAMAGING one up to dt 0.82 s. Zeroing the speed between
-- frames cannot help a fall that happens inside one. The engine even says so on its own:
-- IsoPlayer.updateInternal2:2079 drops the game back to x1 whenever the player is falling.
--
-- SO IN THE LOCAL PLAYER'S OWN UPDATE GRAVITY IS SWITCHED OFF, NOT FOUGHT: suspend() sets
-- the `climbing` flag, and IsoGameCharacter.shouldBeFalling (:9487) returns false for a
-- climbing character -- no integration, no DoLand (:2390), no landing damage (:2415). It is
-- set from OnPlayerUpdate, which fires inside IsoPlayer.updateInternal2 (:2259), BEFORE
-- super.update() runs updateFalling (:8942), and release() takes it off from OnTick, which
-- fires after IsoWorld.update and BEFORE the render. The window matters: the flag is also
-- read by the RENDERER (FBORenderCell :359/:1811/:1870, IsoGridSquare :8911 and
-- IsoCell.GetEffectivePlayerRoomId :1306 all cut away non-floor objects around a climbing
-- player), and the render never sees it. One vanilla check DOES: autoDrink() skips a
-- climbing character (:11571), and calculateStats -> updateThirst -> autoDrink runs INSIDE
-- the flagged window (IsoGameCharacter.update :9083, after updateFalling :8942) -- so the
-- automatic sip from a water bottle never happened in the cab (owner, in game 2026-09-20;
-- this note said NOT VERIFIED for five days). release() hands the call back; see AUTO_DRINK
-- below. The remote and server copies do not need this --
-- fast-forward and the sleep multiplier are singleplayer-only (getMultiplier's own guards),
-- and the fpsMultiplier clamp at 5 keeps a multiplayer frame under 0.084 s.
--
-- AND THE STEP-OFF IS THE DANGEROUS MOMENT, NOT THE RIDE. A body let go of at the cab floor
-- falls 0.92 of a level, lands at 3.0 iso units/s against a noDamageThreshold of 2.24 --
-- i.e. getting out of the cab would HURT. ground(p) puts z back on the level floor with the
-- fall state cleared, and every path that releases a seat calls it (RR_Ride.placePlayerBeside,
-- the server's pinSeats when a player leaves the seat map, RR_MPClient for a remote body the
-- same way, and the seat-return trip, which is sent at floor level because the seat is not
-- his until the auto-mount a second later).
--
-- WHAT IS DELIBERATELY NOT COPIED FROM THE WALKWAY RECIPE: setKnockedDown(false),
-- setOnFloor(false), setbClimbing(false), setIgnoreMovement(false) and the AI bounce to
-- IdleState. A man on a walkway is WALKING and those keep his walk animation alive; a seated
-- rider is setBlockMovement-ed, and forcing ignoreMovement false every frame would stand on
-- vanilla timed actions that set it themselves -- the exact actions whose progress bars are
-- the point of this change. If a fall pose is ever seen while seated, that bounce is the next
-- lever, and RR.SeatHold.report() says whether the engine thinks he is falling.
--
-- Every method below was read in the decompile before it was written (hard rule 1):
--   setbFalling IsoGameCharacter:4112 · setFallTime :4096 · setLastFallSpeed :4104 ·
--   clearFallDamage :2381 · setLlz :2776 · setLastZ (IsoMovingObject) · isFalling :1098 ·
--   getHeightAboveFloor :9502
-- Engine calls through pcall(f, arg) on named functions only: this runs per rider per tick
-- on three sides, and a per-frame closure is what the v1.0.1 pass went round deleting.
--***********************************************************************

RR = RR or {}

local Hold = {}
RR.SeatHold = Hold

-- Live knob: false = pin the body at the lifted z and let gravity have it (the 2026-09-08
-- spike's behaviour, for an A/B). The LIFT itself is RR.Body.SEAT_LIFT_FRAC.
Hold.enabled = true

-- A z this close under an integer is the integer: float noise must never floor a body on
-- level 1 down to level 0.
local Z_EPS = 1e-4

local function zeroFall(p)
    p:setbFalling(false)
    p:setFallTime(0)
    p:setLastFallSpeed(0)
    p:clearFallDamage()
end

local function holdZ(p, z)
    p:setLastZ(z)
    p:setLlz(z)
end

local function readZ(p) return p:getZ() end
local function writeZ(p, z) p:setZ(z) end

-- hold(p, z): call right after the caller has written the seat position (its own setZ or
-- setForce*). Stamps the two z fields updateFalling and DoLand measure from, and kills the
-- fall state, so the next update cannot build a fall out of this one.
function Hold.hold(p, z)
    if not p or not Hold.enabled then return end
    if z then pcall(holdZ, p, z) end
    pcall(zeroFall, p)
end

-- suspend(p) / release(): gravity off for the LOCAL player's own update, and back on before
-- the render (see the header: a fast-forward frame is a whole fall long). Only the object
-- suspend() actually flagged is released, so a character we never touched keeps whatever
-- climbing state the engine gave him. Live knob: SUSPEND_GRAVITY = false for an A/B (the
-- fall sounds during fast-forward come back).
Hold.SUSPEND_GRAVITY = true
Hold._suspended = nil

local function climbOn(p)  p:setbClimbing(true)  end
local function climbOff(p) p:setbClimbing(false) end

-- THE SIP THE FLAG TOOK AWAY, GIVEN BACK (owner, in game 2026-09-20: auto-drink did nothing in
-- the cab and came back on stepping off). Verified in the decompile: the flagged window is
-- OnPlayerUpdate (IsoPlayer:2259) .. OnTick, and IsoGameCharacter.update runs calculateStats
-- (:9083) -> updateThirst -> autoDrink() (:10326) INSIDE it, where autoDrink's own guard list
-- ends on `!this.isClimbing()` (:11571). So every frame we suspended gravity, vanilla skipped
-- its sip. autoDrink() is public on an exposed class and carries every other vanilla guard
-- itself (the player's option, asleep, aiming, the AutoDrink hook, thirst > 0.1, and
-- `!GameClient.client` -- on a server the SERVER's copy drinks, and that copy is never
-- flagged), so release() makes the one call vanilla would have made, with the flag off.
-- Only for a body we actually flagged: with SUSPEND_GRAVITY off vanilla's own call ran, and
-- a second one here would be a second sip. Live knob: AUTO_DRINK = false = the defect.
Hold.AUTO_DRINK = true
Hold.sips = 0          -- calls handed back this session (report())
local function sip(p) p:autoDrink() end

function Hold.suspend(p)
    if not p or not Hold.enabled or not Hold.SUSPEND_GRAVITY then return end
    if pcall(climbOn, p) then Hold._suspended = p end
end

function Hold.release()
    local p = Hold._suspended
    if not p then return end
    Hold._suspended = nil
    pcall(climbOff, p)
    if Hold.AUTO_DRINK and pcall(sip, p) then Hold.sips = Hold.sips + 1 end
end

-- THE SAVE THUMBNAIL RENDERS THE WORLD INSIDE THE PLAYER'S UPDATE (owner, console 2026-11-09:
-- one NPE in FBORenderCutaways.CalculatePointsOfInterest on waking up on the caboose bunk).
-- Waking up saves the game from IsoGameCharacter.updateInternal -> processWakingUp ->
-- SleepingEvent.wakeUp -> GameWindow.save, and save() renders SavefileThumbnail.create there,
-- i.e. INSIDE our flagged window, before OnTick lets go. Since the vertical-ladder update
-- (42.21) the cutaway pass reads getClimbData().targetGridSquare whenever isClimbing() is
-- true, and ours is a flag with no climb behind it, so the field is null. That field is a bare
-- public field of ClimbState$ClimbData with no setter (live jar) -- unreachable from Lua. But
-- save() fires 'OnSave' immediately before the thumbnail, so the flag is let go there. Safe:
-- updateFalling has already run this frame (it precedes processWakingUp), and the next
-- OnPlayerUpdate suspends again before the next fall step. Live knob: RELEASE_ON_SAVE.
Hold.RELEASE_ON_SAVE = true
Hold.saveReleases = 0  -- times the flag was let go for a save this session (report())
function Hold.onSave()
    if not Hold.RELEASE_ON_SAVE or not Hold._suspended then return end
    Hold.release()
    Hold.saveReleases = Hold.saveReleases + 1
end
if Events and Events.OnSave and Events.OnSave.Add then Events.OnSave.Add(Hold.onSave) end

-- floorZ(z) -> the level a body at z is standing on. Pure; shared with the tests.
function Hold.floorZ(z)
    return math.floor((tonumber(z) or 0) + Z_EPS)
end

-- ground(p): a seat has just been let go of. Put the body on the floor of the level it is
-- on, with nothing left in it that updateFalling could turn into a landing.
function Hold.ground(p)
    if not p then return end
    local ok, z = pcall(readZ, p)
    if not ok or type(z) ~= "number" then return end
    local g = Hold.floorZ(z)
    if z ~= g then pcall(writeZ, p, g) end
    pcall(holdZ, p, g)
    pcall(zeroFall, p)
end

-- THE SEATED POSE -- SPIKE C (Task 3.G G-2, owner 2026-10-30; NOT YET IN GAME, GAME RESTART).
-- A mod cannot add an action STATE (ActionGroup.load reads only the game's own
-- media/actiongroups), but it CAN add an anim NODE to an existing one: AnimationSet.Load and
-- AnimState.Parse walk game AND mod files (ZomboidFileSystem.resolveAll*). So
-- media/AnimSets/player/idle/RR_CabSeated.xml (and aim/RR_CabSeatedAim.xml, for the free-look
-- camera's isAiming) play vanilla's chair loop Bob_SatChair -- the clip vanilla's furniture sit
-- uses, its pelvis at chair height above the root -- whenever this variable is true, and
-- m_ConditionPriority 20 makes the node win over every vanilla node of that state
-- (AnimNode.compareSelectionConditions). No object, no PlayerSitOnFurnitureState, so neither
-- the zombie stand-up rule nor a loaded square applies; the man is drawn at HIS z.
-- Live knob: SEAT_ANIM = false = stand as before (and clears the variable on the next pin).
-- THE CLIP IS LIFTED (owner, 2026-11-02: "he sits below the chair"): the nodes play RR_CabSit, vanilla's
-- Bob_SatChair with Bip01 raised 0.2353 model units = 0.353 tiles (tools/make_cab_sit_anim.py carries
-- the measurement: her cushion at mesh Z 2.827, the clip's seat 0.362 tiles over its root, his z clamped
-- at 0.92). Z itself cannot go up -- math.floor(z) of every cab system would leave the level.
-- AND ONLY ON A CHAIR: seat 0 (the engineer's) and seat 1 (the fireman's) are chairs of one height; seats
-- 2..5 are free floor (RR_Body.PASSENGER_MESH), where a lifted sitter would hang in the air, so they stand.
Hold.SEAT_ANIM = true
Hold.CHAIR_SEATS = 1      -- the highest seat index that is a chair
function Hold.onChair(seat) return (seat or 0) <= Hold.CHAIR_SEATS end
Hold.SEAT_VAR = "RR_CabSeated"
local function setSeatVar(p, on) p:setVariable(Hold.SEAT_VAR, on) end
-- THE STANDING PASSENGER (owner, 2026-11-04, MP VP1 finding 6): seats 2..5 stand on free floor at the
-- same clamped z, ~0.19 tiles under her cab floor. RR_CabStanding.xml plays RR_CabStand (vanilla's
-- Bob_Idle lifted by that much, tools/make_cab_sit_anim.py --stand) while this variable is true.
-- Knob STAND_ANIM = false = feet in the floor as before.
Hold.STAND_ANIM = true
Hold.STAND_VAR = "RR_CabStanding"
local function setStandVar(p, on) p:setVariable(Hold.STAND_VAR, on) end
-- THE STRAY WATCH (2026-11-04, the per-frame toll): unseatStray below re-reads both variables on every
-- player update of a man out of the seat. Only these two functions ever turn a pose on, so it reads
-- only for STRAY_WATCH updates after the last time one of them did -- the moment of leaving, which is
-- where the 2026-11-02 stray came from -- and not for the rest of the session on the whole map.
Hold.STRAY_WATCH = 600
Hold._strayWatch = 0
-- seatAnim(p, false) takes BOTH poses off (every "he left the seat" path calls it).
function Hold.seatAnim(p, on)
    if not p then return end
    Hold._strayWatch = Hold.STRAY_WATCH
    pcall(setSeatVar, p, (on == true) and Hold.SEAT_ANIM == true)
    if on ~= true then pcall(setStandVar, p, false) end
end
-- cabPose(p, seat): the pose for a man in seat `seat` of her cab -- seated on a chair, standing
-- (lifted onto the floor) anywhere else. Called every frame by the pins, like seatAnim.
function Hold.cabPose(p, seat)
    if not p then return end
    Hold._strayWatch = Hold.STRAY_WATCH
    local chair = Hold.onChair(seat)
    pcall(setSeatVar, p, chair and Hold.SEAT_ANIM == true)
    pcall(setStandVar, p, (not chair) and Hold.STAND_ANIM == true)
end

-- unseatStray(p): a man who is NOT in a seat must not be drawn sitting (owner, 2026-11-02: out through
-- a cab door by the W3 bar he stood on the landing still seated). Ride.dismount clears the variable;
-- this re-reads it every frame he is out of the seat and clears it again if anything left it set, and
-- says so the first times -- which names the cause the next time it happens. Counted in report().
Hold.strayCleared = 0
local function readSeatVar(p) return p:getVariableBoolean(Hold.SEAT_VAR) end
local function readStandVar(p) return p:getVariableBoolean(Hold.STAND_VAR) end
local function readState(p) return p:getActionStateName() end
function Hold.unseatStray(p)
    if not p then return false end
    if (Hold._strayWatch or 0) <= 0 then return false end
    Hold._strayWatch = Hold._strayWatch - 1
    local okS, st = pcall(readStandVar, p)
    if okS and st then pcall(setStandVar, p, false) end   -- the lifted stance, silently
    local ok, on = pcall(readSeatVar, p)
    if not (ok and on) then return false end
    pcall(setSeatVar, p, false)
    Hold.strayCleared = Hold.strayCleared + 1
    if Hold.strayCleared <= 5 then
        local oks, st = pcall(readState, p)
        print("[Railroader] seat hold: the seated pose was still on with nobody in a seat -- cleared"
              .. " (action state " .. tostring(oks and st) .. ", #" .. Hold.strayCleared .. ")")
    end
    return true
end

-- The instrument: what the ENGINE says about the local player, not what we wrote. A
-- seated rider must read `falling=false` with fallTime and lastFallSpeed near zero and a
-- heightAboveFloor equal to the seat lift. Anything else is this file losing.
local function readFall(p)
    return p:getZ(), p:getHeightAboveFloor(), p:isFalling(), p:getFallTime(), p:isbFalling()
end
function Hold.report()
    local p = getPlayer and getPlayer()
    print("[Railroader] seat hold: enabled=" .. tostring(Hold.enabled)
          .. "  seated=" .. tostring(RR.Ride and RR.Ride.current ~= nil))
    if not p then print("  (no player)"); return end
    local ok, z, haf, falling, ft, bf = pcall(readFall, p)
    if not ok then print("  the engine would not answer: " .. tostring(z)); return end
    print(string.format("  z=%.3f  heightAboveFloor=%.3f  isFalling=%s  bFalling=%s  fallTime=%.3f",
          z or -1, haf or -1, tostring(falling), tostring(bf), ft or -1))
    local okv, sv = pcall(p.getVariableBoolean, p, Hold.SEAT_VAR)
    local oks, st = pcall(p.getActionStateName, p)
    print("  seated pose (spike C): SEAT_ANIM=" .. tostring(Hold.SEAT_ANIM)
          .. "  " .. Hold.SEAT_VAR .. "=" .. tostring(okv and sv)
          .. "  action state=" .. tostring(oks and st)
          .. "  (the node plays in 'idle' and 'aim'; any other state is drawn as vanilla's)"
          .. "  cleared out of a seat: " .. tostring(Hold.strayCleared))
    print("  auto-drink handed back after the gravity suspension: " .. tostring(Hold.AUTO_DRINK)
          .. "  calls this session=" .. tostring(Hold.sips)
          .. "  (0 while seated in singleplayer = the sip is being skipped)")
    print("  flag let go for a save (thumbnail render): " .. tostring(Hold.RELEASE_ON_SAVE)
          .. "  times=" .. tostring(Hold.saveReleases))
    if RR.Body and RR.Body.seatOffset then
        local _, _, lift = RR.Body.seatOffset(0.7)
        print(string.format("  cab-floor lift (size 0.7) = %.3f of a level; ceiling %.2f",
              lift or 0, RR.Body.SEAT_Z_MAX or -1))
    end
end

print("[Railroader] RR_SeatHold.lua: loaded OK (riders stand on the cab floor, not under it)")

return Hold
