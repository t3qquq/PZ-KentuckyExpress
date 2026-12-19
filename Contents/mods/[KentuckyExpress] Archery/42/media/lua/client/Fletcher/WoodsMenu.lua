--[[
    Fletcher: right-click a standing tree to cut a bow stave of its wood (shared/Fletcher/Woods.lua): Cut a Bow Stave
    (Red Maple), and Cut a Longbow Stave once the longbow stave is known. Greyed out with the reason when it can't be
    done (no axe or knife, Carving, cut there lately).
]]
require "Fletcher/Core"
require "Fletcher/Woods"
local F = Fletcher

--- The tree among the clicked objects (an IsoTree with a wood), or nil
function F.treeClicked(worldobjects)
    for _, o in ipairs(worldobjects or {}) do
        if instanceof(o, "IsoTree") and F.treeWood(o) then return o end
        local sq = o.getSquare and o:getSquare()
        local t = sq and sq:getTree()
        if t and F.treeWood(t) then return t end
    end
    return nil
end

function F.onFillTreeMenu(playerNum, context, worldobjects, test)
    local tree = F.treeClicked(worldobjects)
    if not tree then return end
    if test then return true end
    local P = getSpecificPlayer(playerNum)
    local sq = tree:getSquare()
    local wood = F.woodName(F.treeWood(tree))
    for _, kind in ipairs({ "bow", "longbow" }) do
        local k = F.STAVE_CUT.kinds[kind]
        -- (the longbow stave only once it's known: no clutter before)
        if not k.recipe or P:isRecipeKnown(k.recipe) then
            local ok, why = F.canCutStave(P, sq:getX(), sq:getY(), sq:getZ(), kind)
            local opt = context:addOption(getText(kind == "bow" and "IGUI_Fletcher_CutBowStave" or "IGUI_Fletcher_CutLongbowStave", wood),
                P, function() F.queueCutStave(P, tree, kind) end)
            if not ok then
                opt.notAvailable = true
                local tip = ISWorldObjectContextMenu.addToolTip()
                tip.description = getText(why, tostring(k.carving))
                opt.toolTip = tip
            end
        end
    end
end

Events.OnFillWorldObjectContextMenu.Add(function(...) if F.onFillTreeMenu then F.onFillTreeMenu(...) end end)

return F
