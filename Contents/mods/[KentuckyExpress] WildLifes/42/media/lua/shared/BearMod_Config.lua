-- Shared constants only.  Keep this namespace independent from other animal mods.
require "KentuckyExpress_Wildlife" -- [KentuckyExpress] shared log switch and terrain roll
BearMod = BearMod or {}

BearMod.ID = "t3WildLife"

-- Developer diagnostics. Keep this false for Workshop/release builds.
-- Set it to true before starting the game when detailed test logs are needed.
-- Categories allow one noisy subsystem to be disabled without deleting any
-- diagnostic code. Changes are applied when Lua is loaded (game/server start).
BearMod.DEBUG = false
-- Fallback used only when SandboxVars are unavailable. The Workshop and
-- normal game defaults remain disabled through sandbox-options.txt.
BearMod.ENABLE_TEST_SPAWN = false
BearMod.DEBUG_CATEGORIES = {
    AI = true,
    MOVEMENT = true,
    SIGHT = true,
    SOUND = true,
    SPAWN = true,
    RENDER = true,
    BUTCHERING = true,
    HEALTH = true,
}

-- Multiplayer movement presentation.
--
-- CUSTOM_STREAM (default): Bear37 is translated manually by authoritative
-- server Lua, so its transform is sent through BearMod snapshots and smoothly
-- interpolated by remote clients. Native animal updates remain a low-rate
-- lifecycle/safety heartbeat, not the source of visible locomotion.
--
-- NATIVE_DENSE: retained only as an A/B diagnostic mode. It is not suitable
-- for normal Bear37 play because manual Lua movement has no native velocity.
-- Changing this value requires a game/server restart.
BearMod.MP_MOVEMENT_SYNC = BearMod.MP_MOVEMENT_SYNC or {
    mode = "CUSTOM_STREAM",
    customIntervalMs = 66,
    customHeartbeatMs = 400,
    nativeAssistIntervalMs = 1000,
    activeIntervalMs = 50,
    backgroundIntervalMs = 125,
    minMoveTiles = 0.02,
}

function BearMod.movementSyncMode()
    local sync = BearMod.MP_MOVEMENT_SYNC or {}
    local mode = string.upper(tostring(sync.mode or "CUSTOM_STREAM"))
    if mode ~= "CUSTOM_STREAM" then return "NATIVE_DENSE" end
    return mode
end

local function sandboxBoolean(name, fallback)
    local options = SandboxVars and SandboxVars.BearMod
    if options and options[name] ~= nil then
        return options[name] == true
    end
    return fallback == true
end

function BearMod.isDebug(category)
    -- [KentuckyExpress] One log switch for every WildLifes animal
    -- (KEWildlife.Logs) replaces BearMod.DebugLogging.
    if not (KEWildlife and KEWildlife.logsEnabled()) then return false end
    if not category then return true end
    local categories = BearMod.DEBUG_CATEGORIES
    return not categories or categories[category] ~= false
end

-- [KentuckyExpress] Always on (sandbox option removed). The menu and the
-- server command are still restricted to admins.
function BearMod.isTestSpawnEnabled()
    return true
end

function BearMod.debugPrint(category, ...)
    if BearMod.isDebug(category) then print(...) end
end
BearMod.ANIMAL_TYPES = {
    male = "bearmale",
    female = "bearfemale",
    cub = "bearcub",
}

-- These are deliberately data-only values.  The actual AnimalDefinition will be
-- added only after a licensed bear mesh and texture are available.
BearMod.BEHAVIOUR = {
    scanRadius = 28,
    cropRaidRadius = 18,
    livestockHuntRadius = 24,
    returnToForestAfterHours = 8,
}

-- Loud, sudden non-fixed sounds can repel a bear, but repeated use teaches
-- that individual bear to ignore the same class of noise.  Values are kept in
-- shared configuration so later sandbox balancing does not require rewriting
-- the sensing or locomotion layers.
BearMod.NOISE_AVERSION = BearMod.NOISE_AVERSION or {
    loudRadius = 50,
    loudVolume = 50,
    adaptationPerExposure = 0.25,
    adaptationDecayPerGameHour = 0.08,
    adaptationMax = 1.0,
    fleeThreshold = 0.32,
    guaranteedThreshold = 0.60,
    fleeDistanceMin = 10,
    fleeDistanceMax = 20,
    fleeDurationMinMs = 4000,
    fleeDurationMaxMs = 8000,
    -- Allow the weapon-hit callback to resolve before a gunshot is treated as
    -- a miss. This prevents CHARGE -> FLEE -> HIT -> CHARGE animation churn.
    weaponDecisionDelayMs = 200,
}

