--***********************************************************************
-- Railroader / RR_CaboosePower  --  the caboose's electricity (Task 3.F phase 5), PURE
--
-- docs/ROLLING_STOCK_DESIGN.md §13.3. THE PROTOTYPE: a freight train has no power line through it (the
-- MU cable runs between locomotives only, and a GP7 has no head-end power), so a caboose fed itself --
-- an AXLE GENERATOR charging a low-voltage BATTERY under the frame, which carried the lamps and, on the
-- later cars, a small fridge. Nothing in it comes from the locomotive's diesel.
--
-- THE RULE IN THE GAME (owner, 2026-10-12):
--   * ROLLING on the rails above walking pace (V_AXLE) -> the axle carries every load and CHARGES the
--     battery (CHARGE per game hour, on top of the loads);
--   * STANDING -> the battery carries the loads. NO FIXED TIME: it drains by the sum of what is
--     SWITCHED ON (DRAW per game hour each), so the more is on, the sooner it is flat;
--   * a running vanilla GENERATOR powering a square under the car (RR_TankPower's rule with the grid
--     part switched off -- owner: no wayside plug for a caboose in the field) carries the loads instead
--     of the battery and CHARGES it (CHARGE_GROUND, owner 2026-10-13: shore power ran through a charger),
--     and the caboose's load is billed to that generator's fuel (genLoad / genAccount);
--   * flat and no generator -> nothing works.
-- A derailed car's axle turns nothing.
-- THE CONSUMERS are the fridge and the cabin lamps, and BOTH ARE SWITCHES THE PLAYER MOVES (the
-- project's standing rule, RR_Lights: everything that bills a battery is a switch the player put on and
-- can put off) -- on the electrical panel left of the rear end door, by the sink. Both start OFF.
--
-- THE NUMBERS, a charge of 0..1 (owner's pick "moderate", 2026-10-12; the two draws swapped round on
-- 2026-10-13 -- the fridge is the big consumer, as vanilla's generator already prices it: 0.08 L/h against
-- a light's 0.002):
--     fridge alone ~17 h · lamps alone ~33 h · both ~11 h · empty -> full in 2 h of running, 4 h on a generator
--
-- THE FRIDGE AND VANILLA'S ROT (verified in the decompile and the live jar, 2026-10-12). Food.updateAge
-- slows rotting only when the container isFridge() (type "fridge", or IsFridge on the parent's sprite)
-- AND its source square haveElectricity() -- i.e. a real generator. A battery cannot pass that test, and
-- the container's customTemperature (§13.3 assumed it) is read only for the food's HEAT, never for its
-- age. So the fridge is (1) setCustomTemperature(0.2) while it runs (cold food, as vanilla's powered
-- fridge) and (2) a CORRECTION of the age by vanilla's own arithmetic: for every hour the fridge ran,
-- the food is handed back (1 - FridgeFactor) of the age vanilla gave it, scaled by FoodRotSpeed
-- (ageCredit). customTemperature is NOT saved by ItemContainer.save -- the adapter sets it every pass.
--
-- SAVE FORMAT (the car's animal modData): rrCbCharge (0..1), rrCbLamps / rrCbFridge (booleans), rrCbAt
-- (the world-age hour last booked). Absent = a new caboose: full, both switches off.
-- Engine-free; the adapter is client/RR_CaboosePowerClient.lua (singleplayer -- the server half is
-- phase 9, owner 2026-10-12).
--***********************************************************************

RR = RR or {}
local P = {}
RR.CaboosePower = P

P.MD_CHARGE = "rrCbCharge"    -- SAVE FORMAT
P.MD_LAMPS  = "rrCbLamps"     -- SAVE FORMAT
P.MD_FRIDGE = "rrCbFridge"    -- SAVE FORMAT
P.MD_AT     = "rrCbAt"        -- SAVE FORMAT

P.C = {
    START    = 1.0,     -- a caboose never booked: a full battery
    CHARGE   = 0.50,    -- per game hour while the axle turns (on top of carrying the loads)
    V_AXLE   = 2.0,     -- m/s: above walking pace the axle generator is in
    DRAW     = { fridge = 0.06, lamps = 0.03 },   -- per game hour each, while the BATTERY carries it
    COLD     = 0.2,     -- the fridge's customTemperature while it runs (vanilla's powered fridge)
    -- A GENERATOR CHARGES IT (owner, 2026-10-13: a yard's shore power ran through a charger that fed the
    -- loads AND topped the battery up -- that is what the plug was for), at half the axle's rate
    CHARGE_GROUND = 0.25,   -- per game hour on a generator
    -- what the caboose costs the generator, in vanilla's own units (litres an hour BEFORE the sandbox's
    -- GeneratorFuelConsumption multiplier -- IsoGenerator's own constants): a single fridge, a light
    -- switch, a car battery charger (only while the battery is not full)
    GEN = { fridge = 0.08, lamps = 0.002, charge = 0.05 },
    MAX_STEP = 24 * 400,  -- hours: a booked interval is never longer (a clock that jumped backwards / corrupt save)
}

--------------------------------------------------------------------------
-- the state: { charge, lamps, fridge, at }
--------------------------------------------------------------------------
local function clamp01(v)
    v = tonumber(v) or 0
    if v < 0 then return 0 elseif v > 1 then return 1 end
    return v
end
function P.read(md)
    md = type(md) == "table" and md or {}
    local c = md[P.MD_CHARGE]
    return { charge = c == nil and P.C.START or clamp01(c),
             lamps = md[P.MD_LAMPS] == true, fridge = md[P.MD_FRIDGE] == true,
             at = tonumber(md[P.MD_AT]) }
end
function P.write(md, st)
    if type(md) ~= "table" or not st then return false end
    md[P.MD_CHARGE] = clamp01(st.charge)
    md[P.MD_LAMPS]  = st.lamps == true
    md[P.MD_FRIDGE] = st.fridge == true
    md[P.MD_AT]     = st.at
    return true
end

-- load(st) -> per game hour: the sum of the switched-on consumers' draws
function P.load(st)
    if not st then return 0 end
    local d = 0
    if st.fridge then d = d + P.C.DRAW.fridge end
    if st.lamps then d = d + P.C.DRAW.lamps end
    return d
end

-- axle(speed, derailed) -> the axle generator is in
function P.axle(speed, derailed)
    if derailed then return false end
    return math.abs(tonumber(speed) or 0) > P.C.V_AXLE
end

-- source(st, axle, ground) -> "axle" | "ground" | "battery" | "none"
function P.source(st, axle, ground)
    if axle then return "axle" end
    if ground then return "ground" end
    if st and (st.charge or 0) > 0 then return "battery" end
    return "none"
end

-- powered(st, axle, ground) -> the consumers have power right now
function P.powered(st, axle, ground) return P.source(st, axle, ground) ~= "none" end

-- hoursLeft(st) -> game hours the battery carries the present load; nil = nothing on (it holds)
function P.hoursLeft(st)
    local l = P.load(st)
    if l <= 0 then return nil end
    return (st.charge or 0) / l
end

--------------------------------------------------------------------------
-- step(st, hours, axle, ground) -> powered hours: books `hours` of game time onto the state and returns
-- how many of them the consumers had power (the same figure for every switched-on consumer -- they
-- share one battery). Analytic, so x40 or a day away is one call.
--------------------------------------------------------------------------
function P.step(st, hours, axle, ground)
    hours = tonumber(hours) or 0
    if hours <= 0 or not st then return 0 end
    if hours > P.C.MAX_STEP then hours = P.C.MAX_STEP end
    if axle then
        st.charge = clamp01((st.charge or 0) + P.C.CHARGE * hours)
        return hours
    end
    if ground then
        st.charge = clamp01((st.charge or 0) + P.C.CHARGE_GROUND * hours)
        return hours
    end
    local l = P.load(st)
    local c = st.charge or 0
    if l <= 0 then return c > 0 and hours or 0 end
    local t = c / l
    if t >= hours then
        local left = c - l * hours
        if left < 1e-9 then left = 0 end     -- the last drop: flat is flat, not 7e-18
        st.charge = clamp01(left)
        return hours
    end
    st.charge = 0
    return t
end

--------------------------------------------------------------------------
-- the fridge's correction to vanilla's age (Food.getFridgeFactor / getFoodRotSpeed, the same tables)
--------------------------------------------------------------------------
local FRIDGE = { 0.4, 0.3, 0.2, 0.1, 0.03, 0.0 }
local ROT    = { 1.7, 1.4, 1.0, 0.7, 0.4 }
function P.fridgeFactor(opt) return FRIDGE[tonumber(opt) or 3] or 0.2 end
function P.rotSpeed(opt)     return ROT[tonumber(opt) or 3] or 1.0 end
-- ageCredit(hours, fridgeOpt, rotOpt) -> DAYS of age to hand back for `hours` of a running fridge:
-- vanilla ages food by hours * rotSpeed / 24 and a powered fridge by that times FridgeFactor
function P.ageCredit(hours, fridgeOpt, rotOpt)
    hours = tonumber(hours) or 0
    if hours <= 0 then return 0 end
    return hours * (1 - P.fridgeFactor(fridgeOpt)) * P.rotSpeed(rotOpt) / 24
end

--------------------------------------------------------------------------
-- describe(st, src) -> key, a1, a2: the inspect / panel line (IGUI_RR_CbPower*)
--   axle    "axle generator, battery N %"     ground  "generator (battery N %)"
--   battery "battery N %, ~M h at this load"  (BatteryIdle when nothing is switched on)
--   none    "none -- the battery is flat"
--------------------------------------------------------------------------
function P.percent(st) return math.floor(clamp01(st and st.charge or 0) * 100 + 0.5) end

--------------------------------------------------------------------------
-- THE WIRE (Task 3.F phase 9c, owner's decision 2 of §16.15: one per-car field). On a server the SERVER
-- books the battery, and every client needs the state to draw the lamps, the lit windows and the panel:
--   cb = { c = <charge, whole percent>, l = 1, f = 1, s = "a" | "g" | "n" }
-- each part ABSENT at its default -- 100 %, lamps off, fridge off, source the battery -- and the whole
-- field absent when all are (the protocol's grammar: a caboose nobody touched costs nothing).
-- wire(st, src) -> the table or nil;  unwire(t) -> st { charge, lamps, fridge }, src
--------------------------------------------------------------------------
P.SRC_WIRE = { axle = "a", ground = "g", none = "n" }
P.SRC_UNWIRE = { a = "axle", g = "ground", n = "none" }
-- 9d: `t` = the stove's light radius (1..8) while it burns, absent while cold -- the radius and not the
-- fuel, so a burning stove re-sends at most seven times in its last hour, not every game minute
function P.wire(st, src, fireR)
    if not st then return nil end
    local t, any = {}, false
    local pc = P.percent(st)
    if pc ~= 100 then t.c = pc; any = true end
    if st.lamps then t.l = 1; any = true end
    if st.fridge then t.f = 1; any = true end
    local s = P.SRC_WIRE[src or ""]
    if s then t.s = s; any = true end
    fireR = tonumber(fireR)
    if fireR and fireR > 0 then t.t = math.floor(fireR); any = true end
    return any and t or nil
end
-- unwire(t) -> st, src, fireR (nil = the stove is cold)
function P.unwire(t)
    t = type(t) == "table" and t or {}
    local st = { charge = clamp01((tonumber(t.c) or 100) / 100), lamps = t.l ~= nil, fridge = t.f ~= nil }
    local src = P.SRC_UNWIRE[t.s or ""] or "battery"
    local r = tonumber(t.t)
    return st, src, (r and r > 0) and r or nil
end
-- wireKey(t) -> a string that changes when the field does (the server sends only on a change)
function P.wireKey(t)
    if not t then return "" end
    return string.format("%s|%s|%s|%s|%s", tostring(t.c), tostring(t.l), tostring(t.f), tostring(t.s), tostring(t.t))
end
function P.describe(st, src)
    local pct = P.percent(st)
    if src == "axle" then return "IGUI_RR_CbPowerAxle", pct end
    if src == "ground" then return "IGUI_RR_CbPowerGround", pct end
    if src == "battery" then
        local h = P.hoursLeft(st)
        if not h then return "IGUI_RR_CbPowerBatteryIdle", pct end
        return "IGUI_RR_CbPowerBattery", pct, string.format("%.0f", math.max(h, 0))
    end
    return "IGUI_RR_CbPowerNone", pct
end

--------------------------------------------------------------------------
-- THE GENERATOR'S BILL (owner, 2026-10-13: the caboose's load must count in the generator's fuel and
-- show in its Generator Info). IsoGenerator burns totalPowerUsing litres an hour (x the sandbox
-- multiplier) and recomputes that figure from the vanilla objects in its range whenever something near it
-- changes -- wiping anything we added. The figure has a public getter and setter, so the adapter adds the
-- caboose's share and, when the generator has recomputed under it, takes the new figure as the base.
--   genLoad(st) -> raw L/h, parts: the fridge and the lamps when switched on, the charger while not full
--   genAccount(rec, cur, ours, eps) -> the total to set, the record to keep. rec = { set, ours } from the
--     last time; cur = the generator's figure now (raw). cur still what we set -> base = set - ours; else
--     the generator recomputed -> base = cur.
--------------------------------------------------------------------------
function P.genLoad(st)
    local raw, parts = 0, {}
    if not st then return raw, parts end
    if st.fridge then raw = raw + P.C.GEN.fridge; parts[#parts + 1] = "fridge" end
    if st.lamps then raw = raw + P.C.GEN.lamps; parts[#parts + 1] = "lamps" end
    if (st.charge or 0) < 1 then raw = raw + P.C.GEN.charge; parts[#parts + 1] = "charge" end
    return raw, parts
end
function P.genAccount(rec, cur, ours, eps)
    eps = eps or 1e-5
    cur, ours = tonumber(cur) or 0, tonumber(ours) or 0
    local base = cur
    if rec and math.abs(cur - (rec.set or 0)) <= eps then base = (rec.set or 0) - (rec.ours or 0) end
    if base < 0 then base = 0 end
    local total = base + ours
    return total, { set = total, ours = ours }
end
-- litres(v) -> vanilla's "#.####" (IsoGenerator.decimalFormat): four places, trailing zeros dropped
function P.litres(v)
    local s = string.format("%.4f", tonumber(v) or 0)
    s = s:gsub("0+$", ""):gsub("%.$", "")
    return s
end

--------------------------------------------------------------------------
-- lampChannels(colour, level, day) -> r, g, b: what a cabin lamp's IsoLightSource is handed.
-- Its own light is colour * level * 0.5 (LightingJNI doubles a channel, so the lit tile reads `level`).
-- THE LAMP MADE THE CABIN DARKER BY DAY (owner, 2026-10-12: "switched on it gets darker, off lighter"):
-- phase 3's window sources hand the engine the OUTDOOR level straight (RR_CarInterior.windowLight, up to
-- 1.0 = white), and the native mixer evidently blends the sources on a tile rather than adding them, so a
-- dim warm lamp beside a bright white window pulled the tile down. So no channel of the lamp is ever
-- below the window light (`day`, the level the window sources burn at; nil = none): by day the lamp
-- matches the daylight and takes nothing away, at night it is its own warm 0.70.
--------------------------------------------------------------------------
function P.lampChannels(colour, level, day)
    colour = colour or { 1, 1, 1 }
    local lv = (tonumber(level) or 0.7) * 0.5
    local d = tonumber(day) or 0
    local function ch(c) local v = (c or 1) * lv; return v < d and d or v end
    return ch(colour[1]), ch(colour[2]), ch(colour[3])
end

--------------------------------------------------------------------------
-- panelLines(st, src) -> { {key, a1, a2}, ... }: what the PANEL shows the player above its switches
-- (owner, 2026-10-12: "how is she fed, how much charge is left, what do the switched-on things draw --
-- so the player can judge the consumption"):
--   1. the source        IGUI_RR_CbSrc<Axle|Ground|Battery|None>
--   2. the charge        IGUI_RR_CbCharge (N %)
--   3. the load          IGUI_RR_CbLoadNone                 nothing is on
--                        IGUI_RR_CbLoadLeft (L %/h, ~H h)    the battery carries it
--                        IGUI_RR_CbLoadCarried (L %/h)       the axle / a generator carries it
--                        IGUI_RR_CbLoad (L %/h)              on but no power (nothing is drawn)
-- drawPercent(which) -> one consumer's draw in % of the battery per game hour (for its switch's label).
--------------------------------------------------------------------------
local function pctPerHour(v) return math.floor(v * 100 + 0.5) end
function P.drawPercent(which) return pctPerHour(P.C.DRAW[which] or 0) end
function P.panelLines(st, src)
    local out = {}
    local srcKey = ({ axle = "IGUI_RR_CbSrcAxle", ground = "IGUI_RR_CbSrcGround",
                      battery = "IGUI_RR_CbSrcBattery" })[src] or "IGUI_RR_CbSrcNone"
    out[1] = { srcKey }
    out[2] = { "IGUI_RR_CbCharge", P.percent(st) }
    local l = P.load(st)
    if l <= 0 then
        out[3] = { "IGUI_RR_CbLoadNone" }
    elseif src == "battery" then
        out[3] = { "IGUI_RR_CbLoadLeft", pctPerHour(l), string.format("%.0f", math.max(P.hoursLeft(st) or 0, 0)) }
    elseif src == "axle" or src == "ground" then
        out[3] = { "IGUI_RR_CbLoadCarried", pctPerHour(l) }
    else
        out[3] = { "IGUI_RR_CbLoad", pctPerHour(l) }
    end
    return out
end

print("[Railroader] RR_CaboosePower loaded (the caboose's battery: axle / battery / generator -- Task 3.F phase 5)")
