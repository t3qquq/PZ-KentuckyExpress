--[[
    Fletcher: reading a club board (shared/Fletcher/Scoring.lua). Right-click a Club Board standing in the world:
    Read the Club Board shows its best rounds, best first, and your own best round.
]]
require "Fletcher/Core"
require "Fletcher/Scoring"
require "ISUI/ISModalRichText"
local F = Fletcher

--- The club board among the clicked objects' squares (a world object), or nil
function F.clubBoardClicked(worldobjects)
    for _, o in ipairs(worldobjects or {}) do
        local sq = o.getSquare and o:getSquare()
        local w = sq and sq:getWorldObjects()
        for i = 0, (w and w:size() or 0) - 1 do
            local it = w:get(i):getItem()
            if it and it:getFullType() == F.CLUB_BOARD_ITEM then return w:get(i) end
        end
    end
    return nil
end

--- The board's text (rich text)
function F.clubBoardText(board, P)
    local lines = { " <CENTRE> <SIZE:large> " .. getText("IGUI_Fletcher_ClubBoardTitle") .. " <LINE> <SIZE:medium> <LEFT> <LINE> " }
    local scores = F.boardScores(board)
    if #scores == 0 then
        lines[#lines + 1] = getText("IGUI_Fletcher_ClubBoardEmpty") .. " <LINE> "
    else
        for i, e in ipairs(scores) do
            lines[#lines + 1] = getText("IGUI_Fletcher_ClubBoardRow", tostring(i), tostring(e.n), tostring(e.s), tostring(e.d or "?")) .. " <LINE> "
        end
    end
    local best = F.bestRound(P)
    if best then lines[#lines + 1] = " <LINE> " .. getText("IGUI_Fletcher_ClubBoardYours", tostring(best)) end
    return table.concat(lines)
end

function F.readClubBoard(P, board)
    local w, h = 420, 360
    local ui = ISModalRichText:new(getCore():getScreenWidth() / 2 - w / 2, getCore():getScreenHeight() / 2 - h / 2, w, h,
        F.clubBoardText(board, P), false)
    ui:initialise()
    ui:addToUIManager()
    F.clubBoardUI = ui
    return ui
end

Events.OnFillWorldObjectContextMenu.Add(function(playerNum, context, worldobjects, test)
    local board = F.clubBoardClicked(worldobjects)
    if not board then return end
    if test then return true end
    local P = getSpecificPlayer(playerNum)
    context:addOption(getText("IGUI_Fletcher_ReadClubBoard"), P, function() F.readClubBoard(P, board) end)
end)

return F
