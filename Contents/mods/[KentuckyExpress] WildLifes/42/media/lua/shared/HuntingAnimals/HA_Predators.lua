--[[
    The predators: species on re-proportioned skeletons (tools/model/rigs.py) with their own retargeted
    clips, each rig's clips named for a VANILLA anim set (the game reads action groups only from its own media,
    so a mod-only anim set has no states: no death, no corpse). HA_Core gives every type on a rig that set
    (HA_Rigs.lua) and turns canBeAlerted off where the set has no alerted state:
      canine  (wolf, coyote): the doe's skeleton with shorter legs and neck, on "ram" (attack, hook; no stare)
      vulpine (red fox): the canine rig lower, with a longer back, on "ram"
      feline  (mountain lion, bobcat): the doe lower and longer, a short neck carried low, on "ram"
      bear    (black bear, grizzly): the sow on long legs, on the pig's own "pig" (with its bite attack)
      gator   (alligator): the rat stretched long and low, its tail bones long, slowed, on "ram" (the rat's
              set has no attack, hit reaction or hook)

    Behaviour is the vanilla behaviour of the base animal (they keep their distance and flee like deer); the
    hunting and siege behaviour in the Hunting mod's DESIGN.md is not built.

    No grazing: eatGrass is off for every predator (the bears' sow and boar have it on). Wild animals never get
    hungry in the game (AnimalData.updateHungerAndThirst skips them), so the game never sends one to eat and
    hunger cannot kill one; what looked like eating was clips: the deer's grazing clip in two of the canines' and
    cats' three idle emotes, and the pig's snout-down standing idle on the bears (tools/model/rigs.py
    HUNTER_ON_RAM, BEAR_ON_PIG: they look around instead, a bear stands head up and roots now and then).

    The young: every animal the game makes (debug, wild groups) starts at its minSize (times its size gene, 0.85
    to 0.95) and grows to maxSize, so a young's minSize is the size of one out with its mother, not a newborn:
    pups and kittens 0.55 of the male (0.59 of the female, as the game's fawn is of its doe), cubs 0.5 (0.58 of
    the sow, a cub in its first summer); maxSize just under the female's, so it grows on into her.
]]

require "HuntingAnimals/HA_Core"

-- soft paws instead of hooves, and the Hunting mod's recordings for the voices
local function canineSounds(role, v)
    local s = HuntingAnimals.baseSounds(role, "whitetailed")
    s.walkFront = { name = "AnimalFootstepsRaccoonWalkFront" }
    s.walkBack = { name = "AnimalFootstepsRaccoonWalkBack" }
    s.run = { name = "AnimalFootstepsRaccoonRun" }
    for k, x in pairs(v) do s[k] = x end
    return s
end

-- stressed: a wild animal near the player is stressed most of the time, so this plays far more than idle.
-- It was every 6-12 s, and several of these events hold one or two recordings (bear huff, fox bark):
-- the same file over and over (owner, 2026-11-25). The game's own animals wait 20-40 s.
local function voices(idle, stressed, pain, death, iMin, iMax, sMin, sMax)
    return {
        idle = { name = idle, intervalMin = iMin or 30, intervalMax = iMax or 60, slot = "voice" },
        stressed = { name = stressed, intervalMin = sMin or 20, intervalMax = sMax or 40, slot = "voice" },
        pain = { name = pain, slot = "voice", priority = 50 },
        death = { name = death, slot = "voice", priority = 100 },
    }
end

local function canine(t)
    HuntingAnimals.species{
        id = t.id, breed = t.id,
        base = { male = "buck", female = "doe", baby = "fawn" }, baseBreed = "whitetailed", baseGroup = "deer",
        -- anim set: the rig's ("ram", HA_Core); no alerted stare on it (canBeAlerted off there)
        set = { sitRandomly = true, spottingDist = t.spot, eatGrass = false },
        types = {
            male = { id = t.male, model = t.model, minSize = t.size[1], maxSize = t.size[2],
                     minWeight = t.weight[1], maxWeight = t.weight[2], corpseSize = t.corpse },
            female = { id = t.female, model = t.model, minSize = t.size[1] * 0.93, maxSize = t.size[2] * 0.93,
                       minWeight = t.weight[1] * 0.8, maxWeight = t.weight[2] * 0.8, corpseSize = t.corpse },
            baby = { id = t.baby, model = t.model, minSize = t.size[1] * 0.55, maxSize = t.size[1] * 0.9,
                     minWeight = 1, maxWeight = t.weight[1] * 0.6 },
        },
        textures = { male = t.tex, female = t.tex, baby = t.tex },
        sounds = {
            male = canineSounds("buck", t.voice),
            female = canineSounds("doe", t.voice),
            baby = canineSounds("fawn", t.voice),
        },
        migration = t.migration,
        hunting = {
            male = { size = t.hsize, xp = t.xp, wary = t.wary, kind = "predator", smells = true },
            female = { size = t.hsize, xp = t.xp, wary = t.wary, kind = "predator", smells = true },
            baby = { size = "small", xp = math.floor(t.xp / 3), wary = t.wary, kind = "predator", smells = true },
        },
    }
