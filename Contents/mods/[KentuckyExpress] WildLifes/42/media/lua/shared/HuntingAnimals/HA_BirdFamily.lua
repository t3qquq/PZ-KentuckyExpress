--[[
    The bird family: species on the vanilla turkey and chicken skeletons. Wild herds (flocks) copy the
    deer's migration group; no ground tracks (the game only draws deer and rabbit prints).
]]

require "HuntingAnimals/HA_Core"

-- Wild turkey: the vanilla turkey models (the same species) with wild textures; wary, sharp-eyed, sees
-- blaze orange. Vanilla turkey voices.
HuntingAnimals.species{
    id = "wildturkey", squeezed = false, breed = "eastern",
    base = { male = "gobblers", female = "turkeyhen", baby = "turkeypoult" }, baseBreed = "meleagris",
    baseGroup = "turkey", wildGroup = "deer", tracks = false,
    set = { wild = true, canBeDomesticated = false, spottingDist = 22 },
    types = {
        male = { id = "wildgobbler", minSize = 0.95, maxSize = 1.05 },
        female = { id = "wildturkeyhen", minSize = 0.8, maxSize = 0.9 },
        baby = { id = "wildpoult" },
    },
    textures = { male = "HA_WildTurkeyGobbler", female = "HA_WildTurkeyHen", baby = "HA_WildTurkeyPoult" },
    migration = { minAnimal = 3, maxAnimal = 8, maxMale = 2, babyChance = 40, speed = 0.05, trackSize = "small" },
    hunting = {
        male = { size = "medium", xp = 25, wary = 1.5, kind = "turkey", seesOrange = true },
        female = { size = "medium", xp = 20, wary = 1.5, kind = "turkey", seesOrange = true },
        baby = { size = "small", xp = 6, wary = 1.3, kind = "turkey", seesOrange = true },
    },
}
