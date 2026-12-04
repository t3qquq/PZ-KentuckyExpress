require "BearMod_Config"
local sequence = 0
function BearMod.syncPlayerHitReaction(player)
    if not isServer() or not player then return end
    sequence = sequence + 1
    local ok, err = pcall(function()
        -- Match IsoPlayer's animal hit branch, but do NOT repeat DamageFromAnimal.
        sendServerCommand(player, "BearModPlayerReaction", "playerHitReaction", {
            playerId = player:getOnlineID(),
            token = tostring(getTimestampMs()) .. ":" .. tostring(sequence),
            knockedDown = player:isKnockedDown(),
            reaction = player:getHitReaction(),
        })
    end)
    if not ok or BearMod.isDebug("HEALTH") then
        print("BMPLAYERREACTION server player=" .. tostring(player:getOnlineID())
            .. " sent=" .. tostring(ok) .. " error=" .. tostring(err))
    end
end
