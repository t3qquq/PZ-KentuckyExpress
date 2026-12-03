--***********************************************************************
-- Railroader / RR_HeatPin  -- heat sources that stand on the squares the engine attributes to a
-- character, every frame (Task 3.F phase 7; and the loco cab on a dedicated server)
--
-- RR_CabClimate's mechanism (Task 1.P, and its two lessons of 2026-08-12) made generic and shared,
-- for every process that needs it:
--   * a heat source is a POSITION as much as a temperature -- IsoCell's radius test is a hard gate
--     (IsoCell.java:4465), so anything that follows a moving man follows him EVERY frame;
--   * the engine reads a character's air from his `square` field, which lags the committed position
--     by a frame or two -- so a source goes on EVERY square that can be his: his own tile (floor of
--     getX/Y/Z), getCurrentSquare() and getSquare(), deduped, at most three, none further than SNAP
--     from his own tile.
-- A pin set is one owner's sources (pinSet()); each key (a character, a record) holds up to three
-- tiles at one temperature. want() is called every frame for every key that wants warmth; endFrame()
-- drops every key not wanted this frame, so nothing warm is left behind on the track.
--
-- THE SERVER IS DIFFERENT, AND THE ENGINE SAYS HOW. IsoCell.updateHeatSources (:4403) culls a source
-- that leaves the loaded chunk map -- on a client only (`if (!GameServer.server)`); and
-- IsoHeatSource.isInBounds() reads the cell's per-PLAYER chunk maps, which on a dedicated server
-- describe nobody. So the "our handle was culled, rebuild" check (RR_CabClimate's) runs on a client
-- only; on a server it would answer false for ever and rebuild every source every frame.
--
-- WHY A SERVER NEEDS THIS AT ALL (found 2026-10-13 while answering the phase-7 spike): on a connected
-- client BodyDamage.Update returns at once (BodyDamage.java:2120) -- the thermoregulator and the
-- wetness are the SERVER's -- while the WINDCHILL moodle is computed on the client
-- (Moodle.java:521 -> Temperature.getWindChillAmountForPlayer). A heat source is an in-memory list on
-- one process's cell, never sent. So a source on the client alone takes the wind moodle away and
-- leaves the body to freeze on the server; the body needs one in the server's cell.
--
-- Engine calls through pcall(f, args) on named functions, no per-frame closures (the v1.0.1 rule).
--***********************************************************************

RR = RR or {}
local HP = {}
RR.HeatPin = HP

HP.SNAP   = 3       -- tiles: a square further than this from his own tile is not believed
HP.RADIUS = 2       -- tiles: RR_Cab.C.SRC_RADIUS's number (his tile and one square of spill)
HP.CHECK_EVERY = 30 -- frames between the client-side "is our handle still registered" checks

local function isServerProc() return isServer ~= nil and isServer() and not (isClient and isClient()) end

-- tilesOf(chr, W) -> n: his tiles into the flat W (x,y,z per slot), stable order, deduped, snapped
local function addTile(W, n, x, y, z, sx, sy, sz)
    if x == nil then return n end
    if sx ~= nil then
        if z ~= sz then return n end
        if math.abs(x - sx) > HP.SNAP or math.abs(y - sy) > HP.SNAP then return n end
    end
    for i = 1, n do
        local o = (i - 1) * 3
        if W[o + 1] == x and W[o + 2] == y and W[o + 3] == z then return n end
    end
    if n >= 3 then return n end
    n = n + 1
    local o = (n - 1) * 3
    W[o + 1], W[o + 2], W[o + 3] = x, y, z
    return n
end
HP.addTile = addTile

local function readSquares(chr)
    local a, b = chr:getCurrentSquare(), chr:getSquare()
    local ax, ay, az, bx, by, bz
    if a then ax, ay, az = a:getX(), a:getY(), a:getZ() end
    if b then bx, by, bz = b:getX(), b:getY(), b:getZ() end
    return chr:getX(), chr:getY(), chr:getZ(), ax, ay, az, bx, by, bz
end
function HP.tilesOf(chr, W)
    local ok, px, py, pz, ax, ay, az, bx, by, bz = pcall(readSquares, chr)
    if not ok or px == nil then return 0 end
    local sx, sy, sz = math.floor(px), math.floor(py), math.floor(pz or 0)
    local n = addTile(W, 0, sx, sy, sz)
    n = addTile(W, n, ax, ay, az, sx, sy, sz)
    n = addTile(W, n, bx, by, bz, sx, sy, sz)
    return n
end

-- engine calls ---------------------------------------------------------------------------------
local newSrc
local function cellAdd(x, y, z, r, temp)
    newSrc = IsoHeatSource.new(x, y, z, r, temp)
    getCell():addHeatSource(newSrc)
end
local function cellRemove(src) local cell = getCell(); if cell then cell:removeHeatSource(src) end end
local function srcInBounds(src) return src:isInBounds() end
local function srcSetTemp(src, t) src:setTemperature(t) end
HP._engine = { add = cellAdd, remove = cellRemove, inBounds = srcInBounds, setTemp = srcSetTemp }

-- a pin set ------------------------------------------------------------------------------------
local Set = {}
Set.__index = Set

function HP.pinSet(name)
    return setmetatable({ name = name or "?", entries = {}, frame = 0,
                          counts = { built = 0, removed = 0, retemp = 0, failed = 0, culled = 0 },
                          W = { 0,0,0, 0,0,0, 0,0,0 } }, Set)
end

local function removeEntry(set, e)
    if e and e.src then
        if pcall(HP._engine.remove, e.src) then set.counts.removed = set.counts.removed + 1 end
    end
end

function Set:drop(key)
    local h = self.entries[key]
    if not h then return end
    for i = 1, h.n or 0 do removeEntry(self, h[i]) end
    self.entries[key] = nil
end

-- want(key, temp, n): this key wants sources at the n tiles in self.W, at integer temperature temp
function Set:want(key, temp, n)
    local W = self.W
    local h = self.entries[key]
    if not h then h = { n = 0 }; self.entries[key] = h end
    h.frame = self.frame
    -- client only: a culled handle means the whole set is (they are within SNAP of each other)
    if not isServerProc() and (self.frame % HP.CHECK_EVERY) == 0 then
        for i = 1, h.n or 0 do
            local ok, inb = pcall(HP._engine.inBounds, h[i] and h[i].src)
            if not ok or inb == false then
                self.counts.culled = self.counts.culled + 1
                for k = 1, h.n do removeEntry(self, h[k]); h[k] = nil end
                h.n = 0
                break
            end
        end
    end
    local had = h.n or 0
    for i = 1, n do
        local o = (i - 1) * 3
        local x, y, z = W[o + 1], W[o + 2], W[o + 3]
        local e = h[i]
        if e and e.x == x and e.y == y and e.z == z then
            if e.temp ~= temp and pcall(HP._engine.setTemp, e.src, temp) then
                e.temp = temp
                self.counts.retemp = self.counts.retemp + 1
            end
        else
            removeEntry(self, e)
            newSrc = nil
            local ok, err = pcall(HP._engine.add, x, y, z, HP.RADIUS, temp)
            if ok and newSrc then
                h[i] = { src = newSrc, x = x, y = y, z = z, temp = temp }
                self.counts.built = self.counts.built + 1
            else
                h[i] = nil
                self.counts.failed = self.counts.failed + 1
                if not self.failSaid then
                    self.failSaid = true
                    print("[Railroader] RR_HeatPin(" .. self.name .. "): a heat source FAILED to register -- "
                          .. tostring(err))
                end
                n = i - 1
                break
            end
        end
    end
    for i = had, n + 1, -1 do removeEntry(self, h[i]); h[i] = nil end
    h.n = n
end

-- beginFrame(): once per engine frame, before the wants
function Set:beginFrame() self.frame = self.frame + 1 end

-- endFrame(): every key not wanted this frame loses its sources
function Set:endFrame()
    local f = self.frame
    for key, h in pairs(self.entries) do
        if h.frame ~= f then self:drop(key) end
    end
end

function Set:clear()
    for key in pairs(self.entries) do self:drop(key) end
end

-- held() -> keys, sources: what is standing on the world right now
function Set:held()
    local keys, n = 0, 0
    for _, h in pairs(self.entries) do keys = keys + 1; n = n + (h.n or 0) end
    return keys, n
end

function Set:line()
    local keys, n = self:held()
    local c = self.counts
    return string.format("%s: %d key(s), %d source(s) on the world; built %d removed %d re-temp %d failed %d culled %d",
        self.name, keys, n, c.built, c.removed, c.retemp, c.failed, c.culled)
end

return HP
