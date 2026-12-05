require "UndeadWildlife_Core"

local ATTACK_RANGE_SQUARES = 1.3
local DEFAULT_ATTACK_COOLDOWN_TICKS = 50
local SMALL_ATTACK_COOLDOWN_TICKS = 70
local LARGE_ATTACK_COOLDOWN_TICKS = 40
local KNOCKBACK_RETREAT_TICKS = 30
local KNOCKBACK_RETREAT_DISTANCE = 2.5
local UPDATE_INTERVAL = 10
local STOMP_DAMAGE = 0.34
local MP_REPATH_TICKS = 10
local MP_REACH_ALLOWANCE = 0.35
local MP_ATTACK_START_RANGE = 0.9
local updateCounter = 0
local attackStates = setmetatable({}, { __mode = "k" })
local mpPlayerPositions = setmetatable({}, { __mode = "k" })
local networkPacket
local packetType

if isServer() then
    pcall(function()
        networkPacket = luajava.bindClass("zombie.network.packets.INetworkPacket")
        packetType = luajava.bindClass("zombie.network.PacketTypes$PacketType")
    end)
end

local SMALL_ATTACK_TYPES = {
    infectedrat = true,
    undeadrat = true,
    undeadratnohead = true,
    infectedchicken = true,
    undeadchicken = true,
    undeadchickennohead = true,
    infectedcockerel = true,
    undeadcockerel = true,
    undeadcockerelnohead = true,
    infectedrabbit = true,
    undeadrabbit = true,
    undeadrabbitnohead = true,
    undeadrabkitten = true,
    undeadrabkittennohead = true,
    undeadturkeypoult = true,
    undeadturkeypoultnohead = true,
    infectedraccoon = true,
    undeadraccoon = true,
    undeadraccoonnohead = true,
}

local LARGE_ATTACK_TYPES = {
    infectedfarmpig = true,
    undeadfarmpig = true,
    undeadpig = true,
    infecteddeerstag = true,
    undeaddeerstag = true,
    undeaddeerstagfullhead = true,
    infectedcow = true,
    undeadcow = true,
    undeadcownohead = true,
    infectedbull = true,
    undeadbull = true,
    undeadbullnohead = true,
}

local STOMP_TYPES = {
    infectedrat = true,
    undeadrat = true,
    undeadratnohead = true,
    infectedchicken = true,
    undeadchicken = true,
    undeadchickennohead = true,
    infectedcockerel = true,
    undeadcockerel = true,
    undeadcockerelnohead = true,
    infectedrabbit = true,
    undeadrabbit = true,
    undeadrabbitnohead = true,
    undeadrabkitten = true,
    undeadrabkittennohead = true,
    undeadturkeypoult = true,
    undeadturkeypoultnohead = true,
}

local PUSH_RESPONSE = {
    infectedrat = { 48, 4.0 }, undeadrat = { 48, 4.0 },
    infectedchicken = { 45, 3.5 }, undeadchicken = { 45, 3.5 },
    infectedcockerel = { 45, 3.5 }, undeadcockerel = { 45, 3.5 },
    infectedrabbit = { 45, 3.5 }, undeadrabbit = { 45, 3.5 },
    infectedraccoon = { 40, 3.0 }, undeadraccoon = { 40, 3.0 },
    infectedturkey = { 38, 2.8 }, undeadturkey = { 38, 2.8 },
    infectedewe = { 32, 2.2 }, undeadewe = { 32, 2.2 },
    infectedram = { 28, 1.8 }, undeadram = { 28, 1.8 },
    infectedlamb = { 40, 3.0 }, undeadlamb = { 40, 3.0 },
    infectedpiglet = { 40, 3.0 }, undeadpiglet = { 40, 3.0 },
    infectedfarmpig = { 25, 1.5 }, undeadfarmpig = { 25, 1.5 },
    infecteddeerdoe = { 30, 2.0 }, undeaddeerdoe = { 30, 2.0 },
    infecteddeerstag = { 24, 1.5 }, undeaddeerstag = { 24, 1.5 },
    infectedcowcalf = { 30, 2.0 }, undeadcowcalf = { 30, 2.0 },
    infectedcow = { 16, 0.8 }, undeadcow = { 16, 0.8 },
    infectedbull = { 10, 0.4 }, undeadbull = { 10, 0.4 },
}

