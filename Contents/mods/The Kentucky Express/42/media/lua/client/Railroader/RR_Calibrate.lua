--***********************************************************************
-- Railroader / RR_Calibrate  -- the in-game numpad nudger that AUTHORS the offsets
--
-- THE NUMBERS THEMSELVES NO LONGER LIVE HERE. They moved to
-- shared/Railroader/RR_Calib.lua on 2026-08-19, because the offset is a property of the
-- world and the SERVER has to apply it too -- see that file's header for the defect that
-- forced it. This file is the tool: it edits `RR.Calib.entries` in place and dumps them
-- for baking. Engine-bound (keys, the live locomotive), hence client/ and hence gated on
-- RR.Debug; the offsets stay live in a shipping build either way, because they are
-- geometry rather than a tool.
--
-- The loco is anchored at ONE point on the spline; depending on the rail ORIENTATION it
-- can sit a fraction of a tile off the visual rails (a shift that looks "up"/"down" on
-- screen and differs per slope). Nudge with the numpad until she sits on the rails, then
-- dump and bake.
--
-- Numpad keys (RR.Debug.set(true) first; stand her on a STRAIGHT -- O teleports to her).
-- Nudge is in the LOCO's frame so alignment on a diagonal is unambiguous:
--   4 / 6  -> ACROSS the rail (left / right of her facing) -- the only axis that centres
--   8 / 2  -> ALONG the rail  (forward / back)             -- does NOT change centring
--   7 / 1  -> +Z / -Z (height)       5 -> DUMP all offsets (console + a file)
--   0      -> reset the CURRENT direction to zero        + / - -> step size
--   9      -> print the table (RR.Calibrate.report())
--
-- TWO RULES ADDED 2026-10-17, both against rows the old tool could invent by accident:
--  * AN EDIT ALWAYS LANDS IN ONE OF THE EIGHT RAIL DIRECTIONS. Rails are strictly 8-way,
--    and the row is keyed by the BODY's heading -- which, mid-corner, is the chord
--    between the trucks at some angle like 22 deg. The old tool then appended a NEW row
--    for that angle (tolerance 0.9995), which offsetFor afterwards blended into every
--    corner. Now the heading is snapped to the nearest of the eight, and
--  * A NUDGE IS REFUSED MID-CORNER (heading further than SNAP_DEG off all eight): you
--    cannot judge "on the rails" on a body that straddles a 45-deg kink.
-- THE ROW IS THE AXIS HER FACING LIES ON (RR_Calib.axisOf, 2026-10-19), so a straight has
-- ONE row whichever way she faces -- a measurement made facing S lands in the N-S row, and
-- a unit facing the other way along the same rails (a standing cut, a reversed car, the
-- locomotive after a reversal) is drawn with the same offset. The keys are read in HER
-- frame (4 = left of her facing) and written into the row as a WORLD offset, so facing S
-- a press of 4 moves ox the other way than it does facing N -- which is right, the rails
-- being where they are. The report names the row you are on and which way you face it.
--
-- SINGLEPLAYER ONLY. On a connected client this table feeds only the prediction while
-- the server places the animals from its OWN copy, so a nudge there would just open a
-- permanent gap to authority -- refused out loud. Calibrate solo, bake, ship.
--
-- Console (report/dump ungated -- they only print; setAcross CHANGES geometry and is
-- gated on RR.Debug like the keys; session-only, nothing persisted until you paste the
-- dump into RR_Calib.lua):
--   RR.Calibrate.report()             -- all eight rows: across / along / z, and where she is
--   RR.Calibrate.setAcross(v [,dir])  -- set the ACROSS offset of the current row (or "NE" ...)
--   RR.Calibrate.dump()               -- the paste-ready block, also to railroader_calib.txt
--***********************************************************************

RR = RR or {}
-- The table this tool edits. shared/ loads before client/ (LuaManager.LoadDirBase runs
-- "shared" then "client"), so it is always there; the fallback is not a courtesy but the
-- hard-rule-2 failure mode -- a missing module must not take this file down with it.
local Calib = RR.Calib
if not Calib then
    print("[Railroader] calibrate: shared/RR_Calib.lua did not load -- the nudger is inert"
          .. " and the baked offsets are NOT being applied.")
    Calib = { enabled = false, step = 0.05, entries = {},
              offsetFor = function() return 0, 0, 0 end }
    RR.Calib = Calib
