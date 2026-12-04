--***********************************************************************
-- Railroader / RR_Lights  -- locomotive lighting model (Task 1.K), PURE
--
-- What a GP7/GP10 actually carried, and what we reproduce:
--   * HEADLIGHT, one per END (the loco is bidirectional): a Pyle-National case with
--     TWO sealed beams, wired across the ~74 V bus. The prototype's switch has THREE
--     positions -- OFF / DIM / BRIGHT, "dim" being a real running position for meeting
--     a train at night and for yard work -- and ours has TWO (owner, 2026-08-26). The
--     reason is vanilla's own: a car in this game has headlights ON or OFF and no beam
--     in between, and matching the vanilla item that does the same JOB beats matching
--     the prototype in a control the player meets on his first night out. What DIM
--     actually cost was a TEXTURE SLOT, and the number boards needed it -- see SKIN.
--     Only the LEADING end burns; the trailing one is switched off by the crew.
--   * NUMBER BOARDS: the lit boxes carrying the road number ("800"), backlit by small
--     incandescents. On whenever the loco has power -- they are how you see she is
--     electrically alive. THEY LIGHT THE NUMBER AND NOTHING ELSE: a number board is a
--     lamp inside a closed box behind translucent numerals, not a floodlight beside
--     one. See emitters() for the year we had that backwards.
--   * CAB LIGHT: dome light. Deliberately NOT on while running at night -- the crew
--     keeps the cab dark to see out -- so it's a separate switch, off by default.
--   * CLASS LIGHTS: deliberately absent. GP7s had them (white/green/red lenses for
--     train class), but the signalling practice died in the '60s and the Paducah GP10
--     rebuilds plated them over.
--   * DITCH LIGHTS: deliberately absent. Not required in the US until the 1996-97 FRA
--     rule; the game is July 1993. A K&L GP10 would not have them.
--
-- POWER (this is the whole gameplay hook): the bus is the BATTERY, topped up by an
-- auxiliary generator off the prime mover. So -- exactly like the vanilla car --
-- lights are FREE while the engine runs (the generator carries them) and eat the
-- BATTERY when it doesn't. Leave the headlight on in a parked loco and you come back
-- to a starter that won't turn.
--
-- ENGINE-FREE, so it unit-tests in a bare interpreter (tests/run_tests.lua). This
-- module answers two questions and nothing else:
--     "given the switches and the battery, what is actually lit?"  -> effective()
--     "where do the light sources go, relative to the loco?"       -> emitters()
-- Turning emitters into real IsoLightSources on the map is the client adapter's job
-- (client/Railroader/RR_LightsRender.lua).
--
-- WHY THE BEAM IS A CHAIN OF POINT LIGHTS (verified against the B42 decompile):
-- PZ has two lighting systems. IsoLightSource -- the only one reachable from Lua --
-- is a RADIAL point light on an integer tile: no direction, no cone, no angle (the
-- native addLight() takes only x/y/z/radius/rgb). The real cone light is the "torch"
-- (LightingJNI.updateTorch), which is what a flashlight and a car headlight both are,
-- and LightingJNI.checkLights() only ever walks IsoPlayer.players[] and
-- IsoCell.getVehicles(). Our loco is an IsoAnimal in neither list, and LightingJNI is
-- not exposed to Lua -- so a true cone is IMPOSSIBLE here, not merely awkward.
-- We therefore fake the beam as a row of point lights laid ON THE SPLINE ahead of the
-- nose. Offsets below are ROUTE DISTANCES, not body-frame offsets, on purpose: the
-- beam then bends with the rails through a curve, which is what a real headlight
-- (bolted to the frame, sweeping the outside of the curve) conspicuously does NOT do.
-- We get an arguably better-looking lie than the thing we couldn't have.
--***********************************************************************

RR = RR or {}

local Lights = {}

-- Headlight switch positions. TWO, as in a vanilla car (see the header) -- and the
-- numbering is not arbitrary: OFF/ON are 0/1, the values a save written before
-- 2026-08-26 already holds for OFF and DIM, so an old locomotive comes back with her
-- headlight in the position the driver actually left it. The one value that no longer
-- exists is 2 (BRIGHT), and normHead below is where it lands.
Lights.OFF = 0
Lights.ON  = 1

