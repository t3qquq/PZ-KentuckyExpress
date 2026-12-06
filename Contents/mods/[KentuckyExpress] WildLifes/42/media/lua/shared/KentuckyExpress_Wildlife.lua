-- [KentuckyExpress] Switches shared by every WildLifes animal (bears, wolves,
-- moose, wild boar, infected animals). Sandbox page "[KentuckyExpress] wildlife":
--   KEWildlife.Logs            one on/off switch for all routine wildlife logs
--   KEWildlife.ZoneSpawnRates  terrain acceptance roll for every natural spawn
-- Errors and failures are printed by each module regardless of the log switch.

KEWildlife = KEWildlife or {}

local function vars()
    return SandboxVars and SandboxVars.KEWildlife or nil
end

function KEWildlife.logsEnabled()
    local v = vars()
    return v ~= nil and v.Logs == true
end

function KEWildlife.zoneRatesEnabled()
    local v = vars()
    return v == nil or v.ZoneSpawnRates ~= false
end

-- Routine line, printed only while the log switch is on.
function KEWildlife.log(tag, msg)
    if KEWildlife.logsEnabled() then
        print("[KEWL] " .. tostring(tag) .. ": " .. tostring(msg))
    end
end

-- Terrain weight (0-100) of a square. The classifier and its weights live in
-- the wolf spawn system (deep forest 100, forest 70, farm 40, no zone 40,
-- road 15, town 1); every animal uses the same one. 100 while the switch is
-- off or the square cannot be classified.
function KEWildlife.zoneWeightAt(x, y, z)
    if not KEWildlife.zoneRatesEnabled() then return 100 end
    local weight = nil
    if WolfPredatorSpawn and WolfPredatorSpawn.zoneWeightAt then
        local ok, value = pcall(WolfPredatorSpawn.zoneWeightAt, x, y, z or 0)
        if ok then weight = tonumber(value) end
    end
    if weight == nil then return 100 end
    return math.max(0, math.min(100, weight))
end

-- One acceptance roll for a chosen spawn square: accepted, weight, roll.
function KEWildlife.zoneAccept(x, y, z)
    local weight = KEWildlife.zoneWeightAt(x, y, z)
    if weight >= 100 then return true, weight, 0 end
    local roll = ZombRandFloat(0, 100)
    return roll < weight, weight, roll
end

-- Admin feedback ("N bears removed" etc.). The server only knows its own
-- language, so in MP it sends the translation key and count to the admin's
-- client, which shows getText(key, count) above the admin's head.
function KEWildlife.adminNotify(player, key, count)
    if not player then return end
    count = tostring(count or 0)
    if isServer() then
        KEWildlife.log("AdminNotify", "send key=" .. tostring(key) .. " count=" .. count)
        local ok, err = pcall(function()
            sendServerCommand(player, "KEWildlife", "AdminNotify", { key = key, count = count })
        end)
        if not ok then print("[KEWL] AdminNotify send failed err=" .. tostring(err)) end
    else
        pcall(function() player:Say(getText(key, count)) end)
    end
end

if not isServer() then
    Events.OnServerCommand.Add(function(module, command, args)
        if module ~= "KEWildlife" or command ~= "AdminNotify" or not args then return end
        local player = getPlayer()
        if not player or not args.key then return end
        KEWildlife.log("AdminNotify", "recv key=" .. tostring(args.key) .. " count=" .. tostring(args.count))
        player:Say(getText(args.key, tostring(args.count or 0)))
    end)
end

return KEWildlife
