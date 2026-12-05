--[[
    Small game and furbearers on the vanilla rabbit, raccoon and rat skeletons. Each species has one mesh
    (tools/model/species/<animal>.py) and one texture for the male, the female and the young; the young is
    the adult mesh at a smaller size.

    Rabbit skeleton (Rab_Body, anim set "rabbit"): jackrabbit, gray squirrel. Their young copy the vanilla
    rabbit kitten (its behaviour), so the anim set and the skeleton models are set back to the adult rabbit's:
    the kitten's own ("rabkitten", Rabbit_KittenSkeleton) belong to another skeleton.
    Raccoon skeleton (Raccoon_Body, anim set "raccoon", which has climbfence): opossum, groundhog, armadillo,
    porcupine, beaver.
    Rat skeleton (Rat_Body, anim set "rat"): muskrat.

    Every species joins the vanilla small wild group's migration rules ("rabbit") and leaves rabbit tracks; no
    spawnIn (they do not join the map's zones yet). Voices are the base skeleton's vanilla animal's.

    Sizes against the vanilla animals: a vanilla rabbit is 1.0 to 1.2, a raccoon 0.9 to 1.2 (size 1.0 is a real
    raccoon, about 70 cm with the tail), a rat 0.7 to 1.0.
]]

require "HuntingAnimals/HA_Core"

local function hunt(size, xp, wary, kind)
    local young = math.max(1, math.floor(xp / 3 + 0.5))
    return {
        male = { size = size, xp = xp, wary = wary, kind = kind },
        female = { size = size, xp = xp, wary = wary, kind = kind },
        baby = { size = "small", xp = young, wary = wary, kind = kind },
    }
end

local function one(tex) return { male = tex, female = tex, baby = tex } end

-- the young of the rabbit-skeleton species: the adult mesh, so the adult rabbit's anim set and skeletons
local rabbitSet = { wild = true, animset = "rabbit", bodyModelSkel = "Rabbit_Skeleton",
                    bodyModelSkelNoHead = "Rabbit_Skeleton_NoHead" }
local rabbitBase = { male = "rabbuck", female = "rabdoe", baby = "rabkitten" }
local raccoonBase = { male = "raccoonboar", female = "raccoonsow", baby = "raccoonkit" }
local ratBase = { male = "rat", female = "ratfemale", baby = "ratbaby" }

-- Black-tailed jackrabbit: very long black-tipped ears, long hind feet, grey-buff agouti, the tail black on
-- top; about 1.4 times the vanilla rabbit. Very wary.
HuntingAnimals.species{
    id = "jackrabbit", breed = "blacktailedjack",
    base = rabbitBase, baseBreed = "cottontail", baseGroup = "rabbit", wildGroup = "rabbit", tracks = "rabbit",
    set = rabbitSet,
    types = {
        male = { id = "jackrabbitbuck", model = "HA_Jackrabbit", minSize = 1.45, maxSize = 1.65, minWeight = 3, maxWeight = 8,
                 spottingDist = 18, collisionSize = 0.14 },
        female = { id = "jackrabbitdoe", model = "HA_Jackrabbit", minSize = 1.45, maxSize = 1.65, minWeight = 3, maxWeight = 8,
                   spottingDist = 18, collisionSize = 0.14 },
        baby = { id = "jackrabbitkit", model = "HA_Jackrabbit", minSize = 0.75, maxSize = 1.05, minWeight = 1, maxWeight = 3 },
    },
    textures = one("HA_Jackrabbit"),
    migration = { minAnimal = 1, maxAnimal = 3, maxMale = 1, babyChance = 35 },
    hunting = hunt("small", 10, 1.4, "rabbit"),
}

-- Eastern gray squirrel: the big bushy tail curled over the back, grey with a brownish wash, white belly;
-- about 0.6 times the vanilla rabbit.
HuntingAnimals.species{
    id = "graysquirrel", breed = "easterngray",
    base = rabbitBase, baseBreed = "cottontail", baseGroup = "rabbit", wildGroup = "rabbit", tracks = "rabbit",
    set = rabbitSet,
    types = {
        male = { id = "squirrelboar", model = "HA_GraySquirrel", minSize = 0.65, maxSize = 0.78, minWeight = 0.6, maxWeight = 1.4,
                 spottingDist = 12 },
        female = { id = "squirrelsow", model = "HA_GraySquirrel", minSize = 0.65, maxSize = 0.78, minWeight = 0.6, maxWeight = 1.4,
                   spottingDist = 12 },
        baby = { id = "squirrelkit", model = "HA_GraySquirrel", minSize = 0.40, maxSize = 0.55, minWeight = 0.2, maxWeight = 0.5 },
    },
    textures = one("HA_GraySquirrel"),
    migration = { minAnimal = 1, maxAnimal = 3, maxMale = 2, babyChance = 30 },
    hunting = hunt("small", 5, 1.2, "small"),
}

-- Virginia opossum: grizzled grey-white, a white pointed face, black ears and legs, a long naked tail.
HuntingAnimals.species{
    id = "opossum", breed = "virginiaopossum",
    base = raccoonBase, baseBreed = "grey", baseGroup = "raccoon", wildGroup = "rabbit", tracks = "rabbit",
    set = { wild = true },
    types = {
        male = { id = "opossumjack", model = "HA_Opossum", minSize = 0.95, maxSize = 1.1, minWeight = 5, maxWeight = 10 },
        female = { id = "opossumjill", model = "HA_Opossum", minSize = 0.88, maxSize = 1.0, minWeight = 4, maxWeight = 8 },
        baby = { id = "opossumjoey", model = "HA_Opossum", minSize = 0.45, maxSize = 0.8, minWeight = 0.5, maxWeight = 4 },
    },
    textures = one("HA_Opossum"),
    migration = { minAnimal = 1, maxAnimal = 1, maxMale = 1, babyChance = 40 },
    hunting = hunt("small", 6, 1.0, "small"),
}

-- Groundhog: a chunky low brown loaf on short legs, a dark face, a short dark tail.
HuntingAnimals.species{
    id = "groundhog", breed = "woodchuck",
    base = raccoonBase, baseBreed = "grey", baseGroup = "raccoon", wildGroup = "rabbit", tracks = "rabbit",
    set = { wild = true },
    types = {
        male = { id = "groundhogboar", model = "HA_Groundhog", minSize = 0.9, maxSize = 1.02, minWeight = 5, maxWeight = 10 },
        female = { id = "groundhogsow", model = "HA_Groundhog", minSize = 0.85, maxSize = 0.98, minWeight = 4, maxWeight = 9 },
        baby = { id = "groundhogkit", model = "HA_Groundhog", minSize = 0.45, maxSize = 0.75, minWeight = 1, maxWeight = 4 },
    },
    textures = one("HA_Groundhog"),
    migration = { minAnimal = 1, maxAnimal = 2, maxMale = 1, babyChance = 35 },
    hunting = hunt("small", 8, 1.2, "small"),
}

-- Nine-banded armadillo: the banded shell, a small pointed head with upright ears, a long ringed tail.
-- Poor eyes.
HuntingAnimals.species{
    id = "armadillo", breed = "ninebanded",
    base = raccoonBase, baseBreed = "grey", baseGroup = "raccoon", wildGroup = "rabbit", tracks = "rabbit",
    set = { wild = true, spottingDist = 8 },
    types = {
        male = { id = "armadillomale", model = "HA_Armadillo", minSize = 0.95, maxSize = 1.08, minWeight = 5, maxWeight = 11 },
        female = { id = "armadillofemale", model = "HA_Armadillo", minSize = 0.9, maxSize = 1.02, minWeight = 5, maxWeight = 10 },
        baby = { id = "armadillopup", model = "HA_Armadillo", minSize = 0.45, maxSize = 0.75, minWeight = 1, maxWeight = 4 },
    },
    textures = one("HA_Armadillo"),
    migration = { minAnimal = 1, maxAnimal = 1, maxMale = 1, babyChance = 40 },
    hunting = hunt("small", 7, 1.0, "small"),
}

-- North American porcupine: a hunched dark body under long pale-tipped quills. Slow, not very wary.
HuntingAnimals.species{
    id = "porcupine", breed = "northernporcupine",
    base = raccoonBase, baseBreed = "grey", baseGroup = "raccoon", wildGroup = "rabbit", tracks = "rabbit",
    set = { wild = true },
    types = {
        male = { id = "porcupineboar", model = "HA_Porcupine", minSize = 1.1, maxSize = 1.25, minWeight = 9, maxWeight = 20 },
        female = { id = "porcupinesow", model = "HA_Porcupine", minSize = 1.02, maxSize = 1.16, minWeight = 8, maxWeight = 16 },
        baby = { id = "porcupette", model = "HA_Porcupine", minSize = 0.5, maxSize = 0.85, minWeight = 1, maxWeight = 6 },
    },
    textures = one("HA_Porcupine"),
    migration = { minAnimal = 1, maxAnimal = 1, maxMale = 1, babyChance = 35, speed = 0.02 },
    hunting = hunt("small", 8, 1.0, "small"),
}

-- North American beaver: a big rounded brown body, a flat paddle tail, orange incisors; family groups.
HuntingAnimals.species{
    id = "beaver", breed = "americanbeaver",
    base = raccoonBase, baseBreed = "grey", baseGroup = "raccoon", wildGroup = "rabbit", tracks = "rabbit",
    set = { wild = true, trailerBaseSize = 90 },
    types = {
        male = { id = "beavermale", model = "HA_Beaver", minSize = 1.5, maxSize = 1.75, minWeight = 20, maxWeight = 40 },
        female = { id = "beaverfemale", model = "HA_Beaver", minSize = 1.45, maxSize = 1.7, minWeight = 18, maxWeight = 38 },
        baby = { id = "beaverkit", model = "HA_Beaver", minSize = 0.7, maxSize = 1.2, minWeight = 2, maxWeight = 12 },
    },
    textures = one("HA_Beaver"),
    migration = { minAnimal = 2, maxAnimal = 5, maxMale = 1, babyChance = 50, speed = 0.02, trackSize = "medium" },
    hunting = {
        male = { size = "medium", xp = 15, wary = 1.3, kind = "small" },
        female = { size = "medium", xp = 15, wary = 1.3, kind = "small" },
        baby = { size = "small", xp = 5, wary = 1.3, kind = "small" },
    },
}

-- Muskrat: a chunky dark brown rat-like body, a flattened scaly tail; about 3 times a vanilla rat's weight.
HuntingAnimals.species{
    id = "muskrat", breed = "commonmuskrat",
    base = ratBase, baseBreed = "grey", baseGroup = "rat", wildGroup = "rabbit", tracks = "rabbit",
    set = { wild = true },
    types = {
        male = { id = "muskratmale", model = "HA_Muskrat", minSize = 1.35, maxSize = 1.55, minWeight = 1.2, maxWeight = 2.6 },
        female = { id = "muskratfemale", model = "HA_Muskrat", minSize = 1.3, maxSize = 1.5, minWeight = 1.1, maxWeight = 2.4 },
        baby = { id = "muskratkit", model = "HA_Muskrat", minSize = 0.6, maxSize = 1.0, minWeight = 0.2, maxWeight = 0.8 },
    },
    textures = one("HA_Muskrat"),
    migration = { minAnimal = 1, maxAnimal = 4, maxMale = 2, babyChance = 45 },
    hunting = hunt("small", 6, 1.2, "small"),
}
