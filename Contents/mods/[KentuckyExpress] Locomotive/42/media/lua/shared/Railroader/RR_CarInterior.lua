--***********************************************************************
-- Railroader / RR_CarInterior -- THE INSIDE OF A CAR: its floor, its two doorways, and the
-- arithmetic that keeps a walking player on the one and lets him out through the others.
--
-- PURE. No engine call anywhere in this file (hard rule 3); the adapter is
-- client/Railroader/RR_CarInteriorClient.lua. Everything here is measured in the CAR's own
-- frame, so it holds at any heading, 45-degree nodes included, and for a car turned end
-- for end (the geometry is symmetric; the drawn facing is what `pose` carries).
--
-- WHY ARITHMETIC AND NOT A TILE WALL (ROLLING_STOCK_DESIGN 8.9). The S2b stand proved a
-- tile wall works for a STANDING car -- but it blocks sight like a house wall, it costs
-- 40-60 objects and a RecalcAllWithNeighbours per park, and it cannot follow a car that
-- moves. A clamp in the car's frame is zero objects, works at every heading, and is the same
-- code that will CARRY a walker in a moving car in multiplayer (owner, 2026-09-24: in
-- singleplayer nobody can be inside a moving car -- the one man is either in her cab or in
-- the car -- so this build only ever sees a standing one).
--
-- THE FRAME. u runs along the car's drawn facing (dirX, dirY) -- the direction written to
-- its animal, i.e. model -Y. w runs along (dirY, -dirX) -- model +X, which the S4 stand
-- measured as "forward turned -90 degrees". A doorway's side is the sign of w: +1 is the
-- model's +X wall (the `Right` part, RDoor), -1 its -X wall (`Left`, LDoor).
--
-- THE NUMBERS ARE THE MESH'S, MEASURED OFF THE FBX -- NEVER TYPED (2026-09-24). A kind that
-- has an inside carries `interior = { deckZ, halfLen, halfWid, doors = {{c, half}} }` in
-- RR_Consist.KINDS, in TILES and LEVELS. For the 40-ft test boxcar: the top face of
-- RR_BX40S_Floor is at Z 1.076 m above the rail (the largest horizontal plane, 35.9 m2), the
-- inner walls at |X| 1.346 m, the end walls at |Y| 6.185 m, the doorways at |Y| <= 1.492 m on
-- both sides, full height. At 1.05 tiles per metre and sqrt(6) tiles per level that is deck
-- 0.4612 of a level, 6.494 x 1.413 tiles half-extent, a door 1.567 tiles half-wide.
-- tools/make_boxcar40_test.py typed 1.405 m for the deck -- the S4 lesson, "measure what
-- the name points at", met a second time -- and prints the measured plane now.
--
-- THE DECK IS HONEST AT 0.461, BELOW THE 0.5 THAT CUTS MELEE (owner, 2026-09-24, against the
-- recommendation to hold him at 0.50): CombatManager drops a non-ranged target at
-- deltaZ >= 0.5 (:1689), so a man in the doorway CAN swing at a zombie on the ground. That is
-- a decision, and the suite pins deckZ < 0.5 so a re-measured mesh that crosses it is SEEN.
--***********************************************************************

RR = RR or {}
local Int = {}
RR.CarInterior = Int

