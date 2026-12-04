-- Normal difficulty is the development baseline; no sandbox selector yet.
BearMod = BearMod or {}
BearMod.CombatTiming = {}
local T = BearMod.CombatTiming
T.config = {
    meleeStaggerResistanceMs = 2000,
    multipliers = { telegraph = 1.0, recovery = 1.0, hitStagger = 1.0 },
    minimumMs = { telegraph = 150, recovery = 100, hitStagger = 100 },
    -- [KentuckyExpress] Whole-attack speed factors: every phase of the attack
    -- (telegraph, strike, recovery) is this many times faster. The charge
    -- factor must match WINDUP_MS / ANIM_MS / ATTACK_STEP in BearMod_Behaviour
    -- and m_SpeedScale in the bearAttackRun AnimNodes.
    attackSpeed = { swipe = 1.5, charge = 1.2 },
    patterns = {
        stand = { telegraphMs = 900, recoveryMs = 1500 },
        shortRush = { telegraphMs = 1600, recoveryMs = 700 },
    },
    shortRush = {
        swipeApproachTimeoutMs = 4000,
        cooldownMs = 0, maxTravel = 3.0,
        selectionDistance = 4.0, rushDistance = 2.2, stopDistance = 1.3,
        approachMaxMs = 600, abandonDistance = 6.0,
        runApproachMaxMs = 3000,
        transitionMoveStart = 0.4, transitionMoveFactor = 0.5,
        recoveryTurnThresholdDegrees = 60,
        walkSpeedFactor = 0.75,
    },
    -- Original clip seconds: windup 0..0.62, swing 0.62..2, return 2..4.
    -- Keep swing at 2x and the old source hit pose at 1.10 seconds.
    swipe = { sourceTelegraph = 0.62, sourceRecovery = 2.0,
        sourceEnd = 4.0, sourceHit = 1.10, attackSpeed = 2.0 },
    -- Retain the existing console tuning key; now shared by both forepaws.
    rightSwipeCue = { liftMs = 1000, displayMs = 300, sourceRaised = 0.50 },
    -- Right-hand template, mirrored for left swipes. Keep the tuning key stable.
    rightSwipe = { turnDegrees = 45, turnNearDistance = 2.2, forwardReach = 2.5, lateralReach = 2.5,
        rightArcDegrees = 40, leftArcDegrees = 85 },
}

-- Ephemeral, per animal (not per attacker); never persist simulation deadlines.
T.meleeStaggerUntil = setmetatable({}, { __mode = "k" })
function T.canMeleeStagger(bear, now)
    return now >= (T.meleeStaggerUntil[bear] or 0)
end
function T.protectMeleeStagger(bear, endAt)
    T.meleeStaggerUntil[bear] = endAt + T.config.meleeStaggerResistanceMs
end

-- Call once on entry, never recalculate an in-flight phase's deadline.
-- Attack execution/embedded hit frames intentionally have no speed multiplier.
-- Telegraph scaling is for future separate telegraph clips, NOT the existing
-- combined attack clip's hit offset; changing only that offset desyncs damage.
function T.duration(stage, baseMs)
    local base = tonumber(baseMs)
    if not base or base ~= base or base < 0 or base == math.huge then return 0 end
    if base == 0 then return 0 end
    local factor = tonumber(T.config.multipliers[stage]) or 1
    if factor ~= factor or factor <= 0 or factor == math.huge then factor = 1 end
    return math.max(T.config.minimumMs[stage] or 0,
        math.floor(base * factor + 0.5))
end

function T.speedFactor(kind)
    local factor = tonumber(T.config.attackSpeed and T.config.attackSpeed[kind]) or 1
    if factor ~= factor or factor <= 0 or factor == math.huge then return 1 end
    return factor
end

function T.snapshot(pattern)
    local defaults = T.config.patterns[pattern] or {}
    local speed = T.speedFactor(pattern == "shortRush" and "charge" or "swipe")
    return {
        pattern = pattern,
        telegraphMs = T.duration("telegraph", (defaults.telegraphMs or 0) / speed),
        recoveryMs = T.duration("recovery", (defaults.recoveryMs or 0) / speed),
    }
end

-- Exactly three equiprobable outcomes, not a rounded percentage then a reroll.
function T.chooseClosePattern(canRush)
    local roll = ZombRand(canRush and 3 or 2)
    if canRush and roll == 0 then return "shortRush", roll end
    return roll == (canRush and 1 or 0) and "swipeLeft" or "swipeRight", roll
end

-- Time spent in close approach, not the swipe windup/recovery. Caller uses
-- the pause-aware simulation clock. Out-of-range/state/target changes reset it.
function T.updateSwipeApproach(ai, now, distance, eligible, hitDistance, maxDistance)
    local swipe = ai.closePattern == "swipeLeft" or ai.closePattern == "swipeRight"
        or ai.closePattern == "stand"
    if not eligible or not swipe or distance <= hitDistance or distance > maxDistance then
        ai.swipeApproachStartedAt = nil
        return false
    end
    ai.swipeApproachStartedAt = ai.swipeApproachStartedAt or now
    if now-ai.swipeApproachStartedAt < T.config.shortRush.swipeApproachTimeoutMs then return false end
    ai.closePattern = "shortRush"
    ai.swipeApproachForced = true
    ai.swipeApproachStartedAt = nil
    return true
end

