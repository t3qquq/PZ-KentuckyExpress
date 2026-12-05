require "UndeadWildlife_Core"

local CHECK_TICKS = 300
local CANDIDATE_ATTEMPTS = 32
local SEEK_DURATION_MS = 90000
local tickCounter = 0
local lastRollWorldHour = nil

local ENCOUNTER_TYPES = {
    "infectedraccoon",
    "infectedcockerel",
    "infectedchicken",
    "infectedturkey",
    "infectedrabbit",
    "infectedpiglet",
    "infectedfarmpig",
    "infecteddeerdoe",
    "infecteddeerstag",
    "infectedcow",
    "infectedcowcalf",
    "infectedewe",
    "infectedram",
    "infectedlamb",
}

local function getPlayers()
    if isServer() then
        return getOnlinePlayers()
    end
    return IsoPlayer.getPlayers()
end

local function getPlayerKey(player)
    local username = player:getUsername()
    if username and username ~= "" then
        return username
    end
    return tostring(player:getOnlineID()) .. ":" .. tostring(player:getPlayerNum())
end

local function isSafehouse(square)
    if not SafeHouse or not SafeHouse.isSafeHouse then
        return false
    end
    return SafeHouse.isSafeHouse(square, nil, true) and true or false
end

local function isHiddenFromPlayers(square, players, minimumDistance)
    for i = 0, players:size() - 1 do
        local player = players:get(i)
        if player and not player:isDead() then
            local dx = square:getX() - player:getX()
            local dy = square:getY() - player:getY()
            if dx * dx + dy * dy < minimumDistance * minimumDistance then
                return false
            end
            local visible = false
            pcall(function()
                visible = square:isCanSee(player:getPlayerNum())
            end)
            if visible then
                return false
            end
        end
    end
    return true
end

local function findSpawnSquare(cell, player, players)
    local detectionRange = UndeadWildlife.getOption("DetectRange", 20)
    local maximumDistance = math.max(10, math.floor(detectionRange * 0.9))
    local minimumDistance = math.max(7, math.floor(maximumDistance * 0.6))
    for _ = 1, CANDIDATE_ATTEMPTS do
        local angle = ZombRandFloat(0, math.pi * 2)
        local distance = minimumDistance + ZombRand(maximumDistance - minimumDistance + 1)
        local x = math.floor(player:getX() + math.cos(angle) * distance)
        local y = math.floor(player:getY() + math.sin(angle) * distance)
        local square = cell:getGridSquare(x, y, player:getZ())
        if square and square:isOutside() and square:isFree(false) and not isSafehouse(square) and isHiddenFromPlayers(square, players, minimumDistance) then
            return square
        end
    end
    return nil
end

local function getDistanceToNearestPlayer(animal, players)
    local nearestDistance = math.huge
    for i = 0, players:size() - 1 do
        local player = players:get(i)
        if player and not player:isDead() then
            nearestDistance = math.min(nearestDistance, animal:DistTo(player))
        end
    end
    return nearestDistance
end

