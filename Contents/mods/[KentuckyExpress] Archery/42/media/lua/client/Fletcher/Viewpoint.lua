--[[
    Fletcher with ViewPoint (Workshop 3809306528: a first/third-person 3D view, a ZombieBuddy Java mod).
    ViewPoint draws the world from the character's eyes and holds the mouse at the screen centre while
    the camera looks around, so the iso maths the shot normally uses (the ground point under the mouse,
    a body's box on the iso screen) means nothing there: it aimed every shot at the archer's feet.

    Aiming in ViewPoint's view (0.8):
    - With the optional "Fletcher: ViewPoint Bridge" Java mod (Contents/mods/FletcherViewpoint, source in
      java/FletcherViewpoint), FletcherViewpoint.Camera hands over ViewPoint's camera yaw and pitch: the
      shot follows the line of sight from the archer's eye. It goes at the first zombie, animal, player or
      archery target the line passes through (within its width, between its feet and its top, before the
      line meets the ground; F.VP_SIGHT's small tolerance), at the height the line crosses it: a head, a
      leg, over a bale. Nothing on the line: the ground point looked at, or out along the line.
    - Without it (ViewPoint keeps the pitch in Java), aim assist: the archer faces where the camera
      looks (ViewPoint turns the character with the camera while aiming), so the shot goes along that
      facing at whatever is nearest the line (F.VP_ASSIST), at torso height.
    - With ViewPoint's cursor freed (middle mouse button) Viewpoint.Mouse.worldX/Y is the world point
      under it: the shot goes there, at whatever stands by it.

    Everything here checks for ViewPoint first and changes nothing without it.
]]

require "Fletcher/Core"
local F = Fletcher

F.VP_ASSIST = {
    angle = 6,          -- degrees either side of the facing a target may be off the line
    near = 0.15,        -- ... or this many tiles to the side, whichever is wider (very close targets)
    minAlong = 0.4,     -- tiles ahead before anything counts (not the archer's own square)
    cursorPick = 1.2,   -- freed cursor: a target this close to the point under it is the one meant
    torso = 0.62,       -- aim this far up a body (of its top height): the chest of a standing one
}

F.VP_SIGHT = {          -- the line of sight (with the bridge)
    side = 2,           -- degrees of slack sideways ...
    up = 2,             -- ... and up / down (a moving target, a twitchy hand)
    minAlong = 0.4,
    eyeH = nil,         -- metres; nil: the game's aim origin (IsoPlayer:getAimOriginPosZ, about 1.5 m)
    farH = 6,           -- nothing hit, looking up: the aim height at the bow's range is capped here (m)
    reticle = true,     -- follow ViewPoint's reticle (0.1.6+): the shot goes where its swaying dot is, not
                        -- the screen centre (View.swayRight / swayUp, radians: what its own shots use)
}

--- Is ViewPoint loaded (its Lua API exposed)?
function F.viewpointLoaded()
    return Viewpoint ~= nil and Viewpoint.Mouse ~= nil
end

local function bridge()
    return FletcherViewpoint and FletcherViewpoint.Camera
end

--- ViewPoint's camera (yaw, pitch in radians; pitch up is positive) from the bridge, or nil
function F.viewpointCamera()
    local C = bridge()
    if not C then return nil end
    local ok, yaw, pitch = pcall(function() return C.yaw(), C.pitch() end)
    if ok and yaw and pitch then return yaw, pitch end
    return nil
end

--- ViewPoint's reticle sway (right, up; radians) from the bridge, or nil (ViewPoint before 0.1.6, no bridge)
function F.viewpointSway()
    local C = bridge()
    if not (C and C.reticle) then return nil end
    local ok, r, u = pcall(function() return C.reticle("swayRight"), C.reticle("swayUp") end)
    if ok and r and u then return r, u end
    return nil
end

--[[
    Elevated terrain (bridge 0.9.3+): ViewPoint draws the world on hills and valleys the game doesn't have
    (its flat ground raised by a height field), and every model, an arrow's too, raised by the ground under
    it. A flight that kept to the game's flat ground was drawn following the land (down into a valley and
    up the far side). In ViewPoint's view a flight flies over the ground as drawn instead: its height is
    over the terrain under it, less each step's rise (Projectile.lua F.stepProjectile), so it goes straight
    over a valley, into a hillside, and lands where it is seen to. Aiming allows for the target's ground
    being higher or lower than the archer's (F.newProjectile).
]]
F.VP_TERRAIN = { on = true }

--- ViewPoint's terrain at world point (x, y), in metres (only differences mean anything), or nil
function F.viewpointGround(x, y)
    local C = bridge()
    if not (C and C.ground) then return nil end
    local ok, g = pcall(C.ground, x, y)
    if ok and g then return g * F.FLIGHT_VIS.levelH end
    return nil
end

--- The ground a flight from this player flies over: a function (x, y) -> metres, or nil (the game's flat
--- ground: not ViewPoint's view, no terrain, or an older bridge)
function F.flightTerrain(player)
    if not F.VP_TERRAIN.on then return nil end
    player = player or getPlayer()
    if not (player and F.viewpointView(player)) then return nil end
    if not F.viewpointGround(player:getX(), player:getY()) then return nil end
    return F.viewpointGround
end

--[[
    The dot (bridge 0.9.2+, ViewPoint 0.1.6+): ViewPoint finds the world point under its crosshair (the
    swaying dot) from its depth buffer every frame it aims by the crosshair (viewpoint.render.MousePick
    .aimHit), and its own guns fire exactly there (viewpoint.gunplay.Shot: no other randomness; the ring,
    sized from the hit chance, is the inaccuracy). With the dot, a shot goes the same way: from the bow at
    the point the dot was on when it was loosed, whatever is there (the arrow's own flight decides the hit
    and its height: the head where the dot was on a head), sampled once per shot, with no snap to a
    target's centre and only F.VP_DOT's small spread (the ring already holds skill, moodles, pain, moving
    and aim time). In third person this also takes the over-the-shoulder camera into account: the line
    goes from the camera through the dot, not from the archer.
]]
F.VP_DOT = {
    on = true,
    -- a zombie as ViewPoint draws it, in shot heights (measured on the Deck 2026-10-12 with the dot: feet
    -- 0.15, knee 0.58, head 1.47, its top ~1.62): a shot aimed by the dot is judged on these, not the iso
    -- screen's 1.85-tall body (where the head band started above the drawn head: head shots were body hits)
    zones = { bodyTop = 1.66, headH = 1.36, legsH = 0.62, proneTop = 0.45 },
    spread = 0.25,      -- degrees, one sigma, before the arrow's own / tired / sandbox multipliers
    maxRange = 60,      -- tiles: a point farther than this (the sky) isn't a point: the line is used
    holdMs = 300,       -- OldPoint overhead: the cursor's last point is kept this long while the pick misses
}

--- OldPoint's overhead camera (Workshop 3815999052, on ViewPoint): a rotating 3D view at the iso angle with a FREE
--- mouse cursor (the character faces it). ViewPoint's look (yaw / pitch) is the camera there, not the aim.
function F.oldPointOverhead()
    local B = OldPointBridge
    if not (B and B.topDownActive) then return false end
    local ok, v = pcall(B.topDownActive)
    return ok and v == true
end

--- ViewPoint's dot as a world point: { x, y, h (metres over the shooter's floor), z } or nil (no bridge
--- 0.9.2, older ViewPoint, nothing under the crosshair). One sample per tick: every part of a shot uses it.
--- In OldPoint's overhead view (mouse): the point under the CURSOR instead (the bridge's mouseSnap: ViewPoint's
--- depth pick, with its height and level), kept for F.VP_DOT.holdMs while the pick misses a frame.
function F.viewpointDot(shooter)
    if not F.VP_DOT.on then return nil end
    local C = bridge()
    if not (C and C.aimSnap) then return nil end
    local tick = F.tickCount or 0
    local c = F.vpDotCache
    if c and c.tick == tick and c.shooter == shooter then return c.pt end
    local pt
    if F.oldPointOverhead() then
        if C.mouseSnap and shooter:getJoypadBind() == -1 then
            local ok, has = pcall(C.mouseSnap)
            if ok and has and C.mouseFresh() then
                local x, y, z = C.mousePart("x"), C.mousePart("y"), C.mousePart("z")
                pt = x and F.viewpointDotWorld(shooter, x, y, z) or nil
                if pt then pt.cursor = true end
            end
            local last = F.vpCursorLast
            if pt then F.vpCursorLast = { pt = pt, at = getTimestampMs(), shooter = shooter }
            elseif last and last.shooter == shooter and getTimestampMs() - last.at <= F.VP_DOT.holdMs then pt = last.pt end
        end
    else
        local ok, has = pcall(C.aimSnap)
        if ok and has and C.aimFresh() then
            local x, y, z = C.aimPart("x"), C.aimPart("y"), C.aimPart("z")
            pt = x and F.viewpointDotWorld(shooter, x, y, z) or nil
        end
    end
    if pt and IsoUtils.DistanceTo(pt.x, pt.y, shooter:getX(), shooter:getY()) > F.VP_DOT.maxRange then pt = nil end
    F.vpDotCache = { tick = tick, shooter = shooter, pt = pt }
    return pt
