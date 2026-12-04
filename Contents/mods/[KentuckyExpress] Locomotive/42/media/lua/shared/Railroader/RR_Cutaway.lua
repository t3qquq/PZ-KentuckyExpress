--***********************************************************************
-- Railroader / RR_Cutaway -- A STANDING CAR OR LOCOMOTIVE OPENS WHEN IT HIDES THE PLAYER.
--
-- PURE. No engine call anywhere in this file (hard rule 3); the adapter is
-- client/Railroader/RR_CutawayClient.lua. Owner, 2026-09-25: "when the character runs behind a
-- car, its walls and roof go (only the floor stays), as a vanilla building does; for the
-- locomotive, her carbody goes". A MOVING train is never cut (owner, the same day).
--
-- THE RULE IS VANILLA'S, IN OUR GEOMETRY. IsoCell.GetBuildingsInFrontOfCharacter
-- (IsoCell.java:3777-3797) finds what could hide a character by walking from his square
-- TOWARD THE CAMERA: (x+3, y+3) for every level up. That is the iso projection written as a
-- grid step -- a point h levels above the ground at (qx, qy) is drawn exactly where the
-- ground point (qx - 3h, qy - 3h) is. So a body whose top is H levels above the player's feet
-- covers the player iff its footprint meets the ray
--
--     P + k * (1, 1),   k in (0, 3H]
--
-- k > 0 is "the body is DEEPER than him", i.e. drawn in front of him; k = 3H is its roof
-- drawn over his feet. Vanilla tests the left and right halves of his square
-- (bRightOfSquare); we cast three parallel rays, his centre and +-BODY_R across the screen,
-- i.e. along (1, -1)/sqrt2 -- the direction that is horizontal on screen.
--
-- EXACT, NOT SAMPLED: each ray is a segment clipped against the unit's rectangle in the
-- unit's own frame (Liang-Barsky), so it holds at every heading, 45-degree nodes included,
-- and costs a few multiplies per unit.
--
-- HYSTERESIS: a unit opens on the bare rectangle and closes only when the rays miss the
-- rectangle grown by EXIT_PAD for EXIT_HOLD seconds. Without it a man walking along the
-- corner of a hull would make it flicker.
--***********************************************************************

RR = RR or {}
local Cut = {}
RR.Cutaway = Cut

Cut.C = {
    LEVEL_SHIFT = 3.0,    -- tiles along (1,1) per level up (IsoCell.java:3786)
    Z_TILES     = 2.44949,-- tiles of height in one level (RR_Body.Z_TILES_PER_LEVEL)
    BODY_R      = 0.35,   -- the three rays: his centre and this far either side across the screen
    EXIT_PAD    = 0.50,   -- tiles: the rectangle grows by this while open
    EXIT_HOLD   = 0.25,   -- s: clear for this long before it closes
    V_STAND     = 0.05,   -- m/s: slower than this is standing (a moving train is never cut)
    RANGE       = 40,     -- tiles: units further than this from him are not asked
    HIDDEN      = 0.005,  -- a hidden body: inside (0, 0.01] -- 0 destroys the model (S4)
    FADE_TIME   = 0.18,   -- s: a dissolve (rr_car.frag / rr_loco.frag dither)
    CAR_HEIGHT  = 4.5,    -- tiles: a car kind that declares no cutHeight
}

local SQ2 = 0.70710678

-- clip(u0, w0, du, dw, hl, hw) -> the entry t in [0,1] of the segment (u0,w0)+t(du,dw) into
-- the box |u| <= hl, |w| <= hw, or nil when it misses. Liang-Barsky.
local function clip(u0, w0, du, dw, hl, hw)
    local t0, t1 = 0, 1
    local p = { -du, du, -dw, dw }
    local q = { u0 + hl, hl - u0, w0 + hw, hw - w0 }
    for i = 1, 4 do
        local pi, qi = p[i], q[i]
        if pi == 0 then
            if qi < 0 then return nil end
        else
            local r = qi / pi
            if pi < 0 then
                if r > t1 then return nil end
                if r > t0 then t0 = r end
            else
                if r < t0 then return nil end
                if r < t1 then t1 = r end
            end
        end
    end
    return t0
end
Cut._clip = clip

