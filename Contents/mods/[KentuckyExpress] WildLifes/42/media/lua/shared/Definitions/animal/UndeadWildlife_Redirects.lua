require "UndeadWildlife_Core"

local FARM_REDIRECTS = {
    chicken      = { femaleType = "infectedchicken", maleType = "infectedcockerel" },
    chickensmall = { femaleType = "infectedchicken", maleType = "infectedcockerel" },
    chickenbig   = { femaleType = "infectedchicken", maleType = "infectedcockerel" },
    pig          = { femaleType = "infectedfarmpig", maleType = "infectedfarmpig" },
    pigsmall     = { femaleType = "infectedfarmpig", maleType = "infectedfarmpig" },
    piglarge     = { femaleType = "infectedfarmpig", maleType = "infectedfarmpig" },
    pigonlyone   = { femaleType = "infectedfarmpig", maleType = "infectedfarmpig" },
    cow          = { femaleType = "infectedcow",     maleType = "infectedcow" },
    cowlarge     = { femaleType = "infectedcow",     maleType = "infectedcow" },
    turkey       = { femaleType = "infectedturkey",  maleType = "infectedturkey" },
    turkeylarge  = { femaleType = "infectedturkey",  maleType = "infectedturkey" },
    turkeysmall  = { femaleType = "infectedturkey",  maleType = "infectedturkey" },
    rabbit       = { femaleType = "infectedrabbit",  maleType = "infectedrabbit" },
    rabbitsmall  = { femaleType = "infectedrabbit",  maleType = "infectedrabbit" },
    sheep        = { femaleType = "infectedewe",     maleType = "infectedram" },
    sheepsmall   = { femaleType = "infectedewe",     maleType = "infectedram" },
    sheeplarge   = { femaleType = "infectedewe",     maleType = "infectedram" },
}

local MIGRATION_REDIRECTS = {
    deer   = { male = "infecteddeerstag", female = "infecteddeerdoe" },
    rabbit = { male = "infectedrabbit",   female = "infectedrabbit" },
}

local function getOption(name, default)
    local option = getSandboxOptions():getOptionByName(name)
    if option then
        local value = option:getValue()
        if value ~= nil then
            return value
        end
    end
    return default
end

local function redirectWildlifeSpawns()
    if not getOption("UndeadWildlife.Enabled", true) then
        return
    end
    if not getOption("UndeadWildlife.ReplaceExistingAnimals", false) then
        return
    end

    for zoneKey, redirect in pairs(FARM_REDIRECTS) do
        local entry = RanchZoneDefinitions and RanchZoneDefinitions.type and RanchZoneDefinitions.type[zoneKey]
        if entry then
            entry.femaleType = redirect.femaleType
            entry.maleType = redirect.maleType
        end
    end

    for groupKey, redirect in pairs(MIGRATION_REDIRECTS) do
        local entry = MigrationGroupDefinitions and MigrationGroupDefinitions[groupKey]
        if entry then
            entry.male = redirect.male
            entry.female = redirect.female
        end
    end
end

Events.OnGameBoot.Add(redirectWildlifeSpawns)
