--***********************************************************************
-- Railroader / RR_APIClient  --  the CLIENT half of the public surface (RR_API).
--
-- This file is an ADAPTER and nothing else. Every rule -- which pose field to read,
-- what "speed" means, how a world point becomes a route distance, what "approaching"
-- is -- lives once, in shared/Railroader/RR_API.lua, and is called from here and
-- from server/Railroader/RR_APIServer.lua. That is the shape this project has now
-- used four times (RR_Calib, RR_Wreck.derailPose, RR_Engine.startAdvance, and this):
-- THE ADAPTER DUPLICATES, THE RULE DOES NOT. A second copy of "which field holds the
-- pose" is the exact defect the public API exists to remove from other people's mods,
-- and writing one here would be the same mistake one level down.
--
-- WHAT IT BINDS. `RR.TrainEntity.active` -- the one list of locomotive records in
-- this process, in BOTH singleplayer and multiplayer. That is worth stating because
-- it is not obvious: on a connected client the records are created and driven by
-- RR_MPClient, but RR_MPClient appends them to `RR.TrainEntity.active` too
-- (`T.active[#T.active + 1] = e`), so there is one list and two writers. What differs
-- between the modes is the FIELD NAMES on those records, which is RR_API's whole job.
--
-- NOT GATED ON `RR_MP`, DELIBERATELY, and this is the one place that rule is worth
-- spelling out because every other client file of ours does gate. `RR.MP.blocked()`
-- exists to stop us SIMULATING without authority -- spawning, moving, killing,
-- writing modData. Reading a list and doing arithmetic on it has no authority to
-- abuse, and a connected client is precisely where a consumer needs the answer:
-- that is where the field names diverge, and the shipped consumer already respects
-- `RR.MP.blocked()` for its own effects. Gating here would make the API answer
-- "nothing" on the machine it was written for.
--
-- NOT GATED ON `RR.Debug` either: a read is not a tool.
--
-- LOAD ORDER. This file only needs `RR.API` to exist, and shared/ loads before
-- client/, so the bind cannot lose a race. `RR.TrainEntity` is looked up LAZILY,
-- inside the list function, so it does not matter which of the two client files the
-- game reaches first.
--***********************************************************************

print("[Railroader] RR_APIClient.lua: loading...")

require("Railroader/RR_API")

RR = RR or {}

local APIClient = {}

-- The per-locomotive tick event (docs/PUBLIC_API.md). Live-tunable: `false` stops it
-- being fired at all, which is the A/B for anyone measuring its cost.
APIClient.EVENT      = true
APIClient.EVENT_NAME = "OnRailroaderTrainUpdate"
-- The second event (PUBLIC_API 3.11, 2026-10-19): fn(train, node, dir), once per node whose
-- mileage the train reached or crossed this tick. The rule is RR.API.nodesPassed; this file
-- only fires what it answers.
APIClient.NODE_EVENT_NAME = "OnRailroaderNodePassed"