local function getAttackCooldown(animalType)
    if SMALL_ATTACK_TYPES[animalType] then
        return SMALL_ATTACK_COOLDOWN_TICKS
    end
    if LARGE_ATTACK_TYPES[animalType] then
        return LARGE_ATTACK_COOLDOWN_TICKS
    end
    return DEFAULT_ATTACK_COOLDOWN_TICKS
end

local function getOption(name, default)
    -- [KentuckyExpress] Fixed values from UndeadWildlife_Core take priority.
    if UndeadWildlife and UndeadWildlife.FIXED
            and string.sub(name, 1, 15) == "UndeadWildlife." then
        local fixed = UndeadWildlife.FIXED[string.sub(name, 16)]
        if fixed ~= nil then return fixed end
    end
    local option = getSandboxOptions():getOptionByName(name)
    if option then
        local value = option:getValue()
        if value ~= nil then
            return value
        end
    end
    return default
end

local function getPlayerKey(player)
    local username = player:getUsername()
    if username and username ~= "" then
        return username
    end
    return tostring(player:getOnlineID()) .. ":" .. tostring(player:getPlayerNum())
end

local function findNearestPlayer(obj, detectRange)
    local modData = obj:getModData()
    local encounterTarget = modData.UndeadWildlifeEncounterTarget
    local encounterSeekUntil = modData.UndeadWildlifeEncounterSeekUntil or 0
    local seekingEncounterTarget = encounterTarget and getTimestampMs() < encounterSeekUntil
    if encounterTarget and not seekingEncounterTarget then
        modData.UndeadWildlifeEncounterTarget = nil
        modData.UndeadWildlifeEncounterSeekUntil = nil
    end
    local nearestPlayer = nil
    local nearestDist = seekingEncounterTarget and math.huge or detectRange
    local nearestX = nil
    local nearestY = nil
    local nearestZ = nil
    local players = isServer() and getOnlinePlayers() or IsoPlayer.getPlayers()
    if not players then
        return nil, nearestDist
    end
    for p = 0, players:size() - 1 do
        local player = players:get(p)
        -- [KentuckyExpress] Invisible (ghost) admins and players with the admin
        -- power "Zombies don't attack" are never detected or attacked.
        if player and not player:isDead() and not player:isInvisible() and not player:isZombiesDontAttack() and (not seekingEncounterTarget or getPlayerKey(player) == encounterTarget) then
            local px = player:getX()
            local py = player:getY()
            local pz = player:getZ()
            local snapshot = mpPlayerPositions[player]
            local dist = obj:DistTo(player)
            if isServer() and snapshot and getTimestampMs() - snapshot.at <= 1000 then
                px = snapshot.targetX
                py = snapshot.targetY
                pz = snapshot.z
                local dx = obj:getX() - px
                local dy = obj:getY() - py
                dist = math.sqrt(dx * dx + dy * dy)
            end
            if dist <= nearestDist then
                nearestDist = dist
                nearestPlayer = player
                nearestX = px
                nearestY = py
                nearestZ = pz
            end
        end
    end
    return nearestPlayer, nearestDist, nearestX, nearestY, nearestZ
end

