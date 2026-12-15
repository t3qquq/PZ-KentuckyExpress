-- [KE Vent] PongDu addon "ke_ventilation" -- client side
--
-- Kentucky Express is a deep-winter server. This harassment donation picks ONE body part
-- that the streamer's worn clothes cover and tears a hole in EVERY worn layer on that part.
-- A hole zeroes that layer's insulation and wind resistance on that part
-- (Thermoregulator.ThermalNode.calculateInsulation, B42.23), so the cold comes straight in.
-- The hole can be repaired with the vanilla sewing/patch action.
--
-- Flow: PongDu fires fn(sender) on the streamer's client
--   -> sendClientCommand(KEVent, Tear)
--   -> server/KentuckyExpress_PongDuVentServer.lua picks the part, tears, syncs
--   -> sendServerCommand(KEVent, TearDone) -> the streamer says a line.
-- SP takes the same path (SinglePlayerClient/Server relay the commands).
--
-- Amount / delay are PongDu.Tier_ke_ventilation / PongDu.Delay_ke_ventilation
-- (declared in this mod's sandbox-options.txt, PongDuAddon convention).
-- Registers only when PongDu (t3chzzkDonationB42) is active, so this mod still loads
-- on a server without PongDu.

local LOG = "[KE Vent] "
local NET = "KEVent"
local FEATURE_ID = "ke_ventilation"
local PONGDU_ID = "t3chzzkDonationB42"

local function pongduActive()
    local mods = getActivatedMods()
    if not mods then return false end
    return mods:contains(PONGDU_ID) or mods:contains("\\" .. PONGDU_ID)
end

if not pongduActive() then
    print(LOG .. "PongDu (" .. PONGDU_ID .. ") not active; " .. FEATURE_ID .. " not registered")
    return
end

local PongDuAddon = require("PongDuAddon")
if not PongDuAddon then
    print(LOG .. "require PongDuAddon returned nil; " .. FEATURE_ID .. " not registered")
    return
end

local function fire(sender)
    local player = getPlayer()
    if not player then
        print(LOG .. "tear aborted: player is nil (sender=" .. tostring(sender) .. ")")
        return
    end
    sendClientCommand(player, NET, "Tear", { ["sender"] = sender or "" })
    print(LOG .. "tear requested sender=" .. tostring(sender))
end

PongDuAddon.register(FEATURE_ID, {
    labelKey = "IGUI_donation_ke_ventilation",
    fn       = fire,
    color    = { 0.55, 0.80, 1.00 },
    icon     = "media/textures/KentuckyExpress/ke_ventilation.png",
})

Events.OnServerCommand.Add(function(module, command, args)
    if module ~= NET or command ~= "TearDone" then return end
    if type(args) ~= "table" then
        print(LOG .. "TearDone ignored: bad payload")
        return
    end

    local count = tonumber(args["count"]) or 0
    print(LOG .. "TearDone part=" .. tostring(args["part"]) .. " items=" .. tostring(count)
        .. " sender=" .. tostring(args["sender"]))

    local player = getPlayer()
    if not player then return end

    if count <= 0 then
        player:Say(getText("IGUI_KE_Vent_Say_None"))
        return
    end

    local partIdx = tonumber(args["part"])
    if partIdx == nil then
        print(LOG .. "TearDone missing part index, say skipped")
        return
    end

    -- MP: the server already sent SyncClothing/SyncVisuals. Refresh locally anyway so the
    -- torn texture and the clothing UI update right away.
    player:resetModelNextFrame()
    triggerEvent("OnClothingUpdated", player)

    local partName = BloodBodyPartType.FromIndex(partIdx):getDisplayName()
    player:Say(getText("IGUI_KE_Vent_Say", partName))
end)
