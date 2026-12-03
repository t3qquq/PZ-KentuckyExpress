--***********************************************************************
-- Railroader / RR_LocoWalkClient -- WALKING ON A STANDING LOCOMOTIVE (Task 3.H stage W2, singleplayer;
-- docs/LOCO_WALK_DESIGN.md). The adapter over the pure RR_LocoWalk.
--
-- THE OWNER'S RULES FOR W2 (2026-11-01):
--   * on and off her by the four CORNER LADDERS only, walked on as the caboose's stairs are (owner:
--     "just walk on, like the caboose") -- a man is on her the moment his centre stands in a ladder's
--     mouth at ground height (RR_LocoWalk.standOn, with a small hysteresis so the foot does not flicker);
--     walking out past a mouth puts him back on the ground. Her old E boarding from the ground beside the
--     hull (RR_Ride.MOUNT_REACH) is GONE where this file runs;
--   * the cab is NOT walked: E at a door, standing on that door's landing = SEATED at once (singleplayer:
--     the driver's seat, through RR_Ride.board -- the boarding bar and the door's slam as before);
--   * out = the cab radial's "Leave by the front door" / "Leave by the rear door" (RR_CabMenu), which puts
--     him on that door's landing (RR_LocoWalk.doorStep) via RR_Ride.dismount -> leaveBy;
--   * standing on her he is held at the zone's height (deck 0.695 lvl, landings 0.985, the steps and the
--     ladders as ramps) by RR_SeatHold, gravity switched off for his own update, as on the caboose; the
--     hull keep-out (RR_Collider) leaves him alone (exempt); her sight walls are not laid while he is on
--     her (RR_SightWall.occupied); the cut-away measures her HOODS, not her hull, for a man on her;
--   * she MOVES -- W4 (owner, 2026-11-02): he WALKS on her. Whatever moved him since our last write is his
--     own step, measured in the pose he was last written on (c.lastPose) and walked in her frame, then
--     written on the pose she has now -- by the tick and again right after her pose (RR_TrainEntity ->
--     pinFor, the rider-camera lesson), one function (W.step) so either order inside a frame is right. His
--     facing turns with her through a node (RR_LocoWalk.turnWith). Taken on from the ground only below
--     RR_LocoWalk.C.BOARD_V (3 m/s, "at a walk"); OFF a moving loco = the boxcar's 5c-2 jump (a landing
--     clear of every train, the light roll under JUMP_V, vanilla's car crash over it): walking out of a
--     ladder's mouth, or E HELD anywhere on her (a tap says "hold E"); no clear landing = refused out loud
--     and he stays on. A full stop under him hurts him by the car-crash rule with no cab round him
--     (hurtOnStop, from RR_TrainEntity.crewHurt). Leaving the cab by a door while she rolls changes NOTHING
--     on the control stand (owner): she keeps her notch, reverser and brake (keepsControls, read by
--     RR_Ride.dismount), and back in the seat he drives on from them. Fast-forward snaps to 1x while he
--     stands on a moving loco. Knob MOVING = false: the W2 rule (pinned, the courtesy stop, controls zeroed);
--   * MULTIPLAYER (W7, owner 2026-11-02; LOCO_WALK_DESIGN §11): the same walk on a connected client -- his
--     client owns his body -- in the pose this client DRAWS her at (rec.renderPose), re-projected right after
--     it in RR_MPClient's render pass (pinFor). The server cannot see his height (a player's z is a byte on
--     the wire), so this client CLAIMS it: `locodeck { id, u, w }` on a change, ~5 Hz while she moves, every
--     2 s at a stand, `{}` when he steps off (RR_ServerLocoWalk re-measures, latches, carries his copy, spares
--     him the crush). Off a moving loco the server prices the jump (`locojump` -> `cardeckfall`), and a full
--     stop under him is the server's too (`lococrash`). Knob MP = false: the old ground boarding there.
--
--   RR.LocoWalkClient.report()    where he is on her, in her frame, and what holds him
--   RR.LocoWalkClient.enabled     live knob; false = nobody walks on her (a man on her is let down)
--***********************************************************************

RR = RR or {}
local W = {}
RR.LocoWalkClient = W

W.enabled = true
W.DOOR_REACH = 0.9         -- tiles from a doorway's middle the E test reaches (RR_LocoWalk.doorAt)
W.LEAVE_DEFAULT = "R"      -- a way out nobody named (E in the seat, K, the pad): door R, the one beside
                           --   the engineer's chair -- unless he came in by the other (rec._doorIn)
