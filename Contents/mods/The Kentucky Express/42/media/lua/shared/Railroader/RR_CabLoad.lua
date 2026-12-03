--***********************************************************************
-- Railroader / RR_CabLoad -- AN OVERLOADED RIDER PAYS WHAT A CAR'S OCCUPANT PAYS
-- (owner, 2026-09-20: "is there discomfort from being overloaded while he sits in the cab?")
--
-- THERE WAS NOT, AND THERE WAS SOMETHING WORSE INSTEAD. Vanilla has two rules for a character
-- carrying too much, and both are spelled getVehicle() -- nil on an IsoAnimal, so a rider in
-- our cab got the pedestrian's half of each:
--
--   (1) DISCOMFORT. BodyDamage.UpdateDiscomfort (:3214-3264) sums bed / clothing / corpse /
--       hypo / hyper / wet modifiers and IsoGameCharacter.getVehicleDiscomfortModifier
--       (:15392) = HEAVY_LOAD moodle level * ZomboidGlobals.vehicleDiscomfortWhenOverEncumbered
--       (defines.lua: 0.25) -- for a character IN A VEHICLE, else 0. Ours read 0.
--   (2) HEALTH. BodyDamage.Update :2320-2334 takes health and strains the back of anybody at
--       moodle level 3-4 -- unless getVehicle() ~= null, asleep, sitting on the ground or on
--       furniture. Ours is none of those (he is only setIsResting), so a man who carried the
--       130-unit re-railing kit to her and sat down in the cab went on losing health to 75 and
--       stiffening his back, which a car's occupant never does. (The fifth condition there,
--       metabolicTarget ~= SeatedResting, is dead code: Thermoregulator.updateMetabolicRate
--       resets the target to -1 at :748, earlier in the same Update.)
--
-- THE HEALTH HALF HAS AN EXACT HOOK AND USES IT. The branch ends on
--   LuaEventManager.triggerEvent("OnPlayerGetDamage", parentChar, "HEAVYLOAD", heavyLoadDamage)
-- (:2357), fired right after ReduceGeneralHealth, with the amount. So nothing is guessed and
-- nothing is compensated "on average": the handler puts back exactly what was taken --
-- ReduceGeneralHealth (:1059) takes (val / N) / damageModifier(i) off every part, AddHealth
-- puts the same back -- and takes the back strain off again: addBackMuscleStrain(dmg / 2)
-- (:16695) is dmg/2 * 2.5 * SandboxVars.MuscleStrainFactor on Torso_Upper and Torso_Lower.
-- REJECTED, because each is the obvious idea: setSitOnGround / setSittingOnFurniture are
-- ANIMATION variables ("sitonground", IsoGameCharacter:877-879) and would put him into the
-- sit state machine; setHealthReductionFromSevereBadMoodles(0) would also switch off bleeding,
-- thirst, hunger and sickness damage in the cab.
--
-- THE DISCOMFORT HALF IS A CORRECTION TO VANILLA'S OWN STEP, NOT A SECOND INTEGRATOR. The
-- engine moves the stat toward its target T_e by lerp(D, T, r), r = 0.005 * multiplier
-- (* 0.025 while rising), and SETS it while asleep. We cannot hand it a bigger target (there
-- is no setter for any term), so each frame we add
--       step(D0, T') - step(D0, T_e)
-- where T' is the same target with the vehicle term in and D0 is the stat as we left it at
-- the end of the previous frame -- i.e. exactly what the engine's step started from. With no
-- overload T' = T_e and nothing is written at all. The rate branch is why this cannot be a
-- bare "+ delta * r": the engine picks its rate from ITS target, so between T_e and T' it is
-- falling at r while the true motion is rising at r * 0.025.
--
-- BOTH SIDES. BodyDamage.Update returns at once on a connected client (:2120) -- in
-- multiplayer the SERVER runs it for every player -- so this file is in shared/ and each
-- side binds its own "is he seated in a cab" and calls frame() once per engine frame:
-- RR_Ride (singleplayer / co-op host's own process) and RR_ServerTrain.
--
-- Knobs (live): CabLoad.DISCOMFORT / CabLoad.NO_DAMAGE (false = the old behaviour, for an
-- A/B). Instrument: RR.CabLoad.report(). Engine calls go through pcall(f, args) on named
-- functions; nothing here allocates per frame.
--***********************************************************************

RR = RR or {}

local CabLoad = {}
RR.CabLoad = CabLoad

CabLoad.DISCOMFORT = true
CabLoad.NO_DAMAGE  = true

-- Counters for report() (the (V) lesson: an instrument that cannot be zeroed cannot measure).
CabLoad.stats = { corrections = 0, lastCorr = 0, lastTarget = 0, lastEngine = 0,
                  undone = 0, healthBack = 0, stiffBack = 0, exact = nil }

--------------------------------------------------------------------------
-- PURE
--------------------------------------------------------------------------
local function clamp(v, lo, hi) if v < lo then return lo elseif v > hi then return hi end return v end

-- vehicleMod(level) -> what getVehicleDiscomfortModifier would have returned in a car.
function CabLoad.vehicleMod(level, k)
    level = tonumber(level) or 0
    if level <= 0 then return 0 end
    return level * (tonumber(k) or 0.25)
end

local BED = { badBed = 0.3, badBedPillow = 0.2, floor = 0.5, floorPillow = 0.4 }

-- target(inp, vehicle) -> UpdateDiscomfort's discomfortTarget (0..100), with `vehicle` as
-- the vehicle term. inp: dragging, clothing, asleep, bedType, hypo, hyper, wet (moodle
-- levels), intox (0..100).
function CabLoad.target(inp, vehicle)
    local m = (inp.dragging and 0.3 or 0)
            + (tonumber(inp.clothing) or 0)
            + ((inp.asleep and BED[inp.bedType or ""]) or 0)
            + 0.1 * (tonumber(inp.hypo) or 0)
            + 0.1 * (tonumber(inp.hyper) or 0)
            + 0.1 * (tonumber(inp.wet) or 0)
            + (tonumber(vehicle) or 0)
    m = m * (1 - 0.5 * ((tonumber(inp.intox) or 0) / 100))
    return clamp(m, 0, 1) * 100
end

-- step(d, t, mult, asleep) -> the stat after one engine frame (:3250-3264).
function CabLoad.step(d, t, mult, asleep)
    if asleep then return t end
    local r = 0.005 * (tonumber(mult) or 0)
    if t > d then r = r * 0.025 end
    if math.abs(t - d) < r then return t end          -- PZMath.equal(a, b, delta)
    return d + (t - d) * r
end

-- correction(d0, inp, vehicle, mult) -> what to add to the engine's own result this frame.
function CabLoad.correction(d0, inp, vehicle, mult)
    if not vehicle or vehicle <= 0 then return 0, 0, 0 end
    local te = CabLoad.target(inp, 0)
    local tp = CabLoad.target(inp, vehicle)
    if tp == te then return 0, tp, te end
    return CabLoad.step(d0, tp, mult, inp.asleep) - CabLoad.step(d0, te, mult, inp.asleep), tp, te
end

-- strainBack(dmg, factor) -> the stiffness addBackMuscleStrain(dmg / 2) put on each torso part.
function CabLoad.strainBack(dmg, factor)
    factor = tonumber(factor) or 0
    if factor <= 0 then return 0 end
    return (dmg / 2) * 2.5 * factor
end

--------------------------------------------------------------------------
-- ADAPTER
--------------------------------------------------------------------------
-- seated(chr) -> true while this character rides in one of our cabs. ONE binding per process
-- (RR_Ride or RR_ServerTrain); unbound = nobody is seated = this file does nothing.
local seatedFn = nil
function CabLoad.bindSeated(fn)
    if seatedFn and fn and seatedFn ~= fn then
        print("[Railroader] RR_CabLoad: a SECOND seated() binding was refused -- a process guard has drifted")
        return false
    end
    seatedFn = fn
    return true
end
local function isSeated(chr)
    if not seatedFn then return false end
    local ok, v = pcall(seatedFn, chr)
    return ok and v == true
end

-- Per-player memory of the stat as WE left it, valid only if written on the previous frame.
local memo = {}
local frameNo = 0
local inp = {}                                      -- scratch, reused

local function readInputs(p, out)
    local mo, st = p:getMoodles(), p:getStats()
    out.level    = mo:getMoodleLevel(MoodleType.HEAVY_LOAD)
    out.hypo     = mo:getMoodleLevel(MoodleType.HYPOTHERMIA)
    out.hyper    = mo:getMoodleLevel(MoodleType.HYPERTHERMIA)
    out.wet      = mo:getMoodleLevel(MoodleType.WET)
    out.intox    = st:get(CharacterStat.INTOXICATION)
    out.d        = st:get(CharacterStat.DISCOMFORT)
    out.clothing = p:getClothingDiscomfortModifier()
    out.dragging = p:isDraggingCorpse()
    out.asleep   = p:isAsleep()
    out.bedType  = out.asleep and p:getBedType() or nil
    out.mult     = getGameTime():getMultiplier()
end
local function writeDiscomfort(p, v) p:getStats():set(CharacterStat.DISCOMFORT, v) end

-- beginFrame(): once per engine frame, before the tick() calls of that frame.
function CabLoad.beginFrame()
    frameNo = frameNo + 1
    if frameNo % 3600 == 0 then                      -- a player who left for good
        for k, m in pairs(memo) do
            if frameNo - m.frame > 3600 then memo[k] = nil end
        end
    end
end

-- tick(p): once per engine frame for every seated player, AFTER the engine's update.
function CabLoad.tick(p)
    if not p or not CabLoad.DISCOMFORT then return end
    local okIn, err = pcall(readInputs, p, inp)
    if not okIn then
        -- Loud, once: a read that throws every frame is this half silently switched off.
        if not CabLoad._readWarned then
            CabLoad._readWarned = true
            print("[Railroader] RR_CabLoad: the engine would not answer, discomfort half is OFF -- " .. tostring(err))
        end
        return
    end
    local m = memo[p]
    if not m then m = { frame = -1, d = 0 }; memo[p] = m end
    local d = inp.d
    if m.frame == frameNo - 1 and type(d) == "number" then
        local k = ZomboidGlobals and ZomboidGlobals.VehicleDiscomfortWhenOverEncumbered
        local corr, tp, te = CabLoad.correction(m.d, inp, CabLoad.vehicleMod(inp.level, k), inp.mult)
        if corr ~= 0 then
            d = clamp(d + corr, 0, 100)
            if pcall(writeDiscomfort, p, d) then
                local s = CabLoad.stats
                s.corrections = s.corrections + 1
                s.lastCorr, s.lastTarget, s.lastEngine = corr, tp, te
            else
                d = inp.d
            end
        end
    end
    m.frame, m.d = frameNo, d
end

-- The health half. Fired by the ENGINE, inside BodyDamage.Update, right after the damage.
local function partCount(bd) return bd:getBodyParts():size() end
local function giveBack(bd, i, amount)
    bd:getBodyParts():get(i):AddHealth(amount / BodyPartType.getDamageModifyer(i))
end
local function unStrain(chr, x)
    chr:addStiffness(BodyPartType.Torso_Upper, -x)
    chr:addStiffness(BodyPartType.Torso_Lower, -x)
end
local function addGeneral(bd, dmg) bd:AddGeneralHealth(dmg) end

function CabLoad.onDamage(chr, kind, dmg)
    if kind ~= "HEAVYLOAD" or not CabLoad.NO_DAMAGE then return end
    dmg = tonumber(dmg) or 0
    if dmg <= 0 or not chr or not isSeated(chr) then return end
    local bd = chr:getBodyDamage()
    if not bd then return end
    local s = CabLoad.stats
    local okN, n = pcall(partCount, bd)
    local exact = okN and type(n) == "number" and n > 0
    if exact then
        for i = 0, n - 1 do
            if not pcall(giveBack, bd, i, dmg / n) then exact = false; break end
        end
    end
    -- Should the per-part door ever shut: the engine's own even spread. Not exact (it skips
    -- the damage modifier), but the total is right and it cannot fail.
    if not exact then pcall(addGeneral, bd, dmg) end
    s.exact = exact
    local x = CabLoad.strainBack(dmg, SandboxVars and SandboxVars.MuscleStrainFactor)
    if x > 0 and pcall(unStrain, chr, x) then s.stiffBack = s.stiffBack + x end
    s.undone, s.healthBack = s.undone + 1, s.healthBack + dmg
end
if Events and Events.OnPlayerGetDamage then Events.OnPlayerGetDamage.Add(CabLoad.onDamage) end

function CabLoad.resetCounters()
    local s = CabLoad.stats
    s.corrections, s.lastCorr, s.lastTarget, s.lastEngine = 0, 0, 0, 0
    s.undone, s.healthBack, s.stiffBack, s.exact = 0, 0, 0, nil
end

function CabLoad.report()
    local s = CabLoad.stats
    print("[Railroader] cab load: discomfort=" .. tostring(CabLoad.DISCOMFORT)
          .. "  no-damage=" .. tostring(CabLoad.NO_DAMAGE)
          .. "  seated() bound=" .. tostring(seatedFn ~= nil))
    local p = getPlayer and getPlayer()
    if p and pcall(readInputs, p, inp) then
        local k = ZomboidGlobals and ZomboidGlobals.VehicleDiscomfortWhenOverEncumbered
        local v = CabLoad.vehicleMod(inp.level, k)
        print(string.format("  you: seated=%s  heavy-load level=%s  discomfort=%.2f  engine target=%.1f"
              .. "  target as in a car=%.1f", tostring(isSeated(p)), tostring(inp.level),
              inp.d or -1, CabLoad.target(inp, 0), CabLoad.target(inp, v)))
    end
    print(string.format("  discomfort corrections=%d  (last %.5f, toward %.1f against the engine's %.1f)",
          s.corrections, s.lastCorr, s.lastTarget, s.lastEngine))
    print(string.format("  heavy-load damage undone=%d time(s)  health given back=%.4f  back stiffness"
          .. " taken off=%.4f  per-part exact=%s", s.undone, s.healthBack, s.stiffBack, tostring(s.exact)))
    if isClient and isClient() then
        print("  (connected client: the SERVER runs body damage; its own RR.CabLoad does this work)")
    end
end

print("[Railroader] RR_CabLoad.lua: loaded OK (an overloaded rider pays a car's fare: discomfort, no damage)")

return CabLoad