-- occludes(pose, hl, hw, topLv, px, py, pz, pad, r) -> hit, k
--   pose   the unit's physical pose {x, y, dirX, dirY} (dir = along the body, unit length)
--   hl,hw  half length and half width of its hull, tiles
--   topLv  the height of its roof above the world, in LEVELS (pose.z + height / Z_TILES)
--   px..pz the player
--   pad    grows the rectangle (EXIT_PAD while open), default 0
--   r      the half-spread of the three rays, default C.BODY_R
--   k      how far along (1,1) the nearest ray entered, tiles -- for report()
function Cut.occludes(pose, hl, hw, topLv, px, py, pz, pad, r)
    if not (pose and pose.x and hl and hw and topLv) then return false end
    local C = Cut.C
    local H = topLv - (pz or 0)
    if H <= 0 then return false end
    local kMax = C.LEVEL_SHIFT * H
    pad = pad or 0
    r = r or C.BODY_R
    local L, W = hl + pad, hw + pad
    local fx, fy = pose.dirX or 1, pose.dirY or 0
    -- the ray direction (1,1) in the unit's frame
    local du = (fx + fy) * kMax
    local dw = (fy - fx) * kMax
    local best = nil
    for s = -1, 1 do
        local ox = px + s * r * SQ2 - pose.x
        local oy = py - s * r * SQ2 - pose.y
        local u0 = ox * fx + oy * fy
        local w0 = ox * fy - oy * fx
        -- A RAY THAT STARTS INSIDE THE RECTANGLE IS NOT A HIT (owner, in game 2026-09-25: a car
        -- opened when he stood right beside it). On a car lying along the screen's vertical (45 /
        -- 225 degrees) "across the screen" is ACROSS THE CAR, and the side rays -- offset BODY_R
        -- 0.35 -- start inside a hull the clamp holds him only 0.30 off: a man standing BESIDE it
        -- read as hidden BY it. A start inside means the hull is at his own depth, not in front
        -- of him. The man hugging the FAR flank that k == 0 used to keep open is kept by the bare
        -- rectangle instead: his ray enters it at once (k ~ 0.05), see the adapter's hitPad.
        if not (math.abs(u0) <= L and math.abs(w0) <= W) then
            local t = clip(u0, w0, du, dw, L, W)
            if t and (best == nil or t < best) then best = t end
        end
    end
    if best == nil then return false end
    return true, best * kMax
end

-- step(st, hitBare, hitPadded, dt) -> open. The Schmitt trigger, on a caller-owned state
-- table {open, clearFor}. A closed unit opens on the bare rectangle; an open one is kept by
-- the padded one and closes after EXIT_HOLD seconds of missing it.
function Cut.step(st, hitBare, hitPadded, dt)
    if not st.open then
        if hitBare then st.open = true; st.clearFor = 0 end
        return st.open == true
    end
    if hitPadded then
        st.clearFor = 0
    else
        st.clearFor = (st.clearFor or 0) + (dt or 0)
        if st.clearFor >= Cut.C.EXIT_HOLD then st.open = false; st.clearFor = 0 end
    end
    return st.open == true
end

-- standing(v, sv): both speeds we know under V_STAND (v the record's, sv the server's on a client)
function Cut.standing(v, sv)
    local lim = Cut.C.V_STAND
    if math.abs(tonumber(v) or 0) >= lim then return false end
    if sv ~= nil and math.abs(tonumber(sv) or 0) >= lim then return false end
    return true
end

-- fadeStep(a, target, dt): toward target at 1/FADE_TIME per second, never below HIDDEN
function Cut.fadeStep(a, target, dt)
    local C = Cut.C
    a = tonumber(a) or 1
    local rate = (C.FADE_TIME > 0) and ((dt or 0) / C.FADE_TIME) or 1
    if a < target then a = math.min(target, a + rate) else a = math.max(target, a - rate) end
    if a < C.HIDDEN then a = C.HIDDEN end
    return a
end

-- topLevels(z, heightTiles) -> the roof, in levels
function Cut.topLevels(z, heightTiles)
    return (tonumber(z) or 0) + (tonumber(heightTiles) or 0) / Cut.C.Z_TILES
end

print("[Railroader] RR_Cutaway.lua: loaded OK (standing cars and locomotives open when they hide the player)")

return Cut
