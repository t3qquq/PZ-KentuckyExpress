--[[
    Fletcher: arrows in flight (single player, F.projectileMode). client/Fletcher/Arrows.lua hands
    each shot to F.launchProjectile; every tick each flight advances (shared/Fletcher/Projectile.lua)
    and its arrow is drawn: a copy of the arrow item on the ground layer of the square it is over,
    moved with offsets (height in floors) and turned along its path, with a slim fading streak
    behind it (an arrow is a few pixels: alone it vanishes at 40 tiles a second), and a thin trail
    laid along its path that fades away piece by piece (FLIGHT_VIS.trailLife), so the whole shot shows
    for a moment; a lit fire arrow leaves smoke. Models: animation/scripts/flight_streak.py. Never
    synced; removed when it lands (the trail a moment later); any left in a save go when they load. (World items can't take a highlight colour: it's always the cyan outline.)
    The real arrow (stuck, dropped, broken) comes from F.finishProjectile.
]]

require "Fletcher/Core"
require "Fletcher/Projectile"
local F = Fletcher

F.flights = F.flights or {}
F.FLIGHT_VIS = {
    levelH = 3.0,       -- metres per floor (world item height offsets are in floors; a 1.8 m body is
                        -- about 0.6 of one on screen)
    yawOffset = 90,     -- the ground model runs along +z from its nock: +90 turns it onto the heading
    pitchSign = 1,
    arrowLen = 0.42,    -- the model's pivot is the nock: drawn this far behind the simulated tip (F.ARROW_LEN)
    streak = "Fletcher.FlightStreak",    -- a slim fading streak behind it (alone, an arrow is a few pixels)
    streakYaw = 180,    -- its model runs forward from the pivot like the arrow's: turned round to trail
    streakScale = 1.5,  -- 3.6 m long, 2 cm thick at the arrow, solid for its first quarter then fading
    trail = true,       -- a thin line along the arrow's true path, drawn on screen (F.drawTrails)
    trailColor = { 0.95, 0.95, 0.93 },       -- (a lit fire arrow: trailSmoke)
    trailSmoke = { 0.42, 0.40, 0.37 },
    trailAlpha = 0.55,
    trailWidth = 1.6,   -- pixels at zoom 1 (thinner zoomed out)
    trailStart = 0.6,   -- tiles from the bow before it shows
    trailLife = 700,    -- ms each stretch shows after the arrow passed it (it fades out from the bow end)
    show = true,
    crowd = 3,          -- more flights than this at once: no streaks, and each arrow is re-placed every other tick
    slowFrameMs = 30,   -- a frame slower than this (under ~33 fps): the arrow is re-placed every other tick, streak
                        -- kept. Each placing re-renders the chunk's image: on a Mac in town +15-25 ms a frame for the
                        -- flight's 8 frames, the "stutter on release" (Workshop, 2026-10-19), half of it every other tick
                        -- (each placement takes the item off its square and puts it back: two chunk re-renders)
    overLimit = "hide", -- ViewPoint's view, higher than it can draw (F.viewpointDrawMaxH): "hide" the arrow, or
                        -- "level" (held at the limit: over a dip it follows the ground)
    -- highlight = true: outline the arrow (finding it in stills)
}

-- one drawn piece (the arrow or its streak): { item, wo, sq }
local function removeFrom(sq, wo) sq:removeWorldObject(wo) end
local function visRemove(v)
    if v.pooled then if F.viewpointPoolRelease then F.viewpointPoolRelease(v) end return end   -- (Viewpoint.lua)
    -- (removeWorldObject re-renders the chunk level itself: an invalidateRenderChunkLevel here as well drew it twice)
    if v.wo and v.sq then pcall(removeFrom, v.sq, v.wo) end
    v.wo, v.sq = nil, nil
end

