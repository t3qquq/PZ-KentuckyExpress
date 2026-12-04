-- RR_Prof.lua -- how much of a server frame is OURS (2026-09-28, the slow-server chase).
--
-- The owner's MP run: the dedicated server fell from 10 frames/s to ~1 while she was driven,
-- and the sim clock gave up 127 s of 258. The sim-clock line says THAT a frame was long; it
-- cannot say WHOSE time it was -- our Lua, vanilla Lua, or the engine loading and saving the
-- map. This module answers that and nothing else: named sections accumulate wall milliseconds,
-- and report() prints each one against the real time that passed, beside the frames that
-- passed. Whatever the frame took that no section claims is the engine (and other Lua).
--
-- Resolution is getTimestampMs(), i.e. 1 ms. A section shorter than that is still measured
-- fairly on AVERAGE (a call straddles a millisecond tick in proportion to its length), which
-- is all a total over twenty seconds needs; the per-call worst is the coarse number.
--
--   RR.Prof.wrap(name, fn)   -> fn, timed under `name` (an event handler)
--   RR.Prof.t0() / .add(name, t0)  -> time a stretch of code inline
--   RR.Prof.frame()          -> call once per server frame (counts frames, measures the gap)
--   RR.Prof.report()         -> print and zero (also printed beside every sim-clock line)
--   RR.Prof.enabled = false  -> every call costs one table read
RR = RR or {}
local Prof = RR.Prof or {}
RR.Prof = Prof

Prof.enabled = (Prof.enabled ~= false)
Prof.sec = Prof.sec or {}          -- name -> { ms, n, worst }
Prof.frames = Prof.frames or 0
Prof.worstFrame = Prof.worstFrame or 0
Prof.since = Prof.since or 0
Prof.lastFrame = Prof.lastFrame or 0

function Prof.now()
    if getTimestampMs then return getTimestampMs() end
    return 0
end

function Prof.t0()
    if not Prof.enabled then return nil end
    return Prof.now()
end

function Prof.add(name, t0, mult)
    if not t0 then return end
    local raw = Prof.now() - t0
    mult = mult or 1
    local s = Prof.sec[name]
    if not s then s = { ms = 0, n = 0, worst = 0 }; Prof.sec[name] = s end
    s.ms, s.n = s.ms + raw * mult, s.n + mult          -- a sampled call stands for `mult` of them
    if raw > s.worst then s.worst = raw end
end

function Prof.wrap(name, fn)
    return function(...)
        if not Prof.enabled then return fn(...) end
        local t0 = Prof.now()
        fn(...)
        Prof.add(name, t0)
    end
end

-- frame(): once per server frame, first thing. The gap since the last call is the frame.
function Prof.frame()
    if not Prof.enabled then return end
    local t = Prof.now()
    if Prof.since == 0 then Prof.since = t end
    if Prof.lastFrame > 0 then
        local gap = t - Prof.lastFrame
        if gap > Prof.worstFrame then Prof.worstFrame = gap end
    end
    Prof.lastFrame = t
    Prof.frames = Prof.frames + 1
end

