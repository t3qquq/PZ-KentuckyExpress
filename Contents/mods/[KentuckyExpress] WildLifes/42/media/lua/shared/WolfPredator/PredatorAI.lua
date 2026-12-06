require "WolfPredator/Config"
require "WolfPredator/Terrain"
require "KentuckyExpress_Wildlife" -- [KentuckyExpress] shared log switch

WolfPredatorAI = WolfPredatorAI or {}

WolfPredatorAI.config = {
    authorityStepMs = 50,
    wolfRegistryRefreshMs = 500,
    idleUpdateMs = 250,
    activeUpdateMs = 100,
    denseSyncIntervalMs = 200,
    detectionRadius = 20.0,
    pursuitRadius = 6.0,
    leashRadius = 26.0,
    strikeDist = 0.85, -- bite/contact range; pursuit starts at pursuitRadius.
    strikeCooldownMs = 1450,
    attackAnimMs = 1200,
    attackWindupMs = 650,
    repathMs = 450,
    stallRepathMs = 900,
    stallEps = 0.025,
    -- Raccoon animal locomotion uses this animation/root-motion scalar. Keep
    -- it modest by default: high values make a server-authoritative animal
    -- cover too much distance between client replication updates.
    runAnimSpeed = 1.35,
    damageHealth = 8.0,
    biteMissChance = 75.0,
    biteWoundChance = 45.0,
    deepWoundChance = 10.0,
    lacerationWoundChance = 20.0,
    wanderRadius = 12.0,
    wanderIntervalMs = 18000,
    animalStressRadius = 12.0,
    animalStressTarget = 75.0,
    animalStressIntervalMs = 5000,
    -- The longest pursuit growl is 4.8 seconds. Leave audible silence between
    -- voices and share one per-wolf timestamp across warning/chase/wind-up so
    -- state transitions cannot stack several growls from the same animal.
    warningGrowlIntervalMs = 14000,
    pursuitGrowlIntervalMs = 12000,
    biteGrowlGuardMs = 5000,
    debug = false,
    enabled = true,
    fleeOnShout = true,
    fleeOnLoudNoise = true,
    loudNoiseMinRadius = 20,
    loudNoiseFleeMs = 9000,
    hornNoiseRadius = 150,
    gunshotWounds = true,
    gunshotWoundSurvivalChance = 65,
    gunshotWoundDurationMs = 70000,
}

WolfPredatorAI.state = WolfPredatorAI.state or {
    lastSummaryTick = 0,
    attackClears = {},
    loudNoiseSources = {},
    hornState = {},
    wolfRuntime = {},
    shoutCooldowns = {},
    pendingImpactChecks = {},
}
-- Safe if a Lua reload retains the table created by an older build.
WolfPredatorAI.state.loudNoiseSources = WolfPredatorAI.state.loudNoiseSources or {}
WolfPredatorAI.state.hornState = WolfPredatorAI.state.hornState or {}
WolfPredatorAI.state.wolfRuntime = WolfPredatorAI.state.wolfRuntime or {}
WolfPredatorAI.state.shoutCooldowns = WolfPredatorAI.state.shoutCooldowns or {}
WolfPredatorAI.state.pendingImpactChecks = WolfPredatorAI.state.pendingImpactChecks or {}
WolfPredatorAI.state.cachedWolves = WolfPredatorAI.state.cachedWolves or {}
WolfPredatorAI.state.simulationClockMs = WolfPredatorAI.state.simulationClockMs or 0

function WolfPredatorAI.applySandbox()
    if WolfPredatorConfig and WolfPredatorConfig.bool then
        WolfPredatorAI.config.enabled = WolfPredatorConfig.bool("Enabled", true)
        WolfPredatorAI.config.debug = KEWildlife.logsEnabled() -- [KentuckyExpress] shared switch
        WolfPredatorAI.config.detectionRadius = WolfPredatorConfig.number(
            "DetectionRadius", WolfPredatorConfig.number("AggroRadius", 20.0))
        WolfPredatorAI.config.pursuitRadius = WolfPredatorConfig.number("PursuitRadius", 6.0)
        -- A player cannot enter pursuit range before the wolf can detect them.
        -- Sandbox sliders cannot express this cross-field constraint, so clamp
        -- invalid server configs instead of silently producing sentry behavior.
        if WolfPredatorAI.config.pursuitRadius > WolfPredatorAI.config.detectionRadius then
            WolfPredatorAI.config.pursuitRadius = WolfPredatorAI.config.detectionRadius
            WolfPredatorAI.log("CONFIG_CLAMP PursuitRadius limited to DetectionRadius=" .. tostring(WolfPredatorAI.config.detectionRadius))
        end
        WolfPredatorAI.config.leashRadius = math.max(
            WolfPredatorAI.config.pursuitRadius,
            WolfPredatorConfig.number("LeashRadius", 26.0))
        WolfPredatorAI.config.runAnimSpeed = math.max(0.50, math.min(2.60,
            WolfPredatorConfig.number("PursuitSpeed", 1.35)))
        WolfPredatorAI.config.strikeDist = WolfPredatorConfig.number("AttackRange", 0.85)
        WolfPredatorAI.config.strikeCooldownMs = WolfPredatorConfig.integer("AttackCooldownMs", 1450)
        WolfPredatorAI.config.attackWindupMs = math.max(0, math.min(1000,
            WolfPredatorConfig.integer("AttackWindupMs", 650)))
        WolfPredatorAI.config.damageHealth = WolfPredatorConfig.number("BiteDamage", 8.0)
        WolfPredatorAI.config.biteMissChance = math.max(0, math.min(100,
            WolfPredatorConfig.number("BiteMissChance", 75.0)))
        WolfPredatorAI.config.biteWoundChance = math.max(0, math.min(100,
            WolfPredatorConfig.number("BiteWoundChance", 45.0)))
        WolfPredatorAI.config.deepWoundChance = math.max(0, math.min(100,
            WolfPredatorConfig.number("DeepWoundChance", 10.0)))
        WolfPredatorAI.config.lacerationWoundChance = math.max(0, math.min(100,
            WolfPredatorConfig.number("LacerationWoundChance", 20.0)))
        local woundTotal = WolfPredatorAI.config.biteWoundChance
            + WolfPredatorAI.config.deepWoundChance
            + WolfPredatorAI.config.lacerationWoundChance
        if woundTotal > 100 then
            local scale = 100 / woundTotal
            WolfPredatorAI.config.biteWoundChance = WolfPredatorAI.config.biteWoundChance * scale
            WolfPredatorAI.config.deepWoundChance = WolfPredatorAI.config.deepWoundChance * scale
            WolfPredatorAI.config.lacerationWoundChance = WolfPredatorAI.config.lacerationWoundChance * scale
        end
        WolfPredatorAI.config.fleeOnShout = WolfPredatorConfig.bool("FleeOnShout", true)
        WolfPredatorAI.config.fleeOnLoudNoise = WolfPredatorConfig.bool("FleeOnLoudNoise", true)
        WolfPredatorAI.config.loudNoiseMinRadius = math.max(1, math.min(200, WolfPredatorConfig.integer("LoudNoiseMinRadius", 20)))
        WolfPredatorAI.config.loudNoiseFleeMs = math.max(1000, math.min(60000, WolfPredatorConfig.integer("LoudNoiseFleeSeconds", 9) * 1000))
        WolfPredatorAI.config.gunshotWounds = WolfPredatorConfig.bool("GunshotWounds", true)
        WolfPredatorAI.config.gunshotWoundSurvivalChance = math.max(0, math.min(100, WolfPredatorConfig.integer("GunshotWoundSurvivalChance", 65)))
        WolfPredatorAI.config.gunshotWoundDurationMs = math.max(10000, math.min(300000, WolfPredatorConfig.integer("GunshotWoundDurationSeconds", 70) * 1000))
        WolfPredatorAI.config.wanderRadius = WolfPredatorConfig.number("WanderRadius", 12.0)
        WolfPredatorAI.config.wanderIntervalMs = WolfPredatorConfig.integer("WanderIntervalSeconds", 18) * 1000
        WolfPredatorAI.config.animalStressRadius = WolfPredatorConfig.number("AnimalStressRadius", 12.0)
        WolfPredatorAI.config.animalStressTarget = WolfPredatorConfig.number("AnimalStressTarget", 75.0)
        WolfPredatorAI.config.animalStressIntervalMs = WolfPredatorConfig.integer("AnimalStressIntervalSeconds", 5) * 1000
    end
    local sig = table.concat({
        "enabled=" .. tostring(WolfPredatorAI.config.enabled),
        "detect=" .. tostring(WolfPredatorAI.config.detectionRadius),
        "pursuit=" .. tostring(WolfPredatorAI.config.pursuitRadius),
        "leash=" .. tostring(WolfPredatorAI.config.leashRadius),
        "pursuitSpeed=" .. tostring(WolfPredatorAI.config.runAnimSpeed),
        "attack=" .. tostring(WolfPredatorAI.config.strikeDist),
        "cooldown=" .. tostring(WolfPredatorAI.config.strikeCooldownMs),
        "windup=" .. tostring(WolfPredatorAI.config.attackWindupMs),
        "damage=" .. tostring(WolfPredatorAI.config.damageHealth),
        "miss=" .. tostring(WolfPredatorAI.config.biteMissChance),
        "wounds=" .. string.format("%.1f/%.1f/%.1f",
            WolfPredatorAI.config.biteWoundChance,
            WolfPredatorAI.config.deepWoundChance,
            WolfPredatorAI.config.lacerationWoundChance),
        "fleeOnShout=" .. tostring(WolfPredatorAI.config.fleeOnShout),
        "fleeOnLoudNoise=" .. tostring(WolfPredatorAI.config.fleeOnLoudNoise) .. "@" .. tostring(WolfPredatorAI.config.loudNoiseMinRadius),
        "wander=" .. tostring(WolfPredatorAI.config.wanderRadius) .. "/" .. tostring(math.floor((WolfPredatorAI.config.wanderIntervalMs or 0) / 1000)) .. "s",
        "animalStress=" .. tostring(WolfPredatorAI.config.animalStressRadius) .. "->" .. tostring(WolfPredatorAI.config.animalStressTarget),
    }, " ")
    if WolfPredatorAI.state and WolfPredatorAI.state.lastConfigSig ~= sig then
        WolfPredatorAI.state.lastConfigSig = sig
        WolfPredatorAI.log("AI config " .. sig)
    end
end

function WolfPredatorAI.nowMs()
    if getTimestampMs then return getTimestampMs() end
    if getTimestamp then return getTimestamp() * 1000 end
    return 0
