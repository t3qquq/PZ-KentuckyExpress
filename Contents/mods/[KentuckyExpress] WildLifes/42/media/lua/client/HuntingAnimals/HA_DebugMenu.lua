--[[
    Debug mode: right-click the ground, "Hunting Animals (debug)", to spawn any of the mod's animals on
    that square (as the game's own debug menu does, DebugContextMenu.AddAnimal; in multiplayer through
    the game's "animal add" command). The test rungs come first:
      A  hatest_bigbuck  a new type on the vanilla stag model with a new texture
      B  hatest_rtbuck   the vanilla stag mesh through the mod's exporter
      C  moosebull       the first reshaped mesh
    Also "Report species": what loaded and what failed, in the log and over the player's head.
    "Report region, state and zones here": the state (or sandbox region) under the player, the zones on
    that square, whether the ground is blocked, the species that fit there, the area's spawn timer, and
    the nearest of the mod's animals with what HA_Behaviour.lua is doing with it.
    "Spawn a region group now": one group by the spawn rules, 28 to 45 squares away, past the area timer.
]]

require "HuntingAnimals/HA_Core"

local TESTS = {
    { "hatest_bigbuck", "hatesta", "Test A: new type, vanilla stag model" },
    { "hatest_rtbuck", "hatestb", "Test B: stag mesh through the exporter" },
    { "moosebull", "moose", "Test C: bull moose (new mesh)" },
}

local function breedOf(typ, breedName)
    local def = AnimalDefinitions.getDef(typ)
    if not def then return nil end
    return def:getBreedByName(breedName)
end

local function spawn(playerObj, typ, breedName, square)
    local breed = breedOf(typ, breedName)
    if not breed then
        HuntingAnimals.log("no animal definition for " .. tostring(typ) .. " / " .. tostring(breedName))
        playerObj:Say("No definition for " .. tostring(typ))
        return
    end
    if isClient() then
        sendClientCommandV(playerObj, "animal", "add", "type", typ, "breed", breedName,
            "x", square:getX(), "y", square:getY(), "z", square:getZ(), "skeleton", false)
    else
        if not HuntingAnimals.typeHasModel(typ) then
            playerObj:Say("No body model for " .. tostring(typ) .. ": not spawned (see console.txt)")
            return
        end
        local a = addAnimal(getCell(), square:getX(), square:getY(), square:getZ(), typ, breed, false)
        a:addToWorld()
        HuntingAnimals.log(("spawned %s at %d,%d size %.2f"):format(typ, square:getX(), square:getY(), a:getAnimalSize()))
    end
end

-- a Java field of an object, by name (debug mode only: the game allows reflection there)
local function field(o, name)
    if not (getNumClassFields and getClassField and getClassFieldVal) then return "?" end
    local ok, v = pcall(function()
        for i = 0, getNumClassFields(o) - 1 do
            local f = getClassField(o, i)
            local s = tostring(f)
            if s:sub(-(#name + 1)) == "." .. name then return getClassFieldVal(o, f) end
        end
        return "?"
    end)
    if not ok then return "?" end
    return v
end

-- what the game holds for one type: the body model name, whether that model script exists, and whether
-- the model was resolved (a nil model crashes the game when the animal is drawn)
local function modelLine(typ)
    local def = AnimalDefinitions.getDef(typ)
    if not def then return typ .. " NOT LOADED", false end
    local str = field(def, "bodyModelStr")
    local script = false
    pcall(function() script = getScriptManager():getModelScript(tostring(str)) ~= nil end)
    local model = field(def, "bodyModel")
    local good = model ~= nil and model ~= "?"
    return ("%s model=%s script=%s resolved=%s"):format(typ, tostring(str), script and "yes" or "NO",
        model == nil and "NO" or (model == "?" and "?" or "yes")), good
end

local function report(playerObj)
    local n, bad, noModel = 0, 0, 0
    for id, made in pairs(HuntingAnimals.added) do
        n = n + 1
        for _, role in ipairs({ "male", "female", "baby" }) do
            if made[role] then
                local line, good = modelLine(made[role])
                if not good then noModel = noModel + 1 end
                HuntingAnimals.log("species " .. id .. " " .. role .. ": " .. line)
            end
        end
    end
    for _, typ in ipairs({ "buck", "rat", "sow" }) do                 -- vanilla, for comparison
        HuntingAnimals.log("vanilla " .. select(1, modelLine(typ)))
    end
    for id, err in pairs(HuntingAnimals.failed) do
        bad = bad + 1
        HuntingAnimals.log("species FAILED " .. id .. ": " .. err)
    end
    playerObj:Say(("Hunting Animals: %d species, %d failed, %d types without a body model (see console.txt)")
        :format(n, bad, noModel))
end

-- the spawn rules' view of where the player stands, and a group on demand (HA_Spawns.lua). Single
-- player calls the server code directly; a multiplayer client asks the server (admins only).
local function showReply(playerObj, text)
    HuntingAnimals.log("debug reply:\n" .. text)
    if playerObj then playerObj:Say((string.gsub(text, "\n", " | "))) end
end

local function askServer(playerObj, command)
    if isClient() then
        sendClientCommand(playerObj, "HuntingAnimals", command, {})
        return
    end
    local Sp = HuntingAnimals.Spawns
    if not Sp or not Sp.debugCommand then playerObj:Say("Spawn rules not loaded"); return end
    local lines = Sp.debugCommand(playerObj, command)
    if lines then showReply(playerObj, table.concat(lines, "\n")) end
end

local function onWorldMenu(playerNum, context, worldobjects, test)
    if test or not (isDebugEnabled and isDebugEnabled()) then return end
    local playerObj = getSpecificPlayer(playerNum)
    local square = nil
    for _, o in ipairs(worldobjects) do
        if o.getSquare and o:getSquare() then square = o:getSquare(); break end
    end
    if not playerObj or not square then return end
    local opt = context:addOption("Hunting Animals (debug)")
    local sub = ISContextMenu:getNew(context)
    context:addSubMenu(opt, sub)
    for _, t in ipairs(TESTS) do
        sub:addOption(t[3], playerObj, spawn, t[1], t[2], square)
    end
    local ids = {}
    for id in pairs(HuntingAnimals.added) do ids[#ids + 1] = id end
    table.sort(ids)
    for _, id in ipairs(ids) do
        local made = HuntingAnimals.added[id]
        local def = made.male or made.female or made.baby
        local breed = AnimalDefinitions.getDef(def) and AnimalDefinitions.getDef(def):getBreeds():get(0):getName()
        if breed and id:sub(1, 6) ~= "hatest" then
            for _, role in ipairs({ "male", "female", "baby" }) do
                if made[role] then
                    sub:addOption(getText("IGUI_AnimalType_" .. made[role]), playerObj, spawn, made[role], breed, square)
                end
            end
        end
    end
    sub:addOption("Report species", playerObj, report)
    sub:addOption("Report region, state and zones here", playerObj, askServer, "report")
    sub:addOption("Spawn a region group now", playerObj, askServer, "groupNow")
end

Events.OnFillWorldObjectContextMenu.Add(onWorldMenu)
Events.OnServerCommand.Add(function(module, command, args)
    if module == "HuntingAnimals" and command == "debugReply" and args and args.text then
        showReply(getSpecificPlayer(0), args.text)
    end
end)
