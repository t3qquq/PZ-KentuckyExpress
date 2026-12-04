-- Crazy Bear 0.9 goal-selection contract.
--
-- This module owns stimulus normalization and comparison only.  Sensing still
-- discovers engine objects and BearMod_Behaviour still performs state/action
-- transitions.  Keeping evaluation here prevents player, zombie, prey and
-- sound branches from growing independent priority rules again.

require "BearMod_Config"

BearMod = BearMod or {}
BearMod.Goals = BearMod.Goals or {}

BearMod.Goals.KindBaseScore = BearMod.Goals.KindBaseScore or {
    PLAYER = 120,
    ZOMBIE = 110,
    ANIMAL = 70,
    FOOD = 45,
    SOUND = 30,
}
BearMod.Goals.DistancePenalty = BearMod.Goals.DistancePenalty or {
    PLAYER = 4.0,
    ZOMBIE = 4.0,
    ANIMAL = 2.0,
    FOOD = 1.0,
    SOUND = 1.0,
}
BearMod.Goals.DIRECT_THREAT_RADIUS =
    BearMod.Goals.DIRECT_THREAT_RADIUS or 4.5
BearMod.Goals.SWITCH_MARGIN = BearMod.Goals.SWITCH_MARGIN or 12
BearMod.Goals.DEFAULT_LOCK_MS = BearMod.Goals.DEFAULT_LOCK_MS or 1500
BearMod.Goals.HUNGER_FOOD_THRESHOLD =
    BearMod.Goals.HUNGER_FOOD_THRESHOLD or 40

function BearMod.Goals.hungerModifier(kind, hunger)
    hunger = math.max(0, math.min(100, tonumber(hunger) or 0))
    local need = math.max(0, hunger - BearMod.Goals.HUNGER_FOOD_THRESHOLD)
    if kind == "ANIMAL" then return need * 0.8 end
    if kind == "FOOD" then return need * 0.6 end
    return 0
end

local function stableSourceId(source)
    if not source then return nil end
    local value
    pcall(function()
        if source.getOnlineID then value = source:getOnlineID() end
    end)
    if tonumber(value) and tonumber(value) >= 0 then
        return "online:" .. tostring(value)
    end
    value = nil
    pcall(function()
        if source.getAnimalID then value = source:getAnimalID() end
    end)
    if tonumber(value) and tonumber(value) >= 0 then
        return "animal:" .. tostring(value)
    end
    value = nil
    pcall(function()
        if source.getID then value = source:getID() end
    end)
    if value ~= nil then return "object:" .. tostring(value) end
    return nil
end

function BearMod.Goals.stimulus(kind, meaning, source, distance, strength,
        now, options)
    options = options or {}
    kind = string.upper(tostring(kind or "UNKNOWN"))
    distance = math.max(0, tonumber(distance) or 0)
    strength = tonumber(strength) or 0
    local x, y, z = options.x, options.y, options.z
    if source and source.getX and source.getY and source.getZ then
        pcall(function()
            x, y, z = source:getX(), source:getY(), source:getZ()
        end)
    end
    local base = tonumber(BearMod.Goals.KindBaseScore[kind]) or 0
    local penalty = tonumber(BearMod.Goals.DistancePenalty[kind]) or 1
    local needModifier = tonumber(options.needModifier)
        or BearMod.Goals.hungerModifier(kind, options.hunger)
    local conditionModifier = tonumber(options.conditionModifier) or 0
    local failurePenalty = math.max(0,
        tonumber(options.failurePenalty) or 0)
    local adaptationPenalty = math.max(0,
        tonumber(options.adaptationPenalty) or 0)
    local suppressed = options.suppressed == true
    local score = base + strength + needModifier + conditionModifier
        - failurePenalty - adaptationPenalty - distance * penalty
    if options.recentAttacker then score = score + 80 end
    if options.currentTarget then score = score + 10 end
    local direct = options.directThreat == true
        or ((kind == "PLAYER" or kind == "ZOMBIE")
            and distance <= BearMod.Goals.DIRECT_THREAT_RADIUS)
    if direct then score = score + 60 end
    return {
        kind = kind,
        meaning = meaning or "TARGET",
        source = source,
        sourceId = options.sourceId or stableSourceId(source),
        observedX = x,
        observedY = y,
        observedZ = z,
        distance = distance,
        strength = strength,
        confidence = tonumber(options.confidence) or 1,
        observedAt = now,
        expiresAt = options.expiresAt,
        directThreat = direct,
        needModifier = needModifier,
        conditionModifier = conditionModifier,
        failurePenalty = failurePenalty,
        adaptationPenalty = adaptationPenalty,
        lockMultiplier = math.max(0.25,
            tonumber(options.lockMultiplier) or 1),
        suppressed = suppressed,
        score = score,
    }
