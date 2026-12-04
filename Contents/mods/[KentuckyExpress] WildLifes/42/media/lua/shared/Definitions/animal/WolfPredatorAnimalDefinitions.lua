require "WolfPredator/Config"

AnimalDefinitions = AnimalDefinitions or {}
AnimalDefinitions.stages = AnimalDefinitions.stages or {}
AnimalDefinitions.genome = AnimalDefinitions.genome or {}
AnimalDefinitions.breeds = AnimalDefinitions.breeds or {}
AnimalDefinitions.animals = AnimalDefinitions.animals or {}
AnimalAvatarDefinition = AnimalAvatarDefinition or {}

AnimalDefinitions.stages["WolfPredator"] = {
    stages = {
        ["wolfpup"] = { ageToGrow = 60, nextStage = "femalewolf", nextStageMale = "malewolf", minWeight = 18, maxWeight = 38 },
        ["femalewolf"] = { ageToGrow = 60, minWeight = 70, maxWeight = 115 },
        ["malewolf"] = { ageToGrow = 60, minWeight = 85, maxWeight = 140 },
    }
}

AnimalDefinitions.genome["WolfPredator"] = {
    genes = {
        ["maxSize"] = "maxSize",
        ["meatRatio"] = "meatRatio",
        ["maxWeight"] = "maxWeight",
        ["lifeExpectancy"] = "lifeExpectancy",
        ["resistance"] = "resistance",
        ["strength"] = "strength",
        ["hungerResistance"] = "hungerResistance",
        ["thirstResistance"] = "thirstResistance",
        ["aggressiveness"] = "aggressiveness",
        ["ageToGrow"] = "ageToGrow",
        ["stress"] = "stress",
        ["swiftness"] = "swiftness",
        ["endurance"] = "endurance",
    }
}

AnimalDefinitions.breeds["WolfPredator"] = {
    breeds = {
        ["grey"] = {
            name = "grey",
            texture = "WolfPredator_Grey",
            textureMale = "WolfPredator_Grey",
            textureBaby = "WolfPredator_Grey",
            rottenTexture = "Raccoon_Rotting",
            invIconMale = "WolfPredatorPaw",
            invIconFemale = "WolfPredatorPaw",
            invIconBaby = "WolfPredatorPaw",
            invIconMaleDead = "WolfPredatorPawDead",
            invIconFemaleDead = "WolfPredatorPawDead",
            invIconBabyDead = "WolfPredatorPawDead",
            -- The wolf keeps a vanilla skeletal remains stage (`noSkeleton = false`).
            -- Reuse the matching base-rig inventory icon instead of leaving it nil.
            invIconMaleSkel = "Item_Skeleton_Raccoon",
            invIconFemaleSkel = "Item_Skeleton_Raccoon",
            invIconBabySkel = "Item_Skeleton_Raccoon",
        }
    }
}

local predatorSounds = {
    death = { name = "WolfPredator_Death", slot = "voice", priority = 100 },
    fallover = { name = "AnimalFoleyRaccoonBodyfall" },
    idle = { name = "WolfPredator_Growl", intervalMin = 18, intervalMax = 40, slot = "voice" },
    pain = { name = "WolfPredator_Pain", slot = "voice", priority = 50 },
    -- Living wolves cannot be carried; these two entries cover the vanilla
    -- ground-corpse loop using the matching raccoon rig/foley family.
    pick_up_corpse = { name = "PickUpAnimalDeadRaccoon" },
    put_down_corpse = { name = "PutDownAnimalDeadRaccoon" },
    runloop = { name = "AnimalFootstepsRaccoonRun", slot = "runloop" },
    stressed = { name = "WolfPredator_Growl", intervalMin = 6, intervalMax = 14, slot = "voice" },
    walkBack = { name = "AnimalFootstepsRaccoonWalkBack" },
    walkFront = { name = "AnimalFootstepsRaccoonWalkFront" },
}