function T.swipeSide(pattern)
    if pattern == "swipeLeft" then return "left" end
    if pattern == "swipeRight" then return "right" end
    -- Non-player hunting / interrupted-sneak fallback has no three-way choice.
    return ZombRand(2) == 0 and "left" or "right"
end

function T.swipeSnapshot(side)
    local s, t = T.config.swipe, T.snapshot("stand")
    t.side = side
    if side == "right" or side == "left" then
        local cue = T.config.rightSwipeCue
        t.telegraphMs = T.duration("telegraph",
            (cue.liftMs + cue.displayMs) / T.speedFactor("swipe"))
        t.liftMs = t.telegraphMs * cue.liftMs / (cue.liftMs + cue.displayMs)
        t.displayMs = t.telegraphMs - t.liftMs
        t.sourceRaised = cue.sourceRaised
    end
    local swingSpeed = s.attackSpeed * T.speedFactor("swipe")
    t.attackMs = (s.sourceRecovery - s.sourceTelegraph) * 1000 / swingSpeed
    t.hitMs = t.telegraphMs + (s.sourceHit - s.sourceTelegraph) * 1000 / swingSpeed
    t.totalMs = t.telegraphMs + t.attackMs + t.recoveryMs
    t.sourceTelegraph, t.sourceRecovery, t.sourceEnd = s.sourceTelegraph, s.sourceRecovery, s.sourceEnd
    -- Snapshot tunables along with timing: no live edits change an active swing.
    for key, value in pairs(T.config.rightSwipe) do t[key] = value end
    t.nearTurnDegrees, t.nearLeftArcDegrees = t.turnDegrees, t.leftArcDegrees
    t.turnDegrees, t.leftArcDegrees = 0, t.rightArcDegrees
    return t
end

-- Decide once at swing entry, after the player had the whole windup to retreat.
-- Never toggle mid-swing or rotate back during recovery.
function T.decideSwipeTurn(t, distance)
    if (t.side ~= "right" and t.side ~= "left") or t.turnDecided then return false end
    t.turnDecided = true
    t.turnDegrees = distance <= t.turnNearDistance and t.nearTurnDegrees or 0
    t.leftArcDegrees = t.turnDegrees > 0 and t.nearLeftArcDegrees or t.rightArcDegrees
    if t.side == "left" then
        t.turnDegrees = -t.turnDegrees
        t.rightArcDegrees, t.leftArcDegrees = t.leftArcDegrees, t.rightArcDegrees
    end
    return true
end

-- PZ world Y increases southwards: (hy,-hx) is the bear's left.
-- Rotate only during the authored swing, then keep the finishing direction.
function T.swipeHeading(t, elapsed, hx, hy)
    if not t or not t.turnDegrees then return hx, hy end
    local p = math.max(0, math.min(1,
        (elapsed-t.telegraphMs) / math.max(1, t.hitMs-t.telegraphMs)))
    local angle = math.rad(t.turnDegrees) * p*p*(3-2*p)
    return hx*math.cos(angle)+hy*math.sin(angle),
        hy*math.cos(angle)-hx*math.sin(angle)
end

-- An elongated sector measured from the committed starting heading, not the
-- target's current direction. The non-sweeping side retains the 40-degree limit.
-- forwardReach/lateralReach optionally override the snapshot's reach (used for
-- model-sized player hits); nil keeps the configured values.
function T.insideSwipe(t, dx, dy, hx, hy, forwardReach, lateralReach)
    local along, left = dx*hx+dy*hy, dx*hy-dy*hx
    local distance = math.sqrt(dx*dx+dy*dy)
    if distance <= 0 then return false, "zero_distance" end
    local angle = math.deg(math.acos(math.max(-1, math.min(1, along/distance))))
    if left < 0 then angle = -angle end
    if angle < -t.rightArcDegrees or angle > t.leftArcDegrees then
        return false, "outside_swipe_arc"
    end
    forwardReach = forwardReach or t.forwardReach
    lateralReach = lateralReach or t.lateralReach
    if (along/forwardReach)^2 + (left/lateralReach)^2 > 1 then
        return false, "outside_swipe_reach"
    end
    return true, "inside_swipe"
end

-- Both SP and MP render the same continuous source clip, never restart a node
-- at a phase boundary. Snapshot includes the source boundaries for replication.
function T.swipePosition(t, elapsed)
    local e = math.max(0, elapsed)
    local source, phase
    if t.liftMs and e < t.liftMs then
        source, phase = t.sourceRaised * e / t.liftMs, "raise"
    elseif t.liftMs and e < t.telegraphMs then
        source = t.sourceRaised + (t.sourceTelegraph-t.sourceRaised) * (e-t.liftMs) / t.displayMs
        phase = "display"
    elseif e < t.telegraphMs then
        source, phase = t.sourceTelegraph * e / t.telegraphMs, "telegraph"
    elseif e < t.telegraphMs + t.attackMs then
        source = t.sourceTelegraph + (t.sourceRecovery-t.sourceTelegraph) * (e-t.telegraphMs) / t.attackMs
        phase = "attack"
    else
        source = t.sourceRecovery + (t.sourceEnd-t.sourceRecovery) * math.min(1, (e-t.telegraphMs-t.attackMs) / t.recoveryMs)
        phase = "recovery"
    end
    return math.min(0.999, source/t.sourceEnd), phase
end
