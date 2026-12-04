require "UndeadWildlife_Core"

local UPDATE_INTERVAL = 5
local ACQUIRE_INTERVAL = 30
local SOUND_INTERVAL = 300
local PATH_REFRESH_MS = 750
local ATTACK_WINDUP_MS = 1200
local ATTACK_RECOVERY_MS = 1200
local ATTACK_RANGE = 1.35
local CONTACT_RANGE = 1.55
local ZOMBIE_MARK_MS = 10000
local ANIMAL_CHASE_SPEED = 2
local tickCounter = 0
local acquisitionCounter = 0
local soundCounter = 0
local zombieStates = setmetatable({}, { __mode = "k" })
local animalGrabCounts = setmetatable({}, { __mode = "k" })
local animalGrabPositions = setmetatable({}, { __mode = "k" })
local collisionGrabs = setmetatable({}, { __mode = "k" })
local COLLISION_GRAB_CONTACT_MS = 4000
local COLLISION_GRAB_RANGE = 2.2
local INFECTION_MIN_HOURS = 6
local INFECTION_MAX_HOURS = 18
local reanimationQueue = {}
local risingAnimals = {}
local RISE_DURATION_MS = 2500
local RISE_SUPPORTED_LIVING = {
    sow = true,
    boar = true,
    piglet = true,
    cow = true,
    bull = true,
    cowcalf = true,
    doe = true,
    buck = true,
    ewe = true,
    ram = true,
    lamb = true,
    raccoonboar = true,
}

local function debugLog(message)
    if UndeadWildlife.getOption("PredationDebug", false) then
        print("[UndeadWildlife Predation] " .. message)
    end
end

local function describe(object)
    if not object then
        return "nil"
    end
    local onlineID = object.getOnlineID and object:getOnlineID() or -1
    local animalType = object.getAnimalType and object:getAnimalType() or "zombie"
    return tostring(animalType) .. "#" .. tostring(onlineID)
end

local function isExternalPredationActive()
    local mods = getActivatedMods and getActivatedMods()
    return mods and mods:contains("ZombiesTargetAnimals") or false
end

local function isLivingPrey(animal)
    return animal and not animal:isDead() and UndeadWildlife.LivingToUndead[animal:getAnimalType()] ~= nil
end

local function playerHasPriority(zombie)
    local target = zombie:getTarget()
    if target and instanceof(target, "IsoPlayer") and not instanceof(target, "IsoAnimal") and not target:isDead() then
        return true
    end
    local players = isServer() and getOnlinePlayers() or IsoPlayer.getPlayers()
    if not players then
        return false
    end
    for i = 0, players:size() - 1 do
        local player = players:get(i)
        if player and not player:isDead() and player:getZ() == zombie:getZ() and zombie:DistTo(player) <= 6 then
            return true
        end
    end
    return false
end

local function getBucketKey(x, y, bucketSize)
    return tostring(math.floor(x / bucketSize)) .. ":" .. tostring(math.floor(y / bucketSize))
end

