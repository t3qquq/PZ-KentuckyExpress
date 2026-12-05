require "Definitions/animal/AnimalAvatarDefinition"
require "Definitions/animal/AnimalPartsDefinitions"

-- Independent bear prototype built on Build 42's vanilla boar rig and FSM.
AnimalDefinitions = AnimalDefinitions or {}
AnimalDefinitions.stages = AnimalDefinitions.stages or {}
AnimalDefinitions.breeds = AnimalDefinitions.breeds or {}
AnimalDefinitions.genome = AnimalDefinitions.genome or {}
AnimalDefinitions.animals = AnimalDefinitions.animals or {}

-- Diagnostic: keep BearMod's AI, damage, and manual translation while using
-- Companion Dogs' proven render skeleton and raccoon FSM. Toggle false to
-- restore the authored bear without changing any gameplay code.
local DOG_RENDER_DIAGNOSTIC = false

AnimalDefinitions.stages["bear"] = { stages = {
    bearcub = { ageToGrow = 12 * 30, nextStage = "bearfemale", nextStageMale = "bearmale" },
    bearmale = { ageToGrow = 12 * 30 },
    bearfemale = { ageToGrow = 12 * 30 },
} }

AnimalDefinitions.breeds["bear"] = { breeds = {
    brown = {
        name = "brown",
        texture = "Bear_Realistic_1",
        textureMale = "Bear_Realistic_1",
        rottenTexture = "PigBoar_Rotting",
        invIconMale = "Item_PigBlack_Piglet",
        invIconFemale = "Item_PigBlack_Piglet",
        invIconBaby = "Item_PigBlack_Piglet",
        invIconMaleDead = "Item_PigBlack_Piglet_Dead",
        invIconFemaleDead = "Item_PigBlack_Dead",
        invIconBabyDead = "Item_PigBlack_Dead",
        invIconMaleSkel = "Item_Skeleton_Pig",
        invIconFemaleSkel = "Item_Skeleton_Pig",
        invIconBabySkel = "Item_Skeleton_Pig_Piglet",
    },
} }

AnimalDefinitions.genome["bear"] = { genes = {
    maxSize = "maxSize", meatRatio = "meatRatio", maxWeight = "maxWeight",
    resistance = "resistance",
    strength = "strength", aggressiveness = "aggressiveness", ageToGrow = "ageToGrow",
} }

-- [KentuckyExpress] Reuse the vanilla bull footsteps (FMOD events from
-- sounds_animal_bull.txt), exactly like CowDefinitions' bull_sounds. The bear
-- Walk/Run AnimNodes emit PlayBreedSound (walkFront, walkBack, run), which
-- the engine routes through AnimalFootstepManager, so no mod-local sound
-- asset or Lua cadence timer is involved.
local bear_sounds = {
    walkFront = { name = "AnimalFootstepsBullWalkFront" },
    walkBack = { name = "AnimalFootstepsBullWalkBack" },
    run = { name = "AnimalFootstepsBullRun" },
}

AnimalDefinitions.breeds["bear"].breeds["brown"].sounds = bear_sounds

