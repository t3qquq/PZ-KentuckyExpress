--***********************************************************************
-- Railroader / RR_ServerCarFloor -- a car's floor under foot, the server half (2026-09-27).
-- The rule and why it needs an object: shared/Railroader/RR_CarFloor.lua.
--
-- A square's objects are addressed BY INDEX on the wire, so the markers are laid HERE, as real
-- objects every client is told about (transmitCompleteItemToClients, appended at the end of the
-- square's list on both ends), and lifted here (the clients told FIRST, by index, then removed --
-- RR_ServerHold's order). Each client hides them on arrival (RR_CarFloorClient.onObjectAdded).
-- The walkers are the players online over a standing car's deck, found by the same
-- RR_CarFloor.deckOf the singleplayer client asks. (A boarding zombie is singleplayer-only.)
-- Ghosts -- a marker a crash left in the save -- are removed when their square loads.
--------------------------------------------------------------------------

if isClient() or not isServer() then return end

require("Railroader/RR_CarFloor")
require("Railroader/RR_CarInterior")
require("Railroader/RR_Body")

RR = RR or {}
if not (RR and RR.WorldObj) then require("Railroader/RR_WorldObj") end   -- stale-handle-safe removal
local S = {}
RR.ServerCarFloor = S

local F = RR.CarFloor

S.have = {}
S.laid, S.lifted, S.ghosts = 0, 0, 0

local ghostQ = {}
local recs = {}
local wanted = {}
local adds, drops = {}, {}

-- hasModData() first, no closure (run 4 #12): this runs on every object of every square the server
-- loads, and getModData() CREATES a table on an object that has none (RR_ServerSightWall's note).
local function tagOfObj(o, tag)
    if not o:hasModData() then return nil end
    return o:getModData()[tag]
end

local function tagged(o)
    local ok, v = pcall(tagOfObj, o, F.TAG)
    return ok and v == true
end

local function lift(k)
    local h = S.have[k]
    S.have[k] = nil
    -- a handle whose chunk unloaded is a pooled object -- somebody's floor by now (RR_WorldObj):
    -- neither the clients (BY INDEX) nor this square may be told to drop it
    if h and h.obj and h.sq and RR.WorldObj.alive(h.sq, h.obj) then
        pcall(function() h.sq:transmitRemoveItemFromSquareOnClients(h.obj) end)   -- by index: tell first
        if RR.WorldObj.remove(h.sq, h.obj) then S.lifted = S.lifted + 1 end
    end
end

local function lay(k, w)
    local sq = getCell() and getCell():getGridSquare(w.x, w.y, w.z)
    if not sq then return end
    local o = IsoObject.new(sq, w.sprite, w.sprite)          -- THREE arguments (hard rule 1)
    o:getModData()[F.TAG] = true
    sq:AddTileObject(o)
    pcall(function() o:transmitCompleteItemToClients() end)
    S.have[k] = { seen = S.now, sprite = w.sprite, obj = o, sq = sq }
    S.laid = S.laid + 1
end

S.now = 0

function S.tick()
    for i = #ghostQ, 1, -1 do
        local g = ghostQ[i]; ghostQ[i] = nil
        local owned = false
        for _, h in pairs(S.have) do if h.obj == g.o then owned = true break end end
        if not owned and RR.WorldObj.alive(g.sq, g.o) then
            pcall(function() g.sq:transmitRemoveItemFromSquareOnClients(g.o) end)
            if RR.WorldObj.remove(g.sq, g.o) then S.ghosts = S.ghosts + 1 end
        end
    end
    S.now = getTimestampMs() / 1000
    for k in pairs(wanted) do wanted[k] = nil end
    if F.enabled then
        if RR.Body and RR.Body.records then RR.Body.records(recs) end
        local list = #recs > 0 and getOnlinePlayers and getOnlinePlayers()
        if list then
            for i = 0, list:size() - 1 do
                local p = list:get(i)
                local ok, x, y, z = pcall(function() return p:getX(), p:getY(), p:getZ() end)
                -- phase 9-0: his height is a BYTE on the wire -- a man the server has latched on a car
                -- (RR_ServerTrain.deckHold, by his client's claim) stands at the height it holds
                local d = ok and RR.ServerTrain and RR.ServerTrain.onDeck and RR.ServerTrain.onDeck(p)
                if d and d.z then z = d.z end
                if ok then F.want(recs, x, y, z, wanted) end
            end
        end
        -- Task 3.H W7b: her walkways in steel under the men walking on her (RR_ServerLocoWalk)
        if RR.ServerLocoWalk and RR.ServerLocoWalk.floorWant then pcall(RR.ServerLocoWalk.floorWant, F, wanted) end
    end
    for k = #adds, 1, -1 do adds[k] = nil end
    for k = #drops, 1, -1 do drops[k] = nil end
    if F.enabled then
        F.reconcile(S.have, wanted, S.now, adds, drops)
    else
        for k in pairs(S.have) do drops[#drops + 1] = k end
    end
    for _, k in ipairs(drops) do lift(k) end
    for _, k in ipairs(adds) do lay(k, wanted[k]) end
end

function S.onLoadSquare(sq)
    -- only the square's objects WITH modData -- one walk shared by every handler (RR_WorldObj, #12)
    for _, o in ipairs(RR.WorldObj.modObjects(sq)) do
        if tagged(o) then ghostQ[#ghostQ + 1] = { sq = sq, o = o } end
    end
end

function S.dumpLine()          -- a line of /rrdump
    local n = 0
    for _ in pairs(S.have) do n = n + 1 end
    return string.format("car floor: enabled=%s sprites=%s markers=%d laid=%d lifted=%d ghosts=%d",
        tostring(F.enabled), F.spriteMode(), n, S.laid, S.lifted, S.ghosts)
end

Events.OnTick.Add(RR.Prof and RR.Prof.wrap("CarFloor.tick", S.tick) or S.tick)
-- through the one dispatcher (RR_EventGate, 2026-11-04): the railway corridor, and modData objects only
do
    local fn = RR.Prof and RR.Prof.wrap("CarFloor.onLoadSquare", S.onLoadSquare) or S.onLoadSquare
    if RR.EventGate and RR.EventGate.onSquare then RR.EventGate.onSquare("ServerCarFloor", fn, { modOnly = true })
    else Events.LoadGridsquare.Add(fn) end
end

print("[Railroader] RR_ServerCarFloor.lua: loaded OK (a car's floor under foot, server)")

return S
