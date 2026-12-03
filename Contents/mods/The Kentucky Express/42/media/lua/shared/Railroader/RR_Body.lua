--***********************************************************************
-- Railroader / RR_Body  -- loco footprint & collider-segment geometry (PURE)
--
-- Engine-free geometry shared by the collider (RR_Collider) and the future
-- "crush zombies" sweep. Given only the loco's render size it yields:
--   * extents(size)         -> in-world length/width/height (tiles)
--   * segmentOffsets(size)  -> signed distances along the travel axis at which to
--                              place collision segments so their SEG_RADIUS circles
--                              overlap into a capsule covering the whole body.
--
-- WHY these numbers (verified, see docs/ENGINE_NOTES.md):
--   The model-script `scale` is ignored on the animal path; the ONLY scale that
--   applies is the animal render transform 1.5 * getAnimalSize()
--   (IsoAnimal.java:2642). So in-world extent = MESH_bbox * 1.5 * size. The MESH
--   bbox is the exported FBX vertex bbox of RR_LocoTest.fbx. LIVE size = 0.7
--   (loco.minSize = maxSize = 0.7 pin getAnimalSize there; the older "0.604" once
--   in these docs is STALE), so the footprint is 17.96 x 3.74 tiles. NOTE the mesh
--   bbox OVERHANGS the visible hull (~15 x 3, the old J-capture): ~1.5 empty tiles
--   per END and ~0.6 per SIDE, which the obstacle sweep trims back to the drawn
--   hull with NOSE_TRIM / WIDTH_TRIM. UPDATE MESH if the mesh changes.
--
--   "LIVE size = 0.7" IS ONLY TRUE BECAUSE SOMETHING NOW MAKES IT TRUE (2026-08-15).
--   minSize/maxSize in an animal definition are a BASE, not the size: AnimalData
--   .getMaxSize() multiplies them by a `maxSize` GENE rolled per animal, so every
--   number below was really being computed against 0.7 * [0.80..1.20] -- a different
--   footprint for every locomotive that ever spawned. The gene is now kept out of our
--   three definitions and stripped from animals already in a save
--   (client/Railroader/RR_AnimalSize.lua, which carries the whole story). If that ever
--   stops running, everything here silently goes back to describing a body that is not
--   the one on screen.
--
-- No engine calls here (Kahlua-safe, unit-testable). Callers read size/pose off
-- the animal and feed the results into the spline.
--***********************************************************************

RR = RR or {}

local Body = {}

-- Vertex bbox of the ASSEMBLED locomotive, in mesh units -- carbody PLUS both trucks.
-- Since Task 3.C the shipped meshes are two files (RR_LocoBody.fbx + RR_Truck.fbx placed
-- twice), and RR_LocoBody.fbx alone measures 17.10 x 3.56 x [0.136 .. 4.503]: no wheels, so
-- its box starts above the railhead. Do NOT re-measure this off that file. Everything here
-- describes where the LOCOMOTIVE is -- the footprint, the collider rectangle, the crush
-- sweep, the obstacle gauge -- and the locomotive still has wheels on the rail.
Body.MESH = { long = 17.10, wide = 3.56, tall = 4.503 }   -- long=Y(travel) wide=X tall=Z
Body.RENDER_MULT = 1.5                                    -- IsoAnimal.java:2642

-- TRUCKS (bogies). A locomotive is a RIGID body carried by two trucks, so its pose
-- is the CHORD between two points on the rail, not the tangent at its centre. This
-- is what makes corners look right: our routes follow map rails, which kink by a
-- hard 45 deg at a node, and a centre-tangent pose snaps the whole 15-tile body
-- through that angle in one tick (nose swings off the rails, then the tail does).
-- With a chord the yaw is spread over the wheelbase (the front truck is already
-- round the corner while the rear one isn't), and the body overhangs the curve
-- exactly like a real loco. Spacing = truck-centre to truck-centre as a fraction of
-- body length.
--
-- 0.5556 IS MEASURED OFF THE MESH, and it replaces a 0.61 that was reasoned off the
-- prototype (2026-08-07, Task 3.C). The prototype number was right and applied to the
-- wrong length: 31 ft centres on a ~50 ft FRAME is 0.61, but MESH.long is 17.10 -- the
-- length over the COUPLERS. The mesh puts the centre pins at +/-4.75 (stage2d_truck.py's
-- TRUCK_Y, and tools/split_trucks.py cuts the trucks out around exactly that), so the
-- honest fraction is 2*4.75/17.10 = 0.5556 and the old one placed the chord ends 0.49
-- TILES outside the pins they are supposed to be.
--
-- It never mattered while the trucks were painted onto the carbody -- the error only
-- lengthened the chord slightly, so corners swung over a marginally longer distance and
-- nothing on screen disagreed with anything else. It matters now: RR_Trucks puts a real
-- truck model at each chord end, and half a tile of error is a truck sliding out from
-- under its own frame. Consequence of the fix: the body's yaw now turns over 10.95 tiles
-- of travel instead of 10.95/0.5556*0.61 = 12.02, i.e. corners are slightly quicker.
Body.TRUCK_SPACING_FRAC = 0.5556

-- Half the axle spacing WITHIN one truck, mesh units. The truck rides the rail on two
-- axles at +/- this from its centre pin (stage2d_truck.AXLES = -6.08 and -3.42 about a
-- pin at -4.75), and RR_Truck uses the chord between those two points as the truck's own
-- heading -- for the same reason the body uses the chord between the trucks, one scale
-- down. Also what stops a truck snapping through a route kink in a single tick.
-- 1.4716 since 2026-10-25: the trucks are DrewGoodOne's EMD truck now (docs/Models/EMDBogey.rar,
-- built by tools/make_loco_truck.py, which measures this off the four wheel discs and refuses
-- to install while this constant disagrees). The old cut-out truck's axles were at +-1.33.
Body.TRUCK_AXLE_HALF = 1.4716

-- Per-segment collision radius (tiles) = half the loco width, so a single row of
-- circles forms a capsule as wide as the body. width = collisionSize * size, so
-- KEEP IN SYNC with rr_collider collisionSize in RR_ColliderDefinitions.lua
-- (that type is size 1.0, so collisionSize must equal SEG_RADIUS).
Body.SEG_RADIUS  = 1.6
Body.SEG_SPACING = 2.2               -- along-body centre spacing (< 2R => overlap)
Body.MAX_SEGMENTS = 16               -- safety cap (per row)

-- Lateral rows across the WIDTH. A single centred row of radius-1.6 circles already
-- spans the full 3.2-tile width IF centred, but in practice the anchor sits slightly
-- off-centre; two rows straddling the centreline guarantee both flanks are covered
-- (a zombie bit the driver through the far side with one row). Rows are placed at
-- +/- ROW_LAT_FACTOR * width from the centreline.
Body.ROWS = 2
Body.ROW_LAT_FACTOR = 0.25           -- rows at +/- quarter-width

-- LATERAL CENTRE BIAS (tiles, + = RIGHT of travel). THE ONE PLACE the body box is
-- re-centred across its width.
-- WHY: the animal ANCHOR (what every pose is built on) is not exactly the drawn hull's
-- centreline -- the mesh's own lateral centre sits a little off the bone, and the animal
-- renders with an isometric shift the RR_Calibrate table corrects per direction. The box
-- itself is symmetric (+/- wid/2 about the anchor), so any anchor-vs-hull offset shows up
-- as a габарит that is NARROWER on one side of the drawn loco than the other -- owner
-- in-game 2026-07-27: "по правому борту габарит немного меньше, чем по левому". Shifting
-- the CENTRE (rather than widening one flank) keeps the box the true body width and just
-- puts it back on the hull.
-- Applied by Body.toLocal (=> contains/crush), Body.rowLaterals (=> collider segments),
-- RR_Collider.ejectIntruders, RR_ObstacleSweep's lateral probes and the U overlay -- so
-- every consumer of "where the loco is, across the rails" agrees.
-- CALIBRATE in-game (live: `RR.Body.LAT_BIAS = 0.25` in the console, then U):
--   press U -> the overlay draws the box CENTRED ON THE HULL plus the sweep's gauge edges
--   (cyan) along both flanks. Nudge LAT_BIAS until the two cyan lines sit equally far off
--   the drawn body sides. + moves the box RIGHT of travel, - moves it LEFT.
-- Bake the settled value here. 0 = box centred on the anchor (pre-2026-07-27 behaviour).
Body.LAT_BIAS = 0.0

-- `Body.REPEL_EXTRA` IS ABSENT ON PURPOSE -- DECLINED (owner, 2026-08-15, merge step
-- M4). RailroaderMP carries `Body.REPEL_EXTRA = 0.5`: half a tile of extra keep-out
-- around the eject box FOR ZOMBIES ONLY, written against a report that a zombie could
-- bite a driver sitting in the cab. Do not re-take it from their diff; the reasoning
-- is arithmetic, not taste.
--
-- THE GEOMETRY RULES OUT THE CAUSE IT WAS WRITTEN FOR. Half-width is
-- 3.56 * 1.5 * 0.7 / 2 = 1.869 tiles, the driver sits ON the centreline
-- (SEAT_LAT_FRAC = 0), and a zombie's bite lands only within DistTo <= 1.0 of its
-- target (AttackState.java:201; 1.3 for a crawler, plus |dz| < 0.2 and an LOS test).
-- So even their UNPADDED wall holds a zombie 0.87 tiles beyond biting range, and ours
-- -- hull + EJECT_PAD 0.30 = 2.169 -- holds it 1.17 clear. For a bite to happen the
-- zombie has to be about a tile INSIDE the hull. That is a wall that FAILED, not a
-- wall that was too narrow, and widening one that is not holding only moves the same
-- hole outward.
--
-- SINCE TASK 3.H W2 (2026-11-01) THE DRIVER IS NOT ON THE CENTRELINE: he sits on the engineer's chair,
-- SEAT_LAT_FRAC 0.323 = 1.21 tiles right of it, so a zombie held at the clamp (2.169) is 0.96 from
-- him -- INSIDE the 1.0 of DistTo. What keeps the bite out now is the other half of that test: |dz| < 0.2,
-- and the seat stands on the cab floor at SEAT_Z_MAX 0.92 (2026-09-14) while a zombie at the plating is
-- at 0. The arithmetic above is kept as the record of why the extra keep-out was declined; it is the
-- height, not the width, that answers the report now. To look at in game (a crowd at her right flank).--
-- WHY IT FAILED IS IN THEIR OWN FILE, and it is the reason this constant cannot fix
-- it: RR_ServerCollision's header (:90) records that "the hard eject sweep alone
-- cannot stop a zombie -- the zombie AI / movement resolution runs AFTER Lua OnTick,
-- so a teleport-eject is overwritten before it replicates and the body walks straight
-- through". REPEL_EXTRA lives in exactly that sweep (ejectTarget -> ejectZombies, its
-- only two references) and never reaches `pinWall`, the invisible rr_collider chain
-- whose engine-phase separate() is what actually holds. It widens the wall that does
-- not work and leaves the one that does untouched.
--
-- Singleplayer never had that hole: our clamp runs from OnTick, i.e. after
-- IsoWorld.update and before the render, so it is the last word on the frame (the
-- v1.0.2 analysis that produced EJECT_PAD). Which is also why Collider.useSegments is
-- false here and true on the server.
--
-- If the cab ever does need more protection in multiplayer, the lever is the SEGMENT
-- CHAIN -- its radius, or making sure pinWall is alive -- not this.

--------------------------------------------------------------------------
-- In-world extents (tiles) for a given render size.
--------------------------------------------------------------------------
function Body.extents(size)
    local sc = Body.RENDER_MULT * (size or 0.7)
    return Body.MESH.long * sc, Body.MESH.wide * sc, Body.MESH.tall * sc
end

--------------------------------------------------------------------------
-- Half the truck-centre spacing (tiles): the distance from the body centre to each
-- truck. Feed it to RR.Spline.bodyPose as the chord half-length. 0 would degrade
-- the pose back to the old centre-tangent snap.
--------------------------------------------------------------------------
function Body.halfWheelbase(size)
    local len = Body.extents(size)
    return len * Body.TRUCK_SPACING_FRAC * 0.5
end

