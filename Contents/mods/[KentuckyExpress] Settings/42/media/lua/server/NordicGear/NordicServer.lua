require "NordicGear/NordicShared"

local shared = PZNordicShared
local sessions = {}
local nextCleanup = 0
local rangeSquared = 64 * 64

local function broadcastPose(player, itemId, mode, heading)
    local x, y = player:getX(), player:getY()
    local players = getOnlinePlayers()
    if not players then return end
    for i = 0, players:size() - 1 do
        local viewer = players:get(i)
        local dx, dy = viewer:getX() - x, viewer:getY() - y
        if viewer ~= player and dx * dx + dy * dy <= rangeSquared then
            sendServerCommand(viewer, shared.channel, "Pose", {
                playerId = player:getOnlineID(), itemId = itemId, mode = mode, heading = heading,
            })
        end
    end
end

local function onCommand(module, command, player, args)
    if module ~= shared.channel or not player or not args then return end
    local itemId = args.itemId
    if type(itemId) ~= "number" or itemId ~= math.floor(itemId) or
            itemId < -2147483648 or itemId > 2147483647 then return end
    local id = player:getOnlineID()
    if id == -1 then return end
    local worn = player:getWornItem(shared.location)
    local session = sessions[id]
    local now = getTimestampMs()

    if command == "Dismount" then
        if shared.isKit(worn) and worn:getID() == itemId then
            sessions[id] = nil
            player:setWornItem(shared.location, nil, false)
        end
    elseif command == "Mount" then
        if not shared.canRide(player) or not shared.hasFreeHands(player) or player:isBlockMovement() then return end
        local item = player:getInventory():getItemWithID(itemId)
        if not shared.isKit(item) or item:isBroken() then return end
        if not session or session.player ~= player or session.itemId ~= itemId or worn ~= item then
            if session and session.player == player and now < session.mountedAt + 250 then return end
            sessions[id] = { player = player, itemId = itemId, mountedAt = now, nextPose = 0 }
            player:setWornItem(shared.location, item, false)
        end
        sendServerCommand(player, shared.channel, "Mounted", { playerId = id, itemId = itemId })
    elseif command == "Pose" then
        if not session or session.player ~= player or session.itemId ~= itemId or now < session.nextPose then return end
        if not shared.isKit(worn) or worn:getID() ~= itemId or not shared.canRide(player) or
                not shared.hasFreeHands(player) or player:getInventory():getItemWithID(itemId) ~= worn then return end
        if type(args.mode) ~= "string" or not shared.modes[args.mode] then return end
        local heading = args.heading
        if heading ~= nil and (type(heading) ~= "number" or heading ~= heading or math.abs(heading) > math.pi) then return end
        session.nextPose = now + 100
        broadcastPose(player, itemId, args.mode, heading)
    end
end

local function cleanSessions()
    local now = getTimestampMs()
    if now < nextCleanup then return end
    nextCleanup = now + 3000
    for id, session in pairs(sessions) do
        local player = getPlayerByOnlineID(id)
        local item = player and player:getWornItem(shared.location)
        if player ~= session.player or player:isDead() or not shared.isKit(item) or item:getID() ~= session.itemId then
            sessions[id] = nil
        end
    end
end

if isServer() then
    Events.OnClientCommand.Add(onCommand)
    Events.OnTick.Add(cleanSessions)
end
