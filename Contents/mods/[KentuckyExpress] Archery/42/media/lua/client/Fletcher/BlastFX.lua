--[[
    Fletcher: what a bomb arrow going off looks like on this client (0.10; shared/Fletcher/Bombs.lua sets it off).
    Vanilla has no explosion visual at all (a pipe bomb is a sound, ragdolls and what burns), so each client draws
    its own, from F.blastFX (single player) or the server's "blast" command:
      fireball   a display-only world item (Fletcher.BlastFX, never saved: in F.TRAIL_TYPES) whose model steps
                 through F.BLAST_FX[kind].frames (bow_models.py blast_frame: a fireball growing, then dark smoke),
                 swapped by setWorldStaticModel + re-add; shows in ViewPoint's view too
      flash      a lamppost (IsoLightSource) for F.BLAST_FX[kind].flash ms (one per blast; blasts close together
                 share one, kept on longer: F.BLAST_LIGHT_SHARE): both views (ViewPoint updates lamps
                 ~10 times a second, so in its view also an instant flash through the bridge when it's there:
                 FletcherViewpoint.Flash.add, a point light in ViewPoint's per-frame torch list)
      shake      ViewPoint's own explosion shake (it hooks IsoFireManager.explode: called with power 0, which
                 starts no fire and burns nothing), only in its view
      iso        a flash sprite (media/ui/Fletcher/BlastGlow.png) and a burst of smoke puffs (FlareSmoke.png) as the
                 fireball fades (screen sprites: the iso view only)
]]
require "Fletcher/Core"
local F = Fletcher

F.blasts = F.blasts or {}
F.BLAST_FX = {
    -- (every frame is a remove + re-add of a world item, a chunk re-render: three frames of the six models, hot
    -- fireball, rising, smoke, over the same half second)
    blast = { frames = { "Fletcher.FletcherBlast2", "Fletcher.FletcherBlast4", "Fletcher.FletcherBlast6" },
              frameMs = 170, flash = 380, radius = 14, color = { 1.0, 0.72, 0.38 }, vpFlash = 260, shake = true,
              glow = { size = 4.0, ms = 360, rgb = { 1.0, 1.0, 1.0 } },
              puffs = { n = 14, life = 3600, delay = { 250, 700 }, out = 2.2, rise = 1.8, size0 = 1.0, size1 = 2.6, alpha = 0.7,
                        rgb = { 0.58, 0.55, 0.52 } } },
}

F.BLAST_LIGHT_SHARE = 4                             -- tiles: a blast this close to one whose flash still burns (as wide) lengthens
                                                    -- that flash instead of adding its own (each lamppost add / remove
                                                    -- relights the whole world)
F.BLAST_PUFF_CAP = 40                               -- smoke puffs drawn per frame, all blasts together (newest first)

