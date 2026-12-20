-- [KentuckyExpress] Archery - hit shapes of this server's animals (client and server)
--
-- Kept as a wrapper around the forked Fletcher code (it was the separate Archery Fix mod before the fork):
-- it replaces functions of Fletcher's after they load, and Fletcher's own files are not edited for it.
--
-- Fletcher 0.13.0 hits an animal as an upright cylinder at its position: the radius
-- is its definition's collisionSize, the height comes from F.ANIMAL_TOP, and the top quarter of
-- that height is the vital zone (damage x 2). F.ANIMAL_TOP only lists the game's own animals, so
-- every animal this server adds got the default 0.8 m: on a moose or a bear the whole torso stood
-- above 0.6 m, every body hit counted as vital, and the cursor on the upper body was not on the
-- animal at all. The radius was the walking collision size, far shorter than the body.
--
-- F.animalShape (shared/Fletcher/Projectile.lua) is the one place every user of the shape asks:
-- the cursor pick, the flight's hit test and the damage zone. It is wrapped here.
--
-- SHAPES: radius (tiles), top (metres) of a grown one of average size, measured from the models
-- (media/models_X, bounding box x the definition's mean size x 1.8 m per model unit; that unit was
-- checked against a bear and a player in the same video frame and the moose and hog heights taken
-- in the model viewer). top is the back / head line, without antlers. This cylinder is what the
-- cursor picks.
-- An infected animal uses the game's own model: it takes the height of the animal it was made from.
--
-- A four-legged body is long, and a cylinder is not: a bear is 3.7 m from nose to rump. For the
-- flight's hit test the big animals (this server's, the game's own cattle, deer, pigs and sheep,
-- and the infected ones made from those) are therefore a row of circles along the way they face (BODY:
-- how far the body reaches ahead of and behind the animal's position, and the circles' radius).
-- F.pathCandidates lists what a flight can hit this frame as { o, r, top } and the test only asks
-- o for getX, getY and isDead, so each circle goes in as a small stand-in for the animal;
-- F.stepProjectile's result is handed on with the animal itself as its target. Both are wrapped,
-- nothing of Fletcher's is replaced. The shooter's client makes the hit and reports it; the server
-- only looks the animal up (server/Fletcher/AnimalHit.lua), so nothing changes there.
--
-- The cursor: the game has no test for "the mouse is on this animal's picture" (an animal is a 3D
-- model, its outline a shader effect; the context menu goes by the square clicked). F.cursorTarget
-- finds a body on screen as an upright strip over its feet, so the same row of circles is used: a
-- strip over each, as wide as the circle and as tall as the animal, which together cover what is
-- drawn. With the cursor on any of them the animal is the target, at the height pointed at.
--
-- The vital zone: F.projectileDamage calls a hit in the top quarter of the height vital (x 2). That
-- is the head of a standing person, but a four-legged body carries its whole back up there: with
-- the right heights a hit high on the rump was still vital. For a long body the zone is therefore
-- where along it the arrow struck: the front VITAL_PART of its length (head, neck, chest) is vital,
-- the rest is body, whatever the height. F.stepProjectile's wrapper notes where the hit was and
-- F.projectileDamage's hands Fletcher a height that gives that zone.

local TAG = "[KE-Archery] "

require "Fletcher/Projectile"

local F = Fletcher
if not (F and type(F.animalShape) == "function" and type(F.ANIMAL_TOP) == "table") then
    print(TAG .. "Fletcher.animalShape not found: animal hit shapes inactive (Fletcher changed?)")
    return
end
if F.ke_animalShape then return end             -- (already installed)

local SHAPES = {
    --              radius, top        model: length x width x height (m)
    bearmale    = { 1.10, 1.70 },   -- 3.7 x 1.3 x 1.7
    bearfemale  = { 0.95, 1.50 },   -- 3.2 x 1.1 x 1.5
    bearcub     = { 0.30, 0.40 },   -- 0.75 x 0.25 x 0.35
    malewolf    = { 0.50, 1.00 },   -- 1.6 x 0.35 x 1.0
    femalewolf  = { 0.45, 0.95 },   -- 1.5 x 0.3 x 0.95
    wolfpup     = { 0.30, 0.60 },
    moosebull   = { 1.00, 2.60 },   -- 3.4 x 0.9 x 2.5 (back; antlers to 3.4)
    moosecow    = { 0.90, 2.30 },   -- 3.1 x 0.8 x 2.3
    moosecalf   = { 0.50, 1.40 },
    feralboar   = { 0.75, 1.50 },   -- 2.65 x 0.7 x 1.5
    feralsow    = { 0.65, 1.20 },   -- 2.3 x 0.55 x 1.2
    feralpiglet = { 0.30, 0.45 },   -- 0.85 x 0.25 x 0.45
}

