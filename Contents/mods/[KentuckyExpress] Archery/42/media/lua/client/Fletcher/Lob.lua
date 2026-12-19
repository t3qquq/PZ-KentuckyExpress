--[[
    Fletcher: lob shots and the trajectory guide (0.10.2, the iso view; single player's true projectiles).
      - Lob: hold the Lob Shot key (Mod Options > Fletcher, unbound by default: every letter key already has a vanilla
        binding) while you loose, and the arrow goes up and over what's in the way (a tall fence, a wall, a car) and
        comes down on the spot under the reticle (or on the zombie there). Controllers: hold the controller lob button
        while aiming a bow or crossbow (Mod Options: D-pad up by default, any D-pad direction, a stick click or off;
        F.padDir: the D-pad is free then; vanilla only opens its radials with it, of no use mid-aim; not aiming it
        does what it always did). The arc itself is F.lobArc (Projectile.lua): the
        lowest angle from 45 degrees whose dry flight comes down on the spot, at part draw.
      - Advanced lobs: Mod Options > Fletcher > Advanced lob shots (off by default). The power is the player's: it
        charges (0 to 1 over rampMs) while aiming with the Lob key held (a controller: its lob button held). The
        charge spans the spot's own range (Projectile.lua F.lobPowerRange): from a little short of reaching it to the
        steepest lob that lands there, so the bar reads short, flat lob, mortar at any distance. The arrow takes the
        steep arc at that power (F.lobPowerArc): more, higher and steeper, longer in the air; too little falls short.
        The power wobbles less as Archery rises (F.lobWobble), and damage follows it. A meter by the reticle shows
        the power, with a mark at the least that reaches the spot (F.drawLobMeter).
      - Mark and sweet zone (ViewPoint's first / third person view, advanced lobs): looking up to lob hides where it
        comes down, so the player marks the spot first. A quick tap of the Lob key marks the point under the
        crosshair (a ring there; a tap at the sky clears it); a controller taps its mark button (D-pad down by default) while aiming. Then, looking up and charging, the meter shows a green band: the power that lands on the mark at the
        camera's angle now, within F.LOB_MARK.tol (narrower with Archery). The band is the real arc's, not a roll:
        release inside it and it lands on the mark. Facing off the mark's bearing, the band shows red.
      - Impacts: where a lob came down stays marked for F.LOB_MARK.impactMs (green on a zombie), in either view.
      - Guide: Mod Options > Fletcher > Show trajectory guide (off by default). While aiming, a dashed line shows where
        the arrow would go if loosed now, without the shot's spread (the brackets show that): white a normal shot,
        blue through an upper-floor window (Projectile.lua F.windowAt), orange a lob. It ends where the arrow would
        stop: a red mark on a wall / the ground, green on a zombie. Worked out on F.GUIDE.ms ticks and only when the aim
        moves (plus every F.GUIDE.refreshMs for zombies on the move): one dry flight (F.dryFlight), drawn every frame.
]]

require "Fletcher/Core"
require "Fletcher/FireLightKeys"
require "ISUI/Gamepad/JoyPadSetup"
local F = Fletcher

F.padLobHeld = F.padLobHeld or {}    -- [player number] = true: a controller holds its lob button while aiming (a lob)
F.lobCharge = F.lobCharge or {}      -- [player number] = { t0 (charging since), seen (last drawn frame that saw it) }

F.LOB_MARK = {
    tapMs = 250,            -- a press of the Lob key shorter than this is a tap: mark (ViewPoint's view)
    ringR = 0.5,            -- tiles: the mark's ring
    maxRange = 60,          -- tiles: a crosshair point farther than this isn't marked
    tol = { 1.2, 0.45 },    -- tiles off the mark that still count as on it (the band), Archery 0 .. 10
    headingDeg = 4,         -- the camera's heading this far off the mark's bearing: the band shows red
    impactMs = 2500, impactR = 0.35, maxImpacts = 4,
    color = { 0.3, 1, 0.45 }, band = { 0.3, 1, 0.45, 0.5 }, off = { 1, 0.3, 0.25, 0.5 },
    impact = { 1, 0.85, 0.3 }, hit = { 0.3, 1, 0.45 },
    -- the heading cue (ViewPoint's view, a lob held, its spot off the screen: looking up): a faint track under the
    -- crosshair and a tick on it toward the spot's bearing, pxPerDeg from the middle, at the end (an arrow) past it
    cue = { below = 34, half = 110, pxPerDeg = 4, track = { 1, 1, 1, 0.22 }, tick = { 0.3, 1, 0.45, 0.85 }, on = 2 },
    -- the air target (ViewPoint's view, a lob held with a mark / spot): the direction to launch in, drawn in the sky.
    -- Advanced: the steep arc that lands on the mark at the charge now (it climbs as the charge does); its ring is
    -- the pitches and headings that still land within `tol`. Automatic: a hint at autoDeg (the power is picked for
    -- any pitch). far: tiles out along the direction it's drawn at (the camera sits off the archer: far enough
    -- that it doesn't matter)
    air = { far = 400, autoDeg = 55, cross = 7, minRingPx = 6,
            color = { 1, 1, 1, 0.8 }, on = { 0.3, 1, 0.45, 0.95 }, short = { 0.6, 0.6, 0.6, 0.6 },
            steep = { 1, 0.3, 0.25, 0.85 } },
}
-- The locked lob (ViewPoint's view, an advanced lob with a mark): let go of the Lob key / D-pad up after charging and
-- the power stays where it was, the air target with it; then there's `window` (ms, Archery 0 .. 10) to point at the
-- target and shoot. How quickly: the shot's spread x spread[1] within quickMs of the lock, rising to x spread[2] at
-- the end of the window (where the crosshair is on the target is the rest of it: the arrow leaves along the camera).
-- Past the window the lock lapses ("too slow"). A press shorter than minHoldMs doesn't lock.
F.LOB_LOCK = { window = { 2500, 4000 }, quickMs = 600, spread = { 0.6, 1.6 }, minHoldMs = 150,
               arc = { 1, 1, 1, 0.75 }, late = { 1, 0.35, 0.25, 0.9 }, gap = 5 }
F.lobLock = F.lobLock or {}          -- [player number] = { power, t (locked at), seen (last aiming), window }
F.lobMark = F.lobMark or {}          -- [player number] = { x, y, A (metres over the world) }: ViewPoint's view
F.lobSpot = F.lobSpot or {}          -- [player number] = the automatic lob's spot (ViewPoint's view), false: none
F.lobImpacts = F.lobImpacts or {}    -- { x, y, A, t, hit }: where lobs came down lately

F.LOB_METER = {
    w = 7, h = 56, gap = 8,              -- pixels: the bar, and its distance right of the reticle's right bracket
    back = { 0, 0, 0, 0.7 }, fill = { 1, 0.72, 0.2, 0.95 }, short = { 0.95, 0.3, 0.25, 0.95 },
    mark = { 1, 1, 1, 0.95 },
    lostMs = 250,                        -- not seen aiming for this long: the charge starts over
}

F.GUIDE = {
    ms = 100,               -- recomputed at most this often...
    refreshMs = 1000,       -- ... and at least this often while aiming (zombies move)
    memoMs = 1000,          -- what the dry flights looked up in the world (F.newDryMemo) is kept this long, while the
                            -- archer stays put: doors and windows change rarely, and a vehicle moving is seen next time
    moved = 2,              -- ... or when the aim point moved this many pixels
    dt = 1 / 10,            -- the dry flight's frames: what it could hit is gathered once a frame (steps: F.PROJ.dryStep)
    steps = 100,            -- at most (10 s)
    framesPerDraw = 3,      -- the guide's dry flight is flown this many of its frames per drawn frame (spread out:
                            -- a whole one at once cost 2-5 ms; meanwhile the last one stays on screen)
    dash = { 5, 5 },        -- screen pixels drawn, then skipped (0.10.2 polish: was 10 / 6, 2 px wide, 0.85: too loud)
    sub = 4,                -- lines per piece, along its arc
    ringR = 0.45,           -- tiles: the ring where it comes down (ViewPoint's view)
    width = 1,
    alpha = 0.65,
    colors = { aim = { 1, 1, 1 }, window = { 0.35, 0.8, 1 }, lob = { 1, 0.72, 0.2 } },
    stopColor = { 1, 0.25, 0.2 }, hitColor = { 0.3, 1, 0.35 },
}

--- Is this local player asking for a lob right now (the key held; a controller: lob shots switched on)?
function F.wantLob(player)
    if not (player and player:isLocalPlayer()) then return false end
    if F.lobLock[player:getPlayerNum()] and F.lobLocked(player) then return true end      -- (a locked lob: still one)
    if player:getJoypadBind() ~= -1 then return F.padLobHeld[player:getPlayerNum()] == true end
    local opt = F.modOptions and F.modOptions:getOption("lobShot")
    local key = opt and opt:getValue()
    return key ~= nil and key ~= 0 and isKeyDown(key) or false
end

--- Is this player aiming a Fletcher launcher (a bow or crossbow) right now? (the D-pad is the lob's then)
local function aimingLauncher(player)
    if not (player and player:isAiming()) then return false end
    local w = player:getPrimaryHandItem()
    return w ~= nil and F.bowDef ~= nil and F.bowDef(w) ~= nil
end

-- The controller's lob and mark buttons (Mod Options "padLob" / "padMark", FireLightKeys.lua): the combo box's
-- index -> the control. Defaults: D-pad up holds a lob, D-pad down marks. Players who use the D-pad while aiming
-- for something else (another mod's precision aim) move them or switch them off (Workshop comment, 0.12.1).
F.PAD_CONTROLS = { "up", "down", "left", "right", "lstick", "rstick", "off" }
F.PAD_DEFAULTS = { padLob = "up", padMark = "down" }

--- The control (an F.PAD_CONTROLS entry) the player picked for "padLob" or "padMark"
function F.padControl(id)
    local opt = F.modOptions and F.modOptions:getOption(id)
    local i = opt and opt:getValue()
    return (i and F.PAD_CONTROLS[i]) or F.PAD_DEFAULTS[id]
end

--- A controller's D-pad direction or stick click while aiming a Fletcher launcher (wrapping vanilla's
--- JoypadControllerData press / release handlers, which otherwise open its radials: of no use mid-aim). The lob
--- button held: a lob (F.wantLob; advanced lobs charge while it's held). The mark button tapped: mark the crosshair's
--- point (ViewPoint's view, advanced lobs; at the sky: clear). control: "up" / "down" / "left" / "right" / "lstick" /
--- "rstick". Returns true if it took the press (vanilla's then isn't run).
function F.padDir(joypadData, control, down)
    local pn = joypadData and joypadData.player
    if pn == nil or joypadData.focus ~= nil then return false end
    local player = getSpecificPlayer(pn)
    local lob, mark = F.padControl("padLob"), F.padControl("padMark")
    if control == lob and not down then
        local was = F.padLobHeld[pn]
        if was then F.lobLockCharge(player) end              -- (charged with a mark: locked)
        F.padLobHeld[pn] = nil
        return was == true
    end
    if not aimingLauncher(player) or getCell():getDrag(pn) then return false end
    if control == lob then
        if not F.padLobHeld[pn] then F.lobUnlock(player) end   -- (a new hold; the game repeats the press while held)
        F.padLobHeld[pn] = true
        return true
    end
    if control == mark and down then
        if F.viewpointView and F.viewpointView(player) then
            local m = F.lobCrosshairMark(player)
            F.lobMark[pn] = m
            player:setHaloNote(getText(m and "IGUI_Fletcher_LobMarkSet" or "IGUI_Fletcher_LobMarkCleared"), 120, 255, 140, 150)
        end
        return true                                   -- (aiming: the emote wheel is no use, mark or not)
    end
    return false
end

-- (every D-pad direction's press and release, and the stick clicks: whichever the player picked; F.padDir decides,
-- called by name, so reloads apply)
if JoypadControllerData and not JoypadControllerData.fl_lobWrapped then
    JoypadControllerData.fl_lobWrapped = true
    local function wrap(name, control, down)
        local orig = JoypadControllerData[name]
        if not orig then return end
        JoypadControllerData[name] = function(self, ...)
            local ok, took = pcall(F.padDir, self.joypad, control, down)
            if ok and took then return end
            return orig(self, ...)
        end
    end
    for _, d in ipairs({ "Up", "Down", "Left", "Right" }) do
        wrap("onPress" .. d, d:lower(), true)
        wrap("onRelease" .. d, d:lower(), false)
    end
    local function stick(button)
        if button == Joypad.LStickButton then return "lstick" end
        if button == Joypad.RStickButton then return "rstick" end
        return nil
    end
    local pressButton, releaseButton = JoypadControllerData.onPressButton, JoypadControllerData.onReleaseButton
    JoypadControllerData.onPressButton = function(self, button, ...)
        local c = stick(button)
        if c then
            local ok, took = pcall(F.padDir, self.joypad, c, true)
            if ok and took then return end
        end
        return pressButton(self, button, ...)
    end
    JoypadControllerData.onReleaseButton = function(self, button, ...)
        local c = stick(button)
        if c then
            local ok, took = pcall(F.padDir, self.joypad, c, false)
            if ok and took then return end
        end
        return releaseButton(self, button, ...)
    end
end

function F.lobAdvanced()
    local opt = F.modOptions and F.modOptions:getOption("advancedLob")
    return opt ~= nil and opt:getValue() == true
end

--- An advanced lob's charge right now (0..1 of the spot's range: F.lobPowerRange), or nil: not one being charged
function F.lobPower(player)
    if not (player and player:isLocalPlayer() and F.lobAdvanced() and F.wantLob(player)) then return nil end
    local lock = F.lobLocked(player)
    if lock then return lock.power end
    local c = F.lobCharge[player:getPlayerNum()]
    local now = getTimestampMs()
    -- (kept through a moment of not aiming: the shot's own animation drops aiming for a frame before the shot is
    -- seen, which used to throw the charge away and fly the automatic lob instead)
    if not c or now - c.seen > F.LOB_METER.lostMs then return nil end
    return math.min(1, (now - c.t0) / F.PROJ.lob.adv.rampMs)
end

--- A shot taken with an advanced lob: the next one charges from the start, and a lock is used up (Projectile.lua)
function F.lobShotTaken(player)
    local pn = player:getPlayerNum()
    local c = F.lobCharge[pn]
    if c then c.t0 = getTimestampMs() end
    F.lobLock[pn] = nil
end

--- This player's locked lob (F.LOB_LOCK), or nil; one past its window, out of ViewPoint's view, without its mark or
--- not aimed for a moment is let go (past the window: "too slow")
function F.lobLocked(player)
    local pn = player:getPlayerNum()
    local L = F.lobLock[pn]
    if not L then return nil end
    local now = getTimestampMs()
    local late = now - L.t > L.window
    if late or now - L.seen > F.LOB_METER.lostMs or not F.lobMark[pn] or not (F.viewpointView and F.viewpointView(player)) then
        F.lobLock[pn] = nil
        if late then player:setHaloNote(getText("IGUI_Fletcher_LobTooSlow"), 255, 120, 90, 150) end
        return nil
    end
    return L
end

--- The charge just stopped being held (the Lob key / D-pad up let go): lock it, if this is a lob that locks (advanced,
--- ViewPoint's view, a mark set, aiming, held long enough)
function F.lobLockCharge(player)
    local pn = player and player:getPlayerNum()
    if not (pn and F.lobAdvanced() and F.viewpointView and F.viewpointView(player) and F.lobMark[pn] and player:isAiming()) then return end
    local c, now, K = F.lobCharge[pn], getTimestampMs(), F.LOB_LOCK
    if not c or now - (c.seen or 0) > F.LOB_METER.lostMs or now - c.t0 < K.minHoldMs then return end
    local lvl = math.max(0, math.min(10, F.level(player) or 0))
    F.lobLock[pn] = { power = math.min(1, (now - c.t0) / F.PROJ.lob.adv.rampMs), t = now, seen = now,
                      window = K.window[1] + (K.window[2] - K.window[1]) * lvl / 10 }
end

--- (a new hold of the lob) drop the lock and charge from nothing
function F.lobUnlock(player)
    local pn = player and player:getPlayerNum()
    if pn == nil then return end
    F.lobLock[pn], F.lobCharge[pn] = nil, nil
end

--- The shot's spread multiplier for how quickly a locked lob was let go (F.LOB_LOCK); 1 without a lock
function F.lobTimingSpread(player)
    local L = player and F.lobLocked(player)
    if not L then return 1 end
    local K = F.LOB_LOCK
    local k = math.max(0, math.min(1, (getTimestampMs() - L.t - K.quickMs) / math.max(1, L.window - K.quickMs)))
    return K.spread[1] + (K.spread[2] - K.spread[1]) * k
end

-- (the Lob key's binding, or nil)
local function lobKey()
    local opt = F.modOptions and F.modOptions:getOption("lobShot")
    local k = opt and opt:getValue()
    return k and k ~= 0 and k or nil
end

--- The crosshair's point as a lob mark (ViewPoint's view: its dot), or nil (the sky, too far, not that view)
function F.lobCrosshairMark(player)
    if not (player and F.viewpointView and F.viewpointView(player) and F.viewpointDot) then return nil end
    local dot = F.viewpointDot(player)
    if not dot or IsoUtils.DistanceTo(dot.x, dot.y, player:getX(), player:getY()) > F.LOB_MARK.maxRange then return nil end
    return { x = dot.x, y = dot.y, A = (dot.z or math.floor(player:getZ())) * F.PROJ.floorM + dot.h }
end

-- The Lob key, down and up (OnKeyStartPressed / OnKeyPressed: the game's "pressed" is the release): a tap marks,
-- with the point taken as it went down (looking up to charge would otherwise move the mark to a wall)
function F.onLobKeyDown(key)
    if key ~= lobKey() then return end
    local p = getSpecificPlayer(0)
    F.lobKeyDown = { t = getTimestampMs(), mark = p and F.lobCrosshairMark(p) or false }
    if p then F.lobUnlock(p) end
end
function F.onLobKeyUp(key)
    local d = F.lobKeyDown
    if key ~= lobKey() or not d then return end
    F.lobKeyDown = nil
    local p = getSpecificPlayer(0)
    if p and getTimestampMs() - d.t > F.LOB_MARK.tapMs then F.lobLockCharge(p) return end        -- (a hold: lock it)
    if not (p and F.viewpointView and F.viewpointView(p)) then return end
    F.lobMark[p:getPlayerNum()] = d.mark or nil
    p:setHaloNote(getText(d.mark and "IGUI_Fletcher_LobMarkSet" or "IGUI_Fletcher_LobMarkCleared"), 120, 255, 140, 150)
end
if not F.lobKeysHooked then
    Events.OnKeyStartPressed.Add(function(k) F.onLobKeyDown(k) end)      -- (by name: reloads apply)
    Events.OnKeyPressed.Add(function(k) F.onLobKeyUp(k) end)
    F.lobKeysHooked = true
end

--- The automatic lob's spot in ViewPoint's view (Projectile.lua F.lobCameraAuto): the mark, else the crosshair's
--- point as the lob began (held from then: looking up to lob moves the crosshair off it). nil: none / not that lob
function F.lobSpotFor(player)
    if not (player and F.viewpointView and F.viewpointView(player) and F.wantLob(player)) or F.lobAdvanced() then return nil end
    return F.lobSpot[player:getPlayerNum()] or nil
end

-- (once a drawn frame while aiming: the automatic lob's spot taken as the lob begins, let go with it)
local function lobSpotUpdate(player)
    local pn = player:getPlayerNum()
    if F.lobAdvanced() or not (F.viewpointView and F.viewpointView(player)) or not F.wantLob(player) then
        F.lobSpot[pn] = nil
        return
    end
    if F.lobSpot[pn] == nil then F.lobSpot[pn] = F.lobMark[pn] or F.lobCrosshairMark(player) or false end
end

--- The sweet zone for a mark at the camera's angle now (ViewPoint's view): the charges (0..1 of F.PROJ.lob.cam's
--- range) that land within the tolerance short (lo) and long (hi) of it, and on it (mid); nil each where no power
--- can (too flat to reach, or more than a full draw); headingOff: the camera faces off the mark's bearing
function F.lobBand(player, mark)
    local yaw, pitch = F.viewpointCamera()
    local bow = player:getPrimaryHandItem()
    local def = bow and F.bowDef(bow)
    if not (yaw and def) then return nil end
    local speed = def.speed or F.PROJ.speed[def.kind] or 40
    local adef = F.ARROW_DEFS[bow:getModData().fl_nocked or F.bowArrow(bow) or ""]
    if adef and adef.heavy then speed = speed * adef.heavy end
    local K, g, M = F.PROJ.lob.cam, F.PROJ.gravity, F.LOB_MARK
    local sx, sy = player:getX() + math.cos(yaw) * 0.4, player:getY() + math.sin(yaw) * 0.4
    local d = math.sqrt((mark.x - sx) ^ 2 + (mark.y - sy) ^ 2)
    local rel = mark.A - (player:getZ() * F.PROJ.floorM + F.PROJ.releaseH)
    local a = math.max(math.rad(K.minDeg), math.min(math.rad(K.maxDeg), pitch))
    local function chargeFor(dd)
        local k = dd * math.tan(a) - rel
        if dd <= 0.1 or k <= 0.05 then return nil end
        local v = math.sqrt(g * dd * dd / (2 * math.cos(a) ^ 2 * k))
        return (v / speed - K.lo) / (K.hi - K.lo)
    end
    local lvl = math.max(0, math.min(10, F.level(player) or 0))
    local tol = M.tol[1] + (M.tol[2] - M.tol[1]) * lvl / 10
    local bearing = math.atan2(mark.y - player:getY(), mark.x - player:getX())
    local off = math.abs(((bearing - yaw + math.pi) % (2 * math.pi)) - math.pi)
    return { lo = chargeFor(d - tol), mid = chargeFor(d), hi = chargeFor(d + tol), d = d,
             headingOff = math.deg(off) > M.headingDeg }
end

--- Where a lob came down (Projectile.lua F.finishProjectile): the local player's, kept a moment to be drawn
function F.noteLobImpact(p, out)
    if not (p.shooter and p.shooter.isLocalPlayer and p.shooter:isLocalPlayer() and out and out.x) then return end
    local L = F.lobImpacts
    table.insert(L, { x = out.x, y = out.y, A = (out.z or 0) * F.PROJ.floorM, t = getTimestampMs(), hit = out.kind == "zombie" })
    while #L > F.LOB_MARK.maxImpacts do table.remove(L, 1) end
end

-- (a ring on the ground through a projection: F.guideProjection's)
local function drawRing(rr, proj, x, y, A, R, c, alpha, w)
    local px, py
    for k = 0, 20 do
        local t = k / 20 * 2 * math.pi
        local sx, sy = proj(x + math.cos(t) * R, y + math.sin(t) * R, A)
        if sx and px then
            rr:renderline(nil, math.floor(px), math.floor(py), math.floor(sx), math.floor(sy), c[1], c[2], c[3], alpha, w)
        end
        px, py = sx, sy
    end
end

--- The heading cue (ViewPoint's view): while a lob is held with a spot (the mark, or the automatic lob's spot) that
--- is off the screen, a faint track under the crosshair with a tick toward the spot's bearing: centred, the shot
--- goes its way. Looking up to lob hides the spot; this keeps left / right without it.
function F.drawLobHeadingCue(player, C, proj, target)
    local yaw = F.viewpointCamera and F.viewpointCamera()
    if not (yaw and target) then return end
    local W, H = getCore():getScreenWidth(), getCore():getScreenHeight()
    local sx, sy = proj(target.x, target.y, target.A)
    if sx and sx >= 0 and sx <= W and sy >= 0 and sy <= H then return end      -- (its ring is in view)
    local K = F.LOB_MARK.cue
    local bearing = math.atan2(target.y - player:getY(), target.x - player:getX())
    local off = ((bearing - yaw + math.pi) % (2 * math.pi)) - math.pi        -- (radians; + = to the right)
    local cx, cy = math.floor(W / 2), math.floor(H / 2) + K.below
    local rr, T, k = getRenderer(), K.track, K.tick
    rr:renderline(nil, cx - K.half, cy, cx + K.half, cy, T[1], T[2], T[3], T[4], 1)
    rr:renderline(nil, cx, cy - 3, cx, cy + 3, T[1], T[2], T[3], T[4] * 1.5, 1)
    local px = math.deg(off) * K.pxPerDeg
    if math.abs(px) <= K.half then
        local x = math.floor(cx + px)
        local w = math.abs(math.deg(off)) <= K.on and 3 or 2
        rr:renderRect(x - math.floor(w / 2), cy - 5, w, 10, k[1], k[2], k[3], k[4])
    else
        local dir = px > 0 and 1 or -1                                        -- (past the track: an arrow at its end)
        local x = cx + dir * K.half
        rr:renderline(nil, x, cy, x - dir * 6, cy - 5, k[1], k[2], k[3], k[4], 2)
        rr:renderline(nil, x, cy, x - dir * 6, cy + 5, k[1], k[2], k[3], k[4], 2)
    end
end

--- Where to launch a lob at `target` (a mark / spot) now, from ViewPoint's camera: { yaw, deg (the angle), dYaw /
--- dLo / dHi (radians: the heading either way and the angles below / above that still land within the band's
--- tolerance; advanced only), state = "aim" | "auto" | "short" (no power reaches yet: drawn at the flattest arc) |
--- "steep" (past F.PROJ.lob.cam.maxDeg) }, or nil
function F.lobAirAim(player, target)
    local bow = player:getPrimaryHandItem()
    local def = bow and F.bowDef(bow)
    if not (def and target) then return nil end
    local full = def.speed or F.PROJ.speed[def.kind] or 40
    local adef = F.ARROW_DEFS[bow:getModData().fl_nocked or F.bowArrow(bow) or ""]
    if adef and adef.heavy then full = full * adef.heavy end
    local K, g, M = F.PROJ.lob.cam, F.PROJ.gravity, F.LOB_MARK
    local yaw = math.atan2(target.y - player:getY(), target.x - player:getX())
    local d = math.max(0.5, IsoUtils.DistanceTo(target.x, target.y, player:getX(), player:getY()) - 0.4)
    local rel = target.A - (player:getZ() * F.PROJ.floorM + F.PROJ.releaseH)
    local flat = math.rad(45) + math.atan(rel / d) / 2                      -- (the least power's angle)
    local power = F.lobPower(player)
    if not power then
        local a = math.max(flat, math.rad(M.air.autoDeg))
        local _, ok = F.lobCameraSpeed(d, rel, a, full)
        return { yaw = yaw, deg = math.deg(ok and a or flat), state = "auto" }
    end
    local v = full * (K.lo + (K.hi - K.lo) * power)
    local function steepFor(dd)
        local disc = v ^ 4 - g * (g * dd * dd + 2 * rel * v * v)
        if dd <= 0.1 or disc < 0 then return nil end
        return math.atan((v * v + math.sqrt(disc)) / (g * dd))
    end
    local a = steepFor(d)
    if not a then return { yaw = yaw, deg = math.deg(flat), state = "short" } end
    local lvl = math.max(0, math.min(10, F.level(player) or 0))
    local tol = M.tol[1] + (M.tol[2] - M.tol[1]) * lvl / 10
    -- (steeper lands shorter: the far edge of the band is the lower angle)
    local aLo, aHi = steepFor(d + tol), steepFor(math.max(0.2, d - tol))
    return { yaw = yaw, deg = math.deg(a), dYaw = math.atan(tol / d), dLo = aLo and a - aLo or 0.02,
             dHi = aHi and aHi - a or 0.02, state = a > math.rad(K.maxDeg) and "steep" or "aim" }
end

--- The air target (ViewPoint's view): F.lobAirAim's direction drawn in the sky, a cross with a ring of the band's
--- pitches and headings (green with the crosshair in it). Returns true if it's on the screen.
function F.drawLobAirTarget(player, C, target)
    local aim = F.lobAirAim(player, target)
    local cy, cp = F.viewpointCamera()
    if not (aim and cy and cp) then return false end
    local A, fM = F.LOB_MARK.air, F.PROJ.floorM
    -- (the camera's pitch launches the lob at that angle, and it's an angle in ViewPoint's space, where a floor is
    -- sqrt(6) units tall, not 3 m: so the direction is drawn in its units, through toScreen's `up`, and the
    -- crosshair is on the target exactly when the camera has the pitch to launch at)
    local x0, y0, z0 = player:getX(), player:getY(), player:getZ() + F.PROJ.releaseH / fM
    local function dirScreen(yaw, a)
        local c = math.cos(a)
        if not C.toScreen(x0 + math.cos(yaw) * c * A.far, y0 + math.sin(yaw) * c * A.far, z0, math.sin(a) * A.far) then
            return nil
        end
        return C.screenPart("x"), C.screenPart("y")
    end
    local a = math.rad(aim.deg)
    local sx, sy = dirScreen(aim.yaw, a)
    local W, H = getCore():getScreenWidth(), getCore():getScreenHeight()
    if not (sx and sx >= 0 and sx <= W and sy >= 0 and sy <= H) then return false end
    local ux, uy = dirScreen(aim.yaw, a + 0.02)                             -- (pixels per radian, up)
    local ppr = ux and math.sqrt((ux - sx) ^ 2 + (uy - sy) ^ 2) / 0.02 or 600
    local rr = getRenderer()
    local col = A.color
    if aim.state == "short" then col = A.short elseif aim.state == "steep" then col = A.steep end
    if aim.dYaw then
        local rx = math.max(A.minRingPx, aim.dYaw * math.cos(a) * ppr)
        local rUp, rDown = math.max(A.minRingPx, aim.dHi * ppr), math.max(A.minRingPx, aim.dLo * ppr)
        -- (the crosshair within the band: green)
        local offYaw = (((cy - aim.yaw) + math.pi) % (2 * math.pi)) - math.pi
        local offA = math.max(math.rad(F.PROJ.lob.cam.minDeg), math.min(math.rad(F.PROJ.lob.cam.maxDeg), cp)) - a
        if aim.state == "aim" and math.abs(offYaw) <= aim.dYaw and offA <= aim.dHi and offA >= -aim.dLo then col = A.on end
        local px, py
        for k = 0, 24 do
            local t = k / 24 * 2 * math.pi
            local s = math.sin(t)
            local qx, qy = sx + math.cos(t) * rx, sy - s * (s > 0 and rUp or rDown)
            if px then rr:renderline(nil, math.floor(px), math.floor(py), math.floor(qx), math.floor(qy), col[1], col[2], col[3], col[4], 1) end
            px, py = qx, qy
        end
    end
    -- (a locked lob: the time left, an arc around it that runs down clockwise from the top, reddening late)
    local lock = F.lobLock[player:getPlayerNum()]
    if lock and aim.dYaw then
        local K = F.LOB_LOCK
        local left = math.max(0, 1 - (getTimestampMs() - lock.t) / lock.window)
        local R = math.max(aim.dYaw * math.cos(a) * ppr, aim.dHi * ppr, aim.dLo * ppr, A.minRingPx) + K.gap
        local c1, c2 = K.arc, K.late
        local m = 1 - left
        local ac = { c1[1] + (c2[1] - c1[1]) * m, c1[2] + (c2[2] - c1[2]) * m, c1[3] + (c2[3] - c1[3]) * m, c1[4] }
        local n = math.max(1, math.floor(32 * left))
        local px, py
        for k = 0, n do
            local t = -math.pi / 2 + k / 32 * 2 * math.pi
            local qx, qy = sx + math.cos(t) * R, sy + math.sin(t) * R
            if px then rr:renderline(nil, math.floor(px), math.floor(py), math.floor(qx), math.floor(qy), ac[1], ac[2], ac[3], ac[4], 2) end
            px, py = qx, qy
        end
    end
    local c, X, Y = A.cross, math.floor(sx), math.floor(sy)          -- (rects: short wide lines come out skewed)
    rr:renderRect(X - c, Y - 1, c - 2, 2, col[1], col[2], col[3], col[4])
    rr:renderRect(X + 3, Y - 1, c - 2, 2, col[1], col[2], col[3], col[4])
    rr:renderRect(X - 1, Y - c, 2, c - 2, col[1], col[2], col[3], col[4])
    rr:renderRect(X - 1, Y + 3, 2, c - 2, col[1], col[2], col[3], col[4])
    return true
end

--- Once a drawn frame while aiming (AimMark.lua): the lob mark (ViewPoint's view) and where lobs came down lately
function F.drawLobOverlays(player)
    local M, now = F.LOB_MARK, getTimestampMs()
    local L = F.lobImpacts
    local pn = player:getPlayerNum()
    local mark, spot = F.lobMark[pn], F.lobSpot[pn]
    if #L == 0 and not mark and not spot then return end
    local C = FletcherViewpoint and FletcherViewpoint.Camera
    if not (C and C.toScreen and F.viewpointView and F.viewpointView(player)) then C = nil end
    local proj = F.guideProjection(player:getPlayerNum(), C)
    local rr = getRenderer()
    if mark and C then drawRing(rr, proj, mark.x, mark.y, mark.A, M.ringR, M.color, 0.9, 2) end
    if spot and C and spot ~= mark then drawRing(rr, proj, spot.x, spot.y, spot.A, M.ringR, M.color, 0.7, 1) end
    -- (a lob held: the heading cue toward its spot, the automatic lob's or the mark)
    -- (the air target, F.drawLobAirTarget; off the screen, the heading cue toward its spot instead)
    if C and F.wantLob(player) and not F.drawLobAirTarget(player, C, spot or mark) then
        F.drawLobHeadingCue(player, C, proj, spot or mark)
    end
    for i = #L, 1, -1 do
        local h = L[i]
        local age = now - h.t
        if age > M.impactMs then table.remove(L, i)
        else
            local a = 1 - age / M.impactMs
            local c = h.hit and M.hit or M.impact
            drawRing(rr, proj, h.x, h.y, h.A, M.impactR, c, a, 2)
            drawRing(rr, proj, h.x, h.y, h.A, M.impactR * 0.4, c, a, 2)
        end
    end
end

--- Once a drawn frame while aiming (AimMark.lua F.drawAimMark): start / keep the charge, draw the meter
function F.lobPowerUpdate(player)
    if player then lobSpotUpdate(player); F.lobPoseAim(player) end
    -- (not aiming or not lobbing: the charge is left to lapse, F.LOB_METER.lostMs after it was last seen)
    if not (player and player:isAiming() and F.lobAdvanced() and F.wantLob(player)) then return end
    local pn, now = player:getPlayerNum(), getTimestampMs()
    local lock = F.lobLock[pn]
    if lock then lock.seen = now                                   -- (locked: the charge waits)
    else
        local c = F.lobCharge[pn]
        if not c or now - c.seen > F.LOB_METER.lostMs then
            c = { t0 = now }; F.lobCharge[pn] = c
        end
        c.seen = now
    end
    F.drawLobMeter(player)
end

--- The lob's spot for this frame's aim (the body the reticle is on, else the ground there): how far (tiles), how far
--- up from the release (metres) and the bow's full launch speed with the nocked arrow; nil: no bow, no spot
function F.lobAimGeom(player)
    local bow = player:getPrimaryHandItem()
    local def = bow and F.bowDef(bow)
    if not def then return nil end
    local pick = F.aimPick and F.aimPick.frame == F.uiFrame and F.aimPick.player == player and F.aimPick
    local tx, ty, lz, h
    if pick and pick.t then
        tx, ty = F.targetXY(pick.t); lz = pick.t.getZ and math.floor(pick.t:getZ()) or math.floor(player:getZ()); h = pick.h or 1
    else
        tx, ty, lz = F.aimPoint(player, def.range); h = 0
    end
    if not tx then return nil end
    local d = IsoUtils.DistanceTo(tx, ty, player:getX(), player:getY())
    local rel = ((lz or player:getZ()) - player:getZ()) * F.PROJ.floorM + h - F.PROJ.releaseH
    local speed = (def.speed or F.PROJ.speed[def.kind] or 40)
    local adef = F.ARROW_DEFS[bow:getModData().fl_nocked or F.bowArrow(bow) or ""]
    if adef and adef.heavy then speed = speed * adef.heavy end
    return d, rel, speed
end

--- The meter by the reticle: the power, and a mark at the least that reaches the spot aimed at
function F.drawLobMeter(player)
    local r = F.reticleXY
    local power = F.lobPower(player)
    if not (r and power) then return end
    local M, rr = F.LOB_METER, getRenderer()
    -- (just outside the reticle's right bracket, which spreads with the aim: AimMark.lua F.reticleOffset)
    local x, y = math.floor(r[1] + r[3] / 2 + (F.reticleOffset or 0) + M.gap), math.floor(r[2] - M.h / 2)
    local need
    -- (ViewPoint's view: the camera's pitch is the angle and there's no spot, so no "reaches" mark)
    local d, rel, speed
    if not (F.viewpointView and F.viewpointView(player)) then d, rel, speed = F.lobAimGeom(player) end
    if d then
        local lo, hi, n = F.lobPowerRange(d, rel, speed)
        need = hi > lo and (n - lo) / (hi - lo) or 0           -- (where on the bar it starts to reach)
    end
    local B, fc = M.back, (need and power < need) and M.short or M.fill
    rr:renderRect(x - 1, y - 1, M.w + 2, M.h + 2, B[1], B[2], B[3], B[4])
    -- the sweet zone (ViewPoint's view, a mark set): the band of charges that land on the mark at this angle
    local mark = F.lobMark[player:getPlayerNum()]
    if mark and F.viewpointView and F.viewpointView(player) then
        local band = F.lobBand(player, mark)
        if band and band.lo and band.hi then
            local K = F.LOB_MARK
            local b0, b1 = math.max(0, math.min(band.lo, band.hi)), math.min(1, math.max(band.lo, band.hi))
            local bc = band.headingOff and K.off or K.band
            if b1 > b0 then
                local y0, y1 = y + M.h - math.floor(M.h * b1), y + M.h - math.floor(M.h * b0)
                rr:renderRect(x - 3, y0, M.w + 6, math.max(2, y1 - y0), bc[1], bc[2], bc[3], bc[4])
            end
            if power >= b0 and power <= b1 and b1 > b0 and not band.headingOff then fc = { K.color[1], K.color[2], K.color[3], 0.95 } end
        end
    end
    local fh = math.floor(M.h * power)
    rr:renderRect(x, y + M.h - fh, M.w, fh, fc[1], fc[2], fc[3], fc[4])
    if need and need <= 1 then
        local my = y + M.h - math.floor(M.h * need)
        rr:renderRect(x - 3, my, M.w + 6, 2, M.mark[1], M.mark[2], M.mark[3], M.mark[4])
    end
end

-- The archer's pose for a lob: the bow raised to the launch angle (FletcherAimPitch, degrees: the aim and shot
-- nodes blend in the _Up45 / _Up75 clips, animation/scripts/pitch_clips.py). Isometric view only: in ViewPoint's
-- the camera's pitch is the angle and the view shows no body to pose.
F.LOB_POSE = { maxDeg = 75, degPerSec = 220, -- (the clips go up to 75; the bow swings up at this rate)
               aimMs = 250,                  -- the aim's angle is kept this long after it was last worked out
               shotMs = 700,                 -- after a lob, its own angle is held this long (the release clip)
               sendMs = 250 }                -- multiplayer: the pose sent to others at most this often (each one the server
                                             -- relays to every player near: 0.12 sent it every 150)
F.lobPose = F.lobPose or {}                  -- per player number: { deg, t, target, targetT, aim, shotT }

--- The launch angle (degrees) a lob would leave at for this frame's aim: the guide's, when it's on and worked out
--- for this aim; an advanced lob, its charge's arc (F.lobPowerArc without the wobble); else the flattest arc that
--- reaches the spot (the automatic lob's search starts there and steepens only to clear what's in the way)
function F.lobPoseDeg(player)
    local hint = F.lobHint(player)
    if hint then return hint end
    local L = F.PROJ.lob
    local d, rel, speed = F.lobAimGeom(player)
    if not d then return L.minDeg end
    d = math.max(0.5, d)
    local power = F.lobPower(player)
    if power then
        local g = F.PROJ.gravity
        local lo, hi = F.lobPowerRange(d, rel, speed)
        local v = speed * math.max(0.05, math.min(1, lo + (hi - lo) * power))
        local disc = v ^ 4 - g * (g * d * d + 2 * rel * v * v)
        if disc < 0 then return 45 end
        return math.min(L.maxDeg, math.deg(math.atan((v * v + math.sqrt(disc)) / (g * d))))
    end
    return math.max(L.minDeg, math.min(L.maxDeg, 45 + math.deg(math.atan(rel / d)) / 2))
end

--- (each drawn frame while aiming) the angle the bow should be raised to now
function F.lobPoseAim(player)
    local pn = player:getPlayerNum()
    local st = F.lobPose[pn]
    if not st then st = { deg = 0 }; F.lobPose[pn] = st end
    local lob = player:isAiming() and F.wantLob(player) and not (F.viewpointView and F.viewpointView(player))
    st.target, st.targetT = lob and F.lobPoseDeg(player) or 0, getTimestampMs()
end

--- (each tick a bow is held: Bow.lua F.localBowsTick) ease the pose toward its angle and set FletcherAimPitch; a lob
--- just shot (F.lastAim is new and a lob) takes its real angle at once, for its release
function F.lobPoseUpdate(player, now)
    local pn = player:getPlayerNum()
    local st = F.lobPose[pn]
    if not st then st = { deg = 0 }; F.lobPose[pn] = st end
    local K = F.LOB_POSE
    local aim = F.lastAim
    if aim ~= st.aim then
        st.aim = aim
        if aim and aim.lob and aim.lobDeg and not (F.viewpointView and F.viewpointView(player)) then
            st.deg, st.shotT = math.min(K.maxDeg, aim.lobDeg), now
        end
    end
    local target
    if st.shotT and now - st.shotT < K.shotMs then target = st.deg
    elseif st.targetT and now - st.targetT < K.aimMs then target = math.min(K.maxDeg, st.target or 0)
    else target = 0 end
    local step = K.degPerSec * math.min(0.1, (now - (st.t or now)) / 1000)
    st.t = now
    if st.deg < target then st.deg = math.min(target, st.deg + step) else st.deg = math.max(target, st.deg - step) end
    F.setBowVar(player, "FletcherAimPitch", math.floor(st.deg + 0.5))
    -- (multiplayer: others see it too, in 5-degree steps, at most every sendMs: Server.lua relays it, Bow.lua sets it)
    if isClient() then
        local q = math.floor(st.deg / 5 + 0.5) * 5
        if q ~= st.sent and now - (st.sentT or 0) >= K.sendMs then
            st.sent, st.sentT = q, now
            sendClientCommand(player, "Fletcher", "pose", { d = q })
        end
    end
end

function F.guideOn()
    local opt = F.modOptions and F.modOptions:getOption("showGuide")
    return opt ~= nil and opt:getValue() == true
end

-- the guide: what's shown (path, out, kind, worked out for the aim in `key`) and the update being worked out (job)
F.guideState = F.guideState or {}

--- The lob angle the guide found for this player's current aim (the shot tries it first: Projectile.lua), or nil
function F.lobHint(player)
    local st = F.guideState
    if st.player == player and st.lobDeg and st.kind == "lob" and getTimestampMs() - (st.t or 0) < F.GUIDE.memoMs then
        return st.lobDeg
    end
    return nil
end

-- ViewPoint's first / third person view, with its projection (the bridge's toScreen): the guide is drawn there too
local function vpProjection(player)
    local C = FletcherViewpoint and FletcherViewpoint.Camera
    return C and C.toScreen and F.viewpointView and F.viewpointView(player) and C or nil
end

-- (the aim the guide was worked out for: redone when it changes; in ViewPoint's view the camera's angles stand in
-- for the cursor, which stays at the screen's centre)
local function aimKey(player)
    local mx, my = F.aimScreenPoint(player)
    if vpProjection(player) and F.viewpointCamera then
        local yaw, pitch = F.viewpointCamera()
        if yaw then mx, my = yaw * 500, pitch * 500 end
    end
    local power = F.lobPower(player)
    return { player = player, mx = mx, my = my, x = player:getX(), y = player:getY(), z = player:getZ(),
             lob = F.wantLob(player), bow = player:getPrimaryHandItem(), power = power and math.floor(power * 50 + 0.5) / 50,
             vp = vpProjection(player) ~= nil }
end
local function keyChanged(a, b, moved)
    if not (a and b) then return true end
    if a.player ~= b.player or a.lob ~= b.lob or a.x ~= b.x or a.y ~= b.y or a.z ~= b.z or a.bow ~= b.bow
        or a.power ~= b.power or a.vp ~= b.vp then return true end
    if (a.mx == nil) ~= (b.mx == nil) then return true end
    return a.mx ~= nil and (math.abs(a.mx - b.mx) > moved or math.abs(a.my - b.my) > moved)
end

--- Start working out the guide for `key` (the shot F.newProjectile would make now, no spread; a lob's angles are
--- tried one a frame after, then the flight is flown a few frames at a time: F.guideStep)
function F.guideStart(player, key, memo)
    local bow = key.bow
    local md = bow:getModData()
    local saved = F.lastAim             -- (the shot's own aim record: the guide mustn't change it)
    -- (this frame's pick, made by the reticle just before: AimMark.lua)
    local pick = F.aimPick and F.aimPick.frame == F.uiFrame and F.aimPick.player == player and F.aimPick or nil
    -- (an advanced lob: flown at the charged power, no search; else the lob's angles are tried below, a frame each)
    -- (ViewPoint's view: a lob leaves along the camera, advanced or automatic: Projectile.lua's camera branch)
    local adv = key.lob and (key.power ~= nil or key.vp)
    local ok, p = pcall(F.newProjectile, { shooter = player, bow = bow, arrow = md.fl_nocked or F.bowArrow(bow),
                                           fl = md.fl_nockedFletch, noSpread = true, noXp = true, pick = pick,
                                           lob = adv, lobPower = key.power, noWindow = key.lob })
    local aim = F.lastAim
    F.lastAim = saved
    if not ok or not p or not aim then return nil end
    local job = { key = key, p = p, memo = memo, kind = aim.window and "window" or "aim" }
    if adv then
        job.kind, job.stage, job.lobDeg = p.lob and "lob" or job.kind, "fly", p.lob and p.lob.deg
    elseif key.lob then
        job.kind, job.stage = "lob", "lob"
        job.tx, job.ty, job.body = aim.tx, aim.ty, aim.target ~= nil
        -- (a roof or upper floor: it has to come down up there)
        local lvl = aim.level or (aim.onto and aim.rise and math.floor(player:getZ()) + math.floor(aim.rise / F.PROJ.floorM + 0.5))
        job.level = aim.onto and lvl or nil
        local hint = F.guideState.key and not keyChanged(F.guideState.key, key, 40) and F.guideState.lobDeg or nil
        job.cands, job.ci = F.lobCandidates(p, aim.tx, aim.ty, (aim.h or 0) + (aim.rise or 0), hint), 1
    else
        job.stage = "fly"
    end
    return job
end

--- One drawn frame's share of the work. True when the job is done (job.path, job.out, job.lobDeg)
function F.guideStep(job)
    local G = F.GUIDE
    if job.stage == "lob" then
        local c = job.cands[job.ci]
        if c then
            local okHit, miss = F.lobTry(job.p, c, job.tx, job.ty, job.body, job.memo, job.level)
            if okHit then job.best = c; c.clear = true
            elseif not job.best or miss < job.best.miss then job.best = c; c.miss = miss; c.clear = false end
            job.ci = job.ci + 1
        end
        if (job.best and job.best.clear) or not job.cands[job.ci] then
            if job.best then F.lobApply(job.p, job.best, 0); job.lobDeg = job.best.deg end
            job.stage = "fly"
        end
        return false
    end
    if not job.fly then
        job.fly = F.dryStart(job.p, { dt = G.dt, steps = G.steps, every = 1, noItems = true, memo = job.memo })
        local p = job.p
        table.insert(job.fly.path, { p.x, p.y, p.z * F.PROJ.floorM + p.h, p.vx, p.vy, p.vh })   -- (from the bow)
    end
    if F.dryRun(job.fly, G.framesPerDraw) then
        job.path, job.out, job.outT = job.fly.path, job.fly.out, job.fly.q.t
        return true
    end
    return false
end

--- Once a drawn frame while the local player aims a bow (from AimMark.lua's F.drawAimMark): with the guide on, works on it and draws it
function F.drawGuide()
    local player = getPlayer()
    if not (player and player:isAiming() and F.projectileMode and F.projectileMode() and F.guideOn()) then return end
    local bow = player:getPrimaryHandItem()
    local vp = vpProjection(player)
    if not (bow and F.bowDef(bow)) or (not vp and F.viewpointView and F.viewpointView(player)) then return end
    local G, st, now = F.GUIDE, F.guideState, getTimestampMs()
    local t0 = now
    if st.job then
        local ok, done = pcall(F.guideStep, st.job)
        if not ok then st.job = nil
        elseif done then
            local j = st.job
            st.path, st.out, st.kind, st.lobDeg, st.key, st.player, st.t = j.path, j.out, j.kind, j.lobDeg, j.key, player, now
            st.outT = j.outT
            st.job = nil
        end
    elseif now - (st.t or 0) >= G.ms or not st.path then         -- (the aim is looked at only when an update may be due)
        local key = aimKey(player)
        local age = now - (st.t or 0)
        if keyChanged(st.key, key, G.moved) or age >= G.refreshMs or not st.path then
            local k = st.key
            if not st.memo or not k or k.player ~= player or k.x ~= key.x or k.y ~= key.y or k.z ~= key.z
                or now - (st.memoT or 0) > G.memoMs then
                st.memo, st.memoT = F.newDryMemo(), now
            end
            local ok, job = pcall(F.guideStart, player, key, st.memo)
            st.job = ok and job or nil
            if not st.job then st.t = now end          -- (nothing to show for this aim: try again later)
        end
    end
    st.ms = getTimestampMs() - t0
    local path = st.key and st.key.player == player and st.path
    if not path or #path < 2 then return end
    local pn, rr = player:getPlayerNum(), getRenderer()
    local proj = F.guideProjection(pn, vp)
    -- ViewPoint's view, a lob along the camera: the arc follows the camera and the charge every frame (a plain
    -- parabola from F.camLobLaunch), not the last worked-out flight, which stepped as they changed (looked wiggly);
    -- that flight only says where it stops
    local L = vp and st.kind == "lob" and F.camLobLaunch(player)
    if L then
        local arc = F.camLobPath(L, st.out, st.outT)
        local segs = F.guideDashes(pn, arc, proj, st.out and { x = arc[#arc][1], y = arc[#arc][2], z = 0, h = arc[#arc][3] })
        local c = G.colors.lob
        for i = 1, #segs, 4 do
            rr:renderline(nil, segs[i], segs[i + 1], segs[i + 2], segs[i + 3], c[1], c[2], c[3], G.alpha, math.max(1, G.width))
        end
        local out = st.out
        if out and segs.endX then
            local m = out.kind == "zombie" and G.hitColor or G.stopColor
            rr:renderRect(segs.endX - 3, segs.endY - 3, 6, 6, m[1], m[2], m[3], 0.9)
        end
        return
    end
    -- the dashes on screen, worked out again only when the path or the view moves (the first point's place on screen
    -- and the zoom stand for the view; in ViewPoint's view the camera moves every frame anyway)
    local ax, ay = proj(path[1][1], path[1][2], path[1][3])
    local zoom = getCore():getZoom(pn)
    local d = st.dashes
    if not (d and d.path == path and d.ax == ax and d.ay == ay and d.zoom == zoom) then
        d = { path = path, ax = ax, ay = ay, zoom = zoom, segs = F.guideDashes(pn, path, proj, vp and st.out) }
        st.dashes = d
    end
    local c = G.colors[st.kind] or G.colors.aim
    local w, a = math.max(1, G.width), G.alpha
    local segs = d.segs
    for i = 1, #segs, 4 do
        rr:renderline(nil, segs[i], segs[i + 1], segs[i + 2], segs[i + 3], c[1], c[2], c[3], a, w)
    end
    local out = st.out
    if out and segs.endX then
        local m = out.kind == "zombie" and G.hitColor or G.stopColor
        rr:renderRect(segs.endX - 4, segs.endY - 4, 8, 8, m[1], m[2], m[3], 0.9)
    end
end

--- A camera lob's launch now (ViewPoint's view: along the camera, no spread), or nil (not a camera lob): { x, y, z,
--- h (over the floor), g (the terrain there, metres), vx, vy, vh }. The same sums as Projectile.lua's camera branch
function F.camLobLaunch(player)
    if not F.viewpointCamera then return nil end
    local yaw, pitch = F.viewpointCamera()        -- (not "F.viewpointCamera and ...": that keeps one value)
    if not (yaw and pitch) then return nil end
    local power, spot = F.lobPower(player), F.lobSpotFor(player)
    if not (power or spot) then return nil end
    local bow = player:getPrimaryHandItem()
    local def = bow and F.bowDef(bow)
    if not def then return nil end
    local full = def.speed or F.PROJ.speed[def.kind] or 40
    local adef = F.ARROW_DEFS[bow:getModData().fl_nocked or F.bowArrow(bow) or ""]
    if adef and adef.heavy then full = full * adef.heavy end
    local K, fM = F.PROJ.lob.cam, F.PROJ.floorM
    local a = math.max(math.rad(K.minDeg), math.min(math.rad(K.maxDeg), pitch))
    local Z = player:getZ()
    local x, y, z = player:getX() + math.cos(yaw) * 0.4, player:getY() + math.sin(yaw) * 0.4, math.floor(Z)
    local h = F.PROJ.releaseH + (Z - z) * fM
    local v
    if power then v = full * (K.lo + (K.hi - K.lo) * power)
    else v = F.lobCameraSpeed(math.sqrt((spot.x - x) ^ 2 + (spot.y - y) ^ 2), spot.A - (z * fM + h), a, full) end
    local g = F.viewpointGround and F.viewpointGround(x, y) or 0
    return { x = x, y = y, z = z, h = h, g = g or 0, vx = math.cos(yaw) * v * math.cos(a), vy = math.sin(yaw) * v * math.cos(a),
             vh = math.sin(a) * v }
end

local camPathBuf = {}       -- (F.camLobPath's points, reused)

--- The guide's path for a camera lob (F.camLobLaunch): points every F.GUIDE.dt with their velocity, up to where the
--- last worked-out flight stopped (out: on the ground or a roof, where the arc comes down to that height now; anything
--- else, a wall or a body, at its time outT); heights for F.guideProjection (less the terrain under each point)
function F.camLobPath(L, out, outT)
    local g, fM, dt = F.PROJ.gravity, F.PROJ.floorM, F.GUIDE.dt
    local A0 = L.z * fM + L.g + L.h
    local tEnd = outT or 3
    if out and (out.kind == "ground" or out.kind == "roof" or out.kind == "broke") then
        local ground = F.viewpointGround and F.viewpointGround(out.x, out.y) or 0
        local Aend = (out.z or 0) * fM + (ground or 0) + math.max(0, out.h or 0)
        local disc = L.vh * L.vh - 2 * g * (Aend - A0)
        if disc >= 0 then tEnd = (L.vh + math.sqrt(disc)) / g end
    end
    -- (every frame while drawn: the points are kept in one buffer and rewritten, not made anew)
    local path, n, t = camPathBuf, 0, 0
    while true do
        local tt = math.min(t, tEnd)
        local px, py = L.x + L.vx * tt, L.y + L.vy * tt
        local ground = F.viewpointGround and F.viewpointGround(px, py) or 0
        n = n + 1
        local q = path[n]
        if not q then q = {}; path[n] = q end
        q[1], q[2], q[3], q[4], q[5], q[6], q[7] = px, py, A0 + L.vh * tt - g * tt * tt / 2 - (ground or 0), L.vx, L.vy,
            L.vh - g * tt, tt >= tEnd
        if tt >= tEnd or n >= F.GUIDE.steps then break end
        t = t + dt
    end
    for i = #path, n + 1, -1 do path[i] = nil end
    return path
end

--- World (x, y tiles, A metres over the world) to screen, for the guide: the iso view's, or ViewPoint's own (the
--- bridge's toScreen, C) in its first / third person view: nil there for a point behind the camera
function F.guideProjection(pn, C)
    local fM = F.PROJ.floorM
    if C then
        return function(x, y, A)
            if C.toScreen(x, y, A / fM, 0) then return C.screenPart("x"), C.screenPart("y") end
            return nil
        end
    end
    return function(x, y, A) return isoToScreenX(pn, x, y, A / fM), isoToScreenY(pn, x, y, A / fM) end
end

--- A path's dashes on screen: a flat list x1, y1, x2, y2, ... (and endX, endY: where it ends). Each frame's piece is
--- drawn as G.sub short lines along its arc (from a point's velocity; the last piece, where it stopped, straight),
--- dashed along the screen: G.dash[1] pixels on, G.dash[2] off. proj: F.guideProjection's. ring: an outcome to draw
--- a ring on the ground around (ViewPoint's view: where it comes down, in 3D)
function F.guideDashes(pn, path, proj, ring)
    local G, fM, g = F.GUIDE, F.PROJ.floorM, F.PROJ.gravity
    proj = proj or F.guideProjection(pn)
    local sub, dt, on, off = G.sub, G.dt, G.dash[1], G.dash[2]
    local segs = {}
    local px, py
    local phase = 0                  -- (pixels into the current dash + gap)
    local function to(wx, wy, A)
        local sx, sy = proj(wx, wy, A)
        if not sx then px = nil; return end           -- (behind the camera)
        if px then
            local dx, dy = sx - px, sy - py
            local len = math.sqrt(dx * dx + dy * dy)
            local done = 0
            while done < len do
                local left = phase < on and on - phase or on + off - phase
                local step = math.min(left, len - done)
                if phase < on then
                    local a, b = done / len, (done + step) / len
                    local n = #segs
                    segs[n + 1], segs[n + 2] = math.floor(px + dx * a), math.floor(py + dy * a)
                    segs[n + 3], segs[n + 4] = math.floor(px + dx * b), math.floor(py + dy * b)
                end
                done, phase = done + step, (phase + step) % (on + off)
            end
        end
        px, py = sx, sy
    end
    to(path[1][1], path[1][2], path[1][3])
    for j = 2, #path do
        local a, b = path[j - 1], path[j]
        if not b[7] and a[4] then
            for k = 1, sub - 1 do
                local t = dt * k / sub
                to(a[1] + a[4] * t, a[2] + a[5] * t, a[3] + a[6] * t - g * t * t / 2)
            end
        end
        to(b[1], b[2], b[3])
    end
    segs.endX, segs.endY = px, py
    if ring and ring.x then
        -- a ring on the ground where it comes down (solid: a dash longer than the ring)
        local ex, ey = segs.endX, segs.endY
        local A = (ring.z or 0) * fM + math.max(0, ring.h or 0)
        px, phase = nil, 0
        local R, n = G.ringR, 16
        for k = 0, n do
            local t = k / n * 2 * math.pi
            local sx, sy = proj(ring.x + math.cos(t) * R, ring.y + math.sin(t) * R, A)
            if sx and px then
                local m = #segs
                segs[m + 1], segs[m + 2], segs[m + 3], segs[m + 4] = math.floor(px), math.floor(py), math.floor(sx), math.floor(sy)
            end
            px, py = sx, sy
        end
        segs.endX, segs.endY = ex, ey
    end
    return segs
end

--- The whole guide at once, for tests and checks: { path, out, kind, lobDeg } (nil: no shot to show)
function F.guideCompute(player, memo)
    local job = F.guideStart(player, aimKey(player), memo or F.newDryMemo())
    if not job then return nil end
    for _ = 1, 200 do if F.guideStep(job) then break end end
    return { path = job.path, out = job.out, kind = job.kind, lobDeg = job.lobDeg }
end

return F