Int.C = {
    BODY_R      = 0.30,   -- a character's half-width against a wall, tiles
    DOOR_REACH  = 1.30,   -- outside: how far from the wall line E still finds a doorway
    DOOR_SLACK  = 0.35,   -- outside: along the car, how far past the door jamb it still counts
    EXIT_REACH  = 0.70,   -- inside: how far in from the wall line E still finds the doorway
    STEP_IN     = 0.60,   -- where a climb-in ends: this far inside the wall line
    STEP_OUT    = 0.75,   -- where a climb-down ends, and where a fall starts: outside the line
    V_STAND     = 0.05,   -- m/s: a car slower than this is standing (the release gate's number)
    FADE_TIME   = 0.18,   -- s: a wall dissolving (a dither, see rr_car.frag), in or out
    HIDDEN      = 0.005,  -- a hidden part: inside (0, 0.01] -- 0 destroys the model (S4)
    -- the fall: a chance per exit taken WITHOUT E, then what it is
    -- WALK_FALL: a walk out that ends on the ground (running = always); INJURY: a fall that hurts
    FALL = { WALK_FALL = 0.15, INJURY = 0.50, SPRINT = 1.5, CLUMSY = 1.4, GRACEFUL = 0.5,
             HEAVY = 1.3, MAX = 0.90, PAIN_SHARE = 0.6,
             PAIN_MIN = 20, PAIN_MAX = 40 },
}

-- the parts a fall can hurt: a foot or a shin when he lands, a hand when he catches himself
Int.FALL_PARTS = { "Foot_L", "Foot_R", "LowerLeg_L", "LowerLeg_R", "Hand_L", "Hand_R" }

-- geom(kind): the interior of a kind, or nil (the dummy box and the locomotive have none)
function Int.geom(kind)
    local K = RR.Consist and RR.Consist.KINDS and RR.Consist.KINDS[kind or ""]
    local g = K and K.interior
    if type(g) ~= "table" then return nil end
    if not (tonumber(g.deckZ) and tonumber(g.halfLen) and tonumber(g.halfWid)) then return nil end
    return g
end

-- toLocal(pose, x, y) -> u, w  /  toWorld(pose, u, w) -> x, y
function Int.toLocal(pose, x, y)
    local fx, fy = pose.dirX or 1, pose.dirY or 0
    local rx, ry = x - pose.x, y - pose.y
    return rx * fx + ry * fy, rx * fy - ry * fx
end

function Int.toWorld(pose, u, w)
    local fx, fy = pose.dirX or 1, pose.dirY or 0
    return pose.x + u * fx + w * fy, pose.y + u * fy - w * fx
end

-- clickHits(pose, hl, hw, heightTiles, x, y, pad) -> true when a right-click whose GROUND point is
-- (x, y) was on the car's body (owner, 2026-10-15: "Climb into the car" must come up when he
-- right-clicks the boxcar standing beside an open door). The world menu is handed the ground
-- square the cursor projects onto, and a point h levels up is drawn where the ground point
-- (qx - 3h, qy - 3h) is (IsoCell.java:3786, RR_Cutaway's rule) -- so a click on the walls or the
-- roof lands several tiles up-screen of the hull. The click was on the body iff the segment
-- (x, y) + k(1, 1), k in [0, 3 * height / 2.44949], meets the hull rectangle grown by pad.
function Int.clickHits(pose, hl, hw, heightTiles, x, y, pad)
    if not (pose and pose.x and hl and hw and x and y) then return false end
    local L, W = hl + (pad or 0), hw + (pad or 0)
    local kMax = 3.0 * (tonumber(heightTiles) or 0) / 2.44949
    local u0, w0 = Int.toLocal(pose, x, y)
    local fx, fy = pose.dirX or 1, pose.dirY or 0
    local du, dw = (fx + fy) * kMax, (fy - fx) * kMax
    -- Liang-Barsky: does (u0, w0) + t(du, dw), t in [0, 1], meet |u| <= L, |w| <= W
    local t0, t1 = 0, 1
    local p = { -du, du, -dw, dw }
    local q = { u0 + L, L - u0, w0 + W, W - w0 }
    for i = 1, 4 do
        local pi, qi = p[i], q[i]
        if pi == 0 then
            if qi < 0 then return false end
        else
            local r = qi / pi
            if pi < 0 then
                if r > t1 then return false end
                if r > t0 then t0 = r end
            else
                if r < t0 then return false end
                if r < t1 then t1 = r end
            end
        end
    end
    return true
end

local function sgn(v) return (v < 0) and -1 or 1 end

-- doorAt(g, u, slack) -> the doorway spanning u (within `slack` of its jambs), or nil
function Int.doorAt(g, u, slack)
    for _, d in ipairs(g.doors or {}) do
        if math.abs(u - (d.c or 0)) <= (d.half or 0) + (slack or 0) then return d end
    end
    return nil
end

-- walkHalf(g): how far along the car a body may walk -- the free floor between the cargo stacked
--   against the end walls (`walkLen`), or the end walls themselves when the kind carries none
function Int.walkHalf(g)
    local L = tonumber(g.walkLen)
    if L and L > 0 and L < g.halfLen then return L end
    return g.halfLen
end

-- inside(g, u, w): is (u, w) over the deck at all (walls included, no body radius)?
function Int.inside(g, u, w)
    return math.abs(u) <= g.halfLen and math.abs(w) <= g.halfWid
end

-- constrain(g, u, w) -> u', w', exitSide
--   The whole walking rule. A body keeps BODY_R off every wall. Standing in a doorway's
--   threshold (|w| past the wall line less BODY_R) he cannot slide along the car -- u is held
--   inside the doorway -- and once his CENTRE crosses the wall line (|w| > halfWid) he has
--   walked out: exitSide is that doorway's side and nothing is clamped.
function Int.constrain(g, u, w)
    local r = Int.C.BODY_R
    local limU = Int.walkHalf(g) - r
    local wallW = g.halfWid - r
    local d = Int.doorAt(g, u, -r)
    if math.abs(w) > wallW then
        if d == nil then
            -- in the threshold band but not in a doorway: was he in one a step ago? Hold u
            -- to the nearest jamb of the nearest doorway only when he is still in the band
            -- because of it; otherwise it is a wall and w is clamped.
            local best, bd = nil, nil
            for _, dd in ipairs(g.doors or {}) do
                local lim = (dd.half or 0) - r
                if lim > 0 then
                    local du = math.abs(u - (dd.c or 0)) - lim
                    if du <= r and (bd == nil or du < bd) then best, bd = dd, du end
                end
            end
            if best then
                local lim = (best.half or 0) - r
                u = (best.c or 0) + math.max(-lim, math.min(lim, u - (best.c or 0)))
                d = best
            else
                w = sgn(w) * wallW
            end
        end
        if d and math.abs(w) > g.halfWid then
            return u, w, sgn(w)
        end
    end
    if u > limU then u = limU elseif u < -limU then u = -limU end
    return u, w, nil
end

-- doorFromOutside(g, u, w) -> side, uDoor   (nil when he is not at a doorway)
--   On the ground beside the car: within DOOR_REACH of the wall line, on the outside of it
--   (a hair inside is allowed -- the hull clamp stands him ON the plating), and along the car
--   within the doorway plus DOOR_SLACK. uDoor is his u held inside the doorway.
function Int.doorFromOutside(g, u, w)
    local aw = math.abs(w)
    if aw < g.halfWid - 0.15 or aw > g.halfWid + Int.C.DOOR_REACH then return nil end
    local d = Int.doorAt(g, u, Int.C.DOOR_SLACK)
    if not d then return nil end
    local lim = math.max(0, (d.half or 0) - Int.C.BODY_R)
    return sgn(w), (d.c or 0) + math.max(-lim, math.min(lim, u - (d.c or 0)))
end

-- doorFromInside(g, u, w) -> side, uDoor   (nil when he is not near a doorway)
function Int.doorFromInside(g, u, w)
    if math.abs(w) < g.halfWid - Int.C.BODY_R - Int.C.EXIT_REACH then return nil end
    local d = Int.doorAt(g, u, 0)
    if not d then return nil end
    local lim = math.max(0, (d.half or 0) - Int.C.BODY_R)
    return sgn(w), (d.c or 0) + math.max(-lim, math.min(lim, u - (d.c or 0)))
end

-- the ends of a climb: on the deck just inside the doorway, and on the ground just outside it
function Int.spotInside(g, side, u) return u, side * (g.halfWid - Int.C.STEP_IN) end
function Int.spotOutside(g, side, u) return u, side * (g.halfWid + Int.C.STEP_OUT) end
function Int.spotSill(g, side, u) return u, side * g.halfWid end

-- spotClimbIn(g, side, u): where he stands, on the GROUND, while the climb-in clip plays --
-- close enough under the sill that the clip's hands land on it (owner, 2026-09-24: the
-- window-climb clip to its halfway point with z untouched, then a snap onto the deck).
Int.C.CLIMB_STAND = 0.40
function Int.spotClimbIn(g, side, u) return u, side * (g.halfWid + Int.C.CLIMB_STAND) end

-- climbPath(t, g, side, u, dirIn) -> du, dw, dz (fraction of the deck height), t in 0..1
--   Two halves, as vanilla's window climb is two clips: up onto the sill, then over it.
--   Climbing IN: ground outside -> sill at deck height -> deck inside. OUT is the reverse.
Int.SPLIT = 0.5
function Int.climbPath(t, g, side, u, dirIn)
    t = math.max(0, math.min(1, t))
    local s = dirIn and t or (1 - t)          -- 0 = outside on the ground, 1 = inside on the deck
    local _, wOut = Int.spotOutside(g, side, u)
    local _, wSill = Int.spotSill(g, side, u)
    local _, wIn = Int.spotInside(g, side, u)
    local sp = Int.SPLIT
    if s <= sp then
        local k = s / sp
        return u, wOut + (wSill - wOut) * k, k
    end
    local k = (s - sp) / (1 - sp)
    return u, wSill + (wIn - wSill) * k, 1
