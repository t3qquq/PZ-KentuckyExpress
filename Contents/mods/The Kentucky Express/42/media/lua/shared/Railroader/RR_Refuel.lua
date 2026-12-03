--***********************************************************************
-- Railroader / RR_Refuel  -- diesel refuelling from the depot's finite reserve.
--
-- PURE LUA, NO ENGINE DEPENDENCIES -- unit-tested in a bare interpreter
-- (tests/run_tests.lua). The client adapter (RR_Depot / the world-object menu)
-- supplies the loco's tank state (Engine.fuel / FUEL_CAP) and the depot reserve
-- (a number in the save's RR_World ModData); everything that decides HOW MUCH
-- diesel moves lives here as pure functions.
--
-- The story (Task: refuelling): a small branch-line depot has a bulk diesel tank
-- with whatever was left in it at the outbreak -- a FINITE reserve, rolled once
-- when the depot first materialises (rollReserve). The survivor tops the loco up
-- from it at the service point (d = DEPOT.distance); when the tank runs dry there
-- is no resupply yet, so fuel is a real resource to ration. There is intentionally
-- NO jerry-can top-up of the reserve (locked design decision) -- add one later if
-- the economy needs it.
--
-- THERE IS MORE THAN ONE TANK (owner, 2026-07-30). Every tank is a STATION in the
-- registry below, each with its OWN reserve rolled and persisted separately, so
-- draining one does not touch the other. The registry lives here, in pure code,
-- because the thing most likely to break silently with two tanks is *which* tank
-- the menu is talking to -- drain Valley Station's reserve while standing at
-- Muldraugh and nothing in-game would look wrong until the depot ran dry early.
-- So station lookup (nearestStation) and the "is she parked at THIS tank" test
-- (inZone) are pure functions with tests, not inline client arithmetic.
--
-- Units: fuel is in Engine units (FUEL_CAP = 600 = a full loco tank). The reserve
-- is measured in the same units; rollReserve expresses it as a multiple of a full
-- tank so it stays honest if FUEL_CAP is retuned.
--***********************************************************************

local Refuel = {}

local function clamp(x, lo, hi)
    if x < lo then return lo elseif x > hi then return hi else return x end
end

--------------------------------------------------------------------------
-- Tunables.
--------------------------------------------------------------------------
-- How fast diesel flows into the loco (Engine units / second). At 30 u/s a full
-- 600-unit tank fills from empty in ~20 s -- long enough to feel like fuelling a
-- locomotive, short enough not to be a chore.
Refuel.RATE = 30

-- The depot's bulk reserve when the world first spawns it, as a multiple of a full
-- loco tank. min 2 .. max 4 tanks => a handful of line runs before the depot is dry
-- and the loco becomes a stranded asset unless it was parked back at the service
-- point. Rolled once (rollReserve) and stored per-save.
Refuel.RESERVE = { MIN_TANKS = 2.0, MAX_TANKS = 4.0 }

--------------------------------------------------------------------------
-- rollReserve(roll, fuelCap) -> the depot's starting diesel reserve (units).
-- roll in [0,1) (ZombRandFloat in-game, a fixed number in tests) picks linearly
-- between MIN_TANKS and MAX_TANKS full tanks. Date-independent: diesel that was in
-- the depot tank at the outbreak does not evaporate.
--------------------------------------------------------------------------
function Refuel.rollReserve(roll, fuelCap)
    local r   = clamp(tonumber(roll) or 0.5, 0, 1)
    local cap = tonumber(fuelCap) or 600
    local R   = Refuel.RESERVE
    return (R.MIN_TANKS + r * (R.MAX_TANKS - R.MIN_TANKS)) * cap
end

--------------------------------------------------------------------------
-- canRefuel(fuel, fuelCap, reserve) -> true if there is diesel to give AND room
-- to take it. The menu uses this to show/grey the "Refuel locomotive" option.
--------------------------------------------------------------------------
function Refuel.canRefuel(fuel, fuelCap, reserve)
    local f   = math.max(0, tonumber(fuel) or 0)
    local cap = tonumber(fuelCap) or 0
    return not Refuel.isDry(reserve) and f < cap - 1e-6
end

--------------------------------------------------------------------------
-- A DRAINED TANK IS DRY, NOT "ALMOST EMPTY" (player report, 2026-11-09). Every
-- transfer subtracts a float, so a tank pumped to the last drop could be left
-- holding 1e-13 units: the menu tested `reserve <= 0` and offered both entries,
-- the locomotive's fill moved nothing and said "Refuelled", and the can fill was
-- dropped by its own isValid (canSiphon wants > 1e-6) without a word. Below
-- DRY_BELOW -- the same floor as MIN_DELIVERY, the least a fill ever moves -- a
-- tank holds nothing. `settle` is what every reader and writer of a reserve goes
-- through, so a save already carrying such a residue reads dry on load.
--------------------------------------------------------------------------
Refuel.DRY_BELOW = 0.05

function Refuel.isDry(reserve)
    return (tonumber(reserve) or 0) < Refuel.DRY_BELOW
end

function Refuel.settle(reserve)
    local r = tonumber(reserve) or 0
    if r < Refuel.DRY_BELOW then return 0 end
    return r
end

--------------------------------------------------------------------------
-- fillAmount(fuel, fuelCap, reserve) -> how much a full top-up would move right
-- now: limited by the tank's remaining room AND the reserve. Handy for sizing a
-- one-shot action (duration ~ amount / RATE).
--------------------------------------------------------------------------
function Refuel.fillAmount(fuel, fuelCap, reserve)
    local f   = math.max(0, tonumber(fuel) or 0)
    local cap = tonumber(fuelCap) or 0
    local res = Refuel.settle(reserve)
    return math.max(0, math.min(cap - f, res))
end

--------------------------------------------------------------------------
-- A HOSE THAT IS PULLED OUT HALFWAY HAS STILL DELIVERED HALF, and until the second
-- MP evening (2026-08-23) not one of the mod's four diesel transfers behaved that
-- way on a server. The report: a player broke off a tank fill "at the very end" and
-- the locomotive came away with NOTHING in her -- so the progress bar was a promise
-- the mechanic did not keep, and the driver had no way to tell a cancelled fill from
-- a fill that never started.
--
-- Where it came from: the whole transfer was booked in the timed action's `perform()`,
-- the one method an interrupted action never reaches. `RR_DepotRefuelAction` was the
-- single exception and only in SINGLEPLAYER, where `pushFuel` moved a per-frame
-- increment -- and even that opened with `if RR.MPClient then return end`. So the
-- intent existed, in one of four actions, in one of two game modes.
--
-- delivered(total, frac) is that intent stated ONCE, for both ends of the wire: the
-- client scales what it applies locally, the server scales what it books, and neither
-- carries its own arithmetic. `frac` is the timed action's own `getJobDelta()`.
--
-- MIN_DELIVERY exists because the alternative is worse than nothing: a fill abandoned
-- two frames in would otherwise bill the reserve for a millionth of a unit, spend a
-- drainable's use and print "refuelled" over a gauge that did not move. Below it,
-- nothing happened at all -- which is the honest reading of a hose that was never
-- really opened.
--------------------------------------------------------------------------
Refuel.MIN_DELIVERY = 0.05

function Refuel.delivered(total, frac)
    local t = tonumber(total) or 0
    local f = tonumber(frac)  or 0
    if t <= 0 or f <= 0 then return 0 end
    if f >= 1 then return t end
    local d = t * f
    if d < Refuel.MIN_DELIVERY then return 0 end
    return d
end

--------------------------------------------------------------------------
-- transfer(fuel, fuelCap, reserve, dt, rate) -> added, newFuel, newReserve.
-- Moves rate*dt units of diesel from the depot reserve into the tank, capped by
-- both the tank's remaining room and the reserve. Per-tick drip: the client calls
-- it each frame of the timed action. rate defaults to Refuel.RATE.
--------------------------------------------------------------------------
function Refuel.transfer(fuel, fuelCap, reserve, dt, rate)
    local f   = math.max(0, tonumber(fuel) or 0)
    local cap = tonumber(fuelCap) or 0
    local res = math.max(0, tonumber(reserve) or 0)
    local step = math.max(0, (tonumber(rate) or Refuel.RATE) * (tonumber(dt) or 0))
    local added = math.min(step, math.max(0, cap - f), res)
    return added, clamp(f + added, 0, cap), res - added
end

--------------------------------------------------------------------------
-- THE STATION REGISTRY. One entry per bulk diesel tank in the world.
--
--   id         a stable key (goes in log lines and console helpers).
--   follows    "depot" = the anchor is not a fixed coordinate but the route point
--              RR_Depot.point() plus the client's TANK_OFFSET. Only the Muldraugh
--              depot works this way, because its tank is placed relative to the
--              service point the loco spawns at.
--   at         {x,y,z} of the tank's NW CORNER for a wayside tank at a fixed spot.
--              This is the one number to change to move a tank.
--   rail       {x,y,z} on the rails where the loco must stand to be fuelled. Not
--              derived from `at`: which track serves a tank is a map fact, not a
--              geometric one (Valley Station's tank stands BETWEEN two tracks -- the
--              main to its east and the terminal's platform road to its west -- and
--              only one of them is the one you fuel from).
--   zone       how far (tiles) the loco may sit from `rail` and still count as
--              "parked here"; nil = the client's default ServiceDepot.ZONE. Worth
--              setting where a second track runs within the default radius, so a
--              loco standing on the WRONG road cannot be fuelled from this tank.
--   mdReserve  / mdStand  the RR_World ModData keys holding this station's reserve
--              and its placed-tank coords. The Muldraugh entry KEEPS THE LEGACY
--              UNSUFFIXED KEYS ("rrFuelReserve"/"rrStand") so existing saves carry
--              their reserve and their already-placed tank across this change.
--   approach   how near (tiles) a survivor must come for a wayside tank to
--              materialise -- its chunk has to be streamed in first, the same
--              reason the loco spawns on approach (Task 1.J).
--------------------------------------------------------------------------
Refuel.STATIONS = {
    {
        id        = "muldraugh",
        follows   = "depot",
        mdReserve = "rrFuelReserve",     -- LEGACY key -- do not rename (save compat)
        mdStand   = "rrStand",           -- LEGACY key -- do not rename (save compat)
    },
    {
        id        = "valley",
        -- Valley Station freight terminal. Owner-picked spot, 2026-07-30.
        at        = { x = 12655, y = 4441, z = 0 },
        -- You fuel from the TERMINAL's PLATFORM ROAD, not from the main (owner,
        -- 2026-07-30). Two tracks pass this tank: route "main" runs dead straight
        -- along x = 12665 to its east, and the freight terminal's unloading-platform
        -- loop (`freight_terminal_1`) runs dead straight along x = 12651 to its west.
        -- The platform road is the one a loco is actually spotted on to be worked, so
        -- that is the rail she has to stand on -- 4 tiles west of the tank.
        rail      = { x = 12651, y = 4443, z = 0 },
        -- ...and the main line is only 14 tiles from that point, i.e. EXACTLY the
        -- default zone (inZone is inclusive at the radius), so without a tighter one a
        -- loco parked out on the main would qualify too and the distinction above
        -- would be decorative. 12 keeps a 2-tile margin while still letting a
        -- 15-tile body that overlaps the tank count as spotted.
        zone      = 12,
        mdReserve = "rrFuelReserve_valley",
        mdStand   = "rrStand_valley",
        approach  = 40,
    },
}

