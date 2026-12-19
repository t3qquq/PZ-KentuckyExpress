--[[
    Fletcher: the red reticle on a target (true projectiles). Vanilla's reticle turns red over a
    target in range, but with projectiles on the bow's vanilla range is tiny (shared/Fletcher/Gear.lua)
    so it never does. B42's aim marker is a ring on the ground at the target's feet with a line up to
    the cursor; this draws vanilla's red ring (targetReticle03) over it, flat on the ground at the feet
    of the zombie the arrow would go for (F.cursorTarget, the same pick the shot uses) while the player
    aims a bow at it within range. Drawn from OnPreUIDraw with UIManager.DrawTexture: NOT a UI element
    (a full-screen ISUIElement, even with setConsumeMouseEvents(false), counts as the mouse being over
    the UI, and right-click aiming stopped working). Its size is the shot's real spread at the
    target's distance (F.aimMarkTiles), shrinking as the aim settles (F.AIM_STEADY below).
]]

require "Fletcher/Core"
local F = Fletcher

F.AIM_MARK = {
    texture = "media/ui/Reticle/targetReticle03.png",   -- vanilla's red "on target" ring
    tiles = 0.55,                      -- smallest ring width, in tile widths (flattened 2:1 like the ground)
    maxTiles = 3.0,                    -- largest
    sigmas = 1.5,                      -- the ring's radius: this many sigmas of the shot's spread at
                                       -- the target's distance (most arrows land inside it)
    color = { 1.0, 1.0, 1.0, 0.95 },
}

-- Steady aim: a shot loosed the moment the bow is drawn is a snap shot (wider); held on target, the
-- aim settles to steady (tighter) over the settle time, quicker with Archery. Moving doesn't settle
-- (it loses ground). Holding too long brings the shake (Bow.lua FletcherBowTired, x1.3 in shotSpread).
-- The ring above shrinks with it, so the player sees when a shot is good.
F.AIM_STEADY = {
    snap = 1.3,              -- spread x this at the moment of drawing (about the old accuracy)
    steady = 0.85,           -- ... easing to this once settled
    seconds = { 1.6, -0.1 }, -- settle time at Archery 0, per level (0.6 s at 10)
}
F.aimHeld = F.aimHeld or {}      -- local player num -> seconds of settling

--- Spread multiplier for how settled the shooter's aim is (1 for anyone not tracked: other
--- players, tests, the server). F.AIM_STEADY_OVERRIDE (tests) forces it.
function F.aimSteadiness(shooter)
    if F.AIM_STEADY_OVERRIDE then return F.AIM_STEADY_OVERRIDE end
    if not (shooter and shooter.isLocalPlayer and shooter:isLocalPlayer()) then return 1 end
    local held = F.aimHeld[shooter:getPlayerNum()]
    if not held then return 1 end
    local S = F.AIM_STEADY
    local secs = math.max(0.2, S.seconds[1] + S.seconds[2] * F.level(shooter))
    local t = math.min(1, held / secs)
    t = 1 - (1 - t) * (1 - t)                    -- (eases in: most of the settling early)
    return S.snap + (S.steady - S.snap) * t
end

--- Track each local player's settling: a loaded bow or crossbow held aimed, standing
function F.updateAimSteady(dt)
    for pn = 0, getNumActivePlayers() - 1 do
        local p = getSpecificPlayer(pn)
        local bow = p and p:getPrimaryHandItem()
        if p and bow and F.bowDef(bow) and p:isAiming() and bow:isRoundChambered() then
            local held = F.aimHeld[pn] or 0
            if p:isPlayerMoving() then held = math.max(0, held - dt * 2) else held = held + dt end
            F.aimHeld[pn] = held
        else
            F.aimHeld[pn] = nil
        end
    end
end

--- Once a tick while a bow is in hand (shared/Fletcher/Tick.lua)
function F.aimSteadyTick(now)
    local dt = F.lastSteady and math.min(0.1, (now - F.lastSteady) / 1000) or 0
    F.lastSteady = now
    if isGamePaused() then return end
    pcall(F.updateAimSteady, dt)
