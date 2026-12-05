require "UndeadWildlife_Core"

local function deepCopy(orig)
    if type(orig) ~= "table" then
        return orig
    end
    local copy = {}
    for k, v in pairs(orig) do
        copy[k] = deepCopy(v)
    end
    return copy
end

local HERD_DEFINITIONS = {
    { key = "infectedraccoon",          source = "raccoonboar", mesh = "Raccoon_Body",             texture = "Raccoon_UndeadWildlife",      damage = 0.15 },
    { key = "infectedcockerel",         source = "cockerel",    mesh = "Chicken_Cockrel",           texture = "ChickenBrown_UndeadWildlife", damage = 0.10, voiceVariants = { "", "V2" } },
    { key = "infectedchicken",          source = "hen",         mesh = "Chicken_Hen",               texture = "ChickenBrown_UndeadWildlife", damage = 0.10, voiceVariants = { "", "V2" } },
    { key = "infectedturkey",           source = "turkeyhen",   mesh = "Turkey",                    texture = "Turkey_UndeadWildlife",       damage = 0.15 },
    { key = "infectedrabbit",           source = "rabdoe",      mesh = "Rab_Body",                  texture = "Rabbit_UndeadWildlife",       damage = 0.10, voiceVariants = { "", "V2", "V3" } },
    { key = "infectedpiglet",           source = "piglet",      mesh = "FarmPig_PigletBody",        texture = "Pig_UndeadWildlife",    damage = 0.08, voiceVariants = { "", "V2" } },
    { key = "infectedfarmpig",          source = "sow",         mesh = "FarmPig_SowBody",           texture = "Pig_UndeadWildlife",    damage = 0.25, voiceVariants = { "", "V2" } },
    { key = "infecteddeerdoe",          source = "doe",         mesh = "DeerDoe",                   texture = "DeerStag_UndeadWildlife",     damage = 0.25 },
    { key = "infecteddeerstag",         source = "buck",        mesh = "DeerStag",                  texture = "DeerStag_UndeadWildlife",     damage = 0.28 },
    { key = "infectedcow",              source = "cow",         mesh = "CowBody",                   texture = "CowBlack_UndeadWildlife",     damage = 0.35, voiceVariants = { "", "V2", "V3" }, canKnockdown = true },
    { key = "infectedcowcalf",          source = "cowcalf",     mesh = "CowCalf_Body",              texture = "CowBlack_UndeadWildlife",     damage = 0.20, voiceVariants = { "", "V2", "V3" } },
    { key = "infectedbull",             source = "bull",        mesh = "Bull_Body",                 texture = "CowBlack_UndeadWildlife",     damage = 0.40, voiceVariants = { "", "V2", "V3" }, canKnockdown = true },
    { key = "infectedewe",              source = "ewe",         mesh = "Sheep_EweSheared",          texture = "Sheep_UndeadWildlife",        damage = 0.15, voiceVariants = { "", "V2", "V3" } },
    { key = "infectedram",              source = "ram",         mesh = "Sheep_RamSheared",          texture = "Sheep_UndeadWildlife",        damage = 0.18, voiceVariants = { "", "V2", "V3" } },
    { key = "infectedlamb",             source = "lamb",        mesh = "Sheep_Lamb",                texture = "Sheep_UndeadWildlife",        damage = 0.10, voiceVariants = { "", "V2", "V3" } },
    { key = "infectedrat",              source = "rat",         mesh = "Rat_Body",                  texture = "Rat_Rotting",           damage = 0.06, voiceVariants = { "", "V2" } },
    { key = "undeadraccoon",            source = "raccoonboar", mesh = "Raccoon_Skeleton",          texture = "RaccoonSkeleton_Butchered", damage = 0.15 },
    { key = "undeadcockerel",       source = "cockerel",  mesh = "Cockerel_Skeleton",        texture = "ChickenSkeleton_Butchered", damage = 0.10, voiceVariants = { "", "V2" } },
    { key = "undeadcockerelnohead", source = "cockerel",  mesh = "Cockerel_Skeleton_NoHead", texture = "ChickenSkeleton_Butchered", damage = 0.10, voiceVariants = { "", "V2" } },
    { key = "undeadchicken",        source = "hen",       mesh = "Chicken_Skeleton",         texture = "ChickenSkeleton_Butchered", damage = 0.10, voiceVariants = { "", "V2" } },
    { key = "undeadchickennohead",  source = "hen",       mesh = "Chicken_Skeleton_NoHead",  texture = "ChickenSkeleton_Butchered", damage = 0.10, voiceVariants = { "", "V2" } },
    { key = "undeadturkey",         source = "turkeyhen", mesh = "Turkey_Skeleton",          texture = "TurkeySkeleton",            damage = 0.15 },
    { key = "undeadturkeynohead",   source = "turkeyhen", mesh = "Turkey_Skeleton_NoHead",   texture = "TurkeySkeleton",            damage = 0.15 },
    { key = "undeadrabbit",         source = "rabdoe",    mesh = "Rabbit_Skeleton",          texture = "RabbitSkeleton_Butchered",  damage = 0.10, voiceVariants = { "", "V2", "V3" } },
    { key = "undeadpiglet",         source = "piglet",    mesh = "Piglet_Skeleton_NoHead",   texture = "PigSkeleton_Butchered",     damage = 0.08, voiceVariants = { "", "V2" } },
    { key = "undeadpig",            source = "sow",       mesh = "Pig_Skeleton_NoHead",      texture = "PigSkeleton_Butchered",     damage = 0.25, voiceVariants = { "", "V2" } },
    { key = "undeadfarmpig",        source = "sow",       mesh = "FarmPig_Skeleton",         texture = "PigSkeleton_Butchered",     damage = 0.25, voiceVariants = { "", "V2" } },
    { key = "undeaddeerdoe",        source = "doe",       mesh = "DeerDoe_Skeleton_NoHead",  texture = "DeerStag_Skeleton_Butchered", damage = 0.25 },
    { key = "undeaddeerstag",       source = "buck",      mesh = "Deer_StagSkeleton",         texture = "DeerStag_Skeleton_Butchered", damage = 0.28 },
    { key = "undeadcow",            source = "cow",       mesh = "Cow_Skeleton",             texture = "CowBull_Skeleton_Butchered", damage = 0.35, voiceVariants = { "", "V2", "V3" }, canKnockdown = true },
    { key = "undeadcownohead",      source = "cow",       mesh = "Cow_Skeleton_NoHead",      texture = "CowBull_Skeleton_Butchered", damage = 0.35, voiceVariants = { "", "V2", "V3" }, canKnockdown = true },
    { key = "undeadcowcalf",        source = "cowcalf",   mesh = "CowCalf_Skeleton",         texture = "CowBull_Skeleton_Butchered", damage = 0.20, voiceVariants = { "", "V2", "V3" } },
    { key = "undeadcalfnohead",     source = "cowcalf",   mesh = "Calf_Skeleton_NoHead",     texture = "CowBull_Skeleton_Butchered", damage = 0.20, voiceVariants = { "", "V2", "V3" } },
    { key = "undeadbull",           source = "bull",      mesh = "Bull_Skeleton",            texture = "CowBull_Skeleton_Butchered", damage = 0.40, voiceVariants = { "", "V2", "V3" }, canKnockdown = true },
    { key = "undeadbullnohead",     source = "bull",      mesh = "Bull_Skeleton_NoHead",     texture = "CowBull_Skeleton_Butchered", damage = 0.40, voiceVariants = { "", "V2", "V3" }, canKnockdown = true },

    { key = "undeadewe",             source = "ewe",         mesh = "Sheep_EweSkeleton",          texture = "SheepSkeleton_Butchered", damage = 0.15, voiceVariants = { "", "V2", "V3" } },
    { key = "undeadewenohead",       source = "ewe",         mesh = "Sheep_EweSkeleton_NoHead",   texture = "SheepSkeleton_Butchered", damage = 0.15, voiceVariants = { "", "V2", "V3" } },
    { key = "undeadram",             source = "ram",         mesh = "Sheep_RamSkeleton",          texture = "SheepSkeleton_Butchered", damage = 0.18, voiceVariants = { "", "V2", "V3" } },
    { key = "undeadramnohead",       source = "ram",         mesh = "Sheep_RamSkeleton_NoHead",   texture = "SheepSkeleton_Butchered", damage = 0.18, voiceVariants = { "", "V2", "V3" } },
    { key = "undeadlamb",            source = "lamb",        mesh = "Sheep_LambSkeleton",         texture = "SheepSkeleton_Butchered", damage = 0.10, voiceVariants = { "", "V2", "V3" } },
    { key = "undeadlambnohead",      source = "lamb",        mesh = "Sheep_LambSkeleton_NoHead",  texture = "SheepSkeleton_Butchered", damage = 0.10, voiceVariants = { "", "V2", "V3" } },
    { key = "undeadrat",             source = "rat",         mesh = "Rat_Skeleton",               texture = "Rat_Skeleton_Butchered", damage = 0.06, voiceVariants = { "", "V2" } },
    { key = "undeadratnohead",       source = "rat",         mesh = "Rat_Skeleton_NoHead",        texture = "Rat_Skeleton_Butchered", damage = 0.06, voiceVariants = { "", "V2" } },
    { key = "undeadturkeypoult",     source = "turkeypoult", mesh = "Turkey_PoultSkeleton",       texture = "TurkeySkeleton",         damage = 0.08 },
    { key = "undeadturkeypoultnohead", source = "turkeypoult", mesh = "Turkey_PoultSkeleton_NoHead", texture = "TurkeySkeleton",       damage = 0.08 },
    { key = "undeadfawn",            source = "fawn",        mesh = "Deer_FawnSkeleton",          texture = "DeerStag_Skeleton_Butchered", damage = 0.12 },
    { key = "undeadfawnnohead",      source = "fawn",        mesh = "DeerFawn_Skeleton_NoHead",   texture = "DeerStag_Skeleton_Butchered", damage = 0.12 },
    { key = "undeadrabkitten",       source = "rabkitten",   mesh = "Rabbit_KittenSkeleton",      texture = "RabbitSkeleton_Butchered", damage = 0.06, voiceVariants = { "", "V2", "V3" } },
    { key = "undeadrabkittennohead", source = "rabkitten",   mesh = "Rabbit_KittenSkeleton_NoHead", texture = "RabbitSkeleton_Butchered", damage = 0.06, voiceVariants = { "", "V2", "V3" } },

    { key = "undeaddeerdoefullhead",      source = "doe",    mesh = "Deer_DoeSkeleton",          texture = "DeerStag_Skeleton_Butchered", damage = 0.25 },
    { key = "undeaddeerstagfullhead",     source = "buck",   mesh = "Deer_StagSkeleton",         texture = "DeerStag_Skeleton_Butchered", damage = 0.28 },
    { key = "undeadrabbitnohead",         source = "rabdoe", mesh = "Rabbit_Skeleton_NoHead",    texture = "RabbitSkeleton_Butchered",   damage = 0.10, voiceVariants = { "", "V2", "V3" } },
    { key = "undeadfarmpigletfullhead",   source = "piglet", mesh = "FarmPig_PigletSkeleton",    texture = "PigSkeleton_Butchered",      damage = 0.08, voiceVariants = { "", "V2" } },
    { key = "undeadraccoonnohead",        source = "raccoonboar", mesh = "Raccoon_Skeleton_NoHead", texture = "RaccoonSkeleton_Butchered", damage = 0.15 },
}

