-- [KE Charun] PongDu addon "charun_juice" (Charun Juice) -- client side
--
-- B42 port of the Project C (B41) Charun Juice donation. Each donation raises the Lifestyle
-- bladder need (player modData.bathroomNeed, 0~100) by PongDu.CharunJuice_Amount. Moodle tiers,
-- pain and the 10%-per-minute accident at 100 are all left to Lifestyle as usual.
--
-- Lifestyle: Hobbies B42 (workshop 3403870858, mod id LifestyleHobbies), checked 2026-12-16:
--   * client/LSEffects/LSPerMinute.lua LSEveryMinute -> AdjustBladderNeed runs on the owning client,
--     only while SandboxVars.Text.DividerHygiene is on. bathroomNeed lives in the player's own modData,
--     so this stays client side like the B41 version (no server command needed).
--   * client/Hygiene/ToiletBladderNeed.lua recomputes LSMoodles.BladderNeed.Value from bathroomNeed every
--     game minute with the same tier table as bladderMoodleValue() below. We set it right away so the
--     moodle does not lag a minute behind; the next tick computes the same value.
--   * God mode: Lifestyle resets bathroomNeed to 0 every minute -> test without god mode.
--
-- Amount / delay: PongDu.Tier_charun_juice / PongDu.Delay_charun_juice (this mod's sandbox-options.txt).
-- No Korean string literals in this file; all display text comes from the translation files.

local LOG = "[KE Charun] "
local FEATURE_ID = "charun_juice"
local PONGDU_ID = "t3chzzkDonationB42"
local LIFESTYLE_ID = "LifestyleHobbies"

local function modActive(id)
    local mods = getActivatedMods()
    if not mods then return false end
    return mods:contains(id) or mods:contains("\\" .. id)
end

if not modActive(PONGDU_ID) then
    print(LOG .. "PongDu (" .. PONGDU_ID .. ") not active; " .. FEATURE_ID .. " not registered")
    return
end

local PongDuAddon = require("PongDuAddon")
if not PongDuAddon then
    print(LOG .. "require PongDuAddon returned nil; " .. FEATURE_ID .. " not registered")
    return
end

-- bathroomNeed -> BladderNeed moodle Value. Same tiers as Lifestyle AdjustBladderNeed.
local function bladderMoodleValue(need)
    if need >= 90 then return 0.8 end
    if need >= 80 then return 0.6 end
    if need >= 60 then return 0.4 end
    if need >= 30 then return 0.2 end
    return 0
end

local function applyCharunJuice(sender)
    local player = getPlayer()
    if not player then
        print(LOG .. "skipped: local player is nil (sender=" .. tostring(sender) .. ")")
        return
    end
    if not modActive(LIFESTYLE_ID) then
        print(LOG .. "skipped: mod '" .. LIFESTYLE_ID .. "' is not active (sender=" .. tostring(sender) .. ")")
        return
    end
    if not (SandboxVars.Text and SandboxVars.Text.DividerHygiene) then
        print(LOG .. "skipped: Lifestyle hygiene module is disabled (SandboxVars.Text.DividerHygiene) sender="
            .. tostring(sender))
        return
    end
    if player:isGodMod() then
        print(LOG .. "WARNING: player is in god mode - Lifestyle resets bathroomNeed to 0 every minute")
    end

    local data = player:getModData()
    -- Lifestyle creates bathroomNeed on its first minute tick; right after login it can still be nil.
    local before = data.bathroomNeed
    if type(before) ~= "number" then
        print(LOG .. "bathroomNeed not initialised yet (" .. tostring(before) .. "), starting from 0")
        before = 0
    end

    local amount = SandboxVars.PongDu.CharunJuice_Amount
    local after = before + amount
    if after > 100 then after = 100 end
    data.bathroomNeed = after

    local moodles = data.LSMoodles
    local bladder = moodles and moodles["BladderNeed"]
    if bladder then
        bladder.Value = bladderMoodleValue(after)
    else
        print(LOG .. "LSMoodles.BladderNeed not initialised yet - moodle updates on the next Lifestyle minute tick")
    end

    HaloTextHelper.addTextWithArrow(player, getText("IGUI_donation_charun_juice_halo", tostring(amount)), true, 255, 200, 60)

    print(LOG .. "applied: sender=" .. tostring(sender)
        .. " amount=" .. tostring(amount)
        .. " bathroomNeed " .. tostring(before) .. " -> " .. tostring(after)
        .. " moodleValue=" .. tostring(bladder and bladder.Value))
end

PongDuAddon.register(FEATURE_ID, {
    labelKey  = "IGUI_donation_charun_juice",
    fn        = applyCharunJuice,
    immediate = true,               -- only affects the streamer's own body -> fires even in a safe zone
    color     = { 0.80, 0.80, 0.10 },
    icon      = "media/textures/KentuckyExpress/charun_juice.png",
    category  = "personal",
})