end

--- The ring's width in tiles for the shot the player would loose now at target t
function F.aimMarkTiles(player, t)
    local bow = player:getPrimaryHandItem()
    local def = bow and F.bowDef(bow)
    if not def then return F.AIM_MARK.tiles end
    local arrow = bow:getModData().fl_nocked or F.bowArrow(bow)
    local sigma = F.shotSpread(player, F.shotStats(def, F.level(player), arrow, bow, bow:getModData().fl_nockedFletch, player))
    local tx, ty = F.targetXY(t)
    local d = IsoUtils.DistanceTo(tx, ty, player:getX(), player:getY())
    local r = d * math.tan(math.rad(sigma * F.AIM_MARK.sigmas))
    return math.max(F.AIM_MARK.tiles, math.min(F.AIM_MARK.maxTiles, r * 2))
end

--- Is the local player aiming a bow at a zombie the arrow would go for? (target, or nil). Worked out once
--- per drawn frame (the reticle and the mark both ask: F.uiFrame, shared/Fletcher/Tick.lua), and at most every
--- F.AIM_PICK_MS: the pick reads the squares under the cursor (Projectile.lua F.cursorTarget), and a reticle that
--- follows a zombie 30 times a second looks the same as one that does every frame. The shot itself picks afresh.
F.AIM_PICK_MS = 33
function F.aimMarkTarget(player)
    local c = F.aimTargetCache
    if c and c.frame == F.uiFrame and c.player == player and F.uiFrame then return c.t end
    local now = getTimestampMs()
    if c and c.player == player and c.at and now - c.at < F.AIM_PICK_MS and not isGamePaused() then
        c.frame = F.uiFrame
        if F.aimPick and F.aimPick.player == player then F.aimPick.frame = F.uiFrame end   -- (Lob.lua reads it by frame)
        return c.t
    end
    local t = F.aimMarkTargetNow(player)
    F.aimTargetCache = { frame = F.uiFrame, player = player, t = t, at = now }
    return t
end

