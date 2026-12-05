--[[
    The game birds: six wild species on the vanilla chicken skeletons. The game has no flight, so they
    walk. The male of each is a copy of the cockerel (its mesh on the cockerel's skeleton, anim set
    "cockerel", which has the attack), the female a copy of the hen (anim set "hen"); the young is a copy
    of the chick with its own mesh on the hen's skeleton (a downy ball with a big head, wing stubs and a
    tuft for a tail), so it takes the hen's anim set and skeleton models (the chick skeleton has no tail
    bone or neck chain for these birds).

    Wild flocks copy the deer's migration group; no ground tracks (the game only draws deer and rabbit
    prints). Wild birds lay no eggs and use no hutch: those chicken fields are taken off after each
    species is added (a species table cannot carry a nil). Vanilla chicken voices, but for three idle calls
    from the Hunting mod's sounds: the Canada goose's honk, the mallard's quack and the ruffed grouse cock's
    drumming (the cock drums; the hen keeps the chicken voice).
]]

require "HuntingAnimals/HA_Core"
pcall(require, "HuntingAnimals/HA_Pelts")

local A = AnimalDefinitions

-- chicken farm fields a wild bird must not have (deer have none of them)
local FARM_FIELDS = { "eggsPerDay", "eggType", "fertilizedTimeMax", "timeToHatch", "hutches", "enterHutchTime",
                      "exitHutchTime" }

-- the chicken's sounds with the idle call replaced by one of the Hunting mod's events
local function idleCall(role, event, minI, maxI)
    local src = A.animals[role] and A.animals[role].breeds and A.animals[role].breeds["rhodeisland"]
    local s = HuntingAnimals.copy((src and src.sounds) or {})
    local old = s.idle or {}
    s.idle = { name = event, intervalMin = minI or old.intervalMin or 20, intervalMax = maxI or old.intervalMax or 30,
               slot = old.slot or "voice" }
    return s
end

local function honk(role) return idleCall(role, "HuntingGooseHonk") end

local function bird(t)
    local young = t.young
    local ok = HuntingAnimals.species{
        id = t.id, breed = t.breed, feather = (HuntingAnimals.FEATHER or {})[t.id],   -- its own feathers (HA_Pelts.lua)
        base = { male = "cockerel", female = "hen", baby = "chick" }, baseBreed = "rhodeisland",
        baseGroup = "chicken", wildGroup = "deer", tracks = false,
        set = { wild = true, canBeDomesticated = false, spottingDist = t.spot },
        types = {
            male = { id = t.male[1], model = t.male[2], minSize = t.male[3], maxSize = t.male[4],
                     minWeight = t.male[5], maxWeight = t.male[6] },
            female = { id = t.female[1], model = t.female[2], minSize = t.female[3], maxSize = t.female[4],
                       minWeight = t.female[5], maxWeight = t.female[6] },
            baby = { id = young[1], model = young[7] or t.female[2], minSize = young[2], maxSize = young[3],
                     minWeight = young[4], maxWeight = young[5], animset = "hen",
                     bodyModelSkel = "Chicken_Skeleton", bodyModelSkelNoHead = "Chicken_Skeleton_NoHead" },
        },
        textures = { male = t.male[7], female = t.female[7], baby = young[6] },
        sounds = t.sounds,
        migration = t.migration,
        hunting = {      -- kind: ducks and geese are "waterfowl" (Hunting's decoys draw them), the rest "bird"
            male = { size = t.size, xp = t.xp, wary = t.wary, kind = t.kind or "bird" },
            female = { size = t.size, xp = t.xp, wary = t.wary, kind = t.kind or "bird" },
            baby = { size = "small", xp = math.max(1, math.floor(t.xp / 3 + 0.5)), wary = t.wary, kind = t.kind or "bird" },
        },
    }
    if ok then
        local hen = A.animals["hen"]
        local sizes = { { t.male[1], t.male[3], t.male[4] }, { t.female[1], t.female[3], t.female[4] },
                        { young[1], young[2], young[3] } }
        for i, r in ipairs(sizes) do
            local d = A.animals[r[1]]
            if d then
                for _, k in ipairs(FARM_FIELDS) do d[k] = nil end
                -- every type draws a hen-sized mesh at its own size. The game multiplies the shadow and
                -- the collision radius by the animal's size itself (IsoAnimal: width = collisionSize *
                -- size), so the shadow is the hen's and the radius shrinks to grow only with the square
                -- root of the size (a goose about 0.37 wide, a quail 0.17); the corpse and the path
                -- length take the size here (the young were copied from the chick)
                local rel = (r[2] + r[3]) / 2
                local soft = math.sqrt(rel)
                d.shadoww, d.shadowfm, d.shadowbm = hen.shadoww, hen.shadowfm, hen.shadowbm
                d.corpseSize = hen.corpseSize * rel
                d.animalSize = hen.animalSize * rel
                d.collisionSize = hen.collisionSize / soft
                if i == 3 and AnimalAvatarDefinition["hen"] then
                    AnimalAvatarDefinition[r[1]] = HuntingAnimals.copy(AnimalAvatarDefinition["hen"])
                end
            end
        end
    end
end

