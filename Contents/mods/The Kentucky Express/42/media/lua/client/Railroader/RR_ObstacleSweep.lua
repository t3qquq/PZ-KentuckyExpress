--***********************************************************************
-- Railroader / RR_ObstacleSweep  -- obstacles on the rails: engine sweep (Task 1.N)
--
-- Sibling of RR_Collider / RR_Crush. Where crush kills CHARACTERS the moving loco
-- drives into, this reacts to STATIC WORLD obstacles, sampled DENSELY across the full
-- body width (габарит) at two probe reaches under the LEADING edge:
--   NEAR (half + NEAR_MARGIN): every ON-TILE obstacle. SMASHABLE (IsoThumpable fence/
--     gate/wall, IsoWindow, IsoDoor, plain HitByCar prop) -> DESTROYED by the engine-
--     native call for its type, loco keeps rolling with a small speed bleed (dvFrac);
--     at creep it stalls instead (a fence stops a crawl). HARD on its own tile
--     (ROLLING STOCK -- see below) -> HARD-STOP at contact.
--
-- THE LOCO FLATTENS EVERYTHING EXCEPT ROLLING STOCK (owner 2026-07-29). The old default was
-- "a solid tile we don't recognise stops us", which put every un-enumerated prop on the map
-- in the way of 112 tonnes -- the loco ended up parked against a BARREL. Enumerating props is
-- not a finite job, so the rule is inverted: HARD comes ONLY from railcarOn() (a named sprite
-- test for a vanilla railcar / another loco) and every other blocker is removed by the
-- flattenOn() catch-all. See RR.Obstacle.SOLID_IS_HARD + Sweep.SMASH_UNKNOWN.
--   FAR  (half + STOP_MARGIN, `solid` only): a big overhanging BODY (vanilla railcar/
--     wall) whose solid tile sits behind a sprite reaching toward the loco -> stop with
--     the standoff so the loco does not bury into the sprite.
-- See the CALIBRATION block for the one-knob-per-concern rationale (NEAR_MARGIN /
-- STOP_MARGIN / LAT_STEP). Shove/wreck (cars) and condition-damage/derail land later.
--
-- Pure POLICY lives in shared/RR_Obstacle (classify/effect, unit-tested). This file is
-- the engine glue: read the real IsoGridSquare + its objects, build the plain-data
-- descriptor, ask the policy, apply the outcome (stop / smash). No new unit tests
-- (engine-bound, like Collider/Crush).
--
-- ANTI-TUNNELING: a fast loco advances up to ~1.5 tiles per capped tick (DT_MAX). We
-- sub-sample the LEADING edge along the whole chord swept this tick (<= SAMPLE_STEP
-- apart) so a one-tile-wide obstacle between ticks is never skipped. The leading edge
-- is the body end in the direction of travel (nose when going forward, tail when
-- backing) -- picked from the sign of (motion . facing), so it is reverse-safe.
--
-- Driven from RR_TrainEntity.onTick right AFTER Drive.step advances e.distance: the
-- sweep returns a clamped distance + stopped flag; the caller rolls e.distance back to
-- the contact point and zeroes e.drive.v. Own rr_loco/rr_collider are IsoAnimals, not
-- tile objects, so getGridSquare never sees them -- no self-collision.
--***********************************************************************

print("[Railroader] RR_ObstacleSweep.lua: loading...")
require("Railroader/RR_Body")
require("Railroader/RR_Obstacle")
require("Railroader/RR_Train")          -- leadUnit (4a-0)