end

canine{ id = "graywolf", male = "graywolfmale", female = "graywolffemale", baby = "graywolfpup",
        model = "HA_Wolf", tex = "HA_WolfGray", size = { 0.88, 1.0 }, weight = { 40, 65 }, corpse = 1.8, spot = 22,
        voice = voices("HuntingWolfHowl", "HuntingWolfGrowl", "HuntingWolfPain", "HuntingWolfDeath", 60, 120),
        migration = { minAnimal = 2, maxAnimal = 5, maxMale = 1, babyChance = 30, speed = 0.08, trackSize = "medium" },
        hsize = "large", xp = 60, wary = 1.3 }

canine{ id = "coyote", male = "coyotemale", female = "coyotefemale", baby = "coyotepup",
        model = "HA_Coyote", tex = "HA_Coyote", size = { 0.62, 0.70 }, weight = { 11, 20 }, corpse = 1.2, spot = 20,
        voice = voices("HuntingCoyoteHowl", "HuntingCoyoteYip", "HuntingCoyotePain", "HuntingCoyoteDeath", 45, 90),
        migration = { minAnimal = 1, maxAnimal = 3, maxMale = 1, babyChance = 30, speed = 0.08, trackSize = "medium" },
        hsize = "medium", xp = 22, wary = 1.2 }

canine{ id = "redfox", male = "redfoxmale", female = "redfoxfemale", baby = "redfoxkit",
        model = "HA_RedFox", tex = "HA_RedFox", size = { 0.44, 0.50 }, weight = { 4, 8 }, corpse = 0.8, spot = 18,
        voice = voices("HuntingFoxBark", "HuntingFoxBark", "HuntingCoyotePain", "HuntingCoyoteDeath", 60, 120),
        migration = { minAnimal = 1, maxAnimal = 2, maxMale = 1, babyChance = 30, speed = 0.07, trackSize = "small" },
        hsize = "small", xp = 15, wary = 1.3 }

