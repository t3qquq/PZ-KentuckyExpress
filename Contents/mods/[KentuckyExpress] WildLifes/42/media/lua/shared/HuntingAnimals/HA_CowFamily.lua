--[[
    The cattle family: species on the vanilla cattle skeletons. Bull and cow play the "cow" anim set (it
    has an attack), the calf "cowcalf"; the vanilla copies carry the right anim set, so none is set here.
    Wild herds are copied from the deer's migration group (cattle are a farm group).
]]

require "HuntingAnimals/HA_Core"

-- the vanilla angus sounds with some voices replaced (the Hunting mod's bison bellow)
local function cattleSounds(role, voices)
    local base = HuntingAnimals.baseSounds(role, "angus")
    local s = HuntingAnimals.deepcopy(base)
    for k, v in pairs(voices or {}) do s[k] = v end
    return s
end

-- American bison: a massive shoulder hump with the head carried low, a shaggy dark head and forequarters,
-- light short-haired hindquarters, short black horns on both sexes; calves are reddish orange. Poor eyes,
-- a good nose; bulls stand their ground and charge (the vanilla bull's attack).
-- Sizes against the vanilla meshes: a bison bull stands about 1.8 m at the hump, 600 to 1000 kg; a cow
-- about 1.5 m, 350 to 550 kg.
HuntingAnimals.species{
    id = "bison", breed = "plainsbison",
    base = { male = "bull", female = "cow", baby = "cowcalf" }, baseBreed = "angus", baseGroup = "cow",
    wildGroup = "deer",
    set = { wild = true, canBeDomesticated = false, canBeMilked = false, spottingDist = 14,
            wildFleeTimeUntilDeadTimer = 1200, sitRandomly = true },
    types = {
        male = { id = "bisonbull", model = "HA_BisonBull", minSize = 1.05, maxSize = 1.18,
                 minWeight = 600, maxWeight = 1000, corpseSize = 4.5 },
        female = { id = "bisoncow", model = "HA_BisonCow", minSize = 0.94, maxSize = 1.04,
                   minWeight = 350, maxWeight = 550 },
        baby = { id = "bisoncalf", model = "HA_BisonCalf", minSize = 0.85, maxSize = 1.35,
                 minWeight = 20, maxWeight = 250, wildFleeTimeUntilDeadTimer = 500 },
    },
    textures = { male = "HA_BisonBull", female = "HA_BisonCow", baby = "HA_BisonCalf" },
    sounds = {
        male = cattleSounds("bull", {
            idle = { name = "HuntingBisonBellow", intervalMin = 20, intervalMax = 45, slot = "voice" },
            stressed = { name = "HuntingBisonBellow", intervalMin = 20, intervalMax = 40, slot = "voice" } }),
        female = cattleSounds("cow", {
            idle = { name = "HuntingBisonBellow", intervalMin = 35, intervalMax = 70, slot = "voice" },
            stressed = { name = "HuntingBisonBellow", intervalMin = 20, intervalMax = 40, slot = "voice" } }),
        baby = cattleSounds("cowcalf"),
    },
    migration = { minAnimal = 3, maxAnimal = 8, maxMale = 1, babyChance = 40, speed = 0.05, trackSize = "large" },
    hunting = {
        male = { size = "huge", xp = 100, wary = 0.6, kind = "bison", smells = true },
        female = { size = "huge", xp = 100, wary = 0.6, kind = "bison", smells = true },
        baby = { size = "large", xp = 33, wary = 0.6, kind = "bison", smells = true },
    },
}