local function maintainEncounterAnimals(players)
    local cell = getCell()
    if not cell then
        return
    end
    local despawnRange = UndeadWildlife.getOption("EncounterDespawnRange", 80)
    local objects = cell:getObjectListForLua()
    local toRemove = {}
    for i = 0, objects:size() - 1 do
        local object = objects:get(i)
        if instanceof(object, "IsoAnimal") and not object:isDead() and object:getModData().UndeadWildlifeEncounterSpawn == true then
            if getDistanceToNearestPlayer(object, players) > despawnRange then
                toRemove[#toRemove + 1] = object
            end
        end
    end
    for _, animal in ipairs(toRemove) do
        animal:removeFromWorld()
        animal:removeFromSquare()
    end
end

local function countNearbyEncounters(player)
    local cell = player:getCell()
    if not cell then
        return 0
    end
    local count = 0
    local despawnRange = UndeadWildlife.getOption("EncounterDespawnRange", 80)
    local objects = cell:getObjectListForLua()
    for i = 0, objects:size() - 1 do
        local object = objects:get(i)
        if instanceof(object, "IsoAnimal") and not object:isDead() and object:getModData().UndeadWildlifeEncounterSpawn == true and object:DistTo(player) <= despawnRange then
            count = count + 1
        end
    end
    return count
end

local function pickEncounterType()
    return ENCOUNTER_TYPES[ZombRand(#ENCOUNTER_TYPES) + 1]
end

local function getEncounterChance()
    local startingChance = UndeadWildlife.getOption("PopulationSpawnChance", 17)
    local weeklyIncrease = UndeadWildlife.getOption("WeeklyEncounterIncrease", 1)
    local maximumChance = UndeadWildlife.getOption("MaximumEncounterChance", 21)
    local elapsedWeeks = math.floor(getGameTime():getWorldAgeHours() / (24 * 7))
    return math.min(maximumChance, startingChance + elapsedWeeks * weeklyIncrease)
end

local function spawnEncounter(player, players)
    local cell = player:getCell()
    if not cell then
        return false
    end
    local square = findSpawnSquare(cell, player, players)
    if not square then
        return false
    end
    local animalType = pickEncounterType()
    local animal = IsoAnimal.new(cell, square:getX(), square:getY(), square:getZ(), animalType, UndeadWildlife.pickBreed(animalType))
    if not animal then
        return false
    end
    animal:setWild(false)
    animal:getModData().UndeadWildlifeEncounterSpawn = true
    animal:getModData().UndeadWildlifeEncounterTarget = getPlayerKey(player)
    animal:getModData().UndeadWildlifeEncounterSeekUntil = getTimestampMs() + SEEK_DURATION_MS
    animal:addToWorld()
    return true
end

local function updateEncounters()
    if isClient() or not UndeadWildlife.getOption("Enabled", true) or not UndeadWildlife.getOption("EncountersEnabled", true) then
        return
    end
    tickCounter = tickCounter + 1
    if tickCounter < CHECK_TICKS then
        return
    end
    tickCounter = 0
    local players = getPlayers()
    if not players or players:size() == 0 then
        return
    end
    maintainEncounterAnimals(players)

    -- [KentuckyExpress] One roll per player per in-game hour, like bears and
    -- wolves. Only players who are outdoors when the hour turns are rolled.
    local worldHour = math.floor(getGameTime():getWorldAgeHours())
    if lastRollWorldHour == worldHour then
        return
    end
    lastRollWorldHour = worldHour
    local chance = getEncounterChance()
    for i = 0, players:size() - 1 do
        local player = players:get(i)
        -- [KentuckyExpress] No supplemental encounters for invisible (ghost) admins.
        if player and not player:isDead() and not player:isInvisible() and not player:isInARoom() then
            local nearby = countNearbyEncounters(player)
            if nearby < UndeadWildlife.getOption("MaxNearby", 2) then
                local roll = ZombRand(100)
                if roll < chance then
                    local ok, result = pcall(spawnEncounter, player, players)
                    print("[UndeadWildlife] hourly roll hour=" .. tostring(worldHour)
                        .. " player=" .. tostring(getPlayerKey(player))
                        .. " roll=" .. tostring(roll) .. " chance=" .. tostring(chance)
                        .. " result=spawn ok=" .. tostring(ok) .. " spawned=" .. tostring(result))
                end
            end
        end
    end
end

Events.OnTick.Add(updateEncounters)

-- [KentuckyExpress] Admin test spawn from the shared admin context menu
-- (Admin -> Wildlife -> Infected animals). Spawns one infected animal of the
-- requested type on the clicked tile. It is not an encounter spawn, so it is
-- never auto-despawned by the encounter cleanup.
local function isAdminPlayer(player)
    if not isServer() then return true end
    if not player then return false end
    local access = nil
    pcall(function() access = player:getAccessLevel() end)
    return string.lower(tostring(access or "")) == "admin"
end

local function onAdminCommand(module, command, player, args)
    if module ~= "UndeadWildlife" or command ~= "AdminSpawn" then return end
    if not isAdminPlayer(player) then
        print("[UndeadWildlife] AdminSpawn denied: insufficient access level")
        return
    end
    args = args or {}
    local animalType = tostring(args.type or "")
    local x, y, z = tonumber(args.x), tonumber(args.y), tonumber(args.z) or 0
    if string.sub(animalType, 1, 8) ~= "infected" or not x or not y
            or not (AnimalDefinitions and AnimalDefinitions.animals[animalType]) then
        print("[UndeadWildlife] AdminSpawn ignored: bad args type=" .. animalType
            .. " x=" .. tostring(x) .. " y=" .. tostring(y))
        return
    end
    x, y, z = math.floor(x), math.floor(y), math.floor(z)
    local cell = getCell()
    local ok, result = pcall(function()
        local animal = IsoAnimal.new(cell, x, y, z, animalType, UndeadWildlife.pickBreed(animalType))
        if not animal then return false end
        animal:setWild(false)
        animal:addToWorld()
        return true
    end)
    print(string.format("[UndeadWildlife] AdminSpawn type=%s at %d,%d,%d ok=%s result=%s",
        animalType, x, y, z, tostring(ok), tostring(result)))
end

Events.OnClientCommand.Add(onAdminCommand)
