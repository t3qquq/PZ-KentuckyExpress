--[[
    Hunting Animals: how a species is added to the game's animal system.

    Every new animal type is a copy of a vanilla type that shares its skeleton (a moose bull starts as a
    copy of "buck"), with its own model, textures, sizes, stages, breed, butchering parts, avatar and
    tracks, so no field the game reads is missing. The anim set is always a vanilla one: the game reads an
    animal's action group (named as its anim set) only from its own media folder, so a mod-only anim set has
    no states at all (no death, no corpse). A type whose body model uses one of our own animationsMeshes (the
    re-proportioned predators, the moose: tools/model/rigs.py) is given the vanilla set that rig's clips are
    named for (HA_Rigs.lua), whatever its species says; every other type keeps its base type's.

    The game reads these tables into Java when the world loads (AnimalDefinitions.loadAnimalDefinitions,
    MigrationGroupDefinitions), so they are filled at boot from media/lua/shared.

    HuntingAnimals.species{
        id = "moose",                      -- stages, breed group, migration group, tracks
        breed = "moose",                   -- breed name (IGUI_Breed_<breed>)
        base = { male = "buck", female = "doe", baby = "fawn" },   -- vanilla types to copy
        baseBreed = "whitetailed",         -- the vanilla breed to copy icons, sounds and parts from
        baseGroup = "deer",                -- the vanilla stage/migration/track group
        set = { animset = "buck" },        -- fields for every type
        types = {
            male   = { id = "moosebull", model = "HA_MooseBull", minSize = 1.65, maxSize = 1.85, ... },
            female = { id = "moosecow",  model = "HA_MooseCow",  ... },
            baby   = { id = "moosecalf", model = "HA_MooseCow",  ... },
        },
        textures = { male = "HA_Moose", female = "HA_Moose", baby = "HA_Moose" },
        sounds = { male = {...}, female = {...}, baby = {...} },  -- optional, else the base breed's
        migration = { minAnimal = 1, ... },  -- optional overrides of the base group's migration
        wildGroup = "deer",                -- optional: the vanilla wild group to copy migration and tracks
                                           -- from, for species based on a farm animal (default baseGroup)
        tracks = "rabbit" or false,        -- optional: whose ground tracks it leaves (default wildGroup)
        spawnIn = { large = 20 },          -- optional: join vanilla umbrella zones with this weight
        hunting = { male = {...}, female = {...}, baby = {...} },  -- Hunting.registerSpecies fields
        hook = { like = "sow", size = 2.8 },   -- optional: goes on a butcher hook like that vanilla type (its
                                           -- hook fields copied; size = the forced size on the hook) for a
                                           -- base the game never hooks (the alligator's rat). The game also
                                           -- needs the anim set's onhook state (the gator plays "ram", which
                                           -- has it).
        feather = "Base.HA_Feather_Duck",  -- optional: the breed's feather item (game birds)
        squeezed = false,                  -- optional: the meshes keep the vanilla UV layout (default: the
                                           -- tools/model layout, so rotten and skinned textures are the
                                           -- HA_SQ_ copies made by gen_squeezed.py)
    }

    Each species is added inside pcall, so one broken species is logged and skipped, not fatal.
]]

-- the vanilla definitions first (normally loaded already: Definitions/ sorts before HuntingAnimals/); a
-- failed require is not fatal, the tables are then checked per species
for _, f in ipairs({ "DeerDefinitions", "PigDefinitions", "CowDefinitions", "TurkeyDefinitions",
                     "ChickenDefinitions", "RabbitDefinitions", "RaccoonDefinitions", "RatDefinitions",
                     "SheepDefinitions", "MigrationGroupDefinitions", "AnimalPartsDefinitions",
                     "AnimalAvatarDefinition", "AnimalTracksDefinitions" }) do
    pcall(require, "Definitions/animal/" .. f)
end
pcall(require, "Hunting/HuntingCore")
pcall(require, "Hunting/HuntingSpecies")
pcall(require, "HuntingAnimals/HA_CarcassModels")     -- our carcass models, each body model's rig (gen_models.py)
pcall(require, "HuntingAnimals/HA_Rigs")              -- each rig's vanilla anim set (rigs.py)

HuntingAnimals = HuntingAnimals or {}
HuntingAnimals.added = HuntingAnimals.added or {}      -- species id -> { male = id, female = id, baby = id }
HuntingAnimals.failed = HuntingAnimals.failed or {}

-- [KentuckyExpress] Routine lines follow the shared wildlife log switch (KEWildlife.Logs);
-- anything that reports a failure or an error is always printed.
pcall(require, "KentuckyExpress_Wildlife")
local function log(msg)
    msg = tostring(msg)
    local always = string.find(msg, "fail") or string.find(msg, "FAIL") or string.find(msg, "error") or string.find(msg, "ERROR")
    if always or (KEWildlife and KEWildlife.logsEnabled()) then print("[HuntingAnimals] " .. msg) end