end

local Calibrate = {}
RR.Calibrate = Calibrate

-- How far the body heading may be from a rail direction and still count as a straight.
Calibrate.SNAP_DEG  = 3.0
Calibrate.DUMP_FILE = "railroader_calib.txt"

local H = 0.70710678
-- World frame: y grows SOUTH (iso), so N is (0,-1). Same order as the baked table.
Calibrate.DIRS = {
    { name = "N",  dx =  0, dy = -1 },
    { name = "NE", dx =  H, dy = -H },
    { name = "E",  dx =  1, dy =  0 },
    { name = "SE", dx =  H, dy =  H },
    { name = "S",  dx =  0, dy =  1 },
    { name = "SW", dx = -H, dy =  H },
    { name = "W",  dx = -1, dy =  0 },
    { name = "NW", dx = -H, dy = -H },
}

local function normalize(x, y)
    local l = math.sqrt(x * x + y * y)
    if l < 1e-6 then return 0, 0 end
    return x / l, y / l
end

-- The rail direction nearest a heading, and the angle to it in degrees.
local function snapDir(dx, dy)
    local best, bestDot = nil, -2
    for _, d in ipairs(Calibrate.DIRS) do
        local dot = d.dx * dx + d.dy * dy
        if dot > bestDot then bestDot, best = dot, d end
    end
    if bestDot > 1 then bestDot = 1 end
    return best, math.deg(math.acos(bestDot))
end

local function dirByName(name)
    name = tostring(name or ""):upper()
    for _, d in ipairs(Calibrate.DIRS) do
        if d.name == name then return d end
    end
    return nil
end

-- The four track axes, named; the row a rail direction belongs to is the one whose axis
-- it lies on (either way along it).
Calibrate.AXES = {
    { name = "N-S",   dx =  0, dy = -1 },
    { name = "NE-SW", dx =  H, dy = -H },
    { name = "E-W",   dx =  1, dy =  0 },
    { name = "NW-SE", dx = -H, dy = -H },
}

local function axisName(dx, dy)
    -- NOT `local ax, ay = Calib.axisOf and Calib.axisOf(dx, dy)`: `a and f()` keeps only f's
    -- FIRST result, so ay was always nil and every call threw (RR.Report.all(), 2026-10-19)
    local ax, ay
    if Calib.axisOf then ax, ay = Calib.axisOf(dx, dy) end
    if not ax then return "?" end
    for _, a in ipairs(Calibrate.AXES) do
        if a.dx * ax + a.dy * ay > 0.9995 then return a.name end
    end
    return string.format("(%.3f,%.3f)", ax, ay)
end

-- The baked row for a rail direction: the row of its AXIS (RR_Calib.rowFor; the table
-- carries 4 decimals, so ~3 deg of tolerance).
local function rowFor(d)
    if Calib.rowFor then return Calib.rowFor(d.dx, d.dy) end
    return nil
end

-- Get or create the row for a rail direction. A new row is created on the EXACT axis
-- vector (canonical half), never on the body's heading (see the header).
local function rowOrNew(d)
    local e = rowFor(d)
    if e then return e end
    local ax, ay = Calib.axisOf(d.dx, d.dy)
    e = { dx = ax, dy = ay, ox = 0, oy = 0, oz = 0 }
    table.insert(Calib.entries, e)
    return e
end

-- Across ((-dy,dx) = clockwise of the heading `d` on the y-south map = +) and along
-- components of a row's WORLD offset, read in the frame of a heading -- her facing, or
-- the row's own axis. Facing the other way along an axis both signs flip; the world
-- offset does not.
local function components(e, d)
    d = d or e
    local across = (e.ox or 0) * (-d.dy) + (e.oy or 0) * d.dx
    local along  = (e.ox or 0) * d.dx + (e.oy or 0) * d.dy
    return across, along
end

local function setComponents(e, d, across, along)
    d = d or e
    e.ox = along * d.dx + across * (-d.dy)
    e.oy = along * d.dy + across * d.dx
end

local function blockedMP()
    if isClient and isClient() then
        print("[Railroader] CALIB: refused on a connected client -- the server places her from its"
              .. " own table. Calibrate in singleplayer and bake the dump into RR_Calib.lua.")
        return true
    end
    return false
end