end

local function better(left, right)
    if not left then return right end
    if not right then return left end
    if left.directThreat ~= right.directThreat then
        return left.directThreat and left or right
    end
    if left.score ~= right.score then
        return left.score > right.score and left or right
    end
    if left.distance ~= right.distance then
        return left.distance < right.distance and left or right
    end
    return tostring(left.sourceId or "") <= tostring(right.sourceId or "")
        and left or right
end

local function eligible(candidate, now)
    if not candidate or candidate.suppressed then return false end
    if candidate.expiresAt and now and now >= candidate.expiresAt then
        return false
    end
    return (tonumber(candidate.confidence) or 0) > 0
end

function BearMod.Goals.best(candidates, now)
    local selected
    for i = 1, #(candidates or {}) do
        local candidate = candidates[i]
        if eligible(candidate, now) then
            selected = better(selected, candidate)
        end
    end
    return selected
end

-- Locks prevent ordinary score jitter from changing a target every scan.
-- A close direct threat is allowed to override a non-direct locked target.
function BearMod.Goals.choose(ai, candidates, now)
    local selected = BearMod.Goals.best(candidates, now)
    if not selected then return nil end
    local goal = ai and ai.goal
    if not goal or not goal.target then return selected end

    local current
    for i = 1, #candidates do
        if eligible(candidates[i], now)
                and candidates[i].source == goal.target then
            current = candidates[i]
            break
        end
    end
    if not current then return selected end
    if selected.source == current.source then return current end
    if selected.directThreat and not current.directThreat then return selected end
    if now < (tonumber(goal.lockedUntil) or 0) then return current end
    if selected.score < current.score + BearMod.Goals.SWITCH_MARGIN then
        return current
    end
    return selected
end

function BearMod.Goals.commit(ai, stimulus, now, goalType, lockMs)
    if not ai or not stimulus then return stimulus end
    ai.goal = ai.goal or {}
    local targetChanged = ai.goal.target ~= stimulus.source
    ai.goal.type = goalType or ai.goal.type or "COMBAT"
    ai.goal.target = stimulus.source
    ai.goal.targetId = stimulus.sourceId
    ai.goal.score = stimulus.score or 0
    ai.goal.lastValidAt = now
    -- Refreshing the same observation must not create an endless sliding
    -- lock.  The lock starts when a target is acquired and is allowed to
    -- expire so a clearly better target can win by SWITCH_MARGIN.
    if targetChanged or ai.goal.acquiredAt == nil then
        ai.goal.acquiredAt = now
        local duration = tonumber(lockMs) or BearMod.Goals.DEFAULT_LOCK_MS
        ai.goal.lockedUntil = now + duration
            * math.max(0.25, tonumber(stimulus.lockMultiplier) or 1)
    end
    ai.goal.stimulus = stimulus
    ai.goalLockedUntil = ai.goal.lockedUntil
    return stimulus
end

function BearMod.Goals.visibleThreat(ai, player, playerDistance, zombie,
        zombieDistance, now, currentTarget, currentDistance, currentKind,
        playerStrength, currentStrength)
    local candidates = {}
    if player then
        candidates[#candidates + 1] = BearMod.Goals.stimulus(
            "PLAYER", "THREAT", player, playerDistance,
            tonumber(playerStrength) or 0, now,
            { currentTarget = ai and ai.target == player })
    end
    if zombie then
        candidates[#candidates + 1] = BearMod.Goals.stimulus(
            "ZOMBIE", "THREAT", zombie, zombieDistance, 0, now,
            { currentTarget = ai and ai.target == zombie })
    end
    -- nearestVisibleZombie() returns only one zombie.  During ALERT the
    -- already-committed target can therefore disappear from the candidate
    -- list even though it is still visible, bypassing both the target bonus
    -- and SWITCH_MARGIN.  Include it explicitly so a retarget is a scored
    -- decision rather than an accidental consequence of nearest-only input.
    if currentTarget and currentTarget ~= player and currentTarget ~= zombie then
        candidates[#candidates + 1] = BearMod.Goals.stimulus(
            currentKind or "ZOMBIE", "THREAT", currentTarget,
            currentDistance, tonumber(currentStrength) or 0, now,
            { currentTarget = true })
    end
    return BearMod.Goals.choose(ai, candidates, now)
end

return BearMod.Goals
