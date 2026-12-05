--[[
    Hunting Animals: what each species gives when butchered.

    HA_Core copies the base vanilla animal's entry (a wolf starts with the doe's venison and head). This
    file replaces every one of our entries, AnimalPartsDefinitions.animals[typeId .. breed], with a new
    table (the copies share their parts and bones tables with vanilla, so nothing is changed in place).

    How the game uses an entry (ButcheringUtil.lua):
      parts      given on "remove meat" (hook) or "butcher" (ground). A part is { item, minNb, maxNb }:
                 count = ZombRand(min * f, max * f * skill) with f = 2.8 * size on the hook or for an
                 animal that cannot go on a hook, 0.6 * size on the ground; each food item's hunger and
                 nutrition are also multiplied by the size. On the hook the size is the hook display
                 size, min(animalPositionSize, size) (0.6 for every vanilla hook animal; 2.8 for the
                 alligator), so for hookable types the base counts carry the whole difference.
                 A part with nb gives exactly nb items (no size, no skill).
      bones      given when the skeleton is picked (2.8 * size); unreachable when noSkeleton is set (the
                 corpse is removed), so those species get theirs in parts.
      leather    the species' own pelt for adults (HuntingAnimals.PELT, from tools/gen_pelts.py), else the
                 vanilla hide that fits; from the hook, or from the ground for an animal that cannot be
                 hooked. nil gives none.
      head       a vanilla head where one fits. nil is safe (vanilla rats have none); on the hook the
                 "head" step then gives the skull, or nothing. Headless species get the brain in their
                 parts instead, so their hide can still be brain-tanned.
      skull      from the skeleton (or from the hook's head step when head is nil); the species' own skull
                 (HuntingAnimals.SKULL) when the game has no head for it.
      xpPerItem  Butchering XP per item and per hook step.
      feather, noSkeleton are kept from the base entry (feather gates the feather count; the feather item
      itself is the breed's featherItem, the species' own feather from HuntingAnimals.FEATHER, set in
      HA_Core).

    Meat counts are worked out here from each type's real boneless meat (kg), its size and whether it can
    go on a hook, so they follow any later change of sizes in the species files:
      deer-equivalents D = (kg / 30) ^ K_SMALL below a whitetail (30 kg), (kg / 30) ^ K_BIG above.
      One D is a vanilla whitetail on the hook (Venison 10-19). K_SMALL bridges to the vanilla small game
      (a 3 kg-meat raccoon is about 0.28 D in vanilla); K_BIG = 1 is strictly linear, 0.75 keeps a bull
      moose at about 4 deer instead of 7 (and a bison bull at about 5, not 8: item counts).
    The jackrabbit and the birds have fixed counts against the vanilla rabbit, chicken and turkey.
]]

require "HuntingAnimals/HA_Core"
for _, f in ipairs({ "HA_DeerFamily", "HA_WestDeerFamily", "HA_SheepFamily", "HA_CowFamily", "HA_PigFamily",
                     "HA_Javelina", "HA_Predators", "HA_SmallGame", "HA_BirdFamily", "HA_GameBirds" }) do
    local ok, err = pcall(require, "HuntingAnimals/" .. f)
    if not ok then print("[HuntingAnimals] parts: could not load " .. f .. ": " .. tostring(err)) end
end

HuntingAnimals = HuntingAnimals or {}
HuntingAnimals.partsFailed = {}

local function log(msg) print("[HuntingAnimals] " .. tostring(msg)) end

local K_SMALL, K_BIG = 0.55, 0.75
local DEER_KG = 30
-- base count of a 1-D animal for a 1-hunger item at size 1: Venison 14.5 * 80 * 0.6^2 (vanilla deer)
local DEER_BASE = 14.5 * 80 * 0.36