-- The locomotive being calibrated: the one you sit in, else the first one.
local function currentLoco()
    local T = RR.TrainEntity
    if RR.Ride and RR.Ride.current and RR.Ride.current.lastPose then return RR.Ride.current end
    return T and T.active and T.active[1] or nil
end

-- Which row she is on right now: (dir, angle, loco) or (nil, why).
local function currentRow()
    local e = currentLoco()
    if not e or not e.lastPose then return nil, "no locomotive (press O to go to her)" end
    if e.derailed then return nil, "she is derailed -- the frozen pose is not on the rails" end
    local dx, dy = normalize(e.lastPose.dirX or 0, e.lastPose.dirY or 0)
    if dx == 0 and dy == 0 then return nil, "no heading yet" end
    local d, ang = snapDir(dx, dy)
    if ang > Calibrate.SNAP_DEG then
        return nil, string.format("mid-corner (%.1f deg off %s) -- move her onto a straight", ang, d.name)
    end
    return d, ang, e
end

local function posText(e)
    local lp = e and e.lastPose
    if not lp then return "" end
    return string.format(" @(%.2f,%.2f) seg=%s route=%s", lp.x or 0, lp.y or 0,
        tostring(lp.seg), tostring(e.routeId or e.baseId))
end

-- One row as text, its across/along read in the frame of heading `d` (her facing when she
-- is on it, else the row's own axis), the world offset beside it.
local function line(d, e)
    local across, along = components(e, d)
    local name = axisName(e.dx, e.dy)
    local facing = (d ~= e and d.name) and (" facing " .. d.name) or ""
    return string.format("%-5s across=%+.3f along=%+.3f z=%+.3f   (ox=%.3f oy=%.3f)%s",
        name, across, along, e.oz or 0, e.ox or 0, e.oy or 0, facing)
end

local function say(d, e, loco)
    print("[Railroader] CALIB " .. line(d, e) .. string.format("  step=%.3f", Calib.step) .. posText(loco))
end

-- Nudge in the LOCO frame: lat = across the rail (left +), fwd = along it, dz = height --
-- read in HER facing, written into the axis row as a world offset.
local function nudge(lat, fwd, dz)
    if blockedMP() then return end
    local d, why, loco = currentRow()
    if not d then print("[Railroader] CALIB: " .. why); return end
    local e = rowOrNew(d)
    local across, along = components(e, d)
    setComponents(e, d, across + lat * Calib.step, along + fwd * Calib.step)
    e.oz = (e.oz or 0) + dz * Calib.step
    say(d, e, loco)
end

-- Reset the CURRENT direction's offset to zero (all axes). Other directions untouched.
local function resetCurrent()
    if blockedMP() then return end
    local d, why, loco = currentRow()
    if not d then print("[Railroader] CALIB: " .. why); return end
    local e = rowOrNew(d)
    e.ox, e.oy, e.oz = 0, 0, 0
    print("[Railroader] CALIB: " .. axisName(e.dx, e.dy) .. " reset to 0 (both facings)")
    say(d, e, loco)
end

function Calibrate.setAcross(v, dirName)
    if not (RR.Debug and RR.Debug.isOn()) then
        print("[Railroader] RR.Calibrate.setAcross: debug is off (RR.Debug.set(true)).")
        return
    end
    if blockedMP() then return end
    v = tonumber(v)
    if not v then print("[Railroader] CALIB: setAcross(value [, \"NE\"])"); return end
    local d, why, loco
    if dirName then
        d = dirByName(dirName)
        if not d then print("[Railroader] CALIB: unknown direction " .. tostring(dirName)); return end
    else
        d, why, loco = currentRow()
        if not d then print("[Railroader] CALIB: " .. why); return end
    end
    local e = rowOrNew(d)
    local _, along = components(e, d)
    setComponents(e, d, v, along)
    say(d, e, loco)
end

function Calibrate.report()
    print("[Railroader] ===== CALIB table: one row per track AXIS, either facing (across: + = 90 deg CLOCKWISE of the axis heading N/NE/E/NW on the map, y grows south; tiles) =====")
    local cur, why, loco = currentRow()
    local curRow = cur and rowFor(cur) or nil
    for _, a in ipairs(Calibrate.AXES) do
        local e = rowFor(a)
        local mark = (e and curRow == e) and ("  <-- she is here, facing " .. cur.name) or ""
        if e then
            print("[Railroader]   " .. line(a, e) .. mark)
        else
            print(string.format("[Railroader]   %-5s (no row -- 0)%s", a.name, mark))
        end
    end
    local extra = 0
    for _, e in ipairs(Calib.entries) do
        local ax, ay = Calib.axisOf(e.dx, e.dy)
        local onAxis = false
        for _, a in ipairs(Calibrate.AXES) do
            if a.dx * ax + a.dy * ay > 0.9995 then onAxis = true end
        end
        if not onAxis then extra = extra + 1 end
    end
    if extra > 0 then
        print("[Railroader]   " .. extra .. " row(s) OFF the four track axes (old mid-corner"
              .. " edits) -- they blend into corners; drop them when you bake.")
    end
    if cur then
        print(string.format("[Railroader]   current: %s, heading %.2f deg off it%s, step=%.3f",
            cur.name, why, posText(loco), Calib.step))
    else
        print("[Railroader]   current: " .. tostring(why))
    end
    print("[Railroader]   offsets " .. (Calib.enabled and "APPLIED" or "OFF (RR.Calib.enabled=false)")
          .. "; nudger " .. ((RR.Debug and RR.Debug.isOn()) and "ARMED" or "inert (RR.Debug.set(true))"))
end

function Calibrate.dump()
    local out = {}
    out[#out + 1] = "Calib.entries = {"
    for _, a in ipairs(Calibrate.AXES) do
        local e = rowFor(a)
        if e then
            local across = components(e, a)
            out[#out + 1] = string.format(
                "    { dx = %7.4f, dy = %7.4f, ox = %6.3f, oy = %6.3f, oz = %5.3f },  -- %s (across %+.3f, either facing)",
                a.dx, a.dy, e.ox or 0, e.oy or 0, e.oz or 0, a.name, across)
        end
    end
    out[#out + 1] = "}"
    print("[Railroader] ===== CALIB DUMP (paste into shared/RR_Calib.lua) =====")
    for _, s in ipairs(out) do print("[Railroader] " .. s) end
    local ok = pcall(function()
        local w = getFileWriter(Calibrate.DUMP_FILE, true, false)
        for _, s in ipairs(out) do w:write(s .. "\r\n") end
        w:close()
    end)
    print("[Railroader] =====  " .. (ok and ("also written to Zomboid\\Lua\\" .. Calibrate.DUMP_FILE)
          or "(could not write the file)") .. "  =====")
end

local function onKey(key)
    -- NOTE the two different switches. `Calib.enabled` governs the BAKED offsets --
    -- live geometry every pose (model, collider, crush, obstacle sweep) is built on, so it
    -- stays TRUE in a shipping build. RR.Debug governs only the numpad NUDGER, which must
    -- never answer a stray keypress in the field (numpad 8/2/4/6 would silently walk the
    -- locomotive off its own rails).
    if not (RR.Debug and RR.Debug.isOn()) then return end
    if not Calib.enabled then return end
    local K = Keyboard
    if     key == K.KEY_NUMPAD8 then nudge( 0,  1,  0)   -- along rail: forward
    elseif key == K.KEY_NUMPAD2 then nudge( 0, -1,  0)   -- along rail: back
    elseif key == K.KEY_NUMPAD4 then nudge( 1,  0,  0)   -- across rail: + (clockwise of facing)
    elseif key == K.KEY_NUMPAD6 then nudge(-1,  0,  0)   -- across rail: -
    elseif key == K.KEY_NUMPAD7 then nudge( 0,  0,  1)   -- +z
    elseif key == K.KEY_NUMPAD1 then nudge( 0,  0, -1)   -- -z
    elseif key == K.KEY_NUMPAD5 then Calibrate.dump()
    elseif key == K.KEY_NUMPAD9 then Calibrate.report()
    elseif key == K.KEY_NUMPAD0 then resetCurrent()
    elseif key == K.KEY_ADD      then Calib.step = Calib.step * 2; print("[Railroader] CALIB step=" .. Calib.step)
    elseif key == K.KEY_SUBTRACT then Calib.step = Calib.step / 2; print("[Railroader] CALIB step=" .. Calib.step)
    end
end

Events.OnKeyStartPressed.Add(onKey)

print("[Railroader] calibrate: baked offsets ACTIVE; the numpad nudger is a gated dev tool (RR.Debug.set(true) -- 4/6=across-rail 8/2=along-rail 7/1=Z 5=dump 9=table 0=reset +/-=step; RR.Calibrate.report())")
