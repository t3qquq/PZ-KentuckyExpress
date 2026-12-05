-- [KentuckyExpress] Shared admin context menu.
-- World right-click -> one "[KentuckyExpress] admin" submenu that every
-- KentuckyExpress mod adds its admin/test entries to.
--   KentuckyExpress.isAdmin(player)            : SP = always, MP = access level admin
--   KentuckyExpress.adminMenu(context)         : returns the shared root submenu
--   KentuckyExpress.adminSubMenu(context, ...) : returns a nested submenu under the
--                                                root, one level per translation key
--                                                (e.g. "IGUI_KentuckyExpress_Wildlife",
--                                                "IGUI_KentuckyExpress_Bear")
--   KentuckyExpress.clickedCoordinates(playerNum, player, worldobjects)
--                                              : clicked tile x, y, z (nil if unknown)
-- Kept get-or-create (by option name) so several mods can call it for the same
-- context without depending on each other or on load order.

if isServer() then return end

KentuckyExpress = KentuckyExpress or {}

function KentuckyExpress.isAdmin(player)
    if not isClient() then return true end
    if not player then return false end
    return string.lower(tostring(player:getAccessLevel() or "")) == "admin"
end

-- Returns the submenu attached to the option named `label` in `menu`,
-- creating the option and the submenu on first use.
local function getOrCreateSub(context, menu, label)
    local option = menu:getOptionFromName(label)
    if option and option.subOption then
        local existing = menu:getSubMenu(option.subOption)
        if existing then return existing end
    end
    option = option or menu:addOption(label)
    local sub = ISContextMenu:getNew(context)
    menu:addSubMenu(option, sub)
    return sub
end

function KentuckyExpress.adminMenu(context)
    return getOrCreateSub(context, context, getText("IGUI_KentuckyExpress_AdminMenu"))
end

-- Fixed display order of child submenus, by parent key. Each mod fills the
-- menu from its own OnFillWorldObjectContextMenu handler, so without this the
-- order would follow Lua file load order.
KentuckyExpress.AdminMenuOrder = KentuckyExpress.AdminMenuOrder or {
    IGUI_KentuckyExpress_Wildlife = {
        "IGUI_KentuckyExpress_Bear",
        "IGUI_KentuckyExpress_Wolf",
        "IGUI_KentuckyExpress_Infected",
        "IGUI_KentuckyExpress_Moose",
        "IGUI_KentuckyExpress_Boar",
    },
}

-- Reorders `menu.options` so listed labels come first in the given order.
-- Unlisted options keep their relative order after them. option.id must stay
-- equal to the array index (ISContextMenu relies on it).
local function applyOrder(menu, parentKey)
    local order = KentuckyExpress.AdminMenuOrder[parentKey]
    if not order or not menu.options then return end
    local rank = {}
    for i = 1, #order do rank[getText(order[i])] = i end
    local listed, rest = {}, {}
    for _, option in ipairs(menu.options) do
        if rank[option.name] then listed[#listed + 1] = option else rest[#rest + 1] = option end
    end
    table.sort(listed, function(a, b) return rank[a.name] < rank[b.name] end)
    local n = 0
    for i = 1, #listed do n = n + 1; menu.options[n] = listed[i]; listed[i].id = n end
    for i = 1, #rest do n = n + 1; menu.options[n] = rest[i]; rest[i].id = n end
end

function KentuckyExpress.adminSubMenu(context, ...)
    local menu = KentuckyExpress.adminMenu(context)
    local keys = { ... }
    for i = 1, #keys do
        local label = getText(keys[i])
        local isNew = menu:getOptionFromName(label) == nil
        local child = getOrCreateSub(context, menu, label)
        if isNew and i > 1 then applyOrder(menu, keys[i - 1]) end
        menu = child
    end
    return menu
end

-- Clicked tile, captured while the context menu is being built. Reading the
-- cursor in an option callback would return the later menu-selection position.
function KentuckyExpress.clickedCoordinates(playerNum, player, worldobjects)
    local z = math.floor(player:getZ())
    if screenToIsoX and screenToIsoY then
        local x = screenToIsoX(playerNum, getMouseX(), getMouseY(), z)
        local y = screenToIsoY(playerNum, getMouseX(), getMouseY(), z)
        if x and y then return math.floor(x), math.floor(y), z end
    end
    -- Fallback for setups without screen-to-world helpers: first clicked object.
    if worldobjects then
        for i = 1, #worldobjects do
            local object = worldobjects[i]
            local square = object and object.getSquare and object:getSquare()
            if square then return square:getX(), square:getY(), square:getZ() end
        end
    end
    return nil
end
