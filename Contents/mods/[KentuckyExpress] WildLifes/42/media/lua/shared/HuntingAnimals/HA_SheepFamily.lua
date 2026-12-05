--[[
    The wild sheep family: bighorn sheep and mountain goat on the vanilla sheep skeletons. Each type keeps
    its vanilla skeleton and anim set: the ram mesh plays "ram" (which has the headbutt, so rams and billies
    can butt), the ewe mesh "ewe", the lamb mesh "lamb". Wild herds, tracks and the migration group are
    copied from the deer (sheep are a farm group).

    Sizes are against each vanilla sheep mesh, worked out from its shoulder height so that, next to a
    vanilla whitetail buck at size 1.0, a bighorn ram or a billy stands about as tall at the shoulder.
    Weights are real kilograms, as for the vanilla cattle and the mod's other species. The farm sheep's
    wool, milking, petting, picking up and leash are switched off. No wild spawns yet (no spawnIn).
]]

require "HuntingAnimals/HA_Core"
pcall(require, "Definitions/animal/SheepDefinitions")

local wildSheep = { canBeDomesticated = false, maxWool = 0, canBeMilked = false, canBePet = false,
                    canBeAttached = false, canBePicked = false }

local function merged(a, b)
    local o = HuntingAnimals.copy(a)
    for k, v in pairs(b) do o[k] = v end
    return o
end

-- Bighorn sheep: stocky and brown with a white rump, muzzle and belly; rams carry massive curled horns and
-- butt when cornered, ewes short spikes. Sharp-eyed. Vanilla sheep voices.
HuntingAnimals.species{
    id = "bighorn", breed = "rockybighorn",
    base = { male = "ram", female = "ewe", baby = "lamb" }, baseBreed = "suffolk", baseGroup = "sheep",
    wildGroup = "deer",
    set = merged(wildSheep, { spottingDist = 20 }),
    types = {
        male = { id = "bighornram", model = "HA_BighornRam", bodyModelFleece = "HA_BighornRam",
                 minSize = 1.65, maxSize = 1.85, minWeight = 60, maxWeight = 140, animalSize = 0.25,
                 collisionSize = 0.22, trailerBaseSize = 260, shadoww = 0.62, shadowfm = 1.6, shadowbm = 1.6,
                 wildFleeTimeUntilDeadTimer = 800 },
        female = { id = "bighornewe", model = "HA_BighornEwe", bodyModelFleece = "HA_BighornEwe",
                   minSize = 1.52, maxSize = 1.70, minWeight = 40, maxWeight = 85, animalSize = 0.22,
                   collisionSize = 0.21, trailerBaseSize = 200, shadoww = 0.55, shadowfm = 1.5, shadowbm = 1.5,
                   wildFleeTimeUntilDeadTimer = 700 },
        baby = { id = "bighornlamb", model = "HA_BighornLamb", minSize = 1.5, maxSize = 2.4,
                 minWeight = 3, maxWeight = 40, wildFleeTimeUntilDeadTimer = 300 },
    },
    textures = { male = "HA_BighornRam", female = "HA_BighornEwe", baby = "HA_BighornLamb" },
    migration = { minAnimal = 3, maxAnimal = 8, maxMale = 2, babyChance = 40, speed = 0.05, trackSize = "medium" },
    hunting = {
        male = { size = "large", xp = 70, wary = 1.2, kind = "sheep", smells = true },
        female = { size = "large", xp = 60, wary = 1.2, kind = "sheep", smells = true },
        baby = { size = "medium", xp = 23, wary = 1.2, kind = "sheep", smells = true },
    },
}

-- Mountain goat: all white and shaggy, a shoulder hump, a beard, black dagger horns on both sexes. Not a
-- true goat; billies fight with their horns. Vanilla sheep voices (the game has no goat).
HuntingAnimals.species{
    id = "mountaingoat", breed = "mtgoat",
    base = { male = "ram", female = "ewe", baby = "lamb" }, baseBreed = "rambouillet", baseGroup = "sheep",
    wildGroup = "deer",
    set = merged(wildSheep, { spottingDist = 18 }),
    types = {
        male = { id = "mtgoatbilly", model = "HA_MtGoatBilly", bodyModelFleece = "HA_MtGoatBilly",
                 minSize = 1.58, maxSize = 1.78, minWeight = 60, maxWeight = 140, animalSize = 0.25,
                 collisionSize = 0.22, trailerBaseSize = 250, shadoww = 0.62, shadowfm = 1.6, shadowbm = 1.6,
                 wildFleeTimeUntilDeadTimer = 800 },
        female = { id = "mtgoatnanny", model = "HA_MtGoatNanny", bodyModelFleece = "HA_MtGoatNanny",
                   minSize = 1.45, maxSize = 1.62, minWeight = 45, maxWeight = 85, animalSize = 0.22,
                   collisionSize = 0.21, trailerBaseSize = 200, shadoww = 0.55, shadowfm = 1.5, shadowbm = 1.5,
                   wildFleeTimeUntilDeadTimer = 700 },
        baby = { id = "mtgoatkid", model = "HA_MtGoatKid", minSize = 1.5, maxSize = 2.3,
                 minWeight = 3, maxWeight = 35, wildFleeTimeUntilDeadTimer = 300 },
    },
    textures = { male = "HA_MtGoatBilly", female = "HA_MtGoatNanny", baby = "HA_MtGoatKid" },
    migration = { minAnimal = 2, maxAnimal = 5, maxMale = 1, babyChance = 40, speed = 0.04, trackSize = "medium" },
    hunting = {
        male = { size = "large", xp = 70, wary = 1.0, kind = "goat", smells = true },
        female = { size = "large", xp = 62, wary = 1.0, kind = "goat", smells = true },
        baby = { size = "medium", xp = 23, wary = 1.0, kind = "goat", smells = true },
    },
}
