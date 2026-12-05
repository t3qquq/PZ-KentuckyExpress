--[[
    The deer family: species on the vanilla stag skeleton, playing the stag's clips (anim set "buck"),
    so the female and the young use it too; the moose plays them under the "ram" set (below). Sizes are
    against the vanilla stag mesh (a vanilla buck is 0.85 to 1.2).

    Test rungs (debug spawn only, no wild herds), to tell in one playtest which layer works:
      hatest_bigbuck  rung A: a new type on the vanilla stag model, a new texture, bigger
      hatest_rtbuck   rung B: the vanilla stag mesh passed through the mod's exporter
      moosebull       rung C: a reshaped mesh
]]

require "HuntingAnimals/HA_Core"

local deerSet = { animset = "buck" }

HuntingAnimals.species{
    id = "hatesta", squeezed = false, breed = "hatesta", base = { male = "buck" }, baseBreed = "whitetailed", baseGroup = "deer",
    set = deerSet, noMigration = true,
    types = { male = { id = "hatest_bigbuck", minSize = 1.5, maxSize = 1.6 } },
    textures = { male = "HA_TestBuck" },
    hunting = { male = { size = "large", xp = 50, wary = 1.1, kind = "deer", smells = true } },
}

HuntingAnimals.species{
    id = "hatestb", squeezed = false, breed = "hatestb", base = { male = "buck" }, baseBreed = "whitetailed", baseGroup = "deer",
    set = deerSet, noMigration = true,
    types = { male = { id = "hatest_rtbuck", model = "HA_DeerStagRT" } },
    textures = { male = "DeerStag" },
    hunting = { male = { size = "large", xp = 50, wary = 1.1, kind = "deer", smells = true } },
}

-- sounds: the vanilla deer set with some voices replaced by the Hunting mod's recordings
local function deerSounds(role, voices)
    local base = HuntingAnimals.baseSounds(role, "whitetailed")
    local s = HuntingAnimals.deepcopy(base)
    for k, v in pairs(voices or {}) do s[k] = v end
    return s
end

-- Elk: pale body, dark head, neck and legs, a pale rump; bulls bugle in the rut (the Hunting mod plays
-- the bugle; here the everyday mews and the alarm bark).
HuntingAnimals.species{
    id = "elk", breed = "wapiti",
    base = { male = "buck", female = "doe", baby = "fawn" }, baseBreed = "whitetailed", baseGroup = "deer",
    set = { animset = "buck", animalSize = 0.45, collisionSize = 0.33, spottingDist = 19, corpseSize = 3.5,
            trailerBaseSize = 500, minBlood = 2000, maxBlood = 5000, wildFleeTimeUntilDeadTimer = 1000,
            shadoww = 0.85, shadowfm = 1.7, shadowbm = 1.7 },
    types = {
        male = { id = "elkbull", model = "HA_ElkBull", minSize = 1.38, maxSize = 1.55, minWeight = 300, maxWeight = 480 },
        female = { id = "elkcow", model = "HA_ElkCow", minSize = 1.25, maxSize = 1.38, minWeight = 200, maxWeight = 290 },
        baby = { id = "elkcalf", model = "HA_ElkCow", minSize = 0.6, maxSize = 0.95, minWeight = 15, maxWeight = 150,
                 collisionSize = 0.28, animalSize = 0.25 },
    },
    textures = { male = "HA_ElkBull", female = "HA_ElkCow", baby = "HA_ElkCalf" },
    sounds = {
        male = deerSounds("buck", {
            idle = { name = "HuntingElkMew", intervalMin = 20, intervalMax = 40, slot = "voice" },
            stressed = { name = "HuntingElkBark", intervalMin = 20, intervalMax = 40, slot = "voice" } }),
        female = deerSounds("doe", {
            idle = { name = "HuntingElkMew", intervalMin = 15, intervalMax = 30, slot = "voice" },
            stressed = { name = "HuntingElkBark", intervalMin = 20, intervalMax = 40, slot = "voice" } }),
        baby = deerSounds("fawn"),
    },
    migration = { minAnimal = 3, maxAnimal = 7, maxMale = 1, babyChance = 40, speed = 0.07, trackSize = "large" },
    hunting = {
        male = { size = "huge", xp = 80, wary = 1.1, kind = "elk", smells = true },
        female = { size = "huge", xp = 70, wary = 1.1, kind = "elk", smells = true },
        baby = { size = "large", xp = 25, wary = 1.1, kind = "elk", smells = true },
    },
}

-- Moose: the biggest deer. Poor eyes, good nose and ears; stands its ground more than it runs. It fights, and
-- "buck" has no attack state: its models use our animationsMesh HA_Moose (the stag's clips under the "ram"
-- set's names), so HA_Core gives every moose type "ram" (attack, hook; no alerted stare: canBeAlerted off).
HuntingAnimals.species{
    id = "moose", squeezed = false, breed = "moose",
    base = { male = "buck", female = "doe", baby = "fawn" }, baseBreed = "whitetailed", baseGroup = "deer",
    set = { animalSize = 0.5, collisionSize = 0.34, spottingDist = 15, corpseSize = 4,
            trailerBaseSize = 600, minBlood = 2500, maxBlood = 6000, wildFleeTimeUntilDeadTimer = 1100,
            shadoww = 0.9, shadowfm = 1.8, shadowbm = 1.8, sitRandomly = true },
    types = {
        male = { id = "moosebull", model = "HA_MooseBull", minSize = 1.65, maxSize = 1.85,
                 minWeight = 380, maxWeight = 700 },
        female = { id = "moosecow", model = "HA_MooseCow", minSize = 1.5, maxSize = 1.68,
                   minWeight = 270, maxWeight = 450 },
        baby = { id = "moosecalf", model = "HA_MooseCow", minSize = 0.7, maxSize = 1.1,
                 minWeight = 60, maxWeight = 250, collisionSize = 0.3, animalSize = 0.3 },
    },
    textures = { male = "HA_Moose", female = "HA_Moose", baby = "HA_Moose" },
    migration = { minAnimal = 1, maxAnimal = 1, maxMale = 1, babyChance = 50, speed = 0.06, trackSize = "large" },
    hunting = {
        male = { size = "huge", xp = 90, wary = 0.9, kind = "moose", smells = true },
        female = { size = "huge", xp = 80, wary = 0.9, kind = "moose", smells = true },
        baby = { size = "large", xp = 30, wary = 1.0, kind = "moose", smells = true },
    },
}