end

-- THE WAY OUT WITHOUT E (owner, 2026-09-24, second pass): walking out of a doorway he mostly
-- LANDS ON HIS FEET (a stagger forward, unhurt); only a small share of walks end in a fall
-- forward, and only a fall can hurt. RUNNING or sprinting out he ALWAYS falls forward.
--   ctx = { running, sprinting, clumsy, graceful, heavy }.
--
-- fallChance(ctx) -> the probability that he falls (1 when running)
function Int.fallChance(ctx)
    local F = Int.C.FALL
    ctx = ctx or {}
    if ctx.running or ctx.sprinting then return 1 end
    local p = F.WALK_FALL
    if ctx.clumsy then p = p * F.CLUMSY end
    if ctx.graceful then p = p * F.GRACEFUL end
    if ctx.heavy then p = p * F.HEAVY end
    return math.max(0, math.min(F.MAX, p))
end

-- injuryChance(ctx) -> the probability that a FALL hurts him
function Int.injuryChance(ctx)
    local F = Int.C.FALL
    ctx = ctx or {}
    local p = F.INJURY
    if ctx.sprinting then p = p * F.SPRINT end
    if ctx.clumsy then p = p * F.CLUMSY end
    if ctx.graceful then p = p * F.GRACEFUL end
    if ctx.heavy then p = p * F.HEAVY end
    return math.max(0, math.min(F.MAX, p))
end

-- fallInjury(r1, r2, r3, r4, ctx) -> nil | { part = <BodyPartType name>, kind = "pain"|"scratch",
--   pain = <additional pain> } -- asked only for a FALL. r1..r4 are uniform in [0, 1) handed in.
--   Light by construction: a fall of 1.1 m breaks nothing, so there is no fracture branch.
function Int.fallInjury(r1, r2, r3, r4, ctx)
    local F = Int.C.FALL
    if (r1 or 1) >= Int.injuryChance(ctx) then return nil end
    local parts = Int.FALL_PARTS
    local idx = math.min(#parts, 1 + math.floor((r2 or 0) * #parts))
    local kind = ((r3 or 0) < F.PAIN_SHARE) and "pain" or "scratch"
    local pain = F.PAIN_MIN + (F.PAIN_MAX - F.PAIN_MIN) * (r4 or 0)
    return { part = parts[idx], kind = kind, pain = pain }
end

-- fallOutcome(r0, r1, r2, r3, r4, ctx) -> fell (bool), injury (nil | table)
function Int.fallOutcome(r0, r1, r2, r3, r4, ctx)
    local fell = (r0 or 1) < Int.fallChance(ctx)
    if not fell then return false, nil end
    return true, Int.fallInjury(r1, r2, r3, r4, ctx)
end

-- fadeStep(a, target, dt): move an alpha toward its target at 1/FADE_TIME per second. Never
-- below HIDDEN and never a value the engine reads as "destroy the model".
function Int.fadeStep(a, target, dt)
    local C = Int.C
    a = tonumber(a) or 1
    local rate = (C.FADE_TIME > 0) and ((dt or 0) / C.FADE_TIME) or 1
    if a < target then a = math.min(target, a + rate) else a = math.max(target, a - rate) end
    if a < C.HIDDEN then a = C.HIDDEN end
    return a
end

-- outward(axis, dx, dy) -> the world direction a part's outer face points at, for a car
-- drawn facing (dx, dy). Model -Y is forward, +X is forward turned -90 degrees (S4, measured).
function Int.outward(axis, dx, dy)
    if axis == "-Y" then return dx, dy end
    if axis == "+Y" then return -dx, -dy end
    if axis == "+X" then return dy, -dx end
    if axis == "-X" then return -dy, dx end
    return 0, 0
end

-- near(axis, dx, dy): does this part stand between the camera and the inside? The camera
-- looks from the south-east, i.e. along (-0.707, -0.707); a face whose outward normal points
-- at it hides the interior. On a diagonal heading only ONE wall is near -- the other two stand
-- edge-on and project to a line (S4).
function Int.near(axis, dx, dy)
    if not axis then return false end
    local ox, oy = Int.outward(axis, dx, dy)
    return (ox + oy) * 0.70710678 > 0.05
end

-- partTarget(part, open, dx, dy) -> 1 (drawn) or HIDDEN. `open` = the player is inside.
--   Closed: the riding body alone carries the car -- no part is drawn. Open: the floor and
--   every wall and door that is NOT on the camera's side; the shell (roof and outer skin) goes.
function Int.partTarget(part, open, dx, dy)
    if not open then return Int.C.HIDDEN end
    if part.shell then return Int.C.HIDDEN end
    if part.axis and Int.near(part.axis, dx, dy) then return Int.C.HIDDEN end
    return 1
end

--------------------------------------------------------------------------
-- WHO STANDS ON A DECK, ASKED BY EVERY PROCESS (step 5c-1, 2026-09-27, ROLLING_STOCK_DESIGN part
-- XII, audit I4-I7). In multiplayer a player's own client owns his body: he climbs in and walks the
-- deck there exactly as in singleplayer, and his position -- deck height included -- reaches the
-- server and every observer in his own packets. What the others need is to RECOGNISE him on a deck
-- from that position, so the server can hold its copy of him up (it runs updateFalling too) and
-- spare him the crush, and an observer can hold its copy up between packets. No field on the wire:
-- the position is the one fact every process already has.
--   onDeck(g, pose, x, y, z) -> lu, lw   (nil unless the point is over this car's deck, at deck
--        height within DECK_ZTOL levels) -- `pose` is the car's DRAWN-frame pose (RR_CarDoor.drawnPose)
--   deckZ(g, pose) -> the z a man on this deck stands at
--------------------------------------------------------------------------
Int.C.DECK_ZTOL = 0.20

function Int.deckZ(g, pose)
    return (tonumber(pose and pose.z) or 0) + (tonumber(g and g.deckZ) or 0)
end

-- standZ(g, pose, u, w) -> the z a man standing at (u, w) of this car is at: the deck everywhere on
-- a boxcar; on an END-DOOR kind (the caboose) the zone's height, the stairs' ramp included
function Int.standZ(g, pose, u, w)
    local h = Int.isEnd(g) and Int.zoneHeight(g, u, w) or nil
    return (tonumber(pose and pose.z) or 0) + (h or tonumber(g and g.deckZ) or 0)
end

function Int.onDeck(g, pose, x, y, z)
    if not (g and pose and x and y) then return nil end
    local lu, lw = Int.toLocal(pose, x, y)
    if Int.isEnd(g) then
        local h = Int.zoneHeight(g, lu, lw)
        if not h then return nil end
        if math.abs((tonumber(z) or 0) - ((tonumber(pose.z) or 0) + h)) > Int.C.DECK_ZTOL then return nil end
        return lu, lw
    end
    if math.abs((tonumber(z) or 0) - Int.deckZ(g, pose)) > Int.C.DECK_ZTOL then return nil end
    if not Int.inside(g, lu, lw) then return nil end
    return lu, lw
end

-- onDeckPlan(g, pose, x, y) -> lu, lw: onDeck WITHOUT the height -- (x, y) over this car's deck (or, on
-- an end-door car, over one of its zones). For a SERVER, which never knows a player's height: it goes on
-- the wire as a BYTE, the integer level (Prediction.z; ENGINE_NOTES). The height is what the player's own
-- client claims (`cardeck`, Task 3.F phase 9-0); the server re-measures only this.
function Int.onDeckPlan(g, pose, x, y)
    if not (g and pose and x and y) then return nil end
    local lu, lw = Int.toLocal(pose, x, y)
    if Int.isEnd(g) then
        if not Int.zoneHeight(g, lu, lw) then return nil end
        return lu, lw
    end
    if not Int.inside(g, lu, lw) then return nil end
    return lu, lw
