-- SINGLEPLAYER STAND-DOWN (added in the merge, M1 -- NOT in RailroaderMP).
-- Their guard was `if isClient() then return end` alone, which is correct on a
-- dedicated server (isClient false, isServer true) and on the co-op host (isClient
-- true -> returns) -- but SINGLEPLAYER is the third case: isClient() and isServer()
-- are BOTH false there, and Project Zomboid loads media/lua/server/ in solo as well
-- as on a server (that is how our own RR_Distributions reaches solo loot). So the
-- bare guard let all 1600 lines of the authoritative simulation execute in solo,
-- registering OnTick(onFrame) beside RR_TrainEntity's own tick. It could not corrupt
-- anything -- ServerTrain.active is filled by reacquire() on OnServerStarted and by
-- client commands, neither of which happens in solo, so every tick walked an empty
-- list -- but it billed getOnlinePlayers() and a handful of pcalls per frame forever
-- for a system that can never do anything, and it left a second, live train simulation
-- one populated table away from the singleplayer one.
-- `not isServer()` is the honest test for "there is no server here". Dedicated server
-- and co-op host behaviour are unchanged.
if isClient() or not isServer() then return end

-- LOAD BANNER, added in the merge -- 46 of the mod's files carry one and these two
-- did not, which cost a whole verification round: the first dedicated-server boot on
-- the merged tree could not tell "the guard opened and the file ran" from "the guard
-- closed and nothing did", because neither outcome printed anything. Placed AFTER the
-- guard on purpose, so the line is itself the proof: present on a server, absent in
-- singleplayer, and its absence on a server means the file is dead.
print("[Railroader] RR_ServerTrain.lua: loading... (server authority)")

require("Railroader/RR_Spline")
require("Railroader/RR_Body")
require("Railroader/RR_Consist")
require("Railroader/RR_Coupling")   -- the switch lock: a train holds the points (2026-09-18)
require("Railroader/RR_Train")      -- the engine-free rules of a train with cars (4a-0; called from 4a)
require("Railroader/RR_Routes")
require("Railroader/RR_RealRoutes")
require("Railroader/RR_TrackGraph")
require("Railroader/RR_Drive")
require("Railroader/RR_Engine")
require("Railroader/RR_Spawn")
require("Railroader/RR_Profession")
-- M5: WHO MAY WORK THE CONTROLS. Until now this file asked RR_Profession alone, which
-- is the pre-Task-2.I rule: since 1.1.1 a survivor also qualifies by READING (the model
-- journal in her cab, the train-handling manual for a consist), and this fork predates
-- that. On a dedicated server a player who had read the manual, held the permit, and was
-- told so by his own character sheet sat in the cab and found the controls dead.
-- RR_Permit is the engine-facing reader, in shared/ so both halves ask it rather than
-- keeping a copy each; RR_Training is the pure rule it feeds. The permit reaches this
-- process by vanilla and needs nothing of ours -- see RR_Permit's header for the chain.
require("Railroader/RR_Training")
require("Railroader/RR_Permit")
-- The per-direction alignment offset. Shared with the client so both sides agree on where
-- she physically is -- see RR_Calib's header, and `calibrated` below.
require("Railroader/RR_Calib")
require("Railroader/RR_Lights")
require("Railroader/RR_DieselFluid")
require("Railroader/RR_Refuel")
require("Railroader/RR_TankPower")  -- a tank pumps only with grid or generator power (2026-09-21)
-- M6: the wrench / duct-tape repair rules. The SAME file the client's menu and its
-- timed action read -- the one defect this mechanic arrived with was the two ends
-- disagreeing about what a wrench is, so there is one table and no second copy.
require("Railroader/RR_Repair")
require("Railroader/RR_RepairKit")   -- the node repair's reads and spends, the same code the client bar runs
-- Task 2.M slice 2: the re-railing procedure. The rule is PURE and this file calls it
-- rather than re-stating any of it -- the same definition the client's menu greys on
-- and its timed action runs. What the server adds is authority: its own copy of the
-- job, its own search for the kit, its own dice.
require("Railroader/RR_Rerail")
-- A dead locomotive animal skips the physics block in silence (Белка's co-op server,
-- 2026-09-13). The revive rule lives in shared/ so this file and singleplayer ask one
-- definition; see RR_AnimalLife's header, and shieldAnimal / keepAlive below.
require("Railroader/RR_AnimalLife")
require("Railroader/RR_CrewInjury")   -- a full stop hurts the crew (2026-09-19)
-- The seat is on the CAB FLOOR, most of a level up, and the server's copy of a seated player
-- runs updateFalling like everyone else's; see RR_SeatHold's header and pinSeats below.
require("Railroader/RR_SeatHold")
-- ...and an overloaded one pays a car's fare: BodyDamage.Update runs HERE for every player in
-- multiplayer (it returns at once on a client), so this process does RR_CabLoad's work.
require("Railroader/RR_CabLoad")
require("Railroader/RR_ServerCollision")
-- M5: the cab container. Its own header carries the engine reason it may only move
-- while she stands still -- an item transaction addresses a container by SQUARE, and
-- the address is resolved here, when the packet lands.
require("Railroader/RR_ServerLocker")

local Spline, Body, Drive, Engine = RR.Spline, RR.Body, RR.Drive, RR.Engine
local Diesel, Refuel, Repair = RR.DieselFluidMath, RR.Refuel, RR.Repair
local Rerail = RR.Rerail
local Life = RR.AnimalLife
local Collision = RR.ServerCollision
local Consist = RR.Consist
local SLocker = RR.ServerLocker
local ServerTrain = { active = {}, byId = {}, readyPlayers = {}, ticks = 0,
                      history = {}, historyN = 0, _clientState = {} }

-- v1.0.18: debug logging OFF by default -- thirteen dbg() lines in this file hang off it,
-- five of them the ones defect (X) needs. Explicit console calls like
-- RR.ServerTrain.debugDump() always print.
--
-- ARM IT WITH `/rrdebug on` FROM AN ADMIN'S CHAT, and nothing else works (defect (AG),
-- 2026-08-26). This comment used to say "RR.dbgLog = true in the server console", which
-- is a route that does not exist: A DEDICATED SERVER TAKES NO LUA CONSOLE. That is the
-- whole reason the chat verbs exist, and believing the old sentence is why the second
-- beta evening ran 31 driver seatings and printed ZERO [Railroader-dbg] lines. A suite
-- grep keeps the wrong advice from coming back.
RR.dbgLog = RR.dbgLog or false
local function dbg(fmt, ...)
    if RR.dbgLog then print(string.format("[Railroader-dbg] " .. fmt, ...)) end
end

-- 60Hz state broadcast: each snapshot is stamped with the server tick it was
-- produced on, so the client can play the interpolated trajectory at its own
-- frame rate. Persistence (modData) stays at a slower cadence -- a crash loses
-- at most SAVE_TICKS of motion, and transmitModData is not on the hot path.
-- Doc alignment (train_net_sync_design.md):
--   §5.1 fixed-step sim: STEP_SEC accumulator driven by the wall clock, with a
--        game-time variable-step fallback when getTimestampMs() is unavailable.
--   §4.2 broadcast delta-encoded, with per-player distance bands (doc §7 LOD):
--        <=30 格 20Hz / 30-70 格 10Hz / 70-100 格 4Hz / >100 格 no packets --
--        reduced rate is still delta, so the client's interpolation keeps playing.
--   §7.2.2 alpha pin only while someone is aboard or within ALPHA_RANGE.
--   §11 command rate limit per player.
-- All timings are in SIM TICKS at 60Hz (STEP_SEC = 1/60s). The client treats
-- `tick` as the interpolation axis, so every rate below is expressed as "send
-- on every Nth tick" rather than wall-clock milliseconds -- the same schedule
-- holds whether the server runs 30 or 60 sim steps per second.
local SNAPSHOT_EVERY  = 3
local SAVE_TICKS      = 30
local HISTORY_MAX     = 32      -- authoritative snapshots retained for client re-sync (~0.5s)
local CONTROL_RANGE   = 12
local SERVICE_SLACK   = 1.0     -- tiles past the tank's arm's length (nearStation)
-- How far off the rails an admin may stand and still say "put her here" (op "spawn").
-- Wide enough to cover the ballast, a platform and a shed doorway; narrow enough that a
-- man in a field is told the distance instead of being handed a locomotive somewhere he
-- cannot see. Live from the server console is meaningless here -- a dedicated server
-- takes no Lua -- so it is a constant and the refusal quotes it.
local SPAWN_NEAR_TILES = 20
local MAX_PASSENGERS  = 5
local STOPPED_SPEED   = 0.05
local STEP_SEC        = 1 / 60
local MAX_FRAME       = 0.25    -- s: largest accepted real frame (anti-spiral: a
                                -- 1s hitch after a stall must not queue 60 sim steps)
local NEAR_RANGE      = 30      -- tiles: full 20Hz stream (近距离)
local MID_RANGE       = 70      -- tiles: 10Hz stream, still interpolated (中距离)
local FAR_RANGE       = 100     -- tiles: 4Hz stream, still interpolated (远距离); beyond -> no packets
local MID_EVERY       = 6       -- sim ticks between MID-rate packets (10Hz)
local FAR_EVERY       = 15      -- sim ticks between FAR-rate packets (4Hz)
local FULL_GAP        = 90      -- ticks without a packet -> next one is full+resync
local ALPHA_RANGE     = 70      -- tiles: pin render alpha while a player is this close (mid band)
local RATE_LIMIT      = 40      -- control/switch/service commands per player per second
                                 -- (v1.0.2: the client now dedupes repeated control
                                 -- state, so 40 is a comfortable flood guard instead
                                 -- of a ceiling legit key-mashing trips over)

-- 2026-09-19: a shutdown the driver STARTED (audible since (AZ)) is not retracted by his
-- leaving the cab -- the hold counts out over the empty seat. false = (AW)'s cancel, live.
-- The rule and its reasoning are at the head of updateStart.
ServerTrain.LEAVE_FINISHES_SHUTDOWN = true

-- SEAT CLAIMS (2026-08-22, MP beta defect (X)): a driver who logs out in the cab
-- comes back to the cab. The rule is in the claim block further down; these are the
-- knobs, and all of them are live from the server console.
ServerTrain.SEAT_RETURN  = true   -- false = the seat is simply released, as before
ServerTrain.CLAIM_RANGE  = 300    -- tiles from where she came to rest before the claim
                                  -- dies: somebody else has driven her off, and an
                                  -- offline player is not freight
ServerTrain.CLAIM_NEAR   = 8      -- tiles: near enough to just sit down, no return trip
ServerTrain.RETURN_TRIES = 3      -- return trips offered per login per claim
ServerTrain.RETURN_COOL  = 2000   -- ms between them (a client needs a moment to stream)
ServerTrain.RETURN_SETTLE = 1000  -- ms after a return trip before the seat is actually given:
                                  -- long enough for the man's OWN client to have reported where
                                  -- he really is (see updateClaims)

-- DEBUG CRUISE (`/rrcruise`, admin, 2026-08-22): the notch an unattended locomotive is
-- held at when the no-driver emergency brake is deliberately suspended. Four is the same
-- notch singleplayer's G cruise uses, and it is a walking-pace-plus figure on purpose --
-- the command exists so somebody can be ON FOOT along the route she is driving.
ServerTrain.CRUISE_NOTCH = 4
-- ...and how far she runs before stopping herself. The command is A RUN OF A GIVEN
-- LENGTH, not an open throttle (owner, 2026-08-22: "let it drop me off and drive 200
-- tiles, then stop -- that is enough"): a diagnostic that leaves a locomotive running
-- until somebody remembers to switch it off is a worse thing to hand an admin than one
-- that does not exist.
ServerTrain.CRUISE_RUN   = 200    -- tiles of route she covers before parking herself

-- RE-RAILING A WRECK IS NO LONGER ADMIN-ONLY (owner, 2026-08-31 -- see
-- RR_MPRules.mayRerail, which is the one place the decision is argued). Derailment is
-- terminal and, until the real re-railing mechanic lands, the only way back on a server
-- was somebody with the `admin` role being awake. So the context-menu command below is
-- open to every player -- and a command every player can send needs a limit on the ACT
-- and not only on the log line it writes. Two of them, because they guard different
-- things: the shared per-player rate bucket (a scripted client), and this per-locomotive
-- cooldown (two men on one wreck, or one man's held/repeating request thrashing the
-- re-anchor, the collider rebuild and a full broadcast). Live from the console; 0 = off.
ServerTrain.RERAIL_COOL  = 600    -- sim ticks (~10 s) after an accepted re-railing before
                                  -- that locomotive will answer another request

-- Why the bands matter (doc §7 LOD): PZ sends each packet to each player
-- separately, so broadcast cost is O(players x trains). A player 200 tiles away
-- cannot see the train, yet would still pay full 20Hz bandwidth for nothing --
-- so the rate (and even the existence) of a stream is per-player-per-train.
-- The client's interpolation is resilient to the sparse bands: it holds the
-- last snapshot, plays it out over the segment, and LAG_CAP bounds the delay.

local lastWallMs = 0            -- getTimestampMs() of the last frame (broadcast stamp)

-- next() is NOT available in Project Zomboid's Kahlua, so a bare
-- `next(t) ~= nil` call crashes. Non-empty check via pairs() instead.
local function tableNonEmpty(t)
    if not t then return false end
    for _ in pairs(t) do return true end
    return false
end

--------------------------------------------------------------------------
-- SEAT CLAIMS, PERSISTED (2026-08-22, MP beta defect (X)).
--
-- `rrSeatClaim` is "name:seat:ax:ay" rows joined by "|", written on the head like
-- everything else about the train. It is persisted because a claim outlives the
-- process: a restart while its owner is offline must not forget whose cab it is.
--
-- The name is percent-escaped. A username may carry a space, a colon or a pipe, and
-- one of those inside a row would silently move a claim to a different person --
-- which is the exact failure this whole mechanism exists to stop.
--
-- The rows are SORTED before joining: pairs() has no order, so an unsorted join
-- would produce a different string every save and hand modData a change to transmit
-- twice a second over a claim that has not moved.
--------------------------------------------------------------------------
local function escName(name)
    return (string.gsub(tostring(name), "[^%w_%-]",
        function(c) return string.format("%%%02X", string.byte(c)) end))
end

local function unescName(name)
    return (string.gsub(tostring(name), "%%(%x%x)",
        function(h) return string.char(tonumber(h, 16)) end))
end

local function encodeClaims(e)
    if not tableNonEmpty(e._claims) then return nil end
    local parts = {}
    for name, c in pairs(e._claims) do
        parts[#parts + 1] = string.format("%s:%d:%s:%s", escName(name),
            math.floor(tonumber(c.seat) or 0),
            c.ax and string.format("%.2f", c.ax) or "",
            c.ay and string.format("%.2f", c.ay) or "")
    end
    table.sort(parts)
    return table.concat(parts, "|")
end

local function decodeClaims(e, encoded)
    if type(encoded) ~= "string" or encoded == "" then return end
    local claims, any = {}, false
    for row in string.gmatch(encoded, "[^|]+") do
        local name, seat, ax, ay = string.match(row, "^([^:]*):([^:]*):([^:]*):([^:]*)$")
        if name and name ~= "" then
            claims[unescName(name)] = { seat = tonumber(seat) or 0,
                                        ax = tonumber(ax), ay = tonumber(ay) }
            any = true
        end
    end
    if any then e._claims = claims end
end

local function gameAgeHours()
    local hours = 0
    pcall(function() hours = getGameTime():getWorldAgeHours() end)
    return hours or 0
end

local function state(e)
    local a = e.animal
    return {
        id = e.id, tick = ServerTrain.ticks,
        simTime = ServerTrain.ticks * STEP_SEC,
        serverWallMs = lastWallMs or 0,
        gameAgeH = gameAgeHours(),
        routeId = e.routeId, distance = e.distance, v = e.drive.v,
        reverser = e.reverser, throttle = e.throttle, brakeInput = e.brakeInput,
        notchEff = e.drive.notchEff, brakeLevel = e.drive.brakeLevel,
        driver = e.driver, x = a:getX(), y = a:getY(), z = a:getZ(),
        passengers = e.passengers or {},
        dirX = e.dirX, dirY = e.dirY, engineOn = e.engine.running and true or false,
        enginePhase = e.engine.phase, warmupTime = e.engine.warmupTime,
        head = e.lightState.head, cab = e.lightState.cab and true or false,
        fuel = e.engine.fuel, battery = e.engine.battery, condition = e.engine.condition,
        frame = e.engine.frame,
        derailed = e.derailed and true or false,
        faceSign = e.faceSign,
        lastCmdSeq = e._lastCmdSeq or 0,
        -- The re-base epoch (2026-08-21). Was `resync = <a flag that was never
        -- cleared>`; nothing reads it -- the client keys off the wire's `rk` -- so it
        -- carries the number now, where a stuck value is at least visible.
        resync = e._resyncEpoch or 0,
    }
end

local function worldData()
    return ModData.getOrCreate("RR_World")
end

--------------------------------------------------------------------------
-- World-spawn flag: EITHER marker means "this save already got its one loco".
-- rrTrainSpawned is set by the server's add(); rrLocoSpawned is the original
-- SP depot flag (RR_Depot). Old SP saves converted to MP only carry
-- rrLocoSpawned -- treating it as the same fact stops the ready handler from
-- spawning a duplicate depot loco while the saved loco's chunk is still
-- unstreamed. markSpawned() writes BOTH so every side agrees (v1.0.7).
--------------------------------------------------------------------------
local function worldSpawned()
    local wd = worldData()
    return (wd.rrTrainSpawned and true) or (wd.rrLocoSpawned and true)
end

local function markSpawned()
    local wd = worldData()
    wd.rrTrainSpawned = true
    wd.rrLocoSpawned = true
end

--------------------------------------------------------------------------
-- THE LOCOMOTIVE GENERATION -- one integer in the save that says WHICH
-- locomotive this world means (server admin `localhost_ru`, 2026-09-11, and it is
-- the half his report the first fix did not cover).
--
-- HIS QUESTION WAS THE RIGHT ONE: *he deleted her, but nobody knows HOW he deleted
-- her -- the IsoAnimal may still be out there.* `/rrspawn force` drops our RECORDS,
-- and a record is not an animal. Whatever is still standing in some unstreamed
-- chunk carries `md.rrLoco`, so the first time a player walks past her `reacquire`
-- finds exactly one locomotive in the loaded cell, `adopt` builds a record for her,
-- and the world has TWO -- each authoritative, each on the wire, one of them the
-- replacement an admin just made.
--
-- The duplicate sweep in `reacquire` cannot answer this, and the reason is worth
-- keeping: it compares the animals found in ONE scan of the LOADED cell, so it only
-- ever sees two locomotives standing near each other. Three thousand tiles apart
-- they are two separate, happy scans.
--
-- So the answer is a fact in the SAVE rather than a search of the world: every
-- locomotive is stamped with the generation she was created under (`md.rrGen`,
-- written by save()), an admin spawn BUMPS it, and anything carrying an older stamp
-- is not this world's locomotive any more -- removed on sight, once, wherever and
-- whenever her chunk finally streams in. It needs no scan, no guess and no reach
-- into unloaded ground, which is the only reason it can be correct.
--
-- BACKWARD COMPATIBLE BY ARITHMETIC: every existing save reads 0 for both halves,
-- and `0 < 0` is false, so nothing anywhere is superseded until an admin asks.
--------------------------------------------------------------------------
local function worldGen()
    return tonumber(worldData().rrLocoGen) or 0
end

local function bumpWorldGen()
    local wd = worldData()
    wd.rrLocoGen = worldGen() + 1
    return wd.rrLocoGen
end

-- A locomotive from before the last admin spawn: ours by type and by flag, and not
-- ours any more by decision.
local function supersededMd(md)
    if not (md and md.rrLoco) then return false end
    return (tonumber(md.rrGen) or 0) < worldGen()
end

-- Through `delete()`, which is the only removal a CLIENT hears about -- see
-- RR_AnimalLife.delete for the husk `localhost_ru` found beside a spawned replacement.
local function removeAnimal(animal)
    Life.delete(animal)
end

local function station(id)
    return Refuel and Refuel.station(id) or nil
end

local function stationPoint(st)
    if st and st.at then return st.at.x, st.at.y, st.at.z or 0 end
    local depot = RR.Spawn and RR.Spawn.DEPOT
    if depot and depot.routeId and RR.Routes.exists(depot.routeId) then
        local p = Spline.sample(RR.Routes.get(depot.routeId), depot.distance)
        return p.x + 3, p.y, p.z or 0
    end
end

-- THE TANK'S RESERVE IS A ROLL TOO, and this passed the literal 0.5 (found 2026-08-17
-- while fixing defect (F), which is the same defect one door along). `rollReserve`
-- takes a 0..1 and spreads the reserve between MIN_TANKS and MAX_TANKS, so a constant
-- 0.5 gave every multiplayer world in existence the exact median -- identical at both
-- stations, identical between servers, and never the nearly-dry depot the spread exists
-- to produce. Singleplayer draws a real number (RR_Depot -> ServiceDepot.onSpawn).
--
-- It rolls ONCE per station per world: the value is kept in world ModData and this only
-- fires when the key is absent, so an existing save keeps whatever it was given.
local function reserve(st)
    local wd = worldData()
    if wd[st.mdReserve] == nil then
        -- rollFor: a MAP tank (Valley's white tanks) comes up full or empty, a placed
        -- tank is always full -- one rule, in RR_Refuel.
        wd[st.mdReserve] = Refuel.rollFor(st, ZombRandFloat(0, 1), Engine.C.FUEL_CAP)
        print(string.format("[Railroader] tank '%s': diesel reserve rolled = %.0f units (~%.0f gal)",
              tostring(st.id), wd[st.mdReserve], Refuel.unitsToGallons(wd[st.mdReserve])))
    end
    -- settle: a float residue left by the last fill is a DRY tank (RR_Refuel.isDry)
    return Refuel.settle(wd[st.mdReserve])
end

local function setReserve(st, value)
    worldData()[st.mdReserve] = Refuel.settle(value)
end

-- a MAP tank (RR_Refuel `map = true`) is the map's own scenery: nothing is placed, and
-- once smashed it holds nothing. true = a white-tank tile stands on its footprint,
-- false = the footprint is loaded and carries none, nil = not loaded.
-- A field, not a local: this chunk is near Kahlua's -debug local ceiling.
function ServerTrain.mapTankStands(st)
    if not (st and st.map and st.at) then return true end
    local loaded = false
    for oy = 0, Refuel.TANK_H - 1 do
        for ox = 0, Refuel.TANK_W - 1 do
            local sq = getCell():getGridSquare(st.at.x + ox, st.at.y + oy, st.at.z or 0)
            if sq then
                loaded = true
                local objs = sq:getObjects()
                for i = 0, objs:size() - 1 do
                    local o = objs:get(i)
                    local nm = o and o.getSpriteName and o:getSpriteName()
                    if nm and Refuel.isMapTankSprite(nm) then return true end
                end
            end
        end
    end
    if loaded then return false end
    return nil
end

local function placeStation(st)
    if st.map then return end
    local wd = worldData()
    if wd[st.mdStand] then return end
    local x, y, z = stationPoint(st)
    if not x then return end
    local layout = {
        { 0, 0, { "industry_02_33", "industry_02_68" } }, { 1, 0, { "industry_02_26", "industry_02_69" } },
        { 2, 0, { "industry_02_70" } }, { 3, 0, { "industry_02_71" } },
        { 0, 1, { "industry_02_64" } }, { 1, 1, { "industry_02_65" } },
        { 2, 1, { "industry_02_66" } }, { 3, 1, { "industry_02_67" } },
    }
    for _, tile in ipairs(layout) do
        if not getCell():getGridSquare(math.floor(x) + tile[1], math.floor(y) + tile[2], math.floor(z)) then return end
    end
    for _, tile in ipairs(layout) do
        local target = getCell():getGridSquare(math.floor(x) + tile[1], math.floor(y) + tile[2], math.floor(z))
        if not target then return end
        for _, sprite in ipairs(tile[3]) do
            local obj = IsoObject.new(target, sprite, sprite)
            obj:getModData().rrFuelStand = true
            target:AddTileObject(obj)
            obj:transmitCompleteItemToClients()
        end
    end
    wd[st.mdStand] = { x = math.floor(x), y = math.floor(y), z = math.floor(z) }
end

-- does this station's pump have power? The same function the client's menu asks
-- (RR_TankPower -- vanilla's fuel-pump rule), over the footprint the tank was
-- actually PLACED at when the save knows it, else where placeStation would put it.
-- 4 x 2 is the tank layout above.
local function stationPowered(st)
    local saved = st.mdStand and worldData()[st.mdStand]
    local x, y, z
    if saved then x, y, z = saved.x, saved.y, saved.z or 0
    else x, y, z = stationPoint(st) end
    if not x then return false end
    return (RR.TankPower.footprintPowered(x, y, z, 4, 2)) == true
end

local function ensureStations()
    for _, st in ipairs((Refuel and Refuel.STATIONS) or {}) do
        reserve(st)
        placeStation(st)
    end
end

local function placeSwitchSprite(x, y, z, sprite)
    local square = getCell():getGridSquare(math.floor(x), math.floor(y), math.floor(z or 0))
    if not square then return end
    local objects = square:getObjects()
    for index = 0, objects:size() - 1 do
        local existing = objects:get(index)
        local existingSprite = existing and existing:getSprite()
        if existingSprite and existingSprite:getName() == sprite then return end
    end
    local object = IsoObject.new(square, sprite, sprite)
    square:AddTileObject(object)
    object:transmitCompleteItemToClients()
end

local function ensureSwitches()
    for _, def in pairs((RR.TrackGraph and RR.TrackGraph.defs) or {}) do
        for _, sw in ipairs(def.switches or {}) do
            local place = sw.place
            if place then
                if place.sprite then placeSwitchSprite(place.x, place.y, place.z, place.sprite) end
                for _, sprite in ipairs(place.sprites or {}) do
                    placeSwitchSprite(place.x + (sprite.dx or 0), place.y + (sprite.dy or 0), place.z, sprite.sprite)
                end
            end
        end
    end
end

local function stationsState()
    local out = {}
    for _, st in ipairs((Refuel and Refuel.STATIONS) or {}) do out[st.id] = reserve(st) end
    return out
end

-- v1.0.4: authoritative switch states ride the full snapshot (join / periodic
-- "ready"), so a client that joined after a throw never predicts the default
-- branch at a thrown switch. Same shape as RR_World.rrSwitches:
-- { [baseId] = { [switchId] = "normal"|"reverse" } }.
local function switchesState()
    local out = {}
    for baseId, def in pairs((RR.TrackGraph and RR.TrackGraph.defs) or {}) do
        local states = def and def.states
        if states then
            local t = {}
            for switchId, st in pairs(states) do t[switchId] = st end
            out[baseId] = t
        end
    end
    return out
end

local function pushHistory(full)
    ServerTrain.historyN = ServerTrain.historyN + 1
    ServerTrain.history[(ServerTrain.historyN - 1) % HISTORY_MAX + 1] = full
end

--------------------------------------------------------------------------
-- THE RE-BASE EPOCH -- `rk` IS A ONE-SHOT PER PLAYER, NOT A LATCH (2026-08-21,
-- MP beta defect (S): "she judders at speed, and the faster she goes the worse
-- it gets").
--
-- `rk` means ONE thing to the client: *throw away everything you have been
-- interpolating and re-base on this packet* (RR_MPClient.apply). It was written
-- as `e._resyncFlag`, set in add / adopt / rerail and **never cleared anywhere**
-- -- four sites, no fifth -- so `wireState` ORed a permanently-true flag into
-- every packet for the life of the record. tests/golden/wire_single.txt is the
-- proof rather than the claim: all 48 recorded packets carry `rk=true`.
--
-- The consequence is that the whole of doc §6 was dead code, in BOTH directions:
--
--   * a REMOTE locomotive had its interpolation buffer reset 20 times a second,
--     so `hold` was nil on every push, no segment ever formed, and `bufferPose`
--     returned the newest snapshot's pose unfiltered -- a 20 Hz staircase. At
--     20 m/s that is a 1-metre jump every third frame at 60 fps. Defect (K)'s
--     fix (carry the segment-clock remainder) sits inside code that never ran;
--
--   * the DRIVEN locomotive had `e.distance` hard-assigned from the snapshot on
--     every packet, which kills the prediction blend and re-bases the man in the
--     seat -- and his camera -- straight onto a latency-delayed number. What is
--     left is v x (network arrival jitter) of raw position step, 20 times a
--     second: exactly a wobble that scales with speed.
--
-- This was found while writing the wire spec and recorded rather than fixed
-- (MP_WIRE_PROTOCOL §9.1 / MP_MERGE_LOG "raised, not fixed"), on the argument
-- that it belonged with the client interpolation work "where the effect can be
-- watched rather than reasoned about". It has now been watched.
--
-- The fix is not "clear the flag", because a flag cleared after the first player
-- is served robs every other player of the same tick. A re-base is a fact about a
-- TRAIN that each PLAYER has to be told once, so it is an epoch counter on the
-- train and an acknowledgement in the per-player tracker that already exists for
-- the delta baseline. A player is tagged `rk` when, and only when, his own delta
-- chain is broken: he has never been sent this train, his last packet is older
-- than FULL_GAP, or the epoch has moved since he was last written to.
--
-- A re-base also FORCES a full packet (see broadcastStates). That is not an
-- optimisation either: `rk` tells the client to re-base, and only a full packet
-- carries an absolute `dist` to re-base ONTO. Tagging a delta resync is asking
-- someone to start again from a number measured against the thing he is being
-- told to discard.
--------------------------------------------------------------------------
-- ONE counter for the whole process, not one per record. A per-record counter
-- would restart at 1 when a chunk re-stream rebuilds the record -- and the
-- per-player tracker is keyed by TRAIN ID, which survives that rebuild, so a
-- player carrying `rkEpoch = 3` from the old record would silently never be told
-- about the new one. (That is the same shape as the control-sequence defect (R)
-- of 2026-08-21: a counter whose scope differs on the two ends of a wire.)
local resyncSeq = 0

local function markResync(e)
    resyncSeq = resyncSeq + 1
    e._resyncEpoch = resyncSeq
end

-- Live A/B knob: true restores the pre-fix wire (rk on every packet) without a
-- rebuild, for a server-side comparison of the judder. RR.ServerTrain.RESYNC_EVERY_PACKET.
--
-- Set true 2026-08-22 for an A/B of defect (S) and set back the same day: it changed
-- NOTHING, and the instrument said so. `RR.MPClient.report()` on the driving client read
-- `re-base: honoured=8  ignored on deltas=1074` -- the server dutifully tagged every
-- delta and the client's own guard threw all 1074 away, because a delta can never be a
-- re-base. So the retreat was never in effect, the judder measured during it was the
-- NEW behaviour throughout, and the real fault turned out to be somewhere else entirely
-- (defect (V): two writers on one body). An A/B needs both ends to agree before it
-- measures anything -- and the client half of this one has no knob at all, which is why
-- `Client.FORCE_POSE` was given one.
ServerTrain.RESYNC_EVERY_PACKET = false

-- Public because "tell every client to re-base this train" is a real operation and not
-- an internal detail: an admin with a client drawing a train somewhere it is not can say
-- RR.ServerTrain.markResync(RR.ServerTrain.byId[<id>]) and every player is re-based once.
ServerTrain.markResync = markResync

--------------------------------------------------------------------------
-- rebaseFor(e, last): is THIS packet a re-base for the player whose tracker is
-- `last`? `last == nil` means either first sight or the player-less broadcast
-- (sendState(nil), which cannot acknowledge anything) -- both re-bases.
--------------------------------------------------------------------------
local function rebaseFor(e, last)
    if ServerTrain.RESYNC_EVERY_PACKET then return true end
    if not last then return true end
    if not last.tick then return true end
    return (last.rkEpoch or 0) < (e._resyncEpoch or 0)
end

--------------------------------------------------------------------------
-- Wire encoding (doc §4.2): the hot broadcast is delta-encoded --
--   * distance: int16 delta in millimetres (s.d); full float (s.dist) when the
--     delta overflows or on resync;
--   * controls: one byte (s.c) = notch(4b) + reverser(2b) + brake(1b);
--   * engine/lights fields travel ONLY when they changed since the last packet;
--   * position/heading always travel (the client re-anchors its route from them).
-- Lua 5.1 (Kahlua): no bitwise operators, so the byte is packed arithmetically.
--
-- The delta baseline is PER-PLAYER, not per-train-global: ctx.last points at
-- this player's private tracker for this train (ServerTrain._clientState[pid]
-- [e.id]). That is what makes the sparse MID/FAR bands correct -- a 4Hz FAR
-- client's delta is measured against the last value IT received, so a packet
-- every 15 ticks still decodes to the exact absolute position. A client that
-- just entered the band has no tracker entry: it gets a FULL packet (see
-- broadcastStates), which also seeds the tracker so the next packet is a delta.
--
-- Wire short names (decoded by RR_MPClient.decodeWire):
--   id/tick/simTime/wall/game/rid  -- identity + timing axes
--   drv/pax                        -- driver online id / passenger seat map
--   v/ne/bl                         -- velocity, notchEff, brakeLevel
--   x/y/z/dx/dy                     -- world pose + heading (always present)
--   dr/rk/lc/fs                     -- derailed / resync / lastCmdSeq / faceSign
--   dist | d/c                      -- full distance, or delta-mm + controls byte
--   t/r/b/eo/ep/wt/ef/eb/ec/hd/cb   -- full-only expanded fields
--   epr/ecr                        -- start-sequence timers, omitted while zero
--   u                               -- full-only COMPOSITION (M2), absent = one unit
--   js/jp/jf                       -- the re-railing job (2.M slice 2), omitted
--                                     while nothing is banked
--
-- M2 -- THE CONSIST, AND WHY IT COSTS THE HOT PATH NOTHING. A train is a head
-- plus a list of units, and unit i rides at `distance - offset_i` on the SAME
-- route: one scalar still describes the whole train, so the delta packet above is
-- unchanged whether the train is one locomotive or thirty cars. What the units
-- ARE changes only at coupling and uncoupling, so composition travels in the FULL
-- snapshot (`u`) and in the discrete "consist" event -- never in a delta.
-- `c` is the discriminator between the two kinds of packet: PRESENT means delta
-- (absent fields mean "unchanged"), ABSENT means full (absent fields mean their
-- default -- so an absent `u` in a full packet means a single-unit consist).
-- The full spec is docs/MP_WIRE_PROTOCOL.md.
--------------------------------------------------------------------------
local function controlsByte(e)
    -- One byte packs the three control states a 4Hz client needs to keep its
    -- physics mirror correct between full snapshots: notch 0..8 (4 bits),
    -- reverser -1..1 shifted +1 (2 bits), brake on/off (1 bit). Arithmetic
    -- packing: t + r*16 + b*64. The client re-expands via % and floor(/).
    local t = math.max(0, math.min(8, math.floor((e.throttle or 0) + 0.5)))
    local r = math.max(0, math.min(2, (e.reverser or 0) + 1))
    local b = (e.brakeInput or 0) > 0 and 1 or 0
    return t + r * 16 + b * 64
end

local function wireState(e, ctx)
    ctx = ctx or {}
    local last = ctx.last
    -- Callers pass ctx.rebase because only they know whether this player's delta
    -- chain is broken (no tracker / FULL_GAP / a new epoch). The default is the
    -- safe one: with no tracker to acknowledge against, say re-base.
    local rebase = ctx.rebase
    if rebase == nil then rebase = rebaseFor(e, last) end
    -- Always-present frame: identity, time axes, pose and heading. The pose is
    -- sent every packet (even though it is derivable from distance) so the
    -- client can re-anchor its spline route on world truth after a switch
    -- throw or a chunk reload -- distance alone is ambiguous across routes.
    local s = {
        id = e.id, tick = ServerTrain.ticks,
        simTime = ServerTrain.ticks * STEP_SEC,
        wall = lastWallMs, game = gameAgeHours(),
        -- `rk` is decided by the CALLER, per player: see rebaseFor / markResync above.
        -- It used to be `ctx.full or e._resyncFlag`, and that second term was true for
        -- the life of the record -- which is what made the whole of doc §6 dead code.
        rid = e.routeId, rk = rebase and true or false,
        drv = e.driver, pax = e.passengers or {},
        v = e.drive.v, ne = e.drive.notchEff, bl = e.drive.brakeLevel,
        x = e.animal:getX(), y = e.animal:getY(), z = e.animal:getZ(),
        dx = e.dirX, dy = e.dirY, dr = e.derailed and true or false,
        lc = e._lastCmdSeq or 0,
    }
    -- `ar` = how far this snapshot's SIM stands behind the server's wall clock, in ms (run 4 #12,
    -- 2026-10-22, the second solo measurement). After a frame longer than MAX_FRAME the sim pays its
    -- arrears over the next frames (onFrame's work budget), and every snapshot sent meanwhile describes
    -- her up to CATCHUP_MAX (1 s) in the past -- at 28 m/s that is 6-22 tiles, which is exactly the errD
    -- of the driver's rollbacks in that log. The driver's client predicts in real time, so it adds
    -- v x ar to the server's mileage before comparing. A FRAME field like `lb`, sent only past
    -- BACKLOG_WIRE_MIN: an ordinary frame leaves less than one step (16.7 ms) owed, so a server that keeps
    -- up -- and tests/golden/wire_single.txt -- puts nothing new on the wire.
    if ServerTrain.BACKLOG_WIRE then
        local ar = ServerTrain._backlog or 0
        if ar >= (ServerTrain.BACKLOG_WIRE_MIN or 0.02) then
            s.ar = math.floor(ar * 1000 + 0.5)
            ServerTrain.backlogSent = (ServerTrain.backlogSent or 0) + 1
            if s.ar > (ServerTrain.backlogWorst or 0) then ServerTrain.backlogWorst = s.ar end
        end
    end
    -- (AV) `lb` = the cab locker is about to change address; every seated client must
    -- stop accepting transfers to or from it until the move has happened. OMITTED WHEN
    -- FALSE, which is the wire's own grammar (absence means the default) -- so it costs
    -- nothing at all except during the <=1 s of a leash hold, and
    -- tests/golden/wire_single.txt, whose locker never drifts, is byte for byte what it
    -- was. See RR_ServerLocker's leash header for why a hold exists rather than a
    -- careful move.
    if e.lockerHold then s.lb = true end
    -- 5c-2: `dk` -- the men riding this train's car decks (online id, car id, their point in the car's
    -- frame). A FRAME field like `lb`: present in every packet while anybody rides, absent = nobody --
    -- so a train nobody rides in (every bare locomotive, the golden) is byte for byte what it was.
    local dk = ServerTrain.deckWire and ServerTrain.deckWire(e)
    if dk then s.dk = dk end
    -- Task 3.H W7-0 (LOCO_WALK_DESIGN §11, owner's decision 1): HER cab doors -- `ld` = RR_CarDoor.bits of
    -- her own unit (bit 1 door F, bit 2 door R going open), `ldh` = its healthWire. FRAME fields like `dk`:
    -- in every packet while either door is off its default (open or opening, damaged, rebuilt, gone),
    -- absent while both are whole and shut -- so every ordinary locomotive and tests/golden/wire_single.txt
    -- are byte for byte what they were. Not change-only, because our wire is not ordered (run 4 #12).
    -- Her unit is the head, which RR_Consist.encodeWire skips and which a bare locomotive has no `u` for.
    if ServerTrain.locoDoorWire then
        local ld, ldh = ServerTrain.locoDoorWire(e)
        if ld then s.ld = ld end
        if ldh then s.ldh = ldh end
    end
    local dist = e.distance or 0
    if ctx.full then
        -- FULL snapshot (first sight, re-entry after FULL_GAP, ready/reboard):
        -- absolute distance + every engine/light field, tagged resync so the
        -- client discards its interpolation buffer and re-bases on truth.
        s.dist = dist
        s.t, s.r, s.b = e.throttle, e.reverser, e.brakeInput
        s.eo, s.ep, s.wt = e.engine.running and true or false, e.engine.phase, e.engine.warmupTime
        s.ef, s.eb, s.ec = e.engine.fuel, e.engine.battery, e.engine.condition
        -- `eq` = stale diesel (2026-08-17, the other half of defect (F)).
        --
        -- CORRECTED 2026-08-19: this comment used to open "THE CLIENT ROLLS THE CATCH:
        -- Engine.tryStart runs in RR_Ride ... the server has no tryStart at all". That
        -- was true when it was written and it was the reason multiplayer had no start
        -- sequence -- RR_Ride's engine machine sits behind an early return on a
        -- connected client, so in fact NEITHER side rolled anything and the server
        -- answered a start command with forceStart. The catch is rolled HERE now
        -- (updateStart), against the server's own copy of the state, which is where
        -- fuelQuality was always kept anyway.
        --
        -- It still travels, and it is worth more than it looks: the driver's cab reads
        -- it in RR.Ride.startReport() -- "what will she do if I press it" -- and a HUD
        -- that could not see stale diesel would quietly disagree with the log line the
        -- server sends him after the attempt.
        s.eq = e.engine.fuelQuality
        -- `epr`/`ecr` = the start sequence's own two timers (2026-08-19). The control
        -- stand's throttle quadrant doubles as the starter while the diesel is off and
        -- fills from primeTime / crankTime (RR_HudModel), so without these the bar sat
        -- at zero through the whole prime and the whole crank -- the panel saying
        -- nothing is happening while the pump hums, which is the exact reading that
        -- made this defect look like a freeze in the first place.
        --
        -- OMITTED WHEN ZERO, which is the spec's own grammar for a full packet:
        -- absence means the DEFAULT, and the default of both is 0 (Engine.newState).
        -- So they cost nothing at all except during the ~3.1 s of a live start -- and
        -- tests/golden/wire_single.txt, whose locomotive never cranks, is byte for byte
        -- what it was. They change every tick while they are alive, exactly as `wt`
        -- does through a warm-up, and are change-only in the delta like everything else.
        if (e.engine.primeTime or 0) ~= 0 then s.epr = e.engine.primeTime end
        -- `fc` = the FRAME (REPAIR_DESIGN §7): the `epr` grammar -- omitted from a full packet
        -- while it is the default (1.0), so a locomotive nobody has hit costs nothing and
        -- tests/golden/wire_single.txt stays byte for byte what it was.
        if (e.engine.frame or 1) ~= 1 then s.fc = e.engine.frame end
        -- `hc` = traction HELD by the 3e permit (step 4g): the `fc` grammar -- omitted from a
        -- full packet while false, so a train nobody is refused (and every bare locomotive)
        -- is byte for byte what it was. It is what a PASSENGER's client predicts by: the gate
        -- is the DRIVER's permit, which no other client can read.
        if e._consistHeld and e.driver then s.hc = true end
        -- `st` = STRANDED (Task 3.E §3.3): no registered rail under her, so she holds. The `hc`
        -- grammar -- omitted while false, so a train on rails (all of them, until a track mod is
        -- removed) is byte for byte what it was. The client predicts the hold from it.
        if e.stranded then s.st = true end
        if (e.engine.crankTime or 0) ~= 0 then s.ecr = e.engine.crankTime end
        s.hd, s.cb = e.lightState.head, e.lightState.cab and true or false
        s.fs = e.faceSign
        -- COMPOSITION (M2, wire spec docs/MP_WIRE_PROTOCOL.md §3). The full packet
        -- is self-describing, so it is the one place composition can travel
        -- implicitly: `u` present is the whole consist, head first; `u` ABSENT
        -- means the consist is the head alone. Consist.encode returns nil at
        -- length one, so today's single locomotive puts exactly the pre-M2 bytes
        -- on the wire -- the acceptance invariant of this step. Composition is
        -- never in the delta branch below; between full packets it changes only
        -- through the discrete "consist" event.
        -- 4c (E8): each car's condition and wreck ride with it (`c` / `w`, absent at their
        -- defaults) -- a bare locomotive's `u` is still nil, so the golden is unchanged
        s.u = Consist.encodeWire(e.units)
        -- THE RE-RAILING JOB (Task 2.M slice 2). Three small integers -- the phase, the
        -- pass inside it and how many attempts have failed -- and without them a client
        -- cannot draw the menu entry, its label, the tooltip's process map or the cab
        -- slice for the pull, because all four are functions of the job.
        --
        -- OMITTED WHILE NOTHING IS BANKED, which is this document's own grammar rather
        -- than an optimisation (MP_WIRE_PROTOCOL 3.4, the `epr`/`ecr` rule): absence in a
        -- full packet means the DEFAULT, and the default of all three is Rerail.newJob().
        -- `started` is exactly that test. So a locomotive nobody has ever worked on --
        -- which is every locomotive in the world until somebody derails one and picks up
        -- a jack -- puts NOTHING on the wire, and tests/golden/wire_single.txt is byte for
        -- byte what it was.
        if Rerail then
            local j = e.job or Rerail.newJob()
            if Rerail.started(j) then s.js, s.jp, s.jf = j.stage, j.pass, j.fails end
            -- run 4 #15: who is on her crew ("oid:stage[c],..."), absent while nobody is
            if e.rerailCrew then s.jc = e.rerailCrew end
        end
    else
        -- Delta is relative to what THIS player last received (per-player
        -- tracker), so a MID/FAR-rate client still decodes exact positions.
        -- No baseline -> absolute distance (client drops it until then anyway).
        local base = last and last.dist
        local deltaMm = base and math.floor((dist - base) * 1000 + 0.5) or nil
        -- int16 range (+-32.767m) is far larger than any per-tick motion; a
        -- teleport / derail / re-anchor falls outside it and degrades to a
        -- full distance + resync, which is exactly the recovery we want.
        if deltaMm and deltaMm >= -32767 and deltaMm <= 32767 then s.d = deltaMm
        else s.dist = dist end
        s.c = controlsByte(e)
        -- Engine/lights fields are change-only in the delta stream: the client
        -- keeps its last value when the key is absent, so a 4Hz FAR client
        -- still tracks fuel/headlight/faceSign without paying for them every
        -- packet. `last` caches the previously-sent values for this player.
        if not last or (e.engine.running and true or false) ~= last.eo then s.eo = e.engine.running and true or false end
        if not last or e.engine.phase ~= last.ep then s.ep = e.engine.phase end
        if not last or e.engine.fuel ~= last.ef then s.ef = e.engine.fuel end
        if not last or e.engine.battery ~= last.eb then s.eb = e.engine.battery end
        if not last or e.engine.condition ~= last.ec then s.ec = e.engine.condition end
        if not last or (e.engine.frame or 1) ~= last.fc then s.fc = e.engine.frame or 1 end
        do
            local held = (e._consistHeld and e.driver) and true or false
            if not last or held ~= last.hc then s.hc = held end
            local st = e.stranded and true or false
            if (last and st ~= (last.st or false)) or (not last and st) then s.st = st end
        end
        -- Stale diesel changes only when the tank is topped up, so in a delta it is
        -- absent for whole sessions -- it costs nothing to carry and everything to omit.
        if not last or e.engine.fuelQuality ~= last.eq then s.eq = e.engine.fuelQuality end
        if not last or e.engine.warmupTime ~= last.wt then s.wt = e.engine.warmupTime end
        if not last or e.engine.primeTime ~= last.epr then s.epr = e.engine.primeTime end
        if not last or e.engine.crankTime ~= last.ecr then s.ecr = e.engine.crankTime end
        if not last or e.lightState.head ~= last.hd then s.hd = e.lightState.head end
        if not last or (e.lightState.cab and true or false) ~= last.cb then s.cb = e.lightState.cab and true or false end
        if not last or e.faceSign ~= last.fs then s.fs = e.faceSign end
        -- The job is change-only like everything else here: it moves once every ten game
        -- minutes at most, so between two passes it costs nothing and across a whole
        -- session of a locomotive nobody is working on it never appears at all. The
        -- tracker below is seeded on every packet (full ones included), so the first delta
        -- after a full one compares against what that full one meant rather than against
        -- nil -- which would have sent all three on a fresh job and moved the golden.
        if Rerail then
            local j = e.job or Rerail.newJob()
            if not last or j.stage ~= last.js then s.js = j.stage end
            if not last or j.pass  ~= last.jp then s.jp = j.pass  end
            if not last or j.fails ~= last.jf then s.jf = j.fails end
            -- run 4 #15: the crew, change-only; "" says it emptied (a delta's absence means unchanged)
            local jc = e.rerailCrew or ""
            if (last and jc ~= (last.jc or "")) or (not last and jc ~= "") then s.jc = jc end
        end
    end
    if last then
        -- Roll the tracker forward to what was just sent, so the next packet's
        -- delta and change-detection compare against THIS packet.
        last.tick = ServerTrain.ticks
        last.dist = dist
        -- ...and acknowledge the re-base epoch, but ONLY on a packet that actually
        -- carried the tag. A player skipped this tick (his band's cadence, or a
        -- broadcast that could not see his tracker) must still get his one `rk`.
        if rebase then last.rkEpoch = e._resyncEpoch or 0 end
        last.eo = e.engine.running and true or false
        last.ep = e.engine.phase
        last.wt = e.engine.warmupTime
        last.epr = e.engine.primeTime
        last.ecr = e.engine.crankTime
        last.ef = e.engine.fuel
        last.eb = e.engine.battery
        last.ec = e.engine.condition
        last.fc = e.engine.frame or 1
        last.hc = (e._consistHeld and e.driver) and true or false
        last.st = e.stranded and true or false
        last.eq = e.engine.fuelQuality
        last.hd = e.lightState.head
        last.cb = e.lightState.cab and true or false
        last.fs = e.faceSign
        if Rerail then
            local j = e.job or Rerail.newJob()
            last.js, last.jp, last.jf = j.stage, j.pass, j.fails
            last.jc = e.rerailCrew or ""
        end
    end
    return s
end
ServerTrain.wireState = wireState     -- the harness reads one packet without a tick (run 4 #15)

--------------------------------------------------------------------------
-- sendState(player): FULL, resync-tagged snapshot for one player (ready/reboard).
-- Unlike the banded broadcast, this pushes EVERY train unconditionally -- it is
-- the "welcome packet" a joining client needs to render anything at all, and it
-- doubles as the authoritative switch/station download (late joiners can never
-- keep predicting the default branch at a thrown switch, v1.0.4).
--------------------------------------------------------------------------
local function sendState(player)
    local states = {}
    local pid = player and player:getOnlineID()
    for _, e in ipairs(ServerTrain.active) do
        -- v1.0.5: a chunk-unloaded loco has nothing authoritative to send (its
        -- animal is not in the world); it re-enters the stream on re-bind.
        if e._unloaded then
            -- keep the per-player baseline untouched so the re-bind packet
            -- arrives as full+resync
        else
            -- Seed this player's per-train baseline so the next banded packet
            -- can be a delta instead of repeating a full snapshot.
            local last
            if pid then
                local pt = ServerTrain._clientState[pid]
                if not pt then pt = {}; ServerTrain._clientState[pid] = pt end
                last = pt[e.id] or {}
                pt[e.id] = last
            end
            -- The welcome packet is always FULL -- a joining client needs every field
            -- -- but it is only a RE-BASE for a player whose delta chain is actually
            -- broken. The client re-sends "ready" every ~300 ticks to catch late chunk
            -- streams (see the handler), so tagging this `rk` unconditionally meant a
            -- driver's own predicted position was thrown away and re-based on a
            -- latency-old number every five seconds, for ever. That is a lurch you can
            -- set a watch by, and it grows with speed.
            states[#states + 1] = wireState(e, { full = true, last = last, rebase = rebaseFor(e, last) })
            pushHistory(state(e))
        end
    end
    local args = { entities = states, reserves = stationsState(), switches = switchesState() }
    if player then sendServerCommand(player, "RailroaderMP", "state", args)
    else sendServerCommand("RailroaderMP", "state", args) end
end

--------------------------------------------------------------------------
-- Per-player distance-band broadcast (doc §7 LOD):
--   <= NEAR_RANGE : 20Hz delta stream (SNAPSHOT_EVERY)
--   <= MID_RANGE  : 10Hz delta stream (MID_EVERY)   -- still interpolated
--   <= FAR_RANGE  :  4Hz delta stream (FAR_EVERY)   -- still interpolated
--   beyond FAR    : no packets (client may skip rendering)
-- v1.0.5 (MP render lag): MID was 5Hz and FAR was 1Hz -- the client plays one
-- snapshot segment behind by design, so those bands rendered a full packet
-- interval behind the train's actual position (0.2s / up to 1s of visible lag).
-- Raised to 10Hz / 4Hz; the client's LAG_CAP bounds the playout delay on top.
-- First sight, or re-entry after a gap > FULL_GAP ticks, sends a FULL packet
-- so the client re-bases its interpolation buffer on truth.
--------------------------------------------------------------------------
-- nearestUnitD2(e, px, py): the squared distance from a player to the NEAREST UNIT of the
-- train (step 4a, audit E10). The band used to be measured to HER animal, and a train of eight
-- cars is ~125 tiles long against FAR_RANGE 100: a player standing at the tail was told nothing
-- about a train whose replicas stood in front of him, unposed. A unit's pose (u.pose, written by
-- applyPose / pinWreck for every unit, bound or not) is where it is; her animal is the fallback
-- for a record that has not been posed yet. With one unit this is her own position -- the same
-- number the band always used, so a bare locomotive's wire is byte for byte what it was.
local function nearestUnitD2(e, px, py)
    local best
    -- e.units and not unitList(): that helper is declared further down this file, and a local
    -- called above its own line is a nil global (hard rule 2)
    for _, u in ipairs(e.units or {}) do
        local p = u.pose
        if p and p.x then
            local dx, dy = px - p.x, py - p.y
            local d2 = dx * dx + dy * dy
            if not best or d2 < best then best = d2 end
        end
    end
    if not best then
        local dx, dy = px - e.animal:getX(), py - e.animal:getY()
        best = dx * dx + dy * dy
    end
    return best
end

ServerTrain.CATCHUP_FRESH_ONLY  = true
ServerTrain.CATCHUP_FRESH_STEPS = 6       -- the last steps of a frame that may send (an ordinary frame is 6)
ServerTrain.BACKLOG_WIRE        = true    -- `ar` on the wire (see wireState); false = the old packets
ServerTrain.BACKLOG_WIRE_MIN    = 0.02    -- s: under this the sim is "keeping up" and `ar` is omitted
ServerTrain._backlog            = 0       -- s: the sim's arrears AFTER the frame's own steps (onFrame)
-- WRITE ONCE A FRAME (run 4 #12, 2026-10-22, the fifth solo run). A dedicated server's frame is ~100 ms and
-- runs ~6 sim steps; the engine updates and sends its objects only BETWEEN frames, so a position written to
-- an animal (the cars, the collider chain, the seated men) on any step but the last was overwritten before
-- anybody saw it. The simulation (poses, crush, obstacles, couplings) still runs every step on the computed
-- poses; only the WRITES wait: the frame's last step, every step a snapshot may leave (it reads the head
-- animal's x/y), and the reacquire tick (it measures the animals against the records). Outside the paced
-- loop (_stepsLeft nil) every step writes. ServerTrain.WRITE_PER_FRAME = false -> every step, as before.
ServerTrain.WRITE_PER_FRAME = true
ServerTrain.WHEELS_EVERY    = 6       -- sim steps between the wheels' looks at the points (10 Hz)
ServerTrain.PHYSICS_REALTIME = true   -- a sim step is a real 1/60 s of physics (see onFrame)
ServerTrain.writesSkipped   = 0
function ServerTrain.writeStep()
    if not ServerTrain.WRITE_PER_FRAME then return true end
    local left = ServerTrain._stepsLeft
    if left == nil or left <= 0 then return true end
    local t = ServerTrain.ticks
    if t % SNAPSHOT_EVERY == 0 or t % 60 == 1 then return true end
    if ServerTrain._wsTick ~= t then         -- counted once per STEP, not once per caller
        ServerTrain._wsTick = t
        ServerTrain.writesSkipped = ServerTrain.writesSkipped + 1
    end
    return false
end
ServerTrain.catchupSkipped      = 0
local function broadcastStates()
    if ServerTrain.ticks % SNAPSHOT_EVERY ~= 0 then return end
    -- A CATCH-UP FRAME SENDS ONLY ITS FRESH SNAPSHOTS (run 4 #12, item 5 -- owner's choice A,
    -- 2026-10-22). After a stall the next frame runs every missed step at once, and a snapshot from each
    -- third of them reached the driver in one burst whose OLDEST was a stall behind the truth: his
    -- prediction was rolled back to it and then forward again (harness_mprider: a 0.7 s stall at 14 m/s,
    -- 2 rollbacks as sent before, none like this). Only the frame's last CATCHUP_FRESH_STEPS steps send;
    -- an ordinary frame (six steps) is untouched, and a delta stays exact (it is taken from the last
    -- packet SENT to that player). onFrame's loop always ends at `_stepsLeft` 0, so a command's broadcast
    -- between frames is never held back.
    -- Knob ServerTrain.CATCHUP_FRESH_ONLY = false -> every catch-up step sends, as before.
    local left = ServerTrain._stepsLeft
    if ServerTrain.CATCHUP_FRESH_ONLY and left and left >= (ServerTrain.CATCHUP_FRESH_STEPS or 6) then
        ServerTrain.catchupSkipped = (ServerTrain.catchupSkipped or 0) + 1
        return
    end
    -- One pass over players x active trains per 20Hz slot: compute the distance
    -- band for this player, and only when this tick is a multiple of the band's
    -- cadence build the packet. Trains beyond FAR_RANGE produce no packet at
    -- all (zero bandwidth), and re-enter with a full+resync (gap > FULL_GAP).
    local players = getOnlinePlayers()
    if players then
        for i = 0, players:size() - 1 do
            local p = players:get(i)
            local pid = p and p:getOnlineID()
            if pid then
                local states = {}
                for _, e in ipairs(ServerTrain.active) do
                    if not e._unloaded then
                        local d2 = nearestUnitD2(e, p:getX(), p:getY())
                        local rate = 0
                        if d2 <= NEAR_RANGE * NEAR_RANGE then rate = SNAPSHOT_EVERY
                        elseif d2 <= MID_RANGE * MID_RANGE then rate = MID_EVERY
                        elseif d2 <= FAR_RANGE * FAR_RANGE then rate = FAR_EVERY end
                        if rate > 0 and ServerTrain.ticks % rate == 0 then
                            local pt = ServerTrain._clientState[pid]
                            if not pt then pt = {}; ServerTrain._clientState[pid] = pt end
                            local last = pt[e.id]
                            local gap = ServerTrain.ticks - (last and last.tick or -1e9)
                            -- FULL when we have no baseline for this player, or
                            -- when the gap is old enough that the delta chain
                            -- could be broken (player walked out of range and
                            -- back in). FULL seeds the baseline and resyncs.
                            -- A RE-BASE FORCES A FULL PACKET, and that is the wire's own
                            -- grammar rather than a saving: `rk` tells the client to throw
                            -- its buffer away and start again from this packet, and only a
                            -- full packet carries an absolute `dist` to start again FROM.
                            -- A delta is measured against the very baseline it would be
                            -- telling the client to discard.
                            local full = (not last) or gap > FULL_GAP
                                         or (last.rkEpoch or 0) < (e._resyncEpoch or 0)
                            -- The A/B knob tags the packet WITHOUT making it full, because
                            -- what it exists to reproduce is the pre-fix wire exactly:
                            -- `rk` riding on ordinary DELTAS. Forcing full packets as well
                            -- would be a different, heavier thing wearing the same name --
                            -- and an A/B that changes two variables measures neither.
                            local rebase = full or ServerTrain.RESYNC_EVERY_PACKET
                            if not last then last = {}; pt[e.id] = last end
                            states[#states + 1] = wireState(e, { full = full, last = last, rebase = rebase })
                        end
                    end
                end
                if #states > 0 then
                    sendServerCommand(p, "RailroaderMP", "state",
                        { entities = states, reserves = stationsState() })
                end
            end
        end
    end
    -- Keep the authoritative snapshot ring warm for gap re-sync requests:
    -- history[] is a ring of the last HISTORY_MAX full states; a starved client
    -- requests "resync" and receives every retained tick newer than its own.
    for _, e in ipairs(ServerTrain.active) do
        if not e._unloaded then pushHistory(state(e)) end
    end
end

--------------------------------------------------------------------------
-- THE CONSIST (M2). A record is a HEAD plus a list of units; today that list has
-- length one and `e.animal` / `e.id` are aliases of the head's, so every call
-- site that was written for a single locomotive keeps working unchanged. What
-- changed is that everything which puts a body somewhere -- pose, seats, alpha,
-- the collider wall, save/adopt/rebind -- now walks `e.units` instead of reaching
-- for `e.animal`.
--
-- HEAD_SEATS is where MAX_PASSENGERS meets the pure model: the locomotive seats
-- the driver plus its passengers, a car (when one exists) declares its own, and
-- RR_Consist numbers them consecutively. Passing it in rather than writing 6 into
-- RR_Consist is what stops the two drifting.
--------------------------------------------------------------------------
local HEAD_SEATS = 1 + MAX_PASSENGERS

-- unitList(e): the consist, or a stand-in head for a record that somehow reached
-- the sim without one. FAIL-SAFE BY CONSTRUCTION, and the reason is worth stating:
-- every walk below replaced a line that used e.animal directly, so an empty list
-- would not degrade the locomotive -- it would make her stop being posed, walled
-- or pinned at all. A missing list must cost the cars, never the engine.
local function unitList(e)
    if e and e.units and #e.units > 0 then return e.units end
    if e and e.animal then
        e._fallbackUnit = e._fallbackUnit or { kind = "loco", offset = 0, seats = HEAD_SEATS }
        e._fallbackUnit.id, e._fallbackUnit.animal = e.id, e.animal
        return { e._fallbackUnit }
    end
    return {}
end

local function unitSize(u)
    local v = 0.7
    if u and u.animal then pcall(function() v = u.animal:getAnimalSize() end) end
    return v
end

-- unitPose(e, u): where THIS unit stands. One route, one scalar, one offset --
-- the whole reason a consist costs the hot path nothing.
-- calibrated(p): add the per-direction alignment offset to a freshly built pose.
--
-- SHARED FACT, BOTH SIDES (owner's call, 2026-08-19: the offset is a property of the
-- world, not of the viewer). Singleplayer has applied it since v1.0 in
-- RR_TrainEntity.applyPose; multiplayer applied it NOWHERE, so the carbody was drawn up
-- to 0.57 tiles off the rails and by a different amount on every heading -- the table is
-- indexed by heading. Full note in shared/Railroader/RR_Calib.lua.
--
-- IT GOES ON THE POSE PRODUCER, not on the draw, and that is the whole point of doing it
-- this way: everything downstream inherits it in one stroke -- the animals, the collider
-- chain, the crush footprint, the obstacle gauge, and (server side) the x/y that goes on
-- the wire. Correcting only where the model is drawn would have left the physical wall
-- half a tile from the visible plating.
--
-- Only ever called on a pose the caller has JUST built, never on a stored one: the offset
-- is not idempotent, and applying it twice to the same table would drift by half a tile a
-- frame. That is why it lives on the producer and not in the pose consumers.
local function calibrated(p)
    if not (p and RR.Calib and RR.Calib.offsetFor) then return p end
    local ox, oy, oz = RR.Calib.offsetFor(p.dirX or 0, p.dirY or 0)
    p.x, p.y, p.z = p.x + ox, p.y + oy, p.z + (oz or 0)
    return p
end

-- The chord half-length is the UNIT's (Task 3.B-1): a car declares its own wheelbase in
-- RR_Consist.KINDS, and the locomotive -- or any kind that declares none -- falls back to
-- RR_Body's. One rule for this file, RR_MPClient and singleplayer's RR_Cars.
local function unitPose(e, u)
    return calibrated(
        Spline.bodyPose(e.route, Consist.unitDistance(e.distance, u),
                        Consist.halfWheelbase(u, Body.halfWheelbase(unitSize(u)))))
end

-- THE HEAD IS WHEREVER SHE STANDS IN THE LIST (step 4a, 2026-09-21; audit A1-A3). Since
-- singleplayer's sub-step 3g the list is in ROUTE ORDER and cars coupled at her nose stand in
-- front of her at negative offsets, so "unit 1" is a car in such a train. Every place this
-- file meant "the locomotive" asks RR_Consist.head / refIndex -- the one rule, which answers
-- unit 1 for every train that has nothing in front of her, i.e. every train before 4a.
local function pose(e)
    return unitPose(e, Consist.head(unitList(e)))
end

--------------------------------------------------------------------------
-- bindUnits(e, units): adopt a unit list onto the record, resolving each unit's
-- animal handle and re-pointing the head aliases. Units whose animal is not in
-- the loaded cell keep their id and get their handle on the next reconcile --
-- an unstreamed chunk is not evidence of loss (the cab locker's lesson).
--------------------------------------------------------------------------
-- carOnly: the id names a CAR -- only a car body may answer (rrCar on its modData); an engine
-- animal id is a random number under 10000 and a truck, a door or a cow can carry the same one
local function findAnimal(id, carOnly)
    if id == nil then return nil end
    local animals = getCell() and getCell():getAnimals()
    if not animals then return nil end
    for index = 0, animals:size() - 1 do
        local a = animals:get(index)
        if a and a:getAnimalID() == id then
            if not carOnly then return a end
            local md = a:getModData()
            if md and md.rrCar == true then return a end
        end
    end
end

-- carState(u): A CAR'S OWN STATE MEETS ITS ANIMAL (step 4c, audit C2). The first time a car is
-- bound to a body its condition and wreck are READ off that body's modData (RR_Consist.readUnit --
-- the save singleplayer writes too, so a world carried over from solo keeps its wrecks). After
-- that the record is the authority: a strike on a car whose body is out of the loaded cell is
-- kept on the unit and WRITTEN to the body the moment it binds (`_stateDirty`), never overwritten
-- by the older save. Nothing here runs per tick -- it answers on the bind only.
local function carState(u)
    local a = u and u.animal
    if not a then return end
    if u._stateDirty then
        u._stateDirty = nil
        pcall(function() Consist.writeUnit(a:getModData(), u) end)
    elseif not u._stateRead then
        u._stateRead = true
        pcall(function()
            Consist.readUnit(a:getModData(), u, function() return a:getX(), a:getY() end)
        end)
    end
    -- ...AND ITS RE-RAILING JOB (step 4f), on its own flags: a strike on an unbound car marks the
    -- STATE dirty, and writing the job from a record that never read it would clear a job the save
    -- holds. The job is read once, on the first bind, unless a pass was banked while it was away.
    ServerTrain.carJobBind(u)
end

local function bindUnits(e, units)
    e.units = units
    local h = Consist.refIndex(units)
    for i, u in ipairs(units) do
        if not u.animal and u.id ~= nil then
            if i == h and e.animal and e.animal:getAnimalID() == u.id then u.animal = e.animal
            else u.animal = findAnimal(u.id, true) end
        end
        if i ~= h then carState(u) end
    end
    local head = units[h]
    if head then
        if head.animal then e.animal = head.animal end
        e.id = head.id
    end
    e._consistKey = Consist.key(units)
    return e.units
end

-- MOVED UP HERE 2026-09-04, and it is the `local function` scope rule this project has
-- now paid for four times (RR_Sound's bellGain, RR_ServiceActions' applyDepotCan,
-- Work.spend, this): a local is in scope only from its own line down, so ServerTrain.wreck
-- calling these from a thousand lines above would resolve them as nil GLOBALS and throw at
-- the one moment they exist to handle -- the derail itself.
--------------------------------------------------------------------------
-- dropStart(e): let go of the starter. Keeps the PRIME (a primed system stays
-- primed, so the next tap goes straight to the starter) and returns the phase to
-- "off" -- the same cleanup RR_Ride does the tick after its own latch goes. It
-- matters more here than there, because `ep` is ON THE WIRE: the phase IS what
-- every client hears, so leaving it at "cranking" would hum the starter loop over a
-- dead locomotive for the rest of the session.
--------------------------------------------------------------------------
local function dropStart(e)
    e._starting, e._startEnv, e._startPlayer = nil, nil, nil
    -- Engine.crankAbort: phase back to "off" AND the crank zeroed (2026-10-25) -- a broken
    -- crank banks nothing, so the next tap turns her from zero; the prime is kept. After a
    -- resolve tryStart has zeroed it already, so this is a no-op there.
    if e.engine and Engine.crankAbort then Engine.crankAbort(e.engine) end
end

--------------------------------------------------------------------------
-- dropStop(e): LET GO OF THE SHUTDOWN. The mirror of dropStart, and it did not
-- exist until (AW) -- which is the whole of that defect.
--
-- `_stopping` is a hand on a switch exactly as `_starting` is: the driver holds the
-- stop for SHUTDOWN_HOLD (1.4 s) and the diesel dies at the end of it. updateStart
-- already says what happens when there is no hand -- *"the driver walking away, being
-- thrown out, wrecking her, or her chunk streaming out from under the whole thing ends
-- the attempt: nobody is holding the starter"* -- but that line sits BELOW the stop
-- block, which returns before ever reaching it. So one of the two latches was covered
-- and the other ran on in an empty cab.
--------------------------------------------------------------------------
local function dropStop(e)
    e._stopping, e._stopHold = nil, nil
end

--------------------------------------------------------------------------
-- THE SERVER'S ADAPTER TO RR_Train (step 4c). RR_Train holds the rules -- who pays for a strike,
-- how it runs down the train, the cascade, which end of a car is thrown out -- and takes
-- everything that is a fact about a PROCESS as `io` (its header). This is the server's:
--   persistUnit  -- the car's own state onto its own animal (RR_Consist.writeUnit, the save
--                   singleplayer writes) and the `unit` event to every client; ON CHANGE only --
--                   RR_Train calls it from a strike, a derail and a lift, never per tick
--   rnd          -- the server's dice (the server rolls; the client never predicts a derail)
--   unitPose     -- a unit's rigid pose when it has none yet
--   wreckSound   -- cars came off and she did not: the derail bang AT THE UNIT THAT STRUCK
-- One table per record, built once: RR_Train is called from a strike, not per tick.
--------------------------------------------------------------------------
local function unitIndex(e, u)
    for i, x in ipairs(unitList(e)) do if x == u then return i end end
    return nil
end

-- sendUnit(e, u): S->C `unit` { id, i, a, c?, w? } -- one car's state changed (a strike, a derail,
-- a lift). `i` is the unit's place in the train and `a` its animal id, which the client checks
-- against its own list before it believes the index. Absent c / w mean 1.0 / on the rails, as in
-- the full packet (RR_Consist.wireState). A client out of range misses it and heals on the next
-- full packet, which carries the same fields.
function ServerTrain.sendUnit(e, u)
    local i = unitIndex(e, u)
    if not i then return end
    -- `j` too (run 5): readWire reads an absent job as "no job", so a unit event that left it out
    -- wiped every client's copy of a car's re-railing job and the next pass was refused PhaseMoved
    local c, w, j, d, dh, cb, n = Consist.wireState(u)
    sendServerCommand("RailroaderMP", "unit", { id = e.id, i = i, a = u.id, c = c, w = w, j = j, d = d, dh = dh, cb = cb, n = n })
end

function ServerTrain.ioFor(e)
    if e._io then return e._io end
    local io = {}
    io.persistUnit = function(u)
        u._stateRead = true                -- the record is the authority from here on
        if u.animal then
            u._stateDirty = nil
            pcall(function() Consist.writeUnit(u.animal:getModData(), u) end)
        else
            u._stateDirty = true           -- written the moment the body binds (carState)
        end
        ServerTrain.sendUnit(e, u)
    end
    io.rnd = function()
        local r = 0.5
        pcall(function() r = ZombRandFloat(0, 1) end)
        return r
    end
    io.log = function(line) print(line) end
    io.unitPose = function(rec, u) return unitPose(rec, u) end
    -- a car back on the rails has no re-railing job (RR_Train.rerailUnit, step 4f)
    io.clearJob = function(u) ServerTrain.setCarJob(e, u, nil) end
    io.wreckSound = function(rec, lead, absV)
        if Collision and Collision.impactEvent then
            Collision.impactEvent(rec, "hard", nil, absV, true, nil, lead)
        end
    end
    e._io = io
    return io
end

--------------------------------------------------------------------------
-- ServerTrain.wreck(e): put a derailed locomotive WHERE A DERAILED LOCOMOTIVE GOES.
--
-- Until 2026-08-19 the server set `e.derailed = true`, stopped the engine, and left it
-- there -- and the tick below skips posing a derailed record, so the animal stayed
-- exactly where it last was: on the rails, square to them, with DERAILED written under
-- the driver's panel (owner, in game: *"I hit the railcars ... but the locomotive just
-- stopped on the rails instead of turning as it should"*). Singleplayer has slid and
-- yawed her since Task 1.N step 6; the arithmetic simply lived in a client file the
-- server never loads. It is RR_Wreck.derailPose now, and this is the server's half.
--
-- Called ONCE, at the moment of the derail: the pose is then frozen, pinned every tick by
-- `pinWreck` and persisted, because it carries a random spread that must survive a reload
-- (a wreck that re-rolls its angle on every server restart is not a wreck, it is a
-- fidget). The keys are the ones `rerail` already clears -- they were designed for this
-- and nothing had ever written them.
--------------------------------------------------------------------------
function ServerTrain.wreck(e)
    if not (e and e.derailed and e.route) then return end
    -- A debug cruise dies with the locomotive (2026-08-22). Nothing downstream would
    -- act on the flag -- the tick skips a derailed record entirely -- but leaving it set
    -- means a `/rrrerail` afterwards puts a wreck back on the rails and she drives away
    -- from the admin who lifted her.
    e._cruise, e._cruiseNotch = nil, nil
    e._crewLog, e.rerailCrew = nil, nil     -- run 4 #15: a new wreck starts with no crew
    -- ...AND SO DO THE TWO LATCHES, HERE, AT THE EVENT (owner, 2026-09-04). `updateStart`
    -- used to drop them for as long as she was derailed, which was the same statement made
    -- as a standing state -- and a standing state refuses every press that comes AFTER the
    -- crash as well as the one that was in flight during it. Since Task 2.M the pull is
    -- worked from a wreck's cab with her diesel running, so those later presses are the
    -- mechanic. This is the edge: the crash made him let go, once.
    dropStop(e)
    dropStart(e)
    if e.derailPose then return end                    -- already frozen; never re-roll
    local on = unitPose(e, Consist.head(unitList(e)))
    if not on then return end
    local rnd
    pcall(function() rnd = ZombRandFloat(0, 1) end)
    -- STEP 4c (C4): HER side of the accordion (RR_Train.sideOf, by her index -- odd right, even
    -- left, so she folds against her neighbours) and her FRONT end in the direction she was going
    -- thrown out (RR_Wreck.impactSign over RR_Train.travelVec, the tick's `_travelSign` recorded
    -- before the contact zeroed the speed) -- singleplayer's TrainEntity.derail, line for line.
    -- A bare locomotive going forward is side +1 and sign +1: exactly the old pose.
    local hi = RR.Train.headIndex(e) or 1
    local side = RR.Train.sideOf(e, hi)
    local sign = nil
    local tx, ty = RR.Train.travelVec(e)
    if tx and RR.Wreck and RR.Wreck.impactSign then sign = RR.Wreck.impactSign(on.dirX, on.dirY, tx, ty) end
    local w = RR.Wreck and RR.Wreck.derailPose
        and RR.Wreck.derailPose(on, (RR.Wreck.DERAIL_OFFSET or 1.5) * side,
                                (RR.Wreck.DERAIL_YAW_DEG or 22) * side, rnd, sign)
    if not w then return end
    e.derailPose = w
    e.dirX, e.dirY = w.dirX, w.dirY
    print(string.format("[Railroader] loco %s DERAILED -- wreck pose (%.2f, %.2f) heading (%.3f, %.3f)",
          tostring(e.id), w.x, w.y, w.dirX, w.dirY))
end

--------------------------------------------------------------------------
-- THE FACING IS WRITTEN ON CHANGE, AND THE OBJECT WRITTEN TO IS REPLACED UNDER US
-- (owner, 2026-08-21: *"the carbody stands at an angle to the rails that is always the
-- same angle -- a parked locomotive, not a moving one; sit in her and drive and the wrong
-- angle holds until the first curve, then corrects itself"*).
--
-- Every clause of that is a term of the diagnosis, the way Yakov's *"only once the frost
-- set in"* was for the cab heat:
--
--   * "until the FIRST CURVE" names the mechanism outright. `Body.smoothFacing` returns
--     `changed` only once the heading has moved more than FACING_DEADBAND (0.17 deg), and
--     the two call sites -- this file and RR_MPClient -- write the angle ONLY then. On a
--     straight and at a stand `changed` is false for ever. So the write path was never
--     broken; there was no OCCASION to write.
--   * "always the same angle" says the angle is not ours at all but an engine default:
--     an AnimationPlayer coming out of its pool is reset to angle 0 (onReleased), and
--     NetworkCharacterAI.direction is born (1, 0). Both are zero radians.
--   * "PARKED, not moving" says who is writing it instead. On a client the engine
--     re-derives a stationary remote animal's facing from the wire every frame --
--     IsoPlayer.updateRemotePlayer:6890-6896, `if (!isPlayerMoving) { DirectionFromVector
--     (networkAi.direction); setForwardDirection(networkAi.direction); }`, where
--     `isPlayerMoving` is "further than 0.2 tiles from the network target". Moving, that
--     branch never runs and our writes stand; parked, the engine wins every frame. And
--     `networkAi.direction` is this server's own animal, `getDirectionAngleRadians()`
--     (NetworkPlayerAI:152). **So the drawn yaw of a parked locomotive is not what the
--     client wrote -- it is what THIS object's forwardDirection says.**
--
-- Which puts the defect here. `rebind` (chunk unload/reload) re-points the record at a
-- FRESH Java object and re-poses it, but `bindUnits` re-uses the same unit tables, and a
-- grep for `_visDir` in this file returned nothing: the smoothing filter's state is not
-- cleared anywhere, on any path. Fresh object, unchanged heading, no write -- and the
-- object keeps whatever facing the engine constructed or loaded it with, for as long as
-- she stands on straight track.
--
-- THE FIX IS NOT "CLEAR THE FILTER IN rebind". That mends one path and leaves the class:
-- the object can be replaced by anything the engine does, and this project has now met
-- that shape three times (the cab locker's handle, MP defect (D)'s ghost carbodies, and
-- this). So the write rule gains two reasons beside `changed`:
--
--   (1) THE OBJECT IS NOT THE ONE WE WROTE TO. `u._faceAnimal` remembers the handle the
--       facing was last written to; a different handle is a re-bind by definition,
--       whoever caused it and whether or not anybody noticed.
--   (2) ONCE A SECOND, WHAT WE WROTE IS NO LONGER THERE. Cheap (one call per unit per
--       second) and it is the only guard that survives a cause nobody has thought of --
--       including the engine writing over us, which is precisely case (1) of the report.
--
-- The deadband is untouched, and that matters: it exists because re-snapping the angle
-- every tick re-triggers the clip-less animation state machine and reads as stutter at a
-- crawl (see Body.smoothFacing). A correctness check at 1 Hz does not bring that back --
-- and the TRUCKS have been writing this same call every frame since 3.C with no stutter
-- reported, which is the other half of why the bug was findable at all: the bogies stood
-- right while the body did not, because they write sixty times a second and she wrote
-- once per bind.
--
-- `FACING_CHECK_TICKS = 0` disables the heartbeat (leaving the object-identity half),
-- which is what makes this an A/B rather than a hope.
--------------------------------------------------------------------------
ServerTrain.FACING_CHECK_TICKS = 60     -- server ticks between correctness checks
ServerTrain.FACING_TOLERANCE   = 2.0    -- deg: further than this and the object is re-told
ServerTrain.facingFixes        = 0      -- how often the check has had to correct one

local function readDirDeg(a) return a:getDirectionAngle() end
local function readAnimDeg(a) return a:getAnimAngle() end

-- faceOff(a, dirX, dirY) -> degrees this animal's own forward direction is away from the
-- heading we mean it to have, or nil if it cannot be read. The VECTOR, not the animation
-- player: the vector is what NetworkPlayerAI puts on the wire, and the wire is what every
-- client's engine then writes into its own copy of her.
local function faceOff(a, dirX, dirY)
    if not (a and Body.facingOffDeg) then return nil end
    local ok, deg = pcall(readDirDeg, a)
    if not ok then return nil end
    return Body.facingOffDeg(deg, dirX, dirY)
end

-- faceWrite(u, a, dirX, dirY, changed) -> true when the angle must be written.
local function faceWrite(u, a, dirX, dirY, changed)
    if changed then return true end
    if u._faceAnimal ~= a then return true end          -- (1) a fresh object under us
    local every = ServerTrain.FACING_CHECK_TICKS or 0
    if every <= 0 then return false end
    u._faceCheck = (u._faceCheck or 0) + 1
    if u._faceCheck < every then return false end
    u._faceCheck = 0
    local off = faceOff(a, dirX, dirY)
    u._faceOff = off
    if off and off > (ServerTrain.FACING_TOLERANCE or 2.0) then   -- (2) it did not stick
        ServerTrain.facingFixes = (ServerTrain.facingFixes or 0) + 1
        -- Said out loud, and THROTTLED. The first few name the mechanism (this is a rare
        -- event: an object replaced under us, or somebody writing over us); a writer that
        -- fights us every second would otherwise put a line a second in the log for the
        -- rest of the session, which is how a diagnostic becomes noise nobody reads. The
        -- COUNTER is the instrument -- `fixes=` in the dump -- and it never throttles.
        local n = ServerTrain.facingFixes
        if n <= 5 or n % 60 == 0 then
            print(string.format("[Railroader] loco %s: the facing did not stick -- the object"
                  .. " reads %.2f deg off the rails; re-writing it (fix #%d).",
                  tostring(u.id), off, n))
        end
        return true
    end
    return false
end

-- faceDone(u, a, dirX, dirY): remember what was written, and to WHICH object.
local function faceDone(u, a, dirX, dirY)
    u._faceAnimal = a
    u._wroteDirX, u._wroteDirY = dirX, dirY
    u._faceCheck = 0
end

--------------------------------------------------------------------------
-- pinWreck(e): hold every unit at the frozen wreck pose.
--
-- Per tick, like singleplayer's tickDerailed, and for the same reason: the animal is a
-- world object that other things move (a chunk cycle re-creates it; the animal manager
-- can nudge it), and a wreck that drifts back onto the rails over a session would be the
-- original bug wearing a slower hat. The snapshot reads x/y straight off the animal, so
-- pinning here is also what puts the wreck on the wire.
--
-- Trailing units are carried RIGIDLY off the head's frozen frame -- the same rule the
-- trucks follow for a derailed loco -- rather than re-sampled from the route, which would
-- leave them neatly on the rails behind a locomotive lying beside them.
--------------------------------------------------------------------------
-- pinAt(u, a, w): hold ONE unit's body at a frozen pose `w` {x, y, z, dirX, dirY} -- position every tick,
-- heading ONCE per object. A wreck's yaw is not one of the eight iso directions, and
-- setTargetAndCurrentDirection snaps an enum copy of it (setForwardIsoDirection) beside the exact
-- vector -- so re-writing it every tick keeps the engine's turning state machine chasing an angle
-- it can never reach, on a model with no turning clip. Full note in RR_MPClient
-- (WRECK_FACING_ONCE). ...and "once" is per OBJECT, not per record: a wreck that streams back as
-- a fresh Java object would otherwise never be turned at all, and unlike a live locomotive it can
-- never heal on a curve. faceWrite carries that test, and the 1 Hz check with it.
-- holdStill(a): EVERY UNIT'S AI IS HELD STILL, EVERY TICK -- a car's too (owner, in game
-- 2026-09-22, the 4c run: *"sometimes a car turns off the rails for a few seconds, then stands
-- parallel again"*; and the R1 run's 1 769 facing corrections, every one a car, never her).
-- BaseAnimalBehavior.wanderIdle RELEASES blockMovement by itself once `blockedFor` passes 8000
-- (game-time multiplier units, a few minutes): `blockMovement = false` -- and setBlockMovement(true)
-- does NOT reset that counter. HER block is re-asserted every tick in stepOnce, so she gets one
-- free tick per timeout and never shows it; a car's was set ONCE, at birth and at a re-bind, so
-- after the timeout its AI woke up for good, walked towards a random target (AnimalWalkState
-- writes the forward direction) and the 1 Hz facing check dragged it back: the car turning away
-- and back on every client. Singleplayer never met it -- RR_Cars re-asserts the block per frame.
local function holdStill(a)
    local b = a:getBehavior()
    if b then b:setBlockMovement(true) end
end

-- The heading written is the DRAWN one: a car turned end for end (`u.f`) is told the opposite of its
-- route-frame pose, as applyPose does (run 4 #12/#22 -- see the note there).
local function pinAt(u, a, w)
    pcall(function() a:setX(w.x); a:setY(w.y); a:setZ(w.z or 0) end)
    local dx, dy = w.dirX, w.dirY
    if u.f == true then dx, dy = -(dx or 0), -(dy or 0) end
    local turned = (u._wroteDirX ~= dx or u._wroteDirY ~= dy)
    if turned or faceWrite(u, a, dx, dy, false) then
        pcall(function() a:setTargetAndCurrentDirection(dx, dy) end)
        faceDone(u, a, dx, dy)
    end
end

local function pinWreck(e)
    local w = e and e.derailPose
    if not w then return end
    -- EVERY UNIT AT ITS OWN POSE (step 4c, E8). Until 4c there was no per-unit wreck on a server,
    -- so a derailed RECORD laid its cars out along her frozen heading. Now each unit is what it
    -- physically is, singleplayer's rule: SHE is at the wreck pose; a car the cascade took off is
    -- at its own frozen `u.wreck`; a car it did not stands on the rails at its own mileage (she
    -- came off, it did not). `u.rigid` is the ONE NAME of a unit's physical pose (RR_Body.trainPose
    -- reads `u.wreck or u.rigid`); `u.pose` stays for pinChain, the seats and the wire.
    local units = unitList(e)
    local h = Consist.refIndex(units)
    for i, u in ipairs(units) do
        local wp
        if i == h then
            wp = { x = w.x, y = w.y, z = w.z or 0, dirX = w.dirX, dirY = w.dirY }
            u.rigid = wp
        elseif u.wreck then
            wp = u.wreck
            u.rigid = unitPose(e, u)
        else
            wp = unitPose(e, u)
            u.rigid = wp
        end
        u.pose = wp
        local a = u.animal
        if a then
            pinAt(u, a, wp)
            pcall(holdStill, a)
        end
    end
    local hu = Consist.head(unitList(e))
    e.pose = hu and hu.pose or e.pose
    -- ...AND THE RECORD'S OWN HEADING, WHICH IS THE HALF THAT GOES ON THE WIRE (owner,
    -- 2026-09-07: *"a derailed locomotive stands PARALLEL to the rails with an offset,
    -- instead of at an angle -- and it is parallel again on the server right now"*).
    --
    -- `wireState` builds a snapshot out of two different sources: the POSITION off the
    -- animal (`e.animal:getX()`, which the loop above has just corrected) and the HEADING
    -- off the RECORD (`dx = e.dirX, dy = e.dirY`). Until this line, `e.dirX/e.dirY` was
    -- written in exactly two places in this file -- `wreck()`, once, at the crash, and
    -- `applyPose`, from the rail tangent -- and this function, which is the only thing that
    -- runs for a wreck afterwards, wrote NEITHER. So the moment anything called `applyPose`
    -- on a derailed record (see poseAfterBind below: a chunk cycle and a server start both
    -- did) the rail tangent was stamped into the record and nothing ever put the yaw back:
    -- the position healed on the next tick and the angle never did. Which is the report,
    -- exactly -- offset restored, angle lost -- and it survived every restart, because
    -- `save()` runs every tick for a wreck and re-stamped the wrong number into `rrDirX`
    -- while `rrDerailDX` beside it stayed right.
    --
    -- One writer per state, then: `applyPose` owns the heading of a locomotive on the
    -- rails and this owns the heading of one that is off them. A field on the wire that
    -- nobody re-asserts is where this project keeps finding its next defect (`lc` in (R),
    -- `rrDirX/Y` in (T), `_sV` in (AZ)).
    e.dirX, e.dirY = w.dirX, w.dirY
end

local function applyPose(e, write)
    -- `write == false` (run 4 #12, 2026-10-22): the POSE is computed -- u.pose / u.rigid / e.dirX are what
    -- the collision pass, the couplings and the next step read -- but nothing is written to an engine
    -- object. A server frame runs ~6 sim steps and the engine looks at its objects (and sends them) only
    -- between frames, so five of every six writes were overwritten unseen. See ServerTrain.writeStep.
    local skip = (write == false)
    -- Every unit is posed from the SAME scalar: the head at e.distance, unit i at
    -- e.distance - offset_i. `p` below stays the head's pose because e.dirX/e.dirY
    -- and everything downstream of them (collision, seats, the wire) mean the
    -- locomotive's heading.
    local p
    local h = Consist.refIndex(unitList(e))
    for i, u in ipairs(unitList(e)) do
        local a = u.animal
        local up = unitPose(e, u)
        u.pose = up
        -- A CAR OFF THE RAILS (step 4c): its rigid pose is still the rails' (what RR_Train and the
        -- joints measure), and its BODY lies at its frozen `u.wreck` -- pinned there like her own
        -- wreck, heading once per object (pinAt). The train does not move while it lies there
        -- (the hold in stepOnce), so this is a standing train with a wreck in it.
        local wr = (i ~= h) and u.wreck or nil
        if wr then u.pose = wr end
        -- 4a-0: ONE NAME FOR THE RIGID POSE. Singleplayer keeps a unit's physical pose on
        -- `u.rigid` (RR_Cars.update) and every shared train-geometry function reads it through
        -- RR_Body.trainPose; the server kept it on `u.pose` alone, so none of them could be
        -- called here. Same table, second name -- `u.pose` is NOT retired (pinChain, the seats
        -- and the wire read it). Nothing on the server reads `u.rigid` yet: that is step 4a.
        u.rigid = up
        if i == h then p = up end
        if a and i ~= h and not skip then pcall(holdStill, a) end   -- a car's AI, every written tick (holdStill)
        if wr then
            if a and not skip then pinAt(u, a, wr) end
        elseif a then
            if not skip then a:setX(up.x); a:setY(up.y); a:setZ(up.z) end
            -- Facing (v1.0.2 fix): setTargetAndCurrentDirection is the
            -- Railroader-verified rotation mechanism (reference
            -- RR_TrainEntity.applyPose: setForwardDirection only sets the VECTOR;
            -- the visible 3D model yaw comes from the AnimationPlayer angle, which
            -- is gated for our AI-suppressed animal -- so without this call the
            -- model never turns with the rails). v1.0.3e feeds the raw heading
            -- through Body.smoothFacing (exponential smoothing + deadband) so a
            -- crawl through a corner does not re-snap the angle every tick
            -- (visible stutter); the SIM pose stays exact -- e.dirX/e.dirY and
            -- u.pose keep the raw spline heading for physics.
            --
            -- M2: THE CALL IS GUARDED, AND IT HAD TO BE. Body.smoothFacing lives in
            -- THEIR shared/RR_Body, which is M4 -- our tree has no such function,
            -- and this call was bare, so the FIRST locomotive the server ever posed
            -- threw "attempt to call a nil value (field 'smoothFacing')" inside
            -- stepOnce, which nothing pcalls. M1's dedicated-server boot could not
            -- catch it: that world had no loco, so applyPose was never reached --
            -- the sheriff-car shape, a test that could not have failed. Absent, we
            -- fall back to the RAW spline heading, which is exactly what our own
            -- singleplayer RR_TrainEntity.applyPose does, so this is pre-smoothing
            -- behaviour rather than an invention. Do NOT un-guard it when M4 brings
            -- the function in.
            --
            -- Each unit carries its OWN smoothing state (the filter stashes its
            -- fields on whatever record it is handed), so a car behind the
            -- locomotive does not inherit her deadband.
            -- A CAR TURNED END FOR END (`u.f`, sub-step 3d) IS TOLD THE HEADING EVERY CLIENT DRAWS IT
            -- AT (run 4 #12/#22, 2026-10-22). Every pose is in the route frame and the turn lives in the
            -- drawn facing only -- RR_MPClient's drawCarBody flips it, RR_Cars does in singleplayer -- but
            -- this wrote the route-frame heading to the server's animal. On a client the engine copies
            -- a STANDING remote animal's facing from the server's (IsoPlayer.updateRemotePlayer), so every
            -- turned car of a parked train was drawn the wrong way round, the client's 1 Hz check found
            -- it 180.00 deg off and turned it back, and the engine undid that the next frame: 19-128
            -- "the drawn heading did not stick" lines and thousands of corrections per client on run 4.
            -- Only the facing is turned; u.pose, u.rigid and everything physical keep the route frame.
            local fx, fy = up.dirX, up.dirY
            if u.f == true then fx, fy = -(fx or 0), -(fy or 0) end
            local sx, sy, changed = fx, fy, true
            if Body.smoothFacing then
                sx, sy, changed = Body.smoothFacing(u, fx, fy, 1 / 60)
            end
            -- ...and `changed` is NOT the only reason to write. See the block above
            -- faceWrite: a chunk cycle hands us a fresh Java object whose facing is the
            -- engine's default, and on a straight `changed` never comes true again, so the
            -- default is what every client is then told this locomotive is pointing at.
            -- The filter runs every step (its dt is one step); a change seen on a step that writes
            -- nothing is OWED to the next step that does, or the deadband could swallow it there.
            if skip then
                if changed then u._faceOwed = true end
            else
                local owed = u._faceOwed
                u._faceOwed = nil
                if faceWrite(u, a, sx, sy, changed or owed) then
                    a:setTargetAndCurrentDirection(sx, sy)
                    faceDone(u, a, sx, sy)
                end
            end
        end
    end
    if not p then return end
    e.dirX, e.dirY = p.dirX, p.dirY
end

--------------------------------------------------------------------------
-- poseAfterBind(e): pose her the way THIS record is meant to be posed, once, after the
-- record has just been (re-)bound to a world object.
--
-- THE TICK HAS ALWAYS BRANCHED HERE AND THE TWO RE-BIND PATHS DID NOT. `adopt` (a server
-- start) and `rebind` (a chunk cycle) both called `applyPose` unconditionally -- which
-- samples the SPLINE, snaps the wreck back onto the rails square to them for a tick, and
-- stamps the rail tangent into `e.dirX/e.dirY` for good. Singleplayer has never done this
-- and says why in as many words at the same point in its own reload path
-- (RR_TrainEntity.reacquire): *"A DERAILED loco snaps to its FROZEN off-rail pose (not the
-- spline, which would flash it back onto the rails for a frame)"*. The rule existed; the
-- server half was written without it -- the RR_Crush / RR_ServerCollision shape, and
-- `tractionMult` in defect (W), for the third time.
--
-- A record that is derailed with NO frozen pose falls through to `applyPose` deliberately:
-- that is a save written before 2026-08-19, where the flag is all there is, and where the
-- rails are the only thing anybody knows about her.
--------------------------------------------------------------------------
local function poseAfterBind(e)
    if e and e.derailed and e.derailPose then pinWreck(e) else applyPose(e) end
end

--------------------------------------------------------------------------
-- nearestRail(baseId, wx, wy) -> the graph locate, or nil: which edge this world
-- point sits on, how far along it, the tangent there, and `d` -- how far off the
-- rails the point actually is.
--
-- ONE NAMED DEFINITION, and the suite counts the call sites (`graphLocate` must occur
-- exactly once in this file). That test was written when `adopt` and `rebind` each had
-- their own idea of where a locomotive was and only one of them was right -- defect (T),
-- a server start that moved her ten thousand tiles. The admin spawn needs the same
-- question answered BEFORE it creates anything ("are you anywhere near the track?"),
-- and answering it a second way here is precisely what that test exists to prevent.
--------------------------------------------------------------------------
local function nearestRail(baseId, wx, wy)
    if not (baseId and RR.TrackGraph and RR.TrackGraph.has and RR.TrackGraph.has(baseId)) then
        return nil
    end
    return RR.TrackGraph.graphLocate(RR.TrackGraph.netEdges(baseId), wx, wy)
end

local function reanchor(e, wx, wy, fx, fy)
    -- Rebuild the train's THROUGH-ROUTE from the track graph after a switch
    -- (points) throw. `e.route` is the concrete polyline the loco rides; the
    -- graph's through-route encodes WHICH branch was taken at every switch up
    -- to the end. The loco's world position + heading locate it on a unique
    -- graph edge; buildThrough() re-derives the full route FROM that edge, so
    -- distance keeps its meaning after the topology changed. Runs on every
    -- switch throw (command handler) so the server always drives the correct
    -- branch and the client mirrors it via the same shared TrackGraph code.
    --
    -- wx/wy/fx/fy OVERRIDE the position and heading, and ON A RELOAD THEY ARE
    -- MANDATORY (2026-08-21). Without them this locates from `pose(e)`, i.e. from
    -- the route and the distance -- which is exactly the pair a reload cannot trust,
    -- because `save()` writes `rrDistance` and NOTHING about which way the
    -- through-route it was measured on had been built.
    --
    -- `buildThrough` parameterises from the end the locomotive FACES. On route
    -- `main` the Muldraugh shed is mile 23,173.00 built forwards and mile 8,546.63
    -- built backwards -- the same tile, two numbers, and only the world position
    -- tells them apart. So a locomotive left standing in the shed with her reverser
    -- back saved `rrDistance ~ 8,546`; the next `adopt` rebuilt the record on the
    -- BASE route (always forwards), read that number as a forward mileage, and
    -- `applyPose` PHYSICALLY MOVED HER to base_route(8,546) -- (2117.7, 13613.7),
    -- ten thousand tiles away in the far south-west of the county. Measured on the
    -- owner's testbed, 2026-08-21, on a locomotive he had parked at the depot.
    --
    -- SINGLEPLAYER MET THIS, FIXED IT AND WROTE THE FIX DOWN; the server half was
    -- written without it. RR_TrainEntity.reanchor has carried these same four
    -- optional arguments since Task 3.A and its comment names the failure --
    -- "rrDistance is an arc length measured on the per-loco through-route, so
    -- applying it to the freshly-built BASE route lands dozens of tiles off with the
    -- wrong tangent ... that was the reload-drift bug". Solo measured dozens of tiles
    -- because solo never reversed the parameterisation; reversed, it is the width of
    -- the map. THE ISOANIMAL'S OWN SAVED x,y IS THE AUTHORITY, and it has to be read
    -- BEFORE any applyPose -- a pose applied first overwrites getX(), and this would
    -- then locate from the already-corrupted point.
    --
    -- AND IT NEVER MOVES HER (Task 3.E §3.3/§3.5, singleplayer's reanchor has the same two
    -- guards): no registered rail within OFF_GRAPH_TOL -- a track mod removed, or not registered
    -- yet -- STRANDS her where she stands (ServerTrain.strand) instead of carrying her to the
    -- nearest rail of ours; and a rebuild from her own route (or her stub) is taken only when it
    -- passes under her.
    if not (e.baseId and RR.TrackGraph and RR.TrackGraph.has(e.baseId)) then return end
    local fromRoute = not wx
    if not wx then
        local p = pose(e)
        wx, wy, fx, fy = p.x, p.y, fx or p.dirX, fy or p.dirY
    end
    local loc = nearestRail(e.baseId, wx, wy)
    if not loc then return end
    local TE = RR.TrackExt
    if TE then
        -- on the graph = a TRUCK point on a registered rail (RR_TrackGraph.railGap says why
        -- trucks, never the body centre this locates from)
        local head = Consist.head(unitList(e))
        local hw = Consist.halfWheelbase(head, Body.halfWheelbase(unitSize(head)))
        local pts
        if fromRoute and e.route then
            local d = Consist.unitDistance(e.distance, head)
            -- the CENTRELINE under her, not pose(e): that one is the calibrated body pose
            pts = { Spline.sample(e.route, d), Spline.sample(e.route, d - hw), Spline.sample(e.route, d + hw) }
        else
            pts = TE.trucks(wx, wy, fx, fy, hw)
        end
        local gap = RR.TrackGraph.railGap(e.baseId, pts)
        if gap > (e.derailed and TE.C.OFF_GRAPH_WRECK or TE.C.OFF_GRAPH_TOL) then
            ServerTrain.strand(e, wx, wy, fx, fy, fromRoute, gap)
            return
        end
    end
    local dot = (fx or 1) * loc.tx + (fy or 0) * loc.ty
    local route, distance = RR.TrackGraph.buildThrough(e.baseId, {
        edge = loc.edge, s = loc.s, dir = dot >= 0 and 1 or -1,
    })
    if route and e.route and (fromRoute or e.route.stub) and TE
       and not TE.under(e.route, e.distance, route, distance) then
        ServerTrain.reanchorRefused = (ServerTrain.reanchorRefused or 0) + 1
        print(string.format("[Railroader] loco %s: re-anchor REFUSED -- the rebuilt route does not pass under her (%.2f, %.2f)",
              tostring(e.id), wx, wy))
        return
    end
    if route then
        e.route, e.distance = route, distance
        if e.stranded then
            e.stranded = nil
            print(string.format("[Railroader] loco %s back on registered track at (%.1f, %.1f)", tostring(e.id), wx, wy))
        end
    end
end

-- ServerTrain.strand(e, wx, wy, fx, fy, fromRoute, dOff): STRANDED (Task 3.E §3.3, owner's pick
-- (a); singleplayer's TrainEntity.strand, the same rule). She stands where she is: with a route she
-- had (the graph changed under a standing train) she keeps it, since it still describes where her
-- cars are; with none worth keeping (a load) she gets RR_TrackExt.stub through her own centre. The
-- hold is in stepOnce, `st` goes on the wire, every graph change re-tries (ServerTrain.onTrackChange).
ServerTrain.strandedCount = 0
function ServerTrain.strand(e, wx, wy, fx, fy, fromRoute, dOff)
    local was = e.stranded
    e.stranded = true
    if not (fromRoute and e.route) then
        local front, back = 0, 0
        for _, u in ipairs(e.units or {}) do
            local o = tonumber(u.offset) or 0
            if o > back then back = o end
            if -o > front then front = -o end
        end
        e.route, e.distance = RR.TrackExt.stub(wx, wy, 0, fx or 1, fy or 0, back + 15, front + 15)
    end
    if e.drive then e.drive.v = 0 end
    if not was then
        ServerTrain.strandedCount = ServerTrain.strandedCount + 1
        print(string.format("[Railroader] loco %s STRANDED at (%.1f, %.1f): no registered rail within %.1f tiles (nearest %.1f) -- she stays where she is",
              tostring(e.id), wx, wy, RR.TrackExt.C.OFF_GRAPH_TOL, tonumber(dOff) or -1))
    end
end

-- A REVERSAL RE-ANCHORS THE ROUTE (owner, on the testbed 2026-09-26: *"the switch showed the
-- default leg and the train went down the other one; after throwing it twice she took the right
-- one"*). `e.route` is ONE polyline, built through the graph when a switch is thrown, and the
-- through-route is only valid in the direction it was built for: a train that runs TRAILING
-- through a switch (onto it from a leg) and then backs out is making a FACING move over the same
-- points, which must obey the switch's state -- but she backed out along the polyline she came
-- in on, i.e. down the leg she arrived by, whatever the lever said. At the Brandenburg wye: in
-- from the main over s1 (reverse), trailing through s3 onto the branch, back again -- and out
-- over s1_lead with s3 lying normal for s2_lead. Throwing s3 twice re-anchored her, which is why
-- that "fixed" it. SINGLEPLAYER HAS HAD THE RULE SINCE TASK 3.A (RR_TrainEntity: "the loco
-- reversed its travel direction -- the latter is how backing past a facing-against switch reaches
-- its branch") and the server half was written without it: the fifth rule fixed in a client
-- file and missing from the server one. The rebuild is centred on where she stands, so she does
-- not move; her mileage takes the new route's numbering, and every client is told to rebuild its
-- own copy on the next snapshot (`rerouted`), since the client TRANSLATES the server's mileage by
-- an offset measured once per route (defect (AB)). Knob RR.ServerTrain.REANCHOR_ON_REVERSAL.
ServerTrain.REANCHOR_ON_REVERSAL = true
ServerTrain.reroutes = 0
function ServerTrain.reroute(e)
    local before = e.route
    reanchor(e)
    if e.route == before then return false end
    ServerTrain.reroutes = ServerTrain.reroutes + 1
    sendServerCommand("RailroaderMP", "rerouted", { id = e.id, baseId = e.baseId })
    dbg("loco %s reversed -- route rebuilt through the switches as they lie (d=%.2f)",
        tostring(e.id), e.distance or 0)
    return true
end

--------------------------------------------------------------------------
-- reanchorFromWorld(e, fx, fy): re-derive route + distance from where the
-- locomotive ACTUALLY STANDS, which is the only unambiguous thing a reload has.
--
-- ONE definition, because the two that existed before it said the same thing in
-- different words and only one of them was right: `rebind` read animal:getX()/getY()
-- and `adopt` went through `reanchor(e)` and read the saved scalar. Loading a world
-- took the wrong one -- the path that runs on every server start, while the path
-- that runs on a chunk re-stream was correct.
--
-- The animal's x/y carries the per-direction alignment offset `calibrated()` adds to
-- every pose, so it is taken back off before the graph is asked: half a tile rarely
-- changes which edge is nearest, and it costs one subtraction not to depend on that.
--------------------------------------------------------------------------
local function reanchorFromWorld(e, fx, fy)
    local a = e.animal
    if not a then return end
    fx = fx or e.dirX or 1
    fy = fy or e.dirY or 0
    local wx, wy = a:getX(), a:getY()
    if RR.Calib and RR.Calib.offsetFor then
        local ox, oy = RR.Calib.offsetFor(fx, fy)
        wx, wy = wx - (ox or 0), wy - (oy or 0)
    end
    reanchor(e, wx, wy, fx, fy)
end

local function save(e)
    -- Persist the authoritative sim state into the animal's modData (IsoAnimal
    -- save/load round-trips modData, Railroader-verified). Called every
    -- SAVE_TICKS (0.5s), on derail, and on every state-mutating event, so a
    -- crash or restart loses at most half a second of motion. rrLoco marks the
    -- animal as ours so reacquire()/adopt() can find it after a restart; rrV
    -- (v1.0.4) keeps a mid-motion restart bleeding speed with the no-driver
    -- emergency brake instead of appearing parked at the save point.
    local md = e.animal:getModData()
    -- WHICH LOCOMOTIVE THIS IS, in the sense the save cares about. Taken from the
    -- RECORD and never from the live counter: an adopted locomotive keeps the stamp she
    -- was found with, so a generation bump cannot re-bless the very animal it was meant
    -- to retire by the simple accident of her being saved once afterwards.
    md.rrGen = e.gen or 0
    md.rrLoco = true; md.rrRouteId = e.routeId; md.rrDistance = e.distance
    md.rrV = e.drive.v
    md.rrReverser = e.reverser; md.rrEngineOn = e.engine.running and true or false
    md.rrFuel = e.engine.fuel; md.rrBattery = e.engine.battery; md.rrCond = e.engine.condition
    md.rrFrame = e.engine.frame   -- the FRAME (REPAIR_DESIGN §7), the same key singleplayer writes
    -- STALE DIESEL IS PART OF THE STATE SHE WAS FOUND IN, and the server was not saving
    -- it (found 2026-08-17 with defect (F)). Without this line the spawn roll's
    -- fuelQuality lasts until the first autosave and then resets to 1.0 -- fresh diesel,
    -- for ever, in a world 360 days old -- so the roll would have been half-dead within
    -- a minute of being fixed. Singleplayer has written `rrFuelQ` since Task 1.J
    -- (RR_TrainEntity:205 / :480); this is the same key, so a world moved between the
    -- two modes reads the same field.
    md.rrFuelQ = e.engine.fuelQuality
    md.rrDirX = e.dirX; md.rrDirY = e.dirY
    md.rrHead = e.lightState.head; md.rrCabLight = e.lightState.cab and true or false
    md.rrDerailed = e.derailed and true or false
    -- WHERE the wreck lies, and which way it is pointing. Persisted because the angle
    -- carries a random spread: without this a restart would re-roll it, or -- worse, and
    -- this is what shipped -- put her back square on the rails, since the pose is only
    -- computed at the moment of the derail. The keys are the ones `rerail` clears.
    if e.derailed and e.derailPose then
        md.rrDerailX, md.rrDerailY, md.rrDerailZ = e.derailPose.x, e.derailPose.y, e.derailPose.z
        md.rrDerailDX, md.rrDerailDY = e.derailPose.dirX, e.derailPose.dirY
    end
    md.rrFaceSign = e.faceSign
    -- COMPOSITION (M2). Persisted on the HEAD, beside everything else about the
    -- train, and -- like the wire -- only when there is something to say:
    -- Consist.encode is nil at length one, so a save written by this build for
    -- today's single locomotive is byte-identical to one written before it, and an
    -- existing save gains no key. Assigning nil also CLEARS the key, so uncoupling
    -- back to a bare locomotive leaves no stale list behind.
    md.rrConsist = Consist.encode(e.units)
    -- WHOSE SEAT IS BEING HELD (2026-08-22, defect (X)). nil clears the key, so a
    -- locomotive nobody is owed a seat on writes exactly what she wrote before this
    -- existed. See encodeClaims for the format and for why the rows are sorted.
    md.rrSeatClaim = encodeClaims(e)
    -- THE RE-RAILING JOB (Task 2.M slice 2, 2026-09-04). WRITTEN FIRST AMONG THE THINGS
    -- THIS SLICE ADDED, because it is the only part of the mechanic whose failure is
    -- invisible in a short test: work that does not survive a chunk unload looks exactly
    -- like work that does, for about five minutes, which is what the cab locker cost in
    -- Task 1.Q. Until this line existed the three keys were written and read only by
    -- RR_TrainEntity -- a CLIENT file -- so on a dedicated server, where this function
    -- owns the locomotive's modData, four hours of a player's work died with the chunk.
    --
    -- THROUGH THE SHARED CODEC AND NOT BY NAME. Rerail.writeJob/readJob is one definition
    -- of a SAVE FORMAT, and the same one singleplayer writes -- so a world carried between
    -- the two modes reads the same fields, exactly as `rrFuelQ` and `rrBox*` already do.
    -- Nothing is written for a locomotive nobody has worked on: writeJob is only called
    -- while there is a job, and clearJob is what a re-railing calls, so an untouched
    -- locomotive's save is byte for byte what it was.
    if e.job and Rerail and Rerail.started(e.job) then
        Rerail.writeJob(md, e.job)
    elseif Rerail then
        Rerail.clearJob(md)
    end
    -- M5: WHERE the cab container stands. Only the tile is persisted -- the object
    -- itself lives in the chunk and a Lua handle never survives a re-stream (see
    -- RR_ServerLocker). Same three keys singleplayer writes, so a world can be carried
    -- between the modes without orphaning a container full of somebody's diesel.
    if e.box then md.rrBoxX, md.rrBoxY, md.rrBoxZ = e.box.x, e.box.y, e.box.z end
    pcall(function() e.animal:transmitModData() end)
end

--------------------------------------------------------------------------
-- rerail(e): the exact inverse of a derail -- lift the loco back onto its rails
-- at the point it left them and hand the controls back. This is an ADMIN/RECOVERY
-- tool (v1.0.8, user decision: admin-gated, NO -debug), not a gameplay mechanic:
-- derailment is terminal by design, and a real re-railing mechanic (crane, crew,
-- hours) is a later plan. The client menu is display-gated on isAdmin(); this is
-- the authority.
--
-- e.distance is untouched by the wreck, so the spline pose at e.distance is still
-- the point where the wheels came off -- no search. Everything the wreck froze is
-- put back at rest. What it deliberately does NOT do: repair `condition`, refuel,
-- or restart the diesel -- a loco re-railed after a heavy hit can come back OUT OF
-- ORDER and refuse to crank; that is the real state, and healing it here would hide
-- exactly the bug an admin is re-railing to look at.
--------------------------------------------------------------------------
local function rerail(e)
    if not (e and e.derailed and e.animal and e.route) then return false end
    e.derailed   = false
    -- ...AND THE FROZEN WRECK POSE WITH IT. `ServerTrain.wreck` refuses to re-roll while a
    -- pose exists (a derail that re-rolled its angle every tick would jitter), so a pose
    -- left standing after a re-rail means the NEXT derail computes nothing at all: the
    -- animal gets pinned at the OLD wreck point while `e.dirX/e.dirY` -- which are only
    -- written inside `wreck` -- keep the rail tangent. Which is precisely what the owner
    -- saw on his second crash (2026-08-19): *"displaced sideways by a tile or half, but
    -- the body did not turn and stayed parallel to the rails."* Position from the stale
    -- pose, heading from the rails.
    e.derailPose = nil
    -- ...and let the frozen-heading latch go, or the next wreck would inherit this one's
    -- "already written" state and never write its own angle at all.
    for _, u in ipairs(unitList(e)) do u._wroteDirX, u._wroteDirY = nil, nil end
    e.throttle   = 0
    e.brakeInput = 0
    e.drive.v    = 0
    e.drive.brakeLevel = 0
    markResync(e)
    -- Pose onto the rails THIS tick: the wall chain, seat pins and the state
    -- stream all hang off the applied pose, so a frame left at the wreck spot
    -- with derailed already false would drag them across the gap.
    applyPose(e)
    -- Drop the old (possibly stale, pinned at the pre-derail spot) wall chain and
    -- rebuild it around the re-railed body -- same cleanup as a chunk re-bind.
    if Collision then
        if Collision.removeWall then Collision.removeWall(e) end
        if Collision.dropWalls then Collision.dropWalls(e) end
        if Collision.onSpawn then Collision.onSpawn(e) end
    end
    -- Clear any persisted wreck coords (belt-and-braces: the MP server never
    -- writes rrDerail*, but stale keys from an SP-era save must not linger).
    local md = e.animal:getModData()
    md.rrDerailX, md.rrDerailY, md.rrDerailZ = nil, nil, nil
    md.rrDerailDX, md.rrDerailDY = nil, nil
    -- ...AND THE JOB IS VOID (Task 2.M section 9). She has been moved, so the work is done
    -- with -- whether it was the procedure that lifted her or the admin back door.
    --
    -- THE RECORD IS WHAT IS CLEARED HERE, AND THE SAVE IS DELIBERATELY LEFT TO `save`.
    -- Writing `Rerail.clearJob(md)` beside this line is the obvious belt to the braces and
    -- it was here for exactly one mutation run: `save` already clears the three keys for
    -- any locomotive whose record holds no started job, so the extra call could be deleted
    -- with no test anywhere able to tell -- an untestable line, which is how a second copy
    -- of a rule gets in. One writer of the save format, and it is `save`.
    --
    -- The RECORD half is not optional and is the half that bites: `wireState` reads
    -- `e.job`, so a job left standing here would put a stale phase on the wire to every
    -- client for a locomotive that is sitting on the rails.
    e.job = nil
    e._crewLog, e.rerailCrew = nil, nil     -- run 4 #15: the job is over, and so is its crew
    save(e)
    -- Immediate full+resync welcome packet to EVERY client: the wreck pose drops
    -- at once instead of waiting for each player's next distance-band slot.
    sendState(nil)
    -- run 4 #17: `proc` = lifted by the procedure -- the crew's own outcome says it, so a client
    -- shows nothing for it here (an admin lift is still said, to the man who asked)
    sendServerCommand("RailroaderMP", "rerailed", { id = e.id, proc = e._liftProc or nil })
    e._liftProc = nil
    print(string.format("[Railroader] RE-RAILED %s at d=%.2f -- engine stays OFF, condition %.2f.",
        tostring(e.id), e.distance or 0, (e.engine and e.engine.condition) or -1))
    return true
end

--------------------------------------------------------------------------
-- shieldAnimal(animal, why) -> revived, healthBefore, bodyBefore, stillDead
--
-- THE ONE SHIELD, applied at every bind -- `add`, `rebind` AND `adopt` -- and in that order
-- inside: REVIVE FIRST, then shield (Белка's co-op server, 2026-09-13; RR_AnimalLife's
-- header carries the whole chase).
--
-- `adopt` had NONE of this, and `adopt` is the path every server START goes through. So
-- after any restart the locomotive's animal was not invincible and not god-moded until her
-- chunk happened to cycle, and nothing anywhere on this side could bring a dead one back:
-- singleplayer's suppressAI has revived "a pre-fix loco that already died" since 2026-07,
-- and this file took its invincibility into two binds and its revive into none. A dead
-- animal fails `not e.animal:isDead()` at the top of the physics block, silently, for the
-- life of the save -- she starts, never warms up, never moves.
--
-- The order is the engine's, not a preference: the live jar's `setGodMod(ZZ)V` is
-- `if (!isDead()) setGodModCheat(b)`, so god mode handed to a corpse is dropped on the floor.
-- `why` ~= "tick" prints; the per-tick caller (keepAlive) prints for itself, once per state.
--------------------------------------------------------------------------
local function shieldAnimal(animal, why)
    if not animal then return false end
    local revived, h, bh, still = false, nil, nil, false
    if Life then revived, h, bh, still = Life.revive(animal) end
    if revived then
        ServerTrain.revived = (ServerTrain.revived or 0) + 1
        if why ~= "tick" then
            local id
            pcall(function() id = animal:getAnimalID() end)
            print(Life.line(id, why, h, bh, still))
        end
    end
    -- Defect (N): NOT A COMBAT TARGET, and god mode is the FORCED overload.  A melee
    -- swing that lands on one of our animals on a connected client walks
    -- CombatManager -> HitReactionNetworkAI.CalcHitReactionWeapon -> calcHitDir ->
    -- getNextAnimationTranslationLength, which reads the TARGET's animation clips --
    -- a static one-bone mesh has none, the throw reaches IngameState.updateInternal
    -- and the client leaves the world in the same frame.  `setGodMod(true)` alone can
    -- NEVER have shielded it: the one-argument form is capability-gated and forces the
    -- flag to false for an animal.  Full note in RR_TrainEntity.suppressAI.
    -- (Two-argument overload dispatch through Kahlua is proven -- setAlphaAndTarget(i, a) is
    -- the mod's in-game-verified precedent -- and it is guarded all the same.)
    pcall(function() animal:setExtraInfoFlag(CheatType.GOD_MODE, true) end)
    pcall(function() animal:setShootable(false) end)
    pcall(function() animal:setIsInvincible(true) end)
    return revived, h, bh, still
end

--------------------------------------------------------------------------
-- keepAlive(e): the per-tick half. Runs BEFORE the physics gate reads `isDead()`, so a
-- locomotive whose animal died mid-session -- through whatever path we have not found yet
-- (IsoGameCharacter.applyDamage writes `health -=` straight past IsoAnimal's invincibility
-- guard) -- is simulated again on the SAME tick instead of standing silent. One pcall'd
-- getter per locomotive per tick when she is alive; the bind-time closures only when not.
-- A revive that does not take is said ONCE, loudly, and again only if she recovers and dies.
--------------------------------------------------------------------------
local function keepAlive(e)
    local a = e and e.animal
    if not (a and Life and Life.dead(a)) then
        e._deadSaid = nil
        return
    end
    local _, h, bh, still = shieldAnimal(a, "tick")
    if still then
        if not e._deadSaid then
            e._deadSaid = true
            print(Life.line(e.id, "tick", h, bh, true))
        end
    else
        print(Life.line(e.id, "tick", h, bh, false))
        e._deadSaid = nil
    end
end

--------------------------------------------------------------------------
-- keepUnitsFrame(): the CARS' half of keepAlive (player reports 2026-11-08, ERROR_CODE 509 and
-- Gabriel). A car's animal was shielded only when it was made or bound, and nothing ever brought
-- one back: the caboose's died on his server, became an IsoDeadBody whose drawing threw every frame
-- (the world went black), and once the corpse was cleared the record held a car with no body. Once
-- a server frame, before the sim steps: every unit of every train and standing cut that is not the
-- head is revived and shielded (RR_DeadUnits.keep), and every DEAD_SWEEP_FRAMES frames a corpse of
-- ours round a bodyless unit is removed with the broadcast. Fields, not locals (the 200-locals ceiling).
--------------------------------------------------------------------------
ServerTrain.DEAD_SWEEP_FRAMES = 20      -- server frames (10 Hz) between corpse sweeps round bodyless units
ServerTrain._deadFrame = 0
ServerTrain._shieldCar = function(a) shieldAnimal(a, "tick") end
ServerTrain.SHIELD_ALL = true          -- live knob: reacquire shields + tops up every rr_ animal in the cell
ServerTrain.RESUME_SAVED_SPEED = false  -- live knob: true = a loco adopted from the save resumes its saved speed (v1.0.4)
function ServerTrain.keepUnitsFrame()
    local D = RR.DeadUnits
    if not (D and D.enabled) then return end
    ServerTrain._deadFrame = ServerTrain._deadFrame + 1
    local sweep = (ServerTrain._deadFrame % ServerTrain.DEAD_SWEEP_FRAMES) == 0
    local recs = ServerTrain.records()
    for i = 1, #recs do
        local rec = recs[i]
        D.keep(rec, ServerTrain._shieldCar)
        if sweep then D.sweepRecord(rec, false) end
    end
end

--------------------------------------------------------------------------
-- rebind(e, animal): a chunk unload/reload streams the SAME saved loco back as
-- a fresh animal object with the same id. Re-point the existing record at the
-- fresh object, re-anchor on the WORLD position the chunk restored (the
-- in-memory distance may have drifted while unloaded), park the sim (no driver
-- survives a disconnect -- never resume a phantom speed into unloaded chunks),
-- and rebuild the collider wall chain around the new object.
--------------------------------------------------------------------------
local function rebind(e, animal)
    e.animal = animal
    -- The head streamed back as a FRESH Java object; so did every other unit, and
    -- a cached handle is a corpse pointing at a discarded square (the cab locker's
    -- lesson, one object per car). Drop every handle and re-find them by id --
    -- ids survive the unload, objects do not.
    if e.units then
        for _, u in ipairs(e.units) do u.animal = nil end
        Consist.head(e.units).animal = animal
        bindUnits(e, e.units)
    end
    e._unloaded = false
    -- Revive, then shield (defect (N) and Белка's dead locomotive): see shieldAnimal.
    shieldAnimal(animal, "rebind")
    local behavior = animal:getBehavior()
    if behavior then pcall(function() behavior:setBlockMovement(true) end) end
    -- Re-anchor from the world, which this path has always done correctly -- it was
    -- `adopt` that read the saved scalar instead. Now they are the same call, so a
    -- future edit cannot fix one and leave the other (2026-08-21).
    reanchorFromWorld(e)
    -- A re-stream re-anchors the route and can move `distance` outright, so every
    -- client owes a re-base. Until 2026-08-21 this leant on `_unloaded` holding the
    -- per-player baselines still until the gap passed FULL_GAP -- true for a long
    -- unload and not for a short one.
    markResync(e)
    e.drive.v = 0
    -- A WRECK IS RE-POSED FROM WHERE SHE FELL, NOT FROM THE RAILS (owner, 2026-09-07).
    -- This was a bare `applyPose`, and on a derailed record that put her back on the
    -- centreline square to it -- for one tick as far as the POSITION went (the next
    -- `pinWreck` moved her back) and for ever as far as the HEADING did, because
    -- `applyPose` stamps the rail tangent into `e.dirX/e.dirY` and `pinWreck` used not to
    -- write them at all. `save()` two lines down then put that number on disk. See
    -- poseAfterBind.
    poseAfterBind(e)
    save(e)
    if Collision then
        if Collision.removeWall then Collision.removeWall(e) end
        -- Drop any rr_collider segments that streamed back with the chunk, then
        -- re-create the chain around the fresh loco object.
        if Collision.dropWalls then Collision.dropWalls(e) end
        if Collision.onSpawn then Collision.onSpawn(e) end
    end
    print("[Railroader] loco chunk reloaded -- re-bound record " .. tostring(e.id))
end

--------------------------------------------------------------------------
-- setConsist(e, units) -> ok, why  (M2)
--
-- The ONE way a train's composition changes. It re-binds the unit list, drops the
-- collider wall so it can be rebuilt around the new shape, persists, and -- only
-- when the composition actually differs -- broadcasts the discrete "consist"
-- event to every client.
--
-- NOTHING IN THIS BUILD CALLS IT with more than one unit. There is no rolling
-- stock and no coupling; both are Task 3.B, with owner's decisions of their own.
-- It exists so that when coupling is written it has a seam to attach to instead
-- of a second copy of this bookkeeping, and so tests/harness_consist.lua can
-- stand a synthetic consist up and prove the shape carries one.
--
-- "Only when it differs" is not an optimisation either: the key is derived from
-- ids, offsets and kinds alone (never from anything that moves), so a per-tick
-- caller cannot turn a rare event into a 60Hz broadcast.
--
-- A KNOWN DIVERGENCE, WRITTEN AT THE SEAM (Task 3.B-2 part 2, sub-step 3a, 2026-09-18):
-- singleplayer can UNCOUPLE -- RR_Coupling.splitAt cuts a consist in two and client/RR_Cuts
-- keeps the tail standing on the rails as a cut, with its own record, save and registry
-- (RR_World.rrCuts). The server has no cuts: nothing here splits a train, and since no car is
-- created in multiplayer at all there is nothing to split. When step 4 brings cars to the
-- server, uncoupling is RR_Coupling.splitAt called from here, never a second copy of the rule.
-- SINCE SUB-STEP 3b (2026-09-18) singleplayer also has the GAME ACTION -- "Uncouple" at the
-- joint (client/RR_Uncouple + TimedActions/RR_UncoupleAction), refused by the pure, ordered
-- RR_Coupling.uncoupleRefusal (cab, rolling, reach; a derailed unit and a switch nearby were
-- refusals once and are not now). In multiplayer the menu is absent and the action refuses out
-- loud; step 4 answers the command HERE, with that same refusal list.
-- SINCE SUB-STEP 3c (2026-09-18) singleplayer also COUPLES ON CONTACT -- a train backing onto a
-- standing cut takes it on (client/RR_Cuts.meet over the pure RR_Coupling.contact / impactTier /
-- postSpeed / contactOutcome / mergeAt), and a contact it may not take is a HARD stop. The server
-- has no coupling: no cut stands on a dedicated server, so nothing is there to reach, and a train
-- here passes nothing. When step 4 brings cuts to the server the contact test is called from its
-- sim tick and the merge lands HERE, through mergeAt -- never a second copy of the rule.
-- SINCE SUB-STEPS 3d + 3g (2026-09-18) a singleplayer consist may hold cars IN FRONT OF HER --
-- the list is in route order and the locomotive is wherever she stands in it -- and a car may be
-- turned end for end (`f` in the codec). This file still reads units[1] as the head throughout
-- (bindUnits, the seat walk, the unit poses), so adopt() refuses such a save outright and keeps
-- her alone, loudly: a singleplayer world carried to a server loses the cars at her nose rather
-- than being posed as a car. Step 4 teaches this file RR_Consist.headIndex.
-- SUB-STEP 4a-0 (2026-09-21) IS DONE: the rules this file will call are in shared/ and nowhere
-- else -- RR_Train (headIndex, wrecked, dead, mass, debit / debitTrain, repair, the cascade,
-- derailUnit, rerailUnit, leadUnit, the route-end clamp), RR_Coupling (faceOnRoute / projectCut /
-- findContact, the cut registry row) and RR_Consist (writeUnit / readUnit). THIS FILE DOES NOT
-- CALL THEM YET -- that is 4a onward. What 4a-0 changed here is one name: applyPose and pinWreck
-- write each unit's rigid pose as `u.rigid` beside `u.pose`, so RR_Body.trainPose can answer.
-- SUB-STEP 4a (2026-09-21) IS DONE: CARS EXIST AND RIDE ON A SERVER. An admin puts them in the
-- world (/rrcar add [n] | del | max <n> -> addCars / delCar below: made, shielded, tagged in
-- singleplayer's own save format, limited by RR_Coupling.withinReach over MAX_REACH 85 -- the third
-- deliberate SP/MP divergence -- and removed through delete()); a singleplayer save with cars
-- at her NOSE and behind her is adopted whole; this file finds HER by RR_Consist.head / refIndex
-- everywhere (pose, bindUnits, wreck, pinWreck, applyPose, rebind, add, adopt, the switch lock,
-- the cab container); the route ends are clamped by RR_Train.endClamp (the train meets the end,
-- not her); every car is bound, re-bound and let go of on reacquire (rebindCars); the broadcast
-- band is measured to the nearest unit; /rrdump prints every unit.
-- SUB-STEP 4b (2026-09-22) IS DONE: THE CAR IS A BODY. RR_ServerCollision crushes and ejects
-- zombies off EVERY unit (RR_Body.trainContains / trainEject, the passable joint included), the
-- obstacle probe is the LEADING unit's (RR_Train.leadUnit -- reversing, the last car meets the
-- buffer), a vehicle driven into a car is stopped off THAT car, a zombie a car kills is on the
-- driver's tally, and a car has NO collider chain (owner's decision 6 -- onSpawn builds hers
-- only). Her own pose reaches those shared functions as her unit's u.rigid (RR_Body.trainPose),
-- written by applyPose BEFORE the collision pass. The MP client clamps its player and its own
-- zombies off every unit.
-- SUB-STEP 4c (2026-09-22) IS DONE: MASS, CONDITION, DERAILMENT. Drive.step is fed the train's
-- mass (RR_Train.mass) -- and so is the MP client's prediction, the same rule over the same
-- units; the `brake stop:` line is printed here too (RR_Train.brakeWatch). A car has its own
-- condition, read off its animal on the bind and written there on change (RR_Consist.readUnit /
-- writeUnit -- the save singleplayer writes). A strike is paid by the unit that struck and runs
-- down the train x0.5 (RR_Train.debitTrain; her share into her frame); who comes off is
-- RR_Train.hardImpact (the leading car at 8 m/s, the rest by the cascade, each to its own side,
-- the far end out) and, at an open rail end, RR_Train.runOffEnd (the END unit, she only if the
-- cascade reaches her). Every unit is posed at its own pose -- a wrecked car at its `u.wreck`,
-- her wreck at hers, the rest on the rails. A car off the rails or dead HOLDS the train. On the
-- wire: `c` / `w` per car in the full packet's `u` and in `consist`, the S->C `unit` event
-- (ioFor / sendUnit), and `impact` naming the car and the contact point; a bare locomotive is
-- byte for byte what it was.
-- SUB-STEP 4g (2026-09-22) IS DONE: THE 3e PERMIT. A train with cars on (RR_Train.hasCars -- a car
-- at her nose counts) whose DRIVER lacks the train-handling permit gets no traction: stepOnce asks
-- Engine.maxNotch with consistEnv(e), whose `consist` is RR_Permit.mayConsist of the server's copy
-- of the driver, cached with singleplayer's asymmetry (a YES sticks for that man, a NO is re-asked
-- every CONSIST_RECHECK steps; a new driver asks afresh). The starter, the reverser and the brake
-- all work; an empty cab (/rrcruise) is not gated. A book read in the seat reaches the server by
-- itself (the server runs ISReadABook:complete); RR.Licence.teach / .forget do not. The answer goes
-- on the wire as `hc` (omitted while false), which a passenger's client predicts by; the driver's
-- client predicts by his own permit and says so when the two disagree. One log line per change.
-- SUB-STEP 4d (2026-09-23) IS DONE: CUTS AND UNCOUPLING. The server keeps its own standing cuts
-- (ServerTrain.cuts -- records shaped like singleplayer's, route from a world anchor, saved in
-- singleplayer's own keys and registry, re-adopted from it on a restart, waiting while their first
-- car is not loaded); answers the `uncouple` command with RR_Coupling.uncoupleRefusal (reach to
-- the JOINT, above near()); a cut is born derailed when it carries a wreck
-- and holds the points; /rrspawn force and a retired locomotive leave their cars standing as cuts;
-- the car sweep removes a car body no record owns (the R1 orphans with it); clients are told on the
-- `cut` / `cutgone` channel. See the block above rebindCars.
-- SUB-STEP 4e (2026-09-24) IS DONE: COUPLING ON CONTACT -- CutSys.meet, in stepOnce before the pose
-- (see the block above stepOnce). STILL NOT HERE: weld, re-railing a car and the debug lift of a car
-- or a cut (4f) -- until 4f a wrecked car on a server is taken off with /rrcar del (or cut off by hand).
--------------------------------------------------------------------------
function ServerTrain.setConsist(e, units)
    if not e then return false, "no train" end
    local ok, why = Consist.check(units)
    if not ok then
        print("[Railroader] setConsist refused: " .. tostring(why))
        return false, why
    end
    if Consist.key(units) == e._consistKey then return true end
    -- The wall is built per unit, so a changed consist means a changed wall -- and
    -- it must come DOWN while the record still lists the OLD units, or the chains
    -- of the cars just uncoupled are orphaned (sweepOrphanWalls would collect them
    -- eventually; leaving invisible blockers on the track until it did is not a
    -- state worth passing through).
    if Collision and Collision.removeWall then Collision.removeWall(e) end
    bindUnits(e, units)
    if Collision and Collision.onSpawn then Collision.onSpawn(e) end
    -- Through the same door as the other two re-bind paths, and for the same reason: a
    -- composition change on a WRECK must not put her back on the rails. Unreachable today
    -- (nothing makes a consist longer than one -- coupling is Task 3.B), which is exactly
    -- why it goes in now: this is the third copy of a branch that only ever had two.
    poseAfterBind(e)
    save(e)
    sendServerCommand("RailroaderMP", "consist", { id = e.id, u = Consist.encodeWire(units) })
    print(string.format("[Railroader] consist for %s is now %d unit(s).",
        tostring(e.id), #units))
    return true
end

--------------------------------------------------------------------------
-- CARS COME INTO A SERVER WORLD BY AN ADMIN VERB (step 4a, 2026-09-21; owner's decision 1 of
-- ROLLING_STOCK_DESIGN part X, audit G1 and G3). `/rrcar add [n]` puts n cars behind a STANDING
-- locomotive and `/rrcar del` takes the last one off and out of the world -- the server's mirror
-- of singleplayer's console RR.Cars.attach / RR.Cars.deleteLast. World-spawned consists are a
-- future step with a design of its own; a save carried from singleplayer is the other door in.
--
-- Everything that is a RULE is somebody else's: where a car couples (RR_Consist.append), how many
-- a train may be (RR_Coupling.withinReach over MAX_REACH -- the third deliberate divergence, BY
-- LENGTH since the R1 measurement of 2026-09-21; see its header), what a car's animal carries in its save (RR_Consist.writeUnit + MD_CAR / MD_OF, the
-- same keys singleplayer writes), and the composition change itself (setConsist -- the one way a
-- consist changes, which binds, poses, saves and sends `consist` to every client). What is here
-- is the adapter: an animal made, shielded and tagged; an animal removed through `delete()`,
-- which is the only removal a CLIENT hears about (G3 -- the husk of 2026-09-14 otherwise).
--
-- MAX_REACH is live (the `/rrcar max <tiles>` verb sets it for the session: a dedicated server
-- takes no Lua console, so a knob nobody can reach is not live). Nothing here persists it.
-- 85 tiles, her centre to the farthest car's: R1 measured the car at 82.7 kept and the one at 96.1
-- lost (owner, 2026-09-21) -- six dummy cars.
--------------------------------------------------------------------------
ServerTrain.MAX_REACH = (RR.Coupling and RR.Coupling.MAX_REACH) or 85
ServerTrain.CAR_KIND = "car_bx40"
-- 5-0 (2026-09-27, ROLLING_STOCK_DESIGN part XII): the admin names the KIND and the LIVERY --
-- `/rrcar add 2 bx40 blue`. The words are the admin's shorthand; the kind has to be in
-- RR_Consist.KINDS with a body and an animal defined on this server, or the verb refuses and says
-- which kinds there are. The livery goes through RR_Consist.breedFor like singleplayer's (an
-- unknown name is the kind's default coat, never a random one).
-- The aliases are RR_Consist.KIND_ALIASES (Task 3.F: one list for this verb and for singleplayer's
-- RR.Cars.attach): box, bx40/boxcar, caboose/cb -- and a kind id names itself (car_cb).
ServerTrain.CAR_ALIASES = Consist.KIND_ALIASES
function ServerTrain.carKind(name)
    if name == nil or name == "" then return ServerTrain.CAR_KIND end
    local s = tostring(name):lower()
    local kind = ServerTrain.CAR_ALIASES[s] or s
    local k = Consist.KINDS[kind]
    if k and k.bodyLength and k.animal then return kind end
    local have = {}
    for id, kk in pairs(Consist.KINDS) do
        if kk.bodyLength and kk.animal then have[#have + 1] = id end
    end
    table.sort(have)
    return nil, "no car kind '" .. s .. "' on this server (have: " .. table.concat(have, ", ") .. ")"
end

-- her centre to her coupler: what RR_Consist.append uses for any unit that declares no geometry
local function headHalfCoupler(e)
    local units = unitList(e)
    local h = units[Consist.headIndex(units) or 1]
    return select(1, Body.extents(unitSize(h))) * 0.5
end

function ServerTrain.addCars(e, n, kind, skin)
    kind = kind or ServerTrain.CAR_KIND
    local k = Consist.KINDS[kind]
    if not (k and k.bodyLength and k.animal) then
        return 0, "no car kind '" .. tostring(kind) .. "' with geometry in RR_Consist.KINDS"
    end
    local def = AnimalDefinitions and AnimalDefinitions.getDef(k.animal)
    if not def then
        return 0, "animal type '" .. k.animal .. "' is not defined on this server"
    end
    if not (e and e.animal and e.route) then return 0, "no locomotive" end
    if e.derailed then return 0, "she is derailed" end
    if e._unloaded then return 0, "her chunk is not loaded" end
    local v = math.abs((e.drive and e.drive.v) or 0)
    if v > STOPPED_SPEED then
        return 0, string.format("she is moving (%.2f m/s) -- stop her first", v)
    end
    local want = math.max(1, math.floor(tonumber(n) or 1))
    local added, why, refused, nextReach = 0, nil, 0, nil
    for step = 1, want do
        local units = {}
        for i, u in ipairs(unitList(e)) do units[i] = u end
        local u = Consist.append(units, kind, nil, headHalfCoupler(e))
        if not RR.Coupling.withinReach(units, ServerTrain.MAX_REACH) then
            refused, nextReach = want - step + 1, RR.Coupling.reach(units)
            break
        end
        local tail = Consist.unitDistance(e.distance, u) - (Consist.halfCoupler(u, 0) or 0)
        if not e.route.looped and tail < 0 then
            why = string.format("no room behind her: the next car's rear coupler would stand"
                .. " %.1f tiles past the end of the track", -tail)
            break
        end
        local p = unitPose(e, u)
        local a
        pcall(function()
            -- the livery through RR_Consist.breedFor, the rule singleplayer calls (V-2b): a kind
            -- with several breeds must never be handed getRandomBreed() -- a random coat of paint
            a = addAnimal(getCell(), math.floor(p.x), math.floor(p.y), math.floor(p.z or 0),
                          k.animal, (Consist.breedFor(def, kind, skin)))
        end)
        if not a then
            why = "addAnimal failed behind her -- is that ground loaded?"
            break
        end
        pcall(function() a:addToWorld() end)
        shieldAnimal(a, "car")
        pcall(function()
            local beh = a:getBehavior()
            if beh then beh:setBlockMovement(true) end
        end)
        -- our own id, never the engine's random one (RR_Consist.nextAnimalId, 2026-09-25)
        pcall(function() a:setAnimalID(Consist.nextAnimalId(ModData.getOrCreate("RR_World"))) end)
        u.id, u.animal, u.condition = a:getAnimalID(), a, 1.0
        local md = a:getModData()
        md[Consist.MD_CAR] = true
        md[Consist.MD_OF] = e.id
        Consist.writeUnit(md, u)
        local ok, w = ServerTrain.setConsist(e, units)
        if not ok then
            removeAnimal(a)
            why = "the consist would be malformed: " .. tostring(w)
            break
        end
        added = added + 1
    end
    local msg = string.format("%d car(s) added behind locomotive %s -- %d unit(s) now",
        added, tostring(e.id), #unitList(e))
    if refused > 0 then
        msg = msg .. string.format("; %d refused: the train may reach %.0f tiles from her and the"
            .. " next car would stand %.1f away (/rrcar max <tiles> to change it for this session)",
            refused, tonumber(ServerTrain.MAX_REACH) or 0, nextReach or 0)
    end
    if why then msg = msg .. "; stopped: " .. why end
    return added, msg
end

-- delCar(e): the LAST car -- the one behind her, or with nothing behind her the one at her nose
-- (singleplayer's deleteLast rule) -- off the consist and out of the world.
-- A car whose animal is NOT in the loaded cell is taken off the consist and its body is LEFT
-- where it lies, for the 4d car sweep (owner, 2026-09-21, after R1 left two such bodies
-- virtualised far down the line: "if they are swept later, nothing special is needed"). The
-- first cut of this refused instead, and that made a train whose tail had lost its bodies
-- impossible to shorten at all -- the last unit is exactly the one that loses its body. Said
-- out loud, with the id, so the orphan can be found.
function ServerTrain.delCar(e)
    local units = unitList(e)
    if #units <= 1 then return false, "nothing is coupled to locomotive " .. tostring(e and e.id) end
    local h = Consist.headIndex(units) or 1
    local k = #units
    if k == h then k = 1 end
    local u = units[k]
    local a = u.animal or findAnimal(u.id, true)
    -- 5b (owner, 2026-09-27): its cargo is put down beside it, before it leaves the train
    if RR.ServerHold and RR.ServerHold.dumpUnit then pcall(RR.ServerHold.dumpUnit, e, k) end
    local rest = {}
    for i, v in ipairs(units) do if i ~= k then rest[#rest + 1] = v end end
    local ok, why = ServerTrain.setConsist(e, rest)
    if not ok then return false, "refused: " .. tostring(why) end
    if not a then
        return true, string.format("car %s taken off locomotive %s -- %d unit(s) left; its body is"
            .. " not in the loaded cell and is LEFT where it lies for the car sweep (4d)",
            tostring(u.id), tostring(e.id), #rest)
    end
    removeAnimal(a)
    return true, string.format("car %s taken off locomotive %s and out of the world -- %d unit(s) left",
        tostring(u.id), tostring(e.id), #rest)
end

-- setCarCond(e, c): DEV (step 4c) -- the LAST car's condition, clamped to 0..1, through the SAME
-- writer a strike uses (ioFor.persistUnit: the car's own save and the `unit` event), so what an
-- admin sets is exactly what a strike would have left. It exists for one reason: wearing a car to
-- 0 by strikes takes a dozen run-ups, and the dead-car hold has to be looked at in game.
function ServerTrain.setCarCond(e, c)
    local units = unitList(e)
    if #units <= 1 then return false, "nothing is coupled to locomotive " .. tostring(e and e.id) end
    c = tonumber(c)
    if not c then return false, "usage: /rrcar cond <0..1>" end
    c = math.max(0, math.min(1, c))
    local h = Consist.headIndex(units) or 1
    local k = #units
    if k == h then k = 1 end
    local u = units[k]
    u.condition = c
    ServerTrain.ioFor(e).persistUnit(u)
    return true, string.format("car %s of locomotive %s: condition %.3f%s", tostring(u.id), tostring(e.id), c,
        (c <= 0) and " -- the car is DEAD and holds the train" or "")
end

-- add(routeId, distance, opts) -> the new record, or nil.
--
-- `opts.at` = { x, y, z, dirX, dirY }: build her HERE rather than at a mileage on the
-- base route, and re-derive route + distance from that world point afterwards. That is
-- the admin recovery command's door (op "spawn"), and it is the same shape `adopt` and
-- `rebind` already use on every reload -- THE WORLD POSITION IS THE AUTHORITY and the
-- mileage is derived from it, never the other way round (defect (T): a mileage applied
-- to a route built from the other end moved a locomotive ten thousand tiles).
-- `reanchor` takes the raw coordinates directly and NOT through `reanchorFromWorld`,
-- because that one subtracts `calibrated()`'s alignment offset -- right for a pose we
-- applied, wrong for a point somebody is standing on.
--
-- `opts.fresh` skips the world roll and hands her Engine.newState() -- a full tank, a
-- live battery, fresh diesel, condition 1.0. It exists for exactly one caller and is
-- named in the log line, because that state is what defect (F) shipped by ACCIDENT for
-- a whole beta and it must never be reachable without somebody having asked for it.
local function add(routeId, distance, opts)
    if #ServerTrain.active > 0 then return ServerTrain.active[1] end
    opts = opts or {}
    routeId = routeId or RR.Routes.DEFAULT_ID
    if not RR.Routes.exists(routeId) then return nil end
    local route = RR.Routes.get(routeId)
    local start = opts.at or Spline.sample(route, distance or 0)
    local def = AnimalDefinitions.getDef("rr_loco")
    if not def then return nil end
    local animal = addAnimal(getCell(), math.floor(start.x), math.floor(start.y), math.floor(start.z or 0), "rr_loco", def:getRandomBreed())
    if not animal then return nil end
    animal:addToWorld()
    -- Defect (N): NOT A COMBAT TARGET, and god mode is the FORCED overload.  A melee
    -- swing that lands on one of our animals on a connected client walks
    -- CombatManager -> HitReactionNetworkAI.CalcHitReactionWeapon -> calcHitDir ->
    -- getNextAnimationTranslationLength, which reads the TARGET's animation clips --
    -- a static one-bone mesh has none, the throw reaches IngameState.updateInternal
    -- and the client leaves the world in the same frame.  `setGodMod(true)` alone can
    -- NEVER have shielded it: the one-argument form is capability-gated and forces the
    -- flag to false for an animal.  Full note in RR_TrainEntity.suppressAI.
    -- Guarded, unlike the line this replaced: the arity changed, and this one is on the
    -- server's spawn path where a throw would cost the locomotive rather than a flag.
    -- (Two-argument overload dispatch through Kahlua is proven -- setAlphaAndTarget(i, a) is
    -- the mod's in-game-verified precedent -- but proven elsewhere is not proven here.)
    shieldAnimal(animal, "spawn")
    local behavior = animal:getBehavior()
    if behavior then behavior:setBlockMovement(true) end
    -- THE STATE SHE IS FOUND IN IS A ROLL, AND THIS LINE USED TO SKIP IT (MP beta
    -- 2026-08-17, defect (F)). `Engine.newState()` is a FULL tank, a FULL battery,
    -- condition 1.0 and fresh diesel -- the state of a locomotive stabled last night,
    -- not one found after the world ended. Singleplayer never sees that default: the
    -- depot spawn rolls the state first and hands it in (RR_Depot: fuel tier, battery
    -- against days-since-the-apocalypse, stale diesel, mechanical condition) and
    -- TrainEntity.spawnOnRouteAt takes it as an argument. The server's own spawn path
    -- was written without that step, so every multiplayer world got a factory-fresh
    -- 800 however old it was.
    --
    -- What that cost: the beta world was authored with the battery at ~0.027 -- below
    -- CRANK_MIN 0.15 -- and 360-day-old diesel, deliberately, so the evening would have
    -- to jump-start her off a generator. She started on the first crank with a full
    -- bank, the generator was never needed, and the whole jump-start mechanic (Task 1.M)
    -- went untested along with the first act it was supposed to carry.
    --
    -- The ROLL ITSELF is the shared pure one, so both modes find the same distribution;
    -- only the four random numbers are drawn here. A missing RR_Spawn falls back to the
    -- old default rather than refusing to spawn: an over-fuelled locomotive is a lesser
    -- failure than no locomotive.
    local engState = Engine.newState()
    local spawnInfo
    if opts.fresh then
        -- Asked for by name. Nothing is rolled and nothing is hidden: the line below
        -- says so in the server log beside the id.
        print("[Railroader] spawn: FRESH state requested -- full tank, full battery,"
              .. " fresh diesel, condition 1.0. This is an admin recovery, not a find.")
    elseif RR.Spawn and RR.Spawn.rollEngine then
        local hours, apoOpt = gameAgeHours(), 1
        pcall(function() apoOpt = getSandboxOptions():getTimeSinceApo() end)
        local days = RR.Spawn.daysSinceApo(hours, apoOpt)
        local rolls = {
            ZombRandFloat(0, 1),   -- which fuel tier
            ZombRandFloat(0, 1),   -- where inside that tier
            ZombRandFloat(0, 1),   -- battery spread
            ZombRandFloat(0, 1),   -- mechanical condition (the engine)
            ZombRandFloat(0, 1),   -- the frame (REPAIR_DESIGN)
        }
        engState, spawnInfo = RR.Spawn.rollEngine(days, rolls)
    else
        print("[Railroader] spawn: RR_Spawn is not loaded -- the locomotive is being"
              .. " built with DEFAULT engine state (full tank, full battery). That is a"
              .. " bug, not a setting.")
    end
    local e = { animal = animal, id = animal:getAnimalID(), route = route, routeId = routeId,
        gen = worldGen(),
        distance = distance or 0, drive = Drive.newState(), engine = engState, baseId = routeId,
        reverser = 0, throttle = 0, brakeInput = 0, lightState = RR.Lights.newState(),
        hornOn = false, bellOn = false, faceSign = 1, _lastCmdSeq = 0 }
    -- A brand-new train is a consist of ONE: the locomotive, at offset 0. Nothing
    -- in this build ever makes a longer one -- coupling is Task 3.B.
    bindUnits(e, Consist.single(e.id, { seats = HEAD_SEATS }))
    Consist.head(e.units).animal = animal
    ServerTrain.active[#ServerTrain.active + 1] = e; ServerTrain.byId[e.id] = e
    -- Every player must be told once, and a stale per-player tracker can outlive a
    -- record (it is keyed by train id): see markResync.
    markResync(e)
    if opts.at then
        reanchor(e, opts.at.x, opts.at.y, opts.at.dirX, opts.at.dirY)
    else
        reanchor(e)
    end
    applyPose(e); save(e)
    if Collision and Collision.onSpawn then Collision.onSpawn(e) end
    if SLocker then
        SLocker.onSpawn(e)                          -- cab container: built on her first stop
        -- She is being FOUND, so she is owed her operating manual (Task 2.I). This is
        -- the only place a genuine spawn arms it; re-adopting a locomotive on load must
        -- never restock a cab the players have already been through.
        SLocker.arm(e, false)
    end
    -- v1.0.2 (persistence): remember that a locomotive EXISTS in this world. On a
    -- restart the old loco's chunk may not be streamed yet when a client sends
    -- "ready"; without this flag the ready handler spawned a SECOND loco at the
    -- depot, and the later duplicate sweep then removed one of them (the parked
    -- train the player had left behind). See the ready handler.
    markSpawned()
    -- Printed unconditionally, not behind dbg(): what state she was found in is the
    -- premise of the whole first hour, and on 2026-08-17 the only way to discover that
    -- the roll had not run was to sit in the cab and notice she started too easily.
    -- Same shape and the same numbers as the singleplayer line in RR_Depot, so the two
    -- can be read side by side.
    if spawnInfo then
        print(string.format(
            "[Railroader] spawn: K&L 800 found on day %.0f since the apocalypse -- "
            .. "fuel %s (%.0f%%), battery %.0f%%, diesel quality %.0f%%, condition %.0f%%.",
            spawnInfo.days, tostring(spawnInfo.fuelTier), (spawnInfo.fuelFrac or 0) * 100,
            (e.engine.battery or 0) * 100, (e.engine.fuelQuality or 0) * 100,
            (e.engine.condition or 0) * 100))
    end
    dbg("SERVER add loco %s route=%s d=%.2f engine=%s pos=(%.1f,%.1f,%.1f) dir=(%.3f,%.3f)",
        tostring(e.id), tostring(routeId), distance or 0, tostring(e.engine.running),
        animal:getX(), animal:getY(), animal:getZ() or 0, e.dirX or 0, e.dirY or 0)
    return e
end

local function adopt(animal)
    local md = animal:getModData()
    if not (md and md.rrLoco) then return end
    -- THE SUPERSEDED CHECK IS NOT REPEATED HERE, AND THAT IS DELIBERATE. `reacquire`'s
    -- scan is the only caller of this function and it filters a superseded locomotive
    -- out before she can be `chosen`; a copy of the test here would be a second
    -- definition of the rule that no test could tell from its absence -- which is how
    -- `Rerail.clearJob` got in and how it left. IF YOU EVER CALL adopt() FROM SOMEWHERE
    -- ELSE, ask supersededMd(md) first: a locomotive from before an admin spawn must
    -- never become a record.
    local id = animal:getAnimalID()
    local existing = ServerTrain.byId[id]
    if existing then
        -- v1.0.5 (chunk reload): the same saved id can stream back as a NEW
        -- object after an unload -- re-bind the record instead of skipping, so
        -- the sim keeps driving the reloaded body from the world's truth.
        if existing.animal ~= animal then
            rebind(existing, animal)
        else
            existing._unloaded = false
        end
        return
    end
    local routeId = md.rrRouteId or RR.Routes.DEFAULT_ID
    if not RR.Routes.exists(routeId) then return end
    -- THE SERVER START BINDS HER TOO, and until 2026-09-13 it was the one bind with no
    -- shield at all -- no god mode, no invincibility, no revive. Every restart left the
    -- locomotive's animal mortal until her chunk happened to cycle; Белка's died, and a dead
    -- one skips the physics block in silence. Revive, then shield: see shieldAnimal.
    shieldAnimal(animal, "adopt")
    local e = { animal = animal, id = id, route = RR.Routes.get(routeId), routeId = routeId,
        -- HER OWN stamp, not the live counter: a locomotive adopted before a bump keeps
        -- the generation she was built with, so `save` cannot quietly promote her.
        gen = tonumber(md.rrGen) or 0,
        distance = tonumber(md.rrDistance) or 0, drive = Drive.newState(), engine = Engine.newState(), baseId = routeId,
        reverser = tonumber(md.rrReverser) or 0, throttle = 0, brakeInput = 0,
        lightState = { head = RR.Lights.normHead(md.rrHead), cab = md.rrCabLight and true or false, boards = true },
        hornOn = false, bellOn = false, faceSign = tonumber(md.rrFaceSign) or 1, _lastCmdSeq = 0 }
    -- Composition off the head's modData. Absent (every save written before M2,
    -- and every save of a bare locomotive since) decodes to a consist of one, so
    -- old saves need no migration and new ones need no flag.
    bindUnits(e, Consist.decode(md.rrConsist, id, { seats = HEAD_SEATS }))
    Consist.head(e.units).animal = animal
    -- ...and whose seat she is holding (2026-08-22, defect (X)). Read here rather
    -- than left to the tick, because this is the ONLY path by which a claim survives
    -- a server restart: nothing else in this file remembers who was aboard.
    decodeClaims(e, md.rrSeatClaim)
    -- A SINGLEPLAYER SAVE WITH CARS AT HER NOSE IS ADOPTED WHOLE (step 4a; owner's decision 3,
    -- first half). Until 4a this refused it -- "cars in front of the locomotive are not carried
    -- on a server yet" -- and kept her alone, because this file read units[1] as the head; it
    -- asks RR_Consist.head everywhere now, so a malformed list is the one thing still refused.
    local okConsist, whyConsist = Consist.check(e.units)
    if okConsist and not Consist.headIndex(e.units) then
        okConsist, whyConsist = false, "no locomotive in the list"
    end
    if not okConsist then
        print("[Railroader] saved consist for " .. tostring(id) .. " is malformed ("
              .. tostring(whyConsist) .. ") -- falling back to the locomotive alone.")
        bindUnits(e, Consist.single(id, { seats = HEAD_SEATS }))
        Consist.head(e.units).animal = animal
    end
    -- ONE OWNER PER CAR (4d): a car the cuts registry gives to a standing cut is not hers, whatever
    -- her save says -- RR_Train.trimOwned, the rule singleplayer's RR_Cars.onAdopt asks.
    do
        local trimmed, notes = RR.Train.trimOwned(e.units, ServerTrain.cutOwnerOf)
        if notes then
            for _, n in ipairs(notes) do
                print(string.format("[Railroader] loco %s lists car %s at unit %d, but the cuts registry"
                      .. " gives it to cut %s -- the train drops it and everything %s it", tostring(id),
                      tostring(n.id), n.i, tostring(n.cut), n.behind and "behind" or "in front of"))
            end
            bindUnits(e, trimmed)
            Consist.head(e.units).animal = animal
            pcall(function() md.rrConsist = Consist.encode(e.units) end)
        end
    end
    e.engine.fuel = tonumber(md.rrFuel) or e.engine.fuel
    e.engine.battery = tonumber(md.rrBattery) or e.engine.battery
    e.engine.condition = tonumber(md.rrCond) or e.engine.condition
    e.engine.frame = tonumber(md.rrFrame) or 1.0   -- an old save: a sound frame
    -- ...and read it back (defect (F), 2026-08-17). The `or` keeps an old save working:
    -- a locomotive saved before this shipped has no rrFuelQ, and fresh diesel is the
    -- right thing to assume for one that has been running on it all along.
    e.engine.fuelQuality = tonumber(md.rrFuelQ) or e.engine.fuelQuality
    -- ...and the re-railing job she was left half-way through (Task 2.M slice 2). Read
    -- through the same codec that wrote it; a locomotive with nothing banked reads as a
    -- fresh job rather than as nil, so no caller downstream has to ask the question twice.
    if Rerail then e.job = Rerail.readJob(md) end
    -- v1.0.4 (restart continuity): restore the last saved velocity -- a restart
    -- mid-motion resumes with the no-driver emergency brake bleeding it to a
    -- stop instead of the loco magically appearing parked at the save point.
    -- PARKED SINCE 2026-11-14 (owner): a save made mid-motion (a scheduled restart under a moving
    -- train, a driver who jumped off at speed) came back at that speed the moment a player first walked
    -- near -- possibly days later -- and the train ran hundreds of tiles into unloaded ground in front
    -- of him, stranding its car parts and collider chain where the loaded ground ended (testbed run6:
    -- 29 m/s, 636 tiles). A locomotive adopted from the save now stands, as in singleplayer.
    -- `RESUME_SAVED_SPEED = true` restores v1.0.4's continuity (for an A/B).
    if md.rrV and ServerTrain.RESUME_SAVED_SPEED then
        e.drive.v = tonumber(md.rrV) or 0
    elseif md.rrV and math.abs(tonumber(md.rrV) or 0) > 0.05 then
        print(string.format("[Railroader] loco %s was saved moving at %.1f m/s -- adopted PARKED",
            tostring(e.id), tonumber(md.rrV) or 0))
    end
    e.derailed = md.rrDerailed and true or false
    -- ...and the pose it was frozen at, so a wreck comes back where it fell rather than
    -- square on the rails (which is exactly what every reload did before 2026-08-19).
    if e.derailed and md.rrDerailX then
        e.derailPose = { x = md.rrDerailX, y = md.rrDerailY, z = md.rrDerailZ or 0,
                         dirX = md.rrDerailDX or 0, dirY = md.rrDerailDY or -1 }
    end
    -- Don't resume running an out-of-order loco (condition 0): the immobilization
    -- stall below would only stop it on the first tick. Same rule as the SP client.
    if md.rrEngineOn and not Engine.engineDead(e.engine) then
        Engine.forceStart(e.engine)
    end
    ServerTrain.active[#ServerTrain.active + 1] = e; ServerTrain.byId[id] = e
    -- A fresh record for an id that clients may already have a tracker for (this
    -- is the re-stream path): every one of them owes a re-base. See markResync.
    markResync(e)
    -- A saved loco just streamed back in: this save HAS had its one spawn, so
    -- no later depot attempt may create a second one (v1.0.7 flag unification).
    markSpawned()
    -- RE-ANCHOR FROM WHERE SHE ACTUALLY STANDS, AND DO IT BEFORE applyPose.
    --
    -- This line used to be `reanchor(e)`, which locates from `pose(e)` -- the route
    -- and the saved distance. That pair is precisely what a reload cannot trust:
    -- `rrDistance` is an arc length on the through-route the sim was running, and
    -- which END that route was built from is not saved. Read forwards, a locomotive
    -- parked at the shed with her reverser back was relocated to the far side of the
    -- county on the next server start. The full arithmetic is in reanchor's own
    -- header; the short version is that only `animal:getX()/getY()` is unambiguous.
    --
    -- The heading comes from the save as well. `rrDirX`/`rrDirY` were written by
    -- save() and read by NOBODY until now: without them this locates with a default
    -- heading of (1,0) and can build the route from the wrong end -- which no longer
    -- moves her (the position is the authority) but does reverse her mileage, and
    -- would leave a driver's first press of the throttle taking her the other way.
    reanchorFromWorld(e, tonumber(md.rrDirX), tonumber(md.rrDirY))
    -- ...and pose her as what she IS. A wreck restored out of `rrDerailX..` above is held
    -- at that frozen pose; anything else is posed from the route. A bare `applyPose` here
    -- is what made a derailed locomotive come back parallel to the rails after every
    -- server start -- offset intact, angle gone. See poseAfterBind.
    poseAfterBind(e)
    dbg("SERVER adopt loco %s derailed=%s route=%s d=%.2f engine=%s pos=(%.1f,%.1f,%.1f) dir=(%.3f,%.3f)",
        tostring(id), tostring(e.derailed), tostring(e.routeId), e.distance or 0,
        tostring(e.engine.running), animal:getX(), animal:getY(), animal:getZ() or 0,
        e.dirX or 0, e.dirY or 0)
    if SLocker then
        SLocker.onSpawn(e, tonumber(md.rrBoxX), tonumber(md.rrBoxY), tonumber(md.rrBoxZ))
        -- ...and a locomotive that was in this world BEFORE the cab container existed is
        -- owed one too, once: her first locker is a first opening rather than a restock.
        -- Refuses anything already stamped, so it is a no-op on every later load.
        SLocker.arm(e, true)
    end
    if Collision then
        -- v1.0.5 (restart leftovers): the PREVIOUS session's wall
        -- segments are persisted in the save with the same rrWallLoco. Drop them
        -- before spawning the fresh chain, or they linger as invisible blockers
        -- at the old spot ("重启后车不见了，原地留下碰撞箱").
        if Collision.dropWalls then Collision.dropWalls(e) end
        if Collision.onSpawn then Collision.onSpawn(e) end
    end
end

--------------------------------------------------------------------------
-- STEP 4d (2026-09-23): STANDING CUTS ON A SERVER. ROLLING_STOCK_DESIGN part X, audit D1/D2/D5/A7,
-- G2/G5, decisions 2, 3, 5 and 7.
--
-- A CUT IS A RECORD SHAPED LIKE A TRAIN, exactly as in singleplayer (client/RR_Cuts): `units` with
-- its FIRST CAR as unit 1 at offset 0, `route`, `distance`, `baseId`, `anchor`, `derailed`,
-- `isCut = true` -- so RR_Body.trainPose / trainGauge / jointPoint / trainEject / trainClearOf and
-- RR_Coupling.switchLockedBy measure it with no second copy (RR_Body.headIndex is 1 for a cut, and
-- its physical pose is `lastPose` = its first car's `u.wreck or u.rigid`, which poseCut writes).
--
-- ITS ROUTE IS BUILT FROM A WORLD POINT, NEVER A MILEAGE ((T), (AB)): the anchor is the rail point
-- under its first car and the heading of the route there, and RR_TrackGraph.anchorRoute -- the one
-- locator singleplayer's cut and RR_TrainEntity.reanchor call -- rebuilds the route from it on the
-- split and on every load. A route with no switch graph keeps its saved mileage (the same rule).
--
-- THE SAVE IS SINGLEPLAYER'S, key for key (decision 3): `rrConsist` on the first car's animal (nil
-- for a cut of one), `rrCarOf` on every car = the cut's id, and the registry row in RR_World.rrCuts
-- written through RR_Coupling.writeCutRow. A world carried from solo brings its cuts with it, and
-- one carried back takes them home. A cut whose first car's chunk has not streamed in is WAITING,
-- not lost: its registry row owns its cars, and the car sweep below leaves them alone.
--
-- IT DOES NOT MOVE, SO ITS TICK IS SMALL (tickCuts): the bodies are re-pinned at their frozen poses
-- (the engine's own AI must not walk a car off -- holdStill, the 4c lesson) and the zombies it
-- stands on are put outside it. No crush, no obstacle probe. Coupling onto it is 4e.
--
-- CLIENTS ARE TOLD ON THEIR OWN CHANNEL (decision 5): S->C `cut` { id, rid, route, d, x, y, z, dx,
-- dy, u, dr, v } -- the ANCHOR in world coordinates and the whole composition with each car's
-- state (`u` always present) -- when a player comes within FAR_RANGE of its nearest unit and on
-- every change, and S->C `cutgone` { id } when he leaves the band or the cut goes. Checked once a
-- second: a cut does not move. The pure verdict is RR_Coupling.cutVisibility.
--------------------------------------------------------------------------
-- (THE HELPERS ARE FIELDS OF CutSys, NOT LOCALS. This file sits at the 200-locals ceiling of its main
-- chunk, and Kahlua's compiler does not free a do-block's locals the way Lua 5.4 does: a first cut
-- with ~20 local helpers inside `do ... end` passed every test here and failed to COMPILE in the
-- game -- `Index 200 out of bounds for length 200 at LexState.new_localvar` (2026-09-24). A table
-- field costs no slot at all. Add nothing to this file's main chunk as a local.)
local CutSys = {}
do
ServerTrain.cuts        = {}      -- the standing cuts this session poses
ServerTrain.cutAdopted  = {}      -- cut id -> true: seen this session (the sweep's "owner adopted")
ServerTrain._cutTold    = {}      -- online id -> { [cut id] = version last sent }
ServerTrain.CUT_HYST    = 20      -- tiles past FAR_RANGE before a player is told a cut is gone
ServerTrain.CUT_VIS_TICKS = 60    -- sim ticks between visibility passes (1 Hz)
ServerTrain.CUT_FACE_EVERY_PIN = true   -- a standing car's heading re-told at every pin (false = the heartbeat only)
ServerTrain.cutFaceDrifts = 0
ServerTrain.CUT_PIN_TICKS = 6     -- sim ticks between re-pins of a standing cut's bodies (10 Hz)
ServerTrain.CUT_EJECT_TICKS = 6   -- sim ticks between zombie ejects out of a standing cut (10 Hz; 2026-09-28, RR_Prof)
ServerTrain.CAR_SWEEP   = true    -- false = the car sweep only reports what it would remove
ServerTrain.carSwept    = 0
ServerTrain.cutSent, ServerTrain.cutGoneSent = 0, 0

CutSys.REG_KEY = "rrCuts"      -- RR_World.rrCuts, the key singleplayer's RR_Cuts writes

-- records() -> every record with bodies in THIS process: the trains, then the standing cuts. The
-- server's half of RR_Body.bindRecords (4a-0 left the slot for it): bound here so a shared rule that
-- asks RR_Body.records -- trainClearOf's "not into another record" -- sees a cut beside a train.
CutSys.recScratch = {}
function ServerTrain.records()
    for k = #CutSys.recScratch, 1, -1 do CutSys.recScratch[k] = nil end
    for _, e in ipairs(ServerTrain.active) do CutSys.recScratch[#CutSys.recScratch + 1] = e end
    for _, c in ipairs(ServerTrain.cuts) do CutSys.recScratch[#CutSys.recScratch + 1] = c end
    return CutSys.recScratch
end
ServerTrain.recordSource = {
    who = "server",
    lists = {
        function() return ServerTrain.active end,
        function() return ServerTrain.cuts end,
    },
}
if RR.Body and RR.Body.bindRecords then RR.Body.bindRecords(ServerTrain.recordSource) end

function CutSys.cutRegistry()
    local wd = worldData()
    if type(wd[CutSys.REG_KEY]) ~= "table" then wd[CutSys.REG_KEY] = {} end
    return wd[CutSys.REG_KEY]
end
ServerTrain.cutRegistry = CutSys.cutRegistry

-- cutOwnerOf(carId) -> the id of the cut that owns this car, or nil: the live cuts first, then
-- the registry (a waiting cut still owns its cars). What RR_Train.trimOwned asks on adopt.
function ServerTrain.cutOwnerOf(carId)
    if carId == nil then return nil end
    for _, c in ipairs(ServerTrain.cuts) do
        for _, u in ipairs(c.units) do if u.id == carId then return c.id end end
    end
    for _, row in pairs(CutSys.cutRegistry()) do
        if type(row) == "table" and row.ids then
            for _, id in ipairs(row.ids) do if id == carId then return row.id end end
        end
    end
    return nil
end

function CutSys.cutById(id)
    for _, c in ipairs(ServerTrain.cuts) do
        if c.id == id or tostring(c.id) == tostring(id) then return c end
    end
    return nil
end
ServerTrain.cutById = CutSys.cutById

-- the rail point under a mileage, on the CENTRELINE (no calibration: that is a render nudge, not
-- a place), and the direction the route increases there -- singleplayer's RR_Cuts.anchorAt
function CutSys.cutAnchor(route, d)
    local p = Spline.sample(route, d)
    local dx, dy = p.dirX, p.dirY
    if not dx then
        local b = Spline.bodyPose(route, d, 1)
        dx, dy = b.dirX, b.dirY
    end
    return { x = p.x, y = p.y, z = p.z or 0, dirX = dx or 1, dirY = dy or 0 }
end

-- CutSys.cutRoute(c) -> true when the route was rebuilt from the anchor (RR_TrackGraph.anchorRoute)
-- A STANDING CUT NEVER MOVES (Task 3.E §3.3/§3.5, singleplayer's RR_Cuts.routeFromAnchor has the
-- same guards): no registered rail within OFF_GRAPH_TOL of the anchor strands it on a stub through
-- the anchor; a stranded cut takes a rebuilt route only when it passes under the anchor.
function CutSys.cutRoute(c)
    local a = c.anchor
    if a and c.baseId and RR.TrackGraph and RR.TrackGraph.has and RR.TrackGraph.has(c.baseId) then
        local TE = RR.TrackExt
        local maxOff = TE and (c.derailed and TE.C.OFF_GRAPH_WRECK or TE.C.OFF_GRAPH_TOL) or nil
        local route, sHere, key = RR.TrackGraph.anchorRoute(c.baseId, a.x, a.y, a.dirX, a.dirY, maxOff)
        if not route and sHere == "offgraph" and TE then
            local back = 0
            for _, u in ipairs(c.units or {}) do
                local o = tonumber(u.offset) or 0
                if o > back then back = o end
            end
            if not c.stranded then
                print(string.format("[Railroader] cut %s STRANDED at (%.1f, %.1f): no registered rail within %.1f tiles -- it stays where it is",
                      tostring(c.id), a.x, a.y, TE.C.OFF_GRAPH_TOL))
            end
            c.route, c.distance = TE.stub(a.x, a.y, 0, a.dirX or 1, a.dirY or 0, back + 15, 15)
            c.stranded = true
            c.routeStateKey = RR.TrackGraph.stateKey(c.baseId)
            return true
        end
        if route and c.stranded and c.route and c.route.stub and TE and not TE.under(c.route, c.distance, route, sHere) then
            c.routeStateKey = key
            return true
        end
        if route then
            c.route, c.distance, c.routeStateKey = route, sHere, key
            if c.stranded then
                c.stranded = nil
                print("[Railroader] cut " .. tostring(c.id) .. " back on registered track")
            end
            return true
        end
    end
    if not c.route and c.routeId and RR.Routes.exists(c.routeId) then c.route = RR.Routes.get(c.routeId) end
    return false
end

function CutSys.tagCar(u, ownerId)
    local a = u and u.animal
    if not a then return end
    pcall(function()
        local md = a:getModData()
        md[Consist.MD_CAR] = true
        md[Consist.MD_OF] = ownerId
    end)
end

-- CutSys.persistCut(c): the cut's composition on its first car (when that body is here) and its registry
-- row. Called on a CHANGE, never per tick.
function CutSys.persistCut(c)
    local u1 = c.units[1]
    if u1 and u1.animal then
        local enc = Consist.encode(c.units)
        pcall(function() u1.animal:getModData().rrConsist = enc end)
    end
    -- the net's switches go with the row, so a WAITING cut holds its points (2026-09-25)
    local swl = nil
    if c.baseId and RR.TrackGraph and RR.TrackGraph.has and RR.TrackGraph.has(c.baseId) then
        swl = RR.TrackGraph.switches(c.baseId)
    end
    RR.Coupling.writeCutRow(CutSys.cutRegistry(), c, swl)
end
ServerTrain.persistCut = CutSys.persistCut

-- CutSys.poseCut(c): every car at its frozen pose -- on the rails at its own mileage, or at its `u.wreck`.
-- The rigid pose is computed once per route (a cut does not move); the bodies are pinned on the
-- timer, and their AI held still (holdStill's note).
function CutSys.poseCut(c)
    if not c.route then return end
    local fresh = (c._posedRoute ~= c.route or c._posedD ~= c.distance)
    for _, u in ipairs(c.units) do
        if fresh or not u.rigid then u.rigid = unitPose(c, u) end
        local wp = u.wreck or u.rigid
        u.pose = wp
        local a = u.animal
        if a then
            -- A CAR STANDING ON THE RAILS IS TOLD ITS HEADING AT EVERY PIN, like her body and a
            -- moving train's cars, which are written every tick (owner, 2026-09-24, the 4d run:
            -- right after an uncoupling the car swung round for a moment and came back). With the
            -- write left to pinAt's change/heartbeat rule a standing cut was re-told once in 360
            -- ticks, and every heartbeat found it at the SAME wrong angle (66.90 / 24.08 deg in the
            -- log, both ends, again and again) -- something in the engine turns a standing animal
            -- and nothing but our write turns it back. Which engine writer it is was not found; the
            -- difference that matters is the one against everything that never showed it: those are
            -- written every tick. The drift is MEASURED before the write so the instrument survives
            -- the fix (`ServerTrain.cutFaceDrifts`, printed first few and then rarely). A wreck is
            -- not re-told: its non-iso angle is WRECK_FACING_ONCE's case, and pinAt's own rule holds.
            if ServerTrain.CUT_FACE_EVERY_PIN and not u.wreck then
                -- measured against the DRAWN heading (pinAt writes that one: a turned car, `u.f`)
                local ffx, ffy = wp.dirX, wp.dirY
                if u.f == true then ffx, ffy = -(ffx or 0), -(ffy or 0) end
                local off = faceOff(a, ffx, ffy)
                if off and off > (ServerTrain.FACING_TOLERANCE or 2.0) then
                    ServerTrain.cutFaceDrifts = (ServerTrain.cutFaceDrifts or 0) + 1
                    local n = ServerTrain.cutFaceDrifts
                    if n <= 5 or n % 200 == 0 then
                        print(string.format("[Railroader] cut %s: car %s stood %.2f deg off the rails"
                              .. " between pins -- re-told (#%d)", tostring(c.id), tostring(u.id), off, n))
                    end
                end
                u._wroteDirX = nil          -- pinAt: `turned`, i.e. write it now
            end
            pinAt(u, a, wp)
            pcall(holdStill, a)
        end
    end
    c._posedRoute, c._posedD = c.route, c.distance
    local u1 = c.units[1]
    c.lastPose = u1 and (u1.wreck or u1.rigid) or nil
    c.pose = c.lastPose
    c.animal = u1 and u1.animal or nil
end
ServerTrain.poseCut = CutSys.poseCut

function CutSys.cutPacket(c)
    local a = c.anchor or {}
    return { id = c.id, rid = c.baseId, route = c.routeId, d = c.distance,
             x = a.x, y = a.y, z = a.z or 0, dx = a.dirX, dy = a.dirY,
             u = Consist.encodeWire(c.units, true), dr = c.derailed and true or nil,
             v = c.version or 0 }
end
ServerTrain.cutPacket = CutSys.cutPacket

-- the squared distance from a player to the NEAREST unit of a cut (nil before its first pose)
function CutSys.cutD2(c, px, py)
    local best
    for _, u in ipairs(c.units) do
        local p = u.pose
        if p and p.x then
            local dx, dy = px - p.x, py - p.y
            local d2 = dx * dx + dy * dy
            if not best or d2 < best then best = d2 end
        end
    end
    return best
end

-- CutSys.cutsVisibility(onlyCut, onlyPlayer): the decision-5 pass. Everyone by default; a changed cut is
-- pushed at once (onlyCut); a player's welcome is answered at once (onlyPlayer).
function CutSys.cutsVisibility(onlyCut, onlyPlayer)
    if #ServerTrain.cuts == 0 then return end
    local players = getOnlinePlayers()
    if not players then return end
    for i = 0, players:size() - 1 do
        local p = players:get(i)
        local pid = p and p:getOnlineID()
        if pid and (onlyPlayer == nil or onlyPlayer == p) then
            local told = ServerTrain._cutTold[pid]
            if not told then told = {}; ServerTrain._cutTold[pid] = told end
            for _, c in ipairs(ServerTrain.cuts) do
                if onlyCut == nil or onlyCut == c then
                    local verdict = RR.Coupling.cutVisibility(CutSys.cutD2(c, p:getX(), p:getY()), told[c.id],
                        c.version or 0, FAR_RANGE, ServerTrain.CUT_HYST)
                    if verdict == "send" then
                        sendServerCommand(p, "RailroaderMP", "cut", CutSys.cutPacket(c))
                        told[c.id] = c.version or 0
                        ServerTrain.cutSent = ServerTrain.cutSent + 1
                    elseif verdict == "gone" then
                        sendServerCommand(p, "RailroaderMP", "cutgone", { id = c.id })
                        told[c.id] = nil
                        ServerTrain.cutGoneSent = ServerTrain.cutGoneSent + 1
                    end
                end
            end
        end
    end
end
ServerTrain.cutsVisibility = CutSys.cutsVisibility

-- CutSys.cutChanged(c): a new version, pushed to everybody in range now and not a second later
function CutSys.cutChanged(c)
    c.version = (c.version or 0) + 1
    CutSys.cutsVisibility(c)
end
ServerTrain.cutChanged = CutSys.cutChanged

-- CutSys.dropCutRecord(c): the record, its adoption, its registry row -- and every client that holds it is
-- told it is gone. The bodies are the caller's business (a delete removes them, a merge keeps them).
function CutSys.dropCutRecord(c)
    for k, x in ipairs(ServerTrain.cuts) do
        if x == c then table.remove(ServerTrain.cuts, k); break end
    end
    -- cutAdopted[c.id] is KEPT: a tombstone that tells the car sweep "this cut was seen and does not
    -- list the car", so a body left tagged to it is litter rather than a car waiting for its owner
    RR.Coupling.clearCutRow(CutSys.cutRegistry(), c.id)
    local players = getOnlinePlayers()
    for i = 0, (players and players:size() or 0) - 1 do
        local p = players:get(i)
        local pid = p and p:getOnlineID()
        local told = pid and ServerTrain._cutTold[pid]
        if told and told[c.id] ~= nil then
            sendServerCommand(p, "RailroaderMP", "cutgone", { id = c.id })
            ServerTrain.cutGoneSent = ServerTrain.cutGoneSent + 1
        end
    end
    for _, told in pairs(ServerTrain._cutTold) do told[c.id] = nil end
end

-- CutSys.makeCut(src, tail, d1, why) -> the new cut. `tail` is RR_Coupling.splitAt's (new unit tables,
-- re-based to the first car) and `d1` the first car's mileage on `src.route`.
function CutSys.makeCut(src, tail, d1, why)
    local u1 = tail[1]
    local c = {
        isCut = true, id = u1.id, units = tail,
        baseId = src.baseId, routeId = src.routeId,
        route = src.route, distance = d1, ox = 0, oy = 0, oz = 0,
        speed = 0, drive = { v = 0 }, animal = u1.animal,
        derailed = false, version = 0, label = "cut:" .. tostring(u1.id),
    }
    for _, u in ipairs(tail) do
        -- BORN DERAILED when it carries a wreck (3f): the cars keep their frozen poses and
        -- coupling to it is refused (the registry row says so too)
        if u.wreck then c.derailed = true end
        u._gauge = nil
        u.rigid = nil
        CutSys.tagCar(u, c.id)
    end
    c.anchor = CutSys.cutAnchor(src.route, d1)
    local fromGraph = CutSys.cutRoute(c)
    table.insert(ServerTrain.cuts, c)
    ServerTrain.cutAdopted[c.id] = true
    CutSys.poseCut(c)
    CutSys.persistCut(c)
    print(string.format("[Railroader] cut %s: %d car(s) left standing on '%s' at (%.1f, %.1f)%s%s%s",
          tostring(c.id), #tail, tostring(c.baseId or c.routeId), c.anchor.x, c.anchor.y,
          fromGraph and "" or " (no switch graph: its mileage is kept)",
          c.derailed and " -- DERAILED (it carries a wreck)" or "",
          why and (" -- " .. why) or ""))
    CutSys.cutChanged(c)
    return c
end

--------------------------------------------------------------------------
-- ServerTrain.split(e, j, who) -> the new cut, or nil, why       (decision 2: anyone may)
--
-- THE HAND-OVER, singleplayer's RR_Cuts.split with the server's writers: RR_Coupling.splitAt says
-- which side stays (behind her, or -- cars at her nose -- in front, `ahead`), setConsist makes the
-- front the train (bind, pose, save, the `consist` event), makeCut makes the rest a cut. The caller
-- has already asked RR_Coupling.uncoupleRefusal; this keeps split's own last word -- a moving train,
-- a joint that does not exist, a first car whose body is not here (its rrConsist has to go on it).
-- A WRECK REFUSES NOTHING (3f): the cut is born derailed when it carries one.
--------------------------------------------------------------------------
function ServerTrain.split(e, j, who)
    local units = unitList(e)
    if #units < 2 then return nil, "no car is coupled to her" end
    local v = math.abs((e.drive and e.drive.v) or 0)
    if v > STOPPED_SPEED then return nil, string.format("she is moving (%.2f m/s)", v) end
    local front, tail, ahead = RR.Coupling.splitAt(units, tonumber(j))
    if not front then return nil, tostring(tail) end
    if not tail[1].animal then
        return nil, "car " .. tostring(tail[1].id) .. " has not streamed in (its chunk is not loaded)"
    end
    local d1 = Consist.unitDistance(e.distance, ahead and units[1] or units[j + 1])
    local src = { baseId = e.baseId, routeId = e.routeId, route = e.route }
    local okC, whyC = ServerTrain.setConsist(e, front)
    if not okC then return nil, "the train would be malformed: " .. tostring(whyC) end
    local c = CutSys.makeCut(src, tail, d1, "uncoupled by " .. tostring(who or "?"))
    print(string.format("[Railroader] %s uncoupled locomotive %s at joint %d: the train keeps %d unit(s),"
          .. " cut %s stands %s her", tostring(who or "?"), tostring(e.id), j, #front, tostring(c.id),
          ahead and "IN FRONT OF" or "behind"))
    return c
end

-- DEV (2026-09-26, the 4e run: E2 "a cut ahead of her" cannot be set up at the Muldraugh depot,
-- where the rails end behind the shed). carsAhead(e, n, who) -> cut, msg: n dummy cars stood as a
-- CUT on the rails in front of her nose, AHEAD_GAP tiles from her front coupler face to the cut's
-- near one -- so driving forward couples her nose onto it. Everything after the bodies are made is
-- the uncoupling's own path (CutSys.makeCut: tags, anchor, route from the anchor, pose, save,
-- registry row, the `cut` packet), so the cut it leaves is indistinguishable from one uncoupled at
-- her nose. Same guards as /rrcar add: standing, on the rails, loaded, within the track.
ServerTrain.AHEAD_GAP = 6
function ServerTrain.carsAhead(e, n, who, kind, skin)
    kind = kind or ServerTrain.CAR_KIND
    local k = Consist.KINDS[kind]
    local def = AnimalDefinitions and AnimalDefinitions.getDef(k and k.animal or "")
    if not (k and k.bodyLength and def) then return nil, "no car kind '" .. tostring(kind) .. "' on this server" end
    if not (e and e.animal and e.route) then return nil, "no locomotive" end
    if e.derailed then return nil, "she is derailed" end
    if e._unloaded then return nil, "her chunk is not loaded" end
    local v = math.abs((e.drive and e.drive.v) or 0)
    if v > STOPPED_SPEED then return nil, string.format("she is moving (%.2f m/s) -- stop her first", v) end
    local want = math.max(1, math.min(6, math.floor(tonumber(n) or 1)))
    local list = { Consist.newUnit(kind, nil, 0) }
    for _ = 2, want do Consist.append(list, kind, nil, 0) end
    -- her FRONT coupler face: the front-most unit of her train (cars may stand at her nose already)
    local units = unitList(e)
    local fu = units[1]
    local face = Consist.unitDistance(e.distance, fu) + (Consist.halfCoupler(fu, headHalfCoupler(e)) or 0)
    local last = list[#list]
    local dFirst = face + (tonumber(ServerTrain.AHEAD_GAP) or 6) + (last.offset or 0) + (Consist.halfCoupler(last, 0) or 0)
    local far = dFirst + (Consist.halfCoupler(list[1], 0) or 0)
    if not e.route.looped and e.route.length and far > e.route.length then
        return nil, string.format("no room ahead of her: the cut would stand %.1f tiles past the end of the track",
            far - e.route.length)
    end
    local at = { route = e.route, distance = dFirst }
    local made = {}
    for _, u in ipairs(list) do
        local p = unitPose(at, u)
        local a
        pcall(function()
            a = addAnimal(getCell(), math.floor(p.x), math.floor(p.y), math.floor(p.z or 0),
                          k.animal, (Consist.breedFor(def, kind, skin)))
        end)
        if not a then
            for _, m in ipairs(made) do removeAnimal(m) end
            return nil, "addAnimal failed ahead of her -- is that ground loaded?"
        end
        made[#made + 1] = a
        pcall(function() a:addToWorld() end)
        shieldAnimal(a, "car")
        pcall(function()
            local beh = a:getBehavior()
            if beh then beh:setBlockMovement(true) end
        end)
        pcall(function() a:setAnimalID(Consist.nextAnimalId(ModData.getOrCreate("RR_World"))) end)
        u.id, u.animal, u.condition = a:getAnimalID(), a, 1.0
        local md = a:getModData()
        md[Consist.MD_CAR] = true
        Consist.writeUnit(md, u)
    end
    local c = CutSys.makeCut({ baseId = e.baseId, routeId = e.routeId, route = e.route }, list, dFirst,
        "stood ahead of locomotive " .. tostring(e.id) .. " by " .. tostring(who or "?") .. " (/rrcar ahead)")
    return c, string.format("cut %s of %d car(s) stands %.0f tiles ahead of locomotive %s's nose -- drive forward"
        .. " onto it", tostring(c.id), #list, tonumber(ServerTrain.AHEAD_GAP) or 6, tostring(e.id))
end

--------------------------------------------------------------------------
-- STEP 5e (V5, 2026-09-28): a standing cut MADE FROM NOTHING, and two standing cuts JOINED -- the
-- server's halves of singleplayer's RR_Cuts.spawnStanding / RR_Cuts.join, which the vanilla-boxcar
-- replacement (shared RR_VanillaCarsWork, bound here by RR_ServerVanillaCars) stands on.
--   spawnStanding(spec, why) -> cut | nil, why. spec = { baseId, x, y, hx, hy, cars = {{kind, skin}} }:
--     (x, y) the FIRST car's centre on the authored polyline, (hx, hy) out of the cut through it --
--     the route is built from that WORLD point (RR_TrackGraph.anchorRoute, never a mileage: (T)/(AB)),
--     the bodies as /rrcar ahead makes them, then makeCut: tags, anchor, pose, row, the `cut` packet.
--     A body that cannot be made removes the ones already made and touches nothing else.
--   joinCuts(front, back) -> front | nil, why. `back` behind `front` (higher offsets), refused unless
--     back's first car stands where RR_Consist.spacing puts it (JOIN_TOL) -- two cuts merely near
--     each other are not coupled. Nothing moves; back's record goes (dropCutRecord: `cutgone`).
--------------------------------------------------------------------------
ServerTrain.JOIN_TOL = 0.5
function ServerTrain.spawnStanding(spec, why)
    if not (spec and spec.cars and #spec.cars >= 1) then return nil, "no cars" end
    if not (RR.TrackGraph and RR.TrackGraph.anchorRoute) then return nil, "RR_TrackGraph not loaded" end
    local baseId = spec.baseId or "main"
    local route, sHere = RR.TrackGraph.anchorRoute(baseId, spec.x, spec.y, spec.hx, spec.hy)
    if not route then return nil, string.format("no track at (%.1f, %.1f)", spec.x or 0, spec.y or 0) end
    local list = {}
    for i, car in ipairs(spec.cars) do
        if i == 1 then list[1] = Consist.newUnit(car.kind, nil, 0) else Consist.append(list, car.kind, nil, nil) end
    end
    local at = { route = route, distance = sHere }
    local made = {}
    for i, u in ipairs(list) do
        local k = Consist.KINDS[u.kind]
        local def = AnimalDefinitions and AnimalDefinitions.getDef(k and k.animal or "")
        if not (k and def) then
            for _, m in ipairs(made) do removeAnimal(m) end
            return nil, "no car kind '" .. tostring(u.kind) .. "' on this server"
        end
        local p = unitPose(at, u)
        local a
        pcall(function()
            a = addAnimal(getCell(), math.floor(p.x), math.floor(p.y), math.floor(p.z or 0),
                          k.animal, (Consist.breedFor(def, u.kind, spec.cars[i].skin)))
        end)
        if not a then
            for _, m in ipairs(made) do removeAnimal(m) end
            return nil, string.format("addAnimal failed for car %d at (%.1f, %.1f) -- is that ground loaded?", i, p.x, p.y)
        end
        made[#made + 1] = a
        pcall(function() a:addToWorld() end)
        shieldAnimal(a, "car")
        pcall(function()
            local beh = a:getBehavior()
            if beh then beh:setBlockMovement(true) end
        end)
        pcall(function() a:setAnimalID(Consist.nextAnimalId(ModData.getOrCreate("RR_World"))) end)
        u.id, u.animal, u.condition = a:getAnimalID(), a, 1.0
        local md = a:getModData()
        md[Consist.MD_CAR] = true
        Consist.writeUnit(md, u)
    end
    return CutSys.makeCut({ baseId = baseId, routeId = baseId, route = route }, list, sHere, why or "stood from nothing")
end

function ServerTrain.joinCuts(front, back)
    if not (front and back and front.isCut and back.isCut and front ~= back) then return nil, "not two cuts" end
    local lastF, firstB = front.units[#front.units], back.units[1]
    if not (lastF and firstB) then return nil, "an empty cut" end
    local sp = Consist.spacing(Consist.halfCoupler(lastF, 0) or 0, Consist.halfCoupler(firstB, 0) or 0,
                               Consist.COUPLER_GAP)
    local base = (tonumber(lastF.offset) or 0) + sp - (tonumber(firstB.offset) or 0)
    local want = unitPose(front, { kind = firstB.kind, offset = (tonumber(firstB.offset) or 0) + base })
    local have = unitPose(back, firstB)
    if not (want and have) then return nil, "no pose" end
    local off = math.sqrt((want.x - have.x) ^ 2 + (want.y - have.y) ^ 2)
    if off > ServerTrain.JOIN_TOL then
        return nil, string.format("they do not stand coupler to coupler (%.2f tiles out)", off)
    end
    for _, u in ipairs(back.units) do
        u.offset = (tonumber(u.offset) or 0) + base
        u._gauge, u.rigid = nil, nil
        front.units[#front.units + 1] = u
        CutSys.tagCar(u, front.id)
    end
    if firstB.animal then pcall(function() firstB.animal:getModData().rrConsist = nil end) end
    front.derailed = (front.derailed or back.derailed) and true or false
    CutSys.dropCutRecord(back)
    back._merged = true
    front._posedRoute = nil
    CutSys.poseCut(front)
    CutSys.persistCut(front)
    CutSys.cutChanged(front)
    print(string.format("[Railroader] joined cut %s behind cut %s: %d car(s) now", tostring(back.id),
                        tostring(front.id), #front.units))
    return front
end

-- deleteCut(c) -> car bodies removed: DEV (/rrcar cutdel). The record, its row, every client told.
-- A car whose body is not loaded keeps its `rrCarOf` naming this cut, and the id stays in
-- cutAdopted as a tombstone -- "adopted, and did not take it" -- so the car sweep clears the body
-- the moment its chunk streams in, instead of waiting on a cut that will never come back.
function ServerTrain.deleteCut(c)
    local n = 0
    -- 5b (owner, 2026-09-27): every car's cargo is put down beside it first
    if RR.ServerHold and RR.ServerHold.dumpUnit then
        for i = 1, #c.units do pcall(RR.ServerHold.dumpUnit, c, i) end
    end
    for _, u in ipairs(c.units) do
        if u.animal then removeAnimal(u.animal); u.animal = nil; n = n + 1 end
    end
    CutSys.dropCutRecord(c)
    ServerTrain.cutAdopted[c.id] = true
    print(string.format("[Railroader] cut %s deleted -- %d of %d car body(ies) removed%s", tostring(c.id), n,
          #c.units, (n < #c.units) and " (the rest are not loaded: the car sweep takes them when they are)" or ""))
    return n
end

--------------------------------------------------------------------------
-- CutSys.carsToCuts(e, why) -> how many cuts were made   (decision 7: /rrspawn force, and a retired
-- locomotive found later). Everything coupled to her stays standing where it is: the cars behind
-- her as one cut, the cars at her nose as another. Players' property is not destroyed. A car whose
-- body is not loaded goes into the cut all the same -- its row names it, and it binds when it comes.
--------------------------------------------------------------------------
function CutSys.carsToCuts(e, why)
    local units = e.units
    local h = units and Consist.headIndex(units)
    if not (h and #units > 1) then return 0 end
    local made = 0
    if h < #units then
        local front, tail = RR.Coupling.splitAt(units, h)
        if front then
            CutSys.makeCut(e, tail, Consist.unitDistance(e.distance, units[h + 1]), why)
            made = made + 1
            units = front
        end
    end
    if h > 1 then
        local front, tail = RR.Coupling.splitAt(units, h - 1)
        if front then
            CutSys.makeCut(e, tail, Consist.unitDistance(e.distance, units[1]), why)
            made = made + 1
            units = front
        end
    end
    e.units = units
    return made
end
ServerTrain.carsToCuts = CutSys.carsToCuts

-- CutSys.retiredCars(animal, md, find) -> cuts made: a locomotive being REMOVED (superseded, or swept by
-- /rrspawn force) whose save lists cars leaves them standing as cuts. Where she stands is read off
-- her animal and her saved heading, never off her saved mileage ((T)).
function CutSys.retiredCars(animal, md, lookup)
    if not (md and md.rrConsist) then return 0 end
    local id = animal:getAnimalID()
    local units = Consist.decode(md.rrConsist, id, { seats = HEAD_SEATS })
    if not (Consist.check(units) and Consist.headIndex(units)) then return 0 end
    units = RR.Train.trimOwned(units, ServerTrain.cutOwnerOf)       -- a car already cut stays cut
    if #units < 2 then return 0 end
    local routeId = md.rrRouteId or RR.Routes.DEFAULT_ID
    if not RR.Routes.exists(routeId) then return 0 end
    local tmp = { units = units, baseId = routeId, routeId = routeId, route = RR.Routes.get(routeId),
                  distance = tonumber(md.rrDistance) or 0 }
    local fx, fy = tonumber(md.rrDirX) or 1, tonumber(md.rrDirY) or 0
    local wx, wy = animal:getX(), animal:getY()
    if RR.Calib and RR.Calib.offsetFor then
        local ox, oy = RR.Calib.offsetFor(fx, fy)
        wx, wy = wx - (ox or 0), wy - (oy or 0)
    end
    if RR.TrackGraph and RR.TrackGraph.has and RR.TrackGraph.has(routeId) then
        local route, s = RR.TrackGraph.anchorRoute(routeId, wx, wy, fx, fy)
        if route then tmp.route, tmp.distance = route, s end
    end
    for _, u in ipairs(units) do
        if u.kind ~= "loco" and u.id ~= nil then
            u.animal = lookup and lookup(u.id) or nil
            if u.animal then carState(u) end
        end
    end
    local n = CutSys.carsToCuts(tmp, "the cars of retired locomotive " .. tostring(id))
    pcall(function() md.rrConsist = nil end)
    return n
end

-- CutSys.rowUnits(row, r) -> units, rebuilt: a cut's composition out of its REGISTRY ROW alone -- the
-- cars and their kinds, put coupler to coupler by RR_Consist.append as the train had them (a car turned
-- end for end loses its `f`). What adoptCut falls back on when the first car carries no rrConsist, and
-- the whole of what a WAITING cut's geometry is made of (4e: a train that meets one stops at it).
function CutSys.rowUnits(row, r)
    if row.ids and #row.ids > 1 then
        local units = { Consist.newUnit(row.kinds and row.kinds[1] or ServerTrain.CAR_KIND, row.ids[1], 0) }
        for k = 2, #row.ids do
            local u = Consist.append(units, row.kinds and row.kinds[k] or ServerTrain.CAR_KIND, nil, 0)
            u.id = row.ids[k]
        end
        return units, true
    end
    return { Consist.newUnit(r.firstKind or ServerTrain.CAR_KIND, r.id, 0) }, false
end

-- CutSys.adoptCut(a, row) -> true when the registry row became a live cut (its first car is in the cell)
function CutSys.adoptCut(a, row, lookup)
    local r = RR.Coupling.readCutRow(row)
    if not r then return false end
    local md = nil
    pcall(function() md = a:getModData() end)
    local units, rebuilt
    if md and md.rrConsist then
        units = Consist.decode(md.rrConsist, r.id)
    else
        -- the cut was made while its first car's body was elsewhere, so its composition is not on it
        units, rebuilt = CutSys.rowUnits(row, r)
    end
    local ok, why = Consist.check(units)
    if ok and Consist.headIndex(units) then ok, why = false, "a locomotive in a cut" end
    if not ok then
        print("[Railroader] cut " .. tostring(r.id) .. ": the saved composition is malformed ("
              .. tostring(why) .. ") -- leaving it waiting")
        return false
    end
    local c = {
        isCut = true, id = r.id, units = units,
        baseId = r.baseId, routeId = r.routeId, route = nil, distance = r.distance,
        ox = 0, oy = 0, oz = 0, anchor = r.anchor,
        speed = 0, drive = { v = 0 }, derailed = r.derailed, version = 0,
        label = "reloaded cut:" .. tostring(r.id),
    }
    local fromGraph = CutSys.cutRoute(c)
    if not c.route then
        print("[Railroader] cut " .. tostring(r.id) .. " stands on unknown route '"
              .. tostring(r.routeId) .. "' -- leaving it waiting")
        return false
    end
    local unbound = 0
    for _, u in ipairs(units) do
        u.animal = lookup(u.id)
        if u.animal then
            carState(u)
            shieldAnimal(u.animal, "cut")
            pcall(holdStill, u.animal)
            CutSys.tagCar(u, c.id)
        else
            unbound = unbound + 1
        end
        if u.wreck then c.derailed = true end
    end
    table.insert(ServerTrain.cuts, c)
    ServerTrain.cutAdopted[c.id] = true
    CutSys.poseCut(c)
    CutSys.persistCut(c)
    print(string.format("[Railroader] re-adopted cut %s -- %d car(s) on '%s' at (%.1f, %.1f)%s%s%s%s",
          tostring(c.id), #units, tostring(c.baseId or c.routeId), c.anchor.x, c.anchor.y,
          fromGraph and "" or " (no switch graph: saved mileage)",
          c.derailed and " DERAILED" or "",
          rebuilt and " -- composition rebuilt from the registry (its first car carried none)" or "",
          unbound > 0 and string.format(" -- %d car(s) not streamed in yet", unbound) or ""))
    CutSys.cutChanged(c)
    return true
end

-- CutSys.adoptCuts(find, seen): every registry row nobody has adopted whose FIRST car is in the cell
function CutSys.adoptCuts(lookup, seen)
    local reg = CutSys.cutRegistry()
    local want = {}
    for _, row in pairs(reg) do
        if type(row) == "table" and row.id ~= nil and not ServerTrain.cutAdopted[row.id]
           and seen[row.id] then
            want[#want + 1] = row
        end
    end
    local n = 0
    for _, row in ipairs(want) do
        if CutSys.adoptCut(seen[row.id], row, lookup) then n = n + 1 end
    end
    return n
end

--------------------------------------------------------------------------
-- THE CAR SWEEP (4d, audit D1): a car body in the loaded cell that NO record owns is removed. The
-- rule is singleplayer's RR_Cars.sweepOrphans, word for word: a car nobody lists whose `rrCarOf`
-- names a record that HAS been adopted (a train on this server, a cut this session) -- or names
-- nobody -- is litter; one whose owner has not been adopted yet is a chunk that has not streamed in,
-- which is not evidence of loss. A waiting cut's registry row owns its cars outright.
--
-- It is what clears what the 4a R1 run left: two car bodies virtualised on `main` north of
-- Muldraugh, still tagged to loco 9852, taken off her consist by `/rrcar del` with their chunk
-- unloaded ("LEFT where it lies for the car sweep"). Removal is through delete() (RR_AnimalLife),
-- the one removal a client hears about (G3). Parts (rr_car_truck / rr_car_coupler) are never made by
-- a server, but a world carried over from singleplayer carries the ones solo saved -- same rule.
--------------------------------------------------------------------------
function CutSys.sweepCars(carBodies)
    if #carBodies == 0 then return 0 end
    local owned = {}
    for _, e in ipairs(ServerTrain.active) do
        for _, u in ipairs(e.units or {}) do if u.id ~= nil then owned[u.id] = true end end
    end
    for _, c in ipairs(ServerTrain.cuts) do
        for _, u in ipairs(c.units) do if u.id ~= nil then owned[u.id] = true end end
    end
    for _, row in pairs(CutSys.cutRegistry()) do
        if type(row) == "table" then
            for _, id in ipairs(row.ids or {}) do owned[id] = true end
        end
    end
    local doomed, ids = {}, {}
    for _, a in ipairs(carBodies) do
        local id = a:getAnimalID()
        if not owned[id] then
            local of = nil
            pcall(function() of = a:getModData()[Consist.MD_OF] end)
            if of == nil or ServerTrain.byId[of] or ServerTrain.cutAdopted[of] then
                doomed[#doomed + 1] = a
                ids[#ids + 1] = string.format("%s(of %s)", tostring(id), tostring(of))
            end
        end
    end
    if #doomed == 0 then return 0 end
    if ServerTrain.CAR_SWEEP == false then
        print("[Railroader] car sweep (OFF): would remove " .. #doomed .. " car body(ies) no record owns: "
              .. table.concat(ids, ", "))
        return 0
    end
    for _, a in ipairs(doomed) do
        if RR.ServerHold and RR.ServerHold.dumpAnimal then pcall(RR.ServerHold.dumpAnimal, a) end   -- 5b
        removeAnimal(a)
    end
    ServerTrain.carSwept = ServerTrain.carSwept + #doomed
    print("[Railroader] car sweep: removed " .. #doomed .. " car body(ies) no record owns: "
          .. table.concat(ids, ", ") .. string.format(" (%d this session)", ServerTrain.carSwept))
    return #doomed
end

    -- (every helper above is a FIELD of CutSys, not a local: see the note at the head of the block)
end

--------------------------------------------------------------------------
-- rebindCars(e, seen): EVERY UNIT IS RE-BOUND, NOT ONLY THE HEAD (step 4a, audit E2 -- the
-- class of defects (D) and (T)). A car's chunk cycles on its own (a train is ~13 tiles longer
-- per car than she is, and the loaded window follows the players), and until 4a nothing but a
-- composition change ever looked a car up again: a car not loaded at adopt stayed unbound for
-- the session, and a car whose object the engine replaced was posed as a corpse.
--
-- `seen` is the one scan reacquire already makes, keyed by id, of OUR animals only (an animal
-- id is not unique across types). Three cases per car, whichever caused them:
--   * in the cell and not the object we hold -> bind it (a first bind, or the fresh object a
--     chunk cycle put there), shield it, block its movement;
--   * not in the cell while we hold a handle   -> drop the handle: its chunk left, and an
--     object out of the world is not ours to write to;
--   * neither                                  -> it waits, as the head waits in a parked
--     record -- an unloaded chunk is not evidence of loss.
-- Counted, because risk R1 (a tail car virtualised in ground the train has left) is measured
-- by exactly these numbers in /rrdump.
--------------------------------------------------------------------------
ServerTrain.carBinds, ServerTrain.carRebinds, ServerTrain.carDrops = 0, 0, 0

local function rebindCars(e, seen)
    local units = e and e.units
    -- A CUT (4d) is re-bound the same way, every unit of it: it has no locomotive to skip (headIndex
    -- is nil), and a cut of one car is still a car. A train skips HER -- adopt / rebind own her.
    if not units or e._unloaded then return end
    if not e.isCut and #units <= 1 then return end
    local h = Consist.headIndex(units)
    for i, u in ipairs(units) do
        if i ~= h and u.id ~= nil then
            local live = seen[u.id]
            if live and live ~= u.animal and u._remade and u.animal and ServerTrain.bodyInWorld(u.animal) then
                -- the OLD body of a car this server remade has streamed in: the remade one stays
                -- (it carries the record's state), the old one is deleted by dropDupCars
                live = u.animal
            end
            if live and live ~= u.animal then
                if u.animal then
                    ServerTrain.carRebinds = ServerTrain.carRebinds + 1
                    print(string.format("[Railroader] car %s of %s: the engine replaced its object"
                          .. " (chunk cycle) -- re-bound (#%d)", tostring(u.id), tostring(e.id),
                          ServerTrain.carRebinds))
                else
                    ServerTrain.carBinds = ServerTrain.carBinds + 1
                end
                u.animal = live
                carState(u)
                shieldAnimal(live, "car")
                pcall(function()
                    local beh = live:getBehavior()
                    if beh then beh:setBlockMovement(true) end
                end)
                if e.isCut then
                    -- a cut made while this body was elsewhere: it names its owner now, and the
                    -- first car carries the composition from here on (persistCut)
                    CutSys.tagCar(u, e.id)
                    if i == 1 then e.animal = live; CutSys.persistCut(e) end
                    e._posedRoute = nil                          -- re-pin on the next pass
                end
            elseif not live and u.animal then
                ServerTrain.carDrops = ServerTrain.carDrops + 1
                -- SAID OUT LOUD: R1 is measured by WHEN a car loses its body and how far it stood
                -- from her, not only by a count read after the run
                -- measured from the first car's / her POSE, not her animal: that may be gone
                -- already (a cut's first car left first -- the log printed 15203 tiles), and a
                -- nil animal threw here inside the pcall
                local px, py = 0, 0
                local hp = e.lastPose or e.pose
                if hp and hp.x then px, py = hp.x, hp.y
                elseif e.animal then pcall(function() px, py = e.animal:getX(), e.animal:getY() end) end
                local up = u.rigid or u.pose
                print(string.format("[Railroader] car %s of %s%s LEFT the loaded cell -- %.1f tiles"
                      .. " behind %s centre on the rails, %.1f from %s in a straight line (drop #%d)",
                      tostring(u.id), e.isCut and "cut " or "", tostring(e.id), tonumber(u.offset) or 0,
                      e.isCut and "its first car's" or "her", up and math.sqrt((up.x - px) ^ 2 + (up.y - py) ^ 2) or -1,
                      e.isCut and "it" or "her", ServerTrain.carDrops))
                u.animal = nil
                if e.isCut and i == 1 then e.animal = nil end
            end
        end
    end
end

-- carriesPeople(e): a man on her walkway (RR_ServerLocoWalk) or latched on one of her cars' decks rides her as
-- surely as a seated one, so reacquire must not park her under him on a scan that misses her animal (testbed
-- 2026-11-05: off the cab onto her walkway at 26.7 m/s, one missed scan parked her -- v 0, full brake -- with
-- him on her, and he was put on the ground; a seated driver has always been spared exactly this). A field, not
-- a main-chunk local (this file is near Kahlua's -debug local ceiling). Knob PARK_SPARES_RIDERS = false.
--------------------------------------------------------------------------
-- A CAR WITH NO BODY ON LOADED GROUND IS MADE AGAIN (player reports 2026-11-08, ERROR_CODE 509 and
-- Gabriel). A car's animal that dies becomes a corpse and leaves the world; until now the record kept
-- the car, its walls and its collider, with NOTHING to draw, enter or uncouple (split refuses a cut
-- whose first car has no body) -- for the life of the save. RR_DeadUnits now keeps a car alive and
-- removes our corpses; this is the way back for a car already lost.
--
-- The rule is cautious, because "not in the cell" is ALSO the ordinary state of a car far away: a car
-- is remade only when the square its pose stands on is loaded (its chunk is in the world, so its
-- animals were loaded with it) and it has stayed bodyless there for REMAKE_PASSES reacquire passes in
-- a row (~1 s each). It is made with the SAME animal id, its last livery and a copy of the modData it
-- last carried (snapshotted every pass while it was bound: the number, the doors, the hold and caboose
-- tiles, the caboose's battery), then the record's own state is written over it. If the OLD body turns
-- up after all (its chunk was elsewhere), the remade one stays and the old one is deleted
-- (dropDupCars) -- the remade one carries the record's state. A save whose car was lost BEFORE this
-- build has no snapshot: that car comes back with the kind's default livery and fresh modData; its hold
-- and caboose anchors are found again by their tags.
-- Fields, not locals (the 200-locals ceiling). Knob REMAKE_BODIES = false: the old behaviour.
--------------------------------------------------------------------------
ServerTrain.REMAKE_BODIES = true
ServerTrain.REMAKE_PASSES = 5
ServerTrain.carsRemade = 0
ServerTrain.dupCarsDropped = 0
ServerTrain._dupCars = {}

ServerTrain._breedNameOf = function(a) return a:getBreed():getName() end
ServerTrain._isExistOf = function(a) return a:isExistInTheWorld() end

function ServerTrain.bodyInWorld(a)
    if not a then return false end
    local ok, v = pcall(ServerTrain._isExistOf, a)
    return ok and v == true
end

-- snapshotBody(u): the car's livery and a copy of the scalar modData it carries, while it has a body
function ServerTrain.snapshotBody(u)
    local a = u and u.animal
    if not a then return end
    local okB, nm = pcall(ServerTrain._breedNameOf, a)
    if okB and type(nm) == "string" then u._breed = nm end
    local ok, md = pcall(a.getModData, a)
    if not (ok and md) then return end
    local snap = u._md or {}
    for k in pairs(snap) do snap[k] = nil end
    for k, v in pairs(md) do
        local t = type(v)
        if t == "number" or t == "string" or t == "boolean" then snap[k] = v end
    end
    u._md = snap
end

-- squareLoaded(x, y, z) -> the square exists and its chunk is in the world
function ServerTrain.squareLoaded(x, y, z)
    local sq = nil
    pcall(function() sq = getCell():getGridSquare(math.floor(x), math.floor(y), math.floor(z or 0)) end)
    if not sq then return false end
    local ch = nil
    pcall(function() ch = sq:getChunk() end)
    return ch ~= nil
end

function ServerTrain.remakeBodies(e)
    local units = e and e.units
    if not units or e._unloaded then return end
    local h = Consist.headIndex(units)
    for i, u in ipairs(units) do
        if i ~= h and u.id ~= nil then
            if u.animal then
                u._missN = nil
                ServerTrain.snapshotBody(u)
            elseif ServerTrain.REMAKE_BODIES ~= false then
                local p = u.wreck or u.rigid or u.pose
                if p and p.x and ServerTrain.squareLoaded(p.x, p.y, p.z) then
                    u._missN = (u._missN or 0) + 1
                    if u._missN >= (ServerTrain.REMAKE_PASSES or 5) then
                        u._missN = nil
                        ServerTrain.remakeCar(e, i, u, p)
                    end
                else
                    u._missN = nil
                end
            end
        end
    end
end

function ServerTrain.remakeCar(e, i, u, p)
    local k = Consist.KINDS[u.kind]
    local def = k and AnimalDefinitions and AnimalDefinitions.getDef(k.animal)
    if not def then
        print("[Railroader] car " .. tostring(u.id) .. ": no body and no animal type for kind "
              .. tostring(u.kind) .. " -- cannot make it again")
        return nil
    end
    local breed = nil
    if u._breed then pcall(function() breed = def:getBreedByName(u._breed) end) end
    if not breed then breed = Consist.breedFor(def, u.kind, nil) end
    local a = nil
    pcall(function()
        a = addAnimal(getCell(), math.floor(p.x), math.floor(p.y), math.floor(p.z or 0), k.animal, breed)
    end)
    if not a then
        print("[Railroader] car " .. tostring(u.id) .. ": addAnimal failed making its body again")
        return nil
    end
    pcall(function() a:addToWorld() end)
    shieldAnimal(a, "car")
    pcall(function()
        local beh = a:getBehavior()
        if beh then beh:setBlockMovement(true) end
    end)
    pcall(function() a:setAnimalID(u.id) end)
    local md = a:getModData()
    if u._md then for key, v in pairs(u._md) do md[key] = v end end
    md[Consist.MD_CAR] = true
    md[Consist.MD_OF] = e.id
    u.animal, u._remade = a, true
    u._stateDirty = true
    carState(u)
    if e.isCut and i == 1 then
        e.animal = a
        CutSys.persistCut(e)
    end
    e._posedRoute = nil
    ServerTrain.carsRemade = ServerTrain.carsRemade + 1
    print(string.format("[Railroader] car %s (unit %d of %s%s) had NO BODY on loaded ground for %d passes --"
          .. " its body was made again at %.1f,%.1f (%s, %s) (#%d this session)", tostring(u.id), i,
          e.isCut and "cut " or "locomotive ", tostring(e.id), ServerTrain.REMAKE_PASSES or 5, p.x, p.y,
          u._breed or "default livery", u._md and "its last modData" or "NO saved modData",
          ServerTrain.carsRemade))
    return a
end

-- dropDupCars(): two bodies were seen under one car id -- the one no record holds is deleted
function ServerTrain.dropDupCars()
    local list = ServerTrain._dupCars
    if #list == 0 then return end
    local held, owned = {}, {}
    for _, rec in ipairs(ServerTrain.records()) do
        for _, u in ipairs(rec.units or {}) do
            if u.animal then held[u.animal] = true; owned[u.id] = true end
        end
    end
    for _, a in ipairs(list) do
        if not held[a] and ServerTrain.bodyInWorld(a) then
            local id = nil
            pcall(function() id = a:getAnimalID() end)
            if owned[id] then
                -- NOT dumpAnimal: the hold is the CAR's (same id), and the car lives on
                if Life then Life.delete(a) else removeAnimal(a) end
                held[a] = true
                ServerTrain.dupCarsDropped = ServerTrain.dupCarsDropped + 1
                print("[Railroader] car " .. tostring(id) .. ": a second body under its id streamed in --"
                      .. " the one the record holds stays, this one is deleted (#" .. ServerTrain.dupCarsDropped .. ")")
            end
        end
    end
end

ServerTrain.PARK_SPARES_RIDERS = true
function ServerTrain.carriesPeople(e)
    if ServerTrain.PARK_SPARES_RIDERS == false or not e then return false end
    local W = RR.ServerLocoWalk
    if W and W.occupied and W.occupied(e) then return true end
    for _, d in pairs(ServerTrain.decks or {}) do
        if d.rec == e then return true end
    end
    return false
end

local function reacquire()
    local animals = getCell():getAnimals()
    if not animals then return end
    for k = #ServerTrain._dupCars, 1, -1 do ServerTrain._dupCars[k] = nil end
    local found = {}
    local seen = {}
    local carBodies = {}          -- every rr_car_* in the cell: what the car sweep (4d) judges
    local chosen, duplicates, superseded = nil, {}, {}
    for index = 0, animals:size() - 1 do
        local animal = animals:get(index)
        local md = animal:getModData()
        do
            local ty
            pcall(function() ty = animal:getAnimalType() end)
            if type(ty) == "string" and ty:sub(1, 3) == "rr_" then
                local aid = animal:getAnimalID()
                -- two bodies under one car id: the old one of a car this server REMADE (2026-11-09)
                if seen[aid] and seen[aid] ~= animal and ty:sub(1, 7) == "rr_car_" then
                    ServerTrain._dupCars[#ServerTrain._dupCars + 1] = animal
                    ServerTrain._dupCars[#ServerTrain._dupCars + 1] = seen[aid]
                end
                seen[aid] = animal
                -- EVERY rr_ animal in the cell is shielded and kept at full health, owned or not
                -- (ERROR_CODE 509, 2026-11-12): a car whose locomotive's chunk is away is bound to
                -- no record, its re-created object is not invincible (the flag is not saved), and an
                -- animal that is never fed drains until AnimalFalldownState makes a corpse of it in
                -- one update -- a corpse whose drawing blacks out every client.
                if ServerTrain.SHIELD_ALL and not (md and md.rrLoco) then
                    pcall(ServerTrain._shieldCar, animal)
                    if RR.DeadUnits then RR.DeadUnits.topUp(animal, aid) end
                end
            end
            if type(ty) == "string" and ty:sub(1, 7) == "rr_car_" then carBodies[#carBodies + 1] = animal end
        end
        -- Filtered HERE and not left to adopt(), because this loop picks `chosen`: a
        -- superseded locomotive standing alone in the loaded cell would otherwise be the
        -- one it picks, and the sweep below would then have nothing to compare her with.
        if supersededMd(md) then
            print(string.format("[Railroader] a SUPERSEDED locomotive is in the loaded"
                  .. " cell: animalId=%s generation %s, world is on %s -- removing her",
                  tostring(animal:getAnimalID()), tostring(tonumber(md.rrGen) or 0),
                  tostring(worldGen())))
            -- Collected and removed AFTER the walk, like the duplicates below: the
            -- engine hands out a COPY of the cell's list so removing inside it is safe
            -- today, and writing it the other way is one refactor from not being.
            superseded[#superseded + 1] = animal
        elseif md and md.rrLoco then
            found[animal:getAnimalID()] = animal
            -- v1.0.4: prefer the animal we are ALREADY simulating (so a legacy
            -- duplicate sweep can never remove the live loco, whichever order the
            -- cell returns them), then a non-derailed one; the rest are duplicates.
            local adopted = ServerTrain.byId[animal:getAnimalID()] ~= nil
            if not chosen or adopted
               or (chosen:getModData().rrDerailed and not md.rrDerailed) then
                if chosen then duplicates[#duplicates + 1] = chosen end
                chosen = animal
            else
                duplicates[#duplicates + 1] = animal
            end
        end
    end
    -- v1.0.5 (chunk unload edge case): a record whose animal is no longer in a
    -- loaded chunk must PARK in memory (zero velocity, skip physics) -- a
    -- disconnected train must never keep an invisible phantom speed that would
    -- resume rolling into unloaded chunks when the chunk streams back.
    for _, e in ipairs(ServerTrain.active) do
        if found[e.id] then
            e._unloaded = false
            -- v1.0.5: the wall chain was dropped while the loco was parked
            -- (chunk unloaded); re-create it now that the animal is back in the
            -- loaded cell. No-op when the chain already exists.
            if e.animal and Collision and Collision.onSpawn then
                pcall(function() Collision.onSpawn(e) end)
            end
        elseif not e._unloaded and not e.driver
               and not tableNonEmpty(e.passengers) and not ServerTrain.carriesPeople(e) then
            e._unloaded = true
            -- A DEBUG CRUISE ENDS HERE, and it ends where it can be seen to (2026-08-22).
            -- She parks the moment her animal leaves every loaded chunk -- which is what
            -- happens when an admin sends her off and stays behind -- so the flag would
            -- otherwise sit on the record and start her rolling again the day somebody
            -- walks past. A runaway that resumes by itself a session later is not a
            -- diagnostic, it is a trap.
            if e._cruise then
                e._cruise, e._cruiseNotch = nil, nil
                print("[Railroader] debug cruise ended: loco " .. tostring(e.id)
                      .. " left every loaded chunk and is parked in memory")
            end
            e.drive.v = 0
            e.throttle = 0
            e.brakeInput = 1
            -- Parked in memory: no visible body in this chunk, so no wall chain
            -- either -- a stale chain would sit as invisible blockers at the
            -- last pose. Rebuilt on re-bind / un-park.
            if Collision and Collision.removeWall then
                pcall(function() Collision.removeWall(e) end)
            end
            pcall(function() if e.animal then save(e) end end)
            print("[Railroader] loco chunk unloaded -- parked in memory: " .. tostring(e.id))
        end
    end
    local function seenById(id) return seen[id] end
    -- DECISION 7: a retired locomotive's cars are players' property and are LEFT STANDING as cuts,
    -- found in the save she carries -- before she goes, because her save goes with her.
    for _, animal in ipairs(superseded) do
        local okR, nR = pcall(CutSys.retiredCars, animal, animal:getModData(), seenById)
        if okR and (nR or 0) > 0 then
            print(string.format("[Railroader] retired locomotive %s: her cars are left standing as %d cut(s)",
                  tostring(animal:getAnimalID()), nR))
        elseif not okR then
            print("[Railroader] retired locomotive " .. tostring(animal:getAnimalID())
                  .. ": leaving her cars as cuts FAILED -- " .. tostring(nR))
        end
        removeAnimal(animal)
    end
    if chosen then adopt(chosen) end
    for _, e in ipairs(ServerTrain.active) do rebindCars(e, seen) end
    -- 4d: the waiting cuts whose first car has streamed in, then every cut's cars, then the sweep --
    -- last, so nothing adopted this pass is judged before its owner has taken it
    CutSys.adoptCuts(seenById, seen)
    for _, c in ipairs(ServerTrain.cuts) do rebindCars(c, seen) end
    ServerTrain.dropDupCars()
    for _, e in ipairs(ServerTrain.active) do ServerTrain.remakeBodies(e) end
    for _, c in ipairs(ServerTrain.cuts) do ServerTrain.remakeBodies(c) end
    CutSys.sweepCars(carBodies)
    for _, animal in ipairs(duplicates) do
        if ServerTrain.byId[animal:getAnimalID()] then
            print("[Railroader] keeping adopted locomotive: " .. tostring(animal:getAnimalID()))
        else
            print("[Railroader] removing duplicate locomotive: " .. tostring(animal:getAnimalID()))
            removeAnimal(animal)
        end
    end
end

-- M2: the old `size(e)` -- "the animal's render size", head only -- is gone rather
-- than left standing: its one caller was pinSeats, which now asks the seat's own
-- UNIT how big it is (unitSize). A size accessor that silently means "the
-- locomotive's" is exactly the kind of thing a car's author would reach for and be
-- wrong about. Deleted, not kept for later, like WET_FAC and DRAW_BOARDS.

--------------------------------------------------------------------------
-- Cab shelter (Task 1.P, MP side). Vanilla's wetness/thermo checks
-- (BodyDamage.UpdateWetness / Clothing.getWetDryState) run on the SERVER's
-- copy of the character, so the client-only "Shelter" bed marker
-- (RR_CabClimate) leaves a seated player rained on in MP. Same world-less
-- IsoObject trick here: named "Shelter", never added to a square, so no
-- save pollution. setBed + setIsResting are bare field writes -- asserted
-- every sim tick from pinSeats, cleared on release.
--------------------------------------------------------------------------
local SHELTER_SPRITE = "industry_railroad_05_52"
local SHELTER_NAME   = "Shelter"   -- exact string: Clothing compares equalsIgnoreCase
local shelterMarker, shelterTried

local function shelterMarkerObj()
    if shelterMarker or shelterTried then return shelterMarker end
    shelterTried = true
    local players = getOnlinePlayers()
    local sq
    pcall(function()
        if players and players:size() > 0 then sq = players:get(0):getSquare() end
    end)
    local o
    pcall(function()
        o = IsoObject.new(sq, SHELTER_SPRITE)
        o:setName(SHELTER_NAME)
    end)
    local sprite
    if o then pcall(function() sprite = o:getSprite() end) end
    if not (o and sprite) then
        print("[Railroader] cab shelter marker unavailable -- MP rain shelter is OFF this boot.")
        return nil
    end
    shelterMarker = o
    return shelterMarker
end

-- shelterSeat(pl): arm the cab's roof on the server-authoritative character.
-- Fail-open: a marker build failure costs the rain shelter, never the seat.
local function shelterSeat(pl)
    local o = shelterMarkerObj()
    if not (pl and o) then return false end
    pcall(function() pl:setIsResting(true) end)
    pcall(function() pl:setBed(o) end)
    return true
end

-- unshelter(pl): back out in the weather the moment the player leaves the
-- cab (or is dropped from a seat).
local function unshelter(pl)
    if not pl then return end
    pcall(function() pl:setIsResting(false) end)
    pcall(function() pl:setBed(nil) end)
end

--------------------------------------------------------------------------
-- Server-side seat pin (doc §9.1). The server is authoritative for seated
-- players: driver (seat 0) and passengers are moved onto the EXACT seat world
-- point the client computes (shared RR.Body.seatWorld), every sim tick, so ALL
-- clients see seated bodies on the train and the driver's camera rides the body.
-- Each seated player is also frozen (setBlockMovement) and muted (setCanShout
-- false -- Q is the horn) exactly like a vanilla vehicle seat.
-- NOTE on the two-pin split (v1.0.2): the server write above is what OTHER
-- clients see, while the seated player's OWN client additionally re-pins
-- locally per render frame (RR_MPClient -> Ride.pinRider) so the camera tracks
-- the interpolated body smoothly. The two writes do not fight: the server's is
-- authoritative for the shared view, the local one only corrects the local
-- frame between server syncs.
--------------------------------------------------------------------------
-- M2: a seat belongs to a UNIT, not to the train. RR_Consist numbers seats
-- consecutively from the head, so today -- one locomotive declaring HEAD_SEATS --
-- every seat resolves to the head and this is the behaviour it replaces exactly.
-- Written as a lookup anyway, because the alternative is a second copy of "which
-- unit is this seat on" being written the day a car gets seats.
local function pinSeats(e)
    local players = getOnlinePlayers()
    if not players then return end
    -- Build the seat map first: driver is always seat 0, passengers carry
    -- their assigned seat index (1..MAX_PASSENGERS). The rule itself lives in
    -- the pure Consist.seatMap since 2026-08-19, because the connected CLIENT
    -- now pins the seated bodies it does not own (beta defect (O)) and the two
    -- sides have to agree about who is in which seat, not merely about where a
    -- seat is.
    local seated = Consist.seatMap(e.driver, e.passengers)
    -- Who this train held up on its cab floor last tick (onlineId -> true). Written back
    -- only as it changes; no per-tick table (v1.0.1).
    local held = e._seatHeld
    if not held then held = {}; e._seatHeld = held end
    for i = 0, players:size() - 1 do
        local pl = players:get(i)
        local oid = pl:getOnlineID()
        local seat = seated[oid]
        local su, localSeat = Consist.seatUnit(unitList(e), seat)
        if not (seat ~= nil and su) and held[oid] then
            -- He has just left the seat: down onto the ground, not a fall from the cab floor.
            -- On the server that fall would be AUTHORITATIVE damage (RR_SeatHold's header).
            held[oid] = nil
            if RR.SeatHold then RR.SeatHold.ground(pl) end
        end
        if seat ~= nil and su then
            local p = su.pose or unitPose(e, su)
            local sx, sy, sz = RR.Body.seatWorld(p, unitSize(su), localSeat)
            pl:setX(sx); pl:setY(sy); pl:setZ(sz)
            -- sz is the CAB FLOOR: hold him there against this copy's own updateFalling.
            if RR.SeatHold then RR.SeatHold.hold(pl, sz) end
            held[oid] = true
            -- setNextX/Y so the engine's own movement resolution also targets
            -- the seat (belt-and-braces: setX alone can be reverted by the
            -- character-movement phase).
            pcall(function() pl:setNextX(sx); pl:setNextY(sy) end)
            -- Facing: driver looks along motion (reverser sign), passengers
            -- look along the route heading. e._faceSign caches the driver's
            -- last direction so neutral keeps it (see RR_Lights.faceSign).
            local s = 1
            if seat == 0 and Drive.faceSign then
                s = Drive.faceSign(e.reverser, e._faceSign)
                e._faceSign = s
            end
            pcall(function() pl:setForwardDirection(p.dirX * s, p.dirY * s) end)
            pcall(function() pl:setBlockMovement(true) end)
            pcall(function() pl:setCanShout(false) end)
            -- Cab roof (Task 1.P): the server-authoritative character must carry
            -- the same Shelter marker + resting flag the client asserts locally,
            -- or BodyDamage.UpdateWetness rains on a seated player (wetness is
            -- server-side). Re-asserted every tick, like the client's pinRider.
            shelterSeat(pl)
        end
    end
end

--------------------------------------------------------------------------
-- Alpha gate (doc §7.2.2): pin the loco's render alpha to 1 ONLY while a player
-- is aboard or within ALPHA_RANGE. Otherwise leave the engine's culling alone --
-- a per-tick global pin would force-render the train for every client on the map.
--------------------------------------------------------------------------
-- M2: the pin walks the consist. The RANGE test still measures to the HEAD -- one
-- decision for the whole train, so a long consist cannot half-appear -- but every
-- unit's own alpha is written, because each unit is its own IsoAnimal and the
-- engine culls them one at a time.
local function pinAll(e)
    for _, u in ipairs(unitList(e)) do
        if u.animal then
            local a = u.animal
            pcall(function() a:setAlphaAndTarget(1) end)
        end
    end
end

local function pinAlpha(e)
    if e.driver or tableNonEmpty(e.passengers) then
        pinAll(e)
        return
    end
    local players = getOnlinePlayers()
    if not players then return end
    for i = 0, players:size() - 1 do
        local p = players:get(i)
        local dx, dy = p:getX() - e.animal:getX(), p:getY() - e.animal:getY()
        if dx * dx + dy * dy <= ALPHA_RANGE * ALPHA_RANGE then
            pinAll(e)
            return
        end
    end
end

--------------------------------------------------------------------------
-- Fast-forward interlock (doc §5.2): a train being worked -- or rolling -- pins
-- the server game speed to 1, exactly like a vanilla car driver. Same rule as
-- RR_Ride.holdRealtime, but enforced on the server so a REMOTE driver's train
-- cannot be fast-forwarded by the host.
-- Why: the network sim runs on real time. If the host hits x40, the client's
-- wall-clock interpolation axis (snapshot tick + serverWallMs) would stretch
-- while the fixed-step accumulator keeps stepping 60Hz sim per real second --
-- the train would visually crawl while the sim burns game days. One loco
-- rolling therefore locks everyone's clock, the same trade a vanilla car
-- driver already imposes.
--------------------------------------------------------------------------
local function enforceRealtime()
    for _, e in ipairs(ServerTrain.active) do
        local moving = math.abs(e.drive.v or 0) > STOPPED_SPEED
        if moving or e.driver then
            if moving then
                -- Rolling wins unconditionally: even a standing-by driver
                -- cannot be fast-forwarded while the loco is moving.
                pcall(function()
                    if getGameSpeed and getGameSpeed() > 1 then setGameSpeed(1); getGameTime():setMultiplier(1) end
                end)
                return
            end
            -- Stationary but worked: hold 1x only while the prime mover is
            -- being cranked / warming up / throttled -- an idling parked loco
            -- with a sleeping crew may still be fast-forwarded.
            local eng = e.engine
            local cranking = eng and not eng.running
                and (eng.phase == "priming" or eng.phase == "cranking"
                     or (eng.crankTime or 0) > 0 or (eng.primeTime or 0) > 0)
            if eng and eng.phase == "warmup" then cranking = true end
            if Drive.needsRealtime(e.drive, { throttle = e.throttle, brakeInput = e.brakeInput, cranking = cranking }) then
                pcall(function()
                    if getGameSpeed and getGameSpeed() > 1 then setGameSpeed(1); getGameTime():setMultiplier(1) end
                end)
                return
            end
        end
    end
end

-- FORWARD DECLARATION, and it is load-bearing. reject() is defined ~500 lines below,
-- with the rest of the command handling, and updateStart() below has to call it -- and
-- a Lua local used ABOVE its own declaration does not resolve to that local at all: it
-- compiles to a read of a nil GLOBAL, so the call would throw the first time a start was
-- ever refused, in the one branch nobody exercises on purpose. Declared here and
-- ASSIGNED there (`reject = function...`, not a second `local function`, which would
-- shadow this one and leave it nil for ever).
local reject

--------------------------------------------------------------------------
-- THE START SEQUENCE, ON THE SERVER (2026-08-19; found on the testbed the same
-- day). Until this block existed, COLD STARTING DID NOT EXIST IN MULTIPLAYER --
-- neither side turned the starter.
--
--   * The client returns early: RR_Ride.onTick stops at `if RR.MPClient then ...
--     return end`, and updateEngineControls -- the whole PRIME -> CRANK -> CATCH
--     machine, and the only place that printed `start attempt #N` -- lives behind
--     that return. All the client did was latch, send `start = true`, and wait.
--   * The server answered with Engine.forceStart behind four gates: no prime, no
--     crank, no roll, no charge spent, and neither cold, stale diesel, condition nor
--     the profession making any difference at all.
--
-- So the whole 2026-08-10 instrument stack -- startFactors, attemptDrain,
-- startBudget, RR.Ride.startReport -- described, in multiplayer, a thing that did
-- not happen. The owner's report was the shape you would expect: a row of
-- `[Railroader] starter engaged.` lines and silence. That line is printed by
-- Ride.startEngine BEFORE anything is resolved and means only "the tap was
-- accepted"; there was nothing behind it to answer.
--
-- WHAT IS DUPLICATED HERE AND WHAT IS NOT. The LADDER is not: Engine.startAdvance
-- is the one definition of prime-then-crank-then-roll, and RR_Ride calls the same
-- function on the same tick boundary. The REFUSALS are not: Engine.startRefusal is
-- the one list, in one order, and this file's four hand-written gates are gone. What
-- is duplicated is the ADAPTER, which is what an adapter is for -- the client's
-- plays sounds and puts a halo over a survivor, this one writes the server log,
-- ships the driver his arithmetic, and answers a refusal with `rejected`.
--------------------------------------------------------------------------
local SHUTDOWN_HOLD = 1.4       -- s the stop latch is held before the diesel dies (SP parity)

--------------------------------------------------------------------------
-- startEnv(e, player): the inputs a catch is resolved against, built ONCE per
-- attempt and kept on the record for the whole ~3.1 s of it.
--
-- Once rather than per tick, for two reasons, and the second is the one that
-- matters: an attempt lasts three seconds, over which neither the weather nor a
-- generator on the ground can meaningfully change -- and the diagnostic has to
-- describe the very inputs the roll was resolved against, which is what RR_Ride's
-- own comment says where it builds one env for the resolve.
--
--   licensed / pro -- asked of the SERVER's copy of the character (RR_Permit),
--                     which is the point of having a server at all. `pro` is the
--                     PROFESSION and is a separate field from `licensed` on
--                     purpose: a book must never quietly buy the professional's
--                     edge at the starter (START_BASE_PRO, PRO_DRAIN_FAC).
--   tempC          -- the live ClimateManager. It runs on a dedicated server:
--                     GameServer.main builds one and calls setInstance, and the
--                     server loop calls update() -- read out of the LIVE jar with
--                     tools/mp_spike/readclass.py, not only out of the decompile.
--                     A failed read leaves tempC nil, which Engine.coldFactor
--                     treats as "no penalty" -- singleplayer's own fallback.
--   externalPower  -- a running generator powering her square, or live grid power
--                     inside a building: the jump-start, which is the only way back
--                     from a flat bank since the spawn roll lost its battery floor.
--------------------------------------------------------------------------
local function startEnv(e, player)
    local env = { licensed = true, pro = false, externalPower = false }
    if player then
        pcall(function()
            env.licensed = RR.Permit.mayOperate(player, e.model) and true or false
            env.pro      = RR.Permit.isPro(player) and true or false
        end)
    end
    pcall(function()
        local cm = getClimateManager()
        if cm then env.tempC = cm:getTemperature() end
    end)
    pcall(function()
        local sq = e.animal and e.animal:getSquare()
        if not sq then return end
        local ch = sq.getChunk and sq:getChunk()
        if ch and ch.isGeneratorPoweringSquare
           and ch:isGeneratorPoweringSquare(sq:getX(), sq:getY(), sq:getZ()) then
            env.externalPower = true
        elseif sq:haveElectricity() then
            env.externalPower = true
        elseif sq.hasGridPower and sq:hasGridPower() and sq:getRoom() ~= nil then
            env.externalPower = true
        end
    end)
    return env
end

--------------------------------------------------------------------------
-- startCtx(e, env): what Engine.startRefusal needs to know that is not the engine.
-- `cooldown` is always 0 here and that is a RECORDED GAP rather than an oversight:
-- the low-condition stalls that set it are a singleplayer mechanic the server never
-- grew (RR_Ride says so at the throttle-up roll, which stands itself down on a
-- connected client for exactly that reason). Whoever gives the server the stall
-- gives it this field in the same commit.
--------------------------------------------------------------------------
local function startCtx(e, env)
    return {
        reverser = e.reverser or 0,
        cooldown = 0,
        licensed = (env and env.licensed) ~= false,
        env      = env,
    }
end

--------------------------------------------------------------------------
-- updateStart(e, dt): one tick of the starter, once the latch is set.
--
-- ONE TAP IS ONE ATTEMPT whatever the outcome -- singleplayer's rule, and it is
-- what keeps the cost of a start countable instead of a held key quietly burning
-- the bank. The client re-sends `start = true` while its own latch is up; that is
-- idempotent here (the latch is already set), which is what makes a lost packet
-- survivable.
--------------------------------------------------------------------------
local function updateStart(e, dt)
    local eng = e.engine
    if not eng then return end

    -- NOBODY IS HOLDING EITHER SWITCH -- and until (AW) this test only covered one of
    -- them (owner, 2026-08-29: *"in multiplayer, leaving the locomotive with E shuts her
    -- down"*).
    --
    -- It used to live thirty lines below, inside the START branch, so a pending SHUTDOWN
    -- outlived the man who latched it: the stop block returns before the check, and the
    -- check was written for the starter alone. The client clears its own two latches in
    -- Ride.dismount and sends nothing but `release`, so the server kept a `_stopping` it
    -- would never be told to let go of, counted out the remaining 1.4 s over an empty cab
    -- and killed the diesel -- one and a bit seconds AFTER the driver was on the ground,
    -- which is why it reads as *E shut her down*. The commonest way in is the shutdown's
    -- own key: S is how the throttle is closed, and at notch 0 and at rest one more tap
    -- of it latches the shutdown rather than a ninth notch-down.
    --
    -- Leaving the cab therefore CANCELS a shutdown in progress and never completes one.
    -- A driver who means it stands still for 1.4 s, which is what the latch is for.
    --
    -- `e.derailed` WAS A THIRD TERM HERE AND IS NOT ANY MORE (owner, 2026-09-04). It was
    -- right while a wreck was a locomotive nobody could start: it said "she came off the
    -- rails, so nobody is holding the switch". Task 2.M's pull is worked from her cab with
    -- the diesel running, so a man sitting in a wreck cranking her is now the ordinary
    -- case, and a permanent term here refused it for ever.
    --
    -- WHAT IT PROTECTED IS KEPT, and moved to where it belongs: the DERAIL ITSELF drops
    -- both latches, once, at the event -- which is what "the crash made him let go" means.
    -- A standing state was doing the work of an edge, which is why it also refused every
    -- press that came afterwards.
    --
    -- ...AND THE SHUTDOWN CAME OFF THAT LIST ON 2026-09-19 (owner, in game: *"step out
    -- while the stop sound is already playing -- the clip plays out, the diesel goes on
    -- running and she is not shut down"*). The paragraph above was written while the
    -- latch was SILENT. Since (AZ) the spin-down plays from the press and the quadrant
    -- reads STOPPING, so a shutdown that has begun is a COMMAND the driver knows he gave,
    -- not a hand on a switch: leaving the cab does not cause one (E alone still never
    -- stops her -- nothing here latches anything) and does not retract one. An EMPTY CAB
    -- therefore lets go of the STARTER only, and the stop block below counts the rest of
    -- the hold out. A client on an older build still retracts the level ahead of its
    -- `release`, the control handler still honours that, and so it still gets (AW)'s
    -- cancel -- the two builds each behave as their own cab promised.
    -- An UNLOADED chunk still drops both: nothing about her is being simulated.
    -- Knob (live): ServerTrain.LEAVE_FINISHES_SHUTDOWN = false restores (AW).
    if not e.driver or e._unloaded then
        dropStart(e)
        if e._unloaded or ServerTrain.LEAVE_FINISHES_SHUTDOWN == false then
            if e._stopping then
                print(string.format("[Railroader] loco %s: shutdown latch dropped -- nobody"
                      .. " is holding it (%s).", tostring(e.id),
                      e._unloaded and "chunk unloaded" or "cab empty"))
            end
            dropStop(e)
            return
        end
        if not e._stopping then return end
    end

    -- Shutdown first, so a stop latch beats a start latch -- the same precedence the
    -- client's sendControl already applies ("stop WINS over start when both are held").
    if e._stopping then
        if not eng.running then
            e._stopping, e._stopHold = nil, nil
        else
            e._stopHold = (e._stopHold or 0) + dt
            if e._stopHold >= SHUTDOWN_HOLD then
                Engine.stop(eng)
                e._stopping, e._stopHold = nil, nil
                print(string.format("[Railroader] loco %s: engine SHUT DOWN.", tostring(e.id)))
            end
        end
        return
    end

    if not e._starting then return end
    if eng.running then dropStart(e); return end

    -- The driver walking away, being thrown out, or her chunk streaming out from under
    -- the whole thing ends the attempt: nobody is holding the starter.
    --
    -- WRECKING HER USED TO BE ON THAT LIST AND IS NOT ANY MORE (owner, 2026-09-04). It was
    -- the SECOND standing `e.derailed` in this function -- the guard above had one too --
    -- and either of them alone was enough to make a wreck unstartable, which is a hard
    -- blocker on Task 2.M: the pull is worked from her cab with the diesel running. The
    -- crash still makes him let go, at the moment it happens: `ServerTrain.wreck` drops
    -- both latches. **An edge, once, instead of a state, for ever.**
    if not e.driver or e._unloaded then dropStart(e); return end

    local env = e._startEnv or startEnv(e, e._startPlayer)
    e._startEnv = env

    -- REFUSALS ARE SAID OUT LOUD NOW. This was the only branch in the file with no
    -- reject(): a start the server threw away and a catch that missed looked
    -- identical from the cab, i.e. both looked like the mod hanging. The client
    -- refuses first and normally never sends -- so a reject arriving from here means
    -- the two sides genuinely disagreed, which is exactly the case worth hearing.
    local why = Engine.startRefusal(eng, startCtx(e, env))
    if why then
        local pl = e._startPlayer
        dropStart(e)
        if pl then reject(pl, why, e.id, "start") end
        print(string.format("[Railroader] loco %s: start refused -- %s",
            tostring(e.id), tostring(why)))
        return
    end

    local step = Engine.startAdvance(eng, dt, env)
    if step ~= "ready" then return end

    -- Resolve. `f` is the model's own breakdown of the very chance the roll is
    -- measured against, so a printed line cannot describe odds the roll did not use.
    local f    = Engine.startFactors(eng, env)
    local roll = 0.5
    pcall(function() roll = ZombRandFloat(0.0, 1.0) end)
    local res  = Engine.tryStart(eng, env, roll)
    e._startTries = (e._startTries or 0) + 1

    -- WHO READS THE ARITHMETIC -- the decision, written down where it is taken. The
    -- roll happens here and the man who pressed the starter is at the other end of a
    -- wire, so printing it on the server ALONE would hand the owner a log the PLAYER
    -- cannot produce, and telling bad luck from a zero is the entire reason the
    -- 2026-08-10 instruments exist. So it goes BOTH ways: into the server log, named
    -- by locomotive and driver, and to the driver as NUMBERS -- which his client
    -- prints through the same Engine.attemptLine and keeps for RR.Ride.startReport().
    -- Numbers rather than the finished string so the client can re-read them later;
    -- to him alone, because it is his attempt and a console line, not an event.
    local line = Engine.attemptLine(e._startTries, f, roll, res)
    print(string.format("[Railroader] loco %s driver %s: %s",
        tostring(e.id), tostring(e.driver), line))
    if e._startPlayer then
        sendServerCommand(e._startPlayer, "RailroaderMP", "startlog",
            { id = e.id, n = e._startTries, roll = roll, res = res, f = f })
    end

    dropStart(e)
    if res == "started" then
        print(string.format("[Railroader] loco %s: engine STARTED on attempt %d.",
            tostring(e.id), e._startTries))
        e._startTries = 0
    end
end

--------------------------------------------------------------------------
-- forgetCmdSeq(e, onlineId): a man sitting down at the controls starts a fresh
-- conversation, so the staleness mark this server keeps for him is dropped.
--
-- Sitting down is the ONE moment at which the two ends are known to disagree
-- about the count and the disagreement costs everything: his client may have
-- rebuilt its record (a relog, a reconnect, a chunk cycle) and be counting from
-- one, while this record still holds a mark left by whoever drove her last. The
-- ack he adopts from the wire covers the same ground from the other side; this
-- covers a client that never hears it, and it is one table write per boarding.
--------------------------------------------------------------------------
local function forgetCmdSeq(e, onlineId)
    if e and e._cmdSeq and onlineId ~= nil then e._cmdSeq[onlineId] = nil end
end

--------------------------------------------------------------------------
-- SEAT HELPERS. These four lived 600 lines further down, beside the command
-- handler that is their other caller -- and the seat-restore block below called
-- `seatTaken` from up here, where the local did not exist yet: a passenger coming
-- back to a held seat called a NIL GLOBAL and took the sim tick down with it. It
-- never fired only because the claim it needed could never match (see below).
-- Defined ahead of both callers now.
--------------------------------------------------------------------------
local function removePassenger(e, onlineId)
    if e.passengers then e.passengers[onlineId] = nil end
end

local function passengerSeat(e)
    e.passengers = e.passengers or {}
    for seat = 1, MAX_PASSENGERS do
        local occupied = false
        for _, assignedSeat in pairs(e.passengers) do
            if assignedSeat == seat then occupied = true; break end
        end
        if not occupied then return seat end
    end
end

local function seatTaken(e, seat)
    if not e.passengers then return false end
    for _, assigned in pairs(e.passengers) do
        if assigned == seat then return true end
    end
    return false
end


--------------------------------------------------------------------------
-- SEAT CLAIMS -- who is owed the seat he was sitting in when the wire went dead.
--
-- WHAT HAPPENS WHEN A PLAYER QUITS, from the engine outwards (read 2026-08-22):
-- GameServer.disconnect saves the character from the SERVER's own copy of him --
-- ServerPlayerDB's row is `player.getX()/getY()/getZ()` taken at that instant, and
-- `pinSeats` has been writing exactly that all along, so he is saved ON THE SEAT --
-- and then disconnectPlayer removes him from the world and sends PlayerTimeout to
-- everyone else, whose clients remove him too. For the other players he simply
-- vanishes, in the same frame; for the train he is one tick of bookkeeping.
--
-- WHY THE v1.0.5 STASH COULD NOT WORK, in three parts, every one of them measurable:
--   (1) it was keyed by getOnlineID(), and that number is a CONNECTION SLOT, not a
--       person -- GameServer.receiveClientConnect hands out `slot * 4` for the first
--       free slot. The same player comes back under a different id whenever the slots
--       have shuffled, and ANOTHER player can inherit the number and with it somebody
--       else's cab. Keyed by USERNAME now, which is what the character save itself is
--       keyed by (ServerPlayerDB: username + world + playerIndex).
--   (2) it lived in memory only, so a restart forgot it. Persisted now.
--   (3) it required the returning player to be within FAR_RANGE (100 tiles) of her --
--       and losing the driver applies the emergency brake: BRAKE_MAX 180000 N on
--       114 t is 1.58 m/s2, so from track speed she runs ~280 tiles further before
--       she stands. At any real speed the grace could not fire: he woke on the rails
--       and she stood a quarter of a mile up the line, which is the report. So the
--       claim now BRINGS HIM TO HER instead of waiting for him to walk.
--
-- WHAT KILLS A CLAIM: the wreck (derailment is terminal, and boarding one is a
-- deliberate act rather than a restoration), somebody else taking that seat, the
-- player boarding or leaving anything by hand, his own death, and her being driven
-- CLAIM_RANGE from where she came to rest -- an offline player is not freight, and
-- waking 3000 tiles away because a mate went for a drive is not a seat kept for you.
--
-- WHAT DOES NOT KILL IT: time. Owner's decision (2026-08-22) -- the claim holds for
-- as long as she stands where she stopped.
--------------------------------------------------------------------------

-- The username a seat is held by, recorded when the seat is GIVEN. It has to be
-- recorded then: by the time the disconnect is noticed the player object is already
-- out of the world (GameServer.disconnectPlayer) and the online id cannot be
-- resolved to a person any more.
local function rememberName(e, onlineId, player)
    if not (e and onlineId and player) then return end
    e._seatNames = e._seatNames or {}
    local name
    pcall(function() name = player:getUsername() end)
    if name and name ~= "" then e._seatNames[onlineId] = name end
end

-- Drop this player's claim on this train: he has just taken a seat, or left one, by
-- hand, and an explicit act always beats a standing claim.
local function dropClaim(e, player)
    if not (e and player) then return end
    local name
    pcall(function() name = player:getUsername() end)
    if name and e._claims then e._claims[name] = nil end
    local id = player:getOnlineID()
    if id and e._seatNames then e._seatNames[id] = nil end
end

-- ...and drop whatever claim stands on a seat somebody else has just sat in.
local function dropClaimOnSeat(e, seat)
    if not (e and e._claims) then return end
    for name, c in pairs(e._claims) do
        if (c.seat or 0) == seat then e._claims[name] = nil end
    end
end

local function claimSeat(e, onlineId, seat)
    if not ServerTrain.SEAT_RETURN then return end
    local name = e._seatNames and e._seatNames[onlineId]
    if not name then
        -- Loud rather than silent: with no name there is no claim, and the player
        -- comes back on the rails behind her exactly as he did before this existed.
        print(string.format("[Railroader] loco %s: rider %s went offline with no"
            .. " recorded username -- seat released, not claimed.",
            tostring(e.id), tostring(onlineId)))
        return
    end
    e._claims = e._claims or {}
    e._claims[name] = { seat = seat or 0 }
    e._seatNames[onlineId] = nil
    dbg("seat %d CLAIMED for %s on loco %s", seat or 0, name, tostring(e.id))
    -- Written through at once: a claim is worth nothing if the next thing to happen
    -- is the crash that took his connection down taking the server with it.
    if e.animal and not e._unloaded then pcall(save, e) end
end

-- Where a seat IS, in world coordinates, WITHOUT needing her to be loaded: the pose
-- is route + distance + the unit's offset, and unitSize falls back to the shipped 0.7
-- when there is no animal to ask. Deliberate -- a locomotive standing where nobody is
-- has no chunk, and the man whose seat she is holding still has to be sent somewhere.
local function seatPoint(e, seat)
    local su, localSeat = Consist.seatUnit(unitList(e), seat)
    if not su then return nil end
    local p = unitPose(e, su)
    if not p then return nil end
    return Body.seatWorld(p, unitSize(su), localSeat)
end

-- Online players by username, built at most once per tick and only when some train
-- is actually holding a claim. One reused table: no per-tick allocation (v1.0.1).
local nameCacheTick, nameCache = -1, {}
local function onlineByName(players)
    if nameCacheTick == ServerTrain.ticks then return nameCache end
    nameCacheTick = ServerTrain.ticks
    for k in pairs(nameCache) do nameCache[k] = nil end
    if players then
        for i = 0, players:size() - 1 do
            local pl = players:get(i)
            local name
            pcall(function() name = pl:getUsername() end)
            if name then nameCache[name] = pl end
        end
    end
    return nameCache
end

-- THE RETURN TRIP. A client owns its own body: PlayerPacket.processServer RELAYS the
-- owner's packet rather than broadcasting the server's copy, so a position written
-- here alone is overwritten by his next update. The move is therefore ASKED FOR, and
-- his client makes it the way vanilla's own TeleportPacket.processClient does.
--
-- We write our copy as well, and that half is not belt-and-braces: nothing about a
-- train is sent past FAR_RANGE, so until the server believes he is near her his
-- client is never told she exists and can never auto-mount. Writing it here starts
-- the stream on this tick instead of a round trip later.
local function offerReturn(e, pl, c, name, sx, sy, sz)
    local now = 0
    pcall(function() now = getTimestampMs() end)
    if c.lastMs and (now - c.lastMs) < (ServerTrain.RETURN_COOL or 2000) then return end
    c.tries = (c.tries or 0) + 1
    if c.tries > (ServerTrain.RETURN_TRIES or 3) then return end
    c.lastMs, c.tripAt = now, now
    -- The trip lands at FLOOR level, never at the seat's: the seat is on the cab floor and
    -- is not his until the auto-mount RETURN_SETTLE later, so a body put there now would
    -- fall most of a level and take damage on the way back into his own cab.
    if RR.SeatHold then sz = RR.SeatHold.floorZ(sz) end
    sendServerCommand(pl, "RailroaderMP", "seatreturn",
        { id = e.id, x = sx, y = sy, z = sz or 0, seat = c.seat or 0 })
    pcall(function()
        pl:setX(sx); pl:setY(sy); pl:setZ(sz or 0)
        pl:setLastX(sx); pl:setLastY(sy)
    end)
    print(string.format("[Railroader] loco %s: returning %s to his seat at"
        .. " (%.1f,%.1f) [try %d]", tostring(e.id), tostring(name), sx, sy, c.tries))
end

-- One tick of claim bookkeeping for one train. Called only when the train is holding
-- a claim, so the ordinary case costs one tableNonEmpty and nothing else.
local function updateClaims(e, players)
    local claims = e._claims
    if e.derailed then e._claims = nil; return end
    local nowMs = 0
    pcall(function() nowMs = getTimestampMs() end)
    local p = pose(e)
    if p and math.abs(e.drive.v or 0) <= STOPPED_SPEED then
        -- Where she came to rest. Set ONCE, on the first tick she is standing: this
        -- is the point the claim is measured from, so refreshing it would follow her
        -- across the county one stop at a time and never expire.
        for _, c in pairs(claims) do
            if not c.ax then c.ax, c.ay = p.x, p.y end
        end
    end
    local range = ServerTrain.CLAIM_RANGE or 300
    if p then
        for name, c in pairs(claims) do
            if c.ax then
                local dx, dy = p.x - c.ax, p.y - c.ay
                if dx * dx + dy * dy > range * range then
                    print(string.format("[Railroader] loco %s: %s's seat claim"
                        .. " dropped -- she has been taken %.0f tiles from where he"
                        .. " left her.", tostring(e.id), tostring(name),
                        math.sqrt(dx * dx + dy * dy)))
                    claims[name] = nil
                end
            end
        end
    end
    if not tableNonEmpty(claims) then e._claims = nil; return end
    local byName = onlineByName(players)
    local near = ServerTrain.CLAIM_NEAR or 8
    for name, c in pairs(claims) do
        local pl = byName[name]
        if not pl then
            -- Away again (or not back yet): the next login gets a fresh set of return
            -- trips rather than inheriting a spent one.
            c.tries, c.lastMs = nil, nil
        else
            local seat = c.seat or 0
            local id = pl:getOnlineID()
            local dead = false
            pcall(function() dead = pl:isDead() end)
            local taken = (seat == 0 and e.driver ~= nil and e.driver ~= id)
                       or (seat > 0 and seatTaken(e, seat))
            if dead or taken then
                dbg("claim dropped for %s on loco %s (%s)", tostring(name),
                    tostring(e.id), dead and "dead" or "seat taken")
                claims[name] = nil
            else
                -- THE SPEED GATE IS THE TRIP'S, NOT THE SEAT'S (player report, 2026-10-13:
                -- *"my game crashed ... the moment I reconnected it unpaused everything,
                -- kicked my character out onto the tracks, and the train, still moving at
                -- full speed, ran me over"*). A dedicated server with PauseEmpty freezes the
                -- moment its last player drops -- BEFORE the driverless brake has run a
                -- single step -- so she is still at line speed when he logs back in, and he
                -- logs back in ON THE SEAT (ServerPlayerDB saved the server's copy, which
                -- pinSeats keeps there). The old gate made him wait on the rails inside her
                -- hull for her to stop, and the crush killed him on the same tick.
                -- A man who is ALREADY at his seat is handed it at any speed: that is a
                -- restoration, not a boarding. Only a return TRIP (teleporting him to her)
                -- waits for her to stand -- a moving train is not a bus stop, and with
                -- nobody aboard she brakes herself to one, so that is a wait, never a refusal.
                local standing = math.abs(e.drive.v or 0) <= 5 / 3.6
                local sx, sy, sz = seatPoint(e, seat)
                if sx then
                    local dx, dy = pl:getX() - sx, pl:getY() - sy
                    -- ...AND HE REALLY IS THERE, WHICH IS NOT THE SAME AS US HAVING PUT
                    -- HIM THERE. `offerReturn` writes the server's own copy of his
                    -- position to start the snapshot stream, and that write is a HINT,
                    -- not evidence: his client is the authority for his body and
                    -- `PlayerPacket.processServer` feeds our copy from his packets, so
                    -- if he ignored the trip our write is undone within one of them.
                    -- Waiting RETURN_SETTLE before handing over the seat is what stops a
                    -- client running an older build -- one with no `seatreturn` branch --
                    -- being made the driver of a locomotive it is a quarter of a mile
                    -- from, with the server pinning a body every other player can see
                    -- standing on the rails. A claim that never needed a trip (she is
                    -- parked where he logged out) has no `tripAt` and waits for nothing.
                    local settled = (c.tripAt == nil)
                                 or (nowMs - c.tripAt) >= (ServerTrain.RETURN_SETTLE or 1000)
                    if dx * dx + dy * dy > near * near then
                        if standing then offerReturn(e, pl, c, name, sx, sy, sz) end
                    elseif settled then
                        if seat == 0 then
                            e.driver = id
                            forgetCmdSeq(e, id)
                        else
                            e.passengers = e.passengers or {}
                            e.passengers[id] = seat
                        end
                        rememberName(e, id, pl)
                        claims[name] = nil
                        print(string.format("[Railroader] loco %s: %s is back in %s",
                            tostring(e.id), tostring(name),
                            seat == 0 and "the cab" or ("seat " .. tostring(seat))))
                        broadcastStates()
                    end
                end
            end
        end
    end
    if not tableNonEmpty(claims) then e._claims = nil end
end

-- playerById(onlineId) -> the connected player with this id, or nil. (Defined above stepOnce
-- since step 4g: the tick asks it for the driver's permit, and a local is in scope only from
-- its own line down -- called from above it, it would be a nil global.)
local function playerById(onlineId)
    if onlineId == nil then return nil end
    local found
    pcall(function()
        local list = getOnlinePlayers()
        for i = 0, (list and list:size() or 0) - 1 do
            local p = list:get(i)
            if p and p:getOnlineID() == onlineId then found = p; return end
        end
    end)
    return found
end

--------------------------------------------------------------------------
-- consistEnv(e) -> the env Engine.maxNotch is asked with (Task 3.B-2 part 2, step 4g, audit C3).
--
-- A TRAIN WANTS THE TRAIN-HANDLING PERMIT, ON A SERVER AS IN SINGLEPLAYER (3e): with at least one
-- car coupled -- ahead of her or behind (RR_Train.hasCars) -- and a driver who does not hold
-- RR_Training.mayConsist, maxNotch answers 0 (RR_Engine.consistBlocked). The starter, the
-- reverser and the brake all work, a rolling train coasts on, and the one thing withheld is
-- traction. The permit is read off the SERVER's copy of the driver (RR_Permit.mayConsist) -- the
-- one rule; RR_Licence asks the same function on a client.
--
-- AN EMPTY CAB IS NOT GATED, as in singleplayer: no driver (the debug `/rrcruise`, a locomotive
-- bleeding to a halt) passes no cars/consist and maxNotch's default-allow answers.
--
-- THE ANSWER IS CACHED WITH SINGLEPLAYER'S ASYMMETRY (RR_Ride.mayConsist): a YES sticks for as
-- long as the same man is in the seat, a NO is re-asked every CONSIST_RECHECK sim steps, because a
-- permit can only be GAINED while he sits there. It is keyed by the driver's online id, so a
-- change of driver -- or the seat emptying and filling again -- asks afresh. A book finished in
-- the seat reaches the server by itself: in multiplayer the SERVER runs the timed action's
-- `complete` on its own copy of the character (NetTimedAction.perform -> ISReadABook:complete ->
-- IsoGameCharacter.ReadLiterature -> learnRecipe; read in the live jar 2026-09-22), so the next
-- re-ask sees it. RR.Licence.teach / .forget are CLIENT-ONLY debug tools and do not.
--
-- The answer rides the wire as `hc` (held by the consist permit), omitted while false -- a
-- passenger's client predicts by the DRIVER's permit, which it cannot read, and a driver's
-- client that disagrees with it says so (RR_MPClient). One log line per change of answer.
ServerTrain.CONSIST_RECHECK = 60      -- sim steps between re-asks while the answer is NO (0 = never)

local function consistEnv(e)
    local env = { licensed = true }
    if not e.driver then
        e._consistFor, e._consistOk, e._consistHeld = nil, nil, false
        return env
    end
    env.cars = RR.Train.hasCars(e)
    if not env.cars then
        env.consist, e._consistHeld = true, false
        return env
    end
    if e._consistFor ~= e.driver then
        e._consistFor, e._consistOk, e._consistAsk = e.driver, nil, 0
    end
    if e._consistOk == false and (ServerTrain.CONSIST_RECHECK or 0) > 0 then
        e._consistAsk = (e._consistAsk or 0) + 1
        if e._consistAsk >= ServerTrain.CONSIST_RECHECK then
            e._consistAsk, e._consistOk = 0, nil
        end
    end
    if e._consistOk == nil then
        local p = playerById(e.driver)
        if p then
            local may = true
            if RR.Permit and RR.Permit.mayConsist then
                local okc, r = pcall(RR.Permit.mayConsist, p)
                may = (okc and r == true) and true or false
            end
            e._consistOk = may
            local said = tostring(e.driver) .. (may and ":yes" or ":no")
            if e._consistSaid ~= said then
                e._consistSaid = said
                local name = tostring(e.driver)
                pcall(function() name = p:getUsername() .. " (" .. tostring(e.driver) .. ")" end)
                print(string.format("[Railroader] loco %s: driver %s %s the train-handling permit"
                    .. " -- %d car(s) on, traction %s", tostring(e.id), name,
                    may and "holds" or "does NOT hold", #(e.units or {}) - 1,
                    may and "allowed" or "HELD at notch 0 (cut the cars off, or read Air Brake and"
                    .. " Train Handling Rules)"))
            end
        end
    end
    env.consist = e._consistOk ~= false
    e._consistHeld = not env.consist
    return env
end

--------------------------------------------------------------------------
-- STEP 4e (2026-09-24): COUPLING ON CONTACT. A train that runs into a standing cut on a server no
-- longer passes through it. Every rule is singleplayer's (RR_Cuts.meet), and nothing of it is copied:
--   * WHICH CUT THE MOVE REACHES -- RR_Coupling.findContact (faceOnRoute / projectCut: the cut's two
--     faces as WORLD points projected onto HER route, never the cut's own mileage -- (T), (AB));
--   * WHAT IT BECOMES -- RR_Coupling.contactOutcome: the HARD rule at 8 m/s, a lying cut only at a
--     walk, a car not streamed in is a STOP, the train too long is a STOP (the length limit, the
--     `fits` row -- RR_Coupling.withinReach over MAX_REACH on the train joinAt would make), then the
--     DRIVER's permit (RR_Permit.mayConsist of the server's copy of him; an empty cab is no permit);
--   * A COUPLING -- mergeAt (either end of hers on either end of the cut, `f` toggled when it is taken
--     the other way round), speed by momentum over RR_Train.mass, a rough one's wear on both units at
--     the joint; the composition through setConsist (bind, pose, save, the `consist` event);
--   * A STOP OR A HARD CONTACT -- RR_ServerCollision.stopHard, the one HARD rule (the unit that struck
--     pays, the cascade, her derail when she struck at 8), and on the cut's side the blow runs down
--     the cut, at 8 m/s the struck car comes off and the cascade walks INTO the cut, and a car's
--     re-railing job is knocked back (RR_Rerail.knockBack). Once per contact, on `_cutStruck` --
--     holding the throttle against a cut is tiny re-contacts, and none of them may strike it again.
-- WHERE IN THE TICK: after the end clamp and BEFORE the pose, so everything after it (the pose, the
-- collider, the crush, the seats, the wire) sees the train as the contact left it -- singleplayer's
-- order. The server's obstacle probe is a LOOKAHEAD one tile past the leading coupler, run after the
-- pose, and it never moves the mileage back: an obstacle short of the cut has already stopped her on
-- an earlier tick, which is the order singleplayer gets by sweeping first.
-- A WAITING CUT (its first car not streamed in, so no record yet -- reacquire adopts once a second) is
-- met by the geometry of its REGISTRY ROW and is a STOP, never a pass-through (part X §10.5, "save").
-- THE CLIENT DOES NOT PREDICT ANY OF IT: the cut is `cutgone` before the `consist` event (so the car's
-- trucks wait in its stash and the train picks them up -- 4d's hand-over the other way round), then
-- `coupled` { id, cut, n, x, y, z, tier, v0, v, by } plays the knuckle at the joint and scales the
-- client's predicted speed by the server's answer; a stop's halo goes to the driver alone
-- (`couplestop` { id, cut, why, lim }), at most once in COUPLE_SAY_TICKS.
--------------------------------------------------------------------------
ServerTrain.COUPLE_ON_CONTACT = true   -- false = the 4d behaviour (a train passes through a cut), for an A/B
ServerTrain.COUPLE_SAY_TICKS  = 180    -- sim ticks between two stop halos of one kind to one driver (3 s)
ServerTrain.GHOST_RANGE       = 150    -- tiles from her to a WAITING cut's anchor that is looked at
ServerTrain.coupledHere       = 0
ServerTrain.coupleStops       = {}     -- why -> count
ServerTrain.coupleStrikes     = 0
CutSys.ghosts     = {}                 -- registry row key -> a WAITING cut's geometry (no bodies)
CutSys.candidates = {}                 -- scratch: the cuts one meet looks at
CutSys.STOP_HALO  = { licence = "IGUI_RR_CoupleNoLicence", derailed = "IGUI_RR_CoupleDerailed",
                      reach = "IGUI_RR_CoupleReach" }

-- is there a registry row at all? (`next` does not exist in Kahlua)
function CutSys.hasRows()
    for _ in pairs(CutSys.cutRegistry()) do return true end
    return false
end

function CutSys.cutUnbound(c)
    for _, u in ipairs(c.units) do if not u.animal then return true end end
    return false
end

-- CutSys.waitingGhosts(e, out) -> out, with a record per registry row that no live cut stands for and
-- whose anchor is within GHOST_RANGE of her: its units off the row (rowUnits), its route off its anchor
-- (cutRoute), no bodies -- so contactOutcome reads it as `unbound`. Cached per row; a row that went is
-- forgotten, and one whose anchor moved is rebuilt.
function CutSys.waitingGhosts(e, out)
    local hp = Body.trainPose(e) or pose(e)
    if not hp then return out end
    local R = ServerTrain.GHOST_RANGE or 150
    local seen = {}
    local reg = CutSys.cutRegistry()
    for key, row in pairs(reg) do
        if type(row) == "table" and row.id ~= nil and not CutSys.cutById(row.id) then
            local r = RR.Coupling.readCutRow(row)
            local a = r and r.anchor
            if a and (a.x - hp.x) ^ 2 + (a.y - hp.y) ^ 2 <= R * R then
                seen[key] = true
                local g = CutSys.ghosts[key]
                if not (g and g.ax == a.x and g.ay == a.y and g.nIds == #(row.ids or {})) then
                    local units = CutSys.rowUnits(row, r)
                    g = { isCut = true, ghost = true, id = r.id, units = units,
                          baseId = r.baseId, routeId = r.routeId, distance = r.distance, anchor = a,
                          ox = 0, oy = 0, oz = 0, derailed = r.derailed, drive = { v = 0 },
                          ax = a.x, ay = a.y, nIds = #(row.ids or {}) }
                    CutSys.cutRoute(g)
                    CutSys.ghosts[key] = g
                end
                if g.route then out[#out + 1] = g end
            end
        end
    end
    for key in pairs(CutSys.ghosts) do
        if not seen[key] and not reg[key] then CutSys.ghosts[key] = nil end
    end
    return out
end

-- CutSys.mayCouple(e) -> the DRIVER's train-handling permit (3e, owner's decision 4). No driver is no
-- permit. A load failure fails OPEN, loudly -- singleplayer's rule (RR_Cuts: RR_Licence missing).
function CutSys.mayCouple(e)
    if not e.driver then return false end
    local p = playerById(e.driver)
    if not p then return false end
    if not (RR.Permit and RR.Permit.mayConsist) then
        if not CutSys._permWarned then
            CutSys._permWarned = true
            print("[Railroader] coupling: RR_Permit is not loaded -- coupling is allowed without the permit (a LOAD FAILURE)")
        end
        return true
    end
    local okp, may = pcall(RR.Permit.mayConsist, p)
    return okp and may == true
end

-- the cut's RR_Train adapter: a car's state written to its own body (the save), never the `unit`
-- event -- a cut has its own channel, and one `cut` packet (cutChanged) follows the whole strike
-- (not ServerTrain.ioFor, which caches its table on the record it is handed and sends `unit` events)
function CutSys.cutIO(c)
    if c._cutIO then return c._cutIO end
    local io = {}
    io.rnd = function()
        local r = 0.5
        pcall(function() r = ZombRandFloat(0, 1) end)
        return r
    end
    io.log = function(line) print(line) end
    io.unitPose = function(rec, u) return unitPose(rec, u) end
    io.persistUnit = function(u)
        u._stateRead = true
        if u.animal then
            u._stateDirty = nil
            pcall(function() Consist.writeUnit(u.animal:getModData(), u) end)
        else
            u._stateDirty = true
        end
    end
    -- no wreckSound: the train's own stopHard has sounded the contact
    -- a car back on the rails has no re-railing job (step 4f); its `cut` packet is the caller's
    io.clearJob = function(u) ServerTrain.setCarJob(nil, u, nil) end
    c._cutIO = io
    return io
end

-- CutSys.knockBackJobs(c, absV) -> how many jobs went back: a train that runs into a cut without
-- coupling shoves every car of it, and a car half-way through re-railing loses what the shove undid
-- (3f-3; RR_Rerail.knockBack says what). The job is the car's (ServerTrain.carJob / setCarJob: the
-- unit, the three keys on its animal, the wire). Since 4f the men working the car are TOLD
-- (`rerailknock`, singleplayer's halo) and every client's copy of the job goes back with the cut's
-- next `cut` packet -- which the caller, strikeCut, sends for the lot. A running bar then ends by
-- itself: its phase is no longer the job's.
function CutSys.knockBackJobs(c, absV)
    local Rr = RR.Rerail
    if not (Rr and Rr.knockBack) then return 0 end
    local tier = RR.Coupling.impactTier(absV)
    local n = 0
    for _, u in ipairs(c.units) do
        local before = ServerTrain.carJob(u)
        if Rr.started(before) then
            local after = Rr.knockBack(before, tier)
            if after then
                ServerTrain.setCarJob(nil, u, after)
                n = n + 1
                local told = ServerTrain.tellCarWorkers(c, u, after)
                print(string.format("[Railroader] cut %s: car %s shoved at %.2f m/s (%s) -- its re-railing goes back"
                      .. " from phase %d pass %d to phase %d (%d worker(s) told)", tostring(c.id), tostring(u.id),
                      absV, tier, before.stage or 0, before.pass or 0, after.stage or 0, told))
            end
        end
    end
    return n
end

-- CutSys.strikeCut(e, c, idx, absV, outcome): the CUT's side of a stop or a hard contact --
-- singleplayer's strikeCut. The blow runs down the cut from the car she hit (RR_Train.debitTrain); at
-- V_HARD the struck car comes off and RR_Wreck.cascade walks into the cut, each car throwing out its
-- end AWAY from the train that hit it (RR_Train.travelVec); one `cut` packet for the lot.
function CutSys.strikeCut(e, c, idx, absV, outcome)
    local io = CutSys.cutIO(c)
    local changed = false
    local dmg = RR.Obstacle.impactDamage(RR.Obstacle.CLASS.HARD, absV) or 0
    if dmg > 0 then RR.Train.debitTrain(c, idx, dmg, io); changed = true end
    if CutSys.knockBackJobs(c, absV) > 0 then changed = true end
    if outcome == "hard" and RR.Wreck and RR.Wreck.cascade then
        local out, count = RR.Wreck.cascade(c.units, idx, absV, io.rnd, nil)
        local tx, ty = RR.Train.travelVec(e)
        local off = 0
        for i = 1, #c.units do
            if out[i] and RR.Train.derailUnit(c, i, absV, tx, ty, io) then off = off + 1 end
        end
        if off > 0 then
            c.derailed = true
            CutSys.persistCut(c)
            changed = true
        end
        print(string.format("[Railroader] cut %s struck at %.2f m/s on its car %d -> %d of its car(s) off the rails",
              tostring(c.id), absV, idx, count or off))
    end
    if changed then CutSys.cutChanged(c) end
end

-- CutSys.coupleStop(e, c, why, absV): the console line once per cut per reason (until she stands clear
-- of every cut), the halo to the driver alone at most once in COUPLE_SAY_TICKS, the counter
function CutSys.coupleStop(e, c, why, absV)
    ServerTrain.coupleStops[why] = (ServerTrain.coupleStops[why] or 0) + 1
    e._cutLogged = e._cutLogged or {}
    local k = tostring(c.id) .. ":" .. tostring(why)
    if not e._cutLogged[k] then
        e._cutLogged[k] = true
        print(string.format("[Railroader] loco %s met %scut %s at %.2f m/s and STOPS at the coupler -- %s",
              tostring(e.id), c.ghost and "WAITING " or "", tostring(c.id), absV, tostring(why)))
    end
    if not (CutSys.STOP_HALO[why] and e.driver) then return end
    e._cutSaidAt = e._cutSaidAt or {}
    local last = e._cutSaidAt[why]
    if last and ServerTrain.ticks - last < (ServerTrain.COUPLE_SAY_TICKS or 180) then return end
    local p = playerById(e.driver)
    if not p then return end
    e._cutSaidAt[why] = ServerTrain.ticks
    sendServerCommand(p, "RailroaderMP", "couplestop",
        { id = e.id, cut = c.id, why = why, lim = ServerTrain.MAX_REACH })
end

-- CutSys.couple(e, c, added, atNose, reversed, v, tier, wear, jx, jy, jz) -> true. The hand-over, the
-- mirror of split: the cut goes first (its record, its row, `cutgone` to whoever holds it), the cars are
-- re-tagged to her, the cut's composition key comes off its first car, and setConsist makes the joined
-- list the train -- which binds, poses, saves and sends `consist` to every client.
function CutSys.couple(e, c, added, atNose, reversed, v, tier, wear, jx, jy, jz)
    local units = unitList(e)
    local joined = RR.Coupling.joinAt(units, added, atNose)
    local okJ, whyJ = Consist.check(joined)
    if not okJ then return false, whyJ end
    local nOld = #units
    local M, m = RR.Train.mass(e), RR.Train.mass(c)
    local oldFirst = c.units[1] and c.units[1].animal
    CutSys.dropCutRecord(c)
    for _, u in ipairs(added) do
        u._gauge = nil
        CutSys.tagCar(u, e.id)
    end
    if oldFirst then pcall(function() oldFirst:getModData().rrConsist = nil end) end
    -- a wreck turned end for end by mergeAt: its frozen pose saved in the new frame BEFORE the
    -- consist is rebuilt, because setConsist reads each car's state back off its animal
    if reversed then
        for _, u in ipairs(added) do
            if u.wreck and u.animal then
                pcall(function() Consist.writeUnit(u.animal:getModData(), u) end)
            end
        end
    end
    local okC, whyC = ServerTrain.setConsist(e, joined)
    if not okC then return false, whyC end
    local vAfter = RR.Coupling.postSpeed(v, M, m)
    e.drive.v = vAfter
    local jA, jB
    if atNose then jA, jB = #added, #added + 1 else jA, jB = nOld, nOld + 1 end
    if tier == "rough" and (wear or 0) > 0 then
        local io = ServerTrain.ioFor(e)
        RR.Train.debit(e, jA, wear, io)
        RR.Train.debit(e, jB, wear, io)
    end
    ServerTrain.coupledHere = ServerTrain.coupledHere + 1
    sendServerCommand("RailroaderMP", "coupled", { id = e.id, cut = c.id, n = #added, x = jx, y = jy, z = jz,
        tier = tier, v0 = v, v = vAfter, by = e.driver })
    print(string.format("[Railroader] loco %s COUPLED cut %s (%d car(s)) at her %s%s at %.2f m/s -- %s%s;"
          .. " speed %.2f -> %.2f m/s (train %.1f t + cut %.1f t); the train is %d unit(s)",
          tostring(e.id), tostring(c.id), #added, atNose and "NOSE" or "TAIL",
          reversed and ", its cars turned end for end" or "", math.abs(v), tier,
          (tier == "rough") and string.format(", wear %.3f to units %d and %d", wear, jA, jB) or "",
          v, vAfter, M / 1000, m / 1000, #joined))
    return true
end

-- CutSys.meet(e, d0, d1) -> "coupled" | "stopped" | nil. Called by the tick with the mileage she
-- covered this step; on a contact it stands her at the coupler (d = where the two faces touch).
function CutSys.meet(e, d0, d1)
    if not ServerTrain.COUPLE_ON_CONTACT then return nil end
    local cands = CutSys.candidates
    for k = #cands, 1, -1 do cands[k] = nil end
    for _, c in ipairs(ServerTrain.cuts) do cands[#cands + 1] = c end
    CutSys.waitingGhosts(e, cands)
    local hit = nil
    if #cands > 0 and d0 and d1 and math.abs(d1 - d0) > 1e-9 then
        hit = RR.Coupling.findContact(e, cands, d0, d1, headHalfCoupler(e))
    end
    if not hit then
        -- re-arm the strike and the log only on MOTION that reached no cut. A train standing at the
        -- coupler is still touching it: a server frame is several sim steps (10 Hz, GameServer:822),
        -- and the steps after a stop have no motion at all -- clearing on those would strike the cut
        -- again at the next press of the throttle, at a walking pace nobody pressed into (singleplayer
        -- re-arms on any tick without a HARD stop; its one step per frame hides the difference).
        if d0 and d1 and math.abs(d1 - d0) > 1e-9 then e._cutStruck, e._cutLogged = nil, nil end
        return nil
    end
    local c, pr, atTail = hit.cut, hit.proj, hit.atTail
    local v = (e.drive and e.drive.v) or 0
    local absV = math.abs(v)
    local nearFirst, jx, jy
    if atTail then nearFirst, jx, jy = pr.hiFirst, pr.hiX, pr.hiY
    else nearFirst, jx, jy = pr.loFirst, pr.loX, pr.loY end
    local jz = (c.anchor and c.anchor.z) or 0
    e.distance = hit.dContact
    local units = unitList(e)
    local reversed = (pr.hiFirst ~= true)            -- the cut points against her route (3d)
    local added, whyM = nil, nil
    if not c.ghost then
        added, whyM = RR.Coupling.mergeAt(units, c.units, reversed, headHalfCoupler(e), nil, not atTail)
    end
    local fits = nil
    if added then
        fits = RR.Coupling.withinReach(RR.Coupling.joinAt(units, added, not atTail), ServerTrain.MAX_REACH)
    end
    local s = { speed = absV, cutDerailed = (c.derailed or RR.Train.wrecked(c)) and true or false,
                cutUnbound = CutSys.cutUnbound(c), fits = fits, licensed = true }
    -- the permit is read only when it is the one thing left to decide
    if RR.Coupling.contactOutcome(s) == "couple" then s.licensed = CutSys.mayCouple(e) end
    local outcome, why, tier, wear = RR.Coupling.contactOutcome(s)
    if outcome == "couple" then
        if added then
            local okc, whyc = CutSys.couple(e, c, added, not atTail, reversed, v, tier, wear, jx, jy, jz)
            if okc then
                e._cutStruck = nil
                return "coupled"
            end
            whyM = whyc
        end
        -- a refused merge is a stop at the coupler, never a pass-through
        why, outcome = "merge", "stop"
        print("[Railroader] coupling of loco " .. tostring(e.id) .. " to cut " .. tostring(c.id)
              .. " REFUSED -- " .. tostring(whyM))
    end
    -- stop or hard: she stands at the coupler, and the HARD rule answers for her side
    if not e._cutStruck then
        e._cutStruck = true
        ServerTrain.coupleStrikes = ServerTrain.coupleStrikes + 1
        local lead = atTail and #units or 1
        if Collision and Collision.stopHard then Collision.stopHard(e, lead, jx, jy) end
        if not c.ghost then CutSys.strikeCut(e, c, nearFirst and 1 or #c.units, absV, outcome) end
    end
    e.drive.v = 0
    if outcome == "stop" then CutSys.coupleStop(e, c, why, absV) end
    return "stopped"
end
ServerTrain.meetCuts = CutSys.meet

-- ServerTrain.coupleInto(e, c, atNose) -> true | nil, why. The vanilla-boxcar replacement's far car
-- (RR_VanillaCarsWork.trainSlot, owner 2026-10-07): a car whose planned neighbour this train already
-- carries is made at her end and coupled in here -- the coupling on contact's own merge (mergeAt,
-- the length limit, CutSys.couple), as a clean coupling at her present speed. A refusal leaves the
-- cut standing coupler to coupler with her end, where a contact still couples it.
function ServerTrain.coupleInto(e, c, atNose)
    if not (e and c and c.units and e.route) then return nil, "no train" end
    local pr = RR.Coupling.projectCut(e, c)
    if not pr.on then return nil, "the new car is not on the train's track" end
    local reversed = (pr.hiFirst ~= true)
    local units = unitList(e)
    local added, why = RR.Coupling.mergeAt(units, c.units, reversed, headHalfCoupler(e), nil, atNose and true or false)
    if not added then return nil, why end
    if not RR.Coupling.withinReach(RR.Coupling.joinAt(units, added, atNose and true or false), ServerTrain.MAX_REACH) then
        return nil, "the train would be longer than the length limit"
    end
    local jx, jy
    if atNose then jx, jy = pr.loX, pr.loY else jx, jy = pr.hiX, pr.hiY end
    local v = (e.drive and e.drive.v) or 0
    local okc, whyc = CutSys.couple(e, c, added, atNose and true or false, reversed, v, "clean", 0, jx, jy,
                                    (c.anchor and c.anchor.z) or 0)
    if not okc then return nil, whyc end
    return true
end

--------------------------------------------------------------------------
-- One fixed sim step (doc §5.1). `sim` is the game-seconds motion step (capped),
-- `game` the game-seconds clock step (fuel/battery/warm-up run on it).
-- Order matters: (1) rider bookkeeping first so a just-disconnected driver is
-- released BEFORE the physics check below decides the no-driver fallback;
-- (2) physics/pose/collision only when the loco is alive, not derailed and not
-- chunk-unloaded; (3) seats and alpha are pinned even for derailed wrecks so
-- riders do not fall through; (4) periodic reacquire AFTER the bookkeeping so
-- the unload-park decision sees current rider state.
--------------------------------------------------------------------------
local function stepOnce(sim, game)
    ServerTrain.ticks = ServerTrain.ticks + 1
    -- RR_Prof (2026-09-28): each phase of a sim step, timed under "step/..." -- see RR_Prof.
    local P = RR.Prof
    local pt = P and P.t0()
    local online = {}
    local players = getOnlinePlayers()
    if players then
        for i = 0, players:size() - 1 do
            local pl = players:get(i)
            online[pl:getOnlineID()] = pl
        end
    end
    for _, e in ipairs(ServerTrain.active) do
        if e.animal then
            -- Seat bookkeeping runs regardless of chunk state: a rider who has
            -- gone offline releases his seat, and the seat is CLAIMED for him.
            -- The claim block above carries what a claim is, what kills one, and
            -- why the v1.0.5 stash this replaces could not work.
            if e.driver and not online[e.driver] then
                claimSeat(e, e.driver, 0)
                e.driver = nil
                dbg("driver seat released (offline) loco %s", tostring(e.id))
            end
            -- v1.0.4 (disconnect cleanup): an offline passenger must release
            -- their seat like the driver does -- otherwise the seat leaks (and
            -- alpha stays pinned) until the next server restart.
            if e.passengers then
                for id in pairs(e.passengers) do
                    if not online[id] then
                        claimSeat(e, id, e.passengers[id])
                        e.passengers[id] = nil
                    end
                end
            end
            -- ...and the other half: hand a held seat back to the man it is being
            -- held for, bringing him to her if she braked to a stand elsewhere.
            -- Deliberately NOT gated on `_unloaded`: a locomotive standing where
            -- nobody is has no chunk, and refusing to answer until somebody walks
            -- out to her is a deadlock -- the one man who would is the one waiting
            -- to be sent. `seatPoint` needs the route and the mileage, not the
            -- animal.
            if tableNonEmpty(e._claims) then updateClaims(e, players) end
        end
        -- THE STARTER TURNS HERE (2026-08-19), and it is OUTSIDE the physics block on
        -- purpose. A latch is a hand on a switch, and it has to be let go of even when
        -- nothing is being simulated: derail her mid-crank, or let her chunk stream out
        -- mid-crank, and a call that lived inside the physics block would never run
        -- again -- leaving `_starting` set and the phase at "cranking" for the rest of
        -- the session. `ep` is on the wire, so that is not a bookkeeping wart: every
        -- client in earshot would hum the starter loop over a dead locomotive for ever.
        -- updateStart() drops the latch itself in all three cases.
        --
        -- Before the engine block below, because a catch resolved this tick must warm up
        -- and burn fuel on this tick too -- the same order RR_Ride runs them in. `sim`
        -- and not `game`: the prime and crank timers are a man's hand on a switch,
        -- measured in real seconds, and the realtime interlock already pins the clock to
        -- 1x while the phase reads priming/cranking (a test that could not fire until
        -- now, because nothing on this side ever set that phase).
        --
        -- ...AND SHE IS KEPT ALIVE FIRST (Белка's co-op server, 2026-09-13). Every gate below
        -- reads `not e.animal:isDead()` and says nothing when it fails, so a dead animal is a
        -- locomotive that starts and then never warms up or moves. Here, before any of them.
        if e.animal and not e._unloaded then keepAlive(e) end
        updateStart(e, sim)

        -- THE LIGHTS SPEND THE BATTERY, AND UNTIL 2026-08-26 NOTHING ON THIS SIDE DID
        -- (owner, off a /rrdump and a start report on the live testbed). RR.Lights.tick
        -- is called from exactly one place in the mod -- RR_LightsRender.update -- and
        -- that file lives in `client/`, which a dedicated server never loads. So the
        -- headlight and the cab dome were FREE in multiplayer: a locomotive could stand
        -- with both burning for hours of game time and come back with a full bank, while
        -- the same locomotive in singleplayer is flat in twenty-two minutes.
        --
        -- The connected client was not covering for us either, though it looked like it:
        -- it does run RR_LightsRender, but against its own MIRROR of the battery, which
        -- every full snapshot re-bases from the server (~5 s -- the `ready` heartbeat).
        -- It billed at most 0.004 before being wiped, which is why the symptom read as
        -- "the battery simply never moves" rather than as a disagreement. That half is
        -- now switched off deliberately at its two call sites; this is the only biller.
        --
        -- `game` and not `sim`: a lamp is a clock quantity, like the fuel two blocks
        -- down. It is billed for a live record whether or not she is derailed -- a wreck
        -- with her headlight on is not switched off -- and not while her chunk is out,
        -- which is the singleplayer rule (an unticked record spends nothing) rather than
        -- a claim about filaments.
        --
        -- THIS IS THE SHAPE THE PROJECT ALREADY USES FOUR TIMES OVER (RR_Calib,
        -- RR_Wreck.derailPose, RR_Engine.startAdvance, RR_API): the rule is the one pure
        -- definition in shared/, and it is the ADAPTER that is duplicated. Do not grow a
        -- second copy of the draw arithmetic here.
        if RR.Lights and e.animal and not e.animal:isDead() and not e._unloaded then
            if RR.Lights.tick(e.lightState, e.engine, game) then
                print(string.format(
                    "[Railroader] loco %s: battery flat -- her lights have gone out.",
                    tostring(e.id)))
            end
        end

        -- A derailed record gets no physics and no route pose -- but it does get PINNED,
        -- which it never used to (2026-08-19). Cheap: five writes on a record that has
        -- stopped simulating.
        if e.animal and not e.animal:isDead() and e.derailed and not e._unloaded then
            pinWreck(e)
            -- ...AND CARRY THE COLLIDER CHAIN WITH HER. It used to be left behind on the
            -- rails, and since the segments are real characters the engine went on pushing
            -- the player off them where the locomotive no longer was -- which is the
            -- movement judder of 2026-08-21. pinWreck has just written e.pose, which is
            -- what pinWall reads. NOT Collision.update: that would drag the crush and the
            -- obstacle sweep in, and a wreck must run neither.
            if Collision and Collision.pinWall then
                pcall(Collision.pinWall, e)
            end
            -- ...AND HER DIESEL BURNS FUEL IF IT IS TURNING (owner, 2026-09-04). A wreck
            -- could not be running until the starter was ungated for Task 2.M's pull, so
            -- this branch never needed an engine tick. Without it an idling wreck is a
            -- perpetual-motion machine: no fuel burned, no bank charged, no stall when the
            -- tank runs dry -- and a locomotive you could leave idling for a week to top
            -- her battery up. Same call and same GAME-time step as the driving branch
            -- below; load 0, because the throttle is refused on a wreck.
            -- The controls come to rest and STAY at rest, `notchEff` included: it is the
            -- engine's answer to the handle, ramped by Drive.step, and Drive.step never
            -- runs for a derailed record -- so the notch she was pulling when she came off
            -- would be frozen into every snapshot, and from there into every client's
            -- sound mix and ammeter (owner, 2026-09-04). `throttle` and `brakeInput` are
            -- already dropped at the control gate; this is the one nobody types.
            if e.drive then e.drive.notchEff, e.drive.brakeLevel = 0, 0 end
            if e.engine and e.engine.running then
                Engine.warmupTick(e.engine, game)
                if Engine.runTick(e.engine, game, 0) then Engine.stop(e.engine) end
            end
        end
        if e.animal and not e.animal:isDead() and not e.derailed and not e._unloaded then
            -- Task 3.H W7 (owner's decision 2, as singleplayer's W4): out through her cab DOOR the control
            -- stand is left as it was -- she rolls on at his notch with nobody in the seat (`_keepStand`, set
            -- by a release through a door, cleared by the next man in the seat; not saved -- a reload parks her)
            -- ...but only while she MOVES (MP testbed 2026-11-03: "stopped her, got out, and the brake
            -- hiss loops"): kept at a stand, the brake he stopped her with stayed applied for ever and
            -- RR_SoundConfig.brakeMix hisses at any speed. Standing, the empty-cab rule takes her again.
            if e._keepStand and not e.driver and ServerTrain.KEEP_STAND_LAPSE ~= false
               and math.abs(e.drive.v or 0) <= STOPPED_SPEED then
                e._keepStand = nil
            end
            if not e.driver and not e._keepStand then
                -- No driver: throttle to 0, release the horn, and emergency
                -- brake while moving (or stop dead if already stopped). This
                -- is the same "abandoned train bleeds to a halt" rule as SP.
                -- (`_cruise` is the admin's deliberate exception; see below.)
                if not e._cruise then e.throttle = 0 end
                if e.hornOn then
                    e.hornOn = false
                    sendServerCommand("RailroaderMP", "horn", { id = e.id, on = false })
                end
                -- ...and the bell with it: both are air devices off the same compressor
                -- (defect (G)). Without this an abandoned locomotive rings for ever on
                -- every client but the one that started it.
                if e.bellOn then
                    e.bellOn = false
                    sendServerCommand("RailroaderMP", "bell", { id = e.id, on = false })
                end
                if e._cruise then
                    -- DEBUG CRUISE (admin `/rrcruise on`, 2026-08-22). The one exception
                    -- to the rule above, and it exists for a diagnostic that cannot be
                    -- taken any other way: the ghost carbodies of defect (D) are strung
                    -- out along the route ALREADY DRIVEN, so finding one means being on
                    -- foot where the locomotive has been while she keeps going. Every
                    -- other way round -- park her, walk back, come back to her -- takes
                    -- the reading minutes after the moment it is about.
                    --
                    -- The notch is the one the command asked for, re-asserted rather than
                    -- read back, so nothing that zeroes a throttle on an empty cab can
                    -- quietly stall her half a mile from the man who is watching.
                    if (e.reverser or 0) == 0 then e.reverser = 1 end
                    -- THE RUN IS MEASURED, AND IT ENDS ITSELF. `distance` is her arc length
                    -- along the route -- the same number the driver would read off an
                    -- odometer -- so this needs no geometry and no follower: absolute,
                    -- because a run made with the reverser back covers the same tiles.
                    local run = e._cruiseRun
                    if run and math.abs((e.distance or 0) - (e._cruiseFrom or 0)) >= run then
                        e._cruise, e._cruiseNotch = nil, nil
                        e._cruiseRun, e._cruiseFrom = nil, nil
                        e.throttle, e.brakeInput = 0, 1
                        print(string.format("[Railroader] debug cruise ended: loco %s has run"
                              .. " her %d tiles and is braking", tostring(e.id), run))
                    else
                        e.throttle   = e._cruiseNotch or ServerTrain.CRUISE_NOTCH
                        e.brakeInput = 0
                    end
                elseif math.abs(e.drive.v or 0) > STOPPED_SPEED then
                    e.brakeInput = 1
                else
                    e.drive.v = 0; e.brakeInput = 0; e.reverser = 0
                end
            end
            -- RUN 4 #12 (2026-10-22): `step/trains` minus its collision was ~2 ms a step on the move
            -- and no section named it; drive / meet / pose / seats are timed on their own now.
            local ps = P and P.t0()
            local pd = ps     -- run 4 #12: what the `drive` section is made of
            local behavior = e.animal:getBehavior()
            if behavior then behavior:setBlockMovement(true) end
            -- The prime mover only produces traction while running: a dead or
            -- immobilised loco rolls as a pure coasting mass (throttle ignored).
            local throttle = e.engine.running and e.throttle or 0
            -- ...AND IT IS DERATED BY HER CONDITION AND HER WARM-UP, EXACTLY AS
            -- SINGLEPLAYER DOES (MP beta defect (W), 2026-08-22 -- diagnosed by the owner
            -- off the speedometer, which is the best kind).
            --
            -- His words: *"up to 50 mph there is no problem; after 50 the needle starts
            -- jumping hard between 50 and 65, and the bogies jump with it. 50 is her limit
            -- in her present state, 65 is the limit at 100%."* Both numbers are ours, and
            -- naming them named the bug: one end was capping her by condition and the
            -- other was not.
            --
            -- This call used to pass `throttle` raw and NO `tractionMult` at all, so the
            -- default of 1 applied -- and `Drive.step` uses that factor TWICE:
            --     local vmax = C.V_MAX * clamp(controls.tractionMult or 1, 0, 1)
            -- so it scales the drive force AND caps the top speed. At condition 0.28 the
            -- client predicted a ceiling of V_MAX x 0.783 while the server drove to full
            -- V_MAX: 50 mph against 65. The difference is 6.7 m/s and `errV` had been
            -- sitting at 5.6-6.3 for the whole chase, which is the same number wearing
            -- different units.
            --
            -- `maxNotch` goes with it: it is what limits power through the WARM-UP and
            -- what returns 0 at condition 0 (the immobilisation gate lives inside it).
            -- `licensed = true` because the licence is checked upstream, at the control
            -- and boarding gates -- physics is not the place to re-litigate it. The 3e
            -- permit IS asked here (step 4g, consistEnv above), because it withholds only
            -- traction and not the controls: the driver keeps his brake and his starter.
            --
            -- CONSEQUENCE BEYOND THE JUDDER, and it is a gameplay one: since the fork, a
            -- worn-out locomotive on a dedicated server has run at FULL power and full
            -- line speed. Condition damage did nothing to how she pulled. That is Task
            -- 1.N step 5 simply absent in multiplayer.
            local tmult = 1
            if e.engine then
                throttle = math.min(throttle, Engine.maxNotch(e.engine, consistEnv(e)))
                tmult = Engine.tractionMult(e.engine.condition or 1)
            end
            if e.engine.running then
                Engine.warmupTick(e.engine, game)
                if Engine.runTick(e.engine, game, throttle / Drive.C.NOTCH_MAX) then Engine.stop(e.engine) end
                -- IMMOBILIZATION (Task 1.N step 5): the moment condition reaches 0 a
                -- still-running diesel is SHUT DOWN -- same rule as the SP client
                -- (RR_TrainEntity), so a worn-out loco goes silent and can't be
                -- started again (startRefusal / forceStart both gate on condition).
                if e.engine.running and Engine.engineDead(e.engine) then
                    Engine.stop(e.engine)
                    print(string.format("[Railroader] engine at 0 -> engine SHUT DOWN (out of order). speed=%.2f m/s",
                        math.abs(e.drive.v or 0)))
                end
            end
            -- Advance motion by the pure shared Drive.step (same function the
            -- client's prediction uses, so both sides agree), then clamp at the
            -- route ends for non-looped track.
            --
            -- THE TRAIN'S MASS (step 4c, audit C1): RR_Train.mass, the rule singleplayer's tick
            -- feeds the same call -- her 114 t plus every car's kind mass; a bare locomotive
            -- answers RR_Drive.C.MASS exactly, so the physics of a train of one is unchanged.
            -- IT GOES IN ON BOTH ENDS AT ONCE: the MP client's prediction hands Drive.step the
            -- same RR_Train.mass of the same units (RR_MPClient), because a mass on one end only
            -- is defect (W) again -- the client predicting one train and the server driving
            -- another, the difference paid for in rollbacks.
            if pd then P.add("step/trains>drive>engine", pd); pd = P.t0() end
            local massKg = RR.Train.mass(e)
            local d0 = e.distance
            -- THE TRIP STOP (Task 3.E C2): while one holds her, no traction and the brake full
            -- until she stands -- RR_TrackExt.tripControls, the one definition all three ends call
            local brakeEff = e.brakeInput
            if RR.TrackExt then throttle, brakeEff = RR.TrackExt.tripControls(e, throttle, brakeEff) end
            e.distance = e.distance + Drive.step(e.drive,
                { reverser = e.reverser, throttle = throttle, brakeInput = brakeEff,
                  tractionMult = tmult, mass = massKg }, sim)
            if (e.drive.v or 0) > 0 then e._travelSign = 1 elseif (e.drive.v or 0) < 0 then e._travelSign = -1 end
            -- the stop, measured -- the SAME line singleplayer prints (RR_Train.brakeWatch)
            local brakeLine = RR.Train.brakeWatch(e, e.brakeInput, math.abs(e.drive.v or 0), sim,
                                                  massKg, e.throttle)
            if brakeLine then print(brakeLine) end
            if pd then P.add("step/trains>drive>physics", pd); pd = P.t0() end
            -- A CAR OFF THE RAILS OR DEAD HOLDS THE TRAIN (step 4c, audit C2) -- singleplayer's
            -- rule at the same line (RR_TrainEntity): the mileage stands and the speed is zero,
            -- whatever the throttle says, so the collision pass below sees no motion. The same
            -- pure RR_Train.wrecked / dead answer on the MP client, which predicts the hold and
            -- says it in the halo -- nothing about the hold goes on the wire.
            if e.stranded or RR.Train.wrecked(e) or RR.Train.dead(e) then   -- stranded: Task 3.E §3.3
                e.distance, e.drive.v = d0, 0
            end
            -- ...and the trip stop's own pass: crossed one the way it acts (a mod's `brake` tag)?
            -- Every client hears it at her (the halo for whoever is aboard, the brake for all).
            if RR.TrackExt and RR.TrackExt.tripAfter(e, d0, e.distance, e.throttle) then
                local p = e.pose or {}
                print(string.format("[Railroader] loco %s: TRIP STOP at mileage %.1f (%.1f m/s) -- emergency brake",
                      tostring(e.id), e.distance or 0, math.abs(e.drive.v or 0)))
                sendServerCommand("RailroaderMP", "tripstop", { id = e.id, x = p.x, y = p.y, z = p.z })
            end
            -- A REVERSAL RE-ANCHORS THE ROUTE (ServerTrain.reroute's header): the direction of
            -- MOTION changed, so the points ahead are now faced from the other side. The new
            -- numbering is an offset of the old at her position, so the step's start is moved
            -- with it -- the contact test below measures d0..d1 on one route.
            -- THE WHEELS SET THE POINTS first, on the route she is still riding (RR_Coupling.pointsToSet;
            -- singleplayer's tick does the same before its own reversal re-anchor): a switch she
            -- has run onto trailing, set against her, goes over to her leg, so this rebuild and any
            -- later one (a reversal, a restart) keep her on the rails she is on. HER route is not
            -- rebuilt for it: it is the route that set the points, so it already agrees; a spring-back
            -- changes only the track behind her, which the reversal re-anchor below rebuilds when
            -- it is about to be used.
            if pd then P.add("step/trains>drive>hold+trip", pd); pd = P.t0() end
            -- 10 TIMES A SECOND, NOT 60 (run 4 #12, 2026-10-22): each call walks her route's span and every switch
            -- of the net. A lever the wheels owe is set within WHEELS_EVERY steps, at once when she stops, and
            -- before any reversal re-anchor below (which follows the levers). WHEELS_EVERY = 1 -> every step.
            local movedNow = e.baseId and math.abs(e.distance - d0) > 1e-6
            if movedNow then e._wheelsOwed = true end
            if e._wheelsOwed and (not movedNow or ServerTrain.ticks % math.max(1, ServerTrain.WHEELS_EVERY or 1) == 0) then
                e._wheelsOwed = nil
                ServerTrain.wheelsSetPoints(e)
            end
            if pd then P.add("step/trains>drive>points", pd); pd = P.t0() end
            if ServerTrain.REANCHOR_ON_REVERSAL and e.baseId then
                local dd = e.distance - d0
                local moveSign = (dd > 1e-6) and 1 or ((dd < -1e-6) and -1 or 0)
                if moveSign ~= 0 and e.railDir and moveSign ~= e.railDir then
                    local dBefore = e.distance
                    -- the points must be where the wheels left them BEFORE a rebuild follows the levers
                    if e._wheelsOwed then ServerTrain.wheelsSetPoints(e); e._wheelsOwed = nil end
                    if ServerTrain.reroute(e) then d0 = d0 + (e.distance - dBefore) end
                end
                if moveSign ~= 0 then e.railDir = moveSign end
            end
            if pd then P.add("step/trains>drive>reroute", pd); pd = P.t0() end
            if not e.route.looped then
                -- RUNNING OFF A BROKEN RAIL END DERAILS HER -- MP defect (AI), owner
                -- 2026-08-26: *"she reaches the end of the Brandenburg branch, where the
                -- rails are torn off, and just stops -- you can then back her up. In
                -- singleplayer she derails there."* Both halves of that are exactly what
                -- this block did: it clamped the mileage, zeroed the speed and returned.
                --
                -- The trigger is Task 1.N step 6 and it is deterministic: an AUTHORED open
                -- end (matched by coordinate) reached at or above V_DERAIL_ENDMIN. The
                -- speed gate `Obstacle.shouldDerailEnd` was already shared; what was not
                -- was WHERE the open ends are, which lived as a private pair of locals in
                -- RR_TrainEntity -- so this simulation could not have asked. It is
                -- `Obstacle.isOpenEndNear` now, one definition, called from both.
                --
                -- Order matters: test the speed BEFORE the clamp zeroes it, and read the
                -- pose at the CLAMPED mileage (the end she actually reached), which is
                -- what singleplayer does. A buffered end, or an open one crawled up to
                -- below the threshold, still just clamp-stops.
                --
                -- THE TRAIN MEETS THE END, NOT THE LOCOMOTIVE (step 4a, audit A5): a train
                -- backing onto the route START stops when its LAST unit's centre gets there, and
                -- the route END is met by its FRONT-most unit (a car at her nose). The arithmetic
                -- is RR_Train.endClamp -- the one singleplayer's RR_TrainEntity calls at the same
                -- line; with no cars it is exactly the old 0 / length clamp.
                -- The open end is looked for where the RAILS end (0 / length, as singleplayer
                -- does), not at her clamped mileage, which with a car behind her stands that
                -- car's offset short of it -- and since 4c (audit A6) the UNIT at that end is the
                -- one that comes off (below).
                local hitStart, hitFar, clampD = RR.Train.endClamp(e)
                local hitEnd = hitStart or hitFar
                if hitEnd then
                    local absV = math.abs(e.drive.v or 0)
                    local wasDerailed = e.derailed
                    local CIx = RR.CrewInjury
                    local carsWere = (not wasDerailed and CIx and CIx.wasDerailed and CIx.hurts(absV))
                        and CIx.wasDerailed(e) or nil
                    if not e.derailed and RR.Obstacle and RR.Obstacle.shouldDerailEnd(absV)
                       and RR.Obstacle.isOpenEndNear then
                        local ep
                        pcall(function() ep = Spline.sample(e.route, hitStart and 0 or e.route.length) end)
                        if ep and RR.Obstacle.isOpenEndNear(ep.x + (e.ox or 0), ep.y + (e.oy or 0)) then
                            -- THE UNIT AT THAT END COMES OFF, NOT HER (step 4c, audit A6 --
                            -- singleplayer's rule since 2026-09-18): the rear-most when she backs
                            -- off the start, the front-most off the end; she only if the cascade
                            -- from it reaches her. A bare locomotive answers true: the old rule.
                            local endU = RR.Train.endUnit(e, hitStart)
                            local herOff = RR.Train.runOffEnd(e, endU, absV, ServerTrain.ioFor(e))
                            if herOff then
                                e.derailed = true
                                if e.engine and RR.Engine and RR.Engine.stop then
                                    pcall(function() RR.Engine.stop(e.engine) end)
                                end
                                -- The wreck pose, the log line and the wire all come from the
                                -- one place the impact path already uses -- a second way to
                                -- derail a locomotive is how the two sweeps came to disagree.
                                if ServerTrain.wreck then pcall(function() ServerTrain.wreck(e) end) end
                            end
                        end
                    end
                    -- THE CREW (RR_CrewInjury): the end of the rails is a full stop from
                    -- absV, the same rule singleplayer applies at the same line.
                    if not wasDerailed and RR.CrewInjury and RR.CrewInjury.hurtCrew and RR.CrewInjury.hurts(absV) then
                        RR.CrewInjury.hurtCrew(RR.CrewInjury.crewOnline(e), absV,
                            e.derailed and true or false, "end of the rails")
                        -- ...and whoever rides her CARS (2026-10-23), no cab round him
                        if RR.CrewInjury.deckRidersOnline then
                            local riders, idx = RR.CrewInjury.deckRidersOnline(e, ServerTrain.decks)
                            RR.CrewInjury.hurtRiders(e, riders, idx, carsWere, absV, "end of the rails, riding a car")
                        end
                        -- ...and whoever walks on HER (Task 3.H W7d), no cab round him
                        if RR.ServerLocoWalk and RR.ServerLocoWalk.hurtWalkers then
                            RR.ServerLocoWalk.hurtWalkers(e, absV, e.derailed and true or false, "end of the rails")
                        end
                    end
                    e.distance, e.drive.v = clampD, 0
                end
            end
            -- 4e: A STANDING CUT ON HER ROUTE -- after the end clamp, BEFORE the pose, so the pose, the
            -- collider, the crush and the wire all see the train as the contact left it (CutSys.meet).
            -- A failure is said ONCE and that record stops asking: a caught exception prints its whole
            -- stack in Kahlua, and a throw every tick is the 20 MB log of 2026-09-24.
            if pd then P.add("step/trains>drive>endclamp", pd); pd = P.t0() end
            if ps then P.add("step/trains>drive", ps); ps = P.t0() end
            if not e.derailed and not e._meetErr and (#ServerTrain.cuts > 0 or CutSys.hasRows()) then
                local okM, errM = pcall(CutSys.meet, e, d0, e.distance)
                if not okM then
                    e._meetErr = true
                    print("[Railroader] loco " .. tostring(e.id) .. ": coupling on contact FAILED and is off for her"
                          .. " this session -- " .. tostring(errM))
                end
            end
            if ps then P.add("step/trains>meet", ps); ps = P.t0() end
            -- v1.0.3f: the headlight end follows motion / reverser / last
            -- direction (neutral keeps the last; first spawn forward). The sign is
            -- authoritative, persisted (save/adopt) and broadcast as wire `fs`.
            if RR.Lights and RR.Lights.faceSign then
                e.faceSign = RR.Lights.faceSign(e.drive.v, e.reverser, e.faceSign)
            end
            local wNow = ServerTrain.writeStep()
            applyPose(e, wNow)
            if ps then P.add("step/trains>pose", ps) end
            if Collision then
                -- One pcall around the whole sweep per tick: a single failing
                -- engine call must not abort the remaining physics (the sweep
                -- itself isolates its subsystems too); the error is logged
                -- once per loco so a persistent fault is visible but not spammy.
                -- v1.0.8: dt reaches the collision sweep (crush ROLL_GRACE timer).
                local ptc = P and P.t0()
                local okC, errC = pcall(Collision.update, e, pose(e), sim, not wNow)
                if ptc then P.add("step/trains>collision", ptc) end
                if not okC and not e._collErr then
                    e._collErr = true
                    print("[Railroader] Collision.update failed: " .. tostring(errC))
                end
            end
            -- Derail is a hard state change worth persisting immediately (a
            -- crash right after derailing must not resurrect an on-rails loco).
            if e.derailed then save(e) end
            if ServerTrain.ticks % SAVE_TICKS == 0 then save(e) end
        end
        local pss = P and P.t0()
        if ServerTrain.writeStep() then
            pinSeats(e)          -- derailed wrecks still pin their riders (no floor)
            pinAlpha(e)          -- alpha gate independent of derail state
        end
        if pss then P.add("step/trains>seats", pss) end
        -- M5: the cab container follows the seat -- but ONLY once she has been standing
        -- for SETTLE. Every other per-train line here is cheap; this one is not (an
        -- AddTileObject plus two packets), which is exactly why it is gated on a state
        -- change instead of on the tick. Outside the `if e.animal` block above on
        -- purpose: a wreck still has a cab you can reach into.
        local ptl = P and P.t0()
        if SLocker then pcall(SLocker.update, e, sim) end
        if ptl then P.add("step/trains>cab locker", ptl) end
        -- 5b: the boxcars' holds -- laid out while the car stands, taken in while it rolls
        if RR.ServerHold and ServerTrain.ticks % (RR.ServerHold.EVERY or 6) == 0 then
            local pth = P and P.t0()
            pcall(RR.ServerHold.update, e, (RR.ServerHold.EVERY or 6) * STEP_SEC)
            if pth then P.add("step/trains>hold", pth) end
        end
    end
    if pt then P.add("step/trains", pt); pt = P.t0() end
    -- v1.0.5: run the periodic re-acquire AFTER the seat bookkeeping above, so
    -- the unload-park decision sees the CURRENT rider state (a just-disconnected
    -- driver is already released) instead of a one-tick-stale one.
    if ServerTrain.ticks % 60 == 1 then
        reacquire()
        pcall(ServerTrain.crewSweep)                                  -- run 4 #15: a man who walked away
        if Collision and Collision.sweepOrphanWalls then Collision.sweepOrphanWalls() end
        if pt then P.add("step/reacquire", pt); pt = P.t0() end
    end
    -- 4d: THE STANDING CUTS. Zombies out of them every tick (as out of a train); their bodies back
    -- at their frozen poses on a timer (a cut does not move -- this only undoes the engine); and
    -- who is told about them once a second (decision 5).
    if #ServerTrain.cuts > 0 then
        local pinNow = (ServerTrain.ticks % (ServerTrain.CUT_PIN_TICKS or 6) == 0)
        for _, c in ipairs(ServerTrain.cuts) do
            local ptx = P and P.t0()
            if pinNow then pcall(CutSys.poseCut, c) end
            if ptx then P.add("step/cuts>pose", ptx); ptx = P.t0() end
            if RR.ServerHold and ServerTrain.ticks % (RR.ServerHold.EVERY or 6) == 0 then
                pcall(RR.ServerHold.update, c, (RR.ServerHold.EVERY or 6) * STEP_SEC)       -- 5b
            end
            if ptx then P.add("step/cuts>hold", ptx); ptx = P.t0() end
            -- Every CUT_EJECT_TICKS sim steps, not every step (2026-09-28): a cut does not move,
            -- the owner's client clamps its own zombies (RR_MPClient.ejectOwnedZombies) and a
            -- server write is only a yank -- while each call walks the server's WHOLE zombie list.
            -- RR_Prof measured 10 cuts at 40-69 % of a server frame. 0 or 1 = every step.
            if Collision and Collision.ejectCut
               and ServerTrain.ticks % math.max(1, ServerTrain.CUT_EJECT_TICKS or 1) == 0 then
                Collision.ejectCut(c)
            end
            if ptx then P.add("step/cuts>eject", ptx) end
        end
        if ServerTrain.ticks % (ServerTrain.CUT_VIS_TICKS or 60) == 0 then CutSys.cutsVisibility() end
        if pt then P.add("step/cuts", pt); pt = P.t0() end
    end
    -- 5c-1: a man standing on a car's deck is held there (his copy here falls like anybody's)
    if ServerTrain.DECK then ServerTrain.deckHold(online) end
    -- Task 3.H W7b: a man walking on HER (RR_ServerLocoWalk: the claim, the latch, the carry)
    if RR.ServerLocoWalk and RR.ServerLocoWalk.hold then RR.ServerLocoWalk.hold(online) end
    -- 5a: the doors still sliding on the server (a car's door is a fact RR_CarDoor.passable reads)
    if #ServerTrain.doorsMoving > 0 then ServerTrain.stepDoors(STEP_SEC) end
    if pt then P.add("step/decks+doors", pt); pt = P.t0() end
    broadcastStates()
    if pt then P.add("step/broadcast", pt) end
end

local accumulator = 0
local lastFrameMs = 0

--------------------------------------------------------------------------
-- THE SIM CLOCK, AND HOW MUCH OF IT WE THROW AWAY (2026-08-22).
--
-- A DEDICATED SERVER RUNS ITS UPDATE FRAME AT 10 Hz, BY DESIGN. `GameServer.java:822`
-- builds `new UpdateLimit(100L)` and the main loop sleeps until it passes, so `OnTick`
-- fires about ten times a second whatever the hardware -- not 30, not 60. The comment on
-- the accumulator below guessed "30, 60, 20 under load"; the truth is 10, always, and the
-- accumulator is what makes that survivable (10 real frames -> 60 sim steps).
--
-- What does NOT survive it is the OVERRUN. `MAX_FRAME` clamps a long frame and the excess
-- is simply dropped, so the sim falls behind the wall clock and never catches up -- and at
-- 10 Hz a normal frame is 0.1 s against a 0.25 s cap, i.e. two and a half times, which an
-- ordinary hitch crosses. A 60 fps client never approaches it, which is why singleplayer
-- has never seen this. (The engine's own limiter does the same thing one level up: past
-- 3x the delay `UpdateLimit.Check` resets `last` to now instead of catching up.)
--
-- The client's prediction keeps REAL time. So every dropped fraction of a second is the
-- client running ahead of authority by that much, for good -- which reads as `errV ~ 0`
-- with `errD` growing, and that is the shape of MP beta defect (S)'s residue.
--
-- These counters exist because that sentence needs a number behind it before anything is
-- redesigned around it. `lost` is the honest one: seconds of sim time discarded.
--------------------------------------------------------------------------
ServerTrain.clock = { frames = 0, steps = 0, lost = 0, worst = 0, over = 0, since = 0,
                      idle = 0, arrears = 0 }

-- CARRY THE OVERRUN, DO NOT DISCARD IT (MP beta defect (X), 2026-08-22).
--
-- `frameDt` used to clamp a long frame to MAX_FRAME and throw the rest away, so every
-- server hitch was sim time the world never got back. Measured on the owner's testbed
-- during the judder chase: 58.8 sim steps per second against 60 -- **2 %** -- and the
-- arithmetic said where it went: NINE frames over the 0.25 s cap, losing ~0.27 s each,
-- which is the whole 2.4 s deficit over a 122 s run. Not a drift; nine discrete holes.
--
-- The client integrates WALL time, so every hole is the client running ahead of authority
-- for good: all 28 rollbacks of the clean in-seat measurement had the same sign (client
-- ahead, errD -3.1 to -4.5) while every prediction input matched to the digit and drift
-- between writes read 0.000. Nothing was diverging; the server was simply behind.
--
-- THIS IS THE THIRD TIME THIS PROJECT HAS MET A CLOCK THAT LOSES ITS REMAINDER: defect
-- (K)'s segment playback clock, defect (V)'s rollback bridge freezing the sim, and now the
-- sim clock itself. The shape is always the same -- a boundary where leftover time is
-- dropped instead of handed on -- and it is always invisible until something downstream
-- counts real seconds.
--
-- The anti-spiral guard MAX_FRAME exists for a real reason and is kept: it now caps the
-- sim a single frame may ADVANCE, rather than the time a frame may be WORTH. The arrears
-- live in the accumulator, bounded by CATCHUP_MAX, and drain over the following frames --
-- at 10 Hz a 0.4 s hitch is repaid within two of them.
--
-- IDLE_RESET is the other half, and it is the instrument's own bug: an empty dedicated
-- server runs at ~0 fps (measured: one frame in 204 seconds), so the first frame after
-- anybody joins is hundreds of seconds long. Counting that as a hitch put "worst frame
-- 278.96s, DISCARDED 280.42s" at the head of every report and made the number useless.
-- A gap that long is not a hitch, it is the server having had nothing to do: it resets
-- the clock instead of filling the accumulator.
local CATCHUP_MAX = 1.0    -- s: the most real time the sim may be in arrears
local IDLE_RESET  = 2.0    -- s: longer than this is idleness, not a hitch

local function frameDt()
    local ok, ms = pcall(function() return getTimestampMs() end)
    if not ok or not ms or ms <= 0 then return nil end
    lastWallMs = ms
    if lastFrameMs <= 0 then lastFrameMs = ms; return 0 end
    local raw = math.max(0, (ms - lastFrameMs) / 1000)
    lastFrameMs = ms
    local c = ServerTrain.clock
    if raw > IDLE_RESET then
        -- Idle, paused, or freshly joined: there is no sim to catch up on, and no arrears
        -- either. Leaving the accumulator standing across an idle stretch is what left
        -- `arrears now 0.093s` frozen in the log for eighteen hours after the last player
        -- left -- a debt owed to a world that was not running.
        c.idle = (c.idle or 0) + 1
        accumulator = 0
        return 0
    end
    c.frames = c.frames + 1
    if raw > c.worst then c.worst = raw end
    if raw > MAX_FRAME then c.over = c.over + 1 end
    return raw
end

--------------------------------------------------------------------------
-- clockReport(): what the sim clock is actually doing. RR.ServerTrain.clockReport()
-- from the server console, and printed by itself every CLOCK_LOG_TICKS while a train
-- is being driven -- because the man who can read the server log is not the man in the
-- cab, and this is the number that says whether his prediction is fighting a clock.
--------------------------------------------------------------------------
local CLOCK_LOG_TICKS = 60 * 20        -- ~20 s of sim

--------------------------------------------------------------------------
-- clockReset(): zero the sim-clock tallies so the NEXT run is measured on its own.
--
-- The same lesson as the client's resetCounters, met a second time and on the other
-- side of the wire: these counters ran for eighteen hours across an empty server and
-- reported "0.3 fps, 1.8 steps/s" -- an average over a world that was asleep for
-- nearly all of it, and meaningless as a reading of anything. An instrument that
-- cannot be zeroed cannot measure a run.
--
--   RR.ServerTrain.clockReset()
--------------------------------------------------------------------------
function ServerTrain.clockReset()
    local c = ServerTrain.clock
    c.frames, c.steps, c.lost, c.worst, c.over, c.idle = 0, 0, 0, 0, 0, 0
    c.since = lastWallMs or 0
    print("[Railroader] sim clock zeroed -- the next report measures from here.")
end

function ServerTrain.clockReport()
    local c = ServerTrain.clock
    local span = (c.since > 0 and lastWallMs > c.since) and (lastWallMs - c.since) / 1000 or 0
    -- `arrears` is how far behind the sim is RIGHT NOW: with defect (X) fixed a hitch
    -- shows up here for a frame or two and then drains, instead of vanishing into `lost`
    -- and never being made up. `lost` should now stay at 0 -- it counts only what
    -- CATCHUP_MAX itself refuses, i.e. a stall so long the sim gives up on catching up.
    -- `idle` counts the not-a-hitch gaps (an empty server runs at ~0 fps), which used to
    -- be reported as a 279-second "worst frame" at the head of every line.
    print(string.format(
        "[Railroader] sim clock: %d frames (%.1f fps -- the engine caps a dedicated"
        .. " server at 10 by design), %d sim steps (%.1f/s, want 60), frames over the"
        .. " %.2fs budget: %d, worst frame %.2fs, arrears now %.3fs, idle gaps %d,"
        .. " SIM TIME GIVEN UP ON %.2fs%s",
        c.frames, span > 0 and c.frames / span or 0,
        c.steps, span > 0 and c.steps / span or 0,
        MAX_FRAME, c.over, c.worst, accumulator, c.idle or 0, c.lost,
        span > 0 and string.format(" over %.0fs (%.2f%% of it)", span, 100 * c.lost / span) or ""))
    -- run 4 #12 item 5: snapshots NOT sent from the early steps of catch-up frames (a stall's worth)
    print(string.format("[Railroader] catch-up snapshots held back (stale, item 5): %.0f  [CATCHUP_FRESH_ONLY=%s]",
        ServerTrain.catchupSkipped or 0, tostring(ServerTrain.CATCHUP_FRESH_ONLY)))
    print(string.format("[Railroader] snapshots stamped behind the wall clock (ar, #12): %.0f, worst %.0f ms  [BACKLOG_WIRE=%s];"
        .. "  sim steps that wrote no engine object: %.0f  [WRITE_PER_FRAME=%s];  game/real this frame %.2f [PHYSICS_REALTIME=%s]",
        ServerTrain.backlogSent or 0, ServerTrain.backlogWorst or 0, tostring(ServerTrain.BACKLOG_WIRE),
        ServerTrain.writesSkipped or 0, tostring(ServerTrain.WRITE_PER_FRAME),
        ServerTrain._gamePerReal or 1, tostring(ServerTrain.PHYSICS_REALTIME)))
    -- ...and whose time the frames were (RR_Prof, 2026-09-28): printed and zeroed each time.
    if RR.Prof then RR.Prof.report() end
end

--------------------------------------------------------------------------
-- Fixed-step driver (doc §5.1): wall-clock accumulator stepping 1/60 s of sim,
-- each step carrying its share of the frame's game-time advance. Fallback
-- (doc §5.4): no wall clock -> one variable step per frame, exactly the old
-- behaviour (tick numbers then scale with server fps, everything else holds).
--
-- Why an accumulator: PZ's OnTick fires once per rendered frame at whatever fps
-- the server manages (30, 60, 20 under load). Physics must see a CONSTANT step
-- (1/60s) or the fixed 60Hz tick stamps the client interpolates on would drift.
-- The accumulator converts irregular real frames into whole sim steps; MAX_FRAME
-- caps a single frame so a 2s hitch cannot queue 120 backlog steps (spiral).
-- Each sim step carries gameDt = STEP_SEC * (game multiplier in seconds/real
-- second), so fuel/warm-up still advance at game pace even though motion is
-- capped by DT_MAX per step.
--------------------------------------------------------------------------
local function onFrame()
    if RR.Prof then RR.Prof.frame() end
    enforceRealtime()
    ServerTrain.cabLoadFrame()
    ServerTrain.keepUnitsFrame()
    local frame = frameDt()
    if frame and frame > 0 then
        -- The arrears, not a per-frame ceiling: what one frame may not spend, the next
        -- one does. CATCHUP_MAX bounds how far behind the sim may ever be, so a genuine
        -- multi-second stall still cannot queue hundreds of steps.
        accumulator = accumulator + frame
        if accumulator > CATCHUP_MAX then
            ServerTrain.clock.lost = ServerTrain.clock.lost + (accumulator - CATCHUP_MAX)
            accumulator = CATCHUP_MAX
        end
        local mult = 0.8
        pcall(function() mult = getGameTime():getMultiplier() end)
        -- gamePerReal: how many GAME seconds elapse per real second at the
        -- current multiplier (e.g. 40 at x40, 1 at 1x). Each 1/60 sim step then
        -- burns STEP_SEC * gamePerReal game-seconds.
        local gamePerReal = (frame > 1e-6) and (Drive.dtGame(mult) / frame) or 1
        if ServerTrain.clock.since == 0 then ServerTrain.clock.since = lastWallMs end
        -- MAX_FRAME is now a WORK budget: the most sim one frame may advance in a single
        -- pass. Whatever is left stays in the accumulator for the next frame instead of
        -- being dropped, which is the whole of defect (X).
        local budget = MAX_FRAME
        -- RUN 4 #12, item 5 (owner's choice A, 2026-10-22): how many steps this frame still has to run,
        -- so broadcastStates can tell a CATCH-UP frame's early steps (a stall old) from its last ones.
        local left = math.floor(math.min(accumulator, budget) / STEP_SEC + 1e-9)
        while accumulator >= STEP_SEC and budget >= STEP_SEC do
            local gameDt = STEP_SEC * gamePerReal
            ServerTrain.clock.steps = ServerTrain.clock.steps + 1
            budget = budget - STEP_SEC
            left = left - 1
            ServerTrain._stepsLeft = left
            -- what stays owed once this frame's remaining steps (this one included) have run: the
            -- packets of this frame leave at its end, so that is how old their sim is (`ar`, #12)
            ServerTrain._backlog = math.max(0, accumulator - STEP_SEC * (left + 1))
            -- THE PHYSICS STEP IS A REAL 1/60 s, NOT A SHARE OF THE FRAME'S GAME TIME (run 4 #12, 2026-10-22,
            -- the rollback trace: errD sat at -6..-8 tiles with errV 0 and the blend paying 4 tiles/s that
            -- never shrank it -- the server's MILEAGE advances slower than its own speed says). On a dedicated
            -- server getMultiplier() carries fpsMultiplier = 60 / averageFPS, where averageFPS is an
            -- exponential average that moves <= 1 per cycle (GameServer.java:1095-1099) -- so dtGame(mult) is
            -- ~1/avgFPS per FRAME whatever the frame's real length, and `gamePerReal` = that / frame is 0.3 on
            -- a 350 ms frame and 2 on a 50 ms one. The physics took STEP_SEC x gamePerReal per step: a long
            -- frame's fifteen steps covered a third of the ground they should have, the next short frames'
            -- steps covered double (capped at DT_MAX), and her position lagged real time by up to v x 0.25 s
            -- after every long frame and surged back -- the jerk, and most of the "lead" (AC) measured. The
            -- client predicts in REAL time, so the server's physics has to as well: STEP_SEC per step, exactly
            -- (a server cannot fast-forward while she moves, enforceRealtime). `gameDt` keeps the engine's
            -- game pace for what is billed in game time (fuel, warm-up, the battery, the stove).
            -- ServerTrain.PHYSICS_REALTIME = false -> the old share, for an A/B.
            local sim = ServerTrain.PHYSICS_REALTIME ~= false and STEP_SEC or math.min(gameDt, Drive.C.DT_MAX)
            ServerTrain._gamePerReal = gamePerReal
            stepOnce(sim, gameDt)
            accumulator = accumulator - STEP_SEC
            -- Only while somebody is aboard: an empty server sleeps and its numbers say
            -- nothing (measured: one frame in 204 seconds with nobody connected).
            if ServerTrain.ticks % CLOCK_LOG_TICKS == 0 then
                for _, e in ipairs(ServerTrain.active) do
                    if e.driver then ServerTrain.clockReport(); break end
                end
            end
        end
        -- (the loop always ends at left = 0, so a command's broadcast between frames is never held back)
        ServerTrain._backlog = accumulator      -- a packet sent between frames is this far behind
    else
        ServerTrain._backlog = 0
        ServerTrain._stepsLeft = nil
        -- No wall clock (dedicated-host edge): variable step per frame using
        -- the game-time-derived dt; sim tick count then follows server fps,
        -- which the client tolerates (it plays segments, not absolute ticks).
        local mult = 0.8
        pcall(function() mult = getGameTime():getMultiplier() end)
        stepOnce(Drive.dtSim(mult), Drive.dtGame(mult))
    end
end

local function near(player, e)
    local dx, dy = player:getX() - e.animal:getX(), player:getY() - e.animal:getY()
    return dx * dx + dy * dy <= CONTROL_RANGE * CONTROL_RANGE
end

-- AT THE TANK is the client menu's own rule (Refuel.standReach: REACH tiles from the
-- EDGE of the 4x2 tank, measured from where it was actually PLACED), plus SERVICE_SLACK
-- for the server's copy of the player, which trails his client by a packet -- and a
-- fill stopped by walking away is sent from the first step. It used to be 2 tiles from
-- the NW corner, which refused fills the menu had offered (2026-09-21, see RR_Refuel).
ServerTrain.SERVICE_SLACK = SERVICE_SLACK
local function nearStation(player, st)
    if ServerTrain.mapTankStands(st) == false then return false end   -- a smashed map tank holds nothing
    local saved = st.mdStand and worldData()[st.mdStand]
    local x, y
    if saved then x, y = saved.x, saved.y
    else
        x, y = stationPoint(st)
        if x then x, y = math.floor(x), math.floor(y) end
    end
    if not x then return false end
    local d = Refuel.standReach(player:getX(), player:getY(), x, y)
    return d <= Refuel.REACH + (ServerTrain.SERVICE_SLACK or 0)
end

local function atStation(e, st)
    local x, y
    if st.rail then x, y = st.rail.x, st.rail.y
    else
        local depot = RR.Spawn and RR.Spawn.DEPOT
        if depot and RR.Routes.exists(depot.routeId) then
            local p = Spline.sample(RR.Routes.get(depot.routeId), depot.distance)
            x, y = p.x, p.y
        end
    end
    if not (x and e and e.animal) then return false end
    local dx, dy = e.animal:getX() - x, e.animal:getY() - y
    local r = st.zone or 14
    return dx * dx + dy * dy <= r * r and math.abs(e.drive.v or 0) < 0.2
end

local function item(player, id)
    if not (player and id) then return nil end
    return player:getInventory():getItemById(tonumber(id))
end

-- REPAIR_REACH: how close a player must be to the DRAWN HULL to work on her, in the
-- same geometry the client's menu uses (RR_DieselFluidBridge.REACH_TILES = 2.0, i.e.
-- arm's length, measured from the box and not from the animal's centre).
--
-- The generic `near(player, e)` gate at the bottom of command() applies to every
-- train-bound command including this one -- CONTROL_RANGE 12 -- so repair was never
-- ungated, which is worth stating plainly because it was reported as ungated. What 12
-- is, though, is 12 tiles from the CENTRE of an 18-tile body: about three tiles clear
-- of the nose, and a good deal more abeam. That is the right number for the controls
-- (a driver is inside the hull) and the wrong one for a job done standing at the
-- plating. So repair gets the hull test on top, with two tiles of slack over the
-- client's own reach -- the client picked its target from `rec.lastPose` and the
-- server is testing against the pose it has simulated since, and a legitimate repair
-- must not fail on the difference.
local REPAIR_REACH = 4.0

local function nearHull(player, e, reach)
    if not (player and e and e.animal) then return false end
    local r = tonumber(reach) or REPAIR_REACH
    local px, py = player:getX(), player:getY()
    if e.pose and Body and Body.hullDistance then
        local d
        local ok = pcall(function() d = Body.hullDistance(e.pose, unitSize(e), px, py) end)
        if ok and d then return d <= r end
    end
    -- No pose yet (adopted this tick): fall back to centre distance less the hull
    -- half-length, which is what the client's own distTo does in the same situation.
    local dx, dy = e.animal:getX() - px, e.animal:getY() - py
    local d = math.sqrt(dx * dx + dy * dy)
    local half = 0
    if Body and Body.hullExtents then pcall(function() half = Body.hullExtents(size(e)) * 0.5 end) end
    return math.max(0, d - half) <= r
end

-- toolDesc(item, method): the descriptor RR_Repair.qualifies reads, built here the
-- SAME way the client builds it (RR_ServiceActions.toolDesc). Both ends resolve the
-- tag by NAME out of the method row, so neither can be looking at a different
-- constant from the other -- which is exactly how this arrived broken: the version we
-- inherited tested `ItemTag.Wrench` on the client (nil: the field is `WRENCH`) and
-- `getFullType() == "Base.Wrench"` on the server, so the client's tag branch was dead
-- and the two agreed by accident. hasTag takes the ENUM and nothing else.
local function toolDesc(invItem, methodId)
    if not invItem then return nil end
    local m = Repair and Repair.method(methodId)
    local d = { fullType = nil, tagged = false, broken = false, empty = false }
    pcall(function() d.fullType = invItem:getFullType() end)
    pcall(function() d.broken = invItem:isBroken() and true or false end)
    if m and m.tag and ItemTag and ItemTag[m.tag] and invItem.hasTag then
        pcall(function() d.tagged = invItem:hasTag(ItemTag[m.tag]) and true or false end)
    end
    if m and m.wears == "uses" then
        pcall(function()
            if invItem.isEmptyUses then d.empty = invItem:isEmptyUses() and true or false
            elseif invItem.getCurrentUsesFloat then d.empty = (invItem:getCurrentUsesFloat() or 0) <= 0 end
        end)
    end
    return d
end

-- chargeTool(item, wears): spend it the way its own kind of wear works. A worn-out
-- tool is NOT destroyed and that is vanilla's rule, not an omission: setCondition(0)
-- sets `broken` and plays the break sound (InventoryItem.java:2776-2783) and the item
-- stays in the bag, with every vanilla consumer filtering it by isBroken()
-- (ISVehicleMechanics.lua:10). RR_Repair.qualifies does the filtering here, so a
-- broken wrench simply stops being a wrench -- the menu greys and the server refuses
-- on the tool, instead of the five-minute bar ending in a rejection for ever.
-- A drainable is different: Use() spends one use and, on the last one, removes the
-- empty roll from the container itself (DrainableComboItem.java:362-374). The third
-- argument is `bNeedSync` -- on a server that is what sends the removal to the owner.
local function chargeTool(invItem, wears)
    if not invItem then return end
    if wears == "uses" then
        local ok = pcall(function() invItem:Use(false, false, true) end)
        if not ok then pcall(function() invItem:Use() end) end
    else
        pcall(function() invItem:setCondition(math.max(0, (invItem:getCondition() or 0) - 1)) end)
    end
end

local function fluidName(fc)
    local f = fc and fc:getPrimaryFluid()
    return f and f:getFluidTypeString() or nil
end

local function dieselFluid()
    return (Fluid and Fluid.Get and Fluid.Get(Diesel.FLUID)) or Diesel.FLUID
end

-- HOW MUCH OF THE HOSE ACTUALLY RAN (2026-08-23). `frac` is the client's own
-- getJobDelta() at the moment the action ended: 1 when it completed, the partial
-- reading when the player walked away or was interrupted. Absent -- an older client,
-- which only ever sent on completion -- reads as 1, which is exactly what that client
-- means. Every op below computes the FULL transfer from the server's own state first
-- and then scales BOTH sides of it through the one pure rule, so the fraction can
-- only ever reduce what a legitimate full action would have moved; a forged 5.0 buys
-- nothing that a plain completion would not have bought anyway.
local function fracOf(args)
    local f = tonumber(args and args.frac)
    if not f then return 1 end
    return math.max(0, math.min(1, f))
end

-- aboard(player) -> the record this player is sitting in, or nil.
--
-- SERVICING IS AN OUTSIDE JOB (defect (AQ), owner 2026-08-28). The rule, and
-- vanilla's own precedent for it, are written out once on the client at the menu
-- that offers the work (RR_DieselFluidBridge.onFillWorldContextMenu): a car's
-- occupant is offered neither Add Gas nor Siphon Gas nor Vehicle Mechanics, and our
-- driver was being offered all three because his reach to the hull he is sitting on
-- is zero and cannot fail.
--
-- Authority, not a second opinion -- exactly like `nearHull` two functions up. An
-- updated client will not send this command at all; this is what stops an old or a
-- forged one, and it costs a walk of a list that holds one train.
--
-- ANY locomotive, not this one, for the same reason vanilla writes `getVehicle()`
-- and not `getVehicle() == vehicle`. Driver and passenger alike: a man riding in
-- the second seat is no better placed to hold a hose than the one driving.
local function aboard(player)
    if not player then return nil end
    local id
    pcall(function() id = player:getOnlineID() end)
    if id == nil then return nil end
    for _, e in ipairs(ServerTrain.active) do
        if e.driver == id then return e end
        if e.passengers and e.passengers[id] ~= nil then return e end
    end
    return nil
end
-- (Task 3.F phase 7: RR_ServerShelter warms the server's copy of whoever this names -- a field, not a
-- main-chunk local: this file is near Kahlua's 199-local ceiling)
ServerTrain.aboardOf = aboard

-- THE OVERLOADED RIDER (RR_CabLoad's header). Two halves, both the server's in multiplayer:
-- the HEAVYLOAD damage event is answered through this binding, and the discomfort correction
-- is ticked once per ENGINE frame (not per sim step -- the engine steps the stat once a frame,
-- and the sim runs several steps in one) for every body the seat map holds.
local function seatedInCab(chr) return aboard(chr) ~= nil end
if RR.CabLoad then RR.CabLoad.bindSeated(seatedInCab) end

function ServerTrain.cabLoadFrame()
    local L = RR.CabLoad
    if not L then return end
    L.beginFrame()
    if #ServerTrain.active == 0 then return end
    local players = getOnlinePlayers()
    if not players then return end
    for i = 0, players:size() - 1 do
        local pl = players:get(i)
        if aboard(pl) then L.tick(pl) end
    end
end

-- NODE REPAIR PACE (REPAIR_DESIGN step 5). Every pass is a command, and with nothing between a
-- scripted client and the node repair but the flood bucket, twenty passes could arrive in a
-- second -- the time a pass costs is part of what it costs. DERIVED from the bar: maxTime units
-- are 1/48 of a real second (BaseAction advances them by GameTime.getMultiplier(), 1 on a
-- server that cannot fast-forward), the sim runs at 1/STEP_SEC. NODE_PACE is SLACK, as
-- RERAIL_PACE is -- two clocks, and a legitimate pass must never be refused for being a moment
-- early. Per worker (a helper is not held by his mate's clock). 0 = off, live.
ServerTrain.NODE_PACE = 0.5
local nodePaceAt = {}
local function nodePaceTicks(node)
    if (ServerTrain.NODE_PACE or 0) <= 0 then return 0 end
    local L = Repair and Repair.ladder(node)
    local realSec = ((L and L.maxTime) or 300) / 48
    return math.floor(realSec / STEP_SEC * ServerTrain.NODE_PACE)
end

local function service(player, e, args)
    -- Above every op, including the two that never name a locomotive (`depotCan`
    -- fills a can from a bulk tank): the refusal is about where the SURVIVOR is, and
    -- it is the same answer for all four.
    if aboard(player) then return false, "IGUI_RR_Reject_InCab" end
    -- and not from a car's deck either (owner, 2026-10-09)
    if ServerTrain.onDeck and ServerTrain.onDeck(player) then return false, "IGUI_RR_Reject_InCar" end
    local op = args.op
    local invItem = item(player, args.itemId)
    local fc = invItem and invItem:getFluidContainer()
    local frac = fracOf(args)
    if op == "pour" then
        if not (fc and Diesel.isDiesel(fluidName(fc))) then return false, "IGUI_RR_Reject_DieselCan" end
        local res = Diesel.pour(e.engine.fuel, Engine.C.FUEL_CAP, fc:getAmount())
        if res.addedUnits <= 0 then return false, "IGUI_RR_Reject_Transfer" end
        local units = Refuel.delivered(res.addedUnits, frac)
        if units <= 0 then return false, "IGUI_RR_Reject_Transfer" end
        local litres = res.drawnLitres * (units / res.addedUnits)
        fc:removeFluid(litres)
        e.engine.fuel = math.min(Engine.C.FUEL_CAP, (e.engine.fuel or 0) + units)
    elseif op == "siphon" then
        if not (fc and Diesel.acceptsFluid(fluidName(fc))) then return false, "IGUI_RR_Reject_EmptyContainer" end
        local res = Diesel.siphon(e.engine.fuel, fc:getAmount(), fc:getCapacity())
        if res.addedLitres <= 0 then return false, "IGUI_RR_Reject_Transfer" end
        local litres = Refuel.delivered(res.addedLitres, frac)
        if litres <= 0 then return false, "IGUI_RR_Reject_Transfer" end
        -- The units leaving her scale with the litres arriving, so the two ends of a
        -- half-pulled hose still balance.
        local drawn = ((e.engine.fuel or 0) - res.newFuel) * (litres / res.addedLitres)
        fc:addFluid(dieselFluid(), litres)
        e.engine.fuel = math.max(0, (e.engine.fuel or 0) - drawn)
    elseif op == "depot" or op == "depotCan" then
        local st = station(args.station)
        if not (st and nearStation(player, st)) then return false, "IGUI_RR_Reject_TankTooFar" end
        -- no power, no pump -- vanilla's rule for a fuel pump (RR_TankPower). Above the
        -- loco test: a dead pump is the answer whoever is parked where.
        placeStation(st)
        if not stationPowered(st) then return false, "IGUI_RR_DepotNoPower" end
        if op == "depot" and not atStation(e, st) then return false, "IGUI_RR_Reject_LocoNotAtTank" end
        local r = reserve(st)
        if op == "depot" then
            local full = Refuel.fillAmount(e.engine.fuel, Engine.C.FUEL_CAP, r)
            if full <= 0 then return false, "IGUI_RR_Reject_Transfer" end
            local amount = Refuel.delivered(full, frac)
            if amount <= 0 then return false, "IGUI_RR_Reject_Transfer" end
            e.engine.fuel = e.engine.fuel + amount; setReserve(st, r - amount)
        else
            if not (fc and Diesel.acceptsFluid(fluidName(fc))) then return false, "IGUI_RR_Reject_EmptyContainer" end
            local res = Diesel.siphon(r, fc:getAmount(), fc:getCapacity())
            if res.addedLitres <= 0 then return false, "IGUI_RR_Reject_Transfer" end
            local litres = Refuel.delivered(res.addedLitres, frac)
            if litres <= 0 then return false, "IGUI_RR_Reject_Transfer" end
            local drawn = (r - res.newFuel) * (litres / res.addedLitres)
            fc:addFluid(dieselFluid(), litres); setReserve(st, math.max(0, r - drawn))
        end
    elseif op == "repair" then
        -- M6. Every rule is in the pure RR_Repair, which is the SAME file the client's
        -- menu greys on and its timed action runs -- what the server adds here is
        -- authority (its own condition, its own copy of the item, its own reach test),
        -- not a second rulebook. `method` is "wrench" or "tape"; an absent one means an
        -- older client and reads as the wrench, which is what the op used to be.
        local method = tostring(args.method or "wrench")
        local m = Repair and Repair.method(method)
        if not m then return false, "IGUI_RR_Reject_Unknown" end
        -- THE M6 WRENCH IS RETIRED (REPAIR_DESIGN step 5): the engine is repaired by op =
        -- "node", on the Mechanics ladder, with engine parts. A client still sending the old
        -- wrench -- an old build, or a forged command -- would skip the skill and the material
        -- entirely, so it is refused out loud rather than honoured. The TAPE stays here.
        if m.id == "wrench" then return false, "IGUI_RR_RepairNotPossible" end
        -- Reach: see REPAIR_REACH. The generic near() at the command dispatcher already
        -- holds this to CONTROL_RANGE 12; this is the hull-relative arm's length the
        -- client's own menu uses, so a forged command cannot service her from across
        -- the yard.
        if not nearHull(player, e) then return false, "IGUI_RR_Reject_LocoTooFar" end
        -- the tape is the ENGINE's alone (REPAIR_DESIGN §4), as in singleplayer
        local plan = Repair.plan(m, e.engine.condition or 0, toolDesc(invItem, m))
        if not plan.ok then return false, plan.reason end
        e.engine.condition = plan.to
        chargeTool(invItem, plan.wears)
        -- Visible confirmation for the clicker (the state broadcast alone is easy to
        -- miss): a green halo so the menu never reads as a no-op. `method` rides along
        -- so the halo can say which of the two he just did.
        sendServerCommand(player, "RailroaderMP", "serviced",
            { id = e and e.id, condition = e.engine.condition, method = m.id })
    elseif op == "node" then
        -- REPAIR_DESIGN step 5: the node repair's AUTHORITY. The client names only the node;
        -- the server reads this player's OWN skills and bag (RR_RepairKit, the same code the
        -- singleplayer bar runs), rolls, spends the material and the tool whatever the roll
        -- says (D6), writes the node and pays the XP -- addXp reaches a player only from here.
        -- Nothing the client computed is believed. A car does not exist on a server yet.
        local node = tostring(args.node or "")
        local L = Repair and Repair.ladder(node)
        if not (L and RR.RepairKit and e and e.engine) then return false, "IGUI_RR_Reject_Unknown" end
        if not nearHull(player, e) then return false, "IGUI_RR_Reject_LocoTooFar" end
        local pid = tostring(player:getOnlineID())
        local last = nodePaceAt[pid]
        if last and ServerTrain.ticks - last < nodePaceTicks(node) then
            return false, "IGUI_RR_RepairNotPossible"
        end
        local cur = (node == Repair.NODE_FRAME) and (tonumber(e.engine.frame) or 1) or (tonumber(e.engine.condition) or 0)
        local roll = ZombRandFloat(0, 1)
        local out, _, why = RR.RepairKit.pass(player, node, cur, roll)
        if not out then
            if why == "sound" then return false, L.soundKey end
            return false, "IGUI_RR_RepairNotPossible"
        end
        nodePaceAt[pid] = ServerTrain.ticks
        if out.success then
            if node == Repair.NODE_FRAME then e.engine.frame = out.to else e.engine.condition = out.to end
        end
        print(string.format("[Railroader] node repair on %s by %s (%s): roll %.3f vs fail %.2f -> %s, %.3f -> %.3f",
            tostring(e.id), tostring(pid), node, roll, out.p or 0, out.success and "OK" or "FAILED", out.from or 0, out.to or 0))
        sendServerCommand(player, "RailroaderMP", "nodeRepaired",
            { id = e.id, node = node, success = out.success and true or false, to = out.to })
    else
        return false, "IGUI_RR_Reject_Unknown"
    end
    if invItem then pcall(function() invItem:syncItemFields() end) end
    if e then save(e) end
    return true
end

-- Long-running dedicated servers must not drown in per-action log spam: the
-- first occurrence of a repeatable event is logged, repeats are silenced for
-- LOG_THROTTLE_TICKS sim ticks (~10s). Support can still grep the stable key,
-- but a scripted client (or a lever-happy driver) cannot grow the log
-- unboundedly.
local LOG_THROTTLE_TICKS = 600
local logThrottles = {}
local function throttledLog(key, msg)
    local last = logThrottles[key]
    if last and ServerTrain.ticks - last < LOG_THROTTLE_TICKS then return end
    logThrottles[key] = ServerTrain.ticks
    print(msg)
end

--========================================================================
-- TASK 2.M SLICE 2 -- THE SERVER'S HALF OF PUTTING A WRECK BACK ON THE RAILS.
--
-- WHAT IS HERE AND WHAT IS DELIBERATELY NOT. Every number, every order and every refusal
-- comes out of the pure RR_Rerail -- the SAME file the client's menu greys on and its
-- timed action runs. This adds authority and nothing else: its own copy of the job, its
-- own search for the kit, its own dice. THE ADAPTER DUPLICATES, THE RULE DOES NOT, for
-- the sixth time in this project (RR_Calib, RR_Wreck.derailPose, RR_Engine.startAdvance,
-- RR_API, RR_MPRules.mayRerail) -- and RR_Repair's header records what getting it wrong
-- costs: the two ends disagreeing about what a wrench is, the option offered, the bar run
-- for five minutes and the refusal arriving at the end of it.
--
-- The client keeps the bar, the animation, the endurance, the metabolism and the sound.
-- All of that is cosmetic and none of it is asked about here.
--========================================================================

-- rerailWorker(player, e) -> { pro, licensed, strength } -- who is doing the work, out of
-- the server's own copy of the character. `pro` is a SEPARATE question from `licensed`,
-- exactly as in RR_Engine and for the same reason: a book must never be able to buy the
-- professional's edge.
local function rerailWorker(player, e)
    local w = { pro = false, licensed = false, strength = 0 }
    if not player then return w end
    pcall(function()
        w.licensed = RR.Permit.mayOperate(player, e and e.model) and true or false
        w.pro      = RR.Permit.isPro(player) and true or false
    end)
    pcall(function() w.strength = player:getPerkLevel(Perks.Strength) or 0 end)
    return w
end

-- claimedItem(player, id) -> the InventoryItem with this id, IF the server can find it
-- within reach of this player, else nil.
--
-- THIS IS THE RE-MEASUREMENT, and it is the whole of the owner's 2026-09-04 decision.
-- The client names items by id because it has a UI list a dedicated server cannot have;
-- what it does NOT get to say is where they are or how many there were. So nothing here
-- reads a coordinate out of the claim -- there are none on the wire -- and the search box
-- is Rerail.reachOffsets(), i.e. vanilla's own 3x3 (ISInventoryPage:refreshBackpacks'
-- `for dy=-1,1 do for dx=-1,1`), stated once in the pure module and read by the client as
-- a filter and by this as the ground to walk.
--
-- HIS OWN INVENTORY FIRST, recursively (getItemById descends into bags,
-- ItemContainer.java:3343) -- the same order the client's own scan uses, so the six
-- spikes come out of his pocket before they come out of anybody else's crate.
--
-- Then, per square: the GROUND (getWorldObjects, the IsoWorldInventoryObjects vanilla's
-- own floor list is built from) and then every container standing on it. Both are what
-- refreshBackpacks walks, so a tool the player could see in his loot window is one this
-- finds, and a tool he could not see is one it does not.
local function claimedItem(player, id)
    if not (player and id) then return nil end
    id = tonumber(id)
    if not id then return nil end
    local found
    pcall(function() found = player:getInventory():getItemById(id) end)
    if found then return found end
    local px, py, pz = 0, 0, 0
    pcall(function() px, py, pz = player:getX(), player:getY(), player:getZ() end)
    px, py, pz = math.floor(px), math.floor(py), math.floor(pz or 0)
    for _, off in ipairs(Rerail.reachOffsets()) do
        local sq
        pcall(function() sq = getSquare(px + off.dx, py + off.dy, pz) end)
        if sq then
            pcall(function()
                local wobs = sq:getWorldObjects()
                for i = 0, (wobs and wobs:size() or 0) - 1 do
                    local wo = wobs:get(i)
                    local it = wo and wo:getItem()
                    if it and it:getID() == id then found = it; return end
                end
            end)
            if found then return found end
            pcall(function()
                local objs = sq:getObjects()
                for i = 0, (objs and objs:size() or 0) - 1 do
                    local o = objs:get(i)
                    local c = o and o:getContainer()
                    if c then
                        local it = c:getItemById(id)
                        if it then found = it; return end
                    end
                end
            end)
            if found then return found end
        end
    end
    return nil
end

-- itemIsTool(it, toolId): THE TOOL IS RE-DERIVED FROM THE ITEM, never taken from the row.
-- A client that labelled a pebble `jack` would otherwise have handed itself the kit; the
-- row's `t` is a HINT about which tool to check, and the check is the pure rule's own type
-- and tag list -- tag OR type, never tag instead of type, which is RR_Repair's rule and
-- what the client's own scan does.
local function itemIsTool(it, toolId)
    local t = Rerail.TOOLS[toolId]
    if not (it and t) then return false end
    local ft
    pcall(function() ft = it:getFullType() end)
    for _, want in ipairs(t.types or {}) do
        if ft == want then return true end
    end
    if t.tag and ItemTag and ItemTag[t.tag] and it.hasTag then
        local tagged = false
        pcall(function() tagged = it:hasTag(ItemTag[t.tag]) and true or false end)
        if tagged then return true end
    end
    return false
end

-- verifyClaim(player, rows) -> the verified rows, and the resolved items by id.
--
-- ONE ROW PER ITEM THE CLIENT NAMED, kept in the list with `ok = false` when the server
-- could not find it -- Rerail.tally skips those, and keeping them is what lets a log line
-- say "he claimed six spikes and I found four", which is a diagnosis where "he is short of
-- spikes" is not.
local function verifyClaim(player, rows)
    local out, items, seen = {}, {}, {}
    for _, row in ipairs(type(rows) == "table" and rows or {}) do
        local toolId = row and tostring(row.t or "")
        local id     = row and tonumber(row.i)
        if Rerail.TOOLS[toolId] and id and not seen[id] then
            seen[id] = true
            local it = claimedItem(player, id)
            if it and itemIsTool(it, toolId) then
                items[id] = it
                out[#out + 1] = { t = toolId, i = id }
            else
                out[#out + 1] = { t = toolId, i = id, ok = false }
            end
        end
    end
    return out, items
end

-- takeItem(item): destroy one, wherever the server found it. VANILLA'S OWN SEQUENCE,
-- copied from `buildUtil.consumeMaterial` (server/BuildingObjects/ISBuildUtil.lua), which
-- is the one place in the shipped Lua that spends materials off the ground AND out of a
-- crate on a server:
--     ground     worldObj:getSquare():transmitRemoveItemFromSquare(worldObj)
--     container  container:Remove(item)  +  sendRemoveItemFromContainer(container, item)
--
-- THE GROUND CASE IS TESTED FIRST, exactly as the client's `consume` tests it first and
-- for the same silent reason: a floor item answers getContainer() with a synthetic list,
-- so the container branch would swallow it and leave the object lying on the square.
--
-- THE CONTAINER IS CAPTURED BEFORE THE REMOVE, AND VANILLA'S OWN LINE DOES NOT.
-- ISBuildUtil writes `item:getContainer():Remove(item)` and then
-- `sendRemoveItemFromContainer(item:getContainer(), item)` -- and ItemContainer.Remove
-- sets `item.container = null` (ItemContainer.java:2042), so the second call is handed a
-- NIL container and the removal reaches nobody's screen. Verified in the decompile rather
-- than assumed; do not "harmonise" this back to vanilla's spelling.
--
-- Both calls are server-safe by construction: transmitRemoveItemFromSquare routes to
-- GameServer.RemoveItemFromMap, which broadcasts AND removes it locally
-- (GameServer.java:3060-3068), and sendRemoveItemFromContainer is a real Lua global
-- (@LuaMethod, LuaManager.java:12343) that branches on the process itself.
local function takeItem(it)
    if not it then return false end
    local wi
    pcall(function() wi = it:getWorldItem() end)
    if wi then
        local done = false
        pcall(function()
            local sq = wi:getSquare()
            if sq then sq:transmitRemoveItemFromSquare(wi); done = true end
        end)
        return done
    end
    local c
    pcall(function() c = it:getContainer() end)
    if not c then return false end
    pcall(function() c:Remove(it) end)
    pcall(function() sendRemoveItemFromContainer(c, it) end)
    return true
end

-- spendClaimed(items, verified, ids): the ONE consumable, taken from the very items the
-- pass was authorised with. In the client's own order, so his spikes go before anybody
-- else's -- the claim rows arrive in the order his scan found them, and his own inventory
-- is first in that scan by construction.
local function spendClaimed(items, verified, ids)
    local taken = 0
    for _, toolId in ipairs(ids or {}) do
        local t = Rerail.TOOLS[toolId]
        local want = (t and t.qty) or 0
        for _, row in ipairs(verified) do
            if want <= 0 then break end
            if row.t == toolId and row.ok ~= false and items[row.i] then
                if takeItem(items[row.i]) then
                    taken = taken + 1
                    want  = want - 1
                    items[row.i] = nil
                end
            end
        end
    end
    return taken
end

-- rerailPaceTicks(stage, strength): how long this worker must wait before his next pass
-- on this locomotive counts.
--
-- WHY IT EXISTS, AND IT IS NOT A BALANCE NUMBER. Every pass is a command, and the only
-- thing between a scripted client and a locomotive back on the rails in one second was
-- the shared flood bucket (RATE_LIMIT 40/s) -- twenty-three passes in well under a
-- second. It matters MORE today than it did yesterday, because slice 2 takes the free
-- back door away from ordinary players: the procedure IS the recovery now, so the
-- procedure has to be worth something.
--
-- DERIVED, NEVER WRITTEN DOWN. One pass is Rerail.passMinutes GAME minutes; a game day is
-- 1440 game minutes and getMinutesPerDay() REAL ones, so a pass is
-- passMinutes * mpd / 1440 real minutes, and the sim runs at 1/STEP_SEC ticks a second.
-- RERAIL_PACE is the only slack and it is SLACK rather than a rule: the client's bar and
-- the server's tick are two clocks, and a legitimate pass must never be refused for
-- arriving a moment early. 0 turns the check off, live, for an A/B.
ServerTrain.RERAIL_PACE = 0.5
local function rerailPaceTicks(stage, strength)
    if (ServerTrain.RERAIL_PACE or 0) <= 0 then return 0 end
    local mpd = 90
    pcall(function() mpd = getGameTime():getMinutesPerDay() or 90 end)
    if not (mpd and mpd > 0) then mpd = 90 end
    -- `true` = THIS IS A MULTIPLAYER WORLD, stated by hand rather than read off a flag.
    -- Every line in this file is already proven to be a dedicated server by the guard on
    -- its first page (`if isClient() or not isServer() then return end`), so the mode is
    -- not in doubt here and a shared flag that some other file forgot to set could only
    -- ever make it wrong. The client says its own mode the same way (RR_RerailActions
    -- .Work.worldTiming); the FACTOR itself has one definition, in Rerail.timeFactor.
    --
    -- IT MUST AGREE WITH THE CLIENT'S BAR OR THIS GATE REFUSES LEGITIMATE WORK, which is
    -- exactly what defect (R) looked like for an evening. Both ends read
    -- Rerail.passMinutes; the suite pins that this call passes `true` and that the client
    -- sets its world before sizing a bar.
    local realSec = Rerail.passMinutes(stage, strength, true) * mpd * 60 / 1440
    return math.floor(realSec / STEP_SEC * ServerTrain.RERAIL_PACE)
end

-- THE CREW ON A WRECK (run 4 #15, owner 2026-10-21). RR_Rerail.crewBusy is the rule; this is the
-- server's memory of who banked a pass on which wreck and when (`holder._crewLog`, the locomotive's
-- record or a car's unit), and the wire's copy of it (`holder.rerailCrew`: her snapshot's `jc`, a
-- car's `j.k`) so a client can grey its menu with the same reason before it asks. A man stays on
-- the crew for crewWindowSec of his phase -- one and a half of its longest pass -- so the window is
-- derived from passMinutes like the pace above. Fields, not locals (the -debug main-chunk budget).
ServerTrain.CREW = true            -- live: false = no crew limit (slice 2: anybody may help)
ServerTrain.crewHolders = {}       -- holder -> rec, while its log has entries
ServerTrain.crewScratch = {}
ServerTrain.crewRefused = 0
function ServerTrain.crewTicks(stage)
    local mpd = 90
    pcall(function() mpd = getGameTime():getMinutesPerDay() or 90 end)
    return math.ceil(Rerail.crewWindowSec(stage, mpd, true) / STEP_SEC)
end
function ServerTrain.crewOf(holder)
    return Rerail.crewActive(holder and holder._crewLog, ServerTrain.ticks, ServerTrain.crewScratch)
end
-- crewBusyFor(holder, job, player, inCab) -> the refusal key, or nil
function ServerTrain.crewBusyFor(holder, job, player, inCab)
    if not ServerTrain.CREW then return nil end
    local oid
    pcall(function() oid = player:getOnlineID() end)
    return Rerail.crewBusy(job, ServerTrain.crewOf(holder), oid, inCab)
end
-- crewNote(rec, holder, player, stage, inCab): he banked a pass on this wreck
function ServerTrain.crewNote(rec, holder, player, stage, inCab)
    local oid
    pcall(function() oid = player:getOnlineID() end)
    if oid == nil or not holder then return end
    holder._crewLog = holder._crewLog or {}
    Rerail.crewNote(holder._crewLog, oid, ServerTrain.ticks, ServerTrain.ticks + ServerTrain.crewTicks(stage),
                    stage, inCab)
    ServerTrain.crewHolders[holder] = rec
    ServerTrain.crewRefresh(rec, holder)
end
-- crewRefresh(rec, holder): the wire's copy follows the log; a CAR's change is sent at once (the
-- locomotive's `jc` rides her next snapshot, which compares it like every change-only field)
function ServerTrain.crewRefresh(rec, holder)
    local enc = Rerail.crewEncode(ServerTrain.crewOf(holder))
    if enc ~= holder.rerailCrew then
        holder.rerailCrew = enc
        if rec and holder ~= rec then
            if rec.isCut then CutSys.cutChanged(rec) else ServerTrain.sendUnit(rec, holder) end
        end
    end
    if enc == nil then ServerTrain.crewHolders[holder] = nil end
end
-- crewSweep(): a man who walked away leaves the crew without banking anything, so the copies on
-- the wire are re-read once a second
function ServerTrain.crewSweep()
    for holder, rec in pairs(ServerTrain.crewHolders) do ServerTrain.crewRefresh(rec, holder) end
end

-- spotterFor(e, worker) -> is somebody standing at the hull watching the wheel.
--
-- The ground role's own admission test, asked of everybody else: another player, not
-- aboard, within working reach of her. "Who may help" and "whose presence counts" are one
-- question with one answer, so they cannot drift apart into two.
--
-- NOT PERSISTED AND NOT ON THE WIRE, deliberately: the bonus is for eyes on the wheel AT
-- THE MOMENT OF THE PULL, so both ends answer it from what they can already see and the
-- client's tooltip cannot quote odds the server's roll did not use.
local function spotterFor(e, worker)
    local found = false
    pcall(function()
        local list = getOnlinePlayers()
        for i = 0, (list and list:size() or 0) - 1 do
            local p = list:get(i)
            if p and p ~= worker and aboard(p) ~= e and nearHull(p, e) then
                found = true
                return
            end
        end
    end)
    return found
end

-- serviceRerail(player, e, args) -> ok, reasonKey. ONE PASS, ASKED FOR AND RE-CHECKED.
local function serviceRerail(player, e, args)
    if not (Rerail and e and player) then return false, "IGUI_RR_Reject_Unknown" end
    local onlineId = player:getOnlineID()
    local w   = rerailWorker(player, e)
    local job = e.job or Rerail.readJob(e.animal and e.animal:getModData())
    e.job = job

    -- THE PHASE HAS TO AGREE, AND THE PASS NUMBER DELIBERATELY DOES NOT (owner's decision,
    -- 2026-09-04: a second player makes the work go faster). A pass of the skid is a pass
    -- of the skid whoever else banked one a second ago, so checking the pass INDEX would
    -- make the helper's forty seconds a rejection every time two bars crossed a boundary
    -- together -- the opposite of the help that was asked for. The PHASE must agree,
    -- because a pass banked against a phase the job has left is work credited to a job
    -- that has moved on, which is exactly what a failed attempt does to it.
    local stage = tonumber(args and args.stage)
    if stage and stage ~= job.stage then
        return false, "IGUI_RR_Rerail_Reject_PhaseMoved"
    end

    -- ...and no faster than the work takes. See rerailPaceTicks.
    e._rerailPace = e._rerailPace or {}
    local due = e._rerailPace[onlineId]
    if due and ServerTrain.ticks < due then
        throttledLog("rerailpace:" .. tostring(onlineId) .. ":" .. tostring(e.id),
            string.format("[Railroader] rerail: %s banked a pass on %s %d ticks early -- refused.",
                tostring(player:getUsername()), tostring(e.id), due - ServerTrain.ticks))
        return false, "IGUI_RR_Rerail_Reject_TooSoon"
    end

    -- WHO IS ACTUALLY DOING THIS PHASE. For the four working phases it is the man who sent
    -- the packet; for the PULL it is the man in the seat, whoever committed the pass.
    --
    -- THAT DISTINCTION IS NOT ONLY ABOUT THE DICE. `Rerail.stagePasses` and `advance` read
    -- `pro` too -- a Railroader's pull is ONE pass and a self-taught driver's is two, which
    -- is his only time saving in the whole job -- so with two men of different
    -- qualifications on the pull the LENGTH of the phase would depend on which of them
    -- happened to close a pass. Found by driving it (2026-09-06).
    local driver   = playerById(e.driver)
    local dPro     = driver and rerailWorker(driver, e).pro or w.pro
    local stageRow = Rerail.stage(job.stage)
    local phasePro = (stageRow and stageRow.inCab) and dPro or w.pro

    -- THE KIT, RE-MEASURED. Nothing the client concluded is used -- only the ids it named.
    local verified, items = verifyClaim(player, args and args.rows)
    local have = Rerail.tally(verified)

    -- ...and then the ONE ordered list of refusals, shared with the client's menu, its
    -- tooltip and its every-frame isValid. `busy` is nil: help is the rule, and RR_Rerail's
    -- header argues it. The SEAT is in that list per phase -- the four working phases refuse
    -- it (defect (AQ)) and the pull requires it -- which is why this op is dispatched ABOVE
    -- `service`'s blanket "servicing is an outside job" line instead of under it.
    local ctx = {
        derailed = e.derailed == true,
        reach    = nearHull(player, e),
        have     = have,
        licensed = w.licensed,
        inCab    = aboard(player) == e,
        -- ...and whether ANYBODY is in her seat, which is the other half of the pull's two
        -- roles (2026-09-06): the man on the ground needs no licence of his own, but he
        -- needs an engineer, because a signalman without one is waving at an empty cab --
        -- and without this clause an unlicensed player could work the whole pull from the
        -- ballast and the licence would gate nothing at all.
        driverAboard = e.driver ~= nil,
        engineOn = (e.engine and e.engine.running) == true,
        pro      = w.pro,
    }
    -- run 4 #15: the crew on her is bounded -- three on a working phase, the cab and ONE on the pull
    ctx.busy = ServerTrain.crewBusyFor(e, job, player, ctx.inCab)
    local why = Rerail.refusal(job, ctx)
    if why then
        if why == ctx.busy then
            ServerTrain.crewRefused = ServerTrain.crewRefused + 1
            throttledLog("rerailcrew:" .. tostring(onlineId) .. ":" .. tostring(e.id),
                string.format("[Railroader] rerail: %s refused on %s -- %s (crew %s)", tostring(player:getUsername()),
                    tostring(e.id), why, tostring(Rerail.crewEncode(ServerTrain.crewOf(e)))))
        end
        return false, why
    end

    -- ACCEPTED. Everything from here is the same calls the singleplayer path makes, in the
    -- same order and out of the same module.
    local spendIds  = Rerail.consumesOnPass(job, phasePro)
    local after, ev = Rerail.advance(job, phasePro)
    e.job = after
    if spendIds then
        local taken = spendClaimed(items, verified, spendIds)
        print(string.format("[Railroader] rerail: %s drove %d spike(s) into %s.",
              tostring(player:getUsername()), taken, tostring(e.id)))
    end
    e._rerailPace[onlineId] = ServerTrain.ticks + rerailPaceTicks(job.stage, w.strength)
    ServerTrain.crewNote(e, e, player, job.stage, ctx.inCab)          -- run 4 #15
    -- `w` still answers the pace and the XP: those are about the man who did the work.
    -- Strength XP is the WORKER'S and is paid where he is: `addXp` routes through
    -- GameServer.addXp here, which is the same global the client's own bankTo calls.
    local xp = Rerail.strengthXp(job.stage)
    if xp > 0 then pcall(function() addXp(player, Perks.Strength, xp) end) end

    if ev ~= "roll" then
        save(e)
        return true
    end

    -- THE ATTEMPT RESOLVES, AND THE DICE ARE THE SERVER'S -- the engine-start precedent
    -- (defect (Q)). The roll happens where the state is; the ARITHMETIC goes BOTH ways,
    -- because the man who spent four hours of game time is on a client and an answer only
    -- the host can read is an answer the reporter cannot attach to his report. One pure
    -- formatter, both ends (Rerail.attemptLine).
    local a, b = 1, 1
    pcall(function() a = ZombRandFloat(0, 1); b = ZombRandFloat(0, 1) end)
    local kit = { frogs = have.frog or 0 }

    -- ROLL B IS THE MAN AT THE CONTROLLER, NOT THE MAN WHO SENT THIS PACKET, and getting
    -- that wrong is the defect the ground role would otherwise have introduced
    -- (2026-09-06). B is the engineer's craft -- 114 t eased up a ramp without slipping --
    -- and with two workers on the pull the last pass is as likely to be committed by the
    -- SPOTTER as by the driver. Reading `w.pro` here would put the GROUNDMAN's profession
    -- on the throttle, both ways round: a professional in the cab with a self-taught mate
    -- outside loses B from 1.00 to 0.90 on a pull he actually made, and a Railroader
    -- standing in the ballast hands 1.00 to a self-taught driver who did not earn it.
    --
    -- So B reads the DRIVER. `w` still answers roll A (the setup) and the pace, which are
    -- about the man who did the work.
    -- `driver` and `dPro` are resolved once, above the refusal -- see there for why the
    -- phase's own length depends on them too.
    local helped = spotterFor(e, driver or player)
    local f   = Rerail.attemptFacts(a, b, kit, w.strength, dPro, after, helped)
    print(Rerail.attemptLine(f) .. string.format("  [loco %s, worked by %s, driver %s%s]",
          tostring(e.id), tostring(player:getUsername()),
          tostring(driver and driver:getUsername() or "nobody"),
          helped and ", spotted" or ""))
    sendServerCommand(player, "RailroaderMP", "rerailwork", {
        id = e.id, a = f.a, ca = f.chanceA, b = f.b, cb = f.chanceB,
        verdict = f.verdict, fails = f.fails, cost = f.cost,
    })
    if f.verdict == "ok" then
        e._liftProc = true    -- run 4 #17
        rerail(e)             -- ...which VOIDS the job and broadcasts a full state
        return true
    end
    e.job = Rerail.applyFail(after, f.verdict, w.pro)
    save(e)
    return true
end

--========================================================================
-- STEP 4f (ROLLING_STOCK_DESIGN part X: F1, F2, F3, F5) -- A CAR IS INSPECTED, WELDED AND
-- RE-RAILED ON A SERVER, BY SINGLEPLAYER'S RULES AND NO COPY OF THEM.
--
-- The car is addressed by ITS ANIMAL ID (`car`), never by her id: a car of a standing cut has no
-- locomotive, and a car of a long train stands up to 85 tiles from her centre, where the generic
-- `near()` gate (12 tiles from HER) would refuse every command (audit A7). So the commands are
-- answered ABOVE that gate and the reach is measured to THE CAR'S OWN HULL, as singleplayer's
-- menu and bar measure it.
--
-- Every rule is the shared one: the weld is RR_RepairKit.pass (the man, the bag, the roll, the
-- spend, the XP) and RR_Train.repair (the one writer of a car's condition); the re-railing is
-- RR_Rerail -- `kind = "car"` (18 passes, the smaller lift and skid), `refusal` with the car's
-- context (NeedLoco -> LocoDerailed -> the licence for HER model -> NoConsist), `advance`,
-- `attemptFacts`, `applyFail` -- and a successful pull is RR_Train.rerailUnit. What is here is
-- the server's authority: its own copy of the job, its own search for the kit, its own dice.
--
-- THE JOB IS THE CAR'S, in singleplayer's three keys on the CAR's animal (RR_Rerail.writeJob), and
-- on the unit as `u.job`; it rides to every client as `j` in the unit's wire entry (RR_Consist
-- .wireState) -- in the full packet, in `consist`, in `cut`, and in the `unit` event on a change.
-- ServerTrain.setCarJob is its one writer.
--========================================================================

-- carJobBind(u): the job meets the car's body -- read once on the first bind, or written if a pass
-- was banked while the body was away (carState calls it on every bind).
function ServerTrain.carJobBind(u)
    if not (u and u.animal and Rerail) then return end
    if u._jobDirty then
        u._jobDirty = nil
        ServerTrain.writeCarJob(u)
    elseif not u._jobRead then
        u._jobRead = true
        local md
        pcall(function() md = u.animal:getModData() end)
        local j = Rerail.readJob(md)
        if Rerail.started(j) then j.kind = "car"; u.job = j else u.job = nil end
    end
end

-- writeCarJob(u): the unit's job onto its animal's save (or cleared off it); an unbound body is
-- written the moment it binds.
function ServerTrain.writeCarJob(u)
    if not u.animal then u._jobDirty = true; return end
    pcall(function()
        local md = u.animal:getModData()
        if u.job and Rerail.started(u.job) then Rerail.writeJob(md, u.job) else Rerail.clearJob(md) end
    end)
end

-- setCarJob(rec, u, job): THE ONE WRITER of a car's job here -- the unit, the save, and the wire
-- (a train's car by the `unit` event, a cut's by its own `cut` packet). `rec` nil = no event (the
-- caller sends one for the lot).
function ServerTrain.setCarJob(rec, u, job)
    u._jobRead = true
    if job and Rerail.started(job) then
        local j = Rerail.normalise(job)
        j.kind = "car"
        u.job = j
    else
        u.job = nil
        u._crewLog, u.rerailCrew = nil, nil     -- run 4 #15: the job is over, and so is its crew
    end
    ServerTrain.writeCarJob(u)
    if rec then
        if rec.isCut then CutSys.cutChanged(rec) else ServerTrain.sendUnit(rec, u) end
    end
end

-- jobDump(u) -> " job=phase s pass p fails f (save: ...)" for /rrdump, or "" for a car nobody works on.
-- The SAVE beside the RECORD, as her own job line does: the defect class is the two disagreeing.
function ServerTrain.jobDump(u)
    local md
    if u.animal then pcall(function() md = u.animal:getModData() end) end
    local saved = md and md[Rerail.KEY_STAGE] ~= nil and Rerail.readJob(md) or nil
    if not (u.job or saved) then return "" end
    local function fmt(j) return j and string.format("%d.%d/f%d", j.stage or 0, j.pass or 0, j.fails or 0) or "none" end
    return string.format(" job=%s (save %s%s)", fmt(u.job), fmt(saved),
        (u.job and saved and (u.job.stage ~= saved.stage or u.job.pass ~= saved.pass)) and " MISMATCH" or "")
end

-- carJob(u) -> the car's job, always a table, kind "car"
function ServerTrain.carJob(u)
    if not u._jobRead then ServerTrain.carJobBind(u) end
    local j = Rerail.normalise(u.job)
    j.kind = "car"
    return j
end

-- findCar(carId) -> rec, i, u: the CAR whose animal id this is, in any train or standing cut the
-- server holds; never her (a locomotive is addressed by her own id, through the old paths).
function ServerTrain.findCar(carId)
    carId = tonumber(carId)
    if carId == nil then return nil end
    for _, r in ipairs(ServerTrain.records()) do
        local hi = RR.Train.headIndex(r)
        for i, u in ipairs(r.units or {}) do
            if u.id == carId and i ~= hi then return r, i, u end
        end
    end
    return nil
end

-- unitHullDistance(rec, i, x, y) -> tiles from (x, y) to unit i's drawn hull (its wreck pose when it
-- lies off the rails), or nil -- the geometry singleplayer's car target measures reach with
function ServerTrain.unitHullDistance(rec, i, x, y)
    local u = rec and rec.units and rec.units[i]
    if not u then return nil end
    local p = Body.trainPose(rec, i)
    local g = Body.trainGauge(rec, i, unitSize(u))
    if not (p and g) then return nil end
    local d
    pcall(function() d = Body.hullDistanceBox(p, g.hh, g.wh, x, y) end)
    return d
end

-- carIO(rec): the RR_Train adapter for a car's own record -- a train's (the `unit` event) or a
-- cut's (its own channel; the caller sends one `cut` packet for the lot)
function ServerTrain.carIO(rec)
    if rec.isCut then return CutSys.cutIO(rec) end
    return ServerTrain.ioFor(rec)
end

-- carLifted(rec, i): what a car coming back onto the rails costs its record beyond the unit itself:
-- its facing latch goes (the wreck's frozen angle must not survive onto the rails), and a cut with
-- no wreck left is no longer derailed -- in its record and its registry row -- and says so.
function ServerTrain.carLifted(rec, i)
    local u = rec.units[i]
    if u then u._wroteDirX, u._wroteDirY = nil, nil end
    if rec.isCut then
        if not RR.Train.wrecked(rec) then rec.derailed = false end
        rec._posedRoute = nil
        CutSys.persistCut(rec)
        CutSys.cutChanged(rec)
    end
end

-- carSpotter(rec, i, worker) -> is somebody else standing at THIS car watching the wheel: another
-- player, not aboard anything, within working reach of the car's hull (spotterFor's rule, one car)
function ServerTrain.carSpotter(rec, i, worker)
    local found = false
    pcall(function()
        local list = getOnlinePlayers()
        for k = 0, (list and list:size() or 0) - 1 do
            local p = list:get(k)
            if p and p ~= worker and aboard(p) == nil then
                local d = ServerTrain.unitHullDistance(rec, i, p:getX(), p:getY())
                if d and d <= REPAIR_REACH then found = true; return end
            end
        end
    end)
    return found
end

-- WHO IS TOLD A SHOVE UNDID THEIR WORK: every player who banked a pass on the car within this many
-- sim ticks (a minute -- a multiplayer pass is ~19 real seconds, so a man with a bar running on it is
-- always inside it). Live.
ServerTrain.KNOCK_TELL_TICKS = 3600

-- tellCarWorkers(rec, u, after): the halo to the men working this car (singleplayer's RR_Cuts halo,
-- `IGUI_RR_Rerail_KnockedBack`); the job itself reaches every client on the wire
function ServerTrain.tellCarWorkers(rec, u, after)
    local told = 0
    for onlineId, at in pairs(u._workers or {}) do
        if ServerTrain.ticks - at <= (ServerTrain.KNOCK_TELL_TICKS or 3600) then
            local p = playerById(onlineId)
            if p then
                sendServerCommand(p, "RailroaderMP", "rerailknock",
                    { id = rec and rec.id, car = u.id, stage = after and after.stage or 1 })
                told = told + 1
            end
        end
    end
    return told
end

-- serviceCarNode(player, rec, i, u, args) -> ok, reasonKey: ONE WELDING PASS on a car's frame (F1).
-- `service`'s op = "node", with the car as the target: RR_RepairKit.pass reads HIS skills and bag,
-- rolls, spends whatever the roll says and pays the XP on success; RR_Train.repair writes the car.
function ServerTrain.serviceCarNode(player, rec, i, u, args)
    if aboard(player) then return false, "IGUI_RR_Reject_InCab" end       -- (AQ): an outside job
    if ServerTrain.onDeck(player) then return false, "IGUI_RR_Reject_InCar" end   -- not from inside a car
    local node = tostring(args.node or "")
    local L = Repair and Repair.ladder(node)
    if not (L and RR.RepairKit) then return false, "IGUI_RR_Reject_Unknown" end
    -- a car has one node, its frame, and it is welded (REPAIR_DESIGN D1/D4)
    if node ~= Repair.NODE_FRAME then return false, "IGUI_RR_RepairNotPossible" end
    local d = ServerTrain.unitHullDistance(rec, i, player:getX(), player:getY())
    if not (d and d <= REPAIR_REACH) then return false, "IGUI_RR_Rerail_Reject_TooFarCar" end
    local pid = tostring(player:getOnlineID())
    local last = nodePaceAt[pid]
    if last and ServerTrain.ticks - last < nodePaceTicks(node) then
        return false, "IGUI_RR_RepairNotPossible"
    end
    local cur = tonumber(u.condition) or 1
    local roll = ZombRandFloat(0, 1)
    local out, _, why = RR.RepairKit.pass(player, node, cur, roll)
    if not out then
        if why == "sound" then return false, L.soundKey end
        return false, "IGUI_RR_RepairNotPossible"
    end
    nodePaceAt[pid] = ServerTrain.ticks
    if out.success and (out.to or 0) > cur then
        RR.Train.repair(rec, i, out.to - cur, ServerTrain.carIO(rec))
        if rec.isCut then CutSys.cutChanged(rec) end
    end
    print(string.format("[Railroader] node repair on car %s (unit %d of %s %s) by %s (%s): roll %.3f vs fail %.2f -> %s, %.3f -> %.3f",
        tostring(u.id), i, rec.isCut and "cut" or "train", tostring(rec.id), pid, node, roll, out.p or 0,
        out.success and "OK" or "FAILED", out.from or 0, tonumber(u.condition) or 0))
    sendServerCommand(player, "RailroaderMP", "nodeRepaired",
        { id = rec.id, car = u.id, node = node, success = out.success and true or false, to = u.condition })
    return true
end

-- serviceCarRerail(player, rec, i, u, args) -> ok, reasonKey: ONE PASS of re-railing a car (F3).
-- serviceRerail's shape, for the car: the job on the car, the reach to the car, the pull made from
-- the cab of the locomotive COUPLED to it (a car of a standing cut has none -- NeedLoco), roll B by
-- HER driver, and a successful pull lifts THIS car (RR_Train.rerailUnit), nothing else.
function ServerTrain.serviceCarRerail(player, rec, i, u, args)
    if not (Rerail and player) then return false, "IGUI_RR_Reject_Unknown" end
    local onlineId = player:getOnlineID()
    local loco = (RR.Train.headIndex(rec) ~= nil) and rec or nil
    local w    = rerailWorker(player, loco)
    local job  = ServerTrain.carJob(u)

    local stage = tonumber(args and args.stage)
    if stage and stage ~= job.stage then return false, "IGUI_RR_Rerail_Reject_PhaseMoved" end

    u._rerailPace = u._rerailPace or {}
    local due = u._rerailPace[onlineId]
    if due and ServerTrain.ticks < due then
        throttledLog("rerailpace:" .. tostring(onlineId) .. ":car" .. tostring(u.id),
            string.format("[Railroader] rerail: %s banked a pass on car %s %d ticks early -- refused.",
                tostring(player:getUsername()), tostring(u.id), due - ServerTrain.ticks))
        return false, "IGUI_RR_Rerail_Reject_TooSoon"
    end

    -- the pull is HER driver's craft (serviceRerail's argument, one car along)
    local driver   = loco and playerById(loco.driver) or nil
    local dPro     = driver and rerailWorker(driver, loco).pro or w.pro
    local stageRow = Rerail.stage(job.stage)
    local pullRow  = (stageRow and stageRow.inCab) == true
    local phasePro = pullRow and dPro or w.pro

    local verified, items = verifyClaim(player, args and args.rows)
    local have = Rerail.tally(verified)

    local seat = aboard(player)
    local consist = true
    if RR.Permit and RR.Permit.mayConsist then
        local okp, may = pcall(RR.Permit.mayConsist, player)
        consist = okp and may == true
    end
    local d = ServerTrain.unitHullDistance(rec, i, player:getX(), player:getY())
    local ctx = {
        derailed     = u.wreck ~= nil,
        reach        = (d ~= nil and d <= REPAIR_REACH),
        have         = have,
        car          = true,
        hasLoco      = loco ~= nil,
        locoDerailed = (loco and loco.derailed) == true,
        licensed     = (loco ~= nil) and w.licensed or false,
        consist      = consist,
        -- a working phase refuses ANY seat ((AQ)); the pull wants HER cab, not another one
        inCab        = seat ~= nil and ((not pullRow) or seat == loco),
        driverAboard = (loco and loco.driver ~= nil) == true,
        engineOn     = (loco and loco.engine and loco.engine.running) == true,
        pro          = w.pro,
    }
    -- run 4 #15: the crew on THIS car is bounded, as on her (RR_Rerail.crewBusy)
    ctx.busy = ServerTrain.crewBusyFor(u, job, player, ctx.inCab)
    local why = Rerail.refusal(job, ctx)
    if why then
        if why == ctx.busy then
            ServerTrain.crewRefused = ServerTrain.crewRefused + 1
            throttledLog("rerailcrew:" .. tostring(onlineId) .. ":car" .. tostring(u.id),
                string.format("[Railroader] rerail: %s refused on car %s -- %s (crew %s)", tostring(player:getUsername()),
                    tostring(u.id), why, tostring(Rerail.crewEncode(ServerTrain.crewOf(u)))))
        end
        return false, why
    end

    local spendIds  = Rerail.consumesOnPass(job, phasePro)
    local after, ev = Rerail.advance(job, phasePro)
    after.kind = "car"
    if spendIds then
        local taken = spendClaimed(items, verified, spendIds)
        print(string.format("[Railroader] rerail: %s drove %d spike(s) under car %s.",
              tostring(player:getUsername()), taken, tostring(u.id)))
    end
    u._rerailPace[onlineId] = ServerTrain.ticks + rerailPaceTicks(job.stage, w.strength)
    ServerTrain.crewNote(rec, u, player, job.stage, ctx.inCab)        -- run 4 #15
    u._workers = u._workers or {}
    u._workers[onlineId] = ServerTrain.ticks
    local xp = Rerail.strengthXp(job.stage)
    if xp > 0 then pcall(function() addXp(player, Perks.Strength, xp) end) end

    if ev ~= "roll" then
        ServerTrain.setCarJob(rec, u, after)
        return true
    end

    local a, b = 1, 1
    pcall(function() a = ZombRandFloat(0, 1); b = ZombRandFloat(0, 1) end)
    local kit    = { frogs = have.frog or 0 }
    local helped = ServerTrain.carSpotter(rec, i, driver or player)
    local f = Rerail.attemptFacts(a, b, kit, w.strength, dPro, after, helped)
    print(Rerail.attemptLine(f) .. string.format("  [car %s of %s %s, worked by %s, driver %s%s]",
          tostring(u.id), rec.isCut and "cut" or "train", tostring(rec.id), tostring(player:getUsername()),
          tostring(driver and driver:getUsername() or "nobody"), helped and ", spotted" or ""))
    sendServerCommand(player, "RailroaderMP", "rerailwork", {
        id = rec.id, car = u.id, a = f.a, ca = f.chanceA, b = f.b, cb = f.chanceB,
        verdict = f.verdict, fails = f.fails, cost = f.cost,
    })
    if f.verdict == "ok" then
        -- rerailUnit clears the job through the io (clearJob -> setCarJob), after its own event
        RR.Train.rerailUnit(rec, i, ServerTrain.carIO(rec))
        ServerTrain.carLifted(rec, i)
        sendServerCommand(player, "RailroaderMP", "rerailed", { id = rec.id, car = u.id, proc = true })
        print(string.format("[Railroader] RE-RAILED car %s (unit %d of %s %s) by the procedure.",
              tostring(u.id), i, rec.isCut and "cut" or "train", tostring(rec.id)))
        return true
    end
    ServerTrain.setCarJob(rec, u, Rerail.applyFail(after, f.verdict, w.pro))
    return true
end

-- serviceCar(player, args) -> ok, reasonKey, rec: the `fuel` command addressed to a CAR (args.car =
-- its animal id), dispatched ABOVE the byId / near() gate. op "node" (the weld) and op "rerail" (a
-- pass of the procedure); nothing else is a car's.
function ServerTrain.serviceCar(player, args)
    local rec, i, u = ServerTrain.findCar(args and args.car)
    if not rec then return false, "IGUI_RR_Reject_NoLoco" end
    local op = args.op
    if op == "node" then
        local ok1, why1 = ServerTrain.serviceCarNode(player, rec, i, u, args)
        return ok1, why1, rec
    end
    if op == "rerail" then
        local ok2, why2 = ServerTrain.serviceCarRerail(player, rec, i, u, args)
        return ok2, why2, rec
    end
    return false, "IGUI_RR_Reject_Unknown", rec
end

-- liftRecord(rec) -> herLifted, carsLifted: THE DEBUG / ADMIN LIFT for a whole record (F5) -- a
-- train (her, and every car of hers off the rails) or a standing cut (every car of it). Cars first:
-- rerail(e) sends her full state, and it should carry cars already on the rails.
function ServerTrain.liftRecord(rec)
    if not rec then return false, 0 end
    local io = ServerTrain.carIO(rec)
    local hi = RR.Train.headIndex(rec)
    local n = 0
    for k, x in ipairs(rec.units or {}) do
        if k ~= hi and x.wreck and RR.Train.rerailUnit(rec, k, io) then
            n = n + 1
            if x then x._wroteDirX, x._wroteDirY = nil, nil end
        end
    end
    if rec.isCut then
        if n > 0 then ServerTrain.carLifted(rec, 1) end
        return false, n
    end
    local her = false
    if rec.derailed then her = rerail(rec) == true end
    return her, n
end

-- reject(player, reasonKey, id): tell the driver why a command was refused.
-- reasonKey is a TRANSLATION KEY (IGUI_RR_Reject_*) - the client resolves it
-- with getText(), so every player sees the message in his own language. The
-- server log prints the key itself (stable and greppable for support), but
-- throttled per player+reason so rejection floods cannot spam the log.
--------------------------------------------------------------------------
-- isAdmin(player): server-side access-level gate (v1.0.8 rerail). This is the
-- AUTHORITY; the client's gate only decides whether the entry is drawn.
--
-- Both halves now ask RR_MPRules.isAdmin (added 2026-08-17), because on 2026-08-17 they
-- disagreed and that ended the beta: this test -- by role NAME -- would have accepted the
-- admin, while the client's bare `isAdmin()` -- a reference-identity comparison the
-- `/setaccesslevel` packet breaks -- refused to offer him the entry. The rule was correct
-- here and wrong there, which is exactly the failure a shared rule exists to prevent. The
-- decompile trail lives in RR_MPRules.isAdmin; the behaviour of this function is unchanged.
--------------------------------------------------------------------------
local function isAdminPlayer(player)
    local level, flag
    pcall(function()
        if player and player.getAccessLevel then level = tostring(player:getAccessLevel() or "") end
    end)
    pcall(function() flag = isAdmin() and true or false end)
    if RR.MPRules and RR.MPRules.isAdmin then
        return (RR.MPRules.isAdmin({ level = level, flag = flag })) and true or false
    end
    if flag == true then return true end
    return (level or ""):lower() == "admin"
end

--------------------------------------------------------------------------
-- mayRerailPlayer(player): the AUTHORITY behind the context-menu re-rail command.
--
-- IT IS A SEPARATE PREDICATE FROM isAdminPlayer AND MUST STAY ONE (owner, 2026-08-31).
-- The two questions used to be the same one and are not any more: lifting a wreck is
-- open to every player in multiplayer, while the chat verbs above -- /rrdump, /rrchain,
-- /rrdebug, /rrcruise and the /rrrerail that reaches a wreck nobody can walk to -- are
-- still the admin's. `/rrcruise` alone suspends two live-server rules on purpose (it
-- releases a driver above STOPPED_SPEED and then drives an empty cab), so widening
-- `isAdminPlayer` itself, rather than adding this, would have handed a runaway
-- locomotive to anybody who asked. The whole argument is in RR_MPRules.mayRerail.
--
-- `mp = true` IS NOT A HARD-CODED YES, IT IS WHERE THIS CODE RUNS. RR_ServerTrain
-- returns at its first line unless `isServer()`, so this file only ever executes for the
-- multiplayer case; the shared rule's other branch is singleplayer's `-debug` gate, which
-- RR_RerailMenu asks in a process this one is not loaded in. The call is kept in this
-- shape rather than folded into a `return true` so that the day the right goes back to
-- admins there is one line to change, in the rule, and this check site already exists.
--------------------------------------------------------------------------
local function mayRerailPlayer(player)
    -- `admin` is asked here on 2026-09-04, when the multiplayer branch stopped being open
    -- to everybody: the real procedure landed on this file (Task 2.M slice 2), so a player
    -- earns the recovery by working for it and this one-click command went back to being
    -- an administrator's. The rule and the argument are in RR_MPRules.mayRerail; this feeds
    -- it the mode and the role and reads the answer.
    -- NAMED `admin` AND NOT `isAdmin`, because `isAdmin` is a VANILLA LUA GLOBAL that this
    -- very file calls thirty lines up (isAdminPlayer's engine-flag branch). A local of that
    -- name here would read as a shadow of it to anybody scanning the file, and the suite's
    -- own "a local called above its declaration" scanner says so out loud.
    local admin = isAdminPlayer(player) and true or false
    if RR.MPRules and RR.MPRules.mayRerail then
        return (RR.MPRules.mayRerail({ mp = true, admin = admin })) and true or false
    end
    -- Shared module missing: the same answer inline. It FAILS CLOSED now, and the reversal
    -- is deliberate: while multiplayer was open to everybody, failing closed here would
    -- have offered an entry the server then refused ("a control that does nothing", defect
    -- (I)), and the client half failed open to match. Now the two ends agree on `admin`,
    -- and the thing a load failure must not be able to take away is the PROCEDURE -- which
    -- does not come through this function at all.
    return admin
end

reject = function(player, reasonKey, id, what)   -- forward-declared above the start sequence
    local onlineId = player and player:getOnlineID()
    throttledLog("reject:" .. tostring(onlineId) .. ":" .. tostring(reasonKey),
        "[Railroader] control rejected: " .. reasonKey)
    local args = { reason = reasonKey }
    if id then args.id = id end
    -- `what` names WHICH control was refused, and only the starter uses it so far. The
    -- client holds a start latch across a three-second sequence, so a refusal it cannot
    -- recognise leaves the lever held until a timeout, and the player is then told the
    -- server never heard him -- after it has already told him why it said no.
    if what then args.what = what end
    sendServerCommand(player, "RailroaderMP", "rejected", args)
end

-- Doc §11: per-player command rate limit (RATE_LIMIT = 40/s) so a scripted
-- client cannot flood the sim or the state stream. A sliding window of 60
-- ticks (1 sim second) counts control/switch/fuel commands per player; over
-- the limit -> "rejected" so the legit client's lever rolls back visibly
-- instead of silently diverging from the server.
local rateBuckets = {}
-- resend bookkeeping (2026-08-24, the invisible locomotive): counted always, printed
-- once per player per locomotive, so a client stuck in the state names itself in the log
-- exactly once instead of writing a line a second into it.
local resendCount = 0
local resendSaid = {}
local resendUnknownSaid = false
local function rateLimited(player)
    local id = player and player:getOnlineID()
    if not id then return true end
    local now = ServerTrain.ticks
    local b = rateBuckets[id]
    if not b or now - b.t >= 60 then b = { n = 0, t = now }; rateBuckets[id] = b end
    b.n = b.n + 1
    return b.n > RATE_LIMIT
end

local function switchAt(baseId, switchId)
    local def = RR.TrackGraph and RR.TrackGraph.defs and RR.TrackGraph.defs[baseId]
    if not def then return nil end
    for _, sw in ipairs(def.switches or {}) do
        if sw.id == switchId then return sw end
    end
end

local function saveSwitches()
    local wd = ModData.getOrCreate("RR_World")
    wd.rrSwitches = wd.rrSwitches or {}
    for baseId, def in pairs(RR.TrackGraph.defs or {}) do
        local states = {}
        -- a mod's lever outlives its absence (Task 3.E; RR_SwitchPersist.save says why)
        local old = wd.rrSwitches[baseId]
        if type(old) == "table" and RR.TrackExt then
            for id, st in pairs(old) do if RR.TrackExt.prefixOf(id) then states[id] = st end end
        end
        for _, sw in ipairs(def.switches or {}) do states[sw.id] = def.states[sw.id] or "normal" end
        wd.rrSwitches[baseId] = states
    end
end

local function loadSwitches()
    local wd = ModData.getOrCreate("RR_World")
    for baseId, states in pairs(wd.rrSwitches or {}) do
        for switchId, state in pairs(states) do
            RR.TrackGraph.setState(baseId, switchId, state)
        end
    end
end

--------------------------------------------------------------------------
-- throwSwitch(baseId, switchId, state, by) -> true | nil, rejectKey
--
-- THE ONE DEFINITION OF A THROW ON THE SERVER (2026-10-19): the `switch` command's body, pulled
-- out so RR.API.requestThrowSwitch (RR_APIServer) calls the same rules instead of a copy -- the
-- RR_Crush / RR_ServerCollision lesson, applied before the second copy existed. What is here is
-- about the WORLD: the switch exists, the state is a real one, no train or standing cut (or a
-- WAITING cut's registry row) holds the points -- THE TRAIN HOLDS THE POINTS (owner,
-- 2026-09-18), the same RR_Coupling.switchLockedBy the client's menu, bar and N key ask -- then
-- the graph, the player's lever over what the wheels remembered (wheelsSetPoints), the save,
-- every loco re-anchored so the server drives the new branch at once, the broadcast and the
-- `switch` event every client hears the lever by. What is NOT here is about the PLAYER -- the
-- flood bucket and the 12-tile range -- and stays in the command. `by` is the thrower's online
-- id, for his halo; nil for a mod. A lever already there answers true and moves nothing.
--------------------------------------------------------------------------
--------------------------------------------------------------------------
-- A MOD'S OWN TRACK ON A SERVER (Task 3.E B3, docs/TRACK_EXTENSION_DESIGN.md §3.4). The server
-- registers (the mod's own code runs here, isClient() == false), keeps the copy RR_TrackReg made,
-- and sends it: the WHOLE graph of a prefix on every registration, and every prefix in each
-- joining client's welcome (owner, 2026-10-19), in chunks of whole edges (RR_TrackReg.chunks).
-- A client merges what it is sent and nothing else. After a change every locomotive re-anchors
-- from where she stands (reanchor's guards: never moved, stranded if her rails are gone), every
-- stranded cut asks again, and a full state goes out. Table fields: no main-chunk local.
--------------------------------------------------------------------------
ServerTrain.trackChanges, ServerTrain.trackPartsSent = 0, 0
-- `held` (the client's RR_TrackReg.held(), on its `ready`): a prefix it already holds at this
-- registration's version is NOT sent again -- `ready` is also the ~5 s heartbeat. An older client
-- sends no `held` and gets every graph on every `ready`, as before.
ServerTrain.trackPartsSkipped = 0
function ServerTrain.sendTrackTo(player, held)
    local TR = RR.TrackReg
    if not TR then return 0 end
    local n = 0
    for _, prefix in ipairs(TR.prefixes()) do
      if type(held) == "table" and tonumber(held[prefix]) == (TR.ver[prefix] or 1) then
        ServerTrain.trackPartsSkipped = ServerTrain.trackPartsSkipped + 1
      else
        for _, part in ipairs(TR.chunks(prefix)) do
            if player then sendServerCommand(player, "RailroaderMP", "trackgraph", part)
            else sendServerCommand("RailroaderMP", "trackgraph", part) end
            n = n + 1
        end
      end
    end
    ServerTrain.trackPartsSent = ServerTrain.trackPartsSent + n
    return n
end

function ServerTrain.onTrackChange(prefix, kind)
    ServerTrain.trackChanges = ServerTrain.trackChanges + 1
    local TR = RR.TrackReg
    if kind == "set" and TR then
        for _, part in ipairs(TR.chunks(prefix)) do
            sendServerCommand("RailroaderMP", "trackgraph", part)
            ServerTrain.trackPartsSent = ServerTrain.trackPartsSent + 1
        end
    elseif kind == "clear" then
        sendServerCommand("RailroaderMP", "trackgone", { prefix = prefix })
    elseif kind == "knob" then
        sendServerCommand("RailroaderMP", "trackknob", { on = (RR.TrackExt and RR.TrackExt.enabled) and true or false })
    end
    for _, e in ipairs(ServerTrain.active) do pcall(reanchor, e) end
    for _, c in ipairs(ServerTrain.cuts) do
        if c.stranded then pcall(CutSys.cutRoute, c) end
    end
    pcall(broadcastStates)
end
if RR.TrackReg and RR.TrackReg.onChange then
    RR.TrackReg.onChange(function(prefix, kind) ServerTrain.onTrackChange(prefix, kind) end)
end

function ServerTrain.throwSwitch(baseId, switchId, state, by)
    local sw = switchAt(baseId, switchId)
    if not sw or (state ~= "normal" and state ~= "reverse") then
        return nil, "IGUI_RR_Reject_SwitchNotFound"
    end
    if RR.TrackGraph.getState(baseId, switchId) == state then return true end
    if RR.Coupling and RR.Coupling.switchLockedBy(ServerTrain.records(), baseId, sw, headHalfCoupler,
                                                  nil, CutSys.cutRegistry()) then
        return nil, "IGUI_RR_SwitchOccupied"
    end
    RR.TrackGraph.setState(baseId, switchId, state)
    do   -- a hand throw is the player's lever now: drop what the wheels remembered (wheelsSetPoints)
        local wdS = ModData.getOrCreate("RR_World")
        local net = wdS.rrSprung and wdS.rrSprung[baseId]
        if net then net[switchId] = nil end
    end
    saveSwitches()
    for _, e in ipairs(ServerTrain.active) do reanchor(e) end
    throttledLog("switch:" .. tostring(baseId) .. ":" .. tostring(switchId),
        "[Railroader] switch accepted: " .. tostring(switchId) .. "=" .. state
        .. (by == nil and " (asked by a mod through RR.API)" or ""))
    broadcastStates()
    sendServerCommand("RailroaderMP", "switch", {
        baseId = baseId, switchId = switchId, state = state,
        by = by,   -- who threw it: his client says so in a halo (the sound is for everyone)
    })
    return true
end

-- THE WHEELS SET THE POINTS (owner, 2026-10-12; singleplayer's RR_TrainEntity.wheelsSetPoints,
-- through the same two rules, RR_Coupling.pointsToSet and .springBack): a switch under her span set
-- against the leg she rides goes over to that leg, the player's lever remembered in RR_World.rrSprung
-- (the same key singleplayer saves, so a world carried either way keeps it), and springs back once
-- nothing holds the points. Persisted and told to every client exactly as a thrown lever is (no
-- `by`: nobody threw it, so nobody gets the halo; everyone in earshot hears it). Every OTHER
-- locomotive is re-anchored as after a manual throw; HER re-anchor is the caller's (stepOnce),
-- which has to shift the step's start with her numbering. A table field: no main-chunk local.
ServerTrain.wheelsThrown, ServerTrain.wheelsSprung = 0, 0
function ServerTrain.wheelsSetPoints(e)
    if not (RR.Coupling and RR.Coupling.pointsToSet and RR.Coupling.springBack and e and e.baseId) then return 0 end
    local wd = ModData.getOrCreate("RR_World")
    wd.rrSprung = wd.rrSprung or {}
    local sprung = wd.rrSprung
    local recs = ServerTrain.records()
    local n = 0
    for _, t in ipairs(RR.Coupling.pointsToSet(e, headHalfCoupler, recs)) do
        local net = sprung[e.baseId] or {}
        sprung[e.baseId] = net
        if net[t.sw.id] == nil then net[t.sw.id] = RR.TrackGraph.getState(e.baseId, t.sw.id) end
        RR.TrackGraph.setState(e.baseId, t.sw.id, t.state)
        ServerTrain.wheelsThrown, n = ServerTrain.wheelsThrown + 1, n + 1
        print(string.format("[Railroader] switch '%s' (%s) pushed over to %s by the wheels of loco %s (trailing move).",
              tostring(t.sw.id), tostring(e.baseId), t.state, tostring(e.id)))
        sendServerCommand("RailroaderMP", "switch", { baseId = e.baseId, switchId = t.sw.id, state = t.state })
    end
    for _, b in ipairs(RR.Coupling.springBack(sprung, recs, headHalfCoupler)) do
        if b.state and RR.TrackGraph.getState(b.netId, b.swId) ~= b.state then
            RR.TrackGraph.setState(b.netId, b.swId, b.state)
            ServerTrain.wheelsSprung, n = ServerTrain.wheelsSprung + 1, n + 1
            print(string.format("[Railroader] switch '%s' (%s) sprang back to %s (the train is clear of the points).",
                  tostring(b.swId), tostring(b.netId), b.state))
            sendServerCommand("RailroaderMP", "switch", { baseId = b.netId, switchId = b.swId, state = b.state })
        end
        if sprung[b.netId] then sprung[b.netId][b.swId] = nil end
    end
    if n > 0 then
        saveSwitches()
        for _, o in ipairs(ServerTrain.active) do if o ~= e then reanchor(o) end end
    end
    return n
end

-- v1.0.6: a client re-sends "ready" every ~300 ticks to catch late chunk
-- streams. While a saved loco's chunk has never streamed this boot, that
-- periodic handshake used to print the "waiting for reacquire" line every few
-- seconds for as long as anyone was online -- log it once per boot instead
-- (the state cannot change until reacquire adopts the loco, so repeats add no
-- information).
local readyNoChunkLogged = false

--------------------------------------------------------------------------
-- OnClientCommand funnel (doc §4.4 / §11). Every client->server command lands
-- here. Validation order is deliberate:
--   1. module gate + a shared per-player rate limiter for the hot commands;
--   2. switch commands get their own geometry check (must stand within
--      CONTROL_RANGE of the frog -- "any player can throw a far switch by
--      WALKING there", matching SP);
--   3. ready/resync/fuel-depotCan have no train target;
--   4. everything else resolves the train by id, then requires the player to
--      be within CONTROL_RANGE of the loco (anti-teleport: you cannot board
--      or drive from across the map);
--   5. per-command authorization (board speed gate, driver identity,
--      profession licence, stop-before-leave).
-- Nothing from `args` is trusted: ranges are clamped, states whitelisted,
-- ids parsed as numbers.
--------------------------------------------------------------------------
--------------------------------------------------------------------------
-- ServerTrain.uncouple(player, args) -> true | false, reasonKey       (step 4d, D2 / A7)
--
-- C->S `uncouple` { id, a, b }: the locomotive's id and the ids of the two units at the joint --
-- ADDRESSES, NOT CONCLUSIONS (RR_Coupling.jointOf): a joint that changed between the bar's first
-- tick and this commit is simply not found, and the player is told it is gone.
--
-- THE REFUSALS ARE singleplayer's, IN THEIR ORDER: RR_Coupling.uncoupleRefusal over the same
-- `state` RR_Uncouple builds -- the man in a cab ((AQ): driver or passenger), a train that is not
-- standing, a joint out of reach. No switch rule since 2026-09-25 (owner): the cut holds the
-- points instead (switchLockedBy, CUT_LOCK_PAD; a waiting one through its registry row). No licence (decision 3b). Reach is measured from the SERVER's copy of the player, which trails
-- his client by a packet, so UNCOUPLE_SLACK is taken off the distance -- the tank's SERVICE_SLACK rule.
--
-- PACE (the NODE_PACE shape): a player's next uncoupling is refused until UNCOUPLE_PACE of one bar
-- has passed since his last -- one command IS one bar, so a scripted client cannot cut a train into
-- singles in a second. The bar is RR_Rerail.maxTime(RR_Coupling.BAR_MINUTES), the client's own.
--------------------------------------------------------------------------
ServerTrain.UNCOUPLE_SLACK = 1.0
ServerTrain.UNCOUPLE_PACE  = 0.5
ServerTrain._uncoupleAt    = {}
ServerTrain.uncoupled      = 0

ServerTrain.uncouplePaceTicks = function()
    if (ServerTrain.UNCOUPLE_PACE or 0) <= 0 or not (Rerail and Rerail.maxTime) then return 0 end
    local mpd = 90
    pcall(function() mpd = getGameTime():getMinutesPerDay() or 90 end)
    local realSec = (Rerail.maxTime(RR.Coupling.BAR_MINUTES, mpd) or 0) / 48
    return math.floor(realSec / STEP_SEC * ServerTrain.UNCOUPLE_PACE)
end

-- uncoupleState(player, e, j) -> the table RR_Coupling.uncoupleRefusal reads, and the joint point
function ServerTrain.uncoupleState(player, e, j)
    local units = unitList(e)
    local s = { inCab = aboard(player) ~= nil, speed = math.abs((e.drive and e.drive.v) or 0) }
    local jx, jy, jz = RR.Body.jointPoint(e, j, unitSize(Consist.head(units)))
    if jx then
        local d = math.sqrt((jx - player:getX()) ^ 2 + (jy - player:getY()) ^ 2)
        s.dist = math.max(0, d - (ServerTrain.UNCOUPLE_SLACK or 0))
    end
    return s, jx, jy, jz
end

function ServerTrain.uncouple(player, args)
    local e = ServerTrain.byId[tonumber(args and args.id)]
    if not (e and e.animal) then return false, "IGUI_RR_Reject_NoLoco" end
    local j = RR.Coupling.jointOf(unitList(e), args.a, args.b)
    if not j then return false, "IGUI_RR_Uncouple_Gone" end
    local s, jx, jy, jz = ServerTrain.uncoupleState(player, e, j)
    local key, why = RR.Coupling.uncoupleRefusal(s)
    local who = tostring(player:getUsername())
    if key then
        throttledLog("uncouple:" .. who .. ":" .. tostring(why),
            string.format("[Railroader] uncouple refused for %s at joint %d of locomotive %s -- %s", who, j,
                          tostring(e.id), tostring(why)))
        return false, key
    end
    local pace = ServerTrain.uncouplePaceTicks()
    local last = ServerTrain._uncoupleAt[who]
    if pace > 0 and last and (ServerTrain.ticks - last) < pace then
        return false, "IGUI_RR_Reject_RateLimit"
    end
    local c, whyS = ServerTrain.split(e, j, who)
    if not c then
        print("[Railroader] uncouple by " .. who .. " at joint " .. tostring(j) .. " of locomotive "
              .. tostring(e.id) .. " FAILED -- " .. tostring(whyS))
        return false, "IGUI_RR_Uncouple_Failed"
    end
    ServerTrain._uncoupleAt[who] = ServerTrain.ticks
    ServerTrain.uncoupled = ServerTrain.uncoupled + 1
    -- EVERY CLIENT HEARS IT AT THE JOINT (the lever and the hoses, RR_UncoupleAction's two clips),
    -- and the man who did it is told how many cars he left standing -- `by` is his online id.
    local by = nil
    pcall(function() by = player:getOnlineID() end)
    sendServerCommand("RailroaderMP", "uncoupled", { id = e.id, cut = c.id, n = #c.units,
                      x = jx, y = jy, z = jz, by = by })
    return true
end

--------------------------------------------------------------------------
-- A CAR'S SLIDING DOOR ON A SERVER (step 5a, 2026-09-27, ROLLING_STOCK_DESIGN part XII, D1-D8).
-- The server owns where each door is GOING; a client asks `cardoor { car, side }` (an ADDRESS: the
-- car's animal id and the side, never "it is open now"), and the server re-measures everything
-- with singleplayer's own rules: RR_CarDoor.refusal in its order ((AQ) the cab, the car standing,
-- him at THAT door -- RR_CarDoor.at in the car's drawn frame, widened by CARDOOR_SLACK for its copy
-- of him lagging). Then the target flips (a moving door reverses, as in singleplayer), it is saved
-- on the car's own animal (rrDoorL / rrDoorR through RR_Consist.writeUnit -- one format in both
-- modes), and every client learns it: a train's car by the `unit` event, a cut's by its `cut`
-- packet, and everybody by `cardoor { a, side, t, x, y, z, by }`, which is the SOUND at the door
-- (vanilla's garage door, as in singleplayer) and the target at once, so the door starts sliding
-- on every screen in the same frame. Nothing is predicted: a door is a one-second picture.
-- The server slides its own copy too (stepDoors): RR_CarDoor.passable is what 5b/5c ask.
--------------------------------------------------------------------------
ServerTrain.CARDOOR = true              -- live: false refuses every cardoor (the 5-0 behaviour)
ServerTrain.CARDOOR_SLACK = 1.0         -- tiles of room for the server's copy of him lagging
ServerTrain.CARDOOR_ZTOL = 0.25         -- levels: a caboose's door is reached at its floor's height
ServerTrain.doorsMoving = {}            -- { {rec, u}, ... } doors still sliding on the server
ServerTrain.doorToggles = 0

-- carDoorState(player, rec, i, u, side) -> the table RR_CarDoor.refusal reads, and where the door is
function ServerTrain.carDoorState(player, rec, i, u, side)
    local Door, Int = RR.CarDoor, RR.CarInterior
    local s = { inCab = aboard(player) ~= nil }
    local v = rec.isCut and 0 or math.abs((rec.drive and rec.drive.v) or 0)
    s.moving = v >= ((Int and Int.C and Int.C.V_STAND) or 0.05)
    s.gone = Door.isGone(u, side)          -- phase 8: a broken door is not there to move
    -- a caboose's hinged end door (Task 3.F phase 3): reached from its platform or from inside at
    -- its doorway (RR_CarDoor.atEndDoor) -- and, since the platform stands over the ground, only at
    -- the floor's height: a man on the ballast under it is not on it
    local g = Int and Int.geom and Int.geom(u.kind)
    local pose = Door.drawnPose(Body.trainPose(rec, i), u.f == true)
    s.far = true
    if pose then
        local lu, lw = Int.toLocal(pose, player:getX(), player:getY())
        local at = Door.at(g, u, lu, lw, false, ServerTrain.CARDOOR_SLACK)
        s.far = (at ~= side)
        s.lu, s.lw, s.at = lu, lw, at
        if not s.far and g and Int.isEnd and Int.isEnd(g) then
            -- THE HEIGHT IS NOT ON THE WIRE (Task 3.F phase 9-0, found on the testbed 2026-10-15: every
            -- press at a caboose's end door from its platform was refused "far"). A player's z travels as a
            -- BYTE -- the integer level (Prediction.java:42, NetworkPlayerAI:495 targetZ = (int)z) -- so
            -- this server's copy of him stands at the floor's height only while deckHold holds it there.
            -- So the server's own recognition counts first: latched on THIS car (deckHold: on its zones,
            -- held at their height) is at the floor; else the raw height, which is right only when it is
            -- the held one. A man on the ballast under the platform is never latched (deckFind's low
            -- branch asks the zone height against his ground z) and stays refused.
            local oid
            pcall(function() oid = player:getOnlineID() end)
            local d = oid ~= nil and ServerTrain.decks[oid] or nil
            s.latched = d ~= nil and d.id == u.id
            s.z, s.dz = player:getZ() or 0, Int.deckZ(g, pose)
            s.far = not s.latched and math.abs(s.z - s.dz) > ServerTrain.CARDOOR_ZTOL
        end
    end
    return s, pose, g
end

function ServerTrain.carDoor(player, args)
    local Door = RR.CarDoor
    if not (ServerTrain.CARDOOR and Door and RR.CarInterior) then return false, "IGUI_RR_CarDoorFar" end
    local rec, i, u = ServerTrain.findCar(args and args.car)
    local side = tonumber(args and args.side)
    if not (rec and u and (side == -1 or side == 1) and Door.spec(u.kind, side)) then
        return false, "IGUI_RR_CarDoorFar"
    end
    local s, pose, g = ServerTrain.carDoorState(player, rec, i, u, side)
    local key, why = Door.refusal(s)
    local who = tostring(player:getUsername())
    if key then
        throttledLog("cardoor:" .. who .. ":" .. tostring(why),
            string.format("[Railroader] car door refused for %s at car %s side %d -- %s (at u=%s w=%s door=%s z=%s floor=%s latched=%s)",
                          who, tostring(u.id), side, tostring(why),
                          s.lu and string.format("%.2f", s.lu) or "?", s.lw and string.format("%.2f", s.lw) or "?",
                          tostring(s.at), s.z and string.format("%.2f", s.z) or "-", s.dz and string.format("%.2f", s.dz) or "-",
                          tostring(s.latched)))
        return false, key
    end
    local by = nil
    pcall(function() by = player:getOnlineID() end)
    if not ServerTrain.applyDoorToggle(rec, i, u, side, pose, g, who, by) then return false, "IGUI_RR_CarDoorFar" end
    return true
end

-- applyDoorToggle(rec, i, u, side, pose, g, who, by) -> true: the door's target flips, it is saved,
-- every client learns it and hears it. ONE path for a player's `cardoor` and for a zombie the server
-- lets through a caboose's shut end door (Task 3.F phase 8, RR_ServerEndBoard).
function ServerTrain.applyDoorToggle(rec, i, u, side, pose, g, who, by)
    local Door = RR.CarDoor
    local target = Door.toggle(u, side)
    if target == nil then return false end
    ServerTrain.doorToggles = ServerTrain.doorToggles + 1
    -- the save and the state: a train's car by the `unit` event, a cut's by its `cut` packet
    ServerTrain.carIO(rec).persistUnit(u)
    if rec.isCut then CutSys.cutChanged(rec) end
    local listed = false
    for _, m in ipairs(ServerTrain.doorsMoving) do if m.u == u then listed = true; break end end
    if not listed then ServerTrain.doorsMoving[#ServerTrain.doorsMoving + 1] = { rec = rec, u = u } end
    local x, y = Door.world(pose, u, Door.spec(u.kind, side), g)
    sendServerCommand("RailroaderMP", "cardoor", { a = u.id, side = side, t = target,
                      x = x, y = y, z = pose.z or 0, by = by })
    print(string.format("[Railroader] car %s: the %s door %s by %s", tostring(u.id), Door.name(Door.spec(u.kind, side)),
                        target == 1 and "OPENING" or "CLOSING", who))
    return true
end

-- zombieDoor(rec, i, u, side, why) -> true when a zombie the server let through OPENED it (Task 3.F
-- phase 8): only a shut, standing car's door, and only ever towards open -- a zombie never shuts one
function ServerTrain.zombieDoor(rec, i, u, side, why)
    local Door, Int = RR.CarDoor, RR.CarInterior
    if not (ServerTrain.CARDOOR and Door and Int and Door.spec(u.kind, side)) then return false end
    if Door.isOpen(u, side) then return false end
    local v = rec.isCut and 0 or math.abs((rec.drive and rec.drive.v) or 0)
    if v >= ((Int.C and Int.C.V_STAND) or 0.05) then return false end
    local pose = Door.drawnPose(Body.trainPose(rec, i), u.f == true)
    if not pose then return false end
    return ServerTrain.applyDoorToggle(rec, i, u, side, pose, Int.geom(u.kind), "a zombie (" .. tostring(why) .. ")", nil)
end

-- stepDoors(dt): every door still sliding on the server moves on; a door at rest leaves the list
function ServerTrain.stepDoors(dt)
    local list = ServerTrain.doorsMoving
    for k = #list, 1, -1 do
        local m = list[k]
        if not RR.CarDoor.step(m.u, dt) then table.remove(list, k) end
    end
end

--------------------------------------------------------------------------
-- A MAN ON A CAR'S DECK (step 5c-1, 2026-09-27, ROLLING_STOCK_DESIGN part XII, audit I4-I9). His
-- own client owns his body: it climbs him in and walks him about exactly as singleplayer does. (This
-- said "his packets bring the deck height here" until 2026-10-15 -- they do NOT: z is a byte on the wire,
-- and since phase 9-0 the height comes as his client's CLAIM, `cardeck`, see deckClaim.) What the server adds:
--   * deckHold -- its copy of him runs updateFalling like anybody's, and between his packets it
--     would drop the 0.46 of a level and land (landing damage is decided HERE). Every sim tick a
--     player standing over a car's deck at deck height (RR_CarInterior.onDeck -- the one rule the
--     observers ask too) is put at that height and his fall state zeroed (RR_SeatHold.hold, the
--     cab-floor recipe). It also means a man who logs out on a deck is saved ON it.
--   * onDeck(p) -- RR_ServerCollision spares him the crush (it tests a 2D footprint).
--   * cardeckout -- he walked out of a doorway without E: the fall and its light injury are rolled
--     HERE (RR_CarInterior.fallOutcome, singleplayer's rule) because his body damage is the
--     server's; the answer `cardeckfall { fell }` tells his client which animation to finish.
--------------------------------------------------------------------------
ServerTrain.DECK = true
ServerTrain.decks = {}            -- online id -> { rec, i, id } for a player on a deck
ServerTrain.deckFalls = 0

-- deckFind(x, y, z, low) -> rec, i, u, pose, g for the car whose deck this point stands on.
--   low: he is near ground height -- only an END-DOOR car (the caboose, Task 3.F phase 3) can hold
--   him there (its stairs ramp down to the rail and their mouths are on the ground), so only those
--   are asked, and only within reach of their centre (deckFind runs per player per sim tick).
function ServerTrain.deckFind(x, y, z, low)
    local Int = RR.CarInterior
    if not (Int and RR.CarDoor) then return nil end
    for _, r in ipairs(ServerTrain.records()) do
        local hi = RR.Train.headIndex(r)
        for i, u in ipairs(r.units or {}) do
            if i ~= hi then
                local g = Int.geom(u.kind)
                local endKind = g and Int.isEnd and Int.isEnd(g)
                if g and (endKind or not low) then
                    local bp = Body.trainPose(r, i)
                    local near = true
                    if endKind and bp and bp.x then
                        local dx, dy = x - bp.x, y - bp.y
                        near = dx * dx + dy * dy < 64
                    end
                    local pose = near and RR.CarDoor.drawnPose(bp, u.f == true)
                    if pose and Int.onDeck(g, pose, x, y, z) then return r, i, u, pose, g end
                end
            end
        end
    end
    return nil
end

function ServerTrain.onDeck(p)
    local oid
    pcall(function() oid = p:getOnlineID() end)
    return oid and ServerTrain.decks[oid] or nil
end

--------------------------------------------------------------------------
-- THE CLAIM (Task 3.F phase 9-0, found on the testbed 2026-10-15; owner's decision the same day: the
-- client claims, the server re-measures). deckHold above was written believing "his packets bring the
-- deck height here" -- they do not: a player's z goes on the wire as a BYTE, the integer level
-- (Prediction.java:20/42, NetworkPlayerAI:495; ENGINE_NOTES), so on a real server this copy of him always
-- read z 0, deckFind never matched a deck, and the latch never set -- `/rrdump` read `decks: nobody`
-- through the 5c-2 run and `rides car` occurs in no server log. Everything keyed on the latch (the crush
-- spared, the ride and `dk`, a caboose's end doors, its walls and room, shelter, floor sounds, deck items)
-- had never run there. The harness could not see it: its players carry a fractional z.
-- So his own client -- which owns his body and KNOWS his height -- says which car he is on (`cardeck
-- {car}`, nil = off) when that changes and every few seconds while on; a fresh claim decides, and the
-- server accepts "on car X" only when his point in PLAN lies on that car's deck or zones
-- (RR_CarInterior.onDeckPlan). No claim (an older client, the co-op host's own copy) = the height rule.
--------------------------------------------------------------------------
ServerTrain.deckClaims = {}           -- online id -> { id = car id | false, at = ServerTrain.ticks }
ServerTrain.DECK_CLAIM_TTL = 360      -- sim ticks (6 s): a claim the client stopped refreshing lapses
ServerTrain.deckClaimsHeard = 0

function ServerTrain.deckClaim(player, args)
    local oid
    pcall(function() oid = player:getOnlineID() end)
    if oid == nil then return false end
    local car = args and tonumber(args.car) or nil
    ServerTrain.deckClaims[oid] = { id = car or false, at = ServerTrain.ticks }
    ServerTrain.deckClaimsHeard = ServerTrain.deckClaimsHeard + 1
    if ServerTrain.deckClaimers then ServerTrain.deckClaimers[oid] = true end   -- #11: he speaks the claim
    return true
end

-- claimOf(oid) -> the fresh claim { id = car | false } or nil
function ServerTrain.claimOf(oid)
    local c = oid ~= nil and ServerTrain.deckClaims[oid] or nil
    if not c then return nil end
    if ServerTrain.ticks - (c.at or 0) > ServerTrain.DECK_CLAIM_TTL then
        ServerTrain.deckClaims[oid] = nil
        return nil
    end
    return c
end

-- deckFindClaim(x, y, carId) -> rec, i, u, pose, g: the claimed car, if his point in plan is on it
function ServerTrain.deckFindClaim(x, y, carId)
    local Int = RR.CarInterior
    if not (Int and Int.onDeckPlan and RR.CarDoor and carId) then return nil end
    local r, i, u = ServerTrain.findCar(carId)
    if not (r and u) then return nil end
    local g = Int.geom(u.kind)
    local pose = g and RR.CarDoor.drawnPose(Body.trainPose(r, i), u.f == true)
    if pose and Int.onDeckPlan(g, pose, x, y) then return r, i, u, pose, g end
    return nil
end

--------------------------------------------------------------------------
-- RIDING (step 5c-2, 2026-09-28, owner's decisions 12.4.3-4). A man on the deck when the train moves
-- off RIDES, pinned where he stood -- by his own client, which re-projects his point in the car's
-- frame every tick. HERE he can no longer be recognised by position: his packets carry the car where
-- HIS client draws it, which at speed is tiles from where this server's copy is. So the entry becomes
-- a LATCH on the car's id while the car is not standing: held at that deck's height and spared the
-- crush wherever his packets put him (the RIDE_LEASH distance test that ended it here was the run-4
-- killer, finding #11 below -- only an explicit event lets go now). His point (u, w), taken on the last standing tick, goes on the wire
-- (`dk`, deckWire) so an observer pins him to the car IT draws. `cardeckjump` prices a jump off it.
--------------------------------------------------------------------------
ServerTrain.deckJumps = 0
ServerTrain.deckJumpedAt = {}     -- online id -> tick of his last jump (no re-latch off a stale packet)
ServerTrain.DECK_JUMP_QUIET = 60  -- sim ticks after a jump in which his stale deck packets are ignored

-- THE GROUND UNDER A JUMP (run 4 #21, 2026-10-22). Drew and Pasha jumped at 4.15 and 6.0 m/s and died
-- ~1 s later ON THE TRACK AXIS (x 11619-11620), not where their clients had put them down (2.1 tiles
-- out): this server's copy of a rider is his own client's packets and runs 25-45 tiles BEHIND his car
-- at speed (#11), i.e. under the units following it, and the jump let go of the latch that had spared
-- that copy. So the jumper is spared by the train he left until this copy has been seen clear of it
-- (outside every unit's crush box + RR_CarInterior.C.JUMP_PAD) for JUMP_CLEAR_TICKS running -- that is
-- the packet from his landing arriving -- or JUMP_GRACE_MAX has passed. Asked by
-- RR_ServerCollision.aboard, i.e. only while the crush would otherwise kill. Fields, not locals.
ServerTrain.jumpGrace = {}          -- online id -> { id = car id, t = tick, clear = tick | nil, spared = n }
ServerTrain.JUMP_GRACE_MAX = 1800   -- ticks (30 s): a copy that never reports a landing is not spared for ever
ServerTrain.JUMP_CLEAR_TICKS = 30   -- ticks (0.5 s) clear running before the grace ends
ServerTrain.jumpSpares, ServerTrain.jumpGraceEnded = 0, 0
function ServerTrain.jumpSpared(e, p)
    local oid
    pcall(function() oid = p:getOnlineID() end)
    local g = oid and ServerTrain.jumpGrace[oid]
    if not g then return false end
    -- back on a car's deck (latched again): the jump is over, and the deck's own rule spares him
    if ServerTrain.decks[oid] then ServerTrain.jumpGrace[oid] = nil; return false end
    local name = "?"
    pcall(function() name = tostring(p:getUsername()) end)
    if ServerTrain.ticks - g.t > ServerTrain.JUMP_GRACE_MAX then
        ServerTrain.jumpGrace[oid] = nil
        ServerTrain.jumpGraceEnded = ServerTrain.jumpGraceEnded + 1
        print(string.format("[Railroader] jump grace for %s ran out (%d ticks) -- spared %d time(s)",
                            name, ServerTrain.JUMP_GRACE_MAX, g.spared or 0))
        return false
    end
    if ServerTrain.findCar(g.id) ~= e then return false end
    local x, y = p:getX(), p:getY()
    local pad = RR.CarInterior and RR.CarInterior.C.JUMP_PAD or 0.3
    if not Body.trainClearAt(e, 0.7, x, y, pad) then
        g.clear, g.spared = nil, (g.spared or 0) + 1
        ServerTrain.jumpSpares = ServerTrain.jumpSpares + 1
        return true
    end
    g.clear = g.clear or ServerTrain.ticks
    if ServerTrain.ticks - g.clear >= ServerTrain.JUMP_CLEAR_TICKS then
        ServerTrain.jumpGrace[oid] = nil
        ServerTrain.jumpGraceEnded = ServerTrain.jumpGraceEnded + 1
        print(string.format("[Railroader] %s landed clear of the train he jumped off (%.1f, %.1f) -- spared %d time(s) "
                            .. "while his copy was under it", name, x, y, g.spared or 0))
    end
    return false
end

-- deckUnit(entry) -> rec, i, u for the car a deck entry names, still in the world, or nil
function ServerTrain.deckUnit(d)
    local rec = d and d.rec
    if not rec then return nil end
    for i, u in ipairs(rec.units or {}) do
        if u.id == d.id then return rec, i, u end
    end
    return nil
end

-- deckMoving(rec): is this record rolling (a cut never is)?
function ServerTrain.deckMoving(rec)
    if not rec or rec.isCut then return false end
    local v = math.abs(rec.drive and rec.drive.v or 0)
    return v >= RR.CarInterior.C.V_STAND
end

-- deckWire(e) -> { {o, a, u, w}, ... } for the men riding e's cars, or nil (the wire's `dk`)
function ServerTrain.deckWire(e)
    local out = nil
    for oid, d in pairs(ServerTrain.decks) do
        if d.riding and d.rec == e then
            out = out or {}
            out[#out + 1] = { o = oid, a = d.id, u = math.floor((d.u or 0) * 1000 + 0.5) / 1000,
                              w = math.floor((d.w or 0) * 1000 + 0.5) / 1000 }
        end
    end
    -- Task 3.H W7d: the men walking on HER while she moves ({ o, a = her id, u, w, l = 1 })
    if RR.ServerLocoWalk and RR.ServerLocoWalk.appendWire then out = RR.ServerLocoWalk.appendWire(e, out) end
    return out
end

--------------------------------------------------------------------------
-- TASK 3.H W7-0 (2026-11-02, LOCO_WALK_DESIGN §11): HER OWN UNIT ON THE SERVER. Every car path above
-- asks findCar, which skips the head ON PURPOSE -- a latch, a door or a jump must never land on the
-- locomotive by accident. Her walkway and her doors ask these instead. Fields, not locals: this file's
-- main chunk is at Kahlua's local ceiling (kahlua-debug-local-budget).
--   findUnit(id)      -> rec, i, u, isHead: any unit by its animal id, HER included
--   locoDoorUnit(e)   -> the unit her two doors live on (RR_LocoDoors.unit: the head, or a stand-in on a
--                        bare record), her save (rrDoorL/R + Hp/Max/Gone, singleplayer's keys) read off
--                        her animal the first time that table meets that animal
--   locoDoorWire(e)   -> ld, ldh for the frame (nil, nil while both doors are whole and shut)
--   locoDoorDump()    -> the /rrdump line
--------------------------------------------------------------------------
function ServerTrain.findUnit(unitId)
    unitId = tonumber(unitId)
    if unitId == nil then return nil end
    for _, r in ipairs(ServerTrain.records()) do
        local hi = RR.Train.headIndex(r)
        for i, u in ipairs(r.units or {}) do
            if u.id == unitId then return r, i, u, i == hi end
        end
    end
    return nil
end

function ServerTrain.readDoorsMd(a, u)
    RR.CarDoor.readMd(a:getModData(), u)
end

function ServerTrain.locoDoorUnit(e)
    local LD = RR.LocoDoors
    if not (LD and LD.unit and RR.CarDoor and e and not e.isCut) then return nil end
    local u = LD.unit(e)
    if not u then return nil end
    local a = u.animal or e.animal
    if a and u._doorReadFrom ~= a then
        u._doorReadFrom = a
        ServerTrain.locoDoorReads = (ServerTrain.locoDoorReads or 0) + 1
        pcall(ServerTrain.readDoorsMd, a, u)      -- once per (table, animal): a bind, never per packet
    end
    return u
end

function ServerTrain.locoDoorWire(e)
    local u = ServerTrain.locoDoorUnit(e)
    if not (u and u.doors) then return nil, nil end
    return RR.CarDoor.bits(u), RR.CarDoor.healthWire(u)
end

function ServerTrain.locoDoorDump()
    local D, LD = RR.CarDoor, RR.LocoDoors
    if not (D and LD) then return "her doors (W7): RR_CarDoor / RR_LocoDoors not loaded" end
    local parts = {}
    for _, e in ipairs(ServerTrain.active or {}) do
        local u = ServerTrain.locoDoorUnit(e)
        if u then
            local ds = {}
            for _, id in ipairs(LD.ORDER) do
                local side = LD.SIDE[id]
                local hp, max = D.health(u, side)
                ds[#ds + 1] = string.format("%s %s %d/%d", id,
                    D.isGone(u, side) and "BROKEN" or (D.isOpen(u, side) and "open" or "shut"),
                    math.floor(hp + 0.5), math.floor(max + 0.5))
            end
            local ld, ldh = ServerTrain.locoDoorWire(e)
            parts[#parts + 1] = string.format("loco %s: %s; wire ld=%s ldh=%s", tostring(e.id),
                table.concat(ds, ", "), tostring(ld), ldh and "yes" or "-")
        end
    end
    return string.format("her doors (W7): %s; save reads %d", (#parts > 0) and table.concat(parts, " | ") or "no locomotive",
                         ServerTrain.locoDoorReads or 0)
end

--------------------------------------------------------------------------
-- RUN 4, FINDING #11 (2026-10-21, a release blocker): the train crushed the people RIDING in its own
-- caboose -- seven deaths in one evening, three at once. The latch was let go by DISTANCE: on the move
-- a rider's server copy lags his car by 25-45 tiles (his packets carry the car where HIS client draws
-- it, and a loaded server makes it worse), RIDE_LEASH was 30, so `near` went false, the latch went,
-- and the next crush pass killed a man who never left his seat. A second path killed the owner while
-- the train braked (~5 m/s) with no lag to blame; any test that could fail on a moving car was one too
-- many. So the latch is now let go ONLY by an explicit event, each one logged with its reason:
--   * "claim off" / "claim for another car" -- his client said so (`cardeck`);
--   * "jumped" -- `cardeckjump`; "not online" -- he left; "car gone" -- the car is in no record;
--   * "no claim: ..." -- a client that never claimed (an older build): the old height rule, kept;
--   * "standing: ..." -- the car STANDS and the plan says he is not on it. A man who was riding is not
--     re-measured until she has stood DECK_SETTLE_TICKS: while she comes to rest his copy is still tiles
--     off her (path 2 is exactly that moment), and a standing car crushes nobody anyway;
--   * "leash" -- past RIDE_DROP_TILES (300, a backstop far beyond any lag; a teleport is answered by his
--     client's own `cardeck` off, which a 3.0 client sends the moment it no longer finds itself on the car).
-- A claim that lapses while the car moves no longer drops him either (a reading man, a lost packet):
-- a client that has claimed once speaks the protocol, and only its explicit word ends a ride. And a
-- fresh claim naming a MOVING car latches him without the plan check, which at speed his lagging copy
-- can never pass (RIDE_CLAIM_MOVING) -- so a latch, once lost, can be had back.
--------------------------------------------------------------------------
ServerTrain.deckClaimers = {}         -- online id -> true once his client has claimed (it speaks 9-0)
ServerTrain.RIDE_DROP_TILES = 300     -- knob: a backstop against a latch stuck for ever (owner, 2026-10-22):
                                      -- 7-10x the 25-45-tile lag run 4 measured; nil = never by distance
ServerTrain.DECK_CARRY = true         -- knob (run 5): a rider's server copy is put on his point of the car each tick
ServerTrain.RIDE_CLAIM_MOVING = true  -- knob: a fresh claim naming a moving car latches him without the plan
ServerTrain.HEIGHT_RULE_SPEAKERS = false -- knob (2026-11-05): true = the height rule latches a claiming client too
ServerTrain.DECK_SEATED_DROP = true   -- knob (2026-11-05): a man seated in a cab is let go of any car's deck
ServerTrain.DECK_SETTLE_TICKS = 120   -- sim ticks (2 s) a car that carried him must STAND before he is re-measured
ServerTrain.deckDrops = {}            -- reason -> count of latches let go
ServerTrain.deckDropLast = nil        -- the last release line, for /rrdump
ServerTrain.deckRelatched = 0         -- latches taken on a moving car by the claim alone

-- deckDrop(oid, cur, why, pl, dist): let go of a latch and SAY why (#11: the server never did)
function ServerTrain.deckDrop(oid, cur, why, pl, dist)
    ServerTrain.decks[oid] = nil
    if not cur then return end
    local key = string.match(why, "^(.-)%s*[:(]") or why       -- "leash: 50 tiles" -> "leash"
    ServerTrain.deckDrops[key] = (ServerTrain.deckDrops[key] or 0) + 1
    local name = cur.name
    if pl then pcall(function() name = pl:getUsername() end) end
    local r = cur.rec
    local v = math.abs(r and r.drive and r.drive.v or 0)
    local line = string.format("[Railroader] deck latch released: %s (online %s) car %s -- %s; car at %.2f m/s, %s",
        tostring(name), tostring(oid), tostring(cur.id), why, v,
        dist and string.format("he is %.1f tiles from it", dist) or "distance unknown")
    ServerTrain.deckDropLast = line
    print(line)
end

-- deckHold(online): every sim tick, over the players online (the map stepOnce builds)
function ServerTrain.deckHold(online)
    local Int = RR.CarInterior
    for oid, pl in pairs(online) do
        local x, y, z
        pcall(function() x, y, z = pl:getX(), pl:getY(), pl:getZ() end)
        local fz = z and (z - math.floor(z)) or 0
        local cur = ServerTrain.decks[oid]
        local claim = ServerTrain.claimOf(oid)     -- phase 9-0: what his client says (nil = no word)
        local speaks = claim ~= nil or ServerTrain.deckClaimers[oid] == true
        local jumped = ServerTrain.deckJumpedAt[oid]
        if jumped and ServerTrain.ticks - jumped > ServerTrain.DECK_JUMP_QUIET then
            ServerTrain.deckJumpedAt[oid], jumped = nil, nil
        end
        local r, i, u
        if cur then
            -- #11: the car by its id, wherever it is now (a coupling moves it into another record)
            r, i, u = ServerTrain.findCar(cur.id)
            if u then
                cur.rec, cur.i = r, i
            else
                ServerTrain.deckDrop(oid, cur, "car gone", pl)
                cur = nil
            end
        end
        if cur and claim and claim.id == false then
            ServerTrain.deckDrop(oid, cur, "claim off", pl)
            cur, u = nil, nil
        elseif cur and claim and claim.id ~= cur.id then
            ServerTrain.deckDrop(oid, cur, "claim for another car (" .. tostring(claim.id) .. ")", pl)
            cur, u = nil, nil
        end
        -- A MAN SEATED IN A CAB IS ON NO CAR'S DECK (testbed 2026-11-05: latched on the caboose while he was
        -- in HER cab, for a minute -- the riding branch below carried his copy onto the caboose every sim tick
        -- while pinSeats put it on her seat, and `dk` would have shown him on its platform to everybody else).
        -- The seat spares him the crush by itself (RR_ServerCollision.aboard). Knob DECK_SEATED_DROP = false.
        local seated = ServerTrain.DECK_SEATED_DROP ~= false and aboard(pl) ~= nil
        if cur and seated then
            ServerTrain.deckDrop(oid, cur, "seated in a cab", pl)
            cur, u = nil, nil
        end
        if u and z and ServerTrain.deckMoving(r) then
            -- 5c-2: RIDING -- the latch on the car, not the position
            cur.stopAt = nil
            local g = Int.geom(u.kind)
            local pose = g and RR.CarDoor.drawnPose(Body.trainPose(r, i), u.f == true)
            -- his own point's height: the deck on a boxcar, the zone's on a caboose (a stair is a ramp)
            local dz = pose and Int.standZ(g, pose, cur.u or 0, cur.w or 0)
            local dist = pose and math.sqrt((x - pose.x) ^ 2 + (y - pose.y) ^ 2) or nil
            local why = nil
            if dz and not speaks and math.abs(z - dz) > Int.C.DECK_ZTOL then
                why = "no claim: ground height"       -- an older client, whose z is real: he got off
            elseif dist and ServerTrain.RIDE_DROP_TILES and dist > ServerTrain.RIDE_DROP_TILES then
                why = string.format("leash: %.0f tiles", dist)
            end
            if why then
                ServerTrain.deckDrop(oid, cur, why, pl, dist)
            else
                -- RUN 5: CARRY HIS COPY WITH THE CAR, as pinSeats carries the cab's. Held by height
                -- alone, his server copy chased the car on foot: at 28 m/s it fell behind without bound,
                -- past FAR_RANGE the server stopped telling his client about the train (it ran on alone,
                -- the others vanished), and at RIDE_DROP_TILES the latch went -- "thrown off" for everyone.
                if ServerTrain.DECK_CARRY and pose and Int.toWorld then
                    local wx, wy = Int.toWorld(pose, cur.u or 0, cur.w or 0)
                    if wx and wy then
                        pcall(function() pl:setX(wx); pl:setY(wy); pl:setNextX(wx); pl:setNextY(wy) end)
                    end
                end
                if dz then
                    cur.z = dz
                    pcall(function() pl:setZ(dz) end)
                    if RR.SeatHold then RR.SeatHold.hold(pl, dz) end
                end
                if not cur.riding then
                    cur.riding = true
                    print(string.format("[Railroader] %s rides car %s pinned at u=%.2f w=%.2f", tostring(pl:getUsername()),
                                        tostring(u.id), cur.u or 0, cur.w or 0))
                end
            end
        elseif u and speaks then
            -- #11 path 2: the car STANDS. A man who was RIDING is not re-measured until she has stood
            -- DECK_SETTLE_TICKS: as she comes to rest his copy is still tiles off her (lag, his client's
            -- prediction running ahead of ours while braking), and the old code dropped him right there.
            -- After that his point is re-measured in plan, as for anybody standing on a car.
            if cur.riding then cur.riding, cur.stopAt = nil, ServerTrain.ticks end
            local settled = not cur.stopAt or ServerTrain.ticks - cur.stopAt >= ServerTrain.DECK_SETTLE_TICKS
            local r2, i2, u2, pose, g
            if settled then r2, i2, u2, pose, g = ServerTrain.deckFindClaim(x, y, cur.id) end
            if r2 then
                local px, pw = Int.toLocal(pose, x, y)
                local dz = Int.standZ(g, pose, px, pw)
                pcall(function() pl:setZ(dz) end)
                if RR.SeatHold then RR.SeatHold.hold(pl, dz) end
                local lu, lw = Int.ridePin(g, px, pw)
                ServerTrain.decks[oid] = { rec = r2, i = i2, id = u2.id, u = lu, w = lw, z = dz, name = cur.name }
            elseif not settled then
                local gg = Int.geom(u.kind)
                local pp = gg and RR.CarDoor.drawnPose(Body.trainPose(r, i), u.f == true)
                local dz = pp and Int.standZ(gg, pp, cur.u or 0, cur.w or 0)
                if dz then
                    cur.z = dz
                    pcall(function() pl:setZ(dz) end)
                    if RR.SeatHold then RR.SeatHold.hold(pl, dz) end
                end
            else
                local why = claim and "standing: off the car in plan" or "standing: off the car in plan, no fresh claim"
                ServerTrain.deckDrop(oid, cur, why, pl)
            end
        elseif z and fz < 0.85 and not jumped and not seated then
            local r2, i2, u2, pose, g
            local byClaim = false
            if claim then
                -- phase 9-0: the car his client names, re-measured in PLAN (his height is not on the wire)
                if claim.id then
                    r2, i2, u2, pose, g = ServerTrain.deckFindClaim(x, y, claim.id)
                    -- #11: on a MOVING car his lagging copy cannot pass the plan -- the claim decides
                    if not r2 and ServerTrain.RIDE_CLAIM_MOVING then
                        local rm, im, um = ServerTrain.findCar(claim.id)
                        local gm = um and Int.geom(um.kind)
                        if gm and ServerTrain.deckMoving(rm) then
                            r2, i2, u2, g = rm, im, um, gm
                            pose = RR.CarDoor.drawnPose(Body.trainPose(rm, im), um.f == true)
                            if pose then
                                byClaim = true
                                ServerTrain.deckRelatched = ServerTrain.deckRelatched + 1
                            else
                                r2 = nil
                            end
                        end
                    end
                end
            elseif not speaks or ServerTrain.HEIGHT_RULE_SPEAKERS then
                -- THE HEIGHT RULE IS FOR A CLIENT THAT NEVER CLAIMS (an older build). One that speaks says
                -- "on" every CLAIM_BEAT_MS while on a car and "off" ONCE, so after DECK_CLAIM_TTL he has no
                -- fresh claim and stands on nothing -- and the height rule used to latch him anyway wherever
                -- his copy's z happened to match a deck (testbed 2026-11-05: walking her walkway beside a
                -- caboose coupled at her end, latched on the caboose -- RR_ServerLocoWalk holds his copy at
                -- the walkway's height, which the wire's byte z never gave this rule -- and nothing could
                -- end the ride: only his word ends one, and his client did not know of it).
                -- Knob HEIGHT_RULE_SPEAKERS = true (the old rule for everybody, for an A/B).
                r2, i2, u2, pose, g = ServerTrain.deckFind(x, y, z, fz <= 0.15)
            end
            if r2 then
                local px, pw = Int.toLocal(pose, x, y)
                -- his point in the car's frame, kept for the ride (5c-2): the last standing tick's
                local lu, lw = Int.ridePin(g, px, pw)
                -- his own point's height; latched by the claim alone his point is tiles off, so the pinned one
                local dz = byClaim and Int.standZ(g, pose, lu, lw) or Int.standZ(g, pose, px, pw)
                pcall(function() pl:setZ(dz) end)
                if RR.SeatHold then RR.SeatHold.hold(pl, dz) end
                local nm = nil
                pcall(function() nm = pl:getUsername() end)
                ServerTrain.decks[oid] = { rec = r2, i = i2, id = u2.id, u = lu, w = lw, z = dz, name = nm }
            elseif cur then
                ServerTrain.deckDrop(oid, cur, "no claim: off the deck by height", pl)
            else
                ServerTrain.decks[oid] = nil
            end
        elseif cur then
            ServerTrain.deckDrop(oid, cur, jumped and "jumped" or "no claim: off the deck by height", pl)
        end
    end
    for oid, d in pairs(ServerTrain.decks) do
        if not online[oid] then ServerTrain.deckDrop(oid, d, "not online") end
    end
    for oid in pairs(ServerTrain.deckClaims) do
        if not online[oid] then ServerTrain.deckClaims[oid] = nil end
    end
    for oid in pairs(ServerTrain.deckClaimers) do
        if not online[oid] then ServerTrain.deckClaimers[oid] = nil end
    end
end

-- deckFall(player, args): cardeckout { car, run, sprint } -> the roll, the injury, the answer
function ServerTrain.deckFall(player, args)
    local Int = RR.CarInterior
    local rec, i, u = ServerTrain.findCar(args and args.car)
    if not (rec and u and Int and Int.geom(u.kind)) then return false end
    -- he must be at that car: within its length and a few tiles of its wall line
    local d = ServerTrain.unitHullDistance(rec, i, player:getX(), player:getY())
    if not d or d > 3 then return false end
    local ctx = { running = args.run == true, sprinting = args.sprint == true }
    pcall(function() ctx.clumsy = player:hasTrait(CharacterTrait.CLUMSY) == true end)
    pcall(function() ctx.graceful = player:hasTrait(CharacterTrait.GRACEFUL) == true end)
    pcall(function() ctx.heavy = player:getMoodles():getMoodleLevel(MoodleType.HEAVY_LOAD) >= 2 end)
    local function rnd()
        local r = 0.5
        pcall(function() r = ZombRandFloat(0, 1) end)
        return r
    end
    local fell, inj = Int.fallOutcome(rnd(), rnd(), rnd(), rnd(), rnd(), ctx)
    if inj then
        pcall(function()
            local part = player:getBodyDamage():getBodyPart(BodyPartType.FromString(inj.part))
            if inj.kind == "scratch" then part:setScratched(true, true)
            else part:setAdditionalPain(part:getAdditionalPain() + inj.pain) end
        end)
        pcall(function() sendDamage(player) end)
    end
    ServerTrain.deckFalls = ServerTrain.deckFalls + 1
    sendServerCommand(player, "RailroaderMP", "cardeckfall", { car = u.id, fell = fell and true or nil,
                      part = inj and inj.part or nil, kind = inj and inj.kind or nil })
    print(string.format("[Railroader] %s walked out of car %s without E: %s%s", tostring(player:getUsername()),
                        tostring(u.id), fell and "FELL" or "on his feet",
                        inj and (", " .. inj.kind .. " on " .. inj.part) or ""))
    return true
end

-- deckJump(player, args): cardeckjump { car, run, sprint } -- he jumped off a moving car (5c-2).
-- Priced HERE on this server's speed of the car: below JUMP_V the walk-out's light roll, from it up
-- vanilla's car crash with that speed as delta-v and no cab round him (RR_CrewInjury).
function ServerTrain.deckJump(player, args)
    local Int = RR.CarInterior
    local rec, i, u = ServerTrain.findCar(args and args.car)
    if not (rec and u and Int and Int.geom(u.kind)) then return false end
    local oid
    pcall(function() oid = player:getOnlineID() end)
    local cur = oid and ServerTrain.decks[oid]
    -- he must be ON that car: latched on it, or (a latch lost to a packet race) within reach of it
    if not (cur and cur.id == u.id) then
        local d = ServerTrain.unitHullDistance(rec, i, player:getX(), player:getY())
        if not d or d > 3 then return false end
    end
    if oid then
        ServerTrain.deckDrop(oid, cur, "jumped", player)
        ServerTrain.deckJumpedAt[oid] = ServerTrain.ticks
        ServerTrain.jumpGrace[oid] = { id = u.id, t = ServerTrain.ticks }   -- run 4 #21
    end
    if RR.SeatHold then RR.SeatHold.ground(player) end
    return ServerTrain.jumpPrice(player, math.abs(rec.drive and rec.drive.v or 0), args,
                                 "jumped off car " .. tostring(u.id), u.id)
end

-- jumpPrice(player, v, args, why, carId) -> true: the price of a jump off a moving unit at v m/s, rolled
-- HERE (his body damage is the server's) and answered `cardeckfall` -- one definition for a car's deck
-- (deckJump, 5c-2) and her walkway (RR_ServerLocoWalk.jump, Task 3.H W7d). Under JUMP_V the walk-out's
-- light roll, from it up vanilla's car crash with no cab round him (RR_CarInterior.C.JUMP_PROTECTION).
function ServerTrain.jumpPrice(player, v, args, why, carId)
    local Int = RR.CarInterior
    if not Int then return false end
    args = args or {}
    local crash = Int.jumpKind(v) == "crash"
    local fell, inj, dmg = true, nil, nil
    if crash then
        dmg = RR.CrewInjury and RR.CrewInjury.hurt(player, v, false, why, Int.C.JUMP_PROTECTION)
    else
        local ctx = { running = args.run == true, sprinting = args.sprint == true }
        pcall(function() ctx.clumsy = player:hasTrait(CharacterTrait.CLUMSY) == true end)
        pcall(function() ctx.graceful = player:hasTrait(CharacterTrait.GRACEFUL) == true end)
        pcall(function() ctx.heavy = player:getMoodles():getMoodleLevel(MoodleType.HEAVY_LOAD) >= 2 end)
        local function rnd()
            local r = 0.5
            pcall(function() r = ZombRandFloat(0, 1) end)
            return r
        end
        fell, inj = Int.fallOutcome(rnd(), rnd(), rnd(), rnd(), rnd(), ctx)
        if inj then
            pcall(function()
                local part = player:getBodyDamage():getBodyPart(BodyPartType.FromString(inj.part))
                if inj.kind == "scratch" then part:setScratched(true, true)
                else part:setAdditionalPain(part:getAdditionalPain() + inj.pain) end
            end)
            pcall(function() sendDamage(player) end)
        end
    end
    ServerTrain.deckJumps = ServerTrain.deckJumps + 1
    sendServerCommand(player, "RailroaderMP", "cardeckfall", { car = carId, fell = fell and true or nil,
                      part = inj and inj.part or nil, kind = inj and inj.kind or nil, jump = true,
                      crash = crash or nil, v = math.floor(v * 100 + 0.5) / 100, dmg = dmg })
    print(string.format("[Railroader] %s %s at %.2f m/s: %s", tostring(player:getUsername()),
                        tostring(why), v, crash and string.format("car-crash damage %s", tostring(dmg))
                        or ((fell and "FELL" or "on his feet") .. (inj and (", " .. inj.kind .. " on " .. inj.part) or ""))))
    return true
end

--------------------------------------------------------------------------
-- A BOARDER KILLED ON A CAR'S DECK GOES INTO THE HOLD, AND THE SERVER PUTS IT THERE (step 5d,
-- 2026-09-28, owner's decision 12.4.5, audit Z6). The hold is the server's (RR_ServerHold), so the
-- client that owned the zombie only says WHERE its body lies (`carcorpse { car, x, y }`); the server
-- finds the IsoDeadBody itself, over that car's deck, and does vanilla's deadBody/addBody
-- (ClientCommands.lua:431): the body becomes an item and goes into the nearest section with room,
-- told to the clients with sendAddItemToContainer.
--   becomeCorpseItem(FALSE) -- read in the LIVE jar: IsoDeadBody.becomeCorpseItem(Z) hands the flag to
--   IsoGridSquare.removeCorpse, which on a server sends RemoveCorpseFromMap to the clients ONLY when
--   it is false. Singleplayer passes true (vanilla's own caller there); here true would leave the
--   body lying on every client's screen after it went into the hold.
-- No room, or the hold not laid out: the body stays where it lies (singleplayer drops it outside a
-- doorway -- a corpse is not moved here).
--------------------------------------------------------------------------
ServerTrain.CORPSE_TO_HOLD = true
ServerTrain.corpseStowed, ServerTrain.corpseMissed = 0, 0
ServerTrain.CORPSE_REACH = 1.5     -- tiles from the point the owner reported
function ServerTrain.carCorpse(player, args)
    local Int, Bd = RR.CarInterior, RR.CarBoard
    if not ServerTrain.CORPSE_TO_HOLD then return false end
    local rec, i, u = ServerTrain.findCar(args and args.car)
    if not (rec and u and Int and Bd and RR.ServerHold and RR.ServerHold.containers and RR.Hold) then return false end
    local g = Int.geom(u.kind)
    local x, y = tonumber(args.x), tonumber(args.y)
    if not (g and x and y) then return false end
    local near = ServerTrain.unitHullDistance(rec, i, player:getX(), player:getY())
    if not near or near > 30 then return false end
    local pose = RR.CarDoor.drawnPose(Body.trainPose(rec, i), u.f == true)
    if not pose then return false end
    local function miss(why)
        ServerTrain.corpseMissed = ServerTrain.corpseMissed + 1
        print(string.format("[Railroader] a boarder's body on car %s stays where it lies: %s", tostring(u.id), why))
        return false
    end
    -- 9e: a caboose's body goes into the body buffer on its anchor, tagged to go back on the floor at the
    -- next stop (RR_ServerCaboose); every client that saw her move off asks, so a body already taken by the
    -- first ask is no miss
    local SCab = RR.ServerCaboose
    local cab = SCab and SCab.takesBodies and SCab.takesBodies(u)
    if cab and SCab.isRepeat and SCab.isRepeat(u, x, y) then SCab.noteDup(); return false end
    local body, best = nil, nil
    local cell = getCell()
    local lz = math.floor(pose.z or 0)
    local r2 = ServerTrain.CORPSE_REACH * ServerTrain.CORPSE_REACH
    for dx = -2, 2 do
        for dy = -2, 2 do
            local sq = cell and cell:getGridSquare(math.floor(x) + dx, math.floor(y) + dy, lz)
            local objs
            if sq then pcall(function() objs = sq:getStaticMovingObjects() end) end
            for k = 0, (objs and objs:size() or 0) - 1 do
                local o = objs:get(k)
                if o and instanceof(o, "IsoDeadBody") then
                    local ox, oy = o:getX(), o:getY()
                    local dd = (ox - x) ^ 2 + (oy - y) ^ 2
                    local lu, lw = Int.toLocal(pose, ox, oy)
                    -- the HEIGHT is the client's to judge (RR_EndBoarders asks only for a body at floor
                    -- height, at that body's own point): the server's copy of a boarder's corpse lies at
                    -- z 0 -- the zombie died on its owner's client, and its server copy stood at the
                    -- integer level (testbed 2026-10-15: a strict height test here left every body
                    -- hanging in the air). The nearest body to the reported point is the one asked for.
                    -- a caboose: anywhere ON the car (cabin, doorway, platform, stair -- a boarder killed
                    -- in a doorway falls out onto the platform; testbed 2026-10-15), its own zones
                    local deck
                    if cab and RR.EndBoard and RR.EndBoard.where then
                        local kz = RR.EndBoard.where(g, lu, lw, true, true)
                        deck = RR.EndBoard.onCar(kz)
                        -- ...or within a pad of her outline (run 4 #10: a body's point is not where it stood)
                        if not deck and RR.EndBoard.bodyOnCar then deck = RR.EndBoard.bodyOnCar(g, lu, lw) end
                    else
                        deck = Bd.onDeck(g, lu, lw, Int.C.BODY_R)
                    end
                    if dd <= r2 and deck and (not best or dd < best) then
                        body, best = o, dd
                    end
                end
            end
        end
    end
    if not body then
        if cab then SCab.noteDup(); return false end
        return miss("no body over its deck near the reported point")
    end
    if cab and SCab.stowBody(u, pose, body) then
        if SCab.noteTaken then SCab.noteTaken(u, x, y) end
        ServerTrain.corpseStowed = ServerTrain.corpseStowed + 1
        print(string.format("[Railroader] a body on caboose %s's floor: into its body buffer, back on the floor at the next stop (asked by %s)",
                            tostring(u.id), tostring(player:getUsername())))
        return true
    end
    local list, st = RR.ServerHold.containers(rec, i, u)
    local n = st and st.n
    -- a caboose's body is asked for the moment the car MOVES OFF (2026-10-15: it lies on the floor
    -- until then), when the hold is already taken in: its containers are then the anchor's
    if not list and RR.ServerHold.bagFor then
        list = RR.ServerHold.bagFor(rec, i, u)
        n = 0
        for k in pairs(list or {}) do if type(k) == "number" and k > n then n = k end end
    end
    if not list then return miss("its hold is not laid out") end
    local lu = Int.toLocal(pose, body:getX(), body:getY())
    local c, sec = nil, nil
    for _, k in ipairs(Bd.sectionOrder(g, n, lu, RR.Hold.sectionU)) do
        local cc = list[k]
        local w = 0
        if cc then pcall(function() w = cc:getAvailableWeightCapacity() end) end
        if cc and Bd.corpseFits(w) then c, sec = cc, k; break end
    end
    if not c then return miss("the hold is full") end
    local item
    pcall(function() item = body:becomeCorpseItem(false) end)
    if not item then return miss("the body would not become an item") end
    pcall(function() c:AddItem(item) end)
    pcall(function() sendAddItemToContainer(c, item) end)
    ServerTrain.corpseStowed = ServerTrain.corpseStowed + 1
    print(string.format("[Railroader] a boarder killed on car %s's deck: its body into hold section %d (asked by %s)",
                        tostring(u.id), sec, tostring(player:getUsername())))
    return true
end

-- THE ADMIN CHAT COMMANDS, moved out of `command` on 2026-10-12: under -debug Kahlua
-- refuses a function that DECLARES its 201st local (blocks never freed), and `command`
-- reached 202 -- the whole file failed to compile on a -debug client. A table field, so
-- the main chunk spends no local on it.
function ServerTrain.adminCommand(player, args)
    -- THE SERVER'S HALF OF THE ADMIN CHAT COMMANDS (2026-08-17, MP-beta findings (A)
    -- and the tooling failure behind it). The evening ran with a BLIND server half:
    -- RR.ServerTrain.debugDump / debugRerail exist and are correct, and a dedicated
    -- server's console does not accept Lua, so nothing could call them. Verified in the
    -- decompile that there is no way to fix that on the server side: the only Lua entry
    -- point GameServer offers is OnClientCommand (GameServer:2413), and a chat slash
    -- command never reaches Lua at all -- ISChat:onCommandEntered hands any "/..." to
    -- SendCommandToServer and the Java command framework (zombie.commands), which is
    -- not extensible from Lua. So the command is TYPED on a client (RR_AdminChat) and
    -- ARRIVES here, which is also the better shape: the admin does not need a console.
    --
    -- It deliberately sits ABOVE the byId/near block below. `near()` is right for a
    -- driver's controls and wrong for recovery: the wreck an admin has to lift may be
    -- the one he cannot reach, and a dump about locomotives he is standing next to is
    -- not a diagnostic. Everything here is admin-gated instead.
    if not isAdminPlayer(player) then reject(player, "IGUI_RR_Reject_NotAdmin"); return end
    local op = tostring(args.op or "")
    if op == "dump" then
        local lines = ServerTrain.dumpLines()
        print("[Railroader] admin dump requested by " .. tostring(player:getUsername()))
        for _, line in ipairs(lines) do print("  " .. line) end
        sendServerCommand(player, "RailroaderMP", "adminDump", { lines = lines })
        return
    end
    -- op "chain": take the invisible collider chain down, or put it back.
    --
    -- THE DIAGNOSTIC THAT WAS MISSING ALL SESSION (2026-08-21). The judder beside a
    -- derailed locomotive is the engine shoving the player off our segments -- they
    -- are IsoAnimals, and `separate()` is not ours to switch off. Every client knob
    -- therefore missed it, and the only way to test the chain was to guess. This is
    -- the switch: `/rrchain off` empties it, `/rrchain on` rebuilds it, and the answer
    -- arrives in the time it takes to walk past her twice.
    --
    -- Admin-gated like everything else in this block, and deliberately NOT persisted:
    -- it is a probe, and a server restart puts the world back the way it was.
    -- op "debug": THE SERVER'S OWN VERBOSE TRACE (defect (AG), 2026-08-26).
    --
    -- `/rrdebug on` set `RR.dbgLog` on the machine that typed it and stopped there --
    -- no packet, and no `op` here to receive one. So the THIRTEEN dbg() lines in this
    -- file could not be switched on during an evening at all, and five of them are the
    -- ones defect (X) needs (`seat N CLAIMED`, `no recorded username`, `returning ...
    -- to his seat`, `is back in the cab`, `claim dropped`). The second beta evening
    -- ran 31 driver seatings across five clients and the server printed exactly ZERO
    -- `[Railroader-dbg]` lines -- the same count as the first evening, for the same
    -- reason, which is why (X)'s one in-game pass could collect none of them.
    --
    -- This file's own header still advises the impossible route -- "RR.dbgLog = true
    -- in the server console" -- and there is no server console to type it in: a
    -- dedicated server takes no Lua, which is the whole reason the chat verbs exist.
    -- `/rrchain` right below says so in as many words and wires itself correctly; this
    -- is the same shape, and it was the one verb that only did half of it.
    --
    -- It ANSWERS with what it set. An admin who types a diagnostic and gets silence
    -- cannot tell "it landed" from "this server is an older build", which is the
    -- distinction the whole evening then rests on.
    if op == "debug" then
        local want = tostring(args.what or "")
        local msg
        if want == "on" or want == "off" then
            RR.dbgLog = (want == "on")
            msg = "server netcode trace " .. want .. " -- lines are tagged"
                  .. " [Railroader-dbg] in the SERVER log"
        else
            msg = "usage: /rrdebug on | off"
        end
        print("[Railroader] admin: " .. msg .. " (requested by "
              .. tostring(player:getUsername()) .. ")")
        sendServerCommand(player, "RailroaderMP", "adminSaid", { text = msg })
        return
    end
    -- op "spawn": PUT A LOCOMOTIVE BACK IN THE WORLD (server admin `localhost_ru`,
    -- 2026-09-10). He deleted his, and there was no way to get one back.
    --
    -- IT IS A REAL DEAD END AND NOT AN OVERSIGHT, which is worth stating because the
    -- shape of the fix follows from it. A locomotive is spawned in exactly one place
    -- -- the `ready` handler -- and only `if #ServerTrain.active == 0 and not
    -- worldSpawned()`. `markSpawned()` is written the moment she is created and is
    -- never cleared by anything, so once a world has had its one locomotive that
    -- branch is shut for the life of the save. Delete her and every later join prints
    -- "saved locomotive exists but its chunk is not loaded yet" -- correct behaviour
    -- telling the truth about a flag, for ever. A restart does not help: the flag is
    -- in the save. That is the whole of his report.
    --
    -- WHY IT REFUSES WHEN A RECORD EXISTS, AND WHY THAT REFUSAL CANNOT BE CLEVER.
    -- The server cannot tell "deleted" from "parked in an unstreamed chunk": both are
    -- a record with `_unloaded` set and no animal in the loaded cell, and that is
    -- the ORDINARY state of a locomotive nobody is standing near. Guessing wrong
    -- makes a SECOND locomotive, and `reacquire`'s duplicate sweep then removes one
    -- of the two -- possibly the players' own, with its fuel, its repairs and its cab
    -- full of gear. So the server states what it knows, by id and by position, and
    -- the human -- who is the only one who knows whether he deleted her -- says
    -- `force`. Same division of labour as `-AllowNonPublic` in the packer.
    --
    -- WHERE SHE APPEARS: under the man who typed it, snapped to the nearest rails and
    -- pointing the way he faces. Not the depot, deliberately -- `addAnimal` needs a
    -- LOADED chunk, and the one square on a dedicated server that is loaded by
    -- definition is the one an admin is standing on. He can walk (or teleport) to the
    -- shed if that is where he wants her; there is nothing to teach him about a
    -- destination he chose himself.
    if op == "spawn" then
        local what  = tostring(args.what or ""):lower()
        local fresh = string.find(what, "fresh", 1, true) ~= nil
        local force = string.find(what, "force", 1, true) ~= nil
        local who   = tostring(player:getUsername())
        local msg

        local existing = {}
        for _, e in ipairs(ServerTrain.active) do
            local px, py = 0, 0
            pcall(function() px, py = e.animal:getX(), e.animal:getY() end)
            -- IS THE ANIMAL ACTUALLY THERE? `_unloaded` says only that we did not
            -- find her in the loaded cell last scan, which a deleted locomotive and
            -- one parked three thousand tiles away say identically. `findAnimal` asks
            -- the cell by id right now, so "in the world" and "not in the world" are
            -- two different words in the answer instead of one hedged one.
            local live = (e.animal ~= nil) and (findAnimal(e.id) ~= nil)
            existing[#existing + 1] = string.format("%s at (%.0f,%.0f) [%s]%s",
                tostring(e.id), px, py,
                live and "in the world here" or "not in the loaded cell -- deleted, or"
                        .. " simply parked out of range; from here those look the same",
                e.derailed and " [DERAILED]" or "")
        end

        if #existing > 0 and not force then
            msg = "refused: this world already has " .. tostring(#existing)
                  .. " locomotive(s) -- " .. table.concat(existing, "; ")
                  .. ". A locomotive in an unstreamed chunk looks exactly like a"
                  .. " deleted one from here, so if you are sure she is gone, type"
                  .. " /rrspawn force."
            print("[Railroader] admin spawn " .. msg .. " (requested by " .. who .. ")")
            sendServerCommand(player, "RailroaderMP", "adminSaid", { text = msg })
            return
        end

        -- FORCE DROPS THE OLD RECORDS FIRST, or `add` would hand the caller the one
        -- it already has (its first line) and answer a recovery with silence. The
        -- wall comes down with each of them: an orphaned collider chain is a row of
        -- invisible blockers on the rails, which is (2.L)'s own lesson.
        if #existing > 0 then
            print("[Railroader] admin spawn: FORCED by " .. who .. " -- dropping "
                  .. tostring(#existing) .. " existing record(s): "
                  .. table.concat(existing, "; "))
            for i = #ServerTrain.active, 1, -1 do
                local e = ServerTrain.active[i]
                -- DECISION 7 (4d): her cars are players' property -- they stay standing where
                -- they are, as cuts, before her record goes. Her save forgets them with it, so
                -- the retired animal found later has nothing left to hand over twice.
                local okC, nC = pcall(CutSys.carsToCuts, e, "the cars of retired locomotive " .. tostring(e.id))
                if okC and (nC or 0) > 0 then
                    print("[Railroader] admin spawn: locomotive " .. tostring(e.id) .. "'s cars are"
                          .. " left standing as " .. tostring(nC) .. " cut(s)")
                elseif not okC then
                    print("[Railroader] admin spawn: leaving locomotive " .. tostring(e.id)
                          .. "'s cars as cuts FAILED -- " .. tostring(nC))
                end
                if e.animal then pcall(function() e.animal:getModData().rrConsist = nil end) end
                if Collision and Collision.removeWall then
                    pcall(function() Collision.removeWall(e) end)
                end
                ServerTrain.byId[e.id] = nil
                table.remove(ServerTrain.active, i)
            end
        end

        -- AND THE ANIMAL IS NOT THE RECORD (`localhost_ru`'s own question, 2026-09-11:
        -- *he deleted her, and nobody knows how -- the IsoAnimal may still be out
        -- there*). Dropping a record leaves whatever is standing in the world exactly
        -- where it was, and the first player to walk past it hands `adopt` a second
        -- authoritative locomotive. Two answers, because they cover different ground:
        --
        --   * the GENERATION bump, below, which reaches every chunk this server will
        --     ever stream in, at no cost and with no search; and
        --   * this sweep, which reaches only the LOADED cell and is what the admin
        --     standing here can SEE. It is not redundant: it also catches an animal of
        --     our breed that has lost `md.rrLoco` entirely -- invisible to the
        --     generation test, which is gated on that flag, and invisible to
        --     `reacquire`, which is gated on it too. If he broke her by editing her
        --     modData, this is the half that clears the corpse.
        local swept = 0
        do
            local list
            pcall(function() list = getCell() and getCell():getAnimals() end)
            for index = 0, (list and list:size() or 0) - 1 do
                local a = list:get(index)
                local ty
                pcall(function() ty = a:getAnimalType() end)
                if ty == "rr_loco" and not ServerTrain.byId[a:getAnimalID()] then
                    -- her cars stay standing too (decision 7), found in the save she carries
                    pcall(CutSys.retiredCars, a, a:getModData(), findAnimal)
                    removeAnimal(a)
                    swept = swept + 1
                end
            end
        end
        if swept > 0 then
            print("[Railroader] admin spawn: swept " .. tostring(swept)
                  .. " locomotive animal(s) standing here that no record owned")
        end

        -- WHERE THE RAILS ARE, measured before anything is created: an admin standing
        -- in a field would otherwise get a locomotive built at his feet and then
        -- teleported to whatever the graph found, which is a worse answer than a
        -- refusal that names the distance.
        local baseId = RR.Routes.DEFAULT_ID
        local loc = nearestRail(baseId, player:getX(), player:getY())
        if not loc then
            msg = "refused: no track network is loaded on this server -- nothing to put her on."
        elseif loc.d > SPAWN_NEAR_TILES then
            msg = string.format("refused: the nearest rails are %.0f tiles away"
                .. " (limit %d) -- stand on the track where you want her.",
                loc.d, SPAWN_NEAR_TILES)
        end
        if msg then
            print("[Railroader] admin spawn " .. msg .. " (requested by " .. who .. ")")
            sendServerCommand(player, "RailroaderMP", "adminSaid", { text = msg })
            return
        end

        -- Her heading is HIS heading, so she comes out lying the way he is looking
        -- rather than on the graph's arbitrary (1,0). Guarded: it is cosmetic, and a
        -- missing vector must not cost the recovery.
        local at = { x = player:getX(), y = player:getY(), z = player:getZ() or 0 }
        pcall(function()
            local v = player:getForwardDirection()
            if v then at.dirX, at.dirY = v:getX(), v:getY() end
        end)

        -- THE BUMP IS ON EVERY SPAWN AND NOT ONLY ON `force`, and that is the
        -- commonest case rather than the exotic one: after a restart the records are
        -- gone, `/rrspawn` needs no `force` at all, and the locomotive he deleted may
        -- still be lying in an unstreamed chunk with her flag intact. An admin spawn
        -- IS the statement that whatever came before is not this world's locomotive.
        -- It must happen BEFORE `add`, because `add` stamps the new one with it.
        local gen = bumpWorldGen()
        local e = add(baseId, 0, { at = at, fresh = fresh })
        if not e then
            msg = "refused: the locomotive could not be created here (is the chunk"
                  .. " loaded, and does `rr_loco` exist in this build?) -- see the server log."
            print("[Railroader] admin spawn " .. msg .. " (requested by " .. who .. ")")
            sendServerCommand(player, "RailroaderMP", "adminSaid", { text = msg })
            return
        end
        broadcastStates()
        local px, py = 0, 0
        pcall(function() px, py = e.animal:getX(), e.animal:getY() end)
        -- `fuel` IS LITRES AND NOT A FRACTION -- the first cut of this line printed
        -- it as a percentage and answered a recovery with "fuel 60000%". A read-out
        -- with the wrong unit is how an admin learns to distrust the whole line.
        local cap = (RR.Engine and RR.Engine.C and RR.Engine.C.FUEL_CAP) or 600
        msg = string.format("locomotive %s put on the rails at (%.0f,%.0f) -- %s;"
            .. " fuel %.0f%% (%.0f of %.0f), battery %.0f%%, diesel %.0f%%,"
            .. " condition %.0f%%. Generation " .. tostring(gen)
            .. ": any older locomotive still in this world is retired and will be"
            .. " removed the moment her chunk loads.",
            tostring(e.id), px, py,
            fresh and "FRESH (admin recovery)" or "rolled as a world find",
            (e.engine.fuel or 0) / cap * 100, e.engine.fuel or 0, cap,
            (e.engine.battery or 0) * 100,
            (e.engine.fuelQuality or 0) * 100, (e.engine.condition or 0) * 100)
        print("[Railroader] admin spawn: " .. msg .. " (requested by " .. who .. ")")
        sendServerCommand(player, "RailroaderMP", "adminSaid", { text = msg })
        return
    end
    -- op "car": /rrcar add [n] | del | max <n> | cond <0..1>  (step 4a; cond 4c).
    -- WHICH TRAIN: the one he is aboard, else the nearest locomotive within FAR_RANGE of
    -- him -- an admin standing beside her is the whole use, and a train he cannot see is
    -- not one he should be growing.
    if op == "car" then
        local what = tostring(args.what or "")
        local who  = tostring(player:getUsername())
        local msg
        if what == "max" then
            local m = tonumber(args.n)
            if m and m >= 0 then
                ServerTrain.MAX_REACH = m
                msg = string.format("train length limit for this session: %.0f tiles from her centre", m)
            else
                msg = string.format("train length limit is %.0f tiles from her centre (usage: /rrcar max <tiles>)",
                    tonumber(ServerTrain.MAX_REACH) or 0)
            end
        elseif what == "cutdel" then
            -- DEV (4d): take a standing cut out of the world -- the one named, else the nearest
            local c = args.n and CutSys.cutById(tonumber(args.n) or args.n) or nil
            if not c then
                local best
                for _, x in ipairs(ServerTrain.cuts) do
                    local d2 = CutSys.cutD2(x, player:getX(), player:getY())
                    if d2 and d2 <= FAR_RANGE * FAR_RANGE and (not best or d2 < best) then c, best = x, d2 end
                end
            end
            if not c then
                msg = "no standing cut within " .. tostring(FAR_RANGE) .. " tiles of you"
            else
                local n = ServerTrain.deleteCut(c)
                msg = string.format("cut %s deleted -- %d car body(ies) removed", tostring(c.id), n)
            end
        elseif what == "add" or what == "del" or what == "cond" or what == "cut" or what == "ahead" then
            local target = aboard(player)
            if not target then
                local best
                for _, e in ipairs(ServerTrain.active) do
                    if e.animal and not e._unloaded then
                        local dx, dy = player:getX() - e.animal:getX(), player:getY() - e.animal:getY()
                        local d2 = dx * dx + dy * dy
                        if d2 <= FAR_RANGE * FAR_RANGE and (not best or d2 < best) then
                            target, best = e, d2
                        end
                    end
                end
            end
            if not target then
                msg = "no locomotive within " .. tostring(FAR_RANGE) .. " tiles of you"
            elseif (what == "add" or what == "ahead") and not ServerTrain.carKind(args.kind) then
                msg = "refused: " .. tostring(select(2, ServerTrain.carKind(args.kind)))
            elseif what == "add" then
                local _, m = ServerTrain.addCars(target, args.n, ServerTrain.carKind(args.kind),
                    args.skin and tostring(args.skin):sub(1, 24) or nil)
                msg = m
            elseif what == "cond" then
                local _, m = ServerTrain.setCarCond(target, args.n)
                msg = m
            elseif what == "ahead" then
                -- DEV (2026-09-26): a cut of n cars in front of her nose (the 4e run, E2)
                local c, m = ServerTrain.carsAhead(target, args.n, who, ServerTrain.carKind(args.kind),
                    args.skin and tostring(args.skin):sub(1, 24) or nil)
                msg = c and m or ("refused: " .. tostring(m))
            elseif what == "cut" then
                -- DEV (4d): uncouple at joint n (default: the last car), the console split --
                -- no reach, no switch rule; the game action is the Uncouple entry at the joint
                local units = unitList(target)
                local j = tonumber(args.n) or (#units - 1)
                local c, whyC = ServerTrain.split(target, j, who .. " (/rrcar cut)")
                if c then
                    msg = string.format("uncoupled at joint %d: cut %s of %d car(s) left standing; the"
                        .. " train keeps %d unit(s)", j, tostring(c.id), #c.units, #unitList(target))
                    broadcastStates()
                else
                    msg = "refused: " .. tostring(whyC)
                end
            else
                local _, m = ServerTrain.delCar(target)
                msg = m
            end
        else
            msg = "usage: /rrcar add [n] [kind] [livery] | /rrcar del | /rrcar max <n> | /rrcar cond <0..1>"
                  .. " | /rrcar cut [joint] | /rrcar cutdel [id] | /rrcar ahead [n] [kind] [livery]"
        end
        print("[Railroader] admin car: " .. msg .. " (requested by " .. who .. ")")
        sendServerCommand(player, "RailroaderMP", "adminSaid", { text = msg })
        return
    end
    -- op "sight": the sight walls' sprite knob (Task 3.G) -- "own" (our textureless tiles) or "vanilla",
    -- for every kind or the rows named (`kinds`: "sight glass room roof" / "W N gW gN cW cN R"). The
    -- server LAYS the walls in multiplayer and a dedicated server takes no Lua, hence a chat verb.
    -- Session-only: a restart is back on the default (and relays a save's walls to it on load).
    if op == "sight" then
        local SWk = RR.SightWall
        local msg
        -- the car floor markers (Task 3.G, 2026-10-30) ride on the same verb: no rows = walls AND floor,
        -- the row `floor` = the floor markers alone (RR_CarFloor relays its own on the next tick)
        local kindsArg = args.kinds
        local floorMsg
        local CF = RR.CarFloor
        if kindsArg == nil or tostring(kindsArg) == "floor" then
            if CF and CF.setSprites and CF.setSprites(tostring(args.what or "")) then
                floorMsg = "car floor markers -> " .. CF.spriteMode()
            end
        end
        if tostring(kindsArg) == "floor" then
            msg = floorMsg or "usage: /rrsight own|vanilla floor -- the car floor is not loaded or not understood"
        elseif not (SWk and SWk.setSprites) then
            msg = "sight walls are not loaded on this server"
        else
            local moved, kinds = SWk.setSprites(tostring(args.what or ""), args.kinds)
            if moved == nil then
                msg = "usage: /rrsight own|vanilla [sight glass room roof | W N gW gN cW cN R] -- not understood: "
                      .. tostring(kinds)
            else
                msg = string.format("sight walls -> %s for %s: %d standing object(s) relaid; now %s",
                    tostring(args.what), table.concat(kinds, " "), moved, SWk.spriteMode())
            end
            if floorMsg then msg = msg .. "; " .. floorMsg end
        end
        print("[Railroader] admin: " .. msg .. " (requested by " .. tostring(player:getUsername()) .. ")")
        sendServerCommand(player, "RailroaderMP", "adminSaid", { text = msg })
        return
    end
    if op == "chain" then
        local want = tostring(args.what or "")
        local n = 0
        for _, e in ipairs(ServerTrain.active) do
            if want == "off" then
                if Collision and Collision.removeWall then
                    pcall(function() Collision.removeWall(e) end); n = n + 1
                end
            elseif want == "on" then
                if Collision and Collision.onSpawn then
                    pcall(function() Collision.onSpawn(e) end); n = n + 1
                end
            end
        end
        local msg = (want == "off" or want == "on")
            and ("collider chain " .. want .. " for " .. tostring(n) .. " locomotive(s)")
            or "usage: /rrchain on | off"
        print("[Railroader] admin: " .. msg .. " (requested by "
              .. tostring(player:getUsername()) .. ")")
        sendServerCommand(player, "RailroaderMP", "adminSaid", { text = msg })
        return
    end
    -- op "cruise": THE DEBUG RUNAWAY -- she keeps rolling with nobody in the cab.
    --
    -- WHY IT HAD TO EXIST (owner, 2026-08-22). Defect (D)'s ghost carbodies are
    -- strewn along the route ALREADY DRIVEN, so the reading has to be taken on foot,
    -- where she has been, while she is still going. Singleplayer has had this since
    -- the first week -- the gated `G` cruise -- and multiplayer had no equivalent and
    -- could not have one by accident: the server refuses to release a driver above
    -- STOPPED_SPEED, and an empty cab is emergency-braked a tick later. Both of those
    -- rules are right, and this is one admin command that suspends them on purpose.
    --
    -- It does the whole thing in one verb -- arm the cruise AND put the man who typed
    -- it out of the seat -- because the two halves are useless apart: an admin who has
    -- to arm this and then find a second way out of a moving cab is back where he
    -- started. The client is not asked to co-operate: clearing `e.driver` is what
    -- unseats him (RR_MPClient's QUIET DISMOUNT), so no client-side debug key and no
    -- `-debug` launch option is involved.
    --
    -- Admin-gated by the block above and NOT persisted -- like /rrchain, it is a
    -- probe, and a restart puts the world back. It ends by itself when she leaves
    -- every loaded chunk, when somebody takes the controls, and when she derails.
    if op == "cruise" then
        local want = tostring(args.what or "")
        if want ~= "on" and want ~= "off" then
            sendServerCommand(player, "RailroaderMP", "adminSaid",
                { text = "usage: /rrcruise [tiles] [notch] [id] | /rrcruise off [id]" })
            return
        end
        local onlineId = player:getOnlineID()
        local target = args.id and ServerTrain.byId[tonumber(args.id)] or nil
        if not target then
            for _, e in ipairs(ServerTrain.active) do
                if e.driver == onlineId then target = e; break end
            end
        end
        -- ...and with exactly one locomotive on the server there is nothing to
        -- disambiguate. More than one and no id: say so rather than pick.
        if not target and #ServerTrain.active == 1 then target = ServerTrain.active[1] end
        local msg
        if not target then
            msg = (#ServerTrain.active == 0)
                and "the server has no active locomotive"
                or "say which one: /rrcruise " .. want .. " <id> (see /rrdump)"
        elseif want == "off" then
            target._cruise, target._cruiseNotch = nil, nil
            target._cruiseRun, target._cruiseFrom = nil, nil
            msg = "debug cruise OFF for locomotive " .. tostring(target.id)
                .. (target.driver and " (she has a driver -- his levers again)"
                                   or " -- she brakes to a stop")
        elseif target.derailed then
            msg = "locomotive " .. tostring(target.id) .. " is DERAILED -- /rrrerail first"
        elseif target._unloaded then
            msg = "locomotive " .. tostring(target.id) .. " is parked in memory (her chunk"
                .. " is not loaded) -- walk to her first"
        else
            local notch = tonumber(args.notch) or ServerTrain.CRUISE_NOTCH
            notch = math.max(1, math.min(8, math.floor(notch)))
            if Engine and Engine.forceStart then pcall(Engine.forceStart, target.engine) end
            -- THE RUN LENGTH. Default CRUISE_RUN; an explicit 0 is the open-ended
            -- form, kept as a word somebody has to type rather than as what he gets
            -- by forgetting one.
            local run = tonumber(args.run)
            if run == nil then run = ServerTrain.CRUISE_RUN end
            -- THE SIGN IS THE DIRECTION (owner, 2026-10-23): a negative run is a run in reverse. The
            -- reverser cannot be set in the cab first -- stepping out of a standing locomotive centres
            -- it (the empty-cab rule below), so the cruise always found N and went forward.
            local dir = (run < 0) and -1 or ((run > 0 or args.run ~= nil) and 1 or nil)
            run = math.max(0, math.floor(math.abs(run)))
            if dir and math.abs(target.drive.v or 0) > STOPPED_SPEED and dir ~= (target.reverser or 0) then
                sendServerCommand(player, "RailroaderMP", "adminSaid",
                    { text = "locomotive " .. tostring(target.id) .. " is rolling -- stop her before changing direction" })
                return
            end
            if dir then target.reverser = dir end
            target._cruise      = true
            target._cruiseNotch = notch
            target._cruiseRun   = (run > 0) and run or nil
            target._cruiseFrom  = target.distance or 0
            target.throttle, target.brakeInput = notch, 0
            if (target.reverser or 0) == 0 then target.reverser = 1 end
            msg = "debug cruise ON for locomotive " .. tostring(target.id)
                .. " at notch " .. tostring(notch)
                .. ((target.reverser or 0) < 0 and ", REVERSE" or ", forward")
                .. ((run > 0) and (" for " .. tostring(run) .. " tiles, then she stops")
                               or " with NO limit -- only /rrcruise off, a chunk unload,"
                                  .. " a driver or a derailment will stop her")
            if target.driver == onlineId then
                -- The seat is cleared HERE, by the same three calls `release` makes,
                -- because the release path itself would refuse this at any speed --
                -- and a man left `setBlockMovement`-ed beside a departing locomotive
                -- is a worse bug than the one this command is for.
                target.driver = nil
                dropClaim(target, player)
                pcall(function() player:setBlockMovement(false) end)
                pcall(function() player:setCanShout(true) end)
                unshelter(player)
                msg = msg .. " -- you are out of the cab"
            end
        end
        print("[Railroader] admin cruise by " .. tostring(player:getUsername()) .. ": " .. msg)
        sendServerCommand(player, "RailroaderMP", "adminSaid", { text = msg })
        broadcastStates()
        return
    end
    if op == "rerail" then
        -- STEP 4f (F5): every RECORD with bodies -- a train (her, and every car of hers off the
        -- rails) and a standing cut (its cars) -- by ServerTrain.liftRecord, the same lift the
        -- context menu's `rerail` makes. `id` names a locomotive or a cut.
        local id = args.id and tonumber(args.id) or nil
        local done, seen, all = {}, 0, {}
        -- a COPY: records() hands back one scratch list, and a lift sends state that may walk it
        for k, r in ipairs(ServerTrain.records()) do all[k] = r end
        for _, e in ipairs(all) do
            if (not id) or e.id == id then
                seen = seen + 1
                if e.derailed or RR.Train.wrecked(e) then
                    local her, n = ServerTrain.liftRecord(e)
                    if her or n > 0 then
                        done[#done + 1] = string.format("%s %s (%s%d car(s))", e.isCut and "cut" or "locomotive",
                            tostring(e.id), her and "her and " or "", n)
                    end
                end
            end
        end
        local msg
        if #done > 0 then
            msg = "re-railed " .. table.concat(done, ", ")
        elseif seen == 0 then
            msg = id and ("no locomotive or cut with id " .. tostring(id) .. " on the server")
                      or "the server has no active locomotive"
        else
            msg = "nothing to do -- nothing of the " .. tostring(seen) .. " record(s) is off the rails"
        end
        print("[Railroader] admin rerail by " .. tostring(player:getUsername()) .. ": " .. msg)
        sendServerCommand(player, "RailroaderMP", "adminSaid", { text = msg })
        if #done > 0 then broadcastStates() end
        return
    end
    -- AN UNKNOWN OP IS ALMOST ALWAYS A VERSION SKEW, AND IT MUST SAY SO (owner,
    -- 2026-08-22). He typed `/rrcruise` the hour it was written, read the flash of a
    -- halo carrying the word "admin", and reasonably took it for a permission
    -- refusal -- it was this line, from a dedicated server that had been up since
    -- before the command existed. The client half updates when he restarts the game;
    -- the server half does not, and nothing in the answer said which end was old. A
    -- diagnostic that names the wrong cause costs more than one that says nothing.
    print("[Railroader] admin: unknown op '" .. op .. "' from "
          .. tostring(player:getUsername()) .. " -- this server is older than his client")
    sendServerCommand(player, "RailroaderMP", "adminSaid",
        { text = "this server does not know the command '" .. op .. "' -- it is running"
                 .. " an older Railroader than your client (restart the server). This is"
                 .. " NOT a permission refusal: your admin rights were accepted." })
    return
end

--------------------------------------------------------------------------
-- boardRequest(e, player, onlineId, wants) -> true | nil, rejectKey
--
-- THE `board` COMMAND'S BODY (pulled out 2026-10-19 so RR.API.requestBoard calls the same
-- rules through ServerTrain.apiBoard instead of a copy). `wants` is "" (any seat, E's own
-- meaning), "driver" or "passenger". The command's own gates -- the per-locomotive `near()`
-- and the record lookup -- stay in the command and in apiBoard.
--
-- Boarding: speed gate first (a 50 km/h train is not a bus stop), then take the driver seat
-- if free, else the lowest free passenger seat (1..MAX_PASSENGERS). Explicit board also
-- cancels any pending auto-restore claim (v1.0.5) so a player who walked away on purpose is
-- not yanked back when the chunk reloads.
-- A WRECK IS STILL A CAB, AND THIS GATE SAID OTHERWISE (owner, 2026-08-19: *"why can't you
-- sit in the cab of a derailed loco in MP -- we decided earlier that you can, to sleep, or
-- as a shelter"*). Singleplayer has allowed it since the cab systems were built, deliberately
-- and on the record: sleep works derailed (Task 1.O), a derailed loco still shelters (Task
-- 1.P), the cab container is not a special case (Task 1.Q). The server simply refused, and
-- the refusal was defensive rather than decided. Nothing downstream assumed the absence of a
-- rider (`pinSeats` carries riders on wrecks, the client's driving branch is gated on
-- `not e.derailed`, the control command still rejects), so a player who takes the driver's
-- seat of a wreck gets a chair, a roof and a locker, and no throttle. The SPEED gate carries
-- the whole job: a moving train is not a bus stop, and a wreck is not moving.
--------------------------------------------------------------------------
-- viaDoor (Task 3.H W7c, MP testbed 2026-11-03: "I got out onto her walkway on the move and could not get
-- back into the driver's seat -- She is moving too fast to climb aboard"): in through her cab DOOR from its
-- landing (RR_ServerLocoWalk.boardGate has checked he is latched there) he is already ON her, so the speed
-- gate -- written for a man on the ground -- does not apply; singleplayer's W4 lets him back at any speed.
function ServerTrain.boardRequest(e, player, onlineId, wants, viaDoor)
    if not viaDoor and math.abs(e.drive.v or 0) > 5 / 3.6 then return nil, "IGUI_RR_Reject_TooFastBoard" end
    -- Explicit boarding cancels any claim standing for this player (and, below,
    -- any claim on the seat he takes): a man in the cab beats a note about him.
    dropClaim(e, player)
    -- SWITCHING SEATS WHILE ABOARD (2026-08-17, owner's ask after the MP beta).
    -- This used to be a flat "already aboard -> nothing to do", which made the seat
    -- you were given final: a player handed the passenger seat because a mate got
    -- there first stayed a passenger even after the mate stepped off, unless he
    -- climbed down and back up. Vanilla has the same need and answers it with
    -- IGUI_SwitchSeat -- a radial slice in a car, both inside and out
    -- (ISVehicleMenu.lua:85 and :311, both opening the same seat picker) -- so ours
    -- is the cab radial's two slices, and this is the branch behind them.
    --
    -- It is a MOVE, not a release-and-board: releasing first would run the normal
    -- step-off, which puts the player on the ground BESIDE the locomotive, and a
    -- moving train would leave him there. The seat fields are swapped in place and
    -- the pin follows on the next tick.
    local already = (e.driver == onlineId) and "driver"
                 or ((e.passengers and e.passengers[onlineId]) and "passenger")
    if already then
        local want = tostring(wants or "")
        if want == "" or want == already then broadcastStates(); return true end
        if want == "driver" then
            if e.driver then return nil, "IGUI_RR_Reject_DriverTaken" end
            removePassenger(e, onlineId)
            e.driver = onlineId; e._drvCabSent = nil     -- (a fresh seat: his first packet carries the dome as he sees it)
            forgetCmdSeq(e, onlineId)
            rememberName(e, onlineId, player)
            dropClaimOnSeat(e, 0)
            dbg("switch: %s takes DRIVER of loco %s", tostring(onlineId), tostring(e.id))
        else
            -- Leaving the controls: refuse while she is rolling, for the same reason
            -- stepping off does. An unmanned throttle at speed is the server's
            -- problem a tick later (no driver -> emergency brake), and a driver who
            -- can hand himself to the back seat mid-run has found a way to abandon a
            -- moving train without the courtesy stop that E performs.
            if math.abs(e.drive.v or 0) > STOPPED_SPEED then
                return nil, "IGUI_RR_Reject_StopToLeave"
            end
            local seat = passengerSeat(e)
            if not seat then return nil, "IGUI_RR_Reject_SeatsFull" end
            e.driver = nil
            e.throttle, e.brakeInput = 0, 0
            e.passengers = e.passengers or {}
            e.passengers[onlineId] = seat
            rememberName(e, onlineId, player)
            dbg("switch: %s leaves the controls for passenger seat %s of loco %s",
                tostring(onlineId), tostring(seat), tostring(e.id))
        end
        broadcastStates()
        return true
    end
    -- M5: the client may say WHICH seat it is asking for. `nil` keeps the original
    -- rule exactly -- the driver's seat if it is free, otherwise the lowest free
    -- passenger seat -- and that is what the controller's interact prompt sends,
    -- having one button to say it with. The seat is still the server's to give: this
    -- only stops it having to guess the intent.
    local wantsRole = tostring(wants or "")
    if not e.driver and wantsRole ~= "passenger" then
        e.driver = onlineId; e._drvCabSent = nil     -- (a fresh seat: his first packet carries the dome as he sees it)
        -- A hand on the controls ends a debug cruise (2026-08-22): from here on
        -- the levers are his, and a flag that would silently re-open the throttle
        -- the moment he steps off again is a surprise nobody asked for.
        if e._cruise then
            e._cruise, e._cruiseNotch = nil, nil
            print("[Railroader] debug cruise ended: loco " .. tostring(e.id)
                  .. " has a driver again (" .. tostring(player:getUsername()) .. ")")
        end
        forgetCmdSeq(e, onlineId)
        -- WHO he is, not merely which slot he came in on. Recorded here because a
        -- disconnect is noticed long after the player object has left the world.
        rememberName(e, onlineId, player)
        -- ...and whoever's seat this was is no longer owed it: a man in the chair
        -- beats a note about a man who is not.
        dropClaimOnSeat(e, 0)
        dbg("board: %s takes DRIVER of loco %s", tostring(onlineId), tostring(e.id))
    else
        -- He asked for the controls and somebody else has them. Refuse rather than
        -- seat him behind instead: the menu offered him a choice, and honouring the
        -- other half of it silently is the same lie the label was changed to avoid.
        -- The menu is built from a snapshot up to a broadcast interval old, so two
        -- players CAN both be offered the seat and one of them has to be told.
        if wantsRole == "driver" then return nil, "IGUI_RR_Reject_DriverTaken" end
        local seat = passengerSeat(e)
        if not seat then return nil, "IGUI_RR_Reject_SeatsFull" end
        e.passengers[onlineId] = seat
        rememberName(e, onlineId, player)
        dbg("board: %s takes passenger seat %s of loco %s", tostring(onlineId), tostring(seat), tostring(e.id))
        dropClaimOnSeat(e, seat)
    end
    broadcastStates()
    return true
end

local function command(module, name, player, args)
    if module ~= "RailroaderMP" then return end
    args = args or {}
    if name == "dbgState" then
        -- v1.0.15: client heartbeat -- the client console.txt is overwritten on
        -- every relaunch, so the client reports its loco-record view to the ONE
        -- log that survives. Grep the server log for "[Railroader-dbg] CLIENT".
        dbg("CLIENT %s: active=%s ids=[%s] derailed=[%s] pending=%s ride=%s",
            tostring(player and player:getUsername() or "?"), tostring(args.active),
            tostring(args.ids), tostring(args.der), tostring(args.pending), tostring(args.ride))
        return
    end
    -- `rerail` joined this list on 2026-08-31, when it stopped being admin-only: a
    -- command any player can send belongs in the flood guard with the rest of them.
    if name == "control" or name == "switch" or name == "fuel" or name == "rerail" then
        if rateLimited(player) then reject(player, "IGUI_RR_Reject_RateLimit"); return end
    end
    if name == "switch" then
        -- Switches are world objects, not train-bound: any nearby player may throw one. The
        -- PLAYER's half -- is he at the stand -- is here; the WORLD's half (the lock, the state,
        -- the save, the re-anchor, the broadcast) is ServerTrain.throwSwitch, which
        -- RR.API.requestThrowSwitch calls too: one definition (2026-10-19).
        local sw = switchAt(args.baseId, args.switchId)
        if not sw or (args.state ~= "normal" and args.state ~= "reverse") then
            reject(player, "IGUI_RR_Reject_SwitchNotFound")
            return
        end
        local dx, dy = player:getX() - sw.at.x, player:getY() - sw.at.y
        if dx * dx + dy * dy > CONTROL_RANGE * CONTROL_RANGE then
            reject(player, "IGUI_RR_Reject_SwitchTooFar")
            return
        end
        local by; pcall(function() by = player:getOnlineID() end)
        local okS, whyS = ServerTrain.throwSwitch(args.baseId, args.switchId, args.state, by)
        if not okS then reject(player, whyS) end
        return
    end
    if name == "ready" then
        -- Client join handshake: re-acquire any saved loco whose chunk may
        -- have streamed in since the last scan, spawn the depot loco if this
        -- world never had one (worldSpawned -- rrTrainSpawned OR the SP
        -- rrLocoSpawned -- prevents a duplicate when the saved loco's chunk
        -- simply has not loaded yet), then send the full+resync welcome state
        -- for every train + switches + fuel reserves.
        reacquire()
        ensureStations()
        ensureSwitches()
        if #ServerTrain.active == 0 and not worldSpawned() then
            local depot = RR.Spawn and RR.Spawn.DEPOT
            add(depot and depot.routeId, depot and depot.distance)
        elseif #ServerTrain.active == 0 then
            if not readyNoChunkLogged then
                readyNoChunkLogged = true
                print("[Railroader] ready: saved locomotive exists but its chunk is not"
                      .. " loaded yet -- waiting for reacquire instead of spawning a duplicate.")
            end
        end
        local onlineId = player:getOnlineID()
        if not ServerTrain.readyPlayers[onlineId] then
            ServerTrain.readyPlayers[onlineId] = true
            print("[Railroader] client ready: player=" .. tostring(onlineId)
                  .. " locomotives=" .. tostring(#ServerTrain.active))
        end
        ServerTrain.sendTrackTo(player, args.trk)   -- Task 3.E: every graph he lacks, before the state
        sendState(player)
        -- 4d: ...and the cuts near him (decision 5). His client says how many it holds; a count
        -- that disagrees with what we think we told him (a relog, a dropped record, a new
        -- connection on an old slot) starts him again from nothing.
        do
            local told = ServerTrain._cutTold[onlineId]
            local held = 0
            if told then for _ in pairs(told) do held = held + 1 end end
            if args.cuts == nil or tonumber(args.cuts) ~= held then ServerTrain._cutTold[onlineId] = nil end
            CutSys.cutsVisibility(nil, player)
        end
        return
    end
    if name == "resend" then
        -- "I HAVE NO OBJECT FOR HER" -- THE INVISIBLE LOCOMOTIVE, ASKED ABOUT OUT LOUD
        -- (2026-08-24). RR_MPClient reaches this after two seconds of being sent
        -- snapshots for a locomotive it has nothing in its world to draw: the record is
        -- alive there, so her sound, her control stand and her levers all keep working
        -- while the screen is empty, and a relog is the only thing that ever fixed it.
        -- The beta logs measure windows of 18 to 44 seconds, several ended only by that
        -- relog.
        --
        -- The engine's own repair is client-driven and it needs one thing from us: an
        -- animal update mentioning her. AnimalUpdatePacket.parse adds every onlineID it
        -- has no animal for to `requested` and asks the server, which answers with the
        -- full packet that CONSTRUCTS her and calls addToWorld (:158-185, :231-248). An
        -- animal only reaches that stream while it is in `sendToClients` and inside
        -- `connection.RelevantTo` (AnimalSynchronizationManager:124), and it is put on
        -- that list by its own update -- so a locomotive the server is not updating in a
        -- given frame cannot be asked for at all.
        --
        -- `sendExtraUpdateToClients()` is exactly that lever and nothing else: it
        -- re-enters her in AnimalInstanceManager, puts her in `sendToClients`, and sets
        -- the per-connection `extraUpdate` flag that BYPASSES the 800 ms send timer
        -- (IsoAnimal:1200-1210). Read out of the LIVE jar with
        -- tools/mp_spike/readclass.py before it was written -- `transmitStats` is the
        -- reason that is a rule here and not a habit.
        --
        -- WHAT IT DOES NOT DO: it does not move her, does not touch the sim, and cannot
        -- create a locomotive that is not there. If the client goes on asking, the gap is
        -- upstream of this call -- and the client says so after twenty tries, which is the
        -- half of this that turns "she vanished again" into a bounded question.
        --
        -- Rate-limited with the hot commands: it is one call, but it is driven by a
        -- client-side timer and a stuck client would otherwise ask for ever at whatever
        -- rate its build happens to use.
        if rateLimited(player) then return end
        local id = tonumber(args.id)
        local target
        if id then
            for _, e in ipairs(ServerTrain.active) do
                if e.id == id then target = e; break end
            end
        end
        if not (target and target.animal) then
            -- Said, not swallowed: a client asking about a locomotive this server does
            -- not have is a REAL answer to the report -- it means the record on that
            -- client outlived the train, and no animal update was ever going to arrive.
            if not resendUnknownSaid then
                resendUnknownSaid = true
                print(string.format("[Railroader] resend: %s asked for loco %s and this"
                      .. " server has no such locomotive -- his client is holding a record"
                      .. " for a train that is gone.", tostring(player:getUsername()),
                      tostring(args.id)))
            end
            return
        end
        -- FIRST, THE QUESTION THAT DECIDES WHICH BUG THIS IS, and it is one lookup.
        -- The stream that repairs a client is keyed by onlineID and resolved through
        -- `AnimalInstanceManager.get` on BOTH ends (`sendUpdateToClient` skips an id whose
        -- animal is null; the Lua global `getAnimal(id)` is that same map,
        -- LuaManager:3441). So if THIS server has lost her from that map while our record
        -- still holds a perfectly good Java object -- which is exactly what
        -- `IsoAnimal.delete()` leaves behind, and it also broadcasts a deletion to every
        -- client regardless of range (:3413-3421) -- then no animal update can ever
        -- mention her again, the client cannot be repaired by anything, and the ask below
        -- is a no-op. That is a completely different defect from a client that merely
        -- missed a packet, and until now the two looked identical from the outside.
        local onlineId, inRegistry = nil, false
        pcall(function() onlineId = target.animal:getOnlineID() end)
        if onlineId then
            pcall(function() inRegistry = (getAnimal(onlineId) == target.animal) end)
        end
        if not inRegistry then
            print(string.format("[Railroader] resend: loco %s (onlineID %s) IS NOT IN THIS"
                  .. " SERVER'S ANIMAL REGISTRY -- no animal update can name her, so no"
                  .. " client can ever draw her again. This is the terminal case, not a"
                  .. " dropped packet.", tostring(target.id), tostring(onlineId)))
        end
        pcall(function() target.animal:sendExtraUpdateToClients() end)
        -- ...and her collider chain with her, because those are server animals too and a
        -- client that lost the body has very likely lost them: they are invisible, but
        -- they are what a player walks into, and the same one update repairs both.
        if Collision and Collision.wallSegmentsFor then
            for _, u in ipairs(target.units or {}) do
                for _, seg in ipairs(Collision.wallSegmentsFor(u) or {}) do
                    if seg.animal then
                        pcall(function() seg.animal:sendExtraUpdateToClients() end)
                    end
                end
            end
        end
        resendCount = resendCount + 1
        local who = tostring(player and player:getUsername() or "?")
        if resendSaid[who] ~= target.id then
            resendSaid[who] = target.id
            print(string.format("[Railroader] resend: %s cannot see loco %s -- pushing an"
                  .. " extra animal update for her (%d request(s) this session).",
                  who, tostring(target.id), resendCount))
        end
        return
    end
    if name == "resync" then
        -- Ship the retained authoritative snapshots newer than the client's last
        -- accepted tick (empty = everything kept), oldest first, so the client can
        -- replay the gap instead of freezing / extrapolating on stale data.
        local after = tonumber(args.afterTick) or 0
        local out = {}
        local n = ServerTrain.historyN
        local start = math.max(1, n - HISTORY_MAX + 1)
        for i = start, n do
            local st = ServerTrain.history[(i - 1) % HISTORY_MAX + 1]
            if st and st.tick and st.tick > after then out[#out + 1] = st end
        end
        sendServerCommand(player, "RailroaderMP", "history", { entities = out })
        return
    end
    if name == "fuel" and args.op == "depotCan" then
        local ok, reason = service(player, nil, args)
        if not ok then reject(player, reason); return end
        broadcastStates()
        return
    end
    if name == "fuel" and args.car ~= nil then
        -- STEP 4f (F1, F3): a CAR's weld or re-railing pass, addressed by the car's animal id. ABOVE
        -- the byId / near() gate below for the uncoupling's reason (A7): that gate is 12 tiles from
        -- HER centre, a car of a cut has no her at all, and the reach that matters -- to the car's
        -- own hull -- is measured by the op itself. `what` names the op, as for her: a refused pass
        -- ends the client's bar, a refused weld rings the failure cue.
        local okC, whyC, recC = ServerTrain.serviceCar(player, args)
        if not okC then reject(player, whyC, recC and recC.id, args.op); return end
        broadcastStates()
        return
    end
    if name == "rerail" then
        -- THE ONE-CLICK LIFT (v1.0.8; admin-gated again since 2026-09-04 -- RR_MPRules.mayRerail
        -- argues it). Since STEP 4f (F5) it lifts a whole RECORD: a train -- her, and every car of hers
        -- off the rails, where it used to refuse a train whose only wreck was a car -- or a standing
        -- CUT (`cut = <id>`), which has no locomotive at all. So it is answered ABOVE the byId / near()
        -- gate, like the uncoupling (A7): the reach is to the NEAREST UNIT of the record within
        -- CONTROL_RANGE, since a car worth lifting may lie 80 tiles from her centre.
        -- THE ACT IS RATE-LIMITED, NOT JUST THE LOG (2026-08-31): one accepted re-railing re-anchors,
        -- rebuilds the collider chain and broadcasts a full state, so a held button or two men on
        -- one wreck must not run it back to back -- refused OUT LOUD (a silent drop is defect (R)'s
        -- staleness gate over again). `_rerailAt` lives on the record and is never persisted.
        local rec
        if args.cut ~= nil then rec = CutSys.cutById(tonumber(args.cut))
        else rec = ServerTrain.byId[tonumber(args.id)] or CutSys.cutById(tonumber(args.id)) end
        if not rec then reject(player, "IGUI_RR_Reject_NoLoco"); return end
        if not mayRerailPlayer(player) then reject(player, "IGUI_RR_Reject_NoRerail", rec.id); return end
        local px, py = player:getX(), player:getY()
        local d2 = rec.isCut and CutSys.cutD2(rec, px, py) or nearestUnitD2(rec, px, py)
        if aboard(player) ~= rec and (d2 or math.huge) > CONTROL_RANGE * CONTROL_RANGE then
            reject(player, "IGUI_RR_Reject_LocoTooFar", rec.id); return
        end
        if not (rec.derailed or RR.Train.wrecked(rec)) then
            reject(player, "IGUI_RR_Reject_NotDerailed", rec.id); return
        end
        local cool = tonumber(ServerTrain.RERAIL_COOL) or 0
        if cool > 0 and rec._rerailAt and (ServerTrain.ticks - rec._rerailAt) < cool then
            reject(player, "IGUI_RR_Reject_RerailBusy", rec.id); return
        end
        rec._rerailAt = ServerTrain.ticks
        local her, n = ServerTrain.liftRecord(rec)
        throttledLog("rerail:" .. tostring(rec.id),
            string.format("[Railroader] re-railed %s %s (%s%d car(s)) at the request of %s",
                rec.isCut and "cut" or "locomotive", tostring(rec.id), her and "her and " or "", n,
                tostring(player and player:getUsername())))
        -- rerail(e) tells everybody about HER; a lift of cars alone is told to the man who asked
        if not her then sendServerCommand(player, "RailroaderMP", "rerailed", { id = rec.id, cars = n }) end
        broadcastStates()
        return
    end
    if name == "cbtank" then
        -- run 4 #16: a client's copy of a caboose's anchor has no water tank -- re-sync it (RR_ServerCaboose)
        if rateLimited(player) then return end
        if RR.ServerCaboose and RR.ServerCaboose.tankResync then pcall(RR.ServerCaboose.tankResync, player, args) end
        return
    end
    if name == "carcorpse" then
        -- 5d: a boarder killed on a deck -- its body into the hold (the hold is ours)
        if rateLimited(player) then return end
        ServerTrain.carCorpse(player, args)
        return
    end
    if RR.ServerLocoWalk and RR.ServerLocoWalk.COMMANDS and RR.ServerLocoWalk.COMMANDS[name] then
        -- Task 3.H W7: HER walkway (the claim, her doors, the jump, a body on her). Above `near()`: the
        -- module re-measures what it needs itself.
        if rateLimited(player) then return end
        local okL, whyL = RR.ServerLocoWalk.command(name, player, args)
        if not okL and whyL then reject(player, whyL, args and args.id, name) end
        return
    end
    if name == "cardeckjump" then
        -- 5c-2: he jumped off a MOVING car; priced here on our speed of it (his body is ours)
        if rateLimited(player) then return end
        ServerTrain.deckJump(player, args)
        return
    end
    if name == "cbpower" then
        -- Task 3.F phase 9c: a caboose's panel switch (lamps / fridge), from a man in its cabin
        if rateLimited(player) then return end
        if RR.ServerCaboose and RR.ServerCaboose.toggle then pcall(RR.ServerCaboose.toggle, player, args) end
        return
    end
    if name == "cardeck" then
        -- Task 3.F phase 9-0: his client says which car he stands on (nil = none) -- the height the
        -- server cannot see; deckHold re-measures his point in plan. Above `near()`: a car's own business.
        if rateLimited(player) then return end
        ServerTrain.deckClaim(player, args)
        return
    end
    if name == "cardeckout" then
        -- 5c-1: he walked out of a doorway without E; the fall is rolled here (his body is ours)
        if rateLimited(player) then return end
        ServerTrain.deckFall(player, args)
        return
    end
    if name == "cardoor" then
        -- STEP 5a: a car's sliding door. ABOVE the per-locomotive `near()` gate below for the reason
        -- uncoupling is: the door of a sixth car is ~80 tiles from HER centre, and the reach that
        -- matters is to THAT door, which ServerTrain.carDoor measures itself.
        if rateLimited(player) then reject(player, "IGUI_RR_Reject_RateLimit", nil, "cardoor"); return end
        local okD, whyD = ServerTrain.carDoor(player, args)
        if not okD then reject(player, whyD, nil, "cardoor") end
        return
    end
    if name == "cardoorfix" then
        -- Task 3.F phase 8: HANGING A NEW END DOOR on a caboose whose door the zombies broke. Above the
        -- `near()` gate for cardoor's reason; RR_ServerDoorWork.install re-measures all of it.
        if rateLimited(player) then reject(player, "IGUI_RR_Reject_RateLimit", nil, "cardoorfix"); return end
        local okF, whyF = false, "IGUI_RR_CarDoorFar"
        if RR.ServerDoorWork and RR.ServerDoorWork.install then okF, whyF = RR.ServerDoorWork.install(player, args) end
        if not okF then reject(player, whyF, nil, "cardoorfix") end
        return
    end
    if name == "uncouple" then
        -- STEP 4d (D2, A7, decision 2): UNCOUPLING ON A SERVER -- any player, as in singleplayer.
        -- The client's bar (RR_UncoupleAction, 3 game minutes) runs locally and this is its commit.
        -- ABOVE the per-locomotive `near()` gate below on purpose: that gate is 12 tiles from HER
        -- centre, and the joint of a sixth car is ~80 tiles from it (audit A7) -- the reach that
        -- matters is to the JOINT, which the ordered rule measures itself.
        if rateLimited(player) then reject(player, "IGUI_RR_Reject_RateLimit", nil, "uncouple"); return end
        local ok2, why2 = ServerTrain.uncouple(player, args)
        if not ok2 then reject(player, why2, tonumber(args.id), "uncouple"); return end
        broadcastStates()
        return
    end
    if name == "admin" then
        ServerTrain.adminCommand(player, args)
        return
    end
    local e = ServerTrain.byId[tonumber(args.id)]
    if not e then reject(player, "IGUI_RR_Reject_NoLoco"); return end
    -- A MAN THIS SERVER HAS SEATED IN THAT CAB IS NEAR IT BY DEFINITION (MP beta defect
    -- (BD), 2026-09-06). `near` measures the SERVER'S copy of his position against the
    -- locomotive -- and that copy comes from his own client, because
    -- `PlayerPacket.processServer` relays the owner's packet rather than broadcasting
    -- ours (the rule (X) is built on). So a client whose frames go long stops moving its
    -- own body, tells us so, and this line then refuses the throttle, the brake, the
    -- bell and the release of the driver we are simulating -- `IGUI_RR_Reject_LocoTooFar`
    -- appeared twice in the owner's log WHILE HE WAS DRIVING at notch 5. `pinSeats`
    -- already asserts where he really is; the range test is an anti-teleport rule for
    -- people who are NOT aboard, and it still is for them.
    if not near(player, e) and aboard(player) ~= e then
        reject(player, "IGUI_RR_Reject_LocoTooFar", e.id); return
    end
    local onlineId = player:getOnlineID()
    if name == "bell" then
        -- THE BELL WAS NEVER ON THE WIRE (defect (G), 2026-08-17): the horn had a full
        -- round trip and the bell had nothing, so it rang on the machine that pressed L
        -- and nowhere else. "Two sound layers, two different fates" was exactly right --
        -- one of them simply did not exist here.
        --
        -- Only the DRIVER may ring it, like any other cab control (the seat gate refuses
        -- a passenger client-side; this is the authority). Silencing is not gated the same
        -- way -- see below.
        if e.derailed then reject(player, "IGUI_RR_Reject_Derailed", e.id); return end
        local want = args.on and true or false
        if want and e.driver ~= onlineId then
            reject(player, "IGUI_RR_Reject_DriverSeat", e.id); return
        end
        -- Air: a bell is rung off the compressor, so it needs the diesel -- but only to
        -- START. A ringing bell must always be stoppable, or one left ringing by a driver
        -- who stepped off, died or disconnected would ring for the rest of the session.
        if want and not e.engine.running then reject(player, "IGUI_RR_NoAir", e.id); return end
        if (e.bellOn and true or false) ~= want then
            e.bellOn = want
            sendServerCommand("RailroaderMP", "bell", { id = e.id, on = want })
        end
        return
    end
    if name == "board" then
        -- The body is ServerTrain.boardRequest (2026-10-19): the speed gate, the seat, the
        -- seat switch for a man already aboard -- shared with RR.API.requestBoard, so an
        -- addon's "climb in" meets the same rules as E.
        -- Task 3.H W7c (owner's decision 6): into her cab through a DOOR, latched at that door's landing
        local SLW = RR.ServerLocoWalk
        local viaDoor = false
        if SLW and SLW.boardGate then
            local okG, whyG = SLW.boardGate(e, player, onlineId, args)
            if not okG then reject(player, whyG, e.id); return end
            viaDoor = SLW.enabled ~= false and (args.door == "F" or args.door == "R")
        end
        local okB, whyB = ServerTrain.boardRequest(e, player, onlineId, tostring(args.role or ""), viaDoor)
        if not okB then reject(player, whyB, e.id) end
        if okB and SLW and SLW.afterBoard then SLW.afterBoard(e, player, onlineId, args) end
        return
    end
    if name == "cablight" then
        -- THE DOME IS EVERYBODY'S IN THE CAB (owner, 2026-10-22): the driver or a passenger seated in it
        -- switches it; anybody else is refused at the seat. The state goes out in the snapshots (cb).
        if rateLimited(player) then return end
        local seated = (e.driver == onlineId) or (e.passengers and e.passengers[onlineId] ~= nil)
        if not seated then reject(player, "IGUI_RR_Reject_DriverSeat", e.id); return end
        e.lightState.cab = args.on and true or false
        ServerTrain.cabLightSwitched = (ServerTrain.cabLightSwitched or 0) + 1
        return
    end
    if name == "control" then
        -- Control authorization, and THE ORDER OF IT IS THE FIX (owner, 2026-09-23).
        --
        -- Only the assigned driver may touch this cab, and that one is asked here, above
        -- everything: a packet from a man who is not in the seat has no business being
        -- read at all. The other two refusals -- a wreck, and the licence -- used to
        -- stand beside it and have moved DOWN, below the staleness gate and below the
        -- light switches. See THE LIGHT SWITCHES ARE NOT CONTROLS below for what a
        -- blanket `return` up here was quietly eating.
        if e.driver ~= onlineId then reject(player, "IGUI_RR_Reject_DriverSeat", e.id); return end

        -- Doc §4.1: every control command carries a client seq; stale (<= last
        -- accepted) commands are ignored, and lastCmdSeq is echoed in the state
        -- stream so the client knows its input reached the server.
        --
        -- THE MARK IS PER PLAYER, AND FOR A YEAR IT WAS PER LOCOMOTIVE -- WHICH MADE
        -- THIS THE ONLY BRANCH IN THE HANDLER THAT COULD KILL A CAB IN SILENCE
        -- (owner on the testbed, 2026-08-21; found in his own console.txt).
        --
        -- The report was eleven `[Railroader] starter engaged.` lines, each answered
        -- 90 ticks later by `the server never picked the starter up`, with no reject,
        -- no halo and no sound -- and then, on the twelfth press, a perfectly ordinary
        -- start sequence. Nothing was wrong with the starter. The client's `_sendSeq`
        -- lives on ITS record and begins at zero every session, reconnect or record
        -- rebuild; `_lastCmdSeq` lived on the LOCOMOTIVE and was a high-water mark left
        -- behind by whoever drove her last (~120, from an earlier session). So every
        -- packet he sent was dropped HERE, by the one gate in this handler that answers
        -- with a bare `return`. It healed itself only because a held start latch
        -- re-sends every 9 ticks, burning ~11 seq numbers per press: he climbed out of
        -- it by hand, eleven presses at a time, without ever being told what he was
        -- climbing.
        --
        -- A counter whose SCOPE differs on the two ends of a wire is a one-way channel
        -- nobody is told about, and the relog was only the cheapest way in. The same
        -- shape kills the SECOND driver outright: one shared mark, his own fresh
        -- counter, so a mate taking the seat after a long run finds every lever dead --
        -- throttle, brake, lights, starter -- with nothing in any log. And the defect
        -- had already bitten our own tests, where it was worked around rather than
        -- fixed: tests/harness_consist.lua carries a global `seqN = 1000` and a comment
        -- recording that it announced itself there as "the consist will not move".
        --
        -- So the staleness test is per player, `_lastCmdSeq` stays as the WIRE ack (a
        -- high-water mark over everyone, which is all `lc` ever meant), and a drop is
        -- said out loud. The client half is the belt to this braces: it now adopts the
        -- echoed mark, so its counter cannot sit below ours in the first place.
        local seq = tonumber(args.seq) or 0
        e._cmdSeq = e._cmdSeq or {}
        local lastSeq = e._cmdSeq[onlineId] or 0
        if seq > 0 and seq <= lastSeq then
            e._seqDropped = (e._seqDropped or 0) + 1
            throttledLog("staleseq:" .. tostring(onlineId) .. ":" .. tostring(e.id),
                string.format("[Railroader] loco %s: DISCARDING %s's control -- seq %d is not"
                    .. " newer than %d, the last accepted from him. Every lever he touches is"
                    .. " dead until his counter passes that. %d dropped this session.",
                    tostring(e.id), tostring(onlineId), seq, lastSeq, e._seqDropped))
            return
        end
        if seq > 0 then e._cmdSeq[onlineId] = seq end
        e._lastCmdSeq = math.max(e._lastCmdSeq or 0, seq)

        -- THE LIGHT SWITCHES ARE NOT CONTROLS, AND THE TWO REFUSALS BELOW USED TO EAT
        -- THEM WHOLE (owner, 2026-09-23; reported as "the cab dome light goes out when
        -- the driver starts reading", where the reading was the clue and not the cause).
        --
        -- Singleplayer settled this long ago and says so at the F key in RR_Ride:
        -- *flipping a light switch is not operating a locomotive, and a survivor who
        -- cannot drive the thing should still be able to light the shed up with it.* So
        -- on the client the switches sit deliberately ABOVE the licence gate, with only
        -- the PASSENGER gate over them (defect (I)) -- and multiplayer contradicted that
        -- by accident, because `head` and `cab` ride on the CONTROL packet and this
        -- handler refused the packet whole. One rule, two branches, and the newer branch
        -- never heard the decision: RR_Crush against RR_ServerCollision, `tractionMult`
        -- in (W), the derailed re-anchor in (BF), and now this.
        --
        -- WHY IT READ AS A FAULT IN THE LAMP RATHER THAN IN A GATE, which is the part
        -- worth keeping. The local toggle is ungated, so the dome really did light HIS
        -- cab. The server never heard it. The `rejected` handler rolls the THROTTLE,
        -- REVERSER and BRAKE back to server truth and deliberately not the lights, so
        -- nothing corrected him either. Then his own `ready` heartbeat fetched a FULL
        -- packet ~5 s later -- and a full packet always carries hd/cb -- so the server's
        -- untouched value snapped the lamp back off with nobody having touched anything.
        -- Every observable was "the light goes out by itself". And it bites in exactly
        -- one place: an unqualified survivor sitting in her cab reading the operating
        -- manual to EARN the licence -- the first-contact loop, done in the dark.
        --
        -- Applied HERE, which is three statements at once: BELOW the staleness gate
        -- (defect (R)'s rule -- a stale packet moves nothing, lamps included), ABOVE the
        -- wreck refusal (a locomotive on her side still has a headlight, and this very
        -- file bills her battery for it), and ABOVE the licence refusal, which is the
        -- report. The seat gate stays over all of it: a passenger has no business at the
        -- switch, and that is defect (I) rather than an oversight.
        --
        -- It mends an instrument by accident, too: an unqualified driver's packets never
        -- reached the seq stamp, so `lc` never advanced and RR.MPClient.report() showed
        -- his ack stuck below `sent` -- which defect (R) says IS that defect. His packets
        -- are heard now, and the ack says so.
        --
        -- normHead, not a clamp to 0..2: the switch has TWO positions since 2026-08-26 and a
        -- client on an older build still sends 2. Clamping would have stored a position that
        -- no longer exists and put it back on the wire to everybody else.
        if args.head ~= nil then e.lightState.head = RR.Lights.normHead(args.head) end
        -- The dome is the driver's AND a passenger's since 2026-10-22 (`cablight`, below), so the driver's
        -- control packet moves it only when HIS switch changed -- a packet he sent before the passenger's
        -- switch reached him must not put the lamp back.
        if args.cab ~= nil then
            local c = args.cab and true or false
            if e._drvCabSent ~= c then e.lightState.cab = c end
            e._drvCabSent = c
        end

        -- A WRECK TAKES THE STARTER AND THE SHUTDOWN, AND NOTHING ELSE (owner,
        -- 2026-09-04). This was a blanket refusal of every control command on a derailed
        -- record, which is the third and last place a wreck was made unstartable -- and
        -- the one on the wire, so it was the one that survived fixing the other two. Task
        -- 2.M's last phase is a man at her control stand with the diesel running.
        --
        -- The movement controls stay refused, out loud, and are zeroed below for a packet
        -- that carries a latch as well: derailment is still terminal in the only sense
        -- that ever mattered -- she is off the spline and the throttle does nothing.
        -- ...AND THE REVERSER, because it is the starter's interlock and not a lever with
        -- nothing to do (owner, 2026-09-04). A locomotive that came off the rails with the
        -- handle in FORWARD cannot be started until it is centred, so refusing it here
        -- would refuse the start it was meant to allow.
        local rvWant = tonumber(args.reverser) or 0
        local rvMove = rvWant ~= (e.reverser or 0)
        if e.derailed and not (args.start or args.stop or rvMove) then
            reject(player, "IGUI_RR_Reject_Derailed", e.id); return
        end
        -- Qualified for THIS model: the profession, or her operating manual. Asked of the
        -- SERVER's copy of the character, which is the point -- a client could lie about
        -- its own. e.model is nil today (one locomotive), and RR_Permit.modelOf then
        -- answers with the catalogue default.
        if not RR.Permit.mayOperate(player, e.model) then
            reject(player, "IGUI_RR_Reject_NoProfession", e.id); return
        end

        e.throttle = math.max(0, math.min(8, tonumber(args.throttle) or 0))
        e.reverser = math.max(-1, math.min(1, tonumber(args.reverser) or 0))
        e.brakeInput = (tonumber(args.brake) or 0) > 0 and 1 or 0
        -- ...and on a wreck the POWER levers are furniture: the packet got this far
        -- because it carries a latch or a reverser move, and everything else in it is
        -- dropped here rather than at the gate, so one message can hold both. The
        -- reverser itself is KEPT -- it is the starter's interlock, and centring it is
        -- what a driver has to do before a wreck will crank.
        if e.derailed then e.throttle, e.brakeInput = 0, 0 end
        -- Horn is a held state: broadcast the EDGE to every client so observers
        -- (up to 200 tiles) play it with their own distance falloff; the driver
        -- client already played it locally and skips the replay.
        if args.horn ~= nil and (args.horn and true or false) ~= (e.hornOn and true or false) then
            e.hornOn = args.horn and true or false
            sendServerCommand("RailroaderMP", "horn", { id = e.id, on = e.hornOn })
        end
        -- START / STOP ARE LATCHES THE SEQUENCE READS, NOT ACTIONS (2026-08-19).
        --
        -- This used to be the whole of multiplayer's engine start: four gates and
        -- Engine.forceStart, i.e. the diesel simply became true. No prime, no crank,
        -- no catch roll, no charge spent, and cold / stale diesel / condition / the
        -- profession all inert. What the client sends is a request to HOLD the
        -- starter; updateStart() above runs the real sequence over the next ~3.1 s and
        -- says out loud why it will not.
        --
        -- The gates that were here are gone rather than kept as a cheap pre-check:
        -- they were a second, shorter, message-less copy of Engine.startRefusal in a
        -- different order, and two copies of a refusal list is how the two halves of
        -- this mod come to disagree about whether a locomotive will start.
        --
        -- `_startPlayer` is stamped with the latch because the refusal has to reach a
        -- person and the attempt's arithmetic has to reach the driver who spent the
        -- charge; `e.driver` is an online id, not a player object.
        if args.stop then
            -- OUT LOUD WHEN IT IS REFUSED (2026-09-02). This was a bare `if` with no
            -- else: the server threw the request away and said nothing, so a shutdown
            -- the two ends disagreed about looked exactly like a key that does not
            -- work. It is the shape defect (R)'s staleness gate had, and the shape
            -- (AW) called out one branch below -- a refusal and a freeze are the same
            -- picture from the cab.
            --
            -- The two ends CAN disagree here honestly: the client predicts and leads
            -- this sim by up to 0.30 s (defect (AC)), which against the brake is ten
            -- times this gate. RR_Ride.canStop now asks the server's own speed as well
            -- so the request is rarely sent at all -- and this line is what says so
            -- when it is, instead of leaving it to be re-diagnosed from a video.
            if math.abs(e.drive.v) <= 0.05 and e.throttle == 0 then
                e._stopping = true
            elseif not e._stopping then
                reject(player, "IGUI_RR_StopEngineBusy", e.id)
            end
        elseif e._stopping then
            e._stopping, e._stopHold = nil, nil          -- he let go: abort the shutdown
        end
        if args.start and not args.stop then
            if not e.engine.running and not e._starting then
                e._starting     = true
                e._startPlayer  = player
                e._startEnv     = nil                    -- built once, on the first tick of it
            end
        elseif e._starting then
            -- THE LEVEL GOING FALSE NO LONGER ABORTS A LIVE ATTEMPT (owner, 2026-08-21).
            -- `start` is a level, not an edge, and the cab stopped dropping it on a
            -- second tap -- so a false arriving here is a client that has let go for
            -- some other reason (a lost latch, a phantom remount) while the starter is
            -- physically turning. Killing the sequence on that made the two ends
            -- disagree about whether the charge was spent: the client had logged an
            -- attempt request, the server had none. The attempt ends where it is
            -- resolved, in updateStart; the real "nobody is holding the starter" cases
            -- -- the driver leaving, the wreck, the chunk streaming out -- are checked
            -- there and still call dropStart.
            if not (e.engine and (e.engine.phase == "priming" or e.engine.phase == "cranking")) then
                dropStart(e)
            end
        end
    elseif name == "release" then
        -- Leaving: driver must stop first (moving loco + empty cab = runaway
        -- with no one to brake; the server would emergency-brake anyway, but
        -- we do not let the player teleport out mid-roll), passenger must slow
        -- to boarding speed. Releasing also re-enables movement/shouting and
        -- drops the pending seat-restore claim.
        -- Task 3.H W7c: out through her cab DOOR onto her walkway -- at any speed, the stand left as it was
        -- (owner's decision 2), the door opened and shut behind him (RR_ServerLocoWalk.afterRelease)
        local viaDoor = RR.ServerLocoWalk and RR.ServerLocoWalk.viaDoor and RR.ServerLocoWalk.viaDoor(e, args)
        local wasDriver = e.driver == onlineId
        if e.driver == onlineId then
            if math.abs(e.drive.v or 0) > STOPPED_SPEED and not viaDoor then reject(player, "IGUI_RR_Reject_StopToLeave", e.id); return end
            e.driver = nil
            if not viaDoor then e.throttle = 0; e.brakeInput = 1 end
            -- (AW) LEAVING NEVER SHUTS HER DOWN. Both latches go with the seat -- the
            -- belt to updateStart's braces, and the half that acts in the same tick as
            -- the release rather than on the next sim step. `dropStop` is the one that
            -- was missing: `_stopping` counted on over an empty cab and killed the diesel
            -- a second after the driver was on the ground.
            -- ...and it SAYS SO when there was one, at print level and not dbg: this is
            -- the line that answers *"was that what shut her down?"* on the next run,
            -- and it can only appear when the defect would have fired.
            --
            -- 2026-09-19: ...AND IT NEVER CANCELS A SHUTDOWN HE STARTED EITHER. The latch
            -- is left standing and updateStart counts the hold out over the empty cab
            -- (the reasoning is at its head). Only the starter goes with the seat.
            if e._stopping then
                local finishes = ServerTrain.LEAVE_FINISHES_SHUTDOWN ~= false
                print(string.format("[Railroader] loco %s: %s left the cab with a shutdown"
                      .. " latched -- %s.", tostring(e.id), tostring(player:getUsername()),
                      finishes and "it COMPLETES, he started it"
                                or "CANCELLED, she stays running"))
                if not finishes then dropStop(e) end
            end
            dropStart(e)
            dbg("release: %s leaves DRIVER of loco %s", tostring(onlineId), tostring(e.id))
            dropClaim(e, player)
            if e.hornOn then
                e.hornOn = false
                sendServerCommand("RailroaderMP", "horn", { id = e.id, on = false })
            end
        elseif e.passengers and e.passengers[onlineId] then
            if math.abs(e.drive.v or 0) > 5 / 3.6 and not viaDoor then reject(player, "IGUI_RR_Reject_TooFastLeave", e.id); return end
            removePassenger(e, onlineId)
            dropClaim(e, player)
        else
            reject(player, "IGUI_RR_Reject_NotAboard", e.id)
            return
        end
        pcall(function() player:setBlockMovement(false) end)
        pcall(function() player:setCanShout(true) end)
        unshelter(player)   -- off the loco = back out in the weather (Task 1.P)
        if viaDoor and RR.ServerLocoWalk.afterRelease then
            RR.ServerLocoWalk.afterRelease(e, player, onlineId, viaDoor, wasDriver)
        end
    elseif name == "fuel" then
        -- TASK 2.M SLICE 2: one pass of the re-railing procedure. DISPATCHED ABOVE
        -- `service` rather than inside it, and that is a decision rather than tidiness:
        -- `service` opens on "servicing is an outside job" (defect (AQ)) and refuses
        -- everybody aboard, while THE PULL IS WORKED FROM THE DRIVER'S SEAT. The seat rule
        -- for this mechanic is per PHASE and lives in Rerail.refusal, which refuses the
        -- four working phases from the cab with (AQ)'s own key and requires it for the
        -- fifth. It is an exception to (AQ)'s REASON and not to its letter: the pull is not
        -- servicing, it is driving. Do not "harmonise" the two branches.
        --
        -- `what` names the op so a refusal the client cannot otherwise tell from any
        -- other
        -- rejection ends the bar instead of letting it run to a boundary it will lose.
        if args and args.op == "rerail" then
            local rok, rwhy = serviceRerail(player, e, args)
            if not rok then reject(player, rwhy, e.id, "rerail"); return end
            broadcastStates()
            return
        end
        local ok, reason = service(player, e, args)
        -- `what` carries the OP, so the client can tell a refused repair (which has a
        -- failure cue to ring) from a refused pour, which has not (2026-09-17).
        if not ok then reject(player, reason, nil, args.op); return end
    elseif name == "lockerack" then
        -- (AV) "I hold no transfer for that container." Answered by every SEATED client
        -- while `lb` is up; the move happens when they all have (or HOLD_MAX elapses).
        -- Nothing is granted by this packet and nothing is trusted from it beyond the
        -- sender's own identity, so a forged one can only make its own client's hold end
        -- sooner -- which is the state that client is already in.
        if SLocker and SLocker.ack then
            pcall(SLocker.ack, e, player:getOnlineID())
        end
        return
    end
    broadcastStates()
end

--------------------------------------------------------------------------
-- THE PUBLIC API'S SEAT ACTIONS, SERVER HALF (2026-10-08). RR.API.assignRider /
-- releaseRider land here through RR_APIServer. They are the `board` and `release`
-- branches of command() above, minus two things that belong to a PLAYER at a cab
-- door and not to an interior mod moving him: the 12-tile `near()` gate and the speed
-- gates. The speed gates exist so we never put a body on the ground beside a moving
-- train; nothing here puts anybody on the ground. What is kept is the rule that matters
-- with a driver gone -- AN EMPTY CAB BRAKES (brakeInput = 1, and the tick's no-driver
-- branch holds it) -- and all of the bookkeeping, so the caller copies none of it.
--
-- The client bound to the seat is told FIRST (`apiunseat` / `apiseat`), then the state
-- is broadcast: ordered delivery means his client has dropped the binding without
-- placing him before the snapshot that no longer seats him arrives.
--------------------------------------------------------------------------
function ServerTrain.apiRelease(e, player)
    if not (e and player) then return nil, "notseated" end
    local onlineId = player:getOnlineID()
    local role, seat
    if e.driver ~= nil and e.driver == onlineId then
        role, seat = "driver", 0
        e.driver = nil; e.throttle = 0; e.brakeInput = 1
        if e._stopping and ServerTrain.LEAVE_FINISHES_SHUTDOWN == false then dropStop(e) end
        dropStart(e)
        if e.hornOn then
            e.hornOn = false
            sendServerCommand("RailroaderMP", "horn", { id = e.id, on = false })
        end
    elseif e.passengers and e.passengers[onlineId] then
        role, seat = "passenger", e.passengers[onlineId]
        removePassenger(e, onlineId)
    else
        return nil, "notseated"
    end
    dropClaim(e, player)
    forgetCmdSeq(e, onlineId)
    pcall(function() player:setBlockMovement(false) end)
    pcall(function() player:setCanShout(true) end)
    unshelter(player)
    sendServerCommand(player, "RailroaderMP", "apiunseat", { id = e.id })
    print(string.format("[Railroader] RR.API: %s released from %s seat %d of loco %s"
        .. " at %.2f m/s%s", tostring(player:getUsername()), role, seat, tostring(e.id),
        e.drive and e.drive.v or 0,
        (role == "driver" and math.abs((e.drive and e.drive.v) or 0) > STOPPED_SPEED)
            and " -- the empty cab brakes" or ""))
    broadcastStates()
    return { role = role, seatIndex = seat }
end

function ServerTrain.apiAssign(e, player, role, seatIndex)
    if not (e and player) then return nil, "failed" end
    if aboard(player) then return nil, "aboard" end
    local onlineId = player:getOnlineID()
    local seat
    if role == "driver" then
        if e.driver ~= nil then return nil, "seattaken" end
        seat = 0
    else
        if seatIndex ~= nil then
            if seatIndex > MAX_PASSENGERS then return nil, "badseat" end
            if seatTaken(e, seatIndex) then return nil, "seattaken" end
            seat = seatIndex
        else
            seat = passengerSeat(e)
            if not seat then return nil, "seatsfull" end
        end
    end
    dropClaim(e, player)
    if seat == 0 then
        e.driver = onlineId; e._drvCabSent = nil     -- (a fresh seat: his first packet carries the dome as he sees it)
        if e._cruise then
            e._cruise, e._cruiseNotch = nil, nil
            print("[Railroader] debug cruise ended: loco " .. tostring(e.id)
                  .. " has a driver again (" .. tostring(player:getUsername()) .. ")")
        end
        forgetCmdSeq(e, onlineId)
    else
        e.passengers = e.passengers or {}
        e.passengers[onlineId] = seat
    end
    rememberName(e, onlineId, player)
    dropClaimOnSeat(e, seat)
    sendServerCommand(player, "RailroaderMP", "apiseat", { id = e.id, seat = seat })
    print(string.format("[Railroader] RR.API: %s assigned %s seat %d of loco %s",
        tostring(player:getUsername()), role, seat, tostring(e.id)))
    broadcastStates()
    local x, y, z = seatPoint(e, seat)
    return { role = role, seatIndex = seat,
             position = x and { x = x, y = y, z = z } or nil }
end
ServerTrain.MAX_PASSENGERS = MAX_PASSENGERS

--------------------------------------------------------------------------
-- RR.API.requestBoard / requestThrowSwitch, the server's half (2026-10-19, PUBLIC_API 3.10).
-- A PLAYER'S request made by a mod: the same rules the `board` and `switch` commands apply,
-- through the same two functions those commands call (boardRequest / throwSwitch). What
-- differs is only that there is no packet and no flood bucket, and the answer is a return
-- value in the API's reason words instead of a `rejected` packet -- the translation key is
-- handed back as a third value for a mod that wants to say it.
--------------------------------------------------------------------------
ServerTrain.API_REASONS = {
    IGUI_RR_Reject_TooFastBoard   = "moving",
    IGUI_RR_Reject_StopToLeave    = "moving",
    IGUI_RR_Reject_DriverTaken    = "seattaken",
    IGUI_RR_Reject_SeatsFull      = "seatsfull",
    IGUI_RR_Reject_SwitchNotFound = "unknown",
    IGUI_RR_SwitchOccupied        = "occupied",
}

function ServerTrain.apiBoard(e, player, role)
    if not (e and player and e.animal) then return nil, "failed" end
    if aboard(player) then return nil, "aboard" end
    if not near(player, e) then return nil, "toofar" end      -- the command's own anti-teleport gate
    local onlineId; pcall(function() onlineId = player:getOnlineID() end)
    if onlineId == nil then return nil, "failed" end
    local okB, why = ServerTrain.boardRequest(e, player, onlineId, role or "")
    if okB then return true end
    return nil, ServerTrain.API_REASONS[why] or "failed", why
end

function ServerTrain.apiThrowSwitch(baseId, switchId, state, player)
    local by
    if player then pcall(function() by = player:getOnlineID() end) end
    local okS, why = ServerTrain.throwSwitch(baseId, switchId, state, by)
    if okS then return true end
    return nil, ServerTrain.API_REASONS[why] or "failed", why
end

Events.OnClientCommand.Add(RR.Prof and RR.Prof.wrap("ServerTrain.command", command) or command)
Events.OnTick.Add(RR.Prof and RR.Prof.wrap("ServerTrain.onFrame", onFrame) or onFrame)
Events.OnServerStarted.Add(function()
    loadSwitches()
    reacquire()
    if Collision and Collision.sweepOrphanWalls then Collision.sweepOrphanWalls() end
end)

--------------------------------------------------------------------------
-- Server-console recovery/diagnostics (testing aid; the server console is
-- trusted by definition -- no auth check). Type into the server console:
--   RR.ServerTrain.debugDump()                    -- state of every active loco
--   RR.ServerTrain.debugRerail()                  -- re-rail ALL derailed locos
--   RR.ServerTrain.debugRerail(id)                -- re-rail one loco by id
-- This is the quick un-stick path when a test save has a wrecked loco: the
-- in-game admin right-click re-rail also works, but the console works even if
-- no player is aboard / nobody is in-game.
--------------------------------------------------------------------------
-- dumpLines() -> { string, ... }: the dump as DATA rather than as print(), so the same
-- body serves the server console (debugDump below) and the admin chat command, which has
-- to ship it over the wire to the one person who cannot read the server's stdout. Written
-- this way after 2026-08-17, where the dump existed and was unreachable all evening: an
-- instrument only the machine that does not need it can read is not an instrument.
--
-- What it says, and why each field: `derailed` is the whole of defect (A) · `d` beside
-- `pos` is what a client's `errD` is measured against, and the beta's 468 rollbacks were
-- a 5,556-tile disagreement in exactly that number · `driver`/`pax` names who the server
-- thinks is aboard, which is the other half of the passenger defect (I) · `tick` lets two
-- dumps a minute apart show whether the sim is running at all.
function ServerTrain.dumpLines()
    local out = {}
    local ready = 0
    for _ in pairs(ServerTrain.readyPlayers or {}) do ready = ready + 1 end
    out[#out + 1] = string.format("server tick=%s  locomotives=%d  readyPlayers=%d",
        tostring(ServerTrain.ticks), #ServerTrain.active, ready)
    for _, e in ipairs(ServerTrain.active) do
        local pax = {}
        for onlineId, seat in pairs(e.passengers or {}) do
            pax[#pax + 1] = tostring(onlineId) .. ":" .. tostring(seat)
        end
        out[#out + 1] = string.format(
            "loco %s  derailed=%s  route=%s  d=%.2f  v=%.2f  engine=%s  cond=%.3f  frame=%.3f  "
            .. "pos=(%.1f,%.1f,%.1f)  dir=(%.3f,%.3f)  driver=%s  pax=[%s]",
            tostring(e.id), tostring(e.derailed and true or false), tostring(e.routeId),
            e.distance or 0, (e.drive and e.drive.v) or 0,
            tostring(e.engine and e.engine.running and true or false),
            (e.engine and e.engine.condition) or -1, (e.engine and e.engine.frame) or 1,
            e.animal and e.animal:getX() or 0,
            e.animal and e.animal:getY() or 0, e.animal and e.animal:getZ() or 0,
            e.dirX or 0, e.dirY or 0,
            tostring(e.driver), table.concat(pax, " "))
        -- THE ANIMAL UNDER HER, READ OFF THE ENGINE (Белка's co-op server, 2026-09-13). Every
        -- physics gate in this file reads `isDead()` and `_unloaded` and says nothing when one
        -- fails, so these are the two facts that separate "she will not move" from a defect in
        -- the controls. Its own line, so nothing that reads the loco line above has to change.
        do
            local dead, h, bh
            if Life and e.animal then dead, h, bh = Life.read(e.animal) end
            out[#out + 1] = string.format(
                "  animal: dead=%s health=%s body=%s unloaded=%s  (revived this session: %d)",
                tostring(dead), h and string.format("%.3f", h) or "?",
                bh and string.format("%.1f", bh) or "?",
                tostring(e._unloaded and true or false), ServerTrain.revived or 0)
        end
        -- THE 3e PERMIT (step 4g), only on a train with cars on -- a bare locomotive's dump reads
        -- as it did. The cached answer beside a fresh read of the driver, because the bug class
        -- here is the cache and the character disagreeing.
        if RR.Train.hasCars(e) then
            local live = "?"
            local p = e.driver and playerById(e.driver)
            if p and RR.Permit and RR.Permit.mayConsist then
                local okc, r = pcall(RR.Permit.mayConsist, p)
                live = okc and tostring(r == true) or "error"
            end
            out[#out + 1] = string.format(
                "  permit (3e): driver=%s cached=%s live=%s held=%s",
                tostring(e.driver), tostring(e._consistOk), live,
                tostring((e._consistHeld and e.driver) and true or false))
        end
        -- THE RE-RAILING JOB (Task 2.M slice 2). Printed only on a locomotive somebody is
        -- actually working, so a healthy railway's dump reads exactly as it did -- and
        -- printed from the RECORD beside what is in the SAVE, because the bug class here is
        -- the two disagreeing (RR_ParkedWall.report's lesson: an instrument built on our
        -- own bookkeeping cannot find a defect that IS our own bookkeeping).
        --
        -- `/rrdump` is where this belongs rather than a report() of its own: it is the one
        -- command that carries a server's state to the person who cannot read its stdout,
        -- and a job is a fact about a locomotive like every other line here.
        if Rerail and e.job and Rerail.started(e.job) then
            local md = e.animal and e.animal:getModData()
            out[#out + 1] = string.format(
                "  rerailing: phase %d/%d pass %d/%d  fails=%d  saved=(%s,%s)  eta %d game min",
                e.job.stage, #Rerail.STAGES, e.job.pass,
                Rerail.stagePasses(e.job.stage, false), e.job.fails or 0,
                tostring(md and md[Rerail.KEY_STAGE]), tostring(md and md[Rerail.KEY_PASS]),
                Rerail.etaMinutes(e.job, 0, false, true))
        end
        -- WHOSE SEAT IS BEING HELD while he is offline (2026-08-22, defect (X)).
        -- Printed by name, with the distance from the point she came to rest that
        -- the claim is measured against: "he came back on the rails" and "his claim
        -- had already been dropped" look identical from outside the game.
        if tableNonEmpty(e._claims) then
            local p = pose(e)
            for name, c in pairs(e._claims) do
                local drift = "anchor not set (still rolling)"
                if c.ax and p then
                    drift = string.format("%.0f tiles from where she stopped (limit %d)",
                        math.sqrt((p.x - c.ax) ^ 2 + (p.y - c.ay) ^ 2),
                        ServerTrain.CLAIM_RANGE or 300)
                end
                out[#out + 1] = string.format("  seat %d held for \"%s\": %s, return trips %d",
                    c.seat or 0, tostring(name), drift, c.tries or 0)
            end
        end
        -- WHERE THE COLLIDER CHAIN STANDS, from the animals themselves (2026-08-22,
        -- defect (D)). A client cannot tell "the server left the chain behind" from
        -- "the server moved it and I was not told", and the ghost reading of that day
        -- had sixteen segments bunched in one square 256 tiles from the locomotive.
        -- `off` is the distance from her own pose; `spread` separates a chain that was
        -- built and never posed from one strung along the body.
        if Collision and Collision.where then
            for _, u in ipairs(unitList(e)) do
                local n, cx, cy, spread = Collision.where(u.id)
                if n and n > 0 then
                    local p = pose(e)
                    local off = p and math.sqrt((cx - p.x) ^ 2 + (cy - p.y) ^ 2) or -1
                    out[#out + 1] = string.format(
                        "  unit %s chain: %d segment(s) at (%.1f,%.1f), %.1f tiles off her"
                        .. " pose, spread %.1f tiles", tostring(u.id), n, cx, cy, off, spread or 0)
                else
                    out[#out + 1] = string.format("  unit %s chain: NONE", tostring(u.id))
                end
            end
        end
        -- WHICH WAY IS SHE POINTING, AND DOES THE OBJECT AGREE (2026-08-21).
        --
        -- One line per unit, because the number that decides what every client draws is
        -- not `dir=` above -- that is the RECORD's heading, ours, and it was right the
        -- whole time the carbody stood askew. What decides is the ANIMAL's own forward
        -- direction: NetworkPlayerAI:152 samples exactly that into the wire, and a
        -- client's engine writes it into its copy of her every frame while she is parked
        -- (IsoPlayer:6890-6896). `off` is the gap between the two, in degrees, and a
        -- non-zero `off` on a stationary locomotive IS this defect.
        --
        -- `model` is the AnimationPlayer's angle beside it. Nothing draws on a dedicated
        -- server, so it is here for the co-op host and to keep the two ends' reports
        -- reading alike -- and because "the vector is right but the model did not follow"
        -- and "the vector is wrong" look identical from outside the game, which is how a
        -- day gets spent. (getAnimAngle falls back to the vector when the player is not
        -- ready, so the two agreeing is not by itself proof the model was asked.)
        -- THE CONSIST, ONE LINE PER UNIT (step 4a, audit G4). Risk R1 -- a tail car's body
        -- virtualised in ground the train has left -- is measured HERE: `bound=NO` on a unit of a
        -- train somebody is standing beside is the finding, and `drift` (her animal against the
        -- rigid pose the server computed for it, u.rigid) says whether a bound one is where the
        -- server thinks. Silent for a bare locomotive, whose one unit is the lines above.
        do
            local units = unitList(e)
            if #units > 1 then
                local h = Consist.refIndex(units)
                out[#out + 1] = string.format("  consist: %d unit(s), she is unit %d; reach %.1f of %s tiles;"
                    .. " car binds=%d rebinds=%d drops=%d (this server, all trains)",
                    #units, h, RR.Coupling.reach(units), tostring(ServerTrain.MAX_REACH), ServerTrain.carBinds or 0,
                    ServerTrain.carRebinds or 0, ServerTrain.carDrops or 0)
                for i, u in ipairs(units) do
                    local a, rg = u.animal, u.rigid
                    local drift = "n/a"
                    if a and rg then
                        local okx, ax, ay = pcall(function() return a:getX(), a:getY() end)
                        if okx then drift = string.format("%.2f", math.sqrt((ax - rg.x) ^ 2 + (ay - rg.y) ^ 2)) end
                    end
                    -- 4c: a car's own state -- its condition and, off the rails, where it lies
                    local state = ""
                    if i ~= h then
                        state = string.format(" cond=%.3f", tonumber(u.condition) or 1)
                        if u.wreck then
                            state = state .. string.format(" DERAILED at (%.1f,%.1f)", u.wreck.x or 0, u.wreck.y or 0)
                        end
                        state = state .. ServerTrain.jobDump(u) .. ((RR.ServerHold and RR.ServerHold.dumpFor) and RR.ServerHold.dumpFor(u) or "")
                    end
                    out[#out + 1] = string.format("    unit %d id=%s kind=%s offset=%.2f%s bound=%s drift=%s rigid=%s%s",
                        i, tostring(u.id), tostring(u.kind), tonumber(u.offset) or 0,
                        u.f and " TURNED" or "", a and "yes" or "NO", drift,
                        rg and string.format("(%.1f,%.1f)", rg.x, rg.y) or "none", state)
                end
            end
        end
        for i, u in ipairs(unitList(e)) do
            local a = u.animal
            local vDeg, mDeg
            if a then
                local ok1, d1 = pcall(readDirDeg, a);  if ok1 then vDeg = d1 end
                local ok2, d2 = pcall(readAnimDeg, a); if ok2 then mDeg = d2 end
            end
            local want = u.pose           -- every unit is posed by applyPose / pinWreck
            local wx, wy = want and want.dirX, want and want.dirY
            -- run 5: a car turned end for end (u.f) is DRAWN flipped -- applyPose writes it so -- and the
            -- report compared it with the route frame: "off 180.00 *** OUT ***" on every turned car
            if u.f == true and wx then wx, wy = -wx, -(wy or 0) end
            local vOff = Body.facingOffDeg and Body.facingOffDeg(vDeg, wx, wy)
            local mOff = Body.facingOffDeg and Body.facingOffDeg(mDeg, wx, wy)
            out[#out + 1] = string.format(
                "  unit %d id=%s facing: want=(%.3f,%.3f) vector=%s (off %s) model=%s (off %s)"
                .. " wroteTo=%s fixes=%d%s",
                i, tostring(u.id), wx or 0, wy or 0,
                vDeg and string.format("%+7.2f", vDeg) or "   n/a ",
                vOff and string.format("%5.2f", vOff) or "  n/a",
                mDeg and string.format("%+7.2f", mDeg) or "   n/a ",
                mOff and string.format("%5.2f", mOff) or "  n/a",
                (u._faceAnimal == nil and "never") or (u._faceAnimal == a and "this object")
                    or "A DIFFERENT OBJECT",
                ServerTrain.facingFixes or 0,
                (vOff and vOff > (ServerTrain.FACING_TOLERANCE or 2.0)) and "  *** OUT ***" or "")
        end
    end
    if #ServerTrain.active == 0 then out[#out + 1] = "no active locomotives" end
    -- 4d: THE STANDING CUTS -- the record beside its registry row beside the world, per cut, because
    -- the class of defect here is those three disagreeing (a row nobody adopted, a car the record
    -- thinks it has and the cell does not, a body tagged to somebody else).
    local reg = CutSys.cutRegistry()
    local seenCut = {}
    out[#out + 1] = string.format("cuts: %d standing, %d uncoupled here, %d car body(ies) swept, %d cut"
        .. " packet(s) / %d cutgone sent this session", #ServerTrain.cuts, ServerTrain.uncoupled or 0,
        ServerTrain.carSwept or 0, ServerTrain.cutSent or 0, ServerTrain.cutGoneSent or 0)
    do
        local st = {}
        for why, n in pairs(ServerTrain.coupleStops) do st[#st + 1] = why .. "=" .. tostring(n) end
        table.sort(st)
        local ng = 0
        for _ in pairs(CutSys.ghosts) do ng = ng + 1 end
        out[#out + 1] = string.format("coupling (4e): %s, %d coupled here, %d strike(s) on a cut, stops: %s;"
            .. " %d waiting cut(s) held as geometry; limit %s tiles",
            ServerTrain.COUPLE_ON_CONTACT and "on" or "OFF", ServerTrain.coupledHere or 0,
            ServerTrain.coupleStrikes or 0, (#st > 0) and table.concat(st, " ") or "none", ng,
            tostring(ServerTrain.MAX_REACH))
    end
    if RR.ServerCarFloor and RR.ServerCarFloor.dumpLine then out[#out + 1] = RR.ServerCarFloor.dumpLine() end
    if RR.ServerShelter and RR.ServerShelter.dumpLines then RR.ServerShelter.dumpLines(out) end
    if RR.ServerEndBoard and RR.ServerEndBoard.dumpLines then RR.ServerEndBoard.dumpLines(out) end
    if RR.ServerDoorWork and RR.ServerDoorWork.dumpLines then RR.ServerDoorWork.dumpLines(out) end
    if RR.ServerCaboose and RR.ServerCaboose.dumpLines then RR.ServerCaboose.dumpLines(out) end
    -- Task 3.F phase 10d: the plan, which cabooses appeared, what is filled
    if RR.ServerCabooseSpawn and RR.ServerCabooseSpawn.dumpLines then pcall(RR.ServerCabooseSpawn.dumpLines, out) end
    if RR.ServerSightWall and RR.ServerSightWall.dumpLine then out[#out + 1] = RR.ServerSightWall.dumpLine() end
    if RR.ServerSightWall and RR.ServerSightWall.dumpPhase then out[#out + 1] = RR.ServerSightWall.dumpPhase() end
    -- Task 3.G: the sight walls' sprites read off the objects, and whether our own tiles are registered
    if RR.ServerSightWall and RR.ServerSightWall.dumpSprites then
        local okS, lineS = pcall(RR.ServerSightWall.dumpSprites)
        out[#out + 1] = okS and lineS or ("sight walls (sprites): report failed -- " .. tostring(lineS))
    end
    if RR.ServerDeckItems and RR.ServerDeckItems.dumpLine then out[#out + 1] = RR.ServerDeckItems.dumpLine() end
    if RR.ServerLocoWalk and RR.ServerLocoWalk.dumpLines then
        local okW, errW = pcall(RR.ServerLocoWalk.dumpLines, out)
        if not okW then out[#out + 1] = "her walkway (W7): report failed -- " .. tostring(errW) end
    end
    -- 5c-1/5c-2: who stands on a car's deck, and who RIDES one (latched on the car, on the wire as `dk`)
    local dl = {}
    for oid, d in pairs(ServerTrain.decks or {}) do
        dl[#dl + 1] = string.format("%s@car %s%s", tostring(oid), tostring(d.id),
            d.riding and string.format(" RIDING u=%.2f w=%.2f", d.u or 0, d.w or 0) or "")
    end
    -- #11 (run 4): every latch let go, by reason -- on a moving car only "claim off" / "jumped" belong here
    local rl = {}
    for why, n in pairs(ServerTrain.deckDrops or {}) do rl[#rl + 1] = string.format("%s=%d", why, n) end
    table.sort(rl)
    out[#out + 1] = string.format("decks: %s; walk-outs rolled %d, jumps off a moving car %d; latch releases: %s; " ..
        "re-latched on a moving car by claim %d; leash %s",
        (#dl > 0) and table.concat(dl, ", ") or "nobody", ServerTrain.deckFalls or 0, ServerTrain.deckJumps or 0,
        (#rl > 0) and table.concat(rl, ", ") or "none", ServerTrain.deckRelatched or 0,
        ServerTrain.RIDE_DROP_TILES and string.format("%.0f tiles", ServerTrain.RIDE_DROP_TILES) or "off")
    if ServerTrain.deckDropLast then out[#out + 1] = "  last release: " .. ServerTrain.deckDropLast end
    -- Task 3.H W7-0: HER cab doors as the server holds them, and what goes on the wire as ld / ldh
    if ServerTrain.locoDoorDump then
        local okL, lineL = pcall(ServerTrain.locoDoorDump)
        out[#out + 1] = okL and lineL or ("her doors (W7): report failed -- " .. tostring(lineL))
    end
    do  -- run 4 #21: the ground under a jump
        local jg = {}
        for oid, g in pairs(ServerTrain.jumpGrace or {}) do
            jg[#jg + 1] = string.format("%s off car %s (%d ticks, spared %d)", tostring(oid), tostring(g.id),
                (ServerTrain.ticks or 0) - (g.t or 0), g.spared or 0)
        end
        out[#out + 1] = string.format("jump grace: %s; crushes withheld %d, graces ended %d",
            (#jg > 0) and table.concat(jg, ", ") or "nobody", ServerTrain.jumpSpares or 0, ServerTrain.jumpGraceEnded or 0)
    end
    -- phase 9-0: what the clients CLAIM (their height is not on the wire) -- a claim with no deck entry
    -- beside it is a point the server measured OFF that car in plan
    local cl = {}
    for oid, c in pairs(ServerTrain.deckClaims or {}) do
        cl[#cl + 1] = string.format("%s->%s (%d ticks ago)", tostring(oid), c.id and ("car " .. tostring(c.id)) or "none",
            (ServerTrain.ticks or 0) - (c.at or 0))
    end
    out[#out + 1] = string.format("deck claims: %s; heard %d", (#cl > 0) and table.concat(cl, ", ") or "none",
        ServerTrain.deckClaimsHeard or 0)
    if RR.ServerVanillaCars and RR.ServerVanillaCars.dumpLine then
        local okV, line = pcall(RR.ServerVanillaCars.dumpLine)
        out[#out + 1] = okV and line or ("vanilla cars (5e): report failed -- " .. tostring(line))
    end
    local Col = RR.ServerCollision
    out[#out + 1] = string.format("boarders (5d): bodies into a hold %d, left lying %d; zombies the clamp left to a car %d",
        ServerTrain.corpseStowed or 0, ServerTrain.corpseMissed or 0, (Col and Col.carHeldSkips) or 0)
    out[#out + 1] = string.format("cuts: a standing car found off the rails between pins %d time(s)"
        .. " (re-told every pin: %s)", ServerTrain.cutFaceDrifts or 0,
        ServerTrain.CUT_FACE_EVERY_PIN and "on" or "OFF")
    for n, c in ipairs(ServerTrain.cuts) do
        seenCut[c.id] = true
        local a = c.anchor or {}
        out[#out + 1] = string.format("cut #%d id=%s: %d car(s) on '%s' (%s) anchor (%.1f,%.1f) v%d%s",
            n, tostring(c.id), #c.units, tostring(c.baseId or c.routeId),
            c.routeStateKey and "route rebuilt from the anchor" or "base route, saved mileage",
            a.x or 0, a.y or 0, c.version or 0, c.derailed and "  DERAILED" or "")
        for i, u in ipairs(c.units) do
            local owner, drift = nil, nil
            if u.animal then
                pcall(function() owner = u.animal:getModData()[Consist.MD_OF] end)
                local p = u.pose
                if p then
                    pcall(function() drift = math.sqrt((u.animal:getX() - p.x) ^ 2 + (u.animal:getY() - p.y) ^ 2) end)
                end
            end
            out[#out + 1] = string.format("  unit %d id=%s %s offset=%.2f bound=%s cond=%.2f%s%s%s", i,
                tostring(u.id), tostring(u.kind), tonumber(u.offset) or 0, u.animal and "yes" or "NO",
                tonumber(u.condition) or 1, (u.wreck and " DERAILED" or "") .. ServerTrain.jobDump(u) .. ((RR.ServerHold and RR.ServerHold.dumpFor) and RR.ServerHold.dumpFor(u) or ""),
                drift and string.format(" drift=%.2f", drift) or "",
                (u.animal and owner ~= c.id) and ("  rrCarOf=" .. tostring(owner) .. " <- NOT this cut") or "")
        end
        local row = reg[RR.Coupling.cutRowKey(c.id)]
        if not row then
            out[#out + 1] = "  registry: NO ROW -- this cut would not be found again after a restart"
        else
            local ids = {}
            for i, u in ipairs(c.units) do ids[i] = tostring(u.id) end
            local rids = {}
            for i, id in ipairs(row.ids or {}) do rids[i] = tostring(id) end
            local same = table.concat(ids, ",") == table.concat(rids, ",")
            out[#out + 1] = string.format("  registry: ids [%s] derailed=%s%s", table.concat(rids, ","),
                tostring(row.derailed), same and "" or "  <- MISMATCH with the record")
        end
    end
    for _, row in pairs(reg) do
        if type(row) == "table" and row.id ~= nil and not seenCut[row.id] then
            out[#out + 1] = string.format("WAITING cut id=%s: %d car(s), last seen at tile (%s,%s,%s) --"
                .. " its first car's chunk is not loaded", tostring(row.id), row.ids and #row.ids or 0,
                tostring(row.tx), tostring(row.ty), tostring(row.tz))
        end
    end
    return out
end

function ServerTrain.debugDump()
    for _, line in ipairs(ServerTrain.dumpLines()) do
        print("[Railroader-dbg] DUMP " .. line)
    end
end

function ServerTrain.debugRerail(id)
    local n = 0
    for _, e in ipairs(ServerTrain.active) do
        if (not id or tostring(e.id) == tostring(id)) and e.derailed then
            if rerail(e) then n = n + 1 end
        end
    end
    print(string.format("[Railroader-dbg] debugRerail: re-railed %d loco(s)%s", n, id and (" (id " .. tostring(id) .. ")") or ""))
end

RR.ServerTrain = ServerTrain
print("[Railroader] RR_ServerTrain.lua: loaded OK -- the server owns the train.")
return ServerTrain
