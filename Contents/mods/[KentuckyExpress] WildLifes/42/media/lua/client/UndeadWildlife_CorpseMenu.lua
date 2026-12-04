require "UndeadWildlife_Core"
require "ISUI/Animal/ISAnimalContextMenu"
require "ISUI/Animal/ISButcherHookUI"

local vanillaBodyMenuFromInventory = AnimalContextMenu.doAnimalBodyMenuFromInv
local vanillaBodyMenu = AnimalContextMenu.doAnimalBodyMenu
local vanillaCorpseValid = ISButcherHookUI.isCorpseValid

function AnimalContextMenu.doAnimalBodyMenuFromInv(context, playerObj, animalbody)
    if not UndeadWildlife.isNoButcherCorpse(animalbody) then
        return vanillaBodyMenuFromInventory(context, playerObj, animalbody)
    end
    if not playerObj:getInventory():contains(animalbody) then
        context:addOption(getText("ContextMenu_PickUpSkeleton"), playerObj, ISInventoryPaneContextMenu.grabCorpseItem, animalbody)
    end
end

function AnimalContextMenu.doAnimalBodyMenu(context, player, animalbody)
    if not UndeadWildlife.isNoButcherCorpse(animalbody) then
        return vanillaBodyMenu(context, player, animalbody)
    end
    local bodyOption = context:addOption(animalbody:getCustomName())
    bodyOption.iconTexture = getTexture(animalbody:getInvIcon())
    local subMenu = ISContextMenu:getNew(context)
    context:addSubMenu(bodyOption, subMenu)
    local grabOption = subMenu:addOption(getText("ContextMenu_PickUpSkeleton"), nil, ISWorldObjectContextMenu.onGrabCorpseItem, animalbody, player)
    ISWorldObjectContextMenu.initWorldItemHighlightOption(grabOption, animalbody)
end

function ISButcherHookUI:isCorpseValid(corpse)
    return not UndeadWildlife.isNoButcherCorpse(corpse) and vanillaCorpseValid(self, corpse)
end
