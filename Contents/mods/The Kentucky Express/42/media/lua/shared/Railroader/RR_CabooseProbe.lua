--***********************************************************************
-- Railroader / RR_CabooseProbe -- SPIKE S-CB5: what the world remembers about each caboose
-- slot WITHOUT loading a chunk (Task 3.F phase 10-0, 2026-10-15). Since 10c it is also THE reader:
-- RR_CabooseSpawnClient (and the server in 10d) take an old save's openness from P.read.
--
-- WHY. ROLLING_STOCK_DESIGN §16.5: in a save made before the caboose, a slot the player has
-- already walked through must not grow a caboose behind his back. The flags that say so live in
-- the META GRID, read for every building of the map at load from map_meta.bin
-- (IsoMetaGrid.save:1012-1052 / load:1185-1199), whether its chunk is loaded or not:
--
--   BuildingDef.isHasBeenVisited()   set by IsoPlayer.update:2147 for the building the player
--                                    stands in (not on a client); ALSO set at generation by the
--                                    randomized "burnt" stories (RBBurnt*), which generate only
--                                    when the chunk loads near a player.
--   RoomDef.isExplored()             set when a player comes within 10 tiles of the room on the
--                                    same floor (50 from inside the building) -- IsoGridSquare
--                                    :10748 (local player) and :9363 (light pass, server too);
--                                    IsoRoom.onSee then marks the WHOLE building's rooms within a
--                                    floor. Also set on the spawn house (IsoWorld:2150/2260).
--   BuildingDef.isAllExplored()      every room explored.
--
-- NOT reachable: BuildingDef.seen and RoomDef.doneSpawn are bare fields with no getter (live jar
-- 42.20.2, readclass.py), and Kahlua does not index Java fields. All three classes ARE exposed
-- (LuaManager.Exposer: BuildingDef, RoomDef, IsoMetaGrid) and every method above is in the jar.
--
-- Plus OUR traces: the locomotive's spawn flag (rrLocoSpawned) and the kit's rrKitDone list.
--
--   RR.CabooseProbe.report([radius])   one block per candidate point (in RR.Report.all()).
--
-- The points are PROVISIONAL -- the right site, not yet the right rail: phase 10b places them.
-- Engine calls only through pcall; nothing here writes anything.
--***********************************************************************

RR = RR or {}
local P = {}
RR.CabooseProbe = P

P.RADIUS = 60

-- slot -> candidate points: RR_CabooseSpawn's sites (phase 10b) when it is loaded -- one list, so
-- the probe always measures the circle round the points the spawn will use. The fallback only
-- keeps the probe standing alone (files load alphabetically: Probe before Spawn).
P.FALLBACK = {
    { id = "home",     points = { { tag = "muldraugh_depot", x = 11631.79, y = 9859.21 } } },
    { id = "turnback", points = { { tag = "louisville_fan", x = 12795, y = 2560 } } },
    { id = "consist",  points = { { tag = "valley_V3", x = 12651, y = 4320.45 },
                                  { tag = "ekron_E1",  x = 548,   y = 9979.76 },
                                  { tag = "irvington_I1", x = 2545, y = 14015 } } },
    { id = "storage",  points = { { tag = "valley_terminal", x = 12733, y = 4380 },
                                  { tag = "brandenburg_depot", x = 2189, y = 6755 } } },
}