local Sweep = {}
Sweep.enabled = true
Sweep.debug   = false           -- diagnosis done; flip to true for probe/stop console logs
-- CALIBRATION mode (hands-off, no console): while true the loco NEVER auto-stops, so
-- you can drive it right up to an obstacle and brake where it SHOULD stop. The moment
-- it comes to rest with a solid tile close ahead, it prints the ideal STOP_MARGIN once.
-- Read it from the log, bake it into STOP_MARGIN, then set this false.
Sweep.calibrate = false
-- ============================ CALIBRATION (all object types) ============================
-- The leading edge is at centre + half along travel. Two probe reaches decide where the
-- loco reacts, and one lateral step decides how densely the body WIDTH is covered:
--
--   NEAR_MARGIN (small) -- the gap the nose keeps from any ON-TILE obstacle. Nearly every
--     obstacle is on-tile: a cone/sign/fence (its object sits on its own tile) and a small
--     solid barrier (concrete "Block" via `solidtrans`, a buffer stop, a brick wall via
--     `solid`). The near scan SMASHES smashables and STOPS at hard ones, both ~NEAR_MARGIN
--     from the nose. One reach, one calibration, all on-tile types.
--
--   STOP_MARGIN (big) -- the EXTRA standoff only a large overhanging BODY needs: a vanilla
--     railcar / wall sets its `solid` flag on a FAR tile while its isometric sprite reaches
--     toward the loco, so the loco must halt STOP_MARGIN before that solid tile or it buries
--     into the sprite. The far scan fires only on the strong `solid` flag (HARD_FAR_SOLID_ONLY)
--     -- a small `solidtrans` prop is left to the near scan so it is NOT stopped a standoff
--     early. A railcar's near tiles are non-solid, so the near scan never trips on it.
--     (Railroad floor tiles are `solidfloor`, which neither isSolid nor isSolidTrans reads,
--     so a railcar's HARD comes from its body sprites; those are normally `solid`. If one is
--     `solidtrans`-only, flip HARD_FAR_SOLID_ONLY=false to make the far scan catch it.)
--
--   LAT_STEP -- lateral sampling resolution across the FULL body width (габарит). The old
--     3-point flanks (0, +/-quarter-width) skipped obstacles between the probe lines, so
--     cones on the rails survived (owner feedback 2026-07). We now sample every LAT_STEP
--     tile from -halfWidth..+halfWidth, so nothing inside the loading gauge is missed;
--     obstacles OUTSIDE the width (trackside fences) are still never touched.
--
--   NOSE_TRIM -- the collision footprint (RR_Body.extents, ~15.5 tiles long) is LONGER than
--     the DRAWN model: the U (RR_BodyDebug) overlay showed the green footprint sticking out
--     ~1.5 tiles PAST the visible body at each end (owner-confirmed in-game 2026-07-23). The
--     footprint's mesh constant (Body.MESH.long = 17.10) was itself set from an inflated
--     J-capture, so it over-covers the model. Keying the near stop to the raw footprint nose
--     therefore parks the loco ~1.5 tiles short of an obstacle. NOSE_TRIM shortens the NEAR
--     nose by exactly that overhang so the stop keys to the DRAWN nose -- which lands the
--     visible nose right at the obstacle for EVERY type (no per-obstacle guessing). The FAR
--     (railcar) standoff keeps the full footprint, since STOP_MARGIN was calibrated on it.
--     Lower if the loco clips into obstacles; raise if it stops short.
--
--   WIDTH_TRIM -- the LATERAL twin of NOSE_TRIM. The footprint WIDTH is Body.MESH.wide (3.56) *
--     1.5 * getAnimalSize(); at the LIVE size 0.7 (loco.minSize=maxSize=0.7 -> getAnimalSize
--     clamps to 0.7; the old docs' 0.604 is STALE) that is 3.74 wide -> raw half-width ~1.87.
--     That bbox includes the GRAB IRONS / STEPS / WALKWAYS poking past the visible hull, so the
--     raw half-width over-covers the drawn body sideways exactly as the raw nose over-covered it
--     lengthwise. It made the sweep smash trackside FENCES and DERAIL on roadside BOULDERS a tile
--     or so off the rails (owner in-game 2026-07-25: "ломает секции заборов в стороне; сошёл на
--     boulders_35"). WIDTH_TRIM shaves this off EACH side so the lateral span keys to the drawn
--     HULL, not the mesh bbox. Calibrate: drive PAST a fence/boulder that should NOT be touched;
--     the HARD-trigger log prints `lat=<offset>/halfW=<span>` -- raise WIDTH_TRIM until halfW <
--     that lat. Lower it if the loco starts phasing through things genuinely fouling the rails.
--     (The U overlay / RR_BodyDebug draws the RAW footprint, so the sideways overhang it shows
--     past the drawn hull IS the WIDTH_TRIM to dial in -- same method that set NOSE_TRIM.)
--
--   (Width note) The J-capture width (4.06) was inflated the same way; the sweep starts from the
--     footprint half-width (RR_Body.extents, ~1.87 at size 0.7) and subtracts WIDTH_TRIM to reach
--     the drawn hull -- LOCO_HALFW still hard-overrides the whole computation (left nil).
--
-- Tune live: RR.ObstacleSweep.STOP_MARGIN / .NEAR_MARGIN / .LAT_STEP / .NOSE_TRIM / .WIDTH_TRIM / .LOCO_HALFW.
Sweep.LOCO_HALFW  = nil     -- optional drawn half-WIDTH override; nil => footprint half-width - WIDTH_TRIM
Sweep.STOP_MARGIN = 6.8     -- far standoff for a big overhanging body (railcar), `solid` only
Sweep.NEAR_MARGIN = 0.75    -- nose gap to on-tile obstacles; 0.75 splits the plate (wants 0.5)
                            -- vs a solidtrans railcar whose sprite overhangs more (wants ~1.0)
-- The two trims are the SAME "bbox air" numbers as RR_Body.END_TRIM / .SIDE_TRIM (which
-- RR_Body.hullExtents/hullDistance use for the E-key boarding reach), so they are sourced
-- from there -- one place to re-measure if the mesh changes. The literals are the fallback
-- for a load order that hasn't reached RR_Body yet; tuning either field live still works,
-- since every use site reads Sweep.NOSE_TRIM / .WIDTH_TRIM at call time.
Sweep.NOSE_TRIM   = (RR.Body and RR.Body.END_TRIM)  or 1.5
                            -- trim the oversized footprint to the DRAWN nose (U-confirmed ~1.5)
Sweep.WIDTH_TRIM  = (RR.Body and RR.Body.SIDE_TRIM) or 0.3
                            -- trim the mesh-bbox overhang (grab-irons/steps) to the DRAWN hull SIDES
                            -- (per side); raw half-width ~1.87 (size 0.7) -> ~1.57 (~full body width).
                            -- HISTORY: briefly pulled to 0.9 to stop a shed-doorway corner-catch on a
                            -- curve, but that was really the STRAIGHT-probe OVERSHOOT (now fixed by the
                            -- spline-following leadAt()); the narrow width then left an on-track CONCRETE
                            -- barrier only PARTLY smashed, one side surviving (owner in-game 2026-07-27).
                            -- So width is back to ~full габарit -- the sweep must cover the whole body it
                            -- physically sweeps. Calibrate via lat=/halfW=.
Sweep.LAT_STEP    = 0.5     -- lateral probe spacing across the body width (<1 => no gaps)
-- Build the probe frame on the CALIBRATED pose (the one the model, the collider keep-out
-- box and the crush sweep all use) instead of the raw spline point -- see poseAt. The two
-- differ by up to ~0.57 tile ACROSS the rails, which is what made the gauge reach further
-- on one flank than the other. false = pre-2026-07-27 behaviour (raw spline frame).
Sweep.USE_CALIB   = true
-- Residual lateral re-centring lives in ONE shared place, RR_Body.LAT_BIAS (tiles,
-- + = right of travel) -- the collider/crush/overlay read the same knob, so the габарит
-- can never drift apart between them again. Calibrate it with U (see RR_Body).
-- IGNORE stone boulders entirely. Natural `boulders_*` rocks are forest scenery that NEVER sit on
-- the rails, but the loco габарit can clip one on a curve (owner in-game 2026-07-25: derailed on
-- `boulders_35`). They carry `solidtrans`, so without this they classify HARD. When ON, a square
-- whose ONLY solidity is a boulder (no strong wall, nothing smashable) is dropped to NEGLIGIBLE --
-- the loco phases through roadside rocks. A real wall (`solid`) on the same tile is unaffected.
Sweep.IGNORE_BOULDERS = true
Sweep.IGNORE_PREFIXES = { "boulders_" }   -- sprite-name prefixes never treated as an obstacle
-- ============ THE LOCO FLATTENS EVERYTHING EXCEPT ROLLING STOCK (owner 2026-07-29) ============
-- The old rule was "a solid tile we don't recognise STOPS the loco". Backwards: the map is full
-- of un-enumerable one-off props, and each one that carries a solidity flag and nothing else
-- brought 112 tonnes to a stand -- owner in-game, the loco parked against an ordinary BARREL.
-- Enumerating every prop type is not a finite job, so the policy is inverted: HARD is now an
-- EXPLICIT list of ONE thing (rolling stock), and everything else that fouls the gauge is
-- flattened. RR.Obstacle.classify does the deciding (SOLID_IS_HARD=false); this file supplies
-- the two halves it needs -- the `railcar` hint, and a destroy target for a prop with no
-- vanilla break path.
--   SMASH_UNKNOWN : off => an unrecognised solid has no destroy target, so the loco phases
--                   through it (the class is SMASHABLE but nothing is destroyed). On (default)
--                   => flattenOn() picks the blocking object and applySmash removes it.
--   RAILCAR_PREFIXES : a solid object whose OWN sprite starts with one of these is rolling
--                   stock. `industry_railroad` covers vanilla's metal railcars (…_05_8/25 =
--                   WallW/WallN, …_05_45). The running rails/switches of the same tileset are
--                   FLOOR sprites (solidfloor only), so they never carry a solidity flag and
--                   never match -- the loco is not stopped by the track it rides on.
--   RAILCAR_SPRITES : exact sprite names that are railcar BODIES from a non-railroad tileset --
--                   a wooden boxcar's walls are `carpentry_01_16` (solidtrans), which is a
--                   generic carpentry wall elsewhere on the map. Only honoured on a square that
--                   ALSO carries a rail sprite, so an ordinary wooden building is still flattened.
Sweep.SMASH_UNKNOWN    = true
Sweep.RAILCAR_PREFIXES = { "industry_railroad" }
Sweep.RAILCAR_SPRITES  = { ["carpentry_01_16"] = true }
Sweep.HARD_FAR_SOLID_ONLY = true   -- far scan ignores solidtrans-only (leave to the near scan)
-- Treat movement-COLLIDE tiles (collideN/collideW) as HARD -- the ONLY signal a vanilla METAL
-- railcar wall (industry_railroad_05_8/25 = WallW/WallN) sets: it carries `collide*` but NOT
-- `solid`/`solidtrans`, so the loco phased straight through metal railcars while wooden boxcars
-- (carpentry_01_16 = solidtrans) stopped it. ON, but RESTRICTED to RAILCAR wall sprites
-- (industry_railroad_*): a bare collide read also stopped the loco DEAD at the depot shed doorway
-- (building/shed walls carry collide too -- owner in-game: "can't enter the shed"), so we only
-- honour collide when an industry_railroad sprite sits on the square. Shed walls are carpentry/
-- brick and the running rails/switches are FLOOR (no collide), so neither trips it. (This was left
-- OFF when the sprite restriction landed, un-reverified -- the loco went back to phasing through
-- metal railcars; re-enabled 2026-07-24. VERIFY in-game: metal railcar STOPS + shed still enterable.)
Sweep.HARD_USE_COLLIDE = true
-- ...and the collide flag must belong to the RAILROAD OBJECT itself, not just share a square
-- with one. Rails run INTO the engine shed, so a doorway square carries a railroad floor sprite
-- AND the building's collide -- the square-level test let every shed gate read as a railcar wall
-- and parked the loco in its own doorway. Set false for the legacy square-level behaviour.
Sweep.HARD_COLLIDE_PER_OBJECT = true
-- FAR standoff (STOP_MARGIN, ~6.8 tiles) exists for ONE thing: a big overhanging vanilla
-- RAILCAR sprite whose `solid` flag sits on a far tile. Applied to everything else it stops the
-- loco 6.8 tiles short of any solid wall -- e.g. the jamb beside a shed gate, which reads as
-- "won't go in" long before the nose is anywhere near it. So the far scan only fires on squares
-- that carry an `industry_railroad_*` sprite; every other wall is left to the NEAR scan, which
-- stops at contact. false = old behaviour (far standoff on any solid square).
Sweep.FAR_RAIL_ONLY = true
-- Cap on the total speed bled by SMASHABLE strikes, so a cluster of fences can never brake
-- the loco to a crawl. HARD is a separate full stop; this only bounds the smash bleed.
--
-- PER TILE OF TRAVEL, NOT PER TICK (2026-09-11). It was a per-TICK budget, and that is the
-- `YAW_PER_TILE` mistake in a different quantity: what a locomotive loses to the scrub she
-- drove through is a property of the GROUND SHE COVERED, not of how many frames she spent
-- covering it. A per-tick cap made the mechanic frame-rate dependent in the direction
-- nobody would ever guess -- a starved client (defect (BD)) covers several tiles per tick,
-- so the same hedgerow arrived in fewer, fatter ticks and was CLIPPED, i.e. the worse the
-- machine the less the undergrowth cost. The number is unchanged, only its unit: at 60 fps
-- and line speed a tick is ~0.33 tiles, so this is the same ~0.07/tick a fence line saw
-- before, and nothing about a healthy client's behaviour moves.
Sweep.SMASH_DV_CAP = 0.20
-- VEHICLE (Step 4) impulse tuning. applyImpulseGeneric applies an IMPULSE (kg*m/s) at a point;
-- the car's sideways Delta-v = strength / mass. We set strength = getFudgedMass() * absV * factor,
-- so Delta-v = absV * factor (mass cancels) -- `factor` is "how many times the loco's own speed"
-- the car is flung sideways. Bullet horizontal origin units are ~world TILES (verified in
-- the BaseVehicle spike, RR_VehicleTest, since deleted: origin:add(dx,0,dy) moved the car by
-- world deltas), so Delta-v is ~tiles/sec:
-- to clear a ~3-tile-wide car off the rails before the 15-tile loco body passes over it, we
-- need Delta-v ~15-30. The impulse is applied at the car's CENTRE (pure translation, no spin),
-- so the WHOLE car slides clear -- an edge hit torqued it and left one end on the rails ("part
-- stayed on the rails, loco went through", owner in-game 2026-07). CLEAR_DV_MAX caps the fling
-- so a fast wreck doesn't rocket across the map. All IN-GAME TUNABLES:
--   RR.ObstacleSweep.SHOVE_FACTOR / .WRECK_FACTOR / .CLEAR_DV_MAX.
-- The impulse is consumed by the engine as a Bullet CENTRAL FORCE (applyCentralForceToVehicle,
-- BaseVehicle.java:3765) capped at 1500*fudgedMass. A GROUNDED car resists a sideways force by
-- design (tire lateral grip), so a pure-horizontal push only "scoots" it (owner in-game: the
-- car changed to its smashed model but barely moved). The unlock is to LOFT the car -- add an
-- UPWARD component so the tires leave the ground, then the lateral force actually throws it
-- clear. *_UP is the vertical fraction of the impulse; *_FACTOR/CLEAR_DV_MAX set the magnitude
-- (much higher now -- the old values were far below what a grounded car needs). All live-tunable.
-- A deterministic teleport-slide was tried (move the car relative to the rail axis) but is NOT
-- POSSIBLE from Lua: the `Transform` class is not a Lua global (`Transform.new()` throws
-- "attempted index: new of non-table: null"), BaseVehicle has no Lua-reachable position setter,
-- and vanilla Lua never moves a vehicle. So the impulse is the ONLY lever. The unlock for a
-- GROUNDED car (tire grip fights a pure lateral push -- it only "scoots") is to LOFT it: an
-- UPWARD impulse component lifts the tires off the ground, then the lateral force throws it clear.
-- *_UP is the vertical fraction; *_FACTOR/CLEAR_DV_MAX the magnitude. Delta-v = strength/mass =
-- absV*factor (~tiles/sec); the engine caps the force at 1500*mass. All live-tunable -- raise the
-- factor/loft if a car barely clears, lower if it rockets off.
-- Magnitudes are BIG on purpose: the engine applies the impulse as a one-frame central force
-- that a parked car's mass + grip largely absorb, so "reasonable" values barely rock it. The
-- force is capped at 1500*fudgedMass, and Delta-v = strength/mass = absV*factor, so we push the
-- factor/cap toward that ceiling. Lower them if a car rockets off; raise if it still won't clear.
Sweep.SHOVE_FACTOR = 80.0   -- slow car shoved clear (intact)
Sweep.WRECK_FACTOR = 80.0   -- fast car thrown clear (smashed)
Sweep.CLEAR_DV_MAX = 1200   -- cap the impulse magnitude (Delta-v ~tiles/sec) -- near the engine's 1500
Sweep.CLEAR_DV_MIN = 30     -- FLOOR: min throw so even a creep touch clears the (now-wrecked) car
Sweep.SHOVE_UP     = 0.3    -- loft on a shove so the tires leave the ground and it slides clear
Sweep.WRECK_UP     = 0.4    -- loft on a wreck (the flip below does most of the clearing)
-- FORWARD drag (fraction of the lateral push aimed along the loco's TRAVEL direction), so the car
-- is carried DIAGONALLY -- swept aside AND dragged ahead -- instead of purely sideways. 0 = pure
-- sideways; ~1 = 45 deg forward. Live-tunable.
Sweep.SHOVE_FWD    = 0.5
Sweep.WRECK_FWD    = 0.6
-- FLIP: apply the lateral impulse a point ABOVE the car centre instead of AT it, so it makes a
-- ROLL torque (torque = relPos x impulse, BaseVehicle.java:3757) and the car TUMBLES onto its
-- side in the shove direction -- off the rails. Verified geometry: lateral push (right vector)
-- applied `FLIP_HEIGHT` above centre => torque along the loco TRAVEL axis => a sideways roll.
-- Torque ~ mass*Delta-v*FLIP_HEIGHT, so raise FLIP_HEIGHT for a more violent flip, 0 = no spin
-- (pure slide, impulse at centre). Live-tunable.
Sweep.FLIP         = true
Sweep.FLIP_HEIGHT  = 1.0    -- tiles above the car centre to apply the push (moment arm)
-- A car BELOW this fudged-mass is treated as a LIGHT / WHEELLESS hull (a burnt остов: mass ~500 +
-- crawlThroughWheel = no real wheels). It has no tire grip to beat, so it gets a plain horizontal
-- shove (no loft, no flip) that slides it straight off -- the loft+flip otherwise flings such a
-- hull into a long floaty tumble that never clears the rails. Normal cars are ~800. Live-tunable.
Sweep.LIGHT_MASS   = 650
-- KEEP_SKIN: setSmashed swaps the car to a "…Smashed{Side}" SCRIPT, and the paint has to be
-- carried across by hand -- a car's colour is a base SKIN (livery texture) plus an HSB TINT, and
-- the fresh vehicle copies the tint from nothing. With this on we capture both before the swap
-- and re-apply what vanilla did not, so the BODY crumples but the PAINT stays.
--
-- THE SKIN HALF IS NOT UNCONDITIONAL, AND IT USED TO BE -- WHICH REPAINTED A FIRE TRUCK GREEN
-- (owner in-game 2026-08-13; a Base.PickUpVanLightsFire came out of the hit as a KY RANGER).
-- The skin index is an index into the SCRIPT'S OWN skin list, and the smashed script's list is
-- not the original's: PickUpVanLightsFire declares exactly one skin (so index 0 = fire), while
-- PickUpVanLightsSmashed{Side} declares four, in the order ranger / fossoil / fire / police
-- (index 0 = ranger, the green livery in the report). Vanilla knows this and maps it -- setSmashed
-- (BaseVehicle.java:10697-10722) reads `SmashedCarDefinitions.cars[<script>].skin` and passes THAT
-- to the new vehicle. Re-applying our captured index overwrote the remap with a number meant for a
-- different list. Three cases, and only the third is ours (see smashedSkinRule below):
--   skin >= 0  -- a deliberate REMAP (11 vanilla scripts, incl. every Fire/Police body). Hands off.
--   skin == -1 -- vanilla already carried the original index over; re-applying is a no-op.
--   no `skin`  -- rawgetInt returns 0, so the paint silently lands on the first livery in the
--                 smashed list. THIS is the case KEEP_SKIN was written for (Base.CarNormal and
--                 friends, whose smashed scripts share the base's `template!` and therefore its
--                 skin list, so the original index is exactly right).
-- The tint is re-applied in all three (nothing in vanilla carries it).
Sweep.KEEP_SKIN    = true
-- KEEP_CONTENTS: setSmashed does not crumple the car, it REPLACES it (BaseVehicle.java:10717-10757:
-- removeFromWorld + permanentlyRemove, then `new BaseVehicle` from the smashed script). So every
-- part is created afresh by vanilla's Vehicles.Create.* -- the doors and the trunk re-roll their
-- locks from SandboxVars.LockedCar, and the trunk/seat containers are rolled from
-- VehicleDistributions -- while the player's own items went with the old object (owner, in game
-- 2026-10-21: his car came out of a hit locked, and the trunk held vanilla loot, not his).
-- With this on we snapshot every part container's items, every door's lock/open state, the alarm
-- and the fluid levels BEFORE the swap and put them back on the new vehicle by part id. Items
-- whose own container is unreachable on the wreck (setSmashed strips the glove box) go to the
-- trunk, else to any reachable container. false = vanilla's fresh car, as before.
Sweep.KEEP_CONTENTS = true
-- Collision SOUNDS -- the vanilla vehicle-crash foley (sounds_vehicle_foley.txt), tiered by
-- impact like BaseVehicle.getCrashSound (BaseVehicle.java:4833): a light bump on a creep touch,
-- a heavier crunch on a shove/wreck. Played off the loco's own emitter (same path as the
-- SMASHABLE "VehicleHitObject" one-shot), once per hit. Set SOUND=false to mute; swap the names
-- for other events. VehicleCrash1 = light, VehicleCrash2 = medium, VehicleCrash = heavy.
Sweep.SOUND        = true
Sweep.SOUND_TOUCH  = "VehicleCrash1"   -- creep touch (minimal speed)
Sweep.SOUND_SHOVE  = "VehicleCrash2"   -- shove (low speed)
Sweep.SOUND_WRECK  = "VehicleCrash"    -- wreck (high speed)
-- ADAPTIVE re-push. Some cars (pre-placed BURNT wrecks with destroyed/flat tires) grip the ground
-- so hard the single lateral impulse is absorbed -- they pop UP (the vertical isn't fought) but
-- don't slide off. So for up to PUSH_TICKS ticks after a hit, if the car has moved LESS than
-- PUSH_MOVE_MIN horizontally (still stuck), shove it laterally AGAIN -- by now the loft has lifted
-- the tires and the push translates it. A car that IS clearing moved past the threshold -> dropped
-- immediately, so the nicely-thrown fresh cars are unaffected. PUSH_TICKS=0 disables it.
Sweep.PUSH_TICKS    = 8
Sweep.PUSH_MOVE_MIN = 0.25   -- tiles/tick; below this horizontal move a car counts as "stuck"
Sweep.pushes = {}            -- in-flight adaptive re-pushes (processed OnTick)
-- Ticks a hit car stays de-duplicated (so it is not re-wrecked while it clears). Keyed by the
-- car OBJECT, not car:getId() (which is -1 until physics init -> non-unique across cars).
Sweep.HIT_TTL       = 40
-- How far AHEAD of the drawn nose to catch a car (tiles). Bigger than NEAR_MARGIN so the car
-- starts clearing a beat BEFORE the nose arrives -- cuts the visible "loco through car" frame.
Sweep.VEH_MARGIN   = 2.5
-- Default script for the debug car spawn (RR.ObstacleSweep.spawnCar); has a smashed variant.
Sweep.CAR_SCRIPT   = "Base.CarNormal"

local SAMPLE_STEP = 0.5         -- tiles between leading-edge samples (< 1 => no 1-tile skip)
local DBG_INTERVAL = 0.5        -- s between debug prints per loco

local function sizeOf(rec)
    local size = 0.7
    if rec.animal then pcall(function() size = rec.animal:getAnimalSize() end) end
    return size
end

--------------------------------------------------------------------------
-- THE LEADING UNIT (Task 3.B-2 part 1, 2026-09-16). A train is swept at the END that is
-- going into the obstacle: forward (increasing distance) that is the locomotive, unit 1;
-- reversing it is the LAST car, riding at `distance - offset`. Until this existed the sweep
-- was the locomotive's whichever way the train moved, so a car pushed ahead of her went
-- straight through the buffer railcar at the dead end and the train stopped only when HER
-- hull reached it (owner, in game 2026-09-14). The lead's geometry comes from
-- RR_Body.trainGauge -- the same five numbers every other sweep reads -- and the whole of
-- Sweep.update below runs in the LEAD's own mileage (d - offset), so the probes, the
-- sub-steps and the stop distance are the lead's; the offset is put back on the way out.
-- Only the leading unit is swept: the ground a trailing unit covers, the leader has covered
-- a moment before, on the same rails.
--
-- THE SERVER HALF (RR_ServerCollision.obstacle) STILL PROBES THE HEAD ONLY -- Body.noseTiles
-- of e.pose, whichever way the train moves. Not changed here; written down so it is not
-- rediscovered (RR_Crush vs RR_ServerCollision; tractionMult in (W); the re-anchor in (BF)).
--------------------------------------------------------------------------
-- The list is in ROUTE ORDER since sub-step 3g: forward the FRONT-MOST unit leads (her, or a
-- car coupled at her nose, at a negative offset), in reverse the REAR-MOST one. With nothing in
-- front of her unit 1 is her at offset 0, exactly as before.
-- (4a-0: the rule is RR_Train.leadUnit -- the server's sweep will ask the same question)
function Sweep.leadUnit(rec, dd)
    return RR.Train.leadUnit(rec, dd)
end

-- debit(rec, i, dmg): the striking UNIT pays, through the one place a condition is written
-- from a sweep (RR_Cars.debit -- the head's rec.engine.condition, a car's u.condition).
-- Without RR_Cars loaded (a harness) the head's line is what it always was.
local function debit(rec, i, dmg)
    if not (dmg and dmg > 0) then return end
    -- ...and the blow runs down the train, x0.5 a unit (3f-2, RR_Cars.debitTrain)
    if RR.Cars and RR.Cars.debitTrain then RR.Cars.debitTrain(rec, i, dmg); return end
    -- the frame takes the hit, the engine through it (RR_Condition, REPAIR_DESIGN §2)
    if rec.engine and RR.Condition then RR.Condition.strike(rec.engine, dmg) end
end

-- Wall clock for the report's cost line; nil where the engine global is absent (a harness).
local function nowMs()
    if getTimestampMs then return getTimestampMs() end
    return nil
end

--------------------------------------------------------------------------
-- treeSizeOf(obj) -- how much plant this is, on the engine's own 1..6 scale. `getSize()`
-- is a real METHOD on IsoTree (IsoTree.java:246) and IsoTree is in LuaManager's exposer
-- list (LuaManager.java:2098), so it is reachable -- unlike the public FIELD `size` beside
-- it, and unlike the whole of NetworkCharacterAI (defects (AF)/(BE): the rule is the CLASS,
-- and within an exposed class it is methods, never fields). Vanilla Lua never calls it, so
-- it is pcall'd and falls back to nil, which Obstacle.treeDv reads as the engine's own
-- default of 4 -- the middle band, not the cheapest one.
--------------------------------------------------------------------------
local function treeSizeOf(obj)
    local n
    pcall(function() n = obj:getSize() end)
    if type(n) ~= "number" then return nil end
    return n
end

-- Scratch descriptor handed to Obstacle.effect, REUSED rather than built per strike (the
-- v1.0.1 no-allocation rule: this runs inside the per-tick lateral loop). effect() only
-- reads it.
local SMASH_INFO = {}
local function smashInfo(kind, obj)
    SMASH_INFO.kind     = kind
    SMASH_INFO.tree     = (kind == "tree") or nil
    SMASH_INFO.treeSize = (kind == "tree") and treeSizeOf(obj) or nil
    return SMASH_INFO
end

--------------------------------------------------------------------------
-- THE TALLY behind RR.ObstacleSweep.report(). A report that says "she loses too much
-- speed in the weeds" and a report that says "she loses 0.3 % per tile" are the same
-- sentence from outside the game and only the second one says what to change -- this
-- project has paid for that missing instrument often enough to stop guessing (the cab
-- heat source's position, `startFactors`, `visReport`). Counts strikes by what was hit,
-- the speed actually bled, and the ground covered while sweeping, so the figure a reader
-- wants -- percent of speed lost per tile of overgrowth -- is arithmetic and not a feeling.
--------------------------------------------------------------------------
-- THE COST OF A SWEEP IS COUNTED, NOT ASSUMED (3.B-2): a sweep now runs over whichever unit
-- leads, and "the frame does not sag with two cars" is a claim report() prints numbers for
-- -- ticks swept, how many of them led by a car, square probes per tick, milliseconds per
-- tick (1 ms resolution, so it is an average over the ticks since the last reset).
Sweep.stats = { sapling = 0, tree = 0, timber = 0, fence = 0, other = 0,
                ticks = 0, carTicks = 0, probes = 0, ms = 0,
                bled = 0.0, tiles = 0.0, capped = 0,
                -- gates (2026-09-23): squares she was let through, and squares a gate
                -- was found on and REFUSED (shut / not square to the rails / the opening
                -- not on them). The two apart is what tells "the rule is off" from "the
                -- gate is built wrong", which look identical from outside the game.
                gatePass = 0, gateBlock = 0,
                -- cars (2026-11-02, owner: "in 3D she drives through cars"): cars the probe
                -- FOUND on the rails ahead, and cars it actually shoved/wrecked. found=0 over a
                -- car she drove through = getVehicleContainer never answered; found>0 hit=0 =
                -- the latch/policy; hit>0 with the car still drawn whole = the renderer.
                vehFound = 0, vehHit = 0, vehUnder = 0,
                -- the clear-square memo (2026-11-04): probes answered from it, squares read and
                -- remembered as empty, and full under-train vehicle walks against the cached ones
                memoHits = 0, memoPuts = 0, underWalks = 0, underCached = 0 }

function Sweep.resetCounters()
    -- An instrument that cannot be zeroed cannot measure a difference (defect (V)).
    local st = Sweep.stats
    st.sapling, st.tree, st.timber, st.fence, st.other = 0, 0, 0, 0, 0
    st.bled, st.tiles, st.capped = 0.0, 0.0, 0
    st.ticks, st.carTicks, st.probes, st.ms = 0, 0, 0, 0
    st.gatePass, st.gateBlock = 0, 0
    st.vehFound, st.vehHit, st.vehUnder = 0, 0, 0
    st.memoHits, st.memoPuts, st.underWalks, st.underCached = 0, 0, 0, 0
end

--------------------------------------------------------------------------
-- THE CLEAR-SQUARE MEMO (2026-11-04, players' reports: "almost 20% of the frame rate"). The sweep read
-- every probe square from scratch -- the square, its two solidity flags, a walk of its objects for
-- something smashable, a railcar test -- ~18 of them a tick at line speed, and almost all of them on
-- open track, i.e. NOTHING. And the same squares over and over: a probe point stays in one square for
-- three ticks at 20 m/s (thirty at 2), and the FAR line passes over every square the NEAR line will
-- reach ~24 ticks later. So a square read as EMPTY -- no flag, nothing smashable, nothing to flatten,
-- no railcar -- is remembered for CLEAR_TTL sweeps and answered from memory. Only "nothing here" is
-- remembered: anything the sweep might act on (a fence, a tree, a railcar, a door, a gate) is read
-- afresh every time, so a memo can never hand back an object (the pooled-handle lesson, RR_WorldObj).
-- A car is not read from here at all (vehicleAt, every tick). What a memo could miss is an object put
-- on a probe square within CLEAR_TTL sweeps of it being read empty -- half a second at 60 fps.
-- Knob Sweep.CLEAR_MEMO = false (every probe read from the world, the old cost).
--------------------------------------------------------------------------
Sweep.CLEAR_MEMO = true
Sweep.CLEAR_TTL  = 30
Sweep.CLEAR_MAX  = 4096          -- remembered squares before the memo is wiped and starts again
local clearMemo, clearN, sweepN = {}, 0, 0
local function memoKey(gx, gy, gz) return (gx * 32768 + gy) * 16 + gz end
function Sweep.memoClear() clearMemo, clearN = {}, 0 end

-- Takes the size the descriptor ALREADY measured rather than reading the object again:
-- treeSizeOf allocates a pcall closure, and this runs once per strike (~60/s through a
-- thick verge at line speed), which is the neighbourhood the v1.0.1 pass cleaned out.
local function countStrike(kind, treeSize)
    local st = Sweep.stats
    if kind == "tree" then
        local s = treeSize or (RR.Obstacle and RR.Obstacle.TREE_DEFAULT_SIZE) or 4
        if s <= 2 then st.sapling = st.sapling + 1
        elseif s <= 4 then st.tree = st.tree + 1
        else st.timber = st.timber + 1 end
    elseif kind == "fence" or kind == "hitByCar" then st.fence = st.fence + 1
    else st.other = st.other + 1 end
end

--------------------------------------------------------------------------
-- Body pose (world coords) at an arbitrary route distance -- mirrors
-- RR_TrainEntity.poseFor / RR_Collider.bodyFrame (bodyPose + the per-direction
-- RR_Calibrate offset + the record's world offset).
--
-- THE CALIB OFFSET IS PART OF THE FRAME, not a render nicety (it used to be skipped
-- here "because square sampling is tile-resolution"). It is up to ~0.57 tile and it is
-- PERPENDICULAR to the rails on most headings (N -0.45, E -0.45, SE/NW ~0.55), while
-- the sweep's whole lateral span is only ~1.57 per side -- so ignoring it slid the probe
-- band a third of a gauge sideways: the loco reacted to things a tile off the rails on
-- one flank and phased through things fouling the other (owner in-game 2026-07-27:
-- "по правому борту габарит меньше, чем по левому"). The visible loco, the collider
-- keep-out box and the crush sweep are ALL built on the calibrated pose, so this one had
-- to join them. Set USE_CALIB=false to A/B the old behaviour in-game.
--------------------------------------------------------------------------
local function poseAt(rec, d, hw)
    local p = RR.Spline.bodyPose(rec.route, d, hw)
    local cox, coy, coz = 0, 0, 0
    if Sweep.USE_CALIB and RR.Calib and RR.Calib.offsetFor then
        cox, coy, coz = RR.Calib.offsetFor(p.dirX or 0, p.dirY or 0)
    end
    p.x = p.x + cox + (rec.ox or 0)
    p.y = p.y + coy + (rec.oy or 0)
    p.z = p.z + (coz or 0) + (rec.oz or 0)
    return p
end

--------------------------------------------------------------------------
-- Find the first SMASHABLE object on a square and return (obj, kind) where kind is
-- one of "thumpable" / "door" / "window" / "hitByCar" / "fence" / "tree", else nil. STEP 3.
--   IsoThumpable  (player-built fence/gate/wall)  : obj:Damage + animalHit  -> destroy
--   IsoDoor       (has NO Damage(float) in B42)  : obj:destroy()
--   IsoWindow                                    : obj:smashWindow()
--   IsoTree       (map vegetation)               : obj:toppleTree(loco) -- felled, see below
--   plain IsoObject w/ the HitByCar sprite flag  : crush sound + DamagedSprite / remove
--   map FENCE/barrier (sprite `fencing_*`)        : same removal -- see below
-- (The CATCH-ALL "flatten" kind -- a barrel/crate/bin/lamp post/map wall with no break path
--  at all -- is NOT found here: it comes from flattenOn(), called by classAt only when this
--  function found nothing typed. Same removal, different origin.)
-- Detection is by OBJECT TYPE (instanceof) first, so the rails/switches the loco rides on
-- (industry_railroad_*) never read as smashable. `has(String)`/`getName` on a sprite are
-- the vanilla-proven safe reads. Everything is pcall-wrapped: a bad object never throws.
--
-- FENCE case: map fences like the quarantine "Military Barrier" (fencing_01_96) carry only
-- `solidtrans` -- no HitByCar, no DamagedSprite, not IsoThumpable -- so vanilla's car path
-- would NOT break them (a car just stops). But a 112 t loco flattens a chain-link/wire/
-- wood fence, so we treat the whole `fencing_*` tileset as smashable-by-removal. Heavy
-- barriers keep their own sprites (concrete Block = street_decoration_*, railcar =
-- carpentry_/industry_railroad_*), so they stay HARD; only `fencing_*` is flattened.
--
-- TREE case (owner 2026-07-29): a tree square is `solid` and carries NO destroy flag, so it
-- used to fall through to the plain solid->HARD rule -- i.e. it read as a RAILCAR, and a габарит
-- flank clipping one roadside holly on the inside of a 45deg corner DERAILED the loco at 74 km/h
-- (`e_americanholly_1_3` at 6526,14620, console 2026-07-29). Vanilla is no guide here: a CAR
-- cannot fell a tree (IsoTree.HitByVehicle plays a sound and calls Damage(this.damage), which
-- takes only 5% off), but a 112 t locomotive does. Detected by TYPE (instanceof IsoTree --
-- vanilla-proven, ISObjectClickHandler.lua:33), never by sprite name, so every tileset's trees
-- are covered at once.
--------------------------------------------------------------------------
local function smashableOn(sq)
    local outObj, outKind
    pcall(function()
        local objs = sq:getObjects()
        if not objs then return end
        for oi = 0, objs:size() - 1 do
            local o = objs:get(oi)
            if o then
                if instanceof(o, "IsoThumpable") then
                    -- isThumpable() false = scenery on purpose (another mod's track):
                    -- not a target, and not read further (RR_Obstacle.thumpableBreaks).
                    local flag
                    pcall(function() flag = o:isThumpable() end)
                    if RR.Obstacle.thumpableBreaks(flag) then
                        outObj, outKind = o, "thumpable"; return
                    end
                elseif instanceof(o, "IsoWindow") then
                    outObj, outKind = o, "window"; return
                elseif instanceof(o, "IsoDoor") then
                    outObj, outKind = o, "door"; return
                elseif instanceof(o, "IsoTree") then
                    outObj, outKind = o, "tree"; return
                else
                    local sp = o:getSprite()
                    local props = sp and sp:getProperties()
                    if props and props:has("HitByCar") then
                        outObj, outKind = o, "hitByCar"; return
                    end
                    local nm = sp and sp:getName()
                    if nm and string.sub(nm, 1, 8) == "fencing_" then
                        outObj, outKind = o, "fence"; return
                    end
                    -- Concrete road block / barrier: the vanilla `StopCar` sprite flag (what
                    -- gates car-vs-barrier in IsoObject.Collision) -- no destroy path, but a
                    -- loco punches it through at speed (BARRIER class), stops at a creep.
                    if props and props:has("StopCar") then
                        outObj, outKind = o, "barrier"; return
                    end
                    -- Light MOVABLE barrier -- a wooden/plastic road barricade (construction_01_*
                    -- "Block/Road", Material Wood, IsMoveAble, solidtrans) has no HitByCar /
                    -- destroy path but a 112 t loco flattens it. Gate on Material so the CONCRETE
                    -- block (Stone, caught by StopCar above) never falls here.
                    if props and props:has("IsMoveAble") then
                        local mat = props:get("Material")   -- get(String): safe overload
                        if mat == "Wood" or mat == "Plastic" then
                            outObj, outKind = o, "fence"; return   -- flatten (removal path)
                        end
                    end
                end
            end
        end
    end)
    return outObj, outKind
end

--------------------------------------------------------------------------
-- GATES: the adapter half of RR_Obstacle's gate rule (owner, 2026-09-23).
-- The engine reads live here; every decision is made by the pure module, so the
-- dedicated server's own probe (RR_ServerCollision.obstacle) asks exactly the same
-- questions -- the rule is not allowed to exist twice.
--
-- gateAt(sq) -> a plain-data descriptor for the gate whose part stands on this square,
-- else nil. A gate part is an IsoDoor (the map laid it) or an IsoThumpable (a player
-- built it) whose SPRITE carries `DoubleDoor` (4 tiles) or `GarageDoor` (3). That is the
-- engine's own identity test -- IsoDoor.getDoubleDoorIndex reads the same property --
-- so every tileset's gates are covered at once and nothing is enumerated by name.
--   * open : IsOpen() -- both classes answer it (IsoThumpable:721, IsoDoor:1011). The
--            public `open`/`north` FIELDS beside them are NOT reachable from Kahlua.
--   * ax,ay: the anchor, i.e. PART 1's square, taken from the ENGINE
--            (IsoDoor.getDoubleDoorObject / getGarageDoorFirst -- statics that vanilla's
--            own ISBuildUtil.lua:546 calls, so they are known-reachable). Deriving it
--            from our own copy of the offset tables would be a second definition of the
--            engine's swing; if the engine cannot answer (a half-destroyed gate), we
--            return nil and she smashes it, which is the behaviour that shipped.
--------------------------------------------------------------------------
local function gateAt(sq)
    local out
    pcall(function()
        local objs = sq and sq:getObjects()
        if not objs then return end
        for oi = 0, objs:size() - 1 do
            local o = objs:get(oi)
            if o and (instanceof(o, "IsoDoor") or instanceof(o, "IsoThumpable")) then
                local sp = o:getSprite()
                local pr = sp and sp:getProperties()
                if pr then
                    local kind
                    if pr:has("DoubleDoor") then kind = "double"
                    elseif pr:has("GarageDoor") then kind = "garage" end
                    if kind then
                        local first
                        if kind == "double" then first = IsoDoor.getDoubleDoorObject(o, 1)
                        else                       first = IsoDoor.getGarageDoorFirst(o) end
                        local asq = first and first:getSquare()
                        if asq then
                            out = { kind = kind, open = o:IsOpen(), north = o:getNorth(),
                                    ax = asq:getX(), ay = asq:getY(), obj = o }
                            return
                        end
                    end
                end
            end
        end
    end)
    return out
end

-- Per-tick memo: the near scan probes the same square from several lateral offsets and
-- several sub-steps, and resolving a gate costs an object walk plus two engine statics.
-- Keyed by an INTEGER (no string concatenation per probe -- the v1.0.1 no-allocation
-- rule), cleared at the top of Sweep.update. `false` means "looked, no gate here".
Sweep._gateMemo = {}
local function gateLookup(gx, gy, gz)
    local key  = gx * 32768 + gy
    local memo = Sweep._gateMemo
    local v = memo[key]
    if v ~= nil then
        if v == false then return nil end
        return v
    end
    local sq
    pcall(function()
        local cell = getCell()
        if cell then sq = cell:getGridSquare(gx, gy, gz) end
    end)
    local g = sq and gateAt(sq) or nil
    memo[key] = g or false
    return g
end

-- Reused, never rebuilt per probe.
local GATE_CTX = {}

--------------------------------------------------------------------------
-- gateSpares(x, y, z, ctx) -> gate | nil, blockedGate | nil
-- "May the locomotive have this square, because an open gate she is entitled to drive
-- through covers it?" Two cases, and the second is the one the FIRST version missed:
--   1. the probe is on a gate part's own square. An open leaf stands on the OUTWARD
--      edge of its square (see RR_Obstacle's gate header), so such a point is inside
--      the clear opening by construction -- pad 0, no tolerance needed.
--   2. the probe is on the FENCE the gate is set into. Even a perfectly built gate
--      leaves the gauge 0.02-0.12 tile past the opening (an even-width opening cannot
--      centre on a half-integer centreline), and that sliver lands in the neighbouring
--      square. Checked only at the OUTER edge of the gauge and only when the point is
--      within GATE.PAD of a tile boundary, which is the whole of the possible overlap:
--      at most two extra square lookups per sub-step, and only next to a real gate.
--------------------------------------------------------------------------
local function gateSpares(x, y, z, ctx)
    local Obs = RR.Obstacle
    local G   = Obs and Obs.GATE
    if not (ctx and G and G.ENABLED) then return nil end
    local gz = math.floor((z or 0) + 0.5)
    if gz < 0 then gz = 0 end
    local gx, gy = math.floor(x), math.floor(y)

    local g = gateLookup(gx, gy, gz)
    if g then
        if Obs.gatePassable(g, ctx) and Obs.gateCovers(g, x, y, 0) then return g end
        return nil, g                    -- a gate, but not one she is allowed through
    end
    if not ctx.edge then return nil end

    local pad = G.PAD or 0
    local fx, fy = x - gx, y - gy
    local nx, ny
    if     fx <= pad     then nx = gx - 1
    elseif fx >= 1 - pad then nx = gx + 1 end
    if     fy <= pad     then ny = gy - 1
    elseif fy >= 1 - pad then ny = gy + 1 end
    if nx then
        local n = gateLookup(nx, gy, gz)
        if n and Obs.gatePassable(n, ctx) and Obs.gateCovers(n, x, y, pad) then return n end
    end
    if ny then
        local n = gateLookup(gx, ny, gz)
        if n and Obs.gatePassable(n, ctx) and Obs.gateCovers(n, x, y, pad) then return n end
    end
    return nil
end

--------------------------------------------------------------------------
-- vehicleAt(x,y,z) -> (car, sq) : the BaseVehicle intersecting the square, or nil.
-- STEP 4. A car on a level crossing is a BaseVehicle, NOT a tile object, so it never
-- shows up in getObjects()/smashableOn -- we ask the square directly.
--   sq:getVehicleContainer() (IsoGridSquare.java:10279) scans the nearby chunks and
--   returns the first vehicle whose body intersects (x,y,z), else nil. Our own
--   rr_loco/rr_collider are IsoAnimals (never in chunk.vehicles), so they can't be
--   returned here -- but we still gate on the `rr_` script-name prefix defensively.
-- Everything pcall'd: a mid-stream chunk unload never throws out of the sweep.
--------------------------------------------------------------------------
local function vehicleAt(x, y, z)
    local cell = getCell()
    if not cell then return nil end
    local gx, gy = math.floor(x), math.floor(y)
    local gz = math.floor((z or 0) + 0.5)
    if gz < 0 then gz = 0 end
    local sq, car
    pcall(function() sq = cell:getGridSquare(gx, gy, gz) end)
    if not sq then return nil end
    pcall(function() car = sq:getVehicleContainer() end)
    if car then
        local nm
        pcall(function() nm = car:getScriptName() end)
        if nm and string.sub(nm, 1, 3) == "rr_" then car = nil end   -- never our own
    end
    return car, sq
end

--------------------------------------------------------------------------
-- Which SIDE of the car the loco struck -> "Front"|"Rear"|"Left"|"Right" (the string
-- setSmashed/setBloodIntensity want -- RVSCarCrash.java:69-70). We compare the loco's
-- TRAVEL direction (mux,muy) against the car's forward vector: the struck face is the
-- one whose outward normal is most opposed to the incoming loco.
--   getForwardVector(Vector3f) (BaseVehicle.java:4423) = basis column 2; the world
--   horizontal plane is bullet (x,z) (see applyImpulseGeneric's relPos mapping), so the
--   car's world forward is (fwd.x, fwd.z).
-- df>0 (loco moving WITH the car's nose) => it caught the car's REAR; df<0 => FRONT.
-- Lateral hits pick Left/Right. Exact L/R handedness is cosmetic (which panel deforms +
-- where blood lands); Front/Rear vs side is what reads.
--------------------------------------------------------------------------
local function carHitSide(car, mux, muy)
    local fx, fy
    pcall(function()
        local v = Vector3f.new()
        car:getForwardVector(v)
        fx, fy = v:x(), v:z()
    end)
    if not (fx and fy) then return "Front" end
    local fl = math.sqrt(fx * fx + fy * fy)
    if fl < 1e-6 then return "Front" end
    fx, fy = fx / fl, fy / fl
    local rx, ry = -fy, fx                 -- car's right (one perpendicular; handedness cosmetic)
    local df = mux * fx + muy * fy         -- travel . car-forward
    local dr = mux * rx + muy * ry         -- travel . car-right
    if math.abs(df) >= math.abs(dr) then
        return (df > 0) and "Rear" or "Front"
    else
        return (dr > 0) and "Left" or "Right"
    end
end

--------------------------------------------------------------------------
-- hasIgnoredSprite(sq) -> true if the square carries a sprite whose name starts with any
-- Sweep.IGNORE_PREFIXES entry (e.g. "boulders_"). Used to drop natural scenery that sets a
-- solidity flag but must NEVER be an obstacle: stone boulders are never on the rails, but the
-- loco габарit can clip one on a curve. pcall-wrapped like every square read.
--------------------------------------------------------------------------
local function spriteIgnored(nm)
    local prefixes = Sweep.IGNORE_PREFIXES
    if not (nm and prefixes) then return false end
    for pi = 1, #prefixes do
        local p = prefixes[pi]
        if string.sub(nm, 1, #p) == p then return true end
    end
    return false
end

local function hasIgnoredSprite(sq)
    local prefixes = Sweep.IGNORE_PREFIXES
    if not (prefixes and #prefixes > 0) then return false end
    local hit = false
    pcall(function()
        local objs = sq:getObjects()
        if not objs then return end
        for oi = 0, objs:size() - 1 do
            local o  = objs:get(oi)
            local sp = o and o:getSprite()
            local nm = sp and sp:getName()
            if spriteIgnored(nm) then hit = true; return end
        end
    end)
    return hit
end

--------------------------------------------------------------------------
-- hasRailSprite(sq) -> true if any object on the square carries an `industry_railroad_*`
-- sprite. Used to scope the FAR standoff to vanilla railcars (Sweep.FAR_RAIL_ONLY): the
-- 6.8-tile standoff is a compensation for a railcar's overhanging sprite, and applying it
-- to ordinary building walls stops the loco a standoff short of things it should reach --
-- most visibly the engine-shed gate. pcall-wrapped like every square read.
--------------------------------------------------------------------------
local function hasRailSprite(sq)
    local hit = false
    pcall(function()
        local objs = sq and sq:getObjects()
        if not objs then return end
        for oi = 0, objs:size() - 1 do
            local o  = objs:get(oi)
            local sp = o and o:getSprite()
            local nm = sp and sp:getName()
            if nm and string.sub(nm, 1, 17) == "industry_railroad" then hit = true; return end
        end
    end)
    return hit
end

--------------------------------------------------------------------------
-- blocksMovement(o) -> true if the OBJECT ITSELF carries a solidity/collision flag
-- (`solid` / `solidtrans` / `collideN` / `collideW`). Per-OBJECT, never per-square: a
-- square pools the flags of everything standing on it, which is how the engine-shed
-- DOORWAY (rail floor + the building's collide) used to read as a railcar wall.
-- `props:has(IsoFlagType.x)` is the proven-safe read -- `PropertyContainer:Is` throws on
-- an object in this B42 build (see the HARD_USE_COLLIDE block below).
--------------------------------------------------------------------------
local function blocksMovement(o)
    -- Our own cab locker rides on the seat tile, i.e. permanently inside the габарит.
    -- Its sprite is a rail FLOOR tile and carries no blocking flag, so this guard is
    -- belt and braces -- but the failure it prevents is the loco hard-stopping against
    -- its own storage, which would read as a phantom railcar and be very hard to place.
    -- Identity, not a modData read: this runs per object per swept square per tick, and
    -- IsoObject.getModData() allocates the table when there isn't one.
    if RR.CabLocker and RR.CabLocker.isOurs(o) then return false end

    local blocks = false
    pcall(function()
        local pr = o and o:getProperties()
        if not pr then return end
        blocks = pr:has(IsoFlagType.solid) or pr:has(IsoFlagType.solidtrans)
              or pr:has(IsoFlagType.collideN) or pr:has(IsoFlagType.collideW)
    end)
    return blocks
end

--------------------------------------------------------------------------
-- railcarOn(sq) -> true if ROLLING STOCK (a vanilla parked railcar / another loco) stands
-- on this square. This is now the ONLY source of the HARD class (owner 2026-07-29: the loco
-- flattens everything except rolling stock), so it is deliberately a NAMED, narrow test
-- rather than the old "solid and we don't recognise it" catch-all.
--   * a BLOCKING object whose own sprite is `industry_railroad_*` -- vanilla's metal railcar
--     walls/bodies. The running rails and switches of the same tileset are FLOOR sprites
--     (solidfloor only, no solid/solidtrans/collide), so the track the loco rides on never
--     matches: blocksMovement is what separates them, not the sprite name.
--   * a BLOCKING object whose sprite is in RAILCAR_SPRITES (a wooden boxcar body is
--     `carpentry_01_16`, a sprite that is an ordinary wall elsewhere) AND the square also
--     carries a rail sprite -- so a wooden HOUSE beside the right-of-way is still flattened
--     while a boxcar standing on the yard track still stops the loco.
--------------------------------------------------------------------------
local function railcarOn(sq)
    local hit = false
    pcall(function()
        local objs = sq and sq:getObjects()
        if not objs then return end
        local prefixes = Sweep.RAILCAR_PREFIXES or {}
        local exact    = Sweep.RAILCAR_SPRITES or {}
        local onRail   = nil                     -- lazily resolved (one extra pass, only if needed)
        for oi = 0, objs:size() - 1 do
            local o  = objs:get(oi)
            local sp = o and o:getSprite()
            local nm = sp and sp:getName()
            if nm and blocksMovement(o) then
                for pi = 1, #prefixes do
                    local p = prefixes[pi]
                    if string.sub(nm, 1, #p) == p then hit = true; return end
                end
                if exact[nm] then
                    if onRail == nil then onRail = hasRailSprite(sq) end
                    if onRail then hit = true; return end
                end
            end
        end
    end)
    return hit
end

--------------------------------------------------------------------------
-- flattenOn(sq) -> the object to REMOVE on a square that blocks but has no vanilla break
-- path -- a barrel, a crate, a bin, a lamp post, a map wall. The counterpart to the
-- inverted policy (RR.Obstacle.SOLID_IS_HARD = false): classify() already calls such a
-- square SMASHABLE, but effect().destroy needs something to destroy, and without a target
-- the loco would silently PHASE through it instead of flattening it.
-- Only ever called for a square that is solid, carries no typed smashable (thumpable/
-- window/door/tree/HitByCar/fence/concrete -- those have their own, better break paths) and
-- is NOT rolling stock. Picks the object that actually carries the blocking flag, so a
-- decorative sprite sharing the tile is left alone; IGNORE_PREFIXES scenery (boulders) and
-- railcar sprites are skipped, and a floor never qualifies (it carries `solidfloor`, which
-- blocksMovement does not read). nil => nothing to flatten and
-- the loco keeps rolling (the square's solidity came from something we refuse to touch).
--------------------------------------------------------------------------
local function flattenOn(sq)
    if Sweep.SMASH_UNKNOWN == false then return nil end
    local out
    pcall(function()
        local objs = sq and sq:getObjects()
        if not objs then return end
        local exact = Sweep.RAILCAR_SPRITES or {}
        for oi = 0, objs:size() - 1 do
            local o  = objs:get(oi)
            local sp = o and o:getSprite()
            local nm = sp and sp:getName()
            -- No floor test is needed (and B42 has no `IsoFloor` class to instanceof against):
            -- a floor carries `solidfloor`, which blocksMovement does not read, so the tile the
            -- loco stands on can never be picked as the thing to remove.
            if nm and not spriteIgnored(nm) and not exact[nm]
                    and string.sub(nm, 1, 17) ~= "industry_railroad"
                    and blocksMovement(o) then
                out = o; return
            end
        end
    end)
    return out
end

--------------------------------------------------------------------------
-- Classify the square at world (x,y,z) and return
--   class, solid, sq, smashObj, smashKind, solidStrong, solidTrans
-- via the pure policy. Fills `solid` (HARD tile) AND scans getObjects() for a smashable
-- object (STEP 3). Precedence lives in RR.Obstacle.classify: a destroyable thing
-- (thumpable/window/hitByCar) is SMASHABLE even when the square also reads solid (a
-- fence sets collideN/W), so a fence is smashed, never HARD-stopped.
--   solidStrong = sq:isSolid()      (flag `solid`      -- walls, big bodies)
--   solidTrans  = sq:isSolidTrans() (flag `solidtrans` -- thin on-tile barriers: a
--                                     concrete block, a buffer stop)
-- The HARD scan uses the split to stand off far from a big overhanging body (railcar)
-- but stop right at a small on-tile barrier -- see Sweep.update.
--------------------------------------------------------------------------
local function classAt(x, y, z, ctx)
    Sweep.stats.probes = Sweep.stats.probes + 1
    local gx, gy = math.floor(x), math.floor(y)
    local gz = math.floor((z or 0) + 0.5)
    if gz < 0 then gz = 0 end
    local mk = nil
    if Sweep.CLEAR_MEMO then
        mk = memoKey(gx, gy, gz)
        local t = clearMemo[mk]
        if t and sweepN - t <= (Sweep.CLEAR_TTL or 30) then
            Sweep.stats.memoHits = Sweep.stats.memoHits + 1
            return RR.Obstacle.CLASS.NEGLIGIBLE, false, nil, nil, nil, false, false
        end
    end
    local cell = getCell()
    if not cell then return nil end
    local sq
    pcall(function() sq = cell:getGridSquare(gx, gy, gz) end)
    if not sq then return nil end

    local solidStrong, solidTrans = false, false
    pcall(function() solidStrong = sq:isSolid() end)
    pcall(function() solidTrans  = sq:isSolidTrans() end)
    -- Movement-collision flags -- the SAME ones a walking character stops on. A vanilla
    -- METAL railcar wall (industry_railroad_05_8/25 = WallW/WallN) sets `collide*` but NOT
    -- `solidtrans`, so the old solid/solidtrans-only test phased the loco straight through it
    -- (only a boxcar's carpentry wall, which does set solidtrans, stopped it). Reading the
    -- collide flags makes the loco stop wherever a pedestrian would. (Fences/concrete carry
    -- collide too, but classify precedence sends those to SMASHABLE/BARRIER first.)
    -- B42 IsoFlagType has ONLY collideN and collideW (walls live on a tile's N/W edges; a
    -- south/east wall belongs to the next tile over). There is NO collideS / collideE.
    -- OFF by default (Sweep.HARD_USE_COLLIDE) -- building/shed walls carry collide and would stop
    -- the loco at the depot shed doorway. When ON, only a RAILCAR wall (industry_railroad_* sprite)
    -- counts, so it stops at metal railcars but never at a building.
    local collide = false
    if Sweep.HARD_USE_COLLIDE then
        pcall(function()
            collide = sq:has(IsoFlagType.collideN) or sq:has(IsoFlagType.collideW)
        end)
        if collide then
            -- WHOSE collide flag is it? The square-level test ("any industry_railroad sprite
            -- here?") was WRONG at exactly one place, and it is the place the loco lives: the
            -- ENGINE SHED DOORWAY. The rails run INTO the shed, so a gate square carries BOTH
            -- the railroad FLOOR sprite (rail = true) AND the building's collide flag -- the
            -- restriction that was supposed to exclude buildings passed them straight through,
            -- and the loco stopped dead in its own doorway (owner in-game, twice).
            -- So attribute the flag to an OBJECT: the collide must be carried by the railroad
            -- sprite ITSELF (a metal railcar wall, industry_railroad_05_8/25 = WallW/WallN),
            -- not merely share a square with one. A rail floor carries no collide, so the
            -- doorway now reads clear while a railcar still stops the loco.
            -- `props:has(IsoFlagType.x)` is the proven-safe read (the fence branch below uses
            -- it); `PropertyContainer:Is` throws on an object in this B42 build -- don't.
            local rail = false
            pcall(function()
                local objs = sq:getObjects()
                if objs then
                    for oi = 0, objs:size() - 1 do
                        local o = objs:get(oi)
                        local sp = o and o:getSprite()
                        local nm = sp and sp:getName()
                        if nm and string.sub(nm, 1, 17) == "industry_railroad" then
                            if Sweep.HARD_COLLIDE_PER_OBJECT == false then
                                rail = true; break              -- legacy square-level test
                            end
                            local pr = o:getProperties()
                            if pr and (pr:has(IsoFlagType.collideN) or pr:has(IsoFlagType.collideW)) then
                                rail = true; break
                            end
                        end
                    end
                end
            end)
            collide = rail
        end
    end
    local solid = solidStrong or solidTrans or collide

    local smashObj, smashKind = smashableOn(sq)

    -- Ignore stone boulders (any IGNORE_PREFIXES scenery): if the square is solid ONLY because
    -- such a prop set solidtrans/collide (no strong `solid` wall, nothing smashable), drop the
    -- soft solidity so it classifies NEGLIGIBLE and the loco phases through it. A real `solid`
    -- wall on the same tile is untouched (solidStrong stays), so this only clears roadside rock.
    if Sweep.IGNORE_BOULDERS and solid and not solidStrong and not smashObj then
        if hasIgnoredSprite(sq) then
            solidTrans, collide = false, false
            solid = solidStrong          -- false here; the boulder no longer reads as HARD
        end
    end

    -- ROLLING STOCK is the only HARD thing left (owner 2026-07-29). Everything else that
    -- blocks is flattened -- but effect().destroy needs a TARGET, and a barrel/crate/bin/
    -- lamp post/map wall has no typed break path, so pick the blocking object itself.
    -- Suppressed on a railcar square: a railcar's own walls carry the blocking flag and
    -- would otherwise be handed over as a flatten target, which would make classify()
    -- read the railcar as SMASHABLE (SMASHABLE outranks HARD) and dismantle it tile by tile.
    local railcar = railcarOn(sq)
    if solid and not smashObj and not railcar then
        local fo = flattenOn(sq)
        if fo then smashObj, smashKind = fo, "flatten" end
    end

    local info = {
        solid     = solid,
        railcar   = railcar or nil,                                             -- the ONLY HARD hint
        thumpable = (smashKind == "thumpable" or smashKind == "door") or nil,
        window    = (smashKind == "window") or nil,
        hitByCar  = (smashKind == "hitByCar" or smashKind == "fence") or nil,  -- both = removal path
        tree      = (smashKind == "tree") or nil,                               -- IsoTree: felled
        barrier   = (smashKind == "barrier") or nil,                            -- concrete block
    }
    local cls = RR.Obstacle.classify(info)
    -- nothing here at all: remembered (see the memo's header) -- a gate is smashable, never this
    if mk and cls == RR.Obstacle.CLASS.NEGLIGIBLE and not solid and not smashObj and not railcar then
        if clearN >= (Sweep.CLEAR_MAX or 4096) then clearMemo, clearN = {}, 0 end
        if clearMemo[mk] == nil then clearN = clearN + 1 end
        clearMemo[mk] = sweepN
        Sweep.stats.memoPuts = Sweep.stats.memoPuts + 1
    end

    -- A GATE SHE IS ENTITLED TO DRIVE THROUGH IS NOT AN OBSTACLE (2026-09-23). Applied
    -- ONLY to a SMASHABLE and only when the caller handed over a context: a railcar or a
    -- concrete block standing beside a gate keeps its own class, and the far HARD scan
    -- passes no ctx at all, so the standoff is untouched. The decision itself is the pure
    -- module's (RR_Obstacle.gatePassable) -- this half only reads the world.
    if ctx and cls == RR.Obstacle.CLASS.SMASHABLE then
        local pass, blocked = gateSpares(x, y, z, ctx)
        if pass then
            Sweep.stats.gatePass = Sweep.stats.gatePass + 1
            return RR.Obstacle.CLASS.NEGLIGIBLE, false, sq, nil, nil, false, false
        elseif blocked then
            Sweep.stats.gateBlock = Sweep.stats.gateBlock + 1
        end
    end

    return cls, solid, sq, smashObj, smashKind, solidStrong, (solidTrans or collide)
end

--------------------------------------------------------------------------
-- oneShot(rec, name, sq, x, y): a collision one-shot, heard. On the world FREE emitter at the
-- square / point struck (RR_Sound.oneShotAt) -- the vanilla bank clips this file plays
-- ("BreakObject", "VehicleHitObject", the VehicleCrash tiers) are SILENT from the animal's
-- own emitter, which is where every call here used to go (owner, 2026-09-17: the concrete
-- block punched through without a sound while the same evening's buffer strike, moved to the
-- free emitter, was heard). The old call stays as the fallback for a tree without RR_Sound.
--------------------------------------------------------------------------
local function oneShot(rec, name, sq, x, y)
    if Sweep.SOUND == false or not name or name == "" then return end
    if RR.Sound and RR.Sound.oneShotAt then
        local sx, sy, sz = x, y, nil
        if sq and not sx then
            pcall(function() sx, sy, sz = sq:getX() + 0.5, sq:getY() + 0.5, sq:getZ() end)
        end
        RR.Sound.oneShotAt(rec, name, nil, sx, sy, sz)
        return
    end
    pcall(function() rec.animal:getEmitter():playSound(name) end)
end

--------------------------------------------------------------------------
-- applySmash(obj, kind, sq, rec, absSpeed, smashed) -- destroy a SMASHABLE via the
-- engine-native call for its type. `smashed` is a per-tick list used to DEDUP: the sweep
-- takes several sub-probes per tick, and a destroyed thumpable/door leaves getObjects()
-- immediately (synchronous destroy) but a smashed WINDOW keeps its object (sprite swap
-- only) -- so we skip anything we already hit this tick. Every engine call is pcall'd so
-- a mid-tick removal (object already gone) never throws out of the sweep. Returns true if
-- it actually smashed something new (so the caller counts the strike).
--------------------------------------------------------------------------
local function applySmash(obj, kind, sq, rec, absSpeed, smashed)
    if not (obj and kind) then return false end
    for i = 1, #smashed do
        if smashed[i] == obj then return false end   -- already smashed this tick
    end
    smashed[#smashed + 1] = obj

    if kind == "thumpable" then
        -- Speed-scaled Damage, floored high enough to flatten any thumpable (default
        -- health tops out at ~2000 for a metal wall) at any V >= V_MIN -- a 112 t loco
        -- does not bounce off a fence. Then animalHit for the free break sound + event +
        -- destroy (it sees health<=0 and finishes the job). getHealth<=0 -> destroy is
        -- the belt-and-braces fallback if animalHit is a no-op for some object.
        local amt = 2500 + 500 * (absSpeed or 0)
        pcall(function() obj:Damage(amt) end)
        pcall(function() obj:animalHit(rec.animal) end)
        pcall(function() if obj:getHealth() <= 0 then obj:destroy() end end)
    elseif kind == "door" then
        -- IsoDoor has no Damage(float) in B42 -- destroy() drops plank/hinge/doorknob
        -- debris and removes itself. Speed gate already applied by effect() (creep=stop).
        pcall(function() obj:destroy() end)
    elseif kind == "window" then
        pcall(function() obj:smashWindow() end)   -- internally guarded by !destroyed
    elseif kind == "tree" then
        -- IsoTree.toppleTree(owner) IS the vanilla felling call (IsoTree.java:651): it removes
        -- the tree from the square, plays "FallingTree" off the owner's emitter, drops the log/
        -- branch/twig yield and recalcs the square + LOS. Passing our loco as `owner` is what
        -- gives the sound a position (the no-arg overload is silent). SP/host only by its own
        -- `!GameClient.client` guard -- same limitation as the rest of the sweep.
        -- NOT obj:Damage(): IsoTree.Damage only subtracts amount*0.05 and would need the tree's
        -- exact health to fell it in one strike (that is why a CAR never fells one).
        local done = false
        pcall(function() obj:toppleTree(rec.animal); done = true end)
        if not done then pcall(function() obj:toppleTree(); done = true end)  end
        if not done then pcall(function() sq:transmitRemoveItemFromSquare(obj) end) end
    elseif kind == "hitByCar" then
        -- Reproduce IsoObject.HitByVehicle without a BaseVehicle to hand it:
        --   1) the vanilla crush ONE-SHOT ("VehicleHitObject"), played off the loco's own
        --      emitter (positioned at the loco, always valid);
        --   2) swap the prop to its DamagedSprite if the sprite defines one -- a run-over
        --      cone becomes its flat crushed FloorOverlay, which carries NO HitByCar and
        --      is not solid, so it is inert and never re-triggers (self-dedup, no reliance
        --      on the per-tick `==` list); otherwise remove it outright.
        -- (No setDamage: IsoObject.setDamage wants a Java `short` and Kahlua refuses to
        -- narrow a Lua number to it -- "expected argument of type short, got Double" -- so
        -- the call throws and spams the console. The counter is moot here anyway.)
        oneShot(rec, "VehicleHitObject", sq)
        local dmgName
        pcall(function()
            local pr = obj:getSprite() and obj:getSprite():getProperties()
            if pr then dmgName = pr:get("DamagedSprite") end   -- get(String): safe overload
        end)
        if dmgName and dmgName ~= "" then
            pcall(function()
                local ns = getSprite(dmgName)
                if ns then obj:setSprite(ns) end
                sq:RecalcProperties()
            end)
        else
            pcall(function() sq:transmitRemoveItemFromSquare(obj) end)
        end
    elseif kind == "fence" then
        -- A `fencing_*` barrier. Use the VANILLA fence-break where the tile is registered
        -- (proper dented/debris sprite + break sound + dropped items), else flatten it.
        -- dir mirrors DebugContextMenu.OnBreakFence (collide flags + which side we hit from).
        local dir = IsoDirections.N
        pcall(function()
            local props = obj:getProperties()
            local ox, oy = sq:getX(), sq:getY()
            local lx, ly = rec.animal:getX(), rec.animal:getY()
            if props:has(IsoFlagType.collideN) then
                dir = (ly >= oy) and IsoDirections.N or IsoDirections.S
            else
                dir = (lx >= ox) and IsoDirections.W or IsoDirections.E
            end
        end)
        local done = false
        -- Registered BREAKABLE fence (wood etc.): destroyFence -> debris + break sound + items.
        pcall(function()
            if BrokenFences.getInstance():isBreakableObject(obj) then
                obj:destroyFence(dir); done = true
            end
        end)
        -- Registered BENDABLE fence (chain-link): collapse it in one loco pass.
        if not done then pcall(function()
            if BentFences.getInstance():isBendableFence(obj) then
                BentFences.getInstance():smashFence(obj, dir); done = true
            end
        end) end
        -- Unregistered barrier (e.g. Military Barrier fencing_01_96 -- no vanilla dented/debris
        -- sprite exists): a 112 t loco flattens it -> break sound + remove.
        if not done then
            oneShot(rec, "BreakObject", sq)
            pcall(function() sq:transmitRemoveItemFromSquare(obj) end)
        end
    elseif kind == "barrier" then
        -- Concrete road block (StopCar/Stone): no vanilla destroy path -> a loco punches it
        -- through. Heavy break one-shot + remove. (Condition damage is applied by the caller
        -- from RR.Obstacle.impactDamage(BARRIER, speed).)
        oneShot(rec, "BreakObject", sq)
        pcall(function() sq:transmitRemoveItemFromSquare(obj) end)
    elseif kind == "flatten" then
        -- The CATCH-ALL (owner 2026-07-29): a thing that blocks and has no vanilla break path
        -- of any kind -- a barrel, a crate, a bin, a lamp post, a map wall. There is nothing to
        -- call, so the loco simply takes it away: break one-shot + remove + recalc the square
        -- and its neighbours (a wall's collide flags live on the tile edges, so the neighbours
        -- must be recalculated too or the loco keeps stopping on a wall that is already gone).
        -- Same removal the unregistered-fence branch above uses, which is proven in-game.
        oneShot(rec, "BreakObject", sq)
        pcall(function() sq:transmitRemoveItemFromSquare(obj) end)
        pcall(function() sq:RecalcAllWithNeighbours(true) end)
    end
    return true
end

--------------------------------------------------------------------------
-- applyVehicleImpact(car, action, rec, p, sx, sy, absV) -> (car, side)
-- STEP 4. Clear a car off the rails ("shove") or crush it + clear it ("wreck"). Returns the
-- (possibly NEW) vehicle so the caller can flag its id for dedup -- setSmashed replaces the
-- object with a fresh one when a smashed variant exists.
--   1) wreck only: swap to the smashed model -- car = car:setSmashed(side) (BaseVehicle:10693,
--      returns a NEW vehicle, or `this` unchanged for a script with no smashed variant -> then
--      the parts-kill fallback: setCondition(0) over every part, VehiclePart:858). No blood
--      overlay (owner: damage, not gore).
--   2) CLEAR the car off the rails: a LOFT-IMPULSE at the car centre (pure translation, no spin)
--      -- lateral (off the rails) + UP so the tires leave the ground and the lateral force can
--      actually throw it clear (a grounded car's grip fights a flat push). applyImpulseGeneric
--      (from, dirX,dirY,dirZ, s) maps dir to bullet (dirX, dirZ, dirY) -- bullet Y is UP -- so
--      the 6th arg is the vertical kick; it normalizes (dir)*strength internally.
--   (A deterministic teleport-slide was ruled out: `Transform` is not a Lua global and there is
--    no Lua-reachable BaseVehicle position setter -- the impulse is the only lever.)
-- Every engine call pcall'd; a car mid-teleport never throws out of the sweep.
--------------------------------------------------------------------------
-- Play a vanilla vehicle-crash one-shot off the loco emitter (nil/"" or SOUND=false => silent).
local function playVehSound(rec, name, sx, sy)
    oneShot(rec, name, nil, sx, sy)
end

-- Zombie-audible collision noise. Every crash foley above is FMOD playback, which the AI
-- cannot hear -- this is the WorldSoundManager event that actually makes zombies come and
-- look. Radius/tier live in the pure RR_SoundConfig.impactNoiseRadius; RR_Sound throttles.
-- Positioned at the CONTACT point (sx, sy), not at the loco, so they converge on the wreck.
local function impactNoise(rec, kind, absV, sx, sy, sz)
    if not (RR.Sound and RR.Sound.impactNoise) then return end
    pcall(function() RR.Sound.impactNoise(rec, kind, absV, sx, sy, sz) end)
end

-- smashedSkinRule(car) -> number | nil
-- What `SmashedCarDefinitions` tells setSmashed to do with the paint for THIS script (see the
-- KEEP_SKIN header): a number >= 0 is a deliberate remap into the smashed script's own skin list,
-- -1 means "carry the original index over", and nil means the table has no opinion -- either no
-- `skin` key (vanilla then silently lands on 0) or no entry at all (setSmashed returns the car
-- unchanged, so restoring the index is a harmless no-op). nil is the only case we repair.
-- Keyed by the module-qualified script name, which is the same key setSmashed itself uses
-- (BaseVehicle.java:10704), so we cannot disagree with vanilla about which entry applies.
local function smashedSkinRule(car)
    local rule
    pcall(function()
        local defs = SmashedCarDefinitions
        local cars = defs and defs.cars
        local entry = cars and cars[car:getScriptName()]
        rule = entry and entry.skin
    end)
    return rule
end

-- captureCarState(car) -> table | nil
-- What setSmashed throws away (see KEEP_CONTENTS): per part id, its container's items, its
-- door's lock/open/broken flags and its fluid amount, plus the alarm and previouslyEntered.
-- Items are held as Java objects; AddItem on the new container takes them out of the old one
-- (ItemContainer.java:474-476).
local function captureCarState(car)
    local st = { parts = {} }
    local ok = pcall(function()
        st.alarmed = car:isAlarmed()
        st.entered = car:isPreviouslyEntered()
        for i = 0, (car:getPartCount() or 0) - 1 do
            local part = car:getPartByIndex(i)
            local id = part and part:getId()
            if id then
                local ps = {}
                local cont = part:getItemContainer()
                if cont then
                    local list, items = {}, cont:getItems()
                    for k = 0, items:size() - 1 do list[#list + 1] = items:get(k) end
                    ps.items = list
                end
                local door = part:getDoor()
                if door then
                    ps.door = { locked = door:isLocked(), open = door:isOpen(), broken = door:isLockBroken() }
                end
                if (part:getContainerCapacity() or 0) > 0 and not cont then
                    ps.fluid = part:getContainerContentAmount()
                end
                st.parts[id] = ps
            end
        end
    end)
    return ok and st or nil
end

-- usableContainer(part) -> ItemContainer | nil: a part container the player can open on the
-- wreck -- a part that takes an item (a glove box, a trunk lid) is only usable while that item
-- is installed.
local function usableContainer(part)
    local cont = part and part:getItemContainer()
    if not cont then return nil end
    local types = part:getItemType()
    if types and not types:isEmpty() and part:getInventoryItem() == nil then return nil end
    return cont
end

-- restoreCarState(car, st): put the snapshot back on the (new) vehicle by part id. Every
-- container the snapshot knew is emptied of vanilla's fresh roll and marked explored, so the
-- distribution never fills it again.
local function restoreCarState(car, st)
    if not (car and st) then return end
    pcall(function()
        car:setAlarmed(st.alarmed and true or false)
        car:setPreviouslyEntered(st.entered and true or false)
    end)
    local homeless = {}
    for id, ps in pairs(st.parts) do
        local part
        pcall(function() part = car:getPartById(id) end)
        if part and ps.door then
            pcall(function()
                local door = part:getDoor()
                if door then
                    door:setLocked(ps.door.locked)
                    door:setOpen(ps.door.open)
                    door:setLockBroken(ps.door.broken)
                end
            end)
        end
        if part and ps.fluid then
            pcall(function() part:setContainerContentAmount(ps.fluid) end)
        end
        if ps.items then
            local cont
            pcall(function()
                cont = part and part:getItemContainer()
                if cont then cont:removeAllItems(); cont:setExplored(true) end
            end)
            local dest
            pcall(function() dest = usableContainer(part) end)
            for _, it in ipairs(ps.items) do
                if dest then pcall(function() dest:AddItem(it) end)
                else homeless[#homeless + 1] = it end
            end
        end
    end
    if #homeless > 0 then
        local dest
        pcall(function()
            dest = usableContainer(car:getPartById("TruckBed"))   -- the trunk's container part
            if not dest then
                for i = 0, car:getPartCount() - 1 do
                    dest = usableContainer(car:getPartByIndex(i))
                    if dest then break end
                end
            end
        end)
        if dest then
            for _, it in ipairs(homeless) do pcall(function() dest:AddItem(it) end) end
        end
    end
end

local function applyVehicleImpact(car, action, rec, p, sx, sy, absV, latSign)
    if not car then return car, nil end
    -- Impact sound tiered by SPEED (the visual is always a wreck now, but a slow touch should
    -- still sound light): VehicleCrash1 (touch) < V_MIN, VehicleCrash2 (shove) < V_WRECK, else heavy.
    do
        local T = RR.Obstacle.THRESH or {}
        local snd = Sweep.SOUND_WRECK
        if absV < (T.V_WRECK or 4.0) then snd = Sweep.SOUND_SHOVE end
        if absV < (T.V_MIN or 1.0)  then snd = Sweep.SOUND_TOUCH end
        playVehSound(rec, snd, sx, sy)
        -- ...and if she actually WROTE THE CAR OFF, the metal-debris collapse on top --
        -- the same layer a derailment plays, out of the same definition (owner,
        -- 2026-08-23: a car going under 110 t had no sound of being destroyed, only a
        -- crash clip that reads as a shunt). Gated on `action`, not on speed: "wreck"
        -- is the branch that calls setSmashed, so the noise and the wreckage cannot
        -- disagree. Muted with the rest of the debug foley by Sweep.SOUND.
        if action == "wreck" and Sweep.SOUND ~= false and RR.Sound and RR.Sound.wreckDebris then
            pcall(RR.Sound.wreckDebris, rec, sx, sy)
        end
    end
    -- ...and the zombie-audible half: a one-shot world noise AT THE CAR. Deliberately not
    -- gated on Sweep.SOUND -- that flag mutes debug foley, but who hears a wreck is
    -- gameplay, not audio.
    impactNoise(rec, "vehicle", absV, sx, sy, p and p.z)
    local rx, ry = -(p.dirY or 0), (p.dirX or 0)          -- loco pose RIGHT (lateral off-rails)
    local rl = math.sqrt(rx * rx + ry * ry)
    if rl > 1e-6 then rx, ry = rx / rl, ry / rl else rx, ry = 1, 0 end
    if latSign and latSign < 0 then rx, ry = -rx, -ry end   -- a car under the LEFT half goes left
    local mux, muy = (p.dirX or 0), (p.dirY or 0)         -- forward pose (travel + hit-side)
    local ml = math.sqrt(mux * mux + muy * muy)
    if ml > 1e-6 then mux, muy = mux / ml, muy / ml else mux, muy = 0, 0 end

    local function throw(theCar, factor, up, fwd)
        local mass = 1000
        pcall(function() mass = theCar:getFudgedMass() end)
        pcall(function() theCar:setPhysicsActive(true) end)
        local dv = absV * (factor or 1.0)
        local floor = Sweep.CLEAR_DV_MIN or 0     -- min throw so a SLOW touch still clears the car
        if dv < floor then dv = floor end
        local cap = Sweep.CLEAR_DV_MAX or 250
        if dv > cap then dv = cap end
        -- LIGHT / WHEELLESS hull (a BURNT остов: mass ~500 + crawlThroughWheel = no wheels). The
        -- loft+flip is meant to beat a grounded car's TIRE GRIP -- but a wheelless hull has none,
        -- so the same impulse just launches it into a long floaty tumble that never clears the
        -- rails (owner in-game). It has no grip to fight, so a plain HORIZONTAL shove at the
        -- CENTRE slides it straight off -- kill the loft + flip for it. (LIGHT_MASS sits between
        -- burnt ~500 and normal ~800.)
        local isLight = mass < (Sweep.LIGHT_MASS or 650)
        local eUp    = isLight and 0 or (up or 0)
        local eFlipH = isLight and 0 or ((Sweep.FLIP ~= false) and (Sweep.FLIP_HEIGHT or 1.0) or 0)
        local strength = mass * dv
        local cx, cy, cz = sx, sy, (p.z or 0)
        pcall(function() cx = theCar:getX(); cy = theCar:getY(); cz = theCar:getZ() end)
        -- Horizontal push = lateral (right, off the rails) + FORWARD along the loco's travel
        -- (fwd fraction), so the car is carried DIAGONALLY -- swept aside AND dragged ahead,
        -- not purely sideways. applyImpulseGeneric normalizes (dir)*strength internally.
        local hx = rx + mux * (fwd or 0)
        local hy = ry + muy * (fwd or 0)
        -- Apply the push eFlipH above the car centre -> moment arm -> roll torque -> flip (0 for
        -- a light hull => pure translation, no tumble).
        pcall(function() theCar:applyImpulseGeneric(cx, cy, cz + eFlipH, hx, hy, eUp, strength) end)
        -- Register for the adaptive re-push (helps a stuck/burnt car; a moving car self-drops).
        -- Store the SAME horizontal dir so the re-push carries the forward drag too.
        if (Sweep.PUSH_TICKS or 0) > 0 then
            Sweep.pushes[#Sweep.pushes + 1] =
                { car = theCar, dirX = hx, dirY = hy, dv = dv, n = Sweep.PUSH_TICKS, lastX = cx, lastY = cy }
        end
    end

    local side = carHitSide(car, mux, muy)

    if action == "wreck" then
        -- Remember the pre-hit paint. A car's colour = base SKIN (livery texture) + an HSB TINT
        -- (colorHue/Saturation/Value, applied at BaseVehicle.java:1122). setSmashed builds a fresh
        -- vehicle: it maps the SKIN through SmashedCarDefinitions and copies the TINT from nothing.
        -- So the tint is always ours to restore, and the skin is ours ONLY where that table has no
        -- opinion -- otherwise we would overwrite vanilla's remap with an index meant for the
        -- ORIGINAL script's skin list, which is what turned a fire truck into a green ranger.
        local origSkin, oh, os_, ov
        if Sweep.KEEP_SKIN ~= false then
            if smashedSkinRule(car) == nil then
                pcall(function() origSkin = car:getSkinIndex() end)
            end
            pcall(function() oh = car:getColorHue(); os_ = car:getColorSaturation(); ov = car:getColorValue() end)
        end
        local state = (Sweep.KEEP_CONTENTS ~= false) and captureCarState(car) or nil
        local newCar = car
        pcall(function() newCar = car:setSmashed(side) or car end)
        local replaced = (newCar ~= nil and newCar ~= car)
        if replaced and state then restoreCarState(newCar, state) end
        if not replaced then
            pcall(function()                                -- no smashed variant: kill the parts
                local n = car:getPartCount() or 0
                for i = 0, n - 1 do
                    local part = car:getPartByIndex(i)
                    if part then pcall(function() part:setCondition(0) end) end
                end
            end)
        end
        car = newCar or car
        -- Re-apply the original livery + HSB tint so the crumpled model keeps its pre-hit colour.
        -- origSkin is nil whenever SmashedCarDefinitions had an opinion about the skin -- vanilla's
        -- choice then stands untouched, which is the whole fire-truck fix.
        if Sweep.KEEP_SKIN ~= false then
            if origSkin ~= nil then pcall(function() car:setSkinIndex(origSkin); car:updateSkin() end) end
            if oh ~= nil and os_ ~= nil and ov ~= nil then
                pcall(function() car:setColorHSV(oh, os_, ov) end)   -- vanilla-proven (FenrisScenario)
            end
        end
        throw(car, Sweep.WRECK_FACTOR or 80.0, Sweep.WRECK_UP or 0.4, Sweep.WRECK_FWD or 0.6)
    else
        throw(car, Sweep.SHOVE_FACTOR or 80.0, Sweep.SHOVE_UP or 0.3, Sweep.SHOVE_FWD or 0.5)
    end
    return car, side
end

--------------------------------------------------------------------------
-- Debug: list every object's sprite name on a square, e.g.
-- "industry_railroad_05_45 carpentry_01_16". Lets us see how far a large object
-- (a railcar) reaches toward the loco during the approach. (Per-object solidity is
-- intentionally NOT queried here: PropertyContainer:Is on an object throws in this
-- B42 build, and even a pcall-caught throw spams the console every tick.)
--------------------------------------------------------------------------
local function spriteReport(sq)
    local out = ""
    pcall(function()
        local objs = sq and sq:getObjects()
        if objs then
            for oi = 0, objs:size() - 1 do
                local o = objs:get(oi)
                local sp = o and o:getSprite()
                local nm = sp and sp:getName()
                if nm then out = out .. nm .. " " end
            end
        end
    end)
    return out
end

--------------------------------------------------------------------------
-- update(rec, d0, d1, dt) -> { distance, stopped, dvFrac }
-- Sub-samples the leading edge from d0 (pre-step) to d1 (post-step), and at each sub-step
-- probes DENSELY across the full width (lats) at two reaches:
--   * NEAR reach (half + NEAR_MARGIN): on-tile obstacles. SMASHABLE -> destroyed, loco
--     keeps rolling, bleeding a small dvFrac (summed, capped at SMASH_DV_CAP); distance is
--     NOT clamped. HARD (solid/solidtrans) -> stop at the last-clear distance.
--   * FAR reach (half + STOP_MARGIN, `solid` only): a big overhanging body (railcar) ->
--     stop with the standoff so the loco does not bury into the sprite.
-- The first square that classifies to a STOP effect returns the last-clear distance and
-- stopped=true (no tunnelling). HARD wins over smash within a tick (a wall behind a fence
-- still stops the loco). Nothing hit -> d1 unchanged, stopped=false, dvFrac=0.
--------------------------------------------------------------------------
--------------------------------------------------------------------------
-- A CAR UNDER ANY UNIT OF THE TRAIN (owner, 2026-11-02: "the locomotive is standing on a car,
-- and its collision blocks the walkway"). The probe above looks only ahead of the LEADING
-- unit, and getVehicleContainer only answers on LOADED ground. A long train reversing puts
-- its leading car ~110 tiles from the driver, past the +-52-tile streamed window: the lead
-- rolled over the car on ground that did not exist yet (`found 0` over 1450 car-led ticks),
-- and when the trailing locomotive later rolled onto the same spot -- loaded by then, it is
-- where the player sits -- nothing looked, because only the lead is swept. The same window
-- also kills the throw for a car the lead DOES meet far out: a vehicle whose surrounding
-- chunks are not all loaded has its physics disabled (BaseVehicle.setPhysicsActive /
-- disableSimulationDueToLackOfSurroundingChunks), so the impulse lands on a static body
-- (the engine's own `applyImpulseGeneric! ... isActive: false, isStatic: true` lines).
-- So every UNDER_EVERY ticks while she moves, every loaded vehicle within the train's reach
-- is tested against every unit's hull (grown by UNDER_PAD across, for the car's own half
-- width) and treated exactly as a probe hit: same effect table, same impact, same latch,
-- the unit it is under pays. It is thrown AWAY from the centreline. Not 3D-specific.
-- The server has had its counterpart since 4b (RR_ServerCollision.carBodyHit).
-- Knobs: RR.ObstacleSweep.UNDER_TRAIN / .UNDER_EVERY / .UNDER_PAD.
--------------------------------------------------------------------------
Sweep.UNDER_TRAIN = true
Sweep.UNDER_EVERY = 3
Sweep.UNDER_PAD   = 1.0

local function eachCellVehicle(fn)
    local cell = getCell()
    if not cell then return end
    local ok, vehicles = pcall(cell.getVehicles, cell)
    if not ok or not vehicles then return end
    if vehicles.size and vehicles.get then
        local okN, n = pcall(vehicles.size, vehicles)
        if not okN then return end
        for i = 0, (n or 0) - 1 do
            local okV, v = pcall(vehicles.get, vehicles, i)
            if okV and v then fn(v) end
        end
        return
    end
    local okI, it = pcall(vehicles.iterator, vehicles)
    if okI and it then
        while true do
            local okH, has = pcall(it.hasNext, it)
            if not (okH and has) then break end
            local okV, v = pcall(it.next, it)
            if okV and v then fn(v) end
        end
    end
end

-- underTrain(rec, size, absV, seen, latch) -> number of cars hit this call
-- THE CELL'S VEHICLES ARE WALKED ONCE IN UNDER_REFRESH PASSES (2026-11-04, the per-frame toll), not on
-- every pass: the walk asked every vehicle in the loaded cell for its position, three pcalls each, every
-- third tick -- a town's car park, for the handful that can be anywhere near her. The walk keeps the
-- vehicles within UNDER_NEAR tiles of her reach (no car covers that in UNDER_REFRESH x UNDER_EVERY
-- ticks), and the passes between test only those, at their positions read afresh. A car she wrecks is
-- latched (HIT_TTL > a refresh), its new object too. Sweep.UNDER_REFRESH = 1 -> every pass walks the cell.
Sweep.UNDER_REFRESH = 10
Sweep.UNDER_NEAR    = 60
-- the cell's vehicle count: a vehicle streamed in or spawned since the last walk forces a new one
local function vehicleCount()
    local cell = getCell()
    local vs = cell and cell:getVehicles()
    return vs and vs:size() or -1
end
local function underTrain(rec, size, absV, seen, latch)
    if Sweep.UNDER_TRAIN == false then return 0 end
    local every = Sweep.UNDER_EVERY or 3
    rec._underTick = (rec._underTick or 0) + 1
    if rec._underTick < every then return 0 end
    rec._underTick = 0
    local hp = RR.Body.trainPose(rec, nil)
    if not hp then return 0 end
    local pad = Sweep.UNDER_PAD or 1.0
    local reach = (RR.Body.trainReach(rec, size) or 0) + pad + 3
    local r2 = reach * reach
    local n = RR.Body.trainUnits(rec)
    local st = Sweep.stats
    local hits = 0
    -- the watch list: rebuilt from the whole cell every UNDER_REFRESH passes
    rec._underPass = (rec._underPass or 0) + 1
    local watch = rec._underCars
    local okC, nVeh = pcall(vehicleCount)
    if not okC then nVeh = -1 end
    if not watch or rec._underPass >= (Sweep.UNDER_REFRESH or 10) or nVeh ~= rec._underN then
        rec._underPass = 0
        rec._underN = nVeh
        watch = watch or {}
        for k = #watch, 1, -1 do watch[k] = nil end
        local wide = reach + (Sweep.UNDER_NEAR or 60)
        local w2 = wide * wide
        eachCellVehicle(function(car)
            local okX, cx = pcall(car.getX, car)
            local okY, cy = pcall(car.getY, car)
            if not (okX and okY and cx and cy) then return end
            local dx, dy = cx - hp.x, cy - hp.y
            if dx * dx + dy * dy > w2 then return end
            local okN, nm = pcall(car.getScriptName, car)
            if okN and nm and string.sub(nm, 1, 3) == "rr_" then return end
            watch[#watch + 1] = car
        end)
        rec._underCars = watch
        st.underWalks = (st.underWalks or 0) + 1
    else
        st.underCached = (st.underCached or 0) + 1
    end
    for wi = 1, #watch do
      local car = watch[wi]
      if not seen(car) then
        local okX, cx = pcall(car.getX, car)          -- no closure per car (v1.0.1 rule)
        local okY, cy = pcall(car.getY, car)
        local dx, dy = 0, 0
        if okX and okY and cx and cy then dx, dy = cx - hp.x, cy - hp.y end
        if okX and okY and cx and cy and dx * dx + dy * dy <= r2 then
        for i = 1, n do
            local p = RR.Body.trainPose(rec, i)
            local g = RR.Body.trainGauge(rec, i, size)
            if p and g and RR.Body.containsBox(p, g.hl, (g.wh or g.wl) + pad, cx, cy) then
                local w = (cx - p.x) * (-(p.dirY or 0)) + (cy - p.y) * (p.dirX or 0)
                local eff = RR.Obstacle.effect(RR.Obstacle.CLASS.VEHICLE, absV)
                local action = (eff and eff.action == "shove") and "shove" or "wreck"
                local newCar, side = applyVehicleImpact(car, action, rec, p, cx, cy, absV, (w < 0) and -1 or 1)
                latch(car)
                if newCar and newCar ~= car then latch(newCar) end
                debit(rec, i, RR.Obstacle.impactDamage(RR.Obstacle.CLASS.VEHICLE, absV) or 0)
                st.vehUnder = (st.vehUnder or 0) + 1
                hits = hits + 1
                print(string.format(
                    "[Railroader] obstacle VEHICLE under the train #%d: action=%s side=%s v=%.2f m/s, under unit %d, car at %.1f,%.1f",
                    st.vehUnder, action, tostring(side), absV, i, cx, cy))
                break
            end
        end
        end
      end
    end
    return hits
end

function Sweep.update(rec, d0, d1, dt)
    local NO = { distance = d1, stopped = false, dvFrac = 0 }
    if not (Sweep.enabled and rec and rec.animal and rec.route
            and RR.Spline and RR.Body and RR.Obstacle) then
        return NO
    end

    local dd = (d1 or 0) - (d0 or 0)

    -- CALIBRATION: never stop; when the loco comes to REST with a solid tile close
    -- ahead of an end, print the ideal STOP_MARGIN once (re-armed once it moves again).
    if Sweep.calibrate then
        local moving = (dd > 1e-4 or dd < -1e-4)
        if moving then
            rec._calibDone = false
        elseif not rec._calibDone and rec.lastPose then
            local half = RR.Body.extents(sizeOf(rec)) * 0.5
            local p = rec.lastPose
            local fx, fy = p.dirX or 0, p.dirY or 0
            local function scanSolid(sx, sy, dx, dy)
                for k = 0, 24 do
                    local _, solid = classAt(sx + dx * k, sy + dy * k, p.z)
                    if solid then return k end
                end
                return nil
            end
            local kf = scanSolid(p.x + fx * half, p.y + fy * half, fx, fy)
            local kb = scanSolid(p.x - fx * half, p.y - fy * half, -fx, -fy)
            local best = kf
            if kb and (not best or kb < best) then best = kb end
            if best then
                rec._calibDone = true
                print(string.format(
                    "[Railroader] CALIBRATE: park here -> STOP_MARGIN = %d   (front end %s / rear end %s tiles to solid)",
                    best, tostring(kf), tostring(kb)))
            end
        end
        return NO
    end

    if dd > -1e-6 and dd < 1e-6 then return NO end      -- not moving: nothing to sweep
    sweepN = sweepN + 1                                  -- the clear memo's clock (one per moving sweep)

    local size    = sizeOf(rec)
    -- WHICH UNIT LEADS THIS MOVE (3.B-2): the head forward, the last car in reverse. From
    -- here on d0/d1 are the LEAD's mileage; `off` goes back onto every distance returned.
    local lead, off = Sweep.leadUnit(rec, dd)
    local g = RR.Body.trainGauge(rec, lead, size)
    d0, d1 = d0 - off, d1 - off
    local t0 = nowMs()
    local st = Sweep.stats
    st.ticks = st.ticks + 1
    Sweep._gateMemo = {}          -- gates open and shut: the per-tick memo starts empty
    local isHead = (lead == RR.Body.headIndex(rec))
    if not isHead then st.carTicks = st.carTicks + 1 end
    local hw, half, nearHalf, halfW
    if isHead then
        hw = rec.hw or RR.Body.halfWheelbase(size)
        -- half = collider footprint half-length (~7.8). The DRAWN body is ~1.5 tiles SHORTER per
        -- end (U overlay 2026-07-23: green footprint overhangs the model), so the near stop keys
        -- off half MINUS NOSE_TRIM to land the DRAWN nose at the obstacle; the far scan (railcar)
        -- keeps the full footprint, on which STOP_MARGIN was calibrated. (g.hl IS Body.extents/2;
        -- the live NOSE_TRIM / WIDTH_TRIM / LOCO_HALFW knobs keep their meaning for her.)
        half     = g.hl
        nearHalf = half - (Sweep.NOSE_TRIM or 0)
    else
        -- a car: its coupler face is the far edge, its end sill the near one, its own width
        -- the gauge -- RR_Consist's numbers, through the same RR_Body.trainGauge every sweep reads
        hw, half, nearHalf = g.hw, g.hl, g.hh
    end
    if nearHalf < 0 then nearHalf = 0 end
    local nearReach = nearHalf + (Sweep.NEAR_MARGIN or 0)   -- on-tile obstacles (smash + hard)
    local farReach  = half + (Sweep.STOP_MARGIN or 0)       -- big overhanging body (railcar), solid only
    local absV      = math.abs(rec.speed or (rec.drive and rec.drive.v) or 0)
    local smashed   = {}     -- objects smashed THIS tick (dedup across sub-probes)
    local dvAccum   = 0      -- total SMASHABLE speed-bleed this tick (capped below)
    -- VEHICLE dedup (Step 4). A car spans several tiles and lingers a few ticks after a hit,
    -- so without a latch we would re-shove/re-wreck the SAME car every sub-probe and every tick.
    -- Keyed by the car OBJECT (Kahlua == is reliable for the same Java vehicle -- the sub-probe
    -- dedup already relies on it), NOT by car:getId(): getId() returns vehicleId, which is -1
    -- until createPhysics() allocates it, so multiple fresh/pre-placed cars can ALL read -1 --
    -- the old id-keyed latch then flagged -1 on the first car and skipped every later car (loco
    -- drove through them, owner in-game 2026-07). Each entry carries a TTL (ticks) so the latch
    -- self-expires once the car has cleared; a wreck's NEW object is latched too.
    rec._hitCars = rec._hitCars or {}
    do                                        -- age the latch once per tick, drop expired
        local kept = {}
        for i = 1, #rec._hitCars do
            local e = rec._hitCars[i]
            e.ttl = (e.ttl or 0) - 1
            if e.ttl > 0 and e.car then kept[#kept + 1] = e end
        end
        rec._hitCars = kept
    end
    local function carSeen(car)
        for i = 1, #rec._hitCars do if rec._hitCars[i].car == car then return true end end
        return false
    end
    local function latchCar(car)
        if car and not carSeen(car) then
            rec._hitCars[#rec._hitCars + 1] = { car = car, ttl = Sweep.HIT_TTL or 40 }
        end
    end
    -- a car under ANY unit, wherever the lead could not see it (2026-11-02, above)
    underTrain(rec, size, absV, carSeen, latchCar)

    -- Lateral offsets covering the drawn HULL width at LAT_STEP resolution (габарit), so no
    -- on-track obstacle between the old 3 flanks is skipped. Includes the exact edges. Starts
    -- from the footprint half-width and subtracts WIDTH_TRIM per side so it keys to the DRAWN
    -- hull, not the mesh bbox (whose grab-irons/steps over-cover sideways -- see the CALIBRATION
    -- block; this stops the sweep smashing trackside fences / derailing on roadside boulders).
    -- LOCO_HALFW still hard-overrides. Floored so a bad trim can never collapse the gauge to 0.
    if isHead then
        halfW = Sweep.LOCO_HALFW or (g.wl - (Sweep.WIDTH_TRIM or 0))
    else
        halfW = g.wh
    end
    if halfW < 0.5 then halfW = 0.5 end
    -- Centre the band on the HULL centreline (anchor + LAT_BIAS), the same centreline the
    -- collider box and the crush footprint use -- otherwise the span is symmetric about a
    -- point that isn't the middle of the drawn loco, i.e. a gauge that is wider on one
    -- side than the other.
    local latC  = (RR.Body.LAT_BIAS or 0)
    local lats  = {}
    local ls    = Sweep.LAT_STEP or 0.5
    if ls < 0.1 then ls = 0.1 end
    local nlat  = math.floor(halfW / ls + 1e-6)
    for k = -nlat, nlat do lats[#lats + 1] = latC + k * ls end
    if (lats[#lats] - latC) < halfW - 1e-6 then           -- ensure the two edges are probed
        lats[#lats + 1] = latC + halfW
        lats[#lats + 1] = latC - halfW
    end

    -- Unit TRAVEL direction from this tick's motion. Robust: it always points the way
    -- the loco is actually going (so the leading edge is the end going INTO the
    -- obstacle), it is well-defined whenever the loco moves, and it never collapses to
    -- ~0 the way a facing/chord sign (s * pose.dirX) could on reverse or a degenerate
    -- pose -- which was letting the stop trip on the mid/trailing edge (loco half-in).
    local c0 = poseAt(rec, d0, hw)
    local c1 = poseAt(rec, d1, hw)
    local mvx, mvy = c1.x - c0.x, c1.y - c0.y
    local moveLen  = math.sqrt(mvx * mvx + mvy * mvy)
    if moveLen < 1e-6 then return NO end
    local mux, muy = mvx / moveLen, mvy / moveLen
    -- Signed route direction of travel this tick (+1 = increasing distance / forward).
    local travelSign = (dd > 0) and 1 or -1

    local nsteps = math.ceil(moveLen / SAMPLE_STEP)
    if nsteps < 1 then nsteps = 1 end

    -- Build the last-clear stop point + debug line, shared by the HARD standoff stop and
    -- the SMASHABLE creep-stop (a fence a crawling loco cannot get moving through).
    -- via = which scan fired ("near"/"far"/"creep") and flags = "solid"/"solidtrans" -- so a
    -- single railcar test tells us whether the FAR scan caught it (and on which flag).
    local function stopAt(prevD, cls, sx, sy, sq, via, flags, latUsed)
        local contact = prevD
        if dd > 0 and contact < d0 then contact = d0 end
        if dd < 0 and contact > d0 then contact = d0 end
        if Sweep.debug then
            rec._obsStopCd = (rec._obsStopCd or 0) - (dt or 0)   -- own throttle (not shared with PROBE)
            if rec._obsStopCd <= 0 then
                rec._obsStopCd = DBG_INTERVAL
                local cc = poseAt(rec, contact, hw)
                local gap = math.sqrt((sx - cc.x) ^ 2 + (sy - cc.y) ^ 2)
                print(string.format(
                    "[Railroader] obstacle STOP: class=%s via=%s flags=%s speed=%.2f | half=%.1f near=%.1f far=%.1f | centre(%.1f,%.1f) sample(%.1f,%.1f) gap=%.1f | sprites=[%s]",
                    tostring(cls), tostring(via or "?"), tostring(flags or "?"), rec.speed or 0,
                    half, Sweep.NEAR_MARGIN or 0, Sweep.STOP_MARGIN or 0,
                    cc.x, cc.y, sx, sy, gap, spriteReport(sq)))
            end
        end
        -- impactV/impactClass let the caller apply HARD condition damage + a derail roll ONCE
        -- per contact (RR_TrainEntity.onTick), using the speed AT impact (absV, pre-stop).
        -- impactVia/impactFlags/impactSprites/impactAt: ALWAYS-ON diagnostic (a stop is rare, so
        -- spriteReport here costs nothing) -- the caller logs them on a HARD impact / derail so a
        -- FALSE stop names its trigger (which scan, which flag, which sprite, which world tile)
        -- without turning on the per-tick Sweep.debug spam.
        -- Lateral offset of the trigger from the loco CENTRELINE (tiles, + = right of travel).
        -- Prefer the ACTUAL probe offset (latUsed, within +/-halfW) -- unambiguous. The geometric
        -- fallback (sample vs the contact-centre frame) is SKEWED on a curve, which is exactly
        -- what made a straight-projected probe read lat -3.7 at halfW 0.76. Tells an edge/roadside
        -- false-catch (|w| ~ halfW) from a genuine on-track block (|w| ~ 0).
        -- Reported in the HULL frame (probe offset minus the band's centre), so the
        -- invariant the log is read against stays |lat| <= halfW whatever LAT_BIAS is --
        -- same frame the RR_Body.toLocal fallback below measures in.
        local impW = latUsed and (latUsed - latC) or nil
        if impW == nil then
            pcall(function()
                local cc = poseAt(rec, contact, hw)
                local _, w = RR.Body.toLocal(cc, sx, sy)
                impW = w
            end)
        end
        local t1 = nowMs()
        if t0 and t1 then st.ms = st.ms + (t1 - t0) end
        return { distance = contact + off, stopped = true, dvFrac = 0, impactV = absV, impactClass = cls,
                 impactVia = via, impactFlags = flags, impactSprites = spriteReport(sq),
                 impactX = sx, impactY = sy, impactW = impW, impactHalfW = halfW,
                 impactUnit = lead }
    end

    -- Leading-edge probe base at `reach` ahead of the sub-step centre, FOLLOWING THE SPLINE
    -- (curve-aware) rather than a straight projection off the motion tangent. A straight ~7-tile
    -- (near) / ~15-tile (far) projection swings OFF the rails on a curve and trips on trackside
    -- structure -- the loco "упирается" short of the shed doorway (owner in-game 2026-07-25: tile
    -- with industry_bunker/fixtures read at lat -3.7 vs halfW 0.76). Sampling the route at
    -- d + sign*reach keeps the probe ON the rails; the lateral is perpendicular to the LOCAL rail
    -- tangent there, so the width sweep aligns with the track through the curve. pcall-guarded:
    -- if the ahead distance runs past a route end, fall back to the old straight projection.
    local function leadAt(d, reach)
        local okL, lp = pcall(poseAt, rec, d + travelSign * reach, hw)   -- no closure per probe line
        if not okL then lp = nil end
        if not lp then
            local c = poseAt(rec, d, hw)
            lp = { x = c.x + mux * reach, y = c.y + muy * reach, z = c.z, dirX = mux, dirY = muy }
        end
        local lrx, lry = -(lp.dirY or 0), (lp.dirX or 0)
        local ln = math.sqrt(lrx * lrx + lry * lry)
        if ln > 1e-6 then lrx, lry = lrx / ln, lry / ln else lrx, lry = -muy, mux end
        return lp, lrx, lry
    end

    local prevD = d0
    for i = 1, nsteps do
        local d = d0 + dd * (i / nsteps)
        local p = poseAt(rec, d, hw)      -- sub-step CENTRE pose (used for the vehicle shove dir)

        -- VEHICLE probe (Step 4 -- level crossing). A car is a BaseVehicle, not a tile
        -- object, and classify(vehicle) BEATS the tile flags on the same square, so we test
        -- it FIRST, before the tile near-scan. A car straddling the track always overlaps the
        -- CENTRELINE, so probing the axis + the two width edges at the near reach catches it
        -- cheaply (one getVehicleContainer per point) -- no need for the dense lat sweep.
        --   creep (< V_MIN)  : hard stop AT the car (path locked -- the loco can't shove a car
        --                      from a crawl). Returned like a HARD stop (clamp distance).
        --   shove (< V_WRECK): applyImpulseGeneric off the rails, car intact, loco rolls on.
        --   wreck (>= V_WRECK): setSmashed + blood + big lateral throw, loco rolls on.
        -- Shove/wreck are ONE-SHOT per car (rec._hitCars, by object + TTL); the creep-stop is
        -- re-evaluated fresh every tick (a standing car keeps blocking). Condition damage +
        -- the derail roll are applied INLINE here (mirrors the BARRIER block below).
        do
            -- Catch the car VEH_MARGIN ahead of the drawn nose (> NEAR_MARGIN) so it launches
            -- sideways a beat before the loco body arrives -- cuts the "loco through car" frame.
            local vehReach = nearHalf + (Sweep.VEH_MARGIN or 2.5)
            local lpV, lrxV, lryV = leadAt(d, vehReach)
            for _, lat in ipairs({ latC, latC + halfW, latC - halfW }) do
                local sx, sy = lpV.x + lrxV * lat, lpV.y + lryV * lat
                local car, vsq = vehicleAt(sx, sy, lpV.z)
                if car then
                    st.vehFound = st.vehFound + 1
                    local eff = RR.Obstacle.effect(RR.Obstacle.CLASS.VEHICLE, absV)
                    if eff and eff.stop then
                        -- (VEHICLE never stops now -- it wrecks at any speed. Kept as a safety
                        -- net if the policy is ever reverted to a creep-stop tier.)
                        return stopAt(prevD, RR.Obstacle.CLASS.VEHICLE, sx, sy, vsq, "veh-creep", "vehicle", lat)
                    elseif eff and (eff.action == "shove" or eff.action == "wreck") then
                        if not carSeen(car) then
                            local newCar, side = applyVehicleImpact(car, eff.action, rec, p, sx, sy, absV)
                            latchCar(car)
                            if newCar and newCar ~= car then latchCar(newCar) end  -- wreck's new object
                            dvAccum = dvAccum + (eff.dvFrac or 0)
                            -- Loco damage + derail roll (few % / ~5% at high) -- once per car.
                            local dmg = RR.Obstacle.impactDamage(RR.Obstacle.CLASS.VEHICLE, absV) or 0
                            debit(rec, lead, dmg)
                            st.vehHit = st.vehHit + 1
                            print(string.format(
                                "[Railroader] obstacle VEHICLE hit #%d: action=%s side=%s v=%.2f m/s, unit %d, at %.1f,%.1f",
                                st.vehHit, tostring(eff.action), tostring(side), absV, lead or -1, sx, sy))
                            -- No derail from a car (owner decision A, Task 1.N step 6): derailment
                            -- is DETERMINISTIC + HARD-only (Obstacle.shouldDerailImpact) plus the
                            -- broken open end -- a VEHICLE only debits condition. The probabilistic
                            -- VEHICLE roll is deferred to a future re-railing plan (owner B).
                            if Sweep.debug then
                                print(string.format(
                                    "[Railroader] obstacle VEHICLE: action=%s side=%s v=%.2f (%.0f km/h) dvFrac=%.3f dmg=%.3f cond=%.2f",
                                    tostring(eff.action), tostring(side), rec.speed or 0, (rec.speed or 0) * 3.6,
                                    eff.dvFrac or 0, dmg, (rec.engine and rec.engine.condition) or -1))
                            end
                        end
                        -- shove/wreck: NOT a stop -- fall through, the loco keeps rolling.
                    end
                end
            end
        end

        -- NEAR scan (half + NEAR_MARGIN), dense across the full width: handles every ON-TILE
        -- obstacle at the nose. SMASHABLE -> destroyed (loco keeps rolling, small dvFrac), or
        -- AT creep a stop instead (a fence stalls a crawling loco -- "упирается"). HARD (solid
        -- OR solidtrans, on its own tile: concrete Block, buffer stop, brick wall) -> stop.
        local lpN, lrxN, lryN = leadAt(d, nearReach)
        -- Context for the GATE rule (2026-09-23), filled once per sub-step and reused:
        -- the rail tangent HERE (not the motion tangent -- on a curve they differ and it
        -- is the rails the gate has to be square to), the swept band's own CENTRELINE
        -- (the lats are measured from latC, so the raw pose is not it whenever LAT_BIAS
        -- is non-zero) and the gauge half-width. `edge` marks the outermost probes --
        -- the only ones that can reach past the opening into the fence beside it.
        GATE_CTX.dirX, GATE_CTX.dirY = lpN.dirX or mux, lpN.dirY or muy
        GATE_CTX.cx,   GATE_CTX.cy   = lpN.x + lrxN * latC, lpN.y + lryN * latC
        GATE_CTX.halfW = halfW
        local gateEdge = halfW - 0.25
        for _, lat in ipairs(lats) do
            local sx, sy = lpN.x + lrxN * lat, lpN.y + lryN * lat
            local dlat = lat - latC
            if dlat < 0 then dlat = -dlat end
            GATE_CTX.edge = (dlat >= gateEdge)
            local cls, _solid, sq, obj, kind, ss, st = classAt(sx, sy, lpN.z, GATE_CTX)
            if cls == RR.Obstacle.CLASS.SMASHABLE or cls == RR.Obstacle.CLASS.BARRIER then
                -- SMASHABLE (fence/cone) and BARRIER (concrete block) share the near-scan
                -- shape: below their stop speed they STOP (a creep upирается), above they are
                -- destroyed and the loco rolls on. BARRIER also bleeds more speed and debits
                -- real condition (impactDamage tiers); SMASHABLE debits a tiny amount.
                -- The descriptor is what makes a SAPLING cost a sapling and a fence a fence
                -- (Obstacle.smashDv): the class alone cannot tell them apart, and for a year
                -- it did not try. Built before the stop test so both branches see the same
                -- obstacle, and reused rather than allocated (v1.0.1).
                local info = smashInfo(kind, obj)
                local eff  = RR.Obstacle.effect(cls, absV, info)
                if eff and eff.stop then
                    return stopAt(prevD, cls, sx, sy, sq, "creep",
                                  (cls == RR.Obstacle.CLASS.BARRIER) and "barrier" or "smashable", lat)
                elseif eff and eff.destroy and obj then
                    if applySmash(obj, kind, sq, rec, absV, smashed) then
                        dvAccum = dvAccum + (eff.dvFrac or 0)
                        countStrike(kind, info.treeSize)
                        -- Zombies hear the destruction (the break foley above is FMOD-only).
                        -- Throttled in RR_Sound, so a fence LINE is one bang, not one per post.
                        impactNoise(rec, (cls == RR.Obstacle.CLASS.BARRIER) and "barrier" or "smashable",
                                    absV, sx, sy, lpN.z)
                        -- Condition damage (Task 1.N): ONLY a BARRIER (concrete block) debits
                        -- the loco's condition, by the owner's speed-tiered curve. Fences/cones
                        -- (SMASHABLE) are negligible (design: <0.1%) -> no condition hit. Already
                        -- persisted (stashState -> md.rrCond); HUD gauge + immobilize-at-0 later.
                        -- CONCRETE (BARRIER): monotonic condition damage ONLY. Owner decision A
                        -- (Task 1.N step 6): concrete does NOT derail -- derailment is DETERMINISTIC
                        -- + HARD-only (Obstacle.shouldDerailImpact) plus the broken open end. The
                        -- probabilistic concrete-hump derail is deferred to a future re-railing plan
                        -- (owner B). Fences/cones (SMASHABLE) do 0 damage.
                        local dmg = 0
                        if cls == RR.Obstacle.CLASS.BARRIER then
                            dmg = RR.Obstacle.impactDamage(cls, absV) or 0
                            debit(rec, lead, dmg)
                        end
                        if Sweep.debug then
                            print(string.format(
                                "[Railroader] obstacle SMASH: kind=%s class=%s v=%.2f (%.0f km/h) dvFrac=%.3f dmg=%.3f cond=%.2f | sprites=[%s]",
                                tostring(kind), tostring(cls), rec.speed or 0, (rec.speed or 0) * 3.6,
                                eff.dvFrac or 0, dmg, (rec.engine and rec.engine.condition) or -1,
                                spriteReport(sq)))
                        end
                    end
                end
            elseif cls == RR.Obstacle.CLASS.HARD and (ss or st) then
                local eff = RR.Obstacle.effect(cls, absV)
                if eff and eff.stop then
                    return stopAt(prevD, cls, sx, sy, sq, "near", ss and "solid" or "solidtrans/collide", lat)
                end
            end
        end

        -- FAR scan (half + STOP_MARGIN), dense: only a big overhanging BODY (vanilla railcar/
        -- wall) whose `solid` tile sits behind a sprite that reaches toward the loco -- the
        -- standoff halts it before the sprite. By default only the strong `solid` flag fires
        -- here (HARD_FAR_SOLID_ONLY), so a small `solidtrans` prop is NOT stopped a whole
        -- standoff early -- the near scan already handled it above.
        local lpF, lrxF, lryF = leadAt(d, farReach)
        for _, lat in ipairs(lats) do
            local sx, sy = lpF.x + lrxF * lat, lpF.y + lryF * lat
            local cls, _solid, sq, _o, _k, ss, st = classAt(sx, sy, lpF.z)
            local farHit
            if Sweep.HARD_FAR_SOLID_ONLY then farHit = ss else farHit = (ss or st) end
            -- Scope the standoff to what it was calibrated on: a vanilla railcar. Any other
            -- solid (a shed jamb, a house wall beside the right-of-way) is left to the near
            -- scan, which stops at contact instead of 6.8 tiles early.
            if farHit and Sweep.FAR_RAIL_ONLY and not hasRailSprite(sq) then farHit = false end
            if cls == RR.Obstacle.CLASS.HARD and farHit then
                local eff = RR.Obstacle.effect(cls, absV)
                if eff and eff.stop then
                    return stopAt(prevD, cls, sx, sy, sq, "far", ss and "solid" or "solidtrans/collide", lat)
                end
            end
        end
        prevD = d
    end

    -- Clip to the per-TILE budget for the ground this tick actually covered (see
    -- SMASH_DV_CAP): `moveLen` is that ground, in tiles, so the ceiling scales with the
    -- distance and the mechanic no longer depends on the frame rate. Floored at one
    -- tick's worth of a single strike so a sub-millimetre creep still smashes what it
    -- reaches rather than being budgeted down to nothing.
    do
        local budget = (Sweep.SMASH_DV_CAP or 1) * moveLen
        local floorB = (RR.Obstacle.DV and RR.Obstacle.DV.SMASH) or 0.02
        if budget < floorB then budget = floorB end
        if dvAccum > budget then dvAccum = budget; Sweep.stats.capped = Sweep.stats.capped + 1 end
    end
    do
        -- SUMMED, not multiplied: a running product of (1 - dv) underflows to zero over a
        -- long session and takes the derived rate down with it. The sum divided by the
        -- ground covered IS the number a reader wants (fraction of speed per tile), and it
        -- stays honest however long the session ran.
        st.tiles = st.tiles + moveLen
        st.bled  = st.bled + dvAccum
    end

    -- STEP-2 DIAGNOSTIC PROBE: while moving and NOT stopping, report the furthest
    -- leading-edge square each interval, so we can see whether the intended obstacle
    -- actually reads as solid (isSolid). If the loco visibly reaches a railcar but the
    -- probe says solid=false, isSolid is insufficient and we switch to object-level
    -- collide detection (getObjects + collideN|W).
    if Sweep.debug then
        rec._obsDbgCd = (rec._obsDbgCd or 0) - (dt or 0)
        if rec._obsDbgCd <= 0 then
            rec._obsDbgCd = DBG_INTERVAL
            local p = poseAt(rec, d1, hw)
            local ex = p.x + mux * half
            local ey = p.y + muy * half
            local cls, solid, sq = classAt(ex, ey, p.z)
            print(string.format(
                "[Railroader] obstacle PROBE: class=%s solid=%s speed=%.2f | edge(%.1f,%.1f) | sprites=[%s]",
                tostring(cls), tostring(solid), rec.speed or 0, ex, ey, spriteReport(sq)))
        end
    end
    -- Nothing hard-stopped us: keep rolling, but hand back any SMASHABLE speed-bleed so
    -- the caller debits it from RR_Drive (distance NOT clamped -- the loco drives on).
    do
        local t1 = nowMs()
        if t0 and t1 then st.ms = st.ms + (t1 - t0) end
    end
    return { distance = d1 + off, stopped = false, dvFrac = dvAccum, impactUnit = lead }
end

--------------------------------------------------------------------------
-- CALIBRATION helper. Drive the loco (with the sweep OFF: RR.ObstacleSweep.enabled
-- = false) up to where it should stop, then call RR.ObstacleSweep.mark() in the
-- console. It prints each body end and how many tiles from that end to the nearest
-- solid tile ahead -- the tile count from the end touching the obstacle IS the ideal
-- STOP_MARGIN. Not gated on debug.
--------------------------------------------------------------------------
function Sweep.mark()
    local rec = (RR.Ride and RR.Ride.current)
        or (RR.TrainEntity and RR.TrainEntity.active and RR.TrainEntity.active[1])
    if not (rec and rec.lastPose and RR.Body) then
        print("[Railroader] MARK: no active loco / pose")
        return
    end
    local size = sizeOf(rec)
    local len  = RR.Body.extents(size)
    local half = len * 0.5
    local p    = rec.lastPose
    local fx, fy = p.dirX or 0, p.dirY or 0

    -- Scan outward from a point along (dx,dy) for the first solid tile (up to 24 tiles).
    local function scanSolid(sx, sy, dx, dy)
        for k = 0, 24 do
            local _, solid = classAt(sx + dx * k, sy + dy * k, p.z)
            if solid then return k, sx + dx * k, sy + dy * k end
        end
        return nil
    end

    local fEx, fEy = p.x + fx * half, p.y + fy * half   -- +facing end
    local bEx, bEy = p.x - fx * half, p.y - fy * half   -- -facing end
    local kf = scanSolid(fEx, fEy, fx, fy)
    local kb = scanSolid(bEx, bEy, -fx, -fy)

    print(string.format("[Railroader] MARK: dist=%.2f centre(%.1f,%.1f) dir(%.2f,%.2f) half=%.1f",
        rec.distance or 0, p.x, p.y, fx, fy, half))
    print(string.format("   +end(%.1f,%.1f): solid %s tiles ahead  => if THIS end touches, STOP_MARGIN=%s",
        fEx, fEy, tostring(kf), tostring(kf)))
    print(string.format("   -end(%.1f,%.1f): solid %s tiles ahead  => if THIS end touches, STOP_MARGIN=%s",
        bEx, bEy, tostring(kb), tostring(kb)))
end

--------------------------------------------------------------------------
-- Debug (Step 4): spawn a test car ON the running rails, `tilesAhead` down the route
-- from the loco -- a level-crossing sim. Facing E = perpendicular to a N-S track.
-- Console only: RR.ObstacleSweep.spawnCar() (no key binding). Try scripts with a
-- smashed variant (Base.CarNormal / ModernCar / PickUpTruck) AND one WITHOUT (e.g. a
-- van) to exercise the setCondition(0) fallback.
--   addVehicleDebug(scriptName, IsoDirections, nil, square) -> BaseVehicle (vanilla
--   global, ProfessionVehicles.lua:26 -- sets the facing, the reliable spawn path).
--------------------------------------------------------------------------
function Sweep.spawnCar(script, tilesAhead)
    script = script or Sweep.CAR_SCRIPT or "Base.CarNormal"
    local rec = (RR.TrainEntity and RR.TrainEntity.active and RR.TrainEntity.active[1])
    if not (rec and rec.route) then print("[Railroader] no loco (press O first)"); return end
    local d = (rec.distance or 0) + (tilesAhead or 18)
    local p = RR.Spline.sample(rec.route, d)
    -- match the loco's world offset so the car lands on the SAME rails the loco rides
    local wx = p.x + (rec.ox or 0)
    local wy = p.y + (rec.oy or 0)
    local wz = math.floor((p.z or 0) + (rec.oz or 0))
    local car
    pcall(function()
        local sq = getCell():getGridSquare(math.floor(wx), math.floor(wy), wz)
        car = addVehicleDebug(script, IsoDirections.E, nil, sq)
    end)
    print(string.format("[Railroader] test car '%s' at (%.0f,%.0f,%d) d=%.0f -> %s",
        script, wx, wy, wz, d, tostring(car)))
    return car
end

--------------------------------------------------------------------------
-- spawnBarrier([tilesAhead], [sprite]): a CONCRETE road block on the rails ahead of the
-- driven locomotive (owner, 2026-09-16: no block on the test ground). Default sprite is
-- vanilla's stone road barrier `street_decoration_01_28` -- `StopCar` + Material Stone, so
-- smashableOn reads it as kind "barrier" and RR_Obstacle classifies it BARRIER: a creep
-- stop below BARRIER.V_STOP, punched through above it with a condition debit. Placed with
-- the three-argument IsoObject.new (hard rule 1). Console helper, not gated, like spawnCar.
-- `tiles` is measured from the END of the TRAIN it names: positive = past her nose,
-- NEGATIVE = behind the last unit's rear coupler (owner, 2026-09-16: a block to reverse the
-- cars into). spawnBarrier(-10) with two cars stands ten tiles behind the second car.
--------------------------------------------------------------------------
Sweep.BARRIER_SPRITE = "street_decoration_01_28"
function Sweep.spawnBarrier(tiles, sprite)
    sprite = sprite or Sweep.BARRIER_SPRITE
    local rec = (RR.Ride and RR.Ride.current) or (RR.TrainEntity and RR.TrainEntity.active and RR.TrainEntity.active[1])
    if not (rec and rec.route) then print("[Railroader] no loco (walk up to her first)"); return end
    tiles = tonumber(tiles) or 18
    local d
    if tiles >= 0 then
        d = (rec.distance or 0) + RR.Body.extents(sizeOf(rec)) * 0.5 + tiles
    else
        local n = RR.Body.trainUnits(rec)
        local g = RR.Body.trainGauge(rec, n, sizeOf(rec))
        local off = (n > 1 and rec.units[n].offset) or 0
        d = (rec.distance or 0) - off - g.hl + tiles
    end
    local p = RR.Spline.sample(rec.route, d)
    local wx = p.x + (rec.ox or 0)
    local wy = p.y + (rec.oy or 0)
    local wz = math.floor((p.z or 0) + (rec.oz or 0))
    local placed = false
    pcall(function()
        local sq = getCell():getGridSquare(math.floor(wx), math.floor(wy), wz)
        if not sq then return end
        local o = IsoObject.new(sq, sprite, sprite)
        sq:AddTileObject(o)
        placed = true
    end)
    print(string.format("[Railroader] test barrier '%s' at (%.0f,%.0f,%d) d=%.0f, %d tiles %s -> %s",
        sprite, wx, wy, wz, d, math.abs(tiles), tiles >= 0 and "past her nose" or "behind the last unit",
        placed and "placed" or "FAILED (chunk not loaded?)"))
    return placed
end

-- Adaptive re-push (see Sweep.PUSH_TICKS). Each tick, for every car still being cleared: measure
-- how far it moved HORIZONTALLY since last tick. If it cleared the PUSH_MOVE_MIN threshold it is
-- sliding fine -> drop it (fresh cars land here after one tick, unchanged behaviour). If it is
-- STILL stuck (a burnt wreck whose flat tires grip the ground) shove it laterally again -- the
-- loft has lifted the tires by now, so the push finally translates it. Bounded by n ticks.
local function stepPushes()
    local list = Sweep.pushes
    if not list or #list == 0 then return end
    local keep = {}
    for i = 1, #list do
        local s = list[i]
        if s and s.car and s.n and s.n > 0 then
            local x, y, moved = s.lastX, s.lastY, 0
            pcall(function() x, y = s.car:getX(), s.car:getY() end)
            moved = math.sqrt((x - s.lastX) ^ 2 + (y - s.lastY) ^ 2)
            s.lastX, s.lastY = x, y
            if moved < (Sweep.PUSH_MOVE_MIN or 0.25) then      -- still stuck: shove again (same diagonal dir)
                pcall(function()
                    local mass = s.car:getFudgedMass() or 1000
                    local cz = s.car:getZ() or 0
                    s.car:applyImpulseGeneric(x, y, cz, s.dirX or 0, s.dirY or 0, 0, mass * (s.dv or 0))
                end)
                s.n = s.n - 1
                if s.n > 0 then keep[#keep + 1] = s end
            end
            -- else: it's clearing on its own -> drop it (do not re-push a moving car)
        end
    end
    Sweep.pushes = keep
end
Events.OnTick.Add(stepPushes)

--------------------------------------------------------------------------
-- report() -- what the undergrowth is actually costing her. Registered in
-- RR.Report.SECTIONS, so a player whose locomotive "loses too much speed" pastes one
-- block instead of describing a feeling.
--
-- The line to read is the RATE: strikes and a total mean nothing without the ground they
-- were spread over, and %/tile is what tells a thick verge from a broken constant. The
-- live DV table is printed under it because the commonest cause of a rate nobody expects
-- is a knob somebody moved, and the commonest reason a report is useless is that the
-- reader could not tell which build he was looking at.
--------------------------------------------------------------------------
function Sweep.report()
    local st = Sweep.stats
    local Obs = RR.Obstacle
    print("[Railroader] --- obstacle sweep (what the scrub costs her) ---")
    print(string.format("  enabled=%s  gauge half-width=%s  lateral step=%.2f",
        tostring(Sweep.enabled), tostring(Sweep.LOCO_HALFW or "auto"), Sweep.LAT_STEP or 0))
    print(string.format("  smashed since reset: sapling=%d tree=%d timber=%d fence/prop=%d other=%d",
        st.sapling, st.tree, st.timber, st.fence, st.other))
    if st.tiles > 0.01 then
        local rate = st.bled / st.tiles
        if rate > 1 then rate = 1 end           -- the illustration below is (1-rate)^30
        print(string.format("  speed bled: %.2f%% total over %.1f tiles = %.4f%%/tile  (30 tiles of this = %.1f%%)",
            st.bled * 100, st.tiles, rate * 100, (1 - (1 - rate) ^ 30) * 100))
    else
        print("  speed bled: nothing swept yet (she has not moved since the last reset)")
    end
    print(string.format("  cars on the rails ahead: found %d probe hit(s), shoved/wrecked %d car(s); found UNDER the train %d",
        st.vehFound or 0, st.vehHit or 0, st.vehUnder or 0))
    print(string.format("  cost: %d probe(s), %d answered from the clear-square memo (%s, TTL %d sweeps), %d remembered;"
        .. " under-train: %d cell walk(s), %d pass(es) on the watch list",
        st.probes or 0, st.memoHits or 0, Sweep.CLEAR_MEMO and "ON" or "OFF", Sweep.CLEAR_TTL or 0,
        st.memoPuts or 0, st.underWalks or 0, st.underCached or 0))
    print(string.format("  per-tile budget: %.3f/tile, clipped on %d tick(s)",
        Sweep.SMASH_DV_CAP or 0, st.capped))
    if st.ticks > 0 then
        print(string.format("  cost: %d tick(s) swept (%d led by a car), %.1f square probes/tick, %.3f ms/tick",
            st.ticks, st.carTicks, st.probes / st.ticks, st.ms / st.ticks))
    else
        print("  cost: no tick swept since the last reset")
    end
    if Obs and Obs.DV then
        print(string.format("  live cost of one strike: sapling=%.4f tree=%.4f timber=%.4f fence=%.4f",
            Obs.DV.SAPLING or -1, Obs.DV.TREE or -1, Obs.DV.TIMBER or -1, Obs.DV.SMASH or -1))
    end
    print("  RR.ObstacleSweep.resetCounters() zeroes this.")
end

--------------------------------------------------------------------------
-- RR.ObstacleSweep.gateReport() -- "will she go through THAT gate, and if not, why?"
--
-- WHY IT EXISTS. From outside the game "she still smashes the gate", "you built it on a
-- 45-degree stretch" and "you built it a tile off the rails" are the same sentence, and
-- this project has paid for that missing instrument often enough to stop guessing (the
-- cab heat source's position, `startFactors`, `visReport`). A 4-tile opening can never be
-- centred on the swept centreline -- 4 is even and the centreline is an authored integer
-- plus RR_Calib's ~0.45 -- so "how far off is it" is the number a builder actually needs,
-- and it is not a number he can pace out.
--
-- IT RE-READS THE WORLD, NOT OUR BOOKKEEPING. The bug class here is our record and the
-- world disagreeing, and an instrument built on the record cannot find that -- the lesson
-- of RR.ParkedWall.report and of `hitReport` (2026-08-19). So it scans the squares around
-- the locomotive for real gate parts and re-derives the verdict through the same pure
-- RR_Obstacle.gatePassable the sweep asks, rather than printing what the sweep decided.
-- The two counters underneath ARE our bookkeeping and are labelled as such.
--------------------------------------------------------------------------
Sweep.GATE_SCAN = 14          -- tiles around her to look for gates in

function Sweep.gateReport()
    local Obs = RR.Obstacle
    local G   = Obs and Obs.GATE
    print("[Railroader] --- gates on the rails ---")
    if not G then print("  RR_Obstacle not loaded"); return end
    print(string.format("  enabled=%s  garage doors=%s  square-to-the-rails >= %.4f (%.1f deg)  slack=%.2f  pad=%.2f",
        tostring(G.ENABLED), tostring(G.GARAGE), G.PERP_COS or -1,
        math.deg(math.acos(math.min(1, math.max(-1, G.PERP_COS or 1)))), G.SLACK or 0, G.PAD or 0))
    local st = Sweep.stats
    print(string.format("  our own tally since reset: %d square(s) let through, %d refused",
        st.gatePass or 0, st.gateBlock or 0))

    local recs = (RR.TrainEntity and RR.TrainEntity.active) or {}
    local rec, pose
    for i = 1, #recs do
        local p = RR.Body and RR.Body.trainPose(recs[i])
        if p then rec, pose = recs[i], p; break end
    end
    if not pose then
        print("  no locomotive with a pose in this cell -- nothing to measure a gate against.")
        return
    end
    local size  = sizeOf(rec)
    local g     = RR.Body.trainGauge(rec, RR.Body.headIndex(rec), size)
    local halfW = Sweep.LOCO_HALFW or ((g and g.wl or 1.87) - (Sweep.WIDTH_TRIM or 0))
    if halfW < 0.5 then halfW = 0.5 end
    local latC  = (RR.Body.LAT_BIAS or 0)
    local lrx, lry = -(pose.dirY or 0), (pose.dirX or 0)
    local ctx = { dirX = pose.dirX, dirY = pose.dirY, halfW = halfW,
                  cx = pose.x + lrx * latC, cy = pose.y + lry * latC }
    print(string.format("  locomotive at (%.2f,%.2f) heading (%.3f,%.3f), gauge half-width %.3f",
        ctx.cx, ctx.cy, ctx.dirX or 0, ctx.dirY or 0, halfW))

    local R    = Sweep.GATE_SCAN or 14
    local gz   = math.floor((pose.z or 0) + 0.5)
    if gz < 0 then gz = 0 end
    local cell = getCell()
    local seen, n = {}, 0
    for dx = -R, R do
        for dy = -R, R do
            local sq
            pcall(function()
                if cell then sq = cell:getGridSquare(math.floor(ctx.cx) + dx, math.floor(ctx.cy) + dy, gz) end
            end)
            local gate = sq and gateAt(sq)
            if gate then
                local key = gate.kind .. ":" .. gate.ax .. "," .. gate.ay .. "," .. tostring(gate.north)
                if not seen[key] then
                    seen[key] = true
                    n = n + 1
                    local lo, hi = Obs.gateSpan(gate)
                    local c      = gate.north and ctx.cx or ctx.cy
                    local mid    = (lo + hi) * 0.5
                    local ok, why = Obs.gatePassable(gate, ctx)
                    print(string.format(
                        "  [%d] %s gate, %s wall, anchor (%d,%d), %s -- opening %s %.1f..%.1f (centre %.1f)",
                        n, gate.kind, gate.north and "north" or "west", gate.ax, gate.ay,
                        gate.open and "OPEN" or "SHUT", gate.north and "x" or "y", lo, hi, mid))
                    print(string.format(
                        "        square to the rails: %.4f   her centreline %s=%.3f, %+.3f off the opening's centre",
                        Obs.gatePerp(gate, ctx.dirX, ctx.dirY), gate.north and "x" or "y", c, c - mid))
                    print(string.format(
                        "        hull %.3f..%.3f vs opening %.1f..%.1f (slack %.2f)  ->  %s%s",
                        c - halfW, c + halfW, lo, hi, G.SLACK or 0,
                        ok and "SHE GOES THROUGH" or "SHE SMASHES IT", ok and "" or " -- " .. tostring(why)))
                end
            end
        end
    end
    if n == 0 then
        print(string.format("  no gate within %d tiles of her.", R))
    end
end

RR = RR or {}
RR.ObstacleSweep = Sweep
print("[Railroader] RR_ObstacleSweep.lua: loaded OK (step 2: HARD stop | step 3: SMASHABLE | step 4: VEHICLE shove/wreck).")

return Sweep
