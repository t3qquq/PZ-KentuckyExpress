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
--   -> sendServerCommand(KEVent, TearDone) -> the streamer says who tore it and gets embarrassed.
-- SP takes the same path (SinglePlayerClient/Server relay the commands).
--
-- Amount / delay are PongDu.Tier_ke_ventilation / PongDu.Delay_ke_ventilation
-- (declared in this mod's sandbox-options.txt, PongDuAddon convention).
-- Registers only when PongDu (t3chzzkDonationB42) is active, so this mod still loads
-- on a server without PongDu.

local LOG = "[KE Vent] "
local NET = "KEVent"
local FEATURE_ID = "ke_ventilation"
local RIP_SOUND = "ke_vent_rip"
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

-- Embarrassment: every successful tear puts the Lifestyle "Embarrassed" moodle at its top tier.
-- Lifestyle: Hobbies B42 (workshop 3403870858, mod id LifestyleHobbies, 0.4.1.0.b), checked 2026-12-16:
--   * The moodle is player modData.LSMoodles["Embarrassed"].Value (0~1), shown as tier 4 from 0.7
--     (client/LSMoodleManager.lua). It lives in the player's own modData, so it is set here on the
--     owning client, not on the server.
--   * client/LSEffects/LSPerMinute.lua doMoodlesCalc adds stress / unhappiness every game minute
--     while it is up and wears it down by 0.02 a minute (0.01 below 0.4, 0.005 below 0.2). It runs
--     outside the hygiene switch, so SandboxVars.Text.DividerHygiene does not matter here.
-- Without Lifestyle the tear still happens; only the moodle is skipped.
local LIFESTYLE_ID = "LifestyleHobbies"
local EMBARRASSED_MAX = 1

local function embarrass(player)
    local mods = getActivatedMods()
    if not (mods and (mods:contains(LIFESTYLE_ID) or mods:contains("\\" .. LIFESTYLE_ID))) then
        print(LOG .. "embarrass skipped: mod '" .. LIFESTYLE_ID .. "' is not active")
        return
    end
    local moodles = player:getModData().LSMoodles
    local moodle = moodles and moodles["Embarrassed"]
    if not moodle then
        -- Lifestyle builds LSMoodles on its first minute tick; right after login it can still be nil.
        print(LOG .. "embarrass skipped: LSMoodles.Embarrassed not initialised yet")
        return
    end
    local before = moodle.Value
    moodle.Value = EMBARRASSED_MAX
    HaloTextHelper.addTextWithArrow(player, getText("IGUI_HaloNote_Embarrassed"), true, 255, 120, 120)
    print(LOG .. "embarrassed " .. tostring(before) .. " -> " .. tostring(EMBARRASSED_MAX))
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

    -- MP: the server already sent SyncClothing/SyncVisuals. Refresh locally anyway so the
    -- torn texture and the clothing UI update right away.
    player:resetModelNextFrame()
    triggerEvent("OnClothingUpdated", player)

    -- Ripping sound, local to the streamer (UI-style, no zombie aggro). Registered in
    -- media/scripts/ke_sounds.txt; loudness is baked into the wav.
    local audio = getSoundManager():PlaySound(RIP_SOUND, false, 1.0)
    if not audio then print(LOG .. "rip sound '" .. RIP_SOUND .. "' did not play") end

    -- The line names the donor ("<donor> slyly tore the clothes!"), not the body part.
    -- The part still goes to the log above.
    local sender = tostring(args["sender"] or "")
    if sender ~= "" then
        player:Say(getText("IGUI_KE_Vent_Say", sender))
    else
        print(LOG .. "TearDone has no sender name, using the nameless line")
        player:Say(getText("IGUI_KE_Vent_Say_NoName"))
    end

    local ok, err = pcall(embarrass, player)
    if not ok then print(LOG .. "embarrass error: " .. tostring(err)) end
end)