local C = {
    -- Colour saturation cap. LightingJNI clamps each channel to min(ch * 2, 1), so
    -- ANY channel above 0.5 saturates to full white and the tint is lost. 0.5 is
    -- therefore "maximum brightness that still has a colour".
    MAX_CH = 0.5,

    -- Warm sealed-beam white. Same tint vanilla gives a car headlight
    -- (VehicleLight defaults r=1.0 g=0.8235 b=0.7059).
    BEAM_COLOR  = { 1.00, 0.82, 0.71 },
    CAB_COLOR   = { 1.00, 0.86, 0.66 },   -- cab dome: warmer, dimmer
    -- NO BOARD_COLOR. The number boards used to put two IsoLightSources on the ground at
    -- the ends -- see emitters().

    -- The beam, as { aheadOfNose (tiles), radius (tiles), intensity 0..1 }.
    -- `ahead` is measured from where the beam STARTS, not from the nose; BEAM_GAP below
    -- pushes the whole beam past the front of the loco, so the lit ground begins BEYOND
    -- the lamp instead of right under it (the lamp itself is now painted on the model,
    -- so the beam no longer has to mark where it is).
    -- Radius is capped at 20 by the engine for permanent lights; we stay well under.
    --
    -- BEAM_GAP IS MEASURED TO THE EDGE OF THE LIT GROUND, NOT TO THE FIRST LAMP -- and
    -- the two are a whole light-radius apart. This cost a wasted fix: on 2026-08-11 the
    -- owner reported the loco periodically driving onto the first lit tile, the gap went
    -- 2.0 -> 3.0, and NOTHING VISIBLY CHANGED. An IsoLightSource is a DISC, not a point:
    -- what you see begins at centre - radius, and the near lamp's radius is 4. At 2.0 the
    -- lit ground started 2 tiles BEHIND the nose and at 3.0 one tile behind it -- still
    -- under her, both times. The number moved; the thing the number was named after did
    -- not. So `emitters` now lays the beam from (nose + BEAM_GAP + the first lamp's own
    -- radius), which makes the constant mean what it says and keeps meaning it if the
    -- radii are ever re-tuned. (It also used to keep DIM, whose near lamp was a different
    -- size, on the same clearance instead of a different one by accident; DIM went on
    -- 2026-08-26 but the reason the arithmetic is written this way did not.)
    --
    -- WHY 3.0 AND NOT 1.0, WHICH IS WHAT THE REPORT ASKED FOR: the gap has to outrun a
    -- MOVING loco, not merely clear a parked one, and two things eat it at speed:
    --   * one tick of MOTION is capped at RR_Drive.DT_MAX 0.05 s, and 1 tile == 1 m, so
    --     at V_MAX 29 m/s the nose advances up to 1.45 tiles between two layings of the
    --     beam -- the lamp lights the ground at the start of the frame and the pilot is
    --     most of the way onto it by the end;
    --   * an IsoLightSource sits on an INTEGER tile, and RR_LightsRender takes math.floor
    --     of the sampled x and y -- never a round -- so the light's tile sits up to 1
    --     back on each axis, i.e. up to sqrt(2) along the rails on the 45-degree
    --     stretches our routes are full of.
    -- Their sum is ~2.9 tiles, and a gap under it is spent on some frames and not others
    -- -- which is exactly what "periodically" in the report means. Nothing is lost by
    -- the dark strip: the headlight sits high on the short hood and a real one throws
    -- nothing at its own footplate, so dark ground immediately in front of her is what
    -- the prototype looks like, not a hole in the beam.
    BEAM_GAP    = 3.0,   -- tiles from the nose to the first beam light (live-tunable)
    --
    -- THE BEAM WAS A ROW OF SEPARATE POOLS WITH DARK GROUND BETWEEN THEM, AND THE
    -- SPACING WAS THE WHOLE OF IT (owner, 2026-08-27: "why is there a tile missing
    -- between the lit tiles, can the beam be made continuous, can it be stronger?").
    -- All three questions have ONE answer, and it is the engine's falloff law:
    --
    --     contribution = intensity * (1 - dist/radius)^2        -- SQUARED, not linear
    --
    -- (IsoLightSource.update -- the reference Java path for the same lamps the native
    -- lighting engine draws.) A squared falloff is already at a QUARTER of its peak at
    -- HALF the radius, so two lamps spaced a whole radius apart do not meet in the
    -- middle: they meet at the point where both have run out. The old table was
    -- 4 lamps at 6-tile intervals with radii 4 and 6, i.e. exactly that -- lamp 1 ended
    -- where lamp 2 began. Summed along the rails it read
    --
    --     nose+  3    4    5    6    7    8    9   10   11   12   13   14   15
    --     red  0.00 0.06 0.25 0.56 1.00 0.59 0.34 0.28 0.38 0.59 0.85 0.61 0.44
    --
    -- -- a 3.6x trough three tiles past the brightest tile, then another at nose+10.
    -- That trough IS the reported missing tile. It was never a hole in the placement:
    -- every lamp was where it was meant to be, and the ground between two of them was
    -- simply lit by the tail of one and the tail of the other.
    --
    -- SO THE RULE, and it is the number to keep if this is ever re-tuned:
    --     SPACING MUST BE ABOUT HALF THE RADIUS, NEVER A WHOLE ONE.
    -- At s = r/2 each neighbour still contributes (1 - 0.25)^2 = 0.56 of its own peak at
    -- the midpoint, so the sum between two lamps is HIGHER than either lamp alone and the
    -- beam is flat instead of scalloped. At s = r it is 0.
    --
    -- AND THAT IS ALSO THE ANSWER TO "CAN IT BE STRONGER", because there is no other one.
    -- A single lamp cannot be brightened: the engine takes clamp(channel * 2, 0, 1)
    -- (LightingJNI:325-327) and the near lamp's red is already 1.00 * 1.00 * MAX_CH * 2 =
    -- 1.0, i.e. saturated. Raising MAX_CH past 0.5 does not add light, it only pushes
    -- green and blue up to meet red -- the warm tint bleaching to white. What DOES add
    -- light is OVERLAP: the per-square lightmap sums the lamps that reach it and clamps
    -- at the end, so lamps half a radius apart carry the ground to full saturation over a
    -- long stretch rather than at one tile. The beam below is saturated (1.00) from
    -- nose+7 to nose+18 -- twelve tiles of full-strength ground where the old one was
    -- saturated on ONE tile -- and fades out at about nose+29 (the old one at nose+30,
    -- so the beam did not get longer, it got FILLED IN).
    --
    -- THE PRICE, stated rather than hidden: five lamps instead of four, and 278 r^2 units
    -- of flood area against 113 -- the native lighting pass does about 2.5x the work per
    -- relight for this locomotive, at the 15 Hz of RR_LightsRender.MIN_INTERVAL. The
    -- number of RELIGHTS is unchanged (every lamp already moved on every reconcile at
    -- speed), so this is area, not churn. It is live-tunable, so an A/B costs no rebuild:
    --     RR.Lights.C.BEAM_BRIGHT = { {0,4,1.0}, {6,6,0.85}, {12,6,0.60}, {18,5,0.38} }
    -- puts the old scalloped beam back in the next 1/15 s.
    --
    -- The near end is deliberately unchanged in FEEL: lamp 1 still stands at nose+7 with
    -- radius 4, so nothing close to the pilot got darker and BEAM_GAP still means what it
    -- says. Everything added is further out.
    BEAM_BRIGHT = {
        {  0.0, 4, 1.00 },
        {  3.0, 6, 1.00 },
        {  7.0, 8, 0.95 },
        { 11.0, 9, 0.72 },
        { 16.0, 9, 0.48 },
    },
    -- THERE IS NO BEAM_DIM ANY MORE (owner, 2026-08-26). It held a genuinely shorter
    -- beam for the middle switch position, and it went out with the position itself --
    -- deleted rather than left unreferenced, the way WET_FAC and DRAW_BOARDS went, so
    -- nothing can quietly grow a caller again.

    -- THE CAB DOME HAS A JOB NOW, AND THE NUMBER IS SIZED TO IT: reading in the seat
    -- after dark. Vanilla refuses to read in the dark from ISReadABook:isValid ->
    -- IsoPlayer.tooDarkToRead (:8516-8542), which takes the SQUARE's light level --
    -- max(r,g,b) of its lightInfo, IsoGridSquare.getLightLevel:8782 -- and calls it too
    -- dark below 0.43. Note what vanilla does two lines up: a driver IN A VEHICLE is let
    -- through that gate whenever the battery is not flat, because a car has an interior
    -- light. Our driver has no getVehicle(), so he falls to the plain outdoor branch and
    -- has to be given the light for real.
    -- The arithmetic: an emitter channel is colour * intensity * MAX_CH, and LightingJNI
    -- then doubles it on the way to the native engine (clamp(ch * 2, 0, 1),
    -- LightingJNI:325-327). So the red channel on the lit tile is
    --     1.00 * CAB_INTENSITY * 0.5 * 2 = CAB_INTENSITY.
    -- At the old 0.50 that landed on 0.50 against a 0.43 threshold -- a 16 % margin,
    -- which the distance falloff eats before it reaches the seat. 0.70 clears it with
    -- room to spare and still keeps the warm tint (any channel over 0.5 saturates to
    -- white; the green here is 0.70 * 0.86 = 0.60 after doubling, the blue 0.46).
    -- IN-GAME ACCEPTANCE, because the native falloff is not something we can compute
    -- here: park at night, switch the dome on, read the operating manual in the seat.
    CAB_RADIUS      = 4,     CAB_INTENSITY   = 0.70,

    -- Battery draw, charge/s (battery is 0..1, as in RR_Engine). Only ever charged
    -- while the engine is OFF -- a running generator carries the whole load for free,
    -- which is both how the prototype works and what vanilla does to a car
    -- (Vehicles.Update.Headlight only bills you when isEngineRunning() is false).
    -- Scale: bright headlight alone takes a full battery down to the CUTOFF below in
    -- ~15 real minutes of standing.
    DRAW_HEAD   = 0.00060,
    DRAW_CAB    = 0.00015,
    -- NO DRAW FOR THE NUMBER BOARDS. There used to be DRAW_BOARDS = 0.00010 -- deleted
    -- 2026-08-10 (owner), not zeroed, the same way WET_FAC went. Every other draw here
    -- is a SWITCH the driver threw: he turned the headlight on, he can turn it off, and
    -- the cost is a consequence of his own hand. The boards have no switch anywhere in
    -- the mod -- they are on from the moment she is found, by definition -- so their
    -- draw was a rule that could only be learned by being punished by it: ~0.36 charge
    -- an hour off a parked locomotive, invisible on the HUD, unstoppable, and indistinguishable
    -- from the loco simply being harder to start today. A mechanic the player cannot
    -- see, cannot control and is never told about is not difficulty, it is a trap. The
    -- boards stay LIT (they are how you see she is electrically alive, and they still go
    -- dark below CUTOFF, which is honest signalling) -- they are simply free.
    -- Anything added here in future must come with a control the driver can reach.

    -- THERE IS NO CUTOFF ANY MORE (owner, 2026-08-26), and this is the note it left
    -- behind. `CUTOFF = 0.44` was a hard lockout: below it the lights cut out AND
    -- refused to come back on, protecting the charge that still cranks the engine.
    -- No locomotive has ever had such a thing. A GP7's only real cutoff is the BATTERY
    -- KNIFE SWITCH in the electrical cabinet, which a crew opens by hand when it leaves
    -- a unit dead; there is no relay anywhere that declines to light a lamp in order to
    -- save the starter. What is prototypical is the neighbouring number,
    -- Engine.C.CRANK_MIN -- an EMD has no starter motor, it MOTORS THE MAIN GENERATOR
    -- off the battery through starting contactors that are electrically held and simply
    -- will not close on a sagging bank. That is the dead click, and it stays.
    --
    -- The lockout's own comment set the condition for deleting it -- "drop this the day
    -- battery charging lands" -- and charging landed twice without anybody coming back
    -- here: Engine.C.RECHARGE_RATE off the auxiliary generator while running, and the
    -- jump-start off an external generator (env.externalPower, Task 1.M). RR_Spawn's
    -- matching playability floor went on 2026-08-08 and this one was simply missed, so
    -- the comment claiming "no way to charge a battery" had been false for a fortnight.
    -- Now the lights just die with the bus, which is what a sagging bank does, and
    -- flattening it with your own headlight is a real mistake with a real way out.
}
Lights.C = C

local function clamp(x, lo, hi)
    if x < lo then return lo elseif x > hi then return hi else return x end
end

--------------------------------------------------------------------------
-- newState: the switches as the driver left them. A loco found in the world is dark
-- (nobody has been in the cab for a year), but its number boards light the moment
-- there is power -- they have no switch of their own in our model, they ARE "the
-- loco is electrically alive".
--------------------------------------------------------------------------
function Lights.newState()
    return {
        head   = Lights.OFF,   -- OFF | ON -- applies to the LEADING end
        cab    = false,        -- dome light
        boards = true,         -- number boards
    }
end

--------------------------------------------------------------------------
-- nextHead(l): where the switch WOULD land if you cycled it -- without moving it.
-- The cab radial menu spends ONE slice on the headlight and labels it with the
-- position the click LANDS on (vanilla's idiom: a car's slice reads "Headlights On"
-- when they are off). Label and command therefore have to come from the same answer,
-- or a slice could say one thing and do another; this is that answer.
--------------------------------------------------------------------------
function Lights.nextHead(l)
    return (((l and l.head) or 0) == Lights.OFF) and Lights.ON or Lights.OFF
end

--------------------------------------------------------------------------
-- normHead(v): ANY stored or received value, as one of the two positions this switch
-- now has. Every way a head position can arrive from outside this session goes through
-- here -- the save (md.rrHead), the wire (s.hd) and setHead -- because the value 2
-- (the old BRIGHT) is still out there in thousands of saves and on the wire of any
-- client or server that has not been updated yet, and "the headlight was on" is what
-- it means. Anything unrecognised is OFF: a switch is not a place to guess.
--------------------------------------------------------------------------
function Lights.normHead(v)
    v = tonumber(v)
    if v and v ~= Lights.OFF then return Lights.ON end
    return Lights.OFF
end

--------------------------------------------------------------------------
-- cycleHead(l): the switch, OFF <-> ON. What the F key does, and what a car's
-- headlight switch does in this game.
--------------------------------------------------------------------------
function Lights.cycleHead(l)
    l.head = Lights.nextHead(l)
    return l.head
end

--------------------------------------------------------------------------
-- setHead(l, mode): put the switch in a GIVEN position. A menu is a list of results,
-- not a lever: picking "on" must land on ON whatever the switch was doing before.
-- Returns the position the switch is in afterwards.
--------------------------------------------------------------------------
function Lights.setHead(l, mode)
    if not l then return nil end
    if mode == Lights.OFF or mode == Lights.ON then
        l.head = mode
    end
    return l.head
end

--------------------------------------------------------------------------
-- powered(eng): is there any bus voltage to run lights on?
-- A running engine always powers them (the auxiliary generator carries the load). A
-- dead one powers them off the battery for as long as there is any charge left in it --
-- there is no protected reserve, see the CUTOFF note in C. So the boards stay lit on a
-- bank far too weak to crank, which is honest: small incandescents ask very little, and
-- "she lights up but will not turn over" is a real locomotive's real symptom.
--------------------------------------------------------------------------
function Lights.powered(eng)
    if not eng then return false end
    if eng.running then return true end
    return (eng.battery or 0) > 0
end

--------------------------------------------------------------------------
-- effective(l, eng): what is ACTUALLY lit, after the power gate. Never mutates the
-- switches -- a flat battery doesn't flip the driver's switch back, it just stops
-- answering it, and the light returns by itself once the engine runs. Returns a state
-- table of the same shape as newState().
--------------------------------------------------------------------------
function Lights.effective(l, eng)
    if not (l and Lights.powered(eng)) then
        return { head = Lights.OFF, cab = false, boards = false }
    end
    return { head = l.head or Lights.OFF, cab = l.cab or false, boards = l.boards or false }
end

--------------------------------------------------------------------------
-- cabReadable(l, eng): is the cab dome actually lit -- the switch on AND the power gate
-- open. RR_LightsRender reads it to let a seated rider through vanilla's too-dark-to-read
-- test, which is vanilla's own car rule (IsoPlayer.tooDarkToRead:8532 passes anyone IN A
-- VEHICLE while the battery is not flat). No allocation: it is asked every tick a book is
-- being read.
--------------------------------------------------------------------------
function Lights.cabReadable(l, eng)
    return l ~= nil and l.cab == true and Lights.powered(eng)
