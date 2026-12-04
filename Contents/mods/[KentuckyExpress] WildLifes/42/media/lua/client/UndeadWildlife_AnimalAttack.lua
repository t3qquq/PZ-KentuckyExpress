require "UndeadWildlife_Core"

local remoteAttacks = {}
local readyRequests = setmetatable({}, { __mode = "k" })
local nextPositionUpdate = 0
local lastPositionX = nil
local lastPositionY = nil
local lastPositionAt = nil

local function getPlayerKey(player)
    local username = player:getUsername()
    if username and username ~= "" then
        return username
    end
    return tostring(player:getOnlineID()) .. ":" .. tostring(player:getPlayerNum())
end

local function setAttackAnimationDirection(animal, forwardX, forwardY)
    animal:setTargetAndCurrentDirection(forwardX, forwardY)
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

local function findAttackAnimal(args)
    local animal = getAnimal(tonumber(args.animalID))
    if animal and not animal:isDead() and animal:getAnimalType() == args.animalType then
        return animal
    end
    local animals = getCell():getAnimals()
    local nearest
    local nearestDistance = 9
    for i = 0, animals:size() - 1 do
        animal = animals:get(i)
        if animal and not animal:isDead() and animal:getAnimalType() == args.animalType and animal:getZ() == args.z then
            local dx = animal:getX() - args.x
            local dy = animal:getY() - args.y
            local distance = dx * dx + dy * dy
            if distance < nearestDistance then
                nearest = animal
                nearestDistance = distance
            end
        end
    end
    return nearest
end

local function releaseRemoteAttack(entry)
    local animal = entry.animal
    if animal and not animal:isDead() then
        animal:clearVariable("UndeadWildlifeAttacking")
        animal:setIgnoreMovement(false)
        animal:getBehavior():setBlockMovement(false)
    end
end

local function processRemoteAttacks()
    local now = getTimestampMs()
    for key, entry in pairs(remoteAttacks) do
        local animal = entry.animal or findAttackAnimal(entry.args)
        if animal and not entry.animal then
            entry.animal = animal
            entry.forwardX = tonumber(entry.args.forwardX)
            entry.forwardY = tonumber(entry.args.forwardY)
            entry.endsAt = now + entry.args.duration
            entry.impactAt = now + (tonumber(entry.args.impactDelay) or 0)
            if entry.forwardX and entry.forwardY then
                setAttackAnimationDirection(animal, entry.forwardX, entry.forwardY)
            end
            animal:setVariable("UndeadWildlifeAttacking", true)
        end
        if animal and now < (entry.endsAt or 0) then
            animal:getPathFindBehavior2():cancel()
            animal:stopAllMovementNow()
            animal:setIgnoreMovement(true)
            animal:getBehavior():setBlockMovement(true)
            local player = getPlayer()
            if player and not entry.contactSent and now >= (entry.impactAt or math.huge) and entry.args.target == getPlayerKey(player) then
                entry.contactSent = true
                local distance = animal:DistTo(player)
                if animal:getZ() == player:getZ() and distance <= (tonumber(entry.args.reach) or 1.8) then
                    sendClientCommand(player, "UndeadWildlife", "AnimalAttackContact", { id = animal:getOnlineID() })
                else
                    sendClientCommand(player, "UndeadWildlife", "AnimalAttackEvaded", { id = animal:getOnlineID() })
                end
            end
        elseif animal or now >= entry.expiresAt then
            releaseRemoteAttack(entry)
            remoteAttacks[key] = nil
        end
    end
end

local function requestVisibleAttacks()
    if not isClient() then
        return
    end
    local player = getPlayer()
    if not player or player:isDead() then
        return
    end
    local now = getTimestampMs()
    local animals = getCell():getAnimals()
    for i = 0, animals:size() - 1 do
        local animal = animals:get(i)
        if animal and not animal:isDead() and animal:getZ() == player:getZ() and UndeadWildlife.HostileTypes and UndeadWildlife.HostileTypes[animal:getAnimalType()] and animal:DistTo(player) <= 1.3 then
            local nextRequest = readyRequests[animal] or 0
            if now >= nextRequest then
                readyRequests[animal] = now + 700
                sendClientCommand(player, "UndeadWildlife", "AnimalAttackReady", { id = animal:getOnlineID() })
            end
        end
    end
end

local function sendCombatPosition()
    if not isClient() then
        return
    end
    local player = getPlayer()
    if not player or player:isDead() then
        return
    end
    local now = getTimestampMs()
    if now < nextPositionUpdate then
        return
    end
    nextPositionUpdate = now + 150
    local x = player:getX()
    local y = player:getY()
    local targetX = x
    local targetY = y
    if lastPositionX and lastPositionY and lastPositionAt and now > lastPositionAt then
        local elapsed = now - lastPositionAt
        local prediction = math.min(600, elapsed * 3)
        targetX = x + (x - lastPositionX) / elapsed * prediction
        targetY = y + (y - lastPositionY) / elapsed * prediction
    end
    lastPositionX = x
    lastPositionY = y
    lastPositionAt = now
    sendClientCommand(player, "UndeadWildlife", "CombatPosition", {
        x = x,
        y = y,
        z = player:getZ(),
        targetX = targetX,
        targetY = targetY,
    })
end

local function onServerCommand(module, command, args)
    if module ~= "UndeadWildlife" or not args then
        return
    end
    if command == "AnimalAttackStart" then
        remoteAttacks[tostring(args.animalID)] = {
            args = args,
            expiresAt = getTimestampMs() + 5000,
        }
        return
    end
    if command == "AnimalAttackEnd" then
        local key = tostring(args.animalID)
        local entry = remoteAttacks[key]
        if entry then
            releaseRemoteAttack(entry)
            remoteAttacks[key] = nil
        else
            local animal = findAttackAnimal(args)
            if animal then
                animal:clearVariable("UndeadWildlifeAttacking")
                animal:setIgnoreMovement(false)
                animal:getBehavior():setBlockMovement(false)
            end
        end
        return
    end
    if command ~= "AnimalAttack" then
        return
    end
    local player = getPlayer()
    local animal = findAttackAnimal(args)
    if not player or player:isDead() or not animal or animal:isDead() then
        return
    end
    if animal:getAnimalType() ~= args.animalType or not UndeadWildlife.HostileTypes[args.animalType] then
        return
    end
    if animal:getZ() ~= player:getZ() then
        return
    end
    local state = captureTransmissionState(player)
    player:hitConsequences(nil, animal, false, 0, false)
    restoreTransmissionState(player, state)
    player:playerVoiceSound("PainFromHitBlunt")
    if args.knockdown then
        player:setKnockedDown(true)
    end
end

Events.OnServerCommand.Add(onServerCommand)
Events.OnTick.Add(processRemoteAttacks)
Events.OnTick.Add(requestVisibleAttacks)
Events.OnTick.Add(sendCombatPosition)
