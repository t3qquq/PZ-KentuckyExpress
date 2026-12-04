require "BearMod_ClientPerf"
require "BearMod_Config"

local function spawnTestBear(player, x, y, z)
    if not player or not x or not y or not z then return end
    if BearMod.isDebug("SPAWN") then
        print(string.format("BMSPAWN client_send x=%d y=%d z=%d hungry=false", x, y, z))
    end
    sendClientCommand("BearMod", "spawnTest", {
        x = x,
        y = y,
        z = z,
    })
end

local function spawnHungryBear(player, x, y, z)
    if not player or not x or not y or not z then return end
    if BearMod.isDebug("SPAWN") then
        print(string.format("BMSPAWN client_send x=%d y=%d z=%d hungry=true", x, y, z))
    end
    sendClientCommand("BearMod", "spawnTest", {
        x = x,
        y = y,
        z = z,
        hungry = true,
    })
end

local function spawnGunRetreatBear(player, x, y, z)
    if not player or not x or not y or not z then return end
    if BearMod.isDebug("SPAWN") then
        print(string.format(
            "BMSPAWN client_send x=%d y=%d z=%d gunRetreatTest=true",
            x, y, z))
    end
    sendClientCommand("BearMod", "spawnTest", {
        x = x,
        y = y,
        z = z,
        gunRetreatTest = true,
    })
end

local function spawnRevengeBear(player, x, y, z)
    if not player or not x or not y or not z then return end
    if BearMod.isDebug("SPAWN") then
        print(string.format(
            "BMSPAWN client_send x=%d y=%d z=%d revengeTest=true",
            x, y, z))
    end
    sendClientCommand("BearMod", "spawnTest", {
        x = x,
        y = y,
        z = z,
        revengeTest = true,
    })
end

local function clickedCoordinates(playerIndex, player, worldobjects)
    local z = math.floor(player:getZ())
    -- Capture the cursor while the context menu is being built. Reading it in
    -- the option callback would return the later menu-selection position.
    if screenToIsoX and screenToIsoY then
        local x = screenToIsoX(playerIndex, getMouseX(), getMouseY(), z)
        local y = screenToIsoY(playerIndex, getMouseX(), getMouseY(), z)
        if x and y then return math.floor(x), math.floor(y), z end
    end
    -- Safe fallback for UI/controller configurations without screen-to-world
    -- helpers: use the first actual object on the clicked tile.
    if worldobjects then
        for i = 1, #worldobjects do
            local object = worldobjects[i]
            local square = object and object.getSquare and object:getSquare()
            if square then return square:getX(), square:getY(), square:getZ() end
        end
    end
    return nil
end

local function isMultiplayerAdmin(player)
    if not isClient() then return true end
    if not player or not player.getAccessLevel then return false end
    local ok, accessLevel = pcall(function()
        return player:getAccessLevel()
    end)
    return ok and string.lower(tostring(accessLevel or "")) == "admin"
end

local function addTestMenu(playerIndex, context, worldobjects, test)
    if test or not BearMod or not BearMod.isEnabled() then return end
    if not BearMod.isTestSpawnEnabled() then return end
    local player = getSpecificPlayer(playerIndex)
    if not player or not isMultiplayerAdmin(player) then return end
    local x, y, z = clickedCoordinates(playerIndex, player, worldobjects)
    if not x then return end
    context:addOption(getText("IGUI_BearMod_AdminSpawnNormal"),
        player, spawnTestBear, x, y, z)
    context:addOption(getText("IGUI_BearMod_AdminSpawnHungry"),
        player, spawnHungryBear, x, y, z)
    context:addOption(getText("IGUI_BearMod_AdminSpawnGunRetreat"), player,
        spawnGunRetreatBear, x, y, z)
    context:addOption(getText("IGUI_BearMod_AdminSpawnRevenge"), player,
        spawnRevengeBear, x, y, z)
end

Events.OnFillWorldObjectContextMenu.Add(BearMod.ClientPerf.wrap("BearMod_TestMenu.OnFillWorldObjectContextMenu.addTestMenu", addTestMenu))
