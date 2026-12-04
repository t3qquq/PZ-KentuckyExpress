--***********************************************************************
-- Railroader / RR_CrewInjury -- A COLLISION HURTS THE PEOPLE IN THE CAB, AND IT HURTS THEM
-- THE WAY A CAR CRASH DOES (owner, 2026-09-19).
--
-- THE RULE IS VANILLA'S, PORTED LINE FOR LINE; ONLY THE INPUT IS OURS. A car's occupants are
-- hurt from `BaseVehicle.update` -> `crash(delta * 3)` -> `damagePlayers` ->
-- `addRandomDamageFromCrash` (BaseVehicle.java:3555-3579, 4784-4831, 9786-9863):
--   * delta = the CAR'S OWN change of velocity in m/s over the contact (jniLinearVelocity is
--     m/s -- VehicleManager.java:232 turns it into km/h with *3.6), divided by 3 when the car
--     was doing less than 6 m/s before it;
--   * damage = delta * 3 / modifier, modifier from the CarDamageOnImpact sandbox option
--     (1.9 / 1.6 / 1.3 / 1.1 / 0.9, Normal = 1.3);
--   * 1 body part, 1-2 above 40, 2-3 above 70; each part max(rand(d-15, d), 5), times the
--     healer trait (Fast 0.8 / Slow 1.2), InjurySeverity (0.5 / 1 / 1.5), the vehicle
--     script's playerDamageProtection, and 0.9;
--   * a deep wound above 40 (1 in 12), else a fracture above 50 (1 in 10, BoneFracture; the
--     neck and the groin take a deep wound instead), and above 30 a cut from the window
--     glass (1 in 12, a fifth of those with the glass still in it);
--   * PlayerDamageFromCrash off = nobody is hurt; god mode = not hurt; OnPlayerGetDamage
--     fires with "CARCRASHDAMAGE"; on a server `sendDamage` ships the result.
--
-- THE INPUT IS WHAT THE CREW FEELS, NOT HOW FAST SHE WAS GOING (owner's pick of three). A
-- 114 t locomotive barely notices a car (the sweep bleeds 8 % of her speed: DV.WRECK) or a
-- concrete block she punches through (DV.BARRIER 0), so neither reaches the threshold and a
-- grade-crossing collision leaves the cab unhurt -- which is what really happens to a crew.
-- What hurts is a FULL STOP: a HARD strike (a railcar, a buffer, another locomotive, a cut
-- she may not take) and the end of the rails. Every one of those takes her to zero in the
-- tick, so delta = the speed she had.
--
-- THREE NUMBERS ARE OURS, AND THEY ARE THE WHOLE OF THE BALANCE:
--   PROTECTION 0.8 -- the best any vanilla vehicle offers (the sports / small / off-road
--     templates; an ordinary car is 1.1). A steel cab behind a long hood is safer than a
--     sedan, not safer than physics: at 72 km/h a railcar still costs 1-2 parts at 22-33.
--   DERAIL_FAC 1.25 -- coming off the rails throws the cab about; a quarter more than the
--     same stop on the rails. Applied to the damage, so it can reach the next part-count band.
--   A TRAIN'S STOP STAYS AT A CAR CRASH'S PRICE (owner, 2026-10-23). Tried the same day: x2 damage
--     and frequent wounds (at 40 mph vanilla's rule was 10-15 % of health and no wound). One test on
--     a server killed the rider outright -- 54 mph off the end of the rails in a caboose, three parts
--     at ~120 HP each, the neck among them (a part over 100 is a part at 0, and vanilla weighs the
--     neck 0.7 of the whole body) -- and the owner put it back to the car's level. Deleted, not zeroed.
--     Then (same day, after a 31 mph strike cost 4 % and a leg) TRAIN_FAC 1.5 on the damage alone,
--     vanilla's wound odds kept: measured over 200 000 rolls, a 40 mph strike ~18 % of health, 65 mph
--     ~49 % (0.8 % dead), 65 mph off the rails ~60 % (7 % dead). Cab and cars alike; not a jump.
--   THE THRESHOLD IS TESTED AFTER THE LOW-SPEED DIVISION, where vanilla tests it before. In
--     vanilla any bump over 1 m/s costs a part at least 5; here a stop from under 3 m/s
--     (11 km/h) costs nothing, because backing onto a railcar at a walk and coupling up are
--     ROUTINE railway work and a locomotive that bruised her driver at every buffer would
--     teach the player to fear the job the mod is about. The one deliberate departure.
--
-- WHAT IS NOT HERE: who sits in the cab. Each simulation hands `hurtCrew` its own list --
-- singleplayer the local rider (RR_TrainEntity), the server the driver and passengers by
-- online id (RR_ServerCollision / RR_ServerTrain). Since 2026-10-23 the same stop also hurts
-- whoever rides her CARS (hurtRiders: the cab's own price, his own car's derailment). A connected client does nothing: the
-- server owns the body, as it does for a car (`damagePlayers` opens on `!GameClient.client`).
--
-- Pure above the ADAPTER line (unit-tested with an injected dice); engine calls below it.
--***********************************************************************

RR = RR or {}

local CI = {}
RR.CrewInjury = CI

CI.C = {
    PROTECTION = 0.8,    -- playerDamageProtection of the cab (vanilla range 0.8..1.4)
    TRAIN_FAC  = 1.5,    -- a train's dead stop against a car crash (owner, 2026-10-23); hurtCrew /
                         -- hurtRiders only -- a jump off a moving car keeps vanilla's price
    DERAIL_FAC = 1.25,   -- the same stop, off the rails
    CRASH_MULT = 3.0,    -- BaseVehicle.update: crash(delta * 3.0F, ...)
    SLOW_V     = 6.0,    -- m/s: below this before the contact, delta /= 3
    SLOW_DIV   = 3.0,
    DV_MIN     = 1.0,    -- delta <= this: nothing (tested AFTER the division -- see header)
    FINAL      = 0.9,    -- addRandomDamageFromCrash: realDamage *= 0.9F
    GLASS_BROKEN = 0,    -- broken windows counted by vanilla; a cab's are never broken
}
CI.enabled = true

-- CarDamageOnImpact 1..5 -> modifier (BaseVehicle.crash's switch; case 2 falls through to
-- the default break with 1.6 already set).
CI.MODIFIER = { 1.9, 1.6, 1.3, 1.1, 0.9 }
-- InjurySeverity 1..3 -> multiplier (only 1 and 3 have a case).
CI.SEVERITY = { 0.5, 1.0, 1.5 }

CI.PART_FIRST = 0        -- BodyPartType.Hand_L
CI.PART_MAX   = 17       -- BodyPartType.MAX (exclusive upper bound of Rand.Next)
CI.NECK       = 9
CI.GROIN      = 10

--------------------------------------------------------------------------
-- crashDamage(dv, vBefore, carDamageOnImpact) -> vanilla's `damage`, before the per-part
-- rolls. dv = the change of speed in m/s, vBefore = the speed before the contact (a full
-- stop: the same number). 0 = nobody is hurt.
--------------------------------------------------------------------------
function CI.crashDamage(dv, vBefore, carDamageOnImpact)
    local d = math.abs(dv or 0)
    local before = math.abs(vBefore or d)
    if before < CI.C.SLOW_V then d = d / CI.C.SLOW_DIV end
    if d <= CI.C.DV_MIN then return 0 end
    local m = CI.MODIFIER[carDamageOnImpact or 3] or 1.3
    return d * CI.C.CRASH_MULT / m
end

-- damageFor(v, derailed, carDamageOnImpact, fac) -> the damage a full stop from v hands the crew.
-- fac: TRAIN_FAC for a train's stop, nil = vanilla's car (a jump off a moving car).
function CI.damageFor(v, derailed, carDamageOnImpact, fac)
    local dmg = CI.crashDamage(v, v, carDamageOnImpact)
    if dmg > 0 and derailed then dmg = dmg * CI.C.DERAIL_FAC end
    if dmg > 0 and fac then dmg = dmg * fac end
    return dmg
end

-- hurts(v) -> does a full stop from v hurt anybody at all (on Normal settings). A cheap test
-- a caller asks before it builds a crew list -- a locomotive leaning on a railcar calls its
-- stop path every tick, from rest.
function CI.hurts(v)
    return CI.crashDamage(v, v) > 0
end

--------------------------------------------------------------------------
-- plan(damage, rnd, o, out) -> the list of injuries, one entry per body part:
--   { part = 0..16, amount = HP, deep = bool, fracture = time or nil,
--     glass = bool, glassDeep = bool }
-- rnd.int(lo, hi) is Rand.Next(int, int) (hi exclusive), rnd.float(lo, hi) Rand.Next(float,
-- float). o = { healer = "fast"|"slow"|nil, severity = 1..3, boneFracture = bool,
-- protection = number }. Pure: the whole of addRandomDamageFromCrash's arithmetic, in its
-- order, so a test can drive every branch.
--------------------------------------------------------------------------
function CI.plan(damage, rnd, o, out)
    out = out or {}
    for i = #out, 1, -1 do out[i] = nil end
    if not damage or damage <= 0 then return out end
    o = o or {}
    local n = 1
    if damage > 40 then n = rnd.int(1, 3) end
    if damage > 70 then n = rnd.int(2, 4) end
    local prot = o.protection or CI.C.PROTECTION
    local sev  = CI.SEVERITY[o.severity or 2] or 1.0
    for _ = 1, n do
        local idx  = rnd.int(CI.PART_FIRST, CI.PART_MAX)
        local real = math.max(rnd.float(damage - 15, damage), 5)
        if o.healer == "fast" then real = real * 0.8
        elseif o.healer == "slow" then real = real * 1.2 end
        real = real * sev * prot * CI.C.FINAL
        local e = { part = idx, amount = real, deep = false, glass = false, glassDeep = false }
        if real > 40 and rnd.int(0, 12) == 0 then
            e.deep = true
        elseif real > 50 and rnd.int(0, 10) == 0 and o.boneFracture ~= false then
            if idx == CI.NECK or idx == CI.GROIN then
                e.deep = true
            else
                e.fracture = rnd.float(rnd.float(10, real + 10), rnd.float(real + 20, real + 30))
            end
        end
        if real > 30 and rnd.int(0, 12 - CI.C.GLASS_BROKEN) == 0 then
            e.glass = true
            e.glassDeep = rnd.int(0, 5) == 0
        end
        out[#out + 1] = e
    end
    return out
end

--------------------------------------------------------------------------
-- ADAPTER -- engine calls from here down.
--------------------------------------------------------------------------

local function rInt(lo, hi) return math.floor(ZombRand(lo, hi)) end
local function rFloat(lo, hi) return ZombRandFloat(lo, hi) end
CI.RNG = { int = rInt, float = rFloat }

local function sandbox(name)
    local sv = SandboxVars
    if type(sv) ~= "table" then return nil end
    return sv[name]
end

local function isGod(chr)  return chr:isGodMod() end
local function isDead(chr) return chr:isDead() end
local function hasFast(chr) return chr:hasTrait(CharacterTrait.FAST_HEALER) end
local function hasSlow(chr) return chr:hasTrait(CharacterTrait.SLOW_HEALER) end
local function nameOf(chr) return chr:getUsername() end

local function applyOne(chr, e)
    local bd = chr:getBodyDamage()
    local part = bd:getBodyPart(BodyPartType.FromIndex(e.part))
    part:AddDamage(e.amount)
    if e.deep then part:generateDeepWound() end
    if e.fracture then part:generateFracture(e.fracture) end
    if e.glass then
        local gp = bd:setScratchedWindow()
        if gp and e.glassDeep then
            gp:generateDeepWound()
            gp:setHaveGlass(true)
        end
    end
end

local function fireEvent(chr, dmg) triggerEvent("OnPlayerGetDamage", chr, "CARCRASHDAMAGE", dmg) end
local function ship(chr) sendDamage(chr) end

CI.count = 0         -- injuries applied this session (report)
CI.last  = nil       -- { v, derailed, damage, why, who, parts } of the last one

--------------------------------------------------------------------------
-- hurt(chr, v, derailed, why, protection) -> the damage handed over (0 = nobody hurt), or nil
-- when the character was skipped (none, dead, god mode, the sandbox option off, the knob off).
-- A full stop from v m/s. The one place the engine is touched. `protection` overrides the cab's
-- (step 5c-2: a man jumping off a moving car has no cab round him -- RR_CarInterior.C.JUMP_PROTECTION).
--------------------------------------------------------------------------
-- `fac` = TRAIN_FAC for a train's stop (hurtCrew, hurtRiders); nil = vanilla's car.
function CI.hurt(chr, v, derailed, why, protection, fac)
    if not chr or not CI.enabled then return nil end
    if sandbox("PlayerDamageFromCrash") == false then return nil end
    local okD, dead = pcall(isDead, chr)
    if okD and dead then return nil end
    local okG, god = pcall(isGod, chr)
    if okG and god then return nil end
    local dmg = CI.damageFor(v, derailed, sandbox("CarDamageOnImpact"), fac)
    if dmg <= 0 then return 0 end
    local okF, fast = pcall(hasFast, chr)
    local okS, slow = pcall(hasSlow, chr)
    local o = {
        healer = (okF and fast) and "fast" or ((okS and slow) and "slow" or nil),
        severity = sandbox("InjurySeverity"),
        boneFracture = sandbox("BoneFracture") ~= false,
        protection = protection,
    }
    local plan = CI.plan(dmg, CI.RNG, o)
    local total, parts = 0, {}
    for i = 1, #plan do
        local e = plan[i]
        if pcall(applyOne, chr, e) then
            total = total + e.amount
            parts[#parts + 1] = string.format("%d:%.1f%s%s%s", e.part, e.amount,
                e.deep and "+deep" or "", e.fracture and "+fracture" or "",
                e.glass and (e.glassDeep and "+glass(in)" or "+glass") or "")
        end
    end
    pcall(fireEvent, chr, dmg)
    if isServer and isServer() then pcall(ship, chr) end
    local okN, who = pcall(nameOf, chr)
    CI.count = CI.count + 1
    CI.last = { v = v, derailed = derailed and true or false, damage = dmg, why = why,
                who = okN and who or "?", parts = table.concat(parts, " ") }
    print(string.format("[Railroader] crew injury (%s): %s -- stop from %.2f m/s%s -> damage %.1f, %d part(s) [%s]",
        tostring(why or "?"), tostring(CI.last.who), v or 0, derailed and ", DERAILED" or "",
        dmg, #plan, CI.last.parts))
    return dmg
end

-- hurtCrew(list, v, derailed, why, protection) -> how many were hurt. `list` is an array of
-- characters; `protection` nil = the cab's.
function CI.hurtCrew(list, v, derailed, why, protection)
    if not list then return 0 end
    local n = 0
    for i = 1, #list do
        local d = CI.hurt(list[i], v, derailed, why, protection, CI.C.TRAIN_FAC)
        if d and d > 0 then n = n + 1 end
    end
    return n
end

--------------------------------------------------------------------------
-- THE PEOPLE RIDING HER CARS (owner, 2026-10-23). The cab's crew is not the whole train: a man on a
-- boxcar's floor or in a caboose stops dead with it. He is hurt by the same rule, from the same
-- stop and at the CAB'S price (owner, same day: a separate 1.0 for "no cab round him" was tried and
-- taken out with the x2 above) -- only "derailed" is HIS car's, not hers: the quarter more is for
-- being thrown about by the unit under his feet coming off the rails.
--   wasDerailed(e, out) -> out[i] = whether unit i was off the rails BEFORE the strike (a snapshot
--     taken ahead of RR_Train.hardImpact / runOffEnd, which derail the cars they name).
--   carIndex(e, id) -> the index of car `id` in e.units (never her), or nil.
--   hurtRiders(e, riders, idx, was, v, why) -> how many were hurt; riders[k] stands on e.units[idx[k]].
--------------------------------------------------------------------------
function CI.wasDerailed(e, out)
    out = out or {}
    for i = #out, 1, -1 do out[i] = nil end
    local units = e and e.units
    if units then
        for i = 1, #units do out[i] = (units[i] and units[i].derailed) and true or false end
    end
    return out
end

function CI.carIndex(e, id)
    if not (e and e.units and id ~= nil) then return nil end
    local hi = RR.Train and RR.Train.headIndex and RR.Train.headIndex(e) or nil
    for i = 1, #e.units do
        local u = e.units[i]
        if i ~= hi and u and u.id == id then return i end
    end
    return nil
end

function CI.hurtRiders(e, riders, idx, was, v, why)
    if not (e and riders and idx) then return 0 end
    local n = 0
    for k = 1, #riders do
        local i = idx[k]
        local u = i and e.units and e.units[i]
        if u then
            local off = (u.derailed and not (was and was[i])) and true or false
            local d = CI.hurt(riders[k], v, off, why, nil, CI.C.TRAIN_FAC)
            if d and d > 0 then n = n + 1 end
        end
    end
    return n
end

-- deckRidersOnline(e, decks, out, idx) -> the connected players the SERVER holds on a car of record
-- e (RR_ServerTrain.decks: online id -> { id = the car's unit id, ... }), and in idx the index of
-- each one's car. Found by the car's id, not by the latch's record, so a coupling that moved the car
-- into another record cannot hand him to the wrong train.
function CI.deckRidersOnline(e, decks, out, idx)
    out, idx = out or {}, idx or {}
    for i = #out, 1, -1 do out[i] = nil end
    for i = #idx, 1, -1 do idx[i] = nil end
    if not (e and decks) or type(getOnlinePlayers) ~= "function" then return out, idx end
    local list = getOnlinePlayers()
    local n = (list and list:size()) or 0
    for k = 0, n - 1 do
        local p = list:get(k)
        local ok, oid = pcall(p.getOnlineID, p)
        local d = ok and oid ~= nil and decks[oid] or nil
        local i = d and CI.carIndex(e, d.id)
        if i then
            out[#out + 1] = p
            idx[#idx + 1] = i
        end
    end
    return out, idx
end

-- crewOnline(e, out) -> the connected players seated in record e (driver + passengers), by
-- online id: the SERVER's list. e.driver is the driver's id, e.passengers[id] = seat.
function CI.crewOnline(e, out)
    out = out or {}
    for i = #out, 1, -1 do out[i] = nil end
    if not e or type(getOnlinePlayers) ~= "function" then return out end
    local list = getOnlinePlayers()
    local n = (list and list:size()) or 0
    for i = 0, n - 1 do
        local p = list:get(i)
        local ok, id = pcall(p.getOnlineID, p)
        if ok and id ~= nil and (id == e.driver or (e.passengers and e.passengers[id])) then
            out[#out + 1] = p
        end
    end
    return out
end

--------------------------------------------------------------------------
-- report() -- the knobs, the sandbox options that bear on it, the table of what a stop
-- costs, and the last injury. Spends nothing.
--------------------------------------------------------------------------
function CI.report()
    local cdi = sandbox("CarDamageOnImpact")
    print(string.format("[Railroader] CrewInjury: enabled=%s protection=%.2f derailFac=%.2f trainFac=%.2f  sandbox: PlayerDamageFromCrash=%s CarDamageOnImpact=%s InjurySeverity=%s BoneFracture=%s",
        tostring(CI.enabled), CI.C.PROTECTION, CI.C.DERAIL_FAC, CI.C.TRAIN_FAC or 1,
        tostring(sandbox("PlayerDamageFromCrash")), tostring(cdi),
        tostring(sandbox("InjurySeverity")), tostring(sandbox("BoneFracture"))))
    local sev = CI.SEVERITY[sandbox("InjurySeverity") or 2] or 1.0
    for _, kmh in ipairs({ 11, 18, 29, 50, 72, 105 }) do
        local v = kmh / 3.6
        local d = CI.damageFor(v, false, cdi, CI.C.TRAIN_FAC)
        local k = CI.C.PROTECTION * CI.C.FINAL * sev
        local lo = (d > 0) and math.max(d - 15, 5) * k or 0
        local hi = (d > 0) and math.max(d, 5) * k or 0
        local parts = (d > 70) and "2-3" or ((d > 40) and "1-2" or ((d > 0) and "1" or "0"))
        print(string.format("[Railroader]   full stop at %3d km/h: damage %5.1f -> %s part(s), %.0f-%.0f HP each in the cab (derailed: damage %.1f)",
            kmh, d, parts, lo, hi, CI.damageFor(v, true, cdi, CI.C.TRAIN_FAC)))
    end
    if CI.last then
        print(string.format("[Railroader]   last: %s, %s, stop from %.2f m/s%s, damage %.1f [%s]; %d this session",
            tostring(CI.last.who), tostring(CI.last.why), CI.last.v or 0,
            CI.last.derailed and " derailed" or "", CI.last.damage, CI.last.parts, CI.count))
    else
        print("[Railroader]   nobody in a cab has been hurt this session")
    end
end

print("[Railroader] RR_CrewInjury.lua: loaded OK (a hard stop hurts the crew the way a car crash does)")

return CI
