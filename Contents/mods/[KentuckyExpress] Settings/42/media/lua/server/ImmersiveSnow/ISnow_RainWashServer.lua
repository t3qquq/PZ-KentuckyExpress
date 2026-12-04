-- Immersive Snow, MP server: the ground cover held during a washout (ISnow_RainWash.lua) told to the
-- clients, which draw it instead of working out their own: "rainWash" { cover = percent, -1 for none }
-- to everyone on each change and again every ten game minutes (a client that missed one, a server
-- that let go while a client was loading), and to a player that asks with "rainWashQuery" (on
-- joining, ISnow_RainWashClient.lua).

if not isServer() then return end

require "ImmersiveSnow/ISnow_RainWash"

local MODULE = "ISnow"
local RainWash = ISnow.RainWash

local function args()
    return { cover = RainWash.current() or -1 }
end

RainWash.onChange = function()
    sendServerCommand(MODULE, "rainWash", args())
end

Events.EveryTenMinutes.Add(function()
    if RainWash.current() then sendServerCommand(MODULE, "rainWash", args()) end
end)

Events.OnClientCommand.Add(function(module, command, player, _)
    if module ~= MODULE or command ~= "rainWashQuery" or not player then return end
    sendServerCommand(player, MODULE, "rainWash", args())
end)
