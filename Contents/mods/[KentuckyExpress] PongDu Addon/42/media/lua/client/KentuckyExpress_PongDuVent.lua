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

-- Embarrassment: every successful tear does exactly what Lifestyle does to a player who is caught
-- on the toilet by another player.
-- Lifestyle: Hobbies B42 (workshop 3403870858, mod id LifestyleHobbies), checked 2026-12-17:
--   * shared/TimedActions/LSUseToilet.lua (also LSUseToiletGround / LSUseShower): when
--     LSUtil.canSeeOtherPlayers finds someone, Embarrassed.Value = min(1, Value + 0.45) (only if
--     Value is set), then the "Embarrassed" halo, and the action ends.
--   * perform() then queues shared/TimedActions/ShooOther.lua via LSHygiene.TF.doDisturbed: the
--     character shouts a random "Shooer" voice line (client/TimedActions/PlayerVoiceTracks.lua,
--     picked by modData.PlayerVoice, soundF for female) from its own emitter and calls
--     addSound(radius 8 inside / 12 outside, volume 5), so nearby zombies hear it.
--     We play the same line and world sound, without ShooOther's turn-to-face / Bob_ShooOther anim
--     (there is nobody to face here).
--   * The moodle is player modData.LSMoodles["Embarrassed"].Value (0~1). It lives in the player's own
--     modData, so it is set here on the owning client, not on the server. It wears off by itself in
--     client/LSEffects/LSPerMinute.lua doMoodlesCalc.
-- Without Lifestyle the tear still happens; the moodle and the voice line are skipped.
local LIFESTYLE_ID = "LifestyleHobbies"
local EMBARRASSED_ADD = 0.45       -- LSUseToilet.lua: caught on the toilet
local SHOO_RADIUS_INSIDE = 8       -- ShooOther.lua
local SHOO_RADIUS_OUTSIDE = 12
local SHOO_VOLUME = 5

local function playShooLine(player)
    local voice = player:getModData().PlayerVoice
    local ok, tracks = pcall(require, "TimedActions/PlayerVoiceTracks")
    if not ok or type(tracks) ~= "table" then
        print(LOG .. "shoo line skipped: PlayerVoiceTracks not loaded (" .. tostring(tracks) .. ")")
        return
    end
    local pool = {}
    for _, v in pairs(tracks) do
        if v.Voice == voice and v.Type == "Shooer" then
            pool[#pool + 1] = v
        end
    end
    if #pool == 0 then
        -- Lifestyle sets PlayerVoice on character setup; an old character may still have none.
        print(LOG .. "shoo line skipped: no Shooer track for PlayerVoice=" .. tostring(voice))
        return
    end
    local track = pool[ZombRand(#pool) + 1]
    local sound = track.sound
    if player:getDescriptor():isFemale() then sound = track.soundF end

    player:getEmitter():playSound(sound)
    local radius = SHOO_RADIUS_INSIDE
    if player:isOutside() then radius = SHOO_RADIUS_OUTSIDE end
    addSound(player, player:getX(), player:getY(), player:getZ(), radius, SHOO_VOLUME)
    print(LOG .. "shoo line " .. tostring(sound) .. " voice=" .. tostring(voice) .. " radius=" .. tostring(radius))
end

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
    elseif type(moodle.Value) ~= "number" then
        print(LOG .. "embarrass skipped: Embarrassed.Value is " .. tostring(moodle.Value))
    else
        local before = moodle.Value
        moodle.Value = math.min(1, before + EMBARRASSED_ADD)
        HaloTextHelper.addTextWithArrow(player, getText("IGUI_HaloNote_Embarrassed"), true, 255, 120, 120)
        print(LOG .. "embarrassed " .. tostring(before) .. " -> " .. tostring(moodle.Value))
    end

    local okShoo, err = pcall(playShooLine, player)
    if not okShoo then print(LOG .. "shoo line error: " .. tostring(err)) end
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
