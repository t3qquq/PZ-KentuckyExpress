require "ISUI/Animal/ISAnimalContextMenu"

BearMod = BearMod or {}

local function isBear(animal)
    if not animal or not animal.getAnimalType then return false end
    local animalType = animal:getAnimalType()
    return animalType == "bearmale"
        or animalType == "bearfemale"
        or animalType == "bearcub"
end

-- Bears use BearMod's weapon-combat health system. The vanilla husbandry
-- action bypasses that system and is also offered unconditionally to every
-- non-wild IsoAnimal, including corpses, so remove it only from bear submenus.
if AnimalContextMenu and AnimalContextMenu.doMenu
        and not AnimalContextMenu._BearModOriginalDoMenu then
    AnimalContextMenu._BearModOriginalDoMenu = AnimalContextMenu.doMenu

    AnimalContextMenu.doMenu = function(player, context, animal, test)
        AnimalContextMenu._BearModOriginalDoMenu(player, context, animal, test)
        if test or not isBear(animal) or not context or not context.options then return end

        local killText = getText("ContextMenu_KillAnimal")
        for _, option in ipairs(context.options) do
            if option.subOption then
                local subMenu = context:getSubMenu(option.subOption)
                if subMenu and subMenu.removeOptionByName then
                    subMenu:removeOptionByName(killText)
                end
            end
        end
    end
end