local function baseWolfDefinition(kind)
    local a = {}
    a.bodyModel = "WolfPredator_Body"
    a.bodyModelSkel = "Raccoon_Skeleton"
    a.bodyModelSkelNoHead = "Raccoon_Skeleton_NoHead"
    a.bodyModelHeadless = "WolfPredator_Body"
    a.textureSkeleton = "RaccoonSkeleton"
    a.textureSkeletonBloody = "RaccoonSkeleton_Butchered"
    a.textureSkinned = "WolfPredator_Grey"
    a.modelscript = "WolfPredator_Body"
    a.animset = "raccoon"
    a.breeds = copyTable(AnimalDefinitions.breeds["WolfPredator"].breeds)
    a.stages = AnimalDefinitions.stages["WolfPredator"].stages
    a.genes = AnimalDefinitions.genome["WolfPredator"].genes
    a.group = "WolfPredator"
    a.wild = false
    a.alwaysFleeHumans = false
    a.fleeHumansMod = 0
    a.fleeZombies = true
    -- Default must match PredatorAI.lua (fleeOnShout = true). This only seeds the
    -- engine-side alert flag at definition load; the live shout reaction is decided
    -- per-event in PredatorAI.applySandbox(), which re-reads the sandbox value.
    local fleeOnShout = true
    if WolfPredatorConfig and WolfPredatorConfig.bool then
        fleeOnShout = WolfPredatorConfig.bool("FleeOnShout", true)
    end
    a.canBeAlerted = fleeOnShout
    a.canBePicked = false
    a.canBeAttached = false
    a.canBeTransported = false
    a.canBeDomesticated = false
    a.canBePet = false
    a.canBeFeedByHand = false
    a.canClimbStairs = true
    a.canClimbFences = false
    a.collidable = true
    a.canThump = false
    a.attackBack = false
    a.attackIfStressed = false
    a.knockdownAttack = false
    a.canBeKilledWithoutWeapon = false
    a.addTrackingXp = false
    a.sitRandomly = false
    a.idleTypeNbr = 2
    a.idleEmoteChance = 0
    a.wanderMul = 1500
    a.spottingDist = 28
    -- Use the vanilla IsoAnimal damage multiplier, exactly like deer. The old
    -- 0.02 override discarded 98% of weapon/vehicle health loss and made guns
    -- appear unable to hurt wolves, especially under multiplayer latency.
    a.corpseSize = 3.2
    a.minBlood = 1800
    a.maxBlood = 5600
    -- The exported WolfPredator GLB has `neck`, not vanilla's `Bip01_Neck`.
    -- A missing rope bone leaves the on-hook avatar floating without an anchor.
    a.ropeBone = "neck"
    a.attackDist = 1.15
    -- Match vanilla deer adult collision radius. A 0.50 radius stopped the player
    -- before the corpse square, making ISGrabCorpseAction:canReachTo() fail.
    a.collisionSize = 0.32
    a.eatGrass = false
    a.dontAttackOtherMale = true
    a.sounds = predatorSounds
    -- Match B42.20.4 deer collision metadata: fawn 0.10/0.24,
    -- adults 0.30/0.32. Java vehicle collision still uses the same fixed
    -- 0.30 test radius and 1.0 impulse for every IsoAnimal.
    if kind == "pup" then
        a.animalSize = 0.10; a.minSize = 1.30; a.maxSize = 1.75; a.baseEncumbrance = 22; a.minWeight = 22; a.maxWeight = 45; a.corpseSize = 1.9; a.collisionSize = 0.24
    elseif kind == "female" then
        -- Dire v1 uses a preserved Arm_Dog root scale of 0.70. These are the
        -- in-engine genetic multipliers, not a second mesh transform.
        a.animalSize = 0.30; a.minSize = 1.43; a.maxSize = 1.63; a.baseEncumbrance = 52; a.minWeight = 85; a.maxWeight = 135; a.corpseSize = 3.8
        a.female = true; a.mate = "malewolf"; a.babyType = "wolfpup"; a.pregnantPeriod = 1; a.minAge = 60
    else
        -- Dire v1 retains its 0.70 uniform Arm_Dog root scale. Males remain
        -- modestly larger than females without the former giant multiplier.
        -- minSize/maxSize is a multiplier around 1.0 (vanilla deer: 0.85–1.2),
        -- NOT an absolute size. The mesh is 0.49 m tall at scale 1.0, so an adult
        -- male wolf (~0.70–0.80 m at the withers) needs ~1.4–1.6.
        a.animalSize = 0.30; a.minSize = 1.54; a.maxSize = 1.76; a.baseEncumbrance = 68; a.minWeight = 105; a.maxWeight = 165; a.corpseSize = 4.2
        -- This is now proportionate to a vanilla adult (the old 0.12 only existed
        -- to compensate for the rejected 3.05× giant body).
        a.collisionSize = 0.32
        a.male = true; a.mate = "femalewolf"; a.babyType = "wolfpup"; a.minAge = 60
    end
    for _, breed in pairs(a.breeds) do breed.sounds = predatorSounds end
    return a
end

AnimalDefinitions.animals["wolfpup"] = baseWolfDefinition("pup")
AnimalDefinitions.animals["femalewolf"] = baseWolfDefinition("female")
AnimalDefinitions.animals["malewolf"] = baseWolfDefinition("male")
-- B42 reads these definition fields to draw the projected ground shadow.
-- The wolf uses a larger footprint than the raccoon base rig.
AnimalDefinitions.animals["wolfpup"].shadoww = 0.2
AnimalDefinitions.animals["wolfpup"].shadowfm = 0.2
AnimalDefinitions.animals["wolfpup"].shadowbm = 0.2
AnimalDefinitions.animals["femalewolf"].shadoww = 0.4
AnimalDefinitions.animals["femalewolf"].shadowfm = 0.6
AnimalDefinitions.animals["femalewolf"].shadowbm = 0.6
AnimalDefinitions.animals["malewolf"].shadoww = 0.4
AnimalDefinitions.animals["malewolf"].shadowfm = 0.6
AnimalDefinitions.animals["malewolf"].shadowbm = 0.6

local avatar = {
    zoom = -8, xoffset = 0, yoffset = -1,
    avatarWidth = 180, avatarDir = IsoDirections.SE,
    trailerDir = IsoDirections.SW, trailerZoom = -18, trailerXoffset = 0, trailerYoffset = 0,
    -- Wolf corpses use the stable ground-butcher flow. Do not expose them to
    -- vanilla butcher hooks: hook avatars depend on rope/pose replication and
    -- have proved unreliable for this custom quadruped.
    hook = false, butcherHookZoom = -7, butcherHookXoffset = 0, butcherHookYoffset = 0,
    -- Runtime bracketing: Z=0.00 sinks the body below terrain, while Z=0.70
    -- lifts it into the crossbar. Keep vanilla X/Y/size and use the midpoint.
    animalPositionSize = 0.60, animalPositionX = 0.10, animalPositionY = 0.50, animalPositionZ = 0.35,
}
AnimalAvatarDefinition["malewolf"] = avatar
AnimalAvatarDefinition["femalewolf"] = avatar
AnimalAvatarDefinition["wolfpup"] = avatar

if WolfPredatorConfig and WolfPredatorConfig.bool and WolfPredatorConfig.bool("DebugLogs", false) then
    print("[WolfPredator] animal definitions loaded: grey wolves, hostile humans only, zombie avoidance enabled")
end
