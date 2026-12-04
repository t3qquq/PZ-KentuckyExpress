require "UndeadWildlife_Core"

local SCAN_INTERVAL = 30
local SPOT_INTERVAL_MS = 500
local BITE_COOLDOWN_MS = 2800
local BITE_RANGE = 1.6
local PLAYER_PRIORITY_RANGE = 3
local STALL_TIMEOUT_MS = 8000
local STALL_COOLDOWN_MS = 15000
local scanTicks = 0
local scanReports = 0
local states = setmetatable({}, { __mode = "k" })
local blockedUntil = setmetatable({}, { __mode = "k" })
local feastingZombies = setmetatable({}, { __mode = "k" })
local pendingCorpseTextures = {}
local pendingRemoteRises = {}

local function debugLog(message)
    if UndeadWildlife.getOption("PredationDebug", false) then
        print("[UndeadWildlife Predation Client] " .. message)
    end
end

local function externalActive()
    local mods = getActivatedMods and getActivatedMods()
    return mods and mods:contains("ZombiesTargetAnimals") or false
end

local function alive(object)
    return object and not object:isDead()
end

local function eligible(animal)
    return alive(animal) and UndeadWildlife.LivingToUndead[animal:getAnimalType()] ~= nil
end

local function feasting(zombie)
    return feastingZombies[zombie] or zombie:getModData().UndeadWildlifeFeasting
end

local function owned(zombie)
    if not isClient() then
        return true
    end
    local ok, remote = pcall(function()
        return zombie:isRemoteZombie()
    end)
    return ok and remote == false
end

local function nearestPlayerDistance(zombie)
    local players = getOnlinePlayers()
    if not players or players:size() == 0 then
        local player = getPlayer()
        return player and zombie:DistTo(player) or math.huge
    end
    local distance = math.huge
    for i = 0, players:size() - 1 do
        local player = players:get(i)
        if alive(player) and not player:isInvisible() and not player:isGhostMode() then
            distance = math.min(distance, zombie:DistTo(player))
        end
    end
    return distance
end

local function restoreSpeed(zombie, state)
    if not state.originalWalk then
        return
    end
    zombie:setWalkType(state.originalWalk)
    zombie:setSpeedTypeFromWalkType()
    if string.find(state.originalWalk, "sprint") then
        zombie:doSprinter()
    elseif string.find(state.originalWalk, "slow") then
        zombie:doShambler()
    else
        zombie:doFastShambler()
    end
    state.originalWalk = nil
end

local function clearTarget(zombie)
    local wasUseless = zombie:isUseless()
    zombie:setUseless(true)
    zombie:spotted(zombie, true)
    zombie:setUseless(wasUseless)
    zombie:setVariable("NoLungeAttack", false)
    zombie:setVariable("NoLungeTarget", false)
    if instanceof(zombie:getTarget(), "IsoAnimal") then
        zombie:setTarget(nil)
    end
end

local function release(zombie, reason, cooldown)
    local state = states[zombie]
    if not state then
        return
    end
    pcall(clearTarget, zombie)
    pcall(restoreSpeed, zombie, state)
    debugLog("release target=" .. tostring(state.animal and state.animal:getAnimalType()) .. " reason=" .. tostring(reason))
    states[zombie] = nil
    if cooldown then
        blockedUntil[zombie] = getTimestampMs() + cooldown
    end
end

local function findNearest(zombie, animals, range)
    local nearest
    local nearestDistance = range
    for i = 0, animals:size() - 1 do
        local animal = animals:get(i)
        if eligible(animal) and animal:getZ() == zombie:getZ() then
            local distance = zombie:DistTo(animal)
            if distance <= nearestDistance then
                nearest = animal
                nearestDistance = distance
            end
        end
    end
    return nearest
end

local function engage(zombie, animal)
    local now = getTimestampMs()
    local state = {
        animal = animal,
        lastX = zombie:getX(),
        lastY = zombie:getY(),
        lastMovedAt = now,
    }
    states[zombie] = state
    debugLog("engage target=" .. tostring(animal:getAnimalType()) .. " distance=" .. string.format("%.2f", zombie:DistTo(animal)))
    local speedType = zombie:getSpeedType()
    if speedType ~= 1 and speedType ~= 2 then
        state.originalWalk = zombie:getWalkType()
        state.boostWalk = tostring(ZombRand(5) + 1)
        zombie:setWalkType(state.boostWalk)
        zombie:setSpeedTypeFromWalkType()
        zombie:doFastShambler()
    end
end

