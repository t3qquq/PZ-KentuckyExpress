-- [KentuckyExpress] Shared admin context menu.
-- World right-click -> one "Kentucky Express admin" submenu that every
-- KentuckyExpress mod adds its admin/test entries to.
--   KentuckyExpress.isAdmin(player)     : SP = always, MP = access level admin
--   KentuckyExpress.adminMenu(context)  : returns the shared submenu, creating
--                                         it on first use for this right-click
-- Kept get-or-create (by option name) so several mods can call it for the same
-- context without depending on each other or on load order.

if isServer() then return end

KentuckyExpress = KentuckyExpress or {}

function KentuckyExpress.isAdmin(player)
    if not isClient() then return true end
    if not player then return false end
    return string.lower(tostring(player:getAccessLevel() or "")) == "admin"
end

function KentuckyExpress.adminMenu(context)
    local label = getText("IGUI_KentuckyExpress_AdminMenu")
    local root = context:getOptionFromName(label)
    if root and root.subOption then
        local existing = context:getSubMenu(root.subOption)
        if existing then return existing end
    end
    root = root or context:addOption(label)
    local sub = ISContextMenu:getNew(context)
    context:addSubMenu(root, sub)
    return sub
end
