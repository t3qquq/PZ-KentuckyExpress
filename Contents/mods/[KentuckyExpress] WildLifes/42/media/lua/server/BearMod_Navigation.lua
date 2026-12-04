-- Shared server-side movement/navigation contracts for Crazy Bear 0.9.
--
-- Keep this file free of behaviour update loops.  BearMod_Behaviour owns the
-- current lifecycle while navigation is extracted incrementally.  Defaults
-- are assigned only once so hot reloads and future sandbox overrides are not
-- silently replaced.

require "BearMod_Config"

BearMod = BearMod or {}
BearMod.Navigation = BearMod.Navigation or {}
BearMod.Movement = BearMod.Movement or {}
BearMod.Pathing = BearMod.Pathing or {}

-- Navigation is loaded before Behaviour installs Clock. Resolve at call time;
-- without a clock yet, keep gameplay deadlines stationary, never wall-clock.
function BearMod.Navigation.gameplayNow(now)
    if tonumber(now) then return tonumber(now) end
    if BearMod.Clock and BearMod.Clock.now then return BearMod.Clock.now() end
    return 0
end

BearMod.Movement.Result = BearMod.Movement.Result or {
    MOVED = "MOVED",
    ARRIVED = "ARRIVED",
    BROKE_THROUGH = "BROKE_THROUGH",
    DAMAGED_OBSTACLE = "DAMAGED_OBSTACLE",
    NEED_DETOUR = "NEED_DETOUR",
    NEED_REPLAN = "NEED_REPLAN",
    UNREACHABLE = "UNREACHABLE",
    STUCK = "STUCK",
    EXPIRED = "EXPIRED",
}

BearMod.Navigation.FailureReason = BearMod.Navigation.FailureReason or {
    NO_ROUTE = "NO_ROUTE",
    BUILDING_BLOCKED = "BUILDING_BLOCKED",
    DESTRUCTIBLE_BLOCKED = "DESTRUCTIBLE_BLOCKED",
    DYNAMIC_BLOCKED = "DYNAMIC_BLOCKED",
    DESTINATION_INVALID = "DESTINATION_INVALID",
    CHUNK_UNAVAILABLE = "CHUNK_UNAVAILABLE",
    STUCK = "STUCK",
}

BearMod.Navigation.SEARCH_FINAL_APPROACH_RADIUS =
    BearMod.Navigation.SEARCH_FINAL_APPROACH_RADIUS or 4
BearMod.Navigation.SEARCH_SEGMENT_APPROACH_RADIUS =
    BearMod.Navigation.SEARCH_SEGMENT_APPROACH_RADIUS or 2
BearMod.Navigation.SEARCH_MAX_FAILURES =
    BearMod.Navigation.SEARCH_MAX_FAILURES or 2
BearMod.Navigation.FAILURE_MEMORY_MAX =
    BearMod.Navigation.FAILURE_MEMORY_MAX or 64
BearMod.Navigation.SEARCH_FAILURE_TTL_MS =
    BearMod.Navigation.SEARCH_FAILURE_TTL_MS or {
        NO_ROUTE = 10000,
        BUILDING_BLOCKED = 120000,
        DESTRUCTIBLE_BLOCKED = 5000,
        DYNAMIC_BLOCKED = 4000,
        DESTINATION_INVALID = 30000,
        CHUNK_UNAVAILABLE = 3000,
        STUCK = 6000,
    }
BearMod.Navigation.StimulusOutcome = BearMod.Navigation.StimulusOutcome or {
    EXPLAINED = "EXPLAINED",
    CLEARED = "CLEARED",
}
BearMod.Navigation.STIMULUS_RESULT_TTL_MS =
    BearMod.Navigation.STIMULUS_RESULT_TTL_MS or {
        -- A fixed appliance refreshes this while it keeps emitting sound. Once
        -- it becomes quiet, a later activation can attract the bear again.
        EXPLAINED = 120000,
        -- A transient sound that was investigated without finding a living
        -- source should not immediately pull the bear back to the same place.
        CLEARED = 120000,
    }
BearMod.Navigation.STIMULUS_MEMORY_MAX =
    BearMod.Navigation.STIMULUS_MEMORY_MAX or 64
BearMod.Navigation.BUILDING_FAILURE_MEMORY_MAX =
    BearMod.Navigation.BUILDING_FAILURE_MEMORY_MAX or 32

function BearMod.Navigation.failureKey(kind, stimulusKey, x, y, z)
    if stimulusKey and stimulusKey ~= "" then
        return tostring(kind or "GOAL") .. ":" .. tostring(stimulusKey)
    end
    return string.format("%s:%d:%d:%d", tostring(kind or "GOAL"),
        math.floor(tonumber(x) or 0), math.floor(tonumber(y) or 0),
        math.floor(tonumber(z) or 0))
