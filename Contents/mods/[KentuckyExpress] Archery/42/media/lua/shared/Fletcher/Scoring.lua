--[[
    Fletcher: scored targets and the club board.

    An arrow in an Archery Target's face scores by its ring, 1 (the outer white) to 10 (the gold's centre), as a club's
    ten-ring face (bow_models.py p_rings); straw outside the face, or an arrow in through the bale's side, scores 0.
    Ten arrows at the same target make a round (out of 100). A round's total is the archer's best if it beats it
    (player md fl_bestRound) and goes up on a Club Board standing within F.ROUND.boardR tiles of the target (its top
    F.ROUND.boardMax, in the board item's md fl_scores = { { n = name, s = score, d = day }, ... }, best first).
    Decided where shots are (single player, or the server: the archer's game is told, NetFlight.lua "score").

    Events.OnFletcherRound(shooter, total, info): a round finished; info = { scores = { ... }, x, y, z (the target's
    square), best (the archer's best now), newBest, board (true: posted on a club board) }.
    OnFletcherShot's info.score: a practice shot's ring (0 to 10).
]]
require "Fletcher/Core"
local F = Fletcher

F.CLUB_BOARD_ITEM = "Fletcher.ClubBoard"
-- the face, as drawn (bow_models.py target_model: a disc of radius 0.4 x the bale's 0.6 height, its centre at 0.52 of
-- it), in the units of Projectile.lua F.TARGET: across in tiles (x the block's 0.7), up in shot heights (top 0.75)
F.FACE = { r = 0.24 * 0.7, hc = 0.75 * 0.52, rv = 0.75 * 0.4, depth = 0.32, edge = 0.03 }
F.ROUND = { arrows = 10, idleMs = 180000, boardR = 20, boardMax = 10 }
F.rounds = F.rounds or {}

if LuaEventManager and not F.roundEventAdded then
    F.roundEventAdded = true
    LuaEventManager.AddEvent("OnFletcherRound")
end

--- The ring an arrow entering a target's footprint at (x, y), at height h, scores: 0 to 10
function F.targetScore(wo, x, y, h)
    local sq = wo and wo:getSquare()
    local it = wo and wo:getItem()
    if not (sq and it and x and y and h) then return 0 end
    local a = math.rad(it:getWorldZRotation() - 90)               -- (the model's +Z, a face: Projectile.lua)
    local ezx, ezy, exx, exy = math.cos(a), math.sin(a), -math.sin(a), math.cos(a)
    local dx, dy = x - (sq:getX() + wo:getOffX()), y - (sq:getY() + wo:getOffY())
    local u, v = dx * exx + dy * exy, dx * ezx + dy * ezy
    if math.abs(v) < F.FACE.depth / 2 - F.FACE.edge then return 0 end   -- (in through a side: straw)
    local rn = math.sqrt((u / F.FACE.r) ^ 2 + ((h - F.FACE.hc) / F.FACE.rv) ^ 2)
    if rn >= 1 then return 0 end
    return 10 - math.floor(rn * 10)
end

-- ------------------------------------------------------------------------------------------- the club board
--- The club board standing nearest (x, y, z) within r tiles (a world object), or nil
function F.clubBoardNear(x, y, z, r)
    r = r or F.ROUND.boardR
    local cell, best, bestD = getCell(), nil, nil
    local cx, cy = math.floor(x), math.floor(y)
    for dx = -r, r do for dy = -r, r do
        local sq = cell:getGridSquare(cx + dx, cy + dy, z or 0)
        local w = sq and sq:getWorldObjects()
        for i = 0, (w and w:size() or 0) - 1 do
            local wo = w:get(i)
            local it = wo:getItem()
            if it and it:getFullType() == F.CLUB_BOARD_ITEM then
                local d = dx * dx + dy * dy
                if not bestD or d < bestD then best, bestD = wo, d end
            end
        end
    end end
    return best
end

local function boardItem(board)
    if not board then return nil end
    if board.getItem then return board:getItem() end                -- (a world object)
    return board
end

--- A board's scores, best first: { { n = name, s = score, d = day }, ... }
function F.boardScores(board)
    local it = boardItem(board)
    local md = it and it:getModData()
    return md and md.fl_scores or {}
end

--- Put a score up on a board (a world object or the item): kept if it's among the best F.ROUND.boardMax. Returns
--- its place (1 = top), or nil
function F.postScore(board, name, score, day)
    local it = boardItem(board)
    if not (it and it.getFullType and it:getFullType() == F.CLUB_BOARD_ITEM and tonumber(score)) then return nil end
    local md = it:getModData()
    local list = md.fl_scores or {}
    day = day or math.floor(getGameTime():getWorldAgeHours() / 24) + 1
    local entry = { n = tostring(name or "?"), s = math.floor(tonumber(score)), d = day }
    table.insert(list, entry)
    table.sort(list, function(a, b) if a.s ~= b.s then return a.s > b.s end return (a.d or 0) < (b.d or 0) end)
    while #list > F.ROUND.boardMax do table.remove(list) end
    md.fl_scores = list
    local place
    for i, e in ipairs(list) do if e == entry then place = i end end
    -- (a server: the players near it are sent the board, NetFlight.lua "board")
    local wo = board.getItem and board or it:getWorldItem()
    local sq = wo and wo:getSquare()
    if isServer() and sq and F.sendNear then
        F.sendNear("board", { x = sq:getX(), y = sq:getY(), z = sq:getZ(), id = it:getID(), scores = list }, sq:getX(), sq:getY())
    end
    return place
end

--- (client) a board's scores from the server: on the item lying on that square
function F.netBoard(m)
    local sq = getCell():getGridSquare(tonumber(m.x) or 0, tonumber(m.y) or 0, tonumber(m.z) or 0)
    local w = sq and sq:getWorldObjects()
    for i = 0, (w and w:size() or 0) - 1 do
        local it = w:get(i):getItem()
        if it and it:getFullType() == F.CLUB_BOARD_ITEM and (m.id == nil or it:getID() == m.id) then
            it:getModData().fl_scores = type(m.scores) == "table" and m.scores or {}
        end
    end
end

-- ------------------------------------------------------------------------------------------------ rounds
--- The archer's best round so far (nil: none)
function F.bestRound(character)
    return character and character.getModData and character:getModData().fl_bestRound or nil
end

local function copyList(t) local o = {} for i, v in ipairs(t) do o[i] = v end return o end

--- A practice arrow's score: added to the archer's round at that target (x, y, z: the target's square)
function F.noteScore(shooter, score, x, y, z)
    if not (shooter and shooter.getModData and x and y) then return nil end
    score = math.max(0, math.min(10, math.floor(tonumber(score) or 0)))
    z = z or 0
    local key = math.floor(x) .. "," .. math.floor(y) .. "," .. math.floor(z)
    local now = getTimestampMs()
    local r = F.rounds[shooter]
    if not r or r.key ~= key or now - r.t > F.ROUND.idleMs then
        r = { key = key, n = 0, total = 0, scores = {} }
        F.rounds[shooter] = r
    end
    r.n, r.total, r.t = r.n + 1, r.total + score, now
    r.scores[r.n] = score
    local msg = { score = score, n = r.n, total = r.total }
    if r.n >= F.ROUND.arrows then
        F.rounds[shooter] = nil
        local md = shooter:getModData()
        local newBest = md.fl_bestRound == nil or r.total > md.fl_bestRound
        if newBest then md.fl_bestRound = r.total end
        local board = F.clubBoardNear(x, y, z, F.ROUND.boardR)
        local place = board and F.postScore(board, F.signature and F.signature(shooter) or shooter:getUsername(), r.total)
        msg.round, msg.best, msg.newBest, msg.place = true, md.fl_bestRound, newBest or nil, place
        F.emit("OnFletcherRound", shooter, r.total, { scores = copyList(r.scores), x = math.floor(x), y = math.floor(y),
            z = math.floor(z), best = md.fl_bestRound, newBest = newBest, board = board ~= nil })
    end
    if isServer() then sendServerCommand(shooter, "Fletcher", "score", msg)
    elseif F.showScore then F.showScore(shooter, msg) end
    return r
end

--- (client) what the archer sees: the ring, and at a round's end its total
function F.showScore(P, m)
    if not (P and P.setHaloNote and m) then return end
    local text
    if m.round then
        text = getText(m.newBest and "IGUI_Fletcher_ScoreRoundBest" or "IGUI_Fletcher_ScoreRound", tostring(m.total))
        if m.place then text = text .. " " .. getText("IGUI_Fletcher_ScoreBoard", tostring(m.place)) end
    elseif (m.score or 0) <= 0 then
        text = getText("IGUI_Fletcher_ScoreStraw", tostring(m.n), tostring(m.total))
    else
        text = getText("IGUI_Fletcher_ScoreArrow", tostring(m.score), tostring(m.n), tostring(m.total))
    end
    local g = m.round and 220 or ((m.score or 0) >= 9 and 220 or 200)
    P:setHaloNote(text, 230, g, 140, m.round and 500 or 250)
end

return F
