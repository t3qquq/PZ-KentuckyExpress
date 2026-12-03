--***********************************************************************
-- Railroader / RR_APIServer  --  the SERVER half of the public surface (RR_API).
--
-- The twin of client/Railroader/RR_APIClient.lua, and deliberately the same twenty
-- lines of binding with a different list behind them. Every rule is in
-- shared/Railroader/RR_API.lua and is called from both files: THE ADAPTER
-- DUPLICATES, THE RULE DOES NOT.
--
-- WHY A SERVER HALF AT ALL, when the mod that prompted this API is client-side.
-- Because the pose field has a THIRD name here. RR_ServerTrain stores it as
-- `e.pose`, which occurs in neither client file, and `RR.ServerTrain.active` is a
-- different table from `RR.TrainEntity.active` -- the client one does not exist in
-- this process. So a server-side companion mod (a gate, a signal, a dispatcher's
-- panel -- anything that wants to be authoritative rather than decorative) has no
-- route in at all without this, and would end up pinned to `RR.ServerTrain.active`:
-- the same defect the whole exercise is about, on the other side of the wire.
--
-- THE SAME GUARD AS RR_ServerTrain, WORD FOR WORD, AND THE REASON MATTERS.
-- Project Zomboid loads media/lua/server/ in SINGLEPLAYER as well as on a server
-- (that is how RR_Distributions reaches solo loot), and in solo `isClient()` and
-- `isServer()` are BOTH false. Without `not isServer()` this file would run in solo
-- beside RR_APIClient and race it for RR_API's single source slot -- and it would
-- bind a list (`RR.ServerTrain.active`) that is nil there, because RR_ServerTrain
-- stands itself down on this exact line. RR_API refuses a second bind and says so
-- loudly rather than silently answering from the wrong list; this guard is what
-- means it never has to.
--***********************************************************************

if isClient() or not isServer() then return end

-- After the guard, on purpose: the line is itself the proof the guard opened.
print("[Railroader] RR_APIServer.lua: loading... (public API, server authority)")

require("Railroader/RR_API")

RR = RR or {}

local APIServer = {}

--------------------------------------------------------------------------
-- The record list, resolved per call rather than captured: RR_ServerTrain rebuilds
-- `active` on OnServerStarted / reacquire, so a captured reference would be last
-- session's table.
--------------------------------------------------------------------------
local function listFn()
    local S = RR.ServerTrain
    return (S and S.active) or nil
end

--------------------------------------------------------------------------
-- Render size, cached on the record once (a Java call behind a pcall closure). Same
-- field name as the client adapter uses -- the records are different objects in
-- different processes, so there is no collision, and one name is one fact.
--------------------------------------------------------------------------
local function sizeFn(rec)
    if not rec then return 0.7 end
    if rec._apiSize then return rec._apiSize end
    local size = 0.7
    if rec.animal then
        pcall(function() size = rec.animal:getAnimalSize() end)
    end
    rec._apiSize = size
    return size
end

-- SEATS (2026-10-08): the server owns every seat, so the two RR.API actions are answered
-- here and nowhere else in multiplayer. The record's own fields (driver / passengers by
-- online id) are what RR_API's default seat reading uses, so no seatOf is supplied.
local function passengerSeatsFn(rec)
    local S = RR.ServerTrain
    return S and S.MAX_PASSENGERS or nil
end

local function assignFn(rec, player, role, seatIndex)
    local S = RR.ServerTrain
    if not (S and S.apiAssign) then return nil, "failed" end
    return S.apiAssign(rec, player, role, seatIndex)
end

local function releaseFn(rec, player)
    local S = RR.ServerTrain
    if not (S and S.apiRelease) then return nil, "failed" end
    return S.apiRelease(rec, player)
end

-- A PLAYER'S REQUESTS (2026-10-19, PUBLIC_API 3.10): the `board` and `switch` commands'
-- own rules, through the same two functions the commands call (ServerTrain.boardRequest /
-- throwSwitch), with the API's reason words in place of a reject packet.
local function boardFn(rec, player, role)
    local S = RR.ServerTrain
    if not (S and S.apiBoard) then return nil, "failed" end
    return S.apiBoard(rec, player, role)
end

local function throwSwitchFn(netId, switchId, state, player)
    local S = RR.ServerTrain
    if not (S and S.apiThrowSwitch) then return nil, "failed" end
    return S.apiThrowSwitch(netId, switchId, state, player)
end

APIServer.source = {
    mode = "server",
    list = listFn,
    size = sizeFn,
    passengerSeats = passengerSeatsFn,
    assign = assignFn,
    release = releaseFn,
    board = boardFn,
    throwSwitch = throwSwitchFn,
    -- standing cuts (RR.API.cuts / units / unitOf), read at call time
    cuts = function() return RR.ServerTrain and RR.ServerTrain.cuts end,
}

RR.API.bind(APIServer.source)