--------------------------------------------------------------------------
-- THE MAP'S OWN TANKS (owner, 2026-10-16). Inside the Valley Station freight shed
-- (val_shop_mid in RR_Sites) stand five big white 4x2 tanks the MAP already carries --
-- vanilla `industry_02_280..287` (top row 284..287, bottom row 280..283), read out of
-- cell 49_17's .lotpack, scenery with no fuel property of their own. They are stations
-- like the two above with three differences:
--   * `map = true`: nothing is placed -- `at` is the NW corner of the tank that is
--     already there, so there is no `mdStand` key; a tank someone has smashed is
--     simply not offered (the adapters look for these sprites on its footprint);
--   * the reserve is FULL OR EMPTY, never in between (rollMapReserve below);
--   * they are served from `freight_terminal_3`, the shed road at x = 12705, four
--     tiles east of the tanks' east face. The road dead-ends at y = 4367, so even the
--     north tank is reachable: her centre stops ~4376, five tiles from its rail point.
--
-- ids and keys are SAVE FORMATS (the reserve is rolled once into RR_World): renaming
-- one re-rolls that tank in every existing save.
--------------------------------------------------------------------------
Refuel.MAP_TANK_SPRITES = {
    "industry_02_280", "industry_02_281", "industry_02_282", "industry_02_283",
    "industry_02_284", "industry_02_285", "industry_02_286", "industry_02_287",
}