--- Turn a flight piece: heading yaw (degrees) and pitch (degrees, the path's climb), tilted about the piece's
--- OWN sideways axis. The game turns a world item by its X, Z and Y rotations about FIXED axes (Rx . Ry . Rz:
--- X about the world's east-west axis, Z the heading, Y a roll): setting heading as Z and pitch as X tilted
--- north-south flights (nose-up flying south, nose-DOWN flying north) and only rolled east-west ones (they flew
--- level). Seen on the Deck, 2026-10-13 (#36 testing): frozen 45-degree climbs heading N / E / S / W. So the
--- wanted turn, the heading then a pitch about the piece's own axis (Ry(h) . Rx(-p): the south case, which
--- drew right), is rewritten as the game's X, Z and Y.
function F.flightTurn(item, yaw, pitch)
    local h, q = math.rad(yaw), math.rad(-pitch)
    local ch, sh, cq, sq = math.cos(h), math.sin(h), math.cos(q), math.sin(q)
    -- T = Ry(h) . Rx(q) = [[ch, sh sq, sh cq], [0, cq, -sq], [-sh, ch sq, ch cq]]; as Rx(a) . Ry(b) . Rz(c):
    -- sin b = T[0][2], a = atan2(-T[1][2], T[2][2]), c = atan2(-T[0][1], T[0][0])
    local b = math.asin(math.max(-1, math.min(1, sh * cq)))
    local a = math.atan2(sq, ch * cq)
    local c = math.atan2(-sh * sq, ch)
    item:setWorldXRotation(math.deg(a))
    item:setWorldZRotation(math.deg(b))
    item:setWorldYRotation(math.deg(c))
end

local function visPlace(v, x, y, z, h, yaw, pitch)
    -- (the streak: turned round to trail, and tilted the other way: about its own axis, a turned-round piece
    -- needs the opposite pitch to lie back down the path behind a climbing arrow)
    if v.turn then yaw, pitch = yaw + v.turn, -pitch end
    if v.pooled then F.viewpointPoolPlace(v, x, y, z, h, yaw, pitch) return end   -- ViewPoint's pool: moved in place
    local maxH = F.viewpointDrawMaxH and F.viewpointDrawMaxH()
    if maxH and h > maxH then
        -- ViewPoint draws a moving item at most one floor over the ground under it. Held level at that
        -- height, an arc over a dip (a road between two hills) was drawn following the dip; hidden while
        -- it is higher, it shows leaving the bow and coming down onto its target (F.FLIGHT_VIS.overLimit)
        if F.FLIGHT_VIS.overLimit == "hide" then visRemove(v) return end
        h, pitch = maxH, 0
    end
    local sq = getCell():getGridSquare(math.floor(x), math.floor(y), z)
    if not sq then visRemove(v) return end
    -- world items are drawn into the chunk's cached image, which a moved or turned item doesn't
    -- refresh (setOffset + invalidateRenderChunkLevel left it undrawn): take it off and put it back
    -- every tick, which draws like any dropped item
    visRemove(v)
    sq:AddWorldInventoryItem(v.item, x - sq:getX(), y - sq:getY(), math.max(0, h / F.FLIGHT_VIS.levelH), false)
    -- turned AFTER it is added (adding an item puts its X and Y rotation back to 0), and tilted with the X
    -- rotation: the game draws a world item's X rotation as its pitch (Z: its heading, Y: a roll about its
    -- length). Up to 0.9.4 the tilt was set as Y, before adding: every arrow and streak flew level.
    F.flightTurn(v.item, yaw, pitch)
    v.wo, v.sq = v.item:getWorldItem(), sq
    if v.wo and F.FLIGHT_VIS.highlight then v.wo:setHighlighted(0, true, false) end
end

local function visualRemove(f)
    for _, v in ipairs(f.vis) do visRemove(v) end
end

local function visualUpdate(f)
    if not F.FLIGHT_VIS.show then return end
    local p = f.p
    local flat = math.sqrt(p.vx * p.vx + p.vy * p.vy)
    local speed = math.sqrt(flat * flat + p.vh * p.vh)
    local back = (F.ARROW_LEN and F.ARROW_LEN[f.family] or F.FLIGHT_VIS.arrowLen) / math.max(1e-6, speed)
    local x, y, h = p.x - p.vx * back, p.y - p.vy * back, p.h - p.vh * back
    local yaw = math.deg(math.atan2(p.vy, p.vx)) + F.FLIGHT_VIS.yawOffset
    local pitch = math.deg(math.atan2(p.vh, flat)) * F.FLIGHT_VIS.pitchSign
    -- many arrows up at once (rapid fire): the streaks go, and each arrow moves every other tick; a slow frame rate
    -- (the last frame took longer than slowFrameMs): every other tick too, streak kept
    local crowded = #F.flights > F.FLIGHT_VIS.crowd
    if crowded or (F.lastFrameMs or 0) > F.FLIGHT_VIS.slowFrameMs then
        f.visOdd = not f.visOdd
        if f.visOdd then return end
    end
    for _, v in ipairs(f.vis) do
        if crowded and v.turn and not v.pooled then visRemove(v) else visPlace(v, x, y, p.z, h, yaw, pitch) end
    end
end

-- The trail: each flight records its path (f.path: { x, y, h, d = distance flown, t = ms }) and
-- F.drawTrails draws it every frame as a thin line on screen, projected from the real 3D points, so it
-- follows the true arc and ends exactly where the arrow stopped: at a wall, a car, a target, or where
-- it first struck a wall it glanced off (p.impact; the bounce isn't drawn). Each stretch fades
-- F.FLIGHT_VIS.trailLife ms after the arrow passed it, so the line erodes from the bow end. Drawn on
-- the screen layer: it can show over a wall the path ran behind (arrows stop at walls, so rarely).
-- (Up to 0.5.3 the trail was world-item pieces: flat, laid per 2 tiles, sorted per square, so near
-- walls and cars they scattered; F.sweepFlightPieces still clears any left in old saves.)
F.trails = F.trails or {}
F.TRAIL_TYPES = { ["Fletcher.FlightTrail"] = true, ["Fletcher.FlightTrailFire"] = true,
                  ["Fletcher.FlightStreak"] = true, ["Fletcher.FlightStreakFire"] = true, ["Fletcher.FlightStreakFlare"] = true, ["Fletcher.FlareBurning"] = true, ["Fletcher.BlastFX"] = true,
                  ["Fletcher.FlightArrow"] = true }       -- (ViewPoint's flight pool, Viewpoint.lua)

--- Is a trail point inside a building the local player isn't in? The trail is drawn on the screen layer, over
--- everything: in the normal view an arrow through a window went on drawing its line over the building's walls
--- and roof, as if it had flown over it (owner, 2026-10-15). Such points aren't drawn (F.drawTrails).
function F.trailHidden(x, y, z, h)
    local lz = (z or 0) + math.floor(math.max(0, h or 0) / F.FLIGHT_VIS.levelH)
    local sq = getCell():getGridSquare(math.floor(x), math.floor(y), lz)
    local room = sq and sq:getRoom()
    if not room then return false end
    local P = getPlayer()
    local mine = P and P:getBuilding()
    return mine == nil or room:getBuilding() ~= mine
end

local function trailRecord(f, x, y, h)
    local path = f.path
    if f.trailDone then return end
    local last = path[#path]
    local dx, dy = x - last.x, y - last.y
    -- (z: the floor the height is over; it changes when an arrow from upstairs drops past the building)
    local z = f.p and f.p.z
    -- (inside a building or not: looked up again only when the point is over another square or floor)
    local key = math.floor(x) * 65536 + math.floor(y) + ((z or f.trail.z) + math.floor(math.max(0, h or 0) / F.FLIGHT_VIS.levelH)) * 1e10
    if key ~= f.hidKey then f.hidKey, f.hid = key, F.trailHidden(x, y, z or f.trail.z, h) end
    table.insert(path, { x = x, y = y, h = h, z = z, d = last.d + math.sqrt(dx * dx + dy * dy), t = getTimestampMs(),
                         hid = f.hid })
end

--- the flight is over (or glanced off a wall): its trail ends at (x, y, h)
local function trailEnd(f, x, y, h)
    if f.trailDone then return end
    trailRecord(f, x, y, h)
    f.trailDone = true
end

--- every trail gone now (tests)
function F.clearTrails() F.trails = {} end

--- The player's Mod Options "Show arrow trails" (on by default): off, no streak behind a flying arrow and
--- no trail line (#16). Only the look: flights, hits and multiplayer are the same. F.TRAILS_OFF: tests.
function F.trailsOn()
    if F.TRAILS_OFF ~= nil then return not F.TRAILS_OFF end
    local opt = F.modOptions and F.modOptions:getOption("showTrails")
    if opt then return opt:getValue() ~= false end
    return true
end

--- Draw every trail for the local player's view; drop the ones fully faded
function F.drawTrails()
    local list = F.trails
    if #list == 0 then return end
    local V = F.FLIGHT_VIS
    local now = getTimestampMs()
    local player = getPlayer()
    -- (ViewPoint's 3D view: a line projected for the iso screen lands in the wrong place; skip it)
    local inVp = player and F.viewpointView and F.viewpointView(player)
    local on = F.trailsOn()                -- (the player's Mod Options: once a frame)
    local pn = player and player:getPlayerNum() or 0
    local zoom = getCore():getZoom(pn)
    local width = math.max(1, V.trailWidth / math.max(0.25, zoom))
    local rr = getRenderer()
    for i = #list, 1, -1 do
        local tr = list[i]
        local path = tr.path
        local newest = path[#path].t or now
        if tr.done and now - newest > V.trailLife then
            table.remove(list, i)
        elseif V.show and V.trail and not inVp and on then
            local c = tr.color
            local px, py, prevHid
            for j = 1, #path do
                local q = path[j]
                local sx = isoToScreenX(pn, q.x, q.y, (q.z or tr.z) + q.h / V.levelH)
                local sy = isoToScreenY(pn, q.x, q.y, (q.z or tr.z) + q.h / V.levelH)
                -- (into a building the player isn't in: drawn to the first point inside, about the wall, then not)
                if px and q.d >= V.trailStart and not prevHid then
                    local age = now - (q.t or now)
                    local a = V.trailAlpha * (1 - age / V.trailLife)
                    if a > 0.01 then
                        rr:renderline(nil, math.floor(px), math.floor(py), math.floor(sx), math.floor(sy), c[1], c[2], c[3], a, width)
                    end
                end
                px, py, prevHid = sx, sy, q.hid
            end
        end
    end
end

--- A bow shot left the string: fly it (tx, ty: a target point instead of the aim; tests; fl: the arrow's
--- fletching, Fletching.lua). Returns the flight.
function F.launchProjectile(shooter, bow, arrow, tx, ty, lit, fl)
    return F.launchFrom({ shooter = shooter, bow = bow, arrow = arrow, tx = tx, ty = ty, lit = lit, fl = fl })
end

--- Fly a shot made from F.newProjectile options (from, aimH, level, noSpread, releaseH, noXp, trap:
--- a tripwire trap's shot, Trap.lua). Returns the flight.
function F.launchFrom(opt)
    local shooter, arrow = opt.shooter, opt.arrow
    local p = F.newProjectile(opt)
    local def = F.ARROW_DEFS[arrow or ""] or {}
    if def.fire and not opt.trap then
        if F.handLighting and F.handLighting() then
            p.lit = opt.lit == true                    -- (lit by hand before the shot: FireLight.lua)
        elseif isClient() then
            -- (a lighter / matches carried; in multiplayer the server spends the use: here only the look)
            p.lit = F.fireSource(shooter) ~= nil
        else
            p.lit = F.lightFire(shooter)
        end
    end
    local f = { p = p, last = getTimestampMs(), vis = { { item = F.setFletch(instanceItem(arrow or F.DEFAULT_ARROW), p.fl) } },
                family = def.family or "arrow" }
    if F.FLIGHT_VIS.streak and F.trailsOn() then
        local streak = instanceItem(((p.lit or def.glow) and def.streak) or F.FLIGHT_VIS.streak)
        streak:setWorldScale(F.FLIGHT_VIS.streakScale)
        table.insert(f.vis, { item = streak, turn = F.FLIGHT_VIS.streakYaw })
    end
    if F.viewpointPoolTake then F.viewpointPoolTake(f, arrow or F.DEFAULT_ARROW, ((p.lit or def.glow) and def.streak) or F.FLIGHT_VIS.streak) end
    f.path = { { x = p.x, y = p.y, h = p.h, d = 0, t = getTimestampMs() } }
    f.trail = { path = f.path, z = p.z, color = def.trail or (p.lit and F.FLIGHT_VIS.trailSmoke) or F.FLIGHT_VIS.trailColor }
    table.insert(F.trails, f.trail)
    f.flown = 0
    f.from = { x = p.x, y = p.y, z = p.z, h = p.h, vx = p.vx, vy = p.vy, vh = p.vh,   -- (multiplayer report;
               rl = p.terrain ~= nil }                                                -- rl: over ViewPoint's terrain)
    table.insert(F.flights, f)
    F.lastFlight = f
    visualUpdate(f)
    return f
end

--- Multiplayer: another player's shot, replayed for the look only (the server's broadcast of what
--- their client flew): the same arc from the same start for the same time, ending where it ended.
--- No hits, no landing: the arrow itself (in a wall, on the ground, stuck) comes from the server.
--- m: { x, y, z, h, vx, vy, vh, dur (s), ex, ey, eh, arrow, fl, lit, rl } (rl: flown over ViewPoint's terrain:
--- replayed over it too when this player sees it)
function F.launchGhost(m)
    local def = F.ARROW_DEFS[m.arrow or ""] or {}
    local p = { x = m.x, y = m.y, z = m.z, h = m.h, vx = m.vx, vy = m.vy, vh = m.vh, arrow = m.arrow, fl = m.fl, lit = m.lit, hit = {} }
    local terrain = m.rl and F.flightTerrain and F.flightTerrain(getPlayer())
    p.g = terrain and terrain(p.x, p.y)
    if p.g then p.terrain = terrain end
    local f = { p = p, last = getTimestampMs(), vis = { { item = F.setFletch(instanceItem(m.arrow or F.DEFAULT_ARROW), m.fl) } },
                family = def.family or "arrow", ghost = true, flown = 0, dur = m.dur or 0,
                stop = { x = m.ex or p.x, y = m.ey or p.y, h = m.eh or 0 } }
    if F.FLIGHT_VIS.streak and F.trailsOn() then
        local streak = instanceItem(((m.lit or def.glow) and def.streak) or F.FLIGHT_VIS.streak)
        streak:setWorldScale(F.FLIGHT_VIS.streakScale)
        table.insert(f.vis, { item = streak, turn = F.FLIGHT_VIS.streakYaw })
    end
    if F.viewpointPoolTake then F.viewpointPoolTake(f, m.arrow or F.DEFAULT_ARROW, ((m.lit or def.glow) and def.streak) or F.FLIGHT_VIS.streak) end
    f.path = { { x = p.x, y = p.y, h = p.h, d = 0, t = getTimestampMs() } }
    f.trail = { path = f.path, z = p.z, color = def.trail or (m.lit and F.FLIGHT_VIS.trailSmoke) or F.FLIGHT_VIS.trailColor }
    table.insert(F.trails, f.trail)
    table.insert(F.flights, f)
    F.lastGhost = f
    visualUpdate(f)
    return f
end

--- Move one flight on by dt seconds (drawn or settled). True when it has landed.
local function advanceGhost(f, dt)
    local p = f.p
    f.flown = f.flown + dt
    if f.flown >= f.dur then
        visualRemove(f)
        pcall(trailEnd, f, f.stop.x, f.stop.y, f.stop.h)
        if f.trail then f.trail.done = true end
        for i = #F.flights, 1, -1 do if F.flights[i] == f then table.remove(F.flights, i) end end
        return true
    end
    local vh1 = p.vh - F.PROJ.gravity * dt
    p.x, p.y, p.h = p.x + p.vx * dt, p.y + p.vy * dt, p.h + (p.vh + vh1) / 2 * dt
    p.vh = vh1
    local g1 = p.terrain and p.terrain(p.x, p.y)        -- (as F.stepProjectile: over the ground below)
    if g1 then p.h, p.g = p.h - (g1 - p.g), g1 end
    -- (as F.stepProjectile: over the nearest real floor below, so a shot from upstairs drops past the building)
    local fM = F.PROJ.floorM
    local A = p.z * fM + p.h
    local fz = F.floorBelow(p.x, p.y, math.max(0, math.floor(A / fM)))
    if fz and fz ~= p.z then p.h, p.z = A - fz * fM, fz end
    pcall(trailRecord, f, p.x, p.y, p.h)
    pcall(visualUpdate, f)
    return false
end

function F.advanceFlight(f, dt)
    if f.ghost then return advanceGhost(f, dt) end
    f.flown = (f.flown or 0) + dt
    local ok, out = pcall(F.stepProjectile, f.p, dt)
    if not ok then F.lastFlightError = out; out = { kind = "lost", x = f.p.x, y = f.p.y, z = f.p.z, h = 0 } end
    local p = f.p
    if f.path then
        if p.impact then pcall(trailEnd, f, p.impact.x, p.impact.y, p.impact.h)        -- (glanced: ends at the wall)
        elseif not out then pcall(trailRecord, f, p.x, p.y, p.h) end
    end
    if out then
        visualRemove(f)
        if f.path then pcall(trailEnd, f, out.x, out.y, out.h or 0) end
        if f.trail then f.trail.done = true end
        for i = #F.flights, 1, -1 do if F.flights[i] == f then table.remove(F.flights, i) end end
        f.p.flown, f.p.netFrom = f.flown, f.from          -- (multiplayer: the report replays it)
        F.finishProjectile(f.p, out)
        return true
    end
    pcall(visualUpdate, f)
    return false
end

function F.onFlightTick()
    if #F.flights == 0 then return end
    local now = getTimestampMs()
    for i = #F.flights, 1, -1 do
        local f = F.flights[i]
        if f then
            local dt = math.min(0.05, math.max(0, (now - f.last) / 1000))   -- (paused: no time passes)
            f.last = now
            F.advanceFlight(f, dt)
        end
    end
end

-- (run by shared/Fletcher/Tick.lua's one OnTick)

--- a streak or trail piece caught in a save (the game saved mid-flight): gone when its square loads.
--- Returns how many went.
function F.sweepFlightPieces(sq)
    local w = sq:getWorldObjects()
    local n = 0
    for i = w:size() - 1, 0, -1 do
        local it = w:get(i):getItem()
        if it and F.TRAIL_TYPES[it:getFullType()] then sq:removeWorldObject(w:get(i)); n = n + 1 end
    end
    return n
end
-- (on square load: client/Fletcher/FletchLookRefresh.lua's one LoadGridsquare handler)

return F
