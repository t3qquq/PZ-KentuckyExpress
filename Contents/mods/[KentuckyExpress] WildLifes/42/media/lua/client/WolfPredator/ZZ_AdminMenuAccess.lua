-- Final access gate for destructive Wolf Predator world-context actions.
-- Pure Single Player has no authenticated access level, so these options stay
-- hidden there. Multiplayer visibility requires the exact server-issued
-- "admin" level; Debug mode and sandbox DebugLogs never grant access.

require "WolfPredator/ClientFX"
require "KentuckyExpress_AdminMenu"

WolfPredatorFX = WolfPredatorFX or {}

local previousWorldContextHandler = WolfPredatorFX.onFillWorldContextMenu
local previousClearNearby = WolfPredatorFX.requestClearWolves
local previousClearAllLoaded = WolfPredatorFX.requestClearAllLoadedWolves

if Events.OnFillWorldObjectContextMenu and previousWorldContextHandler then
    Events.OnFillWorldObjectContextMenu.Remove(previousWorldContextHandler)
end

function WolfPredatorFX.isPlayerAdmin(player)
    if not player then return false end
    if WolfPredatorFX.isPureSP and WolfPredatorFX.isPureSP() then return false end

    local access = nil
    pcall(function() access = player:getAccessLevel() end)
    return string.lower(tostring(access or "")) == "admin"
end

-- Preserve the old public name for compatibility while tightening its meaning.
WolfPredatorFX.isPlayerAdminOrMod = WolfPredatorFX.isPlayerAdmin

function WolfPredatorFX.requestClearWolves(worldobjects, player)
    if not WolfPredatorFX.isPlayerAdmin(player) then
        WolfPredatorFX.debugLog("admin clear nearby denied by client access gate")
        return
    end
    return previousClearNearby(worldobjects, player)
end

function WolfPredatorFX.requestClearAllLoadedWolves(worldobjects, player)
    if not WolfPredatorFX.isPlayerAdmin(player) then
        WolfPredatorFX.debugLog("admin clear all loaded denied by client access gate")
        return
    end
    return previousClearAllLoaded(worldobjects, player)
end

-- [KentuckyExpress] Admin test spawn at the clicked tile: one wolf or a pack.
function WolfPredatorFX.requestAdminSpawn(player, x, y, z, pack)
    if not WolfPredatorFX.isPlayerAdmin(player) then
        WolfPredatorFX.debugLog("admin spawn denied by client access gate")
        return
    end
    print(string.format("[KentuckyExpress] wolf admin spawn request x=%d y=%d z=%d pack=%s",
        x, y, z, tostring(pack)))
    sendClientCommand(player, "WolfPredator", "AdminSpawnAt",
        { x = x, y = y, z = z, pack = pack == true })
end

function WolfPredatorFX.onFillWorldContextMenu(playerNum, context, worldobjects)
    local player = getSpecificPlayer(playerNum)
    if not WolfPredatorFX.isPlayerAdmin(player) then return end

    -- [KentuckyExpress] Admin -> Wildlife -> Wolf.
    local menu = KentuckyExpress.adminSubMenu(context,
        "IGUI_KentuckyExpress_Wildlife", "IGUI_KentuckyExpress_Wolf")
    local x, y, z = KentuckyExpress.clickedCoordinates(playerNum, player, worldobjects)
    if x then
        menu:addOption(getText("IGUI_WolfPredator_AdminSpawnSingle"), player,
            WolfPredatorFX.requestAdminSpawn, x, y, z, false)
        menu:addOption(getText("IGUI_WolfPredator_AdminSpawnPack"), player,
            WolfPredatorFX.requestAdminSpawn, x, y, z, true)
    end
    menu:addOption(getText("IGUI_WolfPredator_AdminClearNearby"), worldobjects,
        WolfPredatorFX.requestClearWolves, player)
    menu:addOption(getText("IGUI_WolfPredator_AdminClearAllLoaded"), worldobjects,
        WolfPredatorFX.requestClearAllLoadedWolves, player)
end

if Events.OnFillWorldObjectContextMenu then
    Events.OnFillWorldObjectContextMenu.Add(WolfPredatorFX.onFillWorldContextMenu)
end