-- the NW corner's y of each white tank, north to south (all have NW x = 12697).
local VALLEY_WHITE_Y = { 4370, 4373, 4410, 4413, 4416 }
for i, y in ipairs(VALLEY_WHITE_Y) do
    Refuel.STATIONS[#Refuel.STATIONS + 1] = {
        id        = "valley_white_" .. i,
        map       = true,
        at        = { x = 12697, y = y, z = 0 },
        -- on freight_terminal_3, level with the tank's middle
        rail      = { x = 12705, y = y + 1, z = 0 },
        -- 10: a body overlapping the tank's latitude counts; the main (x = 12665) is
        -- 40 tiles off, so no other road can qualify.
        zone      = 10,
        mdReserve = "rrFuelReserve_vw" .. i,
        approach  = 40,
    }
end

--------------------------------------------------------------------------
-- TANK VOLUME IS IN REAL GALLONS, NOT IN "LOCO TANKS" (owner, 2026-10-16). Other
-- locomotive models are coming, each with its own fuel tank, so a GP7 tank is not a
-- unit of anything. A tank is described by what it held, and ONE factor turns real
-- gallons into the game's fuel units:
--
--   UNITS_PER_GALLON = 0.75  -- Engine.C.FUEL_CAP 600 units IS the GP7's 800-gal tank.
--
-- A future model's tank is then its own gallons x this factor, and every bulk tank
-- holds the same diesel whichever locomotive drinks it. (This is the LOCOMOTIVE's scale.
-- The diesel CAN has its own, RR_DieselFluid.UNITS_PER_LITRE 3.0, a gameplay knob that
-- does not agree with it -- by design, see that file.)
--
-- TANK_GALLONS = 10 000: the typical 1990s shop-built horizontal steel tank (UL-142,
-- ~10.5 ft x ~16 ft) at a depot or a fuel rack -- ~12.5 GP7 fills. It is EVERY bulk
-- tank's capacity, the two placed ones included (owner).
--------------------------------------------------------------------------
Refuel.UNITS_PER_GALLON = 0.75
Refuel.TANK_GALLONS     = 10000

