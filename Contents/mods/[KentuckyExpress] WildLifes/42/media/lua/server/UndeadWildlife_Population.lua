require "UndeadWildlife_Core"
require "KentuckyExpress_Wildlife" -- [KentuckyExpress] shared log switch and terrain roll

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
    "infectedbull", -- [KentuckyExpress] the original left the bull out of random encounters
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

-- [KentuckyExpress] Distance-only hiding, like bears: IsoGridSquare:isCanSee()
-- takes a local player index and is not authoritative on a dedicated server.
local function isHiddenFromPlayers(square, players, minimumDistance)
    for i = 0, players:size() - 1 do
        local player = players:get(i)
        if player and not player:isDead() then
            local dx = square:getX() - player:getX()
            local dy = square:getY() - player:getY()
            if dx * dx + dy * dy < minimumDistance * minimumDistance then
                return false
            end
        end
    end
    return true
end

-- [KentuckyExpress] 60-80 tiles, same band as bears and wolves.
local SPAWN_MIN_DISTANCE = 60
local SPAWN_MAX_DISTANCE = 80

local function findSpawnSquare(cell, player, players)
    for _ = 1, CANDIDATE_ATTEMPTS do
        local angle = ZombRandFloat(0, math.pi * 2)
        local distance = SPAWN_MIN_DISTANCE + ZombRand(SPAWN_MAX_DISTANCE - SPAWN_MIN_DISTANCE + 1)
        local x = math.floor(player:getX() + math.cos(angle) * distance)
        local y = math.floor(player:getY() + math.sin(angle) * distance)
        local square = cell:getGridSquare(x, y, player:getZ())
        if square and square:isOutside() and square:isFree(false) and not isSafehouse(square) and isHiddenFromPlayers(square, players, SPAWN_MIN_DISTANCE) then
            return square
        end
    end
    return nil
end

-- [KentuckyExpress] Encounter animals persist like bears and wolves. Only the
-- loaded ones are counted against the server-wide cap (same as wolves).
local function countLoadedEncounters()
    local cell = getCell()
    if not cell then
        return 0
    end
    local count = 0
    local objects = cell:getObjectListForLua()
    for i = 0, objects:size() - 1 do
        local object = objects:get(i)
        if instanceof(object, "IsoAnimal") and not object:isDead() and object:getModData().UndeadWildlifeEncounterSpawn == true then
            count = count + 1
        end
    end
    return count
end

local function pickEncounterType()
    return ENCOUNTER_TYPES[ZombRand(#ENCOUNTER_TYPES) + 1]
end

local function getEncounterChance()
    return UndeadWildlife.getOption("PopulationSpawnChance", 19)
end

local function spawnEncounter(player, players)
    local cell = player:getCell()
    if not cell then
        return false
    end
    local square = findSpawnSquare(cell, player, players)
    if not square then
        KEWildlife.log("infected", "spawn skipped: no free square for " .. tostring(getPlayerKey(player)))
        return false
    end
    -- [KentuckyExpress] Terrain acceptance roll for the chosen square, shared
    -- with bears, wolves, moose and wild boar.
    local zoneOk, zoneWeight, zoneRoll = KEWildlife.zoneAccept(square:getX(), square:getY(), square:getZ())
    if not zoneOk then
        KEWildlife.log("infected", string.format("spawn skipped: terrain roll %.1f >= %.1f for %s",
            zoneRoll, zoneWeight, tostring(getPlayerKey(player))))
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

    -- [KentuckyExpress] One roll per player per 10 in-game minutes, like bears
    -- and wolves. Only players who are outdoors at that moment are rolled.
    -- PopulationSpawnChance stays a per-hour percentage: each roll uses a sixth
    -- of it. worldHour below is the 10-minute slot number (hours * 6).
    local worldHour = math.floor(getGameTime():getWorldAgeHours() * 6)
    if lastRollWorldHour == worldHour then
        return
    end
    lastRollWorldHour = worldHour
    local chance = getEncounterChance() / 6
    local cap = UndeadWildlife.getOption("MaxGlobal", 10)
    local loaded = countLoadedEncounters()
    for i = 0, players:size() - 1 do
        if loaded >= cap then
            KEWildlife.log("infected", "10min roll slot=" .. tostring(worldHour)
                .. " stopped: loaded=" .. tostring(loaded) .. " cap=" .. tostring(cap))
            break
        end
        local player = players:get(i)
        -- [KentuckyExpress] No supplemental encounters for invisible (ghost) admins.
        if player and not player:isDead() and not player:isInvisible() and not player:isInARoom() then
            local roll = ZombRandFloat(0, 100)
            if roll < chance then
                local ok, result = pcall(spawnEncounter, player, players)
                if ok and result == true then
                    loaded = loaded + 1
                end
                if not ok then
                    print("[UndeadWildlife] ERROR during encounter spawn: " .. tostring(result))
                end
                KEWildlife.log("infected", "10min roll slot=" .. tostring(worldHour)
                    .. " player=" .. tostring(getPlayerKey(player))
                    .. " roll=" .. tostring(roll) .. " chance=" .. tostring(chance)
                    .. " result=spawn ok=" .. tostring(ok) .. " spawned=" .. tostring(result)
                    .. " loaded=" .. tostring(loaded) .. "/" .. tostring(cap))
            else
                KEWildlife.log("infected", "10min roll slot=" .. tostring(worldHour)
                    .. " player=" .. tostring(getPlayerKey(player))
                    .. " roll=" .. tostring(roll) .. " chance=" .. tostring(chance) .. " result=miss")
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

local function adminSpawn(player, args)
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

-- [KentuckyExpress] Admin infected removal (Admin -> Wildlife -> Infected
-- animals). radius=nil removes every loaded infected animal; otherwise those on
-- the same floor within radius tiles of (x, y). Only "infected*" types match,
-- so vanilla livestock and wildlife are never touched. Same removal as bears.
local function adminRemove(player, args)
    args = args or {}
    local radius = tonumber(args.radius)
    local cx = tonumber(args.x) or (player and player:getX()) or 0
    local cy = tonumber(args.y) or (player and player:getY()) or 0
    local cz = math.floor(tonumber(args.z) or (player and player:getZ()) or 0)
    local targets = {}
    local cell = getCell()
    local objects = cell and cell:getObjectList()
    if objects then
        for i = 0, objects:size() - 1 do
            local animal = objects:get(i)
            if instanceof(animal, "IsoAnimal") then
                local animalType = tostring(animal:getAnimalType() or "")
                if string.sub(animalType, 1, 8) == "infected" then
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
    for i = 1, #targets do
        local animal = targets[i]
        local ok, err = pcall(function() animal:remove() end)
        if ok then
            removed = removed + 1
        else
            print("[UndeadWildlife] AdminRemove failed err=" .. tostring(err))
        end
    end
    print(string.format("[UndeadWildlife] AdminRemove radius=%s center=%.0f,%.0f,%d found=%d removed=%d",
        tostring(radius), cx, cy, cz, #targets, removed))
    if player then pcall(function() player:Say("Infected animals removed: " .. tostring(removed)) end) end
end

local function onAdminCommand(module, command, player, args)
    if module ~= "UndeadWildlife" then return end
    if command ~= "AdminSpawn" and command ~= "AdminRemove" then return end
    if not isAdminPlayer(player) then
        print("[UndeadWildlife] " .. command .. " denied: insufficient access level")
        return
    end
    if command == "AdminSpawn" then
        adminSpawn(player, args)
    else
        adminRemove(player, args)
    end
end

Events.OnClientCommand.Add(onAdminCommand)
