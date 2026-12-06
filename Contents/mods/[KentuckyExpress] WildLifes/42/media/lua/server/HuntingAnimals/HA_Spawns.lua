--[[
    Wild spawns: which animal lives where.

    On the Real USA country map the state under the player decides (HA_StatesData.lua, from Real USA's own
    states raster; each species' range in tools/catalog.json, generated into HA_Catalog.lua). On any other
    map the sandbox region applies (default Kentucky: the species marked as living there).

    Every game minute, for each player outdoors or driving, the 300 x 300 area round the player may get one
    group if its timer has run out (at most one group a player every 3 game minutes): a species picked by
    weight from those of the region whose habitat is there (forest, open country, water or any), a group
    sized like the species' herd (its migration group: males, females, young; for a species whose group has
    no male, the cougar, bobcat, bears and alligator, two groups in five are a lone male), set down on open,
    dry, outdoor ground: 28 to 45 squares behind or beside a player standing still, 32 to 50 squares ahead
    of a moving one. Never in a town (three or more buildings within 40 squares), and nothing while the
    player stands in one. Then the area waits a day or three before the next group. The wood round the
    player (Spawns.forestDensity: trees on the land within 30 squares, on the country map half from its
    real tree cover) speeds it all up: thick forest twice as often, bare ground 0.6 times (a group at most
    every 1.5 to 5 game minutes), and 12 to 20 of ours may be near. The young of a group get a mother from
    it. An area that already has enough of
    our animals near the player gets nothing; animals far from every player now and then wander off the map
    (they are removed), so a long game in one place does not fill up.

    The ground on the Real USA country map is its real land cover (HA_HabitatData.lua, tools/gen_habitat.py
    from the map's rusa_nature.bin): a 128-square block's biome (desert, plains, north woods...) and the share
    of its wild land that is trees. A forest species weighs that share, an open-country one the rest, a
    species of any ground its full weight; a species with "biomes" in the catalog lives only in those biomes,
    one with "avoid" never in those (the alligator only on the southern coastal plain, the opossum never in
    the deserts). A Farm or FarmLand zone is fields (no trees). The game's own zones say nothing about the
    land there: vanilla's doMapZones skips the map's Forest, DeepForest and Vegitation zones, and the game
    gives every chunk without a foraging zone a "DeepForest" zone (no biome image there), so before
    2026-11-25 every forest species spawned in Death Valley and the open-country ones almost never.
    Elsewhere (vanilla and other maps) the zones decide: Forest, DeepForest and Real USA's ZoneStory
    "Forest" are forest; Vegitation (sic), FarmLand and Farm are open country; ground with no habitat zone
    (B42's other generated forests among it, see HABITAT) takes every land species. On every map: never on roads (Nav), parking and curbs (ParkingStall), towns (TownZone), trailer
    parks, animal pens (Ranch), a built place's ZombiesType zone, or within 8 squares of a building (Real
    USA has no TownZone, so that is what keeps its towns clear).

    The state and land grids (HA_StatesData.lua, HA_HabitatData.lua) are parsed with string.find/sub only
    (no gmatch).
    Debug (HA_DebugMenu.lua): Spawns.report(x, y) and Spawns.groupNow(player), also as client commands.

    Seasons (Spawns.season): ducks and geese weigh three times as much in the migration peaks (March,
    April, October, November) and come in flocks twice the size; in summer they are fewer in the south, in
    midwinter rare in the north and more common in the south. Hunting's decoys draw a flock of them
    (decoyFlock, Hunting.spawnHooks.waterfowl). "Report region" shows the month's factor.

    Server or single player only (a multiplayer client does nothing here); spawned animals reach clients
    as any animal does. Sandbox: HuntingAnimals.WildSpawns, SpawnRate, Region, and Spawn_<id> per species.
]]

if isClient() then return end

require "HuntingAnimals/HA_Core"
require "HuntingAnimals/HA_Catalog"
require "HuntingAnimals/HA_StatesData"
require "HuntingAnimals/HA_HabitatData"

local HA = HuntingAnimals
local Spawns = {}
HA.Spawns = Spawns

local EAST = { ME=1, NH=1, VT=1, MA=1, RI=1, CT=1, NY=1, NJ=1, PA=1, DE=1, MD=1, VA=1, WV=1, NC=1, SC=1, GA=1, FL=1,
               AL=1, MS=1, TN=1, KY=1, OH=1, IN=1, IL=1, MI=1, WI=1, MN=1, IA=1, MO=1, AR=1, LA=1 }
-- Zone types as the maps spell them (checked in vanilla Muldraugh's and Real USA's objects.lua):
-- "Vegitation" is the game's own spelling; "Vegetation" is kept in case a map spells it right.
-- Not here on purpose: the forests B42 makes from vanilla's biome images (PHForest, PRForest, BirchForest,
-- OrganicForest... server/metazones/BiomeMapConfig.lua), 31 percent of vanilla's biome pixels; they read as
-- bare ground (every land species). As forest they would leave the open-country species (dove, bobwhite,
-- groundhog) only FarmLand, 6 percent, since B42 makes no Vegitation (2026-11-25 count).
local HABITAT = { Forest = "forest", DeepForest = "forest",
                  Vegitation = "open", Vegetation = "open", FarmLand = "open", Farm = "open" }