-- lines(): the report as a list of strings (pure; report() prints it)
function Prof.lines(nowMs)
    local span = (Prof.since > 0 and nowMs > Prof.since) and (nowMs - Prof.since) or 0
    local out, names, total = {}, {}, 0
    for k, s in pairs(Prof.sec) do
        names[#names + 1] = k
        if not k:find("/", 1, true) then total = total + s.ms end
    end
    table.sort(names, function(a, b) return Prof.sec[a].ms > Prof.sec[b].ms end)
    out[1] = string.format("[Railroader] prof: %d frame(s) in %.1f s (%.2f/s, worst gap %d ms); OUR Lua"
        .. " %d ms = %.1f%% of wall time -- the rest is the engine and other Lua",
        Prof.frames, span / 1000, span > 0 and Prof.frames * 1000 / span or 0, Prof.worstFrame,
        total, span > 0 and 100 * total / span or 0)
    for _, k in ipairs(names) do
        local s = Prof.sec[k]
        out[#out + 1] = string.format("    %-28s %7d ms %5.1f%%  calls %6d  avg %6.2f ms  worst %4d ms",
            k, s.ms, span > 0 and 100 * s.ms / span or 0, s.n, s.n > 0 and s.ms / s.n or 0, s.worst)
    end
    return out
end

function Prof.reset(nowMs)
    Prof.sec, Prof.frames, Prof.worstFrame = {}, 0, 0
    Prof.since = nowMs or Prof.now()
end

function Prof.report()
    local t = Prof.now()
    for _, l in ipairs(Prof.lines(t)) do print(l) end
    Prof.reset(t)
end

--------------------------------------------------------------------------
-- THE CLIENT (run 4 #12, 2026-10-22). The visible stutter of the solo runs was the CLIENT's frame rate
-- (10-12 fps on a machine also running the server), and nothing said which of our handlers took it. The
-- server's sections are placed by hand; the client has ~100 handlers across ~60 files, so they are timed
-- AUTOMATICALLY instead: on a CONNECTED client (singleplayer only with Prof.CLIENT_HOOK set before load) every Events.<X>.Add is hooked, and a handler defined in one of
-- OUR files (lua/<side>/Railroader/RR_*.lua -- getFilenameOfClosure, the global vanilla's debug UI uses) is
-- registered wrapped and timed as "RR_File:line Event". Anybody else's handler is added untouched. Remove
-- is hooked too, so a handler that takes itself off still can. A handler added BEFORE this file loaded
-- (a few shared files that sort ahead of it) is not timed. UI elements' render() is not an event and is not
-- here either. Printed every CLIENT_PRINT_MS while the local player sits in a train (connected client by
-- default; Prof.CLIENT_LOG = true for singleplayer too), and by RR.Prof.report() / RR.Report.all().
-- Prof.HOOK = false -> handlers added from then on are not wrapped; Prof.enabled = false -> nothing timed.
--------------------------------------------------------------------------
Prof.HOOK = (Prof.HOOK ~= false)
Prof.CLIENT_PRINT_MS = 20000
Prof.hooked = Prof.hooked or 0
Prof._wrapOf = Prof._wrapOf or {}

-- the file a handler was defined in, if it is ours: "RR_Name", else nil
function Prof.ourFile(fn)
    if type(fn) ~= "function" or not getFilenameOfClosure then return nil end
    local ok, f = pcall(getFilenameOfClosure, fn)
    if not ok or type(f) ~= "string" then return nil end
    f = string.gsub(f, "\\", "/")
    return string.match(f, "/Railroader/(RR_[%w_]+)%.lua$")
        or string.match(f, "/Railroader/TimedActions/(RR_[%w_]+)%.lua$")
end

-- SAMPLED on the events that fire tens of thousands of times (a square streamed in, a zombie updated):
-- timing every call there cost two clock reads x 13 handlers x ~25 000 squares in 20 s -- the profiler
-- itself was a visible share of the frames it measured (owner, 2026-10-22). 1 call in N is timed and
-- counted N times, which is the same total on average. Prof.SAMPLE[event] = 1 -> every call.
Prof.SAMPLE = Prof.SAMPLE or { OnPlayerUpdate = 4 }
-- ...and NOT WRAPPED AT ALL on the events that fire per square / per zombie / per object: even sampled,
-- every call went through the wrapper, ~900 000 extra Lua calls in 20 s of streaming map -- the most
-- expensive part of the profiler, measured by the frame rate it cost (owner, 2026-10-22). Their handlers
-- are simply not timed.
Prof.SKIP = Prof.SKIP or { LoadGridsquare = true, OnZombieUpdate = true, OnObjectAdded = true }
local function wrapHandler(fn, name, evName)
    local every = math.max(1, (Prof.SAMPLE and Prof.SAMPLE[evName]) or 1)
    local k = 0
    return function(...)
        if not Prof.enabled then return fn(...) end
        if every > 1 then
            k = k + 1
            if k < every then return fn(...) end
            k = 0
        end
        local t0 = Prof.now()
        fn(...)
        Prof.add(name, t0, every)
    end
end

-- SINGLEPLAYER, from a file (player report 2026-10-27: 60 -> 8 fps by the depot's boxcars). The hook has to
-- be in place before the client files register their handlers, so a console knob is too late. An empty
-- file Zomboid/Lua/RR_prof.txt arms it for that game start; a report is then printed every CLIENT_PRINT_MS
-- whether or not he is seated. Delete the file and restart to disarm.
function Prof.fileFlag()
    if not getFileReader then return false end
    local ok, r = pcall(getFileReader, "RR_prof.txt", false)
    if ok and r then pcall(function() r:close() end); return true end
    return false
end
if Prof.CLIENT_HOOK == nil and not (isClient and isClient()) and not (isServer and isServer()) and Prof.fileFlag() then
    Prof.CLIENT_HOOK = true
    Prof.CLIENT_LOG = true
    Prof.LOG_UNSEATED = true
    print("[Railroader] RR_Prof: Zomboid/Lua/RR_prof.txt found -- our handlers are TIMED this session (report every 20 s)")
end

-- the rr_ animals in the cell, by kind: every truck, coupler, door, plate and wall of a car is its own
-- IsoAnimal, i.e. an IsoPlayer the engine updates and draws -- a cost no Lua section can show
function Prof.animalLines()
    local cell = getCell and getCell()
    if not cell then return {} end
    local ok, list = pcall(function() return cell:getAnimals() end)
    if not ok or not list then return {} end
    local by, total, ours = {}, 0, 0
    for i = 0, list:size() - 1 do
        local a = list:get(i)
        total = total + 1
        local okT, ty = pcall(function() return a:getAnimalType() end)
        ty = okT and tostring(ty) or "?"
        if ty:sub(1, 3) == "rr_" then
            ours = ours + 1
            by[ty] = (by[ty] or 0) + 1
        end
    end
    local names = {}
    for k in pairs(by) do names[#names + 1] = k end
    table.sort(names, function(a, b) return by[a] > by[b] end)
    local parts = {}
    for _, k in ipairs(names) do parts[#parts + 1] = k .. "=" .. by[k] end
    return { string.format("[Railroader] prof: animals in the cell %d, ours %d -- %s", total, ours, table.concat(parts, " ")) }
end

function Prof.hookEvents(events)
    events = events or Events
    if Prof._hooked or type(events) ~= "table" then return false end
    -- a CONNECTED CLIENT only (where the stutter is measured): not a dedicated server (hand-placed sections)
    -- and not singleplayer, where nobody asked for two clock reads around every handler call
    if not ((isClient and isClient()) or Prof.CLIENT_HOOK) then return false end
    if not getFilenameOfClosure then return false end
    Prof._hooked = true
    for evName, ev in pairs(events) do
        if type(ev) == "table" and ev.Add and ev.Remove then
            local add, rem = ev.Add, ev.Remove
            ev.Add = function(fn)
                if Prof.HOOK and not (Prof.SKIP and Prof.SKIP[evName]) then
                    local base = Prof.ourFile(fn)
                    if base then
                        local line = "?"
                        if getFirstLineOfClosure then
                            local okL, l = pcall(getFirstLineOfClosure, fn)
                            if okL and l then line = tostring(l) end
                        end
                        local w = wrapHandler(fn, base .. ":" .. line .. " " .. tostring(evName), evName)
                        local l = Prof._wrapOf[fn]
                        if not l then l = {}; Prof._wrapOf[fn] = l end
                        l[#l + 1] = w
                        Prof.hooked = Prof.hooked + 1
                        return add(w)
                    end
                end
                return add(fn)
            end
            ev.Remove = function(fn)
                local l = Prof._wrapOf[fn]
                if l and #l > 0 then return rem(table.remove(l)) end
                return rem(fn)
            end
        end
    end
    return true
end

-- EXTRA LINES (2026-11-05, the MP run): a module that knows WHY its cost is what it is registers a
-- function here, and every client report prints what it returns (nil / "" = nothing) under the
-- sections; the function is handed `true` and zeroes its own window. The MP run of 2026-11-05 measured
-- `render/cars draw` 2.8 ms a frame on a STANDING train -- the price of a full draw every frame -- and
-- had no word on which of RR_Cars' still tests had refused; RR_Cars now says so here (Cars.stillLine).
Prof.EXTRA = Prof.EXTRA or {}
function Prof.addExtra(key, fn)
    if type(key) == "string" and type(fn) == "function" then Prof.EXTRA[key] = fn end
end
local function extras(printIt)
    local keys = {}
    for k in pairs(Prof.EXTRA) do keys[#keys + 1] = k end
    table.sort(keys)
    for _, k in ipairs(keys) do
        local ok, line = pcall(Prof.EXTRA[k], true)
        if printIt and ok and type(line) == "string" and line ~= "" then print(line) end
    end
end
Prof.extras = extras

-- the client's own frame count and the periodic print (registered BEFORE the hook: never wrapped)
local lastClientPrint = 0
function Prof.clientTick()
    if not Prof._hooked then return end
    Prof.frame()
    local t = Prof.now()
    if lastClientPrint == 0 then lastClientPrint = t; return end
    if t - lastClientPrint < (Prof.CLIENT_PRINT_MS or 20000) then return end
    lastClientPrint = t
    local log = Prof.CLIENT_LOG
    if log == nil then log = (isClient and isClient()) and true or false end
    local seated = RR.Ride and RR.Ride.current
    if log and (seated or Prof.LOG_UNSEATED) then
        Prof.report()
        extras(true)
        if Prof.LOG_UNSEATED then for _, l in ipairs(Prof.animalLines()) do print(l) end end
    else
        Prof.reset(t)
        extras(false)
    end
end
if Events and Events.OnTick and not Prof._tickAdded then
    Prof._tickAdded = true
    Events.OnTick.Add(Prof.clientTick)
end
Prof.hookEvents()

print("[Railroader] RR_Prof.lua: loaded OK (per-section server frame timing; RR.Prof.report())")
return Prof