-- male and female: { type id, model, minSize, maxSize, minWeight, maxWeight, texture }; young: { type id,
-- minSize, maxSize, minWeight, maxWeight, texture, model } (its own mesh, on the hen's skeleton)

-- Ring-necked pheasant: the cock coppery with a dark green head, red face and white collar, his tail much
-- longer than his body; the hen mottled buff with a shorter pointed tail.
bird{
    id = "pheasant", breed = "ringnecked", spot = 18, size = "small", xp = 12, wary = 1.4,
    male = { "pheasantcock", "HA_PheasantCock", 1.0, 1.1, 1.0, 1.5, "HA_PheasantCock" },
    female = { "pheasanthen", "HA_PheasantHen", 0.85, 0.95, 0.8, 1.2, "HA_PheasantHen" },
    young = { "pheasantchick", 0.45, 0.6, 0.15, 0.5, "HA_PheasantChick", "HA_PheasantChick" },
    migration = { minAnimal = 1, maxAnimal = 3, maxMale = 1, babyChance = 30, speed = 0.05, trackSize = "small" },
}

-- Ruffed grouse: plump, mottled grey-brown, a small crest, black neck ruffs and a barred fan tail with a
-- dark band near the tip; the sexes alike.
bird{
    id = "ruffedgrouse", breed = "ruffed", spot = 14, size = "small", xp = 10, wary = 1.3,
    male = { "grousecock", "HA_GrouseCock", 0.9, 1.0, 0.55, 0.75, "HA_GrouseCock" },
    female = { "grousehen", "HA_GrouseHen", 0.85, 0.95, 0.45, 0.6, "HA_GrouseHen" },
    young = { "grousechick", 0.4, 0.55, 0.1, 0.3, "HA_GrouseChick", "HA_GrouseChick" },
    migration = { minAnimal = 1, maxAnimal = 2, maxMale = 1, babyChance = 35, speed = 0.04, trackSize = "small" },
    sounds = { male = idleCall("cockerel", "HuntingGrouseDrum", 60, 120) },
}

-- Northern bobwhite: small, round and short tailed; the cock's white throat and eye stripe set in black,
-- the hen's buff. They go about in coveys.
bird{
    id = "bobwhite", breed = "northernbobwhite", spot = 12, size = "small", xp = 6, wary = 1.4,
    male = { "quailcock", "HA_QuailCock", 0.48, 0.54, 0.15, 0.2, "HA_QuailCock" },
    female = { "quailhen", "HA_QuailHen", 0.46, 0.52, 0.14, 0.19, "HA_QuailHen" },
    young = { "quailchick", 0.25, 0.35, 0.03, 0.1, "HA_QuailChick", "HA_QuailChick" },
    migration = { minAnimal = 4, maxAnimal = 9, maxMale = 3, babyChance = 30, speed = 0.05, trackSize = "small" },
}

-- Mourning dove: slim with a small head and a long pointed tail, soft grey-buff with black wing spots;
-- the cock a little pinker on the breast.
bird{
    id = "mourningdove", breed = "mourning", spot = 16, size = "small", xp = 5, wary = 1.5,
    male = { "dovecock", "HA_DoveCock", 0.6, 0.66, 0.11, 0.16, "HA_DoveCock" },
    female = { "dovehen", "HA_DoveHen", 0.58, 0.64, 0.1, 0.15, "HA_DoveHen" },
    young = { "dovesquab", 0.4, 0.52, 0.05, 0.1, "HA_DoveSquab", "HA_DoveSquab" },
    migration = { minAnimal = 2, maxAnimal = 6, maxMale = 2, babyChance = 25, speed = 0.05, trackSize = "small" },
}

-- Mallard: the drake with a glossy green head, white collar, chestnut breast, grey body and black curled
-- tail feathers; the hen mottled brown with an orange and brown bill. Flat bills, level bodies, webbed feet.
bird{
    id = "mallard", breed = "mallardwild", spot = 18, size = "small", xp = 10, wary = 1.3, kind = "waterfowl",
    male = { "mallarddrake", "HA_MallardDrake", 0.95, 1.05, 1.0, 1.4, "HA_MallardDrake" },
    female = { "mallardhen", "HA_MallardHen", 0.88, 0.98, 0.9, 1.2, "HA_MallardHen" },
    young = { "mallardduckling", 0.4, 0.55, 0.1, 0.5, "HA_MallardDuckling", "HA_MallardDuckling" },
    migration = { minAnimal = 2, maxAnimal = 6, maxMale = 2, babyChance = 30, speed = 0.05, trackSize = "small" },
    sounds = { male = idleCall("cockerel", "HuntingDuckQuack"), female = idleCall("hen", "HuntingDuckQuack") },
}

-- Canada goose: big, a long black neck and head with a white chinstrap, brown-grey body, pale breast,
-- black tail over white; the sexes alike. Honks.
bird{
    id = "canadagoose", breed = "canada", spot = 22, size = "medium", xp = 16, wary = 1.2, kind = "waterfowl",
    male = { "goosegander", "HA_GooseGander", 2.25, 2.45, 3.5, 6.5, "HA_GooseGander" },
    female = { "goosegoose", "HA_GooseGoose", 2.1, 2.3, 3.0, 5.5, "HA_GooseGoose" },
    young = { "goosegosling", 0.9, 1.3, 0.3, 2.0, "HA_GooseGosling", "HA_GooseGosling" },
    sounds = { male = honk("cockerel"), female = honk("hen") },
    migration = { minAnimal = 3, maxAnimal = 8, maxMale = 3, babyChance = 30, speed = 0.05, trackSize = "medium" },
}