-- Never set down on: roads (Nav), parking, curbs and junkyards (ParkingStall), towns (vanilla TownZone),
-- trailer parks and farm animal pens (Ranch).
local NO_SPAWN = { TownZone = 1, TrailerPark = 1, ParkingStall = 1, Nav = 1, Ranch = 1 }
-- ZombiesType zones name the place they cover. Wild ones: Real USA's RUSA_Wild, Survivalist and Cultists
-- (32 x 32 camps in the woods) and farms; the rest on both maps (Police, FireDept, TrailerPark, Gas2Go,
-- Offices, Restaurant...) are built places.
local WILD_ZOMBIES = { RUSA_Wild = 1, Survivalist = 1, Cultists = 1, Farm = 1, Forest = 1, DeepForest = 1, [""] = 1 }

local function sb(name, default)
    local v = SandboxVars and SandboxVars.HuntingAnimals and SandboxVars.HuntingAnimals[name]
    if v == nil then return default end
    return v
end

local function log(m) HA.log("spawns: " .. tostring(m)) end

-- the per-species switch (sandbox page Hunting Animals: Spawns, HuntingAnimals.Spawn_<id>); on unless set off
function Spawns.allowed(id)
    return sb("Spawn_" .. tostring(id), true) ~= false
end
HA.spawnAllowed = Spawns.allowed

