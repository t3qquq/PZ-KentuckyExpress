-- [KentuckyExpress] Archery Fix - hit shapes of this server's animals (client and server)
--
-- Fletcher (id Fletcher, 0.13.0) hits an animal as an upright cylinder at its position: the radius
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
-- in the model viewer). top is the back / head line, without antlers. The radius is halfway between
-- half the body's length and half its width: a cylinder cannot be long, so head and rump still
-- stick out of it and the flanks are a little generous.
-- An infected animal uses the game's own model: it takes the height of the animal it was made from.

local TAG = "[KE-FletcherFix] "

local active = false
pcall(function() active = getActivatedMods():contains("Fletcher") end)
if not active then return end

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

F.ke_animalShape = F.animalShape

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

local count = 0
for _ in pairs(SHAPES) do count = count + 1 end
for _ in pairs(MADE_FROM) do count = count + 1 end
print(TAG .. "animal hit shapes active: types=" .. tostring(count))
