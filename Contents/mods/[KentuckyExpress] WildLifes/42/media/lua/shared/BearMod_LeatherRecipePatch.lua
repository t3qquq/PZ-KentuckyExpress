local function removeRecipeLines(ioLines, collection)
    for i = ioLines:size() - 1, 0, -1 do
        local line = ioLines:get(i)
        if collection:contains(line) then
            ioLines:remove(i)
        end
    end
end

local function rebuildRecipe(recipeName, script)
    local scriptManager = getScriptManager()
    local recipe = scriptManager and scriptManager:getCraftRecipe(recipeName)
    if not recipe then
        print("BMLEATHER patch_failed recipe=" .. tostring(recipeName) .. " reason=missing_recipe")
        return false
    end

    local inputs = recipe:getInputs()
    local outputs = recipe:getOutputs()
    local ioLines = recipe:getIoLines()

    local oldInputLines = {}
    local oldOutputLines = {}
    for i = 0, inputs:size() - 1 do
        oldInputLines[#oldInputLines + 1] = inputs:get(i)
    end
    for i = 0, outputs:size() - 1 do
        oldOutputLines[#oldOutputLines + 1] = outputs:get(i)
    end

    removeRecipeLines(ioLines, inputs)
    removeRecipeLines(ioLines, outputs)
    inputs:clear()
    outputs:clear()

    local ok, err = pcall(function()
        recipe:Load(recipeName, script)
        recipe:OnPostWorldDictionaryInit()
    end)
    if ok and inputs:size() > 0 and outputs:size() > 0 then
        return true
    end

    removeRecipeLines(ioLines, inputs)
    removeRecipeLines(ioLines, outputs)
    inputs:clear()
    outputs:clear()
    for _, line in ipairs(oldInputLines) do
        ioLines:add(line)
        inputs:add(line)
    end
    for _, line in ipairs(oldOutputLines) do
        ioLines:add(line)
        outputs:add(line)
    end
    recipe:OnPostWorldDictionaryInit()

    if not ok then
        print("BMLEATHER patch_failed recipe=" .. tostring(recipeName)
            .. " reason=" .. tostring(err))
    else
        print("BMLEATHER patch_failed recipe=" .. tostring(recipeName)
            .. " reason=empty_recipe_lines")
    end

    return false
end

local function patchBearLeatherRecipes()
    rebuildRecipe("RemoveFlesh", [[
    {
        inputs
        {
            item 1 tags[base:leatherfulllarge;base:leatherfullmedium;base:leatherfullsmall] mappers[BearModRemoveFleshMapper],
            item 1 tags[base:fleshingtool] mode:keep flags[MayDegradeLight],
        }
        outputs
        {
            item 1 mapper:BearModRemoveFleshMapper,
        }
        itemMapper BearModRemoveFleshMapper
        {
            Base.CowLeather_Angus_Fur = Base.CowLeather_Angus_Full,
            Base.CowLeather_Holstein_Fur = Base.CowLeather_Holstein_Full,
            Base.CowLeather_Simmental_Fur = Base.CowLeather_Simmental_Full,
            Base.CalfLeather_Angus_Fur = Base.CalfLeather_Angus_Full,
            Base.CalfLeather_Holstein_Fur = Base.CalfLeather_Holstein_Full,
            Base.CalfLeather_Simmental_Fur = Base.CalfLeather_Simmental_Full,
            Base.SheepLeather_Fur = Base.SheepLeather_Full,
            Base.LambLeather_Fur = Base.LambLeather_Full,
            Base.PigLeather_Landrace_Fur = Base.PigLeather_Landrace_Full,
            Base.PigLeather_Black_Fur = Base.PigLeather_Black_Full,
            Base.PigletLeather_Landrace_Fur = Base.PigletLeather_Landrace_Full,
            Base.PigletLeather_Black_Fur = Base.PigletLeather_Black_Full,
            Base.DeerLeather_Fur = Base.DeerLeather_Full,
            Base.FawnLeather_Fur = Base.FawnLeather_Full,
            Base.RabbitLeather_Fur = Base.RabbitLeather_Full,
            Base.RaccoonLeather_Grey_Fur = Base.RaccoonLeather_Grey_Full,
            BearMod.BearHide_Fur_Full = BearMod.BearHide_Full,
            BearMod.BearHide_Fur_Small = BearMod.BearHide_Small,
        }
    }
    ]])

    rebuildRecipe("RemoveFur", [[
    {
        inputs
        {
            item 1 tags[base:leatherfurlarge;base:leatherfurmedium;base:leatherfursmall] mappers[BearModRemoveFurMapper],
            item 1 tags[base:fleshingtool] mode:keep flags[MayDegradeLight],
        }
        outputs
        {
            item 1 mapper:BearModRemoveFurMapper,
        }
        itemMapper BearModRemoveFurMapper
        {
            Base.Leather_Crude_Large = Base.CowLeather_Angus_Fur,
            Base.Leather_Crude_Large = Base.CowLeather_Holstein_Fur,
            Base.Leather_Crude_Large = Base.CowLeather_Simmental_Fur,
            Base.Leather_Crude_Medium = Base.CalfLeather_Angus_Fur,
            Base.Leather_Crude_Medium = Base.CalfLeather_Holstein_Fur,
            Base.Leather_Crude_Medium = Base.CalfLeather_Simmental_Fur,
            Base.Leather_Crude_Medium = Base.SheepLeather_Fur,
            Base.Leather_Crude_Medium = Base.PigLeather_Landrace_Fur,
            Base.Leather_Crude_Medium = Base.PigLeather_Black_Fur,
            Base.Leather_Crude_Medium = Base.DeerLeather_Fur,
            Base.Leather_Crude_Small = Base.LambLeather_Fur,
            Base.Leather_Crude_Small = Base.PigletLeather_Landrace_Fur,
            Base.Leather_Crude_Small = Base.PigletLeather_Black_Fur,
            Base.Leather_Crude_Small = Base.FawnLeather_Fur,
            Base.Leather_Crude_Small = Base.RabbitLeather_Fur,
            Base.Leather_Crude_Small = Base.RaccoonLeather_Grey_Fur,
            Base.Leather_Crude_Large = BearMod.BearHide_Fur_Full,
            Base.Leather_Crude_Small = BearMod.BearHide_Fur_Small,
        }
    }
    ]])
end

Events.OnGameStart.Add(patchBearLeatherRecipes)