local function captureTransmissionState(player)
    local bodyDamage = player:getBodyDamage()
    local bodyParts = bodyDamage:getBodyParts()
    local state = {
        infected = bodyDamage:IsInfected(),
        fakeInfected = bodyDamage:IsFakeInfected(),
        bitten = {},
        bodyPartInfected = {},
        bodyPartFakeInfected = {},
    }
    for i = 0, bodyParts:size() - 1 do
        local bodyPart = bodyParts:get(i)
        state.bitten[i] = bodyPart:bitten()
        state.bodyPartInfected[i] = bodyPart:IsInfected()
        state.bodyPartFakeInfected[i] = bodyPart:IsFakeInfected()
    end
    return state
end

local function restoreTransmissionState(player, state)
    local bodyDamage = player:getBodyDamage()
    local bodyParts = bodyDamage:getBodyParts()
    for i = 0, bodyParts:size() - 1 do
        local bodyPart = bodyParts:get(i)
        if bodyPart:bitten() and not state.bitten[i] then
            bodyPart:SetBitten(false)
        end
        bodyPart:SetInfected(state.bodyPartInfected[i])
        bodyPart:SetFakeInfected(state.bodyPartFakeInfected[i])
    end
    bodyDamage:setInfected(state.infected)
    bodyDamage:setIsFakeInfected(state.fakeInfected)
end

local function getAttackTiming(animalType)
    if string.find(animalType, "deer") then
        return 800, 350, 1.80
    end
    if SMALL_ATTACK_TYPES[animalType] then
        return 650, 300, 1.35
    end
    if LARGE_ATTACK_TYPES[animalType] then
        return 950, 400, 1.80
    end
    return 800, 350, 1.55
end

local function broadcastAttack(command, animal, duration, forwardX, forwardY, target, impactDelay, reach)
    if not isServer() then
        return
    end
    sendServerCommand("UndeadWildlife", command, {
        animalID = animal:getOnlineID(),
        animalType = animal:getAnimalType(),
        x = animal:getX(),
        y = animal:getY(),
        z = animal:getZ(),
        duration = duration,
        forwardX = forwardX,
        forwardY = forwardY,
        target = target and getPlayerKey(target) or nil,
        impactDelay = impactDelay,
        reach = reach,
    })
end

local function setAttackAnimationDirection(animal, forwardX, forwardY)
    animal:setTargetAndCurrentDirection(forwardX, forwardY)
end

local function unlockCommittedAttack(animal)
    animal:clearVariable("UndeadWildlifeAttacking")
    animal:setIgnoreMovement(false)
    animal:getBehavior():setBlockMovement(false)
end

local function cancelCommittedAttack(animal, recoveryTicks)
    local state = attackStates[animal]
    if not state then
        return false
    end
    unlockCommittedAttack(animal)
    attackStates[animal] = nil
    local modData = animal:getModData()
    modData.UndeadWildlifeAggroCooldown = math.max(modData.UndeadWildlifeAggroCooldown or 0, recoveryTicks or getAttackCooldown(animal:getAnimalType()))
    modData.UndeadWildlifeRepathCooldown = 0
    broadcastAttack("AnimalAttackEnd", animal, 0)
    return true
end

local function clearNativeHitBehavior(animal)
    if not animal or animal:isDead() then
        return
    end
    animal:setAttackedBy(nil)
    animal:getBehavior():resetBehaviorAction()
    animal:clearVariable("animalRunning")
    animal:clearVariable("bMoving")
end

