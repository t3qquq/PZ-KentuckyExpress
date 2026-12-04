-- Crazy Bear 0.9 exposed-food and animal-carcass bait contract.
--
-- Bait is deliberately a scored FOOD stimulus, not a forced summon.  This
-- module owns world discovery, stable identity, validity and consumption so
-- the FORAGE state does not need separate branches for every food source.

require "BearMod_Config"
require "Definitions/animal/ButcheringUtil"

BearMod = BearMod or {}
BearMod.Bait = BearMod.Bait or {}

BearMod.Bait.SCAN_RADIUS = BearMod.Bait.SCAN_RADIUS or 18
BearMod.Bait.FAILURE_BASE_MS = BearMod.Bait.FAILURE_BASE_MS or 120000
BearMod.Bait.FAILURE_MEMORY_MAX = 128
BearMod.Bait.FAILURE_HISTORY_MS = 600000
BearMod.Bait.CLUSTER_MEMORY_MAX = 32

-- Bounded per-bear history. Retain counts for ten minutes AFTER suppression
-- expires; prefer expired entries before evicting a still-active memory.
function BearMod.Bait.pruneFailures(ai, now, incomingKey)
    local failures = ai.failedFood or {}
    local count = 0
    for key, entry in pairs(failures) do
        if key ~= incomingKey and now >= (entry.untilAt or 0) + BearMod.Bait.FAILURE_HISTORY_MS then
            failures[key] = nil
        else
            count = count + 1
        end
    end
    local capacity = BearMod.Bait.FAILURE_MEMORY_MAX
        - ((incomingKey and not failures[incomingKey]) and 1 or 0)
    if count > capacity then
        local eviction = {}
        for key, entry in pairs(failures) do
            if key ~= incomingKey then
                eviction[#eviction + 1] = { key = key, expiry = entry.untilAt or 0 }
            end
        end
        table.sort(eviction, function(a, b) return a.expiry < b.expiry end)
        local removed, active = 0, 0
        for i = 1, math.min(#eviction, count - capacity) do
            failures[eviction[i].key] = nil
            removed = removed + 1
            if eviction[i].expiry > now then active = active + 1 end
        end
        if BearMod.isDebug and BearMod.isDebug("AI_STATE") then
            print(string.format("BMFOODMEM phase=evict removed=%d active=%d limit=%d",
                removed, active, BearMod.Bait.FAILURE_MEMORY_MAX))
        end
    end
    -- Legacy crop aliases are read elsewhere; don't let them retain evicted
    -- records indefinitely or override the bounded shared food registry.
    for key, entry in pairs(ai.failedCrops or {}) do
        if now >= (entry.untilAt or 0) or failures["CROP:" .. key] ~= entry then
            ai.failedCrops[key] = nil
        end
    end
end
BearMod.Bait.ITEM_EAT_MS = BearMod.Bait.ITEM_EAT_MS or 5200
BearMod.Bait.CORPSE_EAT_MS = BearMod.Bait.CORPSE_EAT_MS or 10000
-- A visible carcass is safer and cheaper to obtain than equally valuable
-- live prey. This is a preference rather than an absolute override: distance,
-- nutrition and the other common goal scores can still make live prey win.
BearMod.Bait.CORPSE_CONVENIENCE_BONUS =
    BearMod.Bait.CORPSE_CONVENIENCE_BONUS or 25
-- Player food portions are tiny relative to a full-grown bear. Keep their
-- original nutrition for scent/goal scoring, but only one tenth contributes
-- to the bear's hunger meter after the item is consumed.
BearMod.Bait.ITEM_HUNGER_MULTIPLIER =
    BearMod.Bait.ITEM_HUNGER_MULTIPLIER or 0.10

BearMod.Bait.AnimalFoodTypes = BearMod.Bait.AnimalFoodTypes or {
    bacon = true, beef = true, chicken = true, egg = true, fish = true,
    meat = true, mutton = true, pork = true, rabbit = true, turkey = true,
}

function BearMod.Bait.itemNutrition(item)
    if not item or not instanceof(item, "Food") then return 0 end
    local hunger = 0
    pcall(function() hunger = math.abs(item:getHungerChange() * 100) end)
    if hunger < 1 then return 0 end
    local spice = false
    pcall(function() spice = item:isSpice() end)
    if spice then return 0 end
    return hunger
end

function BearMod.Bait.itemAnimalMultiplier(item)
    local foodType = ""
    pcall(function() foodType = string.lower(tostring(item:getFoodType() or "")) end)
    return BearMod.Bait.AnimalFoodTypes[foodType] and 1.40 or 1.0
end

function BearMod.Bait.itemFreshnessMultiplier(item)
    local rotten, fresh = false, false
    pcall(function()
        rotten = item:isRotten()
        fresh = item:isFresh()
    end)
    if rotten then return 0.35 end
    if fresh then return 1.0 end
    return 0.72
end

function BearMod.Bait.squareExposureMultiplier(square, bear)
    if not square then return 0 end
    local room, targetBuilding, bearBuilding
    pcall(function()
        room = square:getRoom()
        targetBuilding = square:getBuilding()
        local bearSquare = bear and bear:getSquare()
        bearBuilding = bearSquare and bearSquare:getBuilding()
    end)
    if not room then return 1.0 end
    if targetBuilding and targetBuilding == bearBuilding then return 0.80 end
    return 0.45
end

function BearMod.Bait.objectId(object)
    if not object then return nil end
    local value
    pcall(function() value = object:getID() end)
    if value ~= nil and tonumber(value) and tonumber(value) >= 0 then
        return tostring(value)
    end
    value = nil
    pcall(function() value = object:getObjectID() end)
    if value ~= nil and tonumber(value) and tonumber(value) >= 0 then
        return tostring(value)
    end
    return nil
end

function BearMod.Bait.targetKey(target)
    if not target then return nil end
    if target.sourceKey then return target.sourceKey end
    return tostring(target.kind or "FOOD") .. ":"
        .. tostring(target.tileX or math.floor(target.x or 0)) .. ":"
        .. tostring(target.tileY or math.floor(target.y or 0)) .. ":"
        .. tostring(target.z or 0)
end

function BearMod.Bait.corpseType(body)
    local animalType = ""
    pcall(function() animalType = tostring(body:getAnimalType() or "") end)
    if animalType == "" then
        pcall(function()
            animalType = tostring(body:getModData().AnimalType or "")
        end)
    end
    return string.lower(animalType)
end

function BearMod.Bait.corpseNutrition(body)
    if not body then return 0 end
    local size, meatRatio = 1, 1
    pcall(function() size = tonumber(body:getAnimalSize()) or size end)
    pcall(function()
        meatRatio = tonumber(body:getModData().meatRatio) or meatRatio
    end)
    local animalType = BearMod.Bait.corpseType(body)
    local base = 28
    if animalType:find("chick", 1, true) then base = 6
    elseif animalType:find("chicken", 1, true) then base = 11
    elseif animalType:find("rabbit", 1, true) then base = 9
    elseif animalType:find("turkey", 1, true) then base = 12
    elseif animalType:find("lamb", 1, true) then base = 15
    elseif animalType:find("sheep", 1, true) then base = 21
    elseif animalType:find("pig", 1, true) then base = 24
    elseif animalType:find("deer", 1, true) then base = 25
    elseif animalType:find("calf", 1, true) then base = 18
    elseif animalType:find("cow", 1, true) then base = 28
    elseif animalType:find("bull", 1, true) then base = 26 end
    return math.max(4, base * math.max(0.35, size)
        * math.max(0.35, meatRatio))
end

function BearMod.Bait.validWorldItem(object)
    if not object then return false end
    local square, item
    local ok = pcall(function()
        square = object:getSquare()
        item = object:getItem()
    end)
    return ok and square ~= nil and item ~= nil
        and BearMod.Bait.itemNutrition(item) > 0
end

function BearMod.Bait.validAnimalCorpse(body)
    if not body then return false end
    local square, animal, skeleton = nil, false, true
    local ok = pcall(function()
        square = body:getSquare()
        animal = body:isAnimal()
        skeleton = body:isAnimalSkeleton()
    end)
    if not ok or not square or not animal or skeleton then return false end
    -- Bears do not treat another bear as ordinary bait.
    return not BearMod.Bait.corpseType(body):find("bear", 1, true)
end

function BearMod.Bait.corpsePartDefinition(body)
    if not body or not ButcheringUtil then return nil end
    local definition
    pcall(function()
        local carcassName = ButcheringUtil.getCarcassName(body)
        definition = ButcheringUtil.getAnimalDef(carcassName)
    end)
    return definition
end

function BearMod.Bait.consumeAnimalCorpse(body)
    if not body then return false end
    local square = body:getSquare()
    if not square then return false end
    local partDefinition = BearMod.Bait.corpsePartDefinition(body)
    local consumed = false
    local ok = pcall(function()
        if partDefinition and partDefinition.noSkeleton then
            -- Match vanilla small-animal butchering: animals without a
            -- skeleton model leave no corpse after all edible parts are gone.
            square:removeCorpse(body, false)
            body:invalidateCorpse()
        else
            -- Match the native corpse conversion already used after a bear
            -- hunts live prey.  Keep this same IsoDeadBody and only change its
            -- render/state to the vanilla bloody-skeleton stage.
            local bodyData = body:getModData()
            bodyData["skeleton"] = "true"
            bodyData["parts"] = nil
            local rotStage = tonumber(bodyData["animalRotStage"]) or 0
            body:changeRotStage(2 - rotStage)
            body:invalidateCorpse()
            body:setInvalidateNextRender(true)
            body:transmitModData()
        end
        consumed = true
    end)
    return ok and consumed
end

function BearMod.Bait.isValid(target)
    if not target then return false end
    if target.kind == "CROP" then
        return target.plant ~= nil and target.plant.hasVegetable == true
    elseif target.kind == "BAIT_ITEM" then
        return BearMod.Bait.validWorldItem(target.worldObject)
    elseif target.kind == "BAIT_CORPSE" then
        return BearMod.Bait.validAnimalCorpse(target.corpse)
    end
    return false
end

function BearMod.Bait.failed(ai, target, now)
    if ai and now >= (ai.foodMemoryPruneAt or 0) then
        BearMod.Bait.pruneFailures(ai, now)
        ai.foodMemoryPruneAt = now + 10000
    end
    local key = BearMod.Bait.targetKey(target)
    local entry = key and ai and ai.failedFood and ai.failedFood[key]
    if entry and now < (entry.untilAt or 0) then return true end
    return BearMod.Bait.failedCluster(ai, target, now)
end

function BearMod.Bait.rememberFailure(ai, target, now, bear)
    if not ai or not target then return end
    ai.failedFood = ai.failedFood or {}
    local key = BearMod.Bait.targetKey(target)
    BearMod.Bait.pruneFailures(ai, now, key)
    local previous = ai.failedFood[key]
    local previousCount = previous and previous.count or 0
    if target.kind == "CROP" then
        local tile = BearMod.Bait.foodTileKey(target.x, target.y, target.z or 0)
        for _, group in ipairs(ai.failedFoodClusters or {}) do
            if group.cropHistory and group.tiles[tile]
                    and now < group.untilAt + BearMod.Bait.FAILURE_HISTORY_MS then
                previousCount = math.max(previousCount, group.count or 0)
            end
        end
    end
    local count = math.min(3, previousCount + 1)
    ai.failedFood[key] = {
        count = count,
        untilAt = now + BearMod.Bait.FAILURE_BASE_MS * (2 ^ (count - 1)),
    }
    BearMod.Bait.startFailureCluster(ai, target, now, bear)
end

-- Static food only: orthogonally touching food tiles on one floor form a
-- group, but movement-blocking edges (including breakable fences) separate it.
-- This is a bounded flood fill, NOT another path search. Each step inspects
-- at most one item/corpse; all bears share the same per-update work budget.
BearMod.Bait.ClusterJobs = {}
BearMod.Bait.CLUSTER_MAX_TILES = 128
BearMod.Bait.CLUSTER_WORK_PER_TICK = 24

function BearMod.Bait.foodTileKey(x, y, z)
    return tostring(math.floor(x)) .. ":" .. tostring(math.floor(y))
        .. ":" .. tostring(math.floor(z))
end

function BearMod.Bait.failedCluster(ai, target, now)
    if not ai or not target or not target.x or not target.y then return false end
    local key = BearMod.Bait.foodTileKey(target.x, target.y, target.z or 0)
    for _, group in ipairs(ai.failedFoodClusters or {}) do
        if now < group.untilAt and group.tiles[key] then return true end
    end
    return false
end

function BearMod.Bait.startFailureCluster(ai, target, now, bear)
    local jobs = BearMod.Bait.ClusterJobs
    local groups = ai.failedFoodClusters or {}
    ai.failedFoodClusters = groups
    for i = #groups, 1, -1 do
        local history = groups[i].cropHistory and BearMod.Bait.FAILURE_HISTORY_MS or 0
        if now >= groups[i].untilAt + history then table.remove(groups, i) end
    end
    local x, y, z = math.floor(target.x), math.floor(target.y), math.floor(target.z or 0)
    local key = BearMod.Bait.foodTileKey(x, y, z)
    -- Every connected source shares the failed source's exact retry deadline;
    -- do not start a separate shorter timer for its neighbours.
    local failure = ai.failedFood[BearMod.Bait.targetKey(target)]
    -- Reuse the same connected group when retrying it; do not consume another
    -- slot each time its deadline is renewed.
    for i = #groups, 1, -1 do
        if groups[i].tiles[key] then
            groups[i].untilAt = failure.untilAt
            if target.kind == "CROP" then
                groups[i].cropHistory = true
                groups[i].count = failure.count
            end
            if BearMod.isDebug and BearMod.isDebug("AI_STATE") then
                print(string.format("BMFOODGROUP id=%s origin=%s result=renewed count=%d retryMs=%.0f",
                    tostring(bear and bear:getAnimalID() or "unknown"), key,
                    failure.count, failure.untilAt - now))
            end
            return
        end
    end
    if ai.foodClusterJob or #jobs >= 32 then return end
    if #groups >= BearMod.Bait.CLUSTER_MEMORY_MAX then
        local earliest = 1
        for i = 2, #groups do
            if groups[i].untilAt < groups[earliest].untilAt then earliest = i end
        end
        table.remove(groups, earliest)
        if BearMod.isDebug and BearMod.isDebug("AI_STATE") then
            print("BMFOODMEM phase=cluster_evict limit=" .. BearMod.Bait.CLUSTER_MEMORY_MAX)
        end
    end
    local group = { tiles = {}, untilAt = failure.untilAt,
        cropHistory = target.kind == "CROP", count = failure.count }
    groups[#groups + 1] = group
    local job = { ai = ai, group = group, queue = {{ x = x, y = y }},
        head = 1, seen = {[key] = true}, z = z, count = 0,
        id = bear and bear:getAnimalID() or "unknown", origin = key }
    ai.foodClusterJob = job
    ai.cachedCropGoal, ai.cachedBaitGoal = nil, nil
    jobs[#jobs + 1] = job
end

function BearMod.Bait.expandFailureTile(job, node)
    local key = BearMod.Bait.foodTileKey(node.x, node.y, job.z)
    job.group.tiles[key] = true
    job.count = job.count + 1
    local directions = {{1, 0}, {-1, 0}, {0, 1}, {0, -1}}
    for _, direction in ipairs(directions) do
        if #job.queue >= BearMod.Bait.CLUSTER_MAX_TILES then
            job.capped = true
            break
        end
        local x, y = node.x + direction[1], node.y + direction[2]
        local nextKey = BearMod.Bait.foodTileKey(x, y, job.z)
        if not job.seen[nextKey] then
            local edge = BearMod.Obstacles.classifyBetween(
                node.x + 0.5, node.y + 0.5, x + 0.5, y + 0.5, job.z)
            if not edge.blocksMovement then
                job.seen[nextKey] = true
                job.queue[#job.queue + 1] = { x = x, y = y }
            end
        end
    end
    job.head = job.head + 1
end

function BearMod.Bait.stepFailureCluster(job)
    local node = job.queue[job.head]
    if not node then return true end
    local cell = getCell()
    local square = cell and cell:getGridSquare(node.x, node.y, job.z)
    if not square then
        job.unloaded = (job.unloaded or 0) + 1
        if job.head == 1 then job.originStatus = "square_unavailable" end
        job.head = job.head + 1; return false
    end
    if not node.phase then
        local system = SFarmingSystem and SFarmingSystem.instance
        local plant = system and system:getLuaObjectAt(node.x, node.y, job.z)
        if job.head == 1 then
            job.originStatus = not system and "farming_system_missing"
                or plant and "plant_found" or "loaded_no_plant"
        end
        -- Failure memory describes the connected cultivated plot, not only
        -- today's edible plants. Unripe plants and empty ploughed squares
        -- bridge the plot; ordinary grass still does not. Food selection
        -- elsewhere retains its existing edible-plant checks.
        if plant then
            job.cultivated = (job.cultivated or 0) + 1
            BearMod.Bait.expandFailureTile(job, node)
        else
            node.phase, node.index = "items", 0
        end
    elseif node.phase == "items" then
        local items = square:getWorldObjects()
        if items and node.index < items:size() then
            local valid = BearMod.Bait.validWorldItem(items:get(node.index))
            node.index = node.index + 1
            if valid then BearMod.Bait.expandFailureTile(job, node) end
        else
            node.phase, node.index = "corpses", 0
        end
    else
        local bodies = square:getStaticMovingObjects()
        if bodies and node.index < bodies:size() then
            local body = bodies:get(node.index)
            node.index = node.index + 1
            if instanceof(body, "IsoDeadBody") and BearMod.Bait.validAnimalCorpse(body) then
                BearMod.Bait.expandFailureTile(job, node)
            end
        else
            job.head = job.head + 1
        end
    end
    return false
end

function BearMod.Bait.updateFailureClusters(now)
    local jobs = BearMod.Bait.ClusterJobs
    for _ = 1, BearMod.Bait.CLUSTER_WORK_PER_TICK do
        if #jobs == 0 then break end
        local job = table.remove(jobs, 1)
        local expired = now >= job.group.untilAt
        local ok, finished = true, true
        if not expired then ok, finished = pcall(BearMod.Bait.stepFailureCluster, job) end
        if not ok or finished or expired then
            job.ai.foodClusterJob = nil
            job.ai.nextFoodScanAt = now
            if BearMod.isDebug and BearMod.isDebug("AI_STATE") then
                local members = {}
                for key in pairs(job.group.tiles) do members[#members + 1] = key end
                table.sort(members)
                print(string.format(
                    "BMFOODGROUP id=%s origin=%s tiles=%d capped=%s result=%s remainingMs=%.0f cultivated=%d members=%s originStatus=%s unloadedTiles=%d",
                    tostring(job.id), job.origin, job.count, tostring(job.capped == true),
                    not ok and tostring(finished) or expired and "expired" or "ready",
                    math.max(0, job.group.untilAt - now), job.cultivated or 0,
                    table.concat(members, ","), tostring(job.originStatus), job.unloaded or 0))
            end
        else
            jobs[#jobs + 1] = job
        end
    end
end

function BearMod.Bait.clearFailure(ai, target)
    local key = BearMod.Bait.targetKey(target)
    if ai and ai.failedFood and key then ai.failedFood[key] = nil end
end

function BearMod.Bait.targetBuilding(target)
    if not target then return nil end
    local square
    pcall(function()
        if target.worldObject then
            square = target.worldObject:getSquare()
        elseif target.corpse then
            square = target.corpse:getSquare()
        elseif target.plant and target.plant.getSquare then
            square = target.plant:getSquare()
        end
    end)
    if not square and target.x and target.y and target.z
            and getCell then
        local cell = getCell()
        square = cell and cell:getGridSquare(
            math.floor(target.x), math.floor(target.y), math.floor(target.z))
    end
    local building
    pcall(function() building = square and square:getBuilding() end)
    return building
end

function BearMod.Bait.bearBuilding(bear)
    local building
    pcall(function()
        local square = bear and bear:getSquare()
        building = square and square:getBuilding()
    end)
    return building
end

-- Indoor food that cannot be reached is remembered separately from the exact
-- item.  This prevents a pile of food objects in one sealed house from making
-- the bear abandon item A only to rub against the same wall for item B.  Once
-- the bear actually enters the building, the suppression no longer applies.
function BearMod.Bait.failedBuilding(ai, target, bear, now)
    local building = BearMod.Bait.targetBuilding(target)
    if not building or building == BearMod.Bait.bearBuilding(bear) then
        return false
    end
    return BearMod.Navigation.isBuildingSuppressed(ai, building, now, "food")
end

function BearMod.Bait.rememberBuildingFailure(ai, target, bear, now)
    if not ai or not target then return nil end
    local building = BearMod.Bait.targetBuilding(target)
    if not building or building == BearMod.Bait.bearBuilding(bear) then
        if BearMod.isDebug and BearMod.isDebug("AI_STATE") then
            print(string.format(
                "BMBUILDINGMEM id=%s phase=record_skipped context=food building=%s reason=%s key=%s",
                tostring(bear:getAnimalID()), BearMod.Navigation.debugBuildingId(building),
                not building and "no_building" or "bear_inside",
                BearMod.Bait.targetKey(target)))
        end
        return nil
    end
    -- Sound and food now write/read the same per-bear building memory.
    local entry = BearMod.Navigation.rememberBuildingFailure(ai, building, now,
        target.x, target.y, target.z)
    if entry and BearMod.isDebug and BearMod.isDebug("AI_STATE") then
        print(string.format(
            "BMBUILDINGMEM id=%s phase=failed source=food building=%s key=%s count=%d retryMs=%.0f",
            tostring(bear:getAnimalID()), BearMod.Navigation.debugBuildingId(building),
            BearMod.Bait.targetKey(target), entry.failureCount,
            entry.retryAfter - now))
    end
    return entry
end

function BearMod.Bait.makeItemTarget(object, bear)
    if not BearMod.Bait.validWorldItem(object) then return nil end
    local square, item = object:getSquare(), object:getItem()
    local nutrition = BearMod.Bait.itemNutrition(item)
    local exposure = BearMod.Bait.squareExposureMultiplier(square, bear)
    local attraction = nutrition * BearMod.Bait.itemAnimalMultiplier(item)
        * BearMod.Bait.itemFreshnessMultiplier(item) * exposure
    local id = BearMod.Bait.objectId(item) or BearMod.Bait.objectId(object)
    return {
        kind = "BAIT_ITEM", worldObject = object, item = item,
        x = object:getX(), y = object:getY(), z = square:getZ(),
        tileX = square:getX(), tileY = square:getY(),
        hungerRestore = nutrition * BearMod.Bait.ITEM_HUNGER_MULTIPLIER,
        attraction = attraction,
        eatDuration = BearMod.Bait.ITEM_EAT_MS,
        recoveryKind = "CROP",
        sourceKey = "item:" .. tostring(id or item:getFullType()) .. ":"
            .. tostring(square:getX()) .. ":" .. tostring(square:getY()),
    }
end

function BearMod.Bait.makeCorpseTarget(body, bear)
    if not BearMod.Bait.validAnimalCorpse(body) then return nil end
    local square = body:getSquare()
    local nutrition = BearMod.Bait.corpseNutrition(body)
    local exposure = BearMod.Bait.squareExposureMultiplier(square, bear)
    local id = BearMod.Bait.objectId(body)
    return {
        kind = "BAIT_CORPSE", corpse = body,
        x = body:getX(), y = body:getY(), z = square:getZ(),
        tileX = square:getX(), tileY = square:getY(),
        hungerRestore = nutrition,
        attraction = nutrition * 1.60 * exposure
            + BearMod.Bait.CORPSE_CONVENIENCE_BONUS,
        eatDuration = BearMod.Bait.CORPSE_EAT_MS,
        recoveryKind = "PREY",
        sourceKey = "corpse:" .. tostring(id or BearMod.Bait.corpseType(body))
            .. ":" .. tostring(square:getX()) .. ":" .. tostring(square:getY()),
    }
end

function BearMod.Bait.findBest(bear, radius, ai, now)
    if not bear then return nil end
    if ai and ai.foodClusterJob then return nil end
    radius = math.min(BearMod.Bait.SCAN_RADIUS, tonumber(radius) or 0)
    if radius <= 0 then return nil end
    local cell = getCell and getCell()
    if not cell then return nil end
    local bx, by, bz = math.floor(bear:getX()), math.floor(bear:getY()),
        math.floor(bear:getZ())
    local best, bestScore
    for x = bx - radius, bx + radius do
        for y = by - radius, by + radius do
            local square = cell:getGridSquare(x, y, bz)
            if square then
                local worldObjects = square:getWorldObjects()
                if worldObjects then
                    for i = 0, worldObjects:size() - 1 do
                        local target = BearMod.Bait.makeItemTarget(
                            worldObjects:get(i), bear)
                        if target and not BearMod.Bait.failed(ai, target, now)
                                and not BearMod.Bait.failedBuilding(
                                    ai, target, bear, now) then
                            local dx, dy = target.x - bear:getX(), target.y - bear:getY()
                            local distance = math.sqrt(dx * dx + dy * dy)
                            local score = target.attraction - distance
                            if distance <= radius and (not bestScore or score > bestScore) then
                                best, bestScore = target, score
                            end
                        end
                    end
                end
                local bodies = square:getStaticMovingObjects()
                if bodies then
                    for i = 0, bodies:size() - 1 do
                        local body = bodies:get(i)
                        local target
                        if instanceof(body, "IsoDeadBody") then
                            target = BearMod.Bait.makeCorpseTarget(body, bear)
                        end
                        if target and not BearMod.Bait.failed(ai, target, now)
                                and not BearMod.Bait.failedBuilding(
                                    ai, target, bear, now) then
                            local dx, dy = target.x - bear:getX(), target.y - bear:getY()
                            local distance = math.sqrt(dx * dx + dy * dy)
                            local score = target.attraction - distance
                            if distance <= radius and (not bestScore or score > bestScore) then
                                best, bestScore = target, score
                            end
                        end
                    end
                end
            end
        end
    end
    return best
end

function BearMod.Bait.consume(target)
    if not BearMod.Bait.isValid(target) then return false end
    if target.kind == "CROP" then
        local removed = false
        pcall(function()
            SFarmingSystem.instance:removePlant(target.plant)
            removed = true
        end)
        return removed
    elseif target.kind == "BAIT_ITEM" then
        local object, item = target.worldObject, target.item
        local square = object and object:getSquare()
        if not square then return false end
        local removed = pcall(function()
            square:transmitRemoveItemFromSquare(object)
            object:removeFromWorld()
            object:removeFromSquare()
            object:setSquare(nil)
            if item then item:setWorldItem(nil) end
        end)
        return removed
    elseif target.kind == "BAIT_CORPSE" then
        return BearMod.Bait.consumeAnimalCorpse(target.corpse)
    end
    return false
end

return BearMod.Bait
