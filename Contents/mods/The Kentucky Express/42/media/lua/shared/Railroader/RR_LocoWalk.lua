--***********************************************************************
-- Railroader / RR_LocoWalk -- WALKING ON THE LOCOMOTIVE: her walkways, the four corner ladders, the
-- steps up to the cab landings, the two cab doorways and the cab floor (Task 3.H stage W1, owner
-- 2026-11-01: "walk the walkways, climb by the steps as on the caboose, into the cab through the two
-- doors, also while she moves, in iso and in 3D"). docs/LOCO_WALK_DESIGN.md is the write-up.
--
-- PURE. No engine call anywhere (hard rule 3). It is RR_CarInterior's zone idea -- a walker is held in
-- a union of rectangles in the unit's own frame, passing from one to the next only where two overlap --
-- written for a SHAPE THE CABOOSE'S CODE CANNOT DESCRIBE: the caboose is symmetric about its middle and
-- RR_CarInterior builds its zones from a handful of numbers; her cab sits 3.7 m off centre, her two
-- sides differ (the landing behind the cab is 1.19 m on one flank and 0.20 m on the other), and her
-- doors are in the cab's END walls on opposite flanks. So the zones are an explicit, measured LIST
-- here, and RR_CarInterior is not touched (zero risk to a caboose already accepted in game).
--
-- THE FRAME is RR_CarInterior's: u along her facing (model -Y, her nose = the short hood), w along
-- (dirY, -dirX) = model +X. Mesh metres -> tiles x S (RENDER_MULT 1.5 x size 0.7 = 1.05), heights in
-- LEVELS (tiles / sqrt 6). Every number below is in MESH METRES, measured off the FBX, and converted
-- once in geom(); a re-measured mesh changes the table, never the code.
--
-- WHAT WAS MEASURED (tools/retopo/RR_LocoBody.fbx, the shipped body; docs/3d/RR_LocoCAB.rar, the
-- artist's cab set, 2026-11-01):
--   deck (walkways, end platforms, pilots)  Z 1.622 (1.59 between the hood ends -- 3 cm, ignored)
--   walkways      |X| 0.954 (the hood's face) .. 1.56 (the deck's edge, the handrail), Y -7.26 .. 7.25
--   raised landings beside the short hood, both flanks, Z 2.298: Y -6.57 .. -4.738 (the cab's front
--                 wall), |X| 0.96 .. 1.53; behind the cab Y -2.741 .. -1.56 on +X, -2.741 .. -2.54 on -X
--   steps up to them (one tread, Z 1.954, half way): Y -6.81 .. -6.58 in front, -1.55 .. -1.32 (+X) /
--                 -2.55 .. -2.29 (-X) behind -- walked as a RAMP, like vanilla's stairs
--   corner ladders, four: treads Z 0.50 / 0.84 / 1.20 stepping INWARD as they rise (X 1.19-1.40,
--                 1.02-1.23, 0.93-1.14), Y |7.28 .. 7.85| -- entered from the FLANK beside the pilot,
--                 topping out on the pilot deck (|X| < 0.97, |Y| 7.25 .. 7.87). The line through the
--                 three tread middles meets the deck at |X| 0.894 and the rail at 1.497.
--   cab           floor Z 2.327, inner walls |X| 1.507, Y -4.727 .. -2.752 (RR_LocoInt)
--   doorways      the artist's two leaves, as delivered: door "F" X 1.007..1.458 in the FRONT wall,
--                 door "R" -1.464..-1.014 in the REAR wall. In game model +X is her LEFT, so that is door 1
--                 front-left and door 2 rear-right (owner, 2026-11-01, docs/GP7-doors1.png; the stand on
--                 the right towards the short hood). Door R opens onto the body's SHORT -X rear landing
--                 (0.20 m) and straight down its step.
--   furniture     RR_LocoInt's components standing on the floor, as delivered: the two seats with
--                 their backs and pedestals, the control stand, the brake stand, the hand-brake post,
--                 the panel on the rear wall. A thing starting 0.6 m above the floor is not an obstacle
--                 (the caboose's rule; the box on the front wall at Z 3.23).
--
-- Z NEAR A WHOLE LEVEL. The cab floor is 0.9975 of a level and the landings 0.985: under 1.0, so every
-- math.floor(z) still says level 0 -- but only just. CAB_Z_MAX holds a stander at most there (a knob,
-- in case the engine treats a body this close to the next level as on it; RR_Body.SEAT_Z_MAX 0.92 is
-- the SEATED driver's, a different number for a different reason).
--***********************************************************************

RR = RR or {}
local LW = {}
RR.LocoWalk = LW

LW.C = {
    BODY_R    = 0.30,   -- a character's half-width against a wall (RR_CarInterior's)
    RAIL_R    = 0.15,   -- against a handrail (RR_CarInterior.C.RAIL_R)
    JAMB_R    = 0.08,   -- against a cab door's jamb: the doorway is 0.47 tiles, at the caboose's 0.12
                        --   his centre would have 0.23 of it; at 0.08 it has 0.31
    OVERLAP   = 0.10,   -- how far zones that meet overlap, so a body passes from one to the next
    MOUTH     = 0.75,   -- tiles of level ground past a ladder's foot that still belong to it: must
                        --   reach past her hull keep-out (|w| 1.87 + the 0.30 pad) or the clamp throws
                        --   a man off the bottom rung before he can step on
    CAB_R     = 0.18,   -- against the cab's own walls, and
    FURN_R    = 0.15,   -- against its furniture: the cab is a cupboard -- door R opens 0.46 m in front
                        --   of the engineer's seat back (the artist's model), and at BODY_R nobody could
                        --   step between the two; a body is narrower than its walking clearance outdoors
    SLIDE_MAX = 0.20,   -- the corner slide (RR_CarInterior.cornerSlide), 0 = off
    CAB_Z_MAX = 0.995,  -- the highest z a STANDING body is held at (levels above her z)
    MAX_STEP  = 0.12,   -- the largest height change between two positions a walk may produce (tests)
    -- THE CAB IS NOT WALKED (owner, 2026-11-01): getting in through a door SEATS him (singleplayer: the
    -- driver's seat; multiplayer: the driver's or the next free passenger seat, as boarding does now),
    -- and getting out is a choice of door on the radial, which puts him on that door's landing. Iso and
    -- 3D alike. The cab and doorway zones stay measured (a later 3D walk can switch this on); while it
    -- is false rects() leaves them out, so a walker can reach a door but never step through it.
    CAB_WALK  = false,
    EXIT_OUT  = 0.45,   -- tiles out from the cab wall a man leaving by a door is put down (on the landing)
}

-- her size scale: tiles per mesh metre (RR_Body: RENDER_MULT 1.5 x animal size 0.7)
LW.SIZE = 0.7
LW.TILES_PER_LEVEL = 2.44949

-- MESH METRES. Heights first, then the rectangles. A zone is
--   { id, kind, y0, y1, x0, x1, e = { yLo, yHi, xLo, xHi }, h = Z | ramp = {ax, a0, z0, a1, z1},
--     door = "F"|"R" (walkable only while that door is open), mouth = "xHi"|"xLo" (walking out past
--     that edge is walking off onto the ground), roof = true (under her roof) }
-- e: what each edge IS, i.e. how far a body's centre keeps off it: "W" wall (BODY_R), "R" handrail
--    (RAIL_R), "J" door jamb (JAMB_R), "C" the cab's own wall (CAB_R), "O" open (the zone runs on into the next, -OVERLAP/2),
--    "M" mouth (runs on MOUTH past the edge onto level ground).
LW.MESH = {
    DECK = 1.622, LAND = 2.298, CAB = 2.327,
    HOOD = 0.954,   -- the hoods' side faces |X| (the walkway's inner edge): what hides a man on the far walkway
    LADDER = { xTop = 0.894, xFoot = 1.497 },
    EDGE = 1.56,    -- the deck's outer edge |X| (the walkway handrail): her plating, for a jump's landing (W4)
}

local M = LW.MESH
local function ramp(ax, a0, z0, a1, z1) return { ax = ax, a0 = a0, z0 = z0, a1 = a1, z1 = z1 } end

-- the zones, in LOOKUP ORDER (heightAt takes the first raw rectangle holding a point, so the specific
-- ones come first: the cab and its doorways, then the landings and their steps, then the deck)
LW.ZONES = {
    { id = "cab", kind = "cab", y0 = -4.727, y1 = -2.752, x0 = -1.507, x1 = 1.507,
      e = { "C", "C", "C", "C" }, h = M.CAB, roof = true },
    -- door F: +X (her left), the FRONT wall (outer face Y -4.738, inner -4.727), onto the +X front landing
    { id = "doorF", kind = "door", door = "F", y0 = -5.15, y1 = -4.40, x0 = 1.007, x1 = 1.458,
      e = { "O", "O", "J", "J" }, ramp = ramp("y", -4.738, M.LAND, -4.727, M.CAB), roof = true },
    -- door R: -X (her right), the REAR wall (outer -2.741, inner -2.752), onto the short -X rear landing
    { id = "doorR", kind = "door", door = "R", y0 = -3.00, y1 = -2.60, x0 = -1.464, x1 = -1.014,
      e = { "O", "O", "J", "J" }, ramp = ramp("y", -2.752, M.CAB, -2.741, M.LAND), roof = true },
    -- the landings beside the short hood (both flanks; door F opens onto the -X one)
    { id = "flandP", kind = "land", y0 = -6.57, y1 = -4.738, x0 = 0.96, x1 = 1.53,
      e = { "O", "W", "W", "R" }, h = M.LAND },
    { id = "flandN", kind = "land", y0 = -6.57, y1 = -4.738, x0 = -1.53, x1 = -0.96,
      e = { "O", "W", "R", "W" }, h = M.LAND },
    -- the landing behind the cab: +X only (on -X it is 0.20 m deep -- too shallow for a body, so that
    -- flank's step runs up to the cab wall instead)
    { id = "rlandP", kind = "land", y0 = -2.741, y1 = -1.56, x0 = 0.96, x1 = 1.53,
      e = { "W", "O", "W", "R" }, h = M.LAND },
    -- door R's sill: the 0.20 m -X landing and its step as one ramp, the doorway's width; a jamb's radius
    -- at the wall (it still overlaps the doorway, and never reaches into the cab) and open to the walkway
    { id = "rlandN", kind = "land", y0 = -2.741, y1 = -2.29, x0 = -1.464, x1 = -1.014,
      e = { "J", "O", "J", "J" }, ramp = ramp("y", -2.54, M.LAND, -2.29, M.DECK) },
    -- the steps between the deck and the landings, walked as ramps
    -- (the inner edge is the hood's side face since W2's second pass: measured from 0.70, it reached in
    -- under the corner of the short hood's pointed end -- see WEDGES)
    { id = "fstepP", kind = "step", y0 = -6.81, y1 = -6.57, x0 = 0.954, x1 = 1.55,
      e = { "O", "O", "W", "R" }, ramp = ramp("y", -6.81, M.DECK, -6.57, M.LAND) },
    { id = "fstepN", kind = "step", y0 = -6.81, y1 = -6.57, x0 = -1.55, x1 = -0.954,
      e = { "O", "O", "R", "W" }, ramp = ramp("y", -6.81, M.DECK, -6.57, M.LAND) },
    { id = "rstepP", kind = "step", y0 = -1.56, y1 = -1.32, x0 = 0.97, x1 = 1.52,
      e = { "O", "O", "W", "R" }, ramp = ramp("y", -1.56, M.LAND, -1.32, M.DECK) },
    { id = "rstepN", kind = "step", y0 = -2.741, y1 = -2.29, x0 = -1.52, x1 = -0.97,
      e = { "W", "O", "R", "W" }, ramp = ramp("y", -2.54, M.LAND, -2.29, M.DECK) },
    -- the walkways along the hoods
    -- the four corner ladders, down to the flank (P/N = +X/-X, F/B = the short-hood / long-hood end).
    -- W2's THIRD pass (owner, in game 2026-11-01, two screenshots): the corner surface of the second pass is
    -- gone. Its mouth ran the whole length of the ladder, so by the walkway's end -- where that surface stood
    -- at deck height -- a man walked out past the flank and STOOD IN THE AIR beside her. The ladder is the
    -- treads again: a RAMP ACROSS her, deck at |X| 0.894 (where the line through the three tread middles meets
    -- the deck) down to the ground at the flank (|X| 1.497), the mouth past it level ground -- so wherever a man
    -- leaves it for the ground he is on the ground. Along her (|Y| 7.28 .. 7.85, the treads' own run; the far
    -- edge the end railing, a jamb's radius) it is level.
    --   THE WALKWAY RUNS ON TO IT ONE WAY (`noBack`): walking straight on along the walkway's end he is on the
    --   ladder the moment his centre crosses onto it, at the height of the tread under him (a drop, on
    --   purpose: "instantly onto the step's Z"); from the ladder there is no stepping back sideways onto the
    --   walkway -- up is straight up the ladder, onto the pilot deck ("back up only straight, sideways off the
    --   ladder no longer"). The ladders come BEFORE the walkways in this list, so where the two overlap he is
    --   on the ladder (heightAt and walk both take the first zone holding him).
    { id = "ladPF", kind = "ladder", y0 = -7.85, y1 = -7.28, x0 = 0.85, x1 = 1.497, mouth = "xHi", noBack = "walk",
      e = { "J", "O", "O", "M" }, ramp = ramp("x", M.LADDER.xTop, M.DECK, M.LADDER.xFoot, 0) },
    { id = "ladNF", kind = "ladder", y0 = -7.85, y1 = -7.28, x0 = -1.497, x1 = -0.85, mouth = "xLo", noBack = "walk",
      e = { "J", "O", "M", "O" }, ramp = ramp("x", -M.LADDER.xTop, M.DECK, -M.LADDER.xFoot, 0) },
    { id = "ladPB", kind = "ladder", y0 = 7.28, y1 = 7.85, x0 = 0.85, x1 = 1.497, mouth = "xHi", noBack = "walk",
      e = { "O", "J", "O", "M" }, ramp = ramp("x", M.LADDER.xTop, M.DECK, M.LADDER.xFoot, 0) },
    { id = "ladNB", kind = "ladder", y0 = 7.28, y1 = 7.85, x0 = -1.497, x1 = -0.85, mouth = "xLo", noBack = "walk",
      e = { "O", "J", "M", "O" }, ramp = ramp("x", -M.LADDER.xTop, M.DECK, -M.LADDER.xFoot, 0) },
    -- the walkways' END edges are OPEN since W2's second pass (owner, 2026-11-01: "from the side walkways
    -- straight on, toward the end, onto the ladder -- not round by the end platform"): each runs on into
    -- its corner ladder
    { id = "walkP", kind = "walk", y0 = -1.32, y1 = 7.25, x0 = 0.954, x1 = 1.56,
      e = { "O", "O", "W", "R" }, h = M.DECK },
    { id = "walkN", kind = "walk", y0 = -2.29, y1 = 7.25, x0 = -1.56, x1 = -0.954,
      e = { "O", "O", "R", "W" }, h = M.DECK },
    { id = "fwalkP", kind = "walk", y0 = -7.26, y1 = -6.81, x0 = 0.94, x1 = 1.56,
      e = { "O", "O", "O", "R" }, h = M.DECK },
    { id = "fwalkN", kind = "walk", y0 = -7.26, y1 = -6.81, x0 = -1.56, x1 = -0.94,
      e = { "O", "O", "R", "O" }, h = M.DECK },
    -- the ends: across the deck in front of each hood (open to both walkways), and the pilot deck between
    -- the ladders -- out to |X| 0.894, where the ladders' ramp leaves the deck, so the two heights agree
    -- wherever the pilot and a ladder overlap (the pilot deck itself runs on to 0.97: the ladder's top)
    { id = "fcross", kind = "end", y0 = -7.26, y1 = -6.60, x0 = -0.97, x1 = 0.97,
      e = { "R", "W", "O", "O" }, h = M.DECK },   -- to the pilot through the pilot's own open edge
    { id = "fpilot", kind = "end", y0 = -7.87, y1 = -7.10, x0 = -0.894, x1 = 0.894,
      e = { "R", "O", "O", "O" }, h = M.DECK },
    { id = "rcross", kind = "end", y0 = 6.56, y1 = 7.25, x0 = -1.56, x1 = 1.56,
      e = { "W", "R", "R", "R" }, h = M.DECK },
    { id = "rpilot", kind = "end", y0 = 7.00, y1 = 7.87, x0 = -0.894, x1 = 0.894,
      e = { "O", "R", "O", "O" }, h = M.DECK },
}

-- the cab's furniture, as delivered (mesh metres; top in metres)
LW.FURNITURE = {
    { id = "seatEngineer", x0 = -1.357, x1 = -0.944, y0 = -3.809, y1 = -3.213, top = 3.158 },
    { id = "seatFireman",  x0 = 0.866, x1 = 1.420, y0 = -3.477, y1 = -2.910, top = 3.158 },
    { id = "stand",        x0 = -0.770, x1 = -0.243, y0 = -4.318, y1 = -3.725, top = 3.551 },
    { id = "brakeStand",   x0 = -1.213, x1 = -0.818, y0 = -4.577, y1 = -4.182, top = 3.170 },
    { id = "post",         x0 = -0.650, x1 = -0.477, y0 = -3.660, y1 = -3.460, top = 3.079 },
    { id = "rearPanel",    x0 = -0.920, x1 = 0.903, y0 = -2.867, y1 = -2.752, top = 4.293 },
}

-- THE HOODS' POINTED ENDS (W2's second pass, owner 2026-11-01: "the rear hood's sharp visor has no
-- collider, he walks right through it"). Both hood ends are a WEDGE from the deck up to the roof, measured
-- off RR_LocoBody.fbx: the long hood's tip is flat at |Y| 7.241 for |X| <= 0.20 and falls 0.92 per metre to
-- the hood's face at |X| 0.954 (Y 6.59); the short hood's tip is flat at 7.26 for |X| <= 0.25 and falls
-- 0.945 per metre to 6.60. The end platforms were measured as a FLAT face at 6.56 / 6.60, so their zones
-- ran straight through the wedge. A wedge is a convex polygon (mesh metres, any winding); a body's centre
-- is kept BODY_R off it (pushWedges), on every zone. The pilot deck in front of each tip still joins the
-- two corners: 0.64 m between the tip and the end railing.
LW.WEDGES = {
    { id = "rear",  pts = { { -0.954, 6.40 }, { 0.954, 6.40 }, { 0.954, 6.59 }, { 0.20, 7.241 }, { -0.20, 7.241 }, { -0.954, 6.59 } } },
    { id = "front", pts = { { -0.954, -6.40 }, { -0.954, -6.60 }, { -0.25, -7.26 }, { 0.25, -7.26 }, { 0.954, -6.60 }, { 0.954, -6.40 } } },
}
LW.C.EXIT_H = 0.25   -- levels: the highest a ladder's surface may stand where a man steps off it onto the ground
                     --   (and where one standing on the ground there is taken on): the lower treads, ~0.6 m

-- the doors themselves, as delivered: hinge in plan, leaf length, which wall
LW.DOORS = {
    F = { hingeX = 1.458, hingeY = -4.7323, leafTo = 1.007, wallY = -4.738, side = 1 },
    R = { hingeX = -1.4641, hingeY = -2.7464, leafTo = -1.014, wallY = -2.741, side = -1 },
}

--------------------------------------------------------------------------
-- the geometry in TILES and LEVELS
--------------------------------------------------------------------------
local function radius(kind)
    local C = LW.C
    if kind == "W" then return C.BODY_R end
    if kind == "R" then return C.RAIL_R end
    if kind == "J" then return C.JAMB_R end
    if kind == "C" then return C.CAB_R end
    if kind == "M" then return -C.MOUTH end
    return -C.OVERLAP / 2
end

local cache = {}

-- geom(size) -> { zones = { {id, kind, u0,u1,w0,w1 (raw), cu0,cu1,cw0,cw1 (a body's centre), h, rp,
--   door, mouth, roof} }, furniture = { {id, u0,u1,w0,w1} }, cab = zone, doors = {F, R}, S, LV }
-- Cached per size; the knobs in LW.C are read when it is built (LW.rebuild() after changing one).
function LW.geom(size)
    size = tonumber(size) or LW.SIZE
    local g = cache[size]
    if g then return g end
    local S = 1.5 * size
    local LV = S / LW.TILES_PER_LEVEL
    g = { zones = {}, furniture = {}, doors = {}, S = S, LV = LV }
    for _, z in ipairs(LW.ZONES) do
        -- u = -Y S, w = X S: the y-edges swap (yHi is the u0 edge)
        local q = { id = z.id, kind = z.kind, door = z.door, mouth = z.mouth, roof = z.roof == true, noBack = z.noBack,
                    u0 = -z.y1 * S, u1 = -z.y0 * S, w0 = z.x0 * S, w1 = z.x1 * S }
        local eyLo, eyHi, exLo, exHi = z.e[1], z.e[2], z.e[3], z.e[4]
        q.cu0 = q.u0 + radius(eyHi); q.cu1 = q.u1 - radius(eyLo)
        q.cw0 = q.w0 + radius(exLo); q.cw1 = q.w1 - radius(exHi)
        if z.h then q.h = z.h * LV
        else
            local r = z.ramp
            if r.ax == "y" then q.rp = { ax = "u", a0 = -r.a0 * S, a1 = -r.a1 * S }
            else q.rp = { ax = "w", a0 = r.a0 * S, a1 = r.a1 * S } end
            q.rp.z0, q.rp.z1 = r.z0 * LV, r.z1 * LV
        end
        if q.cu1 > q.cu0 + 1e-9 and q.cw1 > q.cw0 + 1e-9 then g.zones[#g.zones + 1] = q end
        if z.kind == "cab" then g.cab = q end
    end
    g.wedges = {}
    for _, wd in ipairs(LW.WEDGES or {}) do
        local pts, cu, cw = {}, 0, 0
        for _, pt in ipairs(wd.pts) do
            pts[#pts + 1] = { -pt[2] * S, pt[1] * S }
            cu, cw = cu + pts[#pts][1], cw + pts[#pts][2]
        end
        g.wedges[#g.wedges + 1] = { id = wd.id, pts = pts, cu = cu / #pts, cw = cw / #pts }
    end
    for _, f in ipairs(LW.FURNITURE) do
        g.furniture[#g.furniture + 1] = { id = f.id, u0 = -f.y1 * S, u1 = -f.y0 * S, w0 = f.x0 * S, w1 = f.x1 * S,
                                          top = f.top * LV }
    end
    for k, d in pairs(LW.DOORS) do
        g.doors[k] = { id = k, hu = -d.hingeY * S, hw = d.hingeX * S, leaf = (d.leafTo - d.hingeX) * S,
                       wallU = -d.wallY * S, side = d.side }
    end
    cache[size] = g
    return g
end

function LW.rebuild() cache = {} end

--------------------------------------------------------------------------
-- heights
--------------------------------------------------------------------------
local function rawHolds(q, u, w)
    return u >= q.u0 - 1e-9 and u <= q.u1 + 1e-9 and w >= q.w0 - 1e-9 and w <= q.w1 + 1e-9
end
local function centreHolds(q, u, w)
    return u >= q.cu0 - 1e-9 and u <= q.cu1 + 1e-9 and w >= q.cw0 - 1e-9 and w <= q.cw1 + 1e-9
end
local function mouthHolds(q, u, w)
    -- the mouth: the raw rect run on MOUTH past its mouth edge
    if not q.mouth then return false end
    local m = LW.C.MOUTH
    if u < q.u0 - 1e-9 or u > q.u1 + 1e-9 then return false end
    if q.mouth == "xHi" then return w >= q.w0 and w <= q.w1 + m end
    return w <= q.w1 and w >= q.w0 - m
end

-- zoneHeightOf(q, u, w): the height (levels above her z) of zone q at (u, w); a ramp is clamped to its
-- two ends, so the mouth past a ladder's foot is level ground (0)
function LW.zoneHeightOf(q, u, w)
    if q.h then return q.h end
    local r = q.rp
    local a = (r.ax == "u") and u or w
    local span = r.a1 - r.a0
    local k = (math.abs(span) > 1e-12) and ((a - r.a0) / span) or 0
    if k < 0 then k = 0 elseif k > 1 then k = 1 end
    return r.z0 + (r.z1 - r.z0) * k
end

-- heightAt(g, u, w) -> levels above her z a man stands at here, or nil (off her). On the raw geometry,
-- no body radius ("what is under this point"), the doors' openness not asked.
function LW.heightAt(g, u, w)
    for _, q in ipairs(g.zones) do
        -- the centre rect too: an open edge runs a little past the raw one, onto the next zone
        if rawHolds(q, u, w) or centreHolds(q, u, w) or mouthHolds(q, u, w) then
            local h = LW.zoneHeightOf(q, u, w)
            local cap = LW.C.CAB_Z_MAX
            if cap and h > cap then h = cap end
            return h, q
        end
    end
    return nil
end

function LW.inCab(g, u, w) return g.cab ~= nil and rawHolds(g.cab, u, w) end

-- sheltered(g, u, w): under her roof (the cab and its doorways) -- the walkways are open air
function LW.sheltered(g, u, w)
    for _, q in ipairs(g.zones) do
        if q.roof and rawHolds(q, u, w) then return true end
    end
    return false
end

--------------------------------------------------------------------------
-- the walk
--------------------------------------------------------------------------
-- rects(g, openF, openR) -> the centre rectangles a body may stand in (doors only while open). The
-- list is cached per (g, openF, openR); the rects carry u0..w1 = the CENTRE bounds, the shape
-- RR_CarInterior.cornerSlide reads.
-- `cab` (W5, 2026-11-02): true = the cab and its doorways are walkable whatever CAB_WALK says -- the
-- ZOMBIES' set (RR_LocoBoard): a zombie goes into the cab to the seated driver; the man never walks it.
function LW.rects(g, openF, openR, cab)
    local walkCab = (cab == true) or LW.C.CAB_WALK == true
    local key = (openF and "F" or "-") .. (openR and "R" or "-") .. (walkCab and "c" or "")
    g._rects = g._rects or {}
    local out = g._rects[key]
    if out then return out end
    out = {}
    for _, q in ipairs(g.zones) do
        local open = walkCab or (q.kind ~= "cab" and q.kind ~= "door")
        if open and q.door == "F" then open = openF == true elseif open and q.door == "R" then open = openR == true end
        if open then
            out[#out + 1] = { id = q.id, kind = q.kind, mouth = q.mouth, noBack = q.noBack, zone = q,
                              u0 = q.cu0, u1 = q.cu1, w0 = q.cw0, w1 = q.cw1 }
        end
    end
    g._rects[key] = out
    return out
end

local function inRect(r, u, w) return u >= r.u0 and u <= r.u1 and w >= r.w0 and w <= r.w1 end
local function clampRect(r, u, w)
    return math.max(r.u0, math.min(r.u1, u)), math.max(r.w0, math.min(r.w1, w))
end
local function overlaps(a, b) return a.u0 <= b.u1 and b.u0 <= a.u1 and a.w0 <= b.w1 and b.w0 <= a.w1 end
LW.overlaps = overlaps
-- mayPass(a, b): may a walker step from rect a into rect b? Not from a ladder back onto a walkway (noBack)
local function mayPass(a, b) return not (a and b and a.noBack and a.noBack == b.kind) end
LW.mayPass = mayPass

-- zoneOf(g, u, w, openF, openR) -> the centre rect holding (u, w), or nil
function LW.zoneOf(g, u, w, openF, openR, cab)
    for _, r in ipairs(LW.rects(g, openF, openR, cab)) do
        if inRect(r, u, w) then return r end
    end
    return nil
end

-- furniture: a body's centre is kept FURN_R off every piece, inside the cab's own centre rect. The
-- nearest free point of a union of rectangles lies on their edge lines (RR_CarInterior.pushFurniture).
local function inFurniture(g, u, w)
    local r = LW.C.FURN_R
    for _, f in ipairs(g.furniture) do
        if u > f.u0 - r + 1e-9 and u < f.u1 + r - 1e-9 and w > f.w0 - r + 1e-9 and w < f.w1 + r - 1e-9 then return true end
    end
    return false
end
LW.inFurniture = inFurniture

function LW.pushFurniture(g, u, w)
    if not inFurniture(g, u, w) then return u, w end
    local r, c = LW.C.FURN_R, g.cab
    local us, ws = { u }, { w }
    for _, f in ipairs(g.furniture) do
        us[#us + 1] = f.u0 - r; us[#us + 1] = f.u1 + r
        ws[#ws + 1] = f.w0 - r; ws[#ws + 1] = f.w1 + r
    end
    local best, bu, bw = nil, u, w
    for _, cu in ipairs(us) do
        if cu >= c.cu0 and cu <= c.cu1 then
            for _, cw in ipairs(ws) do
                if cw >= c.cw0 and cw <= c.cw1 then
                    local d = (cu - u) ^ 2 + (cw - w) ^ 2
                    if (best == nil or d < best) and not inFurniture(g, cu, cw) then best, bu, bw = d, cu, cw end
                end
            end
        end
    end
    return bu, bw
end

-- the hood ends' wedges: a body's centre is kept BODY_R off each convex polygon
local function nearestOnSeg(au, aw, bu, bw, u, w)
    local du, dw = bu - au, bw - aw
    local l2 = du * du + dw * dw
    local k = (l2 > 1e-12) and (((u - au) * du + (w - aw) * dw) / l2) or 0
    if k < 0 then k = 0 elseif k > 1 then k = 1 end
    return au + du * k, aw + dw * k
end
local function insidePoly(pts, u, w)
    local sgn = 0
    for i = 1, #pts do
        local a, b = pts[i], pts[i + 1] or pts[1]   -- the next vertex, wrapping (no `%`: Kahlua truncates)
        local cr = (b[1] - a[1]) * (w - a[2]) - (b[2] - a[2]) * (u - a[1])
        if math.abs(cr) > 1e-12 then
            local s = (cr > 0) and 1 or -1
            if sgn == 0 then sgn = s elseif s ~= sgn then return false end
        end
    end
    return true
end
-- pushWedge(wd, u, w, r) -> u, w, moved
function LW.pushWedge(wd, u, w, r)
    local pts = wd.pts
    local best, nu, nw, ea, eb
    for i = 1, #pts do
        local a, b = pts[i], pts[i + 1] or pts[1]   -- the next vertex, wrapping (no `%`: Kahlua truncates)
        local qu, qw = nearestOnSeg(a[1], a[2], b[1], b[2], u, w)
        local d = (qu - u) ^ 2 + (qw - w) ^ 2
        if not best or d < best then best, nu, nw, ea, eb = d, qu, qw, a, b end
    end
    local inside = insidePoly(pts, u, w)
    local d = math.sqrt(best)
    if not inside and d >= r - 1e-9 then return u, w, false end
    local ou, ow
    if inside or d < 1e-9 then
        -- out through the nearest edge, along its outward normal (away from the polygon's middle)
        ou, ow = eb[2] - ea[2], -(eb[1] - ea[1])
        local mu, mw = 0.5 * (ea[1] + eb[1]) - wd.cu, 0.5 * (ea[2] + eb[2]) - wd.cw
        if ou * mu + ow * mw < 0 then ou, ow = -ou, -ow end
    else
        ou, ow = u - nu, w - nw
    end
    local l = math.sqrt(ou * ou + ow * ow)
    if l < 1e-12 then return u, w, false end
    return nu + ou / l * r, nw + ow / l * r, true
end
function LW.pushWedges(g, u, w)
    local moved = false
    for _, wd in ipairs(g.wedges or {}) do
        local m
        u, w, m = LW.pushWedge(wd, u, w, LW.C.BODY_R)
        moved = moved or m
    end
    return u, w, moved
end
function LW.inWedge(g, u, w, r)
    for _, wd in ipairs(g.wedges or {}) do
        local _, _, m = LW.pushWedge(wd, u, w, (r or LW.C.BODY_R) - 1e-6)
        if m then return wd.id end
    end
    return nil
end

-- clamp(g, u, w, openF, openR) -> u, w, rect: the nearest legal point (a body that is in no zone --
-- a door shut on him in the doorway, a load)
function LW.clamp(g, u, w, openF, openR, cab)
    local best, bd, bu, bw
    for _, r in ipairs(LW.rects(g, openF, openR, cab)) do
        local cu, cw = clampRect(r, u, w)
        if r.kind == "cab" then cu, cw = LW.pushFurniture(g, cu, cw); cu, cw = clampRect(r, cu, cw) end
        local pu, pw, m = LW.pushWedges(g, cu, cw)
        if m then cu, cw = clampRect(r, pu, pw); cu, cw = LW.pushWedges(g, cu, cw) end
        local d = (cu - u) ^ 2 + (cw - w) ^ 2
        if not bd or d < bd then best, bd, bu, bw = r, d, cu, cw end
    end
    return bu, bw, best
end

-- the edge a mouth opens onto, and whether (u, w) lies beyond it (outward)
local function pastMouth(r, u, w)
    if r.mouth == "xHi" then return w > r.w1 end
    if r.mouth == "xLo" then return w < r.w0 end
    return false
end

-- walk(g, u0, w0, u1, w1, openF, openR) -> u, w, exit, rect
--   THE WHOLE WALKING RULE. (u0, w0) is where he was (legal), (u1, w1) where the engine moved him.
--   Accepted in his rect or in one overlapping it; out past a ladder's mouth = exit "ground" (he walked
--   off -- the adapter lets go of him); otherwise held in his rect, slid round a corner when the way on
--   is just ahead (RR_CarInterior's corner slide, if that module is loaded); the cab's furniture pushes.
function LW.walk(g, u0, w0, u1, w1, openF, openR, cab)
    local rects = LW.rects(g, openF, openR, cab)
    local A
    for _, r in ipairs(rects) do if inRect(r, u0, w0) then A = r; break end end
    -- where a ladder overlaps a zone it may be left FOR (its top, on the pilot deck -- the heights agree
    -- there), he stands on that zone: so a man at the ladder's head walks off it any way the pilot deck
    -- allows. Only in the band shared with the walkway does the ladder keep him (its one way, noBack).
    if A and A.noBack then
        for _, r in ipairs(rects) do
            if r ~= A and r.kind ~= A.noBack and inRect(r, u0, w0) then A = r; break end
        end
    end
    if not A then
        local u, w, r = LW.clamp(g, u1, w1, openF, openR, cab)
        return u, w, nil, r
    end
    local B
    if inRect(A, u1, w1) then B = A
    else
        for _, r in ipairs(rects) do
            if r ~= A and overlaps(A, r) and inRect(r, u1, w1) and mayPass(A, r) then B = r; break end
        end
    end
    -- out past a ladder's mouth -- only where its surface stands no higher than EXIT_H (a guard: the mouth is
    -- level ground, so this always holds for the ladders as measured)
    if not B and A.mouth and pastMouth(A, u1, w1)
       and LW.zoneHeightOf(A.zone, u1, w1) <= (LW.C.EXIT_H or 0) + 1e-9 then
        return u1, w1, "ground", A
    end
    local u, w = u1, w1
    if not B then
        B = A; u, w = clampRect(A, u1, w1)
        local CI = RR.CarInterior
        if CI and CI.cornerSlide and (LW.C.SLIDE_MAX or 0) > 0 then
            local keep = CI.C.SLIDE_MAX
            CI.C.SLIDE_MAX = LW.C.SLIDE_MAX
            local su, sw, sq = CI.cornerSlide(rects, A, u0, w0, u1, w1)
            CI.C.SLIDE_MAX = keep
            if su and mayPass(A, sq) then u, w, B = su, sw, sq end
        end
    end
    if B.kind == "cab" then
        u, w = LW.pushFurniture(g, u, w)
        u, w = clampRect(B, u, w)
    end
    -- the hood ends' wedges, on every zone; pushed out of his rect -> the rect that holds him, else clamp
    local pu, pw, moved = LW.pushWedges(g, u, w)
    if moved then
        u, w = pu, pw
        if not inRect(B, u, w) then
            local into
            for _, r in ipairs(rects) do if inRect(r, u, w) and (r == B or mayPass(B, r)) then into = r; break end end
            if into then B = into end
        end
    end
    if not inRect(B, u, w) then
        local cu, cw, r = LW.clamp(g, u, w, openF, openR, cab)
        u, w, B = cu, cw, r
    end
    return u, w, nil, B
end

--------------------------------------------------------------------------
-- the way on and off, and the doors
--------------------------------------------------------------------------
-- ladderFoot(g, id) -> u, w: where a man standing on the ground at that ladder's foot is (the middle of
-- its mouth), for the climb (the adapter walks him in from here)
function LW.ladderFoot(g, id)
    for _, q in ipairs(g.zones) do
        if q.id == id and q.kind == "ladder" then
            local u = 0.5 * (q.cu0 + q.cu1)
            local m = LW.C.MOUTH
            if q.mouth == "xHi" then return u, q.w1 + 0.5 * m end
            return u, q.w0 - 0.5 * m
        end
    end
    return nil
end

-- ladderAt(g, u, w, reach) -> the ladder zone whose foot (u, w) stands at, within `reach` tiles of
-- the mouth's middle (the climb's E test), or nil
function LW.ladderAt(g, u, w, reach)
    reach = reach or 1.0
    local best, bd
    for _, q in ipairs(g.zones) do
        if q.kind == "ladder" then
            local fu, fw = LW.ladderFoot(g, q.id)
            local d = math.sqrt((u - fu) ^ 2 + (w - fw) ^ 2)
            if d <= reach and (not bd or d < bd) then best, bd = q, d end
        end
    end
    return best, bd
end

-- doorAt(g, u, w, reach) -> door id ("F"/"R"), the side he is on ("in"/"out") -- the door whose
-- doorway (u, w) stands in front of, within `reach` tiles of the doorway's middle; nil otherwise. The
-- E test for opening and shutting it, from the landing or from the cab.
function LW.doorAt(g, u, w, reach)
    reach = reach or 0.9
    local best, bd, bs
    for k, d in pairs(g.doors) do
        local mw = d.hw + 0.5 * d.leaf
        local du, dw = u - d.wallU, w - mw
        local dist = math.sqrt(du * du + dw * dw)
        if dist <= reach and (not bd or dist < bd) then
            best, bd = k, dist
            -- the cab is on the side of the wall towards her middle (u less than the front wall's,
            -- more than the rear wall's)
            local cab = g.cab
            local inside = u >= cab.u0 and u <= cab.u1
            bs = inside and "in" or "out"
        end
    end
    return best, bs, bd
end

-- doorStep(g, id) -> u, w: where a man leaving the cab by door `id` is put down -- EXIT_OUT outside the
-- wall, in the middle of the doorway's width, held in the landing that door opens onto (a body's centre
-- legal there with the cab not walked)
function LW.doorStep(g, id)
    local d = g.doors[id]
    if not d then return nil end
    local cab = g.cab
    -- outward = away from the cab's middle along u
    local mid = 0.5 * (cab.u0 + cab.u1)
    local sgn = (d.wallU > mid) and 1 or -1
    local u = d.wallU + sgn * LW.C.EXIT_OUT
    local w = d.hw + 0.5 * d.leaf
    local cu, cw, r = LW.clamp(g, u, w, false, false)
    -- a hair inside the landing's centre rect, not on its edge: the point goes out to the world and back
    -- through toWorld / toLocal, and a float off the edge would read as "in no zone"
    if r then
        cu = math.max(r.u0 + 1e-6, math.min(r.u1 - 1e-6, cu))
        cw = math.max(r.w0 + 1e-6, math.min(r.w1 - 1e-6, cw))
    end
    return cu, cw
end

-- doors(g) -> { "F", "R" }: the doors a radial offers, in a fixed order (door 1, door 2 of the sketch)
LW.DOOR_ORDER = { "F", "R" }

--------------------------------------------------------------------------
-- W2 (2026-11-01): what the singleplayer adapter (client/RR_LocoWalkClient) asks. Still pure.
--------------------------------------------------------------------------
-- her frame <-> the world. pose = { x, y, z, dirX, dirY } (her drawn pose, unit dir); u along dir,
-- w along (dirY, -dirX) -- model +X, her LEFT (RR_Trucks.cabPoint with CAB_LAT_SIGN 1).
function LW.toLocal(pose, x, y)
    local c, s = pose.dirX or 1, pose.dirY or 0
    local dx, dy = x - (pose.x or 0), y - (pose.y or 0)
    return dx * c + dy * s, dx * s - dy * c
end

function LW.toWorld(pose, u, w)
    local c, s = pose.dirX or 1, pose.dirY or 0
    return (pose.x or 0) + u * c + w * s, (pose.y or 0) + u * s - w * c
end

-- ADOPT_TOL: how far his z may sit from the zone's height and still be standing on it (levels).
-- ADOPT_IN:  how far INSIDE a ladder mouth's outer edge he must be to be taken on -- the hysteresis
--            between "walked off the bottom" (past the edge) and "walked back on" (this far in), so a
--            man standing on that line is not taken on and let go in alternate frames (the caboose's
--            stair-foot flicker, 2026-10-23). Her hull keep-out ends 0.15 inside the mouth's edge, so
--            this must stay under 0.15 or a man pressed against her plating at the foot is never on.
LW.C.ADOPT_TOL = 0.25
LW.C.ADOPT_IN  = 0.08

-- standOn(g, u, w, zRel) -> rect, h: the walkable zone he stands in at its height (zRel = his z less
-- hers), or nil. WALKING ON: a man is on her the moment his centre is inside a walkable zone and his
-- z is that zone's height -- in practice only at a ladder's mouth, which is level ground past her hull
-- keep-out (owner, 2026-11-01: "just walk on, like the caboose"); everywhere else on her his z gives
-- him away as a man on the ground beside her.
function LW.standOn(g, u, w, zRel)
    local r = LW.zoneOf(g, u, w, false, false)
    if not r then return nil end
    local h = LW.heightAt(g, u, w)
    if not h or math.abs((zRel or 0) - h) > LW.C.ADOPT_TOL then return nil end
    local m = LW.C.ADOPT_IN or 0
    if r.mouth == "xHi" and w > r.w1 - m then return nil end
    if r.mouth == "xLo" and w < r.w0 + m then return nil end
    return r, h
end

-- standZ(g, u, w) -> levels above her z he is held at here (heightAt, never nil inside a zone)
function LW.standZ(g, u, w)
    return LW.heightAt(g, u, w) or 0
end

-- doorFor(g, u, w, reach) -> "F"|"R" when he stands OUTSIDE that door, on its landing, within reach of
-- its doorway's middle (the E test that seats him -- W2: a door is a way into a seat, not a doorway)
function LW.doorFor(g, u, w, reach)
    local d, side = LW.doorAt(g, u, w, reach)
    if d and side == "out" then return d end
    return nil
end

-- outward(g, id) -> du, dw: the unit vector out of the cab through door `id` (a man leaving faces it)
function LW.outward(g, id)
    local d, cab = g.doors[id], g.cab
    if not (d and cab) then return 1, 0 end
    return (d.wallU > 0.5 * (cab.u0 + cab.u1)) and 1 or -1, 0
end

-- ridePin(g, u, w) -> u, w: where a man standing on her is held while she MOVES (W2, owner 2026-11-01:
-- pinned where he stood, as on a caboose). Since W4 he WALKS on a moving loco; this is the knob-off path
-- (RR.LocoWalkClient.MOVING = false) and nothing else. The point is his own,
-- clamped into his zone so a pin taken half way through a step is still a legal place.
function LW.ridePin(g, u, w)
    local r = LW.zoneOf(g, u, w, false, false)
    if r then return u, w end
    local cu, cw = LW.clamp(g, u, w, false, false)
    return cu, cw
end

--------------------------------------------------------------------------
-- THE SEATS (W2, owner 2026-11-01: "the seat point moves onto the engineer's chair of the model;
-- the passengers stand inside the cab too, by the fireman's chair"). Mesh metres, as delivered:
-- the engineer's chair is seatEngineer above (X -1.357..-0.944, her RIGHT), the fireman's
-- seatFireman (X 0.866..1.420, her left). A seat is the middle of its chair's footprint; a
-- passenger's spot is a free piece of floor round the fireman's chair (off every piece of furniture
-- by FURN_R -- harness_locowalk measures it). The numbers live in RR_Body (it loads first and owns
-- seatWorld); here they are the same tables, so the zones and the seats cannot drift apart.
--------------------------------------------------------------------------
--------------------------------------------------------------------------
-- W4 (owner, 2026-11-02): WALKING ON HER WHILE SHE MOVES. Nothing in the walk changes -- every zone, edge
-- and ramp is in her own frame already, so a step measured in the pose he was last written on and walked
-- there is a step relative to her whatever her speed (the adapter's job). What is new is the way on and
-- off a MOVING locomotive, and the one thing a man standing on her needs that a seated one does not:
--   BOARD_V      m/s: a moving loco takes a man on from a ladder's mouth only below this (owner: "at a walk
--                only"); faster, the mouth does not take him and her hull keep-out holds him off. It is the
--                boxcar's RR_CarInterior.C.JUMP_V (the suite holds them equal): under it a step off is the
--                light roll, so under it a step ON is allowed -- one number for both ways.
--   mayTakeOn(v) -> true when a loco rolling at v m/s may take a man on from the ground
--   jumpSide(w)  -> +1 / -1: the flank he leaves by -- the side of her middle line he stands on (+w = her
--                left, model +X); on the line itself +1
--   jumpSpot(g, side, u, isClear) -> u, w: where a man stepping off her lands, beside her plating
--                (MESH.EDGE) on that flank -- RR_CarInterior.jumpSpot's candidate list and clearance, the
--                boxcar's one rule (run 4 #21): the first candidate isClear accepts, nil = none clear
--   turnWith(fx, fy, p0, p1) -> fx, fy: his facing turned by the angle her heading turned from pose p0 to
--                pose p1 -- a man standing on her turns WITH her through a node (her chord heading turns
--                smoothly over a wheelbase, so this never snaps)
--------------------------------------------------------------------------
LW.C.BOARD_V = 3.0

function LW.mayTakeOn(v)
    return math.abs(tonumber(v) or 0) < LW.C.BOARD_V
end

function LW.jumpSide(w)
    return ((tonumber(w) or 0) < 0) and -1 or 1
end

function LW.jumpSpot(g, side, u, isClear)
    local half = LW.MESH.EDGE * ((g and g.S) or 1.5 * LW.SIZE)
    local CI = RR.CarInterior
    if CI and CI.jumpSpot then
        -- a "car" with no deck of its own: the landing is set by her plating (hullHalf) alone
        return CI.jumpSpot({ halfWid = 0 }, side, u, half, isClear)
    end
    local w = LW.jumpSide(side) * (half + 0.60)
    if isClear and not isClear(u, w) then return nil end
    return u, w
end

function LW.turnWith(fx, fy, p0, p1)
    if not (p0 and p1) then return fx, fy end
    local ax, ay = p0.dirX or 1, p0.dirY or 0
    local bx, by = p1.dirX or 1, p1.dirY or 0
    local c, s = ax * bx + ay * by, ax * by - ay * bx       -- cos, sin of her turn
    local n = math.sqrt(c * c + s * s)
    if n < 1e-9 then return fx, fy end
    c, s = c / n, s / n
    return fx * c - fy * s, fx * s + fy * c
end

LW.SEAT_MESH = RR.Body and RR.Body.SEAT_MESH                -- the engineer's chair (driver, seat 0)
LW.PASSENGER_MESH = RR.Body and RR.Body.PASSENGER_MESH

-- SERVICING FROM HER WALKWAY (Task 3.H W6, owner 2026-11-02). Defect (AQ) made servicing an outside
-- job -- from the seat, nothing. A man standing on her walkway, landings, steps or a ladder above the
-- ground is neither seated nor on the ground, and every service menu measures its reach to her HULL,
-- which is zero where he stands; so until W6 he was offered all of it. The owner's split follows what
-- the prototype reaches from where:
--   from the walkway  inspect (looking costs nothing) and the ENGINE -- the node repair and the tape:
--                     a GP7's hood doors open onto the walkway, the engine is worked standing on it;
--   from the ground   fuel (the can, the hose, a depot tank: the filler is on the tank under the frame),
--                     the frame (welded from below), re-railing, uncoupling (the cut lever), a door hung
--                     from the ground, and anything at a car beside her.
-- Not greyed, ABSENT, as (AQ) itself: a greyed line promises the option exists somewhere. A bar already
-- running ends when he climbs on (the queue outlives the menu). A ladder's MOUTH is level ground -- a man
-- there is on the ground and gets the ground's menu (aboveGround). Singleplayer only, like the walk.
LW.JOBS = { "inspect", "engine", "frame", "fuel", "rerail", "uncouple", "door", "car" }
LW.WALKWAY_JOBS = { inspect = true, engine = true }
LW.C.GROUND_H = 0.05     -- levels above her z under which a man on one of her zones is on the ground

-- mayFromWalkway(job) -> may this job be done standing on her walkway? (an unknown job: no -- a new
-- service entry is ground work until somebody decides otherwise)
function LW.mayFromWalkway(job)
    return LW.WALKWAY_JOBS[job] == true
end

-- aboveGround(g, u, w) -> true when the point is on one of her zones above the ground (not a mouth)
function LW.aboveGround(g, u, w)
    local h = LW.heightAt(g, u, w)
    return h ~= nil and h > LW.C.GROUND_H
end

print("[Railroader] RR_LocoWalk.lua: loaded OK (her walkways, ladders, landings, cab doorways and floor)")

return LW
