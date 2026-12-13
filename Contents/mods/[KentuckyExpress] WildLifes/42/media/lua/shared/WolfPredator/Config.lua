WolfPredatorConfig = WolfPredatorConfig or {}

function WolfPredatorConfig.vars()
    if SandboxVars and SandboxVars.WolfPredator then return SandboxVars.WolfPredator end
    return nil
end

-- [KentuckyExpress] Fixed server balance. These options were removed from
-- sandbox-options.txt; bool/number/integer return these values first, so every
-- caller (AI, spawn system, animal definitions) sees the same fixed value.
-- AvoidSafehouses=false removes the safehouse spawn exclusion entirely.
WolfPredatorConfig.FIXED = {
    Enabled = true,
    AutoSpawn = true,
    Preset = 1, -- manual: the spawn presets (2-4) are disabled
    SpawnCooldownMinutes = 0, -- spawning is gated to one roll per in-game hour instead
    PackMin = 4,
    PackMax = 8,
    MaxWolvesPerCell = 20,
    DetectionRadius = 20.0,
    AttackRange = 1.2,
    AttackCooldownMs = 1450,
    AttackWindupMs = 650,
    WolfMeatHungerPercent = 30.0,
    FleeOnLoudNoise = true,
    LoudNoiseMinRadius = 20,
    LoudNoiseFleeSeconds = 9,
    -- [KentuckyExpress] Off: a ranged hit (bows included) only does the engine's own damage.
    GunshotWounds = false,
    GunshotWoundSurvivalChance = 65,
    GunshotWoundDurationSeconds = 70,
    AnimalStressRadius = 12.0,
    AnimalStressTarget = 75.0,
    AnimalStressIntervalSeconds = 5,
    MaxWolvesGlobal = 10,
    MinSpawnDistanceFromPlayers = 60.0,
    PursuitRadius = 10.0,
    LeashRadius = 40.0,
    PursuitSpeed = 2.6,
    BiteDamage = 12.0,
    BiteMissChance = 60.0,
    BiteWoundChance = 70.0,
    DeepWoundChance = 15.0,
    LacerationWoundChance = 30.0,
    FleeOnShout = false,
    AvoidSafehouses = false,
    SafehouseBuffer = 0,
    WanderRadius = 48.0,
    WanderIntervalSeconds = 18,
    ZoneDepletionEnabled = false,
    -- Terrain acceptance rolls (%), used while ZoneFilterEnabled is on.
    DeepForestSpawnWeight = 100.0,
    ForestSpawnWeight = 70.0,
    FarmSpawnWeight = 40.0,
    NoZoneSpawnWeight = 40.0,
    RoadSpawnWeight = 15.0,
    TownZoneSpawnWeight = 1.0,
    DebugForceSpawn = false,
}

function WolfPredatorConfig.isFixed(name)
    return WolfPredatorConfig.FIXED[name] ~= nil
end

function WolfPredatorConfig.bool(name, default)
    local sv = WolfPredatorConfig.vars()
    if WolfPredatorConfig.FIXED[name] ~= nil then return WolfPredatorConfig.FIXED[name] == true end
    if sv and sv[name] ~= nil then return sv[name] == true end
    return default
end

function WolfPredatorConfig.number(name, default)
    local fixedValue = tonumber(WolfPredatorConfig.FIXED[name])
    if fixedValue ~= nil then return fixedValue end
    local sv = WolfPredatorConfig.vars()
    local value = sv and tonumber(sv[name]) or nil
    if value == nil then return default end
    return value
end

function WolfPredatorConfig.integer(name, default)
    return math.floor(WolfPredatorConfig.number(name, default))
end

print("[WolfPredator] [KentuckyExpress] fixed config loaded: MaxWolvesGlobal=" .. tostring(WolfPredatorConfig.FIXED.MaxWolvesGlobal)
    .. " PursuitSpeed=" .. tostring(WolfPredatorConfig.FIXED.PursuitSpeed)
    .. " BiteDamage=" .. tostring(WolfPredatorConfig.FIXED.BiteDamage)
    .. " AvoidSafehouses=" .. tostring(WolfPredatorConfig.FIXED.AvoidSafehouses))

return WolfPredatorConfig
