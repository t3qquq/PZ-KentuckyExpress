--***********************************************************************
-- Railroader / RR_CabooseSpawnWork -- THE WORLD'S CABOOSES APPEAR: ONE DEFINITION, BOUND PER PROCESS
-- (Task 3.F phase 10c, 2026-10-16; moved to shared/ for phase 10d the same day -- RR_VanillaCarsWork's
-- shape: the work is written once and does nothing until a process binds W.io).
--   client/RR_CabooseSpawnClient   singleplayer
--   server/RR_ServerCabooseSpawn   a dedicated server (and the co-op host's own server process)
-- The rules are RR_CabooseSpawn (pure).
--
--   1. THE PLAN, once per world: the first pass a player exists and no RR_World.rrCbPlan is written.
--      An OLD save (CS.isLegacy) first reads which sites the players have seen off the META GRID
--      (RR_CabooseProbe.read, spike S-CB5 -- a server holds the same flags: IsoGridSquare:9350 and
--      IsoPlayer:2147 set them there) plus our own traces; a new world ignores openness.
--   2. APPEARANCE: a planned caboose that has not appeared (number 0) is stood on its site
--      (io.spawnStanding: a standing cut of one car) the first time a player comes within SPAWN_R
--      tiles, its ground is loaded, and no other unit stands ON the site (occupiedBy). Its K&L number is
--      written into the plan and onto the car (rrCarNum) at that moment.
--   3. THE STATE is rolled once from a seed kept on the car (rrCbSeed + rrCbSlot): frame, battery
--      and doors at once; water, cabinets, fridge, stove and floor as each container comes into being.
--      rrCbSeeded lists what is filled, so a reload never fills twice and an emptied cabinet is never
--      restocked.
--   4. A TAIL site couples to its vanilla cut (io.join) whenever both stand.
--   5. ZOMBIES: an abandoned caboose with zombies gets them at appearance (io.zombies -- singleplayer
--      on the cabin floor; a server at the feet of the end stairs, owner 2026-10-16: a zombie's height
--      crosses the wire as a whole level, so a server cannot stand one on a floor 0.46 up).
--
-- io (every field required unless marked):
--   blocked() -> true      this process must not run it
--   players() -> list      live players this process sees
--   spawnStanding(spec) -> rec | nil, why
--   saved(rec, u)          the unit's state changed: persist it (and tell the clients)
--   containerFor(u, part) -> ItemContainer | nil   part = cabinet1 / cabinet2 / fridge / stove
--   addWater(u, litres) -> true once the tank exists (litres may be 0)
--   holdContainers(rec, i, u) -> list | nil
--   addItem(cont, item, dress) -> item | nil   dress(it) BEFORE it is told to anyone
--   join(a, b) -> rec | nil    couple cut b behind cut a
--   cuts() -> list         the standing cuts this process holds (never a remote copy)
--   zombies(rec, u, n) -> made
--   cabooses(out) -> list  (optional; default: every caboose unit of RR_Body.records)
--
-- SAVE FORMATS: RR_World.rrCbPlan (RR_CabooseSpawn) · car animal rrCbSlot, rrCbSeed, rrCbSeeded,
-- rrCbTail, rrCarNum (RR_Consist).
--***********************************************************************

RR = RR or {}
local W = RR.CabooseSpawnWork or {}
RR.CabooseSpawnWork = W

W.enabled  = true
W.EVERY_MS = 1000
W.SPAWN_R  = 40      -- tiles from a player (the 800's approach trigger)
W.KIND     = "car_cb"
W.MD_SLOT, W.MD_SEED, W.MD_SEEDED, W.MD_TAIL = "rrCbSlot", "rrCbSeed", "rrCbSeeded", "rrCbTail"
W.PARTS = { "cabinet1", "cabinet2", "fridge", "stove", "floor", "water" }
W.LOCKER = { cabinet1 = "cabinetP", cabinet2 = "cabinetN", fridge = "fridge" }

W.counts = W.counts or { appeared = 0, waitedOccupied = 0, seeded = 0, items = 0, joined = 0, zombies = 0,
                         missingItems = 0 }
W.last = W.last or {}          -- tag -> why it is waiting (one line per change)
W.io = W.io or nil
W.who = W.who or "?"

local function CS() return RR.CabooseSpawn end
local function say(fmt, ...) print("[Railroader] caboose spawn: " .. string.format(fmt, ...)) end
W.say = say

function W.worldData()
    local wd
    pcall(function() wd = ModData.getOrCreate("RR_World") end)
    return wd
end

function W.worldHours()
    local h = 0
    pcall(function() h = getGameTime():getWorldAgeHours() end)
    return h
end

local function distTo(p, x, y)
    local d = 1e9
    pcall(function() d = math.sqrt((p:getX() - x) ^ 2 + (p:getY() - y) ^ 2) end)
    return d
end

local function rnd() return ZombRandFloat(0, 1) end

-- our own trace for a site (the probe's rule; one definition: RR_CabooseProbe)
local function ourTrace(slotId, tag, wd)
    if slotId == "home" then return wd.rrLocoSpawned == true end
    local site = (tag:find("valley") and "val_") or (tag:find("louisville") and "lou_") or nil
    return site ~= nil and tostring(wd.rrKitDone or ""):find(site, 1, true) ~= nil
end

local function md(u)
    local m
    if u and u.animal then pcall(function() m = u.animal:getModData() end) end
    return m
end
W.md = md

--------------------------------------------------------------------------
-- 1. THE PLAN
--------------------------------------------------------------------------
function W.makePlan(wd, ps)
    local cs = CS()
    local legacy = cs.isLegacy(wd[cs.MD_PLAN], wd.rrLocoSpawned, W.worldHours())
    local open, dist, lines = {}, {}, {}
    for _, s in ipairs(cs.SLOTS) do
        for _, t in ipairs(s.sites) do
            local d = 1e9
            for _, p in ipairs(ps) do d = math.min(d, distTo(p, t.x, t.y)) end
            dist[t.tag] = d
            if legacy then
                local rows = RR.CabooseProbe and RR.CabooseProbe.read and RR.CabooseProbe.read(t.x, t.y, cs.C.RADIUS)
                open[t.tag] = cs.siteOpen(rows or {}, ourTrace(s.id, t.tag, wd))
                lines[#lines + 1] = t.tag .. (open[t.tag] and "=seen" or "=unseen")
            end
        end
    end
    local plan, why = cs.roll(rnd, { legacy = legacy, open = open, dist = dist })
    wd[cs.MD_PLAN] = cs.encode(plan)
    say("plan rolled (%s, %s, %s): %s%s", W.who, legacy and "an old save" or "a new world", why, wd[cs.MD_PLAN],
        legacy and ("  [" .. table.concat(lines, " ") .. "]") or "")
    return plan
end

--------------------------------------------------------------------------
-- 2. APPEARANCE
--------------------------------------------------------------------------
-- occupied(t): a unit stands ON the site -- on its track (across < CLEAR_ACROSS) and overlapping the
-- caboose (along < CLEAR_ALONG). NOT a radius (owner, on the server 2026-10-16: Irvington's caboose
-- stands BESIDE its cut on the parallel stub, ~7 tiles across, and the converted cut's cars kept a
-- 13-tile radius "occupied" for good; a tail site's own cut stands one coupled pitch, 12.83, along).
W.CLEAR_ACROSS = 2.0     -- tiles across the site's heading
W.CLEAR_ALONG  = 11.0    -- tiles along it: under the 12.83 pitch of a car coupled to it
local recs = {}
function W.occupiedBy(t, x, y)
    local hx, hy = tonumber(t.hx) or 1, tonumber(t.hy) or 0
    local l = math.sqrt(hx * hx + hy * hy)
    if l < 1e-9 then hx, hy, l = 1, 0, 1 end
    hx, hy = hx / l, hy / l
    local dx, dy = x - t.x, y - t.y
    local along, across = dx * hx + dy * hy, dx * hy - dy * hx
    return math.abs(across) < W.CLEAR_ACROSS and math.abs(along) < W.CLEAR_ALONG
end
local function occupied(t)
    if not (RR.Body and RR.Body.records) then return false end
    RR.Body.records(recs)
    for _, rec in ipairs(recs) do
        for _, u in ipairs(rec.units or {}) do
            local p = u.rigid or u.pose or (rec.lastPose)
            if p and p.x and W.occupiedBy(t, p.x, p.y) then return true end
        end
    end
    return false
end

local function waitWhy(tag, why)
    if W.last[tag] ~= why then
        W.last[tag] = why
        if why then say("%s waits: %s", tag, why) end
    end
end

function W.appear(plan, i, wd)
    local cs = CS()
    local io = W.io
    local e = plan[i]
    local t = cs.site(e.slot, e.site)
    local liv = cs.livery(plan, i)   -- its colour, with its number painted on (owner 2026-10-16)
    local c, why = io.spawnStanding({ x = t.x, y = t.y, hx = t.hx, hy = t.hy,
                                      cars = { { kind = W.KIND, skin = liv and liv.skin } } })
    if not c then waitWhy(e.site, "could not stand it -- " .. tostring(why)); return false end
    local u = c.units[1]
    local num = cs.numberFor(plan, i)
    e.number = num
    wd[cs.MD_PLAN] = cs.encode(plan)
    local seed = ZombRand(1, 2000000000)
    local st = cs.rolled(e.slot, seed)
    u.number = num
    u.condition = st.frame
    if st.doorOpen and RR.CarDoor and RR.CarDoor.restore then RR.CarDoor.restore(u, -1, 1) end
    local m = md(u)
    if m then
        m[W.MD_SLOT], m[W.MD_SEED], m[W.MD_SEEDED] = e.slot, seed, ""
        if t.tail then m[W.MD_TAIL] = t.tail end
        if RR.CaboosePower and RR.CaboosePower.MD_CHARGE then
            m[RR.CaboosePower.MD_CHARGE] = st.battery
            m[RR.CaboosePower.MD_AT] = W.worldHours()
        end
    end
    io.saved(c, u)
    local z = (st.zombies or 0) > 0 and (io.zombies(c, u, st.zombies) or 0) or 0
    W.counts.zombies = W.counts.zombies + z
    W.counts.appeared = W.counts.appeared + 1
    waitWhy(e.site, nil)
    say("KL %d appeared at %s (%s): frame %.2f, water %d L, battery %.0f%%, stove wood %d%s%s%s",
        num, e.site, e.slot, st.frame, st.water, st.battery * 100, st.stoveWood,
        st.ransacked and ", RANSACKED (door open)" or "", z > 0 and (", " .. z .. " zombie(s)") or "",
        t.tail and (", to couple to " .. t.tail) or "")
    return true
end

-- stairSpots(rec, u, n, pad) -> { {x, y, z} ... }: the ground at the feet of the end stairs, one per
-- stair (n of the four, diagonal pairs first), just past the hull clamp (half width + pad) so the clamp
-- does not shove the zombie -- RR_EndBoard.groundSpot, the rule phase 8 lays a corpse by. Where a
-- server stands an abandoned caboose's zombies (10d).
function W.stairSpots(rec, u, n, pad)
    local bp = RR.Body and RR.Body.trainPose and RR.Body.trainPose(rec, 1)
    local g = RR.CarInterior and RR.CarInterior.geom and RR.CarInterior.geom(u.kind)
    if not (bp and g and RR.EndBoard and RR.EndBoard.groundSpot) then return {} end
    if RR.CarInterior.isEnd and not RR.CarInterior.isEnd(g) then return {} end     -- no end stairs (a boxcar)
    local pose = (RR.CarDoor and RR.CarDoor.drawnPose and RR.CarDoor.drawnPose(bp, u.f == true, {})) or bp
    local hw = ((RR.Consist and RR.Consist.halfWidth and RR.Consist.halfWidth(u, 1.5)) or 1.5) + (pad or 0)
    local out = {}
    local corners = { { 1, 1 }, { -1, -1 }, { 1, -1 }, { -1, 1 } }
    for k = 1, math.min(n or 0, #corners) do
        local su, sw = RR.EndBoard.groundSpot(g, corners[k][1], corners[k][2], hw)
        local x, y = RR.CarInterior.toWorld(pose, su, sw)
        out[#out + 1] = { x = x, y = y, z = math.floor((pose.z or 0) + 0.001), u = su, w = sw }
    end
    return out
end

--------------------------------------------------------------------------
-- 3. FILLING (per container, as each comes into being)
--------------------------------------------------------------------------
-- dress(it, entry): rotten (vanilla's recipe: past its off-age) / empty
function W.dress(it, entry)
    if entry.rot then
        pcall(function() it:setAge(it:getOffAgeMax() + 3 + ZombRand(0, 10)) end)
    end
    if entry.empty then pcall(function() it:setUsedDelta(0.0) end) end
end

local function make(cont, entry)
    local made = 0
    for _ = 1, entry.n or 1 do
        -- the item is DRESSED before anyone is told of it: a server's add packet carries the whole item,
        -- while ItemStats carries no food age at all (ItemStatsPacket.write) -- told first and aged
        -- after, the cheese reached the clients fresh (owner, on the server 2026-10-16)
        local it = W.io.addItem(cont, entry.item, function(x) W.dress(x, entry) end)
        if it then
            made = made + 1
        else
            W.counts.missingItems = W.counts.missingItems + 1
            say("could not make %s -- is the item in this build?", tostring(entry.item))
        end
    end
    W.counts.items = W.counts.items + made
    return made
end

local function seededSet(m)
    local set = {}
    for k in string.gmatch(tostring(m[W.MD_SEEDED] or ""), "[^,]+") do set[k] = true end
    return set
end

function W.fill(c)
    local io = W.io
    local u = c.u
    local m = md(u)
    if not (m and m[W.MD_SEED]) then return end
    local done = seededSet(m)
    if done.all then return end
    local st, loot = CS().rolled(m[W.MD_SLOT], m[W.MD_SEED])
    if not st then return end
    local changed = false
    for _, part in ipairs(W.PARTS) do
        if not done[part] then
            local ok = false
            if part == "water" then
                ok = io.addWater(u, st.water or 0) == true
            elseif part == "floor" then
                local secs = io.holdContainers(c.rec, c.i, u)
                if secs and secs[1] then
                    for k, entry in ipairs(loot.floor) do make(secs[((k - 1) % #secs) + 1], entry) end
                    ok = true
                end
            else
                local cont = io.containerFor(u, part)
                if cont then
                    for _, entry in ipairs(loot[part]) do make(cont, entry) end
                    ok = true
                end
            end
            if ok then done[part] = true; changed = true end
        end
    end
    if changed then
        local all, list = true, {}
        for _, part in ipairs(W.PARTS) do
            if done[part] then list[#list + 1] = part else all = false end
        end
        m[W.MD_SEEDED] = all and "all" or table.concat(list, ",")
        if all then
            W.counts.seeded = W.counts.seeded + 1
            say("caboose %s filled (%s)", tostring(u.id), tostring(m[W.MD_SLOT]))
        end
    end
end

--------------------------------------------------------------------------
-- 4. THE TAIL
--------------------------------------------------------------------------
function W.couple(c)
    local m = md(c.u)
    local tail = m and m[W.MD_TAIL]
    if not tail then return end
    local cab = c.rec
    if not cab.isCut or #cab.units ~= 1 then m[W.MD_TAIL] = nil; return end   -- already part of something
    for _, other in ipairs(W.io.cuts() or {}) do
        if other ~= cab and other.isCut and not other.remote then
            local r = W.io.join(other, cab) or W.io.join(cab, other)
            if r then
                m[W.MD_TAIL] = nil
                W.counts.joined = W.counts.joined + 1
                say("caboose %s coupled to the cut it stands behind (%s)", tostring(c.u.id), tail)
                return
            end
        end
    end
end

--------------------------------------------------------------------------
-- cabooses(out) -> { rec, i, u } for every caboose unit with a body in this process
--------------------------------------------------------------------------
local brecs = {}
function W.cabooses(out)
    out = out or {}
    if W.io and W.io.cabooses then return W.io.cabooses(out) end      -- (optional) a binding's own list
    for k = #out, 1, -1 do out[k] = nil end
    if not (RR.Body and RR.Body.records and RR.CabooseFix and RR.CabooseFix.has) then return out end
    RR.Body.records(brecs)
    for _, rec in ipairs(brecs) do
        for i, u in ipairs(rec.units or {}) do
            if u.id ~= nil and u.kind and u.animal and RR.CabooseFix.has(u.kind) then
                out[#out + 1] = { rec = rec, i = i, u = u }
            end
        end
    end
    return out
end

--------------------------------------------------------------------------
-- THE TICK
--------------------------------------------------------------------------
local nextAt, cabs = 0, {}
function W.tick()
    local io = W.io
    if not (W.enabled and io) or io.blocked() then return end
    local now = getTimestampMs()
    if now < nextAt then return end
    nextAt = now + W.EVERY_MS
    local cs = CS()
    if not (cs and RR.Consist and RR.Consist.KINDS and RR.Consist.KINDS[W.KIND]) then return end
    local wd = W.worldData()
    local ps = io.players()
    if not (wd and ps and #ps > 0) then return end
    local plan = (wd[cs.MD_PLAN] and wd[cs.MD_PLAN] ~= "") and cs.decode(wd[cs.MD_PLAN]) or W.makePlan(wd, ps)
    for i, e in ipairs(plan) do
        if (e.number or 0) == 0 then
            local t = cs.site(e.slot, e.site)
            local near = 1e9
            for _, p in ipairs(ps) do near = math.min(near, distTo(p, t.x, t.y)) end
            if near <= W.SPAWN_R then
                local sq = nil
                pcall(function() sq = getCell():getGridSquare(math.floor(t.x), math.floor(t.y), 0) end)
                if not sq then waitWhy(e.site, "its ground is not loaded")
                elseif occupied(t) then
                    if W.last[e.site] ~= "a unit stands there" then W.counts.waitedOccupied = W.counts.waitedOccupied + 1 end
                    waitWhy(e.site, "a unit stands there")
                else
                    W.appear(plan, i, wd)
                end
            end
        end
    end
    for _, c in ipairs(W.cabooses(cabs)) do
        W.fill(c)
        W.couple(c)
    end
end

--------------------------------------------------------------------------
-- REPORT / DEBUG
--------------------------------------------------------------------------
function W.reportLines(out)
    out = out or {}
    local cs = CS()
    local wd = W.worldData()
    local io = W.io
    out[#out + 1] = string.format("caboose spawn (phase 10, %s): enabled=%s mode=%s plan=%s", W.who,
        tostring(W.enabled), (not io and "NOT BOUND") or (io.blocked() and "STANDS DOWN") or "runs here",
        tostring(wd and wd[cs.MD_PLAN]))
    if wd and wd[cs.MD_PLAN] then
        for _, e in ipairs(cs.decode(wd[cs.MD_PLAN])) do
            out[#out + 1] = string.format("  %-8s %-18s %s%s", e.slot, e.site,
                (e.number or 0) > 0 and ("appeared as KL " .. e.number) or "not yet appeared",
                W.last[e.site] and (" -- waits: " .. W.last[e.site]) or "")
        end
    end
    for _, c in ipairs(W.cabooses({})) do
        local m = md(c.u) or {}
        out[#out + 1] = string.format("  caboose %s: KL %s, slot %s, filled: %s%s", tostring(c.u.id),
            tostring(c.u.number), tostring(m[W.MD_SLOT]), tostring(m[W.MD_SEEDED] or "(not a spawned one)"),
            m[W.MD_TAIL] and (", still to couple to " .. m[W.MD_TAIL]) or "")
    end
    local k = W.counts
    out[#out + 1] = string.format("  appeared %d, filled %d, items made %d (missing %d), coupled %d, zombies %d, waited (occupied) %d",
        k.appeared, k.seeded, k.items, k.missingItems, k.joined, k.zombies, k.waitedOccupied)
    return out
end

function W.report()
    for _, l in ipairs(W.reportLines({})) do print("[Railroader] " .. l) end
end

-- forgetPlan(): drop the plan (the next pass rolls a new one; cabooses already standing stay)
function W.forgetPlan()
    local wd = W.worldData()
    if wd then wd[CS().MD_PLAN] = nil end
    W.last = {}
    print("[Railroader] caboose spawn: plan dropped -- the next pass rolls a new one")
end

-- bind(io, who): a process hands its half in (one binding per process)
function W.bind(io, who)
    W.io, W.who = io, who or "?"
end

print("[Railroader] RR_CabooseSpawnWork.lua: loaded OK (phase 10 -- one definition, bound per process)")
return W
