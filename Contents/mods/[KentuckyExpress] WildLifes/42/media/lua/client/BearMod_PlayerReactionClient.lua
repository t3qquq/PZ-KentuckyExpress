require "BearMod_ClientPerf"
require "BearMod_Config"
local recent, order = {}, {}
local function onCommand(module, command, args)
    if module ~= "BearModPlayerReaction" or command ~= "playerHitReaction" or not isClient()
            or type(args) ~= "table" or type(args.token) ~= "string"
            or args.reaction ~= "HitReaction" then return end
    if recent[args.token] then return end
    for index = 0, getNumActivePlayers()-1 do
        local player = getSpecificPlayer(index)
        if player and player:isLocalPlayer() and player:getOnlineID() == args.playerId then
            recent[args.token] = true
            order[#order+1] = args.token
            if #order > 64 then recent[table.remove(order, 1)] = nil end
            if player:isDead() then return end
            local ok, err = pcall(function()
                player:setKnockedDown(args.knockedDown == true)
                player:setHitReaction("HitReaction")
            end)
            if not ok or BearMod.isDebug("HEALTH") then
                print("BMPLAYERREACTION client player=" .. tostring(args.playerId)
                    .. " applied=" .. tostring(ok) .. " knockedDown=" .. tostring(args.knockedDown)
                    .. " error=" .. tostring(err))
            end
            return
        end
    end
end
Events.OnServerCommand.Add(BearMod.ClientPerf.wrap("BearMod_PlayerReactionClient.OnServerCommand.onCommand", onCommand))