local function beginCommittedAttack(animal, player, now)
    local animalType = animal:getAnimalType()
    local windup, recovery, reach = getAttackTiming(animalType)
    local dx = player:getX() - animal:getX()
    local dy = player:getY() - animal:getY()
    local length = math.sqrt(dx * dx + dy * dy)
    if length < 0.001 then
        dx, dy, length = 0, 1, 1
    end
    local forwardX = dx / length
    local forwardY = dy / length
    local visualForwardX = forwardX
    local visualForwardY = forwardY
    animal:getPathFindBehavior2():cancel()
    animal:stopAllMovementNow()
    animal:clearVariable("animalRunning")
    animal:clearVariable("bMoving")
    setAttackAnimationDirection(animal, visualForwardX, visualForwardY)
    animal:setIgnoreMovement(true)
    animal:getBehavior():setBlockMovement(true)
    animal:setVariable("UndeadWildlifeAttacking", true)
    local committedReach = reach
    if isServer() then
        committedReach = committedReach + MP_REACH_ALLOWANCE
    end
    attackStates[animal] = {
        target = player,
        impactAt = now + windup,
        endsAt = now + windup + recovery,
        reach = committedReach,
        forwardX = forwardX,
        forwardY = forwardY,
    }
    broadcastAttack("AnimalAttackStart", animal, windup + recovery, visualForwardX, visualForwardY, player, windup, committedReach)
end

local function applyCommittedHit(animal, player, knockdown)
    if isServer() then
        local transmissionState = captureTransmissionState(player)
        local damage = animal:calcDamage()
        player:hitConsequences(nil, animal, false, damage, false)
        restoreTransmissionState(player, transmissionState)
        if knockdown then
            player:setKnockedDown(true)
        end
        if networkPacket and packetType then
            local ok, err = pcall(function()
                networkPacket.send(packetType.AnimalHitPlayer, animal, player, damage, false)
            end)
            if ok then
                return
            end
            print("[UndeadWildlife] ERROR during native multiplayer animal hit: " .. tostring(err))
        end
        sendServerCommand(player, "UndeadWildlife", "AnimalAttack", {
            animalID = animal:getOnlineID(),
            animalType = animal:getAnimalType(),
            x = animal:getX(),
            y = animal:getY(),
            z = animal:getZ(),
            knockdown = knockdown and true or false,
        })
        return
    end
    local transmissionState = captureTransmissionState(player)
    player:hitConsequences(nil, animal, false, 0, false)
    restoreTransmissionState(player, transmissionState)
    player:playerVoiceSound("PainFromHitBlunt")
    if knockdown then
        player:setKnockedDown(true)
    end
end

local function processCommittedAttack(animal, state, now, knockdownChance)
    local target = state.target
    if not target or target:isDead() or target:getZ() ~= animal:getZ() then
        cancelCommittedAttack(animal)
        return
    end
    animal:getPathFindBehavior2():cancel()
    animal:stopAllMovementNow()
    animal:setIgnoreMovement(true)
    animal:getBehavior():setBlockMovement(true)
    if isServer() and not state.impacted and now >= state.impactAt + 300 then
        state.impacted = true
        if not state.evaded then
            local animalType = animal:getAnimalType()
            local knockdown = UndeadWildlife.KnockdownTypes and UndeadWildlife.KnockdownTypes[animalType] and ZombRand(100) < knockdownChance
            local ok, err = pcall(applyCommittedHit, animal, target, knockdown)
            if not ok then
                print("[UndeadWildlife] ERROR during multiplayer committed attack: " .. tostring(err))
            end
        end
    end
    if not isServer() and not state.impacted and now >= state.impactAt then
        state.impacted = true
        local dx = target:getX() - animal:getX()
        local dy = target:getY() - animal:getY()
        local distance = math.sqrt(dx * dx + dy * dy)
        if distance <= state.reach and (distance > 0.001 or isServer()) then
            local dot = 1
            if distance > 0.001 then
                dot = state.forwardX * dx / distance + state.forwardY * dy / distance
            end
            if dot >= 0.35 then
                local animalType = animal:getAnimalType()
                local knockdown = UndeadWildlife.KnockdownTypes and UndeadWildlife.KnockdownTypes[animalType] and ZombRand(100) < knockdownChance
                local ok, err = pcall(applyCommittedHit, animal, target, knockdown)
                if not ok then
                    print("[UndeadWildlife] ERROR during committed attack: " .. tostring(err))
                end
            end
        end
    end
    if now >= state.endsAt then
        cancelCommittedAttack(animal)
    end
end

