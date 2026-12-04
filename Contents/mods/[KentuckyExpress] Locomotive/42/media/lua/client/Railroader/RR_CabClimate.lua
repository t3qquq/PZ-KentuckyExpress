--***********************************************************************
-- Railroader / RR_CabClimate  -- the engine-facing half of the cab as shelter (Task 1.P)
--
-- The rules live in the pure, unit-tested shared/Railroader/RR_Cab.lua. This file
-- does the things that need the live engine, and it does them through THREE SEPARATE
-- vanilla channels, because B42 keeps rain, temperature and enclosure apart:
--
-- ==== 1. RAIN -- the shelter marker on the CHARACTER ====
--
-- Vanilla's "under a roof" is not a runtime switch. It is a chain fixed at chunk
-- load: a BlockRain/solidfloor tile above the square -> IsoGridSquare.haveRoof ->
-- the `exterior` property. `haveRoof` IS writable from Lua, but it is also
-- SERIALIZED INTO THE CHUNK HEADER, so roofing a rail tile under a moving loco would
-- bake a permanent roof into the save the first time that chunk is written. Not an
-- option for a loco that crosses the whole county.
--
-- There is a second, CHARACTER-level shelter path in the very same code, and it is
-- the one we use -- the tent branch:
--
--   BodyDamage.UpdateWetness (:749) : outside AND (asleep|sitting|RESTING)
--                                     AND getBed() != null AND getBed().isTent()
--                                     => treat as NOT outside
--   Clothing.getWetDryState  (:573) : the same test, plus it accepts a bed NAMED
--                                     "Shelter" outright -> worn clothes DRY
--   SleepingEvent.isExposedToPrecipitation (:363) : same test -> a sleeping driver
--                                     is not rained on either
--
-- We already set setIsResting(true) on boarding (RR_Ride, for the seated stamina
-- bonus), so the only missing input is the bed. IsoObject.isTent() (:5882) is
-- satisfied by an object whose NAME contains "Shelter", and the Lua-exposed
-- constructor IsoObject.new(square, tile) only fills fields -- it does NOT add the
-- object to the square. So one cached, world-less marker object named exactly
-- "Shelter" (the string Clothing compares against) turns the vanilla shelter path
-- on for whoever is in the cab, with ZERO world mutation and no custom wetness code.
-- Drying comes free with it: UpdateWetness's dry rate is read from the air
-- temperature, which channel 2 below is already raising.
--
-- OWNERSHIP (owner decision A, 2026-07-28): this file is the SINGLE owner of
-- IsoPlayer.setBed while the driver is in the cab. RR_Sleep must not clear it --
-- a night asleep is exactly when being rained on matters most.
--
-- ==== 2. WIND + HEAT -- an IsoHeatSource on the cab tile ====
--
-- The temperature path ignores roofs entirely: ClimateManager.getAirTemperatureForSquare
-- keys off isInARoom() only, and we cannot fake a Room. What it DOES honour is
-- IsoCell.getHeatSourceHighestTemperature, so the cab gets a real heat source of its
-- own -- the same channel a campfire uses -- pinned to the cab tile. That one object
-- buys everything downstream for free: thermoregulation, the cold moodle, the
-- clothes-drying rate, and the wind chill (the engine takes the MAX of air and heat
-- source, so pinning the source to raw un-windchilled air cancels the chill exactly).
--
-- Three engine facts this is built around:
--   * IsoHeatSource's x/y/z are FINAL. Moving one means remove + build a new one, so
--     the source is rebuilt only when the cab crosses a tile boundary; temperature is
--     settable in place and costs nothing.
--   * IsoCell.updateHeatSources() silently drops any source whose tile leaves the
--     loaded chunk map, leaving our handle live but unregistered. isInBounds() is
--     public, so we ask it every reconcile and rebuild rather than trust the handle.
--   * The radius test is a HARD GATE, not a fade: IsoCell.java:4463 skips the source
--     entirely unless distSq < radius*radius. So the cab's warmth is a POSITION as much
--     as a temperature, and a locomotive that outruns her own heat source is not a
--     cooler cab -- she is outdoors, wind chill and all. Hence the source's tile is
--     tested EVERY tick, and only the rest is on MIN_INTERVAL (see update()).
--
-- ==== 3. ENCLOSURE -- panic for a CLAUSTROPHOBIC driver, as in a car ====
--
-- IsoGameCharacter.update:8957-8963 is the whole of vanilla's claustrophobia:
--
--   CLAUSTROPHOBIC && (square.isInARoom() || inVehicle)
--       n = inVehicle ? 60 : square.getRoomSize()
--       if (0 < n < 70)  stats.add(PANIC, 0.6 * (1 - n/70) * thirtyFPSMultiplier)
--
-- Both of its doors are shut to us. `inVehicle` is `this.vehicle != null` and our
-- driver is sitting on an IsoAnimal, so it is false; and the cab tile is open track,
-- so isInARoom() is false too. A GP7 cab is a steel box the size of a car interior --
-- to a phobia it is the more oppressive of the two, since the windows do not open and
-- you cannot get out while she is rolling -- and vanilla was giving the driver open
-- country. So we add the vehicle dose ourselves, per frame, from Ride.pinRider.
--
-- Everything downstream is already vanilla's and needs no help: the panic moodle, the
-- decay in BodyDamage.ReducePanic, the beta-blockers that suppress it, and RR_Sleep's
-- gate (a claustrophobic cannot bed down in the cab once the panic is up -- which is
-- exactly what happens to one who tries to sleep in a car).
--
-- Deliberately NOT touched: the AGORAPHOBIC branch above it. It fires on any square
-- not in a room, so it is already reaching our driver -- and it reaches a car driver
-- the same way, since vanilla does not consult `inVehicle` there at all. Matching the
-- car means leaving it alone.
--***********************************************************************