--------------------------------------------------------------------------
-- The record list. Resolved on every call rather than captured once: the table
-- `RR.TrainEntity.active` is REPLACED wholesale on a world reload
-- (`TrainEntity.active = {}` in RR_TrainEntity's teardown), so a captured reference
-- would be a corpse pointing at the previous session's list -- the same rule the cab
-- locker had to learn about Java handles, one level up.
--------------------------------------------------------------------------
local function listFn()
    local T = RR.TrainEntity
    return (T and T.active) or nil
end

--------------------------------------------------------------------------
-- The render size of one locomotive, for the hull half-length.
--
-- `getAnimalSize()` is a Java call, so it is asked ONCE per record and cached on the
-- record, exactly as RR_ParkedWall caches `_wallSize` and RR_CabClimate caches
-- `_cabSize` -- an animal cannot change size under us. Our own field name, not
-- theirs: two consumers sharing one cache field is how a lifetime bug gets written.
-- The pcall closure is paid once per locomotive per session, never per tick.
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

--------------------------------------------------------------------------
-- mode(): which of the three processes this is, in the API's own words.
--
-- The discriminator is `RR.MP`'s, not a fresh one: `RR.MP.blocked()` is true exactly
-- on a CONNECTED client (the co-op host runs the singleplayer path -- see RR_MP's
-- header for the CoopServer:isRunning() reasoning, which took a decompile to get
-- right and must not be re-derived here). A co-op host therefore reports
-- "singleplayer", which is the truth about his records: they are RR_TrainEntity's,
-- with `lastPose`, not RR_MPClient's.
--------------------------------------------------------------------------
local function modeFn()
    if RR.MP and RR.MP.blocked then
        local okBlocked, blocked = pcall(RR.MP.blocked)
        if okBlocked and blocked then return "client" end
    end
    return "singleplayer"
end

--------------------------------------------------------------------------
-- The bind. One descriptor, held so `mode` can be refreshed without re-binding
-- (RR_API refuses a second bind on purpose).
--------------------------------------------------------------------------
--------------------------------------------------------------------------
-- SEATS (2026-10-08, RR_API's "SEATS AND GEOMETRY" block). This adapter serves two
-- processes and they hold seats differently:
--   * a CONNECTED CLIENT holds the server's fields off the wire (driver / passengers by
--     online id) -- RR_API's default reads them, and the two actions are refused here:
--     the server owns every seat, and RR_APIServer is where they are answered;
--   * SINGLEPLAYER has ONE seat and one rider: RR.Ride.current. No online ids at all.
--------------------------------------------------------------------------
local function connected() return RR.MPClient ~= nil end

local function localPlayer(player)
    local p = getPlayer and getPlayer()
    return p ~= nil and player == p
end

-- The animal id. A networked record already carries it as `id`; this answers for a
-- singleplayer record, cached because it is asked for every train every tick.
local function idFn(rec)
    if rec._apiId ~= nil then return rec._apiId end
    local id
    if rec.animal then pcall(function() id = rec.animal:getAnimalID() end) end
    rec._apiId = id
    return id
end

local function seatFn(rec, player)
    if connected() then
        local oid
        pcall(function() oid = player:getOnlineID() end)
        if oid == nil then return nil end
        if rec.driver ~= nil and rec.driver == oid then return "driver", 0 end
        local p = rec.passengers and rec.passengers[oid]
        if p ~= nil then return "passenger", tonumber(p) end
        return nil
    end
    if RR.Ride and RR.Ride.current == rec and localPlayer(player) then
        return "driver", 0
    end
    return nil
end

local function passengerSeatsFn(rec)
    if connected() then return nil end      -- RR_API's default: the server's seat table
    return 0                                -- singleplayer: the driver's seat and no other
end

local function seatPosition(rec, k)
    local pose = RR.API.logicPoseOf(rec)
    if not (pose and RR.Body and RR.Body.seatWorld) then return nil end
    local x, y, z = RR.Body.seatWorld(pose, sizeFn(rec), k)
    return { x = x, y = y, z = z }
end

-- release (singleplayer): the seat, the levers, the binding -- not the body. Ride.dismount
-- with place = false does everything E's step-off does except put him beside her.
-- ON THE MOVE the empty cab brakes: dismount releases the brake (in singleplayer nobody
-- ever left on the move, so it never had to), and an interior mod would otherwise send
-- her coasting down the line with nobody aboard.
local function releaseFn(rec, player)
    if connected() then return nil, "client" end
    if not localPlayer(player) then return nil, "notseated" end
    if not (RR.Ride and RR.Ride.current == rec) then return nil, "notseated" end
    RR.Ride.dismount(false, { place = false })
    local v = RR.API.speedOf(rec)
    if math.abs(v) > APIClient.STOPPED_SPEED then
        rec.throttle, rec.brakeInput = 0, 1
        print(string.format("[Railroader] RR.API: driver released on the move (%.2f m/s)"
              .. " -- the empty cab brakes.", v))
    end
    return { role = "driver", seatIndex = 0 }
end

-- assign (singleplayer): the driver's seat, at any speed, with no reach test -- the
-- caller is putting him back where he was. Ride.mountRecord is the one way into a seat.
local function assignFn(rec, player, role, seatIndex)
    if connected() then return nil, "client" end
    if not localPlayer(player) then return nil, "failed" end
    if role ~= "driver" then return nil, "noseat" end
    if not (RR.Ride and RR.Ride.mountRecord) then return nil, "failed" end
    if RR.Ride.current then return nil, "aboard" end
    if not rec.animal then return nil, "failed" end
    RR.Ride.mountRecord(rec, true, 0)
    if RR.Ride.current ~= rec then return nil, "failed" end
    return { role = "driver", seatIndex = 0, position = seatPosition(rec, 0) }
end

-- What singleplayer counts as "moving" for the brake above -- the server's STOPPED_SPEED.
APIClient.STOPPED_SPEED = 0.05

--------------------------------------------------------------------------
-- A PLAYER'S REQUESTS (2026-10-19, PUBLIC_API 3.10). Unlike assign/release these are
-- answered on a CONNECTED CLIENT too, because they do what the key does and the key
-- works there: E asks the server. Only the LOCAL player can be asked for -- another
-- player's body is not this client's to move.
--------------------------------------------------------------------------
-- board: E's own road. Ride.board owns "become a rider of this record" for every input
-- device (the key, the context menu, the pad), and this is one more device -- the climbing
-- bar in singleplayer, the server's answer in multiplayer. What E's handler checks BEFORE
-- it calls board is checked here the same way: the reach off her drawn hull, from the pose
-- the key uses (logicPoseOf, never the render pose), and that he is not already aboard.
local function boardFn(rec, player, role)
    if not localPlayer(player) then return nil, "notlocal" end
    local Ride = RR.Ride
    if not (Ride and Ride.board) then return nil, "failed" end
    if Ride.current then return nil, "aboard" end
    if not connected() and role == "passenger" then return nil, "noseat" end
    local pose = RR.API.logicPoseOf(rec)
    if not (pose and RR.Body and RR.Body.hullDistance) then return nil, "failed" end
    local px, py
    pcall(function() px, py = player:getX(), player:getY() end)
    if not (px and py) then return nil, "failed" end
    local d = RR.Body.hullDistance(pose, sizeFn(rec), px, py)
    local reach = Ride.MOUNT_REACH or RR.API.MOUNT_REACH
    if d > reach then return nil, "toofar" end
    if not Ride.board(rec, role) then return nil, "failed" end
    return true
end

-- throwSwitch: singleplayer only. RR_SwitchMenu.throw is the ONE definition of a hand throw
-- (the menu's bar and the debug N key go through it): the lock, the state, the player's
-- lever over the wheels', the save, the sound at the points, the halo. A connected client
-- owns no points and is refused -- the server's `switch` command decides, and RR_APIServer
-- is where this request is answered there.
local function throwSwitchFn(netId, switchId, state, player)
    if connected() then return nil, "client" end
    local SM = RR.SwitchMenu
    if not (SM and SM.throw) then return nil, "failed" end
    local okT, why = SM.throw(netId, switchId, state, localPlayer(player) and player or nil)
    if okT then return true end
    return nil, why
end

APIClient.source = {
    mode = "singleplayer",
    list = listFn,
    size = sizeFn,
    idOf = idFn,
    seatOf = seatFn,
    passengerSeats = passengerSeatsFn,
    assign = assignFn,
    release = releaseFn,
    board = boardFn,
    throwSwitch = throwSwitchFn,
    -- standing cuts (RR.API.cuts / units / unitOf): RR_Cuts' list, read at call time --
    -- in singleplayer the cuts this process owns, on a connected client the ones it was sent
    cuts = function() return RR.Cuts and RR.Cuts.active end,
    -- boarding a car (RR.API.boardCar / leaveCar): the local player only, both modes -- his own
    -- client owns his body; RR_CarInteriorClient adopts him on the floor in the same call
    boardCar = function(animalId, player)
        if not localPlayer(player) then return nil, "noplayer" end
        local CI = RR.CarInteriorClient
        if not (CI and CI.boardAt) then return nil, "failed" end
        local x, y, z = CI.boardAt(player, animalId)
        if not x then return nil, y end
        return { x = x, y = y, z = z }
    end,
    leaveCar = function(player)
        if not localPlayer(player) then return nil, "noplayer" end
        local CI = RR.CarInteriorClient
        if not (CI and CI.leaveFor) then return nil, "failed" end
        return CI.leaveFor(player)
    end,
}

RR.API.bind(APIClient.source)

--------------------------------------------------------------------------
-- THE EVENT.  `Events.OnRailroaderTrainUpdate.Add(fn)` -- fn(view), once per
-- locomotive per tick, where `view` is exactly what `RR.API.trains()` yields.
--
-- VERIFIED IN THE DECOMPILE BEFORE IT WAS WRITTEN (hard rule 1), because a custom
-- event name is the sort of thing B41 knowledge gets wrong:
--   * `LuaEventManager.AddEvent(String)` (LuaEventManager.java:572) takes ANY name,
--     builds an Event and rawsets an { Add, Remove } table into the Lua `Events`
--     table. Vanilla B42 Lua uses it for its own names -- `OnForagePool`,
--     `onToggleSearchMode`, `OnDesignationZoneUpdatedNetwork` -- so this is a
--     supported road, not a crack.
--   * the global `triggerEvent(name, a, b, ...)` is how vanilla fires them
--     (ISSearchManager.lua:1445), and it is CHEAP WHEN NOBODY IS LISTENING:
--     `checkEvent` returns null the moment `callbacks.isEmpty()`
--     (LuaEventManager.java:243), and `Event.trigger` returns false on the same test.
--     So an unsubscribed event costs a map lookup and an isEmpty().
--   * registering the name here also stops `checkEvent` printing
--     "adding unknown event" the first time anyone fires it.
--
-- WHY THE PULL API IS STILL THE PRIMARY CONTRACT, and why this is the secondary one:
-- an event has a REGISTRATION TIME. A consumer that subscribes at its own file load
-- indexes `Events.OnRailroaderTrainUpdate` before this file has necessarily run, and
-- gets a nil-index error whose cause is mod load order -- unreproducible on the
-- machine of whoever reports it. `RR.API.nearestTrain()` has no such moment: it is
-- correct whenever it is called. So: subscribe from `OnGameStart`, or guard the
-- index. Both are in docs/PUBLIC_API.md.
--
-- The view table handed to a subscriber is the REUSED one. That is safe for a
-- synchronous per-tick event -- the handler runs before we touch it again -- and it
-- is stated in the contract. Copy it if you intend to keep it.
--------------------------------------------------------------------------
pcall(function() LuaEventManager.AddEvent(APIClient.EVENT_NAME) end)
pcall(function() LuaEventManager.AddEvent(APIClient.NODE_EVENT_NAME) end)

--------------------------------------------------------------------------
-- WHO IS LISTENING (2026-11-04, the per-frame toll). Firing an event nobody subscribed to costs a map
-- lookup in Java -- but building what we FIRE did not: a view of every locomotive every tick, and for
-- the node event a walk of every vertex of her route (up to 4096) while she moves. So the two events
-- count their subscribers: Add/Remove are wrapped once, right here, after the events exist (nobody can
-- have subscribed before -- the names did not exist), and with nobody on either event the tick builds
-- nothing. The count MIRRORS the engine's list (Event.callbacks is an ArrayList: Event.Add appends,
-- Event.Remove takes one occurrence off -- Event.java:21/97/117), so a function added twice is two
-- subscribers and needs two Removes; a Remove of one never added changes nothing. If the wrappers
-- cannot be installed the count stays unknown and the tick behaves as before (fail open).
-- APIClient.subs[name] / APIClient.listened() for a reader; report() prints them.
--------------------------------------------------------------------------
APIClient.subs = APIClient.subs or {}
APIClient.subsKnown = false
local function countSubscribers(name)
    local ev = Events and Events[name]
    if type(ev) ~= "table" or not (ev.Add and ev.Remove) then return false end
    if ev._rrCounted then return true end
    local add, rem = ev.Add, ev.Remove
    local held = {}                       -- fn -> how many times the engine's list holds it
    APIClient.subs[name] = APIClient.subs[name] or 0
    ev.Add = function(fn)
        if fn ~= nil then
            held[fn] = (held[fn] or 0) + 1
            APIClient.subs[name] = APIClient.subs[name] + 1
        end
        return add(fn)
    end
    ev.Remove = function(fn)
        local c = fn ~= nil and held[fn] or nil
        if c then
            held[fn] = (c > 1) and (c - 1) or nil
            APIClient.subs[name] = APIClient.subs[name] - 1
        end
        return rem(fn)
    end
    ev._rrCounted = true
    return true
end
do
    local ok1, a = pcall(countSubscribers, APIClient.EVENT_NAME)
    local ok2, b = pcall(countSubscribers, APIClient.NODE_EVENT_NAME)
    APIClient.subsKnown = (ok1 and a == true) and (ok2 and b == true)
end
-- listened(): somebody is subscribed to either event (unknown counts -> true)
function APIClient.listened()
    if not APIClient.subsKnown then return true end
    return (APIClient.subs[APIClient.EVENT_NAME] or 0) > 0 or (APIClient.subs[APIClient.NODE_EVENT_NAME] or 0) > 0
end

local eventScratch = {}
local nodeScratch  = {}

local function onTick()
    -- the last-known registry (RR.API.noteUnits): singleplayer and the server write it, a
    -- connected client never does (noteUnits says so itself); not gated on EVENT
    APIClient.noteTick = (APIClient.noteTick or 0) + 1
    if APIClient.noteTick >= (RR.API.NOTE_EVERY or 15) then
        APIClient.noteTick = 0
        pcall(RR.API.noteUnits)
    end
    if not APIClient.EVENT then return end
    local list = listFn()
    if not list then return end
    -- nobody listening to either event: no view, no vertex walk. The node memory is dropped so the
    -- first tick after somebody subscribes PRIMES (fires nothing) instead of reporting a stale stretch.
    if not APIClient.listened() then
        for i = 1, #list do
            local rec = list[i]
            if type(rec) == "table" then rec._apiNodeD = nil end
        end
        return
    end
    for i = 1, #list do
        local rec = list[i]
        if type(rec) == "table" then
            local view = RR.API.view(rec, sizeFn(rec), eventScratch)
            if view then
                -- pcall(f, args) and not pcall(function() ... end): the closure form
                -- allocates once per train per tick, which is the v1.0.1 rule this
                -- file is in no position to break while telling other people about it.
                pcall(triggerEvent, APIClient.EVENT_NAME, view)
                -- The nodes her mileage reached or crossed since the previous tick, in
                -- order of travel (RR.API.nodesPassed: primed on a fresh route, silent
                -- on a re-base). The node view is the reused one, like the train's.
                local n, dir = RR.API.nodesPassed(rec, nodeScratch)
                for k = 1, n do
                    pcall(triggerEvent, APIClient.NODE_EVENT_NAME, view, nodeScratch[k], dir)
                end
            end
        end
    end
end

--------------------------------------------------------------------------
-- REGISTERED FROM OnGameStart, NOT AT FILE LOAD, AND THAT IS THE WHOLE DIFFERENCE
-- BETWEEN THE EVENT CARRYING THIS TICK'S POSE AND LAST TICK'S.
--
-- Lua event handlers fire in REGISTRATION order, i.e. file load order, i.e.
-- alphabetical -- the trap that once produced the loot-panel flicker
-- (RR_LockerAccess' header) and, before that, the rider-camera jitter. `RR_APIClient`
-- sorts ahead of both `RR_TrainEntity` (Events.OnTick.Add at file scope, line ~1266)
-- and `RR_MPClient` (same, line ~3243), so a handler added at load would run BEFORE
-- the pose for this tick has been written and would hand every subscriber the
-- previous frame's position for ever.
--
-- `Event.callbacks` is an ArrayList and `Add` appends to it, so a handler registered
-- during OnGameStart -- after every file has loaded and every load-time Add has run
-- -- lands at the END of the list and therefore fires last. No file renaming, no
-- ordering constant, nothing for a future file to trip over.
--
-- The PULL half of the API has no such problem and never did: it reads whenever it
-- is called. This is one more reason the contract's primary road is pull.
--------------------------------------------------------------------------
local tickRegistered = false
local function registerTick()
    if tickRegistered then return end
    tickRegistered = true
    Events.OnTick.Add(onTick)
end

--------------------------------------------------------------------------
-- report() -- `RR.APIClient.report()`, and part of `RR.Report.all()`.
--
-- It prints the thing the API exists to hide, on purpose: WHICH POSE FIELD each
-- answer came out of. "The crossing does not see the train" and "the crossing sees a
-- train that is not moving" look identical from outside the game, and the second one
-- is the shipped consumer reading `rec.speed` on a client. One line here separates
-- them.
--------------------------------------------------------------------------
function APIClient.report()
    print("[Railroader] --- public API (RR.API) ---")
    print(string.format("  VERSION=%d  mode=%s  bound=%s  events=%s (%s, %s)",
        RR.API.VERSION, tostring(RR.API.mode()), tostring(RR.API.available()),
        tostring(APIClient.EVENT), APIClient.EVENT_NAME, APIClient.NODE_EVENT_NAME))
    print(string.format("  subscribers: %s=%s %s=%s -> %s",
        APIClient.EVENT_NAME, APIClient.subsKnown and tostring(APIClient.subs[APIClient.EVENT_NAME] or 0) or "?",
        APIClient.NODE_EVENT_NAME, APIClient.subsKnown and tostring(APIClient.subs[APIClient.NODE_EVENT_NAME] or 0) or "?",
        APIClient.listened() and "views built every tick" or "nobody listens: no view is built"))
    print("  " .. RR.API.registryLine())

    local ids = RR.API.routeIds()
    print("  registered routes: " .. (#ids > 0 and table.concat(ids, ", ") or "(none)"))
    local sws = RR.API.switches({})
    local rev = 0
    for i = 1, #sws do if sws[i].state == "reverse" then rev = rev + 1 end end
    print(string.format("  switches: %d registered, %d reversed  (requestThrowSwitch: %s here)",
        #sws, rev, connected() and "refused -- a client asks the server" or "answered"))

    local list = listFn()
    if not list then
        print("  RR.TrainEntity.active is not there -- no source list in this process.")
        return
    end
    print("  RR.TrainEntity.active: " .. tostring(#list) .. " record(s)")

    local trains = RR.API.trains()
    if #trains == 0 then
        print("  no trains visible. In multiplayer that is not the same as none in the")
        print("  world: past 100 tiles a client is sent nothing (MP_WIRE_PROTOCOL 5).")
        return
    end
    for i = 1, #trains do
        local t = trains[i]
        print(string.format(
            "  [%d] id=%s route=%s d=%.2f v=%+.2f m/s  half=%.2f  derailed=%s"
            .. " engine=%s crewed=%s  pose<-%s",
            i, tostring(t.id), tostring(t.routeId), t.distance or 0, t.speed or 0,
            t.halfLength or 0, tostring(t.derailed), tostring(t.engineOn),
            tostring(t.crewed), tostring(t.poseField)))
        if t.x then
            print(string.format("       at (%.2f, %.2f, %.2f) heading %.1f deg",
                t.x, t.y, t.z or 0, (t.heading or 0) * 180 / math.pi))
        else
            print("       no pose yet (the animal has not streamed in)")
        end
        -- The next node ahead, as RR.API.nextNode answers it -- the instrument for "my
        -- station never fires": it names the node, the tags it carries and the direction
        -- the API thinks she travels (nil = stopped with the reverser centred).
        local nn, why = RR.API.nextNode(t.id, { maxDist = APIClient.REPORT_LOOKAHEAD })
        if nn then
            print(string.format("       next node: #%d '%s' %.1f tiles ahead (dir %+d)"
                .. " tags: name=%s open=%s switch=%s",
                nn.index, tostring(nn.name), nn.ahead or 0, nn.dir or 0,
                tostring(nn.tags.name), tostring(nn.tags.open), tostring(nn.tags.switch)))
        else
            print("       next node: none within " .. tostring(APIClient.REPORT_LOOKAHEAD)
                .. " tiles (" .. tostring(why) .. ")")
        end
    end
end

-- How far report() looks for the next node. A report line, not a contract.
APIClient.REPORT_LOOKAHEAD = 300

--------------------------------------------------------------------------
-- probe(x, y, routeId) -- the console form of the one call a crossing makes, so an
-- author can point at his own anchor and see the number the API would hand him
-- rather than guess why his lights are not flashing.
--------------------------------------------------------------------------
function APIClient.probe(x, y, routeId)
    local loc = RR.API.locate(x, y, routeId and { routeId = routeId } or nil)
    if loc then
        print(string.format("[Railroader] (%.1f, %.1f) is %.2f tiles off route '%s'"
            .. " at distance %.2f", x, y, loc.offTrack, tostring(loc.routeId), loc.distance))
    else
        print("[Railroader] no registered route to project that point onto.")
    end
    local t = RR.API.nearestTrain(x, y, routeId and { routeId = routeId } or nil)
    if not t then
        print("[Railroader] no train relates to that point right now.")
        return
    end
    print(string.format("[Railroader] nearest: id=%s  along=%+.2f  range=%.2f"
        .. "  occupying=%s  approaching=%s  closing=%+.2f m/s  eta=%s",
        tostring(t.id), t.along, t.range, tostring(t.occupying),
        tostring(t.approaching), t.closingSpeed,
        t.eta and string.format("%.1fs", t.eta) or "never"))
end

--------------------------------------------------------------------------
-- Keep the reported mode honest. It cannot be decided at load: `isClient()` is not
-- meaningful until the game is up, which is the same reason RR_MP resolves lazily.
--------------------------------------------------------------------------
Events.OnGameStart.Add(function()
    APIClient.source.mode = modeFn()
    registerTick()
    print("[Railroader] RR.API v" .. tostring(RR.API.VERSION)
          .. " ready (" .. APIClient.source.mode .. ") -- docs/PUBLIC_API.md."
          .. " RR.TrainEntity.active is INTERNAL; read RR.API instead.")
end)

RR.APIClient = APIClient
print("[Railroader] RR_APIClient.lua: loaded OK")
return APIClient
