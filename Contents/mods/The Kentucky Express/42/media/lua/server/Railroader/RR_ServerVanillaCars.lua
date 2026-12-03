--***********************************************************************
-- Railroader / RR_ServerVanillaCars -- THE MAP'S VANILLA BOXCARS BECOME OURS: the DEDICATED-SERVER binding.
--
-- Step 5e (2026-09-28, ROLLING_STOCK_DESIGN part XII, audit V1-V5, owner's decision 12.4.6: always,
-- as in singleplayer, whichever player comes near). The work is shared/RR_VanillaCarsWork.lua -- the
-- one definition singleplayer runs too (client/RR_VanillaCarsPlace.lua is its other binding). What is
-- this process's own, VP.io:
--   * players -- every player online (a unit near ANY of them is looked at; none may stand in its
--     footprint); fillPlayer -- the nearest one, for the loot a crate rolls (ItemPickerJava runs here);
--   * spawnStanding / join / cuts -- ServerTrain.spawnStanding / joinCuts / cuts (V5): the cut is made
--     from a WORLD point and told to the clients as any cut is (the `cut` packet);
--   * holdContainers -- RR_ServerHold.bagFor: the hold's containers wherever they are, bound if new;
--   * addItem -- AddItem, then sendAddItemToContainer (the object carrying the container was sent
--     to the clients when it was made; what goes in afterwards has to be sent item by item);
--   * tellAdd -- a rail or splice piece put on a square: transmitCompleteItemToClients. The floor
--     needs nothing: IsoGridSquare.addFloor transmits by itself (IsoGridSquare.java:5150). A tile taken
--     off goes by transmitRemoveItemFromSquare, which is server-safe (it is GameServer.RemoveItemFromMap);
--   * doorOpened / changed -- the cut's version bumped and its registry row written, so the doors the
--     census opens reach the clients in the next `cut` packet.
-- The server's frame is 10 Hz (GameServer.java:822), so a look every 10 frames is the once a second
-- singleplayer's 60 ticks are.
--
--   /rrdump      carries a `vanilla cars:` line (converted, skipped, joined, items, lost, pending)
--   RR.VanillaCarsPlace.enabled   live knob (no console on a dedicated server: set it in code)
--***********************************************************************

-- `server/` is loaded in singleplayer too: this binding is the dedicated server's only (the same
-- guard RR_ServerTrain carries word for word)
if isClient() or not isServer() then return end

require("Railroader/RR_VanillaCarsWork")

RR = RR or {}
local VP = RR.VanillaCarsPlace
local SVC = {}
RR.ServerVanillaCars = SVC

local function online()
    local out = {}
    local list = nil
    pcall(function() list = getOnlinePlayers() end)
    for i = 0, (list and list:size() or 0) - 1 do
        local p = list:get(i)
        if p then out[#out + 1] = p end
    end
    return out
end

-- where a unit is: the middle of its span, on its line
local function unitMiddle(u)
    local V, D = RR.VanillaCars, RR.VanillaCarsData
    local lo, hi = V.span(u, D.pitch)
    return V.square(u, (lo + hi) * 0.5, 1)
end

-- the record and index of a car, by its unit table
local function findUnit(cu)
    local ST = RR.ServerTrain
    if not (ST and ST.records) then return nil end
    for _, rec in ipairs(ST.records()) do
        for i, u in ipairs(rec.units or {}) do
            if u == cu then return rec, i end
        end
    end
    return nil
end

VP.CHECK_EVERY = 10
VP.io = {
    blocked = function() return false end,
    players = online,
    fillPlayer = function(u)
        local best, bd = nil, nil
        local ok, mx, my = pcall(unitMiddle, u)
        for _, p in ipairs(online()) do
            local d = ok and ((p:getX() - mx) ^ 2 + (p:getY() - my) ^ 2) or 0
            if not bd or d < bd then best, bd = p, d end
        end
        return best
    end,
    spawnStanding = function(spec) return RR.ServerTrain.spawnStanding(spec, "a vanilla boxcar replaced") end,
    join = function(front, back) return RR.ServerTrain.joinCuts(front, back) end,
    coupleInto = function(e, c, atNose) return RR.ServerTrain.coupleInto(e, c, atNose) end,
    cuts = function() return (RR.ServerTrain and RR.ServerTrain.cuts) or {} end,
    holdContainers = function(cu)
        local rec, i = findUnit(cu)
        if not (rec and RR.ServerHold and RR.ServerHold.bagFor) then return nil end
        return RR.ServerHold.bagFor(rec, i, cu)
    end,
    addItem = function(c, it)
        c:AddItem(it)
        pcall(function() sendAddItemToContainer(c, it) end)
    end,
    tellAdd = function(o) pcall(function() o:transmitCompleteItemToClients() end) end,
    -- the squares just cleared, to every client (owner, on the testbed 2026-10-16: a vanilla car's wall
    -- stayed on HIS screen only -- the removal goes BY INDEX, his square's list was shorter, and the
    -- engine dropped it as "index is invalid"; a relog showed it gone). A client heals what is left
    -- (client/RR_VanillaCarsPlace, `vcclear`).
    cleared = function(touched)
        local s = {}
        for _, sq in ipairs(touched) do
            local okx, x, y = pcall(function() return sq:getX(), sq:getY() end)
            if okx and x then s[#s + 1] = x; s[#s + 1] = y end
        end
        if #s > 0 then
            pcall(function() sendServerCommand("RailroaderMP", "vcclear", { s = s }) end)
            SVC.clearsSent = (SVC.clearsSent or 0) + 1
        end
    end,
    doorOpened = function() end,
    changed = function(c)
        if not (c and RR.ServerTrain) then return end
        if RR.ServerTrain.persistCut then pcall(RR.ServerTrain.persistCut, c) end
        if RR.ServerTrain.cutChanged then pcall(RR.ServerTrain.cutChanged, c) end
    end,
}

-- dumpLine(): for /rrdump
function SVC.dumpLine()
    local s = VP.stats
    local st = VP.state() or {}
    local done, skipped, partial, pending = 0, 0, 0, 0
    for _, u in ipairs((RR.VanillaCarsData and RR.VanillaCarsData.units) or {}) do
        local v = st[u.id]
        if v == "done" then done = done + 1 elseif v == "skipped" then skipped = skipped + 1
        elseif v == "partial" then partial = partial + 1 else pending = pending + 1 end
    end
    return string.format("vanilla cars (5e): enabled=%s -- units done %d, partial %d, skipped %d, pending %d; "
        .. "this session: converted %d, joined %d, items %d, lost %d, tiles cleared %d, floors laid %d, spliced %d",
        tostring(VP.enabled), done, partial, skipped, pending, s.converted, s.joined, s.items, s.lost,
        s.cleared, s.laid, s.spliced) .. string.format("; cleared squares told to clients %d time(s)", SVC.clearsSent or 0)
end

Events.OnTick.Add(RR.Prof and RR.Prof.wrap("VanillaCars.onTick", VP.onTick) or VP.onTick)
-- through the one dispatcher (RR_EventGate, 2026-11-04): the census stands on the rails, i.e. in the corridor
do
    local fn = RR.Prof and RR.Prof.wrap("VanillaCars.onLoadSquare", VP.onLoadSquare) or VP.onLoadSquare
    if RR.EventGate and RR.EventGate.onSquare then RR.EventGate.onSquare("ServerVanillaCars", fn)
    else Events.LoadGridsquare.Add(fn) end
end
print("[Railroader] RR_ServerVanillaCars.lua: loaded OK (the vanilla-boxcar replacement, bound for a dedicated server)")

return SVC
