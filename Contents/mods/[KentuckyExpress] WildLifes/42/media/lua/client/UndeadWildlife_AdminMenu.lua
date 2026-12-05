-- [KentuckyExpress] Admin -> Wildlife -> Infected animals.
--   Types   -> one entry per infected animal type; spawns one on the clicked
--              tile through the server ("UndeadWildlife", "AdminSpawn").
--   Remove nearby / Remove all loaded -> ("UndeadWildlife", "AdminRemove").
-- Both commands are handled in UndeadWildlife_Population.lua.

require "KentuckyExpress_AdminMenu"

-- Same order as UndeadWildlife_Definitions.lua. Skeletal (undead*) variants
-- are left out on purpose: they only appear as corpses.
local INFECTED_TYPES = {
    "infectedraccoon", "infectedcockerel", "infectedchicken", "infectedturkey",
    "infectedrabbit", "infectedpiglet", "infectedfarmpig", "infecteddeerdoe",
    "infecteddeerstag", "infectedcow", "infectedcowcalf", "infectedbull",
    "infectedewe", "infectedram", "infectedlamb", "infectedrat",
}

local function requestSpawn(player, animalType, x, y, z)
    print(string.format("[KentuckyExpress] infected admin spawn request type=%s x=%d y=%d z=%d",
        animalType, x, y, z))
    sendClientCommand(player, "UndeadWildlife", "AdminSpawn",
        { type = animalType, x = x, y = y, z = z })
end

-- radius=nil removes every loaded infected animal. Same 100-tile radius as
-- the bear and wolf menus.
local function requestRemove(player, x, y, z, radius)
    print(string.format("[KentuckyExpress] infected admin remove request x=%d y=%d z=%d radius=%s",
        x, y, z, tostring(radius)))
    sendClientCommand(player, "UndeadWildlife", "AdminRemove",
        { x = x, y = y, z = z, radius = radius })
end

local function addMenu(playerNum, context, worldobjects, test)
    if test then return end
    local player = getSpecificPlayer(playerNum)
    if not player or not KentuckyExpress.isAdmin(player) then return end
    local x, y, z = KentuckyExpress.clickedCoordinates(playerNum, player, worldobjects)
    if not x then return end
    -- Types submenu first so it stays above the two remove entries.
    local typesMenu = KentuckyExpress.adminSubMenu(context,
        "IGUI_KentuckyExpress_Wildlife", "IGUI_KentuckyExpress_Infected",
        "IGUI_KentuckyExpress_InfectedTypes")
    for i = 1, #INFECTED_TYPES do
        local animalType = INFECTED_TYPES[i]
        if AnimalDefinitions and AnimalDefinitions.animals[animalType] then
            typesMenu:addOption(getText("IGUI_AnimalType_" .. animalType), player,
                requestSpawn, animalType, x, y, z)
        end
    end
    local menu = KentuckyExpress.adminSubMenu(context,
        "IGUI_KentuckyExpress_Wildlife", "IGUI_KentuckyExpress_Infected")
    menu:addOption(getText("IGUI_UndeadWildlife_AdminRemoveNearby"), player,
        requestRemove, x, y, z, 100)
    menu:addOption(getText("IGUI_UndeadWildlife_AdminRemoveAllLoaded"), player,
        requestRemove, x, y, z, nil)
end

Events.OnFillWorldObjectContextMenu.Add(addMenu)
