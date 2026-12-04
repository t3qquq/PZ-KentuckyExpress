-- Immersive Snow, MP client: the ground cover the server holds during a washout (ISnow_RainWash.lua,
-- ISnow_RainWashServer.lua). "rainWash" { cover = percent, -1 for none } sets what this client draws;
-- it is asked for once a local player is in the world (a command sent on OnGameStart never reaches
-- the server: seen in game), again every QUERY_RETRY_MS until an answer comes.

require "ImmersiveSnow/ISnow_RainWash"

local MODULE = "ISnow"
local QUERY_RETRY_MS = 10000
local QUERY_TRIES = 5
local RainWash = ISnow.RainWash

local queryAt, queryTries = nil, 0

local function askServer()
    if not isClient() or RainWash.heard() or queryTries >= QUERY_TRIES or not getSpecificPlayer(0) then return end
    local now = getTimestampMs()
    if queryAt and now - queryAt < QUERY_RETRY_MS then return end
    queryAt, queryTries = now, queryTries + 1
    sendClientCommand(MODULE, "rainWashQuery", { ask = true })
end

Events.OnTick.Add(function()
    local ok, err = pcall(askServer)
    if not ok then print("[ImmersiveSnow] rain wash query failed: " .. tostring(err)) end
end)
Events.OnGameStart.Add(function() queryAt, queryTries = nil, 0 end)

Events.OnServerCommand.Add(function(module, command, args)
    if module ~= MODULE or command ~= "rainWash" or not isClient() or type(args) ~= "table" then return end
    RainWash.setServerCover(args.cover)
end)