end

--------------------------------------------------------------------------
-- RIDING A MOVING CAR, AND JUMPING OFF IT (step 5c-2, 2026-09-28, ROLLING_STOCK_DESIGN 12.4.3-4).
-- A man on the deck when the train moves off RIDES INSIDE, PINNED WHERE HE STOOD (owner): his point in
-- the car's frame is taken on the tick the car stops standing and re-projected every tick after it
-- (REF's trick); he walks again once it stands. He may step off a MOVING car at an open doorway he is
-- standing in -- below JUMP_V it is the walk-out's own light roll (fallOutcome, as off a standing car),
-- from JUMP_V up it is vanilla's CAR CRASH (RR_CrewInjury) with the car's speed as the change of
-- velocity and no cab around him (JUMP_PROTECTION 1.0), and he always goes down.
--   ridePin(g, u, w) -> u, w   his point held BODY_R off every wall (a pin never stands in a doorway
--                              gap -- he cannot be carried out through it)
--   jumpKind(v)      -> "step" | "crash"
--   jumpSpot(g, side, u, hullHalf) -> u, w   where he lands: clear of the car's hull, whatever the
--                              kind -- a man put down inside the footprint of a rolling car is crushed
--   RIDE_LEASH -- the server holds a rider on his car while his packets put him within this many tiles
--                 of it: its copy of the car and his client's can stand several tiles apart at speed
--------------------------------------------------------------------------
Int.C.JUMP_V = 3.0
Int.C.JUMP_PROTECTION = 1.0
Int.C.JUMP_CLEAR = 0.60
Int.C.RIDE_LEASH = 30

function Int.ridePin(g, u, w)
    if Int.isEnd(g) then
        -- the caboose: wherever he stands in a zone, held there (a stair rider no lower than the
        -- bottom tread -- the mouth past it is the ground)
        local pu, pw = Int.zoneClamp(g, tonumber(u) or 0, tonumber(w) or 0, nil, true)
        return pu, pw
    end
    local r = Int.C.BODY_R
    local lu, lw = Int.walkHalf(g) - r, g.halfWid - r
    u = math.max(-lu, math.min(lu, tonumber(u) or 0))
    w = math.max(-lw, math.min(lw, tonumber(w) or 0))
    return u, w
end

function Int.jumpKind(v)
    return (math.abs(tonumber(v) or 0) >= Int.C.JUMP_V) and "crash" or "step"
end

-- RUN 4 #21 (2026-10-22): two men jumped at 4 and 6 m/s and were crushed a second later. The
-- landing is now CHOSEN, not assumed: candidates on his side, nearest first -- straight out,
-- then further out, then a pace or two along the car -- and the first one `isClear(u, w)`
-- accepts is taken (the client asks RR_Body.trainClearAt of every record it knows: the whole
-- train, its pad, its next JUMP_SWEEP_S of travel either way). None clear: nil, and the jump
-- is REFUSED out loud -- never a landing under a wheel. Without `isClear` the old single point.
Int.C.JUMP_PAD = 0.30          -- tiles beyond a unit's crush box (RR_Collider.EJECT_PAD: a body's radius)
Int.C.JUMP_SWEEP_S = 1.5       -- seconds of the train's travel the landing must stay clear of
Int.C.JUMP_SWEEP_LEAD = 3.0    -- tiles more either way: a client draws the train up to this far from the server
Int.C.JUMP_OUT_MAX = 2.0       -- tiles further out than the first point he may be put down
Int.C.JUMP_ALONG = { 0, 1, -1, 2, -2 }

function Int.jumpSpot(g, side, u, hullHalf, isClear)
    local w = math.max(g.halfWid + Int.C.STEP_OUT, (tonumber(hullHalf) or 0) + Int.C.JUMP_CLEAR)
    local s = sgn(side or 1)
    if not isClear then return u, s * w end
    u = tonumber(u) or 0
    local out = 0
    while out <= Int.C.JUMP_OUT_MAX + 1e-6 do
        for _, du in ipairs(Int.C.JUMP_ALONG) do
            local cu, cw = u + du, s * (w + out)
            if isClear(cu, cw) then return cu, cw end
        end
        out = out + 0.5
    end
    return nil
end

-- jumpSweep(v) -> tiles of route either way a landing must be clear of at speed v
function Int.jumpSweep(v)
    return math.abs(tonumber(v) or 0) * Int.C.JUMP_SWEEP_S + Int.C.JUMP_SWEEP_LEAD
end

