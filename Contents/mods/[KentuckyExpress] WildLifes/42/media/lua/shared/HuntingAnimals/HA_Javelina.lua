--[[
    The collared peccary (javelina), on the vanilla pig skeletons (anim sets "pig" and "piglet", which have
    an attack): one adult mesh (from the sow) for boar and sow, the young on the piglet mesh. Wild herds
    copied from the deer's migration group (pigs are a farm group). Vanilla pig voices (the base breed's).
]]

require "HuntingAnimals/HA_Core"

-- Javelina: small (about 0.55 of a farm pig, 16 to 30 kg, 0.5 m at the shoulder), a big wedge head, a
-- grizzled grey coat with a pale collar, a bristly mane, no visible tail; the young reddish brown. Poor
-- eyes, a very good nose; travels in bands and bluff-charges when cornered.
HuntingAnimals.species{
    id = "javelina", breed = "collaredpeccary",
    base = { male = "boar", female = "sow", baby = "piglet" }, baseBreed = "largeblack", baseGroup = "pig",
    wildGroup = "deer",
    set = { wild = true, canBeDomesticated = false, spottingDist = 12, wildFleeTimeUntilDeadTimer = 400,
            sitRandomly = true },
    types = {
        male = { id = "javelinaboar", model = "HA_Javelina", minSize = 0.56, maxSize = 0.64,
                 minWeight = 18, maxWeight = 30 },
        female = { id = "javelinasow", model = "HA_Javelina", minSize = 0.53, maxSize = 0.60,
                   minWeight = 16, maxWeight = 26 },
        baby = { id = "javelinapiglet", model = "HA_JavelinaYoung", minSize = 0.9, maxSize = 1.6,
                 minWeight = 1, maxWeight = 14, wildFleeTimeUntilDeadTimer = 250 },
    },
    textures = { male = "HA_Javelina", female = "HA_Javelina", baby = "HA_JavelinaYoung" },
    migration = { minAnimal = 3, maxAnimal = 8, maxMale = 2, babyChance = 40, speed = 0.05, trackSize = "medium" },
    hunting = {
        male = { size = "medium", xp = 25, wary = 1.0, kind = "javelina", smells = true },
        female = { size = "medium", xp = 25, wary = 1.0, kind = "javelina", smells = true },
        baby = { size = "small", xp = 8, wary = 1.0, kind = "javelina", smells = true },
    },
}
