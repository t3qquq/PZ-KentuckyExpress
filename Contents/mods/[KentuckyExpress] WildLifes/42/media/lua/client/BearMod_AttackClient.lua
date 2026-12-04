require "BearMod_HitStateRelease"
require "BearMod_Config"
require "BearMod_MPActionDiagnostic"
require "BearMod_MPActionCompatibility"
require "BearMod_AttackPhase"
require "BearMod_ClientPerf"

local DEBUG_RENDER = BearMod.isDebug("RENDER")
local pending = {}
local visibilityGuarded = {}
local hookVisualState = {}
local movementStreams = {}
local movementSyncReceived = {}
local movementSyncApplied = {}
local zombieBiteUntil = {}
local zombieAggroUntil = {}
local attackFacing = {}
local serverAnimalBindings = {}
local localAnimalBindings = {}
local movementJumpLogAt = {}
local movementMissingState = {}
local movementStaleState = {}
local renderMissingState = {}
local healthVisualStage = {}
local SUPPRESS_ATTACK_VISUALS = false
local SUPPRESS_RECOVERY_VISUALS = false
local MOVE_INTERP_DELAY_MS = 100
local MOVE_EXTRAP_MAX_MS = 100
-- A listen server can pause delivery for longer than one second even though
-- the authoritative bear is still alive and moving.  Treat that as a held
-- stream, not as ownership loss.  Native movement is only restored after a
-- genuinely long silence.
local MOVE_STREAM_STALE_MS = 1000
local MOVE_STREAM_RELEASE_MS = 8000
local MOVE_STREAM_BUFFER = 16
local MOVE_HARD_CORRECTION_TILES = 1.50
local MOVE_JUMP_DIAGNOSTIC_TILES = 0.50
local MOVE_JUMP_LOG_THROTTLE_MS = 250

-- Visual selector commands are ordered independently from movement snapshots.
-- Only the newest event matters while the native animal object is still being
-- replicated to this client.
BearMod.ClientVisualEventSync = BearMod.ClientVisualEventSync or {
    applied = {}, queued = {},
}
BearMod.ClientMoveBaselineAt = BearMod.ClientMoveBaselineAt or {}
BearMod.VisualEventCommands = BearMod.VisualEventCommands or {
    locomotionAnim = true,
    alertAnim = true,
    attackAnim = true,
    specialAnim = true,
    finishSpecialAnim = true,
    holdAnim = true,
    retreatAnim = true,
    finishAttackAnim = true,
    recoveryAnim = true,
    hitReactionAnim = true,
    finishHitReactionAnim = true,
    deathAnim = true,
    healthVisual = true,
}
BearMod.VisualEventCommands.locomotionAnim = true

local function isBearAnimal(animal)
    if not animal or not animal.getAnimalType then return false end
    local animalType
    local ok = pcall(function()
        animalType = string.lower(tostring(animal:getAnimalType() or ""))
    end)
    return ok and (animalType == "bearmale"
        or animalType == "bearfemale"
        or animalType == "bearcub")
end

local function localAnimalKey(animal)
    if not animal then return nil end
    local id
    pcall(function() id = animal:getAnimalID() end)
    if id ~= nil then return "animal:" .. tostring(id) end
    return tostring(animal)
end

local function applyHealthVisual(animal, stage, texture)
    if not animal or not stage then return false end
    local key = localAnimalKey(animal)
    texture = texture or (((BearMod.HEALTH or {}).visualTextures or {})[stage])
    if not texture then return false end
    if key and healthVisualStage[key] == stage then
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
        if BearMod.isDebug("RENDER") then
            print("BMHEALTH client_visual_failed id=" .. tostring(key)
                .. " stage=" .. tostring(stage)
                .. " error=" .. tostring(err))
        end
        return false
    end
    if key then healthVisualStage[key] = stage end
    if BearMod.isDebug("RENDER") then
        print("BMHEALTH client_visual id=" .. tostring(key)
            .. " stage=" .. tostring(stage)
            .. " texture=" .. tostring(texture))
    end
    return true
end

local function rememberAnimalBinding(serverId, animal, distance)
    if not animal then return nil end
    local serverKey = tostring(serverId)
    local localKey = localAnimalKey(animal)
    if not localKey then return nil end
    local previous = localAnimalBindings[localKey]
    if previous and previous ~= serverKey then return nil end
    serverAnimalBindings[serverKey] = animal
    localAnimalBindings[localKey] = serverKey
    BearMod.MPActionCompatibility.prepare(animal)
    BearMod.MPActionDiagnostic.snapshot(animal, "bind", "serverId=" .. serverKey)
    print("BMMSYNC client_bind serverId=" .. serverKey
        .. " localId=" .. localKey
        .. " distance=" .. string.format("%.3f", distance or 0))
    return animal
end

-- Identity must come from replicated metadata, never nearest-animal guessing.
local networkEpochs = {}
local function releaseAnimalBinding(key)
    local old=serverAnimalBindings[key]
    if old then
        pcall(function()
            if old.setDeferredMovementEnabled then old:setDeferredMovementEnabled(true) end
        end)
        local localKey=localAnimalKey(old)
        if localKey and localAnimalBindings[localKey]==key then
            localAnimalBindings[localKey]=nil
            healthVisualStage[localKey]=nil
        end
    end
    serverAnimalBindings[key]=nil
end

local function acceptNetworkIdentity(args)
    local key=tostring(args.id)
    local epoch=tonumber(args.netEpoch)
    if not epoch or type(args.netToken)~="string" then return false end
    local old=networkEpochs[key]
    if old and (epoch<old.epoch or (epoch==old.epoch and args.netToken~=old.token)) then return false end
    if not old or epoch>old.epoch then
        releaseAnimalBinding(key)
        movementStreams[key]=nil
        movementSyncReceived[key]=nil
        movementSyncApplied[key]=nil
        movementJumpLogAt[key]=nil
        movementMissingState[key]=nil
        movementStaleState[key]=nil
        attackFacing[key]=nil
        pending[args.id]=nil
        BearMod.ClientVisualEventSync.applied[key]=nil
        BearMod.ClientVisualEventSync.queued[key]=nil
        BearMod.ClientMoveBaselineAt[key]=nil
        networkEpochs[key]={epoch=epoch,token=args.netToken}
        if BearMod.isDebug("MOVEMENT") then
            print("BMNET epoch id="..key.." epoch="..epoch)
        end
    end
    return true
