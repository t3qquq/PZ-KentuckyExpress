--***********************************************************************
-- Railroader / RR_LocoBoard -- ZOMBIES ON THE LOCOMOTIVE: up her corner ladders, along her walkways,
-- to her cab doors, into her cab (Task 3.H stage W5, owner 2026-11-01 decisions 3 and 4, 2026-11-02
-- answers; docs/LOCO_WALK_DESIGN.md section 9). The caboose's phase-8 rules (RR_EndBoard), on HER zones.
--
-- PURE. No engine call anywhere in this file (hard rule 3); the adapter is
-- client/Railroader/RR_LocoBoarders.lua (singleplayer -- multiplayer is W7).
--
-- WHY THEY ARE LED (the caboose's spike S-CB6, ROLLING_STOCK_DESIGN 16.12): vanilla changes a zombie's z only
-- on a stair tile, a sloped tile or by falling, and walks it to the LEVEL-0 square under a man on her deck.
-- She has no tiles. So this file says WHERE a zombie on her is (her zones, RR_LocoWalk, with the cab and its
-- doorways walkable -- for zombies only: the man never walks the cab, owner decision 1) and WHERE IT GOES
-- NEXT; the adapter moves it there at its own pace, held at the zone's height, gravity off.
--
-- THE ROUTE is a POINT GRAPH, not RR_EndBoard's hand-written chain: her two ends differ, her hood ends are
-- wedges (RR_LocoWalk.WEDGES) that a straight line between two zones' overlaps can cut through, and her cab
-- is furniture. The points are the PORTALS -- a legal point in the overlap of two zones that touch (two
-- when the middle of the overlap lies in a wedge: one each side of it). A node is (portal, the zone it is
-- in); crossing a portal into the next zone costs nothing where RR_LocoWalk.mayPass allows it (never from a
-- ladder back onto a walkway); moving between two portals of one zone costs the straight distance when the
-- line is clear of the wedges -- and inside the CAB the distance along a grid that goes round the furniture
-- (cabField). A row of shortest paths per start node is solved on demand (Dijkstra) and cached per door
-- state, so a zombie's tick asks a few lookups and nothing is solved all at once.
--
-- THE OWNER'S RULES (2026-11-01 / 2026-11-02):
--   * every zombie chasing a man on her climbs; no limit -- the queue (RR_EndBoard.queueHold) keeps them
--     from collapsing into one body;
--   * the seated driver: a zombie goes INTO the cab through an open or broken door and bites him (vanilla's
--     attack, |dz| 0.08); the spot it stands at is the free floor nearest him (spot());
--   * both doors shut: only a zombie whose man SITS in the cab presses its end's door -- its own roll
--     against DoorOpeningPercentage (RR_EndBoard.opens), the rest bang (900 hp, RR_DoorDamage); a door a
--     zombie opened stays open. A man WALKING on the other end: through the cab only with both doors
--     passable, otherwise down a ladder and round to that end (nobody bangs on an empty cab);
--   * she moves: on a ladder it falls off, anywhere else it lies down and rides until she stands;
--   * a body: on her walkways it lies where it fell and drops to the ground beside her flank when she moves
--     off; in the cab it lies on the floor and goes into the body buffer on the move, back at a stop;
--   * the bite across a height (legs from below) only by a zombie ON her (a ladder, a step) -- never from
--     the ground beside her flank.
--
-- PLAN MODES (LB.plan):
--   "go", a, b      lead it towards (a, b)
--   "direct"        same zone as the walking man, nothing between: its own walk, held in the zones
--   "hold"          at the spot beside the seated man: it stands there
--   "press", id     at door id's landing, the door shut, its man seated
--   "exit", a, b    walk it down: towards a point past a ladder's mouth (the adapter lets it go there)
--   "off"           in none of her zones
--***********************************************************************

RR = RR or {}
local LB = {}
RR.LocoBoard = LB

LB.C = {
    ENABLED     = true,
    PRESS_R     = 0.35,    -- tiles: this close to a door's landing point is pressing it (RR_EndBoard's)
    PRESS_MIN   = 2.0,     -- s pressing before its roll may open the door (RR_EndBoard's)
    WAY_EPS     = 0.06,    -- tiles: a waypoint is reached
    HOLD_EPS    = 0.10,    -- tiles from the spot beside the seated man at which it stops
    EXIT_OUT    = 0.15,    -- tiles past a ladder mouth's outer edge the exit point is set
    EXIT_HOLD   = 0.5,     -- s an exit must be wanted before it walks down (a target flickering for a frame)
    QUEUE_GAP   = 0.5,     -- a led zombie keeps this far behind one taken over before it (RR_EndBoard's)
    APPROACH    = 1.2,     -- tiles off her hull outline a zombie after a man on her is still taken round
    STEER_EDGE  = 0.02,    -- tiles inside a ladder mouth's outer edge a steer ends
    ADOPT_TOL   = 0.25,    -- levels: its z this close to a zone's height = standing on it
    ON_BODY     = 0.05,    -- levels: above this it stands ON her (not in a ladder's mouth on the ground)
    STAIR_SLOW  = 0.75,    -- on a ladder or a step it goes at this share of its pace (RR_EndBoard's)
    CRAWL_SPEED = 0.35,    -- tiles/s for a crawler being led (RR_EndBoard's)
    LIE_HOLD    = 30,      -- a riding zombie's getup timer is held at least this (30-fps frames)
    CAB_GRID    = 0.025,   -- tiles: the cab's grid (its narrowest gap, panel to seat back, is 0.06)
    LOOK        = 0.20,    -- tiles ahead along the cab's grid a led zombie aims
    SEG_R       = 0.29,    -- a line's clearance from a wedge (BODY_R less a hair: the walk's own push)
    BODY_PAD    = 0.6,     -- tiles past her deck's outline a body at deck height still lies "on her"
    BODY_OUT    = 0.05,    -- tiles past her hull keep-out a body dropped off her lies
    BLOCK_R     = 0.55,    -- tiles from a door's landing point a zombie blocks leaving the cab by it
    VIA_OUT     = 0.12,    -- tiles past a wedge's clearance the via node in front of a hood's tip stands
}

local function LW() return RR.LocoWalk end

local function inR(r, u, w, eps)
    eps = eps or 1e-6
    return u >= r.u0 - eps and u <= r.u1 + eps and w >= r.w0 - eps and w <= r.w1 + eps
end
local function dist(a, b, c, d) return math.sqrt((a - c) ^ 2 + (b - d) ^ 2) end

--------------------------------------------------------------------------
-- where a zombie is
--------------------------------------------------------------------------
-- rects(g, oF, oR): the zones a zombie may stand in (the cab and its doorways walked; a doorway only while
-- its door lets a body through)
function LB.rects(g, oF, oR) return LW().rects(g, oF, oR, true) end

-- where(g, u, w, oF, oR) -> rect: the zone holding (u, w) by RR_LocoWalk.walk's own choice (the first in
-- lookup order; off a ladder onto any zone but a walkway where they overlap)
function LB.where(g, u, w, oF, oR)
    local rs = LB.rects(g, oF, oR)
    local A
    for _, r in ipairs(rs) do if inR(r, u, w, 1e-9) then A = r; break end end
    if A and A.noBack then
        for _, r in ipairs(rs) do
            if r ~= A and r.kind ~= A.noBack and inR(r, u, w, 1e-9) then A = r; break end
        end
    end
    return A
end

-- standZ(g, u, w) -> levels above her z a zombie stands at here (the man's own rule)
function LB.standZ(g, u, w) return LW().standZ(g, u, w) end

-- standOn(g, u, w, zRel, oF, oR) -> rect, h: the zone it stands in AT that zone's height (zRel = its z
-- less hers), or nil. A ladder's mouth is level ground (h 0): a zombie at a ladder's foot is "on" it.
function LB.standOn(g, u, w, zRel, oF, oR)
    local r = LB.where(g, u, w, oF, oR)
    if not r then return nil end
    local h = LB.standZ(g, u, w)
    if math.abs((zRel or 0) - h) > LB.C.ADOPT_TOL then return nil end
    return r, h
end

-- onBody(h): standing ON her (a mouth is the ground at her side)
function LB.onBody(h) return (h or 0) > LB.C.ON_BODY end

-- rideKind(r) -> "ride" | "drop": she moves off -- on a ladder it falls, anywhere else it lies and rides
function LB.rideKind(r)
    if r == nil or r.kind == "ladder" then return "drop" end
    return "ride"
end

--------------------------------------------------------------------------
-- the cab's grid (a zombie goes round the furniture to the seated man)
--------------------------------------------------------------------------
local function cabGrid(g)
    local G = g._lbGrid
    if G then return G end
    local c, s = g.cab, LB.C.CAB_GRID
    local nu = math.floor((c.cu1 - c.cu0) / s + 1e-9) + 1
    local nw = math.floor((c.cw1 - c.cw0) / s + 1e-9) + 1
    G = { u0 = c.cu0, w0 = c.cw0, s = s, nu = nu, nw = nw, free = {}, fields = {} }
    for i = 0, nu - 1 do
        for j = 0, nw - 1 do
            local u, w = c.cu0 + i * s, c.cw0 + j * s
            G.free[i * nw + j] = not LW().inFurniture(g, u, w)
        end
    end
    g._lbGrid = G
    return G
end
LB.cabGrid = cabGrid

local function cellXY(G, k)
    local i = math.floor(k / G.nw)
    local j = k - i * G.nw
    return G.u0 + i * G.s, G.w0 + j * G.s
end

-- cellOf(G, u, w) -> the free cell nearest (u, w) (its own, or the nearest free one within 8 cells), or nil
local function cellOf(G, u, w)
    local i = math.floor((u - G.u0) / G.s + 0.5)
    local j = math.floor((w - G.w0) / G.s + 0.5)
    if i < 0 then i = 0 elseif i > G.nu - 1 then i = G.nu - 1 end
    if j < 0 then j = 0 elseif j > G.nw - 1 then j = G.nw - 1 end
    if G.free[i * G.nw + j] then return i * G.nw + j end
    local best, bd
    for r = 1, 8 do
        for di = -r, r do
            for dj = -r, r do
                local ii, jj = i + di, j + dj
                if ii >= 0 and ii < G.nu and jj >= 0 and jj < G.nw and G.free[ii * G.nw + jj] then
                    local cu, cw = G.u0 + ii * G.s, G.w0 + jj * G.s
                    local d = (cu - u) ^ 2 + (cw - w) ^ 2
                    if not bd or d < bd then best, bd = ii * G.nw + jj, d end
                end
            end
        end
        if best then return best end
    end
    return nil
end

-- field(g, u, w) -> { root, d = {cell -> tiles}, p = {cell -> parent} }: a breadth-first walk of the cab's
-- free cells from the cell nearest (u, w), 8 ways (a diagonal only where both of its sides are free); the
-- distance is the length along the parents. Cached per root cell.
local NBI = { 1, -1, 0, 0, 1, 1, -1, -1 }
local NBJ = { 0, 0, 1, -1, 1, -1, 1, -1 }
local DIAG = 1.41421356
function LB.cabField(g, u, w)
    local G = cabGrid(g)
    local root = cellOf(G, u, w)
    if not root then return nil end
    local F = G.fields[root]
    if F then return F end
    -- flat tables keyed by cell (no per-cell allocation); a queue of cells in arrival order
    local nu, nw, s, free = G.nu, G.nw, G.s, G.free
    local d, par = { [root] = 0 }, {}
    local q, head, tail = { root }, 1, 1
    while head <= tail do
        local k = q[head]; head = head + 1
        local i = math.floor(k / nw)
        local j = k - i * nw
        local dk = d[k]
        for o = 1, 8 do
            local di, dj = NBI[o], NBJ[o]
            local ii, jj = i + di, j + dj
            if ii >= 0 and ii < nu and jj >= 0 and jj < nw then
                local kk = ii * nw + jj
                if free[kk] and d[kk] == nil then
                    local diag = di ~= 0 and dj ~= 0
                    if not diag or (free[ii * nw + j] and free[i * nw + jj]) then
                        d[kk] = dk + (diag and s * DIAG or s)
                        par[kk] = k
                        tail = tail + 1
                        q[tail] = kk
                    end
                end
            end
        end
    end
    F = { root = root, d = d, p = par }
    G.fields[root] = F
    return F
end

-- warm(g, step) -> true while there is more to build: the expensive one-time work, ONE PIECE PER CALL (the
-- adapter calls it once a tick from the moment she comes near, so no single frame pays for it all -- the
-- first build in one go was a 420 ms frame in game, owner's log 2026-11-02)
function LB.warm(g, step, seatU, seatW)
    if step == 1 then cabGrid(g); return true end
    if step == 2 then
        local dR = g.doors and g.doors.R
        if dR then LB.cabField(g, dR.wallU + 0.25, dR.hw + 0.5 * dR.leaf) end
        return true
    end
    if step == 3 then if seatU then LB.spot(g, seatU, seatW) end; return true end
    if step == 4 or step == 5 then
        -- the fields the open-door graphs ask for: rooted at each cab-doorway portal
        local id = (step == 4) and "doorF" or "doorR"
        local rs = LB.rects(g, true, true)
        local cab, dr
        for _, r in ipairs(rs) do if r.kind == "cab" then cab = r elseif r.id == id then dr = r end end
        for _, pt in ipairs((cab and dr and LB.portals(g, cab, dr)) or {}) do LB.cabField(g, pt[1], pt[2]) end
        return true
    end
    local states = { { false, false }, { true, false }, { false, true }, { true, true } }
    local st = states[step - 5]
    if st then LB.graph(g, st[1], st[2]); return step - 5 < #states end
    return false
end

-- cabDist(g, au, aw, bu, bw) -> tiles along the cab's grid from a to b, or nil (not connected)
function LB.cabDist(g, au, aw, bu, bw)
    local F = LB.cabField(g, bu, bw)
    if not F then return nil end
    local G = cabGrid(g)
    local k = cellOf(G, au, aw)
    if not k or F.d[k] == nil then return nil end
    local cu, cw = cellXY(G, k)
    return F.d[k] + dist(au, aw, cu, cw)
end

-- cabStep(g, tu, tw, u, w) -> a, b: where a zombie in the cab at (u, w) heading for (tu, tw) aims next --
-- LOOK tiles along the grid's parents (the target itself when it is that close)
function LB.cabStep(g, tu, tw, u, w)
    local F = LB.cabField(g, tu, tw)
    local G = cabGrid(g)
    local k = F and cellOf(G, u, w)
    if not (k and F.d[k]) then return tu, tw end
    if F.d[k] <= LB.C.LOOK then return tu, tw end
    local want = F.d[k] - LB.C.LOOK
    while F.p[k] and F.d[k] > want do k = F.p[k] end
    return cellXY(G, k)
end

-- spot(g, mu, mw) -> u, w: where a zombie stands to reach the man SEATED at (mu, mw): the free cab floor
-- nearest him that a door leads to (the cab is furniture: the nearest free point may be shut in)
function LB.spot(g, mu, mw)
    local key = string.format("%.2f:%.2f", mu, mw)
    g._lbSpot = g._lbSpot or {}
    local s = g._lbSpot[key]
    if s then return s[1], s[2] end
    local G = cabGrid(g)
    -- from a doorway's inner side (both doorways lead to one free floor -- harness_locowalk walks it)
    local dR = g.doors and g.doors.R
    local ru = dR and dR.wallU or g.cab.cu0
    local rw = dR and (dR.hw + 0.5 * dR.leaf) or 0
    local F = LB.cabField(g, ru + 0.25, rw)
    local best, bd
    for k in pairs(F and F.d or {}) do
        local cu, cw = cellXY(G, k)
        local d = (cu - mu) ^ 2 + (cw - mw) ^ 2
        if not bd or d < bd or (d == bd and k < best) then best, bd = k, d end
    end
    if not best then return mu, mw end
    local u, w = cellXY(G, best)
    g._lbSpot[key] = { u, w }
    return u, w
end

--------------------------------------------------------------------------
-- the point graph
--------------------------------------------------------------------------
local function cabInvolved(a, b) return (a and a.kind == "cab") or (b and b.kind == "cab") end
local function legal(g, u, w, cab)
    if LW().inWedge(g, u, w, LB.C.SEG_R) then return false end
    if cab and LW().inFurniture(g, u, w) then return false end
    return true
end

-- wedgeBoxes(g) -> the wedges' bounding boxes grown by SEG_R (a line far from both is clear at once)
local function wedgeBoxes(g)
    if g._lbWB then return g._lbWB end
    local out, r = {}, LB.C.SEG_R
    for _, wd in ipairs(g.wedges or {}) do
        local b = { 1e9, -1e9, 1e9, -1e9 }
        for _, p in ipairs(wd.pts) do
            b[1], b[2] = math.min(b[1], p[1] - r), math.max(b[2], p[1] + r)
            b[3], b[4] = math.min(b[3], p[2] - r), math.max(b[4], p[2] + r)
        end
        out[#out + 1] = b
    end
    g._lbWB = out
    return out
end

-- clearLine(g, a, b, c, d) -> no wedge within SEG_R of the straight line (a, b) -> (c, d). EXACT (2026-11-02,
-- owner's log: 5-7 ms a tick in game): the distance from a segment to a convex polygon is 0 when an end lies
-- inside it or the segment crosses an edge, else the least of the four point-to-segment distances per edge.
local function ptSeg(px, pw_, au, aw, bu, bw)
    local du, dw = bu - au, bw - aw
    local l2 = du * du + dw * dw
    local k = (l2 > 1e-12) and (((px - au) * du + (pw_ - aw) * dw) / l2) or 0
    if k < 0 then k = 0 elseif k > 1 then k = 1 end
    local qu, qw = au + du * k, aw + dw * k
    return math.sqrt((px - qu) ^ 2 + (pw_ - qw) ^ 2)
end
local function cross(au, aw, bu, bw, cu, cw) return (bu - au) * (cw - aw) - (bw - aw) * (cu - au) end
local function segsCross(a, b, c, d, e, f, h, k)
    local d1, d2 = cross(e, f, h, k, a, b), cross(e, f, h, k, c, d)
    local d3, d4 = cross(a, b, c, d, e, f), cross(a, b, c, d, h, k)
    return ((d1 > 0 and d2 < 0) or (d1 < 0 and d2 > 0)) and ((d3 > 0 and d4 < 0) or (d3 < 0 and d4 > 0))
end
local function insideConvex(pts, u, w)
    local sg = 0
    for i = 1, #pts do
        local p, q = pts[i], pts[i + 1] or pts[1]
        local cr = cross(p[1], p[2], q[1], q[2], u, w)
        if math.abs(cr) > 1e-12 then
            local sv = (cr > 0) and 1 or -1
            if sg == 0 then sg = sv elseif sv ~= sg then return false end
        end
    end
    return true
end
function LB.segWedgeDist(pts, a, b, c, d)
    if insideConvex(pts, a, b) or insideConvex(pts, c, d) then return 0 end
    local best = 1e18
    for i = 1, #pts do
        local p, q = pts[i], pts[i + 1] or pts[1]
        if segsCross(a, b, c, d, p[1], p[2], q[1], q[2]) then return 0 end
        local m = math.min(ptSeg(a, b, p[1], p[2], q[1], q[2]), ptSeg(c, d, p[1], p[2], q[1], q[2]),
                           ptSeg(p[1], p[2], a, b, c, d), ptSeg(q[1], q[2], a, b, c, d))
        if m < best then best = m end
    end
    return best
end
function LB.clearLine(g, a, b, c, d)
    local lu0, lu1, lw0, lw1 = math.min(a, c), math.max(a, c), math.min(b, d), math.max(b, d)
    local boxes = wedgeBoxes(g)
    for k, wd in ipairs(g.wedges or {}) do
        local bx = boxes[k]
        if lu1 >= bx[1] and lu0 <= bx[2] and lw1 >= bx[3] and lw0 <= bx[4] then
            if LB.segWedgeDist(wd.pts, a, b, c, d) < LB.C.SEG_R then return false end
        end
    end
    return true
end

-- portals(g, a, b) -> { {u, w}, ... }: legal points in the overlap of rects a and b. The overlap's middle;
-- where that lies in a wedge, the legal sample nearest it in each half of the overlap (along its longer
-- side) -- so a passage on either side of a hood's pointed end is one portal each.
function LB.portals(g, a, b)
    local u0, u1 = math.max(a.u0, b.u0), math.min(a.u1, b.u1)
    local w0, w1 = math.max(a.w0, b.w0), math.min(a.w1, b.w1)
    if u0 > u1 + 1e-9 or w0 > w1 + 1e-9 then return nil end
    local cab = cabInvolved(a, b)
    local cu, cw = 0.5 * (u0 + u1), 0.5 * (w0 + w1)
    if legal(g, cu, cw, cab) then return { { cu, cw } } end
    local alongU = (u1 - u0) >= (w1 - w0)
    local best = { {}, {} }
    local N = 12
    for i = 0, N do
        for j = 0, N do
            local u, w = u0 + (u1 - u0) * i / N, w0 + (w1 - w0) * j / N
            if legal(g, u, w, cab) then
                local half = alongU and ((u < cu) and 1 or 2) or ((w < cw) and 1 or 2)
                local d = (u - cu) ^ 2 + (w - cw) ^ 2
                local hb = best[half]
                if not hb.d or d < hb.d then hb.d, hb.u, hb.w = d, u, w end
            end
        end
    end
    local out = {}
    for _, hb in ipairs(best) do if hb.d then out[#out + 1] = { hb.u, hb.w } end end
    return (#out > 0) and out or nil
end

-- inside(g, r, au, aw, bu, bw) -> the cost of moving from (au, aw) to (bu, bw) inside rect r, or nil when
-- it cannot be done straight (a wedge between) / along the cab's grid
local function inside(g, r, au, aw, bu, bw)
    if r.kind == "cab" then return LB.cabDist(g, au, aw, bu, bw) end
    if LB.clearLine(g, au, aw, bu, bw) then return dist(au, aw, bu, bw) end
    return nil
end
LB.inside = inside

-- graph(g, oF, oR) -> { rects, nodes = { {u, w, r, o} }, n, adj, rows } -- the edges; rows solved on demand, cached per
-- door state on g
function LB.graph(g, oF, oR)
    local key = (oF and "F" or "-") .. (oR and "R" or "-")
    g._lbGraph = g._lbGraph or {}
    local G = g._lbGraph[key]
    if G then return G end
    local rs = LB.rects(g, oF, oR)
    local nodes = {}
    local idx = {}
    for i = 1, #rs do idx[rs[i]] = i end
    for i = 1, #rs do
        for j = i + 1, #rs do
            local a, b = rs[i], rs[j]
            if LW().overlaps(a, b) and (LW().mayPass(a, b) or LW().mayPass(b, a)) then
                for _, p in ipairs(LB.portals(g, a, b) or {}) do
                    nodes[#nodes + 1] = { u = p[1], w = p[2], r = i, o = j }
                    nodes[#nodes + 1] = { u = p[1], w = p[2], r = j, o = i }
                end
            end
        end
    end
    -- a VIA node in front of each hood's pointed end, on the pilot deck: the two portals either side of a tip
    -- see each other only through the wedge, so the way across her end goes round in front of it
    for _, wd in ipairs(g.wedges or {}) do
        local tip, sg = 0, 1
        for _, pt in ipairs(wd.pts) do
            if math.abs(pt[1]) > math.abs(tip) then tip = pt[1]; sg = (pt[1] < 0) and -1 or 1 end
        end
        local vu, vw = tip + sg * (LB.C.SEG_R + LB.C.VIA_OUT), 0
        for i = 1, #rs do
            if inR(rs[i], vu, vw, 1e-9) and legal(g, vu, vw, false) then
                nodes[#nodes + 1] = { u = vu, w = vw, r = i, via = wd.id }
            end
        end
    end
    local n = #nodes
    local INF = 1e18
    -- the edges (adjacency lists); the shortest paths are NOT solved here: a row per start node is solved on
    -- demand and cached (rowOf) -- all pairs at once (Floyd, n^3) was a 420 ms frame in game the first time
    local adj = {}
    for a = 1, n do
        local A = nodes[a]
        local list = {}
        for b = 1, n do
            if a ~= b then
                local B = nodes[b]
                local c = nil
                if A.r == B.o and A.o == B.r and A.u == B.u and A.w == B.w then
                    -- the same portal, crossing from A's rect into B's
                    if LW().mayPass(rs[A.r], rs[B.r]) then c = 0 end
                elseif A.r == B.r then
                    c = inside(g, rs[A.r], A.u, A.w, B.u, B.w)
                end
                if c then list[#list + 1] = { b, c } end
            end
        end
        adj[a] = list
    end
    G = { rects = rs, nodes = nodes, n = n, adj = adj, rows = {}, idx = idx, INF = INF }
    g._lbGraph[key] = G
    return G
end

-- rowOf(G, a) -> d, hop: Dijkstra from node a (O(n^2) selection, n ~ 60), cached on the graph: d[b] the
-- cost to node b, hop[b] the first node after a on the way there
function LB.rowOf(G, a)
    local R = G.rows[a]
    if R then return R[1], R[2] end
    local n, INF, adj = G.n, G.INF, G.adj
    local d, hop, done = {}, {}, {}
    for k = 1, n do d[k] = INF; hop[k] = 0 end
    d[a] = 0; hop[a] = a
    for _ = 1, n do
        local k, bd = nil, INF
        for m = 1, n do if not done[m] and d[m] < bd then k, bd = m, d[m] end end
        if not k then break end
        done[k] = true
        for _, e in ipairs(adj[k]) do
            local m, c = e[1], e[2]
            local nd = bd + c
            if nd < d[m] then
                d[m] = nd
                hop[m] = (k == a) and m or hop[k]
            end
        end
    end
    G.rows[a] = { d, hop }
    return d, hop
end

-- route(g, G, u, w, A, gr, gu, gw) -> a, b, cost: the first waypoint from (u, w) in rect A to the goal
-- (gu, gw) in rect gr (a goal point may lie outside gr -- the exit past a ladder's mouth), or nil when the
-- goal cannot be reached on her
function LB.route(g, G, u, w, A, gr, gu, gw)
    local ia, ig = G.idx[A], G.idx[gr]
    if not (ia and ig) then return nil end
    local best, bi, bj = nil, nil, nil
    if ia == ig then
        local c = inside(g, A, u, w, gu, gw)
        if c then best = c end
    end
    local n, nodes = G.n, G.nodes
    local starts, ends = {}, {}
    for k = 1, n do
        local N = nodes[k]
        if N.r == ia then
            local c = inside(g, A, u, w, N.u, N.w)
            if c then starts[#starts + 1] = { k, c } end
        end
        if N.r == ig then
            local c = inside(g, gr, N.u, N.w, gu, gw)
            if c then ends[#ends + 1] = { k, c } end
        end
    end
    for _, s in ipairs(starts) do
        local D = LB.rowOf(G, s[1])
        for _, e in ipairs(ends) do
            local d = D[e[1]]
            if d < G.INF then
                local c = s[2] + d + e[2]
                if not best or c < best then best, bi, bj = c, s[1], e[1] end
            end
        end
    end
    if not best then return nil end
    if not bi then return gu, gw, best end
    -- the first node that is not where it already stands (a portal it is standing on is crossed)
    local k = bi
    local eps = LB.C.WAY_EPS
    while k ~= bj and dist(u, w, nodes[k].u, nodes[k].w) <= eps do
        local _, hop = LB.rowOf(G, k)
        k = hop[bj]
        if k == 0 then break end
    end
    if k == bj and dist(u, w, nodes[k].u, nodes[k].w) <= eps then return gu, gw, best end
    if k == 0 then return gu, gw, best end
    return nodes[k].u, nodes[k].w, best
end

--------------------------------------------------------------------------
-- the goals
--------------------------------------------------------------------------
-- exitPoint(r) -> u, w: a point past ladder r's mouth (walking there is walking off her)
function LB.exitPoint(r)
    local u = 0.5 * (r.u0 + r.u1)
    if r.mouth == "xLo" then return u, r.w0 - LB.C.EXIT_OUT end
    return u, r.w1 + LB.C.EXIT_OUT
end

-- footPoint(r, W) -> u, w: where a zombie steered round her hull stops at ladder r's foot -- in its mouth,
-- inside her hull keep-out W or the mouth's outer edge, whichever is nearer her
function LB.footPoint(r, W)
    local u = 0.5 * (r.u0 + r.u1)
    if r.mouth == "xLo" then return u, -math.min(W, -r.w0 - LB.C.STEER_EDGE) end
    return u, math.min(W, r.w1 - LB.C.STEER_EDGE)
end

-- ladders(g, oF, oR) -> the four ladder rects
function LB.ladders(g, oF, oR)
    local out = {}
    for _, r in ipairs(LB.rects(g, oF, oR)) do if r.kind == "ladder" then out[#out + 1] = r end end
    return out
end

-- doorPoint(g, id) -> u, w: where a zombie stands to press door id: PRESS_OUT tiles out from the cab wall, in
-- the middle of the doorway's width, clamped into the walkable zones. 0.45 = RR_LocoWalk.doorStep's own point
-- (where a man leaving is put down; at door R that is half way down the short landing's step). 0.05 was tried
-- the same day -- the landing's edge against the wall -- and the owner asked for it back further out ("not so
-- close to the door", 2026-11-02). Live: change it and call LB.resetDoorPoints().
LB.C.PRESS_OUT = 0.45
function LB.resetDoorPoints(g) if g then g._lbDoorPt = nil end end
function LB.doorPoint(g, id)
    -- cached on the geometry: it never changes, and LocoWalk.clamp is 0.13 ms a call (the plan asked it 7 times a tick)
    g._lbDoorPt = g._lbDoorPt or {}
    local c = g._lbDoorPt[id]
    if c then return c[1], c[2] end
    local u, w = LB.doorPointRaw(g, id)
    if u then g._lbDoorPt[id] = { u, w } end
    return u, w
end
function LB.doorPointRaw(g, id)
    local d, cab = g.doors and g.doors[id], g.cab
    if not (d and cab) then return LW().doorStep(g, id) end
    local sgn = (d.wallU > 0.5 * (cab.u0 + cab.u1)) and 1 or -1
    local u, w = d.wallU + sgn * LB.C.PRESS_OUT, d.hw + 0.5 * d.leaf
    local cu, cw, r = LW().clamp(g, u, w, false, false)
    if r then
        cu = math.max(r.u0 + 1e-6, math.min(r.u1 - 1e-6, cu))
        cw = math.max(r.w0 + 1e-6, math.min(r.w1 - 1e-6, cw))
    end
    return cu, cw
end

-- the goal of a man: { kind = "seat" | "man", u, w }; nil = nobody on her
local function goalsFor(g, G, man, oF, oR)
    if not man then return nil end
    if man.seated then
        local su, sw = LB.spot(g, man.u, man.w)
        return { r = g.cab, u = su, w = sw, seat = true }
    end
    local r = LB.where(g, man.u, man.w, oF, oR)
    if not r then return nil end
    return { r = r, u = man.u, w = man.w }
end

local function rectIn(G, r)
    -- the graph's own rect table for zone r (rects are cached per door state)
    for _, q in ipairs(G.rects) do if q.id == r.id then return q end end
    return nil
end

-- reachable(g, oF, oR, A, u, w, goal) -> a, b, cost (nil = not on her from here)
local function toGoal(g, G, A, u, w, goal)
    local gr = rectIn(G, goal.r)
    if not gr then return nil end
    return LB.route(g, G, u, w, A, gr, goal.u, goal.w)
end

-- bestExit(g, G, A, u, w) -> a, b, cost, ladder: the cheapest walk down from here
local function bestExit(g, G, A, u, w)
    local ba, bb, bc, bl
    for _, r in ipairs(G.rects) do
        if r.kind == "ladder" then
            local eu, ew = LB.exitPoint(r)
            local a, b, c = LB.route(g, G, u, w, A, r, eu, ew)
            if a and (not bc or c < bc) then ba, bb, bc, bl = a, b, c, r end
        end
    end
    return ba, bb, bc, bl
end
LB.bestExit = bestExit

-- fromLadders(g, G, goal) -> true when the goal can be reached from SOME ladder's foot (the zombie goes down
-- and round to that end). Cached on the graph per goal rect: whether a rect is reached does not depend on
-- the point inside it, save for a wedge -- and no goal rect has one between its portals and its middle.
local function fromLadders(g, G, goal)
    G._fromLad = G._fromLad or {}
    local key = goal.r.id .. (goal.seat and "S" or "")
    local hit = G._fromLad[key]
    if hit ~= nil then return hit end
    hit = false
    for _, r in ipairs(G.rects) do
        if r.kind == "ladder" then
            local fu, fw = LB.footPoint(r, 99)
            if toGoal(g, G, r, fu, fw, goal) then hit = true; break end
        end
    end
    G._fromLad[key] = hit
    return hit
end

-- plan(g, u, w, man, oF, oR) -> mode, a, b   (the modes are in the header). man = { u, w, seated } in her
-- frame, or nil (nobody on her, or not this zombie's man).
function LB.plan(g, u, w, man, oF, oR)
    local G = LB.graph(g, oF, oR)
    local A = LB.where(g, u, w, oF, oR)
    if not A then return "off" end
    A = rectIn(G, A) or A
    local goal = goalsFor(g, G, man, oF, oR)
    if goal then
        if goal.seat then
            if A.kind == "cab" and dist(u, w, goal.u, goal.w) <= LB.C.HOLD_EPS then return "hold" end
            local a, b = toGoal(g, G, A, u, w, goal)
            if a then return "go", a, b end
            -- the cab is not reachable from here: round to an end whose door lets it in -- or, with both
            -- doors shut, press the door of this end (only a zombie whose man SITS there bangs)
            if not fromLadders(g, G, goal) then
                local best, bid, ba, bb
                for _, id in ipairs(LW().DOOR_ORDER) do
                    local pu, pw = LB.doorPoint(g, id)
                    local pr = pu and LB.where(g, pu, pw, oF, oR)
                    if pr then
                        local a2, b2, c2 = LB.route(g, G, u, w, A, rectIn(G, pr) or pr, pu, pw)
                        if a2 and (not best or c2 < best) then best, bid, ba, bb = c2, id, a2, b2 end
                    end
                end
                if bid then
                    local pu, pw = LB.doorPoint(g, bid)
                    if dist(u, w, pu, pw) <= LB.C.PRESS_R then return "press", bid end
                    return "go", ba, bb
                end
            end
        else
            local gr = rectIn(G, goal.r)
            if gr and gr == A and inside(g, A, u, w, goal.u, goal.w) then return "direct" end
            local a, b = toGoal(g, G, A, u, w, goal)
            if a then return "go", a, b end
        end
    end
    local ea, eb = bestExit(g, G, A, u, w)
    if ea then return "exit", ea, eb end
    return "direct"
end

-- steerTargets(g, oF, oR, man, W, out) -> out = { {u, w}, ... }: the ladder feet a zombie on the ground
-- round her hull is taken to -- only those from which its man can be reached (or, with both doors shut and
-- him seated, whose end has a door to press: every end does)
-- Cached on the graph per (the man's zone or "seated", W): the adapter asks it once per locomotive per tick.
function LB.steerTargets(g, oF, oR, man, W, out)
    out = out or {}
    for k = #out, 1, -1 do out[k] = nil end
    local G = LB.graph(g, oF, oR)
    local mr = man and not man.seated and LB.where(g, man.u, man.w, oF, oR)
    local key = string.format("%s:%.3f", man and (man.seated and "S" or (mr and mr.id or "-")) or "-", W or 0)
    G._steer = G._steer or {}
    local list = G._steer[key]
    if not list then
        list = {}
        for _, r in ipairs(G.rects) do
            if r.kind == "ladder" then
                local fu, fw = LB.footPoint(r, W)
                local mode = LB.plan(g, fu, fw, man, oF, oR)
                if mode ~= "exit" and mode ~= "off" then list[#list + 1] = { fu, fw } end
            end
        end
        G._steer[key] = list
    end
    for k, t in ipairs(list) do out[k] = t end
    return out
end

-- pace(speed, kind, crawling) -> tiles/s a led zombie goes on her
function LB.pace(speed, kind, crawling)
    if crawling then return LB.C.CRAWL_SPEED end
    local v = tonumber(speed) or 0.7
    if kind == "ladder" or kind == "step" then v = v * LB.C.STAIR_SLOW end
    return v
end

--------------------------------------------------------------------------
-- bodies
--------------------------------------------------------------------------
-- bodyOn(g, u, w) -> "cab" | "deck" | nil: a body lying at her floor's height here is hers -- in the cab
-- (and its doorways: under her roof), on her walkways and decks, or within BODY_PAD of her deck's outline
-- (a corpse's point is not where the zombie stood: run 4 #10's lesson on the caboose)
function LB.bodyOn(g, u, w)
    if LW().sheltered(g, u, w) then return "cab" end
    if LW().heightAt(g, u, w) then return "deck" end
    local A = 7.87 * g.S
    local W = LW().MESH.EDGE * g.S
    local du = math.max(math.abs(u) - A, 0)
    local dw = math.max(math.abs(w) - W, 0)
    if math.sqrt(du * du + dw * dw) <= LB.C.BODY_PAD then return "deck" end
    return nil
end

-- groundSpot(u, w, A, W) -> u, w: where a body on her walkway is laid when she moves off -- on the ground
-- beside her flank on its side (w's), just past her hull keep-out (A, W: its half-length, half-width)
function LB.groundSpot(u, w, A, W)
    local side = (w < 0) and -1 or 1
    local lim = math.max(0, A - 0.5)
    return math.max(-lim, math.min(lim, u)), side * (W + LB.C.BODY_OUT)
end

-- blocks(g, u, w, id, oF, oR) -> a zombie at (u, w) blocks the way out of the cab by door id: it stands in
-- that doorway, or within BLOCK_R of the point on its landing a man leaving is put at
function LB.blocks(g, u, w, id, oF, oR)
    -- the doorway's own rect (where() names the CAB where the two overlap -- the doorway's inner half)
    for _, r in ipairs(LB.rects(g, oF, oR)) do
        if r.kind == "door" and r.id == ("door" .. id) and inR(r, u, w) then return true end
    end
    local pu, pw = LB.doorPoint(g, id)
    return pu ~= nil and dist(u, w, pu, pw) <= LB.C.BLOCK_R
end

print("[Railroader] RR_LocoBoard.lua: loaded OK (zombies on the locomotive)")

return LB
