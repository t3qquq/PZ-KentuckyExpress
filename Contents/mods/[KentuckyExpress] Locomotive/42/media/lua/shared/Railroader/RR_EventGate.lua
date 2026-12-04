-- RR_EventGate.lua -- our per-zombie and per-square handlers, paid for only when they have work
-- (player report, 2026-10-27: "10fps ... even when nowhere near a train or railway it halves my fps").
--
-- THE ENGINE CHARGES PER HANDLER PER CALL, BEFORE THE HANDLER RUNS. Event.trigger (Event.java:52-63)
-- wraps every Lua callback of an event in GameProfiler.profile("Lua - " + name) -- a new String --
-- then caller.protectedCallVoid, then callbacks.contains(closure) over the whole callback list,
-- whether the handler returns on its first line or not. OnZombieUpdate fires once per zombie per
-- update (IsoZombie.java:3287) and LoadGridsquare once per square streamed in (IsoChunk.java:3804):
-- two handlers on the first and ten on the second were a toll paid everywhere on the map for work
-- that only exists beside a train.
--
--   G.sync(name, evName, fn, want)  fn is subscribed to Events[evName] while `want`, removed otherwise.
--                                   Call it from OnTick, AFTER the tick that decides `want`: a handler
--                                   added there is in place for the next frame's updates, which is when
--                                   the old always-on handler would first have had anything to do.
--   G.onSquare(name, fn)            fn is called from ONE LoadGridsquare handler, in registration order
--                                   (= file load order, as before), each inside its own pcall.
--   G.report()                      what is subscribed, how often it flipped, squares dispatched, errors
--
-- Knobs (live): G.GATE = false -> every gated handler stays subscribed (the old cost, for an A/B).
-- G.ONE_SQUARE = false -> square handlers registered AFTER it is set go to the engine one by one.
-- A file that loads without this module (a test harness) registers itself the old way.
RR = RR or {}
local G = RR.EventGate or {}
RR.EventGate = G

G.GATE = (G.GATE ~= false)
G.ONE_SQUARE = (G.ONE_SQUARE ~= false)
G.gated = G.gated or {}          -- name -> { ev, on, adds, removes }
G.squares = G.squares or {}      -- { name, fn, errors }
G.squareCalls = G.squareCalls or 0

function G.sync(name, evName, fn, want)
    local s = G.gated[name]
    if not s then s = { ev = evName, on = false, adds = 0, removes = 0 }; G.gated[name] = s end
    if G.GATE == false then want = true end
    want = want and true or false
    if want == s.on then return end
    local ev = Events and Events[evName]
    if not ev then return end
    if want then
        ev.Add(fn); s.on = true; s.adds = s.adds + 1
    elseif ev.Remove then
        ev.Remove(fn); s.on = false; s.removes = s.removes + 1
    end
end

