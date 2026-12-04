--***********************************************************************
-- Railroader / RR_Obstacle  -- obstacles on the rails: pure policy (Task 1.N)
--
-- Engine-free classification + speed policy + condition-damage for a loco that
-- drives into a world obstacle. The counterpart to RR_Body/RR_Crush: this module
-- decides WHAT an obstacle is and WHAT a strike does; the engine sweep
-- (client/RR_ObstacleSweep) reads the real IsoObject/IsoGridSquare/BaseVehicle,
-- fills a plain-data descriptor, calls these, then applies the outcome (destroy /
-- shove / wreck the obstacle + feed Delta-v back into RR_Drive + debit condition).
-- No engine calls here -> Kahlua-safe, unit-tested (tests/run_tests.lua).
--
-- Five classes (owner-finalised taxonomy -- see docs/OBSTACLE_DESIGN.md):
--   NEGLIGIBLE : characters/animals (RR_Crush handles those), low clutter -> no effect.
--   SMASHABLE  : light breakable -- map fence (fencing_*), HitByCar prop (cone/sign),
--                player-built IsoThumpable/IsoWindow/IsoDoor, and a TREE (IsoTree: a 112 t
--                loco fells it, it does not stop it). Destroyed at ANY speed (even a
--                crawl), no condition damage, no speed loss; loco keeps rolling.
--   CONCRETE   : destructible concrete (cube / road barrier / slab, StopCar flag). STOPS only
--                at a creep (< BARRIER.V_STOP); above it is destroyed with NO speed loss and a
--                SMALL condition hit (1-5%). (Class tag CLASS.BARRIER.)
--   VEHICLE    : a BaseVehicle overlaps -- shoved off the rails (low) or wrecked (high),
--                loco keeps rolling. (Step 4.)
--   HARD       : ONLY a comparable-mass body -- a vanilla railcar / another loco -- blocks with
--                NO destroy path. The loco HARD-STOPS at contact; at speed -> derail. (There is
--                no buffer stop / immovable anchored concrete on the map: those don't exist.)
--
-- INVERTED FALLBACK (owner 2026-07-29): the default for an UNRECOGNISED solid is now
-- SMASHABLE, not HARD -- see Obstacle.SOLID_IS_HARD below. The world holds far too many
-- one-off props to enumerate, and the old `solid => HARD` default meant every un-enumerated
-- one of them STOPPED a 112 t locomotive dead (owner in-game: an ordinary BARREL parked the
-- loco). Rolling stock is the ONLY thing that stops us, so it is now the only thing named.
--
-- DERAILMENT is condition-INDEPENDENT and DETERMINISTIC (owner decision A, 2026-07-24 --
-- supersedes the old condition-driven model; see docs/OBSTACLE_DESIGN.md "Derailment").
-- It is the TERMINAL off-rails state, triggered by two immediate, condition-free events:
--   1. running off an authored BROKEN (open) rail end while moving (shouldDerailEnd), and
--   2. a very strong HARD impact at/above V_DERAIL_IMPACT (shouldDerailImpact).
-- `impactDamage` feeds ONLY `condition` (Step 5 immobilization), NEVER a derail. The
-- probabilistic per-class `derailChance` lattice below is NOT consumed for execution -- it
-- is kept for a FUTURE plan (owner B: derail as a managed risk on VEHICLE/CONCRETE too,
-- once a re-railing recovery mechanic lands).
--***********************************************************************

RR = RR or {}

local Obstacle = {}

-- Class tags (strings: easy to test/print/switch on).
Obstacle.CLASS = {
    NEGLIGIBLE = "negligible",
    SMASHABLE  = "smashable",
    VEHICLE    = "vehicle",
    BARRIER    = "barrier",     -- concrete road block (StopCar/Stone): punched THROUGH at
                                -- speed with real condition damage, but STOPS a creep
    HARD       = "hard",
}

-- Speed thresholds (m/s, |v|). V_MIN mirrors Body.CRUSH.V_MIN: below it the loco is
-- parked/creeping and any contact is just a hard stop (nothing destroyed) -- the same
-- "a standstill must not be destructive" rule the crush sweep uses. V_WRECK is the
-- VEHICLE cutover: below it a car is shoved off the rails, at/above it the car is
-- wrecked (setSmashed). Kept here so the whole policy tunes in one place.
Obstacle.THRESH = {
    V_MIN   = 1.0,
    V_WRECK = 4.0,
    -- DERAIL triggers (Task 1.N step 6, owner decision A 2026-07-24). Derailment is the
    -- TERMINAL off-rails state and is DETERMINISTIC + condition-independent:
    --   * a very strong HARD impact at/above V_DERAIL_IMPACT (high -- ~the crush V_GORE 8 m/s
    --     tier; you must deliberately run a railcar down at speed to reach it), and
    --   * running off an authored BROKEN (open) rail end while moving faster than V_DERAIL_ENDMIN.
    -- The probabilistic per-class lattice (derailChance below) is NOT consumed for execution --
    -- it is kept for a FUTURE plan (owner B: derail as a managed risk on all hard classes, once a
    -- re-railing recovery mechanic exists). See docs/OBSTACLE_DESIGN.md "Derailment".
    V_DERAIL_IMPACT = 8.0,   -- m/s (28.8 km/h) -- HARD-only; ~Body.CRUSH.V_GORE
    V_DERAIL_ENDMIN = 0.5,   -- m/s -- above this, reaching a broken open end derails (below = clamp-stop)
}

-- Fraction of the loco's speed bled by a NON-stopping strike (momentum transfer, not
-- energy: Delta-v ~ m_obstacle/m_loco * e -- a 112 t loco barely notices a 1.5 t car, so
-- these are deliberately tiny). A HARD/creep strike is a full stop (dvFrac = 1.0),
-- handled in effect() not here.
Obstacle.DV = {
    SMASH = 0.02,   -- fence/window/door shattered -- a thing you meet ONCE (see below)
    -- VEGETATION, graded by the plant's own size. A roadside sapling is NOT a fence and
    -- must not cost what one costs -- see Obstacle.treeDv below for why this is three
    -- numbers instead of the one it was until 2026-09-11.
    SAPLING = 0.001,  -- IsoTree size 1-2: scrub / a sapling grown on the shoulder
    TREE    = 0.004,  -- size 3-4: an ordinary roadside tree
    TIMBER  = 0.010,  -- size 5-6: a full-grown trunk -- the one she is meant to feel
    SHOVE = 0.05,   -- car knocked off the rails
    WRECK = 0.08,   -- car crushed and thrown
    BARRIER = 0.0,  -- concrete block: NO speed loss (owner spec) -- a 112 t loco is unfazed
}