end

--- ViewPoint's hit coordinates to Fletcher's: x, y in tiles; h in metres over the shooter's floor
function F.viewpointDotWorld(shooter, x, y, z)
    local floorZ = math.floor(shooter:getZ())
    return { x = x, y = y, z = floorZ, h = (z - floorZ) * F.FLIGHT_VIS.levelH }
end

--- Is this shot aimed by ViewPoint's dot?
function F.viewpointDotShot(shooter)
    return shooter ~= nil and F.viewpointView and F.viewpointView(shooter) and F.viewpointDot(shooter) ~= nil
end

--- Does this ViewPoint draw world items as soon as they're added, at any height (0.1.6+, known through the
--- bridge's reticle)? Then flights need no pool (F.VP_POOL) and no height clamp.
function F.viewpointDrawsNewItems()
    return F.viewpointSway() ~= nil
end

--- The highest a flight is drawn in ViewPoint's view (metres over its floor), or nil (no limit: not its view).
--- ViewPoint 0.1.6 draws a world item up to one floor over its square, not above (checked on the Deck,
--- 2026-10-11: 3.0 m drawn, 3.5 m not); older versions use the pool and its own F.VP_POOL.maxH.
function F.viewpointDrawMaxH(player)
    if not F.VP_DRAW_TOP then return nil end
    if not (F.viewpointDrawsNewItems() and F.viewpointView(player or getPlayer())) then return nil end
    return F.FLIGHT_VIS.levelH * F.VP_DRAW_TOP
