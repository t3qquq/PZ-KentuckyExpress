--***********************************************************************
-- Railroader / RR_Wetness  -- vanilla's clothing-wetness step, ported line for line (Task 3.F phase 7)
--
-- PURE LUA, NO ENGINE DEPENDENCIES -- unit-tested in a bare interpreter (tests/run_tests.lua). The
-- adapter that reads a live character into the model below and writes the result back is
-- shared/Railroader/RR_Shelter.lua.
--
-- WHY A PORT, AND NOT A CORRECTION LIKE RR_CabLoad's. A moving caboose is no vanilla room, so
-- BodyDamage.UpdateWetness (:715) finds its riders "outside" and, in the rain, calls
-- ClothingWetness.updateWetness(rain, 0) where a room would have called updateWetness(0, dryRate).
-- That function is NOT linear in its two arguments -- layers, holes, water resistance, sweat read off
-- the thermoregulator's nodes, soaking through to the skin -- so no delta added afterwards turns one
-- call into the other. And ClothingWetness is not in LuaManager.Exposer (decompile AND live jar), so
-- the call itself cannot be made from Lua (defect (BE)'s door). Everything it READS is exposed. So:
-- the adapter puts back the state as it stood before the engine's step (its own snapshot from the end
-- of the previous frame), and runs THIS -- the same step with the room's arguments -- in its place.
--
-- WHAT IS PORTED (ClothingWetness.updateWetness, ClothingWetness.java:59-305, and the stat merge that
-- follows it in BodyDamage.UpdateWetness :781-799):
--   * the per-item pass: a worn Clothing with NO blood-clothing type is set to 0 by
--     Clothing.updateWetness(true) (:487-490); BREAK_WHEN_WET is not ported (it destroys an item at
--     100 % -- a fact our step never changes, the engine already applied it this frame); flushWetness
--     is a one-shot no-op after its first call and is skipped;
--   * loop 1 (:98-206): sweat or skin heat per body part, through the layers from the inside out;
--   * loop 2 (:208-302): the outer wetting or drying, from the outside in, and the skin under it;
--   * the merge: every body part and the WETNESS stat set to avg + (stat - avg) * 0.1.
-- The model is a plain table (see newModel); Java's float arithmetic is reproduced in doubles, so the
-- port and the engine agree to rounding, not bit for bit. RR_Shelter's report() measures that.
--
-- dryRate(T) is the room's own dec (BodyDamage.UpdateWetness :764-775), T the character's air
-- temperature with heat sources (getAirTemperatureForCharacter, no wind chill).
--***********************************************************************

RR = RR or {}
local Wet = {}
RR.Wetness = Wet

Wet.MERGE = 0.1        -- BodyDamage.UpdateWetness: mergeFactor

local function clamp(x, lo, hi)
    if x < lo then return lo elseif x > hi then return hi else return x end
end
local function setW(v) return clamp(v, 0, 100) end      -- BodyPart / Clothing setWetness clamp

-- dryRate(T) -> the `outerWetnessDec` a room hands ClothingWetness (no broken windshield here)
function Wet.dryRate(tempC)
    local v = 0.1
    local t = tempC or 0
    if t > 5 then v = v + (t - 5) / 10 end
    if v < 0 then v = 0 end
    return v
end

-- rainInc(intensity) -> the `outerWetnessInc` vanilla hands it outside in the rain
function Wet.rainInc(intensity)
    local v = intensity or 0
    if v < 0.1 then v = 0 end
    return v
end

--------------------------------------------------------------------------
-- The model (built by the adapter, mutated here):
--   m.preItems  -- every worn Clothing in ITEM-VISUAL order: { wet=, blood=bool } (the per-item pass)
--   m.parts     -- one entry per body part the engine walks, in index order:
--                  { body = <index into m.body>, list = { item, ... } in clothingList order,
--                    sec = node:getSecondaryDelta(), dist = node:getDistToCore(),
--                    skin = node:getSkinCelcius(), umbrella = BodyPartType.GetUmbrellaMod(part),
--                    holeOf = function(item) -> hole on THIS part (or item.holes[partIndex]) }
--   item        -- { wet=, resist=, clothing=bool, visual=bool, nparts=, holes = { [k] = h } } where
--                  k is the part's `key` (the adapter's choice, the same in parts and holes)
--   m.body      -- every body part's wetness, the full list (the merge averages all of them)
--   m.stat      -- the WETNESS stat
--   m.extTemp   -- thermoregulator:getExternalAirTemperature()
--   m.umbrella  -- an umbrella in either hand
--   m.baseInc / m.baseDec -- ZomboidGlobals.WetnessIncrease / Decrease * GameTime multiplier
--------------------------------------------------------------------------
local function hole(item, part)
    local h = item.holes and item.holes[part.key]
    return h or 0
end