local function buildAnimalBuckets(animals, bucketSize)
    local buckets = {}
    for i = 0, animals:size() - 1 do
        local animal = animals:get(i)
        if isLivingPrey(animal) then
            local key = getBucketKey(animal:getX(), animal:getY(), bucketSize)
            local bucket = buckets[key]
            if not bucket then
                bucket = {}
                buckets[key] = bucket
            end
            bucket[#bucket + 1] = animal
        end
    end
    return buckets
end

local function findNearestPrey(zombie, buckets, range)
    local nearest = nil
    local nearestDistance = range
    local bucketX = math.floor(zombie:getX() / range)
    local bucketY = math.floor(zombie:getY() / range)
    for offsetX = -1, 1 do
        for offsetY = -1, 1 do
            local bucket = buckets[tostring(bucketX + offsetX) .. ":" .. tostring(bucketY + offsetY)]
            if bucket then
                for _, animal in ipairs(bucket) do
                    if isLivingPrey(animal) and animal:getZ() == zombie:getZ() then
                        local distance = zombie:DistTo(animal)
                        if distance <= nearestDistance then
                            nearest = animal
                            nearestDistance = distance
                        end
                    end
                end
            end
        end
    end
    return nearest
end

local function emitAnimalSounds(animals, range)
    for i = 0, animals:size() - 1 do
        local animal = animals:get(i)
        if isLivingPrey(animal) then
            addSound(animal, animal:getX(), animal:getY(), animal:getZ(), range, 10)
        end
    end
end

local function broadcastAnimation(command, zombie, animal)
    local args = {
        zombieID = zombie:getOnlineID(),
        animalID = animal:getAnimalID(),
        x = animal:getX(),
        y = animal:getY(),
    }
    if isServer() then
        sendServerCommand("UndeadWildlife", command, args)
    end
    zombie:faceLocationF(animal:getX(), animal:getY())
    if command == "ZombieAnimalAttackStart" then
        zombie:setIgnoreMovement(true)
        zombie:setPerformingAttackAnimation(true)
        zombie:setVariable("bMoving", false)
        zombie:setVariable("AttackType", "bite")
        zombie:setVariable("AttackOutcome", "start")
        zombie:setTargetSeenTime(1.0)
        zombie:setTarget(animal)
        zombie:setVariable("bAttack", true)
    elseif command == "ZombieAnimalAttackHit" then
        zombie:setVariable("AttackOutcome", "success")
    else
        if zombie:getTarget() == animal then
            zombie:setTarget(nil)
        end
        zombie:setVariable("bAttack", false)
        zombie:setIgnoreMovement(false)
        zombie:setPerformingAttackAnimation(false)
        zombie:clearVariable("bMoving")
        zombie:clearVariable("AttackType")
        zombie:clearVariable("AttackOutcome")
    end
end

local function lockAnimal(zombie, state)
    local animal = state.target
    if state.grabbed or not animal then
        return
    end
    animal:getPathFindBehavior2():cancel()
    animal:stopAllMovementNow()
    animal:setIgnoreMovement(true)
    if not animalGrabPositions[animal] then
        animalGrabPositions[animal] = { x = animal:getX(), y = animal:getY() }
    end
    animalGrabCounts[animal] = (animalGrabCounts[animal] or 0) + 1
    state.grabX = zombie:getX()
    state.grabY = zombie:getY()
    state.grabbed = true
end

local function enforceGrapple(zombie, state)
    local animal = state.target
    local position = animal and animalGrabPositions[animal]
    if not state.grabbed or not position then
        return
    end
    animal:stopAllMovementNow()
    animal:setX(position.x)
    animal:setY(position.y)
    zombie:setX(state.grabX)
    zombie:setY(state.grabY)
    zombie:faceLocationF(position.x, position.y)
end

local function unlockAnimal(state)
    local animal = state.target
    if state.grabbed and animal then
        local remaining = math.max(0, (animalGrabCounts[animal] or 1) - 1)
        if remaining == 0 then
            animalGrabCounts[animal] = nil
            animalGrabPositions[animal] = nil
            animal:setIgnoreMovement(false)
        else
            animalGrabCounts[animal] = remaining
        end
    end
    state.grabbed = nil
    state.grabX = nil
    state.grabY = nil
end

local function releaseZombie(zombie, state, reason)
    if state.target then
        debugLog("release " .. describe(zombie) .. " target=" .. describe(state.target) .. " reason=" .. tostring(reason))
    end
    if state.chaseSpeedApplied and state.originalSpeedType then
        zombie:doZombieSpeed(state.originalSpeedType)
    end
    if state.target then
        broadcastAnimation("ZombieAnimalAttackEnd", zombie, state.target)
    else
        zombie:setIgnoreMovement(false)
        zombie:setPerformingAttackAnimation(false)
        zombie:clearVariable("bMoving")
        zombie:clearVariable("AttackType")
        zombie:clearVariable("AttackOutcome")
        zombie:setVariable("bAttack", false)
    end
    unlockAnimal(state)
    state.target = nil
    state.attackAt = nil
    state.nextPathAt = nil
    state.healthAtAttack = nil
    state.originalSpeedType = nil
    state.chaseSpeedApplied = nil
end

local function applyAnimalChaseSpeed(zombie, state)
    if state.originalSpeedType then
        return
    end
    state.originalSpeedType = zombie:getSpeedType()
    if state.originalSpeedType ~= 1 and state.originalSpeedType ~= ANIMAL_CHASE_SPEED then
        zombie:doZombieSpeed(ANIMAL_CHASE_SPEED)
        state.chaseSpeedApplied = true
    end
end

local function releaseAllZombies(reason)
    for zombie, state in pairs(zombieStates) do
        if zombie and state.target then
            releaseZombie(zombie, state, reason)
        end
    end
end

local function beginAttack(zombie, state, now)
    debugLog("attack-start " .. describe(zombie) .. " target=" .. describe(state.target) .. " distance=" .. string.format("%.2f", zombie:DistTo(state.target)))
    zombie:getPathFindBehavior2():cancel()
    lockAnimal(zombie, state)
    broadcastAnimation("ZombieAnimalAttackStart", zombie, state.target)
    state.healthAtAttack = state.target:getHealth()
    state.attackAt = now + ATTACK_WINDUP_MS
    state.nextAttackAt = now + ATTACK_WINDUP_MS + ATTACK_RECOVERY_MS
end

local function resolveAttack(zombie, state, now)
    local animal = state.target
    state.attackAt = nil
    if not isLivingPrey(animal) then
        debugLog("attack-miss " .. describe(zombie) .. " reason=invalid-prey")
        releaseZombie(zombie, state, "attack-invalid-prey")
        return
    end
    if zombie:getZ() ~= animal:getZ() then
        debugLog("attack-miss " .. describe(zombie) .. " target=" .. describe(animal) .. " reason=z-level")
        releaseZombie(zombie, state, "attack-z-level")
        return
    end
    local distance = zombie:DistTo(animal)
    if distance > CONTACT_RANGE then
        debugLog("attack-miss " .. describe(zombie) .. " target=" .. describe(animal) .. " reason=distance value=" .. string.format("%.2f", distance))
        releaseZombie(zombie, state, "attack-distance")
        return
    end
    if not zombie:CanSee(animal) then
        debugLog("attack-miss " .. describe(zombie) .. " target=" .. describe(animal) .. " reason=visibility distance=" .. string.format("%.2f", distance))
        releaseZombie(zombie, state, "attack-visibility")
        return
    end
    zombie:faceLocationF(animal:getX(), animal:getY())
    animal:setAttackedBy(zombie)
    local modData = animal:getModData()
    modData.UndeadWildlifeZombieAttackedUntil = now + ZOMBIE_MARK_MS
    local health = animal:getHealth()
    if health < (state.healthAtAttack or health) then
        broadcastAnimation("ZombieAnimalAttackHit", zombie, animal)
        debugLog("attack-native-hit " .. describe(zombie) .. " target=" .. describe(animal) .. " health=" .. string.format("%.3f", state.healthAtAttack or health) .. "->" .. string.format("%.3f", health))
    else
        broadcastAnimation("ZombieAnimalAttackHit", zombie, animal)
        animal:hitConsequences(nil, zombie, false, 0, false)
        local newHealth = math.max(0, health - UndeadWildlife.getOption("ZombieAnimalDamage", 0.12))
        if newHealth <= 0 then
            animal:Kill(zombie)
        else
            animal:setHealth(newHealth)
        end
        debugLog("attack-hit " .. describe(zombie) .. " target=" .. describe(animal) .. " health=" .. string.format("%.3f", health) .. "->" .. string.format("%.3f", animal:getHealth()))
    end
    zombie:setVariable("bAttack", false)
end

local function updateZombie(zombie, animalBuckets, detectionRange, now, canAcquire)
    local state = zombieStates[zombie]
    if not state then
        state = {}
        zombieStates[zombie] = state
    end
    if playerHasPriority(zombie) then
        releaseZombie(zombie, state, "player-priority")
        return
    end
    if state.target and not isLivingPrey(state.target) then
        releaseZombie(zombie, state, "invalid-prey")
    end
    if not state.target and canAcquire then
        state.target = findNearestPrey(zombie, animalBuckets, detectionRange)
        if state.target then
            applyAnimalChaseSpeed(zombie, state)
            zombie:setTarget(state.target)
            zombie:setTargetSeenTime(1.0)
            debugLog("acquire " .. describe(zombie) .. " target=" .. describe(state.target) .. " distance=" .. string.format("%.2f", zombie:DistTo(state.target)) .. " speed=" .. tostring(zombie:getSpeedType()))
        end
    end
    local animal = state.target
    if not animal then
        return
    end
    local distance = zombie:DistTo(animal)
    if now >= (state.nextDebugAt or 0) then
        debugLog("native-chase " .. describe(zombie) .. " target=" .. describe(animal) .. " distance=" .. string.format("%.2f", distance) .. " visible=" .. tostring(zombie:CanSee(animal)) .. " state=" .. tostring(zombie:getCurrentActionContextStateName()))
        state.nextDebugAt = now + 2000
    end
    if distance > detectionRange * 2 then
        releaseZombie(zombie, state, "prey-out-of-range")
        return
    end
    local engineTarget = zombie:getTarget()
    if engineTarget and instanceof(engineTarget, "IsoPlayer") and not instanceof(engineTarget, "IsoAnimal") then
        releaseZombie(zombie, state, "engine-player-target")
        return
    end
    if engineTarget ~= animal then
        zombie:setTarget(animal)
    end
    zombie:setTargetSeenTime(1.0)
end

local function getBreedName(animal)
    local breed = animal:getBreed()
    return breed and breed:getName() or nil
end

local function onCharacterDeath(character)
    if isClient() or not instanceof(character, "IsoAnimal") then
        return
    end
    local livingType = character:getAnimalType()
    if not UndeadWildlife.LivingToUndead[livingType] then
        return
    end
    local now = getTimestampMs()
    local attacker = character:getAttackedBy()
    local marked = (character:getModData().UndeadWildlifeZombieAttackedUntil or 0) >= now
    if not marked and not (attacker and instanceof(attacker, "IsoZombie")) then
        debugLog("death-skip " .. describe(character) .. " reason=not-zombie-attributed")
        return
    end
    if ZombRand(100) >= UndeadWildlife.getOption("ZombieKillReanimationChance", 100) then
        debugLog("death-skip " .. describe(character) .. " reason=reanimation-roll")
        return
    end
    local killingZombie = attacker and instanceof(attacker, "IsoZombie") and attacker or nil
    if killingZombie then
        killingZombie:getModData().UndeadWildlifeFeasting = true
        killingZombie:getPathFindBehavior2():cancel()
        if killingZombie:getTarget() == character then
            killingZombie:setTarget(nil)
        end
        if isServer() then
            sendServerCommand("UndeadWildlife", "ZombieAnimalFeastStart", {
                zombieID = killingZombie:getOnlineID(),
            })
        end
    end
    reanimationQueue[#reanimationQueue + 1] = {
        dueAt = now + UndeadWildlife.getOption("ReanimationDelaySeconds", 30) * 1000,
        x = character:getX(),
        y = character:getY(),
        z = character:getZ(),
        livingType = livingType,
        breed = getBreedName(character),
        size = character:getData():getSize(),
        direction = character:getDir(),
        attacker = killingZombie,
    }
    debugLog("reanimation-queued " .. describe(character) .. " delay=" .. tostring(UndeadWildlife.getOption("ReanimationDelaySeconds", 30)))
end

local function findAnimalCorpse(entry)
    local cell = getCell()
    local nearest
    local nearestDistance = math.huge
    for x = math.floor(entry.x) - 3, math.floor(entry.x) + 3 do
        for y = math.floor(entry.y) - 3, math.floor(entry.y) + 3 do
            local square = cell:getGridSquare(x, y, entry.z)
            local bodies = square and square:getDeadBodys()
            if bodies then
                for i = 0, bodies:size() - 1 do
                    local body = bodies:get(i)
                    if body:isAnimal() and body:getAnimalType() == entry.livingType then
                        local dx = body:getX() - entry.x
                        local dy = body:getY() - entry.y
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
    return nearest
end

local function reanimate(entry)
    local corpse = findAnimalCorpse(entry)
    if not corpse then
        return false, "corpse-not-found"
    end
    local square = corpse:getSquare()
    if not square then
        return false, "corpse-square-missing"
    end
    local undeadType = UndeadWildlife.pickUndeadType(entry.livingType)
    if not undeadType then
        return false, "unsupported-type"
    end
    local definition = AnimalDefinitions and AnimalDefinitions.animals[undeadType]
    local breed = entry.breed
    if not (breed and definition and definition.breeds and definition.breeds[breed]) then
        breed = UndeadWildlife.pickBreed(undeadType)
    end
    local animal = IsoAnimal.new(getCell(), corpse:getX(), corpse:getY(), corpse:getZ(), undeadType, breed)
    if not animal then
        return false, "creation-failed"
    end
    animal:getData():setSizeForced(entry.size)
    animal:setWild(false)
    if entry.direction then
        animal:setDir(entry.direction)
    end
    local animatedRise = RISE_SUPPORTED_LIVING[entry.livingType]
    if animatedRise then
        animal:setIgnoreMovement(true)
        animal:getBehavior():setBlockMovement(true)
        animal:getModData().UndeadWildlifeRising = true
    end
    square:removeCorpse(corpse, false)
    animal:addToWorld()
    if animatedRise then
        animal:setVariable("UndeadWildlifeRising", true)
        animal:getBehavior():setBlockMovement(true)
        if isServer() then
            sendServerCommand("UndeadWildlife", "AnimalRiseStart", {
                x = animal:getX(),
                y = animal:getY(),
                z = animal:getZ(),
                animalType = undeadType,
                duration = RISE_DURATION_MS,
            })
        end
        debugLog("rise-spawn type=" .. tostring(undeadType) .. " state=" .. tostring(animal:getActionStateName()) .. " rising=" .. tostring(animal:getVariableBoolean("UndeadWildlifeRising")))
        risingAnimals[#risingAnimals + 1] = {
            animal = animal,
            dueAt = getTimestampMs() + RISE_DURATION_MS,
            direction = entry.direction or animal:getDir(),
        }
    end
    return true, undeadType
end

local function processRisingAnimals(now)
    for i = #risingAnimals, 1, -1 do
        local entry = risingAnimals[i]
        local animal = entry.animal
        if not animal or animal:isDead() then
            table.remove(risingAnimals, i)
        elseif now >= entry.dueAt then
            debugLog("rise-complete type=" .. tostring(animal:getAnimalType()) .. " state=" .. tostring(animal:getActionStateName()) .. " rising=" .. tostring(animal:getVariableBoolean("UndeadWildlifeRising")))
            animal:clearVariable("UndeadWildlifeRising")
            animal:setIgnoreMovement(false)
            animal:getBehavior():setBlockMovement(false)
            animal:getModData().UndeadWildlifeRising = nil
            table.remove(risingAnimals, i)
        else
            animal:setDir(entry.direction)
        end
    end
end

local function releaseCollisionGrab(animal)
    local grab = collisionGrabs[animal]
    if not grab then
        return
    end
    if animal and not animal:isDead() then
        animal:clearVariable("animalRunning")
        animal:clearVariable("bMoving")
        animal:setIgnoreMovement(false)
    end
    collisionGrabs[animal] = nil
end

local function beginCollisionGrab(animal, zombie, now)
    local grab = collisionGrabs[animal]
    if not grab then
        grab = {
            zombie = zombie,
            x = animal:getX(),
            y = animal:getY(),
        }
        collisionGrabs[animal] = grab
        animal:getPathFindBehavior2():cancel()
        animal:stopAllMovementNow()
        animal:setVariable("animalRunning", false)
        animal:setVariable("bMoving", false)
        animal:setIgnoreMovement(true)
        debugLog("collision-grab-start " .. describe(zombie) .. " target=" .. describe(animal))
    end
    grab.lastContactAt = now
end

local function processCollisionGrabs(now)
    for animal, grab in pairs(collisionGrabs) do
        local zombie = grab.zombie
        if not animal or animal:isDead() or not zombie or zombie:isDead() or zombie:getZ() ~= animal:getZ() or zombie:DistTo(animal) > COLLISION_GRAB_RANGE or now - (grab.lastContactAt or 0) > COLLISION_GRAB_CONTACT_MS then
            debugLog("collision-grab-release target=" .. describe(animal))
            releaseCollisionGrab(animal)
        else
            animal:getPathFindBehavior2():cancel()
            animal:stopAllMovementNow()
            animal:setVariable("animalRunning", false)
            animal:setVariable("bMoving", false)
            animal:setIgnoreMovement(true)
            animal:setX(grab.x)
            animal:setY(grab.y)
            zombie:faceLocationF(animal:getX(), animal:getY())
        end
    end
end

local function infectLivingAnimal(animal, zombie)
    local modData = animal:getModData()
    if modData.UndeadWildlifeInfectionDeathHour then
        return
    end
    local duration = INFECTION_MIN_HOURS + ZombRand(INFECTION_MAX_HOURS - INFECTION_MIN_HOURS + 1)
    modData.UndeadWildlifeInfectionDeathHour = getGameTime():getWorldAgeHours() + duration
    modData.UndeadWildlifeInfectionSource = zombie and zombie:getOnlineID() or -1
    debugLog("infection-start target=" .. describe(animal) .. " durationHours=" .. tostring(duration))
end

local function processAnimalInfections(now)
    local animals = getCell():getAnimals()
    local worldAgeHours = getGameTime():getWorldAgeHours()
    for i = 0, animals:size() - 1 do
        local animal = animals:get(i)
        if isLivingPrey(animal) then
            local modData = animal:getModData()
            local deathHour = modData.UndeadWildlifeInfectionDeathHour
            if deathHour and worldAgeHours >= deathHour then
                local attacker = animal:getAttackedBy()
                if attacker and not instanceof(attacker, "IsoZombie") then
                    attacker = nil
                end
                modData.UndeadWildlifeZombieAttackedUntil = now + ZOMBIE_MARK_MS
                debugLog("infection-fatal target=" .. describe(animal))
                animal:Kill(attacker)
            end
        end
    end
end

local function infectCorpse(entry, corpse)
    if entry.corpseInfected then
        return
    end
    local undeadType = UndeadWildlife.pickUndeadType(entry.livingType)
    local definition = undeadType and AnimalDefinitions and AnimalDefinitions.animals[undeadType]
    local breed = entry.breed
    if not (breed and definition and definition.breeds and definition.breeds[breed]) then
        breed = UndeadWildlife.pickBreed(undeadType)
    end
    local breedDefinition = definition and definition.breeds and definition.breeds[breed]
    local texture = breedDefinition and breedDefinition.texture
    local visual = corpse:getAnimalVisual()
    if not texture or not visual then
        return
    end
    visual:setSkinTextureName(texture)
    if isServer() then
        sendServerCommand("UndeadWildlife", "AnimalCorpseInfected", {
            x = corpse:getX(),
            y = corpse:getY(),
            z = corpse:getZ(),
            animalType = entry.livingType,
            texture = texture,
        })
    else
        corpse:invalidateCorpse()
    end
    entry.corpseInfected = true
end

local function processReanimations(now)
    for i = #reanimationQueue, 1, -1 do
        local entry = reanimationQueue[i]
        local corpse = findAnimalCorpse(entry)
        if corpse then
            infectCorpse(entry, corpse)
        end
        if entry.attacker and not entry.feedingStarted and not entry.attacker:isDead() then
            if corpse and entry.attacker:DistTo(corpse) <= 3 then
                entry.attacker:setEatBodyTarget(corpse, true)
                entry.feedingStarted = true
            end
        end
        if now >= entry.dueAt then
            local ok, created, detail = pcall(reanimate, entry)
            if not ok then
                print("[UndeadWildlife] ERROR during animal reanimation: " .. tostring(created))
            elseif created then
                debugLog("reanimation-complete living=" .. tostring(entry.livingType) .. " undead=" .. tostring(detail))
            else
                debugLog("reanimation-failed living=" .. tostring(entry.livingType) .. " reason=" .. tostring(detail))
            end
            if entry.attacker and not entry.attacker:isDead() then
                pcall(function()
                    entry.attacker:setEatBodyTarget(nil, false)
                    entry.attacker:getModData().UndeadWildlifeFeasting = nil
                    local target = entry.attacker:getTarget()
                    if target and instanceof(target, "IsoAnimal") then
                        entry.attacker:setTarget(nil)
                    end
                    entry.attacker:setUseless(false)
                end)
                if isServer() then
                    sendServerCommand("UndeadWildlife", "ZombieAnimalFeastEnd", {
                        zombieID = entry.attacker:getOnlineID(),
                    })
                end
            end
            table.remove(reanimationQueue, i)
        end
    end
end

local function updatePredation()
    if isClient() then
        return
    end
    if not UndeadWildlife.getOption("Enabled", true) then
        releaseAllZombies("mod-disabled")
        return
    end
    tickCounter = tickCounter + 1
    if tickCounter < UPDATE_INTERVAL then
        return
    end
    tickCounter = 0
    local now = getTimestampMs()
    processCollisionGrabs(now)
    processAnimalInfections(now)
    processRisingAnimals(now)
    processReanimations(now)
end

local function findCommandAnimal(args)
    local animals = getCell():getAnimals()
    for i = 0, animals:size() - 1 do
        local animal = animals:get(i)
        if animal and not animal:isDead() and animal:getAnimalID() == tonumber(args.animalID) and animal:getAnimalType() == args.animalType then
            local dx = animal:getX() - tonumber(args.x)
            local dy = animal:getY() - tonumber(args.y)
            if animal:getZ() == tonumber(args.z) and dx * dx + dy * dy <= 4 then
                return animal
            end
        end
    end
    return nil
end

local function findBitingZombie(animal)
    local zombies = getCell():getZombieList()
    local nearest
    local nearestDistance = 2.0
    for i = 0, zombies:size() - 1 do
        local zombie = zombies:get(i)
        if zombie and not zombie:isDead() and zombie:getZ() == animal:getZ() then
            local distance = zombie:DistTo(animal)
            if distance <= nearestDistance then
                nearest = zombie
                nearestDistance = distance
            end
        end
    end
    return nearest
end

local function onClientCommand(module, command, player, args)
    if module ~= "UndeadWildlife" or command ~= "AnimalBite" or not args then
        return
    end
    if not UndeadWildlife.getOption("Enabled", true) or not UndeadWildlife.getOption("ZombiesHuntAnimals", true) or isExternalPredationActive() then
        return
    end
    local animal = findCommandAnimal(args)
    if not animal or not UndeadWildlife.LivingToUndead[animal:getAnimalType()] then
        debugLog("collision-rejected reason=animal-validation")
        return
    end
    local zombie = findBitingZombie(animal)
    if not zombie then
        debugLog("collision-rejected reason=no-nearby-zombie target=" .. describe(animal))
        return
    end
    local now = getTimestampMs()
    beginCollisionGrab(animal, zombie, now)
    infectLivingAnimal(animal, zombie)
    animal:setAttackedBy(zombie)
    animal:getModData().UndeadWildlifeZombieAttackedUntil = now + ZOMBIE_MARK_MS
    local health = animal:getHealth()
    animal:hitConsequences(nil, zombie, false, 0, false)
    local newHealth = math.max(0, health - 0.12)
    if newHealth <= 0 then
        animal:Kill(zombie)
    else
        animal:setHealth(newHealth)
    end
    debugLog("collision-bite " .. describe(zombie) .. " target=" .. describe(animal) .. " health=" .. string.format("%.3f", health) .. "->" .. string.format("%.3f", animal:getHealth()))
end

Events.OnCharacterDeath.Add(onCharacterDeath)
Events.OnTick.Add(updatePredation)
Events.OnClientCommand.Add(onClientCommand)
