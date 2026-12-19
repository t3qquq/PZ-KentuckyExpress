--[[
    Fletcher: a flare arrow's light on this client (#59; shared/Fletcher/Flare.lua decides where and how long).
    Lights are local to each client (a lamppost IsoLightSource in this client's cell), so every client draws its own:
    in single player F.arrowFlare calls F.startFlareLight; on a server it sends "flare" to every client.
      in flight    a smaller red light rides with a flying flare arrow (F.flights, its own or another player's replay)
      burning      the flare lying there burning (a display-only Fletcher.FlareBurning whose model cycles three
                   frames of flame and sparks: bow_models.py head_flare_lit), or stuck burning in the zombie it hit
                   (attached at a free stuck-arrow point, on this client only; taken off before the zombie dies,
                   then it burns on the ground where the body fell); F.FLARE.radius tiles of red light, flickering
                   (a random walk, not noise), dimming over the last F.FLARE.fade of its time; the hiss
                   (F.FLARE.sound) the whole time; in the iso view a glow and rising smoke puffs over it
    Lights only move or change by being removed and added again (Bow.lua's fire light does the same), and each add or
    remove relights the whole world: so only when a light changes tile or brightness bucket. Run from
    shared/Fletcher/Tick.lua while any flare burns or any arrow flies.
]]
require "Fletcher/Core"
require "Fletcher/Flare"
local F = Fletcher

F.flareLights = F.flareLights or {}         -- { x, y, z, ends, follow, light, sound, emitter, item, wo, sq, att, ... }
F.flightFlareLights = F.flightFlareLights or {}   -- flight -> { light, lx, ly, lz }
F.FLARE_UPDATE_MS = 300                     -- how often a burning flare's flicker / fade / follow is stepped
F.FLARE_LIGHT_STEP = 0.1                    -- brightness buckets: the light is only redone when it moves to another
                                            -- one, or to another tile (every lamppost add / remove relights the world)
F.FLARE_FLIGHT_RADIUS = 4
F.FLARE_FLIGHT_TILES = 3                    -- a flying flare's light moves when it's this many tiles behind,
F.FLARE_FLIGHT_MS = 150                     -- and at most this often
F.FLARE_FRAME_MS = 450                      -- the burning model's flicker frames (each one is a remove + re-add)
F.FLARE_FRAMES = { "Fletcher.FletcherFlareBurning1", "Fletcher.FletcherFlareBurning2", "Fletcher.FletcherFlareBurning3" }

local function dropLight(l)
    if l then pcall(function() getCell():removeLamppost(l) end) end
end

local function addLight(x, y, z, k, radius)
    local c = F.FLARE.color
    local ok, l = pcall(function()
        local s = IsoLightSource.new(x, y, z, c[1] * k, c[2] * k, c[3] * k, radius)
        getCell():addLamppost(s)
        return s
    end)
    return ok and l or nil
end

--- Start a burning flare's light at (x, y, z) until world hour `ends`, on `follow` (a zombie / animal / player) if given
function F.startFlareLight(x, y, z, ends, follow)
    local f = { x = x, y = y, z = math.floor(z or 0), ends = ends, follow = follow, next = 0, puffs = {} }
    pcall(function()
        f.emitter = getWorld():getFreeEmitter(x, y, f.z)
        if f.emitter then f.sound = f.emitter:playSound(F.FLARE.sound) end
    end)
    if not follow then pcall(F.placeBurningFlare, f)
    elseif instanceof(follow, "IsoZombie") then pcall(F.attachBurningFlare, f) end
    table.insert(F.flareLights, f)
    F.lastFlareLight = f
    F.flareLightTick(getTimestampMs())
    return f
end

--- The flare lying where it burns: a display-only item (Fletcher.FlareBurning, never saved: swept like the
--- flight pieces, F.TRAIL_TYPES), lying at a random heading; its model is swapped per frame (F.cycleBurningFlare)
function F.placeBurningFlare(f)
    local sq = getCell():getGridSquare(math.floor(f.x), math.floor(f.y), f.z)
    if not sq then return end
    local item = instanceItem("Fletcher.FlareBurning")
    f.ox, f.oy, f.rot = f.x - sq:getX(), f.y - sq:getY(), ZombRand(360)
    sq:AddWorldInventoryItem(item, f.ox, f.oy, 0, false)
    item:setWorldZRotation(f.rot)
    f.item, f.wo, f.sq, f.frame = item, item:getWorldItem(), sq, 1
end

--- The next flicker frame on the ground: the item's model swapped, and the item put back (a world item only
--- picks up a new model when it's added again: Flight.lua does the same with the flying arrow)
function F.cycleBurningFlare(f, now)
    if not (f.wo and f.sq and f.item) then return end
    local n = #F.FLARE_FRAMES
    local t = math.floor(now / F.FLARE_FRAME_MS)
    local frame = t - math.floor(t / n) * n + 1             -- (Kahlua's % is wrong on numbers this big)
    if frame == f.frame then return end
    f.frame = frame
    f.item:setWorldStaticModel(F.FLARE_FRAMES[frame])
    f.sq:removeWorldObject(f.wo)
    f.sq:AddWorldInventoryItem(f.item, f.ox, f.oy, 0, false)
    f.item:setWorldZRotation(f.rot)
    f.wo = f.item:getWorldItem()
end

--- A flare in a zombie: a burning flare stuck at a free stuck-arrow point (Stuck.lua), on this client only (a
--- look: the flare itself is spent)
function F.attachBurningFlare(f)
    local z = f.follow
    if not (z and F.stuckCandidates) then return end
    if not F.stuckRegistered and F.registerStuckPoints then F.registerStuckPoints() end
    local p = F.stuckCandidates(z, "chest", "front")[1]       -- (free points only, best first)
    if not p then return end
    local loc = F.stuckLocation(p)
    local item = instanceItem("Fletcher.FlareBurning")
    z:setAttachedItem(loc, item)
    f.att = { zombie = z, loc = loc, item = item, side = p.side }
end

--- How much of a flare stuck in a zombie the iso camera sees, 0..1: its side of the body (front / back / left /
--- right of the zombie's facing) turned toward the camera (screen-down: +x +y) or away, the body then hiding it.
--- 1 for anything not stuck in a zombie. Also the side's outward direction (nx, ny), to draw the glow on the body.
F.FLARE_FACING = { hidden = -0.25, shown = 0.35 }     -- the side's dot with the camera: <= hidden 0, >= shown 1
function F.flareFacing(f)
    local a = f.att
    if not a or not a.zombie then return 1, 0, 0 end
    local ok, fx, fy = pcall(function() local d = a.zombie:getForwardDirection(); return d:getX(), d:getY() end)
    if not ok or not fx then return 1, 0, 0 end
    local nx, ny = fx, fy
    if a.side == "back" then nx, ny = -fx, -fy
    elseif a.side == "right" then nx, ny = -fy, fx         -- (as F.stuckSide: right = (-fy, fx), x east, y south)
    elseif a.side == "left" then nx, ny = fy, -fx end
    local dot = (nx + ny) * 0.7071
    local c = F.FLARE_FACING
    return math.max(0, math.min(1, (dot - c.hidden) / (c.shown - c.hidden))), nx, ny
end

--- Take it off again (it burned out, or the zombie is dying: an attached item would go into the corpse)
function F.detachBurningFlare(f)
    local a = f.att
    if not a then return end
    f.att = nil
    pcall(function()
        if a.zombie:getAttachedItem(a.loc) == a.item then a.zombie:setAttachedItem(a.loc, nil) end
    end)
end

--- A zombie with a flare in it died: the flare off it first, then burning on the ground where it fell
function F.onFlareZombieDead(zombie)
    for _, f in ipairs(F.flareLights) do
        if f.follow == zombie or (f.att and f.att.zombie == zombie) then
            F.detachBurningFlare(f)
            f.x, f.y, f.z = zombie:getX(), zombie:getY(), math.floor(zombie:getZ())
            f.follow = nil
            if not f.wo then pcall(F.placeBurningFlare, f) end
        end
    end
end
Events.OnZombieDead.Add(function(z) if F.onFlareZombieDead and #F.flareLights > 0 then F.onFlareZombieDead(z) end end)

local function endFlare(f)
    dropLight(f.light)
    f.light = nil
    if f.wo and f.sq then
        pcall(function() f.sq:removeWorldObject(f.wo); f.sq:invalidateRenderChunkLevel(8) end)
        f.wo, f.sq, f.item = nil, nil, nil
    end
    F.detachBurningFlare(f)
    if f.emitter and f.sound then pcall(function() f.emitter:stopSound(f.sound) end) end
end

--- Brightness now: 1 until the fade, then down to 0 at the end; a flicker that wanders (a random walk within
--- +-F.FLARE.flicker, stepped at each light update: a real flare surges and sags rather than strobing)
function F.flareBrightness(f, hour)
    local total = F.flareHours()
    local left = (f.ends - hour) / total
    if left <= 0 then return 0 end
    local k = left >= F.FLARE.fade and 1 or left / F.FLARE.fade
    return math.max(0, k * (1 + (f.flick or 0)))
end

local function stepFlicker(f)
    local m = F.FLARE.flicker
    f.flick = math.max(-m, math.min(m, (f.flick or 0) + ZombRandFloat(-0.4 * m, 0.4 * m)))
end

function F.flareLightTick(now)
    now = now or getTimestampMs()
    local hour = getGameTime():getWorldAgeHours()
    for i = #F.flareLights, 1, -1 do
        local f = F.flareLights[i]
        if hour >= f.ends then
            endFlare(f)
            table.remove(F.flareLights, i)
        else
            pcall(F.cycleBurningFlare, f, now)
            if now >= f.next then
                f.next = now + F.FLARE_UPDATE_MS
                stepFlicker(f)
                local t = f.follow
                if t and not (t.isDead and t:isDead()) and t:getCurrentSquare() then
                    f.x, f.y, f.z = t:getX(), t:getY(), math.floor(t:getZ())
                elseif t then
                    F.detachBurningFlare(f)     -- (died or gone: it burns on the ground where the body fell)
                    f.follow = nil
                    if not f.wo then pcall(F.placeBurningFlare, f) end
                end
                if f.emitter then pcall(function() f.emitter:setPos(f.x, f.y, f.z) end) end
                local k = F.flareBrightness(f, hour)
                local lv = math.floor(k / F.FLARE_LIGHT_STEP + 0.5)
                local lx, ly = math.floor(f.x), math.floor(f.y)
                if not f.light or lv ~= f.lv or lx ~= f.lx or ly ~= f.ly or f.z ~= f.lz then
                    f.lv, f.lx, f.ly, f.lz = lv, lx, ly, f.z
                    dropLight(f.light)
                    f.light = addLight(lx, ly, f.z, lv * F.FLARE_LIGHT_STEP, F.FLARE.radius)
                end
            end
        end
    end
    -- flare arrows in the air: a light that rides with each
    local flying = {}
    for _, fl in ipairs(F.flights or {}) do
        local def = fl.p and F.ARROW_DEFS[fl.p.arrow or ""]
        if def and def.flare then
            flying[fl] = true
            local c = F.flightFlareLights[fl]
            local x, y, z = math.floor(fl.p.x), math.floor(fl.p.y), math.floor(fl.p.z or 0)
            -- (moved every few tiles, not every tile crossed: each move is a world relight)
            if not c or (now - c.at >= F.FLARE_FLIGHT_MS and (z ~= c.lz
                    or math.max(math.abs(x - c.lx), math.abs(y - c.ly)) >= F.FLARE_FLIGHT_TILES)) then
                if c then dropLight(c.light) end
                F.flightFlareLights[fl] = { light = addLight(x, y, z, 1, F.FLARE_FLIGHT_RADIUS), lx = x, ly = y, lz = z, at = now }
            end
        end
    end
    for fl, c in pairs(F.flightFlareLights) do
        if not flying[fl] then dropLight(c.light); F.flightFlareLights[fl] = nil end
    end
end

--- On screen (the iso view): a flickering glow over each burning flare (the light colours the ground; this shows
--- where it is), and smoke puffs rising from it, drifting, growing and fading. Not in ViewPoint's 3D view (an iso
--- screen point lands in the wrong place there: its burning model and light show it).
F.FLARE_GLOW = { size = 64, alpha = 0.9, zombieH = 0.35, zombieSize = 0.6, bodyOut = 0.15 }  -- px at zoom 1; on a zombie: floors up
                                                                               -- (its chest), smaller (a point, not an orb)
local puffPool = {}                                           -- (spent puffs, reused)
local glowTex, smokeTex                                       -- (looked up once they've loaded, not every frame)
local function takePuff() return table.remove(puffPool) or {} end
F.FLARE_SMOKE = { every = 260, life = 2600, rise = 0.9, size0 = 14, size1 = 64, alpha = 0.32, drift = 0.35 }
function F.drawFlareGlows()
    if #F.flareLights == 0 then return end
    local player = getPlayer()
    if player and F.viewpointView and F.viewpointView(player) then return end
    glowTex = glowTex or getTexture("media/ui/Fletcher/FlareGlow.png")
    smokeTex = smokeTex or getTexture("media/ui/Fletcher/FlareSmoke.png")
    local tex, smoke = glowTex, smokeTex
    if not tex then return end
    local pn = player and player:getPlayerNum() or 0
    local zoom = math.max(0.25, getCore():getZoom(pn))
    local hour = getGameTime():getWorldAgeHours()
    local now = getTimestampMs()
    local rr = getRenderer()
    local S = F.FLARE_SMOKE
    for _, f in ipairs(F.flareLights) do
        local k = F.flareBrightness(f, hour)
        local h = f.follow and F.FLARE_GLOW.zombieH or 0.02
        -- smoke: new puffs while it burns, each drawn until it's gone
        if smoke and k > 0.05 and now >= (f.nextPuff or 0) then
            f.nextPuff = now + S.every
            local p = takePuff()
            p.t, p.x, p.y, p.z = now, f.x, f.y, f.z + h
            p.dx, p.dy = ZombRandFloat(-S.drift, S.drift), ZombRandFloat(-S.drift, S.drift)
            f.puffs[#f.puffs + 1] = p
        end
        for i = #f.puffs, 1, -1 do
            local p = f.puffs[i]
            local a = (now - p.t) / S.life
            if a >= 1 then
                puffPool[#puffPool + 1] = table.remove(f.puffs, i)
            elseif smoke then
                local px, py, pz = p.x + p.dx * a, p.y + p.dy * a, p.z + S.rise * a
                local sx, sy = isoToScreenX(pn, px, py, pz), isoToScreenY(pn, px, py, pz)
                local size = (S.size0 + (S.size1 - S.size0) * a) / zoom
                rr:render(smoke, sx - size / 2, sy - size / 2, size, size, 1, 0.92, 0.92, S.alpha * (1 - a) * math.min(1, a * 6), nil)
            end
        end
        local seen, nx, ny = F.flareFacing(f)
        if k > 0.02 and seen > 0 then
            local gx, gy = f.x + nx * F.FLARE_GLOW.bodyOut, f.y + ny * F.FLARE_GLOW.bodyOut   -- (on the body's surface)
            local sx = isoToScreenX(pn, gx, gy, f.z + h)
            local sy = isoToScreenY(pn, gx, gy, f.z + h)
            local size = F.FLARE_GLOW.size * (0.75 + 0.25 * k) / zoom
            if f.att then size = size * F.FLARE_GLOW.zombieSize end
            rr:render(tex, sx - size / 2, sy - size / 2, size, size, 1, 1, 1, F.FLARE_GLOW.alpha * math.min(1, k) * seen, nil)
        end
    end
end

--- Anything to do (Tick.lua's check)
function F.flareLightsActive()
    if #F.flareLights > 0 or (F.flights ~= nil and #F.flights > 0) then return true end
    for _ in pairs(F.flightFlareLights) do return true end       -- (one left to remove; Kahlua has no next())
    return false
end

--- The "flare" command (the server resolved a flare arrow): its light here, on the target if this client has it
function F.onFlareCommand(args)
    local follow
    if args.kind == "zombie" then
        follow = F.zombieById(args.id, args.x, args.y, args.z)          -- (round where it struck: NetFlight.lua)
    elseif args.kind == "player" then
        follow = getPlayerByOnlineID and getPlayerByOnlineID(args.id) or nil
    end
    return F.startFlareLight(args.x, args.y, args.z, args.ends, follow)
end

return F