end

function WolfPredatorAI.simulationNowMs()
    return WolfPredatorAI.state.simulationClockMs or 0
end

function WolfPredatorAI.advanceSimulationClock()
    local deltaSeconds = 0
    local ok = pcall(function()
        local gameTime = getGameTime and getGameTime() or nil
        if gameTime and gameTime:getMultiplier() > 0 then
            deltaSeconds = gameTime:getRealworldSecondsSinceLastUpdate()
        end
    end)
    if ok and deltaSeconds and deltaSeconds > 0 then
        -- Bound pathological debugger/server stalls while still tracking real
        -- simulation updates independently from wall-clock epoch.
        WolfPredatorAI.state.simulationClockMs = WolfPredatorAI.simulationNowMs()
            + math.min(5000, deltaSeconds * 1000)
    end
    return WolfPredatorAI.simulationNowMs()
end

function WolfPredatorAI.log(msg)
    if WolfPredatorAI.config.debug then print("[WolfPredator] " .. tostring(msg)) end
end

-- Only territory anchors and the deliberate gunshot-wound model belong in
-- animal modData. Movement, targets, cooldowns and network throttles are
-- process-local state; persisting wall-clock deadlines makes save/reload and
-- clock changes behave unpredictably.
local transientModDataKeys = {
    "wpFleeUntilMs", "wpFleeX", "wpFleeY", "wpFleeZ", "wpFleePathMs",
    "wpPathX", "wpPathY", "wpPathZ", "wpPathMs", "wpLastX", "wpLastY",
    "wpStallMs", "wpWanderX", "wpWanderY", "wpWanderZ", "wpWanderPathMs",
    "wpNextWanderMs", "wpDenseSyncMs", "wpDenseLastX", "wpDenseLastY",
    "wpDenseSendCount", "wpLastDenseLogMs", "wpPrevDenseLogMs",
    "wpNextHitMs", "wpBiteContactLatched", "wpBiteEpisode",
    "wpLastBiteSuppressLogMs", "wpNextAnimalStressMs", "wpLastAnimalStressLogMs",
    "wpLastIgnoredTargetLogMs", "wpLastChaseStateLogMs", "wpLastWanderLogMs",
    "wpLastGrowlMs", "wpLastWarningGrowlMs",
}

function WolfPredatorAI.runtimeFor(wolf)
    local runtime = WolfPredatorAI.state.wolfRuntime[wolf]
    if runtime then return runtime end
    runtime = {
        mode = "patrol",
        hitCooldowns = {},
        nextUpdateMs = WolfPredatorAI.nowMs()
            + ZombRand(math.max(1, WolfPredatorAI.config.idleUpdateMs or 250)),
    }
    WolfPredatorAI.state.wolfRuntime[wolf] = runtime
    local data = wolf and wolf:getModData() or nil
    if data then
        for i = 1, #transientModDataKeys do data[transientModDataKeys[i]] = nil end
    end
    return runtime
end

function WolfPredatorAI.pruneRuntime(liveWolves)
    for wolf in pairs(WolfPredatorAI.state.wolfRuntime) do
        if not liveWolves[wolf] then
            WolfPredatorAI.state.wolfRuntime[wolf] = nil
            WolfPredatorAI.state.attackClears[wolf] = nil
        end
    end
end

function WolfPredatorAI.dist2D(a, b)
    local dx = a:getX() - b:getX()
    local dy = a:getY() - b:getY()
    return math.sqrt(dx * dx + dy * dy)
end

function WolfPredatorAI.playerKey(player)
    local key = nil
    pcall(function() key = "oid:" .. tostring(player:getOnlineID()) end)
    if not key or key == "oid:nil" then pcall(function() key = "user:" .. tostring(player:getUsername()) end) end
    if not key or key == "user:nil" then pcall(function() key = "pn:" .. tostring(player:getPlayerNum()) end) end
    return key or tostring(player)
end

