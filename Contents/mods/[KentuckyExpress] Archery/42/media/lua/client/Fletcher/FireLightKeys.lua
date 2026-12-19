--[[
    Fletcher: quick ways to light a nocked fire arrow (0.6.1), besides the radial's Light Arrow slice.
      - Tap the reload key again (R, or RB on a controller): with an unlit fire arrow on the string,
        vanilla's tap would try to reload a bow that is already full (nothing happens); it lights the
        arrow instead. So: tap R to nock, tap R again to light.
      - A key of its own, "Light Fire Arrow" in Options > Mod Options > Fletcher (unbound by default:
        every letter key already has a vanilla binding).
    R reaches it through F.reloadBegin (shared/Fletcher/Reload.lua: the one BeginAutomaticReload wrapper).
]]

require "TimedActions/ISReloadWeaponAction"
require "Fletcher/Core"
require "Fletcher/FireLight"
local F = Fletcher

--- Light the arrow on this character's bow if there's an unlit fire arrow on it. True if queued.
function F.tryQuickLight(character)
    local bow = character and character:getPrimaryHandItem()
    if not (bow and F.canLightArrow and F.canLightArrow(character, bow)) then return false end
    if #ISTimedActionQueue.getTimedActionQueue(character).queue > 0 then return false end
    return F.queueLightArrow(character, bow)
end

-- (R lights it: F.reloadBegin, shared/Fletcher/Reload.lua's BeginAutomaticReload gate, calls F.tryQuickLight first)

-- the key of its own (Mod Options)
if PZAPI and PZAPI.ModOptions and not F.modOptions then
    F.modOptions = PZAPI.ModOptions:create("Fletcher", getText("IGUI_Fletcher_Name"))
    F.modOptions:addKeyBind("lightArrow", getText("UI_Fletcher_Option_LightArrowKey"), 0,
        getText("UI_Fletcher_Option_LightArrowKey_tooltip"))
    -- (read by F.wantLob / F.guideOn, client/Fletcher/Lob.lua)
    F.modOptions:addKeyBind("lobShot", getText("UI_Fletcher_Option_LobKey"), 0, getText("UI_Fletcher_Option_LobKey_tooltip"))
    -- the controller's lob and mark buttons (read by F.padControl, Lob.lua: F.PAD_CONTROLS is this order)
    for _, o in ipairs({ { "padLob", 1 }, { "padMark", 2 } }) do
        local box = F.modOptions:addComboBox(o[1], getText("UI_Fletcher_Option_" .. o[1]), getText("UI_Fletcher_Option_" .. o[1] .. "_tooltip"))
        for i, c in ipairs({ "Up", "Down", "Left", "Right", "LStick", "RStick", "Off" }) do
            box:addItem("UI_Fletcher_Pad_" .. c, i == o[2])
        end
    end
    F.modOptions:addTickBox("advancedLob", getText("UI_Fletcher_Option_AdvancedLob"), false,
        getText("UI_Fletcher_Option_AdvancedLob_tooltip"))
    F.modOptions:addTickBox("showGuide", getText("UI_Fletcher_Option_ShowGuide"), false,
        getText("UI_Fletcher_Option_ShowGuide_tooltip"))
    -- (read by F.trailsOn, client/Fletcher/Flight.lua: only what this player sees)
    F.modOptions:addTickBox("showTrails", getText("UI_Fletcher_Option_ShowTrails"), true,
        getText("UI_Fletcher_Option_ShowTrails_tooltip"))
    -- (read by F.showXpNote, client/Fletcher/XpNotes.lua)
    F.modOptions:addTickBox("showXpGains", getText("UI_Fletcher_Option_ShowXpGains"), true,
        getText("UI_Fletcher_Option_ShowXpGains_tooltip"))
    -- the compatibility check (client/Fletcher/Diagnostics.lua), by name: reloads apply
    F.modOptions:addButton("checkCompat", getText("UI_Fletcher_Option_CheckCompat"), getText("UI_Fletcher_Option_CheckCompat_tooltip"),
        function() if F.onCheckCompatButton then F.onCheckCompatButton() end end)
end

function F.onLightKey(key)
    local opt = F.modOptions and F.modOptions:getOption("lightArrow")
    local bound = opt and opt:getValue()
    if not bound or bound == 0 or key ~= bound then return end
    local p = getSpecificPlayer(0)
    if p and not p:isDead() then F.tryQuickLight(p) end
end

Events.OnKeyPressed.Add(function(key) F.onLightKey(key) end)     -- by name: reloads apply

return F
