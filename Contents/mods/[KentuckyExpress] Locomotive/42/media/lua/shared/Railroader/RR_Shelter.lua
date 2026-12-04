--***********************************************************************
-- Railroader / RR_Shelter  -- a caboose keeps its people dry and warm when it is NOT a vanilla room
-- (Task 3.F phase 7, spike S-CB3, owner's decisions 2026-10-13)
--
-- A STANDING caboose with somebody in its cabin is a vanilla room (phase 6, RR_SightWall + part XV): dry,
-- a building's temperature, the stove's own heat source. A MOVING one is not -- no walls, no roof -- so
-- the engine finds its people outside, rained on and in the wind. This file gives them back what a
-- room would, through the two channels the engine reads:
--
-- 1. RAIN -- the room's wetness step, in place of the street's. BodyDamage.UpdateWetness (:715) calls
--    ClothingWetness.updateWetness(rain, 0) for a man it finds outside in the rain, (0, dryRate) for
--    one in a room. Owner's decision (b) -- NOT isResting for everyone aboard, which would close the
--    walk around a moving car -- and his choice of the full port over a "freeze": every frame, for a
--    man on a sheltered zone (RR_CarInterior.sheltered: the cabin, the end doorways, the platforms and
--    the stairs -- owner: dry there too), while it rains, the state is put back as this file left it at
--    the end of the previous frame and RR_Wetness.step(0, dryRate) -- vanilla's own step, ported --
--    runs in the engine's place, then the stat merge. Order of a frame: OnPlayerUpdate ->
--    IsoGameCharacter.updateInternal -> BodyDamage.Update -> UpdateWetness, then OnTick (where this
--    runs), then the render: the moodle reads our stat.
--    * A man vanilla ALREADY treats as indoors (a room, a roof, the tent branch) gets the same step
--      from both, so the correction is exact for him too -- it is skipped in a room, for cost
--      (so the verify below runs only off a room: a platform, a stair, a moving car).
--    * Without rain the street's step IS the room's step (UpdateWetness :764: `!isOutside ||
--      !isRaining` -> the same drying branch), so nothing is written -- and that is the instrument:
--      every VERIFY_EVERY frames, without rain, the port is run on the snapshot and compared with what
--      the ENGINE actually did. report() prints the worst deviation. A port that drifts from vanilla
--      shows there in a minute of standing in a caboose; a measurement that can fail.
--    * The engine computes wetness only where BodyDamage.Update runs: singleplayer / a co-op host's own
--      process, and the dedicated SERVER for every player. A connected client never writes it here.
--    * What it overwrites: anything else that changed a worn item's or a body part's wetness in the same
--      frame (an item poured over himself). Items put on this frame are left as the engine made them.
-- 2. WIND AND HEAT -- an IsoHeatSource on his squares (RR_HeatPin), in the CABIN only, while his square
--    is not in a room: built against the raw air (cancels the wind chill exactly, RR_Cab's rule) and,
--    if the stove burns, at the stove's own warmth at his distance from the DRAWN stove -- vanilla's
--    arithmetic (IsoCell.getHeatSourceHighestTemperature, IsoFireplace: 35 degC, radius by fuel), not
--    the hidden IsoFireplace's own source, which stands a tile behind on a moving car and is re-made a
--    frame after every move. No inertia (owner): warm while it burns, as vanilla's stove. On a
--    connected client this source is what the WINDCHILL moodle reads (it is computed there); on the
--    server it is what his body reads -- both processes place one (RR_HeatPin's header).
--
-- Bindings, ONE per process (refused twice, RR_CabLoad's rule):
--   bindWhere(fn)    fn(chr) -> g, u, w, carId, kind  (his point in an END-DOOR car's frame), or nil
--   bindPlayers(fn)  fn(out) -> n: the characters to look at this frame into out[1..n]
--   bindStove(fn)    fn(carId) -> lit, fuel, wx, wy  (the stove, its point in the world), or nil
-- frame() is called once per engine frame AFTER the engine's update (OnTick).
-- Knobs (live): Shelter.enabled / .DRY / .WARM / .VERIFY_EVERY (0 = never). Shelter.override(chr) --
-- a spike's hook (client/RR_SpikeRain): returns true to treat chr as on a caboose's cabin anywhere.
--***********************************************************************

RR = RR or {}
require("Railroader/RR_Wetness")
require("Railroader/RR_HeatPin")
require("Railroader/RR_Cab")

local Wet = RR.Wetness
local Sh = {}
RR.Shelter = Sh

Sh.enabled      = true
Sh.DRY          = true
Sh.WARM         = true
Sh.VERIFY_EVERY = 30
Sh.override     = nil

-- vanilla's stove (IsoFireplace.java:42, :294-296)
Sh.STOVE_C      = 35
Sh.STOVE_R_MIN  = 1
Sh.STOVE_R_MAX  = 8
Sh.STOVE_FUEL_FULL = 60

Sh.stats = { frames = 0, corrections = 0, readFail = 0, writeFail = 0, verified = 0,
             worstDev = 0, lastDev = nil, lastAt = nil, heatWants = 0, lastCabinC = nil, lastSrc = nil,
             lastStove = nil, lastWhy = nil }

local function clamp(x, lo, hi) if x < lo then return lo elseif x > hi then return hi end return x end

--------------------------------------------------------------------------
-- PURE: the stove's warmth at a distance, vanilla's arithmetic
--------------------------------------------------------------------------
-- stoveRadius(fuel) -> (int)GameTime.Lerp(1, 8, min(fuel, 60) / 60)
function Sh.stoveRadius(fuel)
    local t = math.min(fuel or 0, Sh.STOVE_FUEL_FULL) / Sh.STOVE_FUEL_FULL
    if t < 0 then t = 0 end
    local r = Sh.STOVE_R_MIN + (Sh.STOVE_R_MAX - Sh.STOVE_R_MIN) * t
    return math.floor(r)       -- Java's (int) cast truncates; r is never negative
end

-- stoveFelt(amb, fuel, dist) -> the air a man `dist` tiles from a burning stove reads, outdoors:
-- mod = clamp(air - 30, -15, 5); lerp(1 - d/R, air, 35 + mod); a hard gate at d >= R; never below air
function Sh.stoveFelt(amb, fuel, dist)
    amb = amb or 10
    local R = Sh.stoveRadius(fuel)
    local d = math.max(0, dist or 0)
    if R <= 0 or d * d >= R * R then return amb end
    local mod = clamp(amb - 30, -15, 5)
    local t = amb + (1 - d / R) * (Sh.STOVE_C + mod - amb)
    if t < amb then return amb end
    return t
end

-- cabinTemp(amb, stove) -> the cabin's air for him: the raw air (no wind), or the stove's if warmer
--   stove = { lit = bool, fuel = n, dist = tiles } or nil
function Sh.cabinTemp(amb, stove)
    amb = amb or 10
    if stove and stove.lit and (stove.fuel or 0) > 0 then
        return math.max(amb, Sh.stoveFelt(amb, stove.fuel, stove.dist))
    end
    return amb
end

--------------------------------------------------------------------------
-- bindings
--------------------------------------------------------------------------
local whereFn, playersFn, stoveFn = nil, nil, nil
local function bindOne(cur, fn, what)
    if cur and fn and cur ~= fn then
        print("[Railroader] RR_Shelter: a SECOND " .. what .. " binding was refused -- a process guard has drifted")
        return cur
    end
    return fn
end
function Sh.bindWhere(fn)   whereFn   = bindOne(whereFn, fn, "where()") end
function Sh.bindPlayers(fn) playersFn = bindOne(playersFn, fn, "players()") end
function Sh.bindStove(fn)   stoveFn   = bindOne(stoveFn, fn, "stove()") end
function Sh.bound() return whereFn ~= nil, playersFn ~= nil, stoveFn ~= nil end

-- does BodyDamage run in this process? (not on a connected client: BodyDamage.java:2120)
function Sh.bodyHere()
    return not (isClient and isClient())
end

Sh.pins = RR.HeatPin.pinSet("caboose cabin")

--------------------------------------------------------------------------
-- the model: read a live character (engine-facing; every call exists in the live jar, 2026-10-13)
--------------------------------------------------------------------------
local ivs = nil
local function itemVisuals()
    if not ivs then ivs = ItemVisuals.new() end
    return ivs
end

local function partEntry(entries, item, isClothing)
    local id = item:getID()
    local e = entries[id]
    if e then return e end
    e = { obj = item, id = id, wet = item:getWetness(), clothing = isClothing, holes = {}, nparts = 1 }
    if isClothing then
        local vis = item:getVisual()
        e.visual = vis ~= nil
        e.vis = vis
        e.resist = item:getWaterResistance()
    else
        e.visual = false
        e.resist = 0
    end
    entries[id] = e
    return e
end

local function readModel(p)
    local bd = p:getBodyDamage()
    local thermo = bd:getThermoregulator()
    local iv = itemVisuals()
    p:getItemVisuals(iv)
    local m = { preItems = {}, parts = {}, body = {}, entries = {}, lists = {} }
    local entries, lists = m.entries, m.lists
    local nv = iv:size()
    for i = 0, nv - 1 do
        local item = iv:get(i):getInventoryItem()
        if item and instanceof(item, "Clothing") then
            local e = partEntry(entries, item, true)
            e.blood = item:getBloodClothingType() ~= nil
            m.preItems[#m.preItems + 1] = e
        end
    end
    for i = nv - 1, 0, -1 do
        local item = iv:get(i):getInventoryItem()
        if item then
            local types = item:getBloodClothingType()
            if types ~= nil then
                local covered = BloodClothingType.getCoveredParts(types)
                local e = partEntry(entries, item, instanceof(item, "Clothing"))
                e.nparts = covered:size()
                for c = 0, covered:size() - 1 do
                    local bp = covered:get(c)
                    local ix = bp:index()
                    local L = lists[ix]
                    if not L then L = {}; lists[ix] = L end
                    L[#L + 1] = e
                    if e.vis then e.holes[ix] = e.vis:getHole(bp) end
                end
            end
        end
    end
    local parts = bd:getBodyParts()
    for i = 0, parts:size() - 1 do m.body[i + 1] = parts:get(i):getWetness() end
    local nBlood = BloodBodyPartType.MAX:index()
    for ix = 0, nBlood - 1 do
        local bpt = BodyPartType.FromIndex(ix)
        if bpt ~= BodyPartType.MAX then
            local part = bd:getBodyPart(bpt)
            local node = thermo and thermo:getNodeForBloodType(BloodBodyPartType.FromIndex(ix))
            if part and node then
                m.parts[#m.parts + 1] = { key = ix, body = BodyPartType.ToIndex(bpt) + 1, list = lists[ix] or {},
                    sec = node:getSecondaryDelta(), dist = node:getDistToCore(), skin = node:getSkinCelcius(),
                    umbrella = BodyPartType.GetUmbrellaMod(bpt) }
            end
        end
    end
    m.extTemp = thermo and thermo:getExternalAirTemperature() or 0
    local h1, h2 = p:getPrimaryHandItem(), p:getSecondaryHandItem()
    m.umbrella = (h1 ~= nil and h1:isProtectFromRainWhileEquipped()) or (h2 ~= nil and h2:isProtectFromRainWhileEquipped())
    m.stat = p:getStats():get(CharacterStat.WETNESS)
    local gt = getGameTime()
    local mult = gt and gt:getMultiplier() or 1
    local ZG = ZomboidGlobals
    m.baseInc = ((ZG and ZG.WetnessIncrease) or 0.015) * mult
    m.baseDec = ((ZG and ZG.WetnessDecrease) or 0.01) * mult
    m.airC = getClimateManager():getAirTemperatureForCharacter(p)
    return m
end
Sh._readModel = readModel

-- the snapshot: what the step will start from next frame
local function snapshot(m, frame, into)
    local s = into or {}
    s.frame, s.stat = frame, m.stat
    s.body = s.body or {}
    for i = 1, #m.body do s.body[i] = m.body[i] end
    for i = #m.body + 1, #s.body do s.body[i] = nil end
    s.items = {}
    for id, e in pairs(m.entries) do s.items[id] = e.wet end
    return s
end
Sh._snapshot = snapshot

-- rewind(m, snap): the model back to the state the engine's step started from
local function rewind(m, snap)
    for i = 1, #m.body do
        local v = snap.body[i]
        if v ~= nil then m.body[i] = v end
    end
    for id, e in pairs(m.entries) do
        local v = snap.items[id]
        if v ~= nil then e.wet = v end
    end
    m.stat = snap.stat
end
Sh._rewind = rewind

local function writeModel(p, m)
    local parts = p:getBodyDamage():getBodyParts()
    for i = 0, parts:size() - 1 do
        local v = m.body[i + 1]
        if v ~= nil then parts:get(i):setWetness(v) end
    end
    -- only Clothing has setWetness (Clothing.java:793); a worn non-clothing item with a
    -- BloodClothingType (a backpack) has getWetness on InventoryItem and nothing to write,
    -- and vanilla's ClothingWetness never writes it either. Writing it threw every rainy frame.
    for _, e in pairs(m.entries) do
        if e.clothing then e.obj:setWetness(e.wet) end
    end
    p:getStats():set(CharacterStat.WETNESS, m.stat)
end

-- deviation(a, b) -> the largest difference between two models' wetness (body, items, stat)
local function deviation(a, b)
    local d = math.abs((a.stat or 0) - (b.stat or 0))
    for i = 1, #a.body do d = math.max(d, math.abs((a.body[i] or 0) - (b.body[i] or 0))) end
    for id, e in pairs(a.entries) do
        local o = b.entries[id]
        if o then d = math.max(d, math.abs(e.wet - o.wet)) end
    end
    return d
end
Sh._deviation = deviation

local memo = {}            -- character -> snapshot
local frameNo = 0
local function raining()
    local cm = getClimateManager()
    return cm ~= nil and cm:isRaining()
end

local function wetness(p)
    local okR, m = pcall(readModel, p)
    if not okR or not m then
        Sh.stats.readFail = Sh.stats.readFail + 1
        if not Sh._readSaid then
            Sh._readSaid = true
            print("[Railroader] RR_Shelter: could not read a character's wetness -- the caboose does not keep him dry -- "
                  .. tostring(m))
        end
        memo[p] = nil
        return
    end
    local snap = memo[p]
    local fresh = snap ~= nil and snap.frame == frameNo - 1
    if raining() then
        if fresh then
            rewind(m, snap)
            Wet.step(m, 0, Wet.dryRate(m.airC))
            Wet.merge(m)
            if pcall(writeModel, p, m) then
                Sh.stats.corrections = Sh.stats.corrections + 1
            else
                Sh.stats.writeFail = Sh.stats.writeFail + 1
            end
        end
        memo[p] = snapshot(m, frameNo, snap)
        return
    end
    -- no rain: the engine's step IS the room's -- verify the port against it every VERIFY_EVERY frames
    local N = Sh.VERIFY_EVERY or 0
    if N > 0 then
        if fresh and frameNo % N == 0 then
            local ok2, mine = pcall(readModel, p)
            if ok2 and mine then
                rewind(mine, snap)
                Wet.step(mine, 0, Wet.dryRate(mine.airC))
                Wet.merge(mine)
                local d = deviation(mine, m)
                local s = Sh.stats
                s.verified, s.lastDev = s.verified + 1, d
                if d > s.worstDev then s.worstDev = d end
            end
        end
        if (frameNo + 1) % N == 0 then memo[p] = snapshot(m, frameNo, snap) else memo[p] = nil end
    else
        memo[p] = nil
    end
end

-- heat(p, carId): the cabin's air on his squares
local function heat(p, carId, g)
    local sq = p:getCurrentSquare()
    if sq and sq:isInARoom() then return end           -- a room: vanilla's indoor rule and the stove's own source
    local amb = getClimateManager():getTemperature()
    local stove = nil
    if stoveFn and carId ~= nil then
        local ok, lit, fuel, wx, wy = pcall(stoveFn, carId)
        if ok and lit and wx then
            local dx, dy = p:getX() - wx, p:getY() - wy
            stove = { lit = true, fuel = fuel or 0, dist = math.sqrt(dx * dx + dy * dy) }
        end
    end
    local cabC = Sh.cabinTemp(amb, stove)
    local temp = RR.Cab.heatSourceTemp(cabC, amb)
    local set = Sh.pins
    local n = RR.HeatPin.tilesOf(p, set.W)
    if n > 0 then set:want(p, temp, n) end
    local s = Sh.stats
    s.heatWants, s.lastCabinC, s.lastSrc, s.lastStove = s.heatWants + 1, cabC, temp, stove
end

local function roomOf(p) local sq = p:getCurrentSquare(); return sq ~= nil and sq:isInARoom() end
local function inRoom(p)
    local ok, r = pcall(roomOf, p)
    return ok and r == true
end
Sh._inRoom = inRoom

local list = {}
function Sh.frame()
    frameNo = frameNo + 1
    Sh.stats.frames = frameNo
    local set = Sh.pins
    set:beginFrame()
    if Sh.enabled and playersFn and whereFn then
        local okN, n = pcall(playersFn, list)
        if okN then
            for i = 1, n or 0 do
                local p = list[i]
                list[i] = nil
                local g, u, w, carId
                local ov = Sh.override and Sh.override(p)
                if ov then
                    u, w = 0, 0
                else
                    local ok
                    ok, g, u, w, carId = pcall(whereFn, p)
                    if not ok then g = nil end
                end
                local Int = RR.CarInterior
                local dry = ov or (g ~= nil and Int.sheltered(g, u, w))
                local cabin = ov or (g ~= nil and Int.inCabin(g, u, w))
                -- in a room vanilla already takes the room's step (the same one we would write), so the
                -- correction is skipped there for cost; the snapshot goes with it (it would be stale on
                -- leaving the room, and a stale snapshot is never rewound to anyway)
                if dry and Sh.DRY and Sh.bodyHere() and not inRoom(p) then
                    wetness(p)
                else
                    memo[p] = nil
                end
                if cabin and Sh.WARM then pcall(heat, p, carId, g) end
            end
        end
    end
    set:endFrame()
end

function Sh.clear()
    Sh.pins:clear()
    for k in pairs(memo) do memo[k] = nil end
end

function Sh.reportLines(out)
    local s = Sh.stats
    local bw, bp, bs = Sh.bound()
    out[#out + 1] = string.format("[Railroader] caboose shelter (phase 7): enabled=%s DRY=%s WARM=%s  bound where=%s players=%s stove=%s"
        .. "  body computed here=%s  raining=%s", tostring(Sh.enabled), tostring(Sh.DRY), tostring(Sh.WARM),
        tostring(bw), tostring(bp), tostring(bs), tostring(Sh.bodyHere()), tostring(pcall(raining) and raining()))
    out[#out + 1] = string.format("  wetness: %d room steps in place of the street's; read fail %d write fail %d",
        s.corrections, s.readFail, s.writeFail)
    out[#out + 1] = string.format("  port vs the engine (no rain, every %d frames): %d checks, last %s, worst %.5f"
        .. "  (wetness units 0..100; anything over ~0.01 means the port has drifted from vanilla)",
        Sh.VERIFY_EVERY or 0, s.verified, s.lastDev and string.format("%.5f", s.lastDev) or "-", s.worstDev)
    out[#out + 1] = string.format("  heat: %d wants; last cabin air %s C, source %s, stove %s",
        s.heatWants, s.lastCabinC and string.format("%.1f", s.lastCabinC) or "-", tostring(s.lastSrc),
        s.lastStove and string.format("lit, fuel %d, %.1f tiles", s.lastStove.fuel or 0, s.lastStove.dist or 0) or "cold / none")
    out[#out + 1] = "  " .. Sh.pins:line()
    return out
end

function Sh.report()
    local out = Sh.reportLines({})
    for _, l in ipairs(out) do print(l) end
    -- the character's own numbers, read off the engine (singleplayer / host)
    local p = getPlayer and getPlayer()
    if p then
        pcall(function()
            local cm = getClimateManager()
            print(string.format("  you: wetness %.2f  air for you %.1f C (with heat sources)  outside %.1f C  wind chill %.1f C"
                .. "  in a room=%s", p:getStats():get(CharacterStat.WETNESS), cm:getAirTemperatureForCharacter(p),
                cm:getTemperature(), Temperature.getWindChillAmountForPlayer(p),
                tostring(p:getCurrentSquare() and p:getCurrentSquare():isInARoom())))
        end)
    end
end

return Sh
