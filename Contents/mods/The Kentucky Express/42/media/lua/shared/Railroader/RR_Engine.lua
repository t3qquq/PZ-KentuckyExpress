--***********************************************************************
-- Railroader / RR_Engine  -- diesel-electric START + fuel/battery model
-- (engine-start mechanic). Models an EMD GP10 prime mover that must be
-- CRANKED to life by the driver instead of spawning already running.
--
-- PURE LUA, NO ENGINE DEPENDENCIES -- so it unit-tests in a bare interpreter
-- (tests/run_tests.lua). The client adapter (RR_Ride crank poll +
-- RR_TrainEntity per-tick) feeds it dt / a random roll / a weather env and
-- reads back the phase, the available power (warm-up), and fuel/battery.
--
-- Real diesel-electric start (simplified for gameplay): the driver first runs the
-- electric FUEL PRIME pump (it hums) to prime the fuel system, THEN the battery turns
-- the main generator as a starter motor to crank the diesel; it fires once fuel +
-- compression are there, then warms from a fast idle to full power. Reproduced as:
--   OFF --(hold starter)--> PRIMING (fuel pump hums, sips charge)
--   PRIMING, after PRIME_TIME --> CRANKING (starter turns, battery drains)
--   CRANKING, after CRANK_TIME --(roll vs startChance)--> WARMUP or back (fail)
--   WARMUP, after WARMUP_TIME --> RUNNING (full power)
-- Releasing the starter (crankReset) drops BOTH timers -- the next attempt re-primes.
-- A failed catch keeps the prime (you go on cranking a primed system).
-- Conditions gating a successful catch (all fold into startChance/tryStart):
--   * fuel > 0            (else it cranks but never fires)
--   * battery >= CRANK_MIN(else the starter won't even turn -- a dead "click")
--   * warm/healthy        (cold, a worn engine and stale fuel each lower the
--                          catch chance -> may need several cranks. RAIN DOES
--                          NOT: a diesel has nothing to soak -- see C.)
-- A running engine burns fuel (idle floor + load) and RECHARGES its battery off
-- the generator, so the only real battery risk is the first/cold start.
-- (The reverser-in-Neutral interlock lives in the control layer, RR_Ride, since
-- it is a driver-UX gate, not prime-mover physics.)
--***********************************************************************

local Engine = {}
-- the two-node rule (docs/REPAIR_DESIGN.md): OUT OF ORDER is either node at 0. Loaded before
-- this file (alphabetical); the require is for the bare test interpreter.
local Condition = (RR and RR.Condition) or require("Railroader/RR_Condition")

-- Tunables (GP10; playability first). One place for tests + in-game tuning.
local C = {
    NOTCH_MAX      = 8,        -- mirror RR_Drive throttle range (idle 0 .. Run 8)

    -- Condition (0..1). Below/at this the loco is IMMOBILIZED (Task 1.N step 5): a soft
    -- mechanical failure -- it makes NO tractive power (won't roll under throttle) even with
    -- the diesel running, yet stays ON the rails and still coasts/brakes. Distinct from a
    -- DERAIL (terminal, off-rails -- Step 6). Recoverable once a repair path exists. Kept a
    -- pure config value so maxNotch stays engine-free + unit-testable. 0.0 == "condition
    -- reached 0" (matches Obstacle.WRECK_AT); condition bottoms at exactly 0 via math.max.
    IMMOBILIZE_AT  = 0.0,

    -- ===== Condition DEGRADATION (Task 1.N step 5, owner spec 2026-07-24) =====
    -- Calibrated to be INVISIBLE up top (a healthy loco never throttles/stalls) and to
    -- bite hard low down: the player should FEEL the loco dying, not be nagged. Every
    -- curve here is a pure function unit-tested in run_tests.lua; the engine-side only
    -- rolls them. Expect to soften these after playtests (a stalled train mid-horde is an
    -- infarct, not a symptom) -- that is exactly why they live in ONE config block.
    TRACTION_FULL_AT   = 0.50,   -- cond >= this => full tractive effort (no debuff at all)
    TRACTION_FLOOR     = 0.30,   -- hard floor on the traction multiplier: a dying loco still crawls
    STALL_AT           = 0.25,   -- below this the engine can randomly stall (both triggers)
    STALL_UP_K         = 0.60,   -- throttle-up stall: chance = (STALL_AT-cond)*K   (0.20 cond => 3%)
    STALL_MIN_K        = 0.25,   -- per-minute-under-load stall: chance = (STALL_AT-cond)*K per 60 s
    STALL_CHECK_PERIOD = 60.0,   -- s of LOADED (in-traction) running between periodic stall rolls
    RESTART_COOL_MIN   = 5.0,    -- s min "cool-down" after a stall before the starter will turn
    RESTART_COOL_MAX   = 10.0,   -- s max
    START_COND_K       = 3.0,    -- gentle start-catch curve: clamp(0.5 + cond*K, 0, 1) (see below)
    SPUTTER_T1         = 0.40,   -- cond < this => light sputter (COSMETIC tiers, spec section 4)
    SPUTTER_T2         = 0.25,   -- cond < this => rougher + darker smoke
    SPUTTER_T3         = 0.10,   -- cond < this => constant misfire

    -- Fuel (abstract diesel units; a "full tank" at spawn). Idle sips; load gulps.
    FUEL_CAP       = 600,      -- units, full tank
    IDLE_BURN      = 0.03,     -- units/s at notch 0 (engine merely idling)
    LOAD_BURN      = 0.20,     -- extra units/s at full load (scales with load 0..1)

    -- Battery (0..1 state of charge).
    BATTERY_FULL   = 1.0,
    CRANK_MIN      = 0.15,     -- below this the starter won't turn (dead "click")
    CRANK_DRAIN    = 0.05,     -- charge/s drained while the starter cranks
    RECHARGE_RATE  = 0.02,     -- charge/s put back by the generator while running

    -- Timing.
    PRIME_TIME     = 1.5,      -- s the electric FUEL PRIME pump runs before the starter turns
    PRIME_DRAIN    = 0.01,     -- charge/s drained by the fuel pump (small next to the starter)
    CRANK_TIME     = 1.6,      -- s of continuous cranking before a catch is attempted
    WARMUP_TIME    = 4.0,      -- s from catch (fast idle) to full available power
    WARM_MIN_POWER = 0.35,     -- power fraction usable the instant it catches

    -- Start chance factors (all multiply a base; result clamped < 1).
    -- THE BASE IS THE HUMAN, and it is the only place the driver himself enters the
    -- start model (training system, 2026-08-08). A certified engineer has done this a
    -- thousand times; a survivor who learned it out of the manual in the cab is doing
    -- it from a page. Everything else in the product below is the MACHINE and applies
    -- to both alike -- a flat battery does not care who is holding the switch, and no
    -- amount of profession restores it.
    START_BASE_SELF = 0.88,    -- self-taught (read the operating journal)
    START_BASE_PRO  = 1.00,    -- Railroader profession
    -- The professional's second, larger edge: what a failed attempt COSTS. Battery
    -- charge is itself a factor in the next attempt's chance, so the cost of missing
    -- compounds -- the more you crank blindly, the worse your odds get. The EMD manual
    -- caps a press of the starter at fifteen seconds; an experienced man does not sit
    -- on it. Applied to the fuel-prime AND crank drains alike:
    --   self-taught  ~0.095 charge for the first attempt, ~0.08 for each repeat
    --                (a repeat keeps the prime, so it is crank-only)
    --   professional ~0.0475 / ~0.04
    -- The design note's table rounds those to 0.05/0.05; the halving is the rule, and
    -- the arithmetic falls where it falls. See docs/TRAINING_DESIGN.md section 4.
    PRO_DRAIN_FAC   = 0.50,
    BATT_MIN_FAC   = 0.40,     -- catch-chance multiplier at the crank-floor charge
    COLD_FULL_C    = 15,       -- at/above this air temp: no cold penalty
    COLD_ZERO_C    = -10,      -- at/below this: maximum cold penalty
    COLD_MIN_FAC   = 0.45,     -- catch-chance multiplier at the coldest
    -- NO WET/RAIN TERM. There used to be WET_FAC = 0.85 while it rained; it was wrong on the
    -- merits and is gone (owner 2026-08-08, on the report of the conductor ferreirajc87): a
    -- diesel has no ignition system to soak -- no coil, no points, no plug leads -- so damp
    -- weather makes no difference to whether it lights off. That is a petrol-car problem.
    -- Rain now enters the start model NOWHERE; do not re-add the factor. Cold is the real
    -- weather failure, and the truthful version of it is the frozen cooling water (Task 2.E),
    -- not a shaved probability. See docs/ENGINE_START_DESIGN.md "Field feedback".
}
Engine.C = C

local function clamp(x, lo, hi)
    if x < lo then return lo elseif x > hi then return hi else return x end
end

--------------------------------------------------------------------------
-- fuelRate(): the world's DIESEL CONSUMPTION multiplier (owner, 2026-11-09).
-- The sandbox option `Railroader.DieselConsumption` (media/sandbox-options.txt,
-- page "Railroader"), read as SandboxVars.Railroader.DieselConsumption -- the
-- engine syncs it to every client by itself. 1.0 = the shipped rate, 0 = a
-- tank that never empties; vanilla's GeneratorFuelConsumption shape.
-- It scales the BURN ONLY: the tank size, the two bulk tanks and the can are
-- untouched. Read at call time (it may change between worlds in one session),
-- and anything unreadable or negative is the shipped 1.0, never 0 -- a broken
-- read must not hand out free diesel. Engine.FUEL_RATE (a number) overrides it
-- for a console A/B.
--------------------------------------------------------------------------
Engine.FUEL_RATE = nil
function Engine.fuelRate()
    local r = Engine.FUEL_RATE
    if type(r) ~= "number" then
        local sv = SandboxVars
        local t  = type(sv) == "table" and sv.Railroader or nil
        r = type(t) == "table" and tonumber(t.DieselConsumption) or nil
    end
    if type(r) ~= "number" or r ~= r or r < 0 then return 1.0 end
    return r
end

--------------------------------------------------------------------------
-- newState: a fresh, COLD engine with a full tank and a charged battery.
--   phase : "off" | "priming" | "cranking" | "warmup" | "running"
--   running is a convenience mirror of (phase == "warmup" or "running").
--   condition / fuelQuality (0..1) are future maintenance/decay hooks; default
--   ideal so the base chance holds until those systems exist.
--------------------------------------------------------------------------
function Engine.newState()
    return {
        running     = false,
        phase       = "off",
        fuel        = C.FUEL_CAP,
        battery     = C.BATTERY_FULL,
        primeTime   = 0.0,
        crankTime   = 0.0,
        warmupTime  = 0.0,
        condition   = 1.0,   -- the ENGINE (saved rrCond, wire ec)
        frame       = 1.0,   -- the FRAME: running gear + carbody (saved rrFrame, wire fc)
        fuelQuality = 1.0,
    }
end

--------------------------------------------------------------------------
-- outOfOrder(s) -> nil, or "engine" | "frame": which node holds her OUT OF ORDER (either at
-- IMMOBILIZE_AT, i.e. 0). Every gate that used to read `s.condition <= IMMOBILIZE_AT` reads
-- THIS, so the frame cannot be forgotten at one of them -- and the halo can name the node,
-- because one message for both sends the player for the wrong tool.
--------------------------------------------------------------------------
function Engine.outOfOrder(s)
    if type(s) ~= "table" then return nil end
    local at = C.IMMOBILIZE_AT or 0
    if (s.condition or 1) <= at then return "engine" end
    if (s.frame or 1) <= at then return "frame" end
    return nil
end

-- outOfOrderKey(s) -> the getText key naming the node, or nil
function Engine.outOfOrderKey(s)
    local n = Engine.outOfOrder(s)
    if n == "engine" then return "IGUI_RR_OutOfOrder" end
    if n == "frame" then return "IGUI_RR_OutOfOrderFrame" end
    return nil
end

--------------------------------------------------------------------------
-- engineDead(s) -> true when the ENGINE is at 0. THE TWO NODES FAIL DIFFERENTLY (owner,
-- 2026-09-19, REPAIR_DESIGN D14): a dead ENGINE is a dead machine -- the diesel dies and the
-- starter refuses; a dead FRAME is broken running gear -- she cannot MOVE (maxNotch reads
-- outOfOrder, either node), but the diesel starts and runs, so the compressor (horn, bell),
-- the generator (charging, lights) and the cab heat all still work. So the starter, the
-- catch chance, the immobilization stop and the reload's forceStart read THIS, not outOfOrder.
--------------------------------------------------------------------------
function Engine.engineDead(s)
    if type(s) ~= "table" then return false end
    return (s.condition or 1) <= (C.IMMOBILIZE_AT or 0)
end

--------------------------------------------------------------------------
-- canCrank(s, env): is there enough charge to physically turn the starter? Below
-- CRANK_MIN the driver gets only a dead click (handled in tryStart -> "flat") --
-- UNLESS an external source is jumping it (env.externalPower: a generator powering
-- the loco's square, or live grid power inside a building). A jump supplies the
-- cranking current directly, so a stone-dead bank still turns the starter. There is
-- no wayside battery charger on the K&L branch -- a flat bank is jumped, then the
-- engine's own generator (RECHARGE_RATE) brings it back once running.
--------------------------------------------------------------------------
function Engine.canCrank(s, env)
    if env and env.externalPower then return true end
    return (s.battery or 0) >= C.CRANK_MIN
end

--------------------------------------------------------------------------
-- canOperate(env): is whoever is at the controls ALLOWED to work this loco?
-- The Railroader licence (the rr:railroader trait, Task 1.F) enters the pure model
-- ONLY here, as a plain boolean on the env the caller already passes -- the module
-- never reads a player or the engine API, so it still unit-tests in bare Lua.
--
--   env.licensed == false  -> not allowed (no start, no tractive power)
--   env.licensed == true / absent / env nil -> allowed
-- Default-allow is deliberate: every pre-1.F caller (and every old unit test) keeps
-- its behaviour, and only the control layer that KNOWS the driver has to say "no".
--------------------------------------------------------------------------
function Engine.canOperate(env)
    return not (env and env.licensed == false)
end

--------------------------------------------------------------------------
-- consistBlocked(env): may this driver NOT pull the train he is sitting in?
-- (Task 3.B-2 part 2, sub-step 3e; owner decision 3b, docs/ROLLING_STOCK_DESIGN.md IX.)
--
--   env.cars    == true   -> at least one car is coupled to her, ahead or behind
--   env.consist == false  -> the driver does not hold RR_Training.mayConsist
--   both                  -> blocked: maxNotch answers 0
--
-- A SEPARATE PREDICATE FROM canOperate, AND THAT IS THE WHOLE DECISION. canOperate is
-- also the starter's gate (tryStart -> "nolicense"), and a man who can run her light
-- engine must still be able to start her with cars on -- he needs the diesel turning to
-- cut them off and drive away, which is exactly what the halo tells him to do. So the
-- consist rule reaches the THROTTLE and nothing else: the starter turns, the reverser
-- moves, the brake works, and a train already rolling is simply not pulled any more
-- (owner, 2026-09-18: "throttle 0, she coasts" -- the licence gate's own shape).
--
-- Default-allow, like canOperate: an absent field is not a refusal, so every caller
-- that has not been taught about cars (the MP client, the server, every old test)
-- behaves exactly as before. Only a caller that KNOWS there are cars and KNOWS the
-- driver says "no" can block.
--------------------------------------------------------------------------
function Engine.consistBlocked(env)
    return (env and env.cars == true and env.consist == false) and true or false
end

--------------------------------------------------------------------------
-- startBase(env) / drainFactor(env): the DRIVER's two contributions, both keyed on
-- one plain boolean, env.pro -- "holds the Railroader profession".
--
-- env.pro is deliberately NOT the same field as env.licensed. Since the training
-- system a survivor can be licensed to drive (he read the model's operating journal
-- in her cab) without being a professional, and the difference between the two has
-- to live somewhere the books cannot reach. This is it: a better base chance, and
-- half the charge burnt on an attempt that misses.
--
-- ABSENT env.pro => self-taught. That is the safe default for a caller that has not
-- been taught to pass it: it under-states the driver rather than over-stating him.
--------------------------------------------------------------------------
function Engine.startBase(env)
    if env and env.pro == true then return C.START_BASE_PRO end
    return C.START_BASE_SELF
end

function Engine.drainFactor(env)
    if env and env.pro == true then return C.PRO_DRAIN_FAC end
    return 1.0
end

--------------------------------------------------------------------------
-- coldFactor(tempC): 1 when warm (>= COLD_FULL_C), falling linearly to
-- COLD_MIN_FAC at/below COLD_ZERO_C. nil temp (no weather data) => 1 (no penalty).
--------------------------------------------------------------------------
function Engine.coldFactor(tempC)
    if tempC == nil then return 1.0 end
    if tempC >= C.COLD_FULL_C then return 1.0 end
    if tempC <= C.COLD_ZERO_C then return C.COLD_MIN_FAC end
    local f = (tempC - C.COLD_ZERO_C) / (C.COLD_FULL_C - C.COLD_ZERO_C)  -- 0..1
    return C.COLD_MIN_FAC + f * (1.0 - C.COLD_MIN_FAC)
end

--------------------------------------------------------------------------
-- startChance(s, env): probability [0..~0.99) that a crank attempt catches.
-- Product of independent factors: battery charge, engine condition, fuel
-- quality, cold. env = { tempC=, externalPower= } (all optional).
-- Fuel PRESENCE is a hard gate handled in tryStart, not a probability here.
-- RAIN IS NOT A FACTOR (see C above): env.wet is accepted and IGNORED, so an old
-- caller passing it changes nothing.
--------------------------------------------------------------------------
function Engine.startChance(s, env)
    return Engine.startFactors(s, env).chance
end

--------------------------------------------------------------------------
-- startFactors(s, env): the SAME arithmetic startChance does, with every term kept
-- apart, plus the raw inputs each one came from. startChance is DEFINED in terms of
-- it, so a diagnostic and the live model can never disagree.
--
-- WHY IT EXISTS (2026-08-10). A day-0 loco -- full battery, fresh diesel, condition
-- 0.89, +17 C -- missed TEN times running and flattened its bank, and the log recorded
-- only the outcomes. Reconstructing the odds afterwards took the save file: the state
-- had to be read out of the chunk binary to prove the inputs were sane and the streak
-- was a ~1-in-18000 run of the dice rather than a zero somewhere in the product. That
-- is exactly the question a log line should have answered for free. Every attempt now
-- prints its roll against its chance and the five factors behind it (RR_Ride), so the
-- next report arrives already diagnosed.
--------------------------------------------------------------------------
function Engine.startFactors(s, env)
    s, env = s or {}, env or {}
    -- battery: BATT_MIN_FAC at the crank floor -> 1 at full charge. A jump-start
    -- (env.externalPower) supplies the cranking current, so the bank's own charge no
    -- longer limits the crank -> treat the battery factor as full.
    local bf
    if env.externalPower then
        bf = 1
    else
        bf = clamp(((s.battery or 0) - C.CRANK_MIN) / (C.BATTERY_FULL - C.CRANK_MIN), 0, 1)
    end
    local f = {
        -- the five multiplicands, in the order they are printed
        base = Engine.startBase(env),
        batt = C.BATT_MIN_FAC + bf * (1.0 - C.BATT_MIN_FAC),
        -- Condition's effect on the catch chance uses the GENTLE degradation curve (owner
        -- spec 2026-07-24): no penalty until condition is low, then it bites -- so a
        -- worn-but-alive loco still restarts in 1-2 attempts (cond 0.10 => ~0.80). At/below
        -- IMMOBILIZE_AT it is 0 (out of order: can't start at all).
        cond = Engine.engineDead(s) and 0 or Engine.conditionStartFactor(s.condition),
        fq   = clamp(s.fuelQuality or 1, 0, 1),
        cold = Engine.coldFactor(env.tempC),
        -- ...and the raw inputs, so a reader never has to invert a curve by hand
        battery       = s.battery or 0,
        condition     = s.condition or 1,
        fuelQuality   = s.fuelQuality or 1,
        tempC         = env.tempC,
        pro           = env.pro == true,
        externalPower = env.externalPower == true,
    }
    f.chance = clamp(f.base * f.batt * f.cond * f.fq * f.cold, 0, 0.99)
    return f
end

--------------------------------------------------------------------------
-- attemptDrain(env, primed): what ONE press of the starter costs the bank. The
-- prime is only paid when the system is not already primed -- a failed catch keeps
-- it, so every repeat is crank-only. Halved for a professional (PRO_DRAIN_FAC),
-- which is the same factor prime/crankTick apply per tick; this is that per-tick
-- drain integrated over a whole attempt, and the suite pins the two together.
--------------------------------------------------------------------------
function Engine.attemptDrain(env, primed)
    local f = Engine.drainFactor(env)
    local d = C.CRANK_DRAIN * C.CRANK_TIME * f
    if not primed then d = d + C.PRIME_DRAIN * C.PRIME_TIME * f end
    return d
end

--------------------------------------------------------------------------
-- startReserve(env): the charge below which the bank no longer affords a handful of
-- goes at the starter -- CRANK_MIN plus three unprimed attempts' drain. It is what the
-- control stand's BATT lamp turns amber on, i.e. "she will still light up and still
-- crank, but not many more times".
--
-- IT IS THE OLD RR_Lights CUTOFF, DERIVED INSTEAD OF WRITTEN DOWN. That constant was
-- 0.44 and its comment showed this exact sum; the difference is that it used to be a
-- LOCKOUT (the lights refused to burn below it, which no locomotive has ever done) and
-- is now only a WARNING. Deriving it also means a re-tuned CRANK_DRAIN moves the lamp,
-- where the literal would have gone on describing the old arithmetic.
--------------------------------------------------------------------------
function Engine.startReserve(env)
    return C.CRANK_MIN + 3 * Engine.attemptDrain(env, false)
end

--------------------------------------------------------------------------
-- startBudget(s, env): how many attempts the bank still affords before it drops
-- below CRANK_MIN, and the probability of missing EVERY one of them -- i.e. the odds
-- that this locomotive strands the player at the first thing he tries to do with her.
-- The order matches the real sequence exactly: canCrank is tested BEFORE the attempt
-- (as startRefusal does), the charge is spent, and only then is the catch rolled
-- against the already-drained bank (as crankTick then tryStart do).
--
-- On a jump (env.externalPower) the bank never limits anything, so the budget is
-- unbounded; it stops at CAP and says so through `capped`.
--------------------------------------------------------------------------
function Engine.startBudget(s, env)
    local CAP   = 1000
    local probe = { battery     = (s and s.battery) or 0,
                    condition   = s and s.condition,
                    fuelQuality = s and s.fuelQuality }
    local primed = ((s and s.primeTime) or 0) >= C.PRIME_TIME
    local b = { attempts = 0, pAllMiss = 1.0, capped = false }
    while Engine.canCrank(probe, env) do
        if b.attempts >= CAP then b.capped = true; break end
        probe.battery = probe.battery - Engine.attemptDrain(env, primed)
        if probe.battery < 0 then probe.battery = 0 end
        primed       = true
        b.attempts   = b.attempts + 1
        b.pAllMiss   = b.pAllMiss * (1.0 - Engine.startChance(probe, env))
    end
    return b
end

--------------------------------------------------------------------------
-- primeTick(s, dt): the FUEL PRIME pump is running THIS tick. On a real EMD the
-- driver primes the fuel system (an electric pump that hums) BEFORE the starter
-- turns -- so the prime must complete before cranking begins. Accumulates prime
-- time and sips a little charge. Sets phase = "priming".
--------------------------------------------------------------------------
-- env (optional) is only read for env.pro -- see drainFactor.
function Engine.primeTick(s, dt, env)
    dt = dt or 0
    if s.running then return end
    s.phase     = "priming"
    s.primeTime = (s.primeTime or 0) + dt
    s.battery   = clamp((s.battery or 0) - C.PRIME_DRAIN * Engine.drainFactor(env) * dt,
                        0, C.BATTERY_FULL)
end

--------------------------------------------------------------------------
-- primeReady(s): has the fuel pump primed long enough for the starter to engage?
-- (A failed catch does NOT clear the prime -- you keep cranking on a primed system.
-- Letting go of the starter does, via crankReset.)
--------------------------------------------------------------------------
function Engine.primeReady(s)
    return (s.primeTime or 0) >= C.PRIME_TIME
end

--------------------------------------------------------------------------
-- crankTick(s, dt): the starter is turning THIS tick. Drains the battery and
-- accumulates crank time (toward crankReady). Sets phase = "cranking".
--------------------------------------------------------------------------
-- env (optional) is only read for env.pro -- see drainFactor.
function Engine.crankTick(s, dt, env)
    dt = dt or 0
    if s.running then return end
    s.phase     = "cranking"
    s.crankTime = (s.crankTime or 0) + dt
    s.battery   = clamp((s.battery or 0) - C.CRANK_DRAIN * Engine.drainFactor(env) * dt,
                        0, C.BATTERY_FULL)
end

--------------------------------------------------------------------------
-- crankReady(s): has the starter turned long enough to attempt a catch?
--------------------------------------------------------------------------
function Engine.crankReady(s)
    return (s.crankTime or 0) >= C.CRANK_TIME
end

--------------------------------------------------------------------------
-- crankReset(s): the driver let go of the starter (or a catch was resolved).
-- Zeroes the crank AND prime timers (letting go drops the fuel pump too, so the
-- next attempt re-primes); a still-off engine returns to "off".
--------------------------------------------------------------------------
function Engine.crankReset(s)
    s.crankTime = 0
    s.primeTime = 0
    if not s.running then s.phase = "off" end
end

--------------------------------------------------------------------------
-- crankAbort(s): an attempt ended BEFORE its catch was rolled -- a refusal mid-sequence
-- (the reverser thrown out of neutral), the driver leaving, the crash, her chunk going.
-- Zeroes the CRANK and keeps the PRIME; a still-off engine returns to "off".
--
-- THE PROTOTYPE (owner, 2026-10-25: *"switch the reverser during the start -- the sound
-- and the bar stop; put it back in neutral and it carries on from the same block"*). On
-- an EMD the start circuit runs through the reverser's neutral contact: open it and the
-- starting contactors drop out, the main generator stops motoring the diesel, and a 567
-- with no flywheel worth the name stops turning at once. A catch comes from ONE
-- continuous crank, so nothing of a broken one is banked -- the next press of START
-- turns her from zero. The fuel pressure the prime built does hold for a while, which is
-- why the prime survives (the same rule a missed catch already follows), and the charge
-- spent on the broken crank is gone. Until this existed crankTime was zeroed only by the
-- resolve, so an interrupted crank was resumed by the next attempt from where it stopped.
--------------------------------------------------------------------------
function Engine.crankAbort(s)
    if not s then return end
    s.crankTime = 0
    if not s.running and (s.phase == "priming" or s.phase == "cranking") then
        s.phase = "off"
    end
end

--------------------------------------------------------------------------
-- startAdvance(s, dt, envDrain): ONE tick of the start sequence, and the ONE
-- definition of its ladder. Returns what the starter is doing now:
--
--   "priming"  -- the electric fuel pump is running; call again next tick
--   "cranking" -- the starter is turning; call again next tick
--   "ready"    -- it has turned for CRANK_TIME: the caller must now resolve the
--                 attempt with tryStart(s, env, roll) and drop its own latch
--
-- WHY THIS IS IN THE MODEL AND NOT IN THE CONTROL LAYER (2026-08-19). Until this
-- existed the ladder -- prime BEFORE crank, a miss keeps the prime, the catch is
-- rolled only once CRANK_TIME has been turned -- was written out longhand in
-- RR_Ride.updateEngineControls and NOWHERE ELSE. So multiplayer, whose engine runs
-- on the server, had no start sequence at all: RR_ServerTrain answered a start
-- command with Engine.forceStart -- no prime, no crank, no roll, no battery spent,
-- and neither cold nor stale diesel nor condition nor the profession mattering. The
-- whole 2026-08-10 instrument stack described, in multiplayer, a thing that did not
-- happen.
--
-- The two ADAPTERS still differ, and must: one plays sounds and puts a halo over a
-- player, the other logs and sends packets. What may not differ is the ladder, so it
-- lives here, where both call it and the suite can hold a mutation against it.
--
-- envDrain is read only for env.pro (see drainFactor). The full start env -- cold,
-- external power, the licence -- is not needed until the resolve, and building it
-- every tick would cost a weather read and a table per frame for three seconds.
--------------------------------------------------------------------------
function Engine.startAdvance(s, dt, envDrain)
    if not Engine.primeReady(s) then
        Engine.primeTick(s, dt, envDrain)
        return "priming"
    end
    Engine.crankTick(s, dt, envDrain)
    if not Engine.crankReady(s) then return "cranking" end
    return "ready"
end

--------------------------------------------------------------------------
-- startRefusal(s, ctx): why the starter will not turn AT ALL, as a translation key,
-- or nil if it will. The MACHINE's half of the answer only -- every line here is a
-- fact about the locomotive or about the man's qualification, and nothing about
-- which seat he is sitting in or whether a menu slice should grey out.
--
-- ctx = {
--   derailed = bool,      -- off the rails: terminal, nothing answers
--   reverser = -1|0|1,    -- the interlock: she starts in NEUTRAL only
--   cooldown = seconds,   -- > 0 while a stalled engine is still too hot to re-crank
--   licensed = bool,      -- qualified for THIS model (profession or her journal)
--   env      = {...},     -- the same env canCrank reads (externalPower)
-- }
--
-- THE ORDER IS PART OF THE ANSWER, and that is why it is here rather than copied
-- into each adapter: the first true refusal is the one the driver is told about, so
-- moving IGUI_RR_NoFuel above IGUI_RR_OutOfOrder would send a worn-out locomotive's
-- driver off to look for diesel. The client says it as a red halo, the server as a
-- `rejected` packet -- and until 2026-08-19 the server said NOTHING at all, so a
-- refused start and a missed catch looked identical from the cab: both looked like a
-- freeze.
--
-- Every key here already ships in EN and RU (the cab halos and the HUD alarm strip
-- use them), so a refusal reaching a new channel costs no translation.
--------------------------------------------------------------------------
-- wreckInput(what, running, throttle) -> may this control stand input be worked on a
-- locomotive that is off the rails?
--
-- ONE SENTENCE: **a wreck takes the starter and the shutdown, and nothing else.** She can
-- be made to run -- Task 2.M's last phase is a man at her control stand easing her up onto
-- the frogs -- and she can never be made to move.
--
-- IT IS HERE, PURE AND EXHAUSTIVELY TESTED, RATHER THAN AS A LINE IN THE ADAPTER, because
-- the adapter is the one place in this mod nothing can drive: no harness loads RR_Ride.
-- The owner reported "still cannot start a derailed locomotive" TWICE, and the second time
-- it was this exact decision, written as `if e.derailed then return end` above the branch
-- that reaches the starter. A grep can only say that some line is there.
--
-- `what` is the input, not the outcome, and the mapping from one to the other is the
-- adapter's -- so this takes the two facts that decide which is which: whether she is
-- running, and where the throttle stands.
--   up   + stopped engine  = the STARTER      -> yes
--   up   + running engine  = notch up         -> no
--   down + running + notch 0 = the SHUTDOWN   -> yes
--   down + anything else   = notch down / nothing -> no
--   reverser               = the STARTER'S INTERLOCK -> yes
--
-- THE REVERSER IS ON THIS LIST AND THE FIRST CUT HAD IT OFF, WHICH BROKE THE VERY THING
-- THIS FUNCTION EXISTS FOR (owner, 2026-09-04: *"I cannot put the reverser in neutral on
-- a derailed locomotive, and that is what starting her needs"*). It was refused as "a
-- lever on a locomotive that is not going anywhere" -- true of what it DOES and false of
-- what it IS FOR. An EMD control stand is mechanically interlocked: the starter will not
-- turn unless the reverser is centred (`startRefusal` -> IGUI_RR_ReverserNeutral), so a
-- locomotive that came off the rails with the handle in FORWARD could never be started
-- again by anybody. The one lever that had to work was the one that was refused.
--
-- It is safe for the same reason the throttle is not: selecting a direction on a wreck
-- makes no power, moves nothing and is not simulated -- `tickDerailed` never calls
-- Drive.step. Deliberately NOT "centred for him by the crash": that would be a second,
-- invisible rule, and the halo already tells him what to do the moment he taps W.
--
-- The server says the same sentence in the wire's own vocabulary (`args.start or
-- args.stop` in RR_ServerTrain's control handler) because the alphabets differ; a suite
-- grep ties the two together so neither can be relaxed alone.
--------------------------------------------------------------------------
function Engine.wreckInput(what, running, throttle)
    if what == "up" then return running ~= true end
    if what == "down" then
        return running == true and (tonumber(throttle) or 0) == 0
    end
    if what == "reverser" then return true end
    return false
end

--------------------------------------------------------------------------
--
-- **A WRECK CAN BE STARTED, AND `ctx.derailed` IS DELETED RATHER THAN IGNORED** (owner,
-- 2026-09-04). This was the first line of the ladder from the day derailment shipped, on
-- the reasoning that a derailed locomotive is terminal and there is nothing to crank for.
-- Task 2.M ended that: the last phase of putting her back on the rails is **the pull**,
-- and the pull is a man at the control stand easing her up onto the frogs under her own
-- power. A refusal that says "she is off the rails" to somebody whose whole job is
-- getting her back on them was a hard blocker on the mechanic.
--
-- Deleted, not zeroed, and not left as an accepted-and-ignored field either -- the
-- `WET_FAC` rule. Two tests fail if `derailed` comes back into this function, and the
-- callers stopped passing it in the same edit: **a field nothing reads is how this
-- project keeps finding its next defect** (`lc` in (R), `rrDirX/Y` in (T), `_sV` in (AZ)).
--
-- SHE STILL CANNOT DRIVE OFF, and that is enforced somewhere else entirely and always
-- was: a derailed record is posed by `tickDerailed`, which never calls `Drive.step`, and
-- the throttle, the reverser and the brake are all refused at the input. Running is not
-- moving. Derailment stays terminal in the only sense that ever mattered -- she is off
-- the spline until somebody puts her back on it.
--------------------------------------------------------------------------
function Engine.startRefusal(s, ctx)
    s, ctx = s or {}, ctx or {}
    -- only a dead ENGINE refuses the starter (D14); a dead frame lets her run, not move
    if Engine.engineDead(s) then return "IGUI_RR_OutOfOrder" end
    if ctx.licensed == false then return "IGUI_RR_NoLicense" end
    if (ctx.cooldown or 0) > 0 then return "IGUI_RR_Cooling" end
    if (ctx.reverser or 0) ~= 0 then return "IGUI_RR_ReverserNeutral" end
    if (s.fuel or 0) <= 0 then return "IGUI_RR_NoFuel" end
    if not Engine.canCrank(s, ctx.env) then return "IGUI_RR_BatteryFlat" end
    return nil
end

--------------------------------------------------------------------------
-- attemptLine(n, f, roll, res): the ONE sentence a press of the starter writes into
-- a log -- which attempt it was, the roll, the chance it was measured against, and
-- the five factors with the raw input each came from.
--
-- Pure, and in the model rather than in RR_Ride, for the reason that is the whole
-- point of the 2026-08-10 work: in multiplayer the ROLL happens on the server and
-- the man who has to read it is at the other end of a wire. So the server prints
-- this line into its own log AND ships the numbers to the driver, whose client
-- prints it through this same function -- the two cannot word it differently, and a
-- player's console.txt reads exactly as it does in singleplayer. Ship the NUMBERS
-- and never the finished string: the client keeps them for RR.Ride.startReport().
--
-- `f` is Engine.startFactors' own table, so the printed terms cannot drift from the
-- ones the roll was actually resolved against.
--------------------------------------------------------------------------
function Engine.attemptLine(n, f, roll, res)
    f = f or {}
    local temp = f.tempC and string.format("%.1fC", f.tempC) or "n/a"
    return string.format(
        "[Railroader] start attempt #%d: roll %.4f vs chance %.4f -> %s"
        .. "  [base %.2f %s | batt %.2f @%.3f | cond %.2f @%.2f | diesel %.2f | cold %.2f @%s%s]",
        n or 1, roll or 0, f.chance or 0, tostring(res),
        f.base or 0, f.pro and "pro" or "self-taught",
        f.batt or 0, f.battery or 0, f.cond or 0, f.condition or 0, f.fq or 0, f.cold or 0, temp,
        f.externalPower and " | JUMPED" or "")
end

--------------------------------------------------------------------------
-- tryStart(s, env, roll): resolve one catch attempt (call when crankReady).
--   roll : a random number in [0,1) supplied by the caller (ZombRandFloat
--          in-game; a fixed value in tests) -> deterministic + pure.
-- Returns one of: "started" | "failed" | "nofuel" | "flat" | "nolicense".
--   nolicense: the driver isn't a Railroader (env.licensed == false) -> never fires.
--   nofuel : cranks but no fuel to fire -> stays off.
--   flat   : not enough charge to turn the starter (dead click).
--   started: caught -> phase "warmup", running true.
--   failed : didn't catch this time (crank more; battery already drained).
-- Always zeroes crankTime so the next attempt needs a fresh CRANK_TIME.
--------------------------------------------------------------------------
function Engine.tryStart(s, env, roll)
    -- Licence gate first: the control layer already refuses to crank, this is the
    -- backstop so no path can start a loco for an unlicensed driver.
    if not Engine.canOperate(env) then
        s.crankTime = 0
        return "nolicense"
    end
    if (s.fuel or 0) <= 0 then
        s.crankTime = 0
        return "nofuel"
    end
    if not Engine.canCrank(s, env) then
        s.crankTime = 0
        return "flat"
    end
    s.crankTime = 0
    if (roll or 0) < Engine.startChance(s, env) then
        s.running    = true
        s.phase      = "warmup"
        s.warmupTime = 0
        -- The prime is CONSUMED by a catch: the pump stops once the diesel runs on its
        -- own. A failed catch keeps it (see primeReady), a successful one must not --
        -- a leftover primeTime reads as "the starter is turning" to the fast-forward
        -- interlock, which then pinned a parked, idling loco to 1x for the whole session.
        s.primeTime  = 0
        return "started"
    end
    s.phase = "cranking"   -- keep the loop going if the driver holds the starter
    return "failed"
end

--------------------------------------------------------------------------
-- warmupTick(s, dt): advance the post-catch fast-idle warm-up; promote to
-- "running" (full power) once WARMUP_TIME has elapsed.
--------------------------------------------------------------------------
function Engine.warmupTick(s, dt)
    if s.phase ~= "warmup" then return end
    s.warmupTime = (s.warmupTime or 0) + (dt or 0)
    if s.warmupTime >= C.WARMUP_TIME then
        s.phase = "running"
    end
end

--------------------------------------------------------------------------
-- warmFactor(s): fraction of full power currently available (0..1). 0 when off;
-- ramps WARM_MIN_POWER -> 1 across the warm-up; 1 once fully running.
--------------------------------------------------------------------------
function Engine.warmFactor(s)
    if not s.running then return 0 end
    if s.phase == "running" then return 1 end
    local f = clamp((s.warmupTime or 0) / C.WARMUP_TIME, 0, 1)
    return C.WARM_MIN_POWER + f * (1.0 - C.WARM_MIN_POWER)
end

--------------------------------------------------------------------------
-- maxNotch(s, env): the highest throttle notch the prime mover will honour right
-- now. Full range once running; capped (but always >= 1 so it can crawl) during
-- warm-up; 0 when off. The control layer clamps the driver's lever to this.
-- env is optional -- an UNLICENSED driver (env.licensed == false) gets notch 0: an
-- already-running loco still coasts and brakes under them, it just makes no power.
-- So does a driver with CARS on who may not work a consist (consistBlocked, 3e).
--
-- IMMOBILIZATION (Task 1.N step 5): a loco whose condition has fallen to 0 (<= IMMOBILIZE_AT)
-- also gets notch 0 -- a SOFT mechanical failure. This gate sits BEFORE the running check so it
-- bites even on a diesel that is warm and running: the loco won't roll under throttle, but still
-- coasts and brakes. Pure input on s.condition, so the module stays engine-free and unit-testable.
-- (Engine-side, owner 2026-07-24: the client STALLS a running diesel the tick condition hits 0 --
-- RR_TrainEntity -- and startChance is then 0, so it can't be cranked back until repaired.)
-- Recoverable once a repair path exists; NOT a derail (that is terminal + off-rails, Step 6).
--------------------------------------------------------------------------
function Engine.maxNotch(s, env)
    if not Engine.canOperate(env) then return 0 end
    if Engine.consistBlocked(env) then return 0 end
    if Engine.outOfOrder(s) then return 0 end
    if not s.running then return 0 end
    if s.phase == "running" then return C.NOTCH_MAX end
    return math.max(1, math.floor(Engine.warmFactor(s) * C.NOTCH_MAX + 1e-9))
end

--------------------------------------------------------------------------
-- Condition DEGRADATION curves (Task 1.N step 5, owner spec 2026-07-24). All PURE, so
-- unit-tested in bare Lua; the engine-side (RR_TrainEntity / RR_Ride) rolls them.
--------------------------------------------------------------------------

-- tractionMult(cond): multiplier on max tractive effort (and on V_MAX) from condition.
-- Flat 1.0 while healthy (cond >= TRACTION_FULL_AT), then LINEAR 1.0 -> 0.5 down to cond 0,
-- with a hard TRACTION_FLOOR so even a wrecked-but-alive loco can still crawl home (a floor
-- is what keeps "low condition" a warning, not a synonym for death).
--   cond 1.0..0.5 => 1.00 · 0.40 => 0.90 · 0.25 => 0.75 · 0.10 => 0.60 · 0 => 0.50 (>= floor)
function Engine.tractionMult(cond)
    cond = clamp(cond or 1, 0, 1)
    if cond >= C.TRACTION_FULL_AT then return 1.0 end
    local m = 0.5 + (cond / C.TRACTION_FULL_AT) * 0.5   -- 1.0 at FULL_AT -> 0.5 at 0
    if m < C.TRACTION_FLOOR then m = C.TRACTION_FLOOR end
    return m
end

-- conditionStartFactor(cond): condition's contribution to the START catch chance (a factor
-- folded into startChance). Gentle: clamp(0.5 + cond*START_COND_K, 0, 1) -- saturates to 1
-- (no penalty) by cond ~0.17, is ~0.80 at cond 0.10, ~0.59 at 0.03. At/below IMMOBILIZE_AT
-- the loco is OUT OF ORDER -> 0 (cannot be started until repaired).
function Engine.conditionStartFactor(cond)
    cond = cond or 1
    if cond <= (C.IMMOBILIZE_AT or 0) then return 0 end
    return clamp(0.5 + cond * C.START_COND_K, 0, 1)
end

-- stallChanceThrottleUp(cond): probability [0..1] that DEMANDING more power (a notch-up)
-- kills a worn engine. Zero at/above STALL_AT; below it grows linearly.
--   cond 0.20 => 0.03 · 0.15 => 0.06 · 0.10 => 0.09 · 0.05 => 0.12 · 0.01 => ~0.14
function Engine.stallChanceThrottleUp(cond)
    cond = clamp(cond or 1, 0, 1)
    if cond >= C.STALL_AT then return 0 end
    return (C.STALL_AT - cond) * C.STALL_UP_K
end

-- stallChancePerMin(cond): probability [0..1] the engine dies during ONE periodic check
-- (once per STALL_CHECK_PERIOD of in-traction running). Zero at/above STALL_AT.
--   cond 0.10 => ~0.0375 (a stall every ~27 min of running) · 0.05 => 0.05 (~20 min)
function Engine.stallChancePerMin(cond)
    cond = clamp(cond or 1, 0, 1)
    if cond >= C.STALL_AT then return 0 end
    return (C.STALL_AT - cond) * C.STALL_MIN_K
end

-- sputterTier(cond): COSMETIC severity 0..3 for the audio/visual precursors (spec section 4)
-- -- 0 healthy, 1 occasional cough (< SPUTTER_T1), 2 rough + darker smoke (< SPUTTER_T2),
-- 3 constant misfire (< SPUTTER_T3). Pure tier only; the actual sound/particles are wired
-- engine-side (deferred follow-up). 0 when out of order (a dead engine doesn't sputter).
function Engine.sputterTier(cond)
    cond = clamp(cond or 1, 0, 1)
    if cond <= (C.IMMOBILIZE_AT or 0) then return 0 end
    if cond < C.SPUTTER_T3 then return 3 end
    if cond < C.SPUTTER_T2 then return 2 end
    if cond < C.SPUTTER_T1 then return 1 end
    return 0
end

--------------------------------------------------------------------------
-- runTick(s, dt, load): a running engine burns fuel (idle floor + load) and the
-- generator tops the battery back up. load = 0..1 (notchEff / NOTCH_MAX).
-- Returns true if the tank JUST ran dry this tick (caller stalls the engine).
--------------------------------------------------------------------------
function Engine.runTick(s, dt, load)
    if not s.running then return false end
    dt = dt or 0
    local l    = clamp(load or 0, 0, 1)
    local burn = (C.IDLE_BURN + C.LOAD_BURN * l) * Engine.fuelRate() * dt
    local had  = (s.fuel or 0) > 0
    s.fuel     = clamp((s.fuel or 0) - burn, 0, C.FUEL_CAP)
    s.battery  = clamp((s.battery or 0) + C.RECHARGE_RATE * dt, 0, C.BATTERY_FULL)
    return had and s.fuel <= 0
end

--------------------------------------------------------------------------
-- stop(s): normal shutdown (driver) or a stall (out of fuel). Back to cold OFF;
-- fuel/battery are preserved.
--------------------------------------------------------------------------
function Engine.stop(s)
    s.running    = false
    s.phase      = "off"
    s.primeTime  = 0
    s.crankTime  = 0
    s.warmupTime = 0
end

--------------------------------------------------------------------------
-- forceStart(s): DEBUG bypass (the G auto-cruise) -- skip the crank/warm-up and
-- put the engine straight into full-power RUNNING.
--------------------------------------------------------------------------
function Engine.forceStart(s)
    s.running    = true
    s.phase      = "running"
    s.warmupTime = C.WARMUP_TIME
    s.primeTime  = 0
    s.crankTime  = 0
end

--------------------------------------------------------------------------
-- phaseLabel(s): short HUD string for the current phase.
--------------------------------------------------------------------------
function Engine.phaseLabel(s)
    local p = s and s.phase or "off"
    if p == "off"      then return "OFF"     end
    if p == "priming"  then return "PRIME"   end
    if p == "cranking" then return "START"   end
    if p == "warmup"   then return "WARMING" end
    if p == "running"  then return "RUNNING" end
    return p
end

RR = RR or {}
RR.Engine = Engine

return Engine