end

local function findAnimal(id, packetX, packetY, packetZ)
    local key=tostring(id)
    local expected=networkEpochs[key]
    if not expected then return nil end
    local cell=getCell and getCell()
    if not cell then return nil end
    local ok,animals=pcall(function() return cell:getAnimals() end)
    if not ok or not animals then return nil end
    local function matches(animal)
        if not isBearAnimal(animal) or not animals:contains(animal) then return false end
        local d=animal:getModData()
        return d.BearModNetworkToken==expected.token
            and tonumber(d.BearModNetworkEpoch)==expected.epoch
    end
    local bound=serverAnimalBindings[key]
    if bound and matches(bound) then return bound end
    releaseAnimalBinding(key)
    local direct=getAnimal and getAnimal(tonumber(id))
    if direct and matches(direct) then return rememberAnimalBinding(key,direct,0) end
    -- Native OnlineID may arrive later than metadata. Match the same identity
    -- in the active list, not a nearby unrelated bear. Wait if ambiguous.
    local found
    for i=0,animals:size()-1 do
        local candidate=animals:get(i)
        if matches(candidate) then
            if found then return nil end
            found=candidate
        end
    end
    if found then return rememberAnimalBinding(key,found,0) end
    return nil
end

local function findZombie(id, packetX, packetY, packetZ)
    local cell = getCell and getCell()
    local zombies = cell and cell:getZombieList()
    if not zombies then return nil end
    local px, py = tonumber(packetX), tonumber(packetY)
    local pz = tonumber(packetZ) or 0
    local nearest, nearestDistance
    for i = 0, zombies:size() - 1 do
        local candidate = zombies:get(i)
        local candidateId
        pcall(function() candidateId = candidate:getOnlineID() end)
        if tostring(candidateId) == tostring(id) then return candidate end
        if px and py and math.floor(candidate:getZ()) == math.floor(pz) then
            local dx, dy = candidate:getX() - px, candidate:getY() - py
            local distance = dx * dx + dy * dy
            if distance <= 2.25 and (not nearestDistance or distance < nearestDistance) then
                nearest, nearestDistance = candidate, distance
            end
        end
    end
    return nearest
end

local function applySyncedLocomotion(bear, mode)
    if not bear or not mode or mode == "keep" then return end
    local special = false
    pcall(function()
        -- Both buffered movement samples and locomotionAnim use this gate.
        -- Only the server's finishHitReactionAnim releases an active stagger;
        -- older walk/run samples must not override its presentation meanwhile.
        -- Position interpolation stays independent and continues normally.
        special = bear:getVariableBoolean("BearModHitStagger")
            or bear:getVariableBoolean("bearAttackRun")
            or bear:getVariableBoolean("bearAttackStand")
            or bear:getVariableBoolean("bearSneak")
            or bear:getVariableBoolean("bearAttackTurn")
            or bear:getVariableBoolean("bearEating")
            or bear:getVariableBoolean("bearAlertRise")
            or bear:getVariableBoolean("bearAlertHind")
            or bear:getVariableBoolean("bearAlertLower")
            or bear:getVariableBoolean("bearDeath")
            or bear:getVariableBoolean("bearOnHook")
    end)
    if special then return end
    pcall(function()
        -- Select the destination first, then release ordinary source nodes.
        if mode == "run" then bear:setVariable("bearChase", true)
        elseif mode == "walk" then bear:setVariable("bearWalk", true)
        elseif mode == "back" then bear:setVariable("bearRetreat", true)
        elseif mode == "hold" then bear:setVariable("bearHold", true)
        elseif mode == "idle" then bear:setVariable("bearRecovery", true) end
        bear:setVariable("animalRunning", false)
        bear:setVariable("bearChase", mode == "run")
        bear:setVariable("bearWalk", mode == "walk")
        bear:setVariable("bearRetreat", mode == "back")
        bear:setVariable("bearHold", mode == "hold")
        bear:setVariable("bearRecovery", mode == "idle")
    end)
end