-- ---------------------------------------------------------------------------- where the player is
-- A row is "<code><count>,<code><count>,..." with a two-letter code (XX: no state). Split on the commas
-- with plain string.find/sub (no patterns, no gmatch), so any two characters count as a code and every run
-- moves x on, whatever its code is.
local function parseRow(row)
    local runs, x, i, len = {}, 0, 1, #row
    while i <= len do
        local j = string.find(row, ",", i, true) or (len + 1)
        local n = tonumber(string.sub(row, i + 2, j - 1))
        if not n then break end
        x = x + n
        runs[#runs + 1] = { x, string.sub(row, i, i + 1) }
        i = j + 1
    end
    return runs
end

-- the code of grid cell cx, cy (rows parsed once, when first asked), nil for XX or off the grid
local function codeAt(rows, cache, cx, cy)
    if not rows or cx < 0 or cy < 0 or cy >= #rows then return nil end
    local runs = cache[cy]
    if not runs then
        runs = parseRow(rows[cy + 1])
        cache[cy] = runs
    end
    for _, r in ipairs(runs) do
        if cx < r[1] then
            if r[2] == "XX" then return nil end
            return r[2]
        end
    end
    return nil
end

local stateCache, landCache = {}, {}
local function stateAtCell(cx, cy) return codeAt(HA.STATE_ROWS, stateCache, cx, cy) end
Spawns.stateAtCell = stateAtCell

-- the real land at x, y on the country map (HA_HabitatData.lua): its biome ("desert", "plains", ...;
-- "shared" for alpine, dunes and other land of no one biome) and the share of its wild land that is
-- trees, 0 to 1; nil where the grid has nothing (open water, town cores, off the map)
function Spawns.landAt(x, y)
    local c = HA.HABITAT_CELL or 128
    local code = codeAt(HA.HABITAT_ROWS, landCache, math.floor(x / c), math.floor(y / c))
    if not code then return nil end
    local d = tonumber(string.sub(code, 2, 2))
    if not d then return nil end
    return (HA.HABITAT_BIOMES and HA.HABITAT_BIOMES[string.sub(code, 1, 1)]) or "shared", d / 9
end

function Spawns.region(x, y)
    local country = false
    pcall(function() country = RealUSA and RealUSA.inCountryWorld and RealUSA.inCountryWorld() end)
    if country then
        local c = HA.STATE_CELL or 256
        return stateAtCell(math.floor(x / c), math.floor(y / c)), true
    end
    return sb("Region", "KY"), false
end

local function livesIn(def, state, country)
    if not country and state == "KY" then return def.kentucky == true end
    for _, r in ipairs(def.range or {}) do
        if r == state or r == "ALL" or (r == "EAST" and EAST[state]) then return true end
    end
    return false
end

-- ---------------------------------------------------------------------------- the ground
-- What the zones at x, y say: blocked (a road, a pen, a built place), the habitat kinds there (forest,
-- open), whether a Farm or FarmLand zone covers it, and every "type/name" for the debug report. Ground
-- with no habitat zone at all is bare.
local function zoneInfo(x, y)
    local info = { blocked = false, kinds = {}, bare = true, names = {}, farm = false }
    pcall(function()
        local list = getWorld():getMetaGrid():getZonesAt(x, y, 0)
        for i = 0, list:size() - 1 do
            local z = list:get(i)
            local typ, name = tostring(z:getType()), tostring(z:getName() or "")
            info.names[#info.names + 1] = name ~= "" and (typ .. "/" .. name) or typ
            if NO_SPAWN[typ] then info.blocked = true end
            if typ == "ZombiesType" and not WILD_ZOMBIES[name] then info.blocked = true end
            if typ == "Farm" or typ == "FarmLand" then info.farm = true end
            local kind = HABITAT[typ] or (typ == "ZoneStory" and name == "Forest" and "forest") or nil
            if kind then info.kinds[kind] = true; info.bare = false end
        end
    end)
    return info
end
Spawns.zoneInfo = zoneInfo

-- How much the ground at x, y suits forest and open-country species (0 to 1 each) and its biome; kept on
-- info. On the country map from the real land cover (the zones there are the game's DeepForest fill and
-- say nothing); where the land grid has nothing, every land species fits. Elsewhere from the zones.
local function land(info, x, y, country)
    if info.land then return info.land end
    local L = { forest = 1, open = 1, biome = nil, trees = nil, source = "bare ground (every land species)" }
    if country then
        local biome, trees = Spawns.landAt(x, y)
        if biome then
            if info.farm then trees = 0 end
            L.forest, L.open, L.biome, L.trees = trees, 1 - trees, biome, trees
            L.source = ("land cover: %s, trees %d%%%s"):format(biome, math.floor(trees * 100 + 0.5),
                info.farm and " (a farm's fields)" or "")
        elseif info.farm then
            L.forest, L.source = 0, "a farm's fields"
        else
            L.source = "no land data here (every land species)"
        end
    elseif not info.bare then
        L.forest = info.kinds.forest and 1 or 0
        L.open = info.kinds.open and 1 or 0
        local kinds = {}
        for k in pairs(info.kinds) do kinds[#kinds + 1] = k end
        table.sort(kinds)
        L.source = "zones: " .. table.concat(kinds, "+")
    end
    info.land = L
    return L
end

local function listHas(list, v)
    for _, x in ipairs(list) do if x == v then return true end end
    return false
end

local function nearWater(x, y, r)
    local cell = getCell()
    for d = 2, r, 3 do
        for _, o in ipairs({ { d, 0 }, { -d, 0 }, { 0, d }, { 0, -d }, { d, d }, { -d, -d }, { d, -d }, { -d, d } }) do
            local sq = cell:getGridSquare(x + o[1], y + o[2], 0)
            if sq and sq:isWaterSquare() then return true end
        end
    end
    return false
end
Spawns.nearWater = nearWater

-- At the water's edge the water's animals are most of what one meets: a water species weighs this many
-- times its catalog weight there. Without it, on the Real USA map (water within 25 squares of 1 to 26
-- percent of the wild land, by state) alligators were 1 pick in 2,000 and beavers 1 in 400.
local WATER_BOOST = 4

-- how well a species fits the ground: 0 when not in its biomes, else forest the tree share (0 to 1), open
-- country the rest, water WATER_BOOST with water within 25 squares (0 without), any ground 1
local function fitness(def, L, x, y, waterCache)
    if L.biome and L.biome ~= "shared" then
        if def.biomes and not listHas(def.biomes, L.biome) then return 0 end
        if def.avoid and listHas(def.avoid, L.biome) then return 0 end
    end
    local zone = def.zone or "any"
    if zone == "water" then
        if waterCache.v == nil then waterCache.v = nearWater(x, y, 25) end
        return waterCache.v and WATER_BOOST or 0
    end
    if zone == "forest" then return L.forest end
    if zone == "open" then return L.open end
    return 1
end

local function goodGround(sq)
    if not sq or not sq:isOutside() or sq:isWaterSquare() then return false end
    local ok = false
    pcall(function() ok = sq:isFree(false) and sq:getBuilding() == nil end)
    return ok
end

-- a building within 8 squares: a yard, a street, a town (Real USA has no TownZone to say so)
local function nearBuilding(x, y)
    local cell = getCell()
    for dx = -8, 8, 4 do
        for dy = -8, 8, 4 do
            local sq = cell:getGridSquare(x + dx, y + dy, 0)
            if sq and sq:getBuilding() then return true end
        end
    end
    return false
end
Spawns.nearBuilding = nearBuilding

-- How wooded the ground round x, y is, 0 to 1 (owner, 2026-11-25: "more dense the forest = more animal
-- spawns"). Here: the share of land squares with a tree, every 4th square within 30, a share of 0.4 or
-- more counting as full forest (a square holds one tree; the trunks of a thick wood stand a square or two
-- apart). On the Real USA country map half of it is the block's real tree cover (HA_HabitatData.lua), so
-- a map whose trees are not all tree objects still reads. Returns the density and the local share.
local FOREST_FULL = 0.4
local function forestDensity(x, y, country)
    local cell = getCell()
    local trees, landN = 0, 0
    for dx = -30, 30, 4 do
        for dy = -30, 30, 4 do
            if dx * dx + dy * dy <= 900 then
                local sq = cell:getGridSquare(math.floor(x + dx), math.floor(y + dy), 0)
                if sq and not sq:isWaterSquare() then
                    landN = landN + 1
                    local t = false
                    pcall(function() t = sq:HasTree() end)
                    if t then trees = trees + 1 end
                end
            end
        end
    end
    local share = landN > 0 and trees / landN or 0
    local d = math.min(1, share / FOREST_FULL)
    if country then
        local _, cover = Spawns.landAt(x, y)
        if cover then d = 0.5 * d + 0.5 * cover end
    end
    return d, share
end
Spawns.forestDensity = forestDensity

-- what the density does: groups come FOREST_MIN (bare ground) to FOREST_MAX (thick forest) times as often,
-- and the cap on our animals near the player goes from CAP_OPEN to CAP_FOREST
local FOREST_MIN, FOREST_MAX = 0.6, 2.0
local CAP_OPEN, CAP_FOREST = 12, 20
local function forestFactor(d) return FOREST_MIN + (FOREST_MAX - FOREST_MIN) * d end
Spawns.forestFactor = forestFactor

-- a town: three or more buildings within 40 squares (Real USA marks no TownZone, and its towns are
-- buildings on bare ground, so a lot between houses passed the 8-square rule). No group is set down in
-- one, and a player standing in one gets none (owner, 2026-11-25: "no animals spawn in cities").
local TOWN_R, TOWN_STEP, TOWN_N = 40, 5, 3
local function inTown(x, y)
    local cell = getCell()
    local seen, n = {}, 0
    for dx = -TOWN_R, TOWN_R, TOWN_STEP do
        for dy = -TOWN_R, TOWN_R, TOWN_STEP do
            if dx * dx + dy * dy <= TOWN_R * TOWN_R then
                local sq = cell:getGridSquare(math.floor(x + dx), math.floor(y + dy), 0)
                local b = sq and sq:getBuilding()
                if b then
                    local id = tostring(b)
                    pcall(function() id = b:getID() end)
                    if not seen[id] then
                        seen[id] = true
                        n = n + 1
                        if n >= TOWN_N then return true end
                    end
                end
            end
        end
    end
    return false
end
Spawns.inTown = inTown

-- a square for a group, on open dry ground away from roads, pens, houses and towns; returns the square
-- and what its zones say. A player standing still gets it 28 to 45 squares behind or beside (out of
-- sight). A moving player (on foot, noclip or driving) gets it 32 to 50 squares AHEAD, off to either
-- side of the way he goes: placed behind, a traveller never met a group (owner's noclip run, 2026-11-25).
-- 50 stays inside the loaded ground round the player.
-- Kentucky Express: dminOver/dmaxOver replace the distance band (the hourly rolls use 60 to 80)
local function spawnSquare(player, vx, vy, dminOver, dmaxOver)
    local px, py = player:getX(), player:getY()
    local base, spread, dmin, dmax
    if vx and (vx * vx + vy * vy) > 0 then
        base, spread, dmin, dmax = math.atan2(vy, vx), 0.9, 32, 50
    else
        local fx, fy = 0, 1
        pcall(function() local v = player:getForwardDirection(); fx, fy = v:getX(), v:getY() end)
        base, spread, dmin, dmax = math.atan2(-fy, -fx), 1.4, 28, 45
    end
    if dminOver and dmaxOver then dmin, dmax = dminOver, dmaxOver end
    local cell = getCell()
    for _ = 1, 24 do
        local a = base + ZombRandFloat(-spread, spread)
        local d = ZombRandFloat(dmin, dmax)
        local x, y = math.floor(px + math.cos(a) * d), math.floor(py + math.sin(a) * d)
        local sq = cell:getGridSquare(x, y, 0)
        if goodGround(sq) then
            local info = zoneInfo(x, y)
            if not info.blocked and not nearBuilding(x, y) and not inTown(x, y) then return sq, info end
        end
    end
    return nil
end

-- ---------------------------------------------------------------------------- the world's records
local function world()
    local t = ModData.getOrCreate("HuntingAnimals")
    t.areas = t.areas or {}
    return t
end

local function hoursNow() return getGameTime():getWorldAgeHours() end

local function ourAnimalsNear(x, y, r)
    local n = 0
    pcall(function()
        local list = getCell():getAnimals()
        for i = 0, list:size() - 1 do
            local a = list:get(i)
            if HA.speciesOfType and HA.speciesOfType(a:getAnimalType()) and not a:isDead() then
                local dx, dy = a:getX() - x, a:getY() - y
                if dx * dx + dy * dy < r * r then n = n + 1 end
            end
        end
    end)
    return n
end

-- ---------------------------------------------------------------------------- one group
local function breedOf(typ)
    local def = AnimalDefinitions.getDef(typ)
    if not def then return nil end
    local list = def:getBreeds()
    return list:size() > 0 and list:get(0) or nil
end

local function put(typ, x, y)
    local breed = breedOf(typ)
    if not breed then return nil end
    if not HA.typeHasModel(typ) then return nil end
    local a = addAnimal(getCell(), x, y, 0, typ, breed)
    if not a then return nil end
    pcall(function() a:setWild(true) end)
    a:addToWorld()
    return a
end

-- ---------------------------------------------------------------------------- the seasons
-- Ducks and geese move with the seasons. Both have birds that stay all year over much of the country,
-- and the migration brings far more through in March and April and in October and November (more groups,
-- in bigger flocks); in summer they breed mostly in the north, in midwinter the northern water freezes
-- and most go south, where they winter. Other species: 1.
local WATERFOWL = { mallard = true, canadagoose = true }
local NORTH = { ME = 1, NH = 1, VT = 1, MA = 1, CT = 1, RI = 1, NY = 1, PA = 1, NJ = 1, OH = 1, MI = 1, IN = 1,
                IL = 1, WI = 1, MN = 1, IA = 1, ND = 1, SD = 1, NE = 1, MT = 1, WY = 1, ID = 1, WA = 1, OR = 1 }

local function month()
    local m = 0
    pcall(function() m = getGameTime():getMonth() end)    -- 0 = January
    return m
end

function Spawns.season(id, state)
    if not WATERFOWL[id] then return 1 end
    local m = month()
    if m == 2 or m == 3 or m == 9 or m == 10 then return 3 end    -- the migration peaks
    if m == 4 or m == 8 then return 1.5 end                         -- May, September
    local north = NORTH[state] ~= nil
    if m >= 5 and m <= 7 then return north and 1.0 or 0.6 end       -- summer: breeding, mostly north
    return north and 0.15 or 1.8                                    -- December to February: wintering south
end

-- a migrating flock is twice the usual group
local function flockFactor(id)
    local m = month()
    return (WATERFOWL[id] and (m == 2 or m == 3 or m == 9 or m == 10)) and 2 or 1
end

function Spawns.group(species, sq)
    local made = HA.added[species]
    if not made then return 0 end
    local mg = MigrationGroupDefinitions and MigrationGroupDefinitions[species] or {}
    local males = mg.maxMale or 1
    local females = ZombRand(mg.minAnimal or 1, (mg.maxAnimal or 2) + 1) * flockFactor(species)
    local babies = 0
    for _ = 1, females do
        if ZombRand(100) < (mg.babyChance or 20) then babies = babies + 1 end
    end
    -- maxMale = 0 (cougar, bobcat, bears, alligator): the group is a mother and her young, and the males
    -- roam alone, so two groups in five are a lone male instead
    if males <= 0 and made.male and ZombRand(100) < 40 then
        males, females, babies = 1, 0, 0
    end
    local x0, y0 = sq:getX(), sq:getY()
    local n = 0
    local function one(typ)
        if not typ then return nil end
        for _ = 1, 6 do
            local x, y = x0 + ZombRand(-3, 4), y0 + ZombRand(-3, 4)
            local s = getCell():getGridSquare(x, y, 0)
            if goodGround(s) then
                local a = put(typ, x, y)
                if a then n = n + 1 end
                return a
            end
        end
        return nil
    end
    for _ = 1, males do one(made.male) end
    local mothers = {}
    for _ = 1, females do
        local a = one(made.female or made.male)
        if a and made.female then mothers[#mothers + 1] = a end
    end
    -- each young one gets a mother of the group: the game's wander then keeps it by her (it runs to her
    -- once 6 squares off, BaseAnimalBehavior.wanderIdle)
    for i = 1, babies do
        local a = one(made.baby)
        local mom = #mothers > 0 and mothers[(i - 1) % #mothers + 1] or nil
        if a and mom then pcall(function() a:setMother(mom) end) end
    end
    return n
end

-- ---------------------------------------------------------------------------- the tick
-- the species of this region that fit this ground, with their weights (catalog weight x season x how
-- well the ground suits it)
local function candidates(state, country, x, y, info)
    local water = {}
    local choices, total = {}, 0
    local predators = sb("Predators", true)
    local L = land(info, x, y, country)
    for id, def in pairs(HA.catalog or {}) do
        if HA.added[id] and Spawns.allowed(id) and livesIn(def, state, country)
            and (predators or def.group ~= "Predators") then
            local w = (def.spawn or 1) * Spawns.season(id, state) * fitness(def, L, x, y, water)
            if w > 0 then
                choices[#choices + 1] = { id, w }
                total = total + w
            end
        end
    end
    return choices, total
end
Spawns.candidates = candidates

local function pick(state, country, x, y, info)
    if info.blocked then return nil end
    local choices, total = candidates(state, country, x, y, info)
    if total <= 0 then return nil end
    local r = ZombRandFloat(0, total)
    for _, c in ipairs(choices) do
        r = r - c[2]
        if r <= 0 then return c[1] end
    end
    return choices[#choices][1]
end

local function players()
    local out = {}
    if isServer() then
        local list = getOnlinePlayers()
        for i = 0, list:size() - 1 do out[#out + 1] = list:get(i) end
    else
        for i = 0, getNumActivePlayers() - 1 do
            local p = getSpecificPlayer(i)
            if p then out[#out + 1] = p end
        end
    end
    return out
end
Spawns.players = players

-- Checked every game minute (it was every ten: a traveller crossed whole areas between two looks), at
-- most one group a player every GAP game minutes divided by the forest factor (1.5 in thick forest, 5 on
-- bare ground: a traveller on fresh ground meets no area timer, so the gap is what the forest changes);
-- each 300 x 300 area still waits a day or three after a group (also divided by the forest factor).
-- Driving counts too (it was skipped): the group is set ahead, off the road.
local GAP = 3
local GAP_MIN = GAP / FOREST_MAX
local moved = {}                             -- player key -> { x, y, minute }

function Spawns.tick()
    if not sb("WildSpawns", true) then return end
    local rate = (sb("SpawnRate", 100) or 100) / 100
    if rate <= 0 then return end
    local W = world()
    local now = hoursNow()
    local minute = math.floor(now * 60 + 0.5)
    for _, p in ipairs(players()) do
        local ok = pcall(function()
            if p:isDead() or (not p:isOutside() and not p:getVehicle()) then return end
            local x, y = p:getX(), p:getY()
            local pk = tostring(p:getOnlineID()) .. ":" .. tostring(p:getPlayerNum())
            local last = moved[pk]
            moved[pk] = { x = x, y = y, minute = minute, spawned = last and last.spawned }
            local vx, vy = nil, nil
            if last and minute - last.minute <= 2 then
                local dx, dy = x - last.x, y - last.y
                if dx * dx + dy * dy > 9 then vx, vy = dx, dy end   -- more than 3 squares a minute: moving
            end
            if last and last.spawned and minute - last.spawned < GAP_MIN then return end
            local key = math.floor(x / 300) .. "_" .. math.floor(y / 300)
            local area = W.areas[key]
            if area and area.next and now < area.next then return end
            if inTown(x, y) then return end                         -- in a town: nothing, and no wait set
            local state, country = Spawns.region(x, y)
            if not state then return end
            -- the wood round the player: groups come more often, and more of ours may be about, in forest
            -- (a skipped look sets no area wait, so open ground is only slower, never shut)
            local dens = forestDensity(x, y, country)
            local f = forestFactor(dens)
            if last and last.spawned and minute - last.spawned < GAP / f then return end
            if ourAnimalsNear(x, y, 60) >= math.floor(CAP_OPEN + (CAP_FOREST - CAP_OPEN) * dens) then return end
            local sq, info = spawnSquare(p, vx, vy)
            if not sq then return end
            local species = pick(state, country, sq:getX(), sq:getY(), info)
            local wait = ZombRandFloat(24, 72) / rate / f
            local n = species and Spawns.group(species, sq) or 0
            if n > 0 then
                moved[pk].spawned = minute
                log(("%s x%d in %s at %d,%d (%s, forest %d%%)"):format(species, n, state, sq:getX(), sq:getY(),
                    vx and "ahead" or "behind", math.floor(dens * 100 + 0.5)))
            else
                -- nothing fits this ground, or no animal of the group found room: look again soon
                wait = ZombRandFloat(6, 12)
            end
            W.areas[key] = { next = now + wait }
        end)
        if not ok then log("tick failed") end
    end
end

-- animals of ours far from every player now and then leave the map
function Spawns.thin()
    local list = nil
    pcall(function() list = getCell():getAnimals() end)
    if not list then return end
    local ps = players()
    local gone = {}
    for i = 0, list:size() - 1 do
        local a = list:get(i)
        if HA.speciesOfType and HA.speciesOfType(a:getAnimalType()) and not a:isDead() and not HA.onHook(a) then
            local far = true
            for _, p in ipairs(ps) do
                local dx, dy = a:getX() - p:getX(), a:getY() - p:getY()
                if dx * dx + dy * dy < 90 * 90 then far = false; break end
            end
            if far and ZombRand(100) < 3 then gone[#gone + 1] = a end
        end
    end
    for _, a in ipairs(gone) do
        pcall(function() a:removeFromWorld(); a:removeFromSquare() end)
    end
end

-- ---------------------------------------------------------------------------- debug (HA_DebugMenu.lua)
-- what the spawn rules see at x, y, as lines of text
function Spawns.report(x, y)
    x, y = math.floor(x), math.floor(y)
    local st, country = Spawns.region(x, y)
    local info = zoneInfo(x, y)
    local L = land(info, x, y, country)
    local names = {}
    if st then
        local choices, total = candidates(st, country, x, y, info)
        table.sort(choices, function(a, b) return a[2] > b[2] end)
        for _, c in ipairs(choices) do
            names[#names + 1] = ("%s %d%%"):format(c[1], math.floor(100 * c[2] / total + 0.5))
        end
    end
    local key = math.floor(x / 300) .. "_" .. math.floor(y / 300)
    local area = world().areas[key]
    local left = area and area.next and (area.next - hoursNow()) or 0
    local dens, share = forestDensity(x, y, country)
    local cap = math.floor(CAP_OPEN + (CAP_FOREST - CAP_OPEN) * dens)
    local lines = {
        ("Region %s at %d,%d (%s)"):format(tostring(st or "none"), x, y, country and "Real USA map" or "sandbox region"),
        "Zones: " .. (#info.names > 0 and table.concat(info.names, ", ") or "none"),
        ("Ground: %s%s (forest x%.2f, open x%.2f)%s"):format(info.blocked and "blocked, " or "", L.source, L.forest, L.open,
            nearBuilding(x, y) and ", a building within 8" or ""),
        "Fits here: " .. (#names > 0 and table.concat(names, ", ") or "nothing"),
        ("Area %s: %s, our animals within 60: %d of %d"):format(key, left > 0 and ("next group in %.1f h"):format(left) or "ready",
            ourAnimalsNear(x, y, 60), cap),
        ("Forest: %d%% (trees on %d%% of the land within 30%s): groups x%.1f as often, at most one every %.1f game minutes"):format(
            math.floor(dens * 100 + 0.5), math.floor(share * 100 + 0.5), country and ", with the map's tree cover" or "",
            forestFactor(dens), GAP / forestFactor(dens)),
        ("Season: month %d, waterfowl weight x%.2f (mallard, Canada goose), flocks x%d"):format(month() + 1,
            Spawns.season("mallard", st), flockFactor("mallard")),
        ("Sandbox: spawns %s, rate %s, predators %s, hunt animals %s"):format(tostring(sb("WildSpawns", true)),
            tostring(sb("SpawnRate", 100)), tostring(sb("Predators", true)), tostring(sb("PredatorsHuntAnimals", true))),
    }
    -- the nearest of our animals and what the behaviour makes of it
    local best, bd = nil, 30
    pcall(function()
        local list = getCell():getAnimals()
        for i = 0, list:size() - 1 do
            local a = list:get(i)
            if HA.speciesOfType(a:getAnimalType()) and not a:isDead() then
                local dx, dy = a:getX() - x, a:getY() - y
                local d = math.sqrt(dx * dx + dy * dy)
                if d < bd then best, bd = a, d end
            end
        end
    end)
    if best then
        local what = HA.Behaviour and HA.Behaviour.describe and HA.Behaviour.describe(best) or "no behaviour"
        lines[#lines + 1] = ("Nearest: %s, %.0f squares, %s"):format(tostring(best:getAnimalType()), bd, what)
    end
    return lines
end

-- ---------------------------------------------------------------------------- decoys
-- Hunting's decoys (HuntingWorld.lua, bait "decoy") draw a flock of this region's waterfowl from out of
-- sight: picked by the season weights, set down 30 to 45 squares from the decoys on good ground away from
-- buildings, and sent walking to them. Returns true (Hunting does not walk them itself) or nil.
local function decoyFlock(r)
    local st, country = Spawns.region(r.x, r.y)
    if not st then return nil end
    local choices, total = {}, 0
    for id in pairs(WATERFOWL) do
        local def = HA.catalog and HA.catalog[id]
        if def and HA.added[id] and livesIn(def, st, country) then
            local w = (def.spawn or 1) * Spawns.season(id, st)
            choices[#choices + 1] = { id, w }
            total = total + w
        end
    end
    if total <= 0 then return nil end
    local roll, species = ZombRandFloat(0, total), choices[#choices][1]
    for _, c in ipairs(choices) do
        roll = roll - c[2]
        if roll <= 0 then species = c[1]; break end
    end
    local sq = nil
    for _ = 1, 16 do
        local a = ZombRandFloat(0, 6.2832)
        local d = ZombRandFloat(30, 45)
        local x, y = math.floor(r.x + math.cos(a) * d), math.floor(r.y + math.sin(a) * d)
        local s = getCell():getGridSquare(x, y, 0)
        if s and goodGround(s) and not nearBuilding(x, y) and not inTown(x, y) then sq = s; break end
    end
    if not sq then return nil end
    local n = Spawns.group(species, sq)
    if n <= 0 then return nil end
    pcall(function()
        local list = getCell():getAnimals()
        for i = 0, list:size() - 1 do
            local a = list:get(i)
            if HA.speciesOfType(a:getAnimalType()) == species and math.abs(a:getX() - sq:getX()) < 7
                    and math.abs(a:getY() - sq:getY()) < 7 then
                a:pathToLocation(r.x + ZombRand(-2, 3), r.y + ZombRand(-2, 3), r.z or 0)
            end
        end
    end)
    log(("decoys at %d,%d drew %s x%d"):format(r.x, r.y, species, n))
    return true
end

if Hunting then
    Hunting.spawnHooks = Hunting.spawnHooks or {}
    Hunting.spawnHooks.waterfowl = decoyFlock
end

-- one region group near the player now, past the area timer and the cap
function Spawns.groupNow(player)
    local st, country = Spawns.region(player:getX(), player:getY())
    if not st then return "No state here" end
    local sq, info = spawnSquare(player)
    if not sq then return "No free ground 28 to 45 squares away (roads, houses and pens are skipped)" end
    local species = pick(st, country, sq:getX(), sq:getY(), info)
    if not species then return ("Nothing of %s fits the ground at %d,%d"):format(st, sq:getX(), sq:getY()) end
    local n = Spawns.group(species, sq)
    return ("Spawned %s x%d at %d,%d (%s)"):format(species, n, sq:getX(), sq:getY(), st)
end

-- multiplayer: the debug menu asks the server (admins only)
local function allowed(player)
    if not isServer() then return true end
    local ok = false
    pcall(function() ok = player:getRole():hasCapability(Capability.AddItem) end)
    return ok
end

-- ---------------------------------------------------------------------------- Kentucky Express
-- Natural spawns here do not use the area timers above (Spawns.tick is not hooked up below). Like this
-- mod's bears and wolves, every player outdoors gets one roll per species every 10 game minutes (sandbox
-- HuntingAnimals.<option> is the chance per HOUR in percent; each roll uses a sixth of it). A hit needs none of that species within `near` squares and, for
-- the moose, some trees about; the group (Spawns.group: moose a bull and a cow, a calf one time in two;
-- hogs a boar, 2 to 6 sows and a piglet for half of them) is set 60 to 80 squares behind the player by
-- the same ground rules as before (no roads, towns, pens or houses).
-- how far from the player a group is set: the same band as this mod's bears, wolves and infected animals
local SPAWN_MIN, SPAWN_MAX = 60, 80
local ROLLS_PER_HOUR = 6                     -- Spawns.hourly runs on EveryTenMinutes
local HOURLY = {
    -- trees: share of tree squares within 30 squares of the player that the species needs
    { species = "moose", option = "MooseSpawnChance", near = 100, trees = 0.05 },
    { species = "feralhog", option = "HogSpawnChance", near = 100, trees = 0 },
}

local function speciesNear(species, x, y, r)
    local n = 0
    pcall(function()
        local list = getCell():getAnimals()
        for i = 0, list:size() - 1 do
            local a = list:get(i)
            if not a:isDead() and HA.speciesOfType(a:getAnimalType()) == species then
                local dx, dy = a:getX() - x, a:getY() - y
                if dx * dx + dy * dy < r * r then n = n + 1 end
            end
        end
    end)
    return n
end

local function hourlyRoll(p, h, chance)
    if p:isDead() or not p:isOutside() then return end
    local sp, who = h.species, tostring(p:getUsername())
    local roll = ZombRandFloat(0, 100)
    if roll >= chance then
        log(("%s 10min roll for %s: miss (roll %.2f, roll chance %.2f%%)"):format(sp, who, roll, chance))
        return
    end
    local x, y = p:getX(), p:getY()
    if inTown(x, y) then log(("%s roll hit for %s, skipped: in a town"):format(sp, who)); return end
    local near = speciesNear(sp, x, y, h.near)
    if near > 0 then log(("%s roll hit for %s, skipped: %d within %d"):format(sp, who, near, h.near)); return end
    local _, share = forestDensity(x, y, false)
    if share < h.trees then
        log(("%s roll hit for %s, skipped: trees %.1f%% (need %.1f%%)"):format(sp, who, share * 100, h.trees * 100))
        return
    end
    local sq = spawnSquare(p, nil, nil, SPAWN_MIN, SPAWN_MAX)
    if not sq then log(("%s roll hit for %s, skipped: no free ground"):format(sp, who)); return end
    -- the terrain acceptance roll every WildLifes animal shares (KEWildlife.ZoneSpawnRates)
    local zoneOk, zoneWeight, zoneRoll = KEWildlife.zoneAccept(sq:getX(), sq:getY(), 0)
    if not zoneOk then
        log(("%s roll hit for %s, skipped: terrain roll %.1f >= %.1f"):format(sp, who, zoneRoll, zoneWeight))
        return
    end
    local n = Spawns.group(sp, sq)
    log(("%s x%d for %s at %d,%d (roll chance %.2f%%, roll %.2f, trees %.1f%%)"):format(
        sp, n, who, sq:getX(), sq:getY(), chance, roll, share * 100))
end

function Spawns.hourly()
    for _, h in ipairs(HOURLY) do
        local chance = sb(h.option, 0)
        if type(chance) == "number" and chance > 0 then
            chance = chance / ROLLS_PER_HOUR
            for _, p in ipairs(players()) do
                local ok, err = pcall(hourlyRoll, p, h, chance)
                if not ok then log(h.species .. " roll failed: " .. tostring(err)) end
            end
        end
    end
end

-- The [KentuckyExpress] admin menu (client/HuntingAnimals/KE_AdminMenu.lua): one animal on the clicked
-- square, or every loaded animal of a species within a radius of the admin removed.
function Spawns.adminCommand(player, command, args)
    if not player or not allowed(player) or type(args) ~= "table" then return end
    local species = tostring(args.species)
    local made = HA.added[species]
    if not made then log("admin: unknown species " .. species); return end
    local who = tostring(player:getUsername())
    if command == "keSpawn" then
        local typ = made[tostring(args.role)]
        local x, y = tonumber(args.x), tonumber(args.y)
        if not typ or not x or not y then log("admin: bad spawn request from " .. who); return end
        local a = put(typ, math.floor(x), math.floor(y))
        log(("admin: %s spawned %s at %d,%d: %s"):format(who, typ, x, y, a and "ok" or "FAILED"))
    elseif command == "keClear" then
        local r = tonumber(args.radius) or 60
        local px, py = player:getX(), player:getY()
        local n = 0
        local list = getCell():getAnimals()
        for i = list:size() - 1, 0, -1 do
            local a = list:get(i)
            if HA.speciesOfType(a:getAnimalType()) == species then
                local dx, dy = a:getX() - px, a:getY() - py
                if dx * dx + dy * dy <= r * r then
                    if pcall(function() a:remove() end) then n = n + 1 end
                end
            end
        end
        log(("admin: %s removed %d %s within %d"):format(who, n, species, r))
    end
end

function Spawns.debugCommand(player, command)
    if not player or not allowed(player) then return nil end
    local lines = nil
    if command == "report" then
        lines = Spawns.report(player:getX(), player:getY())
    elseif command == "groupNow" then
        lines = { Spawns.groupNow(player) }
    end
    if lines then for _, l in ipairs(lines) do log("debug: " .. l) end end
    return lines
end

if Events then
    -- Kentucky Express: the original area-timer spawner (Spawns.tick) is not used; see Spawns.hourly
    Events.EveryTenMinutes.Add(function() pcall(Spawns.thin) end)
    Events.EveryTenMinutes.Add(function() pcall(Spawns.hourly) end)
    if isServer() then
        Events.OnClientCommand.Add(function(module, command, player, args)
            if module ~= "HuntingAnimals" then return end
            if command == "keSpawn" or command == "keClear" then
                local ok, err = pcall(Spawns.adminCommand, player, command, args)
                if not ok then log("admin command failed: " .. tostring(err)) end
                return
            end
            local lines = Spawns.debugCommand(player, command)
            if lines then sendServerCommand(player, "HuntingAnimals", "debugReply", { text = table.concat(lines, "\n") }) end
        end)
    end
end