local function checkSkeletonRaccoonAggro()
    if isClient() then
        return
    end
    updateCounter = updateCounter + 1
    if updateCounter < UPDATE_INTERVAL then
        return
    end
    updateCounter = 0
    if not getOption("UndeadWildlife.Enabled", true) then
        for animal in pairs(attackStates) do
            if animal and not animal:isDead() then
                cancelCommittedAttack(animal, 0)
            end
        end
        return
    end

    local cell = getCell()
    if not cell then
        return
    end

    local detectRange = getOption("UndeadWildlife.DetectRange", 20)
    local knockdownChance = getOption("UndeadWildlife.KnockdownChance", 15)
    local now = getTimestampMs()

    local objects = cell:getObjectListForLua()
    for i = 0, objects:size() - 1 do
        local obj = objects:get(i)
        if instanceof(obj, "IsoAnimal") and UndeadWildlife.HostileTypes and UndeadWildlife.HostileTypes[obj:getAnimalType()] and not obj:isDead() then
            local animalType = obj:getAnimalType()
            local modData = obj:getModData()
            local _, _, attackReach = getAttackTiming(animalType)
            local attackStartRange = math.max(ATTACK_RANGE_SQUARES, attackReach - 0.15)
            if isServer() then
                attackStartRange = MP_ATTACK_START_RANGE
            end
            if modData.UndeadWildlifeRising then
                obj:getPathFindBehavior2():cancel()
                obj:setIgnoreMovement(true)
            elseif attackStates[obj] then
                processCommittedAttack(obj, attackStates[obj], now, knockdownChance)
            else
            local nearestPlayer, dist, targetX, targetY, targetZ = findNearestPlayer(obj, detectRange)
            local cooldown = modData.UndeadWildlifeAggroCooldown or 0
            if cooldown > 0 then
                cooldown = math.max(0, cooldown - UPDATE_INTERVAL)
                modData.UndeadWildlifeAggroCooldown = cooldown
            end
            local retreatTicks = modData.UndeadWildlifeKnockbackRetreat or 0
            if retreatTicks > 0 then
                modData.UndeadWildlifeKnockbackRetreat = math.max(0, retreatTicks - UPDATE_INTERVAL)
            else
                modData.UndeadWildlifeRetreatPathIssued = nil
            end
            local repathCooldown = modData.UndeadWildlifeRepathCooldown or 0
            if repathCooldown > 0 then
                repathCooldown = math.max(0, repathCooldown - UPDATE_INTERVAL)
                modData.UndeadWildlifeRepathCooldown = repathCooldown
            end

            if nearestPlayer then
                if modData.UndeadWildlifeEncounterTarget and dist <= 4 then
                    modData.UndeadWildlifeEncounterTarget = nil
                    modData.UndeadWildlifeEncounterSeekUntil = nil
                end
                if retreatTicks > 0 then
                    if not modData.UndeadWildlifeRetreatPathIssued then
                        local ok, err = pcall(function()
                            local sourceX = modData.UndeadWildlifePushSourceX or nearestPlayer:getX()
                            local sourceY = modData.UndeadWildlifePushSourceY or nearestPlayer:getY()
                            local dx = obj:getX() - sourceX
                            local dy = obj:getY() - sourceY
                            local len = math.sqrt(dx * dx + dy * dy)
                            if len < 0.01 then
                                dx, dy, len = 0, 1, 1
                            end
                            local retreatDistance = modData.UndeadWildlifePushDistance or KNOCKBACK_RETREAT_DISTANCE
                            local retreatX = obj:getX() + (dx / len) * retreatDistance
                            local retreatY = obj:getY() + (dy / len) * retreatDistance
                            obj:getPathFindBehavior2():pathToLocation(retreatX, retreatY, obj:getZ())
                            modData.UndeadWildlifeRetreatPathIssued = true
                        end)
                        if not ok then
                            print("[UndeadWildlife] ERROR during knockback retreat: " .. tostring(err))
                        end
                    end
                elseif not isServer() and dist <= attackStartRange and cooldown <= 0 then
                    local ok, err = pcall(function()
                        obj:getPathFindBehavior2():cancel()
                    end)
                    if not ok then
                        print("[UndeadWildlife] ERROR during attack-range cancel/face: " .. tostring(err))
                    end
                    beginCommittedAttack(obj, nearestPlayer, now)
                else
                    if repathCooldown <= 0 then
                        local ok, err = pcall(function()
                            obj:setIgnoreMovement(false)
                            obj:getBehavior():setBlockMovement(false)
                            obj:setVariable("animalRunning", true)
                            if isServer() and targetX and targetY and targetZ then
                                obj:getBehavior():resetBehaviorAction()
                                obj:clearVariable("idleAction")
                                obj:pathToLocation(math.floor(targetX), math.floor(targetY), math.floor(targetZ))
                            else
                                obj:pathToCharacter(nearestPlayer)
                            end
                            modData.UndeadWildlifeRepathCooldown = isServer() and MP_REPATH_TICKS or 60
                        end)
                        if not ok then
                            print("[UndeadWildlife] ERROR during chase pathing: " .. tostring(err))
                        end
                    end
                end
            end
            end
        end
    end