-- step(m, inc, dec): ClothingWetness.updateWetness(inc, dec), ported
function Wet.step(m, inc, dec)
    inc, dec = inc or 0, dec or 0
    for _, it in ipairs(m.preItems or {}) do
        if not it.blood then it.wet = 0 end
    end
    local baseInc, baseDec = m.baseInc or 0, m.baseDec or 0
    local body = m.body
    local pp = {}
    -- loop 1 (:98-206)
    for k, part in ipairs(m.parts or {}) do
        local baseDelta = 0
        local persp = clamp(part.sec or 0, 0, 1)
        persp = persp * persp
        persp = persp * (0.2 + 0.8 * (1 - (part.dist or 0)))
        if persp > 0.1 then
            baseDelta = baseDelta + persp
        else
            local heat = ((part.skin or 0) - 20) / 22
            heat = heat * heat
            heat = heat - inc
            if heat < 0 then heat = 0 end
            baseDelta = baseDelta - heat
            if inc > 0 then baseDelta = 0 end
        end
        pp[k] = baseDelta > 0 and 1 or 0
        if baseDelta ~= 0 then
            if baseDelta > 0 then baseDelta = baseDelta * baseInc else baseDelta = baseDelta * baseDec end
            body[part.body] = setW(body[part.body] + baseDelta)
            local bw = body[part.body]
            if not ((baseDelta > 0 and bw < 25) or (baseDelta < 0 and bw > 50)) then
                if baseDelta > 0 then
                    local ext = clamp((m.extTemp or 0) + 10, 0, 20) / 20
                    baseDelta = baseDelta * (0.4 + 0.6 * ext)
                end
                local holeBefore, soak, dryBefore = false, false, false
                local list = part.list or {}
                local j = #list
                local found, incMod = nil, 1
                while true do
                    if j < 1 then break end
                    if baseDelta > 0 then pp[k] = pp[k] + 1 end
                    local it = list[j]
                    if it.clothing then
                        incMod = 1
                        if not it.visual then found = it; break end
                        if hole(it, part) > 0 then
                            holeBefore = true
                        elseif baseDelta > 0 and it.wet >= 100 then
                            soak = true
                        else
                            if not (baseDelta < 0 and it.wet <= 0) then
                                local skipPart = false
                                if baseDelta > 0 and (it.resist or 0) > 0 then
                                    incMod = math.max(0, 1 - it.resist)
                                    if incMod <= 0 then pp[k] = pp[k] - 1; skipPart = true end
                                end
                                if not skipPart then found = it end
                                break
                            end
                            dryBefore = true
                        end
                    end
                    j = j - 1
                end
                if found then
                    local delta = baseDelta
                    if baseDelta > 0 then delta = baseDelta * incMod end
                    if holeBefore or soak or dryBefore then delta = delta / 2 end
                    found.wet = setW(found.wet + delta)
                end
            end
        end
    end
    -- loop 2 (:208-302)
    for k, part in ipairs(m.parts or {}) do
        local maxW = 100
        if m.umbrella then maxW = 100 * (part.umbrella or 1) end
        local bdx = 0
        if inc > 0 then bdx = inc * baseInc else bdx = bdx - dec * baseDec end
        local holeAbove, soak, dryBefore = false, false, false
        local div = 2
        local list = part.list or {}
        local n = #list
        for j = 1, n do
            local partCount = 1 + n - (j - 1)
            local incMod = 1
            local it = list[j]
            local skip, stop = false, false
            if it.clothing then
                if it.visual then
                    if hole(it, part) > 0 then holeAbove = true; skip = true
                    elseif bdx > 0 and it.wet >= 100 then soak = true; skip = true
                    elseif bdx < 0 and it.wet <= 0 then dryBefore = true; skip = true
                    elseif bdx > 0 and (it.resist or 0) > 0 then
                        incMod = math.max(0, 1 - it.resist)
                        if incMod <= 0 then stop = true end
                    end
                end
                if stop then break end
                if not skip then
                    local d = bdx
                    if bdx > 0 then d = bdx * incMod end
                    d = d / (it.nparts or 1)
                    if holeAbove or soak or dryBefore then d = d / div end
                    if (bdx < 0 and partCount > pp[k]) or (bdx > 0 and it.wet <= maxW) then
                        it.wet = setW(it.wet + d)
                    end
                    if bdx > 0 then break end
                    if dryBefore then div = div * 2 end
                end
            end
        end
        local b = part.body
        if n > 0 then
            local bottom = list[n]
            if bottom.clothing then
                if bdx > 0 and pp[k] == 0 and bottom.wet >= 50 and body[b] <= maxW then
                    body[b] = setW(body[b] + bdx / 2)
                end
                if bdx < 0 and pp[k] == 0 and bottom.wet <= 50 then
                    body[b] = setW(body[b] + bdx / 2)
                end
            end
        elseif (bdx < 0 and pp[k] == 0) or body[b] <= maxW then
            body[b] = setW(body[b] + bdx)
        end
    end
    return m
end

-- merge(m): BodyDamage.UpdateWetness :781-799 -- every body part and the stat to one value
function Wet.merge(m)
    local body = m.body or {}
    local n = #body
    local avg = 0
    if n > 0 then
        for i = 1, n do avg = avg + body[i] end
        avg = avg / n
    end
    local target = avg + ((m.stat or 0) - avg) * Wet.MERGE
    for i = 1, n do body[i] = setW(target) end
    m.stat = target
    return target
end

return Wet
