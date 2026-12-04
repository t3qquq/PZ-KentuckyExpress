-- [KentuckyExpress] Settings / snow compatibility
--
-- Immersive Snow (id ImmersiveSnow) is left untouched; this file only uses the
-- hooks it publishes:
--   * ISnow.AnimalTracks.GROUPS / TYPE_GROUP  -> prints for WildLifes animals
--     (bears, wolves, infected and skeletal animals).
--   * ISnow.isRiding(chr)                     -> no boot prints for a player
--     carried by a Locomotive train.
-- Both mods are optional: every block returns quietly when its mod is absent.

if isServer() then return end

KentuckyExpress = KentuckyExpress or {}
local Compat = {}
KentuckyExpress.SnowCompat = Compat

local LOG = "[KE SnowCompat] "

--------------------------------------------------------------------------
-- 1. Animal prints
--------------------------------------------------------------------------

-- Own groups: a WildLifes definition never names a group Immersive Snow knows
-- ("bear", "WolfPredator", or the infected type's own key), so its lookup falls
-- through to TYPE_GROUP, which we fill below.
local OWN_GROUPS = {
    ke_bear    = { kind = "paw_l", young = "paw_l", step = 0.55, side = 0.16, run = 3.0 },
    ke_bearcub = { kind = "paw_m", young = "paw_m", step = 0.34, side = 0.09, run = 2.5 },
    ke_wolf    = { kind = "paw_l", young = "paw_l", step = 0.38, side = 0.06, run = 2.5 },
    ke_wolfpup = { kind = "paw_s", young = "paw_s", step = 0.24, side = 0.04, run = 2.2 },
}

local OWN_TYPES = {
    bearmale = "ke_bear", bearfemale = "ke_bear", bearcub = "ke_bearcub",
    malewolf = "ke_wolf", femalewolf = "ke_wolf", wolfpup = "ke_wolfpup",
}

-- Infected / skeletal animals: the name left after the prefix and the head
-- suffix -> { vanilla group, young }. Rats leave no prints, as in vanilla.
local INFECTED_BASE = {
    raccoon = { "raccoon", false },
    cockerel = { "chicken", false }, chicken = { "chicken", false },
    turkey = { "turkey", false }, turkeypoult = { "turkey", true },
    rabbit = { "rabbit", false }, rabkitten = { "rabbit", true },
    pig = { "pig", false }, farmpig = { "pig", false },
    piglet = { "pig", true }, farmpiglet = { "pig", true },
    deerdoe = { "deer", false }, deerstag = { "deer", false }, fawn = { "deer", true },
    cow = { "cow", false }, bull = { "cow", false },
    cowcalf = { "cow", true }, calf = { "cow", true },
    ewe = { "sheep", false }, ram = { "sheep", false }, lamb = { "sheep", true },
}
local YOUNG_SCALE = 0.7

local function stripSuffix(name, suffix)
    local n, s = #name, #suffix
    if n > s and string.sub(name, n - s + 1) == suffix then
        return string.sub(name, 1, n - s)
    end
    return name
end

local function infectedBase(animalType)
    local base = nil
    if string.sub(animalType, 1, 8) == "infected" then
        base = string.sub(animalType, 9)
    elseif string.sub(animalType, 1, 6) == "undead" then
        base = string.sub(animalType, 7)
    end
    if not base or base == "" then return nil end
    base = stripSuffix(base, "nohead")
    base = stripSuffix(base, "fullhead")
    return base
end

local function youngGroup(groups, group)
    local name = "ke_young_" .. group
    if not groups[name] then
        local g = groups[group]
        groups[name] = { kind = g.young or g.kind, young = g.young or g.kind,
            step = g.step * YOUNG_SCALE, side = g.side * YOUNG_SCALE,
            run = g.run, gait = g.gait }
    end
    return name
end

function Compat.registerAnimals()
    local tracks = ISnow and ISnow.AnimalTracks
    if not (tracks and tracks.GROUPS and tracks.TYPE_GROUP) then
        print(LOG .. "animal tracks skipped: Immersive Snow hooks not found")
        return
    end
    local groups, types = tracks.GROUPS, tracks.TYPE_GROUP
    local added = 0

    for name, g in pairs(OWN_GROUPS) do
        if not groups[name] then groups[name] = g end
    end
    for animalType, group in pairs(OWN_TYPES) do
        types[animalType] = group
        added = added + 1
    end

    local hostile = UndeadWildlife and UndeadWildlife.HostileTypes
    local infected, unknown = 0, 0
    if hostile then
        for animalType, _ in pairs(hostile) do
            local base = infectedBase(tostring(animalType))
            local entry = base and INFECTED_BASE[base]
            if entry and groups[entry[1]] then
                types[animalType] = entry[2] and youngGroup(groups, entry[1]) or entry[1]
                infected = infected + 1
            elseif base ~= "rat" then
                unknown = unknown + 1
                print(LOG .. "no print mapping for animal type " .. tostring(animalType))
            end
        end
    end
    print(LOG .. "animal tracks registered: own=" .. tostring(added)
        .. " infected=" .. tostring(infected) .. " unmapped=" .. tostring(unknown))
end

--------------------------------------------------------------------------
-- 2. Train riders leave no boot prints
--------------------------------------------------------------------------

-- Every train part is an IsoAnimal whose type starts with "rr_". A character
-- counts as carried when he is close to a part that is moving, or close to any
-- part while standing above the ground (a deck, a walkway, a cab).
local PART_PREFIX = "rr_"
local LIST_MS = 1000          -- refresh of the part list (IsoCell.getAnimals builds a list)
local SAMPLE_MS = 150         -- how often a part's movement is sampled
local MOVE_EPS = 0.03         -- tiles a part must have moved between two samples
local NEAR = 2.5              -- tiles: a rider is this close to some part
local DECK_Z = 0.15           -- above the floor by this much: on a deck
local LIST_RADIUS = 80        -- parts farther than this from player 0 are ignored

local parts = {}              -- { a = animal, x, y, moving }
local listedAt, sampledAt = 0, 0

local function refreshParts(now)
    listedAt = now
    local fresh = {}
    local cell = getCell()
    local list = cell and cell:getAnimals()
    local me = getSpecificPlayer(0)
    if list and me then
        local px, py = me:getX(), me:getY()
        local r2 = LIST_RADIUS * LIST_RADIUS
        local known = {}
        for i = 1, #parts do known[parts[i].a] = parts[i] end
        for i = 0, list:size() - 1 do
            local a = list:get(i)
            local t = a and a:getAnimalType()
            if t and string.sub(t, 1, #PART_PREFIX) == PART_PREFIX then
                local x, y = a:getX(), a:getY()
                local dx, dy = x - px, y - py
                if dx * dx + dy * dy <= r2 then
                    local old = known[a]
                    fresh[#fresh + 1] = old or { a = a, x = x, y = y, moving = false }
                end
            end
        end
    end
    parts = fresh
end

local function sampleParts(now)
    sampledAt = now
    for i = 1, #parts do
        local p = parts[i]
        local x, y = p.a:getX(), p.a:getY()
        local dx, dy = x - p.x, y - p.y
        p.moving = (dx * dx + dy * dy) > (MOVE_EPS * MOVE_EPS)
        p.x, p.y = x, y
    end
end

local function onTick()
    local now = getTimestampMs()
    if now - listedAt >= LIST_MS then refreshParts(now) end
    if now - sampledAt >= SAMPLE_MS then sampleParts(now) end
end

local function localRider(chr)
    if chr ~= getPlayer() or not RR then return false end
    if RR.Ride and RR.Ride.current ~= nil then return true end
    if RR.LocoWalkClient and RR.LocoWalkClient.cur ~= nil then return true end
    local cars = RR.CarInteriorClient
    if cars and (cars.cur ~= nil or cars.climb ~= nil) then return true end
    return false
end

function Compat.onTrain(chr)
    if not chr then return false end
    if localRider(chr) then return true end
    local n = #parts
    if n == 0 then return false end
    local x, y, z = chr:getX(), chr:getY(), chr:getZ()
    local raised = (z - math.floor(z)) > DECK_Z
    local near2 = NEAR * NEAR
    for i = 1, n do
        local p = parts[i]
        if p.moving or raised then
            local dx, dy = p.a:getX() - x, p.a:getY() - y
            if dx * dx + dy * dy <= near2 then return true end
        end
    end
    return false
end

function Compat.hookRiding()
    if not ISnow then
        print(LOG .. "train riders skipped: Immersive Snow not found")
        return
    end
    if not RR then
        print(LOG .. "train riders skipped: Locomotive not found")
        return
    end
    if Compat.ridingHooked then return end
    Compat.ridingHooked = true
    local original = ISnow.isRiding
    ISnow.isRiding = function(chr)
        if original and original(chr) then return true end
        local ok, riding = pcall(Compat.onTrain, chr)
        return ok and riding == true
    end
    Events.OnTick.Add(onTick)
    print(LOG .. "train rider hook installed (had original=" .. tostring(original ~= nil) .. ")")
end

local function onGameStart()
    local okA, errA = pcall(Compat.registerAnimals)
    if not okA then print(LOG .. "animal tracks failed: " .. tostring(errA)) end
    local okR, errR = pcall(Compat.hookRiding)
    if not okR then print(LOG .. "train rider hook failed: " .. tostring(errR)) end
end

Events.OnGameStart.Add(onGameStart)