-- fullReserve() -> what a full bulk tank holds, in Engine fuel units.
function Refuel.fullReserve()
    return (tonumber(Refuel.TANK_GALLONS) or 0) * (tonumber(Refuel.UNITS_PER_GALLON) or 0)
end

-- unitsToGallons(u) -> real gallons, for reports.
function Refuel.unitsToGallons(u)
    local k = tonumber(Refuel.UNITS_PER_GALLON) or 0
    if k <= 0 then return 0 end
    return (tonumber(u) or 0) / k
end

--------------------------------------------------------------------------
-- THE ROLL (owner, 2026-10-16): no tank stands half-empty.
--   * the two PLACED tanks (Muldraugh depot, Valley at the shed approach) are the
--     guaranteed diesel: ALWAYS FULL;
--   * a MAP tank (Valley's white tanks) is FULL with FULL_CHANCE, otherwise EMPTY.
-- A save that already rolled keeps what it has: the roll fires only while the key is
-- absent. Knobs, read at roll time.
--------------------------------------------------------------------------
Refuel.MAP_TANK = { FULL_CHANCE = 0.8 }

-- rollMapReserve(roll) -> fullReserve() or 0.
function Refuel.rollMapReserve(roll)
    local r = tonumber(roll) or 0.5
    if r < (tonumber(Refuel.MAP_TANK.FULL_CHANCE) or 0) then return Refuel.fullReserve() end
    return 0
end

-- rollFor(st, roll) -> the starting reserve for THIS station. Both ends (client and
-- server) call this. A third argument (an old fuel-cap) is accepted and ignored.
-- rollReserve (the old 2..4-loco-tank spread) stays for anyone calling it; nothing
-- ships through it any more.
function Refuel.rollFor(st, roll)
    if st and st.map then return Refuel.rollMapReserve(roll) end
    return Refuel.fullReserve()
end

-- isMapTankSprite(name) -> true for one of the white tank's eight tiles.
function Refuel.isMapTankSprite(name)
    for _, n in ipairs(Refuel.MAP_TANK_SPRITES) do
        if n == name then return true end
    end
    return false
end

--------------------------------------------------------------------------
-- station(id) -> the registry entry, or nil.
--------------------------------------------------------------------------
function Refuel.station(id)
    for _, st in ipairs(Refuel.STATIONS) do
        if st.id == id then return st end
    end
    return nil
end

--------------------------------------------------------------------------
-- tankCentre(nwX, nwY, w, h) -> cx, cy
-- The middle of a w x h tank whose NW corner is (nwX, nwY). Menu distance is
-- measured from the centre, not the corner, so a survivor standing at the far end
-- of a 4-tile tank is still "at" it.
--------------------------------------------------------------------------
function Refuel.tankCentre(nwX, nwY, w, h)
    return (tonumber(nwX) or 0) + (tonumber(w) or 0) * 0.5,
           (tonumber(nwY) or 0) + (tonumber(h) or 0) * 0.5
end

--------------------------------------------------------------------------
-- standDistance(px, py, c) -> tiles from (px,py) to the NEAREST POINT of a tank.
-- `c` is one entry of the list nearestStation takes: { x, y } is the tank CENTRE and
-- the optional { w, h } its footprint in tiles.
--
-- With w/h the tank is an axis-aligned RECTANGLE and this is the standard point-to-box
-- distance -- 0 while standing on it, and "1 tile" means one tile of clearance from
-- the tank's EDGE. Without them it degrades to plain centre distance, which is what it
-- used to be everywhere. That distinction only started to matter when the menu reach
-- came down to arm's length (owner, 2026-07-30): measured to the middle of a 4x2 tank,
-- a reach of 1 is unreachable at the long sides (2 tiles of tank stand between the
-- survivor and the centre) while still being generous off the short ends. Same fix,
-- and the same reason, as RR_Body.hullDistance for the 15-tile loco.
--------------------------------------------------------------------------
function Refuel.standDistance(px, py, c)
    c = c or {}
    local dx = math.abs((tonumber(px) or 0) - (tonumber(c.x) or 0)) - (tonumber(c.w) or 0) * 0.5
    local dy = math.abs((tonumber(py) or 0) - (tonumber(c.y) or 0)) - (tonumber(c.h) or 0) * 0.5
    if dx < 0 then dx = 0 end
    if dy < 0 then dy = 0 end
    return math.sqrt(dx * dx + dy * dy)
end

--------------------------------------------------------------------------
-- THE TANK AND ARM'S LENGTH, ONCE, FOR BOTH ENDS (2026-09-21). A bulk tank is a
-- TANK_W x TANK_H block whose NW corner is where it was placed, and a survivor may
-- work it from REACH tiles of its EDGE. The client's menu (RR_ServiceDepot) and the
-- server's authority (RR_ServerTrain.nearStation) both ask standReach.
--
-- The server used to keep its own rule -- 2 tiles from the tank's NW CORNER -- so
-- anyone standing by the south face or the east half of the tank (at Valley Station
-- that is the side the locomotive stands on) was offered the fill, watched the bar
-- run, and had the whole transfer refused as IGUI_RR_Reject_TankTooFar at the end,
-- or, stopped early, lost what had flowed. It read as "the progress was reset".
--------------------------------------------------------------------------
Refuel.TANK_W = 4
Refuel.TANK_H = 2
Refuel.REACH  = 1.0

-- standReach(px, py, nwX, nwY) -> tiles from (px,py) to the nearest point of the
-- tank placed with its NW corner at (nwX, nwY).
function Refuel.standReach(px, py, nwX, nwY)
    local cx, cy = Refuel.tankCentre(nwX, nwY, Refuel.TANK_W, Refuel.TANK_H)
    return Refuel.standDistance(px, py, { x = cx, y = cy, w = Refuel.TANK_W, h = Refuel.TANK_H })
end

--------------------------------------------------------------------------
-- inZone(ax, ay, bx, by, r) -> true if b is within r of a (plain circle).
--------------------------------------------------------------------------
function Refuel.inZone(ax, ay, bx, by, r)
    local dx = (tonumber(bx) or 0) - (tonumber(ax) or 0)
    local dy = (tonumber(by) or 0) - (tonumber(ay) or 0)
    local rr = tonumber(r) or 0
    return (dx * dx + dy * dy) <= rr * rr
end

--------------------------------------------------------------------------
-- nearestStation(px, py, centres, reach) -> id, dist
-- centres is what the client resolved this frame: a list of { id, x, y } tank
-- centres, each optionally carrying its footprint { w, h } so the distance is
-- measured to the tank's EDGE rather than its middle (standDistance). A station whose
-- tank is not placed yet simply is not in the list.
-- Returns the id of the NEAREST one within reach, and its distance; nil if none is
-- close. Nearest-wins matters: if two tanks are ever built within reach of each
-- other, the menu must still name exactly one reserve, and it must be the one the
-- survivor is standing at.
--------------------------------------------------------------------------
function Refuel.nearestStation(px, py, centres, reach)
    local bestId, bestD = nil, tonumber(reach) or 0
    for _, c in ipairs(centres or {}) do
        local d = Refuel.standDistance(px, py, c)
        if d <= bestD then bestId, bestD = c.id, d end
    end
    if not bestId then return nil end
    return bestId, bestD
end

RR = RR or {}
RR.Refuel = Refuel

return Refuel
