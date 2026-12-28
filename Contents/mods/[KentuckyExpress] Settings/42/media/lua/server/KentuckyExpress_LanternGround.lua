-- [KentuckyExpress] Lanterns that keep burning on the ground (server / SP side).
--
-- Vanilla puts a lantern out when it leaves the player's hands, and switches a propane lantern
-- off again while it lies on the ground. So the lit state is not kept on the item: it lives in
-- the global mod data table KELanternGround ([item id] = { id, x, y, z, propane }), which is
-- saved with the world and sent to the clients whenever a lantern is lit or put out. The item
-- itself is always the unlit one, so a lantern that is picked up is simply out.
--
-- Fuel burns at the vanilla in-hand rate (one use every 10 game minutes), only while the
-- square is loaded.

if isClient() then return end

require "KentuckyExpress_LanternHeat"

local CHECK_MS = 1000
local MISSES_BEFORE_REMOVAL = 3     -- a square can be loaded a moment before its items
local REACH = 3                     -- squares, for requests coming from clients

local misses = {}

local function publish()
    if isServer() then ModData.transmit(KELantern.MOD_DATA) end
end

local function extinguish(key, reason)
    KELantern.groundTable()[key] = nil
    misses[key] = nil
    KELantern.log("ground off id=" .. key .. " reason=" .. reason)
end

local function register(item, square)
    KELantern.groundTable()[tostring(item:getID())] = {
        id = item:getID(),
        x = square:getX(),
        y = square:getY(),
        z = square:getZ(),
        propane = KELantern.isPropane(item),
    }
    KELantern.log("ground on id=" .. tostring(item:getID()) .. " type=" .. item:getFullType()
        .. " uses=" .. tostring(item:getCurrentUses())
        .. " pos=" .. square:getX() .. "," .. square:getY() .. "," .. square:getZ())
    publish()
end

-- Puts a carried lantern on a square within reach and keeps it burning.
function KELantern.placeLit(character, itemId, x, y, z, xoffset, yoffset, zoffset, rotation)
    local inventory = character:getInventory()
    local item = inventory:getItemWithID(itemId)
    local square = getSquare(x, y, z)
    if not item or not square or not KELantern.isLantern(item) or item:getCurrentUses() <= 0
            or character:DistToSquared(x + 0.5, y + 0.5) > REACH * REACH then
        KELantern.log("place rejected id=" .. tostring(itemId))
        return false
    end

    character:removeAttachedItem(item)
    character:removeFromHands(item)
    if isServer() then sendEquip(character) end
    item:setAttachedSlot(-1)
    item:setAttachedSlotType(nil)
    item:setAttachedToModel(nil)
    inventory:Remove(item)
    sendRemoveItemFromContainer(inventory, item)

    local placed = item
    if item:hasTag(ItemTag.LIT_LANTERN) then
        placed = item:getExtinguishedItem()
    elseif item:canBeActivated() then
        item:setActivated(false)
    end
    square:AddWorldInventoryItem(placed, xoffset, yoffset, zoffset, false)
    placed:setWorldZRotation(rotation)
    local object = placed:getWorldItem()
    if not object then
        KELantern.log("ERROR no world object after placing id=" .. tostring(itemId))
        return false
    end
    object:setIgnoreRemoveSandbox(true)
    object:setExtendedPlacement(false)
    object:transmitCompleteItemToClients()
    register(placed, square)
    return true
end

function KELantern.setGroundLit(character, itemId, x, y, z, light)
    local item, object = KELantern.findOnGround(itemId, x, y, z)
    if not item or character:DistToSquared(x + 0.5, y + 0.5) > REACH * REACH then
        KELantern.log("toggle rejected id=" .. tostring(itemId) .. " found=" .. tostring(item ~= nil))
        return false
    end
    local key = tostring(itemId)
    local lit = KELantern.groundTable()[key] ~= nil
    if light == lit then return true end
    if not light then
        extinguish(key, "player")
        publish()
        return true
    end

    if item:getCurrentUses() <= 0 then
        KELantern.log("toggle rejected id=" .. key .. " no fuel")
        return false
    end
    if not KELantern.isPropane(item) then
        local fire = KELantern.findFire(character)
        if not fire then
            KELantern.log("toggle rejected id=" .. key .. " no fire source")
            return false
        end
        if fire:IsDrainable() then fire:UseAndSync() end
    end
    -- A lit hurricane lantern can reach the ground as is, for example dragged off the belt.
    if item:hasTag(ItemTag.LIT_LANTERN) then
        object:swapItem(item:getExtinguishedItem())
        item = object:getItem()
    end
    register(item, object:getSquare())
    return true
end

-- Forgets lanterns that were picked up or destroyed.
local nextCheck = 0

local function checkGround()
    local now = getTimestampMs()
    if now < nextCheck then return end
    nextCheck = now + CHECK_MS
    local gone = {}
    for key, entry in pairs(KELantern.groundTable()) do
        if getSquare(entry.x, entry.y, entry.z) then
            if KELantern.findOnGround(entry.id, entry.x, entry.y, entry.z) then
                misses[key] = nil
            else
                misses[key] = (misses[key] or 0) + 1
                if misses[key] >= MISSES_BEFORE_REMOVAL then table.insert(gone, key) end
            end
        end
    end
    for _, key in ipairs(gone) do extinguish(key, "item gone") end
    if #gone > 0 then publish() end
end

local function burnFuel()
    local empty = {}
    for key, entry in pairs(KELantern.groundTable()) do
        local item = KELantern.findOnGround(entry.id, entry.x, entry.y, entry.z)
        if item then
            item:setCurrentUses(math.max(item:getCurrentUses() - 1, 0))
            sendItemStats(item)
            if item:getCurrentUses() <= 0 then table.insert(empty, key) end
        end
    end
    for _, key in ipairs(empty) do extinguish(key, "no fuel") end
    if #empty > 0 then publish() end
end

Events.OnTick.Add(checkGround)
Events.EveryTenMinutes.Add(burnFuel)