function F.aimMarkTargetNow(player)
    if not (player and player:isAiming() and F.projectileMode and F.projectileMode() and F.cursorTarget) then return nil end
    local bow = player:getPrimaryHandItem()
    local def = bow and F.bowDef(bow)
    if not def then return nil end
    -- (at the shot's reach, kept for this frame: the trajectory guide's shot uses the same pick, Lob.lua; shown
    -- only within the bow's range, below)
    local t, th = F.cursorTarget(player, def.range * F.PROJ.maxRangeMul)
    F.aimPick = { frame = F.uiFrame, player = player, t = t, h = th }
    if not t and player:getJoypadBind() ~= -1 and not F.aimScreenPoint(player)
        and not (F.viewpointView and F.viewpointView(player)) then
        -- a controller without precise aim: what the shot's screen line meets (Projectile.lua), at most every
        -- F.PAD_RING.pickMs (it scans the zombies along the line)
        local c, now = F.padPickCache, getTimestampMs()
        if c and c.player == player and now - c.t < F.PAD_RING.pickMs then
            t = c.target
        else
            t = F.padIsoTarget(player, def.range)
            F.padPickCache = { player = player, t = now, target = t }
        end
    end
    if t then
        local tx, ty = F.targetXY(t)
        if IsoUtils.DistanceTo(tx, ty, player:getX(), player:getY()) <= def.range then return t end
    end
    return nil
end

-- A controller's reticle (the iso view). The game's aiming ring (zombie.input.AimingReticle) isn't reachable from
-- Lua and its own reticle never turns red for a bow, so Fletcher draws the reticle for controllers too, at its own
-- ring, moved by the game's own rules (AimingReticle.update -> AimingMode.lerpAiming, B42.21), so it behaves exactly
-- like a gun's (owner, 2026-10-16: "behave almost exactly the same"). Each frame, per the player's AimingMode:
--   - aiming without the aim key held: just ahead of the character (snapAimInFrontOfPlayer: a tile out along its
--     ANIMATED facing, at 0.468 of a floor for a firearm, 0.57 otherwise);
--   - modes fixed at a minimum distance (RANGED, RANGED_TARGET_FOUND: minDistanceAmount 0.05): along the stick from
--     the screen's centre, centre x (1 + 2 x direction x 0.05 / zoom) (aimFixedDistance); stick centred: the centre;
--   - precise (RANGED_PRECISE*): glides toward where the stick puts it (F.padStickPoint) by the mode's rate x the
--     game's time multiplier (out / in: away from / toward the centre), and jumps there when both axes cross.
-- The shot aims at that same point / along that line (Projectile.lua F.aimScreenPoint, F.padScreenRay).
F.PAD_RING = {
    -- AimingMode (B42.21): fixedAtMinDistance, minDistanceAmount, lerpRateOutwards, lerpRateInwards
    modes = {
        RANGED = { fixed = true, min = 0.05 }, RANGED_TARGET_FOUND = { fixed = true, min = 0.05 },
        RANGED_PRECISE = { fixed = false, min = 0, rates = { 0.065, 0.095 } },
        RANGED_PRECISE_TARGET_FOUND = { fixed = false, min = 0, rates = { 0.03, 0.085 } },
    },
    snapH = { firearm = 0.468, other = 0.57 },
    freshMs = 250,            -- the ring is used by the shot this long after it was last drawn
    pickMs = 100,             -- the target marker's pick, at most this often
}
F.padRing = F.padRing or {}

local function sign(v) return v > 0 and 1 or (v < 0 and -1 or 0) end

--- Move a local controller player's ring one frame and return it (screen px), or nil (not aiming with a pad)
function F.padRingUpdate(player)
    local pn = player:getPlayerNum()
    if player:getJoypadBind() == -1 or not player:isAiming() then F.padRing[pn] = nil; return nil end
    local ok, mode = pcall(function() return tostring(player:getAimingMode()) end)
    local M = ok and F.PAD_RING.modes[mode] or F.PAD_RING.modes.RANGED
    local zoom = getCore():getZoom(pn)
    local L, T = getPlayerScreenLeft(pn), getPlayerScreenTop(pn)
    local cx = L + getPlayerScreenWidth(pn) / 2
    local cy = T + getPlayerScreenHeight(pn) / 2 - player:getScreenChestHeight()
    local tx, ty = F.padStickPoint(player)
    local okK, aimKey = pcall(function() return player:isAimKeyDown() end)
    local r = F.padRing[pn]
    local x, y
    if not (okK and aimKey) or (M.fixed and M.min == -1) then
        -- in front of the character (snapAimInFrontOfPlayer)
        local f = player:getAnimForwardDirection(Vector2.new())
        local okF, fire = pcall(function() return player:isAimingFirearmEquipped() end)
        local h = (okF and fire) and F.PAD_RING.snapH.firearm or F.PAD_RING.snapH.other
        local wx, wy = player:getX() + f:getX(), player:getY() + f:getY()
        x, y = isoToScreenX(pn, wx, wy, player:getZ() + h), isoToScreenY(pn, wx, wy, player:getZ() + h)
    elseif M.fixed then
        -- a fixed short way from the centre, the way the stick points (aimFixedDistance)
        local dx, dy = tx - cx, ty - cy
        if math.abs(dx) < 1e-4 and math.abs(dy) < 1e-4 then
            x, y = tx, ty
        else
            local len = math.sqrt(dx * dx + dy * dy)
            x = L + (cx - L) * (1 + 2 * (dx / len) * M.min / zoom)
            y = T + (cy - T) * (1 + 2 * (dy / len) * M.min / zoom)
        end
    else
        -- precise: glide toward the stick point (lerpAiming)
        if not r or (math.abs(r.x - tx) < 1e-3 and math.abs(r.y - ty) < 1e-3) then
            x, y = tx, ty
        else
            local d1x, d1y, d2x, d2y = r.x - cx, r.y - cy, tx - cx, ty - cy
            if sign(d1x) ~= sign(d2x) and sign(d1y) ~= sign(d2y) then
                x, y = tx, ty
            else
                local outward = d2x * d2x + d2y * d2y > d1x * d1x + d1y * d1y
                local k = math.max(0, math.min(1, (outward and M.rates[1] or M.rates[2]) * getGameTime():getMultiplier()))
                x, y = r.x + (tx - r.x) * k, r.y + (ty - r.y) * k
            end
        end
    end
    r = r or {}
    r.x, r.y, r.t = x, y, getTimestampMs()
    F.padRing[pn] = r
    return x, y
end

--- The ring of a local controller player drawn in the last moment (screen px), or nil
function F.padRingPoint(player)
    local r = player and player.getPlayerNum and F.padRing[player:getPlayerNum()]
    if r and getTimestampMs() - r.t <= F.PAD_RING.freshMs then return r.x, r.y end
    return nil
end

-- The vanilla firearm reticle, for bows and crossbows. Vanilla's own (IsoReticle, drawn by Java, not
-- reachable from Lua) is fed by vanilla's hit maths, which never sees a target for a bow (its range
-- is cut to stop vanilla hits), so it stays white with meaningless brackets. While a local player aims
-- a bow with the mouse, vanilla's is hidden (Core:setDisplayCursor(false), restored the moment that
-- stops) and this draws the same thing (IsoReticle.render, B42.21) from the player's own reticle
-- options, fed by Fletcher's aim: the brackets close in as the hit chance on what's under the cursor
-- rises (spread, distance, steady aim, moodles), the aim circle shades from bad to good colour, and
-- the valid-target marker shows on a target the arrow would go for. Controllers too, at Fletcher's own ring
-- (F.padRingUpdate above).
F.AIM_RETICLE = {
    enabled = true,
    groundRing = false,       -- the ring at the target's feet (F.AIM_MARK above); vanilla guns have none
    lerp = 0.1,               -- vanilla: the brackets move this share of the way each frame
    minOffset = 5,            -- px (vanilla)
    size = 16,                -- px, every piece (vanilla: a 256 px texture / 16)
}
F.reticleTex = F.reticleTex or {}
local function rtex(name)
    local t = F.reticleTex[name]
    if t == nil then t = getTexture("media/ui/Reticle/" .. name .. ".png") or false; F.reticleTex[name] = t end
    return t or nil