function WolfPredatorAI.playerFlags(player)
    local flags = {}
    local function add(name, fn)
        local ok, val = pcall(fn)
        if ok and val then flags[#flags + 1] = name end
    end
    add("god", function() return player:isGodMod() end)
    add("healthCheat", function() return player:isHealthCheat() end)
    add("invincible", function() return player:isInvincible() end)
    add("invisible", function() return player:isInvisible() end)
    add("ghost", function() return player:isGhostMode() end)
    add("zombiesDontAttack", function() return player:isZombiesDontAttack() end)
    if #flags == 0 then return "none" end
    return table.concat(flags, ",")
end

function WolfPredatorAI.hasBiteContact(wolf, target)
    if not wolf or not target then return false, 999, "nil" end
    local eligible = false
    local eligibleOk = pcall(function()
        eligible = not target:isDead() and target:getVehicle() == nil
    end)
    if not eligibleOk or not eligible then return false, 999, "invalid-target" end
    local dist = 999
    local distOk = pcall(function() dist = WolfPredatorAI.dist2D(wolf, target) end)
    if not distOk then return false, dist, "distance-error" end
    if dist > WolfPredatorAI.config.strikeDist then return false, dist, "range" end
    local wz, tz = nil, nil
    local zOk = pcall(function()
        wz = math.floor(wolf:getZ())
        tz = math.floor(target:getZ())
    end)
    if not zOk or wz == nil or tz == nil then return false, dist, "z-error" end
    if wz ~= tz then return false, dist, "z" end
    local dx, dy = 999, 999
    local tileOk = pcall(function()
        dx = math.abs(math.floor(wolf:getX()) - math.floor(target:getX()))
        dy = math.abs(math.floor(wolf:getY()) - math.floor(target:getY()))
    end)
    if not tileOk then return false, dist, "tile-error" end
    if dx > 1 or dy > 1 then return false, dist, "tile-gap" end
    -- Adjacent tiles can still be separated by a wall, door, or window. Vanilla
    -- interaction code uses isBlockedTo() for this same boundary.
    local clear = false
    local boundaryOk = pcall(function()
        local wolfSquare, targetSquare = wolf:getSquare(), target:getSquare()
        if wolfSquare and targetSquare then
            clear = not wolfSquare:isBlockedTo(targetSquare)
        end
    end)
    if not boundaryOk then return false, dist, "boundary-error" end
    if not clear then return false, dist, "blocked" end
    return true, dist, "contact"
end

function WolfPredatorAI.isWolf(animal)
    if not animal then return false end
    if instanceof and not instanceof(animal, "IsoAnimal") then return false end
    local t = animal:getAnimalType()
    return t == "malewolf" or t == "femalewolf" or t == "wolfpup"
end

function WolfPredatorAI.isPlayerIgnored(player)
    if not player then return true, "nil" end
    local reasons = {}
    local function add(name, fn)
        local ok, val = pcall(fn)
        if ok and val then reasons[#reasons + 1] = name end
    end
    add("dead", function() return player:isDead() end)
    add("invisible", function() return player:isInvisible() end)
    add("ghost", function() return player:isGhostMode() end)
    -- God mode / health cheat / invincible players stay valid targets so
    -- admins can test wolf attacks. The admin power "Zombies don't attack"
    -- (CheatType.ZOMBIES_DONT_ATTACK, synced to the server) is the opt-out.
    add("zombiesDontAttack", function() return player:isZombiesDontAttack() end)
    add("vehicle", function() return player:getVehicle() ~= nil end)
    if #reasons > 0 then return true, table.concat(reasons, ",") end
    return false, "none"
end

function WolfPredatorAI.noteIgnoredTarget(wolf, player, reason)
    if not wolf then return end
    local runtime = WolfPredatorAI.runtimeFor(wolf)
    local now = WolfPredatorAI.nowMs()
    if runtime.lastIgnoredTargetLogMs and now - runtime.lastIgnoredTargetLogMs < 6000 then return end
    runtime.lastIgnoredTargetLogMs = now
    local name = "player"
    pcall(function() name = player:getUsername() end)
    WolfPredatorAI.log("target ignored player=" .. tostring(name) .. " reason=" .. tostring(reason))
end

function WolfPredatorAI.getActivePlayers()
    local result = {}
    if getOnlinePlayers then
        local online = getOnlinePlayers()
        if online and online:size() > 0 then
            for i = 0, online:size() - 1 do
                local p = online:get(i)
                local ignored = true
                pcall(function() ignored = WolfPredatorAI.isPlayerIgnored(p) end)
                if p and not ignored then result[#result + 1] = p end
            end
            return result
        end
    end
    if IsoPlayer and IsoPlayer.getPlayers then
        local players = IsoPlayer.getPlayers()
        if players then
            for i = 0, players:size() - 1 do
                local p = players:get(i)
                local ignored = true
                pcall(function() ignored = WolfPredatorAI.isPlayerIgnored(p) end)
                if p and not ignored then result[#result + 1] = p end
            end
        end
    end
    if #result == 0 and getPlayer then
        local p = getPlayer()
        local ignored = true
        pcall(function() ignored = WolfPredatorAI.isPlayerIgnored(p) end)
        if p and not ignored then result[#result + 1] = p end
    end
    return result
end

function WolfPredatorAI.getAllWolves()
    local wolves = {}
    local cell = getCell()
    if not cell then return wolves end
    local list = nil
    pcall(function() list = cell:getAnimals() end)
    if not list then return wolves end
    for i = 0, list:size() - 1 do
        local a = list:get(i)
        if WolfPredatorAI.isWolf(a) then
            local dead = false
            local exists = true
            pcall(function() dead = a:isDead() end)
            pcall(function() exists = a:isExistInTheWorld() end)
            if not dead and exists then
                wolves[#wolves + 1] = a
            end
        end
    end
    return wolves
end

function WolfPredatorAI.setAnimVars(wolf, moving, running, attacking, idleSit)
    pcall(function()
        wolf:setVariable("currentAnimalWolf", true)
        wolf:setVariable("bMoving", moving and true or false)
        wolf:setVariable("animalRunning", running and true or false)
        wolf:setVariable("animalSpeed", running and WolfPredatorAI.config.runAnimSpeed or 1.0)
        wolf:setVariable("attack", attacking and true or false)
        -- Quaternius has no compatible sit pose on the raccoon skeleton. Keep
        -- neutral pauses in Rac_Idle01; never select the raccoon's lying pose.
        wolf:setVariable("idleAction", "")
    end)
end

function WolfPredatorAI.markPredator(wolf)
    pcall(function()
        wolf:setDebugStress(0)
        wolf:setAttackedBy(nil)
    end)
    -- Do NOT reset movement animation vars here. The known-good raccoon locomotion pattern keeps the
    -- animal locomotion FSM alive and only changes animalRunning/animalSpeed
    -- when the animal actually starts/stops moving. Resetting bMoving/animalRunning
    -- at the top of every AI pass makes the renderer repeatedly blend out of
    -- Rac_Walk/Rac_Run, which looks like rigid legs and short hop-steps.
end

function WolfPredatorAI.letMove(wolf)
    pcall(function()
        local b = wolf:getBehavior()
        if b then pcall(function() b:setBlockMovement(false) end) end
        pcall(function() wolf:setDeferredMovementEnabled(true) end)
    end)
end

function WolfPredatorAI.holdStill(wolf)
    pcall(function()
        wolf:stopAllMovementNow()
        local b = wolf:getBehavior()
        if b then pcall(function() b:setBlockMovement(true) end) end
    end)
end

function WolfPredatorAI.cancelNativePath(wolf)
    if not wolf then return end
    pcall(function()
        local pathfinder = wolf:getPathFindBehavior2()
        if pathfinder then pathfinder:cancel() end
    end)
    pcall(function() wolf:setPath2(nil) end)
    pcall(function() wolf:setPathing(false) end)
    pcall(function() wolf:setVariable("bPathfind", false) end)
    pcall(function() wolf:stopAllMovementNow() end)
end

function WolfPredatorAI.transition(wolf, runtime, mode, target, reason)
    runtime = runtime or WolfPredatorAI.runtimeFor(wolf)
    if runtime.mode == mode and runtime.target == target then return false end
    local oldMode = runtime.mode or "none"
    WolfPredatorAI.cancelNativePath(wolf)
    if (oldMode == "attack" or oldMode == "windup")
        and mode ~= "attack" and mode ~= "windup"
        and WolfPredatorAI.setAttackAnim then
        WolfPredatorAI.setAttackAnim(wolf, false)
    end
    if oldMode == "windup" and mode ~= "windup" then
        runtime.windupUntilMs, runtime.windupTarget = nil, nil
    end
    runtime.pathX, runtime.pathY, runtime.pathZ, runtime.pathMs = nil, nil, nil, nil
    runtime.lastX, runtime.lastY, runtime.stallMs = nil, nil, nil
    runtime.wanderPathMs = nil
    runtime.mode = mode
    runtime.target = target
    if mode == "attack" or mode == "windup" then
        WolfPredatorAI.holdStill(wolf)
    else
        WolfPredatorAI.letMove(wolf)
    end
    WolfPredatorAI.log("STATE type=" .. tostring(wolf:getAnimalType())
        .. " from=" .. tostring(oldMode) .. " to=" .. tostring(mode)
        .. " reason=" .. tostring(reason or "update"))
    return true
end

function WolfPredatorAI.forcePathfind(wolf)
    pcall(function() wolf:setVariable("bPathfind", true) end)
end

function WolfPredatorAI.pushDenseSync(wolf, mode)
    if not wolf then return end
    -- sendExtraUpdateToClients dereferences GameServer.udpEngine. In pure SP
    -- there is no GameServer, so this must be a dedicated/listen-server-only
    -- packet path; SP already has the authoritative animal locally.
    if not (isServer and isServer()) then return end
    if mode ~= "chase" and mode ~= "flee" then return end
    local runtime = WolfPredatorAI.runtimeFor(wolf)
    local now = WolfPredatorAI.nowMs()
    if runtime.denseBackoffUntilMs and now < runtime.denseBackoffUntilMs then return end
    if runtime.denseSyncMs
        and (now - runtime.denseSyncMs) < (WolfPredatorAI.config.denseSyncIntervalMs or 200) then
        return
    end
    runtime.denseSyncMs = now
    local x, y = nil, nil
    pcall(function() x, y = wolf:getX(), wolf:getY() end)
    if not x or not y then return end
    if not runtime.denseLastX then
        runtime.denseLastX, runtime.denseLastY = x, y
        return
    end
    local moved = math.abs(x - runtime.denseLastX) + math.abs(y - runtime.denseLastY)
    runtime.denseLastX, runtime.denseLastY = x, y
    -- Dense sync only if there is real translation. Sending packets while the
    -- animal is merely running-in-place worsens client prediction.
    if moved < 0.015 then return end
    local sent, err = pcall(function() wolf:sendExtraUpdateToClients() end)
    if sent then
        runtime.denseFailureCount = 0
        runtime.denseBackoffUntilMs = nil
        runtime.denseSendCount = (runtime.denseSendCount or 0) + 1
    else
        runtime.denseFailureCount = math.min(5, (runtime.denseFailureCount or 0) + 1)
        runtime.denseBackoffUntilMs = now
            + math.min(30000, 1000 * (2 ^ (runtime.denseFailureCount - 1)))
        WolfPredatorAI.log("SERVER_SYNC_BACKOFF type=" .. tostring(wolf:getAnimalType())
            .. " failures=" .. tostring(runtime.denseFailureCount)
            .. " error=" .. tostring(err))
    end
    if sent and WolfPredatorAI.config.debug
        and (not runtime.lastDenseLogMs or now - runtime.lastDenseLogMs >= 1000) then
        local count = runtime.denseSendCount or 0
        runtime.denseSendCount = 0
        runtime.lastDenseLogMs = now
        WolfPredatorAI.log("SERVER_SYNC type=" .. tostring(wolf:getAnimalType())
            .. " sends=" .. tostring(count)
            .. " pos=" .. string.format("%.3f,%.3f", x, y)
            .. " delta=" .. string.format("%.3f", moved)
            .. " intervalMs=" .. tostring(math.floor(now - (runtime.prevDenseLogMs or now))))
        runtime.prevDenseLogMs = now
    end
end

function WolfPredatorAI.findNearestPlayer(wolf, players, maxRadius)
    local best, bestD = nil, nil
    players = players or {}
    maxRadius = tonumber(maxRadius) or WolfPredatorAI.config.detectionRadius
    for i = 1, #players do
        local p = players[i]
        -- getActivePlayers() already performed all expensive ignore/admin checks
        -- once for this authority step. Per wolf we only need spatial validity.
        local ok = false
        pcall(function() ok = math.floor(p:getZ()) == math.floor(wolf:getZ()) end)
        if ok then
            local d = nil
            pcall(function() d = WolfPredatorAI.dist2D(wolf, p) end)
            if d and d <= maxRadius and (not bestD or d < bestD) then
                best, bestD = p, d
            end
        end
    end
    return best, bestD
end

function WolfPredatorAI.targetDistance(wolf, target)
    if not wolf or not target then return nil, "nil" end
    local ignored, reason = true, "invalid"
    local checked = pcall(function() ignored, reason = WolfPredatorAI.isPlayerIgnored(target) end)
    if not checked or ignored then return nil, reason end
    local dist = nil
    local ok = pcall(function()
        if math.floor(target:getZ()) == math.floor(wolf:getZ()) then
            dist = WolfPredatorAI.dist2D(wolf, target)
        end
    end)
    if not ok or dist == nil then return nil, "different-z" end
    return dist, "valid"
end

function WolfPredatorAI.emitLocalSound(wolf, sound)
    pcall(function()
        local em = wolf:getEmitter()
        if em then
            local ok = pcall(function() em:playSoundImpl(sound, nil) end)
            if not ok then pcall(function() em:playSound(sound) end) end
        else
            pcall(function() wolf:playSound(sound) end)
        end
    end)
end

function WolfPredatorAI.emitSound(wolf, sound, reason)
    -- Vanilla B42 exposes a player-targeted sendServerCommand overload. Use it
    -- so clients outside the audible radius never receive the command.
    local id, x, y, z = nil, nil, nil, nil
    pcall(function()
        id = wolf:getOnlineID()
        x, y, z = wolf:getX(), wolf:getY(), wolf:getZ()
    end)
    if isServer and isServer() and id then
        local args = { id = id, sound = sound, x = x, y = y, z = z, reason = reason }
        local ranges = {
            WolfPredator_Growl = 22.0, WolfPredator_Call = 38.0,
            WolfPredator_Pain = 32.0, WolfPredator_Death = 32.0, ZombieBite = 22.0,
        }
        local maxDistance = ranges[sound] or 32.0
        local online = getOnlinePlayers and getOnlinePlayers() or nil
        if online then
            for i = 0, online:size() - 1 do
                local player = online:get(i)
                local inRange = false
                pcall(function()
                    local dx = x - player:getX()
                    local dy = y - player:getY()
                    local dz = (z or 0) - player:getZ()
                    inRange = math.sqrt(dx * dx + dy * dy + dz * dz) <= maxDistance
                end)
                if inRange then
                    pcall(function()
                        sendServerCommand(player, "WolfPredator", "sound", args)
                    end)
                end
            end
        end
    else
        WolfPredatorAI.emitLocalSound(wolf, sound)
    end
end

function WolfPredatorAI.tryEmitGrowl(wolf, runtime, reason, minGapMs, now)
    if not wolf then return false end
    runtime = runtime or WolfPredatorAI.runtimeFor(wolf)
    now = now or WolfPredatorAI.nowMs()
    minGapMs = math.max(0, tonumber(minGapMs) or 0)
    if runtime.lastGrowlMs and now - runtime.lastGrowlMs < minGapMs then
        return false
    end
    runtime.lastGrowlMs = now
    WolfPredatorAI.emitSound(wolf, "WolfPredator_Growl", reason)
    return true
end

function WolfPredatorAI.setAttackAnim(wolf, on)
    local runtime = WolfPredatorAI.runtimeFor(wolf)
    on = on and true or false
    if runtime.attackAnimOn == on then
        if not on then WolfPredatorAI.state.attackClears[wolf] = nil end
        return
    end
    runtime.attackAnimOn = on
    if on then
        WolfPredatorAI.setAnimVars(wolf, false, false, true)
    else
        pcall(function() wolf:setVariable("attack", false) end)
    end
    local id = nil
    pcall(function() id = wolf:getOnlineID() end)
    if isServer and isServer() and id then
        sendServerCommand("WolfPredator", "anim", { id = id, on = on })
    end
    if on then
        WolfPredatorAI.state.attackClears[wolf] = {
            animal = wolf,
            deadlineMs = WolfPredatorAI.nowMs() + WolfPredatorAI.config.attackAnimMs,
        }
    else
        WolfPredatorAI.state.attackClears[wolf] = nil
    end
end

function WolfPredatorAI.processAttackClears()
    local now = WolfPredatorAI.nowMs()
    for wolf, e in pairs(WolfPredatorAI.state.attackClears) do
        if now >= e.deadlineMs then
            if e.animal then WolfPredatorAI.setAttackAnim(e.animal, false) end
            WolfPredatorAI.state.attackClears[wolf] = nil
        end
    end
end

function WolfPredatorAI.logChaseState(wolf, target, dist, moved, stalled)
    if not WolfPredatorAI.config.debug or not wolf or not target then return end
    local runtime = WolfPredatorAI.runtimeFor(wolf)
    local now = WolfPredatorAI.nowMs()
    if runtime.lastChaseStateLogMs and now - runtime.lastChaseStateLogMs < 1000 then return end
    runtime.lastChaseStateLogMs = now

    local mounted, inTrees, targetFree = false, false, "?"
    pcall(function() mounted = target:getVehicle() ~= nil end)
    -- B42 exposes isInTrees2(boolean); false asks for the gameplay state without
    -- applying any player-side update.
    pcall(function() inTrees = target:isInTrees2(false) end)
    pcall(function() targetFree = target:getSquare() and target:getSquare():isFree(false) end)
    local contact, _, contactReason = WolfPredatorAI.hasBiteContact(wolf, target)
    WolfPredatorAI.log("CHASE_STATE type=" .. tostring(wolf:getAnimalType())
        .. " dist=" .. string.format("%.2f", tonumber(dist) or -1)
        .. " moved=" .. string.format("%.3f", tonumber(moved) or -1)
        .. " stalled=" .. tostring(stalled == true)
        .. " vehicle=" .. tostring(mounted == true)
        .. " inTrees=" .. tostring(inTrees == true)
        .. " targetFree=" .. tostring(targetFree)
        .. " contact=" .. tostring(contact == true)
        .. " contactReason=" .. tostring(contactReason))
end

function WolfPredatorAI.driveToward(wolf, target, dist, runtime)
    runtime = runtime or WolfPredatorAI.runtimeFor(wolf)
    local now = WolfPredatorAI.nowMs()
    local tx = target:getX()
    local ty = target:getY()
    local tz = target:getZ()
    local ax = wolf:getX()
    local ay = wolf:getY()
    local moved = runtime.lastX and (math.abs(ax - runtime.lastX) + math.abs(ay - runtime.lastY)) or 999
    if moved >= WolfPredatorAI.config.stallEps then
        runtime.lastX = ax
        runtime.lastY = ay
        runtime.stallMs = now
    end
    local stalled = runtime.stallMs and (now - runtime.stallMs) >= WolfPredatorAI.config.stallRepathMs
    WolfPredatorAI.logChaseState(wolf, target, dist, moved, stalled)
    local sameGoal = runtime.pathX
        and math.abs((runtime.pathX or 0) - tx) < 0.35
        and math.abs((runtime.pathY or 0) - ty) < 0.35
        and math.floor((runtime.pathZ or tz)) == math.floor(tz)
    local sinceIssue = runtime.pathMs and (now - runtime.pathMs) or 999999

    -- Continuous chase driver. Keep the locomotion node alive every tick, but
    -- avoid pathTo* spam: each pathTo* cancels the async A* request. Re-path only
    -- when the target actually moved enough or the animal genuinely stalled.
    WolfPredatorAI.setAnimVars(wolf, true, true, false)
    WolfPredatorAI.forcePathfind(wolf)
    WolfPredatorAI.pushDenseSync(wolf, "chase")

    if sameGoal and not stalled then
        return
    end
    if not sameGoal and not stalled and sinceIssue < WolfPredatorAI.config.repathMs then
        return
    end
    if sameGoal and stalled and sinceIssue < 900 then
        return
    end

    runtime.pathX, runtime.pathY, runtime.pathZ, runtime.pathMs = tx, ty, tz, now
    runtime.lastX, runtime.lastY, runtime.stallMs = ax, ay, now
    WolfPredatorAI.letMove(wolf)
    -- Path to the live character first; fall back to exact coordinates. Using
    -- float coords in the fallback avoids visible one-tile stepping from floor().
    if not pcall(function() wolf:pathToCharacter(target) end) then
        pcall(function() wolf:pathToLocation(tx, ty, tz) end)
    end
    -- pathTo* can clear bPathfind, so force the movement variable after the call.
    WolfPredatorAI.setAnimVars(wolf, true, true, false)
    WolfPredatorAI.forcePathfind(wolf)
    WolfPredatorAI.log("PATH type=" .. tostring(wolf:getAnimalType()) .. " dist=" .. string.format('%.1f', dist) .. " target=" .. string.format('%.2f', tx) .. "," .. string.format('%.2f', ty) .. " reason=" .. (sameGoal and "stall" or "goal"))
end

function WolfPredatorAI.ensureHome(wolf)
    local d = wolf:getModData()
    if not d.wpHomeX then
        d.wpHomeX = wolf:getX()
        d.wpHomeY = wolf:getY()
        d.wpHomeZ = wolf:getZ()
    end
    return d
end

function WolfPredatorAI.validWanderSquare(x, y, z)
    local cell = getCell()
    if not cell then return false end
    local square = cell:getGridSquare(math.floor(x), math.floor(y), math.floor(z or 0))
    if not square then return false end
    local valid = false
    local ok = pcall(function()
        valid = square:isFree(false) ~= false
            and not square:has(IsoFlagType.water)
            and square:getBuilding() == nil
            and square:isOutside()
            and not square:isUserDefinedBuilding()
            and not WolfPredatorTerrain.hasConstructedFloor(square)
    end)
    return ok and valid
end

function WolfPredatorAI.pickWanderPoint(wolf, forceHome)
    local d = WolfPredatorAI.ensureHome(wolf)
    local z = d.wpHomeZ or wolf:getZ()
    if forceHome and WolfPredatorAI.validWanderSquare(d.wpHomeX, d.wpHomeY, z) then
        return d.wpHomeX, d.wpHomeY, z, "home"
    end
    local radius = math.max(2, WolfPredatorAI.config.wanderRadius or 12)
    for _ = 1, 24 do
        local angle = ZombRand(360)
        local dist = 2 + ZombRand(math.max(2, math.floor(radius)))
        local x = d.wpHomeX + math.cos(math.rad(angle)) * dist
        local y = d.wpHomeY + math.sin(math.rad(angle)) * dist
        if WolfPredatorAI.validWanderSquare(x, y, z) then return x, y, z, "patrol" end
    end
    if WolfPredatorAI.validWanderSquare(wolf:getX(), wolf:getY(), wolf:getZ()) then
        return wolf:getX(), wolf:getY(), wolf:getZ(), "current"
    end
    return nil, nil, nil, "none"
end

function WolfPredatorAI.updateWander(wolf, runtime)
    runtime = runtime or WolfPredatorAI.runtimeFor(wolf)
    local d = WolfPredatorAI.ensureHome(wolf)
    local now = WolfPredatorAI.nowMs()
    local hx, hy = d.wpHomeX or wolf:getX(), d.wpHomeY or wolf:getY()
    local dx, dy = wolf:getX() - hx, wolf:getY() - hy
    local fromHome = math.sqrt(dx * dx + dy * dy)
    local radius = math.max(2, WolfPredatorAI.config.wanderRadius or 12)

    if runtime.wanderX then
        local tx, ty = runtime.wanderX, runtime.wanderY
        local wx, wy = wolf:getX(), wolf:getY()
        local remain = math.sqrt((wx - tx) * (wx - tx) + (wy - ty) * (wy - ty))
        if remain > 1.2 then
            WolfPredatorAI.letMove(wolf)
            -- Patrol is deliberate locomotion: pathfind uses Rac_Walk whenever
            -- animalRunning is false. Running remains exclusive to chase/flee.
            WolfPredatorAI.setAnimVars(wolf, true, false, false, false)
            WolfPredatorAI.forcePathfind(wolf)
            if not runtime.wanderPathMs or now - runtime.wanderPathMs > 2500 then
                runtime.wanderPathMs = now
                pcall(function() wolf:pathToLocation(tx, ty, runtime.wanderZ or wolf:getZ()) end)
                WolfPredatorAI.forcePathfind(wolf)
            end
            return true
        end
        runtime.wanderX, runtime.wanderY, runtime.wanderZ, runtime.wanderPathMs = nil, nil, nil, nil
        runtime.nextWanderMs = now + math.max(1000, WolfPredatorAI.config.wanderIntervalMs or 18000)
        -- A resting predator should use the vanilla raccoon sit/lying idle, not
        -- stay in a locomotion pose between patrol points.
        WolfPredatorAI.setAnimVars(wolf, false, false, false, true)
        return false
    end

    if not runtime.nextWanderMs then
        runtime.nextWanderMs = now
            + ZombRand(math.max(1, math.min(5000, WolfPredatorAI.config.wanderIntervalMs or 18000)))
    end
    if now < runtime.nextWanderMs and fromHome <= radius * 1.5 then
        WolfPredatorAI.setAnimVars(wolf, false, false, false, true)
        return false
    end

    local forceHome = fromHome > radius * 1.7
    local x, y, z, reason = WolfPredatorAI.pickWanderPoint(wolf, forceHome)
    if not x or not y or not z then
        runtime.nextWanderMs = now + math.max(1000, WolfPredatorAI.config.wanderIntervalMs or 18000)
        WolfPredatorAI.setAnimVars(wolf, false, false, false, true)
        return false
    end
    runtime.wanderX, runtime.wanderY, runtime.wanderZ = x, y, z
    runtime.wanderPathMs = now
    runtime.nextWanderMs = nil
    runtime.pathX, runtime.pathY, runtime.pathZ, runtime.pathMs = nil, nil, nil, nil
    WolfPredatorAI.letMove(wolf)
    -- New patrol legs deliberately enter Rac_Walk; chase/flee own Rac_Run.
    WolfPredatorAI.setAnimVars(wolf, true, false, false, false)
    pcall(function() wolf:pathToLocation(x, y, z) end)
    WolfPredatorAI.forcePathfind(wolf)
    if not runtime.lastWanderLogMs or now - runtime.lastWanderLogMs > 10000 then
        runtime.lastWanderLogMs = now
        WolfPredatorAI.log("WANDER type=" .. tostring(wolf:getAnimalType()) .. " reason=" .. tostring(reason) .. " target=" .. string.format('%.1f', x) .. "," .. string.format('%.1f', y) .. " homeDist=" .. string.format('%.1f', fromHome))
    end
    return true
end

function WolfPredatorAI.applyBodyDamage(target, damage, wolf)
    local ignored, ignoreReason = WolfPredatorAI.isPlayerIgnored(target)
    if ignored then
        WolfPredatorAI.log("damage skipped targetIgnored=" .. tostring(ignoreReason))
        return -1, -1, -1, -1, false, tostring(ignoreReason)
    end
    local bdBefore, bdAfter = -1, -1
    local hpBefore, hpAfter = -1, -1
    local okDmg = false
    local flags = "unknown"
    pcall(function() flags = WolfPredatorAI.playerFlags(target) end)
    pcall(function()
        local bd = target:getBodyDamage()
        local bpType = BodyPartType.Torso_Upper
        local bpIdx = BodyPartType.ToIndex(bpType)
        local bloodType = BloodBodyPartType.FromIndex(bpIdx)
        bdBefore = bd:getHealth()
        hpBefore = target:getHealth()

        local part = bd:getBodyPart(bpType)
        if part then
            -- One server-owned numeric application, controlled solely by the
            -- BiteDamage sandbox slider. Do not call DamageFromAnimal here:
            -- that native route rolls a second body part and applies another
            -- unrelated damage value before this authoritative bite resolves.
            pcall(function() part:AddDamage(damage) end)

            -- A bite produces exactly one wound class. B42.20.4's
            -- SetBitten(boolean, boolean) overload is the non-zombie route: it
            -- marks a physical bite while explicitly clearing infection state.
            local roll = ZombRand(1000) / 10.0
            local biteLimit = WolfPredatorAI.config.biteWoundChance or 45.0
            local deepLimit = biteLimit + (WolfPredatorAI.config.deepWoundChance or 10.0)
            local cutLimit = deepLimit + (WolfPredatorAI.config.lacerationWoundChance or 20.0)
            if roll < biteLimit then
                pcall(function() part:SetBitten(true, false) end)
                pcall(function() part:setBleeding(true) end)
                pcall(function() part:setBleedingTime(math.max(part:getBleedingTime(), 24.0)) end)
                pcall(function() part:setAdditionalPain(math.max(part:getAdditionalPain(), 30.0)) end)
            elseif roll < deepLimit then
                pcall(function() part:generateDeepWound() end)
                pcall(function() part:setDeepWounded(true) end)
                pcall(function() part:setBleeding(true) end)
                pcall(function() part:setBleedingTime(math.max(part:getBleedingTime(), 20.0)) end)
                pcall(function() part:setAdditionalPain(math.max(part:getAdditionalPain(), 25.0)) end)
            elseif roll < cutLimit then
                pcall(function() part:setCut(true) end)
                pcall(function() part:setCutTime(math.max(part:getCutTime(), 12.0)) end)
                pcall(function() part:setBleeding(true) end)
                pcall(function() part:setBleedingTime(math.max(part:getBleedingTime(), 16.0)) end)
                pcall(function() part:setAdditionalPain(math.max(part:getAdditionalPain(), 18.0)) end)
            else
                -- The second setScratched argument suppresses zombie-virus
                -- generation. Wolf scratches are ordinary animal wounds.
                pcall(function() part:setScratched(true, true) end)
                pcall(function() part:setBleeding(true) end)
                pcall(function() part:setBleedingTime(math.max(part:getBleedingTime(), 8.0)) end)
                pcall(function() part:setAdditionalPain(math.max(part:getAdditionalPain(), 8.0)) end)
            end
            pcall(function() syncBodyPart(part, 0xFFFFFFFFFFF) end)
        end
        pcall(function() target:addBlood(bloodType, true, true, false) end)
        pcall(function() target:addHole(bloodType, false) end)
        pcall(function() syncVisuals(target) end)
        pcall(function() sendHumanVisual(target) end)
        bdAfter = bd:getHealth()
        hpAfter = target:getHealth()
        okDmg = true
    end)
    return bdBefore, bdAfter, hpBefore, hpAfter, okDmg, flags
end

function WolfPredatorAI.applyServerDamage(target, wolf)
    return WolfPredatorAI.applyBodyDamage(target, WolfPredatorAI.config.damageHealth, wolf)
end

function WolfPredatorAI.pickFleePoint(wolf, sourceX, sourceY, distance)
    local wx, wy, wz = wolf:getX(), wolf:getY(), wolf:getZ()
    local dx, dy = wx - (tonumber(sourceX) or wx), wy - (tonumber(sourceY) or wy)
    local len = math.sqrt(dx * dx + dy * dy)
    if len < 0.01 then
        local angle = math.rad(ZombRand(360))
        dx, dy, len = math.cos(angle), math.sin(angle), 1
    end
    dx, dy = dx / len, dy / len
    local offsets = { 0, 18, -18, 36, -36, 60, -60, 90, -90, 135, -135, 180 }
    local scales = { 1.0, 0.75, 0.50 }
    for s = 1, #scales do
        local leg = math.max(3, (tonumber(distance) or 10) * scales[s])
        for i = 1, #offsets do
            local angle = math.rad(offsets[i])
            local rx = dx * math.cos(angle) - dy * math.sin(angle)
            local ry = dx * math.sin(angle) + dy * math.cos(angle)
            local x, y = wx + rx * leg, wy + ry * leg
            if WolfPredatorAI.validWanderSquare(x, y, wz) then return x, y, wz end
        end
    end
    return nil, nil, nil
end

function WolfPredatorAI.beginFlee(wolf, sourceX, sourceY, sourceZ, durationMs, distance, reason)
    if not wolf then return false end
    local fleeX, fleeY, fleeZ = WolfPredatorAI.pickFleePoint(wolf, sourceX, sourceY, distance)
    local runtime = WolfPredatorAI.runtimeFor(wolf)
    local now = WolfPredatorAI.nowMs()
    runtime.fleeUntilMs = now + (tonumber(durationMs) or 9000)
    runtime.fleeX, runtime.fleeY, runtime.fleeZ = fleeX, fleeY, fleeZ
    runtime.fleePathMs = fleeX and now or nil
    WolfPredatorAI.transition(wolf, runtime, "flee", nil, reason)
    pcall(function() wolf:setAttackedBy(nil) end)
    if not fleeX then
        -- A cramped interior may have no valid dry destination. Flight still
        -- suppresses chase/attack for the full window; remain safely stationary
        -- instead of falling through and biting again.
        WolfPredatorAI.holdStill(wolf)
        WolfPredatorAI.setAnimVars(wolf, false, false, false)
        WolfPredatorAI.log("FLEE_HOLD type=" .. tostring(wolf:getAnimalType())
            .. " reason=" .. tostring(reason) .. " no-valid-destination")
        return true
    end
    WolfPredatorAI.setAnimVars(wolf, true, true, false)
    pcall(function() wolf:setVariable("bPathfind", true) end)
    pcall(function() wolf:pathToLocation(runtime.fleeX, runtime.fleeY, runtime.fleeZ) end)
    WolfPredatorAI.log("FLEE type=" .. tostring(wolf:getAnimalType()) .. " reason="
        .. tostring(reason) .. " target=" .. string.format("%.1f,%.1f", runtime.fleeX, runtime.fleeY))
    return true
end

function WolfPredatorAI.fleeFromShout(player, args)
    if WolfPredatorAI.config.fleeOnShout ~= true then
        WolfPredatorAI.log("shout ignored: FleeOnShout=false")
        return
    end
    if not player then return end
    -- Client coordinates/radius are untrusted. The server takes the actor's
    -- authoritative position and a bounded server-side radius.
    local sx, sy, sz = player:getX(), player:getY(), player:getZ()
    local radius = math.max(10, math.min(24, WolfPredatorAI.config.detectionRadius or 20))
    local affected = 0
    local now = WolfPredatorAI.nowMs()
    local wolves = WolfPredatorAI.getAllWolves()
    for i = 1, #wolves do
        local wolf = wolves[i]
        local wx, wy = wolf:getX(), wolf:getY()
        local dx, dy = wx - sx, wy - sy
        local dist = math.sqrt(dx * dx + dy * dy)
        if dist <= radius and math.floor(wolf:getZ()) == math.floor(sz) then
            local runtime = WolfPredatorAI.runtimeFor(wolf)
            if not runtime.nextShoutFleeMs or now >= runtime.nextShoutFleeMs then
                if WolfPredatorAI.beginFlee(wolf, sx, sy, sz, 9000, 10, "shout") then
                    runtime.nextShoutFleeMs = now + 10000
                    affected = affected + 1
                end
            end
        end
    end
    WolfPredatorAI.log("shout flee affected=" .. tostring(affected) .. " radius=" .. tostring(radius))
end

-- A loud sound is a non-damaging threat. This route only creates a server-owned
-- flee state from a real B42 source; it never changes animal or player health.
function WolfPredatorAI.fleeFromLoudNoise(source, radius, reason)
    if WolfPredatorAI.config.fleeOnLoudNoise ~= true then return 0 end
    radius = tonumber(radius) or 0
    if radius < WolfPredatorAI.config.loudNoiseMinRadius then
        WolfPredatorAI.log("LOUD_NOISE_SKIP reason=" .. tostring(reason) .. " radius=" .. tostring(radius) .. " threshold=" .. tostring(WolfPredatorAI.config.loudNoiseMinRadius))
        return 0
    end
    if not source then return 0 end
    local now = WolfPredatorAI.nowMs()
    local sourceKey = tostring(source)
    local last = WolfPredatorAI.state.loudNoiseSources[sourceKey]
    -- Automatic firearms may emit several real swing events in one burst. The
    -- first sound is enough to start flight; suppress renewal/log spam briefly.
    if last and now - last < 1200 then return 0 end
    WolfPredatorAI.state.loudNoiseSources[sourceKey] = now

    local sx, sy, sz = source:getX(), source:getY(), source:getZ()
    local affected = 0
    local wolves = WolfPredatorAI.getAllWolves()
    for i = 1, #wolves do
        local wolf = wolves[i]
        local dx, dy = wolf:getX() - sx, wolf:getY() - sy
        local distance = math.sqrt(dx * dx + dy * dy)
        if distance <= radius and math.floor(wolf:getZ()) == math.floor(sz) then
            if WolfPredatorAI.beginFlee(wolf, sx, sy, sz, WolfPredatorAI.config.loudNoiseFleeMs, 14, reason) then
                affected = affected + 1
            end
        end
    end
    WolfPredatorAI.log("LOUD_NOISE_FLEE reason=" .. tostring(reason) .. " radius=" .. tostring(radius) .. " affected=" .. tostring(affected))
    return affected
end

-- Vanilla B42 registers reload/ammo processing on this exact event and receives
-- (player, weapon). It fires for an actual ranged swing/fire even when it
-- misses every character, unlike OnWeaponHitCharacter.
function WolfPredatorAI.onWeaponSwingHitPoint(player, weapon)
    if isClient and isClient() then return end
    if not player or not weapon or not weapon:isRanged() then return end
    WolfPredatorAI.fleeFromLoudNoise(player, weapon:getSoundRadius(), "gunshot-noise")
end

-- BaseVehicle:onHornStart() runs after vanilla validates vehicle/onHorn on the
-- server. A horn publishes a B42 WorldSound of radius 150; observe the generic
-- authoritative horn state instead of hardcoding vehicle scripts or IDs.
function WolfPredatorAI.updateHornNoise()
    local cell = getCell()
    if not cell then return end
    local vehicles = cell:getVehicles()
    if not vehicles then return end
    local seen = {}
    local it = vehicles:iterator()
    while it:hasNext() do
        local vehicle = it:next()
        local key = tostring(vehicle)
        seen[key] = true
        local hornOn = vehicle:isHornSounding()
        local wasOn = WolfPredatorAI.state.hornState[key] == true
        WolfPredatorAI.state.hornState[key] = hornOn
        if hornOn and not wasOn then
            WolfPredatorAI.fleeFromLoudNoise(vehicle, WolfPredatorAI.config.hornNoiseRadius, "vehicle-horn")
        end
    end
    for key in pairs(WolfPredatorAI.state.hornState) do
        if not seen[key] then WolfPredatorAI.state.hornState[key] = nil end
    end
end

function WolfPredatorAI.updateFlee(wolf, runtime)
    runtime = runtime or WolfPredatorAI.runtimeFor(wolf)
    local now = WolfPredatorAI.nowMs()
    if not runtime.fleeUntilMs or now >= runtime.fleeUntilMs then
        runtime.fleeUntilMs, runtime.fleeX, runtime.fleeY, runtime.fleeZ, runtime.fleePathMs = nil, nil, nil, nil, nil
        return false
    end
    if not runtime.fleeX or not runtime.fleeY then
        WolfPredatorAI.holdStill(wolf)
        WolfPredatorAI.setAnimVars(wolf, false, false, false)
        return true
    end
    WolfPredatorAI.setAnimVars(wolf, true, true, false)
    WolfPredatorAI.forcePathfind(wolf)
    WolfPredatorAI.pushDenseSync(wolf, "flee")
    if not runtime.fleePathMs or now - runtime.fleePathMs > 900 then
        runtime.fleePathMs = now
        pcall(function()
            wolf:pathToLocation(runtime.fleeX, runtime.fleeY, runtime.fleeZ or wolf:getZ())
        end)
        WolfPredatorAI.forcePathfind(wolf)
    end
    return true
end

function WolfPredatorAI.startGunshotWound(wolf, shooter, damage)
    if WolfPredatorAI.config.gunshotWounds ~= true or not wolf then return end
    local health = nil
    pcall(function() health = wolf:getHealth() end)
    if not health or health <= 0 then return end

    local d = wolf:getModData()
    local runtime = WolfPredatorAI.runtimeFor(wolf)
    local simulationNow = WolfPredatorAI.simulationNowMs()
    local survivalChance = WolfPredatorAI.config.gunshotWoundSurvivalChance or 65
    local fatal = d.wpGunshotFatal == true or ZombRand(100) >= survivalChance
    local rawDamage = math.max(0, tonumber(damage) or 0)
    local severity = math.max(0.025, math.min(0.16, rawDamage * 0.01))
    local duration = WolfPredatorAI.config.gunshotWoundDurationMs or 70000

    -- A second bullet worsens an existing wound. It never resets an already
    -- fatal wound into a survivable one, but a living wolf can still survive a
    -- light single hit according to the configured survival chance.
    local oldRemaining = tonumber(d.wpGunshotBleedRemaining) or 0
    if oldRemaining > 0 then severity = math.min(0.30, oldRemaining + severity * 0.60) end
    d.wpGunshotBleedRemaining = fatal and math.max(0.01, health - 0.01) or math.min(health * 0.18, severity)
    d.wpGunshotDurationRemainingMs = duration
    d.wpGunshotBloodStarted = false
    d.wpGunshotFatal = fatal
    d.wpGunshotShooter = WolfPredatorAI.playerKey(shooter)
    -- Epoch deadlines from <=1.2.12 are never persisted again.
    d.wpGunshotEndMs, d.wpGunshotLastMs, d.wpGunshotNextBloodMs, d.wpGunshotBleedApplied = nil, nil, nil, nil
    runtime.gunshotLastSimulationMs = simulationNow
    runtime.gunshotNextBloodSimulationMs = simulationNow
    WolfPredatorAI.log("GUNSHOT_WOUND type=" .. tostring(wolf:getAnimalType()) .. " hp=" .. string.format("%.3f", health) .. " damage=" .. tostring(rawDamage) .. " fatal=" .. tostring(fatal) .. " durationMs=" .. tostring(duration))
end

function WolfPredatorAI.updateGunshotWound(wolf)
    local d = wolf:getModData()
    local runtime = WolfPredatorAI.runtimeFor(wolf)
    local durationRemaining = tonumber(d.wpGunshotDurationRemainingMs)

    -- Legacy migration deliberately derives the remaining duration from
    -- end-last, not end-currentEpoch. Time spent offline therefore consumes
    -- nothing, and the old epoch fields are removed on first authority update.
    if durationRemaining == nil and d.wpGunshotEndMs ~= nil then
        local legacyEnd = tonumber(d.wpGunshotEndMs) or 0
        local legacyLast = tonumber(d.wpGunshotLastMs)
            or (legacyEnd - (WolfPredatorAI.config.gunshotWoundDurationMs or 70000))
        durationRemaining = math.max(1, math.min(
            WolfPredatorAI.config.gunshotWoundDurationMs or 70000,
            legacyEnd - legacyLast))
        d.wpGunshotDurationRemainingMs = durationRemaining
        WolfPredatorAI.log("GUNSHOT_WOUND_MIGRATE type=" .. tostring(wolf:getAnimalType())
            .. " remainingMs=" .. tostring(math.floor(durationRemaining)))
    end
    d.wpGunshotEndMs, d.wpGunshotLastMs, d.wpGunshotNextBloodMs, d.wpGunshotBleedApplied = nil, nil, nil, nil
    if durationRemaining == nil then return false end

    local simulationNow = WolfPredatorAI.simulationNowMs()
    if runtime.gunshotLastSimulationMs == nil then
        runtime.gunshotLastSimulationMs = simulationNow
        runtime.gunshotNextBloodSimulationMs = simulationNow + 4000
        return true
    end

    local elapsed = math.max(0, math.min(
        durationRemaining,
        simulationNow - runtime.gunshotLastSimulationMs))
    runtime.gunshotLastSimulationMs = simulationNow
    local remaining = math.max(0, tonumber(d.wpGunshotBleedRemaining) or 0)
    local apply = math.min(remaining,
        remaining * (elapsed / math.max(1, durationRemaining)))

    if apply > 0 then
        local health = nil
        pcall(function() health = wolf:getHealth() end)
        if health and health > 0 then
            pcall(function() wolf:setHealth(math.max(0.01, health - apply)) end)
            d.wpGunshotBleedRemaining = remaining - apply
        end
    end
    durationRemaining = math.max(0, durationRemaining - elapsed)
    d.wpGunshotDurationRemainingMs = durationRemaining

    if not runtime.gunshotNextBloodSimulationMs
        or simulationNow >= runtime.gunshotNextBloodSimulationMs then
        runtime.gunshotNextBloodSimulationMs = simulationNow + 4000
        if d.wpGunshotBloodStarted then
            pcall(function() wolf:splatBloodFloor() end)
        else
            d.wpGunshotBloodStarted = true
            pcall(function() wolf:splatBloodFloorBig() end)
        end
    end

    if durationRemaining > 0 then return true end
    local fatal = d.wpGunshotFatal == true
    d.wpGunshotDurationRemainingMs, d.wpGunshotBleedRemaining,
        d.wpGunshotBloodStarted, d.wpGunshotFatal, d.wpGunshotShooter = nil, nil, nil, nil, nil
    runtime.gunshotLastSimulationMs, runtime.gunshotNextBloodSimulationMs = nil, nil
    if fatal then
        pcall(function() wolf:setHealth(0) end)
        WolfPredatorAI.log("GUNSHOT_WOUND_OUTCOME type=" .. tostring(wolf:getAnimalType()) .. " result=bleed-out")
    else
        WolfPredatorAI.log("GUNSHOT_WOUND_OUTCOME type=" .. tostring(wolf:getAnimalType()) .. " result=survived")
    end
    return false
end

-- B42 dispatches this event for every character impact. Its engine path tests
-- isDoShove() immediately before dispatching, so it covers a bare push as well
-- as a melee-weapon strike or a ranged hit. Unlike OnWeaponHitXp, it does not
-- depend on XP being awarded and is therefore the authoritative impact hook.
function WolfPredatorAI.onWeaponHitCharacter(owner, hitObject, weapon, damage)
    -- The B42 event runs before native hitConsequences. Client observations are
    -- diagnostic only; health and flee state remain server authoritative.
    if isClient and isClient() then
        if owner and hitObject and WolfPredatorAI.isWolf(hitObject) then
            local health, id = "?", "?"
            pcall(function() health = string.format("%.3f", hitObject:getHealth()) end)
            pcall(function() id = tostring(hitObject:getOnlineID()) end)
            WolfPredatorAI.log("MP_HIT_CLIENT id=" .. tostring(id)
                .. " ranged=" .. tostring(weapon and weapon:isRanged() or false)
                .. " eventDamage=" .. tostring(tonumber(damage) or 0)
                .. " healthBeforeNative=" .. tostring(health))
        end
        return
    end
    if not owner or not hitObject or not WolfPredatorAI.isWolf(hitObject) then return end
    local dead = false
    pcall(function() dead = hitObject:isDead() end)
    if dead then return end

    local ranged, shove = false, false
    local healthBefore, impactId = nil, nil
    pcall(function() healthBefore = hitObject:getHealth() end)
    pcall(function() impactId = hitObject:getUID() end)
    pcall(function() ranged = weapon and weapon:isRanged() end)
    pcall(function() shove = owner:isDoShove() end)
    local reason = ranged and "gunshot-impact" or (shove and "shove-impact" or "melee-impact")

    -- Any confirmed impact interrupts pursuit/attack immediately. A new impact
    -- intentionally renews the escape leg; it never falls through to strike()
    -- while wpFleeUntilMs remains active.
    WolfPredatorAI.beginFlee(hitObject, owner:getX(), owner:getY(), owner:getZ(), 12000, 14, reason)
    WolfPredatorAI.log("IMPACT_FLEE type=" .. tostring(hitObject:getAnimalType()) .. " reason=" .. reason .. " damage=" .. tostring(tonumber(damage) or 0))

    -- Only ranged hits get the existing persistent blood-loss model. A shove or
    -- melee hit causes flight, but does not fabricate a gunshot wound.
    if ranged then WolfPredatorAI.startGunshotWound(hitObject, owner, damage) end
    if WolfPredatorAI.config.debug then
        WolfPredatorAI.state.pendingImpactChecks[#WolfPredatorAI.state.pendingImpactChecks + 1] = {
            wolf = hitObject,
            id = tostring(impactId or hitObject),
            before = healthBefore,
            eventDamage = tonumber(damage) or 0,
            ranged = ranged,
            dueMs = WolfPredatorAI.nowMs() + 300,
        }
    end
end

function WolfPredatorAI.processImpactChecks()
    local now = WolfPredatorAI.nowMs()
    local checks = WolfPredatorAI.state.pendingImpactChecks
    for i = #checks, 1, -1 do
        local check = checks[i]
        if now >= (check.dueMs or 0) then
            local after, exists = nil, false
            pcall(function()
                after = check.wolf:getHealth()
                exists = check.wolf:isExistInTheWorld()
            end)
            local delta = (check.before and after) and (check.before - after) or nil
            WolfPredatorAI.log("MP_HIT_VERIFY id=" .. tostring(check.id)
                .. " ranged=" .. tostring(check.ranged)
                .. " eventDamage=" .. tostring(check.eventDamage)
                .. " health=" .. tostring(check.before) .. "->" .. tostring(after)
                .. " delta=" .. tostring(delta)
                .. " exists=" .. tostring(exists))
            table.remove(checks, i)
        end
    end
end

function WolfPredatorAI.handleShout(player, args)
    if not player then return false end
    local ignored, reason = WolfPredatorAI.isPlayerIgnored(player)
    if ignored then
        WolfPredatorAI.log("SHOUT_REJECT player=" .. WolfPredatorAI.playerKey(player)
            .. " reason=" .. tostring(reason))
        return false
    end
    local now = WolfPredatorAI.nowMs()
    local key = WolfPredatorAI.playerKey(player)
    local nextAllowed = WolfPredatorAI.state.shoutCooldowns[key]
    if nextAllowed and now < nextAllowed then
        WolfPredatorAI.log("SHOUT_RATE_LIMIT player=" .. tostring(key))
        return false
    end
    -- There is no authoritative "is shouting" flag on IsoPlayer in B42.20.3.
    -- Ignore all client coordinates/radius and rate-limit the only command sent
    -- by the standard client's bound Shout key.
    -- Longer than the default nine-second flee window: one client cannot renew
    -- the same flight continuously with forged command spam.
    WolfPredatorAI.state.shoutCooldowns[key] = now + 10000
    WolfPredatorAI.log("SHOUT_RECEIVED player=" .. WolfPredatorAI.playerKey(player) .. " fleeOnShout=" .. tostring(WolfPredatorAI.config.fleeOnShout))
    WolfPredatorAI.fleeFromShout(player, nil)
    return true
end

function WolfPredatorAI.onClientCommand(module, command, player, args)
    if module ~= "WolfPredator" or not player then return end
    if command == "Shout" then
        if not (isServer and isServer()) then return end
        WolfPredatorAI.log("SHOUT_COMMAND_RECEIVED player=" .. WolfPredatorAI.playerKey(player))
        WolfPredatorAI.handleShout(player, args)
        return
    end
    -- Older clients may still emit hurtAck. Never accept health, damage, or
    -- position from that acknowledgement; the authoritative bite was already
    -- applied by strike() on this server.
    if command == "hurtAck" then
        WolfPredatorAI.log("SERVER_HURT_ACK ignored: server-authoritative damage")
    end
end

function WolfPredatorAI.sendClientHurt(target, wolf)
    local wid = nil
    pcall(function() wid = wolf:getOnlineID() end)
    local args = { damage = WolfPredatorAI.config.damageHealth, wolfId = wid }
    if isServer and isServer() then
        pcall(function() sendServerCommand(target, "WolfPredator", "hurt", args) end)
    elseif target and target == getPlayer() then
        -- SP no-client/no-server: apply in the same VM.
        if WolfPredatorFX and WolfPredatorFX.applyLocalHurt then WolfPredatorFX.applyLocalHurt(args) end
    end
end

function WolfPredatorAI.pruneHitCooldowns(runtime, now)
    for player, deadline in pairs(runtime.hitCooldowns) do
        if now >= deadline then runtime.hitCooldowns[player] = nil end
    end
end

function WolfPredatorAI.beginStrike(wolf, target, dist, runtime)
    runtime = runtime or WolfPredatorAI.runtimeFor(wolf)
    local ignored, ignoreReason = WolfPredatorAI.isPlayerIgnored(target)
    if ignored then
        WolfPredatorAI.noteIgnoredTarget(wolf, target, ignoreReason)
        WolfPredatorAI.setAnimVars(wolf, false, false, false)
        return false
    end
    local contact, realDist = WolfPredatorAI.hasBiteContact(wolf, target)
    if not contact then
        WolfPredatorAI.transition(wolf, runtime, "chase", target, "contact-lost")
        WolfPredatorAI.driveToward(wolf, target, realDist, runtime)
        return false
    end

    local now = WolfPredatorAI.nowMs()
    WolfPredatorAI.pruneHitCooldowns(runtime, now)
    local nextTarget = runtime.hitCooldowns[target]
    if nextTarget and now < nextTarget then
        WolfPredatorAI.holdStill(wolf)
        WolfPredatorAI.setAnimVars(wolf, false, false, false)
        return false
    end

    WolfPredatorAI.transition(wolf, runtime, "windup", target, "bite-windup")
    runtime.windupTarget = target
    runtime.windupUntilMs = now + (WolfPredatorAI.config.attackWindupMs or 650)
    pcall(function() wolf:faceThisObject(target) end)
    WolfPredatorAI.setAttackAnim(wolf, true)
    WolfPredatorAI.tryEmitGrowl(wolf, runtime, "bite-windup",
        WolfPredatorAI.config.biteGrowlGuardMs, now)
    WolfPredatorAI.log("BITE_WINDUP type=" .. tostring(wolf:getAnimalType())
        .. " dist=" .. string.format("%.2f", realDist)
        .. " delayMs=" .. tostring(WolfPredatorAI.config.attackWindupMs))
    return true
end

function WolfPredatorAI.resolveStrike(wolf, target, runtime)
    runtime = runtime or WolfPredatorAI.runtimeFor(wolf)
    local contact, realDist, reason = WolfPredatorAI.hasBiteContact(wolf, target)
    if not contact then
        WolfPredatorAI.setAttackAnim(wolf, false)
        WolfPredatorAI.transition(wolf, runtime, "chase", target, "windup-" .. tostring(reason))
        if realDist and realDist < 999 then WolfPredatorAI.driveToward(wolf, target, realDist, runtime) end
        return false
    end

    local now = WolfPredatorAI.nowMs()
    WolfPredatorAI.pruneHitCooldowns(runtime, now)
    runtime.hitCooldowns[target] = now + WolfPredatorAI.config.strikeCooldownMs
    runtime.biteEpisode = (tonumber(runtime.biteEpisode) or 0) + 1
    runtime.attackUntilMs = now + math.max(100,
        (WolfPredatorAI.config.attackAnimMs or 1200)
        - (WolfPredatorAI.config.attackWindupMs or 650))
    runtime.windupUntilMs, runtime.windupTarget = nil, nil

    WolfPredatorAI.transition(wolf, runtime, "attack", target, "bite-resolve")
    pcall(function() wolf:faceThisObject(target) end)
    local missRoll = ZombRand(1000) / 10.0
    if missRoll < (WolfPredatorAI.config.biteMissChance or 0) then
        WolfPredatorAI.log("BITE_MISS type=" .. tostring(wolf:getAnimalType())
            .. " episode=" .. tostring(runtime.biteEpisode)
            .. " roll=" .. string.format("%.1f", missRoll)
            .. " chance=" .. tostring(WolfPredatorAI.config.biteMissChance))
        return false
    end

    WolfPredatorAI.emitSound(wolf, "ZombieBite")
    -- Do not play WolfPredator_Call here: that asset is a 28-second stereo
    -- pack howl. Triggering it from every individual bite made one pursuing
    -- wolf sound like an entire pack and left a long, overpowering tail.
    local bdB, bdA, hpB, hpA, okDmg, flags = WolfPredatorAI.applyServerDamage(target, wolf)
    WolfPredatorAI.sendClientHurt(target, wolf)
    WolfPredatorAI.log("BITE_APPLY type=" .. tostring(wolf:getAnimalType())
        .. " episode=" .. tostring(runtime.biteEpisode)
        .. " numericApplications=1 damage=" .. tostring(WolfPredatorAI.config.damageHealth))
    WolfPredatorAI.log("HIT type=" .. tostring(wolf:getAnimalType())
        .. " dist=" .. string.format("%.2f", realDist)
        .. " bd=" .. string.format("%.1f", bdB) .. "->" .. string.format("%.1f", bdA)
        .. " hp=" .. string.format("%.2f", hpB) .. "->" .. string.format("%.2f", hpA)
        .. " flags=" .. tostring(flags) .. " mode=server authoritative=" .. tostring(okDmg))
    return true
end

function WolfPredatorAI.stressNearbyAnimals(wolf, runtime)
    local radius = tonumber(WolfPredatorAI.config.animalStressRadius) or 0
    if radius <= 0 then return 0 end
    runtime = runtime or WolfPredatorAI.runtimeFor(wolf)
    local now = WolfPredatorAI.nowMs()
    if runtime.nextAnimalStressMs and now < runtime.nextAnimalStressMs then return 0 end
    runtime.nextAnimalStressMs = now + (WolfPredatorAI.config.animalStressIntervalMs or 5000)

    local cell = getCell()
    if not cell then return 0 end
    local list = nil
    pcall(function() list = cell:getAnimals() end)
    if not list then return 0 end
    local affected = 0
    local wx, wy, wz = wolf:getX(), wolf:getY(), wolf:getZ()
    for i = 0, list:size() - 1 do
        local a = list:get(i)
        if a and a ~= wolf and instanceof and instanceof(a, "IsoAnimal") and not WolfPredatorAI.isWolf(a) then
            local dead = false
            pcall(function() dead = a:isDead() end)
            if not dead then
                local ax, ay, az = nil, nil, nil
                pcall(function() ax, ay, az = a:getX(), a:getY(), a:getZ() end)
                if ax and math.floor(az or 0) == math.floor(wz or 0) then
                    local dx, dy = ax - wx, ay - wy
                    local dist = math.sqrt(dx * dx + dy * dy)
                    if dist <= radius then
                        local before = -1
                        pcall(function() before = a:getStress() end)
                        local target = math.max(before or 0, WolfPredatorAI.config.animalStressTarget or 75)
                        -- Vanilla admin panel uses setDebugStress(), so use that API defensively.
                        pcall(function() a:setDebugStress(target) end)
                        pcall(function() a:setVariable("animalRunning", true) end)
                        pcall(function() a:setVariable("bPathfind", true) end)
                        affected = affected + 1
                    end
                end
            end
        end
    end
    if affected > 0
        and (not runtime.lastAnimalStressLogMs or now - runtime.lastAnimalStressLogMs > 12000) then
        runtime.lastAnimalStressLogMs = now
        WolfPredatorAI.log("ANIMAL_STRESS wolf=" .. tostring(wolf:getAnimalType()) .. " affected=" .. tostring(affected) .. " radius=" .. tostring(radius))
    end
    return affected
end

function WolfPredatorAI.updateWolf(wolf, players, now)
    local runtime = WolfPredatorAI.runtimeFor(wolf)
    now = now or WolfPredatorAI.nowMs()
    WolfPredatorAI.markPredator(wolf)
    WolfPredatorAI.updateGunshotWound(wolf)
    WolfPredatorAI.stressNearbyAnimals(wolf, runtime)
    -- FleeOnShout controls only shout-triggered flight. A wolf already fleeing
    -- after a weapon hit must keep running even when shout-flee is disabled.
    if runtime.mode == "flee" or runtime.fleeUntilMs then
        if WolfPredatorAI.updateFlee(wolf, runtime) then return true end
        WolfPredatorAI.transition(wolf, runtime, "patrol", nil, "flee-complete")
    end

    -- Sticky target hysteresis: acquire only inside PursuitRadius, then retain
    -- that same target until it is invalid or crosses LeashRadius.
    local target = runtime.target
    local dist, targetState = nil, "none"
    if target then
        dist, targetState = WolfPredatorAI.targetDistance(wolf, target)
        if not dist or dist > WolfPredatorAI.config.leashRadius then
            runtime.attackUntilMs = nil
            if runtime.mode == "attack" or runtime.mode == "windup" then
                WolfPredatorAI.setAttackAnim(wolf, false)
            end
            WolfPredatorAI.transition(wolf, runtime, "patrol", nil,
                dist and "leash" or targetState)
            target, dist = nil, nil
        end
    end

    if not target then
        local nearby, nearbyDist = WolfPredatorAI.findNearestPlayer(
            wolf, players, WolfPredatorAI.config.detectionRadius)
        if nearby and nearbyDist <= WolfPredatorAI.config.pursuitRadius then
            target, dist = nearby, nearbyDist
            WolfPredatorAI.transition(wolf, runtime, "chase", target, "pursuit-radius")
        elseif nearby then
            WolfPredatorAI.transition(wolf, runtime, "warn", nil, "detection-radius")
            WolfPredatorAI.tryEmitGrowl(wolf, runtime, "warning",
                WolfPredatorAI.config.warningGrowlIntervalMs, now)
            return WolfPredatorAI.updateWander(wolf, runtime)
        else
            WolfPredatorAI.transition(wolf, runtime, "patrol", nil, "no-target")
            return WolfPredatorAI.updateWander(wolf, runtime)
        end
    end

    if runtime.mode == "windup" then
        local contact, windupDist, windupReason = WolfPredatorAI.hasBiteContact(wolf, target)
        if not contact then
            WolfPredatorAI.setAttackAnim(wolf, false)
            WolfPredatorAI.transition(wolf, runtime, "chase", target,
                "windup-" .. tostring(windupReason))
            if windupDist and windupDist < 999 then
                WolfPredatorAI.driveToward(wolf, target, windupDist, runtime)
            end
            return true
        end
        pcall(function() wolf:faceThisObject(target) end)
        WolfPredatorAI.holdStill(wolf)
        if now < (runtime.windupUntilMs or now) then return true end
        WolfPredatorAI.resolveStrike(wolf, target, runtime)
        return true
    end

    if runtime.mode == "attack" then
        if runtime.attackUntilMs and now < runtime.attackUntilMs then
            WolfPredatorAI.holdStill(wolf)
            return true
        end
        runtime.attackUntilMs = nil
        WolfPredatorAI.setAttackAnim(wolf, false)
        WolfPredatorAI.transition(wolf, runtime, "chase", target, "attack-complete")
    end

    if dist <= WolfPredatorAI.config.strikeDist then
        WolfPredatorAI.beginStrike(wolf, target, dist, runtime)
    else
        WolfPredatorAI.transition(wolf, runtime, "chase", target, "sticky-target")
        WolfPredatorAI.driveToward(wolf, target, dist, runtime)
        WolfPredatorAI.tryEmitGrowl(wolf, runtime, "pursuit",
            WolfPredatorAI.config.pursuitGrowlIntervalMs, now)
    end
    return true
end

function WolfPredatorAI.onTick()
    local now = WolfPredatorAI.nowMs()
    if not WolfPredatorAI.state.nextConfigMs or now >= WolfPredatorAI.state.nextConfigMs then
        WolfPredatorAI.state.nextConfigMs = now + 1000
        WolfPredatorAI.applySandbox()
    end
    -- Authority: server/host/SP only. Clients render cosmetic feedback only;
    -- the server owns all player damage and body-part mutation.
    if isClient and isClient() then return end

    if WolfPredatorAI.config.enabled == false then
        if WolfPredatorAI.state.wasEnabled ~= false then
            local disabledWolves = WolfPredatorAI.getAllWolves()
            for i = 1, #disabledWolves do
                local wolf = disabledWolves[i]
                WolfPredatorAI.cancelNativePath(wolf)
                WolfPredatorAI.letMove(wolf)
                WolfPredatorAI.setAttackAnim(wolf, false)
                WolfPredatorAI.setAnimVars(wolf, false, false, false)
            end
        end
        WolfPredatorAI.state.wasEnabled = false
        return
    end
    if WolfPredatorAI.state.wasEnabled == false then
        WolfPredatorAI.state.nextWolfRegistryMs = 0
    end
    WolfPredatorAI.state.wasEnabled = true
    WolfPredatorAI.advanceSimulationClock()

    if WolfPredatorAI.state.nextAuthorityMs and now < WolfPredatorAI.state.nextAuthorityMs then return end
    WolfPredatorAI.state.nextAuthorityMs = now + (WolfPredatorAI.config.authorityStepMs or 50)
    WolfPredatorAI.processAttackClears()
    WolfPredatorAI.processImpactChecks()

    if not WolfPredatorAI.state.nextHornMs or now >= WolfPredatorAI.state.nextHornMs then
        WolfPredatorAI.state.nextHornMs = now + 500
        WolfPredatorAI.updateHornNoise()
    end

    if not WolfPredatorAI.state.nextWolfRegistryMs or now >= WolfPredatorAI.state.nextWolfRegistryMs then
        WolfPredatorAI.state.nextWolfRegistryMs = now
            + (WolfPredatorAI.config.wolfRegistryRefreshMs or 500)
        WolfPredatorAI.state.cachedWolves = WolfPredatorAI.getAllWolves()
        local live = {}
        for i = 1, #WolfPredatorAI.state.cachedWolves do
            live[WolfPredatorAI.state.cachedWolves[i]] = true
        end
        WolfPredatorAI.pruneRuntime(live)
    end

    local wolves = WolfPredatorAI.state.cachedWolves
    local due = {}
    for i = 1, #wolves do
        local wolf = wolves[i]
        local runtime = WolfPredatorAI.runtimeFor(wolf)
        if now >= (runtime.nextUpdateMs or 0) then due[#due + 1] = wolf end
    end
    if #due == 0 then return end

    -- Build this once per authority step, not once per wolf.
    local players = WolfPredatorAI.getActivePlayers()
    local active = 0
    for i = 1, #due do
        local wolf = due[i]
        local runtime = WolfPredatorAI.runtimeFor(wolf)
        local ok, isActive = pcall(function()
            return WolfPredatorAI.updateWolf(wolf, players, now)
        end)
        if ok then
            runtime.updateFailureCount = 0
            if isActive then active = active + 1 end
            local fast = runtime.mode == "chase"
                or runtime.mode == "attack" or runtime.mode == "flee"
            runtime.nextUpdateMs = now + (fast
                and (WolfPredatorAI.config.activeUpdateMs or 100)
                or (WolfPredatorAI.config.idleUpdateMs or 250))
        else
            runtime.updateFailureCount = math.min(6, (runtime.updateFailureCount or 0) + 1)
            local backoff = math.min(30000, 500 * (2 ^ (runtime.updateFailureCount - 1)))
            runtime.nextUpdateMs = now + backoff
            WolfPredatorAI.log("AI_UPDATE_BACKOFF wolf=" .. tostring(wolf)
                .. " failures=" .. tostring(runtime.updateFailureCount)
                .. " delayMs=" .. tostring(backoff)
                .. " error=" .. tostring(isActive))
        end
    end

    if not WolfPredatorAI.state.nextMapPruneMs or now >= WolfPredatorAI.state.nextMapPruneMs then
        WolfPredatorAI.state.nextMapPruneMs = now + 60000
        for key, deadline in pairs(WolfPredatorAI.state.shoutCooldowns) do
            if now - deadline > 60000 then WolfPredatorAI.state.shoutCooldowns[key] = nil end
        end
        for key, timestamp in pairs(WolfPredatorAI.state.loudNoiseSources) do
            if now - timestamp > 60000 then WolfPredatorAI.state.loudNoiseSources[key] = nil end
        end
    end

    if now - (WolfPredatorAI.state.lastSummaryTick or 0) >= 5000 then
        WolfPredatorAI.state.lastSummaryTick = now
        WolfPredatorAI.log("AI step wolves=" .. tostring(#wolves)
            .. " updated=" .. tostring(#due) .. " active=" .. tostring(active))
    end
end

Events.OnTick.Add(WolfPredatorAI.onTick)
if Events.OnClientCommand then Events.OnClientCommand.Add(WolfPredatorAI.onClientCommand) end
if Events.OnWeaponHitCharacter then Events.OnWeaponHitCharacter.Add(WolfPredatorAI.onWeaponHitCharacter) end
if Events.OnWeaponSwingHitPoint then Events.OnWeaponSwingHitPoint.Add(WolfPredatorAI.onWeaponSwingHitPoint) end
WolfPredatorAI.log("predator AI loaded: warned wind-up bite, vehicle-safe targets, impact verification, persistent gunshot wounds")