--------------------------------------------------------------------------
-- A CAR'S WALL STOPS A BLOW (owner, 2026-10-03: "зомби можно толкнуть изнутри вагона через
-- закрытую дверь ... и то же касается ударов и прочей атаки"). Vanilla decides whether a swing,
-- a shove or a stomp can reach a target with LosUtil.lineClear over TILES, and a car has no
-- wall tiles (see the header: its walls are this file's arithmetic), so a man inside a shut
-- boxcar reached straight through the planking. The rule here is the same wall the walking
-- clamp uses: the line from attacker to target may cross the car's wall line only inside a
-- doorway whose door lets a body through; an end wall or a shut door is a wall.
--   wallBlocks(g, au, aw, bu, bw, openPos, openNeg) -> true when the segment A->B (car frame)
--     crosses the wall line anywhere a body could not pass. openPos / openNeg: the doors on the
--     +w / -w side let a body through. Both points inside the car, or the segment missing the
--     car altogether: false. A segment that goes in one side and out the other must pass BOTH.
--------------------------------------------------------------------------
local function crossingOpen(g, pu, pw, openPos, openNeg)
    if Int.isEnd(g) then
        -- the caboose: no side doorways -- a crossing is open only in an END doorway, and openPos /
        -- openNeg then mean the doorway at +u / -u (the adapter maps them from the doors' ends)
        if math.abs(pu) < g.halfLen - 1e-6 then return false end
        if math.abs(pw) > (g.endDoors.half or 0) then return false end
        if pu > 0 then return openPos == true end
        return openNeg == true
    end
    if math.abs(pw) < g.halfWid - 1e-6 then return false end   -- an end wall (or a corner)
    if not Int.doorAt(g, pu, 0) then return false end
    if pw > 0 then return openPos == true end
    return openNeg == true
end

function Int.wallBlocks(g, au, aw, bu, bw, openPos, openNeg)
    if not (g and au and aw and bu and bw) then return false end
    local L, W = g.halfLen, g.halfWid
    local aIn = math.abs(au) <= L and math.abs(aw) <= W
    local bIn = math.abs(bu) <= L and math.abs(bw) <= W
    if aIn and bIn then return false end
    local du, dw = bu - au, bw - aw
    -- Liang-Barsky: the part of A->B inside [-L, L] x [-W, W] is t in [t0, t1]
    local t0, t1 = 0, 1
    local p = { -du, du, -dw, dw }
    local q = { au + L, L - au, aw + W, W - aw }
    for k = 1, 4 do
        if p[k] == 0 then
            if q[k] < 0 then return false end          -- parallel to this edge and outside it
        else
            local t = q[k] / p[k]
            if p[k] < 0 then
                if t > t1 then return false end
                if t > t0 then t0 = t end
            else
                if t < t0 then return false end
                if t < t1 then t1 = t end
            end
        end
    end
    if not aIn and not crossingOpen(g, au + t0 * du, aw + t0 * dw, openPos, openNeg) then return true end
    if not bIn and not crossingOpen(g, au + t1 * du, aw + t1 * dw, openPos, openNeg) then return true end
    return false
end

--------------------------------------------------------------------------
-- AN END-DOOR CAR: THE CABOOSE'S ZONES (Task 3.F phase 3, 2026-10-08, ROLLING_STOCK_DESIGN 16.3).
-- A boxcar is a box with two doorways in its flanks and a climb at each. The caboose has no side
-- doorway at all: you WALK onto it, up one of four corner stairs that go down SIDEWAYS from the two
-- end platforms, and in through the hinged end door. So its inside is a set of ZONES in the car's
-- frame, each a rectangle a body's CENTRE may occupy (BODY_R already taken off every wall):
--   cab      the cabin, |u| <= halfLen - r, |w| <= halfWid - r, less the furniture
--   door s   the end doorway at u = s * (halfLen..wallOut): a corridor |w| <= endDoors.half - r from
--            the cabin through the wall onto the platform -- PRESENT ONLY WHILE THAT DOOR IS PASSABLE
--   plat s   the end platform, s*u in [wallOut + r, platform.u1 - r], |w| <= platform.halfW - r --
--            closed by its railings except at the stairs and the doorway
--   stair s,t   s*u in [stairs.u0 + r, stairs.u1 - r], t*w from the platform's edge out to the
--            bottom tread's outer edge PLUS `MOUTH` of level ground: the mouth is the stair's foot,
--            the strip a man walks up from -- it reaches past the hull clamp's padded box, so the
--            clamp never stands between him and the bottom step
-- The height of a point (zoneHeight): deckZ in the cabin, the doorway and on a platform; on a stair
-- the vanilla stair rule -- a continuous ramp (IsoGridSquare.getApparentZ), here from the rail at
-- wLow to the floor at wTop; 0 in the mouth; nil off the car.
-- The ends of the rule: a man who walks OUT of a stair's mouth has left the car (on foot, no fall --
-- it is a staircase); there is no other way off a standing caboose. A moving one carries him pinned
-- (ridePin) and he leaves it by jumping from a stair (5c-2's rule and prices).
--------------------------------------------------------------------------
Int.C.MOUTH_SIDE_EXIT = true -- walking out of a stair's mouth sideways is walking off the car
Int.C.MOUTH = 0.50        -- tiles of level ground past the bottom tread that still belong to the stair
Int.C.OVERLAP = 0.10      -- how far zones that meet overlap, so a body passes from one to the next
Int.C.VIEW_HYST = 0.10    -- decision 8: the view closes this far out of the doorway (no flicker)
-- The body's half-width against an END doorway's JAMBS (owner, 2026-10-13: he caught on the edge of
-- the doorway going in and out). The doorway is 0.902 tiles wide; at BODY_R 0.30 its corridor left his
-- centre a 0.30-wide slot, so any approach a hair off the axis met the jamb. The end walls' colliders
-- are trimmed on the DOOR side only: every other wall keeps BODY_R. Live; nil = BODY_R (the old slot).
Int.C.JAMB_R = 0.12
-- The body's half-width against a RAILING (owner, 2026-10-14: he caught on the railings running down
-- the steps). A caboose's stair is 0.744 tiles wide between its handrails, and at BODY_R 0.30 the
-- corridor left his centre 0.14 tiles -- any step a hair off its axis met a rail. Railings are thin
-- posts a body brushes past, not walls: the stair's OUTER side, the platform's sides and its end beam
-- take RAIL_R; walls keep BODY_R -- the cabin, the end wall's face, and the stair's INNER side, which
-- runs along that face (the random walk caught the first cut putting him in the wall there). Live;
-- nil = BODY_R (the old corridor).
Int.C.RAIL_R = 0.15
function Int.railR() return Int.C.RAIL_R or Int.C.BODY_R end

-- isEnd(g): an interior entered at its ENDS (the caboose) rather than through side doorways
function Int.isEnd(g)
    return type(g) == "table" and type(g.endDoors) == "table" and type(g.platform) == "table"
        and type(g.stairs) == "table"
end

local function rect(id, kind, s, t, u0, u1, w0, w1)
    return { id = id, kind = kind, s = s, t = t, u0 = math.min(u0, u1), u1 = math.max(u0, u1),
             w0 = math.min(w0, w1), w1 = math.max(w0, w1) }
end

-- zoneRects(g, openPos, openNeg, rideCap) -> the list of centre rectangles. openPos / openNeg: the
-- end doorway at +u / -u is passable. rideCap: a stair ends at its bottom tread, no mouth (riding).
-- The static ones are cached on g; the list handed back is a fresh one each call (small, and a
-- door that opens mid-walk must be seen at once).
function Int.zoneRects(g, openPos, openNeg, rideCap)
    local r, ov = Int.C.BODY_R, Int.C.OVERLAP
    local L, W, Wo = g.halfLen, g.halfWid, g.wallOut or g.halfLen
    local P, S, h = g.platform, g.stairs, g.endDoors.half or 0
    local out = { rect("cab", "cab", 0, 0, -(L - r), L - r, -(W - r), W - r) }
    for _, s in ipairs({ 1, -1 }) do
        -- NOT `(s > 0) and openPos or openNeg`: with openPos false that answers openNeg (the
        -- random-walk test caught a shut front door letting him through because the rear was open)
        local open
        if s > 0 then open = openPos else open = openNeg end
        local jr = Int.C.JAMB_R or r
        if open and h > jr then
            out[#out + 1] = rect("door" .. s, "door", s, 0, s * (L - r - ov), s * (P.u1 - r), -(h - jr), h - jr)
        end
        local rr = Int.railR()
        out[#out + 1] = rect("plat" .. s, "plat", s, 0, s * (Wo + r), s * (P.u1 - rr), -(P.halfW - rr), P.halfW - rr)
        local wOut = rideCap and S.wLow or (S.wLow + Int.C.MOUTH)
        for _, t in ipairs({ 1, -1 }) do
            -- the stair's INNER side runs along the end wall's face (0.055 off it): a wall, BODY_R;
            -- its OUTER side is the handrail: RAIL_R
            out[#out + 1] = rect("stair" .. s .. t, "stair", s, t, s * (S.u0 + r), s * (S.u1 - rr),
                                 t * (P.halfW - rr - ov), t * wOut)
        end
    end
    return out
end

local function inRect(q, u, w) return u >= q.u0 and u <= q.u1 and w >= q.w0 and w <= q.w1 end
local function clampRect(q, u, w)
    return math.max(q.u0, math.min(q.u1, u)), math.max(q.w0, math.min(q.w1, w))
end
local function overlaps(a, b) return a.u0 <= b.u1 and b.u0 <= a.u1 and a.w0 <= b.w1 and b.w0 <= a.w1 end

-- zoneHeight(g, u, w) -> the level offset above the car's z a man stands at here, or nil (off the car)
--   On the raw geometry, no body radius: it answers "what is under this point", for the stand test
--   (onDeck), the hold and the ramp.
function Int.zoneHeight(g, u, w)
    if not Int.isEnd(g) then return nil end
    local au, aw = math.abs(u), math.abs(w)
    local P, S, deck = g.platform, g.stairs, g.deckZ
    if au <= g.halfLen and aw <= g.halfWid then return deck end                 -- the cabin
    if au <= (g.wallOut or g.halfLen) and aw <= (g.endDoors.half or 0) then return deck end -- doorway
    if au >= (g.wallOut or g.halfLen) and au <= P.u1 and aw <= P.halfW then return deck end -- platform
    if au >= S.u0 and au <= S.u1 and aw >= S.wTop and aw <= S.wLow + Int.C.MOUTH then
        local run = S.wLow - S.wTop
        local k = (run > 0) and ((S.wLow - aw) / run) or 0
        if k < 0 then k = 0 elseif k > 1 then k = 1 end
        return deck * k
    end
    return nil
end

-- PHASE 7 (Task 3.F, owner 2026-10-13). Two questions about a point on an end-door car, on the raw
-- geometry like zoneHeight (no body radius -- "what is over this point", not "where may a centre go"):
--   sheltered(g, u, w) -- is he out of the RAIN here? The cabin, the end doorways, both platforms and
--     all four stairs (owner: dry on the platforms and the stairs too -- the caboose's roof overhangs
--     them). NOT the stair's mouth: that is level ground past the bottom tread, under nothing.
--   inCabin(g, u, w)   -- is he out of the WIND and in the stove's warmth? The cabin only: a platform
--     is open air on three sides.
function Int.sheltered(g, u, w)
    if not Int.isEnd(g) then return false end
    local au, aw = math.abs(u or 0), math.abs(w or 0)
    local P, S = g.platform, g.stairs
    if au <= g.halfLen and aw <= g.halfWid then return true end
    if au <= (g.wallOut or g.halfLen) and aw <= (g.endDoors.half or 0) then return true end
    if au >= (g.wallOut or g.halfLen) and au <= P.u1 and aw <= P.halfW then return true end
    if au >= S.u0 and au <= S.u1 and aw >= S.wTop and aw <= S.wLow then return true end
    return false
end
function Int.inCabin(g, u, w)
    if not Int.isEnd(g) then return false end
    return math.abs(u or 0) <= g.halfLen and math.abs(w or 0) <= g.halfWid
end

-- zoneOf(g, u, w, openPos, openNeg) -> the rect (from zoneRects) holding this centre, or nil
function Int.zoneOf(g, u, w, openPos, openNeg)
    for _, q in ipairs(Int.zoneRects(g, openPos, openNeg)) do
        if inRect(q, u, w) then return q end
    end
    return nil
end

-- pushFurniture(g, u, w) -> u, w: a body inside any furniture rectangle (grown by BODY_R) is put at
-- the NEAREST point that is inside none of them and still on the cabin's walkable floor. Pieces
-- touch once grown (a chair, its back and the table are one obstacle), so pushing out of one at a
-- time would bounce him from piece to piece; and a piece against a wall (the bunk, the cabinets) is
-- never left through the wall, or the cabin's own clamp would put him straight back inside it.
-- The nearest free point of a union of rectangles lies on their edge lines, so the candidates are
-- every pairing of {u, every rectangle's u-edges} with {w, every rectangle's w-edges}. Asked only when
-- he IS inside one (a rare tick), so its cost does not matter.
local function inFurniture(g, r, u, w)
    for _, f in ipairs(g.furniture or {}) do
        if u > f.u0 - r + 1e-9 and u < f.u1 + r - 1e-9 and w > f.w0 - r + 1e-9 and w < f.w1 + r - 1e-9 then return true end
    end
    return false
end
function Int.pushFurniture(g, u, w)
    local r = Int.C.BODY_R
    if not inFurniture(g, r, u, w) then return u, w end
    local lu, lw = g.halfLen - r, g.halfWid - r
    local us, ws = { u }, { w }
    for _, f in ipairs(g.furniture or {}) do
        us[#us + 1] = f.u0 - r; us[#us + 1] = f.u1 + r
        ws[#ws + 1] = f.w0 - r; ws[#ws + 1] = f.w1 + r
    end
    local best, bu, bw = nil, u, w
    for _, cu in ipairs(us) do
        if cu >= -lu and cu <= lu then
            for _, cw in ipairs(ws) do
                if cw >= -lw and cw <= lw then
                    local d = (cu - u) ^ 2 + (cw - w) ^ 2
                    if (best == nil or d < best) and not inFurniture(g, r, cu, cw) then best, bu, bw = d, cu, cw end
                end
            end
        end
    end
    return bu, bw
end

-- zoneClamp(g, u, w, from, rideCap, openPos, openNeg) -> u, w, rect: the point held in the zones --
-- in the rect `from` if given (and it is in the list), else the rect holding it, else the nearest
function Int.zoneClamp(g, u, w, from, rideCap, openPos, openNeg)
    local rects = Int.zoneRects(g, openPos ~= false, openNeg ~= false, rideCap)
    local best, bd, bu, bw = nil, nil, u, w
    for _, q in ipairs(rects) do
        if (from == nil or q.id == from) and inRect(q, u, w) then best = q; break end
    end
    if not best then
        for _, q in ipairs(rects) do
            local cu, cw = clampRect(q, u, w)
            local d = (cu - u) ^ 2 + (cw - w) ^ 2
            if (from == nil or q.id == from) and (not bd or d < bd) then best, bd, bu, bw = q, d, cu, cw end
        end
        if not best then return Int.zoneClamp(g, u, w, nil, rideCap, openPos, openNeg) end
        u, w = bu, bw
    end
    if best.kind == "cab" then
        u, w = Int.pushFurniture(g, u, w)
        u, w = clampRect(best, u, w)
    end
    return u, w, best
end

-- THE CORNER SLIDE (owner, 2026-10-15: "press into the railing on the platform, turn 90 degrees
-- towards the steps and walk -- he catches on something"). The stair's band along the car (u 4.514..
-- 4.808 on the caboose) is narrower than the platform's (4.459..4.944): its outer side is the stair's
-- handrail, which stands 0.136 inboard of the end railing, and its inner side 0.055 off the end wall.
-- A man walking along the end railing towards the steps meets that notch head on: out of the platform,
-- not yet in the stair, held where he is until he backs off -- a corner a vanilla wall would have
-- slid him round. So when his step leaves every zone, and a zone that overlaps
-- his lies AHEAD of his push within SLIDE_MAX of him, he is slid towards it at his own pace: straight
-- if the way is inside the two zones, else first along his zone to the patch they share. Never out of
-- the two zones (both are walkable, and they overlap), never to a zone behind him, never further than
-- SLIDE_MAX round a corner -- so no wall turns into a funnel. SLIDE_MAX = 0 turns it off.
Int.C.SLIDE_MAX = 0.2
local function segOut(pu, pw, du, dw, q, from)
    -- the share t of the segment p + t*d inside q, from t=0 (from = 0) or to t=1 (from = 1)
    local lo, hi = 0, 1
    for _, ax in ipairs({ { pu, du, q.u0, q.u1 }, { pw, dw, q.w0, q.w1 } }) do
        local p, d, a, b = ax[1], ax[2], ax[3], ax[4]
        if math.abs(d) < 1e-12 then
            if p < a - 1e-9 or p > b + 1e-9 then return nil end
        else
            local t1, t2 = (a - p) / d, (b - p) / d
            if t1 > t2 then t1, t2 = t2, t1 end
            if t1 > lo then lo = t1 end
            if t2 < hi then hi = t2 end
        end
    end
    if lo > hi + 1e-9 then return nil end
    if from == 0 then return hi end
    return lo
end
function Int.cornerSlide(rects, A, u0, w0, u1, w1)
    local smax = Int.C.SLIDE_MAX or 0
    if smax <= 0 then return nil end
    local du, dw = u1 - u0, w1 - w0
    local L = math.sqrt(du * du + dw * dw)
    if L < 1e-6 then return nil end
    local best, bd, bu, bw = nil, nil, nil, nil
    for _, N in ipairs(rects) do
        if N ~= A and overlaps(A, N) then
            local tu, tw = clampRect(N, u1, w1)
            if (tu - u0) * du + (tw - w0) * dw > 1e-9 then
                local O = { u0 = math.max(A.u0, N.u0), u1 = math.min(A.u1, N.u1),
                            w0 = math.max(A.w0, N.w0), w1 = math.min(A.w1, N.w1) }
                local ou, ow = clampRect(O, u0, w0)
                if (ou - u0) ^ 2 + (ow - w0) ^ 2 <= smax * smax + 1e-12 then
                    -- the way to T: straight if it never leaves A then N, else to the shared patch first
                    local gu, gw = tu - u0, tw - w0
                    local a = segOut(u0, w0, gu, gw, A, 0)
                    local b = segOut(u0, w0, gu, gw, N, 1)
                    local xu, xw = tu, tw
                    if not (a and b and b <= a + 1e-9) then xu, xw = clampRect(O, tu, tw) end
                    local d = (tu - u1) ^ 2 + (tw - w1) ^ 2
                    if not bd or d < bd then best, bd, bu, bw = N, d, xu, xw end
                end
            end
        end
    end
    if not best then return nil end
    local ru, rw = bu - u0, bw - w0
    local rl = math.sqrt(ru * ru + rw * rw)
    if rl < 1e-9 then return nil end
    local k = math.min(1, L / rl)
    local nu, nw = u0 + ru * k, w0 + rw * k
    if inRect(best, nu, nw) then return nu, nw, best end
    if inRect(A, nu, nw) then return nu, nw, A end
    return nil
end

-- zoneWalk(g, u0, w0, u1, w1, openPos, openNeg, push) -> u, w, exit, rect
--   THE WHOLE WALKING RULE for an end-door car. (u0, w0) is where he was (already legal), (u1, w1)
--   where the engine moved him. Accepted when it is in the rect he was in, or in a rect that
--   overlaps it (he walked from one zone into the next); otherwise held in his rect. Out past a
--   stair's mouth = exit "ground" (nothing clamped -- he walked off). Furniture pushes him out in the
--   cabin; `push(u, w) -> u, w`, if given, is an extra push from the adapter, after which he is held in
--   the zones again (the caboose passes none: an open or moving door leaf is NOT a wall -- owner,
--   2026-10-09, it trapped a man between the leaf and the wall).
function Int.zoneWalk(g, u0, w0, u1, w1, openPos, openNeg, push)
    local rects = Int.zoneRects(g, openPos, openNeg)
    local A = nil
    for _, q in ipairs(rects) do if inRect(q, u0, w0) then A = q; break end end
    if not A then
        -- he is in no zone (a door shut on him in the doorway; a load): the nearest one takes him
        local u, w, q = Int.zoneClamp(g, u1, w1, nil, false, openPos, openNeg)
        return u, w, nil, q
    end
    local B = nil
    if inRect(A, u1, w1) then B = A
    else
        for _, q in ipairs(rects) do
            if q ~= A and overlaps(A, q) and inRect(q, u1, w1) then B = q; break end
        end
    end
    if not B and A.kind == "stair" then
        -- off the stair's outer end -- or off its MOUTH in any direction: the mouth is level ground,
        -- so walking out of it sideways is walking off the car too (owner, 2026-10-14)
        local onMouth = math.abs(w0) > (g.stairs.wLow or 0)
        if A.t * w1 > A.t * (A.t > 0 and A.w1 or A.w0) or (onMouth and Int.C.MOUTH_SIDE_EXIT) then
            return u1, w1, "ground", A
        end
    end
    local u, w = u1, w1
    if not B then
        B = A; u, w = clampRect(A, u1, w1)
        local su, sw, sq = Int.cornerSlide(rects, A, u0, w0, u1, w1)
        if su then u, w, B = su, sw, sq end
    end
    if B.kind == "cab" then u, w = Int.pushFurniture(g, u, w) end
    if push then u, w = push(u, w) end
    if not inRect(B, u, w) then
        local cu, cw, q = Int.zoneClamp(g, u, w, nil, false, openPos, openNeg)
        u, w, B = cu, cw, q
        if B.kind == "cab" then u, w = Int.pushFurniture(g, u, w); u, w = clampRect(B, u, w) end
    end
    return u, w, nil, B
end

-- viewOpen(g, wasOpen, u, w) -> the car seen from inside? DECISION 8 (owner, 2026-10-08): the walls go
-- only once his centre has ENTERED THE DOORWAY -- inside the end wall's thickness, |w| < the doorway's
-- half -- or is in the cabin; on a platform or a stair the caboose is drawn shut. It closes again only
-- VIEW_HYST out of the doorway, so standing on the threshold does not flicker.
function Int.viewOpen(g, wasOpen, u, w)
    if not Int.isEnd(g) then return false end
    local au, aw = math.abs(u), math.abs(w)
    local h, Wo = g.endDoors.half or 0, g.wallOut or g.halfLen
    if au <= g.halfLen and aw <= g.halfWid then return true end
    if au <= Wo and aw < h then return true end
    if wasOpen and au <= Wo + Int.C.VIEW_HYST and aw < h + Int.C.VIEW_HYST then return true end
    return false
end

-- DAYLIGHT THROUGH THE WINDOWS (owner, 2026-10-09: "inside it is very dark, with windows it should be
-- lighter"). A standing caboose is a vanilla ROOM (part XV: cut walls and a roof over the cabin), and
-- the engine lights a room's squares as the inside of a building with no window -- it does not know
-- the model has glass. So while a man is inside, the adapter keeps a light source by each window
-- span and under the cupola, its brightness a share of the OUTDOOR ambient (ClimateManager.getAmbient,
-- the light the engine gives the street): bright at noon, grey in rain, nothing at night.
--   windowLight(ambient) -> the light level (0..WINDOW_MAX) a window source gives
--   windowSpots(g, openPos, openNeg) -> { {u, w}, ... }: one source inside each window of BOTH sides
--     (six on the caboose), one under the cupola, and one inside each END doorway whose door is open
--     (openPos / openNeg: the doorway at +u / -u) -- the light an open door lets in.
-- Second pass (owner, 2026-10-09: "not lit enough -- several windows and the open doors"): the first
-- cut had four sources (one per window SPAN and the cupola) at 0.75 of the outdoor light.
-- Third pass (owner, 2026-10-12: "turn the window light down a lot -- a caboose's windows are small"):
-- 1.0 was the full street light, and the engine DOUBLES a channel (LightingJNI), so anything above 0.5
-- was already saturated white. 0.3: a window tile reads ~0.6 at noon, proportionally less in rain and at
-- dusk; the cabin lamps (phase 5) are what lights it for reading.
Int.C.WINDOW_SHARE = 0.3
Int.C.WINDOW_MAX = 0.3
Int.C.WINDOW_RADIUS = 3
Int.C.WINDOW_IN = 0.6     -- tiles in from the side wall a window's source stands
Int.C.DOOR_IN = 0.5       -- tiles in from the end wall an open doorway's source stands

function Int.windowLight(ambient)
    local a = tonumber(ambient) or 0
    local v = a * Int.C.WINDOW_SHARE
    if v < 0 then v = 0 elseif v > Int.C.WINDOW_MAX then v = Int.C.WINDOW_MAX end
    return v
end

function Int.windowSpots(g, openPos, openNeg)
    local out = { { u = 0, w = 0 } }
    if not g then return out end
    local w = (g.halfWid or 0) - Int.C.WINDOW_IN
    for _, wdw in ipairs(g.windows or {}) do
        if wdw.u0 and wdw.u1 then
            local u = 0.5 * (wdw.u0 + wdw.u1)
            out[#out + 1] = { u = u, w = w }
            out[#out + 1] = { u = u, w = -w }
        end
    end
    local du = (g.halfLen or 0) - Int.C.DOOR_IN
    if openPos then out[#out + 1] = { u = du, w = 0 } end
    if openNeg then out[#out + 1] = { u = -du, w = 0 } end
    return out
end

-- stairSide(g, u, w) -> t (+1 / -1: the flank the stair goes down) when (u, w) is on a stair, else nil
function Int.stairSide(g, u, w)
    if not Int.isEnd(g) then return nil end
    local S = g.stairs
    local au, aw = math.abs(u), math.abs(w)
    if au >= S.u0 and au <= S.u1 and aw >= S.wTop then return (w < 0) and -1 or 1 end
    return nil
end

print("[Railroader] RR_CarInterior.lua: loaded OK (car floors, doorways, the fall, the caboose's zones)")

return Int
