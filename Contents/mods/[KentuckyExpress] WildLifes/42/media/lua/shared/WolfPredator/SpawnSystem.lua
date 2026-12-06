require "WolfPredator/Config"
require "WolfPredator/Terrain"
require "KentuckyExpress_Wildlife" -- [KentuckyExpress] shared log switch and terrain switch

WolfPredatorSpawn = WolfPredatorSpawn or {}

-- Presets 2-4 override the spawn-related sliders after they are read, so
-- "Manual" (1) leaves every individual sandbox slider in full control, exactly
-- like today. Combat/AI settings (detection, damage, etc.) are never touched
-- by a preset - only how often/how many/how close wolves spawn.
WolfPredatorSpawn.PRESETS = {
    [2] = { -- Ligero
        baseSpawnChance = 0.10, minTimeBetweenSpawns = 60 * 60,
        packSizeMin = 1, packSizeMax = 2,
        maxWolvesLoadedGlobal = 10, maxWolvesPerSector = 2,
        minDistanceFromAnyPlayer = 25.0,
        zoneDepletionEnabled = true, killSuppressionPerWolf = 0.35, zoneRecoveryHours = 72.0,
        minRepopulationFactor = 0.10,
    },
    [3] = { -- Fuerte
        baseSpawnChance = 0.22, minTimeBetweenSpawns = 30 * 60,
        packSizeMin = 1, packSizeMax = 3,
        maxWolvesLoadedGlobal = 20, maxWolvesPerSector = 3,
        minDistanceFromAnyPlayer = 15.0,
        zoneDepletionEnabled = true, killSuppressionPerWolf = 0.25, zoneRecoveryHours = 48.0,
        minRepopulationFactor = 0.20,
    },
    [4] = { -- Pesadilla
        baseSpawnChance = 0.40, minTimeBetweenSpawns = 10 * 60,
        packSizeMin = 2, packSizeMax = 4,
        maxWolvesLoadedGlobal = 35, maxWolvesPerSector = 4,
        minDistanceFromAnyPlayer = 8.0,
        zoneDepletionEnabled = true, killSuppressionPerWolf = 0.10, zoneRecoveryHours = 24.0,
        minRepopulationFactor = 0.35,
    },
}

function WolfPredatorSpawn.applyPreset()
    local presetIndex = 1
    if WolfPredatorConfig and WolfPredatorConfig.integer then
        presetIndex = WolfPredatorConfig.integer("Preset", 1)
    end
    local preset = WolfPredatorSpawn.PRESETS[presetIndex]
    if not preset then return presetIndex end -- 1 = Manual, sliders untouched
    -- [KentuckyExpress] Presets must not override the fixed values in
    -- WolfPredatorConfig.FIXED (spawn-config key -> sandbox option name).
    local fixedKeys = {
        maxWolvesLoadedGlobal = "MaxWolvesGlobal",
        minDistanceFromAnyPlayer = "MinSpawnDistanceFromPlayers",
        zoneDepletionEnabled = "ZoneDepletionEnabled",
    }
    for key, value in pairs(preset) do
        local optionName = fixedKeys[key]
        if not (optionName and WolfPredatorConfig and WolfPredatorConfig.isFixed
                and WolfPredatorConfig.isFixed(optionName)) then
            WolfPredatorSpawn.config[key] = value
        end
    end
    return presetIndex
end

WolfPredatorSpawn.config = {
    autoSpawn = true,
    configRefreshIntervalMs = 1000,
    trackingIntervalMs = 750,
    spawnScanIntervalMs = 5000,
    zonePruneIntervalMs = 60000,
    baseSpawnChance = 0.12,
    distanceSpawnBonus = 0.0,
    distanceMilestone = 80,
    -- getCell():getAnimals() only contains loaded animals, and this 200x200
    -- bucket is a Wolf Predator sector rather than a vanilla map cell.
    maxWolvesPerSector = 2,
    maxWolvesLoadedGlobal = 10,
    -- [KentuckyExpress] 60-80 tiles, same band as bears and infected encounters.
    minSpawnDistance = 60,
    maxSpawnDistance = 80,
    minDistanceFromAnyPlayer = 10,
    avoidSafehouses = true,
    safehouseBuffer = 150,
    zoneWeightDeepForest = 100.0,
    zoneWeightForest = 70.0,
    zoneWeightFarm = 40.0,
    zoneWeightRoad = 5.0,
    zoneWeightNoZone = 40.0,
    zoneWeightTown = 1.0,
    zoneDepletionEnabled = true,
    killSuppressionPerWolf = 0.35,
    zoneRecoveryHours = 72.0,
    minRepopulationFactor = 0.10,
    replenishAsPups = true,
    replenishPupChance = 100.0,
    minTimeBetweenSpawns = 3600,
    playerMovementRequired = 0,
    packSizeMin = 1,
    packSizeMax = 2,
    debugForceSpawnOnStart = false,
    debugForceRetryMs = 2500,
    debugLogEveryCheck = false,
    debugLogAttacks = false,
}

WolfPredatorSpawn.state = {
    nextConfigRefreshMs = 0,
    nextTrackingMs = 0,
    nextSpawnScanMs = 0,
    nextZonePruneMs = 0,
    roundRobinCursor = 0,
    playerMovement = {},
    activeWolves = {},
    activeWolfCount = 0,
    loadedWolfCount = 0,
    loadedWolfSectorCounts = {},
    zoneDepletion = {},
    commandRateLimits = {},
    liveDebugForceArmed = true,
    liveDebugForcePending = false,
    nextLiveDebugForceAttemptMs = 0,
}

WolfPredatorSpawn.ZONE_DEPLETION_MODDATA_KEY = "WolfPredator_ZoneDepletion"
WolfPredatorSpawn.SPAWN_STATE_MODDATA_KEY = "WolfPredator_SpawnState"

function WolfPredatorSpawn.ensureZoneDepletionData()
    if WolfPredatorSpawn.state.zoneDepletionReady then return end
    WolfPredatorSpawn.state.zoneDepletion = WolfPredatorSpawn.state.zoneDepletion or {}
    -- CRITICAL B42 rule: ModData.getOrCreate() is only allowed while handling
    -- OnInitGlobalModData. Calling it later from OnGameStart/tick can create an
    -- empty table before deserialization and cause respawn/depletion state loss.
    if WolfPredatorSpawn.state.inInitGlobalModData == true and ModData and ModData.getOrCreate and (not isClient or not isClient()) then
        local ok, data = pcall(function() return ModData.getOrCreate(WolfPredatorSpawn.ZONE_DEPLETION_MODDATA_KEY) end)
        if ok and data then
            WolfPredatorSpawn.state.zoneDepletion = data
            WolfPredatorSpawn.state.zoneDepletionReady = true
        end
    end
end

function WolfPredatorSpawn.ensurePersistentSpawnData()
    if WolfPredatorSpawn.state.persistentSpawnReady then return end
    WolfPredatorSpawn.state.persistentSpawn = WolfPredatorSpawn.state.persistentSpawn or {}
    if WolfPredatorSpawn.state.inInitGlobalModData == true and ModData and ModData.getOrCreate and (not isClient or not isClient()) then
        local ok, data = pcall(function() return ModData.getOrCreate(WolfPredatorSpawn.SPAWN_STATE_MODDATA_KEY) end)
        if ok and data then
            WolfPredatorSpawn.state.persistentSpawn = data
            WolfPredatorSpawn.state.persistentSpawnReady = true
        end
    end
end

function WolfPredatorSpawn.onInitGlobalModData(isNewGame)
    WolfPredatorSpawn.state.inInitGlobalModData = true
    WolfPredatorSpawn.ensureZoneDepletionData()
    WolfPredatorSpawn.ensurePersistentSpawnData()
    WolfPredatorSpawn.state.inInitGlobalModData = false
    if WolfPredatorSpawn.config.debugLogEveryCheck then print("[WolfPredator] zone depletion data ready") end
end

-- Game-world seconds (scales with world speed, freezes while paused).
-- Previously used getTimestamp() (wall clock), so the spawn cooldown kept
-- running while paused and ignored fast-forward.
local function nowWorldSeconds()
    local ok, hours = pcall(function() return getGameTime():getWorldAgeHours() end)
    if ok and hours then return hours * 3600 end
    return getTimestamp and getTimestamp() or 0
end

-- Scheduling uses wall-clock milliseconds so config/tracking/spawn scans do
-- not become frame-rate dependent or run once per frame during fast-forward.
-- Gameplay cooldowns remain on world time via nowWorldSeconds().
local function nowRealMs()
    if getTimestampMs then return getTimestampMs() end
    if getTimestamp then return getTimestamp() * 1000 end
    return 0
end

local function log(msg)
    if WolfPredatorSpawn.config.debugLogEveryCheck then print("[WolfPredator] " .. tostring(msg)) end
end

local function wpIsClient()
    return isClient and isClient() == true
end

local function wpIsServer()
    return isServer and isServer() == true
end

-- B42 pure Single Player runs neither the client nor server network role.
-- Keep it explicit: SP owns world simulation locally, while a dedicated
-- server must never register local keyboard input.
local function wpIsPureSP()
    return not wpIsClient() and not wpIsServer()
end

local function isServerAdminOrMod(player)
    if wpIsPureSP() then return true end
    if not player then return false end
    local access = nil
    pcall(function() access = player:getAccessLevel() end)
    access = string.lower(tostring(access or ""))
    return access == "admin" or access == "moderator"