local function applyBear(a)
    -- Realistic CC-BY bear using its own 37-bone skeleton and embedded clips.
    -- The bear ActionGroup keeps the proven vanilla animal transitions while
    -- its AnimSet maps each state to animation names stored in the bear GLB.
    if DOG_RENDER_DIAGNOSTIC then
        -- Bear body mesh reskinned to Companion Dogs' proven 55-bone rig.
        a.bodyModel = "Bear_DogRig"
        a.bodyModelSkel = "Raccoon_Skeleton"
        a.textureSkeleton = "RaccoonSkeleton"
        a.textureSkeletonBloody = "RaccoonSkeleton_Butchered"
        a.bodyModelSkelNoHead = "Raccoon_Skeleton_NoHead"
        a.modelscript = "Bear_DogRig"
        a.animset = "raccoon"
        a.group = "dog"
    else
        -- Dedicated bear-proportioned rig using PZ's proven 55-bone animal
        -- Native 37-bone bear rig packaged as separate PZ animationsMesh files.
        -- This preserves the authored weights and motion without dog-rig retargeting.
        a.bodyModel = "Bear37"
        -- Ground butchering keeps the native Bear37 corpse/pose contract and
        -- swaps only to the dedicated visible bear-bone mesh.
        a.bodyModelSkel = "Bear37_Skeleton"
        a.textureSkeleton = "Bear37_Skeleton"
        a.textureSkeletonBloody = "Bear37_Skeleton_Butchered"
        a.bodyModelSkelNoHead = "Bear37_Skeleton_NoHead"
        a.bodyModelHeadless = "FarmPig_BoarHeadless"
        a.textureSkinned = "FarmPig_Skinned"
        a.modelscript = "Bear37"
        -- B42 ActionGroup loads from base-game media, not mod media. In MP use
        -- a real native group; namespaced, bear-only pig AnimNodes retain Bear37.
        -- This is NOT a skeleton/model or Lua movement-controller conversion.
        a.animset = (isClient() or isServer()) and "pig" or "bear"
        a.group = "bear"
    end
    -- Engine-side wild animals run fleeFromChr() before Lua-driven behavior.
    -- The bear remains semantically wild in BearMod, but uses the non-wild
    -- engine flag so the custom predator controller owns movement.
    a.wild = false
    a.alwaysFleeHumans = false
    a.fleeHumansMod = 0
    a.fleeZombies = false
    a.attackBack = true
    a.attackIfStressed = true
    a.knockdownAttack = true
    a.canDoLaceration = true
    -- pathToCharacter() stops this large quadruped farther away than a normal
    -- pig.  BaseAnimalBehavior.fightAnimal() discards fightingOpponent when
    -- the completed path is still outside attackDist, producing the visible
    -- approach/turn-away loop.  Four tiles lets the native attack state take
    -- over; AnimalAttackState still performs its own range/LOS validation at
    -- AttackConnect.
    a.attackDist = 4
    a.attackTimer = 2000
    a.baseDmg = 0.30
    a.healthLossMultiplier = 0.001
    a.canBeDomesticated = true
    a.canBePet = false
    a.canBePicked = false
    a.canClimbStairs = false
    a.canClimbFences = false
    -- IsoAnimal scales these engine-rendered ground-shadow dimensions by the
    -- current animal size.  These normalized values give an adult bear a
    -- cow-sized footprint while allowing the cub's shadow to scale down.
    a.shadoww = 0.42
    a.shadowfm = 1.25
    a.shadowbm = 0.90
    -- Restore the normal animal collision while phase 1 isolates animation
    -- switching. Collision-off did not affect the rump-side disappearance.
    a.collidable = true
    a.collisionSize = 0.75
    a.idleTypeNbr = 2
    a.idleEmoteChance = 300
    a.turnDelta = 0.65
    a.addTrackingXp = true
    a.corpseSize = 2
    a.canBeKilledWithoutWeapon = false
    a.eatTypeTrough = "Vegetables,Fruits,Meat,AnimalFeed"
    a.thirstHungerTrigger = 0.25
    a.distToEat = 1
    a.wanderMul = 900
    a.hungerMultiplier = 0.010
    a.thirstMultiplier = 0.018
    a.hungerBoost = 25
    a.thirstBoost = 25
    a.baseEncumbrance = 50
    a.minEnclosureSize = 100
    a.breeds = AnimalDefinitions.breeds["bear"].breeds
    a.stages = AnimalDefinitions.stages["bear"].stages
    a.genes = AnimalDefinitions.genome["bear"].genes
end

local male = {}
applyBear(male)
male.male = true
male.babyType = "bearcub"
male.minSize, male.maxSize = 2.35, 2.80
male.minWeight, male.maxWeight = 180, 350
-- Blood is measured in centilitres by Build 42's butcher hook (100 = 1 L).
-- Adult values roughly follow a 7% blood-to-body-mass ratio while staying
-- within the vanilla cow/deer gameplay range.
male.minBlood, male.maxBlood = 1500, 3000
male.minAge, male.maxAgeGeriatric = 12 * 30, 25 * 30
AnimalDefinitions.animals["bearmale"] = male

local female = {}
applyBear(female)
female.female = true
female.babyType = "bearcub"
female.minSize, female.maxSize = 2.05, 2.40
female.minWeight, female.maxWeight = 120, 240
female.minBlood, female.maxBlood = 1000, 2200
female.minAge, female.maxAgeGeriatric = 12 * 30, 25 * 30
AnimalDefinitions.animals["bearfemale"] = female

local cub = {}
applyBear(cub)
-- Cub size scaling is applied by the animal definition to the same native rig.
cub.bodyModelSkel = "Bear37_Skeleton"
cub.bodyModelSkelNoHead = "Bear37_Skeleton_NoHead"
cub.minSize, cub.maxSize = 0.45, 0.60
cub.minWeight, cub.maxWeight = 8, 35
cub.minBlood, cub.maxBlood = 150, 500
cub.needMom = false
cub.eatFromMother = false
AnimalDefinitions.animals["bearcub"] = cub

