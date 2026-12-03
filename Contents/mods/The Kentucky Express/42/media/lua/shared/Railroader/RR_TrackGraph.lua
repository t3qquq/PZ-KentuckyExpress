--***********************************************************************
-- Railroader / RR_TrackGraph  (switches / turnouts -- the track GRAPH)
--
-- The track is a GRAPH, not one polyline:
--   * edge   = a named polyline. Its own node order names its two ends:
--              "start" (nodes[1]) and "end" (nodes[#nodes]).
--   * switch = a turnout at a point `at` with THREE legs. A leg is an
--              { edge = <id>, toward = "start"|"end" } pair: the direction the leg
--              leaves `at` along that edge.
--                throat  -- the POINTS end: the only leg where the switch decides
--                through -- where a FACING train goes when the switch is NORMAL
--                diverge -- where a FACING train goes when it is REVERSE
--
-- Facing vs trailing is NOT a property of a switch -- it is WHICH LEG YOU ARRIVE
-- ON, so it is derived here, never registered:
--   arrive on the throat        -> FACING:   the state picks through / diverge
--   arrive on through / diverge -> TRAILING: you always come out at the throat and
--                                 the state does not change your path.
-- (Run-through -- taking a trailing switch set against you -- is deferred; the walk
-- already knows the arrival leg, so it is one check away in the junction step.)
--
-- materialize() walks the graph from the net's ORIGIN, consulting switch states at
-- each junction, and returns ONE node list -- fed to the plain RR_TrackData.buildRoute.
-- So RR_Spline / RR_Body / the collider / crush are untouched: they still only ever
-- see a built polyline (model B).
--
-- Distance stays anchored at the origin (main node[1] = the depot), so a loco's
-- `distance`, the depot spawn and the save data all keep their meaning. Throwing a
-- switch re-materializes the path; the drive layer only re-points a loco's route
-- while it is still on the SHARED PREFIX of the old and new paths
-- (sharedPrefixDist), so a body that already committed past a fork never teleports.
--
-- KNOWN LIMIT (deferred): the path is materialized from the origin travelling
-- FORWARD, so a switch whose throat faces away from the origin is passed trailing
-- and its branch is not reachable by BACKING into it. Backing into a siding needs
-- per-loco materialization from (edge, position, direction) + a graph-position save
-- format; not needed by the current topology.
--***********************************************************************

print("[Railroader] RR_TrackGraph.lua: loading...")
local Geom      = RR and RR.Geom      or require("Railroader/RR_Geom")
local TrackData = RR and RR.TrackData or require("Railroader/RR_TrackData")
local Spline    = RR and RR.Spline    or require("Railroader/RR_Spline")

local TrackGraph = {}
-- netId -> { edges = { edgeId -> nodes }, switches = { sw, ... },
--            origin = { edge, toward }, states = { swId -> "normal"|"reverse" },
--            _built = { stateKey -> built route }, _edges = { edgeId -> built edge } }
TrackGraph.defs = {}

local EPS       = 1e-3
local MAX_HOPS  = 64      -- junction traversals per walk (loop guard)
local MAX_NODES = 4096

--------------------------------------------------------------------------
-- projectOnSeg: project (px,py) onto segment a->b. Returns (t clamped to [0,1],
-- distance from the point to the projection). Pure geometry.
--------------------------------------------------------------------------
local function projectOnSeg(ax, ay, bx, by, px, py)
    local dx, dy = bx - ax, by - ay
    local L2 = dx * dx + dy * dy
    if L2 < 1e-9 then return 0, Geom.dist2d(ax, ay, px, py) end
    local t = ((px - ax) * dx + (py - ay) * dy) / L2
    if t < 0 then t = 0 elseif t > 1 then t = 1 end
    return t, Geom.dist2d(ax + t * dx, ay + t * dy, px, py)
end

--------------------------------------------------------------------------
-- locateSeg(nodes, at): the segment index i whose body passes closest to `at`,
-- plus the fraction t along it and that distance. A switch is authored to sit ON
-- a segment, so the match is exact.
--------------------------------------------------------------------------
function TrackGraph.locateSeg(nodes, at)
    local bestI, bestT, bestD = 1, 0, math.huge
    for i = 1, #nodes - 1 do
        local a, b = nodes[i], nodes[i + 1]
        local t, d = projectOnSeg(a.x, a.y, b.x, b.y, at.x, at.y)
        if d < bestD then bestD, bestI, bestT = d, i, t end
    end
    return bestI, bestT, bestD
end

--------------------------------------------------------------------------
-- A THROUGH-ROUTE MAY PASS THE SAME RAILS TWICE, AND THEN "THE NEAREST POINT" HAS TWO
-- ANSWERS (player report, a co-op host, 2026-11-04: *"we used the loop around the tower to
-- turn the train and 4 cars around; after a short time the train turned itself back around --
-- Forward was now Reverse"*).
--
-- materializeThrough walks BOTH ways from the loco, and a walk that enters a turning loop (the
-- Brandenburg N2 balloon, the Muldraugh and Louisville loops) comes back out onto the track it
-- went in by, heading the other way, and carries on along it. So a train standing just past a
-- balloon has a route that covers the rails behind the loop TWICE: once running toward the
-- loop (low mileage, the reversed half of the walk) and once running away from it (her own
-- pass). Measured offline on the shipped net, s55 reverse, eastbound at (2300,6696): the
-- point is passed at mile 18259.49 (tangent WEST) and 18617.49 (tangent EAST, hers);
-- locateSeg returns the first, i.e. the wrong pass with the tangent the wrong way round.
--
-- locateOnRoute(route, x, y, hx, hy, near, passes) -> s, off, i, t, nPasses
--   Among the segments that lie on the SAME rails as the nearest one (within SAME_RAILS), take
--   the one running WITH the heading (hx, hy) when one is given and one does; then the one whose
--   mileage is nearest `near` when that is given; otherwise the first, which is exactly
--   locateSeg's answer -- so on a route that passes the point once nothing changes at all.
--   `passes` (optional, a table) receives the distinct pass mileages in route order; nPasses
--   counts them either way, so a caller can cache a single-pass answer for ever.
--------------------------------------------------------------------------
TrackGraph.SAME_RAILS = 0.05   -- tiles: two passes of one rail are bit-identical; two tracks are >= 0.707 apart
TrackGraph.PASS_GAP   = 2.0    -- tiles of mileage: candidates closer than this are one pass (a shared node)
local LOR = { s = {}, off = {}, i = {}, t = {}, agree = {} }   -- locateOnRoute's per-pass scratch

function TrackGraph.locateOnRoute(route, x, y, hx, hy, near, passes)
    local nodes = route and route.nodes
    local n = nodes and #nodes or 0
    if n < 2 then return nil end
    local cum, segLen = route.cum, route.segLen
    local bestOff = math.huge
    for i = 1, n - 1 do
        local a, b = nodes[i], nodes[i + 1]
        local _, d = projectOnSeg(a.x, a.y, b.x, b.y, x, y)
        if d < bestOff then bestOff = d end
    end
    local lim = bestOff + TrackGraph.SAME_RAILS
    local useH = hx and hy and (hx * hx + hy * hy) > 1e-12
    -- One representative per PASS: within a pass the segment nearest the point wins, first on a tie
    -- -- locateSeg's own rule, so a shared node answers exactly as it always did. The heading and
    -- `near` only ever choose BETWEEN passes. Module-level scratch, so a call allocates nothing.
    local rS, rOff, rI, rT, rAg = LOR.s, LOR.off, LOR.i, LOR.t, LOR.agree
    local nPasses, lastS, acc = 0, nil, 0
    for i = 1, n - 1 do
        local a, b = nodes[i], nodes[i + 1]
        local L = (segLen and segLen[i]) or Geom.dist2d(a.x, a.y, b.x, b.y)
        local base = (cum and cum[i]) or acc
        acc = base + L
        local t, d = projectOnSeg(a.x, a.y, b.x, b.y, x, y)
        if d <= lim then
            local s = base + t * L
            local fresh = (lastS == nil) or math.abs(s - lastS) > TrackGraph.PASS_GAP
            lastS = s
            if fresh then nPasses = nPasses + 1 end
            if fresh or d < rOff[nPasses] then
                rS[nPasses], rOff[nPasses], rI[nPasses], rT[nPasses] = s, d, i, t
                rAg[nPasses] = (not useH) or ((b.x - a.x) * hx + (b.y - a.y) * hy) > 0
            end
        end
    end
    local k = 1
    for j = 2, nPasses do
        local better
        if rAg[j] ~= rAg[k] then better = rAg[j]
        elseif near then better = math.abs(rS[j] - near) < math.abs(rS[k] - near) - 1e-9
        else better = false end
        if better then k = j end
    end
    if passes then
        for j = 1, nPasses do passes[j] = rS[j] end
        for j = nPasses + 1, #passes do passes[j] = nil end
    end
    if nPasses == 0 then return nil end
    return rS[k], rOff[k], rI[k], rT[k], nPasses
end

--------------------------------------------------------------------------
-- posOn(builtEdge, at): arc length along that edge to the point `at`.
--------------------------------------------------------------------------
local function posOn(builtEdge, at)
    local i, t = TrackGraph.locateSeg(builtEdge.nodes, at)
    return (builtEdge.cum[i] or 0) + t * (builtEdge.segLen[i] or 0)
end

--------------------------------------------------------------------------
-- materialize(edgeNodeMap, switches, states, origin): walk the graph and return
-- the single node list a loco starting at `origin` follows. PURE (no engine, no
-- registry) -> unit-tested offline.
--   edgeNodeMap = { edgeId -> { {x,y,z,name?}, ... } }
--   origin      = { edge = <id>, toward = "start"|"end" }
--------------------------------------------------------------------------
-- `cache` (optional): { [nodes table] = built edge } kept by the registry between calls -- with a
-- mod's few hundred edges merged in, rebuilding every edge on every walk made a re-anchor cost
-- grow with the size of the county (measured 2026-10-19). Keyed by the node TABLE, so an edge
-- whose nodes were replaced is never answered from a stale entry.
function TrackGraph.materialize(edgeNodeMap, switches, states, origin, cache)
    states   = states or {}
    switches = switches or {}

    -- Build each edge once so we can talk in arc length along it.
    local built = {}
    for id, nodes in pairs(edgeNodeMap) do
        if type(nodes) == "table" and #nodes >= 2 then
            local b = cache and cache[nodes]
            if not b then
                b = TrackData.buildRoute(nodes, { looped = false })
                for i = 1, #nodes do if nodes[i].tags then b.tagged = true; break end end
                if cache then cache[nodes] = b end
            end
            built[id] = b
        end
    end
    local originEdge = built[origin and origin.edge]
    if not originEdge then return {} end

    -- Index switches per edge they touch, by arc position, so the walk can ask
    -- "what is the next junction ahead of me on this edge".
    local byEdge = {}
    for _, sw in ipairs(switches) do
        local seen = {}
        for _, legName in ipairs({ "throat", "through", "diverge" }) do
            local leg = sw[legName]
            if leg and built[leg.edge] and not seen[leg.edge] then
                seen[leg.edge] = true
                byEdge[leg.edge] = byEdge[leg.edge] or {}
                table.insert(byEdge[leg.edge], { sw = sw, s = posOn(built[leg.edge], sw.at) })
            end
        end
    end
    for _, list in pairs(byEdge) do
        table.sort(list, function(a, b) return a.s < b.s end)
    end

    local out = {}
    -- `tags` (Task 3.E C1): a mod's own node data, carried by REFERENCE onto the built route so
    -- RR_API can hand it back. Our authored nodes carry none, so for our track every node is
    -- built exactly as before. A tagged node that coincides with the point already emitted (an
    -- edge's end at a junction, or where the walk starts) gives its tags to that point.
    -- `tdir` (C2, the trip stop): the walk's direction ALONG THE TAGGED NODE'S OWN EDGE, +1 in
    -- its node order -- the only direction a mod's data can name, so the only one a `brake` tag
    -- can be declared in. Kept on the emitted node beside its tags (materializeThrough flips it
    -- for the half it reverses).
    local function push(p, name, tags, tdir)
        if not p then return end
        local last = out[#out]
        if last and Geom.dist2d(last.x, last.y, p.x, p.y) <= EPS then
            if tags and not last.tags then last.tags, last.tagDir = tags, tdir end
            return
        end
        out[#out + 1] = { x = p.x, y = p.y, z = p.z or 0, name = name, tags = tags,
                          tagDir = tags and tdir or nil }
    end
    -- the tags of the edge node at arc position s, if any (an edge's two ends are only ever
    -- emitted as SAMPLES, which carry no node data)
    local function tagsAt(e, s)
        for i = 1, e.count do
            local nd = e.nodes[i]
            if nd.tags and math.abs((e.cum[i] or 0) - s) <= EPS then return nd.tags end
        end
        return nil
    end

    local edgeId = origin.edge
    local dir    = (origin.toward == "start") and -1 or 1
    local s      = origin.s or ((dir > 0) and 0 or originEdge.length)
    local fromSw = nil   -- the junction we just left: don't re-trigger on it

    for _ = 1, MAX_HOPS do
        local e = built[edgeId]
        if not e then break end

        -- Next junction ahead on this edge, in our direction of travel.
        local nxt
        for _, ent in ipairs(byEdge[edgeId] or {}) do
            if ent.sw ~= fromSw then
                if dir > 0 and ent.s > s + EPS then
                    if (not nxt) or ent.s < nxt.s then nxt = ent end
                elseif dir < 0 and ent.s < s - EPS then
                    if (not nxt) or ent.s > nxt.s then nxt = ent end
                end
            end
        end
        local sTarget = nxt and nxt.s or ((dir > 0) and e.length or 0)

        -- Emit: where we stand, the edge's own nodes we pass, then the target point.
        push(Spline.sample(e, s), nil, e.tagged and tagsAt(e, s) or nil, dir)
        if dir > 0 then
            for i = 1, e.count do
                local ci = e.cum[i]
                if ci and ci > s + EPS and ci < sTarget - EPS then push(e.nodes[i], e.nodes[i].name, e.nodes[i].tags, dir) end
            end
        else
            for i = e.count, 1, -1 do
                local ci = e.cum[i]
                if ci and ci < s - EPS and ci > sTarget + EPS then push(e.nodes[i], e.nodes[i].name, e.nodes[i].tags, dir) end
            end
        end
        push(Spline.sample(e, sTarget), nxt and (nxt.sw.id .. "_at") or nil, e.tagged and tagsAt(e, sTarget) or nil, dir)

        if not nxt then break end                 -- edge ran out: dead end / buffer stop
        if #out >= MAX_NODES then break end

        -- At the junction. Which leg did we arrive on? We came from the part of this
        -- edge BEHIND us, i.e. the leg leaving `at` opposite to our travel direction.
        local sw           = nxt.sw
        local arriveToward = (dir > 0) and "start" or "end"
        local function isArrivalLeg(leg)
            return leg and leg.edge == edgeId and leg.toward == arriveToward
        end

        local exit
        if isArrivalLeg(sw.throat) then
            -- FACING: we came up the points -- the switch decides.
            exit = (states[sw.id] == "reverse") and sw.diverge or sw.through
        else
            -- TRAILING: arrived on through/diverge -- always out at the throat, and
            -- the state is irrelevant to our path (run-through check would go here).
            exit = sw.throat
        end
        if not (exit and built[exit.edge]) then break end

        edgeId = exit.edge
        dir    = (exit.toward == "end") and 1 or -1
        s      = posOn(built[edgeId], sw.at)
        fromSw = sw
    end

    return out
end

--------------------------------------------------------------------------
-- materializeThrough(edgeMap, switches, states, here): the node list a loco AT
-- `here = {edge, s, dir}` follows, extending BOTH ways -- forward in `dir` (ahead)
-- and backward in -dir (behind, giving the rear-truck tail AND the track it would
-- take if reversed). Returns (nodes, sHere) where sHere is the loco's arc position
-- on the returned polyline. Centering on the loco is what lets a re-materialize be
-- pose-continuous (sHere maps back to the same world point) and what makes a switch
-- facing AGAINST the travel direction reachable: once the loco is past it, the
-- behind-walk arrives on its throat -> facing -> its branch is included. PURE.
--------------------------------------------------------------------------
function TrackGraph.materializeThrough(edgeMap, switches, states, here, cache)
    local dir          = (here.dir and here.dir < 0) and -1 or 1
    local aheadToward  = (dir > 0) and "end" or "start"
    local behindToward = (dir > 0) and "start" or "end"
    local ahead  = TrackGraph.materialize(edgeMap, switches, states, { edge = here.edge, s = here.s, toward = aheadToward }, cache)
    local behind = TrackGraph.materialize(edgeMap, switches, states, { edge = here.edge, s = here.s, toward = behindToward }, cache)

    local nodes = {}
    for i = #behind, 1, -1 do                                      -- behind reversed, ends at the loco
        local n = behind[i]
        if n.tagDir then n.tagDir = -n.tagDir end                  -- ...and so is its walk (C2)
        nodes[#nodes + 1] = n
    end
    local sHere = 0
    for i = 1, #behind - 1 do
        sHere = sHere + Geom.dist2d(behind[i].x, behind[i].y, behind[i + 1].x, behind[i + 1].y)
    end
    for i = 2, #ahead do nodes[#nodes + 1] = ahead[i] end          -- ahead, skipping the shared loco point
    return nodes, sHere
end

--------------------------------------------------------------------------
-- graphLocate(edgeMap, x, y): reverse lookup -- the edge whose body passes closest
-- to (x,y), with the arc position `s` along it and the unit tangent there (pointing
-- toward the edge's "end"). Used to re-anchor a loco from its true world position
-- (so persistence needs no graph coords: the IsoAnimal's saved x,y is enough).
--------------------------------------------------------------------------
function TrackGraph.graphLocate(edgeMap, x, y)
    local best
    for id, nodes in pairs(edgeMap) do
        if type(nodes) == "table" and #nodes >= 2 then
            local i, t, d = TrackGraph.locateSeg(nodes, { x = x, y = y })
            if (not best) or d < best.d then
                local a, b = nodes[i], nodes[i + 1]
                local tx, ty = Geom.normalize2d(b.x - a.x, b.y - a.y)
                local s = 0
                for k = 1, i - 1 do s = s + Geom.dist2d(nodes[k].x, nodes[k].y, nodes[k + 1].x, nodes[k + 1].y) end
                s = s + t * Geom.dist2d(a.x, a.y, b.x, b.y)
                best = { edge = id, s = s, tx = tx, ty = ty, d = d }
            end
        end
    end
    return best
end

--------------------------------------------------------------------------
-- sharedPrefixDist(routeA, routeB): the distance up to which two BUILT routes are
-- the same physical path (arc length to the last identical node). Beyond it they
-- differ, so re-pointing a loco there would move it to another track. PURE.
--------------------------------------------------------------------------
function TrackGraph.sharedPrefixDist(a, b)
    if not (a and b) then return 0 end
    local n, k = math.min(a.count, b.count), 0
    for i = 1, n do
        local na, nb = a.nodes[i], b.nodes[i]
        if Geom.dist2d(na.x, na.y, nb.x, nb.y) > EPS then break end
        k = i
    end
    if k == 0 then return 0 end
    return a.cum[k] or 0
end

--------------------------------------------------------------------------
-- Registry / state.
--   register(netId, { edges = { id -> nodes }, switches = {...}, origin = {...} })
-- The net's OWN id doubles as an edge: its nodes come from the authored route
-- registry (RR.Routes) unless `edges[netId]` overrides it. Origin defaults to that
-- edge travelled from its start, so distance 0 stays "main node[1]" (the depot).
--------------------------------------------------------------------------
--------------------------------------------------------------------------
-- OVERLAYS (Task 3.E package B, docs/TRACK_EXTENSION_DESIGN.md). A def keeps what WE authored in
-- `d.base` and every mod's validated graph in `d.overlays[prefix]`; `d.edges` / `d.switches` are
-- the MERGED view every consumer already reads (materialize, graphLocate, the save, the wire, the
-- switch lock, the open-end scan). With no overlay the merged view IS the authored tables -- the
-- same objects, not copies -- so a world nobody registered track in is byte for byte what it was.
-- `d.gen` counts graph changes; it is folded into stateKey (below) only once it is non-zero, so
-- the route-rebuild trigger every train already watches fires on a registration too.
-- Overlays are merged in prefix order, ours first, so the merge is deterministic.
--------------------------------------------------------------------------
local function overlaysOn()
    local TE = RR and RR.TrackExt
    return not (TE and TE.enabled == false)
end

local function merge(d)
    local names = {}
    if overlaysOn() then
        for prefix in pairs(d.overlays or {}) do names[#names + 1] = prefix end
    end
    table.sort(names)
    if #names == 0 then
        d.edges, d.switches = d.base.edges, d.base.switches
    else
        local edges, switches = {}, {}
        for id, nodes in pairs(d.base.edges) do edges[id] = nodes end
        for i, sw in ipairs(d.base.switches) do switches[i] = sw end
        for _, prefix in ipairs(names) do
            local ov = d.overlays[prefix]
            for id, nodes in pairs(ov.edges or {}) do edges[id] = nodes end
            for _, sw in ipairs(ov.switches or {}) do switches[#switches + 1] = sw end
        end
        d.edges, d.switches = edges, switches
    end
    for _, sw in ipairs(d.switches) do
        assert(sw.id and sw.at and sw.throat and sw.through and sw.diverge,
               "RR_TrackGraph: a switch needs id, at, throat, through, diverge")
        if d.states[sw.id] == nil then d.states[sw.id] = "normal" end
    end
    d._built = {}
    d._edgeB = nil          -- routeLeg's built-edge cache (below)
    d._mb    = nil          -- materialize's built-edge cache
    d._sk    = nil          -- stateKey's memo (below): the switch list and the generation changed
end

function TrackGraph.register(netId, def)
    assert(type(netId) == "string", "RR_TrackGraph.register: netId must be a string")
    assert(type(def) == "table", "RR_TrackGraph.register: def must be a table")
    local d = TrackGraph.defs[netId] or { states = {} }
    d.base     = { edges = def.edges or {}, switches = def.switches or {} }
    d.origin   = def.origin or { edge = netId, toward = "end" }
    d.states   = d.states or {}
    d.overlays = d.overlays or {}
    d.gen      = d.gen or 0
    merge(d)
    TrackGraph.defs[netId] = d
    print("[Railroader] track graph: net '" .. netId .. "' -- "
          .. tostring(#d.switches) .. " switch(es).")
    return d
end

-- setOverlay(netId, prefix, ndef): a VALIDATED graph (RR_TrackExt.validate) under `prefix`,
-- replacing that prefix's previous one whole; nothing of ours and nothing of another prefix is
-- touched. A switch keeps its lever across a re-registration (its state is keyed by id).
function TrackGraph.setOverlay(netId, prefix, ndef)
    local d = TrackGraph.defs[netId]
    if not (d and type(prefix) == "string" and type(ndef) == "table") then return false end
    d.overlays[prefix] = ndef
    d.gen = (d.gen or 0) + 1
    merge(d)
    return true
end

-- clearOverlay(netId, prefix) -> true when there was one. Its switches' levers stay in d.states
-- (and in the save), so a mod that comes back finds them where they were left.
function TrackGraph.clearOverlay(netId, prefix)
    local d = TrackGraph.defs[netId]
    if not (d and d.overlays and d.overlays[prefix]) then return false end
    d.overlays[prefix] = nil
    d.gen = (d.gen or 0) + 1
    merge(d)
    return true
end

-- refreshOverlays(): re-merge every net that carries an overlay -- the knob
-- (RR.TrackExt.enabled) was moved. A net with none is left exactly as it is.
function TrackGraph.refreshOverlays()
    for _, d in pairs(TrackGraph.defs) do
        local any = false                      -- `next` does not exist in Kahlua
        for _ in pairs(d.overlays or {}) do any = true; break end
        if any then
            d.gen = (d.gen or 0) + 1
            merge(d)
        end
    end
end

function TrackGraph.overlay(netId, prefix)
    local d = TrackGraph.defs[netId]
    return d and d.overlays and d.overlays[prefix] or nil
end

function TrackGraph.overlayPrefixes(netId)
    local d, out = TrackGraph.defs[netId], {}
    for prefix in pairs((d and d.overlays) or {}) do out[#out + 1] = prefix end
    table.sort(out)
    return out
end

function TrackGraph.gen(netId)
    local d = TrackGraph.defs[netId]
    return d and d.gen or 0
end

function TrackGraph.has(netId)      return TrackGraph.defs[netId] ~= nil end
function TrackGraph.switches(netId) local d = TrackGraph.defs[netId]; return d and d.switches or {} end
function TrackGraph.states(netId)   local d = TrackGraph.defs[netId]; return d and d.states or {} end

function TrackGraph.getState(netId, switchId)
    local d = TrackGraph.defs[netId]
    return (d and d.states[switchId]) or "normal"
end

function TrackGraph.setState(netId, switchId, state)
    local d = TrackGraph.defs[netId]
    if not d then return false end
    d.states[switchId] = (state == "reverse") and "reverse" or "normal"
    d._sk = nil             -- stateKey's memo
    return true
end

function TrackGraph.toggleState(netId, switchId)
    local nxt = (TrackGraph.getState(netId, switchId) == "reverse") and "normal" or "reverse"
    TrackGraph.setState(netId, switchId, nxt)
    return nxt
end

-- A stable key for the current switch states (cache key + change detection). Once the graph
-- itself has changed (an overlay registered, replaced or withdrawn) its generation is part of the
-- key, so every route built on the old graph is rebuilt by the trigger that already watches this.
-- MEMOISED (2026-11-04, the per-frame toll): it was rebuilt -- every switch id sorted, ~60 strings joined
-- -- on every multiplayer snapshot (RR_MPClient.apply's re-anchor guard) and on every tick a train moves
-- (RR_TrainEntity's). The key changes only through this file: setState, and merge() (a registration, an
-- overlay set, cleared or refreshed -- every generation bump goes through it); both drop d._sk. Nothing
-- else writes d.states (TrackGraph.states() hands the table out and has no caller). Knob
-- TrackGraph.STATE_KEY_MEMO = false -> rebuilt on every call, as before.
TrackGraph.STATE_KEY_MEMO = true
function TrackGraph.stateKey(netId)
    local d = TrackGraph.defs[netId]
    if not d then return "" end
    if d._sk and TrackGraph.STATE_KEY_MEMO ~= false then return d._sk end
    local ids = {}
    for _, sw in ipairs(d.switches) do ids[#ids + 1] = sw.id end
    table.sort(ids)
    for k, id in ipairs(ids) do ids[k] = id .. "=" .. (d.states[id] or "normal") end
    local key = table.concat(ids, ",")
    if (d.gen or 0) > 0 then key = key .. "|g" .. d.gen end
    d._sk = key
    return key
end

--------------------------------------------------------------------------
-- edgeNodeMapFor: the net's edges, with its own id filled in from RR.Routes.
--------------------------------------------------------------------------
local function edgeNodeMapFor(netId, d)
    local map = {}
    for id, nodes in pairs(d.edges or {}) do map[id] = nodes end
    if not map[netId] then
        local Routes = RR and RR.Routes
        local base   = Routes and Routes.get(netId)
        if base then map[netId] = base.nodes end
    end
    return map
end

-- baseEdges(netId): OUR authored edge map only (its own id filled in) -- what a mod's switch legs
-- may name besides its own edges, and what its edges must not run along.
function TrackGraph.baseEdges(netId)
    local d = TrackGraph.defs[netId]
    if not d then return {} end
    return edgeNodeMapFor(netId, { edges = d.base.edges })
end

--------------------------------------------------------------------------
-- netEdges(netId): the net's edge map (its own id filled in from RR.Routes).
--------------------------------------------------------------------------
function TrackGraph.netEdges(netId)
    local d = TrackGraph.defs[netId]
    if not d then return {} end
    return edgeNodeMapFor(netId, d)
end

--------------------------------------------------------------------------
-- buildThrough(netId, here): the BUILT route (+ the loco's arc position on it) for
-- a loco AT `here = {edge, s, dir}`, materialized both ways under the current switch
-- states. This is the per-loco, position-anchored path (vs buildActive's fixed
-- depot-forward one). Returns (route, sHere) or (nil) if it can't be built.
--------------------------------------------------------------------------
function TrackGraph.buildThrough(netId, here)
    local d = TrackGraph.defs[netId]
    if not d then return nil end
    d._mb = d._mb or {}
    local nodes, sHere = TrackGraph.materializeThrough(TrackGraph.netEdges(netId), d.switches, d.states, here, d._mb)
    if #nodes < 2 then return nil end
    local route = TrackData.buildRoute(nodes, { looped = false })
    route.brakes = TrackGraph.brakesOf(route)
    return route, sHere
end

-- brakesOf(route) -> { { i, dir, mode }, ... } | nil: the trip stops on a built route (Task 3.E C2),
-- collected ONCE per build so a route with none -- every route of ours -- costs nothing per tick.
-- `dir` = +1 when the route runs the brake node's edge in that edge's own node order.
function TrackGraph.brakesOf(route)
    local out
    for i, n in ipairs((route and route.nodes) or {}) do
        local mode = n.tags and n.tags.brake
        if mode then
            out = out or {}
            out[#out + 1] = { i = i, dir = n.tagDir or 1, mode = mode }
        end
    end
    return out
end

--------------------------------------------------------------------------
-- anchorRoute(netId, wx, wy, fx, fy) -> route, sHere, stateKey     or nil
--
-- A route through a WORLD POINT, increasing the way (fx, fy) points: locate the point on the
-- net, pick the direction by the heading's sign along the rails there, build through it. The
-- POSITION is the authority and never a mileage -- one tile has two mileages depending on
-- which end a through-route was built from (defects (T) and (AB)), so a saved distance cannot
-- be carried onto a freshly built route.
--
-- ONE DEFINITION, TWO CALLERS (2026-09-18, Task 3.B-2 part 2 sub-step 3a): RR_TrainEntity's
-- reanchor, which had this inline since Task 3.A, and RR_Cuts, which rebuilds a standing cut's
-- route from its world anchor on every load. The server's reanchor (RR_ServerTrain, via
-- nearestRail) is a third copy of the same three steps and is NOT changed here -- the suite
-- counts graphLocate's call sites in that file, and the cut does not exist in multiplayer.
--------------------------------------------------------------------------
--
-- maxOff (Task 3.E, optional): refuse -- nil, "offgraph", d -- when the nearest rail is further
-- than this from the point. Without it the nearest rail ANYWHERE wins, which moves a train whose
-- own rails are gone (a track mod removed from the save) onto ours, however far away.
function TrackGraph.anchorRoute(netId, wx, wy, fx, fy, maxOff)
    if not (netId and TrackGraph.has(netId)) then return nil end
    local loc = TrackGraph.graphLocate(TrackGraph.netEdges(netId), wx, wy)
    if not loc then return nil end
    if maxOff and loc.d > maxOff then return nil, "offgraph", loc.d end
    local dir = (((fx or 1) * loc.tx + (fy or 0) * loc.ty) >= 0) and 1 or -1
    local route, sHere = TrackGraph.buildThrough(netId, { edge = loc.edge, s = loc.s, dir = dir })
    if not route then return nil end
    return route, sHere, TrackGraph.stateKey(netId)
end

-- railGap(netId, pts) -> the SMALLEST of the points' distances to their nearest registered rail
-- (Task 3.E §3.3). A train's two truck points (RR_TrackExt.trucks) are what is asked, and ONE on a
-- rail is enough: a locomotive at a buffer stop stands with her centre on the end node and her
-- front truck overhanging the rail's end by half her wheelbase, with nothing wrong at all.
function TrackGraph.railGap(netId, pts)
    if not (netId and TrackGraph.has(netId)) then return math.huge end
    local edges, best = TrackGraph.netEdges(netId), math.huge
    for _, p in ipairs(pts or {}) do
        local loc = TrackGraph.graphLocate(edges, p.x, p.y)
        if loc and loc.d < best then best = loc.d end
    end
    return best
end

--------------------------------------------------------------------------
-- buildActive(netId): the BUILT route a loco on this net follows under the current
-- switch states, cached per stateKey. Needs RR.Routes for the net's own edge.
-- (Fixed depot-forward path -- kept for forkDist / debug spawn placement.)
--------------------------------------------------------------------------
function TrackGraph.buildActive(netId)
    local d = TrackGraph.defs[netId]
    if not d then
        local Routes = RR and RR.Routes
        return Routes and Routes.get(netId) or nil
    end
    local key = TrackGraph.stateKey(netId)
    if d._built[key] then return d._built[key] end

    d._mb = d._mb or {}
    local nodes = TrackGraph.materialize(edgeNodeMapFor(netId, d), d.switches, d.states, d.origin, d._mb)
    if #nodes < 2 then
        local Routes = RR and RR.Routes
        return Routes and Routes.get(netId) or nil
    end
    local built = TrackData.buildRoute(nodes, { looped = false })
    built.brakes = TrackGraph.brakesOf(built)
    d._built[key] = built
    return built
end

--------------------------------------------------------------------------
-- forkDist(netId, switchId): distance along the CURRENT active path to a switch's
-- point, or nil. Used to place/spawn a loco just before a given switch.
--------------------------------------------------------------------------
function TrackGraph.forkDist(netId, switchId)
    local d = TrackGraph.defs[netId]
    if not d then return nil end
    local route = TrackGraph.buildActive(netId)
    if not route then return nil end
    for _, sw in ipairs(d.switches) do
        if sw.id == switchId then return posOn(route, sw.at) end
    end
    return nil
end

--------------------------------------------------------------------------
-- THE WHEELS SET THE POINTS (owner, 2026-10-12, after a reload: *"the locomotive and a car
-- stood across a switch; after loading, the car had moved to the other leg"*).
--
-- A TRAILING move ignores the lever (materialize: "the state is irrelevant to our path"), so a
-- train can run onto a switch from a leg the lever is NOT set for and stand across it. Her
-- route says leg A, the lever says leg B. Nothing notices until the route is REBUILT from her
-- position -- a reload, or a reversal while she stands there -- and a rebuild follows the lever,
-- so every unit past the points was re-seated on leg B in one tick. The owner's rule: as on a
-- spring/trailable switch, the wheels push the points over to the leg they are on. Then the
-- lever and the route agree, and any rebuild reproduces where she stands.
--
-- routeLeg(netId, route, sw, sAt) -> "through" | "diverge" | nil: which of the two non-throat
-- legs `route` runs along at switch `sw`, whose point lies at mileage `sAt` on it. Measured, not
-- derived from how the route was built (one route may come from a reload, a cut's anchor, a
-- server rebuild): a point WHEEL_PROBE tiles along the route either side of the switch is
-- compared with a point the same distance down each leg. nil when it cannot tell (the route
-- ends at the points, a leg is shorter than the probe, or the two legs have not yet parted)
-- -- an unknown answer changes nothing.
--------------------------------------------------------------------------
TrackGraph.WHEEL_PROBE = 2.0      -- tiles along the route / a leg from the switch point
TrackGraph.ON_ROUTE    = 0.5      -- a switch point this close to the route is ON it

local function builtEdgeOf(netId, edgeId)
    local d = TrackGraph.defs[netId]
    if not d then return nil end
    d._edgeB = d._edgeB or {}
    local b = d._edgeB[edgeId]
    if b == nil then
        local nodes = TrackGraph.netEdges(netId)[edgeId]
        b = (type(nodes) == "table" and #nodes >= 2) and TrackData.buildRoute(nodes, { looped = false }) or false
        d._edgeB[edgeId] = b
    end
    return b or nil
end

local function legTip(netId, sw, leg, k)
    if not leg then return nil end
    local e = builtEdgeOf(netId, leg.edge)
    if not e then return nil end
    local s = posOn(e, sw.at) + ((leg.toward == "end") and k or -k)
    if s < 0 or s > e.length then return nil end           -- the leg is shorter than the probe
    return Spline.sample(e, s)
end

function TrackGraph.routeLeg(netId, route, sw, sAt)
    if not (route and sw and sw.at and sAt) then return nil end
    local k = TrackGraph.WHEEL_PROBE
    if sAt - k < 0 or sAt + k > (route.length or 0) then return nil end
    local p0, p1 = Spline.sample(route, sAt - k), Spline.sample(route, sAt + k)
    local tThroat  = legTip(netId, sw, sw.throat, k)
    local tThrough = legTip(netId, sw, sw.through, k)
    local tDiverge = legTip(netId, sw, sw.diverge, k)
    if not (tThroat and tThrough and tDiverge) then return nil end
    if Geom.dist2d(tThrough.x, tThrough.y, tDiverge.x, tDiverge.y) < 0.5 then return nil end
    -- the throat side is the route's sample nearer the throat tip; the other one is the leg
    local d0 = Geom.dist2d(p0.x, p0.y, tThroat.x, tThroat.y)
    local d1 = Geom.dist2d(p1.x, p1.y, tThroat.x, tThroat.y)
    local other = (d0 <= d1) and p1 or p0
    if math.min(d0, d1) > 0.5 then return nil end           -- the route is not on the throat
    local dThr = Geom.dist2d(other.x, other.y, tThrough.x, tThrough.y)
    local dDiv = Geom.dist2d(other.x, other.y, tDiverge.x, tDiverge.y)
    if math.min(dThr, dDiv) > 0.5 then return nil end       -- nor on either leg
    return (dThr < dDiv) and "through" or "diverge"
end

-- trailedAgainst(netId, route, dLo, dHi) -> { { sw = <switch>, state = "normal"|"reverse" }, ... }:
-- every switch whose point lies on `route` within [dLo, dHi] (a train's span, coupler to coupler)
-- and whose lever is set for the leg the route does NOT take; `state` is the lever position that
-- matches the route. Only the window's segments are scanned. PURE (over the registry).
function TrackGraph.trailedAgainst(netId, route, dLo, dHi)
    local out = {}
    local d = TrackGraph.defs[netId]
    if not (d and route and route.nodes and route.cum and route.segLen) then return out end
    local lo, hi = math.min(dLo, dHi), math.max(dLo, dHi)
    local tol, seen = TrackGraph.ON_ROUTE, {}
    for i = 1, (route.count or #route.nodes) - 1 do
        local c0, L = route.cum[i] or 0, route.segLen[i] or 0
        if c0 <= hi + EPS and c0 + L >= lo - EPS then
            local p, q = route.nodes[i], route.nodes[i + 1]
            for _, sw in ipairs(d.switches) do
                if sw.at and not seen[sw.id] then
                    local t, dist = projectOnSeg(p.x, p.y, q.x, q.y, sw.at.x, sw.at.y)
                    local s = c0 + t * L
                    if dist <= tol and s >= lo - EPS and s <= hi + EPS then
                        seen[sw.id] = true
                        local leg = TrackGraph.routeLeg(netId, route, sw, s)
                        if leg then
                            local want = (leg == "diverge") and "reverse" or "normal"
                            if (d.states[sw.id] or "normal") ~= want then
                                out[#out + 1] = { sw = sw, state = want }
                            end
                        end
                    end
                end
            end
        end
    end
    return out
end

RR = RR or {}
RR.TrackGraph = TrackGraph
print("[Railroader] RR_TrackGraph.lua: loaded OK")
return TrackGraph
