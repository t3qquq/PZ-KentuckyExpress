-- Reactions to NEW biological sounds at a previously cleared location.
-- No pathfinding here; inaccessible goals and fixed machines remain suppressed.
require "BearMod_Navigation"
BearMod.SoundInterest = BearMod.SoundInterest or {}
BearMod.SoundInterest.Config = {
    repeatIntervalMs = 2000, repeatWindowMs = 12000, repeatCount = 3,
    lookMs = 1500, lookCooldownMs = 8000, permitMs = 2000,
    louderFactor = 2, loudThreshold = 50, closerTiles = 4, closerFactor = 0.65,
}

function BearMod.SoundInterest.biological(sourceKey)
    local key = tostring(sourceKey or "")
    return string.sub(key, 1, 7) == "online:"
        or string.sub(key, 1, 7) == "animal:"
        or key == "moving:zombie" or key == "player"
end

function BearMod.SoundInterest.baseline(sound)
    if not sound then return nil end
    return { radius = tonumber(sound.radius) or 0,
        volume = tonumber(sound.volume) or 0 }
end

function BearMod.SoundInterest.candidateKey(ai, sound, now)
    local key = BearMod.Navigation.failureKey("SOUND", sound.memoryKey, sound.x, sound.y, sound.z)
    local result = ai and ai.memory and ai.memory.resolvedStimuli
        and ai.memory.resolvedStimuli[key]
    if result and now < (result.interestPermitUntil or 0) then
        return "reconsider:" .. key .. ":" .. tostring(result.interestPermitSerial)
    end
    return sound.key
end

function BearMod.SoundInterest.log(ai, phase, key, reason, count)
    if BearMod.isDebug and BearMod.isDebug("AI_STATE") then
        print(string.format("BMSOUNDINTEREST id=%s phase=%s memory=%s reason=%s count=%d",
            tostring(ai.pathJobOwnerId or "unknown"), phase, tostring(key),
            tostring(reason or "none"), count or 0))
    end
end

-- Called only for audible, reachable, non-fixed, CLEARED memory entries.
-- Manager-only sounds have no durable event ID: they must NOT accumulate
-- repetitions or trigger an override on every scan of the same Java sound.
function BearMod.SoundInterest.allow(ai, result, key, sourceKey, sound, distance, now)
    if result.outcome ~= "CLEARED"
            or not BearMod.SoundInterest.biological(sourceKey) then return false end
    local cfg = BearMod.SoundInterest.Config
    if now < (result.interestPermitUntil or 0) then return true end
    local serial = sound.sampleSerial
    local observedAt = tonumber(sound.observedAt)
    if not serial or not observedAt or observedAt <= result.resolvedAt
            or result.interestSerial == serial then return false end
    result.interestSerial = serial
    local baseline = result.soundBaseline
    if not baseline then
        baseline = BearMod.SoundInterest.baseline(sound)
        result.soundBaseline = baseline
    end
    local referenceDistance = result.interestDistance or distance
    result.interestDistance = referenceDistance
    local volume, radius = tonumber(sound.volume) or 0, tonumber(sound.radius) or 0
    local louder = volume >= math.max(cfg.loudThreshold, baseline.volume * cfg.louderFactor)
        or radius >= math.max(cfg.loudThreshold, baseline.radius * cfg.louderFactor)
    local closer = distance <= referenceDistance - cfg.closerTiles
        and distance <= referenceDistance * cfg.closerFactor
    if now - (result.interestWindowAt or -math.huge) > cfg.repeatWindowMs then
        result.interestWindowAt, result.interestCount = now, 0
    end
    if now - (result.interestCountAt or -math.huge) >= cfg.repeatIntervalMs then
        result.interestCount = (result.interestCount or 0) + 1
        result.interestCountAt = now
    end
    local reason = louder and "louder" or closer and "closer"
        or (result.interestCount or 0) >= cfg.repeatCount and "repeated" or nil
    if reason then
        result.interestPermitUntil = now + cfg.permitMs
        result.interestPermitSerial = serial
        result.interestCount, result.interestWindowAt = 0, now
        result.soundBaseline = BearMod.SoundInterest.baseline(sound)
        result.interestDistance = distance
        ai.soundLookRequest = nil
        BearMod.SoundInterest.log(ai, "reconsider", key, reason)
        return true
    end
    if now >= (ai.soundLookNextAt or 0) and not ai.soundLookRequest then
        ai.soundLookRequest = { x = sound.x, y = sound.y,
            expiresAt = now + 1000, key = key }
    end
    return false
end