local MAX_DAMAGE = 0.40
-- [KentuckyExpress] Fixed balance value (no sandbox option). This is the
-- healthLossMultiplier of the strongest entry (damage == MAX_DAMAGE); weaker
-- animals scale up from it in registerHerdEntry. Higher = dies faster.
local HEALTH_LOSS_MULTIPLIER = 0.03

UndeadWildlife.HostileTypes = UndeadWildlife.HostileTypes or {}
UndeadWildlife.HostileTypes["undeadraccoon"] = true

UndeadWildlife.KnockdownTypes = UndeadWildlife.KnockdownTypes or {}

local function getOption(name, default)
    -- [KentuckyExpress] Fixed values from UndeadWildlife_Core take priority.
    if UndeadWildlife and UndeadWildlife.FIXED
            and string.sub(name, 1, 15) == "UndeadWildlife." then
        local fixed = UndeadWildlife.FIXED[string.sub(name, 16)]
        if fixed ~= nil then return fixed end
    end
    local option = getSandboxOptions():getOptionByName(name)
    if option then
        local value = option:getValue()
        if value ~= nil then
            return value
        end
    end
    return default
end

local function registerHerdEntry(entry, healthLossMultiplier, damageMultiplier)
    local source = AnimalDefinitions.animals[entry.source]
    if not source then
        return
    end

    local def = deepCopy(source)

    def.bodyModel = entry.mesh
    def.bodyModelSkel = entry.mesh
    def.textureSkeleton = entry.texture
    def.textureSkeletonBloody = entry.texture
    def.group = entry.key
    def.wild = false
    def.sitRandomly = false
    def.alwaysFleeHumans = false
    def.canBePet = false
    def.canBePicked = false
    def.canBeKilledWithoutWeapon = false
    def.attackIfStressed = false
    def.attackDist = 1.5
    def.attackTimer = 1200

    def.healthLossMultiplier = healthLossMultiplier * (MAX_DAMAGE / entry.damage)

    def.baseDmg = entry.damage * damageMultiplier

    def.knockdownAttack = false

    def.stages = {
        [entry.key] = { ageToGrow = 999999999 },
    }

    def.mate = nil
    def.babyType = nil
    def.pregnantPeriod = nil
    def.timeBeforeNextPregnancy = nil
    def.minAgeForBaby = nil
    def.minAge = nil
    def.maxAgeGeriatric = nil

    if def.breeds then
        local voiceVariantIndex = 0
        for breedKey, breed in pairs(def.breeds) do
            breed.texture = entry.texture
            breed.textureMale = entry.texture

            local partsSource = AnimalPartsDefinitions and AnimalPartsDefinitions.animals[entry.source .. breedKey]
            if partsSource then
                AnimalPartsDefinitions.animals[entry.key .. breedKey] = deepCopy(partsSource)
            end

            if breed.sounds then
                local suffix = ""
                if entry.voiceVariants then
                    voiceVariantIndex = voiceVariantIndex + 1
                    suffix = entry.voiceVariants[((voiceVariantIndex - 1) % #entry.voiceVariants) + 1]
                end
                for _, slot in ipairs({ "idle", "idle_walk", "idle_fly", "pain", "death", "stressed", "attack", "fight" }) do
                    local soundEntry = breed.sounds[slot]
                    if soundEntry and soundEntry.name then
                        soundEntry.name = "UndeadWildlife_" .. soundEntry.name .. suffix
                        if slot == "idle" or slot == "idle_walk" or slot == "idle_fly" then
                            soundEntry.intervalMin = math.max(soundEntry.intervalMin or 0, 20)
                            soundEntry.intervalMax = math.max(soundEntry.intervalMax or 0, 40)
                        elseif slot == "stressed" then
                            soundEntry.intervalMin = math.max(soundEntry.intervalMin or 0, 25)
                            soundEntry.intervalMax = math.max(soundEntry.intervalMax or 0, 50)
                        end
                    end
                end
            end
        end
    end

    AnimalDefinitions.animals[entry.key] = def

    -- ISAnimalUI / ISVehicleAnimalUI index AnimalAvatarDefinition[animalType]
    -- without a nil check, so every registered type needs an entry. Reuse the
    -- living source animal's framing. hook stays off so hook butchering keeps
    -- behaving as before (it was already rejected for these types).
    local avatarSource = AnimalAvatarDefinition and AnimalAvatarDefinition[entry.source]
    if avatarSource then
        local avatar = deepCopy(avatarSource)
        avatar.hook = false
        AnimalAvatarDefinition[entry.key] = avatar
    else
        print("[UndeadWildlife] WARN no avatar definition for source=" .. tostring(entry.source)
            .. " key=" .. tostring(entry.key) .. " (animal info UI will error)")
    end

    UndeadWildlife.HostileTypes[entry.key] = true
    if string.sub(entry.key, 1, 6) == "undead" then
        UndeadWildlife.SkeletalTypes[entry.key] = true
    end
    if entry.canKnockdown then
        UndeadWildlife.KnockdownTypes[entry.key] = true
    end
end

local function registerSkeletonHerd()
    local healthLossMultiplier = HEALTH_LOSS_MULTIPLIER
    local damageMultiplier = getOption("UndeadWildlife.DamageMultiplier", 1.0)
    for _, entry in ipairs(HERD_DEFINITIONS) do
        registerHerdEntry(entry, healthLossMultiplier, damageMultiplier)
    end
    print("[UndeadWildlife] herd registered healthLossMultiplier=" .. tostring(healthLossMultiplier)
        .. " damageMultiplier=" .. tostring(damageMultiplier))
end

Events.OnGameBoot.Add(registerSkeletonHerd)
