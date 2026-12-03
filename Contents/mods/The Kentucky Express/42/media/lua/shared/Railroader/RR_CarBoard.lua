--***********************************************************************
-- Railroader / RR_CarBoard -- ZOMBIES THAT GET INTO A BOXCAR (owner, 2026-09-25).
--
-- PURE. No engine call anywhere in this file (hard rule 3); the adapter is
-- client/Railroader/RR_CarBoarders.lua.
--
-- WHY. A man standing in the middle of a boxcar with its doors open was out of reach of every
-- zombie on the ground and could shoot and swing at them for free. So SOME zombies climb in:
-- EVERY zombie at an OPEN doorway has a chance on each try -- there is no climber TYPE any more
-- (owner, 2026-09-26: with a type, the climbers at the front of a crowd got in and the rest of
-- the crowd, none of them climbers, then walled the doorway off for good) -- while
-- their target is on that car's deck.
--
-- HOW IT LOOKS (owner, 2026-09-25, second pass): NOT an arc and NOT a climb clip. The zombie is
-- moved in ONE frame onto the deck, straight across the sill -- no movement along the car -- and
-- LAND_DEPTH inside the wall line (see THE DEPTH below), and it arrives
-- ALREADY LYING, face down, head into the car: vanilla's own "on the floor at once" recipe
-- (BentFences.java:405-407 -- setOnFloor + setFallOnFront + setHitReaction("Floor")). The
-- "Floor" reaction is ragdoll-safe by construction: hitreaction/to_hitreaction-ragdoll.xml
-- excludes it (`hitreaction != Floor`), so a game with ragdolls on still takes the animated
-- floor path and nothing is handed to physics at a floorless z.
--
-- THE FLOOR'S EDGE, MEASURED (2026-09-25, owner: "zombies pass through part of the decking").
-- In a doorway the deck's top face (RR_BX40S_Floor at Z 1.076 m) reaches |X| 1.429 m = 1.500
-- tiles -- outboard of the wall line (1.413) -- and the first cut held a zombie's CENTRE at
-- 1.513, i.e. its body in the floor. Now: a zombie on the ground stands its body radius
-- (ZOMBIE_R) off that edge -- 0.45 since the owner's second pass ("+0.2 wider"); a zombie on
-- the deck may lie out to EDGE_OUT past it before it drops. The edge is the kind's
-- `interior.floorWid`; a kind without one uses the wall line.
--
-- THE DEPTH (owner, 2026-09-25, third pass): landed just inside the edge, it lay 10-20 s --
-- the zombies still pressing at the doorway counted as STANDING ON IT. Vanilla restarts a
-- lying zombie's getup timer while any standing character is within reach of its spine, calves
-- or head (IsoGameCharacter.isBeingSteppedOn -> ZombieOnGroundState.isCharacterStandingOnOther:
-- a probe up to 0.3 in front of the stander, bone radius 0.32 spine / 0.18 calf / 0.28 head).
-- So it lands deep: LAND_DEPTH inside the wall line, which leaves STEP_CLEAR between its origin
-- and a zombie at the hold line -- room for its legs (it lies head-in, legs toward the door)
-- plus that probe. A bigger step across the sill is the price, and the owner chose it.
--
-- THE BITE FROM THE GROUND (owner, 2026-09-25). Vanilla refuses it twice: getShouldAttack
-- (IsoZombie.java:1097) and the damage check (AttackState.triggerPlayerReaction) both need
-- |dz| < 0.2, and the deck is 0.46 up -- and the `battack` variable is a read-only getter, so
-- the attack state cannot be entered from Lua. So the bite is ours, with vanilla's own damage:
-- a zombie at the sill within BITE_R (vanilla's attackRange, measured flat) of a man on the
-- deck, standing, not shoving it off from the front, bites every BITE_EVERY s through
-- BodyDamage.AddRandomDamageFromZombie -- the call AttackState makes, with its bite / scratch /
-- laceration odds, its drag-down and its hit reaction on him. The zombie keeps its pressing
-- animation: its own attack clip is the one part that is out of reach.
--
-- THE BALANCE (owner, 2026-09-25: "в остальном баланс ок"):
--   who     -- BASE_SHARE of the dead (a share of 0.25 with the sandbox's "navigate and use
--              doors" cognition, a lerp towards it with "random" by DoorOpeningPercentage),
--              sprinters x SPRINTER_MULT; never a crawler, a fake-dead or a "useless" one.
--   when    -- its target on that car's deck, it standing in the open doorway for PRESS_MIN s,
--              then a try every TRY_EVERY s at P_SOLO + P_PER_NEIGHBOUR per other zombie at the
--              same doorway (they climb over each other), capped at P_MAX.
--   flow    -- one boarder per doorway per DOOR_COOLDOWN s, at most MAX_ON_DECK on one deck.
--   landing -- a man within TACKLE_R of the landing spot is knocked down on TACKLE_P
--              (Graceful x0.5, Clumsy x1.5); otherwise CRAWLER_P of them stay down as crawlers
--              (vanilla crawlers attack from the floor; a knocked-down zombie does not), the
--              rest get up by vanilla's own timer.
--***********************************************************************

RR = RR or {}
local B = {}
RR.CarBoard = B

B.C = {
    SHARE           = nil,   -- THE KNOB: a factor on EVERY try (owner, 2026-09-26). A number (0..1) =
                             --   that factor for every zombie, sprinters still x SPRINTER_MULT; nil =
                             --   by the sandbox's cognition, the two rows below. Per try, not per zombie:
                             --   chance of one try = attemptChance(neighbours) x this (tryChance).
    BASE_SHARE      = 0.10,  -- factor, sandbox cognition "basic"/"navigate"
    SHARE_DOORS     = 0.25,  -- with cognition 1 ("navigate + use doors")
    SPRINTER_MULT   = 2.0,
    SHARE_MAX       = 0.90,
    PRESS_MIN       = 2.0,   -- s at the doorway before the first try (THE TIMER)
    PRESS_GRACE     = 1.0,   -- s a pressing zombie may step out of the doorway band (jostled) before
                             --   its timer starts again from zero (0 = the first cut: any tick out)
    TRY_EVERY       = 3.0,   -- s between tries
    P_SOLO          = 0.30,
    P_PER_NEIGHBOUR = 0.15,
    P_MAX           = 0.80,
    DOOR_COOLDOWN   = 6.0,   -- s: one boarder per doorway per this long
    MAX_ON_DECK     = 3,
    ZOMBIE_R        = 0.45,  -- tiles: a zombie on the ground stands this far off the floor's edge
                             --   (0.25 + the owner's 0.2, 2026-09-25)
    EDGE_OUT        = 0.10,  -- tiles: a zombie on the deck drops once past the edge by this much
    LAND_DEPTH      = 0.80,  -- tiles: where it lands, INSIDE the wall line (clear of the doorway crowd)
    STEP_CLEAR      = 1.20,  -- tiles: the gap LAND_DEPTH must leave to a zombie at the hold line
                             --   (legs ~0.6 + the stepped-on probe ~0.6); asserted by the suite
    BAND_OUT        = 0.60,  -- tiles past the hull clamp that still count as "at the doorway"
    BAND_WIDTH      = nil,   -- THE KNOB for the doorway's width, tiles along the car, centred on the
                             --   door: nil = the door itself less a body radius each side (boxcar:
                             --   2 x (1.567 - 0.30) = 2.53 of a 3.13-tile door). Wider takes zombies
                             --   beside the door too; they still land INSIDE the doorway (landSpot).
    TACKLE_R        = 1.0,
    TACKLE_P        = 0.25,
    TACKLE_GRACEFUL = 0.5,
    TACKLE_CLUMSY   = 1.5,
    TACKLE_MAX      = 0.90,
    CRAWLER_P       = 0.30,
    BITE_R          = 0.92,  -- tiles, flat: vanilla's attackRange 0.72 (IsoZombie.java:1110) + the
                             --   0.2 the hold line moved out, so "at the doorway" reaches as far as it did
    BITE_WINDUP     = 0.6,   -- s in reach before the first bite
    BITE_EVERY      = 1.5,   -- s between bites of one zombie
    -- where a bite from the ground lands (owner, 2026-09-26): what a zombie standing on the ground
    -- reaches of a man ~1.1 m above it. Vanilla's own pick for a STANDING zombie is hands..neck
    -- (BodyDamage.java:1355) -- the man's upper body, as if level with it -- and never a leg.
    BITE_PARTS      = { "UpperLeg_L", "UpperLeg_R", "LowerLeg_L", "LowerLeg_R", "Foot_L", "Foot_R", "Groin" },
    MAX_DOWN        = 5,     -- s: its getup timer is zeroed after this long down (0 = vanilla alone).
                             --   Owner 2026-09-26: a boarder stayed down for tens of seconds with no
                             --   crowd at the doorway. Vanilla RESTARTS the timer while anyone stands
                             --   over it (isBeingSteppedOn), and no write of ours can win that race --
                             --   so if it still lies after this, the log line below names the stander.
    DOWN_LOG        = 8,     -- s: a boarder down this long prints why, once per spell
    DEATH_OUT       = 0.05,  -- tiles past the hull clamp a killed boarder is laid, outside the doorway
    -- A BOARDER KILLED ON THE DECK GOES INTO THE CAR'S HOLD (owner, 2026-09-26, option 2): the
    -- section under it, else the next one out, as vanilla's corpse ITEM (Base.CorpseMale/Female,
    -- weight 20) -- the death animation plays out on the floor first, the body lies CORPSE_LINGER,
    -- then IsoDeadBody.becomeCorpseItem(true) and AddItem. No section with room: it falls out of
    -- the nearest open doorway (deathSpot), as before.
    -- THE ROOM IS OURS TO MEASURE, NOT VANILLA'S (2026-09-26, read in the LIVE jar after the first
    -- try threw): ItemContainer.canHumanCorpseFit(IsoGameCharacter) lets a corpse into a plain
    -- container only when its TYPE is on a vanilla whitelist (bin, crate, dumpster, fridge,
    -- locker, ...) -- our "rrhold" is not, and it is a save format that cannot be renamed. So a
    -- section fits a corpse when its free weight holds one (corpseFits), and AddItem does not ask
    -- the whitelist. The flip side, said plainly: vanilla will not let the PLAYER put a corpse
    -- into the hold by hand; taking one out works.
    CORPSE_WEIGHT   = 20,    -- IsoGameCharacter.getWeightAsCorpse() (the live jar)
    CORPSE_LINGER   = 0.75,  -- s the body lies on the deck before it is stowed
    CORPSE_MAX      = 8.0,   -- s: still no body by then -> let it go (it falls where it is)
    -- ROUND TO THE DOOR (owner, 2026-09-26): a zombie chasing a man inside the car walks straight at
    -- him and ends up pressed against the plating wherever that is. Vanilla re-aims a chasing zombie
    -- at the man's position every tick (WalkTowardState.execute -> pathToCharacter) and its path
    -- finder cannot see the car (not a BaseVehicle, no wall tiles), so no door is ever "chosen". So
    -- a zombie pressed against the car is SLID along the car's outline towards the nearest open
    -- doorway, at walking pace, facing the way it goes -- its own walk-in-place is the legs.
    STEER           = true,
    STEER_CONTACT   = 0.40,  -- tiles: this close to the outline counts as pressed against the car
    STEER_SPEED     = { [1] = 2.2, [2] = 1.1, [3] = 0.7 },  -- tiles/s by getSpeedType: sprinter,
                             --   fast shambler, shambler; anything else takes [3]
}

local function sgn(v) return (v < 0) and -1 or 1 end

-- edge(g) -> the floor's outer edge in a doorway, tiles off the centreline
function B.edge(g) return tonumber(g.floorWid) or g.halfWid end
-- holdLine(g) -> where a zombie on the ground stands at an open doorway (its body at the edge)
function B.holdLine(g) return B.edge(g) + B.C.ZOMBIE_R end
-- dropLine(g) -> a zombie on the deck past this, in a doorway, has walked off the edge
function B.dropLine(g) return B.edge(g) + B.C.EDGE_OUT end

local function clamp01(v) return math.max(0, math.min(1, v)) end

-- share(ctx) -> the factor on every try of THIS zombie (0 = it never climbs).
--   ctx = { cognition = 1..4 (sandbox ZombieLore.Cognition), doorPct = 0..100,
--           sprinter, crawler, useless, fakeDead }
function B.share(ctx)
    local C = B.C
    ctx = ctx or {}
    if ctx.crawler or ctx.useless or ctx.fakeDead then return 0 end
    local s = C.BASE_SHARE
    local cog = tonumber(ctx.cognition)
    if tonumber(C.SHARE) then
        s = tonumber(C.SHARE)
    elseif cog == 1 then
        s = C.SHARE_DOORS
    elseif cog == 4 then
        local k = clamp01((tonumber(ctx.doorPct) or 0) / 100)
        s = C.BASE_SHARE + (C.SHARE_DOORS - C.BASE_SHARE) * k
    end
    if ctx.sprinter then s = s * C.SPRINTER_MULT end
    return math.max(0, math.min(C.SHARE_MAX, s))
end

-- tryChance(neighbours, ctx) -> the chance that ONE try of this zombie gets it over the sill
function B.tryChance(neighbours, ctx)
    return B.attemptChance(neighbours) * B.share(ctx)
end

-- bitePart(r) -> the BodyPartType name a bite from the ground lands on, r uniform in [0, 1)
function B.bitePart(r)
    local parts = B.C.BITE_PARTS or {}
    if #parts == 0 then return nil end
    local i = math.min(#parts, 1 + math.floor((tonumber(r) or 0) * #parts))
    return parts[i]
end

-- attemptChance(neighbours) -> the chance of one try, `neighbours` = other zombies at the doorway
function B.attemptChance(neighbours)
    local C = B.C
    local n = math.max(0, tonumber(neighbours) or 0)
    return math.max(0, math.min(C.P_MAX, C.P_SOLO + C.P_PER_NEIGHBOUR * n))
end

-- tryDue(pressT, sinceTry) -> may a pressing zombie roll now?
function B.tryDue(pressT, sinceTry)
    local C = B.C
    if (tonumber(pressT) or 0) < C.PRESS_MIN then return false end
    return sinceTry == nil or sinceTry >= C.TRY_EVERY
end

-- doorFree(sinceLast, onDeck) -> does the flow allow another boarder through this doorway?
function B.doorFree(sinceLast, onDeck)
    local C = B.C
    if (tonumber(onDeck) or 0) >= C.MAX_ON_DECK then return false end
    return sinceLast == nil or sinceLast >= C.DOOR_COOLDOWN
end

-- inDoorway(g, u, w, hullW) -> side, dc   (nil when (u, w) is not in front of a doorway)
--   Outside the car, the zombie's WHOLE BODY within a doorway's span (BODY_R off each jamb),
--   from the sill line out to the hull clamp plus BAND_OUT. dc = the doorway's centre u.
function B.inDoorway(g, u, w, hullW, bodyR)
    local r = bodyR or 0.30
    local aw = math.abs(w)
    if aw < g.halfWid - 0.15 then return nil end
    if aw > math.max(g.halfWid, hullW or g.halfWid) + B.C.BAND_OUT then return nil end
    for _, d in ipairs(g.doors or {}) do
        local lim = B.bandHalf(d, r)
        if lim > 0 and math.abs(u - (d.c or 0)) <= lim then
            return (w < 0) and -1 or 1, (d.c or 0)
        end
    end
    return nil
end

-- bandHalf(d, r) -> half the width, along the car, of the band that counts as "at this doorway"
function B.bandHalf(d, r)
    local bw = tonumber(B.C.BAND_WIDTH)
    if bw then return math.max(0, bw * 0.5) end
    return (d.half or 0) - (r or 0.30)
end

-- keepPress(outFor) -> is a zombie that left the band this long ago still "pressing"?
function B.keepPress(outFor)
    return (tonumber(outFor) or 0) < (B.C.PRESS_GRACE or 0)
end

-- sillClamp(g, w) -> w' : at an open doorway a zombie on the ground stands at holdLine -- its
--   body against the floor's edge, not in it. The test boundary and the target are the SAME
--   line (the v1.0.2 lesson: no band for a body to creep through between ticks).
function B.sillClamp(g, w)
    local lim = B.holdLine(g)
    if math.abs(w) < lim then return sgn(w) * lim end
    return w
end

-- landSpot(g, side, u) -> u, w : straight across the sill, u unchanged, LAND_DEPTH inside the wall
--   line (never past the centreline)
--   u is held inside the nearest doorway's OWN span, so a zombie taken from a band wider than the
--   door (BAND_WIDTH) still comes in through the doorway and not through the wall beside it.
function B.landSpot(g, side, u, bodyR)
    local r = bodyR or 0.30
    local best, bd = nil, nil
    for _, d in ipairs(g.doors or {}) do
        local dd = math.abs(u - (d.c or 0))
        if not bd or dd < bd then best, bd = d, dd end
    end
    if best then
        local lim = math.max(0, (best.half or 0) - r)
        u = (best.c or 0) + math.max(-lim, math.min(lim, u - (best.c or 0)))
    end
    return u, side * math.max(0, g.halfWid - B.C.LAND_DEPTH)
end

-- onDeck(g, u, w): is (u, w) over the deck -- inside the walls, or out on a doorway's floor
function B.onDeck(g, u, w, bodyR)
    if math.abs(u) > g.halfLen then return false end
    local aw = math.abs(w)
    if aw <= g.halfWid then return true end
    if aw > B.dropLine(g) then return false end
    for _, d in ipairs(g.doors or {}) do
        if math.abs(u - (d.c or 0)) <= math.max(0, (d.half or 0) - (bodyR or 0.30)) then return true end
    end
    return false
end

-- deckRule(g, u, w, Int) -> u', w', exitSide : the walking rule for a zombie ON the deck. In a
--   doorway it may lie or stand out to dropLine (u held inside the doorway) and drops past it;
--   everywhere else RR_CarInterior.constrain keeps it off the walls. A shut door is the caller's
--   business: it hands in the geometry with that side's doorway walled in.
function B.deckRule(g, u, w, Int)
    local r = Int.C.BODY_R
    if math.abs(w) > g.halfWid - r then
        local d = Int.doorAt(g, u, -r)
        if d then
            local lim = math.max(0, (d.half or 0) - r)
            u = (d.c or 0) + math.max(-lim, math.min(lim, u - (d.c or 0)))
            if math.abs(w) > B.dropLine(g) then return u, w, sgn(w) end
            return u, w, nil
        end
    end
    local nu, nw = Int.constrain(g, u, w)
    return nu, nw, nil
end

-- biteOk(ctx) -> may a zombie at the sill bite the man now?
--   ctx = { dist (flat), manOnDeck, manOnFloor, zOnFloor, shoveFront, inReach (s), sinceBite (s) }
function B.biteOk(ctx)
    local C = B.C
    ctx = ctx or {}
    if not ctx.manOnDeck or ctx.manOnFloor or ctx.zOnFloor or ctx.shoveFront then return false end
    local d = tonumber(ctx.dist)
    if d == nil or d > C.BITE_R then return false end
    if (tonumber(ctx.inReach) or 0) < C.BITE_WINDUP then return false end
    return ctx.sinceBite == nil or ctx.sinceBite >= C.BITE_EVERY
end

-- tackleChance(ctx) -> ctx = { dist, graceful, clumsy, onFloor }
function B.tackleChance(ctx)
    local C = B.C
    ctx = ctx or {}
    if ctx.onFloor then return 0 end
    local d = tonumber(ctx.dist)
    if d == nil or d > C.TACKLE_R then return 0 end
    local p = C.TACKLE_P
    if ctx.graceful then p = p * C.TACKLE_GRACEFUL end
    if ctx.clumsy then p = p * C.TACKLE_CLUMSY end
    return math.max(0, math.min(C.TACKLE_MAX, p))
end

-- outcome(rTackle, rCrawl, ctx) -> tackled, crawler  (a tackle and a crawler are exclusive:
--   a zombie that took a man down gets up to go after him)
function B.outcome(rTackle, rCrawl, ctx)
    if (tonumber(rTackle) or 1) < B.tackleChance(ctx) then return true, false end
    return false, (tonumber(rCrawl) or 1) < B.C.CRAWLER_P
end

-- deathSpot(g, u, w, openPlus, openMinus, hullW) -> side, u', w'  (nil = no open doorway)
--   A boarder killed on the deck falls OUT of the nearest open doorway instead of dropping
--   through the floor under the car (owner, 2026-09-26): the side it is on if that door is open,
--   else the other; along the car held inside that doorway; across, just past the hull clamp so
--   the collider does not shove the body. No open doorway: nil, and it falls where it is.
function B.deathSpot(g, u, w, openPlus, openMinus, hullW, bodyR)
    local r = bodyR or 0.30
    local side = (w < 0) and -1 or 1
    local function open(s) if s > 0 then return openPlus else return openMinus end end
    if not open(side) then
        if open(-side) then side = -side else return nil end
    end
    local best, bd = nil, nil
    for _, d in ipairs(g.doors or {}) do
        local dd = math.abs(u - (d.c or 0))
        if not bd or dd < bd then best, bd = d, dd end
    end
    if not best then return nil end
    local lim = math.max(0, (best.half or 0) - r)
    local nu = (best.c or 0) + math.max(-lim, math.min(lim, u - (best.c or 0)))
    local out = math.max(B.holdLine(g), hullW or 0) + B.C.DEATH_OUT
    return side, nu, side * out
end

-- pmod(a, b): a modulo b in [0, b) on EITHER VM. Kahlua's `%` is a - (int)(a/b)*b -- TRUNCATED, the
-- remainder takes the sign of a (KahluaThread.primitiveMath, OP_MOD: ddiv, d2i) -- while Lua 5.4's,
-- which every test here runs on, is FLOORED. Found in game 2026-10-15: the steer round a caboose
-- read a negative remainder as the shortest way and put zombies at the opposite stair in one tick.
local function pmod(a, b) return a - math.floor(a / b) * b end

-- THE OUTLINE: the rectangle |u| <= A, |w| <= W (the car's keep-out, pad included), walked as one
-- loop. s runs 0..4A+4W: along the +W side from u=+A to -A, down the -A end, back along -W, up +A.
function B.perimLen(A, W) return 4 * A + 4 * W end

-- toPerim(A, W, u, w) -> s of the nearest point of the outline (a point inside goes to its nearest side)
function B.toPerim(A, W, u, w)
    local cu = math.max(-A, math.min(A, u))
    local cw = math.max(-W, math.min(W, w))
    if math.abs(u) <= A and math.abs(w) <= W then
        if (A - math.abs(u)) < (W - math.abs(w)) then cu = sgn(u) * A else cw = sgn(w) * W end
    end
    if cw >= W then return A - cu end
    if cw <= -W then return 2 * A + 2 * W + (cu + A) end
    if cu <= -A then return 2 * A + (W - cw) end
    return 4 * A + 2 * W + (cw + W)
end

-- fromPerim(A, W, s) -> u, w
function B.fromPerim(A, W, s)
    local L = B.perimLen(A, W)
    s = pmod(s, L)
    if s <= 2 * A then return A - s, W end
    s = s - 2 * A
    if s <= 2 * W then return -A, W - s end
    s = s - 2 * W
    if s <= 2 * A then return -A + s, -W end
    s = s - 2 * A
    return A, -W + s
end

-- steer(A, W, u, w, targets, ds) -> u', w', du, dw, left  (nil when there is no target)
--   targets = list of { u, w } points on the outline (the open doorways); the zombie moves ds along
--   the outline, the shorter way round, towards the nearest of them. du/dw = its unit direction,
--   left = the outline distance still to go.
function B.steer(A, W, u, w, targets, ds)
    if not targets or #targets == 0 then return nil end
    local L = B.perimLen(A, W)
    local s = B.toPerim(A, W, u, w)
    local best, bdir, bd = nil, 1, nil
    for _, t in ipairs(targets) do
        local sg = B.toPerim(A, W, t[1], t[2])
        local fwd = pmod(sg - s, L)
        local d, dir = fwd, 1
        if L - fwd < fwd then d, dir = L - fwd, -1 end
        if not bd or d < bd then best, bd, bdir = sg, d, dir end
    end
    local step = math.min(ds or 0, bd)
    local ns = s + bdir * step
    local nu, nw = B.fromPerim(A, W, ns)
    local pu, pw = B.fromPerim(A, W, s)
    local du, dw = nu - pu, nw - pw
    local len = math.sqrt(du * du + dw * dw)
    if len > 1e-9 then du, dw = du / len, dw / len else du, dw = 0, 0 end
    return nu, nw, du, dw, bd - step
end

-- atOutline(A, W, u, w) -> is (u, w) pressed against the car (inside it, or within STEER_CONTACT)?
function B.atOutline(A, W, u, w)
    local du = math.max(math.abs(u) - A, 0)
    local dw = math.max(math.abs(w) - W, 0)
    return math.sqrt(du * du + dw * dw) <= B.C.STEER_CONTACT
end

-- steerSpeed(speedType) -> tiles/s
function B.steerSpeed(speedType)
    local t = B.C.STEER_SPEED or {}
    return tonumber(t[speedType]) or tonumber(t[3]) or 0.7
end

-- corpseFits(freeWeight) -> does a section with this much free weight take a corpse?
function B.corpseFits(freeWeight)
    return (tonumber(freeWeight) or 0) >= B.C.CORPSE_WEIGHT
end

-- sectionOrder(g, n, u, uOf) -> hold sections 1..n, nearest to u along the car first (ties:
--   the lower index). uOf = RR_Hold.sectionU (handed in: this file needs no other module).
function B.sectionOrder(g, n, u, uOf)
    local order = {}
    for i = 1, n do order[i] = i end
    table.sort(order, function(a, b)
        local da, db = math.abs(uOf(g, n, a) - u), math.abs(uOf(g, n, b) - u)
        if da ~= db then return da < db end
        return a < b
    end)
    return order
end

-- fallType(dot) -> vanilla's bump-fall name for a man knocked down by something at `dot`
--   (the zombie's direction from him dotted with his facing): ahead -> pushedFront (he
--   stumbles BACK, Bob_StumbleBackFall), behind -> pushedBehind (he pitches forward).
function B.fallType(dot)
    return ((tonumber(dot) or 0) >= 0) and "pushedFront" or "pushedBehind"
end

-- carHolds(g, pose, x, y, z, hullW, openPlus, openMinus, Int) -> "deck" | "door" | nil (step 5d,
--   2026-09-28, audit Z4). Is a zombie at (x, y, z) this car's business rather than the hull
--   clamp's -- ON the deck at deck height (inside the walls or out on a doorway's floor), or on the
--   GROUND in front of an OPEN doorway? A clamp that does not ask throws a boarder off the deck and
--   the zombies at the sill back to the hull pad every tick. The client that moves the zombie asks
--   its own state (RR_CarBoarders.claims); the server has none, so it asks this -- the same geometry.
--   `pose` is the car's DRAWN-frame pose; openPlus / openMinus = the doors are passable.
--   For an END-DOOR car openPlus / openMinus are its end doorways at +u / -u (RR_EndBoard.endOpen).
--   FLAT (Task 3.F phase 8, spike S-CB6): a zombie's z goes on the wire as a BYTE (ZombiePacket.realZ,
--   the live jar) and the server stands its copy at 0 -- so on a server "at deck height" was never
--   true and the "deck" branch never matched (a 5d boarder was clamped on the server's copy, undone
--   only by its owner's next packet). With `flat` the deck is judged by the PLANE alone; the caller
--   passes it for a STANDING car only (a ground zombie under a moving car is the crush's business).
function B.carHolds(g, pose, x, y, z, hullW, openPlus, openMinus, Int, flat)
    if not (g and pose and x and y) then return nil end
    local lu, lw = Int.toLocal(pose, x, y)
    -- an END-DOOR car (the caboose, Task 3.F phase 8): its stairs, platforms, doorways and cabin --
    -- not a stair's foot, which is the ground -- by the plane only, the server's z being a level
    if Int.isEnd and Int.isEnd(g) then
        local Eb = RR.EndBoard
        if not (flat and Eb) then return nil end
        return Eb.onCar((Eb.where(g, lu, lw, openPlus, openMinus))) and "car" or nil
    end
    local r = Int.C.BODY_R
    local base = tonumber(pose.z) or 0
    local zz = tonumber(z) or base
    if (flat or math.abs(zz - (base + g.deckZ)) < 0.2) and B.onDeck(g, lu, lw, r) then return "deck" end
    if math.abs(zz - base) < 0.3 then
        local side = B.inDoorway(g, lu, lw, hullW, r)
        if side and ((side > 0 and openPlus) or (side < 0 and openMinus)) then return "door" end
    end
    return nil
end

print("[Railroader] RR_CarBoard.lua: loaded OK (zombies that climb into a boxcar)")

return B