W.V_STAND = 0.05           -- m/s: at or below this she stands and he walks; above it he is pinned
W.TELEPORT_U = 12          -- tiles off her centre along / across that mean he is not on her any more
W.TELEPORT_W = 5
W.MP = true                -- W7, live: the walk on a connected client too (false = the old ground boarding there)
W.CLAIM_MIN_MS = 250       -- W7: at most one claim this often on a change (a ladder's foot can flip)
W.CLAIM_MOVING_MS = 200    -- W7: ~5 Hz while she moves (his point changes; the server carries his copy there)
W.CLAIM_BEAT_MS = 2000     -- W7: at a stand, a heartbeat (a lost packet, a server restart)
W.MOVING = true            -- W4, live: he walks on a MOVING loco; false = the W2 rule (pinned where he stood,
                           --   leaving the cab brakes her to a stand first, the controls zeroed on the step-off)
W.HOLD_MS = 500            -- E held this long on a moving loco jumps off (vanilla's own press/hold split)
W.HURT_PROTECTION = 1.0    -- a full stop under a man on her walkway: no cab round him (owner); nil = the cab's
W.NOROOM_MS = 2000         -- real ms between two "no clear ground" halos (walking into a mouth retries every tick)
W.cur = nil                -- { rec, g, lu, lw, zone, lastPose, ride = {u, w} }
W.hold = nil               -- { t0 } while E is held on a moving loco
W.counts = { on = 0, off = 0, seated = 0, leftBy = 0, pinned = 0, refusedDoor = 0,
             onMoving = 0, jumps = 0, jumpsRefused = 0, hurt = 0, turned = 0, holdTaps = 0 }

local function LW() return RR.LocoWalk end
-- poseOf(rec): the pose she is DRAWN at -- in singleplayer her tick's lastPose; on a connected client the
-- render pass's renderPose (lastPose there is the logic pose, which a remote record's interpolation leads)
local function poseOf(rec)
    if not rec then return nil end
    if RR.MPClient and rec.renderPose then return rec.renderPose end
    return rec.lastPose
end
W.poseOf = poseOf
local function mpOn() return RR.MPClient ~= nil end

-- walkable(): does this process run the walk? Singleplayer (and a co-op host's process, which owns her
-- like singleplayer does). NOT a connected client: there her body is the server's and walking is W7.
function W.walkable()
    if not (W.enabled and LW()) then return false end
    if RR.MPClient then return W.MP == true end
    if RR.MP and RR.MP.blocked and RR.MP.blocked() then return false end
    return true
end

local function say(fmt, ...)
    print("[Railroader] loco walk: " .. string.format(fmt, ...))
end

local function animalSize(a) return a:getAnimalSize() end
local function sizeOf(rec)
    if rec and rec.animal then
        local okS, s = pcall(animalSize, rec.animal)      -- no closure: this runs every tick
        if okS and type(s) == "number" then return s end
    end
    return 0.7
end

function W.geomOf(rec)
    return LW().geom(sizeOf(rec))
end

local function copyPose(src, dst)
    dst = dst or {}
    dst.x, dst.y, dst.z, dst.dirX, dst.dirY = src.x, src.y, src.z, src.dirX, src.dirY
    return dst
end

local function speedOf(rec)
    return math.abs(tonumber(rec and rec.drive and rec.drive.v) or 0)
end
local function standing(rec)
    if rec.derailed then return true end
    return speedOf(rec) <= W.V_STAND
end
W.standing = standing
-- walksMoving(): the W4 rule is on (the walk runs here and the knob is on)
function W.walksMoving() return W.MOVING == true and W.walkable() end
-- takesOn(rec): she may take a man on from the ground -- standing, or (W4) rolling at a walk
local function takesOn(rec)
    if standing(rec) then return true end
    return W.MOVING == true and LW().mayTakeOn(speedOf(rec))
end

local function alive(rec)
    if not (rec and rec.animal and poseOf(rec)) then return false end
    for _, e in ipairs((RR.TrainEntity and RR.TrainEntity.active) or {}) do
        if e == rec then return true end
    end
    return false
end

-- writing the player
local function writeXY(p, x, y)
    p:setX(x); p:setY(y)
    p:setNextX(x); p:setNextY(y)
end
local function writeLast(p, x, y) p:setLastX(x); p:setLastY(y) end
local function writeZ(p, z) p:setZ(z) end
local function writeFace(p, dx, dy) p:setForwardDirection(dx, dy) end
local function readFace(p)
    local v = p:getForwardDirection()
    return v:getX(), v:getY()
end
local function keyE() return Keyboard.isKeyDown(Keyboard.KEY_E) end
local function nowMs() return getTimestampMs and getTimestampMs() or 0 end
local function halo(p, key, fallback, bad)
    local s = getText and getText(key) or nil
    if not s or s == "" or s == key then s = fallback end
    if not (p and HaloTextHelper) then return end
    local f = bad and HaloTextHelper.addBadText or HaloTextHelper.addText
    if f then pcall(f, p, s) end
end

local function place(p, x, y, z, noSlide)
    if math.abs(x - p:getX()) > 1e-4 or math.abs(y - p:getY()) > 1e-4 then
        pcall(writeXY, p, x, y)
        if noSlide then pcall(writeLast, p, x, y) end
    end
    pcall(writeZ, p, z)
    if RR.SeatHold then RR.SeatHold.hold(p, z) end
end

-- standAt(p) -> rec, g, pose, lu, lw, rect: the locomotive whose walkable zone he stands in, at its
-- height, standing -- or (W4) rolling under BOARD_V; nil otherwise
function W.standAt(p)
    if not (p and LW()) then return nil end
    local px, py, pz = p:getX(), p:getY(), p:getZ() or 0
    for _, rec in ipairs((RR.TrainEntity and RR.TrainEntity.active) or {}) do
        local pose = rec.animal and poseOf(rec)
        if pose and takesOn(rec) then
            local g = W.geomOf(rec)
            local lu, lw = LW().toLocal(pose, px, py)
            if math.abs(lu) < W.TELEPORT_U and math.abs(lw) < W.TELEPORT_W then
                local r = LW().standOn(g, lu, lw, pz - (pose.z or 0))
                if r then return rec, g, pose, lu, lw, r end
            end
        end
    end
    return nil
end

-- exempt(p): the hull keep-out must not touch a man on her (it would throw him off the walkway the
-- first tick: her bbox is exactly where he stands) -- nor one stepping into a ladder's mouth before the
-- tick has taken him on (the clamp would push him off the bottom rung)
function W.exempt(p)
    if p == nil or p ~= getPlayer() then return false end
    if W.cur ~= nil then return true end
    return W.walkable() and W.standAt(p) ~= nil
end

-- onHer(rec) -> true while the local player stands on that locomotive (RR_SightWall.occupied asks)
function W.onHer(rec)
    local c = W.cur
    return c ~= nil and (rec == nil or c.rec == rec)
end

function W.enter(rec, g, lu, lw, why)
    W.cur = { rec = rec, g = g, lu = lu, lw = lw, lastPose = copyPose(poseOf(rec)) }
    W.counts.on = W.counts.on + 1
    if not standing(rec) then W.counts.onMoving = W.counts.onMoving + 1 end
    -- W7: getting on is claimed at once (out of a door at speed the crush must not find his copy first)
    if mpOn() then W.mpClaimNow(getPlayer(), why) end
    say("on her (%s) at u=%.2f w=%.2f%s", tostring(why), lu, lw,
        standing(rec) and "" or string.format(" -- she is rolling at %.1f m/s", speedOf(rec)))
end

function W.leave(why, ground)
    local p = getPlayer()
    W.cur = nil
    W.hold = nil
    if mpOn() and p and why ~= "jumped" then W.mpClaimNow(p, why) end
    W.counts.off = W.counts.off + 1
    if ground and p and RR.SeatHold then RR.SeatHold.ground(p) end
    say("off her (%s)", tostring(why))
end

-- pin(p, pose): the W2 rule (knob MOVING off): a man standing on a MOVING locomotive, re-projected on
-- the pose she has now, at the point he stood
function W.pin(p, pose)
    local c = W.cur
    if not (c and c.ride and pose) then return end
    local x, y = LW().toWorld(pose, c.ride.u, c.ride.w)
    local z = (pose.z or 0) + LW().standZ(c.g, c.ride.u, c.ride.w)
    place(p, x, y, z, true)
    c.lastPose = copyPose(pose, c.lastPose)
end

-- turnFace(p, p0, p1): his facing turned by her turn from p0 to p1 (W4: he turns with her)
local function turnFace(p, p0, p1)
    if not (p0 and p1) then return end
    if math.abs((p0.dirX or 0) - (p1.dirX or 0)) < 1e-7 and math.abs((p0.dirY or 0) - (p1.dirY or 0)) < 1e-7 then return end
    local okF, fx, fy = pcall(readFace, p)
    if not (okF and fx and fy) then return end
    local nx, ny = LW().turnWith(fx, fy, p0, p1)
    pcall(writeFace, p, nx, ny)
    W.counts.turned = W.counts.turned + 1
end

-- jumpOff(p, rec, side, u, why) -> true when he stepped off a MOVING loco (W4, the boxcar's 5c-2): put
-- down beside her plating on that flank, on ground no train will sweep in the next JUMP_SWEEP_S, and
-- priced by her speed (RR_CarInteriorClient.landJump: the light roll under JUMP_V, vanilla's car crash with
-- delta-v = her speed and no cab over it). No clear landing: refused out loud, he stays on her.
local jumpPose = {}
function W.jumpOff(p, rec, side, u, why)
    local c = W.cur
    if not (c and p and rec and poseOf(rec)) then return false end
    local v = speedOf(rec)
    local Cl = RR.CarInteriorClient
    local pose = copyPose(poseOf(rec), jumpPose)
    local check = nil
    if Cl and Cl.landClear and (Cl.JUMP_CHECK ~= false) then
        local t = { pose = pose }
        check = function(cu, cw) return Cl.landClear(t, cu, cw) end
    end
    local ju, jw = LW().jumpSpot(c.g, side, u, check)
    if not ju then
        W.counts.jumpsRefused = W.counts.jumpsRefused + 1
        local now = nowMs()
        if not W._noRoomAt or now - W._noRoomAt >= W.NOROOM_MS then
            W._noRoomAt = now
            halo(p, "IGUI_RR_CarJumpNoRoom", "No clear ground to jump to here - the train would run you over", true)
            say("jump off her REFUSED (%s): no clear ground beside her at %.1f m/s", tostring(why), v)
        end
        return false
    end
    local x, y = LW().toWorld(pose, ju, jw)
    local ctx = Cl and Cl.fallCtx and Cl.fallCtx(p) or nil      -- read BEFORE the move: running is his state now
    W.leave(why, false)
    pcall(writeXY, p, x, y)
    pcall(writeLast, p, x, y)
    if RR.SeatHold then RR.SeatHold.ground(p) end
    W.counts.jumps = W.counts.jumps + 1
    if mpOn() then
        -- W7d: the SERVER prices it (his body damage is the server's): a step staggers now and the answer
        -- (cardeckfall -> RR_CarInteriorClient.serverFall) may turn it into the fall; a crash goes down at once
        local crash = RR.CarInterior and RR.CarInterior.jumpKind and RR.CarInterior.jumpKind(v) == "crash"
        if Cl then
            if crash and Cl.knockDown then Cl.knockDown(p) elseif Cl.stagger then Cl.stagger(p) end
        end
        pcall(sendClientCommand, p, "RailroaderMP", "locojump", { id = rec.id, run = ctx and ctx.running == true,
              sprint = ctx and ctx.sprinting == true })
        say("jumped off her (%s) at %.1f m/s: the server prices it", tostring(why), v)
        return true
    end
    local dmg = (Cl and Cl.landJump) and Cl.landJump(p, v, "jumped off a moving locomotive", ctx) or nil
    say("jumped off her (%s) at %.1f m/s, %s flank: %s", tostring(why), v, side < 0 and "right" or "left",
        dmg and string.format("car-crash damage %.1f", dmg) or "the light step")
    return true
end

-- step(p, rec): ONE step of the man on her. Whatever moved him since our last write is HIS step (his own
-- input, between our ticks), measured in the pose he was last written on (c.lastPose), walked in her
-- frame (RR_LocoWalk.walk) and written on the pose she has NOW (rec.lastPose). Called by the tick and,
-- while she moves, again by pinFor right after her pose -- the second call of a frame finds no step and
-- only re-projects, so the order of the two inside a frame does not matter.
function W.step(p, rec)
    local c = W.cur
    local pose = poseOf(rec)
    local lp = c.lastPose or pose
    local lu, lw = LW().toLocal(lp, p:getX(), p:getY())
    -- a teleport (the O key, a death, a load elsewhere) is not a walk: let go, no drop
    if math.abs(lu) > W.TELEPORT_U or math.abs(lw) > W.TELEPORT_W then
        W.leave("no longer anywhere near her", false)
        return
    end
    local moving = not standing(rec)
    if moving and not W.MOVING then
        if not c.ride then
            local pu, pw = LW().ridePin(c.g, c.lu or lu, c.lw or lw)
            c.ride = { u = pu, w = pw }
            W.counts.pinned = W.counts.pinned + 1
            say("she moved off: pinned at u=%.2f w=%.2f (RR.LocoWalkClient.MOVING is off)", pu, pw)
        end
        W.pin(p, pose)
        return
    elseif c.ride then
        c.lu, c.lw = c.ride.u, c.ride.w
        c.ride = nil
        say("walking again")
    end
    local nu, nw, exit, q = LW().walk(c.g, c.lu or lu, c.lw or lw, lu, lw, false, false)
    if exit == "ground" then
        if not moving then W.leave("walked down a ladder", true); return end
        -- W4: off a ladder's mouth at speed is a jump, never a free walk-off
        if W.jumpOff(p, rec, LW().jumpSide(nw), nu, "walked off a ladder") then return end
        nu, nw = c.lu or lu, c.lw or lw                 -- refused: held on the tread he stood on
        q = LW().zoneOf(c.g, nu, nw, false, false)
    end
    local x, y = LW().toWorld(pose, nu, nw)
    place(p, x, y, (pose.z or 0) + LW().standZ(c.g, nu, nw), moving)
    if moving then turnFace(p, lp, pose) end
    c.lu, c.lw, c.zone = nu, nw, q and q.id
    c.lastPose = copyPose(pose, c.lastPose)
end

-- pinFor(rec): RR_TrainEntity's tick, right after her pose and the seated driver's pin -- the man on
-- her walkway is written on the pose she was JUST given (the rider-camera lesson: a write a tick early
-- jitters along the line of travel by v*dt)
function W.pinFor(rec)
    local c = W.cur
    if not (c and c.rec == rec and poseOf(rec)) then return end
    if standing(rec) and not c.ride then return end      -- standing: the tick walks him, nothing to carry
    local p = getPlayer()
    if p then W.step(p, rec) end
end

-- tickHold(p): E held on a moving loco (W4). Past HOLD_MS: he jumps off the flank he stands on. Let go
-- sooner: a tap -- told to hold it (a key that does nothing reads as a broken key).
function W.tickHold(p)
    local h = W.hold
    if not h then return end
    local c = W.cur
    if not (c and W.walksMoving()) or standing(c.rec) then W.hold = nil; return end
    local okK, down = pcall(keyE)
    if okK and down then
        if nowMs() - h.t0 >= W.HOLD_MS then
            W.hold = nil
            W.jumpOff(p, c.rec, LW().jumpSide(c.lw), c.lu or 0, "jumped off her walkway")
        end
        return
    end
    W.hold = nil
    W.counts.holdTaps = W.counts.holdTaps + 1
    halo(p, "IGUI_RR_LocoHoldToJump", "Hold E to jump off", false)
end

function W.tickWalk(p)
    local c = W.cur
    local rec = c.rec
    if not alive(rec) then W.leave("the locomotive is gone", true); return end
    W.step(p, rec)
    if not W.cur then return end
    -- fast-forward snaps to 1x while he stands on a moving loco, as for her driver (RR_Ride.holdRealtime)
    if not standing(rec) and W.MOVING and RR.Ride and RR.Ride.holdRealtime then
        RR.Ride.holdRealtime(rec, "IGUI_RR_NoFastForwardOnHer", "You can't fast-forward on a moving locomotive")
    end
    W.tickHold(p)
end

function W.tick()
    -- no locomotive near any player (RR_Near, 2026-11-04): no ladder to step onto. On her, or with the
    -- server still holding a claim of his, the tick runs (W.cur is near by definition).
    local N = RR.Near
    if N and N.idle() and not (W.cur or W.claimSent) then return end
    local p = getPlayer()
    if not p then return end
    if W.walkable() and not W.refWarned then W.checkRef() end
    if not W.walkable() then
        if W.cur then W.leave("this process does not run the walk", true) end
        return
    end
    -- seated: the seat owns him (RR_Ride.mountRecord wrote him onto the chair)
    if RR.Ride and RR.Ride.current then
        if W.cur then W.cur = nil; W.counts.seated = W.counts.seated + 1 end
        return
    end
    if not W.cur then
        local rec, g, _, lu, lw = W.standAt(p)
        if rec then W.enter(rec, g, lu, lw, "walked onto a ladder") end
    end
    if W.cur then W.tickWalk(p) end
    if mpOn() then W.mpClaim(p, nowMs()) end
end

-- W7: THE CLAIM -- `locodeck { id, u, w }` (her id, his point in her frame), `{}` = off her. On a change at
-- most every CLAIM_MIN_MS, every CLAIM_MOVING_MS while she moves, every CLAIM_BEAT_MS at a stand. Real ms.
W.claimSent, W.claimAt, W.claimsSent = nil, nil, 0
function W.mpClaim(p, now)
    if not (mpOn() and p) then return false end
    local c = W.cur
    local want = (c and c.rec and c.rec.id) or false
    local since = W.claimAt and (now - W.claimAt) or math.huge
    local changed = want ~= W.claimSent
    local beat = W.CLAIM_BEAT_MS
    if want and c and not standing(c.rec) then beat = W.CLAIM_MOVING_MS end
    if (changed and since >= W.CLAIM_MIN_MS) or (want and since >= beat) then
        return W.mpClaimNow(p, nil)
    end
    return false
end
-- mpClaimNow(p, why): send the claim at once (stepping off, a jump, a door: the server must not wait)
function W.mpClaimNow(p, why)
    if not (mpOn() and p) then return false end
    local c = W.cur
    local want = (c and c.rec and c.rec.id) or false
    local args = {}
    if want then
        args.id = want
        args.u = math.floor((c.lu or 0) * 1000 + 0.5) / 1000
        args.w = math.floor((c.lw or 0) * 1000 + 0.5) / 1000
    end
    pcall(sendClientCommand, p, "RailroaderMP", "locodeck", args)
    W.claimSent, W.claimAt = want, nowMs()
    W.claimsSent = W.claimsSent + 1
    return true
end

function W.onPlayerUpdate(p)
    if not W.cur or p ~= getPlayer() or not RR.SeatHold then return end
    RR.SeatHold.hold(p, nil)
    RR.SeatHold.suspend(p)
end

-- doorTarget(p) -> rec, door: the locomotive and the door whose landing he stands on, within reach of
-- its doorway; nil otherwise. The one test the E key, the context menu and the pad's prompt ask.
function W.doorTarget(p)
    local c = W.cur
    if not (c and p == getPlayer() and c.lu and not c.ride) then return nil end
    local d = LW().doorFor(c.g, c.lu, c.lw, W.DOOR_REACH)
    if d then return c.rec, d end
    return nil
end

-- boardDoor(rec, door, role): in through a door = into a seat. RR_Ride.board owns "become a passenger
-- of this record" (the bar, the slam, the multiplayer request); a choice of seats is RR_BoardMenu's.
function W.boardDoor(rec, door, role)
    if not (rec and RR.Ride and RR.Ride.board) then return false end
    rec._doorIn = door
    -- W3: the door this board goes through -- read by RR_Ride.board, also when a seat menu comes between
    rec._doorWant, rec._doorWantAt = door, getTimestampMs and getTimestampMs() or 0
    if not role and RR.BoardMenu and RR.BoardMenu.showSeatMenu and RR.BoardMenu.showSeatMenu(rec) then
        return true
    end
    say("E at door %s: the door opens, into the seat", tostring(door))
    return RR.Ride.board(rec, role)
end

-- onE(): the E key on foot. True when the press was hers (at a door: seated). Anywhere else -- on the
-- ground beside her hull included -- false: there is no way into her cab but a door (owner, 2026-11-01).
function W.onE()
    if not W.walkable() then return false end
    local p = getPlayer()
    local rec, door = W.doorTarget(p)
    if rec then return W.boardDoor(rec, door) end
    -- W4: on a MOVING loco, away from a door, E is the jump -- held (tickHold), a tap is told so
    if W.cur and W.MOVING and not standing(W.cur.rec) then
        W.hold = { t0 = nowMs() }
        return true
    end
    if W.cur then W.counts.refusedDoor = W.counts.refusedDoor + 1 end
    return false
end

-- keepsControls(e): leaving her cab by a door changes nothing on the control stand (owner, 2026-11-02:
-- "she goes on moving as she was, no change on the stand; back in the seat he drives on from the same
-- notch and reverser"). RR_Ride.dismount asks it before it would zero the throttle and the brake.
-- ...while she MOVES (2026-11-03): out by a door at a stand is an ordinary step-off -- the brake he
-- stopped her with is let go, or it would hiss on for ever (RR_SoundConfig.brakeMix hisses at any speed)
W.KEEP_STANDING = false   -- live: true = the stand kept at a stand too (the hiss, for an A/B)
function W.keepsControls(e)
    if not (W.walksMoving() and e ~= nil and e.animal ~= nil and poseOf(e) ~= nil) then return false end
    if W.KEEP_STANDING then return true end
    local v = (e.drive and e.drive.v) or 0
    if RR.MPClient and e._sV ~= nil then v = e._sV end
    return math.abs(v) > 0.05
end

-- hurtOnStop(rec, v, derailed, why) -> damage, or nil when nobody of ours stands on her. A FULL STOP from v
-- m/s under the man on her walkway (RR_TrainEntity.crewHurt): vanilla's car crash by the same rule as her
-- crew (RR_CrewInjury, TRAIN_FAC), with no cab round him (HURT_PROTECTION, owner), and when it hurt he is
-- knocked down where he stands -- he stays on her.
function W.hurtOnStop(rec, v, derailed, why)
    local c = W.cur
    if not (c and c.rec == rec) then return nil end
    local CI = RR.CrewInjury
    local p = getPlayer()
    if not (CI and CI.hurt and p) then return nil end
    local dmg = CI.hurt(p, v, derailed, tostring(why) .. ", standing on her walkway", W.HURT_PROTECTION,
                        CI.C and CI.C.TRAIN_FAC)
    if dmg and dmg > 0 then
        W.counts.hurt = W.counts.hurt + 1
        local Cl = RR.CarInteriorClient
        if Cl and Cl.knockDown then Cl.knockDown(p) end
    end
    return dmg
end

-- hintGround(rec): E pressed on the ground beside her hull (rec = the nearest locomotive within the old
-- MOUNT_REACH, or nil). Until W2 that press boarded her, and players have learned it (owner, 2026-11-01:
-- "many players are used to E from the ground"), so the press is answered with a halo naming the new
-- way -- up a corner ladder, along the walkway, to a cab door -- rather than with nothing. At most one
-- every HINT_MS (real ms), so holding E or a double tap is not a wall of text.
W.HINT_MS = 3000
W.HINT = true
W._hintAt = nil
function W.hintGround(rec)
    if not (W.HINT and rec and W.walkable() and W.cur == nil) then return false end
    local now = getTimestampMs and getTimestampMs() or 0
    if W._hintAt and now - W._hintAt < W.HINT_MS then return false end
    W._hintAt = now
    local p = getPlayer()
    local s = getText and getText("IGUI_RR_UseLadders") or nil
    if not s or s == "" or s == "IGUI_RR_UseLadders" then
        s = "Climb a corner ladder and walk to a cab door"
    end
    if p and HaloTextHelper and HaloTextHelper.addText then pcall(HaloTextHelper.addText, p, s) end
    W.counts.hints = (W.counts.hints or 0) + 1
    say("E on the ground beside her: told to use a ladder and a door (#%d)", W.counts.hints)
    return true
end

-- leaveBy(e, door) -> true when the man stepping out of her cab was put on that door's landing. False
-- (the caller sets him down beside her as before) when this process does not run the walk -- or, with
-- the knob MOVING off, when she is not standing (W4: out onto the landing of a moving loco, walking).
function W.leaveBy(e, door)
    if not W.walkable() then return false end
    local p = getPlayer()
    local pose = e and poseOf(e)
    if not (p and pose and e.animal) then return false end
    if not (standing(e) or W.MOVING) then return false end
    door = door or e._doorIn or W.LEAVE_DEFAULT
    local g = W.geomOf(e)
    local u, w = LW().doorStep(g, door)
    if not u then return false end
    local x, y = LW().toWorld(pose, u, w)
    place(p, x, y, (pose.z or 0) + LW().standZ(g, u, w), true)
    local du, dw = LW().outward(g, door)
    local wx, wy = LW().toWorld({ x = 0, y = 0, dirX = pose.dirX, dirY = pose.dirY }, du, dw)
    pcall(writeFace, p, wx, wy)
    W.enter(e, g, u, w, "left the cab by door " .. door)
    W.counts.leftBy = W.counts.leftBy + 1
    return true
end

-- hoodGauge(rec, g) -> the gauge the cut-away measures her by while the local player stands ON her:
-- her hoods (|X| 0.954 m), not her hull -- a man on the walkway stands inside the hull's rectangle, and
-- a ray that starts inside it never counts (RR_Cutaway.occludes), so the hull would never open for him
local hood = {}
-- onWalkway(p): the local player stands on her ABOVE the ground (a ladder's mouth is the ground). (AQ)
-- for her walkway (W6) asks this; seated is RR_Ride's and asked first by every caller.
function W.onWalkway(p)
    local c = W.cur
    if c == nil or not (c.g and c.lu and c.lw) then return false end
    local me = getPlayer()
    if p ~= nil and p ~= me then return false end
    return LW().aboveGround(c.g, c.lu, c.lw)
end

-- refuses(job, p): true when he stands on her walkway and the job is ground work
-- (RR_LocoWalk.mayFromWalkway). Called by the service menus and by every service bar's isValid.
function W.refuses(job, p)
    if not W.onWalkway(p) then return false end
    return not LW().mayFromWalkway(job)
end

-- refWalkway(): REF's own walkway (RailroaderExtendedFunction, Jam; last update 2026-09-04) is hooked into
-- this session. In singleplayer it REPLACES Ride.toggle / dismount / requestDismount / mountRecord /
-- pinRider / mountNearest / nearestBoardable: our door boarding then ends in its "Cannot climb here", a
-- leave by a named door loses the door (its wrappers are function() and drop the arguments), and two
-- walkways hold the man's height at once. The owner's call (2026-11-02): OURS IS THE WALKWAY, nothing is
-- fought -- it is said once in the log and in report(), naming REF's own switch.
W.REF_CHECK_MS = 5000
W.refWarned = false
function W.refWalkway()
    local Ride = RR.Ride
    if not (Ride and Ride._refWalkwayOrigToggle ~= nil) then return false end
    local ref = REF
    if type(ref) ~= "table" then return true end
    if type(ref.feature) == "function" then
        local okF, f = pcall(ref.feature, "walkway")
        if okF and f == false then return false end
    end
    local cfg = ref.Config
    if type(cfg) == "table" and cfg.WALKWAY_ENABLED == false then return false end
    return true
end
function W.checkRef()
    local t = nowMs()
    if W._refAt and t - W._refAt < W.REF_CHECK_MS then return end
    W._refAt = t
    if W.refWarned or not W.refWalkway() then return end
    W.refWarned = true
    print("[Railroader] WARNING: REF's walkway hooks are installed (Railroader Extended Function). They replace "
          .. "RR.Ride.toggle / dismount / mountRecord / requestDismount / pinRider, so Railroader's own walkway "
          .. "and cab doors (Task 3.H) will not work properly: boarding through a door ends in REF's 'Cannot "
          .. "climb here' and leaving by a named door loses the door. Turn REF's walkway off "
          .. "(REF.Config.WALKWAY_ENABLED = false) or disable REF.")
end

function W.hoodGauge(rec, g)
    if not (g and W.onHer(rec)) then return nil end
    hood.hh = g.hh
    hood.wh = LW().MESH.HOOD * W.geomOf(rec).S
    return hood
end

function W.report()
    local p = getPlayer()
    local c = W.cur
    print(string.format("[Railroader] loco walk: walkable=%s enabled=%s  on=%d off=%d seated=%d leftByDoor=%d pinned=%d E-away-from-a-door=%d",
        tostring(W.walkable()), tostring(W.enabled), W.counts.on, W.counts.off, W.counts.seated,
        W.counts.leftBy, W.counts.pinned, W.counts.refusedDoor))
    print(string.format("    W7 (multiplayer): MP=%s connected=%s  claims sent %d, last %s",
        tostring(W.MP), tostring(mpOn()), W.claimsSent, tostring(W.claimSent)))
    print(string.format("    W4 (moving): MOVING=%s  taken on rolling=%d  jumps=%d refused(no clear ground)=%d  hurt by a stop=%d  facing turned with her=%d  E taps=%d  (BOARD_V %.1f m/s)",
        tostring(W.MOVING), W.counts.onMoving, W.counts.jumps, W.counts.jumpsRefused, W.counts.hurt,
        W.counts.turned, W.counts.holdTaps, LW() and LW().C.BOARD_V or 0))
    print(string.format("    servicing from her walkway (W6): on the walkway now=%s  allowed there: %s  (the rest from the ground)",
        tostring(W.onWalkway(p)), (function()
            local t = {}
            for _, j in ipairs(LW() and LW().JOBS or {}) do if LW().mayFromWalkway(j) then t[#t + 1] = j end end
            return table.concat(t, ", ")
        end)()))
    print(string.format("    REF's walkway: %s", W.refWalkway()
        and "HOOKED -- conflicts with ours (REF.Config.WALKWAY_ENABLED = false, or disable REF)" or "not hooked"))
    if not c then
        local rec, _, _, lu, lw, r = W.standAt(p)
        print(rec and string.format("    not on her yet -- but standing in %s at u=%.2f w=%.2f (the next tick takes him on)", r.id, lu, lw)
              or "    not on a locomotive")
        return
    end
    local h = c.lu and LW().standZ(c.g, c.lu, c.lw) or 0
    local d = c.lu and LW().doorFor(c.g, c.lu, c.lw, W.DOOR_REACH)
    print(string.format("    on loco %s: zone %s at u=%.2f w=%.2f, held %.3f lvl above her (z %.3f)%s%s",
        tostring(c.rec.id or "?"), tostring(c.zone), c.lu or 0, c.lw or 0, h, p and p:getZ() or 0,
        d and ("  -- at door " .. d .. ": E sits him down") or "",
        c.ride and string.format("  PINNED (she moves) at u=%.2f w=%.2f", c.ride.u, c.ride.w)
            or ((not standing(c.rec)) and string.format("  WALKING on her at %.1f m/s", speedOf(c.rec)) or "")))
end

if Events then
    if Events.OnTick then Events.OnTick.Add(W.tick) end
    if Events.OnPlayerUpdate then Events.OnPlayerUpdate.Add(W.onPlayerUpdate) end
end

print("[Railroader] RR_LocoWalkClient.lua: loaded OK (her walkways, ladders and cab doors, singleplayer)")
return W
