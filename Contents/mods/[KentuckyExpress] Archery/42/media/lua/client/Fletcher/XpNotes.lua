--[[
    Archery XP gains on screen (#40): a green note over the player's character each time Archery XP goes up,
    with the amount really gained (after the game's multipliers: a skill without a profession / trait boost
    gets a quarter). Mod Options "Show Archery XP gains" (on by default). Single player: F.awardXp calls
    F.xpGained, which calls this; a server sends the player an "xp" command (client/Fletcher/NetFlight.lua).
    F.lastXpNote keeps the last note's text (tests).
]]
require "Fletcher/Core"
local F = Fletcher

function F.xpNotesOn()
    if F.XP_NOTES ~= nil then return F.XP_NOTES end      -- (tests)
    local opt = F.modOptions and F.modOptions:getOption("showXpGains")
    if not opt then return true end
    return opt:getValue() == true
end

--- 0.75 -> "0.8", 3 -> "3", 1.33 -> "1.3"
function F.xpText(n)
    local s = string.format("%.1f", n)
    return (s:gsub("%.0$", ""))
end

--- why: "long,head" (XpRules.lua reason keys, IGUI_Fletcher_XpWhy_*), named in brackets after the gain
function F.showXpNote(gained, why)
    local P = getPlayer()
    if not (P and gained and gained > 0 and F.xpNotesOn()) then return end
    local name = F.perk and F.perk():getName() or "Archery"
    local text = getText("UI_Fletcher_XpNote", F.xpText(gained), name)
    if type(why) == "string" and why ~= "" then
        local names = {}
        for key in why:gmatch("[^,]+") do names[#names + 1] = getText("IGUI_Fletcher_XpWhy_" .. key) end
        text = text .. " (" .. table.concat(names, ", ") .. ")"
    end
    F.lastXpNote = text
    HaloTextHelper.addTextWithArrow(P, text, "[br/]", true, HaloTextHelper.getGoodColor())
end

return F
