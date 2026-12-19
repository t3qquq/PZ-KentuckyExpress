--[[
    Fletcher: true projectiles (single player; multiplayer keeps the vanilla hit, see F.projectileMode).

    The bow still fires through the game's ranged attack (animation, sound, noise, the arrow leaving
    the bow), but its range is cut to F.PROJ.suppressRange so vanilla never finds a target
    (shared/Fletcher/Gear.lua). Vanilla picks its target WHILE AIMING, so nothing later works: a tiny
    range only for the attack, setHitChance(0), emptying the hit list (clearHitInfo) all still let
    vanilla hit a zombie under the cursor; a zero-damage hit still staggers and knocks down; a
    WeaponHitCharacter hook cancels EVERY hit in the game (any handler counts as "cancel"). The red
    reticle vanilla shows on a target in range is drawn by client/Fletcher/AimMark.lua instead,
    from the same F.cursorTarget the shot uses.
    The arrow then flies here: aimed at the cursor point (or straight ahead
    on a controller) with a spread from the shot's hit chance (wider past the effective range), on the
    ballistic arc that crosses the aim height at the aim point (lobbed up to 45 degrees, out to
    F.PROJ.maxRangeMul x the bow's range), then pulled down by gravity. Each step it can:
      - smash a closed window's glass and fly on, slower (F.edgeAt; boarded windows stop it)
      - stick in a soft wall (plaster, wood) or a closed door; on a hard one (brick, concrete, stone,
        metal: F.HARD_MATERIALS, read from the tile's MaterialType / Material) break, or glance off
        once and end up lying on the ground; slip through chain-link now and then
      - clear a hoppable fence when high enough, and walls / trees on a high lob (which may come down
        on a roof); never under a ceiling (p.under: shot indoors, or in through a window or door), where
        walls go up to the ceiling and rising into the floor above hits it
      - stop in a tree (F.PROJ.treeChance per tree square)
      - hit a zombie whose body it passes through (height bands: head / body / legs; a zombie on the
        ground is only low), or an animal (its size; vital top quarter), through the game's own Hit
        (stagger, knockdown, death, an animal bolting, all vanilla)
      - land on the ground (hard ground: skid on, or break)
    What becomes of the arrow (stuck in the zombie, into the corpse, on the ground, broken) and the XP
    go through F.resolveShot (shared/Fletcher/Shots.lua), like the vanilla-hit path.
    Units: tiles across (about metres), metres up (h), seconds. client/Fletcher/Flight.lua flies the
    arrow you see; F.simulate runs a whole flight at once (tests).
]]

require "Fletcher/Core"
require "Fletcher/Skill"
require "Fletcher/Gear"
require "Fletcher/Shots"
local F = Fletcher

F.PROJ = {
    speed = { bow = 40, crossbow = 50 },   -- tiles per second (def.speed overrides)
    gravity = 9.8,
    releaseH = 1.45,          -- arrow height at release
    aimH = 1.15,              -- the archer aims to cross this height at the aim point
    maxPitch = 45,            -- degrees up, at most (a lob: the farthest an arrow goes)
    maxSkyPitch = 80,         -- ViewPoint, looking up at open sky: the most a shot goes up (#36). Steep on purpose:
                              -- at 40 m/s anything between ~10 and 75 degrees lands past the loaded world (~55
                              -- tiles: it ends "lost" there); near-vertical comes back down 30-60 tiles out
    maxRangeMul = 2,          -- a lob reaches up to this times the bow's (effective) range
    longSpread = 1.5,         -- extra spread per bow-range of distance past the effective range
    step = 0.2,               -- tiles per simulation step
    dryStep = 0.75,           -- ... in a dry flight (F.dryFlight: the lob's search, the guide); under a tile, so no
                              -- wall is stepped over (bodies and the ground are met along each step's segment)
    maxTime = 8.0,            -- (a long lob is in the air a few seconds)
    radius = 0.3,             -- a body, around its centre
    bodyTop = 1.85, proneTop = 0.45,
    headH = 1.55, legsH = 0.55,   -- (head band 0.3 m: a headshot has to be earned)
    pitchSpread = 0.7,            -- vertical spread, as a share of the sideways spread
    vital = 2.0,              -- an animal's head / heart-lung zone (its top quarter)
    head = 3.0, legs = 0.6,   -- damage multipliers (a headshot should usually drop a zombie)
    legCrit = 1.5,            -- a critical in the legs: this, not the bow's x3 (it cripples instead: Gear.lua)
    treeChance = 0.35,
    treeTop = 6.0,            -- a lob above this flies over trees
    wallTop = 2.6,            -- ... above this, over walls and fences (and lands on a roof)
    sillH = 0.8, windowTop = 2.1,   -- a window's glass, metres up
    glassKeep = 0.8,          -- speed kept through a pane
    glassDeflect = 4,         -- degrees, either way
    hardBreak = 0.4,          -- chance (x the arrow's breakage) of breaking on brick / stone / metal
    groundBreak = 0.2,        -- ... on concrete / asphalt / gravel ground
    glanceKeep = 0.3, glanceKeepUp = 0.4, glanceDeflect = 20,   -- a glancing arrow: much slower, off-line
    meshPass = 0.35,          -- chance an arrow goes through chain-link mesh
    skidMin = 0.3, skidMax = 1.0,   -- tiles an arrow skids on hard ground
    fenceClear = 1.0,         -- an arrow higher than this flies over a hoppable fence
    spreadPerMiss = 0.035,    -- degrees of spread per point of hit chance under 100 (0.05 felt like
                              -- missing with the reticle on the target: 39 percent at 10 tiles, Archery 0)
    minSpread = 0.75,         -- even a master archer's arrows wander a little (headshots at range stay earned)
    movingSpread = 1.6,
    suppressRange = 0.5,      -- the bow's vanilla range while projectiles are on
    bury = 0.08,              -- how far a head goes into a wall
    pickLevelsDown = 4,       -- from upstairs, targets this many levels down can be picked (iso view)
    pickLevelsUp = 3,         -- from the street, a roof, balcony or upper floor this many levels up (iso view)
    padAssist = { angle = 7, near = 0.7, minAlong = 1.0, chestH = 1.2, stickMin = 0.2 },  -- iso on a controller: the
                              -- screen line from the chest toward the reticle (F.padScreenRay); a body this far off it,
                              -- in degrees; the stick counts as pushed past stickMin (the game's 0.2)
    surfaceAimH = 0.05,       -- aiming at an empty roof or upper floor above the archer: at its surface (it lands there)
    floorM = 3.0,             -- metres per floor on screen (a 1.8 m body is about 0.6 of one)
    pickWidth = 0.35,         -- a body's half-width for the cursor, in tiles
    pathCache = true,         -- a flight gathers what it could hit once per frame (F.pathCandidates), not
                              -- every sub-step (false: the old full scans, kept for tests/flight_cache.lua)
    clearAboveH = 3.0,        -- metres over the floor: a flight above this all frame looks for nothing to hit (F.pathCandidates)
    pathMargin = 1.5,         -- tiles around the frame's path searched (a body's radius + a square's lag)
    pickScanMax = 40,         -- more zombies loaded than this: F.cursorTarget reads only the squares near
    pickSquares = { -2, 3 },  -- ... the ground point under the cursor (offsets, tiles; tests/aim_pick.lua)
    windowPitch = 75,         -- a shot at an upper-floor window (F.windowAt): up to this steep (close under the wall)
    windowPickMs = 100,       -- the reticle re-picks a window (F.aimWindow) at most this often, or when the cursor moves
    lob = { minDeg = 45, maxDeg = 80, stepDeg = 5, near = 0.75, nearBody = 1.5, steps = 200,
            -- advanced lobs (Mod Options, client/Fletcher/Lob.lua): the player charges the power; the arc follows
            adv = { shortShare = 0.8, rampMs = 1600, -- the charge (0..1, over rampMs) spans from this share of the least
                                                     -- power that reaches the spot (short) to the steepest lob there
                    wobble = { 0.10, 0.015 },        -- the power you get: x (1 +- this, one sigma), Archery 0 .. 10
                    damage = { 0.4, 1.0 } },         -- damage x this, from no draw to a full one (lands as fast as it left)
            -- ViewPoint's first / third person view, an advanced lob: no spot to aim at; the camera's pitch is the
            -- launch angle and the charge picks the power between these shares of a full draw (at 45 degrees
            -- about 2 to 58 tiles: a full draw goes ~160, past the loaded world)
            cam = { lo = 0.12, hi = 0.6, minDeg = -10, maxDeg = 85 },
            -- a lob up onto a roof or upper floor: the shot's spread x (1 + floors up x this), Archery 0 .. 10 (a lob
            -- four floors up is a long, blind shot for a novice); an advanced lob takes `advanced` of it (the
            -- player's timing does part of the work)
            up = { spread = { 0.8, 0.12 }, advanced = 0.5 } },
                              -- a lob (the Lob key held, F.wantLob): from minDeg up, the lowest angle whose dry flight
                              -- (F.dryFlight, bodies left out) comes down within `near` tiles of the spot (nearBody:
                              -- a body aimed at, which it comes down past), at the part draw that drops it there
}

--- True projectiles run in single player with the sandbox option on (default).
function F.projectileMode()
    -- multiplayer too (2026-10-08): the shooter's client flies the arrow and reports the outcome; the
    -- server checks it and makes it so (client/Fletcher/NetFlight.lua, server/Fletcher/Server.lua)
    local sv = SandboxVars and SandboxVars.Fletcher
    return not (sv and sv.TrueProjectiles == false)
end

F.ARROW_LEN = { arrow = 0.42, bolt = 0.21 }    -- model lengths (animation/build/models/*.json)

-- What an arrow struck. Walls carry MaterialType (Brick, Concrete, Cinderblock, Plaster, Wood...),
-- fences and bars Material / Material2 (MetalWire, MetalBars...), floors FootstepMaterial (Grass,
-- Gravel, Concrete, Wood, Carpet...); streets and boulders have none (named by their tile sheet).
-- Hard ones: the arrow breaks or glances off; soft ones: it sticks.
F.HARD_MATERIALS = {
    Brick = true, Concrete = true, Cinderblock = true, Stone = true, Rock = true, Asphalt = true,
    Gravel = true, Tile = true, Marble = true, Metal = true, MetalWire = true, MetalBars = true,
    MetalSheet = true, MetalPlate = true, Steel = true,
}
F.MATERIAL_BY_SHEET = {        -- tile sheet name fragments, for tiles without a material
    { "street", "Asphalt" }, { "boulder", "Stone" }, { "rocks", "Stone" }, { "metal", "Metal" },
    { "brick", "Brick" }, { "concrete", "Concrete" }, { "garage", "Concrete" },
}

local function spriteMaterial(obj, keys)
    local sp = obj and obj:getSprite()
    if not sp then return nil end
    local pr = sp:getProperties()
    for _, k in ipairs(keys) do
        local v = pr:get(k)
        if v and v ~= "" then return v end
    end
    local name = (sp:getName() or ""):lower()
    for _, m in ipairs(F.MATERIAL_BY_SHEET) do
        if name:find(m[1], 1, true) then return m[2] end
    end
    return nil
end

local WALL_FLAGS = { "collideW", "collideN", "WallW", "WallN", "WallNW", "HoppableN", "HoppableW", "WallSE" }
local function isWallish(obj)
    local sp = obj:getSprite()
    if not sp then return false end
    local pr = sp:getProperties()
    for _, f in ipairs(WALL_FLAGS) do
        local flag = IsoFlagType[f]
        if flag and pr:has(flag) then return true end
    end
    return false
end

--- The material of whatever stands between two neighbouring squares (wall, fence, bars), or nil
-- the sprite properties that name a material, in order (built once: edgeMaterial runs per object
-- each time an arrow crosses a wall edge)
local WALL_MATERIAL_KEYS = { "MaterialType", "Material", "Material2" }
local FLOOR_MATERIAL_KEYS = { "FootstepMaterial", "MaterialType", "Material" }

function F.edgeMaterial(a, b)
    for _, sq in ipairs({ b, a }) do
        local objs = sq and sq:getObjects()
        for i = 0, (objs and objs:size() or 0) - 1 do
            local o = objs:get(i)
            if isWallish(o) then
                local m = spriteMaterial(o, WALL_MATERIAL_KEYS)
                if m then return m end
            end
        end
    end
    return nil
end

--- The material of a square's floor, or nil
function F.floorMaterial(sq)
    return sq and sq:getFloor() and spriteMaterial(sq:getFloor(), FLOOR_MATERIAL_KEYS) or nil
end

function F.isHard(material) return material ~= nil and F.HARD_MATERIALS[material] == true end

-- tests: F.PROJ_NO_SPREAD = true aims exactly; F.PROJ_RAND = function() return 0..1 end
local function rand() return F.PROJ_RAND and F.PROJ_RAND() or ZombRandFloat(0, 1) end
local function gauss()
    if F.PROJ_NO_SPREAD then return 0 end
    local u = math.max(1e-6, rand())
    return math.sqrt(-2 * math.log(u)) * math.cos(2 * math.pi * rand())
end

--- The sandbox "Arrow Spread" multiplier (Fletcher.ArrowSpread; 1 if unset)
function F.spreadSetting()
    local v = SandboxVars and SandboxVars.Fletcher and tonumber(SandboxVars.Fletcher.ArrowSpread)
    return v and math.max(0.25, math.min(3, v)) or 1
end

--- Spread (degrees, one sigma) of a shot
function F.shotSpread(shooter, stats)
    -- ViewPoint's dot (client/Fletcher/Viewpoint.lua): its ring already holds the skill, moodles, pain,
    -- moving and aim time; only the arrow's own, a tired draw and the sandbox setting are added
    if F.viewpointDotShot and F.viewpointDotShot(shooter) then
        local tired = shooter:getVariableBoolean("FletcherBowTired") and 1.3 or 1
        return F.VP_DOT.spread * tired * F.spreadSetting() * (stats.spreadMul or 1)
    end
    local s = math.max(F.PROJ.minSpread, (100 - (stats.hitChance or 50)) * F.PROJ.spreadPerMiss)
    if shooter and shooter.isPlayerMoving and shooter:isPlayerMoving() then s = s * F.PROJ.movingSpread end
    if shooter and shooter.getVariableBoolean and shooter:getVariableBoolean("FletcherBowTired") then s = s * 1.3 end
    if shooter and F.aimSteadiness then s = s * F.aimSteadiness(shooter) end   -- (client: AimMark.lua)
    return s * F.moodleSpread(shooter) * F.spreadSetting() * (stats.spreadMul or 1)
end

-- Moodles widen the spread, like vanilla's to-hit penalties for guns (CombatManager.getMoodlesPenalty
-- and getPainPenalty: panic, stress, tired, endurance, drunk, pain): + this much per moodle level (0-4)
F.MOODLE_SPREAD = { PANIC = 0.15, STRESS = 0.05, TIRED = 0.08, ENDURANCE = 0.12, DRUNK = 0.15, PAIN = 0.10 }

local function moodleLevel(m, t) return m:getMoodleLevel(t) end
F.MOODLE_SPREAD_MS = 200        -- moodles change slowly: worked out at most this often per shooter

--- How much the shooter's moodles widen the spread (1 = not at all)
function F.moodleSpread(shooter)
    local m = shooter and shooter.getMoodles and shooter:getMoodles()
    if not m then return 1 end
    local now = getTimestampMs()
    F.moodleCache = F.moodleCache or {}
    local c = F.moodleCache[shooter]
    if c and now < c.until_ then return c.k end
    local k = 1
    for name, per in pairs(F.MOODLE_SPREAD) do
        local t = MoodleType and MoodleType[name]
        if t then
            local ok, lvl = pcall(moodleLevel, m, t)
            if ok and lvl then k = k + per * lvl end
        end
    end
    F.moodleCache[shooter] = { k = k, until_ = now + F.MOODLE_SPREAD_MS }
    return k
end

local function isOnFloorOf(z) return z:isOnFloor() end      -- (one function, not a closure per call)
local function onGround(z)
    local ok, v = pcall(isOnFloorOf, z)
    if ok and v then return true end
    return z:isProne() or z:isCrawling() or z:isKnockedDown()
end
F.onGround = onGround

--- Where something we can aim at stands: a character, or an archery target (a world item)
function F.targetXY(o)
    if instanceof(o, "IsoWorldInventoryObject") then
        local sq = o:getSquare()
        return sq:getX() + o:getOffX(), sq:getY() + o:getOffY(), sq:getZ()
    end
    return o:getX(), o:getY(), o:getZ()
end

--- A player (a person: animals are IsoPlayers too, which instanceof "IsoPlayer" doesn't tell apart)
function F.isPerson(o)
    return o ~= nil and instanceof(o, "IsoPlayer") and not instanceof(o, "IsoAnimal")
end

--- May this shooter's arrow hurt that player? Vanilla's rule: in multiplayer the server's PVP
--- option, both players' PvP safety off and neither in a non-PvP zone (CombatManager.checkPVP isn't
--- exposed to Lua on a dedicated server or its clients); in a local game, split-screen co-op PvP.
--- (No call that can throw: Kahlua logs an error for every exception, even one pcall catches.)
function F.canShootPlayer(shooter, target)
    if not (target and instanceof(target, "IsoPlayer")) or target == shooter then return false end
    if instanceof(target, "IsoAnimal") then return true end
    if CombatManager and CombatManager.checkPVP then
        local ok, v = pcall(function() return CombatManager.checkPVP(shooter, target, false) end)
        if ok and v ~= nil then return v == true end
    end
    if isClient() or isServer() then
        local so = getServerOptions and getServerOptions()
        if not (so and so:getBoolean("PVP")) then return false end
        for _, p in ipairs({ shooter, target }) do
            local safety = p and p.getSafety and p:getSafety()
            if safety and safety:isEnabled() then return false end
            if NonPvpZone and NonPvpZone.getNonPvpZone and p
                    and NonPvpZone.getNonPvpZone(math.floor(p:getX()), math.floor(p:getY())) then
                return false
            end
        end
        return true
    end
    return IsoPlayer.getCoopPVP and IsoPlayer.getCoopPVP() == true
end

-- An arrow in a player. IsoPlayer:Hit does nothing to a player from Lua, and in multiplayer the SERVER owns players'
-- bodies: a wound put in on the victim's own client is overwritten within a second (measured). So the wound goes in
-- where the body is kept (single player; the server, F.serverFlight) and the server syncs the part to its player
-- (syncBodyPart + sendDamage, as vanilla's own server code does). It's set directly, as vanilla's debug health panel
-- does, at perPoint part health a point of the shot's damage (BodyDamage:DamageFromWeapon gave 30 a point on a client
-- but hundreds on a server), less the victim's clothing bullet protection on that part; the arrow lodges (tweezers
-- or a suture needle) and the part bleeds. Before 0.12 PvP arrows stuck in players but never hurt them.
F.PVP = { maxDamage = 3.0, perPoint = 30, bleedPerHp = 0.25,
          parts = { head = { "Head", "Neck" }, body = { "Torso_Upper", "Torso_Lower", "Torso_Upper" },
                    legs = { "UpperLeg_L", "UpperLeg_R", "LowerLeg_L", "LowerLeg_R" } } }

--- Hurt player p with an arrow / bolt for damage (the shot's, Fletcher's scale; capped at F.PVP.maxDamage: a client's
--- report can't ask for more) where it hit (zone: "head" | "body" | "legs"). Not on a multiplayer client (its change
--- wouldn't stick). Returns the part's health lost, or nil.
function F.hurtPlayer(p, damage, zone)
    if isClient() then return nil end
    local bd = p and p.getBodyDamage and p:getBodyDamage()
    if not bd then return nil end
    local P = F.PVP
    local names = P.parts[zone or "body"] or P.parts.body
    local part = BodyPartType[names[ZombRand(#names) + 1]]
    local bp = part and bd:getBodyPart(part)
    if not bp then return nil end
    local d = math.max(0.05, math.min(P.maxDamage, tonumber(damage) or 0))
    local def = 0
    pcall(function() def = p:getBodyPartClothingDefense(BodyPartType.ToIndex(part), false, true) or 0 end)
    local hp = d * P.perPoint * (1 - math.max(0, math.min(100, def)) / 100)
    if hp <= 0 then return 0 end
    bp:AddDamage(hp)
    bp:setHaveBullet(true, 0)
    bp:setBleedingTime(math.max(bp:getBleedingTime(), hp * P.bleedPerHp))
    if isServer() then
        pcall(function() syncBodyPart(bp, 0xFFFFFFFFFFF) end)
        pcall(function() sendDamage(p) end)
    end
    F.lastPlayerHurt = { player = p, damage = d, hp = hp, defense = def, zone = zone, part = tostring(part) }
    return hp
end

--- The other players a shooter can see here (split-screen players; online players in multiplayer)
local function otherPlayers(shooter)
    local out = {}
    local ok, online = pcall(function() return getOnlinePlayers and getOnlinePlayers() end)
    if ok and online and online:size() > 0 then
        for i = 0, online:size() - 1 do local p = online:get(i); if p ~= shooter then table.insert(out, p) end end
    else
        for i = 0, getNumActivePlayers() - 1 do
            local p = getSpecificPlayer(i)
            if p and p ~= shooter then table.insert(out, p) end
        end
    end
    return out
end
F.otherPlayers = otherPlayers

--- The lowest level under (x, y): a basement's (B42: negative), else 0
function F.minLevelAt(x, y)
    local g = getCell():getGridSquare(math.floor(x), math.floor(y), 0)
    local ch = g and g:getChunk()
    return ch and ch.getMinLevel and math.min(0, ch:getMinLevel()) or 0
end

-- The highest level with anything built on it in the chunk a square belongs to (IsoChunk.getMaxLevel), kept per
-- square for F.CHUNK_TOP_TICKS. The cursor pick, the aim point, the window pick and the controller pick look through
-- the levels above the archer every frame, square by square: on open ground there is nothing up there, and reading a
-- missing square is a Java call each (0.12.1: ~250 of them a frame while aiming, 3 ms on a Mac).
F.CHUNK_TOP_TICKS = 120          -- (~2 s: a floor built or a roof lost shows up then)
F.chunkTops = F.chunkTops or {}
F.chunkTopsTick = F.chunkTopsTick or -1e9

--- The chunk's top level at whole square (x, y); -1 where no square is loaded. A level above it has no square there.
function F.chunkTop(x, y)
    local tick = F.tickCount or 0
    if tick - F.chunkTopsTick > F.CHUNK_TOP_TICKS then F.chunkTops, F.chunkTopsTick = {}, tick end
    local key = x * 100003 + y
    local top = F.chunkTops[key]
    if top == nil then
        local g = getCell():getGridSquare(x, y, 0)
        top = g and g:getChunk():getMaxLevel() or -1
        F.chunkTops[key] = top
    end
    return top
end

--- Is level lz at (x, y) something the iso view draws over the archer's own level: a floor or a roof up there,
--- and not an upper floor of the building the archer is inside (the game cuts those away)?
function F.visibleAbove(shooter, x, y, lz)
    local cell, fx, fy = getCell(), math.floor(x), math.floor(y)
    if F.chunkTop(fx, fy) < lz then return false end          -- (nothing built that high in that chunk: no square)
    local sq = cell:getGridSquare(fx, fy, lz)
    if not sq then return false end
    -- (a roof square belongs to no building: the floors under it say whose it is)
    local mine = shooter.getBuilding and shooter:getBuilding()
    if mine then
        for l = lz, math.floor(shooter:getZ()), -1 do
            local s = cell:getGridSquare(fx, fy, l)
            if s and s:getBuilding() == mine then return false end
        end
    end
    return sq:hasFloor() or F.isRoof(sq)
end

--- A roof tile on this square (a sloped roof edge has one but no floor: arrows land on it all the same)
function F.isRoof(sq)
    local objs = sq and sq:getObjects()
    for i = 0, (objs and objs:size() or 0) - 1 do
        local sp = objs:get(i):getSprite()
        local n = sp and sp:getName()
        if n and tostring(n):find("^roofs_") then return true end
    end
    return false
end

--- The screen point the archer aims at in the iso view: the mouse; on a controller with the precision-aim button held
--- (AimingMode RANGED_PRECISE*), where the game's aiming ring goes: zombie.input.AimingReticle, not exposed to Lua,
--- worked out the same way from the aiming stick (each axis: |a| over 0.2..0.99 eased out to 0.01 / zoom .. 0.98,
--- times the half screen around its centre, raised by the chest height). Fletcher draws a controller's reticle itself
--- (AimMark.lua F.padRingUpdate), gliding there like the game's: the point is that reticle (F.padRingPoint). nil: a
--- controller without precise aim (the reticle sits just ahead: F.padIsoTarget along the screen line to it).
function F.aimScreenPoint(shooter)
    if not (shooter:isLocalPlayer() and getMouseX) then return nil end
    local jid = shooter.getJoypadBind and shooter:getJoypadBind() or -1
    if jid == -1 then return getMouseX(), getMouseY() end
    local ok, mode = pcall(function() return tostring(shooter:getAimingMode()) end)
    if not (ok and mode and mode:find("^RANGED_PRECISE")) or not getJoypadAimingAxisX then return nil end
    -- (Fletcher draws a controller's reticle itself, gliding toward the stick like the game's: aim where it is)
    if F.padRingPoint then
        local rx, ry = F.padRingPoint(shooter)        -- (not "F.padRingPoint and ...": that keeps one value)
        if rx then return rx, ry end
    end
    return F.padStickPoint(shooter)
end

local paneQuad = { { 0, 0 }, { 0, 0 }, { 0, 0 }, { 0, 0 } }     -- (F.windowAt's pane on screen, reused)

-- (screen point (px, py) inside the convex quad q = four { x, y }: the same side of every edge)
local function inQuad(px, py, q)
    local side
    for i = 1, 4 do
        local a, b = q[i], q[i % 4 + 1]
        local c = (b[1] - a[1]) * (py - a[2]) - (b[2] - a[2]) * (px - a[1])
        if c ~= 0 then
            if side == nil then side = c > 0 elseif side ~= (c > 0) then return false end
        end
    end
    return true
end

--- The window pane drawn under screen point (mx, my) on a level above the archer (the iso view): the window, the
--- middle of its edge (x, y) and its level, within maxD tiles. A cursor on an upstairs window otherwise maps to the
--- floor inside the room, beside the window (screen "up" is diagonal in the world: F.aimPoint), and the shot hit
--- the brick next to it. Each pane near the cursor's line (its edge, sillH..windowTop up) is projected to the
--- screen and tested; not the archer's own building's (its upper floors are cut away).
function F.windowAt(shooter, mx, my, maxD)
    local pn, z, cell = shooter:getPlayerNum(), math.floor(shooter:getZ()), getCell()
    local mine = shooter.getBuilding and shooter:getBuilding()
    local fM = F.PROJ.floorM
    local lo, hi = F.PROJ.sillH / fM, F.PROJ.windowTop / fM
    local sx, sy = shooter:getX(), shooter:getY()
    for lz = z + F.PROJ.pickLevelsUp, z + 1, -1 do
        local hz = lz + (lo + hi) / 2
        local cx, cy = screenToIsoX(pn, mx, my, hz), screenToIsoY(pn, mx, my, hz)
        if cx and cy then
            for x = math.floor(cx) - 1, math.floor(cx) + 1 do for y = math.floor(cy) - 1, math.floor(cy) + 1 do
                local sq = F.chunkTop(x, y) >= lz and cell:getGridSquare(x, y, lz) or nil
                if sq and not (mine and sq:getBuilding() == mine) then
                    local objs = sq:getObjects()
                    for i = 0, objs:size() - 1 do
                        local w = objs:get(i)
                        if instanceof(w, "IsoWindow") then
                            local n = w:getNorth()
                            local x1, y1 = n and x + 1 or x, n and y or y + 1
                            local q = paneQuad
                            q[1][1], q[1][2] = isoToScreenX(pn, x, y, lz + lo), isoToScreenY(pn, x, y, lz + lo)
                            q[2][1], q[2][2] = isoToScreenX(pn, x1, y1, lz + lo), isoToScreenY(pn, x1, y1, lz + lo)
                            q[3][1], q[3][2] = isoToScreenX(pn, x1, y1, lz + hi), isoToScreenY(pn, x1, y1, lz + hi)
                            q[4][1], q[4][2] = isoToScreenX(pn, x, y, lz + hi), isoToScreenY(pn, x, y, lz + hi)
                            local ex, ey = (x + x1) / 2, (y + y1) / 2
                            if inQuad(mx, my, q) and (not maxD or IsoUtils.DistanceTo(ex, ey, sx, sy) <= maxD) then
                                return w, ex, ey, lz
                            end
                        end
                    end
                end
            end end
        end
    end
    return nil
end

--- F.windowAt for the local player's aim this moment (the reticle): kept while the aim point and the archer stay put,
--- re-picked at most every F.PROJ.windowPickMs otherwise. Returns the same values (nil: none).
function F.aimWindow(shooter, maxD)
    if not shooter:isLocalPlayer() or (F.viewpointView and F.viewpointView(shooter)) then return nil end
    local mx, my = F.aimScreenPoint(shooter)
    if not mx then return nil end
    local c, now = F.aimWindowCache, getTimestampMs()
    local x, y = shooter:getX(), shooter:getY()
    if c and c.shooter == shooter and c.mx == mx and c.my == my and c.x == x and c.y == y and c.maxD == maxD then
        return c.w, c.wx, c.wy, c.wl
    end
    if c and c.shooter == shooter and now - c.t < F.PROJ.windowPickMs then return c.w, c.wx, c.wy, c.wl end
    local w, wx, wy, wl = F.windowAt(shooter, mx, my, maxD)
    F.aimWindowCache = { shooter = shooter, mx = mx, my = my, x = x, y = y, maxD = maxD, t = now,
                         w = w, wx = wx, wy = wy, wl = wl }
    return w, wx, wy, wl
end

--- Where the stick puts the game's precise-aim ring once it has got there (the ring glides there: AimMark.lua)
function F.padStickPoint(shooter)
    local jid = shooter:getJoypadBind()
    local pn = shooter:getPlayerNum()
    local zoom = getCore():getZoom(pn)
    local function renorm(a)
        local s = a > 0 and 1 or (a < 0 and -1 or 0)
        local t = math.max(0, math.min(1, (a * s - 0.2) / 0.79))
        local e = t * t                                       -- (the game's LerpType.EaseOutQuad is t*t, despite its name)
        return (0.01 / zoom + (0.98 - 0.01 / zoom) * e) * s
    end
    local cx = getPlayerScreenWidth(pn) / 2
    local cy = getPlayerScreenHeight(pn) / 2 - shooter:getScreenChestHeight()
    return getPlayerScreenLeft(pn) + cx * (1 + renorm(getJoypadAimingAxisX(jid))),
           getPlayerScreenTop(pn) + cy * (1 + renorm(getJoypadAimingAxisY(jid)))
end

-- The archery targets near the cursor: the 5x5 squares round the ground point under it, on each level the pick looks
-- at (a square only on levels its chunk reaches). Bales don't move, so the squares are looked through again only when
-- that point moves to another square or after F.TARGET_PICK_MS (a bale dropped on a square that held none shows up
-- then); a square that held one is read again every time (F.squareTargets: a bale picked up, put back or turned
-- shows at once). It used to be 100 square reads a frame.
F.TARGET_PICK_MS = 300
local targetPick = { squares = {} }
local function targetsNear(pn, mx, my, gx, gy, zTop, zLow)
    local now = getTimestampMs()
    local kx, ky = math.floor(gx), math.floor(gy)
    local c = targetPick
    if not (c.kx == kx and c.ky == ky and c.zTop == zTop and c.zLow == zLow and c.pn == pn and c.t and now - c.t < F.TARGET_PICK_MS) then
        local squares, cell = {}, getCell()
        for lz = zTop, zLow, -1 do
            local lx, ly = screenToIsoX(pn, mx, my, lz), screenToIsoY(pn, mx, my, lz)
            if lx and ly then
                local x0, y0 = math.floor(lx), math.floor(ly)
                for dx = -2, 2 do for dy = -2, 2 do
                    local x, y = x0 + dx, y0 + dy
                    if lz <= 0 or F.chunkTop(x, y) >= lz then
                        local sq = cell:getGridSquare(x, y, lz)
                        if sq and #F.squareTargets(sq) > 0 then squares[#squares + 1] = sq end
                    end
                end end
            end
        end
        c.kx, c.ky, c.zTop, c.zLow, c.pn, c.t, c.squares = kx, ky, zTop, zLow, pn, now, squares
    end
    return c.squares
end
F.targetPickReset = function() targetPick.t = nil end        -- (tests: a bale placed on a bare square just now)

--- What's under the mouse and the height on it (metres) the mouse points at, or nil: a zombie, an
--- animal, another player, or an archery target. In the isometric view the ground point under the
--- cursor is well BEHIND a body whose head it is on (or behind the top of a bale), so aiming at that
--- point flew over them: the shot goes at what the player sees instead.
function F.cursorTarget(shooter, range)
    if not (shooter:isLocalPlayer() and getMouseX) then return nil end
    if F.viewpointAim then          -- ViewPoint's 3D view: aim assist (client/Fletcher/Viewpoint.lua)
        local inView, t, h = F.viewpointAim(shooter, range)
        if inView then return t, h end
    end
    local mx, my = F.aimScreenPoint(shooter)   -- (a controller without precise aim: F.padIsoTarget, at the shot)
    if not mx then return nil end
    local pn, z = shooter:getPlayerNum(), math.floor(shooter:getZ())
    local zTop, zLow = z + F.PROJ.pickLevelsUp, math.max(F.minLevelAt(shooter:getX(), shooter:getY()), z - F.PROJ.pickLevelsDown)
    local sx, sy = shooter:getX(), shooter:getY()
    local floorPx = isoToScreenY(pn, sx, sy, z + 1) - isoToScreenY(pn, sx, sy, z)       -- negative: up
    local best, bestH, bestFy
    local PR = F.PROJ
    local bodyTop, proneTop, pickW, floorM = PR.bodyTop, PR.proneTop, PR.pickWidth, PR.floorM
    local pad = math.abs(floorPx) * 0.06
    -- on the shooter's level or one below it (from upstairs: the street), each where it stands on screen
    -- top: height (m); widthK: a wider pick on screen (a prone zombie, a long animal, a bale). A zombie comes
    -- with the tallest, widest body it could have (zombie = true): whether it lies on the ground (several calls) is
    -- asked only once it is under the cursor on screen, and most on the squares read are not
    local function consider(o, ox, oy, oz, top, widthK, zombie)
        local lz = math.floor(oz)
        if lz > zTop or lz < zLow or IsoUtils.DistanceTo(ox, oy, sx, sy) > range + 3 then return end
        -- (at its real height: on the stairs it stands between two levels)
        local fx, fy = isoToScreenX(pn, ox, oy, oz), isoToScreenY(pn, ox, oy, oz)
        if my > fy + pad or my < fy + floorPx * (top / floorM) - pad then return end
        local halfW1 = math.abs(isoToScreenX(pn, ox + pickW, oy - pickW, oz) - fx)
        if math.abs(mx - fx) > halfW1 * widthK then return end
        if zombie then
            local low = onGround(o)
            top, widthK = low and proneTop or bodyTop, low and 2.5 or 1
        end
        local headY = fy + floorPx * (top / floorM)
        if math.abs(mx - fx) > halfW1 * widthK or my < headY - pad then return end
        -- above the archer only what the view shows: not inside the archer's own building (cut away), and not a
        -- body the game draws faded out (indoors, out of sight)
        if lz > z then
            local osq = getCell():getGridSquare(math.floor(ox), math.floor(oy), lz)
            if not (F.visibleAbove(shooter, ox, oy, lz)
                and ((osq and osq:isOutside()) or not (o.getAlpha and o:getAlpha(pn) < 0.3))) then return end   -- (on a roof / balcony: in the open)
        end
        -- overlapping: the one in front (lower on screen) is the one the player sees
        if not bestFy or fy > bestFy then
            best, bestFy = o, fy
            bestH = math.max(0.05, math.min(top, (fy - my) / (fy - headY) * top))
        end
    end
    local function considerZombie(o)
        if not o:isDead() then consider(o, o:getX(), o:getY(), o:getZ(), bodyTop, 2.5, true) end
    end
    local list = getCell():getZombieList()
    local gx, gy = screenToIsoX(pn, mx, my, z), screenToIsoY(pn, mx, my, z)
    if list:size() <= F.PROJ.pickScanMax or not (gx and gy) then
        for i = 0, list:size() - 1 do considerZombie(list:get(i)) end
    else
        -- many zombies: only the squares one under the cursor can stand on. A body's top is at most
        -- F.PROJ.bodyTop over its feet, which on the iso screen is under 2 tiles towards the viewer
        -- (+x +y) from the ground point under the cursor; a prone one is wider (F.PROJ.pickSquares)
        local cell, R = getCell(), F.PROJ.pickSquares
        for lz = zTop, zLow, -1 do
            local lx, ly = screenToIsoX(pn, mx, my, lz), screenToIsoY(pn, mx, my, lz)
            local x0, y0 = math.floor(lx or gx), math.floor(ly or gy)
            for dx = R[1], R[2] do for dy = R[1], R[2] do
                local x, y = x0 + dx, y0 + dy
                if lz <= 0 or F.chunkTop(x, y) >= lz then          -- (nothing built that high there: no square to read)
                    local sq = cell:getGridSquare(x, y, lz)
                    local mo = sq and sq:getMovingObjects()
                    for i = 0, (mo and mo:size() or 0) - 1 do
                        local o = mo:get(i)
                        if instanceof(o, "IsoZombie") then considerZombie(o) end
                    end
                end
            end end
        end
    end
    local animals = getCell().getAnimals and getCell():getAnimals()
    for i = 0, (animals and animals:size() or 0) - 1 do
        local a = animals:get(i)
        if not a:isDead() then
            local r, top = F.animalShape(a)
            consider(a, a:getX(), a:getY(), a:getZ(), top, math.max(1, r / F.PROJ.pickWidth * 1.6))
        end
    end
    for _, p in ipairs(otherPlayers(shooter)) do
        if not p:isDead() then consider(p, p:getX(), p:getY(), p:getZ(), F.PROJ.bodyTop, 1) end
    end
    -- archery targets: world items on the squares around the ground point under the cursor (a bale
    -- is low, so that point is never more than a couple of tiles off)
    if F.TARGET and gx and gy then
        local squares = targetsNear(pn, mx, my, gx, gy, zTop, zLow)
        local widthK = math.max(F.TARGET.w, F.TARGET.d) / 2 / F.PROJ.pickWidth
        for s = 1, #squares do
            local sq = squares[s]
            local list = F.squareTargets(sq)                     -- (what lies there now)
            for i = 1, #list do
                local wo = list[i].wo
                consider(wo, sq:getX() + wo:getOffX(), sq:getY() + wo:getOffY(), sq:getZ(), F.TARGET.top, widthK)
            end
        end
    end
    return best, bestH
end

--- A controller in the iso view (no cursor; precise aim not held): the line on SCREEN from the archer's chest
--- toward Fletcher's reticle (the way the character faces), as the player points the stick at what they see. Up to
--- 0.10.2 this was a 7-degree cone along the facing in the WORLD: in the iso view pointing the stick at a zombie's
--- head faces a spot on the ground tiles behind it, out of the cone, and the arrow went on past it ("over the head").
--- Returns { pn, ox, oy, dx, dy } (screen px, a unit direction) or nil.
function F.padScreenRay(shooter)
    if not (shooter.getPlayerNum and isoToScreenX) then return nil end
    local pn = shooter:getPlayerNum()
    local ox, oy = F.padChestScreen(shooter)
    local dx, dy = F.padScreenDir(shooter)
    if not dx then return nil end
    local len = math.sqrt(dx * dx + dy * dy)
    if len < 1e-6 then return nil end
    return { pn = pn, ox = ox, oy = oy, dx = dx / len, dy = dy / len }
end

--- The archer's chest on screen (px): where a controller's screen line starts
function F.padChestScreen(shooter)
    local pn = shooter:getPlayerNum()
    local sx, sy, cz = shooter:getX(), shooter:getY(), shooter:getZ() + F.PROJ.padAssist.chestH / F.PROJ.floorM
    return isoToScreenX(pn, sx, sy, cz), isoToScreenY(pn, sx, sy, cz)
end

--- The way a controller points on screen (not unit length; x right, y down), the way the game's ring sits
--- (AimMark.lua F.padRingUpdate): with the aim key held and the stick pushed, from the screen's centre toward the
--- stick point (F.padStickPoint: the direction the ring takes, aimFixedDistance); otherwise the character's ANIMATED
--- facing as drawn (snapAimInFrontOfPlayer). Also returns the length of one tile that way on screen.
function F.padScreenDir(shooter)
    local pn = shooter:getPlayerNum()
    local jid = shooter.getJoypadBind and shooter:getJoypadBind() or -1
    local ox, oy = F.padChestScreen(shooter)
    local f
    if shooter.getAnimForwardDirection and Vector2 then
        local ok, v = pcall(function() return shooter:getAnimForwardDirection(Vector2.new()) end)
        if ok then f = v end
    end
    f = f or shooter:getForwardDirection()
    local sx, sy, cz = shooter:getX(), shooter:getY(), shooter:getZ() + F.PROJ.padAssist.chestH / F.PROJ.floorM
    local fx = isoToScreenX(pn, sx + f:getX(), sy + f:getY(), cz) - ox
    local fy = isoToScreenY(pn, sx + f:getX(), sy + f:getY(), cz) - oy
    local tile = math.sqrt(fx * fx + fy * fy)
    if jid ~= -1 and getJoypadAimingAxisX and shooter.isAimKeyDown then
        local okK, key = pcall(function() return shooter:isAimKeyDown() end)
        local ax, ay = getJoypadAimingAxisX(jid), getJoypadAimingAxisY(jid)
        if okK and key and ax * ax + ay * ay >= F.PROJ.padAssist.stickMin * F.PROJ.padAssist.stickMin then
            local tx, ty = F.padStickPoint(shooter)
            local cx = getPlayerScreenLeft(pn) + getPlayerScreenWidth(pn) / 2
            local cy = getPlayerScreenTop(pn) + getPlayerScreenHeight(pn) / 2 - shooter:getScreenChestHeight()
            if math.abs(tx - cx) + math.abs(ty - cy) > 1e-3 then return tx - cx, ty - cy, tile end
        end
    end
    if tile < 1e-6 then return nil end
    return fx, fy, tile
end

--- The body a controller's screen line (F.padScreenRay, or `ray`) meets first, across levels like the cursor pick,
--- and the height on it the line crosses (metres): pointing at the head is a head shot. A stick isn't a mouse: the
--- line may pass a little beside the body, more the farther it is (padAssist.angle). nil: nothing along it.
function F.padIsoTarget(shooter, range, ray)
    ray = ray or F.padScreenRay(shooter)
    if not ray then return nil end
    local A, pn = F.PROJ.padAssist, ray.pn
    local sx, sy, z = shooter:getX(), shooter:getY(), math.floor(shooter:getZ())
    local zTop, zLow = z + F.PROJ.pickLevelsUp, math.max(F.minLevelAt(sx, sy), z - F.PROJ.pickLevelsDown)
    local tanA, len = math.tan(math.rad(A.angle)), range + 3
    local best, bestScore, bestAlong, bestH
    local function consider(o, top, r)
        if o == shooter or (o.isDead and o:isDead()) then return end
        local ox, oy, oz = o:getX(), o:getY(), o:getZ()
        local lz = math.floor(oz)
        if lz > zTop or lz < zLow then return end
        if lz > z and not F.visibleAbove(shooter, ox, oy, lz) then return end
        local wd = IsoUtils.DistanceTo(ox, oy, sx, sy)
        if wd < A.minAlong or wd > len then return end
        -- the body on screen: a line from its feet up to its top, this wide
        local fx, fy = isoToScreenX(pn, ox, oy, oz), isoToScreenY(pn, ox, oy, oz)
        local floorPx = isoToScreenY(pn, ox, oy, oz + 1) - fy                   -- (negative: up)
        local hy = fy + floorPx * (top / F.PROJ.floorM)
        local halfW = math.abs(isoToScreenX(pn, ox + r, oy - r, oz) - fx)
        -- where the screen line meets that body: at its x if it gets there, clamped to the body; else its nearer end
        local hitY, along
        if math.abs(ray.dx) > 1e-4 then
            local t = (fx - ray.ox) / ray.dx
            if t > 0 then hitY, along = ray.oy + t * ray.dy, t end
        end
        if hitY then
            hitY = math.max(hy, math.min(fy, hitY))
        else
            local vx1, vy1, vx2, vy2 = fx - ray.ox, hy - ray.oy, fx - ray.ox, fy - ray.oy
            if math.abs(vx1 * ray.dy - vy1 * ray.dx) < math.abs(vx2 * ray.dy - vy2 * ray.dx) then hitY = hy else hitY = fy end
        end
        local vx, vy = fx - ray.ox, hitY - ray.oy
        along = vx * ray.dx + vy * ray.dy
        if along <= 0 then return end
        local dist = math.abs(vx * ray.dy - vy * ray.dx)                       -- (screen px off the line)
        if dist > halfW + along * tanA then return end
        local score = dist / math.max(1, along)
        if not bestScore or score < bestScore - 1e-4 or (math.abs(score - bestScore) <= 1e-4 and along < bestAlong) then
            best, bestScore, bestAlong = o, score, along
            bestH = math.max(0.05, math.min(top, (fy - hitY) / math.max(1e-6, fy - hy) * top))
        end
    end
    local function considerZombie(o)
        local low = onGround(o)
        consider(o, low and F.PROJ.proneTop or F.PROJ.bodyTop, low and F.PROJ.pickWidth * 2.5 or F.PROJ.pickWidth)
    end
    local list = getCell():getZombieList()
    if list:size() <= F.PROJ.pickScanMax then
        for i = 0, list:size() - 1 do considerZombie(list:get(i)) end
    else
        -- many zombies: the squares around the facing line (the screen line points the same way on the ground)
        local f = shooter:getForwardDirection()
        local fx, fy = f:getX(), f:getY()
        local cell, seen = getCell(), {}
        for d = 1, len do
            local w = math.ceil(math.max(A.near, d * tanA)) + 3       -- (+3: a head points tiles behind the feet)
            local cx, cy = math.floor(sx + fx * d), math.floor(sy + fy * d)
            for ox = -w, w do for oy = -w, w do
                local key = (cx + ox) * 100003 + (cy + oy)
                if not seen[key] then
                    seen[key] = true
                    local topHere = math.min(zTop, F.chunkTop(cx + ox, cy + oy))     -- (no squares above the chunk's top)
                    for lz = zLow, topHere do
                        local sq = cell:getGridSquare(cx + ox, cy + oy, lz)
                        local mo = sq and sq:getMovingObjects()
                        for i = 0, (mo and mo:size() or 0) - 1 do
                            local o = mo:get(i)
                            if instanceof(o, "IsoZombie") then considerZombie(o) end
                        end
                    end
                end
            end end
        end
    end
    local animals = getCell().getAnimals and getCell():getAnimals()
    for i = 0, (animals and animals:size() or 0) - 1 do
        local a = animals:get(i)
        local r, top = F.animalShape(a)
        consider(a, top, r)
    end
    for _, p in ipairs(otherPlayers(shooter)) do consider(p, F.PROJ.bodyTop, F.PROJ.pickWidth) end
    if best then return best, bestH end
    return nil
end

--- Where a shooter aims: the world point under the mouse, or ahead on a controller
local aimPointMemo = {}
function F.aimPoint(shooter, range)
    local z = math.floor(shooter:getZ())
    if F.viewpointAimPoint and shooter:isLocalPlayer() then      -- (ViewPoint: mouse or controller)
        local vx, vy = F.viewpointAimPoint(shooter, range)
        if vx then return vx, vy end
    end
    local mx, my = F.aimScreenPoint(shooter)
    if mx then
        local pn = shooter:getPlayerNum()
        -- (the same cursor in the same frame asks the same squares: the reticle and the lob pose both ask)
        local m = aimPointMemo
        if m.frame == F.uiFrame and m.tick == F.tickCount and m.shooter == shooter and m.mx == mx and m.my == my
            and m.range == range and m.z == z then
            return m.x, m.y, m.lz
        end
        local ax, ay, al = F.aimPointIso(shooter, pn, mx, my, z)
        m.frame, m.tick, m.shooter, m.mx, m.my, m.range, m.z, m.x, m.y, m.lz = F.uiFrame, F.tickCount, shooter, mx, my, range, z, ax, ay, al
        return ax, ay, al
    end
    -- (a controller, nothing targeted: ahead, at the floor that's really there: from a roof, the ground below,
    -- not roof height, which flew on far past)
    local d = shooter:getForwardDirection()
    local ax, ay = shooter:getX() + d:getX() * range * 0.6, shooter:getY() + d:getY() * range * 0.6
    local lz = F.floorBelow(ax, ay, z)
    return ax, ay, lz
end

--- The iso view's point under screen (mx, my) for a shooter on level z: x, y and the level (see F.aimPoint)
function F.aimPointIso(shooter, pn, mx, my, z)
    -- what the view shows under the cursor, top down: a roof, balcony or upper floor above the archer (not
    -- of the building it's inside: cut away), else the highest real floor at or below its level (from a
    -- balcony: the ground outside, not the empty air at the balcony's level; in a basement, its floor).
    -- Third value: that level
    local sx, sy = shooter:getX(), shooter:getY()
    for lz = z + F.PROJ.pickLevelsUp, z + 1, -1 do
        local wx, wy = screenToIsoX(pn, mx, my, lz), screenToIsoY(pn, mx, my, lz)
        if wx and wy and F.visibleAbove(shooter, wx, wy, lz) then return wx, wy, lz end
    end
    local ground = math.min(0, z)                  -- (in a basement its floor; else the ground, level 0)
    for lz = z, math.min(ground, F.minLevelAt(sx, sy)), -1 do
        local wx, wy = screenToIsoX(pn, mx, my, lz), screenToIsoY(pn, mx, my, lz)
        if wx and wy and (lz == ground or F.floorBelow(wx, wy, lz) == lz) then return wx, wy, lz end
    end
    return nil
end

--- A new arrow in flight. opt: { shooter, bow, arrow, fl, tx, ty, aimH, aimLevel, from, terrain } (fl: its fletching; target point and height;
--- default: the zombie under the cursor at the height pointed at (F.cursorTarget), else F.aimPoint;
--- from = { x, y, z }: shoot from there instead of the shooter's spot, tests; terrain: a function (x, y) ->
--- ground metres to fly over, false for flat, nil: ViewPoint's terrain in its view, F.flightTerrain)
function F.newProjectile(opt)
    local shooter, bow = opt.shooter, opt.bow
    local def = F.bowDef(bow) or { kind = "bow", range = 18, damage = { 1, 1.5 }, hit = 50, crit = 10 }
    local stats = F.shotStats(def, opt.level or F.level(shooter), opt.arrow, bow, opt.fl, shooter)
    def = stats.seasoned and setmetatable({ range = stats.range }, { __index = def }) or def   -- (seasoned: farther)
    local speed = def.speed or F.PROJ.speed[def.kind] or 40
    local adef = F.ARROW_DEFS[opt.arrow or ""]
    if adef and adef.heavy then                     -- (a bomb arrow's payload: slower, and shorter)
        speed = speed * adef.heavy
        def = setmetatable({ range = def.range * adef.heavy }, { __index = def })
    end
    local tx, ty, aimH = opt.tx, opt.ty, opt.aimH or F.PROJ.aimH
    local aimOverShooter        -- (aimH is over the archer's ground, not the aim point's: ViewPoint's line of sight)
    local aimLevel = opt.aimLevel   -- (the level the aim point is on, when another than the archer's: a target below)
    local skyPitch                  -- (ViewPoint's view looking up at open sky: the camera's pitch, #36)
    local onto = opt.onto           -- (a surface above the archer: lobbed down onto it, the high arc)
    local windowShot, aimedBody     -- (at an upper-floor window's pane: F.windowAt; at a body: the lob's margin)
    -- a lob (the Lob key held: F.wantLob, client/Fletcher/Lob.lua): over what's in the way, down on the spot
    local lob = opt.lob
    if lob == nil and not tx and shooter and shooter:isLocalPlayer() and F.wantLob then lob = F.wantLob(shooter) end
    if not tx then
        -- (opt.pick: this frame's pick, already made by the reticle: the trajectory guide, client/Fletcher/Lob.lua)
        local target, h
        if opt.pick then target, h = opt.pick.t, opt.pick.h
        else target, h = F.cursorTarget(shooter, def.range * F.PROJ.maxRangeMul) end
        -- the iso view on a controller: the assist along the facing, once per shot (not the per-frame cursor pick)
        if not target and shooter:isLocalPlayer() and shooter.getJoypadBind and shooter:getJoypadBind() ~= -1
            and not F.aimScreenPoint(shooter) and not (F.viewpointView and F.viewpointView(shooter)) then
            target, h = F.padIsoTarget(shooter, def.range * F.PROJ.maxRangeMul)
        end
        local w, wx, wy, wl
        if not target and not lob and not opt.noWindow and shooter:isLocalPlayer() and not (F.viewpointView and F.viewpointView(shooter)) then
            local mx, my = F.aimScreenPoint(shooter)
            if mx then w, wx, wy, wl = F.windowAt(shooter, mx, my, def.range * F.PROJ.maxRangeMul) end
        end
        if target then
            tx, ty = F.targetXY(target)
            aimH, aimedBody = h, true
            if target.getZ then aimLevel = target:getZ() end       -- (its real height: on the stairs, between levels)
        elseif w then
            -- an upper-floor window under the cursor: at its pane's middle, on its level (through it, into the room)
            tx, ty, aimLevel = wx, wy, wl
            aimH, windowShot = (F.PROJ.sillH + F.PROJ.windowTop) / 2, true
        else
            tx, ty, aimLevel = F.aimPoint(shooter, def.range)
            -- an empty roof or upper floor above the archer: aimed at just over its surface (a lob onto the roof)
            if aimLevel and aimLevel > math.floor(shooter:getZ()) then aimH, onto = F.PROJ.surfaceAimH, true end
            -- ViewPoint's view with its camera bridge: the shot crosses the line of sight there
            local vh, overShooter, vLevel
            if F.viewpointAimHeight then vh, overShooter, vLevel = F.viewpointAimHeight(shooter, tx, ty) end
            if vh then aimH, aimOverShooter = vh, overShooter end
            if vLevel then aimLevel = vLevel end         -- (ViewPoint's dot on a lower floor: #34)
            -- OldPoint's overhead cursor on a roof or upper floor above the archer (its surface, not a body on it):
            -- that level's surface, lobbed onto like the iso view's (#iso levels)
            if vh and not overShooter and not vLevel and F.oldPointOverhead and F.oldPointOverhead() then
                local eps = F.VP_BELOW_EPS or 0.25
                local up = math.floor((vh + eps) / F.PROJ.floorM)
                if up >= 1 and vh - up * F.PROJ.floorM < 0.5 then
                    aimLevel = math.floor(shooter:getZ()) + up
                    aimH, onto = F.PROJ.surfaceAimH, true
                end
            end
            if F.viewpointSkyPitch then skyPitch = F.viewpointSkyPitch(shooter) end
            -- a bowfishing arrow pointed at water goes into the water there (Bowfishing.lua)
            if F.isFishingArrow and F.isFishingArrow(opt.arrow) and F.isFishWater(tx, ty) then aimH, aimOverShooter = 0, false end
        end
        F.lastAim = { target = target, h = aimH, tx = tx, ty = ty, sky = skyPitch, onto = onto, window = windowShot, lob = lob,
                      dot = F.viewpointDot and shooter and F.viewpointDot(shooter) or nil }
    end
    -- (a trap's shot on a server has no shooter: its launch point is opt.from)
    local x0, y0 = shooter and shooter:getX() or 0, shooter and shooter:getY() or 0
    if opt.from then x0, y0 = opt.from.x, opt.from.y end
    -- ViewPoint's elevated terrain (client/Fletcher/Viewpoint.lua): the flight goes over the ground as drawn,
    -- and the aim point's ground may be higher or lower than the archer's
    local terrain = opt.terrain
    if terrain == nil and F.flightTerrain then terrain = F.flightTerrain(shooter) end
    local g0 = terrain and terrain(x0, y0)
    if not g0 then terrain = nil end
    local rise = 0
    if terrain and not aimOverShooter then rise = (terrain(tx, ty) or g0) - g0 end
    -- an aim point on another level (from upstairs, a zombie in the street): its floor is that much lower
    local z0 = opt.from and opt.from.z or (shooter and shooter:getZ() or 0)      -- (real Z: an archer on the stairs)
    if aimLevel and aimLevel ~= z0 and not aimOverShooter then rise = rise + (aimLevel - z0) * F.PROJ.floorM end
    if F.lastAim and not opt.tx then F.lastAim.rise = rise end
    local dx, dy = tx - x0, ty - y0
    local dist = math.sqrt(dx * dx + dy * dy)
    if dist < 0.01 then
        local f = shooter:getForwardDirection(); dx, dy, dist = f:getX(), f:getY(), 1
    end
    local yaw = math.atan2(dy, dx)
    -- past the effective range the archer lobs it: harder to place
    local spread = opt.noSpread and 0 or math.rad(F.shotSpread(shooter, stats)) * (1 + math.max(0, dist - def.range) / def.range * F.PROJ.longSpread)
    -- a lob up onto a roof or upper floor: harder the higher it goes, much less so with Archery (F.lobUpSpread)
    local upFloors = lob and aimLevel and (aimLevel - math.floor(z0)) or 0
    if upFloors > 0 and spread > 0 then
        local adv = opt.lobPower ~= nil or (not opt.tx and shooter and F.lobPower and F.lobPower(shooter) ~= nil)
        spread = spread * (1 + upFloors * F.lobUpSpread(opt.level or F.level(shooter)) * (adv and F.PROJ.lob.up.advanced or 1))
    end
    local releaseH = opt.releaseH or F.PROJ.releaseH
    yaw = yaw + gauss() * spread
    -- the angle that lands it at aimH on the aim point (the low arc of the ballistic solution), out
    -- to maxRangeMul x the bow's range; farther, the 45 degree lob falls short
    local d = math.max(1, math.min(dist, def.range * F.PROJ.maxRangeMul))
    local g, v2 = F.PROJ.gravity, speed * speed
    local disc = v2 * v2 - g * (g * d * d + 2 * (aimH + rise - releaseH) * v2)
    local tanP = disc >= 0 and (v2 - math.sqrt(disc)) / (g * d) or 1
    local pitch = math.min(math.rad(windowShot and F.PROJ.windowPitch or F.PROJ.maxPitch), math.atan(tanP))
    -- onto a roof or upper floor above: the flat arc is still climbing when it gets there (it hits the underside).
    -- An archer lobs it there instead, at part draw: 45 degrees (steeper if it has to be), the speed that drops it
    -- onto the spot (v^2 = g d^2 / (2 cos^2 a (d tan a - rise))), never more than a full draw
    if onto then
        local up = aimH + rise - releaseH
        for _, deg in ipairs({ 45, 60, 70 }) do
            local a = math.rad(deg)
            local k = d * math.tan(a) - up
            if k > 0.2 then
                local lobV = math.sqrt(g * d * d / (2 * math.cos(a) ^ 2 * k))
                if lobV <= speed then pitch, speed = a, lobV end
                break
            end
        end
    end
    -- looking up at open sky in ViewPoint's view: launched where the camera looks (never lower than the
    -- solution above), up to the most a bow is drawn up to
    if skyPitch then pitch = math.max(pitch, math.min(math.rad(F.PROJ.maxSkyPitch), skyPitch)) end
    pitch = pitch + gauss() * spread * F.PROJ.pitchSpread
    local ch = math.cos(pitch)
    local p = {
        shooter = shooter, bow = bow, arrow = opt.arrow, fl = opt.fl, stats = stats, def = def,
        x = x0 + math.cos(yaw) * 0.4, y = y0 + math.sin(yaw) * 0.4,
        z = opt.from and opt.from.z or math.floor(shooter:getZ()),
        h = releaseH + (opt.from and 0 or (shooter and (shooter:getZ() - math.floor(shooter:getZ())) or 0) * F.PROJ.floorM),  -- (+ the stairs)
        noXp = opt.noXp, trap = opt.trap, spread = spread,     -- (spread: radians, one sigma: tests, the shot log)
        vx = math.cos(yaw) * speed * ch, vy = math.sin(yaw) * speed * ch, vh = math.sin(pitch) * speed,
        t = 0, hit = {},
        x0 = x0, y0 = y0,                       -- (where it was loosed from: bowfishing's strike test)
    }
    p.z0, p.window = p.z, windowShot == true    -- (its floor and an upstairs-window shot: XP, XpRules.lua)
    p.sq = getCell():getGridSquare(math.floor(p.x), math.floor(p.y), p.z)
    p.L = p.z + math.floor(p.h / F.PROJ.floorM)  -- (the level it flies through; p.z: the floor under it)
    p.under = p.sq ~= nil and not p.sq:isOutside()   -- (loosed indoors: under the ceiling; see stepProjectile)
    if terrain then p.terrain, p.g, p.rise = terrain, terrain(p.x, p.y) or g0, rise end    -- (p.h: over the ground at p.x, p.y)
    if not opt.tx then p.aim = F.lastAim end       -- (debug shot log)
    if skyPitch then
        -- a near-vertical sky shot can stay up past F.PROJ.maxTime (80 degrees at 40 m/s: about 8 s, which ends
        -- a flight as landed): its own time to come back to the ground, and a second to spare
        local g = F.PROJ.gravity
        local up = (p.vh + math.sqrt(p.vh * p.vh + 2 * g * math.max(0, p.h))) / g
        p.maxTime = math.max(F.PROJ.maxTime, up + 1)
    end
    -- aimed by ViewPoint's dot: judged on the body as ViewPoint draws it (client/Fletcher/Viewpoint.lua)
    if not opt.tx and F.lastAim and F.lastAim.dot and F.VP_DOT and F.VP_DOT.zones then p.zones = F.VP_DOT.zones end
    -- ViewPoint's view: a lob leaves along the camera (where ViewPoint holds the bow). An advanced lob: the charge is
    -- the power (F.lobCameraArc). The automatic one: the power that lands on the spot (the mark, or the crosshair's
    -- point as the lob began: Lob.lua F.lobSpotFor), F.lobCameraAuto. No spot (the sky, no mark): a normal shot
    local camView = lob and (opt.camPitch or (not opt.tx and shooter and F.viewpointView and F.viewpointView(shooter)))
    local camPower = camView and (opt.lobPower or (F.lobPower and F.lobPower(shooter)))
    local camSpot = camView and not camPower and (opt.lobSpot or (not opt.tx and F.lobSpotFor and F.lobSpotFor(shooter)))
    if camSpot then
        local cy, cp = opt.camYaw, opt.camPitch
        if cp == nil and F.viewpointCamera then cy, cp = F.viewpointCamera() end
        p.lob = F.lobCameraAuto(p, camSpot, cy, cp or 0, opt.noSpread and 0 or spread)
        if F.lastAim and not opt.tx then F.lastAim.lobDeg, F.lastAim.lob = p.lob.deg, true end
    elseif camView and not camPower then
        if F.lastAim and not opt.tx then F.lastAim.lob = nil end
    elseif camPower then
        local live = opt.lobPower == nil
        local cy, cp = opt.camYaw, opt.camPitch
        if cp == nil and F.viewpointCamera then cy, cp = F.viewpointCamera() end
        -- (a locked lob, client/Fletcher/Lob.lua: let go quickly, a tighter shot; late, a wider one)
        local timing = live and F.lobTimingSpread and F.lobTimingSpread(shooter) or 1
        p.lob = F.lobCameraArc(p, camPower, cy, cp or 0, opt.noSpread and 0 or spread * timing, opt.level or F.level(shooter))
        p.lob.timing = timing
        if live and F.lobShotTaken then F.lobShotTaken(shooter) end
        if F.lastAim and not opt.tx then F.lastAim.lobDeg, F.lastAim.lob = p.lob.deg, true end
    -- (onto a roof or upper floor too: the lob searches a clear arc up there; without the Lob key that's the fixed
    -- part-draw arc above, `onto`)
    elseif lob and not skyPitch and not aimOverShooter then
        -- (the angle the guide found for this aim, if it's showing one: tried first)
        local hint = opt.lobHint
        if hint == nil and not opt.tx and F.lobHint then hint = F.lobHint(shooter) end
        -- an advanced lob: the power the player charged sets the arc (F.lobPower, client/Fletcher/Lob.lua)
        local power, live = opt.lobPower, false
        if power == nil and not opt.tx and shooter and F.lobPower then power = F.lobPower(shooter); live = power ~= nil end
        if power then
            p.lob = F.lobPowerArc(p, tx, ty, aimH + rise, power, opt.noSpread and 0 or spread, opt.level or F.level(shooter))
            -- (the shot used the live charge: the next one charges from the start; the guide passes its own power)
            if live and F.lobShotTaken then F.lobShotTaken(shooter) end
        else
            p.lob = F.lobArc(p, tx, ty, aimH + rise, aimedBody, opt.noSpread and 0 or spread, hint, opt.dryMemo,
                upFloors > 0 and aimLevel or nil)
        end
        if F.lastAim and not opt.tx then F.lastAim.lobDeg = p.lob and p.lob.deg end
    end
    return p
end

-- distance from point (px, py) to segment (ax, ay)-(bx, by), and how far along it (0..1)
local function segDist(px, py, ax, ay, bx, by)
    local sx, sy = bx - ax, by - ay
    local l2 = sx * sx + sy * sy
    local t = l2 > 0 and math.max(0, math.min(1, ((px - ax) * sx + (py - ay) * sy) / l2)) or 0
    local cx, cy = ax + sx * t, ay + sy * t
    return math.sqrt((px - cx) ^ 2 + (py - cy) ^ 2), t
end


-- Animals (B42 hunting): radius from vanilla's AnimalDefinitions collisionSize (0 for chicks, rats and
-- mice: F.ANIMAL_MIN_R), body height per type (metres, a grown one). The top quarter is the vital
-- zone (head / heart-lung shot: F.PROJ.vital); no legs zone.
F.ANIMAL_TOP = {
    buck = 1.3, doe = 1.2, fawn = 0.85, cow = 1.5, bull = 1.6, cowcalf = 1.0, sow = 0.9, boar = 0.95,
    piglet = 0.45, ewe = 0.9, ram = 0.95, lamb = 0.6, rabbuck = 0.3, rabdoe = 0.3, rabkitten = 0.18,
    hen = 0.45, cockerel = 0.5, chick = 0.15, turkeyhen = 0.8, gobblers = 0.9, turkeypoult = 0.35,
    raccoonboar = 0.4, raccoonsow = 0.4, raccoonkit = 0.25, rat = 0.12, ratfemale = 0.12, ratbaby = 0.08,
    mouse = 0.08, mousefemale = 0.08, mousepups = 0.05,
}
F.ANIMAL_MIN_R = 0.12

--- An animal's hit shape: radius, body top (metres)
function F.animalShape(a)
    local t = a.getAnimalType and a:getAnimalType() or ""
    local def = AnimalDefinitions and AnimalDefinitions.animals and AnimalDefinitions.animals[t]
    local r = def and tonumber(def.collisionSize) or 0.3
    return math.max(F.ANIMAL_MIN_R, r), F.ANIMAL_TOP[t] or 0.8
end

--- The first zombie or animal the segment passes through (at the heights h0 -> h1), or nil. The
--- cell's lists, not squares: a character's square can lag a tile behind where it is.
local function targetOnPath(p, x1, y1, h1)
    local Z = p.zones or F.PROJ
    local best, bestT
    local minX, maxX = math.min(p.x, x1) - 1, math.max(p.x, x1) + 1
    local minY, maxY = math.min(p.y, y1) - 1, math.max(p.y, y1) + 1
    local function try(o, radius, top)
        local ox, oy = o:getX(), o:getY()
        if ox >= minX and ox <= maxX and oy >= minY and oy <= maxY and math.floor(o:getZ()) == p.z
                and not o:isDead() and not p.hit[o] then
            local d, t = segDist(ox, oy, p.x, p.y, x1, y1)
            if d <= radius then
                local h = p.h + (h1 - p.h) * t
                if h >= 0 and h <= top and (not bestT or t < bestT) then best, bestT = o, t end
            end
        end
    end
    local list = getCell():getZombieList()
    for i = 0, list:size() - 1 do
        local o = list:get(i)
        try(o, F.PROJ.radius, onGround(o) and Z.proneTop or Z.bodyTop)
    end
    local animals = getCell().getAnimals and getCell():getAnimals()
    for i = 0, (animals and animals:size() or 0) - 1 do
        local a = animals:get(i)
        local r, top = F.animalShape(a)
        try(a, r, top)
    end
    if p.shooter then
        for _, o in ipairs(otherPlayers(p.shooter)) do
            if F.canShootPlayer(p.shooter, o) then try(o, F.PROJ.radius, Z.bodyTop) end
        end
    end
    return best, bestT
end

--- What stands between neighbouring squares a and b for an arrow at height h: nil (clear) or
--- { what = "wall" | "glass" | "boards", material, window }
local function edgeAt(a, b, h, under)
    if a == b then return nil end
    if h > F.PROJ.wallTop and not under then return nil end  -- a lob, above the walls (not under a ceiling)
    local win = a:getWindowTo(b) or b:getWindowTo(a)
    if win then
        if h < F.PROJ.sillH or h > F.PROJ.windowTop then return { what = "wall", material = F.edgeMaterial(a, b) } end
        if win:isBarricaded() then return { what = "boards", material = "Wood" } end
        if win:isSmashed() or win:isDestroyed() or win:IsOpen() then return nil end
        return { what = "glass", window = win }
    end
    if a:getWindowThumpableTo(b) or b:getWindowThumpableTo(a) then return { what = "boards", material = "Wood" } end
    if a:isBlockedTo(b) or b:isBlockedTo(a) then
        if (a:isHoppableTo(b) or b:isHoppableTo(a)) and h > F.PROJ.fenceClear then return nil end
        local m = F.edgeMaterial(a, b)
        if m == "MetalWire" and rand() < F.PROJ.meshPass then return nil end     -- through the mesh
        return { what = "wall", material = m }
    end
    return nil
end
F.edgeAt = edgeAt

-- An edge where only one of the two squares exists (an upper floor's outer wall with open air outside,
-- where the game keeps no square): walls, windows and doors on a square's own west / north edge are on
-- that square, so only its own edge can hold anything. north: the north edge, else the west one.
local function edgeOwn(sq, north, h, under)
    if h > F.PROJ.wallTop and not under then return nil end
    local objs = sq:getObjects()
    for i = 0, objs:size() - 1 do
        local o = objs:get(i)
        if instanceof(o, "IsoWindow") and o:getNorth() == north then
            if h < F.PROJ.sillH or h > F.PROJ.windowTop then return { what = "wall", material = F.edgeMaterial(sq, nil) } end
            if o:isBarricaded() then return { what = "boards", material = "Wood" } end
            if o:isSmashed() or o:isDestroyed() or o:IsOpen() then return nil end
            return { what = "glass", window = o }
        elseif instanceof(o, "IsoDoor") and o:getNorth() == north then
            if o:IsOpen() then return nil end
            return { what = "wall", material = "Wood" }
        end
    end
    if sq:has(north and IsoFlagType.collideN or IsoFlagType.collideW) then
        return { what = "wall", material = F.edgeMaterial(sq, nil) }
    end
    return nil
end

--- What the arrow meets crossing from column (ax, ay) to the next column (bx, by) on level z, where
--- either square may be missing (open air on an upper level): edgeAt with both, edgeOwn with one.
--- under: the arrow is under a ceiling (p.under): walls reach it, nothing is flown over
function F.edgeCross(ax, ay, bx, by, z, h, under)
    local cell = getCell()
    local a, b = cell:getGridSquare(ax, ay, z), cell:getGridSquare(bx, by, z)
    if a and b then return edgeAt(a, b, h, under) end
    -- the edge is the west / north edge of the square on the east / south side
    local east, south = bx > ax, by > ay
    local owner = (bx ~= ax) and (east and b or a) or (south and b or a)
    if not owner then return nil end
    return edgeOwn(owner, bx == ax, h, under)
end

--- The floor under (x, y) at or below level z: its level and square, or nil (no square at any level:
--- off the map). Level 0 is the ground (any square); above it only a square with a floor counts.
function F.floorBelow(x, y, z)
    local cell = getCell()
    local fx, fy = math.floor(x), math.floor(y)
    local g = cell:getGridSquare(fx, fy, 0)
    if z < 0 then                                   -- a basement (B42): its floor at this level or below
        for lz = z, F.minLevelAt(x, y), -1 do
            local sq = cell:getGridSquare(fx, fy, lz)
            if sq and sq:hasFloor() then return lz, sq end
        end
        return nil
    end
    if z == 0 or not g then return g and 0 or nil, g end
    -- (no higher than the chunk's top level: an arrow shot up 80 m doesn't ask 27 empty levels a step)
    local top = math.min(z, g:getChunk():getMaxLevel())
    for lz = top, 1, -1 do
        local sq = cell:getGridSquare(fx, fy, lz)
        if sq and (sq:hasFloor() or F.isRoof(sq)) then return lz, sq end
    end
    return 0, g
end

-- Archery targets (Fletcher.ArcheryTarget lying in the world): a straw bale as drawn. The model
-- (bow_models.py target_model, 0.9 x 0.45 x 0.6 high) x its block's scale 0.7 (Fletcher_Items.txt):
-- across the faces w and face to face d in tiles; its top in shot heights (zombie-sized metres), where
-- a model unit stands ~1.8 high (measured against the character). The model's +Z (a face) points
-- along world angle (rotation - 90), like the arrows' (Flight.lua yawOffset).
F.TARGET_ITEM = "Fletcher.ArcheryTarget"
F.TARGET = { w = 0.63, d = 0.32, top = 0.75 }

--- The archery targets lying on a square: a list of { wo, it } (often empty). Kept per square and read
--- again only when its world items change (their count or the last one: a square's items are many Java
--- calls to look through, and aiming and flights ask every frame); a kept bale no longer on it is dropped.
F.squareTargetCache = {}
F.squareTargetCount = 0
F.SQUARE_TARGET_MAX = 4000      -- squares kept before the cache starts over (it would grow while travelling)
local NONE = {}
function F.squareTargets(sq)
    local w = sq:getWorldObjects()
    local n = w:size()
    if n == 0 then return NONE end
    local c = F.squareTargetCache[sq]
    local last = w:get(n - 1)                   -- (a pick-up and a drop keep the count: a drop goes last)
    if c and c.n == n and c.last == last then
        local ok = true
        for i = 1, #c.list do if not w:contains(c.list[i].wo) then ok = false; break end end   -- (a removed item can keep its square)
        if ok then return c.list end
    end
    local list = {}
    for i = 0, n - 1 do
        local wo = w:get(i)
        local it = wo:getItem()
        if it and it:getFullType() == F.TARGET_ITEM then list[#list + 1] = { wo = wo, it = it } end
    end
    if not c then
        F.squareTargetCount = F.squareTargetCount + 1
        if F.squareTargetCount > F.SQUARE_TARGET_MAX then F.squareTargetCache, F.squareTargetCount = {}, 1 end
    end
    F.squareTargetCache[sq] = { n = n, last = last, list = list }
    return list
end

--- Where the segment (x0, y0) -> (x1, y1) enters the target's footprint: t in [0, 1], or nil
function F.targetEntry(cx, cy, rotDeg, x0, y0, x1, y1)
    local a = math.rad(rotDeg - 90)
    local ez, ex = { math.cos(a), math.sin(a) }, { -math.sin(a), math.cos(a) }
    local function frame(x, y) local dx, dy = x - cx, y - cy; return dx * ex[1] + dy * ex[2], dx * ez[1] + dy * ez[2] end
    local u0, v0 = frame(x0, y0)
    local u1, v1 = frame(x1, y1)
    local lo, hi = 0, 1
    for _, s in ipairs({ { u0, u1 - u0, F.TARGET.w / 2 }, { v0, v1 - v0, F.TARGET.d / 2 } }) do
        local o, dd, half = s[1], s[2], s[3]
        if math.abs(dd) < 1e-9 then
            if math.abs(o) > half then return nil end
        else
            local ta, tb = (-half - o) / dd, (half - o) / dd
            if ta > tb then ta, tb = tb, ta end
            lo, hi = math.max(lo, ta), math.min(hi, tb)
            if lo > hi then return nil end
        end
    end
    return lo
end

--- The nearest archery target the step from p to (x1, y1, h1) runs into, or nil: (worldObject, t).
--- A bale is about a tile across, so it can stand over the squares next to its own: those are searched.
local function targetItemOnPath(p, x1, y1, h1)
    local cell = getCell()
    local seen, best, bestT = {}, nil, nil
    local function scan(sq)
        if not sq or seen[sq] then return end
        seen[sq] = true
        local w = sq:getWorldObjects()
        for i = 0, (w and w:size() or 0) - 1 do
            local wo = w:get(i)
            local it = wo:getItem()
            if it and it:getFullType() == F.TARGET_ITEM then
                local t = F.targetEntry(sq:getX() + wo:getOffX(), sq:getY() + wo:getOffY(), it:getWorldZRotation(), p.x, p.y, x1, y1)
                local h = t and p.h + (h1 - p.h) * t
                if h and h >= 0 and h <= F.TARGET.top and (not bestT or t < bestT) then best, bestT = wo, t end
            end
        end
    end
    scan(p.sq)
    local bx, by = math.floor(x1), math.floor(y1)
    for dx = -1, 1 do for dy = -1, 1 do scan(cell:getGridSquare(bx + dx, by + dy, p.z)) end end
    return best, bestT
end

local function turnBy(p, deg, keep, keepUp)
    local a = math.rad(deg)
    local c, sn = math.cos(a), math.sin(a)
    p.vx, p.vy = (p.vx * c - p.vy * sn) * keep, (p.vx * sn + p.vy * c) * keep
    p.vh = p.vh * (keepUp or keep)
end

--- How likely this arrow breaks on a hard surface (base x the arrow type's and its fletching's breakage)
function F.hardBreakChance(p, base)
    local def = F.ARROW_DEFS[p.arrow or ""]
    local fb = F.fletchDef and F.fletchDef(p.fl).breakage or 1
    return base * (def and def.breakage or 1) * fb
end

--- What a flight could hit this frame: the zombies, animals, players it may shoot and archery targets in a
--- box around the frame's path (+ F.PROJ.pathMargin). Gathered once per frame and arrow; every sub-step
--- then tests only these, at their current positions. Many zombies: read from the box's squares, not the
--- whole list (as F.cursorTarget).
function F.pathCandidates(p, dt)
    local Z = p.zones or F.PROJ                 -- (the body heights the shot is judged on)
    local m = F.PROJ.pathMargin
    local x1, y1 = p.x + p.vx * dt, p.y + p.vy * dt
    local minX, maxX = math.min(p.x, x1) - m, math.max(p.x, x1) + m
    local minY, maxY = math.min(p.y, y1) - m, math.max(p.y, y1) + m
    local chars, targets = {}, {}
    -- high over this floor for the whole frame (most of a lob, the top of a long arc): nothing there to hit
    local h1 = p.h + p.vh * dt
    if p.h > F.PROJ.clearAboveH and h1 > F.PROJ.clearAboveH then return { chars = chars, targets = targets } end
    local function inBox(o)
        local ox, oy = o:getX(), o:getY()
        return ox >= minX and ox <= maxX and oy >= minY and oy <= maxY and math.floor(o:getZ()) == p.z
    end
    local cell = getCell()
    local list = cell:getZombieList()
    local fromSquares = list:size() > F.PROJ.pickScanMax
    if not fromSquares and p.zsnap then
        -- (a dry flight: the zombies' positions read once for the whole flight, F.dryFlight)
        for _, zs in ipairs(p.zsnap) do
            if zs.x >= minX and zs.x <= maxX and zs.y >= minY and zs.y <= maxY and zs.z == p.z then
                chars[#chars + 1] = { o = zs.o, r = F.PROJ.radius, top = zs.low and Z.proneTop or Z.bodyTop }
            end
        end
    elseif not fromSquares then
        for i = 0, list:size() - 1 do
            local o = list:get(i)
            if inBox(o) then chars[#chars + 1] = { o = o, r = F.PROJ.radius, top = onGround(o) and Z.proneTop or Z.bodyTop } end
        end
    end
    -- (p.noItems, a dry flight: archery targets left out, so with few zombies about no square is read)
    if fromSquares or not p.noItems then
        for gx = math.floor(minX), math.floor(maxX) do
            for gy = math.floor(minY), math.floor(maxY) do
                local sq = cell:getGridSquare(gx, gy, p.z)
                if sq then
                    if fromSquares then
                        local mo = sq:getMovingObjects()
                        for i = 0, mo:size() - 1 do
                            local o = mo:get(i)
                            if instanceof(o, "IsoZombie") and inBox(o) then
                                chars[#chars + 1] = { o = o, r = F.PROJ.radius, top = onGround(o) and Z.proneTop or Z.bodyTop }
                            end
                        end
                    end
                    local list = not p.noItems and F.squareTargets(sq) or {}
                    for i = 1, #list do targets[#targets + 1] = { wo = list[i].wo, sq = sq, it = list[i].it } end
                end
            end
        end
    end
    local animals = cell.getAnimals and cell:getAnimals()
    for i = 0, (animals and animals:size() or 0) - 1 do
        local a = animals:get(i)
        if inBox(a) then
            local r, top = F.animalShape(a)
            chars[#chars + 1] = { o = a, r = r, top = top }
        end
    end
    if p.shooter then
        for _, o in ipairs(otherPlayers(p.shooter)) do
            if inBox(o) and F.canShootPlayer(p.shooter, o) then chars[#chars + 1] = { o = o, r = F.PROJ.radius, top = Z.bodyTop } end
        end
    end
    return { chars = chars, targets = targets }
end

--- targetOnPath over the frame's candidates (same test, same order of preference: the first along)
local function targetOnPathCached(p, c, x1, y1, h1)
    local best, bestT
    for i = 1, #c.chars do
        local e = c.chars[i]
        local o = e.o
        if not p.hit[o] and not o:isDead() then
            local d, t = segDist(o:getX(), o:getY(), p.x, p.y, x1, y1)
            if d <= e.r then
                local h = p.h + (h1 - p.h) * t
                if h >= 0 and h <= e.top and (not bestT or t < bestT) then best, bestT = o, t end
            end
        end
    end
    return best, bestT
end

--- targetItemOnPath over the frame's archery targets
local function targetItemOnPathCached(p, c, x1, y1, h1)
    local best, bestT
    for i = 1, #c.targets do
        local e = c.targets[i]
        local t = F.targetEntry(e.sq:getX() + e.wo:getOffX(), e.sq:getY() + e.wo:getOffY(), e.it:getWorldZRotation(), p.x, p.y, x1, y1)
        local h = t and p.h + (h1 - p.h) * t
        if h and h >= 0 and h <= F.TARGET.top and (not bestT or t < bestT) then best, bestT = e.wo, t end
    end
    return best, bestT
end

-- A stop at the arrow's current spot (a wall, a vehicle): on the floor of the column it is still in, which
-- may be higher than the one it is about to drop to (an upstairs wall it hits from inside)
local function stopHere(p, out)
    local fM = F.PROJ.floorM
    local A0 = p.z * fM + p.h
    local hz = F.floorBelow(p.x, p.y, p.L) or p.z
    out.z, out.h = hz, A0 - hz * fM
    return out
end

--- One step of flight (dt seconds). Returns nil while flying, else the outcome table:
--- { kind = "zombie" | "wall" | "tree" | "ground" | "roof" | "broke" | "vehicle" | "lost", x, y, z, h,
---   target?, material?, hard?, skid? }. On the way it may smash a window (p.glass) or glance off
--- a hard wall once (p.glanced: the next stop doesn't stick).
-- A square's outside / tree / vehicle (Java calls, most of a step's cost): a dry flight's memo keeps them (F.dryFlight)
local function sqOutside(p, sq)
    local M = p.memo
    if not M then return sq:isOutside() end
    local i = M.sq[sq]
    if not i then i = {}; M.sq[sq] = i end
    if i.out == nil then i.out = sq:isOutside() end
    return i.out
end
local function sqTree(p, sq)
    local M = p.memo
    if not M then return sq:getTree() end
    local i = M.sq[sq]
    if not i then i = {}; M.sq[sq] = i end
    if i.tree == nil then i.tree = sq:getTree() or false end
    return i.tree or nil
end
local function sqVehicle(p, sq)
    local M = p.memo
    if not M then return sq:getVehicleContainer() end
    local i = M.sq[sq]
    if not i then i = {}; M.sq[sq] = i end
    if i.veh == nil then i.veh = sq:getVehicleContainer() or false end
    return i.veh or nil
end

function F.stepProjectile(p, dt)
    local cell = getCell()
    local speed = math.sqrt(p.vx * p.vx + p.vy * p.vy)
    local n = math.max(1, math.ceil(speed * dt / (p.stepLen or F.PROJ.step)))
    local sdt = dt / n
    local cands = not p.noTargets and F.PROJ.pathCache and F.pathCandidates(p, dt) or nil
    for _ = 1, n do
        local x1, y1 = p.x + p.vx * sdt, p.y + p.vy * sdt
        local vh1 = p.vh - F.PROJ.gravity * sdt
        local h1 = p.h + (p.vh + vh1) / 2 * sdt
        -- over ViewPoint's terrain the height is over the ground below: less the ground's rise this step
        local g1 = p.terrain and p.terrain(x1, y1)
        if g1 then h1 = h1 - (g1 - p.g) end
        -- levels: the arrow flies through level L1 (its height over the world, in floors) and over the floor
        -- of level fz1 (the nearest real floor at or below it: from upstairs it falls to the ground outside)
        local fM = F.PROJ.floorM
        local A1 = p.z * fM + h1
        local L1 = math.floor(A1 / fM)
        if L1 < 0 and p.z >= 0 then L1 = 0 end      -- (only an arrow loosed in a basement flies below ground level)
        local fz1, fsq = F.floorBelow(x1, y1, L1)
        if not fz1 and L1 < 0 then                      -- (past a basement's edge: its foundation wall)
            local wsq = p.sq or cell:getGridSquare(math.floor(p.x), math.floor(p.y), p.z)
            return { kind = "wall", x = p.x, y = p.y, z = p.z, h = p.h, square = wsq, material = "Concrete", hard = true }
        end
        if not fz1 then return { kind = "lost", x = p.x, y = p.y, z = p.z, h = p.h } end
        if L1 > p.L then
            -- up through the floor above the column it's in: it hits the ceiling (that column's, not the one
            -- it moves into: climbing at an angle it changes column in the same step and flew on through)
            local above = cell:getGridSquare(math.floor(p.x), math.floor(p.y), L1)
            if above and (above:hasFloor() or F.isRoof(above)) then
                local m = F.floorMaterial(above)
                return { kind = "wall", x = p.x, y = p.y, z = p.z, h = p.h, square = above, material = m, hard = F.isHard(m) }
            end
        end
        if fz1 ~= p.z then                              -- measured over the new floor from here on
            p.h = p.h + (p.z - fz1) * fM
            h1 = A1 - fz1 * fM
            p.z = fz1
        end
        local z, t
        if p.noTargets then                             -- (a dry flight for the lob's search: the way, not bodies)
        elseif cands then z, t = targetOnPathCached(p, cands, x1, y1, h1) else z, t = targetOnPath(p, x1, y1, h1) end
        if z then
            local hx, hy, hh = p.x + (x1 - p.x) * t, p.y + (y1 - p.y) * t, p.h + (h1 - p.h) * t
            return { kind = "zombie", target = z, x = hx, y = hy, z = p.z, h = hh }
        end
        local moved = true
        local tw, tt
        if p.noTargets then
        elseif cands then tw, tt = targetItemOnPathCached(p, cands, x1, y1, h1) else tw, tt = targetItemOnPath(p, x1, y1, h1) end
        if tw then
            return { kind = "target", targetItem = tw, x = p.x + (x1 - p.x) * tt, y = p.y + (y1 - p.y) * tt,
                     z = p.z, h = p.h + (h1 - p.h) * tt }
        end
        if h1 <= 0 then
            local f = p.h / math.max(1e-6, p.h - h1)
            local gx, gy = p.x + (x1 - p.x) * f, p.y + (y1 - p.y) * f
            local m = F.floorMaterial(cell:getGridSquare(math.floor(gx), math.floor(gy), p.z))
            if F.isHard(m) and not p.glanced and rand() < F.hardBreakChance(p, F.PROJ.groundBreak) then
                return { kind = "broke", material = m, x = gx, y = gy, z = p.z, h = 0 }
            end
            return { kind = "ground", x = gx, y = gy, z = p.z, h = 0, material = m, skid = F.isHard(m) }
        end
        local sq1 = fsq                                 -- (the square of the floor under it)
        -- a lob coming down onto a building: it lands on the roof (not an arrow under the ceiling, inside)
        if p.h > F.PROJ.wallTop and h1 <= F.PROJ.wallTop and not sqOutside(p, sq1) and not p.under then
            return { kind = "roof", x = x1, y = y1, z = p.z, h = h1, square = sq1 }
        end
        -- a vehicle on the square it's flying into, below its roof: it stops there (metal: it breaks
        -- or drops at the near side; finishProjectile)
        local veh = sq1 ~= p.sq and sqVehicle(p, sq1) or nil
        if veh and h1 <= F.vehicleTop(veh) then
            return stopHere(p, { kind = "vehicle", vehicle = veh, x = p.x, y = p.y })
        end
        local ax, ay, bx, by = math.floor(p.x), math.floor(p.y), math.floor(x1), math.floor(y1)
        if ax ~= bx or ay ~= by then
            -- the edges it crosses, on the level it flies through (L1, at its height there); a diagonal move
            -- crosses two: through the x neighbour, then on
            local hs = A1 - L1 * fM
            local edges = (ax ~= bx and ay ~= by) and { { ax, ay, bx, ay, "x" }, { bx, ay, bx, by, "y" } }
                          or { { ax, ay, bx, by, ax ~= bx and "x" or "y" } }
            for _, e in ipairs(edges) do
                local hit = moved and F.edgeCross(e[1], e[2], e[3], e[4], L1, hs, p.under)
                if hit and hit.what == "glass" then
                    -- through the pane: it breaks (the game's own smash: glass, sound), the arrow slows
                    if not p.dry then pcall(function() hit.window:smashWindow() end) end
                    p.glass = (p.glass or 0) + 1
                    turnBy(p, (rand() * 2 - 1) * F.PROJ.glassDeflect, F.PROJ.glassKeep)
                elseif hit and hit.what == "wall" and F.isHard(hit.material) and not p.glanced then
                    if rand() < F.hardBreakChance(p, F.PROJ.hardBreak) then
                        return stopHere(p, { kind = "broke", material = hit.material, x = p.x, y = p.y })
                    end
                    -- glances off: bounced back across the face it struck, much slower
                    p.impact = p.impact or { x = p.x, y = p.y, h = p.h }      -- (the trail ends here)
                    if e[5] == "x" then p.vx = -p.vx else p.vy = -p.vy end
                    turnBy(p, (rand() * 2 - 1) * F.PROJ.glanceDeflect, F.PROJ.glanceKeep, F.PROJ.glanceKeepUp)
                    p.glanced, p.glancedOn = true, hit.material
                    moved = false
                elseif hit then
                    local out = stopHere(p, { kind = "wall", x = p.x, y = p.y, material = hit.material, hard = F.isHard(hit.material) })
                    out.square = getCell():getGridSquare(math.floor(p.x), math.floor(p.y), out.z) or sq1
                    return out
                end
            end
            if moved and L1 == p.z and sqTree(p, sq1) and h1 < F.PROJ.treeTop and rand() < F.PROJ.treeChance then
                return { kind = "tree", x = x1, y = y1, z = p.z, h = h1, square = sq1 }
            end
            if moved then
                p.sq = sq1
                -- under a ceiling from here: into a roofed square through an opening (below the wall tops), or on
                -- inside; over the walls it's above the roof, and outside it's in the open
                p.under = not sqOutside(p, sq1) and (p.under or hs <= F.PROJ.wallTop) or false
            end
        end
        if moved then
            p.x, p.y, p.h, p.vh = x1, y1, h1, vh1
            p.L = L1
            if g1 then p.g = g1 end
        else
            p.vh = p.vh - F.PROJ.gravity * sdt
        end
        p.t = p.t + sdt
        if p.t > (p.maxTime or F.PROJ.maxTime) then return { kind = "ground", x = p.x, y = p.y, z = p.z, h = 0 } end
    end
    return nil
end

--- How high an arrow has to be to clear a vehicle (metres): its script's height, else a car's
F.VEHICLE_TOP = 1.5
function F.vehicleTop(veh)
    local ok, h = pcall(function() return veh:getScript():getExtents():y() end)
    return (ok and h and h > 0.5 and h < 5) and h or F.VEHICLE_TOP
end

-- Stealth shots: a sneaking archer's arrow into a zombie that hasn't noticed them (it isn't targeting
-- them) hits harder and crits more, scaling with Sneaking. Sandbox Fletcher.StealthShots (on).
F.STEALTH = {
    crit = { 10, 1.0 },      -- + crit chance (percent): at Sneaking 0, per level (20 at 10)
    damage = 1.2,            -- damage x this (measured: 25 / 1.5 per level made a Sneaking 10 headshot
                             -- opener 37 percent cheaper in arrows per kill; aim 15-25)
}

--- Does this shot count as a stealth shot? (true / false)
function F.isStealthShot(shooter, target)
    if not (shooter and target and instanceof(target, "IsoZombie")) then return false end
    if SandboxVars and SandboxVars.Fletcher and SandboxVars.Fletcher.StealthShots == false then return false end
    if not (shooter.isSneaking and shooter:isSneaking()) then return false end
    local ok, t = pcall(function() return target:getTarget() end)
    return ok and t ~= shooter
end

--- Extra crit chance a stealth shot gets (percent)
function F.stealthCrit(shooter)
    local L = 0
    pcall(function() L = shooter:getPerkLevel(Perks.Sneak) end)
    return F.STEALTH.crit[1] + F.STEALTH.crit[2] * math.max(0, math.min(10, L))
end

--- Damage of a hit at height h: the bow's damage roll x head / legs x a critical (x a stealth shot's
--- bonus when p.stealth)
function F.projectileDamage(p, target, h)
    local s = p.stats
    local dmg = s.minDamage + (s.maxDamage - s.minDamage) * rand()
    if p.lob and p.lob.power then                  -- (an advanced lob hits as hard as it was drawn)
        local D = F.PROJ.lob.adv.damage
        dmg = dmg * (D[1] + (D[2] - D[1]) * p.lob.draw)
    end
    if p.stealth then dmg = dmg * F.STEALTH.damage end
    local zone = "body"
    if instanceof(target, "IsoAnimal") then
        local _, top = F.animalShape(target)
        if h >= top * 0.75 then zone = "vital" end
    elseif onGround(target) then zone = "body"
    elseif h >= (p.zones or F.PROJ).headH then zone = "head"
    elseif h < (p.zones or F.PROJ).legsH then zone = "legs" end
    if zone == "vital" then dmg = dmg * F.PROJ.vital
    elseif zone == "head" then dmg = dmg * F.PROJ.head
    elseif zone == "legs" then dmg = dmg * F.PROJ.legs end
    local crit = rand() * 100 < (s.critChance or 0) + (p.stealth and F.stealthCrit(p.shooter) or 0)
    if crit then
        local m = 2
        if p.bow and p.bow.getCriticalDamageMultiplier then m = math.max(1, p.bow:getCriticalDamageMultiplier()) end
        if zone == "legs" then m = math.min(m, F.PROJ.legCrit) end
        dmg = dmg * m
    end
    return dmg, zone, crit
end

--- Where a missed arrow comes to rest, as a dropAt (shared/Fletcher/Shots.lua): its nock (the model's
--- pivot) placed so the head is in the wall / tree, or at the landing point on the ground; at the
--- height it struck (floors), turned along its flight
function F.restingPlace(p, out)
    local flat = math.sqrt(p.vx * p.vx + p.vy * p.vy)
    local ux, uy = p.vx / math.max(1e-6, flat), p.vy / math.max(1e-6, flat)
    local len = F.ARROW_LEN[(F.ARROW_DEFS[p.arrow or ""] or {}).family or "arrow"] or 0.42
    local tipX, tipY, h, kind, z = out.x, out.y, out.h or 0, nil, out.z
    local sticks = not p.glanced and ((out.kind == "wall" and not out.hard) or out.kind == "tree" or out.kind == "target")
    if sticks and (out.kind == "wall" or out.kind == "target") then
        local bury = out.kind == "target" and 0.06 or (F.PROJ.step * 0.5 + F.PROJ.bury)
        tipX, tipY, kind = out.x + ux * bury, out.y + uy * bury, out.kind
    elseif sticks then
        local sq = out.square or getCell():getGridSquare(math.floor(out.x), math.floor(out.y), out.z)
        if sq then tipX, tipY = sq:getX() + 0.5, sq:getY() + 0.5 end
        kind = "tree"
    elseif out.kind == "roof" then
        -- on the roof: the square above, if there is one to lie on
        h, z = 0, out.z + 1
        local above = getCell():getGridSquare(math.floor(out.x), math.floor(out.y), z)
        if not (above and above:getFloor()) then return nil end
        kind = "roof"
    else
        h = 0
        if out.skid then
            -- hard ground: it skids on a little way (not past anything that blocks)
            local from = getCell():getGridSquare(math.floor(tipX), math.floor(tipY), out.z)
            local d = F.PROJ.skidMin + rand() * (F.PROJ.skidMax - F.PROJ.skidMin)
            local sx, sy = tipX + ux * d, tipY + uy * d
            local to = getCell():getGridSquare(math.floor(sx), math.floor(sy), out.z)
            if from and to and (from == to or not (F.edgeAt(from, to, 0.1))) then tipX, tipY = sx, sy end
        end
    end
    local x, y = tipX - ux * len, tipY - uy * len
    -- the nock's square: an arrow in a wall stays on this side of it; one lying on the ground in its own
    if kind == "wall" or not sticks then
        local sq = getCell():getGridSquare(math.floor(sticks and out.x or tipX), math.floor(sticks and out.y or tipY), z)
        if sq then
            x = math.max(sq:getX() + 0.02, math.min(sq:getX() + 0.98, x))
            y = math.max(sq:getY() + 0.02, math.min(sq:getY() + 0.98, y))
        end
    end
    return { x = x, y = y, z = z, h = math.max(0, h) / F.PROJ.floorM,
             yaw = math.deg(math.atan2(uy, ux)) + 90, kind = kind }
end

--- A zombie the arrow takes in the legs: on `roll`, a crawler (setBecomeCrawler + a knockdown, as a car
--- does; called before the Hit). Not one that is dead or already crawling, or an animal. True when crippled.
F.KNOCKDOWN_RETRY_MS = 250
F.KNOCKDOWN_TRIES = 6

--- A crippled zombie not yet down: vanilla's knock-down, every F.KNOCKDOWN_RETRY_MS, until it's on the floor
--- or crawling (or F.KNOCKDOWN_TRIES are spent, or it died). Tick.lua runs this while any are waiting.
function F.knockdownTick(now)
    for i = #F.pendingKnockdowns, 1, -1 do
        local k = F.pendingKnockdowns[i]
        if now >= k.at then
            local z = k.z
            if z:isDead() or z:isCrawling() or z:isOnFloor() or not z:isBecomeCrawler() or k.tries >= F.KNOCKDOWN_TRIES then
                table.remove(F.pendingKnockdowns, i)
            else
                k.tries = k.tries + 1
                k.at = now + F.KNOCKDOWN_RETRY_MS
                pcall(z.knockDown, z, false)
            end
        end
    end
end

function F.cripple(z, roll)
    if not roll or not instanceof(z, "IsoZombie") or z:isDead() or z:isCrawling() or z:isBecomeCrawler() then return false end
    z:setBecomeCrawler(true)
    z:setKnockedDown(true)                           -- (single player: enough, the hit reaction drops it)
    -- On a multiplayer client that flag isn't acted on, and vanilla's knockDown() called during the arrow's
    -- own hit reaction is lost too: the zombie kept walking with "become crawler" set, and nobody else ever
    -- saw a crawler (#27). So: vanilla's knock-down again shortly after, until it's down or crawling.
    F.pendingKnockdowns = F.pendingKnockdowns or {}
    table.insert(F.pendingKnockdowns, { z = z, at = getTimestampMs() + F.KNOCKDOWN_RETRY_MS, tries = 0 })
    return true
end

--- Debug builds: the last F.SHOT_LOG_MAX zombie hits (aim, dot, where it struck, zone, damage, health)
F.SHOT_LOG_MAX = 50
function F.logShot(p, out, z, hp0, down0)
    F.shotLog = F.shotLog or {}
    local a = p.aim or {}
    table.insert(F.shotLog, { t = getTimestampMs(), x0 = p.x0, y0 = p.y0, tx = a.tx, ty = a.ty, aimH = a.h, dot = a.dot,
        hitX = out.x, hitY = out.y, hitH = out.h, zone = p.zone, crit = p.crit, crippled = p.crippled, dmg = p.damage,
        hp0 = hp0, hp1 = z:getHealth(), dead = z:isDead(), down = down0, zx = z:getX(), zy = z:getY() })
    while #F.shotLog > F.SHOT_LOG_MAX do table.remove(F.shotLog, 1) end
end

--- A hit height on the standard body (F.PROJ.bodyTop tall): a shot judged on ViewPoint's body (p.zones,
--- shorter) is scaled up, so what uses the height afterwards (which point it sticks in, the server's
--- record) sees the same place on the body
function F.stdHeight(p, h)
    if not (p and p.zones and h) then return h end
    return h * F.PROJ.bodyTop / p.zones.bodyTop
end

--- The arrow's flight is over: apply the hit and settle the arrow. Returns the result string.
function F.finishProjectile(p, out)
    p.outcome = out
    if F.fishingLanded then pcall(F.fishingLanded, p, out) end     -- (bowfishing: the shooter's reel)
    if p.lob and F.noteLobImpact then pcall(F.noteLobImpact, p, out) end   -- (where a lob came down: Lob.lua)
    if isClient() and F.netFinish then return F.netFinish(p, out) end     -- (multiplayer: report it)
    if isServer() and F.serverFinish then return F.serverFinish(p, out) end   -- (a server's own shot: a trap)
    local shot = { shooter = p.shooter, bow = p.bow, trap = p.trap, arrow = p.arrow, fl = p.fl, x = out.x, y = out.y, z = out.z, dx = p.vx, dy = p.vy, hitH = out.kind == "zombie" and F.stdHeight(p, out.h) or out.h, lit = p.lit, noXp = p.noXp,
                   noiseAt = { x = out.x, y = out.y, z = out.z } }
    if out.kind == "zombie" then
        local z = out.target
        p.stealth = F.isStealthShot(p.shooter, z)       -- (before the Hit: it turns the zombie)
        local dmg, zone, crit = F.projectileDamage(p, z, out.h)
        p.damage, p.zone, p.crit = dmg, zone, crit
        -- (crippled BEFORE the Hit: flagged after it, the hit's own reaction clears the flag and it gets up)
        if zone == "legs" and F.cripple(z, rand() * 100 < F.crippleChance(p.shooter, p.arrow, crit)) then p.crippled = true end
        local hp0, down0 = z:getHealth(), onGround(z)
        if p.bow and instanceof(z, "IsoPlayer") and not instanceof(z, "IsoAnimal") then
            F.hurtPlayer(z, dmg, zone)                         -- (split-screen PvP: a player's wound, not Hit)
        elseif p.bow then pcall(function() z:Hit(p.bow, p.shooter, dmg, false, 1.0, false) end) end
        if isDebugEnabled() then F.logShot(p, out, z, hp0, down0) end
        shot.target = z
        if F.xpInfoFromFlight then shot.xpInfo = F.xpInfoFromFlight(p, out, z) end   -- (how hard it was: XpRules.lua)
    elseif out.kind == "target" then
        shot.practice = true                                   -- in the straw: practice (Shots.lua)
        shot.dropAt = F.restingPlace(p, out)
        local tsq = out.targetItem and out.targetItem:getSquare()
        if tsq and F.targetScore then                          -- (its ring: Scoring.lua)
            shot.score = F.targetScore(out.targetItem, out.x, out.y, out.h)
            shot.targetAt = { x = tsq:getX(), y = tsq:getY(), z = tsq:getZ() }
        end
    elseif out.kind == "vehicle" then
        -- metal: a hard surface's chance to break, else it drops on the near side of the vehicle
        p.impact = p.impact or { x = out.x, y = out.y, h = out.h }
        if rand() < F.hardBreakChance(p, F.PROJ.hardBreak) then
            shot.broken = "Metal"
        else
            shot.dropAt = F.restingPlace(p, { kind = "ground", x = out.x, y = out.y, z = out.z, h = 0 })
            if not shot.dropAt then shot.lost = "vehicle" end
        end
    elseif out.kind == "broke" then
        shot.broken = out.material or true                    -- shattered on stone / metal
    else
        shot.dropAt = F.restingPlace(p, out)
        if not shot.dropAt then shot.lost = out.kind end     -- (on a roof with nothing to lie on)
    end
    local ok, res = pcall(F.resolveShot, shot)
    p.result = ok and res or ("error: " .. tostring(res))
    F.lastShot = p.result
    return p.result
end

--- Fly a whole shot at once (tests; nothing drawn). Returns the projectile with .outcome / .result.
function F.simulate(opt)
    local p = F.newProjectile(opt)
    local out
    for _ = 1, 400 do
        out = F.stepProjectile(p, 1 / 60)
        if out then break end
    end
    out = out or { kind = "lost", x = p.x, y = p.y, z = p.z, h = p.h }
    F.finishProjectile(p, out)
    return p
end

--- A memo of what dry flights look up in the world (F.dryFlight): kept across the lob's angles and the guide's
--- updates while the archer stays put (client/Fletcher/Lob.lua drops it after F.GUIDE.memoMs or a move). Floors
--- under each column, roofs, archery targets, each square's outside / tree / vehicle, and edges by height band.
function F.newDryMemo()
    return { fb = {}, roof = {}, sqt = {}, sq = {}, edge = {} }
end

-- (an edge's verdict changes only across these heights: F.edgeAt / edgeOwn)
local function edgeBand(h)
    local P = F.PROJ
    if h > P.wallTop then return 4 elseif h > P.windowTop then return 3 elseif h > P.fenceClear then return 2
    elseif h >= P.sillH then return 1 end
    return 0
end

--- A flight worked out without touching the world (the lob's search, the trajectory guide): a copy of p flown
--- with chance fixed at the middle (no slipping through mesh, no breaks, trees let it by, panes not deflected) and
--- panes not smashed, in steps of F.PROJ.dryStep. opt: noTargets (bodies and archery targets left out: much
--- cheaper), noItems (archery targets left out: with few zombies about, no square is read for them), dt (seconds
--- per frame: what it could hit is gathered once a frame), steps (most frames), every (keep a path point every this
--- many frames, nil: none), memo (F.newDryMemo: share lookups with other dry flights). Returns the outcome (nil:
--- still flying), the copy, the path ({ x, y, height over the world, vx, vy, vh, stopped }).
--- In parts: F.dryStart, then F.dryRun(job, frames) until it returns true (the guide spreads one over frames).
function F.dryFlight(p, opt)
    local job = F.dryStart(p, opt)
    F.dryRun(job, job.steps)
    return job.out, job.q, job.path
end

function F.dryStart(p, opt)
    opt = opt or {}
    local q = {}
    for k, v in pairs(p) do q[k] = v end
    local M = opt.memo or F.newDryMemo()
    q.hit, q.dry, q.noTargets, q.noItems, q.stepLen, q.memo = {}, true, opt.noTargets, opt.noItems, F.PROJ.dryStep, M
    -- (bodies: the zombies' positions read once, not every frame: a Java call each, and Lua is slow here)
    if not q.noTargets then
        local list = getCell():getZombieList()
        if list:size() <= F.PROJ.pickScanMax then
            local snap = {}
            for i = 0, list:size() - 1 do
                local o = list:get(i)
                snap[#snap + 1] = { o = o, x = o:getX(), y = o:getY(), z = math.floor(o:getZ()), low = onGround(o) }
            end
            q.zsnap = snap
        end
    end
    return { q = q, memo = M, dt = opt.dt or 1 / 60, steps = opt.steps or 480, every = opt.every,
             path = opt.every and {} or nil, i = 0, done = false }
end

--- Fly a dry flight (F.dryStart) on by up to `frames` frames. True when it has ended (job.out: how; nil: out of steps)
function F.dryRun(job, frames)
    if job.done then return true end
    local M, q = job.memo, job.q
    -- (the world doesn't change during it; Java calls are a good part of a step's cost)
    local fb, roof, sqt, edge = F.floorBelow, F.isRoof, F.squareTargets, F.edgeCross
    F.floorBelow = function(x, y, z)
        local fx, fy = math.floor(x), math.floor(y)
        local cx = M.fb[fx]; if not cx then cx = {}; M.fb[fx] = cx end
        local cy = cx[fy]; if not cy then cy = {}; cx[fy] = cy end
        local m = cy[z]
        if not m then
            local lz, sq = fb(x, y, z)
            m = { lz or false, sq }
            cy[z] = m
        end
        return m[1] or nil, m[2]
    end
    F.isRoof = function(sq)
        if not sq then return false end
        local m = M.roof[sq]
        if m == nil then m = roof(sq); M.roof[sq] = m end
        return m
    end
    F.squareTargets = function(sq)
        local m = M.sqt[sq]
        if m == nil then m = sqt(sq); M.sqt[sq] = m end
        return m
    end
    F.edgeCross = function(ax, ay, bx, by, z, h, under)
        local k = (((ax * 100000 + ay) * 9 + (bx - ax + 1) * 3 + (by - ay + 1)) * 80 + (z + 32)) * 10
            + edgeBand(h) * 2 + (under and 1 or 0)
        local m = M.edge[k]
        if m == nil then m = edge(ax, ay, bx, by, z, h, under) or false; M.edge[k] = m end
        return m or nil
    end
    local savedRand = F.PROJ_RAND
    F.PROJ_RAND = function() return 0.5 end
    local fM, every, path = F.PROJ.floorM, job.every, job.path
    local ok, err = pcall(function()
        for _ = 1, frames do
            if job.i >= job.steps then job.done = true; break end
            job.i = job.i + 1
            local out = F.stepProjectile(q, job.dt)
            -- (with the velocity then: the guide draws the arc between points, client/Fletcher/Lob.lua)
            if path and (job.i % every == 0 or out) then path[#path + 1] = { q.x, q.y, q.z * fM + q.h, q.vx, q.vy, q.vh, out ~= nil } end
            if out then job.out, job.done = out, true; break end
        end
    end)
    F.PROJ_RAND, F.floorBelow, F.isRoof, F.squareTargets, F.edgeCross = savedRand, fb, roof, sqt, edge
    if not ok then job.done = true; error(err) end
    return job.done
end

--- The lob (client/Fletcher/Lob.lua: the Lob key held): re-aims p, a fresh flight toward (tx, ty), to come down
--- there at height `up` over the archer's floor, over what's in the way. From F.PROJ.lob.minDeg up, the lowest angle
--- whose dry flight (bodies left out) comes down within `near` tiles of the spot, launched at the part draw that
--- drops it there (v^2 = g d^2 / (2 cos^2 a (d tan a - up)), never more than a full draw); none: the angle that came
--- closest. body: a body aimed at (it comes down past it). spread (radians): the shot's, added to the pitch after.
--- hintDeg: try this angle first (the last one found for about this aim); memo: shared with other dry flights.
--- Returns { deg, draw (share of a full draw), clear (a clear arc found) }. In parts (the guide, one angle a frame):
--- F.lobCandidates, F.lobTry, F.lobApply.
function F.lobArc(p, tx, ty, up, body, spread, hintDeg, memo, level)
    memo = memo or F.newDryMemo()               -- (the angles fly over the same squares)
    local cands = F.lobCandidates(p, tx, ty, up, hintDeg)
    local best
    for _, c in ipairs(cands) do
        local okHit, miss = F.lobTry(p, c, tx, ty, body, memo, level)
        if okHit then best = c; best.clear = true; break end
        if not best or miss < best.miss then best = c; best.miss = miss; best.clear = false end
    end
    if not best then return nil end
    return F.lobApply(p, best, spread)
end

--- The angles a lob toward (tx, ty) can take (hintDeg first), each with the part draw that drops it there:
--- { deg, a (radians), v, full }
function F.lobCandidates(p, tx, ty, up, hintDeg)
    local L, g = F.PROJ.lob, F.PROJ.gravity
    local full = math.sqrt(p.vx * p.vx + p.vy * p.vy + p.vh * p.vh)
    local d = math.max(0.5, math.sqrt((tx - p.x) ^ 2 + (ty - p.y) ^ 2))
    local rel = up - p.h
    local degs = {}
    if hintDeg then degs[1] = hintDeg end
    for deg = L.minDeg, L.maxDeg, L.stepDeg do if deg ~= hintDeg then degs[#degs + 1] = deg end end
    local out = {}
    for _, deg in ipairs(degs) do
        local a = math.rad(deg)
        local k = d * math.tan(a) - rel
        if k > 0.05 then
            out[#out + 1] = { deg = deg, a = a, v = math.min(full, math.sqrt(g * d * d / (2 * math.cos(a) ^ 2 * k))), full = full }
        end
    end
    return out
end

-- (p's velocity set to angle a at speed v along its heading)
local function aimLob(p, a, v)
    local yaw = math.atan2(p.vy, p.vx)
    p.vx, p.vy, p.vh = math.cos(yaw) * v * math.cos(a), math.sin(yaw) * v * math.cos(a), math.sin(a) * v
end

--- One candidate's dry flight: does it come down on the spot? (true, or false and how far off)
function F.lobTry(p, c, tx, ty, body, memo, level)
    local L = F.PROJ.lob
    local q = {}
    for k, v in pairs(p) do q[k] = v end
    aimLob(q, c.a, c.v)
    local out, f = F.dryFlight(q, { noTargets = true, steps = L.steps, dt = 0.1, memo = memo })
    local miss = out and math.sqrt((out.x - tx) ^ 2 + (out.y - ty) ^ 2) or 99
    if f.glanced then miss = 99 end              -- (off a hard wall: it didn't get there)
    -- (a spot up a level or more: it has to come down up there, on the roof or that floor, not below it)
    if level and out and out.kind ~= "roof" and (out.z or 0) < level then miss = 99 end
    local ok = out ~= nil and out.kind ~= "wall" and out.kind ~= "broke" and out.kind ~= "lost"
        and miss <= (body and L.nearBody or L.near)
    return ok, miss
end

--- A lob's spread per floor up (a share: x (1 + floors x this)) at Archery level `level` (F.PROJ.lob.up)
function F.lobUpSpread(level)
    local U = F.PROJ.lob.up.spread
    return U[1] + (U[2] - U[1]) * math.max(0, math.min(10, level or 0)) / 10
end

--- An advanced lob's power wobble (one sigma, a share of the power) at Archery level `level`
function F.lobWobble(level)
    local W = F.PROJ.lob.adv.wobble
    return W[1] + (W[2] - W[1]) * math.max(0, math.min(10, level or 0)) / 10
end

--- The least share of a full draw (speed `full`) that reaches d tiles away and `rel` metres up from the release
--- (on its 45-degree-ish best angle: v^2 = g (rel + sqrt(d^2 + rel^2)))
function F.lobReachDraw(d, rel, full)
    local g = F.PROJ.gravity
    return math.sqrt(g * (rel + math.sqrt(d * d + rel * rel))) / full
end

--- The power range an advanced lob's charge spans toward a spot d tiles away, `rel` metres up from the release, for
--- a full-draw speed `full`: from F.PROJ.lob.adv.shortShare of the least that reaches (lo) to what lands it there at
--- F.PROJ.lob.maxDeg (hi, at most a full draw), and the least that reaches (need); all shares of a full draw. So the
--- bar always reads short, flat lob, mortar, whatever the distance (a full draw reaches far: at 10 tiles, 60 percent
--- of one is already near vertical).
function F.lobPowerRange(d, rel, full)
    local L, g = F.PROJ.lob, F.PROJ.gravity
    local need = F.lobReachDraw(d, rel, full)
    local a = math.rad(L.maxDeg)
    local k = d * math.tan(a) - rel
    local hi = k > 0.05 and math.sqrt(g * d * d / (2 * math.cos(a) ^ 2 * k)) / full or 1
    hi = math.min(1, math.max(hi, need))
    local lo = math.min(need * L.adv.shortShare, hi)
    return lo, hi, need
end

--- An advanced lob: re-aims p (a fresh flight toward (tx, ty)) on the steep arc that lands there at height `up` over
--- the archer's floor, at the power the player's charge (0..1) picks in F.lobPowerRange; the power wobbles by
--- F.lobWobble(level) (not with spread 0: tests, the guide). Too little to reach: launched at 45 degrees, it falls
--- short. Steeper than F.PROJ.lob.maxDeg: that angle, at the power it needs. Returns
--- { deg, draw (the power it flew at, a share of a full draw), chosen (the charge), reach, power = true, clear }
function F.lobPowerArc(p, tx, ty, up, charge, spread, level)
    local L, g = F.PROJ.lob, F.PROJ.gravity
    local full = math.sqrt(p.vx * p.vx + p.vy * p.vy + p.vh * p.vh)
    local d = math.max(0.5, math.sqrt((tx - p.x) ^ 2 + (ty - p.y) ^ 2))
    local rel = up - p.h
    local lo, hi = F.lobPowerRange(d, rel, full)
    local chosen = math.max(0, math.min(1, charge))
    local draw = lo + (hi - lo) * chosen
    if spread and spread > 0 then draw = draw * (1 + gauss() * F.lobWobble(level)) end
    draw = math.max(0.05, math.min(1, draw))
    local v = full * draw
    local disc = v ^ 4 - g * (g * d * d + 2 * rel * v * v)
    local a, reach
    if disc >= 0 then a, reach = math.atan((v * v + math.sqrt(disc)) / (g * d)), true
    else a, reach = math.rad(45), false end
    local maxA = math.rad(L.maxDeg)
    if a > maxA then
        a = maxA
        local k = d * math.tan(a) - rel
        if k > 0.05 then v = math.min(v, math.sqrt(g * d * d / (2 * math.cos(a) ^ 2 * k))) end
    end
    local deg = math.floor(math.deg(a) + 0.5)
    aimLob(p, a + (spread or 0) * F.PROJ.pitchSpread * gauss(), v)
    return { deg = deg, draw = v / full, chosen = chosen, reach = reach, power = true, clear = reach }
end

--- An advanced lob in ViewPoint's view: re-aims p along the camera's yaw (nil: p's own heading) at the camera's
--- pitch (radians, within F.PROJ.lob.cam's limits), at the power the charge (0..1) picks between cam.lo and cam.hi
--- of a full draw; the power wobbles by F.lobWobble(level) and the pitch by the shot's spread. No spot: where it
--- comes down is the player's judgement (and the guide's, if on). Returns { deg, draw, chosen, power, camera }
function F.lobCameraArc(p, charge, yaw, pitch, spread, level)
    local K = F.PROJ.lob.cam
    local full = math.sqrt(p.vx * p.vx + p.vy * p.vy + p.vh * p.vh)
    local chosen = math.max(0, math.min(1, charge))
    local draw = K.lo + (K.hi - K.lo) * chosen
    if spread and spread > 0 then draw = draw * (1 + gauss() * F.lobWobble(level)) end
    draw = math.max(0.05, math.min(1, draw))
    local a = math.max(math.rad(K.minDeg), math.min(math.rad(K.maxDeg), pitch or 0))
    if yaw then
        if spread and spread > 0 then yaw = yaw + gauss() * spread end       -- (sideways too, as any shot)
        local v = math.sqrt(p.vx * p.vx + p.vy * p.vy)
        p.vx, p.vy = math.cos(yaw) * math.max(v, 1e-3), math.sin(yaw) * math.max(v, 1e-3)
    end
    aimLob(p, a + (spread or 0) * F.PROJ.pitchSpread * gauss(), full * draw)
    return { deg = math.floor(math.deg(a) + 0.5), draw = draw, chosen = chosen, power = true, camera = true, clear = true }
end

--- The launch speed that lands a shot at angle a (radians) on a point d tiles away and `rel` metres above the
--- release, at most `full`: v^2 = g d^2 / (2 cos^2 a (d tan a - rel)). Second value: reached (false: the angle is
--- too flat for the point, or it needs more than a full draw; then a full draw, short)
function F.lobCameraSpeed(d, rel, a, full)
    local k = d * math.tan(a) - rel
    if d <= 0.05 or k <= 0.05 or math.cos(a) <= 0.01 then return full, false end
    local v = math.sqrt(F.PROJ.gravity * d * d / (2 * math.cos(a) ^ 2 * k))
    if v > full then return full, false end
    return v, true
end

--- The automatic lob in ViewPoint's view: re-aims p along the camera's yaw (nil: p's heading) at the camera's pitch
--- (within F.PROJ.lob.cam's limits), at the power that lands it on `spot` ({ x, y, A: metres over the world }), so the
--- arrow leaves along the bow (ViewPoint holds it where the camera looks) and comes down on the spot. spread
--- (radians): the shot's, on the pitch. Returns { deg, draw, reach, camera, auto }
function F.lobCameraAuto(p, spot, yaw, pitch, spread)
    local K = F.PROJ.lob.cam
    local full = math.sqrt(p.vx * p.vx + p.vy * p.vy + p.vh * p.vh)
    local a = math.max(math.rad(K.minDeg), math.min(math.rad(K.maxDeg), pitch or 0))
    if yaw then
        if spread and spread > 0 then yaw = yaw + gauss() * spread end       -- (sideways too, as any shot)
        local v = math.sqrt(p.vx * p.vx + p.vy * p.vy)
        p.vx, p.vy = math.cos(yaw) * math.max(v, 1e-3), math.sin(yaw) * math.max(v, 1e-3)
    end
    local d = math.sqrt((spot.x - p.x) ^ 2 + (spot.y - p.y) ^ 2)
    local rel = spot.A - (p.z * F.PROJ.floorM + p.h)
    local v, reach = F.lobCameraSpeed(d, rel, a, full)
    aimLob(p, a + (spread or 0) * F.PROJ.pitchSpread * gauss(), v)
    return { deg = math.floor(math.deg(a) + 0.5), draw = v / full, reach = reach, camera = true, auto = true, clear = reach }
end

--- Launch p on candidate c (the spread's share added to its pitch). Returns { deg, draw, clear }
function F.lobApply(p, c, spread)
    aimLob(p, c.a + (spread or 0) * F.PROJ.pitchSpread * gauss(), c.v)
    return { deg = c.deg, draw = c.v / c.full, clear = c.clear ~= false }
end

return F
