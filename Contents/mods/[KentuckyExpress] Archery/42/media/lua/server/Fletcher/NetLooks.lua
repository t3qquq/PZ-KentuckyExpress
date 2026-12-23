--[[
    [KentuckyExpress] Archery - the worn "look" items in multiplayer (server). The why and the client half:
    client/Fletcher/NetLooks.lua.

      "quiverLook"  a client whose Back Quiver look isn't what it should be asks; the look is decided here from
                    what the player wears ON THE SERVER, and it is a real item: added to their inventory
                    (sendAddItemToContainer) and worn (setWornItem -> SyncClothing to everyone near). Nothing a
                    client sends is used but the ask itself.
      "looks"       a client's bow / arrow / light looks { b, a, l } (item types, "" for none): relayed with the
                    sender's online id to the players near them, who draw them.
]]

if not isServer() then return end

require "Fletcher/Core"
require "Fletcher/Quiver"

local F = Fletcher
local TAG = "[KE-Archery] "

local LOOK_BACK, LOOK_BAG = "Fletcher.BackQuiverLook", "Fletcher.BackQuiverLookBag"
local QUIVER_LOOKS = { [LOOK_BACK] = true, [LOOK_BAG] = true }

local lookLocation, packLocation

--- Wear the Back Quiver look the player's worn items call for (on the back, over a worn pack, or none).
--- Returns true if it changed.
function F.serverSyncBackQuiverLook(player)
    lookLocation = lookLocation or ItemBodyLocation.get(ResourceLocation.of("fletcher:backquiverlook"))
    packLocation = packLocation or ItemBodyLocation.get(ResourceLocation.of("base:back"))
    local want = nil
    if F.wornBackQuiver(player) then want = player:getWornItem(packLocation) and LOOK_BAG or LOOK_BACK end
    local cur = player:getWornItem(lookLocation)
    local curType = cur and cur:getFullType() or nil
    if curType == want then return false end
    local inv = player:getInventory()
    local items = inv:getItems()
    local removed = 0
    for i = items:size() - 1, 0, -1 do                    -- the old look, and any stray copy
        local it = items:get(i)
        if QUIVER_LOOKS[it:getFullType()] then
            if player:isEquippedClothing(it) then player:removeWornItem(it, false) end
            inv:Remove(it)
            sendRemoveItemFromContainer(inv, it)
            removed = removed + 1
        end
    end
    if want then
        local it = inv:AddItem(want)
        sendAddItemToContainer(inv, it)
        player:setWornItem(lookLocation, it)
    end
    print(TAG .. "back quiver look of " .. tostring(player:getUsername()) .. ": " .. tostring(curType) .. " -> " .. tostring(want)
        .. " (removed " .. removed .. ")")
    return true
end

local function lookType(v)
    if type(v) ~= "string" or #v > 80 or string.sub(v, 1, 9) ~= "Fletcher." then return "" end
    return v
end

local failed = {}
function F.onNetLooksCommand(module, command, player, args)
    if module ~= "Fletcher" or not player then return end
    if command == "quiverLook" then
        local ok, err = pcall(F.serverSyncBackQuiverLook, player)
        if not ok and not failed.quiver then
            failed.quiver = true
            print(TAG .. "back quiver look failed (logged once): " .. tostring(err))
        end
    elseif command == "looks" then
        local b, a, l = lookType(args and args.b), lookType(args and args.a), lookType(args and args.l)
        F.sendNear("looks", { id = player:getOnlineID(), b = b, a = a, l = l }, player:getX(), player:getY(), nil, nil, player)
    end
end

-- (guarded like server/Fletcher/Server.lua: the server's own `reloadlua` would add the handler again)
if not F.netLooksHooked then
    F.netLooksHooked = true
    Events.OnClientCommand.Add(function(...) F.onNetLooksCommand(...) end)
    print(TAG .. "multiplayer looks: back quiver look made here, bow / arrow / light looks relayed")
end
