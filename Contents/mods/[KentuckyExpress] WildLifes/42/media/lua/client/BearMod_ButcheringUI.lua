require "BearMod_ButcheringSupport"
require "BearMod_Config"
require "ISUI/Animal/ISButcherHookUI"
require "ISUI/Animal/ISAnimalContextMenu"
require "ISUI/ISWorldObjectContextMenu"
require "ISUI/ISInventoryPaneContextMenu"
require "TimedActions/ISGrabCorpseAction"
require "TimedActions/ISGrabCorpseItem"
require "TimedActions/ISUnequipAction"

local DEBUG_BUTCHERING = BearMod.isDebug("BUTCHERING")
local systemPrint = print
local function print(...)
    if DEBUG_BUTCHERING then systemPrint(...) end
end

print("BMBUTCH ui_loaded")

-- Bear37's rendered bounds are much larger than the vanilla animal corpse
-- bounds.  PathFindBehavior2:pathToGrabCorpse() may therefore select an
-- approach point that is visually far away or fail its final reach check.
-- Resolve the current corpse square at click time and use the ordinary
-- adjacent-square walker, while avoiding a pointless step when already close.
local function walkAdjacentToBearBody(character, body)
    local square = body and body:getSquare()
    local current = character and character:getCurrentSquare()
    if not square or not current then return false end

    if current:getZ() == square:getZ()
        and math.abs(current:getX() - square:getX()) <= 1
        and math.abs(current:getY() - square:getY()) <= 1
        and current:canReachTo(square) then
        return true
    end
    return luautils.walkAdj(character, square)
end

local function queueEmptyHands(character)
    local primary = character:getPrimaryHandItem()
    local secondary = character:getSecondaryHandItem()
    if primary then
        ISTimedActionQueue.add(ISUnequipAction:new(character, primary, 50))
    end
    if secondary and secondary ~= primary then
        ISTimedActionQueue.add(ISUnequipAction:new(character, secondary, 50))
    end
end

if not BearModButchering.originalWorldGrabCorpse then
    BearModButchering.originalWorldGrabCorpse = ISWorldObjectContextMenu.onGrabCorpseItem
    ISWorldObjectContextMenu.onGrabCorpseItem = function(worldobjects, body, player)
        local isBear = BearModButchering.isBearCorpse(body)
        if not isBear then
            return BearModButchering.originalWorldGrabCorpse(worldobjects, body, player)
        end

        local character = getSpecificPlayer(player)
        if not character or not walkAdjacentToBearBody(character, body) then return end
        if character:isSitOnGround() then character:setVariable("forceGetUp", true) end
        queueEmptyHands(character)
        ISTimedActionQueue.add(ISGrabCorpseAction:new(character, body))
        print("BMBUTCH bear_pickup_queued source=world")
    end
end

if not BearModButchering.originalInventoryGrabCorpse then
    BearModButchering.originalInventoryGrabCorpse = ISInventoryPaneContextMenu.grabCorpseItem
    ISInventoryPaneContextMenu.grabCorpseItem = function(character, item)
        local isBear = BearModButchering.isBearCorpse(item)
        if not isBear then
            return BearModButchering.originalInventoryGrabCorpse(character, item)
        end

        local worldItem = item and item:getWorldItem()
        if worldItem and worldItem:getSquare()
            and not walkAdjacentToBearBody(character, worldItem) then
            return
        end
        queueEmptyHands(character)
        ISTimedActionQueue.add(ISGrabCorpseItem:new(character, item))
        print("BMBUTCH bear_pickup_queued source=world_item")
    end
end

if not BearModButchering.originalGetBonesMenuAction then
    BearModButchering.originalGetBonesMenuAction = AnimalContextMenu.onGetAnimalBones
    AnimalContextMenu.onGetAnimalBones = function(body, character, knife)
        local isBear = BearModButchering.isBearCorpse(body)
        if not isBear then
            return BearModButchering.originalGetBonesMenuAction(body, character, knife)
        end
        if walkAdjacentToBearBody(character, body) then
            ISTimedActionQueue.add(ISGetAnimalBones:new(character, body))
            print("BMBUTCH bear_bones_queued source=world")
        end
    end
end

-- The hook validates inventory items before converting them back into an
-- IsoDeadBody. Normalize old bear-corpse items at that exact boundary.
if not BearModButchering.originalIsCorpseValid then
    BearModButchering.originalIsCorpseValid = ISButcherHookUI.isCorpseValid
    function ISButcherHookUI:isCorpseValid(corpse)
        BearModButchering.normalizeCorpse(corpse)
        return BearModButchering.originalIsCorpseValid(self, corpse)
    end
end

-- Vanilla already supports field butchering and inventory "drop then
-- butcher". Its menu hides both whenever hasAnimalParts() is false, so repair
-- legacy bear data immediately before those unmodified menu builders run.
if not BearModButchering.originalBodyMenu then
    BearModButchering.originalBodyMenu = AnimalContextMenu.doAnimalBodyMenu
    AnimalContextMenu.doAnimalBodyMenu = function(context, player, animalbody)
        BearModButchering.normalizeCorpse(animalbody)
        return BearModButchering.originalBodyMenu(context, player, animalbody)
    end
end

if not BearModButchering.originalBodyMenuFromInv then
    BearModButchering.originalBodyMenuFromInv = AnimalContextMenu.doAnimalBodyMenuFromInv
    AnimalContextMenu.doAnimalBodyMenuFromInv = function(context, playerObj, animalbody)
        BearModButchering.normalizeCorpse(animalbody)
        return BearModButchering.originalBodyMenuFromInv(context, playerObj, animalbody)
    end
end
