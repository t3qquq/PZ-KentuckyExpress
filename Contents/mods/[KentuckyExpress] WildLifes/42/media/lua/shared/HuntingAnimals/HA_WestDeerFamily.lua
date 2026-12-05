--[[
    The western deer family: mule deer and pronghorn on the vanilla stag skeleton, playing the stag's clips
    (anim set "buck") for every type, as the elk and the moose do. The young use the female's mesh.

    Sizes are against the vanilla stag mesh (a vanilla whitetail buck at size 1.0 is a real whitetail).
    Weights are real kilograms, as for the vanilla cattle and the mod's other species.
]]

require "HuntingAnimals/HA_Core"

-- Mule deer: a little bigger and stockier than the whitetail, greyer, huge ears, a white rump and a thin
-- black-tipped tail, forked antlers. Less flighty than a whitetail (it stops to look back). Vanilla deer
-- voices (the Hunting mod has no mule deer recordings).
HuntingAnimals.species{
    id = "muledeer", breed = "muledeer",
    base = { male = "buck", female = "doe", baby = "fawn" }, baseBreed = "whitetailed", baseGroup = "deer",
    set = { animset = "buck", canBeDomesticated = false, spottingDist = 19 },
    types = {
        male = { id = "muledeerbuck", model = "HA_MuleDeerBuck", minSize = 1.05, maxSize = 1.25,
                 minWeight = 55, maxWeight = 130, animalSize = 0.32, collisionSize = 0.33, corpseSize = 2.7,
                 trailerBaseSize = 320, minBlood = 900, maxBlood = 2700, shadoww = 0.75, shadowfm = 1.6,
                 shadowbm = 1.6 },
        female = { id = "muledeerdoe", model = "HA_MuleDeerDoe", minSize = 0.95, maxSize = 1.08,
                   minWeight = 40, maxWeight = 75 },
        baby = { id = "muledeerfawn", model = "HA_MuleDeerDoe", minSize = 0.55, maxSize = 0.9,
                 minWeight = 3, maxWeight = 40 },
    },
    textures = { male = "HA_MuleDeerBuck", female = "HA_MuleDeerDoe", baby = "HA_MuleDeerFawn" },
    migration = { minAnimal = 2, maxAnimal = 6, maxMale = 1, babyChance = 35, speed = 0.07, trackSize = "large" },
    hunting = {
        male = { size = "large", xp = 50, wary = 1.0, kind = "deer", smells = true },
        female = { size = "large", xp = 45, wary = 1.0, kind = "deer", smells = true },
        baby = { size = "medium", xp = 17, wary = 1.1, kind = "deer", smells = true },
    },
}

-- Pronghorn: smaller and slimmer than a deer, cinnamon above and crisp white below, a big white rump,
-- two white throat bands; bucks have black cheek patches and black pronged horns, does no horns. The
-- wariest big game: huge eyes, it spots a hunter from far off. Vanilla deer voices.
HuntingAnimals.species{
    id = "pronghorn", breed = "pronghorn",
    base = { male = "buck", female = "doe", baby = "fawn" }, baseBreed = "whitetailed", baseGroup = "deer",
    set = { animset = "buck", canBeDomesticated = false, spottingDist = 27 },
    types = {
        male = { id = "pronghornbuck", model = "HA_PronghornBuck", minSize = 0.79, maxSize = 0.85,
                 minWeight = 40, maxWeight = 65, animalSize = 0.25, collisionSize = 0.28, corpseSize = 2.0,
                 trailerBaseSize = 200, minBlood = 600, maxBlood = 1800, shadoww = 0.55, shadowfm = 1.2,
                 shadowbm = 1.2 },
        female = { id = "pronghorndoe", model = "HA_PronghornDoe", minSize = 0.75, maxSize = 0.8,
                   minWeight = 34, maxWeight = 50, animalSize = 0.24, collisionSize = 0.27, corpseSize = 1.9,
                   trailerBaseSize = 180, minBlood = 550, maxBlood = 1600, shadoww = 0.52, shadowfm = 1.15,
                   shadowbm = 1.15 },
        baby = { id = "pronghornfawn", model = "HA_PronghornDoe", minSize = 0.42, maxSize = 0.72,
                 minWeight = 3, maxWeight = 30 },
    },
    textures = { male = "HA_PronghornBuck", female = "HA_PronghornDoe", baby = "HA_PronghornFawn" },
    migration = { minAnimal = 3, maxAnimal = 8, maxMale = 1, babyChance = 40, speed = 0.08, trackSize = "medium" },
    hunting = {
        male = { size = "medium", xp = 55, wary = 1.5, kind = "pronghorn", smells = true },
        female = { size = "medium", xp = 50, wary = 1.5, kind = "pronghorn", smells = true },
        baby = { size = "small", xp = 18, wary = 1.4, kind = "pronghorn", smells = true },
    },
}