print("[Railroader] RR_CabClimate.lua: loading...")
require("Railroader/RR_Cab")
require("Railroader/RR_Body")

local Cab = RR and RR.Cab

local CabClimate = {}
CabClimate.enabled      = true
-- s between the SLOW heat-source reconciles: is a source wanted at all, is our handle
-- still registered, what temperature. Heat genuinely is not a per-frame quantity -- but
-- WHERE the source stands is, and that test runs every tick regardless of this number
-- (see CabClimate.update; owner report 2026-08-12).
CabClimate.MIN_INTERVAL = 0.5
CabClimate.CLAUSTRO     = true   -- knob: false = the cab stops counting as an enclosed space

-- The sprite the marker object carries. It is never drawn (the object is never added
-- to a square) -- it only has to EXIST, because Clothing.getWetDryState calls
-- isTent() without a null-check on the sprite. A tile the mod already references.
local SHELTER_SPRITE = "industry_railroad_05_52"
local SHELTER_NAME   = "Shelter"   -- exact string: Clothing compares equalsIgnoreCase

--------------------------------------------------------------------------
-- ambient(): raw outside air temperature in degC (NO wind chill -- that is the point;
-- see the header). Missing weather data => a mild default rather than nil.
--------------------------------------------------------------------------
local function ambient()
    local t
    pcall(function()
        local cm = getClimateManager()
        if cm then t = cm:getTemperature() end
    end)
    return t or 10
end

--------------------------------------------------------------------------
-- marker(): the cached shelter object. Built once per session, on first use.
-- Returns nil (and says so once) if the engine refused to build it -- the mod then
-- simply has no rain shelter, rather than handing vanilla a bed with a null sprite,
-- which would NPE inside Clothing's tent test.
--------------------------------------------------------------------------
local markerObj, markerTried
local function marker()
    if markerObj or markerTried then return markerObj end
    markerTried = true
    local p = getPlayer()
    local sq
    pcall(function() sq = p and p:getSquare() end)
    local o
    pcall(function()
        o = IsoObject.new(sq, SHELTER_SPRITE)   -- fields only: NOT added to the square
        o:setName(SHELTER_NAME)
    end)
    local sprite
    if o then pcall(function() sprite = o:getSprite() end) end
    if not (o and sprite) then
        print("[Railroader] cab shelter: could not build the marker object -- "
              .. "rain protection in the cab is OFF this session.")
        return nil
    end
    markerObj = o
    return markerObj
end

--------------------------------------------------------------------------
-- assertShelter(p) / clearShelter(p): the cab's roof, on and off. Called on
-- boarding, re-asserted every tick from RR_Ride.pinRider (setBed is a bare field
-- write -- cheaper than checking), and cleared on step-off.
--------------------------------------------------------------------------
function CabClimate.assertShelter(p)
    if not CabClimate.enabled then return false end
    p = p or getPlayer()
    local o = marker()
    if not (p and o) then return false end
    pcall(function() p:setBed(o) end)
    return true
end

function CabClimate.clearShelter(p)
    p = p or getPlayer()
    if not p then return end
    pcall(function() p:setBed(nil) end)
end