-- base hunger of each meat item (the item scripts' HungerChange)
local HUNGER = {
    ["Base.Venison"] = 80, ["Base.Beef"] = 80, ["Base.Steak"] = 40, ["Base.Pork"] = 60, ["Base.PorkChop"] = 30,
    ["Base.MuttonChop"] = 30, ["Base.Smallanimalmeat"] = 15,
    ["Base.HA_CarnivoreMeat"] = 70, ["Base.HA_BearMeat"] = 60, ["Base.HA_GatorMeat"] = 10,
}

-- bone sets (count * 2.8 * size when the skeleton is picked); { item, nb = n } is a fixed count
local BONES = {
    deer = { { "Base.AnimalBone", 5, 8 }, { "Base.LargeAnimalBone", 3, 5 } },
    fawn = { { "Base.SmallAnimalBone", 5, 10 }, { "Base.AnimalBone", 3, 5 } },
    canid = { { "Base.SmallAnimalBone", 2, 4 }, { "Base.AnimalBone", 3, 5 }, { "Base.LargeAnimalBone", 1, 2 } },
    smallpred = { { "Base.SmallAnimalBone", 3, 5 }, { "Base.AnimalBone", 1, 2 } },
    cattle = { { "Base.AnimalBone", 7, 10 }, { "Base.LargeAnimalBone", 3, 5 } },
    calf = { { "Base.AnimalBone", 4, 7 } },
    pig = { { "Base.SmallAnimalBone", 2, 4 }, { "Base.AnimalBone", 4, 7 }, { "Base.LargeAnimalBone", 1, 2 } },
    piglet = { { "Base.SmallAnimalBone", 4, 6 } },
    sheep = { { "Base.SmallAnimalBone", 2, 4 }, { "Base.AnimalBone", 3, 7 }, { "Base.LargeAnimalBone", 1, 2 } },
    lamb = { { "Base.SmallAnimalBone", 2, 4 }, { "Base.AnimalBone", 0, 1 } },   -- our lambs are size ~1.9
    rabbit = { { "Base.SmallAnimalBone", 4, 8 }, { "Base.AnimalBone", 0, 2 } },
    kit = { { "Base.SmallAnimalBone", 3, 6 } },
    tiny = { { "Base.SmallAnimalBone", 1, 2 } },
    one = { { "Base.SmallAnimalBone", nb = 1 } },
    bird = { { "Base.SmallAnimalBone", 4, 6 } },
    chick = { { "Base.SmallAnimalBone", 2, 4 } },
    gatorbull = { { "Base.AnimalBone", nb = 5 }, { "Base.LargeAnimalBone", nb = 2 }, { "Base.SmallAnimalBone", nb = 4 } },
    gatorcow = { { "Base.AnimalBone", nb = 3 }, { "Base.LargeAnimalBone", nb = 1 }, { "Base.SmallAnimalBone", nb = 3 } },
    hatchling = { { "Base.SmallAnimalBone", nb = 2 } },
}

local DEER_HIDE, FAWN_HIDE = "Base.DeerLeather_Full", "Base.FawnLeather_Full"
local LARGE, MEDIUM, SMALL = "Base.Leather_Crude_Large", "Base.Leather_Crude_Medium", "Base.Leather_Crude_Small"
local VENISON = { { "Base.Venison", 1 } }
local MUTTON = { { "Base.MuttonChop", 1 } }
local PORK = { { "Base.PorkChop", 1 / 3 }, { "Base.Pork", 2 / 3 } }     -- equal counts, as the vanilla pig
local CARNIVORE = { { "Base.HA_CarnivoreMeat", 1 } }
local RODENT = { { "Base.Smallanimalmeat", 1 } }

--[[ Per species (the id in HuntingAnimals.added): meat = { { item, share of the hunger } }, sinew = true
     for animals of 8 kg meat or more, bonesInParts for noSkeleton mammals; per role: kg (real boneless
     meat), leather, head, skull, bones (a BONES key), xp, extra = { { item, nb = n } }, or parts = a
     fixed list ({ item, min, max } or { item, nb = n }) instead of the worked-out meat. ]]
local SPECIES = {
    moose = { meat = VENISON, sinew = true,
        male = { kg = 200, leather = DEER_HIDE, skull = "Base.DeerStag_Skull", bones = "deer", xp = 15 },
        female = { kg = 150, leather = DEER_HIDE, skull = "Base.DeerDoe_Skull", bones = "deer", xp = 15 },
        baby = { kg = 45, leather = FAWN_HIDE, skull = "Base.DeerFawn_Skull", bones = "fawn", xp = 12 } },
    elk = { meat = VENISON, sinew = true,
        male = { kg = 115, leather = DEER_HIDE, head = "Base.Deer_Buck_Head", skull = "Base.DeerStag_Skull", bones = "deer", xp = 18 },
        female = { kg = 80, leather = DEER_HIDE, head = "Base.Deer_Doe_Head", skull = "Base.DeerDoe_Skull", bones = "deer", xp = 18 },
        baby = { kg = 30, leather = FAWN_HIDE, head = "Base.Deer_Fawn_Head", skull = "Base.DeerFawn_Skull", bones = "fawn", xp = 15 } },
    muledeer = { meat = VENISON, sinew = true,
        male = { kg = 38, leather = DEER_HIDE, head = "Base.Deer_Buck_Head", skull = "Base.DeerStag_Skull", bones = "deer", xp = 25 },
        female = { kg = 25, leather = DEER_HIDE, head = "Base.Deer_Doe_Head", skull = "Base.DeerDoe_Skull", bones = "deer", xp = 25 },
        baby = { kg = 8, leather = FAWN_HIDE, head = "Base.Deer_Fawn_Head", skull = "Base.DeerFawn_Skull", bones = "fawn", xp = 18 } },
    -- horns, not antlers: no stag head for the buck
    pronghorn = { meat = VENISON, sinew = true,
        male = { kg = 18, leather = DEER_HIDE, skull = "Base.DeerDoe_Skull", bones = "deer", xp = 20 },
        female = { kg = 14, leather = DEER_HIDE, head = "Base.Deer_Doe_Head", skull = "Base.DeerDoe_Skull", bones = "deer", xp = 20 },
        baby = { kg = 5, leather = FAWN_HIDE, head = "Base.Deer_Fawn_Head", skull = "Base.DeerFawn_Skull", bones = "fawn", xp = 12 } },
    bighorn = { meat = MUTTON, sinew = true,
        male = { kg = 35, leather = "Base.SheepLeather_Full", head = "Base.Sheep_Ram_Head_Black", skull = "Base.Ram_Skull", bones = "sheep", xp = 10 },
        female = { kg = 22, leather = "Base.SheepLeather_Full", head = "Base.Sheep_Ewe_Head_Black", skull = "Base.Sheep_Skull", bones = "sheep", xp = 10 },
        baby = { kg = 7, leather = "Base.LambLeather_Full", head = "Base.Sheep_Lamb_Head_Black", skull = "Base.Lamb_Skull", bones = "lamb", xp = 6 } },
    mountaingoat = { meat = MUTTON, sinew = true,
        male = { kg = 35, leather = MEDIUM, skull = "Base.Sheep_Skull", bones = "sheep", xp = 10 },
        female = { kg = 22, leather = MEDIUM, skull = "Base.Sheep_Skull", bones = "sheep", xp = 10 },
        baby = { kg = 7, leather = SMALL, skull = "Base.Lamb_Skull", bones = "lamb", xp = 6 } },
    bison = { meat = { { "Base.Steak", 1 / 3 }, { "Base.Beef", 2 / 3 } }, sinew = true,
        male = { kg = 250, leather = LARGE, head = "Base.Bull_Head_Angus", skull = "Base.Bull_Skull", bones = "cattle", xp = 15 },
        female = { kg = 160, leather = LARGE, head = "Base.Cow_Head_Angus", skull = "Base.Cow_Skull", bones = "cattle", xp = 15 },
        baby = { kg = 40, leather = MEDIUM, head = "Base.Calf_Head_Angus", skull = "Base.Calf_Skull", bones = "calf", xp = 12 } },

    graywolf = { meat = CARNIVORE, sinew = true,
        male = { kg = 18, leather = MEDIUM, bones = "canid", xp = 15, extra = { { "Base.HerbivoreTeeth", nb = 2 } } },
        female = { kg = 14, leather = MEDIUM, bones = "canid", xp = 15, extra = { { "Base.HerbivoreTeeth", nb = 2 } } },
        baby = { kg = 5, leather = SMALL, bones = "smallpred", xp = 6 } },
    coyote = { meat = CARNIVORE,
        male = { kg = 5.5, leather = SMALL, bones = "smallpred", xp = 10 },
        female = { kg = 4.5, leather = SMALL, bones = "smallpred", xp = 10 },
        baby = { kg = 1.5, leather = SMALL, bones = "smallpred", xp = 4 } },
    redfox = { meat = CARNIVORE,
        male = { kg = 2, leather = SMALL, bones = "smallpred", xp = 8 },
        female = { kg = 1.6, leather = SMALL, bones = "smallpred", xp = 8 },
        baby = { kg = 0.5, leather = SMALL, bones = "smallpred", xp = 3 } },
    cougar = { meat = CARNIVORE, sinew = true,
        male = { kg = 28, leather = MEDIUM, bones = "canid", xp = 15, extra = { { "Base.HerbivoreTeeth", nb = 2 } } },
        female = { kg = 22, leather = MEDIUM, bones = "canid", xp = 15, extra = { { "Base.HerbivoreTeeth", nb = 2 } } },
        baby = { kg = 6, leather = SMALL, bones = "smallpred", xp = 6 } },
    bobcat = { meat = CARNIVORE,
        male = { kg = 4, leather = SMALL, bones = "smallpred", xp = 8 },
        female = { kg = 3.2, leather = SMALL, bones = "smallpred", xp = 8 },
        baby = { kg = 1, leather = SMALL, bones = "smallpred", xp = 3 } },
    blackbear = { meat = { { "Base.HA_BearMeat", 1 } }, sinew = true,
        male = { kg = 65, leather = LARGE, bones = "deer", xp = 18,
                 extra = { { "Base.HA_BearFat", nb = 4 }, { "Base.HerbivoreTeeth", nb = 2 } } },
        female = { kg = 40, leather = LARGE, bones = "deer", xp = 18,
                   extra = { { "Base.HA_BearFat", nb = 3 }, { "Base.HerbivoreTeeth", nb = 2 } } },
        baby = { kg = 10, leather = SMALL, bones = "piglet", xp = 10, extra = { { "Base.HA_BearFat", nb = 1 } } } },
    grizzly = { meat = { { "Base.HA_BearMeat", 1 } }, sinew = true,
        male = { kg = 110, leather = LARGE, bones = "deer", xp = 18,
                 extra = { { "Base.HA_BearFat", nb = 6 }, { "Base.HerbivoreTeeth", nb = 2 } } },
        female = { kg = 65, leather = LARGE, bones = "deer", xp = 18,
                   extra = { { "Base.HA_BearFat", nb = 4 }, { "Base.HerbivoreTeeth", nb = 2 } } },
        baby = { kg = 20, leather = MEDIUM, bones = "piglet", xp = 10, extra = { { "Base.HA_BearFat", nb = 1 } } } },
    -- on the rat base: no hook, no skeleton, sizes 1 to 5 (the meat item's food values are small to match)
    alligator = { meat = { { "Base.HA_GatorMeat", 1 } }, sinew = true, bonesInParts = true,
        male = { kg = 40, leather = LARGE, bones = "gatorbull", xp = 25, extra = { { "Base.HerbivoreTeeth", nb = 4 } } },
        female = { kg = 15, leather = MEDIUM, bones = "gatorcow", xp = 20, extra = { { "Base.HerbivoreTeeth", nb = 3 } } },
        baby = { kg = 1, leather = SMALL, bones = "hatchling", xp = 5 } },
    feralhog = { meat = PORK, sinew = true,
        male = { kg = 45, leather = "Base.PigLeather_Black_Full", head = "Base.Pig_Boar_Head_Black", skull = "Base.Pig_Skull",
                 bones = "pig", xp = 15, extra = { { "Base.PigTusk", nb = 2 } } },
        female = { kg = 30, leather = "Base.PigLeather_Black_Full", head = "Base.Pig_Sow_Head_Black", skull = "Base.Pig_Skull",
                   bones = "pig", xp = 15 },
        baby = { kg = 8, leather = "Base.PigletLeather_Black_Full", head = "Base.Pig_Piglet_Head_Black", skull = "Base.Piglet_Skull",
                 bones = "piglet", xp = 8 } },
    javelina = { meat = PORK, sinew = true,
        male = { kg = 9, leather = SMALL, head = "Base.Pig_Boar_Head_Black", skull = "Base.Pig_Skull", bones = "pig", xp = 12,
                 extra = { { "Base.PigTusk", nb = 2 } } },
        female = { kg = 8, leather = SMALL, head = "Base.Pig_Sow_Head_Black", skull = "Base.Pig_Skull", bones = "pig", xp = 12,
                   extra = { { "Base.PigTusk", nb = 2 } } },
        baby = { kg = 2.5, leather = SMALL, head = "Base.Pig_Piglet_Head_Black", skull = "Base.Piglet_Skull", bones = "piglet", xp = 6 } },

    -- the vanilla rabbit's counts: the jackrabbit's size (1.55 against 1.1) already doubles them
    jackrabbit = {
        male = { parts = { { "Base.Rabbitmeat", 4, 7 } }, leather = "Base.RabbitLeather_Full", head = "Base.Rabbit_Head_CottonTail",
                 skull = "Base.Rabbit_Skull", bones = "rabbit", xp = 7 },
        female = { parts = { { "Base.Rabbitmeat", 4, 7 } }, leather = "Base.RabbitLeather_Full", head = "Base.Rabbit_Head_CottonTail",
                   skull = "Base.Rabbit_Skull", bones = "rabbit", xp = 7 },
        baby = { parts = { { "Base.Rabbitmeat", 2, 4 } }, leather = "Base.RabbitLeather_Full", head = "Base.Rabbit_Kitten_Head_CottonTail",
                 skull = "Base.Rabbit_KittenSkull", bones = "kit", xp = 3 } },
    graysquirrel = { meat = RODENT,
        male = { kg = 0.25, leather = SMALL, bones = "tiny", xp = 4 },
        female = { kg = 0.25, leather = SMALL, bones = "tiny", xp = 4 },
        baby = { kg = 0.08, leather = SMALL, bones = "tiny", xp = 2 } },
    opossum = { meat = RODENT, bonesInParts = true,
        male = { kg = 2.5, leather = SMALL, bones = "tiny", xp = 8 },
        female = { kg = 2, leather = SMALL, bones = "tiny", xp = 8 },
        baby = { kg = 0.5, leather = SMALL, bones = "tiny", xp = 3 } },
    groundhog = { meat = RODENT, bonesInParts = true,
        male = { kg = 2.3, leather = SMALL, bones = "tiny", xp = 8 },
        female = { kg = 2, leather = SMALL, bones = "tiny", xp = 8 },
        baby = { kg = 0.5, leather = SMALL, bones = "tiny", xp = 3 } },
    armadillo = { meat = RODENT, bonesInParts = true,
        male = { kg = 2.8, leather = SMALL, bones = "tiny", xp = 8 },
        female = { kg = 2.6, leather = SMALL, bones = "tiny", xp = 8 },
        baby = { kg = 0.5, leather = SMALL, bones = "tiny", xp = 3 } },
    porcupine = { meat = RODENT, bonesInParts = true,
        male = { kg = 5, leather = SMALL, bones = "tiny", xp = 8 },
        female = { kg = 4, leather = SMALL, bones = "tiny", xp = 8 },
        baby = { kg = 1, leather = SMALL, bones = "tiny", xp = 3 } },
    beaver = { meat = RODENT, sinew = true, bonesInParts = true,
        male = { kg = 12, leather = MEDIUM, bones = "tiny", xp = 10 },
        female = { kg = 11, leather = MEDIUM, bones = "tiny", xp = 10 },
        baby = { kg = 3, leather = SMALL, bones = "tiny", xp = 4 } },
    muskrat = { meat = RODENT, bonesInParts = true,
        male = { kg = 0.6, leather = SMALL, bones = "one", xp = 5 },
        female = { kg = 0.55, leather = SMALL, bones = "one", xp = 5 },
        baby = { kg = 0.1, leather = SMALL, bones = "one", xp = 2 } },

    -- birds: fixed counts against the vanilla chicken (Chicken (Whole), 160 hunger) and turkey
    wildturkey = { feather = "Base.TurkeyFeather",
        male = { parts = { { "Base.TurkeyWhole", nb = 1 } }, head = "Base.Turkey_Gobbler_Head", skull = "Base.Turkey_Skull", bones = "bird", xp = 7 },
        female = { parts = { { "Base.TurkeyWhole", nb = 1 } }, head = "Base.Turkey_Hen_Head", skull = "Base.Turkey_Skull", bones = "bird", xp = 7 },
        baby = { parts = { { "Base.TurkeyWhole", nb = 1 } }, head = "Base.Turkey_Poult_Head", skull = "Base.Turkey_PoultSkull", bones = "chick", xp = 3 } },
    pheasant = { feather = "Base.ChickenFeather",
        male = { parts = { { "Base.Smallbirdmeat", nb = 6 } }, bones = "bird", xp = 6 },
        female = { parts = { { "Base.Smallbirdmeat", nb = 5 } }, bones = "bird", xp = 6 },
        baby = { parts = { { "Base.Smallbirdmeat", nb = 1 } }, bones = "chick", xp = 2 } },
    ruffedgrouse = { feather = "Base.ChickenFeather",
        male = { parts = { { "Base.Smallbirdmeat", nb = 4 } }, bones = "bird", xp = 5 },
        female = { parts = { { "Base.Smallbirdmeat", nb = 3 } }, bones = "bird", xp = 5 },
        baby = { parts = { { "Base.Smallbirdmeat", nb = 1 } }, bones = "chick", xp = 2 } },
    bobwhite = { feather = "Base.ChickenFeather",
        male = { parts = { { "Base.Smallbirdmeat", nb = 2 } }, bones = "chick", xp = 3 },
        female = { parts = { { "Base.Smallbirdmeat", nb = 2 } }, bones = "chick", xp = 3 },
        baby = { parts = { { "Base.Smallbirdmeat", nb = 1 } }, bones = "chick", xp = 1 } },
    mourningdove = { feather = "Base.ChickenFeather",
        male = { parts = { { "Base.Smallbirdmeat", nb = 1 } }, bones = "chick", xp = 3 },
        female = { parts = { { "Base.Smallbirdmeat", nb = 1 } }, bones = "chick", xp = 3 },
        baby = { parts = { { "Base.Smallbirdmeat", nb = 1 } }, bones = "chick", xp = 1 } },
    mallard = { feather = "Base.ChickenFeather",
        male = { parts = { { "Base.HA_WaterfowlMeat", nb = 4 } }, bones = "bird", xp = 6 },
        female = { parts = { { "Base.HA_WaterfowlMeat", nb = 4 } }, bones = "bird", xp = 6 },
        baby = { parts = { { "Base.HA_WaterfowlMeat", nb = 1 } }, bones = "chick", xp = 2 } },
    canadagoose = { feather = "Base.ChickenFeather",
        male = { parts = { { "Base.HA_WaterfowlMeat", nb = 8 } }, bones = "bird", xp = 8 },
        female = { parts = { { "Base.HA_WaterfowlMeat", nb = 7 } }, bones = "bird", xp = 8 },
        baby = { parts = { { "Base.HA_WaterfowlMeat", nb = 2 } }, bones = "chick", xp = 3 } },
}

-- each species' own pelt for the grown ones (the young keep the generic hides, as the game's fawns, calves
-- and lambs have their own) and a skull for the predators, which have no head item: the butcher hook's head
-- step then gives the skull instead of nothing (tools/gen_pelts.py, HA_Pelts.lua)
pcall(require, "HuntingAnimals/HA_Pelts")
for sid, item in pairs(HuntingAnimals.PELT or {}) do
    local sp = SPECIES[sid]
    if sp then
        for _, role in ipairs({ "male", "female" }) do
            if sp[role] then sp[role].leather = item end
        end
    end
end
for sid, item in pairs(HuntingAnimals.FEATHER or {}) do
    if SPECIES[sid] then SPECIES[sid].feather = item end
end
for sid, item in pairs(HuntingAnimals.SKULL or {}) do
    local sp = SPECIES[sid]
    if sp then
        for _, role in ipairs({ "male", "female", "baby" }) do
            if sp[role] and not sp[role].head and not sp[role].skull then sp[role].skull = item end
        end
    end
end

local function deerEq(kg)
    local r = kg / DEER_KG
    if r <= 1 then return r ^ K_SMALL end
    return r ^ K_BIG
end

-- a part from a base count n (the middle of minNb..maxNb); below 1.5 the min..max steps are too coarse,
-- so a fixed count of what min..max would have given (2.8 * h each, skill about 4)
local function partFor(item, n, h)
    if n >= 1.5 then
        local lo = math.max(1, math.floor(0.7 * n + 0.5))
        local hi = math.max(lo + 1, math.floor(1.3 * n + 0.5))
        return { item = item, minNb = lo, maxNb = hi }
    end
    return { item = item, nb = math.max(1, math.floor(1.13 * 2.8 * h * n + 0.5)) }
end

local function fixedPart(d)
    if d.nb then return { item = d[1], nb = d.nb } end
    return { item = d[1], minNb = d[2], maxNb = d[3] }
end

local function boneSet(key)
    local out = {}
    for _, d in ipairs(BONES[key] or BONES.tiny) do out[#out + 1] = fixedPart(d) end
    return out
end

local function describe(p)
    if p.nb then return tostring(p.nb) end
    return p.minNb .. "-" .. p.maxNb
end

-- the effective size the meat counts and food values are multiplied by
local function effectiveSize(typeId)
    local d = AnimalDefinitions.animals[typeId]
    local s = ((d.minSize or 1) + (d.maxSize or 1)) / 2
    local av = AnimalAvatarDefinition and AnimalAvatarDefinition[typeId]
    if av and av.hook then return math.min(av.animalPositionSize or 0.6, s), true end
    return s, false
end

local function buildEntry(spec, r, typeId, old)
    local parts = {}
    if r.parts then
        for _, d in ipairs(r.parts) do parts[#parts + 1] = fixedPart(d) end
    else
        local h = effectiveSize(typeId)
        local D = deerEq(r.kg)
        for _, m in ipairs(spec.meat) do
            local hunger = HUNGER[m[1]] or error("no hunger value for " .. m[1])
            parts[#parts + 1] = partFor(m[1], m[2] * D * DEER_BASE / (hunger * h * h), h)
        end
        if spec.sinew and r.kg >= 8 then
            parts[#parts + 1] = partFor("Base.AnimalSinew", 5.5 * math.sqrt(D) * 0.6 / h, h)
        end
    end
    for _, d in ipairs(r.extra or {}) do parts[#parts + 1] = fixedPart(d) end
    -- no head: the brain comes with the meat (brain tan for the hide)
    if not r.head and r.leather then
        parts[#parts + 1] = { item = (r.kg and r.kg >= 5) and "Base.Animal_Brain" or "Base.Animal_Brain_Small", nb = 1 }
    end
    local bones = boneSet(r.bones)
    local noSkeleton = old and old.noSkeleton
    if noSkeleton and spec.bonesInParts then
        for _, b in ipairs(boneSet(r.bones)) do parts[#parts + 1] = b end
    end
    local e = {
        parts = parts,
        bones = bones,
        leather = r.leather,
        head = r.head,
        skull = r.skull,
        xpPerItem = r.xp or (old and old.xpPerItem) or 10,
    }
    if noSkeleton then e.noSkeleton = true end
    local feather = spec.feather or (old and old.feather)       -- our game birds' own feathers first
    if feather then e.feather = feather end
    return e
end

-- the first key of a table (the game's Lua, Kahlua, has no next())
local function firstKey(t)
    if type(t) ~= "table" then return nil end
    for k in pairs(t) do return k end
    return nil
end

local function breedOf(id, typeId)
    local b = AnimalDefinitions.breeds[id] and AnimalDefinitions.breeds[id].breeds
    local name = firstKey(b)
    if not name then
        local d = AnimalDefinitions.animals[typeId]
        name = d and firstKey(d.breeds)
    end
    return name
end

local function setSpecies(id, spec)
    local added = HuntingAnimals.added and HuntingAnimals.added[id]
    if not added then error("species not added") end
    local P = AnimalPartsDefinitions.animals
    local notes = {}
    for _, role in ipairs({ "male", "female", "baby" }) do
        local typeId, r = added[role], spec[role]
        if typeId and r then
            local breed = breedOf(id, typeId)
            if not breed then error("no breed for " .. typeId) end
            local key = typeId .. breed
            local e = buildEntry(spec, r, typeId, P[key])
            P[key] = e
            notes[#notes + 1] = typeId .. " " .. describe(e.parts[1])
        elseif typeId then
            log("parts: no " .. role .. " entry for " .. id .. " (" .. typeId .. "), kept the copied one")
        end
    end
    local first = (spec.meat and spec.meat[1][1]) or (spec.male and spec.male.parts and spec.male.parts[1][1]) or "?"
    log("parts " .. id .. " (" .. first .. "): " .. table.concat(notes, ", "))
end

-- prime, average and poor cuts for the new big-animal meats, as the vanilla meats have; only for items of
-- hookable types or small ones (the prime-cut chance grows with the size: a size-4.7 alligator would give
-- only prime cuts, so the alligator and waterfowl meats have none)
local function addCuts(item, name)
    AnimalPartsDefinitions.meat = AnimalPartsDefinitions.meat or {}
    AnimalPartsDefinitions.meat[item] = { variants = {
        { item = item, baseChance = 20, hungerBoost = 3, baseName = name, extraName = "IGUI_AnimalMeat_PrimeCut" },
        { item = item, baseChance = 50, hungerBoost = 2, baseName = name, extraName = "IGUI_AnimalMeat_MediumCut" },
        { item = item, hungerBoost = 1, baseName = name, extraName = "IGUI_AnimalMeat_PoorCut" },
    } }
end

if AnimalPartsDefinitions and AnimalPartsDefinitions.animals and AnimalDefinitions then
    addCuts("Base.HA_BearMeat", "IGUI_AnimalMeat_Bear")
    addCuts("Base.HA_CarnivoreMeat", "IGUI_AnimalMeat_Carnivore")
    local done, failed = 0, 0
    for id, spec in pairs(SPECIES) do
        if not HuntingStandaloneEnabled or HuntingStandaloneEnabled[id] then
        local ok, err = pcall(setSpecies, id, spec)
        if ok then
            done = done + 1
        else
            failed = failed + 1
            HuntingAnimals.partsFailed[id] = tostring(err)
            log("parts FAILED for " .. id .. ": " .. tostring(err))
        end
        end
    end
    log("parts: " .. done .. " species set, " .. failed .. " failed")
else
    log("parts: AnimalPartsDefinitions or AnimalDefinitions missing, no butchering parts set")
end