end

--------------------------------------------------------------------------
-- draw(l, eng): battery draw in charge/s for the CURRENTLY LIT set. Zero while the
-- engine runs (the generator carries it) and zero when the power gate is shut -- and
-- zero for a loco nobody has touched, because the always-on number boards are free
-- (see DRAW_BOARDS in C). Everything billed here is a switch the driver moved, so a
-- locomotive left exactly as she was found loses nothing standing there.
--------------------------------------------------------------------------
function Lights.draw(l, eng)
    if eng and eng.running then return 0 end
    local e = Lights.effective(l, eng)
    local d = 0
    if e.head ~= Lights.OFF then d = d + C.DRAW_HEAD end
    if e.cab then d = d + C.DRAW_CAB end
    -- e.boards is deliberately NOT billed -- see DRAW_BOARDS in C. Everything charged
    -- for here is a switch the driver moved; the boards are not.
    return d
end

--------------------------------------------------------------------------
-- tick(l, eng, dt): spend one tick of battery on the lights. Mutates eng.battery
-- only (RR_Engine owns the battery; this is the one thing outside it that spends
-- charge, so it stays a plain subtraction rather than a new Engine entry point).
-- Returns true on the tick the lights JUST cut out, so the caller can tell the driver.
--------------------------------------------------------------------------
function Lights.tick(l, eng, dt)
    if not (l and eng) then return false end
    local was = Lights.powered(eng)
    local d = Lights.draw(l, eng) * (dt or 0)
    if d > 0 then
        eng.battery = clamp((eng.battery or 0) - d, 0, 1)
    end
    return was and not Lights.powered(eng)
