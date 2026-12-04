-- MP hotfix: IsoPlayer.getPlayers() can temporarily contain null entries while
-- a local player slot is joining, leaving, or being rebuilt. Never dereference
-- those entries when filtering authoritative remote wolf sounds by distance.

require "WolfPredator/ClientFX"

WolfPredatorFX = WolfPredatorFX or {}

local function distanceFromSource(player, x, y, z)
    if not player then return nil end

    local px, py, pz = nil, nil, nil
    local ok = pcall(function()
        px, py, pz = player:getX(), player:getY(), player:getZ()
    end)
    px, py, pz = tonumber(px), tonumber(py), tonumber(pz)
    if not ok or px == nil or py == nil then return nil end

    local dx, dy = x - px, y - py
    local dz = (z or pz or 0) - (pz or 0)
    return math.sqrt(dx * dx + dy * dy + dz * dz)
end

function WolfPredatorFX.shouldPlayRemoteSound(args)
    local sound = args and args.sound or nil
    local x = tonumber(args and args.x)
    local y = tonumber(args and args.y)
    local z = tonumber(args and args.z)
    if not sound then return false, nil, "no-sound" end
    if x == nil or y == nil then return false, nil, "no-source-position" end

    local nearest = nil
    local players = nil
    pcall(function()
        if IsoPlayer and IsoPlayer.getPlayers then players = IsoPlayer.getPlayers() end
    end)

    if players then
        local count = 0
        pcall(function() count = players:size() end)
        for i = 0, math.max(0, count - 1) do
            local player = nil
            pcall(function() player = players:get(i) end)
            local candidate = distanceFromSource(player, x, y, z)
            if candidate and (not nearest or candidate < nearest) then
                nearest = candidate
            end
        end
    end

    -- Defensive fallback for transient/empty local-player lists.
    if nearest == nil and getPlayer then
        local player = nil
        pcall(function() player = getPlayer() end)
        nearest = distanceFromSource(player, x, y, z)
    end

    if nearest == nil then return false, nil, "no-valid-player" end
    local maxDistance = WolfPredatorFX.REMOTE_SOUND_DISTANCE[sound] or 32.0
    if nearest > maxDistance then return false, nearest, "out-of-range" end
    return true, nearest, "audible"
end