-- Combat health is kept separately from IsoAnimal's normalized 0.0-1.0
-- health value. This makes tuning readable while the mod is in development.
BearMod.HEALTH = {
    max = 600,
    schemaVersion = 3,
    -- Stable per-animal variation prevents every adult bear from having the
    -- exact same durability. Life-stage multipliers are applied before this
    -- variation and the result is persisted in the animal's modData.
    individualVariation = 0.15,
    typeMultiplier = {
        bearmale = 1.00,
        bearfemale = 0.90,
        bearcub = 0.35,
    },
    -- Build 42 reports melee and firearm hit damage on different practical
    -- scales. Keep Katana-calibrated melee at 15. Firearms use 40 so a
    -- hunting-rifle head hit reaches the per-attack cap on a typical adult.
    -- Modded weapons inherit the same rule through the engine's ranged flag.
    meleeWeaponDamageScale = 15,
    firearmWeaponDamageScale = 40,
    -- [KentuckyExpress] Fletcher flying arrows, on the arrow's own damage
    -- (before the Archery Fix sandbox option KEFletcher.AnimalDamage, which
    -- does not apply to bears). Measured on the server (2026-12-14): a
    -- level-10 longbow with matched broadheads does about 5.4 a body hit
    -- (crits at 46 percent, x 3) and twice that on the head, neck or chest,
    -- so about 32 and 65 of health: 11 hits on a charging 600-health adult
    -- (mostly front hits), up to 18 into its flank or rump.
    arrowWeaponDamageScale = 6,
    -- One authored attack action can report multiple hit callbacks (notably
    -- shotgun pellets). Their combined custom damage may not exceed this
    -- fraction of the individual bear's maximum health.
    attackDamageCapFraction = 0.20,
    -- Bear37_Hit_Stand_F01 is 2.0 s at source speed, played at 2.5x.
    -- Server movement suspension and the qualified hit visual share 800 ms.
    playerHitReactionDurationMs = 800,
    -- Tiny firearm graze callbacks still deal their resolved damage but do not
    -- interrupt the bear. Only substantial human weapon hits play Hit_Stand.
    playerHitReactionMinDamage = 40,
    injuryThreshold = 0.65,
    severeThreshold = 0.35,
    -- AnimalVisual has no dependable per-body-part blood overlay. Swap only
    -- the skin texture when the persisted health stage changes instead.
    visualTextures = {
        NORMAL = "Bear_Realistic_1",
        INJURED = "Bear_Realistic_1_Injured",
        SEVERE = "Bear_Realistic_1_Severe",
    },
    recovery = {
        -- A rolling cap prevents repeated small meals or clustered forest
        -- rests from restoring an entire bear in one game day.
        windowHours = 24,
        dailyCapFraction = 0.30,
        -- Heal in proportion to the hunger that was actually removed. A full
        -- 100-point hunger refill requests 25% max HP before the target/day
        -- caps, so a typical large carcass restores roughly 5-7%.
        foodHealPerHungerPointFraction = 0.0025,
        foodTargetCapFraction = {
            CROP = 0.02,
            PREY = 0.08,
        },
        sourceMemoryHours = 48,
        sourceMemoryMax = 64,
        -- Existing 3-7 second breathing rests stay unchanged. Only a safe
        -- outdoor forest rest may grant this small long-term recovery.
        forestRestHealFraction = 0.003,
        -- Reaching forest cover starts with a short uninterrupted
        -- stabilization. This one-time heal is deliberately small; the bear
        -- then remains in low-activity forest convalescence for game hours.
        stabilizationHealFraction = 0.01,
        convalescencePulseHours = 1,
        convalescenceHealFraction = 0.02,
        convalescenceMinimumGainFraction = 0.12,
        convalescenceExitHealthFraction = 0.36,
        convalescenceMaximumHours = 24,
        convalescenceHungerExit = 85,
        convalescenceRoamRadius = 10,
        convalescenceFoodRadius = 10,
        convalescenceRestMinMs = 5000,
        convalescenceRestMaxMs = 10000,
        convalescenceMoveMinMs = 10000,
        convalescenceMoveMaxMs = 20000,
        recentDamageRestCooldownHours = 6,
        severeFactor = 0.50,
    },
    movementFactor = {
        NORMAL = 1.00,
        INJURED = 0.92,
        SEVERE = 0.72,
    },
    chargeFactor = {
        NORMAL = 1.00,
        INJURED = 0.90,
        SEVERE = 0.70,
    },
    targetLockFactor = {
        NORMAL = 1.00,
        INJURED = 1.25,
        SEVERE = 0.75,
    },
    fleeBias = {
        NORMAL = 0.00,
        INJURED = 0.10,
        SEVERE = 0.35,
    },
    -- This is also gated by DEBUG/HEALTH in the behaviour script, so the
    -- single DEBUG switch restores it without release output.
    showDebugNumber = true,
    debugNumberIntervalMs = 1200,
}