end

function BearMod.Navigation.isGoalSuppressed(ai, key, now, refresh)
    if not ai or not key then return false end
    local memory = ai.memory
    local failures = memory and memory.failedDestinations
    local failure = failures and failures[key]
    if not failure then return false end
    now = BearMod.Navigation.gameplayNow(now)
    if now >= (failure.retryAfter or 0) then
        -- Keep the expired record as retry history. If the same destination
        -- fails again, rememberGoalFailure applies a bounded backoff instead
        -- of treating every attempt as the first one.
        return false
    end
    if refresh then
        local ttl = BearMod.Navigation.SEARCH_FAILURE_TTL_MS[failure.reason]
            or BearMod.Navigation.SEARCH_FAILURE_TTL_MS.NO_ROUTE
        failure.lastObservedAt = now
        failure.retryAfter = now + ttl
    end
    return true, failure
end

function BearMod.Navigation.rememberGoalFailure(ai, key, reason, now,
        approachX, approachY)
    if not ai or not key then return nil end
    now = BearMod.Navigation.gameplayNow(now)
    ai.memory = ai.memory or {}
    ai.memory.failedDestinations = ai.memory.failedDestinations or {}
    local failures = ai.memory.failedDestinations
    local count, oldestKey, oldestAt = 0, nil, math.huge
    for storedKey, stored in pairs(failures) do
        if storedKey ~= key and now - (stored.failedAt or now) > 600000 then
            failures[storedKey] = nil
        else
            count = count + 1
            if storedKey ~= key and (stored.failedAt or now) < oldestAt then
                oldestKey, oldestAt = storedKey, stored.failedAt or now
            end
        end
    end
    if not failures[key] and count >= BearMod.Navigation.FAILURE_MEMORY_MAX and oldestKey then
        failures[oldestKey] = nil
    end
    local previous = failures[key]
    local failureCount = (previous and previous.failureCount or 0) + 1
    local ttl = BearMod.Navigation.SEARCH_FAILURE_TTL_MS[reason]
        or BearMod.Navigation.SEARCH_FAILURE_TTL_MS.NO_ROUTE
    -- Navigation failure is not a permanent conclusion: a door can open or a
    -- dynamic obstruction can move. Retry at 1x, 2x, then at most 4x TTL.
    ttl = ttl * math.min(4, 2 ^ math.max(0, failureCount - 1))
    local failure = {
        key = key,
        reason = reason or BearMod.Navigation.FailureReason.NO_ROUTE,
        failureCount = failureCount,
        failedAt = now,
        retryAfter = now + ttl,
        lastApproachX = approachX,
        lastApproachY = approachY,
    }
    failures[key] = failure
    return failure
end

-- Building sound memory deliberately uses the live IsoBuilding object as the
-- Lua table key. Every loaded square in one building returns the same object,
-- so televisions and appliances at different coordinates share one retry
-- window without guessing a building from nearby tile coordinates. This is
-- runtime-only AI memory; if the building unloads, forgetting it is safe.
-- Session-local IDs use the same object identity as failure-memory keys.
-- Avoid invoking Java toString or probing undocumented building methods.
function BearMod.Navigation.debugBuildingId(building)
    if not building then return "none" end
    BearMod.Navigation.debugBuildings = BearMod.Navigation.debugBuildings
        or setmetatable({}, { __mode = "k" })
    local ids = BearMod.Navigation.debugBuildings
    if not ids[building] then
        BearMod.Navigation.debugBuildingSerial =
            (BearMod.Navigation.debugBuildingSerial or 0) + 1
        ids[building] = "building-" .. tostring(BearMod.Navigation.debugBuildingSerial)
    end
    return ids[building]
end

function BearMod.Navigation.isBuildingSuppressed(ai, building, now, context)
    if not ai or not building then return false end
    local memory = ai.memory
    local failures = memory and memory.failedBuildings
    local failure = failures and failures[building]
    if not failure then return false end
    now = BearMod.Navigation.gameplayNow(now)
    if now >= (failure.retryAfter or 0) then return false end
    if BearMod.isDebug and BearMod.isDebug("AI_STATE") then
        local realNow = getTimestampMs()
        if realNow >= (ai.buildingSuppressionLogAt or 0) then
            ai.buildingSuppressionLogAt = realNow + 2000
            print(string.format(
                "BMBUILDINGMEM id=%s phase=suppressed context=%s building=%s remainingMs=%.0f",
                tostring(ai.pathJobOwnerId or "unknown"), context or "sound",
                BearMod.Navigation.debugBuildingId(building), failure.retryAfter-now))
        end
    end
    return true, failure