function P.slots()
    local CS = RR.CabooseSpawn
    if not (CS and CS.SLOTS) then return P.FALLBACK end
    local out = {}
    for _, s in ipairs(CS.SLOTS) do
        local pts = {}
        for _, t in ipairs(s.sites) do pts[#pts + 1] = { tag = t.tag, x = t.x, y = t.y } end
        out[#out + 1] = { id = s.id, points = pts }
    end
    return out
end
P.SLOTS = P.FALLBACK

-- the pure half: is a point "open" from what was read? rows = { {visited, explored, total} }
function P.verdict(rows, ourFlag)
    local visited, roomsSeen, buildings = 0, 0, 0
    for _, r in ipairs(rows or {}) do
        buildings = buildings + 1
        if r.visited then visited = visited + 1 end
        roomsSeen = roomsSeen + (r.explored or 0)
    end
    local open = visited > 0 or roomsSeen > 0 or ourFlag == true
    return open, visited, roomsSeen, buildings
end

local function bboxDist(px, py, x1, y1, x2, y2)
    local dx = (px < x1) and (x1 - px) or ((px > x2) and (px - x2) or 0)
    local dy = (py < y1) and (y1 - py) or ((py > y2) and (py - y2) or 0)
    return math.sqrt(dx * dx + dy * dy)
end

-- every building whose bbox lies within r of (x, y), read off the meta grid
function P.read(x, y, r)
    local rows = {}
    local mg
    pcall(function() mg = getWorld():getMetaGrid() end)
    if not mg then return nil, "the meta grid is not reachable" end
    local list
    local okL = pcall(function()
        list = ArrayList.new()
        mg:getBuildingsIntersecting(x - r, y - r, 2 * r, 2 * r, list)
    end)
    if not okL or not list then return nil, "getBuildingsIntersecting failed" end
    local seen = {}
    for i = 0, list:size() - 1 do
        local b = list:get(i)
        local id = "?"
        pcall(function() id = tostring(b:getIDString()) end)
        if not seen[id] then
            seen[id] = true
            local row = { id = id, explored = 0, total = 0, names = {} }
            pcall(function()
                row.x1, row.y1 = b:getX(), b:getY()
                row.x2, row.y2 = b:getX2(), b:getY2()
            end)
            pcall(function() row.visited = b:isHasBeenVisited() == true end)
            pcall(function() row.all = b:isAllExplored() == true end)
            pcall(function() row.user = b:isUserDefined() == true end)
            pcall(function()
                local rooms = b:getRooms()
                for k = 0, rooms:size() - 1 do
                    local rd = rooms:get(k)
                    row.total = row.total + 1
                    if rd:isExplored() then row.explored = row.explored + 1 end
                    if #row.names < 2 then row.names[#row.names + 1] = tostring(rd:getName()) end
                end
            end)
            row.d = row.x1 and bboxDist(x, y, row.x1, row.y1, row.x2, row.y2) or -1
            if not row.user and row.d <= r then rows[#rows + 1] = row end
        end
    end
    table.sort(rows, function(a, b) return a.d < b.d end)
    return rows
end

local function worldData()
    local wd
    pcall(function() wd = ModData.getOrCreate("RR_World") end)
    return wd
end

local function players()
    local out = {}
    pcall(function()
        if isServer() then
            local l = getOnlinePlayers()
            for i = 0, l:size() - 1 do out[#out + 1] = l:get(i) end
        else
            local p = getSpecificPlayer(0)
            if p then out[1] = p end
        end
    end)
    return out
end

-- our own trace for a point: the loco at home, the kit's rrKitDone at a site
local function ourFlag(slotId, tag, wd)
    if not wd then return nil, "no RR_World" end
    if slotId == "home" then
        return wd.rrLocoSpawned == true, "rrLocoSpawned=" .. tostring(wd.rrLocoSpawned)
    end
    local site = (tag:find("valley") and "val_") or (tag:find("louisville") and "lou_") or nil
    if not site then return nil, "no trace of ours here" end
    local done = tostring(wd.rrKitDone or "")
    local hit = done:find(site, 1, true) ~= nil
    return hit, "rrKitDone=" .. (done == "" and "(empty)" or done)
end

function P.report(radius)
    local r = tonumber(radius) or P.RADIUS
    local wd = worldData()
    local hours = -1
    pcall(function() hours = getGameTime():getWorldAgeHours() end)
    print(string.format("[Railroader] caboose probe (S-CB5): radius %d, world age %.1f h, "
        .. "rrCbPlan=%s, rrLocoSpawned=%s, rrKitPlan=%s", r, hours,
        tostring(wd and wd.rrCbPlan), tostring(wd and wd.rrLocoSpawned),
        tostring(wd and wd.rrKitPlan)))
    local ps = players()
    for _, slot in ipairs(P.slots()) do
        for _, pt in ipairs(slot.points) do
            local rows, err = P.read(pt.x, pt.y, r)
            local flag, flagTxt = ourFlag(slot.id, pt.tag, wd)
            local near = ""
            for _, p in ipairs(ps) do
                local d = -1
                pcall(function()
                    local dx, dy = p:getX() - pt.x, p:getY() - pt.y
                    d = math.sqrt(dx * dx + dy * dy)
                end)
                near = near .. string.format(" %s %.0f", tostring(p:getUsername()), d)
            end
            if not rows then
                print(string.format("  %-8s %-18s (%.0f,%.0f): %s", slot.id, pt.tag, pt.x, pt.y, err))
            else
                local open, v, seen, nb = P.verdict(rows, flag)
                print(string.format("  %-8s %-18s (%.0f,%.0f): %s -- %d building(s), %d visited, %d "
                    .. "room(s) explored; ours: %s; player(s) at:%s", slot.id, pt.tag, pt.x, pt.y,
                    open and "OPEN" or "untouched", nb, v, seen, flagTxt, near == "" and " none" or near))
                for i = 1, math.min(#rows, 8) do
                    local b = rows[i]
                    print(string.format("      bld %s at %.0f tiles [%s,%s..%s,%s] visited=%s "
                        .. "explored %d/%d all=%s  %s", b.id, b.d, tostring(b.x1), tostring(b.y1),
                        tostring(b.x2), tostring(b.y2), tostring(b.visited), b.explored, b.total,
                        tostring(b.all), table.concat(b.names, "/")))
                end
                if #rows > 8 then print(string.format("      ... and %d more", #rows - 8)) end
            end
        end
    end
end

--------------------------------------------------------------------------
-- PHASE 10b: SEE A SITE IN GAME. Debug-gated (RR.Debug), singleplayer.
--   RR.CabooseProbe.go("ekron_E1")      teleport beside the site (its ground streams in)
--   RR.CabooseProbe.place("ekron_E1")   once there: a caboose stands on the site, as 10c will
--   RR.CabooseProbe.sites()             list the tags
-- `place` makes an ordinary standing cut (RR_Cuts.spawnStanding); delete it with RR.Cuts.delete(id).
--------------------------------------------------------------------------
local function siteBy(tag)
    local CS = RR.CabooseSpawn
    for _, s in ipairs((CS and CS.SLOTS) or {}) do
        for _, t in ipairs(s.sites) do if t.tag == tag then return t, s end end
    end
    return nil
end

local function debugOn()
    return RR.Debug and RR.Debug.isOn and RR.Debug.isOn()
end

function P.sites()
    local CS = RR.CabooseSpawn
    for _, s in ipairs((CS and CS.SLOTS) or {}) do
        for _, t in ipairs(s.sites) do
            print(string.format("  %-8s %-18s (%.2f, %.2f) on %s%s", s.id, t.tag, t.x, t.y, tostring(t.edge),
                t.tail and (" -- tail of " .. t.tail) or ""))
        end
    end
end

function P.go(tag)
    if not debugOn() then print("[Railroader] caboose probe: go() needs RR.Debug.set(true)"); return end
    local t = siteBy(tag)
    if not t then print("[Railroader] caboose probe: no site '" .. tostring(tag) .. "' -- see RR.CabooseProbe.sites()"); return end
    local p = getSpecificPlayer(0)
    -- beside the rails, across them from the caboose's side
    local nx, ny = -(t.hy or 0), (t.hx or 0)
    if p then pcall(function() p:teleportTo(t.x + nx * 4, t.y + ny * 4, 0) end) end
    print(string.format("[Railroader] caboose probe: teleported beside %s (%.1f, %.1f)", tag, t.x, t.y))
end

function P.place(tag)
    if not debugOn() then print("[Railroader] caboose probe: place() needs RR.Debug.set(true)"); return end
    local t = siteBy(tag)
    if not t then print("[Railroader] caboose probe: no site '" .. tostring(tag) .. "'"); return end
    if not (RR.Cuts and RR.Cuts.spawnStanding) then print("[Railroader] caboose probe: RR_Cuts not loaded (singleplayer only)"); return end
    local c, why = RR.Cuts.spawnStanding({ x = t.x, y = t.y, hx = t.hx, hy = t.hy, cars = { { kind = "car_cb" } } })
    if c then
        print(string.format("[Railroader] caboose probe: a caboose stands on %s -- cut %s (RR.Cuts.delete(%s) removes it)",
            tag, tostring(c.id), tostring(c.id)))
    else
        print("[Railroader] caboose probe: place failed -- " .. tostring(why))
    end
end

print("[Railroader] RR_CabooseProbe.lua: loaded OK (spike S-CB5 -- RR.CabooseProbe.report())")
return P
