-- [KentuckyExpress] Admin -> Wildlife -> Infected animals.
-- One entry per infected animal type; spawns one on the clicked tile through
-- the server ("UndeadWildlife", "AdminSpawn") in UndeadWildlife_Population.lua.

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

local function addMenu(playerNum, context, worldobjects, test)
    if test then return end
    local player = getSpecificPlayer(playerNum)
    if not player or not KentuckyExpress.isAdmin(player) then return end
    local x, y, z = KentuckyExpress.clickedCoordinates(playerNum, player, worldobjects)
    if not x then return end
    local menu = KentuckyExpress.adminSubMenu(context,
        "IGUI_KentuckyExpress_Wildlife", "IGUI_KentuckyExpress_Infected")
    for i = 1, #INFECTED_TYPES do
        local animalType = INFECTED_TYPES[i]
        if AnimalDefinitions and AnimalDefinitions.animals[animalType] then
            menu:addOption(getText("IGUI_AnimalType_" .. animalType), player,
                requestSpawn, animalType, x, y, z)
        end
    end
end

Events.OnFillWorldObjectContextMenu.Add(addMenu)