local function updateZombie(zombie, state, now, range)
    local animal = state.animal
    if not owned(zombie) or not eligible(animal) or zombie:DistTo(animal) > range * 2 then
        release(zombie, "invalid-or-distant")
        return
    end
    if nearestPlayerDistance(zombie) <= PLAYER_PRIORITY_RANGE then
        release(zombie, "player-priority")
        return
    end
    local action = string.lower(zombie:getActionStateName() or "")
    local attacking = string.find(action, "attack") or string.find(action, "lunge") or string.find(action, "bumped")
    if attacking or zombie:DistTo(animal) <= BITE_RANGE + 0.25 then
        state.lastMovedAt = now
        state.lastX = zombie:getX()
        state.lastY = zombie:getY()
    end
    local movedX = zombie:getX() - state.lastX
    local movedY = zombie:getY() - state.lastY
    if movedX * movedX + movedY * movedY >= 0.25 then
        state.lastX = zombie:getX()
        state.lastY = zombie:getY()
        state.lastMovedAt = now
    elseif now - state.lastMovedAt >= STALL_TIMEOUT_MS then
        release(zombie, "route-stalled", STALL_COOLDOWN_MS)
        return
    end
    if attacking then
        return
    end
    local target = zombie:getTarget()
    if target and not instanceof(target, "IsoAnimal") then
        release(zombie, "engine-player-target")
        return
    end
    if target ~= animal then
        zombie:setTarget(animal)
    end
    zombie:setVariable("NoLungeAttack", true)
    zombie:setVariable("NoLungeTarget", true)
    if state.nextSpotAt == nil or now >= state.nextSpotAt then
        zombie:setTargetSeenTime(60.0)
        zombie:spotted(animal, false)
        zombie:spotted(animal, true)
        state.nextSpotAt = now + SPOT_INTERVAL_MS
    end
    if zombie:DistTo(animal) <= BITE_RANGE and now >= (state.nextBiteAt or 0) and now >= (state.nextBumpAt or 0) then
        zombie:faceThisObject(animal)
        zombie:setBumpType("Bite")
        state.nextBumpAt = now + BITE_COOLDOWN_MS
    end
end

local function scan()
    if externalActive() or not UndeadWildlife.getOption("Enabled", true) or not UndeadWildlife.getOption("ZombiesHuntAnimals", true) then
        for zombie in pairs(states) do
            release(zombie, "disabled")
        end
        return
    end
    local cell = getCell()
    local zombies = cell and cell:getZombieList()
    local animals = cell and cell:getAnimals()
    if not zombies or not animals then
        return
    end
    local range = UndeadWildlife.getOption("ZombieAnimalDetectionRange", 30)
    local ownedCount = 0
    local eligibleCount = 0
    for i = 0, animals:size() - 1 do
        if eligible(animals:get(i)) then
            eligibleCount = eligibleCount + 1
        end
    end
    for i = 0, zombies:size() - 1 do
        local zombie = zombies:get(i)
        if alive(zombie) and owned(zombie) then
            ownedCount = ownedCount + 1
        end
        if blockedUntil[zombie] and getTimestampMs() >= blockedUntil[zombie] then
            blockedUntil[zombie] = nil
        end
        if alive(zombie) and owned(zombie) and not states[zombie] and not blockedUntil[zombie] and not feasting(zombie) and nearestPlayerDistance(zombie) > PLAYER_PRIORITY_RANGE then
            local target = zombie:getTarget()
            if not target or instanceof(target, "IsoAnimal") then
                local animal = findNearest(zombie, animals, range)
                if animal then
                    engage(zombie, animal)
                end
            end
        end
    end
    scanReports = scanReports + 1
    if scanReports >= 10 then
        scanReports = 0
        debugLog("scan zombies=" .. tostring(zombies:size()) .. " owned=" .. tostring(ownedCount) .. " eligibleAnimals=" .. tostring(eligibleCount) .. " active=" .. tostring((function()
            local count = 0
            for _ in pairs(states) do
                count = count + 1
            end
            return count
        end)()))
    end
end

local function onTick()
    local now = getTimestampMs()
    local range = UndeadWildlife.getOption("ZombieAnimalDetectionRange", 30)
    for zombie, state in pairs(states) do
        local ok, err = pcall(updateZombie, zombie, state, now, range)
        if not ok then
            debugLog("update-error " .. tostring(err))
            release(zombie, "update-error")
        end
    end
    scanTicks = scanTicks + 1
    if scanTicks >= SCAN_INTERVAL then
        scanTicks = 0
        scan()
    end
end

local function onCollide(first, second)
    local zombie
    local animal
    if instanceof(first, "IsoZombie") and instanceof(second, "IsoAnimal") then
        zombie = first
        animal = second
    elseif instanceof(second, "IsoZombie") and instanceof(first, "IsoAnimal") then
        zombie = second
        animal = first
    else
        return
    end
    local state = states[zombie]
    if not state or state.animal ~= animal or not owned(zombie) or not eligible(animal) then
        return
    end
    local now = getTimestampMs()
    if zombie:DistTo(animal) > BITE_RANGE or now < (state.nextBiteAt or 0) then
        return
    end
    state.nextBiteAt = now + BITE_COOLDOWN_MS
    state.nextBumpAt = state.nextBiteAt
    state.nextSpotAt = 0
    state.lastMovedAt = now
    state.lastX = zombie:getX()
    state.lastY = zombie:getY()
    local player = getPlayer()
    if player then
        sendClientCommand(player, "UndeadWildlife", "AnimalBite", {
            animalID = animal:getAnimalID(),
            animalType = animal:getAnimalType(),
            x = animal:getX(),
            y = animal:getY(),
            z = animal:getZ(),
        })
        debugLog("collision target=" .. tostring(animal:getAnimalType()) .. " distance=" .. string.format("%.2f", zombie:DistTo(animal)))
    end
    zombie:faceThisObject(animal)
    zombie:setBumpDone(true)