end
-- No limit (0.9.4): checked on the Deck 2026-10-12 (Modern + Solas, and Vanilla), ViewPoint draws a flying
-- arrow at any height (6.4 m over a 6.5 m dip, 12 m slow passes, straight up: tools/debug_arrows.lua). The
-- 2026-10-11 "3.0 m drawn, 3.5 m not" was an earlier ViewPoint. Floors, if a version needs a cap again.
F.VP_DRAW_TOP = nil

--- The world point under ViewPoint's freed cursor, or nil (its camera is looking, or no ViewPoint)
function F.viewpointCursorPoint()
    if not F.viewpointLoaded() then return nil end
    if F.oldPointOverhead() then return nil end     -- (overhead: F.viewpointDot is the cursor, with its height)
    local ok, x, y = pcall(function() return Viewpoint.Mouse.worldX(), Viewpoint.Mouse.worldY() end)
    if ok and x and y then return x, y end
    return nil
end

--- Is this local player looking through ViewPoint's camera rather than the iso view? With the bridge,
--- ViewPoint's own "view on" flag (View.enabled), for mouse and controller alike. Without it (mouse only):
--- a freed cursor reports a world point, and its camera keeps the mouse at the screen centre. A
--- controller player without the bridge isn't recognised (nothing in ViewPoint's Lua API tells).
function F.viewpointView(player)
    if not (F.viewpointLoaded() and player and player:isLocalPlayer()) then return false end
    local pad = player.getJoypadBind and player:getJoypadBind() ~= -1
    local C = bridge()
    if C and C.viewOn then
        local ok, v = pcall(C.viewOn)
        if ok and v ~= nil then return v == true end
    end
    if pad then return false end
    if F.viewpointCursorPoint() then return true end
    if C and C.captured then
        local ok, v = pcall(C.captured)
        if ok and v ~= nil then return v == true end
    end
    local core = getCore()
    return math.abs(getMouseX() - math.floor(core:getScreenWidth() / 2)) <= 2
        and math.abs(getMouseY() - math.floor(core:getScreenHeight() / 2)) <= 2
end

local function onGround(z) return F.onGround(z) end       -- (shared/Fletcher/Projectile.lua)

