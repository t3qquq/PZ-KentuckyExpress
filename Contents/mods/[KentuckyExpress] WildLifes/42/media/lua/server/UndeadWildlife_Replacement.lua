require "UndeadWildlife_Core"

local function getOption(name, default)
    -- [KentuckyExpress] Fixed values from UndeadWildlife_Core take priority.
    if UndeadWildlife and UndeadWildlife.FIXED
            and string.sub(name, 1, 15) == "UndeadWildlife." then
        local fixed = UndeadWildlife.FIXED[string.sub(name, 16)]
        if fixed ~= nil then return fixed end
    end
    local option = getSandboxOptions():getOptionByName(name)
    if option then
        local value = option:getValue()
        if value ~= nil then
            return value
        end
    end
    return default
end

local function pickBreed(animalTypeKey)
    local def = AnimalDefinitions and AnimalDefinitions.animals[animalTypeKey]
    if not (def and def.breeds) then
        return nil
    end
    local breedKeys = {}
    for breedKey in pairs(def.breeds) do
        table.insert(breedKeys, breedKey)
    end
    if #breedKeys == 0 then
        return nil
    end
    return breedKeys[ZombRand(#breedKeys) + 1]
end

local function pickReplacementBreed(original, animalTypeKey)
    local originalBreed = original:getBreed()
    local breedName = originalBreed and originalBreed:getName()
    local def = AnimalDefinitions and AnimalDefinitions.animals[animalTypeKey]
    if breedName and def and def.breeds and def.breeds[breedName] then
        return breedName
    end
    return pickBreed(animalTypeKey)
end

local function sweepWildlife()
    if isClient() then
        return
    end
    if not getOption("UndeadWildlife.Enabled", true) then
        return
    end
    if not getOption("UndeadWildlife.ReplaceExistingAnimals", false) then
        return
    end

    local cell = getCell()
    if not cell then
        return
    end

    local objects = cell:getObjectListForLua()
    local toReplace = {}
    for i = 0, objects:size() - 1 do
        local obj = objects:get(i)
        if instanceof(obj, "IsoAnimal") and not obj:isDead() then
            local animalType = UndeadWildlife.pickUndeadType(obj:getAnimalType())
            if animalType then
                table.insert(toReplace, { obj = obj, animalType = animalType })
            end
        end
    end

    for _, entry in ipairs(toReplace) do
        local ok, err = pcall(function()
            local x, y, z = entry.obj:getX(), entry.obj:getY(), entry.obj:getZ()
            local replacement = IsoAnimal.new(cell, x, y, z, entry.animalType, pickReplacementBreed(entry.obj, entry.animalType))
            if not replacement then
                error("IsoAnimal.new returned nil for " .. tostring(entry.animalType))
            end
            replacement:getData():setSizeForced(entry.obj:getData():getSize())
            replacement:setWild(false)
            entry.obj:removeFromWorld()
            entry.obj:removeFromSquare()
            replacement:addToWorld()
        end)
        if not ok then
            print("[UndeadWildlife] ERROR replacing living animal: " .. tostring(err))
        end
    end
end

Events.EveryTenMinutes.Add(sweepWildlife)