end

local function onZombieUpdate(zombie)
    local state = states[zombie]
    if not state or not state.boostWalk then
        return
    end
    local action = zombie:getActionStateName() or ""
    if string.find(action, "attack") or string.find(action, "bumped") then
        return
    end
    zombie:setWalkType(state.boostWalk)
    zombie:setSpeedTypeFromWalkType()
    zombie:doFastShambler()
end

local function applyCorpseTexture(args)
    local cell = getCell()
    local nearest
    local nearestDistance = math.huge
    for x = math.floor(args.x) - 3, math.floor(args.x) + 3 do
        for y = math.floor(args.y) - 3, math.floor(args.y) + 3 do
            local square = cell:getGridSquare(x, y, args.z)
            local bodies = square and square:getDeadBodys()
            if bodies then
                for i = 0, bodies:size() - 1 do
                    local body = bodies:get(i)
                    if body:isAnimal() and body:getAnimalType() == args.animalType then
                        local dx = body:getX() - args.x
                        local dy = body:getY() - args.y
                        local distance = dx * dx + dy * dy
                        if distance < nearestDistance then
                            nearest = body
                            nearestDistance = distance
                        end
                    end
                end
            end
        end
    end
    local visual = nearest and nearest:getAnimalVisual()
    if not visual then
        return false
    end
    visual:setSkinTextureName(args.texture)
    nearest:invalidateCorpse()
    return true
end

local function processPendingCorpseTextures()
    local now = getTimestampMs()
    for i = #pendingCorpseTextures, 1, -1 do
        local entry = pendingCorpseTextures[i]
        if applyCorpseTexture(entry.args) or now >= entry.expiresAt then
            table.remove(pendingCorpseTextures, i)
        end
    end
end

local function findRemoteRiseAnimal(args)
    local animals = getCell():getAnimals()
    local nearest
    local nearestDistance = 9
    for i = 0, animals:size() - 1 do
        local animal = animals:get(i)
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

local function processPendingRemoteRises()
    local now = getTimestampMs()
    for i = #pendingRemoteRises, 1, -1 do
        local entry = pendingRemoteRises[i]
        local animal = entry.animal or findRemoteRiseAnimal(entry.args)
        if animal and not entry.animal then
            entry.animal = animal
            entry.dueAt = now + entry.args.duration
            entry.direction = animal:getDir()
            animal:setVariable("UndeadWildlifeRising", true)
            animal:setIgnoreMovement(true)
            animal:getBehavior():setBlockMovement(true)
        end
        if animal and now < (entry.dueAt or 0) then
            animal:getPathFindBehavior2():cancel()
            animal:stopAllMovementNow()
            animal:setIgnoreMovement(true)
            animal:getBehavior():setBlockMovement(true)
            animal:setDir(entry.direction)
        elseif animal then
            animal:clearVariable("UndeadWildlifeRising")
            animal:setIgnoreMovement(false)
            animal:getBehavior():setBlockMovement(false)
            table.remove(pendingRemoteRises, i)
        elseif now >= entry.expiresAt then
            table.remove(pendingRemoteRises, i)
        end
    end
end

local function onServerCommand(module, command, args)
    if module ~= "UndeadWildlife" then
        return
    end
    if command == "AnimalCorpseInfected" then
        if not applyCorpseTexture(args) then
            pendingCorpseTextures[#pendingCorpseTextures + 1] = {
                args = args,
                expiresAt = getTimestampMs() + 5000,
            }
        end
        return
    end
    if command == "AnimalRiseStart" then
        pendingRemoteRises[#pendingRemoteRises + 1] = {
            args = args,
            expiresAt = getTimestampMs() + 5000,
        }
        return
    end
    if command ~= "ZombieAnimalFeastStart" and command ~= "ZombieAnimalFeastEnd" then
        return
    end
    local zombies = getCell():getZombieList()
    for i = 0, zombies:size() - 1 do
        local zombie = zombies:get(i)
        if zombie and zombie:getOnlineID() == tonumber(args.zombieID) then
            if command == "ZombieAnimalFeastStart" then
                if states[zombie] then
                    release(zombie, "feast-start")
                else
                    pcall(clearTarget, zombie)
                end
                feastingZombies[zombie] = true
                return
            end
            if states[zombie] then
                release(zombie, "feast-complete")
            else
                pcall(clearTarget, zombie)
            end
            feastingZombies[zombie] = nil
            blockedUntil[zombie] = nil
            scanTicks = SCAN_INTERVAL
            return
        end
    end
end

Events.OnTick.Add(onTick)
Events.OnCharacterCollide.Add(onCollide)
Events.OnZombieUpdate.Add(onZombieUpdate)
Events.OnServerCommand.Add(onServerCommand)
Events.OnTick.Add(processPendingCorpseTextures)
Events.OnTick.Add(processPendingRemoteRises)