end

function BearMod.Navigation.rememberBuildingFailure(ai, building, now,
        sourceX, sourceY, sourceZ)
    if not ai or not building then return nil end
    now = BearMod.Navigation.gameplayNow(now)
    ai.memory = ai.memory or {}
    ai.memory.failedBuildings = ai.memory.failedBuildings or {}
    local failures = ai.memory.failedBuildings
    local count, oldestKey, oldestAt = 0, nil, math.huge
    for storedBuilding, stored in pairs(failures) do
        if storedBuilding ~= building
                and now - (stored.failedAt or now) > 600000 then
            failures[storedBuilding] = nil
        else
            count = count + 1
            if storedBuilding ~= building
                    and (stored.failedAt or now) < oldestAt then
                oldestKey, oldestAt = storedBuilding, stored.failedAt or now
            end
        end
    end
    if not failures[building] and count >= BearMod.Navigation.BUILDING_FAILURE_MEMORY_MAX
            and oldestKey then
        failures[oldestKey] = nil
    end
    local previous = failures[building]
    local failureCount = (previous and previous.failureCount or 0) + 1
    local baseTtl = BearMod.Navigation.SEARCH_FAILURE_TTL_MS.BUILDING_BLOCKED
    local ttl = baseTtl * math.min(4, 2 ^ math.max(0, failureCount - 1))
    local failure = {
        reason = BearMod.Navigation.FailureReason.BUILDING_BLOCKED,
        failureCount = failureCount,
        failedAt = now,
        retryAfter = now + ttl,
        sourceX = sourceX,
        sourceY = sourceY,
        sourceZ = sourceZ,
    }
    failures[building] = failure
    return failure
end

function BearMod.Navigation.clearBuildingFailure(ai, building)
    local failures = ai and ai.memory and ai.memory.failedBuildings
    if not failures or not building then return false end
    if not failures[building] then return false end
    failures[building] = nil
    return true
end

function BearMod.Navigation.isStimulusResolved(ai, key, now, refresh)
    if not ai or not key then return false end
    local memory = ai.memory
    local results = memory and memory.resolvedStimuli
    local result = results and results[key]
    if not result then return false end
    now = BearMod.Navigation.gameplayNow(now)
    if now >= (result.retryAfter or 0) then
        results[key] = nil
        return false
    end
    if refresh then
        local ttl = BearMod.Navigation.STIMULUS_RESULT_TTL_MS[result.outcome]
            or BearMod.Navigation.STIMULUS_RESULT_TTL_MS.CLEARED
        result.lastObservedAt = now
        result.retryAfter = now + ttl
    end
    return true, result
end

function BearMod.Navigation.rememberStimulusResult(ai, key, outcome, now,
        sourceX, sourceY, sourceZ, soundBaseline)
    if not ai or not key then return nil end
    now = BearMod.Navigation.gameplayNow(now)
    outcome = outcome or BearMod.Navigation.StimulusOutcome.CLEARED
    ai.memory = ai.memory or {}
    ai.memory.resolvedStimuli = ai.memory.resolvedStimuli or {}
    local results = ai.memory.resolvedStimuli
    local count, oldestKey, oldestAt = 0, nil, math.huge
    for storedKey, stored in pairs(results) do
        if now >= (stored.retryAfter or 0) then
            results[storedKey] = nil
        else
            count = count + 1
            if (stored.resolvedAt or now) < oldestAt then
                oldestKey, oldestAt = storedKey, stored.resolvedAt or now
            end
        end
    end
    if not results[key] and count >= BearMod.Navigation.STIMULUS_MEMORY_MAX and oldestKey then
        results[oldestKey] = nil
    end
    local ttl = BearMod.Navigation.STIMULUS_RESULT_TTL_MS[outcome]
        or BearMod.Navigation.STIMULUS_RESULT_TTL_MS.CLEARED
    local result = {
        key = key,
        outcome = outcome,
        resolvedAt = now,
        soundBaseline = soundBaseline,
        retryAfter = now + ttl,
        sourceX = sourceX,
        sourceY = sourceY,
        sourceZ = sourceZ,
    }
    results[key] = result
    return result
end