--------------------------------------------------------------------------
-- THE RAILWAY CORRIDOR (2026-11-04, players' reports: "it passively causes lag even when I'm not near the
-- railroader"). Every square the engine streams in came through the dispatcher below and through all ten
-- of our handlers, each in its own pcall, most of them asking the square for its objects -- some forty
-- Java calls and pcalls a square. Driving a car streams ~4000 squares a second, so that was a tenth to a
-- fifth of the main thread spent anywhere on the map. And EVERYTHING those handlers look for stands by
-- the rails: a switch tile, a vanilla boxcar of the census, a unit's parked wall, sight walls and roof,
-- floor markers, hold sections, the cab locker, a caboose's anchor and pieces -- the furthest of them a
-- follower in edge mode, at most CAR_R + EDGE_GAIN (48) tiles from its car (RR_Hold.followTile).
--
-- So the dispatcher asks ONE question first: is this square within CORRIDOR_R of any rail we know (every
-- net's edges, our authored base and every registered overlay, and every route of RR_Routes) or of any
-- record standing anywhere (a train stranded off unregistered rails keeps her squares)? The rails are
-- rasterised once into CORRIDOR_CELL-tile cells -- 52 000 tiles of track make ~8000 cells, ~3 % of the
-- map -- and a square outside them costs two coordinate reads and a table lookup.
--   G.CORRIDOR = false        -> every square to every handler (the old cost, for an A/B)
--   G.CORRIDOR_R / _CELL      -> tiles; the corridor is rebuilt when either changes, or the track does
-- FAIL OPEN: no track known yet (a harness, the first squares of a load before the net exists) -> no
-- filtering at all. And NOT BEFORE THE GAME HAS STARTED: the squares of the initial load stream in before
-- OnGameStart, which is when a mod registers its own track (RR_TrackReg) -- so until OnGameStart (a
-- dedicated server: OnServerStarted) every square passes, exactly as before; G.armed says which.
--
-- AND INSIDE THE CORRIDOR, ONE WALK (the same pass): a handler registered with { modOnly = true } looks
-- only at the square's objects that carry modData (RR_WorldObj.modObjects), so the dispatcher walks them
-- once and skips those handlers when there are none -- which is every square but a handful.
--------------------------------------------------------------------------
G.CORRIDOR = (G.CORRIDOR ~= false)
G.CORRIDOR_R = G.CORRIDOR_R or 64
G.CORRIDOR_CELL = G.CORRIDOR_CELL or 32
G.MOD_ONLY = (G.MOD_ONLY ~= false)
G.REC_EVERY = G.REC_EVERY or 2000          -- squares between refreshes of the records' cells (and >= 1 s)
G.corridor = G.corridor or { cells = nil, recCells = {}, n = 0, recN = 0, key = nil, built = 0,
                             tiles = 0, skipped = 0, passed = 0, modSkips = 0, recAt = -1, recSq = 0 }
local KEYSPAN = 65536

local function cellKey(cx, cy) return cx * KEYSPAN + cy end
G.armed = G.armed or false
if Events then
    if Events.OnGameStart then Events.OnGameStart.Add(function() G.armed = true; G.corridor.key = nil end) end
    if Events.OnServerStarted then Events.OnServerStarted.Add(function() G.armed = true; G.corridor.key = nil end) end
end

-- markAround(cells, x, y, rc, cs): every cell within rc cells of the point
local function markAround(cells, x, y, rc, cs)
    local cx, cy = math.floor(x / cs), math.floor(y / cs)
    local n = 0
    for dx = -rc, rc do
        for dy = -rc, rc do
            local k = cellKey(cx + dx, cy + dy)
            if not cells[k] then cells[k] = true; n = n + 1 end
        end
    end
    return n
end

-- the polylines we know: { {x=,y=}, ... } lists
local function eachPolyline(fn)
    local TG = RR and RR.TrackGraph
    if TG and TG.defs and TG.netEdges then
        for netId in pairs(TG.defs) do
            local ok, em = pcall(TG.netEdges, netId)
            if ok and type(em) == "table" then
                for _, nodes in pairs(em) do if type(nodes) == "table" then fn(nodes) end end
            end
        end
    end
    local Routes = RR and RR.Routes
    if Routes and Routes.ids and Routes.get then
        local ok, ids = pcall(Routes.ids)
        if ok and type(ids) == "table" then
            for _, id in ipairs(ids) do
                local okR, r = pcall(Routes.get, id)
                if okR and type(r) == "table" and type(r.nodes) == "table" then fn(r.nodes) end
            end
        end
    end
end

-- the version of the track we rasterised: nets, their overlay generations, routes, and the two knobs
local function trackKey()
    local parts = {}
    local TG = RR and RR.TrackGraph
    if TG and TG.defs then
        local names = {}
        for netId in pairs(TG.defs) do names[#names + 1] = netId end
        table.sort(names)
        for _, netId in ipairs(names) do
            local d = TG.defs[netId]
            parts[#parts + 1] = netId .. ":" .. tostring(d and d.gen or 0)
        end
    end
    local Routes = RR and RR.Routes
    if Routes and Routes.ids then
        local ok, ids = pcall(Routes.ids)
        if ok and type(ids) == "table" then parts[#parts + 1] = "r" .. tostring(#ids) end
    end
    parts[#parts + 1] = tostring(G.CORRIDOR_R) .. "/" .. tostring(G.CORRIDOR_CELL)
    return table.concat(parts, "|")
end

function G.buildCorridor()
    local c = G.corridor
    local cs = math.max(4, tonumber(G.CORRIDOR_CELL) or 32)
    local rc = math.ceil((tonumber(G.CORRIDOR_R) or 64) / cs)
    local cells, n, tiles = {}, 0, 0
    local step = cs * 0.5
    eachPolyline(function(nodes)
        for i = 1, #nodes do
            local a = nodes[i]
            local ax, ay = a and (a.x or a[1]), a and (a.y or a[2])
            if type(ax) == "number" and type(ay) == "number" then
                n = n + markAround(cells, ax, ay, rc, cs)
                local b = nodes[i + 1]
                local bx, by = b and (b.x or b[1]), b and (b.y or b[2])
                if type(bx) == "number" and type(by) == "number" then
                    local L = math.sqrt((bx - ax) ^ 2 + (by - ay) ^ 2)
                    tiles = tiles + L
                    local k = math.floor(L / step)
                    for s = 1, k do
                        local t = s / (k + 1)
                        n = n + markAround(cells, ax + (bx - ax) * t, ay + (by - ay) * t, rc, cs)
                    end
                end
            end
        end
    end)
    c.key = trackKey()
    c.built = c.built + 1
    c.tiles = tiles
    if n == 0 then c.cells, c.n = nil, 0 return 0 end      -- no track known: fail open
    c.cells, c.n, c.cs, c.rc = cells, n, cs, rc
    return n
end

-- invalidate(): the track changed (RR_TrackReg's onChange); the next square rebuilds
function G.invalidateCorridor() G.corridor.key = nil end

-- the records' own cells: any record, anywhere, keeps the ground round it (a stranded train, a wreck)
local recList = {}
local function refreshRecCells()
    local c = G.corridor
    local cells = c.recCells
    for k in pairs(cells) do cells[k] = nil end
    c.recN = 0
    local B = RR and RR.Body
    if not (B and B.records and c.cs) then return end
    B.records(recList)
    local cs = c.cs
    for _, rec in ipairs(recList) do
        local p = rec.lastPose or rec.renderPose or rec.pose
        if not p and B.trainPose then
            local ok, q = pcall(B.trainPose, rec, nil)
            if ok then p = q end
        end
        if p and type(p.x) == "number" and type(p.y) == "number" then
            local reach = 12
            for _, u in ipairs(rec.units or {}) do
                local o = math.abs(tonumber(u.offset) or 0) + 12
                if o > reach then reach = o end
            end
            local rc = math.ceil((reach + (tonumber(G.CORRIDOR_R) or 64)) / cs)
            c.recN = c.recN + markAround(cells, p.x, p.y, rc, cs)
        end
    end
end

local function xyOf(sq) return sq:getX(), sq:getY() end

-- inCorridor(sq) -> true when the square may hold something of ours (true = unknown: fail open)
-- The track's version and the records' cells are looked at every 256 squares, and acted on at most once
-- a second -- never per square: a clock read per square would cost as much as the test itself.
function G.inCorridor(sq)
    if G.CORRIDOR == false or not G.armed then return true end
    local c = G.corridor
    c.recSq = c.recSq + 1
    if c.key == nil or c.recSq >= 256 then
        c.recSq = 0
        local now = (getTimestampMs and getTimestampMs()) or 0
        if c.key == nil or c.recAt < 0 or now - c.recAt >= 1000 then
            c.recAt = now
            if not G._trHooked and RR and RR.TrackReg and RR.TrackReg.onChange then
                G._trHooked = true
                pcall(RR.TrackReg.onChange, function() G.invalidateCorridor() end)
            end
            if c.key == nil or c.key ~= trackKey() then G.buildCorridor() end
            refreshRecCells()
        end
    end
    local cells = c.cells
    if not cells then return true end
    local ok, x, y = pcall(xyOf, sq)
    if not (ok and type(x) == "number" and type(y) == "number") then return true end
    local cs = c.cs
    local k = cellKey(math.floor(x / cs), math.floor(y / cs))
    return cells[k] == true or c.recCells[k] == true
end

local function dispatch(sq)
    G.squareCalls = G.squareCalls + 1
    local c = G.corridor
    if not G.inCorridor(sq) then
        c.skipped = c.skipped + 1
        return
    end
    c.passed = c.passed + 1
    local list = G.squares
    local W = (G.MOD_ONLY and RR) and RR.WorldObj or nil
    local mo = nil                     -- the square's modData objects, walked once (modOnly handlers)
    for i = 1, #list do
        local h = list[i]
        local run = true
        if h.modOnly and W and W.modObjects then
            if mo == nil then
                local okM, l = pcall(W.modObjects, sq)
                mo = (okM and type(l) == "table") and #l or 1    -- unknown: run them (fail open)
            end
            if mo == 0 then run = false; c.modSkips = c.modSkips + 1 end
        end
        if run then
            local ok, err = pcall(h.fn, sq)
            if not ok then
                h.errors = h.errors + 1
                if h.errors <= 3 then
                    print("[Railroader] EventGate: " .. h.name .. " threw on LoadGridsquare: " .. tostring(err))
                end
            end
        end
    end
end
G._dispatch = dispatch

-- onSquare(name, fn [, opts]): opts.modOnly = true -> fn only sees squares with an object carrying
-- modData (it looks for nothing else). Every handler only sees squares in the railway corridor.
function G.onSquare(name, fn, opts)
    if G.ONE_SQUARE == false then
        if Events and Events.LoadGridsquare then Events.LoadGridsquare.Add(fn) end
        return
    end
    local modOnly = (type(opts) == "table" and opts.modOnly == true) or false
    for _, h in ipairs(G.squares) do
        if h.name == name then h.fn = fn; h.modOnly = modOnly; return end   -- a file loaded twice replaces its entry
    end
    G.squares[#G.squares + 1] = { name = name, fn = fn, errors = 0, modOnly = modOnly }
    if not G._squareAdded and Events and Events.LoadGridsquare then
        G._squareAdded = true
        Events.LoadGridsquare.Add(function(sq) G._dispatch(sq) end)
    end
end

function G.report()
    print(string.format("[Railroader] event gate: GATE=%s ONE_SQUARE=%s", tostring(G.GATE), tostring(G.ONE_SQUARE)))
    local names = {}
    for k in pairs(G.gated) do names[#names + 1] = k end
    table.sort(names)
    for _, k in ipairs(names) do
        local s = G.gated[k]
        print(string.format("  %-22s %-16s %s  (subscribed %d, unsubscribed %d)", k, s.ev,
            s.on and "SUBSCRIBED" or "off", s.adds, s.removes))
    end
    print(string.format("  LoadGridsquare: %d handler(s) behind one engine callback, %d square(s) dispatched",
        #G.squares, G.squareCalls))
    local c = G.corridor
    print(string.format("  railway corridor: %s, R=%d tiles in %d-tile cells -- %s; record cells %d; squares %d outside"
        .. " (no handler asked), %d inside; modData-only handlers skipped %d time(s) on a square with nothing of ours",
        (not G.CORRIDOR) and "OFF (every square to every handler)" or (G.armed and "ON" or "not armed yet (the game has not started)"),
        G.CORRIDOR_R or 0, G.CORRIDOR_CELL or 0,
        c.cells and string.format("%d cells over %.0f tiles of track (built %d time(s))", c.n, c.tiles or 0, c.built)
            or "no track known yet (every square passes)",
        c.recN or 0, c.skipped or 0, c.passed or 0, c.modSkips or 0))
    for _, h in ipairs(G.squares) do
        print(string.format("    %-22s %s errors %d", h.name, h.modOnly and "(modData only)" or "              ", h.errors))
    end
end

print("[Railroader] RR_EventGate.lua: loaded OK (per-zombie / per-square handlers only while they have work)")
return G
