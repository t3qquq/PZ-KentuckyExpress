-- RR_Near.lua -- IS ANY OF OUR RAILWAY NEAR A LOCAL PLAYER? Asked once a frame, answered for every
-- per-frame handler of the client (players' reports, 2026-11-04: "this mod needs a cleaner code, it
-- takes almost 20% of the frame rate", "it passively causes lag even when I'm not near the railroader").
--
-- THE MEASUREMENT THAT NAMED IT. The singleplayer profile of 2026-11-04 (Zomboid/Lua/RR_prof.txt), in a
-- world with NO train and NO car anywhere -- "animals in the cell 0, ours 0" -- still put ~1.5 ms of OUR
-- Lua into every frame: some forty OnTick / OnTickEvenPaused / OnPlayerUpdate handlers, each asking
-- getPlayer(), its coordinates, the record lists and a clock before finding nothing to do. That is ~9 % of
-- a 60 fps frame and ~20 % of a 144 fps one, paid everywhere on the map for work that only ever exists
-- beside a train. Nothing was wrong with any one handler; it was the long tail.
--
-- THE RULE. Everything those handlers act on is a RECORD -- a train or a standing cut (RR_Body.records:
-- RR.TrainEntity.active and RR.Cuts.active, the same lists in singleplayer and on a connected client) --
-- or the player attached to one (seated, on a car's deck, walking on her). So the question is asked ONCE:
--   * no record at all                                   -> idle
--   * every record further than its reach + R from every local player, and nobody aboard -> idle
--   * otherwise                                          -> near
-- R is generous on purpose (120 tiles past the train's own reach): the cell a client streams is ~+-60
-- tiles round the player, our loudest layer carries ~85, and a follower in edge mode (RR_Hold.followTile)
-- stands at most ~50 from its car. Past that a record has nothing in the loaded world to act on.
--
-- FAIL OPEN, ALWAYS. A consumer reads `RR.Near` at call time; without this file (a test harness), with the
-- knob off, with RR_Body missing, or for a record whose pose is unknown, the answer is NEAR -- i.e. the old
-- behaviour, never a skipped duty. A record added in the middle of a frame (a re-adoption) is answered
-- near until the next frame measures it.
--
--   RR.Near.idle()      -> true when nothing of ours is near any local player (the gate)
--   RR.Near.any()       -> not idle
--   RR.Near.rec(rec)    -> this record is near a local player (per-record gate, e.g. a far standing train)
--   RR.Near.enabled     -> live knob; false = everything is "near" (the old cost, for an A/B)
--   RR.Near.R           -> live knob, tiles past a record's reach
--   RR.Near.report()    -> the verdict, the records, how many frames were idle
RR = RR or {}
local Near = RR.Near or {}
RR.Near = Near

Near.enabled = (Near.enabled ~= false)
Near.R = Near.R or 120
Near.UNIT_REACH = Near.UNIT_REACH or 12      -- tiles: a unit's half length, rounded up (loco 9, car <= 7)
Near.frame = Near.frame or 0
Near.stats = Near.stats or { frames = 0, idle = 0, near = 0, computes = 0 }

local st = { on = true, n = 0, near = 0, gap = math.huge, players = 0, at = -1 }
Near.state = st
local recs = {}
local pxs, pys = {}, {}

-- the local players' positions this frame -> count (pxs/pys reused)
local function readPlayers()
    local n = 0
    local count = 1
    if getNumActivePlayers then
        local ok, c = pcall(getNumActivePlayers)
        if ok and type(c) == "number" then count = c end
    end
    if getSpecificPlayer then
        for i = 0, count - 1 do
            local ok, p = pcall(getSpecificPlayer, i)
            if ok and p then
                local okX, x = pcall(p.getX, p)
                local okY, y = pcall(p.getY, p)
                if okX and okY and type(x) == "number" and type(y) == "number" then
                    n = n + 1
                    pxs[n], pys[n] = x, y
                end
            end
        end
    end
    if n == 0 and getPlayer then
        local ok, p = pcall(getPlayer)
        if ok and p then
            local okX, x = pcall(p.getX, p)
            local okY, y = pcall(p.getY, p)
            if okX and okY and type(x) == "number" and type(y) == "number" then
                n = 1
                pxs[1], pys[1] = x, y
            end
        end
    end
    return n
end

-- the head pose of a record, whichever process filled it (singleplayer lastPose, a client's renderPose)
local function poseOf(rec)
    local p = rec.lastPose or rec.renderPose or rec.pose
    if p then return p end
    local B = RR.Body
    if B and B.trainPose then
        local ok, q = pcall(B.trainPose, rec, nil)
        if ok then return q end
    end
    return nil
end

-- reach(rec): how far from its head pose the record's bodies run -- every unit's offset plus a unit's
-- half length. Cached on the record by its unit count (offsets only change with the composition).
-- Deliberately NOT RR_Body.trainReach: that one caches a gauge measured at the head's render SIZE, and a
-- first call from here (with no size) would cache the wrong one for every sweep after it.
function Near.reach(rec)
    local units = rec.units
    local n = units and #units or 0
    if rec._nearN == n and rec._nearReach then return rec._nearReach end
    local far = 0
    for i = 1, n do
        local o = math.abs(tonumber(units[i].offset) or 0)
        if o > far then far = o end
    end
    rec._nearN, rec._nearReach = n, far + Near.UNIT_REACH
    return rec._nearReach
end

-- attached(): the local player is on a record -- seated in a cab, on a car's deck, on her walkway. Each of
-- those is near by definition; said explicitly so a stale pose can never make it idle.
local function attached()
    if RR.Ride and RR.Ride.current then return true end
    local Cl = RR.CarInteriorClient
    if Cl and (Cl.cur or Cl.climb) then return true end
    local W = RR.LocoWalkClient
    if W and W.cur then return true end
    return false
end

function Near.compute()
    st.at = Near.frame
    Near.stats.computes = Near.stats.computes + 1
    local B = RR.Body
    if not (B and B.records) then st.on = true; st.n = -1; return end
    B.records(recs)
    local n = #recs
    st.n, st.near, st.gap = n, 0, math.huge
    if n == 0 then
        st.on = attached()
        st.players = 0
        return
    end
    local np = readPlayers()
    st.players = np
    local R = Near.R or 120
    local frame = Near.frame
    for i = 1, n do
        local rec = recs[i]
        local p = poseOf(rec)
        local near = true
        if p and np > 0 and type(p.x) == "number" and type(p.y) == "number" then
            local reach = Near.reach(rec)
            local best = math.huge
            for k = 1, np do
                local dx, dy = pxs[k] - p.x, pys[k] - p.y
                local d2 = dx * dx + dy * dy
                if d2 < best then best = d2 end
            end
            local gap = math.sqrt(best) - reach
            if gap < st.gap then st.gap = gap end
            near = gap <= R
        end
        rec._nearF, rec._near = frame, near
        if near then st.near = st.near + 1 end
    end
    st.on = (st.near > 0) or attached()
end

local function fresh()
    if st.at ~= Near.frame then Near.compute() end
end

-- idle(): nothing of ours near any local player. The gate every per-frame handler opens on.
function Near.idle()
    if not Near.enabled then return false end
    fresh()
    return not st.on
end

function Near.any() return not Near.idle() end

-- rec(rec): this record is near a local player this frame (unknown -> near)
function Near.rec(rec)
    if not (Near.enabled and rec) then return true end
    fresh()
    if rec._nearF ~= st.at then return true end
    return rec._near ~= false
end

function Near.onFrame()
    Near.frame = Near.frame + 1
    local s = Near.stats
    s.frames = s.frames + 1
    if st.at == Near.frame - 1 then
        if st.on then s.near = s.near + 1 else s.idle = s.idle + 1 end
    end
end

function Near.report()
    fresh()
    local s = Near.stats
    print(string.format("[Railroader] near: %s, R=%d tiles past a record's reach; records %d, near %d, players %d,"
        .. " nearest gap %s -> %s",
        Near.enabled and "ON" or "OFF (every handler runs as if a train were beside you)",
        Near.R or 0, st.n, st.near, st.players,
        (st.gap < math.huge) and string.format("%.0f tiles", st.gap) or "none",
        st.on and "NEAR (the per-frame handlers run)" or "IDLE (the per-frame handlers stand down)"))
    print(string.format("  frames %d: idle %d, near %d (measured %d)", s.frames, s.idle, s.near, s.computes))
end

if Events then
    if Events.OnTickEvenPaused then Events.OnTickEvenPaused.Add(Near.onFrame)
    elseif Events.OnTick then Events.OnTick.Add(Near.onFrame) end
end

print("[Railroader] RR_Near.lua: loaded OK (one 'is a train near?' a frame for every per-frame handler)")
return Near
