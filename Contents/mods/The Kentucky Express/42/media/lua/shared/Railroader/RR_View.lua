--***********************************************************************
-- Railroader / RR_View  -- PURE: WHICH RENDERER IS DRAWING THE WORLD, AND WHAT THAT PERMITS.
--
-- Written 2026-10-29 for Project Viewpoint (Workshop 3809306528, a Vulkan renderer that
-- replaces the game's own through ZombieBuddy) and for every 3D renderer after it. The
-- owner's first look at the mod under Viewpoint found three things, and every one of them
-- is an ISOMETRIC assumption of OURS rather than a defect of theirs:
--   * the cut-away (RR_Cutaway: a ray along (1,1), three tiles per level -- the iso
--     projection written as numbers) opened cars the player stood beside, and the inside
--     view dissolved the walls that "would hide him" -- in 3D they hide nothing;
--   * our hidden tile objects (parked-wall blockers, sight walls, room tiles) are meshed
--     by a renderer that never asks getDoRender();
--   * our GLSL (the magenta lamp key, the dither) is not run: Viewpoint draws models with
--     its own material.
--
-- THE RULE THIS FILE STATES ONCE: the mod never branches on a renderer's NAME. It asks a
-- table of CAPABILITIES -- "may the iso cut-away run here", "does the renderer honour
-- doRender", "is the mouse a 3D ray" -- and a renderer is a DESCRIPTOR that says which
-- capabilities each of its modes has, plus a detector. Viewpoint is one descriptor
-- (client/Railroader/RR_ViewViewpoint.lua); pz3d or a flagship nobody has written yet is
-- another file of the same shape, or a registration through RR.API by its own author.
-- With no renderer registered, or none active, the answer is the vanilla isometric
-- profile and nothing in the mod changes by a byte -- the fail-open direction, as
-- RR_MP's: a detector that throws or a module that failed to load leaves the mod as it
-- shipped.
--
-- WHY PURE. Detection is engine code (a ZombieBuddy status call, a Lua class the Java half
-- exposes), but the DECISION -- force > first active renderer > iso -- is a table in and a
-- table out, and the suite drives it offline with fake detectors. The adapter only hands
-- in a clock for the cache.
--
-- CAPABILITIES (every profile carries every key; a renderer overlays the ones it changes):
--   isoCutaway      the iso cut-away, the inside view and the door contours may run
--   honoursDoRender a world object with setDoRender(false) is not drawn
--   runsOurShaders  the model rows' `shader =` GLSL is executed (lamp key, dither, plate cut)
--   isoScreen       XToScreen / XToIso describe the screen (click rays, overlays)
--   mouseWorld      the renderer offers its own mouse-to-world pick (true = ask the adapter)
--   firstPerson     the camera is at the player's eye
--   modelAlpha      a model texture's alpha is blended (not known for any renderer yet)
--   splitBody       the renderer draws or drops a model by its ORIGIN with a near radius, so a
--                   long mesh must be drawn as pieces (RR_BodyPieces; Task 3.G item 1)
--
--   RR.View.caps()            the live capability table (cached POLL_MS)
--   RR.View.mode()            "iso" | "first" | "third" | a renderer's own mode name
--   RR.View.isoCutaway()      the one question three files ask -- true with no renderer
--   RR.View.mouseWorld()      x, y: the PLAN point the renderer's own mouse pick landed on, or
--                             nil (the iso profile, a renderer with no pick, no fresh hit). A
--                             click ray built from XToIso is nothing under a 3D camera, so the
--                             caboose's furniture boxes and a car's hull are tested in PLAN
--                             from this point when there is one (stage 2, 2026-10-29). The
--                             descriptor carries it as a FUNCTION, `desc.mouseWorld`, answered
--                             only while the current mode's caps.mouseWorld is true.
--   RR.View.FORCE             nil | "iso" | "<renderer id>" | "<renderer id>:<mode>" (live)
--   RR.View.report()          in RR.Report.all()
--***********************************************************************

local View = {}

View.POLL_MS = 250          -- a detector is asked at most this often (the clock is the adapter's)
View.FORCE   = nil          -- an A/B knob, never persisted

-- The vanilla renderer. Every key, so a consumer can read any of them without a nil test.
View.ISO = {
    isoCutaway      = true,
    honoursDoRender = true,
    runsOurShaders  = true,
    isoScreen       = true,
    mouseWorld      = false,
    firstPerson     = false,
    modelAlpha      = false,
    splitBody       = false,
}
View.KEYS = { "isoCutaway", "honoursDoRender", "runsOurShaders", "isoScreen", "mouseWorld",
              "firstPerson", "modelAlpha", "splitBody" }

View.renderers = {}         -- registration order; the first ACTIVE one wins
View.clock = nil            -- function() -> ms; nil = no cache (the suite)

local last = nil            -- the cached decision
local lastAt = nil

--------------------------------------------------------------------------
-- register(desc) -> true | nil, why
--   desc.id          short token, e.g. "viewpoint" (the FORCE knob names it)
--   desc.name        for the report
--   desc.modes       { <mode> = { capability overrides } } -- "iso" never listed: it is ISO
--   desc.defaultMode the mode assumed when the detector knows the renderer is on but not which
--   desc.detect      function() -> active(bool), mode(string|nil)  -- engine code, pcall'd
--   desc.describe    function() -> string, optional, for the report
--   desc.mouseWorld  function() -> x, y | nil, optional: the renderer's own mouse pick in world
--                    tiles (engine code, pcall'd). Asked only while caps.mouseWorld is true.
--   desc.aim         function(player) -> x, y, dx, dy | nil, optional: where the crosshair looks in
--                    plan, for a click made with no pick (aimPlan / clickPlan below).
-- Registering an id twice REPLACES the earlier descriptor (a reload of the adapter).
--------------------------------------------------------------------------
function View.register(desc)
    if type(desc) ~= "table" then return nil, "no descriptor" end
    if type(desc.id) ~= "string" or desc.id == "" or desc.id == "iso" then return nil, "bad id" end
    if type(desc.modes) ~= "table" then return nil, "no modes" end
    if type(desc.detect) ~= "function" then return nil, "no detect" end
    if desc.mouseWorld ~= nil and type(desc.mouseWorld) ~= "function" then return nil, "mouseWorld not a function" end
    if desc.aim ~= nil and type(desc.aim) ~= "function" then return nil, "aim not a function" end
    local nModes = 0
    for mode, caps in pairs(desc.modes) do
        if type(mode) ~= "string" or type(caps) ~= "table" then return nil, "bad mode table" end
        nModes = nModes + 1
    end
    if nModes == 0 then return nil, "no modes" end
    if desc.defaultMode ~= nil and desc.modes[desc.defaultMode] == nil then return nil, "defaultMode not a mode" end
    local placed = false
    for i, d in ipairs(View.renderers) do
        if d.id == desc.id then View.renderers[i] = desc; placed = true end
    end
    if not placed then View.renderers[#View.renderers + 1] = desc end
    last, lastAt = nil, nil
    return true
end

function View.unregister(id)
    local out = {}
    for _, d in ipairs(View.renderers) do if d.id ~= id then out[#out + 1] = d end end
    View.renderers = out
    last, lastAt = nil, nil
end

function View.find(id)
    for _, d in ipairs(View.renderers) do if d.id == id then return d end end
    return nil
end

--------------------------------------------------------------------------
-- capsFor(desc, mode) -> a fresh capability table: ISO overlaid with the mode's overrides.
-- A mode the descriptor does not list ("iso", or an unknown name) is the ISO profile.
--------------------------------------------------------------------------
function View.capsFor(desc, mode)
    local out = {}
    for _, k in ipairs(View.KEYS) do out[k] = View.ISO[k] end
    local over = desc and mode and desc.modes and desc.modes[mode] or nil
    if over then
        for _, k in ipairs(View.KEYS) do
            if over[k] ~= nil then out[k] = over[k] end
        end
    end
    return out
end

local function splitForce(force)
    if type(force) ~= "string" then return nil, nil end
    local p = string.find(force, ":", 1, true)
    if p then return string.sub(force, 1, p - 1), string.sub(force, p + 1) end
    return force, nil
end

--------------------------------------------------------------------------
-- decide(state) -> { id, mode, caps, source }   PURE
--   state.force      View.FORCE
--   state.found      { { id = "viewpoint", active = true, mode = "first" }, ... } in
--                    registration order (the adapter's detections, already pcall'd)
--   state.renderers  the descriptors (defaults to View.renderers)
-- Order: a force wins; else the first detection that is ACTIVE with a mode the descriptor
-- lists (a nil mode takes the descriptor's defaultMode); else iso.
--------------------------------------------------------------------------
function View.decide(state)
    state = state or {}
    local renderers = state.renderers or View.renderers
    local function descOf(id)
        for _, d in ipairs(renderers) do if d.id == id then return d end end
        return nil
    end
    local fid, fmode = splitForce(state.force)
    if fid == "iso" then
        return { id = "iso", mode = "iso", caps = View.capsFor(nil, nil), source = "forced" }
    elseif fid then
        local d = descOf(fid)
        if d then
            local mode = fmode or d.defaultMode
            if mode == nil then for m in pairs(d.modes) do mode = m; break end end
            return { id = d.id, mode = mode, caps = View.capsFor(d, mode), source = "forced" }
        end
        -- a force naming nothing registered falls through to the detections, and says so
    end
    for _, f in ipairs(state.found or {}) do
        local d = f and f.id and descOf(f.id) or nil
        if d and f.active then
            local mode = f.mode
            if mode == nil then mode = d.defaultMode end
            if mode ~= nil and mode ~= "iso" and d.modes[mode] then
                return { id = d.id, mode = mode, caps = View.capsFor(d, mode),
                         source = (fid and "forced-unknown" or "detected") }
            end
        end
    end
    return { id = "iso", mode = "iso", caps = View.capsFor(nil, nil),
             source = (fid and "forced-unknown" or (#(state.found or {}) > 0 and "inactive" or "none")) }
end

--------------------------------------------------------------------------
-- detectAll() -> found[]   -- every registered detector, each in its own pcall. A detector
-- that throws reads as inactive (fail open: the iso profile), and the throw is remembered
-- for the report rather than printed sixty times a second.
--------------------------------------------------------------------------
View.detectErrors = {}
function View.detectAll()
    local found = {}
    for _, d in ipairs(View.renderers) do
        local okCall, active, mode = pcall(d.detect)
        if okCall then
            found[#found + 1] = { id = d.id, active = active == true, mode = mode }
        else
            View.detectErrors[d.id] = tostring(active)
            found[#found + 1] = { id = d.id, active = false, mode = nil }
        end
    end
    return found
end

--------------------------------------------------------------------------
-- current() -> the decision, cached POLL_MS by the adapter's clock. With no clock every
-- call re-decides (the suite). Changing FORCE from the console takes effect at once.
--------------------------------------------------------------------------
local lastForce = nil
function View.current()
    local now = View.clock and View.clock() or nil
    if last and now and lastAt and (now - lastAt) < View.POLL_MS and lastForce == View.FORCE then
        return last
    end
    last = View.decide({ force = View.FORCE, found = View.detectAll() })
    lastAt, lastForce = now, View.FORCE
    return last
end

function View.caps() return View.current().caps end
function View.mode() return View.current().mode end
function View.id()   return View.current().id end
function View.is3D() return View.current().id ~= "iso" end

-- THE ONE QUESTION. RR_CutawayClient, RR_CarInteriorClient and RR_CarDoorOutline ask it; a
-- caller tests `RR.View and RR.View.isoCutaway` first, so a tree without this file is iso.
function View.isoCutaway()
    local c = View.caps()
    return c.isoCutaway ~= false
end

function View.invalidate() last, lastAt = nil, nil end

--------------------------------------------------------------------------
-- mouseWorld() -> x, y | nil   THE OTHER QUESTION: where the renderer's pick put the cursor,
-- in PLAN. nil whenever the current profile says it has no pick (iso: the callers keep their
-- XToIso ray), when the active descriptor carries no function, when it throws, or when it has
-- no fresh hit (Viewpoint answers nil once the mouse is 3 px from where the pick was asked).
-- Counted for the report: a pick that is asked and never answers is the thing to look at.
--------------------------------------------------------------------------
View.pick = { asked = 0, answered = 0, threw = 0, lastX = nil, lastY = nil, err = nil }
function View.mouseWorld()
    local cur = View.current()
    if not (cur.caps and cur.caps.mouseWorld) then return nil end
    local d = View.find(cur.id)
    if not (d and type(d.mouseWorld) == "function") then return nil end
    local P = View.pick
    P.asked = P.asked + 1
    local okCall, x, y = pcall(d.mouseWorld)
    if not okCall then
        P.threw = P.threw + 1
        P.err = tostring(x)
        return nil
    end
    x, y = tonumber(x), tonumber(y)
    if x == nil or y == nil or x ~= x or y ~= y then return nil end
    P.answered = P.answered + 1
    P.lastX, P.lastY = x, y
    P.lastAt = View.clock and View.clock() or nil
    return x, y
end

--------------------------------------------------------------------------
-- THE CURSOR MODE, TOLD FROM THE PICK (owner, 2026-11-01: "right-click in aim mode works badly for
-- our menus and duplicates the clicks made with the free cursor -- take it away"). Viewpoint exposes
-- no getter for "the mouse is captured", but it states it anyway: while the mouse looks
-- (`Look.captured`) `FP.viewInput` asks NO pick (`MouseTargets.frame(false)`), so `Mouse.worldX` is nil
-- on every frame; with the free cursor a pick is asked every frame and answers while the mouse rests.
-- So samplePick() asks every tick, and "a pick answered within PICK_RECENT_MS" IS the cursor mode --
-- and a click made then is decided at that point even if the mouse moved a few pixels since (the
-- hit goes stale at 3 px; measured in game 2026-10-29, `asked 168, answered 9` when asked late).
-- samplePick does not count in the report's asked/answered (those are the clicks).
--------------------------------------------------------------------------
View.PICK_RECENT_MS = 1000
View.AIM_MENUS = false       -- true = the 2026-10-29 rule: with no pick, the crosshair as the facing
View.pickSamples = { asked = 0, answered = 0 }
function View.samplePick()
    local cur = View.current()
    if not (cur.caps and cur.caps.mouseWorld) then return end
    local d = View.find(cur.id)
    if not (d and type(d.mouseWorld) == "function") then return end
    local S = View.pickSamples
    S.asked = S.asked + 1
    local okCall, x, y = pcall(d.mouseWorld)
    if not okCall then return end
    x, y = tonumber(x), tonumber(y)
    if x == nil or y == nil or x ~= x or y ~= y then return end
    S.answered = S.answered + 1
    local P = View.pick
    P.lastX, P.lastY = x, y
    P.lastAt = View.clock and View.clock() or nil
end

-- recentPick() -> x, y | nil: the last pick, if it answered within PICK_RECENT_MS (no clock = never)
function View.recentPick()
    local P = View.pick
    if not (P.lastAt and P.lastX and View.clock) then return nil end
    local now = View.clock()
    if not now or (now - P.lastAt) > View.PICK_RECENT_MS then return nil end
    return P.lastX, P.lastY
end

-- a pad has no cursor: its focus stays the facing (the 2026-10-29 aim), whatever AIM_MENUS says
function View.onPad(player)
    if not (player and player.getJoypadBind) then return false end
    local ok, b = pcall(player.getJoypadBind, player)
    return ok and b ~= nil and b ~= -1 or false
end

--------------------------------------------------------------------------
-- aimPlan(player) -> x, y, dx, dy | nil   where the renderer's CROSSHAIR looks, in PLAN: an origin and
-- a unit direction. Measured in game 2026-10-29: a 3D renderer that captures the mouse for looking
-- (Viewpoint's ordinary first- and third-person play) asks no mouse pick at all, so mouseWorld() is nil
-- for every click made with the crosshair -- and the iso ray the callers fell back to then is garbage
-- (the opposite wall's cabinet, a narrow strip of the bunk). The descriptor's `aim(player)` answers it;
-- asked only while the current profile is a 3D one (caps.isoScreen false). Counted like the pick.
--------------------------------------------------------------------------
View.aim = { asked = 0, answered = 0, threw = 0, err = nil }
function View.aimPlan(player)
    local cur = View.current()
    if not cur.caps or cur.caps.isoScreen ~= false then return nil end
    local d = View.find(cur.id)
    if not (d and type(d.aim) == "function") then return nil end
    local A = View.aim
    A.asked = A.asked + 1
    local okCall, x, y, dx, dy = pcall(d.aim, player)
    if not okCall then
        A.threw = A.threw + 1
        A.err = tostring(x)
        return nil
    end
    x, y, dx, dy = tonumber(x), tonumber(y), tonumber(dx), tonumber(dy)
    if not (x and y and dx and dy) or x ~= x or y ~= y then return nil end
    local len = math.sqrt(dx * dx + dy * dy)
    if not (len > 1e-6) then return nil end
    A.answered = A.answered + 1
    return x, y, dx / len, dy / len
end

--------------------------------------------------------------------------
-- clickPlan(player) -> how, ...   THE ONE ANSWER a click consumer asks under any renderer:
--   "screen"                  the screen is the iso projection: keep the XToIso ray
--   "pick", x, y              the renderer's depth pick, a plan point ON what was clicked
--                             (fresh, or the last one within PICK_RECENT_MS: the free cursor)
--   "aim", x, y, dx, dy       no pick, a PAD (or AIM_MENUS): a plan ray from the player along the aim
--   "none"                    a 3D screen with no cursor -- the mouse looks (Viewpoint's crosshair):
--                             NO MENU OF OURS opens and no piece answers (owner, 2026-11-01)
--------------------------------------------------------------------------
function View.clickPlan(player)
    local c = View.caps()
    if not c or c.isoScreen ~= false then return "screen" end
    local x, y = View.mouseWorld()
    if x then return "pick", x, y end
    x, y = View.recentPick()
    if x then return "pick", x, y end
    if View.AIM_MENUS or View.onPad(player) then
        local ax, ay, dx, dy = View.aimPlan(player)
        if ax then return "aim", ax, ay, dx, dy end
    end
    View.noCursor = (View.noCursor or 0) + 1
    return "none"
end

-- menusOff(player): true on a 3D screen while the mouse looks -- every menu of ours stays out
function View.menusOff(player)
    return View.clickPlan(player) == "none"
end

--------------------------------------------------------------------------
-- MENUS BY THE PLAYER (Task 3.G, 2026-10-30). Under a 3D renderer the clicked SQUARE lies at the
-- hit's level (a wall above one level -> level 1, a roof -> level 2, squares that outdoors do not
-- exist), so every menu of ours that measured from the clicked square is decided by the PLAYER
-- instead -- his position against each menu's own reach rule -- and, where several targets qualify,
-- by the FOCUS: the pick point, or a point FOCUS_REACH along the crosshair's aim, or the player.
-- On an iso screen nothing here answers and every consumer keeps its square, byte for byte.
--   byPlayer(player)          true = decide by the player (clickPlan ~= "screen")
--   focusFrom(how, px, py, a, b, c, d [, reach])   pure: the focus point for a clickPlan answer
--   focus(player) -> fx, fy, how    nil, nil, "screen" on an iso screen
--   nearestTo(list, fx, fy, distFn) -> index, d    pure: the entry nearest the focus
--   sourceOf(how) / countSource(t, how) / sourceLine(t)   the reports' "where the target came from"
--------------------------------------------------------------------------
View.FOCUS_REACH = 2.5      -- tiles along the aim: RR_CabooseFix's AIM_REACH, the same reach

function View.byPlayer(player)
    local how = View.clickPlan(player)
    return how ~= "screen" and how ~= "none"
end

function View.focusFrom(how, px, py, a, b, c, d, reach)
    if how == "pick" and a and b then return a, b end
    if how == "aim" and a and b and c and d then
        local r = reach or View.FOCUS_REACH
        return a + c * r, b + d * r
    end
    if how == "pick" or how == "aim" then return px, py end
    return nil, nil
end

function View.focus(player)
    if not player then return nil, nil, "screen" end
    local how, a, b, c, d = View.clickPlan(player)
    if how == "screen" then return nil, nil, how end
    local fx, fy = View.focusFrom(how, player:getX(), player:getY(), a, b, c, d)
    return fx, fy, how
end

-- nearestTo(list, fx, fy, distFn): distFn(entry, fx, fy) -> tiles (nil = skip). The first of equal
-- distances wins, so a caller's own order breaks ties.
function View.nearestTo(list, fx, fy, distFn)
    local bestI, bestD = nil, nil
    for i = 1, #list do
        local d = distFn(list[i], fx, fy)
        if d and ((not bestD) or d < bestD) then bestI, bestD = i, d end
    end
    return bestI, bestD
end

function View.sourceOf(how)
    if how == "screen" or how == nil then return "square" end
    if how == "pick" then return "pick" end
    if how == "aim" then return "aim" end
    return "player"
end
function View.countSource(t, how)
    local k = View.sourceOf(how)
    t[k] = (t[k] or 0) + 1
    return k
end
function View.sourceLine(t)
    t = t or {}
    return string.format("target from: clicked square %d, 3D pick %d, 3D aim %d, player only %d",
        t.square or 0, t.pick or 0, t.aim or 0, t.player or 0)
end

-- THE MENU PROBES (RR_ClickMenu's fallback asks them whether a right-click on a 3D screen that built
-- no vanilla menu has anything of OURS to offer). Registered here, in shared/, because the files that
-- register load on both sides of RR_ClickMenu alphabetically. kind "fill" = an
-- OnFillWorldObjectContextMenu handler, asked in its own TEST pass (so its own reach rule answers --
-- no second copy); kind "want" = function(player) -> bool.
View.menuProbes = View.menuProbes or {}
function View.addMenuProbe(name, fn, kind)
    if type(name) ~= "string" or type(fn) ~= "function" then return false end
    kind = (kind == "want") and "want" or "fill"
    for _, p in ipairs(View.menuProbes) do
        if p.name == name then p.fn, p.kind = fn, kind; return true end
    end
    View.menuProbes[#View.menuProbes + 1] = { name = name, fn = fn, kind = kind }
    return true
end

--------------------------------------------------------------------------
-- describe() / report()
--------------------------------------------------------------------------
function View.describe()
    local cur = View.current()
    local who = cur.id == "iso" and "isometric (the game's own renderer)" or (cur.id .. " / " .. tostring(cur.mode))
    return who .. "  [" .. tostring(cur.source) .. (View.FORCE and (", FORCE=" .. tostring(View.FORCE)) or "") .. "]"
end

function View.report()
    local cur = View.current()
    print("[Railroader] renderer: " .. View.describe())
    local parts = {}
    for _, k in ipairs(View.KEYS) do parts[#parts + 1] = k .. "=" .. tostring(cur.caps[k]) end
    print("  capabilities: " .. table.concat(parts, " "))
    local P = View.pick
    print(string.format("  mouse pick (plan point for clicks): asked %d, answered %d, threw %d%s%s",
          P.asked, P.answered, P.threw,
          P.lastX and string.format(", last at %.2f,%.2f", P.lastX, P.lastY) or "",
          P.err and ("  [last error: " .. P.err .. "]") or ""))
    local S = View.pickSamples
    print(string.format("  cursor mode by the pick: sampled %d, answered %d; clicks with no cursor (menus off) %d; AIM_MENUS=%s",
          S.asked, S.answered, View.noCursor or 0, tostring(View.AIM_MENUS)))
    local A = View.aim
    print(string.format("  crosshair aim (pad / AIM_MENUS only): asked %d, answered %d, threw %d%s",
          A.asked, A.answered, A.threw, A.err and ("  [last error: " .. A.err .. "]") or ""))
    if #View.renderers == 0 then
        print("  no 3D renderer adapter registered (RR_ViewViewpoint.lua did not load, or none ships)")
    end
    for _, d in ipairs(View.renderers) do
        local line = "  adapter " .. d.id .. " (" .. tostring(d.name) .. ")"
        if d.describe then
            local okD, s = pcall(d.describe)
            line = line .. ": " .. (okD and tostring(s) or ("describe threw: " .. tostring(s)))
        end
        if View.detectErrors[d.id] then line = line .. "  DETECT THREW: " .. View.detectErrors[d.id] end
        print(line)
    end
    print("  knob: RR.View.FORCE = \"iso\" | \"<id>\" | \"<id>:<mode>\" | nil (an A/B, never saved)")
    return cur
end

RR = RR or {}
RR.View = View

return View