end

-- erf (Abramowitz-Stegun 7.1.26)
local function erf(x)
    local s = x < 0 and -1 or 1
    x = math.abs(x)
    local t = 1 / (1 + 0.3275911 * x)
    local y = 1 - (((((1.061405429 * t - 1.453152027) * t) + 1.421413741) * t - 0.284496736) * t + 0.254829592) * t * math.exp(-x * x)
    return s * y
end

--- The bow's shot stats for the reticle, rebuilt only when the bow, its arrow, fletching or the skill
--- level changes (F.shotStats builds a table: not every frame)
local statsCache = {}
local function reticleStats(player, bow, def)
    local md = bow:getModData()
    local arrow = md.fl_nocked or F.bowArrow(bow)
    local fl, lvl, tk = md.fl_nockedFletch, F.level(player), F.techKey and F.techKey(player) or 0
    local c = statsCache[player]
    if not (c and c.bow == bow and c.arrow == arrow and c.fl == fl and c.lvl == lvl and c.tk == tk) then
        c = { bow = bow, arrow = arrow, fl = fl, lvl = lvl, tk = tk, stats = F.shotStats(def, lvl, arrow, bow, fl, player) }
        statsCache[player] = c
    end
    return c.stats
end

--- Percent chance the shot loosed now lands on a body-sized target d tiles away (sideways)
function F.reticleChance(player, d)
    local bow = player:getPrimaryHandItem()
    local def = bow and F.bowDef(bow)
    if not def then return 0 end
    local sigma = F.shotSpread(player, reticleStats(player, bow, def))
    sigma = sigma * (1 + math.max(0, d - def.range) / def.range * F.PROJ.longSpread)   -- (as newProjectile)
    local sd = math.max(1e-4, d * math.tan(math.rad(sigma)))
    return 100 * erf(F.PROJ.radius / (sd * math.sqrt(2)))