--------------------------------------------------------------------------
-- Half the axle spacing of ONE truck, in tiles. The truck's own heading is the chord
-- between the rail points at (its distance +/- this), which is what a two-axle truck
-- physically does. Same render scaling as everything else here.
--------------------------------------------------------------------------
function Body.truckAxleHalf(size)
    return Body.TRUCK_AXLE_HALF * Body.RENDER_MULT * (size or 0.7)
end

--------------------------------------------------------------------------
-- Signed distances (tiles, centre-relative, - = toward the tail) at which to put
-- collider segments. End segments are inset by SEG_RADIUS so the capsule's round
-- caps sit at the nose/tail rather than poking past them. Returns { 0 } for a body
-- too short to need more than one circle.
--------------------------------------------------------------------------
-- SEG_HULL_ENDS (owner's MP test run, 2026-10-23): the chain's end caps used to be inset from the
-- mesh bbox, i.e. the COUPLER tips (8.98 tiles off centre). separate() pushes on radius + the
-- other body's width, so in multiplayer -- where this chain is the server's and the engine's
-- separate() holds the player off it -- a man was stopped ~2 tiles past the carbody end, further
-- out than the keep-out clamp (coupler + EJECT_PAD), and the cap stood in the joint gap at a
-- COUPLED end (the clamp stops at the sill there), where the caboose's stairs are. With
-- `/rrchain off` the wall went back to where it should be. So the caps are inset from the DRAWN
-- hull (hullExtents, the carbody): the chain holds the hull, the clamps hold the pilot and the
-- coupler past it, free end or coupled. false = the old bbox ends (rebuild with /rrchain off|on).
Body.SEG_HULL_ENDS = true

function Body.segmentOffsets(size)
    local len  = Body.extents(size)
    if Body.SEG_HULL_ENDS then len = Body.hullExtents(size) end
    local half = len * 0.5
    local usable = len - 2 * Body.SEG_RADIUS         -- span between inset end caps
    if usable <= 0 then return { 0 } end

    local n = 1 + math.floor(usable / Body.SEG_SPACING + 0.5)
    if n < 2 then return { 0 } end
    if n > Body.MAX_SEGMENTS then n = Body.MAX_SEGMENTS end

    local first = -half + Body.SEG_RADIUS
    local step  = usable / (n - 1)
    local out = {}
    for i = 0, n - 1 do out[#out + 1] = first + i * step end
    return out
end

--------------------------------------------------------------------------
-- SEAT: where the driver rides, as body-local offsets from the pose CENTRE.
-- Without this the rider pins to the geometric centre of the ~15-tile body, which
-- reads as "standing on the running board mid-hood". The GP7 cab sits toward one
-- end (behind the short hood) with a raised floor; these place the driver there.
-- All are fractions of the matching extent, so the seat scales with render size.
--   SEAT_ALONG_FRAC : fraction of body LENGTH, + = toward the facing/nose end.
--                     Flip the SIGN if the driver ends up on the long-hood end.
--   SEAT_LAT_FRAC   : fraction of body WIDTH, + = right of travel (engineer's side).
--   SEAT_LIFT_FRAC  : fraction of body HEIGHT to raise the driver to the cab floor.
--------------------------------------------------------------------------
-- An off-centre seat would normally expose an engine culling bug (the loco mesh
-- fades out when the driver faces AWAY from the animal's origin -- inherited animal
-- visibility culling, IsoGameCharacter.TestIfSeen judges the whole body by its origin
-- point). Defeated by pinning the loco's render alpha to 1 each tick in
-- RR_TrainEntity.onTick (setAlphaAndTarget), so the seat is free to move.
-- THE ENGINEER'S CHAIR OF THE MODEL (Task 3.H W2, owner 2026-11-01: "the seat point moves onto the
-- engineer's chair"). Until W2 the seat was the cab's middle (0.22 of the length, on the centreline),
-- measured before the cab had an inside; DrewGoodOne's interior (RR_LocoCabInt) puts the engineer's
-- chair at mesh X -1.357..-0.944 (her RIGHT -- model +X is her left), Y -3.809..-3.213, and the seat is
-- the middle of that footprint. RR_LocoWalk.FURNITURE.seatEngineer is the same chair; harness_locowalk
-- holds the two together. Mesh metres; the facing is mesh -Y, right of travel is mesh -X.
-- ON THE SWIVEL POST'S AXIS (owner, 2026-11-02: "in 3D, when he turns, his place in the locomotive must
-- not change"). It was the footprint's middle (-1.1505, -3.511), 6 cm off the post toward the backrest:
-- the man turns about his own point and the seat (RR_Trucks.CAB_PARTS rr_lseate) about its post, so a
-- reverser swing slid him 12 cm across the cushion. On the post the two turn about one axis.
Body.SEAT_MESH = { x = -1.1502, y = -3.5709 }
Body.SEAT_ALONG_FRAC = -Body.SEAT_MESH.y / Body.MESH.long    -- 0.2088 (0.2053 at the footprint's middle)
Body.SEAT_LAT_FRAC   = -Body.SEAT_MESH.x / Body.MESH.wide    -- 0.3231 right of travel

--------------------------------------------------------------------------
-- THE LIFT: the seat stands on the CAB FLOOR, not on the rails (owner, 2026-09-14).
-- At 0 the driver and every passenger were drawn at ground level under the hull, so a
-- timed action's progress bar hung beneath the locomotive and, in multiplayer, the
-- other players saw a rider's legs sticking out under the frame.
--
-- SEAT_LIFT_FRAC IS MEASURED OFF THE MESH: the cab-door floors are at Z 2.314 of a
-- 4.503-metre model whose zero is the railhead (tools/retopo/HANDOFF_NEXT.md, the
-- tread-plate pass; RR_LocoBody.fbx Z 0.136..4.503).
--
-- AND IT WAS A UNIT ERROR WAITING TO HAPPEN, WHICH IS WHY IT WAS SAFE ONLY AT ZERO.
-- Body.extents returns TILES (a mesh metre is RENDER_MULT * size = 1.05 tiles), and a
-- character's z is in LEVELS. One level is sqrt(6) = 2.44949 tiles --
-- FallingConstants.IsoWorldToPhysicsZScale, and the iso projection gives the same number
-- from first principles (a tile's x step is 32 px, so a unit is 45.25 px, a vertical unit
-- projects at cos 30 deg = 39.19 px, and a level is 96 px). Adding tiles to z would have
-- put the driver on the roof of the next floor. Cross-checked against somebody else's
-- calibration IN GAME on this very model: RailroaderExtendedFunction holds a player on the
-- GP7's side walkway at z 0.67-0.69, and the walkway deck is mesh Z 1.621 --
-- 1.621 * 1.05 / 2.44949 = 0.695.
--
-- SEAT_Z_MAX, BECAUSE THE CAB FLOOR IS ALMOST A WHOLE LEVEL UP. 2.314 m is 0.992 of a
-- level, and a character at 1.0 is on the NEXT floor for a number of engine checks (and
-- math.floor(z), which every cab system uses for "which square is the driver on" --
-- RR_CabClimate.cabTile, RR_LightsRender, RR_ServerLocker -- would jump a level). The
-- walkway recipe clamps at 0.92 and refuses anything over 0.95; so do we. The feet are
-- then 0.07 of a level (~17 cm) under the drawn floor, inside the cab walls.
-- Live-tunable: set SEAT_LIFT_FRAC = 0 to put riders back on the rails for an A/B.
--------------------------------------------------------------------------
Body.CAB_FLOOR_MESH_Z   = 2.314
Body.SEAT_LIFT_FRAC     = Body.CAB_FLOOR_MESH_Z / Body.MESH.tall
Body.Z_TILES_PER_LEVEL  = 2.44949
Body.SEAT_Z_MAX         = 0.92

--------------------------------------------------------------------------
-- Body-local seat offset for a render size: along (+ toward facing/nose) and lateral
-- (+ right of travel) in TILES, lift (+ up) in LEVELS -- it is added straight to a z.
-- Callers turn along/lateral into world coords via the spline pose's forward + right
-- vectors.
--------------------------------------------------------------------------
function Body.seatOffset(size)
    local len, wid, tall = Body.extents(size)
    local lift = tall * (Body.SEAT_LIFT_FRAC or 0) / (Body.Z_TILES_PER_LEVEL or 2.44949)
    local cap = Body.SEAT_Z_MAX or 0.92
    if lift > cap then lift = cap end
    if lift < 0 then lift = 0 end
    return len  * (Body.SEAT_ALONG_FRAC or 0),
           wid  * (Body.SEAT_LAT_FRAC   or 0),
           lift
end

--------------------------------------------------------------------------
-- PASSENGER seat offsets (tiles, body-local) ADDED on top of the cab seat above.
-- Seat 0 is the driver and is NOT in this table; 1..n are the passengers, and the
-- numbering is the wire's (RR_Consist.seatUnit numbers seats consecutively from the
-- head, so `seat` here is already unit-local by the time it arrives).
--
-- TAKEN FROM RailroaderMP IN M4, AND IT IS INERT IN SINGLEPLAYER: nothing in
-- client/ passes a third argument, and there is no way to become a passenger
-- without the netcode (boarding is M5). It lands here rather than with the boarding
-- work because the SERVER already calls seatWorld with three arguments
-- (RR_ServerTrain.pinSeats), and M2 recorded the gap: with a two-argument seatWorld
-- every passenger on a server is pinned in the driver's lap. Landing the model side
-- early is also the whole reason the formula is in one place -- see the header
-- below for what a second copy of it cost.
--------------------------------------------------------------------------
-- W2 (owner, 2026-11-01): "the passengers stand inside the cab too, by the fireman's chair". Mesh
-- metres as delivered (RR_LocoCabInt): 1 = the fireman's chair (X 0.866..1.420, Y -2.910..-3.477), 2..5
-- free floor round it, each off every piece of furniture (harness_locowalk measures it). Turned into
-- the table's tiles at her live size 0.7 -- the same size every other seat number here assumes.
Body.PASSENGER_MESH = {
    { x = 1.143, y = -3.1935 },   -- 1: the fireman's chair
    { x = 1.20,  y = -4.15 },     -- 2: in front of it, by door F
    { x = 0.35,  y = -3.45 },     -- 3: the middle, beside the post
    { x = 0.35,  y = -4.30 },     -- 4: the middle, in front
    { x = 0.35,  y = -3.05 },     -- 5: the middle, at the rear panel
}
function Body.passengerSeatsFromMesh()
    local S = Body.RENDER_MULT * 0.7
    local out = {}
    for k, m in ipairs(Body.PASSENGER_MESH) do
        -- along = -Y, right of travel = -X; relative to the driver's own seat
        out[k] = { u = (Body.SEAT_MESH.y - m.y) * S, w = (Body.SEAT_MESH.x - m.x) * S }
    end
    return out
end
Body.PASSENGER_SEATS = Body.passengerSeatsFromMesh()

--------------------------------------------------------------------------
-- seatWorld(pose, size, seat): the WORLD point a rider sits at, given the pose the
-- body was drawn with this tick. `seat` 0 or nil = the DRIVER, which is the only
-- case singleplayer ever asks for and is bit-for-bit what this returned before the
-- argument existed. Returns floats (x, y, z); callers that want a
-- TILE floor them -- and must floor Z rather than round it (a square's level is
-- the truncation of a character's z; see RR_CabClimate.cabTile).
--
-- THIS IS THE ONE COPY OF THAT FORMULA, AND IT IS ONE COPY BECAUSE A SECOND ONE
-- ALREADY COST US A FEATURE. Every cab system has to answer "which square is the
-- driver on": the rider pin (RR_Ride), the heat source + shelter marker
-- (RR_CabClimate), and now the dome light (RR_LightsRender). The dome was the one
-- that got it wrong -- it was placed at the body CENTRE with the comment "the cab
-- is at the loco's centre in our model", which on a 17.96-tile locomotive is ~3.9
-- tiles of long hood away from the seat, so the cab light lit the ground under the
-- radiators and the cab itself stayed dark. RR_CabClimate had already hit exactly
-- the same rock ("a heat source at its middle would warm the fuel tank and miss the
-- cab") and fixed it privately, which is why nothing caught the light.
--
-- `right of travel` is forward rotated -90, matching RR_Collider and Body.toLocal.
-- The pose direction is the ROUTE tangent and is NOT flipped by the reverser -- the
-- cab end is welded to the body, only the man in it turns round -- so the seat is
-- stable when the handle is thrown (see RR_Ride.travelFacing).
--------------------------------------------------------------------------
function Body.seatWorld(pose, size, seat)
    if not pose then return nil end
    local u, w, lift = Body.seatOffset(size)
    -- A seat index we do not recognise falls back to the DRIVER's point rather than
    -- to (0,0): an unknown seat should put a body in the cab, not at the geometric
    -- centre of the hood where nothing is.
    if seat and seat > 0 then
        local p = Body.PASSENGER_SEATS[seat]
        if p then u, w = u + p.u, w + p.w end
    end
    local fx, fy = pose.dirX or 0, pose.dirY or 0
    local rx, ry = -fy, fx                       -- right of travel
    return (pose.x or 0) + u * fx + w * rx,
           (pose.y or 0) + u * fy + w * ry,
           (pose.z or 0) + (lift or 0)
end

--------------------------------------------------------------------------
-- Lateral row offsets (tiles, centre-relative, + = right of travel) across the
-- width. { 0 } for a single row; symmetric rows straddling the centreline for >1.
--------------------------------------------------------------------------
function Body.rowLaterals(size)
    local b = Body.LAT_BIAS or 0                 -- rows straddle the HULL centreline
    local rows = Body.ROWS or 1
    if rows <= 1 then return { b } end
    local _, wid = Body.extents(size)
    local lat = wid * (Body.ROW_LAT_FACTOR or 0.25)
    if rows == 2 then return { b - lat, b + lat } end
    -- general: spread `rows` evenly across [-lat, +lat]
    local out = {}
    for i = 0, rows - 1 do out[#out + 1] = b - lat + (2 * lat) * i / (rows - 1) end
    return out
end

--------------------------------------------------------------------------
-- CRUSH (Task 1.H): pure geometry + speed policy for running zombies over. The
-- engine sweep (client/RR_Crush) reads size/pose/speed off the loco, calls these
-- to decide who is under the body and what happens to them, then applies the
-- engine effect (knockDown / Kill). No engine calls here -> unit-tested.
--
-- Speed tiers (m/s, |v|) for a body that is STANDING when the loco reaches it,
-- see docs/CRUSH_DESIGN.md:
--   < V_MIN   : nothing (the collider's keep-out clamp already handles a parked
--               or crawling loco -- a standstill must NOT be lethal).
--   V_MIN..V_KILL : knockDown (staggered/floored, chance to become a crawler).
--   V_KILL..V_GORE : lethal (Kill, credited to the driver).
--   >= V_GORE : lethal + gory (Kill with bGory -- extra blood/gibs at speed).
-- Ordered against the vanilla vehicle-hit shape (IsoZombie.postHitByVehicleUpdate-
-- Stance): stagger from ~2, knockdown from ~3.5 -- we sit a touch lower so the loco
-- reads as heavier/deadlier than a car.
--
-- A body that is ALREADY DOWN gets its own, much harsher rule (`downed` argument),
-- because it is in a different place: not against the frame but UNDER it, in the
-- wheels. Below V_KILL the standing tier only floors a zombie, and the floored one
-- used to lie there while the whole 15-tile body rolled over it and then STAND UP
-- INSIDE the hull (owner report 2026-08-02) -- the loco literally driving over a
-- body and leaving it to get up. So: down + any rolling wheel = dead, and only a
-- loco that is actually standing still (< V_ROLL) is harmless to it. This is also
-- what keeps the knockdown tier honest -- a zombie floored at 2 m/s dies to the
-- wheels a moment later unless the fall put it clear of the footprint.
-- The downed kill is ALWAYS the gory one, with no speed tier of its own -- which is
-- also what vanilla does with a car: IsoGameCharacter.onHitByVehicleApplyDamage
-- (:12750-12762) separates `isCrushed = isProne()` exactly as we do and finishes with
-- the ONE-argument Kill(killer), i.e. Kill(killer, null, true, null) -- isGory TRUE at
-- any impact speed. Speed scales an impact against the frame; a wheel does not need
-- help. (This is also the answer to "why is there no death sound when we roll over a
-- body" -- see RR_Crush, which pairs the gore with the vanilla run-over foley.)
--------------------------------------------------------------------------
Body.CRUSH = {
    V_ROLL = 0.2,    -- below this the loco counts as STANDING STILL (nothing rolls over)
    V_MIN  = 1.0,    -- below this: no crush of a STANDING body (the loco is just a wall)
    V_KILL = 4.0,    -- at/above this |v|: a standing body inside the footprint dies
    V_GORE = 8.0,    -- at/above this |v|: the kill is gory (bGory)
}

--------------------------------------------------------------------------
-- World point -> body-local coords along the loco's facing. Returns:
--   u = longitudinal (+ toward the nose / facing dir), w = lateral (+ right).
-- pose.dirX/dirY is the unit spline tangent (see RR_Spline); the right vector is
-- forward rotated -90 deg, matching RR_Collider.pinSegment.
-- `w` is measured from the HULL centreline, i.e. the anchor shifted by LAT_BIAS, so
-- |w| <= wid/2 is symmetric about the DRAWN body on both flanks (see LAT_BIAS).
--------------------------------------------------------------------------
function Body.toLocal(pose, x, y)
    local fx, fy = pose.dirX or 0, pose.dirY or -1
    local dx, dy = x - pose.x, y - pose.y
    local u = dx * fx + dy * fy
    local w = dx * (-fy) + dy * fx - (Body.LAT_BIAS or 0)
    return u, w
end

--------------------------------------------------------------------------
-- Is world point (x,y) inside the loco footprint box for this render size?
-- The footprint is the mesh bbox (extents), treated as an oriented rectangle --
-- ample for a train and cheaper/steadier than a capsule. Returns inside, u, w.
--------------------------------------------------------------------------
function Body.contains(pose, size, x, y)
    local len, wid = Body.extents(size)
    return Body.containsBox(pose, len * 0.5, wid * 0.5, x, y)
end

--------------------------------------------------------------------------
-- containsBox(pose, hl, hw, x, y) -> inside, u, w
-- The same test over an oriented box given by its half-length and half-width in tiles,
-- so a CAR (whose numbers come from RR_Consist, not from a render size) is tested by the
-- exact code the locomotive is. Body.contains is this with the loco's extents (Task 3.B-2).
--------------------------------------------------------------------------
function Body.containsBox(pose, hl, hw, x, y, hlBack)
    local u, w = Body.toLocal(pose, x, y)
    local along = (u >= 0) and hl or (hlBack or hl)
    local inside = math.abs(u) <= along and math.abs(w) <= hw
    return inside, u, w
end

--------------------------------------------------------------------------
-- ejectTarget(pose, size, x, y, pad) -> nx, ny  (nil when the point is OUTSIDE)
--
-- THE KEEP-OUT CLAMP, as arithmetic. Given a body centre at (x, y), where does it go
-- if it may not be inside the loco? Onto the nearest face of the footprint box grown
-- by `pad`, choosing sideways vs off-the-end by LEAST PENETRATION, and preserving the
-- other coordinate so sliding along the flank still works.
--
-- WHY IT LIVES HERE, added 2026-08-17 while fixing the multiplayer beta's defect (C).
-- This same twenty lines existed in FOUR places -- RR_Collider.ejectIntruders (solo),
-- RR_ServerCollision.ejectTarget (server), RR_MPClient.ejectLocalPlayer (the owner's
-- own screen), and it was about to be written a fifth time for the zombies a client
-- owns. Every one of them had to re-derive LAT_BIAS, re-decide that the pad grows the
-- test AND the target, and re-remember why the margin is zero. This project has paid
-- for that shape twice already (RR_Body.seatWorld after the dome light lit the
-- radiators; RR_MPRules.isAdmin after the client and the server disagreed about an
-- admin), so the fifth copy is a function instead.
--
-- THE PAD GROWS THE TEST AND THE TARGET ALIKE, and that is the whole v1.0.2 jitter
-- fix: with `target == test` the clamp puts the body back on the very line that
-- defines "inside", so there is no band left to creep through between ticks and the
-- character simply cannot advance -- which is what walking into a vanilla wall looks
-- like. An overshoot (the old EJECT_MARGIN 0.15) leaves a dead band and produces the
-- move-shove-move sawtooth the owner reported as shaking.
--
-- `pad` is the intruder's body radius: we test a CENTRE against the hull box, so with
-- no pad a survivor stands half-sunk in the plating.
--------------------------------------------------------------------------
function Body.ejectTarget(pose, size, x, y, pad, margin)
    if not pose then return nil end
    local len, wid = Body.extents(size)
    return Body.ejectTargetBox(pose, len * 0.5, wid * 0.5, x, y, pad, margin)
end

--------------------------------------------------------------------------
-- ejectTargetBox(pose, hl, hw, x, y, pad) -> nx, ny, u, w  (nil when OUTSIDE)
-- The clamp over an oriented box given in tiles -- Body.ejectTarget is this with the
-- locomotive's extents, and a car hands in its own numbers (Task 3.B-2). `hl`/`hw` are the
-- RAW half-extents; the pad is added here, to the test and the target alike. `margin` is
-- RR_Collider.EJECT_MARGIN -- the legacy OVERSHOOT past the face, 0 in every shipped build
-- (it is the dead band that made the v1.0.2 sawtooth) and kept only so the old jitter can
-- be reproduced from the console without a rebuild.
--------------------------------------------------------------------------
function Body.ejectTargetBox(pose, hl0, hw0, x, y, pad, margin, hlBack0)
    if not pose then return nil end
    local fx, fy = pose.dirX or 0, pose.dirY or -1
    if fx == 0 and fy == 0 then fx, fy = 0, -1 end
    local rx, ry = -fy, fx
    local p = pad or 0
    local m = margin or 0
    local hw = hw0 + p
    local bias = Body.LAT_BIAS or 0
    local dx, dy = x - pose.x, y - pose.y
    local u = dx * fx + dy * fy
    local w = dx * rx + dy * ry - bias          -- lateral from the HULL centreline
    -- The two ENDS may differ (a coupled end stops at the sill, a free one at the coupler --
    -- see unitEnds): the half-length that applies is the one on the side of `u`.
    local hl = ((u >= 0) and hl0 or (hlBack0 or hl0)) + p
    if math.abs(u) >= hl or math.abs(w) >= hw then return nil end
    -- Least penetration decides which face. Targets are rebuilt in WORLD terms, so
    -- the lateral gets LAT_BIAS added back (u/w are measured from the centreline).
    if (hw - math.abs(w)) <= (hl - math.abs(u)) then
        local nw = ((w >= 0) and 1 or -1) * (hw + m) + bias
        return pose.x + u * fx + nw * rx, pose.y + u * fy + nw * ry, u, w
    end
    local nu = ((u >= 0) and 1 or -1) * (hl + m)
    return pose.x + nu * fx + (w + bias) * rx, pose.y + nu * fy + (w + bias) * ry, u, w
end

--------------------------------------------------------------------------
-- DRAWN HULL vs mesh bbox. Body.extents is the exported FBX vertex bbox, which
-- OVERHANGS the visible loco (~1.5 empty tiles per END, ~0.3 per SIDE -- U-overlay
-- confirmed 2026-07-27). The obstacle sweep already trims it back with its own
-- NOSE_TRIM/WIDTH_TRIM knobs; these are the SAME numbers, owned here so anything
-- that has to answer "how far is the player from the loco's SIDE?" (the E-key
-- boarding reach) keys to the body the player can actually see rather than to a
-- box with a tile and a half of air on each end.
-- Keep in sync with RR_ObstacleSweep.NOSE_TRIM / .WIDTH_TRIM.
--------------------------------------------------------------------------
Body.END_TRIM  = 1.5      -- tiles of bbox air per END (nose/tail)
Body.SIDE_TRIM = 0.3      -- tiles of bbox air per SIDE (grab-irons/steps)

--------------------------------------------------------------------------
-- Extents of the DRAWN hull (tiles): the mesh bbox less the trims, floored so a
-- silly trim can never invert the box.
--------------------------------------------------------------------------
function Body.hullExtents(size)
    local len, wid, tall = Body.extents(size)
    len = len - 2 * (Body.END_TRIM  or 0)
    wid = wid - 2 * (Body.SIDE_TRIM or 0)
    if len < 0.1 then len = 0.1 end
    if wid < 0.1 then wid = 0.1 end
    return len, wid, tall
end

--------------------------------------------------------------------------
-- hullDistance(pose, size, x, y) -> dist, u, w
-- Distance (tiles) from a world point to the NEAREST POINT of the drawn hull,
-- treated as an oriented rectangle (0 when the point is inside/on it). This is the
-- "how close am I standing to the loco" measure: distance to the CENTRE is useless
-- for a 15-tile body -- the same 8 tiles is arm's length at the cab door and two
-- car-lengths off the nose.
-- Standard point-to-box distance in body-local coords (RR_Body.toLocal, so LAT_BIAS
-- applies and the flanks are symmetric about the drawn hull).
--------------------------------------------------------------------------
function Body.hullDistance(pose, size, x, y)
    local len, wid = Body.hullExtents(size)
    return Body.hullDistanceBox(pose, len * 0.5, wid * 0.5, x, y)
end

-- hullDistanceBox(pose, hh, wh, x, y) -> dist, u, w : the same measure for ANY unit, given its
-- half hull length and half hull width (RR_Body.unitGauge's hh / wh). hullDistance is this
-- with the locomotive's numbers -- the size form delegates, so she is bit for bit.
function Body.hullDistanceBox(pose, hh, wh, x, y)
    local u, w = Body.toLocal(pose, x, y)
    local du = math.abs(u) - (hh or 0)
    local dw = math.abs(w) - (wh or 0)
    if du < 0 then du = 0 end
    if dw < 0 then dw = 0 end
    return math.sqrt(du * du + dw * dw), u, w
end

--------------------------------------------------------------------------
-- Speed policy: what happens to a body inside the footprint at travel speed |v|.
-- Returns "none" | "knockdown" | "kill" | "gib" (gib = kill with gore).
-- `downed` = the body is already on the ground (floored / crawler / getting up), so
-- it is under the wheels rather than against the frame: no knockdown tier, always the
-- gory kill, and the only speed it survives is a loco that is not moving at all.
-- See Body.CRUSH.
-- Called with one argument it is the original standing-body policy, unchanged.
--------------------------------------------------------------------------
function Body.crushEffect(absSpeed, downed)
    local C = Body.CRUSH
    if downed then
        if absSpeed < C.V_ROLL then return "none" end
        return "gib"          -- under the wheels: always the gory kill, as vanilla's car does
    end
    if absSpeed < C.V_MIN  then return "none" end
    if absSpeed < C.V_KILL then return "knockdown" end
    if absSpeed < C.V_GORE then return "kill" end
    return "gib"
end

--------------------------------------------------------------------------
-- Full collider layout: a grid of { along, lateral } offsets (tiles) relative to
-- the body centre. `along` runs down the travel axis, `lateral` across it. Callers
-- turn each into a world point via the spline pose (along) + right-vector (lateral).
--------------------------------------------------------------------------
function Body.segmentGrid(size)
    local along = Body.segmentOffsets(size)
    local lats  = Body.rowLaterals(size)
    local grid = {}
    for _, a in ipairs(along) do
        for _, l in ipairs(lats) do
            grid[#grid + 1] = { along = a, lateral = l }
        end
    end
    return grid
end

--------------------------------------------------------------------------
-- WALL TILES -- the integer squares a PARKED loco puts a vehicle-blocking physics
-- shape on (Task 2.L, docs/PARKED_COLLISION_DESIGN.md).
--
-- A car drives straight THROUGH a parked locomotive: an IsoAnimal is never in the
-- vehicle's collision world, and RR_ObstacleSweep only ever looks at ground the loco
-- itself has just covered. The answer is a real physics shape on the squares under
-- her, which IsoChunk.calcPhysics reads off each square's sprite-derived properties.
-- This function is the geometry half and is deliberately pure: which squares.
--
-- Keyed to the DRAWN hull (hullExtents), not the mesh bbox -- a car must stop at the
-- plating, not a tile and a half short of it.
--
-- A tile is taken when its CENTRE lies inside the hull rectangle grown by the pads.
-- Centre-in-rect UNDER-covers by up to ~0.7 tiles at the edges (a square half under
-- the frame is skipped); testing for any overlap instead would OVER-cover by the
-- same amount, i.e. put an invisible car-stopper outside the visible locomotive.
--
-- THE TWO PADS ARE SEPARATE BECAUSE THE TWO ERRORS ARE NOT THE SAME MISTAKE, and the
-- game said so: with one pad of 0.5 the FLANKS read right and a car still nosed in
-- under the front footboard (owner, 2026-08-13).
--   * ACROSS (`pad`): erring long puts an invisible obstacle in open ground beside the
--     locomotive, where a player can walk and see there is nothing. Keep it tight.
--   * ALONG (`padEnd`): the drawn hull ends at the CARBODY, but the locomotive does not
--     -- the footboard, the handrails and the coupler stand out past it, and `END_TRIM`
--     cuts a further 1.5 tiles per end because the mesh bbox carries that much air. A
--     car stopped a tile short of the carbody has hit the coupler, which is where a car
--     hitting a locomotive end-on really does stop. Erring long here is correct.
-- `padEnd` of 1.0 is what guarantees the outermost blocker sits AT or beyond the drawn
-- nose rather than up to a tile inside it: the last taken centre is always within one
-- tile of the threshold, so the threshold has to clear the nose by a full tile.
--
-- Returns an array of { x = <int>, y = <int> } in ascending, stable order (so two
-- calls with the same pose produce the same list, which is what lets the adapter
-- diff old against new instead of tearing the whole wall down every reconcile).
--------------------------------------------------------------------------
-- ACROSS the body (flanks). 0.5 until 2026-08-15, when the owner reported the wall
-- standing about half a tile outside the drawn hull on the flanks while the ends read
-- right. Measured against the real wallTiles over 100 sub-tile parking offsets, with the
-- blocker's whole 1x1 tile counted (its outer EDGE is its centre + 0.5, which is what a
-- car actually hits):
--
--                          typical overhang past the hull side     worst case
--     WALL_PAD 0.5             +0.68 (axis)   +1.01 (45 deg)         +0.93
--     WALL_PAD 0.0             +0.43 worst on the axis                +0.43
--
-- FIRST, WHAT IT IS NOT: it is not fallout from the animal-size fix of the same day.
-- The same measurement at the old, gene-shrunk size gives +0.418 against +0.431 now --
-- the overhang is a property of the tile grid, not of how big the locomotive is, and it
-- was always there.
--
-- The pad cannot be traded for nothing. Tiles are taken on their CENTRES, so 0.5 is what
-- guarantees the outermost row is taken whatever sub-tile offset the locomotive stopped
-- on; at 0 that row is dropped for about half of the offsets, and the wall then ends
-- flush with the hull or up to half a tile inside it. THAT IS THE RIGHT WAY TO ERR HERE
-- and it is what the paragraph above already argues: across the body, erring long puts an
-- invisible obstacle in open ground a player can walk through and see is empty, while
-- erring short leaves a car resting against the plating instead of a little inside it.
-- The ends are the opposite case and keep their long pad.
--
-- Also measured and rejected: taking a tile when it OVERLAPS the hull rather than when
-- its centre is inside. It closes the small coverage holes the centre test leaves on a
-- 45 deg stretch, but the typical overhang is identical on the axis (+0.681) and worse
-- diagonally (+1.168), for ~20 more blockers per park -- i.e. it buys correctness we were
-- not short of and pays for it in the thing being complained about.
Body.WALL_PAD = 0.0

-- Along the body. DERIVED, not a magic number, because three in-game rounds were spent on
-- values (0, 0.5, 1.0) that could not possibly have reached the coupler:
--   * `wallTiles` builds on hullExtents, which is the bbox less END_TRIM per end, so the
--     pad has to buy END_TRIM back before it buys anything at all;
--   * a tile is taken on its CENTRE, so the last taken centre lies in
--     (threshold - 1, threshold] -- where in that window it lands depends on where the
--     locomotive happened to stop between two squares.
-- Written as an offset from END_TRIM so that re-calibrating that (it belongs to the
-- boarding reach, not to us) cannot silently pull the wall back inside the locomotive.
--
-- +1.0 would make a blocker at or past the COUPLER a guarantee. It ships at **+0.5**
-- (owner, 2026-08-13, having looked at +1.0 in game and asked for half a tile less), which
-- weakens the guarantee by exactly one step: the wall is still ALWAYS past the carbody,
-- and it reaches the coupler at most parking offsets rather than at all of them. Those two
-- are what the unit tests assert; raise it back to +1.0 if a car is ever seen nosing in
-- again, and note that the difference only shows on the roughly half of stopping positions
-- where the grid falls unkindly.
Body.WALL_PAD_END = (Body.END_TRIM or 0) + 0.5

function Body.wallTiles(pose, size, pad, padEnd)
    pad = pad or Body.WALL_PAD or 0
    padEnd = padEnd or Body.WALL_PAD_END or pad
    local len, wid = Body.hullExtents(size)
    return Body.rectTiles(pose, len * 0.5 + padEnd, wid * 0.5 + pad)
end

--------------------------------------------------------------------------
-- wallTilesBox(pose, hh, wh, hl, pad, padEnd) -> the same wall for a body given in tiles
-- (Task 3.B-2): `hh` centre-to-end-sill, `wh` hull half-width, `hl` centre-to-coupler.
-- The END pad defaults to the SAME derivation WALL_PAD_END has for the locomotive --
-- (coupler - sill) + 0.5 -- so a car's wall reaches past its coupler at most parking
-- offsets and past its sill always, by the argument written above WALL_PAD_END. For the
-- locomotive this is wallTiles bit for bit (the suite pins it).
--------------------------------------------------------------------------
function Body.wallTilesBox(pose, hh, wh, hl, pad, padEnd)
    pad = pad or Body.WALL_PAD or 0
    padEnd = padEnd or (((hl or hh) - hh) + 0.5)
    return Body.rectTiles(pose, hh + padEnd, wh + pad)
end

--------------------------------------------------------------------------
-- rectTiles(pose, hl, hw) -> { {x, y}, ... }
--
-- The squares whose CENTRE lies inside the oriented rectangle of half-length `hl` and
-- half-width `hw` about the pose (LAT_BIAS applied, as everywhere). This is wallTiles with
-- the locomotive taken out of it, split off 2026-09-14 so a car's interior (spike S2b)
-- can ask the same question about a rectangle that is not the GP7's hull. Same stable
-- order, same centre-in-rect rule, so wallTiles is byte-identical through it.
--------------------------------------------------------------------------
function Body.rectTiles(pose, hl, hw)
    -- A negative pad is a legitimate knob (pull the wall in), but it must not be able to
    -- invert the box into an empty or nonsensical wall.
    if hl < 0.1 then hl = 0.1 end
    if hw < 0.1 then hw = 0.1 end

    local fx, fy = pose.dirX or 0, pose.dirY or -1
    local flen = math.sqrt(fx * fx + fy * fy)
    if flen < 1e-6 then fx, fy, flen = 0, -1, 1 end
    fx, fy = fx / flen, fy / flen
    local rx, ry = -fy, fx

    -- AABB of the oriented rectangle, in tile indices. The centreline is shifted by
    -- LAT_BIAS the same way toLocal measures from it.
    local bias = Body.LAT_BIAS or 0
    local cx = pose.x + bias * rx
    local cy = pose.y + bias * ry
    local ex = hl * math.abs(fx) + hw * math.abs(rx)
    local ey = hl * math.abs(fy) + hw * math.abs(ry)

    local out = {}
    local x0, x1 = math.floor(cx - ex), math.floor(cx + ex)
    local y0, y1 = math.floor(cy - ey), math.floor(cy + ey)
    for iy = y0, y1 do
        for ix = x0, x1 do
            local u, w = Body.toLocal(pose, ix + 0.5, iy + 0.5)
            if math.abs(u) <= hl and math.abs(w) <= hw then
                out[#out + 1] = { x = ix, y = iy }
            end
        end
    end
    return out
end

--------------------------------------------------------------------------
-- THE WALL FOR A CHARACTER -- spike S2b, Task 3.B (docs/ROLLING_STOCK_DESIGN.md §8.6).
--
-- perimeterEdges(tiles) -> { {x, y, side, ix, iy, nx, ny}, ... }
--
-- Every square EDGE between a tile of `tiles` (the interior) and a square that is not in
-- it. Each edge says which object carries it, in the engine's own terms:
--
--   side "W" on square (x, y): the object's sprite carries `collideW`, i.e. the wall
--            between (x-1, y) and (x, y).
--   side "N" on square (x, y): `collideN`, the wall between (x, y-1) and (x, y).
--
-- That is exactly how IsoGridSquare.isWallTo reads a wall: moving EAST is blocked by the
-- DESTINATION's collideW, moving WEST by the SOURCE's, and the same for N/S. So an edge on
-- the east or south of the interior is carried by a square OUTSIDE it -- which is why the
-- carrier coordinates are returned rather than the interior tile's, and why the adapter
-- must test THAT square for a car standing on it.
--
-- (ix, iy) is the interior tile the edge belongs to and (nx, ny) the OUTWARD normal, so a
-- doorway can be chosen by which flank it faces. Under a 45-degree heading the perimeter
-- is a staircase whose step is a whole tile; nobody sees it (the visible walls are mesh,
-- variant F), and the engine's diagonal rule makes it airtight -- the suite floods it at
-- every heading to prove both that and that the interior is still one connected room.
--
-- Stable order (y, x, side), so two calls on the same pose produce the same list.
--------------------------------------------------------------------------
local function tileKey(x, y) return x .. "," .. y end

function Body.perimeterEdges(tiles)
    local inside = {}
    for _, t in ipairs(tiles or {}) do inside[tileKey(t.x, t.y)] = true end
    local out = {}
    local function add(x, y, side, ix, iy, nx, ny)
        out[#out + 1] = { x = x, y = y, side = side, ix = ix, iy = iy, nx = nx, ny = ny }
    end
    for _, t in ipairs(tiles or {}) do
        local x, y = t.x, t.y
        if not inside[tileKey(x - 1, y)] then add(x,     y,     "W", x, y, -1,  0) end
        if not inside[tileKey(x + 1, y)] then add(x + 1, y,     "W", x, y,  1,  0) end
        if not inside[tileKey(x, y - 1)] then add(x,     y,     "N", x, y,  0, -1) end
        if not inside[tileKey(x, y + 1)] then add(x,     y + 1, "N", x, y,  0,  1) end
    end
    table.sort(out, function(a, b)
        if a.y ~= b.y then return a.y < b.y end
        if a.x ~= b.x then return a.x < b.x end
        return a.side < b.side
    end)
    return out
end

--------------------------------------------------------------------------
-- edgeMid(edge) -> x, y: the midpoint of the square edge an entry of perimeterEdges names.
--------------------------------------------------------------------------
function Body.edgeMid(e)
    if e.side == "W" then return e.x, e.y + 0.5 end
    return e.x + 0.5, e.y
end

--------------------------------------------------------------------------
-- doorEdgeIndex(pose, edges, along, lat) -> index into `edges`, or nil
--
-- The one edge to leave open as a doorway: the edge nearest the body-frame point
-- (along, lat) whose outward normal faces the flank `lat` names (+ = right of travel).
-- The facing filter is what keeps a door asked for on the flank from landing on an END
-- face when the target sits near a corner of the staircase.
--------------------------------------------------------------------------
function Body.doorEdgeIndex(pose, edges, along, lat)
    if not (pose and edges and #edges > 0) then return nil end
    local fx, fy = pose.dirX or 0, pose.dirY or -1
    local fl = math.sqrt(fx * fx + fy * fy)
    if fl < 1e-6 then fx, fy, fl = 0, -1, 1 end
    fx, fy = fx / fl, fy / fl
    local rx, ry = -fy, fx
    along, lat = along or 0, lat or 0
    local s = (lat >= 0) and 1 or -1
    local bias = Body.LAT_BIAS or 0
    local tx = pose.x + along * fx + (lat + bias) * rx
    local ty = pose.y + along * fy + (lat + bias) * ry
    local best, bestD
    for i, e in ipairs(edges) do
        if (e.nx * rx + e.ny * ry) * s > 0.3 then
            local mx, my = Body.edgeMid(e)
            local d = (mx - tx) * (mx - tx) + (my - ty) * (my - ty)
            if not bestD or d < bestD then best, bestD = i, d end
        end
    end
    return best
end

--------------------------------------------------------------------------
-- noseTiles(pose, size, sign, depth) -> { {x, y, w}, ... }
--
-- THE SQUARES A MOVING LOCOMOTIVE IS ABOUT TO HIT: a slab one tile deep just past the
-- leading coupler (`sign` = +1 forward along the pose, -1 reversing), as wide as the DRAWN
-- hull. A tile is taken when its CENTRE is inside the slab -- the wallTiles rule -- so on a
-- straight she meets three squares, the three a 3.1-tile body really covers.
--
-- WRITTEN FOR THE SERVER'S OBSTACLE PASS (owner, 2026-09-14): RR_ServerCollision probed ONE
-- square, on the centreline, so ramming a fence or a row of concrete barriers on a server
-- broke the middle tile and left the two outer ones standing on the rails. Singleplayer's
-- sweep has always covered the width. Sorted centreline first, so a railcar on the rails is
-- still met before anything at the flanks.
--------------------------------------------------------------------------
function Body.noseTiles(pose, size, sign, depth)
    if not pose then return {} end
    local len = Body.extents(size)
    local _, hwid = Body.hullExtents(size)
    return Body.noseTilesBox(pose, len * 0.5, hwid * 0.5, sign, depth)
end

--------------------------------------------------------------------------
-- noseTilesBox(pose, hl, hw, sign, depth) -> the same slab for a body given in tiles:
-- `hl` centre-to-coupler (the slab starts there), `hw` the HULL half-width. Body.noseTiles
-- is this with the locomotive's numbers; a car hands in its own (Task 3.B-2).
--------------------------------------------------------------------------
function Body.noseTilesBox(pose, hl, hw, sign, depth)
    local out = {}
    if not pose then return out end
    local s = ((sign or 1) >= 0) and 1 or -1
    depth = depth or 1
    if hw < 0.5 then hw = 0.5 end
    local u0, u1 = hl, hl + depth

    local fx, fy = pose.dirX or 0, pose.dirY or -1
    local flen = math.sqrt(fx * fx + fy * fy)
    if flen < 1e-6 then fx, fy, flen = 0, -1, 1 end
    fx, fy = fx / flen, fy / flen
    local rx, ry = -fy, fx

    local bias = Body.LAT_BIAS or 0
    local um = s * (u0 + u1) * 0.5
    local cx = pose.x + um * fx + bias * rx
    local cy = pose.y + um * fy + bias * ry
    local hd = depth * 0.5
    local ex = hd * math.abs(fx) + hw * math.abs(rx)
    local ey = hd * math.abs(fy) + hw * math.abs(ry)

    for iy = math.floor(cy - ey), math.floor(cy + ey) do
        for ix = math.floor(cx - ex), math.floor(cx + ex) do
            local u, w = Body.toLocal(pose, ix + 0.5, iy + 0.5)
            local a = u * s
            if a > u0 and a <= u1 and math.abs(w) <= hw then
                out[#out + 1] = { x = ix, y = iy, w = w }
            end
        end
    end
    table.sort(out, function(p, q)
        local ap, aq = math.abs(p.w), math.abs(q.w)
        if ap ~= aq then return ap < aq end
        if p.x ~= q.x then return p.x < q.x end
        return p.y < q.y
    end)
    return out
end

--------------------------------------------------------------------------
-- THE TRAIN AS A LIST OF BODIES (Task 3.B-2, part 1 -- 2026-09-16).
--
-- Every sweep in the mod was written for ONE body: RR_ObstacleSweep, RR_Crush,
-- RR_Collider.ejectIntruders and RR_ParkedWall each took (rec.lastPose, size) and asked
-- Body.extents. With a car behind her the car was scenery: you walked through it, it ran
-- nobody over, and reversing into the buffer railcar at the dead end the car went straight
-- THROUGH it and the train stopped when the LOCOMOTIVE's hull got there (owner, in game
-- 2026-09-14). So "which bodies is this train" is stated here, once, and every sweep walks
-- it -- a sweep that still reads rec.lastPose alone is the defect back.
--
-- A UNIT'S GAUGE is five numbers (tiles):
--   hl  centre -> coupler face (the bbox end: the crush/eject box and the sweep's far scan)
--   hh  centre -> end sill     (the drawn hull: the near scan, the wall)
--   wl  half bbox width        (the crush/eject box)
--   wh  half hull width        (the sweep's gauge, the wall)
--   hw  half wheelbase         (the chord RR_Spline.bodyPose rides on)
-- For the locomotive they are Body.extents / hullExtents / halfWheelbase of her render
-- size, exactly the numbers the sweeps read before; for a car they are RR_Consist's
-- per-kind geometry (bodyLength, bodyWidth, couplerOver, truckFrac), which is what
-- RR_Cars poses it by. Neither is typed into a sweep. RR.Consist is read at call time
-- rather than required, so this file stays loadable on its own; a unit of a kind with no
-- geometry (or no RR.Consist at all) is measured as a locomotive, the same fallback
-- RR_Consist's own functions take.
--
-- WHICH POSE IS THE PHYSICAL ONE (owner decision, 2026-09-16, taken before this was
-- built): the NOMINAL RIGID pose -- the unit square on the rails at its own distance,
-- deterministic from route + distance, which RR_Cars keeps on `u.rigid` every tick. NOT
-- the DRAWN pose (`u.pose`), which RR_ConsistPose moves sideways by COUPLE_PIN on a node
-- to close the couplers for the eye. Two poses, and this is why: the drawn one depends on
-- a visual knob a player can turn live, and a wall that moved with a cosmetic slider is a
-- wall nobody can reason about. The head has no such split -- rec.lastPose IS her rigid
-- pose (or her frozen wreck pose, which is the same rule in the other state); a derailed
-- CAR likewise answers with its frozen `u.wreck`.
--
-- THE SERVER HALF WAS NOT CHANGED BY THIS UNTIL STEP 4b (2026-09-22), and is now these same
-- functions: RR_ServerCollision's crush is trainContains, its zombie eject trainEject, its
-- obstacle probe the leading unit's gauge -- and a car has no collider chain there. Written
-- here because this project has paid for a rule fixed in a client file and forgotten in the
-- server one four times (RR_Crush vs RR_ServerCollision; tractionMult in (W); the derailed
-- re-anchor in (BF); the dead animal in (BI)).
--------------------------------------------------------------------------
function Body.unitGauge(unit, size, out)
    out = out or {}
    local C = RR and RR.Consist
    local geo = (C and unit and C.halfBody(unit, nil)) or nil
    if geo then
        out.hl = C.halfCoupler(unit, 0)
        out.hh = C.halfBody(unit, 0)
        out.wl = C.halfWidth(unit, 0)
        out.wh = out.wl
        out.hw = C.halfWheelbase(unit, 0)
        out.hs = out.hh
        out.kind = unit.kind
    else
        local len, wid = Body.extents(size)
        local hlen, hwid = Body.hullExtents(size)
        out.hl, out.hh = len * 0.5, hlen * 0.5
        out.wl, out.wh = wid * 0.5, hwid * 0.5
        out.hw = Body.halfWheelbase(size)
        -- her COUPLED-end keep-out runs to her pilot face, not to hh (Task 3.H W2, owner 2026-11-01)
        local hs = (Body.PILOT_MESH_Y or 0) * Body.RENDER_MULT * (size or 0.7)
        out.hs = math.max(out.hh, math.min(out.hl, hs))
        out.kind = "loco"
    end
    return out
end

-- How many bodies this record is. 1 for a bare locomotive (rec.units nil or length one).
function Body.trainUnits(rec)
    local u = rec and rec.units
    if u and #u > 1 then return #u end
    return 1
end

-- headIndex(rec) -> the index of the unit whose pose is rec.lastPose: the locomotive wherever
-- she stands in the list (since sub-step 3g cars may be in front of her -- the list is in ROUTE
-- ORDER), 1 for a bare locomotive, and 1 for a standing cut (its first car; RR_Cars keeps the
-- cut's lastPose on it). RR.Consist is read at call time, like everywhere in this file.
function Body.headIndex(rec)
    local units = rec and rec.units
    if not (units and #units > 1) then return 1 end
    local C = RR and RR.Consist
    return (C and C.refIndex and C.refIndex(units)) or 1
end

-- The PHYSICAL pose of unit i (see the header): the head's lastPose; a car's frozen wreck
-- pose if it is derailed, else its rigid pose. nil until RR_Cars has posed it once.
-- Every pose here is in the ROUTE frame -- +u toward rising mileage -- a car turned end for
-- end (sub-step 3d, `u.f`) included: the turn is written into the drawn facing only, so a
-- box, a sill and a joint are measured the same way whichever way the car points.
--
-- A RECORD WITH NO lastPose ANSWERS FROM ITS HEAD UNIT'S OWN RIGID POSE (step 4b, 2026-09-21).
-- `lastPose` is the singleplayer / MP-client name of her pose; a DEDICATED SERVER has none --
-- its applyPose and pinWreck write every unit's physical pose as `u.rigid` (4a-0), hers
-- included, BEFORE the collision pass of the same tick. So the server's crush, eject and sweep
-- read her from the same field they read a car from -- one source, not a second copy of her
-- pose kept under the singleplayer name. Where lastPose exists it wins, exactly as before.
function Body.trainPose(rec, i)
    if not rec then return nil end
    local hi = Body.headIndex(rec)
    if i == nil or i == hi then
        if rec.lastPose then return rec.lastPose end
        local hu = rec.units and rec.units[hi]
        return hu and (hu.wreck or hu.rigid) or nil
    end
    local u = rec.units and rec.units[i]
    if not u then return nil end
    return u.wreck or u.rigid
end

-- The gauge of unit i, cached on the unit (on the record for the head): the numbers cannot
-- change under a record, and a table per unit per sweep per tick is the per-frame rule in
-- another coat. `size` is the HEAD's render size; a car ignores it.
function Body.trainGauge(rec, i, size)
    if not rec then return nil end
    local hi = Body.headIndex(rec)
    if i == nil or i == hi then
        -- the head unit is measured as what it IS: the locomotive of a train (a "loco" unit, or
        -- no units at all, both answer her geometry exactly as before), or the first CAR of a
        -- standing cut (RR_Cuts, Task 3.B-2 part 2 sub-step 3a), which has no locomotive
        local g = rec._gauge
        if not g then g = Body.unitGauge(rec.units and rec.units[hi], size); rec._gauge = g end
        return g
    end
    local u = rec.units and rec.units[i]
    if not u then return nil end
    local g = u._gauge
    if not g then g = Body.unitGauge(u, size); u._gauge = g end
    return g
end

-- trainContains(rec, size, x, y) -> i, u, w : the index of the FIRST unit whose bbox holds
-- the point (head first), with the point in that unit's frame; nil when no unit does.
-- The crush's question, asked once for the whole train.
function Body.trainContains(rec, size, x, y)
    local n = Body.trainUnits(rec)
    for i = 1, n do
        local p = Body.trainPose(rec, i)
        local g = Body.trainGauge(rec, i, size)
        if p and g then
            local inside, u, w = Body.containsBox(p, g.hl, g.wl, x, y)
            if inside then return i, u, w end
        end
    end
    return nil
end

-- trainHullDistance(rec, size, x, y) -> i, dist : the unit whose DRAWN HULL is nearest the
-- point, and how far it is (0 standing against it). The reach test of an outside job --
-- a wrench on a car (Task 3.B-2 part 2) -- asked once for the whole train, in the same
-- measure the locomotive's own reach has always used (hullDistance). A unit with no
-- physical pose yet (a car whose animal has not streamed in) is skipped, never guessed.
function Body.trainHullDistance(rec, size, x, y)
    local n = Body.trainUnits(rec)
    local best, bestD = nil, nil
    for i = 1, n do
        local p = Body.trainPose(rec, i)
        local g = Body.trainGauge(rec, i, size)
        if p and g then
            local d = Body.hullDistanceBox(p, g.hh, g.wh, x, y)
            if bestD == nil or d < bestD then best, bestD = i, d end
        end
    end
    return best, bestD
end

-- trainClearAt(rec, size, x, y, pad, ahead, behind) -> clear, i
-- Is the point outside EVERY unit's crush box (the bbox, as trainContains) grown by `pad` --
-- now, AND at every pose the train takes within `ahead` tiles of travel forward and `behind`
-- back? Run 4 #21: a man put down "beside the car" was measured against ONE car on a straight,
-- and the crush asks the WHOLE train, every tick, while it rolls on -- through a 45-degree node
-- the units behind the kink sweep sideways over ground that was clear a second ago, and a
-- client draws the train up to a few tiles from where the server has it. So the poses along
-- the route are the unit's spline pose at the shifted mileage, carried by the same offset the
-- physical pose has from the spline pose now (calibration, render lag), in steps of at most a
-- tile. A wrecked unit does not move and is tested where it lies. `i` names the unit that
-- holds the point (nil when clear). Pure: RR.Spline is read at call time.
function Body.trainClearAt(rec, size, x, y, pad, ahead, behind)
    pad = tonumber(pad) or 0
    ahead, behind = math.max(0, tonumber(ahead) or 0), math.max(0, tonumber(behind) or 0)
    local n = Body.trainUnits(rec)
    local Sp = RR and RR.Spline
    local route, d0 = rec and rec.route, rec and tonumber(rec.distance)
    local sweep = (ahead + behind) > 0 and Sp and Sp.bodyPose and route and d0
    for i = 1, n do
        local p = Body.trainPose(rec, i)
        local g = Body.trainGauge(rec, i, size)
        if p and g then
            if Body.containsBox(p, g.hl + pad, g.wl + pad, x, y) then return false, i end
            local u = rec.units and rec.units[i]
            if sweep and not (u and u.wreck) then
                local function at(s)
                    local d = d0 + s - ((u and tonumber(u.offset)) or 0)
                    return Sp.bodyPose(route, d, g.hw or 0)
                end
                local q0 = at(0)
                local ox, oy = p.x - q0.x, p.y - q0.y
                local steps = math.max(1, math.ceil(math.max(ahead, behind)))
                for k = 1, steps do
                    for sgn = -1, 1, 2 do
                        local lim = (sgn > 0) and ahead or behind
                        local s = sgn * lim * k / steps
                        if lim > 0 then
                            local q = at(s)
                            local qp = { x = q.x + ox, y = q.y + oy, dirX = q.dirX or 1, dirY = q.dirY or 0 }
                            if Body.containsBox(qp, g.hl + pad, g.wl + pad, x, y) then return false, i end
                        end
                    end
                end
            end
        end
    end
    return true, nil
end

-- trainReach(rec, size) -> tiles from the HEAD's centre within which every point of every
-- unit's bbox lies: the cheap circle a sweep rejects on before it projects anything. For a
-- bare locomotive it is her bbox half-length, i.e. the cull radius RR_Crush always used.
-- With cars in FRONT of her (sub-step 3g) the front-most unit reaches the other way: both
-- extremes are measured, by the size of their offsets.
function Body.trainReach(rec, size)
    local n = Body.trainUnits(rec)
    local g1 = Body.trainGauge(rec, nil, size)
    local r = (g1 and g1.hl) or 0
    if n > 1 then
        for k = 1, 2 do                         -- unit 1 and unit n (no table a call: run 4 #12)
            local i = (k == 1) and 1 or n
            local u = rec.units[i]
            local g = Body.trainGauge(rec, i, size)
            local reach = math.abs(tonumber(u.offset) or 0) + ((g and g.hl) or 0)
            if reach > r then r = reach end
        end
    end
    return r
end

--------------------------------------------------------------------------
-- THE GAP AT A COUPLING IS PASSABLE (owner, in game 2026-09-16: *"между вагонами нельзя
-- пробежать, как и между вагоном и локомотивом"*). A unit's keep-out box runs to its
-- COUPLER face on a FREE end -- exactly the v1.0.2 wall a bare locomotive has always had,
-- pilot and coupler included -- and only to its END SILL on a COUPLED end, because two
-- coupled bboxes meet at the coupler faces and would otherwise close the gap between the
-- hulls completely: 1.95 tiles between her sill and a car's, 0.9 between two cars, all of it
-- drawn as open air with a coupler in it. So a survivor squeezes between the units, over the
-- knuckle, as he would in the yard. The CRUSH still uses the whole bbox (trainContains):
-- standing between two cars of a MOVING train is exactly as lethal as the prototype says.
-- `JOINT_PASSABLE = false` walls every coupler face again, for an A/B.
--------------------------------------------------------------------------
Body.JOINT_PASSABLE = true

-- HER PILOT FACE, mesh metres from her middle, both ends (the end railing / pilot deck edge, |Y| 7.87;
-- RR_LocoWalk's rpilot / fpilot). Task 3.H W2 (owner, in game 2026-11-01: "at her ends he walks into the
-- mesh, inside the front and rear parts"): her `hh` is the hull less END_TRIM -- 7.12 m, about the hoods'
-- pointed ends -- which is right for the obstacle sweep's near reach and the parked wall, and WRONG for a
-- coupled end's keep-out: the end platform, the pilot and the steps stand from there out to 7.87 m, and on
-- the ground under them a man walked inside her. So a coupled end of HERS keeps out to here (`g.hs`); a
-- car's `hs` is its `hh`. The gap to a coupled car is still passable (her coupler face is 8.55 m).
Body.PILOT_MESH_Y = 7.87

-- unitEnds(rec, i, g) -> hlFront, hlBack: the keep-out half-lengths of unit i toward the
-- head (+u, front) and away from it (-u, back). Units ride at decreasing distance from the
-- head, and a pose's +u is the increasing-distance direction, so unit i's FRONT faces unit
-- i-1 and its BACK faces unit i+1.
--
-- AND AN END THAT ANOTHER RECORD STANDS AGAINST IS A COUPLED END TOO (owner, 2026-09-24, the
-- 4d run: *"сразу после отцепки нельзя пройти между отцепом и основным составом"*). The rule
-- above reads "coupled" off the record's own list, and the moment a cut is uncoupled the two
-- units at the joint become the LAST of one record and the FIRST of another -- free ends, both
-- walled to the coupler, and two coupler walls meeting face to face close the gap exactly as
-- they did inside one train before 2026-09-16. Nothing about the gap changed when the lever was
-- pulled, so the keep-out must not either: an end whose coupler face has another record's end
-- face within `JOINT_NEIGHBOUR` tiles keeps the SILL length. Measured between the FACES, not
-- the centres, so it is the same test for a car and for her; and a neighbour that has drawn
-- away past it gets its coupler wall back the same tick. 2 tiles covers a rigid pair across a
-- 45 deg node, where the faces swing sideways (1.4-2.8, the 3.B-1 measurement) -- and a pair
-- standing further apart than that has a gap anyone can see, which is the point of the rule.
Body.JOINT_NEIGHBOUR = 2.0
Body._nbrScratch = {}

-- endFace(rec, i, sign, size) -> x, y : unit i's coupler face at its +u (sign 1) / -u end.
function Body.endFace(rec, i, sign, size)
    local p = Body.trainPose(rec, i)
    local g = Body.trainGauge(rec, i, size)
    if not (p and g) then return nil end
    local fx, fy = p.dirX or 0, p.dirY or 0
    return p.x + sign * g.hl * fx, p.y + sign * g.hl * fy
end

-- endAgainst(rec, i, sign) -> true when unit i's face on that side has another record's
-- END face (the first unit's front, the last unit's back) within JOINT_NEIGHBOUR.
-- faceNear(r, i, sign, x, y, r2): is record r's unit-i face on `sign` within sqrt(r2) of (x, y)?
local function faceNear(r, i, sign, x, y, r2)
    local ox, oy = Body.endFace(r, i, sign)
    if not ox then return false end
    local dx, dy = ox - x, oy - y
    return dx * dx + dy * dy <= r2
end

function Body.endAgainst(rec, i, sign)
    local r2 = Body.JOINT_NEIGHBOUR or 0
    if r2 <= 0 then return false end
    r2 = r2 * r2
    local x, y = Body.endFace(rec, i, sign)
    if not x then return false end
    local list = Body.records(Body._nbrScratch)
    for k = 1, #list do
        local r = list[k]
        if r ~= rec then
            -- the other record's two END faces, first unit's front then last unit's back -- written
            -- out rather than walked over a two-row table, which was two tables a call (run 4 #12)
            if faceNear(r, 1, 1, x, y, r2) or faceNear(r, Body.trainUnits(r), -1, x, y, r2) then
                return true
            end
        end
    end
    return false
end

--------------------------------------------------------------------------
-- THE SWEEP MEMO (run 4 #12, 2026-10-22). unitEnds asks endAgainst for a train's two END units, and
-- endAgainst walks EVERY record's end faces -- so a keep-out sweep (trainEject -> unitsClear over this
-- record and then over every OTHER record, each of those asking unitEnds for its own ends) is
-- records x records per body. On the run-4 server, a train standing with her diesel running gathered
-- a crowd against six hulls, and `step/trains>collision` climbed from 1 to 8.6 ms a sim step -- half
-- the server's time. Inside ONE sweep nothing moves a record (a sweep moves bodies, never trains), so
-- every answer is the same answer: sweepBegin() opens a memo keyed by the unit's own GAUGE table (one
-- per unit per record, cached for life by trainGauge -- so the key names the unit and its record), and
-- sweepEnd() closes it. Outside a sweep there is no memo and unitEnds is exactly what it was.
-- A caller MUST close what it opens (RR_ServerCollision does it around a pcall); a memo left open
-- would answer for poses that have moved. `SWEEP_MEMO = false` switches it off, for an A/B.
--------------------------------------------------------------------------
Body.SWEEP_MEMO = true
Body._endsF, Body._endsB = nil, nil
function Body.sweepBegin()
    if Body.SWEEP_MEMO then Body._endsF, Body._endsB = {}, {} end
end
function Body.sweepEnd()
    Body._endsF, Body._endsB = nil, nil
end

function Body.unitEnds(rec, i, g)
    if not Body.JOINT_PASSABLE then return g.hl, g.hl end
    local mf = Body._endsF
    if mf then
        local f = mf[g]
        if f then return f, Body._endsB[g] end
    end
    local n = Body.trainUnits(rec)
    local hs = g.hs or g.hh
    local front = (i > 1 or Body.endAgainst(rec, i, 1)) and hs or g.hl
    local back  = (i < n or Body.endAgainst(rec, i, -1)) and hs or g.hl
    if mf then mf[g], Body._endsB[g] = front, back end
    return front, back
end

--------------------------------------------------------------------------
-- WHERE A JOINT IS (Task 3.B-2 part 2, sub-step 3b, 2026-09-18). The uncoupling action is done
-- at the JOINT -- the gap between two end sills with the couplers in it -- and not at a hull:
-- a man at the middle of a car is two tiles from its hull and nowhere near a coupler. So the
-- joint gets one definition, here, next to the other train geometry, built from the same two
-- things every sweep reads: the PHYSICAL pose of each unit (trainPose -- the rigid pose, never
-- the drawn one COUPLE_PIN moves sideways on a node) and its gauge (hh, centre to end sill).
--
-- jointPoint(rec, j, size) -> x, y, z : the midpoint of unit j's BACK sill and unit j+1's FRONT
-- sill, on each hull's centreline (LAT_BIAS applied the way toLocal measures it). Across a
-- 45-degree node the two sills are not in line, and the midpoint of the two is still the middle
-- of the gap -- which is where a man stands to reach the lever. nil when either unit has no
-- physical pose yet (a car that has not streamed in is never guessed at).
--------------------------------------------------------------------------
local function sillPoint(pose, hh, sign)
    local fx, fy = pose.dirX or 0, pose.dirY or -1
    local lb = Body.LAT_BIAS or 0
    return pose.x + sign * hh * fx - lb * fy, pose.y + sign * hh * fy + lb * fx
end

function Body.jointPoint(rec, j, size)
    local n = Body.trainUnits(rec)
    if not (j and j >= 1 and j <= n - 1) then return nil end
    local pa, pb = Body.trainPose(rec, j), Body.trainPose(rec, j + 1)
    local ga, gb = Body.trainGauge(rec, j, size), Body.trainGauge(rec, j + 1, size)
    if not (pa and pb and ga and gb) then return nil end
    local ax, ay = sillPoint(pa, ga.hh, -1)     -- unit j's back sill (away from the head)
    local bx, by = sillPoint(pb, gb.hh, 1)      -- unit j+1's front sill (toward the head)
    return (ax + bx) * 0.5, (ay + by) * 0.5, ((pa.z or 0) + (pb.z or 0)) * 0.5
end

-- nearestJoint(rec, size, x, y) -> j, dist, jx, jy : the joint of this record nearest the
-- point, straight-line, and where it is. nil for a record with no joint.
function Body.nearestJoint(rec, size, x, y)
    local n = Body.trainUnits(rec)
    local bestJ, bestD, bx, by = nil, nil, nil, nil
    for j = 1, n - 1 do
        local jx, jy = Body.jointPoint(rec, j, size)
        if jx then
            local d = math.sqrt((jx - x) ^ 2 + (jy - y) ^ 2)
            if bestD == nil or d < bestD then bestJ, bestD, bx, by = j, d, jx, jy end
        end
    end
    return bestJ, bestD, bx, by
end

--------------------------------------------------------------------------
-- WHICH RECORDS HAVE BODIES IN THE WORLD (Task 3.B-2 part 2 sub-step 3a, 2026-09-18). A
-- train is RR.TrainEntity.active; a standing cut -- cars with no locomotive, left where they
-- were uncoupled -- is RR.Cuts.active. This is the ONE statement of "every record with bodies",
-- read at call time (like RR.Consist above, so this file stays loadable on its own, and in the
-- server process, where neither list exists, it is simply empty). Anything that asks "what
-- owns this animal" or "whose body is this point in" walks it; a second hand-written pair of
-- loops is how one of the two lists gets forgotten.
--------------------------------------------------------------------------
local RECORD_LISTS = { "TrainEntity", "Cuts" }

--------------------------------------------------------------------------
-- THE SOURCE BINDING (step 4, sub-step 4a-0, 2026-09-21) -- RR.API.bind's shape, for the same
-- reason. "Every record with bodies" is a different pair of lists in each process that can own
-- a train: the client's are RR.TrainEntity.active + RR.Cuts.active; a dedicated server's will be
-- RR.ServerTrain.active + its own cuts (sub-step 4d). Reading the client's two names is right in
-- one process and silently EMPTY in the other, so the process says which lists it owns:
--
--   desc = { who   = "client" | "server",
--            lists = { function() -> array of records or nil, ... } }   -- trains first
--
-- Each entry is a FUNCTION, called on every records() call, because the lists themselves are
-- replaced under us (a harness and a reload both assign a fresh `active` table) -- a captured
-- table would be a corpse, the cab locker's lesson.
--
-- ONE SLOT. A second bind by the SAME `who` replaces the first (the adapter file was reloaded);
-- a bind by a DIFFERENT `who` is refused loudly and the first is kept: the two adapters are
-- mutually exclusive by process guard, so it cannot happen, and answering from the other
-- process's records is worse than not answering.
--
-- UNBOUND IS NOT AN ERROR (fail open, like every gate in this mod but the re-rail entry): with no
-- source bound, records() answers exactly as it did before the binding existed -- the two client
-- lists by name, read at call time -- so file load order can break nothing.
--------------------------------------------------------------------------
Body._recordSource = nil

function Body.bindRecords(desc)
    local good = type(desc) == "table" and type(desc.lists) == "table" and #desc.lists > 0
    if good then
        for _, f in ipairs(desc.lists) do
            if type(f) ~= "function" then good = false end
        end
    end
    if not good then
        print("[Railroader] RR_Body.bindRecords: refused a malformed source descriptor.")
        return false
    end
    local cur = Body._recordSource
    if cur and cur ~= desc and cur.who ~= desc.who then
        print("[Railroader] RR_Body.bindRecords: '" .. tostring(cur.who) .. "' is ALREADY bound and '"
              .. tostring(desc.who) .. "' tried to replace it. KEEPING THE FIRST -- two live"
              .. " sources means a process guard has drifted.")
        return false
    end
    Body._recordSource = desc
    return true
end

function Body.unbindRecords() Body._recordSource = nil end

-- recordSource() -> who is bound ("client" / "server"), nil when records() is on the fallback.
function Body.recordSource()
    local s = Body._recordSource
    return s and s.who or nil
end

-- records(out) -> out, filled with every record (trains first). `out` is cleared first and may
-- be handed back for ever; nil allocates one.
function Body.records(out)
    out = out or {}
    for k = #out, 1, -1 do out[k] = nil end
    local src = Body._recordSource
    if src then
        for _, f in ipairs(src.lists) do
            local list = f()
            if list then
                for _, r in ipairs(list) do out[#out + 1] = r end
            end
        end
        return out
    end
    for _, name in ipairs(RECORD_LISTS) do
        local m = RR and RR[name]
        local list = m and m.active
        if list then
            for _, r in ipairs(list) do out[#out + 1] = r end
        end
    end
    return out
end

-- unitsClear(rec, size, skip, x, y, pad): outside every unit's padded box of ONE record,
-- except unit `skip` (nil = none).
local function unitsClear(rec, size, skip, x, y, pad)
    local n = Body.trainUnits(rec)
    for j = 1, n do
        if j ~= skip then
            local pj = Body.trainPose(rec, j)
            local gj = Body.trainGauge(rec, j, size)
            if pj and gj then
                local hf, hb = Body.unitEnds(rec, j, gj)
                if Body.containsBox(pj, hf + pad, gj.wl + pad, x, y, hb + pad) then return false end
            end
        end
    end
    return true
end

-- trainClearOf(rec, size, skip, x, y, pad) -> true when the point is outside every unit's
-- PADDED box except unit `skip`'s (the one that produced it) -- and, since sub-step 3a,
-- outside every OTHER record's too. A cut left standing against the train it came off makes
-- the same joint the keep-out clamp already handles inside one train: two padded boxes meeting
-- at the coupler faces, a body inside both, each record pushing it into the other twice a
-- tick. The neighbour is measured at its own nominal pose and gauge (its own cache; `size` is
-- only a fallback for a head that has never been measured).
Body._clearScratch = {}
function Body.trainClearOf(rec, size, skip, x, y, pad)
    local p2 = pad or 0
    if not unitsClear(rec, size, skip, x, y, p2) then return false end
    -- through records(), not the client's two list names: on a dedicated server those are
    -- empty and a zombie between a train and a cut standing against it was pushed from one
    -- record's box into the other's, twice a tick (sub-step 4d)
    local list = Body.records(Body._clearScratch)
    for k = 1, #list do
        local r = list[k]
        if r ~= rec and not unitsClear(r, size, nil, x, y, p2) then return false end
    end
    return true
end

-- The sideways face of a box, in world terms (see ejectTargetBox for the bias rule).
local function sideFace(pose, hw, u, w)
    local fx, fy = pose.dirX or 0, pose.dirY or -1
    if fx == 0 and fy == 0 then fx, fy = 0, -1 end
    local rx, ry = -fy, fx
    local bias = Body.LAT_BIAS or 0
    local nw = ((w >= 0) and 1 or -1) * hw + bias
    return pose.x + u * fx + nw * rx, pose.y + u * fy + nw * ry
end

--------------------------------------------------------------------------
-- trainEject(rec, size, x, y, pad) -> nx, ny, i, u, w   (nil when outside every unit)
--
-- The keep-out clamp for the WHOLE TRAIN. Per unit it is ejectTargetBox; what the train
-- adds is the JOINT. Two coupled bboxes touch at the coupler faces and, grown by the pad,
-- overlap by twice the pad -- and a body standing there is INSIDE both. ejectTargetBox
-- picks the nearest face, which for a body a hand's breadth from a unit's END is that end:
-- i.e. straight into the neighbour's box, whose nearest face is ITS end, i.e. straight
-- back. Two clamps a tick, for ever -- the v1.0.2 sawtooth again, from the other side.
-- So a candidate that lands inside another unit's padded box is REFUSED, and the fall-back
-- is the SIDEWAYS face of the unit the body is deepest in, which is clear of the chain by
-- construction (the units share one centreline). A unit test stands a body on the joint
-- and requires it to be put beside the train, never along it.
--------------------------------------------------------------------------
local function boxEject(rec, size, x, y, pad, margin)
    local n = Body.trainUnits(rec)
    local p2 = pad or 0
    local m = margin or 0
    -- pass 1: each containing unit's NEAREST face, accepted if clear of every other unit
    local anyInside = false
    for i = 1, n do
        local pose = Body.trainPose(rec, i)
        local g = Body.trainGauge(rec, i, size)
        if pose and g then
            local hf, hb = Body.unitEnds(rec, i, g)
            local nx, ny, u, w = Body.ejectTargetBox(pose, hf, g.wl, x, y, p2, m, hb)
            if nx then
                anyInside = true
                if Body.trainClearOf(rec, size, i, nx, ny, p2) then return nx, ny, i, u, w end
            end
        end
    end
    if not anyInside then return nil end
    -- pass 2: the SIDEWAYS face of a containing unit, again only if it clears the others --
    -- at a joint between a wide unit and a narrow one the narrow unit's flank is still inside
    -- the wide one's box, so the widest flank is what actually clears the chain
    local bestI, bestPose, bestG, bestU, bestW, bestWidth = nil, nil, nil, nil, nil, nil
    for i = 1, n do
        local pose = Body.trainPose(rec, i)
        local g = Body.trainGauge(rec, i, size)
        if pose and g then
            local hf, hb = Body.unitEnds(rec, i, g)
            local inside, u, w = Body.containsBox(pose, hf + p2, g.wl + p2, x, y, hb + p2)
            if inside then
                local nx, ny = sideFace(pose, g.wl + p2 + m, u, w)
                if Body.trainClearOf(rec, size, i, nx, ny, p2) then return nx, ny, i, u, w end
                if bestWidth == nil or g.wl > bestWidth then
                    bestI, bestPose, bestG, bestU, bestW, bestWidth = i, pose, g, u, w, g.wl
                end
            end
        end
    end
    if bestI then
        local nx, ny = sideFace(bestPose, bestG.wl + p2 + m, bestU, bestW)
        return nx, ny, bestI, bestU, bestW
    end
    return nil
end

-- THE SIGHT WALL'S PASS (2026-10-06, RR_SightWall). While a unit stands walled, its wall is a
-- tile staircase that can stand up to 0.7 tile past the plating -- so a body the box clamp left
-- pressed against the hull may be on a tile INSIDE the wall, i.e. walled in with her. The pass
-- takes it (or the box clamp's own target, if that lands on such a tile) to the first open tile
-- beside it. Every caller has already exempted the man on a deck, a boarder and a seated rider.
function Body.trainEject(rec, size, x, y, pad, margin)
    local nx, ny, i, u, w = boxEject(rec, size, x, y, pad, margin)
    local SW = RR and RR.SightWall
    if SW and SW.ejectPoint and rec and rec._swUnits then
        local ex, ey, ei = SW.ejectPoint(rec, nx or x, ny or y)
        if ex then return ex, ey, i or ei, u, w end
    end
    return nx, ny, i, u, w
end

--------------------------------------------------------------------------
-- smoothFacing(rec, dirX, dirY, dt) -> sx, sy, changed
--
-- The visible yaw of an rr_ animal is the AnimationPlayer angle, snapped every
-- tick by setTargetAndCurrentDirection (see RR_TrainEntity.applyPose for why that
-- call and not setForwardDirection). At a CRAWL the target heading barely moves,
-- but re-snapping it every tick re-triggers the cow-derived, clip-less animation
-- state machine, and that reads as stutter; at speed the motion masks it. So the
-- direction is exponentially smoothed and the engine is only handed a NEW angle
-- once it has moved at least FACING_DEADBAND.
--
-- THIS IS RENDER ONLY AND IT MUST STAY THAT WAY. Nothing physical may read the
-- smoothed vector: collision, crush, the obstacle gauge, the rider pin and the wire
-- all keep the raw spline heading. RR_ServerTrain.applyPose is written that way on
-- purpose (`e.dirX, e.dirY = p.dirX, p.dirY`, from the pose and not from this), so
-- the packet a client receives is unaffected -- which is what let M2's wire golden
-- be taken before this function existed and stay valid after it.
--
-- TAKEN FROM RailroaderMP IN M4, AND IT IS INERT IN SINGLEPLAYER. Its two callers
-- are RR_ServerTrain.applyPose and RR_MPClient, neither of which runs in solo, and
-- our own RR_TrainEntity.applyPose deliberately does NOT call it: the singleplayer
-- pose loop is shipped and in-game-verified, and re-timing the visible yaw of the
-- locomotive is a change a player would see. Both callers keep their `if
-- Body.smoothFacing` guard (M2) -- the point of the guard was never that the
-- function is optional today, it is that a call into shared/ from server/ must not
-- be able to kill a tick nothing pcalls.
--
-- The filter's state lives on the record it is handed (`_visDir*` / `_appliedDir*`),
-- so every unit of a consist smooths independently and a car behind the locomotive
-- does not inherit her deadband.
--------------------------------------------------------------------------
local FACING_TAU      = 0.04    -- s: smoothing time constant (~25 Hz knee)
local FACING_DEADBAND = 0.003   -- rad (~0.17 deg): below this, skip the snap

function Body.smoothFacing(rec, dirX, dirY, dt)
    local sx, sy = rec._visDirX, rec._visDirY
    -- A TURN OF MORE THAN 90 DEGREES IS A SNAP, NOT A SMOOTH (run 4 #12/#22, 2026-10-22). The rails never
    -- swing a heading that far in one step (45 at a node, over a wheelbase); a car turned end for end
    -- (`u.f` toggled by a coupling the other way round) does, by exactly 180 -- and the filter below cannot
    -- follow that: with the target opposite the state, sx + (-sx - sx)*k is sx*(1-2k), the SAME direction
    -- once normalised, so the drawn heading would stay the old way round for ever.
    if sx and sy and ((dirX or 0) * sx + (dirY or -1) * sy) < 0 then sx, sy = nil, nil end
    if not (sx and sy) then
        rec._visDirX, rec._visDirY = dirX or 0, dirY or -1
        rec._appliedDirX, rec._appliedDirY = rec._visDirX, rec._visDirY
        return rec._visDirX, rec._visDirY, true
    end
    local k = 1 - math.exp(-(dt or (1 / 60)) / FACING_TAU)
    if k > 1 then k = 1 end
    local nx = sx + ((dirX or 0) - sx) * k
    local ny = sy + ((dirY or -1) - sy) * k
    local len = math.sqrt(nx * nx + ny * ny)
    if len > 1e-6 then nx, ny = nx / len, ny / len
    else nx, ny = dirX or 0, dirY or -1 end
    rec._visDirX, rec._visDirY = nx, ny
    -- deadband: |cross| of unit vectors == |sin(delta)| ~= delta for small angles
    local ax, ay = rec._appliedDirX, rec._appliedDirY
    if ax and ay and (ax * ny - ay * nx) ^ 2 <= FACING_DEADBAND * FACING_DEADBAND then
        return nx, ny, false
    end
    rec._appliedDirX, rec._appliedDirY = nx, ny
    return nx, ny, true
end

--------------------------------------------------------------------------
-- facingOffDeg(deg, dirX, dirY) -> how far the ENGINE's own idea of a heading
-- is from the one we meant, in degrees; nil when either is unusable.
--
-- WHY THIS EXISTS AT ALL: `smoothFacing` above decides when to WRITE, and for a
-- year that was the only question anyone asked. It is the wrong one on its own,
-- because the thing written to does not hold still:
--
--   * a chunk unload/reload streams the same locomotive back as a BRAND NEW Java
--     object (the cab locker's lesson, and MP defect (D) on the client side) --
--     the fresh object's facing is whatever the engine gave it, and the filter's
--     state lives on OUR record, so `changed` is false and nothing writes;
--   * an AnimationPlayer returned to its pool is reset to angle 0 / targetAngle 0
--     / targetDir (0,0) (AnimationPlayer.onReleased) -- the "default angle" a
--     player sees is literally zero;
--   * on a CLIENT the engine re-writes a stationary remote animal's forward
--     direction from the wire EVERY FRAME (IsoPlayer.updateRemotePlayer:6890-6896,
--     the `!isPlayerMoving` branch), so our one-shot write is undone while she is
--     parked -- and only while she is parked, which is exactly the shape of the
--     report this was written for.
--
-- So the write rule becomes "when the heading changed, when the object is not the
-- one we wrote to, or when what we wrote is no longer there". This is the third
-- of those, and it is the only one that needs arithmetic: the engine hands back
-- DEGREES (getDirectionAngle / getAnimAngle) and we hold a unit VECTOR, so the
-- comparison goes through a dot product rather than through atan2 -- no wrap case
-- to get wrong, and no dependence on which Lua the file is running under.
--
-- The bookkeeping (which object, how often to look) stays in the adapters on
-- purpose: the two ends do not measure the same thing. The server checks the
-- direction VECTOR, because that is what its animal puts on the wire; a client
-- checks the ANIMATION PLAYER's angle, because that is the model a player is
-- looking at.
--------------------------------------------------------------------------
local RAD2DEG = 180 / math.pi

function Body.facingOffDeg(deg, dirX, dirY)
    if type(deg) ~= "number" then return nil end
    dirX, dirY = dirX or 0, dirY or 0
    local len = math.sqrt(dirX * dirX + dirY * dirY)
    if len < 1e-6 then return nil end
    local r = deg / RAD2DEG
    local dot = (math.cos(r) * dirX + math.sin(r) * dirY) / len
    if dot > 1 then dot = 1 elseif dot < -1 then dot = -1 end
    return math.acos(dot) * RAD2DEG
end

--------------------------------------------------------------------------
-- HER CARBODY IN FOUR PIECES under a 3D renderer (Task 3.G item 1; VIEWPOINT_DESIGN §7).
-- Each piece's origin, in MESH metres along Y, as tools/split_loco_body.py cut them (planes
-- -4.738 / 0 / +4.822 m = -5 / 0 / +5 tiles; the tool refuses to install while these disagree).
-- Mesh -Y is the cab end, i.e. her facing (seatOffset: + toward the facing, and the cab is at
-- mesh -Y), so a piece stands at -meshY * RENDER_MULT * size tiles ALONG her drawn facing.
--------------------------------------------------------------------------
Body.PIECE_MESH_Y = { -6.53011, -2.36898, 2.41080, 6.56458 }

-- pieceAlong(size, out) -> { tiles along the facing, per piece }  (out reused if given)
function Body.pieceAlong(size, out)
    out = out or {}
    local k = (Body.RENDER_MULT or 1.5) * (size or 0.7)
    for i, y in ipairs(Body.PIECE_MESH_Y) do out[i] = -y * k end
    return out
end

-- PIECE_LIFT_MESH: every piece mesh (hers and the cars') is LOWERED by this many mesh units
-- and its animal stands that much HIGHER, so the drawn piece is where it was. Why: Viewpoint
-- lifts a character model by the terrain relief under its ORIGIN for every vertex more than
-- RELIEF_KNEE (0.5 scene units) above it, and by the relief under the vertex itself for every
-- vertex BELOW it (far_relief.glsl reliefUpright). Four pieces with four origins took four
-- different lifts -- a step at every cut. With the origin above the roof every vertex is below
-- it and follows the relief under itself, so two pieces meet at the same height. 5.0 clears
-- the tallest mesh (caboose 4.655, loco 4.503, boxcar 4.604). The tools refuse to install
-- while they disagree with this number.
Body.PIECE_LIFT_MESH = 5.0
-- pieceLift(size) -> levels the piece's animal stands above its carrier
function Body.pieceLift(size)
    return Body.PIECE_LIFT_MESH * (Body.RENDER_MULT or 1.5) * (size or 0.7) / 2.4494897
end

RR.Body = Body
return Body