-- infected / skeletal type -> the animal it was made from (UndeadWildlife_Definitions.lua)
local MADE_FROM = {
    infectedraccoon = "raccoonboar", infectedcockerel = "cockerel", infectedchicken = "hen",
    infectedturkey = "turkeyhen", infectedrabbit = "rabdoe", infectedpiglet = "piglet",
    infectedfarmpig = "sow", infecteddeerdoe = "doe", infecteddeerstag = "buck", infectedcow = "cow",
    infectedcowcalf = "cowcalf", infectedbull = "bull", infectedewe = "ewe", infectedram = "ram",
    infectedlamb = "lamb", infectedrat = "rat", undeadraccoon = "raccoonboar",
    undeadcockerel = "cockerel", undeadcockerelnohead = "cockerel", undeadchicken = "hen",
    undeadchickennohead = "hen", undeadturkey = "turkeyhen", undeadturkeynohead = "turkeyhen",
    undeadrabbit = "rabdoe", undeadpiglet = "piglet", undeadpig = "sow", undeadfarmpig = "sow",
    undeaddeerdoe = "doe", undeaddeerstag = "buck", undeadcow = "cow", undeadcownohead = "cow",
    undeadcowcalf = "cowcalf", undeadcalfnohead = "cowcalf", undeadbull = "bull",
    undeadbullnohead = "bull", undeadewe = "ewe", undeadewenohead = "ewe", undeadram = "ram",
    undeadramnohead = "ram", undeadlamb = "lamb", undeadlambnohead = "lamb", undeadrat = "rat",
    undeadratnohead = "rat", undeadturkeypoult = "turkeypoult", undeadturkeypoultnohead = "turkeypoult",
    undeadfawn = "fawn", undeadfawnnohead = "fawn", undeadrabkitten = "rabkitten",
    undeadrabkittennohead = "rabkitten", undeaddeerdoefullhead = "doe", undeaddeerstagfullhead = "buck",
    undeadrabbitnohead = "rabdoe", undeadfarmpigletfullhead = "piglet",
    undeadraccoonnohead = "raccoonboar",
}

-- front, rear: tiles the body reaches ahead of / behind the animal's position; r: the circles' radius
-- (half the body's width and a little). The small ones stay a single cylinder.
local BODY = {
    bearmale   = { front = 2.10, rear = 1.35, r = 0.75 },
    bearfemale = { front = 1.80, rear = 1.20, r = 0.65 },
    malewolf   = { front = 0.75, rear = 0.45, r = 0.30 },
    femalewolf = { front = 0.70, rear = 0.40, r = 0.30 },
    moosebull  = { front = 2.40, rear = 0.90, r = 0.60 },
    moosecow   = { front = 2.20, rear = 0.85, r = 0.55 },
    moosecalf  = { front = 1.25, rear = 0.45, r = 0.40 },
    feralboar  = { front = 1.85, rear = 0.80, r = 0.50 },
    feralsow   = { front = 1.60, rear = 0.75, r = 0.45 },
    -- the game's own (media/models_X/Skinned, a grown one at size 1; their heights are Fletcher's)
    cow        = { front = 1.65, rear = 0.95, r = 0.45 },   -- 2.6 x 0.75 m
    bull       = { front = 1.65, rear = 0.95, r = 0.45 },
    cowcalf    = { front = 0.85, rear = 0.45, r = 0.30 },
    buck       = { front = 1.45, rear = 0.50, r = 0.35 },   -- 2.0 x 0.45 m
    doe        = { front = 1.40, rear = 0.50, r = 0.30 },
    fawn       = { front = 0.80, rear = 0.30, r = 0.30 },
    boar       = { front = 1.25, rear = 0.50, r = 0.35 },   -- 1.8 x 0.45 m
    sow        = { front = 1.25, rear = 0.50, r = 0.35 },
    ewe        = { front = 0.85, rear = 0.40, r = 0.30 },   -- 1.25 x 0.35 m
    ram        = { front = 0.90, rear = 0.45, r = 0.35 },
}

