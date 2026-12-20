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

--- The woods table for the tree's tooltip: every wood the game's trees give, best first, in columns, this tree's
--- line in colour (ISToolTip rich text: RGB, SETX, LINE)
function F.woodTableText(font, currentId)
    local tm = getTextManager()
    local rows, w1, w2, w3 = {}, 0, 0, 0
    for _, id in ipairs(F.woodList()) do
        local dmg, rng, wear = F.woodSpecParts(id)
        local r = { id = id, name = F.woodName(id), dmg = getText("IGUI_Fletcher_WoodCol_Damage", dmg),
                    rng = getText("IGUI_Fletcher_WoodCol_Range", rng), wear = getText("IGUI_Fletcher_WoodCol_Wear", wear) }
        w1 = math.max(w1, tm:MeasureStringX(font, r.name))
        w2 = math.max(w2, tm:MeasureStringX(font, r.dmg))
        w3 = math.max(w3, tm:MeasureStringX(font, r.rng))
        rows[#rows + 1] = r
    end
    local x2, x3, x4 = w1 + 20, w1 + w2 + 40, w1 + w2 + w3 + 60
    local out = " <RGB:1,1,1> " .. getText("IGUI_Fletcher_WoodTable") .. " <LINE> "
    for _, r in ipairs(rows) do
        local col = r.id == currentId and "<RGB:0.4,1,0.4>" or "<RGB:0.7,0.7,0.7>"
        out = out .. string.format(" %s %s <SETX:%d> %s <SETX:%d> %s <SETX:%d> %s <LINE> ", col, r.name, x2, r.dmg, x3, r.rng, x4, r.wear)
    end
    return out
end

function F.onFillTreeMenu(playerNum, context, worldobjects, test)
    local tree = F.treeClicked(worldobjects)
    if not tree then return end
    if test then return true end
    local P = getSpecificPlayer(playerNum)
    local sq = tree:getSquare()
    local woodId = F.treeWood(tree)
    local wood = F.woodName(woodId)
    for _, kind in ipairs({ "bow", "longbow" }) do
        local k = F.STAVE_CUT.kinds[kind]
        -- (the longbow stave only once it's known: no clutter before)
        if not k.recipe or P:isRecipeKnown(k.recipe) then
            local ok, why = F.canCutStave(P, sq:getX(), sq:getY(), sq:getZ(), kind)
            local opt = context:addOption(getText(kind == "bow" and "IGUI_Fletcher_CutBowStave" or "IGUI_Fletcher_CutLongbowStave", wood),
                P, function() F.queueCutStave(P, tree, kind) end)
            local tip = ISWorldObjectContextMenu.addToolTip()
            -- (what each wood does to a bow, this tree's in colour: shown before cutting)
            tip.description = F.woodTableText(ISToolTip.GetFont(), woodId)
            if not ok then
                opt.notAvailable = true
                tip.description = tip.description .. " <RGB:1,0.4,0.4> " .. getText(why, tostring(k.carving))
            end
            opt.toolTip = tip
        end
    end
end

Events.OnFillWorldObjectContextMenu.Add(function(...) if F.onFillTreeMenu then F.onFillTreeMenu(...) end end)

return F
