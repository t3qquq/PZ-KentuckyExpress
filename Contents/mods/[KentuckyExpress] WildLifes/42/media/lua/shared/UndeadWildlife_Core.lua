UndeadWildlife = UndeadWildlife or {}
UndeadWildlife.HostileTypes = UndeadWildlife.HostileTypes or {}
UndeadWildlife.KnockdownTypes = UndeadWildlife.KnockdownTypes or {}
UndeadWildlife.SkeletalTypes = UndeadWildlife.SkeletalTypes or {}

UndeadWildlife.LivingToUndead = {
    hen = "infectedchicken",
    cockerel = "infectedcockerel",
    sow = "infectedfarmpig",
    boar = "infectedfarmpig",
    piglet = "infectedpiglet",
    cow = "infectedcow",
    bull = "infectedbull",
    cowcalf = "infectedcowcalf",
    turkeyhen = "infectedturkey",
    gobblers = "infectedturkey",
    rabdoe = "infectedrabbit",
    rabbuck = "infectedrabbit",
    doe = "infecteddeerdoe",
    buck = "infecteddeerstag",
    ewe = "infectedewe",
    ram = "infectedram",
    lamb = "infectedlamb",
    raccoonboar = "infectedraccoon",
}

-- [KentuckyExpress] Fixed values; these options were removed from
-- sandbox-options.txt, so getOption returns them before the sandbox.
UndeadWildlife.FIXED = {
    Enabled = true,
    EncountersEnabled = true, -- the periodic spawn is the only source of infected animals; chance 0 turns it off
    MaxGlobal = 10, -- loaded encounter animals server-wide, like MaxWolvesGlobal
    ZombiesHuntAnimals = false, -- zombies do not hunt living animals
    ReplaceExistingAnimals = false,
    DetectRange = 20,
    DamageMultiplier = 20.0, -- base damage 0.06-0.40 was harmless next to wolves/moose (12); x20 = 1.2-8
    KnockdownChance = 15,
    PushEnabled = true,
}

function UndeadWildlife.getOption(name, default)
    if UndeadWildlife.FIXED[name] ~= nil then
        return UndeadWildlife.FIXED[name]
    end
    local options = getSandboxOptions and getSandboxOptions()
    local option = options and options:getOptionByName("UndeadWildlife." .. name)
    if option then
        local value = option:getValue()
        if value ~= nil then
            return value
        end
    end
    return default
end

function UndeadWildlife.deepCopy(value)
    if type(value) ~= "table" then
        return value
    end
    local copy = {}
    for key, child in pairs(value) do
        copy[key] = UndeadWildlife.deepCopy(child)
    end
    return copy
end

function UndeadWildlife.pickBreed(animalType)
    local definition = AnimalDefinitions and AnimalDefinitions.animals[animalType]
    if not (definition and definition.breeds) then
        return nil
    end
    local breeds = {}
    for breed in pairs(definition.breeds) do
        breeds[#breeds + 1] = breed
    end
    if #breeds == 0 then
        return nil
    end
    return breeds[ZombRand(#breeds) + 1]
end

function UndeadWildlife.pickUndeadType(livingType)
    return UndeadWildlife.LivingToUndead[livingType]
end

function UndeadWildlife.isNoButcherCorpse(corpse)
    if not corpse or not corpse.getModData then
        return false
    end
    local modData = corpse:getModData()
    return modData and (modData.UndeadWildlifeNoButcher == true or UndeadWildlife.SkeletalTypes[modData.AnimalType] == true)
end