--------------------------------------------------------------------------
-- THE TWO EVENTS, ON THE SERVER TOO (2026-10-19). Until now only the client adapter fired
-- `OnRailroaderTrainUpdate`, so a mod whose logic runs where Mano's does -- on the server,
-- `isClient() == false` -- had the pull calls and no event at all. Both are fired here now,
-- once per locomotive per SERVER FRAME (a dedicated server runs its update frame at 10 Hz,
-- GameServer.java:822; several sim steps may have run inside it, and the node event reports
-- every node they crossed, in order):
--
--   Events.OnRailroaderTrainUpdate(train)          -- a 3.2 view, the reused table
--   Events.OnRailroaderNodePassed(train, node, dir) -- PUBLIC_API 3.11; rule RR.API.nodesPassed
--
-- `LuaEventManager.AddEvent` / `triggerEvent` are LuaManager globals and exist in every
-- process (hard rule 1: read in the decompile, LuaManager.java:5171-5190, four arities).
--
-- REGISTERED FROM OnServerStarted, NOT AT FILE LOAD -- the client adapter's lesson in this
-- process: handlers fire in registration order, this file sorts before RR_ServerTrain, whose
-- Events.OnTick.Add is at file scope, so an Add here at load would run BEFORE the frame's
-- simulation and hand every subscriber the previous frame's mileage. OnServerStarted runs
-- after every file has loaded, so the Add lands behind the simulation's.
--------------------------------------------------------------------------
APIServer.EVENT           = true
APIServer.EVENT_NAME      = "OnRailroaderTrainUpdate"
APIServer.NODE_EVENT_NAME = "OnRailroaderNodePassed"
pcall(function() LuaEventManager.AddEvent(APIServer.EVENT_NAME) end)
pcall(function() LuaEventManager.AddEvent(APIServer.NODE_EVENT_NAME) end)

local eventScratch = {}
local nodeScratch  = {}

local function onTick()
    -- the last-known registry (RR.API.noteUnits): singleplayer and the server write it, a
    -- connected client never does (noteUnits says so itself); not gated on EVENT
    APIServer.noteTick = (APIServer.noteTick or 0) + 1
    if APIServer.noteTick >= (RR.API.NOTE_EVERY or 15) then
        APIServer.noteTick = 0
        pcall(RR.API.noteUnits)
    end
    if not APIServer.EVENT then return end
    local list = listFn()
    if not list then return end
    for i = 1, #list do
        local rec = list[i]
        if type(rec) == "table" then
            local view = RR.API.view(rec, sizeFn(rec), eventScratch)
            if view then
                pcall(triggerEvent, APIServer.EVENT_NAME, view)
                local n, dir = RR.API.nodesPassed(rec, nodeScratch)
                for k = 1, n do
                    pcall(triggerEvent, APIServer.NODE_EVENT_NAME, view, nodeScratch[k], dir)
                end
            end
        end
    end
end

local tickRegistered = false
local function registerTick()
    if tickRegistered then return end
    tickRegistered = true
    Events.OnTick.Add(onTick)
end

Events.OnServerStarted.Add(function()
    registerTick()
end)

--------------------------------------------------------------------------
-- report() -- printed into the SERVER log, where the answer is needed: a dedicated
-- server has no console a player can reach, so this is what an admin diffs against a
-- client's own `RR.APIClient.report()` when the two disagree about where a train is.
--
-- Deliberately NOT in `RR.Report.SECTIONS`: that registry runs in the client process
-- (RR_Report is a client file) and `server/RR_ServerLocker.report()` is already out
-- of its scope for the same reason.
--------------------------------------------------------------------------
function APIServer.report()
    print("[Railroader] --- public API (RR.API, server) ---")
    print(string.format("  VERSION=%d  mode=%s  bound=%s  events=%s (%s, %s; tick %s)",
        RR.API.VERSION, tostring(RR.API.mode()), tostring(RR.API.available()),
        tostring(APIServer.EVENT), APIServer.EVENT_NAME, APIServer.NODE_EVENT_NAME,
        tickRegistered and "registered" or "NOT registered -- OnServerStarted has not run"))
    print("  " .. RR.API.registryLine())
    local list = listFn()
    if not list then
        print("  RR.ServerTrain.active is not there -- no source list in this process.")
        return
    end
    local trains = RR.API.trains()
    print("  " .. tostring(#list) .. " record(s), " .. tostring(#trains) .. " view(s)")
    for i = 1, #trains do
        local t = trains[i]
        print(string.format(
            "  [%d] id=%s route=%s d=%.2f v=%+.2f m/s half=%.2f derailed=%s pose<-%s",
            i, tostring(t.id), tostring(t.routeId), t.distance or 0, t.speed or 0,
            t.halfLength or 0, tostring(t.derailed), tostring(t.poseField)))
        local nn, why = RR.API.nextNode(t.id, { maxDist = APIServer.REPORT_LOOKAHEAD })
        if nn then
            print(string.format("       next node: #%d '%s' %.1f tiles ahead (dir %+d)"
                .. " tags: name=%s open=%s switch=%s",
                nn.index, tostring(nn.name), nn.ahead or 0, nn.dir or 0,
                tostring(nn.tags.name), tostring(nn.tags.open), tostring(nn.tags.switch)))
        else
            print("       next node: none within " .. tostring(APIServer.REPORT_LOOKAHEAD)
                .. " tiles (" .. tostring(why) .. ")")
        end
    end
end

-- How far report() looks for the next node. A report line, not a contract.
APIServer.REPORT_LOOKAHEAD = 300

RR.APIServer = APIServer
print("[Railroader] RR_APIServer.lua: loaded OK")
return APIServer
