require "BearMod_HitStateRelease"
-- Behaviour entry point for the future bear AnimalDefinition.
-- It deliberately does nothing until a bear mesh/definition registers an animal.
-- This keeps the prototype safe to enable in existing Build 42 saves.

require "BearMod_Config"
require "BearMod_SpawnWard"
require "BearMod_CombatTiming"
-- SP owns both AI and rendering; dedicated servers never load client diagnostics.
if not isServer() then require "BearMod_ClientPerf" end
require "BearMod_PlayerReactionServer"
require "BearMod_Navigation"
require "BearMod_SoundInterest"
require "BearMod_Retirement"
require "BearMod_GunResponse"
require "BearMod_Goals"
require "BearMod_Bait"
require "BearMod_ForestIndex"
require "BearMod_WaterIndex"

BearMod = BearMod or {}
BearMod.Bears = BearMod.Bears or {}
BearMod.Attacks = BearMod.Attacks or {}
BearMod.ObstacleStrikes = BearMod.ObstacleStrikes or {}
BearMod.ObstacleRemovalFailures = BearMod.ObstacleRemovalFailures or {}
BearMod.ChargeArmed = BearMod.ChargeArmed or {}
BearMod.DamageGuards = BearMod.DamageGuards or {}
BearMod.DamageActions = BearMod.DamageActions or {}
BearMod.HitStaggers = BearMod.HitStaggers or {}
-- Development-only stationary targets spawned from the admin context menu.
-- They keep damage and hit-reaction processing, but skip locomotion/AI so
-- firearm hit zones can be aimed at reproducibly. This is intentionally a
-- transient registry: ordinary and naturally spawned bears are unaffected.
BearMod.BallisticsTargets = BearMod.BallisticsTargets or {}
BearMod.DamageActionTick = BearMod.DamageActionTick or 0
BearMod.HealthLabelAt = BearMod.HealthLabelAt or {}
BearMod.AI = BearMod.AI or {}
BearMod.ZombieBearNextAt = BearMod.ZombieBearNextAt or {}
BearMod.ZombieBearAttackAt = BearMod.ZombieBearAttackAt or {}
BearMod.ZombieBearAnimUntil = BearMod.ZombieBearAnimUntil or {}
BearMod.ZombieBearPendingHit = BearMod.ZombieBearPendingHit or {}
BearMod.ZombieBearHitRecoverUntil = BearMod.ZombieBearHitRecoverUntil or {}
BearMod.ZombieBearSenseAt = BearMod.ZombieBearSenseAt or {}
BearMod.ZombieBearLastSeenAt = BearMod.ZombieBearLastSeenAt or {}
BearMod.ZombieBearTarget = BearMod.ZombieBearTarget or {}
BearMod.ZombieDamageLedger = BearMod.ZombieDamageLedger or {}
BearMod.AIDebugNextAt = BearMod.AIDebugNextAt or {}
BearMod.CollisionDebugNextAt = BearMod.CollisionDebugNextAt or {}
BearMod.SightDebugNextAt = BearMod.SightDebugNextAt or {}
BearMod.FoodScanAt = BearMod.FoodScanAt or {}
BearMod.MoveProbe = BearMod.MoveProbe or {}
BearMod.MoveProbeLogAt = BearMod.MoveProbeLogAt or {}
BearMod.AnimalFearSource = BearMod.AnimalFearSource or {}
BearMod.AnimalFearRetryAt = BearMod.AnimalFearRetryAt or {}
BearMod.AnimalFearNextAt = BearMod.AnimalFearNextAt or 0
BearMod.Brain = BearMod.Brain or {}

-- Shared route policy.  Values are the extra A* cost of crossing one
-- classified breakable. Urgent escape accepts a short smash-through, while
-- food and ordinary roaming still prefer a reasonable open detour. Protected
-- structures and natural anchors are never admitted by this policy.
BearMod.Movement.BreakCost = BearMod.Movement.BreakCost or {
    RETREAT = 0.75,
    FLEE = 1.00,
    COMBAT = 1.50,
    HUNT = 2.00,
    FALL = 2.00,
    SEARCH = 3.00,
    ROAM = 4.00,
    FORAGE = 6.00,
}

function BearMod.Movement.breakCost(purpose)
    return tonumber(BearMod.Movement.BreakCost[tostring(purpose or "")])
        or tonumber(BearMod.Pathing and BearMod.Pathing.BREAKABLE_STEP_PENALTY)
        or 3.0
end

BearMod.Brain.SchemaVersion = 3
BearMod.Brain.LegacySearchTypes = BearMod.Brain.LegacySearchTypes or {
    INVESTIGATE = "SOUND",
    LAST_SEEN_SEARCH = "LAST_SEEN",
    COMBAT_SEARCH = "COMBAT_AREA",
    COMBAT_INVESTIGATE = "COMBAT_SOUND",
}
BearMod.Brain.LegacyCombatPhases = BearMod.Brain.LegacyCombatPhases or {
    STALK = "APPROACH",
    CHARGE = "CHARGE",
    CHASE_PLAYER = "CHARGE",
    CLOSE_APPROACH = "CLOSE_ATTACK",
    ATTACK = "STRIKE",
    FOLLOW_THROUGH = "FOLLOW_THROUGH",
    TURN_ARC = "TURN",
    DISENGAGE = "RECOVERY", -- old saves: former automatic backstep
    RECOVERY = "RECOVERY",
    TELEGRAPH = "TELEGRAPH",
    REASSESS = "APPROACH",
}
BearMod.HuntRushDistance = 9.0
-- Compatibility fallback for saves/configurations created before the sandbox
-- option existed. The live value is read dynamically so SP and MP servers use
-- the authoritative SandboxVars setting.
BearMod.IgnorePlayersForTesting = false
-- [KentuckyExpress] Bears are hostile to players (sandbox option removed).
function BearMod.shouldIgnorePlayers()
    return BearMod.IgnorePlayersForTesting == true
end
-- [KentuckyExpress] Invisible (ghost) admins must never be sensed, targeted,
-- struck or retaliated against. CanSee() is a pure line-of-sight test and does
-- not consult the INVISIBLE cheat, so every player gate checks this instead.
-- The admin power "Zombies don't attack" (CheatType.ZOMBIES_DONT_ATTACK,
-- synced to the server) opts a player out the same way. God mode / health
-- cheat / invincible players stay valid targets so attacks can be tested.
function BearMod.isPlayerHidden(character)
    if not character or not instanceof(character, "IsoPlayer")
            or instanceof(character, "IsoAnimal") then
        return false
    end
    return character:isInvisible() == true
        or character:isZombiesDontAttack() == true
end
local DEBUG_AI_STATE = BearMod.isDebug("AI")
local DEBUG_MOVEMENT = BearMod.isDebug("MOVEMENT")
local DEBUG_HEALTH = BearMod.isDebug("HEALTH")
local DEBUG_LOG = BearMod.isDebug()
-- Preserve every existing diagnostic call while making release builds quiet.
-- High-frequency diagnostic functions below also return before gathering data.
local systemPrint = print
local function print(...)
    if DEBUG_LOG then systemPrint(...) end
end

-- SandboxVars may not be populated yet when this server file is initially
-- required, especially while a co-op host is still loading its sandbox. Do
-- not freeze the fallback=false result for the lifetime of the session.
function BearMod.refreshDebugFlags()
    local enabled = BearMod.isDebug()
    local wasEnabled = DEBUG_LOG
    DEBUG_LOG = enabled
    DEBUG_AI_STATE = enabled and BearMod.isDebug("AI")
    DEBUG_MOVEMENT = enabled and BearMod.isDebug("MOVEMENT")
    DEBUG_HEALTH = enabled and BearMod.isDebug("HEALTH")
    if enabled and not wasEnabled then
        systemPrint("BMDEBUG server_enabled ai=" .. tostring(DEBUG_AI_STATE)
            .. " movement=" .. tostring(DEBUG_MOVEMENT)
            .. " health=" .. tostring(DEBUG_HEALTH))
    end
end

-- Keep three time domains explicit:
--   realNow  : profiling, network throttles and cache budgets
--   simNow   : AI decisions, authored actions and movement (pauses with play)
--   worldAge : hunger, recovery and other long-term physiology
-- getTimestampMs() continues while the game is paused. Advancing gameplay
-- deadlines from it made a paused retreat finish immediately on resume.
BearMod.Clock = BearMod.Clock or {
    realNow = nil,
    previousRealNow = nil,
    simNow = nil,
    simDeltaMs = 1000 / 60,
    multiplier = 1.0,
}

function BearMod.Clock.update(realNow)
    local clock = BearMod.Clock
    realNow = tonumber(realNow) or getTimestampMs()
    local previous = clock.previousRealNow
    clock.previousRealNow = realNow
    clock.realNow = realNow
    if clock.simNow == nil then clock.simNow = realNow end

    local elapsed = previous and (realNow - previous) or (1000 / 60)
    -- A long gap is a pause/loading stall, not elapsed gameplay. Resume with
    -- one nominal update rather than consuming every expired wall-clock timer.
    if elapsed <= 0 or elapsed > 250 then elapsed = 1000 / 60 end

    local multiplier = 1.0
    pcall(function()
        local gameTime = getGameTime and getGameTime()
        if gameTime then
            multiplier = tonumber(gameTime:getTrueMultiplier())
                or tonumber(gameTime:getMultiplier()) or 1.0
        end
    end)
    multiplier = math.max(0, multiplier or 1.0)
    -- Bear37 locomotion is manual. Keep authored AI and translation on the
    -- same bounded scale; world-age physiology still receives the engine's
    -- full 20x/40x fast-forward independently.
    local gameplayMultiplier = math.min(10.0, multiplier)
    clock.multiplier = gameplayMultiplier
    clock.simDeltaMs = elapsed * gameplayMultiplier
    clock.simNow = clock.simNow + clock.simDeltaMs
    return clock.simNow, realNow
end

function BearMod.Clock.now()
    return BearMod.Clock.simNow or getTimestampMs()
end

function BearMod.Clock.real()
    return BearMod.Clock.realNow or getTimestampMs()
end

function BearMod.Clock.worldAgeHours()
    local value = 0
    pcall(function() value = tonumber(getGameTime():getWorldAgeHours()) or 0 end)
    return value
end

-- Bear37 has no vanilla Translation_Data root-motion bone, so manually
-- translated server coordinates are not replicated as animal locomotion in
-- multiplayer.  Keep behaviour authoritative on the server and broadcast a
-- compact visual snapshot for clients to interpolate.  Existing animation
-- commands still own attacks, alert transitions, eating, death and on-hook.
BearMod.MoveSync = BearMod.MoveSync or {
    last = {}, sequence = {}, announced = {},
    intervalMs = 66, heartbeatMs = 400,
    nativeLast = {}, nativeAnnounced = {}, nativeFailed = {},
}
BearMod.MoveSync.last = BearMod.MoveSync.last or {}
BearMod.MoveSync.sequence = BearMod.MoveSync.sequence or {}
BearMod.MoveSync.announced = BearMod.MoveSync.announced or {}
BearMod.MoveSync.nativeLast = BearMod.MoveSync.nativeLast or {}
BearMod.MoveSync.nativeAnnounced = BearMod.MoveSync.nativeAnnounced or {}
BearMod.MoveSync.nativeFailed = BearMod.MoveSync.nativeFailed or {}
BearMod.MoveSync.nativeMode = BearMod.MoveSync.nativeMode or {}
BearMod.MoveSync.nativeModeSentAt = BearMod.MoveSync.nativeModeSentAt or {}
BearMod.MoveSync.nativeAssistAt = BearMod.MoveSync.nativeAssistAt or {}
BearMod.RecoveryVisualState = BearMod.RecoveryVisualState or {}

-- AnimalID is the durable/internal identity used by BearMod.AI.  Network Lua
-- commands must use OnlineID, because client getAnimal(id) resolves that ID.
-- Keep the fallback for the brief pre-registration window during spawning.
function BearMod.clientAnimalId(bear)
    if not bear then return nil end
    local onlineId
    pcall(function() onlineId = bear:getOnlineID() end)
    if onlineId ~= nil and tonumber(onlineId) and tonumber(onlineId) >= 0 then
        return onlineId
    end
    local animalId
    pcall(function() animalId = bear:getAnimalID() end)
    return animalId
end

-- Movement snapshots and visual state changes solve different replication
-- Each registration has a new epoch; sequence numbers are scoped to it.
BearMod.NetworkIdentity = {serial=0}
function BearMod.NetworkIdentity.register(bear)
    if not isServer() then return end
    local n=BearMod.NetworkIdentity
    n.serial=math.max(n.serial+1,getTimestampMs())
    local d=bear:getModData()
    d.BearModNetworkToken=d.BearModNetworkToken
        or ("bear-net-"..tostring(n.serial).."-"..tostring(bear:getAnimalID()))
    d.BearModNetworkEpoch=n.serial
    bear:transmitModData()
end

function BearMod.NetworkIdentity.stamp(bear,payload)
    local d=bear:getModData()
    if not d.BearModNetworkToken or not d.BearModNetworkEpoch then
        BearMod.NetworkIdentity.register(bear)
    end
    payload.netToken=d.BearModNetworkToken
    payload.netEpoch=d.BearModNetworkEpoch
end

-- Movement snapshots and visual state changes solve different replication
-- problems.  Keep a separate monotonically increasing sequence for selector
-- changes so a delayed alert/attack packet can never overwrite a newer pose.
BearMod.VisualEventSync = BearMod.VisualEventSync or {
    sequence = {},
}

function BearMod.sendVisualEvent(bear, command, payload)
    if not isServer() or not bear then return end
    local id = BearMod.clientAnimalId(bear)
    if id == nil then return end
    local sync = BearMod.VisualEventSync
    sync.sequence[id] = (sync.sequence[id] or 0) + 1
    payload = payload or {}
    payload.id = id
    payload.eventSeq = sync.sequence[id]
    payload.eventAt = getTimestampMs()
    -- Position permits a client whose native animal registry is late to bind
    -- the newest queued visual event by proximity once the bear appears.
    payload.x, payload.y, payload.z = bear:getX(), bear:getY(), bear:getZ()
    BearMod.NetworkIdentity.stamp(bear,payload)
    sendServerCommand("BearMod", command, payload)
    if BearMod.isDebug("AI") then
        systemPrint(string.format(
            "BMEVENT server id=%s seq=%s command=%s pos=%.3f,%.3f,%.3f",
            tostring(id), tostring(payload.eventSeq), tostring(command),
            payload.x, payload.y, payload.z))
    end
end

BearMod.NativeDenseActiveStates = BearMod.NativeDenseActiveStates or {
    ALERT = true,
    FORAGE = true,
    HUNT = true,
    COMBAT = true,
    SEARCH = true,
    FLEE = true,
    RETREAT = true,
}

function BearMod.nativeDenseIntervalFor(bear)
    local cfg = BearMod.MP_MOVEMENT_SYNC or {}
    local ai
    pcall(function() ai = BearMod.AI[bear:getAnimalID()] end)
    local state = ai and ai.state or "ROAM"
    if BearMod.NativeDenseActiveStates[state]
            or BearMod.Brain.isCombat(ai)
            or BearMod.Brain.isSearch(ai) then
        return math.max(1, tonumber(cfg.activeIntervalMs) or 50), state
    end
    return math.max(1, tonumber(cfg.backgroundIntervalMs) or 125), state
end

function BearMod.movementModeFor(bear)
    local mode = "keep"
    pcall(function()
        local id = bear:getAnimalID()
        local ai = BearMod.AI[id]
        local special = bear:getVariableBoolean("bearAttackRun")
            or bear:getVariableBoolean("bearAttackStand")
            or bear:getVariableBoolean("bearSneak")
            or bear:getVariableBoolean("bearAttackTurn")
            or bear:getVariableBoolean("bearEating")
            or bear:getVariableBoolean("bearAlertRise")
            or bear:getVariableBoolean("bearAlertHind")
            or bear:getVariableBoolean("bearAlertLower")
            or bear:getVariableBoolean("bearDeath")
            or bear:getVariableBoolean("bearOnHook")
            or BearMod.HitStaggers[id] ~= nil
        if not special then
            -- The server brain is authoritative for pursuit.  In multiplayer
            -- the native prey-flee update and Bear37's custom locomotion stream
            -- travel through different replication paths; reading only the
            -- AnimSet booleans can therefore leave a client showing Walk for a
            -- packet or two after STALK has already handed off to RUSH.
            if ai and ai.state == "HUNT" and ai.huntPhase == "RUSH" then
                mode = "run"
            elseif bear:getVariableBoolean("bearRetreat") then mode = "back"
            elseif bear:getVariableBoolean("bearChase") then mode = "run"
            elseif bear:getVariableBoolean("bearWalk") then mode = "walk"
            elseif bear:getVariableBoolean("bearHold") then mode = "hold"
            elseif bear:getVariableBoolean("bearRecovery") then mode = "idle" end
        end
    end)
    return mode
end

function BearMod.sendNativeMovementSync(bear, now, force)
    if not isServer() or not bear then return end
    local id = BearMod.clientAnimalId(bear)
    if id == nil then return end
    local sync = BearMod.MoveSync
    local previous = sync.nativeLast[id]
    local interval, state = BearMod.nativeDenseIntervalFor(bear)
    if not force and previous and now < (previous.nextAt or 0) then return end

    local x, y, z = bear:getX(), bear:getY(), bear:getZ()
    local moved = not previous and 999 or
        (math.abs(x - previous.x) + math.abs(y - previous.y))
    sync.nativeLast[id] = {
        x = x, y = y, z = z,
        checkedAt = now, nextAt = now + interval,
    }
    -- Native animal packets own the transform, but Bear37's custom locomotion
    -- selectors are still presentation data. Send them even while stationary
    -- when the mode changed, plus a slow late-client heartbeat.
    local mode = BearMod.movementModeFor(bear)
    if mode ~= "keep" and (sync.nativeMode[id] ~= mode
            or now - (sync.nativeModeSentAt[id] or 0) >= 2000) then
        sync.nativeMode[id] = mode
        sync.nativeModeSentAt[id] = now
        BearMod.sendVisualEvent(bear, "locomotionAnim", { mode = mode })
    end
    local minimum = tonumber((BearMod.MP_MOVEMENT_SYNC or {}).minMoveTiles)
        or 0.02
    if not force and moved < minimum then return end

    local ok, err = pcall(function() bear:sendExtraUpdateToClients() end)
    if ok then
        if not sync.nativeAnnounced[id] and BearMod.isDebug("MOVEMENT") then
            systemPrint("BMNATIVE server_first id=" .. tostring(id)
                .. " state=" .. tostring(state)
                .. " interval=" .. tostring(interval)
                .. " moved=" .. string.format("%.4f", moved))
            sync.nativeAnnounced[id] = true
        end
    elseif not sync.nativeFailed[id] then
        sync.nativeFailed[id] = true
        systemPrint("BMNATIVE unavailable id=" .. tostring(id)
            .. " error=" .. tostring(err)
            .. " configured=NATIVE_DENSE")
    end

    return ok
end

function BearMod.sendMovementSync(bear, now, force)
    if not isServer() or not bear then return end
    if BearMod.movementSyncMode() == "NATIVE_DENSE" then
        BearMod.sendNativeMovementSync(bear, now, force)
        return
    end
    local id = BearMod.clientAnimalId(bear)
    if id == nil then return end
    local sync = BearMod.MoveSync
    local cfg = BearMod.MP_MOVEMENT_SYNC or {}
    sync.intervalMs = math.max(33, tonumber(cfg.customIntervalMs) or 66)
    sync.heartbeatMs = math.max(sync.intervalMs,
        tonumber(cfg.customHeartbeatMs) or 400)
    local previous = sync.last[id]
    local x, y, z = bear:getX(), bear:getY(), bear:getZ()
    local fx, fy = 0, 0
    pcall(function()
        local forward = bear:getForwardDirection()
        if forward then fx, fy = forward:getX(), forward:getY() end
    end)
    local moved = not previous
        or (x - previous.x) * (x - previous.x)
            + (y - previous.y) * (y - previous.y) > 0.000001
    local turned = not previous
        or (fx - (previous.fx or fx)) * (fx - (previous.fx or fx))
            + (fy - (previous.fy or fy)) * (fy - (previous.fy or fy)) > 0.0004
    local due = not previous or now >= (previous.nextAt or 0)
    local heartbeatDue = not previous
        or now - (previous.sentAt or 0) >= sync.heartbeatMs
    if not force and (not due or (not moved and not turned and not heartbeatDue)) then
        return
    end

    local mode = BearMod.movementModeFor(bear)

    sync.sequence[id] = (sync.sequence[id] or 0) + 1
    local payload = {
        id = id, seq = sync.sequence[id], x = x, y = y, z = z,
        fx = fx, fy = fy, mode = mode,
        duration = sync.intervalMs + 40,
    }
    -- Build 42's own server Lua uses the player-targeted overload.  Sending
    BearMod.NetworkIdentity.stamp(bear,payload)
    -- Build 42's own server Lua uses the player-targeted overload.  Sending
    -- explicitly also avoids a listen-server host being skipped by a generic
    -- broadcast when the animal is not owned by a native network AI.
    local recipients = 0
    local online = getOnlinePlayers and getOnlinePlayers()
    if online then
        for i = 0, online:size() - 1 do
            local player = online:get(i)
            if player then
                sendServerCommand(player, "BearMod", "moveSync", payload)
                recipients = recipients + 1
            end
        end
    else
        sendServerCommand("BearMod", "moveSync", payload)
    end
    if not sync.announced[id] then
        systemPrint("BMMSYNC server_first id=" .. tostring(id)
            .. " seq=" .. tostring(sync.sequence[id])
            .. " recipients=" .. tostring(recipients)
            .. " pos=" .. string.format("%.3f,%.3f", x, y))
        sync.announced[id] = true
    end
    sync.last[id] = {
        x = x, y = y, z = z, fx = fx, fy = fy,
        sentAt = now, nextAt = now + sync.intervalMs,
    }

    -- Keep the native animal registry/lifecycle fresh without asking its mover
    -- to present Bear37 locomotion. The custom stream remains authoritative for
    -- the remote transform; this sparse update is only a safety heartbeat.
    local nativeAssistInterval = math.max(500,
        tonumber(cfg.nativeAssistIntervalMs) or 1000)
    if force or now >= (sync.nativeAssistAt[id] or 0) then
        sync.nativeAssistAt[id] = now + nativeAssistInterval
        pcall(function() bear:sendExtraUpdateToClients() end)
    end
end
local SUPPRESS_ATTACK_VISUALS = false
-- Recovery now provides the destination pose during the attack-node handoff.
-- Keeping this suppressed left every selector false for one render update.
local SUPPRESS_RECOVERY_VISUALS = false

local function debugTargetName(target)
    if not target then return "none" end
    if instanceof(target, "IsoZombie") then return "zombie" end
    -- Build 42 animals also satisfy the broader IsoPlayer check on this
    -- runtime, so classify them first or livestock is mislabeled as player.
    if instanceof(target, "IsoAnimal") then return "animal" end
    if instanceof(target, "IsoPlayer") then return "player" end
    return "other"
end

local function debugTargetDistance(id, target)
    local bear = BearMod.Bears[id]
    if not bear or not target then return -1 end
    local ok, distance = pcall(function()
        local dx, dy = target:getX() - bear:getX(), target:getY() - bear:getY()
        return math.sqrt(dx * dx + dy * dy)
    end)
    return ok and distance or -1
end

-- BearMod 0.9 Phase 1 compatibility facade. The legacy state fields remain
-- authoritative in this phase; these structured records mirror them so later
-- phases can migrate one responsibility at a time without changing behaviour.
function BearMod.Brain.targetId(target)
    if not target then return nil end
    local value
    pcall(function()
        if instanceof(target, "IsoAnimal") then
            value = target:getAnimalID()
        elseif target.getOnlineID then
            value = target:getOnlineID()
        end
    end)
    return value
end

function BearMod.Brain.goalTypeFor(state, target)
    if state == "ROAM" then return "ROAM" end
    if state == "ALERT" then return "ALERT" end
    if state == "FORAGE" then return "FORAGE" end
    if state == "HUNT" then return "HUNT" end
    if state == "RETREAT" then return "RETREAT" end
    if state == "SEARCH" or BearMod.Brain.LegacySearchTypes[state] then
        return "SEARCH"
    end
    if state == "COMBAT" or BearMod.Brain.LegacyCombatPhases[state] then
        -- Livestock strikes share the combat executor, but the upper goal
        -- remains HUNT so its corpse/fall/feeding continuation is preserved.
        if target and instanceof(target, "IsoAnimal") then return "HUNT" end
        return "COMBAT"
    end
    if state == "DEAD" then return "DEAD" end
    if target and instanceof(target, "IsoAnimal") then return "HUNT" end
    return "COMBAT"
end

function BearMod.Brain.actionPhaseFor(ai, now)
    now = now or BearMod.Clock.now()
    local state = ai and ai.state or "ROAM"
    if state == "ROAM" then
        if ai and ai.convalescing then
            if (ai.roamPauseUntil or 0) > now
                    or (ai.settleUntil or 0) > now then
                return "RECOVER_REST"
            end
            return "RECOVER_MOVE"
        end
        if ai and ((ai.roamPauseUntil or 0) > now
                or (ai.settleUntil or 0) > now) then
            return ai.recovering and "RECOVER" or "REST"
        end
        return "WANDER"
    end
    if state == "ALERT" then return ai.alertPhase or ai.phase or "STAND" end
    if state == "FORAGE" then
        return (ai.eatUntil or 0) > now and "EAT" or "APPROACH"
    end
    if state == "HUNT" then return ai.huntPhase or "SELECT_PREY" end
    if state == "RETREAT" then return ai.retreatPhase or "ESCAPE" end
    if state == "SEARCH" then return ai.searchType or "POINT" end
    if state == "COMBAT" then
        return ai.combatPhase or (ai.action and ai.action.phase) or "APPROACH"
    end
    if BearMod.Brain.LegacyCombatPhases[state] then
        return BearMod.Brain.LegacyCombatPhases[state]
    end
    return state
end

function BearMod.Brain.isCombat(ai, phase)
    if not ai then return false end
    local actualPhase = ai.combatPhase
        or (ai.state == "COMBAT" and ai.action and ai.action.phase)
        or BearMod.Brain.LegacyCombatPhases[ai.state]
    return (ai.state == "COMBAT" or actualPhase ~= nil)
        and (phase == nil or actualPhase == phase)
end

function BearMod.Brain.isSearch(ai, searchType)
    if not ai then return false end
    local actualType = ai.searchType or BearMod.Brain.LegacySearchTypes[ai.state]
    return (ai.state == "SEARCH" or actualType ~= nil)
        and (searchType == nil or actualType == searchType)
end

function BearMod.Brain.migrateLegacySearch(ai)
    if not ai then return nil end
    local searchType = BearMod.Brain.LegacySearchTypes[ai.state]
    if searchType then
        ai.legacySearchState = ai.state
        ai.state = "SEARCH"
        ai.searchType = searchType
    end
    return ai
end

function BearMod.Brain.migrateLegacyCombat(ai, now)
    if not ai then return nil end
    if ai.state == "COMBAT" then
        if ai.combatPhase == "DISENGAGE"
                or (not ai.combatPhase and ai.action
                    and ai.action.phase == "DISENGAGE") then
            ai.combatPhase = "RECOVERY"
            if ai.action then ai.action.phase = "RECOVERY" end
        end
        return ai
    end
    local phase = BearMod.Brain.LegacyCombatPhases[ai.state]
    if not phase then return ai end
    now = now or BearMod.Clock.now()
    ai.legacyCombatState = ai.state
    ai.state = "COMBAT"
    ai.combatPhase = phase
    ai.action = ai.action or {
        phase = phase, startedAt = ai.changedAt or now, untilAt = 0,
    }
    ai.action.phase = phase
    return ai
end

function BearMod.Brain.ensure(ai, now)
    if not ai then return nil end
    now = now or BearMod.Clock.now()
    ai.schemaVersion = BearMod.Brain.SchemaVersion
    ai.needs = ai.needs or { hunger = 0, thirst = 0 }
    ai.memory = ai.memory or {}
    ai.goal = ai.goal or {
        type = "ROAM", score = 0, acquiredAt = now,
        lockedUntil = 0, lastValidAt = now,
    }
    ai.action = ai.action or {
        phase = "WANDER", startedAt = now, untilAt = 0,
    }
    ai.movement = ai.movement or {
        mode = "IDLE", routePurpose = "ROAM", allowBreak = true,
        lockedUntil = 0, headingX = 0, headingY = 0, startedAt = now,
        result = "ARRIVED", resultAt = now,
    }
    return ai
end

function BearMod.Brain.syncLegacy(ai, bear, now, source)
    if not ai then return nil end
    now = now or BearMod.Clock.now()
    BearMod.Brain.migrateLegacySearch(ai)
    BearMod.Brain.migrateLegacyCombat(ai, now)
    BearMod.Brain.ensure(ai, now)

    local goalType = BearMod.Brain.goalTypeFor(ai.state, ai.target)
    local goalTarget = ai.target
    -- FORAGE and SEARCH own coordinate/table stimuli rather than an
    -- IsoGameCharacter. Preserve the committed common-goal source across the
    -- legacy synchronization pass instead of replacing it with nil each tick.
    if goalType == "FORAGE" then
        goalTarget = ai.foodTarget
    elseif goalType == "SEARCH" and ai.goal.type == "SEARCH" then
        goalTarget = ai.goal.target
    end
    if ai.goal.type ~= goalType or ai.goal.target ~= goalTarget then
        ai.goal.acquiredAt = ai.changedAt or now
    end
    ai.goal.type = goalType
    ai.goal.target = goalTarget
    local goalTargetId
    if goalType ~= "FORAGE" and goalType ~= "SEARCH" then
        goalTargetId = BearMod.Brain.targetId(goalTarget)
    end
    if goalTargetId ~= nil or (goalType ~= "FORAGE"
            and goalType ~= "SEARCH") then
        ai.goal.targetId = goalTargetId
    end
    ai.goal.source = source or ai.goal.source
    ai.goal.lockedUntil = ai.goalLockedUntil or 0
    if ai.target then ai.goal.lastValidAt = now end

    local phase = BearMod.Brain.actionPhaseFor(ai, now)
    if ai.action.phase ~= phase then ai.action.startedAt = now end
    ai.action.phase = phase
    if ai.state == "ALERT" then
        ai.action.untilAt = ai.phaseUntil or 0
    elseif ai.state == "FORAGE" and phase == "EAT" then
        ai.action.untilAt = ai.eatUntil or 0
    elseif goalType == "SEARCH" then
        ai.action.untilAt = ai.searchType == "COMBAT_AREA"
            and (ai.combatUntil or 0) or (ai.untilAt or 0)
    elseif (goalType == "COMBAT" or goalType == "HUNT")
            and (phase == "STRIKE"
            or phase == "FOLLOW_THROUGH" or phase == "TURN"
            or phase == "RECOVERY" or phase == "TELEGRAPH") then
        ai.action.untilAt = ai.untilAt or 0
    else
        ai.action.untilAt = 0
    end

    ai.memory.lastSeenX, ai.memory.lastSeenY, ai.memory.lastSeenZ =
        ai.lastSeenX, ai.lastSeenY, ai.lastSeenZ
    ai.memory.lastSeenAt = ai.lastSeenAt
    ai.memory.visualLostAt = ai.visualLostAt
    ai.memory.visualLostTarget = ai.visualLostTarget
    ai.memory.visualLostType = ai.visualLostType
    ai.memory.scentX, ai.memory.scentY = ai.roamScentX, ai.roamScentY
    ai.memory.scentDistance = ai.roamScentDistance
    if ai.soundX ~= nil then ai.memory.heardX = ai.soundX end
    if ai.soundY ~= nil then ai.memory.heardY = ai.soundY end

    ai.movement.routePurpose = goalType
    -- 0.9 policy: every chosen route may cross a classified breakable. The
    -- bear does not seek structures out, but ordinary ROAM is no longer a
    -- special timid mode when an obstacle lies on its selected route.
    ai.movement.allowBreak = true
    ai.movement.breakCost = BearMod.Movement.breakCost(goalType)
    return ai
end

function BearMod.Brain.syncNeeds(animal, hunger, thirst)
    if not animal or not animal.getAnimalID then return end
    local ai = BearMod.AI[animal:getAnimalID()]
    if not ai then return end
    BearMod.Brain.ensure(ai)
    if type(hunger) == "number" then ai.needs.hunger = hunger end
    if type(thirst) == "number" then ai.needs.thirst = thirst end
end

function BearMod.Brain.recordMovement(bear, mode, dirX, dirY, now, result, reason)
    if not bear or not bear.getAnimalID then return end
    local ai = BearMod.AI[bear:getAnimalID()]
    if not ai then return end
    now = now or BearMod.Clock.now()
    BearMod.Brain.ensure(ai, now)
    mode = mode or "IDLE"
    if ai.movement.mode ~= mode then ai.movement.startedAt = now end
    ai.movement.mode = mode
    if type(dirX) == "number" then ai.movement.headingX = dirX end
    if type(dirY) == "number" then ai.movement.headingY = dirY end
    if result then
        ai.movement.result = result
        ai.movement.resultAt = now
        ai.movement.resultReason = reason
    end
end

local function setAIState(id, state, target, reason)
    local ai = BearMod.AI[id] or {}
    local now = BearMod.Clock.now()
    BearMod.Brain.migrateLegacySearch(ai)
    BearMod.Brain.migrateLegacyCombat(ai, now)
    BearMod.Brain.ensure(ai, now)
    local requestedState = state
    local requestedPhase = BearMod.Brain.LegacyCombatPhases[requestedState]
    if requestedPhase then state = "COMBAT" end
    if state ~= "COMBAT" or ai.gunRetaliationTarget ~= target then
        ai.gunRetaliationTarget = nil
    end
    local sameCombatPhase = state ~= "COMBAT"
        or BearMod.Brain.isCombat(ai, requestedPhase)
    if ai.state == state and ai.target == target and sameCombatPhase then
        return BearMod.Brain.syncLegacy(ai, BearMod.Bears[id],
            now, reason)
    end
    local previousState = ai.state or "none"
    if state ~= "FORAGE" then ai.forageApproachBudget = nil end
    if ai.soundLookActive and BearMod.Noise and BearMod.Noise.stopQuietLook then
        BearMod.Noise.stopQuietLook(BearMod.Bears[id], ai)
    end
    local previousPhase = ai.combatPhase
        or (previousState == "COMBAT" and ai.action and ai.action.phase)
    if previousPhase ~= requestedPhase then ai.closePattern = nil end
    if previousPhase ~= requestedPhase or ai.target ~= target then
        ai.swipeApproachStartedAt = nil
        ai.swipeApproachForced = nil
    end
    if previousPhase == "TELEGRAPH" and requestedPhase ~= "TELEGRAPH" then
        if BearMod.Bears[id] then
            BearMod.finishAttackAnim(BearMod.Bears[id], "hold")
        end
        ai.holdVisual = true
        ai.sneakWalkStartedAt = nil
        ai.shortRushTiming = nil
        ai.shortRushApproachUntil = nil
    end
    if BearMod.Pathing and BearMod.Pathing.clearPursuit then
        BearMod.Pathing.clearPursuit(ai)
    end
    if previousState == "SEARCH" and state ~= "SEARCH" then
        ai.lastSearchType = ai.searchType
        ai.searchType = nil
        ai.searchResumeGoal = nil
        ai.searchTarget = nil
        ai.searchTargetType = nil
        ai.pointX, ai.pointY, ai.pointZ = nil, nil, nil
        ai.arrivedAt = nil
        ai.confirmUntil = nil
        ai.searchTravelUntil = nil
        ai.searchInvestigateMs = nil
        if BearMod.Pathing and BearMod.Pathing.clearPointSearch then
            BearMod.Pathing.clearPointSearch(ai)
        end
    end
    if previousState == "RETREAT" and state ~= "RETREAT" then
        if BearMod.Retreat and BearMod.Retreat.clearPersistentState then
            BearMod.Retreat.clearPersistentState(BearMod.Bears[id])
        end
        if BearMod.WorldForest and BearMod.WorldForest.clearEntryPlan then
            BearMod.WorldForest.clearEntryPlan(BearMod.Bears[id])
        end
        ai.retreatPhase = nil
        ai.retreatSource = nil
        ai.retreatSourceX, ai.retreatSourceY, ai.retreatSourceZ = nil, nil, nil
        ai.retreatEscapeOriginX, ai.retreatEscapeOriginY = nil, nil
        ai.retreatEscapeDirectionX, ai.retreatEscapeDirectionY = nil, nil
        ai.retreatGoalX, ai.retreatGoalY, ai.retreatGoalZ = nil, nil, nil
        ai.retreatDestinationX, ai.retreatDestinationY,
            ai.retreatDestinationZ = nil, nil, nil
        ai.retreatDestinationType = nil
        ai.retreatForestGoal = nil
        ai.retreatForestEntered = nil
        ai.retreatForestOriginX, ai.retreatForestOriginY = nil, nil
        ai.retreatStartedAt = nil
        ai.retreatCommittedUntil = nil
        ai.retreatHardUntil = nil
        ai.retreatRecoveryUntil = nil
        ai.retreatRecoveryStartedAt = nil
        ai.retreatRecoveryApplied = nil
        ai.retreatReplans = nil
        ai.retreatRouteFailures = nil
        ai.retreatSegments = nil
        ai.retreatRetryAt = nil
        ai.retreatContext = nil
        ai.retreatPlanning = nil
        ai.retreatInteriorRetryAt = nil
        ai.retreatInteriorFailures = nil
        ai.retreatInteriorActive = nil
        ai.retreatLastInteriorX, ai.retreatLastInteriorY = nil, nil
        ai.retreatInteriorArrivals = nil
        ai.retreatInteriorIncremental = nil
        ai.retreatThreatLostAt = nil
        ai.retreatLastHitAt = nil
        ai.retreatOffscreenCheckAt = nil
        ai.retreatOffscreenWaiting = nil
        ai.retreatOffscreenLogAt = nil
        if BearMod.Retreat and BearMod.Retreat.RoutePlans then
            BearMod.Retreat.RoutePlans[id] = nil
        end
        if BearMod.Retreat and BearMod.Retreat.FailedAStarCandidates then
            BearMod.Retreat.FailedAStarCandidates[id] = nil
        end
    end
    if previousState == "ENCOUNTER" and state ~= "ENCOUNTER" then
        ai.encounterReaction = nil
        ai.encounterPhase = nil
        ai.encounterStartedAt = nil
        ai.encounterUntil = nil
        ai.encounterStartDistance = nil
        ai.encounterPlayerKey = nil
        ai.encounterDecision = nil
        ai.warningStartDistance = nil
        ai.warningMaxDistance = nil
        ai.warningRetreatSince = nil
        ai.warningRetreatQualified = nil
        ai.warningMotionPhase = nil
        ai.playerEscapeSample = nil
    end
    ai.state = state
    ai.target = target
    ai.changedAt = now
    if state == "COMBAT" then
        ai.combatPhase = requestedPhase or ai.combatPhase or "APPROACH"
        ai.legacyCombatState = requestedState
        if ai.action.phase ~= ai.combatPhase then
            ai.action.startedAt = now
        end
        ai.action.phase = ai.combatPhase
    else
        ai.combatPhase = nil
        ai.legacyCombatState = nil
    end
    -- Visibility hysteresis belongs to one continuous state/target pairing.
    -- Never carry a partially elapsed loss timer into a new target or phase.
    ai.visualLostAt = nil
    ai.visualLostTarget = nil
    ai.visualLostType = nil
    ai.visualLostLogged = nil
    ai.unresolvedFootprintAt = nil
    ai.unresolvedFootprintX = nil
    ai.unresolvedFootprintY = nil
    -- A new committed chase receives a fresh acceleration clock. Re-entering
    -- the same state on later ticks does not restart the ramp.
    if state == "COMBAT" and requestedPhase == "CHARGE" then
        ai.runStartedAt = ai.changedAt
    else
        ai.runStartedAt = nil
        ai.chargeDirX = nil
        ai.chargeDirY = nil
    end
    BearMod.AI[id] = ai
    BearMod.Brain.syncLegacy(ai, BearMod.Bears[id], ai.changedAt, reason)
    if DEBUG_AI_STATE then
        local previousLabel = previousState == "COMBAT"
            and ("COMBAT/" .. tostring(previousPhase)) or previousState
        local nextLabel = state == "COMBAT"
            and ("COMBAT/" .. tostring(ai.combatPhase)) or state
        print(string.format("BMSTATE id=%s %s>%s target=%s dist=%.3f reason=%s",
            tostring(id), previousLabel, nextLabel, debugTargetName(target),
            debugTargetDistance(id, target), tostring(reason or "unspecified")))
    end
    return ai
end

BearMod.Health = BearMod.Health or {}
BearMod.Health.visualApplied = BearMod.Health.visualApplied or {}
BearMod.Personality = BearMod.Personality or {}
BearMod.Retreat = BearMod.Retreat or {}
BearMod.Habitat = BearMod.Habitat or {}
BearMod.Habitat.Cache = BearMod.Habitat.Cache or {}
BearMod.Habitat.CacheCount = BearMod.Habitat.CacheCount or 0
BearMod.WorldForest = BearMod.WorldForest or {}
BearMod.WorldForest.ValidationCache = BearMod.WorldForest.ValidationCache or {}
BearMod.WorldForest.ValidationCacheCount =
    BearMod.WorldForest.ValidationCacheCount or 0

function BearMod.Habitat.spriteName(object)
    if not object then return "" end
    local value = ""
    pcall(function() value = tostring(object:getTextureName() or "") end)
    if value == "" then
        pcall(function()
            local sprite = object:getSprite()
            value = sprite and tostring(sprite:getName() or "") or ""
        end)
    end
    return string.lower(value)
end

function BearMod.Habitat.isRoadFloor(name)
    name = string.lower(tostring(name or ""))
    return name:find("blends_street", 1, true) ~= nil
        or name:find("floors_exterior_street", 1, true) ~= nil
        or name:find("floors_overlay_street", 1, true) ~= nil
        or name:find("parking", 1, true) ~= nil
        or name:find("sidewalk", 1, true) ~= nil
end

function BearMod.Habitat.isNaturalFloor(name)
    name = string.lower(tostring(name or ""))
    return name:find("blends_natural_01", 1, true) ~= nil
        or name:find("floors_exterior_natural", 1, true) ~= nil
end

function BearMod.Habitat.squareDetail(square)
    local result = {
        loaded = square ~= nil, room = false, road = false,
        natural = false, trees = 0, vegetation = 0,
    }
    if not square then return result end
    pcall(function() result.room = square:getRoom() ~= nil end)
    local floor
    pcall(function() floor = square:getFloor() end)
    local floorName = BearMod.Habitat.spriteName(floor)
    result.road = BearMod.Habitat.isRoadFloor(floorName)
    result.natural = not result.road
        and BearMod.Habitat.isNaturalFloor(floorName)

    local objects
    pcall(function() objects = square:getObjects() end)
    if objects then
        for i = 0, objects:size() - 1 do
            local object = objects:get(i)
            local tree = false
            pcall(function() tree = instanceof(object, "IsoTree") end)
            local name = BearMod.Habitat.spriteName(object)
            if tree or name:find("vegetation_trees", 1, true)
                    or name:find("jumbo_tree", 1, true) then
                result.trees = result.trees + 1
                result.natural = not result.road
            elseif name:find("vegetation_foliage", 1, true)
                    or name:find("vegetation_groundcover", 1, true)
                    or name:find("vegetation_ornamental", 1, true) then
                result.vegetation = result.vegetation + 1
                result.natural = not result.road
            end
        end
    end
    return result
end

function BearMod.Habitat.inspectAt(x, y, z, radius, now)
    local cfg = BearMod.HABITAT or {}
    x, y, z = math.floor(x), math.floor(y), math.floor(z or 0)
    radius = math.max(1, math.floor(tonumber(radius)
        or tonumber(cfg.sampleRadius) or 3))
    now = tonumber(now) or BearMod.Clock.now()
    local key = tostring(x) .. ":" .. tostring(y) .. ":" .. tostring(z)
        .. ":" .. tostring(radius)
    local cached = BearMod.Habitat.Cache[key]
    if cached and now < (cached.expiresAt or 0) then return cached end

    local cell = getCell()
    local result = {
        valid = false, reason = "unloaded", x = x, y = y, z = z,
        loaded = 0, natural = 0, roads = 0, rooms = 0,
        trees = 0, vegetation = 0, naturalRatio = 0, roadRatio = 0,
    }
    local center = cell and cell:getGridSquare(x, y, z)
    local centerDetail = BearMod.Habitat.squareDetail(center)
    if centerDetail.loaded then
        for sampleX = x - radius, x + radius do
            for sampleY = y - radius, y + radius do
                local square = cell:getGridSquare(sampleX, sampleY, z)
                local detail = BearMod.Habitat.squareDetail(square)
                if detail.loaded then
                    result.loaded = result.loaded + 1
                    if detail.natural then result.natural = result.natural + 1 end
                    if detail.road then result.roads = result.roads + 1 end
                    if detail.room then result.rooms = result.rooms + 1 end
                    result.trees = result.trees + detail.trees
                    result.vegetation = result.vegetation + detail.vegetation
                end
            end
        end
    end
    if result.loaded > 0 then
        result.naturalRatio = result.natural / result.loaded
        result.roadRatio = result.roads / result.loaded
    end

    local enoughCover = result.trees >= (tonumber(cfg.minTreeCount) or 4)
        or (result.trees >= (tonumber(cfg.minSparseTreeCount) or 2)
            and result.vegetation >= (tonumber(cfg.minVegetationCount) or 8))
    if not centerDetail.loaded then
        result.reason = "unloaded"
    elseif centerDetail.room then
        result.reason = "indoors"
    elseif centerDetail.road then
        result.reason = "road_center"
    elseif not centerDetail.natural then
        result.reason = "artificial_center"
    elseif result.loaded < (tonumber(cfg.minLoadedSquares) or 25) then
        result.reason = "insufficient_loaded_area"
    elseif result.naturalRatio < (tonumber(cfg.minNaturalRatio) or 0.55) then
        result.reason = "insufficient_natural_ground"
    elseif result.roadRatio > (tonumber(cfg.maxRoadRatio) or 0.12) then
        result.reason = "road_edge"
    elseif not enoughCover then
        result.reason = "insufficient_tree_cover"
    else
        result.valid, result.reason = true, "dense_forest"
    end

    result.expiresAt = now + math.max(1000, tonumber(cfg.cacheMs) or 5000)
    if BearMod.Habitat.CacheCount >= math.max(64,
            tonumber(cfg.cacheEntryLimit) or 768) then
        BearMod.Habitat.Cache = {}
        BearMod.Habitat.CacheCount = 0
    end
    if not BearMod.Habitat.Cache[key] then
        BearMod.Habitat.CacheCount = BearMod.Habitat.CacheCount + 1
    end
    BearMod.Habitat.Cache[key] = result
    return result
end

-- The green forest layer displayed by the vanilla world map comes from
-- worldmap-forest.xml, not from live IsoGridSquare vegetation. The generated
-- index stores that layer as one bit per 10x10 world squares, allowing the
-- server to find nearby forest without repeatedly scanning thousands of live
-- squares. Only the final destination receives a small 3x3 physical check.
function BearMod.WorldForest.index()
    return BearModForestIndex
end

function BearMod.WorldForest.inIndexedBounds(x, y)
    local index = BearMod.WorldForest.index()
    if not index then return false end
    local cellSize = tonumber(index.cellSize) or 300
    local cellX, cellY = math.floor(x / cellSize), math.floor(y / cellSize)
    return cellX >= (tonumber(index.minCellX) or 0)
        and cellX <= (tonumber(index.maxCellX) or -1)
        and cellY >= (tonumber(index.minCellY) or 0)
        and cellY <= (tonumber(index.maxCellY) or -1)
end

function BearMod.WorldForest.contains(x, y)
    local index = BearMod.WorldForest.index()
    if not index or not index.cells then return false end
    local cellSize = tonumber(index.cellSize) or 300
    local resolution = tonumber(index.resolution) or 10
    local width = math.floor(cellSize / resolution)
    local cellX, cellY = math.floor(x / cellSize), math.floor(y / cellSize)
    local encoded = index.cells[tostring(cellX) .. ":" .. tostring(cellY)]
    if not encoded then return false end
    local localX, localY = x - cellX * cellSize, y - cellY * cellSize
    local gridX = math.max(0, math.min(width - 1,
        math.floor(localX / resolution)))
    local gridY = math.max(0, math.min(width - 1,
        math.floor(localY / resolution)))
    local bitIndex = gridY * width + gridX
    local digitIndex = math.floor(bitIndex / 4) + 1
    local digit = tonumber(string.sub(encoded, digitIndex, digitIndex), 16) or 0
    local divisor = 2 ^ (3 - math.fmod(bitIndex, 4))
    return math.floor(digit / divisor) % 2 == 1
end

function BearMod.WorldForest.validateDestination(x, y, z, now)
    x, y, z = math.floor(x), math.floor(y), math.floor(z or 0)
    now = tonumber(now) or BearMod.Clock.now()
    local key = tostring(x) .. ":" .. tostring(y) .. ":" .. tostring(z)
    local cached = BearMod.WorldForest.ValidationCache[key]
    if cached and now < (cached.expiresAt or 0) then return cached end
    local result = {
        valid = false, reason = "unloaded", loaded = 0, natural = 0,
        roads = 0, rooms = 0, trees = 0, vegetation = 0,
    }
    local cell = getCell()
    local center = cell and cell:getGridSquare(x, y, z)
    local centerDetail = BearMod.Habitat.squareDetail(center)
    if centerDetail.loaded then
        for sampleX = x - 1, x + 1 do
            for sampleY = y - 1, y + 1 do
                local detail = BearMod.Habitat.squareDetail(
                    cell:getGridSquare(sampleX, sampleY, z))
                if detail.loaded then
                    result.loaded = result.loaded + 1
                    if detail.natural then result.natural = result.natural + 1 end
                    if detail.road then result.roads = result.roads + 1 end
                    if detail.room then result.rooms = result.rooms + 1 end
                    result.trees = result.trees + detail.trees
                    result.vegetation = result.vegetation + detail.vegetation
                end
            end
        end
    end
    if not centerDetail.loaded then
        result.reason = "unloaded"
    elseif centerDetail.room then
        result.reason = "indoors"
    elseif centerDetail.road then
        result.reason = "road_center"
    elseif not centerDetail.natural then
        result.reason = "artificial_center"
    elseif center:isWaterSquare() then
        result.reason = "water"
    elseif BearMod.Navigation.squareCenterBlocked(center)
            or BearMod.Navigation.footprintBlocked(x + 0.5, y + 0.5, z) then
        result.reason = "blocked"
    elseif result.loaded < 5 then
        result.reason = "insufficient_loaded_area"
    elseif result.roads > 1 or result.rooms > 0 then
        result.reason = "developed_edge"
    elseif result.natural < math.max(5, result.loaded * 0.55) then
        result.reason = "insufficient_natural_ground"
    else
        result.valid, result.reason = true, "worldmap_forest"
    end
    result.score = result.trees * 6 + result.vegetation
        + result.natural * 2 - result.roads * 15
    result.expiresAt = now + 3000
    if BearMod.WorldForest.ValidationCacheCount >= 1024 then
        BearMod.WorldForest.ValidationCache = {}
        BearMod.WorldForest.ValidationCacheCount = 0
    end
    if not BearMod.WorldForest.ValidationCache[key] then
        BearMod.WorldForest.ValidationCacheCount =
            BearMod.WorldForest.ValidationCacheCount + 1
    end
    BearMod.WorldForest.ValidationCache[key] = result
    return result
end

function BearMod.WorldForest.findDestination(bear, threat, now)
    if not bear then return nil, false end
    local covered = BearMod.WorldForest.inIndexedBounds(
        bear:getX(), bear:getY())
    if not covered then return nil, false end
    local index = BearMod.WorldForest.index()
    local cfg = BearMod.RETREAT or {}
    local resolution = tonumber(index and index.resolution) or 10
    local radius = math.max(20, tonumber(cfg.forestSearchRadius) or 60)
    local awayX, awayY = BearMod.Retreat.awayVector(bear, threat)
    local minGridX = math.floor((bear:getX() - radius) / resolution)
    local maxGridX = math.floor((bear:getX() + radius) / resolution)
    local minGridY = math.floor((bear:getY() - radius) / resolution)
    local maxGridY = math.floor((bear:getY() + radius) / resolution)
    local candidates = {}
    for gridX = minGridX, maxGridX do
        for gridY = minGridY, maxGridY do
            local x = gridX * resolution + resolution * 0.5
            local y = gridY * resolution + resolution * 0.5
            local dx, dy = x - bear:getX(), y - bear:getY()
            local distance = math.sqrt(dx * dx + dy * dy)
            if distance > 1 and distance <= radius
                    and BearMod.WorldForest.contains(x, y) then
                local direction = (dx * awayX + dy * awayY)
                    / math.max(0.001, distance)
                if not threat or direction >= 0.10 then
                    candidates[#candidates + 1] = {
                        x = x, y = y, distance = distance,
                        direction = direction,
                        -- Distance is primary; direction only breaks nearby
                        -- choices toward the side away from the attacker.
                        score = direction * 25 - distance * 2,
                    }
                end
            end
        end
    end
    table.sort(candidates, function(left, right)
        return left.score > right.score
    end)
    local limit = math.min(#candidates,
        math.max(1, tonumber(cfg.forestIndexValidationLimit) or 4))
    local best, rejected = nil, {}
    for i = 1, limit do
        local candidate = candidates[i]
        local detail = BearMod.WorldForest.validateDestination(
            candidate.x, candidate.y, bear:getZ(), now)
        if detail.valid then
            candidate.type = "WorldMapForest"
            candidate.forest = true
            candidate.habitat = detail
            candidate.score = candidate.score + detail.score
            if not best or candidate.score > best.score then best = candidate end
        else
            rejected[detail.reason] = (rejected[detail.reason] or 0) + 1
        end
    end
    if DEBUG_AI_STATE or DEBUG_HEALTH then
        local reasons = {}
        for reason, count in pairs(rejected) do
            reasons[#reasons + 1] = reason .. ":" .. tostring(count)
        end
        table.sort(reasons)
        print(string.format(
            "BMRETREAT phase=worldmap_forest candidates=%d checked=%d selected=%s goal=%.1f,%.1f rejected=%s",
            #candidates, limit, tostring(best and best.type or "directional"),
            best and best.x or -1, best and best.y or -1,
            table.concat(reasons, ",")))
    end
    return best, true
end

-- Replaces the bounded prototype above with the exact bucketed forest search
-- and adds optional Navigator road-graph guidance for distant destinations.
require "BearMod_LongRoute"

function BearMod.Personality.stableValue(animal, salt)
    local animalType, animalId = "bear", 0
    pcall(function()
        animalType = tostring(animal:getAnimalType() or animalType)
        animalId = tonumber(animal:getAnimalID()) or 0
    end)
    local token = animalType .. ":" .. tostring(animalId)
        .. ":" .. tostring(salt or "temperament")
    local hash = 0
    for i = 1, #token do
        hash = math.fmod(hash * 33 + string.byte(token, i), 10007)
    end
    return hash / 10007
end

function BearMod.Personality.ensure(animal)
    if not animal then return nil end
    local data = animal:getModData()
    local cfg = BearMod.PERSONALITY or {}
    local schema = tonumber(cfg.schemaVersion) or 1
    local changed = data.BearModPersonalitySchema ~= schema
    local function ensureTrait(key, salt, minimum, maximum)
        local value = tonumber(data[key])
        if value == nil or value < 0 or value > 1 or changed then
            minimum = math.max(0, math.min(1, tonumber(minimum) or 0))
            maximum = math.max(minimum,
                math.min(1, tonumber(maximum) or 1))
            value = minimum + (maximum - minimum)
                * BearMod.Personality.stableValue(animal, salt)
            data[key] = value
            changed = true
        end
        return value
    end
    local traits = {
        boldness = ensureTrait("BearModBoldness", "boldness",
            cfg.boldnessMin or 0.20, cfg.boldnessMax or 0.90),
        aggression = ensureTrait("BearModAggression", "aggression",
            cfg.aggressionMin or 0.20, cfg.aggressionMax or 0.95),
        tenacity = ensureTrait("BearModTenacity", "tenacity",
            cfg.tenacityMin or 0.10, cfg.tenacityMax or 0.90),
    }
    data.BearModPersonalitySchema = schema
    if changed and isServer() and animal.transmitModData then
        pcall(function() animal:transmitModData() end)
    end
    return traits
end

-- Persistent, attacker-specific facts used by the later encounter-memory layer.
-- Never store an IsoPlayer object in modData: online IDs and Java object handles
-- are transient and can refer to somebody else after reconnecting.
BearMod.AttackerMemory = BearMod.AttackerMemory or {}
BearMod.AttackerMemory.SCHEMA_VERSION =
    tonumber((BearMod.ATTACKER_MEMORY or {}).schemaVersion) or 3
BearMod.AttackerMemory.MAX_RECORDS =
    tonumber((BearMod.ATTACKER_MEMORY or {}).maxRecords) or 16

function BearMod.AttackerMemory.identity(player)
    if not player or not instanceof(player, "IsoPlayer")
            or instanceof(player, "IsoAnimal") then
        return nil, nil, nil
    end
    local username = nil
    pcall(function() username = player:getUsername() end)
    username = tostring(username or "")

    if isClient() or isServer() then
        local steamId = nil
        pcall(function() steamId = player:getSteamID() end)
        local steamText = tostring(steamId or "")
        if steamText ~= "" and steamText ~= "0" and steamText ~= "-1"
                and steamText ~= "nil" then
            return "steam:" .. steamText, "steam", username
        end
        if username ~= "" then
            return "user:" .. string.lower(username), "username", username
        end
        return nil, nil, nil
    end

    local playerNum = 0
    pcall(function() playerNum = tonumber(player:getPlayerNum()) or 0 end)
    return "single:local:" .. tostring(playerNum), "single", username
end

function BearMod.AttackerMemory.ensure(animal)
    if not animal then return nil end
    local data = animal:getModData()
    if type(data.BearModAttackerMemory) ~= "table" then
        data.BearModAttackerMemory = {}
    end
    data.BearModAttackerMemorySchema =
        BearMod.AttackerMemory.SCHEMA_VERSION
    return data.BearModAttackerMemory
end

function BearMod.AttackerMemory.count(animal)
    local store = BearMod.AttackerMemory.ensure(animal)
    local count = 0
    if store then
        for _, record in pairs(store) do
            if type(record) == "table" then count = count + 1 end
        end
    end
    return count
end

function BearMod.AttackerMemory.evictOldest(store)
    local oldestKey, oldestTime = nil, math.huge
    local count = 0
    for key, record in pairs(store or {}) do
        if type(record) == "table" then
            count = count + 1
            local seenAt = tonumber(record.lastEncounterWorldHours) or -1
            if seenAt < oldestTime then
                oldestKey, oldestTime = key, seenAt
            end
        end
    end
    if count >= BearMod.AttackerMemory.MAX_RECORDS and oldestKey then
        store[oldestKey] = nil
        if DEBUG_AI_STATE or DEBUG_HEALTH then
            print("BMMEMORY phase=evict attacker=" .. tostring(oldestKey)
                .. " lastWorldHours=" .. tostring(oldestTime))
        end
    end
end

function BearMod.AttackerMemory.recordFor(animal, player, create)
    local key, identityKind, username =
        BearMod.AttackerMemory.identity(player)
    if not key then return nil, nil end
    local store = BearMod.AttackerMemory.ensure(animal)
    local record = store and store[key] or nil
    if type(record) ~= "table" and create then
        BearMod.AttackerMemory.evictOldest(store)
        record = {
            schema = BearMod.AttackerMemory.SCHEMA_VERSION,
            attackerKey = key,
            identityKind = identityKind,
            displayName = username,
            hitCount = 0,
            totalDamage = 0,
            maxSingleDamage = 0,
            stageChangeCount = 0,
            severeEntryCount = 0,
            retreatCauseCount = 0,
            retreatHitCount = 0,
            retreatDamage = 0,
        }
        store[key] = record
    end
    if type(record) == "table" then
        record.schema = BearMod.AttackerMemory.SCHEMA_VERSION
        record.identityKind = identityKind
        if username ~= "" then record.displayName = username end
    end
    return record, key
end

function BearMod.AttackerMemory.clamp01(value)
    return math.max(0, math.min(1, tonumber(value) or 0))
end

function BearMod.AttackerMemory.eventStrength(animal, record)
    local maximum = math.max(1,
        tonumber(BearMod.Health.maximumFor(animal)) or 1)
    local totalRatio = math.min(1,
        math.max(0, tonumber(record.totalDamage) or 0) / maximum)
    local singleRatio = math.min(0.35,
        math.max(0, tonumber(record.maxSingleDamage) or 0) / maximum)
    local repeated = math.min(0.15,
        math.max(0, (tonumber(record.hitCount) or 0) - 1) * 0.025)
    local stageWeight = math.min(0.15,
        math.max(0, tonumber(record.stageChangeCount) or 0) * 0.05)
    local severeWeight = (tonumber(record.severeEntryCount) or 0) > 0
        and 0.18 or 0
    local retreatWeight = math.min(0.25,
        math.max(0, tonumber(record.retreatCauseCount) or 0) * 0.12)
    local pursuitWeight = record.attackedDuringRetreat == true and 0.12 or 0
    local retreatDamageWeight = math.min(0.12,
        math.max(0, tonumber(record.retreatDamage) or 0) / maximum * 0.30)
    return BearMod.AttackerMemory.clamp01(
        totalRatio * 0.45 + singleRatio * 0.75 + repeated
        + stageWeight + severeWeight + retreatWeight + pursuitWeight
        + retreatDamageWeight)
end

function BearMod.AttackerMemory.emotionReason(record)
    if record.attackedDuringRetreat == true then
        return "pursued_during_retreat"
    end
    if (tonumber(record.severeEntryCount) or 0) > 0
            and (tonumber(record.retreatCauseCount) or 0) > 0 then
        return "severe_and_retreat"
    end
    if (tonumber(record.retreatCauseCount) or 0) > 0 then
        return "forced_retreat"
    end
    if (tonumber(record.severeEntryCount) or 0) > 0 then
        return "severe_injury"
    end
    if (tonumber(record.hitCount) or 0) > 1 then
        return "repeated_damage"
    end
    return "damage"
end

function BearMod.AttackerMemory.evaluate(animal, record)
    if not animal or type(record) ~= "table" then return false end
    record.schema = BearMod.AttackerMemory.SCHEMA_VERSION
    local cfg = BearMod.ATTACKER_MEMORY or {}
    local traits = BearMod.Personality.ensure(animal) or {}
    local aggression = BearMod.AttackerMemory.clamp01(traits.aggression)
    local boldness = BearMod.AttackerMemory.clamp01(traits.boldness)
    local tenacity = BearMod.AttackerMemory.clamp01(traits.tenacity)
    local strength = BearMod.AttackerMemory.eventStrength(animal, record)
    local revengeTest = animal:getModData().BearModRevengeTest == true
    if revengeTest then strength = math.max(strength, 0.65) end
    local retreat = (tonumber(record.retreatCauseCount) or 0) > 0
        and 1 or 0
    local severe = (tonumber(record.severeEntryCount) or 0) > 0
        and 1 or 0
    local pursuit = record.attackedDuringRetreat == true and 1 or 0
    local repeated = math.min(1,
        math.max(0, (tonumber(record.hitCount) or 0) - 1) / 4)
    local middleAggression = 1 - math.abs(aggression - 0.5) * 2
    local middleBoldness = 1 - math.abs(boldness - 0.5) * 2

    local revengeScore = aggression * 0.40 + tenacity * 0.25
        + strength * 0.25 + pursuit * 0.14 + repeated * 0.08
        - (1 - boldness) * 0.10
    local fearScore = (1 - boldness) * 0.40
        + (1 - aggression) * 0.15 + strength * 0.20
        + retreat * 0.14 + severe * 0.10 + pursuit * 0.08
        - tenacity * 0.05
    local cautionScore = 0.30 + middleAggression * 0.15
        + middleBoldness * 0.15 + (1 - strength) * 0.12

    revengeScore = BearMod.AttackerMemory.clamp01(revengeScore)
    fearScore = BearMod.AttackerMemory.clamp01(fearScore)
    cautionScore = BearMod.AttackerMemory.clamp01(cautionScore)
    local oldEmotion = record.emotion
    local oldStrength = tonumber(record.memoryStrength) or 0
    local oldExpiry = tonumber(record.expiresWorldHours)
    local emotion = nil
    if strength >= (tonumber(cfg.minEmotionStrength) or 0.12) then
        emotion = "CAUTION"
        if revengeScore > cautionScore and revengeScore >= fearScore then
            emotion = "REVENGE"
        elseif fearScore > cautionScore and fearScore > revengeScore then
            emotion = "FEAR"
        end
    end
    if revengeTest then emotion = "REVENGE" end

    record.memoryStrength = strength
    record.emotionScoreRevenge = revengeScore
    record.emotionScoreCaution = cautionScore
    record.emotionScoreFear = fearScore
    record.emotionReason = revengeTest and "debug_revenge_test"
        or BearMod.AttackerMemory.emotionReason(record)
    if emotion then
        record.emotion = emotion
        local durations = cfg.baseDurationHours or {}
        local baseHours = math.max(1,
            tonumber(durations[emotion]) or 72)
        local tenacityFactor = (tonumber(cfg.tenacityDurationMin) or 0.65)
            + tenacity * (tonumber(cfg.tenacityDurationScale) or 1.10)
        local strengthFactor = (tonumber(cfg.strengthDurationMin) or 0.75)
            + strength * (tonumber(cfg.strengthDurationScale) or 0.75)
        local duration = baseHours * tenacityFactor * strengthFactor
        local anchor = tonumber(record.lastEncounterWorldHours)
            or BearMod.Health.worldAgeHours()
        record.memoryDurationHours = duration
        record.expiresWorldHours = anchor + duration
        record.memoryDecayPerHour = strength / duration
        record.lastMemoryDecayWorldHours = anchor
        record.memoryResolvedReason = nil
        record.memoryResolvedWorldHours = nil
        record.lastEmotionUpdatedWorldHours = anchor
        if oldEmotion ~= emotion then
            record.emotionRevision =
                (tonumber(record.emotionRevision) or 0) + 1
            if not record.emotionCreatedWorldHours then
                record.emotionCreatedWorldHours = anchor
            end
        end
    else
        record.emotion = nil
        record.expiresWorldHours = nil
        record.memoryDurationHours = nil
        record.memoryDecayPerHour = nil
        record.lastMemoryDecayWorldHours = nil
    end

    local changed = oldEmotion ~= record.emotion
        or math.abs(oldStrength - strength) > 0.0005
        or oldExpiry ~= tonumber(record.expiresWorldHours)
    if changed and (DEBUG_AI_STATE or DEBUG_HEALTH) then
        print(string.format(
            "BMMEMORY phase=emotion bear=%s attacker=%s emotion=%s>%s strength=%.3f scores=revenge:%.3f,caution:%.3f,fear:%.3f reason=%s expires=%.2f",
            tostring(animal:getAnimalID()), tostring(record.attackerKey),
            tostring(oldEmotion or "none"),
            tostring(record.emotion or "none"), strength,
            revengeScore, cautionScore, fearScore,
            tostring(record.emotionReason),
            tonumber(record.expiresWorldHours) or -1))
    end
    return changed
end

function BearMod.AttackerMemory.archiveEpisode(record)
    if type(record) ~= "table" then return end
    record.lifetimeEpisodeCount =
        (tonumber(record.lifetimeEpisodeCount) or 0) + 1
    record.lifetimeHitCount = (tonumber(record.lifetimeHitCount) or 0)
        + (tonumber(record.hitCount) or 0)
    record.lifetimeTotalDamage =
        (tonumber(record.lifetimeTotalDamage) or 0)
        + (tonumber(record.totalDamage) or 0)
    record.lifetimeRetreatCauseCount =
        (tonumber(record.lifetimeRetreatCauseCount) or 0)
        + (tonumber(record.retreatCauseCount) or 0)

    -- These counters describe the current emotional episode.  Preserve their
    -- lifetime totals above, but do not let an expired incident recreate a
    -- full-strength emotion when the same player causes a later minor event.
    record.hitCount = 0
    record.totalDamage = 0
    record.maxSingleDamage = 0
    record.stageChangeCount = 0
    record.severeEntryCount = 0
    record.retreatCauseCount = 0
    record.retreatHitCount = 0
    record.retreatDamage = 0
    record.attackedDuringRetreat = nil
    record.causedRetreat = nil
    record.severeEntered = nil
end

function BearMod.AttackerMemory.clearEmotion(animal, record, reason, worldHours)
    if type(record) ~= "table" or not record.emotion then return false end
    local oldEmotion = record.emotion
    local oldStrength = tonumber(record.memoryStrength) or 0
    record.previousEmotion = oldEmotion
    record.emotion = nil
    record.memoryStrength = 0
    record.expiresWorldHours = nil
    record.memoryDurationHours = nil
    record.memoryDecayPerHour = nil
    record.lastMemoryDecayWorldHours = tonumber(worldHours)
        or BearMod.Health.worldAgeHours()
    record.memoryResolvedReason = tostring(reason or "resolved")
    record.memoryResolvedWorldHours = record.lastMemoryDecayWorldHours
    record.lastOutcome = string.upper(record.memoryResolvedReason)
    if BearMod.RevengeHunt and BearMod.RevengeHunt.cancelForRecord then
        BearMod.RevengeHunt.cancelForRecord(
            animal, record, "memory_" .. record.memoryResolvedReason)
    end
    BearMod.AttackerMemory.archiveEpisode(record)
    if DEBUG_AI_STATE or DEBUG_HEALTH then
        print(string.format(
            "BMMEMORY phase=resolved bear=%s attacker=%s emotion=%s strength=%.3f reason=%s worldHours=%.2f",
            tostring(animal and animal:getAnimalID() or "none"),
            tostring(record.attackerKey), tostring(oldEmotion), oldStrength,
            record.memoryResolvedReason, record.lastMemoryDecayWorldHours))
    end
    return true
end

function BearMod.AttackerMemory.maintainIfDue(animal, ai, worldHours)
    if not animal or type(ai) ~= "table" then return false end
    worldHours = tonumber(worldHours) or BearMod.Clock.worldAgeHours()
    if worldHours < (tonumber(ai.nextAttackerMemoryMaintenanceHours) or 0) then
        return false
    end
    local changed = BearMod.AttackerMemory.maintain(animal, worldHours)
    ai.nextAttackerMemoryMaintenanceHours = worldHours + math.max(0.25,
        tonumber((BearMod.ATTACKER_MEMORY or {}).maintenanceIntervalHours)
            or 1)
    return changed
end

function BearMod.AttackerMemory.maintainRecord(animal, record, worldHours)
    if type(record) ~= "table" or not record.emotion then return false end
    worldHours = tonumber(worldHours) or BearMod.Health.worldAgeHours()
    local expiry = tonumber(record.expiresWorldHours)
    if expiry and worldHours >= expiry then
        return BearMod.AttackerMemory.clearEmotion(
            animal, record, "memory_expired", worldHours)
    end
    local previousAt = tonumber(record.lastMemoryDecayWorldHours)
        or tonumber(record.lastEncounterWorldHours) or worldHours
    local elapsed = math.max(0, worldHours - previousAt)
    if elapsed <= 0 then return false end
    local strength = BearMod.AttackerMemory.clamp01(record.memoryStrength)
    local rate = math.max(0, tonumber(record.memoryDecayPerHour) or 0)
    if rate <= 0 then
        local duration = math.max(1,
            tonumber(record.memoryDurationHours) or 72)
        rate = strength / duration
        record.memoryDecayPerHour = rate
    end
    local decayed = math.max(0, strength - rate * elapsed)
    record.memoryStrength = decayed
    record.lastMemoryDecayWorldHours = worldHours
    if decayed < (tonumber((BearMod.ATTACKER_MEMORY or {})
            .minEmotionStrength) or 0.12) then
        return BearMod.AttackerMemory.clearEmotion(
            animal, record, "memory_faded", worldHours)
    end
    if (DEBUG_AI_STATE or DEBUG_HEALTH)
            and math.abs(strength - decayed) >= 0.005 then
        print(string.format(
            "BMMEMORY phase=decay bear=%s attacker=%s emotion=%s strength=%.3f>%.3f elapsedHours=%.2f",
            tostring(animal:getAnimalID()), tostring(record.attackerKey),
            tostring(record.emotion), strength, decayed, elapsed))
    end
    return math.abs(strength - decayed) > 0.0005
end

function BearMod.AttackerMemory.maintain(animal, worldHours)
    local changed = false
    local store = BearMod.AttackerMemory.ensure(animal)
    for _, record in pairs(store or {}) do
        if BearMod.AttackerMemory.maintainRecord(
                animal, record, worldHours) then changed = true end
    end
    if changed and isServer() and animal.transmitModData then
        pcall(function() animal:transmitModData() end)
    end
    return changed
end

function BearMod.AttackerMemory.markBearHitPlayer(animal, player)
    local record = BearMod.AttackerMemory.recordFor(animal, player, false)
    if type(record) ~= "table" or not record.emotion then return false end
    local worldHours = BearMod.Health.worldAgeHours()
    if player:isDead() then
        local cleared = BearMod.AttackerMemory.clearEmotion(
            animal, record, "target_died", worldHours)
        if cleared and isServer() and animal.transmitModData then
            pcall(function() animal:transmitModData() end)
        end
        return cleared
    end
    local relief = math.max(0, tonumber((BearMod.ATTACKER_MEMORY or {})
        .successfulHitRelief) or 0.25)
    local before = BearMod.AttackerMemory.clamp01(record.memoryStrength)
    record.memoryStrength = math.max(0, before - relief)
    record.lastMemoryDecayWorldHours = worldHours
    record.lastOutcome = "BEAR_HIT_ATTACKER"
    if record.memoryStrength < (tonumber((BearMod.ATTACKER_MEMORY or {})
            .minEmotionStrength) or 0.12) then
        BearMod.AttackerMemory.clearEmotion(
            animal, record, "revenge_satisfied", worldHours)
    elseif DEBUG_AI_STATE or DEBUG_HEALTH then
        print(string.format(
            "BMMEMORY phase=relief bear=%s attacker=%s emotion=%s strength=%.3f>%.3f reason=bear_hit_attacker",
            tostring(animal:getAnimalID()), tostring(record.attackerKey),
            tostring(record.emotion), before, record.memoryStrength))
    end
    if isServer() and animal.transmitModData then
        pcall(function() animal:transmitModData() end)
    end
    return true
end

function BearMod.AttackerMemory.onPlayerDeath(player)
    if not player or not instanceof(player, "IsoPlayer") then return end
    local worldHours = BearMod.Health.worldAgeHours()
    for _, animal in pairs(BearMod.Bears or {}) do
        local record = BearMod.AttackerMemory.recordFor(
            animal, player, false)
        if type(record) == "table" and record.emotion
                and BearMod.AttackerMemory.clearEmotion(
                    animal, record, "target_died", worldHours) then
            if isServer() and animal.transmitModData then
                pcall(function() animal:transmitModData() end)
            end
        end
    end
end

function BearMod.AttackerMemory.refreshAll(animal)
    local store = BearMod.AttackerMemory.ensure(animal)
    local changed = false
    for key, record in pairs(store or {}) do
        if type(record) == "table" then
            if record.emotion then
                if BearMod.AttackerMemory.maintainRecord(animal, record,
                        BearMod.Health.worldAgeHours()) then
                    changed = true
                end
            elseif not record.memoryResolvedReason
                    and BearMod.AttackerMemory.evaluate(animal, record) then
                changed = true
            end
            if DEBUG_AI_STATE or DEBUG_HEALTH then
                print(string.format(
                    "BMMEMORY phase=restore_record bear=%s attacker=%s emotion=%s strength=%.3f expires=%.2f",
                    tostring(animal:getAnimalID()), tostring(key),
                    tostring(record.emotion or "none"),
                    tonumber(record.memoryStrength) or 0,
                    tonumber(record.expiresWorldHours) or -1))
            end
        end
    end
    if changed and isServer() and animal.transmitModData then
        pcall(function() animal:transmitModData() end)
    end
    return changed
end

-- Return only a live emotional memory. Fact records remain stored after their
-- emotion expires, but must not influence sensing, scoring or pursuit.
function BearMod.AttackerMemory.active(animal, player)
    local record = BearMod.AttackerMemory.recordFor(animal, player, false)
    if type(record) ~= "table" or not record.emotion then return nil end
    local expiry = tonumber(record.expiresWorldHours)
    if expiry and BearMod.Health.worldAgeHours() >= expiry then
        BearMod.AttackerMemory.clearEmotion(
            animal, record, "memory_expired", BearMod.Health.worldAgeHours())
        return nil
    end
    return record
end

function BearMod.AttackerMemory.goalBonus(animal, player)
    local record = BearMod.AttackerMemory.active(animal, player)
    if not record then return 0, nil end
    local cfg = BearMod.ATTACKER_MEMORY or {}
    local base = tonumber((cfg.goalScoreBonus or {})[record.emotion]) or 0
    local strength = BearMod.AttackerMemory.clamp01(record.memoryStrength)
    return base * (0.65 + strength * 0.35), record
end

function BearMod.AttackerMemory.sightDistance(animal, player, baseDistance)
    local record = BearMod.AttackerMemory.active(animal, player)
    baseDistance = math.max(0, tonumber(baseDistance) or 0)
    if not record then return baseDistance, nil end
    local cfg = BearMod.ATTACKER_MEMORY or {}
    local bonus = tonumber((cfg.sightRangeBonus or {})[record.emotion]) or 0
    bonus = bonus + BearMod.AttackerMemory.clamp01(record.memoryStrength)
        * (tonumber(cfg.sightRangeStrengthScale) or 0.12)
    local maximum = math.max(baseDistance,
        tonumber(cfg.sightRangeMaximum) or 34)
    return math.min(maximum, baseDistance * (1 + bonus)), record
end

function BearMod.AttackerMemory.searchDuration(animal, player, baseMs)
    baseMs = math.max(1, tonumber(baseMs) or 7000)
    local record = BearMod.AttackerMemory.active(animal, player)
    if not record then return baseMs, nil end
    local cfg = BearMod.ATTACKER_MEMORY or {}
    local factor = tonumber(
        (cfg.lastSeenSearchFactor or {})[record.emotion]) or 1
    factor = factor + BearMod.AttackerMemory.clamp01(record.memoryStrength)
        * (tonumber((cfg.lastSeenSearchStrengthScale or {})[record.emotion])
            or 0)
    local duration = baseMs * math.max(0.25, factor)
    duration = math.max(tonumber(cfg.lastSeenSearchMinMs) or 2500,
        math.min(tonumber(cfg.lastSeenSearchMaxMs) or 18000, duration))
    return duration, record
end

function BearMod.AttackerMemory.preferenceDuration(animal, player)
    local cfg = BearMod.ATTACKER_MEMORY or {}
    local record = BearMod.AttackerMemory.active(animal, player)
    if not record then return tonumber(cfg.playerPreferenceBaseMs) or 3000 end
    return (tonumber(cfg.playerPreferenceBaseMs) or 3000)
        + BearMod.AttackerMemory.clamp01(record.memoryStrength)
            * (tonumber(cfg.playerPreferenceStrengthMs) or 5000)
end

function BearMod.AttackerMemory.logSearch(animal, player, duration, reason)
    if not BearMod.isDebug("AI_STATE") then return end
    local record = BearMod.AttackerMemory.active(animal, player)
    print(string.format(
        "BMMEMORY phase=last_seen_search bear=%s attacker=%s emotion=%s strength=%.3f durationMs=%d reason=%s",
        tostring(animal:getAnimalID()),
        tostring(BearMod.Encounter and BearMod.Encounter.playerKey
            and BearMod.Encounter.playerKey(player) or player),
        tostring(record and record.emotion or "none"),
        tonumber(record and record.memoryStrength) or 0,
        math.floor(tonumber(duration) or 0), tostring(reason or "lost_sight")))
end

function BearMod.AttackerMemory.fromSound(animal, sound)
    local source = sound and sound.source
    if not source or not instanceof(source, "IsoPlayer")
            or instanceof(source, "IsoAnimal") then
        return nil, nil
    end
    return BearMod.AttackerMemory.active(animal, source), source
end

function BearMod.AttackerMemory.updateEncounter(record, player, worldHours)
    if not record or not player then return end
    record.lastEncounterWorldHours = tonumber(worldHours) or 0
    record.lastX = player:getX()
    record.lastY = player:getY()
    record.lastZ = player:getZ()
end

function BearMod.AttackerMemory.recordDamage(animal, player, damage,
        sourceKind, previousStage, currentStage, worldHours)
    damage = math.max(0, tonumber(damage) or 0)
    if damage <= 0 then return nil end
    local record, key = BearMod.AttackerMemory.recordFor(animal, player, true)
    if not record then return nil end
    BearMod.AttackerMemory.updateEncounter(record, player, worldHours)
    record.hitCount = (tonumber(record.hitCount) or 0) + 1
    record.totalDamage = (tonumber(record.totalDamage) or 0) + damage
    record.maxSingleDamage = math.max(
        tonumber(record.maxSingleDamage) or 0, damage)
    record.lastDamage = damage
    record.lastSourceKind = tostring(sourceKind or "UNKNOWN")
    record.previousHealthStage = previousStage
    record.currentHealthStage = currentStage
    record.lastOutcome = "DAMAGED_BEAR"
    if previousStage and currentStage and previousStage ~= currentStage then
        record.stageChangeCount =
            (tonumber(record.stageChangeCount) or 0) + 1
    end
    if currentStage == "SEVERE" and previousStage ~= "SEVERE" then
        record.severeEntered = true
        record.severeEntryCount =
            (tonumber(record.severeEntryCount) or 0) + 1
    end
    local ai = BearMod.AI[animal:getAnimalID()]
    if ai and ai.state == "RETREAT" then
        record.attackedDuringRetreat = true
        record.retreatHitCount =
            (tonumber(record.retreatHitCount) or 0) + 1
        record.retreatDamage =
            (tonumber(record.retreatDamage) or 0) + damage
        record.lastOutcome = "ATTACKED_DURING_RETREAT"
    end
    BearMod.AttackerMemory.evaluate(animal, record)
    if DEBUG_AI_STATE or DEBUG_HEALTH then
        print(string.format(
            "BMMEMORY phase=damage bear=%s attacker=%s kind=%s hit=%.2f total=%.2f max=%.2f stage=%s>%s retreatHit=%s emotion=%s strength=%.3f",
            tostring(animal:getAnimalID()), tostring(key),
            tostring(record.identityKind), damage, record.totalDamage,
            record.maxSingleDamage, tostring(previousStage),
            tostring(currentStage),
            tostring(record.attackedDuringRetreat == true),
            tostring(record.emotion or "none"),
            tonumber(record.memoryStrength) or 0))
    end
    return record
end

function BearMod.AttackerMemory.markRetreat(animal, player, context)
    local record, key = BearMod.AttackerMemory.recordFor(animal, player, true)
    if not record then return nil end
    local worldHours = BearMod.Health and BearMod.Health.worldAgeHours
        and BearMod.Health.worldAgeHours() or BearMod.Clock.worldAgeHours()
    BearMod.AttackerMemory.updateEncounter(record, player, worldHours)
    record.causedRetreat = true
    record.retreatCauseCount =
        (tonumber(record.retreatCauseCount) or 0) + 1
    record.lastRetreatWorldHours = worldHours
    record.lastRetreatHealthRatio = tonumber(context and context.healthRatio)
    record.lastRetreatBurstRatio = tonumber(context and context.burstRatio)
    record.lastOutcome = "FORCED_RETREAT"
    BearMod.AttackerMemory.evaluate(animal, record)
    if isServer() and animal.transmitModData then
        pcall(function() animal:transmitModData() end)
    end
    if DEBUG_AI_STATE or DEBUG_HEALTH then
        print(string.format(
            "BMMEMORY phase=retreat bear=%s attacker=%s causes=%d hpRatio=%.3f burstRatio=%.3f emotion=%s strength=%.3f",
            tostring(animal:getAnimalID()), tostring(key),
            record.retreatCauseCount,
            tonumber(record.lastRetreatHealthRatio) or -1,
            tonumber(record.lastRetreatBurstRatio) or -1,
            tostring(record.emotion or "none"),
            tonumber(record.memoryStrength) or 0))
    end
    return record
end

function BearMod.Health.worldAgeHours()
    local value = 0
    pcall(function() value = getGameTime():getWorldAgeHours() end)
    return tonumber(value) or 0
end

function BearMod.Health.maximumFor(animal)
    local cfg = BearMod.HEALTH or {}
    local base = tonumber(cfg.max) or 600
    local animalType, id = "bearmale", 0
    pcall(function()
        animalType = string.lower(animal:getAnimalType() or animalType)
        id = tonumber(animal:getAnimalID()) or 0
    end)
    local typeMultiplier = tonumber(cfg.typeMultiplier
        and cfg.typeMultiplier[animalType]) or 1
    local variation = math.max(0, math.min(0.40,
        tonumber(cfg.individualVariation) or 0))
    -- AnimalID is serialized by the engine, so the variation remains stable
    -- through save/load without relying on the global random stream. Keep all
    -- hash arithmetic small: Kahlua can preserve a Java integral value here,
    -- and multiplying that value directly caused an unbounded maximum health.
    local token = animalType .. ":" .. tostring(id)
    local hash = 0
    for i = 1, #token do
        hash = math.fmod(hash * 33 + string.byte(token, i), 2001)
    end
    local bucket = hash / 1000 - 1
    local result = math.floor(base * typeMultiplier
        * (1 + bucket * variation) + 0.5)
    -- Defensive bound for corrupted or externally edited modData/config.
    return math.max(math.floor(base * 0.15),
        math.min(math.floor(base * 1.50), result))
end

function BearMod.Health.stageFor(health, maximum)
    local cfg = BearMod.HEALTH or {}
    local ratio = maximum > 0 and health / maximum or 0
    if ratio <= (tonumber(cfg.severeThreshold) or 0.35) then
        return "SEVERE"
    end
    if ratio <= (tonumber(cfg.injuryThreshold) or 0.65) then
        return "INJURED"
    end
    return "NORMAL"
end

function BearMod.Health.textureForStage(stage)
    local textures = (BearMod.HEALTH or {}).visualTextures or {}
    return textures[stage] or textures.NORMAL or "Bear_Realistic_1"
end

-- Texture state is intentionally runtime-only. On a loaded save the persisted
-- health stage can already be correct while the newly created model still has
-- its breed default, so a modData marker alone would incorrectly skip refresh.
function BearMod.Health.applyStageVisual(animal, stage)
    if not animal then return false end
    local key = tostring(animal:getAnimalID())
    local texture = BearMod.Health.textureForStage(stage)
    if BearMod.Health.visualApplied[key] == stage then
        local current
        pcall(function()
            current = animal:getAnimalVisual():getSkinTexture()
        end)
        if current == texture then return false end
    end
    local ok, err = pcall(function()
        local visual = animal:getAnimalVisual()
        if not visual then error("animal_visual_missing") end
        visual:setSkinTextureName(texture)
        animal:checkUpdateModelTextures()
        animal:resetModelNextFrame()
    end)
    if not ok then
        if DEBUG_HEALTH then
            print("BMHEALTH visual_failed id=" .. key
                .. " stage=" .. tostring(stage)
                .. " texture=" .. tostring(texture)
                .. " error=" .. tostring(err))
        end
        return false
    end
    BearMod.Health.visualApplied[key] = stage
    if DEBUG_HEALTH then
        print("BMHEALTH visual id=" .. key
            .. " stage=" .. tostring(stage)
            .. " texture=" .. tostring(texture))
    end
    return true
end

local function healthGoalConditionForStage(stage, kind)
    local condition = 0
    if stage == "INJURED" then
        condition = (kind == "PLAYER" or kind == "ZOMBIE") and 10
            or (kind == "SOUND" and -5 or 0)
    elseif stage == "SEVERE" then
        condition = (kind == "PLAYER" or kind == "ZOMBIE") and -15
            or (kind == "SOUND" and -10 or 0)
    end
    local cfg = BearMod.HEALTH or {}
    local lock = tonumber((cfg.targetLockFactor or {})[stage]) or 1
    return condition, lock
end

function BearMod.Health.syncStage(animal, data, health, maximum)
    local previous = data.BearModHealthStage
    local stage = BearMod.Health.stageFor(health, maximum)
    data.BearModHealthStage = stage
    local visualChanged = BearMod.Health.applyStageVisual(animal, stage)
    if isServer() and (previous ~= stage or visualChanged) then
        BearMod.sendVisualEvent(animal, "healthVisual", {
            stage = stage,
            texture = BearMod.Health.textureForStage(stage),
        })
    end
    local healthConfig = BearMod.HEALTH or {}
    data.BearModFleeBias = tonumber((healthConfig.fleeBias or {})[stage]) or 0
    if previous ~= stage then
        local ai = BearMod.AI[animal:getAnimalID()]
        if ai then
            ai.healthStage = stage
            -- Re-evaluate the current goal when injury changes rather than
            -- retaining a lock created for a different physical condition.
            if ai.goal then ai.goal.lockedUntil = math.min(
                tonumber(ai.goal.lockedUntil) or 0, BearMod.Clock.now()) end
            local stimulus = ai.goal and ai.goal.stimulus
            if stimulus then
                local condition, lock = healthGoalConditionForStage(
                    stage, stimulus.kind)
                stimulus.score = (tonumber(stimulus.score) or 0)
                    - (tonumber(stimulus.conditionModifier) or 0) + condition
                stimulus.conditionModifier = condition
                stimulus.lockMultiplier = lock
                ai.goal.score = stimulus.score
            end
        end
        if DEBUG_HEALTH then
            print(string.format(
                "BMHEALTH id=%s stage=%s>%s hp=%.2f/%.2f",
                tostring(animal:getAnimalID()), tostring(previous), stage,
                health, maximum))
        end
        return true
    end
    return false
end

function BearMod.Health.ensure(animal)
    local data = animal:getModData()
    local cfg = BearMod.HEALTH or {}
    local schema = tonumber(cfg.schemaVersion) or 3
    local changed = false
    if data.BearModHealthSchema ~= schema
            or type(data.BearModMaxHealth) ~= "number"
            or data.BearModMaxHealth <= 0 then
        local previousMaximum = tonumber(data.BearModMaxHealth)
        local previousHealth = tonumber(data.BearModHealth)
        local ratio = previousMaximum and previousMaximum > 0
            and math.max(0, math.min(1,
                (previousHealth or previousMaximum) / previousMaximum)) or 1
        data.BearModMaxHealth = BearMod.Health.maximumFor(animal)
        data.BearModHealth = data.BearModMaxHealth * ratio
        data.BearModHealthSchema = schema
        changed = true
    elseif type(data.BearModHealth) ~= "number" then
        data.BearModHealth = data.BearModMaxHealth
        changed = true
    end
    data.BearModHealth = math.max(0,
        math.min(data.BearModHealth, data.BearModMaxHealth))
    changed = BearMod.Health.syncStage(animal, data,
        data.BearModHealth, data.BearModMaxHealth) or changed
    if changed and isServer() and animal.transmitModData then
        pcall(function() animal:transmitModData() end)
    end
    return data.BearModHealth, data.BearModMaxHealth,
        data.BearModHealthStage
end

function BearMod.Health.moveFactor(animal, running)
    if not animal then return 1 end
    -- A tactical escape is an adrenaline sprint. Injury still affects combat,
    -- target decisions, hit reactions and later recovery, but it must not make
    -- a severely wounded bear crawl through town until the retreat watchdog.
    -- Also cover the current firearm retaliation combat, including lateral
    -- evasion. This removes injury slowdown, not collisions or hit staggers.
    if running then
        local ai = BearMod.AI[animal:getAnimalID()]
        if ai and ai.state == "RETREAT" and ai.retreatPhase == "ESCAPE" then
            return 1
        end
        if ai and ai.state == "COMBAT" and ai.gunRetaliationTarget
                and ai.target == ai.gunRetaliationTarget then
            return 1
        end
    end
    local _, _, stage = BearMod.Health.ensure(animal)
    local cfg = BearMod.HEALTH or {}
    local factor = tonumber((cfg.movementFactor or {})[stage]) or 1
    if running then
        factor = factor * (tonumber((cfg.chargeFactor or {})[stage]) or 1)
    end
    return math.max(0.25, math.min(1, factor))
end

function BearMod.Health.goalCondition(animal, kind)
    local _, _, stage = BearMod.Health.ensure(animal)
    return healthGoalConditionForStage(stage, kind)
end

function BearMod.Health.recoveryConfig()
    return ((BearMod.HEALTH or {}).recovery) or {}
end

function BearMod.Health.resetRecoveryWindowIfNeeded(data, maximum, nowHours)
    local cfg = BearMod.Health.recoveryConfig()
    local windowHours = math.max(1, tonumber(cfg.windowHours) or 24)
    local started = tonumber(data.BearModRecoveryWindowStartHours)
    if not started or nowHours < started or nowHours - started >= windowHours then
        data.BearModRecoveryWindowStartHours = nowHours
        data.BearModRecoveryWindowAmount = 0
    end
    local cap = maximum * math.max(0,
        tonumber(cfg.dailyCapFraction) or 0.10)
    local used = math.max(0,
        tonumber(data.BearModRecoveryWindowAmount) or 0)
    return math.max(0, cap - used), used, cap
end

function BearMod.Health.trimRecoverySources(data, nowHours)
    local cfg = BearMod.Health.recoveryConfig()
    local memoryHours = math.max(1, tonumber(cfg.sourceMemoryHours) or 48)
    local maximum = math.max(8, tonumber(cfg.sourceMemoryMax) or 64)
    local sources = data.BearModRecoverySources
    if type(sources) ~= "table" then
        sources = {}
        data.BearModRecoverySources = sources
    end
    local count, oldestKey, oldestAt = 0, nil, nil
    for key, value in pairs(sources) do
        local recordedAt = tonumber(value)
        if not recordedAt or nowHours < recordedAt
                or nowHours - recordedAt >= memoryHours then
            sources[key] = nil
        else
            count = count + 1
            if not oldestAt or recordedAt < oldestAt then
                oldestKey, oldestAt = key, recordedAt
            end
        end
    end
    while count >= maximum and oldestKey do
        sources[oldestKey] = nil
        count = count - 1
        oldestKey, oldestAt = nil, nil
        for key, value in pairs(sources) do
            local recordedAt = tonumber(value)
            if recordedAt and (not oldestAt or recordedAt < oldestAt) then
                oldestKey, oldestAt = key, recordedAt
            end
        end
    end
    return sources
end

function BearMod.Health.recover(animal, requested, reason)
    if not animal then return 0, "animal_missing" end
    local health, maximum, stage = BearMod.Health.ensure(animal)
    if health <= 0 or health >= maximum then return 0, "not_missing" end
    local data = animal:getModData()
    local cfg = BearMod.Health.recoveryConfig()
    requested = math.max(0, tonumber(requested) or 0)
    if stage == "SEVERE" then
        requested = requested * math.max(0,
            math.min(1, tonumber(cfg.severeFactor) or 0.50))
    end
    local nowHours = BearMod.Health.worldAgeHours()
    local budget, used, cap = BearMod.Health.resetRecoveryWindowIfNeeded(
        data, maximum, nowHours)
    local amount = math.min(requested, budget, maximum - health)
    if amount <= 0 then return 0, budget <= 0 and "daily_cap" or "zero" end
    data.BearModHealth = health + amount
    data.BearModRecoveryWindowAmount = used + amount
    data.BearModLastRecoveryHours = nowHours
    data.BearModLastRecoveryReason = reason
    BearMod.Health.syncStage(animal, data,
        data.BearModHealth, maximum)
    if isServer() and animal.transmitModData then
        pcall(function() animal:transmitModData() end)
    end
    if DEBUG_HEALTH then
        print(string.format(
            "BMRECOVER id=%s source=%s amount=%.2f hp=%.2f/%.2f daily=%.2f/%.2f stage=%s",
            tostring(animal:getAnimalID()), tostring(reason), amount,
            data.BearModHealth, maximum,
            data.BearModRecoveryWindowAmount, cap,
            tostring(data.BearModHealthStage)))
    end
    return amount, "applied"
end

function BearMod.Health.applyFoodRecovery(animal, actualHungerRestore,
        foodKind, sourceKey)
    if not animal then return 0, "animal_missing" end
    actualHungerRestore = math.max(0,
        tonumber(actualHungerRestore) or 0)
    if actualHungerRestore <= 0 then return 0, "no_hunger_restored" end
    foodKind = string.upper(tostring(foodKind or "CROP"))
    local data = animal:getModData()
    local nowHours = BearMod.Health.worldAgeHours()
    if sourceKey then
        sourceKey = foodKind .. ":" .. tostring(sourceKey)
        local sources = BearMod.Health.trimRecoverySources(data, nowHours)
        if sources[sourceKey] ~= nil then return 0, "source_consumed" end
        -- Record consumption even when the daily healing budget is exhausted;
        -- the same carcass/crop cannot be divided to recover again later.
        sources[sourceKey] = nowHours
    end
    local _, maximum = BearMod.Health.ensure(animal)
    local cfg = BearMod.Health.recoveryConfig()
    local requested = maximum * actualHungerRestore
        * math.max(0,
            tonumber(cfg.foodHealPerHungerPointFraction) or 0.0025)
    local targetCaps = cfg.foodTargetCapFraction or {}
    local targetCap = maximum * math.max(0,
        tonumber(targetCaps[foodKind]) or 0.02)
    return BearMod.Health.recover(animal,
        math.min(requested, targetCap), "FOOD_" .. foodKind)
end

function BearMod.Health.safeForestRecoveryReason(animal, ai, now)
    if not animal or not ai or ai.state ~= "ROAM" then return "not_roam" end
    if ai.convalescing or animal:getModData().BearModConvalescing == true then
        return "retreat_convalescence"
    end
    if ai.target or BearMod.Brain.isCombat(ai) or BearMod.Brain.isSearch(ai)
            or BearMod.HitStaggers[animal:getAnimalID()] then
        return "active_threat"
    end
    local cached = ai.cachedThreatStimulus
    if cached and now < (cached.expiresAt or 0) then return "sensed_threat" end
    local square = animal:getSquare()
    if not square then return "square_missing" end
    local forestType = BearMod.Retreat.currentForestType
        and BearMod.Retreat.currentForestType(animal) or nil
    if not forestType then return "not_forest" end
    local data = animal:getModData()
    local lastDamage = tonumber(data.BearModLastDamageWorldHours)
    local cooldown = math.max(0, tonumber(
        BearMod.Health.recoveryConfig().recentDamageRestCooldownHours) or 6)
    if lastDamage and BearMod.Health.worldAgeHours() - lastDamage < cooldown then
        return "recent_damage"
    end
    return nil
end

function BearMod.Health.applyForestRestRecovery(animal, ai, now)
    local blocked = BearMod.Health.safeForestRecoveryReason(animal, ai, now)
    if blocked then return 0, blocked end
    local _, maximum = BearMod.Health.ensure(animal)
    local fraction = math.max(0,
        tonumber(BearMod.Health.recoveryConfig().forestRestHealFraction)
            or 0.003)
    return BearMod.Health.recover(animal,
        maximum * fraction, "FOREST_REST")
end

function BearMod.Health.applyStabilizationRecovery(animal, ai, now)
    if not animal or not ai or ai.state ~= "RETREAT"
            or ai.retreatPhase ~= "STABILIZE" then
        return 0, "not_stabilizing"
    end
    if ai.retreatRecoveryApplied then return 0, "already_applied" end
    now = now or BearMod.Clock.now()
    if now < (tonumber(ai.retreatRecoveryUntil) or 0) then
        return 0, "still_resting"
    end
    local forestType = BearMod.Retreat.currentForestType
        and BearMod.Retreat.currentForestType(animal) or nil
    if not forestType then return 0, "not_forest" end
    ai.retreatRecoveryApplied = true
    local _, maximum = BearMod.Health.ensure(animal)
    local fraction = math.max(0, tonumber(
        BearMod.Health.recoveryConfig().stabilizationHealFraction) or 0.01)
    return BearMod.Health.recover(animal,
        maximum * fraction, "RETREAT_STABILIZE")
end

local function ensureBearHealth(animal)
    return BearMod.Health.ensure(animal)
end

local HUNGER_MIN = 0
local HUNGER_MAX = 100
local HUNGER_OPPORTUNISTIC = 40
local HUNGER_ACTIVE = 65
local HUNGER_DESPERATE = 85
local FOOD_SCAN_MS = 5000
BearMod.Bait.PURSUIT_SCAN_MS = BearMod.Bait.PURSUIT_SCAN_MS or 750
BearMod.Bait.PURSUIT_LOCK_MS = BearMod.Bait.PURSUIT_LOCK_MS or 2000
BearMod.Bait.ESCAPE_SAMPLE_MS = BearMod.Bait.ESCAPE_SAMPLE_MS or 600
BearMod.Bait.ESCAPE_CHASE_MS = BearMod.Bait.ESCAPE_CHASE_MS or 3000
local FORAGE_ARRIVAL_DIST = 1.15
local HUNT_LOCK_MS = 10000
local ANIMAL_FEAR_SCAN_MS = 750
local ANIMAL_FEAR_RETRY_MS = 1500
-- Let the bear cross its run threshold before prey reacts. This prevents the
-- native flee state from opening the gap while the bear is still walking.
local ANIMAL_FEAR_ENTER_DIST = math.max(0, BearMod.HuntRushDistance - 1.0)
local ANIMAL_FEAR_ENTER_DIST_SQ = ANIMAL_FEAR_ENTER_DIST
    * ANIMAL_FEAR_ENTER_DIST

local PREY_VALUES = {
    chick = 12, chicken = 22, rabbit = 18, turkey = 24,
    lamb = 30, sheep = 42, pig = 48, deer = 50,
    calf = 36, cow = 55, bull = 52,
}

-- Only vanilla Build 42 animals may receive BearMod's native forced-flee
-- command.  Mod animals (for example Companion Dogs) own their movement AI;
-- forcing their behavior here can fight their follow/combat state machines.
-- Keep this as an explicit allowlist instead of reading AnimalDefinitions at
-- runtime because other mods add their own types to that shared table.
BearMod.VanillaFearAnimalTypes = BearMod.VanillaFearAnimalTypes or {
    boar = true,
    buck = true,
    bull = true,
    chick = true,
    cockerel = true,
    cow = true,
    cowcalf = true,
    doe = true,
    ewe = true,
    fawn = true,
    gobblers = true,
    hen = true,
    lamb = true,
    mouse = true,
    mousefemale = true,
    mousepups = true,
    piglet = true,
    rabbuck = true,
    rabdoe = true,
    rabkitten = true,
    raccoonboar = true,
    raccoonkit = true,
    raccoonsow = true,
    ram = true,
    rat = true,
    ratbaby = true,
    ratfemale = true,
    sow = true,
    turkeyhen = true,
    turkeypoult = true,
}

BearMod.CropHungerRestore = BearMod.CropHungerRestore or {}

function BearMod.getPreyFoodValue(animal)
    if not animal then return nil end
    local animalType = ""
    local ok = pcall(function()
        animalType = string.lower(animal:getAnimalType() or "")
    end)
    if not ok then return nil end

    local bestValue, bestLength
    for key, value in pairs(PREY_VALUES) do
        if animalType:find(key, 1, true)
                and (not bestLength or #key > bestLength) then
            bestValue, bestLength = value, #key
        end
    end
    return bestValue
end

function BearMod.getPreyHungerRestore(animal)
    local value = BearMod.getPreyFoodValue(animal)
    return value and value * 0.5 or 0
end

function BearMod.getCropHungerRestore(plant)
    if not plant or not plant.typeOfSeed then return 0 end
    local plantType = tostring(plant.typeOfSeed)
    local cached = BearMod.CropHungerRestore[plantType]
    if type(cached) == "number" then return cached end

    local restore = 0
    pcall(function()
        local props = farming_vegetableconf
            and farming_vegetableconf.props
            and farming_vegetableconf.props[plantType]
        if not props or not props.vegetableName then return end

        local food = instanceItem(props.vegetableName)
        if not food or not food.getHungerChange then return end
        local minYield = tonumber(props.minVeg) or 1
        local maxYield = tonumber(props.maxVeg) or minYield
        local averageYield = (minYield + maxYield) * 0.5
        local vanillaHunger = math.abs(food:getHungerChange() * 100)
        restore = vanillaHunger * averageYield * 0.03
    end)
    restore = math.max(0, restore)
    BearMod.CropHungerRestore[plantType] = restore
    return restore
end

function BearMod.getNativeNeed(animal, stat)
    if not animal or not stat then return nil end

    local value = nil
    local ok = pcall(function()
        local stats = animal:getStats()
        if stats then value = stats:get(stat) end
    end)
    if not ok or type(value) ~= "number" then return nil end
    return math.max(0, math.min(1, value))
end

function BearMod.setNativeNeed(animal, stat, value)
    if not animal or not stat or type(value) ~= "number" then return false end
    value = math.max(0, math.min(1, value))

    local didSet = false
    local ok = pcall(function()
        local stats = animal:getStats()
        if stats then
            stats:set(stat, value)
            didSet = true
        end
    end)
    return ok and didSet
end

function BearMod.getHungerPercent(animal)
    local value = BearMod.getNativeNeed(animal, CharacterStat.HUNGER)
    if value == nil then return nil end

    local percent = value * 100
    animal:getModData().BearModHunger = percent
    return percent
end

function BearMod.setHungerPercent(animal, percent)
    if not animal or type(percent) ~= "number" then return false end
    percent = math.max(0, math.min(100, percent))
    if not BearMod.setNativeNeed(animal, CharacterStat.HUNGER, percent / 100) then
        return false
    end

    animal:getModData().BearModHunger = percent
    BearMod.Brain.syncNeeds(animal, percent, BearMod.getThirstPercent(animal))
    return true
end

function BearMod.getThirstPercent(animal)
    local value = BearMod.getNativeNeed(animal, CharacterStat.THIRST)
    if value == nil then return nil end

    local percent = value * 100
    animal:getModData().BearModThirst = percent
    return percent
end

local function ensureBearNeeds(animal)
    local hunger = BearMod.getHungerPercent(animal)
    local thirst = BearMod.getThirstPercent(animal)
    if hunger ~= nil then
        BearMod.Brain.syncNeeds(animal, hunger, thirst)
        return hunger
    end

    -- Build 42 normally exposes CharacterStat.HUNGER. Keep the last mirror only
    -- as a compatibility fallback if another mod temporarily blocks that API.
    local data = animal:getModData()
    local fallback = type(data.BearModHunger) == "number" and data.BearModHunger or 0
    data.BearModHunger = math.max(HUNGER_MIN, math.min(HUNGER_MAX, fallback))
    BearMod.Brain.syncNeeds(animal, data.BearModHunger, thirst)
    return data.BearModHunger
end

function BearMod.Health.finishConvalescence(animal, ai, reason)
    if not animal then return end
    local data = animal:getModData()
    data.BearModConvalescing = false
    data.BearModConvalescenceEndedHours = BearMod.Health.worldAgeHours()
    data.BearModConvalescenceEndReason = reason
    data.BearModConvalescenceStartedHours = nil
    data.BearModConvalescenceEndHours = nil
    data.BearModConvalescenceNextPulseHours = nil
    data.BearModConvalescenceStartHealth = nil
    data.BearModConvalescenceTargetHealth = nil
    data.BearModConvalescenceAnchorX = nil
    data.BearModConvalescenceAnchorY = nil
    data.BearModConvalescenceAnchorZ = nil
    if ai then
        ai.convalescing = false
        ai.convalescenceAnchorX = nil
        ai.convalescenceAnchorY = nil
        ai.convalescenceAnchorZ = nil
        ai.roamX, ai.roamY, ai.roamZ = nil, nil, nil
        ai.roamGoalUntil = nil
        BearMod.Pathing.clearRoam(ai)
    end
    if (reason == "health_target" or reason == "time_limit")
            and BearMod.RevengeHunt
            and BearMod.RevengeHunt.armAfterRecovery then
        BearMod.RevengeHunt.armAfterRecovery(animal, reason)
    end
    if isServer() and animal.transmitModData then
        pcall(function() animal:transmitModData() end)
    end
    if DEBUG_AI_STATE or DEBUG_HEALTH then
        local health, maximum, stage = BearMod.Health.ensure(animal)
        print(string.format(
            "BMRECOVER id=%s phase=convalescence_end reason=%s hp=%.2f/%.2f stage=%s hunger=%.2f",
            tostring(animal:getAnimalID()), tostring(reason), health,
            maximum, tostring(stage), ensureBearNeeds(animal)))
    end
end

function BearMod.Health.startConvalescence(animal, ai, now)
    if not animal or not ai then return false end
    local data = animal:getModData()
    local health, maximum = BearMod.Health.ensure(animal)
    local cfg = BearMod.Health.recoveryConfig()
    local nowHours = BearMod.Health.worldAgeHours()
    local minimumGain = maximum * math.max(0, tonumber(
        cfg.convalescenceMinimumGainFraction) or 0.12)
    local exitHealth = maximum * math.max(0, math.min(1, tonumber(
        cfg.convalescenceExitHealthFraction) or 0.36))
    local targetHealth = math.min(maximum,
        math.max(health + minimumGain, exitHealth))
    local maximumHours = math.max(1,
        tonumber(cfg.convalescenceMaximumHours) or 24)
    local pulseHours = math.max(0.25,
        tonumber(cfg.convalescencePulseHours) or 1)

    data.BearModConvalescing = true
    data.BearModConvalescenceStartedHours = nowHours
    data.BearModConvalescenceEndHours = nowHours + maximumHours
    data.BearModConvalescenceNextPulseHours = nowHours + pulseHours
    data.BearModConvalescenceStartHealth = health
    data.BearModConvalescenceTargetHealth = targetHealth
    data.BearModConvalescenceAnchorX = animal:getX()
    data.BearModConvalescenceAnchorY = animal:getY()
    data.BearModConvalescenceAnchorZ = math.floor(animal:getZ())
    ai.convalescing = true
    ai.convalescenceAnchorX = data.BearModConvalescenceAnchorX
    ai.convalescenceAnchorY = data.BearModConvalescenceAnchorY
    ai.convalescenceAnchorZ = data.BearModConvalescenceAnchorZ
    ai.roamX, ai.roamY, ai.roamZ = nil, nil, nil
    ai.roamGoalUntil = nil
    ai.nextRoamRestAt = (now or BearMod.Clock.now()) + ZombRand(
        math.floor(tonumber(cfg.convalescenceMoveMinMs) or 10000),
        math.floor(tonumber(cfg.convalescenceMoveMaxMs) or 20000) + 1)
    BearMod.Pathing.clearRoam(ai)
    if isServer() and animal.transmitModData then
        pcall(function() animal:transmitModData() end)
    end
    if DEBUG_AI_STATE or DEBUG_HEALTH then
        print(string.format(
            "BMRECOVER id=%s phase=convalescence_start hp=%.2f/%.2f target=%.2f maxHours=%.2f anchor=%.2f,%.2f",
            tostring(animal:getAnimalID()), health, maximum, targetHealth,
            maximumHours, animal:getX(), animal:getY()))
    end
    return true
end

function BearMod.Health.restoreConvalescence(animal, ai)
    if not animal or not ai then return false end
    local data = animal:getModData()
    if data.BearModConvalescing ~= true then
        ai.convalescing = false
        return false
    end
    ai.convalescing = true
    ai.convalescenceAnchorX = tonumber(data.BearModConvalescenceAnchorX)
        or animal:getX()
    ai.convalescenceAnchorY = tonumber(data.BearModConvalescenceAnchorY)
        or animal:getY()
    ai.convalescenceAnchorZ = tonumber(data.BearModConvalescenceAnchorZ)
        or math.floor(animal:getZ())
    return true
end

function BearMod.Health.updateConvalescence(animal, ai, now)
    if not BearMod.Health.restoreConvalescence(animal, ai) then return false end
    local data = animal:getModData()
    local cfg = BearMod.Health.recoveryConfig()
    local nowHours = BearMod.Health.worldAgeHours()
    local health, maximum = BearMod.Health.ensure(animal)
    local target = tonumber(data.BearModConvalescenceTargetHealth)
        or maximum
    local started = tonumber(data.BearModConvalescenceStartedHours)
        or nowHours
    local lastDamage = tonumber(data.BearModLastDamageWorldHours)
    if lastDamage and lastDamage > started + 0.0001 then
        BearMod.Health.finishConvalescence(animal, ai, "damaged_again")
        return false
    end
    if health >= target then
        BearMod.Health.finishConvalescence(animal, ai, "health_target")
        return false
    end
    if ensureBearNeeds(animal) >= math.max(0, tonumber(
            cfg.convalescenceHungerExit) or 85) then
        BearMod.Health.finishConvalescence(animal, ai, "desperate_hunger")
        return false
    end
    if not (BearMod.Retreat.currentForestType
            and BearMod.Retreat.currentForestType(animal)) then
        BearMod.Health.finishConvalescence(animal, ai, "left_forest")
        return false
    end

    local pulseHours = math.max(0.25,
        tonumber(cfg.convalescencePulseHours) or 1)
    local nextPulse = tonumber(data.BearModConvalescenceNextPulseHours)
        or (nowHours + pulseHours)
    local endHours = tonumber(data.BearModConvalescenceEndHours)
        or (started + 24)
    -- Apply every pulse that became due before the recovery deadline first.
    -- Previously the time-limit branch ran before this calculation, so a bear
    -- streamed out for the whole recovery window returned with no healing.
    local recoveryClock = math.min(nowHours, endHours)
    if recoveryClock >= nextPulse then
        local maximumPulses = math.max(1,
            math.ceil(math.max(0, endHours - started) / pulseHours) + 1)
        local pulses = math.min(maximumPulses,
            math.floor((recoveryClock - nextPulse) / pulseHours) + 1)
        data.BearModConvalescenceNextPulseHours =
            nextPulse + pulses * pulseHours
        local fraction = math.max(0,
            tonumber(cfg.convalescenceHealFraction) or 0.02)
        local recovered, result = BearMod.Health.recover(animal,
            maximum * fraction * pulses, "RETREAT_CONVALESCENCE")
        health = BearMod.Health.ensure(animal)
        if DEBUG_AI_STATE or DEBUG_HEALTH then
            print(string.format(
                "BMRECOVER id=%s phase=convalescence_pulse pulses=%d recover=%.2f result=%s hp=%.2f target=%.2f elapsedHours=%.2f",
                tostring(animal:getAnimalID()), pulses, recovered,
                tostring(result), health, target, nowHours - started))
        end
        if health >= target then
            BearMod.Health.finishConvalescence(animal, ai,
                "health_target")
            return false
        end
    end
    if nowHours >= endHours then
        BearMod.Health.finishConvalescence(animal, ai, "time_limit")
        return false
    end
    return true
end

function BearMod.Health.isConvalescencePoint(animal, ai, x, y, z)
    if not animal or not ai or not ai.convalescing then return true end
    local cfg = BearMod.Health.recoveryConfig()
    local radius = math.max(3,
        tonumber(cfg.convalescenceRoamRadius) or 10)
    local dx = x - (ai.convalescenceAnchorX or animal:getX())
    local dy = y - (ai.convalescenceAnchorY or animal:getY())
    if dx * dx + dy * dy > radius * radius then return false end
    if math.floor(z or animal:getZ()) ~= math.floor(
            ai.convalescenceAnchorZ or animal:getZ()) then
        return false
    end
    if BearMod.WorldForest.inIndexedBounds(x, y) then
        return BearMod.WorldForest.contains(x, y)
    end
    return BearMod.Habitat.inspectAt(x, y, z).valid == true
end

-- Hook animals are live IsoAnimal render proxies created by vanilla
-- butchering, not active wildlife.  Registering one hands its animation and
-- movement back to BearMod AI, which replaces the onhook pose with the normal
-- quadruped locomotion pose.
local function isAnimalOnHook(animal)
    if not animal or not animal.isOnHook then return false end
    local onHook = false
    local ok = pcall(function() onHook = animal:isOnHook() end)
    return ok and onHook == true
end

function BearMod.registerBear(animal)
    if not animal or not animal.getAnimalID then return end
    if isAnimalOnHook(animal) then return end
    local id = animal:getAnimalID()
    local data = animal:getModData()
    -- modData is serialized with the native IsoAnimal.  The Lua registries
    -- below are intentionally transient, so this marker lets a loaded bear be
    -- reattached to BearMod after continuing a save or streaming its chunk in.
    data.BearModBear = true
    BearMod.NetworkIdentity.register(animal)
    BearMod.Bears[id] = animal
    BearMod.ChargeArmed[id] = false
    local ai = setAIState(id, "ROAM", nil, "registered")
    ai.personality = BearMod.Personality.ensure(animal)
    local rememberedAttackers = BearMod.AttackerMemory.count(animal)
    if (DEBUG_AI_STATE or DEBUG_HEALTH) and ai.personality then
        print(string.format(
            "BMPERSONALITY id=%s bold=%.3f aggression=%.3f tenacity=%.3f",
            tostring(id), ai.personality.boldness,
            ai.personality.aggression, ai.personality.tenacity))
        if rememberedAttackers > 0 then
            print("BMMEMORY phase=restore bear=" .. tostring(id)
                .. " records=" .. tostring(rememberedAttackers))
        end
    end
    ensureBearHealth(animal)
    ensureBearNeeds(animal)
    if rememberedAttackers > 0 then
        BearMod.AttackerMemory.refreshAll(animal)
    end
    if BearMod.Retreat and BearMod.Retreat.restorePersistentState then
        ai = BearMod.Retreat.restorePersistentState(animal, ai) or ai
    end
    -- Bear37 must never spend a render update with every custom selector off.
    -- Freshly spawned and streamed-in IsoAnimals can remain in a native Walk
    -- ActionState before their first AI tick; keeping the proven frozen Run
    -- track selected makes the body visible until locomotion/alert takes over.
    pcall(function()
        animal:setVariable("bPathfind", false)
        animal:setVariable("animalRunning", false)
        animal:setVariable("bearChase", false)
        animal:setVariable("bearWalk", false)
        animal:setVariable("bearHold", true)
    end)
    BearMod.Retirement.track(animal)
end

local nextBearRegistrySyncAt = 0
local BEAR_REGISTRY_SYNC_MS = 5000

local function syncLoadedBearRegistry()
    if isClient() or not BearMod.isEnabled() then return end
    local now = getTimestampMs()
    if now < nextBearRegistrySyncAt then return end
    nextBearRegistrySyncAt = now + BEAR_REGISTRY_SYNC_MS

    local cell = getCell()
    local animals = nil
    if cell then pcall(function() animals = cell:getAnimals() end) end
    if not animals then return end

    for index = 0, animals:size() - 1 do
        local animal = animals:get(index)
        local ok, animalType, id, alive, data, onHook = pcall(function()
            return animal:getAnimalType(), animal:getAnimalID(),
                animal:getSquare() ~= nil and animal:getHealth() > 0,
                animal:getModData(), animal:isOnHook()
        end)
        local isBear = ok and (animalType == "bearmale"
            or animalType == "bearfemale" or animalType == "bearcub"
            or (data and data.BearModBear == true))
        if isBear and alive and not onHook and not (data and data.BearModDead)
                and BearMod.Bears[id] ~= animal then
            BearMod.registerBear(animal)
            local ai = BearMod.AI[id]
            if ai then
                -- Give the renderer one short, stable locomotion handoff after
                -- native save loading before normal sensing resumes.
                -- Registry polling uses wall time; AI deadlines use simulation
                -- time so pauses/loading cannot extend this half-second hold.
                ai.settleUntil = BearMod.Clock.now() + 500
            end
            pcall(function()
                animal:setVariable("bearChase", false)
                animal:setVariable("bearWalk", true)
                animal:setVariable("animalRunning", false)
            end)
            print("BMPERSIST recovered id=" .. tostring(id)
                .. " type=" .. tostring(animalType))
        end
    end
end

function BearMod.unregisterBear(animal, reason)
    if not animal or not animal.getAnimalID then return end
    local id = animal:getAnimalID()
    BearMod.Bears[id] = nil
    BearMod.Attacks[id] = nil
    BearMod.ObstacleStrikes[id] = nil
    BearMod.ChargeArmed[id] = nil
    BearMod.DamageGuards[id] = nil
    BearMod.DamageActions[id] = nil
    BearMod.HitStaggers[id] = nil
    BearMod.BallisticsTargets[id] = nil
    BearMod.GunResponse.records[id] = nil
    BearMod.HealthLabelAt[id] = nil
    if BearMod.PathJobs and BearMod.PathJobs.jobs then
        BearMod.PathJobs.jobs[id] = nil
    end
    if BearMod.Health and BearMod.Health.visualApplied then
        BearMod.Health.visualApplied[tostring(id)] = nil
    end
    BearMod.AI[id] = nil
    BearMod.Navigation[id] = nil
    BearMod.AIDebugNextAt[id] = nil
    BearMod.CollisionDebugNextAt[id] = nil
    BearMod.SightDebugNextAt[id] = nil
    BearMod.RecoveryVisualState[id] = nil
    if BearMod.MoveSync then
        BearMod.MoveSync.last[id] = nil
        BearMod.MoveSync.sequence[id] = nil
        BearMod.MoveSync.announced[id] = nil
        local networkId = BearMod.clientAnimalId(animal)
        BearMod.MoveSync.nativeLast[id] = nil
        BearMod.MoveSync.nativeAnnounced[id] = nil
        BearMod.MoveSync.nativeFailed[id] = nil
        BearMod.MoveSync.nativeMode[id] = nil
        BearMod.MoveSync.nativeModeSentAt[id] = nil
        BearMod.MoveSync.nativeAssistAt[id] = nil
        if networkId ~= nil then
            BearMod.RecoveryVisualState[networkId] = nil
            BearMod.MoveSync.last[networkId] = nil
            BearMod.MoveSync.sequence[networkId] = nil
            BearMod.MoveSync.announced[networkId] = nil
            BearMod.MoveSync.nativeLast[networkId] = nil
            BearMod.MoveSync.nativeAnnounced[networkId] = nil
            BearMod.MoveSync.nativeFailed[networkId] = nil
            BearMod.MoveSync.nativeMode[networkId] = nil
            BearMod.MoveSync.nativeModeSentAt[networkId] = nil
            BearMod.MoveSync.nativeAssistAt[networkId] = nil
        end
    end
    if BearMod.VisualEventSync then
        local networkId = BearMod.clientAnimalId(animal)
        BearMod.VisualEventSync.sequence[id] = nil
        if networkId ~= nil then
            BearMod.VisualEventSync.sequence[networkId] = nil
        end
    end
end

function BearMod.Health.isFirearm(weapon)
    if not weapon then return false end
    local ranged = false
    pcall(function()
        if weapon.isRanged then ranged = weapon:isRanged() end
        if not ranged and weapon.isAimedFirearm then
            ranged = weapon:isAimedFirearm()
        end
        if not ranged and weapon.getSubCategory then
            ranged = tostring(weapon:getSubCategory()) == "Firearm"
        end
    end)
    return ranged == true
end

-- Fletcher: Archery Overhaul with "Arrows Fly" on. The bow's vanilla range is
-- cut to 0.5 tiles, so the custom ray cannot reach; the flying arrow's own
-- validated Hit is the damage authority instead (on a server it is applied by
-- [KentuckyExpress] Archery Fix / KentuckyExpress_FletcherAnimalHit.lua).
function BearMod.Health.isFletcherFlight(weapon)
    local F = Fletcher
    if not F or not weapon or not F.isBow or not F.projectileMode then
        return false
    end
    local flying = false
    pcall(function()
        flying = F.isBow(weapon) == true and F.projectileMode() == true
    end)
    return flying
end

function BearMod.Health.applyDamage(animal, amount, attacker, sourceKind)
    local health, maximum = BearMod.Health.ensure(animal)
    amount = math.max(0, tonumber(amount) or 0)
    local data = animal:getModData()
    local previousStage = BearMod.Health.stageFor(health, maximum)
    local damageNow = BearMod.Clock.now()
    local retreatCfg = BearMod.RETREAT or {}
    local damageWindow = math.max(500,
        tonumber(retreatCfg.recentDamageWindowMs) or 3500)
    local windowStarted = tonumber(data.BearModRecentDamageStartedAt)
    if not windowStarted or damageNow < windowStarted
            or damageNow - windowStarted > damageWindow then
        data.BearModRecentDamageStartedAt = damageNow
        data.BearModRecentDamageAmount = 0
    end
    data.BearModRecentDamageAmount =
        (tonumber(data.BearModRecentDamageAmount) or 0) + amount
    data.BearModHealth = math.max(0, health - amount)
    data.BearModLastDamageAt = damageNow
    data.BearModLastDamageWorldHours = BearMod.Health.worldAgeHours()
    if sourceKind == "GUN" and amount > 0 then
        local worldHours = data.BearModLastDamageWorldHours
        local start = tonumber(data.BearModGunWindowStartHours)
        if not start or worldHours - start > 6 then
            data.BearModGunWindowStartHours = worldHours
            data.BearModGunDamage = 0
        end
        data.BearModGunDamage = (tonumber(data.BearModGunDamage) or 0) + amount
    end
    BearMod.Health.syncStage(animal, data,
        data.BearModHealth, maximum)
    BearMod.AttackerMemory.recordDamage(animal, attacker,
        math.max(0, health - data.BearModHealth), sourceKind,
        previousStage, data.BearModHealthStage,
        data.BearModLastDamageWorldHours)
    if isServer() and animal.transmitModData then
        pcall(function() animal:transmitModData() end)
    end
    return data.BearModHealth, maximum
end

local function isHumanPlayer(character)
    -- IsoAnimal derives from IsoPlayer in Build 42. Explicitly exclude it so
    -- only a real human/player weapon hit can interrupt the bear.
    return character and instanceof(character, "IsoPlayer")
        and not instanceof(character, "IsoAnimal")
end

-- A confirmed player hit owns the target briefly. This is separate from the
-- sound-adaptation memory: a missed shot may scare the bear, while a damaging
-- shot provokes retaliation against the known attacker.
BearMod.PLAYER_HIT_RETALIATION_MS =
    BearMod.PLAYER_HIT_RETALIATION_MS or 5000

local function beginPlayerHitStagger(bear, attacker, now, firearm)
    if not bear or not isHumanPlayer(attacker) then return end
    local id = bear:getAnimalID()
    -- Do not restart or extend an active reaction under rapid automatic fire.
    -- The current clip must finish before a later attack may stagger again.
    if BearMod.HitStaggers[id] then return false end
    if not firearm and not BearMod.CombatTiming.canMeleeStagger(bear, now) then return false end
    if firearm and not BearMod.GunResponse.canStagger(bear, now) then return false end
    -- Interrupt only after all stagger gates pass. Weak/resisted hits never
    -- enter here, so their active strike/telegraph/recovery remains intact.
    if not firearm and BearMod.AI[id] and BearMod.AI[id].state == "COMBAT" then
        BearMod.Health.resumeMeleeCombat(id, bear, attacker, false)
    end
    local duration = (BearMod.HEALTH
        and BearMod.HEALTH.playerHitReactionDurationMs) or 800
    duration = BearMod.CombatTiming.duration("hitStagger",
        math.max(100, tonumber(duration) or 800))
    if firearm then BearMod.GunResponse.staggerStarted(bear, now, duration) end
    if not firearm then BearMod.CombatTiming.protectMeleeStagger(bear, now + duration) end
    BearMod.HitStaggers[id] = {
        animal = bear,
        attacker = attacker,
        startedAt = now,
        untilAt = now + duration,
        firearm = firearm == true,
    }
    -- A player hit genuinely interrupts a strike or obstacle swipe. Select the
    -- native hitreaction destination first, then release Bear37's custom
    -- locomotion selectors. This prevents a selectors=none render frame.
    BearMod.Attacks[id] = nil
    BearMod.ObstacleStrikes[id] = nil
    pcall(function()
        bear:setAttackedBy(attacker)
        bear:setVariable("BearModHitStagger", true)
        bear:setHitReaction("hitreact")
        bear:setVariable("bearHold", true)
        bear:setVariable("bearSneak", false)
        bear:setVariable("bPathfind", false)
        bear:setVariable("bMoving", false)
        -- Native isAnimalAttacking/isAnimalEating are read-only callbacks.
        -- Custom attacks were cancelled above; release Bear37 selectors below.
        bear:setVariable("animalRunning", false)
        bear:setVariable("bearChase", false)
        bear:setVariable("bearWalk", false)
        bear:setVariable("bearRecovery", false)
        bear:setVariable("bearAttackRun", false)
        bear:setVariable("bearAttackStand", false)
        bear:setVariable("bearAttackTurn", false)
        bear:setVariable("bearEating", false)
        bear:stopAllMovementNow()
        bear:getBehavior():setBlockMovement(true)
    end)
    if isServer() then
        BearMod.sendVisualEvent(bear, "hitReactionAnim", { duration = duration })
    end
    -- Destination hitreact/Hold is now selected on both server and clients;
    -- release ALERT afterwards so no frame is left without a Bear37 selector.
    if BearMod.setAlertAnim then BearMod.setAlertAnim(bear, nil) end
    if DEBUG_HEALTH then
        print(string.format("BMHITREACT id=%s phase=start attacker=%s duration=%d",
            tostring(id), tostring(attacker), duration))
    end
    return true
end

function BearMod.finishPlayerHitStagger(id, bear)
    if BearMod.HitStaggers[id] and not BearMod.HitStaggers[id].firearm then
        BearMod.CombatTiming.protectMeleeStagger(bear, BearMod.Clock.now())
    end
    if BearMod.HitStaggers[id] and BearMod.HitStaggers[id].firearm then
        BearMod.GunResponse.record(bear).staggerAllowedAt = BearMod.Clock.now()
            + BearMod.GunResponse.config.mobileMs
    end
    -- ActiveAnimFinishing returns the non-loop clip to Idle. Keep Hold as the
    -- gapless destination for one AI tick; CHARGE resumes on the next tick.
    pcall(function()
        bear:setVariable("bearHold", true)
        bear:setVariable("BearModHitStagger", false)
        bear:setVariable("bearRecovery", false)
        bear:setVariable("bearWalk", false)
        bear:setVariable("bearChase", false)
        bear:setVariable("bearAttackRun", false)
        bear:setVariable("bearAttackStand", false)
        bear:getBehavior():setBlockMovement(false)
    end)
    BearMod.HitStateRelease.finish(bear)
    BearMod.HitStaggers[id] = nil
    local resumeAI = BearMod.AI[id]
    if resumeAI and resumeAI.meleeHitReplan then
        resumeAI.meleeHitReplan = nil
        if resumeAI.state == "COMBAT" then
            BearMod.Health.resumeMeleeCombat(id, bear, resumeAI.target, true)
        end
    end
    if isServer() then
        BearMod.sendVisualEvent(bear, "finishHitReactionAnim", { mode = "hold" })
    end
    if DEBUG_HEALTH then
        print("BMHITREACT id=" .. tostring(id) .. " phase=finish")
    end
end

function BearMod.Health.weaponDamageDiagnostic(wielder, victim, weapon)
    local result = {
        weaponType = "none",
        weaponName = "none",
        distance = -1,
        minDamage = -1,
        maxDamage = -1,
        critChance = -1,
        critMultiplier = -1,
        minRange = -1,
        maxRange = -1,
        hitChance = -1,
        projectileCount = -1,
        aimingLevel = -1,
    }
    pcall(function()
        if weapon then
            if weapon.getFullType then
                result.weaponType = tostring(weapon:getFullType())
            end
            if weapon.getName then
                result.weaponName = tostring(weapon:getName())
            end
            if weapon.getMinDamage then
                result.minDamage = tonumber(weapon:getMinDamage()) or -1
            end
            if weapon.getMaxDamage then
                result.maxDamage = tonumber(weapon:getMaxDamage()) or -1
            end
            if weapon.getCriticalChance then
                result.critChance = tonumber(weapon:getCriticalChance()) or -1
            end
            if weapon.getCriticalDamageMultiplier then
                result.critMultiplier = tonumber(
                    weapon:getCriticalDamageMultiplier()) or -1
            end
            if weapon.getMinRange then
                result.minRange = tonumber(weapon:getMinRange()) or -1
            end
            if weapon.getMaxRange then
                result.maxRange = tonumber(weapon:getMaxRange()) or -1
            end
            if weapon.getHitChance then
                result.hitChance = tonumber(weapon:getHitChance()) or -1
            end
            if weapon.getProjectileCount then
                result.projectileCount = tonumber(weapon:getProjectileCount()) or -1
            end
        end
        if wielder and victim then
            local dx = wielder:getX() - victim:getX()
            local dy = wielder:getY() - victim:getY()
            result.distance = math.sqrt(dx * dx + dy * dy)
        end
        if wielder and Perks and Perks.Aiming and wielder.getPerkLevel then
            result.aimingLevel = tonumber(wielder:getPerkLevel(Perks.Aiming)) or -1
        end
    end)
    return result
end

-- OnWeaponHitCharacter runs from inside IsoGameCharacter.Hit, before the
-- engine checks avoidDamage. Cancel normalized animal damage for this hit and
-- account for it in the bear's persistent individual health pool instead.
local function onWeaponHitCharacter(wielder, victim, weapon, damage, synthetic, shotKey)
    if isClient() or not victim or not victim.getAnimalID then return end
    local id = victim:getAnimalID()
    if BearMod.Bears[id] ~= victim then return end

    local sourceKind = BearMod.Health.isFirearm(weapon) and "GUN" or "MELEE"
    -- A Fletcher flying arrow has no custom ray: account for its Hit in the
    -- health ledger. Unlike a ray it arrives through the engine's own Hit, so
    -- it stays non-synthetic: the engine's separate animal-health damage is
    -- cancelled below, as it is for a melee hit.
    local fletcherHit = false
    if synthetic ~= true and sourceKind == "GUN"
            and BearMod.Health.isFletcherFlight(weapon) then
        BearMod.FletcherHitSequence = (BearMod.FletcherHitSequence or 0) + 1
        fletcherHit = true
        shotKey = "fletcher:" .. tostring(BearMod.FletcherHitSequence)
        if DEBUG_HEALTH then
            print(string.format(
                "BMBALLISTIC phase=fletcher_arrow_hit id=%s key=%s event=%.4f",
                tostring(id), shotKey, tonumber(damage) or 0))
        end
    end
    -- SP and MP custom rays are the sole firearm damage authority for bears.
    -- Native animal impacts still run but may not alter the bear health ledger.
    if sourceKind == "GUN" and synthetic ~= true and not fletcherHit then
        pcall(function() victim:setAvoidDamage(true) end)
        BearMod.DamageGuards[id] = {
            animal = victim,
            attacker = wielder,
            lethal = false,
        }
        if DEBUG_HEALTH then
            print(string.format(
                "BMBALLISTIC phase=native_cancelled id=%s event=%.4f",
                tostring(id), tonumber(damage) or 0))
        end
        return
    end

    local health, maximum = ensureBearHealth(victim)
    local legacyScale = (BearMod.HEALTH
        and BearMod.HEALTH.weaponDamageScale) or 15
    local scale = legacyScale
    if fletcherHit then
        scale = BearMod.HEALTH.arrowWeaponDamageScale
    elseif sourceKind == "GUN" then
        scale = (BearMod.HEALTH
            and BearMod.HEALTH.firearmWeaponDamageScale) or 25
    else
        scale = (BearMod.HEALTH
            and BearMod.HEALTH.meleeWeaponDamageScale) or 15
    end
    local eventDamage = tonumber(damage) or 0
    if fletcherHit then
        -- On a server the Archery Fix passes the engine a scaled-down damage
        -- and leaves the arrow's own in Fletcher.ke_animalHitRaw.
        local arrowDamage = nil
        pcall(function() arrowDamage = tonumber(Fletcher.ke_animalHitRaw) end)
        if arrowDamage then eventDamage = arrowDamage end
    end
    -- A zero-damage native MP hit is not a confirmed damaging impact. Do not
    -- turn it into minimum damage, retaliation or a stagger. Reject non-finite
    -- input as well; MP firearm damage is now supplied by validated custom rays.
    if isServer() and (eventDamage ~= eventDamage
            or eventDamage <= 0 or eventDamage == math.huge) then
        pcall(function() victim:setAvoidDamage(true) end)
        return
    end
    local rawAmount = math.max(1, eventDamage * scale)
    local cap = maximum * ((BearMod.HEALTH
        and BearMod.HEALTH.attackDamageCapFraction) or 0.20)
    local actionKey = tostring(wielder) .. ":" .. tostring(weapon)
    if (synthetic == true or fletcherHit) and shotKey then actionKey = actionKey .. ":" .. tostring(shotKey) end
    local action = BearMod.DamageActions[id]
    local actionTick = BearMod.DamageActionTick or 0
    if not action or action.tick ~= actionTick or action.key ~= actionKey then
        action = { tick = actionTick, key = actionKey, applied = 0,
            callbacks = 0, staggerQualified = false }
        BearMod.DamageActions[id] = action
    end
    action.callbacks = tonumber(action.callbacks) or 0
    local firstCallbackForAction = action.callbacks <= 0
    action.callbacks = action.callbacks + 1
    local amount = math.min(rawAmount, math.max(0, cap - action.applied))
    action.applied = action.applied + amount
    local remaining = BearMod.Health.applyDamage(
        victim, amount, wielder, sourceKind)
    local data = victim:getModData()
    if DEBUG_HEALTH then
        print(string.format(
            "BMDAMAGE id=%s source=%s synthetic=%s tick=%s event=%.4f scaled=%.2f applied=%.2f action=%.2f/%.2f callback=%d first=%s hp=%.2f/%.2f stage=%s",
            tostring(id), sourceKind, tostring(synthetic == true),
            tostring(actionTick), eventDamage,
            rawAmount, amount, action.applied, cap, action.callbacks,
            tostring(firstCallbackForAction), remaining, maximum,
            tostring(data.BearModHealthStage)))
        if sourceKind == "GUN" then
            local diagnostic = BearMod.Health.weaponDamageDiagnostic(
                wielder, victim, weapon)
            print(string.format(
                "BMGUNCTX id=%s tick=%s weapon=%s name=%s distance=%.3f min=%.3f max=%.3f critChance=%.3f critMult=%.3f range=%.3f..%.3f hitChance=%.3f projectiles=%.0f aiming=%d",
                tostring(id), tostring(actionTick), diagnostic.weaponType,
                diagnostic.weaponName, diagnostic.distance,
                diagnostic.minDamage, diagnostic.maxDamage,
                diagnostic.critChance, diagnostic.critMultiplier,
                diagnostic.minRange, diagnostic.maxRange,
                diagnostic.hitChance, diagnostic.projectileCount,
                diagnostic.aimingLevel))
        end
    end

    -- Firearms force retaliation; melee resumes combat without forcing a rush.
    local ignoredPlayer = wielder
        and instanceof(wielder, "IsoPlayer")
        and not instanceof(wielder, "IsoAnimal")
        and (BearMod.shouldIgnorePlayers() or BearMod.isPlayerHidden(wielder))
    local hitNow = BearMod.Clock.now()
    if sourceKind == "GUN" and BearMod.Noise
            and BearMod.Noise.markWeaponHit then
        BearMod.Noise.markWeaponHit(victim, wielder, hitNow)
    end
    local retreating = remaining > 0 and isHumanPlayer(wielder)
        and BearMod.Retreat and BearMod.Retreat.consider
        and BearMod.Retreat.consider(
            victim, wielder, amount, remaining, maximum, hitNow,
            sourceKind) == true
    local provokedAI, meleeEnteredCombat
    if remaining > 0 and wielder and not wielder:isDead() and not ignoredPlayer
            and not retreating then
        if sourceKind == "GUN" then
            provokedAI = setAIState(id, "CHARGE", wielder,
                "player_weapon_hit")
            provokedAI.meleeHitReplan = nil
            provokedAI.meleeInterrupted = nil
        else
            -- Being hit refreshes combat memory, not the current action.
            -- A qualifying stagger below owns any combat interruption.
            if BearMod.AI[id] and (BearMod.AI[id].state == "COMBAT"
                    or BearMod.AI[id].state == "RETREAT"
                    or BearMod.HitStaggers[id]) then
                provokedAI = BearMod.AI[id]
            else
                provokedAI = BearMod.Health.resumeMeleeCombat(id, victim, wielder, false)
                meleeEnteredCombat = provokedAI and provokedAI.state == "COMBAT"
            end
        end
        if sourceKind == "GUN" and amount > 0 and isHumanPlayer(wielder) then
            if provokedAI.gunRetaliationTarget ~= wielder
                    and BearMod.isDebug("HEALTH") then
                print("BMGUNRESPONSE id=" .. tostring(id)
                    .. " phase=retaliation_speed injuryFactor=1")
            end
            provokedAI.gunRetaliationTarget = wielder
        end
        -- A confirmed hit outranks the gunshot's fear response. Remember the
        -- attacker long enough to survive a brief fence/foliage occlusion and
        -- prevent a later sound event from turning this retaliation into FLEE.
        if sourceKind == "GUN" then
            provokedAI.committedChargeUntil = hitNow
            + (BearMod.PLAYER_HIT_RETALIATION_MS or 5000)
            BearMod.ChargeArmed[id] = true
        end
        provokedAI.combatUntil = math.max(provokedAI.combatUntil or 0,
            hitNow + (BearMod.PLAYER_HIT_RETALIATION_MS or 5000))
        provokedAI.lastSeenX = wielder:getX()
        provokedAI.lastSeenY = wielder:getY()
        provokedAI.lastSeenZ = wielder:getZ()
        provokedAI.lastSeenAt = hitNow
    end

    -- Native callbacks run inside IsoGameCharacter.Hit, so suppress the
    -- engine's separate animal-health damage until the following tick. The
    -- supplemental BearMod ray never entered Hit and therefore must not set
    -- avoidDamage; it only needs the guard when custom damage was lethal so
    -- the normal corpse/death handoff can run on the next tick.
    if synthetic ~= true then
        pcall(function() victim:setAvoidDamage(true) end)
        BearMod.DamageGuards[id] = {
            animal = victim,
            attacker = wielder,
            lethal = remaining <= 0,
        }
    elseif remaining <= 0 then
        BearMod.DamageGuards[id] = {
            animal = victim,
            attacker = wielder,
            lethal = true,
        }
    end

    -- The cancelled engine path would normally set these hit cues. Only a
    -- human weapon hit receives the authored stagger; zombie bites deliberately
    -- remain uninterrupted and use damage/stress alone.
    pcall(function()
        victim:setAttackedBy(wielder)
        victim:setDebugStress(victim:getStress() + 25)
    end)
    local staggerThreshold = (BearMod.HEALTH
        and BearMod.HEALTH.playerHitReactionMinDamage) or 40
    staggerThreshold = math.max(0, tonumber(staggerThreshold) or 40)
    local staggerStarted = false
    if remaining > 0 and amount > 0 and sourceKind == "GUN"
            and firstCallbackForAction and isHumanPlayer(wielder) then
        BearMod.GunResponse.onHit(victim, wielder, hitNow, shotKey)
    end
    if remaining > 0 and amount >= staggerThreshold
            and not action.staggerQualified and isHumanPlayer(wielder) then
        -- Mark this authored attack as handled even if an earlier hit reaction
        -- is still active; rapid callbacks must not queue or extend staggers.
        action.staggerQualified = true
        staggerStarted = beginPlayerHitStagger(victim, wielder, hitNow, sourceKind == "GUN") == true
    end
    if remaining > 0 and provokedAI and not staggerStarted
            and not BearMod.HitStaggers[id]
            and (sourceKind == "GUN" or meleeEnteredCombat) then
        -- Low-damage hits do not play hit_stand, but they still need an
        -- immediate visual handoff from ALERT/FLEE to the committed run.
        if BearMod.finishSpecialAnim then
            BearMod.finishSpecialAnim(victim, sourceKind == "GUN" and "run" or "hold")
        end
        if BearMod.setAlertAnim then BearMod.setAlertAnim(victim, nil) end
        victim:getBehavior():setBlockMovement(false)
        provokedAI.meleeHitReplan = nil
        provokedAI.meleeInterrupted = nil
    end
end

if not isClient() then
    Events.OnWeaponHitCharacter.Add(onWeaponHitCharacter)
end

-- Future phases attach three actions here:
--   1. find mature farm plants and consume/damage one target;
--   2. find vulnerable livestock and start a hunt;
--   3. return to a forest square before despawning.
-- They are intentionally not simulated with invisible entities in this build.
local function onEveryTenMinutes()
    if isClient() or not BearMod.isEnabled() then return end
    for _, bear in pairs(BearMod.Bears) do
        if bear and bear:getSquare() then
            -- Vanilla animal stats advance hunger/thirst. BearMod only mirrors
            -- them for its own behaviour decisions and compatibility/debug UI.
            ensureBearNeeds(bear)
        end
    end
end

Events.EveryTenMinutes.Add(onEveryTenMinutes)

local tick = 0
-- Long-range test values: the bear can now notice a player from three times
-- the former distance. Keep a 20% hysteresis margin so acquiring a target at
-- the outer edge does not immediately drop it on the following tick.
-- Player sensing is deliberately split into vision, hearing and memory.
-- A bear no longer receives the live player position merely because the
-- player happens to be inside one large radius.
local SIGHT_FRONT_DIST = 23
local SIGHT_CLOSE_DIST = 4
local SIGHT_FOV_DOT = 0.173648178 -- 160-degree field of view (80 per side)
local SIGHT_RUNNING_FACTOR = 1.25
local SIGHT_STATIONARY_FACTOR = 0.85
local SIGHT_SNEAK_FACTOR = 0.70
local SIGHT_HIDDEN_FACTOR = 0.65
local SIGHT_INDOOR_FACTOR = 0.75
local HEARING_RADIUS_FACTOR = 1.75
local HEARING_NORMAL_CAP = 40
local HEARING_LOUD_RADIUS = 50
local INVESTIGATE_WAIT_MS = 5000
local LAST_SEEN_SEARCH_MS = 7000
-- Once an alert has positively identified a player, a thin fence or brief
-- occlusion must not cancel the initial rush on the very next update.
-- Five seconds covers alert targets acquired near the outer sight radius plus
-- the bear's 1.5-second acceleration ramp. The previous 2.5 seconds expired
-- one tile before fences, switching to walking before collision could fire.
local COMMITTED_CHARGE_MEMORY_MS = 5000
local SEARCH_ARRIVAL_DIST = 1.35
-- World coordinates are stored with less precision at large map positions.
-- Never request a sub-millimetre final step: it can round back to the current
-- coordinate forever while the walk selector continues playing.
local MANUAL_MOVE_EPSILON = 0.001
local ROAM_NODE_ARRIVAL_DIST = 0.18
local HEARING_SCAN_MS = 250
-- WorldSound entries such as the player's Q shout may exist for only one
-- engine update. Cache the OnWorldSound event briefly so the throttled bear
-- hearing scan cannot step over it.
BearMod.RECENT_WORLD_SOUND_MS = 2000
BearMod.RECENT_WORLD_SOUND_MAX = 64
local LOSE_TARGET_DIST = 72
local POST_KILL_CONFIRM_MS = 1000
local COMBAT_MEMORY_MS = 10000
-- LAST_SEEN_SEARCH_MS controls how long the bear physically investigates the
-- last visible point.  Hostility toward an already engaged player is a
-- separate memory: it is refreshed by genuine visual contact and survives a
-- failed short search, so circling one tree does not become a first encounter.
BearMod.CombatMemory = BearMod.CombatMemory or {}
BearMod.CombatMemory.MIN_MS = 15000
BearMod.CombatMemory.MAX_MS = 25000

function BearMod.CombatMemory.duration(ai)
    local traits = ai and ai.personality or {}
    local tenacity = math.max(0, math.min(1,
        tonumber(traits.tenacity) or 0.5))
    local aggression = math.max(0, math.min(1,
        tonumber(traits.aggression) or 0.5))
    local persistence = tenacity * 0.70 + aggression * 0.30
    local minimum = tonumber(BearMod.CombatMemory.MIN_MS) or 15000
    local maximum = math.max(minimum,
        tonumber(BearMod.CombatMemory.MAX_MS) or 25000)
    return math.floor(minimum + (maximum - minimum) * persistence)
end

function BearMod.CombatMemory.playerKey(player)
    if not player or not instanceof(player, "IsoPlayer")
            or instanceof(player, "IsoAnimal") then
        return nil
    end
    if BearMod.Encounter and BearMod.Encounter.playerKey then
        return BearMod.Encounter.playerKey(player)
    end
    return tostring(player)
end

function BearMod.CombatMemory.refresh(ai, player, now)
    local key = BearMod.CombatMemory.playerKey(player)
    if not ai or not key then return false end
    now = tonumber(now) or BearMod.Clock.now()
    ai.combatPlayerKey = key
    ai.combatPlayerUntil = now + BearMod.CombatMemory.duration(ai)
    return true
end

function BearMod.CombatMemory.activeFor(ai, player, now)
    local key = BearMod.CombatMemory.playerKey(player)
    if not ai or not key or ai.combatPlayerKey ~= key then return false end
    return (tonumber(now) or BearMod.Clock.now())
        < (tonumber(ai.combatPlayerUntil) or 0)
end

function BearMod.CombatMemory.logResume(bear, ai, player, now, fromState)
    if not BearMod.isDebug("AI_STATE") then return end
    print(string.format(
        "BMCOMBATMEM id=%s phase=reacquired player=%s from=%s remainingMs=%d",
        tostring(bear and bear:getAnimalID() or "none"),
        tostring(BearMod.CombatMemory.playerKey(player)),
        tostring(fromState or (ai and ai.state) or "none"),
        math.max(0, math.floor((tonumber(ai and ai.combatPlayerUntil) or 0)
            - (tonumber(now) or BearMod.Clock.now())))))
end
-- Once the first-contact display begins, do not replay it because visibility
-- or target bookkeeping flickered for a tick.  A bear already committed to
-- combat should select pursuit directly when it reacquires a threat.
local ALERT_REENTRY_LOCK_MS = 12000
-- First zombie-combat pass. Bears only select a zombie when no player is in
-- player aggro range. Zombies keep any existing non-bear target, so this does
-- not steal them from a nearby player.
local BEAR_ZOMBIE_AGGRO_DIST = 23
local ZOMBIE_BEAR_AGGRO_DIST = 24
BearMod.ZOMBIE_BEAR_CLOSE_NOTICE_DIST = 2.5
BearMod.ZOMBIE_BEAR_FOV_DOT = 0.173648178 -- 160 degrees total (80 per side)
BearMod.ZOMBIE_BEAR_SENSE_MS = 350
BearMod.ZOMBIE_BEAR_MEMORY_MS = 3000
local ZOMBIE_BEAR_REPATH_MS = 750
-- Keep the bite trigger visually close. Target recognition/pathing is synced
-- separately; entering the bear's broad collision radius alone must not count
-- as a bite.
local ZOMBIE_BEAR_ATTACK_DIST = 1.45
local ZOMBIE_BEAR_ATTACK_MS = 1500
-- Zombie_Bite_Success is 4800 ticks at 4800 ticks/sec. At speed 1.04 the
-- authored clip lasts ~962 ms; keep the selector alive through its 0.10 s
-- blend-out so the return to locomotion cannot cut off the final frames.
local ZOMBIE_BEAR_ANIM_MS = 1100
local ZOMBIE_BEAR_HIT_DELAY_MS = 500
local ZOMBIE_BEAR_MAX_HEALTH_DAMAGE = 0.01
local BEAR_ZOMBIE_DAMAGE = 0.60
-- Player attacks are intentionally separate from zombie damage.  Keep these
-- values and wound tables together so balance testing does not disturb the
-- animation/state machine again.
-- Player damage is deliberately explicit.  IsoAnimal:calcDamage() is an
-- engine-dependent base value and multiplying it did not guarantee that the
-- player's authoritative BodyDamage health was reduced.
BearMod.PlayerAttackBalance = BearMod.PlayerAttackBalance or {
    runDamageMin = 28,
    runDamageMax = 38,
    standDamageMin = 18,
    standDamageMax = 26,
    -- A successful bear hit always causes direct health damage, but it should
    -- not always create a long-lived wound. The unused remainder is no wound.
    runFractureChance = 20,
    runLacerationChance = 30,
    runScratchChance = 30,
    standFractureChance = 10,
    standLacerationChance = 35,
    standScratchChance = 35,
    -- Reuse the vanilla scratch-defense value of every worn layer covering
    -- the selected body part.  Claws are strongly affected by protective
    -- clothing, while a charging bear still transfers most of its impact.
    standArmorMaxDamageReduction = 0.80,
    runArmorMaxDamageReduction = 0.35,
    standArmorMaxWoundReduction = 0.95,
    runArmorMaxWoundReduction = 0.35,
    -- A wound that penetrated protected clothing may damage one of the
    -- covering layers through the vanilla clothing-hole routine.
    standClothingHoleChance = 40,
    runClothingHoleChance = 15,
}
-- Keep new balance fields available after using the in-game Lua reload button,
-- where the pre-existing BearMod table survives this file being recompiled.
BearMod.PlayerAttackBalance.standArmorMaxDamageReduction =
    BearMod.PlayerAttackBalance.standArmorMaxDamageReduction or 0.80
BearMod.PlayerAttackBalance.runArmorMaxDamageReduction =
    BearMod.PlayerAttackBalance.runArmorMaxDamageReduction or 0.35
BearMod.PlayerAttackBalance.standArmorMaxWoundReduction =
    BearMod.PlayerAttackBalance.standArmorMaxWoundReduction or 0.95
BearMod.PlayerAttackBalance.runArmorMaxWoundReduction =
    BearMod.PlayerAttackBalance.runArmorMaxWoundReduction or 0.35
BearMod.PlayerAttackBalance.standClothingHoleChance =
    BearMod.PlayerAttackBalance.standClothingHoleChance or 40
BearMod.PlayerAttackBalance.runClothingHoleChance =
    BearMod.PlayerAttackBalance.runClothingHoleChance or 15
-- Applied only after a bleeding wound (laceration/scratch) is selected.
-- Fractures never target the neck.
local NECK_WOUND_CHANCE = 5
-- After detecting the player, stalk on foot until this distance and then
-- begin the accelerated run. Raised from 7 to 21 tiles for long-run testing.
local STALK_TO_CHARGE_DIST = 21.0
-- Once committed, keep charging through small distance fluctuations. The bear
-- only drops back to a stalk after the target opens a clear six-tile margin.
local CHARGE_TO_STALK_DIST = 27.0
local ALERT_RISE_MS = 1850
local ALERT_HIND_MS = 5200
local ALERT_LOWER_MS = 2050
-- The hit reaction can leave the player's logical centre a fraction beyond
-- the visual standing position until the player supplies movement input. Use
-- a small hysteresis band so attack entry does not depend on that tiny update.
local APPROACH_STOP_DIST = 1.65
local ATTACK_START_DIST = 2.80
local HIT_DIST = 2.05
local CHARGE_DIST = 4.0
local HIT_FACING_DOT = 0.766044443 -- 80-degree frontal arc (40 degrees per side)
-- A running strike sweeps a corridor along the committed charge heading.
-- Double the old reach on both sides of the bear while preserving the old
-- frontal arc's maximum lateral width.
local RUN_HIT_HALF_LENGTH = HIT_DIST * 2.0
local RUN_HIT_HALF_WIDTH = HIT_DIST
    * math.sqrt(1.0 - HIT_FACING_DOT * HIT_FACING_DOT)
-- [KentuckyExpress] How many victims one bear strike may take follows the
-- vanilla "Multi Hit Zombies" sandbox option. Off: the committed target only.
-- On: a standing swipe takes up to 5, a charge takes everything on its path
-- (updateStrike keeps sweeping the corridor until the charge ends).
BearMod.StrikeMultiHit = BearMod.StrikeMultiHit or {
    standMaxTargets = 5,
    chargeMaxTargets = 9999,
    sweepIntervalMs = 100,
}
function BearMod.StrikeMultiHit.enabled()
    return SandboxVars ~= nil and SandboxVars.MultiHitZombies == true
end
function BearMod.StrikeMultiHit.limit(attackType)
    if not BearMod.StrikeMultiHit.enabled() then return 1 end
    if attackType == "stand" then return BearMod.StrikeMultiHit.standMaxTargets end
    return BearMod.StrikeMultiHit.chargeMaxTargets
end
-- Keep the complete authored strike and recovery visible before returning to
-- locomotion. The hit itself remains authoritative and occurs during wind-up.
-- [KentuckyExpress] Charge attack speed x1.2: 650 -> 542, 1200 -> 1000, and
-- ATTACK_STEP x1.2 so the pass still covers the same ground. The run-attack
-- AnimNodes (bearAttackRun) carry the same factor in m_SpeedScale, and
-- BearMod.CombatTiming.config.attackSpeed.charge scales the short-rush phases.
local WINDUP_MS = 542
-- Clear just before the 44-frame looping clip reaches its wrap point. Waiting
-- the exact nominal 1.40 s lets a late server tick expose the first running
-- frames of the next loop before Lua selects Walk.
local ANIM_MS = 1000
local STAND_ATTACK_START_DIST = 2.00
local STAND_APPROACH_MAX_DIST = 6.00
-- Bear37's standing claw reaches visual contact roughly 0.40 seconds before
-- the former damage event. Keep the full recovery length, but resolve living
-- targets and walk-obstacles at the authored contact pose.
local STAND_WINDUP_MS = 550
local STAND_ANIM_MS = 1900
-- Hand Recovery off to Run before it settles completely into its terminal
-- four-paw pose. This preserves motion through the transition instead of
-- visibly pausing and then starting the run cycle.
local COOLDOWN_MS = 1950
-- Double the former maximum pursuit speed. The acceleration curve below still
-- eases into this cap over 1.5 seconds.
local RUN_STEP = 0.1365
-- Ramp manual translation while keeping the authored run cycle at speed 1.0.
-- The acceleration clock starts once when CHARGE begins and is not reset per tick.
local RUN_ACCEL_ENABLED = true
local RUN_ACCEL_MS = 1500
local RUN_START_FACTOR = 0.45
-- Keep the authored run clip at its former full playback rate.
local RUN_ANIM_MAX_SPEED = 1.00
local WALK_STEP = 0.018
-- Keep strike translation unchanged; RUN_STEP controls locomotion speed only.
local ATTACK_STEP = 0.0819
local FOLLOW_THROUGH_MS = 600
local FOLLOW_THROUGH_MAX_STEP = 0.056
local FOLLOW_THROUGH_MIN_STEP = 0.012
local TURN_ARC_MS = 1600
local TURN_RADIANS_PER_TICK = 0.085
-- Roughly two degrees per update: enough to track a running player without
-- letting a heavy charging bear pivot like a homing projectile.
local CHARGE_TURN_RADIANS_PER_TICK = 0.035
local CHARGE_STEERING_LOCK_MS = 250
local CHARACTER_CLEARANCE = 1.10
local BEAR_FOOTPRINT_RADIUS = 0.32
local OBSTACLE_RECHARGE_MS = 3000
local OBSTACLE_REACQUIRE_MS = 1200
local COLLISION_RETREAT_MS = 1450
local COLLISION_RETREAT_STEP = 0.026
local setRecoveryAnim, clearRetreatAnim

-- Manual Bear37 translation was tuned against the roughly 60 Hz single-player
-- update. Scale it from the shared gameplay delta so server tick variation and
-- game fast-forward affect authored translation together with AI timers. The
-- cap prevents debug speed 20/40 from turning one update into a teleport.
BearMod.ManualMoveTickAt = BearMod.ManualMoveTickAt or nil
BearMod.ManualMoveScale = BearMod.ManualMoveScale or 1.0

function BearMod.updateManualMoveScale()
    local elapsed = tonumber(BearMod.Clock.simDeltaMs) or (1000 / 60)
    BearMod.ManualMoveScale = math.max(0.0,
        math.min(10.0, elapsed / (1000 / 60)))
end

function BearMod.scaledMoveStep(step)
    return step * (BearMod.ManualMoveScale or 1.0)
end

local function randomEntry(values)
    if not values or #values == 0 then return nil end
    return values[ZombRand(#values) + 1]
end

local function bearInjuryPartPools(attackType, injuryType)
    if attackType == "stand" then
        if injuryType == "fracture" then
            -- A standing paw strike most plausibly breaks a guarding arm,
            -- shoulder-side upper arm, or ribs rather than a foot or shin.
            return {
                BodyPartType.ForeArm_L, BodyPartType.ForeArm_R,
                BodyPartType.UpperArm_L, BodyPartType.UpperArm_R,
                BodyPartType.Torso_Upper,
            }
        end
        -- Claws most often reach the upper body, arms, or head.  Neck is
        -- deliberately excluded because its bleed rate makes it nearly fatal.
        return {
            BodyPartType.Hand_L, BodyPartType.Hand_R,
            BodyPartType.ForeArm_L, BodyPartType.ForeArm_R,
            BodyPartType.UpperArm_L, BodyPartType.UpperArm_R,
            BodyPartType.Torso_Upper, BodyPartType.Head,
        }
    end

    if injuryType == "fracture" then
        -- A charging bear transfers force through the torso, pelvis and legs.
        return {
            BodyPartType.Torso_Upper, BodyPartType.Torso_Lower,
            BodyPartType.Groin,
            BodyPartType.UpperLeg_L, BodyPartType.UpperLeg_R,
            BodyPartType.LowerLeg_L, BodyPartType.LowerLeg_R,
        }
    end
    return {
        BodyPartType.Torso_Upper, BodyPartType.Torso_Lower,
        BodyPartType.UpperArm_L, BodyPartType.UpperArm_R,
        BodyPartType.UpperLeg_L, BodyPartType.UpperLeg_R,
    }
end

function BearMod.playerBodyPartClothingDefense(player, partType)
    if not player or not partType or not player.getBodyPartClothingDefense then
        return 0
    end
    local defense = 0
    pcall(function()
        local partIndex = BodyPartType.ToIndex(partType)
        -- false,false selects vanilla scratch defense.  This includes every
        -- worn layer covering the body part plus holes and tailoring patches,
        -- and therefore also supports modded clothing using vanilla stats.
        defense = tonumber(player:getBodyPartClothingDefense(
            partIndex, false, false)) or 0
    end)
    return math.max(0, math.min(100, defense))
end

function BearMod.playerArmorReduction(attackType, defense, wound)
    local balance = BearMod.PlayerAttackBalance
    local maximum
    if wound then
        maximum = attackType == "stand"
            and balance.standArmorMaxWoundReduction
            or balance.runArmorMaxWoundReduction
    else
        maximum = attackType == "stand"
            and balance.standArmorMaxDamageReduction
            or balance.runArmorMaxDamageReduction
    end
    maximum = tonumber(maximum) or 0
    return math.max(0, math.min(maximum,
        (math.max(0, math.min(100, tonumber(defense) or 0)) / 100)
            * maximum))
end

local function applyBearPlayerInjury(player, attackType)
    if not player or not player.getBodyDamage then
        return "none", "none", nil, 0, false
    end

    local roll = ZombRand(100)
    local balance = BearMod.PlayerAttackBalance
    local fractureChance = attackType == "stand"
        and balance.standFractureChance or balance.runFractureChance
    local lacerationChance = attackType == "stand"
        and balance.standLacerationChance or balance.runLacerationChance
    local scratchChance = attackType == "stand"
        and balance.standScratchChance or balance.runScratchChance
    local injuryType
    if roll < fractureChance then
        injuryType = "fracture"
    elseif roll < fractureChance + lacerationChance then
        injuryType = "laceration"
    elseif roll < fractureChance + lacerationChance + scratchChance then
        injuryType = "scratch"
    end

    local partType
    if injuryType and injuryType ~= "fracture"
            and ZombRand(100) < NECK_WOUND_CHANCE then
        partType = BodyPartType.Neck
    else
        -- Even a hit which creates no lasting wound needs one stable body part
        -- so direct health damage and armor use the same point of contact.
        partType = randomEntry(bearInjuryPartPools(
            attackType, injuryType or "scratch"))
    end
    if not partType then return "none", "none", nil, 0, false end
    local armorDefense = BearMod.playerBodyPartClothingDefense(player, partType)

    if not injuryType then
        return "none", tostring(partType), partType, armorDefense, false
    end

    local woundReduction = BearMod.playerArmorReduction(
        attackType, armorDefense, true)
    if ZombRand(10000) >= math.floor((1 - woundReduction) * 10000) then
        return "armor_blocked_" .. injuryType, tostring(partType),
            partType, armorDefense, false
    end

    local bodyPart = player:getBodyDamage():getBodyPart(partType)
    if not bodyPart then
        return "none", tostring(partType), partType, armorDefense, false
    end

    if injuryType == "fracture" then
        -- Debug/vanilla injury code uses 21 as a visible fracture.  Bear blows
        -- are more severe, but capped to avoid absurd multi-month recovery.
        local fractureTime = ZombRand(35, 56)
        bodyPart:setFractureTime(math.max(bodyPart:getFractureTime(), fractureTime))
    elseif injuryType == "laceration" then
        bodyPart:setCut(true)
    else
        -- false prevents a bear scratch from carrying zombie infection.
        bodyPart:setScratched(true, false)
    end

    local bloodPart = BloodBodyPartType.FromIndex(BodyPartType.ToIndex(partType))
    if bloodPart then player:addBlood(bloodPart, true, false, true) end
    local clothingDamaged = false
    local holeChance = attackType == "stand"
        and BearMod.PlayerAttackBalance.standClothingHoleChance
        or BearMod.PlayerAttackBalance.runClothingHoleChance
    if bloodPart and armorDefense > 0 and ZombRand(100) < (holeChance or 0) then
        pcall(function()
            clothingDamaged = player:addHole(bloodPart) == true
        end)
    end
    return injuryType, tostring(partType), partType, armorDefense,
        clothingDamaged
end

function BearMod.playerOverallHealth(player)
    local health = nil
    pcall(function()
        health = player:getBodyDamage():getOverallBodyHealth()
    end)
    return tonumber(health)
end

-- Use the vanilla server -> owning player snapshot. Do not send a second
-- custom damage command: that would apply damage twice on the recipient.
function BearMod.syncBearPlayerDamage(target, clothingDamaged)
    if not isServer() then return true end
    local damageOk, damageError = pcall(function() sendDamage(target) end)
    local visualOk = true
    if clothingDamaged then
        visualOk = pcall(function() target:syncVisuals() end)
    end
    if not damageOk or not visualOk or DEBUG_HEALTH then
        print(string.format(
            "BMPLAYERHIT_SYNC player=%s damageSent=%s clothingSent=%s error=%s",
            tostring(target:getOnlineID()), tostring(damageOk),
            tostring(visualOk), damageOk and "none" or tostring(damageError)))
    end
    return damageOk and visualOk
end

function BearMod.applyBearPlayerHealthDamage(target, bear, attackType,
        armorDefense)
    local balance = BearMod.PlayerAttackBalance
    local minimum = attackType == "stand"
        and balance.standDamageMin or balance.runDamageMin
    local maximum = attackType == "stand"
        and balance.standDamageMax or balance.runDamageMax
    local rawDamage = ZombRand(minimum, maximum + 1)
    local armorReduction = BearMod.playerArmorReduction(
        attackType, armorDefense, false)
    local intended = rawDamage * (1 - armorReduction)
    local before = BearMod.playerOverallHealth(target)

    -- Preserve vanilla hit/reaction handling, but do not entrust player health
    -- to an IsoAnimal calcDamage value passed with a nil weapon.
    local consequenceOk = pcall(function()
        target:hitConsequences(nil, bear, false, 0, false)
    end)

    local applied = false
    pcall(function()
        local bodyDamage = target:getBodyDamage()
        bodyDamage:ReduceGeneralHealth(intended)
        applied = true
    end)
    if not applied then
        -- Defensive fallback for unusual player implementations/mod conflicts.
        pcall(function()
            target:setHealth(math.max(0, target:getHealth() - intended / 100))
            applied = true
        end)
    end

    local after = BearMod.playerOverallHealth(target)
    return rawDamage, intended, armorReduction, before, after,
        consequenceOk, applied
end

local function setAlertAnim(bear, phase)
    local id = bear:getAnimalID()
    local ai = BearMod.AI[id]
    local changed = not ai or ai.alertVisual ~= phase
    pcall(function()
        -- Destination first: keep the Bear37 skeleton continuously posed.
        if phase == "rise" then bear:setVariable("bearAlertRise", true) end
        if phase == "hind" then bear:setVariable("bearAlertHind", true) end
        if phase == "lower" then bear:setVariable("bearAlertLower", true) end
        if phase then
            bear:setVariable("bearAttackTurn", false)
            bear:setVariable("bearEating", false)
        end
        bear:setVariable("bearAlertRise", phase == "rise")
        bear:setVariable("bearAlertHind", phase == "hind")
        bear:setVariable("bearAlertLower", phase == "lower")
    end)
    if ai then ai.alertVisual = phase end
    if ai and changed then
        -- Delay one animator evaluation before logging.  Immediate inspection
        -- only sees the previous track and cannot distinguish a rejected node
        -- from a variable that was never set.
        ai.alertDiagPhase = phase or "none"
        ai.alertDiagAt = BearMod.Clock.now() + 250
    end
    if changed and isServer() then
        BearMod.sendVisualEvent(bear, "alertAnim", {
            phase = phase or ""
        })
    end
end

-- Early event handlers (notably OnWeaponHitCharacter) run after this file has
-- loaded but are declared before setAlertAnim. Expose the transition through
-- BearMod so those handlers can release ALERT without another selector path.
BearMod.setAlertAnim = setAlertAnim

local function playAlertGrowl(bear)
    if isServer() then
        sendServerCommand("BearMod", "alertSound", {
            id = BearMod.clientAnimalId(bear)
        })
    else
        pcall(function() bear:getEmitter():playSound("BearModAlertGrowl") end)
    end

    -- FMOD playback and zombie hearing are separate systems. Register one
    -- authoritative WorldSound at the instant the growl starts so zombies can
    -- investigate it naturally. Bear-originated sounds are filtered out of the
    -- bear's own hearing cache by BearMod.Sensing.onWorldSound.
    if not isClient() and addSound then
        pcall(function()
            addSound(bear, bear:getX(), bear:getY(), bear:getZ(), 24, 50)
        end)
    end
end

-- Native player footsteps are emitted by the engine at a step cadence rather
-- than once per render frame. Bear37's visible paw-contact events are primarily
-- client animation events in multiplayer, so the server derives an equivalent
-- cadence from authoritative distance travelled. Requiring both distance and
-- elapsed time prevents duplicate noise during tick bursts or tiny corrections.
BearMod.WorldFootsteps = BearMod.WorldFootsteps or {
    walkDistance = 0.85,
    walkIntervalMs = 780,
    walkRadius = 6,
    walkVolume = 8,
    runDistance = 1.20,
    runIntervalMs = 360,
    runRadius = 13,
    runVolume = 20,
    teleportDistance = 3.0,
}

function BearMod.updateBearWorldFootsteps(bear, ai, now)
    if isClient() or not addSound or not bear or not ai then return end

    local x, y, z = bear:getX(), bear:getY(), bear:getZ()
    if ai.worldSoundX == nil or ai.worldSoundY == nil
            or math.floor(ai.worldSoundZ or -99) ~= math.floor(z) then
        ai.worldSoundX, ai.worldSoundY, ai.worldSoundZ = x, y, z
        ai.worldSoundDistance = 0
        ai.worldSoundLastAt = now
        return
    end

    local dx, dy = x - ai.worldSoundX, y - ai.worldSoundY
    local moved = math.sqrt(dx * dx + dy * dy)
    ai.worldSoundX, ai.worldSoundY, ai.worldSoundZ = x, y, z

    -- Spawn binding, load reconciliation and multiplayer correction can move a
    -- bear without taking physical steps. Reset the cadence instead of turning
    -- that correction into an extremely loud synthetic footstep.
    if moved > BearMod.WorldFootsteps.teleportDistance then
        ai.worldSoundDistance = 0
        ai.worldSoundLastAt = now
        return
    end
    if moved <= 0.001 then return end

    ai.worldSoundDistance = (ai.worldSoundDistance or 0) + moved
    local running = false
    pcall(function()
        running = bear:getVariableBoolean("animalRunning")
            or bear:getVariableBoolean("bearChase")
    end)
    local requiredDistance = running and BearMod.WorldFootsteps.runDistance
        or BearMod.WorldFootsteps.walkDistance
    local requiredInterval = running and BearMod.WorldFootsteps.runIntervalMs
        or BearMod.WorldFootsteps.walkIntervalMs
    if ai.worldSoundDistance < requiredDistance
            or now - (ai.worldSoundLastAt or 0) < requiredInterval then
        return
    end

    ai.worldSoundDistance = ai.worldSoundDistance % requiredDistance
    ai.worldSoundLastAt = now
    local radius = running and BearMod.WorldFootsteps.runRadius
        or BearMod.WorldFootsteps.walkRadius
    local volume = running and BearMod.WorldFootsteps.runVolume
        or BearMod.WorldFootsteps.walkVolume
    pcall(function() addSound(bear, x, y, z, radius, volume) end)
end

local function setRunAnimFactor(bear, factor)
    -- Keep the authored run cycle at its normal rate. Only manual translation
    -- uses the acceleration factor; varying playback speed was visually unstable.
    bear:setVariable("animalSpeed", RUN_ANIM_MAX_SPEED)
end

local function chargeSpeedFactor(ai, now)
    if not RUN_ACCEL_ENABLED then return 1.0 end
    if not ai or not ai.runStartedAt then return RUN_START_FACTOR end
    local t = math.max(0, math.min(1, (now - ai.runStartedAt) / RUN_ACCEL_MS))
    -- Smoothstep avoids a visible jerk at both the beginning and the moment
    -- the bear reaches its existing maximum speed.
    local eased = t * t * (3 - 2 * t)
    return RUN_START_FACTOR + (1 - RUN_START_FACTOR) * eased
end

local function steeredChargeDirection(ai, desiredX, desiredY)
    local desiredLength = math.sqrt(desiredX * desiredX + desiredY * desiredY)
    if desiredLength <= 0.0001 then return desiredX, desiredY end
    desiredX, desiredY = desiredX / desiredLength, desiredY / desiredLength
    if not ai or not ai.chargeDirX or not ai.chargeDirY then
        if ai then ai.chargeDirX, ai.chargeDirY = desiredX, desiredY end
        return desiredX, desiredY
    end

    local currentX, currentY = ai.chargeDirX, ai.chargeDirY
    local currentLength = math.sqrt(currentX * currentX + currentY * currentY)
    if currentLength <= 0.0001 then
        ai.chargeDirX, ai.chargeDirY = desiredX, desiredY
        return desiredX, desiredY
    end
    currentX, currentY = currentX / currentLength, currentY / currentLength
    if BearMod.Clock.now() - (ai.changedAt or 0) < CHARGE_STEERING_LOCK_MS then
        return currentX, currentY
    end
    local dot = math.max(-1, math.min(1, currentX * desiredX + currentY * desiredY))
    local angle = math.acos(dot)
    local turnStep = BearMod.scaledMoveStep(CHARGE_TURN_RADIANS_PER_TICK)
    if angle <= turnStep then
        ai.chargeDirX, ai.chargeDirY = desiredX, desiredY
        return desiredX, desiredY
    end

    local cross = currentX * desiredY - currentY * desiredX
    local signedStep = cross >= 0 and turnStep or -turnStep
    local c, s = math.cos(signedStep), math.sin(signedStep)
    local nextX = currentX * c - currentY * s
    local nextY = currentX * s + currentY * c
    ai.chargeDirX, ai.chargeDirY = nextX, nextY
    return nextX, nextY
end

-- The Long Dark-inspired combat cadence. These are behavioral states only;
-- every visual below reuses the bear's existing Stand/Walk/Run/Attack clips.
local function enterAlert(id, bear, target, now)
    local ai = setAIState(id, "ALERT", target)
    ai.alertPhase = "rise"
    ai.phaseUntil = now + ALERT_RISE_MS
    ai.alertLockUntil = now + ALERT_REENTRY_LOCK_MS
    ai.combatUntil = now + COMBAT_MEMORY_MS
    -- A newly spawned/roaming animal can still be evaluated in the native
    -- Pathfind or Walk ActionState.  Stop native pathfinding before selecting
    -- the alert visual; matching alert nodes also exist in those two AnimSets
    -- so the first upright frame is not delayed until Idle wins the transition.
    pcall(function() bear:setVariable("bPathfind", false) end)
    setAlertAnim(bear, "rise")
    playAlertGrowl(bear)
    bear:stopAllMovementNow()
    bear:getBehavior():setBlockMovement(true)
    bear:setVariable("animalRunning", false)
    bear:setVariable("bearChase", false)
    bear:setVariable("bearWalk", false)
    if clearRetreatAnim then clearRetreatAnim(bear) end
    setRecoveryAnim(bear, false)
    if target then bear:faceThisObject(target) end
end

-- HorseMod-style centre and edge collision predicates. Keep this deliberately
-- narrower than the game's generic path metadata: decorative vegetation and
-- moveable clutter often advertise CanPath=false/IsMoveAble even though a
-- large animal should be able to push through them.
function BearMod.Navigation.farmingPlantOnSquare(square)
    if not square or not SFarmingSystem or not SFarmingSystem.instance then return nil end
    local plant
    pcall(function()
        plant = SFarmingSystem.instance:getLuaObjectAt(
            square:getX(), square:getY(), square:getZ())
    end)
    if plant and plant.state ~= "plow" then return plant end
    return nil
end

-- Vehicles are BaseVehicle moving objects, not square IsoObjects.  None of the
-- tile Solid/SolidTrans tests below can see them, and manual setX/setY movement
-- bypasses the engine's ordinary character/vehicle collision.  Cache their
-- world polygons briefly and treat them as protected dynamic obstacles in the
-- same predicates used by A*, walking, charging and retreating.
local VEHICLE_COLLISION_CACHE_MS = 100
BearMod.Navigation.VehicleCollisionCache =
    BearMod.Navigation.VehicleCollisionCache or { at = 0, cell = nil, entries = {} }

local function distanceToSegmentSquared(px, py, ax, ay, bx, by)
    local abx, aby = bx - ax, by - ay
    local lengthSquared = abx * abx + aby * aby
    if lengthSquared <= 0.000001 then
        local dx, dy = px - ax, py - ay
        return dx * dx + dy * dy
    end
    local t = ((px - ax) * abx + (py - ay) * aby) / lengthSquared
    t = math.max(0, math.min(1, t))
    local qx, qy = ax + abx * t, ay + aby * t
    local dx, dy = px - qx, py - qy
    return dx * dx + dy * dy
end

local function pointInsideVehiclePoly(x, y, points)
    local inside = false
    local j = #points
    for i = 1, #points do
        local xi, yi = points[i][1], points[i][2]
        local xj, yj = points[j][1], points[j][2]
        if (yi > y) ~= (yj > y) then
            local crossingX = (xj - xi) * (y - yi) / (yj - yi) + xi
            if x < crossingX then inside = not inside end
        end
        j = i
    end
    return inside
end

function BearMod.Navigation.vehicleSnapshot()
    local cell = getCell()
    if not cell then return {} end
    local now = getTimestampMs()
    local cache = BearMod.Navigation.VehicleCollisionCache
    if cache.cell == cell and now < (cache.at or 0) + VEHICLE_COLLISION_CACHE_MS then
        return cache.entries
    end

    local entries = {}
    local vehicles
    pcall(function() vehicles = cell:getVehicles() end)
    if vehicles then
        -- getVehicles() is exposed as a Java ArrayList on the client, but the
        -- dedicated/server Lua bridge can expose the same collection as an
        -- indexed Kahlua table with size() and no get() method.  Calling
        -- vehicles:get() unconditionally therefore aborts AI as soon as a bear
        -- asks for a collision test. Support both representations without using
        -- pcall around the missing method (Break On Error still pauses on it).
        local javaGetter = vehicles.get
        for i = 0, vehicles:size() - 1 do
            local vehicle
            if javaGetter then
                vehicle = vehicles:get(i)
            else
                vehicle = vehicles[i + 1] or vehicles[i]
            end
            if vehicle then
                local entry = { vehicle = vehicle }
                entry.z = math.floor(vehicle:getZ())
                entry.cx, entry.cy = vehicle:getX(), vehicle:getY()
                -- Some Lua bridges do not export getPoly() even though the Java
                -- BaseVehicle class owns it. Test the method before calling it;
                -- a pcall is insufficient while the in-game debugger is set to
                -- Break On Error.
                local polyGetter = vehicle.getPoly
                if polyGetter then
                    local poly = vehicle:getPoly()
                    local x1, y1 = tonumber(poly and poly.x1), tonumber(poly and poly.y1)
                    local x2, y2 = tonumber(poly and poly.x2), tonumber(poly and poly.y2)
                    local x3, y3 = tonumber(poly and poly.x3), tonumber(poly and poly.y3)
                    local x4, y4 = tonumber(poly and poly.x4), tonumber(poly and poly.y4)
                    if x1 and y1 and x2 and y2 and x3 and y3 and x4 and y4 then
                        entry.points = {
                            { x1, y1 }, { x2, y2 }, { x3, y3 }, { x4, y4 },
                        }
                    end
                end
                if entry.points then
                    entry.minX, entry.maxX = entry.points[1][1], entry.points[1][1]
                    entry.minY, entry.maxY = entry.points[1][2], entry.points[1][2]
                    for p = 2, #entry.points do
                        entry.minX = math.min(entry.minX, entry.points[p][1])
                        entry.maxX = math.max(entry.maxX, entry.points[p][1])
                        entry.minY = math.min(entry.minY, entry.points[p][2])
                        entry.maxY = math.max(entry.maxY, entry.points[p][2])
                    end
                else
                    -- Compatibility fallback for a vehicle implementation that
                    -- does not expose VehiclePoly fields to Kahlua.
                    entry.minX, entry.maxX = (entry.cx or 0) - 5, (entry.cx or 0) + 5
                    entry.minY, entry.maxY = (entry.cy or 0) - 5, (entry.cy or 0) + 5
                    entry.points = nil
                end
                entries[#entries + 1] = entry
            end
        end
    end
    cache.cell, cache.at, cache.entries = cell, now, entries
    return entries
end

function BearMod.Navigation.vehicleBlocksFootprint(x, y, z, radius)
    radius = math.max(0, tonumber(radius) or 0)
    local radiusSquared = radius * radius
    local entries = BearMod.Navigation.vehicleSnapshot()
    for i = 1, #entries do
        local entry = entries[i]
        if entry.z == math.floor(z)
                and x + radius >= entry.minX and x - radius <= entry.maxX
                and y + radius >= entry.minY and y - radius <= entry.maxY then
            if entry.points then
                if pointInsideVehiclePoly(x, y, entry.points) then
                    return true, entry.vehicle
                end
                if radius > 0 then
                    for p = 1, #entry.points do
                        local nextPoint = entry.points[p % #entry.points + 1]
                        if distanceToSegmentSquared(x, y,
                                entry.points[p][1], entry.points[p][2],
                                nextPoint[1], nextPoint[2]) <= radiusSquared then
                            return true, entry.vehicle
                        end
                    end
                end
            else
                local blocked = false
                local boundsGetter = entry.vehicle.isInBounds
                if boundsGetter then
                    blocked = entry.vehicle:isInBounds(x, y)
                    if not blocked and radius > 0 then
                        local diagonal = radius * 0.70710678
                        local samples = {
                            { radius, 0 }, { -radius, 0 },
                            { 0, radius }, { 0, -radius },
                            { diagonal, diagonal }, { diagonal, -diagonal },
                            { -diagonal, diagonal }, { -diagonal, -diagonal },
                        }
                        for s = 1, #samples do
                            if entry.vehicle:isInBounds(
                                    x + samples[s][1], y + samples[s][2]) then
                                blocked = true
                                break
                            end
                        end
                    end
                end
                if blocked then return true, entry.vehicle end
                -- Last-resort conservative centre radius for unusual modded
                -- vehicles whose polygon and isInBounds are both unavailable.
                if not blocked and entry.cx and entry.cy then
                    local dx, dy = x - entry.cx, y - entry.cy
                    local fallbackRadius = 3.5 + radius
                    if dx * dx + dy * dy <= fallbackRadius * fallbackRadius then
                        return true, entry.vehicle
                    end
                end
            end
        end
    end
    return false, nil
end

function BearMod.Navigation.squareCenterBlocked(square, skipVehicles)
    if not square then return true end
    if not skipVehicles and BearMod.Navigation.vehicleBlocksFootprint(
            square:getX() + 0.5, square:getY() + 0.5,
            square:getZ(), 0) then
        return true
    end
    local farmPlant = BearMod.Navigation.farmingPlantOnSquare(square)
    -- Build 42 mature crops may advertise Solid/SolidTrans even though actors
    -- are meant to move through the planted row.  Ignore that tile-level flag
    -- only for a real SFarmingSystem plant; structural objects below still win.
    if (square:isSolid() or square:isSolidTrans()) and not farmPlant then return true end
    local blocked = false
    pcall(function()
        local tree = square:getTree()
        if tree and tree:getSize() > 2 then blocked = true; return end
        local objects = square:getLuaTileObjectList()
        for i = 1, #objects do
            local object = objects[i]
            local props = object:getProperties()
            local openDoor = false
            if instanceof(object, "IsoDoor") or instanceof(object, "IsoThumpable") then
                pcall(function()
                    if (instanceof(object, "IsoDoor") or object:isDoor())
                            and object:IsOpen() then
                        openDoor = true
                    end
                end)
            end
            local structural = instanceof(object, "IsoThumpable")
                or instanceof(object, "IsoDoor") or instanceof(object, "IsoWindow")
            structural = structural and not openDoor
            if structural or (not farmPlant and props
                    and (props:get("Solid") or props:get("SolidTrans"))) then
                blocked = true
                return
            end
        end
    end)
    return blocked
end

function BearMod.Navigation.footprintBlocked(x, y, z, ignoreX, ignoreY)
    local cell = getCell()
    if not cell then return true end
    if BearMod.Navigation.vehicleBlocksFootprint(
            x, y, z, BEAR_FOOTPRINT_RADIUS) then
        return true
    end
    local samples = {
        { x, y },
        { x + BEAR_FOOTPRINT_RADIUS, y }, { x - BEAR_FOOTPRINT_RADIUS, y },
        { x, y + BEAR_FOOTPRINT_RADIUS }, { x, y - BEAR_FOOTPRINT_RADIUS },
    }
    for i = 1, #samples do
        local sampleX, sampleY = math.floor(samples[i][1]), math.floor(samples[i][2])
        local sq = cell:getGridSquare(sampleX, sampleY, z)
        -- A collision/destruction step can leave the bear's centre embedded in
        -- the edge object of its current square. That square must not reject
        -- every small step away from it; destination-side samples stay strict.
        local escapingCurrent = ignoreX ~= nil and ignoreY ~= nil
            and sampleX == ignoreX and sampleY == ignoreY
        if not escapingCurrent
                and BearMod.Navigation.squareCenterBlocked(sq, true) then
            return true
        end
    end
    return false
end

function BearMod.Navigation.edgeBlocked(fromSquare, toSquare)
    if not fromSquare or not toSquare then return true end
    if fromSquare == toSquare then return false end
    local blocked = false
    pcall(function()
        -- Crop collision metadata can make isBlockedTo() true for an otherwise
        -- open planted row. Walls/windows/closed doors/fences remain explicit.
        local cropEdge = BearMod.Navigation.farmingPlantOnSquare(fromSquare)
            or BearMod.Navigation.farmingPlantOnSquare(toSquare)
        blocked = (not cropEdge and fromSquare:isBlockedTo(toSquare))
            or fromSquare:isWallTo(toSquare) or toSquare:isWallTo(fromSquare)
            or fromSquare:isWindowTo(toSquare) or toSquare:isWindowTo(fromSquare)
        if blocked then return end
        local door = fromSquare:getDoorTo(toSquare) or toSquare:getDoorTo(fromSquare)
        if door and not door:IsOpen() then blocked = true; return end
        -- Bears do not phase through or hop fences yet. Fence destruction or
        -- vaulting will be a separate authored behavior later.
        local ax, ay = fromSquare:getX(), fromSquare:getY()
        local bx, by = toSquare:getX(), toSquare:getY()
        local hop
        if by == ay and bx == ax + 1 then hop = toSquare:getHoppable(false)
        elseif by == ay and bx == ax - 1 then hop = fromSquare:getHoppable(false)
        elseif bx == ax and by == ay + 1 then hop = toSquare:getHoppable(true)
        elseif bx == ax and by == ay - 1 then hop = fromSquare:getHoppable(true) end
        if hop and hop:isHoppable() then blocked = true end
    end)
    return blocked
end

function BearMod.Navigation.safeSingleStepSquares(x0, y0, x1, y1, z)
    local cell = getCell()
    if not cell then return nil end
    local fx, fy, tx, ty = math.floor(x0), math.floor(y0), math.floor(x1), math.floor(y1)
    local fromSquare = cell:getGridSquare(fx, fy, z)
    local toSquare = cell:getGridSquare(tx, ty, z)
    if not fromSquare or BearMod.Navigation.footprintBlocked(x1, y1, z, fx, fy) then return nil end
    if fx == tx and fy == ty then return toSquare end
    if fx ~= tx and fy ~= ty then
        local viaX = cell:getGridSquare(tx, fy, z)
        local viaY = cell:getGridSquare(fx, ty, z)
        local xFirst = viaX and not BearMod.Navigation.squareCenterBlocked(viaX)
            and not BearMod.Navigation.edgeBlocked(fromSquare, viaX)
            and not BearMod.Navigation.edgeBlocked(viaX, toSquare)
        local yFirst = viaY and not BearMod.Navigation.squareCenterBlocked(viaY)
            and not BearMod.Navigation.edgeBlocked(fromSquare, viaY)
            and not BearMod.Navigation.edgeBlocked(viaY, toSquare)
        if not xFirst and not yFirst then return nil end
    elseif BearMod.Navigation.edgeBlocked(fromSquare, toSquare) then
        return nil
    end
    return toSquare
end

-- IsoMovingObject stores XY as Java floats, whereas Lua calculates doubles.
-- Quantize BEFORE collision checks, then use those same values for all setters.
-- Otherwise 5507.999842 can pass a same-tile check but be stored as 5508.0.
function BearMod.Navigation.storageCoordinate(value)
    if value == 0 or value ~= value or math.abs(value) == math.huge then
        return value
    end
    local magnitude = math.abs(value)
    local spacing
    if magnitude < 2 ^ -126 then
        spacing = 2 ^ -149
    else
        local exponent = math.floor(math.log(magnitude) / 0.6931471805599453)
        local power = 2 ^ exponent
        -- Correct logarithm rounding at exact powers of two.
        if power > magnitude then
            exponent = exponent - 1
        elseif magnitude >= power * 2 then
            exponent = exponent + 1
        end
        spacing = 2 ^ (exponent - 23)
    end
    local scaled = magnitude / spacing
    local rounded = math.floor(scaled)
    local fraction = scaled - rounded
    -- IEEE-754 round-to-nearest, ties-to-even (Java double -> float).
    if fraction > 0.5 or (fraction == 0.5 and rounded % 2 ~= 0) then
        rounded = rounded + 1
    end
    local result = rounded * spacing
    if result >= 2 ^ 128 then result = math.huge end
    return value < 0 and -result or result
end

function BearMod.Navigation.storageXY(x, y)
    return BearMod.Navigation.storageCoordinate(x),
        BearMod.Navigation.storageCoordinate(y)
end

function BearMod.Navigation.safeStepSquares(x0, y0, x1, y1, z)
    local dx, dy = x1 - x0, y1 - y0
    local distance = math.sqrt(dx * dx + dy * dy)
    local segments = math.max(1, math.ceil(distance / 0.40))
    local fromX, fromY = x0, y0
    local square
    for i = 1, segments do
        local ratio = i / segments
        local toX = x0 + dx * ratio
        local toY = y0 + dy * ratio
        -- The final probe must be the exact destination used by the setters.
        if i == segments then toX, toY = x1, y1 end
        square = BearMod.Navigation.safeSingleStepSquares(
            fromX, fromY, toX, toY, z)
        if not square or square:isWaterSquare() then return nil end
        fromX, fromY = toX, toY
    end
    return square
end

function BearMod.Navigation.objectProperties(object)
    local props
    pcall(function() props = object:getProperties() end)
    return props
end

function BearMod.Navigation.propertyText(props, key)
    if not props then return "" end
    local value
    pcall(function() value = props:get(key) end)
    return string.lower(tostring(value or ""))
end

function BearMod.Navigation.objectDescriptor(object)
    local bits = {}
    pcall(function() bits[#bits + 1] = object:getName() end)
    pcall(function() bits[#bits + 1] = object:getSprite():getName() end)
    local props = BearMod.Navigation.objectProperties(object)
    bits[#bits + 1] = BearMod.Navigation.propertyText(props, "CustomName")
    bits[#bits + 1] = BearMod.Navigation.propertyText(props, "GroupName")
    bits[#bits + 1] = BearMod.Navigation.propertyText(props, "Material")
    bits[#bits + 1] = BearMod.Navigation.propertyText(props, "Material2")
    return string.lower(table.concat(bits, " ")), props
end

function BearMod.Navigation.blockingObjectBetween(x0, y0, x1, y1, z)
    local cell = getCell()
    if not cell then return nil end
    local fromSquare = cell:getGridSquare(math.floor(x0), math.floor(y0), z)
    local toSquare = cell:getGridSquare(math.floor(x1), math.floor(y1), z)
    if not fromSquare or not toSquare then return nil end

    local hop
    pcall(function()
        local ax, ay, bx, by = fromSquare:getX(), fromSquare:getY(), toSquare:getX(), toSquare:getY()
        if by == ay and bx == ax + 1 then hop = toSquare:getHoppable(false)
        elseif by == ay and bx == ax - 1 then hop = fromSquare:getHoppable(false)
        elseif bx == ax and by == ay + 1 then hop = toSquare:getHoppable(true)
        elseif bx == ax and by == ay - 1 then hop = fromSquare:getHoppable(true) end
    end)
    if hop then return hop end

    local special = toSquare:getSpecialObjects()
    if special then
        for i = 0, special:size() - 1 do
            local object = special:get(i)
            if object and (instanceof(object, "IsoThumpable")
                    or instanceof(object, "IsoDoor") or instanceof(object, "IsoWindow")) then
                return object
            end
        end
    end
    local objects = toSquare:getObjects()
    if objects then
        for i = 0, objects:size() - 1 do
            local object = objects:get(i)
            local props = object and BearMod.Navigation.objectProperties(object)
            if object and (instanceof(object, "IsoThumpable")
                    or (props and (props:get("Solid") or props:get("SolidTrans")))) then
                return object
            end
        end
    end
    return nil
end

function BearMod.isMultiTileObstacle(object)
    if not object then return false end
    local grid
    local read = pcall(function()
        local sprite = object:getSprite()
        grid = sprite and sprite:getSpriteGrid()
    end)
    if not read or not grid then return false end
    -- Treat an unreadable sprite grid conservatively. A failed partial removal
    -- can make IsoObjectUtils loop and flood thousands of warnings in one
    -- frame, so only a positively identified 1x1 grid may remain breakable.
    local width, height
    local dimensionsRead = pcall(function()
        width, height = grid:getWidth(), grid:getHeight()
    end)
    if not dimensionsRead then return true end
    return (tonumber(width) or 2) > 1 or (tonumber(height) or 2) > 1
end

local function removeWorldObject(object)
    if not object then return false end
    if BearMod.ObstacleRemovalFailures[object]
            or BearMod.isMultiTileObstacle(object) then
        return false
    end
    local square = object:getSquare()
    if not square then return false end
    local removed = false
    local ok = pcall(function()
        square:transmitRemoveItemFromSquare(object)
    end)
    if ok then
        local verified, stillPresent = pcall(function()
            local objects = square:getObjects()
            return objects and objects:contains(object) == true
        end)
        removed = verified and not stillPresent
    end
    if removed and BearMod.SpawnWard.isWard(object) then
        BearMod.SpawnWard.store()[BearMod.SpawnWard.key(
            square:getX(), square:getY(), square:getZ())] = nil
    end
    if not removed then
        -- A failed object is never submitted to the engine removal routine
        -- again during this session. This bounds both warning output and CPU
        -- time even for malformed modded single-tile objects.
        BearMod.ObstacleRemovalFailures[object] = true
    end
    return removed
end

local function playStructureBreakSound(bear)
    if not bear then return end
    if isServer() then
        sendServerCommand("BearMod", "structureBreakSound", {
            id = BearMod.clientAnimalId(bear),
            x = bear:getX(), y = bear:getY(), z = bear:getZ(),
        })
    else
        -- Use the vanilla script sound directly. playSoundImpl accepted the
        -- custom FMOD wrapper without throwing but produced no audible voice.
        pcall(function() bear:getEmitter():playSound("WoodGateSmallBreak") end)
    end
    -- The audible event is also a real world sound, so nearby zombies may
    -- investigate the crash. Source=bear prevents its own hearing AI from
    -- reacting to the sound it just made.
    pcall(function()
        addSound(bear, bear:getX(), bear:getY(), bear:getZ(), 28, 25)
    end)
end

function BearMod.hasObjectProperty(props, key)
    if not props then return false end
    local value
    local ok = pcall(function() value = props:get(key) end)
    return ok and value ~= nil
end

BearMod.BuildingStructureProperties = BearMod.BuildingStructureProperties or {
    "WallN", "WallW", "WallNW", "WallSE", "WallNTrans", "WallWTrans",
    "WallNWTrans", "wall", "CornerNorthWall", "CornerWestWall",
    "DoorWallN", "DoorWallW", "DoorWallNTrans", "DoorWallWTrans",
    "doorN", "doorW", "doorFrN", "doorFrW", "GarageDoor",
    "WindowN", "WindowW", "WindowShape",
    "stairsBN", "stairsBW", "stairsMN", "stairsMW", "stairsTN", "stairsTW",
    "RoofGroup", "RoofWallStart", "WestRoofB", "WestRoofM", "WestRoofT",
    "solidfloor", "attachedFloor", "diamondFloor", "transparentFloor",
    "FloorHeight", "FloorAttachmentE", "FloorAttachmentN",
    "FloorAttachmentS", "FloorAttachmentW", "IsFloorAttached",
}

function BearMod.hasAnyObjectProperty(props, keys)
    for i = 1, #keys do
        if BearMod.hasObjectProperty(props, keys[i]) then return true end
    end
    return false
end

function BearMod.objectBelongsToBuilding(object)
    local square = object and object:getSquare()
    if not square then return false end
    local building, room
    pcall(function() building = square:getBuilding() end)
    pcall(function() room = square:getRoom() end)
    return building ~= nil or room ~= nil
end

function BearMod.objectHasContainer(object, props)
    if BearMod.hasObjectProperty(props, "container") then return true end
    local container
    pcall(function() container = object:getContainer() end)
    return container ~= nil
end

function BearMod.protectedNaturalObstacle(object, descriptor, props)
    if instanceof(object, "IsoTree")
            or BearMod.hasObjectProperty(props, "tree") then
        return true
    end
    return descriptor:find("blends_natural", 1, true) ~= nil
        or descriptor:find("jumbo_tree", 1, true) ~= nil
        or descriptor:find("vegetation_trees", 1, true) ~= nil
        or descriptor:find("boulder", 1, true) ~= nil
        or descriptor:find("_rocks", 1, true) ~= nil
end

function BearMod.canBreakObstacle(object)
    if not object then return false end
    if BearMod.SpawnWard.isWard(object) then return true end
    local descriptor, props = BearMod.Navigation.objectDescriptor(object)
    -- Sprite-grid furniture, long gates and other multi-part map objects must
    -- be removed as one complete group. The bear currently removes individual
    -- IsoObjects, so admitting one of these parts can trigger an engine warning
    -- loop. Keep the whole category protected until grouped removal is added.
    if BearMod.isMultiTileObstacle(object) then return false end
    local isWindow = instanceof(object, "IsoWindow")
    local isDoor = instanceof(object, "IsoDoor")
        or (instanceof(object, "IsoThumpable") and object:isDoor())
    local isFence = false
    pcall(function() isFence = object:isHoppable() end)
    local isThumpable = instanceof(object, "IsoThumpable")
    local isBuildingLinked = BearMod.objectBelongsToBuilding(object)
    local isStructural = BearMod.hasAnyObjectProperty(
        props, BearMod.BuildingStructureProperties)
        or descriptor:find("walls_", 1, true) ~= nil
        or descriptor:find("roofs_", 1, true) ~= nil
        or descriptor:find("stairs_", 1, true) ~= nil
        or descriptor:find("floors_", 1, true) ~= nil
    -- Vanilla map chain-link fencing such as fencing_01_21 is an IsoObject
    -- with Material=metalwire rather than a damageable IsoThumpable. Treat
    -- only this light wire-fence family as a bear-breakable metal exception;
    -- solid metal doors, walls and railings retain the normal hard result.
    local isWireFence = descriptor:find("metalwire", 1, true) ~= nil
        or descriptor:find("chainlink", 1, true) ~= nil
        or descriptor:find("chain-link", 1, true) ~= nil
        or descriptor:find("chain link", 1, true) ~= nil
    -- fixtures_doors_fences_01_112..127 are light barred double gates. Their
    -- tiles advertise DoubleDoor + MetalBars + MetalPipe, unlike solid metal
    -- building doors. Keep this exception property-based so every orientation
    -- of the same vanilla gate family behaves consistently.
    local isLightBarGate = BearMod.Navigation.propertyText(props, "DoubleDoor") ~= ""
        and descriptor:find("metalbars", 1, true) ~= nil
        and descriptor:find("metalpipe", 1, true) ~= nil
    local isOutdoorGate = isWireFence or isLightBarGate
        or (isFence and not isWindow)
        or (BearMod.hasObjectProperty(props, "DoubleDoor")
            and not BearMod.hasObjectProperty(props, "GarageDoor")
            and not isBuildingLinked)

    -- Explicit gates and fences win before door/wall protection. This keeps
    -- every outdoor gate orientation breakable without making house doors or
    -- garage doors part of the broad removal policy.
    if isOutdoorGate then
        return true
    end

    -- Never remove map geometry, building openings, storage, or large natural
    -- anchors. These objects may share Solid/IsoThumpable metadata with small
    -- outdoor clutter, so class/property exclusions must run first.
    if isWindow or isDoor or isStructural
            or BearMod.objectHasContainer(object, props)
            or BearMod.protectedNaturalObstacle(object, descriptor, props) then
        return false
    end

    -- Any non-structural IsoThumpable is explicitly authored as damageable.
    -- Movable/scrappable/removable map objects are likewise safe broad-policy
    -- candidates even when placed inside a building.
    local explicitlyRemovable = isThumpable
        or BearMod.hasObjectProperty(props, "CanScrap")
        or BearMod.hasObjectProperty(props, "IsMoveAble")
        or BearMod.hasObjectProperty(props, "canBeRemoved")
    if explicitlyRemovable or not isBuildingLinked then
        return true
    end
    return false
end

BearMod.Obstacles = BearMod.Obstacles or {}

function BearMod.Obstacles.classifyObject(object)
    if not object then
        return { blocksSight = false, blocksMovement = false,
            blocksAttack = false, breakable = false, protected = false }
    end
    local descriptor, props = BearMod.Navigation.objectDescriptor(object)
    local isWindow = instanceof(object, "IsoWindow")
    local isDoor = instanceof(object, "IsoDoor")
        or (instanceof(object, "IsoThumpable") and object:isDoor())
    local openDoor, isFence = false, false
    pcall(function() openDoor = isDoor and object:IsOpen() end)
    pcall(function() isFence = object:isHoppable() end)
    local transparentBarrier = isWindow or isFence
        or descriptor:find("metalwire", 1, true) ~= nil
        or descriptor:find("chainlink", 1, true) ~= nil
        or descriptor:find("chain-link", 1, true) ~= nil
        or descriptor:find("metalbars", 1, true) ~= nil
        or BearMod.hasObjectProperty(props, "SolidTrans")
    local breakable = BearMod.canBreakObstacle(object)
    local blocksMovement = not openDoor
    local blocksSight = blocksMovement and not transparentBarrier
    return {
        object = object,
        descriptor = descriptor,
        blocksSight = blocksSight,
        blocksMovement = blocksMovement,
        blocksAttack = blocksMovement,
        breakable = breakable,
        protected = blocksMovement and not breakable,
    }
end

function BearMod.Obstacles.classifyBetween(x0, y0, x1, y1, z)
    local object = BearMod.Navigation.blockingObjectBetween(x0, y0, x1, y1, z)
    if object then return BearMod.Obstacles.classifyObject(object) end
    local cell = getCell()
    local fromSquare = cell and cell:getGridSquare(math.floor(x0), math.floor(y0), z)
    local toSquare = cell and cell:getGridSquare(math.floor(x1), math.floor(y1), z)
    if fromSquare and toSquare
            and BearMod.Navigation.edgeBlocked(fromSquare, toSquare) then
        return { blocksSight = true, blocksMovement = true,
            blocksAttack = true, breakable = false, protected = true }
    end
    return { blocksSight = false, blocksMovement = false,
        blocksAttack = false, breakable = false, protected = false }
end

-- A* works from tile centres, while the Bear37 body can contact an obstacle
-- with either shoulder first. Probe the centre and both body-width lanes so a
-- breakable fence or movable object is not promoted to an absolute wall merely
-- because the centre ray missed it. Unknown, vehicle and protected collisions
-- remain impassable. Diagonal nodes are still rejected by stepClear and are
-- reached through explicit orthogonal nodes, preventing corner cutting.
function BearMod.Obstacles.breakableLaneOnly(fromSquare, toSquare, dx, dy, z)
    if not fromSquare or not toSquare then return false end
    local length = math.sqrt(dx * dx + dy * dy)
    if length <= 0.0001 then return false end
    local sideX, sideY = -dy / length, dx / length
    local x0, y0 = fromSquare:getX() + 0.5, fromSquare:getY() + 0.5
    local x1, y1 = toSquare:getX() + 0.5, toSquare:getY() + 0.5
    local found, protected = false, false
    local seen = {}
    local widths = { 0, BEAR_FOOTPRINT_RADIUS, -BEAR_FOOTPRINT_RADIUS }
    for i = 1, #widths do
        local offset = widths[i]
        local object = BearMod.Navigation.blockingObjectBetween(
            x0 + sideX * offset, y0 + sideY * offset,
            x1 + sideX * offset, y1 + sideY * offset, z)
        if object and not seen[object] then
            seen[object] = true
            local classification = BearMod.Obstacles.classifyObject(object)
            if classification.blocksMovement then
                found = true
                if not classification.breakable then protected = true end
            end
        end
    end
    return found and not protected
end

function BearMod.Obstacles.hasClearSightLine(observer, target)
    if not observer or not target then return false end
    local z = math.floor(observer:getZ())
    if z ~= math.floor(target:getZ()) then return false end
    local dx, dy = target:getX() - observer:getX(), target:getY() - observer:getY()
    local distance = math.sqrt(dx * dx + dy * dy)
    if distance <= 0.0001 then return true end
    local steps = math.max(1, math.ceil(distance / 0.35))
    local previousX, previousY = observer:getX(), observer:getY()
    for i = 1, steps do
        local ratio = i / steps
        local x = observer:getX() + dx * ratio
        local y = observer:getY() + dy * ratio
        if math.floor(previousX) ~= math.floor(x)
                or math.floor(previousY) ~= math.floor(y) then
            local edge = BearMod.Obstacles.classifyBetween(
                previousX, previousY, x, y, z)
            if edge.blocksSight then return false end
        end
        previousX, previousY = x, y
    end
    return true
end

function BearMod.Obstacles.hasClearSightLineToPoint(x0, y0, x1, y1, z)
    x0, y0, x1, y1, z = tonumber(x0), tonumber(y0), tonumber(x1),
        tonumber(y1), math.floor(tonumber(z) or -99)
    if not x0 or not y0 or not x1 or not y1 then return false end
    local dx, dy = x1 - x0, y1 - y0
    local distance = math.sqrt(dx * dx + dy * dy)
    if distance <= 0.0001 then return true end
    local steps = math.max(1, math.ceil(distance / 0.35))
    local previousX, previousY = x0, y0
    for i = 1, steps do
        local ratio = i / steps
        local x, y = x0 + dx * ratio, y0 + dy * ratio
        if math.floor(previousX) ~= math.floor(x)
                or math.floor(previousY) ~= math.floor(y) then
            local edge = BearMod.Obstacles.classifyBetween(
                previousX, previousY, x, y, z)
            if edge.blocksSight then
                -- The sound-producing appliance may itself occupy a solid
                -- destination tile. From an adjacent open tile that is still
                -- a successful inspection; a wall/closed door on the final
                -- edge is not.
                if i < steps then return false end
                local cell = getCell and getCell()
                local fromSquare = cell and cell:getGridSquare(
                    math.floor(previousX), math.floor(previousY), z)
                local toSquare = cell and cell:getGridSquare(
                    math.floor(x), math.floor(y), z)
                if BearMod.Navigation.edgeBlocked(fromSquare, toSquare) then
                    return false
                end
            end
        end
        previousX, previousY = x, y
    end
    return true
end

-- Return the first movement-blocking edge crossed by a melee attack ray.
-- Transparent fences remain visible through hasClearSightLine(), but they must
-- still intercept claws before the character standing behind them is hit.
function BearMod.Obstacles.firstAttackBarrier(observer, target)
    if not observer or not target then return nil end
    local z = math.floor(observer:getZ())
    if z ~= math.floor(target:getZ()) then
        return { blocksAttack = true, breakable = false, protected = true }
    end
    local dx, dy = target:getX() - observer:getX(), target:getY() - observer:getY()
    local distance = math.sqrt(dx * dx + dy * dy)
    if distance <= 0.0001 then return nil end
    local steps = math.max(1, math.ceil(distance / 0.35))
    local previousX, previousY = observer:getX(), observer:getY()
    for i = 1, steps do
        local ratio = i / steps
        local x = observer:getX() + dx * ratio
        local y = observer:getY() + dy * ratio
        if math.floor(previousX) ~= math.floor(x)
                or math.floor(previousY) ~= math.floor(y) then
            local edge = BearMod.Obstacles.classifyBetween(
                previousX, previousY, x, y, z)
            if edge.blocksAttack then return edge end
        end
        previousX, previousY = x, y
    end
    return nil
end

-- Bounded local probe: never use an unseen target's live position to decide
-- whether a committed rush should continue past its last observed point.
function BearMod.Obstacles.committedBarrierAhead(bear, ai)
    local dx, dy = ai.committedDirX, ai.committedDirY
    if not dx or not dy then
        local forward = bear:getForwardDirection()
        dx, dy = forward and forward:getX() or 0,
            forward and forward:getY() or 0
    end
    local length = math.sqrt(dx * dx + dy * dy)
    if length <= 0.0001 then return nil end
    dx, dy = dx / length, dy / length
    local x0, y0, z = bear:getX(), bear:getY(), math.floor(bear:getZ())
    local previousX, previousY = x0, y0
    for i = 1, 4 do
        local x, y = x0 + dx * i * 0.35, y0 + dy * i * 0.35
        local edge = BearMod.Obstacles.classifyBetween(previousX, previousY, x, y, z)
        if edge.blocksMovement then return edge end
        previousX, previousY = x, y
    end
    return nil
end

function BearMod.damageChargeObstacle(object)
    if not object then return "blocked" end
    if not BearMod.Obstacles.classifyObject(object).breakable then return "protected" end
    return removeWorldObject(object) and "destroyed" or "hard"
end

-- A charging bear opens a body-width gap rather than removing only the exact
-- fence segment touched by its centre.  Adjacent candidates are still passed
-- through BearMod.damageChargeObstacle(), so protected structures remain intact. The
-- same body-width opening is reused by the walking claw obstacle strike.
local function damageAdjacentChargeObstacles(bear, nx, ny, dirX, dirY, primary)
    local length = math.sqrt(dirX * dirX + dirY * dirY)
    if length <= 0.0001 then return 0 end

    -- Use the dominant travel axis. This keeps the two samples aligned with
    -- tile-edge fences even when the bear approaches them diagonally.
    local sideX, sideY
    if math.abs(dirX) >= math.abs(dirY) then
        sideX, sideY = 0, 1
    else
        sideX, sideY = 1, 0
    end

    local z = math.floor(bear:getZ())
    local x0, y0 = bear:getX(), bear:getY()
    local seen = { [primary] = true }
    local affected = 0
    for _, sign in ipairs({ -1, 1 }) do
        local ox, oy = sideX * sign, sideY * sign
        local adjacent = BearMod.Navigation.blockingObjectBetween(
            x0 + ox, y0 + oy, nx + ox, ny + oy, z)
        if adjacent and not seen[adjacent] then
            seen[adjacent] = true
            local result = BearMod.damageChargeObstacle(adjacent)
            affected = affected + 1
            if DEBUG_AI_STATE then
                local descriptor = BearMod.Navigation.objectDescriptor(adjacent)
                print(string.format(
                    "BMCOLL id=%s adjacent=%s result=%s side=%d",
                    tostring(bear:getAnimalID()), tostring(descriptor),
                    tostring(result), sign))
            end
        end
    end
    return affected
end

-- The centre ray can pass just beyond the end of a fence while one shoulder is
-- already inside the bear footprint. Probe two narrow parallel shoulder lanes
-- only after the full footprint rejects the step. This still uses
-- blockingObjectBetween(), so vegetation is not promoted to a destructible
-- structure and the existing wood/metal rules remain authoritative.
local function blockingObjectAcrossChargeLane(bear, nx, ny, dirX, dirY)
    local length = math.sqrt(dirX * dirX + dirY * dirY)
    if length <= 0.0001 then return nil end
    local forwardX, forwardY = dirX / length, dirY / length
    local sideX, sideY = -forwardY, forwardX
    local x0, y0 = bear:getX(), bear:getY()
    local z = math.floor(bear:getZ())

    -- The centre advances only a few hundredths of a tile per update, while the
    -- front of the bear footprint is already about a third of a tile ahead.
    -- Probe through that leading edge first; gates frequently block this nose
    -- sample before either the centre or parallel shoulder rays cross the tile
    -- boundary that owns the object.
    local frontX = nx + forwardX * BEAR_FOOTPRINT_RADIUS
    local frontY = ny + forwardY * BEAR_FOOTPRINT_RADIUS
    local obstacle = BearMod.Navigation.blockingObjectBetween(
        x0, y0, frontX, frontY, z)
    if obstacle then return obstacle, 0, BEAR_FOOTPRINT_RADIUS end

    for _, width in ipairs({ BEAR_FOOTPRINT_RADIUS, BEAR_FOOTPRINT_RADIUS + 0.18 }) do
        for _, sign in ipairs({ -1, 1 }) do
            local ox, oy = sideX * width * sign, sideY * width * sign
            obstacle = BearMod.Navigation.blockingObjectBetween(
                x0 + ox, y0 + oy,
                frontX + ox, frontY + oy, z)
            if obstacle then return obstacle, sign, width end
        end
    end
    return nil
end

-- A diagonal approach can put an axis-aligned fence against a footprint
-- corner while every forward/perpendicular lane above remains inside its
-- current tile. Only after safeStepSquares() has rejected the full footprint,
-- sweep the actual cardinal contact points (plus four rounded corners). This
-- keeps the extra detection body-local and avoids selecting unrelated nearby
-- structures.
local function blockingObjectAcrossFootprintContact(bear, nx, ny, dirX, dirY)
    local length = math.sqrt(dirX * dirX + dirY * dirY)
    if length <= 0.0001 then return nil end
    local forwardX, forwardY = dirX / length, dirY / length
    local radius = BEAR_FOOTPRINT_RADIUS
    local corner = radius * 0.70710678
    local offsets = {
        { radius, 0, "east" }, { -radius, 0, "west" },
        { 0, radius, "south" }, { 0, -radius, "north" },
        { corner, corner, "south_east" },
        { corner, -corner, "north_east" },
        { -corner, corner, "south_west" },
        { -corner, -corner, "north_west" },
    }
    local x0, y0 = bear:getX(), bear:getY()
    local frontX = nx + forwardX * radius
    local frontY = ny + forwardY * radius
    local z = math.floor(bear:getZ())
    for i = 1, #offsets do
        local offset = offsets[i]
        local obstacle = BearMod.Navigation.blockingObjectBetween(
            x0 + offset[1], y0 + offset[2],
            frontX + offset[1], frontY + offset[2], z)
        if obstacle then return obstacle, offset[3] end
    end
    return nil
end

-- Small server-authoritative tile BFS used only when a direct step is
-- obstructed. It avoids AnimalPathFindState (which breaks this imported
-- skeleton's render transform) while still finding open doors and corridors.
local NAV_RADIUS = 24
local NAV_MAX_TILES = 1400
local NAV_FAILED_RETRY_MS = 3000
local NAV_TARGET_REPLAN_MS = 750
local NAV_DIRS = { {1,0}, {-1,0}, {0,1}, {0,-1} }

local function tileKey(x, y)
    return tostring(x) .. ":" .. tostring(y)
end

local function findTilePath(bear, target)
    local cell = getCell()
    local start = bear:getSquare()
    local goal = target:getSquare()
    if not cell or not start or not goal or start:getZ() ~= goal:getZ() then return nil end
    local sx, sy, gx, gy, z = start:getX(), start:getY(), goal:getX(), goal:getY(), start:getZ()
    if math.abs(gx - sx) > NAV_RADIUS or math.abs(gy - sy) > NAV_RADIUS then return nil end

    local startKey, goalKey = tileKey(sx, sy), tileKey(gx, gy)
    local queue, head = { { x = sx, y = sy } }, 1
    local seen, parent = { [startKey] = true }, {}
    local count = 1
    while head <= #queue and count <= NAV_MAX_TILES do
        local node = queue[head]; head = head + 1
        local nodeKey = tileKey(node.x, node.y)
        if nodeKey == goalKey then
            local reverse = {}
            local key = goalKey
            while key do
                local px, py = key:match("^(-?%d+):(-?%d+)$")
                reverse[#reverse + 1] = { x = tonumber(px), y = tonumber(py), z = z }
                key = parent[key]
            end
            local path = {}
            for i = #reverse, 1, -1 do path[#path + 1] = reverse[i] end
            return path
        end
        local fromSquare = cell:getGridSquare(node.x, node.y, z)
        for _, dir in ipairs(NAV_DIRS) do
            local nx, ny = node.x + dir[1], node.y + dir[2]
            if math.abs(nx - sx) <= NAV_RADIUS and math.abs(ny - sy) <= NAV_RADIUS then
                local key = tileKey(nx, ny)
                if not seen[key] then
                    local toSquare = cell:getGridSquare(nx, ny, z)
                    if toSquare and not toSquare:isWaterSquare()
                            and not BearMod.Navigation.squareCenterBlocked(toSquare)
                            and not BearMod.Navigation.footprintBlocked(
                                nx + 0.5, ny + 0.5, z)
                            and not BearMod.Navigation.edgeBlocked(fromSquare, toSquare) then
                        seen[key] = true
                        parent[key] = nodeKey
                        queue[#queue + 1] = { x = nx, y = ny }
                        count = count + 1
                    end
                end
            end
        end
    end
    return nil
end

local function waypointToward(bear, target)
    local id = bear:getAnimalID()
    local now = BearMod.Clock.now()
    local tx, ty, tz = math.floor(target:getX()), math.floor(target:getY()), math.floor(target:getZ())
    local nav = BearMod.Navigation[id] or {}
    local targetChanged = nav.tx ~= tx or nav.ty ~= ty or nav.tz ~= tz
    -- A valid path stays cached until the target changes tile. The previous
    -- condition rebuilt even a valid 1,800-tile BFS every 900 ms, causing a
    -- visible periodic hitch whenever a wall separated bear and player.
    local failedRetryDue = not nav.path and now >= (nav.retryAt or 0)
    local targetReplanDue = targetChanged and now >= (nav.replanAt or 0)
    if targetReplanDue or failedRetryDue then
        nav.path = findTilePath(bear, target)
        nav.index = nav.path and 2 or nil
        nav.tx, nav.ty, nav.tz = tx, ty, tz
        nav.retryAt = now + NAV_FAILED_RETRY_MS
        nav.replanAt = now + NAV_TARGET_REPLAN_MS
        BearMod.Navigation[id] = nav
    end
    if not nav.path or not nav.index then return nil end

    local bx, by = math.floor(bear:getX()), math.floor(bear:getY())
    while nav.index <= #nav.path do
        local point = nav.path[nav.index]
        if point.x == bx and point.y == by then nav.index = nav.index + 1
        else return point.x + 0.5, point.y + 0.5 end
    end
    return target:getX(), target:getY()
end

local function hasClearAttackLine(bear, target)
    if not bear or not target then return false end
    local bz, tz = math.floor(bear:getZ()), math.floor(target:getZ())
    if bz ~= tz then return false end

    local blocked = false
    local checked = false
    if LosUtil and LosUtil.lineClearCollide then
        local ok, result = pcall(function()
            return LosUtil.lineClearCollide(
                math.floor(target:getX()), math.floor(target:getY()), tz,
                math.floor(bear:getX()), math.floor(bear:getY()), bz,
                false)
        end)
        if ok then checked, blocked = true, result == true end
    end
    if checked and blocked then return false end

    if BearMod.Obstacles.firstAttackBarrier(bear, target) then return false end

    -- Explicit adjacent-edge check covers walls, windows, doors and fences in
    -- case lineClearCollide degrades or treats a transparent edge as visible.
    local fromSquare, toSquare = bear:getSquare(), target:getSquare()
    if fromSquare and toSquare then
        local dx = math.abs(fromSquare:getX() - toSquare:getX())
        local dy = math.abs(fromSquare:getY() - toSquare:getY())
        if dx + dy == 1 then
            local edge = BearMod.Obstacles.classifyBetween(
                bear:getX(), bear:getY(), target:getX(), target:getY(), bz)
            if edge.blocksAttack then return false end
        end
    end
    return true
end

local function characterClearAt(bear, target, x, y)
    local players = getOnlinePlayers and getOnlinePlayers()
    if players then
        for i = 0, players:size() - 1 do
            local player = players:get(i)
            if player and not player:isDead() and player ~= target then
                local dx, dy = player:getX() - x, player:getY() - y
                if dx * dx + dy * dy < CHARACTER_CLEARANCE * CHARACTER_CLEARANCE then
                    return false
                end
            end
        end
    end
    return true
end

local function setAttackAnim(bear, attackType, dirX, dirY, telegraphMs, swipeTiming)
    local attackRun = attackType == "run"
    local attackStand = attackType == "stand"
    local attackSneak = attackType == "sneak" or attackType == "sneak_walk"
    local hasAttackDestination = attackRun or attackStand or attackSneak
    if SUPPRESS_ATTACK_VISUALS then
        pcall(function()
            bear:setVariable("bearAttackRun", false)
            bear:setVariable("bearAttackStand", false)
            bear:setVariable("bearRecovery", false)
        end)
        return
    end
    -- Keep a valid Bear37 pose selected throughout every handoff. Attack starts
    -- select their destination first; a cancel without a destination falls back
    -- to the authored standing-breathing hold rather than selectors=none.
    pcall(function()
        if attackStand then
            bear:setVariable("BearModSwipePhase", 0.0)
            bear:setVariable("BearModSwipeLeft", swipeTiming ~= nil and swipeTiming.side == "left")
            bear:setVariable("BearModSwipePhased", swipeTiming ~= nil)
        end
        if attackRun then
            bear:setVariable("bearAttackRun", true)
        elseif attackStand then
            bear:setVariable("bearAttackStand", true)
        elseif attackSneak then
            bear:setVariable("BearModTelegraphSpeed", 1600 / math.max(150, telegraphMs or 1600))
            bear:setVariable("BearModSneakWalkSpeed", BearMod.CombatTiming.config.shortRush.walkSpeedFactor)
            bear:setVariable("BearModSneakWalking", attackType == "sneak_walk")
            bear:setVariable("bearSneak", true)
        else
            bear:setVariable("bearHold", true)
        end
        setAlertAnim(bear, nil)
        bear:setVariable("bearRecovery", false)
        bear:setVariable("bearAttackRun", attackRun)
        bear:setVariable("bearAttackStand", attackStand)
        bear:setVariable("bearSneak", attackSneak)
        bear:setVariable("bearAttackTurn", false)
        bear:setVariable("bearEating", false)
        if hasAttackDestination then bear:setVariable("bearHold", false) end
    end)
    if isServer() then
        BearMod.sendVisualEvent(bear, "attackAnim", {
            attackType = attackType or "",
            fx = dirX, fy = dirY,
            telegraphMs = telegraphMs,
            sneakWalkSpeed = BearMod.CombatTiming.config.shortRush.walkSpeedFactor,
            swipeTiming = swipeTiming,
        })
    end
end

-- Expose the selector through the existing BearMod namespace as well. Large
-- Kahlua functions are limited to 60 captured upvalues, so late behaviour
-- branches must not capture another top-level local merely to select a clip.
BearMod.setAttackAnim = setAttackAnim

-- High-priority Bear37 actions that do not belong to the vanilla animal
-- state machine. The destination is enabled first; only then are the old
-- selectors released, preserving a valid custom-skeleton pose every frame.
function BearMod.setSpecialAnim(bear, selector)
    if not bear then return end
    pcall(function()
        if selector == "turn" then bear:setVariable("bearAttackTurn", true) end
        if selector == "eat" then bear:setVariable("bearEating", true) end
        if selector ~= "" then
            bear:setVariable("bearWalk", false)
            bear:setVariable("bearChase", false)
            bear:setVariable("bearHold", false)
            bear:setVariable("bearRecovery", false)
            bear:setVariable("bearAttackRun", false)
            bear:setVariable("bearAttackStand", false)
        end
        bear:setVariable("bearAttackTurn", selector == "turn")
        bear:setVariable("bearEating", selector == "eat")
    end)
    if selector == "turn" then
        BearMod.Brain.recordMovement(bear, "TURN")
    elseif selector == "eat" then
        BearMod.Brain.recordMovement(bear, "IDLE")
    end
    if isServer() then
        BearMod.sendVisualEvent(bear, "specialAnim", {
            selector = selector or ""
        })
    end
end

function BearMod.finishSpecialAnim(bear, mode)
    if not bear then return end
    pcall(function()
        -- Destination first, special source second.
        bear:setVariable("bearWalk", mode == "walk")
        bear:setVariable("bearChase", mode == "run")
        bear:setVariable("bearRecovery", mode == "idle")
        bear:setVariable("bearAttackTurn", false)
        bear:setVariable("bearEating", false)
    end)
    BearMod.Brain.recordMovement(bear,
        mode == "run" and "RUN" or mode == "walk" and "WALK" or "IDLE")
    if isServer() then
        BearMod.sendVisualEvent(bear, "finishSpecialAnim", {
            mode = mode or "walk"
        })
    end
end

local function syncHoldAnim(bear, enabled)
    bear:setVariable("bearHold", enabled == true)
    if enabled == true then BearMod.Brain.recordMovement(bear, "IDLE") end
    if isServer() then
        BearMod.sendVisualEvent(bear, "holdAnim", {
            enabled = enabled == true
        })
    end
end

local function syncRetreatAnim(bear, enabled)
    bear:setVariable("bearRetreat", enabled == true)
    if enabled == true then BearMod.Brain.recordMovement(bear, "BACKWARD") end
    if isServer() then
        BearMod.sendVisualEvent(bear, "retreatAnim", {
            enabled = enabled == true
        })
    end
end

clearRetreatAnim = function(bear)
    local ai = BearMod.AI[bear:getAnimalID()]
    if ai and ai.retreatVisual then
        syncRetreatAnim(bear, false)
        ai.retreatVisual = false
    else
        bear:setVariable("bearRetreat", false)
    end
end

local function finishAttackAnim(bear, mode)
    pcall(function()
        clearRetreatAnim(bear)
        bear:setVariable("animalRunning", false)
        if mode == "run" then setRunAnimFactor(bear, 1.0) end
        -- Select the destination before clearing the high-priority attack node.
        -- This prevents the custom skeleton from entering an unposed frame.
        bear:setVariable("bearHold", mode == "hold")
        bear:setVariable("bearRecovery", mode == "idle")
        bear:setVariable("bearWalk", mode == "walk")
        bear:setVariable("bearChase", mode == "run")
        bear:setVariable("bearAttackRun", false)
        bear:setVariable("bearAttackStand", false)
        bear:setVariable("bearSneak", false)
    end)
    BearMod.Brain.recordMovement(bear,
        mode == "run" and "RUN" or mode == "walk" and "WALK" or "IDLE")
    if isServer() then
        BearMod.sendVisualEvent(bear, "finishAttackAnim", {
            mode = mode or "idle"
        })
    end
end

BearMod.finishAttackAnim = finishAttackAnim

setRecoveryAnim = function(bear, enabled)
    if SUPPRESS_RECOVERY_VISUALS then
        pcall(function() bear:setVariable("bearRecovery", false) end)
        return
    end
    if enabled == true then
        pcall(function()
            -- Destination first; never clear the attack node into an empty pose.
            bear:setVariable("bearRecovery", true)
            bear:setVariable("bearAttackRun", false)
            bear:setVariable("bearAttackStand", false)
        end)
    end
    pcall(function() bear:setVariable("bearRecovery", enabled == true) end)
    if isServer() then
        local id = BearMod.clientAnimalId(bear)
        local wanted = enabled == true
        -- Movement calls this helper every simulation tick. Replicate only an
        -- actual selector edge; sending the same false value at 10 Hz flooded
        -- co-op clients and repeatedly reset their animation graph.
        if id ~= nil and BearMod.RecoveryVisualState[id] == wanted then
            return
        end
        if id ~= nil then BearMod.RecoveryVisualState[id] = wanted end
        BearMod.sendVisualEvent(bear, "recoveryAnim", {
            enabled = wanted
        })
    end
end

function BearMod.beginWalkObstacleStrike(bear, obstacle, dirX, dirY, now)
    if not bear or not obstacle
            or not BearMod.Obstacles.classifyObject(obstacle).breakable then
        return false
    end
    local id = bear:getAnimalID()
    if BearMod.ObstacleStrikes[id] or BearMod.Attacks[id] then return false end
    local square = obstacle:getSquare()
    if not square then return false end
    local directionLength = math.sqrt((dirX or 0) * (dirX or 0)
        + (dirY or 0) * (dirY or 0))
    if directionLength <= 0.0001 then return false end
    dirX, dirY = dirX / directionLength, dirY / directionLength
    local ai = BearMod.AI[id]

    BearMod.ObstacleStrikes[id] = {
        obstacle = obstacle,
        hitAt = now + STAND_WINDUP_MS,
        clearAt = now + STAND_ANIM_MS,
        dirX = dirX,
        dirY = dirY,
        impactX = square:getX() + 0.5,
        impactY = square:getY() + 0.5,
        resumeX = ai and ai.lastSeenX or nil,
        resumeY = ai and ai.lastSeenY or nil,
        resumeZ = ai and ai.lastSeenZ or nil,
        hit = false,
    }
    BearMod.Navigation[id] = nil
    setAttackAnim(bear, "stand")
    if ai and ai.holdVisual then
        syncHoldAnim(bear, false)
        ai.holdVisual = false
    end
    clearRetreatAnim(bear)
    setRecoveryAnim(bear, false)
    bear:setVariable("animalRunning", false)
    bear:setVariable("bearChase", false)
    bear:setVariable("bearWalk", false)
    bear:stopAllMovementNow()
    bear:getBehavior():setBlockMovement(true)
    -- Fence objects are frequently owned by the tile behind or beside the
    -- actual crossed edge. Facing that tile centre can turn the bear away from
    -- the collision. The attempted movement vector is the authoritative strike
    -- direction and remains valid after the object is removed.
    pcall(function() bear:setForwardDirection(dirX, dirY) end)
    print(string.format(
        "BMWALKCOLL id=%s phase=strike_start obstacle=%s dir=%.3f,%.3f",
        tostring(id), tostring(BearMod.Navigation.objectDescriptor(obstacle)), dirX, dirY))
    return true
end

function BearMod.updateWalkObstacleStrike(id, bear, strike, now)
    bear:stopAllMovementNow()
    bear:getBehavior():setBlockMovement(true)
    if strike.dirX and strike.dirY then
        pcall(function()
            bear:setForwardDirection(strike.dirX, strike.dirY)
        end)
    end
    if not strike.hit and now >= (strike.hitAt or now) then
        strike.hit = true
        local result = BearMod.damageChargeObstacle(strike.obstacle)
        strike.result = result
        BearMod.Movement.record(bear, "IDLE",
            result == "destroyed" and BearMod.Movement.Result.BROKE_THROUGH
                or result == "protected" and BearMod.Movement.Result.NEED_DETOUR
                or BearMod.Movement.Result.STUCK,
            strike.dirX, strike.dirY, "walk_obstacle_" .. tostring(result))
        print(string.format(
            "BMWALKCOLL id=%s phase=hit obstacle=%s result=%s",
            tostring(id), tostring(BearMod.Navigation.objectDescriptor(strike.obstacle)),
            tostring(result)))
        if result == "destroyed" then
            damageAdjacentChargeObstacles(
                bear, strike.impactX, strike.impactY,
                strike.dirX or 0, strike.dirY or 0, strike.obstacle)
            playStructureBreakSound(bear)
        end
    end
    if now >= (strike.clearAt or now) then
        BearMod.ObstacleStrikes[id] = nil
        local ai = BearMod.AI[id]
        if ai and strike.result == "destroyed" then
            BearMod.Navigation[id] = nil
            -- The obstacle may have been destroyed after this state's A*
            -- attempt had already cached a failed or now-stale route. Keeping
            -- that cache makes the bear stand at the new opening until the
            -- search timeout. Rebuild from its post-strike position instead.
            if BearMod.Pathing and BearMod.Pathing.invalidateAfterObstacleBreak then
                BearMod.Pathing.invalidateAfterObstacleBreak(ai)
            end
            pcall(function()
                bear:setForwardDirection(strike.dirX, strike.dirY)
            end)

            local resumeX = strike.resumeX or ai.lastSeenX
            local resumeY = strike.resumeY or ai.lastSeenY
            local resumeZ = strike.resumeZ or ai.lastSeenZ
            local pursuitResume = ai.target and resumeX and resumeY
                and resumeZ ~= nil and BearMod.Sensing
                and BearMod.Sensing.activePursuit
                and BearMod.Sensing.activePursuit(ai)
            if pursuitResume then
                -- Only an already active target pursuit receives the temporary
                -- last-seen continuation. ROAM, FORAGE and point-search states
                -- retain their own existing paths after breaking an obstacle.
                ai.obstacleResumeStartedAt = now
                ai.obstacleResumeUntil = now + OBSTACLE_REACQUIRE_MS
                ai.obstacleResumeX, ai.obstacleResumeY, ai.obstacleResumeZ =
                    resumeX, resumeY, resumeZ
                ai.obstacleResumeLogged = false
                if BearMod.Pathing and BearMod.Pathing.clearPursuit then
                    BearMod.Pathing.clearPursuit(ai)
                end
                print(string.format(
                    "BMWALKCOLL id=%s phase=resume_armed duration=%d state=%s dir=%.3f,%.3f lastSeen=%s,%s",
                    tostring(id), OBSTACLE_REACQUIRE_MS, tostring(ai.state),
                    strike.dirX or 0, strike.dirY or 0,
                    tostring(resumeX), tostring(resumeY)))
            else
                -- Do not leave a stale pursuit overlay on non-pursuit movement.
                ai.obstacleResumeStartedAt = nil
                ai.obstacleResumeUntil = nil
                ai.obstacleResumeX, ai.obstacleResumeY,
                    ai.obstacleResumeZ = nil, nil, nil
                ai.obstacleResumeLogged = nil
            end
        end
        finishAttackAnim(bear, "walk")
        bear:getBehavior():setBlockMovement(false)
        return false
    end
    return true
end

local function setDeathAnim(bear)
    -- Clear every locomotion/attack selector before setting the terminal clip.
    -- Once native health reaches zero IsoAnimal.update() returns early, so the
    -- death track must already be selected at that point.
    pcall(function()
        -- Terminal destination first, then release every live selector.
        bear:setVariable("bearDeath", true)
        bear:setVariable("bearSneak", false)
        setAlertAnim(bear, nil)
        clearRetreatAnim(bear)
        bear:setVariable("animalRunning", false)
        bear:setVariable("bearChase", false)
        bear:setVariable("bearWalk", false)
        bear:setVariable("bearHold", false)
        bear:setVariable("bearRecovery", false)
        bear:setVariable("bearAttackRun", false)
        bear:setVariable("bearAttackStand", false)
        bear:setVariable("bearAttackTurn", false)
        bear:setVariable("bearEating", false)
        bear:stopAllMovementNow()
        bear:getBehavior():setBlockMovement(true)
    end)
    if isServer() then
        BearMod.sendVisualEvent(bear, "deathAnim")
    end
end

-- Defined below updateStrike, but also used by its post-hit cooldown phase.
local glideToward

local function beginCollisionRetreat(bear, dirX, dirY, obstacle, now)
    local id = bear:getAnimalID()
    local ai = BearMod.AI[id] or setAIState(id, "ROAM", nil)
    if BearMod.Attacks[id] then
        BearMod.Attacks[id] = nil
        finishAttackAnim(bear, "walk")
    end
    -- Collision is a movement overlay, not a new behavioural goal. Preserve
    -- the current target, combat memory, charge timing and hunt phase.
    ai.collision = {
        untilAt = now + COLLISION_RETREAT_MS,
        dirX = -dirX,
        dirY = -dirY,
        obstacle = obstacle,
    }
    ai.blockedObject = obstacle
    ai.blockedUntil = now + OBSTACLE_RECHARGE_MS
    BearMod.Navigation[id] = nil
    if not ai.collision.retreatVisual then
        syncRetreatAnim(bear, true)
        ai.collision.retreatVisual = true
    end
    bear:setVariable("animalRunning", false)
    bear:setVariable("bearChase", false)
    bear:setVariable("bearWalk", false)
end

local function updateCollisionOverlay(bear, ai, now)
    local collision = ai and ai.collision
    if not collision then return false end
    local rx, ry = collision.dirX or 0, collision.dirY or 0
    local length = math.sqrt(rx * rx + ry * ry)
    if now < (collision.untilAt or 0) and length > 0.0001 then
        rx, ry = rx / length, ry / length
        local retreatStep = BearMod.scaledMoveStep(COLLISION_RETREAT_STEP)
        local nx = bear:getX() + rx * retreatStep
        local ny = bear:getY() + ry * retreatStep
        nx, ny = BearMod.Navigation.storageXY(nx, ny)
        local square = BearMod.Navigation.safeStepSquares(
            bear:getX(), bear:getY(), nx, ny, math.floor(bear:getZ()))
        if square and not square:isWaterSquare() then
            bear:getBehavior():setBlockMovement(true)
            bear:setVariable("animalRunning", false)
            bear:setVariable("bearChase", false)
            bear:setVariable("bearWalk", false)
            bear:setX(nx); bear:setY(ny)
            bear:setNextX(nx); bear:setNextY(ny)
            if bear:getSquare() ~= square then bear:setCurrent(square) end
            return true
        end
    end
    -- The parent state resumes on the next update. Hold the breathing pose over
    -- that boundary instead of exposing a selector-free render evaluation.
    syncHoldAnim(bear, true)
    ai.holdVisual = true
    clearRetreatAnim(bear)
    ai.collision = nil
    -- The parent state remains intact and resumes on the next update.
    return false
end

function BearMod.clearUnresolvedFootprint(ai)
    if not ai then return end
    ai.unresolvedFootprintAt = nil
    ai.unresolvedFootprintX = nil
    ai.unresolvedFootprintY = nil
end

-- A wide Bear37 footprint can touch furniture even when the centre ray does
-- not cross the object that owns the collision. Track actual world progress
-- across both run and walk locomotion, then hand the pursuit to shared A*
-- instead of leaving the bear animating against that object forever.
function BearMod.requestUnresolvedFootprintPursuit(ai, bear, target, now, reason)
    if not ai or not bear or not target then return false end
    local movedFromProbe = ai.unresolvedFootprintX
        and ((bear:getX() - ai.unresolvedFootprintX) ^ 2
            + (bear:getY() - ai.unresolvedFootprintY) ^ 2 > 0.0225)
    if not ai.unresolvedFootprintAt or movedFromProbe then
        ai.unresolvedFootprintAt = now
        ai.unresolvedFootprintX = bear:getX()
        ai.unresolvedFootprintY = bear:getY()
        return false
    end
    if now - ai.unresolvedFootprintAt < 300 then return false end

    local requested = BearMod.Pathing and BearMod.Pathing.requestPursuit
        and BearMod.Pathing.requestPursuit(ai, bear, target, now, reason)
    if requested and DEBUG_AI_STATE then
        print(string.format(
            "BMCOLL id=%s state=%s footprint_unresolved action=astar reason=%s elapsed=%d",
            tostring(bear:getAnimalID()), tostring(ai.state), tostring(reason),
            now - ai.unresolvedFootprintAt))
    end
    local routeActive = requested or ai.pursuitRoute == true
    BearMod.clearUnresolvedFootprint(ai)
    return routeActive
end

local function chargeStepSquare(bear, nx, ny, dirX, dirY)
    local z = math.floor(bear:getZ())
    -- A committed charge tests the lane object before asking navigation whether
    -- the destination footprint is usable.  The former order allowed BFS to
    -- find a detour around thin fences before the impact code ever saw them.
    local obstacle = BearMod.Navigation.blockingObjectBetween(
        bear:getX(), bear:getY(), nx, ny, z)
    local ai = BearMod.AI[bear:getAnimalID()]
    local now = BearMod.Clock.now()
    if not obstacle then
        local square = BearMod.Navigation.safeStepSquares(
            bear:getX(), bear:getY(), nx, ny, z)
        if square and not square:isWaterSquare() then
            BearMod.clearUnresolvedFootprint(ai)
            return square, BearMod.Movement.Result.MOVED
        end
        local side, sign, width = blockingObjectAcrossChargeLane(
            bear, nx, ny, dirX, dirY)
        if side then
            obstacle = side
            if DEBUG_AI_STATE then
                print(string.format(
                    "BMCOLL id=%s state=%s shoulder_hit side=%d width=%.2f obstacle=%s",
                    tostring(bear:getAnimalID()), tostring(ai and ai.state or "none"),
                    sign, width,
                    tostring(BearMod.Navigation.objectDescriptor(obstacle))))
            end
        end
        if not obstacle then
            local contact, contactPoint = blockingObjectAcrossFootprintContact(
                bear, nx, ny, dirX, dirY)
            if contact then
                obstacle = contact
                if DEBUG_AI_STATE then
                    print(string.format(
                        "BMCOLL id=%s state=%s footprint_contact point=%s obstacle=%s",
                        tostring(bear:getAnimalID()),
                        tostring(ai and ai.state or "none"),
                        tostring(contactPoint),
                        tostring(BearMod.Navigation.objectDescriptor(obstacle))))
                end
            end
        end
    end

    -- A failed footprint sample can be caused by an object beside the bear,
    -- not by something in the charge lane. In that case let the ordinary
    -- route/axis fallback steer around it instead of backing away forever.
    if not obstacle then
        BearMod.requestUnresolvedFootprintPursuit(ai, bear, ai and ai.target,
            now, "unresolved_charge_footprint")
        if DEBUG_AI_STATE and now >= (BearMod.CollisionDebugNextAt[bear:getAnimalID()] or 0) then
            print(string.format("BMCOLL id=%s state=%s footprint_blocked direct=none pos=%.3f,%.3f next=%.3f,%.3f",
                tostring(bear:getAnimalID()), tostring(ai and ai.state or "none"),
                bear:getX(), bear:getY(), nx, ny))
            BearMod.CollisionDebugNextAt[bear:getAnimalID()] = now + 500
        end
        return nil, BearMod.Movement.Result.NEED_DETOUR
    end

    BearMod.clearUnresolvedFootprint(ai)

    -- Do not restart recoil (or extend its cooldown) every frame against the
    -- same obstacle. While cooling down, locomotion is allowed to route around
    -- it and will only try another impact after blockedUntil expires.
    if ai and obstacle == ai.blockedObject and now < (ai.blockedUntil or 0) then
        if DEBUG_AI_STATE and now >= (BearMod.CollisionDebugNextAt[bear:getAnimalID()] or 0) then
            local descriptor = BearMod.Navigation.objectDescriptor(obstacle)
            print(string.format("BMCOLL id=%s state=%s cooldown obstacle=%s",
                tostring(bear:getAnimalID()), tostring(ai.state), tostring(descriptor)))
            BearMod.CollisionDebugNextAt[bear:getAnimalID()] = now + 500
        end
        return nil, BearMod.Movement.Result.NEED_DETOUR
    end

    local result = BearMod.damageChargeObstacle(obstacle)
    if DEBUG_AI_STATE then
        local descriptor = BearMod.Navigation.objectDescriptor(obstacle)
        print(string.format("BMCOLL id=%s state=%s obstacle=%s result=%s",
            tostring(bear:getAnimalID()), tostring(ai and ai.state or "none"),
            tostring(descriptor), tostring(result)))
    end
    if result == "destroyed" then
        damageAdjacentChargeObstacles(bear, nx, ny, dirX, dirY, obstacle)
        -- One impact produces one crash even when the body-width routine removes
        -- three connected fence pieces.
        playStructureBreakSound(bear)
        -- A successful breakthrough is not a failed collision. The grid square
        -- can remain stale for one update after Remove(), so falling through to
        -- beginCollisionRetreat here made the bear back up, flip direction and
        -- repeatedly reacquire its target at the newly opened gap.
        if ai then
            ai.collision = nil
            ai.blockedObject = nil
            ai.blockedUntil = nil
            ai.committedChargeUntil = math.max(ai.committedChargeUntil or 0,
                now + 700)
        end
        local square = BearMod.Navigation.safeStepSquares(
            bear:getX(), bear:getY(), nx, ny, z)
        if square and not square:isWaterSquare() then
            return square, BearMod.Movement.Result.BROKE_THROUGH
        end
        return nil, BearMod.Movement.Result.BROKE_THROUGH
    end
    if result == "protected" and ai and ai.target
            and BearMod.Pathing and BearMod.Pathing.requestPursuit then
        BearMod.Pathing.requestPursuit(ai, bear, ai.target, now,
            "protected_charge_collision")
    end
    beginCollisionRetreat(bear, dirX, dirY, obstacle, now)
    return nil, result == "protected" and BearMod.Movement.Result.NEED_DETOUR
        or BearMod.Movement.Result.STUCK
end

-- Advance along an already committed heading without asking native animal
-- pathfinding to own the skeleton. This is used by the authored running swipe,
-- its forward momentum, and the moving turn-around phase.
local function movementRuntimeSnapshot(bear)
    local state = {
        java = "?", action = "?", block = "?", nextX = "?", nextY = "?",
        vars = {},
    }
    pcall(function() state.java = tostring(bear:getCurrentStateName()) end)
    pcall(function() state.action = tostring(bear:getCurrentActionContextStateName()) end)
    -- Do not probe getBehavior():isBlockMovement()/getNextX()/getNextY here.
    -- Build 42 exposes these inconsistently for IsoAnimal, and Kahlua still
    -- raises a Break-On-Error popup for an absent Java method even inside pcall.
    -- The movement probe already records requested/current coordinates and the
    -- square-level obstruction query, which are the reliable diagnostics.
    state.block = "unavailable"
    state.nextX = "unavailable"
    state.nextY = "unavailable"
    local names = {
        "bPathfind", "animalRunning", "bearChase", "bearWalk", "bearHold",
        "bearRecovery", "bearAttackRun", "bearAttackStand", "bearAttackTurn",
        "bearRetreat",
    }
    for i = 1, #names do
        local name, value = names[i], "?"
        pcall(function() value = tostring(bear:getVariableString(name)) end)
        state.vars[#state.vars + 1] = name .. "=" .. value
    end
    return state
end

local function verifyPreviousMovementRequest(bear)
    if not DEBUG_MOVEMENT then return end
    local id = bear:getAnimalID()
    local probe = BearMod.MoveProbe[id]
    if not probe then return end
    local currentX, currentY = bear:getX(), bear:getY()
    local immediate = math.sqrt((probe.afterX - probe.beforeX) ^ 2
        + (probe.afterY - probe.beforeY) ^ 2)
    local retained = math.sqrt((currentX - probe.beforeX) ^ 2
        + (currentY - probe.beforeY) ^ 2)
    local requestedError = math.sqrt((currentX - probe.requestX) ^ 2
        + (currentY - probe.requestY) ^ 2)
    local failure
    if immediate < 0.0001 then
        failure = "setter_ignored"
    elseif retained < math.max(0.0001, probe.step * 0.25)
            and requestedError > probe.step * 0.5 then
        failure = "rolled_back"
    end
    local now = getTimestampMs()
    if failure and now >= (BearMod.MoveProbeLogAt[id] or 0) then
        BearMod.MoveProbeLogAt[id] = now + 500
        local runtime = movementRuntimeSnapshot(bear)
        print(string.format(
            "BMMOVEFAIL id=%s kind=%s context=%s before=%.3f,%.3f request=%.3f,%.3f immediate=%.3f,%.3f current=%.3f,%.3f immediateDelta=%.5f retainedDelta=%.5f requestError=%.5f step=%.5f java=%s action=%s block=%s next=%s,%s vars=%s",
            tostring(id), failure, tostring(probe.context),
            probe.beforeX, probe.beforeY, probe.requestX, probe.requestY,
            probe.afterX, probe.afterY, currentX, currentY,
            immediate, retained, requestedError, probe.step,
            runtime.java, runtime.action, runtime.block, runtime.nextX, runtime.nextY,
            table.concat(runtime.vars, ",")))

    end
end

function BearMod.tryWalkObstacleStrike(bear, nx, ny, dirX, dirY)
    local obstacle = BearMod.Navigation.blockingObjectBetween(
        bear:getX(), bear:getY(), nx, ny, math.floor(bear:getZ()))
    if not obstacle then
        obstacle = blockingObjectAcrossChargeLane(
            bear, nx, ny, dirX, dirY)
    end
    if not obstacle then
        obstacle = blockingObjectAcrossFootprintContact(
            bear, nx, ny, dirX, dirY)
    end
    if obstacle and BearMod.Obstacles.classifyObject(obstacle).breakable then
        return BearMod.beginWalkObstacleStrike(
            bear, obstacle, dirX, dirY, BearMod.Clock.now())
    end
    return false
end


local function glideDirection(bear, dirX, dirY, step, running)
    verifyPreviousMovementRequest(bear)
    step = step * BearMod.Health.moveFactor(bear, running == true)
    local length = math.sqrt(dirX * dirX + dirY * dirY)
    if length <= 0.0001 or step <= 0 then
        local result = BearMod.Movement.record(bear, "IDLE",
            BearMod.Movement.Result.STUCK, dirX, dirY, "invalid_step")
        return false, result
    end
    dirX, dirY = dirX / length, dirY / length
    local nx = bear:getX() + dirX * step
    local ny = bear:getY() + dirY * step
    nx, ny = BearMod.Navigation.storageXY(nx, ny)
    local square, moveResult
    if running then
        square, moveResult = chargeStepSquare(bear, nx, ny, dirX, dirY)
    else
        square = BearMod.Navigation.safeStepSquares(
            bear:getX(), bear:getY(), nx, ny, math.floor(bear:getZ()))
    end
    if not square or square:isWaterSquare() then
        if running ~= true then
            local striking = BearMod.tryWalkObstacleStrike(
                bear, nx, ny, dirX, dirY)
            moveResult = striking and BearMod.Movement.Result.DAMAGED_OBSTACLE
                or BearMod.Movement.Result.NEED_DETOUR
            if striking then
                BearMod.Movement.record(bear, "WALK", moveResult,
                    dirX, dirY, "breakable_obstacle_strike")
                -- The route has made useful progress even though translation
                -- pauses for the authored claw animation. Do not let callers
                -- count this frame as a path failure or discard the route.
                return true, moveResult
            end
        elseif moveResult == BearMod.Movement.Result.BROKE_THROUGH then
            BearMod.Movement.record(bear, "RUN", moveResult,
                dirX, dirY, "breakable_obstacle_removed")
            -- Removal can leave the grid-square cache stale for one update.
            -- Preserve the route and retry its same node on the next tick.
            return true, moveResult
        end
        if BearMod.Pathing.tryLocalEscape(bear, BearMod.AI[bear:getAnimalID()],
                BearMod.Clock.now(), dirX, dirY) then
            return true, BearMod.Movement.Result.MOVED
        end
        moveResult = moveResult or BearMod.Movement.Result.NEED_DETOUR
        BearMod.Movement.record(bear, running and "RUN" or "WALK",
            moveResult, dirX, dirY, square and "water" or "blocked_step")
        return false, moveResult
    end
    pcall(function() bear:setVariable("bPathfind", false) end)
    bear:getBehavior():setBlockMovement(true)
    pcall(function() bear:setForwardDirection(dirX, dirY) end)
    bear:setVariable("animalRunning", false)
    if running == true then setRunAnimFactor(bear, 1.0) end
    bear:setVariable("bearChase", running == true)
    bear:setVariable("bearWalk", running ~= true)
    -- Select the destination locomotion pose before releasing Retreat.
    clearRetreatAnim(bear)
    local ai = BearMod.AI[bear:getAnimalID()]
    if ai and ai.holdVisual then
        syncHoldAnim(bear, false)
        ai.holdVisual = false
    else
        bear:setVariable("bearHold", false)
    end
    setRecoveryAnim(bear, false)
    local beforeX, beforeY = bear:getX(), bear:getY()
    bear:setX(nx); bear:setY(ny)
    bear:setNextX(nx); bear:setNextY(ny)
    if bear:getSquare() ~= square then bear:setCurrent(square) end
    if DEBUG_MOVEMENT then
        BearMod.MoveProbe[bear:getAnimalID()] = {
            beforeX = beforeX, beforeY = beforeY,
            requestX = nx, requestY = ny,
            afterX = bear:getX(), afterY = bear:getY(),
            step = step, context = running == true and "run" or "walk",
            at = getTimestampMs(),
        }
    end
    moveResult = moveResult or BearMod.Movement.Result.MOVED
    BearMod.Movement.record(bear,
        running == true and "RUN" or "WALK",
        moveResult, dirX, dirY)
    return true, moveResult
end

function BearMod.GunResponse.move(bear, dx, dy, remaining)
    local step=math.min(BearMod.scaledMoveStep(RUN_STEP),remaining)
    local actual=step*BearMod.Health.moveFactor(bear,true)
    if actual<=0 or not BearMod.GunResponse.clear(bear,dx,dy,actual) then return false end
    return glideDirection(bear,dx,dy,step,true)
end

local function advanceAttackHeading(bear, dirX, dirY, step)
    step = step * BearMod.Health.moveFactor(bear, true)
    local length = math.sqrt(dirX * dirX + dirY * dirY)
    if length <= 0.0001 or step <= 0 then return false end
    dirX, dirY = dirX / length, dirY / length
    local nx = bear:getX() + dirX * step
    local ny = bear:getY() + dirY * step
    nx, ny = BearMod.Navigation.storageXY(nx, ny)
    local square, moveResult = chargeStepSquare(bear, nx, ny, dirX, dirY)
    if not square or square:isWaterSquare() then
        BearMod.Movement.record(bear, "RUN",
            moveResult or BearMod.Movement.Result.NEED_DETOUR,
            dirX, dirY, "attack_heading_blocked")
        return false, moveResult
    end
    pcall(function() bear:setForwardDirection(dirX, dirY) end)
    bear:setX(nx); bear:setY(ny)
    bear:setNextX(nx); bear:setNextY(ny)
    if bear:getSquare() ~= square then bear:setCurrent(square) end
    moveResult = moveResult or BearMod.Movement.Result.MOVED
    BearMod.Movement.record(bear, "RUN", moveResult, dirX, dirY)
    return true, moveResult
end

local function beginStrike(id, bear, player, now, attackType, huntAttack, shortTiming)
    local swipeTiming = attackType == "stand" and BearMod.CombatTiming.swipeSnapshot(
        BearMod.CombatTiming.swipeSide(BearMod.AI[id] and BearMod.AI[id].closePattern)) or nil
    if swipeTiming then
        swipeTiming.turnToken = tostring(id) .. ":" .. tostring(now)
    end
    setAIState(id, "ATTACK", player)
    local dx, dy = player:getX() - bear:getX(), player:getY() - bear:getY()
    local distance = math.sqrt(dx * dx + dy * dy)
    if distance > 0.0001 then dx, dy = dx / distance, dy / distance
    else dx, dy = 1, 0 end
    -- Commit the authoritative attack heading before broadcasting the attack
    -- selector.  Previously the packet was sent first, leaving MP clients to
    -- start the clip using the last locomotion direction.
    pcall(function()
        bear:setForwardDirection(dx, dy)
        if bear.setTargetAndCurrentDirection then
            bear:setTargetAndCurrentDirection(dx, dy)
        end
    end)
    -- Select the destination attack node before releasing locomotion. This is
    -- required for both attack GLBs to keep the custom skeleton continuously
    -- posed through the handoff.
    setAttackAnim(bear, attackType, dx, dy, nil, swipeTiming)
    clearRetreatAnim(bear)
    setRecoveryAnim(bear, false)
    BearMod.Navigation[id] = nil
    bear:setAttackedBy(nil)
    bear:setDebugStress(0)
    bear:setVariable("animalRunning", false)
    bear:setVariable("bearChase", false)
    bear:setVariable("bearWalk", false)
    bear:stopAllMovementNow()
    bear:getBehavior():setBlockMovement(true)
    bear:faceThisObject(player)
    local standing = attackType == "stand"
    if DEBUG_AI_STATE and shortTiming then
        print(string.format("BMMELEE id=%s phase=short_rush_start maxTravel=%.2f recoveryMs=%d heading=%.3f,%.3f",
            tostring(id), BearMod.CombatTiming.config.shortRush.maxTravel,
            shortTiming.recoveryMs, dx, dy))
    end
    if DEBUG_AI_STATE and instanceof(player, "IsoPlayer") then
        print(string.format("BMSTRIKE_BEGIN bear=%s player=%s serverMs=%s attack=%s bearPos=%.3f,%.3f playerPos=%.3f,%.3f heading=%.3f,%.3f windupMs=%d",
            tostring(id), tostring(player:getOnlineID()), tostring(getTimestampMs()),
            tostring(attackType), bear:getX(), bear:getY(), player:getX(), player:getY(),
            dx, dy, swipeTiming and swipeTiming.hitMs or WINDUP_MS))
    end
    BearMod.Attacks[id] = {
        target = player,
        swipeTiming = swipeTiming,
        startedAt = now,
        timing = shortTiming or BearMod.CombatTiming.snapshot(attackType),
        shortRush = shortTiming ~= nil,
        rushStartX = bear:getX(), rushStartY = bear:getY(),
        maxTravel = shortTiming and BearMod.CombatTiming.config.shortRush.maxTravel,
        hitAt = now + (swipeTiming and swipeTiming.hitMs or WINDUP_MS),
        -- Livestock run attacks need a swept contact window. At 60 FPS the
        -- bear travels roughly 2.6 tiles before the old fixed 650 ms hit
        -- frame, enough to pass through a cow and fail the frontal arc test.
        contactAt = now + (standing and STAND_WINDUP_MS or 183),
        clearAt = now + (swipeTiming and swipeTiming.totalMs or ANIM_MS),
        cooldownAt = now + COOLDOWN_MS,
        hit = false,
        attackType = attackType,
        huntAttack = huntAttack == true,
        dirX = dx,
        dirY = dy,
    }
    if swipeTiming and not BearMod.CombatTiming.canMeleeStagger(bear, now) then
        -- A tunable telegraph may outlast 1.5s. Let this protected restart
        -- reach its hit frame rather than permit another pre-hit stun loop.
        BearMod.CombatTiming.meleeStaggerUntil[bear] = math.max(
            BearMod.CombatTiming.meleeStaggerUntil[bear],
            BearMod.Attacks[id].hitAt + 100)
    end
    if not standing and not shortTiming then
        -- Preserve the incoming charge on the exact transition tick instead
        -- of showing one stationary attack frame before the next update.
        advanceAttackHeading(bear, dx, dy,
            BearMod.scaledMoveStep(ATTACK_STEP))
    end
end

if not isServer() then
    beginStrike = BearMod.ClientPerf.wrap("BearMod.Behaviour.beginStrike", beginStrike)
    setAttackAnim = BearMod.ClientPerf.wrap("BearMod.Behaviour.setAttackAnim", setAttackAnim)
end

-- [KentuckyExpress] Player hit ranges follow the rendered Bear37 model instead
-- of fixed tile constants. Factors are measured model reach (model units) x 1.5
-- (engine model-to-tile scale) x 1.2 margin, multiplied by the animal size:
--   standing swipe paw tip 0.626 -> 1.13   run-attack paws forward 0.53 -> 0.95
--   run-attack paws sideways 0.185 -> 0.33
-- The run-attack rear reach is the body's rear extent (0.47 -> 0.70, no margin)
-- because the bear travels through a stationary player before the hit frame.
-- Zombies and animals keep the original ranges.
BearMod.PlayerStrikeReach = BearMod.PlayerStrikeReach or {
    swipe = 1.13, swipeMax = 2.5,
    runForward = 0.95, runRear = 0.70, runLateral = 0.33,
    minSize = 0.45, maxSize = 2.80, fallbackSize = 2.35,
}
function BearMod.PlayerStrikeReach.size(bear)
    local reach = BearMod.PlayerStrikeReach
    local size = tonumber(bear:getAnimalSize()) or reach.fallbackSize
    return math.max(reach.minSize, math.min(reach.maxSize, size))
end

local function validStrikeTarget(bear, target)
    if not target or target == bear or target:isDead() or not target:getSquare() then
        return false, nil
    end
    -- Do not probe isPlayer()/isZombie() across character classes. IsoZombie
    -- does not expose isPlayer in B42 and Break-on-Error pauses even when the
    -- missing method is inside pcall. instanceof is safe for both classes.
    local targetIsZombie = instanceof(target, "IsoZombie")
    local targetIsAnimal = instanceof(target, "IsoAnimal")
        and target ~= bear
    local targetIsPlayer = instanceof(target, "IsoPlayer")
        and not instanceof(target, "IsoAnimal")
    if targetIsPlayer and BearMod.shouldIgnorePlayers() then return false, nil end
    if targetIsPlayer and BearMod.isPlayerHidden(target) then return false, nil end
    if not targetIsZombie and not targetIsPlayer and not targetIsAnimal then
        return false, nil, nil
    end
    if math.floor(target:getZ()) ~= math.floor(bear:getZ()) then return false, nil end
    return true, targetIsZombie, targetIsAnimal
end

local function targetInsideStrike(bear, target, attackType, dirX, dirY)
    local valid, targetIsZombie, targetIsAnimal = validStrikeTarget(bear, target)
    if not valid then return false, nil, "invalid_target" end
    local targetIsPlayer = not targetIsZombie and not targetIsAnimal
    local dx, dy = target:getX() - bear:getX(), target:getY() - bear:getY()
    local distance = math.sqrt(dx * dx + dy * dy)
    if distance <= 0 then return false, distance, "zero_distance" end

    if attackType ~= "stand" then
        -- Use the heading captured at attack start so the longer hit corridor
        -- cannot rotate toward a moving target. The symmetric longitudinal
        -- range also catches prey immediately before or after the bear passes.
        local headingX, headingY = dirX, dirY
        local headingLength = headingX and headingY
            and math.sqrt(headingX * headingX + headingY * headingY) or 0
        if headingLength <= 0 then
            local forward = bear:getForwardDirection()
            if not forward then return false, distance end
            headingX, headingY = forward:getX(), forward:getY()
            headingLength = math.sqrt(headingX * headingX + headingY * headingY)
        end
        if headingLength <= 0 then return false, distance end
        headingX, headingY = headingX / headingLength, headingY / headingLength
        local along = dx * headingX + dy * headingY
        local across = math.abs(dx * (-headingY) + dy * headingX)
        local inside
        if targetIsPlayer then
            local reach = BearMod.PlayerStrikeReach
            local size = reach.size(bear)
            inside = along <= reach.runForward * size
                and along >= -reach.runRear * size
                and across <= reach.runLateral * size
            if not inside then
                return false, distance, "outside_player_corridor"
            end
        else
            inside = math.abs(along) <= RUN_HIT_HALF_LENGTH
                and across <= RUN_HIT_HALF_WIDTH
        end
        if not inside then return false, distance, "outside_corridor" end
        local clear = hasClearAttackLine(bear, target)
        return clear, distance, clear and "inside_clear" or "line_blocked"
    end

    local swipeState = BearMod.Attacks[bear:getAnimalID()]
    if swipeState and swipeState.swipeTiming then
        local playerReach
        if targetIsPlayer then
            local reach = BearMod.PlayerStrikeReach
            playerReach = math.min(reach.swipeMax,
                reach.swipe * reach.size(bear))
        end
        local inside, reason = BearMod.CombatTiming.insideSwipe(
            swipeState.swipeTiming, dx, dy, swipeState.dirX, swipeState.dirY,
            playerReach, playerReach)
        if not inside then return false, distance, reason end
        local clear = hasClearAttackLine(bear, target)
        return clear, distance, clear and reason or "line_blocked"
    end
    if distance > HIT_DIST then return false, distance, "outside_distance" end
    local forward = bear:getForwardDirection()
    if not forward then return false, distance end
    local facingDot = forward:getX() * (dx / distance) + forward:getY() * (dy / distance)
    if facingDot < HIT_FACING_DOT then return false, distance, "outside_arc" end
    local clear = hasClearAttackLine(bear, target)
    return clear, distance, clear and "inside_clear" or "line_blocked"
end

-- Called once per considered player at resolution, never each movement tick.
function BearMod.logStrikeGeometry(bear, target, attackType, dirX, dirY, inside, distance, reason)
    if not DEBUG_AI_STATE or not instanceof(target, "IsoPlayer") then return end
    local swipe = BearMod.Attacks[bear:getAnimalID()]
    swipe = swipe and swipe.swipeTiming
    if attackType == "stand" and swipe then
        print(string.format("BMSWIPE_GEOM bear=%s side=%s forwardReach=%.2f lateralReach=%.2f arcRight=%.1f arcLeft=%.1f turn=%.1f eligible=%s reason=%s",
            tostring(bear:getAnimalID()), tostring(swipe.side), swipe.forwardReach, swipe.lateralReach,
            swipe.rightArcDegrees, swipe.leftArcDegrees, swipe.turnDegrees,
            tostring(inside), tostring(reason)))
    end
    local dx, dy = target:getX()-bear:getX(), target:getY()-bear:getY()
    local hx, hy = dirX or 0, dirY or 0
    local length = math.sqrt(hx*hx+hy*hy)
    if length > 0 then hx, hy = hx/length, hy/length end
    print(string.format("BMSTRIKE_GEOM bear=%s player=%s attack=%s serverMs=%s eligible=%s reason=%s bearPos=%.3f,%.3f,%.1f playerPos=%.3f,%.3f,%.1f distance=%.3f heading=%.3f,%.3f along=%.3f across=%.3f halfLength=%.3f halfWidth=%.3f",
        tostring(bear:getAnimalID()), tostring(target:getOnlineID()), tostring(attackType),
        tostring(getTimestampMs()), tostring(inside), tostring(reason),
        bear:getX(), bear:getY(), bear:getZ(), target:getX(), target:getY(), target:getZ(),
        distance or -1, hx, hy, dx*hx+dy*hy, math.abs(-dx*hy+dy*hx),
        RUN_HIT_HALF_LENGTH, RUN_HIT_HALF_WIDTH))
end

local function collectStrikeTargets(bear, primary, maximum, attackType, dirX, dirY)
    local result, extras, seen = {}, {}, {}
    local function consider(target, primaryTarget)
        if not target or seen[target] then return end
        seen[target] = true
        local inside, distance, reason = targetInsideStrike(
            bear, target, attackType, dirX, dirY
        )
        if not inside and primaryTarget then
            local valid, targetIsZombie = validStrikeTarget(bear, target)
            -- The committed primary zombie is sampled from the authoritative
            -- server transform, while the Bear37 body shown by a multiplayer
            -- client is interpolated.  Preserve walls/fences as blockers but
            -- allow a small close-swipe tolerance so a visually connected hit
            -- is not discarded only because facing/position differed by one
            -- network sample.  Secondary targets still use the normal arc.
            if valid and targetIsZombie and distance
                    and distance <= HIT_DIST + 0.60
                    and hasClearAttackLine(bear, target) then
                inside = true
            end
        end
        BearMod.logStrikeGeometry(bear, target, attackType, dirX, dirY, inside, distance, reason)
        if not inside then return end
        if primaryTarget then
            result[#result + 1] = target
        else
            extras[#extras + 1] = { target = target, distance = distance }
        end
    end

    -- Preserve the target that caused this attack as the first victim.
    consider(primary, true)

    local players = getOnlinePlayers and getOnlinePlayers()
    if players then
        for i = 0, players:size() - 1 do consider(players:get(i), false) end
    end
    -- getOnlinePlayers may be empty in single-player.
    local localPlayer = getSpecificPlayer and getSpecificPlayer(0)
    if localPlayer then consider(localPlayer, false) end

    local cell = getCell and getCell()
    local zombies = cell and cell:getZombieList()
    if zombies then
        for i = 0, zombies:size() - 1 do consider(zombies:get(i), false) end
    end

    table.sort(extras, function(a, b) return a.distance < b.distance end)
    for i = 1, #extras do
        if #result >= maximum then break end
        result[#result + 1] = extras[i].target
    end
    return result
end

local function applyStrikeDamage(bear, target, attackType)
    local _, targetIsZombie, targetIsAnimal = validStrikeTarget(bear, target)
    if targetIsAnimal then
        -- Hunting now uses the same authored strike/contact pipeline as combat.
        -- The prey dies only on a real hit frame that passed range, facing and
        -- line-of-sight checks in collectStrikeTargets.
        pcall(function() target:setHealth(0) end)
        return
    end
    if targetIsZombie then
        -- IsoZombie.hitConsequences requires a non-null HandWeapon in Build
        -- 42.20, so keep BearMod's authoritative zombie damage ledger.
        local zid = target:getOnlineID()
        -- Being struck is an unambiguous stimulus.  Do not wait for the next
        -- periodic sight scan: immediately make this zombie retaliate against
        -- the attacking bear and mirror that visual target to MP clients.
        BearMod.ZombieBearTarget[target] = bear
        BearMod.ZombieBearLastSeenAt[target] = BearMod.Clock.now()
        pcall(function()
            target:setTarget(bear)
            target:faceThisObject(bear)
            target:setTargetSeenTime(1.0)
        end)
        if isServer() then
            sendServerCommand("BearMod", "zombieAggro", {
                zombieId = zid,
                bearId = BearMod.clientAnimalId(bear),
                x = target:getX(), y = target:getY(), z = target:getZ(),
                bearX = bear:getX(), bearY = bear:getY(), bearZ = bear:getZ(),
            })
        end
        -- Multiplayer zombie IDs are valid signed integers (the server log
        -- commonly reports values such as -32662).  Requiring id > 0 disabled
        -- the ledger in multiplayer, allowing the client's native zombie sync
        -- to restore health after every hit.  Key all non-nil online IDs;
        -- object identity remains a safe fallback for unsynchronised zombies.
        local ledgerKey = zid ~= nil and ("online:" .. tostring(zid)) or target
        local health = target:getHealth()
        if ledgerKey then
            local tracked = BearMod.ZombieDamageLedger[ledgerKey]
            health = math.min(tracked or health, health)
            BearMod.ZombieDamageLedger[ledgerKey] = health - BEAR_ZOMBIE_DAMAGE
            health = BearMod.ZombieDamageLedger[ledgerKey]
        else
            health = health - BEAR_ZOMBIE_DAMAGE
        end
        if health <= 0 then
            if ledgerKey then BearMod.ZombieDamageLedger[ledgerKey] = nil end
            target:setHealth(0)
            target:Kill(bear)
        else
            target:setHealth(health)
            -- A zombie cannot visually bite while the bear's strike has it in
            -- hit-reaction/knockdown. Cancel any bite already queued in that
            -- window and let the normal close-range check retry after recovery.
            local hitNow = BearMod.Clock.now()
            local recoverMs = attackType == "stand" and 1100 or 2200
            BearMod.ZombieBearHitRecoverUntil[target] = hitNow + recoverMs
            BearMod.ZombieBearPendingHit[target] = nil
            BearMod.ZombieBearAnimUntil[target] = hitNow
            BearMod.ZombieBearAttackAt[target] = math.max(
                BearMod.ZombieBearAttackAt[target] or 0,
                hitNow + recoverMs)
            pcall(function()
                target:setAttackedBy(bear)
                target:setVariable("bearBite", false)
                if attackType == "stand" then
                    target:setPlayerAttackPosition("FRONT")
                    target:setHitReaction("HeadLeft")
                else
                    target:knockDown(false)
                    target:setPlayerAttackPosition("FRONT")
                end
            end)
        end
        if isServer() then
            sendServerCommand("BearMod", "zombieHit", {
                zombieId = zid,
                x = target:getX(), y = target:getY(), z = target:getZ(),
                reaction = attackType == "stand" and "HeadLeft" or "knockdown",
                lethal = health <= 0,
            })
        end
        return
    end

    local injuryType, injuryPart, _, armorDefense, clothingDamaged =
        applyBearPlayerInjury(target, attackType)
    local rawDamage, intended, armorReduction, before, after,
        consequenceOk, applied = BearMod.applyBearPlayerHealthDamage(
            target, bear, attackType, armorDefense)
    if applied then
        BearMod.AttackerMemory.markBearHitPlayer(bear, target)
    end
    -- Injury and direct damage must both be complete before serializing the
    -- body snapshot, including when only the injury operation succeeded.
    BearMod.syncBearPlayerDamage(target, clothingDamaged)
    if isServer() and consequenceOk then
        BearMod.syncPlayerHitReaction(target)
    end
    if DEBUG_HEALTH then
        local actual = before and after and (before - after) or -1
        local legacyBase = -1
        pcall(function() legacyBase = tonumber(bear:calcDamage()) or -1 end)
        print(string.format(
            "BMPLAYERHIT bear=%s attack=%s raw=%.2f intended=%.2f actual=%.2f hp=%.2f->%.2f injury=%s part=%s armor=%.1f reduction=%.3f clothingHole=%s legacyCalc=%.4f consequence=%s applied=%s",
            tostring(bear:getAnimalID()), tostring(attackType), rawDamage,
            intended,
            actual, before or -1, after or -1, tostring(injuryType),
            tostring(injuryPart), armorDefense or 0, armorReduction or 0,
            tostring(clothingDamaged), legacyBase, tostring(consequenceOk),
            tostring(applied)))
    end
end

function BearMod.beginShortRushTurn(id, bear, state, target, now)
    local dx, dy = target:getX()-bear:getX(), target:getY()-bear:getY()
    local length = math.sqrt(dx*dx+dy*dy)
    if length <= 0.0001 then return false end
    local sx, sy = state.dirX or 1, state.dirY or 0
    local startLength = math.sqrt(sx*sx+sy*sy)
    if startLength <= 0.0001 then return false end
    sx, sy = sx/startLength, sy/startLength
    dx, dy = dx/length, dy/length
    local angle = math.acos(math.max(-1,math.min(1,sx*dx+sy*dy)))
    if angle <= math.rad(BearMod.CombatTiming.config.shortRush.recoveryTurnThresholdDegrees) then return false end
    if sx*dy-sy*dx < 0 then angle = -angle end
    local ai = setAIState(id, "TURN_ARC", target, "short_rush_turn_recovery")
    ai.startedAt = now
    -- Same authored clip/speed as ordinary Turn: 39 frames / 24 / 1.015625.
    -- Turn replaces Hold recovery; it does not add another 700ms afterwards.
    ai.untilAt = now + TURN_ARC_MS
    ai.recoveryDurationMs = TURN_ARC_MS
    ai.turnStartDirX, ai.turnStartDirY = sx, sy
    ai.turnRadians = angle
    ai.shortRushTurn = true
    ai.huntAttack, ai.huntPreyDown, ai.holdVisual = false, false, false
    bear:stopAllMovementNow()
    bear:getBehavior():setBlockMovement(true)
    BearMod.setSpecialAnim(bear, "turn")
    if DEBUG_AI_STATE then
        print(string.format("BMMELEE id=%s phase=short_rush_recovery mode=turn durationMs=%d angle=%.1f",
            tostring(id), TURN_ARC_MS, math.deg(angle)))
    end
    return true
end

local function updateStrike(id, bear, state, now)
    local target = state.target
    if not target or (target:isDead() and not state.huntAttack) then
        finishAttackAnim(bear, "hold")
        local ai = BearMod.AI[id]
        if ai then ai.holdVisual = true end
        bear:getBehavior():setBlockMovement(false)
        BearMod.Attacks[id] = nil
        return false
    end
    if state.swipeTiming then
        if not state.swipeTiming.turnDecided
                and now-state.startedAt >= state.swipeTiming.telegraphMs then
            local distance = math.sqrt((target:getX()-bear:getX())^2
                + (target:getY()-bear:getY())^2)
            BearMod.CombatTiming.decideSwipeTurn(state.swipeTiming, distance)
            if DEBUG_AI_STATE then
                print(string.format("BMSWIPE_TURN id=%s side=%s distance=%.3f near=%.2f turn=%.1f",
                    tostring(id), tostring(state.swipeTiming.side), distance, state.swipeTiming.turnNearDistance,
                    state.swipeTiming.turnDegrees))
            end
            if isServer() then
                sendServerCommand("BearMod", "swipeTurn", {
                    id = BearMod.clientAnimalId(bear), token = state.swipeTiming.turnToken,
                    turnDegrees = state.swipeTiming.turnDegrees,
                })
            end
        end
        local phase, stage = BearMod.CombatTiming.swipePosition(state.swipeTiming, now-state.startedAt)
        bear:setVariable("BearModSwipePhase", phase)
        do
            local fx, fy = BearMod.CombatTiming.swipeHeading(
                state.swipeTiming, now-state.startedAt, state.dirX, state.dirY)
            bear:setForwardDirection(fx, fy)
            bear:setTargetAndCurrentDirection(fx, fy)
        end
        if state.swipeStage ~= stage then
            state.swipeStage = stage
            if DEBUG_AI_STATE then
                print("BMSWIPE id=" .. tostring(id) .. " stage=" .. stage
                    .. " side=" .. tostring(state.swipeTiming.side)
                    .. " turnDegrees=" .. tostring(state.swipeTiming.turnDegrees or 0)
                    .. " elapsedMs=" .. tostring(now-state.startedAt)
                    .. " sourcePhase=" .. tostring(phase)
                    .. " hitMs=" .. tostring(state.swipeTiming.hitMs)
                    .. " totalMs=" .. tostring(state.swipeTiming.totalMs))
            end
        end
    end
    if not state.cleared and state.attackType ~= "stand" then
        -- The run-attack is a committed pass, not a stationary swipe. Continue
        -- along the heading captured by beginStrike; never home toward a player
        -- who sidesteps after the animation begins.
        if state.shortRush then
            state.rushStep = math.max(0, state.maxTravel - math.sqrt(
                (bear:getX() - state.rushStartX)^2 + (bear:getY() - state.rushStartY)^2))
            if state.rushStep > 0.01 then
                advanceAttackHeading(bear, state.dirX or 0, state.dirY or 0,
                    math.min(state.rushStep, BearMod.scaledMoveStep(ATTACK_STEP)))
            end
        else
            advanceAttackHeading(bear, state.dirX or 0, state.dirY or 0,
                BearMod.scaledMoveStep(ATTACK_STEP))
        end
        local collisionAI = BearMod.AI[id]
        if collisionAI and collisionAI.collision then
            return false
        end
    end
    -- Do not keep rotating during the wind-up. Direction is committed when
    -- beginStrike starts, allowing a player to sidestep the swipe.
    local resolveHit = not state.hit and now >= state.hitAt
    if not resolveHit and not state.hit and state.huntAttack
            and state.attackType ~= "stand"
            and now >= (state.contactAt or state.hitAt) then
        -- Only animal hunting gets early spatial contact. Player/zombie run
        -- attacks retain their authored hit frame and sidestep window.
        resolveHit = targetInsideStrike(
            bear, target, state.attackType, state.dirX, state.dirY
        )
    end
    if resolveHit then
        state.hit = true
        local maximum = BearMod.StrikeMultiHit.limit(state.attackType)
        local targets = collectStrikeTargets(
            bear, target, maximum,
            state.attackType, state.dirX, state.dirY
        )
        state.struck = {}
        for i = 1, #targets do state.struck[targets[i]] = true end
        state.sweep = state.attackType ~= "stand" and maximum > 1
        state.nextSweepAt = now + BearMod.StrikeMultiHit.sweepIntervalMs
        if DEBUG_AI_STATE then
            local primaryId = "none"
            if target and instanceof(target, "IsoAnimal") then
                primaryId = target:getAnimalID()
            elseif target and (instanceof(target, "IsoZombie")
                    or instanceof(target, "IsoPlayer")) then
                primaryId = target:getOnlineID()
            end
            print(string.format(
                "BMSTRIKE id=%s phase=resolve attack=%s targets=%d primary=%s",
                tostring(id), tostring(state.attackType), #targets,
                tostring(primaryId)))
        end
        for i = 1, #targets do
            local beforeHealth
            pcall(function() beforeHealth = targets[i]:getHealth() end)
            applyStrikeDamage(bear, targets[i], state.attackType)
            if DEBUG_AI_STATE then
                local afterHealth, victimId = nil, "unknown"
                pcall(function() afterHealth = targets[i]:getHealth() end)
                if instanceof(targets[i], "IsoAnimal") then
                    victimId = targets[i]:getAnimalID()
                elseif instanceof(targets[i], "IsoZombie")
                        or instanceof(targets[i], "IsoPlayer") then
                    victimId = targets[i]:getOnlineID()
                end
                print(string.format(
                    "BMSTRIKE id=%s phase=damage victim=%s before=%s after=%s",
                    tostring(id),
                    tostring(victimId),
                    tostring(beforeHealth), tostring(afterHealth)))
            end
            if state.huntAttack and targets[i] == target then
                state.huntConnected = true
            end
        end
    end
    if state.sweep and not resolveHit and not state.cleared
            and now >= (state.nextSweepAt or 0) then
        -- [KentuckyExpress] Multi-hit charge: everything the bear runs through
        -- after the first hit frame is struck once as well.
        state.nextSweepAt = now + BearMod.StrikeMultiHit.sweepIntervalMs
        local swept = collectStrikeTargets(
            bear, target, BearMod.StrikeMultiHit.chargeMaxTargets,
            state.attackType, state.dirX, state.dirY
        )
        local added = 0
        for i = 1, #swept do
            if not state.struck[swept[i]] then
                state.struck[swept[i]] = true
                applyStrikeDamage(bear, swept[i], state.attackType)
                added = added + 1
            end
        end
        if DEBUG_AI_STATE and added > 0 then
            print(string.format("BMSTRIKE id=%s phase=sweep attack=%s added=%d",
                tostring(id), tostring(state.attackType), added))
        end
    end
    if not state.cleared and now >= state.clearAt then
        state.cleared = true
        BearMod.Attacks[id] = nil
        if state.attackType == "stand" and state.huntAttack
                and state.huntConnected then
            -- A close hunting swipe shares the normal standing attack, but its
            -- destination is the prey fall/eating sequence rather than combat
            -- disengagement.
            finishAttackAnim(bear, "idle")
            bear:getBehavior():setBlockMovement(true)
            local ai = setAIState(id, "HUNT", target, "prey_struck_close")
            ai.huntPhase = "FALL_WAIT"
            BearMod.Pathing.startFallApproach(ai, bear, now)
        elseif state.attackType == "stand" and state.huntAttack then
            -- The prey moved outside the real contact cone during wind-up.
            -- Finish the authored swipe, then resume hunting instead of feeding.
            finishAttackAnim(bear, "walk")
            bear:getBehavior():setBlockMovement(false)
            local ai = setAIState(id, "HUNT", target, "prey_swipe_missed")
            ai.huntPhase = "STALK"
        elseif state.swipeTiming then
            -- The return motion already supplied recovery; do not append Hold.
            BearMod.finishPhasedSwipe(id, bear, target)
        elseif state.shortRush and BearMod.beginShortRushTurn(id, bear, state, target, now) then
            -- The turn selector has already replaced Attack; no extra Hold.
        elseif state.attackType == "stand" or state.shortRush then
            -- Normal-difficulty melee: keep the existing recovery interval,
            -- but hold position instead of automatically walking backwards.
            -- Reuse the networked Hold destination before releasing the attack.
            finishAttackAnim(bear, "hold")
            bear:stopAllMovementNow()
            bear:getBehavior():setBlockMovement(true)
            local ai = setAIState(id, "RECOVERY", target,
                state.shortRush and "short_rush_recovery" or "swipe_recovery")
            ai.holdVisual = true
            ai.recoveryDurationMs = (state.timing
                or BearMod.CombatTiming.snapshot("stand")).recoveryMs
            ai.untilAt = now + ai.recoveryDurationMs
            if DEBUG_AI_STATE and state.shortRush then
                print("BMMELEE id=" .. tostring(id) .. " phase=short_rush_recovery mode=hold durationMs=" .. tostring(ai.recoveryDurationMs))
            end
        else
            -- Preserve forward momentum: destination Run is selected before
            -- the looping attack node is released, then decelerate it.
            finishAttackAnim(bear, "run")
            bear:getBehavior():setBlockMovement(false)
            local ai = setAIState(id, "FOLLOW_THROUGH", target)
            ai.startedAt = now
            ai.untilAt = now + FOLLOW_THROUGH_MS
            ai.dirX = state.dirX
            ai.dirY = state.dirY
            ai.huntAttack = state.huntAttack == true
            -- IsoAnimal:setHealth(0) and IsoAnimal:isDead() do not necessarily
            -- become consistent on the same tick. Preserve the authoritative
            -- contact result through follow-through and turning so another prey
            -- can never replace the animal that this pass actually killed.
            ai.huntPreyDown = state.huntAttack == true
                and state.huntConnected == true
        end
        return false
    end
    return true
end

-- Separate preparation from the authored Sneak locomotion loop. This bounded
-- approach uses the shared collision check, not attack movement/destruction.
function BearMod.updateShortRushApproach(id, bear, ai, target, distance, now)
    local cfg = BearMod.CombatTiming.config.shortRush
    if distance > cfg.abandonDistance or now >= ai.shortRushApproachUntil then
        local resumed = setAIState(id, "CLOSE_ATTACK", target, "short_rush_approach_expired")
        resumed.closePattern = "stand"
        return
    end
    if distance <= ATTACK_START_DIST and hasClearAttackLine(bear, target) then
        -- Only now create an attack record and its 650ms hit deadline.
        if DEBUG_AI_STATE then
            print("BMMELEE id=" .. tostring(id) .. " phase=short_rush_attack_range dist=" .. tostring(distance))
        end
        beginStrike(id, bear, target, now, "run", false, ai.shortRushTiming)
        return
    end
    local dx, dy = target:getX()-bear:getX(), target:getY()-bear:getY()
    -- No attack, damage or hit timer during this collision-safe Run approach.
    local moved = advanceAttackHeading(bear, dx, dy,
        BearMod.scaledMoveStep(RUN_STEP))
    if not moved then
        local current = BearMod.AI[id]
        if current and current.collision then return end
        local resumed = setAIState(id, "CLOSE_ATTACK", target, "short_rush_approach_blocked")
        resumed.closePattern = "stand"
        BearMod.Pathing.requestPursuit(resumed, bear, target, now, "short_rush_approach_blocked")
    else
        -- Keep full Run speed across the range boundary. Decide from the
        -- resulting position instead of braking to an asymptotic 2.8 tiles.
        local afterDx, afterDy = target:getX()-bear:getX(), target:getY()-bear:getY()
        local afterDistance = math.sqrt(afterDx*afterDx+afterDy*afterDy)
        if afterDistance <= ATTACK_START_DIST and hasClearAttackLine(bear, target) then
            if DEBUG_AI_STATE then
                print("BMMELEE id=" .. tostring(id) .. " phase=short_rush_attack_range dist=" .. tostring(afterDistance))
            end
            beginStrike(id, bear, target, now, "run", false, ai.shortRushTiming)
        end
    end
end

function BearMod.updateSneakApproach(id, bear, ai, target, distance, now)
    local cfg = BearMod.CombatTiming.config.shortRush
    bear:stopAllMovementNow()
    bear:getBehavior():setBlockMovement(true)
    if ai.shortRushApproachUntil then
        BearMod.updateShortRushApproach(id, bear, ai, target, distance, now)
        return
    end
    local function cancel(reason)
        local resumed = setAIState(id, "CLOSE_ATTACK", target, reason)
        resumed.closePattern = "stand"
        if DEBUG_AI_STATE then
            print("BMMELEE id=" .. tostring(id) .. " phase=sneak_cancel reason=" .. reason)
        end
    end
    if distance > cfg.abandonDistance then cancel("sneak_target_far"); return end
    local preparing = now < (ai.untilAt or 0)
    local moveFactor = cfg.walkSpeedFactor
    if preparing then
        local duration = math.max(1, (ai.shortRushTiming or {}).telegraphMs or 1600)
        local progress = 1 - ((ai.untilAt or now)-now)/duration
        -- First lower the body; follow the stepping part of the transition
        -- with collision-safe translation. Clip root displacement stays zero.
        if progress < cfg.transitionMoveStart then return end
        moveFactor = cfg.transitionMoveFactor
    else
        if not ai.sneakWalkStartedAt then
            -- Anchor to the authoritative end of preparation, not the frame
            -- that happened to run this update (important on a slow server).
            ai.sneakWalkStartedAt = ai.untilAt or now
        end
        local elapsed = now - ai.sneakWalkStartedAt
        if distance <= cfg.rushDistance or elapsed >= cfg.approachMaxMs then
            if not hasClearAttackLine(bear, target) then
                cancel("sneak_attack_blocked")
                BearMod.Pathing.requestPursuit(BearMod.AI[id], bear, target, now, "sneak_attack_blocked")
                return
            end
            if DEBUG_AI_STATE then
                print("BMMELEE id=" .. tostring(id) .. " phase=sneak_commit dist="
                    .. tostring(distance) .. " elapsed=" .. tostring(elapsed))
            end
            ai.shortRushApproachUntil = now + cfg.runApproachMaxMs
            -- Run is the destination before Sneak is released. Keep the
            -- telegraph-owned pattern data until the actual attack begins.
            BearMod.finishAttackAnim(bear, "run")
            ai.holdVisual = false
            if DEBUG_AI_STATE then
                print("BMMELEE id=" .. tostring(id) .. " phase=short_rush_approach dist=" .. tostring(distance))
            end
            BearMod.updateShortRushApproach(id, bear, ai, target, distance, now)
            return
        end
        if not bear:getVariableBoolean("BearModSneakWalking") then
            BearMod.setAttackAnim(bear, "sneak_walk")
            if DEBUG_AI_STATE then
                print("BMMELEE id=" .. tostring(id) .. " phase=sneak_walk dist=" .. tostring(distance))
            end
        end
    end
    local step = math.min(math.max(0, distance - cfg.stopDistance),
        BearMod.scaledMoveStep(WALK_STEP) * moveFactor
            * BearMod.Health.moveFactor(bear, false))
    if step <= 0.0001 then
        bear:setVariable("BearModSneakWalkSpeed", 0)
        return
    end
    local dx, dy = (target:getX()-bear:getX())/distance, (target:getY()-bear:getY())/distance
    local nx, ny = BearMod.Navigation.storageXY(bear:getX()+dx*step, bear:getY()+dy*step)
    local square = BearMod.Navigation.safeStepSquares(bear:getX(), bear:getY(), nx, ny, math.floor(bear:getZ()))
    if not square or square:isWaterSquare() then
        cancel("sneak_approach_blocked")
        BearMod.Pathing.requestPursuit(BearMod.AI[id], bear, target, now, "sneak_approach_blocked")
        return
    end
    bear:setVariable("BearModSneakWalkSpeed", cfg.walkSpeedFactor * BearMod.Health.moveFactor(bear, false))
    bear:setForwardDirection(dx, dy)
    bear:setX(nx); bear:setY(ny); bear:setNextX(nx); bear:setNextY(ny)
    if bear:getSquare() ~= square then bear:setCurrent(square) end
    BearMod.Movement.record(bear, "WALK", BearMod.Movement.Result.MOVED, dx, dy, "sneak_approach")
end

local function glideAway(bear, target, distance)
    if not target or not distance or distance <= 0 then return false end
    pcall(function() bear:setVariable("bPathfind", false) end)
    local dx, dy = bear:getX() - target:getX(), bear:getY() - target:getY()
    local walkStep = BearMod.scaledMoveStep(WALK_STEP)
    local nx = bear:getX() + dx / distance * walkStep
    local ny = bear:getY() + dy / distance * walkStep
    nx, ny = BearMod.Navigation.storageXY(nx, ny)
    local z = math.floor(bear:getZ())
    local square = BearMod.Navigation.safeStepSquares(
        bear:getX(), bear:getY(), nx, ny, z)
    if not square or square:isWaterSquare() then
        -- DISENGAGE is a short backward, eyes-on-target movement. Smashing an
        -- unseen obstacle behind the bear is unnatural, so try one body-safe
        -- lateral step on either side before returning control to combat.
        local awayX, awayY = dx / distance, dy / distance
        local sideX, sideY = -awayY, awayX
        square = nil
        for _, sign in ipairs({ 1, -1 }) do
            local tx = bear:getX() + sideX * walkStep * sign
            local ty = bear:getY() + sideY * walkStep * sign
            tx, ty = BearMod.Navigation.storageXY(tx, ty)
            local candidate = BearMod.Navigation.safeStepSquares(
                bear:getX(), bear:getY(), tx, ty, z)
            if candidate and not candidate:isWaterSquare() then
                square, nx, ny = candidate, tx, ty
                break
            end
        end
        if not square then
            BearMod.Movement.record(bear, "WALK",
                BearMod.Movement.Result.NEED_DETOUR,
                awayX, awayY, "disengage_blocked")
            return false
        end
    end

    bear:getBehavior():setBlockMovement(true)
    bear:stopAllMovementNow()
    bear:faceThisObject(target)
    bear:setVariable("animalRunning", false)
    local ai = BearMod.AI[bear:getAnimalID()]
    if ai and not ai.retreatVisual then
        syncRetreatAnim(bear, true)
        ai.retreatVisual = true
    else
        bear:setVariable("bearRetreat", true)
    end
    bear:setVariable("bearChase", false)
    bear:setVariable("bearWalk", false)
    if ai and ai.holdVisual then
        syncHoldAnim(bear, false)
        ai.holdVisual = false
    else
        bear:setVariable("bearHold", false)
    end
    setRecoveryAnim(bear, false)
    local moveDx, moveDy = nx - bear:getX(), ny - bear:getY()
    bear:setX(nx); bear:setY(ny)
    bear:setNextX(nx); bear:setNextY(ny)
    if bear:getSquare() ~= square then bear:setCurrent(square) end
    BearMod.Movement.record(bear, "WALK", BearMod.Movement.Result.MOVED,
        moveDx, moveDy, "disengage")
    return true
end

local function nearestPlayer(animal)
    local players = getOnlinePlayers and getOnlinePlayers()
    local best, bestDist
    if players then
        for i = 0, players:size() - 1 do
            local player = players:get(i)
            if player and not player:isDead() then
                local dx, dy = animal:getX() - player:getX(), animal:getY() - player:getY()
                local dist = math.sqrt(dx * dx + dy * dy)
                if not bestDist or dist < bestDist then best, bestDist = player, dist end
            end
        end
    end
    -- In single-player, getOnlinePlayers can be empty even though player 0 is
    -- present in the local server simulation.
    if not best then
        local player = getSpecificPlayer and getSpecificPlayer(0)
        if player and not player:isDead() then
            local dx, dy = animal:getX() - player:getX(), animal:getY() - player:getY()
            best, bestDist = player, math.sqrt(dx * dx + dy * dy)
        end
    end
    return best, bestDist
end

local function callBoolean(object, methodName)
    if not object then return false end
    local ok, value = pcall(function() return object[methodName](object) end)
    return ok and value == true
end

local function effectiveSightDistance(bear, player)
    local distance = SIGHT_FRONT_DIST
    local moving = callBoolean(player, "isMoving")
    local running = callBoolean(player, "isRunning") or callBoolean(player, "isSprinting")
    local sneaking = callBoolean(player, "isSneaking")
    -- isInTrees2 requires engine-side arguments in Build 42. Calling it as a
    -- zero-argument predicate raises a Java exception (and Break on Error
    -- stops even though Lua pcall catches it). isInTrees is the supported
    -- zero-argument character predicate here.
    local hidden = callBoolean(player, "isInTrees")
    if running then
        distance = distance * SIGHT_RUNNING_FACTOR
    elseif not moving then
        distance = distance * SIGHT_STATIONARY_FACTOR
    end
    if sneaking then distance = distance * SIGHT_SNEAK_FACTOR end
    if hidden then distance = distance * SIGHT_HIDDEN_FACTOR end
    if callBoolean(player, "isInARoom") and not callBoolean(bear, "isInARoom") then
        distance = distance * SIGHT_INDOOR_FACTOR
    end
    return math.max(SIGHT_CLOSE_DIST, distance)
end

-- A fleeing player is not one fixed threat value.  Sample actual separation
-- over time so aiming/backing away can be distinguished from turning around
-- and sprinting.  The modifier is deliberately smaller than direct-threat
-- priority: entering 4.5 tiles still overrides every bait decision.
BearMod.Sensing = BearMod.Sensing or {}
function BearMod.Sensing.playerEscapeModifier(bear, ai, player, distance, now)
    if not bear or not ai or not player or not distance then
        return 0, "unknown"
    end
    local sample = ai.playerEscapeSample
    local sourceId
    pcall(function() sourceId = player:getOnlineID() end)
    if sourceId == nil then pcall(function() sourceId = player:getID() end) end
    sourceId = tostring(sourceId or player)
    local moving = callBoolean(player, "isMoving")
    local running = callBoolean(player, "isRunning")
        or callBoolean(player, "isSprinting")
    local facingDot = 0
    pcall(function()
        local forward = player:getForwardDirection()
        local toBearX, toBearY = bear:getX() - player:getX(),
            bear:getY() - player:getY()
        local length = math.sqrt(toBearX * toBearX + toBearY * toBearY)
        if forward and length > 0.0001 then
            facingDot = (forward:getX() * toBearX
                + forward:getY() * toBearY) / length
        end
    end)
    local facingBear = facingDot >= 0.25
    local backTurned = facingDot <= -0.25
    local playerX, playerY = player:getX(), player:getY()
    if not sample or sample.sourceId ~= sourceId then
        sample = {
            sourceId = sourceId,
            windowPlayerX = playerX, windowPlayerY = playerY,
            windowAt = now,
            lastPlayerX = playerX, lastPlayerY = playerY,
            lastAt = now,
            modifier = 0, phase = "sample", phaseUntil = 0,
            movingSeen = moving, runningSeen = running,
            facingSeen = facingBear, backTurnedSeen = backTurned,
        }
        ai.playerEscapeSample = sample
        return 0, sample.phase
    end

    local lastElapsed = math.max(1, now - (sample.lastAt or now))
    local awayX, awayY = playerX - bear:getX(), playerY - bear:getY()
    local awayLength = math.sqrt(awayX * awayX + awayY * awayY)
    if awayLength > 0.0001 then
        awayX, awayY = awayX / awayLength, awayY / awayLength
    else
        awayX, awayY = 0, 0
    end
    local playerDx = playerX - (tonumber(sample.lastPlayerX) or playerX)
    local playerDy = playerY - (tonumber(sample.lastPlayerY) or playerY)
    -- Project only the player's own world displacement onto the direction
    -- away from the bear. Relative separation is unsuitable here because a
    -- faster charging bear can reduce the gap while the player is genuinely
    -- backing away, which previously misclassified retreat as "closing".
    local lastDelta = playerDx * awayX + playerDy * awayY
    local instantaneousSpeed = lastDelta / lastElapsed
    local observedAway = lastDelta >= 0.04
    local observedCloser = lastDelta <= -0.04
    local fastAway = observedAway and instantaneousSpeed >= 0.0025
    sample.movingSeen = sample.movingSeen or moving
        or observedAway or observedCloser
    sample.runningSeen = sample.runningSeen or running or fastAway
    sample.facingSeen = sample.facingSeen or facingBear
    sample.backTurnedSeen = sample.backTurnedSeen or backTurned
    sample.lastPlayerX, sample.lastPlayerY = playerX, playerY
    sample.lastAt = now

    -- Preserve decisive observations briefly instead of overwriting a sprint
    -- with neutral whenever one 150 ms slice happens to contain little motion.
    if observedAway and backTurned and (running or fastAway) then
        sample.modifier = 55
        sample.phase = "sprint_back_turned"
        sample.phaseUntil = now + 1000
    elseif observedAway and facingBear and not running then
        sample.modifier = -20
        sample.phase = "backing_away_facing"
        sample.phaseUntil = now + 750
    end

    local elapsed = now - (sample.windowAt or now)
    if elapsed >= BearMod.Bait.ESCAPE_SAMPLE_MS then
        local windowDx = playerX
            - (tonumber(sample.windowPlayerX) or playerX)
        local windowDy = playerY
            - (tonumber(sample.windowPlayerY) or playerY)
        local delta = windowDx * awayX + windowDy * awayY
        local movingAway = delta >= 0.20
        local movingCloser = delta <= -0.20
        if movingAway and sample.backTurnedSeen
                and sample.runningSeen then
            sample.modifier = 55
            sample.phase = "sprint_back_turned"
            sample.phaseUntil = now + 1000
        elseif movingAway and sample.runningSeen then
            sample.modifier = 28
            sample.phase = "sprint_away"
            sample.phaseUntil = now + 1000
        elseif movingAway and sample.facingSeen then
            sample.modifier = -20
            sample.phase = "backing_away_facing"
            sample.phaseUntil = now + 750
        elseif movingAway and sample.backTurnedSeen then
            sample.modifier = 12
            sample.phase = "walk_back_turned"
            sample.phaseUntil = now + 750
        elseif movingCloser then
            sample.modifier = 8
            sample.phase = "closing"
            sample.phaseUntil = now + 500
        elseif now >= (sample.phaseUntil or 0) then
            sample.modifier, sample.phase = 0, "neutral"
        end
        sample.windowPlayerX, sample.windowPlayerY = playerX, playerY
        sample.windowAt = now
        sample.movingSeen, sample.runningSeen = moving, running
        sample.facingSeen, sample.backTurnedSeen = facingBear, backTurned
    elseif now >= (sample.phaseUntil or 0) then
        sample.modifier, sample.phase = 0, "sample"
    end
    sample.lastDelta = lastDelta
    sample.lastSpeed = instantaneousSpeed
    sample.running = running
    sample.facingDot = facingDot
    return tonumber(sample.modifier) or 0,
        tostring(sample.phase or "sample")
end

BearMod.Sensing = BearMod.Sensing or {}
BearMod.Sensing.MemoryMs = BearMod.Sensing.MemoryMs or {
    player = LAST_SEEN_SEARCH_MS,
    zombie = 6000,
    animal = 5000,
}
BearMod.Sensing.PREY_SCAN_MS = 750
BearMod.Sensing.THREAT_SCAN_MS = 250
BearMod.Sensing.LOSS_GRACE_MS = 600
BearMod.Sensing.RecentWorldSounds = BearMod.Sensing.RecentWorldSounds or {}
BearMod.Sensing.WorldSoundSequence = BearMod.Sensing.WorldSoundSequence or 0
BearMod.Sensing.SOUND_MERGE_MS = BearMod.Sensing.SOUND_MERGE_MS or 750
BearMod.Sensing.SOUND_MERGE_DISTANCE = BearMod.Sensing.SOUND_MERGE_DISTANCE or 2.5
BearMod.Sensing.SOUND_MEMORY_BUCKET = BearMod.Sensing.SOUND_MEMORY_BUCKET or 3
BearMod.Sensing.SoundDiagnostic = BearMod.Sensing.SoundDiagnostic or {
    lastWeaponAt = 0,
    lastWeaponX = nil,
    lastWeaponY = nil,
    lastWeaponZ = nil,
    nextMissingLogAt = {},
}
BearMod.Sensing.WeaponShots = BearMod.Sensing.WeaponShots or {}
BearMod.Sensing.WeaponShotSequence =
    BearMod.Sensing.WeaponShotSequence or 0

-- Phase 1 custom firearm authority (single-player only). Build 42's physical
-- animal collision remains unchanged, but its firearm damage is cancelled.
-- A visually aligned BearMod ray is the sole source of gun damage to bears.
BearMod.Ballistics = BearMod.Ballistics or {}
BearMod.Ballistics.pending = BearMod.Ballistics.pending or {}
BearMod.Ballistics.NATIVE_GRACE_MS =
    BearMod.Ballistics.NATIVE_GRACE_MS or 110
BearMod.Ballistics.ZONE_DAMAGE_MULTIPLIERS = {
    head = 2.0,
    torso = 1.0,
    rump = 0.8,
}

-- Read the same skill and per-weapon values used by vanilla firearms. This
-- deliberately does not maintain a BearMod accuracy stat or a weapon list, so
-- modded guns inherit their own firearm values.
function BearMod.Ballistics.aimingLevel(player)
    local aimingLevel = 0
    pcall(function()
        aimingLevel = tonumber(player:getPerkLevel(Perks.Aiming)) or 0
    end)
    return math.max(0, math.min(10, aimingLevel))
end

function BearMod.Ballistics.vanillaAimingChance(player, weapon)
    local aimingLevel = BearMod.Ballistics.aimingLevel(player)
    local baseChance, perkModifier = 0, 0
    pcall(function()
        baseChance = tonumber(weapon:getHitChance()) or 0
    end)
    pcall(function()
        perkModifier = tonumber(
            weapon:getAimingPerkHitChanceModifier()) or 0
    end)
    local chance = baseChance + aimingLevel * perkModifier
    return math.max(0, math.min(100, chance)), aimingLevel,
        baseChance, perkModifier
end

-- MaxRange remains the hard ballistic limit.  AimingPerkRangeModifier is
-- included for modded firearms that use it even though most current vanilla
-- guns define it as zero.
function BearMod.Ballistics.effectiveMaxRange(player, weapon)
    local maxRange, perkModifier = 10, 0
    local aimingLevel = BearMod.Ballistics.aimingLevel(player)
    pcall(function()
        maxRange = tonumber(weapon:getMaxRange()) or maxRange
    end)
    pcall(function()
        perkModifier = tonumber(
            weapon:getAimingPerkRangeModifier()) or perkModifier
    end)
    maxRange = maxRange + aimingLevel * perkModifier
    return math.max(1, math.min(50, maxRange)), perkModifier
end

-- Vanilla firearm critical chance is weapon-driven and improved by Aiming.
-- Its usefulness falls with distance and reaches zero at MaxRange.  BearMod
-- rolls this once per trigger pull; a shotgun therefore cannot crit once per
-- pellet and multiply its damage repeatedly.
function BearMod.Ballistics.vanillaCriticalProfile(
        player, weapon, distance, maxRange)
    local aimingLevel = BearMod.Ballistics.aimingLevel(player)
    local baseChance, perkModifier, damageMultiplier = 0, 0, 1
    pcall(function()
        baseChance = tonumber(weapon:getCriticalChance()) or baseChance
    end)
    pcall(function()
        perkModifier = tonumber(
            weapon:getAimingPerkCritModifier()) or perkModifier
    end)
    pcall(function()
        damageMultiplier = tonumber(
            weapon:getCriticalDamageMultiplier()) or damageMultiplier
    end)
    baseChance = math.max(0, baseChance)
    perkModifier = math.max(0, perkModifier)
    damageMultiplier = math.max(1, damageMultiplier)
    local fullChance = math.max(0, math.min(100,
        baseChance + aimingLevel * perkModifier))
    local distanceRatio = math.max(0, math.min(1,
        (tonumber(distance) or 0) / math.max(0.001, maxRange)))
    -- Permanent bear-only balance: retain weapon/Aiming/range calculation,
    -- then use one fifth of its critical probability. Damage multiplier and
    -- hit-location damage remain unchanged. Other targets never use this ray.
    local effectiveChance = fullChance * (1 - distanceRatio) * 0.2
    return effectiveChance, fullChance, baseChance, perkModifier,
        damageMultiplier, distanceRatio
end

function BearMod.Ballistics.accuracyRoll()
    local roll = 0
    local ok = pcall(function() roll = ZombRand(10000) / 100 end)
    if not ok then roll = math.random() * 100 end
    return roll
end

-- Shotguns use their script-defined projectile count, so modded multi-pellet
-- firearms inherit this path without a BearMod weapon-name allowlist.  Keep a
-- defensive ceiling because malformed mod data must not create an expensive
-- number of ray tests from one trigger pull.
function BearMod.Ballistics.projectileCount(weapon)
    local count = 1
    pcall(function()
        count = tonumber(weapon:getProjectileCount()) or count
    end)
    return math.max(1, math.min(32, math.floor(count)))
end

-- A twelve-degree fan gives a nine-pellet shotgun useful width without
-- changing the ray used by rifles and pistols.  The pattern is deterministic:
-- aiming skill is already represented by the vanilla per-pellet chance below,
-- and a stable pattern makes hit-zone diagnostics reproducible.
function BearMod.Ballistics.projectileDirections(dx, dy, count)
    if count <= 1 then return { { dx = dx, dy = dy } } end
    local result = {}
    local halfSpread = 0.104719755 -- six degrees in radians
    for i = 1, count do
        local fraction = (i - 1) / (count - 1)
        local angle = -halfSpread + halfSpread * 2 * fraction
        local c, s = math.cos(angle), math.sin(angle)
        result[#result + 1] = {
            dx = dx * c - dy * s,
            dy = dx * s + dy * c,
        }
    end
    return result
end

function BearMod.Ballistics.zoneCountsText(counts)
    return string.format("head:%d,torso:%d,rump:%d",
        counts.head or 0, counts.torso or 0, counts.rump or 0)
end

function BearMod.Ballistics.rayCircle(
        ox, oy, dx, dy, maxRange, cx, cy, radius)
    local rx, ry = cx - ox, cy - oy
    local along = rx * dx + ry * dy
    if along < 0 or along > maxRange then return nil end
    local perpendicularSq = rx * rx + ry * ry - along * along
    local radiusSq = radius * radius
    if perpendicularSq > radiusSq then return nil end
    return math.max(0, along - math.sqrt(math.max(0,
        radiusSq - perpendicularSq)))
end

function BearMod.Ballistics.clearLine(player, bear, origin)
    if not player or not bear then return false end
    local px, py, pz = player:getX(), player:getY(), player:getZ()
    if origin then px, py, pz = origin.x, origin.y, origin.z end
    pz = math.floor(pz)
    local bz = math.floor(bear:getZ())
    if pz ~= bz then return false end
    if origin and origin.mpValidated and (not LosUtil or not LosUtil.lineClearCollide) then return false end
    if LosUtil and LosUtil.lineClearCollide then
        local checked, blocked = false, false
        local ok, result = pcall(function()
            return LosUtil.lineClearCollide(
                math.floor(bear:getX()), math.floor(bear:getY()), bz,
                math.floor(px), math.floor(py), pz,
                false)
        end)
        if ok then checked, blocked = true, result == true end
        if origin and origin.mpValidated and not checked then return false end
        if checked and blocked then return false end
    end
    return true
end

function BearMod.Ballistics.bearIntersection(
        player, bear, dx, dy, maxRange, origin)
    if not bear or not bear.getAnimalID or not bear:getSquare()
            or bear:isDead()
            or not BearMod.Ballistics.clearLine(player, bear, origin) then
        return nil
    end

    local fx, fy = 1, 0
    pcall(function()
        local forward = bear:getForwardDirection()
        if forward then fx, fy = forward:getX(), forward:getY() end
    end)
    local forwardLength = math.sqrt(fx * fx + fy * fy)
    if forwardLength <= 0.0001 then fx, fy = 1, 0
    else fx, fy = fx / forwardLength, fy / forwardLength end

    local animalType = "bearmale"
    pcall(function() animalType = tostring(bear:getAnimalType()) end)
    local sizeScale = animalType == "bearcub" and 0.67 or 1.0
    local zones = {
        { name = "rump", offset = -0.78, radius = 0.62 },
        { name = "torso", offset =  0.02, radius = 0.74 },
        -- Keep front-body coverage, but do not let the old wide shoulder
        -- circle steal diagonal head shots.  Shoulder damage is torso damage.
        { name = "torso", offset =  0.78, radius = 0.48 },
        -- The visible head sits farther forward than the original circle.
        -- Keeping this clear of the shoulder overlap also prevents diagonal
        -- neck shots from being classified as head hits.
        { name = "head", offset =  1.55, radius = 0.55 },
    }
    local best, bestZone
    for i = 1, #zones do
        local zone = zones[i]
        local offset = zone.offset * sizeScale
        local cx = bear:getX() + fx * offset
        local cy = bear:getY() + fy * offset
        local hitAt = BearMod.Ballistics.rayCircle(
            origin and origin.x or player:getX(),
            origin and origin.y or player:getY(), dx, dy, maxRange,
            cx, cy, zone.radius * sizeScale)
        if hitAt and (not best or hitAt < best) then
            best, bestZone = hitAt, zone.name
        end
    end
    return best, bestZone
end

function BearMod.Ballistics.queueShot(player, weapon, shot)
    -- MP accepts the firing client direction only through the server gateway.
    if isClient() or not player or not weapon or not shot then
        return
    end
    if not BearMod.Health.isFirearm(weapon) then return end
    -- Fletcher flying arrows hit through their own flight, not this ray.
    if BearMod.Health.isFletcherFlight(weapon) then
        if BearMod.isDebug("HEALTH") then
            print("BMBALLISTIC phase=fletcher_ray_skipped key="
                .. tostring(shot.key))
        end
        return
    end
    if isServer() and shot.mpValidated ~= true then return end

    local dx, dy = 0, 0
    local directionOk = pcall(function()
        if isServer() then dx, dy = shot.dx, shot.dy; return end
        local forward = player:getForwardDirection()
        if forward then dx, dy = forward:getX(), forward:getY() end
    end)
    local directionLength = math.sqrt(dx * dx + dy * dy)
    if not directionOk or directionLength <= 0.0001 then return end
    dx, dy = dx / directionLength, dy / directionLength

    local maxRange, aimingRangeModifier =
        BearMod.Ballistics.effectiveMaxRange(player, weapon)

    local projectileCount = BearMod.Ballistics.projectileCount(weapon)
    local directions = BearMod.Ballistics.projectileDirections(
        dx, dy, projectileCount)
    local bestBear, bestAt, bestHits
    for _, bear in pairs(BearMod.Bears) do
        local hits, firstAt = {}, nil
        for i = 1, #directions do
            local direction = directions[i]
            local hitAt, hitZone = BearMod.Ballistics.bearIntersection(
                player, bear, direction.dx, direction.dy, maxRange, shot)
            if hitAt then
                hits[#hits + 1] = {
                    at = hitAt,
                    zone = hitZone or "torso",
                    pellet = i,
                }
                if not firstAt or hitAt < firstAt then firstAt = hitAt end
            end
        end
        if firstAt and (not bestAt or firstAt < bestAt) then
            bestBear, bestAt, bestHits = bear, firstAt, hits
        end
    end
    if not bestBear then
        if DEBUG_HEALTH then
            print(string.format(
                "BMBALLISTIC phase=ray_miss key=%s projectiles=%d geometric=0",
                tostring(shot.key), projectileCount))
        end
        return
    end

    local aimChance, aimingLevel, baseHitChance, aimingPerkModifier =
        BearMod.Ballistics.vanillaAimingChance(player, weapon)
    local acceptedHits, rollTotal = {}, 0
    local zoneCounts = { head = 0, torso = 0, rump = 0 }
    local zoneMultiplierTotal, acceptedAt = 0, nil
    for i = 1, #bestHits do
        local hit = bestHits[i]
        local roll = BearMod.Ballistics.accuracyRoll()
        rollTotal = rollTotal + roll
        if roll < aimChance then
            acceptedHits[#acceptedHits + 1] = hit
            zoneCounts[hit.zone] = (zoneCounts[hit.zone] or 0) + 1
            zoneMultiplierTotal = zoneMultiplierTotal
                + (BearMod.Ballistics.ZONE_DAMAGE_MULTIPLIERS[hit.zone]
                    or 1.0)
            if not acceptedAt or hit.at < acceptedAt then
                acceptedAt = hit.at
            end
        end
    end
    local aimRoll = rollTotal / math.max(1, #bestHits)
    if #acceptedHits == 0 then
        if DEBUG_HEALTH then
            print(string.format(
                "BMBALLISTIC phase=aim_miss key=%s id=%s projectiles=%d geometric=%d accepted=0 aiming=%d chance=%.2f avgRoll=%.2f base=%.2f perkMod=%.2f",
                tostring(shot.key), tostring(bestBear:getAnimalID()),
                projectileCount, #bestHits, aimingLevel, aimChance, aimRoll,
                baseHitChance, aimingPerkModifier))
        end
        return
    end

    local minDamage, maxDamage = 0, 0
    pcall(function()
        minDamage = tonumber(weapon:getMinDamage()) or 0
        maxDamage = tonumber(weapon:getMaxDamage()) or minDamage
    end)
    local baseEventDamage = math.max(0.025,
        (minDamage + maxDamage) * 0.5)
    -- The weapon script's MinDamage/MaxDamage describes the whole shell. Each
    -- accepted pellet contributes only its fraction of that shell, while its
    -- own body-zone multiplier is retained. Damage is still submitted once.
    local zoneMultiplier = zoneMultiplierTotal / projectileCount
    local eventDamage = baseEventDamage * zoneMultiplier
    local centerDx = bestBear:getX() - shot.x
    local centerDy = bestBear:getY() - shot.y
    local targetDistance = math.sqrt(centerDx * centerDx + centerDy * centerDy)
    local critChance, fullCritChance, baseCritChance, critPerkModifier,
        critMultiplier, distanceRatio =
        BearMod.Ballistics.vanillaCriticalProfile(
            player, weapon, targetDistance, maxRange)
    local critRoll = BearMod.Ballistics.accuracyRoll()
    local critical = critRoll < critChance
    if critical then eventDamage = eventDamage * critMultiplier end
    local bestZone = "mixed"
    if zoneCounts.head == #acceptedHits then bestZone = "head"
    elseif zoneCounts.torso == #acceptedHits then bestZone = "torso"
    elseif zoneCounts.rump == #acceptedHits then bestZone = "rump" end
    local id = bestBear:getAnimalID()
    BearMod.Ballistics.pending[#BearMod.Ballistics.pending + 1] = {
        dueAt = shot.at + BearMod.Ballistics.NATIVE_GRACE_MS,
        shot = shot,
        player = player,
        weapon = weapon,
        bear = bestBear,
        bearId = id,
        rayDistance = acceptedAt or bestAt,
        targetDistance = targetDistance,
        maxRange = maxRange,
        aimingRangeModifier = aimingRangeModifier,
        zone = bestZone or "unknown",
        zoneMultiplier = zoneMultiplier,
        projectileCount = projectileCount,
        geometricPelletHits = #bestHits,
        acceptedPelletHits = #acceptedHits,
        zoneCounts = BearMod.Ballistics.zoneCountsText(zoneCounts),
        aimingLevel = aimingLevel,
        aimingChance = aimChance,
        aimingRoll = aimRoll,
        critical = critical,
        criticalChance = critChance,
        fullCriticalChance = fullCritChance,
        baseCriticalChance = baseCritChance,
        criticalPerkModifier = critPerkModifier,
        criticalRoll = critRoll,
        criticalMultiplier = critMultiplier,
        distanceRatio = distanceRatio,
        baseEventDamage = baseEventDamage,
        eventDamage = eventDamage,
    }
    if DEBUG_HEALTH then
        print(string.format(
            "BMBALLISTIC phase=candidate key=%s id=%s zone=%s zones=%s projectiles=%d geometric=%d accepted=%d damageFactor=%.3f ray=%.3f distance=%.3f range=%.3f rangePerk=%.3f aiming=%d chance=%.2f avgRoll=%.2f crit=%s critChance=%.2f critFull=%.2f critRoll=%.2f critMult=%.2f distanceRatio=%.3f baseEvent=%.4f event=%.4f",
            tostring(shot.key), tostring(id), tostring(bestZone),
            BearMod.Ballistics.zoneCountsText(zoneCounts), projectileCount,
            #bestHits, #acceptedHits, zoneMultiplier, acceptedAt or bestAt,
            targetDistance, maxRange, aimingRangeModifier, aimingLevel,
            aimChance, aimRoll, tostring(critical), critChance,
            fullCritChance, critRoll, critMultiplier, distanceRatio,
            baseEventDamage, eventDamage))
    end
end

function BearMod.Ballistics.update(now)
    if isClient() then return end
    local pending = BearMod.Ballistics.pending
    for i = #pending, 1, -1 do
        local entry = pending[i]
        if now >= (entry.dueAt or 0) then
            table.remove(pending, i)
            local shot = entry.shot
            local bear = entry.bear
            local valid = bear and BearMod.Bears[entry.bearId] == bear
                and bear:getSquare() and not bear:isDead()
            if valid then
                if DEBUG_HEALTH then
                    print(string.format(
                        "BMBALLISTIC phase=custom_hit key=%s id=%s zone=%s zones=%s projectiles=%d geometric=%d accepted=%d damageFactor=%.3f ray=%.3f distance=%.3f range=%.3f aiming=%d chance=%.2f avgRoll=%.2f crit=%s critChance=%.2f critRoll=%.2f critMult=%.2f distanceRatio=%.3f baseEvent=%.4f event=%.4f",
                        tostring(shot and shot.key), tostring(entry.bearId),
                        tostring(entry.zone), tostring(entry.zoneCounts or ""),
                        entry.projectileCount or 1,
                        entry.geometricPelletHits or 1,
                        entry.acceptedPelletHits or 1,
                        entry.zoneMultiplier or 1, entry.rayDistance or -1,
                        entry.targetDistance or -1, entry.maxRange or -1,
                        entry.aimingLevel or -1,
                        entry.aimingChance or -1, entry.aimingRoll or -1,
                        tostring(entry.critical == true),
                        entry.criticalChance or 0,
                        entry.criticalRoll or -1,
                        entry.criticalMultiplier or 1,
                        entry.distanceRatio or -1,
                        entry.baseEventDamage or 0, entry.eventDamage or 0))
                end
                onWeaponHitCharacter(entry.player, bear, entry.weapon,
                    entry.eventDamage, true, shot and shot.key)
            elseif DEBUG_HEALTH then
                print(string.format(
                    "BMBALLISTIC phase=discarded key=%s id=%s zone=%s reason=invalid_bear",
                    tostring(shot and shot.key), tostring(entry.bearId),
                    tostring(entry.zone)))
            end
        end
    end
end

function BearMod.Sensing.diagnosticLoudSound(radius, volume)
    local cfg = BearMod.NOISE_AVERSION or {}
    return (tonumber(radius) or 0) >= (tonumber(cfg.loudRadius) or 50)
        or (tonumber(volume) or 0) >= (tonumber(cfg.loudVolume) or 50)
end

-- Records one real firearm discharge without creating an extra sound. The
-- record drives sound diagnostics and the single-player custom bear ray.
function BearMod.Sensing.onWeaponSoundDiagnostic(player, weapon)
    if not player or not weapon then return end
    local ranged = false
    local ok = pcall(function() ranged = weapon:isRanged() end)
    if not ok or not ranged then return end

    local radius, volume, weaponType = 0, 0, "unknown"
    pcall(function()
        radius = tonumber(weapon:getSoundRadius()) or 0
        volume = tonumber(weapon:getSoundVolume()) or 0
        weaponType = weapon:getFullType() or weapon:getType() or "unknown"
    end)
    local outside = true
    pcall(function() outside = player:isOutside() end)
    if not outside then radius = radius * 0.5 end
    local invisible = false
    pcall(function() invisible = player:isInvisible() end)

    local diag = BearMod.Sensing.SoundDiagnostic
    local firedAt = BearMod.Clock.now()
    diag.lastWeaponAt = firedAt
    diag.lastWeaponX, diag.lastWeaponY, diag.lastWeaponZ =
        player:getX(), player:getY(), player:getZ()
    BearMod.Sensing.WeaponShotSequence =
        BearMod.Sensing.WeaponShotSequence + 1
    local shots = BearMod.Sensing.WeaponShots
    local shot = {
        key = "weapon:" .. tostring(BearMod.Sensing.WeaponShotSequence),
        at = firedAt,
        x = player:getX(), y = player:getY(), z = player:getZ(),
        player = player,
        sourceKey = BearMod.Sensing.soundSourceKey(player,
            player:getX(), player:getY(), player:getZ()),
        hits = {},
    }
    shots[#shots + 1] = shot
    while #shots > 24 do table.remove(shots, 1) end
    BearMod.Ballistics.queueShot(player, weapon, shot)
    if BearMod.isDebug("SOUND") then
        print(string.format(
            "BMNOISE phase=weapon_fired weapon=%s radius=%.3f volume=%.3f outside=%s invisible=%s pos=%.3f,%.3f,%.3f",
            tostring(weaponType), radius, volume, tostring(outside),
            tostring(invisible),
            player:getX(), player:getY(), player:getZ()))
    end

    if invisible then
        if BearMod.isDebug("SOUND") then
            print("BMNOISE phase=weapon_suppressed reason=player_invisible")
        end
        return
    end
end

function BearMod.Sensing.soundSourceKey(source, x, y, z)
    -- OnWorldSound sources also include televisions, appliances and ordinary
    -- IsoObjects. Build 42's debugger breaks at a missing Java method even
    -- when Lua pcall would catch it, so never probe ID methods generically.
    if source and instanceof(source, "IsoAnimal") then
        local animalId = source:getAnimalID()
        if tonumber(animalId) and tonumber(animalId) >= 0 then
            return "animal:" .. tostring(animalId)
        end
    elseif source and instanceof(source, "IsoPlayer") then
        local onlineId = source:getOnlineID()
        if tonumber(onlineId) and tonumber(onlineId) >= 0 then
            return "online:" .. tostring(onlineId)
        end
    elseif source and instanceof(source, "IsoZombie") then
        return "moving:zombie"
    elseif source and instanceof(source, "IsoObject") then
        local square = source:getSquare()
        if square then
            return string.format("fixed:%s:%d:%d:%d",
                tostring(debugTargetName(source) or "object"),
                square:getX(), square:getY(), square:getZ())
        end
    end
    return tostring(debugTargetName(source) or "world")
end

function BearMod.Sensing.soundMemoryKey(sourceKey, x, y, z)
    if type(sourceKey) == "string"
            and string.sub(sourceKey, 1, 6) == "fixed:" then
        return sourceKey
    end
    local bucket = BearMod.Sensing.SOUND_MEMORY_BUCKET
    return string.format("%s:%d:%d:%d", tostring(sourceKey or "world"),
        math.floor((tonumber(x) or 0) / bucket),
        math.floor((tonumber(y) or 0) / bucket),
        math.floor(tonumber(z) or 0))
end

function BearMod.Sensing.soundBuildingAt(x, y, z)
    local cell = getCell and getCell()
    if not cell then return nil end
    local square = cell:getGridSquare(math.floor(tonumber(x) or 0),
        math.floor(tonumber(y) or 0), math.floor(tonumber(z) or 0))
    return square and square:getBuilding() or nil
end

BearMod.Noise = BearMod.Noise or {}

function BearMod.Noise.category(sourceKey, fixedSource)
    if fixedSource then return "FIXED" end
    sourceKey = string.lower(tostring(sourceKey or "world"))
    if string.sub(sourceKey, 1, 7) == "online:" then
        return "PLAYER_LOUD"
    end
    if string.sub(sourceKey, 1, 7) == "animal:" then
        return "ANIMAL_LOUD"
    end
    if string.find(sourceKey, "zombie", 1, true) then
        return "ZOMBIE_LOUD"
    end
    return "WORLD_LOUD"
end

function BearMod.Noise.adaptationFor(bear, category, writeBack)
    if not bear or not category or category == "FIXED" then return 0 end
    local data = bear:getModData()
    local memories = data.BearModNoiseAdaptation
    if type(memories) ~= "table" then
        memories = {}
        if writeBack then data.BearModNoiseAdaptation = memories end
    end
    local entry = memories[category]
    if type(entry) ~= "table" then return 0 end
    local nowHour = BearMod.Health.worldAgeHours()
    local elapsed = math.max(0, nowHour - (tonumber(entry.atHour) or nowHour))
    local cfg = BearMod.NOISE_AVERSION or {}
    local value = math.max(0, (tonumber(entry.value) or 0)
        - elapsed * (tonumber(cfg.adaptationDecayPerGameHour) or 0.08))
    if writeBack then
        entry.value = value
        entry.atHour = nowHour
    end
    return value
end

function BearMod.Noise.recordExposure(bear, category)
    if not bear or not category or category == "FIXED" then return 0 end
    local data = bear:getModData()
    if type(data.BearModNoiseAdaptation) ~= "table" then
        data.BearModNoiseAdaptation = {}
    end
    local memories = data.BearModNoiseAdaptation
    local value = BearMod.Noise.adaptationFor(bear, category, true)
    local cfg = BearMod.NOISE_AVERSION or {}
    value = math.min(tonumber(cfg.adaptationMax) or 1,
        value + (tonumber(cfg.adaptationPerExposure) or 0.25))
    memories[category] = {
        value = value,
        atHour = BearMod.Health.worldAgeHours(),
    }
    return value
end

function BearMod.Noise.decorateHeardSound(bear, sound, sourceKey, fixedSource)
    local cfg = BearMod.NOISE_AVERSION or {}
    local category = BearMod.Noise.category(sourceKey, fixedSource)
    local loud = not fixedSource
        and ((tonumber(sound.radius) or 0) >= (tonumber(cfg.loudRadius) or 50)
            or (tonumber(sound.volume) or 0) >= (tonumber(cfg.loudVolume) or 50))
    local adaptation = loud
        and BearMod.Noise.adaptationFor(bear, category, false) or 0
    sound.sourceKey = sourceKey
    sound.noiseCategory = category
    sound.aversive = loud
    sound.adaptation = adaptation
    sound.adaptationPenalty = adaptation * 30
    sound.worldSoundKey = sound.key
    sound.key = BearMod.SoundInterest.candidateKey(
        BearMod.AI[bear:getAnimalID()], sound, BearMod.Clock.now())
    BearMod.Noise.matchWeaponShot(sound, sourceKey)
    return sound
end

function BearMod.Noise.consumeHeardSound(ai, sound, now)
    if not ai or not sound then return false end
    now = tonumber(now) or BearMod.Clock.now()
    local eventKey = sound.worldSoundKey or sound.key
    if not eventKey then return false end
    ai.consumedAversiveSoundKeys = ai.consumedAversiveSoundKeys or {}
    local consumed = ai.consumedAversiveSoundKeys
    local count, oldestKey, oldestExpiry = 0, nil, math.huge
    for key, expiry in pairs(consumed) do
        if now >= (tonumber(expiry) or 0) then
            consumed[key] = nil
        else
            count = count + 1
            if expiry < oldestExpiry then
                oldestKey, oldestExpiry = key, expiry
            end
        end
    end
    if count >= 32 and oldestKey then consumed[oldestKey] = nil end
    consumed[eventKey] = now
        + (BearMod.RECENT_WORLD_SOUND_MS or 12000)
    return true
end

function BearMod.Noise.isHeardSoundConsumed(ai, eventKey, now)
    local consumed = ai and ai.consumedAversiveSoundKeys
    local expiresAt = consumed and consumed[eventKey]
    if not expiresAt then return false end
    if now >= expiresAt then
        consumed[eventKey] = nil
        return false
    end
    return true
end

-- OnWorldSound and OnWeaponSwingHitPoint are separate callbacks whose order is
-- not guaranteed. Correlate their plain-Lua snapshots by source, time and
-- position so one firearm discharge has one stable decision key.
function BearMod.Noise.matchWeaponShot(sound, sourceKey)
    if not sound or not sourceKey then return nil end
    local shots = BearMod.Sensing.WeaponShots or {}
    local observedAt = tonumber(sound.observedAt) or BearMod.Clock.now()
    for i = #shots, 1, -1 do
        local shot = shots[i]
        local age = observedAt - (tonumber(shot.at) or 0)
        if age > 3000 then
            table.remove(shots, i)
        elseif math.abs(age) <= 600
                and (not shot.sourceKey or shot.sourceKey == sourceKey)
                and math.floor(tonumber(shot.z) or -99)
                    == math.floor(tonumber(sound.z) or -98) then
            local dx = (tonumber(sound.x) or 0) - (tonumber(shot.x) or 0)
            local dy = (tonumber(sound.y) or 0) - (tonumber(shot.y) or 0)
            if dx * dx + dy * dy <= 9 then
                sound.weaponShot = shot
                sound.weaponShotKey = shot.key
                sound.weaponShotAt = shot.at
                sound.key = shot.key
                return shot
            end
        end
    end
    return nil
end

function BearMod.Noise.weaponShotHit(bear, ai, sound)
    if not bear or not sound or not sound.weaponShotKey then return false end
    local id = bear:getAnimalID()
    local shot = sound.weaponShot
    if shot and shot.hits and shot.hits[id] then return true end
    if not ai then return false end
    local hitAt = tonumber(ai.lastGunHitAt)
    local shotAt = tonumber(sound.weaponShotAt)
    if not hitAt or not shotAt or math.abs(hitAt - shotAt) > 750 then
        return false
    end
    return not shot or not shot.player or not ai.lastGunHitBy
        or shot.player == ai.lastGunHitBy
end

function BearMod.Noise.markWeaponHit(bear, wielder, now)
    if not bear then return end
    now = tonumber(now) or BearMod.Clock.now()
    local id = bear:getAnimalID()
    local ai = BearMod.AI[id]
    if ai then
        ai.lastGunHitAt = now
        ai.lastGunHitBy = wielder
    end
    local matchedKey
    local shots = BearMod.Sensing.WeaponShots or {}
    for i = #shots, 1, -1 do
        local shot = shots[i]
        local age = now - (tonumber(shot.at) or 0)
        if age > 1000 then break end
        if age >= -100 and (not wielder or shot.player == wielder) then
            shot.hits = shot.hits or {}
            shot.hits[id] = true
            matchedKey = shot.key
            break
        end
    end
    if ai and ai.pendingWeaponFlee
            and (not matchedKey
                or ai.pendingWeaponFlee.key == matchedKey
                or now - (ai.pendingWeaponFlee.shotAt or now) <= 750) then
        local pendingKey = ai.pendingWeaponFlee.key
        ai.pendingWeaponFlee = nil
        ai.lastAversiveSoundKey = matchedKey or pendingKey
        if BearMod.isDebug("SOUND") then
            print(string.format(
                "BMNOISE id=%s phase=weapon_hit_cancel key=%s",
                tostring(id), tostring(matchedKey or pendingKey)))
        end
    end
    if ai and ai.pendingFleeRoute
            and ai.pendingFleeRoute.weaponShotKey
            and (not matchedKey
                or ai.pendingFleeRoute.key == matchedKey
                or now - (ai.pendingFleeRoute.shotAt or now) <= 750) then
        local pendingKey = ai.pendingFleeRoute.key
        ai.pendingFleeRoute = nil
        ai.lastAversiveSoundKey = matchedKey or pendingKey
        if BearMod.isDebug("SOUND") then
            print(string.format(
                "BMNOISE id=%s phase=weapon_hit_route_cancel key=%s",
                tostring(id), tostring(matchedKey or pendingKey)))
        end
    end
end

-- Build 42 fires OnWorldSound(x, y, z, radius, volume, source) at creation
-- time. Keeping plain Lua values here avoids retaining Java WorldSound
-- objects after the manager recycles them.
function BearMod.Sensing.onWorldSound(x, y, z, radius, volume, source)
    x, y, z = tonumber(x), tonumber(y), tonumber(z)
    radius, volume = tonumber(radius), tonumber(volume)
    if not x or not y or not z or not radius or not volume then return end

    local sourceIsBear = false
    if source and instanceof(source, "IsoAnimal") then
        local idOk, sourceId = pcall(function() return source:getAnimalID() end)
        sourceIsBear = idOk and BearMod.Bears[sourceId] == source
    end
    if sourceIsBear then return end
    if BearMod.isPlayerHidden(source) then return end

    local now = BearMod.Clock.now()
    local sourceType = debugTargetName(source)
    local sourceKey = BearMod.Sensing.soundSourceKey(source, x, y, z)
    if BearMod.isDebug("SOUND")
            and BearMod.Sensing.diagnosticLoudSound(radius, volume) then
        print(string.format(
            "BMNOISE phase=world_event source=%s sourceKey=%s radius=%.3f volume=%.3f pos=%.3f,%.3f,%.3f",
            tostring(sourceType or "other"), tostring(sourceKey), radius,
            volume, x, y, z))
    end
    local recent = BearMod.Sensing.RecentWorldSounds
    -- Footsteps and other sustained sounds can fire every engine update. Fold
    -- a short moving burst into one stimulus instead of forcing goal churn.
    BearMod.Sensing.WorldSoundSequence = BearMod.Sensing.WorldSoundSequence + 1
    for i = #recent, 1, -1 do
        local previous = recent[i]
        if previous.sourceKey == sourceKey
                and now - (previous.observedAt or 0)
                    <= BearMod.Sensing.SOUND_MERGE_MS then
            local dx, dy = x - previous.x, y - previous.y
            if dx * dx + dy * dy
                    <= BearMod.Sensing.SOUND_MERGE_DISTANCE
                        * BearMod.Sensing.SOUND_MERGE_DISTANCE then
                previous.x, previous.y, previous.z = x, y, z
                previous.source = source
                previous.radius = math.max(previous.radius or 0, radius)
                previous.volume = math.max(previous.volume or 0, volume)
                previous.observedAt = now
                previous.sampleSerial = BearMod.Sensing.WorldSoundSequence
                previous.expiresAt = now + BearMod.RECENT_WORLD_SOUND_MS
                previous.memoryKey = BearMod.Sensing.soundMemoryKey(
                    sourceKey, x, y, z)
                return
            end
        end
    end

    recent[#recent + 1] = {
        x = x, y = y, z = z,
        source = source,
        radius = radius, volume = volume,
        sourceType = sourceType,
        sourceKey = sourceKey,
        observedAt = now,
        sampleSerial = BearMod.Sensing.WorldSoundSequence,
        expiresAt = now + BearMod.RECENT_WORLD_SOUND_MS,
        key = "event:" .. tostring(BearMod.Sensing.WorldSoundSequence),
        memoryKey = BearMod.Sensing.soundMemoryKey(sourceKey, x, y, z),
    }
    while #recent > BearMod.RECENT_WORLD_SOUND_MAX do
        table.remove(recent, 1)
    end
end

function BearMod.Sensing.preyDistance(bear)
    local hunger = ensureBearNeeds(bear)
    return hunger >= HUNGER_DESPERATE and 36
        or hunger >= HUNGER_ACTIVE and 24 or 12
end

-- Shared visual gate for players, zombies and prey. Target-specific functions
-- choose range and priority, but none may bypass facing, engine visibility or
-- the explicit wall/door/window line test.
function BearMod.Sensing.canDetect(bear, target, targetType, distance, maxDistance)
    if not bear or not target or not target:getSquare() then return false end
    if BearMod.isPlayerHidden(target) then return false end
    local dead = false
    pcall(function() dead = target:isDead() end)
    if dead or math.floor(bear:getZ()) ~= math.floor(target:getZ()) then return false end
    if not distance then
        local dx, dy = target:getX() - bear:getX(), target:getY() - bear:getY()
        distance = math.sqrt(dx * dx + dy * dy)
    end
    if distance > (maxDistance or SIGHT_FRONT_DIST) then return false end
    if distance > SIGHT_CLOSE_DIST then
        local dx, dy = target:getX() - bear:getX(), target:getY() - bear:getY()
        local forward = bear:getForwardDirection()
        local fx = forward and forward:getX() or 0
        local fy = forward and forward:getY() or 0
        local length = math.sqrt(dx * dx + dy * dy)
        if length <= 0.0001 or (fx * dx + fy * dy) / length < SIGHT_FOV_DOT then
            return false
        end
    end
    local engineVisible = false
    local ok, value = pcall(function() return bear:CanSee(target) end)
    if ok then engineVisible = value == true end
    return engineVisible and BearMod.Obstacles.hasClearSightLine(bear, target)
end

local function playerInsideBearView(bear, player, distance)
    local sightDistance = effectiveSightDistance(bear, player)
    sightDistance = BearMod.AttackerMemory.sightDistance(
        bear, player, sightDistance)
    return BearMod.Sensing.canDetect(bear, player, "player", distance,
        sightDistance)
end

local function nearestVisiblePlayer(bear)
    if BearMod.shouldIgnorePlayers() then return nil, nil end
    -- Select by the same broad priority used by the goal layer. This lets a
    -- genuinely visible remembered attacker compete with a slightly closer
    -- stranger without allowing memory to bypass visibility.
    local best, bestDistance, bestScore
    local function consider(candidate)
        if not candidate or candidate:isDead() then return end
        local dx = candidate:getX() - bear:getX()
        local dy = candidate:getY() - bear:getY()
        local candidateDistance = math.sqrt(dx * dx + dy * dy)
        if not playerInsideBearView(bear, candidate, candidateDistance) then
            return
        end
        local memoryBonus = BearMod.AttackerMemory.goalBonus(bear, candidate)
        local directBonus = candidateDistance
                <= BearMod.Goals.DIRECT_THREAT_RADIUS and 60 or 0
        local score = memoryBonus + directBonus - candidateDistance * 4
        if not bestScore or score > bestScore then
            best, bestDistance, bestScore =
                candidate, candidateDistance, score
        end
    end

    local nearest = nearestPlayer(bear)
    consider(nearest)
    -- The nearest player can be hidden while another player is visible.
    local players = getOnlinePlayers and getOnlinePlayers()
    if players then
        for i = 0, players:size() - 1 do
            consider(players:get(i))
        end
    end
    return best, bestDistance
end

function BearMod.Noise.resolvedSuppressed(bear, ai, key, fixed, failed,
        sourceKey, sound, now)
    -- Preserve the existing fixed-machine refresh order, including out of range.
    local suppressed, result = BearMod.Navigation.isStimulusResolved(ai, key, now, fixed)
    if not suppressed or fixed or failed then return suppressed end
    if math.floor(sound.z or -99) ~= math.floor(bear:getZ()) then return true end
    local radius = math.max(0, tonumber(sound.radius) or 0)
    local heardRadius = radius * HEARING_RADIUS_FACTOR
    if radius < HEARING_LOUD_RADIUS and (tonumber(sound.volume) or 0) < 50 then
        heardRadius = math.min(HEARING_NORMAL_CAP, heardRadius)
    end
    local distance = math.sqrt((sound.x - bear:getX()) ^ 2 + (sound.y - bear:getY()) ^ 2)
    if heardRadius <= 0 or distance > heardRadius then return true end
    return not BearMod.SoundInterest.allow(ai, result, key, sourceKey, sound, distance, now)
end

function BearMod.Noise.stopQuietLook(bear, ai)
    if ai.soundLookActive and bear then
        syncHoldAnim(bear, false)
        ai.holdVisual = false
        bear:getBehavior():setBlockMovement(false)
    end
    ai.soundLookActive, ai.soundLookUntil, ai.soundLookRequest = nil, nil, nil
end

function BearMod.Noise.updateQuietLook(bear, ai, now)
    local cfg = BearMod.SoundInterest.Config
    local request = ai.soundLookRequest
    if request and now >= request.expiresAt then
        ai.soundLookRequest, request = nil, nil
    end
    if not ai.soundLookActive and request and now >= (ai.soundLookNextAt or 0) then
        ai.soundLookRequest = nil
        ai.soundLookActive = true
        ai.soundLookUntil, ai.soundLookNextAt = now + cfg.lookMs, now + cfg.lookCooldownMs
        ai.soundLookX, ai.soundLookY = request.x, request.y
        setAlertAnim(bear, nil)
        syncHoldAnim(bear, true)
        ai.holdVisual = true
        BearMod.SoundInterest.log(ai, "look", request.key, "familiar_sound")
    end
    if not ai.soundLookActive then return false end
    if now >= ai.soundLookUntil then
        BearMod.Noise.stopQuietLook(bear, ai)
        return false
    end
    bear:stopAllMovementNow()
    bear:getBehavior():setBlockMovement(true)
    bear:setVariable("animalRunning", false)
    bear:setVariable("bearChase", false)
    bear:setVariable("bearWalk", false)
    bear:faceLocation(ai.soundLookX, ai.soundLookY)
    BearMod.Brain.recordMovement(bear, "IDLE")
    return true
end

local function nearestHeardSound(bear, ai)
    local best, bestScore
    local now = BearMod.Clock.now()
    local recent = BearMod.Sensing.RecentWorldSounds

    -- Read newest first, pruning expired events as we go. A unique event key
    -- lets one shout trigger once without preventing a later shout from the
    -- same tile from being heard.
    for i = #recent, 1, -1 do
        local sound = recent[i]
        if now >= (sound.expiresAt or 0) then
            table.remove(recent, i)
        elseif not BearMod.Noise.isHeardSoundConsumed(ai, sound.key, now) then
            local goalKey = BearMod.Navigation.failureKey("SOUND",
                sound.memoryKey, sound.x, sound.y, sound.z)
            local building = BearMod.Sensing.soundBuildingAt(
                sound.x, sound.y, sound.z)
            local fixedSource = type(sound.memoryKey) == "string"
                and string.sub(sound.memoryKey, 1, 6) == "fixed:"
            local failed = BearMod.Navigation.isGoalSuppressed(ai,
                goalKey, now, false)
            local buildingFailed = BearMod.Navigation.isBuildingSuppressed(
                ai, building, now)
            local resolved = BearMod.Noise.resolvedSuppressed(bear, ai,
                goalKey, fixedSource, failed or buildingFailed, sound.sourceKey, sound, now)
            if math.floor(sound.z or -99) == math.floor(bear:getZ())
                    and not failed and not buildingFailed and not resolved then
            local baseRadius = math.max(0, tonumber(sound.radius) or 0)
            local loud = baseRadius >= HEARING_LOUD_RADIUS
                or (tonumber(sound.volume) or 0) >= 50
            local heardRadius = baseRadius * HEARING_RADIUS_FACTOR
            if not loud then heardRadius = math.min(HEARING_NORMAL_CAP, heardRadius) end
            local dx, dy = sound.x - bear:getX(), sound.y - bear:getY()
            local distance = math.sqrt(dx * dx + dy * dy)
            if heardRadius > 0 and distance <= heardRadius then
                local memoryBonus = BearMod.AttackerMemory.goalBonus(
                    bear, sound.source)
                local rawScore = (tonumber(sound.volume) or 1)
                    * (1 - distance / heardRadius)
                local selectionScore = rawScore + memoryBonus
                if not bestScore or selectionScore > bestScore then
                    bestScore = selectionScore
                    best = BearMod.Noise.decorateHeardSound(bear, {
                        x = sound.x, y = sound.y, z = sound.z,
                        sourceType = sound.sourceType,
                        radius = baseRadius, heardRadius = heardRadius,
                        volume = tonumber(sound.volume) or 0,
                        salience = rawScore,
                        distance = distance, key = sound.key,
                        memoryKey = sound.memoryKey,
                        observedAt = sound.observedAt,
                        source = sound.source,
                        building = building,
                    }, sound.sourceKey, fixedSource)
                end
            end
        end
        end
    end
    if best then
        if BearMod.isDebug("SOUND") then
            print(string.format(
                "BMNOISE id=%s phase=candidate_recent source=%s dist=%.3f radius=%.3f volume=%.3f aversive=%s",
                tostring(bear:getAnimalID()), tostring(best.sourceType or "other"),
                tonumber(best.distance) or -1, tonumber(best.radius) or -1,
                tonumber(best.volume) or -1, tostring(best.aversive == true)))
        end
        return best
    end

    local manager = WorldSoundManager and WorldSoundManager.instance
    -- Build 42 exposes the Java field as lower-case soundList. The former
    -- SoundList lookup quietly returned nil, disabling every hearing path
    -- without raising a Lua error.
    local sounds = manager and manager.soundList
    if not sounds then
        local diag = BearMod.Sensing.SoundDiagnostic
        if BearMod.isDebug("SOUND")
                and now - (diag.lastWeaponAt or 0) <= 2500 then
            local id = bear:getAnimalID()
            if now >= (diag.nextMissingLogAt[id] or 0) then
                print(string.format(
                    "BMNOISE id=%s phase=no_candidate reason=manager_unavailable recent=%d",
                    tostring(id), #recent))
                diag.nextMissingLogAt[id] = now + 1000
            end
        end
        return nil
    end
    local ok, count = pcall(function() return sounds:size() end)
    if not ok then return nil end
    for i = 0, count - 1 do
        local got, sound = pcall(function() return sounds:get(i) end)
        if got and sound then
            local sx, sy, sz, radius, volume, life, source
            local read = pcall(function()
                sx, sy, sz = sound.x, sound.y, sound.z
                radius, volume, life, source = sound.radius, sound.volume, sound.life, sound.source
            end)
            if read and life and life > 0 and source ~= bear
                    and math.floor(sz or -99) == math.floor(bear:getZ()) then
                local sourceIsBear = false
                if source and instanceof(source, "IsoAnimal") then
                    local idOk, sourceId = pcall(function() return source:getAnimalID() end)
                    sourceIsBear = idOk and BearMod.Bears[sourceId] == source
                end
                if not sourceIsBear then
                    local baseRadius = math.max(0, tonumber(radius) or 0)
                    local loud = baseRadius >= HEARING_LOUD_RADIUS or (tonumber(volume) or 0) >= 50
                    local heardRadius = baseRadius * HEARING_RADIUS_FACTOR
                    if not loud then heardRadius = math.min(HEARING_NORMAL_CAP, heardRadius) end
                    local dx, dy = sx - bear:getX(), sy - bear:getY()
                    local distance = math.sqrt(dx * dx + dy * dy)
                    local sourceKey = BearMod.Sensing.soundSourceKey(
                        source, sx, sy, sz)
                    local memoryKey = BearMod.Sensing.soundMemoryKey(
                        sourceKey, sx, sy, sz)
                    local goalKey = BearMod.Navigation.failureKey("SOUND",
                        memoryKey, sx, sy, sz)
                    local building = BearMod.Sensing.soundBuildingAt(sx, sy, sz)
                    local fixedSource = type(memoryKey) == "string"
                        and string.sub(memoryKey, 1, 6) == "fixed:"
                    local failed = BearMod.Navigation.isGoalSuppressed(ai,
                        goalKey, now, false)
                    local buildingFailed = BearMod.Navigation.isBuildingSuppressed(
                        ai, building, now)
                    local resolved = BearMod.Noise.resolvedSuppressed(bear, ai,
                        goalKey, fixedSource, failed or buildingFailed, sourceKey,
                        { x = sx, y = sy, z = sz, radius = radius, volume = volume }, now)
                    if heardRadius > 0 and distance <= heardRadius
                            and not failed and not buildingFailed
                            and not resolved then
                    local memoryBonus = BearMod.AttackerMemory.goalBonus(
                        bear, source)
                    local rawScore = (tonumber(volume) or 1)
                        * (1 - distance / heardRadius)
                    local selectionScore = rawScore + memoryBonus
                    if not bestScore or selectionScore > bestScore then
                        bestScore = selectionScore
                            -- Avoid tostring(Java sound): Build 42 debug mode
                            -- can break inside the Java object's formatter.
                            best = BearMod.Noise.decorateHeardSound(bear,
                                { x = sx, y = sy, z = sz,
                                sourceType = debugTargetName(source),
                                radius = baseRadius,
                                heardRadius = heardRadius,
                                volume = tonumber(volume) or 0,
                                salience = rawScore,
                                distance = distance,
                                source = source,
                                memoryKey = memoryKey,
                                building = building,
                                key = math.floor(sx) .. ":" .. math.floor(sy)
                                    .. ":" .. math.floor(sz) .. ":" .. math.floor(life) },
                                sourceKey, fixedSource)
                        end
                    end
                end
            end
        end
    end
    if best and BearMod.isDebug("SOUND") then
        print(string.format(
            "BMNOISE id=%s phase=candidate_manager source=%s dist=%.3f radius=%.3f volume=%.3f aversive=%s",
            tostring(bear:getAnimalID()), tostring(best.sourceType or "other"),
            tonumber(best.distance) or -1, tonumber(best.radius) or -1,
            tonumber(best.volume) or -1, tostring(best.aversive == true)))
    elseif not best and BearMod.isDebug("SOUND") then
        local diag = BearMod.Sensing.SoundDiagnostic
        if now - (diag.lastWeaponAt or 0) <= 2500 then
            local id = bear:getAnimalID()
            if now >= (diag.nextMissingLogAt[id] or 0) then
                local dx = (diag.lastWeaponX or bear:getX()) - bear:getX()
                local dy = (diag.lastWeaponY or bear:getY()) - bear:getY()
                print(string.format(
                    "BMNOISE id=%s phase=no_candidate reason=not_in_recent_or_manager recent=%d manager=%d shotDist=%.3f",
                    tostring(id), #recent, count, math.sqrt(dx * dx + dy * dy)))
                diag.nextMissingLogAt[id] = now + 1000
            end
        end
    end
    return best
end

function BearMod.Sensing.logHeardSound(bear, ai, sound, searchType)
    if not DEBUG_AI_STATE or not bear or not sound then return end
    print(string.format(
        "BMHEAR id=%s state=%s type=%s source=%s dist=%.3f radius=%.3f heardRadius=%.3f volume=%.3f pos=%.3f,%.3f,%.3f memory=%s",
        tostring(bear:getAnimalID()), tostring(ai and ai.state or "none"),
        tostring(searchType or "SOUND"), tostring(sound.sourceType or "other"),
        tonumber(sound.distance) or -1, tonumber(sound.radius) or -1,
        tonumber(sound.heardRadius) or -1, tonumber(sound.volume) or -1,
        tonumber(sound.x) or -1, tonumber(sound.y) or -1,
        tonumber(sound.z) or -1, tostring(sound.memoryKey or "none")))
end

local function isLivingZombie(object)
    if not object then return false end
    local ok, result = pcall(function()
        return object:isZombie() and not object:isDead() and object:getSquare() ~= nil
    end)
    return ok and result == true
end

local function nearestZombie(animal, maxDistance)
    local cell = getCell and getCell()
    local zombies = cell and cell:getZombieList()
    if not zombies then return nil, nil end
    local best, bestDist
    for i = 0, zombies:size() - 1 do
        local zombie = zombies:get(i)
        if isLivingZombie(zombie) and math.floor(zombie:getZ()) == math.floor(animal:getZ()) then
            local dx = animal:getX() - zombie:getX()
            local dy = animal:getY() - zombie:getY()
            local distance = math.sqrt(dx * dx + dy * dy)
            if distance <= maxDistance and (not bestDist or distance < bestDist) then
                best, bestDist = zombie, distance
            end
        end
    end
    return best, bestDist
end

local function nearestVisibleZombie(animal, maxDistance)
    local cell = getCell and getCell()
    local zombies = cell and cell:getZombieList()
    if not zombies then return nil, nil end
    local best, bestDist
    for i = 0, zombies:size() - 1 do
        local zombie = zombies:get(i)
        if isLivingZombie(zombie)
                and math.floor(zombie:getZ()) == math.floor(animal:getZ()) then
            local dx, dy = animal:getX() - zombie:getX(), animal:getY() - zombie:getY()
            local distance = math.sqrt(dx * dx + dy * dy)
            if distance <= maxDistance and (not bestDist or distance < bestDist) then
                if BearMod.Sensing.canDetect(
                        animal, zombie, "zombie", distance, maxDistance) then
                    best, bestDist = zombie, distance
                end
            end
        end
    end
    return best, bestDist
end

local function validPreyAnimal(bear, animal)
    if not animal or animal == bear or not instanceof(animal, "IsoAnimal") then
        return false, nil
    end
    if not animal:getSquare() or math.floor(animal:getZ()) ~= math.floor(bear:getZ()) then
        return false, nil
    end
    local dead = false
    pcall(function() dead = animal:isDead() or animal:getHealth() <= 0 end)
    if dead then return false, nil end
    local foodValue = BearMod.getPreyFoodValue(animal)
    return foodValue ~= nil, foodValue
end

-- Preserve the remains using Build 42's own animal-butchering representation.
-- Vanilla butchering marks the animal corpse as a skeleton, advances its rot
-- stage to the bloody-skeleton model, then invalidates the corpse renderer.
-- Return false when this vanilla conversion is unavailable so callers can keep
-- the previous consumed-corpse cleanup instead of inventing a custom object.
function BearMod.turnConsumedPreyIntoSkeleton(animal)
    if not animal or isClient() then return false end
    local converted = false
    local ok, failure = pcall(function()
        local x, y, z = animal:getX(), animal:getY(), animal:getZ()
        local animalId = animal:getAnimalID()
        local animalType = animal:getAnimalType()
        local breedName = animal:getBreed():getName()
        local cell = getCell()
        local body, bestDistance

        -- Animal death creates a separate IsoDeadBody.  Locate that native
        -- corpse instead of mutating/removing the now-dead IsoAnimal actor.
        for ox = -2, 2 do
            for oy = -2, 2 do
                local square = cell:getGridSquare(math.floor(x) + ox,
                    math.floor(y) + oy, math.floor(z))
                local bodies = square and square:getDeadBodys()
                if bodies then
                    for i = 0, bodies:size() - 1 do
                        local candidate = bodies:get(i)
                        local data = candidate:getModData()
                        local sameAnimal = candidate:isAnimal()
                            and not candidate:isAnimalSkeleton()
                            and data["AnimalType"] == animalType
                            and data["AnimalBreed"] == breedName
                        if sameAnimal then
                            local dx = candidate:getX() - x
                            local dy = candidate:getY() - y
                            local distance = math.sqrt(dx * dx + dy * dy)
                            if not bestDistance or distance < bestDistance then
                                body, bestDistance = candidate, distance
                            end
                        end
                    end
                end
            end
        end

        if not body then
            print("BMPREY native_corpse_not_found id=" .. tostring(animalId)
                .. " type=" .. tostring(animalType)
                .. " breed=" .. tostring(breedName))
            return
        end

        -- Exact visual-conversion tail used by
        -- ButcheringUtil.butcherAnimalFromGround().
        local bodyData = body:getModData()
        bodyData["skeleton"] = "true"
        bodyData["parts"] = nil
        local rotStage = tonumber(bodyData["animalRotStage"]) or 0
        body:changeRotStage(2 - rotStage)
        body:invalidateCorpse()
        body:setInvalidateNextRender(true)
        body:transmitModData()

        local skeleton = false
        pcall(function() skeleton = body:isAnimalSkeleton() end)
        print("BMPREY skeleton_created id=" .. tostring(animalId)
            .. " flag=" .. tostring(skeleton)
            .. " source=native_corpse"
            .. " dist=" .. tostring(bestDistance)
            .. " pos=" .. tostring(x) .. "," .. tostring(y) .. "," .. tostring(z))
        converted = true
    end)
    if not ok then
        print("BMPREY skeleton_failed error=" .. tostring(failure))
        converted = false
    end
    return converted
end

local function nearestPreyAnimal(bear, radius, ai, now)
    local cell = getCell and getCell()
    local list = cell and cell:getObjectListForLua()
    if not list then return nil end
    local best, bestScore, bestDistance, bestFoodValue
    for i = 0, list:size() - 1 do
        local candidate = list:get(i)
        local valid, foodValue = validPreyAnimal(bear, candidate)
        if valid and ai and now < (ai.unreachablePreyUntil or 0) then
            if candidate:getAnimalID() == ai.unreachablePreyId then
                valid = false
            elseif ai.unreachablePreyX and ai.unreachablePreyY
                    and math.floor(candidate:getZ()) == (ai.unreachablePreyZ or -99) then
                local blockedDx = candidate:getX() - ai.unreachablePreyX
                local blockedDy = candidate:getY() - ai.unreachablePreyY
                local blockedRadius = BearMod.Pathing
                    and BearMod.Pathing.PURSUIT_PREY_COOLDOWN_RADIUS or 12.0
                if blockedDx * blockedDx + blockedDy * blockedDy
                        <= blockedRadius * blockedRadius then
                    valid = false
                end
            end
        end
        if valid then
            local dx, dy = candidate:getX() - bear:getX(), candidate:getY() - bear:getY()
            local distance = math.sqrt(dx * dx + dy * dy)
            if distance <= radius and BearMod.Sensing.canDetect(
                    bear, candidate, "animal", distance, radius) then
                local score = foodValue * 2 - distance
                if not bestScore or score > bestScore then
                    best, bestScore, bestDistance, bestFoodValue =
                        candidate, score, distance, foodValue
                end
            end
        end
    end
    return best, bestDistance, bestFoodValue
end

local function nearestMatureCrop(bear, radius, ai, now)
    if not SFarmingSystem or not SFarmingSystem.instance then return nil end
    local bx, by, bz = math.floor(bear:getX()), math.floor(bear:getY()),
        math.floor(bear:getZ())
    local best, bestDistance
    for x = bx - radius, bx + radius do
        for y = by - radius, by + radius do
            local plant
            pcall(function()
                plant = SFarmingSystem.instance:getLuaObjectAt(x, y, bz)
            end)
            local cropKey = tostring(x) .. ":" .. tostring(y) .. ":"
                .. tostring(bz)
            local failedCrop = ai.failedCrops and ai.failedCrops[cropKey]
            if plant and plant.state ~= "plow" and plant.hasVegetable
                    and (not failedCrop or now >= (failedCrop.untilAt or 0))
                    and not BearMod.Bait.failed(ai, {
                        kind = "CROP", x = x + 0.5, y = y + 0.5,
                        tileX = x, tileY = y, z = bz }, now)
                    and not BearMod.Bait.failedBuilding(ai, {
                        plant = plant, x = x + 0.5, y = y + 0.5, z = bz }, bear, now) then
                local distance = math.sqrt((x - bear:getX()) ^ 2 + (y - bear:getY()) ^ 2)
                if not bestDistance or distance < bestDistance then
                    -- Movement coordinates must be the centre of the crop tile.
                    -- Using the integer tile corner makes the bear's footprint
                    -- overlap neighbouring plants/railings and leaves the walk
                    -- selector playing while every translation step is rejected.
                    best = { kind = "CROP", plant = plant,
                        x = x + 0.5, y = y + 0.5,
                        tileX = x, tileY = y, z = bz }
                    bestDistance = distance
                end
            end
        end
    end
    return best, bestDistance
end

local function foodGoalCandidates(bear, ai, now)
    local candidates = {}
    local hunger = ensureBearNeeds(bear)
    if hunger < HUNGER_OPPORTUNISTIC then return candidates end
    local radius = BearMod.Sensing.preyDistance(bear)
    if now >= (ai.nextPreyScanAt or 0) then
        ai.nextPreyScanAt = now + BearMod.Sensing.PREY_SCAN_MS
        local prey, _, foodValue = nearestPreyAnimal(
            bear, radius, ai, now)
        ai.cachedPreyGoal = prey and {
            target = prey, foodValue = foodValue,
            expiresAt = now + BearMod.Sensing.PREY_SCAN_MS,
        } or nil
    end
    local preyCache = ai.cachedPreyGoal
    if preyCache and now < (preyCache.expiresAt or 0) then
        local preyValid = validPreyAnimal(bear, preyCache.target)
        if preyValid then
            local preyDx = preyCache.target:getX() - bear:getX()
            local preyDy = preyCache.target:getY() - bear:getY()
            local preyDistance = math.sqrt(
                preyDx * preyDx + preyDy * preyDy)
            if preyDistance <= radius and BearMod.Sensing.canDetect(
                    bear, preyCache.target, "animal", preyDistance, radius) then
                candidates[#candidates + 1] = BearMod.Goals.stimulus(
                    "ANIMAL", "PREY", preyCache.target, preyDistance,
                    preyCache.foodValue, now, { hunger = hunger })
            end
        else
            ai.cachedPreyGoal = nil
        end
    end
    -- Finish the small connected-food snapshot before selecting another static
    -- food source. Threat arbitration and live-prey selection remain active.
    if ai.foodClusterJob then return candidates end
    if now >= (ai.nextFoodScanAt or 0) then
        ai.nextFoodScanAt = now + FOOD_SCAN_MS
        local crop = nearestMatureCrop(
            bear, math.min(radius, 24), ai, now)
        ai.cachedCropGoal = crop and {
            target = crop,
            expiresAt = now + FOOD_SCAN_MS,
        } or nil
        local bait = BearMod.Bait.findBest(
            bear, math.min(radius, BearMod.Bait.SCAN_RADIUS), ai, now)
        ai.cachedBaitGoal = bait and {
            target = bait,
            expiresAt = now + FOOD_SCAN_MS,
        } or nil
    end
    local cropCache = ai.cachedCropGoal
    local crop = cropCache and cropCache.target
    local cropKey = crop and (tostring(crop.tileX) .. ":"
        .. tostring(crop.tileY) .. ":" .. tostring(crop.z))
    local failedCrop = cropKey and ai.failedCrops
        and ai.failedCrops[cropKey]
    if crop and now < (cropCache.expiresAt or 0)
            and crop.plant and crop.plant.hasVegetable
            and not BearMod.Bait.failed(ai, crop, now)
            and not BearMod.Bait.failedBuilding(ai, crop, bear, now)
            and (not failedCrop or now >= (failedCrop.untilAt or 0)) then
        local cropDx, cropDy = crop.x - bear:getX(), crop.y - bear:getY()
        local cropDistance = math.sqrt(cropDx * cropDx + cropDy * cropDy)
        if cropDistance <= math.min(radius, 24) then
            local cropValue = BearMod.getCropHungerRestore(crop.plant)
            candidates[#candidates + 1] = BearMod.Goals.stimulus(
                "FOOD", "CROP", crop, cropDistance, cropValue, now, {
                    hunger = hunger,
                    x = crop.x, y = crop.y, z = crop.z,
                    sourceId = "crop:" .. tostring(crop.tileX) .. ":"
                        .. tostring(crop.tileY) .. ":" .. tostring(crop.z),
                })
        end
    elseif cropCache then
        ai.cachedCropGoal = nil
    end
    local baitCache = ai.cachedBaitGoal
    local bait = baitCache and baitCache.target
    if bait and now < (baitCache.expiresAt or 0)
            and BearMod.Bait.isValid(bait)
            and not BearMod.Bait.failed(ai, bait, now)
            and not BearMod.Bait.failedBuilding(ai, bait, bear, now) then
        local baitDx, baitDy = bait.x - bear:getX(), bait.y - bear:getY()
        local baitDistance = math.sqrt(baitDx * baitDx + baitDy * baitDy)
        if baitDistance <= math.min(radius, BearMod.Bait.SCAN_RADIUS) then
            candidates[#candidates + 1] = BearMod.Goals.stimulus(
                "FOOD", bait.kind, bait, baitDistance,
                bait.attraction or 0, now, {
                    hunger = hunger,
                    x = bait.x, y = bait.y, z = bait.z,
                    sourceId = BearMod.Bait.targetKey(bait),
                })
        end
    elseif baitCache then
        ai.cachedBaitGoal = nil
    end
    return candidates
end

local function soundGoalCandidate(bear, heardSound, now)
    if not heardSound then return nil end
    local memoryBonus, record = BearMod.AttackerMemory.goalBonus(
        bear, heardSound.source)
    local stimulus = BearMod.Goals.stimulus(
        "SOUND", "INVESTIGATE", heardSound,
        heardSound.distance, (heardSound.salience or 0) + memoryBonus, now, {
            x = heardSound.x, y = heardSound.y, z = heardSound.z,
            sourceId = heardSound.memoryKey or heardSound.key,
            adaptationPenalty = heardSound.adaptationPenalty or 0,
        })
    stimulus.memoryEmotion = record and record.emotion or nil
    stimulus.memoryStrength = tonumber(record and record.memoryStrength) or 0
    return stimulus
end

local function applyHealthGoalCondition(bear, stimulus)
    if not stimulus then return stimulus end
    local condition, lock = BearMod.Health.goalCondition(
        bear, stimulus.kind)
    stimulus.score = (tonumber(stimulus.score) or 0)
        - (tonumber(stimulus.conditionModifier) or 0) + condition
    stimulus.conditionModifier = condition
    stimulus.lockMultiplier = lock
    return stimulus
end

-- While a player is already being pursued, periodically compare that player
-- with only real dropped-food/carcass bait.  Crops and live prey remain normal
-- forage/hunt candidates; this small scan exists specifically for the player
-- escape interaction and therefore does not run every update.
function BearMod.Bait.pursuitDecision(bear, ai, player, playerDistance, now)
    if not player or playerDistance <= BearMod.Goals.DIRECT_THREAT_RADIUS
            or not BearMod.Sensing.activePursuit(ai)
            or now < (ai.nextPursuitBaitScanAt or 0) then
        return nil, false
    end
    ai.nextPursuitBaitScanAt = now + BearMod.Bait.PURSUIT_SCAN_MS
    local escapeModifier, escapePhase = BearMod.Sensing.playerEscapeModifier(
        bear, ai, player, playerDistance, now)
    if escapePhase == "sprint_back_turned"
            or escapePhase == "sprint_away" then
        ai.escapeChaseUntil = now + BearMod.Bait.ESCAPE_CHASE_MS
    end
    local chaseCommitted = now < (ai.escapeChaseUntil or 0)

    -- Do not choose bait on the exact update ALERT hands control to pursuit.
    -- One sampling interval lets the movement window determine whether the
    -- player actually turned and ran instead of treating it as neutral.
    if now - (ai.changedAt or now) < BearMod.Bait.PURSUIT_SCAN_MS then
        return nil, chaseCommitted
    end
    local hunger = ensureBearNeeds(bear)
    if hunger < HUNGER_OPPORTUNISTIC then return nil, chaseCommitted end

    local radius = math.min(BearMod.Sensing.preyDistance(bear),
        BearMod.Bait.SCAN_RADIUS)
    local bait = BearMod.Bait.findBest(bear, radius, ai, now)
    if not bait or not BearMod.Bait.isValid(bait)
            or BearMod.Bait.failed(ai, bait, now) then
        return nil, chaseCommitted
    end
    local baitDx, baitDy = bait.x - bear:getX(), bait.y - bear:getY()
    local baitDistance = math.sqrt(baitDx * baitDx + baitDy * baitDy)
    if baitDistance > radius then return nil, chaseCommitted end

    local playerGoal = BearMod.Goals.stimulus(
        "PLAYER", "ESCAPING_PREY", player, playerDistance,
        escapeModifier, now, { currentTarget = true })
    local baitGoal = BearMod.Goals.stimulus(
        "FOOD", bait.kind, bait, baitDistance,
        bait.attraction or 0, now, {
            hunger = hunger,
            x = bait.x, y = bait.y, z = bait.z,
            sourceId = BearMod.Bait.targetKey(bait),
        })
    applyHealthGoalCondition(bear, playerGoal)
    applyHealthGoalCondition(bear, baitGoal)
    local selected = chaseCommitted and playerGoal
        or BearMod.Goals.choose(ai, { playerGoal, baitGoal }, now)
    local selectionLabel = chaseCommitted and "PLAYER_COMMITTED"
        or (selected == baitGoal and "BAIT" or "PLAYER")
    local motion = ai.playerEscapeSample or {}
    if BearMod.isDebug("AI_STATE") then
        print(string.format(
            "BMBAIT id=%s phase=pursuit_compare movement=%s delta=%.3f speed=%.4f running=%s facingDot=%.3f playerScore=%.2f playerDist=%.3f bait=%s baitScore=%.2f baitDist=%.3f chaseMs=%d selected=%s",
            tostring(bear:getAnimalID()), tostring(escapePhase),
            tonumber(motion.lastDelta) or 0,
            tonumber(motion.lastSpeed) or 0,
            tostring(motion.running == true),
            tonumber(motion.facingDot) or 0,
            tonumber(playerGoal.score) or 0, playerDistance,
            tostring(bait.kind), tonumber(baitGoal.score) or 0,
            baitDistance, math.max(0, (ai.escapeChaseUntil or 0) - now),
            selectionLabel))
    end
    if selected == baitGoal then return baitGoal, false end
    BearMod.Goals.commit(ai, playerGoal, now, "COMBAT")
    return nil, chaseCommitted
end

local function chooseRoamGoal(bear, ai, heardSound, threatStimulus, now)
    local convalescing = BearMod.Health.updateConvalescence(
        bear, ai, now)
    local foodCandidates = foodGoalCandidates(bear, ai, now)
    local candidates = {}
    if convalescing then
        local cfg = BearMod.Health.recoveryConfig()
        local foodRadius = math.max(1,
            tonumber(cfg.convalescenceFoodRadius) or 10)
        local hunger = ensureBearNeeds(bear)
        if hunger >= HUNGER_ACTIVE then
            for i = 1, #foodCandidates do
                local candidate = foodCandidates[i]
                local dx = (candidate.observedX or bear:getX())
                    - (ai.convalescenceAnchorX or bear:getX())
                local dy = (candidate.observedY or bear:getY())
                    - (ai.convalescenceAnchorY or bear:getY())
                if (candidate.distance or math.huge) <= foodRadius
                        and dx * dx + dy * dy <= foodRadius * foodRadius then
                    candidates[#candidates + 1] = candidate
                end
            end
        end
        local threatRadius = math.max(1, tonumber(
            (BearMod.RETREAT or {}).recoveryThreatDistance) or 6)
        if threatStimulus
                and (threatStimulus.distance or math.huge) <= threatRadius then
            candidates[#candidates + 1] = threatStimulus
        end
    else
        candidates = foodCandidates
        if threatStimulus then
            candidates[#candidates + 1] = threatStimulus
        end
        if heardSound and heardSound.key ~= ai.lastHeardKey then
            candidates[#candidates + 1] = soundGoalCandidate(
                bear, heardSound, now)
        end
    end
    for i = 1, #candidates do
        applyHealthGoalCondition(bear, candidates[i])
    end
    return BearMod.Goals.choose(ai, candidates, now)
end

local function livingBearTarget(object)
    if not object or not object.getAnimalID then return nil end
    local ok, id = pcall(function() return object:getAnimalID() end)
    if not ok or BearMod.Bears[id] ~= object then return nil end
    local validOk, valid = pcall(function()
        local data = object:getModData()
        return object:getSquare() ~= nil and object:getHealth() > 0
            and not data.BearModDead and (data.BearModHealth or 1) > 0
    end)
    return validOk and valid and object or nil
end

local function nearestLivingBear(zombie, maxDistance)
    local best, bestDist
    for _, bear in pairs(BearMod.Bears) do
        if livingBearTarget(bear) and math.floor(bear:getZ()) == math.floor(zombie:getZ()) then
            local dx = zombie:getX() - bear:getX()
            local dy = zombie:getY() - bear:getY()
            local distance = math.sqrt(dx * dx + dy * dy)
            if distance <= maxDistance and (not bestDist or distance < bestDist) then
                best, bestDist = bear, distance
            end
        end
    end
    return best, bestDist
end

local function zombieCanSeeBear(zombie, bear, distance)
    if not zombie or not bear or distance > ZOMBIE_BEAR_AGGRO_DIST then return false end
    if math.floor(zombie:getZ()) ~= math.floor(bear:getZ()) then return false end
    -- CanSee() is geometric visibility, not the full vanilla zombie spotting
    -- process. Add an explicit forward cone so a bear appearing behind a
    -- zombie no longer becomes an immediate target. Very close contact keeps
    -- the normal all-direction awareness expected from a zombie.
    local visible = distance <= BearMod.ZOMBIE_BEAR_CLOSE_NOTICE_DIST
    if not visible then
        local dx, dy = bear:getX() - zombie:getX(), bear:getY() - zombie:getY()
        local length = math.sqrt(dx * dx + dy * dy)
        local forward = zombie:getForwardDirection()
        local fx = forward and forward:getX() or 0
        local fy = forward and forward:getY() or 0
        if length <= 0.0001
                or (fx * dx + fy * dy) / length < BearMod.ZOMBIE_BEAR_FOV_DOT then
            return false
        end
        local ok, result = pcall(function() return zombie:CanSee(bear) end)
        visible = ok and result == true
    end
    -- Sight and attack accessibility are separate. Low/transparent fences may
    -- be seen through even though they still block movement and biting.
    return visible and BearMod.Obstacles.hasClearSightLine(zombie, bear)
end

local function nearestVisibleBear(zombie, maxDistance)
    local best, bestDistance
    for _, bear in pairs(BearMod.Bears) do
        if livingBearTarget(bear) then
            local dx, dy = zombie:getX() - bear:getX(), zombie:getY() - bear:getY()
            local distance = math.sqrt(dx * dx + dy * dy)
            if zombieCanSeeBear(zombie, bear, distance)
                    and (not bestDistance or distance < bestDistance) then
                best, bestDistance = bear, distance
            end
        end
    end
    return best, bestDistance
end

function BearMod.zombieBusyForBearBite(zombie, now)
    if now < (BearMod.ZombieBearHitRecoverUntil[zombie] or 0) then
        return true, "recent_hit"
    end
    local action = ""
    pcall(function()
        action = string.lower(tostring(
            zombie:getCurrentActionContextStateName() or ""))
    end)
    local blockedStates = {
        "hitreaction", "stagger", "falldown", "knockeddown",
        "onground", "getup", "bumped", "lunge",
    }
    for i = 1, #blockedStates do
        if string.find(action, blockedStates[i], 1, true) then
            return true, action
        end
    end
    return false, action
end

local function applyZombieBiteToBear(zombie, pending)
    local bear = pending and livingBearTarget(pending.bear)
    if not bear or not isLivingZombie(zombie) then return end
    local now = BearMod.Clock.now()
    local busy, busyReason = BearMod.zombieBusyForBearBite(zombie, now)
    if busy then
        if DEBUG_AI_STATE then
            print(string.format(
                "BMZBEAR phase=bite_miss zombie=%s bear=%s reason=busy state=%s",
                tostring(zombie:getOnlineID()), tostring(bear:getAnimalID()),
                tostring(busyReason)))
        end
        return
    end
    local dx, dy = zombie:getX() - bear:getX(), zombie:getY() - bear:getY()
    local distance = math.sqrt(dx * dx + dy * dy)
    if distance > ZOMBIE_BEAR_ATTACK_DIST + 0.35 then
        if DEBUG_AI_STATE then
            print(string.format(
                "BMZBEAR phase=bite_miss zombie=%s bear=%s reason=distance dist=%.3f",
                tostring(zombie:getOnlineID()), tostring(bear:getAnimalID()), distance))
        end
        return
    end
    if not hasClearAttackLine(zombie, bear) then
        if DEBUG_AI_STATE then
            print(string.format(
                "BMZBEAR phase=bite_miss zombie=%s bear=%s reason=line dist=%.3f",
                tostring(zombie:getOnlineID()), tostring(bear:getAnimalID()), distance))
        end
        return
    end
    local currentHealth, maximumHealth = ensureBearHealth(bear)
    local health = BearMod.Health.applyDamage(bear,
        maximumHealth * ZOMBIE_BEAR_MAX_HEALTH_DAMAGE, zombie, "ZOMBIE")
    BearMod.HealthLabelAt[bear:getAnimalID()] = 0
    pcall(function()
        bear:setAttackedBy(zombie)
        bear:setDebugStress(bear:getStress() + 10)
    end)
    if health <= 0 then
        BearMod.DamageGuards[bear:getAnimalID()] = {
            animal = bear, attacker = zombie, lethal = true,
        }
    end
    if DEBUG_AI_STATE then
        print(string.format(
            "BMZBEAR phase=bite_damage zombie=%s bear=%s dist=%.3f before=%.3f after=%.3f",
            tostring(zombie:getOnlineID()), tostring(bear:getAnimalID()), distance,
            currentHealth, math.max(0, health)))
    end
end

local function updateZombieBearTargets(now)
    local cell = getCell and getCell()
    local zombies = cell and cell:getZombieList()
    if not zombies then return end
    for i = 0, zombies:size() - 1 do
        local zombie = zombies:get(i)
        if isLivingZombie(zombie) then
            local current
            pcall(function() current = zombie:getTarget() end)
            local currentBear = livingBearTarget(current)
            local rememberedBear = livingBearTarget(
                BearMod.ZombieBearTarget[zombie])
            if not currentBear and (not current or current:isDead()) then
                currentBear = rememberedBear
            end
            local pending = BearMod.ZombieBearPendingHit[zombie]
            if pending and now >= pending.at then
                applyZombieBiteToBear(zombie, pending)
                BearMod.ZombieBearPendingHit[zombie] = nil
            end
            -- Never replace a living vanilla target (normally a player).
            if not current or current:isDead() or currentBear then
                local bear = currentBear
                local bearVisible = false
                if bear then
                    local dx, dy = zombie:getX() - bear:getX(), zombie:getY() - bear:getY()
                    local distance = math.sqrt(dx * dx + dy * dy)
                    bearVisible = zombieCanSeeBear(zombie, bear, distance)
                    if bearVisible then
                        BearMod.ZombieBearLastSeenAt[zombie] = now
                    elseif now - (BearMod.ZombieBearLastSeenAt[zombie] or 0)
                            > BearMod.ZOMBIE_BEAR_MEMORY_MS then
                        pcall(function() zombie:setTarget(nil) end)
                        if isServer() then
                            sendServerCommand("BearMod", "zombieForgetBear", {
                                zombieId = zombie:getOnlineID(),
                                x = zombie:getX(), y = zombie:getY(), z = zombie:getZ(),
                            })
                        end
                        if DEBUG_AI_STATE then
                            print(string.format(
                                "BMZBEAR phase=forgot zombie=%s bear=%s memory=%d",
                                tostring(zombie:getOnlineID()),
                                tostring(bear:getAnimalID()),
                                BearMod.ZOMBIE_BEAR_MEMORY_MS))
                        end
                        BearMod.ZombieBearLastSeenAt[zombie] = nil
                        BearMod.ZombieBearTarget[zombie] = nil
                        bear = nil
                    end
                elseif now >= (BearMod.ZombieBearSenseAt[zombie] or 0) then
                    bear = nearestVisibleBear(zombie, ZOMBIE_BEAR_AGGRO_DIST)
                    bearVisible = bear ~= nil
                    BearMod.ZombieBearSenseAt[zombie] = now
                        + BearMod.ZOMBIE_BEAR_SENSE_MS
                    if bear then
                        BearMod.ZombieBearLastSeenAt[zombie] = now
                        BearMod.ZombieBearTarget[zombie] = bear
                        pcall(function() zombie:setTarget(bear) end)
                        if DEBUG_AI_STATE then
                            print(string.format(
                                "BMZBEAR phase=acquired zombie=%s bear=%s dist=%.3f",
                                tostring(zombie:getOnlineID()),
                                tostring(bear:getAnimalID()),
                                math.sqrt((zombie:getX() - bear:getX()) ^ 2
                                    + (zombie:getY() - bear:getY()) ^ 2)))
                        end
                    end
                end
                local bearDistance
                if bear then
                    -- Vanilla zombie AI may clear an IsoAnimal target between
                    -- ticks, especially on a multiplayer server.  Keep the
                    -- BearMod-owned memory authoritative and reassert it while
                    -- preserving the outer guard that never replaces a living
                    -- player target.
                    BearMod.ZombieBearTarget[zombie] = bear
                    pcall(function() zombie:setTarget(bear) end)
                    local dx, dy = zombie:getX() - bear:getX(), zombie:getY() - bear:getY()
                    bearDistance = math.sqrt(dx * dx + dy * dy)
                end
                -- Refresh client recognition throughout the server's memory
                -- window, including brief FOV loss. Only re-enter pathfind when
                -- outside bite range so it cannot interrupt the bite selector.
                if bear and now >= (BearMod.ZombieBearNextAt[zombie] or 0) then
                    pcall(function()
                        zombie:setTarget(bear)
                        if bearDistance > ZOMBIE_BEAR_ATTACK_DIST then
                            zombie:pathToCharacter(bear)
                        end
                    end)
                    if isServer() then
                        -- Refresh the client-side target slightly faster than
                        -- its expiry.  A one-shot packet only made the zombie
                        -- appear to notice the bear at the instant it was hit.
                        sendServerCommand("BearMod", "zombieAggro", {
                            zombieId = zombie:getOnlineID(),
                            bearId = BearMod.clientAnimalId(bear),
                            x = zombie:getX(), y = zombie:getY(), z = zombie:getZ(),
                            bearX = bear:getX(), bearY = bear:getY(), bearZ = bear:getZ(),
                            duration = ZOMBIE_BEAR_REPATH_MS + 500,
                            path = bearDistance > ZOMBIE_BEAR_ATTACK_DIST,
                        })
                    end
                    BearMod.ZombieBearNextAt[zombie] = now + ZOMBIE_BEAR_REPATH_MS
                end
                if bear then
                    local distance = bearDistance
                    local clear = distance <= ZOMBIE_BEAR_ATTACK_DIST
                        and hasClearAttackLine(zombie, bear)
                    local animUntil = BearMod.ZombieBearAnimUntil[zombie] or 0
                    local biteBusy, biteBusyReason =
                        BearMod.zombieBusyForBearBite(zombie, now)
                    if clear and not biteBusy
                            and now >= (BearMod.ZombieBearAttackAt[zombie] or 0) then
                        -- Vanilla zombies accept IsoAnimal as a path target but
                        -- their bite state only damages human targets. Keep the
                        -- zombie aimed at the bear and exchange damage against
                        -- BearMod's authoritative 600-point pool. Do not call
                        -- IsoAnimal:stopAllMovementNow() here: IsoZombie does not
                        -- expose that Lua method. bAttack and isFacingTarget are
                        -- also read-only action variables and must not be forced.
                        pcall(function()
                            zombie:faceThisObject(bear)
                            zombie:setTargetSeenTime(1.0)
                            -- BearMod-owned selector. Unlike vanilla bAttack
                            -- and isFacingTarget this variable is writable.
                            zombie:setVariable("bearBite", true)
                        end)
                        BearMod.ZombieBearAnimUntil[zombie] = now + ZOMBIE_BEAR_ANIM_MS
                        BearMod.ZombieBearAttackAt[zombie] = now + ZOMBIE_BEAR_ATTACK_MS
                        BearMod.ZombieBearPendingHit[zombie] = {
                            bear = bear, at = now + ZOMBIE_BEAR_HIT_DELAY_MS,
                        }
                        if isServer() then
                            sendServerCommand("BearMod", "zombieBite", {
                                zombieId = zombie:getOnlineID(),
                                bearId = BearMod.clientAnimalId(bear),
                                x = zombie:getX(), y = zombie:getY(), z = zombie:getZ(),
                                bearX = bear:getX(), bearY = bear:getY(), bearZ = bear:getZ(),
                                duration = ZOMBIE_BEAR_ANIM_MS,
                            })
                        end
                        if DEBUG_AI_STATE then
                            print(string.format(
                                "BMZBEAR phase=bite_schedule zombie=%s bear=%s dist=%.3f",
                                tostring(zombie:getOnlineID()),
                                tostring(bear:getAnimalID()), distance))
                        end
                    elseif clear and biteBusy then
                        -- Retry quickly once the hit/lunge state has actually
                        -- released. Damage is not queued until the matching
                        -- bite animation can start.
                        BearMod.ZombieBearAttackAt[zombie] = math.max(
                            BearMod.ZombieBearAttackAt[zombie] or 0, now + 150)
                        BearMod.ZombieBearPendingHit[zombie] = nil
                        pcall(function() zombie:setVariable("bearBite", false) end)
                        if DEBUG_AI_STATE
                                and now >= (BearMod.ZombieBearBusyLogAt
                                    and BearMod.ZombieBearBusyLogAt[zombie] or 0) then
                            BearMod.ZombieBearBusyLogAt = BearMod.ZombieBearBusyLogAt or {}
                            BearMod.ZombieBearBusyLogAt[zombie] = now + 1000
                            print(string.format(
                                "BMZBEAR phase=bite_deferred zombie=%s bear=%s state=%s",
                                tostring(zombie:getOnlineID()),
                                tostring(bear:getAnimalID()), tostring(biteBusyReason)))
                        end
                    elseif now >= animUntil then
                        pcall(function()
                            zombie:setVariable("bearBite", false)
                        end)
                    end
                end
            else
                -- A living vanilla target (normally a player) always wins.
                if BearMod.ZombieBearTarget[zombie] and isServer() then
                    sendServerCommand("BearMod", "zombieForgetBear", {
                        zombieId = zombie:getOnlineID(),
                        x = zombie:getX(), y = zombie:getY(), z = zombie:getZ(),
                    })
                end
                BearMod.ZombieBearTarget[zombie] = nil
                BearMod.ZombieBearLastSeenAt[zombie] = nil
            end
        else
            BearMod.ZombieBearTarget[zombie] = nil
            BearMod.ZombieBearLastSeenAt[zombie] = nil
            BearMod.ZombieBearPendingHit[zombie] = nil
        end
    end
end

local function selectPostAttackState(id, target, distance)
    if distance <= STAND_APPROACH_MAX_DIST then
        setAIState(id, "CLOSE_APPROACH", target, "distance_close")
        BearMod.ChargeArmed[id] = false
    elseif distance <= STALK_TO_CHARGE_DIST then
        local engaged = setAIState(id, "CHARGE", target, "distance_charge")
        if target and instanceof(target, "IsoPlayer") then
            engaged.committedChargeUntil = BearMod.Clock.now() + COMMITTED_CHARGE_MEMORY_MS
        end
        BearMod.ChargeArmed[id] = true
    else
        setAIState(id, "STALK", target, "distance_stalk")
        BearMod.ChargeArmed[id] = false
    end
end

-- Runtime callback: defined after the normal distance selector so melee and
-- ordinary attack completion share exactly the same combat distance policy.
function BearMod.Health.resumeMeleeCombat(id, bear, target, afterStagger)
    local ai = BearMod.AI[id]
    if not target or target:isDead() then
        return setAIState(id, "ROAM", nil, "melee_hit_target_lost")
    end
    if ai and ai.state == "RETREAT" then return ai end
    if afterStagger and ai and ai.meleeInterrupted then
        local interrupted = ai.meleeInterrupted
        ai.meleeInterrupted = nil
        if interrupted.hit then
            -- The strike already resolved. Finish only its remaining recovery;
            -- never replay that strike's damage after the hit reaction.
            ai = setAIState(id, "RECOVERY", target, "melee_hit_recovery")
            ai.holdVisual = true
            ai.recoveryDurationMs = interrupted.remainingMs
            ai.untilAt = BearMod.Clock.now() + interrupted.remainingMs
            bear:getBehavior():setBlockMovement(true)
            return ai
        end
        local dx, dy = target:getX()-bear:getX(), target:getY()-bear:getY()
        selectPostAttackState(id, target, math.sqrt(dx*dx+dy*dy))
        ai = BearMod.AI[id]
        -- Restart with the full telegraph, never with a stale hit deadline.
        ai.closePattern = interrupted.pattern
        ai.holdVisual = true
        return ai
    end
    if not afterStagger and ai and BearMod.Attacks[id] then
        local attack = BearMod.Attacks[id]
        ai.meleeInterrupted = {
            hit = attack.hit == true,
            remainingMs = math.max(0, (attack.clearAt or BearMod.Clock.now())-BearMod.Clock.now()),
            pattern = attack.swipeTiming and (attack.swipeTiming.side == "left"
                and "swipeLeft" or "swipeRight") or "shortRush",
        }
    end
    local phase = ai and ai.combatPhase
    local preserve = not afterStagger and ai and ai.state == "COMBAT"
        and ai.target == target
        and (phase == "CHARGE" or phase == "APPROACH" or phase == "CLOSE_ATTACK")
        and not BearMod.Attacks[id] and not BearMod.ObstacleStrikes[id]
    -- Never keep an old hit timer alive through a melee interruption.
    BearMod.Attacks[id] = nil
    BearMod.ObstacleStrikes[id] = nil
    if not preserve then
        local dx, dy = target:getX() - bear:getX(), target:getY() - bear:getY()
        selectPostAttackState(id, target, math.sqrt(dx * dx + dy * dy))
        ai = BearMod.AI[id]
        ai.closePattern = nil
        ai.meleeHitReplan = not afterStagger
        BearMod.finishAttackAnim(bear, "hold")
        ai.holdVisual = true
    end
    if DEBUG_HEALTH then
        print("BMMELEERESUME id=" .. tostring(id)
            .. " phase=" .. (afterStagger and "after_stagger" or "hit")
            .. " preserved=" .. tostring(preserve == true)
            .. " from=" .. tostring(phase) .. " to=" .. tostring(ai.combatPhase))
    end
    return ai
end

function BearMod.finishPhasedSwipe(id, bear, target)
    local dx, dy = target:getX()-bear:getX(), target:getY()-bear:getY()
    local distance = math.sqrt(dx*dx+dy*dy)
    selectPostAttackState(id, target, distance)
    finishAttackAnim(bear, distance > STAND_APPROACH_MAX_DIST and "run" or "walk")
    bear:getBehavior():setBlockMovement(false)
    BearMod.AI[id].holdVisual = false
end

glideToward = function(bear, player, distance, running, speedFactor)
    if not player or not distance or distance <= APPROACH_STOP_DIST then return false end
    -- Do not enter AnimalPathFindState with this imported skeleton. Although
    -- its Walk/Run clips are valid in Idle, the native pathfind state produces
    -- an invalid render transform and hides the model. BearMod therefore owns
    -- translation while the navigation layer supplies collision-safe steps.
    pcall(function() bear:setVariable("bPathfind", false) end)
    local dx, dy = player:getX() - bear:getX(), player:getY() - bear:getY()
    if distance <= 0 then return false end
    local ai = BearMod.AI[bear:getAnimalID()]
    if running == true then
        local steerX, steerY = steeredChargeDirection(ai, dx, dy)
        dx, dy = steerX * distance, steerY * distance
    end
    local runFactor = running and math.max(RUN_START_FACTOR, math.min(1.0, speedFactor or 1.0)) or 1.0
    local stepSize = BearMod.scaledMoveStep(
        running and (RUN_STEP * runFactor) or WALK_STEP)
        * BearMod.Health.moveFactor(bear, running == true)
    local step = math.min(stepSize, distance - APPROACH_STOP_DIST)
    if step <= 0 then return false end
    local nx = bear:getX() + dx / distance * step
    local ny = bear:getY() + dy / distance * step
    nx, ny = BearMod.Navigation.storageXY(nx, ny)
    local z = math.floor(bear:getZ())
    local square = running and chargeStepSquare(
        bear, nx, ny, dx / distance, dy / distance)
        or BearMod.Navigation.safeStepSquares(
            bear:getX(), bear:getY(), nx, ny, z)
    if running then
        local currentAI = BearMod.AI[bear:getAnimalID()]
        if currentAI and currentAI.collision then return false end
    end
    if running ~= true and (not square or square:isWaterSquare())
            and BearMod.tryWalkObstacleStrike(
                bear, nx, ny, dx / distance, dy / distance) then
        return false
    end
    if not square or square:isWaterSquare() then
        local directObstacle = BearMod.Navigation.blockingObjectBetween(
            bear:getX(), bear:getY(), nx, ny, z)
        if BearMod.Pathing.tryLocalEscape(bear, ai, BearMod.Clock.now(),
                dx / distance, dy / distance) then return true end
        if directObstacle
                and not BearMod.Obstacles.classifyObject(directObstacle).breakable
                and ai and player and BearMod.Pathing
                and BearMod.Pathing.requestPursuit then
            BearMod.Pathing.requestPursuit(ai, bear, player,
                BearMod.Clock.now(), "protected_walk_collision")
            return false
        end
        if not directObstacle and BearMod.requestUnresolvedFootprintPursuit(
                ai, bear, player, BearMod.Clock.now(),
                "unresolved_walk_footprint") then
            return false
        end
        -- A wall/building needs a real route, not axis sliding. Follow the
        -- next BFS tile centre; an open doorway naturally becomes part of the
        -- route while closed doors/windows/fences remain excluded.
        local wx, wy = waypointToward(bear, player)
        if wx and wy then
            local wdx, wdy = wx - bear:getX(), wy - bear:getY()
            local wdist = math.sqrt(wdx * wdx + wdy * wdy)
            if wdist > 0 then
                local wstep = math.min(stepSize, wdist)
                local wnx = bear:getX() + wdx / wdist * wstep
                local wny = bear:getY() + wdy / wdist * wstep
                wnx, wny = BearMod.Navigation.storageXY(wnx, wny)
                local wsquare = BearMod.Navigation.safeStepSquares(
                    bear:getX(), bear:getY(), wnx, wny, z)
                if wsquare and not wsquare:isWaterSquare() then
                    square, nx, ny = wsquare, wnx, wny
                else
                    if BearMod.tryWalkObstacleStrike(
                            bear, wnx, wny, wdx / wdist, wdy / wdist) then
                        return false
                    end
                    -- A door may have closed or an object may have appeared
                    -- after this cached route was built. Invalidate once and
                    -- let the throttled failed-path retry rebuild it later.
                    local nav = BearMod.Navigation[bear:getAnimalID()]
                    if nav then
                        nav.path = nil
                        nav.index = nil
                        nav.retryAt = BearMod.Clock.now() + NAV_FAILED_RETRY_MS
                    end
                end
            end
        end
    end
    if not square or square:isWaterSquare() then
        -- Try sliding along one axis before declaring the route blocked. This
        -- is enough to skirt isolated trees and furniture without ever placing
        -- the animal inside their collision square.
        local axisStep = math.min(stepSize, distance - APPROACH_STOP_DIST)
        local xStep = dx == 0 and 0 or (dx > 0 and axisStep or -axisStep)
        local yStep = dy == 0 and 0 or (dy > 0 and axisStep or -axisStep)
        local tryXFirst = math.abs(dx) >= math.abs(dy)
        local function tryAxis(ax, ay)
            if ax == 0 and ay == 0 then return nil end
            local tx, ty = bear:getX() + ax, bear:getY() + ay
            tx, ty = BearMod.Navigation.storageXY(tx, ty)
            local sq = BearMod.Navigation.safeStepSquares(
                bear:getX(), bear:getY(), tx, ty, z)
            if sq and not sq:isWaterSquare() then return sq, tx, ty end
            return nil
        end
        if tryXFirst then
            square, nx, ny = tryAxis(xStep, 0)
            if not square then square, nx, ny = tryAxis(0, yStep) end
        else
            square, nx, ny = tryAxis(0, yStep)
            if not square then square, nx, ny = tryAxis(xStep, 0) end
        end
        if not square then
            bear:stopAllMovementNow()
            bear:getBehavior():setBlockMovement(true)
            bear:setVariable("animalRunning", false)
            bear:setVariable("bearChase", false)
            bear:setVariable("bearWalk", false)
            return false
        end
    end
    bear:getBehavior():setBlockMovement(true)
    bear:stopAllMovementNow()
    local moveX, moveY = nx - bear:getX(), ny - bear:getY()
    if running == true then
        local moveLength = math.sqrt(moveX * moveX + moveY * moveY)
        if moveLength > 0.0001 then
            moveX, moveY = moveX / moveLength, moveY / moveLength
            if ai then ai.chargeDirX, ai.chargeDirY = moveX, moveY end
            pcall(function() bear:setForwardDirection(moveX, moveY) end)
        end
    else
        bear:faceThisObject(player)
    end
    -- Manual pursuit remains in Idle, so select the authored locomotion clip.
    bear:setVariable("animalRunning", false)
    if running == true then setRunAnimFactor(bear, runFactor) end
    bear:setVariable("bearChase", running == true)
    bear:setVariable("bearWalk", running ~= true)
    -- Locomotion is now a valid destination pose; release any interrupted
    -- upright alert transition only after selecting Walk/Run.
    setAlertAnim(bear, nil)
    -- Select the destination locomotion pose before releasing Retreat.
    clearRetreatAnim(bear)
    if ai and ai.holdVisual then
        syncHoldAnim(bear, false)
        ai.holdVisual = false
    else
        bear:setVariable("bearHold", false)
    end
    setRecoveryAnim(bear, false)
    if not characterClearAt(bear, player, nx, ny) then
        bear:stopAllMovementNow()
        return false
    end
    bear:setX(nx); bear:setY(ny)
    bear:setNextX(nx); bear:setNextY(ny)
    if bear:getSquare() ~= square then bear:setCurrent(square) end
    BearMod.clearUnresolvedFootprint(ai)
    return true
end

local function glideTowardPoint(bear, x, y)
    local dx, dy = x - bear:getX(), y - bear:getY()
    local distance = math.sqrt(dx * dx + dy * dy)
    if distance <= SEARCH_ARRIVAL_DIST + MANUAL_MOVE_EPSILON then
        return false, distance
    end
    -- Investigation uses the same collision-safe, manually translated walk
    -- used by the stable Bear37 locomotion. It never feeds a hidden player's
    -- current position into native AnimalPathFindState.
    return glideDirection(bear, dx / distance, dy / distance,
        math.min(BearMod.scaledMoveStep(WALK_STEP),
            distance - SEARCH_ARRIVAL_DIST), false), distance
end

-- BearMod-owned A* routing. Its shared constants and result vocabulary live
-- in BearMod_Navigation; the proven Bear37 glide code remains the sole owner
-- of translation and animation while implementation is extracted gradually.

function BearMod.Pathing.key(x, y)
    return tostring(x) .. ":" .. tostring(y)
end

function BearMod.Pathing.edgeKey(ax, ay, bx, by)
    local a = BearMod.Pathing.key(math.floor(ax), math.floor(ay))
    local b = BearMod.Pathing.key(math.floor(bx), math.floor(by))
    if a < b then return a .. ">" .. b end
    return b .. ">" .. a
end

function BearMod.Pathing.heapPush(heap, node)
    local index = #heap + 1
    heap[index] = node
    while index > 1 do
        local parent = math.floor(index / 2)
        if heap[parent].f <= node.f then break end
        heap[index] = heap[parent]
        index = parent
    end
    heap[index] = node
end

function BearMod.Pathing.heapPop(heap)
    local count = #heap
    if count == 0 then return nil end
    local root = heap[1]
    local tail = heap[count]
    heap[count] = nil
    count = count - 1
    if count > 0 then
        local index = 1
        while true do
            local left = index * 2
            if left > count then break end
            local right = left + 1
            local child = left
            if right <= count and heap[right].f < heap[left].f then child = right end
            if heap[child].f >= tail.f then break end
            heap[index] = heap[child]
            index = child
        end
        heap[index] = tail
    end
    return root
end

function BearMod.Pathing.stepClear(cell, fromSquare, nx, ny, dx, dy, z,
        allowBreakables)
    -- A* can reach the edge of the currently loaded cell while exploring a
    -- detour.  Treat an unloaded origin square as an impassable step instead
    -- of calling methods on nil and aborting the bear update.
    if not cell or not fromSquare then return false, nil end
    local toSquare = cell:getGridSquare(nx, ny, z)
    if not toSquare or toSquare:isWaterSquare() then return false, nil end
    local edge = BearMod.Obstacles.classifyBetween(
        fromSquare:getX() + 0.5, fromSquare:getY() + 0.5,
        nx + 0.5, ny + 0.5, z)
    local blocked = BearMod.Navigation.squareCenterBlocked(toSquare)
        or BearMod.Navigation.footprintBlocked(nx + 0.5, ny + 0.5, z)
        or edge.blocksMovement
    if blocked then
        -- A break policy is represented by its extra route cost. Legacy true
        -- still uses the default penalty; false remains an explicit hard ban.
        -- Diagonal collision is decomposed into orthogonal nodes so the bear
        -- cannot cut through the protected corner beside a breakable fence.
        local breakCost = allowBreakables ~= false
            and (tonumber(allowBreakables)
                or BearMod.Pathing.BREAKABLE_STEP_PENALTY) or nil
        if breakCost and (dx == 0 or dy == 0)
                and BearMod.Obstacles.breakableLaneOnly(
                    fromSquare, toSquare, dx, dy, z) then
            return true, math.max(0, breakCost)
        end
        return false, nil
    end
    if dx ~= 0 and dy ~= 0 then
        local viaX = cell:getGridSquare(nx, ny - dy, z)
        local viaY = cell:getGridSquare(nx - dx, ny, z)
        if not viaX or not viaY
                or BearMod.Navigation.squareCenterBlocked(viaX)
                or BearMod.Navigation.squareCenterBlocked(viaY)
                or BearMod.Navigation.edgeBlocked(fromSquare, viaX)
                or BearMod.Navigation.edgeBlocked(fromSquare, viaY)
                or BearMod.Navigation.edgeBlocked(viaX, toSquare)
                or BearMod.Navigation.edgeBlocked(viaY, toSquare) then
            return false, nil
        end
    end
    return true, 0
end

-- Retreat and long-route guidance usually point across open ground or along a
-- road. Validate that connector directly before paying for A*. The returned
-- two-node path is still consumed by the existing manual movement owner.
function BearMod.Pathing.buildDirect(bear, goalX, goalY, goalZ, stepSize,
        partialMinimum)
    if not bear or not bear:getSquare()
            or math.floor(bear:getZ()) ~= math.floor(goalZ) then
        return nil, "invalid_start"
    end
    local startX, startY = bear:getX(), bear:getY()
    local dx, dy = goalX - startX, goalY - startY
    local distance = math.sqrt(dx * dx + dy * dy)
    if distance <= 0.05 then
        return { { x = startX, y = startY, z = goalZ } }
    end
    dx, dy = dx / distance, dy / distance
    local stride = math.max(0.25, math.min(0.75, tonumber(stepSize) or 0.5))
    local travelled, fromX, fromY = 0, startX, startY
    while travelled < distance do
        local advance = math.min(stride, distance - travelled)
        local nextX, nextY = fromX + dx * advance, fromY + dy * advance
        local square = BearMod.Navigation.safeStepSquares(
            fromX, fromY, nextX, nextY, math.floor(goalZ))
        if not square or square:isWaterSquare() then
            local minimum = math.max(0,
                tonumber(partialMinimum) or math.huge)
            if travelled >= minimum then
                return {
                    { x = startX, y = startY, z = goalZ },
                    { x = fromX, y = fromY, z = goalZ },
                }, "direct_partial"
            end
            return nil, "direct_blocked"
        end
        fromX, fromY = nextX, nextY
        travelled = travelled + advance
    end
    return {
        { x = startX, y = startY, z = goalZ },
        { x = goalX, y = goalY, z = goalZ },
    }
end

function BearMod.Pathing.build(bear, goalX, goalY, goalZ, approachRadius, maxNodes,
        allowBreakables, requireGoalEdge, maxElapsedMs)
    local cell, start = getCell(), bear:getSquare()
    if not cell or not start or start:getZ() ~= goalZ then return nil end
    local pathStartedAt = getTimestampMs()
    local timeLimit = tonumber(maxElapsedMs)
    local sx, sy = start:getX(), start:getY()
    local gx, gy = math.floor(goalX), math.floor(goalY)
    if math.abs(gx - sx) > BearMod.Pathing.ROAM_PATH_RADIUS
            or math.abs(gy - sy) > BearMod.Pathing.ROAM_PATH_RADIUS then return nil end

    local startKey, goalKey = BearMod.Pathing.key(sx, sy), BearMod.Pathing.key(gx, gy)
    local goalKeys, hasApproachGoal
    if approachRadius and approachRadius > 0 then
        goalKeys = {}
        local goalSquare = cell:getGridSquare(gx, gy, goalZ)
        for ox = -approachRadius, approachRadius do
            for oy = -approachRadius, approachRadius do
                if math.abs(ox) + math.abs(oy) == approachRadius then
                    local cx, cy = gx + ox, gy + oy
                    local candidate = cell:getGridSquare(cx, cy, goalZ)
                    if candidate and not candidate:isWaterSquare()
                            and not BearMod.Navigation.squareCenterBlocked(candidate)
                            and not BearMod.Navigation.footprintBlocked(
                                cx + 0.5, cy + 0.5, goalZ)
                            and (requireGoalEdge == false
                                or (goalSquare
                                    and not BearMod.Navigation.edgeBlocked(
                                        candidate, goalSquare))) then
                        goalKeys[BearMod.Pathing.key(cx, cy)] = true
                        hasApproachGoal = true
                    end
                end
            end
        end
        -- Project Zomboid's server Kahlua environment does not expose Lua's
        -- global next(), so track insertion explicitly instead of probing the
        -- completed set with next(goalKeys).
        if not hasApproachGoal then return nil, "no_approach_square" end
    end
    local open = {}
    BearMod.Pathing.heapPush(open, { x = sx, y = sy, key = startKey, g = 0,
        f = math.max(math.abs(gx - sx), math.abs(gy - sy)) })
    local bestG, parent, closed = { [startKey] = 0 }, {}, {}
    local expanded = 0
    local nodeLimit = maxNodes or BearMod.Pathing.ROAM_PATH_MAX_NODES
    while #open > 0 and expanded < nodeLimit do
        if timeLimit and timeLimit > 0
                and getTimestampMs() - pathStartedAt >= timeLimit then
            return nil, "time_budget"
        end
        local node = BearMod.Pathing.heapPop(open)
        if not closed[node.key] then
            closed[node.key] = true
            expanded = expanded + 1
            if (goalKeys and goalKeys[node.key])
                    or (not goalKeys and node.key == goalKey) then
                local reverse, key = {}, node.key
                while key do
                    local px, py = key:match("^(-?%d+):(-?%d+)$")
                    reverse[#reverse + 1] = {
                        x = tonumber(px) + 0.5, y = tonumber(py) + 0.5, z = goalZ }
                    key = parent[key]
                end
                local path = {}
                for i = #reverse, 1, -1 do path[#path + 1] = reverse[i] end
                return path
            end
            local fromSquare = cell:getGridSquare(node.x, node.y, goalZ)
            for i = 1, #BearMod.Pathing.ROAM_PATH_DIRS do
                if timeLimit and timeLimit > 0
                        and getTimestampMs() - pathStartedAt >= timeLimit then
                    return nil, "time_budget"
                end
                local dir = BearMod.Pathing.ROAM_PATH_DIRS[i]
                local nx, ny = node.x + dir[1], node.y + dir[2]
                if math.abs(nx - sx) <= BearMod.Pathing.ROAM_PATH_RADIUS
                        and math.abs(ny - sy) <= BearMod.Pathing.ROAM_PATH_RADIUS then
                    local key = BearMod.Pathing.key(nx, ny)
                    if not closed[key] then
                        local stepClear, breakPenalty = BearMod.Pathing.stepClear(
                            cell, fromSquare, nx, ny, dir[1], dir[2], goalZ,
                            allowBreakables)
                        if stepClear then
                            local g = node.g + dir[3] + (breakPenalty or 0)
                            if not bestG[key] or g < bestG[key] then
                                bestG[key], parent[key] = g, node.key
                                local h = math.max(
                                    math.abs(gx - nx), math.abs(gy - ny))
                                if approachRadius and approachRadius > 0 then
                                    h = math.max(0, h - approachRadius)
                                end
                                BearMod.Pathing.heapPush(open,
                                    { x = nx, y = ny, key = key,
                                        g = g, f = g + h })
                            end
                        end
                    end
                end
            end
        end
    end
    if expanded >= nodeLimit then
        return nil, "node_limit"
    end
    return nil, "open_exhausted"
end

-- Incremental A* keeps its frontier between simulation ticks. A time slice is
-- therefore "still planning", never a failed route, and the next tick resumes
-- from the exact heap/closed-set state reached by the previous one.
function BearMod.Pathing.beginIncremental(bear, goalX, goalY, goalZ,
        approachRadius, maxNodes, allowBreakables, requireGoalEdge,
        blockedEdges)
    local cell, start = getCell(), bear and bear:getSquare()
    if not cell or not start or start:getZ() ~= goalZ then
        return nil, "invalid_start"
    end
    local sx, sy = start:getX(), start:getY()
    local gx, gy = math.floor(goalX), math.floor(goalY)
    if math.abs(gx - sx) > BearMod.Pathing.ROAM_PATH_RADIUS
            or math.abs(gy - sy) > BearMod.Pathing.ROAM_PATH_RADIUS then
        return nil, "outside_radius"
    end

    local goalKeys, hasApproachGoal
    if approachRadius and approachRadius > 0 then
        goalKeys = {}
        local goalSquare = cell:getGridSquare(gx, gy, goalZ)
        for ox = -approachRadius, approachRadius do
            for oy = -approachRadius, approachRadius do
                if math.abs(ox) + math.abs(oy) == approachRadius then
                    local cx, cy = gx + ox, gy + oy
                    local candidate = cell:getGridSquare(cx, cy, goalZ)
                    if candidate and not candidate:isWaterSquare()
                            and not BearMod.Navigation.squareCenterBlocked(candidate)
                            and not BearMod.Navigation.footprintBlocked(
                                cx + 0.5, cy + 0.5, goalZ)
                            and (requireGoalEdge == false
                                or (goalSquare
                                    and not BearMod.Navigation.edgeBlocked(
                                        candidate, goalSquare))) then
                        goalKeys[BearMod.Pathing.key(cx, cy)] = true
                        hasApproachGoal = true
                    end
                end
            end
        end
        if not hasApproachGoal then
            return nil, "no_approach_square"
        end
    end

    local startKey = BearMod.Pathing.key(sx, sy)
    local open = {}
    BearMod.Pathing.heapPush(open, {
        x = sx, y = sy, key = startKey, g = 0,
        f = math.max(math.abs(gx - sx), math.abs(gy - sy)),
    })
    return {
        sx = sx, sy = sy, gx = gx, gy = gy, z = goalZ,
        goalKey = BearMod.Pathing.key(gx, gy),
        goalKeys = goalKeys,
        approachRadius = approachRadius,
        allowBreakables = allowBreakables,
        blockedEdges = blockedEdges,
        open = open,
        bestG = { [startKey] = 0 },
        parent = {},
        closed = {},
        expanded = 0,
        nodeLimit = maxNodes or BearMod.Pathing.ROAM_PATH_MAX_NODES,
        slices = 0,
        elapsedMs = 0,
    }
end

-- Only opted-in food jobs retain a useful explored endpoint. No extra tile scan.
function BearMod.Pathing.considerFoodPartial(state, node)
    local options = state.foodPartial
    if not options then return end
    local dx, dy = node.x - state.sx, node.y - state.sy
    local distance2 = dx * dx + dy * dy
    local h = math.max(math.abs(state.gx-node.x), math.abs(state.gy-node.y))
    local startH = math.max(math.abs(state.gx-state.sx), math.abs(state.gy-state.sy))
    if distance2 < 9 or distance2 > 100 or node.g > 20 or h > startH + 4 then return end
    for _, point in ipairs(options.visited) do
        local vx, vy = node.x + 0.5-point.x, node.y + 0.5-point.y
        if vx*vx + vy*vy < 9 then return end
    end
    local score = h + node.g * 0.25
    if not state.foodPartialScore or score < state.foodPartialScore then
        state.foodPartialScore, state.foodPartialKey = score, node.key
    end
end

function BearMod.Pathing.foodPartialPath(state)
    if not state.foodPartialKey then return nil end
    local reverse, key = {}, state.foodPartialKey
    for i = 1, state.nodeLimit + 1 do
        if not key then break end
        local x, y = key:match("^(-?%d+):(-?%d+)$")
        if not x then return nil end
        reverse[#reverse+1] = {x=tonumber(x)+0.5, y=tonumber(y)+0.5, z=state.z}
        if key == BearMod.Pathing.key(state.sx, state.sy) then
            local path = {_foodPartial=true}
            for j = #reverse, 1, -1 do path[#path+1] = reverse[j] end
            return path
        end
        key = state.parent[key]
    end
    return nil
end

function BearMod.Pathing.resumeIncremental(state, maxElapsedMs)
    if not state then return nil, "invalid_state" end
    local cell = getCell()
    if not cell then return nil, "no_cell" end
    local sliceStartedAt = getTimestampMs()
    local timeLimit = math.max(1, tonumber(maxElapsedMs) or 4)
    state.slices = (state.slices or 0) + 1

    while #state.open > 0 and state.expanded < state.nodeLimit do
        -- Check only between complete node expansions. This may exceed the
        -- nominal slice slightly, but no neighbour list is discarded halfway.
        if getTimestampMs() - sliceStartedAt >= timeLimit then
            local elapsed = math.max(0, getTimestampMs() - sliceStartedAt)
            state.elapsedMs = (state.elapsedMs or 0) + elapsed
            return nil, "time_budget", state
        end
        local node = BearMod.Pathing.heapPop(state.open)
        if not state.closed[node.key] then
            state.closed[node.key] = true
            state.expanded = state.expanded + 1
            if state.foodPartial then BearMod.Pathing.considerFoodPartial(state, node) end
            if (state.goalKeys and state.goalKeys[node.key])
                    or (not state.goalKeys and node.key == state.goalKey) then
                local reverse, key = {}, node.key
                while key do
                    local px, py = key:match("^(-?%d+):(-?%d+)$")
                    reverse[#reverse + 1] = {
                        x = tonumber(px) + 0.5,
                        y = tonumber(py) + 0.5,
                        z = state.z,
                    }
                    key = state.parent[key]
                end
                local path = {}
                for i = #reverse, 1, -1 do
                    path[#path + 1] = reverse[i]
                end
                state.elapsedMs = (state.elapsedMs or 0)
                    + math.max(0, getTimestampMs() - sliceStartedAt)
                return path, "complete", state
            end
            local fromSquare = cell:getGridSquare(node.x, node.y, state.z)
            for i = 1, #BearMod.Pathing.ROAM_PATH_DIRS do
                local dir = BearMod.Pathing.ROAM_PATH_DIRS[i]
                local nx, ny = node.x + dir[1], node.y + dir[2]
                if math.abs(nx - state.sx) <= BearMod.Pathing.ROAM_PATH_RADIUS
                        and math.abs(ny - state.sy)
                            <= BearMod.Pathing.ROAM_PATH_RADIUS then
                    local key = BearMod.Pathing.key(nx, ny)
                    local edgeKey = BearMod.Pathing.edgeKey(
                        node.x, node.y, nx, ny)
                    if not state.closed[key]
                            and not (state.blockedEdges
                                and state.blockedEdges[edgeKey]) then
                        local sampleStart
                        if state.diagProfile then
                            state.diagChecks = (state.diagChecks or 0) + 1
                            if state.diagChecks % 16 == 1 then sampleStart = getTimestampMs() end
                        end
                        local clear, breakPenalty = BearMod.Pathing.stepClear(
                            cell, fromSquare, nx, ny, dir[1], dir[2], state.z,
                            state.allowBreakables)
                        if state.diagProfile then
                            if not clear then state.diagRejected = (state.diagRejected or 0) + 1 end
                            if sampleStart then
                                local sampleMs = getTimestampMs() - sampleStart
                                state.diagSamples = (state.diagSamples or 0) + 1
                                state.diagCheckMs = (state.diagCheckMs or 0) + sampleMs
                                state.diagCheckMaxMs = math.max(state.diagCheckMaxMs or 0, sampleMs)
                            end
                        end
                        if clear then
                            local g = node.g + dir[3] + (breakPenalty or 0)
                            if not state.bestG[key] or g < state.bestG[key] then
                                state.bestG[key], state.parent[key] = g, node.key
                                local h = math.max(
                                    math.abs(state.gx - nx),
                                    math.abs(state.gy - ny))
                                if state.approachRadius
                                        and state.approachRadius > 0 then
                                    h = math.max(0,
                                        h - state.approachRadius)
                                end
                                BearMod.Pathing.heapPush(state.open, {
                                    x = nx, y = ny, key = key,
                                    g = g, f = g + h,
                                })
                            end
                        end
                    end
                end
            end
        end
    end

    state.elapsedMs = (state.elapsedMs or 0)
        + math.max(0, getTimestampMs() - sliceStartedAt)
    if state.expanded >= state.nodeLimit then
        if state.foodPartial and #state.open > 0 then
            local partial = BearMod.Pathing.foodPartialPath(state)
            if partial then return partial, "partial", state end
        end
        return nil, "node_limit", state
    end
    return nil, "open_exhausted", state
end

-- One shared incremental-path queue for every ordinary bear route.  Callers
-- ask for a named slot repeatedly; PENDING preserves the same frontier across
-- ticks, READY returns the finished path once, and FAILED is cached briefly so
-- an unreachable destination cannot restart A* every update.  A single frame
-- budget is shared by every bear instead of granting each animal its own 4 ms.
BearMod.PathJobs = BearMod.PathJobs or {
    jobs = {},
    queue = {},
    cursor = 1,
    frame = 0,
    remainingMs = 4,
    frameBudgetMs = 4,
    sliceMs = 1,
    reservedLegacyMs = 1,
}

function BearMod.PathJobs.logForageCost(job, result, force)
    if job.slot ~= "forage" or not BearMod.isDebug("AI_STATE") then return end
    local now = getTimestampMs()
    if not force and now < (job.costLogAt or (job.createdAt + 2000)) then return end
    job.costLogAt = now + 2000
    local state = job.state or {}
    print(string.format(
        "BMPATHCOST id=%s slot=forage result=%s ageMs=%d frames=%d calls=%d maxGapFrames=%d initMs=%d computeMs=%d chargedMs=%d maxSliceMs=%d expanded=%d limit=%d open=%d checks=%d rejected=%d checkSamples=%d checkSampleMs=%d checkMaxMs=%d queue=%d remainingMs=%d sliceMs=%d",
        tostring(job.bear:getAnimalID()), result, now-job.createdAt,
        (BearMod.PathJobs.frame or 0)-(job.createdFrame or 0), job.costCalls or 0,
        math.max(job.costMaxGap or 0, (BearMod.PathJobs.frame or 0)-(job.costLastFrame or job.createdFrame or 0)),
        job.costInitMs or 0, job.costComputeMs or 0, job.costChargedMs or 0,
        job.costMaxSliceMs or 0, state.expanded or 0, state.nodeLimit or 0,
        #(state.open or {}), state.diagChecks or 0, state.diagRejected or 0,
        state.diagSamples or 0, state.diagCheckMs or 0, state.diagCheckMaxMs or 0,
        #(BearMod.PathJobs.queue or {}), BearMod.PathJobs.remainingMs or 0,
        BearMod.PathJobs.sliceMs or 1))
end

function BearMod.PathJobs.beginFrame()
    BearMod.PathJobs.frame = (BearMod.PathJobs.frame or 0) + 1
    BearMod.PathJobs.remainingMs = BearMod.PathJobs.frameBudgetMs or 4
    -- Budget is global, not per bear. Compensate for slower server ticks,
    -- without accumulating credits across pauses or long stalls.
    if isServer() then
        local now = getTimestampMs()
        local elapsed = BearMod.PathJobs.lastBudgetAt
            and now - BearMod.PathJobs.lastBudgetAt or 100
        BearMod.PathJobs.lastBudgetAt = now
        BearMod.PathJobs.remainingMs = math.min(12, math.max(4,
            4 * math.max(0, elapsed) / (1000 / 60)))
        if BearMod.isDebug("AI_STATE") and #BearMod.PathJobs.queue > 0
                and now >= (BearMod.PathJobs.nextBudgetLogAt or 0) then
            BearMod.PathJobs.nextBudgetLogAt = now + 5000
            print(string.format("BMPATHBUDGET side=server elapsedMs=%d budgetMs=%.2f capMs=12 queue=%d",
                elapsed, BearMod.PathJobs.remainingMs, #BearMod.PathJobs.queue))
        end
    end
    local compact = {}
    for i = 1, #(BearMod.PathJobs.queue or {}) do
        local job = BearMod.PathJobs.queue[i]
        if job and job.status == "PENDING" and job.owner
                and job.owner[job.slot] == job then
            compact[#compact + 1] = job
        elseif job and job.slot == "point" and job.status == "PENDING"
                and not job.diagDroppedLogged
                and BearMod.isDebug("AI_STATE") then
            job.diagDroppedLogged = true
            print(string.format(
                "BMPATHJOBDIAG id=%s slot=point event=queue_drop ownerMatch=%s ownerPresent=%s key=%s ageMs=%d",
                tostring(job.bear and job.bear:getAnimalID() or "nil"),
                tostring(job.owner and job.owner[job.slot] == job),
                tostring(job.owner ~= nil), tostring(job.key or "nil"),
                math.max(0, getTimestampMs() - (job.createdAt or getTimestampMs()))))
        end
    end
    BearMod.PathJobs.queue = compact
    if #compact == 0 then
        BearMod.PathJobs.cursor = 1
        return
    end
    BearMod.PathJobs.cursor = math.max(1,
        math.min(BearMod.PathJobs.cursor or 1, #compact))
    local idleVisits = 0
    -- Forest-retreat jobs still keep their specialised candidate wrappers.
    -- Reserve one shared millisecond for those callers until they finish
    -- migrating, preventing the ordinary queue from starving a retreat plan.
    -- Revisit pending jobs round-robin while the shared budget remains.
    -- A complete pass without a runnable job ends the loop immediately.
    while idleVisits < #compact and (BearMod.PathJobs.remainingMs or 0)
            > (BearMod.PathJobs.reservedLegacyMs or 1) do
        if BearMod.PathJobs.cursor > #compact then BearMod.PathJobs.cursor = 1 end
        local job = compact[BearMod.PathJobs.cursor]
        BearMod.PathJobs.cursor = BearMod.PathJobs.cursor + 1
        if job.status == "PENDING" and job.owner
                and job.owner[job.slot] == job then
            idleVisits = 0
            local remainingBefore = BearMod.PathJobs.remainingMs
            local started = getTimestampMs()
            BearMod.PathJobs.advance(job)
            -- resumeShared already charges its slice. Include initialisation
            -- and early returns without double-charging that slice. At least
            -- one unit is charged even below clock resolution, bounding retries.
            local charged = math.max(1, getTimestampMs() - started,
                remainingBefore - (BearMod.PathJobs.remainingMs or 0))
            BearMod.PathJobs.remainingMs = math.max(0, remainingBefore - charged)
        else
            idleVisits = idleVisits + 1
        end
    end
    if BearMod.isDebug("AI_STATE") then
        for i = 1, #compact do
            if compact[i].status == "PENDING" then
                BearMod.PathJobs.logForageCost(compact[i], "pending", false)
            end
        end
    end
end

function BearMod.PathJobs.owner(bear)
    if not bear then return nil end
    local id
    pcall(function() id = bear:getAnimalID() end)
    if id == nil then return nil end
    local owner = BearMod.PathJobs.jobs[id]
    if not owner then
        owner = {}
        BearMod.PathJobs.jobs[id] = owner
    end
    return owner
end

function BearMod.PathJobs.cancel(bear, slot)
    local owner = BearMod.PathJobs.owner(bear)
    if not owner then return end
    if slot then owner[slot] = nil else
        local id
        pcall(function() id = bear:getAnimalID() end)
        if id ~= nil then BearMod.PathJobs.jobs[id] = nil end
    end
end

function BearMod.PathJobs.cancelAI(ai, slot)
    local id = ai and ai.pathJobOwnerId
    local owner = id ~= nil and BearMod.PathJobs.jobs[id] or nil
    if not owner then return end
    if slot then
        local cancelled = owner[slot]
        if slot == "point" and cancelled
                and BearMod.isDebug("AI_STATE") then
            print(string.format(
                "BMPATHJOBDIAG id=%s slot=point event=cancel status=%s key=%s aiState=%s ageMs=%d",
                tostring(id), tostring(cancelled.status or "nil"),
                tostring(cancelled.key or "nil"),
                tostring(ai and ai.state or "nil"),
                math.max(0, getTimestampMs()
                    - (cancelled.createdAt or getTimestampMs()))))
        end
        owner[slot] = nil
    else
        BearMod.PathJobs.jobs[id] = nil
    end
end

function BearMod.Pathing.blockedSignature(blockedEdges)
    if not blockedEdges then return "none" end
    local keys = {}
    for key, blocked in pairs(blockedEdges) do
        if blocked then keys[#keys + 1] = tostring(key) end
    end
    table.sort(keys)
    return #keys > 0 and table.concat(keys, ",") or "none"
end

function BearMod.PathJobs.key(goalX, goalY, goalZ, minRadius, maxRadius,
        maxNodes, allowBreakables, requireGoalEdge, blockedEdges)
    return table.concat({
        tostring(math.floor((tonumber(goalX) or 0) * 10 + 0.5)),
        tostring(math.floor((tonumber(goalY) or 0) * 10 + 0.5)),
        tostring(math.floor(tonumber(goalZ) or 0)),
        tostring(minRadius or 0), tostring(maxRadius or minRadius or 0),
        tostring(maxNodes or BearMod.Pathing.ROAM_PATH_MAX_NODES),
        allowBreakables == false and "none"
            or string.format("%.2f", tonumber(allowBreakables)
                or BearMod.Pathing.BREAKABLE_STEP_PENALTY),
        requireGoalEdge == false and "0" or "1",
        BearMod.Pathing.blockedSignature(blockedEdges),
    }, ":")
end

function BearMod.PathJobs.request(bear, slot, goalX, goalY, goalZ, options)
    options = options or {}
    local owner = BearMod.PathJobs.owner(bear)
    if not owner then return nil, "FAILED", "invalid_owner" end
    if options.ai then
        pcall(function() options.ai.pathJobOwnerId = bear:getAnimalID() end)
    end
    local minRadius = math.max(0, math.floor(tonumber(options.minRadius) or 0))
    local maxRadius = math.max(minRadius,
        math.floor(tonumber(options.maxRadius) or minRadius))
    local key = BearMod.PathJobs.key(goalX, goalY, goalZ, minRadius,
        maxRadius, options.maxNodes, options.allowBreakables,
        options.requireGoalEdge, options.blockedEdges)
    local job = owner[slot]
    local now = getTimestampMs()
    if job and job.key ~= key then
        if slot == "point" and BearMod.isDebug("AI_STATE") then
            print(string.format(
                "BMPATHJOBDIAG id=%s slot=point event=replace oldStatus=%s oldKey=%s newKey=%s",
                tostring(bear:getAnimalID()),
                tostring(job.status or "nil"), tostring(job.key or "nil"),
                tostring(key)))
        end
        owner[slot], job = nil, nil
    elseif job and job.status == "FAILED" then
        if now < (job.retryAt or 0) then
            return nil, "FAILED", job.reason
        end
        owner[slot], job = nil, nil
    end
    if not job then
        job = {
            key = key, status = "PENDING", radius = minRadius,
            minRadius = minRadius, maxRadius = maxRadius,
            goalX = goalX, goalY = goalY, goalZ = goalZ,
            maxNodes = options.maxNodes,
            foodPartial = slot == "forage" and options.foodPartial or nil,
            allowBreakables = options.allowBreakables,
            blockedEdges = options.blockedEdges,
            requireGoalEdge = options.requireGoalEdge,
            retryMs = math.max(100, tonumber(options.retryMs) or 1000),
            bear = bear, owner = owner, slot = slot,
            createdAt = now,
            createdFrame = BearMod.PathJobs.frame or 0,
            diagLastFrame = BearMod.PathJobs.frame or 0,
        }
        owner[slot] = job
        BearMod.PathJobs.queue[#BearMod.PathJobs.queue + 1] = job
        if slot == "point" and BearMod.isDebug("AI_STATE") then
            print(string.format(
                "BMPATHJOBDIAG id=%s slot=point event=enqueue key=%s goal=%.3f,%.3f,%d radius=%d-%d queue=%d frame=%d",
                tostring(bear:getAnimalID()), tostring(key),
                tonumber(goalX) or -1, tonumber(goalY) or -1,
                math.floor(tonumber(goalZ) or 0), minRadius, maxRadius,
                #(BearMod.PathJobs.queue or {}),
                BearMod.PathJobs.frame or 0))
        end
    end
    if job.status == "READY" then
        owner[slot] = nil
        return job.path, "READY", nil, job.radius
    end
    return nil, "PENDING"
end

function BearMod.PathJobs.advance(job)
    if not job or job.status ~= "PENDING" then return end
    if BearMod.Retirement.pauseAI(job.bear) then
        job.status, job.reason = "CANCELLED", "retirement_probe_unloaded"
        return
    end
    local profile = job.slot == "forage" and BearMod.isDebug("AI_STATE")
    local costStarted = profile and getTimestampMs()
    if profile then
        local frame = BearMod.PathJobs.frame or 0
        job.costCalls = (job.costCalls or 0) + 1
        job.costMaxGap = math.max(job.costMaxGap or 0, frame-(job.costLastFrame or job.createdFrame or frame))
        job.costLastFrame = frame
    end
    if not job.state then
        job.state, job.reason = BearMod.Pathing.beginIncremental(job.bear,
            job.goalX, job.goalY, job.goalZ,
            job.radius > 0 and job.radius or nil,
            job.maxNodes, job.allowBreakables, job.requireGoalEdge,
            job.blockedEdges)
        if job.state then job.state.foodPartial = job.foodPartial end
        if profile then
            job.costInitMs = (job.costInitMs or 0) + getTimestampMs()-costStarted
            if job.state then job.state.diagProfile = true end
        end
        if job.slot == "point" and BearMod.isDebug("AI_STATE") then
            print(string.format(
                "BMPATHJOBDIAG id=%s slot=point event=begin result=%s reason=%s radius=%d frame=%d",
                tostring(job.bear:getAnimalID()),
                job.state and "ready" or "failed",
                tostring(job.reason or "none"), job.radius or 0,
                BearMod.PathJobs.frame or 0))
        end
        if not job.state then
            if job.radius < job.maxRadius then
                job.radius = job.radius + 1
                job.reason = nil
                return
            end
            job.status = "FAILED"
            job.retryAt = getTimestampMs() + job.retryMs
            BearMod.PathJobs.logForageCost(job, job.reason or "init_failed", true)
            return
        end
    end
    local resumeStarted = profile and getTimestampMs()
    local remainingBefore = profile and BearMod.PathJobs.remainingMs
    local path, result, state = BearMod.PathJobs.resumeShared(job.state)
    job.state = state or job.state
    if profile then
        local elapsed = getTimestampMs()-resumeStarted
        job.costComputeMs = (job.costComputeMs or 0)+elapsed
        job.costMaxSliceMs = math.max(job.costMaxSliceMs or 0, elapsed)
        job.costChargedMs = (job.costChargedMs or 0)+remainingBefore-BearMod.PathJobs.remainingMs
        if result ~= "time_budget" then BearMod.PathJobs.logForageCost(job, result or "failed", true) end
    end
    if result == "complete" or result == "partial" then
        job.path, job.status, job.state = path, "READY", nil
        if BearMod.isDebug("AI_STATE") then
            print(string.format(
                "BMPATHJOB id=%s slot=%s result=ready nodes=%d radius=%d",
                tostring(job.bear:getAnimalID()), tostring(job.slot),
                path and #path or 0, job.radius or 0))
        end
        return
    end
    if result == "time_budget" then
        if job.slot == "point" and BearMod.isDebug("AI_STATE")
                and (BearMod.PathJobs.frame or 0)
                    - (job.diagLastFrame or 0) >= 120 then
            job.diagLastFrame = BearMod.PathJobs.frame or 0
            print(string.format(
                "BMPATHJOBDIAG id=%s slot=point event=progress expanded=%d open=%d radius=%d ageMs=%d queue=%d remainingMs=%d frame=%d",
                tostring(job.bear:getAnimalID()),
                job.state and (job.state.expanded or 0) or 0,
                job.state and #(job.state.open or {}) or 0,
                job.radius or 0,
                math.max(0, getTimestampMs()
                    - (job.createdAt or getTimestampMs())),
                #(BearMod.PathJobs.queue or {}),
                BearMod.PathJobs.remainingMs or 0,
                BearMod.PathJobs.frame or 0))
        end
        return
    end
    job.reason, job.state = result or "path_failed", nil
    if job.radius < job.maxRadius then
        job.radius = job.radius + 1
        return
    end
    job.status = "FAILED"
    job.retryAt = getTimestampMs() + job.retryMs
    if BearMod.isDebug("AI_STATE") then
        print(string.format(
            "BMPATHJOB id=%s slot=%s result=failed reason=%s radius=%d",
            tostring(job.bear:getAnimalID()), tostring(job.slot),
            tostring(job.reason), job.radius or 0))
    end
end

function BearMod.PathJobs.resumeShared(state)
    if not state then return nil, "invalid_state", state end
    if (BearMod.PathJobs.remainingMs or 0) <= 0 then
        return nil, "time_budget", state
    end
    local slice = math.max(1, math.min(BearMod.PathJobs.sliceMs or 1,
        BearMod.PathJobs.remainingMs or 1))
    local started = getTimestampMs()
    local path, result, resumed = BearMod.Pathing.resumeIncremental(state, slice)
    local elapsed = math.max(1, getTimestampMs() - started)
    BearMod.PathJobs.remainingMs = math.max(0,
        (BearMod.PathJobs.remainingMs or 0) - elapsed)
    return path, result, resumed
end

function BearMod.Pathing.clearPursuit(ai)
    if not ai then return end
    BearMod.PathJobs.cancelAI(ai, "pursuit")
    ai.pursuitRoute = nil
    ai.pursuitPath, ai.pursuitPathIndex = nil, nil
    ai.pursuitPathX, ai.pursuitPathY, ai.pursuitPathZ = nil, nil, nil
    ai.pursuitPathFailure = nil
    ai.pursuitPlanning = nil
    ai.pursuitPlanningSince = nil
    ai.pursuitRetryAt, ai.pursuitStartedAt = nil, nil
    ai.pursuitLastMoveAt, ai.pursuitLastX, ai.pursuitLastY = nil, nil, nil
    ai.pursuitBlockedEdges, ai.pursuitExecutionFailures = nil, nil
    ai.pursuitRecovering = nil
    ai.pursuitRecoveryX, ai.pursuitRecoveryY = nil, nil
    ai.pursuitRecoveryZ = nil
    ai.pursuitRecoveryStartedAt = nil
    ai.pursuitRecoveryCorrection = nil
    ai.pursuitReason = nil
    BearMod.clearUnresolvedFootprint(ai)
end

function BearMod.Pathing.requestPursuit(ai, bear, target, now, reason)
    if not ai or not bear or not target or ai.pursuitRoute then return false end
    ai.pursuitRoute = true
    ai.pursuitStartedAt = now
    ai.pursuitLastMoveAt = now
    ai.pursuitLastX, ai.pursuitLastY = bear:getX(), bear:getY()
    ai.pursuitRetryAt = 0
    ai.pursuitBlockedEdges = {}
    ai.pursuitExecutionFailures = 0
    ai.pursuitReason = reason
    ai.runStartedAt = nil
    ai.chargeDirX, ai.chargeDirY = nil, nil
    bear:setVariable("animalRunning", false)
    bear:setVariable("bearChase", false)
    bear:setVariable("bearWalk", true)
    print(string.format("BMPURSUIT id=%s phase=start state=%s reason=%s target=%s",
        tostring(bear:getAnimalID()), tostring(ai.state), tostring(reason),
        debugTargetName(target)))
    return true
end

function BearMod.Pathing.pursuitRunwayClear(bear, target)
    if not bear or not target or not hasClearAttackLine(bear, target) then return false end
    local dx, dy = target:getX() - bear:getX(), target:getY() - bear:getY()
    local distance = math.sqrt(dx * dx + dy * dy)
    if distance <= STAND_ATTACK_START_DIST then return true end
    if distance <= 0.0001 then return true end
    dx, dy = dx / distance, dy / distance
    local required = math.min(BearMod.Pathing.PURSUIT_RUNWAY, distance)
    local fromX, fromY = bear:getX(), bear:getY()
    local travelled = 0
    while travelled < required do
        local advance = math.min(0.5, required - travelled)
        local nx, ny = fromX + dx * advance, fromY + dy * advance
        local square = BearMod.Navigation.safeStepSquares(fromX, fromY, nx, ny,
            math.floor(bear:getZ()))
        if not square or square:isWaterSquare() then return false end
        fromX, fromY = nx, ny
        travelled = travelled + advance
    end
    return true
end

function BearMod.Pathing.followPursuit(bear, ai, running, stepSize)
    local path, index = ai.pursuitPath, ai.pursuitPathIndex or 2
    if not path then return false, 0, nil end
    if not path[index] then
        ai.pursuitPath, ai.pursuitPathIndex = nil, nil
        ai.pursuitRetryAt = BearMod.Clock.now() + BearMod.Pathing.PURSUIT_REPLAN_MS
        return false, 0, nil
    end
    local arrival = 0.08
    local node, dx, dy, distance
    while path[index] do
        node = path[index]
        dx, dy = node.x - bear:getX(), node.y - bear:getY()
        distance = math.sqrt(dx * dx + dy * dy)
        if distance > arrival + MANUAL_MOVE_EPSILON then break end
        index = index + 1
        ai.pursuitPathIndex = index
    end
    if not path[index] then
        ai.pursuitPath, ai.pursuitPathIndex = nil, nil
        ai.pursuitRetryAt = BearMod.Clock.now() + BearMod.Pathing.PURSUIT_REPLAN_MS
        return false, 0, nil
    end
    local locomotionStep = BearMod.scaledMoveStep(stepSize
        or (running == true and RUN_STEP or WALK_STEP))
    local moved, moveResult = glideDirection(bear, dx / distance, dy / distance,
        math.min(locomotionStep, distance - arrival), running == true)
    if not moved then
        local previous = path[math.max(1, index - 1)]
        local failedEdge = BearMod.Pathing.edgeKey(
            previous and previous.x or bear:getX(),
            previous and previous.y or bear:getY(), node.x, node.y)
        ai.pursuitBlockedEdges = ai.pursuitBlockedEdges or {}
        ai.pursuitBlockedEdges[failedEdge] = true
        if ai.state == "RETREAT" then
            BearMod.Retreat.rememberExecutionEdge(ai, failedEdge)
        end
        ai.pursuitExecutionFailures =
            (tonumber(ai.pursuitExecutionFailures) or 0) + 1
        BearMod.PathJobs.cancelAI(ai, "pursuit")
        ai.pursuitPath, ai.pursuitPathIndex = nil, nil
        ai.pursuitPathX, ai.pursuitPathY, ai.pursuitPathZ = nil, nil, nil
        ai.pursuitRetryAt = BearMod.Clock.now() + BearMod.Pathing.PURSUIT_REPLAN_MS
        if BearMod.isDebug("AI_STATE") then
            print(string.format(
                "BMPURSUIT id=%s phase=step_blocked edge=%s failures=%d result=%s",
                tostring(bear:getAnimalID()), tostring(failedEdge),
                ai.pursuitExecutionFailures, tostring(moveResult or "blocked")))
        end
    end
    return moved, distance, moveResult
end

function BearMod.Pathing.recoveryBoundaryBlocked(fromSquare, toSquare)
    if not fromSquare or not toSquare then return true end
    if fromSquare == toSquare then return false end
    local blocked = false
    pcall(function()
        blocked = fromSquare:isWallTo(toSquare) or toSquare:isWallTo(fromSquare)
            or fromSquare:isWindowTo(toSquare) or toSquare:isWindowTo(fromSquare)
        if blocked then return end
        local door = fromSquare:getDoorTo(toSquare) or toSquare:getDoorTo(fromSquare)
        if door and not door:IsOpen() then blocked = true; return end
        local ax, ay = fromSquare:getX(), fromSquare:getY()
        local bx, by = toSquare:getX(), toSquare:getY()
        local hop
        if by == ay and bx == ax + 1 then hop = toSquare:getHoppable(false)
        elseif by == ay and bx == ax - 1 then hop = fromSquare:getHoppable(false)
        elseif bx == ax and by == ay + 1 then hop = toSquare:getHoppable(true)
        elseif bx == ax and by == ay - 1 then hop = fromSquare:getHoppable(true) end
        if hop and hop:isHoppable() then blocked = true end
    end)
    return blocked
end

function BearMod.Pathing.recoveryLineClear(bear, goalX, goalY, goalZ)
    local cell = getCell()
    local start = bear and bear:getSquare()
    if not cell or not start or start:getZ() ~= goalZ then return false end
    local dx, dy = goalX - bear:getX(), goalY - bear:getY()
    local distance = math.sqrt(dx * dx + dy * dy)
    local pieces = math.max(1, math.ceil(distance / 0.25))
    local previous = start
    for piece = 1, pieces do
        local ratio = piece / pieces
        local square = cell:getGridSquare(
            math.floor(bear:getX() + dx * ratio),
            math.floor(bear:getY() + dy * ratio), goalZ)
        if not square or square:isWaterSquare() then return false end
        if square ~= previous then
            local px, py = previous:getX(), previous:getY()
            local sx, sy = square:getX(), square:getY()
            if px ~= sx and py ~= sy then
                local viaX = cell:getGridSquare(sx, py, goalZ)
                local viaY = cell:getGridSquare(px, sy, goalZ)
                local xClear = viaX
                    and not BearMod.Pathing.recoveryBoundaryBlocked(previous, viaX)
                    and not BearMod.Pathing.recoveryBoundaryBlocked(viaX, square)
                local yClear = viaY
                    and not BearMod.Pathing.recoveryBoundaryBlocked(previous, viaY)
                    and not BearMod.Pathing.recoveryBoundaryBlocked(viaY, square)
                if not xClear and not yClear then return false end
            elseif BearMod.Pathing.recoveryBoundaryBlocked(previous, square) then
                return false
            end
        end
        previous = square
    end
    return true
end

function BearMod.Pathing.findLocalPursuitRecovery(bear, ai, deadline)
    if not bear then return nil end
    local bx, by, bz = bear:getX(), bear:getY(), math.floor(bear:getZ())
    local target = ai and ai.target
    local awayX, awayY = 0, 0
    if target and target.getX and target:getSquare()
            and math.floor(target:getZ()) == bz then
        awayX, awayY = bx - target:getX(), by - target:getY()
    elseif ai and ai.movement then
        awayX = -(tonumber(ai.movement.headingX) or 0)
        awayY = -(tonumber(ai.movement.headingY) or 0)
    end
    local awayLength = math.sqrt(awayX * awayX + awayY * awayY)
    if awayLength > 0.0001 then
        awayX, awayY = awayX / awayLength, awayY / awayLength
    end
    local directions = {
        { 1, 0 }, { 0.924, 0.383 }, { 0.707, 0.707 }, { 0.383, 0.924 },
        { 0, 1 }, { -0.383, 0.924 }, { -0.707, 0.707 }, { -0.924, 0.383 },
        { -1, 0 }, { -0.924, -0.383 }, { -0.707, -0.707 }, { -0.383, -0.924 },
        { 0, -1 }, { 0.383, -0.924 }, { 0.707, -0.707 }, { 0.924, -0.383 },
    }
    local radii = { 0.45, 0.70, 0.95, 1.20, 1.45 }
    local best, bestScore
    local cell = getCell()
    for _, radius in ipairs(radii) do
        for _, direction in ipairs(directions) do
            if deadline and getTimestampMs() >= deadline then return best end
            local candidateX = bx + direction[1] * radius
            local candidateY = by + direction[2] * radius
            candidateX, candidateY = BearMod.Navigation.storageXY(candidateX, candidateY)
            local square = cell and cell:getGridSquare(
                math.floor(candidateX), math.floor(candidateY), bz)
            if square and not square:isWaterSquare()
                    and not BearMod.Navigation.footprintBlocked(
                        candidateX, candidateY, bz)
                    and BearMod.Pathing.recoveryLineClear(
                        bear, candidateX, candidateY, bz)
                    and (BearMod.Navigation.footprintBlocked(bx, by, bz)
                        or BearMod.Navigation.safeStepSquares(
                            bx, by, candidateX, candidateY, bz)) then
                local alignment = direction[1] * awayX + direction[2] * awayY
                local score = radius + (1 - alignment) * 0.35
                if not bestScore or score < bestScore then
                    bestScore = score
                    best = { x = candidateX, y = candidateY, z = bz }
                end
            end
        end
        -- Prefer the nearest viable ring; angular preference only chooses a
        -- point within that ring and cannot produce a large visible jump.
        if best then break end
    end
    return best
end

function BearMod.Pathing.beginPursuitRecovery(bear, ai, now)
    -- Pursuit already counted repeated execution failures before this call.
    return BearMod.Pathing.tryLocalEscape(bear, ai, now, nil, nil, true)
end

-- Called only after an actual blocked movement request, never by a passive
-- stationary-position timer. Keep all behavior goals and failure memories.
function BearMod.Pathing.tryLocalEscape(bear, ai, now, dirX, dirY, confirmedBlocked)
    if not bear or not ai then return false end
    local id = bear:getAnimalID()
    if BearMod.Attacks[id] or BearMod.HitStaggers[id]
            or BearMod.ObstacleStrikes[id] or ai.collision then return false end
    local bx, by = bear:getX(), bear:getY()
    local escape = ai.localEscape
    if not escape or (bx - escape.x)^2 + (by - escape.y)^2 > 25 then
        escape = { x = bx, y = by, count = 0, blocked = 0, retryAt = 0 }
        ai.localEscape = escape
    end
    -- Two corrections per local area, shared across state/target changes.
    -- Changing crop, search target or route must not reset this limit.
    if escape.count >= 2 or now < escape.retryAt then return false end
    if now - (escape.lastBlockedAt or now) > 1500 then escape.blocked = 0 end
    escape.lastBlockedAt = now
    escape.blocked = escape.blocked + 1
    if escape.blocked < 3 and not confirmedBlocked then return false end
    escape.blocked = 0
    escape.retryAt = now + 3000
    if ai.movement and dirX and dirY then
        ai.movement.headingX, ai.movement.headingY = dirX, dirY
    end
    local fallback = BearMod.Pathing.findLocalPursuitRecovery(
        bear, ai, getTimestampMs() + 2)
    if not fallback then
        if BearMod.isDebug("AI_STATE") then
            print(string.format(
                "BMESCAPE id=%s state=%s result=no_safe_point_or_budget pos=%.3f,%.3f",
                tostring(id), tostring(ai.state), bx, by))
        end
        return false
    end
    local recoveryX, recoveryY, recoveryZ = fallback.x, fallback.y, fallback.z
    local dx = recoveryX - bx
    local dy = recoveryY - by
    if dx * dx + dy * dy < 0.0025 then return false end
    local square = getCell():getGridSquare(
        math.floor(recoveryX), math.floor(recoveryY), recoveryZ)
    if not square then return false end
    bear:stopAllMovementNow()
    bear:getBehavior():setBlockMovement(true)
    bear:setX(recoveryX)
    bear:setY(recoveryY)
    bear:setNextX(recoveryX)
    bear:setNextY(recoveryY)
    bear:setCurrent(square)
    escape.count = escape.count + 1
    if confirmedBlocked then
        ai.pursuitExecutionFailures = 0
        ai.pursuitLastMoveX, ai.pursuitLastMoveY = recoveryX, recoveryY
        ai.pursuitLastMoveAt = now
    end
    bear:setVariable("animalRunning", false)
    bear:setVariable("bearChase", false)
    bear:setVariable("bearWalk", false)
    BearMod.Movement.record(bear, "WALK", BearMod.Movement.Result.MOVED,
        dx, dy, "local_escape")
    -- Do not discard goals or route bookkeeping in the middle of a caller.
    -- The next normal movement validates its segment from this new position;
    -- existing blocked-edge/repath handling remains responsible for routing.
    if BearMod.isDebug("AI_STATE") then
        print(string.format(
            "BMESCAPE id=%s state=%s result=corrected attempt=%d from=%.3f,%.3f to=%.3f,%.3f",
            tostring(id), tostring(ai.state), escape.count, bx, by,
            recoveryX, recoveryY))
    end
    return true
end

function BearMod.Retreat.nearbyHostilePressure(bear, attacker)
    local count = 0
    local radiusSq = 8 * 8
    local players = getOnlinePlayers and getOnlinePlayers()
    if players then
        for i = 0, players:size() - 1 do
            local player = players:get(i)
            if player and player ~= attacker and not player:isDead()
                    and math.floor(player:getZ()) == math.floor(bear:getZ()) then
                local dx, dy = player:getX() - bear:getX(),
                    player:getY() - bear:getY()
                if dx * dx + dy * dy <= radiusSq then count = count + 1 end
            end
        end
    elseif getPlayer then
        local player = getPlayer()
        if player and player ~= attacker and not player:isDead()
                and math.floor(player:getZ()) == math.floor(bear:getZ()) then
            local dx, dy = player:getX() - bear:getX(),
                player:getY() - bear:getY()
            if dx * dx + dy * dy <= radiusSq then count = count + 1 end
        end
    end
    local zombies = getCell() and getCell():getZombieList()
    if zombies then
        for i = 0, zombies:size() - 1 do
            local zombie = zombies:get(i)
            if zombie and not zombie:isDead()
                    and math.floor(zombie:getZ()) == math.floor(bear:getZ()) then
                local dx, dy = zombie:getX() - bear:getX(),
                    zombie:getY() - bear:getY()
                if dx * dx + dy * dy <= radiusSq then count = count + 1 end
            end
        end
    end
    return math.min(3, count)
end

BearMod.Retreat.ForestZoneCache = BearMod.Retreat.ForestZoneCache or {}

function BearMod.Retreat.awayVector(bear, threat)
    local sourceX, sourceY = bear:getX() - 1, bear:getY()
    if threat and threat.getSquare and threat:getSquare() then
        sourceX, sourceY = threat:getX(), threat:getY()
    end
    local x, y = bear:getX() - sourceX, bear:getY() - sourceY
    local length = math.sqrt(x * x + y * y)
    if length <= 0.001 then
        local forward = bear:getForwardDirection()
        x = -(forward and forward:getX() or 1)
        y = -(forward and forward:getY() or 0)
        length = math.sqrt(x * x + y * y)
    end
    return x / math.max(0.001, length), y / math.max(0.001, length)
end

function BearMod.Retreat.zoneType(zone)
    local value = ""
    pcall(function() value = tostring(zone:getType() or "") end)
    return value
end

function BearMod.Retreat.isForestType(zoneType)
    return string.find(string.lower(zoneType or ""), "forest", 1, true)
        ~= nil
end

function BearMod.Retreat.queryForestZones(bear, now)
    if not bear then return {} end
    local cfg = BearMod.RETREAT or {}
    local radius = math.max(20, tonumber(cfg.forestSearchRadius) or 60)
    local sectorSize = 20
    local queryRadius = radius + sectorSize
    local z = math.floor(bear:getZ())
    local key = tostring(math.floor(bear:getX() / sectorSize)) .. ":"
        .. tostring(math.floor(bear:getY() / sectorSize)) .. ":" .. tostring(z)
    local cached = BearMod.Retreat.ForestZoneCache[key]
    if cached and now < (cached.expiresAt or 0) then return cached.zones end

    local zones, grid
    pcall(function()
        grid = getWorld():getMetaGrid()
        zones = grid:getZonesIntersecting(
            math.floor(bear:getX() - queryRadius),
            math.floor(bear:getY() - queryRadius), z,
            math.floor(queryRadius * 2 + 1),
            math.floor(queryRadius * 2 + 1))
    end)
    local results = {}
    if zones then
        for i = 0, zones:size() - 1 do
            local zone = zones:get(i)
            local zoneType = zone and BearMod.Retreat.zoneType(zone) or ""
            if zone and BearMod.Retreat.isForestType(zoneType) then
                local x, y, width, height
                pcall(function()
                    x, y = zone:getX(), zone:getY()
                    width, height = zone:getWidth(), zone:getHeight()
                end)
                if x and y and width and height and width > 0 and height > 0 then
                    results[#results + 1] = {
                        zone = zone, type = zoneType,
                        x = x, y = y, width = width, height = height,
                    }
                end
            end
        end
    end
    BearMod.Retreat.ForestZoneCache[key] = {
        zones = results,
        expiresAt = now + math.max(5000,
            tonumber(cfg.forestZoneCacheMs) or 60000),
    }
    if DEBUG_AI_STATE or DEBUG_HEALTH then
        print(string.format(
            "BMRETREAT phase=forest_scan sector=%s searchRadius=%d queryRadius=%d metaForestZones=%d",
            key, radius, queryRadius, #results))
    end
    return results
end

function BearMod.Retreat.zoneContains(entry, x, y, z)
    local contains, checked = false, false
    if entry and entry.zone and entry.zone.contains then
        local ok, value = pcall(function()
            return entry.zone:contains(math.floor(x), math.floor(y), z)
        end)
        if ok then checked, contains = true, value == true end
    end
    if checked then return contains end
    return x >= entry.x and x < entry.x + entry.width
        and y >= entry.y and y < entry.y + entry.height
end

function BearMod.Retreat.pointInZone(entry, bear, awayX, awayY, margin)
    margin = math.max(1, math.min(tonumber(margin) or 4,
        math.floor((entry.width - 1) * 0.5),
        math.floor((entry.height - 1) * 0.5)))
    local minX, maxX = entry.x + margin,
        entry.x + entry.width - 1 - margin
    local minY, maxY = entry.y + margin,
        entry.y + entry.height - 1 - margin
    if minX > maxX then minX, maxX = entry.x, entry.x + entry.width - 1 end
    if minY > maxY then minY, maxY = entry.y, entry.y + entry.height - 1 end
    local radius = tonumber((BearMod.RETREAT or {}).forestSearchRadius) or 60
    local x = math.max(minX, math.min(maxX, bear:getX() + awayX * radius))
    local y = math.max(minY, math.min(maxY, bear:getY() + awayY * radius))
    local z = math.floor(bear:getZ())
    if BearMod.Retreat.zoneContains(entry, x, y, z) then
        return x + 0.5, y + 0.5
    end
    local centerX, centerY = entry.x + entry.width * 0.5,
        entry.y + entry.height * 0.5
    if BearMod.Retreat.zoneContains(entry, centerX, centerY, z) then
        return centerX, centerY
    end
    local location
    pcall(function()
        if Location and Location.new and entry.zone.pickRandomLocation then
            location = entry.zone:pickRandomLocation(Location.new())
        end
    end)
    if location then return location:getX() + 0.5, location:getY() + 0.5 end
    return nil, nil
end

function BearMod.Retreat.validatedPointInZone(entry, bear, awayX, awayY,
        margin, now)
    local baseX, baseY = BearMod.Retreat.pointInZone(
        entry, bear, awayX, awayY, margin)
    if not baseX or not baseY then return nil end
    local cfg = BearMod.RETREAT or {}
    local offset = math.max(4, tonumber(cfg.forestValidationOffset) or 12)
    local centerX, centerY = entry.x + entry.width * 0.5,
        entry.y + entry.height * 0.5
    local samples = {
        { baseX, baseY },
        { baseX - awayY * offset, baseY + awayX * offset },
        { baseX + awayY * offset, baseY - awayX * offset },
        { baseX + awayX * offset, baseY + awayY * offset },
        { baseX - awayX * offset, baseY - awayY * offset },
        { centerX, centerY },
    }
    local z, best, rejected = math.floor(bear:getZ()), nil, {}
    for i = 1, #samples do
        local x, y = samples[i][1], samples[i][2]
        if BearMod.Retreat.zoneContains(entry, x, y, z) then
            local habitat = BearMod.Habitat.inspectAt(x, y, z, nil, now)
            local square = getCell() and getCell():getGridSquare(
                math.floor(x), math.floor(y), z)
            if habitat.valid and square and not square:isWaterSquare()
                    and not BearMod.Navigation.squareCenterBlocked(square)
                    and not BearMod.Navigation.footprintBlocked(x, y, z) then
                local score = habitat.trees * 8 + habitat.vegetation
                    + habitat.naturalRatio * 20
                if not best or score > best.score then
                    best = { x = math.floor(x) + 0.5,
                        y = math.floor(y) + 0.5, habitat = habitat,
                        score = score }
                end
            else
                local reason = habitat.valid and "blocked" or habitat.reason
                rejected[reason] = (rejected[reason] or 0) + 1
            end
        else
            rejected.outside_zone = (rejected.outside_zone or 0) + 1
        end
    end
    return best, rejected
end

function BearMod.Retreat.findForestDestination(bear, threat, now)
    local indexed, indexCovered = BearMod.WorldForest.findDestination(
        bear, threat, now)
    if indexed then return indexed end
    -- Inside the indexed vanilla world, no matching bit means there is no
    -- nearby map-defined forest. Do not fall back to broad metazones, which
    -- may paint roads and residential yards as forest.
    if indexCovered then return nil end
    local awayX, awayY = BearMod.Retreat.awayVector(bear, threat)
    local cfg = BearMod.RETREAT or {}
    local radius = math.max(20, tonumber(cfg.forestSearchRadius) or 60)
    local minimumDistance = math.max(1,
        tonumber(cfg.forestMinimumRetreatDistance) or 50)
    local bestForward, bestAny, zoneCandidates = nil, nil, {}
    for _, entry in ipairs(BearMod.Retreat.queryForestZones(bear, now)) do
        local x, y = BearMod.Retreat.pointInZone(
            entry, bear, awayX, awayY, cfg.forestInteriorMargin)
        if x and y then
            local dx, dy = x - bear:getX(), y - bear:getY()
            local distance = math.sqrt(dx * dx + dy * dy)
            local rejected = BearMod.WorldForest.isRejected
                and BearMod.WorldForest.isRejected(bear,
                    { x = x, y = y }, now)
            if distance <= radius + 12 and distance >= minimumDistance
                    and not rejected then
                local direction = (dx * awayX + dy * awayY)
                    / math.max(0.001, distance)
                zoneCandidates[#zoneCandidates + 1] = {
                    entry = entry, direction = direction, distance = distance,
                    preliminaryScore = direction * 180 - distance * 2,
                }
            end
        end
    end
    table.sort(zoneCandidates, function(left, right)
        return left.preliminaryScore > right.preliminaryScore
    end)
    local limit = math.min(#zoneCandidates,
        math.max(1, tonumber(cfg.forestValidationZoneLimit) or 10))
    local validatedCount, rejected = 0, {}
    for i = 1, limit do
        local zoneCandidate = zoneCandidates[i]
        local point, zoneRejected = BearMod.Retreat.validatedPointInZone(
            zoneCandidate.entry, bear, awayX, awayY,
            cfg.forestInteriorMargin, now)
        for reason, count in pairs(zoneRejected or {}) do
            rejected[reason] = (rejected[reason] or 0) + count
        end
        if point then
            validatedCount = validatedCount + 1
            local deep = string.find(string.lower(zoneCandidate.entry.type),
                "deepforest", 1, true) ~= nil
            local candidate = {
                x = point.x, y = point.y, z = math.floor(bear:getZ()),
                type = zoneCandidate.entry.type, forest = true,
                habitat = point.habitat,
                score = (deep and 2000 or 1000)
                    + zoneCandidate.direction * 180
                    - zoneCandidate.distance * 2 + point.score,
            }
            if not bestAny or candidate.score > bestAny.score then
                bestAny = candidate
            end
            if zoneCandidate.direction >= 0.10 and (not bestForward
                    or candidate.score > bestForward.score) then
                bestForward = candidate
            end
        end
    end
    if DEBUG_AI_STATE or DEBUG_HEALTH then
        local rejectionText = {}
        for reason, count in pairs(rejected) do
            rejectionText[#rejectionText + 1] = reason .. ":" .. tostring(count)
        end
        table.sort(rejectionText)
        print(string.format(
            "BMRETREAT phase=habitat_select metaCandidates=%d checked=%d valid=%d selected=%s goal=%.1f,%.1f trees=%s natural=%s rejected=%s",
            #zoneCandidates, limit, validatedCount,
            tostring((bestForward or bestAny)
                and (bestForward or bestAny).type or "directional"),
            (bestForward or bestAny) and (bestForward or bestAny).x or -1,
            (bestForward or bestAny) and (bestForward or bestAny).y or -1,
            tostring((bestForward or bestAny)
                and (bestForward or bestAny).habitat.trees or "-"),
            tostring((bestForward or bestAny)
                and string.format("%.2f",
                    (bestForward or bestAny).habitat.naturalRatio) or "-"),
            table.concat(rejectionText, ",")))
    end
    -- Never cross back through a live attacker merely because the only
    -- nearby forest happens to be behind it. Keep escaping directionally and
    -- search again from the next segment instead.
    if threat and threat.getSquare and threat:getSquare() then
        return bestForward
    end
    return bestForward or bestAny
end

BearMod.Retreat.RoutePlans = BearMod.Retreat.RoutePlans or {}
BearMod.Retreat.FailedAStarCandidates =
    BearMod.Retreat.FailedAStarCandidates or {}

function BearMod.Retreat.failedCandidateCache(bear, now)
    local id = bear and bear:getAnimalID()
    if not id then return nil end
    local cache = BearMod.Retreat.FailedAStarCandidates[id]
    if not cache then
        cache = {}
        BearMod.Retreat.FailedAStarCandidates[id] = cache
    end
    for key, expiresAt in pairs(cache) do
        if now >= expiresAt then cache[key] = nil end
    end
    return cache
end

function BearMod.Retreat.buildSegment(bear, threat, destination,
        startIndex, attemptLimit, plan)
    local startedAt = getTimestampMs()
    local cfg = BearMod.RETREAT or {}
    local awayX, awayY = BearMod.Retreat.awayVector(bear, threat)
    local dirX, dirY = awayX, awayY
    local guidance
    if destination then
        guidance = BearMod.LongRoute
            and BearMod.LongRoute.guidance(bear, destination) or nil
        if guidance and guidance.invalidDestination then
            return nil, 1, 0, "invalid_destination"
        end
        local guideX = guidance and guidance.x or destination.x
        local guideY = guidance and guidance.y or destination.y
        dirX, dirY = guideX - bear:getX(), guideY - bear:getY()
        local length = math.sqrt(dirX * dirX + dirY * dirY)
        if length > 0.001 then dirX, dirY = dirX / length, dirY / length
        else dirX, dirY = awayX, awayY end
    end
    local minimum = math.max(6, tonumber(cfg.segmentDistanceMin) or 10)
    local maximum = math.max(minimum, tonumber(cfg.segmentDistanceMax) or 18)
    local remaining = destination and math.sqrt(
        (destination.x - bear:getX()) ^ 2
        + (destination.y - bear:getY()) ^ 2) or maximum
    local navigatorGuide = guidance and (guidance.source == "road_graph"
        or guidance.source == "navigator")
    local guideDistance = guidance and math.sqrt(
        (guidance.x - bear:getX()) ^ 2
        + (guidance.y - bear:getY()) ^ 2) or remaining
    -- Ordinary escape segments remain long enough to preserve momentum. Near
    -- Navigator's final road point, however, forcing the regular ten-square
    -- minimum makes the bear overshoot the waypoint and oscillate across it.
    -- Clamp only Navigator-guided segments to the actual waypoint distance.
    local leadFloor = navigatorGuide and 1 or minimum
    local lead = math.max(leadFloor,
        math.min(maximum, remaining, guideDistance))
    -- Check the actual local guidance leg before inventing rotated fallback
    -- candidates. A missing road segment is not an obstacle to walk around.
    if destination and not BearMod.Retreat.segmentTerrainLoaded(bear,
            bear:getX() + dirX * math.min(lead, guideDistance),
            bear:getY() + dirY * math.min(lead, guideDistance),
            destination.z or bear:getZ()) then
        return nil, 1, 0, "terrain_pending"
    end
    local retreatAI = BearMod.AI[bear:getAnimalID()]
    local executionEdges = BearMod.Retreat.executionEdges(retreatAI)
    local distances
    if navigatorGuide then
        distances = {
            lead,
            math.max(1, lead * 0.75),
            math.max(1, lead * 0.5),
        }
    else
        distances = { lead, math.max(minimum, lead * 0.75), minimum }
    end
    local angles = { 0, 0.38, -0.38, 0.78, -0.78, 1.18, -1.18 }
    local candidates = {}
    local cell, z = getCell(), math.floor(bear:getZ())
    local missingTerrain = false
    -- Open forest remains the fast path: keep advancing directly toward the
    -- selected forest as the pre-gate implementation did. Physical entrance
    -- tracing is only a fallback after these ordinary segments truly fail.
    for d = 1, #distances do
        for a = 1, #angles do
            local cosine, sine = math.cos(angles[a]), math.sin(angles[a])
            local candidateX = dirX * cosine - dirY * sine
            local candidateY = dirX * sine + dirY * cosine
            local x = math.floor(bear:getX() + candidateX * distances[d])
            local y = math.floor(bear:getY() + candidateY * distances[d])
            local square = cell and cell:getGridSquare(x, y, z)
            if not square or not square:getChunk() then missingTerrain = true end
            if square and not square:isWaterSquare()
                    and not BearMod.Navigation.squareCenterBlocked(square)
                    and not BearMod.Navigation.footprintBlocked(
                        x + 0.5, y + 0.5, z) then
                local room
                pcall(function()
                    room = square:getRoom()
                end)
                if not room then
                    candidates[#candidates + 1] = {
                        x = x + 0.5, y = y + 0.5, z = z,
                        segmentForest = false,
                        score = distances[d] - math.abs(angles[a]) * 5,
                    }
                end
            end
        end
    end
    table.sort(candidates, function(left, right) return left.score > right.score end)
    local candidateLimit = math.min(#candidates,
        math.max(1, tonumber(cfg.routeCandidateLimit) or 7))
    local first = math.max(1, math.floor(tonumber(startIndex) or 1))
    local attempts = math.max(1, math.floor(tonumber(attemptLimit) or 1))
    local last = math.min(candidateLimit, first + attempts - 1)
    local failedCache = BearMod.Retreat.failedCandidateCache(bear, startedAt)
    local failedRetryMs = math.max(1000,
        tonumber(cfg.failedAStarRetryMs) or 8000)
    local lastFailure = "cached"
    for i = first, last do
        local candidate = candidates[i]
        local candidateKey = string.format("%d:%d:%d",
            math.floor(candidate.x), math.floor(candidate.y),
            math.floor(candidate.z))
        local path, pathFailure, pathSource
        local terrainReady = BearMod.Retreat.segmentTerrainLoaded(bear,
            candidate.x, candidate.y, candidate.z)
        if not terrainReady then
            missingTerrain = true
            if plan then plan.sawUnloadedTerrain = true end
        end
        if terrainReady and (not failedCache or not failedCache[candidateKey]) then
            path, pathFailure = BearMod.Pathing.buildDirect(bear,
                candidate.x, candidate.y, candidate.z,
                tonumber(cfg.retreatDirectStep) or 0.5,
                tonumber(cfg.retreatDirectPartialMinDistance) or 1.5)
            if path and BearMod.Retreat.pathUsesExecutionEdge(path, executionEdges) then
                path, pathFailure = nil, "execution_edge_blocked"
            end
            if path and #path > 1 then
                pathSource = pathFailure == "direct_partial"
                    and "direct_partial" or "direct"
                if pathFailure == "direct_partial" then
                    local endpoint = path[#path]
                    candidate.x, candidate.y = endpoint.x, endpoint.y
                end
            else
                -- At a road-to-forest connector, a long protected fence is
                -- much cheaper to trace than to rediscover with three bounded
                -- A* searches.  Do this only after the direct ray has reached
                -- the barrier, and only when the edge is not positively
                -- classified as breakable. Breakable objects stay in A* so
                -- followPursuit/glideDirection can perform the authored smash.
                if destination and plan and plan.phase == "destination"
                        and not plan.incrementalAStar then
                    local barrier = BearMod.Retreat.forwardBarrierInfo(
                        bear, destination)
                    if barrier then
                        local barrierKey = string.format("%d:%d:%d",
                            barrier.baseX, barrier.baseY,
                            math.floor(bear:getZ()))
                        if plan.preAStarBarrierKey ~= barrierKey then
                            plan.preAStarBarrierKey = barrierKey
                            local classification = barrier.classification or {}
                            if DEBUG_AI_STATE or DEBUG_HEALTH then
                                print(string.format(
                                    "BMRETREAT id=%s phase=barrier_precheck result=%s base=%d,%d descriptor=%s breakable=%s protected=%s",
                                    tostring(bear:getAnimalID()),
                                    classification.breakable and "smash" or "trace_first",
                                    barrier.baseX, barrier.baseY,
                                    tostring(classification.descriptor or "edge_only"),
                                    tostring(classification.breakable == true),
                                    tostring(classification.protected == true)))
                            end
                            if not classification.breakable then
                                local fenceRoute = BearMod.Retreat.traceFenceBypass(
                                    bear, destination, startedAt, barrier)
                                if fenceRoute then
                                    if not BearMod.Retreat.pathUsesExecutionEdge(
                                            fenceRoute.path, executionEdges) then
                                        return fenceRoute, i + 1, candidateLimit
                                    end
                                end
                            end
                        end
                    end
                end
                local incrementalKey = string.format("%d:%d>%s",
                    bear:getSquare():getX(), bear:getSquare():getY(),
                    candidateKey) .. ":" .. BearMod.Pathing.blockedSignature(executionEdges)
                local incremental = plan and plan.incrementalAStar
                if not incremental or incremental.key ~= incrementalKey then
                    local state, beginFailure =
                        BearMod.Pathing.beginIncremental(bear,
                            candidate.x, candidate.y, candidate.z, nil,
                            math.max(16,
                                tonumber(cfg.retreatAStarNodeLimit) or 256),
                            BearMod.Movement.breakCost("RETREAT"), nil, executionEdges)
                    if state then
                        incremental = { key = incrementalKey, state = state }
                        if plan then plan.incrementalAStar = incremental end
                    else
                        pathFailure = beginFailure
                        if plan then plan.incrementalAStar = nil end
                    end
                end
                if incremental and incremental.state then
                    path, pathFailure = BearMod.PathJobs.resumeShared(
                        incremental.state)
                    if pathFailure == "time_budget" then
                        local slice = incremental.state.slices or 0
                        -- Preserve progress visibility without printing every
                        -- four-millisecond A* slice.
                        if (DEBUG_AI_STATE or DEBUG_HEALTH)
                                and (slice == 1 or slice % 25 == 0) then
                            print(string.format(
                                "BMRETREAT id=%s phase=astar_slice candidate=%d/%d result=pending slice=%d expanded=%d open=%d elapsedMs=%d",
                                tostring(bear:getAnimalID()), i, candidateLimit,
                                slice,
                                incremental.state.expanded or 0,
                                #(incremental.state.open or {}),
                                incremental.state.elapsedMs or 0))
                        end
                        -- Preserve this candidate and frontier. Returning i
                        -- makes findSafeRoute resume it on the next tick.
                        return nil, i, candidateLimit, "time_budget"
                    end
                    if DEBUG_AI_STATE or DEBUG_HEALTH then
                        print(string.format(
                            "BMRETREAT id=%s phase=astar_slice candidate=%d/%d result=%s failure=%s slices=%d expanded=%d open=%d elapsedMs=%d",
                            tostring(bear:getAnimalID()), i, candidateLimit,
                            path and "complete" or "failed",
                            tostring(pathFailure or "none"),
                            incremental.state.slices or 0,
                            incremental.state.expanded or 0,
                            #(incremental.state.open or {}),
                            incremental.state.elapsedMs or 0))
                    end
                    if plan then plan.incrementalAStar = nil end
                end
                if path and #path > 1 then
                    pathSource = "astar_incremental"
                end
            end
            lastFailure = pathFailure or "no_path"
            if not path and failedCache and pathFailure ~= "time_budget" then
                failedCache[candidateKey] = startedAt + failedRetryMs
            end
        end
        if path and #path > 1 then
            candidate.path = path
            if destination then
                candidate.destinationX = destination.x
                candidate.destinationY = destination.y
                candidate.destinationZ = destination.z
                candidate.destinationType = destination.type
                candidate.forestOriginX = destination.clusterOriginX
                candidate.forestOriginY = destination.clusterOriginY
                candidate.guidanceType = guidance and guidance.source or "direct"
                candidate.guidanceIndex = guidance and guidance.routeIndex or nil
                candidate.guidanceT = guidance and guidance.routeT or nil
                candidate.guidanceCount = guidance and guidance.routeCount or nil
            end
            if DEBUG_AI_STATE or DEBUG_HEALTH then
                print(string.format(
                    "BMRETREAT id=%s phase=route_step candidate=%d/%d result=ready source=%s elapsedMs=%d",
                    tostring(bear:getAnimalID()), i, candidateLimit,
                    tostring(pathSource or "unknown"),
                    math.max(0, getTimestampMs() - startedAt)))
            end
            return candidate, i + 1, candidateLimit
        end
    end
    if DEBUG_AI_STATE or DEBUG_HEALTH then
        print(string.format(
            "BMRETREAT id=%s phase=route_step candidate=%d/%d result=%s failure=%s elapsedMs=%d",
            tostring(bear:getAnimalID()), first, candidateLimit,
            last < candidateLimit and "pending" or "exhausted",
            tostring(lastFailure),
            math.max(0, getTimestampMs() - startedAt)))
    end
    if (missingTerrain or (plan and plan.sawUnloadedTerrain))
            and last >= candidateLimit then
        if plan then plan.sawUnloadedTerrain = nil end
        return nil, 1, candidateLimit, "terrain_pending"
    end
    return nil, last + 1, candidateLimit, lastFailure
end

-- Report the first blocked edge immediately ahead of a forest connector.  A
-- returned object classification lets the caller preserve smash-through for
-- known breakables while treating an unresolved tile edge as protected.
function BearMod.Retreat.forwardBarrierInfo(bear, destination)
    if not bear or not destination or not bear:getSquare() then return nil end
    local cfg = BearMod.RETREAT or {}
    local cell, z = getCell(), math.floor(bear:getZ())
    if not cell then return nil end
    local dx, dy = destination.x - bear:getX(),
        destination.y - bear:getY()
    if math.abs(dx) + math.abs(dy) < 0.001 then return nil end

    local forwardX, forwardY = 0, 0
    if math.abs(dx) >= math.abs(dy) then
        forwardX = dx >= 0 and 1 or -1
    else
        forwardY = dy >= 0 and 1 or -1
    end
    local startX, startY = math.floor(bear:getX()),
        math.floor(bear:getY())
    local probe = math.max(1, math.floor(
        tonumber(cfg.fenceTraceForwardProbe) or 3))
    for ahead = 0, probe do
        local fromX, fromY = startX + forwardX * ahead,
            startY + forwardY * ahead
        local fromSquare = cell:getGridSquare(fromX, fromY, z)
        local toSquare = cell:getGridSquare(fromX + forwardX,
            fromY + forwardY, z)
        if not fromSquare or not toSquare then break end
        if BearMod.Navigation.edgeBlocked(fromSquare, toSquare) then
            local classification = BearMod.Obstacles.classifyBetween(
                fromX + 0.5, fromY + 0.5,
                fromX + forwardX + 0.5,
                fromY + forwardY + 0.5, z)
            return {
                baseX = fromX, baseY = fromY,
                forwardX = forwardX, forwardY = forwardY,
                tangentX = -forwardY, tangentY = forwardX,
                classification = classification,
            }
        end
        if toSquare:isWaterSquare()
                or BearMod.Navigation.squareCenterBlocked(toSquare) then
            break
        end
    end
    return nil
end

-- When ordinary direct/micro-A* segments cannot cross a nearby fence, trace
-- only the blocked tile edge instead of expanding A* across the enclosure.
-- The scan is linear and bounded. The bear moves only after an actual opening
-- and a clear path along its current side of the fence have both been found.
function BearMod.Retreat.traceFenceBypass(bear, destination, now, barrier)
    if not bear or not destination or not bear:getSquare() then
        return nil, "invalid"
    end
    local cfg = BearMod.RETREAT or {}
    local cell, z = getCell(), math.floor(bear:getZ())
    if not cell then return nil, "no_cell" end
    barrier = barrier or BearMod.Retreat.forwardBarrierInfo(bear, destination)
    if not barrier then return nil, "not_fence" end
    local baseX, baseY = barrier.baseX, barrier.baseY
    local forwardX, forwardY = barrier.forwardX, barrier.forwardY
    local tangentX, tangentY = barrier.tangentX, barrier.tangentY

    local limit = math.max(2, math.floor(
        tonumber(cfg.fenceTraceDistance) or 40))
    for distance = 1, limit do
        for sideIndex = 1, 2 do
            local sideSign = sideIndex == 1 and 1 or -1
            local nearX = baseX + tangentX * distance * sideSign
            local nearY = baseY + tangentY * distance * sideSign
            local farX, farY = nearX + forwardX, nearY + forwardY
            local nearSquare = cell:getGridSquare(nearX, nearY, z)
            local farSquare = cell:getGridSquare(farX, farY, z)
            local crossingClear = nearSquare and farSquare
                and not nearSquare:isWaterSquare()
                and not farSquare:isWaterSquare()
                and not BearMod.Navigation.squareCenterBlocked(nearSquare)
                and not BearMod.Navigation.squareCenterBlocked(farSquare)
                and not BearMod.Navigation.footprintBlocked(
                    nearX + 0.5, nearY + 0.5, z)
                and not BearMod.Navigation.footprintBlocked(
                    farX + 0.5, farY + 0.5, z)
                and not BearMod.Navigation.edgeBlocked(
                    nearSquare, farSquare)
            if crossingClear then
                local path = BearMod.Pathing.buildDirect(bear,
                    nearX + 0.5, nearY + 0.5, z,
                    tonumber(cfg.retreatDirectStep) or 0.5, math.huge)
                if path and #path > 1 then
                    path[#path + 1] = {
                        x = farX + 0.5, y = farY + 0.5, z = z,
                    }
                    local route = {
                        x = farX + 0.5, y = farY + 0.5, z = z,
                        path = path,
                        destinationX = destination.x,
                        destinationY = destination.y,
                        destinationZ = destination.z,
                        destinationType = destination.type,
                        guidanceType = "fence_trace",
                    }
                    if DEBUG_AI_STATE or DEBUG_HEALTH then
                        print(string.format(
                            "BMRETREAT id=%s phase=fence_trace result=ready side=%s distance=%d gap=%.1f,%.1f",
                            tostring(bear:getAnimalID()),
                            sideSign > 0 and "left" or "right",
                            distance, route.x, route.y))
                    end
                    return route
                end
            end
        end
    end
    if DEBUG_AI_STATE or DEBUG_HEALTH then
        print(string.format(
            "BMRETREAT id=%s phase=fence_trace result=failed limit=%d base=%d,%d",
            tostring(bear:getAnimalID()), limit, baseX, baseY))
    end
    return nil, "no_opening"
end

function BearMod.Retreat.findSafeRoute(bear, threat, preferredDestination)
    if not bear or not bear:getSquare() then return nil, false end
    local now = BearMod.Clock.now()
    local id = bear:getAnimalID()
    local plan = BearMod.Retreat.RoutePlans[id]
    local destination = preferredDestination or (plan and plan.destination)
    local selectedThisFrame = false
    if not destination and not plan then
        destination = BearMod.Retreat.findForestDestination(bear, threat, now)
        selectedThisFrame = destination ~= nil
    end
    local destinationKey = destination and string.format("%.1f:%.1f",
        destination.x, destination.y) or "directional"
    -- Keep the plan stable while animation/physics settles the bear by a
    -- fraction of a square; successful or exhausted plans are cleared.
    local planKey = destinationKey
    if not plan or plan.key ~= planKey then
        plan = {
            key = planKey,
            destination = destination,
            -- Forest selection, entry generation, and route construction can
            -- each be expensive. Keep them on separate updates.
            phase = destination and "entry_prepare" or "directional",
            nextCandidate = 1,
        }
        BearMod.Retreat.RoutePlans[id] = plan
    end
    if selectedThisFrame then
        if DEBUG_AI_STATE or DEBUG_HEALTH then
            print(string.format(
                "BMRETREAT id=%s phase=planning_slice result=forest_selected goal=%.1f,%.1f next=entry_prepare",
                tostring(id), destination.x, destination.y))
        end
        return nil, true, destination, "forest_selected"
    end
    if plan.phase == "entry_prepare" then
        BearMod.WorldForest.prepareEntryDestination(bear, plan.destination, now)
        plan.phase = "destination"
        plan.nextCandidate = 1
        if DEBUG_AI_STATE or DEBUG_HEALTH then
            print(string.format(
                "BMRETREAT id=%s phase=planning_slice result=entry_prepared goal=%.1f,%.1f next=route_build",
                tostring(id), plan.destination.x, plan.destination.y))
        end
        return nil, true, plan.destination, "entry_prepared"
    end
    local cfg = BearMod.RETREAT or {}
    local route, nextCandidate, total, buildStatus = BearMod.Retreat.buildSegment(
        bear, threat, plan.phase == "destination" and plan.destination or nil,
        plan.nextCandidate,
        math.max(1, tonumber(cfg.routeAttemptsPerTick) or 1), plan)
    if buildStatus == "terrain_pending" then
        plan.nextCandidate = 1
        local activeAI = BearMod.AI[id]
        if activeAI then activeAI.retreatTerrainPendingAt = now end
        if (DEBUG_AI_STATE or DEBUG_HEALTH)
                and now >= (plan.terrainLogAt or 0) then
            plan.terrainLogAt = now + 10000
            print(string.format(
                "BMRETREAT id=%s phase=terrain_wait reason=segment_unloaded goalPreserved=true",
                tostring(id)))
        end
        return nil, true, destination, "terrain_pending"
    end
    if BearMod.AI[id] then BearMod.AI[id].retreatTerrainPendingAt = nil end
    if buildStatus == "invalid_destination" then
        BearMod.Retreat.RoutePlans[id] = nil
        local entryPlan = BearMod.WorldForest and BearMod.WorldForest.EntryPlans
            and BearMod.WorldForest.EntryPlans[id]
        return nil, true, nil,
            entryPlan and "entry_advanced" or "forest_exhausted"
    end
    if route then
        -- A short sideways escape segment may be used to get around the
        -- obstacle at a road-to-forest connector. Keep the selected forest
        -- attached so the next replan resumes that destination.
        if plan.destination and not route.destinationX then
            route.destinationX = plan.destination.x
            route.destinationY = plan.destination.y
            route.destinationZ = plan.destination.z
            route.destinationType = plan.destination.type
            route.guidanceType = route.guidanceType
                or (plan.phase == "directional"
                    and "connector_bypass" or "direct")
        end
        BearMod.Retreat.RoutePlans[id] = nil
        return route, false, destination
    end
    plan.nextCandidate = nextCandidate
    if nextCandidate <= total then
        return nil, true, destination, buildStatus or "candidate_pending"
    end
    if plan.phase == "destination" then
        local localConnector = BearMod.LongRoute
            and BearMod.LongRoute.localConnectorActive(
                bear, plan.destination)
        local trackedEntry = BearMod.WorldForest
            and BearMod.WorldForest.hasTrackedEntry
            and BearMod.WorldForest.hasTrackedEntry(bear, plan.destination)
        if localConnector or trackedEntry then
            local fenceRoute = BearMod.Retreat.traceFenceBypass(
                bear, plan.destination, now)
            if fenceRoute then
                BearMod.Retreat.RoutePlans[id] = nil
                return fenceRoute, false, destination
            end
        end
        -- A tracked forest entry is still an explicit road/forest connector
        -- even after road-graph guidance has marked its road leg complete.
        -- Treat exhaustion of its direct/A* candidates and fence scan as an
        -- entry failure too; otherwise the last entry silently falls through
        -- to directional retries and the bear runs in place forever.
        if localConnector or trackedEntry then
            local transition = BearMod.LongRoute.rejectFinalConnector(bear,
                plan.destination, "local_astar_exhausted", now)
            BearMod.Retreat.RoutePlans[id] = nil
            return nil, true, nil,
                transition and transition.reason or "entry_advanced"
        end
        -- A mod map or an obstructed forest endpoint may reject the direct
        -- segment. Preserve the same plan and spread directional alternatives
        -- across later ticks rather than running another A* burst now.
        plan.phase = "directional"
        plan.nextCandidate = 1
        return nil, true, destination, "phase_pending"
    end
    BearMod.Retreat.RoutePlans[id] = nil
    return nil, false, destination
end

function BearMod.Retreat.planningRetryDelay(status)
    local cfg = BearMod.RETREAT or {}
    if status == "terrain_pending" then return 2000 end
    if status == "forest_exhausted" then
        return math.max(1000, tonumber(cfg.forestReselectRetryMs) or 4000)
    end
    if status == "entry_advanced" or status == "next_entry" then
        return math.max(500,
            tonumber(cfg.forestEntryAdvanceRetryMs) or 1500)
    end
    if status == "forest_selected" or status == "entry_prepared" then
        -- A minimal clock delay forces the next stage onto a later update
        -- without adding a perceptible pause to the escape.
        return math.max(1,
            tonumber(cfg.routePlanningStageDelayMs) or 1)
    end
    return math.max(0, tonumber(cfg.routePlanningSliceRetryMs) or 50)
end

function BearMod.Retreat.start(bear, attacker, route, now, context)
    if not bear or not route then return false end
    local id = bear:getAnimalID()
    local cfg = BearMod.RETREAT or {}
    BearMod.Attacks[id] = nil
    BearMod.ObstacleStrikes[id] = nil
    BearMod.ChargeArmed[id] = false
    if BearMod.RevengeHunt and bear:getModData()
            .BearModRevengeHuntActive == true then
        BearMod.RevengeHunt.cancel(bear, "injured_again", "abandoned")
    end
    local ai = setAIState(id, "RETREAT", nil, "combat_risk")
    ai.personality = ai.personality or BearMod.Personality.ensure(bear)
    ai.retreatPhase = "ESCAPE"
    ai.retreatSource = attacker
    ai.retreatSourceX = attacker and attacker:getX() or bear:getX()
    ai.retreatSourceY = attacker and attacker:getY() or bear:getY()
    ai.retreatSourceZ = attacker and attacker:getZ() or bear:getZ()
    ai.retreatEscapeOriginX, ai.retreatEscapeOriginY = bear:getX(), bear:getY()
    local escapeDX = bear:getX() - ai.retreatSourceX
    local escapeDY = bear:getY() - ai.retreatSourceY
    local escapeLength = math.sqrt(escapeDX * escapeDX + escapeDY * escapeDY)
    if escapeLength > 0.001 then
        ai.retreatEscapeDirectionX = escapeDX / escapeLength
        ai.retreatEscapeDirectionY = escapeDY / escapeLength
    else
        local forward = bear:getForwardDirection()
        ai.retreatEscapeDirectionX = forward and forward:getX() or 1
        ai.retreatEscapeDirectionY = forward and forward:getY() or 0
    end
    ai.retreatGoalX, ai.retreatGoalY, ai.retreatGoalZ =
        route.x, route.y, route.z
    ai.retreatDestinationX, ai.retreatDestinationY,
        ai.retreatDestinationZ = route.destinationX,
            route.destinationY, route.destinationZ
    ai.retreatDestinationType = route.destinationType
    ai.retreatForestGoal = route.destinationType ~= nil
    ai.retreatForestEntered = false
    local entryPlan = BearMod.WorldForest and BearMod.WorldForest.EntryPlans
        and BearMod.WorldForest.EntryPlans[id]
    ai.retreatForestOriginX = route.forestOriginX
        or (entryPlan and entryPlan.originX) or route.destinationX
    ai.retreatForestOriginY = route.forestOriginY
        or (entryPlan and entryPlan.originY) or route.destinationY
    ai.retreatStartedAt = now
    ai.retreatCommittedUntil = now
        + math.max(1000, tonumber(cfg.commitmentMs) or 5000)
    ai.retreatHardUntil = now
        + math.max(30000, tonumber(cfg.hardTimeoutMs) or 90000)
    ai.retreatReplans = 0
    ai.retreatRouteFailures = 0
    ai.retreatSegments = 1
    ai.retreatContext = context
    ai.retreatInteriorActive = false
    ai.retreatLastInteriorX, ai.retreatLastInteriorY = nil, nil
    ai.retreatInteriorArrivals = 0
    ai.retreatInteriorIncremental = nil
    ai.retreatThreatLostAt = nil
    ai.retreatLastHitAt = now
    ai.retreatOffscreenCheckAt = 0
    ai.retreatOffscreenWaiting = false
    ai.retreatOffscreenLogAt = 0
    ai.pursuitPath, ai.pursuitPathIndex = route.path, 2
    ai.retreatPlanning = route.planning == true
    BearMod.Retreat.persistState(bear, ai)
    if ai.retreatPlanning then
        ai.retreatRetryAt = now
            + BearMod.Retreat.planningRetryDelay(route.planningStatus)
    end
    BearMod.finishSpecialAnim(bear, "run")
    setAlertAnim(bear, nil)
    bear:getBehavior():setBlockMovement(false)
    if isServer() then
        BearMod.sendVisualEvent(bear, "locomotionAnim", { mode = "run" })
    end
    BearMod.AttackerMemory.markRetreat(bear, attacker, context)
    if DEBUG_AI_STATE or DEBUG_HEALTH then
        print(string.format(
            "BMRETREAT id=%s phase=start hpRatio=%.3f burstRatio=%.3f chance=%.3f roll=%.3f bold=%.3f aggression=%.3f tenacity=%.3f hostiles=%d forest=%s goal=%.2f,%.2f destination=%s guidance=%s",
            tostring(id), context.healthRatio, context.burstRatio,
            context.chance, context.roll, context.boldness,
            context.aggression, context.tenacity, context.hostiles,
            tostring(route.destinationType ~= nil), route.x, route.y,
            tostring(route.destinationType or "directional"),
            tostring(route.guidanceType or "direct")))
    end
    return true
end

function BearMod.Retreat.consider(bear, attacker, amount, health, maximum, now,
        sourceKind)
    local cfg = BearMod.RETREAT or {}
    if cfg.enabled == false or not bear or not isHumanPlayer(attacker)
            or not attacker:getSquare() then return false end
    local id = bear:getAnimalID()
    local ai = BearMod.AI[id]
    local data = bear:getModData()
    local forcedGunRetreat = data.BearModGunRetreatTest == true
        and sourceKind == "GUN"
    if ai and ai.state == "RETREAT" then
        ai.retreatSource = attacker
        ai.retreatSourceX, ai.retreatSourceY, ai.retreatSourceZ =
            attacker:getX(), attacker:getY(), attacker:getZ()
        ai.retreatEscapeOriginX, ai.retreatEscapeOriginY =
            bear:getX(), bear:getY()
        local escapeDX = bear:getX() - attacker:getX()
        local escapeDY = bear:getY() - attacker:getY()
        local escapeLength = math.sqrt(escapeDX * escapeDX + escapeDY * escapeDY)
        if escapeLength > 0.001 then
            ai.retreatEscapeDirectionX = escapeDX / escapeLength
            ai.retreatEscapeDirectionY = escapeDY / escapeLength
        end
        -- A fresh hit is direct proof that the pursuer still has contact even
        -- if the fleeing bear is facing away and CanSee currently returns false.
        ai.retreatThreatLostAt = nil
        ai.retreatLastHitAt = now
        ai.retreatOffscreenWaiting = false
        ai.retreatCommittedUntil = math.max(ai.retreatCommittedUntil or 0,
            now + 1500)
        return true
    end
    if not forcedGunRetreat and ai and now < (ai.retreatDecisionAt or 0)
            + math.max(500, tonumber(cfg.decisionCooldownMs) or 2500) then
        return false
    end
    health, maximum = tonumber(health) or 0, math.max(1, tonumber(maximum) or 1)
    local ratio = math.max(0, math.min(1, health / maximum))
    local burst = tonumber(data.BearModRecentDamageAmount) or amount or 0
    local burstRatio = math.max(0, burst / maximum)
    if not forcedGunRetreat
            and ratio > (tonumber(cfg.healthRatioThreshold) or 0.55)
            and burstRatio < (tonumber(cfg.recentDamageRatioThreshold) or 0.12) then
        return false
    end
    if ai then ai.retreatDecisionAt = now end

    local traits = ai and ai.personality
        or BearMod.Personality.ensure(bear)
    if ai then ai.personality = traits end
    local boldness = tonumber(traits and traits.boldness) or 0.5
    local aggression = tonumber(traits and traits.aggression) or 0.5
    local tenacity = tonumber(traits and traits.tenacity) or 0.5
    local hunger = ensureBearNeeds(bear)
    local hostiles = BearMod.Retreat.nearbyHostilePressure(bear, attacker)
    local danger = (1 - ratio) * 0.75 + math.min(0.35, burstRatio) * 1.25
        + hostiles * 0.08
    local resistance = boldness * 0.30 + aggression * 0.25
        + tenacity * 0.20 + math.min(1, hunger / 100) * 0.15
    local chance = math.max(0, math.min(0.95,
        (danger - resistance + 0.18) * 1.4))
    if ratio <= 0.20 then chance = math.max(chance, 0.35) end
    local roll = ZombRand(0, 10001) / 10000
    if forcedGunRetreat then
        chance, roll = 1, 0
        if DEBUG_AI_STATE or DEBUG_HEALTH then
            print("BMRETREAT id=" .. tostring(id)
                .. " phase=test_force reason=gun_hit")
        end
    elseif roll > chance then
        if DEBUG_AI_STATE or DEBUG_HEALTH then
            print(string.format(
                "BMRETREAT id=%s phase=resist hpRatio=%.3f burstRatio=%.3f chance=%.3f roll=%.3f bold=%.3f aggression=%.3f hunger=%.1f hostiles=%d",
                tostring(id), ratio, burstRatio, chance, roll,
                boldness, aggression, hunger, hostiles))
        end
        return false
    end
    local route, pending, destination, planningStatus = BearMod.Retreat.findSafeRoute(
        bear, attacker)
    if not route then
        if pending then
            route = {
                x = bear:getX(), y = bear:getY(), z = bear:getZ(),
                destinationX = destination and destination.x or nil,
                destinationY = destination and destination.y or nil,
                destinationZ = destination and destination.z or nil,
                destinationType = destination and destination.type or nil,
                guidanceType = "planning",
                planning = true,
                planningStatus = planningStatus,
            }
            return BearMod.Retreat.start(bear, attacker, route, now, {
                healthRatio = ratio,
                burstRatio = burstRatio,
                chance = chance,
                roll = roll,
                boldness = boldness,
                aggression = aggression,
                tenacity = tenacity,
                hostiles = hostiles,
            })
        end
        if DEBUG_AI_STATE or DEBUG_HEALTH then
            print("BMRETREAT id=" .. tostring(id)
                .. " phase=resist reason=no_safe_route")
        end
        return false
    end
    return BearMod.Retreat.start(bear, attacker, route, now, {
        healthRatio = ratio,
        burstRatio = burstRatio,
        chance = chance,
        roll = roll,
        boldness = boldness,
        aggression = aggression,
        tenacity = tenacity,
        hostiles = hostiles,
    })
end

function BearMod.Retreat.beginRecovery(bear, ai, now, reason)
    local cfg = BearMod.RETREAT or {}
    local currentForest = BearMod.Retreat.currentForestType
        and BearMod.Retreat.currentForestType(bear) or nil
    if not currentForest then
        if DEBUG_AI_STATE or DEBUG_HEALTH then
            print(string.format(
                "BMRETREAT id=%s phase=stabilize_rejected reason=%s targetForest=%s currentForest=none",
                tostring(bear and bear:getAnimalID() or "?"),
                tostring(reason or "unknown"),
                tostring(ai and ai.retreatForestGoal == true)))
        end
        return false
    end
    BearMod.Pathing.clearPursuit(ai)
    ai.retreatInteriorIncremental = nil
    ai.retreatThreatLostAt = nil
    ai.retreatPhase = "STABILIZE"
    ai.retreatRecoveryStartedAt = now
    ai.retreatRecoveryApplied = false
    ai.retreatRecoveryUntil = now + ZombRand(
        math.floor(tonumber(cfg.recoveryRestMinMs) or 15000),
        math.floor(tonumber(cfg.recoveryRestMaxMs) or 30000) + 1)
    bear:getBehavior():setBlockMovement(true)
    bear:stopAllMovementNow()
    syncHoldAnim(bear, true)
    ai.holdVisual = true
    bear:setVariable("animalRunning", false)
    bear:setVariable("bearChase", false)
    bear:setVariable("bearWalk", false)
    if DEBUG_AI_STATE or DEBUG_HEALTH then
        print(string.format(
            "BMRETREAT id=%s phase=stabilize reason=%s duration=%d targetForest=%s currentForest=%s",
            tostring(bear:getAnimalID()), tostring(reason),
            ai.retreatRecoveryUntil - now,
            tostring(ai.retreatForestGoal == true), tostring(currentForest)))
    end
    return true
end

function BearMod.Retreat.currentForestType(bear)
    if not bear or not bear:getSquare() then return nil end
    if BearMod.WorldForest.inIndexedBounds(bear:getX(), bear:getY()) then
        if not BearMod.WorldForest.contains(bear:getX(), bear:getY()) then
            return nil
        end
        local detail = BearMod.WorldForest.validateDestination(
            bear:getX(), bear:getY(), bear:getZ(), BearMod.Clock.now())
        return detail.valid and "WorldMapForest" or nil
    end
    -- Compatibility fallback for challenge and mod maps not represented by
    -- the bundled vanilla forest index.
    local habitat = BearMod.Habitat.inspectAt(
        bear:getX(), bear:getY(), bear:getZ())
    if not habitat.valid then return nil end
    local zones
    pcall(function()
        zones = getWorld():getMetaGrid():getZonesAt(
            math.floor(bear:getX()), math.floor(bear:getY()),
            math.floor(bear:getZ()))
    end)
    local forestType
    if zones then
        for i = 0, zones:size() - 1 do
            local zoneType = BearMod.Retreat.zoneType(zones:get(i))
            if BearMod.Retreat.isForestType(zoneType) then
                forestType = zoneType
                if string.find(string.lower(zoneType),
                        "deepforest", 1, true) then return zoneType end
            end
        end
    end
    return forestType
end

-- The completion jump is deliberately distance-only. Character:CanSee is a
-- geometric line-of-sight query, not a reliable representation of a client's
-- displayed viewport, so it could keep an already off-screen bear active.
function BearMod.Retreat.nearestPlayerDistance(bear)
    return BearMod.Retreat.nearestPlayerDistanceAt(bear:getX(), bear:getY())
end

function BearMod.Retreat.nearestPlayerDistanceAt(x, y)
    local nearestDistance, seen = math.huge, {}
    local function consider(player)
        if not player or seen[player] then return end
        seen[player] = true
        local dead = false
        pcall(function() dead = player:isDead() end)
        if dead then return end
        local dx, dy = player:getX() - x, player:getY() - y
        local distance = math.sqrt(dx * dx + dy * dy)
        if distance < nearestDistance then nearestDistance = distance end
    end
    local players = getOnlinePlayers and getOnlinePlayers()
    if players then
        for i = 0, players:size() - 1 do consider(players:get(i)) end
    end
    consider(getSpecificPlayer and getSpecificPlayer(0) or nil)
    return nearestDistance
end

-- Retreat movement/path nodes are transient, but the decision to escape and
-- its stable forest destination must survive save loading and chunk streaming.
function BearMod.Retreat.persistState(bear, ai)
    if not bear or not ai or ai.state ~= "RETREAT"
            or ai.retreatPhase ~= "ESCAPE" then return false end
    local data = bear:getModData()
    data.BearModRetreatActive = true
    data.BearModRetreatPhase = "ESCAPE"
    data.BearModRetreatDestinationX = ai.retreatDestinationX
    data.BearModRetreatDestinationY = ai.retreatDestinationY
    data.BearModRetreatDestinationZ = ai.retreatDestinationZ
    data.BearModRetreatDestinationType = ai.retreatDestinationType
    data.BearModRetreatForestGoal = ai.retreatForestGoal == true
    data.BearModRetreatForestOriginX = ai.retreatForestOriginX
    data.BearModRetreatForestOriginY = ai.retreatForestOriginY
    data.BearModRetreatSourceX = ai.retreatSourceX
    data.BearModRetreatSourceY = ai.retreatSourceY
    data.BearModRetreatSourceZ = ai.retreatSourceZ
    data.BearModRetreatEscapeOriginX = ai.retreatEscapeOriginX
    data.BearModRetreatEscapeOriginY = ai.retreatEscapeOriginY
    data.BearModRetreatEscapeDirectionX = ai.retreatEscapeDirectionX
    data.BearModRetreatEscapeDirectionY = ai.retreatEscapeDirectionY
    data.BearModRetreatSavedWorldHours = BearMod.Clock.worldAgeHours()
    return true
end

function BearMod.Retreat.clearPersistentState(bear)
    if not bear then return end
    local data = bear:getModData()
    data.BearModRetreatActive = nil
    data.BearModRetreatPhase = nil
    data.BearModRetreatDestinationX = nil
    data.BearModRetreatDestinationY = nil
    data.BearModRetreatDestinationZ = nil
    data.BearModRetreatDestinationType = nil
    data.BearModRetreatForestGoal = nil
    data.BearModRetreatForestOriginX = nil
    data.BearModRetreatForestOriginY = nil
    data.BearModRetreatSourceX = nil
    data.BearModRetreatSourceY = nil
    data.BearModRetreatSourceZ = nil
    data.BearModRetreatEscapeOriginX = nil
    data.BearModRetreatEscapeOriginY = nil
    data.BearModRetreatEscapeDirectionX = nil
    data.BearModRetreatEscapeDirectionY = nil
    data.BearModRetreatSavedWorldHours = nil
end

function BearMod.Retreat.restorePersistentState(bear, fallbackAI)
    if not bear then return fallbackAI end
    local data = bear:getModData()
    if data.BearModConvalescing == true then
        BearMod.Retreat.clearPersistentState(bear)
        return fallbackAI
    end
    if data.BearModRetreatActive ~= true
            or data.BearModRetreatPhase ~= "ESCAPE"
            then return fallbackAI end
    local destinationX = tonumber(data.BearModRetreatDestinationX)
    local destinationY = tonumber(data.BearModRetreatDestinationY)
    if not destinationX or not destinationY then
        BearMod.Retreat.clearPersistentState(bear)
        return fallbackAI
    end
    local now = BearMod.Clock.now()
    local cfg = BearMod.RETREAT or {}
    local ai = setAIState(bear:getAnimalID(), "RETREAT", nil,
        "stream_restore_escape")
    ai.personality = ai.personality or BearMod.Personality.ensure(bear)
    ai.retreatPhase = "ESCAPE"
    ai.retreatSource = nil
    ai.retreatSourceX = tonumber(data.BearModRetreatSourceX)
    ai.retreatSourceY = tonumber(data.BearModRetreatSourceY)
    ai.retreatSourceZ = tonumber(data.BearModRetreatSourceZ)
    ai.retreatEscapeOriginX = tonumber(data.BearModRetreatEscapeOriginX)
        or bear:getX()
    ai.retreatEscapeOriginY = tonumber(data.BearModRetreatEscapeOriginY)
        or bear:getY()
    ai.retreatEscapeDirectionX = tonumber(
        data.BearModRetreatEscapeDirectionX)
    ai.retreatEscapeDirectionY = tonumber(
        data.BearModRetreatEscapeDirectionY)
    if not ai.retreatEscapeDirectionX or not ai.retreatEscapeDirectionY then
        local dx = bear:getX() - (ai.retreatSourceX or bear:getX() - 1)
        local dy = bear:getY() - (ai.retreatSourceY or bear:getY())
        local length = math.sqrt(dx * dx + dy * dy)
        ai.retreatEscapeDirectionX = dx / math.max(0.001, length)
        ai.retreatEscapeDirectionY = dy / math.max(0.001, length)
    end
    ai.retreatDestinationX = destinationX
    ai.retreatDestinationY = destinationY
    ai.retreatDestinationZ = tonumber(data.BearModRetreatDestinationZ)
        or math.floor(bear:getZ())
    ai.retreatDestinationType = data.BearModRetreatDestinationType
    ai.retreatForestGoal = data.BearModRetreatForestGoal == true
    ai.retreatForestOriginX = tonumber(data.BearModRetreatForestOriginX)
    ai.retreatForestOriginY = tonumber(data.BearModRetreatForestOriginY)
    ai.retreatStartedAt = now
    ai.retreatLastHitAt = 0
    ai.retreatCommittedUntil = now + math.max(1000,
        tonumber(cfg.commitmentMs) or 5000)
    ai.retreatHardUntil = now + math.max(30000,
        tonumber(cfg.hardTimeoutMs) or 90000)
    ai.retreatPlanning = true
    ai.retreatRetryAt = now
    ai.retreatForestEntered = false
    ai.retreatInteriorActive = false
    ai.retreatInteriorFailures = 0
    ai.retreatRouteFailures = 0
    ai.retreatReplans = 0
    ai.retreatSegments = 0
    ai.retreatOffscreenCheckAt = 0
    ai.retreatOffscreenWaiting = false
    ai.retreatOffscreenLogAt = 0
    BearMod.finishSpecialAnim(bear, "run")
    bear:getBehavior():setBlockMovement(false)
    if DEBUG_AI_STATE or DEBUG_HEALTH then
        print(string.format(
            "BMRETREAT id=%s phase=stream_restore destination=%.1f,%.1f forest=%s",
            tostring(bear:getAnimalID()), destinationX, destinationY,
            tostring(ai.retreatForestGoal)))
    end
    return ai
end

-- Loaded terrain and native animal virtualization are independent states.
-- Never teleport a retreating bear just because it is far from a player.
function BearMod.Retreat.rememberExecutionEdge(ai, key)
    local now = BearMod.Clock.now()
    ai.retreatExecutionEdges = ai.retreatExecutionEdges or {}
    local cache = ai.retreatExecutionEdges
    cache[key] = now + 30000
    local count, oldest, oldestExpiry = 0, nil, math.huge
    for edge, expiry in pairs(cache) do
        if expiry <= now then cache[edge] = nil
        else
            count = count + 1
            if expiry < oldestExpiry then oldest, oldestExpiry = edge, expiry end
        end
    end
    if count > 32 and oldest then cache[oldest] = nil end
    -- Separate from pursuit state: assigning a new path must not erase a
    -- collision that the next planner still needs to avoid.
    if DEBUG_AI_STATE then
        print("BMRETREAT phase=execution_edge_blocked edge="..key.." retryMs=30000")
    end
end

function BearMod.Retreat.executionEdges(ai)
    local edges, now = {}, BearMod.Clock.now()
    for key, expiry in pairs(ai and ai.retreatExecutionEdges or {}) do
        if expiry > now then edges[key] = true
        else ai.retreatExecutionEdges[key] = nil end
    end
    return edges
end

function BearMod.Retreat.pathUsesExecutionEdge(path, edges)
    if not path or not edges then return false end
    for i = 2, #path do
        local previous, node = path[i-1], path[i]
        if edges[BearMod.Pathing.edgeKey(previous.x, previous.y, node.x, node.y)] then
            return true
        end
    end
    return false
end

function BearMod.Retreat.segmentTerrainLoaded(bear, x, y, z)
    local cell = getCell()
    if not cell then return false end
    local dx, dy = x - bear:getX(), y - bear:getY()
    local steps = math.max(1, math.ceil(math.sqrt(dx*dx + dy*dy) * 2))
    for i = 0, steps do
        local sq = cell:getGridSquare(math.floor(bear:getX()+dx*i/steps),
            math.floor(bear:getY()+dy*i/steps), math.floor(z or bear:getZ()))
        if not sq or not sq:getChunk() then return false end
    end
    return true
end

function BearMod.Retreat.waitForTerrain(bear, ai, now, x, y, z)
    local cell = getCell()
    local square = cell and cell:getGridSquare(math.floor(x), math.floor(y),
        math.floor(z or bear:getZ()))
    if square and square:getChunk()
            and BearMod.Retreat.segmentTerrainLoaded(bear, x, y, z) then
        ai.retreatTerrainPendingAt = nil
        if ai.retreatTerrainWaiting then
            ai.retreatTerrainWaiting = nil
            if ai.holdVisual then syncHoldAnim(bear, false); ai.holdVisual = false end
            bear:getBehavior():setBlockMovement(false)
            BearMod.finishSpecialAnim(bear, "run")
        end
        return false
    end
    ai.retreatTerrainWaiting = true
    ai.retreatTerrainPendingAt = now
    ai.retreatHardUntil = now + 90000
    bear:getBehavior():setBlockMovement(true)
    bear:stopAllMovementNow()
    syncHoldAnim(bear, true)
    ai.holdVisual = true
    bear:setVariable("animalRunning", false)
    bear:setVariable("bearChase", false)
    bear:setVariable("bearWalk", false)
    if (DEBUG_AI_STATE or DEBUG_HEALTH)
            and now >= (ai.retreatTerrainLogAt or 0) then
        ai.retreatTerrainLogAt = now + 10000
        print(string.format(
            "BMRETREAT id=%s phase=terrain_wait reason=unloaded next=%.1f,%.1f virtual=false",
            tostring(bear:getAnimalID()), x, y))
    end
    return true
end

function BearMod.Retreat.forestArrivalDistance(ai, bear)
    if not ai or not bear or not ai.retreatForestGoal
            or not ai.retreatDestinationX or not ai.retreatDestinationY then
        return math.huge
    end
    local dx = ai.retreatDestinationX - bear:getX()
    local dy = ai.retreatDestinationY - bear:getY()
    return math.sqrt(dx * dx + dy * dy)
end

function BearMod.Retreat.pathStaysInIndexedForest(path)
    if not path or #path < 2 then return false end
    for i = 1, #path do
        local node = path[i]
        if not node or not node.x or not node.y
                or not BearMod.WorldForest.contains(node.x, node.y) then
            return false
        end
    end
    return true
end

function BearMod.Retreat.bumpDiagnosticReason(counts, reason)
    if not counts then return end
    local key = tostring(reason or "unknown")
    counts[key] = (counts[key] or 0) + 1
end

function BearMod.Retreat.formatDiagnosticReasons(counts)
    local keys, parts = {}, {}
    for key, count in pairs(counts or {}) do
        if tonumber(count) and tonumber(count) > 0 then
            keys[#keys + 1] = tostring(key)
        end
    end
    table.sort(keys)
    for i = 1, #keys do
        local key = keys[i]
        parts[#parts + 1] = key .. ":" .. tostring(counts[key])
    end
    if #parts == 0 then return "none" end
    return table.concat(parts, ",")
end

function BearMod.Retreat.logInteriorDiagnostic(bear, ai, diagnostic,
        result, source, threatDistance, threatVisible)
    if not (DEBUG_AI_STATE or DEBUG_HEALTH) then return end
    diagnostic = diagnostic or {}
    print(string.format(
        "BMRETREAT id=%s phase=forest_interior_scan result=%s source=%s pos=%.2f,%.2f entry=%.1f,%.1f forestRef=%.1f,%.1f currentBounds=%s currentIndex=%s currentValidation=%s visible=%s threatDistance=%.1f generated=%d outsideIndex=%d validation={%s} progressReject=%d lastReject=%d candidates=%d evaluated=%d limitedOut=%d cached=%d direct={%s} directLeavesForest=%d astar=%s astarLeavesForest=%d",
        tostring(bear and bear.getAnimalID and bear:getAnimalID() or "?"),
        tostring(result or "none"), tostring(source or "none"),
        bear and bear:getX() or -1, bear and bear:getY() or -1,
        tonumber(ai and ai.retreatDestinationX) or -1,
        tonumber(ai and ai.retreatDestinationY) or -1,
        tonumber(ai and ai.retreatForestOriginX) or -1,
        tonumber(ai and ai.retreatForestOriginY) or -1,
        tostring(diagnostic.currentBounds == true),
        tostring(diagnostic.currentIndex == true),
        tostring(diagnostic.currentValidation or "unknown"),
        tostring(threatVisible == true), tonumber(threatDistance) or -1,
        tonumber(diagnostic.generated) or 0,
        tonumber(diagnostic.outsideIndex) or 0,
        BearMod.Retreat.formatDiagnosticReasons(diagnostic.validation),
        tonumber(diagnostic.progressReject) or 0,
        tonumber(diagnostic.lastReject) or 0,
        tonumber(diagnostic.candidates) or 0,
        tonumber(diagnostic.evaluated) or 0,
        tonumber(diagnostic.limitedOut) or 0,
        tonumber(diagnostic.cached) or 0,
        BearMod.Retreat.formatDiagnosticReasons(diagnostic.direct),
        tonumber(diagnostic.directLeavesForest) or 0,
        tostring(diagnostic.astar or "none"),
        tonumber(diagnostic.astarLeavesForest) or 0))
end

function BearMod.Retreat.findInteriorDestination(bear, threat, ai, now,
        threatDistance, threatVisible)
    if not bear or not ai or not ai.retreatDestinationX
            or not ai.retreatDestinationY then return nil end
    local cfg = BearMod.RETREAT or {}
    local radius = math.max(6,
        tonumber(cfg.forestInteriorSearchRadius) or 12)
    local limit = math.max(1,
        tonumber(cfg.forestInteriorCandidateLimit) or 4)
    local awayX, awayY = BearMod.Retreat.awayVector(bear, threat)
    local inwardX, inwardY
    if ai.retreatForestOriginX and ai.retreatForestOriginY then
        inwardX = ai.retreatForestOriginX - bear:getX()
        inwardY = ai.retreatForestOriginY - bear:getY()
        local inwardLength = math.sqrt(inwardX * inwardX + inwardY * inwardY)
        if inwardLength > 0.001 then
            inwardX, inwardY = inwardX / inwardLength, inwardY / inwardLength
        else
            inwardX, inwardY = nil, nil
        end
    end
    -- Entry routing replaces the original forest representative with a road-
    -- side access point. Once there, continue toward that preserved interior
    -- representative instead of choosing candidates only from the threat's
    -- opposite direction; the latter can point along the forest boundary.
    local baseX, baseY = awayX, awayY
    if inwardX and inwardY then
        baseX = inwardX * 0.8 + awayX * 0.2
        baseY = inwardY * 0.8 + awayY * 0.2
        local baseLength = math.sqrt(baseX * baseX + baseY * baseY)
        if baseLength > 0.001 then
            baseX, baseY = baseX / baseLength, baseY / baseLength
        else
            baseX, baseY = inwardX, inwardY
        end
    end
    local minimumProgress = math.max(1,
        tonumber(cfg.forestInteriorMinimumProgress) or 3)
    local angles = { 0, 0.45, -0.45, 0.9, -0.9, 1.35, -1.35 }
    local distances = { radius, radius * 0.75, radius * 0.5 }
    local candidates = {}
    local z = math.floor(bear:getZ())
    local diagnostic = {
        generated = 0,
        outsideIndex = 0,
        validation = {},
        progressReject = 0,
        lastReject = 0,
        candidates = 0,
        evaluated = 0,
        limitedOut = 0,
        cached = 0,
        direct = {},
        directLeavesForest = 0,
        astar = "not_attempted",
        astarLeavesForest = 0,
    }
    diagnostic.currentBounds = BearMod.WorldForest.inIndexedBounds(
        bear:getX(), bear:getY())
    diagnostic.currentIndex = diagnostic.currentBounds
        and BearMod.WorldForest.contains(bear:getX(), bear:getY()) or false
    if diagnostic.currentBounds then
        local currentDetail = BearMod.WorldForest.validateDestination(
            bear:getX(), bear:getY(), z, now)
        diagnostic.currentValidation = currentDetail
            and currentDetail.reason or "no_detail"
    else
        diagnostic.currentValidation = "outside_index_bounds"
    end
    for d = 1, #distances do
        for a = 1, #angles do
            diagnostic.generated = diagnostic.generated + 1
            local cosine, sine = math.cos(angles[a]), math.sin(angles[a])
            local dirX = baseX * cosine - baseY * sine
            local dirY = baseX * sine + baseY * cosine
            local x = math.floor(bear:getX() + dirX * distances[d]) + 0.5
            local y = math.floor(bear:getY() + dirY * distances[d]) + 0.5
            if BearMod.WorldForest.contains(x, y) then
                local detail = BearMod.WorldForest.validateDestination(
                    x, y, z, now)
                local currentDx, currentDy = x - bear:getX(), y - bear:getY()
                local currentDistance = math.sqrt(
                    currentDx * currentDx + currentDy * currentDy)
                local lastDistance = math.huge
                if ai.retreatLastInteriorX and ai.retreatLastInteriorY then
                    local lastDx = x - ai.retreatLastInteriorX
                    local lastDy = y - ai.retreatLastInteriorY
                    lastDistance = math.sqrt(lastDx * lastDx + lastDy * lastDy)
                end
                if not detail or not detail.valid then
                    BearMod.Retreat.bumpDiagnosticReason(
                        diagnostic.validation,
                        detail and detail.reason or "no_detail")
                elseif currentDistance < minimumProgress then
                    diagnostic.progressReject = diagnostic.progressReject + 1
                elseif lastDistance < minimumProgress then
                    diagnostic.lastReject = diagnostic.lastReject + 1
                else
                    candidates[#candidates + 1] = {
                        x = x, y = y, z = z,
                        type = ai.retreatDestinationType or "WorldMapForest",
                        forest = true,
                        score = distances[d] - math.abs(angles[a]) * 2,
                    }
                end
            else
                diagnostic.outsideIndex = diagnostic.outsideIndex + 1
            end
        end
    end
    diagnostic.candidates = #candidates
    table.sort(candidates, function(left, right)
        return left.score > right.score
    end)
    local failedCache = BearMod.Retreat.failedCandidateCache(bear, now)
    local failedRetryMs = math.max(1000,
        tonumber(cfg.failedAStarRetryMs) or 8000)
    local astarCandidate, astarCandidateKey
    -- Resume the exact frontier saved on the previous simulation tick. A time
    -- slice is still planning, not a failed destination, so it must never be
    -- inserted into the failed-candidate cache.
    local incremental = ai.retreatInteriorIncremental
    if incremental and incremental.state and incremental.candidate then
        local resumedPath, resumedResult =
            BearMod.PathJobs.resumeShared(incremental.state)
        diagnostic.astar = tostring(resumedResult or "unknown")
        diagnostic.limitedOut = #candidates
        if resumedResult == "time_budget" then
            BearMod.Retreat.logInteriorDiagnostic(bear, ai, diagnostic,
                "planning", "astar_incremental", threatDistance,
                threatVisible)
            return nil, true
        end
        ai.retreatInteriorIncremental = nil
        if resumedPath and #resumedPath > 1
                and BearMod.Retreat.pathStaysInIndexedForest(resumedPath) then
            local resumedCandidate = incremental.candidate
            resumedCandidate.path = resumedPath
            resumedCandidate.destinationX = resumedCandidate.x
            resumedCandidate.destinationY = resumedCandidate.y
            resumedCandidate.destinationZ = resumedCandidate.z
            resumedCandidate.destinationType = resumedCandidate.type
            resumedCandidate.guidanceType = "forest_interior"
            BearMod.Retreat.logInteriorDiagnostic(bear, ai, diagnostic,
                "selected", "astar_incremental", threatDistance,
                threatVisible)
            return resumedCandidate, false
        end
        if resumedPath and #resumedPath > 1 then
            diagnostic.astar = "path_left_forest"
            diagnostic.astarLeavesForest = 1
        end
        if failedCache and incremental.key then
            failedCache[incremental.key] = now + failedRetryMs
        end
    end

    -- A cached high-scoring candidate must not hide every candidate behind it.
    -- Walk the sorted list until 'limit' uncached candidates have actually been
    -- tested, rather than inspecting only the first 'limit' array entries.
    local attempted = 0
    for i = 1, #candidates do
        local candidate = candidates[i]
        local candidateKey = string.format("%d:%d:%d",
            math.floor(candidate.x), math.floor(candidate.y),
            math.floor(candidate.z))
        if not failedCache or not failedCache[candidateKey] then
            if attempted >= limit then break end
            attempted = attempted + 1
            diagnostic.evaluated = diagnostic.evaluated + 1
            -- Try every cheap direct candidate before spending this tick's one
            -- bounded A* search. Endpoints alone are insufficient: a straight
            -- connector can cross a non-forest gap inside the broad cluster.
            local path, directReason = BearMod.Pathing.buildDirect(bear,
                candidate.x, candidate.y, candidate.z,
                tonumber(cfg.retreatDirectStep) or 0.5)
            if path and #path > 1
                    and BearMod.Retreat.pathStaysInIndexedForest(path) then
                candidate.path = path
                candidate.destinationX = candidate.x
                candidate.destinationY = candidate.y
                candidate.destinationZ = candidate.z
                candidate.destinationType = candidate.type
                candidate.guidanceType = "forest_interior"
                BearMod.Retreat.logInteriorDiagnostic(bear, ai, diagnostic,
                    "selected", "direct", threatDistance, threatVisible)
                ai.retreatInteriorIncremental = nil
                return candidate, false
            end
            if path and #path > 1 then
                diagnostic.directLeavesForest =
                    diagnostic.directLeavesForest + 1
            else
                BearMod.Retreat.bumpDiagnosticReason(diagnostic.direct,
                    directReason or (path and "short_path" or "no_path"))
            end
            if not astarCandidate then
                astarCandidate, astarCandidateKey = candidate, candidateKey
            end
        else
            diagnostic.cached = diagnostic.cached + 1
        end
    end
    diagnostic.limitedOut = math.max(0,
        #candidates - diagnostic.evaluated - diagnostic.cached)

    -- Start one persistent A* for the best direct-blocked candidate. The node
    -- budget may span many small frame slices; only a terminal search result is
    -- considered failure.
    if astarCandidate then
        local state, beginFailure = BearMod.Pathing.beginIncremental(bear,
            astarCandidate.x, astarCandidate.y, astarCandidate.z, nil,
            math.max(64, tonumber(cfg.retreatAStarNodeLimit) or 48),
            BearMod.Movement.breakCost("RETREAT"), nil)
        if state then
            ai.retreatInteriorIncremental = {
                key = astarCandidateKey,
                candidate = astarCandidate,
                state = state,
            }
            local path, astarResult = BearMod.PathJobs.resumeShared(state)
            diagnostic.astar = tostring(astarResult or "unknown")
            if astarResult == "time_budget" then
                BearMod.Retreat.logInteriorDiagnostic(bear, ai, diagnostic,
                    "planning", "astar_incremental", threatDistance,
                    threatVisible)
                return nil, true
            end
            ai.retreatInteriorIncremental = nil
            if path and #path > 1
                    and BearMod.Retreat.pathStaysInIndexedForest(path) then
                astarCandidate.path = path
                astarCandidate.destinationX = astarCandidate.x
                astarCandidate.destinationY = astarCandidate.y
                astarCandidate.destinationZ = astarCandidate.z
                astarCandidate.destinationType = astarCandidate.type
                astarCandidate.guidanceType = "forest_interior"
                BearMod.Retreat.logInteriorDiagnostic(bear, ai, diagnostic,
                    "selected", "astar_incremental", threatDistance,
                    threatVisible)
                return astarCandidate, false
            end
            if path and #path > 1 then
                diagnostic.astar = "path_left_forest"
                diagnostic.astarLeavesForest = 1
            end
        else
            diagnostic.astar = tostring(beginFailure or "begin_failed")
        end
        if failedCache then
            failedCache[astarCandidateKey] = now + failedRetryMs
        end
    end
    BearMod.Retreat.logInteriorDiagnostic(bear, ai, diagnostic,
        "none", "none", threatDistance, threatVisible)
    return nil, false
end

function BearMod.Retreat.isSafe(bear, threat, threatDistance, ai, now)
    local forestType = BearMod.Retreat.currentForestType(bear)
    if not forestType then return false, nil, false end
    local cfg = BearMod.RETREAT or {}
    now = tonumber(now) or BearMod.Clock.now()
    local safeDistance = tonumber(cfg.safeThreatDistance) or 18
    local sightCutoff = math.max(safeDistance,
        tonumber(cfg.safeThreatSightDistance) or 28)
    local detected = false
    if threat and threat.getSquare and threat:getSquare() then
        -- Safety is based on what the fleeing bear can realistically detect,
        -- not on an unlimited geometric ray cast from the player. This reuses
        -- the normal facing, range, engine visibility and obstacle checks.
        if threatDistance <= sightCutoff then
            detected = BearMod.Sensing.canDetect(bear, threat, "threat",
                threatDistance, sightCutoff)
        end
    end
    if threatDistance < safeDistance or detected then
        if ai then ai.retreatThreatLostAt = nil end
        return false, forestType, detected
    end
    if not ai then return true, forestType, false end
    ai.retreatThreatLostAt = ai.retreatThreatLostAt or now
    local settleMs = math.max(1000,
        tonumber(cfg.safeThreatLostSettleMs) or 3500)
    return now - ai.retreatThreatLostAt >= settleMs,
        forestType, false
end

function BearMod.Retreat.preferredDestination(ai, bear)
    if not ai.retreatDestinationX or not ai.retreatDestinationY then return nil end
    local destination = {
        x = ai.retreatDestinationX,
        y = ai.retreatDestinationY,
        z = ai.retreatDestinationZ or math.floor(bear:getZ()),
        type = ai.retreatDestinationType,
        forest = ai.retreatDestinationType ~= nil,
        clusterOriginX = ai.retreatForestOriginX,
        clusterOriginY = ai.retreatForestOriginY,
    }
    if BearMod.WorldForest.isRejected
            and BearMod.WorldForest.isRejected(bear, destination) then
        ai.retreatDestinationX, ai.retreatDestinationY,
            ai.retreatDestinationZ = nil, nil, nil
        ai.retreatDestinationType = nil
        ai.retreatForestOriginX, ai.retreatForestOriginY = nil, nil
        return nil
    end
    return destination
end

-- A route timeout or complete movement failure outside validated forest must
-- never become a recovery pause. Try the next tracked entry first; if none is
-- available, reject the stale refuge and force a fresh forest selection.
function BearMod.Retreat.replanOutsideForest(bear, ai, now, reason)
    if not bear or not ai then return false end
    local id = bear:getAnimalID()
    local cfg = BearMod.RETREAT or {}
    local destination = BearMod.Retreat.preferredDestination(ai, bear)
    local advanced = false
    if ai.retreatForestGoal and destination and BearMod.WorldForest
            and BearMod.WorldForest.advanceEntry then
        advanced = BearMod.WorldForest.advanceEntry(
            bear, destination, reason or "outside_forest", now) == true
    end
    if not advanced then
        if destination and BearMod.WorldForest
                and BearMod.WorldForest.rejectDestination then
            BearMod.WorldForest.rejectDestination(
                bear, destination, reason or "outside_forest", now)
        end
        if BearMod.WorldForest and BearMod.WorldForest.clearEntryPlan then
            BearMod.WorldForest.clearEntryPlan(bear)
        end
        ai.retreatDestinationX, ai.retreatDestinationY,
            ai.retreatDestinationZ = nil, nil, nil
        ai.retreatDestinationType = nil
        ai.retreatForestOriginX, ai.retreatForestOriginY = nil, nil
        ai.retreatForestGoal = false
    end
    BearMod.Retreat.RoutePlans[id] = nil
    BearMod.Pathing.clearPursuit(ai)
    ai.retreatPhase = "ESCAPE"
    ai.retreatPlanning = true
    ai.retreatForestEntered = false
    ai.retreatInteriorActive = false
    ai.retreatInteriorIncremental = nil
    ai.retreatInteriorFailures = 0
    ai.retreatRouteFailures = 0
    ai.retreatRetryAt = 0
    ai.retreatRecoveryUntil = nil
    ai.retreatRecoveryStartedAt = nil
    ai.retreatRecoveryApplied = nil
    ai.retreatHardUntil = now
        + math.max(30000, tonumber(cfg.hardTimeoutMs) or 90000)
    if ai.holdVisual then
        syncHoldAnim(bear, false)
        ai.holdVisual = false
    end
    BearMod.finishSpecialAnim(bear, "run")
    bear:getBehavior():setBlockMovement(false)
    bear:setVariable("animalRunning", true)
    bear:setVariable("bearChase", true)
    bear:setVariable("bearWalk", false)
    if DEBUG_AI_STATE or DEBUG_HEALTH then
        print(string.format(
            "BMRETREAT id=%s phase=outside_forest_replan reason=%s targetForest=%s currentForest=none action=%s",
            tostring(id), tostring(reason or "outside_forest"),
            tostring(destination ~= nil),
            advanced and "next_entry" or "new_forest"))
    end
    return true
end

function BearMod.Retreat.assignRoute(ai, route, bear, now)
    ai.retreatInteriorIncremental = nil
    ai.retreatGoalX, ai.retreatGoalY, ai.retreatGoalZ =
        route.x, route.y, route.z
    if route.guidanceType == "forest_interior" then
        -- An interior waypoint is only a local continuation inside the already
        -- selected forest. Do not replace the stable forest destination with
        -- it, otherwise the broad forest-arrival radius immediately accepts
        -- the new waypoint before the bear actually reaches it.
        ai.retreatInteriorActive = true
    else
        ai.retreatDestinationX, ai.retreatDestinationY,
            ai.retreatDestinationZ = route.destinationX,
                route.destinationY, route.destinationZ
        ai.retreatDestinationType = route.destinationType
        ai.retreatForestGoal = route.destinationType ~= nil
        ai.retreatForestEntered = false
        if route.destinationType ~= nil then
            local id = bear:getAnimalID()
            local entryPlan = BearMod.WorldForest
                and BearMod.WorldForest.EntryPlans
                and BearMod.WorldForest.EntryPlans[id]
            ai.retreatForestOriginX = route.forestOriginX
                or (entryPlan and entryPlan.originX)
                or ai.retreatForestOriginX or route.destinationX
            ai.retreatForestOriginY = route.forestOriginY
                or (entryPlan and entryPlan.originY)
                or ai.retreatForestOriginY or route.destinationY
        else
            ai.retreatForestOriginX, ai.retreatForestOriginY = nil, nil
        end
        ai.retreatInteriorActive = false
    end
    ai.pursuitPath, ai.pursuitPathIndex = route.path, 2
    ai.retreatSegments = (ai.retreatSegments or 0) + 1
    -- Receiving a path is not evidence that the bear could execute it.
    ai.retreatRouteFailures = ai.retreatRouteFailures or 0
    ai.retreatRetryAt = nil
    ai.retreatPlanning = false
    ai.retreatInteriorFailures = 0
    if ai.holdVisual then
        syncHoldAnim(bear, false)
        ai.holdVisual = false
    end
    BearMod.finishSpecialAnim(bear, "run")
    bear:getBehavior():setBlockMovement(false)
    BearMod.Retreat.persistState(bear, ai)
end

-- A local forest path can become unusable even though its centre ray is clear:
-- one side of the Bear37 footprint may touch a tree or structure. In that case
-- reject the current interior destination and let the normal candidate/path
-- builder choose a genuinely different destination on the next update.
function BearMod.Retreat.rejectBlockedInteriorGoal(bear, ai, now, reason)
    if not bear or not ai or not ai.retreatInteriorActive then return false end
    local goalX, goalY = ai.retreatGoalX, ai.retreatGoalY
    if goalX and goalY then
        local cache = BearMod.Retreat.failedCandidateCache(bear, now)
        if cache then
            local key = string.format("%d:%d:%d",
                math.floor(goalX), math.floor(goalY),
                math.floor(ai.retreatGoalZ or bear:getZ()))
            cache[key] = now + math.max(2000,
                tonumber((BearMod.RETREAT or {}).failedAStarRetryMs) or 8000)
        end
        ai.retreatLastInteriorX = goalX
        ai.retreatLastInteriorY = goalY
    end
    ai.retreatInteriorActive = false
    ai.retreatInteriorRetryAt = 0
    ai.retreatInteriorFailures = 0
    ai.retreatInteriorIncremental = nil
    BearMod.Pathing.clearPursuit(ai)
    if DEBUG_AI_STATE or DEBUG_HEALTH then
        print(string.format(
            "BMRETREAT id=%s phase=forest_interior result=blocked goal=%s,%s reason=%s next=replan",
            tostring(bear:getAnimalID()), tostring(goalX), tostring(goalY),
            tostring(reason or "need_detour")))
    end
    return true
end

function BearMod.Retreat.update(bear, ai, now)
    if not bear or not ai or ai.state ~= "RETREAT" then return false end
    local id = bear:getAnimalID()
    local cfg = BearMod.RETREAT or {}
    local threat = ai.retreatSource
    local threatValid = threat and threat.getSquare and threat:getSquare()
        and not threat:isDead()
    local threatDistance = math.huge
    if threatValid and math.floor(threat:getZ()) == math.floor(bear:getZ()) then
        local dx, dy = threat:getX() - bear:getX(), threat:getY() - bear:getY()
        threatDistance = math.sqrt(dx * dx + dy * dy)
        ai.retreatSourceX, ai.retreatSourceY, ai.retreatSourceZ =
            threat:getX(), threat:getY(), threat:getZ()
    end

    if ai.retreatPhase == "STABILIZE" then
        if threatDistance <= (tonumber(cfg.recoveryThreatDistance) or 6) then
            local route, pending, destination, planningStatus =
                BearMod.Retreat.findSafeRoute(bear, threat)
            if route then
                ai.retreatPhase = "ESCAPE"
                BearMod.Retreat.assignRoute(ai, route, bear, now)
                ai.retreatHardUntil = now
                    + math.max(30000, tonumber(cfg.hardTimeoutMs) or 90000)
                ai.holdVisual = false
                BearMod.finishSpecialAnim(bear, "run")
                bear:getBehavior():setBlockMovement(false)
                return true
            end
            if pending then
                ai.retreatPhase = "ESCAPE"
                ai.retreatPlanning = true
                ai.retreatRetryAt = now
                    + BearMod.Retreat.planningRetryDelay(planningStatus)
                ai.retreatDestinationX = destination and destination.x or nil
                ai.retreatDestinationY = destination and destination.y or nil
                ai.retreatDestinationZ = destination and destination.z or nil
                ai.retreatDestinationType = destination
                    and destination.type or nil
                ai.retreatHardUntil = now
                    + math.max(30000,
                        tonumber(cfg.hardTimeoutMs) or 90000)
                ai.holdVisual = false
                BearMod.finishSpecialAnim(bear, "run")
                bear:getBehavior():setBlockMovement(false)
                return true
            end
            local fighting = setAIState(id, "CHARGE", threat,
                "retreat_cornered")
            fighting.combatUntil = now + COMBAT_MEMORY_MS
            fighting.committedChargeUntil = now
                + (BearMod.PLAYER_HIT_RETALIATION_MS or 5000)
            BearMod.ChargeArmed[id] = true
            BearMod.finishSpecialAnim(bear, "run")
            return true
        end
        if now < (ai.retreatRecoveryUntil or 0) then
            bear:getBehavior():setBlockMovement(true)
            bear:stopAllMovementNow()
            return true
        end
        local recovered, recoveryResult =
            BearMod.Health.applyStabilizationRecovery(bear, ai, now)
        if DEBUG_AI_STATE or DEBUG_HEALTH then
            local health, maximum, stage = BearMod.Health.ensure(bear)
            print(string.format(
                "BMRETREAT id=%s phase=stabilize_complete duration=%d recover=%.2f result=%s hp=%.2f/%.2f stage=%s",
                tostring(id), now - (ai.retreatRecoveryStartedAt or now),
                recovered, tostring(recoveryResult), health, maximum,
                tostring(stage)))
        end
        if recoveryResult == "not_forest" then
            return BearMod.Retreat.replanOutsideForest(
                bear, ai, now, "stabilize_not_forest")
        end
        local roaming = setAIState(id, "ROAM", nil, "retreat_recovered")
        BearMod.Health.startConvalescence(bear, roaming, now)
        roaming.settleUntil = now + 500
        roaming.nextThreatScanAt = 0
        BearMod.ChargeArmed[id] = false
        bear:setVariable("bearWalk", true)
        if roaming.holdVisual then
            syncHoldAnim(bear, false)
            roaming.holdVisual = false
        end
        return true
    end

    -- Migrate old in-memory offscreen waits; save restoration already unblocks
    -- movement and replans the persisted forest destination.
    if ai.retreatOffscreenWaiting then
        ai.retreatOffscreenWaiting = nil
        ai.retreatPlanning = true
        ai.retreatRetryAt = now
        bear:getBehavior():setBlockMovement(false)
        BearMod.finishSpecialAnim(bear, "run")
    end
    local nextNode = ai.pursuitPath
        and ai.pursuitPath[ai.pursuitPathIndex or 2]
    if nextNode and BearMod.Retreat.waitForTerrain(bear, ai, now,
            nextNode.x, nextNode.y, nextNode.z) then
        return true
    end

    if ai.retreatPlanning and ai.retreatForestEntered then
        -- Once the bear has physically entered the selected forest, the old
        -- road/entry destination is no longer a valid fallback target.
        ai.retreatPlanning = false
        BearMod.Retreat.RoutePlans[id] = nil
    end
    if ai.retreatPlanning then
        if now < (ai.retreatRetryAt or 0) then
            bear:getBehavior():setBlockMovement(true)
            bear:stopAllMovementNow()
            return true
        end
        local route, pending, _, planningStatus = BearMod.Retreat.findSafeRoute(bear,
            threatValid and threat or nil,
            BearMod.Retreat.preferredDestination(ai, bear))
        if route then
            BearMod.Retreat.assignRoute(ai, route, bear, now)
            return true
        end
        if pending then
            ai.retreatRetryAt = now
                + BearMod.Retreat.planningRetryDelay(planningStatus)
            if planningStatus == "terrain_pending" then
                ai.retreatHardUntil = now + 90000
            end
            bear:getBehavior():setBlockMovement(true)
            bear:stopAllMovementNow()
            if not ai.holdVisual then
                syncHoldAnim(bear, true)
                ai.holdVisual = true
            end
            bear:setVariable("animalRunning", false)
            bear:setVariable("bearChase", false)
            bear:setVariable("bearWalk", false)
            return true
        end
        ai.retreatPlanning = false
        if ai.holdVisual then
            syncHoldAnim(bear, false)
            ai.holdVisual = false
        end
        bear:getBehavior():setBlockMovement(false)
        ai.retreatRetryAt = now + math.max(500,
            tonumber(cfg.routeRetryMs) or 1000)
    end

    local safe, forestType, threatVisible = BearMod.Retreat.isSafe(
        bear, threatValid and threat or nil, threatDistance, ai, now)
    local arrivalDistance = BearMod.Retreat.forestArrivalDistance(ai, bear)
    local arrivalRadius = math.max(1,
        tonumber(cfg.forestArrivalRadius) or 3)
    local interiorArrivalRadius = math.max(0.25,
        tonumber(cfg.forestInteriorArrivalRadius) or 0.75)
    local goalDistance = math.sqrt(
        ((ai.retreatGoalX or bear:getX()) - bear:getX()) ^ 2
        + ((ai.retreatGoalY or bear:getY()) - bear:getY()) ^ 2)
    if forestType and ai.retreatForestGoal then
        ai.retreatForestEntered = true
    end
    if safe then
        ai.retreatForestGoal = true
        BearMod.Retreat.beginRecovery(bear, ai, now, "forest_safe")
        return true
    end

    -- Reaching the selected forest and being safe are separate events. Keep
    -- the selected forest stable at its edge instead of discarding it and
    -- launching another global forest search. If the threat is already far
    -- and out of sight, the validated destination itself is sufficient even
    -- when the bear stopped on a boundary tile. Otherwise make one bounded
    -- attempt to move deeper into the same indexed forest.
    if ai.retreatInteriorActive and goalDistance <= interiorArrivalRadius then
        -- The local interior waypoint has genuinely been reached. Preserve the
        -- original forest destination and choose a different, deeper waypoint
        -- on the next update if the threat can still see the bear.
        ai.retreatLastInteriorX = ai.retreatGoalX
        ai.retreatLastInteriorY = ai.retreatGoalY
        ai.retreatInteriorArrivals =
            (ai.retreatInteriorArrivals or 0) + 1
        ai.retreatInteriorActive = false
        ai.retreatInteriorRetryAt = 0
        ai.retreatInteriorIncremental = nil
        BearMod.Pathing.clearPursuit(ai)
        if DEBUG_AI_STATE or DEBUG_HEALTH then
            print(string.format(
                "BMRETREAT id=%s phase=forest_interior result=arrived distance=%.3f next=replan",
                tostring(id), goalDistance))
        end
    end
    -- The broad forest-arrival radius describes the selected habitat region;
    -- it must not interrupt a still-active connector segment while the bear is
    -- still outside the indexed forest.  That used to stop bears roughly
    -- three squares short of the forest point, then misclassify the planned
    -- pause as an interior-path failure.  Enter arrival/interior handling only
    -- after the bear is physically inside validated forest or has genuinely
    -- reached the current local waypoint.
    local forestArrivalReady = forestType ~= nil
        or goalDistance <= interiorArrivalRadius
    if not ai.retreatInteriorActive and ai.retreatForestGoal
            and arrivalDistance <= arrivalRadius
            and not forestArrivalReady then
        if (DEBUG_AI_STATE or DEBUG_HEALTH)
                and now >= (ai.retreatArrivalDeferredLogAt or 0) then
            ai.retreatArrivalDeferredLogAt = now + 1000
            print(string.format(
                "BMRETREAT id=%s phase=forest_arrival_deferred arrival=%.3f goal=%.3f forest=%s path=%s",
                tostring(id), arrivalDistance, goalDistance,
                tostring(forestType or "none"),
                tostring(ai.pursuitPath ~= nil)))
        end
    end
    local interiorSearchReady = ai.retreatForestEntered == true
        or (forestArrivalReady and arrivalDistance <= arrivalRadius)
    if not ai.retreatInteriorActive and interiorSearchReady
            and ai.retreatForestGoal then
        local distanceSafe = threatDistance >=
            (tonumber(cfg.safeThreatDistance) or 18)
        -- After reaching at least one validated interior waypoint, a bear that
        -- has gained distance and no longer detects its pursuer should settle
        -- briefly in place. Dense forest commonly blocks every straight ray;
        -- demanding another path while the safety grace timer runs only makes
        -- the bear collide with trees instead of using the cover it found.
        local settlingInCover = forestType and distanceSafe
            and not threatVisible
            and (ai.retreatInteriorArrivals or 0) > 0
        if settlingInCover then
            ai.retreatInteriorIncremental = nil
            BearMod.Pathing.clearPursuit(ai)
            bear:getBehavior():setBlockMovement(true)
            bear:stopAllMovementNow()
            syncHoldAnim(bear, true)
            ai.holdVisual = true
            bear:setVariable("animalRunning", false)
            bear:setVariable("bearChase", false)
            bear:setVariable("bearWalk", false)
            if (DEBUG_AI_STATE or DEBUG_HEALTH)
                    and now >= (ai.retreatSettleLogAt or 0) then
                ai.retreatSettleLogAt = now + 1000
                print(string.format(
                    "BMRETREAT id=%s phase=forest_cover_settle elapsed=%d required=%d threatDistance=%.1f",
                    tostring(id),
                    now - (ai.retreatThreatLostAt or now),
                    math.max(1000,
                        tonumber(cfg.safeThreatLostSettleMs) or 3500),
                    threatDistance))
            end
            return true
        end
        if now >= (ai.retreatInteriorRetryAt or 0) then
            -- A failed interior candidate must not freeze the bear at the
            -- boundary for the full configured retry interval. Keep the
            -- existing escape route active and retry at a modest cadence.
            if not ai.retreatInteriorIncremental then
                ai.retreatInteriorRetryAt = now + math.max(1000,
                    math.min(2000,
                        tonumber(cfg.forestInteriorRetryMs) or 8000))
            end
            local interior, interiorPending =
                BearMod.Retreat.findInteriorDestination(
                bear, threatValid and threat or nil, ai, now,
                threatDistance, threatVisible)
            if interior then
                BearMod.Retreat.assignRoute(ai, interior, bear, now)
                if DEBUG_AI_STATE or DEBUG_HEALTH then
                    print(string.format(
                        "BMRETREAT id=%s phase=forest_interior goal=%.1f,%.1f visible=%s threatDistance=%.1f",
                        tostring(id), interior.x, interior.y,
                        tostring(threatVisible), threatDistance))
                end
                return true
            end
            if interiorPending then
                -- Spread persistent A* slices across ticks. This retains the
                -- frontier without spending a full 4 ms on every rendered
                -- frame while the bear is stationary under cover.
                ai.retreatInteriorRetryAt = now + 50
                bear:getBehavior():setBlockMovement(true)
                bear:stopAllMovementNow()
                return true
            end
            ai.retreatInteriorFailures =
                (ai.retreatInteriorFailures or 0) + 1
            if ai.retreatInteriorFailures >= math.max(1,
                    tonumber(cfg.forestInteriorCandidateLimit) or 4) then
                if ai.retreatForestEntered and forestType then
                    -- Candidate exhaustion does not invalidate a refuge the bear
                    -- is physically standing in. Keep it and rotate through the
                    -- failed-candidate cache on later retries.
                    ai.retreatInteriorFailures = 0
                else
                    local rejected = {
                        x = ai.retreatDestinationX,
                        y = ai.retreatDestinationY,
                        z = ai.retreatDestinationZ or math.floor(bear:getZ()),
                        type = ai.retreatDestinationType,
                    }
                    if BearMod.WorldForest.rejectDestination then
                        BearMod.WorldForest.rejectDestination(bear, rejected,
                            "forest_interior_blocked", now)
                    end
                    ai.retreatDestinationX, ai.retreatDestinationY,
                        ai.retreatDestinationZ = nil, nil, nil
                    ai.retreatDestinationType = nil
                    ai.retreatForestGoal = false
                    ai.retreatForestEntered = false
                    ai.retreatForestOriginX, ai.retreatForestOriginY = nil, nil
                    ai.retreatInteriorFailures = 0
                    ai.retreatPlanning = true
                    if DEBUG_AI_STATE or DEBUG_HEALTH then
                        print(string.format(
                            "BMRETREAT id=%s phase=forest_interior result=reselect",
                            tostring(id)))
                    end
                end
            end
        end
        -- No interior route was available this tick. Remain in the selected
        -- forest and retry the normal interior candidate search; do not invent
        -- a one-step sideways fallback that can oscillate between two points.
        if ai.holdVisual then
            syncHoldAnim(bear, false)
            ai.holdVisual = false
        end
        if ai.retreatForestEntered then
            -- Stay in the forest and retry an interior candidate; never feed
            -- the obsolete entry point back into the ordinary route planner.
            bear:getBehavior():setBlockMovement(true)
            bear:stopAllMovementNow()
            syncHoldAnim(bear, true)
            ai.holdVisual = true
            bear:setVariable("animalRunning", false)
            bear:setVariable("bearChase", false)
            bear:setVariable("bearWalk", false)
            return true
        end
    end

    -- A fixed duration must never be the normal reason a bear stops in town.
    -- The watchdog only resolves a genuinely broken escape after 90 seconds.
    if now >= (ai.retreatHardUntil or math.huge) then
        if threatValid and threatDistance <=
                (tonumber(cfg.recoveryThreatDistance) or 6) then
            local fighting = setAIState(id, "CHARGE", threat,
                "retreat_watchdog_cornered")
            fighting.combatUntil = now + COMBAT_MEMORY_MS
            BearMod.ChargeArmed[id] = true
            BearMod.finishSpecialAnim(bear, "run")
        else
            if forestType then
                BearMod.Retreat.beginRecovery(
                    bear, ai, now, "forest_watchdog")
            else
                BearMod.Retreat.replanOutsideForest(
                    bear, ai, now, "escape_watchdog_not_forest")
            end
        end
        return true
    end

    if goalDistance <= 0.75 and now >= (ai.retreatRetryAt or 0) then
        -- Finish the final fraction first. A successful step keeps the current
        -- path; a real collision clears it and falls through to the ordinary
        -- direct/micro-A* candidate search below. Do not run A* merely because
        -- a completed waypoint happens to be less than one square away.
        local nearGoalMoved, _, nearGoalResult = BearMod.Pathing.followPursuit(
            bear, ai, true, RUN_STEP)
        if nearGoalMoved then
            ai.retreatRouteFailures = 0
            return true
        end
        if nearGoalResult == BearMod.Movement.Result.NEED_DETOUR
                and BearMod.Retreat.rejectBlockedInteriorGoal(
                    bear, ai, now, "near_goal_footprint") then
            return true
        end

        local route, pending, _, planningStatus = BearMod.Retreat.findSafeRoute(bear,
            threatValid and threat or nil,
            BearMod.Retreat.preferredDestination(ai, bear))
        if route then
            BearMod.Retreat.assignRoute(ai, route, bear, now)
            if DEBUG_AI_STATE or DEBUG_HEALTH then
                print(string.format(
                    "BMRETREAT id=%s phase=segment count=%d forestNow=%s visible=%s goal=%.2f,%.2f destination=%s guidance=%s routeProgress=%s@%s/%s",
                    tostring(id), ai.retreatSegments or 0,
                    tostring(forestType or "none"), tostring(threatVisible),
                    route.x, route.y,
                    tostring(route.destinationType or "directional"),
                    tostring(route.guidanceType or "direct"),
                    tostring(route.guidanceIndex or "-"),
                    route.guidanceT and string.format("%.3f",
                        route.guidanceT) or "-",
                    tostring(route.guidanceCount or "-")))
            end
            return true
        end
        if pending then
            ai.retreatPlanning = true
            ai.retreatRetryAt = now
                + BearMod.Retreat.planningRetryDelay(planningStatus)
            bear:stopAllMovementNow()
            return true
        end
        ai.retreatRetryAt = now + math.max(500,
            tonumber(cfg.routeRetryMs) or 1000)
    end

    -- Retreat is already a committed survival response, so it starts at the
    -- authored run speed instead of remaining at CHARGE's acceleration floor.
    local moved, _, pursuitResult = BearMod.Pathing.followPursuit(
        bear, ai, true, RUN_STEP)
    if moved then
        ai.retreatRouteFailures = 0
        return true
    end
    if pursuitResult == BearMod.Movement.Result.NEED_DETOUR
            and BearMod.Retreat.rejectBlockedInteriorGoal(
                bear, ai, now, "path_footprint") then
        return true
    end

    if now < (ai.retreatRetryAt or 0) then
        bear:stopAllMovementNow()
        return true
    end
    local maximumFailures = math.max(2,
        tonumber(cfg.maximumRouteFailures) or 6)
    if (ai.retreatRouteFailures or 0) < maximumFailures then
        ai.retreatReplans = (ai.retreatReplans or 0) + 1
        local route, pending, _, planningStatus = BearMod.Retreat.findSafeRoute(bear,
            threatValid and threat or nil,
            BearMod.Retreat.preferredDestination(ai, bear))
        if route then
            BearMod.Retreat.assignRoute(ai, route, bear, now)
            return true
        end
        if pending then
            ai.retreatPlanning = true
            ai.retreatRetryAt = now
                + BearMod.Retreat.planningRetryDelay(planningStatus)
            bear:stopAllMovementNow()
            return true
        end
        ai.retreatRouteFailures = (ai.retreatRouteFailures or 0) + 1
        ai.retreatRetryAt = now + math.max(500,
            tonumber(cfg.routeRetryMs) or 1000)
        return true
    end
    if ai.retreatForestGoal and BearMod.WorldForest
            and BearMod.WorldForest.advanceEntry then
        local destination = BearMod.Retreat.preferredDestination(ai, bear)
        local advanced = destination and BearMod.WorldForest.advanceEntry(
            bear, destination, "movement_blocked", now)
        if advanced then
            ai.retreatRouteFailures = 0
            ai.retreatPlanning = true
            ai.pursuitPath, ai.pursuitPathIndex = nil, nil
            bear:stopAllMovementNow()
            return true
        end
    end
    if threatDistance <= (tonumber(cfg.recoveryThreatDistance) or 6)
            and threatValid then
        local fighting = setAIState(id, "CHARGE", threat,
            "retreat_route_blocked")
        fighting.combatUntil = now + COMBAT_MEMORY_MS
        BearMod.ChargeArmed[id] = true
        BearMod.finishSpecialAnim(bear, "run")
    else
        if BearMod.Retreat.currentForestType(bear) then
            BearMod.Retreat.beginRecovery(bear, ai, now, "route_blocked")
        else
            BearMod.Retreat.replanOutsideForest(
                bear, ai, now, "route_blocked_not_forest")
        end
    end
    return true
end

function BearMod.Noise.deterministicRoll(bear, sound)
    local token = tostring(bear and bear:getAnimalID() or 0) .. ":"
        .. tostring(sound and (sound.key or sound.memoryKey) or "sound")
    local hash = 0
    for i = 1, #token do
        hash = math.fmod(hash * 33 + string.byte(token, i), 10007)
    end
    return hash / 10007
end

function BearMod.Noise.buildFleePath(bear, sound, desiredDistance,
        candidateIndex)
    if not bear or not sound then return nil, nil, nil, nil, true end
    local profile = BearMod.isDebug("SOUND")
    local profileStartedAt = profile and getTimestampMs() or 0
    local dx, dy = bear:getX() - sound.x, bear:getY() - sound.y
    local length = math.sqrt(dx * dx + dy * dy)
    if length <= 0.001 then
        local forward = bear:getForwardDirection()
        dx = forward and forward:getX() or 1
        dy = forward and forward:getY() or 0
        length = math.sqrt(dx * dx + dy * dy)
    end
    dx, dy = dx / math.max(0.001, length), dy / math.max(0.001, length)
    local angles = { 0, 0.52, -0.52, 1.05, -1.05, 1.57, -1.57 }
    local segmentMin = BearMod.Pathing.FLEE_SEGMENT_DISTANCE_MIN or 3.0
    local segmentMax = BearMod.Pathing.FLEE_SEGMENT_DISTANCE_MAX or 5.0
    desiredDistance = math.max(1.5, math.min(segmentMax,
        tonumber(desiredDistance) or segmentMin))
    local distances = { desiredDistance,
        math.min(desiredDistance, math.max(2.5, desiredDistance * 0.75)),
        math.min(desiredDistance, 2.0) }
    local total = #angles * #distances
    local index = math.max(1, math.floor(tonumber(candidateIndex) or 1))
    if index > total then return nil, nil, nil, index, true end
    local d = math.floor((index - 1) / #angles) + 1
    local a = math.fmod(index - 1, #angles) + 1
    local cosine, sine = math.cos(angles[a]), math.sin(angles[a])
    local rx = dx * cosine - dy * sine
    local ry = dx * sine + dy * cosine
    local gx = bear:getX() + rx * distances[d]
    local gy = bear:getY() + ry * distances[d]
    local path, pathStatus, failure = BearMod.PathJobs.request(bear,
        "noise_flee", gx, gy, math.floor(bear:getZ()), {
            minRadius = 0, maxRadius = 0,
            maxNodes = BearMod.Pathing.FLEE_PATH_MAX_NODES or 16,
            allowBreakables = BearMod.Movement.breakCost("FLEE"),
            retryMs = BearMod.Pathing.FLEE_PATH_RETRY_MS or 50,
        })
    local elapsed = profile and (getTimestampMs() - profileStartedAt) or 0
    if profile then
        print(string.format(
            "BMNOISEPERF id=%s phase=flee_path_tick result=%s candidate=%d/%d elapsedMs=%d budget=%d reason=%s distance=%.2f angle=%.2f nodes=%s goal=%.2f,%.2f",
            tostring(bear:getAnimalID()), path and "success" or "failed",
            index, total, elapsed,
            BearMod.Pathing.FLEE_PATH_MAX_NODES or 16,
            tostring(pathStatus == "PENDING" and "pending"
                or failure or "none"), distances[d], angles[a],
            path and tostring(#path) or "nil", gx, gy))
    end
    if pathStatus == "PENDING" then
        return nil, gx, gy, index, false, d == #distances
    end
    return path, gx, gy, index + 1, index >= total, d == #distances
end

function BearMod.Noise.startFleeRoute(bear, ai, pending, path, goalX,
        goalY, now, shortFallback)
    local sound = pending.sound
    local id = bear:getAnimalID()
    BearMod.PathJobs.cancel(bear, "noise_flee")
    ai = setAIState(id, "FLEE", nil, "aversive_sound")
    ai.goal = nil
    if not pending.continuation then
        BearMod.Noise.consumeHeardSound(ai, sound, now)
        if BearMod.isDebug("SOUND") then
            print(string.format(
                "BMNOISE id=%s phase=flee_sound_consumed key=%s",
                tostring(id), tostring(sound.worldSoundKey or sound.key)))
        end
    end
    ai.pendingFleeRoute = nil
    ai.fleeSegmentRouteFailed = nil
    ai.fleeUntil = pending.fleeUntil
        or (now + math.floor(pending.duration))
    ai.fleeSourceX, ai.fleeSourceY = sound.x, sound.y
    ai.fleeGoalX, ai.fleeGoalY = goalX, goalY
    ai.fleeShortFallback = shortFallback == true
    ai.fleeDistanceRemaining = math.max(0,
        tonumber(pending.remainingDistance) or pending.desiredDistance or 0)
    ai.fleeSegmentStartX, ai.fleeSegmentStartY = bear:getX(), bear:getY()
    ai.fleeSegments = (tonumber(pending.segments) or 0) + 1
    ai.fleeRouteContext = {
        key = pending.key,
        weaponShotKey = pending.weaponShotKey,
        shotAt = pending.shotAt,
        sound = sound,
        effective = pending.effective,
        chance = pending.chance,
        roll = pending.roll,
        adaptation = pending.adaptation,
        adaptedAfter = pending.adaptedAfter,
        hunger = pending.hunger,
        encounterAvoid = pending.encounterAvoid == true,
        encounterPlayerKey = pending.encounterPlayerKey,
    }
    ai.fleeEncounterAvoid = pending.encounterAvoid == true
    ai.fleeEncounterPlayerKey = pending.encounterPlayerKey
    ai.pursuitPath, ai.pursuitPathIndex = path, 2
    ai.runStartedAt = now
    ai.lastHeardKey = sound.key
    BearMod.ChargeArmed[id] = false
    BearMod.finishSpecialAnim(bear, "run")
    setAlertAnim(bear, nil)
    bear:getBehavior():setBlockMovement(false)
    if isServer() then
        BearMod.sendVisualEvent(bear, "locomotionAnim", { mode = "run" })
    end
    if BearMod.isDebug("SOUND") then
        print(string.format(
            "BMNOISE id=%s phase=%s category=%s effective=%.3f chance=%.3f roll=%.3f adaptation=%.3f>%.3f hunger=%.2f remainingMs=%d remainingDistance=%.2f segmentDistance=%.2f shortFallback=%s routeDelayMs=%d attempts=%d segment=%d",
            tostring(id), pending.continuation and "flee_segment" or "flee",
            tostring(sound.noiseCategory), pending.effective, pending.chance,
            pending.roll, pending.adaptation,
            pending.adaptedAfter, pending.hunger,
            math.max(0, ai.fleeUntil - now), ai.fleeDistanceRemaining,
            pending.segmentDistance,
            tostring(shortFallback == true), now - pending.startedAt,
            math.max(0, (pending.candidateIndex or 2) - 1),
            ai.fleeSegments))
    end
    return true
end

function BearMod.Noise.updatePendingFleeRoute(bear, ai, now,
        visibleThreatDistance)
    local pending = ai and ai.pendingFleeRoute
    if not pending then return false end
    if pending.weaponShotKey
            and BearMod.Noise.weaponShotHit(bear, ai, pending.sound) then
        BearMod.PathJobs.cancel(bear, "noise_flee")
        ai.pendingFleeRoute = nil
        if pending.continuation then ai.fleeSegmentRouteFailed = true end
        ai.lastAversiveSoundKey = pending.key
        return false
    end
    local encounterEmergency = tonumber(
        (BearMod.FIRST_ENCOUNTER or {}).avoidEmergencyDistance) or 2.2
    if visibleThreatDistance
            and ((pending.encounterAvoid == true
                    and visibleThreatDistance <= encounterEmergency)
                or (pending.encounterAvoid ~= true
                    and visibleThreatDistance
                        <= BearMod.Goals.DIRECT_THREAT_RADIUS)) then
        BearMod.PathJobs.cancel(bear, "noise_flee")
        ai.pendingFleeRoute = nil
        if pending.continuation then ai.fleeSegmentRouteFailed = true end
        if BearMod.isDebug("SOUND") then
            print(string.format(
                "BMNOISE id=%s phase=flee_route_cancel reason=direct_threat key=%s",
                tostring(bear:getAnimalID()), tostring(pending.key)))
        end
        return false
    end
    if now < (pending.nextAttemptAt or 0) then return false end
    if now - (pending.startedAt or now)
            > (BearMod.Pathing.FLEE_PATH_MAX_AGE_MS or 900) then
        BearMod.PathJobs.cancel(bear, "noise_flee")
        ai.pendingFleeRoute = nil
        if pending.continuation then ai.fleeSegmentRouteFailed = true end
        if BearMod.isDebug("SOUND") then
            print(string.format(
                "BMNOISE id=%s phase=no_route reason=timeout attempts=%d elapsedMs=%d category=%s",
                tostring(bear:getAnimalID()),
                math.max(0, (pending.candidateIndex or 1) - 1),
                now - (pending.startedAt or now),
                tostring(pending.sound.noiseCategory)))
        end
        return false
    end
    local path, goalX, goalY, nextIndex, finished, shortFallback =
        BearMod.Noise.buildFleePath(bear, pending.sound,
            pending.segmentDistance, pending.candidateIndex)
    pending.candidateIndex = nextIndex or ((pending.candidateIndex or 1) + 1)
    if path and #path > 1 then
        return BearMod.Noise.startFleeRoute(bear, ai, pending, path,
            goalX, goalY, now, shortFallback)
    end
    if finished then
        BearMod.PathJobs.cancel(bear, "noise_flee")
        ai.pendingFleeRoute = nil
        if pending.continuation then ai.fleeSegmentRouteFailed = true end
        if BearMod.isDebug("SOUND") then
            print(string.format(
                "BMNOISE id=%s phase=no_route reason=candidates_exhausted attempts=%d elapsedMs=%d category=%s effective=%.3f adaptation=%.3f",
                tostring(bear:getAnimalID()),
                math.max(0, (pending.candidateIndex or 1) - 1),
                now - (pending.startedAt or now),
                tostring(pending.sound.noiseCategory), pending.effective,
                pending.adaptation))
        end
        return false
    end
    pending.nextAttemptAt = now
        + (BearMod.Pathing.FLEE_PATH_RETRY_MS or 50)
    return false
end


function BearMod.Noise.updatePendingWeaponFlee(bear, ai, now,
        visibleThreatDistance)
    local pending = ai and ai.pendingWeaponFlee
    if not pending then return false end
    if BearMod.Noise.weaponShotHit(bear, ai, pending.sound) then
        ai.pendingWeaponFlee = nil
        ai.lastAversiveSoundKey = pending.key
        return false
    end
    if now < (pending.dueAt or now) then return false end
    ai.pendingWeaponFlee = nil
    pending.sound.weaponDecisionReady = true
    return BearMod.Noise.tryStartFlee(bear, ai, pending.sound, now,
        visibleThreatDistance)
end

function BearMod.Noise.tryStartFlee(bear, ai, sound, now,
        visibleThreatDistance)
    if not bear or not ai or not sound or not sound.aversive then return false end
    local eventKey = sound.weaponShotKey or sound.key or sound.memoryKey
    if ai.lastAversiveSoundKey == eventKey then return false end
    if ai.pendingFleeRoute then return false end

    local cfg = BearMod.NOISE_AVERSION or {}
    if sound.weaponShotKey and not sound.weaponDecisionReady then
        if BearMod.Noise.weaponShotHit(bear, ai, sound) then
            ai.pendingWeaponFlee = nil
            ai.lastAversiveSoundKey = eventKey
            return false
        end
        local dueAt = (tonumber(sound.weaponShotAt) or now)
            + (tonumber(cfg.weaponDecisionDelayMs) or 200)
        if now < dueAt then
            if not ai.pendingWeaponFlee
                    or ai.pendingWeaponFlee.key ~= eventKey then
                ai.pendingWeaponFlee = {
                    key = eventKey,
                    shotAt = tonumber(sound.weaponShotAt) or now,
                    dueAt = dueAt,
                    sound = sound,
                }
                if BearMod.isDebug("SOUND") then
                    print(string.format(
                        "BMNOISE id=%s phase=weapon_pending key=%s delay=%d",
                        tostring(bear:getAnimalID()), tostring(eventKey),
                        math.max(0, dueAt - now)))
                end
            end
            return false
        end
        sound.weaponDecisionReady = true
        ai.pendingWeaponFlee = nil
    end
    ai.lastAversiveSoundKey = eventKey

    local adaptation = tonumber(sound.adaptation) or 0
    local hunger = ensureBearNeeds(bear)
    local hungerFactor = hunger >= HUNGER_DESPERATE and 0.15
        or (hunger >= HUNGER_ACTIVE and 0.70 or 1.00)
    local stateFactor = 1.00
    if visibleThreatDistance
            and visibleThreatDistance <= BearMod.Goals.DIRECT_THREAT_RADIUS then
        stateFactor = 0
    elseif sound.weaponShotKey then
        -- A confirmed miss outside the immediate danger bubble is a credible
        -- deterrent even while the bear was charging. A confirmed hit is
        -- removed by the short pending-decision window above.
        stateFactor = 1.00
    elseif BearMod.Brain.isCombat(ai, "STRIKE")
            or BearMod.Brain.isCombat(ai, "FOLLOW_THROUGH")
            or BearMod.Brain.isCombat(ai, "TURN") then
        stateFactor = 0.10
    elseif BearMod.Brain.isCombat(ai, "CHARGE")
            or (ai.state == "HUNT" and ai.huntPhase == "RUSH") then
        stateFactor = 0.15
    elseif BearMod.Brain.isCombat(ai) then
        stateFactor = 0.55
    elseif ai.state == "FORAGE"
            or (ai.state == "HUNT" and ai.huntPhase == "FEED") then
        stateFactor = 0.35
    end

    local radiusScale = (tonumber(sound.radius) or 0)
        / math.max(1, tonumber(cfg.loudRadius) or 50)
    local volumeScale = (tonumber(sound.volume) or 0)
        / math.max(1, tonumber(cfg.loudVolume) or 50)
    local proximity = 1 - math.min(1, (tonumber(sound.distance) or 0)
        / math.max(1, tonumber(sound.heardRadius) or 1))
    local raw = math.min(1.25, math.max(radiusScale, volumeScale)
        * (0.65 + 0.35 * proximity))
    local fleeBias = tonumber(bear:getModData().BearModFleeBias) or 0
    local effective = (raw * math.max(0.1, 1 - adaptation * 0.75)
        + fleeBias) * hungerFactor * stateFactor
    local threshold = tonumber(cfg.fleeThreshold) or 0.32
    local guaranteed = tonumber(cfg.guaranteedThreshold) or 0.60
    local chance = effective >= guaranteed and 1
        or math.max(0, math.min(1,
            (effective - threshold) / math.max(0.01, guaranteed - threshold)))
    local roll = BearMod.Noise.deterministicRoll(bear, sound)
    local adaptedAfter = BearMod.Noise.recordExposure(
        bear, sound.noiseCategory)

    if effective < threshold or roll > chance then
        if BearMod.isDebug("SOUND") then
            print(string.format(
                "BMNOISE id=%s phase=resist category=%s effective=%.3f chance=%.3f roll=%.3f adaptation=%.3f>%.3f hunger=%.2f state=%s",
                tostring(bear:getAnimalID()), tostring(sound.noiseCategory),
                effective, chance, roll, adaptation, adaptedAfter, hunger,
                tostring(ai.state)))
        end
        return false
    end

    local minDistance = tonumber(cfg.fleeDistanceMin) or 8
    local maxDistance = tonumber(cfg.fleeDistanceMax) or 14
    local desiredDistance = (minDistance
        + (maxDistance - minDistance) * math.min(1, effective))
        * math.max(0.55, 1 - adaptation * 0.35)
    local minDuration = tonumber(cfg.fleeDurationMinMs) or 3200
    local maxDuration = tonumber(cfg.fleeDurationMaxMs) or 6500
    local duration = (minDuration
        + (maxDuration - minDuration) * math.min(1, effective))
        * math.max(0.50, 1 - adaptation * 0.50)
    ai.pendingFleeRoute = {
        key = eventKey,
        weaponShotKey = sound.weaponShotKey,
        shotAt = tonumber(sound.weaponShotAt) or now,
        sound = sound,
        desiredDistance = desiredDistance,
        remainingDistance = desiredDistance,
        segmentDistance = math.min(
            BearMod.Pathing.FLEE_SEGMENT_DISTANCE_MAX or 5.0,
            desiredDistance),
        duration = duration,
        fleeUntil = now + math.floor(duration),
        effective = effective,
        chance = chance,
        roll = roll,
        adaptation = adaptation,
        adaptedAfter = adaptedAfter,
        hunger = hunger,
        candidateIndex = 1,
        nextAttemptAt = now,
        startedAt = now,
    }
    if BearMod.isDebug("SOUND") then
        print(string.format(
            "BMNOISE id=%s phase=flee_route_queued category=%s effective=%.3f chance=%.3f roll=%.3f adaptation=%.3f>%.3f hunger=%.2f duration=%d distance=%.2f",
            tostring(bear:getAnimalID()), tostring(sound.noiseCategory), effective, chance,
            roll, adaptation, adaptedAfter, hunger, math.floor(duration),
            desiredDistance))
    end
    return false
end

function BearMod.Noise.updateFlee(bear, ai, now)
    if not bear or not ai or ai.state ~= "FLEE" then return false end
    local id = bear:getAnimalID()
    local finished = now >= (ai.fleeUntil or 0)
    local moved = false
    if not finished and ai.pursuitPath then
        local beforeX, beforeY = bear:getX(), bear:getY()
        moved = BearMod.Pathing.followPursuit(bear, ai, true,
            RUN_STEP * chargeSpeedFactor(ai, now))
        local movedX, movedY = bear:getX() - beforeX, bear:getY() - beforeY
        local travelled = math.sqrt(movedX * movedX + movedY * movedY)
        if travelled > 0 then
            ai.fleeDistanceRemaining = math.max(0,
                (tonumber(ai.fleeDistanceRemaining) or 0) - travelled)
        end
    end
    if moved then return true end

    local remaining = tonumber(ai.fleeDistanceRemaining) or 0
    local routeFailed = ai.fleeSegmentRouteFailed == true
    local context = ai.fleeRouteContext or {}
    local encounterCfg = BearMod.FIRST_ENCOUNTER or {}
    local encounterAvoid = context.encounterAvoid == true
    local observedAt = tonumber(ai.fleeObservedThreatAt) or 0
    local observedDistance = tonumber(ai.fleeObservedThreatDistance)
    local recentlyVisible = observedAt > 0
        and now - observedAt <= (tonumber(encounterCfg.avoidSightLostMs) or 1500)
    local clearanceNeeded = encounterAvoid and (recentlyVisible
        or (observedDistance
            and observedDistance < (tonumber(encounterCfg.avoidClearDistance) or 22)))
    if not finished and not routeFailed
            and (remaining > 0.75 or clearanceNeeded) then
        if not ai.pendingFleeRoute then
            local segmentMax = BearMod.Pathing.FLEE_SEGMENT_DISTANCE_MAX or 5.0
            if remaining <= 0.75 then
                remaining = segmentMax
                ai.fleeDistanceRemaining = remaining
            end
            ai.pendingFleeRoute = {
                key = context.key,
                weaponShotKey = context.weaponShotKey,
                shotAt = context.shotAt,
                sound = context.sound,
                desiredDistance = remaining,
                remainingDistance = remaining,
                segmentDistance = math.min(segmentMax, remaining),
                duration = math.max(0, (ai.fleeUntil or now) - now),
                fleeUntil = ai.fleeUntil,
                effective = context.effective,
                chance = context.chance,
                roll = context.roll,
                adaptation = context.adaptation,
                adaptedAfter = context.adaptedAfter,
                hunger = context.hunger,
                candidateIndex = 1,
                nextAttemptAt = now,
                startedAt = now,
                continuation = true,
                segments = ai.fleeSegments,
                encounterAvoid = context.encounterAvoid == true,
                encounterPlayerKey = context.encounterPlayerKey,
            }
            BearMod.Pathing.clearPursuit(ai)
            if BearMod.isDebug("SOUND") then
                print(string.format(
                    "BMNOISE id=%s phase=flee_segment_queued remainingDistance=%.2f remainingMs=%d segment=%d",
                    tostring(id), remaining,
                    math.max(0, (ai.fleeUntil or now) - now),
                    (tonumber(ai.fleeSegments) or 0) + 1))
            end
        end
        return true
    end

    local reason = finished and "noise_flee_timeout"
        or (routeFailed and "noise_flee_blocked" or "noise_flee_arrived")
    local observedThreat = ai.fleeObservedThreat
    local observedThreatAt = tonumber(ai.fleeObservedThreatAt) or 0
    local observedThreatKind = ai.fleeObservedThreatKind
    local observedThreatX = tonumber(ai.fleeObservedThreatX)
    local observedThreatY = tonumber(ai.fleeObservedThreatY)
    local fleeSourceX = tonumber(ai.fleeSourceX)
    local fleeSourceY = tonumber(ai.fleeSourceY)
    BearMod.Pathing.clearPursuit(ai)
    ai = setAIState(id, "ROAM", nil, reason)
    ai.goal = nil
    ai.fleeUntil = nil
    ai.fleeSourceX, ai.fleeSourceY = nil, nil
    ai.fleeGoalX, ai.fleeGoalY = nil, nil
    ai.fleeShortFallback = nil
    ai.fleeDistanceRemaining = nil
    ai.fleeSegmentStartX, ai.fleeSegmentStartY = nil, nil
    ai.fleeSegments = nil
    ai.fleeRouteContext = nil
    ai.fleeSegmentRouteFailed = nil
    ai.pendingFleeRoute = nil
    ai.fleeObservedThreat = nil
    ai.fleeObservedThreatAt = nil
    ai.fleeObservedThreatKind = nil
    ai.fleeObservedThreatDistance = nil
    ai.fleeObservedThreatX = nil
    ai.fleeObservedThreatY = nil
    local encounterAvoid = ai.fleeEncounterAvoid == true
    local encounterPlayerKey = ai.fleeEncounterPlayerKey
    ai.fleeEncounterAvoid = nil
    ai.fleeEncounterPlayerKey = nil
    if encounterAvoid then
        ai.encounterSuppressedKey = encounterPlayerKey
        ai.encounterSuppressedUntil = now
            + (tonumber((BearMod.FIRST_ENCOUNTER or {}).postEncounterGraceMs)
                or 12000)
        ai.avoidReturnX = observedThreatX or fleeSourceX
        ai.avoidReturnY = observedThreatY or fleeSourceY
        ai.avoidReturnUntil = now
            + (tonumber((BearMod.FIRST_ENCOUNTER or {}).avoidReturnMs)
                or 12000)
        ai.roamX, ai.roamY, ai.roamZ = nil, nil, nil
        ai.roamGoalUntil = nil
        BearMod.Pathing.clearRoam(ai)
    end
    -- Force a fresh visual scan before ROAM can commit to another sound. The
    -- remembered object is only a preference hint; normal visibility and score
    -- checks still decide whether it becomes the next goal.
    ai.nextThreatScanAt = 0
    if observedThreat and now - observedThreatAt <= 2000
            and not observedThreat:isDead()
            and observedThreat:getSquare() then
        ai.lastSeenX = observedThreat:getX()
        ai.lastSeenY = observedThreat:getY()
        ai.lastSeenZ = observedThreat:getZ()
        ai.lastSeenAt = observedThreatAt
        if observedThreatKind == "PLAYER" then
            ai.preferPlayerUntil = now + 1500
        end
    end
    BearMod.finishSpecialAnim(bear, "walk")
    bear:getBehavior():setBlockMovement(false)
    bear:setVariable("animalRunning", false)
    bear:setVariable("bearChase", false)
    bear:setVariable("bearWalk", true)
    return false
end

-- Personality-driven first contact.  This layer decides what a bear does when
-- it notices a player for the first time in an encounter; confirmed damage and
-- an already committed combat memory continue to bypass it.
BearMod.Encounter = BearMod.Encounter or {}

function BearMod.Encounter.playerKey(player)
    local _, key = BearMod.AttackerMemory.identity(player)
    return key or tostring(player)
end

function BearMod.Encounter.soundBelongsToPlayer(soundOrKey, player)
    if not soundOrKey or not player then return false end
    local key = soundOrKey
    if type(soundOrKey) == "table" then
        key = soundOrKey.sourceKey or soundOrKey.memoryKey
            or soundOrKey.key
    end
    if type(key) ~= "string" then return false end
    local sourceKey = BearMod.Sensing.soundSourceKey(
        player, player:getX(), player:getY(), player:getZ())
    return key == sourceKey
        or string.sub(key, 1, #sourceKey + 1) == sourceKey .. ":"
end

function BearMod.Encounter.activeMemory(bear, player)
    local record = BearMod.AttackerMemory.recordFor(bear, player, false)
    if type(record) ~= "table" then return nil end
    local expiry = tonumber(record.expiresWorldHours)
    if expiry and BearMod.Health.worldAgeHours() >= expiry then return nil end
    return record
end

function BearMod.Encounter.playerMotion(bear, player)
    local result = {
        moving = callBoolean(player, "isMoving"),
        running = callBoolean(player, "isRunning")
            or callBoolean(player, "isSprinting"),
        facingDot = 0,
    }
    pcall(function()
        local forward = player:getForwardDirection()
        local dx, dy = bear:getX() - player:getX(),
            bear:getY() - player:getY()
        local length = math.sqrt(dx * dx + dy * dy)
        if forward and length > 0.0001 then
            result.facingDot = (forward:getX() * dx
                + forward:getY() * dy) / length
        end
    end)
    result.approaching = result.moving and result.facingDot >= 0.25
    result.backTurned = result.facingDot <= -0.25
    return result
end

function BearMod.Encounter.decide(bear, ai, player, distance, now)
    local cfg = BearMod.FIRST_ENCOUNTER or {}
    local traits = ai.personality or BearMod.Personality.ensure(bear) or {}
    ai.personality = traits
    local aggression = math.max(0, math.min(1,
        tonumber(traits.aggression) or 0.5))
    local boldness = math.max(0, math.min(1,
        tonumber(traits.boldness) or 0.5))
    local tenacity = math.max(0, math.min(1,
        tonumber(traits.tenacity) or 0.5))
    local hunger = math.max(0, math.min(1, ensureBearNeeds(bear) / 100))
    local health, maximum, stage = BearMod.Health.ensure(bear)
    local healthRatio = math.max(0, math.min(1,
        (tonumber(health) or 0) / math.max(1, tonumber(maximum) or 1)))
    local far = math.max(0, math.min(1,
        ((tonumber(distance) or 0) - BearMod.Goals.DIRECT_THREAT_RADIUS) / 18))
    local direct = distance <= BearMod.Goals.DIRECT_THREAT_RADIUS and 1 or 0
    local motion = BearMod.Encounter.playerMotion(bear, player)
    local guarding = ai.state == "FORAGE"
        or (ai.state == "HUNT" and ai.huntPhase == "FEED")
    local memory = BearMod.Encounter.activeMemory(bear, player)
    local emotion = memory and memory.emotion or nil
    local memoryStrength = math.max(0, math.min(1,
        tonumber(memory and memory.memoryStrength) or 0))
    local middleAggression = 1 - math.abs(aggression - 0.5) * 2
    local middleBoldness = 1 - math.abs(boldness - 0.5) * 2
    local scores = {}

    scores.IGNORE = 0.30 + (1 - aggression) * 0.22 + far * 0.24
        + (1 - hunger) * 0.08 - direct * 0.55
        - (motion.running and 0.08 or 0)
    scores.AVOID = 0.10 + (1 - boldness) * 0.42
        + (1 - aggression) * 0.12 + (1 - healthRatio) * 0.34
        - hunger * 0.08 - direct * 0.08
    scores.OBSERVE = 0.28 + middleAggression * 0.13
        + middleBoldness * 0.15 + far * 0.06
    scores.WARN = 0.13 + aggression * 0.17 + boldness * 0.10
        + direct * 0.24 + (motion.approaching and 0.18 or 0)
    scores.APPROACH = 0.10 + boldness * 0.24 + aggression * 0.13
        + hunger * 0.16 + (motion.running and 0 or 0.07) - direct * 0.20
    scores.ATTACK = 0.04 + aggression * 0.40 + boldness * 0.16
        + tenacity * 0.08 + hunger * 0.20 + direct * 0.34
        + (motion.running and 0.08 or 0)
        + (motion.backTurned and 0.07 or 0)

    if stage == "SEVERE" then
        scores.AVOID = scores.AVOID + 0.22
        scores.ATTACK = scores.ATTACK - 0.18
        scores.APPROACH = scores.APPROACH - 0.12
    elseif stage == "INJURED" then
        scores.AVOID = scores.AVOID + 0.08
        scores.ATTACK = scores.ATTACK - 0.05
    end
    if guarding then
        scores.WARN = scores.WARN + 0.16
        scores.ATTACK = scores.ATTACK + 0.10
        scores.IGNORE = scores.IGNORE - 0.12
    end
    if emotion == "REVENGE" then
        scores.ATTACK = scores.ATTACK + 0.38 + memoryStrength * 0.28
        scores.APPROACH = scores.APPROACH + 0.08
        scores.IGNORE = scores.IGNORE - 0.30
        scores.AVOID = scores.AVOID - 0.18
    elseif emotion == "FEAR" then
        scores.AVOID = scores.AVOID + 0.38 + memoryStrength * 0.25
        scores.OBSERVE = scores.OBSERVE + 0.08
        scores.ATTACK = scores.ATTACK - 0.22
    elseif emotion == "CAUTION" then
        scores.OBSERVE = scores.OBSERVE + 0.20 + memoryStrength * 0.12
        scores.WARN = scores.WARN + 0.14
        scores.IGNORE = scores.IGNORE - 0.10
    end
    if direct == 1 then scores.IGNORE = -1 end

    local reaction, best = "OBSERVE", -999
    for _, name in ipairs({
            "IGNORE", "AVOID", "OBSERVE", "WARN", "APPROACH", "ATTACK" }) do
        if scores[name] > best then reaction, best = name, scores[name] end
    end
    local rawReaction = reaction
    local immediateAttack = false
    if rawReaction == "ATTACK" and direct == 1 then
        immediateAttack = distance <= (tonumber(cfg.immediateAttackDistance) or 2.2)
            or aggression >= (tonumber(cfg.immediateAttackAggression) or 0.72)
            or hunger * 100 >= (tonumber(cfg.immediateAttackHunger) or 75)
            or (hunger * 100 >= (tonumber(cfg.immediateAttackHungryThreshold) or 55)
                and aggression >= (tonumber(cfg.immediateAttackHungryAggression) or 0.50))
            or (guarding
                and aggression >= (tonumber(cfg.immediateAttackGuardingAggression) or 0.55))
            or emotion == "REVENGE"
        if not immediateAttack then
            reaction = "WARN"
            best = scores.WARN
        end
    end
    return {
        reaction = reaction, rawReaction = rawReaction,
        immediateAttack = immediateAttack, score = best, scores = scores,
        aggression = aggression, boldness = boldness, tenacity = tenacity,
        hunger = hunger * 100, healthRatio = healthRatio, stage = stage,
        moving = motion.moving, running = motion.running,
        approaching = motion.approaching, facingDot = motion.facingDot,
        guarding = guarding,
        emotion = emotion, memoryStrength = memoryStrength,
    }
end

function BearMod.Encounter.suppressed(ai, player, now, distance)
    if not ai or not player then return false end
    if ai.encounterSuppressedKey ~= BearMod.Encounter.playerKey(player)
            or now >= (ai.encounterSuppressedUntil or 0) then
        return false
    end
    -- Immediate proximity breaks a previous ignore/peaceful resolution.
    return not distance
        or distance > BearMod.Goals.DIRECT_THREAT_RADIUS
end

function BearMod.Encounter.logDecision(bear, player, distance, decision)
    if not BearMod.isDebug("AI_STATE") then return end
    local s = decision.scores
    print(string.format(
        "BMENCOUNTER id=%s phase=decide player=%s reaction=%s raw=%s immediate=%s score=%.3f dist=%.3f bold=%.3f aggression=%.3f tenacity=%.3f hunger=%.1f hpRatio=%.3f stage=%s moving=%s running=%s approaching=%s guarding=%s facingDot=%.3f emotion=%s memory=%.3f scores=ignore:%.3f,avoid:%.3f,observe:%.3f,warn:%.3f,approach:%.3f,attack:%.3f",
        tostring(bear:getAnimalID()), BearMod.Encounter.playerKey(player),
        decision.reaction, tostring(decision.rawReaction or decision.reaction),
        tostring(decision.immediateAttack == true),
        decision.score, tonumber(distance) or -1,
        decision.boldness, decision.aggression, decision.tenacity,
        decision.hunger, decision.healthRatio, tostring(decision.stage),
        tostring(decision.moving), tostring(decision.running),
        tostring(decision.approaching), tostring(decision.guarding),
        decision.facingDot,
        tostring(decision.emotion or "none"), decision.memoryStrength,
        s.IGNORE, s.AVOID, s.OBSERVE, s.WARN, s.APPROACH, s.ATTACK))
end

function BearMod.Encounter.setPeacefulGrace(ai, player, now, duration)
    ai.encounterSuppressedKey = BearMod.Encounter.playerKey(player)
    ai.encounterSuppressedUntil = now + math.max(0, tonumber(duration) or 0)
end

function BearMod.Encounter.startAvoid(bear, ai, player, distance, now, decision)
    local cfg = BearMod.FIRST_ENCOUNTER or {}
    ai = setAIState(bear:getAnimalID(), "ENCOUNTER", player,
        "first_contact_avoid")
    ai.encounterReaction = "AVOID"
    ai.encounterPhase = "route_pending"
    ai.encounterStartedAt = now
    ai.encounterUntil = now + (tonumber(cfg.avoidDurationMs) or 6500)
    ai.encounterStartDistance = distance
    ai.encounterPlayerKey = BearMod.Encounter.playerKey(player)
    ai.encounterDecision = decision
    ai.pendingFleeRoute = {
        key = "encounter:" .. ai.encounterPlayerKey .. ":" .. tostring(now),
        sound = {
            x = player:getX(), y = player:getY(), z = player:getZ(),
            key = "encounter_avoid", worldSoundKey = "encounter_avoid",
            noiseCategory = "PLAYER_CONTACT",
        },
        desiredDistance = tonumber(cfg.avoidDistance) or 11,
        remainingDistance = tonumber(cfg.avoidDistance) or 11,
        segmentDistance = math.min(
            BearMod.Pathing.FLEE_SEGMENT_DISTANCE_MAX or 5,
            tonumber(cfg.avoidDistance) or 11),
        duration = tonumber(cfg.avoidDurationMs) or 6500,
        fleeUntil = now + (tonumber(cfg.avoidDurationMs) or 6500),
        effective = 1, chance = 1, roll = 0, adaptation = 0,
        adaptedAfter = 0, hunger = ensureBearNeeds(bear),
        candidateIndex = 1, nextAttemptAt = now, startedAt = now,
        continuation = true, encounterAvoid = true,
        encounterPlayerKey = ai.encounterPlayerKey,
    }
    BearMod.finishSpecialAnim(bear, "walk")
    if clearRetreatAnim then clearRetreatAnim(bear) end
    setRecoveryAnim(bear, false)
    setAlertAnim(bear, nil)
    bear:getBehavior():setBlockMovement(false)
    return true
end

function BearMod.Encounter.startStaged(bear, ai, player, distance, now,
        reaction, decision)
    local cfg = BearMod.FIRST_ENCOUNTER or {}
    ai = setAIState(bear:getAnimalID(), "ENCOUNTER", player,
        "first_contact_" .. string.lower(reaction))
    ai.encounterReaction = reaction
    ai.encounterPhase = reaction == "WARN" and "rise" or "active"
    ai.encounterStartedAt = now
    ai.encounterStartDistance = distance
    ai.encounterPlayerKey = BearMod.Encounter.playerKey(player)
    ai.encounterDecision = decision
    if reaction == "WARN" then
        ai.warningStartDistance = distance
        ai.warningMaxDistance = distance
        ai.warningRetreatSince = nil
        ai.warningRetreatQualified = nil
        ai.warningMotionPhase = "sample"
        ai.playerEscapeSample = nil
    end
    if clearRetreatAnim then clearRetreatAnim(bear) end
    setRecoveryAnim(bear, false)
    if reaction == "OBSERVE" then
        local minimum = tonumber(cfg.observeMinMs) or 3200
        local maximum = math.max(minimum,
            tonumber(cfg.observeMaxMs) or 5600)
        ai.encounterUntil = now + minimum
            + math.floor((maximum - minimum) * (1 - decision.boldness))
        setAlertAnim(bear, nil)
        bear:stopAllMovementNow()
        bear:getBehavior():setBlockMovement(true)
        syncHoldAnim(bear, true)
        ai.holdVisual = true
        bear:setVariable("animalRunning", false)
        bear:setVariable("bearChase", false)
        bear:setVariable("bearWalk", false)
    elseif reaction == "APPROACH" then
        ai.encounterUntil = now + (tonumber(cfg.approachMaxMs) or 7000)
        setAlertAnim(bear, nil)
        bear:getBehavior():setBlockMovement(false)
        bear:setVariable("animalRunning", false)
        bear:setVariable("bearChase", false)
        bear:setVariable("bearWalk", true)
        if ai.holdVisual then
            syncHoldAnim(bear, false)
            ai.holdVisual = false
        else
            bear:setVariable("bearHold", false)
        end
    else
        ai.encounterUntil = now + ALERT_RISE_MS + ALERT_HIND_MS + ALERT_LOWER_MS
        ai.phaseUntil = now + ALERT_RISE_MS
        setAlertAnim(bear, "rise")
        if ai.holdVisual then
            syncHoldAnim(bear, false)
            ai.holdVisual = false
        else
            bear:setVariable("bearHold", false)
        end
        playAlertGrowl(bear)
        bear:stopAllMovementNow()
        bear:getBehavior():setBlockMovement(true)
        bear:setVariable("animalRunning", false)
        bear:setVariable("bearChase", false)
        bear:setVariable("bearWalk", false)
    end
    if player then bear:faceThisObject(player) end
    return true
end

function BearMod.Encounter.begin(bear, ai, player, distance, now)
    local cfg = BearMod.FIRST_ENCOUNTER or {}
    if cfg.enabled == false or not player or not distance then return false end
    if BearMod.Encounter.suppressed(ai, player, now, distance) then return true end
    if ai.state == "ENCOUNTER" and ai.target == player then return true end
    if ai.state == "ALERT" or BearMod.Brain.isCombat(ai)
            or now < (ai.combatUntil or 0) then
        return false
    end
    local decision = BearMod.Encounter.decide(bear, ai, player, distance, now)
    BearMod.Encounter.logDecision(bear, player, distance, decision)
    if decision.reaction == "IGNORE" then
        BearMod.Encounter.setPeacefulGrace(ai, player, now,
            tonumber(cfg.ignoreHoldMs) or 10000)
        return true
    elseif decision.reaction == "AVOID" then
        return BearMod.Encounter.startAvoid(
            bear, ai, player, distance, now, decision)
    elseif decision.reaction == "ATTACK" then
        enterAlert(bear:getAnimalID(), bear, player, now)
        return true
    end
    return BearMod.Encounter.startStaged(
        bear, ai, player, distance, now, decision.reaction, decision)
end

function BearMod.Encounter.finishPeacefully(bear, ai, player, now, reason)
    local cfg = BearMod.FIRST_ENCOUNTER or {}
    local key = BearMod.Encounter.playerKey(player)
    local id = bear:getAnimalID()
    setAlertAnim(bear, nil)
    BearMod.finishSpecialAnim(bear, "walk")
    if ai.holdVisual then
        syncHoldAnim(bear, false)
        ai.holdVisual = false
    else
        bear:setVariable("bearHold", false)
    end
    ai = setAIState(id, "ROAM", nil, reason)
    ai.encounterSuppressedKey = key
    ai.encounterSuppressedUntil = now
        + (tonumber(cfg.postEncounterGraceMs) or 12000)
    ai.nextThreatScanAt = now + BearMod.Sensing.THREAT_SCAN_MS
    bear:getBehavior():setBlockMovement(false)
    bear:setVariable("animalRunning", false)
    bear:setVariable("bearChase", false)
    bear:setVariable("bearWalk", true)
end

function BearMod.Encounter.warningMotion(bear, ai, player, distance, now)
    local cfg = BearMod.FIRST_ENCOUNTER or {}
    local _, phase = BearMod.Sensing.playerEscapeModifier(
        bear, ai, player, distance, now)
    local sample = ai.playerEscapeSample or {}
    local lastDelta = tonumber(sample.lastDelta) or 0
    local movingAway = phase == "backing_away_facing"
        or phase == "walk_back_turned"
        or phase == "sprint_away"
        or phase == "sprint_back_turned"
        or lastDelta >= 0.04
    local closing = phase == "closing" or lastDelta <= -0.04
    local sprinting = phase == "sprint_away"
        or phase == "sprint_back_turned"
    ai.warningStartDistance = tonumber(ai.warningStartDistance) or distance
    ai.warningMaxDistance = math.max(
        tonumber(ai.warningMaxDistance) or distance, distance)
    if movingAway then
        ai.warningRetreatSince = ai.warningRetreatSince or now
    elseif closing then
        ai.warningRetreatSince = nil
    end
    ai.warningMotionPhase = phase
    local gain = ai.warningMaxDistance - ai.warningStartDistance
    local duration = ai.warningRetreatSince
        and now - ai.warningRetreatSince or 0
    if movingAway
            and gain >= (tonumber(cfg.warningRetreatDistance) or 1.0)
            and duration >= (tonumber(cfg.warningRetreatMinMs) or 800) then
        ai.warningRetreatQualified = true
    end
    local currentGain = distance - ai.warningStartDistance
    if closing and currentGain < 0.5 then
        ai.warningRetreatQualified = nil
    end
    return {
        phase = phase,
        lastDelta = lastDelta,
        movingAway = movingAway,
        closing = closing,
        sprinting = sprinting,
        gain = gain,
        currentGain = currentGain,
        duration = duration,
        respected = ai.warningRetreatQualified == true
            and currentGain >= 0.5,
    }
end

function BearMod.Encounter.warningSprintChaseScore(ai, motion)
    local decision = ai.encounterDecision or {}
    local score = (tonumber(decision.aggression) or 0.5) * 0.35
        + (tonumber(decision.boldness) or 0.5) * 0.20
        + math.max(0, math.min(1,
            (tonumber(decision.hunger) or 0) / 100)) * 0.25
        + (motion.phase == "sprint_back_turned" and 0.12 or 0.06)
    local strength = math.max(0, math.min(1,
        tonumber(decision.memoryStrength) or 0))
    if decision.emotion == "REVENGE" then
        score = score + 0.20 + strength * 0.35
    elseif decision.emotion == "FEAR" then
        score = score - 0.20 - strength * 0.15
    elseif decision.emotion == "CAUTION" then
        score = score - 0.08
    end
    if decision.stage == "SEVERE" then
        score = score - 0.30
    elseif decision.stage == "INJURED" then
        score = score - 0.10
    end
    return math.max(0, math.min(1, score))
end

function BearMod.Encounter.warningBaitGoal(bear, ai, player, distance,
        now, motion)
    local hunger = ensureBearNeeds(bear)
    if hunger < HUNGER_OPPORTUNISTIC
            or distance <= BearMod.Goals.DIRECT_THREAT_RADIUS then
        return nil
    end
    local radius = math.min(BearMod.Sensing.preyDistance(bear),
        BearMod.Bait.SCAN_RADIUS)
    local bait = BearMod.Bait.findBest(bear, radius, ai, now)
    if not bait or not BearMod.Bait.isValid(bait)
            or BearMod.Bait.failed(ai, bait, now) then
        return nil
    end
    local baitDx, baitDy = bait.x - bear:getX(), bait.y - bear:getY()
    local baitDistance = math.sqrt(baitDx * baitDx + baitDy * baitDy)
    if baitDistance > radius then return nil end
    local escapeModifier = tonumber(
        (ai.playerEscapeSample or {}).modifier) or 0
    local playerGoal = BearMod.Goals.stimulus(
        "PLAYER", "WARNING_RETREAT", player, distance,
        escapeModifier, now)
    local baitGoal = BearMod.Goals.stimulus(
        "FOOD", bait.kind, bait, baitDistance,
        (tonumber(bait.attraction) or 0)
            + (tonumber((BearMod.FIRST_ENCOUNTER or {})
                .warningBaitRespectBonus) or 20),
        now, {
            hunger = hunger,
            x = bait.x, y = bait.y, z = bait.z,
            sourceId = BearMod.Bait.targetKey(bait),
        })
    applyHealthGoalCondition(bear, playerGoal)
    applyHealthGoalCondition(bear, baitGoal)
    local selected = BearMod.Goals.best({ playerGoal, baitGoal }, now)
    if BearMod.isDebug("AI_STATE") then
        print(string.format(
            "BMENCOUNTER id=%s phase=warning_bait movement=%s playerScore=%.2f bait=%s baitScore=%.2f selected=%s",
            tostring(bear:getAnimalID()), tostring(motion.phase),
            tonumber(playerGoal.score) or 0, tostring(bait.kind),
            tonumber(baitGoal.score) or 0,
            selected == baitGoal and "BAIT" or "PLAYER"))
    end
    return selected == baitGoal and baitGoal or nil
end

function BearMod.Encounter.acceptWarningBait(bear, ai, baitGoal, now)
    local id = bear:getAnimalID()
    setAlertAnim(bear, nil)
    BearMod.finishSpecialAnim(bear, "walk")
    bear:getBehavior():setBlockMovement(false)
    bear:setVariable("animalRunning", false)
    bear:setVariable("bearChase", false)
    bear:setVariable("bearWalk", true)
    ai = setAIState(id, "FORAGE", nil, "warning_respected_bait")
    ai.foodTarget = baitGoal.source
    ai.nextPursuitBaitScanAt = now + BearMod.Bait.PURSUIT_SCAN_MS
    BearMod.Goals.commit(ai, baitGoal, now, "FORAGE",
        tonumber((BearMod.FIRST_ENCOUNTER or {}).warningBaitLockMs) or 3000)
end

function BearMod.Encounter.escalate(bear, ai, player, distance, now, reason)
    local reaction = ai.encounterReaction
    setAlertAnim(bear, nil)
    bear:getBehavior():setBlockMovement(false)
    selectPostAttackState(bear:getAnimalID(), player, distance)
    local engaged = BearMod.AI[bear:getAnimalID()]
    engaged.combatUntil = now + COMBAT_MEMORY_MS
    BearMod.rememberVisibleTarget(engaged, player, now)
    if BearMod.isDebug("AI_STATE") then
        print(string.format(
            "BMENCOUNTER id=%s phase=escalate reaction=%s reason=%s dist=%.3f",
            tostring(bear:getAnimalID()), tostring(reaction),
            tostring(reason), tonumber(distance) or -1))
    end
end

function BearMod.Encounter.update(bear, ai, player, distance, visible, now)
    if not ai or ai.state ~= "ENCOUNTER" then return false end
    if not player or player:isDead() or not player:getSquare() or not visible then
        BearMod.Encounter.finishPeacefully(
            bear, ai, player or ai.target, now, "encounter_target_lost")
        return true
    end
    bear:faceThisObject(player)
    local cfg = BearMod.FIRST_ENCOUNTER or {}
    local reaction = ai.encounterReaction
    local motion = BearMod.Encounter.playerMotion(bear, player)
    local closed = (ai.encounterStartDistance or distance) - distance
    local pressed = motion.approaching
        or closed >= (tonumber(cfg.approachDistanceDelta) or 1.0)
    local warningMotion
    if reaction == "WARN" then
        warningMotion = BearMod.Encounter.warningMotion(
            bear, ai, player, distance, now)
    end

    if reaction == "AVOID" then
        if distance <= (tonumber(cfg.avoidEmergencyDistance) or 2.2) then
            ai.pendingFleeRoute = nil
            BearMod.Encounter.escalate(
                bear, ai, player, distance, now, "avoid_cornered")
        elseif not ai.pendingFleeRoute and ai.fleeSegmentRouteFailed then
            ai.fleeSegmentRouteFailed = nil
            BearMod.Encounter.startStaged(bear, ai, player, distance, now,
                "WARN", ai.encounterDecision or {})
        elseif not ai.pendingFleeRoute and now >= (ai.encounterUntil or now) then
            BearMod.Encounter.finishPeacefully(
                bear, ai, player, now, "avoid_route_failed")
        else
            bear:stopAllMovementNow()
            bear:getBehavior():setBlockMovement(true)
        end
        return true
    elseif reaction == "OBSERVE" then
        bear:stopAllMovementNow()
        bear:getBehavior():setBlockMovement(true)
        if not ai.holdVisual then
            syncHoldAnim(bear, true)
            ai.holdVisual = true
        end
        bear:setVariable("animalRunning", false)
        bear:setVariable("bearChase", false)
        bear:setVariable("bearWalk", false)
        if distance <= BearMod.Goals.DIRECT_THREAT_RADIUS or pressed then
            local decision = ai.encounterDecision or {}
            if (tonumber(decision.aggression) or 0.5) >= 0.72
                    and distance <= BearMod.Goals.DIRECT_THREAT_RADIUS then
                BearMod.Encounter.escalate(
                    bear, ai, player, distance, now, "observe_press_attack")
            else
                BearMod.Encounter.startStaged(bear, ai, player, distance, now,
                    "WARN", decision)
            end
        elseif now >= (ai.encounterUntil or 0) then
            BearMod.Encounter.finishPeacefully(
                bear, ai, player, now, "observe_complete")
        end
        return true
    elseif reaction == "APPROACH" then
        local stopDistance = tonumber(cfg.approachStopDistance) or 6.0
        if distance <= BearMod.Goals.DIRECT_THREAT_RADIUS then
            BearMod.Encounter.escalate(
                bear, ai, player, distance, now, "approach_too_close")
        elseif motion.running and motion.backTurned then
            BearMod.Encounter.escalate(
                bear, ai, player, distance, now, "approach_player_fled")
        elseif distance <= stopDistance or now >= (ai.encounterUntil or 0) then
            BearMod.Encounter.startStaged(bear, ai, player, distance, now,
                "WARN", ai.encounterDecision or {})
        else
            local dx, dy = player:getX() - bear:getX(),
                player:getY() - bear:getY()
            glideDirection(bear, dx / distance, dy / distance,
                math.min(BearMod.scaledMoveStep(WALK_STEP),
                    math.max(0, distance - stopDistance)), false)
        end
        return true
    elseif reaction == "WARN" then
        bear:stopAllMovementNow()
        bear:getBehavior():setBlockMovement(true)
        if ai.encounterPhase == "rise" and now >= (ai.phaseUntil or 0) then
            ai.encounterPhase = "hind"
            ai.phaseUntil = now + ALERT_HIND_MS
            setAlertAnim(bear, "hind")
        elseif ai.encounterPhase == "hind" and now >= (ai.phaseUntil or 0) then
            ai.encounterPhase = "lower"
            ai.phaseUntil = now + ALERT_LOWER_MS
            setAlertAnim(bear, "lower")
        elseif ai.encounterPhase == "lower" and now >= (ai.phaseUntil or 0) then
            local chaseScore = warningMotion.sprinting
                and BearMod.Encounter.warningSprintChaseScore(
                    ai, warningMotion) or 0
            local chaseThreshold = tonumber(cfg.warningSprintChaseThreshold)
                or 0.62
            local sprintChase = warningMotion.respected
                and warningMotion.sprinting and chaseScore >= chaseThreshold
            local netClosed = (tonumber(ai.warningStartDistance) or distance)
                - distance
            local ignored = warningMotion.closing
                or netClosed >= (tonumber(cfg.warningClosingDistance) or 0.45)
                or (distance <= BearMod.Goals.DIRECT_THREAT_RADIUS
                    and not warningMotion.respected)
            if BearMod.isDebug("AI_STATE") then
                print(string.format(
                    "BMENCOUNTER id=%s phase=warning_resolve movement=%s gain=%.3f currentGain=%.3f retreatMs=%d closing=%s respected=%s sprintChase=%.3f/%.3f dist=%.3f",
                    tostring(bear:getAnimalID()),
                    tostring(warningMotion.phase),
                    tonumber(warningMotion.gain) or 0,
                    tonumber(warningMotion.currentGain) or 0,
                    math.floor(tonumber(warningMotion.duration) or 0),
                    tostring(ignored == true),
                    tostring(warningMotion.respected == true),
                    chaseScore, chaseThreshold, distance))
            end
            if sprintChase then
                BearMod.Encounter.escalate(
                    bear, ai, player, distance, now,
                    "warning_retreat_chased")
            elseif warningMotion.respected then
                local baitGoal = BearMod.Encounter.warningBaitGoal(
                    bear, ai, player, distance, now, warningMotion)
                if baitGoal then
                    BearMod.Encounter.acceptWarningBait(
                        bear, ai, baitGoal, now)
                else
                    BearMod.Encounter.finishPeacefully(
                        bear, ai, player, now, "warning_respected")
                end
            elseif ignored then
                BearMod.Encounter.escalate(
                    bear, ai, player, distance, now, "warning_ignored")
            else
                BearMod.Encounter.finishPeacefully(
                    bear, ai, player, now, "warning_respected")
            end
        end
        return true
    end
    BearMod.Encounter.finishPeacefully(
        bear, ai, player, now, "encounter_invalid_reaction")
    return true
end

-- Returns "active" while route locomotion owns this update, "resume" once a
-- direct attack lane is restored, or "failed" after a bounded no-progress wait.
function BearMod.Pathing.updatePursuit(bear, ai, target, now)
    if not ai or not ai.pursuitRoute then return nil end
    if not target or not target:getSquare()
            or math.floor(target:getZ()) ~= math.floor(bear:getZ()) then
        BearMod.Pathing.clearPursuit(ai)
        return "failed", "target_invalid"
    end
    if ai.pursuitRecovering then
        local recoveryDX = ai.pursuitRecoveryX - bear:getX()
        local recoveryDY = ai.pursuitRecoveryY - bear:getY()
        local recoveryDistance = math.sqrt(
            recoveryDX * recoveryDX + recoveryDY * recoveryDY)
        if ai.pursuitRecoveryCorrection then
            ai.pursuitRecoveryX, ai.pursuitRecoveryY =
                BearMod.Navigation.storageXY(
                    ai.pursuitRecoveryX, ai.pursuitRecoveryY)
            local recoveryZ = math.floor(tonumber(ai.pursuitRecoveryZ)
                or bear:getZ())
            local recoverySquare = getCell():getGridSquare(
                math.floor(ai.pursuitRecoveryX),
                math.floor(ai.pursuitRecoveryY), recoveryZ)
            if not recoverySquare or recoverySquare:isWaterSquare()
                    or BearMod.Navigation.footprintBlocked(
                        ai.pursuitRecoveryX, ai.pursuitRecoveryY, recoveryZ)
                    or not BearMod.Pathing.recoveryLineClear(bear,
                        ai.pursuitRecoveryX, ai.pursuitRecoveryY, recoveryZ) then
                BearMod.Pathing.clearPursuit(ai)
                return "failed", "recovery_destination_invalid"
            end
            local fromX, fromY = bear:getX(), bear:getY()
            bear:setX(ai.pursuitRecoveryX)
            bear:setY(ai.pursuitRecoveryY)
            bear:setNextX(ai.pursuitRecoveryX)
            bear:setNextY(ai.pursuitRecoveryY)
            if bear:getSquare() ~= recoverySquare then
                bear:setCurrent(recoverySquare)
            end
            ai.pursuitRecoveryCorrection = nil
            ai.pursuitRecovering = nil
            ai.pursuitRecoveryStartedAt = nil
            ai.pursuitExecutionFailures = 0
            ai.pursuitRetryAt = 0
            ai.pursuitLastX, ai.pursuitLastY = bear:getX(), bear:getY()
            ai.pursuitLastMoveAt = now
            if BearMod.isDebug("AI_STATE") then
                print(string.format(
                    "BMPURSUIT id=%s phase=recovery_corrected from=%.3f,%.3f safe=%.3f,%.3f distance=%.3f",
                    tostring(bear:getAnimalID()), fromX, fromY,
                    bear:getX(), bear:getY(), recoveryDistance))
            end
            return "active"
        end
        if recoveryDistance <= 0.06 then
            ai.pursuitRecovering = nil
            ai.pursuitRecoveryStartedAt = nil
            ai.pursuitExecutionFailures = 0
            ai.pursuitRetryAt = 0
            ai.pursuitLastMoveAt = now
            if BearMod.isDebug("AI_STATE") then
                print(string.format(
                    "BMPURSUIT id=%s phase=recovered pos=%.3f,%.3f",
                    tostring(bear:getAnimalID()), bear:getX(), bear:getY()))
            end
            return "active"
        end
        if now - (ai.pursuitRecoveryStartedAt or now) >= 2000 then
            BearMod.Pathing.clearPursuit(ai)
            return "failed", "recovery_timeout"
        end
        local recovered = glideDirection(bear,
            recoveryDX / recoveryDistance, recoveryDY / recoveryDistance,
            math.min(BearMod.scaledMoveStep(WALK_STEP), recoveryDistance), false)
        if not recovered then
            BearMod.Pathing.clearPursuit(ai)
            return "failed", "recovery_blocked"
        end
        ai.pursuitLastX, ai.pursuitLastY = bear:getX(), bear:getY()
        ai.pursuitLastMoveAt = now
        return "active"
    end
    if BearMod.Pathing.pursuitRunwayClear(bear, target) then
        print(string.format("BMPURSUIT id=%s phase=resume elapsed=%d",
            tostring(bear:getAnimalID()), now - (ai.pursuitStartedAt or now)))
        BearMod.Pathing.clearPursuit(ai)
        return "resume"
    end

    local movedX = bear:getX() - (ai.pursuitLastX or bear:getX())
    local movedY = bear:getY() - (ai.pursuitLastY or bear:getY())
    if movedX * movedX + movedY * movedY >= 0.10 * 0.10 then
        ai.pursuitLastX, ai.pursuitLastY = bear:getX(), bear:getY()
        ai.pursuitLastMoveAt = now
        ai.pursuitExecutionFailures = 0
    end
    if now - (ai.pursuitStartedAt or now) >= BearMod.Pathing.PURSUIT_MAX_MS then
        BearMod.Pathing.clearPursuit(ai)
        return "failed", "max_time"
    end
    if now - (ai.pursuitLastMoveAt or now) >= BearMod.Pathing.PURSUIT_STUCK_MS then
        BearMod.Pathing.clearPursuit(ai)
        return "failed", "no_progress"
    end
    if (tonumber(ai.pursuitExecutionFailures) or 0) >= 4 then
        if BearMod.Pathing.beginPursuitRecovery(bear, ai, now) then
            return "active"
        end
        BearMod.Pathing.clearPursuit(ai)
        return "failed", "route_execution_blocked"
    end

    local tx, ty, tz = math.floor(target:getX()), math.floor(target:getY()),
        math.floor(target:getZ())
    local targetChanged = ai.pursuitPathX ~= tx or ai.pursuitPathY ~= ty
        or ai.pursuitPathZ ~= tz
    if (not ai.pursuitPath or targetChanged)
            and now >= (ai.pursuitRetryAt or 0) then
        local buildStartedAt = getTimestampMs()
        local pathStatus
        ai.pursuitPath, pathStatus, ai.pursuitPathFailure =
            BearMod.PathJobs.request(bear, "pursuit",
                tx + 0.5, ty + 0.5, tz, {
                    ai = ai, minRadius = 1, maxRadius = 1,
                    maxNodes = BearMod.Pathing.PURSUIT_PATH_MAX_NODES,
                    allowBreakables = BearMod.Movement.breakCost(
                        ai.state == "HUNT" and "HUNT" or "COMBAT"), retryMs =
                        BearMod.Pathing.PURSUIT_FAILED_REPLAN_MS,
                    blockedEdges = ai.pursuitBlockedEdges,
                })
        local buildFinishedAt = getTimestampMs()
        ai.pursuitPlanning = pathStatus == "PENDING"
        if ai.pursuitPlanning then
            ai.pursuitPlanningSince = ai.pursuitPlanningSince or now
        else
            ai.pursuitPlanningSince = nil
        end
        ai.pursuitPathIndex = ai.pursuitPath and 2 or nil
        ai.pursuitPathX, ai.pursuitPathY, ai.pursuitPathZ = tx, ty, tz
        if pathStatus ~= "PENDING" then
            ai.pursuitRetryAt = buildFinishedAt + (ai.pursuitPath
                and BearMod.Pathing.PURSUIT_REPLAN_MS
                or BearMod.Pathing.PURSUIT_FAILED_REPLAN_MS)
            print(string.format(
                "BMPURSUIT id=%s phase=%s nodes=%s reason=%s buildMs=%d target=%d,%d,%d",
                tostring(bear:getAnimalID()),
                ai.pursuitPath and "path_built" or "path_failed",
                ai.pursuitPath and tostring(#ai.pursuitPath) or "nil",
                tostring(ai.pursuitPathFailure or "none"),
                buildFinishedAt - buildStartedAt, tx, ty, tz))
        end
    end
    if ai.pursuitPath then
        BearMod.Pathing.followPursuit(bear, ai)
        if (tonumber(ai.pursuitExecutionFailures) or 0) >= 4 then
            if BearMod.Pathing.beginPursuitRecovery(bear, ai, now) then
                return "active"
            end
            BearMod.Pathing.clearPursuit(ai)
            return "failed", "route_execution_blocked"
        end
    end
    if not ai.pursuitPath then
        bear:stopAllMovementNow()
        bear:setVariable("animalRunning", false)
        bear:setVariable("bearChase", false)
        bear:setVariable("bearWalk", false)
    end
    return "active"
end

function BearMod.Pathing.clearRoam(ai)
    BearMod.PathJobs.cancelAI(ai, "roam")
    ai.roamPath, ai.roamPathIndex = nil, nil
    ai.roamPlanning = nil
end

function BearMod.Pathing.requestRoam(bear, ai)
    local path, status, reason = BearMod.PathJobs.request(bear, "roam",
        ai.roamX, ai.roamY, ai.roamZ, {
            ai = ai, minRadius = 0, maxRadius = 0,
            maxNodes = BearMod.Pathing.ROAM_PATH_MAX_NODES,
            allowBreakables = BearMod.Movement.breakCost("ROAM"), retryMs = 1000,
        })
    ai.roamPlanning = status == "PENDING"
    ai.roamPathFailure = reason
    if path then
        ai.roamPath, ai.roamPathIndex = path, 2
    end
    return status
end

function BearMod.Pathing.followRoam(bear, ai)
    local path, index = ai.roamPath, ai.roamPathIndex or 2
    if not path or not path[index] then return false, nil end
    local node, dx, dy, distance
    -- Intermediate route nodes must be reached closely; SEARCH_ARRIVAL_DIST is
    -- only for the final search/roam destination. Advance tiny residual steps
    -- as arrivals so float rounding cannot leave the bear walking in place.
    while path[index] do
        node = path[index]
        dx, dy = node.x - bear:getX(), node.y - bear:getY()
        distance = math.sqrt(dx * dx + dy * dy)
        if distance > ROAM_NODE_ARRIVAL_DIST + MANUAL_MOVE_EPSILON then
            local step = math.min(BearMod.scaledMoveStep(WALK_STEP),
                distance - ROAM_NODE_ARRIVAL_DIST)
            return glideDirection(bear, dx / distance, dy / distance,
                step, false), distance
        end
        index = index + 1
        ai.roamPathIndex = index
    end
    return false, 0
end

-- One deadline for the entire approach, including partial routes and replans.
-- Simulation time preserves pause/fast-forward semantics. Actual progress
-- toward food can extend 25 seconds to at most 40; circling cannot renew it.
function BearMod.Pathing.forageApproachExpired(bear, ai, food, now)
    local dx, dy = food.x - bear:getX(), food.y - bear:getY()
    local distance = math.sqrt(dx * dx + dy * dy)
    if distance <= FORAGE_ARRIVAL_DIST and BearMod.Bait.clearEatingReach(bear, food) then
        ai.forageApproachBudget = nil
        return false
    end
    local key = BearMod.Bait.targetKey(food)
    local budget = ai.forageApproachBudget
    if not budget or budget.key ~= key then
        budget = { key = key, started = now, deadline = now + 25000,
            bestDistance = distance }
        ai.forageApproachBudget = budget
    elseif distance <= budget.bestDistance - 1 then
        budget.bestDistance = distance
        budget.deadline = math.min(budget.started + 40000,
            math.max(budget.deadline, now + 10000))
    end
    if now < budget.deadline then return false end
    if BearMod.isDebug("AI_STATE") then
        print(string.format("BMFOODTIMEOUT id=%s key=%s ageMs=%d limitMs=%d distance=%.2f planning=%s",
            tostring(bear:getAnimalID()), tostring(key), now-budget.started,
            budget.deadline-budget.started, distance, tostring(ai.foragePlanning)))
    end
    return true
end

function BearMod.Pathing.clearForage(ai, preserveAttempt)
    BearMod.PathJobs.cancelAI(ai, "forage")
    ai.foragePath, ai.foragePathIndex = nil, nil
    if not preserveAttempt then
        ai.foragePathX, ai.foragePathY, ai.foragePathZ = nil, nil, nil
        ai.foragePartialContext = nil
    end
    ai.foragePlan, ai.foragePlanState = nil, nil
    ai.foragePlanResult, ai.foragePlanFailure = nil, nil
    ai.foragePlanning = nil
    ai.foragePartialUntil = nil
    ai.forageBlockedEdges, ai.forageExecutionFailures = nil, nil
    ai.forageForcePlan = nil
end

function BearMod.Pathing.retryBlockedForage(bear, ai)
    local path, index = ai.foragePath, ai.foragePathIndex or 2
    local node = path and path[index]
    if not node then return false end
    local previous = path[math.max(1, index-1)]
    local bx, by, z = bear:getX(), bear:getY(), math.floor(bear:getZ())
    local edge = BearMod.Pathing.edgeKey(previous.x, previous.y, node.x, node.y)
    local failures = ai.forageExecutionFailures or 0
    if BearMod.isDebug("AI_STATE") then
        -- Only sampled after 1.2 seconds without movement, never per-frame.
        local ok, detail = pcall(function()
            local dx, dy = node.x-bx, node.y-by
            local distance = math.sqrt(dx*dx+dy*dy)
            local step = math.max(0, math.min(BearMod.scaledMoveStep(WALK_STEP), distance-0.08))
                * BearMod.Health.moveFactor(bear, false)
            local nx, ny = bx, by
            if distance > 0 then nx, ny = bx+dx/distance*step, by+dy/distance*step end
            local square = BearMod.Navigation.safeStepSquares(bx, by, nx, ny, z)
            local contact = BearMod.Navigation.blockingObjectBetween(bx, by, nx, ny, z)
            local sprite = contact and contact:getSprite()
            local classified = BearMod.Obstacles.classifyBetween(bx, by, nx, ny, z)
            local centerEdge = BearMod.Obstacles.classifyBetween(previous.x, previous.y, node.x, node.y, z)
            return string.format("next=%.5f,%.5f stepSafe=%s stepWater=%s bodyNow=%s bodyNext=%s nodeBody=%s edgeBlocked=%s centerEdgeBlocked=%s object=%s breakable=%s",
                nx, ny, tostring(square ~= nil), tostring(square and square:isWaterSquare() or false),
                tostring(BearMod.Navigation.footprintBlocked(bx, by, z)),
                tostring(BearMod.Navigation.footprintBlocked(nx, ny, z)),
                tostring(BearMod.Navigation.footprintBlocked(node.x, node.y, z)),
                tostring(classified.blocksMovement), tostring(centerEdge.blocksMovement),
                tostring(sprite and sprite:getName() or (contact and "unnamed" or "none")),
                tostring(contact and BearMod.Obstacles.classifyObject(contact).breakable or false))
        end)
        print(string.format("BMFOODBLOCK id=%s action=%s failures=%d partial=%s index=%d/%d pos=%.5f,%.5f previous=%.2f,%.2f node=%.2f,%.2f edge=%s diagnosticOk=%s %s",
            tostring(bear:getAnimalID()), failures < 3 and "replan" or "give_up", failures,
            tostring(path._foodPartial == true), index, #path, bx, by, previous.x, previous.y,
            node.x, node.y, edge, tostring(ok), tostring(detail)))
    end
    if failures >= 3 then return false end
    ai.forageBlockedEdges = ai.forageBlockedEdges or {}
    ai.forageBlockedEdges[edge] = true
    ai.forageBlockedEdges[BearMod.Pathing.edgeKey(bx, by, node.x, node.y)] = true
    ai.forageExecutionFailures = failures + 1
    BearMod.PathJobs.cancelAI(ai, "forage")
    ai.foragePath, ai.foragePathIndex = nil, nil
    ai.foragePlanFailure, ai.foragePartialUntil = nil, nil
    ai.forageBlockedSince = nil
    ai.foragePlanning, ai.forageForcePlan = true, true
    bear:stopAllMovementNow()
    bear:setVariable("bearWalk", false)
    return true
end

function BearMod.Pathing.foodPartialOptions(ai, bear, food)
    local key = BearMod.Bait.targetKey(food)
    local context = ai.foragePartialContext
    if not context or context.key ~= key then
        context = {key=key, attempts=0, visited={{x=bear:getX(), y=bear:getY()}}}
        ai.foragePartialContext = context
    end
    if context.attempts >= 3 then return nil end
    return context
end

function BearMod.Pathing.acceptFoodPartial(bear, ai)
    local path, context = ai.foragePath, ai.foragePartialContext
    if not path or not path._foodPartial or not context then return end
    context.attempts = context.attempts + 1
    local endpoint = path[#path]
    context.visited[#context.visited+1] = {x=bear:getX(), y=bear:getY()}
    context.visited[#context.visited+1] = {x=endpoint.x, y=endpoint.y}
    ai.foragePartialUntil = BearMod.Clock.now() + 15000
    if BearMod.isDebug("AI_STATE") then
        print(string.format("BMFOODPARTIAL id=%s phase=start attempt=%d nodes=%d endpoint=%.2f,%.2f",
            tostring(bear:getAnimalID()), context.attempts, #path, endpoint.x, endpoint.y))
    end
end

function BearMod.Pathing.clearFallApproach(ai)
    BearMod.PathJobs.cancelAI(ai, "fall")
    ai.fallPath, ai.fallPathIndex = nil, nil
    ai.fallPathX, ai.fallPathY, ai.fallPathZ = nil, nil, nil
    ai.fallPathRetryAt = nil
    ai.fallPlanning, ai.fallPathFailure = nil, nil
end

function BearMod.Pathing.startFallApproach(ai, bear, now)
    BearMod.Pathing.clearFallApproach(ai)
    ai.fallApproach = true
    ai.fallApproachStartedAt = now
    ai.fallLastMoveAt = now
    ai.fallLastX, ai.fallLastY = bear:getX(), bear:getY()
end

function BearMod.Pathing.finishFallApproach(ai)
    BearMod.Pathing.clearFallApproach(ai)
    ai.fallApproach = nil
    ai.fallApproachStartedAt = nil
    ai.fallLastMoveAt = nil
    ai.fallLastX, ai.fallLastY = nil, nil
end

function BearMod.Pathing.fallApproachTimedOut(ai, bear, now)
    if ai.fallPlanning then
        ai.fallLastMoveAt = now
        return nil
    end
    local lastX, lastY = ai.fallLastX or bear:getX(), ai.fallLastY or bear:getY()
    local movedX, movedY = bear:getX() - lastX, bear:getY() - lastY
    if movedX * movedX + movedY * movedY >= 0.10 * 0.10 then
        ai.fallLastX, ai.fallLastY = bear:getX(), bear:getY()
        ai.fallLastMoveAt = now
    end
    if now - (ai.fallApproachStartedAt or now) >= BearMod.Pathing.FALL_MAX_MS then
        return "max_time"
    end
    if now - (ai.fallLastMoveAt or now) >= BearMod.Pathing.FALL_STUCK_MS then
        return "no_progress"
    end
    return nil
end

function BearMod.Pathing.followFallApproach(bear, ai)
    local path, index = ai.fallPath, ai.fallPathIndex or 2
    if not path or not path[index] then return false, 0 end
    local arrival = 0.08
    local node, dx, dy, distance
    while path[index] do
        node = path[index]
        dx, dy = node.x - bear:getX(), node.y - bear:getY()
        distance = math.sqrt(dx * dx + dy * dy)
        if distance > arrival + MANUAL_MOVE_EPSILON then break end
        index = index + 1
        ai.fallPathIndex = index
    end
    if not path[index] then return false, 0 end
    return glideDirection(bear, dx / distance, dy / distance,
        math.min(BearMod.scaledMoveStep(WALK_STEP),
            distance - arrival), false), distance
end

function BearMod.Pathing.clearPointSearch(ai)
    BearMod.PathJobs.cancelAI(ai, "point")
    ai.pointPath, ai.pointPathIndex = nil, nil
    ai.pointPathRetryAt = nil
    ai.pointPlanning = nil
end

function BearMod.Pathing.invalidateAfterObstacleBreak(ai)
    if not ai then return end
    BearMod.Pathing.clearRoam(ai)
    -- The obstacle changed, not the food goal. Preserve the attempt budget and
    -- visited points. Keep goal coordinates too: clearing them would trigger
    -- the target-change branch's full reset on the very next forage update.
    -- Cached blocked edges are still discarded because geometry has changed.
    BearMod.Pathing.clearForage(ai, true)
    BearMod.Pathing.clearPointSearch(ai)
    BearMod.Pathing.clearFallApproach(ai)

    -- Preserve pursuit ownership and its bounded timers, but discard only the
    -- tile route so a second fence segment can be evaluated immediately.
    ai.pursuitPath, ai.pursuitPathIndex = nil, nil
    ai.pursuitPathX, ai.pursuitPathY, ai.pursuitPathZ = nil, nil, nil
    ai.pursuitPathFailure = nil
    ai.pursuitRetryAt = 0
end

function BearMod.Pathing.followPointSearch(bear, ai)
    local path, index = ai.pointPath, ai.pointPathIndex or 2
    if not path or not path[index] then return false, 0 end
    local arrival = 0.08
    local node, dx, dy, distance
    while path[index] do
        node = path[index]
        dx, dy = node.x - bear:getX(), node.y - bear:getY()
        distance = math.sqrt(dx * dx + dy * dy)
        if distance > arrival + MANUAL_MOVE_EPSILON then break end
        index = index + 1
        ai.pointPathIndex = index
    end
    if not path[index] then return false, 0 end
    return glideDirection(bear, dx / distance, dy / distance,
        math.min(BearMod.scaledMoveStep(WALK_STEP),
            distance - arrival), false), distance
end

function BearMod.Pathing.updatePointSearch(bear, ai, now)
    local sourceX = ai.pointSourceX or ai.pointX
    local sourceY = ai.pointSourceY or ai.pointY
    local sourceZ = ai.pointSourceZ or ai.pointZ
    local sourceDx, sourceDy = sourceX - bear:getX(), sourceY - bear:getY()
    local sourceDistance = math.sqrt(sourceDx * sourceDx + sourceDy * sourceDy)
    local z = math.floor(bear:getZ())
    if ai.pointUnreachable then return false, false, sourceDistance end

    local dx, dy = ai.pointX - bear:getX(), ai.pointY - bear:getY()
    local distance = math.sqrt(dx * dx + dy * dy)
    local directSquare = ai.pointResolvedFinal
        and distance <= SEARCH_ARRIVAL_DIST + MANUAL_MOVE_EPSILON
        and BearMod.Navigation.safeStepSquares(
            bear:getX(), bear:getY(), ai.pointX, ai.pointY, z)
    if directSquare then
        BearMod.Movement.record(bear, "IDLE",
            BearMod.Movement.Result.ARRIVED, dx, dy, "point_search")
        return true, false, sourceDistance
    end

    if not ai.pointPath and now >= (ai.pointPathRetryAt or 0) then
        local goalX, goalY = sourceX, sourceY
        local span = math.max(math.abs(sourceDx), math.abs(sourceDy))
        local finalSegment = true
        if span > BearMod.Pathing.POINT_SEGMENT_RADIUS then
            local scale = BearMod.Pathing.POINT_SEGMENT_RADIUS / span
            goalX = bear:getX() + sourceDx * scale
            goalY = bear:getY() + sourceDy * scale
            finalSegment = false
        end
        local approachRadius = finalSegment
            and BearMod.Navigation.SEARCH_FINAL_APPROACH_RADIUS
            or BearMod.Navigation.SEARCH_SEGMENT_APPROACH_RADIUS
        local path, pathStatus, failureReason, usedRadius =
            BearMod.PathJobs.request(bear, "point", goalX, goalY, z, {
                ai = ai, minRadius = 0, maxRadius = approachRadius,
                maxNodes = BearMod.Pathing.ROAM_PATH_MAX_NODES,
                allowBreakables = BearMod.Movement.breakCost("SEARCH"),
                requireGoalEdge = false,
                retryMs = NAV_FAILED_RETRY_MS,
            })
        if pathStatus == "PENDING" then
            ai.pointPlanning = true
            bear:stopAllMovementNow()
            return false, false, sourceDistance
        end
        ai.pointPlanning = nil
        local endpoint = path and path[#path]
        local approachX = endpoint and endpoint.x or nil
        local approachY = endpoint and endpoint.y or nil
        ai.pointPath = path
        ai.pointPathIndex = ai.pointPath and 2 or nil
        ai.pointPathRetryAt = now + NAV_FAILED_RETRY_MS
        if ai.pointPath then
            ai.pointX, ai.pointY, ai.pointZ = approachX, approachY, z
            ai.pointResolvedFinal = finalSegment
            ai.pointApproachRadius = usedRadius
            ai.pointFailureReason = nil
            ai.pointPartialApproach = finalSegment and (usedRadius or 0) > 0
            ai.memory = ai.memory or {}
            ai.memory.searchApproachX, ai.memory.searchApproachY,
                ai.memory.searchApproachZ = approachX, approachY, z
        else
            ai.pointFailureCount = (ai.pointFailureCount or 0) + 1
            ai.pointFailureReason = failureReason
                or BearMod.Navigation.FailureReason.NO_ROUTE
            if ai.pointFailureCount >= BearMod.Navigation.SEARCH_MAX_FAILURES then
                ai.pointUnreachable = true
                BearMod.Navigation.rememberGoalFailure(ai, ai.pointFailureKey,
                    ai.pointFailureReason, now, goalX, goalY)
                BearMod.Movement.record(bear, "IDLE",
                    BearMod.Movement.Result.UNREACHABLE,
                    sourceDx, sourceDy, ai.pointFailureReason)
            end
        end
        print(string.format(
            "BMSEARCHPATH id=%s state=%s type=%s phase=%s nodes=%s source=%.3f,%.3f approach=%.3f,%.3f radius=%s reason=%s failures=%s",
            tostring(bear:getAnimalID()), tostring(ai.state),
            tostring(ai.searchType or "none"),
            ai.pointPath and "path_built" or "path_failed",
            ai.pointPath and tostring(#ai.pointPath) or "nil",
            sourceX, sourceY, tonumber(approachX) or -1,
            tonumber(approachY) or -1, tostring(usedRadius or "nil"),
            tostring(ai.pointFailureReason or "none"),
            tostring(ai.pointFailureCount or 0)))
    end

    if ai.pointPath then
        local moved, routeDistance = BearMod.Pathing.followPointSearch(bear, ai)
        if routeDistance > 0 then
            if not moved then
                ai.pointPath = nil
                ai.pointPathIndex = nil
                ai.pointPathRetryAt = now + NAV_FAILED_RETRY_MS
                ai.pointFailureCount = (ai.pointFailureCount or 0) + 1
                ai.pointFailureReason = BearMod.Navigation.FailureReason.STUCK
                if ai.pointFailureCount >= BearMod.Navigation.SEARCH_MAX_FAILURES then
                    ai.pointUnreachable = true
                    BearMod.Navigation.rememberGoalFailure(ai,
                        ai.pointFailureKey, ai.pointFailureReason, now,
                        ai.pointX, ai.pointY)
                    BearMod.Movement.record(bear, "IDLE",
                        BearMod.Movement.Result.STUCK,
                        sourceDx, sourceDy, "point_search_stuck")
                end
            end
            return false, moved, sourceDistance
        end
        local finalSegment = ai.pointResolvedFinal == true
        BearMod.Pathing.clearPointSearch(ai)
        if finalSegment then
            BearMod.Movement.record(bear, "IDLE",
                BearMod.Movement.Result.ARRIVED,
                sourceDx, sourceDy, "point_search_approach")
            return true, false, sourceDistance
        end
        -- Distant investigations are routed in bounded segments. Never fall
        -- back to a straight move: the next tick resolves another A* segment.
        ai.pointX, ai.pointY, ai.pointZ = sourceX, sourceY, sourceZ
        ai.pointResolvedFinal = nil
        ai.pointPartialApproach = nil
        ai.pointFailureCount = 0
        return false, false, sourceDistance
    end
    return false, false, sourceDistance
end

-- Reusable movement diagnostics.  The ordinary BMSTATE line only proves that
-- an actor is in ROAM; it cannot explain why a requested step was rejected.
-- Keep this inspection read-only and rate-limited so it is also safe to leave
-- enabled while diagnosing future navigation failures.
local function diagnosticObjectList(square)
    if not square then return "none" end
    local result = {}
    local function append(object, prefix)
        if not object then return end
        local className, descriptor = "?", ""
        pcall(function() className = object:getClass():getSimpleName() end)
        pcall(function()
            descriptor = BearMod.Navigation.objectDescriptor(object)
        end)
        result[#result + 1] = tostring(prefix) .. ":" .. tostring(className)
            .. "[" .. tostring(descriptor or "") .. "]"
    end
    pcall(function()
        local objects = square:getLuaTileObjectList()
        for i = 1, #objects do append(objects[i], "tile") end
    end)
    pcall(function()
        local moving = square:getMovingObjects()
        for i = 0, moving:size() - 1 do append(moving:get(i), "moving") end
    end)
    pcall(function()
        local bodies = square:getDeadBodys()
        for i = 0, bodies:size() - 1 do append(bodies:get(i), "corpse") end
    end)
    if #result == 0 then return "empty" end
    return table.concat(result, "|")
end

local function diagnoseRoamStep(bear, x, y)
    local cell = getCell()
    local z = math.floor(bear:getZ())
    if not cell then return "no_cell", "none", "none" end
    local fromSquare = bear:getSquare()
    local toSquare = cell:getGridSquare(math.floor(x), math.floor(y), z)
    if not fromSquare then return "no_from_square", "none", "none" end
    if not toSquare then
        return "no_to_square", tostring(math.floor(x)) .. "," .. tostring(math.floor(y)), "none"
    end
    local squareText = tostring(toSquare:getX()) .. "," .. tostring(toSquare:getY())
    if toSquare:isWaterSquare() then
        return "water", squareText, diagnosticObjectList(toSquare)
    end
    if BearMod.Navigation.squareCenterBlocked(toSquare) then
        return "center_blocked", squareText, diagnosticObjectList(toSquare)
    end
    local samples = {
        { x, y, "center" },
        { x + BEAR_FOOTPRINT_RADIUS, y, "east" },
        { x - BEAR_FOOTPRINT_RADIUS, y, "west" },
        { x, y + BEAR_FOOTPRINT_RADIUS, "south" },
        { x, y - BEAR_FOOTPRINT_RADIUS, "north" },
    }
    for i = 1, #samples do
        local sample = samples[i]
        local square = cell:getGridSquare(math.floor(sample[1]), math.floor(sample[2]), z)
        if BearMod.Navigation.squareCenterBlocked(square) then
            local sampleText = square and
                (tostring(square:getX()) .. "," .. tostring(square:getY())) or "none"
            return "footprint_" .. sample[3], sampleText, diagnosticObjectList(square)
        end
    end
    if BearMod.Navigation.edgeBlocked(fromSquare, toSquare) then
        return "edge_blocked", squareText, diagnosticObjectList(toSquare)
    end
    return "step_clear", squareText, diagnosticObjectList(toSquare)
end

-- Expose the read-only probe so FORAGE/HUNT diagnostics can use
-- exactly the same collision vocabulary without duplicating movement rules.
BearMod.diagnoseMovementStep = diagnoseRoamStep

local function logRoamDiagnostic(bear, ai, now, phase, moved, distance)
    if not DEBUG_MOVEMENT then return end
    -- Use wall-clock time for diagnostics. Fast-forward advances the authored
    -- simulation clock enough to expire a simulation-time throttle every frame.
    local realNow = tonumber(BearMod.Clock.realNow) or getTimestampMs()
    local routine = phase == "moving" or phase == "pause"
    local interval = routine and 2000 or 500
    if realNow < (ai.roamDiagRealAt or 0) then return end
    ai.roamDiagRealAt = realNow + interval
    local id = bear:getAnimalID()
    local goalX, goalY = ai.roamX, ai.roamY
    local path, index = ai.roamPath, ai.roamPathIndex or 2
    local node = path and path[index] or nil
    local inspectX = node and node.x or goalX or bear:getX()
    local inspectY = node and node.y or goalY or bear:getY()
    -- Object enumeration is only useful when movement or route creation fails.
    local detailed = phase == "move_failed" or phase == "goal_no_path"
    local reason, squareText, objects = "not_sampled", "none", "none"
    if detailed then
        reason, squareText, objects = diagnoseRoamStep(
            bear, inspectX, inspectY)
    end
    local fromSquare = bear:getSquare()
    local fromText = fromSquare and
        (tostring(fromSquare:getX()) .. "," .. tostring(fromSquare:getY())) or "none"
    local fromObjects = detailed and diagnosticObjectList(fromSquare)
        or "not_sampled"
    print(string.format(
        "BMROAM id=%s phase=%s moved=%s pos=%.3f,%.3f goal=%s,%s node=%s,%s path=%s index=%s dist=%s pause=%.0f settle=%.0f reason=%s from=%s fromObjects=%s next=%s nextObjects=%s",
        tostring(id), tostring(phase), tostring(moved), bear:getX(), bear:getY(),
        goalX and string.format("%.3f", goalX) or "nil",
        goalY and string.format("%.3f", goalY) or "nil",
        node and string.format("%.3f", node.x) or "nil",
        node and string.format("%.3f", node.y) or "nil",
        path and tostring(#path) or "nil", tostring(ai.roamPathIndex or "nil"),
        distance and string.format("%.3f", distance) or "nil",
        math.max(0, (ai.roamPauseUntil or 0) - now),
        math.max(0, (ai.settleUntil or 0) - now),
        tostring(reason), tostring(fromText), tostring(fromObjects),
        tostring(squareText), tostring(objects)))
end

function BearMod.Pathing.followForage(bear, ai)
    local path, index = ai.foragePath, ai.foragePathIndex or 2
    if not path or not path[index] then return false, nil end
    local node = path[index]
    local dx, dy = node.x - bear:getX(), node.y - bear:getY()
    if dx * dx + dy * dy <= 0.18 * 0.18 then
        index = index + 1
        ai.foragePathIndex = index
        node = path[index]
        if not node then return false, 0 end
        dx, dy = node.x - bear:getX(), node.y - bear:getY()
    end
    -- SEARCH_ARRIVAL_DIST is intentionally generous for roaming. Reusing it
    -- here stops the bear short of the final crop-adjacent tile, leaving the
    -- crop outside FORAGE_ARRIVAL_DIST and causing an endless crop_blocked
    -- loop. Food approach needs to reach the tile centre much more closely.
    local distance = math.sqrt(dx * dx + dy * dy)
    local arrival = 0.08
    if distance <= arrival then return false, distance end
    return glideDirection(bear, dx / distance, dy / distance,
        math.min(BearMod.scaledMoveStep(WALK_STEP),
            distance - arrival), false), distance
end

function BearMod.Pathing.buildForageApproach(bear, food)
    local z = math.floor(bear:getZ())
    if food.kind == "BAIT_ITEM" then
        -- A dropped world item is not a solid crop/object and may sit at any
        -- fractional position inside its tile. Approaching only a neighbouring
        -- tile centre can leave it farther than FORAGE_ARRIVAL_DIST even after
        -- the path is exhausted, causing an endless food_blocked cycle. Enter
        -- the item's own tile; its centre is always within eating distance.
        return BearMod.Pathing.build(bear,
            math.floor(food.x) + 0.5,
            math.floor(food.y) + 0.5, z, nil, nil,
            BearMod.Movement.breakCost("FORAGE"))
    end
    local bestPath
    -- Eating only requires reaching FORAGE_ARRIVAL_DIST, so route to a clear
    -- neighbouring tile instead of forcing the bear's centre onto the crop.
    -- This also supports raised farming plots whose world object is solid.
    -- Orthogonal neighbours are exactly one tile from the crop centre and
    -- therefore inside FORAGE_ARRIVAL_DIST. Diagonal centres are too far.
    for i = 1, 4 do
        local dir = BearMod.Pathing.ROAM_PATH_DIRS[i]
        local x, y = math.floor(food.x) + dir[1], math.floor(food.y) + dir[2]
        local path = BearMod.Pathing.build(bear, x + 0.5, y + 0.5, z,
            nil, nil, BearMod.Movement.breakCost("FORAGE"))
        if path and (not bestPath or #path < #bestPath) then bestPath = path end
    end
    return bestPath
end

local function roamScentSettings(hunger)
    if hunger >= HUNGER_DESPERATE then
        return BearMod.Pathing.ROAM_SCENT_RADIUS.desperate, 80
    elseif hunger >= HUNGER_ACTIVE then
        return BearMod.Pathing.ROAM_SCENT_RADIUS.active, 55
    elseif hunger >= HUNGER_OPPORTUNISTIC then
        return BearMod.Pathing.ROAM_SCENT_RADIUS.opportunistic, 30
    end
    return nil, 0
end

-- Smell may influence exploration, but it must never become a second target
-- system. Cache only a noisy unit direction; do not retain the prey object,
-- animal id or exact world position. Animals behind a different building shell
-- are heavily attenuated so a nearby barn does not act like transparent radar.
local function refreshRoamScent(bear, ai, now)
    if now < (ai.roamScentUntil or 0) then return end
    ai.roamScentUntil = now + BearMod.Pathing.ROAM_SCENT_SCAN_MS
    ai.roamScentX, ai.roamScentY, ai.roamScentDistance = nil, nil, nil

    local radius = roamScentSettings(ensureBearNeeds(bear))
    if not radius then return end
    local cell = getCell and getCell()
    local list = cell and cell:getObjectListForLua()
    if not list then return end

    local bearBuilding
    pcall(function()
        local square = bear:getSquare()
        bearBuilding = square and square:getBuilding()
    end)
    local bestDx, bestDy, bestDistance, bestEffectiveDistance
    for i = 0, list:size() - 1 do
        local candidate = list:get(i)
        local valid = validPreyAnimal(bear, candidate)
        if valid and now < (ai.unreachablePreyUntil or 0) then
            if candidate:getAnimalID() == ai.unreachablePreyId then
                valid = false
            elseif ai.unreachablePreyX and ai.unreachablePreyY
                    and math.floor(candidate:getZ()) == (ai.unreachablePreyZ or -99) then
                local blockedDx = candidate:getX() - ai.unreachablePreyX
                local blockedDy = candidate:getY() - ai.unreachablePreyY
                local blockedRadius = BearMod.Pathing.PURSUIT_PREY_COOLDOWN_RADIUS
                if blockedDx * blockedDx + blockedDy * blockedDy
                        <= blockedRadius * blockedRadius then
                    valid = false
                end
            end
        end
        if valid then
            local dx = candidate:getX() - bear:getX()
            local dy = candidate:getY() - bear:getY()
            local distance = math.sqrt(dx * dx + dy * dy)
            if distance > 0.001 and distance <= radius then
                local attenuation = 1.0
                local targetBuilding
                pcall(function()
                    local square = candidate:getSquare()
                    targetBuilding = square and square:getBuilding()
                end)
                if targetBuilding and targetBuilding ~= bearBuilding then
                    attenuation = 0.1
                end
                local effectiveDistance = distance / attenuation
                if effectiveDistance <= radius and (not bestEffectiveDistance
                        or effectiveDistance < bestEffectiveDistance) then
                    bestDx, bestDy = dx, dy
                    bestDistance = distance
                    bestEffectiveDistance = effectiveDistance
                end
            end
        end
    end
    if not bestDistance then return end

    -- The component noise deliberately prevents the cached direction from
    -- revealing the prey's precise bearing or repeatedly choosing one ray.
    local nx = bestDx / bestDistance + ZombRand(-30, 31) / 100
    local ny = bestDy / bestDistance + ZombRand(-30, 31) / 100
    local length = math.sqrt(nx * nx + ny * ny)
    if length > 0.001 then
        ai.roamScentX, ai.roamScentY = nx / length, ny / length
        ai.roamScentDistance = bestDistance
    end
end

local function roamHistoryPenalty(ai, x, y, now)
    local history = ai.roamHistory
    if not history then return 0 end
    local penalty = 0
    for i = #history, 1, -1 do
        local entry = history[i]
        if now >= entry.untilAt then
            table.remove(history, i)
        else
            local dx, dy = x - entry.x, y - entry.y
            local distance = math.sqrt(dx * dx + dy * dy)
            if distance < 4 then
                penalty = math.max(penalty, (4 - distance) / 2)
            end
        end
    end
    return penalty
end

local function rememberRoamGoal(ai, x, y, now)
    if not x or not y then return end
    ai.roamHistory = ai.roamHistory or {}
    ai.roamHistory[#ai.roamHistory + 1] = {
        x = x, y = y, untilAt = now + BearMod.Pathing.ROAM_HISTORY_MS }
    while #ai.roamHistory > BearMod.Pathing.ROAM_HISTORY_MAX do
        table.remove(ai.roamHistory, 1)
    end
end

-- Real idle roaming for BearMod-owned movement. Native animal wandering can
-- enter AnimalPathFindState and invalidate Bear37's render transform, so ROAM
-- selects short local destinations and uses the same proven manual walk as
-- investigation/foraging.
function BearMod.updateRoam(bear, ai, now)
    if not bear or not ai then return end
    local convalescing = BearMod.Health.updateConvalescence(
        bear, ai, now)
    local recoveryCfg = BearMod.Health.recoveryConfig()
    if not ai.nextRoamRestAt then
        if convalescing then
            ai.nextRoamRestAt = now + ZombRand(
                math.floor(tonumber(
                    recoveryCfg.convalescenceMoveMinMs) or 10000),
                math.floor(tonumber(
                    recoveryCfg.convalescenceMoveMaxMs) or 20000) + 1)
        else
            ai.nextRoamRestAt = now + ZombRand(40000, 60001)
        end
    end
    if ai.recovering and now >= (ai.roamPauseUntil or 0) then
        ai.recovering = false
    end
    if now < (ai.settleUntil or 0) or now < (ai.roamPauseUntil or 0) then
        logRoamDiagnostic(bear, ai, now, "pause", false, nil)
        bear:getBehavior():setBlockMovement(true)
        bear:stopAllMovementNow()
        local holdSelected = false
        pcall(function() holdSelected = bear:getVariableBoolean("bearHold") end)
        if not ai.holdVisual or not holdSelected then
            -- Select breathing Idle before releasing locomotion. Leaving both
            -- selectors false even for one update can invalidate Bear37's skin.
            syncHoldAnim(bear, true)
            ai.holdVisual = true
        end
        bear:setVariable("animalRunning", false)
        bear:setVariable("bearChase", false)
        bear:setVariable("bearWalk", false)
        return
    end

    if not convalescing and BearMod.SpawnWard.tryNearbyStrike(bear, ai, now) then return end
    local z = math.floor(bear:getZ())
    local needsGoal = not ai.roamX or not ai.roamY
        or math.floor(ai.roamZ or -99) ~= z
        or now >= (ai.roamGoalUntil or 0)
    if needsGoal then
        BearMod.Pathing.clearRoam(ai)
        ai.roamX, ai.roamY, ai.roamZ = nil, nil, nil
        ai.roamGoalScentBiased = false
        if not convalescing then refreshRoamScent(bear, ai, now) end
        if ai.avoidReturnUntil and now >= ai.avoidReturnUntil then
            ai.avoidReturnX, ai.avoidReturnY = nil, nil
            ai.avoidReturnUntil = nil
        end
        local avoidReturn = not convalescing
            and ai.avoidReturnX and ai.avoidReturnY
            and now < (ai.avoidReturnUntil or 0)
        local _, biasChance = roamScentSettings(ensureBearNeeds(bear))
        local useScent = not convalescing and not avoidReturn
            and ai.roamScentX and ai.roamScentY
            and ZombRand(0, 100) < biasChance
        local cell = getCell()
        local bestCandidate, bestScore
        for _ = 1, 12 do
            local radius = convalescing and ZombRand(3, 7)
                or ZombRand(4, 10)
            local dx, dy = ZombRand(-radius, radius + 1), ZombRand(-radius, radius + 1)
            if math.abs(dx) + math.abs(dy) >= 3 then
                local x, y = math.floor(bear:getX()) + dx, math.floor(bear:getY()) + dy
                local square = cell and cell:getGridSquare(x, y, z)
                if square and not square:isWaterSquare()
                        and not BearMod.Navigation.squareCenterBlocked(square)
                        and BearMod.Health.isConvalescencePoint(
                            bear, ai, x + 0.5, y + 0.5, z) then
                    local length = math.sqrt(dx * dx + dy * dy)
                    local score = ZombRand(0, 1001) / 1000
                        - roamHistoryPenalty(ai, x + 0.5, y + 0.5, now)
                    if useScent and length > 0.001 then
                        local alignment = (dx / length) * ai.roamScentX
                            + (dy / length) * ai.roamScentY
                        score = score + alignment * 2
                    end
                    if avoidReturn then
                        local currentDistance = math.sqrt(
                            (bear:getX() - ai.avoidReturnX) ^ 2
                            + (bear:getY() - ai.avoidReturnY) ^ 2)
                        local candidateDistance = math.sqrt(
                            (x + 0.5 - ai.avoidReturnX) ^ 2
                            + (y + 0.5 - ai.avoidReturnY) ^ 2)
                        score = score + (candidateDistance - currentDistance)
                            * (tonumber((BearMod.FIRST_ENCOUNTER or {})
                                ["avoidReturnProgressWeight"]) or 0.75)
                    end
                    if not bestScore or score > bestScore then
                        bestScore = score
                        bestCandidate = { x = x + 0.5, y = y + 0.5, z = z }
                    end
                end
            end
        end
        if bestCandidate then
            ai.roamX, ai.roamY, ai.roamZ =
                bestCandidate.x, bestCandidate.y, bestCandidate.z
            ai.roamGoalUntil = now + 12000
            ai.roamGoalScentBiased = useScent == true
        end
        if not ai.roamX then
            ai.roamPauseUntil = now + 1500
            return
        end
        local roamPlanStatus = BearMod.Pathing.requestRoam(bear, ai)
        ai.roamMoveFailures = 0
        if DEBUG_AI_STATE and ai.roamGoalScentBiased then
            print(string.format(
                "BMROAMSCENT id=%s dir=%.3f,%.3f preyDist=%.3f goal=%.3f,%.3f",
                tostring(bear:getAnimalID()), ai.roamScentX, ai.roamScentY,
                ai.roamScentDistance or -1, ai.roamX, ai.roamY))
        end
        logRoamDiagnostic(bear, ai, now, ai.roamPath and "goal_path_built"
            or (roamPlanStatus == "PENDING" and "goal_path_pending"
                or "goal_no_path"), false, nil)
        if roamPlanStatus == "PENDING" then
            bear:stopAllMovementNow()
            return
        elseif not ai.roamPath then
            -- Never fall back to a straight-line walk for roaming. A failed A*
            -- candidate is discarded so protected structures are not pushed.
            ai.roamX, ai.roamY, ai.roamZ = nil, nil, nil
            ai.roamGoalUntil = nil
            ai.roamPauseUntil = now + 500
            return
        end
    end

    if ai.roamPlanning and not ai.roamPath then
        local roamPlanStatus = BearMod.Pathing.requestRoam(bear, ai)
        if roamPlanStatus == "PENDING" then
            bear:stopAllMovementNow()
            return
        elseif not ai.roamPath then
            rememberRoamGoal(ai, ai.roamX, ai.roamY, now)
            ai.roamX, ai.roamY, ai.roamZ = nil, nil, nil
            ai.roamGoalUntil = nil
            ai.roamGoalScentBiased = false
            ai.roamMoveFailures = 0
            ai.roamPauseUntil = now + 500
            return
        end
    end

    local moved, distance
    if ai.roamPath then
        moved, distance = BearMod.Pathing.followRoam(bear, ai)
        if distance == 0 then
            distance = math.sqrt((ai.roamX - bear:getX()) ^ 2
                + (ai.roamY - bear:getY()) ^ 2)
        end
    else
        moved, distance = glideTowardPoint(bear, ai.roamX, ai.roamY)
    end
    if moved then ai.roamMoveFailures = 0 end
    logRoamDiagnostic(bear, ai, now, moved and "moving" or "move_failed",
        moved, distance)
    local goalDistance = math.sqrt((ai.roamX - bear:getX()) ^ 2
        + (ai.roamY - bear:getY()) ^ 2)
    if goalDistance <= SEARCH_ARRIVAL_DIST + MANUAL_MOVE_EPSILON then
        BearMod.Movement.record(bear, "IDLE",
            BearMod.Movement.Result.ARRIVED, nil, nil, "roam_goal")
        rememberRoamGoal(ai, ai.roamX, ai.roamY, now)
        ai.roamX, ai.roamY, ai.roamZ = nil, nil, nil
        ai.roamGoalScentBiased = false
        ai.roamMoveFailures = 0
        BearMod.Pathing.clearRoam(ai)
        ai.roamGoalUntil = nil
        if now >= (ai.nextRoamRestAt or 0) then
            local restDuration
            if convalescing then
                restDuration = ZombRand(
                    math.floor(tonumber(
                        recoveryCfg.convalescenceRestMinMs) or 5000),
                    math.floor(tonumber(
                        recoveryCfg.convalescenceRestMaxMs) or 10000) + 1)
            else
                restDuration = ZombRand(3000, 7001)
            end
            ai.roamPauseUntil = now + restDuration
            -- Measure the requested 40-60 second interval from the end of the
            -- current rest, preventing clustered pauses after a short goal.
            if convalescing then
                ai.nextRoamRestAt = ai.roamPauseUntil + ZombRand(
                    math.floor(tonumber(
                        recoveryCfg.convalescenceMoveMinMs) or 10000),
                    math.floor(tonumber(
                        recoveryCfg.convalescenceMoveMaxMs) or 20000) + 1)
            else
                ai.nextRoamRestAt = ai.roamPauseUntil
                    + ZombRand(40000, 60001)
            end
            local recovered, recoveryResult =
                BearMod.Health.applyForestRestRecovery(bear, ai, now)
            ai.recovering = recovered > 0
            bear:getBehavior():setBlockMovement(true)
            bear:stopAllMovementNow()
            local holdSelected = false
            pcall(function() holdSelected = bear:getVariableBoolean("bearHold") end)
            if not ai.holdVisual or not holdSelected then
                -- Destination first, then release the walking selector.
                syncHoldAnim(bear, true)
                ai.holdVisual = true
            end
            bear:setVariable("animalRunning", false)
            bear:setVariable("bearChase", false)
            bear:setVariable("bearWalk", false)
            print(string.format(
                "BMROAMREST id=%s duration=%d nextIn=%d recover=%.2f result=%s",
                tostring(bear:getAnimalID()), restDuration,
                ai.nextRoamRestAt - ai.roamPauseUntil,
                recovered, tostring(recoveryResult)))
        else
            -- Keep Walk selected and choose the next local destination on the
            -- next tick. Goal arrival by itself is no longer a rest trigger.
            ai.roamPauseUntil = nil
        end
    elseif not moved and now + 1000 < (ai.roamGoalUntil or 0) then
        -- Keep the committed destination while rebuilding its route. The old
        -- one-second expiry selected a completely new random goal on every
        -- failure, which made the head flick rapidly and could hold the bear
        -- motionless after combat. Abandon it only after bounded failures.
        ai.roamMoveFailures = (ai.roamMoveFailures or 0) + 1
        BearMod.Pathing.clearRoam(ai)
        if ai.roamMoveFailures <= 3 then
            BearMod.Pathing.requestRoam(bear, ai)
        end
        if ai.roamPlanning then
            ai.roamGoalUntil = math.max(ai.roamGoalUntil or 0, now + 2000)
        elseif not ai.roamPath then
            rememberRoamGoal(ai, ai.roamX, ai.roamY, now)
            ai.roamX, ai.roamY, ai.roamZ = nil, nil, nil
            ai.roamGoalUntil = nil
            ai.roamGoalScentBiased = false
            ai.roamMoveFailures = 0
            ai.roamPauseUntil = now + 500
        else
            ai.roamGoalUntil = math.max(ai.roamGoalUntil or 0, now + 2000)
        end
    end
end

function BearMod.rememberVisibleTarget(ai, target, now)
    ai.lastSeenX, ai.lastSeenY, ai.lastSeenZ = target:getX(), target:getY(), target:getZ()
    ai.lastSeenAt = now
    if BearMod.Brain.isCombat(ai)
            and instanceof(target, "IsoPlayer")
            and not instanceof(target, "IsoAnimal") then
        BearMod.CombatMemory.refresh(ai, target, now)
    end
    BearMod.Brain.ensure(ai, now)
    ai.memory.lastSeenX, ai.memory.lastSeenY, ai.memory.lastSeenZ =
        ai.lastSeenX, ai.lastSeenY, ai.lastSeenZ
    ai.memory.lastSeenAt = now
end

function BearMod.Sensing.targetType(target)
    if not target then return nil end
    if instanceof(target, "IsoAnimal") then return "animal" end
    if instanceof(target, "IsoZombie") then return "zombie" end
    if instanceof(target, "IsoPlayer") then return "player" end
    return "other"
end

function BearMod.Sensing.targetDistance(bear, target, targetType)
    if targetType == "player" then return effectiveSightDistance(bear, target) end
    if targetType == "zombie" then return BEAR_ZOMBIE_AGGRO_DIST end
    if targetType == "animal" then return BearMod.Sensing.preyDistance(bear) end
    return SIGHT_FRONT_DIST
end

function BearMod.Sensing.activePursuit(ai)
    if not ai then return false end
    if BearMod.Brain.isCombat(ai, "APPROACH")
            or BearMod.Brain.isCombat(ai, "CHARGE")
            or BearMod.Brain.isCombat(ai, "CLOSE_ATTACK") then
        return true
    end
    return ai.state == "HUNT"
        and (ai.huntPhase == "STALK" or ai.huntPhase == "RUSH")
end

function BearMod.Brain.startSearch(id, searchType, now, reason)
    now = now or BearMod.Clock.now()
    local existing = BearMod.AI[id]
    local previousType = existing and (existing.searchType
        or BearMod.Brain.LegacySearchTypes[existing.state]) or nil
    local wasSearch = existing and (existing.state == "SEARCH"
        or BearMod.Brain.LegacySearchTypes[existing.state] ~= nil)
    local ai = setAIState(id, "SEARCH", nil, reason)
    if not wasSearch or previousType ~= searchType then
        if BearMod.Pathing and BearMod.Pathing.clearPointSearch then
            BearMod.Pathing.clearPointSearch(ai)
        end
        ai.pointX, ai.pointY, ai.pointZ = nil, nil, nil
        ai.arrivedAt = nil
        ai.searchStartedAt = now
        ai.confirmUntil = nil
    end
    ai.searchType = searchType
    ai.visualLostAt = nil
    ai.visualLostTarget = nil
    ai.visualLostType = nil
    ai.visualLostLogged = nil
    BearMod.Brain.syncLegacy(ai, BearMod.Bears[id], now, reason)
    return ai
end

local function startPointSearch(id, searchType, x, y, z, now, duration,
        searchTarget, searchTargetType, stimulusKey, stimulusBuilding, heardSound)
    local ai = BearMod.Brain.startSearch(id, searchType, now,
        "point_" .. string.lower(searchType or "search"))
    BearMod.Pathing.clearPointSearch(ai)
    ai.pointSourceX, ai.pointSourceY, ai.pointSourceZ = x, y, z
    ai.pointX, ai.pointY, ai.pointZ = x, y, z
    ai.pointResolvedFinal = nil
    ai.pointApproachRadius = nil
    ai.pointPartialApproach = nil
    ai.pointFailureCount = 0
    ai.pointFailureReason = nil
    ai.pointUnreachable = nil
    local failureKind = (searchType == "SOUND"
        or searchType == "COMBAT_SOUND") and "SOUND" or searchType
    ai.pointFailureKey = BearMod.Navigation.failureKey(
        failureKind, stimulusKey, x, y, z)
    ai.pointStimulusKey = stimulusKey
    ai.pointStimulusBuilding = stimulusBuilding
    ai.pointSoundBaseline = BearMod.SoundInterest.baseline(heardSound)
    ai.arrivedAt = nil
    if searchType == "SOUND" or searchType == "COMBAT_SOUND" then
        -- Sound lifetime and investigation lifetime are different things.
        -- Give walking its own distance-scaled safety deadline, then start the
        -- short investigation timer only after the bear actually arrives.
        local bear = BearMod.Bears[id]
        local dx = bear and x - bear:getX() or 0
        local dy = bear and y - bear:getY() or 0
        local distance = math.sqrt(dx * dx + dy * dy)
        local travelMs = math.max(15000,
            math.min(120000, math.floor(distance * 2000 + 10000)))
        ai.searchTravelUntil = now + travelMs
        ai.searchInvestigateMs = math.min(INVESTIGATE_WAIT_MS,
            math.max(1000, duration or INVESTIGATE_WAIT_MS))
        -- Legacy action projection expects untilAt to exist. It is replaced
        -- with the arrival-based deadline as soon as the destination is met.
        ai.untilAt = ai.searchTravelUntil
    else
        ai.searchTravelUntil = nil
        ai.searchInvestigateMs = nil
        ai.untilAt = now + duration
    end
    ai.searchTarget = searchTarget
    ai.searchTargetType = searchTargetType
    BearMod.Brain.ensure(ai, now)
    ai.memory.searchX, ai.memory.searchY, ai.memory.searchZ = x, y, z
    ai.memory.searchApproachX, ai.memory.searchApproachY,
        ai.memory.searchApproachZ = nil, nil, nil
    if searchType == "SOUND" or searchType == "COMBAT_SOUND" then
        ai.memory.heardX, ai.memory.heardY, ai.memory.heardZ = x, y, z
    end
    BearMod.Brain.syncLegacy(ai, BearMod.Bears[id], now)
    return ai
end

-- Keep the established point-search/path-following implementation as the
-- single movement backend for special searches.  Exposing this narrow wrapper
-- avoids duplicating its navigation state in the persistent revenge feature.
BearMod.Brain.startPointSearch = function(...)
    return startPointSearch(...)
end

BearMod.RevengeHunt = BearMod.RevengeHunt or {}

function BearMod.RevengeHunt.config()
    return BearMod.REVENGE_HUNT or {}
end

function BearMod.RevengeHunt.debug(animal, phase, detail)
    if not BearMod.isDebug("AI_STATE") then return end
    print(string.format("BMREVENGE id=%s phase=%s %s",
        tostring(animal and animal:getAnimalID() or "none"),
        tostring(phase or "unknown"), tostring(detail or "")))
end

function BearMod.RevengeHunt.armAfterRecovery(animal, reason)
    if not animal or BearMod.RevengeHunt.config().enabled == false then return end
    local data = animal:getModData()
    data.BearModRevengeHuntReady = true
    data.BearModRevengeHuntRecoveryHours = BearMod.Clock.worldAgeHours()
    data.BearModRevengeHuntRecoveryReason = tostring(reason or "recovered")
    BearMod.RevengeHunt.debug(animal, "armed",
        "reason=" .. tostring(reason or "recovered"))
end

function BearMod.RevengeHunt.recordByKey(animal, key)
    local store = BearMod.AttackerMemory.ensure(animal)
    local record = store and store[key] or nil
    if type(record) ~= "table" or record.emotion ~= "REVENGE" then return nil end
    local expiry = tonumber(record.expiresWorldHours)
    if expiry and BearMod.Clock.worldAgeHours() >= expiry then return nil end
    return record
end

function BearMod.RevengeHunt.bestRecord(animal)
    local cfg = BearMod.RevengeHunt.config()
    local best = nil
    for _, record in pairs(BearMod.AttackerMemory.ensure(animal) or {}) do
        if type(record) == "table" and record.emotion == "REVENGE"
                and tonumber(record.lastX) and tonumber(record.lastY)
                and (tonumber(record.memoryStrength) or 0)
                    >= (tonumber(cfg.minMemoryStrength) or 0.40)
                and (not tonumber(record.expiresWorldHours)
                    or BearMod.Clock.worldAgeHours()
                        < tonumber(record.expiresWorldHours))
                and (not best or (tonumber(record.memoryStrength) or 0)
                    > (tonumber(best.memoryStrength) or 0)) then
            best = record
        end
    end
    return best
end

function BearMod.RevengeHunt.clearData(animal)
    if not animal then return end
    local data = animal:getModData()
    data.BearModRevengeHuntActive = nil
    data.BearModRevengeHuntReady = nil
    data.BearModRevengeHuntPhase = nil
    data.BearModRevengeHuntAttackerKey = nil
    data.BearModRevengeHuntX = nil
    data.BearModRevengeHuntY = nil
    data.BearModRevengeHuntZ = nil
    data.BearModRevengeHuntStartedHours = nil
    data.BearModRevengeHuntEndsHours = nil
    data.BearModRevengeHuntLocalIndex = nil
    data.BearModRevengeHuntCurrentX = nil
    data.BearModRevengeHuntCurrentY = nil
    data.BearModRevengeHuntCurrentZ = nil
end

function BearMod.RevengeHunt.cancel(animal, reason, outcome)
    if not animal then return false end
    local data = animal:getModData()
    local key = data.BearModRevengeHuntAttackerKey
    local record = key and BearMod.RevengeHunt.recordByKey(animal, key)
    if record then
        record.revengeHuntLastOutcome = tostring(outcome or reason or "abandoned")
        record.revengeHuntLastEndedHours = BearMod.Clock.worldAgeHours()
        record.revengeHuntCooldownUntil = record.revengeHuntLastEndedHours
            + math.max(0, tonumber(BearMod.RevengeHunt.config()
                .retryCooldownHours) or 24)
    end
    BearMod.RevengeHunt.debug(animal, outcome or "abandoned",
        "reason=" .. tostring(reason or "unknown")
            .. " attacker=" .. tostring(key or "none"))
    BearMod.RevengeHunt.clearData(animal)
    return true
end

function BearMod.RevengeHunt.cancelForRecord(animal, record, reason)
    if not animal or type(record) ~= "table" then return false end
    local data = animal:getModData()
    if data.BearModRevengeHuntAttackerKey ~= record.attackerKey then return false end
    return BearMod.RevengeHunt.cancel(animal, reason, "abandoned")
end

function BearMod.RevengeHunt.abortReason(animal)
    if not animal then return "invalid_bear" end
    local cfg = BearMod.RevengeHunt.config()
    local data = animal:getModData()
    local record = BearMod.RevengeHunt.recordByKey(
        animal, data.BearModRevengeHuntAttackerKey)
    if not record then return "memory_inactive" end
    local health, maximum, stage = BearMod.Health.ensure(animal)
    if stage == "SEVERE" or health / math.max(1, maximum)
            < (tonumber(cfg.minHealthFraction) or 0.35) then
        return "health_too_low"
    end
    if ensureBearNeeds(animal) > (tonumber(cfg.maxHunger) or 80) then
        return "desperate_hunger"
    end
    if BearMod.Clock.worldAgeHours()
            >= (tonumber(data.BearModRevengeHuntEndsHours) or math.huge) then
        return "hunt_timeout"
    end
    return nil
end

function BearMod.RevengeHunt.abortActiveSearch(animal, ai, now)
    if not BearMod.RevengeHunt.isSearch(ai) then return false end
    local reason = BearMod.RevengeHunt.abortReason(animal)
    if not reason then return false end
    BearMod.RevengeHunt.cancel(animal, reason, "abandoned")
    BearMod.Pathing.clearPointSearch(ai)
    BearMod.finishSpecialAnim(animal, "walk")
    animal:getBehavior():setBlockMovement(false)
    BearMod.updateRoam(animal, setAIState(animal:getAnimalID(), "ROAM", nil,
        "revenge_" .. reason), now)
    return true
end

function BearMod.RevengeHunt.isSearch(ai)
    return ai and ai.state == "SEARCH"
        and (ai.searchType == "REVENGE_RETURN"
            or ai.searchType == "REVENGE_LOCAL")
end

function BearMod.RevengeHunt.matchesPlayer(animal, player)
    if not animal or not player then return false end
    local key = BearMod.AttackerMemory.identity(player)
    return key ~= nil and animal:getModData().BearModRevengeHuntAttackerKey == key
end

function BearMod.RevengeHunt.startPoint(animal, searchType, x, y, z, now,
        duration)
    local ai = BearMod.Brain.startPointSearch(animal:getAnimalID(), searchType,
        x, y, z, now, duration, nil, "player")
    ai.searchResumeGoal = "REVENGE"
    return ai
end

function BearMod.RevengeHunt.startReturn(animal, record, now, resumed)
    local cfg = BearMod.RevengeHunt.config()
    local data = animal:getModData()
    local dx = tonumber(record.lastX) - animal:getX()
    local dy = tonumber(record.lastY) - animal:getY()
    local distance = math.sqrt(dx * dx + dy * dy)
    local duration = math.max(tonumber(cfg.returnTravelMinMs) or 120000,
        math.min(tonumber(cfg.returnTravelMaxMs) or 900000,
            distance * (tonumber(cfg.returnTravelMsPerTile) or 4000)))
    data.BearModRevengeHuntActive = true
    data.BearModRevengeHuntReady = nil
    data.BearModRevengeHuntPhase = "RETURN"
    data.BearModRevengeHuntAttackerKey = record.attackerKey
    data.BearModRevengeHuntX = tonumber(record.lastX)
    data.BearModRevengeHuntY = tonumber(record.lastY)
    data.BearModRevengeHuntZ = tonumber(record.lastZ) or 0
    data.BearModRevengeHuntStartedHours = tonumber(
        data.BearModRevengeHuntStartedHours) or BearMod.Clock.worldAgeHours()
    data.BearModRevengeHuntEndsHours = tonumber(data.BearModRevengeHuntEndsHours)
        or data.BearModRevengeHuntStartedHours
            + math.max(1, tonumber(cfg.maximumHours) or 24)
    data.BearModRevengeHuntLocalIndex = nil
    data.BearModRevengeHuntCurrentX = nil
    data.BearModRevengeHuntCurrentY = nil
    data.BearModRevengeHuntCurrentZ = nil
    BearMod.RevengeHunt.startPoint(animal, "REVENGE_RETURN",
        data.BearModRevengeHuntX, data.BearModRevengeHuntY,
        data.BearModRevengeHuntZ, now, duration)
    BearMod.RevengeHunt.debug(animal, resumed and "resume_return" or "start",
        string.format("attacker=%s strength=%.3f distance=%.2f goal=%.2f,%.2f",
            tostring(record.attackerKey), tonumber(record.memoryStrength) or 0,
            distance, data.BearModRevengeHuntX,
            data.BearModRevengeHuntY))
    return true
end

function BearMod.RevengeHunt.startLocalPoint(animal, now)
    local cfg = BearMod.RevengeHunt.config()
    local data = animal:getModData()
    local count = math.max(1, math.floor(tonumber(cfg.localSearchPoints) or 4))
    local index = (tonumber(data.BearModRevengeHuntLocalIndex) or 0) + 1
    if index > count then
        BearMod.RevengeHunt.cancel(animal, "site_searched", "completed")
        return false
    end
    local minimum = tonumber(cfg.localSearchRadiusMin) or 7
    local maximum = math.max(minimum,
        tonumber(cfg.localSearchRadiusMax) or 14)
    local radius = minimum + (maximum - minimum) * ((index - 1) / count)
    local phase = BearMod.Personality.stableValue(animal, "revenge_search")
        * math.pi * 2
    local angle = phase + (index - 1) * math.pi * 2 / count
    local x = (tonumber(data.BearModRevengeHuntX) or animal:getX())
        + math.cos(angle) * radius
    local y = (tonumber(data.BearModRevengeHuntY) or animal:getY())
        + math.sin(angle) * radius
    local z = tonumber(data.BearModRevengeHuntZ) or animal:getZ()
    data.BearModRevengeHuntPhase = "LOCAL_SEARCH"
    data.BearModRevengeHuntLocalIndex = index
    data.BearModRevengeHuntCurrentX = x
    data.BearModRevengeHuntCurrentY = y
    data.BearModRevengeHuntCurrentZ = z
    BearMod.RevengeHunt.startPoint(animal, "REVENGE_LOCAL", x, y, z, now,
        tonumber(cfg.localPointTravelMs) or 120000)
    BearMod.RevengeHunt.debug(animal, "local_point",
        string.format("index=%d/%d goal=%.2f,%.2f", index, count, x, y))
    return true
end

function BearMod.RevengeHunt.handlePointResult(animal, ai, now, arrived,
        unreachable)
    if not BearMod.RevengeHunt.isSearch(ai)
            or not arrived and not unreachable then return false end
    if ai.searchType == "REVENGE_RETURN" and arrived then
        BearMod.RevengeHunt.debug(animal, "return_arrived",
            string.format("pos=%.2f,%.2f", animal:getX(), animal:getY()))
        BearMod.Pathing.clearPointSearch(ai)
        BearMod.RevengeHunt.startLocalPoint(animal, now)
        return true
    end
    animal:getModData().BearModRevengeHuntCurrentX = nil
    animal:getModData().BearModRevengeHuntCurrentY = nil
    animal:getModData().BearModRevengeHuntCurrentZ = nil
    if ai.searchType == "REVENGE_RETURN" and unreachable then
        BearMod.RevengeHunt.cancel(animal,
            ai.pointFailureReason or "return_unreachable", "abandoned")
        setAIState(animal:getAnimalID(), "ROAM", nil, "revenge_return_failed")
        return true
    end
    BearMod.Pathing.clearPointSearch(ai)
    if BearMod.RevengeHunt.startLocalPoint(animal, now) then return true end
    setAIState(animal:getAnimalID(), "ROAM", nil, "revenge_site_searched")
    return true
end

function BearMod.RevengeHunt.redirectToSound(animal, ai, sound, now)
    if not BearMod.RevengeHunt.isSearch(ai) or not sound
            or sound.key == ai.lastHeardKey then return false end
    local record, player = BearMod.AttackerMemory.fromSound(animal, sound)
    if not record or not player
            or not BearMod.RevengeHunt.matchesPlayer(animal, player) then
        return false
    end
    local data = animal:getModData()
    data.BearModRevengeHuntPhase = "LOCAL_SEARCH"
    data.BearModRevengeHuntX = sound.x
    data.BearModRevengeHuntY = sound.y
    data.BearModRevengeHuntZ = sound.z
    data.BearModRevengeHuntLocalIndex = 0
    data.BearModRevengeHuntCurrentX = sound.x
    data.BearModRevengeHuntCurrentY = sound.y
    data.BearModRevengeHuntCurrentZ = sound.z
    local redirected = BearMod.RevengeHunt.startPoint(animal,
        "REVENGE_LOCAL", sound.x, sound.y, sound.z, now,
        tonumber(BearMod.RevengeHunt.config().localPointTravelMs) or 120000)
    redirected.lastHeardKey = sound.key
    BearMod.RevengeHunt.debug(animal, "sound_redirect",
        string.format("goal=%.2f,%.2f", sound.x, sound.y))
    return true
end

function BearMod.RevengeHunt.reacquired(animal, player)
    local key = animal:getModData().BearModRevengeHuntAttackerKey
    local record = BearMod.RevengeHunt.recordByKey(animal, key)
    if record then
        record.revengeHuntLastOutcome = "reacquired"
        record.revengeHuntLastEndedHours = BearMod.Clock.worldAgeHours()
    end
    BearMod.RevengeHunt.debug(animal, "reacquired",
        "attacker=" .. tostring(key or player))
    BearMod.RevengeHunt.clearData(animal)
end

function BearMod.RevengeHunt.tryStartOrResume(animal, ai, now)
    if not animal or not ai or ai.state ~= "ROAM"
            or BearMod.RevengeHunt.config().enabled == false then return false end
    local data = animal:getModData()
    if data.BearModConvalescing == true then return false end
    if data.BearModRevengeHuntActive == true then
        local reason = BearMod.RevengeHunt.abortReason(animal)
        if reason then
            BearMod.RevengeHunt.cancel(animal, reason, "abandoned")
            return false
        end
        local record = BearMod.RevengeHunt.recordByKey(
            animal, data.BearModRevengeHuntAttackerKey)
        if not record then return false end
        if data.BearModRevengeHuntPhase == "LOCAL_SEARCH" then
            if tonumber(data.BearModRevengeHuntCurrentX)
                    and tonumber(data.BearModRevengeHuntCurrentY) then
                BearMod.RevengeHunt.startPoint(animal, "REVENGE_LOCAL",
                    tonumber(data.BearModRevengeHuntCurrentX),
                    tonumber(data.BearModRevengeHuntCurrentY),
                    tonumber(data.BearModRevengeHuntCurrentZ)
                        or animal:getZ(), now,
                    tonumber(BearMod.RevengeHunt.config()
                        .localPointTravelMs) or 120000)
                BearMod.RevengeHunt.debug(animal, "resume_local",
                    "index=" .. tostring(
                        data.BearModRevengeHuntLocalIndex or 0))
                return true
            end
            return BearMod.RevengeHunt.startLocalPoint(animal, now)
        end
        return BearMod.RevengeHunt.startReturn(animal, record, now, true)
    end
    if data.BearModRevengeHuntReady ~= true then return false end
    local record = BearMod.RevengeHunt.bestRecord(animal)
    if not record then
        data.BearModRevengeHuntReady = nil
        return false
    end
    local cfg = BearMod.RevengeHunt.config()
    local eventToken = tonumber(record.lastEncounterWorldHours) or -1
    if tonumber(record.revengeHuntDecisionEncounterHours) == eventToken then
        data.BearModRevengeHuntReady = nil
        return false
    end
    local health, maximum = BearMod.Health.ensure(animal)
    local dx = tonumber(record.lastX) - animal:getX()
    local dy = tonumber(record.lastY) - animal:getY()
    local distance = math.sqrt(dx * dx + dy * dy)
    local invalidReason = health / math.max(1, maximum)
            < (tonumber(cfg.minHealthFraction) or 0.35)
            and "health_too_low"
        or ensureBearNeeds(animal) > (tonumber(cfg.maxHunger) or 80)
            and "desperate_hunger"
        or distance < (tonumber(cfg.minReturnDistance) or 18)
            and "already_near_site"
        or distance > (tonumber(cfg.maxReturnDistance) or 180)
            and "site_too_far"
    record.revengeHuntDecisionEncounterHours = eventToken
    if invalidReason then
        record.revengeHuntDecision = "ineligible"
        data.BearModRevengeHuntReady = nil
        BearMod.RevengeHunt.debug(animal, "ineligible",
            "reason=" .. invalidReason .. " distance=" .. tostring(distance))
        return false
    end
    local traits = ai.personality or BearMod.Personality.ensure(animal) or {}
    local chance = math.max(0, math.min(0.95,
        (tonumber(cfg.baseChance) or 0.05)
        + (tonumber(traits.aggression) or 0.5)
            * (tonumber(cfg.aggressionChance) or 0.30)
        + (tonumber(traits.tenacity) or 0.5)
            * (tonumber(cfg.tenacityChance) or 0.28)
        + (tonumber(traits.boldness) or 0.5)
            * (tonumber(cfg.boldnessChance) or 0.12)
        + (tonumber(record.memoryStrength) or 0)
            * (tonumber(cfg.memoryChance) or 0.25)))
    local roll = ZombRand(10000) / 10000
    if data.BearModRevengeTest == true then chance, roll = 1, 0 end
    record.revengeHuntDecision = roll <= chance and "accepted" or "declined"
    record.revengeHuntDecisionChance = chance
    record.revengeHuntDecisionRoll = roll
    BearMod.RevengeHunt.debug(animal, "decision", string.format(
        "attacker=%s chance=%.3f roll=%.3f result=%s distance=%.2f",
        tostring(record.attackerKey), chance, roll,
        record.revengeHuntDecision, distance))
    if roll > chance then
        data.BearModRevengeHuntReady = nil
        return false
    end
    return BearMod.RevengeHunt.startReturn(animal, record, now, false)
end

function BearMod.updateAnimalFear(now)
    if now < BearMod.AnimalFearNextAt then return end
    BearMod.AnimalFearNextAt = now + ANIMAL_FEAR_SCAN_MS

    local bears = {}
    for _, bear in pairs(BearMod.Bears) do
        if bear and bear:getSquare() and not bear:isDead() then
            bears[#bears + 1] = bear
        end
    end
    if #bears == 0 then
        BearMod.AnimalFearSource = {}
        BearMod.AnimalFearRetryAt = {}
        return
    end

    local cell = getCell and getCell()
    local animals = cell and cell:getAnimals()
    if not animals then return end

    local seenAnimals = {}
    for index = 0, animals:size() - 1 do
        local animal = animals:get(index)
        local alive, animalType, animalId = false, "", nil
        local valid = pcall(function()
            alive = animal:getSquare() ~= nil and not animal:isDead()
                and animal:getHealth() > 0
            animalType = string.lower(animal:getAnimalType() or "")
            animalId = animal:getAnimalID()
        end)
        local isBear = valid and (BearMod.Bears[animalId] == animal
            or animalType == "bearmale" or animalType == "bearfemale"
            or animalType == "bearcub")

        local usesVanillaFear = valid
            and BearMod.VanillaFearAnimalTypes[animalType] == true

        if valid and alive and not isBear and usesVanillaFear then
            seenAnimals[animal] = true
            local nearestBear, nearestDistSq
            for bearIndex = 1, #bears do
                local bear = bears[bearIndex]
                if math.floor(bear:getZ()) == math.floor(animal:getZ()) then
                    local dx = animal:getX() - bear:getX()
                    local dy = animal:getY() - bear:getY()
                    local distSq = dx * dx + dy * dy
                    if distSq <= ANIMAL_FEAR_ENTER_DIST_SQ
                            and (not nearestDistSq or distSq < nearestDistSq) then
                        nearestBear, nearestDistSq = bear, distSq
                    end
                end
            end

            if nearestBear then
                local source = BearMod.AnimalFearSource[animal]
                local moving = false
                pcall(function() moving = animal:isAnimalMoving() end)
                local firstDetection = source == nil
                local retryReady = not moving
                    and now >= (BearMod.AnimalFearRetryAt[animal] or 0)
                if firstDetection or retryReady then
                    local fled = pcall(function()
                        animal:getBehavior():forceFleeFromChr(nearestBear)
                    end)
                    if fled then
                        BearMod.AnimalFearSource[animal] = nearestBear
                        BearMod.AnimalFearRetryAt[animal] = now + ANIMAL_FEAR_RETRY_MS
                        if DEBUG_AI_STATE then
                            print(string.format(
                                "BMFLEE animal=%s bear=%s dist=%.3f reason=%s",
                                tostring(animalId),
                                tostring(nearestBear:getAnimalID()),
                                math.sqrt(nearestDistSq),
                                firstDetection and "detected" or "stopped_retry"))
                        end
                    end
                else
                    -- Track the currently nearest threat without restarting a
                    -- valid native flee path that is already moving the animal.
                    BearMod.AnimalFearSource[animal] = nearestBear
                end
            else
                BearMod.AnimalFearSource[animal] = nil
                BearMod.AnimalFearRetryAt[animal] = nil
            end
        end
    end

    for animal in pairs(BearMod.AnimalFearSource) do
        if not seenAnimals[animal] then
            BearMod.AnimalFearSource[animal] = nil
            BearMod.AnimalFearRetryAt[animal] = nil
        end
    end
end

-- Eating reach is not visibility: transparent fences also block consumption.
-- Called only within the unchanged eating distance, so this is a short probe.
function BearMod.Bait.clearEatingReach(bear, food)
    local z = math.floor(bear:getZ())
    if z ~= math.floor(food.z or 0) then return false end
    local x0, y0 = bear:getX(), bear:getY()
    local dx, dy = food.x - x0, food.y - y0
    local distance = math.sqrt(dx * dx + dy * dy)
    if distance > FORAGE_ARRIVAL_DIST then return false end
    local cell = getCell()
    local steps = math.max(1, math.ceil(distance / 0.25))
    local previousX, previousY = x0, y0
    for i = 1, steps do
        local x, y = x0 + dx * i / steps, y0 + dy * i / steps
        local square = cell and cell:getGridSquare(math.floor(x), math.floor(y), z)
        if not square or square:isWaterSquare() then return false end
        local barrier = BearMod.Obstacles.classifyBetween(previousX, previousY, x, y, z)
        if barrier.blocksMovement then return false end
        previousX, previousY = x, y
    end
    return true
end

-- Read-only FORAGE diagnostics. Compare the previous request with the next
-- update's starting coordinate, not only the immediate Lua setter result.
function BearMod.Bait.logForageProgress(bear, ai, food, now, beforeX, beforeY,
        moved, actuallyMoved, striking)
    if not DEBUG_AI_STATE then return end
    local realNow = getTimestampMs()
    local key = BearMod.Bait.targetKey(food)
    local probe = ai.forageDiagnostic
    if not probe or probe.key ~= key then
        probe = { key = key, startX = beforeX, startY = beforeY,
            nextAt = realNow + 2000, samples = 0, rollbacks = 0 }
        ai.forageDiagnostic = probe
    end
    local retained, correction = -1, -1
    if probe.beforeX and probe.frame == tick - 1 then
        retained = math.sqrt((beforeX - probe.beforeX)^2 + (beforeY - probe.beforeY)^2)
        correction = math.sqrt((beforeX - probe.afterX)^2 + (beforeY - probe.afterY)^2)
        if (probe.immediate or 0) >= 0.01 and retained < 0.0025 then
            probe.rollbacks = probe.rollbacks + 1
        end
    end
    local afterX, afterY = bear:getX(), bear:getY()
    local immediate = math.sqrt((afterX - beforeX)^2 + (afterY - beforeY)^2)
    probe.samples = probe.samples + 1
    if realNow >= probe.nextAt then
        local owner = BearMod.PathJobs.jobs[bear:getAnimalID()]
        local job = owner and owner.forage
        local decision = actuallyMoved and "reset_immediate_move"
            or ai.foragePlanning and "reset_planning"
            or striking and "reset_strike" or "count_blocked"
        print(string.format(
            "BMFORAGEDIAG id=%s food=%s building=%s bearBuilding=%s goal=%.3f,%.3f,%.0f pos=%.5f,%.5f distance=%.3f immediate=%.5f retained=%.5f correction=%.5f net=%.5f samples=%d rollbacks=%d moved=%s decision=%s blockedMs=%.0f planning=%s job=%s failure=%s jobAgeMs=%.0f path=%s index=%s",
            tostring(bear:getAnimalID()), key,
            BearMod.Navigation.debugBuildingId(BearMod.Bait.targetBuilding(food)),
            BearMod.Navigation.debugBuildingId(BearMod.Bait.bearBuilding(bear)),
            food.x, food.y, food.z or 0,
            beforeX, beforeY, math.sqrt((food.x-beforeX)^2+(food.y-beforeY)^2),
            immediate, retained, correction,
            math.sqrt((beforeX-probe.startX)^2+(beforeY-probe.startY)^2),
            probe.samples, probe.rollbacks, tostring(moved), decision,
            ai.forageBlockedSince and now-ai.forageBlockedSince or -1,
            tostring(ai.foragePlanning), tostring(job and job.status or "none"),
            tostring(ai.foragePlanFailure or (job and job.reason) or "none"),
            job and realNow-(job.createdAt or realNow) or -1,
            tostring(ai.foragePath and #ai.foragePath or 0),
            tostring(ai.foragePathIndex)))
        probe.nextAt = realNow + 2000
        probe.startX, probe.startY = beforeX, beforeY
        probe.samples, probe.rollbacks = 0, 0
    end
    probe.frame, probe.beforeX, probe.beforeY = tick, beforeX, beforeY
    probe.afterX, probe.afterY, probe.immediate = afterX, afterY, immediate
end

local function updateAggression()
    if isClient() or not BearMod.isEnabled() then return end
    BearMod.refreshDebugFlags()
    tick = tick + 1
    BearMod.DamageActionTick = tick
    local now, realNow = BearMod.Clock.update(getTimestampMs())
    BearMod.Bait.updateFailureClusters(now)
    BearMod.updateManualMoveScale()
    BearMod.Ballistics.update(now)

    local fearOk, fearError = pcall(BearMod.updateAnimalFear, now)
    if not fearOk then
        print("BearMod animal fear error: " .. tostring(fearError))
    end

    -- IsoAnimal derives from IsoPlayer in Build 42, while IsoZombie.setTarget
    -- accepts IsoMovingObject and pathToCharacter accepts IsoGameCharacter.
    -- Rate-limited native targeting therefore works without a proxy actor.
    updateZombieBearTargets(now)

    -- The weapon-hit callback sets avoidDamage while the engine is still
    -- inside Hit(). Release it on the following tick. Lethal custom damage is
    -- committed to native health here so vanilla death/network handling runs.
    for id, guard in pairs(BearMod.DamageGuards) do
        local animal = guard.animal
        if animal then
            pcall(function()
                if guard.lethal then
                    setDeathAnim(animal)
                    local data = animal:getModData()
                    data.BearModHealth = 0
                    data.BearModDead = true
                    pcall(function() animal:Say("0") end)
                    BearMod.Attacks[id] = nil
                    BearMod.ChargeArmed[id] = false
                    BearMod.HitStaggers[id] = nil
                    BearMod.GunResponse.records[id] = nil
                    BearMod.HealthLabelAt[id] = nil
                    BearMod.HuntingPressure.addKill(animal)
                    BearMod.Bears[id] = nil
                    -- The corrected GLB now contains the real, root-stabilized
                    -- death clip. Commit native death after selecting it so the
                    -- animal becomes a genuine corpse instead of an inert live
                    -- actor that still offers the "kill animal" interaction.
                    animal:setAvoidDamage(false)
                    pcall(function() animal:setIsInvincible(false) end)
                    animal:setHealth(0)
                    -- IsoAnimal:killed is exposed to Lua with an IsoPlayer
                    -- parameter, not the broader IsoGameCharacter type. A
                    -- zombie therefore cannot be forwarded as the killer.
                    local playerKiller = nil
                    if guard.attacker and instanceof(guard.attacker, "IsoPlayer") then
                        playerKiller = guard.attacker
                    end
                    animal:killed(playerKiller)
                else
                    animal:setAvoidDamage(false)
                end
            end)
        end
        BearMod.DamageGuards[id] = nil
    end

    for id, bear in pairs(BearMod.Bears) do
        local ok, valid, onHook = pcall(function()
            return bear:getSquare() and bear:getHealth() > 0,
                bear:isOnHook()
        end)
        if ok and BearMod.Retirement.pauseAI(bear) then
            for _, job in ipairs(BearMod.PathJobs.queue or {}) do
                if job.bear == bear then job.status = "CANCELLED" end
            end
            BearMod.unregisterBear(bear, "retirement_probe_unloaded")
        elseif not ok or not valid or onHook then
            BearMod.unregisterBear(bear, not ok and "validation_error"
                or onHook and "on_hook" or not bear:getSquare() and "square_missing"
                or "health_nonpositive")
        else
            local health = ensureBearHealth(bear)
            BearMod.AttackerMemory.maintainIfDue(
                bear, BearMod.AI[id], BearMod.Clock.worldAgeHours())
            local labelEnabled = DEBUG_HEALTH
                and (not BearMod.HEALTH or BearMod.HEALTH.showDebugNumber ~= false)
            local labelInterval = (BearMod.HEALTH and BearMod.HEALTH.debugNumberIntervalMs) or 1200
            if labelEnabled and now >= (BearMod.HealthLabelAt[id] or 0) then
                -- IsoAnimal Say text is rendered above the model and remains
                -- correctly anchored at every camera direction and zoom.
                pcall(function() bear:Say(tostring(math.ceil(health))) end)
                BearMod.HealthLabelAt[id] = now + labelInterval
            end
            local obstacleStrike = BearMod.ObstacleStrikes[id]
            local state = BearMod.Attacks[id]
            local hitStagger = BearMod.HitStaggers[id]
            if hitStagger then
                if now < (hitStagger.untilAt or 0) then
                    -- AI state/target memory remains intact, but translation
                    -- and authored attacks are suspended for the reaction.
                    bear:stopAllMovementNow()
                    bear:getBehavior():setBlockMovement(true)
                else
                    BearMod.finishPlayerHitStagger(id, bear)
                end
            elseif BearMod.BallisticsTargets[id] then
                -- Preserve the custom firearm pipeline and authored hit
                -- reaction above, while preventing every AI movement path.
                -- Reassert the stable hold selector after each completed hit.
                bear:stopAllMovementNow()
                bear:getBehavior():setBlockMovement(true)
                pcall(function()
                    bear:setVariable("bPathfind", false)
                    bear:setVariable("animalRunning", false)
                    bear:setVariable("bearChase", false)
                    bear:setVariable("bearWalk", false)
                    bear:setVariable("bearHold", true)
                end)
            elseif BearMod.GunResponse.update(bear, now) then
                -- Lateral response owns movement briefly, after hit reaction.
                -- Normal CHARGE/RETREAT resumes without resetting its decision.
            elseif obstacleStrike then
                local strikeOK, strikeError = pcall(
                    BearMod.updateWalkObstacleStrike,
                    id, bear, obstacleStrike, now)
                if not strikeOK then
                    print("BearMod obstacle strike error: "
                        .. tostring(strikeError))
                    BearMod.ObstacleStrikes[id] = nil
                    BearMod.finishAttackAnim(bear, "walk")
                    bear:getBehavior():setBlockMovement(false)
                end
            elseif state then
                local ok, err = pcall(updateStrike, id, bear, state, now)
                if not ok then
                    print("BearMod strike error: " .. tostring(err))
                    BearMod.finishAttackAnim(bear, "hold")
                    local failedAI = BearMod.AI[id]
                    if failedAI then failedAI.holdVisual = true end
                    BearMod.Attacks[id] = nil
                end
            else
                local ai = BearMod.AI[id] or setAIState(id, "ROAM", nil)
                BearMod.Brain.syncLegacy(ai, bear, now)
                local sensedPlayer, sensedDistance
                local sensedZombie, sensedZombieDistance
                local threatStimulus
                local scannedThreats = false
                if ai.state == "RETREAT" then
                    -- RETREAT tracks only the attacker that caused the
                    -- withdrawal. Ordinary arbitration resumes after cover.
                    scannedThreats = true
                    ai.cachedThreatStimulus = nil
                elseif now >= (ai.nextThreatScanAt or 0) then
                    scannedThreats = true
                    sensedPlayer, sensedDistance = nearestVisiblePlayer(bear)
                    sensedZombie, sensedZombieDistance = nearestVisibleZombie(
                        bear, BEAR_ZOMBIE_AGGRO_DIST)
                    -- A committed combat action owns one target until that
                    -- target dies or becomes invalid.  Letting the periodic
                    -- nearest-threat scan rewrite goal.target while ai.target
                    -- stayed unchanged produced two competing target records:
                    -- locomotion/attacks followed ai.target while the common
                    -- goal layer repeatedly selected another nearby zombie.
                    -- That was most visible as left/right facing oscillation in
                    -- crowded fights.  Keep scanning so a dead target can be
                    -- replaced on this tick, but do not arbitrate a live combat
                    -- target out from under STRIKE/RECOVERY or pursuit phases.
                    local combatTargetLocked = BearMod.Brain.isCombat(ai)
                        and ai.target and not ai.target:isDead()
                        and ai.target:getSquare() ~= nil
                    if not combatTargetLocked then
                        local currentThreat, currentThreatDistance,
                            currentThreatKind
                        if ai.state == "ALERT" and ai.target
                                and not ai.target:isDead()
                                and ai.target:getSquare() then
                            local currentDx = ai.target:getX() - bear:getX()
                            local currentDy = ai.target:getY() - bear:getY()
                            local currentDistance = math.sqrt(
                                currentDx * currentDx + currentDy * currentDy)
                            local currentType = BearMod.Sensing.targetType(ai.target)
                            local currentVisible = currentType == "player"
                                and playerInsideBearView(
                                    bear, ai.target, currentDistance)
                                or currentType == "zombie"
                                    and BearMod.Sensing.canDetect(
                                        bear, ai.target, currentType,
                                        currentDistance,
                                        BearMod.Sensing.targetDistance(
                                            bear, ai.target, currentType))
                            if currentVisible then
                                currentThreat = ai.target
                                currentThreatDistance = currentDistance
                                currentThreatKind = string.upper(currentType)
                            end
                        end
                        local playerStrength = 0
                        if sensedPlayer and sensedDistance then
                            playerStrength = BearMod.Sensing.playerEscapeModifier(
                                bear, ai, sensedPlayer, sensedDistance, now)
                            playerStrength = playerStrength
                                + BearMod.AttackerMemory.goalBonus(
                                    bear, sensedPlayer)
                        end
                        local currentStrength = 0
                        if currentThreat and currentThreatKind == "PLAYER"
                                and currentThreat ~= sensedPlayer then
                            currentStrength = BearMod.Sensing.playerEscapeModifier(
                                bear, ai, currentThreat,
                                currentThreatDistance, now)
                            currentStrength = currentStrength
                                + BearMod.AttackerMemory.goalBonus(
                                    bear, currentThreat)
                        end
                        threatStimulus = BearMod.Goals.visibleThreat(ai,
                            sensedPlayer, sensedDistance,
                            sensedZombie, sensedZombieDistance, now,
                            currentThreat, currentThreatDistance,
                            currentThreatKind, playerStrength,
                            currentStrength)
                        applyHealthGoalCondition(bear, threatStimulus)
                        -- A hunt, forage or investigation is already a scored
                        -- goal. Compare a newly seen threat with that committed
                        -- stimulus so ordinary distant sightings respect the
                        -- lock/margin while a direct 4.5-tile threat can still
                        -- interrupt immediately.
                        if threatStimulus and ai.state ~= "ROAM"
                                and ai.state ~= "ALERT"
                                and ai.goal and ai.goal.stimulus then
                            local interrupt = BearMod.Goals.choose(ai, {
                                threatStimulus, ai.goal.stimulus,
                            }, now)
                            if interrupt ~= threatStimulus then
                                threatStimulus = nil
                                sensedPlayer, sensedDistance = nil, nil
                                sensedZombie, sensedZombieDistance = nil, nil
                            end
                        end
                        if threatStimulus then
                            local selectedSource = threatStimulus.source
                            if threatStimulus.kind == "PLAYER" then
                                sensedPlayer = selectedSource
                                sensedDistance = threatStimulus.distance
                                sensedZombie, sensedZombieDistance = nil, nil
                            else
                                sensedZombie = selectedSource
                                sensedZombieDistance = threatStimulus.distance
                                sensedPlayer, sensedDistance = nil, nil
                            end
                            local previousGoalTarget = ai.target
                                or (ai.goal and ai.goal.target)
                            if previousGoalTarget ~= selectedSource
                                    and BearMod.isDebug("AI_STATE") then
                                local selectedMemory = threatStimulus.kind == "PLAYER"
                                    and BearMod.AttackerMemory.active(
                                        bear, selectedSource) or nil
                                print(string.format(
                                    "BMGOAL id=%s phase=threat_selected kind=%s score=%.2f dist=%.3f previous=%s emotion=%s memory=%.3f",
                                    tostring(id), tostring(threatStimulus.kind),
                                    tonumber(threatStimulus.score) or 0,
                                    tonumber(threatStimulus.distance) or -1,
                                    debugTargetName(previousGoalTarget),
                                    tostring(selectedMemory
                                        and selectedMemory.emotion or "none"),
                                    tonumber(selectedMemory
                                        and selectedMemory.memoryStrength) or 0))
                            end
                            -- ALERT is interruptible target selection, not a
                            -- committed attack.  Move the selected source into
                            -- the authoritative legacy target without replaying
                            -- rise/hind/lower from the beginning.  setAIState
                            -- preserves alertPhase/phaseUntil when enterAlert is
                            -- not called, while also clearing stale sight-loss
                            -- memory belonging to the previous target.
                            -- ROAM compares this visible threat with prey,
                            -- crops and sound below before committing. ALERT
                            -- already owns a target, so its scored retarget is
                            -- committed immediately.
                            local deferFirstPlayer = threatStimulus.kind == "PLAYER"
                                and ai.state ~= "ALERT"
                                and not BearMod.Brain.isCombat(ai)
                                and ai.searchResumeGoal ~= "COMBAT"
                                and now >= (ai.alertLockUntil or 0)
                                and now >= (ai.combatUntil or 0)
                            if ai.state ~= "ROAM" and not deferFirstPlayer then
                                BearMod.Goals.commit(ai, threatStimulus, now,
                                    "COMBAT")
                            end
                            if ai.state == "ALERT"
                                    and ai.target ~= selectedSource then
                                ai = setAIState(id, "ALERT", selectedSource,
                                    "higher_score_threat")
                                BearMod.rememberVisibleTarget(ai, selectedSource, now)
                            end
                        end
                    end
                    if threatStimulus then
                        threatStimulus.expiresAt = now
                            + BearMod.Sensing.THREAT_SCAN_MS
                        ai.cachedThreatStimulus = threatStimulus
                    else
                        ai.cachedThreatStimulus = nil
                    end
                    ai.nextThreatScanAt = now + BearMod.Sensing.THREAT_SCAN_MS
                end
                if not scannedThreats then
                    local cachedThreat = ai.cachedThreatStimulus
                    local cachedSource = cachedThreat and cachedThreat.source
                    if cachedThreat and now < (cachedThreat.expiresAt or 0)
                            and cachedSource and not cachedSource:isDead()
                            and cachedSource:getSquare() then
                        -- Cached observations must pass the same arbitration as
                        -- a fresh scan. Without this check, ROAM could commit a
                        -- higher-scoring crop and the cached lower-scoring
                        -- player/zombie would interrupt FORAGE on the next tick.
                        local acceptedThreat = cachedThreat
                        if ai.state ~= "ROAM" and ai.state ~= "ALERT"
                                and ai.goal and ai.goal.stimulus then
                            local interrupt = BearMod.Goals.choose(ai, {
                                cachedThreat, ai.goal.stimulus,
                            }, now)
                            if interrupt ~= cachedThreat then
                                acceptedThreat = nil
                            end
                        end
                        threatStimulus = acceptedThreat
                        if acceptedThreat and cachedThreat.kind == "PLAYER" then
                            sensedPlayer = cachedSource
                            sensedDistance = cachedThreat.distance
                        elseif acceptedThreat then
                            sensedZombie = cachedSource
                            sensedZombieDistance = cachedThreat.distance
                        end
                    else
                        ai.cachedThreatStimulus = nil
                    end
                end
                if BearMod.shouldIgnorePlayers() and ai.target
                        and instanceof(ai.target, "IsoPlayer")
                        and not instanceof(ai.target, "IsoAnimal") then
                    ai = setAIState(id, "ROAM", nil, "player_target_test_disabled")
                    BearMod.ChargeArmed[id] = false
                    ai.lastSeenX, ai.lastSeenY, ai.lastSeenZ = nil, nil, nil
                    ai.preferPlayerUntil = nil
                end
                -- [KentuckyExpress] A target that turned invisible mid-chase is
                -- dropped outright instead of being searched at its last seen
                -- position.
                if ai.target and BearMod.isPlayerHidden(ai.target) then
                    systemPrint("BMSTATE id=" .. tostring(id)
                        .. " phase=target_dropped reason=player_invisible state="
                        .. tostring(ai.state))
                    ai = setAIState(id, "ROAM", nil, "player_target_invisible")
                    BearMod.ChargeArmed[id] = false
                    ai.lastSeenX, ai.lastSeenY, ai.lastSeenZ = nil, nil, nil
                    ai.preferPlayerUntil = nil
                    ai.gunRetaliationTarget = nil
                end
                local heardSound
                if ai.state ~= "FLEE" and ai.state ~= "RETREAT"
                        and now >= (ai.nextHearingAt or 0) then
                    heardSound = nearestHeardSound(bear, ai)
                    ai.nextHearingAt = now + HEARING_SCAN_MS
                end
                local target = ai.target
                local targetDied = target and target:isDead()
                local distance
                if target and not targetDied then
                    local dx, dy = bear:getX() - target:getX(), bear:getY() - target:getY()
                    distance = math.sqrt(dx * dx + dy * dy)
                end
                if DEBUG_AI_STATE
                        and (tonumber(BearMod.Clock.realNow) or getTimestampMs()) >=
                        (BearMod.AIDebugNextAt[id] or 0) then
                    print(string.format("BMSTATE id=%s current=%s target=%s dist=%.3f pos=%.3f,%.3f",
                        tostring(id), tostring(ai.state or "none"), debugTargetName(target),
                        tonumber(distance) or -1, bear:getX(), bear:getY()))
                    BearMod.AIDebugNextAt[id] =
                        (tonumber(BearMod.Clock.realNow) or getTimestampMs())
                        + 1000
                end

                local ok, err = pcall(function()
                    bear:setAttackedBy(nil)
                    bear:setDebugStress(0)

                    -- Collision temporarily owns translation but never
                    -- replaces the bear's behavioural goal or target.
                    if updateCollisionOverlay(bear, ai, now) then return end

                    -- Tactical withdrawal owns locomotion and target
                    -- arbitration until the bear reaches cover or determines
                    -- that its route is blocked. Do this before ordinary
                    -- sensing/noise handling so a sound or distant sighting
                    -- cannot immediately cancel a committed retreat.
                    if ai.state == "RETREAT" then
                        BearMod.Retreat.update(bear, ai, now)
                        return
                    end

                    -- Players, zombies and prey share one visual gate. Once any
                    -- target is occluded, pursuit may use only its last genuinely
                    -- observed coordinates rather than its hidden live position.
                    local targetIsPlayer = target and instanceof(target, "IsoPlayer")
                        and not instanceof(target, "IsoAnimal")
                    local targetType = BearMod.Sensing.targetType(target)
                    local targetVisible = false
                    if target and not targetDied and distance then
                        targetVisible = targetIsPlayer
                            and playerInsideBearView(bear, target, distance)
                            or BearMod.Sensing.canDetect(
                                bear, target, targetType, distance,
                                BearMod.Sensing.targetDistance(
                                    bear, target, targetType))
                        if targetVisible then
                            BearMod.rememberVisibleTarget(ai, target, now)
                            if ai.visualLostAt and DEBUG_AI_STATE
                                    and now >= (BearMod.SightDebugNextAt[id] or 0) then
                                print(string.format(
                                    "BMSIGHT id=%s phase=reacquired type=%s elapsed=%d state=%s",
                                    tostring(id), tostring(targetType),
                                    now - ai.visualLostAt, tostring(ai.state)))
                                BearMod.SightDebugNextAt[id] = now + 500
                            end
                            ai.visualLostAt = nil
                            ai.visualLostTarget = nil
                            ai.visualLostType = nil
                            ai.visualLostLogged = nil
                            if ai.obstacleResumeUntil and DEBUG_AI_STATE then
                                print(string.format(
                                    "BMWALKCOLL id=%s phase=resume_reacquired elapsed=%d",
                                    tostring(id), now - (ai.obstacleResumeStartedAt or now)))
                            end
                            ai.obstacleResumeStartedAt = nil
                            ai.obstacleResumeUntil = nil
                            ai.obstacleResumeX, ai.obstacleResumeY,
                                ai.obstacleResumeZ = nil, nil, nil
                            ai.obstacleResumeLogged = nil
                        end
                    end

                    BearMod.Noise.updatePendingWeaponFlee(bear, ai, now,
                        targetVisible and distance or nil)
                    ai = BearMod.AI[id]
                    BearMod.Noise.updatePendingFleeRoute(bear, ai, now,
                        targetVisible and distance or nil)
                    ai = BearMod.AI[id]
                    if heardSound and ai.state ~= "FLEE" then
                        BearMod.Noise.tryStartFlee(bear, ai, heardSound, now,
                            targetVisible and distance or nil)
                        ai = BearMod.AI[id]
                    end
                    if ai.state == "FLEE" then
                        if threatStimulus and threatStimulus.directThreat
                                and (ai.fleeEncounterAvoid ~= true
                                    or threatStimulus.distance <= (tonumber(
                                        (BearMod.FIRST_ENCOUNTER or {})
                                            ["avoidEmergencyDistance"]) or 2.2)) then
                            local threat = threatStimulus.source
                            selectPostAttackState(id, threat,
                                threatStimulus.distance)
                            BearMod.Goals.commit(BearMod.AI[id],
                                threatStimulus, now, "COMBAT")
                            return
                        end
                        if threatStimulus and threatStimulus.source then
                            -- Do not interrupt a valid escape for a distant
                            -- sighting, but retain the freshest visual contact
                            -- so FLEE completion can force an immediate rescan.
                            ai.fleeObservedThreat = threatStimulus.source
                            ai.fleeObservedThreatAt = now
                            ai.fleeObservedThreatKind = threatStimulus.kind
                            ai.fleeObservedThreatDistance =
                                threatStimulus.distance
                            ai.fleeObservedThreatX =
                                threatStimulus.source:getX()
                            ai.fleeObservedThreatY =
                                threatStimulus.source:getY()
                            local fleeContext = ai.fleeRouteContext
                            if fleeContext and fleeContext.sound then
                                -- Refresh the escape vector only from genuine
                                -- visual contact.  Once LOS is lost these
                                -- coordinates remain frozen, so this does not
                                -- become hidden live-position tracking.
                                fleeContext.sound.x = ai.fleeObservedThreatX
                                fleeContext.sound.y = ai.fleeObservedThreatY
                            end
                        end
                        BearMod.Noise.updateFlee(bear, ai, now)
                        return
                    end

                    if ai.state == "ENCOUNTER" then
                        BearMod.Encounter.update(
                            bear, ai, target, distance, targetVisible, now)
                        return
                    end

                    -- A player outside the direct-threat radius may escape by
                    -- retreating carefully and leaving worthwhile food.  A
                    -- back-turned sprint raises the player's score instead,
                    -- so throwing food while fleeing recklessly does not
                    -- guarantee safety.
                    if targetIsPlayer and targetVisible and distance
                            and distance > BearMod.Goals.DIRECT_THREAT_RADIUS then
                        local baitGoal, chaseCommitted =
                            BearMod.Bait.pursuitDecision(
                            bear, ai, target, distance, now)
                        if chaseCommitted
                                and not BearMod.Brain.isCombat(ai, "CHARGE") then
                            ai = setAIState(id, "CHARGE", target,
                                "escaping_player_charge")
                            ai.escapeChaseUntil = math.max(
                                ai.escapeChaseUntil or 0,
                                now + BearMod.Bait.ESCAPE_CHASE_MS)
                            ai.committedChargeUntil = math.max(
                                ai.committedChargeUntil or 0,
                                ai.escapeChaseUntil)
                            ai.combatUntil = now + COMBAT_MEMORY_MS
                            BearMod.ChargeArmed[id] = true
                        elseif chaseCommitted then
                            ai.committedChargeUntil = math.max(
                                ai.committedChargeUntil or 0,
                                ai.escapeChaseUntil or 0)
                            BearMod.ChargeArmed[id] = true
                        end
                        if baitGoal and not chaseCommitted then
                            BearMod.ChargeArmed[id] = false
                            BearMod.Pathing.clearPursuit(ai)
                            BearMod.finishSpecialAnim(bear, "walk")
                            bear:getBehavior():setBlockMovement(false)
                            bear:setVariable("animalRunning", false)
                            bear:setVariable("bearChase", false)
                            bear:setVariable("bearWalk", true)
                            ai = setAIState(id, "FORAGE", nil,
                                "bait_over_escaping_player")
                            ai.foodTarget = baitGoal.source
                            ai.nextPursuitBaitScanAt = now
                                + BearMod.Bait.PURSUIT_SCAN_MS
                            BearMod.Goals.commit(ai, baitGoal, now,
                                "FORAGE", BearMod.Bait.PURSUIT_LOCK_MS)
                            return
                        end
                    end

                    local obstacleResume = target and not targetDied
                        and not targetVisible
                        and BearMod.Sensing.activePursuit(ai)
                        and ai.obstacleResumeX and ai.obstacleResumeY
                        and math.floor(ai.obstacleResumeZ or -99)
                            == math.floor(bear:getZ())
                        and now < (ai.obstacleResumeUntil or 0)
                    if obstacleResume then
                        -- Use only the pre-strike last-seen point. The hidden
                        -- animal's live position is deliberately not consulted.
                        BearMod.Pathing.clearPursuit(ai)
                        local resumeDx = ai.obstacleResumeX - bear:getX()
                        local resumeDy = ai.obstacleResumeY - bear:getY()
                        local resumeDistance = math.sqrt(
                            resumeDx * resumeDx + resumeDy * resumeDy)
                        if not ai.obstacleResumeLogged and DEBUG_AI_STATE then
                            print(string.format(
                                "BMWALKCOLL id=%s phase=resume_last_seen dist=%.3f",
                                tostring(id), resumeDistance))
                            ai.obstacleResumeLogged = true
                        end
                        local moved = false
                        if resumeDistance > SEARCH_ARRIVAL_DIST
                                + MANUAL_MOVE_EPSILON then
                            moved = glideDirection(bear,
                                resumeDx / resumeDistance,
                                resumeDy / resumeDistance,
                                math.min(BearMod.scaledMoveStep(WALK_STEP),
                                    resumeDistance - SEARCH_ARRIVAL_DIST), false)
                            if BearMod.ObstacleStrikes[id] then return end
                        end
                        if not moved then
                            bear:getBehavior():setBlockMovement(true)
                            bear:stopAllMovementNow()
                            bear:setVariable("animalRunning", false)
                            bear:setVariable("bearChase", false)
                            bear:setVariable("bearWalk", true)
                        end
                        return
                    end

                    if ai.obstacleResumeUntil
                            and now >= ai.obstacleResumeUntil then
                        local resumeStartedAt = ai.obstacleResumeStartedAt
                        if DEBUG_AI_STATE then
                            print(string.format(
                                "BMWALKCOLL id=%s phase=resume_expired",
                                tostring(id)))
                        end
                        ai.obstacleResumeStartedAt = nil
                        ai.obstacleResumeUntil = nil
                        ai.obstacleResumeX, ai.obstacleResumeY,
                            ai.obstacleResumeZ = nil, nil, nil
                        ai.obstacleResumeLogged = nil
                        -- The obstacle-specific continuation already exceeded
                        -- the ordinary loss grace. Backdate the shared timer so
                        -- it can transition once now instead of adding another
                        -- 600 ms delay and a second direction handoff.
                        if resumeStartedAt and not ai.visualLostAt then
                            ai.visualLostAt = resumeStartedAt
                            ai.visualLostTarget = target
                            ai.visualLostType = targetType
                        end
                    end

                    -- Reaching the last observed point ends a blind charge.
                    -- Only an actual breakable barrier ahead warrants the old
                    -- continuation; an empty lane must not cause a ping-pong rush.
                    if targetIsPlayer and not targetDied and not targetVisible
                            and BearMod.Brain.isCombat(ai, "CHARGE")
                            and ai.lastSeenX and ai.lastSeenY then
                        local arrivalDx = ai.lastSeenX - bear:getX()
                        local arrivalDy = ai.lastSeenY - bear:getY()
                        if arrivalDx * arrivalDx + arrivalDy * arrivalDy
                                <= (SEARCH_ARRIVAL_DIST + MANUAL_MOVE_EPSILON)
                                    * (SEARCH_ARRIVAL_DIST + MANUAL_MOVE_EPSILON) then
                            local ahead = BearMod.Obstacles.committedBarrierAhead(bear, ai)
                            if not (ahead and ahead.object and ahead.breakable
                                    and now < (ai.committedChargeUntil or 0)) then
                                ai.committedChargeUntil = 0
                                ai.visualLostTarget = target
                                ai.visualLostType = targetType
                                ai.visualLostAt = now - BearMod.Sensing.LOSS_GRACE_MS
                                BearMod.ChargeArmed[id] = false
                                if DEBUG_AI_STATE then
                                    print(string.format(
                                        "BMSIGHT id=%s phase=last_seen_arrived action=search dist=%.3f",
                                        tostring(id), math.sqrt(arrivalDx * arrivalDx
                                            + arrivalDy * arrivalDy)))
                                end
                            end
                        end
                    end

                    local visualLossEligible = target and not targetDied
                            and not targetVisible
                            and BearMod.Sensing.activePursuit(ai)
                            and ai.lastSeenX
                            and (ai.pursuitRoute or not targetIsPlayer
                                or now >= (ai.committedChargeUntil or 0))
                    if visualLossEligible then
                        if ai.visualLostTarget ~= target then
                            ai.visualLostAt = now
                            ai.visualLostTarget = target
                            ai.visualLostType = targetType
                            ai.visualLostLogged = false
                        end
                        local lostElapsed = now - (ai.visualLostAt or now)
                        if lostElapsed < BearMod.Sensing.LOSS_GRACE_MS then
                            -- All target types share this short persistence
                            -- window. Preserve the current route and locomotion
                            -- mode while moving only toward the last genuinely
                            -- seen point; never consult the hidden live coordinate.
                            local lostDx = ai.lastSeenX - bear:getX()
                            local lostDy = ai.lastSeenY - bear:getY()
                            local lostDistance = math.sqrt(
                                lostDx * lostDx + lostDy * lostDy)
                            if not ai.visualLostLogged then
                                if DEBUG_AI_STATE
                                        and now >= (BearMod.SightDebugNextAt[id] or 0) then
                                    print(string.format(
                                        "BMSIGHT id=%s phase=loss_grace type=%s duration=%d state=%s dist=%.3f",
                                        tostring(id), tostring(targetType),
                                        BearMod.Sensing.LOSS_GRACE_MS,
                                        tostring(ai.state), lostDistance))
                                    BearMod.SightDebugNextAt[id] = now + 500
                                end
                                ai.visualLostLogged = true
                            end
                            local keepRunning = BearMod.Brain.isCombat(ai, "CHARGE")
                            local lossStep = keepRunning
                                and RUN_STEP * chargeSpeedFactor(ai, now)
                                or WALK_STEP
                            local moved = false
                            if ai.pursuitPath then
                                moved = BearMod.Pathing.followPursuit(
                                    bear, ai, keepRunning, lossStep)
                            end
                            if not moved and lostDistance > SEARCH_ARRIVAL_DIST
                                    + MANUAL_MOVE_EPSILON then
                                moved = glideDirection(bear,
                                    lostDx / lostDistance,
                                    lostDy / lostDistance,
                                    math.min(BearMod.scaledMoveStep(lossStep),
                                        lostDistance - SEARCH_ARRIVAL_DIST),
                                    keepRunning)
                                if BearMod.ObstacleStrikes[id] then return end
                            end
                            if not moved then
                                bear:getBehavior():setBlockMovement(true)
                                bear:stopAllMovementNow()
                                bear:setVariable("animalRunning", false)
                                bear:setVariable("bearChase", false)
                                bear:setVariable("bearWalk", not keepRunning)
                            end
                            return
                        end

                        if DEBUG_AI_STATE then
                            print(string.format(
                                "BMSIGHT id=%s phase=loss_confirmed type=%s elapsed=%d state=%s",
                                tostring(id), tostring(targetType),
                                lostElapsed, tostring(ai.state)))
                        end
                        BearMod.Pathing.clearPursuit(ai)
                        local resumeCombat = BearMod.Brain.isCombat(ai)
                        local searchMs = BearMod.Sensing.MemoryMs[targetType]
                            or LAST_SEEN_SEARCH_MS
                        if targetIsPlayer then
                            searchMs = BearMod.AttackerMemory.searchDuration(
                                bear, target, searchMs)
                            BearMod.AttackerMemory.logSearch(
                                bear, target, searchMs, "loss_confirmed")
                        end
                        ai = startPointSearch(id, "LAST_SEEN",
                            ai.lastSeenX, ai.lastSeenY, ai.lastSeenZ,
                            now, searchMs, target, targetType)
                        if resumeCombat then ai.searchResumeGoal = "COMBAT" end
                        -- Do not let a distant zombie steal the state on the
                        -- first frame after a player is briefly occluded by a
                        -- fence, tree or the bear's own collision recoil.
                        if targetIsPlayer then
                            ai.preferPlayerUntil = now
                                + BearMod.AttackerMemory.preferenceDuration(
                                    bear, target)
                        end
                        target = nil
                        distance = nil
                    end

                    -- A kill does not reset an already-engaged bear to the
                    -- first-contact roar. Hand a visible survivor directly to
                    -- the pursuit branch; otherwise retain combat awareness
                    -- briefly and investigate fresh sound before roaming.
                    if targetDied and ai.state ~= "HUNT" and not ai.huntAttack then
                        -- A killed target may be replaced during the same tick.
                        -- Never carry a collision-recoil visual or obstacle
                        -- cooldown from the old target into the new pursuit.
                        clearRetreatAnim(bear)
                        ai.blockedObject = nil
                        ai.blockedUntil = nil
                        ai.retreatDirX = nil
                        ai.retreatDirY = nil
                        local nextTarget = sensedPlayer or sensedZombie
                        local nextDistance = sensedPlayer and sensedDistance
                            or sensedZombieDistance
                        if nextTarget and nextDistance then
                            selectPostAttackState(id, nextTarget, nextDistance)
                            ai = BearMod.AI[id]
                            ai.combatUntil = now + COMBAT_MEMORY_MS
                            target = nextTarget
                            distance = nextDistance
                            targetDied = false
                            if sensedPlayer == nextTarget then
                                BearMod.rememberVisibleTarget(ai, nextTarget, now)
                            end
                        else
                            ai = BearMod.Brain.startSearch(
                                id, "COMBAT_AREA", now, "target_killed")
                            ai.confirmUntil = now + POST_KILL_CONFIRM_MS
                            ai.combatUntil = now + COMBAT_MEMORY_MS
                            ai.nextHearingAt = 0
                            target = nil
                            distance = nil
                            targetDied = false
                            bear:setVariable("bearChase", false)
                            bear:setVariable("bearWalk", false)
                            bear:setVariable("animalRunning", false)
                            bear:stopAllMovementNow()
                        end
                    end

                    local pursuitStatus, pursuitReason =
                        BearMod.Pathing.updatePursuit(bear, ai, target, now)
                    if pursuitStatus == "active" then
                        BearMod.ChargeArmed[id] = false
                        return
                    elseif pursuitStatus == "failed" then
                        print(string.format(
                            "BMPURSUIT id=%s phase=abort state=%s reason=%s target=%s",
                            tostring(id), tostring(ai.state), tostring(pursuitReason),
                            debugTargetName(target)))
                        BearMod.ChargeArmed[id] = false
                        if ai.state == "HUNT" and target
                                and instanceof(target, "IsoAnimal") then
                            ai.unreachablePreyId = target:getAnimalID()
                            ai.unreachablePreyX = target:getX()
                            ai.unreachablePreyY = target:getY()
                            ai.unreachablePreyZ = math.floor(target:getZ())
                            ai.unreachablePreyUntil = now
                                + BearMod.Pathing.PURSUIT_PREY_COOLDOWN_MS
                            ai.nextFoodScanAt = now + 1200
                            setAIState(id, "ROAM", nil, "prey_route_failed")
                        elseif ai.lastSeenX and ai.lastSeenY then
                            local resumeCombat = BearMod.Brain.isCombat(ai)
                            local failedTargetType = BearMod.Sensing.targetType(target)
                            local searchMs = BearMod.Sensing.MemoryMs[failedTargetType]
                                or LAST_SEEN_SEARCH_MS
                            if failedTargetType == "player" then
                                searchMs = BearMod.AttackerMemory.searchDuration(
                                    bear, target, searchMs)
                                BearMod.AttackerMemory.logSearch(
                                    bear, target, searchMs, "route_failed")
                            end
                            ai = startPointSearch(id, "LAST_SEEN",
                                ai.lastSeenX, ai.lastSeenY, ai.lastSeenZ,
                                now, searchMs, target, failedTargetType)
                            if resumeCombat then ai.searchResumeGoal = "COMBAT" end
                            if failedTargetType == "player" then
                                ai.preferPlayerUntil = now
                                    + BearMod.AttackerMemory.preferenceDuration(
                                        bear, target)
                            end
                        else
                            ai = BearMod.Brain.startSearch(id, "COMBAT_AREA",
                                now, "combat_route_failed")
                            ai.confirmUntil = now
                            ai.combatUntil = now + COMBAT_MEMORY_MS
                        end
                        return
                    end

                    if ai.state == "ROAM" then
                        if now < (ai.settleUntil or 0) then
                            -- Preserve the proven four-paw Walk pose briefly
                            -- while the manual search node hands control back.
                            -- Clearing every selector on the same render update
                            -- is the imported Bear37 disappearance trigger.
                            bear:getBehavior():setBlockMovement(true)
                            bear:setVariable("animalRunning", false)
                            bear:setVariable("bearChase", false)
                            bear:setVariable("bearWalk", true)
                        else
                            if not sensedPlayer and not sensedZombie
                                    and BearMod.RevengeHunt.tryStartOrResume(
                                        bear, ai, now) then
                                return
                            end
                            local consideredSound = heardSound
                            if sensedPlayer
                                    and BearMod.Encounter.suppressed(
                                        ai, sensedPlayer, now, sensedDistance)
                                    and BearMod.Encounter.soundBelongsToPlayer(
                                        heardSound, sensedPlayer) then
                                consideredSound = nil
                            end
                            local roamGoal = chooseRoamGoal(
                                bear, ai, consideredSound, threatStimulus, now)
                            if roamGoal and ai.soundLookActive then
                                BearMod.Noise.stopQuietLook(bear, ai)
                            end
                            if roamGoal and BearMod.isDebug("AI_STATE") then
                                print(string.format(
                                    "BMGOAL id=%s phase=roam_selected kind=%s meaning=%s score=%.2f dist=%.3f need=%.2f failure=%.2f adaptation=%.2f",
                                    tostring(id), tostring(roamGoal.kind),
                                    tostring(roamGoal.meaning),
                                    tonumber(roamGoal.score) or 0,
                                    tonumber(roamGoal.distance) or -1,
                                    tonumber(roamGoal.needModifier) or 0,
                                    tonumber(roamGoal.failurePenalty) or 0,
                                    tonumber(roamGoal.adaptationPenalty) or 0))
                            end
                            if roamGoal and (roamGoal.kind == "PLAYER"
                                    or roamGoal.kind == "ZOMBIE") then
                                local threat = roamGoal.source
                                local threatDistance = roamGoal.distance
                                local firstContactHandled = false
                                if roamGoal.kind == "PLAYER"
                                        and not BearMod.CombatMemory.activeFor(
                                            ai, threat, now)
                                        and now >= (ai.alertLockUntil or 0)
                                        and now >= (ai.combatUntil or 0) then
                                    firstContactHandled = BearMod.Encounter.begin(
                                        bear, ai, threat, threatDistance, now)
                                end
                                if firstContactHandled then
                                    local encounterAI = BearMod.AI[id]
                                    if encounterAI.state == "ROAM" then
                                        BearMod.updateRoam(bear, encounterAI, now)
                                    else
                                        BearMod.rememberVisibleTarget(
                                            encounterAI, threat, now)
                                        BearMod.Goals.commit(encounterAI, roamGoal,
                                            now, encounterAI.state)
                                    end
                                elseif (roamGoal.kind == "PLAYER"
                                            and BearMod.CombatMemory.activeFor(
                                                ai, threat, now))
                                        or now < (ai.alertLockUntil or 0)
                                        or now < (ai.combatUntil or 0) then
                                    if roamGoal.kind == "PLAYER"
                                            and BearMod.CombatMemory.activeFor(
                                                ai, threat, now) then
                                        BearMod.CombatMemory.logResume(
                                            bear, ai, threat, now, "ROAM")
                                    end
                                    selectPostAttackState(
                                        id, threat, threatDistance)
                                    local engaged = BearMod.AI[id]
                                    engaged.combatUntil = now + COMBAT_MEMORY_MS
                                    if roamGoal.kind == "PLAYER" then
                                        BearMod.rememberVisibleTarget(
                                            engaged, threat, now)
                                    end
                                else
                                    enterAlert(id, bear, threat, now)
                                    if roamGoal.kind == "PLAYER" then
                                        BearMod.rememberVisibleTarget(
                                            BearMod.AI[id], threat, now)
                                    end
                                end
                                if not firstContactHandled then
                                    BearMod.Goals.commit(BearMod.AI[id], roamGoal,
                                        now, "COMBAT")
                                end
                            elseif roamGoal and roamGoal.kind == "SOUND" then
                                local soundMemory, soundPlayer =
                                    BearMod.AttackerMemory.fromSound(
                                        bear, heardSound)
                                if soundMemory and soundMemory.emotion == "FEAR"
                                        and soundPlayer then
                                    local fearDecision = BearMod.Encounter.decide(
                                        bear, ai, soundPlayer,
                                        tonumber(heardSound.distance) or 0, now)
                                    fearDecision.reaction = "AVOID"
                                    fearDecision.emotion = "FEAR"
                                    fearDecision.memoryStrength = tonumber(
                                        soundMemory.memoryStrength) or 0
                                    BearMod.Encounter.startAvoid(
                                        bear, ai, soundPlayer,
                                        tonumber(heardSound.distance) or 0,
                                        now, fearDecision)
                                    BearMod.AI[id].lastHeardKey = heardSound.key
                                    if BearMod.isDebug("AI_STATE") then
                                        print(string.format(
                                            "BMMEMORY phase=sound_recognized bear=%s emotion=FEAR strength=%.3f result=AVOID",
                                            tostring(id),
                                            tonumber(soundMemory.memoryStrength) or 0))
                                    end
                                else
                                local revengeSound = soundMemory
                                    and soundMemory.emotion == "REVENGE"
                                local combatAware = revengeSound
                                    or now < (ai.combatUntil or 0)
                                local soundSearchType = combatAware
                                    and "COMBAT_SOUND" or "SOUND"
                                local soundSearchMs = revengeSound
                                    and LAST_SEEN_SEARCH_MS
                                    or combatAware and math.max(1000,
                                        (ai.combatUntil or now) - now)
                                    or 5000
                                if soundMemory and soundPlayer then
                                    soundSearchMs = BearMod.AttackerMemory.searchDuration(
                                        bear, soundPlayer, soundSearchMs)
                                    BearMod.AttackerMemory.logSearch(
                                        bear, soundPlayer, soundSearchMs,
                                        "recognized_sound")
                                end
                                local combatUntil = ai.combatUntil
                                BearMod.Sensing.logHeardSound(
                                    bear, ai, heardSound, soundSearchType)
                                ai = startPointSearch(id, soundSearchType,
                                    heardSound.x, heardSound.y, heardSound.z,
                                    now, soundSearchMs, nil, nil,
                                    heardSound.memoryKey, heardSound.building, heardSound)
                                BearMod.Goals.commit(ai, roamGoal, now,
                                    "SEARCH", soundSearchMs)
                                if combatAware then
                                    ai.combatUntil = math.max(
                                        tonumber(combatUntil) or 0,
                                        now + soundSearchMs)
                                    ai.searchResumeGoal = "COMBAT"
                                end
                                ai.lastHeardKey = heardSound.key
                                end
                            elseif roamGoal and roamGoal.kind == "ANIMAL" then
                                ai = setAIState(id, "HUNT", roamGoal.source,
                                    "hungry_prey")
                                ai.huntPhase = "STALK"
                                BearMod.Goals.commit(ai, roamGoal, now,
                                    "HUNT", HUNT_LOCK_MS)
                                BearMod.rememberVisibleTarget(ai, roamGoal.source, now)
                            elseif roamGoal and roamGoal.kind == "FOOD" then
                                ai = setAIState(id, "FORAGE", nil,
                                    "hungry_" .. string.lower(
                                        tostring(roamGoal.meaning or "food")))
                                ai.foodTarget = roamGoal.source
                                BearMod.Goals.commit(ai, roamGoal, now,
                                    "FORAGE", HUNT_LOCK_MS)
                            else
                                BearMod.ChargeArmed[id] = false
                                if not BearMod.Noise.updateQuietLook(bear, ai, now) then
                                    BearMod.updateRoam(bear, ai, now)
                                end
                            end
                        end
                    elseif BearMod.Brain.isSearch(ai, "COMBAT_AREA") then
                        local nextTarget = sensedPlayer or sensedZombie
                        local nextDistance = sensedPlayer and sensedDistance
                            or sensedZombieDistance
                        if nextTarget and nextDistance then
                            -- Visible threats during combat never replay ALERT.
                            selectPostAttackState(id, nextTarget, nextDistance)
                            local combatAI = BearMod.AI[id]
                            combatAI.combatUntil = now + COMBAT_MEMORY_MS
                            if sensedPlayer == nextTarget then
                                BearMod.rememberVisibleTarget(combatAI, nextTarget, now)
                            end
                        elseif now < (ai.confirmUntil or 0) then
                            if not ai.holdVisual then
                                syncHoldAnim(bear, true)
                                ai.holdVisual = true
                            end
                            bear:stopAllMovementNow()
                            bear:setVariable("bearChase", false)
                            bear:setVariable("bearWalk", false)
                            bear:setVariable("animalRunning", false)
                        elseif heardSound and heardSound.key ~= ai.lastHeardKey then
                            local remaining = math.max(1000,
                                (ai.combatUntil or now) - now)
                            local combatUntil = ai.combatUntil
                            local soundStimulus = soundGoalCandidate(
                                bear, heardSound, now)
                            BearMod.Sensing.logHeardSound(
                                bear, ai, heardSound, "COMBAT_SOUND")
                            ai = startPointSearch(id, "COMBAT_SOUND",
                                heardSound.x, heardSound.y, heardSound.z,
                                now, remaining, nil, nil,
                                heardSound.memoryKey, heardSound.building, heardSound)
                            BearMod.Goals.commit(ai, soundStimulus, now,
                                "SEARCH", remaining)
                            ai.combatUntil = combatUntil
                            ai.lastHeardKey = heardSound.key
                        else
                            -- confirmUntil is the only stationary post-kill
                            -- check. The longer combatUntil value is memory,
                            -- not an idle duration: resume ordinary movement
                            -- while preserving it so a nearby reacquisition
                            -- returns directly to combat without replaying ALERT.
                            local combatUntil = ai.combatUntil
                            ai = setAIState(id, "ROAM", nil,
                                "post_kill_confirmed")
                            ai.combatUntil = combatUntil
                            BearMod.ChargeArmed[id] = false
                            BearMod.updateRoam(bear, ai, now)
                        end
                    elseif ai.state == "SEARCH" then
                        if BearMod.RevengeHunt.abortActiveSearch(
                                bear, ai, now) then return end
                        local searchPrey, searchPreyDistance
                        if ai.searchTargetType == "animal" and ai.searchTarget
                                and validPreyAnimal(bear, ai.searchTarget) then
                            local searchDx = ai.searchTarget:getX() - bear:getX()
                            local searchDy = ai.searchTarget:getY() - bear:getY()
                            searchPreyDistance = math.sqrt(
                                searchDx * searchDx + searchDy * searchDy)
                            if BearMod.Sensing.canDetect(
                                    bear, ai.searchTarget, "animal", searchPreyDistance,
                                    BearMod.Sensing.preyDistance(bear)) then
                                searchPrey = ai.searchTarget
                            end
                        end
                        local peacefulPlayerSuppressed = sensedPlayer
                            and not (BearMod.RevengeHunt.isSearch(ai)
                                and BearMod.RevengeHunt.matchesPlayer(
                                    bear, sensedPlayer))
                            and BearMod.Encounter.suppressed(
                                ai, sensedPlayer, now, sensedDistance)
                        local suppressedOwnSound = peacefulPlayerSuppressed
                            and (ai.searchType == "SOUND"
                                or ai.searchType == "COMBAT_SOUND")
                            and BearMod.Encounter.soundBelongsToPlayer(
                                ai.pointStimulusKey, sensedPlayer)
                        if suppressedOwnSound then
                            if ai.pointFailureKey then
                                BearMod.Navigation.rememberStimulusResult(
                                    ai, ai.pointFailureKey,
                                    BearMod.Navigation.StimulusOutcome.CLEARED,
                                    now, ai.pointSourceX, ai.pointSourceY,
                                    ai.pointSourceZ)
                            end
                            BearMod.Pathing.clearPointSearch(ai)
                            local roaming = setAIState(id, "ROAM", nil,
                                "suppressed_player_sound_ignored")
                            roaming.nextThreatScanAt = now
                                + BearMod.Sensing.THREAT_SCAN_MS
                            BearMod.finishSpecialAnim(bear, "walk")
                            bear:getBehavior():setBlockMovement(false)
                            BearMod.updateRoam(bear, roaming, now)
                            return
                        elseif sensedPlayer and not peacefulPlayerSuppressed
                                and BearMod.RevengeHunt.isSearch(ai)
                                and BearMod.RevengeHunt.matchesPlayer(
                                    bear, sensedPlayer) then
                            BearMod.RevengeHunt.reacquired(bear, sensedPlayer)
                            BearMod.Pathing.clearPointSearch(ai)
                            selectPostAttackState(id, sensedPlayer, sensedDistance)
                            BearMod.AI[id].combatUntil = now + COMBAT_MEMORY_MS
                            BearMod.rememberVisibleTarget(
                                BearMod.AI[id], sensedPlayer, now)
                        elseif sensedPlayer and not peacefulPlayerSuppressed then
                            local resumeCombat = ai.searchResumeGoal == "COMBAT"
                                or now < (ai.alertLockUntil or 0)
                                or now < (ai.combatUntil or 0)
                                or BearMod.CombatMemory.activeFor(
                                    ai, sensedPlayer, now)
                            if ai.searchType == "COMBAT_SOUND" or resumeCombat then
                                if BearMod.CombatMemory.activeFor(
                                        ai, sensedPlayer, now) then
                                    BearMod.CombatMemory.logResume(
                                        bear, ai, sensedPlayer, now, "SEARCH")
                                end
                                selectPostAttackState(id, sensedPlayer, sensedDistance)
                                local combatAI = BearMod.AI[id]
                                combatAI.combatUntil = now + COMBAT_MEMORY_MS
                                BearMod.rememberVisibleTarget(combatAI, sensedPlayer, now)
                            elseif BearMod.Encounter.begin(
                                    bear, ai, sensedPlayer, sensedDistance, now) then
                                local encounterAI = BearMod.AI[id]
                                if encounterAI.state ~= "SEARCH" then
                                    BearMod.rememberVisibleTarget(
                                        encounterAI, sensedPlayer, now)
                                end
                            else
                                enterAlert(id, bear, sensedPlayer, now)
                                BearMod.rememberVisibleTarget(BearMod.AI[id], sensedPlayer, now)
                            end
                        elseif BearMod.RevengeHunt.isSearch(ai)
                                and BearMod.RevengeHunt.redirectToSound(
                                    bear, ai, heardSound, now) then
                            return
                        elseif sensedZombie and not (ai.searchType == "LAST_SEEN"
                                and now < (ai.preferPlayerUntil or 0)) then
                            local resumeCombat = ai.searchResumeGoal == "COMBAT"
                                or now < (ai.alertLockUntil or 0)
                                or now < (ai.combatUntil or 0)
                            if ai.searchType == "COMBAT_SOUND" or resumeCombat then
                                selectPostAttackState(id, sensedZombie, sensedZombieDistance)
                                BearMod.AI[id].combatUntil = now + COMBAT_MEMORY_MS
                            else
                                enterAlert(id, bear, sensedZombie, now)
                            end
                        elseif searchPrey then
                            BearMod.Pathing.clearPointSearch(ai)
                            local hunting = setAIState(id, "HUNT", searchPrey,
                                "prey_reacquired")
                            hunting.huntPhase = searchPreyDistance
                                    <= BearMod.HuntRushDistance and "RUSH" or "STALK"
                            if hunting.huntPhase == "RUSH" then
                                hunting.runStartedAt = now
                            end
                            BearMod.rememberVisibleTarget(hunting, searchPrey, now)
                        elseif not ai.pointX or math.floor(ai.pointZ or -99) ~= math.floor(bear:getZ()) then
                            BearMod.Pathing.clearPointSearch(ai)
                            setAIState(id, "ROAM", nil)
                        else
                            local pointArrived, pointMoved =
                                BearMod.Pathing.updatePointSearch(bear, ai, now)
                            local pointUnreachable = ai.pointUnreachable == true
                            if BearMod.RevengeHunt.handlePointResult(
                                    bear, ai, now, pointArrived,
                                    pointUnreachable) then
                                return
                            elseif pointArrived then
                                if not ai.arrivedAt then
                                    ai.arrivedAt = now
                                    if ai.searchType == "SOUND"
                                            or ai.searchType == "COMBAT_SOUND" then
                                        ai.untilAt = now + (ai.searchInvestigateMs or 5000)
                                        print(string.format(
                                            "BMSEARCHPATH id=%s state=%s type=%s phase=arrived goal=%.3f,%.3f",
                                            tostring(bear:getAnimalID()), tostring(ai.state),
                                            tostring(ai.searchType or "none"),
                                            tonumber(ai.pointX) or -1,
                                            tonumber(ai.pointY) or -1))
                                    end
                                    -- Face the remembered location once. Repeating this
                                    -- every update made the frozen run pose flip left/right.
                                    pcall(function() bear:faceLocation(ai.pointX, ai.pointY) end)
                                end
                                bear:stopAllMovementNow()
                                bear:getBehavior():setBlockMovement(true)
                                local holdSelected = false
                                pcall(function()
                                    holdSelected = bear:getVariableBoolean("bearHold")
                                end)
                                if not ai.holdVisual or not holdSelected then
                                    -- Destination first, then release locomotion.
                                    syncHoldAnim(bear, true)
                                    ai.holdVisual = true
                                end
                                bear:setVariable("animalRunning", false)
                                bear:setVariable("bearChase", false)
                                bear:setVariable("bearWalk", false)
                            elseif not pointMoved and not pointUnreachable then
                                -- Path construction/retry can leave SEARCH alive
                                -- for several seconds without an actual step. Do
                                -- not display locomotion while the bear is still.
                                bear:stopAllMovementNow()
                                bear:getBehavior():setBlockMovement(true)
                                if not ai.holdVisual then
                                    syncHoldAnim(bear, true)
                                    ai.holdVisual = true
                                end
                                bear:setVariable("animalRunning", false)
                                bear:setVariable("bearChase", false)
                                bear:setVariable("bearWalk", false)
                            end
                            local searchFinished
                            if ai.searchType == "SOUND"
                                    or ai.searchType == "COMBAT_SOUND" then
                                searchFinished = pointUnreachable
                                    or ai.arrivedAt
                                    and now >= (ai.untilAt or 0)
                                    or not ai.arrivedAt
                                        and now >= (ai.searchTravelUntil or 0)
                            else
                                searchFinished = pointUnreachable
                                    or now >= (ai.untilAt or 0)
                            end
                            if searchFinished
                                    and BearMod.RevengeHunt.isSearch(ai) then
                                BearMod.RevengeHunt.cancel(bear,
                                    pointUnreachable and "point_unreachable"
                                        or "point_timeout", "abandoned")
                                BearMod.Pathing.clearPointSearch(ai)
                                BearMod.finishSpecialAnim(bear, "walk")
                                bear:getBehavior():setBlockMovement(false)
                                BearMod.updateRoam(bear,
                                    setAIState(id, "ROAM", nil,
                                        "revenge_search_ended"), now)
                                return
                            end
                            if searchFinished then
                                local soundSearch = ai.searchType == "SOUND"
                                    or ai.searchType == "COMBAT_SOUND"
                                local inspectedSource = ai.arrivedAt
                                    and soundSearch
                                    and (not ai.pointPartialApproach
                                        or BearMod.Obstacles.hasClearSightLineToPoint(
                                            bear:getX(), bear:getY(),
                                            ai.pointSourceX, ai.pointSourceY,
                                            ai.pointSourceZ))
                                local searchReason = pointUnreachable
                                    and "search_unreachable"
                                    or ai.pointPartialApproach and not inspectedSource
                                        and "search_approach_complete"
                                    or ai.arrivedAt and "search_complete"
                                    or "search_travel_timeout"
                                local buildingInvestigationFailed = soundSearch
                                    and ai.pointStimulusBuilding
                                    and not inspectedSource
                                    and (pointUnreachable
                                        or ai.pointPartialApproach
                                        or not ai.arrivedAt)
                                if buildingInvestigationFailed then
                                    local buildingFailure =
                                        BearMod.Navigation.rememberBuildingFailure(
                                            ai, ai.pointStimulusBuilding, now,
                                            ai.pointSourceX, ai.pointSourceY,
                                            ai.pointSourceZ)
                                    if DEBUG_AI_STATE and buildingFailure then
                                        print(string.format(
                                            "BMBUILDINGMEM id=%s phase=failed context=sound building=%s count=%s retryMs=%s source=%.3f,%.3f,%.3f",
                                            tostring(bear:getAnimalID()),
                                            BearMod.Navigation.debugBuildingId(ai.pointStimulusBuilding),
                                            tostring(buildingFailure.failureCount or 1),
                                            tostring(math.max(0,
                                                (buildingFailure.retryAfter or now)
                                                    - now)),
                                            tonumber(ai.pointSourceX) or -1,
                                            tonumber(ai.pointSourceY) or -1,
                                            tonumber(ai.pointSourceZ) or -1))
                                    end
                                end
                                if ai.arrivedAt and ai.pointPartialApproach
                                        and soundSearch and not inspectedSource then
                                    BearMod.Navigation.rememberGoalFailure(ai,
                                        ai.pointFailureKey,
                                        BearMod.Navigation.FailureReason.BUILDING_BLOCKED,
                                        now, ai.pointX, ai.pointY)
                                elseif inspectedSource then
                                    BearMod.Navigation.clearBuildingFailure(ai,
                                        ai.pointStimulusBuilding)
                                    -- Visual target scans run before this branch
                                    -- every update. Reaching the sound with no
                                    -- acquired player/zombie/prey therefore
                                    -- resolves the investigation itself.
                                    local fixedSource = type(ai.pointStimulusKey)
                                        == "string" and string.sub(
                                            ai.pointStimulusKey, 1, 6) == "fixed:"
                                    local outcome = fixedSource
                                        and BearMod.Navigation.StimulusOutcome.EXPLAINED
                                        or BearMod.Navigation.StimulusOutcome.CLEARED
                                    BearMod.Navigation.rememberStimulusResult(ai,
                                        ai.pointFailureKey, outcome, now,
                                        ai.pointSourceX, ai.pointSourceY,
                                        ai.pointSourceZ, ai.pointSoundBaseline)
                                    if DEBUG_AI_STATE then
                                        print(string.format(
                                            "BMSTIMULUS id=%s type=%s outcome=%s memory=%s source=%.3f,%.3f,%.3f",
                                            tostring(bear:getAnimalID()),
                                            tostring(ai.searchType or "none"),
                                            tostring(outcome),
                                            tostring(ai.pointStimulusKey or "none"),
                                            tonumber(ai.pointSourceX) or -1,
                                            tonumber(ai.pointSourceY) or -1,
                                            tonumber(ai.pointSourceZ) or -1))
                                    end
                                elseif not ai.arrivedAt
                                        and not pointUnreachable
                                        and soundSearch then
                                    BearMod.Navigation.rememberGoalFailure(ai,
                                        ai.pointFailureKey,
                                        BearMod.Navigation.FailureReason.NO_ROUTE,
                                        now, ai.pointX, ai.pointY)
                                end
                                if pointUnreachable then
                                    print(string.format(
                                        "BMSEARCHPATH id=%s state=%s type=%s phase=unreachable pos=%.3f,%.3f source=%.3f,%.3f approach=%.3f,%.3f reason=%s failures=%s",
                                        tostring(bear:getAnimalID()), tostring(ai.state),
                                        tostring(ai.searchType or "none"),
                                        bear:getX(), bear:getY(),
                                        tonumber(ai.pointSourceX) or -1,
                                        tonumber(ai.pointSourceY) or -1,
                                        tonumber(ai.pointX) or -1,
                                        tonumber(ai.pointY) or -1,
                                        tostring(ai.pointFailureReason or "none"),
                                        tostring(ai.pointFailureCount or 0)))
                                elseif not ai.arrivedAt and (ai.searchType == "SOUND"
                                        or ai.searchType == "COMBAT_SOUND") then
                                    print(string.format(
                                        "BMSEARCHPATH id=%s state=%s type=%s phase=travel_timeout pos=%.3f,%.3f goal=%.3f,%.3f",
                                        tostring(bear:getAnimalID()), tostring(ai.state),
                                        tostring(ai.searchType or "none"),
                                        bear:getX(), bear:getY(),
                                        tonumber(ai.pointX) or -1,
                                        tonumber(ai.pointY) or -1))
                                end
                                -- Select a valid destination pose before
                                -- releasing SEARCH/LAST_SEEN. ROAM will retain
                                -- it for a short handoff window.
                                bear:setVariable("animalRunning", false)
                                bear:setVariable("bearChase", false)
                                bear:setVariable("bearWalk", true)
                                if ai.holdVisual then
                                    syncHoldAnim(bear, false)
                                    ai.holdVisual = false
                                end
                                bear:getBehavior():setBlockMovement(true)
                                BearMod.Pathing.clearPointSearch(ai)
                                local roaming = setAIState(id, "ROAM", nil,
                                    searchReason)
                                roaming.settleUntil = now + 500
                                BearMod.ChargeArmed[id] = false
                            end
                        end
                    elseif ai.state ~= "ALERT" and ai.state ~= "FORAGE"
                            and ai.state ~= "HUNT"
                            -- A successful livestock charge kills its target
                            -- before FOLLOW_THROUGH/TURN_ARC finish. Preserve
                            -- that dead animal until the authored pass and turn
                            -- hand it to HUNT/FALL_WAIT; the generic dead-target
                            -- cleanup must not discard it and immediately pick
                            -- another animal.
                            and not ((BearMod.Brain.isCombat(ai, "FOLLOW_THROUGH")
                                    or BearMod.Brain.isCombat(ai, "TURN"))
                                and ai.huntAttack == true)
                            and (not target or target:isDead() or not distance
                                or distance > LOSE_TARGET_DIST) then
                        if ai.alertVisual then
                            bear:setVariable("bearWalk", true)
                            setAlertAnim(bear, nil)
                        end
                        if BearMod.Brain.isCombat(ai)
                                and now < (ai.combatUntil or 0) then
                            local combatUntil = ai.combatUntil
                            ai = BearMod.Brain.startSearch(
                                id, "COMBAT_AREA", now, "combat_target_lost")
                            ai.confirmUntil = now + POST_KILL_CONFIRM_MS
                            ai.combatUntil = combatUntil
                            ai.nextHearingAt = 0
                            if not ai.holdVisual then
                                syncHoldAnim(bear, true)
                                ai.holdVisual = true
                            end
                        else
                            setAIState(id, "ROAM", nil)
                        end
                        BearMod.ChargeArmed[id] = false
                    elseif ai.state == "FORAGE" then
                        local food = ai.foodTarget
                        local forageChoice
                        if threatStimulus and ai.goal and ai.goal.stimulus then
                            forageChoice = BearMod.Goals.choose(ai, {
                                ai.goal.stimulus, threatStimulus,
                            }, now)
                        end
                        if forageChoice and (forageChoice.kind == "PLAYER"
                                or forageChoice.kind == "ZOMBIE") then
                            ai.foodTarget = nil
                            ai.eatUntil = nil
                            BearMod.Pathing.clearForage(ai)
                            BearMod.finishSpecialAnim(bear, "walk")
                            bear:getBehavior():setBlockMovement(false)
                            local threat = forageChoice.source
                            local threatDistance = forageChoice.distance
                            if (forageChoice.kind == "PLAYER"
                                        and BearMod.CombatMemory.activeFor(
                                            ai, threat, now))
                                    or now < (ai.alertLockUntil or 0)
                                    or now < (ai.combatUntil or 0) then
                                if forageChoice.kind == "PLAYER"
                                        and BearMod.CombatMemory.activeFor(
                                            ai, threat, now) then
                                    BearMod.CombatMemory.logResume(
                                        bear, ai, threat, now, "FORAGE")
                                end
                                selectPostAttackState(id, threat, threatDistance)
                            else
                                enterAlert(id, bear, threat, now)
                            end
                            BearMod.Goals.commit(BearMod.AI[id], forageChoice,
                                now, "COMBAT")
                        elseif not BearMod.Bait.isValid(food) then
                            ai.eatUntil = nil
                            BearMod.Pathing.clearForage(ai)
                            BearMod.finishSpecialAnim(bear, "walk")
                            setAIState(id, "ROAM", nil, "food_missing")
                        elseif BearMod.Pathing.forageApproachExpired(bear, ai, food, now) then
                            -- Use the existing source/group/building failure
                            -- memory, rather than treating timeout as a new goal.
                            BearMod.Bait.rememberFailure(ai, food, now, bear)
                            BearMod.Bait.rememberBuildingFailure(ai, food, bear, now)
                            ai.foodTarget, ai.cachedCropGoal, ai.cachedBaitGoal = nil, nil, nil
                            ai.eatUntil, ai.forageBlockedSince = nil, nil
                            BearMod.Pathing.clearForage(ai)
                            ai.nextFoodScanAt = now + 250
                            BearMod.finishSpecialAnim(bear, "walk")
                            bear:getBehavior():setBlockMovement(false)
                            bear:stopAllMovementNow()
                            setAIState(id, "ROAM", nil, "food_approach_timeout")
                        else
                            local dx, dy = food.x - bear:getX(), food.y - bear:getY()
                            local foodDistance = math.sqrt(dx * dx + dy * dy)
                            if foodDistance > FORAGE_ARRIVAL_DIST
                                    or not BearMod.Bait.clearEatingReach(bear, food) then
                                -- Recheck every update, including the consume
                                -- frame. A closing door cancels the eating timer
                                -- without consuming food or restoring health.
                                if ai.eatUntil then
                                    ai.eatUntil = nil
                                    BearMod.finishSpecialAnim(bear, "walk")
                                end
                                local forageBeforeX, forageBeforeY =
                                    bear:getX(), bear:getY()
                                local fx, fy, fz = math.floor(food.x),
                                    math.floor(food.y), math.floor(bear:getZ())
                                if ai.foragePathX ~= fx or ai.foragePathY ~= fy
                                        or ai.foragePathZ ~= fz then
                                    BearMod.Pathing.clearForage(ai)
                                    ai.foragePath, ai.foragePathIndex = nil, nil
                                    ai.foragePlan, ai.foragePlanState = nil, nil
                                    ai.foragePlanResult = nil
                                    ai.foragePlanFailure = nil
                                    ai.foragePlanning = nil
                                    ai.foragePathX, ai.foragePathY,
                                        ai.foragePathZ = fx, fy, fz
                                end
                                local moved
                                if ai.foragePath then
                                    local remaining
                                    moved, remaining = BearMod.Pathing.followForage(bear, ai)
                                    if ai.foragePath._foodPartial then
                                        local arrived = remaining == 0
                                        local expired = now >= (ai.foragePartialUntil or now)
                                        if arrived or expired then
                                            if DEBUG_AI_STATE then
                                                print(string.format("BMFOODPARTIAL id=%s phase=%s attempt=%d",
                                                    tostring(id), arrived and "arrived" or "timeout",
                                                    ai.foragePartialContext and ai.foragePartialContext.attempts or 0))
                                            end
                                            ai.foragePath, ai.foragePathIndex = nil, nil
                                            ai.foragePlanFailure = expired and "partial_timeout" or nil
                                            ai.forageBlockedSince = nil
                                            ai.foragePartialUntil = nil
                                        end
                                    end
                                else
                                    -- Most food is in open ground. Walk straight
                                    -- toward it first and pay no A* cost at all.
                                    moved = not ai.forageForcePlan
                                        and glideTowardPoint(bear, food.x, food.y)
                                    if moved then
                                        -- A plan begun at an older position is
                                        -- stale as soon as direct travel resumes.
                                        BearMod.PathJobs.cancelAI(ai, "forage")
                                        ai.foragePlan, ai.foragePlanState = nil, nil
                                        ai.foragePlanResult = nil
                                        ai.foragePlanFailure = nil
                                        ai.foragePlanning = nil
                                    elseif not ai.foragePlanFailure then
                                        -- Direct travel is genuinely blocked.
                                        -- Join the global incremental queue so
                                        -- every bear shares one frame budget.
                                        local forageStatus
                                        ai.foragePath, forageStatus,
                                            ai.foragePlanFailure =
                                            BearMod.PathJobs.request(bear,
                                                "forage", food.x, food.y, fz, {
                                                    ai = ai,
                                                    minRadius = food.kind
                                                        == "BAIT_ITEM" and 0 or 1,
                                                    maxRadius = food.kind
                                                        == "BAIT_ITEM" and 0 or 1,
                                                    -- Give up on costly food detours early.
                                                    maxNodes = 300,
                                                    blockedEdges = ai.forageBlockedEdges,
                                                    foodPartial = BearMod.Pathing.foodPartialOptions(ai, bear, food),
                                                    allowBreakables =
                                                        BearMod.Movement.breakCost("FORAGE"),
                                                    requireGoalEdge = true,
                                                    retryMs = NAV_FAILED_RETRY_MS,
                                                })
                                        ai.foragePlanning =
                                            forageStatus == "PENDING"
                                        ai.foragePathIndex = ai.foragePath and 2
                                            or nil
                                        BearMod.Pathing.acceptFoodPartial(bear, ai)
                                        if forageStatus ~= "PENDING" then
                                            ai.forageForcePlan = nil
                                        end
                                    end
                                end
                                local forageMovedX = bear:getX() - forageBeforeX
                                local forageMovedY = bear:getY() - forageBeforeY
                                local actuallyMoved = forageMovedX * forageMovedX
                                        + forageMovedY * forageMovedY
                                    >= 0.01 * 0.01
                                local obstacleStrikeActive =
                                    BearMod.ObstacleStrikes[id] ~= nil
                                if DEBUG_AI_STATE then
                                    BearMod.Bait.logForageProgress(bear, ai, food, now,
                                        forageBeforeX, forageBeforeY, moved,
                                        actuallyMoved, obstacleStrikeActive)
                                end
                                if actuallyMoved then
                                    ai.forageBlockedSince = nil
                                elseif ai.foragePlanning then
                                    -- Planning is pending, not movement failure.
                                    ai.forageBlockedSince = nil
                                elseif obstacleStrikeActive then
                                    -- An authored claw strike intentionally
                                    -- pauses translation. Do not abandon food
                                    -- while the bear is making real progress
                                    -- against a classified breakable.
                                    ai.forageBlockedSince = nil
                                else
                                    ai.forageBlockedSince = ai.forageBlockedSince or now
                                    if now - ai.forageBlockedSince >= 1200
                                            and not BearMod.Pathing.retryBlockedForage(bear, ai) then
                                        -- Suppress this exact source, and if it
                                        -- is indoors while the bear is outside,
                                        -- suppress the building as well. This
                                        -- prevents item-by-item retries against
                                        -- one sealed house.
                                        BearMod.Bait.rememberFailure(ai, food, now, bear)
                                        BearMod.Bait.rememberBuildingFailure(
                                            ai, food, bear, now)
                                        if food.kind == "CROP" then
                                            local cropKey = tostring(food.tileX) .. ":"
                                                .. tostring(food.tileY) .. ":"
                                                .. tostring(food.z)
                                            ai.failedCrops = ai.failedCrops or {}
                                            ai.failedCrops[cropKey] =
                                                ai.failedFood[BearMod.Bait.targetKey(food)]
                                        end
                                        ai.foodTarget = nil
                                        ai.cachedCropGoal = nil
                                        ai.cachedBaitGoal = nil
                                        BearMod.Pathing.clearForage(ai)
                                        ai.eatUntil = nil
                                        ai.forageBlockedSince = nil
                                        -- Rescan quickly so a different reachable crop can
                                        -- still be chosen while this coordinate is suppressed.
                                        ai.nextFoodScanAt = now + 250
                                        BearMod.finishSpecialAnim(bear, "walk")
                                        setAIState(id, "ROAM", nil, "food_blocked")
                                    end
                                end
                            elseif not ai.eatUntil then
                                BearMod.Pathing.clearForage(ai)
                                ai.forageBlockedSince = nil
                                bear:stopAllMovementNow()
                                bear:getBehavior():setBlockMovement(true)
                                BearMod.setSpecialAnim(bear, "eat")
                                ai.eatUntil = now
                                    + (tonumber(food.eatDuration) or 7400)
                            elseif now >= ai.eatUntil then
                                local hungerRestore = food.kind == "CROP"
                                    and BearMod.getCropHungerRestore(food.plant)
                                    or math.max(0,
                                        tonumber(food.hungerRestore) or 0)
                                local hungerBefore = ensureBearNeeds(bear)
                                local hungerAfter = math.max(HUNGER_MIN,
                                    hungerBefore - hungerRestore)
                                local actualHungerRestore = math.max(0,
                                    hungerBefore - hungerAfter)
                                local sourceKey = BearMod.Bait.targetKey(food)
                                local consumed = BearMod.Bait.consume(food)
                                if consumed then
                                    BearMod.setHungerPercent(bear, hungerAfter)
                                    BearMod.Health.applyFoodRecovery(bear,
                                        actualHungerRestore,
                                        food.recoveryKind or "CROP", sourceKey)
                                    BearMod.Bait.clearFailure(ai, food)
                                    if food.kind == "CROP" and ai.failedCrops then
                                        local cropKey = tostring(food.tileX) .. ":"
                                            .. tostring(food.tileY) .. ":"
                                            .. tostring(food.z)
                                        ai.failedCrops[cropKey] = nil
                                    end
                                    if BearMod.isDebug("AI_STATE") then
                                        print(string.format(
                                            "BMBAIT id=%s phase=consumed kind=%s restore=%.2f source=%s",
                                            tostring(id), tostring(food.kind),
                                            actualHungerRestore,
                                            tostring(sourceKey)))
                                    end
                                end
                                ai.foodTarget = nil
                                -- Each crop must start its own full eating clip.
                                -- Leaving the previous expired deadline here made
                                -- the next crop disappear immediately on arrival.
                                ai.eatUntil = nil
                                BearMod.Pathing.clearForage(ai)
                                ai.forageBlockedSince = nil
                                ai.cachedBaitGoal = nil
                                ai.nextFoodScanAt = now + 250
                                bear:getBehavior():setBlockMovement(false)
                                BearMod.finishSpecialAnim(bear, "walk")
                                setAIState(id, "ROAM", nil,
                                    consumed and "food_eaten" or "food_missing")
                            end
                        end
                    elseif ai.state == "HUNT" then
                        local preyValid = validPreyAnimal(bear, target)
                        if sensedPlayer or sensedZombie then
                            BearMod.finishSpecialAnim(bear, "walk")
                            bear:getBehavior():setBlockMovement(false)
                            local threat = sensedPlayer or sensedZombie
                            local threatDistance = sensedPlayer and sensedDistance
                                or sensedZombieDistance
                            if sensedPlayer and now >= (ai.alertLockUntil or 0)
                                    and now >= (ai.combatUntil or 0)
                                    and not BearMod.CombatMemory.activeFor(
                                        ai, sensedPlayer, now)
                                    and BearMod.Encounter.begin(
                                        bear, ai, sensedPlayer,
                                        sensedDistance, now) then
                                local encounterAI = BearMod.AI[id]
                                if encounterAI.state ~= "HUNT" then
                                    BearMod.rememberVisibleTarget(
                                        encounterAI, sensedPlayer, now)
                                end
                            elseif (sensedPlayer
                                        and BearMod.CombatMemory.activeFor(
                                            ai, sensedPlayer, now))
                                    or now < (ai.alertLockUntil or 0)
                                    or now < (ai.combatUntil or 0) then
                                if sensedPlayer
                                        and BearMod.CombatMemory.activeFor(
                                            ai, sensedPlayer, now) then
                                    BearMod.CombatMemory.logResume(
                                        bear, ai, sensedPlayer, now, "HUNT")
                                end
                                selectPostAttackState(id, threat, threatDistance)
                            else
                                enterAlert(id, bear, threat, now)
                            end
                        elseif ai.huntPhase == "FEED" then
                            bear:stopAllMovementNow()
                            bear:getBehavior():setBlockMovement(true)
                            if now >= (ai.eatUntil or 0) then
                                local hungerRestore =
                                    BearMod.getPreyHungerRestore(target)
                                local hungerBefore = ensureBearNeeds(bear)
                                local hungerAfter = math.max(HUNGER_MIN,
                                    hungerBefore - hungerRestore)
                                local actualHungerRestore = math.max(0,
                                    hungerBefore - hungerAfter)
                                local preyRecoveryKey = "unknown"
                                pcall(function()
                                    preyRecoveryKey = tostring(
                                        target:getAnimalID())
                                end)
                                local leftSkeleton =
                                    BearMod.turnConsumedPreyIntoSkeleton(target)
                                -- IsoDeadBody.new consumes the original animal
                                -- actor in vanilla. Keep the old cleanup only as
                                -- a fallback for species with no usable corpse.
                                if not leftSkeleton then
                                    pcall(function() target:removeFromWorld() end)
                                    pcall(function() target:removeFromSquare() end)
                                    pcall(function() target:delete() end)
                                end
                                BearMod.setHungerPercent(bear, hungerAfter)
                                BearMod.Health.applyFoodRecovery(bear,
                                    actualHungerRestore, "PREY",
                                    preyRecoveryKey)
                                bear:getBehavior():setBlockMovement(false)
                                BearMod.finishSpecialAnim(bear, "walk")
                                setAIState(id, "ROAM", nil, "prey_consumed")
                            end
                        elseif ai.huntPhase == "FALL_WAIT" then
                            local fallDistance = -1
                            local fallArrived = false
                            if target then
                                local fallDx = target:getX() - bear:getX()
                                local fallDy = target:getY() - bear:getY()
                                fallDistance = math.sqrt(fallDx * fallDx
                                    + fallDy * fallDy)
                                local abortReason =
                                    BearMod.Pathing.fallApproachTimedOut(
                                        ai, bear, now)
                                if abortReason then
                                    print(string.format(
                                        "BMFALL id=%s phase=approach_abort reason=%s dist=%.3f elapsed=%d",
                                        tostring(id), tostring(abortReason),
                                        fallDistance,
                                        now - (ai.fallApproachStartedAt or now)))
                                    BearMod.Pathing.finishFallApproach(ai)
                                    BearMod.finishSpecialAnim(bear, "walk")
                                    bear:getBehavior():setBlockMovement(false)
                                    setAIState(id, "ROAM", nil,
                                        "prey_unreachable")
                                    return
                                end
                                -- Large world coordinates can round a final
                                -- sub-millimetre step back to the current value.
                                -- Treat that residual as feeding-range arrival.
                                if fallDistance > 1.0 + MANUAL_MOVE_EPSILON then
                                    -- The prey has already been struck. Keep
                                    -- walking until the bear actually reaches
                                    -- feeding distance; elapsed time alone must
                                    -- never start the eating clip at a distance.
                                    local targetX = math.floor(target:getX())
                                    local targetY = math.floor(target:getY())
                                    local targetZ = math.floor(target:getZ())
                                    local routeChanged = ai.fallPathX ~= targetX
                                        or ai.fallPathY ~= targetY
                                        or ai.fallPathZ ~= targetZ
                                    if routeChanged then
                                        BearMod.Pathing.clearFallApproach(ai)
                                    end
                                    if (not ai.fallPath)
                                            and now >= (ai.fallPathRetryAt or 0) then
                                        local fallStatus
                                        ai.fallPath, fallStatus,
                                            ai.fallPathFailure =
                                            BearMod.PathJobs.request(bear, "fall",
                                                target:getX(), target:getY(), targetZ, {
                                                    ai = ai, minRadius = 0,
                                                    maxRadius = 0,
                                                    maxNodes =
                                                        BearMod.Pathing.ROAM_PATH_MAX_NODES,
                                                    allowBreakables =
                                                        BearMod.Movement.breakCost("FALL"),
                                                    retryMs = NAV_FAILED_RETRY_MS,
                                                })
                                        ai.fallPathIndex = ai.fallPath and 2 or nil
                                        ai.fallPathX, ai.fallPathY, ai.fallPathZ =
                                            targetX, targetY, targetZ
                                        ai.fallPlanning = fallStatus == "PENDING"
                                        if fallStatus ~= "PENDING" then
                                            ai.fallPathRetryAt = now
                                                + NAV_FAILED_RETRY_MS
                                            print(string.format(
                                                "BMFALL id=%s phase=%s nodes=%s target=%d,%d,%d",
                                                tostring(id), ai.fallPath
                                                    and "path_built" or "path_failed",
                                                ai.fallPath and tostring(#ai.fallPath)
                                                    or "nil",
                                                targetX, targetY, targetZ))
                                        end
                                    end

                                    local routeActive = false
                                    if ai.fallPath then
                                        local moved, routeDistance =
                                            BearMod.Pathing.followFallApproach(bear, ai)
                                        if routeDistance > 0 then
                                            routeActive = true
                                            if not moved then
                                                -- The world may have changed after
                                                -- the route was built. Rebuild on the
                                                -- throttled retry instead of pushing
                                                -- straight through the obstruction.
                                                ai.fallPath = nil
                                                ai.fallPathIndex = nil
                                            end
                                        end
                                    end
                                    if ai.fallPlanning then
                                        bear:stopAllMovementNow()
                                    elseif not routeActive then
                                        -- Once the final tile centre is reached,
                                        -- close the sub-tile remainder to the corpse.
                                        glideDirection(bear, fallDx, fallDy,
                                            math.min(BearMod.scaledMoveStep(WALK_STEP),
                                                fallDistance - 1.0), false)
                                    end
                                else
                                    fallArrived = true
                                    bear:stopAllMovementNow()
                                    bear:getBehavior():setBlockMovement(true)
                                end
                            else
                                bear:stopAllMovementNow()
                                bear:getBehavior():setBlockMovement(true)
                            end
                            if fallArrived then
                                print(string.format(
                                    "BMFALL id=%s phase=approach_end reason=arrived dist=%.3f elapsed=%d",
                                    tostring(id), fallDistance,
                                    now - (ai.fallApproachStartedAt or now)))
                                BearMod.Pathing.finishFallApproach(ai)
                                ai.huntPhase = "FEED"
                                ai.eatUntil = now + 22000
                                -- Eating is selected before the current compatible
                                -- destination is released, preserving the Bear37 pose.
                                BearMod.setSpecialAnim(bear, "eat")
                            end
                        elseif not preyValid or target:isDead() then
                            local data = bear:getModData()
                            BearMod.finishSpecialAnim(bear, "walk")
                            setAIState(id, "ROAM", nil, "prey_consumed")
                        elseif ai.huntPhase == "RUSH"
                                and distance <= ATTACK_START_DIST
                                and hasClearAttackLine(bear, target) then
                            beginStrike(id, bear, target, now, "run", true)
                        elseif distance <= STAND_ATTACK_START_DIST
                                and hasClearAttackLine(bear, target) then
                            beginStrike(id, bear, target, now, "stand", true)
                        elseif distance <= BearMod.HuntRushDistance then
                            if ai.huntPhase ~= "RUSH" then
                                ai.huntPhase = "RUSH"
                                -- Match player/zombie CHARGE pacing: start the
                                -- same 1.5-second acceleration ramp exactly
                                -- when stalking hands off to the run.
                                ai.runStartedAt = now
                                ai.chargeDirX = nil
                                ai.chargeDirY = nil
                                -- Do not wait for the next sampled movement
                                -- packet to reveal the state transition.  This
                                -- event makes the bear visibly start running
                                -- before vanilla animal-flee replication is
                                -- rendered by multiplayer clients.
                                if isServer() then
                                    BearMod.sendVisualEvent(bear,
                                        "locomotionAnim", { mode = "run" })
                                end
                            end
                            glideToward(bear, target, distance, true,
                                chargeSpeedFactor(ai, now))
                        else
                            if ai.huntPhase ~= "STALK" then
                                ai.huntPhase = "STALK"
                                ai.runStartedAt = nil
                                ai.chargeDirX = nil
                                ai.chargeDirY = nil
                            end
                            glideToward(bear, target, distance, false)
                        end
                    elseif ai.state == "ALERT" then
                        if targetVisible then
                            bear:faceThisObject(target)
                        elseif ai.lastSeenX and ai.lastSeenY then
                            pcall(function()
                                bear:faceLocation(ai.lastSeenX, ai.lastSeenY)
                            end)
                        end
                        if ai.alertDiagAt and now >= ai.alertDiagAt then
                            ai.alertDiagAt = nil
                            local javaState, actionState, rise, hind, lower = "?", "?", "?", "?", "?"
                            pcall(function() javaState = tostring(bear:getCurrentStateName()) end)
                            pcall(function() actionState = tostring(bear:getCurrentActionContextStateName()) end)
                            pcall(function() rise = tostring(bear:getVariableString("bearAlertRise")) end)
                            pcall(function() hind = tostring(bear:getVariableString("bearAlertHind")) end)
                            pcall(function() lower = tostring(bear:getVariableString("bearAlertLower")) end)
                            print("BMALERT phase=" .. tostring(ai.alertDiagPhase)
                                .. " java=" .. javaState .. " action=" .. actionState
                                .. " rise=" .. rise .. " hind=" .. hind .. " lower=" .. lower)
                        end
                        if ai.alertPhase == "rise" and now >= (ai.phaseUntil or 0) then
                            ai.alertPhase = "hind"
                            ai.phaseUntil = now + ALERT_HIND_MS
                            setAlertAnim(bear, "hind")
                        elseif ai.alertPhase == "hind" and now >= (ai.phaseUntil or 0) then
                            ai.alertPhase = "lower"
                            ai.phaseUntil = now + ALERT_LOWER_MS
                            setAlertAnim(bear, "lower")
                        elseif ai.alertPhase == "lower" and now >= (ai.phaseUntil or 0) then
                            -- Select locomotion before releasing the final
                            -- upright transition, then branch by actual range.
                            -- Close targets must approach for the standing claw;
                            -- only targets farther away commit to a charge.
                            bear:setVariable("bearWalk", true)
                            setAlertAnim(bear, nil)
                            if not targetVisible and ai.lastSeenX and ai.lastSeenY then
                                local searchMs = BearMod.Sensing.MemoryMs[targetType]
                                    or LAST_SEEN_SEARCH_MS
                                if targetIsPlayer then
                                    searchMs = BearMod.AttackerMemory.searchDuration(
                                        bear, target, searchMs)
                                    BearMod.AttackerMemory.logSearch(
                                        bear, target, searchMs, "alert_lost")
                                end
                                local searching = startPointSearch(
                                    id, "LAST_SEEN",
                                    ai.lastSeenX, ai.lastSeenY, ai.lastSeenZ,
                                    now, searchMs, target, targetType)
                                searching.alertLockUntil = ai.alertLockUntil
                                if targetIsPlayer then
                                    searching.preferPlayerUntil = now
                                        + BearMod.AttackerMemory.preferenceDuration(
                                            bear, target)
                                end
                            else
                                selectPostAttackState(id, target, distance)
                                local engaged = BearMod.AI[id]
                                engaged.alertLockUntil = ai.alertLockUntil
                                engaged.combatUntil = now + COMBAT_MEMORY_MS
                                if BearMod.Brain.isCombat(engaged, "CHARGE") then
                                    engaged.committedChargeUntil = now
                                        + COMMITTED_CHARGE_MEMORY_MS
                                end
                            end
                        end
                    elseif BearMod.Brain.isCombat(ai, "APPROACH") then
                        -- After hitting an obstacle, approach at a walk long
                        -- enough to route around it before attempting a charge.
                        if now < (ai.blockedUntil or 0) then
                            glideToward(bear, target, distance, false)
                        elseif distance <= STALK_TO_CHARGE_DIST then
                            setAIState(id, "CHARGE", target)
                            BearMod.ChargeArmed[id] = true
                        else
                            glideToward(bear, target, distance, false)
                        end
                    elseif BearMod.Brain.isCombat(ai, "CHARGE") then
                        BearMod.ChargeArmed[id] = true
                        -- A target can stop immediately behind a thin fence at
                        -- less than APPROACH_STOP_DIST. glideToward() then
                        -- deliberately stops before the bear's centre reaches
                        -- the edge, while the blocked attack line prevents the
                        -- strike from starting. Keep a committed charge moving
                        -- into breakable barriers so chargeStepSquare() owns the
                        -- impact/destruction. Hard building geometry requests a
                        -- route instead of leaving the bear running in place.
                        local chargeBarrier = distance <= ATTACK_START_DIST
                            and BearMod.Obstacles.firstAttackBarrier(bear, target)
                            or nil
                        if targetIsPlayer and not targetVisible
                                and now < (ai.committedChargeUntil or 0)
                                and ai.lastSeenX and ai.lastSeenY then
                            -- Continue the committed rush toward the last
                            -- genuinely observed point. Never read the hidden
                            -- player's new coordinates through the obstacle.
                            local pdx = ai.lastSeenX - bear:getX()
                            local pdy = ai.lastSeenY - bear:getY()
                            local pointDistance = math.sqrt(pdx * pdx + pdy * pdy)
                            if pointDistance > SEARCH_ARRIVAL_DIST + MANUAL_MOVE_EPSILON then
                                ai.committedDirX = pdx / pointDistance
                                ai.committedDirY = pdy / pointDistance
                                glideDirection(bear, pdx, pdy,
                                    math.min(BearMod.scaledMoveStep(
                                        RUN_STEP * chargeSpeedFactor(ai, now)),
                                        pointDistance - SEARCH_ARRIVAL_DIST), true)
                            else
                                -- Arrival handling above permits this branch
                                -- only with an actual breakable barrier ahead.
                                -- Preserve the heading to reach its impact edge.
                                local cdx = ai.committedDirX
                                local cdy = ai.committedDirY
                                if not cdx or not cdy then
                                    local forward = bear:getForwardDirection()
                                    cdx = forward and forward:getX() or 0
                                    cdy = forward and forward:getY() or 0
                                end
                                glideDirection(bear, cdx, cdy,
                                    BearMod.scaledMoveStep(
                                        RUN_STEP * chargeSpeedFactor(ai, now)), true)
                            end
                        elseif distance >= CHARGE_TO_STALK_DIST
                                and now >= (ai.escapeChaseUntil or 0) then
                            setAIState(id, "STALK", target)
                            BearMod.ChargeArmed[id] = false
                            glideToward(bear, target, distance, false)
                        elseif chargeBarrier and chargeBarrier.object
                                and chargeBarrier.breakable then
                            local barrierDx = target:getX() - bear:getX()
                            local barrierDy = target:getY() - bear:getY()
                            glideDirection(bear, barrierDx, barrierDy,
                                BearMod.scaledMoveStep(
                                    RUN_STEP * chargeSpeedFactor(ai, now)), true)
                        elseif chargeBarrier then
                            BearMod.ChargeArmed[id] = false
                            BearMod.Pathing.requestPursuit(ai, bear, target, now,
                                "protected_charge_attack_line")
                        elseif distance <= ATTACK_START_DIST and hasClearAttackLine(bear, target) then
                            BearMod.ChargeArmed[id] = false
                            beginStrike(id, bear, target, now, "run")
                        else
                            glideToward(bear, target, distance, true, chargeSpeedFactor(ai, now))
                        end
                    elseif BearMod.Brain.isCombat(ai, "TELEGRAPH") then
                        BearMod.updateSneakApproach(id, bear, ai, target, distance, now)
                    elseif BearMod.Brain.isCombat(ai, "CLOSE_ATTACK") then
                        BearMod.ChargeArmed[id] = false
                        if not ai.closePattern and distance <= BearMod.CombatTiming.config.shortRush.selectionDistance then
                            local canRush = instanceof(target, "IsoPlayer")
                                and now >= (ai.nextShortRushAt or 0)
                            local roll
                            ai.closePattern, roll = BearMod.CombatTiming.chooseClosePattern(canRush)
                            if DEBUG_AI_STATE then
                                print(string.format("BMMELEE_PICK id=%s roll=%d choices=%d pattern=%s distance=%.3f",
                                    tostring(id), roll, canRush and 3 or 2, ai.closePattern, distance))
                            end
                        end
                        if BearMod.CombatTiming.updateSwipeApproach(ai, now, distance,
                                instanceof(target, "IsoPlayer"),
                                STAND_ATTACK_START_DIST, 4.50) -- retain short-rush timeout range
                                and DEBUG_AI_STATE then
                            print(string.format("BMMELEE id=%s phase=swipe_approach_timeout timeoutMs=%d distance=%.3f next=shortRush",
                                tostring(id), BearMod.CombatTiming.config.shortRush.swipeApproachTimeoutMs, distance))
                        end
                        local attackBarrier = distance <= STAND_ATTACK_START_DIST
                            and BearMod.Obstacles.firstAttackBarrier(bear, target)
                            or nil
                        if attackBarrier and attackBarrier.object
                                and attackBarrier.breakable then
                            local barrierDx = target:getX() - bear:getX()
                            local barrierDy = target:getY() - bear:getY()
                            BearMod.beginWalkObstacleStrike(
                                bear, attackBarrier.object,
                                barrierDx, barrierDy, now)
                        elseif (distance <= STAND_ATTACK_START_DIST
                                or (ai.closePattern == "shortRush" and distance <=
                                    (ai.swipeApproachForced and 4.50
                                        or BearMod.CombatTiming.config.shortRush.selectionDistance)))
                                and not attackBarrier
                                and hasClearAttackLine(bear, target) then
                            if ai.closePattern == "shortRush" then
                                ai = setAIState(id, "TELEGRAPH", target, "short_rush_prepare")
                                ai.shortRushTiming = BearMod.CombatTiming.snapshot("shortRush")
                                ai.untilAt = now + ai.shortRushTiming.telegraphMs
                                ai.nextShortRushAt = now + BearMod.CombatTiming.config.shortRush.cooldownMs
                                bear:stopAllMovementNow()
                                bear:getBehavior():setBlockMovement(true)
                                bear:setVariable("animalRunning", false)
                                bear:setVariable("bearWalk", false)
                                bear:setVariable("bearChase", false)
                                BearMod.setAttackAnim(bear, "sneak", nil, nil,
                                    ai.shortRushTiming.telegraphMs)
                                ai.holdVisual = false
                                if DEBUG_AI_STATE then
                                    print("BMMELEE id=" .. tostring(id)
                                        .. " phase=sneak telegraphMs=" .. tostring(ai.shortRushTiming.telegraphMs))
                                end
                            else
                                beginStrike(id, bear, target, now, "stand")
                            end
                        elseif distance > STAND_APPROACH_MAX_DIST then
                            setAIState(id, "CHARGE", target)
                            BearMod.ChargeArmed[id] = true
                        else
                            glideToward(bear, target, distance, false)
                        end
                    elseif BearMod.Brain.isCombat(ai, "FOLLOW_THROUGH") then
                        local total = math.max(1, (ai.untilAt or now) - (ai.startedAt or now))
                        local remaining = math.max(0, (ai.untilAt or now) - now) / total
                        local step = FOLLOW_THROUGH_MIN_STEP
                            + (FOLLOW_THROUGH_MAX_STEP - FOLLOW_THROUGH_MIN_STEP) * remaining
                        local moved = glideDirection(bear, ai.dirX or 0,
                            ai.dirY or 0, BearMod.scaledMoveStep(step), true)
                        local collisionAI = BearMod.AI[id]
                        if collisionAI and collisionAI.collision then
                            -- chargeStepSquare already selected collision recoil.
                        elseif not moved or now >= (ai.untilAt or 0) then
                            local turn = setAIState(id, "TURN_ARC", target)
                            turn.turnRadians = nil
                            turn.shortRushTurn = nil
                            turn.startedAt = now
                            turn.untilAt = now + TURN_ARC_MS
                            turn.huntAttack = ai.huntAttack == true
                            turn.huntPreyDown = ai.huntPreyDown == true
                            -- The in-place Turn clip preserves the authored body
                            -- motion but no longer contains world-facing rotation.
                            -- Preserve the entry heading so Lua can rotate the
                            -- IsoAnimal itself once over the authored turn phase.
                            local turnDirX, turnDirY = ai.dirX, ai.dirY
                            local turnDirLength = turnDirX and turnDirY
                                and math.sqrt(turnDirX * turnDirX + turnDirY * turnDirY) or 0
                            if turnDirLength <= 0.0001 then
                                local forward = bear:getForwardDirection()
                                turnDirX = forward and forward:getX() or 1
                                turnDirY = forward and forward:getY() or 0
                                turnDirLength = math.sqrt(
                                    turnDirX * turnDirX + turnDirY * turnDirY)
                            end
                            if turnDirLength > 0.0001 then
                                turn.turnStartDirX = turnDirX / turnDirLength
                                turn.turnStartDirY = turnDirY / turnDirLength
                            else
                                turn.turnStartDirX = 1
                                turn.turnStartDirY = 0
                            end
                            bear:getBehavior():setBlockMovement(true)
                            BearMod.setSpecialAnim(bear, "turn")
                        end
                    elseif BearMod.Brain.isCombat(ai, "TURN") then
                        local turnDuration = math.max(1,
                            (ai.untilAt or now) - (ai.startedAt or now))
                        local turnPhase = math.max(0, math.min(1,
                            (now - (ai.startedAt or now)) / turnDuration))
                        -- The source reaches its final facing near frame 20 of
                        -- 39. A sine ease-out closely follows that authored arc
                        -- while the remaining frames finish the footwork in place.
                        local motionPhase = math.min(1, turnPhase / 0.52)
                        local turnAngle = (ai.turnRadians or math.pi)
                            * math.sin(motionPhase * math.pi * 0.5)
                        local cosAngle, sinAngle =
                            math.cos(turnAngle), math.sin(turnAngle)
                        local startX = ai.turnStartDirX or ai.dirX or 1
                        local startY = ai.turnStartDirY or ai.dirY or 0
                        local facingX = startX * cosAngle - startY * sinAngle
                        local facingY = startX * sinAngle + startY * cosAngle
                        pcall(function()
                            bear:setForwardDirection(facingX, facingY)
                        end)
                        bear:getBehavior():setBlockMovement(true)
                        bear:stopAllMovementNow()
                        if now >= (ai.untilAt or 0) then
                            if ai.huntAttack then
                                local preyHealth = 1
                                pcall(function() preyHealth = target:getHealth() end)
                                if ai.huntPreyDown or target:isDead()
                                        or preyHealth <= 0 then
                                    -- Destination Walk is selected before Turn is
                                    -- released. The bear then closes the distance
                                    -- slowly while the prey finishes falling.
                                    BearMod.finishSpecialAnim(bear, "walk")
                                    syncHoldAnim(bear, false)
                                    bear:getBehavior():setBlockMovement(true)
                                    local hunting = setAIState(id, "HUNT", target,
                                        "prey_struck_run")
                                    hunting.huntPhase = "FALL_WAIT"
                                    BearMod.Pathing.startFallApproach(
                                        hunting, bear, now)
                                    local fallDx = target:getX() - bear:getX()
                                    local fallDy = target:getY() - bear:getY()
                                    print(string.format(
                                        "BMFALL id=%s phase=approach_start dist=%.3f",
                                        tostring(id), math.sqrt(fallDx * fallDx
                                            + fallDy * fallDy)))
                                else
                                    BearMod.finishSpecialAnim(bear, "walk")
                                    bear:getBehavior():setBlockMovement(false)
                                    local hunting = setAIState(id, "HUNT", target,
                                        "prey_survived_run")
                                    hunting.huntPhase = distance <= BearMod.HuntRushDistance
                                        and "RUSH" or "STALK"
                                    if hunting.huntPhase == "RUSH" then
                                        hunting.runStartedAt = now
                                    end
                                end
                            else
                                bear:getBehavior():setBlockMovement(false)
                                BearMod.finishSpecialAnim(bear,
                                    distance > STAND_APPROACH_MAX_DIST and "run" or "walk")
                                selectPostAttackState(id, target, distance)
                            end
                        end
                    elseif BearMod.Brain.isCombat(ai, "RECOVERY") then
                        -- Dedicated post-attack phase (not hit stun or retreat).
                        -- Recovery must not end early just because the target
                        -- moved away; no automatic backstep or early reattack.
                        if now < (ai.untilAt or 0) then
                            bear:stopAllMovementNow()
                            bear:getBehavior():setBlockMovement(true)
                            if not ai.holdVisual or ai.retreatVisual then
                                BearMod.finishAttackAnim(bear, "hold")
                                ai.holdVisual = true
                            end
                        else
                            -- Select locomotion before releasing Hold, using
                            -- the same server-owned visual handoff as attacks.
                            BearMod.finishAttackAnim(bear, "walk")
                            ai.holdVisual = false
                            bear:getBehavior():setBlockMovement(false)
                            selectPostAttackState(id, target, distance)
                        end
                    elseif ai.legacyCombatState == "REASSESS" then
                        -- Compatibility for an existing bear saved/reloaded in
                        -- the removed pause state: resume pursuit immediately.
                        selectPostAttackState(id, target, distance)
                    else
                        setAIState(id, "ROAM", nil)
                    end
                end)
                BearMod.Brain.syncLegacy(ai, bear, now)
                if not ok then print("BearMod aggression error: " .. tostring(err)) end
            end
            -- Send after all movement/turn/attack work for this tick so every
            -- client receives the final authoritative transform and the
            -- matching ordinary locomotion selector.
            BearMod.sendMovementSync(bear, realNow, false)
            BearMod.updateBearWorldFootsteps(bear, BearMod.AI[id], now)
        end
    end
end

if not isClient() then
    if Events.OnWorldSound then
        Events.OnWorldSound.Add(BearMod.Sensing.onWorldSound)
    end
    if Events.OnWeaponSwingHitPoint then
        Events.OnWeaponSwingHitPoint.Add(
            BearMod.Sensing.onWeaponSoundDiagnostic)
    end
    if Events.OnPlayerDeath then
        Events.OnPlayerDeath.Add(BearMod.AttackerMemory.onPlayerDeath)
    end
    -- Reset the one shared pathfinding allowance before any bear asks for a
    -- slice during this simulation tick.
    Events.OnTick.Add(BearMod.PathJobs.beginFrame)
    if not isServer() then
        updateAggression = BearMod.ClientPerf.wrap("BearMod.Behaviour.updateAggression", updateAggression)
        syncLoadedBearRegistry = BearMod.ClientPerf.wrap("BearMod.Behaviour.syncLoadedBearRegistry", syncLoadedBearRegistry)
    end
    Events.OnTick.Add(updateAggression)
    -- Native animals are saved by the game, but Lua tables are not.  A
    -- throttled second handler restores loaded bears without resetting bears
    -- that are already under AI control.
    Events.OnTick.Add(syncLoadedBearRegistry)
end

BearMod.NaturalSpawn = BearMod.NaturalSpawn or {}
BearMod.HuntingPressure = BearMod.HuntingPressure or { fallback = {} }

function BearMod.HuntingPressure.store()
    local store
    pcall(function()
        if ModData and ModData.getOrCreate then
            store = ModData.getOrCreate("CrazyBearHuntingPressure")
        end
    end)
    return store or BearMod.HuntingPressure.fallback
end

function BearMod.HuntingPressure.keyAt(x, y)
    return tostring(math.floor((tonumber(x) or 0) / 100)) .. ":"
        .. tostring(math.floor((tonumber(y) or 0) / 100))
end

function BearMod.HuntingPressure.addKill(bear)
    if not bear then return false end
    local data = bear:getModData()
    local maximum = tonumber(data.BearModMaxHealth) or 1
    local gunDamage = tonumber(data.BearModGunDamage) or 0
    local start = tonumber(data.BearModGunWindowStartHours)
    local nowHours = BearMod.Health.worldAgeHours()
    if not start or nowHours - start > 6 or gunDamage < maximum * 0.30 then
        return false
    end
    local key = BearMod.HuntingPressure.keyAt(bear:getX(), bear:getY())
    local store = BearMod.HuntingPressure.store()
    local previous = store[key]
    store[key] = {
        value = math.min(30, (type(previous) == "table"
            and tonumber(previous.value) or 0) + 12),
        updatedAt = nowHours,
    }
    pcall(function()
        if ModData and ModData.transmit then
            ModData.transmit("CrazyBearHuntingPressure")
        end
    end)
    if DEBUG_HEALTH then
        print(string.format(
            "BMHUNT pressure_add key=%s gun=%.2f/%.2f value=%.2f",
            key, gunDamage, maximum, store[key].value))
    end
    return true
end

function BearMod.HuntingPressure.bonusAt(x, y)
    local store = BearMod.HuntingPressure.store()
    local key = BearMod.HuntingPressure.keyAt(x, y)
    local entry = store[key]
    if type(entry) ~= "table" then return 0 end
    local age = math.max(0, BearMod.Health.worldAgeHours()
        - (tonumber(entry.updatedAt) or 0))
    local bonus = math.max(0, (tonumber(entry.value) or 0) - age / 6)
    if bonus <= 0 then store[key] = nil end
    return bonus
end

function BearMod.NaturalSpawn.players()
    local result = {}
    local online = getOnlinePlayers and getOnlinePlayers()
    if online then
        for i = 0, online:size() - 1 do
            local player = online:get(i)
            if player and not player:isDead() then result[#result + 1] = player end
        end
    end
    if #result == 0 then
        local player = getPlayer and getPlayer()
        if player and not player:isDead() then result[1] = player end
    end
    return result
end

function BearMod.NaturalSpawn.square(players, anchor)
    local cell = getCell()
    if not cell or not anchor then return nil end
    for _ = 1, 32 do
        -- [KentuckyExpress] 60-80 tiles from the anchor, same band as wolves
        -- and infected encounters.
        local dx, dy = ZombRand(-80, 81), ZombRand(-80, 81)
        local distanceSq = dx * dx + dy * dy
        if distanceSq >= 60 * 60 and distanceSq <= 80 * 80 then
            local x = math.floor(anchor:getX()) + dx
            local y = math.floor(anchor:getY()) + dy
            local square = cell:getGridSquare(x, y, 0)
            if square and not BearMod.SpawnWard.protected(x + 0.5, y + 0.5, 0, "natural")
                    and not square:isWaterSquare()
                    and not BearMod.Navigation.squareCenterBlocked(square)
                    and not BearMod.Navigation.footprintBlocked(
                        x + 0.5, y + 0.5, 0) then
                local room, zoneType
                pcall(function()
                    room = square:getRoom()
                    local zone = square:getZone()
                    zoneType = zone and zone:getType() or nil
                end)
                local indexed = BearMod.WorldForest.inIndexedBounds(
                    x + 0.5, y + 0.5)
                local forest
                if indexed then
                    forest = BearMod.WorldForest.contains(x + 0.5, y + 0.5)
                else
                    forest = zoneType and string.lower(zoneType):find(
                        "forest", 1, true) ~= nil
                end
                local habitat = indexed
                    and BearMod.WorldForest.validateDestination(
                        x + 0.5, y + 0.5, 0, BearMod.Clock.now())
                    or BearMod.Habitat.inspectAt(x + 0.5, y + 0.5, 0)
                if not room and forest and habitat.valid then
                    local hidden = true
                    for i = 1, #players do
                        local player = players[i]
                        local pdx = player:getX() - (x + 0.5)
                        local pdy = player:getY() - (y + 0.5)
                        -- IsoGridSquare:isCanSee() takes a local player index,
                        -- not an IsoPlayer, and those client visibility flags
                        -- are not authoritative on a dedicated server anyway.
                        -- A conservative distance gate is deterministic in SP
                        -- and MP and keeps the spawn beyond the normal screen.
                        if pdx * pdx + pdy * pdy < 60 * 60 then
                            hidden = false
                            break
                        end
                    end
                    if hidden then
                        BearMod.SpawnWard.flushAudit("natural", true)
                        return square
                    end
                end
            end
        end
    end
    BearMod.SpawnWard.flushAudit("natural", true)
    return nil
end

-- Read-only snapshot at the hourly spawn check; square presence is not proof
-- that the corresponding terrain tile is currently loaded.
function BearMod.NaturalSpawn.countsActive(bear)
    if not bear or not bear:getSquare() or bear:isDead() then return false end
    if not isServer() then return true end
    local cell=getCell()
    local sq=cell and cell:getGridSquare(math.floor(bear:getX()),math.floor(bear:getY()),math.floor(bear:getZ()))
    return sq~=nil and sq:getChunk()~=nil and cell:getObjectList():contains(bear)
end

function BearMod.NaturalSpawn.logLimitSnapshot(players, anchor)
    if not DEBUG_AI_STATE then return end
    local count, registered, nearby = 0, 0, false
    for id, bear in pairs(BearMod.Bears) do
        registered = registered + 1
        local square = bear and bear:getSquare()
        local dead = bear and bear:isDead()
        local counted = BearMod.NaturalSpawn.countsActive(bear)
        if counted then count = count + 1 end
        local distances = {}
        if bear then
            for i = 1, #players do
                local dx, dy = bear:getX()-players[i]:getX(), bear:getY()-players[i]:getY()
                local distance = math.sqrt(dx*dx+dy*dy)
                distances[#distances+1] = string.format("%s:%.1f", tostring(players[i]:getOnlineID()), distance)
                if counted and distance <= 100 and (not isServer() or players[i] == anchor) then nearby = true end
            end
        end
        local cell = getCell()
        local terrain = bear and cell and cell:getGridSquare(
            math.floor(bear:getX()), math.floor(bear:getY()), math.floor(bear:getZ()))
        print(string.format("BMSPAWNLIMIT v=1 phase=bear id=%s squarePresent=%s dead=%s counted=%s terrainLoaded=%s pos=%s,%s playerDistances={%s}",
            tostring(id), tostring(square~=nil), tostring(dead), tostring(counted), tostring(terrain~=nil),
            tostring(bear and bear:getX()), tostring(bear and bear:getY()), table.concat(distances,",")))
    end
    local cap = math.max(1, #players*2)
    print("BMSPAWNLIMIT v=2 phase=scope nearbyScope=" .. (isServer() and "anchor" or "all_players")
        .. " anchor=" .. tostring(anchor and anchor:getOnlineID()))
    print(string.format("BMSPAWNLIMIT v=1 phase=summary worldHours=%.3f players=%d registered=%d squareAliveCount=%d cap=%d nearby100=%s capReached=%s reason=%s",
        BearMod.Clock.worldAgeHours(), #players, registered, count, cap, tostring(nearby), tostring(count>=cap),
        #players==0 and "no_players" or nearby and "nearby_bear" or count>=cap and "count_cap" or "allowed"))
end

function BearMod.NaturalSpawn.blocked(players, anchor)
    local loadedBearCount = 0
    for _, bear in pairs(BearMod.Bears) do
        if BearMod.NaturalSpawn.countsActive(bear) then
            loadedBearCount = loadedBearCount + 1
            for i = 1, #players do
                local dx = bear:getX() - players[i]:getX()
                local dy = bear:getY() - players[i]:getY()
                if (not isServer() or players[i] == anchor)
                        and dx * dx + dy * dy <= 100 * 100 then return true end
            end
        end
    end
    -- Bound the number of active bears with player count. Native animals are
    -- persistent, so no artificial forest-return/despawn loop is required.
    return loadedBearCount >= math.max(1, #players * 2)
end

function BearMod.tryNaturalSpawn()
    if isClient() or not BearMod.isEnabled() then return end
    if BearMod.Retirement.enabled() and BearMod.Clock.worldAgeHours()
            < (BearMod.Retirement.store().naturalSpawnAfter or 0) then
        if DEBUG_AI_STATE then print("BMSPAWNLIMIT phase=skip reason=retirement_cooldown") end
        return
    end
    local options = SandboxVars and SandboxVars.BearMod
    local players = BearMod.NaturalSpawn.players()
    if #players == 0 then return end
    -- [KentuckyExpress] One roll per player per 10 in-game minutes (was one random
    -- anchor for the whole server). Start from a random player so the
    -- players*2 cap does not always favour the same connection order.
    local start = ZombRand(1, #players + 1)
    for n = 0, #players - 1 do
        local anchor = players[((start - 1 + n) % #players) + 1]
        if not anchor:isInvisible() then
            local ok, err = pcall(BearMod.NaturalSpawn.tryForAnchor, options, players, anchor)
            if not ok then print("BMSPAWN natural_error error=" .. tostring(err)) end
        end
    end
end

function BearMod.NaturalSpawn.tryForAnchor(options, players, anchor)
    -- Diagnostics must not interrupt natural spawning if snapshot APIs fail.
    if DEBUG_AI_STATE then
        local ok, err = pcall(BearMod.NaturalSpawn.logLimitSnapshot, players, anchor)
        if not ok then print("BMSPAWNLIMIT phase=diagnostic_error error=" .. tostring(err)) end
    end
    if BearMod.NaturalSpawn.blocked(players, anchor) then return end
    local baseChance = tonumber(options and options.SpawnRate) or 8
    local pressureBonus = BearMod.HuntingPressure.bonusAt(
        anchor:getX(), anchor:getY())
    -- [KentuckyExpress] SpawnRate stays a per-hour percentage; the roll runs
    -- every 10 in-game minutes, so each roll uses a sixth of it.
    local chance = math.max(0, math.min(100, baseChance + pressureBonus)) / 6
    if chance <= 0 or ZombRandFloat(0, 100) >= chance then
        if DEBUG_AI_STATE then print("BMSPAWNLIMIT phase=skip reason=chance chance=" .. tostring(chance)) end
        return
    end
    local square = BearMod.NaturalSpawn.square(players, anchor)
    if not square then
        if DEBUG_AI_STATE then print("BMSPAWN natural_skipped reason=no_forest_square") end
        return
    end
    -- [KentuckyExpress] Terrain acceptance roll for the chosen square, shared
    -- with wolves, infected animals, moose and wild boar.
    local zoneOk, zoneWeight, zoneRoll = KEWildlife.zoneAccept(square:getX(), square:getY(), 0)
    if not zoneOk then
        print(string.format("BMSPAWN natural_skipped reason=zone weight=%.1f roll=%.1f", zoneWeight, zoneRoll))
        return
    end

    local def = AnimalDefinitions and AnimalDefinitions.getDef
        and AnimalDefinitions.getDef("bearmale")
    if not def then
        print("BMSPAWN natural_rejected reason=missing_definition")
        return
    end
    local breed = def:getBreedByName("brown") or def:getRandomBreed()
    local x, y = square:getX() + 0.5, square:getY() + 0.5
    local bear = addAnimal(getCell(), x, y, 0, "bearmale", breed, false)
    if not bear then
        print("BMSPAWN natural_rejected reason=addAnimal_nil")
        return
    end
    bear:randomizeAge()
    -- Bear37 uses the stable non-wild native action setup while BearMod owns
    -- all actual wilderness behaviour and movement.
    bear:setWild(false)
    bear:getModData().BearModNaturalSpawn = true
    bear:addToWorld()
    BearMod.registerBear(bear)
    print(string.format(
        "BMSPAWN natural_success id=%s anchor=%s base=%.2f pressure=%.2f chance=%.2f zone=%s pos=%.1f,%.1f,0",
        tostring(bear:getAnimalID()), tostring(anchor:getUsername()), baseChance, pressureBonus, chance,
        tostring(square:getZone() and square:getZone():getType() or "none"),
        x, y))
end

if not isClient() and Events.EveryHours then
    Events.EveryTenMinutes.Add(BearMod.tryNaturalSpawn)
end

function BearMod.spawnTestBear(player, args)
    if not args or args.x == nil or args.y == nil or args.z == nil then
        print("BMSPAWN rejected reason=missing_args")
        return
    end
    local x, y, z = tonumber(args.x), tonumber(args.y), tonumber(args.z)
    print(string.format(
        "BMSPAWN server_receive x=%s y=%s z=%s hungry=%s",
        tostring(x), tostring(y), tostring(z), tostring(args.hungry == true)))
    if not x or not y or not z then
        print("BMSPAWN rejected reason=invalid_coordinates")
        return
    end
    local def = AnimalDefinitions and AnimalDefinitions.getDef and AnimalDefinitions.getDef("bearmale")
    local cell = getCell()
    local square = cell and cell:getGridSquare(x, y, z)
    if not def then
        print("BMSPAWN rejected reason=missing_definition")
        return
    end
    if not square then
        print("BMSPAWN rejected reason=unloaded_square")
        return
    end
    if square:isWaterSquare() then
        print("BMSPAWN rejected reason=water_square")
        return
    end
    local breed = def:getBreedByName("brown") or def:getRandomBreed()
    local bear = addAnimal(cell, x, y, z, "bearmale", breed, false)
    if bear then
        bear:randomizeAge()
        bear:setWild(false)
        bear:addToWorld()
        BearMod.registerBear(bear)
        print("BMSPAWN success id=" .. tostring(bear:getAnimalID()))
        if args.hungry then
            -- Use the native animal stat; the helper also refreshes the
            -- BearModHunger compatibility mirror without adding an upvalue.
            BearMod.setHungerPercent(bear, 100)

            local id = bear:getAnimalID()
            local ai = BearMod.AI[id]
            if ai then
                ai.nextFoodScanAt = 0
            end
        end
    else
        print("BMSPAWN rejected reason=addAnimal_nil")
    end
end

-- [KentuckyExpress] Admin bear removal from the shared admin menu
-- (Admin -> Wildlife -> Bear). radius=nil removes every loaded bear; otherwise
-- bears on the same floor within radius tiles of (x, y). The retirement record
-- is closed first so a removed bear never returns as a revenge/retired bear.
local function adminRemoveBears(player, args)
    args = args or {}
    local radius = tonumber(args.radius)
    local cx = tonumber(args.x) or (player and player:getX()) or 0
    local cy = tonumber(args.y) or (player and player:getY()) or 0
    local cz = math.floor(tonumber(args.z) or (player and player:getZ()) or 0)
    local targets = {}
    local animals = getCell() and getCell():getObjectListForLua()
    if animals then
        for i = 0, animals:size() - 1 do
            local animal = animals:get(i)
            if instanceof(animal, "IsoAnimal") then
                local animalType = animal:getAnimalType()
                if animalType == "bearmale" or animalType == "bearfemale" or animalType == "bearcub" then
                    local keep = true
                    if radius then
                        local dx, dy = animal:getX() - cx, animal:getY() - cy
                        keep = math.floor(animal:getZ()) == cz and dx * dx + dy * dy <= radius * radius
                    end
                    if keep then targets[#targets + 1] = animal end
                end
            end
        end
    end
    local removed = 0
    local retirement = BearMod.Retirement
    for i = 1, #targets do
        local bear = targets[i]
        local ok, err = pcall(function()
            local token = bear:getModData().BearModRetirementToken
            if token and retirement and retirement.store then
                local record = retirement.store().records[token]
                if record then record.phase = "retired"; record.data = nil end
                if retirement.refs then retirement.refs[token] = nil end
                if retirement.runtime then retirement.runtime[token] = nil end
            end
            BearMod.unregisterBear(bear, "admin_remove")
            bear:remove()
        end)
        if ok then removed = removed + 1 else print("BMADMIN remove_failed err=" .. tostring(err)) end
    end
    print(string.format("BMADMIN remove_bears radius=%s center=%.0f,%.0f,%d found=%d removed=%d",
        tostring(radius), cx, cy, cz, #targets, removed))
    KEWildlife.adminNotify(player, "IGUI_KEWildlife_BearsRemoved", removed)
end

local function isAdminCommandPlayer(player)
    if not isServer() then return true end
    local accessLevel = ""
    if player and player.getAccessLevel then
        local ok, value = pcall(function() return player:getAccessLevel() end)
        if ok then accessLevel = string.lower(tostring(value or "")) end
    end
    return accessLevel == "admin"
end

function BearMod.onClientCommand(module, command, player, args)
    if module == "BearMod" and command == "adminRemove" then
        if not isAdminCommandPlayer(player) then
            print("BMADMIN remove_rejected reason=admin_required")
            return
        end
        adminRemoveBears(player, args)
        return
    end
    if module ~= "BearMod" or command ~= "spawnTest" then return end
    if not BearMod.isTestSpawnEnabled() then
        if BearMod.isDebug("SPAWN") then
            print("BMSPAWN rejected reason=disabled")
        end
        return
    end
    if isServer() then
        local accessLevel = ""
        if player and player.getAccessLevel then
            local ok, value = pcall(function()
                return player:getAccessLevel()
            end)
            if ok then accessLevel = string.lower(tostring(value or "")) end
        end
        if accessLevel ~= "admin" then
            if BearMod.isDebug("SPAWN") then
                print("BMSPAWN rejected reason=admin_required")
            end
            return
        end
    end
    BearMod.spawnTestBear(player, args)
end

if not isClient() then
    Events.OnClientCommand.Add(BearMod.onClientCommand)
end