-- cats: silent stalkers (the Hunting mod's cougar recordings; the bobcat borrows the hiss and the pain)
canine{ id = "cougar", male = "cougarmale", female = "cougarfemale", baby = "cougarkitten",
        model = "HA_Cougar", tex = "HA_Cougar", size = { 0.95, 1.08 }, weight = { 55, 90 }, corpse = 2.0, spot = 24,
        voice = voices("HuntingCougarCall", "HuntingCougarHiss", "HuntingCougarPain", "HuntingCougarDeath", 120, 240),
        migration = { minAnimal = 1, maxAnimal = 1, maxMale = 0, babyChance = 30, speed = 0.07, trackSize = "large" },
        hsize = "large", xp = 90, wary = 1.5 }

canine{ id = "bobcat", male = "bobcatmale", female = "bobcatfemale", baby = "bobcatkitten",
        model = "HA_Bobcat", tex = "HA_Bobcat", size = { 0.52, 0.60 }, weight = { 7, 14 }, corpse = 1.0, spot = 20,
        voice = voices("HuntingCougarChirp", "HuntingCougarHiss", "HuntingCougarPain", "HuntingCougarDeath", 120, 240),
        migration = { minAnimal = 1, maxAnimal = 1, maxMale = 0, babyChance = 30, speed = 0.06, trackSize = "medium" },
        hsize = "medium", xp = 30, wary = 1.4 }

-- bears: the vanilla pig sounds with the Hunting mod's bear recordings for the voices
local function bearSounds(role, cub)
    local s = HuntingAnimals.baseSounds(role, "landrace")
    local v = cub and voices("HuntingBearCub", "HuntingBearCub", "HuntingBearCub", "HuntingBearDeath", 30, 60)
        or voices("HuntingBearVoice", "HuntingBearGrowl", "HuntingBearPain", "HuntingBearDeath", 60, 120)   -- growl: 3 clips; the huff is 1
    for k, x in pairs(v) do s[k] = x end
    s.attack = { name = "HuntingBearGrowl", slot = "voice", priority = 80 }
    return s
end

local function bear(t)
    HuntingAnimals.species{
        id = t.id, breed = t.id,
        base = { male = "boar", female = "sow", baby = "piglet" }, baseBreed = "landrace", baseGroup = "pig",
        wildGroup = "deer",
        set = { wild = true, canBeDomesticated = false, spottingDist = 16, sitRandomly = true,   -- on "pig" (HA_Core)
                collisionSize = 0.38, eatGrass = false },
        types = {
            male = { id = t.male, model = t.model, minSize = t.size[1], maxSize = t.size[2],
                     minWeight = t.weight[1], maxWeight = t.weight[2], corpseSize = t.corpse, animalSize = 0.45 },
            female = { id = t.female, model = t.model, minSize = t.size[1] * 0.86, maxSize = t.size[2] * 0.86,
                       minWeight = t.weight[1] * 0.6, maxWeight = t.weight[2] * 0.6, corpseSize = t.corpse * 0.8,
                       animalSize = 0.4 },
            baby = { id = t.baby, model = t.model, minSize = t.size[1] * 0.5, maxSize = t.size[1] * 0.84,
                     minWeight = 2, maxWeight = t.weight[1] * 0.4, collisionSize = 0.24 },
        },
        textures = { male = t.texm or t.tex, female = t.tex, baby = t.texm or t.tex },
        sounds = { male = bearSounds("boar"), female = bearSounds("sow"), baby = bearSounds("piglet", true) },
        migration = t.migration,
        hunting = {
            male = { size = "huge", xp = t.xp, wary = t.wary, kind = "predator", smells = true },
            female = { size = "huge", xp = math.floor(t.xp * 0.9), wary = t.wary, kind = "predator", smells = true },
            baby = { size = "medium", xp = math.floor(t.xp / 4), wary = t.wary, kind = "predator", smells = true },
        },
    }
end

-- black bears: black, or cinnamon brown (one picked per sow)
bear{ id = "blackbear", male = "blackbearboar", female = "blackbearsow", baby = "blackbearcub", model = "HA_BlackBear",
      texm = "HA_BlackBear", tex = "HA_BlackBear,HA_BlackBear,HA_BlackBearCinnamon",
      size = { 1.0, 1.15 }, weight = { 90, 250 }, corpse = 3.0,
      migration = { minAnimal = 1, maxAnimal = 1, maxMale = 0, babyChance = 50, speed = 0.06, trackSize = "large" },
      xp = 85, wary = 0.8 }

bear{ id = "grizzly", male = "grizzlyboar", female = "grizzlysow", baby = "grizzlycub", model = "HA_Grizzly",
      tex = "HA_Grizzly", size = { 1.2, 1.4 }, weight = { 180, 360 }, corpse = 4.0,
      migration = { minAnimal = 1, maxAnimal = 1, maxMale = 0, babyChance = 50, speed = 0.06, trackSize = "large" },
      xp = 140, wary = 0.7 }

-- the alligator: the rat's set of clips (walk, run, idle, eat, death), slowed; silent but for a hiss
HuntingAnimals.species{
    id = "alligator", breed = "alligator",
    base = { male = "rat", female = "ratfemale", baby = "ratbaby" }, baseBreed = "grey", baseGroup = "rat",
    wildGroup = "deer", tracks = false,
    -- on a butcher hook like the game's pigs (the rat never goes on one); shown at size 2.8 there (about
    -- 1.2 m: the vanilla 0.6 would make a rat-sized gator, the full 4.5 would reach the ground). The hanging
    -- pose is made from the pig's by rigs.py (make_onhook_clip); the onhook state is the "ram" set's.
    hook = { like = "sow", size = 2.8 },
    -- collisionSize is multiplied by the size (4 to 5 here): 0.09 makes the alligator about 0.4 wide
    -- anim set: the rig's, "ram" (HA_Core)
    set = { wild = true, canBeDomesticated = false, spottingDist = 14, collisionSize = 0.09, eatGrass = false,
            animalSize = 0.6, minBlood = 1500, maxBlood = 4000, wildFleeTimeUntilDeadTimer = 600 },
    types = {
        male = { id = "alligatorbull", model = "HA_Alligator", minSize = 4.2, maxSize = 5.2, minWeight = 200, maxWeight = 450,
                 corpseSize = 4.0 },
        female = { id = "alligatorcow", model = "HA_Alligator", minSize = 3.4, maxSize = 4.0, minWeight = 70, maxWeight = 120,
                   corpseSize = 3.0 },
        baby = { id = "alligatorhatchling", model = "HA_Alligator", minSize = 0.6, maxSize = 2.0, minWeight = 1, maxWeight = 30,
                 corpseSize = 1.0 },
    },
    textures = { male = "HA_Alligator", female = "HA_Alligator", baby = "HA_Alligator" },
    sounds = {
        -- a gator is mostly silent: a hiss now and then, more often only when stressed
        male = voices("HuntingCougarHiss", "HuntingCougarHiss", "HuntingBearPain", "HuntingBearDeath", 120, 240, 40, 80),
        female = voices("HuntingCougarHiss", "HuntingCougarHiss", "HuntingBearPain", "HuntingBearDeath", 120, 240, 40, 80),
        baby = voices("HuntingCougarHiss", "HuntingCougarHiss", "HuntingBearCub", "HuntingBearCub", 120, 240, 40, 80),
    },
    migration = { minAnimal = 1, maxAnimal = 1, maxMale = 0, babyChance = 10, speed = 0.03, trackSize = "large" },
    hunting = {
        male = { size = "huge", xp = 110, wary = 0.5, kind = "predator" },
        female = { size = "huge", xp = 90, wary = 0.5, kind = "predator" },
        baby = { size = "small", xp = 10, wary = 0.8, kind = "predator" },
    },
}