end
HuntingAnimals.log = log

-- An animal whose body model the game did not resolve crashes the game the first time it is updated or
-- drawn (AnimationPlayer.setModel: null model; 2026-11-24, the alligator and the coyotes). Every place
-- that makes one of our animals asks typeHasModel(typ) BEFORE addAnimal: an animal made at a real square
-- is put on the cell's list by its constructor (IsoGameCharacter: addMovingObject), so it cannot be made
-- first and dropped. The probe is made at 0,0,0, which the constructor does not put on any list.
HuntingAnimals.modelState = {}              -- type -> true (has a body model) / false
local function java(o, name)                -- a Java field by name; debug mode only (the game's rule)
    if not (getDebug and getDebug() and getNumClassFields and getClassField and getClassFieldVal) then
        return "?"
    end
    local ok, v = pcall(function()
        for i = 0, getNumClassFields(o) - 1 do
            local f = getClassField(o, i)
            if tostring(f):sub(-(#name + 1)) == "." .. name then return getClassFieldVal(o, f) end
        end
        return "?"
    end)
    if not ok then return "?" end
    return v
end
HuntingAnimals.javaField = java

local function probe(typ)
    return pcall(function()
        local def = AnimalDefinitions.getDef(typ)
        if not def then return nil end
        local breeds = def:getBreeds()
        if breeds:size() == 0 then return nil end
        local a = addAnimal(getCell(), 0, 0, 0, typ, breeds:get(0))
        return a and a:getAnimalVisual():getModel()
    end)
end

function HuntingAnimals.typeHasModel(typ)
    local s = HuntingAnimals.modelState[typ]
    if s ~= nil then return s end
    local ok, m = probe(typ)
    s = ok and m ~= nil
    HuntingAnimals.modelState[typ] = s
    if not s then
        local def = AnimalDefinitions.getDef(typ)
        log(("NO BODY MODEL for %s%s: never spawned (it would crash the game); model=%s field=%s"):format(
            tostring(typ), ok and "" or (" (" .. tostring(m) .. ")"), tostring(def and java(def, "bodyModelStr")),
            tostring(def and java(def, "bodyModel"))))
    end
    return s
end

-- At the start of a game: every one of our types checked once. If any has no body model, the game's
-- definitions are read again (AnimalDefinitions.loadAnimalDefinitions resolves each body model by its
-- model script) and checked again, all of it logged; a type still without a model is never spawned.
local function allTypes()
    local out = {}
    for _, made in pairs(HuntingAnimals.added) do
        for _, t in pairs(made) do out[#out + 1] = t end
    end
    table.sort(out)
    return out
end

local function checkAll(tag)
    HuntingAnimals.modelState = {}
    local missing = {}
    for _, t in ipairs(allTypes()) do
        if not HuntingAnimals.typeHasModel(t) then missing[#missing + 1] = t end
    end
    log(("body models (%s): %d types, %d without a model%s"):format(tag, #allTypes(), #missing,
        #missing > 0 and (": " .. table.concat(missing, ", ")) or ""))
    return #missing
end

local function onStart()
    if checkAll("game start") > 0 then
        local ok, err = pcall(function() AnimalDefinitions.loadAnimalDefinitions() end)
        log("definitions read again: " .. (ok and "ok" or tostring(err)))
        checkAll("after reading again")
    end
end
if Events.OnGameStart then Events.OnGameStart.Add(onStart) end
if Events.OnServerStarted then Events.OnServerStarted.Add(onStart) end

local HOOK_FIELDS = { "hook", "butcherHookZoom", "butcherHookXoffset", "butcherHookYoffset",
                      "animalPositionSize", "animalPositionX", "animalPositionY", "animalPositionZ" }

local function copy(t)
    local o = {}
    for k, v in pairs(t) do o[k] = v end
    return o
end

local function deepcopy(t)
    if type(t) ~= "table" then return t end
    local o = {}
    for k, v in pairs(t) do o[k] = deepcopy(v) end
    return o
end
HuntingAnimals.copy, HuntingAnimals.deepcopy = copy, deepcopy

-- a copy of a vanilla type's sounds for a breed, or an empty table: species files call this at load time,
-- outside add()'s pcall, so a missing table must not stop the file
function HuntingAnimals.baseSounds(typ, breed)
    local ok, s = pcall(function() return AnimalDefinitions.animals[typ].breeds[breed].sounds end)
    if ok and type(s) == "table" then return deepcopy(s) end
    log("no vanilla sounds for " .. tostring(typ) .. " / " .. tostring(breed))
    return {}
end

local ROLES = { "male", "female", "baby" }

-- vanilla rotten and skinned textures that have an HA_SQ_ copy for our UV layout (tools/model/gen_squeezed.py)
local SQUEEZED = {}
for _, n in ipairs({ "DeerStag_Rotting", "Pig_Rotting", "PigBoar_Rotting", "CowBlack_Rotting", "CowBW_Rotting",
                     "CowBrown_Rotting", "ChickenWhite_Rotting", "ChickenBrown_Rotting", "Rabbit_Rotting",
                     "Raccoon_Rotting", "Rat_Rotting", "RatWhite_Rotting", "Sheep_Rotting", "Turkey_Rotting",
                     "mouse_rotting", "Deer_Skinned", "FarmPig_Skinned", "Cow_Skinned", "Sheep_Skinned" }) do
    SQUEEZED[n] = true
end
local function sq(spec, name)
    if spec.squeezed ~= false and name and SQUEEZED[name] then return "HA_SQ_" .. name end
    return name
end

local function add(spec)
    local id, breed = spec.id, spec.breed or spec.id
    local baseBreed, baseGroup = spec.baseBreed, spec.baseGroup
    local A = AnimalDefinitions
    local types = spec.types

    -- stages: the baby grows into the female or the male
    A.stages[id] = { stages = {} }
    local st = A.stages[id].stages
    local bst = A.stages[baseGroup].stages
    local function grow(role)
        local b = bst[spec.base[role]]
        return (spec.grow and spec.grow[role]) or (b and b.ageToGrow) or 60
    end
    if types.baby then
        st[types.baby.id] = { ageToGrow = grow("baby"), nextStage = types.female and types.female.id,
                              nextStageMale = types.male and types.male.id }
    end
    if types.female then st[types.female.id] = { ageToGrow = grow("female") } end
    if types.male then st[types.male.id] = { ageToGrow = grow("male") } end

    -- the breed, from the vanilla breed: textures replaced, icons kept
    local vb = A.breeds[baseGroup].breeds[baseBreed]
    local b = copy(vb)
    b.name = breed
    if spec.feather then b.featherItem = spec.feather end     -- game birds: their own feathers
    b.texture = spec.textures.female or spec.textures.male
    b.textureMale = spec.textures.male or spec.textures.female
    b.textureBaby = spec.textures.baby or b.texture
    b.rottenTexture = spec.textures.rotten or sq(spec, b.rottenTexture)
    b.sounds = nil
    A.breeds[id] = { breeds = { [breed] = b } }

    local made = {}
    for _, role in ipairs(ROLES) do
        local t = types[role]
        if t then
            local src = A.animals[spec.base[role]]
            if not src then error("no vanilla animal " .. tostring(spec.base[role])) end
            local d = copy(src)
            for k, v in pairs(spec.set or {}) do d[k] = v end
            for k, v in pairs(t) do
                if k ~= "id" and k ~= "model" then d[k] = v end
            end
            if t.model then
                d.bodyModel = t.model
                d.modelscript = t.model
            end
            d.textureSkinned = t.textureSkinned or sq(spec, d.textureSkinned)
            -- carcass models: the copy names the vanilla animal's headless and skeleton meshes, which would
            -- put a vanilla deer or pig on our animal at the head step (hook or ground); ours instead, or at
            -- worst our own body (the head stays on) - never a vanilla mesh
            local CM = HuntingAnimals.CARCASS or {}
            if t.model and CM.headless and CM.headless[t.model] then
                d.bodyModelHeadless = t.model .. "_Headless"
            elseif t.model and d.bodyModelHeadless then
                d.bodyModelHeadless = t.model
            end
            -- a body model on one of our rigs (its own animationsMesh): the vanilla anim set the rig's clips are
            -- named for, and no alerted stare where that set has no alerted state (the game clears isAlerted only
            -- in that state: the animal would stop wandering for good); its own skeleton models, whose
            -- animationsMesh is the rig's too (the vanilla ones would look in the vanilla clips)
            local rig = t.model and CM.rig and CM.rig[t.model]
            local R = rig and HuntingAnimals.RIGS and HuntingAnimals.RIGS[rig]
            if R then
                d.animset = R.animset
                if not R.alerted then d.canBeAlerted = false end
            elseif rig and CM.skeleton and CM.skeleton[rig] then
                log(("%s: rig %s has no anim set (HA_Rigs.lua not loaded?): it keeps %s, whose clips it lacks"):format(
                    t.id, rig, tostring(d.animset)))
            end
            if rig and CM.skeleton and CM.skeleton[rig] then
                d.bodyModelSkel = rig .. "_Skeleton"
                d.bodyModelSkelNoHead = rig .. "_Skeleton_NoHead"
            end
            d.group = id
            d.stages = st
            d.wild = (t.wild ~= false)
            -- this type's own breed table, with its sounds
            local tb = copy(b)
            local snd = spec.sounds and spec.sounds[role]
            if not snd then
                local sb = src.breeds and src.breeds[baseBreed]
                snd = sb and sb.sounds
            end
            tb.sounds = snd
            d.breeds = { [breed] = tb }
            -- family links
            if role == "male" then
                d.mate = types.female and types.female.id
                d.babyType = types.baby and types.baby.id
            elseif role == "female" then
                d.mate = types.male and types.male.id
                d.babyType = types.baby and types.baby.id
            end
            if role ~= "baby" and types.baby then
                d.minAge = st[types.baby.id].ageToGrow
            end
            A.animals[t.id] = d
            made[role] = t.id

            -- butchering parts, avatar
            local P = AnimalPartsDefinitions.animals
            local srcParts = P[spec.base[role] .. baseBreed]
            if srcParts then
                local p = copy(srcParts)
                for k, v in pairs((spec.parts and spec.parts[role]) or {}) do p[k] = v end
                P[t.id .. breed] = p
            end
            if AnimalAvatarDefinition[spec.base[role]] then
                AnimalAvatarDefinition[t.id] = copy(AnimalAvatarDefinition[spec.base[role]])
            end
            -- the butcher hook (ISButcherHookUI.isCorpseValid: the avatar's hook flag and a size of 0.4 up;
            -- ButcheringUtil.createAnimalForHook: the forced size and the place on the hook)
            local hk = spec.hook
            local like = hk and hk.like and AnimalAvatarDefinition[hk.like]
            if like then
                local av = AnimalAvatarDefinition[t.id]
                if not av then
                    av = copy(like)
                    AnimalAvatarDefinition[t.id] = av
                end
                for _, k in ipairs(HOOK_FIELDS) do av[k] = like[k] end
                if hk.size then av.animalPositionSize = hk.size end
            end
        end
    end

    -- tracks and the migration group (wild herds); test types have none
    if not spec.noMigration then
        local wg = spec.wildGroup or baseGroup
        local TL = AnimalTracksDefinitions.animallist
        local tg = spec.tracks
        if tg == nil then tg = wg end
        if tg and TL[tg] and not TL[id] then TL[id] = deepcopy(TL[tg]) end
        local M = MigrationGroupDefinitions
        local mg = copy(M[wg] or {})
        mg.male, mg.female, mg.baby = made.male, made.female, made.baby
        mg.possibleBreed = breed
        for k, v in pairs(spec.migration or {}) do mg[k] = v end
        M[id] = mg
        for zone, chance in pairs(spec.spawnIn or {}) do
            if M[zone] and M[zone].groups then
                M[zone].groups[id] = { animal = id, chance = chance }
            end
        end
    end

    HuntingAnimals.added[id] = made
    -- the Hunting skill's species table (XP, wariness, which calls it answers)
    if Hunting and Hunting.registerSpecies and spec.hunting then
        for _, role in ipairs(ROLES) do
            local h = spec.hunting[role]
            if h and made[role] then
                local r = copy(h)
                r.id = made[role]
                r.mod = "HuntingAnimals"
                r.group = id                       -- one journal page per species (Hunting's HuntingGoals.lua)
                r.role = role
                Hunting.registerSpecies(r)
            end
        end
    end
end

-- the species id of one of our animal types (nil for vanilla animals)
local typeIndex = nil
function HuntingAnimals.speciesOfType(typ)
    if not typeIndex then
        typeIndex = {}
        for id, made in pairs(HuntingAnimals.added) do
            for _, t in pairs(made) do typeIndex[t] = id end
        end
    end
    return typ and typeIndex[typ] or nil
end

-- true for the animal a butcher hook shows: a live IsoAnimal of the carcass's type in the cell's animal
-- list (ButcheringUtil.createAnimalForHook). Behaviour, spawns and prey searches must leave it alone: a
-- hooked hog that charged or fled broke the hook (Hunting.onHook in HuntingCore.lua is the same check).
function HuntingAnimals.onHook(a)
    local yes = false
    pcall(function() yes = a:isOnHook() or a:getHook() ~= nil end)
    return yes
end

function HuntingAnimals.species(spec)
    if HuntingStandaloneEnabled and not HuntingStandaloneEnabled[spec.id] then return false end
    local ok, err = pcall(add, spec)
    typeIndex = nil
    if ok then
        log("added " .. tostring(spec.id))
    else
        HuntingAnimals.failed[spec.id or "?"] = tostring(err)
        log("FAILED to add " .. tostring(spec.id) .. ": " .. tostring(err))
    end
    return ok
end