end

--------------------------------------------------------------------------
-- emitters(l, eng, ctx): the light sources to place, as offsets ALONG THE ROUTE from
-- the loco's centre distance. The caller samples its spline at (centreDistance + dOff)
-- and puts an IsoLightSource there.
--
--   ctx.halfLen : half the body length in tiles (RR.Body.extents(size) / 2)
--   ctx.seatOff : the driver's seat, in the same route-distance space (+ toward the
--                 cab end) -- RR.Body.seatOffset(size). Where the dome light goes;
--                 0 (the default) puts it back in the middle of the long hood.
--   ctx.lead    : which end is leading, in ROUTE-DISTANCE sign: +1 = the end toward
--                 increasing distance, -1 = the other. (The loco is always POSED along
--                 the +distance tangent regardless of which way it is travelling, so
--                 "which end leads" is a property of the reverser/speed, not the pose.
--                 The caller passes it; nil/0 means "no end leads" -> no headlight,
--                 which is exactly right for a loco standing in neutral.)
--
-- Each emitter: { dOff, radius, r, g, b, kind }.
-- rgb are already engine-ready (tint * intensity * MAX_CH), i.e. pass straight to
-- IsoLightSource. kind is for the adapter's debug/logging only.
--------------------------------------------------------------------------
function Lights.emitters(l, eng, ctx)
    local out = {}
    local e   = Lights.effective(l, eng)
    local hl  = (ctx and ctx.halfLen) or 0
    local s   = (ctx and ctx.lead) or 0

    local function put(dOff, radius, color, intensity, kind)
        out[#out + 1] = {
            dOff   = dOff,
            radius = radius,
            r = color[1] * intensity * C.MAX_CH,
            g = color[2] * intensity * C.MAX_CH,
            b = color[3] * intensity * C.MAX_CH,
            kind = kind,
        }
    end

    -- Headlight: only on the leading end, and only if an end IS leading.
    if e.head ~= Lights.OFF and s ~= 0 then
        local beam = C.BEAM_BRIGHT
        -- The beam's origin is where its LIGHT starts, not where its first lamp stands:
        -- a light of radius r centred at d lights the ground from d - r, so the near
        -- lamp's own radius is added here. See BEAM_GAP in C -- moving the gap without
        -- this correction moves the lamp and leaves the lit ground where it was.
        local origin = hl + C.BEAM_GAP + ((beam[1] and beam[1][2]) or 0)
        for _, b in ipairs(beam) do
            local ahead, radius, intensity = b[1], b[2], b[3]
            put(s * (origin + ahead), radius, C.BEAM_COLOR, intensity, "beam")
        end
    end

    -- THE NUMBER BOARDS EMIT NOTHING, and this is where they used to (owner, 2026-08-26).
    -- Two IsoLightSources of radius 2 stood at the ends, half a tile in from nose and
    -- tail, laying a pool of light on the ballast -- and that is not a thing a number
    -- board does. A number board is a small lamp sealed inside a box behind translucent
    -- numerals: the NUMBER glows and the ground under it stays dark. What we had built
    -- was the one effect it does not have, while the effect it does have was missing
    -- entirely, because a painted digit on an IsoAnimal goes black with the rest of the
    -- model at dusk (PZ gives a non-vehicle model no emissive channel -- rr_loco.frag's
    -- header has the whole argument). So the boards moved OFF this list and INTO the
    -- texture: the digits are painted in key magenta by tools/make_boards_tex.py and the
    -- shader renders them full-bright. Being lit is now a property of which SKIN is
    -- bound, exactly as the headlight has been since 1.0 -- see Lights.SKIN below.
    --
    -- The switch state `boards` is NOT gone with them. It still means what it always
    -- meant -- "she is electrically alive" -- and it is now read by skin() instead of
    -- here, which is a better home for it: it decides what the locomotive LOOKS like,
    -- which is what a number board was ever for.

    -- Cab dome light: over the DRIVER'S SEAT, which is not the middle of the loco.
    -- This used to read `put(0, ...)` under the comment "the cab is at the loco's centre
    -- in our model" -- and it is not: the seat sits SEAT_ALONG_FRAC (0.22) of the body
    -- length toward the cab end, ~3.9 tiles on a 17.96-tile GP7, so a dome at dOff = 0
    -- lit the ground under the long hood while the cab it is named after stayed dark.
    -- The one visible effect left was the CAB lamp on the HUD, which is why the whole
    -- switch read as unimplemented.
    -- The offset is passed in (ctx.seatOff) rather than computed here, exactly like
    -- halfLen: this module owns no geometry, RR_Body does. `frame = "seat"` tells the
    -- adapter it may do better still -- place this one from the drawn pose, on the very
    -- square the rider is pinned to, instead of sampling the spline at that distance
    -- (which is a tile out through a 45-degree node, and a tile is the difference
    -- between lighting the driver and lighting the man-sized gap beside him).
    if e.cab then
        put((ctx and ctx.seatOff) or 0, C.CAB_RADIUS, C.CAB_COLOR, C.CAB_INTENSITY, "cab")
        out[#out].frame = "seat"
    end

    return out
end

--------------------------------------------------------------------------
-- THE VISIBLE LAMPS -- painted on the locomotive's own texture.
--
-- The IsoLightSource chain above lights the WORLD; it does nothing for the loco's own
-- model, which stays as dark as the night around it. PZ gives a non-vehicle model no
-- emissive channel at all: `animalEffect.frag` hard-clamps a lit model to its own albedo,
-- and the vehicle TextureLights path is a VehicleModelInstance field gated on
-- `effect.isVehicleShader()`. So a headlight has to be BOTH painted and specially shaded.
--
-- WE TRIED IT THE OTHER WAY, TWICE. The lens was a separate world entity carrying a
-- full-bright mesh. That fights the engine on every axis at once -- its own position, its
-- own grid square, its own depth sort -- and it lost: the lamp hung in mid-air off the
-- nose, then buried itself inside the hood, then jumped somewhere new on every toggle.
-- A headlight is part of the locomotive. So now it IS part of the locomotive: the twin
-- sealed-beam lenses are painted into the loco's texture (stamped in 3D, then carried
-- through the shattered UV atlas by a baked Generated-coordinate pass), and they can never
-- be in the wrong place because they are not placed at all.
--
-- Being LIT is then a property of WHICH TEXTURE IS BOUND, and swapping the skin is the one
-- per-instance channel PZ offers from Lua (AnimalVisual.setSkinTextureName +
-- resetModelNextFrame). The lit parts are painted in KEY MAGENTA; our shader
-- (42/media/shaders/rr_loco.frag) renders any magenta texel FULL-BRIGHT, ignoring the world
-- lighting. That is what makes a lamp actually bright at midnight rather than merely
-- painted.
--
-- THREE SKINS IS A HARD CEILING, AND IT IS WHAT COST THE DIM POSITION (2026-08-26). Four
-- states wanted a skin -- dead / alive / alive+headlight, times the old DIM -- and there is
-- no fourth channel to find. TintColour reaches the shader per instance and looked like the
-- way out; it is not, because in the world render path it comes from ModelInstance.tintR
-- (ModelInstance.java:48), a bare public field which nothing but the constructor and
-- reset() ever writes -- and reset() runs on every skin swap we make. Reaching into a raw
-- Java field every frame to save one lamp is a worse trade than dropping the lamp, so the
-- lamp was dropped: a vanilla car has no dim beam either.
--     DEAD   -> nothing lit at all: the bank is flat
--     BOARDS -> the number boards lit, both lenses dark glass
--     ON     -> the number boards AND both sealed beams
--
-- BOTH ENDS of the loco are painted, and both light together. The two ends are
-- geometrically near-identical, so nothing in the mesh says which one is "forward" --
-- lighting only the leading end would be a coin flip. It also halves the number of texture
-- variants and means the reverser never triggers a model rebuild.
--------------------------------------------------------------------------
Lights.SKIN = {
    DEAD   = "RR_LocoTest",
    BOARDS = "RR_LocoTest_boards",
    ON     = "RR_LocoTest_bright",
    -- THE CAB GLASS LIT (owner, 2026-10-16): while the dome burns her cab windows glow with
    -- the caboose's warm lamp light (rr_loco.frag's WINDOW_LIGHT; tools/make_cab_windows.py
    -- paints them). A twin of each powered skin; DEAD has none, the dome being gated on power
    -- like every lamp. So "three is a hard ceiling" above was a channel argument, not a count:
    -- a skin costs payload (~2.2 MB), and these two were judged worth it.
    BOARDS_CAB = "RR_LocoTest_boards_cab",
    ON_CAB     = "RR_LocoTest_bright_cab",
}