AnimalAvatarDefinition = AnimalAvatarDefinition or {}
for _, animalType in ipairs({ "bearmale", "bearfemale", "bearcub" }) do
    AnimalAvatarDefinition[animalType] = {
        zoom = 7, xoffset = 0, yoffset = -0.2, avatarWidth = 240,
        avatarDir = IsoDirections.SE, trailerDir = IsoDirections.SW,
        trailerZoom = 7, trailerXoffset = 0, trailerYoffset = -0.2,
        -- Enable the native butcher-hook pipeline. Bear37 already has an
        -- on-hook AnimNode, so the hook can reconstruct the corpse as an
        -- IsoAnimal without any custom timed action or network command.
        hook = true,
        butcherHookZoom = -4,
        butcherHookXoffset = 0,
        butcherHookYoffset = 0.55,
        -- Corpse animalSize is normalized to 1 by Build 42, so restoring
        -- originalSize cannot recover BearMod's visible adult scale.  These
        -- hook sizes preserve the adult/cub relationship while fitting below
        -- the vanilla hook without sending the paws through the ground.
        animalPositionSize = animalType == "bearcub" and 0.55
            or (animalType == "bearfemale" and 1.35 or 1.50),
        -- Bear37's authored origin projects opposite to the vanilla carcass
        -- rigs. Offset on the ground plane toward the visible hook axis.
        -- Only Z varies by life stage to fit the longer hanging body.
        animalPositionX = 0.39,
        animalPositionY = 0.21,
        animalPositionZ = animalType == "bearcub" and 0.70
            or (animalType == "bearfemale" and 0.60 or 0.55),
    }
end

-- The butcher system looks up a carcass by AnimalType .. AnimalBreed.
-- Bear model scale is 2-3x vanilla animals, so the base counts are lower than
-- deer/cow definitions; the native size, meat-ratio and Butchering skill
-- multipliers still produce an adult-sized yield without runaway item counts.
AnimalPartsDefinitions = AnimalPartsDefinitions or {}
AnimalPartsDefinitions.animals = AnimalPartsDefinitions.animals or {}

local adultBearParts = {
    { item = "BearMod.BearMeat", minNb = 2, maxNb = 4 },
    { item = "Base.AnimalSinew", minNb = 1, maxNb = 2 },
}

local adultBearBones = {
    { item = "Base.AnimalBone", minNb = 1, maxNb = 2 },
    { item = "Base.LargeAnimalBone", minNb = 1, maxNb = 2 },
}

local cubBearParts = {
    { item = "BearMod.BearMeat", minNb = 1, maxNb = 2 },
    { item = "Base.AnimalSinew", minNb = 1, maxNb = 2 },
}

local cubBearBones = {
    { item = "Base.SmallAnimalBone", minNb = 2, maxNb = 5 },
    { item = "Base.AnimalBone", minNb = 1, maxNb = 2 },
}

-- Register bear meat with Build 42's native cut-quality pipeline. The total
-- yield is still calculated by ButcheringUtil from the carcass size, meat
-- ratio, ground/hook multiplier, corpse age and the player's Butchering level.
-- This table only divides that resulting yield into Prime/Average/Poor cuts,
-- using the exact same chances and nutrition multipliers as vanilla venison.
AnimalPartsDefinitions.meat = AnimalPartsDefinitions.meat or {}
AnimalPartsDefinitions.meat["BearMod.BearMeat"] = {
    variants = {
        {
            item = "BearMod.BearMeat", baseChance = 20, hungerBoost = 3,
            baseName = "IGUI_BearMod_AnimalMeat_Bear",
            extraName = "IGUI_AnimalMeat_PrimeCut",
        },
        {
            item = "BearMod.BearMeat", baseChance = 50, hungerBoost = 2,
            baseName = "IGUI_BearMod_AnimalMeat_Bear",
            extraName = "IGUI_AnimalMeat_MediumCut",
        },
        {
            item = "BearMod.BearMeat", hungerBoost = 1,
            baseName = "IGUI_BearMod_AnimalMeat_Bear",
            extraName = "IGUI_AnimalMeat_PoorCut",
        },
    },
}

local function registerBearButchering(animalType, parts, bones, leather, xpPerItem)
    local key = animalType .. "brown"
    local def = AnimalPartsDefinitions.animals[key] or {}
    def.parts = parts
    def.bones = bones
    def.leather = leather
    def.xpPerItem = xpPerItem
    AnimalPartsDefinitions.animals[key] = def
end

registerBearButchering("bearmale", adultBearParts, adultBearBones,
    "BearMod.BearHide_Full", 25)
registerBearButchering("bearfemale", adultBearParts, adultBearBones,
    "BearMod.BearHide_Full", 25)
registerBearButchering("bearcub", cubBearParts, cubBearBones,
    "BearMod.BearHide_Small", 15)
