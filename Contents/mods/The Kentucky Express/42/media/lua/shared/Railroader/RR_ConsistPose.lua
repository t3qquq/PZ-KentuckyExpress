--***********************************************************************
-- Railroader / RR_ConsistPose -- where a coupled train is DRAWN on a 45-degree node (PURE)
--
-- Engine-free, allocation-free per call. The adapter (client/RR_Cars in singleplayer; the server
-- and the MP client still pose cars rigidly -- unreachable today, nothing in multiplayer creates
-- a car) hands it the RIGID drawn pose of every unit and gets back the pose to draw, how far each
-- body is drawn off its trucks, where each coupler stands and how visible it should be.
--
-- WHY THIS EXISTS (owner, in game 2026-09-14: "the coupling opens when the locomotive has
-- passed the node and the car has not"). A rigid body on two trucks cannot take a hard 45-degree
-- kink with its ends meeting the next body's: the GP7's rear sill swings off the old line when
-- the node is under her rear truck. Every lever was measured over the whole authored net before
-- anything was built (docs/ROLLING_STOCK_DESIGN.md part VI, row 3.B-1).
--
-- THE RULE (2026-09-15, second version -- read why before "improving" it):
--   * the car's TRUCKS stay on the rails (their own entities; RR_Cars);
--   * each END SILL of a car moves SIDEWAYS, in its own body frame, by a share of the lateral
--     gap to its neighbour's sill, measured on the RIGID poses: of the locomotive's joint the car
--     takes all (the locomotive is never moved), of a car-car joint each side takes CAR_SHARE;
--   * the body is the line through its two sills, re-centred so its position ALONG the track is
--     exactly the rigid one;
--   * the whole correction is scaled by `pin` = RR_Consist.COUPLE_PIN, live: 0 is the rigid pose
--     one for one (the first 3.B-1 version), 1 closes the ends sideways; it ships at 0.5, the
--     owner's pick in game (2026-09-15);
--   * the COUPLERS are separate models and fade out where the bodies turn against each other.
-- No iteration, no warm start: the pose is a continuous function of the rigid poses, which are a
-- continuous function of distance, so the car moves as smoothly as the rigid car does.
--
-- WHAT IT REPLACED, AND WHY THAT MATTERS MORE THAN THE GAP IT CLOSED. The first version here
-- was a constrained optimizer (Gauss-Seidel + 3x3 Levenberg-Marquardt: ends must not open, hulls
-- must not overlap, body over its trucks minimax). It closed the ends better -- and the owner
-- saw the car SURGE AND STALL along the track through a node, "much worse for the eye than the
-- couplers". Measured at 0.1-tile steps through every node on the net: the car's speed along the
-- track deviated from the train's by p95 51 % (rigid: 9 %) and changed by up to 4.4x its speed
-- in ONE step (rigid: 0.27). Two causes, both inherent: the along-track slide was nearly free, so
-- the ends were closed by sliding the body back and forth over its trucks; and a constrained
-- minimum JUMPS when the active constraint switches -- more iterations changed nothing, an
-- expensive slide still left single-step jumps of 1.8 tiles. This rule, at pin 1: speed
-- deviation p95 18 %, worst step change 0.39. It is DELETED, not switched off (the WET_FAC rule).
--
-- THE VISUAL POSE IS NOT THE PHYSICAL ONE, AND THE PHYSICAL ONE IS THE NOMINAL (owner's decision
-- (5), 2026-09-16, 3.B-2 part 1). Every sweep -- obstacle, crush, keep-out clamp, parked wall --
-- works from the RIGID pose (`u.rigid`, square on the rails at the unit's distance, deterministic
-- from route + distance), NEVER from the pose this module returns. Two poses, on purpose: this one
-- depends on COUPLE_PIN, a cosmetic knob a player can turn live, and a wall that moved with a
-- slider is a wall nobody can reason about. RR_Body.trainPose is the one place that answers
-- "where is unit i, physically", and it reads `u.rigid` (or a wrecked car's frozen `u.wreck`).
--
-- No engine calls (Kahlua-safe; unit-tested by tests/run_tests.lua and tests/harness_cars.lua).
--***********************************************************************

local Pose = {}

-- Of a car-car joint, the share the FOLLOWER's front sill takes; the leader's rear sill takes
-- the rest. Half and half: neither car is more "right" than the other.
Pose.CAR_SHARE = 0.5

-- The coupler fades out as the two bodies turn against each other (degrees) or their end sills
-- step sideways (tiles), whichever comes first -- i.e. as soon as a visible coupler would have
-- to swing noticeably. A real knuckle coupler swings about 13 degrees; ours hides well before.
Pose.VIS_DEG0  = 3.0
Pose.VIS_DEG1  = 8.0
Pose.VIS_SIDE0 = 0.15
Pose.VIS_SIDE1 = 0.40
-- ...and it CHASES that target per TILE OF TRAVEL, not per tick or per second (RR_Truck's
-- YAW_PER_TILE lesson: what a node looks like is a property of the ground covered, not of the
-- frame rate). It hides fast and comes back slowly, so a coupler does not flash on for a tile
-- between two nodes. A jump in distance larger than VIS_SNAP_TILES (a spawn, a reload, a
-- re-rail) snaps it. This is the only memory in the module.
Pose.VIS_DOWN_PER_TILE = 2.0
Pose.VIS_UP_PER_TILE   = 0.35
Pose.VIS_SNAP_TILES    = 5.0
-- How far (tiles) each coupler of a COUPLED pair is drawn toward the other, past its own
-- `cover * 0.5` station. Visual only; live (RR.ConsistPose.COUPLER_CLOSE = 0 = the old look).
Pose.COUPLER_CLOSE     = 0.12   -- picked in game by the owner, 2026-09-24

local sqrt, abs, acos, max, min = math.sqrt, math.abs, math.acos, math.max, math.min

--------------------------------------------------------------------------
-- newSlot(): one per unit, kept by the adapter for the life of the unit.
--   in    rx, ry, rc, rs   rigid DRAWN pose: centre and heading (cos, sin)
--         hw, hb, wd       half wheelbase, half body length, half body width
--         cover            how far the coupler face stands past the end sill
--   out   x, y, c, s       the pose to draw
--         af, ar           along offset of the front / rear truck mount vs rigid (tiles, + = forward)
--         lf, lr           lateral offset of the body over its front / rear truck (tiles)
--         vis              visibility of the coupler pair in FRONT of this unit (1 for the head)
--         swing, visTarget the bodies' angle at that joint (deg) and the unfiltered visibility
--         cfx, cfy, cfdx, cfdy   front coupler centre and axis
--         crx, cry, crdx, crdy   rear  coupler centre and axis
--------------------------------------------------------------------------
function Pose.newSlot()
    return { rx = 0, ry = 0, rc = 1, rs = 0, hw = 0, hb = 0, wd = 0, cover = 0,
             x = 0, y = 0, c = 1, s = 0,
             af = 0, ar = 0, lf = 0, lr = 0, vis = 1, swing = 0, visTarget = 1,
             cfx = 0, cfy = 0, cfdx = 1, cfdy = 0, crx = 0, cry = 0, crdx = -1, crdy = 0 }
end

-- OBB separating-axis penetration depth (> 0 = the rectangles overlap by that much). For the
-- report and the tests.
local function penetration(ax, ay, ac, as, ahl, ahw, bx, by, bc, bs, bhl, bhw)
    local best = 1e9
    for k = 1, 4 do
        local ux, uy
        if k == 1 then ux, uy = ac, as elseif k == 2 then ux, uy = -as, ac
        elseif k == 3 then ux, uy = bc, bs else ux, uy = -bs, bc end
        local ra = ahl * abs(ac * ux + as * uy) + ahw * abs(-as * ux + ac * uy)
        local rb = bhl * abs(bc * ux + bs * uy) + bhw * abs(-bs * ux + bc * uy)
        local o = ra + rb - abs((ax - bx) * ux + (ay - by) * uy)
        if o < best then best = o end
    end
    return best
end
Pose.penetration = penetration

local function smoothstep(e0, e1, v)
    local k = (v - e0) / (e1 - e0)
    if k < 0 then k = 0 elseif k > 1 then k = 1 end
    return k * k * (3 - 2 * k)
end

local function angleDeg(ax, ay, bx, by)
    local d = ax * bx + ay * by
    if d > 1 then d = 1 elseif d < -1 then d = -1 end
    return acos(d) * 57.29577951308232
end

-- Scratch, reused for ever: each joint's lateral rigid gap in the follower's and the leader's frame.
local GF, GL = {}, {}

--------------------------------------------------------------------------
-- solve(slots, n, pin, travel, h)
--   slots[h] is the head and is never moved (h defaults to 1). n = number of units (>= 2).
--   pin 0..1 scales the sideways correction (RR_Consist.COUPLE_PIN). travel = |distance moved
--   since the last call| in tiles, for the coupler fade; nil snaps it.
--
-- CARS IN FRONT OF HER (sub-step 3g, 2026-09-18). The slots are in ROUTE ORDER, front to back,
-- and the head may stand anywhere in it. The rule is the same on both sides, mirrored: a car
-- takes ALL of the gap at the joint that faces her, and a CAR_SHARE of any other joint it
-- stands at, the far unit taking the rest. With h = 1 every line below reduces to what it was
-- (i > h everywhere), which is what keeps a train with nothing in front of her bit for bit.
--------------------------------------------------------------------------
function Pose.solve(slots, n, pin, travel, h)
    pin = tonumber(pin) or 0
    if pin < 0 then pin = 0 elseif pin > 1 then pin = 1 end
    h = tonumber(h) or 1
    if h < 1 then h = 1 elseif h > n then h = n end
    local hd = slots[h]
    hd.x, hd.y, hd.c, hd.s = hd.rx, hd.ry, hd.rc, hd.rs
    hd.af, hd.ar, hd.lf, hd.lr = 0, 0, 0, 0
    slots[1].vis = 1                  -- the pair in front of the front-most unit: nobody's
    for j = 1, n - 1 do
        local A, B = slots[j], slots[j + 1]
        local gx = (A.rx - A.hb * A.rc) - (B.rx + B.hb * B.rc)
        local gy = (A.ry - A.hb * A.rs) - (B.ry + B.hb * B.rs)
        GF[j] = -gx * B.rs + gy * B.rc
        GL[j] = gx * A.rs - gy * A.rc
    end
    local share = Pose.CAR_SHARE
    for i = 1, n do
        if i ~= h then
            local u = slots[i]
            local a, b = 0, 0
            if i > h then
                -- behind her: its FRONT joint faces her side, its rear one faces away
                a = pin * ((i == h + 1) and 1 or share) * GF[i - 1]
                if i < n then b = pin * (1 - share) * GL[i] end
            else
                -- in front of her: its REAR joint faces her side, its front one faces away
                b = pin * ((i == h - 1) and 1 or share) * GL[i]
                if i > 1 then a = pin * (1 - share) * GF[i - 1] end
            end
            if a == 0 and b == 0 then
                -- pin 0, or a straight: the rigid pose itself, bit for bit (rebuilding it through a
                -- normalisation drifts in the last digit, and "pin 0 is the first car" is a promise)
                u.x, u.y, u.c, u.s = u.rx, u.ry, u.rc, u.rs
            else
                local nx, ny = -u.rs, u.rc
                local fx, fy = u.rx + u.hb * u.rc + a * nx, u.ry + u.hb * u.rs + a * ny
                local bx, by = u.rx - u.hb * u.rc + b * nx, u.ry - u.hb * u.rs + b * ny
                local dx, dy = fx - bx, fy - by
                local l = sqrt(dx * dx + dy * dy)
                if l > 1e-9 then u.c, u.s = dx / l, dy / l else u.c, u.s = u.rc, u.rs end
                -- The centre stays at exactly the rigid position ALONG the track -- the car never
                -- surges or lags -- and that needs no code: both sills move along the rigid NORMAL,
                -- so their midpoint does too. (A re-centring line stood here; a mutation run showed
                -- it moved nothing, and a line no test can tell from its absence is deleted.)
                u.x, u.y = (fx + bx) * 0.5, (fy + by) * 0.5
            end
            -- where its trucks are, relative to the body
            local ex, ey = u.x - u.rx, u.y - u.ry
            local mfx, mfy = ex + u.hw * (u.c - u.rc), ey + u.hw * (u.s - u.rs)
            local mbx, mby = ex - u.hw * (u.c - u.rc), ey - u.hw * (u.s - u.rs)
            u.lf, u.lr = -mfx * u.rs + mfy * u.rc, -mbx * u.rs + mby * u.rc
            u.af, u.ar = mfx * u.rc + mfy * u.rs, mbx * u.rc + mby * u.rs
        end
    end
    -- couplers: each joint's pair lies on the line between the two end sills
    for i = 1, n do
        local u = slots[i]
        if i < n then
            local F = slots[i + 1]
            local sx, sy = u.x - u.hb * u.c, u.y - u.hb * u.s
            local gx, gy = F.x + F.hb * F.c, F.y + F.hb * F.s
            local ex, ey = gx - sx, gy - sy
            local el = sqrt(ex * ex + ey * ey)
            if el > 1e-4 then ex, ey = ex / el, ey / el else ex, ey = -u.c, -u.s end
            -- COUPLER_CLOSE: at a COUPLED joint each coupler is drawn that much further toward the
            -- other, so the knuckles meet instead of standing apart (owner, 2026-09-24). Drawing
            -- only -- the spacing of the bodies, the walls and every sweep are untouched.
            local close = Pose.COUPLER_CLOSE or 0
            local kr, kf = u.cover * 0.5 + close, F.cover * 0.5 + close
            u.crx, u.cry, u.crdx, u.crdy = sx + ex * kr, sy + ey * kr, ex, ey
            F.cfx, F.cfy, F.cfdx, F.cfdy = gx - ex * kf, gy - ey * kf, -ex, -ey
            local swing = angleDeg(u.c, u.s, F.c, F.s)
            local side = abs((gx - sx) * -u.s + (gy - sy) * u.c)
            local target = 1 - max(smoothstep(Pose.VIS_DEG0, Pose.VIS_DEG1, swing),
                                   smoothstep(Pose.VIS_SIDE0, Pose.VIS_SIDE1, side))
            F.swing, F.visTarget = swing, target
            if travel == nil or travel > Pose.VIS_SNAP_TILES then
                F.vis = target
            elseif target < F.vis then
                F.vis = max(target, F.vis - Pose.VIS_DOWN_PER_TILE * travel)
            else
                F.vis = min(target, F.vis + Pose.VIS_UP_PER_TILE * travel)
            end
        else
            u.crx, u.cry = u.x - (u.hb + u.cover * 0.5) * u.c, u.y - (u.hb + u.cover * 0.5) * u.s
            u.crdx, u.crdy = -u.c, -u.s
        end
    end
end

RR = RR or {}
RR.ConsistPose = Pose
return Pose