local function updateMovementSync()
    if BearMod.movementSyncMode() ~= "CUSTOM_STREAM" then
        -- Hot reload safety: release any animal that the old custom stream was
        -- driving. A normal restart reaches this branch with an empty table.
        for _, stream in pairs(movementStreams) do
            local newest = stream.samples and stream.samples[#stream.samples]
            local bear = newest and findAnimal(
                stream.id, newest.x, newest.y, newest.z) or nil
            if bear then
                pcall(function()
                    if bear.setDeferredMovementEnabled then
                        bear:setDeferredMovementEnabled(true)
                    end
                end)
            end
        end
        movementStreams = {}
        movementJumpLogAt = {}
        movementMissingState = {}
        movementStaleState = {}
        return
    end
    local now = getTimestampMs()
    for key, stream in pairs(movementStreams) do
        local samples = stream.samples
        local newest = samples and samples[#samples]
        local bear = newest and findAnimal(
            stream.id, newest.x, newest.y, newest.z) or nil
        if not bear then
            if BearMod.isDebug("MOVEMENT") and movementSyncApplied[key]
                    and not movementMissingState[key] then
                print(string.format(
                    "BMDISAPPEAR client id=%s reason=animal_not_found seq=%s age=%s pos=%.3f,%.3f,%.3f",
                    tostring(stream.id),
                    tostring(newest and newest.sequence or "none"),
                    tostring(newest and math.max(0,
                        now - (newest.receivedAt or now)) or -1),
                    tonumber(newest and newest.x) or -1,
                    tonumber(newest and newest.y) or -1,
                    tonumber(newest and newest.z) or -1))
                movementMissingState[key] = true
            end
            if not newest or now - newest.receivedAt > 3000 then
                movementStreams[key] = nil
                movementJumpLogAt[key] = nil
                movementStaleState[key] = nil
            end
        else
            if movementMissingState[key] then
                if BearMod.isDebug("MOVEMENT") then
                    print(string.format(
                        "BMVISRETURN client id=%s reason=animal_found seq=%s pos=%.3f,%.3f,%.3f",
                        tostring(stream.id), tostring(newest.sequence),
                        bear:getX(), bear:getY(), bear:getZ()))
                end
                movementMissingState[key] = nil
            end
            local renderAt = now - MOVE_INTERP_DELAY_MS
            local left, right
            for i = 1, #samples do
                if samples[i].receivedAt <= renderAt then
                    left = samples[i]
                else
                    right = samples[i]
                    break
                end
            end

            local x, y, z, fx, fy, mode
            if not left then
                local sample = samples[1]
                x, y, z = sample.x, sample.y, sample.z
                fx, fy, mode = sample.fx, sample.fy, sample.mode
            elseif right then
                local span = right.receivedAt - left.receivedAt
                local alpha = span > 0 and ((renderAt - left.receivedAt) / span) or 0
                alpha = math.max(0, math.min(1, alpha))
                x = left.x + (right.x - left.x) * alpha
                y = left.y + (right.y - left.y) * alpha
                z = left.z + (right.z - left.z) * alpha
                fx = (left.fx or 0) + ((right.fx or 0) - (left.fx or 0)) * alpha
                fy = (left.fy or 0) + ((right.fy or 0) - (left.fy or 0)) * alpha
                mode = right.mode or left.mode
            else
                x, y, z = left.x, left.y, left.z
                fx, fy, mode = left.fx, left.fy, left.mode
                local previous = samples[#samples - 1]
                local ahead = renderAt - left.receivedAt
                if previous and ahead > 0 then
                    local span = left.receivedAt - previous.receivedAt
                    if span > 0 then
                        local factor = math.min(ahead, MOVE_EXTRAP_MAX_MS) / span
                        x = left.x + (left.x - previous.x) * factor
                        y = left.y + (left.y - previous.y) * factor
                        z = left.z + (left.z - previous.z) * factor
                    end
                end
            end

            -- Movement interpolation intentionally lags by 100 ms. During an
            -- attack that makes its old locomotion heading win over the newer
            -- strike heading and can render the swipe backwards. Keep the
            -- direction committed by the attack event until its completion.
            local committed = attackFacing[key]
            if committed and now < committed.untilAt then
                fx, fy = committed.fx, committed.fy
                if committed.swipeTiming then
                    fx, fy = BearMod.CombatTiming.swipeHeading(
                        committed.swipeTiming, now-committed.startedAt, fx, fy)
                end
            elseif committed then
                attackFacing[key] = nil
            end

            local beforeX, beforeY
            pcall(function()
                beforeX, beforeY = bear:getX(), bear:getY()
            end)
            local correctionDistance = -1
            if beforeX and beforeY then
                local correctionX, correctionY = beforeX - x, beforeY - y
                correctionDistance = math.sqrt(
                    correctionX * correctionX + correctionY * correctionY)
            end
            if BearMod.isDebug("MOVEMENT")
                    and correctionDistance >= MOVE_JUMP_DIAGNOSTIC_TILES
                    and now >= (movementJumpLogAt[key] or 0) then
                print(string.format(
                    "BMJUMP client id=%s seq=%s correction=%.3f local=%.3f,%.3f target=%.3f,%.3f newest=%.3f,%.3f age=%d buffer=%d",
                    tostring(stream.id), tostring(newest.sequence),
                    correctionDistance, beforeX, beforeY, x, y,
                    newest.x, newest.y,
                    math.max(0, now - (newest.receivedAt or now)), #samples))
                movementJumpLogAt[key] = now + MOVE_JUMP_LOG_THROTTLE_MS
            end
            pcall(function()
                if fx and fy and fx * fx + fy * fy > 0.0001 then
                    local length = math.sqrt(fx * fx + fy * fy)
                    fx, fy = fx / length, fy / length
                    bear:setForwardDirection(fx, fy)
                    if bear.setTargetAndCurrentDirection then
                        bear:setTargetAndCurrentDirection(fx, fy)
                    end
                end
                bear:setX(x); bear:setY(y)
                bear:setNextX(x); bear:setNextY(y)
                if bear.setZ then bear:setZ(z or 0) end
                if bear.setNextZ then bear:setNextZ(z or 0) end
                -- Ordinary packets only adjust the render transform. If a
                -- client fell far behind (late load or packet gap), also repair
                -- its owning square once so the next frames start from the
                -- correct native baseline instead of producing a later warp.
                if correctionDistance >= MOVE_HARD_CORRECTION_TILES then
                    local cell = getCell and getCell() or nil
                    local square = cell and cell:getGridSquare(
                        math.floor(x), math.floor(y), math.floor(z or 0)) or nil
                    if square and bear:getSquare() ~= square then
                        bear:setCurrent(square)
                    end
                end
                if bear.setDeferredMovementEnabled then
                    bear:setDeferredMovementEnabled(false)
                end
                if bear.setMaxTwist then bear:setMaxTwist(0) end
            end)
            applySyncedLocomotion(bear, mode)
            if BearMod.MPActionDiagnostic and BearMod.MPActionDiagnostic.motion then
                BearMod.MPActionDiagnostic.motion(bear, now, mode, newest.sequence,
                    math.max(0, now - (newest.receivedAt or now)), correctionDistance,
                    fx, fy, committed ~= nil and now < committed.untilAt)
            end
            if BearMod.isDebug("MOVEMENT")
                    and now >= (BearMod.ClientMoveBaselineAt[key] or 0) then
                local error = -1
                if beforeX and beforeY then
                    local dx, dy = beforeX - newest.x, beforeY - newest.y
                    error = math.sqrt(dx * dx + dy * dy)
                end
                print(string.format(
                    "BMBASE client id=%s seq=%s mode=%s error=%.3f age=%d buffer=%d correction=%s",
                    tostring(stream.id), tostring(newest.sequence),
                    tostring(mode), error,
                    math.max(0, now - (newest.receivedAt or now)), #samples,
                    correctionDistance >= MOVE_HARD_CORRECTION_TILES
                        and "hard" or "smooth"))
                BearMod.ClientMoveBaselineAt[key] = now + 2000
            end
            if not movementSyncApplied[key] then
                print("BMMSYNC client_first_apply id=" .. tostring(stream.id)
                    .. " seq=" .. tostring(newest.sequence)
                    .. " pos=" .. string.format("%.3f,%.3f", x, y))
                movementSyncApplied[key] = true
            end

            while #samples > 2 and samples[2].receivedAt < renderAt do
                table.remove(samples, 1)
            end
            local streamAge = now - newest.receivedAt
            if streamAge > MOVE_STREAM_RELEASE_MS then
                if BearMod.isDebug("MOVEMENT") then
                    print(string.format(
                        "BMDISAPPEAR client id=%s reason=stream_timeout seq=%s age=%d pos=%.3f,%.3f,%.3f",
                        tostring(stream.id), tostring(newest.sequence),
                        math.max(0, streamAge),
                        newest.x, newest.y, newest.z))
                end
                pcall(function()
                    if bear.setDeferredMovementEnabled then
                        bear:setDeferredMovementEnabled(true)
                    end
                end)
                movementStreams[key] = nil
                movementJumpLogAt[key] = nil
                movementMissingState[key] = nil
                movementStaleState[key] = nil
            elseif streamAge > MOVE_STREAM_STALE_MS then
                -- Keep custom ownership and the last locomotion selector.
                -- Releasing here lets native replication reset the Bear37
                -- transform; the next custom packet then appears as a warp.
                if not movementStaleState[key] then
                    movementStaleState[key] = now
                    if BearMod.isDebug("MOVEMENT") then
                        print(string.format(
                            "BMSTREAMGAP client id=%s action=hold seq=%s age=%d mode=%s",
                            tostring(stream.id), tostring(newest.sequence),
                            math.max(0, streamAge), tostring(mode)))
                    end
                end
            elseif movementStaleState[key] then
                if BearMod.isDebug("MOVEMENT") then
                    print(string.format(
                        "BMSTREAMRESUME client id=%s seq=%s gap=%d age=%d",
                        tostring(stream.id), tostring(newest.sequence),
                        math.max(0, now - movementStaleState[key]),
                        math.max(0, streamAge)))
                end
                movementStaleState[key] = nil
            end
        end
    end
end

local function onServerCommand(module, command, args)
    if module ~= "BearMod" or not args then return end
    if (command=="moveSync" or BearMod.VisualEventCommands[command])
            and not acceptNetworkIdentity(args) then return end
    if command == "zombieForgetBear" then
        local zombie = findZombie(args.zombieId, args.x, args.y, args.z)
        if zombie then
            local state = zombieAggroUntil[zombie]
            pcall(function()
                local current = zombie:getTarget()
                if state and current == state.bear then zombie:setTarget(nil) end
                zombie:setVariable("bearBite", false)
            end)
            zombieAggroUntil[zombie] = nil
            zombieBiteUntil[zombie] = nil
        end
        return
    end
    if command == "zombieAggro" or command == "zombieBite" then
        local zombie = findZombie(args.zombieId, args.x, args.y, args.z)
        local bear = findAnimal(args.bearId, args.bearX, args.bearY, args.bearZ)
        if zombie and bear then
            pcall(function()
                zombie:setTarget(bear)
                zombie:faceThisObject(bear)
                zombie:setTargetSeenTime(1.0)
                if command == "zombieAggro" and args.path == true then
                    zombie:pathToCharacter(bear)
                end
                if command == "zombieBite" then
                    zombie:setVariable("bearBite", true)
                end
            end)
            if command == "zombieBite" then
                zombieBiteUntil[zombie] = {
                    untilAt = getTimestampMs() + (tonumber(args.duration) or 900),
                    bear = bear,
                }
                if BearMod.isDebug("AI") then
                    local action = "unknown"
                    pcall(function()
                        action = tostring(zombie:getCurrentActionContextStateName())
                    end)
                    print("BMZBITE client_start zombie=" .. tostring(args.zombieId)
                        .. " bear=" .. tostring(args.bearId)
                        .. " action=" .. action)
                end
            else
                zombieAggroUntil[zombie] = {
                    untilAt = getTimestampMs() + (tonumber(args.duration) or 1250),
                    bear = bear,
                }
            end
        end
        return
    end
    if command == "zombieHit" then
        local victim = findZombie(args.zombieId, args.x, args.y, args.z)
        if victim then
            pcall(function()
                if args.lethal == true then
                    victim:setHealth(0)
                elseif args.reaction == "knockdown" then
                    victim:knockDown(false)
                    victim:setPlayerAttackPosition("FRONT")
                else
                    victim:setPlayerAttackPosition("FRONT")
                    victim:setHitReaction(args.reaction or "HeadLeft")
                end
            end)
        end
        return
    end
    local bear = findAnimal(args.id, args.x, args.y, args.z)
    if command == "moveSync" then
        if BearMod.movementSyncMode() ~= "CUSTOM_STREAM" then return end
        local key = tostring(args.id)
        local sequence = tonumber(args.seq) or 0
        local stream = movementStreams[key]
        if not stream then
            stream = { id = args.id, samples = {}, lastSequence = -1 }
            movementStreams[key] = stream
        end
        if sequence <= (stream.lastSequence or -1) then return end
        stream.lastSequence = sequence
        local samples = stream.samples
        samples[#samples + 1] = {
            sequence = sequence,
            x = tonumber(args.x) or (bear and bear:getX()) or 0,
            y = tonumber(args.y) or (bear and bear:getY()) or 0,
            z = tonumber(args.z) or (bear and bear:getZ()) or 0,
            fx = tonumber(args.fx), fy = tonumber(args.fy),
            mode = args.mode or "keep",
            receivedAt = getTimestampMs(),
        }
        while #samples > MOVE_STREAM_BUFFER do table.remove(samples, 1) end
        if not movementSyncReceived[key] then
            print("BMMSYNC client_first_recv id=" .. tostring(args.id)
                .. " seq=" .. tostring(sequence)
                .. " bear=" .. tostring(bear ~= nil)
                .. " pos=" .. tostring(args.x) .. "," .. tostring(args.y))
            movementSyncReceived[key] = true
        end
        return
    end
    if command == "structureBreakSound" then
        -- Animal replication can briefly lag behind the server command. Do not
        -- discard the crash in that case; the local player emitter is a safe
        -- positional fallback for the player who must hear the impact.
        local source = bear or (getSpecificPlayer and getSpecificPlayer(0))
        if source then
            pcall(function() source:getEmitter():playSound("WoodGateSmallBreak") end)
        end
        return
    end
    if command == "alertSound" then
        -- [KentuckyExpress] A bear this client has not loaded (or not matched
        -- yet) used to drop the growl silently while nearby zombies still came.
        -- Fall back to a world emitter at the position sent by the server.
        local played = false
        if bear then
            local emitter = bear:getEmitter()
            played = pcall(function() emitter:playSoundImpl("BearModAlertGrowl", nil) end)
            if not played then
                played = pcall(function() emitter:playSound("BearModAlertGrowl") end)
            end
        end
        local x, y = tonumber(args.x), tonumber(args.y)
        if not played and x and y then
            local z = tonumber(args.z) or 0
            played = pcall(function()
                getWorld():getFreeEmitter(x, y, z):playSound("BearModAlertGrowl")
            end)
            print(string.format("BMSOUND client_growl_fallback id=%s pos=%.1f,%.1f,%.0f played=%s",
                tostring(args.id), x, y, z, tostring(played)))
        end
        return
    end
    if BearMod.VisualEventCommands[command] then
        local sync = BearMod.ClientVisualEventSync
        local key = tostring(args.id)
        local sequence = tonumber(args.eventSeq) or 0
        local applied = tonumber(sync.applied[key]) or -1
        if sequence <= applied then
            if BearMod.isDebug("RENDER") then
                print("BMEVENT client_drop id=" .. key
                    .. " seq=" .. tostring(sequence)
                    .. " applied=" .. tostring(applied)
                    .. " command=" .. tostring(command))
            end
            return
        end
        if not bear then
            local queued = sync.queued[key]
            if not queued or sequence > (queued.sequence or -1) then
                sync.queued[key] = {
                    command = command, args = args, sequence = sequence,
                    queuedAt = getTimestampMs(), nextTryAt = 0,
                }
                if BearMod.isDebug("RENDER") then
                    print("BMEVENT client_queue id=" .. key
                        .. " seq=" .. tostring(sequence)
                        .. " command=" .. tostring(command))
                end
            end
            return
        end
        sync.applied[key] = sequence
        local queued = sync.queued[key]
        if queued and (queued.sequence or -1) <= sequence then
            sync.queued[key] = nil
        end
        if BearMod.isDebug("RENDER") then
            print("BMEVENT client_apply id=" .. key
                .. " seq=" .. tostring(sequence)
                .. " command=" .. tostring(command))
        end
    end
    if not bear then return end
    if command == "healthVisual" then
        applyHealthVisual(bear, args.stage, args.texture)
        return
    end
    if command == "locomotionAnim" then
        applySyncedLocomotion(bear, args.mode or "keep")
        return
    end
    if command == "alertAnim" then
        local phase = args.phase or ""
        pcall(function()
            if phase == "rise" then bear:setVariable("bearAlertRise", true) end
            if phase == "hind" then bear:setVariable("bearAlertHind", true) end
            if phase == "lower" then bear:setVariable("bearAlertLower", true) end
            bear:setVariable("bearAlertRise", phase == "rise")
            bear:setVariable("bearAlertHind", phase == "hind")
            bear:setVariable("bearAlertLower", phase == "lower")
            if phase ~= "" then
                bear:setVariable("bearWalk", false)
                bear:setVariable("bearChase", false)
                bear:setVariable("bearHold", false)
                bear:setVariable("bearRecovery", false)
            end
        end)
        return
    end
    if command == "specialAnim" then
        local selector = args.selector or ""
        if selector == "turn" then
            -- Turn owns facing now: allow server turn headings through the
            -- movement buffer instead of keeping the preceding strike heading.
            attackFacing[tostring(args.id)] = nil
            pending[args.id] = nil
            BearMod.AttackPhase.begin(bear, "turn")
        end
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
        return
    end
    if command == "finishSpecialAnim" then
        pcall(function()
            bear:setVariable("bearWalk", args.mode == "walk")
            bear:setVariable("bearChase", args.mode == "run")
            bear:setVariable("bearRecovery", args.mode == "idle")
            bear:setVariable("bearAttackTurn", false)
            bear:setVariable("bearEating", false)
        end)
        return
    end
    if (SUPPRESS_ATTACK_VISUALS and command == "attackAnim")
        or (SUPPRESS_RECOVERY_VISUALS and command == "recoveryAnim") then
        pcall(function()
            bear:setVariable("bearAttackRun", false)
            bear:setVariable("bearAttackStand", false)
            bear:setVariable("bearAttackTurn", false)
            bear:setVariable("bearEating", false)
            bear:setVariable("bearRecovery", false)
        end)
        pending[args.id] = nil
        return
    end
    if command == "recoveryAnim" then
        pcall(function()
            if args.enabled == true then
                -- Destination first, matching the authoritative server handoff.
                bear:setVariable("bearRecovery", true)
                bear:setVariable("bearAttackRun", false)
                bear:setVariable("bearAttackStand", false)
                pending[args.id] = nil
            end
            bear:setVariable("bearRecovery", args.enabled == true)
        end)
        return
    end
    if command == "retreatAnim" then
        pcall(function()
            if args.enabled == true then
                bear:setVariable("bearRetreat", true)
                bear:setVariable("bearRecovery", false)
                bear:setVariable("bearHold", false)
                bear:setVariable("bearWalk", false)
                bear:setVariable("bearChase", false)
            else
                bear:setVariable("bearRetreat", false)
            end
        end)
        return
    end
    if command == "holdAnim" then
        pcall(function()
            if args.enabled == true then
                -- Destination first, source second. Hold is the authored
                -- standing breathing loop, so the bear remains visibly alive.
                bear:setVariable("bearHold", true)
                bear:setVariable("bearRecovery", false)
                bear:setVariable("bearWalk", false)
                bear:setVariable("bearChase", false)
            else
                bear:setVariable("bearHold", false)
            end
        end)
        return
    end
    if command == "hitReactionAnim" then
        pcall(function()
            -- Select the guarded Bear37 resting pose before releasing custom
            -- selectors so Bear37 always has a valid destination pose.
            bear:setVariable("BearModHitStagger", true)
            bear:setHitReaction("hitreact")
            bear:setVariable("bearHold", true)
            bear:setVariable("bearSneak", false)
            bear:setVariable("bPathfind", false)
            bear:setVariable("bMoving", false)
            -- Native isAnimalAttacking/isAnimalEating are read-only callbacks.
            -- Interrupt our writable Bear37 selectors below instead.
            bear:setVariable("animalRunning", false)
            bear:setVariable("bearChase", false)
            bear:setVariable("bearWalk", false)
            bear:setVariable("bearRecovery", false)
            bear:setVariable("bearAttackRun", false)
            bear:setVariable("bearAttackStand", false)
            bear:setVariable("bearAttackTurn", false)
            bear:setVariable("bearEating", false)
            -- A hit can interrupt any point of the upright ALERT sequence.
            -- Hold/hitreact is already selected above, so releasing these
            -- selectors cannot create a selectors=none render frame.
            bear:setVariable("bearAlertRise", false)
            bear:setVariable("bearAlertHind", false)
            bear:setVariable("bearAlertLower", false)
            bear:stopAllMovementNow()
        end)
        pending[args.id] = nil
        attackFacing[tostring(args.id)] = nil
        return
    end
    if command == "finishHitReactionAnim" then
        pcall(function()
            bear:setVariable("bearHold", true)
            bear:setVariable("BearModHitStagger", false)
            bear:setVariable("bearRecovery", false)
            bear:setVariable("bearWalk", false)
            bear:setVariable("bearChase", false)
            bear:setVariable("bearAttackRun", false)
            bear:setVariable("bearAttackStand", false)
        end)
        BearMod.HitStateRelease.finish(bear)
        return
    end
    if command == "deathAnim" then
        pcall(function()
            -- Terminal destination first, then release every live selector.
            bear:setVariable("bearDeath", true)
            bear:setVariable("bearSneak", false)
            bear:setVariable("BearModHitStagger", false)
            bear:setVariable("bearAlertRise", false)
            bear:setVariable("bearAlertHind", false)
            bear:setVariable("bearAlertLower", false)
            bear:setVariable("bearRetreat", false)
            bear:setVariable("animalRunning", false)
            bear:setVariable("bearChase", false)
            bear:setVariable("bearWalk", false)
            bear:setVariable("bearHold", false)
            bear:setVariable("bearRecovery", false)
            bear:setVariable("bearAttackRun", false)
            bear:setVariable("bearAttackStand", false)
            bear:setVariable("bearAttackTurn", false)
            bear:setVariable("bearEating", false)
        end)
        pending[args.id] = nil
        return
    end
    if command == "finishAttackAnim" then
        pcall(function()
            bear:setVariable("bearRetreat", false)
            bear:setVariable("animalRunning", false)
            if args.mode == "run" then bear:setVariable("animalSpeed", 1.0) end
            -- Mirror the server's gapless destination-first handoff.
            bear:setVariable("bearHold", args.mode == "hold")
            bear:setVariable("bearRecovery", args.mode == "idle")
            bear:setVariable("bearWalk", args.mode == "walk")
            bear:setVariable("bearChase", args.mode == "run")
            bear:setVariable("bearSneak", false)
            bear:setVariable("bearAttackRun", false)
            bear:setVariable("bearAttackStand", false)
        end)
        pending[args.id] = nil
        attackFacing[tostring(args.id)] = nil
        return
    end
    if command == "swipeTurn" then
        local facing = attackFacing[tostring(args.id)]
        if facing and facing.swipeTiming
                and facing.swipeTiming.turnToken == args.token then
            -- Update facing only: do not restart the clip/phase clock.
            facing.swipeTiming.turnDegrees = tonumber(args.turnDegrees) or 0
        end
        return
    end
    if command ~= "attackAnim" then return end
    local attackRun = args.attackType == "run"
    local attackStand = args.attackType == "stand"
    local attackSneak = args.attackType == "sneak" or args.attackType == "sneak_walk"
    if attackRun or attackStand then BearMod.AttackPhase.begin(bear, args.attackType, args.swipeTiming) end
    if attackSneak then
        BearMod.AttackPhase.begin(bear, args.attackType, nil, args.telegraphMs, args.sneakWalkSpeed)
    end
    local fx, fy = tonumber(args.fx), tonumber(args.fy)
    if fx and fy and fx * fx + fy * fy > 0.0001 then
        local length = math.sqrt(fx * fx + fy * fy)
        fx, fy = fx / length, fy / length
        attackFacing[tostring(args.id)] = {
            fx = fx, fy = fy, untilAt = getTimestampMs() + math.max(2400, args.swipeTiming and args.swipeTiming.totalMs + 500 or 0),
            startedAt = getTimestampMs(), swipeTiming = args.swipeTiming,
        }
    end
    pcall(function()
        if fx and fy then
            bear:setForwardDirection(fx, fy)
            if bear.setTargetAndCurrentDirection then
                bear:setTargetAndCurrentDirection(fx, fy)
            end
        end
        -- Destination first. An explicit attack cancel uses Hold as its safe
        -- standing-breathing destination instead of clearing every selector.
        if attackRun then
            bear:setVariable("bearAttackRun", true)
        elseif attackStand then
            bear:setVariable("BearModSwipeLeft", args.swipeTiming ~= nil and args.swipeTiming.side == "left")
            bear:setVariable("BearModSwipePhased", args.swipeTiming ~= nil)
            bear:setVariable("bearAttackStand", true)
        elseif attackSneak then
            bear:setVariable("BearModTelegraphSpeed", 1600 / math.max(150, tonumber(args.telegraphMs) or 1600))
            bear:setVariable("BearModSneakWalkSpeed", tonumber(args.sneakWalkSpeed) or 0.75)
            bear:setVariable("BearModSneakWalking", args.attackType == "sneak_walk")
            bear:setVariable("bearSneak", true)
        else
            bear:setVariable("bearHold", true)
        end
        bear:setVariable("bearAlertRise", false)
        bear:setVariable("bearAlertHind", false)
        bear:setVariable("bearAlertLower", false)
        bear:setVariable("bearRetreat", false)
        bear:setVariable("bearRecovery", false)
        bear:setVariable("bearHold", not attackRun and not attackStand and not attackSneak)
        bear:setVariable("bearSneak", attackSneak)
        bear:setVariable("bearAttackRun", attackRun)
        bear:setVariable("bearAttackStand", attackStand)
        bear:setVariable("bearAttackTurn", false)
        bear:setVariable("bearEating", false)
        -- Destination attack/hold is already selected. Do not leave stale
        -- locomotion eligible while native idle/walk roots change in MP.
        bear:setVariable("bearChase", false)
        bear:setVariable("bearWalk", false)
    end)
    -- Server normally clears at 1450 ms. This is only a stale-command safety
    -- timeout, so keep it beyond the full cooldown instead of forcing an
    -- independent mid-transition clear on multiplayer clients.
    if args.attackType == "run" or args.attackType == "stand" then
        pending[args.id] = getTimestampMs() + math.max(2400, args.swipeTiming and args.swipeTiming.totalMs + 1500 or 0)
    else
        pending[args.id] = nil
    end
end

function BearMod.replayQueuedVisualEvents()
    local now = getTimestampMs()
    local queuedEvents = BearMod.ClientVisualEventSync.queued
    for key, event in pairs(queuedEvents) do
        if now - (event.queuedAt or now) > 15000 then
            queuedEvents[key] = nil
            if BearMod.isDebug("RENDER") then
                print("BMEVENT client_expire id=" .. tostring(key)
                    .. " seq=" .. tostring(event.sequence)
                    .. " command=" .. tostring(event.command))
            end
        elseif now >= (event.nextTryAt or 0) then
            event.nextTryAt = now + 100
            local args = event.args
            local bear = findAnimal(args.id, args.x, args.y, args.z)
            if bear then
                queuedEvents[key] = nil
                if BearMod.isDebug("RENDER") then
                    print("BMEVENT client_replay id=" .. tostring(key)
                        .. " seq=" .. tostring(event.sequence)
                        .. " command=" .. tostring(event.command))
                end
                onServerCommand("BearMod", event.command, args)
            end
        end
    end
end

local function clearStale()
    local now = getTimestampMs()
    for zombie, state in pairs(zombieAggroUntil) do
        if now >= state.untilAt then
            pcall(function()
                if zombie:getTarget() == state.bear then zombie:setTarget(nil) end
            end)
            zombieAggroUntil[zombie] = nil
        elseif state.bear then
            pcall(function()
                zombie:setTarget(state.bear)
                zombie:setTargetSeenTime(1.0)
            end)
        end
    end
    for zombie, state in pairs(zombieBiteUntil) do
        if now >= state.untilAt then
            pcall(function() zombie:setVariable("bearBite", false) end)
            zombieBiteUntil[zombie] = nil
        else
            -- Native zombie replication can update its facing after the custom
            -- bite packet. Reassert both the target and direction for the short
            -- authored bite window so it cannot bite empty space or turn away.
            local bear = state.bear
            if bear then pcall(function()
                local dx, dy = bear:getX() - zombie:getX(), bear:getY() - zombie:getY()
                local length = math.sqrt(dx * dx + dy * dy)
                if length > 0.0001 then
                    dx, dy = dx / length, dy / length
                    zombie:setForwardDirection(dx, dy)
                    if zombie.setTargetAndCurrentDirection then
                        zombie:setTargetAndCurrentDirection(dx, dy)
                    end
                end
                zombie:setTarget(bear)
                zombie:setVariable("bearBite", true)
            end) end
        end
    end
    for id, deadline in pairs(pending) do
        if now >= deadline then
            local bear = findAnimal(id)
            if bear then pcall(function()
                -- A dropped server completion command must still end in a valid
                -- Bear37 pose. Hold is safer than independently clearing attack.
                bear:setVariable("bearHold", true)
                bear:setVariable("bearAttackRun", false)
                bear:setVariable("bearAttackStand", false)
            end) end
            pending[id] = nil
            attackFacing[tostring(id)] = nil
        end
    end
end

local function isBear(animal)
    local animalType
    pcall(function() animalType = animal:getAnimalType() end)
    return animalType == "bearmale"
        or animalType == "bearfemale"
        or animalType == "bearcub"
end

-- Project Zomboid can drive a moving animal's target alpha to zero when its
-- already-seen square leaves the player's facing cone. Preserve normal wall
-- occlusion: only hold BearMod bears visible when the square is still marked
-- seen and could-see, but current can-see dropped solely with view direction.
local function maintainBearVisibility()
    local player = getPlayer and getPlayer() or nil
    local cell = getCell and getCell() or nil
    if not player or not cell then return end
    local playerNum = 0
    pcall(function() playerNum = player:getPlayerNum() end)
    local ok, animals = pcall(function() return cell:getAnimals() end)
    if not ok or not animals then return end

    for i = 0, animals:size() - 1 do
        local bear = animals:get(i)
        if bear and isBear(bear) then
            local id = tostring(bear:getAnimalID())
            local healthStage
            pcall(function()
                healthStage = bear:getModData().BearModHealthStage
            end)
            if healthStage then applyHealthVisual(bear, healthStage) end
            local square = bear:getSquare()
            local alive = true
            pcall(function() alive = not bear:isDead() end)
            local onHook = false
            pcall(function()
                onHook = bear:isOnHook()
                    or bear:getModData().BearModOnHookVisual == true
            end)
            if onHook and hookVisualState[id] ~= true then
                pcall(function()
                    -- Bear's custom selector bypasses a native ActionGroup
                    -- transition that does not reliably enter onhook for this
                    -- custom animal type.  Destination first, sources second.
                    bear:setVariable("bearOnHook", true)
                    bear:setVariable("onhook", true)
                    bear:setVariable("bPathfind", false)
                    bear:setVariable("bMoving", false)
                    bear:setVariable("animalRunning", false)
                    bear:setVariable("bearChase", false)
                    bear:setVariable("bearWalk", false)
                    bear:setVariable("bearHold", false)
                    bear:setVariable("bearRecovery", false)
                    bear:setVariable("bearAttackRun", false)
                    bear:setVariable("bearAttackStand", false)
                    bear:setVariable("bearAttackTurn", false)
                    bear:setVariable("bearEating", false)
                end)
                local actionState = "unknown"
                pcall(function()
                    actionState = tostring(
                        bear:getCurrentActionContextStateName())
                end)
                if DEBUG_RENDER then
                    print("BMHOOKVIS id=" .. id .. " onHook=1 action="
                        .. actionState)
                end
                hookVisualState[id] = true
            elseif not onHook and hookVisualState[id] == true then
                pcall(function() bear:setVariable("bearOnHook", false) end)
                hookVisualState[id] = nil
            end
            local alpha, targetAlpha = 1.0, 1.0
            local seen, couldSee, canSee = false, false, false
            pcall(function()
                alpha = bear:getAlpha(playerNum)
                targetAlpha = bear:getTargetAlpha(playerNum)
                if square then
                    seen = square:isSeen(playerNum)
                    couldSee = square:isCouldSee(playerNum)
                    canSee = square:isCanSee(playerNum)
                end
            end)
            local disappearReason
            if alive and not onHook and not square then
                disappearReason = "square_nil"
            elseif alive and not onHook
                    and (alpha <= 0.05 or targetAlpha <= 0.05) then
                disappearReason = "alpha_low"
            end
            if disappearReason and not renderMissingState[id] then
                if DEBUG_RENDER then
                    print(string.format(
                        "BMDISAPPEAR client localId=%s reason=%s alpha=%.3f targetAlpha=%.3f square=%s seen=%s couldSee=%s canSee=%s pos=%.3f,%.3f,%.3f",
                        id, disappearReason, alpha, targetAlpha,
                        tostring(square ~= nil), tostring(seen),
                        tostring(couldSee), tostring(canSee),
                        bear:getX(), bear:getY(), bear:getZ()))
                end
                renderMissingState[id] = disappearReason
            elseif not disappearReason and renderMissingState[id] then
                if DEBUG_RENDER then
                    print(string.format(
                        "BMVISRETURN client localId=%s reason=%s alpha=%.3f targetAlpha=%.3f pos=%.3f,%.3f,%.3f",
                        id, tostring(renderMissingState[id]), alpha,
                        targetAlpha, bear:getX(), bear:getY(), bear:getZ()))
                end
                renderMissingState[id] = nil
            end
            local preserve = false
            if alive and square then
                preserve = seen and couldSee and not canSee
            end
            if preserve then
                if alpha < 0.99 or targetAlpha < 0.99 then
                    pcall(function()
                        bear:setTargetAlpha(playerNum, 1.0)
                        bear:setAlpha(playerNum, 1.0)
                    end)
                    if DEBUG_RENDER and not visibilityGuarded[id] then
                        print(string.format(
                            "BMVISGUARD id=%s alpha=%.3f targetAlpha=%.3f",
                            id, alpha, targetAlpha))
                    end
                    visibilityGuarded[id] = true
                end
            else
                visibilityGuarded[id] = nil
            end
        end
    end
end

Events.OnServerCommand.Add(BearMod.ClientPerf.wrap("BearMod_AttackClient.OnServerCommand.onServerCommand", onServerCommand))
Events.OnTick.Add(BearMod.ClientPerf.wrap("BearMod_AttackClient.OnTick.clearStale", clearStale))
Events.OnTick.Add(BearMod.ClientPerf.wrap("BearMod_AttackClient.OnTick.updateMovementSync", updateMovementSync))
Events.OnTick.Add(BearMod.ClientPerf.wrap("BearMod_AttackClient.OnTick.BearMod.replayQueuedVisualEvents", BearMod.replayQueuedVisualEvents))
-- Network interpolation may run after the simulation tick.  Reapply the
-- visual snapshot immediately before rendering so it cannot restore the
-- remote animal's stale native position for the displayed frame.
Events.OnRenderTick.Add(BearMod.ClientPerf.wrap("BearMod_AttackClient.OnRenderTick.updateMovementSync", updateMovementSync))
Events.OnTick.Add(BearMod.ClientPerf.wrap("BearMod_AttackClient.OnTick.maintainBearVisibility", maintainBearVisibility))