-- The front part of a long body's length that is its vital zone
local VITAL_PART = 0.4

-- (an infected animal has the body of the one it was made from)
local function bodyOf(t)
    return BODY[t] or BODY[MADE_FROM[t] or ""]
end

F.ke_animalShape = F.animalShape
F.ke_pathCandidates = F.pathCandidates
F.ke_stepProjectile = F.stepProjectile

--- An animal's hit shape: radius (tiles), body top (metres)
F.animalShape = function(a)
    local t = a.getAnimalType and a:getAnimalType() or ""
    local s = SHAPES[t]
    if s then return s[1], s[2] end
    local r, top = F.ke_animalShape(a)
    local from = MADE_FROM[t]
    if from and F.ANIMAL_TOP[from] then top = F.ANIMAL_TOP[from] end
    return r, top
end

-- One circle of a long body: what Fletcher's hit test asks of a candidate
local function bodyPart(a, x, y)
    return {
        ke_animal = a,
        getX = function() return x end,
        getY = function() return y end,
        isDead = function() return a:isDead() end,
    }
end

-- Where the circles of a long body are: { { x, y }, ... }, rump to nose; nil if it faces nowhere
local function bodyCentres(a, b)
    local d = a:getForwardDirection()
    local fx, fy = d:getX(), d:getY()
    local len = math.sqrt(fx * fx + fy * fy)
    if len < 0.001 then return nil end
    fx, fy = fx / len, fy / len
    local ax, ay = a:getX(), a:getY()
    local out = {}
    local s, last = -b.rear + b.r, b.front - b.r
    while true do
        if s > last then s = last end
        out[#out + 1] = { ax + fx * s, ay + fy * s }
        if s >= last then break end
        s = s + b.r
    end
    return out
end

-- The long animals near this frame's path, as rows of circles, in place of their cylinders
local function addBodies(p, dt, c)
    local P = F.PROJ
    if p.h > P.clearAboveH and p.h + p.vh * dt > P.clearAboveH then return end
    local animals = getCell().getAnimals and getCell():getAnimals()
    if not animals or animals:size() == 0 then return end
    local chars = {}
    for i = 1, #c.chars do
        local e = c.chars[i]
        local o = e.o
        local long = type(o) ~= "table" and instanceof(o, "IsoAnimal") and bodyOf(o:getAnimalType() or "") ~= nil
        if not long then chars[#chars + 1] = e end
    end
    local x1, y1 = p.x + p.vx * dt, p.y + p.vy * dt
    local minX, maxX = math.min(p.x, x1), math.max(p.x, x1)
    local minY, maxY = math.min(p.y, y1), math.max(p.y, y1)
    for i = 0, animals:size() - 1 do
        local a = animals:get(i)
        local t = a:getAnimalType() or ""
        local b = bodyOf(t)
        if b and not a:isDead() and not p.hit[a] and math.floor(a:getZ()) == p.z then
            local ax, ay = a:getX(), a:getY()
            local m = P.pathMargin + b.front
            if ax >= minX - m and ax <= maxX + m and ay >= minY - m and ay <= maxY + m then
                local r0, top = F.animalShape(a)
                local cs = bodyCentres(a, b)
                if not cs then
                    chars[#chars + 1] = { o = a, r = r0, top = top }
                else
                    for j = 1, #cs do
                        chars[#chars + 1] = { o = bodyPart(a, cs[j][1], cs[j][2]), r = b.r, top = top }
                    end
                end
            end
        end
    end
    c.chars = chars
end

local warned = false
F.pathCandidates = function(p, dt)
    local c = F.ke_pathCandidates(p, dt)
    if type(c) == "table" and type(c.chars) == "table" then
        local ok, err = pcall(addBodies, p, dt, c)
        if not ok and not warned then
            warned = true
            print(TAG .. "long body shapes failed, cylinders used: " .. tostring(err))
        end
    end
    return c
end

-- The long animal the cursor is on, and the height on it (metres) pointed at; nil for none
local function longAnimalUnderCursor(shooter, range)
    local mx, my = F.aimScreenPoint(shooter)
    if not mx then return nil end
    local animals = getCell().getAnimals and getCell():getAnimals()
    if not animals or animals:size() == 0 then return nil end
    local PR = F.PROJ
    local pn, z = shooter:getPlayerNum(), math.floor(shooter:getZ())
    local sx, sy = shooter:getX(), shooter:getY()
    local floorPx = isoToScreenY(pn, sx, sy, z + 1) - isoToScreenY(pn, sx, sy, z)       -- negative: up
    local pad = math.abs(floorPx) * 0.06
    local best, bestH, bestFy
    for i = 0, animals:size() - 1 do
        local a = animals:get(i)
        local t = a:getAnimalType() or ""
        local b = bodyOf(t)
        if b and not a:isDead() then
            local az = a:getZ()
            local lz = math.floor(az)
            if lz <= z + PR.pickLevelsUp and lz >= z - PR.pickLevelsDown
                    and IsoUtils.DistanceTo(a:getX(), a:getY(), sx, sy) <= range + 3 + b.front then
                local _, top = F.animalShape(a)
                local cs = bodyCentres(a, b)
                for j = 1, (cs and #cs or 0) do
                    local cx, cy = cs[j][1], cs[j][2]
                    local fx, fy = isoToScreenX(pn, cx, cy, az), isoToScreenY(pn, cx, cy, az)
                    local headY = fy + floorPx * (top / PR.floorM)
                    if my <= fy + pad and my >= headY - pad then
                        -- (the circle's width on screen: r along the screen's own left-right, which is x+ y-)
                        local k = b.r * 0.7071
                        local halfW = math.abs(isoToScreenX(pn, cx + k, cy - k, az) - fx)
                        -- overlapping: the one in front (lower on screen) is the one the player sees
                        if math.abs(mx - fx) <= halfW and (not bestFy or fy > bestFy) then
                            best, bestFy = a, fy
                            bestH = math.max(0.05, math.min(top, (fy - my) / (fy - headY) * top))
                        end
                    end
                end
            end
        end
    end
    return best, bestH
end

local warnedPick = false
F.ke_cursorTarget = F.cursorTarget
F.cursorTarget = function(shooter, range)
    local t, h = F.ke_cursorTarget(shooter, range)
    -- (a zombie, a player or a target under the cursor stays; ViewPoint's 3D view has its own aim)
    if t ~= nil and not instanceof(t, "IsoAnimal") then return t, h end
    if not (shooter and shooter:isLocalPlayer() and isoToScreenX and range) then return t, h end
    if F.viewpointView and F.viewpointView(shooter) then return t, h end
    local ok, a, ah = pcall(longAnimalUnderCursor, shooter, range)
    if not ok then
        if not warnedPick then
            warnedPick = true
            print(TAG .. "long body cursor pick failed, Fletcher's used: " .. tostring(a))
        end
        return t, h
    end
    if a then return a, ah end
    return t, h
end

F.stepProjectile = function(p, dt)
    local out = F.ke_stepProjectile(p, dt)
    if type(out) == "table" and type(out.target) == "table" and out.target.ke_animal then
        local a = out.target.ke_animal
        out.target = a
        -- how far ahead of the animal's position the arrow struck (tiles along the way it faces)
        local ok, along = pcall(function()
            local d = a:getForwardDirection()
            local fx, fy = d:getX(), d:getY()
            local len = math.sqrt(fx * fx + fy * fy)
            return ((out.x - a:getX()) * fx + (out.y - a:getY()) * fy) / len
        end)
        p.ke_hit = ok and { animal = a, along = along } or nil
    end
    return out
end

F.ke_projectileDamage = F.projectileDamage
F.projectileDamage = function(p, target, h)
    local hit = p.ke_hit
    if hit and hit.animal == target then
        local b = bodyOf(target:getAnimalType() or "")
        if b then
            local _, top = F.animalShape(target)
            local vital = hit.along >= b.front - VITAL_PART * (b.front + b.rear)
            h = vital and top or top * 0.5
        end
    end
    return F.ke_projectileDamage(p, target, h)
end

local count = 0
for _ in pairs(SHAPES) do count = count + 1 end
for _ in pairs(MADE_FROM) do count = count + 1 end
local long = 0
for _ in pairs(BODY) do long = long + 1 end
print(TAG .. "animal hit shapes active: types=" .. tostring(count) .. " long_bodies=" .. tostring(long))
