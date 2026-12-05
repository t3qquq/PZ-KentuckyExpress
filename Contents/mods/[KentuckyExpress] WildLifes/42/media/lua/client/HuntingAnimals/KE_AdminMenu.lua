-- [KentuckyExpress] admin menu entries for the Hunting Animals species.
-- World right-click -> [KentuckyExpress] admin -> Wildlife -> Moose / Wild boar:
--   spawn a male / female / young on the clicked square, or remove that species near the admin.
-- Single player calls the spawn rules directly; a multiplayer client asks the server
-- (HA_Spawns.lua Spawns.adminCommand, admins only).

if isServer() then return end

require "KentuckyExpress_AdminMenu"
require "HuntingAnimals/HA_Core"

local CLEAR_RADIUS = 60

local function log(m) print("[KE_HuntingAdmin] " .. tostring(m)) end

local function ask(player, command, args)
    log(command .. " " .. tostring(args.species) .. " " .. tostring(args.role or args.radius))
    if isClient() then
        sendClientCommand(player, "HuntingAnimals", command, args)
        return
    end
    local Sp = HuntingAnimals and HuntingAnimals.Spawns
    if not Sp or not Sp.adminCommand then log("spawn rules not loaded"); return end
    Sp.adminCommand(player, command, args)
end

local MENUS = {
    { key = "IGUI_KentuckyExpress_Moose", species = "moose", roles = {
        { "male", "IGUI_KE_Hunting_SpawnMale" },
        { "female", "IGUI_KE_Hunting_SpawnFemale" },
        { "baby", "IGUI_KE_Hunting_SpawnBaby" },
    } },
    { key = "IGUI_KentuckyExpress_Boar", species = "feralhog", roles = {
        { "male", "IGUI_KE_Hunting_SpawnMale" },
        { "female", "IGUI_KE_Hunting_SpawnFemale" },
        { "baby", "IGUI_KE_Hunting_SpawnBaby" },
    } },
}

local function onFill(playerNum, context, worldobjects, test)
    if test then return end
    local player = getSpecificPlayer(playerNum)
    if not player or not KentuckyExpress or not KentuckyExpress.isAdmin(player) then return end
    local x, y = KentuckyExpress.clickedCoordinates(playerNum, player, worldobjects)
    if not x then return end
    for _, m in ipairs(MENUS) do
        local menu = KentuckyExpress.adminSubMenu(context, "IGUI_KentuckyExpress_Wildlife", m.key)
        for _, r in ipairs(m.roles) do
            menu:addOption(getText(r[2]), player, ask, "keSpawn", { species = m.species, role = r[1], x = x, y = y })
        end
        menu:addOption(getText("IGUI_KE_Hunting_ClearNearby"), player, ask, "keClear",
            { species = m.species, radius = CLEAR_RADIUS })
    end
end

Events.OnFillWorldObjectContextMenu.Add(onFill)