--------------------------------------------------------------------------
-- treeDv(size) -> the speed fraction ONE plant of that size takes off the locomotive.
--
-- WHY THIS IS NOT ONE NUMBER ANY MORE (owner, 2026-09-11: "когда локомотив сбивает
-- кусты и маленькие деревья, выросшие по бокам насыпи, он теряет слишком много
-- скорости"). Every SMASHABLE strike bled a flat DV.SMASH = 0.02, and that number was
-- written for a FENCE -- a thing the locomotive meets once, on a level crossing. Trackside
-- vegetation is not met once: the sweep's gauge is the DRAWN HULL, ~3.14 tiles wide, so an
-- overgrown embankment presents about THREE squares of scrub per tile of travel. Measured
-- against the shipped constants: 10 tiles of overgrowth = 31 strikes = she keeps 53 % of
-- her speed, 30 tiles = 94 strikes = 15 %, 60 tiles = 2 %. A locomotive braked to a walk by
-- undergrowth, which is the report exactly.
--
-- WHAT SHE IS ACTUALLY HITTING, and it is the word "выросшие" that names it: the erosion
-- tileset (`tiledefinitions_erosion`) grows `e_americanholly_1_*`, `e_dogwood_1_*` and their
-- kin along every un-mown verge, and those sprites carry `tree = 1..4`, so CellLoader:252
-- builds them as real IsoTree objects -- the same family as the holly that once DERAILED
-- her (e_americanholly_1_3, owner 2026-07-29). What a player calls a "куст" here is an
-- erosion SAPLING at tree = 1. (True bushes -- `f_bushes_*` -- carry neither `tree` nor
-- `solid`, so they classify NEGLIGIBLE and the sweep never touches them at all.)
--
-- THE BANDS ARE VANILLA'S OWN, NOT OURS. `IsoTree.getSlowFactor` (IsoTree.java:250-266) is
-- the engine answering this very question for a body moving through a plant, and it answers
-- it in three tiers split at exactly 1-2 / 3-4 / 5-6. We reuse those boundaries so the
-- grading agrees with the one the game already applies to everything else that walks into
-- a tree; only the magnitudes are ours, and they are momentum, as DV's own header says:
-- a ~15 kg sapling thrown to line speed by 114 t is Delta-v/v ~ 1.3e-4, a ~400 kg trunk
-- ~3.5e-3. The shipped numbers are those rounded UP, so a big tree is still felt.
-- Result on the same measurement: 30 tiles of saplings costs ~9 % instead of 85 %.
--
-- The default is FOUR because that is the engine's own default for a `tree` sprite with no
-- size on it (IsoTree.initTree: `else this.size = 4`), so an unreadable size lands where
-- the engine itself would put it rather than on the cheapest band.
--------------------------------------------------------------------------
Obstacle.TREE_DEFAULT_SIZE = 4

function Obstacle.treeDv(size)
    local s = tonumber(size) or Obstacle.TREE_DEFAULT_SIZE
    if s < 1 then s = 1 elseif s > 6 then s = 6 end     -- IsoTree.initTree clamps to 1..6
    if s <= 2 then return Obstacle.DV.SAPLING end
    if s <= 4 then return Obstacle.DV.TREE end
    return Obstacle.DV.TIMBER
end

--------------------------------------------------------------------------
-- smashDv(info) -> what THIS smashable costs. `info` is the same plain-data descriptor
-- shape classify() takes, plus an optional `treeSize` the adapter reads off the IsoTree.
-- Nil/absent info keeps the fence number, so every older call site is unchanged.
--------------------------------------------------------------------------
function Obstacle.smashDv(info)
    if type(info) == "table" and (info.tree or info.kind == "tree") then
        return Obstacle.treeDv(info.treeSize)
    end
    return Obstacle.DV.SMASH
end

-- BARRIER = destructible CONCRETE (cube / road barrier / slab). Owner-finalised 2026-07-23:
-- the loco STOPS only below V_STOP; above it the block is destroyed with NO speed loss
-- (DV.BARRIER = 0). Two curves make the choice interesting:
--   * CONDITION damage MONOTONIC (impact energy grows with speed): 1% @10 -> 5% @80+ km/h.
--   * DERAIL chance a HUMP (peak at MID speed): ~5% low -> ~13% mid (peak) -> ~5% high ->
--     ~2-3% max. So: creep = stop, MID = max derail risk, FULL speed = costs more condition
--     but SAFEST (lowest derail). DERAIL_BANDS = {speed_m_s, probability}.
Obstacle.BARRIER = {
    V_STOP   = 10 / 3.6,   -- 10 km/h: below = stop, block SURVIVES, no damage/derail
    V_MAXDMG = 80 / 3.6,   -- 80 km/h: condition damage caps at DMG_MAX at/above here
    DMG_MIN  = 0.01,       -- 1% at V_STOP
    DMG_MAX  = 0.05,       -- 5% at/above V_MAXDMG
    DERAIL_BANDS = {
        { 10 / 3.6,  0.03 },   -- 10 km/h
        { 17 / 3.6,  0.05 },   -- ~low band (5%)
        { 37 / 3.6,  0.13 },   -- ~mid band PEAK (13%)
        { 50 / 3.6,  0.07 },
        { 65 / 3.6,  0.05 },   -- ~high band (5%)
        { 80 / 3.6,  0.035 },
        { 130 / 3.6, 0.02 },   -- ~max band (2-3%)
    },
}

-- HARD = the hardest hit in the game (comparable-mass body: railcar / another loco). The loco
-- ALWAYS hard-stops; the strike also does big CONDITION damage (cab/nose) AND rolls a DERAIL
-- (derailChance). Owner spec: creep 0, low ~2-5%, med ~15-25%, high/max 30%+. Piecewise-linear.
Obstacle.HARD = {
    BANDS = {
        { 10 / 3.6,  0.02 },   -- 10 km/h: 2%
        { 25 / 3.6,  0.05 },   -- 25:  5% (low band top)
        { 37 / 3.6,  0.15 },   -- 37:  15%
        { 50 / 3.6,  0.25 },   -- 50:  25% (mid band top)
        { 65 / 3.6,  0.32 },   -- 65:  32%
        { 80 / 3.6,  0.40 },   -- 80:  40% (high)
        { 120 / 3.6, 0.50 },   -- 120: 50% (max)
    },
}

-- Small condition damage a VEHICLE (car) does the loco -- "few %", ramped a little by speed.
Obstacle.VEHICLE_DMG = { V_MIN = 10 / 3.6, V_MAX = 80 / 3.6, DMG_MIN = 0.01, DMG_MAX = 0.03 }

-- DERAIL ROLL (probability 0..1) -- the SECOND cell parameter of the ORIGINAL probabilistic
-- taxonomy. **DEFERRED (owner A, 2026-07-24):** Step 6 does NOT consume this -- derailment is a
-- DETERMINISTIC threshold (shouldDerailImpact / shouldDerailEnd + THRESH.V_DERAIL_*). This table
-- and derailChance() are retained, still unit-tested, for a FUTURE plan (owner B: bring the
-- probabilistic risk back on VEHICLE/CONCRETE once a re-railing recovery mechanic exists). Until
-- then nothing rolls it. HARD ramps 0 -> 1.0; VEHICLE small; everything else 0.
Obstacle.DERAIL = {
    -- HARD: 0 below 50 km/h (creep/low/med never derail) -> ~50% at 65 (high band) -> 100%
    -- at/above 80 (max). So high = a real ~50% roll, max = certain.
    HARD    = { V0 = 50 / 3.6, V1 = 80 / 3.6, P1 = 1.0 },
    VEHICLE = { V0 = 50 / 3.6, P = 0.05 },                 -- ~5% flat above 50 km/h
}

Obstacle.WRECK_AT = 0.0   -- condition <= this => out of order (engine dead) -- see Derailment

-- What an UNRECOGNISED solid square means (owner decision, 2026-07-29). Historically
-- `solid` with no destroy path fell through to HARD -- "if we don't know it, it stops us".
-- That inverted the truth of the object: the map is full of small props (a barrel, a crate,
-- a bin, a lamp post) that carry a solidity flag and nothing else, and each one of them
-- brought a locomotive to a stand. The owner's rule is the opposite one and it is a much
-- shorter list: **the loco flattens everything except rolling stock**. So HARD is now
-- reserved for an EXPLICIT `railcar` hint (the sweep names it by sprite) and every other
-- solid is SMASHABLE. Set true to restore the pre-2026-07-29 behaviour.
Obstacle.SOLID_IS_HARD = false

local function clamp(x, lo, hi)
    if x < lo then return lo elseif x > hi then return hi else return x end
end

--------------------------------------------------------------------------
-- classify(info) -> a CLASS. `info` is a plain-data descriptor the engine sweep fills
-- from the real object/square (NO engine handles here). Recognised fields (all optional
-- booleans, default false):
--   vehicle   : a BaseVehicle overlaps the square (sq:getVehicleContainer() ~= nil)
--   thumpable : IsoThumpable or IsoDoor (has IHasHealth -> a Damage/destroy path)
--   window    : IsoWindow (smashWindow path)
--   hitByCar  : plain IsoObject carrying the HitByCar sprite flag (vanilla car-breakable)
--   tree      : an IsoTree (map vegetation) -- felled by the loco, never a stop. Trees are
--               `solid`, so WITHOUT this flag the fallback rule below read them as HARD:
--               the габарит clipping one roadside holly on the inside of a 45deg corner
--               DERAILED the loco at 74 km/h (owner in-game 2026-07-29, e_americanholly_1_3
--               at 6526,14620). A car cannot fell a tree (IsoTree.HitByVehicle barely
--               scratches it) -- a locomotive can, so this is ours, not vanilla's, policy.
--   barrier   : a concrete road block (StopCar sprite flag, Material Stone) -- punched
--               through at speed with real condition damage, but stops a creep
--   solid     : the square/object blocks (isSolid / collideN|collideW) and is NOT breakable
--   railcar   : a vanilla parked-railcar / another loco (the ONLY HARD hint -- the sweep
--               names it by sprite, since nothing else on the map has comparable mass)
-- Precedence encodes the engine reality: a DESTROYABLE thing (has a Lua break path) is
-- SMASHABLE even if it is also solid (a brick wall we can Damage); a BARRIER is a solid
-- concrete block we still punch through at speed; HARD is reserved for ROLLING STOCK.
-- `railcar` is tested FIRST: on a railcar square the sweep suppresses the generic
-- flatten target, but a genuinely-typed smashable there (a shed door on the rails) must
-- still not read as a railcar, so it keeps its own earlier branch.
-- Everything else that merely reads `solid` is SMASHABLE (Obstacle.SOLID_IS_HARD).
--------------------------------------------------------------------------
--------------------------------------------------------------------------
-- thumpableBreaks(flag) -> may the locomotive break this IsoThumpable?
--   `flag` is the object's own IsoThumpable.isThumpable() as the adapter read it
--   (nil when the read failed). A thumpable that says it is NOT thumpable is scenery
--   another mod put on the rails on purpose -- the first one met is Wayman's
--   player-built TRACK (Mano, 2026-09-18: "the locomotive destroys my rails"), which
--   is an IsoThumpable with the flag off. Vanilla sets the same flag off on built
--   floors and the like, so this is not a special case for one mod: an object that
--   refuses a zombie's thump does not get a locomotive's either.
--   An unreadable flag keeps the old answer (breaks): a failed read must not make
--   every player-built fence on the line indestructible.
--   ONE definition, called by RR_ObstacleSweep (singleplayer / co-op host) and
--   RR_ServerCollision (dedicated) -- the rule is not allowed to exist twice.
--------------------------------------------------------------------------
function Obstacle.thumpableBreaks(flag)
    return flag ~= false
end

function Obstacle.classify(info)
    info = info or {}
    if info.vehicle then return Obstacle.CLASS.VEHICLE end
    if info.thumpable or info.window or info.hitByCar or info.tree then
        return Obstacle.CLASS.SMASHABLE
    end
    if info.barrier then return Obstacle.CLASS.BARRIER end
    if info.railcar then return Obstacle.CLASS.HARD end
    if info.solid then
        if Obstacle.SOLID_IS_HARD then return Obstacle.CLASS.HARD end
        return Obstacle.CLASS.SMASHABLE          -- unrecognised prop: the loco flattens it
    end
    return Obstacle.CLASS.NEGLIGIBLE
end

--------------------------------------------------------------------------
-- effect(class, absSpeed, info) -> { action, dvFrac, destroy, stop }
--   info   : OPTIONAL -- the same descriptor classify() takes, plus `treeSize`. Only
--            SMASHABLE reads it (Obstacle.smashDv), so a call without it is unchanged.
--   action : "none" | "stop" | "smash" | "shove" | "wreck"
--   dvFrac : fraction of |speed| the loco loses this strike (1.0 = full stop)
--   destroy: the obstacle should be destroyed/smashed/wrecked
--   stop   : hard stop at contact (clamp distance, zero velocity) -- never tunnel past
-- Motion/destruction ONLY. Condition damage is impactDamage(); derailment is decided by
-- the sweep when condition hits WRECK_AT, not here.
--------------------------------------------------------------------------
function Obstacle.effect(class, absSpeed, info)
    local av = absSpeed or 0
    local T  = Obstacle.THRESH
    local DV = Obstacle.DV
    local C  = Obstacle.CLASS

    if class == C.NEGLIGIBLE then
        return { action = "none", dvFrac = 0.0, destroy = false, stop = false }
    end

    -- SMASHABLE (fence/cone/sign): smashed at ANY speed -- even a crawling loco flattens a
    -- fence (owner spec 2026-07-23). No creep-stop, so this is BEFORE the V_MIN rule below.
    if class == C.SMASHABLE then
        -- The bleed is the OBSTACLE'S, not the class's: a fence costs DV.SMASH, a plant
        -- costs what its own size is worth (Obstacle.smashDv -> treeDv). Falls back to
        -- the fence number when the caller hands over no descriptor.
        return { action = "smash", dvFrac = Obstacle.smashDv(info), destroy = true, stop = false }
    end

    -- VEHICLE (car on the rails): crumple + throw at ANY speed of contact (owner 2026-07:
    -- "мнём машину при касании на любой скорости"). Like SMASHABLE, handled BEFORE the V_MIN
    -- stop -- even a creep touch wrecks the car and the loco clears it and rolls on, rather than
    -- stopping. Always a wreck; the throw magnitude + the impact sound scale with speed in the
    -- engine (the throw is floored so a slow touch still clears the car off the rails).
    if class == C.VEHICLE then
        return { action = "wreck", dvFrac = DV.WRECK, destroy = true, stop = false }
    end

    -- Parked/creeping into anything HEAVIER (concrete/railcar) is just a hard stop; nothing
    -- heavy is destroyed at a standstill (the crush "a wall, not a weapon" rule). (VEHICLE is
    -- handled above -- it wrecks even at a creep.)
    if av < T.V_MIN then
        return { action = "stop", dvFrac = 1.0, destroy = false, stop = true }
    end

    if class == C.HARD then
        -- Immovable, no destroy path: always a hard stop. Condition damage (impactDamage)
        -- is what escalates a fast HARD strike to the terminal wreck.
        return { action = "stop", dvFrac = 1.0, destroy = false, stop = true }
    end

    if class == C.BARRIER then
        -- Concrete road block: STOPS a creep (below V_STOP, higher than V_MIN -- a low-speed
        -- loco just upирается and the block survives), PUNCHES THROUGH above it (destroyed,
        -- big speed bleed, real condition damage via impactDamage).
        if av < Obstacle.BARRIER.V_STOP then
            return { action = "stop", dvFrac = 1.0, destroy = false, stop = true }
        end
        return { action = "smash", dvFrac = DV.BARRIER, destroy = true, stop = false }
    end

    -- (VEHICLE is handled at the top now -- always a wreck, at any speed.)

    -- Unknown class: safe default -- treat as a hard stop, destroy nothing.
    return { action = "stop", dvFrac = 1.0, destroy = false, stop = true }
end

-- Piecewise-linear interpolation over a sorted {x, y} band table, clamped at both ends.
local function bandLerp(bands, x)
    if x <= bands[1][1] then return bands[1][2] end
    local n = #bands
    if x >= bands[n][1] then return bands[n][2] end
    for i = 1, n - 1 do
        local x0, y0 = bands[i][1], bands[i][2]
        local x1, y1 = bands[i + 1][1], bands[i + 1][2]
        if x >= x0 and x < x1 then
            if x1 <= x0 then return y1 end
            return y0 + (y1 - y0) * (x - x0) / (x1 - x0)
        end
    end
    return bands[n][2]
end

--------------------------------------------------------------------------
-- impactDamage(class, absSpeed) -> Delta-condition (0..1), the amount to SUBTRACT from the
-- loco's `condition` for this strike. Owner-finalised curves (see the class config above):
--   SMASHABLE  : 0        (light -- no condition cost)
--   CONCRETE   : a HUMP   (0 at creep, peaks ~13% in the mid band, ~2-3% at max)
--   VEHICLE    : few %    (small ramp)
--   HARD       : big      (0 creep -> ~50% at max; the hardest hit)
--------------------------------------------------------------------------
function Obstacle.impactDamage(class, absSpeed)
    local av = absSpeed or 0
    local C  = Obstacle.CLASS

    if class == C.BARRIER then
        local B = Obstacle.BARRIER
        if av < B.V_STOP then return 0.0 end                    -- creep: stops, no damage
        local span = B.V_MAXDMG - B.V_STOP                      -- MONOTONIC 1% -> 5% (energy)
        local t = (span > 0) and clamp((av - B.V_STOP) / span, 0, 1) or 1.0
        return B.DMG_MIN + (B.DMG_MAX - B.DMG_MIN) * t
    end
    if class == C.HARD then
        if av < Obstacle.THRESH.V_MIN then return 0.0 end       -- parked bump: ~0
        return bandLerp(Obstacle.HARD.BANDS, av)
    end
    if class == C.VEHICLE then
        local V = Obstacle.VEHICLE_DMG
        if av < V.V_MIN then return 0.0 end
        local span = V.V_MAX - V.V_MIN
        local t = (span > 0) and clamp((av - V.V_MIN) / span, 0, 1) or 1.0
        return V.DMG_MIN + (V.DMG_MAX - V.DMG_MIN) * t
    end
    return 0.0   -- NEGLIGIBLE, SMASHABLE
end

--------------------------------------------------------------------------
-- derailChance(class, absSpeed) -> probability [0..1] that this strike DERAILS the loco (the
-- second cell parameter -- the "risk"). HARD ramps 0 -> 1.0 across high speed; VEHICLE has a
-- small flat chance a car jams under a truck; everything else is 0. The sweep rolls this;
-- the terminal wreck state itself is Step 6.
--------------------------------------------------------------------------
function Obstacle.derailChance(class, absSpeed)
    local av = absSpeed or 0
    local C  = Obstacle.CLASS
    local D  = Obstacle.DERAIL
    if class == C.BARRIER then
        -- Concrete: a HUMP peaking at mid speed (max risk in the middle). 0 below V_STOP.
        if av < Obstacle.BARRIER.V_STOP then return 0.0 end
        return bandLerp(Obstacle.BARRIER.DERAIL_BANDS, av)
    end
    if class == C.HARD then
        local h = D.HARD
        if av <= h.V0 then return 0.0 end
        if av >= h.V1 then return h.P1 end
        return h.P1 * (av - h.V0) / (h.V1 - h.V0)
    end
    if class == C.VEHICLE then
        return (av >= D.VEHICLE.V0) and D.VEHICLE.P or 0.0
    end
    return 0.0
end

--------------------------------------------------------------------------
-- shouldDerailImpact(class, absSpeed) -> bool: does THIS collision derail the loco? The
-- DETERMINISTIC impact trigger (Task 1.N step 6, owner A): only a HARD strike (railcar /
-- another loco), only at/above V_DERAIL_IMPACT. VEHICLE / BARRIER / SMASHABLE never derail
-- under this model (the probabilistic derailChance lattice is deferred -- see THRESH). Pure,
-- so the execution layer (RR_TrainEntity) just asks and acts.
--------------------------------------------------------------------------
-- `frame` (optional, 0..1): the striking unit's frame. A worn frame lowers the threshold
-- (docs/REPAIR_DESIGN.md D9): 8 / 6 / 4 m/s at 100 / 50 / 0 %. nil = sound = the old rule.
function Obstacle.derailSpeed(frame)
    local v = Obstacle.THRESH.V_DERAIL_IMPACT
    local Cnd = RR and RR.Condition
    if Cnd and Cnd.derailThreshold then return Cnd.derailThreshold(v, frame) end
    return v
end

function Obstacle.shouldDerailImpact(class, absSpeed, frame)
    return class == Obstacle.CLASS.HARD and (absSpeed or 0) >= Obstacle.derailSpeed(frame)
end

--------------------------------------------------------------------------
-- shouldDerailEnd(absSpeed) -> bool: reaching a BROKEN (open) rail end at this speed derails.
-- The caller decides the reached end is `open` (authored, matched by coordinate); this is only
-- the SPEED gate -- a buffered end always clamp-stops, and even an open end below V_DERAIL_ENDMIN
-- just clamp-stops (you rolled to the very end at a crawl). Pure.
--------------------------------------------------------------------------
function Obstacle.shouldDerailEnd(absSpeed)
    return (absSpeed or 0) >= Obstacle.THRESH.V_DERAIL_ENDMIN
end

--------------------------------------------------------------------------
-- WHERE THE BROKEN ENDS ARE -- the other half of the same trigger, and it lives here
-- rather than in either adapter because BOTH simulations need it and only one of them
-- had it (MP defect (AI), owner 2026-08-26: she reaches the torn-off end of the
-- Brandenburg branch, simply stops, and can be driven back -- while singleplayer derails
-- at the same tile).
--
-- `shouldDerailEnd` above is only the SPEED gate; its own header says "the caller decides
-- the reached end is open". `RR_TrainEntity` decided that with a private `openEndList` /
-- `isOpenEndNear` pair, and `RR_ServerTrain`'s route-end clamp decided nothing at all --
-- it zeroed the speed and returned. That is the fifth time this project has split one
-- rule across two simulations (RR_Crush/RR_ServerCollision, tractionMult in defect (W),
-- RR_Calib, RR_Engine.startAdvance), so it takes the shape the others settled on: the
-- pure rule is defined ONCE here and the adapters call it.
--
-- Engine-free by construction: `RR.Routes.defs` and `RR.TrackGraph.defs` are shared data
-- tables that the dedicated server loads like any client, and the lookup is late (by name,
-- at call time), so load order does not matter on either side.
--------------------------------------------------------------------------
Obstacle.OPEN_END_TOL = 3.0   -- tiles: proximity match of a route end to an authored open end

local _openEnds
function Obstacle.openEnds()
    if _openEnds then return _openEnds end
    _openEnds = {}
    local function scan(nodes)
        if type(nodes) ~= "table" then return end
        for _, n in ipairs(nodes) do
            if n.open then _openEnds[#_openEnds + 1] = { x = n.x, y = n.y } end
        end
    end
    if RR.Routes and RR.Routes.defs then
        for _, def in pairs(RR.Routes.defs) do scan(def and def.nodes) end
    end
    if RR.TrackGraph and RR.TrackGraph.defs then
        for _, d in pairs(RR.TrackGraph.defs) do
            for _, nodes in pairs(d.edges or {}) do scan(nodes) end
        end
    end
    return _openEnds
end

-- Cached for the session like the list itself; both are static authored data. A test that
-- rewrites the route tables calls this to make the next lookup see them.
function Obstacle.forgetOpenEnds() _openEnds = nil end

function Obstacle.isOpenEndNear(wx, wy)
    local tol = Obstacle.OPEN_END_TOL
    for _, oe in ipairs(Obstacle.openEnds()) do
        local dx, dy = oe.x - (wx or 0), oe.y - (wy or 0)
        if dx * dx + dy * dy <= tol * tol then return true end
    end
    return false
end

--------------------------------------------------------------------------
-- wrecks(condition) -> true when the loco is OUT OF ORDER (engine dead) at this condition.
-- NOTE: since the revised design a DERAIL is a DETERMINISTIC trigger (shouldDerailImpact /
-- shouldDerailEnd), NOT condition-driven; this predicate only marks the "condition hit 0 ->
-- won't run" soft-immobilize state (Step 5), which is on-rails + recoverable, not a derail.
--------------------------------------------------------------------------
function Obstacle.wrecks(condition)
    return (condition or 1.0) <= Obstacle.WRECK_AT
end

--------------------------------------------------------------------------
-- GATES ON THE RAILS -- the one thing on the map the locomotive may drive THROUGH
-- instead of over (owner, 2026-09-23). Pure policy; the adapters (client
-- RR_ObstacleSweep, server RR_ServerCollision) read the real IsoDoor/IsoThumpable
-- and fill the plain-data descriptor below. The rule is not allowed to exist twice:
-- this project has four times paid for one fixed in a client file and forgotten in
-- the server one (RR_Crush vs RR_ServerCollision, `tractionMult` in defect (W), the
-- derailed re-anchor in (BF), the animal shield).
--
-- WHAT A GATE IS IN B42, MEASURED RATHER THAN GUESSED. A "gate" is vanilla's DOUBLE
-- DOOR: **four** tiles and four separate objects, built by the player through
-- ISDoubleDoor as four IsoThumpable, laid by the map through CellLoader as four
-- IsoDoor, and identified by the sprite property `DoubleDoor` = 1..4 closed / 5..8
-- open (IsoDoor.getDoubleDoorIndex). Its three-tile sibling is the roller
-- `GarageDoor` (1..3 / 4..6). The parts run +X for a north gate (its wall is the
-- north edge of its row) and -Y for a west one (the west edge of its column) --
-- ISDoubleDoor:getSquare2Pos.
--
-- THE FINDING THAT MAKES THIS SAFE, and it is a property of the engine's own swing,
-- not a tolerance of ours: **an open leaf stands on the OUTWARD edge of its square.**
-- IsoDoor.toggleDoubleDoorObject moves parts 2 and 3 to (fx, fy+1) / (fx+3, fy+1)
-- (DoubleDoorNorthOpenXOffset {0,0,3,3} / Y {0,1,1,0}) and re-sprites parts 1 and 4;
-- the open sprites carry PhysicsShape WallW on the left leaf and WallE on the right,
-- i.e. the two leaves lie on x = fx and x = fx+4 -- the two OUTER boundaries of the
-- gate's own four tiles. So the clear opening of an OPEN gate is the full **4.0
-- tiles**, and any point inside a gate-part square is by construction inside it.
-- (A garage door does not swing at all: its three parts keep their squares and only
-- change sprite, so its opening is its own three tiles.)
--
-- WHY THE RULE IS CATEGORICAL AND NOT A MEASURED CLEARANCE. The drawn hull is 3.138
-- tiles (Body.MESH.wide * 1.5 * 0.7 - 2 * SIDE_TRIM), so a 4-tile opening has 0.431
-- of slack per side -- and it can never be used, because a 4-tile opening always
-- centres on an INTEGER world coordinate (4 is even) while the swept centreline is
-- an authored integer plus RR_Calib's 0.40-0.50 perpendicular offset, i.e. a
-- fraction. The best possible build is 0.45 tile off centre and the hull then
-- overlaps a leaf by 2-7 cm -- less than the 0.15-tile disagreement RR_Calib's own
-- header records between two calibration sessions. A rule that measured that gap
-- would be deciding on noise. So the decision is made on the three facts a player
-- can see and act on -- open, square to the rails, and the rails through the
-- opening -- and GATE.SLACK buys the unavoidable half tile.
--
-- WHAT IS STILL REFUSED, and it is refused because she genuinely does not fit: a
-- gate on a 45-degree stretch. PZ walls are only N or W, so a gate square to a
-- diagonal track cannot exist; the best is a gate at 45 degrees to it, whose opening
-- measured ACROSS the rails is 4.000 * sin(45) = 2.828 against a hull of 3.138.
-- Two gates in a row do not help: the right leaf of the first and the left leaf of
-- the second land on the same line and wall the middle. She smashes it, which is
-- the truth about the geometry.
--------------------------------------------------------------------------
Obstacle.GATE = {
    ENABLED  = true,
    -- How square to the rails the gate must stand. cos 15 deg: our rails are strictly
    -- 8-way, so in practice this is "axis-aligned track through an axis-aligned gate"
    -- (a 45-degree crossing reads 0.707 and is refused). It is an angle rather than an
    -- equality test so a future non-8-way segment degrades sensibly.
    PERP_COS = 0.9659,
    -- The unavoidable mis-centring (see the header): an even-width opening cannot be
    -- centred on a half-integer centreline. 0.15 covers the worst measured residual
    -- (0.069) with room for a re-calibration, and is far under the half tile that
    -- would let a gate built a whole tile off read as passable.
    SLACK    = 0.15,
    -- ...and the same slack, applied to the OPENING, is what spares the fence section
    -- the gate is set into. Even a perfectly built gate leaves the gauge 0.02-0.12
    -- tile past the opening into the neighbouring square, and that square carries the
    -- fence -- so without this she would drive through the gate and eat the fence
    -- beside it, which reads as a defect however honest the 4 cm of overlap is.
    PAD      = 0.15,
    -- The three-tile roller (industry_trucks_01_*, every warehouse and the depot).
    -- Its opening is 3.0 against a 3.138 hull, i.e. she does NOT fit by 7 cm a side --
    -- but 3 is ODD, so it centres on a half-integer, which is exactly where the
    -- centreline sits: the residual is 0.025-0.05, SMALLER than on a 4-tile gate.
    -- Owner's call 2026-09-23: same rule.
    GARAGE   = true,
}

--------------------------------------------------------------------------
-- A gate descriptor is plain data, filled by the adapter from the engine:
--   kind  : "double" | "garage"
--   open  : the door state (IsoDoor/IsoThumpable both answer IsOpen())
--   north : getNorth() -- true = the wall runs along X (normal (0,1)),
--                         false = along Y (normal (1,0))
--   ax,ay : the square of PART 1 (the anchor). For a double door that square is the
--           anchor whether it is open or shut -- both open offset tables start (0,0).
-- Everything else is derived here, so the adapter owns no geometry.
--------------------------------------------------------------------------
-- gateSpan(gate) -> lo, hi, wLo, wHi
--   lo..hi  : the opening, on the axis the train CROSSES it on (x for a north gate,
--             y for a west one) -- world tile coordinates, a half-open interval.
--   wLo..wHi: the band the gate occupies on the other axis (the leaf depth), used to
--             keep the PAD from sparing something a wall away.
function Obstacle.gateSpan(gate)
    if not gate or not gate.ax or not gate.ay then return nil end
    local n     = (gate.kind == "garage") and 3 or 4
    local depth = ((gate.kind ~= "garage") and gate.open) and 2 or 1
    if gate.north then
        return gate.ax, gate.ax + n, gate.ay, gate.ay + depth
    end
    -- a west gate's parts run -Y from the anchor, so the opening is [ay-(n-1), ay+1)
    return gate.ay - (n - 1), gate.ay + 1, gate.ax, gate.ax + depth
end

-- gatePerp(gate, dirX, dirY) -> |cos| between the track and the gate's WALL NORMAL.
-- 1 = the train crosses the gate square on; 0 = it runs along the gate line.
function Obstacle.gatePerp(gate, dirX, dirY)
    local dx, dy = dirX or 0, dirY or 0
    local l = math.sqrt(dx * dx + dy * dy)
    if l < 1e-6 then return 0 end
    local c = gate.north and (dy / l) or (dx / l)      -- normal is (0,1) / (1,0)
    if c < 0 then c = -c end
    return c
end

--------------------------------------------------------------------------
-- gatePassable(gate, ctx) -> true | false, reason
--   ctx = { dirX, dirY, cx, cy, halfW } -- the rail tangent at the probe, the swept
--   band's CENTRELINE point and its half-width (the drawn gauge).
-- The three conditions the owner set, in the order a driver would ask them, so the
-- reason string names the first thing that is actually wrong.
--------------------------------------------------------------------------
function Obstacle.gatePassable(gate, ctx)
    local G = Obstacle.GATE
    if not (G.ENABLED and gate) then return false, "disabled" end
    if gate.kind == "garage" and not G.GARAGE then return false, "garage doors not covered" end
    if not gate.open then return false, "shut" end
    local lo, hi = Obstacle.gateSpan(gate)
    if not lo then return false, "no anchor" end
    ctx = ctx or {}
    local perp = Obstacle.gatePerp(gate, ctx.dirX, ctx.dirY)
    if perp < (G.PERP_COS or 1) then return false, "not square to the rails" end
    local c     = gate.north and (ctx.cx or 0) or (ctx.cy or 0)
    local halfW = ctx.halfW or 0
    local slack = G.SLACK or 0
    if (c - halfW) < (lo - slack) or (c + halfW) > (hi + slack) then
        return false, "the opening is not on the rails"
    end
    return true, "open"
end

--------------------------------------------------------------------------
-- gateCovers(gate, px, py, pad) -> is this probe point inside the gate's own opening
-- (grown by `pad`)? Two jobs: the gate's OWN parts are inside it by construction (see
-- the header), and with pad = GATE.PAD it also reaches the fence section beside the
-- opening that the gauge clips by a few centimetres.
--------------------------------------------------------------------------
function Obstacle.gateCovers(gate, px, py, pad)
    local lo, hi, wLo, wHi = Obstacle.gateSpan(gate)
    if not lo then return false end
    pad = pad or 0
    local across, along
    if gate.north then across, along = px or 0, py or 0
    else                across, along = py or 0, px or 0 end
    return across >= (lo - pad) and across <= (hi + pad)
       and along  >= (wLo - pad) and along  <= (wHi + pad)
end

RR.Obstacle = Obstacle
return Obstacle