-- Persistent temperament and tactical retreat. Values are intentionally
-- server-owned; clients only receive the resulting state/movement snapshots.
BearMod.PERSONALITY = {
    schemaVersion = 1,
    boldnessMin = 0.20,
    boldnessMax = 0.90,
    aggressionMin = 0.20,
    aggressionMax = 0.95,
    tenacityMin = 0.10,
    tenacityMax = 0.90,
}

-- Persistent facts about individual player attackers are converted into an
-- emotion only after the event becomes meaningful. These values create and
-- save the memory; target scoring and encounter behaviour consume it later.
BearMod.ATTACKER_MEMORY = {
    schemaVersion = 3,
    maxRecords = 16,
    minEmotionStrength = 0.12,
    -- Emotional strength fades smoothly in game time. Maintenance is coarse
    -- and server-owned so fast-forward works without a per-frame cost.
    maintenanceIntervalHours = 1,
    successfulHitRelief = 0.25,
    baseDurationHours = {
        CAUTION = 48,
        FEAR = 96,
        REVENGE = 120,
    },
    tenacityDurationMin = 0.65,
    tenacityDurationScale = 1.10,
    strengthDurationMin = 0.75,
    strengthDurationScale = 0.75,
    -- Remembered players still have to be genuinely seen or heard. These
    -- values only bias ordinary target arbitration after that sensory gate.
    goalScoreBonus = {
        CAUTION = 22,
        FEAR = 36,
        REVENGE = 78,
    },
    -- A remembered face can be recognized slightly sooner, but CanSee, FOV
    -- and the explicit wall/door/window trace remain mandatory.
    sightRangeBonus = {
        CAUTION = 0.08,
        FEAR = 0.18,
        REVENGE = 0.22,
    },
    sightRangeStrengthScale = 0.12,
    sightRangeMaximum = 34,
    -- Search always targets the last *observed* position. It never reads a
    -- remembered player's current position after line of sight is lost.
    lastSeenSearchFactor = {
        CAUTION = 1.10,
        FEAR = 0.55,
        REVENGE = 1.55,
    },
    lastSeenSearchStrengthScale = {
        CAUTION = 0.20,
        FEAR = -0.10,
        REVENGE = 0.70,
    },
    lastSeenSearchMinMs = 2500,
    lastSeenSearchMaxMs = 18000,
    playerPreferenceBaseMs = 3000,
    playerPreferenceStrengthMs = 5000,
}

-- A recovered bear may make one temperament-driven attempt to return to the
-- location where a still-active REVENGE memory was created.  This never reads
-- the player's current coordinates: ordinary sight and sound are still the
-- only ways to reacquire the actual attacker.
BearMod.REVENGE_HUNT = {
    enabled = true,
    minMemoryStrength = 0.40,
    minHealthFraction = 0.35,
    maxHunger = 80,
    minReturnDistance = 18,
    maxReturnDistance = 180,
    maximumHours = 24,
    retryCooldownHours = 24,
    baseChance = 0.05,
    aggressionChance = 0.30,
    tenacityChance = 0.28,
    boldnessChance = 0.12,
    memoryChance = 0.25,
    returnTravelMinMs = 120000,
    returnTravelMaxMs = 900000,
    returnTravelMsPerTile = 4000,
    localSearchPoints = 4,
    localSearchRadiusMin = 7,
    localSearchRadiusMax = 14,
    localPointTravelMs = 120000,
}

