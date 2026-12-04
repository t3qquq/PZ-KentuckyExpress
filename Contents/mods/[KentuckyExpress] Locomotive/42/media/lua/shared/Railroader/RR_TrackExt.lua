--***********************************************************************
-- Railroader / RR_TrackExt  (Task 3.E package B: a mod's own track, the PURE half)
--
-- Another mod registers a whole track graph under its own id prefix ("mano:"); it is merged into
-- our net "main" as an OVERLAY (owner, 2026-10-19 -- docs/TRACK_EXTENSION_DESIGN.md §3.1), so a
-- train never changes net and every per-net rule (the switch lock, the wheels setting the points,
-- spring-back, the wye reversal, the save, the wire) applies to a mod's switch as written.
--
-- This file is the part that needs no engine: validation, normalisation (a deep copy, so the
-- caller can never change our graph by mutating its own tables afterwards), the closed-edge
-- split, and the stranded-train stub route. RR_TrackGraph owns the merge; the adapters
-- (RR_APIClient / RR_APIServer, RR_TrainEntity, RR_ServerTrain, RR_MPClient) own the engine.
--
-- validate(prefix, def, base) -> ndef | nil, reason, detail
--   def  = { edges = { [id] = { {x,y,z, name?, open?, tags?}, ... } },
--            switches = { { id, at = {x,y,z}, throat, through, diverge }, ... } }
--   base = { edges = { [id] = nodes }, switches = { ... } } -- OUR authored net (never changed)
--   The first offence refuses the whole graph, named.
--***********************************************************************

print("[Railroader] RR_TrackExt.lua: loading...")
local Geom      = RR and RR.Geom      or require("Railroader/RR_Geom")
local TrackData = RR and RR.TrackData or require("Railroader/RR_TrackData")
local Graph     = RR and RR.TrackGraph or require("Railroader/RR_TrackGraph")

local TE = {}

-- THE KNOB (live, default on): off withdraws every overlay from the graph, exactly as if the
-- mods were removed (a train standing on one is stranded, §3.3) -- RR_TrackGraph reads it.
TE.enabled = true

TE.C = {
    MAX_EDGES     = 2000,
    MAX_NODES     = 20000,
    MAX_SWITCHES  = 500,
    LEG_TOL       = 1.0,   -- a switch's `at` lies this close to each leg's edge (our own coherence rule)
    SWITCH_CLEAR  = 1.0,   -- a mod switch is no closer than this to one of OURS (one point, one switch)
    OVERLAP_TOL   = 0.3,   -- a mod edge closer than this to one of our edges is ON it...
    OVERLAP_RUN   = 1.0,   -- ...and refused if it stays on it for this many tiles (a crossing is a point)
    JOIN_FREE     = 1.5,   -- except within this of one of the mod's own switch points (the join)
    SAMPLE        = 0.5,   -- the overlap test samples a mod edge every this many tiles
    -- STRANDED (§3.3) is measured at her two TRUCK points, which stand ON the rails by
    -- construction (the body is the chord between them) -- never at her body centre, which on one
    -- of our 45-degree nodes stands 1.95 tiles off both legs with nothing wrong at all (found
    -- 2026-10-19 by harness_consist with no track registered). Hence a tight tolerance:
    OFF_GRAPH_TOL = 1.0,   -- a truck point further than this from every registered rail = stranded
    OFF_GRAPH_WRECK = 6.0, -- a wreck: derailPose shoves her 1.5 tiles and yaws her ~22 deg
    UNDER_TOL     = 0.1,   -- a re-anchor is accepted only if the new route passes this close (§3.5)
    PLACE_TOL     = 8,     -- a switch's drawn tile (`place`) stands this close to its `at`, in tiles
    PLACE_SPRITES = 8,     -- and draws at most this many tiles
}

local BRAKE = { forward = true, backward = true, both = true }
local LEGS  = { "throat", "through", "diverge" }
local EPS   = 1e-6

local function isInt(v) return type(v) == "number" and v == math.floor(v) and v > -1e7 and v < 1e7 end

-- prefix: letters, digits, underscore, starting with a letter; never "main" (our net) or "rr"
-- (our own prefix, kept for us).
function TE.validPrefix(prefix)
    if type(prefix) ~= "string" or not prefix:match("^[%a][%w_]*$") or #prefix > 32 then return false end
    local p = prefix:lower()
    return p ~= "main" and p ~= "rr"
end

local function owns(prefix, id)
    return type(id) == "string" and #id > #prefix + 1 and id:sub(1, #prefix + 1) == prefix .. ":"
end
TE.owns = owns

-- the prefix an id carries, or nil for one of ours
function TE.prefixOf(id)
    if type(id) ~= "string" then return nil end
    local p = id:match("^([%a][%w_]*):")
    return p
end

--------------------------------------------------------------------------
-- tags: { [key] = value }. Keys carry the prefix, except OUR `brake` (the trip stop, C2).
-- Values: a string, a number or a boolean. Only `brake` has a meaning to us.
--------------------------------------------------------------------------
local function copyTags(prefix, tags, where)
    if tags == nil then return nil end
    if type(tags) ~= "table" then return nil, "tags", where end
    local out, n = {}, 0
    for k, v in pairs(tags) do
        if k == "brake" then
            if not BRAKE[v] then return nil, "brake", where .. " brake=" .. tostring(v) end
        elseif not owns(prefix, k) then
            return nil, "tagkey", where .. " key " .. tostring(k)
        else
            local tv = type(v)
            if tv ~= "string" and tv ~= "number" and tv ~= "boolean" then
                return nil, "tagvalue", where .. " key " .. tostring(k)
            end
        end
        out[k] = v
        n = n + 1
    end
    if n == 0 then return nil end
    return out
end

local function copyNode(prefix, n, where)
    if type(n) ~= "table" then return nil, "node", where end
    if not (isInt(n.x) and isInt(n.y)) then return nil, "grid", where end
    local z = n.z or 0
    if not isInt(z) then return nil, "grid", where end
    local tags, why, det = copyTags(prefix, n.tags, where)
    if why then return nil, why, det end
    local out = { x = n.x, y = n.y, z = z }
    if n.name ~= nil then
        if type(n.name) ~= "string" then return nil, "name", where end
        out.name = n.name
    end
    if n.open then out.open = true end
    out.tags = tags
    return out
end

-- copyPlace(place, at) -> a copy of a switch's DRAWN TILE, or nil, why. `place` is how our own
-- switches get a turnout sprite onto a square that has none (RR_SwitchPlace / the server's
-- ensureSwitches) and how the switch menu finds a switch by its tile (RR_SwitchMenu: the exact
-- `place` tile is matched before any vanilla turnout sprite) -- so a mod using its OWN tiles
-- needs it carried through (Mano, 2026-10-21: registerTrack dropped it). Optional; same shape as
-- ours: { x, y, z, sprite = "..." } and/or { ..., sprites = { { sprite, dx, dy }, ... } }.
-- The sprite names are not checked against any tileset: a mod may ship its own.
local function copyPlace(place, at)
    if place == nil then return nil end
    if type(place) ~= "table" then return nil, "not a table" end
    if not (isInt(place.x) and isInt(place.y) and isInt(place.z or 0)) then return nil, "grid" end
    if Geom.dist2d(place.x, place.y, at.x, at.y) > TE.C.PLACE_TOL then return nil, "far from at" end
    local out = { x = place.x, y = place.y, z = place.z or 0 }
    if place.sprite ~= nil then
        if type(place.sprite) ~= "string" or place.sprite == "" then return nil, "sprite" end
        out.sprite = place.sprite
    end
    if place.sprites ~= nil then
        if type(place.sprites) ~= "table" or #place.sprites > TE.C.PLACE_SPRITES then return nil, "sprites" end
        out.sprites = {}
        for i, s in ipairs(place.sprites) do
            if type(s) ~= "table" or type(s.sprite) ~= "string" or s.sprite == ""
               or not isInt(s.dx or 0) or not isInt(s.dy or 0) then return nil, "sprites " .. i end
            out.sprites[i] = { sprite = s.sprite, dx = s.dx or 0, dy = s.dy or 0 }
        end
    end
    if not out.sprite and not out.sprites then return nil, "no sprite" end
    return out
end

local function copyLeg(leg)
    if type(leg) ~= "table" then return nil end
    if type(leg.edge) ~= "string" then return nil end
    if leg.toward ~= "start" and leg.toward ~= "end" then return nil end
    return { edge = leg.edge, toward = leg.toward }
end

--------------------------------------------------------------------------
-- A CLOSED EDGE (first node = last node) -- B5. `materialize` indexes a switch once per edge,
-- so a loop as one edge cannot be driven round and out (switch-network-complete). Our own track
-- answers it with data: the loop split in two halves joined at the far point by an invisible
-- joint (a three-leg switch with through == diverge). The same is done here at registration, so
-- the walk itself is never changed. The halves are `<id>#a` / `<id>#b`, the joint `<id>#j`.
--------------------------------------------------------------------------
local function closed(nodes)
    local a, b = nodes[1], nodes[#nodes]
    return #nodes >= 4 and math.abs(a.x - b.x) < EPS and math.abs(a.y - b.y) < EPS and (a.z or 0) == (b.z or 0)
end

local function sliceNodes(nodes, i, j)
    local out = {}
    for k = i, j do out[#out + 1] = nodes[k] end
    return out
end

local function nearOn(nodes, p, tol)
    local _, _, d = Graph.locateSeg(nodes, p)
    return d <= tol
end

local function splitClosed(edges, switches)
    local splits = {}
    for id, nodes in pairs(edges) do
        if closed(nodes) then splits[#splits + 1] = id end
    end
    table.sort(splits)
    for _, id in ipairs(splits) do
        local nodes = edges[id]
        local m = math.floor((#nodes + 1) / 2)
        local A, B = id .. "#a", id .. "#b"
        edges[id] = nil
        edges[A] = sliceNodes(nodes, 1, m)
        edges[B] = sliceNodes(nodes, m, #nodes)
        local close, far = nodes[1], nodes[m]
        -- every leg naming the loop goes to the half that leaves its switch point that way
        for _, sw in ipairs(switches) do
            for _, ln in ipairs(LEGS) do
                local leg = sw[ln]
                if leg and leg.edge == id then
                    local atClose = Geom.dist2d(sw.at.x, sw.at.y, close.x, close.y) < 1e-3
                    local atFar   = Geom.dist2d(sw.at.x, sw.at.y, far.x, far.y) < 1e-3
                    if atClose then
                        leg.edge = (leg.toward == "end") and A or B
                    elseif atFar then
                        leg.edge = (leg.toward == "end") and B or A
                    else
                        leg.edge = nearOn(edges[A], sw.at, TE.C.LEG_TOL) and A or B
                    end
                end
            end
        end
        switches[#switches + 1] = {
            id = id .. "#j", joint = true,
            at = { x = far.x, y = far.y, z = far.z or 0 },
            -- the shape of our own s57 (terminal N2): back along the first half, on along the second
            throat  = { edge = A, toward = "start" },
            through = { edge = B, toward = "end" },
            diverge = { edge = B, toward = "end" },
        }
    end
    return #splits
end

--------------------------------------------------------------------------
-- A grid of OUR segments, so the overlap test costs a handful of segments per sample instead of
-- every segment of the county.
--------------------------------------------------------------------------
local CELL = 8
local function segGrid(baseEdges)
    local grid = {}
    for _, nodes in pairs(baseEdges or {}) do
        if type(nodes) == "table" then
            for i = 1, #nodes - 1 do
                local a, b = nodes[i], nodes[i + 1]
                local x0, x1 = math.floor(math.min(a.x, b.x) / CELL), math.floor(math.max(a.x, b.x) / CELL)
                local y0, y1 = math.floor(math.min(a.y, b.y) / CELL), math.floor(math.max(a.y, b.y) / CELL)
                if (x1 - x0 + 1) * (y1 - y0 + 1) <= 4096 then
                    for cx = x0, x1 do
                        for cy = y0, y1 do
                            local k = cx .. "," .. cy
                            local list = grid[k]
                            if not list then list = {}; grid[k] = list end
                            list[#list + 1] = { a, b }
                        end
                    end
                end
            end
        end
    end
    return grid
end

local function segDist(a, b, px, py)
    local dx, dy = b.x - a.x, b.y - a.y
    local L2 = dx * dx + dy * dy
    if L2 < 1e-12 then return Geom.dist2d(a.x, a.y, px, py) end
    local t = ((px - a.x) * dx + (py - a.y) * dy) / L2
    if t < 0 then t = 0 elseif t > 1 then t = 1 end
    return Geom.dist2d(a.x + t * dx, a.y + t * dy, px, py)
end

local function nearBase(grid, x, y, tol)
    local cx, cy = math.floor(x / CELL), math.floor(y / CELL)
    for ix = cx - 1, cx + 1 do
        for iy = cy - 1, cy + 1 do
            local list = grid[ix .. "," .. iy]
            if list then
                for _, s in ipairs(list) do
                    if segDist(s[1], s[2], x, y) <= tol then return true end
                end
            end
        end
    end
    return false
end

-- The first stretch of a mod edge that RUNS ALONG one of our edges, or nil. Two tracks one on top
-- of the other make "which rail is she on" ambiguous for every re-anchor (the (T)/(AB) class), so
-- it is refused; a crossing at an angle is a point and passes.
local function overlapOf(nodes, grid, joins)
    local C = TE.C
    local run, px, py, pOn = 0, nil, nil, false
    for i = 1, #nodes - 1 do
        local a, b = nodes[i], nodes[i + 1]
        local L = Geom.dist2d(a.x, a.y, b.x, b.y)
        local n = math.max(1, math.ceil(L / C.SAMPLE))
        for k = (i == 1) and 0 or 1, n do
            local t = k / n
            local x, y = a.x + (b.x - a.x) * t, a.y + (b.y - a.y) * t
            local free = false
            for _, j in ipairs(joins) do
                if Geom.dist2d(x, y, j.x, j.y) <= C.JOIN_FREE then free = true; break end
            end
            local on = (not free) and nearBase(grid, x, y, C.OVERLAP_TOL)
            if on then
                if pOn then run = run + Geom.dist2d(px, py, x, y) end
                if run >= C.OVERLAP_RUN - 1e-9 then return { x = x, y = y } end
            else
                run = 0
            end
            px, py, pOn = x, y, on
        end
    end
    return nil
end

--------------------------------------------------------------------------
-- validate
--------------------------------------------------------------------------
function TE.validate(prefix, def, base)
    local C = TE.C
    if not TE.validPrefix(prefix) then return nil, "prefix", tostring(prefix) end
    if type(def) ~= "table" or type(def.edges) ~= "table" then return nil, "def", "def.edges must be a table" end
    if def.switches ~= nil and type(def.switches) ~= "table" then return nil, "def", "def.switches must be a list" end
    base = base or { edges = {}, switches = {} }
    local baseEdges = base.edges or {}

    -- edges: ids, nodes, grid, 45 degrees
    local edges, nEdges, nNodes = {}, 0, 0
    local ids = {}
    for id in pairs(def.edges) do ids[#ids + 1] = id end
    table.sort(ids, function(a, b) return tostring(a) < tostring(b) end)
    for _, id in ipairs(ids) do
        local nodes = def.edges[id]
        if not owns(prefix, id) then return nil, "edgeid", tostring(id) end
        if id:find("#", 1, true) then return nil, "edgeid", id .. " ('#' is reserved)" end
        if type(nodes) ~= "table" or #nodes < 2 then return nil, "edge", id .. " needs at least 2 nodes" end
        local out = {}
        for k, n in ipairs(nodes) do
            local cn, why, det = copyNode(prefix, n, id .. " node " .. k)
            if not cn then return nil, why, det end
            if k > 1 then
                local p = out[k - 1]
                local dx, dy = cn.x - p.x, cn.y - p.y
                if dx == 0 and dy == 0 then return nil, "repeat", id .. " node " .. k end
                if not (dx == 0 or dy == 0 or math.abs(dx) == math.abs(dy)) then
                    return nil, "angle", id .. " node " .. (k - 1) .. " -> " .. k
                end
            end
            out[k] = cn
        end
        edges[id] = out
        nEdges, nNodes = nEdges + 1, nNodes + #out
        if nEdges > C.MAX_EDGES then return nil, "toomany", "more than " .. C.MAX_EDGES .. " edges" end
        if nNodes > C.MAX_NODES then return nil, "toomany", "more than " .. C.MAX_NODES .. " nodes" end
    end
    if nEdges == 0 then return nil, "def", "no edges" end

    -- switches
    local switches, seenSw = {}, {}
    for k, sw in ipairs(def.switches or {}) do
        local where = "switch " .. k
        if type(sw) ~= "table" then return nil, "switch", where end
        if not owns(prefix, sw.id) then return nil, "switchid", tostring(sw.id) end
        if sw.id:find("#", 1, true) then return nil, "switchid", sw.id .. " ('#' is reserved)" end
        if seenSw[sw.id] then return nil, "switchid", sw.id .. " twice" end
        seenSw[sw.id] = true
        local at = type(sw.at) == "table" and sw.at
        if not (at and isInt(at.x) and isInt(at.y) and isInt(at.z or 0)) then return nil, "grid", sw.id .. " at" end
        local out = { id = sw.id, at = { x = at.x, y = at.y, z = at.z or 0 } }
        if sw.place ~= nil then
            local pl, pwhy = copyPlace(sw.place, out.at)
            if not pl then return nil, "place", sw.id .. " place: " .. tostring(pwhy) end
            out.place = pl
        end
        local own = false
        for _, ln in ipairs(LEGS) do
            local leg = copyLeg(sw[ln])
            if not leg then return nil, "leg", sw.id .. " " .. ln end
            local nodes
            if owns(prefix, leg.edge) then
                nodes = edges[leg.edge]; own = true
            elseif TE.prefixOf(leg.edge) == nil then
                nodes = baseEdges[leg.edge]
            end
            if not nodes then return nil, "legedge", sw.id .. " " .. ln .. " -> " .. leg.edge end
            local _, _, d = Graph.locateSeg(nodes, out.at)
            if d > C.LEG_TOL then return nil, "legfar", sw.id .. " " .. ln .. string.format(" (%.2f tiles)", d) end
            out[ln] = leg
        end
        if not own then return nil, "noleg", sw.id .. " names none of its own edges" end
        for _, ours in ipairs(base.switches or {}) do
            if ours.at and Geom.dist2d(ours.at.x, ours.at.y, out.at.x, out.at.y) < C.SWITCH_CLEAR then
                return nil, "switchclash", sw.id .. " sits on our " .. tostring(ours.id)
            end
        end
        switches[#switches + 1] = out
        if #switches > C.MAX_SWITCHES then return nil, "toomany", "more than " .. C.MAX_SWITCHES .. " switches" end
    end

    -- runs along one of our edges
    local grid = segGrid(baseEdges)
    local joins = {}
    for _, sw in ipairs(switches) do joins[#joins + 1] = sw.at end
    for _, id in ipairs(ids) do
        local hit = overlapOf(edges[id], grid, joins)
        if hit then return nil, "overlap", string.format("%s runs along our track at (%.1f, %.1f)", id, hit.x, hit.y) end
    end

    local nSplit = splitClosed(edges, switches)
    return { prefix = prefix, edges = edges, switches = switches,
             count = { edges = nEdges, nodes = nNodes, switches = #switches, closed = nSplit } }
end

--------------------------------------------------------------------------
-- THE STRANDED TRAIN'S STUB (§3.3, owner: she stands where she is and does not move). When no
-- registered rail lies under a train -- the mod that owned it was removed, or has not registered
-- yet -- she is not re-anchored onto the nearest of our rails (that MOVES her, possibly hundreds of
-- tiles). She keeps a short straight stub of track through her own centre, along her own heading,
-- long enough for her whole consist, and is held there with no traction; a later registration
-- that puts rails under her re-anchors her from that same point.
--   stub(cx, cy, cz, hx, hy, back, front) -> route, sHere
-- `back` / `front`: tiles of track behind / ahead of her centre (both > 0).
--------------------------------------------------------------------------
function TE.stub(cx, cy, cz, hx, hy, back, front)
    local L = math.sqrt(hx * hx + hy * hy)
    if L < 1e-9 then hx, hy, L = 1, 0, 1 end
    hx, hy = hx / L, hy / L
    back, front = math.max(1, back or 1), math.max(1, front or 1)
    local nodes = {
        { x = cx - hx * back, y = cy - hy * back, z = cz or 0 },
        { x = cx,             y = cy,             z = cz or 0 },
        { x = cx + hx * front, y = cy + hy * front, z = cz or 0 },
    }
    local route = TrackData.buildRoute(nodes, { looped = false })
    route.stub = true
    return route, back
end

-- trucks(x, y, hx, hy, hw) -> { centre, p1, p2 }: her centre and the two truck points of a body
-- centred at (x, y) along (hx, hy). The trucks are on the rails at one of our 45-degree nodes,
-- where the centre is not; the CENTRE is on the rail on a straight whatever heading she was
-- handed (an admin spawn hands the player's facing, which need not be the rails'). A train is on
-- the graph when ANY of the three is (TrackGraph.railGap takes the best).
function TE.trucks(x, y, hx, hy, hw)
    local L = math.sqrt((hx or 0) ^ 2 + (hy or 0) ^ 2)
    if L < 1e-9 then hx, hy, L = 1, 0, 1 end
    hx, hy, hw = hx / L, hy / L, hw or 0
    return { { x = x, y = y }, { x = x - hx * hw, y = y - hy * hw }, { x = x + hx * hw, y = y + hy * hw } }
end

--------------------------------------------------------------------------
-- under(oldRoute, oldD, newRoute) -> true when the new route passes under her (§3.5): the
-- centreline point she stood on lies ON the new route's rails, to UNDER_TOL. Two parallel tracks
-- are at least 0.707 apart, so a re-anchor onto the neighbour fails this by construction.
-- Measured against the new route's RAILS and not against the point her new mileage names: the
-- server locates from her BODY pose (the chord between the trucks), which on a 45-degree node
-- stands off the rail, so the mileage a correct re-anchor picks can sit a tile along from her
-- centreline point with nothing wrong at all (found 2026-10-19 by harness_consist with no track
-- registered -- the first cut of this test refused those).
--------------------------------------------------------------------------
function TE.under(oldRoute, oldD, newRoute, newD, tol)
    local Spline = RR and RR.Spline
    if not (oldRoute and newRoute and Spline and newRoute.nodes) then return true end
    local a = Spline.sample(oldRoute, oldD or 0)
    local _, _, d = Graph.locateSeg(newRoute.nodes, a)
    return d <= (tol or TE.C.UNDER_TOL)
end

--------------------------------------------------------------------------
-- THE TRIP STOP (Task 3.E C2; owner, 2026-10-19). A mod puts OUR tag `brake` on a node of its own
-- track: "forward" | "backward" | "both", relative to that edge's node order. A train whose centre
-- passes it that way is stopped -- throttle to 0, the brake on full -- until she stands; then the
-- brake comes off by itself and traction stays withheld until the driver brings the throttle back
-- to 0 himself (he pulls away on his own). Decided by the process that simulates her (singleplayer
-- or the server); never by a third-party event. The MP client predicts it with the same functions.
-- No persistence: a trip is a few seconds of one train's life. Off with the feature's knob only.
--------------------------------------------------------------------------
TE.TRIP_MAX_STEP = 20      -- a mileage jump larger than this in one tick is a re-base, never a pass
TE.TRIP_STOPPED  = 0.05    -- m/s: she stands
TE.trips = 0

-- tripCrossed(route, d0, d1) -> the brake entry crossed between two ticks in a direction it acts
-- in, or nil. Only the route's own brake list is scanned (RR_TrackGraph.brakesOf).
function TE.tripCrossed(route, d0, d1)
    local list = route and route.brakes
    if not (list and d0 and d1) then return nil end
    local step = d1 - d0
    if step == 0 or math.abs(step) > TE.TRIP_MAX_STEP then return nil end
    local s = (step > 0) and 1 or -1
    for _, b in ipairs(list) do
        local c = route.cum and route.cum[b.i]
        if c and ((s > 0 and c > d0 + EPS and c <= d1 + EPS) or (s < 0 and c < d0 - EPS and c >= d1 - EPS)) then
            local along = s * (b.dir or 1)
            if b.mode == "both" or (b.mode == "forward" and along > 0) or (b.mode == "backward" and along < 0) then
                return b
            end
        end
    end
    return nil
end

-- tripControls(e, throttle, brake) -> throttle, brake: what the drive step is handed while a trip
-- holds her -- no traction, and the brake full until she stands.
function TE.tripControls(e, throttle, brake)
    local t = e and e._trip
    if not t then return throttle, brake end
    return 0, t.stopped and brake or 1
end

-- tripAfter(e, d0, d1, throttleInput) -> true on the tick a trip stop catches her. Also moves the
-- latch on: stopped once she stands, released once the driver's own throttle reads 0 after that.
function TE.tripAfter(e, d0, d1, throttleInput)
    if not e then return false end
    local newly = false
    if not e._trip and TE.enabled and TE.tripCrossed(e.route, d0, d1) then
        e._trip = { stopped = false }
        TE.trips = TE.trips + 1
        newly = true
    end
    local t = e._trip
    if t then
        if not t.stopped and math.abs((e.drive and e.drive.v) or 0) < TE.TRIP_STOPPED then t.stopped = true end
        if t.stopped and (throttleInput or 0) <= 0 then e._trip = nil end
    end
    return newly
end

RR = RR or {}
RR.TrackExt = TE
print("[Railroader] RR_TrackExt.lua: loaded OK")
return TE
