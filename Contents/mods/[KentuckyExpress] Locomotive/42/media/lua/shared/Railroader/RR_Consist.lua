--***********************************************************************
-- Railroader / RR_Consist -- what a train IS, as data (PURE)
--
-- Engine-free. No IsoAnimal, no getCell, no sendServerCommand: this module owns
-- the SHAPE of a train and nothing about the world it stands in. The adapters
-- (server/RR_ServerTrain, client/RR_MPClient) turn that shape into animals.
--
-- THE ONE IDEA. A consist is still ONE DEGREE OF FREEDOM. Unit number i stands
-- on the same route at `distance - offset_i`; the locomotive's scalar distance
-- describes the whole train, however long it is. That is what lets the hot 20Hz
-- packet stay exactly one delta and one control byte for a hundred cars, and it
-- is the reason multiplayer could be built before rolling stock instead of after
-- it. Everything in this file exists to keep that true:
--
--   * composition (what the units ARE) changes only at coupling and uncoupling,
--     so it travels in the FULL snapshot and in a discrete event -- never in the
--     delta stream;
--   * `encode` returns NIL for a consist of length one, because a single-unit
--     train is completely described by the head fields the packet already
--     carries. That is not an optimisation, it is the M2 acceptance invariant
--     written as code: today's train is length one, and it must put exactly
--     today's bytes on the wire.
--
-- TODAY THE MOD BUILDS NOTHING LONGER THAN ONE. There is no rolling stock and no
-- coupling; both are Task 3.B (docs/ROLLING_STOCK_DESIGN.md) with their own
-- owner's decisions. This module is the container those decisions will be poured
-- into, and it is deliberately empty of them: `KINDS` declares the locomotive and
-- nothing else, and an unrecognised kind is ACCEPTED with neutral properties
-- rather than refused -- room for a car that does not exist yet, not a guess at
-- what it will be.
--
-- ROOM FOR THE TRUCKS. Since v1.1 a locomotive is drawn as three entities -- the
-- carbody plus two swivelling trucks, each its own IsoAnimal pinned per tick at
-- its own rail point (CLAUDE.md, Task 3.C). The server does not spawn them yet
-- (that is M5), so a unit does not carry truck IDs; it carries its KIND, and the
-- kind says how many trucks the thing has. That is the honest place for the fact:
-- truck animals are spawned locally by whoever draws them, so putting their IDs
-- on the wire would sync a number nobody on the other side can use.
--
-- Wire encoding of one unit (short names, matching the packet's house style):
--     i = animal id   o = offset along the route, metres   k = kind
-- Kind-derived properties (seats, trucks) are NOT sent: both sides read them out
-- of KINDS by name, so adding a property to a kind costs no bandwidth.
--***********************************************************************

local Consist = {}

--------------------------------------------------------------------------
-- The kinds of thing that can stand in a consist.
--
--   seats  : how many people this unit seats. The locomotive's count is NOT
--            written here -- the server owns MAX_PASSENGERS and passes it in --
--            so the two cannot drift; this is the fallback for a unit built
--            without one.
--   trucks : how many bogies the renderer should put under it (Task 3.C / M5).
--
-- An unknown kind falls back to DEFAULT_KIND: no seats, no trucks, still a real
-- unit that is posed, walled and persisted. A future car therefore works before
-- anyone teaches this table about it, and a client running an older build than
-- the server draws the car plainly instead of dropping it.
--------------------------------------------------------------------------
Consist.DEFAULT_KIND = { seats = 0, trucks = 0 }

Consist.KINDS = {
    loco = { seats = 1, trucks = 2 },
    -- THE 3.B-1 DUMMY CAR (owner, 2026-09-14): a box of CABOOSE LENGTH, because a shorter body
    -- barely overhangs a 45-degree kink and would test nothing about coupling there. Tiles.
    --   bodyLength   the carbody, end sill to end sill
    --   bodyWidth    across the carbody
    --   couplerOver  how far each coupler face stands past the body
    --   truckFrac    truck-centre spacing as a fraction of bodyLength (chord for bodyPose)
    --   animal       the IsoAnimal type that draws it (RR_CarBoxDefinitions)
    --   truckAnimal  the type of ONE truck, drawn on the rails under the body (never persisted)
    --   truckAxleHalf  half the axle spacing of that truck: its heading is the chord over it
    --   couplerAnimal  the type of ONE coupler, faded out on a node (never persisted)
    --   mass         TONNES, the unit as it stands (3.B-2 part 2, owner 2026-09-17): the dummy
    --                weighs what an EMPTY CABOOSE weighs, ~25 t, because it is a box of caboose
    --                length and nothing is in it yet. A lading (3.B-3) will add to this, not
    --                replace it. The locomotive's own mass is NOT here -- it is RR_Drive.C.MASS,
    --                the number the physics has always divided by, and trainMass takes it as an
    --                argument rather than copying it, so the two cannot drift.
    -- tools/make_car_box.py builds the meshes from these same numbers and the suite pins them.
    -- A kind WITHOUT bodyLength (the locomotive, and any kind a newer build invents) has no
    -- geometry here: its adapter answers from RR_Body, which is what the fallback arguments
    -- of the functions below are for.
    car_box = { seats = 0, trucks = 2, bodyLength = 12.5, bodyWidth = 3.0, couplerOver = 0.45,
                truckFrac = 0.55, animal = "rr_car_box", mass = 25,
                truckAnimal = "rr_car_truck", truckAxleHalf = 0.9, couplerAnimal = "rr_car_coupler",
                -- the roof above the rails, tiles: RR_CarBox.fbx Z max 4.095 m at 1.05 tiles/m
                -- (RR_Cutaway: how far toward the camera the car can hide a player)
                cutHeight = 4.30 },
}

-- KINDS[*].mass is in tonnes (a number a person can read against a prototype's weight
-- table); RR_Drive works in kg. One constant, one conversion.
Consist.MASS_KG_PER_T = 1000

--------------------------------------------------------------------------
-- unitMassKg(unit, headMassKg) -> kg. The head is the locomotive and her mass is the
-- adapter's to hand in (RR_Drive.C.MASS); a car's is its kind's `mass` in tonnes. A kind
-- that declares NO mass weighs nothing here -- the 3.B-1 behaviour bit for bit for a unit a
-- newer build invented and this table has not been taught -- and report() says so.
--------------------------------------------------------------------------
function Consist.unitMassKg(unit, headMassKg)
    if not unit then return 0 end
    if unit.kind == "loco" then return tonumber(headMassKg) or 0 end
    local k = Consist.KINDS[unit.kind or ""]
    local t = k and tonumber(k.mass)
    if not t then return 0 end
    return t * Consist.MASS_KG_PER_T
end

--------------------------------------------------------------------------
-- trainMass(units, headMassKg) -> kg, the whole consist: what RR_Drive.step divides by
-- (Task 3.B-2 part 2, step 1). A nil or single-unit consist is exactly headMassKg, so a
-- bare locomotive hands the physics the number it always used.
--
-- The unit handed `headMassKg` is the REFERENCE unit (Consist.refIndex): the locomotive
-- wherever she stands in the list -- since sub-step 3g a train may carry cars in front of her
-- -- or, in a standing cut with no locomotive, its first car.
--------------------------------------------------------------------------
function Consist.trainMass(units, headMassKg)
    local head = tonumber(headMassKg) or 0
    if not (units and #units >= 1) then return head end
    local ref = Consist.refIndex(units)
    local m = 0
    for i, u in ipairs(units) do
        if i == ref then m = m + head else m = m + Consist.unitMassKg(u, head) end
    end
    return m
end

-- Tiles between two coupler faces in a coupled train. Zero: knuckles touching.
Consist.COUPLER_GAP = 0.0

function Consist.kind(name)
    return Consist.KINDS[name or ""] or Consist.DEFAULT_KIND
end

--------------------------------------------------------------------------
-- KIND_ALIASES / resolveKind(name) -> the kind id a person's word names: `/rrcar add 1 caboose`
-- on a server (RR_ServerTrain.CAR_ALIASES is this table) and `RR.Cars.attach("caboose")` in
-- singleplayer read ONE list (Task 3.F, 2026-10-08). Lower-cased; a word that is no alias is
-- handed back as it is (a kind id names itself); nil stays nil (the caller's default kind).
--------------------------------------------------------------------------
Consist.KIND_ALIASES = { box = "car_box", bx40 = "car_bx40", boxcar = "car_bx40",
                         caboose = "car_cb", cb = "car_cb" }
function Consist.resolveKind(name)
    if name == nil or name == "" then return nil end
    local s = tostring(name):lower()
    return Consist.KIND_ALIASES[s] or s
end


--------------------------------------------------------------------------
-- isPartType(ty) -> true when an animal type is a LOCAL PART of some car kind: a truck, a
-- coupler or a sliding door (step 5-0, 2026-09-27, ROLLING_STOCK_DESIGN part XII, audit W1/W2).
-- Every client builds those for itself (RR_Cars.draw) and no wire ever names one, so the MP
-- client must never take one for a wire id (its animal id is the engine's Rand.Next(10000)
-- and can collide with a locomotive's) and may sweep one nothing holds. The list is READ OFF
-- KINDS, never kept by hand: the 40-ft boxcar's parts were missing from the hand-kept list,
-- and the next car's would have been too.
--------------------------------------------------------------------------
function Consist.isPartType(ty)
    if type(ty) ~= "string" then return false end
    for _, k in pairs(Consist.KINDS) do
        if k.truckAnimal == ty or k.couplerAnimal == ty or k.numberAnimal == ty then return true end
        for _, d in ipairs(k.carDoors or {}) do         -- sliding and hinged (Task 3.F) alike
            if d.animal == ty then return true end
        end

        for _, w in ipairs(k.farWalls or {}) do
            if w.animal == ty then return true end
        end
        for _, m in ipairs((k.moniker and k.moniker.animals) or {}) do
            if m == ty then return true end
        end
    end
    return false
end

--------------------------------------------------------------------------
-- A CAR'S ANIMAL ID IS OURS (2026-09-25). The engine gives every animal `Rand.Next(10000)`
-- (IsoAnimal.java:1523) and checks nothing -- and a car is found by that number everywhere: its
-- train or cut names it in rrConsist, the cut registry is keyed by it, rrCarOf points at it. With
-- fifty replaced vanilla boxcars (each with trucks, couplers and doors, all animals) two of them
-- sharing a number stopped being rare: in game one car was bound to another's body after a reload
-- (turned the wrong way for good) and one id stood in a train AND in a cut. So a car body is
-- given the next number of a counter kept in the save, from ID_BASE up -- past anything the
-- engine hands out, so it can collide with nothing, ours or anybody's.
--   nextAnimalId(store) -> the next id; `store` is the world's ModData table
--------------------------------------------------------------------------
Consist.ID_BASE, Consist.ID_KEY = 100000, "rrNextAnimalId"
function Consist.nextAnimalId(store)
    local n = tonumber(store and store[Consist.ID_KEY]) or Consist.ID_BASE
    if n < Consist.ID_BASE then n = Consist.ID_BASE end
    if store then store[Consist.ID_KEY] = n + 1 end
    return n
end

--------------------------------------------------------------------------
-- LIVERIES (ROLLING_STOCK_DESIGN Part XI, V-2b, owner 2026-09-24). A car's paint is the BREED
-- of its animal: every breed in the animal definition names one texture, addAnimal is handed
-- the breed, the engine writes its NAME into the save (IsoAnimal.save / load:1416 reads it back
-- by name) and ships it to every client in AnimalPacket.breed -- so a livery needs no field of
-- ours on disk or on the wire. A kind that has liveries declares them:
--     skins = { red = true, blue = true, ... }   skin = "red"   (the default)
-- skin(kindName, want) -> the livery to paint: `want` if the kind has it, else the kind's
-- default, else nil (a kind with one breed and no `skins` -- the dummy car_box, the locomotive
-- -- keeps whatever breed it has, exactly as before).
--------------------------------------------------------------------------
function Consist.skin(kindName, want)
    local k = Consist.KINDS[kindName or ""]
    if not (k and type(k.skins) == "table") then return nil end
    if want ~= nil and k.skins[want] then return want end
    if k.skin ~= nil and k.skins[k.skin] then return k.skin end
    return nil
end

--------------------------------------------------------------------------
-- numberOf(kindName, id) -> the car number its plate wears ("4108"), or nil for a kind with no
-- plate. NUMBER PLATES (owner, 2026-10-03): a livery is one texture shared by every car wearing
-- it, so the number is a part of its own (kind.numberAnimal, a two-quad plate on the car's origin)
-- whose BREED is the number -- breed "n<number>", texture Body/RR_BX40_N<number>.png -- out of
-- the kind's pool (kind.numbers, generated by tools/make_car_numbers.py). The car's id picks it:
-- our ids are a counter in the save (nextAnimalId), so the first #pool cars of a world all
-- differ, and every process paints one car one number with nothing on the wire.
-- plateBreed(def, kindName, id) -> the AnimalBreed for that number; a name the definition does
-- not know (a stale build) takes the first number, never the engine's random pick.
--------------------------------------------------------------------------
function Consist.numberOf(kindName, id)
    local k = Consist.KINDS[kindName or ""]
    local pool = k and k.numbers
    if not (k and k.numberAnimal and type(pool) == "table" and #pool > 0) then return nil end
    local n = math.floor(math.abs(tonumber(id) or 0))
    return pool[(n % #pool) + 1]
end

-- markingOf(kindName, id) -> what the player reads on the car's side, "KL 4108", or nil for a
-- kind with no plate. The marks are the kind's (numberMarks), so another car can carry its own.
function Consist.markingOf(kindName, id, u)
    -- a car with its OWN number (u.number, rrCarNum: the cabooses' K&L 3 / 5 / 7 / 9, phase 10c)
    -- reads that; any other reads the plate pool's
    local num = (u and tonumber(u.number) and tonumber(u.number) > 0) and math.floor(u.number)
                or Consist.numberOf(kindName, id)
    if not num then return nil end
    local k = Consist.KINDS[kindName or ""]
    local marks = k and k.numberMarks
    return (marks and marks ~= "") and (marks .. " " .. num) or num
end

--------------------------------------------------------------------------
-- monikerOf(kindName, id) -> the animal type of the chalk mark this car carries (one per
-- PLACEMENT, kind.moniker.animals), or nil for a car without one. HOLLOW BILL (owner,
-- 2026-10-06): a part like the number plate, on SOME cars -- kind.moniker.share of them, the
-- lore's number. Picked from the car's id like the number, so every process draws the same car
-- the same way with nothing on the wire, but through a multiplicative hash: ids are a counter
-- (nextAnimalId), so `id mod N` would mark every tenth car in a row -- and in step with the
-- number pool. The hash of consecutive ids walks the unit interval evenly (a Weyl sequence), so
-- a run of cars carries close to `share` and the marks are spread, not periodic. Exact in
-- Kahlua's doubles for any id below 2^53 / 2654435761 (~3.4 million).
-- Consist.MONIKER_SHARE: nil = the kind's share; a number overrides it (0 = none, 1 = every car);
-- read when a car's parts are built.
--------------------------------------------------------------------------
Consist.MONIKER_SHARE = nil
function Consist.idHash(id)
    local n = math.floor(math.abs(tonumber(id) or 0))
    return (n * 2654435761) % 4294967296
end

function Consist.monikerOf(kindName, id)
    local k = Consist.KINDS[kindName or ""]
    local m = k and k.moniker
    local list = m and m.animals
    if not (type(list) == "table" and #list > 0) then return nil end
    local share = tonumber(Consist.MONIKER_SHARE) or tonumber(m.share) or 0
    local h = Consist.idHash(id)
    if (h % 10000) >= share * 10000 then return nil end
    return list[(math.floor(h / 10000) % #list) + 1]
end

function Consist.plateBreed(def, kindName, id)
    if not def then return nil end
    local num = Consist.numberOf(kindName, id)
    local b = num and def:getBreedByName("n" .. num) or nil
    if b == nil then
        local k = Consist.KINDS[kindName or ""]
        local first = k and k.numbers and k.numbers[1]
        b = first and def:getBreedByName("n" .. first) or nil
    end
    return b
end

--------------------------------------------------------------------------
-- breedFor(def, kindName, want) -> the AnimalBreed to hand addAnimal, and its name.
-- `def` is the AnimalDefinitions of the kind's animal. The ONE definition both sides call
-- (RR_Cars in singleplayer, RR_ServerTrain on a server): a livery kind is never given
-- getRandomBreed(), because with several breeds that is a random coat of paint. A name the
-- definition does not know (a stale build, a typo) falls back to the default livery, and only a
-- kind with no liveries at all takes the engine's random pick -- its only breed.
--------------------------------------------------------------------------
function Consist.breedFor(def, kindName, want)
    if not def then return nil, nil end
    local name = Consist.skin(kindName, want)
    if name ~= nil then
        local b = def:getBreedByName(name)
        if b == nil then
            local k = Consist.KINDS[kindName or ""]
            name = k and k.skin
            b = name and def:getBreedByName(name) or nil
        end
        if b ~= nil then return b, name end
    end
    return def:getRandomBreed(), nil
end

--------------------------------------------------------------------------
-- newUnit(kind, animalId, offset, opts) -> unit
--
-- `offset` is metres BEHIND the head measured along the route, so the unit rides
-- at `trainDistance - offset`. The head's offset is 0 by definition; nothing here
-- enforces that on a single unit (check() does, over a whole consist), because a
-- caller assembling a list bottom-up would trip over it.
--
-- opts.seats / opts.trucks override the kind's values. The adapter attaches its
-- own engine handles (unit.animal, unit.pose, unit.trucks) to the same table --
-- this module never reads them, and never will.
--------------------------------------------------------------------------
function Consist.newUnit(kind, animalId, offset, opts)
    opts = opts or {}
    local k = Consist.kind(kind)
    return {
        kind   = kind or "loco",
        id     = animalId,
        offset = tonumber(offset) or 0,
        seats  = tonumber(opts.seats)  or k.seats  or 0,
        trucks = tonumber(opts.trucks) or k.trucks or 0,
    }
end

--------------------------------------------------------------------------
-- single(animalId, opts) -> the consist every train in this build has: one
-- locomotive, at offset 0.
--------------------------------------------------------------------------
function Consist.single(animalId, opts)
    return { Consist.newUnit("loco", animalId, 0, opts) }
end

function Consist.length(units)
    return units and #units or 0
end

--------------------------------------------------------------------------
-- THE LIST IS IN ROUTE ORDER, AND THE HEAD IS WHEREVER SHE STANDS IN IT (Task 3.B-2 part 2,
-- sub-step 3g, 2026-09-18; the owner's choice of representation, taken before the code).
-- Until 3g the locomotive was always units[1] and every other unit hung behind her at a
-- positive offset. Coupling at her NOSE puts cars in front of her, and the owner chose to keep
-- the list in the order the units stand on the rails -- front to back, offsets strictly
-- increasing -- with the head wherever she is and at offset 0, so a car ahead of her has a
-- NEGATIVE offset (it rides at `distance - offset`, i.e. ahead). Neighbours in the list are
-- still neighbours on the rails, which is what keeps a joint, a wall, a cascade and the
-- leading unit of a move (units[1] forward, units[n] in reverse) simple.
-- A train with nothing in front of her is EXACTLY what it was: head at index 1, the same
-- bytes in the save and on the wire.
--
-- headIndex(units) -> the index of the locomotive (kind "loco"), or nil (a standing cut).
-- refIndex(units)  -> the unit at offset 0: her, or a cut's first car.
--------------------------------------------------------------------------
function Consist.headIndex(units)
    if not units then return nil end
    for i = 1, #units do
        if units[i].kind == "loco" then return i end
    end
    return nil
end

function Consist.refIndex(units)
    return Consist.headIndex(units) or 1
end

function Consist.head(units)
    return units and units[Consist.refIndex(units)] or nil
end

--------------------------------------------------------------------------
-- unitDistance(distance, unit): where this unit is, on the train's own scalar.
-- The single line the whole design rests on.
--------------------------------------------------------------------------
function Consist.unitDistance(distance, unit)
    return (tonumber(distance) or 0) - ((unit and tonumber(unit.offset)) or 0)
end

--------------------------------------------------------------------------
-- Seats are numbered consecutively across the consist in order: the head's seat
-- 0 is the driver, its remaining seats are passengers, and a car added behind it
-- continues the numbering. seatUnit(units, seat) -> unit, seatWithinThatUnit.
--
-- Today every seat is on the head, so this returns (head, seat) for every seat a
-- player can occupy -- which is exactly the behaviour it replaces. It is written
-- as a walk anyway because the alternative is a second copy of "which unit is
-- this seat on" appearing the day a car gets seats, and this project has paid
-- for that mistake more than once (Body.seatWorld's header names three).
--------------------------------------------------------------------------
function Consist.seatUnit(units, seat)
    seat = tonumber(seat)
    if not (units and seat and seat >= 0) then return nil end
    local base = 0
    for _, u in ipairs(units) do
        local n = tonumber(u.seats) or 0
        if seat < base + n then return u, seat - base end
        base = base + n
    end
    return nil
end

function Consist.seatCount(units)
    local n = 0
    for _, u in ipairs(units or {}) do n = n + (tonumber(u.seats) or 0) end
    return n
end

--------------------------------------------------------------------------
-- seatMap(driverId, passengers) -> { [onlineId] = seat }, driver at seat 0.
--
-- The one statement of "who is sitting where", written once because it now has
-- TWO consumers that must agree to the tile: the server pins every seated body
-- each sim tick (RR_ServerTrain.pinSeats) and, since 2026-08-19, every CLIENT
-- pins the seated bodies it did not send -- the remote-rider pin that ended
-- beta defect (O), where a passenger was replicated as a pedestrian and walked
-- after the train until the engine teleported him back aboard.
--
-- `passengers` is id -> seat as it travels on the wire; a nil/empty table is a
-- train with a driver and nobody else. A passenger listed at seat 0 is IGNORED
-- rather than allowed to displace the driver: seat 0 is the driver's by
-- definition on both sides, and a wire that says otherwise is corrupt, not an
-- instruction. Keys are left exactly as they arrive (the server holds numeric
-- online ids; a command payload can hand back strings) -- callers resolve the
-- player by id and a lookup that misses is simply not pinned.
--
-- `out` is an optional scratch table to fill instead of allocating one: the client
-- calls this every tick, for every train in sight, and a table per record per tick is
-- the per-frame-closure rule wearing a different coat. It is CLEARED first, so a
-- caller can hand the same table back for ever.
--------------------------------------------------------------------------
function Consist.seatMap(driverId, passengers, out)
    local map = out or {}
    if out then for k in pairs(out) do out[k] = nil end end
    if driverId ~= nil then map[driverId] = 0 end
    for id, seat in pairs(passengers or {}) do
        local n = tonumber(seat)
        if n and n > 0 and map[id] == nil then map[id] = n end
    end
    return map
end

--------------------------------------------------------------------------
-- spacing(halfA, halfB, gap) -> the offset to add behind a unit whose half
-- length is halfA for one whose half length is halfB, with `gap` metres of
-- coupler between the bodies.
--
-- Pure arithmetic, and deliberately NOT a coupling mechanic: M2 ships no way to
-- put anything behind anything. It is here so that when 3.B does, the geometry
-- rule is one tested expression rather than a number typed into a call site.
--------------------------------------------------------------------------
function Consist.spacing(halfA, halfB, gap)
    return (tonumber(halfA) or 0) + (tonumber(gap) or 0) + (tonumber(halfB) or 0)
end

--------------------------------------------------------------------------
-- PER-KIND GEOMETRY (Task 3.B-1). Each returns tiles, or `fallback` for a kind that
-- declares no bodyLength -- i.e. the locomotive, whose numbers belong to RR_Body and are
-- passed in by the adapter rather than copied here. Numbers only, no tables: the adapters
-- call these per unit per tick, and a table per call is the per-frame-closure rule in a
-- different coat.
--------------------------------------------------------------------------
local function geo(unit)
    local k = Consist.KINDS[(unit and unit.kind) or ""]
    if k and k.bodyLength then return k end
    return nil
end

-- Half the truck-centre spacing: the chord half-length RR_Spline.bodyPose rides on.
function Consist.halfWheelbase(unit, fallback)
    local k = geo(unit)
    if k then return k.bodyLength * (k.truckFrac or 0.55) * 0.5 end
    return fallback
end

-- Centre to coupler face.
function Consist.halfCoupler(unit, fallback)
    local k = geo(unit)
    if k then return k.bodyLength * 0.5 + (k.couplerOver or 0) end
    return fallback
end

-- Centre to end sill, and centre to side: the drawn carbody.
function Consist.halfBody(unit, fallback)
    local k = geo(unit)
    if k then return k.bodyLength * 0.5 end
    return fallback
end

function Consist.halfWidth(unit, fallback)
    local k = geo(unit)
    if k then return (k.bodyWidth or 3.0) * 0.5 end
    return fallback
end

--------------------------------------------------------------------------
-- append(units, kind, animalId, headHalfCoupler, gap) -> the new unit, already appended
--
-- THE COUPLING RULE, ONCE. The new unit rides behind the last one with their coupler faces
-- `gap` apart ALONG THE ROUTE: offset = last.offset + last's coupler half + gap + its own.
--
-- ALONG THE ROUTE, NOT IN THE WORLD, AND THAT WAS MEASURED BEFORE IT WAS DECIDED
-- (2026-09-14, the whole authored net, loco + a 12.5-tile car, every 0.1 tile). At a
-- 45-degree kink the two rigid bodies chord the rails in opposite directions, so the gap
-- between the coupler faces opens -- up to ~3 tiles at an ordinary kink and 5.4 where two
-- kinks sit close -- and almost all of it is SIDEWAYS (lateral max 5.0 of that 5.4). A
-- solver that slid the car along the route to keep the faces together could only remove the
-- ALONG part: it moved the car up to 2.8 tiles, left the sideways gap exactly where it was,
-- and pushed the two HULLS INTO EACH OTHER on muldraugh_branch (+0.40 tile) -- while the
-- fixed offset keeps every hull pair at least 0.29 tiles apart everywhere on the net. The
-- suite re-walks the net and holds both numbers. The residual swing is what a rigid body on
-- a kinked polyline does; the cure, if it is ever wanted, is a fillet in the rails, not a
-- cleverer offset.
--
-- `headHalfCoupler` is the locomotive's centre-to-coupler, from RR_Body; it is used for any
-- unit whose kind declares no geometry of its own.
--------------------------------------------------------------------------
function Consist.append(units, kind, animalId, headHalfCoupler, gap, opts)
    if not (units and #units >= 1) then return nil end
    local last = units[#units]
    local u = Consist.newUnit(kind, animalId, 0, opts)
    local lastHalf = Consist.halfCoupler(last, headHalfCoupler) or 0
    local ownHalf  = Consist.halfCoupler(u, headHalfCoupler) or 0
    u.offset = (tonumber(last.offset) or 0)
             + Consist.spacing(lastHalf, ownHalf, gap or Consist.COUPLER_GAP)
    units[#units + 1] = u
    return u
end

--------------------------------------------------------------------------
-- tailOffset(units) -> the offset of the LAST unit's centre behind the head.
--
-- What an open route end is clamped against once a car trails the locomotive. A bare
-- locomotive stops with her CENTRE on the last node (RR_TrainEntity's buffer clamp, since
-- v1.0), so a train stops with its last unit's centre there -- the same rule, applied to the
-- end of the train that is actually at the buffer. 0 for a locomotive alone.
--------------------------------------------------------------------------
function Consist.tailOffset(units)
    local last = units and units[#units]
    return (last and tonumber(last.offset)) or 0
end

-- frontOffset(units) -> the offset of the FIRST unit's centre: 0 with nothing in front of her,
-- negative with cars ahead (sub-step 3g). What the route END is clamped against, the mirror of
-- tailOffset at the start.
function Consist.frontOffset(units)
    local first = units and units[1]
    return (first and tonumber(first.offset)) or 0
end

--------------------------------------------------------------------------
-- WHERE A UNIT IS DRAWN ON A 45-DEGREE NODE is shared RR_ConsistPose's, not this file's
-- (owner, in game 2026-09-14: "the coupling opens when the locomotive has passed the node and
-- the car has not"). The fixed offset above stays the NOMINAL position: it is what the wire
-- carries, what the save stores, what the route-end clamp reads.
--
-- The first answer lived here and is DELETED, not switched off (the WET_FAC rule): `towPose`
-- pinned the car's front coupler to the leader's with its rear truck on the rails, and the
-- whole-net measurement of 2026-09-15 put its price at the car's front truck 2.7 tiles off the
-- rails (3.4 on a double node) and the bodies folded to 66 degrees. The full table of every
-- option tried is docs/ROLLING_STOCK_DESIGN.md part VI, row 3.B-1.
--
-- COUPLE_PIN scales RR_ConsistPose's sideways correction: 0 = rigid on the rails, exactly the
-- first 3.B-1 car; 1 = the end sills closed sideways. Live, read every tick.
-- IT SHIPS AT 0 (owner, 2026-09-24, after the first real 3D car models): the sideways
-- correction moves the BODY over its TRUCKS on a node, and on a real model -- bolsters,
-- sideframes and a carbody that visibly sits on them -- the body sliding off its own bogies
-- reads as broken far worse than a coupling that opens (the couplers fade there anyway). At 0
-- the body is the chord between its own two trucks, exactly as the locomotive's is. It shipped
-- at 0.5 from 2026-09-15 (the owner's pick on the dummy box, which has no visible bogie/body
-- seam); the knob stays live for an A/B.
--------------------------------------------------------------------------
Consist.COUPLE_PIN = 0

--------------------------------------------------------------------------
-- check(units) -> ok, why
--
-- A consist is well formed when: it is not empty; its REFERENCE unit -- the locomotive
-- wherever she stands, or a cut's first car -- sits at offset 0; there is at most one
-- locomotive; every offset is strictly greater than the one in front of it (the list is in
-- ROUTE ORDER, front to back -- sub-step 3g -- and two units at the same point would be drawn
-- inside each other); and no animal id appears twice.
--------------------------------------------------------------------------
function Consist.check(units)
    if not (units and #units >= 1) then return false, "empty" end
    local nLoco = 0
    for _, u in ipairs(units) do if u.kind == "loco" then nLoco = nLoco + 1 end end
    if nLoco > 1 then return false, "more than one locomotive" end
    local ref = Consist.refIndex(units)
    if math.abs(tonumber(units[ref].offset) or 0) > 1e-9 then return false, "head is not at offset 0" end
    local seen, last = {}, nil
    for i, u in ipairs(units) do
        local o = tonumber(u.offset)
        if not o then return false, "unit " .. i .. " has no offset" end
        if last and o <= last then return false, "unit " .. i .. " is not behind unit " .. (i - 1) end
        last = o
        if u.id ~= nil then
            if seen[u.id] then return false, "unit " .. i .. " repeats id " .. tostring(u.id) end
            seen[u.id] = true
        end
    end
    return true
end

--------------------------------------------------------------------------
-- key(units) -> a stable string that changes exactly when the composition does.
-- Used to decide whether the discrete event needs sending; it must NOT depend on
-- anything that moves (position, speed, engine state), or coupling would be
-- broadcast sixty times a second.
--------------------------------------------------------------------------
function Consist.key(units)
    local parts = {}
    for _, u in ipairs(units or {}) do
        parts[#parts + 1] = string.format("%s:%.4f:%s%s",
            tostring(u.id), tonumber(u.offset) or 0, tostring(u.kind), u.f and ":f" or "")
    end
    return table.concat(parts, "|")
end

--------------------------------------------------------------------------
-- encode(units) -> wire list, or NIL for a consist of length one.
--
-- THE NIL IS THE POINT, and it is the M2 acceptance invariant in one line: a
-- single-unit train is already fully described by the head fields every packet
-- carries (id, x, y, z, dx, dy, distance), so saying so again would be the hot
-- path growing to describe something that has not changed since v1.0. Callers
-- must therefore treat "absent" as "one unit", never as "unknown" -- which is
-- only safe because composition is sent ONLY in self-describing places: the full
-- snapshot and the discrete event. It is never in a delta packet, where absence
-- does mean "unchanged".
--------------------------------------------------------------------------
function Consist.encode(units)
    if not (units and #units > 1) then return nil end
    local out = {}
    for i, u in ipairs(units) do
        out[i] = { i = u.id, o = tonumber(u.offset) or 0, k = u.kind }
        -- REVERSED (sub-step 3d): written ONLY when true, so a consist with no turned car --
        -- every save and every packet before 3d -- encodes to exactly the bytes it did
        if u.f == true then out[i].f = true end
    end
    return out
end

--------------------------------------------------------------------------
-- decode(list, headId, headOpts) -> units
--
-- The inverse. `list` nil or empty means the consist is the head alone, which is
-- what every packet in this build says. headOpts carries the seat count the
-- adapter owns (see newUnit).
--
-- The head's identity comes from the packet, not from the list, so a truncated
-- or malformed composition can never rename the train: if the list disagrees
-- about unit 1, the packet wins and the rest is taken as given.
--
-- "Unit 1" in that sentence is the REFERENCE unit since sub-step 3g: the entry of kind
-- "loco" wherever it stands (cars may be in front of her), else the first entry (a cut, whose
-- id is its first car's). A list written before 3g has her first, so it decodes as it did.
-- The `f` (reversed) flag of sub-step 3d is read back when present and absent otherwise.
--------------------------------------------------------------------------
function Consist.decode(list, headId, headOpts)
    if not (list and #list > 0) then return Consist.single(headId, headOpts) end
    local ref = 1
    for i, u in ipairs(list) do
        if u.k == "loco" then ref = i; break end
    end
    local units = {}
    for i, u in ipairs(list) do
        local opts = (i == ref) and headOpts or nil
        units[i] = Consist.newUnit(u.k, (i == ref and headId ~= nil) and headId or u.i, u.o, opts)
        if u.f == true then units[i].f = true end
    end
    return units
end

--------------------------------------------------------------------------
-- A UNIT'S OWN STATE IN THE SAVE (step 4, sub-step 4a-0, 2026-09-21) -- RR_Rerail.writeJob /
-- readJob's shape, and for its reason: ONE SAVE FORMAT IN BOTH MODES (owner decision 3 of
-- ROLLING_STOCK_DESIGN part X) must not rest on two files happening to write the same strings.
-- The composition of a train is `rrConsist` on the head (encode / decode above). What a CAR
-- has of its own -- its condition, and whether it lies off the rails and where -- lives on the
-- car's OWN animal, under these keys. They moved here from client/RR_Cars unchanged: THE FORMAT
-- IS NOT ONE BYTE DIFFERENT, down to what is left standing.
--
--   rrCarCond      number   the car's condition, 0..1 (1 when it was never struck)
--   rrCarDerailed  boolean  it lies off the rails -- ALWAYS written, true or false
--   rrCarWX / WY / WZ / WDX / WDY   the frozen wreck pose -- written ONLY while it is derailed,
--                  and deliberately NOT cleared when it goes back on: readUnit never looks at
--                  them unless rrCarDerailed says so, and a save written by any earlier build
--                  carries them the same way.
--
-- `md` is the animal's modData table; fetching it, and the pcall around the fetch, are the
-- adapter's. Written ON CHANGE only (a strike, a derail, a lift) -- never per tick.
--------------------------------------------------------------------------
Consist.MD_COND     = "rrCarCond"
Consist.MD_NUMBER   = "rrCarNum"    -- SAVE FORMAT (10c): a car's own number, e.g. a caboose's K&L 3
-- WHOSE CAR THIS IS (step 4a, 2026-09-21): the two TAGS on a car's animal, which singleplayer
-- has written since 3.B-1 (`rrCar` = one of ours, `rrCarOf` = the head's animal id -- a cut's id
-- since 3a). Named here, beside the rest of the format, because the SERVER writes them too from
-- 4a (`/rrcar add`), and one save format in both modes must not rest on two files happening to
-- type the same strings. writeUnit does NOT write them: they are set once, at the car's birth
-- and at every hand-over, by the adapter that knows the owner.
Consist.MD_CAR      = "rrCar"
Consist.MD_OF       = "rrCarOf"
Consist.MD_DERAILED = "rrCarDerailed"
Consist.MD_WX, Consist.MD_WY, Consist.MD_WZ = "rrCarWX", "rrCarWY", "rrCarWZ"
Consist.MD_WDX, Consist.MD_WDY = "rrCarWDX", "rrCarWDY"

function Consist.writeUnit(md, u)
    if type(md) ~= "table" or not u then return false end
    md[Consist.MD_COND] = tonumber(u.condition) or 1
    if tonumber(u.number) then md[Consist.MD_NUMBER] = math.floor(u.number) end   -- 10c: written only when set
    -- 5a (2026-09-27): the doors' targets, singleplayer's own rrDoorL / rrDoorR (RR_CarDoor) -- read
    -- at call time, this file requires nothing; a kind with no doors writes nothing
    if RR.CarDoor and RR.CarDoor.writeMd then RR.CarDoor.writeMd(md, u) end
    local w = u.wreck
    md[Consist.MD_DERAILED] = (w ~= nil) and true or false
    if w then
        md[Consist.MD_WX], md[Consist.MD_WY], md[Consist.MD_WZ] = w.x, w.y, w.z or 0
        md[Consist.MD_WDX], md[Consist.MD_WDY] = w.dirX, w.dirY
    end
    return true
end

-- readUnit(md, u, at): the inverse, onto the unit. `at` -> x, y is asked ONLY for a derailed
-- car whose saved pose lacks a coordinate (where its animal stands is the best that is known --
-- an engine read, so it is the adapter's); absent, such a coordinate reads 0.
function Consist.readUnit(md, u, at)
    if type(md) ~= "table" or not u then return false end
    u.condition = tonumber(md[Consist.MD_COND]) or 1
    u.number = tonumber(md[Consist.MD_NUMBER])                                    -- 10c (nil = none)
    if RR.CarDoor and RR.CarDoor.readMd then RR.CarDoor.readMd(md, u) end      -- 5a: no slide on a load
    if md[Consist.MD_DERAILED] then
        local x, y = tonumber(md[Consist.MD_WX]), tonumber(md[Consist.MD_WY])
        if (x == nil or y == nil) and at then
            local ax, ay = at()
            x, y = x or ax, y or ay
        end
        u.wreck = { x = x or 0, y = y or 0,
                    z = tonumber(md[Consist.MD_WZ]) or 0,
                    dirX = tonumber(md[Consist.MD_WDX]) or 1, dirY = tonumber(md[Consist.MD_WDY]) or 0 }
        u.derailed = true
    else
        u.wreck, u.derailed = nil, nil
    end
    return true
end

--------------------------------------------------------------------------
-- A UNIT'S STATE ON THE WIRE (step 4c, 2026-09-22; audit E8, ROLLING_STOCK_DESIGN 10.5 "Провод").
-- Two optional fields per CAR in the wire list `u`, each ABSENT at its default -- the protocol's
-- own grammar (the `epr` / `fc` rule), so a train nobody has hit costs nothing and a bare
-- locomotive, whose `u` is nil, is byte for byte what it was:
--   c = the car's condition     -- absent at 1.0
--   w = {x, y, z, dx, dy}       -- its frozen wreck pose; absent while it is on the rails
-- They are STATE, not composition: Consist.key never reads them (a strike must not look like a
-- coupling), and the SAVE's rrConsist is encode() and never carries them -- a car's own state
-- lives on its own animal (writeUnit above). Her own condition travels as `ec` / `fc`, so her
-- entry never carries a `c`.
--
--
-- A THIRD FIELD SINCE STEP 4f (2026-09-24): the car's RE-RAILING JOB, which lives on the car's own
-- animal as rrJobStage / rrJobPass / rrJobFails (RR_Rerail.writeJob -- the save singleplayer
-- writes) and on the unit as `u.job`:
--   j = {s, p, f}               -- stage, pass, fails; ABSENT until the job is started (nothing
--                                  banked and no failure), exactly as `js`/`jp`/`jf` are for her
-- "started" is RR_Rerail.started's rule, written out here because this file requires nothing.
--
-- A FOURTH SINCE STEP 5a (2026-09-27): the car's SLIDING DOORS -- where each is going
-- (RR_CarDoor.bits: bit 1 the side -1 door open, bit 2 the side +1 one):
--   dh = {hl,ml,gl,hr,mr,gr}    -- phase 8 (Task 3.F, 2026-10-15): each door's health / build /
--                                  gone, ABSENT while every door is whole, factory-built and there
--                                  (RR_CarDoor.healthWire)
--   d = <number>                -- ABSENT while both are shut. Only the target crosses: every
--                                  process slides its own door toward it (RR_CarDoor.step)
-- A client that learns a car for the first time takes its doors where they are, with no slide.
--
-- wireState(u) -> c, w, j   (nil, nil, nil for a sound car on the rails nobody is working on)
-- encodeWire(units) -> encode(units) with each car's c / w / j, or nil for a consist of one
-- readWire(u, r)            one wire entry's state onto a unit (absent c = 1, absent w = on the
--                           rails, absent j = no job)
-- applyWire(units, list)    every car's state out of a wire list, matched by index AND id
--------------------------------------------------------------------------
-- run 4 #15: `k` = the crew on this car ("oid:stage[c],...", RR_Rerail.crewEncode), absent while
-- nobody is on it -- and never without a started job, so a car nobody works on carries nothing new
function Consist.jobWire(job, crew)
    if type(job) ~= "table" then return nil end
    local s, p, f = tonumber(job.stage) or 1, tonumber(job.pass) or 0, tonumber(job.fails) or 0
    if s <= 1 and p <= 0 and f <= 0 then return nil end
    local out = { s = s, p = p, f = f }
    if type(crew) == "string" and crew ~= "" then out.k = crew end
    return out
end

function Consist.wireState(u)
    local c = tonumber(u and u.condition)
    if c and c >= 1 then c = nil end
    local w = u and u.wreck
    if w then
        w = { x = w.x, y = w.y, z = w.z or 0, dx = w.dirX, dy = w.dirY }
    end
    local d, dh = nil, nil
    if u and RR.CarDoor and RR.CarDoor.bits then d = RR.CarDoor.bits(u) end
    if u and RR.CarDoor and RR.CarDoor.healthWire then dh = RR.CarDoor.healthWire(u) end
    -- Task 3.F phase 9c: a caboose's electricity (RR_CaboosePower.wire), set on the unit by the server
    local cb = (u and type(u.cb) == "table") and u.cb or nil
    -- Task 3.F phase 10d: a car's own number (a caboose's K&L 3, rrCarNum) -- absent for a car without one
    local n = u and tonumber(u.number) and math.floor(u.number) or nil
    return c, w, Consist.jobWire(u and u.job, u and u.rerailCrew), d, dh, cb, n
end

-- `always` (step 4d): a STANDING CUT's `cut` packet carries its list whatever its length -- a cut of
-- ONE car is still a car the client has to be told the kind, id and state of, and there is no head
-- field for it to hide in (decision 5: "у отцепа `u` присутствует всегда"). A train never passes it,
-- so her full packet and `consist` event are byte for byte what they were.
function Consist.encodeWire(units, always)
    local out = Consist.encode(units)
    if not out and always and units and #units == 1 then
        local u = units[1]
        out = { { i = u.id, o = tonumber(u.offset) or 0, k = u.kind } }
        if u.f == true then out[1].f = true end
    end
    if not out then return nil end
    local hi = Consist.headIndex(units)
    for i, u in ipairs(units) do
        if i ~= hi then
            local c, w, j, d, dh, cb, n = Consist.wireState(u)
            out[i].c, out[i].w, out[i].j, out[i].d, out[i].dh, out[i].cb, out[i].n = c, w, j, d, dh, cb, n
        end
    end
    return out
end

function Consist.readWire(u, r)
    if not (u and r) then return false end
    u.condition = tonumber(r.c) or 1
    local w = r.w
    if type(w) == "table" then
        u.wreck = { x = tonumber(w.x) or 0, y = tonumber(w.y) or 0, z = tonumber(w.z) or 0,
                    dirX = tonumber(w.dx) or 1, dirY = tonumber(w.dy) or 0 }
        u.derailed = true
    else
        u.wreck, u.derailed = nil, nil
    end
    local j = r.j
    if type(j) == "table" then
        u.job = { stage = tonumber(j.s) or 1, pass = tonumber(j.p) or 0, fails = tonumber(j.f) or 0,
                  kind = "car" }
        u.rerailCrew = (type(j.k) == "string" and j.k ~= "") and j.k or nil     -- run 4 #15
    else
        u.job, u.rerailCrew = nil, nil
    end
    -- phase 8: the doors' health FIRST (a door hung again is shut at once, a gone one open for
    -- good), then where each is going -- absent dh = every door whole and present
    u.cb = type(r.cb) == "table" and r.cb or nil              -- 9c: absent = the electricity's defaults
    u.number = tonumber(r.n)                                  -- 10d: absent = no number of its own
    local first = u.doors == nil                              -- a car learnt now: no slide
    if RR.CarDoor and RR.CarDoor.applyHealthWire then RR.CarDoor.applyHealthWire(u, r.dh) end
    if RR.CarDoor and RR.CarDoor.applyBits then
        RR.CarDoor.applyBits(u, r.d, first)                   -- absent d = both shut
    end
    return true
end

function Consist.applyWire(units, list)
    if not (units and list) then return 0 end
    local hi = Consist.headIndex(units)
    local n = 0
    for i, u in ipairs(units) do
        local r = list[i]
        if i ~= hi and r and (r.i == nil or r.i == u.id) then
            Consist.readWire(u, r)
            n = n + 1
        end
    end
    return n
end

RR = RR or {}
RR.Consist = Consist
return Consist