local puffPool = {}                                 -- (spent puffs, reused)
local glowTex, smokeTex                             -- (looked up once they've loaded, not every frame)
local function takePuff() return table.remove(puffPool) or {} end

local function addLight(x, y, z, c, k, radius)
    local ok, l = pcall(function()
        local s = IsoLightSource.new(math.floor(x), math.floor(y), math.floor(z), c[1] * k, c[2] * k, c[3] * k, radius)
        getCell():addLamppost(s)
        return s
    end)
    return ok and l or nil
end

local function dropLight(l)
    if l then pcall(function() getCell():removeLamppost(l) end) end
end

local function placeFrame(b, model)
    if b.wo and b.sq then pcall(function() b.sq:removeWorldObject(b.wo) end) end
    b.wo = nil
    if not model then return end
    b.item:setWorldStaticModel(model)
    b.sq:AddWorldInventoryItem(b.item, b.ox, b.oy, 0, false)
    b.item:setWorldZRotation(b.rot)
    b.wo = b.item:getWorldItem()
end

--- The bridge's instant flash in ViewPoint's view (nil without the bridge, or an older one)
local function vpFlash(x, y, z, fx)
    local Fl = FletcherViewpoint and FletcherViewpoint.Flash
    if not (Fl and Fl.add) then return false end
    local c = fx.color
    return pcall(function() Fl.add(x, y, z, c[1], c[2], c[3], fx.radius, fx.vpFlash) end)
end

--- Draw a bomb arrow of `kind` going off at (x, y, z) on this client. Returns its record.
function F.blastFX(kind, x, y, z)
    local fx = F.BLAST_FX[kind]
    if not fx then return nil end
    z = math.floor(z or 0)
    local now = getTimestampMs()
    local b = { kind = kind, fx = fx, x = x, y = y, z = z, at = now, frame = 0, puffs = {} }
    b.sq = getCell():getGridSquare(math.floor(x), math.floor(y), z)
    if b.sq and #fx.frames > 0 then
        b.item = instanceItem("Fletcher.BlastFX")
        b.ox, b.oy, b.rot = x - b.sq:getX(), y - b.sq:getY(), ZombRand(360)
        pcall(placeFrame, b, fx.frames[1])
        b.frame = 1
    end
    -- the flash: one lamppost for its time, or a still-lit one close by kept on longer
    local near
    for _, o in ipairs(F.blasts) do
        local d = F.BLAST_LIGHT_SHARE
        if o.light and o.z == z and o.fx.radius >= fx.radius and math.abs(o.x - x) <= d and math.abs(o.y - y) <= d then
            near = o
            break
        end
    end
    if near then
        near.lightMs = math.max(near.lightMs or near.fx.flash, now - near.at + fx.flash)
    else
        b.light = addLight(x, y, z, fx.color, 1.0, fx.radius)
        b.lightMs = fx.flash
    end
    b.vp = vpFlash(x, y, z, fx)
    local player = getPlayer()
    if fx.shake and b.sq and player and F.viewpointView and F.viewpointView(player) then
        b.shook = pcall(function() IsoFireManager.explode(getCell(), b.sq, 0) end)
    end
    -- the smoke burst: puffs thrown out round the spot, rising
    local P = fx.puffs
    for i = 1, P.n do
        local a = (i / P.n) * 2 * math.pi + ZombRandFloat(-0.3, 0.3)
        local out = P.out * ZombRandFloat(0.4, 1.0)
        local p = takePuff()
        p.dx, p.dy, p.rise = math.cos(a) * out, math.sin(a) * out, P.rise * ZombRandFloat(0.6, 1.2)
        p.delay, p.life = ZombRand(P.delay[1], P.delay[2]), P.life * ZombRandFloat(0.7, 1.1)
        b.puffs[i] = p
    end
    table.insert(F.blasts, b)
    F.lastBlast = b
    return b
end

local function endBlast(b)
    for i = #b.puffs, 1, -1 do puffPool[#puffPool + 1] = table.remove(b.puffs, i) end
    dropLight(b.light)
    b.light = nil
    if b.wo and b.sq then
        pcall(function() b.sq:removeWorldObject(b.wo); b.sq:invalidateRenderChunkLevel(8) end)
    end
    b.wo, b.item = nil, nil
end

--- Step every blast: the fireball's frames, the flash (one light, off after b.lightMs), done when its puffs are
function F.blastTick(now)
    now = now or getTimestampMs()
    for i = #F.blasts, 1, -1 do
        local b = F.blasts[i]
        local fx, t = b.fx, now - b.at
        if b.item then
            local frame = math.floor(t / fx.frameMs) + 1
            if frame ~= b.frame then
                b.frame = frame
                pcall(placeFrame, b, fx.frames[frame])          -- (past the last: removed)
                if not fx.frames[frame] then b.item = nil end
            end
        end
        if b.light and t >= (b.lightMs or fx.flash) then
            dropLight(b.light); b.light = nil
        end
        if t > fx.puffs.life * 1.2 + fx.puffs.delay[2] and not b.item and not b.light then
            endBlast(b)
            table.remove(F.blasts, i)
        end
    end
end

function F.blastsActive() return #F.blasts > 0 end

--- The iso view: the flash (a big glow, fading fast) and the smoke burst. Not in ViewPoint's view.
function F.drawBlasts()
    if #F.blasts == 0 then return end
    local player = getPlayer()
    if player and F.viewpointView and F.viewpointView(player) then return end
    glowTex = glowTex or getTexture("media/ui/Fletcher/BlastGlow.png")
    smokeTex = smokeTex or getTexture("media/ui/Fletcher/FlareSmoke.png")
    local glow, smoke = glowTex, smokeTex
    local pn = player and player:getPlayerNum() or 0
    local rr = getRenderer()
    local now = getTimestampMs()
    local left = F.BLAST_PUFF_CAP                       -- (puffs still to draw this frame: many blasts at once)
    for i = #F.blasts, 1, -1 do                         -- (newest first: the cap drops the old, fading ones)
        local b = F.blasts[i]
        local fx, t = b.fx, now - b.at
        local P = fx.puffs
        -- sizes are in tiles: one tile's width on screen here (+x -y is one tile to the right)
        local tile = isoToScreenX(pn, b.x + 0.5, b.y - 0.5, b.z) - isoToScreenX(pn, b.x - 0.5, b.y + 0.5, b.z)
        if smoke and left > 0 then
            for _, p in ipairs(b.puffs) do
                local a = (t - p.delay) / p.life
                if a > 0 and a < 1 and left > 0 then
                    left = left - 1
                    local e = 1 - (1 - a) ^ 3                   -- (thrown out fast, then drifting)
                    local px, py, pz = b.x + p.dx * e, b.y + p.dy * e, b.z + p.rise * a
                    local sx, sy = isoToScreenX(pn, px, py, pz), isoToScreenY(pn, px, py, pz)
                    local size = (P.size0 + (P.size1 - P.size0) * e) * tile
                    rr:render(smoke, sx - size / 2, sy - size / 2, size, size, P.rgb[1], P.rgb[2], P.rgb[3],
                              P.alpha * (1 - a) * math.min(1, a * 8), nil)
                end
            end
        end
        if glow and t < fx.glow.ms then
            local a = 1 - t / fx.glow.ms
            local sx, sy = isoToScreenX(pn, b.x, b.y, b.z + 0.1), isoToScreenY(pn, b.x, b.y, b.z + 0.1)
            local size = fx.glow.size * (0.7 + 0.3 * (1 - a)) * tile
            local c = fx.glow.rgb
            rr:render(glow, sx - size / 2, sy - size / 2, size, size, c[1], c[2], c[3], a, nil)
        end
    end
end

return F
