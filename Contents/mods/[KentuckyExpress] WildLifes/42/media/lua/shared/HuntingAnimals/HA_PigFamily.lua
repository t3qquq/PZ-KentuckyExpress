--[[
    The pig family: species on the vanilla pig skeletons (anim sets "pig" and "piglet", which have an
    attack), wild herds copied from the deer's migration group.
]]

require "HuntingAnimals/HA_Core"

-- Kentucky Express: every size below is the original times 1.5 (boar 0.85-1.05, sow 0.78-0.92, piglet 1.15-1.7).
-- Feral hog: lean, long-snouted, dark and bristly; sows come black, brown or spotted (one picked per sow),
-- piglets striped. Vanilla boar and sow voices.
HuntingAnimals.species{
    id = "feralhog", breed = "feral",
    base = { male = "boar", female = "sow", baby = "piglet" }, baseBreed = "landrace", baseGroup = "pig",
    wildGroup = "deer",
    set = { wild = true, canBeDomesticated = false, spottingDist = 15, sitRandomly = true },
    types = {
        male = { id = "feralboar", model = "HA_HogBoar", minSize = 1.28, maxSize = 1.58, minWeight = 70, maxWeight = 160 },
        female = { id = "feralsow", model = "HA_HogSow", minSize = 1.17, maxSize = 1.38, minWeight = 50, maxWeight = 110 },
        -- the piglet mesh is a newborn's (a quarter of the sow's length at the game's piglet sizes); every piglet
        -- the game makes starts at minSize, so 1.15 (a third of the sow: a striped piglet out with her, ~35 cm)
        baby = { id = "feralpiglet", model = "HA_HogPiglet", minSize = 1.73, maxSize = 2.55, minWeight = 5, maxWeight = 45 },
    },
    textures = { male = "HA_HogBoar", female = "HA_HogSowBlack,HA_HogSowBrown,HA_HogSowSpotted", baby = "HA_HogPiglet" },
    migration = { minAnimal = 2, maxAnimal = 6, maxMale = 1, babyChance = 50, speed = 0.05, trackSize = "medium" },
    hunting = {
        male = { size = "large", xp = 45, wary = 0.9, kind = "hog", smells = true },
        female = { size = "large", xp = 40, wary = 0.9, kind = "hog", smells = true },
        baby = { size = "small", xp = 12, wary = 1.0, kind = "hog", smells = true },
    },
}