end

function WolfPredatorSpawn.canUseDebugSpawn(player)
    -- Never trust the process-wide debug flag for a remote command.
    return isServerAdminOrMod(player)
end

local function isValidWolf(wolf)
    if not wolf or not instanceof(wolf, "IsoAnimal") then return false end
    local t = nil
    pcall(function() t = wolf:getAnimalType() end)
    return t == "malewolf" or t == "femalewolf" or t == "wolfpup"
end

local function wolfUniqueKey(wolf)
    if not wolf then return "nil" end
    local modData = nil
    pcall(function() modData = wolf:getModData() end)
    if modData and modData.wolfPredatorPersistentId then
        return tostring(modData.wolfPredatorPersistentId)
    end

    -- IsoMovingObject.getUID() is a per-instance UUID in B42.20.3. Persist a
    -- copy in this animal's modData so save/reload keeps the same Wolf Predator
    -- identity. Never use onlineID here: every animal has onlineID=1 in SP.
    local uid = nil
    pcall(function() uid = wolf:getUID() end)
    if uid == nil or tostring(uid) == "" then
        pcall(function() uid = wolf:getID() end)
    end
    local key = "wolf:" .. tostring(uid or wolf)
    if modData then modData.wolfPredatorPersistentId = key end
    return key
end

local function playerUniqueKey(player)
    if not player then return "nil" end
    local username = nil
    pcall(function() username = player:getUsername() end)
    if username and tostring(username) ~= "" then
        return "user:" .. string.lower(tostring(username))
    end
    local uid = nil
    pcall(function() uid = player:getUID() end)
    if uid then return "player:" .. tostring(uid) end
    return tostring(player)
end

local function isEligibleSpawnPlayer(player, allowHidden)
    if not player then return false end
    -- Death state is authoritative. Ghost/invisible are optional filters: a
    -- transient getter failure while a player is joining must not make every
    -- spawn candidate disappear. Trusted force spawning deliberately accepts
    -- hidden admins because that is how dedicated-server owners usually test.
    local dead, ghost, invisible = true, false, false
    local okDead = pcall(function() dead = player:isDead() end)
    pcall(function() ghost = player:isGhostMode() == true end)
    pcall(function() invisible = player:isInvisible() == true end)
    if not okDead or dead then return false end
    if allowHidden == true then return true end
    return not ghost and not invisible
end