end

local function applyBareHandHit(owner, hitObject)
    if not getOption("UndeadWildlife.Enabled", true) then
        return
    end
    if not owner or not hitObject or owner:isDead() or hitObject:isDead() or hitObject:DistTo(owner) > ATTACK_RANGE_SQUARES + 0.5 then
        return
    end
    if not instanceof(hitObject, "IsoAnimal") or not UndeadWildlife.HostileTypes or not UndeadWildlife.HostileTypes[hitObject:getAnimalType()] then
        return
    end
    local modData = hitObject:getModData()
    if STOMP_TYPES[hitObject:getAnimalType()] then
        cancelCommittedAttack(hitObject, KNOCKBACK_RETREAT_TICKS)
        hitObject:setAttackedBy(owner)
        hitObject:setHealth(math.max(0, hitObject:getHealth() - STOMP_DAMAGE))
        modData.UndeadWildlifeKnockbackRetreat = KNOCKBACK_RETREAT_TICKS
        modData.UndeadWildlifePushDistance = 0.5
        modData.UndeadWildlifeRetreatPathIssued = nil
    else
        if not getOption("UndeadWildlife.PushEnabled", true) then
            return
        end
        cancelCommittedAttack(hitObject, KNOCKBACK_RETREAT_TICKS)
        local response = PUSH_RESPONSE[hitObject:getAnimalType()]
        modData.UndeadWildlifeKnockbackRetreat = response and response[1] or KNOCKBACK_RETREAT_TICKS
        modData.UndeadWildlifePushDistance = response and response[2] or KNOCKBACK_RETREAT_DISTANCE
        modData.UndeadWildlifeRetreatPathIssued = nil
    end
    modData.UndeadWildlifePushSourceX = owner:getX()
    modData.UndeadWildlifePushSourceY = owner:getY()
    modData.UndeadWildlifeAggroCooldown = math.max(modData.UndeadWildlifeAggroCooldown or 0, modData.UndeadWildlifeKnockbackRetreat)
    pcall(function()
        clearNativeHitBehavior(hitObject)
        hitObject:getPathFindBehavior2():cancel()
    end)
end