--------------------------------------------------------------------------
-- claustro(p): the cab as an enclosed space (channel 3 in the header). Called EVERY
-- FRAME from Ride.pinRider, because vanilla's own dose is a per-frame quantity scaled
-- by getThirtyFPSMultiplier() -- which already carries the fast-forward multiplier, so
-- waiting in the cab at x40 costs a claustrophobic exactly what it costs him in a car.
--
-- NO per-frame pcall CLOSURE (the v1.0.1 optimization rule: a closure allocated 60
-- times a second for a call that cannot throw). Instead the four engine calls are
-- probed ONCE, inside a pcall, the first time a player is available; if any of them is
-- missing the channel says so and stands down for the session. After that they are
-- made bare -- they have already been proven on this build.
--------------------------------------------------------------------------
local claustroOK    -- nil = not probed yet, true = armed, false = unavailable this session
local function claustroArm(p)
    if claustroOK ~= nil then return claustroOK end
    if not p then return false end          -- no player yet: leave it unprobed, try next frame
    local ok, err = pcall(function()
        local has = p:hasTrait(CharacterTrait.CLAUSTROPHOBIC)
        if type(has) ~= "boolean" then error("hasTrait returned " .. tostring(has)) end
        local m = getGameTime():getThirtyFPSMultiplier()
        if type(m) ~= "number" then error("getThirtyFPSMultiplier returned " .. tostring(m)) end
        local sq = p:getCurrentSquare()
        if sq then local _ = sq:isInARoom(); local _ = sq:getRoomSize() end
        p:getStats():add(CharacterStat.PANIC, 0)   -- the exact call the frame path makes
    end)
    claustroOK = ok and true or false
    if not ok then
        print("[Railroader] cab claustrophobia: the engine refused a probe (" .. tostring(err)
              .. ") -- the cab does NOT count as an enclosed space this session.")
    end
    return claustroOK
end

-- dry = true: work the number out and DO NOT apply it (report() only -- a diagnostic
-- that quietly panicked the character it was asked about would be its own bug).
function CabClimate.claustro(p, dry)
    if not (CabClimate.enabled and CabClimate.CLAUSTRO) then return 0 end
    p = p or getPlayer()
    if not (p and claustroArm(p)) then return 0 end
    if not p:hasTrait(CharacterTrait.CLAUSTROPHOBIC) then return 0 end

    -- The one live input: a cab standing inside a real Room (the depot shed) is already
    -- being charged for by the engine. RR_Cab.claustro subtracts it -- see its header.
    local inRoom, roomSize = false, 0
    local sq = p:getCurrentSquare()
    if sq and sq:isInARoom() then inRoom, roomSize = true, sq:getRoomSize() end

    local inc = Cab.claustro({
        claustrophobic = true,
        inRoom         = inRoom,
        roomSize       = roomSize,
        thirtyFps      = getGameTime():getThirtyFPSMultiplier(),
    })
    if inc > 0 and not dry then p:getStats():add(CharacterStat.PANIC, inc) end
    return inc
end

--------------------------------------------------------------------------
-- cabTile(rec): the world tile the DRIVER's seat is on -- not the body centre. The
-- loco is 15 tiles long; a heat source at its middle would warm the fuel tank and
-- miss the cab. Same body-local seat offset RR_Ride seats the driver with, so the
-- source lands on exactly the square the rider is pinned to.
--------------------------------------------------------------------------
-- The animal's drawn size, probed ONCE per loco and cached on the record. It is a
-- constant (rr_loco ships min == max), and cabTile is now called every tick by this file
-- AND by RR_CabLocker -- a pcall closure allocated twice a frame for a call that has
-- already been proven on this build is exactly what the v1.0.1 pass deleted elsewhere.
-- RR_Ride caches the same number on rec._seat when a driver boards; take that if it is
-- there rather than asking again.
local function animalSize(rec)
    local s = rec._cabSize
    if s then return s end
    local seat = rec._seat
    if seat and seat.size then rec._cabSize = seat.size; return seat.size end
    if rec.animal then
        local got
        pcall(function() got = rec.animal:getAnimalSize() end)
        if type(got) == "number" and got > 0 then rec._cabSize = got; return got end
        rec._cabSize = 0.7        -- the animal is here and refused: it will refuse again
        return 0.7
    end
    return 0.7                    -- no animal yet -- not cached, ask again next tick
end

local function cabTile(rec)
    local pose = rec and rec.lastPose
    if not pose then return nil end
    local size = animalSize(rec)
    -- The offset arithmetic is RR_Body.seatWorld -- the same answer the rider pin and
    -- the cab dome light need, kept in one place (see the note there: this file got it
    -- right and the dome light got it wrong, because each had its own copy).
    if not (RR.Body and RR.Body.seatWorld) then return nil end
    local x, y, z = RR.Body.seatWorld(pose, size)
    if not x then return nil end
    -- Z is FLOORED, not rounded: the engine matches a heat source to a character by
    -- `heatSource.getZ() == square.getZ()`, and a square's level is the truncation of the
    -- character's z. Rounding here would put the source on level 1 for any pose sitting
    -- above z=0.5 and the match would silently never happen.
    return math.floor(x), math.floor(y), math.floor(z)