-- The area a pick looks in (0.9.2): only what's there is a candidate, and only its squares are searched for
-- archery targets (searching every square in range was ~2000 squares, 8 ms a frame while aiming).
--   { kind = "line", x, y, fx, fy, len, halfW }: a corridor along a line;  { kind = "point", x, y, r }
-- F.VP_FULL_SCAN = true (tests): the old full search, for comparison.
F.VP_AREA_MARGIN = 1.5      -- tiles added around an area (the widest body: an animal's radius)
local function inArea(a, x, y)
    if not a then return true end
    local vx, vy = x - a.x, y - a.y
    if a.kind == "point" then return math.abs(vx) <= a.r and math.abs(vy) <= a.r end
    local along = vx * a.fx + vy * a.fy
    return along >= -1 and along <= a.len + 1 and math.abs(vx * a.fy - vy * a.fx) <= a.halfW
end
F.viewpointAreaSquares = function(a, z) return F.areaSquaresImpl(a, z) end      -- (tests, benchmarks)
local function areaSquares(a, z)
    local cell, out, seen = getCell(), {}, {}
    local function addSq(x, y)
        local gx, gy = math.floor(x), math.floor(y)
        local key = gx * 65536 + gy
        if seen[key] then return end
        seen[key] = true
        local sq = cell:getGridSquare(gx, gy, z)
        if sq then out[#out + 1] = sq end
    end
    if a.kind == "point" then
        for gx = math.floor(a.x - a.r), math.floor(a.x + a.r) do
            for gy = math.floor(a.y - a.r), math.floor(a.y + a.r) do addSq(gx, gy) end
        end
        return out
    end
    -- the corridor is a rectangle: for each column of squares it crosses, the rows it covers there
    local px, py = -a.fy, a.fx
    local sx, sy = a.x - a.fx, a.y - a.fy                       -- (from 1 tile behind ...)
    local ex, ey = a.x + a.fx * (a.len + 1), a.y + a.fy * (a.len + 1)   -- (... to 1 past the end)
    local w = a.halfW
    local cx = { sx + px * w, ex + px * w, ex - px * w, sx - px * w }
    local cy = { sy + py * w, ey + py * w, ey - py * w, sy - py * w }
    local minX, maxX = math.min(cx[1], cx[2], cx[3], cx[4]), math.max(cx[1], cx[2], cx[3], cx[4])
    for gx = math.floor(minX), math.floor(maxX) do
        local x0, x1 = gx, gx + 1
        local lo, hi
        for i = 1, 4 do
            local j = i % 4 + 1
            local ax, ay, bx, by = cx[i], cy[i], cx[j], cy[j]
            if ax >= x0 and ax <= x1 then lo = math.min(lo or ay, ay); hi = math.max(hi or ay, ay) end
            if ax ~= bx then
                local t = (x0 - ax) / (bx - ax)                     -- (both strip edges, unrolled: no table)
                if t >= 0 and t <= 1 then
                    local yy = ay + (by - ay) * t
                    lo = math.min(lo or yy, yy); hi = math.max(hi or yy, yy)
                end
                t = (x1 - ax) / (bx - ax)
                if t >= 0 and t <= 1 then
                    local yy = ay + (by - ay) * t
                    lo = math.min(lo or yy, yy); hi = math.max(hi or yy, yy)
                end
            end
        end
        if lo then
            for gy = math.floor(lo), math.floor(hi) do
                local sq = cell:getGridSquare(gx, gy, z)
                if sq then out[#out + 1] = sq end
            end
        end
    end
    return out
end

F.areaSquaresImpl = areaSquares

-- The archery targets in an area (or within range of the shooter): { wo, sq, x, y }, kept F.VP_TARGET_MS while the
-- area stays put (a line: within 0.25 tile and 0.01 of its direction). squares: the area's squares if already read.
F.VP_TARGET_MS = 300
local vpTargetMemo = {}
local function vpTargetsIn(area, z, sx, sy, range, squares)
    local now = getTimestampMs()
    local m = vpTargetMemo
    local kind = area and area.kind or "all"
    local ax, ay = area and area.x or sx, area and area.y or sy
    local fx, fy, len, hw = area and area.fx or 0, area and area.fy or 0, area and (area.len or area.r) or range, area and area.halfW or 0
    if m.list and m.kind == kind and m.z == z and now - m.t < F.VP_TARGET_MS and math.abs(m.x - ax) < 0.25 and math.abs(m.y - ay) < 0.25
        and math.abs(m.fx - fx) < 0.01 and math.abs(m.fy - fy) < 0.01 and m.len == len and m.hw == hw and not F.VP_FULL_SCAN then
        return m.list
    end
    if not squares then
        if area then
            squares = areaSquares(area, z)
        else
            squares = {}
            local cell, R = getCell(), math.ceil(range) + 2
            for dx = -R, R do for dy = -R, R do
                local sq = cell:getGridSquare(math.floor(sx) + dx, math.floor(sy) + dy, z)
                if sq then squares[#squares + 1] = sq end
            end end
        end
    end
    local list = {}
    for _, sq in ipairs(squares) do
        local targets = F.squareTargets(sq)
        for i = 1, #targets do
            local wo = targets[i].wo
            local x, y = sq:getX() + wo:getOffX(), sq:getY() + wo:getOffY()
            if inArea(area, x, y) then list[#list + 1] = { wo = wo, sq = sq, x = x, y = y } end
        end
    end
    m.list, m.kind, m.z, m.t, m.x, m.y, m.fx, m.fy, m.len, m.hw = list, kind, z, now, ax, ay, fx, fy, len, hw
    return list
end
F.viewpointTargetsReset = function() vpTargetMemo.list = nil end       -- (tests: a bale placed just now)

--- Everything a shot could go for near the shooter: { o, x, y, r = radius (tiles), top = height (m) }.
--- area (optional): only in it (see above)
function F.viewpointCandidates(shooter, range, area)
    if F.VP_FULL_SCAN then area = nil end
    local P = F.PROJ
    local sx, sy, z = shooter:getX(), shooter:getY(), math.floor(shooter:getZ())
    local out = {}
    local function add(o, x, y, oz, r, top)
        if math.floor(oz) == z and IsoUtils.DistanceTo(x, y, sx, sy) <= range + 3 then
            table.insert(out, { o = o, x = x, y = y, r = r, top = top })
        end
    end
    local list = getCell():getZombieList()
    local squares
    if area and list:size() > P.pickScanMax then
        -- a crowd: the zombies on the area's own squares (as F.cursorTarget's square window above F.PROJ.pickScanMax;
        -- F.VP_AREA_MARGIN covers a square that lags a step behind), not a walk of every zombie loaded, every frame
        squares = areaSquares(area, z)
        for _, sq in ipairs(squares) do
            local mo = sq:getMovingObjects()
            for i = 0, mo:size() - 1 do
                local o = mo:get(i)
                if instanceof(o, "IsoZombie") and not o:isDead() then
                    local ox, oy = o:getX(), o:getY()
                    if inArea(area, ox, oy) then add(o, ox, oy, o:getZ(), P.pickWidth, onGround(o) and P.proneTop or P.bodyTop) end
                end
            end
        end
    else
        for i = 0, list:size() - 1 do
            local o = list:get(i)
            if not o:isDead() then
                local ox, oy = o:getX(), o:getY()
                if inArea(area, ox, oy) then         -- (before the ground check: that's several calls)
                    add(o, ox, oy, o:getZ(), P.pickWidth, onGround(o) and P.proneTop or P.bodyTop)
                end
            end
        end
    end
    local animals = getCell().getAnimals and getCell():getAnimals()
    for i = 0, (animals and animals:size() or 0) - 1 do
        local an = animals:get(i)
        if not an:isDead() and inArea(area, an:getX(), an:getY()) then
            local r, top = F.animalShape(an)
            add(an, an:getX(), an:getY(), an:getZ(), r, top)
        end
    end
    for _, p in ipairs(F.otherPlayers(shooter)) do
        if not p:isDead() and inArea(area, p:getX(), p:getY()) then add(p, p:getX(), p:getY(), p:getZ(), P.pickWidth, P.bodyTop) end
    end
    if F.TARGET then
        -- (archery targets don't move: the area's squares are looked through again when the area moves or after
        -- F.VP_TARGET_MS, not every frame; a bale picked up is checked off here)
        local tl = vpTargetsIn(area, z, sx, sy, range, squares)
        for i = 1, #tl do
            local e = tl[i]
            if e.sq:getWorldObjects():contains(e.wo) then add(e.wo, e.x, e.y, z, math.max(F.TARGET.w, F.TARGET.d) / 2, F.TARGET.top) end
        end
    end
    return out
end

--- Where on a candidate the assist aims (metres up)
local function aimHeight(c)
    return math.max(0.05, c.top * F.VP_ASSIST.torso)
end

--- The archer's eye height (metres over its floor)
function F.viewpointEyeH(shooter)
    if F.VP_SIGHT.eyeH then return F.VP_SIGHT.eyeH end
    local ok, z = pcall(function() return shooter:getAimOriginPosZ() end)
    if ok and z then return math.max(0.5, (z - math.floor(shooter:getZ())) * F.FLIGHT_VIS.levelH) end
    return 1.5
end

--- The line of sight from the bridge: { x, y, fx, fy (unit, flat), eyeH, tanP } or nil
function F.viewpointSight(shooter)
    local yaw, pitch = F.viewpointCamera()
    if not yaw then return nil end
    if F.VP_SIGHT.reticle then
        local r, u = F.viewpointSway()
        if r then yaw, pitch = yaw + r, pitch + u end
    end
    -- the same line again this tick (the aim mark asks twice a frame): the kept one, with its ground point
    -- (groundAt, kept in it: over terrain the costly part)
    local tick = F.tickCount or 0
    local c = F.vpSightCache
    if c and c.tick == tick and c.shooter == shooter and c.yaw == yaw and c.pitch == pitch
        and c.x == shooter:getX() and c.y == shooter:getY() then
        return c.s
    end
    -- (the camera's yaw, not the character's facing: they match in first person, but over the shoulder
    -- ViewPoint turns the body a few degrees off the crosshair, and the facing missed by ~0.6 tiles at 9)
    local s = { x = shooter:getX(), y = shooter:getY(), fx = math.cos(yaw), fy = math.sin(yaw),
                eyeH = F.viewpointEyeH(shooter), tanP = math.tan(pitch), pitch = pitch }
    -- over ViewPoint's terrain the ground along the line isn't at the archer's feet (F.flightTerrain)
    local terrain = F.flightTerrain and F.flightTerrain(shooter)
    s.g0 = terrain and terrain(s.x, s.y)
    if s.g0 then s.terrain = terrain end
    F.vpSightCache = { tick = tick, shooter = shooter, yaw = yaw, pitch = pitch, x = s.x, y = s.y, s = s }
    return s
end

--- The ground at (x, y) relative to the ground under the archer, as ViewPoint draws it (metres: higher +,
--- lower -; 0 on the game's flat ground)
local function sightDrop(s, x, y)
    if not s.terrain then return 0 end
    local g = s.terrain(x, y)
    return g and (g - s.g0) or 0
end
F.VP_SIGHT_GROUND = { step = 2.0, reach = 60 }   -- tiles: how the line is followed over terrain, and how far

--- How far along the line of sight it meets the ground (tiles), or nil (it doesn't: level, looking up, or
--- over terrain farther than F.VP_SIGHT_GROUND.reach). Over ViewPoint's terrain the line is followed against
--- the ground as drawn (down a slope it meets it farther away, up one nearer, and even looking up).
local function groundAt(s)
    if s.groundAt ~= nil then return s.groundAt or nil end
    local out
    if not s.terrain then
        out = s.tanP < -1e-4 and s.eyeH / -s.tanP or nil
    else
        local G, prevT, prevH = F.VP_SIGHT_GROUND, 0, s.eyeH
        local t = G.step
        while t <= G.reach do
            local h = s.eyeH + t * s.tanP - sightDrop(s, s.x + s.fx * t, s.y + s.fy * t)
            if h <= 0 then out = prevT + (t - prevT) * prevH / math.max(1e-6, prevH - h); break end
            prevT, prevH, t = t, h, t + G.step
        end
    end
    s.groundAt = out or false
    return out
end
F.viewpointSightGround = groundAt               -- (tests)

--- The first candidate the line of sight passes through (within F.VP_SIGHT's slack), and the height it
--- crosses it at; nil if nothing is on the line before it meets the ground
function F.viewpointSightTarget(shooter, range, s)
    local S = F.VP_SIGHT
    local tanSide, tanUp = math.tan(math.rad(S.side)), math.tan(math.rad(S.up))
    local ground = groundAt(s)
    local best, bestAlong, bestH
    local len = range + 3
    local area = { kind = "line", x = s.x, y = s.y, fx = s.fx, fy = s.fy, len = len,
                   halfW = len * tanSide + F.VP_AREA_MARGIN }
    for _, c in ipairs(F.viewpointCandidates(shooter, range, area)) do
        local vx, vy = c.x - s.x, c.y - s.y
        local along = vx * s.fx + vy * s.fy
        if along >= S.minAlong and along <= range + 3 and (not ground or along - c.r <= ground) then
            local side = math.abs(vx * s.fy - vy * s.fx)
            if side <= c.r + along * tanSide then
                -- the line's height where it reaches the body (its near face), with the slack
                local at = math.max(S.minAlong, along - c.r * 0.5)
                local h = s.eyeH + at * s.tanP - sightDrop(s, c.x, c.y)     -- (over its own ground)
                local slack = at * tanUp
                if h >= -slack and h <= c.top + slack and (not bestAlong or along < bestAlong) then
                    best, bestAlong = c, along
                    bestH = math.max(0.05, math.min(c.top - 0.05, h))
                end
            end
        end
    end
    return best, bestH
end

--- The candidate nearest the shooter's line of sight (its facing), or nil. Anything whose body
--- touches the cone counts; the one whose centre is the fewest degrees off the line wins (so a zombie
--- just behind a wide bale is still the one picked when the crosshair is on the zombie).
function F.viewpointAssistTarget(shooter, range)
    local A = F.VP_ASSIST
    local fwd = shooter:getForwardDirection()
    local fx, fy = fwd:getX(), fwd:getY()
    local sx, sy = shooter:getX(), shooter:getY()
    local tanA = math.tan(math.rad(A.angle))
    local best, bestAng
    local len = range + 3
    local area = { kind = "line", x = sx, y = sy, fx = fx, fy = fy, len = len,
                   halfW = math.max(A.near, len * tanA) + F.VP_AREA_MARGIN }
    for _, c in ipairs(F.viewpointCandidates(shooter, range, area)) do
        local vx, vy = c.x - sx, c.y - sy
        local along = vx * fx + vy * fy
        if along >= A.minAlong and along <= range + 3 then
            local side = math.abs(vx * fy - vy * fx)
            if side <= math.max(A.near, along * tanA) + c.r then
                local ang = math.atan2(side, along)
                if not bestAng or ang < bestAng - 1e-4 or (math.abs(ang - bestAng) <= 1e-4 and along < best.along) then
                    best, bestAng = c, ang
                    best.along = along
                end
            end
        end
    end
    return best
end

--- F.cursorTarget in ViewPoint's view: (true, target, height) or false (not in its view: iso picking)
function F.viewpointAim(shooter, range)
    if not F.viewpointView(shooter) then return false end
    local px, py
    if shooter:getJoypadBind() == -1 then px, py = F.viewpointCursorPoint() end
    if px then
        local best, bestD
        local area = { kind = "point", x = px, y = py, r = F.VP_ASSIST.cursorPick + F.VP_AREA_MARGIN }
        for _, c in ipairs(F.viewpointCandidates(shooter, range, area)) do
            local d = IsoUtils.DistanceTo(c.x, c.y, px, py) - c.r
            if d <= F.VP_ASSIST.cursorPick and (not bestD or d < bestD) then best, bestD = c, d end
        end
        if best then return true, best.o, aimHeight(best) end
        return true, nil, nil
    end
    if F.viewpointDot(shooter) then return true, nil, nil end      -- (the dot: F.viewpointAimPoint / Height)
    local overhead = F.oldPointOverhead()
    local s = not overhead and F.viewpointSight(shooter)       -- (overhead: the look is the camera's, not the aim)
    if s then
        local c, h = F.viewpointSightTarget(shooter, range, s)
        if c then return true, c.o, h end
        return true, nil, nil
    end
    local c = F.viewpointAssistTarget(shooter, range)
    if c then return true, c.o, aimHeight(c) end
    return true, nil, nil
end

--- F.aimPoint in ViewPoint's view: the point under a freed cursor; with the bridge, the ground point
--- looked at (if it is within the bow's range) or the line of sight at the bow's range; else straight
--- ahead at the bow's range. nil: not its view.
function F.viewpointAimPoint(shooter, range)
    if not F.viewpointView(shooter) then return nil end
    local px, py
    if shooter:getJoypadBind() == -1 then px, py = F.viewpointCursorPoint() end
    if px then return px, py end
    local dot = F.viewpointDot(shooter)
    if dot then return dot.x, dot.y end
    local s = not F.oldPointOverhead() and F.viewpointSight(shooter)
    local d = range
    if s then
        local g = groundAt(s)
        if g and g < range * F.PROJ.maxRangeMul then d = math.max(F.VP_SIGHT.minAlong, g) end
        return s.x + s.fx * d, s.y + s.fy * d
    end
    local fwd = shooter:getForwardDirection()
    return shooter:getX() + fwd:getX() * d, shooter:getY() + fwd:getY() * d
end

--- Looking up at open sky in ViewPoint's view (no dot, no cursor point, and the line of sight meets no ground
--- within reach): the camera's pitch (radians, up +), else nil. F.newProjectile launches at it, up to
--- F.PROJ.maxPitch: the shot goes where you look, instead of the line of sight's height at the bow's range,
--- capped at F.VP_SIGHT.farH (6 m), which held every shot at the sky to about 12 degrees (#36).
function F.viewpointSkyPitch(shooter)
    if not F.viewpointView(shooter) then return nil end
    if shooter:getJoypadBind() == -1 and F.viewpointCursorPoint() then return nil end
    if F.viewpointDot(shooter) or F.oldPointOverhead() then return nil end
    local s = F.viewpointSight(shooter)
    if not s or s.tanP <= 0 or groundAt(s) then return nil end
    return math.atan(s.tanP)
end

--- With the bridge, the height (m) the line of sight is at over (tx, ty): the shot with nothing hit
--- crosses it there (on the ground where it looks down at it). nil: no bridge or not ViewPoint's view.
--- The dot's height is over the ground at the dot; the line's (second value true) over the archer's.
--- Third value: the level the dot is on, when it's below the archer's floor (from upstairs, a zombie in
--- the yard): the height is then over that level's floor, and the shot allows for the drop (#34).
F.VP_BELOW_EPS = 0.25      -- (m under the archer's floor that still counts as on it: ViewPoint's terrain)
function F.viewpointAimHeight(shooter, tx, ty)
    if not F.viewpointView(shooter) then return nil end
    if shooter:getJoypadBind() == -1 and F.viewpointCursorPoint() then return nil end
    local dot = F.viewpointDot(shooter)
    if dot then
        -- the dot's height is over the archer's floor: one or more floors down it is negative (it was
        -- clamped to 0, so every shot at a zombie below flew at the roof's own height, over its head)
        if dot.h >= -F.VP_BELOW_EPS then return math.max(0, dot.h) end
        local levelH = F.FLIGHT_VIS.levelH
        local down = math.ceil(-dot.h / levelH - 1e-6)
        return math.max(0, dot.h + down * levelH), nil, (dot.z or math.floor(shooter:getZ())) - down
    end
    if F.oldPointOverhead() then return nil end     -- (no cursor point: the usual aim height ahead)
    local s = F.viewpointSight(shooter)
    if not s then return nil end
    local d = IsoUtils.DistanceTo(tx, ty, s.x, s.y)
    -- (over the archer's ground; no lower than the ground there, which over terrain may be below it)
    return math.max(sightDrop(s, tx, ty), math.min(F.VP_SIGHT.farH, s.eyeH + d * s.tanP)), true
end

--[[
    Arrows in flight in ViewPoint's view. Fletcher draws a flight as a copy of the arrow dropped on the
    square under it and moved every tick (client/Fletcher/Flight.lua); ViewPoint only picks a new world
    item up when it next rebuilds that part of the world (1-3 s, and only if the square is in view), so
    such an arrow was never drawn. An item it already knows is drawn wherever its offsets put it, every
    frame. So a pool of display-only items (an arrow and its streak per slot) waits under the floor of
    the player's square, added there while the camera can see it; a flight takes a slot that is old
    enough to be known, moves it in place, and gives it back when it lands. No free slot (or no
    ViewPoint): the usual drawing. The pool is local: never sent, so other players never see it
    (tests/mp_vp_pool.lua: the server's changes to its square leave it alone; a chunk reload removes
    it, and it's built again). After a walk a new pool is built and takes over once it's known.
    ViewPoint 0.1.6 draws new items at once, up to one floor up (checked on the Deck, 2026-10-11): with it
    (F.viewpointDrawsNewItems) there is no pool, only the usual drawing, held under that (F.viewpointDrawMaxH).
]]

require "ISUI/ISInventoryPage"

F.VP_POOL = {
    size = 4,           -- flights at once (own, other players', traps); more use the usual drawing
    settleMs = 3500,    -- a pool this young isn't used yet (ViewPoint hasn't picked it up)
    regrid = 3,         -- tiles from the pool's square before a new one is built where the player is
    parkZ = -0.5,       -- parked under the floor (floors)
    maxH = 1.32,        -- drawn no higher than this (metres over the floor): ViewPoint 0.1.5 doesn't draw a
                        -- world item more than about 0.45 of a floor (1.35 m) up, at any distance (measured
                        -- on the Deck, 2026-10-09). Only the look: the flight keeps its real height.
    streakFrom = 5,     -- the streak shows once the arrow is this many tiles out (closer, its near end is
                        -- at the camera: a thick white beam; the arrow alone shows there)
    checkMs = 250,
    arrow = "Fletcher.FlightArrow",
}

local function slotItems(s) return { s.arrow, s.streak } end

local function clearPool(pool)
    if not pool then return end
    for _, s in ipairs(pool.slots) do
        for _, it in ipairs(slotItems(s)) do
            local wo = it:getWorldItem()
            local sq = wo and wo:getSquare()
            if sq then pcall(function() sq:removeWorldObject(wo) end) end
        end
    end
end

local function park(pool, s)
    for _, it in ipairs(slotItems(s)) do
        local wo = it:getWorldItem()
        if wo then wo:setOffX(pool.ox); wo:setOffY(pool.oy); wo:setOffZ(F.VP_POOL.parkZ) end
    end
end

local function intact(pool)
    local list = pool.sq:getWorldObjects()
    for _, s in ipairs(pool.slots) do
        for _, it in ipairs(slotItems(s)) do
            local wo = it:getWorldItem()
            if not (wo and list:contains(wo)) then return false end
        end
    end
    return true
end

local function inUse(pool)
    for _, s in ipairs(pool.slots) do if s.flight then return true end end
    return false
end

local function ready(pool, now)
    return pool ~= nil and (now or getTimestampMs()) - pool.born >= F.VP_POOL.settleMs
end

--- A new pool under the player's square (not yet in use: F.vpPoolNext until it is known)
function F.viewpointPoolBuild(player)
    local sq = player and player:getCurrentSquare()
    if not sq then return nil end
    local V, P = F.FLIGHT_VIS, F.VP_POOL
    local pool = { sq = sq, born = getTimestampMs(), slots = {},
                   ox = player:getX() - sq:getX(), oy = player:getY() - sq:getY() }
    for _ = 1, P.size do
        local s = { arrow = instanceItem(P.arrow), streak = instanceItem(V.streak or "Fletcher.FlightStreak") }
        s.streak:setWorldScale(V.streakScale)
        for _, it in ipairs(slotItems(s)) do
            it:getModData().fl_vpPool = true
            sq:AddWorldInventoryItem(it, pool.ox, pool.oy, P.parkZ, false)
        end
        table.insert(pool.slots, s)
    end
    return pool
end

--- Remove every pool (the view went back to iso; tests)
function F.viewpointPoolClear()
    clearPool(F.vpPool); clearPool(F.vpPoolNext)
    F.vpPool, F.vpPoolNext = nil, nil
end

--- Keep the pool (every F.VP_POOL.checkMs): built while ViewPoint's view is on, rebuilt after a walk or a
--- chunk reload (the new one takes over once it's known and no flight uses the old one), gone in iso.
function F.viewpointPoolTick()
    local now = getTimestampMs()
    if F.vpPoolCheckAt and now < F.vpPoolCheckAt then return end
    F.vpPoolCheckAt = now + F.VP_POOL.checkMs
    local player = getPlayer()
    local on = player and not player:isDead() and F.viewpointView(player) and not F.viewpointDrawsNewItems()
    local pool, nextPool = F.vpPool, F.vpPoolNext
    if not on then
        if not (pool and inUse(pool)) then F.viewpointPoolClear() end
        return
    end
    if pool and not intact(pool) and not inUse(pool) then clearPool(pool); F.vpPool, pool = nil, nil end
    if nextPool and not intact(nextPool) then clearPool(nextPool); F.vpPoolNext, nextPool = nil, nil end
    local far = pool and (math.floor(player:getZ()) ~= pool.sq:getZ()
        or IsoUtils.DistanceTo(player:getX(), player:getY(), pool.sq:getX() + 0.5, pool.sq:getY() + 0.5) > F.VP_POOL.regrid)
    if (not pool or far) and not nextPool then
        F.vpPoolNext = F.viewpointPoolBuild(player)
        nextPool = F.vpPoolNext
    end
    if nextPool and ready(nextPool, now) and not (pool and inUse(pool)) then
        clearPool(pool)
        F.vpPool, F.vpPoolNext = nextPool, nil
    end
end

--- A flight starting (Flight.lua): take a free slot of a known pool for its drawing. Fills f.vis with
--- the slot's pieces (the arrow's model set to `arrowType`, the streak's to `streakType`). False: no
--- ViewPoint view or no free slot (the usual drawing).
function F.viewpointPoolTake(f, arrowType, streakType)
    local pool = F.vpPool
    if F.viewpointDrawsNewItems() then return false end      -- (0.1.6+: the usual drawing shows)
    if not (ready(pool) and F.viewpointView(getPlayer())) then return false end
    for _, s in ipairs(pool.slots) do
        if not s.flight then
            local sm = getScriptManager()
            local a = arrowType and sm:FindItem(arrowType)
            local am = a and a:getWorldStaticModel()
            if am then s.arrow:setWorldStaticModel(am) end
            local st = streakType and sm:FindItem(streakType)
            local stm = st and st:getWorldStaticModel()
            if stm then s.streak:setWorldStaticModel(stm) end
            s.flight = f
            f.vpSlot = s
            f.vis = { { item = s.arrow, pooled = s, pool = pool } }
            if F.FLIGHT_VIS.streak and F.trailsOn() then
                table.insert(f.vis, { item = s.streak, turn = F.FLIGHT_VIS.streakYaw, pooled = s, pool = pool })
            end
            return true
        end
    end
    return false
end

--- Draw one pooled piece at (x, y, level z, h metres up), turned to yaw / pitch (Flight.lua's visPlace)
function F.viewpointPoolPlace(v, x, y, z, h, yaw, pitch)
    local wo = v.item:getWorldItem()
    local sq = v.pool.sq
    if not wo then return end
    local f = v.pooled.flight
    local start = type(f) == "table" and f.path and f.path[1]
    if v.turn and start and IsoUtils.DistanceTo(x, y, start.x, start.y) < F.VP_POOL.streakFrom then
        wo:setOffX(v.pool.ox); wo:setOffY(v.pool.oy); wo:setOffZ(F.VP_POOL.parkZ)   -- (streak: not yet)
        return
    end
    local maxH = F.VP_POOL.maxH
    if h > maxH then h, pitch = maxH, 0 end         -- (above ViewPoint's limit: drawn level at it)
    F.flightTurn(v.item, yaw, pitch)                -- (Flight.lua: X rotation is the pitch)
    wo:setOffX(x - sq:getX())
    wo:setOffY(y - sq:getY())
    wo:setOffZ((z - sq:getZ()) + math.max(0, h / F.FLIGHT_VIS.levelH))
end

--- A pooled flight is over: its slot goes back under the floor
function F.viewpointPoolRelease(v)
    local s = v.pooled
    if not s or not s.flight then return end
    s.flight = nil
    park(v.pool, s)
end

--- Pool items never show in the inventory's floor list
function F.viewpointPoolHide(page)
    local fc = ISInventoryPage.GetFloorContainer(page.player)
    if not fc then return end
    for _, pool in ipairs({ F.vpPool, F.vpPoolNext }) do
        for _, s in ipairs(pool and pool.slots or {}) do
            for _, it in ipairs(slotItems(s)) do
                if fc:contains(it) then fc:Remove(it) end
            end
        end
    end
end

-- (run from vanilla's OnRefreshInventoryWindowContainers "end", the last line of refreshBackpacks:
-- client/Fletcher/FletchLookRefresh.lua. It was a refreshBackpacks wrapper, which inventory UI mods replace.)

-- (run by shared/Fletcher/Tick.lua's one OnTick)

return F