--------------------------------------------------------------------------
-- skin(l, eng): the texture the loco should be wearing right now. Follows effective(), so
-- a headlight the battery is refusing to answer shows dark glass, and the lamps come back
-- by themselves once the engine runs.
--
-- The DEAD skin is reached through `boards` rather than through the battery directly,
-- because effective() has already applied the power gate and this module keeps exactly one
-- copy of that rule.
--------------------------------------------------------------------------
function Lights.skin(l, eng)
    local e = Lights.effective(l, eng)
    if e.head ~= Lights.OFF then return e.cab and Lights.SKIN.ON_CAB or Lights.SKIN.ON end
    if e.boards then return e.cab and Lights.SKIN.BOARDS_CAB or Lights.SKIN.BOARDS end
    return Lights.SKIN.DEAD
end

--------------------------------------------------------------------------
-- headLabel(l, eng) / label(l, eng): short HUD strings. headLabel reports what is
-- REALLY happening, so a switch that the battery is refusing to answer reads "DEAD"
-- rather than lying about being on.
--------------------------------------------------------------------------
function Lights.headLabel(l, eng)
    local want = l and l.head or Lights.OFF
    if want == Lights.OFF then return "OFF" end
    if not Lights.powered(eng) then return "DEAD" end
    return "ON"
end

RR.Lights = Lights
return Lights