-- First contact with a player is a temperament-driven decision rather than an
-- unconditional attack.  These are simulation-time durations; pausing the game
-- freezes them and fast-forward advances them with the rest of BearMod.Clock.
BearMod.FIRST_ENCOUNTER = {
    enabled = true,
    -- A player that was deliberately ignored is not reconsidered every sensing
    -- tick. Moving into immediate danger or attacking the bear still overrides
    -- this grace period.
    ignoreHoldMs = 10000,
    postEncounterGraceMs = 12000,
    observeMinMs = 3200,
    observeMaxMs = 5600,
    approachMaxMs = 7000,
    approachStopDistance = 6.0,
    avoidDistance = 11.0,
    avoidDurationMs = 6500,
    avoidEmergencyDistance = 2.2,
    -- An AVOID escape is complete only after the bear has opened meaningful
    -- space and has stopped seeing the player.  Afterward, local roaming is
    -- biased away from the last genuinely observed position so it does not
    -- immediately walk back along its escape route.
    avoidClearDistance = 22.0,
    avoidSightLostMs = 1500,
    avoidReturnMs = 12000,
    avoidReturnProgressWeight = 0.75,
    -- Getting meaningfully closer during OBSERVE is treated as pressure even
    -- when the player is not technically sprinting.
    approachDistanceDelta = 1.0,
    -- WARN is an opportunity to disengage. Measure the player's real world
    -- displacement instead of treating the direction they face as movement
    -- toward the bear; this lets cautious backpedalling count as retreat.
    warningRetreatMinMs = 800,
    warningRetreatDistance = 1.0,
    warningClosingDistance = 0.45,
    -- 첫 근접 조우는 기본적으로 경고 기회를 준다. 아래 조건처럼
    -- 즉시 공격할 이유가 분명한 경우에만 경고 단계를 건너뛴다.
    immediateAttackDistance = 2.2,
    immediateAttackAggression = 0.72,
    immediateAttackHunger = 75,
    immediateAttackHungryThreshold = 55,
    immediateAttackHungryAggression = 0.50,
    immediateAttackGuardingAggression = 0.55,
    -- Turning and sprinting away is usually accepted, but sufficiently bold,
    -- aggressive, hungry or vengeful bears may decide to pursue it.
    warningSprintChaseThreshold = 0.62,
    -- Deliberately leaving accessible food while retreating gives that food a
    -- modest comparison bonus. Hunger and the ordinary goal scores still
    -- decide whether the bear actually takes it.
    warningBaitRespectBonus = 20,
    warningBaitLockMs = 3000,
}

-- Shared physical habitat test. Forest metazones are only broad biome hints:
-- roads, yards and buildings may still be painted inside the same metazone.
-- A bear treats a location as real cover only when the loaded terrain around
-- it contains enough natural floor and actual trees/undergrowth.
BearMod.HABITAT = {
    sampleRadius = 3, -- 7x7 squares
    cacheMs = 5000,
    cacheEntryLimit = 768,
    minLoadedSquares = 25,
    minNaturalRatio = 0.55,
    maxRoadRatio = 0.12,
    minTreeCount = 4,
    minSparseTreeCount = 2,
    minVegetationCount = 8,
}

