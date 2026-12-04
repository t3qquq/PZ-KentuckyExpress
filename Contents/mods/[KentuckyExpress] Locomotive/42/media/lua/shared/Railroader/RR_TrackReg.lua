--***********************************************************************
-- Railroader / RR_TrackReg  (Task 3.E package B: who may register track, and what follows)
--
-- The bookkeeping half of a mod's own track, in shared/ so singleplayer, a dedicated server and a
-- connected client run ONE definition (docs/TRACK_EXTENSION_DESIGN.md). RR_TrackExt validates,
-- RR_TrackGraph merges; this file decides WHO may register, keeps a copy of what was registered
-- (the server broadcasts it), cuts it into wire chunks and puts them back together, fires the
-- load-order hook, and tells the adapters the graph changed.
--
--   register(prefix, def, opts)  -> true | nil, reason, detail
--   unregister(prefix, opts)     -> true | nil, reason
--   setEnabled(on)               -- the knob (RR.TrackExt.enabled), live
--   onChange(fn)                 -- fn(prefix, kind)  kind = "set" | "clear" | "knob"
--
-- A CONNECTED CLIENT NEVER REGISTERS (B3, owner 2026-09-19): the server owns the graph, keeps it,
-- and broadcasts it; a client merges what it is SENT (opts.fromWire) and nothing else.
-- Refusals: client · disabled (never -- a registration while the knob is off is KEPT and merged
-- when it comes back on, as a mod's own track would be) · and RR_TrackExt.validate's names.
--***********************************************************************

print("[Railroader] RR_TrackReg.lua: loading...")
local TG = RR and RR.TrackGraph or require("Railroader/RR_TrackGraph")
local TE = RR and RR.TrackExt   or require("Railroader/RR_TrackExt")

local TR = {}
TR.NET = "main"          -- every mod's track is an overlay on OUR net (§3.1)
TR.src = {}              -- prefix -> the registered def as given (a deep copy), for the wire
TR.ver = {}              -- prefix -> how many times it was registered this session
TR.listeners = {}
TR.counts = { registered = 0, refused = 0, cleared = 0, fromWire = 0, chunksIn = 0 }
TR.last = nil            -- { prefix, ok, reason, detail } -- report()
TR.fired = false

local function deepCopy(v, depth)
    if type(v) ~= "table" then return v end
    depth = (depth or 0) + 1
    if depth > 8 then return nil end
    local out = {}
    for k, x in pairs(v) do out[k] = deepCopy(x, depth) end
    return out
end
TR.deepCopy = deepCopy

-- isConnectedClient(): a client of a server (the co-op host's GAME process included: its server
-- is another process, where the mod's own registration runs).
function TR.isConnectedClient()
    return (isClient and isClient()) and true or false
end

function TR.onChange(fn)
    if type(fn) == "function" then TR.listeners[#TR.listeners + 1] = fn end
end

local function changed(prefix, kind)
    local Ob = RR and RR.Obstacle
    if Ob and Ob.forgetOpenEnds then pcall(Ob.forgetOpenEnds) end
    for _, fn in ipairs(TR.listeners) do
        local okL, err = pcall(fn, prefix, kind)
        if not okL then print("[Railroader] track registry: a listener failed -- " .. tostring(err)) end
    end
end

function TR.register(prefix, def, opts)
    opts = opts or {}
    if not opts.fromWire and TR.isConnectedClient() then
        TR.counts.refused = TR.counts.refused + 1
        TR.last = { prefix = prefix, ok = false, reason = "client" }
        return nil, "client"
    end
    local d = TG.defs[TR.NET]
    if not d then return nil, "nonet" end
    local nd, why, det = TE.validate(prefix, def, { edges = TG.baseEdges(TR.NET), switches = d.base.switches })
    if not nd then
        TR.counts.refused = TR.counts.refused + 1
        TR.last = { prefix = prefix, ok = false, reason = why, detail = det }
        print(string.format("[Railroader] track registry: '%s' REFUSED -- %s (%s)", tostring(prefix),
              tostring(why), tostring(det)))
        return nil, why, det
    end
    TR.src[prefix] = opts.src or deepCopy(def)
    TR.ver[prefix] = (TR.ver[prefix] or 0) + 1
    TG.setOverlay(TR.NET, prefix, nd)
    TR.counts.registered = TR.counts.registered + 1
    if opts.fromWire then TR.counts.fromWire = TR.counts.fromWire + 1 end
    TR.last = { prefix = prefix, ok = true }
    print(string.format("[Railroader] track registry: '%s' registered%s -- %d edge(s), %d node(s), %d switch(es)%s; graph gen %d",
          prefix, opts.fromWire and " (from the server)" or "", nd.count.edges, nd.count.nodes, nd.count.switches,
          (nd.count.closed > 0) and (", " .. nd.count.closed .. " closed edge(s) split") or "",
          TG.gen(TR.NET)))
    changed(prefix, "set")
    return true
end

function TR.unregister(prefix, opts)
    opts = opts or {}
    if not opts.fromWire and TR.isConnectedClient() then return nil, "client" end
    TR.src[prefix] = nil
    if not TG.clearOverlay(TR.NET, prefix) then return nil, "unknown" end
    TR.counts.cleared = TR.counts.cleared + 1
    print("[Railroader] track registry: '" .. tostring(prefix) .. "' withdrawn; graph gen " .. TG.gen(TR.NET))
    changed(prefix, "clear")
    return true
end

function TR.prefixes() return TG.overlayPrefixes(TR.NET) end

-- the knob: off withdraws every overlay (a train standing on one is stranded, §3.3), on merges them
function TR.setEnabled(on)
    on = on and true or false
    if TE.enabled == on then return end
    TE.enabled = on
    TG.refreshOverlays()
    print("[Railroader] track registry: third-party track " .. (on and "ENABLED" or "DISABLED"))
    changed(nil, "knob")
end

--------------------------------------------------------------------------
-- THE WIRE (owner, 2026-10-19: the whole graph per prefix, every registration, and every prefix in
-- a joining client's welcome). One packet is a 1 000 000-byte buffer (UdpConnection.bb) and
-- TableNetworkUtils spends ~50 bytes a node, so a graph near the 20 000-node cap would not fit:
-- it goes in chunks of whole edges, CHUNK_NODES nodes at most, all of one `v`. A client merges
-- only when every part of the newest `v` has arrived; a part of an older `v` is dropped.
--------------------------------------------------------------------------
TR.CHUNK_NODES = 3000

function TR.chunks(prefix)
    local def = TR.src[prefix]
    if not def then return {} end
    local ids = {}
    for id in pairs(def.edges or {}) do ids[#ids + 1] = id end
    table.sort(ids, function(a, b) return tostring(a) < tostring(b) end)
    local parts, cur, n = {}, {}, 0
    for _, id in ipairs(ids) do
        local nodes = def.edges[id]
        local k = (type(nodes) == "table") and #nodes or 0
        if n > 0 and n + k > TR.CHUNK_NODES then
            parts[#parts + 1] = cur; cur, n = {}, 0
        end
        cur[id] = nodes
        n = n + k
    end
    parts[#parts + 1] = cur
    local out = {}
    for i, edges in ipairs(parts) do
        out[i] = { prefix = prefix, v = TR.ver[prefix] or 1, i = i, n = #parts, edges = edges,
                   switches = (i == 1) and def.switches or nil }
    end
    return out
end

-- held() -> { [prefix] = v }: the registration of each prefix this CLIENT holds, as the server
-- numbered it. Sent with every `ready` (the join AND the ~5 s heartbeat), so the server sends a
-- graph only to a client that lacks that version -- found on the testbed 2026-10-19: the graph went
-- out again with every heartbeat ("from the server 1 (6 chunks)"), harmless to the logic and up to
-- a megabyte per client every five seconds for a graph near the node cap.
function TR.held()
    local out = {}
    for _, p in ipairs(TR.prefixes()) do
        local a = TR._asm[p]
        if a and a.v then out[p] = a.v end
    end
    return out
end

TR._asm = {}   -- prefix -> { v, n, got, edges, switches }
function TR.applyChunk(args)
    if type(args) ~= "table" or type(args.prefix) ~= "string" then return false end
    local v, i, n = tonumber(args.v) or 0, tonumber(args.i) or 0, tonumber(args.n) or 0
    if i < 1 or n < 1 or i > n then return false end
    TR.counts.chunksIn = TR.counts.chunksIn + 1
    local a = TR._asm[args.prefix]
    if a and v < a.v then return false end                    -- an older registration: dropped
    if not a or v > a.v then
        a = { v = v, n = n, got = {}, count = 0, edges = {}, switches = nil }
        TR._asm[args.prefix] = a
    end
    if a.got[i] then return false end
    a.got[i] = true
    a.count = a.count + 1
    for id, nodes in pairs(args.edges or {}) do a.edges[id] = nodes end
    if args.switches then a.switches = args.switches end
    if a.count < a.n then return false end
    TR._asm[args.prefix] = { v = a.v, n = a.n, got = a.got, count = a.count, edges = {} }  -- done: keep v
    local okR = TR.register(args.prefix, { edges = a.edges, switches = a.switches or {} }, { fromWire = true })
    return okR and true or false
end

--------------------------------------------------------------------------
-- THE LOAD-ORDER HOOK (B4): Events.OnRailroaderRegisterTrack fires ONCE per process, before any
-- locomotive or cut is adopted -- in singleplayer from OnGameStart, on a server from
-- OnServerStarted; both handlers are registered here, in shared/, which loads before the client
-- and server files whose own handlers adopt. A registration made later still works: every train
-- and cut re-anchors from where it stands. Never on a connected client (it is told the graph).
--------------------------------------------------------------------------
TR.EVENT = "OnRailroaderRegisterTrack"
pcall(function() if LuaEventManager and LuaEventManager.AddEvent then LuaEventManager.AddEvent(TR.EVENT) end end)

function TR.fire(why)
    if TR.fired or TR.isConnectedClient() then return false end
    TR.fired = true
    local ev = Events and Events[TR.EVENT]
    if ev and triggerEvent then
        local okF, err = pcall(triggerEvent, TR.EVENT)
        if not okF then print("[Railroader] track registry: " .. TR.EVENT .. " handler failed -- " .. tostring(err)) end
    end
    print("[Railroader] track registry: " .. TR.EVENT .. " fired (" .. tostring(why) .. "); "
          .. #TR.prefixes() .. " prefix(es) registered")
    return true
end

if Events then
    if Events.OnGameStart then
        Events.OnGameStart.Add(function()
            if not (isServer and isServer()) then TR.fire("OnGameStart") end
        end)
    end
    if Events.OnServerStarted then
        Events.OnServerStarted.Add(function() TR.fire("OnServerStarted") end)
    end
end

function TR.report()
    local lines = {}
    lines[#lines + 1] = string.format("third-party track: %s; net '%s' gen %d; hook %s",
        TE.enabled and "ENABLED" or "DISABLED", TR.NET, TG.gen(TR.NET), TR.fired and "fired" or "not fired")
    for _, p in ipairs(TR.prefixes()) do
        local ov = TG.overlay(TR.NET, p)
        local c = ov and ov.count or {}
        lines[#lines + 1] = string.format("  %s: %d edge(s), %d node(s), %d switch(es), registered %d time(s)",
            p, c.edges or 0, c.nodes or 0, c.switches or 0, TR.ver[p] or 0)
    end
    lines[#lines + 1] = string.format("  registered %d, refused %d, withdrawn %d, from the server %d (%d chunks)",
        TR.counts.registered, TR.counts.refused, TR.counts.cleared, TR.counts.fromWire, TR.counts.chunksIn)
    if TR.last then
        lines[#lines + 1] = string.format("  last: '%s' %s%s", tostring(TR.last.prefix), TR.last.ok and "ok" or "REFUSED ",
            TR.last.ok and "" or (tostring(TR.last.reason) .. " " .. tostring(TR.last.detail or "")))
    end
    for _, l in ipairs(lines) do print(l) end
    return lines
end

RR = RR or {}
RR.TrackReg = TR
print("[Railroader] RR_TrackReg.lua: loaded OK")
return TR
