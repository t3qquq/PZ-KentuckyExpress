-- [KE Vent] PongDu addon "ke_ventilation" -- server side (authority)
--
-- Receives KEVent/Tear from the streamer's client, then:
--   1. collects every body part covered by a worn, tearable clothing item
--      (Clothing, canHaveHoles, not broken) that has no hole there yet,
--   2. picks one at random,
--   3. tears a hole in EVERY worn tearable layer covering that part.
-- Per item it mirrors vanilla BloodClothingType.addHole: setHole -> removePatch ->
-- condition minus getCondLossPerHole -> sendItemStats. IsoGameCharacter.addHole(part, true)
-- is NOT used because with allLayers it also stamps a hole on the character's skin
-- (HumanVisual.setHole).
--
-- This file is in media/lua/server, so MP clients load it too: the handler needs the
-- isAuthority() guard. SP: isClient()/isServer() are both false -> authority.

local LOG = "[KE Vent] "
local NET = "KEVent"

local function isAuthority()
    return not isClient()
end

local function isTearable(item)
    if not item or not instanceof(item, "Clothing") then return false end
    if item:isBroken() then return false end
    if not item:getCanHaveHoles() then return false end
    return item:getVisual() ~= nil
end

-- Snapshot worn tearable items first: setCondition can break an item and unwear it,
-- which would shift the WornItems list while we iterate it.
local function wornTearables(player)
    local list = {}
    local worn = player:getWornItems()
    if not worn then return list end
    for i = 0, worn:size() - 1 do
        local wi = worn:get(i)
        local item = wi and wi:getItem()
        if isTearable(item) then
            list[#list + 1] = item
        end
    end
    return list
end

local function collectParts(items)
    local seen, parts = {}, {}
    for i = 1, #items do
        local item = items[i]
        local covered = item:getCoveredParts()
        if covered then
            local visual = item:getVisual()
            for j = 0, covered:size() - 1 do
                local part = covered:get(j)
                local idx = part:index()
                if not seen[idx] and visual:getHole(part) <= 0 then
                    seen[idx] = true
                    parts[#parts + 1] = part
                end
            end
        end
    end
    return parts
end

local function tearPart(items, part)
    local torn = ""
    local count = 0
    for i = 1, #items do
        local item = items[i]
        local covered = item:getCoveredParts()
        local visual = item:getVisual()
        if covered and covered:contains(part) and visual:getHole(part) <= 0 then
            visual:setHole(part)
            item:removePatch(part)
            local loss = math.floor(item:getCondLossPerHole())
            local before = item:getCondition()
            item:setCondition(before - loss)
            sendItemStats(item)
            count = count + 1
            if count > 1 then torn = torn .. ", " end
            torn = torn .. tostring(item:getFullType()) .. "(" .. tostring(before)
                .. "->" .. tostring(item:getCondition()) .. ")"
        end
    end
    return count, torn
end

Events.OnClientCommand.Add(function(module, command, player, args)
    if module ~= NET or command ~= "Tear" then return end
    if not isAuthority() then return end
    if not player then return end

    local sender = (type(args) == "table" and args["sender"]) or ""
    local who = tostring(player:getUsername())

    local items = wornTearables(player)
    local parts = collectParts(items)
    if #parts == 0 then
        print(LOG .. "no tearable part on " .. who .. " (tearable items=" .. tostring(#items)
            .. ") sender=" .. tostring(sender) .. " - donation consumed")
        sendServerCommand(player, NET, "TearDone", { ["count"] = 0, ["sender"] = sender })
        return
    end

    local part = parts[ZombRand(#parts) + 1]
    local count, torn = tearPart(items, part)

    player:resetModelNextFrame()
    syncVisuals(player)
    if not isServer() then
        triggerEvent("OnClothingUpdated", player)
    end

    print(LOG .. "tore " .. who .. " part=" .. tostring(part) .. " candidates=" .. tostring(#parts)
        .. " layers=" .. tostring(count) .. " [" .. torn .. "] sender=" .. tostring(sender))
    sendServerCommand(player, NET, "TearDone",
        { ["part"] = part:index(), ["count"] = count, ["sender"] = sender })
end)