local function getEligiblePlayersForSpawn(allowHidden)
    local result = {}
    local seen = {}
    local function add(player)
        if not isEligibleSpawnPlayer(player, allowHidden) then return end
        local key = playerUniqueKey(player)
        if seen[key] then return end
        seen[key] = true
        result[#result + 1] = player
    end

    if getOnlinePlayers then
        local online = nil
        pcall(function() online = getOnlinePlayers() end)
        if online and online:size() > 0 then
            for i = 0, online:size() - 1 do
                local p = nil
                pcall(function() p = online:get(i) end)
                add(p)
            end
        end
    end
    if IsoPlayer and IsoPlayer.getPlayers then
        local players = nil
        pcall(function() players = IsoPlayer.getPlayers() end)
        if players then
            for i = 0, players:size() - 1 do
                local p = nil
                pcall(function() p = players:get(i) end)
                add(p)
            end
        end
    end
    if getPlayer then
        local p = nil
        pcall(function() p = getPlayer() end)
        add(p)
    end
    table.sort(result, function(a, b) return playerUniqueKey(a) < playerUniqueKey(b) end)
    return result
end

local function snapshotPlayerPositions(players)
    local positions = {}
    for i = 1, #(players or {}) do
        local player = players[i]
        local px, py, pz = nil, nil, nil
        pcall(function() px, py, pz = player:getX(), player:getY(), player:getZ() end)
        if px then positions[#positions + 1] = { x = px, y = py, z = pz } end
    end
    return positions
end

local function isNearAnyPlayer(x, y, z, minDist, positions)
    minDist = tonumber(minDist) or 0
    if minDist <= 0 then return false, nil end
    positions = positions or snapshotPlayerPositions(getEligiblePlayersForSpawn(false))
    for i = 1, #positions do
        local p = positions[i]
        local px, py, pz = p.x, p.y, p.z
        if px and math.floor(pz or 0) == math.floor(z or 0) then
            local dx, dy = x - px, y - py
            local d = math.sqrt(dx * dx + dy * dy)
            if d < minDist then return true, d end
        end
    end
    return false, nil
end

local function isInOrNearSafehouse(square, buffer, safehouses)
    if WolfPredatorSpawn.config.avoidSafehouses ~= true then return false end
    if not square or not SafeHouse then return false end
    buffer = math.max(0, tonumber(buffer) or 0)
    local sx, sy, sz = square:getX(), square:getY(), square:getZ()
    local list = safehouses
    if list == nil then pcall(function() list = SafeHouse.getSafehouseList() end) end
    if list then
        for i = 0, list:size() - 1 do
            local safe = list:get(i)
            local x1, y1, x2, y2 = nil, nil, nil, nil
            pcall(function()
                x1 = safe:getX()
                y1 = safe:getY()
                x2 = x1 + safe:getW()
                y2 = y1 + safe:getH()
            end)
            if x1 and sx >= x1 - buffer and sx <= x2 + buffer and sy >= y1 - buffer and sy <= y2 + buffer then
                return true
            end
        end
        return false
    end

    -- Fallback only if the list API failed unexpectedly.
    local direct = false
    pcall(function() if SafeHouse.isSafeHouse(square, nil, true) then direct = true end end)
    pcall(function() if SafeHouse.getSafeHouse(square) then direct = true end end)
    return direct
end

-- Zone-based spawn weighting: mirrors the vanilla approach used for deer
-- (allowed in Forest/DeepForest/FarmLand, rare in TownZone) using the map's
-- own Zone tags rather than hardcoded coordinates, so it works on any map.
local function isNearExistingBuilding(square, radius)
    if not square then return false end
    local world = getWorld and getWorld() or nil
    local meta = world and world:getMetaGrid() or nil
    if not meta then return false end

    local sx, sy, sz = square:getX(), square:getY(), square:getZ()
    local scanRadius = math.max(3, math.floor(tonumber(radius) or 18))
    local nearBuilding = false
    -- Muldraugh's TownZone rectangles cover individual lots rather than the
    -- whole urban footprint. Sampling nearby vanilla RoomDefs distinguishes
    -- an untagged city street/parking area from genuinely remote unzoned land.
    pcall(function()
        for dx = -scanRadius, scanRadius, 3 do
            for dy = -scanRadius, scanRadius, 3 do
                if meta:getRoomAt(sx + dx, sy + dy, sz) then
                    nearBuilding = true
                    return
                end
            end
        end
    end)
    return nearBuilding
end

local function getZoneWeightForSquare(square)
    if WolfPredatorSpawn.config.zoneFilterEnabled ~= true then return 100.0 end
    if not square then return WolfPredatorSpawn.config.zoneWeightNoZone or 40.0 end
    local zones = nil
    -- B42.20.3 IsoGridSquare has no getZones(). Vanilla queries IsoMetaGrid.
    pcall(function()
        zones = getWorld():getMetaGrid():getZonesAt(square:getX(), square:getY(), square:getZ())
    end)
    if not zones or zones:isEmpty() then
        if isNearExistingBuilding(square, 18) then
            return WolfPredatorSpawn.config.zoneWeightTown or 1.0
        end
        return WolfPredatorSpawn.config.zoneWeightNoZone or 40.0
    end
    local bestWeight = nil
    local hasRoad = false
    local hasTown = false
    for i = 0, zones:size() - 1 do
        local zone = zones:get(i)
        local zType = nil
        pcall(function() zType = zone:getType() end)
        zType = tostring(zType or "")
        local w = nil
        if zType == "Nav" or zType == "Road" then
            hasRoad = true
        elseif zType == "TownZone" or zType == "Town" then
            hasTown = true
        elseif zType == "DeepForest" then
            w = WolfPredatorSpawn.config.zoneWeightDeepForest
        elseif zType == "Forest" then
            w = WolfPredatorSpawn.config.zoneWeightForest
        elseif zType == "FarmLand" or zType == "Farm" then
            w = WolfPredatorSpawn.config.zoneWeightFarm
        end
        if w and (not bestWeight or w > bestWeight) then bestWeight = w end
    end
    -- Restrictive terrain wins over an overlapping broad vegetation metazone.
    if hasRoad then return WolfPredatorSpawn.config.zoneWeightRoad or 5.0 end
    if hasTown then return WolfPredatorSpawn.config.zoneWeightTown or 1.0 end
    if bestWeight == nil then
        if isNearExistingBuilding(square, 18) then
            return WolfPredatorSpawn.config.zoneWeightTown or 1.0
        end
        return WolfPredatorSpawn.config.zoneWeightNoZone or 40.0
    end
    return bestWeight
end

-- [KentuckyExpress] The same terrain weight for any coordinates, so the other
-- WildLifes animals share this classifier (KEWildlife.zoneWeightAt).
function WolfPredatorSpawn.zoneWeightAt(x, y, z)
    local cell = getCell()
    local square = cell and cell:getGridSquare(math.floor(x), math.floor(y), z or 0) or nil
    return getZoneWeightForSquare(square)
end

local function buildSpawnValidationContext(allowHidden)
    local safehouses = nil
    if SafeHouse then pcall(function() safehouses = SafeHouse.getSafehouseList() end) end
    local players = getEligiblePlayersForSpawn(allowHidden == true)
    return { playerPositions = snapshotPlayerPositions(players), safehouses = safehouses }
end

-- DebugLogs only: count the first rejecting filter, without extra random
-- rolls or changes to search order, radius, retries or acceptance.
local SPAWN_DEBUG_REVISION = "coords-v2"
local SPAWN_DEBUG_REASONS = {
    "ok", "sector", "square_nil", "near_player", "safehouse", "not_free",
    "water", "building", "interior", "user_building", "constructed_floor",
    "duplicate", "pack_sector",
}
local SPAWN_DEBUG_REASON_KEYS = {
    ["square is nil"] = "square_nil", ["not free"] = "not_free",
    ["user building"] = "user_building", ["constructed floor"] = "constructed_floor",
}

local function newSpawnSearchDebug(context, phase)
    if not context or not context.debugId then return nil end
    return { id = context.debugId, phase = phase, attempted = 0, loaded = 0,
        counts = {}, samples = {} }
end

local function recordSpawnSearchDebug(debug, square, reason, x, y, z)
    local key = SPAWN_DEBUG_REASON_KEYS[reason] or reason
    if string.sub(reason, 1, 11) == "near player" then key = "near_player" end
    debug.attempted = debug.attempted + 1
    if square then debug.loaded = debug.loaded + 1 end
    debug.counts[key] = (debug.counts[key] or 0) + 1
    if key == "ok" or debug.samples[key] then return end
    local sample = string.format("%s@(%s,%s,%s)", key, tostring(x), tostring(y), tostring(z))
    if key == "near_player" then sample = sample .. "[" .. reason .. "]" end
    if square and (key == "constructed_floor" or key == "not_free") then
        local ok, detail = pcall(function()
            local floor = square:getFloor()
            local sprite = floor and floor:getSprite() or nil
            return "[floor=" .. tostring(sprite and sprite:getName() or nil)
                .. " constructedFloor=" .. tostring(WolfPredatorTerrain.hasConstructedFloor(square))
                .. " outside=" .. tostring(square:isOutside())
                .. " userBuilding=" .. tostring(square:isUserDefinedBuilding()) .. "]"
        end)
        sample = sample .. (ok and detail or "[sample_read_failed]")
    end
    debug.samples[key] = sample
end

local function finishSpawnSearchDebug(debug, result)
    if not debug then return end
    local counts, samples = {}, {}
    for i = 1, #SPAWN_DEBUG_REASONS do
        local key = SPAWN_DEBUG_REASONS[i]
        if debug.counts[key] then
            counts[#counts + 1] = key .. "=" .. tostring(debug.counts[key])
            if debug.samples[key] then samples[#samples + 1] = debug.samples[key] end
        end
    end
    local tag = "id=" .. tostring(debug.id) .. " phase=" .. debug.phase
    log("SPAWN_SEARCH " .. tag .. " result=" .. result
        .. " attempted=" .. tostring(debug.attempted) .. " loaded=" .. tostring(debug.loaded)
        .. " counts={" .. table.concat(counts, ",") .. "}")
    if #samples > 0 then log("SPAWN_SAMPLES " .. tag .. " " .. table.concat(samples, "; ")) end
end

local function isValidSpawnLocation(square, context, validationOptions)
    if not square then return false, "square is nil" end
    local x, y, z = square:getX(), square:getY(), square:getZ()
    local nearPlayer, playerDist = isNearAnyPlayer(x, y, z, WolfPredatorSpawn.config.minDistanceFromAnyPlayer, context and context.playerPositions)
    if nearPlayer then return false, "near player " .. string.format('%.1f', playerDist or -1) end
    local safehouseBuffer = WolfPredatorSpawn.config.safehouseBuffer
    if validationOptions and validationOptions.safehouseBuffer ~= nil then
        safehouseBuffer = validationOptions.safehouseBuffer
    end
    if isInOrNearSafehouse(square, safehouseBuffer, context and context.safehouses) then return false, "safehouse" end
    if not square:isFree(false) then return false, "not free" end
    if square:isWaterSquare() then return false, "water" end
    if square:getBuilding() then return false, "building" end
    -- Automatic packs are outdoor wildlife. Check exterior/user-building state
    -- explicitly instead of relying only on a vanilla BuildingDef.
    if not square:isOutside() then return false, "interior" end
    if square:isUserDefinedBuilding() then return false, "user building" end
    if WolfPredatorTerrain.hasConstructedFloor(square) then return false, "constructed floor" end
    return true, "ok"
end

local function findSpawnCoordinates(centerX, centerY, z, minDist, maxDist, context, validationOptions)
    local debug = newSpawnSearchDebug(context, "center")
    local cell = getCell()
    if not cell then
        log("no cell available for spawning")
        finishSpawnSearchDebug(debug, "no_cell")
        return nil
    end

    local playerCellX = math.floor(centerX / 200)
    local playerCellY = math.floor(centerY / 200)
    local cellMinX = playerCellX * 200
    local cellMinY = playerCellY * 200
    local cellMaxX = cellMinX + 199
    local cellMaxY = cellMinY + 199

    maxDist = math.max(maxDist, math.ceil(WolfPredatorSpawn.config.minDistanceFromAnyPlayer or 0) + 4)
    if validationOptions and validationOptions.searchMaxDistance then
        maxDist = math.max(maxDist, math.floor(validationOptions.searchMaxDistance))
    end
    local attemptLimit = validationOptions and validationOptions.expandedSearch == true and 520 or 260
    if debug then
        local safehouseCount = "unknown"
        if context.safehouses then pcall(function() safehouseCount = context.safehouses:size() end) end
        local buffer = WolfPredatorSpawn.config.safehouseBuffer
        if validationOptions and validationOptions.safehouseBuffer ~= nil then buffer = validationOptions.safehouseBuffer end
        log("SPAWN_RADIUS id=" .. tostring(debug.id) .. " min=" .. tostring(minDist)
            .. " maxExclusive=" .. tostring(maxDist) .. " attempts=" .. tostring(attemptLimit)
            .. " adjacentSector=" .. tostring(validationOptions and validationOptions.allowAdjacentSector == true or false)
            .. " playerMin=" .. tostring(WolfPredatorSpawn.config.minDistanceFromAnyPlayer)
            .. " players=" .. tostring(#context.playerPositions)
            .. " avoidSafehouses=" .. tostring(WolfPredatorSpawn.config.avoidSafehouses)
            .. " safehouses=" .. tostring(safehouseCount) .. " buffer=" .. tostring(buffer))
    end
    for attempt = 1, attemptLimit do
        local angle = ZombRand(360)
        local dist = minDist + ZombRand(math.max(1, maxDist - minDist))
        local x = math.floor(centerX + math.cos(math.rad(angle)) * dist)
        local y = math.floor(centerY + math.sin(math.rad(angle)) * dist)
        local sameSector = x >= cellMinX and x <= cellMaxX and y >= cellMinY and y <= cellMaxY
        if sameSector or (validationOptions and validationOptions.allowAdjacentSector == true) then
            local square = cell:getGridSquare(x, y, z)
            local ok, reason = isValidSpawnLocation(square, context, validationOptions)
            if debug then recordSpawnSearchDebug(debug, square, reason, x, y, z) end
            if ok then
                finishSpawnSearchDebug(debug, "accepted")
                return x, y, z
            end
        elseif debug then
            recordSpawnSearchDebug(debug, nil, "sector", x, y, z)
        end
    end

    finishSpawnSearchDebug(debug, "exhausted")
    return nil
end

function WolfPredatorSpawn.applySandbox()
    if WolfPredatorConfig then
        WolfPredatorSpawn.config.enabled = WolfPredatorConfig.bool("Enabled", true)
        WolfPredatorSpawn.config.autoSpawn = WolfPredatorConfig.bool("AutoSpawn", true)
        WolfPredatorSpawn.config.baseSpawnChance = WolfPredatorConfig.number("SpawnChance", 8.0) / 100.0
        WolfPredatorSpawn.config.minTimeBetweenSpawns = WolfPredatorConfig.integer("SpawnCooldownMinutes", 60) * 60
        WolfPredatorSpawn.config.packSizeMin = math.max(1, WolfPredatorConfig.integer("PackMin", 1))
        WolfPredatorSpawn.config.packSizeMax = math.max(WolfPredatorSpawn.config.packSizeMin, WolfPredatorConfig.integer("PackMax", 2))
        WolfPredatorSpawn.config.maxWolvesLoadedGlobal = WolfPredatorConfig.integer("MaxWolvesGlobal", 10)
        WolfPredatorSpawn.config.maxWolvesPerSector = WolfPredatorConfig.integer("MaxWolvesPerCell", 2)
        WolfPredatorSpawn.config.minDistanceFromAnyPlayer = WolfPredatorConfig.number("MinSpawnDistanceFromPlayers", 10.0)
        WolfPredatorSpawn.config.avoidSafehouses = WolfPredatorConfig.bool("AvoidSafehouses", true)
        WolfPredatorSpawn.config.safehouseBuffer = WolfPredatorConfig.integer("SafehouseBuffer", 150)
        WolfPredatorSpawn.config.zoneDepletionEnabled = WolfPredatorConfig.bool("ZoneDepletionEnabled", true)
        WolfPredatorSpawn.config.killSuppressionPerWolf = WolfPredatorConfig.number("KillSuppressionPerWolf", 35.0) / 100.0
        WolfPredatorSpawn.config.zoneRecoveryHours = WolfPredatorConfig.number("ZoneRecoveryHours", 72.0)
        WolfPredatorSpawn.config.minRepopulationFactor = WolfPredatorConfig.number("MinRepopulationSpawnFactor", 10.0) / 100.0
        WolfPredatorSpawn.config.replenishAsPups = WolfPredatorConfig.bool("ReplenishAsPups", true)
        WolfPredatorSpawn.config.replenishPupChance = WolfPredatorConfig.number("ReplenishPupChance", 100.0)
        WolfPredatorSpawn.config.zoneFilterEnabled = KEWildlife.zoneRatesEnabled() -- [KentuckyExpress] shared switch
        WolfPredatorSpawn.config.zoneWeightDeepForest = WolfPredatorConfig.number("DeepForestSpawnWeight", 100.0)
        WolfPredatorSpawn.config.zoneWeightForest = WolfPredatorConfig.number("ForestSpawnWeight", 70.0)
        WolfPredatorSpawn.config.zoneWeightFarm = WolfPredatorConfig.number("FarmSpawnWeight", 40.0)
        WolfPredatorSpawn.config.zoneWeightRoad = WolfPredatorConfig.number("RoadSpawnWeight", 5.0)
        WolfPredatorSpawn.config.zoneWeightNoZone = WolfPredatorConfig.number("NoZoneSpawnWeight", 40.0)
        WolfPredatorSpawn.config.zoneWeightTown = WolfPredatorConfig.number("TownZoneSpawnWeight", 1.0)
        WolfPredatorSpawn.config.debugForceSpawnOnStart = WolfPredatorConfig.bool("DebugForceSpawn", false)
        WolfPredatorSpawn.config.debugLogEveryCheck = KEWildlife.logsEnabled() -- [KentuckyExpress] shared switch
    end
    local presetIndex = WolfPredatorSpawn.applyPreset()
    local sig = table.concat({
        "diagnostics=" .. SPAWN_DEBUG_REVISION,
        "debug=" .. tostring(WolfPredatorSpawn.config.debugLogEveryCheck),
        "preset=" .. tostring(presetIndex),
        "enabled=" .. tostring(WolfPredatorSpawn.config.enabled),
        "auto=" .. tostring(WolfPredatorSpawn.config.autoSpawn),
        "chance=" .. tostring(math.floor((WolfPredatorSpawn.config.baseSpawnChance or 0) * 1000) / 10) .. "%",
        "cooldown=" .. tostring(WolfPredatorSpawn.config.minTimeBetweenSpawns),
        "pack=" .. tostring(WolfPredatorSpawn.config.packSizeMin) .. "-" .. tostring(WolfPredatorSpawn.config.packSizeMax),
        "loadedCap=" .. tostring(WolfPredatorSpawn.config.maxWolvesLoadedGlobal) .. " sectorCap=" .. tostring(WolfPredatorSpawn.config.maxWolvesPerSector),
        "playerMin=" .. tostring(WolfPredatorSpawn.config.minDistanceFromAnyPlayer),
        "safehouse=" .. tostring(WolfPredatorSpawn.config.avoidSafehouses) .. "+" .. tostring(WolfPredatorSpawn.config.safehouseBuffer),
        "deplete=" .. tostring(WolfPredatorSpawn.config.zoneDepletionEnabled) .. " kill=" .. tostring(WolfPredatorSpawn.config.killSuppressionPerWolf) .. " recoverH=" .. tostring(WolfPredatorSpawn.config.zoneRecoveryHours) .. " minFactor=" .. tostring(WolfPredatorSpawn.config.minRepopulationFactor),
        "replenishPups=" .. tostring(WolfPredatorSpawn.config.replenishAsPups) .. "@" .. tostring(WolfPredatorSpawn.config.replenishPupChance) .. "%",
        "zoneFilter=" .. tostring(WolfPredatorSpawn.config.zoneFilterEnabled) .. " deepForest=" .. tostring(WolfPredatorSpawn.config.zoneWeightDeepForest) .. " forest=" .. tostring(WolfPredatorSpawn.config.zoneWeightForest) .. " farm=" .. tostring(WolfPredatorSpawn.config.zoneWeightFarm) .. " road=" .. tostring(WolfPredatorSpawn.config.zoneWeightRoad) .. " noZone=" .. tostring(WolfPredatorSpawn.config.zoneWeightNoZone) .. " town=" .. tostring(WolfPredatorSpawn.config.zoneWeightTown),
    }, " ")
    if WolfPredatorSpawn.state and WolfPredatorSpawn.state.lastConfigSig ~= sig then
        WolfPredatorSpawn.state.lastConfigSig = sig
        log("spawn config " .. sig)
    end

    -- Live admin-test trigger: turning DebugForceSpawn ON from sandbox/admin
    -- spawns one pack without restarting. Failed early attempts remain pending;
    -- turning the option OFF cancels the request and rearms the edge.
    if WolfPredatorSpawn.state then
        if WolfPredatorSpawn.config.debugForceSpawnOnStart == true and WolfPredatorSpawn.state.liveDebugForceArmed ~= false then
            WolfPredatorSpawn.state.liveDebugForcePending = true
            WolfPredatorSpawn.state.liveDebugForceArmed = false
            WolfPredatorSpawn.state.nextLiveDebugForceAttemptMs = 0
            log("live DebugForceSpawn armed")
        elseif WolfPredatorSpawn.config.debugForceSpawnOnStart ~= true then
            WolfPredatorSpawn.state.liveDebugForcePending = false
            WolfPredatorSpawn.state.liveDebugForceArmed = true
            WolfPredatorSpawn.state.nextLiveDebugForceAttemptMs = 0
        end
    end
end

function WolfPredatorSpawn.initialize()
    WolfPredatorSpawn.applySandbox()
    log("spawn system initialized")
    -- [KentuckyExpress] DebugForceSpawn is fixed off in WolfPredatorConfig.FIXED;
    -- the direct SandboxVars override was removed with the option.
    local realMs = nowRealMs()
    WolfPredatorSpawn.state.nextConfigRefreshMs = realMs + WolfPredatorSpawn.config.configRefreshIntervalMs
    WolfPredatorSpawn.state.nextTrackingMs = realMs
    WolfPredatorSpawn.state.nextSpawnScanMs = realMs + WolfPredatorSpawn.config.spawnScanIntervalMs
    WolfPredatorSpawn.state.nextZonePruneMs = realMs + WolfPredatorSpawn.config.zonePruneIntervalMs
    WolfPredatorSpawn.state.roundRobinCursor = 0
    WolfPredatorSpawn.state.playerMovement = {}
    WolfPredatorSpawn.state.activeWolves = {}
    WolfPredatorSpawn.state.activeWolfCount = 0
    WolfPredatorSpawn.state.loadedWolfCount = 0
    WolfPredatorSpawn.state.loadedWolfSectorCounts = {}
    WolfPredatorSpawn.state.commandRateLimits = {}
    WolfPredatorSpawn.ensureZoneDepletionData()
    WolfPredatorSpawn.ensurePersistentSpawnData()
    WolfPredatorSpawn.state.zoneDepletion = WolfPredatorSpawn.state.zoneDepletion or {}
    WolfPredatorSpawn.state.persistentSpawn = WolfPredatorSpawn.state.persistentSpawn or {}
    WolfPredatorSpawn.state.liveDebugForceArmed = WolfPredatorSpawn.config.debugForceSpawnOnStart ~= true
    WolfPredatorSpawn.state.liveDebugForcePending = WolfPredatorSpawn.config.debugForceSpawnOnStart == true
    WolfPredatorSpawn.state.nextLiveDebugForceAttemptMs = realMs + 1500
end

function WolfPredatorSpawn.getCellCoords(x, y)
    return math.floor(x / 200), math.floor(y / 200)
end

function WolfPredatorSpawn.zoneKeyFromXY(x, y)
    local cx, cy = WolfPredatorSpawn.getCellCoords(x, y)
    return tostring(cx) .. ":" .. tostring(cy)
end

function WolfPredatorSpawn.worldHours()
    local gt = getGameTime and getGameTime() or nil
    if gt then
        local ok, hours = pcall(function() return gt:getWorldAgeHours() end)
        if ok and hours then return hours end
    end
    return 0
end

function WolfPredatorSpawn.decayZone(zone)
    if not zone then return 0 end
    local now = WolfPredatorSpawn.worldHours()
    local last = tonumber(zone.lastHour) or now
    local elapsed = math.max(0, now - last)
    local recovery = math.max(0.1, tonumber(WolfPredatorSpawn.config.zoneRecoveryHours) or 72.0)
    local depletion = tonumber(zone.depletion) or 0
    depletion = math.max(0, depletion - (elapsed / recovery))
    zone.depletion = depletion
    zone.lastHour = now
    return depletion
end

function WolfPredatorSpawn.getZoneDepletionForXY(x, y)
    if WolfPredatorSpawn.config.zoneDepletionEnabled ~= true then return 0 end
    WolfPredatorSpawn.ensureZoneDepletionData()
    local key = WolfPredatorSpawn.zoneKeyFromXY(x, y)
    local zone = WolfPredatorSpawn.state.zoneDepletion and WolfPredatorSpawn.state.zoneDepletion[key]
    if not zone then return 0 end
    return WolfPredatorSpawn.decayZone(zone)
end

function WolfPredatorSpawn.getZoneSpawnFactorForXY(x, y)
    local depletion = WolfPredatorSpawn.getZoneDepletionForXY(x, y)
    if depletion <= 0 then return 1.0, 0 end
    local minFactor = math.max(0, math.min(1, tonumber(WolfPredatorSpawn.config.minRepopulationFactor) or 0.10))
    return math.max(minFactor, 1.0 - depletion), depletion
end

function WolfPredatorSpawn.registerWolfDeath(wolf)
    if WolfPredatorSpawn.config.zoneDepletionEnabled ~= true or not wolf then return false end
    WolfPredatorSpawn.ensureZoneDepletionData()
    local x, y = nil, nil
    pcall(function() x, y = wolf:getX(), wolf:getY() end)
    if not x or not y then return false end
    local key = WolfPredatorSpawn.zoneKeyFromXY(x, y)
    WolfPredatorSpawn.state.zoneDepletion = WolfPredatorSpawn.state.zoneDepletion or {}
    local zone = WolfPredatorSpawn.state.zoneDepletion[key] or { depletion = 0, kills = 0, lastHour = WolfPredatorSpawn.worldHours() }
    WolfPredatorSpawn.decayZone(zone)
    zone.kills = (tonumber(zone.kills) or 0) + 1
    zone.depletion = math.min(1.0, (tonumber(zone.depletion) or 0) + (tonumber(WolfPredatorSpawn.config.killSuppressionPerWolf) or 0.35))
    zone.lastHour = WolfPredatorSpawn.worldHours()
    WolfPredatorSpawn.state.zoneDepletion[key] = zone
    log("zone depletion kill key=" .. tostring(key) .. " kills=" .. tostring(zone.kills) .. " depletion=" .. string.format('%.2f', zone.depletion))
    return true
end

function WolfPredatorSpawn.shouldSpawnReplenishPupForDepletion(depletion)
    if WolfPredatorSpawn.config.replenishAsPups ~= true then return false end
    if (tonumber(depletion) or 0) <= 0.001 then return false end
    local chance = math.max(0, math.min(100, tonumber(WolfPredatorSpawn.config.replenishPupChance) or 100.0))
    if chance >= 100.0 then return true end
    if chance <= 0.0 then return false end
    return (ZombRand(1000) / 10.0) < chance
end

function WolfPredatorSpawn.shouldSpawnReplenishPup(x, y)
    local _factor, depletion = WolfPredatorSpawn.getZoneSpawnFactorForXY(x, y)
    return WolfPredatorSpawn.shouldSpawnReplenishPupForDepletion(depletion)
end

local function registerWolfDeathOnce(wolf)
    if not isValidWolf(wolf) then return false end
    local modData = nil
    pcall(function() modData = wolf:getModData() end)
    if not modData or modData.wolfPredatorDeathCounted == true then return false end
    local registered = WolfPredatorSpawn.registerWolfDeath(wolf)
    if registered then modData.wolfPredatorDeathCounted = true end
    return registered == true
end

local function getLoadedAnimals()
    local cell = getCell()
    if not cell then return nil end
    return cell:getAnimals()
end

local function refreshLoadedWolfRegistry()
    local previous = WolfPredatorSpawn.state.activeWolves or {}
    local nextRegistry, sectorCounts = {}, {}
    local loadedCount = 0
    local animals = getLoadedAnimals()
    if animals then
        for i = 0, animals:size() - 1 do
            local wolf = animals:get(i)
            if isValidWolf(wolf) then
                local dead, exists, square = false, false, nil
                pcall(function() dead = wolf:isDead() end)
                pcall(function() exists = wolf:isExistInTheWorld() end)
                pcall(function() square = wolf:getSquare() end)
                if dead then
                    registerWolfDeathOnce(wolf)
                elseif exists and square then
                    local key = wolfUniqueKey(wolf)
                    -- Defensive migration for a duplicated old modData ID.
                    if nextRegistry[key] and nextRegistry[key].wolf ~= wolf then
                        local runtimeUid = nil
                        pcall(function() runtimeUid = wolf:getUID() end)
                        key = key .. ":" .. tostring(runtimeUid or wolf:getID())
                        local modData = wolf:getModData()
                        modData.wolfPredatorPersistentId = key
                    end
                    local data = previous[key] or { spawnTime = WolfPredatorSpawn.worldHours() }
                    data.wolf = wolf
                    nextRegistry[key] = data
                    loadedCount = loadedCount + 1
                    local sectorKey = WolfPredatorSpawn.zoneKeyFromXY(wolf:getX(), wolf:getY())
                    sectorCounts[sectorKey] = (sectorCounts[sectorKey] or 0) + 1
                end
            end
        end
    end
    WolfPredatorSpawn.state.activeWolves = nextRegistry
    WolfPredatorSpawn.state.activeWolfCount = loadedCount
    WolfPredatorSpawn.state.loadedWolfCount = loadedCount
    WolfPredatorSpawn.state.loadedWolfSectorCounts = sectorCounts
end

-- This is intentionally a loaded-world cap, not a persistent world population
-- total. The internal name and logs state that limitation explicitly.
local function countLoadedWolvesGlobal()
    return tonumber(WolfPredatorSpawn.state.loadedWolfCount) or 0
end

local function countActiveWolvesInPlayerSector(player)
    if not player then return 0 end
    local key = WolfPredatorSpawn.zoneKeyFromXY(player:getX(), player:getY())
    return tonumber(WolfPredatorSpawn.state.loadedWolfSectorCounts[key]) or 0
end

local function pruneRecoveredZones()
    local zones = WolfPredatorSpawn.state.zoneDepletion
    if not zones then return end
    for key, zone in pairs(zones) do
        if type(zone) == "table" and WolfPredatorSpawn.decayZone(zone) <= 0.0001 then
            zones[key] = nil
        end
    end
end

local function updatePlayerMovement(player)
    if not player then return 0 end
    local key = playerUniqueKey(player)
    local px, py = player:getX(), player:getY()
    local movement = WolfPredatorSpawn.state.playerMovement[key]
    if not movement then
        movement = { x = px, y = py, total = 0 }
        WolfPredatorSpawn.state.playerMovement[key] = movement
        return 0
    end
    local dx, dy = px - movement.x, py - movement.y
    -- Ignore teleport/admin jumps for an otherwise dormant optional bonus.
    local delta = math.sqrt(dx * dx + dy * dy)
    if delta <= 100 then movement.total = (tonumber(movement.total) or 0) + delta end
    movement.x, movement.y = px, py
    return movement.total
end

local function getPlayerMovement(player)
    local movement = player and WolfPredatorSpawn.state.playerMovement[playerUniqueKey(player)] or nil
    return movement and (tonumber(movement.total) or 0) or 0
end

local function resetPlayerMovement(player)
    local movement = player and WolfPredatorSpawn.state.playerMovement[playerUniqueKey(player)] or nil
    if movement then movement.total = 0 end
end

local function getSpawnChance(player)
    local hour = getGameTime():getHour()
    -- [KentuckyExpress] Night (20:00-06:00) doubles the hourly chance.
    local timeMultiplier = (hour >= 20 or hour < 6) and 2.0 or 1.0
    local distanceMoved = getPlayerMovement(player)
    local distanceBonus = math.floor(distanceMoved / WolfPredatorSpawn.config.distanceMilestone) * WolfPredatorSpawn.config.distanceSpawnBonus
    local chance = math.min(1.0, (WolfPredatorSpawn.config.baseSpawnChance + distanceBonus) * timeMultiplier)
    if player then
        local factor = 1.0
        pcall(function() factor = WolfPredatorSpawn.getZoneSpawnFactorForXY(player:getX(), player:getY()) end)
        chance = chance * factor
    end
    return math.max(0.0, math.min(1.0, chance))
end

local function getLastSpawnWorldSeconds()
    local persistent = WolfPredatorSpawn.state.persistentSpawn or {}
    local last = tonumber(persistent.lastSpawnWorldSeconds) or -999999999
    local now = nowWorldSeconds()
    if last > now then
        -- Handles loading an older backup after the persistent timestamp was
        -- written by a newer world state without creating an endless cooldown.
        last = now
        persistent.lastSpawnWorldSeconds = last
    end
    return last
end

local function recordSuccessfulSpawn(player)
    WolfPredatorSpawn.state.persistentSpawn = WolfPredatorSpawn.state.persistentSpawn or {}
    WolfPredatorSpawn.state.persistentSpawn.lastSpawnWorldSeconds = nowWorldSeconds()
    resetPlayerMovement(player)
end

local function canSpawn(player)
    local currentTick = nowWorldSeconds()
    local reason = nil

    if currentTick - getLastSpawnWorldSeconds() < WolfPredatorSpawn.config.minTimeBetweenSpawns then
        reason = "cooldown"
    elseif (WolfPredatorSpawn.config.playerMovementRequired or 0) > 0 and getPlayerMovement(player) < WolfPredatorSpawn.config.playerMovementRequired then
        reason = "movement"
    elseif countLoadedWolvesGlobal() >= WolfPredatorSpawn.config.maxWolvesLoadedGlobal then
        reason = "loaded-global cap"
    elseif countActiveWolvesInPlayerSector(player) >= WolfPredatorSpawn.config.maxWolvesPerSector then
        reason = "sector cap"
    end

    if reason and WolfPredatorSpawn.config.debugLogEveryCheck then
        log("spawn blocked: " .. tostring(reason) ..
            " | tick=" .. tostring(currentTick) ..
            " | moved=" .. string.format('%.1f', getPlayerMovement(player)) ..
            " | loaded=" .. tostring(countLoadedWolvesGlobal()) ..
            " | tracked=" .. tostring(WolfPredatorSpawn.state.activeWolfCount) ..
            " | chance=" .. string.format('%.2f', getSpawnChance(player)))
    end

    return reason == nil, reason or "ok"
end

local function spawnSingleWolf(spawnData, preferPup)
    local cell = getCell()
    if not cell then return nil end

    -- Fresh wolfpup instances are validated through spawn, movement, corpse,
    -- butchering, and save/restart persistence. Replenishing zones may therefore
    -- honor the configured pup preference; retain an adult fallback only if a
    -- breed definition is unexpectedly unavailable.
    local requestedType = preferPup and "wolfpup" or nil
    local animalType = requestedType or ((ZombRand(2) == 0) and "malewolf" or "femalewolf")
    local def = nil
    local breed = nil
    pcall(function() def = AnimalDefinitions and AnimalDefinitions.getDef(animalType) end)
    pcall(function() breed = def and def:getBreedByName("grey") or nil end)
    if not breed and animalType == "wolfpup" then
        log("replenish pup fallback to adult: missing wolfpup breed def=" .. tostring(def))
        animalType = (ZombRand(2) == 0) and "malewolf" or "femalewolf"
        def = nil
        breed = nil
        pcall(function() def = AnimalDefinitions and AnimalDefinitions.getDef(animalType) end)
        pcall(function() breed = def and def:getBreedByName("grey") or nil end)
    end
    if not breed then
        log("missing breed for " .. tostring(animalType))
        return nil
    end

    local wolf = addAnimal(cell, spawnData.x, spawnData.y, spawnData.z, animalType, breed)
    if not wolf then
        log("addAnimal returned nil")
        return nil
    end

    pcall(function() wolf:addToWorld() end)

    -- Temporary size-diagnosis boundary: proves the effective AnimalData range
    -- immediately after B42 creates this fresh wolf. Output remains silent unless
    -- the existing DebugLogs sandbox option is enabled.
    if WolfPredatorSpawn.config.debugLogEveryCheck then
        local size, original, minSize, maxSize = "?", "?", "?", "?"
        pcall(function()
            local data = wolf:getData()
            size = string.format("%.3f", wolf:getAnimalSize())
            original = string.format("%.3f", wolf:getAnimalOriginalSize())
            minSize = string.format("%.3f", data:getMinSize())
            maxSize = string.format("%.3f", data:getMaxSize())
        end)
        log("SIZE_SPAWN type=" .. tostring(animalType)
            .. " size=" .. tostring(size)
            .. " original=" .. tostring(original)
            .. " min=" .. tostring(minSize)
            .. " max=" .. tostring(maxSize))
    end

    local modData = nil
    pcall(function() modData = wolf:getModData() end)
    if modData then
        modData.wolfPredatorSpawned = true
        modData.wolfPredatorDeathCounted = nil
        modData.wolfPredatorNextAttackMs = 0
        modData.wolfPredatorNextPackAlertMs = 0
        modData.wpHomeX = spawnData.x
        modData.wpHomeY = spawnData.y
        modData.wpHomeZ = spawnData.z
        modData.wpNextWanderMs = 0
    end

    pcall(function() wolf:setVariable("currentAnimalWolf", true) end)
    pcall(function() wolf:setVariable("wolfPredator", true) end)

    local key = wolfUniqueKey(wolf)
    WolfPredatorSpawn.state.activeWolves[key] = { wolf = wolf, spawnTime = WolfPredatorSpawn.worldHours() }
    WolfPredatorSpawn.state.activeWolfCount = (WolfPredatorSpawn.state.activeWolfCount or 0) + 1
    WolfPredatorSpawn.state.loadedWolfCount = (WolfPredatorSpawn.state.loadedWolfCount or 0) + 1
    local sectorKey = WolfPredatorSpawn.zoneKeyFromXY(spawnData.x, spawnData.y)
    WolfPredatorSpawn.state.loadedWolfSectorCounts[sectorKey] = (WolfPredatorSpawn.state.loadedWolfSectorCounts[sectorKey] or 0) + 1
    log(string.format("spawned %s at %d,%d,%d preferPup=%s requestedType=%s", animalType, spawnData.x, spawnData.y, spawnData.z, tostring(preferPup), tostring(requestedType)))
    return wolf
end

function WolfPredatorSpawn.trySpawnWolfPack(player, bypassZoneWeight, forceMode)
    local px, py, pz = player:getX(), player:getY(), player:getZ()
    local chance = getSpawnChance(player)
    log(string.format("spawn attempt at player=(%.1f, %.1f, %.1f) chance=%.2f moved=%.1f", px, py, pz, chance, getPlayerMovement(player)))

    local validationContext = buildSpawnValidationContext(forceMode == true)
    if WolfPredatorSpawn.config.debugLogEveryCheck then
        WolfPredatorSpawn.state.spawnDebugSequence = (WolfPredatorSpawn.state.spawnDebugSequence or 0) + 1
        validationContext.debugId = WolfPredatorSpawn.state.spawnDebugSequence
        log("SPAWN_BEGIN id=" .. tostring(validationContext.debugId) .. " diagnostics=" .. SPAWN_DEBUG_REVISION
            .. " player=" .. playerUniqueKey(player)
            .. " position=" .. string.format("(%.2f,%.2f,%.2f)", px, py, pz)
            .. " client=" .. tostring(wpIsClient()) .. " server=" .. tostring(wpIsServer())
            .. " forced=" .. tostring(forceMode == true) .. " bypassZone=" .. tostring(bypassZoneWeight == true))
    end
    -- Explicit debug/admin force still rejects interiors and nearby-player tiles,
    -- but ignores the extra safehouse buffer so testing from a base is possible.
    local validationOptions = nil
    if forceMode then
        validationOptions = {
            safehouseBuffer = 0,
            allowAdjacentSector = true,
            expandedSearch = true,
            searchMaxDistance = math.max(60,
                math.ceil(WolfPredatorSpawn.config.minDistanceFromAnyPlayer or 0) + 12),
        }
    end
    local spawnX, spawnY, spawnZ = findSpawnCoordinates(px, py, pz, WolfPredatorSpawn.config.minSpawnDistance, WolfPredatorSpawn.config.maxSpawnDistance, validationContext, validationOptions)
    if not spawnX then
        log("spawn failed: no valid coordinates")
        return false
    end

    -- The zone weight is one acceptance roll for the chosen geometrically-valid
    -- pack center. It is never re-rolled across the 260 coordinate attempts or
    -- for individual pack members.
    if bypassZoneWeight ~= true then
        local centerSquare = getCell() and getCell():getGridSquare(spawnX, spawnY, spawnZ) or nil
        local zoneWeight = math.max(0, math.min(100, getZoneWeightForSquare(centerSquare)))
        local zoneRoll = ZombRand(1000) / 10.0
        if validationContext.debugId then
            log("SPAWN_ZONE id=" .. tostring(validationContext.debugId)
                .. " weight=" .. tostring(zoneWeight) .. " roll=" .. tostring(zoneRoll))
        end
        if zoneRoll >= zoneWeight then
            log(string.format("spawn blocked: zone roll %.1f >= %.1f", zoneRoll, zoneWeight))
            return false
        end
    end

    local packMin = math.max(1, tonumber(WolfPredatorSpawn.config.packSizeMin) or 1)
    local packMax = math.max(packMin, tonumber(WolfPredatorSpawn.config.packSizeMax) or packMin)
    local requested = packMin + ZombRand(math.max(1, packMax - packMin + 1))
    local globalRemaining, sectorRemaining = nil, nil
    if forceMode then
        globalRemaining = requested
        sectorRemaining = requested
    else
        globalRemaining = math.max(0, (tonumber(WolfPredatorSpawn.config.maxWolvesLoadedGlobal) or 0) - countLoadedWolvesGlobal())
        sectorRemaining = math.max(0, (tonumber(WolfPredatorSpawn.config.maxWolvesPerSector) or 0) - countActiveWolvesInPlayerSector(player))
    end
    local packSize = math.min(requested, globalRemaining, sectorRemaining)
    if packSize < 1 then
        log("spawn blocked at selected square: cap loadedRemaining=" .. tostring(globalRemaining) .. " sectorRemaining=" .. tostring(sectorRemaining))
        return false
    end

    -- Validate every member tile; a valid pack center alone is not enough.
    local cell = getCell()
    local locations, used = {}, {}
    local memberDebug = newSpawnSearchDebug(validationContext, "members")
    local packSectorKey = WolfPredatorSpawn.zoneKeyFromXY(spawnX, spawnY)
    for i = 1, packSize do
        local found = nil
        for attempt = 1, 30 do
            local x = spawnX + ZombRand(7) - 3
            local y = spawnY + ZombRand(7) - 3
            local key = tostring(x) .. ":" .. tostring(y) .. ":" .. tostring(spawnZ)
            local square = cell and cell:getGridSquare(x, y, spawnZ) or nil
            local valid, reason = isValidSpawnLocation(square, validationContext, validationOptions)
            if valid and not used[key] and WolfPredatorSpawn.zoneKeyFromXY(x, y) == packSectorKey then
                if memberDebug then recordSpawnSearchDebug(memberDebug, square, "ok", x, y, spawnZ) end
                found = { x = x, y = y, z = spawnZ }
                used[key] = true
                break
            end
            if memberDebug then
                if valid then reason = used[key] and "duplicate" or "pack_sector" end
                recordSpawnSearchDebug(memberDebug, square, reason, x, y, spawnZ)
            end
        end
        if not found then break end
        locations[#locations + 1] = found
    end
    finishSpawnSearchDebug(memberDebug, "selected_" .. tostring(#locations) .. "_of_" .. tostring(packSize))
    if #locations < 1 then
        log("spawn failed: could not find one valid pack-member square")
        return false
    end

    local zoneFactor, zoneDepletion = WolfPredatorSpawn.getZoneSpawnFactorForXY(spawnX, spawnY)
    local repopulating = zoneDepletion > 0.001 and WolfPredatorSpawn.config.replenishAsPups == true
    local packPrefersPups = WolfPredatorSpawn.shouldSpawnReplenishPupForDepletion(zoneDepletion)
    log(string.format("pack selected requested=%d actual=%d spawn=(%d,%d,%d) zoneFactor=%.2f depletion=%.2f replenishPups=%s packPrefersPups=%s", requested, #locations, spawnX, spawnY, spawnZ, zoneFactor, zoneDepletion, tostring(repopulating), tostring(packPrefersPups)))

    local spawnedCount = 0
    for i = 1, #locations do
        local spawned = spawnSingleWolf(locations[i], repopulating and packPrefersPups)
        if spawned then
            spawnedCount = spawnedCount + 1
        else
            log(string.format("wolf %d/%d failed to spawn", i, #locations))
        end
    end
    return spawnedCount > 0
end


local function spawnPackInternal(player, reason, registryFresh, bypassZoneWeight, forceMode)
    if not player then
        log("force spawn aborted: no player")
        return false
    end
    if not registryFresh then refreshLoadedWolfRegistry() end
    if not forceMode then
        if countLoadedWolvesGlobal() >= WolfPredatorSpawn.config.maxWolvesLoadedGlobal then
            log("spawn blocked: loaded-global hard cap")
            return false
        end
        if countActiveWolvesInPlayerSector(player) >= WolfPredatorSpawn.config.maxWolvesPerSector then
            log("spawn blocked: sector hard cap")
            return false
        end
    end
    local name = playerUniqueKey(player)
    log("pack spawn requested by " .. tostring(name) .. (reason and (" reason=" .. tostring(reason)) or ""))
    local ok = WolfPredatorSpawn.trySpawnWolfPack(player, bypassZoneWeight, forceMode)
    if ok then recordSuccessfulSpawn(player) end
    log("pack spawn result=" .. tostring(ok) .. " forced=" .. tostring(forceMode == true)
        .. " reason=" .. tostring(reason))
    return ok
end

function WolfPredatorSpawn.forceSpawnForPlayer(player, reason)
    WolfPredatorSpawn.applySandbox()
    if not isServerAdminOrMod(player) then
        log("force spawn denied: insufficient server-side privilege")
        return false
    end
    return spawnPackInternal(player, reason or "local-admin", false, true, true)
end

local function selectRoundRobinCandidate(candidates)
    if not candidates or #candidates == 0 then return nil end
    local cursor = tonumber(WolfPredatorSpawn.state.roundRobinCursor) or 0
    cursor = (cursor % #candidates) + 1
    WolfPredatorSpawn.state.roundRobinCursor = cursor
    return candidates[cursor]
end

local function onTick()
    if wpIsClient() then return end
    local realMs = nowRealMs()

    if realMs >= (WolfPredatorSpawn.state.nextConfigRefreshMs or 0) then
        WolfPredatorSpawn.applySandbox()
        WolfPredatorSpawn.state.nextConfigRefreshMs = realMs + WolfPredatorSpawn.config.configRefreshIntervalMs
    end
    if WolfPredatorSpawn.config.enabled == false then return end

    local spawnScanDue = realMs >= (WolfPredatorSpawn.state.nextSpawnScanMs or 0)
    local trackingDue = realMs >= (WolfPredatorSpawn.state.nextTrackingMs or 0)
    if trackingDue or spawnScanDue then
        refreshLoadedWolfRegistry()
        if trackingDue then
            WolfPredatorSpawn.state.nextTrackingMs = realMs + WolfPredatorSpawn.config.trackingIntervalMs
        end
    end

    if realMs >= (WolfPredatorSpawn.state.nextZonePruneMs or 0) then
        pruneRecoveredZones()
        WolfPredatorSpawn.state.nextZonePruneMs = realMs + WolfPredatorSpawn.config.zonePruneIntervalMs
    end

    local needsAutomaticCandidates = spawnScanDue and WolfPredatorSpawn.config.autoSpawn == true
    local candidates = needsAutomaticCandidates and getEligiblePlayersForSpawn(false) or nil
    local forceCandidates = WolfPredatorSpawn.state.liveDebugForcePending == true
        and getEligiblePlayersForSpawn(true) or nil

    -- A sandbox toggle is trusted server configuration, not a client command.
    -- It is a real test force: probability, cooldown, terrain weight, caps and
    -- the extra safehouse buffer are bypassed. If map squares are not loaded yet,
    -- keep the request pending and retry at a bounded cadence.
    local forceAttemptDue = realMs >= (WolfPredatorSpawn.state.nextLiveDebugForceAttemptMs or 0)
    if WolfPredatorSpawn.state.liveDebugForcePending and forceAttemptDue and forceCandidates and #forceCandidates > 0 then
        log("live DebugForceSpawn firing")
        local ok = false
        -- One unsuitable player (inside a dense base, near unloaded squares,
        -- etc.) must not block the force request for every connected player.
        for i = 1, #forceCandidates do
            if spawnPackInternal(forceCandidates[i], "live-sandbox-toggle", false, true, true) then
                ok = true
                break
            end
        end
        if ok then
            WolfPredatorSpawn.state.liveDebugForcePending = false
            WolfPredatorSpawn.state.nextLiveDebugForceAttemptMs = 0
        else
            WolfPredatorSpawn.state.nextLiveDebugForceAttemptMs = realMs + WolfPredatorSpawn.config.debugForceRetryMs
            log("live DebugForceSpawn remains pending after failed attempt")
        end
    end

    if WolfPredatorSpawn.config.autoSpawn == false then
        if spawnScanDue then
            WolfPredatorSpawn.state.nextSpawnScanMs = realMs + WolfPredatorSpawn.config.spawnScanIntervalMs
        end
        return
    end
    if not spawnScanDue then return end
    WolfPredatorSpawn.state.nextSpawnScanMs = realMs + WolfPredatorSpawn.config.spawnScanIntervalMs
    if not candidates or #candidates == 0 then
        log("SPAWN_WAIT no eligible automatic players (alive, not ghost/invisible)")
        return
    end

    -- [KentuckyExpress] One automatic roll per eligible player per 10 in-game
    -- minutes, like natural bear spawns. The 5 s scan keeps running for
    -- tracking; only the roll is gated. Caps (global, sector) still bound the
    -- total. SpawnChance stays a per-hour percentage: each roll uses a sixth
    -- of it. worldHour below is the 10-minute slot number (hours * 6).
    local worldHour = math.floor(WolfPredatorSpawn.worldHours() * 6)
    if WolfPredatorSpawn.state.lastRollWorldHour == worldHour then return end
    WolfPredatorSpawn.state.lastRollWorldHour = worldHour

    -- Rotate the starting player each hour so caps do not always favour the
    -- same connection order.
    local count = #candidates
    selectRoundRobinCandidate(candidates)
    local offset = tonumber(WolfPredatorSpawn.state.roundRobinCursor) or 1
    local registryFresh = true
    for n = 0, count - 1 do
        local player = candidates[((offset - 1 + n) % count) + 1]
        if not registryFresh then refreshLoadedWolfRegistry() registryFresh = true end
        updatePlayerMovement(player)
        local chance = getSpawnChance(player) / 6
        if WolfPredatorSpawn.config.debugLogEveryCheck then
            log(string.format("scan player=%s moved=%.1f loaded=%d tracked=%d auto=%s chance=%.2f", playerUniqueKey(player), getPlayerMovement(player), countLoadedWolvesGlobal(), WolfPredatorSpawn.state.activeWolfCount, tostring(WolfPredatorSpawn.config.autoSpawn), chance))
        end
        if not canSpawn(player) then
            log("10min roll skipped slot=" .. tostring(worldHour) .. " player=" .. tostring(playerUniqueKey(player)) .. " (blocked)")
        else
            local automaticRoll = ZombRandFloat(0, 1)
            if automaticRoll >= chance then
                log(string.format("10min roll slot=%s player=%s roll=%.3f chance=%.3f result=miss", tostring(worldHour), tostring(playerUniqueKey(player)), automaticRoll, chance))
            else
                log(string.format("10min roll slot=%s player=%s roll=%.3f chance=%.3f result=spawn",
                    tostring(worldHour), tostring(playerUniqueKey(player)), automaticRoll, chance))
                spawnPackInternal(player, "automatic", true, false, false)
                registryFresh = false
            end
        end
    end
end

-- B42.20.3 IsoAnimal exposes remove(), which performs the animal-specific
-- cleanup. Do not manually mutate cell/square collections or kill the animal:
-- those paths can leave manager/proxy state behind or create an admin corpse.
local function removeWolfFromWorld(wolf)
    if not wolf then return false end
    local ok, err = pcall(function() wolf:remove() end)
    if not ok then log("IsoAnimal.remove failed: " .. tostring(err)) end
    return ok
end

local function adminClearWolvesNear(x, y, z, radius, requesterName)
    x, y, z = tonumber(x) or 0, tonumber(y) or 0, tonumber(z) or 0
    radius = math.max(1, math.min(200, tonumber(radius) or 100))
    -- Scan the real loaded-animal collection. The registry is a performance
    -- cache and must never decide which world objects an admin can remove.
    local targets = {}
    local animals = getLoadedAnimals()
    if animals then
        for i = 0, animals:size() - 1 do
            local wolf = animals:get(i)
            if isValidWolf(wolf) then
                local wx, wy, wz = nil, nil, nil
                local ok = pcall(function() wx, wy, wz = wolf:getX(), wolf:getY(), wolf:getZ() end)
                if ok and wx and math.floor(wz or 0) == math.floor(z) then
                    local dx, dy = wx - x, wy - y
                    if math.sqrt(dx * dx + dy * dy) <= radius then
                        targets[#targets + 1] = wolf
                    end
                end
            end
        end
    end

    local removed = 0
    for i = 1, #targets do
        local wolf = targets[i]
        if removeWolfFromWorld(wolf) then removed = removed + 1 end
    end
    refreshLoadedWolfRegistry()

    log("admin clear wolves by=" .. tostring(requesterName) .. " center=(" .. tostring(x) .. "," .. tostring(y) .. "," .. tostring(z) .. ") radius=" .. tostring(radius) .. " removed=" .. tostring(removed))
    return removed
end

-- Shared entry point: server command processing uses the same implementation;
-- pure SP invokes it directly because it has no network command receiver.
function WolfPredatorSpawn.clearWolvesNear(x, y, z, radius, requesterName)
    return adminClearWolvesNear(x, y, z, radius, requesterName)
end

local function adminClearAllLoadedWolves(requesterName)
    local targets = {}
    local animals = getLoadedAnimals()
    if animals then
        for i = 0, animals:size() - 1 do
            local wolf = animals:get(i)
            if isValidWolf(wolf) then targets[#targets + 1] = wolf end
        end
    end
    local removed = 0
    for i = 1, #targets do
        if removeWolfFromWorld(targets[i]) then removed = removed + 1 end
    end
    refreshLoadedWolfRegistry()
    log("admin clear all loaded wolves by=" .. tostring(requesterName)
        .. " removed=" .. tostring(removed))
    return removed
end

function WolfPredatorSpawn.clearAllLoadedWolves(requesterName)
    return adminClearAllLoadedWolves(requesterName)
end

-- [KentuckyExpress] Admin test spawn at an exact tile from the shared admin
-- menu. pack=false spawns one adult; pack=true spawns a sandbox-sized pack
-- (PackMin~PackMax) spread over free tiles within 3 of the clicked tile.
-- Caps, zone weight and spawn-distance rules are intentionally bypassed.
local function adminSpawnWolvesAt(x, y, z, pack, requesterName)
    x, y, z = math.floor(tonumber(x) or 0), math.floor(tonumber(y) or 0), math.floor(tonumber(z) or 0)
    WolfPredatorSpawn.applySandbox()
    local count = 1
    if pack then
        local packMin = math.max(1, tonumber(WolfPredatorSpawn.config.packSizeMin) or 1)
        local packMax = math.max(packMin, tonumber(WolfPredatorSpawn.config.packSizeMax) or packMin)
        count = packMin + ZombRand(packMax - packMin + 1)
    end

    local cell = getCell()
    local locations, used = {}, {}
    local function tryAdd(tx, ty)
        local key = tostring(tx) .. ":" .. tostring(ty)
        if used[key] then return false end
        local square = cell and cell:getGridSquare(tx, ty, z) or nil
        if not square or not square:isFree(false) then return false end
        used[key] = true
        locations[#locations + 1] = { x = tx, y = ty, z = z }
        return true
    end
    tryAdd(x, y)
    for i = 1, count * 30 do
        if #locations >= count then break end
        tryAdd(x + ZombRand(7) - 3, y + ZombRand(7) - 3)
    end
    if #locations < 1 then
        -- Clicked tile is blocked and nothing nearby was free: still honor the
        -- admin request on the clicked tile so the test is never a silent no-op.
        locations[1] = { x = x, y = y, z = z }
    end

    local spawned = 0
    for i = 1, #locations do
        if spawnSingleWolf(locations[i], false) then spawned = spawned + 1 end
    end
    log(string.format("admin spawn at %d,%d,%d by=%s pack=%s requested=%d tiles=%d spawned=%d",
        x, y, z, tostring(requesterName), tostring(pack == true), count, #locations, spawned))
    return spawned
end

local function commandAllowed(player, command, intervalMs)
    local key = playerUniqueKey(player) .. ":" .. tostring(command)
    local now = nowRealMs()
    local last = tonumber(WolfPredatorSpawn.state.commandRateLimits[key]) or -999999999
    if now - last < intervalMs then
        log(tostring(command) .. " denied: rate limit for " .. playerUniqueKey(player))
        return false
    end
    WolfPredatorSpawn.state.commandRateLimits[key] = now
    return true
end

local function onClientCommand(module, command, playerObj, args)
    if module ~= "WolfPredator" then return end
    if command == "AdminClearWolves" then
        if not isServerAdminOrMod(playerObj) then
            log("AdminClearWolves denied: insufficient access level")
            return
        end
        if not commandAllowed(playerObj, command, 1000) then return end
        args = args or {}
        local removed = adminClearWolvesNear(args.x, args.y, args.z, args.radius, playerUniqueKey(playerObj))
        pcall(function() playerObj:Say("Lobos eliminados: " .. tostring(removed)) end)
        return
    end
    if command == "AdminClearAllLoadedWolves" then
        if not isServerAdminOrMod(playerObj) then
            log("AdminClearAllLoadedWolves denied: insufficient access level")
            return
        end
        if not commandAllowed(playerObj, command, 2000) then return end
        local removed = adminClearAllLoadedWolves(playerUniqueKey(playerObj))
        pcall(function() playerObj:Say("Loaded wolves removed: " .. tostring(removed)) end)
        return
    end
    if command == "AdminSpawnAt" then
        if not isServerAdminOrMod(playerObj) then
            log("AdminSpawnAt denied: insufficient access level")
            return
        end
        if not commandAllowed(playerObj, command, 500) then return end
        args = args or {}
        if args.x == nil or args.y == nil then
            log("AdminSpawnAt ignored: missing coordinates")
            return
        end
        adminSpawnWolvesAt(args.x, args.y, args.z, args.pack == true, playerUniqueKey(playerObj))
        return
    end
    if command == "RefreshConfig" then
        if not isServerAdminOrMod(playerObj) then
            log("RefreshConfig denied: insufficient access level")
            return
        end
        if not commandAllowed(playerObj, command, 5000) then return end
        WolfPredatorSpawn.applySandbox()
        log("refresh requested by client command")
        return
    end
    if command == "SpawnStatus" then
        if not isServerAdminOrMod(playerObj) then
            log("SpawnStatus denied: insufficient access level")
            return
        end
        if not commandAllowed(playerObj, command, 2000) then return end
        WolfPredatorSpawn.applySandbox()
        refreshLoadedWolfRegistry()
        local zoneFactor, zoneDepletion = 1.0, 0.0
        if playerObj then pcall(function() zoneFactor, zoneDepletion = WolfPredatorSpawn.getZoneSpawnFactorForXY(playerObj:getX(), playerObj:getY()) end) end
        log("spawn status loaded=" .. tostring(countLoadedWolvesGlobal()) ..
            " tracked=" .. tostring(WolfPredatorSpawn.state.activeWolfCount) ..
            " auto=" .. tostring(WolfPredatorSpawn.config.autoSpawn) ..
            " chance=" .. string.format('%.2f', getSpawnChance(playerObj)) ..
            " zoneFactor=" .. string.format('%.2f', zoneFactor) ..
            " depletion=" .. string.format('%.2f', zoneDepletion) ..
            " pack=" .. tostring(WolfPredatorSpawn.config.packSizeMin) .. "-" .. tostring(WolfPredatorSpawn.config.packSizeMax))
        return
    end
    if command == "ForceSpawn" then
        if not isServerAdminOrMod(playerObj) then
            log("ForceSpawn denied: insufficient access level")
            return
        end
        if not commandAllowed(playerObj, command, 10000) then return end
        WolfPredatorSpawn.forceSpawnForPlayer(playerObj, "client-command")
    end
end

local function onCharacterDeath(character)
    if wpIsClient() then return end
    registerWolfDeathOnce(character)
end



if Events.OnInitGlobalModData and (not isClient or not isClient()) then
    Events.OnInitGlobalModData.Add(WolfPredatorSpawn.onInitGlobalModData)
end

Events.OnGameStart.Add(function()
    WolfPredatorSpawn.initialize()
    log("topology client=" .. tostring(wpIsClient()) .. " server=" .. tostring(wpIsServer()) .. " pureSP=" .. tostring(wpIsPureSP()))

    if wpIsClient() then
        return
    end
end)

if wpIsServer() then
    Events.OnClientCommand.Add(onClientCommand)
end

if Events.OnCharacterDeath and (not isClient or not isClient()) then
    Events.OnCharacterDeath.Add(onCharacterDeath)
end

Events.OnTick.Add(onTick)

log("spawn system loaded: configurable wild pack spawning")

return WolfPredatorSpawn