end

--------------------------------------------------------------------------
-- WHICH SQUARES A SOURCE HAS TO STAND ON -- and why there can be more than one.
--
-- (Owner, 2026-08-12, after the per-tick follow above fixed the temperature: "the
-- temperature does not flicker any more, but the WIND moodle does.")
--
-- Everything that reads the driver's climate reads it off a SQUARE FIELD of the
-- character, and IsoMovingObject keeps TWO of them, refreshed at different points of
-- the frame:
--   * `current` -- recomputed in postupdate from the committed position
--                  (IsoMovingObject:970-983, `setCurrent(findCurrentGridSquare())`).
--   * `square`  -- copied from `current` at the top of the character's own update
--                  (IsoMovingObject:1091). This is the one that matters:
--                  ClimateManager.getAirTemperatureForCharacter (Thermoregulator) and
--                  Temperature.getWindChillAmountForPlayer (the moodle) both read
--                  `plr.square`.
-- We pin the rider from OnTick, which runs AFTER IsoWorld.update -- so when we place a
-- source, those two fields still hold the seat tile of one and two frames ago. At track
-- speed that is up to a tile behind the seat, and a tile is everything here: at dist 1
-- of a radius-2 source the driver gets HALF the lift, i.e. half the wind chill comes
-- back.
--
-- WHY ONE SYMPTOM WENT AND THE OTHER DID NOT, which is the useful part: the
-- thermoregulator INTEGRATES (skin and core temperatures move slowly), so a one-frame
-- dip is invisible in the temperature. The WINDCHILL moodle is an INSTANTANEOUS
-- THRESHOLD on `getTemperature() - airTemperature` (Moodle:519-535 over
-- MoodleStat.WINDCHILL, first level effectively at 10 degC -- vanilla's own first branch
-- tests `getHighestThreshold` where it clearly means the lowest). So in a hard wind it
-- blinks on every tile boundary while the temperature reads clean. A smoothed consumer
-- and a threshold consumer of the same number are not equally good instruments.
--
-- WE DO NOT WORK OUT WHICH FIELD WILL BE READ WHEN. We put a source on all of them: the
-- seat tile we computed, plus whatever `current` and `square` say while a rider is
-- aboard. That is, by construction, the complete set of squares the engine can attribute
-- to this character -- no frame-order argument to get wrong, no dependence on speed or
-- framerate. One source parked, two while rolling, three only in the frame after a
-- corner; all carry the same temperature, and overlapping them changes nothing because
-- IsoCell takes the MAX of everything in range.
--
-- REJECTED: pinning the engine's own fields with setCurrentSquareFromPosition() after
-- the rider pin. It would be exact and free -- but `current` is what zombie targeting,
-- separate(), the loot panel's 3x3, sound and lighting all key off, and postupdate pairs
-- it with setMovingSquare() to maintain the square's moving-object list, which we would
-- be skipping. That is a large blast radius for a heater. Recorded, not built.
--
-- No per-tick closures anywhere below (the v1.0.1 rule): the scratch table is reused and
-- every guarded engine call goes through pcall(f, args...), which allocates nothing.
--------------------------------------------------------------------------
CabClimate.RIDER_SQUARES = true   -- knob: false = the seat tile only (the 1.1 behaviour)
CabClimate.RIDER_SNAP    = 3      -- tiles: further than this from the seat and we don't believe it

local W = { 0,0,0, 0,0,0, 0,0,0 }   -- up to three tiles, flat x,y,z per slot; REUSED

-- The rider's own two square fields, raw. Called through pcall(riderSquares).
local function riderSquares()
    local p = getPlayer()
    if not p then return nil end
    local a, b = p:getCurrentSquare(), p:getSquare()
    local ax, ay, az, bx, by, bz
    if a then ax, ay, az = a:getX(), a:getY(), a:getZ() end
    if b then bx, by, bz = b:getX(), b:getY(), b:getZ() end
    return ax, ay, az, bx, by, bz
end

-- addTile(n, x,y,z, seat...) -> the new count. Refuses a nil, a duplicate, a different
-- level, anything further than RIDER_SNAP from the seat (a desynced player must not be
-- able to drag the cab's heater across the county), and anything past the third slot.
local function addTile(n, x, y, z, sx, sy, sz)
    if x == nil then return n end
    if sx ~= nil then
        if z ~= sz then return n end
        local snap = CabClimate.RIDER_SNAP
        if math.abs(x - sx) > snap or math.abs(y - sy) > snap then return n end
    end
    for i = 1, n do
        local o = (i - 1) * 3
        if W[o + 1] == x and W[o + 2] == y and W[o + 3] == z then return n end
    end
    if n >= 3 then return n end
    n = n + 1
    local o = (n - 1) * 3
    W[o + 1], W[o + 2], W[o + 3] = x, y, z
    return n
end

-- wantTiles(rec) -> how many tiles want a source, written into W in a STABLE order
-- (seat first, then `current`, then `square`) so the held set can be compared slot by
-- slot without sorting or allocating.
local function wantTiles(rec)
    local n = 0
    local sx, sy, sz = cabTile(rec)
    if sx then n = addTile(n, sx, sy, sz) end
    if rec.rider == true and CabClimate.RIDER_SQUARES then
        local ok, ax, ay, az, bx, by, bz = pcall(riderSquares)
        if ok then
            n = addTile(n, ax, ay, az, sx, sy, sz)
            n = addTile(n, bx, by, bz, sx, sy, sz)
        end
    end
    return n
end

-- heldMatches(rec, n): does the world already carry exactly the tiles now in W?
local function heldMatches(rec, n)
    local h = rec.cabHeat
    if (h and h.n or 0) ~= n then return false end
    for i = 1, n do
        local e, o = h[i], (i - 1) * 3
        if not (e and e.x == W[o + 1] and e.y == W[o + 2] and e.z == W[o + 3]) then return false end
    end
    return true
end

--------------------------------------------------------------------------
-- The three guarded engine calls, as module functions so the per-tick and
-- per-tile-crossing paths never allocate a closure.
--------------------------------------------------------------------------
local newSrc
local function cellAdd(x, y, z, temp)
    newSrc = IsoHeatSource.new(x, y, z, Cab.C.SRC_RADIUS, temp)
    getCell():addHeatSource(newSrc)
end
local function cellRemove(src)
    local cell = getCell()
    if cell then cell:removeHeatSource(src) end
end
local function srcInBounds(src) return src:isInBounds() end
local function srcSetTemp(src, t) src:setTemperature(t) end

local function removeEntry(e)
    if e and e.src then pcall(cellRemove, e.src) end
end

--------------------------------------------------------------------------
-- dropSources(rec): unregister every heat source this loco has on the world.
--------------------------------------------------------------------------
local function dropSources(rec)
    local h = rec and rec.cabHeat
    if not h then if rec then rec.cabHeat = nil end return end
    for i = 1, h.n or 0 do removeEntry(h[i]) end
    rec.cabHeat = nil
end

--------------------------------------------------------------------------
-- reconcile(rec, ambientC, n): make the world's heat sources match W (or work out W
-- afresh if the caller has not). Slot-aligned, so a set that has shifted by one tile
-- rebuilds only the slots that actually moved.
--------------------------------------------------------------------------
local function reconcile(rec, ambientC, n)
    if not Cab.wants(rec.cab, ambientC, rec.rider == true) then
        dropSources(rec)
        return
    end
    if n == nil then n = wantTiles(rec) end
    if n == 0 then return end

    local cabC = Cab.cabTempC(rec.cab and rec.cab.waterC, ambientC)
    local temp = Cab.heatSourceTemp(cabC, ambientC)

    -- The engine culls sources whose tile has left the loaded chunk map without telling
    -- us, leaving the handle live but unregistered. One handle out of bounds means the
    -- whole set is (they are within three tiles of each other): forget it and rebuild.
    local h = rec.cabHeat
    if h then
        for i = 1, h.n or 0 do
            local e = h[i]
            local ok, inb = pcall(srcInBounds, e and e.src)
            if not ok or inb == false then dropSources(rec); h = nil; break end
        end
    end

    h = rec.cabHeat
    if not h then h = { n = 0 }; rec.cabHeat = h end
    local had = h.n or 0

    for i = 1, n do
        local o = (i - 1) * 3
        local x, y, z = W[o + 1], W[o + 2], W[o + 3]
        local e = h[i]
        if e and e.x == x and e.y == y and e.z == z then
            if e.temp ~= temp then                        -- settable in place, unlike x/y/z
                if pcall(srcSetTemp, e.src, temp) then e.temp = temp end
            end
        else
            removeEntry(e)
            newSrc = nil
            local ok, err = pcall(cellAdd, x, y, z, temp)
            if ok and newSrc then
                h[i] = { src = newSrc, x = x, y = y, z = z, temp = temp }
                -- Say it ONCE per loco, the first time a source is really on the world. A
                -- silent pcall here is what made the first field failure undiagnosable:
                -- there was no telling "the heater is still warming" from "the API call
                -- never worked".
                if not rec.cabHeatLogged then
                    rec.cabHeatLogged = true
                    print(string.format("[Railroader] cab heat source placed at (%d,%d,%d) r=%d "
                          .. "temp=%d (cab %.1f C, air %.1f C).",
                          x, y, z, Cab.C.SRC_RADIUS, temp, cabC, ambientC))
                end
            else
                -- NEVER silent: a failure here means no warmth and no wind block, and the
                -- driver has no way to see it from inside the cab.
                h[i] = nil
                if not rec.cabHeatFailed then
                    rec.cabHeatFailed = true
                    print("[Railroader] cab heat source FAILED to register: " .. tostring(err)
                          .. " -- the cab gives no warmth and does not block the wind this session.")
                end
                n = i - 1              -- a hole would break the count; stop the set here
                break
            end
        end
    end

    for i = had, n + 1, -1 do          -- the set has shrunk (a rider stepped off, say)
        removeEntry(h[i]); h[i] = nil
    end
    h.n = n
end

--------------------------------------------------------------------------
-- onSpawn(rec, waterC): give the record its climate state. waterC comes from
-- modData on a re-adoption (a loco parked warm an hour ago is still warm); a fresh
-- spawn starts at air temperature, which is where a machine that has stood in the
-- weather since the apocalypse actually is.
--------------------------------------------------------------------------
function CabClimate.onSpawn(rec, waterC)
    if not (CabClimate.enabled and rec) then return end
    rec.cab = Cab.newState(ambient())
    if waterC then rec.cab.waterC = waterC end
    rec.cabHeat = nil
    rec.cabAcc  = 0
end

--------------------------------------------------------------------------
-- update(rec, dtGame): called every tick from RR_TrainEntity (driving AND derailed
-- -- a wreck is still a cab with a seat and a roof in it).
--
-- The water temperature runs on GAME time, like fuel and the battery: an idling loco
-- left under x40 warms up 40x faster, and so does the block cooling overnight.
--
-- WHERE THE SOURCE STANDS IS *NOT* ON THE TIMER ANY MORE (Yakov, 2026-08-12: "it gets
-- cold inside the locomotive -- fine when stationary, the temperature fluctuates while
-- moving; I started noticing this once the frost set in").
--
-- It used to be, on the argument written into this header: heat is not a per-frame
-- quantity, so reconciling at 2 Hz is plenty. That is true of the TEMPERATURE and false
-- of the PLACE. A tile is a metre (RR_Drive.METERS_PER_TILE), the cab does track speed,
-- and Cab.C.SRC_RADIUS is 2 -- so within half a second of a reconcile the driver has
-- walked out the far side of his own heater, and IsoCell's radius test is a HARD gate,
-- not a fade (IsoCell.java:4463 -- `distSq < radius*radius`, or the source is not
-- considered at all). Past it he is back on raw outdoor air WITH the wind chill, which
-- is the one thing a cold cab was supposed to buy him. Hence the reported shape exactly:
-- correct parked, sawtoothing while rolling, and invisible until the frost made the gap
-- between cab and outside big enough to feel. Cab.feltTempC is the arithmetic.
--
-- So the position test runs EVERY tick and is deliberately cheap -- the seat tile (pure
-- arithmetic on a cached size) and three integer compares against the tile the source
-- was built on. The expensive path (remove + rebuild, since x/y/z are final) runs only
-- when the cab has actually crossed a tile boundary, and the slow MIN_INTERVAL timer
-- still owns everything that genuinely is not per-frame: whether a source is wanted at
-- all, the isInBounds re-check, and the temperature.
--
-- This is the same defect the cab locker had, for the same reason, found the same way
-- (see RR_CabLocker.update). Two systems hang off the seat tile and both were given a
-- timer; the rule for anything that follows the cab is that FOLLOWING is per-tick.
--------------------------------------------------------------------------
-- water(rec, dtGame) -> before, after, amb: the cooling water's half alone -- the chemistry, on the game
-- clock. The full update below calls it; RR_TrainEntity's far path (a locomotive far from every player,
-- standing) calls ONLY it through cool(): her block still warms and cools while nobody is near, and her
-- heat sources (on squares nobody has loaded) are put right by the next near update.
local waterEnv = { running = false, ambientC = 0 }
local function water(rec, dtGame)
    local amb = ambient()
    local before = Cab.heatFrac(rec.cab.waterC)
    waterEnv.running  = (rec.engine and rec.engine.running) == true
    waterEnv.ambientC = amb
    Cab.tick(rec.cab, dtGame or 0, waterEnv)
    rec.cab.ambientC = amb        -- cached so the seated HUD line can show the cab temperature
    return before, Cab.heatFrac(rec.cab.waterC), amb
end

function CabClimate.cool(rec, dtGame)
    if not (CabClimate.enabled and rec and rec.cab) then return end
    water(rec, dtGame)
end

function CabClimate.update(rec, dtGame)
    if not (CabClimate.enabled and rec) then return end
    if not rec.cab then CabClimate.onSpawn(rec) end

    local before, _, amb = water(rec, dtGame)

    -- The heater crossing its threshold is the one moment the driver most wants to know
    -- about, in both directions: it is the difference between "wait, it is coming" and
    -- "get out and find a house".
    local after = Cab.heatFrac(rec.cab.waterC)
    if before <= 0 and after > 0 then
        print(string.format("[Railroader] cab heater: water past %d C -- the cab is starting to warm.",
              Cab.C.HEAT_MIN_C))
    elseif before > 0 and after <= 0 then
        print("[Railroader] cab heater: the water has gone cold -- no more heat in the cab.")
    end

    -- The cheap per-tick half: are the sources still standing on the squares that want
    -- one? Only an EXISTING set can be stale this way -- with no source on the world,
    -- whether one is wanted at all is the slow timer's decision.
    local held = (rec.cabHeat and rec.cabHeat.n) or 0
    local n, moved = nil, false
    if held > 0 then
        n = wantTiles(rec)
        moved = not heldMatches(rec, n)
    end

    rec.cabAcc = (rec.cabAcc or 0) + (dtGame or 0)
    local due  = rec.cabAcc >= CabClimate.MIN_INTERVAL
    if not (moved or due) then return end
    if due then rec.cabAcc = 0 end
    reconcile(rec, amb, n)                    -- n is nil when nothing is on the world yet
end

--------------------------------------------------------------------------
-- onRemove(rec): the loco is gone. Every heat source must go with it, or a patch of
-- empty track stays warm for the rest of the session.
--------------------------------------------------------------------------
function CabClimate.onRemove(rec)
    dropSources(rec)
    if rec then rec.cab = nil end
end

--------------------------------------------------------------------------
-- Console helper: what does the cab read right now? (Not gated -- a console call
-- can't be hit by accident, and it is how a tester reports "the cab is freezing".)
--
-- It prints BOTH sides on purpose: what our model INTENDS (water / cab temperature /
-- the heat-source integer we built) and what the ENGINE actually gives the character
-- back (Thermoregulator.getTemperatureAirAndWind -- the number that already has the
-- wind chill and every heat source folded in). Those two agreeing is the whole test:
-- eyeballing the cold moodle cannot tell a working heat source from a lucky day.
--   * "felt" == cab  while seated  -> the source and the wind-chill cancel both work
--   * "felt" <  air  while stood outside in wind -> that is the chill we are cancelling
--   * bed=Shelter -> the rain path is armed; wet should fall, not climb, in a downpour
--------------------------------------------------------------------------
function CabClimate.report()
    local list = (RR.TrainEntity and RR.TrainEntity.active) or {}
    local amb = ambient()
    print(string.format("[Railroader] outside air %.1f C", amb))

    -- The character's own side of it, straight from the engine.
    local p = getPlayer()
    local feltAW                       -- kept for the wind line below
    if p then
        local felt, core, bed, wet
        pcall(function()
            local tr = p:getBodyDamage():getThermoregulator()
            felt = tr:getTemperatureAirAndWind()
            core = tr:getCoreTemperature()
        end)
        pcall(function()
            local b = p:getBed()
            bed = b and b:getName() or "none"
        end)
        pcall(function()
            local bps, sum, n = p:getBodyDamage():getBodyParts(), 0, 0
            for i = 0, bps:size() - 1 do sum = sum + bps:get(i):getWetness(); n = n + 1 end
            if n > 0 then wet = sum / n end
        end)
        feltAW = felt
        print(string.format("  player: felt %.1f C  core %.2f C  wetness %.1f%%  bed=%s  resting=%s",
              felt or -999, core or -999, wet or -1, tostring(bed),
              tostring(p:isResting() == true)))

        -- Channel 3. Printed even for a character without the trait, because "nothing is
        -- happening" and "the trait is not on this character" are the two answers a tester
        -- has to be able to tell apart -- and panic decays, so a snapshot of the stat alone
        -- proves nothing either way.
        local phobic, panic, room = false, -1, "outdoors"
        pcall(function() phobic = p:hasTrait(CharacterTrait.CLAUSTROPHOBIC) == true end)
        pcall(function() panic = p:getStats():get(CharacterStat.PANIC) end)
        pcall(function()
            local sq = p:getCurrentSquare()
            if sq and sq:isInARoom() then room = "room size " .. tostring(sq:getRoomSize()) end
        end)
        print(string.format("  claustrophobia: trait=%s  channel=%s  panic %.1f  square=%s  (per-frame dose now %.4f)",
              tostring(phobic),
              (CabClimate.enabled and CabClimate.CLAUSTRO) and (claustroOK == false and "PROBE FAILED" or "on") or "off",
              panic, room, CabClimate.claustro(p, true)))
    end

    -- THE WIND, AS A NUMBER RATHER THAN AS A MOODLE -- the instrument the 2026-08-12 report
    -- needed. `residual` is exactly what Temperature.getWindChillAmountForPlayer computes
    -- and the WINDCHILL moodle then thresholds, so it tells "the cancel is working" from
    -- "it is a degree out" from "it is blinking", which the moodle icon cannot.
    local wind
    pcall(function() wind = getClimateManager():getWindspeedKph() end)
    if feltAW then
        local residual = amb - feltAW
        if residual < 0 then residual = 0 end
        print(string.format("  wind %.1f kph  residual chill on the driver %.1f C  "
              .. "(the moodle shows from %d C -- seated it must be 0.0)",
              wind or -1, residual, Cab.C.WINDCHILL_MOODLE_C))
    end

    for i, e in ipairs(list) do
        local w    = e.cab and e.cab.waterC
        local cabC = Cab.cabTempC(w, amb)
        local h    = e.cabHeat
        print(string.format("  loco %d: water %.1f C (%s)  cab %.1f C  sources=%d temp=%s  rider=%s",
              i, w or -1, Cab.waterLabel(w), cabC,
              (h and h.n) or 0,
              (h and h[1] and tostring(h[1].temp)) or "none",
              tostring(e.rider == true)))

        -- WHERE the sources stand, against the squares the ENGINE will read. The line the
        -- report needed and could not have: everything printed above was CORRECT while the
        -- cab was freezing -- the water was hot, the cab temperature was 22, the source was
        -- on the world at the right temperature -- and it was sitting back down the track.
        -- A heat source is a position AND a temperature, and only one of them was on screen.
        -- "adrift" is the whole diagnosis, and it must read 0.0 for the driver's own square.
        local sx, sy, sz = cabTile(e)
        local ok, ax, ay, az, bx, by, bz = pcall(riderSquares)
        if not ok then ax, bx = nil, nil end
        print(string.format("    seat %s   engine reads current %s / square %s",
              sx and string.format("(%d,%d,%d)", sx, sy, sz) or "(unknown)",
              ax and string.format("(%d,%d,%d)", ax, ay, az) or "(none)",
              bx and string.format("(%d,%d,%d)", bx, by, bz) or "(none)"))
        for k = 1, (h and h.n) or 0 do
            local q = h[k]
            print(string.format("      source %d at (%d,%d,%d) temp=%d", k, q.x, q.y, q.z, q.temp))
        end
        -- What the driver's OWN square (the field both consumers read) gets out of the set:
        -- the nearest source wins, because IsoCell takes the max.
        if bx and h and h.n and h.n > 0 then
            local best
            for k = 1, h.n do
                local q = h[k]
                if q.z == bz then
                    local dx, dy = q.x - bx, q.y - by
                    local d = math.sqrt(dx * dx + dy * dy)
                    if best == nil or d < best then best = d end
                end
            end
            if best then
                print(string.format("      -> %.1f tiles adrift of the driver's square; at that "
                      .. "distance the model gives him %.1f C%s",
                      best, Cab.feltTempC(cabC, amb, best),
                      best > 0 and "  <-- SHOULD BE 0.0 WHILE SEATED" or ""))
            else
                print("      -> no source on the driver's level -- not considered at all")
            end
        end
    end
end

-- Exposed because RR_CabLocker needs the SAME tile (the locker stands on the seat
-- square, so the loot panel's 3x3 scan around the pinned driver finds it). Shared
-- rather than copied: the floored -- not rounded -- Z above is subtle enough to get
-- wrong a second time.
CabClimate.cabTile = cabTile

RR = RR or {}
RR.CabClimate = CabClimate
print("[Railroader] RR_CabClimate.lua: loaded OK.")

return CabClimate