BearMod.RETREAT = {
    enabled = true,
    -- Bear37 keeps one movement owner: BearMod's manual translation. Native
    -- IsoAnimal path experiments are archived and must not be mixed into this
    -- controller. LongRoute and BearMod's bundled road graph provide coarse
    -- guidance only; local A* and manual translation still own movement.
    -- Ordinary chip damage cannot make a healthy bear retreat. Eligibility
    -- begins after either meaningful injury or a sharp recent damage burst.
    healthRatioThreshold = 0.55,
    recentDamageWindowMs = 3500,
    recentDamageRatioThreshold = 0.12,
    decisionCooldownMs = 2500,
    commitmentMs = 5000,
    -- Escape ends by reaching safety, not by running for a fixed duration.
    -- This is only a watchdog for broken paths or unexpected engine state.
    hardTimeoutMs = 90000,
    -- Used only by the metadata fallback for maps outside the bundled vanilla
    -- forest index. Indexed vanilla forest has no fixed search radius.
    forestSearchRadius = 60,
    forestZoneCacheMs = 60000,
    forestInteriorMargin = 4,
    -- The vanilla world-map forest polygons are pre-indexed at 10-square
    -- resolution. Only this many top candidates receive a 3x3 live check.
    forestIndexValidationLimit = 4,
    forestNearestCandidateLimit = 12,
    forestNearestCacheMs = 60000,
    -- A wounded bear should meaningfully leave the encounter area instead of
    -- accepting a tiny nearby patch of trees as its retreat destination.
    forestMinimumRetreatDistance = 50,
    -- Treat forest polygons separated only by a road or a narrow map gap as
    -- one habitat while selecting several road-accessible entry points.  A
    -- blocked entry is remembered; only exhausting the cluster selects a new
    -- forest.
    forestClusterSearchRadius = 180,
    forestClusterMaxCells = 400,
    forestClusterGapCells = 4,
    forestClusterRoadRadius = 30,
    forestClusterFallbackRoadRadius = 75,
    forestClusterEntryLimit = 6,
    forestClusterEntrySpacing = 15,
    -- Once the long road route reaches the forest-side road, inspect the loaded
    -- neighborhood for a genuinely passable road-to-forest transition.
    forestGateSearchRadius = 24,
    forestGateCandidateLimit = 12,
    forestGateCandidateSpacing = 2,
    forestGateCacheMs = 2500,
    forestGateAStarNodeLimit = 240,
    forestGateAStarTimeBudgetMs = 6,
    forestEntryFailureLimit = 3,
    forestEntryFailureWindowMs = 12000,
    forestEntryPlanMs = 180000,
    forestArrivalRadius = 3,
    -- The broad radius above recognizes the selected forest region. Interior
    -- waypoints must be reached much more closely or the bear stops short and
    -- repeatedly plans from the same edge position.
    forestInteriorArrivalRadius = 0.75,
    forestInteriorMinimumProgress = 3,
    forestInteriorSearchRadius = 12,
    forestInteriorCandidateLimit = 3,
    forestInteriorRetryMs = 12000,
    failedAStarRetryMs = 10000,
    -- Retreat first validates a cheap straight connector. A* is only a
    -- fallback, and both its node count and wall-clock time are bounded so a
    -- blocked building or shoreline cannot monopolize one simulation frame.
    retreatDirectStep = 0.5,
    -- If a straight connector is blocked farther ahead, move through the
    -- already validated portion first and replan near the actual obstacle.
    retreatDirectPartialMinDistance = 1.5,
    -- Total work may span many frames; each frame still uses only the time
    -- slice below. This larger cap prevents a short detour from being rejected
    -- merely because its frontier needed more than 48 inspected tiles.
    retreatAStarNodeLimit = 256,
    retreatAStarTimeBudgetMs = 4,
    -- A long fence is traced along its blocked tile edge instead of widening
    -- A* across the whole enclosure. Only a small loaded neighborhood is
    -- inspected; no opening within this distance means this entry failed.
    fenceTraceForwardProbe = 3,
    fenceTraceDistance = 40,
    -- If the road-to-forest connector is separated by water or proves
    -- unreachable, temporarily avoid nearby samples from the same shoreline.
    forestRejectedDestinationRadius = 35,
    forestRejectedDestinationMs = 120000,
    forestValidationZoneLimit = 6,
    forestValidationOffset = 12,
    segmentDistanceMin = 8,
    segmentDistanceMax = 12,
    safeThreatDistance = 18,
    -- Once a fleeing bear is well outside every player's view, finish the
    -- escape at an already-loaded safe forest point. Prefer its selected
    -- forest, then use a bounded nearby loaded-forest fallback when that
    -- destination has streamed out.
    offscreenEscapeDistance = 60,
    offscreenEscapeMinMs = 5000,
    offscreenEscapeSearchRadius = 5,
    -- If the originally selected forest has streamed out, inspect the loaded
    -- region around every active player and the bear through the 10x10 forest
    -- index. Prefer forest close to the original player->bear escape ray.
    offscreenFallbackSearchRadius = 120,
    offscreenFallbackCorridorWidth = 20,
    offscreenFallbackWideCorridorWidth = 45,
    offscreenFallbackRefineRadius = 4,
    offscreenFallbackValidationLimit = 18,
    offscreenFallbackMinimumDistance = 6,
    offscreenEscapeRetryMs = 1500,
    maximumRouteFailures = 6,
    recoveryRestMinMs = 15000,
    recoveryRestMaxMs = 30000,
    recoveryThreatDistance = 6,
    routeNodeLimit = 420,
    routeCandidateLimit = 3,
    -- Only this many bounded A* candidates may run in one simulation tick.
    -- Remaining alternatives are resumed on later ticks.
    routeAttemptsPerTick = 1,
    routeRetryMs = 1500,
    -- Do not consume every forest entry and rebuild the forest search in
    -- consecutive frames when a connector is blocked.
    forestEntryAdvanceRetryMs = 1500,
    forestReselectRetryMs = 4000,
    routePlanningSliceRetryMs = 50,
    offscreenDecisionLogMs = 2000,
    -- BearMod's bundled vanilla-road graph supplies only coarse long-distance
    -- direction; local BearMod A* still owns movement.
    navigatorGuidance = true,
    navigatorMinDistance = 40,
    navigatorSearchRadius = 500,
    navigatorCandidateLimit = 5,
    -- The bear may join a nearby road with local A*, follow the road graph for
    -- long middle section, then leave the road for a forest well off-road.
    navigatorMaxStartSnapDistance = 35,
    navigatorMaxEndSnapDistance = 120,
    navigatorMinimumProgressDistance = 12,
    navigatorLookaheadDistance = 18,
    navigatorFailureCacheMs = 15000,
    navigatorRouteCacheMs = 120000,
}

-- [KentuckyExpress] Bears are always on (sandbox option removed).
function BearMod.isEnabled()
    return true
end
