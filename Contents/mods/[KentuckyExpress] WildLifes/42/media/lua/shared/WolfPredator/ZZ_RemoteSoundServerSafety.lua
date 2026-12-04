-- MP hotfix companion: getOnlinePlayers() may expose a transient null slot.
-- Keep remote-sound routing server-authoritative while ignoring invalid
-- recipients and refusing packets without a complete source position.

require "WolfPredator/PredatorAI"

WolfPredatorAI = WolfPredatorAI or {}

function WolfPredatorAI.emitSound(wolf, sound, reason)
    if not wolf or not sound then return end

    local id, x, y, z = nil, nil, nil, nil
    pcall(function()
        id = wolf:getOnlineID()
        x, y, z = wolf:getX(), wolf:getY(), wolf:getZ()
    end)
    x, y, z = tonumber(x), tonumber(y), tonumber(z)

    if isServer and isServer() then
        if id == nil or x == nil or y == nil then
            WolfPredatorAI.log("SOUND_SKIP_SERVER sound=" .. tostring(sound)
                .. " reason=invalid-source")
            return
        end

        local args = {
            id = id, sound = sound, x = x, y = y, z = z, reason = reason,
        }
        local ranges = {
            WolfPredator_Growl = 22.0,
            WolfPredator_Call = 38.0,
            WolfPredator_Pain = 32.0,
            WolfPredator_Death = 32.0,
            ZombieBite = 22.0,
        }
        local maxDistance = ranges[sound] or 32.0
        local online = nil
        pcall(function()
            if getOnlinePlayers then online = getOnlinePlayers() end
        end)
        if not online then return end

        local count = 0
        pcall(function() count = online:size() end)
        for i = 0, math.max(0, count - 1) do
            local player = nil
            pcall(function() player = online:get(i) end)
            if player then
                local px, py, pz = nil, nil, nil
                local valid = pcall(function()
                    px, py, pz = player:getX(), player:getY(), player:getZ()
                end)
                px, py, pz = tonumber(px), tonumber(py), tonumber(pz)
                if valid and px ~= nil and py ~= nil then
                    local dx, dy = x - px, y - py
                    local dz = (z or pz or 0) - (pz or 0)
                    if math.sqrt(dx * dx + dy * dy + dz * dz) <= maxDistance then
                        pcall(function()
                            sendServerCommand(player, "WolfPredator", "sound", args)
                        end)
                    end
                end
            end
        end
        return
    end

    -- Pure SP has no remote recipients and plays directly from the animal.
    WolfPredatorAI.emitLocalSound(wolf, sound)
end