local function onWeaponHitXp(owner, weapon, hitObject, damage, hitCount)
    if isClient() or not getOption("UndeadWildlife.Enabled", true) then
        return
    end
    if weapon and weapon:getType() == "BareHands" then
        applyBareHandHit(owner, hitObject)
    elseif instanceof(hitObject, "IsoAnimal") and UndeadWildlife.HostileTypes and UndeadWildlife.HostileTypes[hitObject:getAnimalType()] and damage and damage > 0 then
        local modData = hitObject:getModData()
        cancelCommittedAttack(hitObject, KNOCKBACK_RETREAT_TICKS)
        modData.UndeadWildlifeKnockbackRetreat = KNOCKBACK_RETREAT_TICKS
        modData.UndeadWildlifePushDistance = KNOCKBACK_RETREAT_DISTANCE
        modData.UndeadWildlifePushSourceX = owner:getX()
        modData.UndeadWildlifePushSourceY = owner:getY()
        modData.UndeadWildlifeAggroCooldown = math.max(modData.UndeadWildlifeAggroCooldown or 0, KNOCKBACK_RETREAT_TICKS)
        modData.UndeadWildlifeRetreatPathIssued = nil
        pcall(function()
            clearNativeHitBehavior(hitObject)
            hitObject:getPathFindBehavior2():cancel()
        end)
    end
end

local function onClientCommand(module, command, player, args)
    if module ~= "UndeadWildlife" or not player or not args then
        return
    end
    if command == "CombatPosition" then
        if isServer() then
            local x = tonumber(args.x)
            local y = tonumber(args.y)
            local z = tonumber(args.z)
            local targetX = tonumber(args.targetX)
            local targetY = tonumber(args.targetY)
            if x and y and z and targetX and targetY then
                local dx = x - player:getX()
                local dy = y - player:getY()
                local predictionX = targetX - x
                local predictionY = targetY - y
                if z == player:getZ() and dx * dx + dy * dy <= 36 and predictionX * predictionX + predictionY * predictionY <= 4 then
                    mpPlayerPositions[player] = { x = x, y = y, z = z, targetX = targetX, targetY = targetY, at = getTimestampMs() }
                end
            end
        end
        return
    end
    local animalId = tonumber(args.id)
    if not animalId then
        return
    end
    local animal = getAnimal(animalId)
    if command == "BareHandHit" then
        applyBareHandHit(player, animal)
    elseif command == "AnimalAttackInterrupt" and animal and not animal:isDead() and animal:DistTo(player) <= 50 and UndeadWildlife.HostileTypes[animal:getAnimalType()] then
        cancelCommittedAttack(animal, KNOCKBACK_RETREAT_TICKS)
    elseif command == "AnimalAttackReady" and isServer() and animal and not animal:isDead() and not attackStates[animal] and animal:getZ() == player:getZ() and animal:DistTo(player) <= 3.5 and UndeadWildlife.HostileTypes[animal:getAnimalType()] then
        local modData = animal:getModData()
        if not modData.UndeadWildlifeRising and (modData.UndeadWildlifeAggroCooldown or 0) <= 0 and (modData.UndeadWildlifeKnockbackRetreat or 0) <= 0 then
            local nearestPlayer = findNearestPlayer(animal, getOption("UndeadWildlife.DetectRange", 20))
            if nearestPlayer == player then
                beginCommittedAttack(animal, player, getTimestampMs())
            end
        end
    elseif command == "AnimalAttackContact" and isServer() and animal and not animal:isDead() then
        local state = attackStates[animal]
        local now = getTimestampMs()
        if state and state.target == player and not state.impacted and now >= state.impactAt - 300 and now <= state.endsAt and animal:getZ() == player:getZ() and animal:DistTo(player) <= 4 then
            state.contactConfirmed = true
        end
    elseif command == "AnimalAttackEvaded" and isServer() and animal and not animal:isDead() then
        local state = attackStates[animal]
        local now = getTimestampMs()
        if state and state.target == player and not state.impacted and now >= state.impactAt - 300 and now <= state.endsAt then
            state.evaded = true
        end
    end
end

Events.OnTick.Add(checkSkeletonRaccoonAggro)
Events.OnWeaponHitXp.Add(onWeaponHitXp)
Events.OnClientCommand.Add(onClientCommand)
