--***********************************************************************
-- Railroader / RR_SeatingProbe -- does THIS process know our seats? (Task 3.F phase 9-0, 2026-10-15)
--
-- The caboose's chairs and bunk are OUR tiles (rr_caboose_01, tiledef 4817), and where a sitter is
-- drawn on them comes from OUR seating data, common/media/seating.txt, which only
-- zombie.seating.SeatingManager.init() reads -- for every mod in ZomboidFileSystem.getModIDs().
-- The phase-9 audit found that a DEDICATED SERVER calls init() exactly once, at GameServer:601 --
-- BEFORE ServerMods is filled (:646) and before loadMods (:1396) -- so it very likely knows the
-- vanilla seats and not ours, while every client knows both. ISRestAction asks
-- SeatingManager.getTilePositionCount on the server too, so the two ends would disagree about
-- how a man sits. This file does not fix that (phase 9b, if the probe confirms it): it SAYS which
-- seating data this process holds, one line, so the answer comes out of a log instead of a guess.
--
-- line() -> string. Engine calls only through pcall; nothing here writes anything.
-- Printed by RR_ServerCaboose (at OnServerStarted and in /rrdump) and by
-- RR.CabooseFixClient.report() on a client.
--------------------------------------------------------------------------

RR = RR or {}
local P = {}
RR.SeatingProbe = P

P.MOD_ID  = "KentuckyExpress"
P.TILESET = "rr_caboose_01"
P.TILES   = 8          -- rr_caboose_01_0..7: four chair facings, four bunk lengths (row 0)

-- the pure half: the verdict from what was read (harness-tested)
function P.verdict(ids, counts)
    local ours = false
    for _, s in ipairs(ids or {}) do if s == P.MOD_ID then ours = true end end
    local seated, unknown = 0, 0
    for _, n in ipairs(counts or {}) do
        if n == nil or n < 0 then unknown = unknown + 1
        elseif n > 0 then seated = seated + 1 end
    end
    local ok = ours and seated == #(counts or {}) and #(counts or {}) > 0
    return ok, ours, seated, unknown
end

function P.read()
    local SM
    pcall(function() SM = SeatingManager.getInstance() end)
    if not SM then return nil end
    local ids = {}
    pcall(function()
        local l = SM:getModIDs()
        for i = 0, l:size() - 1 do ids[#ids + 1] = tostring(l:get(i)) end
    end)
    local counts = {}
    for col = 0, P.TILES - 1 do
        local n = -1
        pcall(function() n = SM:getTilePositionCount(P.TILESET, col, 0) end)
        counts[#counts + 1] = n
    end
    return ids, counts
end

function P.line()
    local ids, counts = P.read()
    if not ids then return "seating: SeatingManager is not reachable from Lua here" end
    local ok, ours, seated, unknown = P.verdict(ids, counts)
    local parts = {}
    for i, n in ipairs(counts) do parts[i] = tostring(n) end
    return string.format("seating: data from [%s]; %s tiles 0..%d -> positions {%s}; %s",
        table.concat(ids, ", "), P.TILESET, P.TILES - 1, table.concat(parts, " "),
        ok and "OK -- this process knows our seats"
        or (not ours and "OUR seating.txt IS NOT LOADED here -- sitting on the caboose's chairs/bunk will disagree with the clients"
        or string.format("loaded but only %d of %d tiles have seats (%d unreadable)", seated, #counts, unknown)))
end

return P