-- Resolve an exact source point to one route endpoint the bear can actually
-- reach. Radius zero preserves an already reachable source. Wider rings are
-- allowed to end across a wall from the source for investigation goals: the
-- bear can inspect an exterior boundary without pretending it entered the
-- room where the sound originated.
function BearMod.Navigation.resolveApproach(bear, sourceX, sourceY, sourceZ,
        maxRadius, maxNodes, allowBreakables, requireSourceEdge)
    if not bear or not bear:getSquare() then
        return nil, nil, nil, nil,
            BearMod.Navigation.FailureReason.DESTINATION_INVALID
    end
    sourceX, sourceY, sourceZ = tonumber(sourceX), tonumber(sourceY),
        tonumber(sourceZ)
    if not sourceX or not sourceY or not sourceZ then
        return nil, nil, nil, nil,
            BearMod.Navigation.FailureReason.DESTINATION_INVALID
    end
    if math.floor(bear:getZ()) ~= math.floor(sourceZ) then
        return nil, nil, nil, nil,
            BearMod.Navigation.FailureReason.NO_ROUTE
    end
    local cell = getCell and getCell()
    if not cell then
        return nil, nil, nil, nil,
            BearMod.Navigation.FailureReason.CHUNK_UNAVAILABLE
    end

    maxRadius = math.max(0, math.floor(tonumber(maxRadius) or 0))
    for radius = 0, maxRadius do
        local path
        if radius == 0 then
            path = BearMod.Pathing.build(bear, sourceX, sourceY, sourceZ,
                nil, maxNodes, allowBreakables, requireSourceEdge)
        else
            path = BearMod.Pathing.build(bear, sourceX, sourceY, sourceZ,
                radius, maxNodes, allowBreakables, requireSourceEdge)
        end
        if path and #path > 0 then
            local endpoint = path[#path]
            return path, endpoint.x, endpoint.y, radius, nil
        end
    end

    local sourceSquare = cell:getGridSquare(
        math.floor(sourceX), math.floor(sourceY), math.floor(sourceZ))
    local reason = sourceSquare
        and BearMod.Navigation.FailureReason.BUILDING_BLOCKED
        or BearMod.Navigation.FailureReason.CHUNK_UNAVAILABLE
    return nil, nil, nil, nil, reason
end

function BearMod.Movement.record(bear, mode, result, dirX, dirY, reason)
    -- Brain is loaded later by BearMod_Behaviour. Resolve it at call time so
    -- the module remains safe in the explicit Config -> Navigation -> Brain
    -- loading order.
    if BearMod.Brain and BearMod.Brain.recordMovement then
        BearMod.Brain.recordMovement(bear, mode, dirX, dirY,
            BearMod.Navigation.gameplayNow(), result, reason)
    end
    return result
end

local defaults = {
    ROAM_PATH_RADIUS = 24,
    ROAM_PATH_MAX_NODES = 1200,
    -- Flee routing runs from the main update thread.  Keep each candidate
    -- deliberately small and spread retries across ticks so a blocked gunshot
    -- escape cannot execute several full 1200-node A* searches in one frame.
    FLEE_PATH_MAX_NODES = 16,
    FLEE_PATH_RETRY_MS = 50,
    FLEE_PATH_MAX_AGE_MS = 900,
    FLEE_SEGMENT_DISTANCE_MIN = 3.0,
    FLEE_SEGMENT_DISTANCE_MAX = 5.0,
    POINT_SEGMENT_RADIUS = 22,
    FALL_STUCK_MS = 6000,
    FALL_MAX_MS = 25000,
    BREAKABLE_STEP_PENALTY = 3.0,
    PURSUIT_REPLAN_MS = 900,
    PURSUIT_FAILED_REPLAN_MS = 5000,
    PURSUIT_PATH_MAX_NODES = 2400,
    PURSUIT_STUCK_MS = 6000,
    PURSUIT_MAX_MS = 20000,
    PURSUIT_PREY_COOLDOWN_MS = 20000,
    PURSUIT_PREY_COOLDOWN_RADIUS = 12.0,
    PURSUIT_RUNWAY = 3.0,
    ROAM_SCENT_SCAN_MS = 4000,
    ROAM_HISTORY_MS = 45000,
    ROAM_HISTORY_MAX = 8,
}

for key, value in pairs(defaults) do
    if BearMod.Pathing[key] == nil then BearMod.Pathing[key] = value end
end

BearMod.Pathing.ROAM_SCENT_RADIUS = BearMod.Pathing.ROAM_SCENT_RADIUS or {
    opportunistic = 18,
    active = 30,
    desperate = 42,
}

BearMod.Pathing.ROAM_PATH_DIRS = BearMod.Pathing.ROAM_PATH_DIRS or {
    { 1, 0, 1.0 }, { -1, 0, 1.0 }, { 0, 1, 1.0 }, { 0, -1, 1.0 },
    { 1, 1, 1.414 }, { 1, -1, 1.414 },
    { -1, 1, 1.414 }, { -1, -1, 1.414 },
}
