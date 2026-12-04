--***********************************************************************
-- Railroader / RR_Calib  -- the per-direction alignment offset, as a WORLD fact
--
-- THE TABLE AND THE ARITHMETIC LIVE HERE, IN shared/, AND THE REASON IS A DEFECT
-- (owner, in game on the multiplayer testbed 2026-08-19: *"all the alignments of the
-- loco relative to the rails are wrong or simply absent -- on different headings she is
-- offset sideways from the rails"*).
--
-- Singleplayer applies this offset in RR_TrainEntity.applyPose and always has.
-- Multiplayer never did: RR_MPClient.poseOneUnit writes the interpolated pose straight
-- to the animal, and RR_ServerTrain.unitPose returns the raw spline point -- so the
-- multiplayer carbody was drawn up to 0.57 tiles off the rails, and by a DIFFERENT
-- amount on every heading, because this table is indexed by heading. The gap was
-- recorded at merge step M5 and never seen in game until that evening.
--
-- WHY THE FIX PUT IT IN shared/ RATHER THAN APPLYING IT AT DRAW TIME. The offset is a
-- property of the WORLD, not of the viewer (owner's call, 2026-08-19; the ~0.15-tile
-- disagreement recorded in the client file's history is put down to a mis-measured
-- calibration run rather than to zoom). A world property may be applied by the server,
-- and once the server applies it EVERYTHING lines up at once: the server's animals, the
-- collider chain it builds, the crush footprint, the obstacle gauge and the wire it
-- sends. The alternative -- correcting only where the model is drawn -- would have left
-- the physical wall half a tile from the visible plating for ever.
--
-- IT HAS TO BE APPLIED ON BOTH SIDES, AND HALF-DOING IT IS WORSE THAN NOT DOING IT.
-- There are exactly two places that turn (route, distance) into a pose:
--     server  RR_ServerTrain.unitPose   -- feeds the animals, the wall, the wire
--     client  RR_MPClient.splinePose    -- feeds prediction, extrapolation, rollback
-- If only the server applied it, the driver's predicted pose would disagree with every
-- authoritative snapshot by up to 0.57 tiles, for ever -- which is the exact shape of
-- the 468-line `prediction rollback: errD` storm from the beta of 2026-08-17. Both, or
-- neither.
--
-- Engine-free by rule 3, and that is what lets the server have it at all: normalize, a
-- dot product, and a blend of the two nearest rows. The numpad NUDGER that authors these
-- numbers is engine-bound and stays in client/RR_Calibrate.lua, which edits this table.
--
-- WHY PER-AXIS (not one local-frame constant): the rail GAUGE differs by orientation
-- (isometric sprites) and there is an isometric render shift that is its own function
-- of the track's orientation -- neither follows the "rotate a fixed local vector" law,
-- so a single constant cannot fit them. Rails are strictly 8-way, i.e. FOUR axes, so a
-- table of 4 rows is COMPLETE (every possible segment direction lies on one).
--
-- ONE ROW PER AXIS, NOT PER FACING (owner, in game 2026-10-19: *the caboose standing at
-- the Muldraugh depot sits a little off the rail line; coupled to the locomotive it
-- lines up*). Until then the table had EIGHT rows, one per signed heading, under a
-- header claiming "the shift flips with facing". It does not, and the table's own numbers
-- said so: N and S both carried a NEGATIVE ox, E and W the same oy (-0.650 twice, measured
-- in one session on 2026-10-17) -- a world-frame offset that does not care which way the
-- unit points, which is what a rail sprite drawn beside the integer tile coordinate IS.
-- What differed between a row and its opposite was the SESSION it was measured in: NE
-- (-0.070, re-measured 10-17) against SW (+0.106, from 07-30) is 0.25 tile across the
-- rails, and the depot caboose stands on a SW chord (RR_CabooseSpawn's site heading) while
-- the 800 reaches it heading NE. A standing cut therefore wore one session's number and the
-- train the other's, and coupling moved the car onto the train's route -- 0.25 tiles
-- sideways, onto the rails. The same thing happened to the locomotive herself on every
-- reversal (the route re-anchors facing the other way): 0.20 on a N-S straight.
-- So the heading is FOLDED onto its axis (Calib.axisOf) before the lookup, the blend
-- measures angles to AXES (|dot|), and the nudger writes a measurement made facing either
-- way into the one row. Values: the 2026-10-17 rows (N, NE, E/W) carry over; NW-SE was not
-- re-measured that day and is the mean of its two old rows.
--***********************************************************************

RR = RR or {}
local Calib = {}
RR.Calib = Calib

Calib.enabled = true
Calib.step    = 0.05
-- Baked calibration: one entry per rail direction. dx,dy = unit travel vector;
-- ox,oy,oz = world offset to add. Fill via the numpad tool + NUMPAD5 dump.
-- THE 2026-07-29 PASS WAS A UNIFORM OVERSHOOT -- read this before re-tuning anything.
-- Three cardinal rows were re-measured twice, in different sessions, at different places.
-- Every one went ~0.15 tile too far NORTH on 07-29 and came back on 07-30:
--
--     row   2026-07-20    2026-07-29        2026-07-30 (current)   cell rebuilt by 42.20?
--     N     -0.450        -0.600  seg 47    -0.500  seg 74         yes (38_31)
--     E     -0.450        -0.650  seg 50    -0.500  seg 50         YES (39_31)
--     W     -0.400        -0.550  seg 35    -0.400  seg 35         NO  (38_34, byte-identical)
--
-- B42.20 stable landed mid-day 2026-07-29 (world_*.lotpack mtime 18:35) and rebuilt 33 of
-- the 73 cells our routes pass through -- so for E and N the 07-20 numbers are stale by
-- definition, measured on a map that no longer exists. But the W row settles it: cell
-- 38_34 is byte-identical across the update, and W still swung -0.400 -> -0.550 -> -0.400.
-- The 07-29 calibration session ran at 20:27, i.e. AFTER the 18:35 rebuild, so its -0.650
-- and the next day's -0.500 are BOTH new-map readings and still disagree by 0.15.
-- => the map change is real but is NOT what moved these numbers. Something at SESSION
-- level shifted how far off the model looked -- prime suspect ZOOM, because in isometric
-- PZ all four cardinal offsets reduce to the same screen-VERTICAL correction (world
-- (0,-0.5) and (-0.5,0) raise the model by the same screen dy), so a fixed pixel-space
-- model offset would need a different WORLD compensation per zoom level, identically for
-- every direction. UNVERIFIED -- test by parking and changing zoom.
-- Until it is settled: re-tune at ONE reference zoom, and distrust a pass that moves
-- every row the same way. Separately, the rebuilt cells need a geometry re-check (the
-- authored polyline, not this table): see docs/ROADMAP.md.
-- 2026-10-17 PASS (owner, the reworked nudger): N, NE, E, W re-measured. Read the 07-29 note
-- above first: all four moved the SAME way on screen -- UP, by ~0.15 (N -0.15 west, E and W
-- -0.15/-0.25 north, NE -0.15 along (-1,-1)) -- and N/E/W landed on, or past, the 07-29 values
-- that the next day took back. S, SE, SW, NW are still the old numbers. If the loco now looks
-- LOW on the rows NOT re-measured, or high on these at another zoom, it is that session-level
-- shift again, not geometry.
-- ONE ROW PER TRACK AXIS (2026-10-19, see the header). dx,dy = the axis as a unit vector in
-- the canonical half (dy < 0, or dy == 0 and dx > 0: N, NE, E, NW); ox,oy,oz = the WORLD
-- offset, the same whichever way a unit faces along that axis. Retired signed rows, for the
-- record: S -0.450/0 (07-30) / SW +0.106/+0.106 (07-30; the depot caboose's 0.25) /
-- NW 0.530/-0.530 / SE 0.567/-0.565.
Calib.entries = {
    { dx =  0.0000, dy = -1.0000, ox = -0.650, oy =  0.000, oz = 0.000 },  -- N-S   (N 2026-10-17 @(12106,9356) seg 54 main)
    { dx =  0.7071, dy = -0.7071, ox = -0.070, oy = -0.070, oz = 0.000 },  -- NE-SW (NE 2026-10-17 @(11887,9506) seg 51 main)
    { dx =  1.0000, dy =  0.0000, ox =  0.000, oy = -0.650, oz = 0.000 },  -- E-W   (E @(11960,9463) seg 52 AND W @(11418,10422) seg 35, both 2026-10-17, both -0.650: the facing does not enter)
    { dx = -0.7071, dy = -0.7071, ox =  0.549, oy = -0.548, oz = 0.000 },  -- NW-SE (NOT re-measured 2026-10-17: mean of the old NW and SE rows; re-measure facing either way)
}

local function normalize(x, y)
    local l = math.sqrt(x * x + y * y)
    if l < 1e-6 then return 0, 0 end
    return x / l, y / l
end

-- axisOf(dx, dy) -> the unit AXIS a heading lies on, folded into the canonical half
-- (dy < 0, or dy == 0 and dx > 0). A unit facing N and one facing S answer the same vector;
-- (0, 0) for no heading. This is the key of the table.
function Calib.axisOf(dx, dy)
    local x, y = normalize(dx, dy)
    if y > 1e-9 or (math.abs(y) <= 1e-9 and x < 0) then x, y = -x, -y end
    return x, y
end

-- The TWO rows whose AXIS lies nearest the heading, nearest first. The measure is |dot|:
-- a heading and its opposite are the same distance from every axis, which is the whole
-- rule (a row is never the other facing's row).
local function twoNearest(dx, dy)
    local e1, d1, e2, d2 = nil, -2, nil, -2
    for _, e in ipairs(Calib.entries) do
        -- Over the row's own length: the table carries 4 decimals, and a (0.7071, -0.7071)
        -- row is 0.99999 long -- unnormalised, a heading exactly on it read 0.26 deg off,
        -- and the blend below then weighed in a hair of the neighbouring axis.
        local len = math.sqrt(e.dx * e.dx + e.dy * e.dy)
        local dot = (len > 1e-9) and (math.abs(e.dx * dx + e.dy * dy) / len) or 0
        if dot > d1 then
            e2, d2 = e1, d1
            e1, d1 = e, dot
        elseif dot > d2 then
            e2, d2 = e, dot
        end
    end
    return e1, d1, e2, d2
end

-- rowFor(dx, dy [, minDot]) -> the row of the axis a heading lies on, or nil when the
-- heading is further than acos(minDot) (default ~3 deg) from every axis -- mid-corner.
-- The nudger's lookup: a measurement made facing S lands in the N-S row.
function Calib.rowFor(dx, dy, minDot)
    local x, y = normalize(dx, dy)
    if x == 0 and y == 0 then return nil end
    local e1, d1 = twoNearest(x, y)
    if e1 and d1 >= (minDot or 0.9986) then return e1 end
    return nil
end

-- Read by applyPose. Returns the world (ox,oy,oz) render offset for a travel
-- direction -- either facing along a straight gets that straight's row exactly.
-- BETWEEN two axes (i.e. mid-turn) it INTERPOLATES the two nearest rows by angle, so
-- the offset transitions smoothly instead of snapping at the 22.5-deg boundary (that
-- snap was the sideways jump on turns).
function Calib.offsetFor(dirX, dirY)
    if not Calib.enabled or #Calib.entries == 0 then return 0, 0, 0 end
    local dx, dy = normalize(dirX, dirY)
    if dx == 0 and dy == 0 then return 0, 0, 0 end     -- no heading: nobody's row
    local e1, d1, e2, d2 = twoNearest(dx, dy)
    if not e1 then return 0, 0, 0 end
    -- Exactly on an axis, or no second row: use it as-is. The threshold is a hair, not the
    -- old 0.9995 (1.8 deg): that one returned the row unblended inside 1.8 deg and the
    -- blend a degree further out already weighed 2 deg of the next axis -- a 0.08-tile
    -- step at every straight's end between N-S and NW-SE, where the rows differ by 1.2.
    if d1 >= 1 - 1e-7 or not e2 then
        return e1.ox, e1.oy, e1.oz or 0
    end
    -- Mid-turn: blend the two nearest by angular proximity (closer -> heavier).
    local a1 = math.acos(d1 > 1 and 1 or d1)   -- angle to e1 (rad)
    local a2 = math.acos(d2 > 1 and 1 or d2)   -- angle to e2
    local tot = a1 + a2
    if tot < 1e-6 then return e1.ox, e1.oy, e1.oz or 0 end
    local w1, w2 = a2 / tot, a1 / tot           -- weights sum to 1
    return w1 * e1.ox + w2 * e2.ox,
           w1 * e1.oy + w2 * e2.oy,
           w1 * (e1.oz or 0) + w2 * (e2.oz or 0)
end

print("[Railroader] RR_Calib.lua: loaded OK -- " .. #Calib.entries .. " baked track axes (either facing); applied by BOTH the server and the client.")

-- Returned as well as hung on RR, so the suite (and the server, which requires it by
-- name) can take it the ordinary way.
return Calib
