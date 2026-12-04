require "BearMod_ClientPerf"
require "BearMod_Config"
require "KentuckyExpress_AdminMenu"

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

local function addTestMenu(playerIndex, context, worldobjects, test)
    if test or not BearMod or not BearMod.isEnabled() then return end
    if not BearMod.isTestSpawnEnabled() then return end
    local player = getSpecificPlayer(playerIndex)
    if not player or not KentuckyExpress.isAdmin(player) then return end
    local x, y, z = clickedCoordinates(playerIndex, player, worldobjects)
    if not x then return end
    -- [KentuckyExpress] Admin -> Wildlife -> Bear.
    local menu = KentuckyExpress.adminSubMenu(context,
        "IGUI_KentuckyExpress_Wildlife", "IGUI_KentuckyExpress_Bear")
    menu:addOption(getText("IGUI_BearMod_AdminSpawnNormal"),
        player, spawnTestBear, x, y, z)
    menu:addOption(getText("IGUI_BearMod_AdminSpawnHungry"),
        player, spawnHungryBear, x, y, z)
end

Events.OnFillWorldObjectContextMenu.Add(BearMod.ClientPerf.wrap("BearMod_TestMenu.OnFillWorldObjectContextMenu.addTestMenu", addTestMenu))