end

local function showVanilla()      -- (F.hidVanilla, not a local: a reload mustn't lose it)
    if F.hidVanilla then pcall(function() getCore():setDisplayCursor(true) end); F.hidVanilla = false end
end

function F.drawReticle()
    local R = F.AIM_RETICLE
    local player = getPlayer()
    local bow = player and player:getPrimaryHandItem()
    local on = R.enabled and player and not player:isDead() and player:isAiming() and bow and F.bowDef(bow)
        and F.projectileMode and F.projectileMode() and not isGamePaused()
        and not (player:getJoypadBind() ~= -1 and F.viewpointView and F.viewpointView(player))   -- (ViewPoint's own)
    if not on then showVanilla(); F.reticleOffset = nil; if player then F.padRingUpdate(player) end; return end
    local core = getCore()
    if not F.hidVanilla then
        if not core:isDisplayCursor() then return end     -- (something else hid it: leave it alone)
        core:setDisplayCursor(false); F.hidVanilla = true
    end
    local def = F.bowDef(bow)
    local mx, my
    if player:getJoypadBind() ~= -1 then mx, my = F.padRingUpdate(player) end
    if not mx then mx, my = getMouseX(), getMouseY() end
    local target = F.aimMarkTarget(player)
    local d
    if target then
        local tx, ty = F.targetXY(target)
        d = IsoUtils.DistanceTo(tx, ty, player:getX(), player:getY())
    elseif F.aimWindow and select(2, F.aimWindow(player, def.range * F.PROJ.maxRangeMul)) then
        -- an upper-floor window under the cursor (Projectile.lua F.windowAt): the shot goes for it; shown on target
        local _, wx, wy = F.aimWindow(player, def.range * F.PROJ.maxRangeMul)
        d = IsoUtils.DistanceTo(wx, wy, player:getX(), player:getY())
        target = not (F.wantLob and F.wantLob(player)) and true or nil     -- (a lob goes for the ground instead)
    else
        local ax, ay = F.aimPoint(player, def.range * F.PROJ.maxRangeMul)
        d = IsoUtils.DistanceTo(ax, ay, player:getX(), player:getY())
    end
    local chance = math.max(0, math.min(100, F.reticleChance(player, math.max(1, d))))
    F.reticleLast = { chance = chance, target = target ~= nil, d = d }
    -- brackets: vanilla's offset (mode 0: from the chance; mode 1: from the aim penalty, here how
    -- unsettled the aim still is)
    local maxOff = getCore():getScreenWidth() * core:getOptionMaxCrosshairOffset() / 100
    local k
    if core:getOptionReticleMode() == 1 then
        local S = F.AIM_STEADY
        k = math.max(0, math.min(1, (F.aimSteadiness(player) - S.steady) / math.max(1e-6, S.snap - S.steady)))
    else
        k = 1 - chance / 100
    end
    local want = R.minOffset + (maxOff - R.minOffset) * k
    F.reticleOffset = F.reticleOffset and (F.reticleOffset + (want - F.reticleOffset) * R.lerp) or want
    local off = math.floor(F.reticleOffset)
    local size = R.size * (core:getOptionReticleCameraZoom() and (1 / core:getZoom(player:getPlayerNum())) or 1)
    local x, y = mx - size / 2, my - size / 2
    F.reticleXY = F.reticleXY or {}
    F.reticleXY[1], F.reticleXY[2], F.reticleXY[3] = mx, my, size      -- (the advanced lob's meter sits by it: Lob.lua)
    local rr = getRenderer()
    local function draw(tex, px, py, r, g, b)
        if tex then rr:render(tex, px, py, size, size, r, g, b, 1, nil) end
    end
    local xh = core:getOptionCrosshairTextureIndex()
    draw(rtex("crosshair" .. xh .. "0"), x - off, y, 1, 1, 1)
    draw(rtex("crosshair" .. xh .. "2"), x + off, y, 1, 1, 1)
    draw(rtex("crosshair" .. xh .. "1"), x, y - off, 1, 1, 1)
    draw(rtex("crosshair" .. xh .. "3"), x, y + off, 1, 1, 1)
    if core:getOptionShowAimTexture() then
        local r, g, b = 0.5, 0.5, 0.5
        if target then
            local t = chance < 70 and chance / 140 or 0.5 + (chance - 70) / 30 * 0.5
            local bad, good = core:getBadHighlitedColor(), core:getGoodHighlitedColor()
            r = bad:getR() + (good:getR() - bad:getR()) * t
            g = bad:getG() + (good:getG() - bad:getG()) * t
            b = bad:getB() + (good:getB() - bad:getB()) * t
        end
        draw(rtex(string.format("aimCircle%02d", core:getOptionAimTextureIndex())), x, y, r, g, b)
    end
    local tc = core:getTargetColor()
    if target and core:getOptionShowValidTargetReticleTexture() then
        draw(rtex(string.format("targetReticle%02d", core:getOptionValidTargetReticleTextureIndex())), x, y, tc:getR(), tc:getG(), tc:getB())
    end
    if core:getOptionShowReticleTexture() then
        local r, g, b = 1, 1, 1
        if target then r, g, b = tc:getR(), tc:getG(), tc:getB() end
        draw(rtex(string.format("targetReticle%02d", core:getOptionReticleTextureIndex())), x, y, r, g, b)
    end
end

function F.drawAimMark()
    local player = getPlayer()
    pcall(F.drawReticle)
    if F.lobPowerUpdate then pcall(F.lobPowerUpdate, player) end   -- (an advanced lob's charge and meter, Lob.lua)
    if F.drawLobOverlays then pcall(F.drawLobOverlays, player) end -- (a lob's mark and where lobs came down, Lob.lua)
    if F.drawGuide then pcall(F.drawGuide) end          -- (the trajectory guide, Lob.lua: off unless chosen)
    local ok, t = pcall(F.aimMarkTarget, player)
    F.aimMarkOn = ok and t ~= nil
    if not F.aimMarkOn or not F.AIM_RETICLE.groundRing then return end
    -- (ViewPoint's 3D view: the ring is placed for the iso screen; the reticle alone shows the target)
    if F.viewpointView and F.viewpointView(player) then return end
    F.aimMarkTex = F.aimMarkTex or getTexture(F.AIM_MARK.texture)
    if not F.aimMarkTex then return end
    local tx, ty, tz = F.targetXY(t)
    local pn, z = player:getPlayerNum(), math.floor(tz)
    local fx, fy = isoToScreenX(pn, tx, ty, z), isoToScreenY(pn, tx, ty, z)
    local ok2, tiles = pcall(F.aimMarkTiles, player, t)
    local w = math.abs(isoToScreenX(pn, tx + 0.5, ty - 0.5, z) - fx) * 2 * (ok2 and tiles or F.AIM_MARK.tiles)
    local h = w / 2
    UIManager.DrawTexture(F.aimMarkTex, fx - w / 2, fy - h / 2, w, h, F.AIM_MARK.color[4])
end

-- (drawn from shared/Fletcher/Tick.lua's one OnPreUIDraw, while a bow is in hand)

--- A check (F.debugPadAim = true from the console): a small red square where F.aimScreenPoint puts a controller's
--- precise aim, to compare with the game's own aiming ring
function F.drawPadAimPoint()
    local P = getPlayer()
    if not P then return end
    local x, y = F.aimScreenPoint(P)          -- (not "P and ...": that keeps only its first value)
    if not (x and y) then return end
    getRenderer():renderRect(x - 4, y - 4, 8, 8, 1, 0.1, 0.1, 0.9)
end

return F
