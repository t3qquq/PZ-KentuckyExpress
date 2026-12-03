--***********************************************************************
-- Railroader / RR_Hold -- A BOXCAR'S HOLD: how big it is, where its sections stand, when
-- it is open, and which sections a man can reach from where he stands.
--
-- PURE. No engine call anywhere in this file (hard rule 3); the adapter is
-- client/Railroader/RR_CarHold.lua. Decisions are the owner's, 2026-09-24, recorded in
-- docs/ROLLING_STOCK_DESIGN.md §4.3a:
--
--   * 1000 units a car. The 40-ft AAR prototype holds ~105 m3 / 40-50 t; on vanilla's own
--     scale (the step van, 160 units for ~15 m3) that is ~1100 by volume, and 1000 is the
--     ceiling the engine itself gives a VEHICLE container (ItemContainer.getCapacity).
--   * TEN SECTIONS OF 100, because a container on an IsoObject is clamped at 100
--     (getCapacity). One section per tile along the car's axis, so a man walking the deck
--     sees the two or three beside him, not a list of a thousand.
--   * ONLY WHILE THE CAR STANDS. A derailed car stands too (its sections follow the frozen
--     wreck pose the adapter hands in).
--   * REACHED FROM INSIDE ALWAYS, and FROM A DOORWAY only while the door on THAT side is
--     open. Never through the plating.
--   * The cargo does not weigh anything in the train's mass (for now).
--
-- THE FRAME is RR_CarInterior's: u along the car's drawn facing, w across it (side = sign w).
-- A kind has a hold when RR_Consist.KINDS[kind].hold is a table; its `sections` and
-- `capacity` default to C.SECTIONS / C.CAPACITY.
--***********************************************************************

RR = RR or {}
local Hold = {}
RR.Hold = Hold

Hold.C = {
    SECTIONS   = 10,
    CAPACITY   = 100,       -- the engine's clamp for a container on an IsoObject
    TYPE       = "rrhold",  -- ItemContainer type: SAVED as a raw string, never rename it
    DEPLOY_R   = 15,        -- tiles: a standing car opens its hold when a man is this close
    STOW_R     = 20,        -- ... and closes it again past this (hysteresis: no flicker)
    REACH_IN   = 1.6,       -- inside: sections whose centre is within this along the car
    DOOR_REACH = 1.30,      -- outside: how far off the wall line he may stand at a doorway
    DOOR_IN    = 0.15,      -- ... and how far INSIDE the line still counts as the doorway
    DOOR_SLACK = 0.35,      -- along the car: how far past the jamb still counts as the doorway
    DOOR_EXTRA = 0.50,      -- from a doorway: sections within the doorway's half-width + this
    FOLLOW_SLACK = 4,       -- tiles the anchor may lag the car's centre before it is carried on
                            -- (an AddTileObject per carry: fewer carries, cheaper run)
    -- ON A SERVER (step 5b, 2026-09-27, ROLLING_STOCK_DESIGN part XII, decision 12.4.2):
    SETTLE     = 1.0,       -- s: a car must stand this long before a server lays its hold out
    LEASH      = 30,        -- tiles: a server carries a closed hold's anchor on only past this --
                            -- every carry sends the whole cargo to every client (the cab locker's
                            -- LEASH, for the same reason)
    DUMP_OUT   = 1.5,       -- tiles outside the wall line where a deleted car's cargo is put down
}

-- spec(kind) -> { sections, capacity } or nil (the kind has no hold)
function Hold.spec(kind)
    local K = RR.Consist and RR.Consist.KINDS and RR.Consist.KINDS[kind or ""]
    local h = K and K.hold
    if type(h) ~= "table" then return nil end
    local n = math.floor(tonumber(h.sections) or Hold.C.SECTIONS)
    local cap = math.floor(tonumber(h.capacity) or Hold.C.CAPACITY)
    if n < 1 then return nil end
    return { sections = n, capacity = cap }
end

-- sectionU(g, n, i) -> u of section i (1..n), evenly spread over the deck's length
function Hold.sectionU(g, n, i)
    local L = 2 * g.halfLen
    return -g.halfLen + (i - 0.5) * (L / n)
end

-- wantOpen(standing, dist, open) -> should the hold be open now?
--   open while the car stands and a man is near; the two radii make a band so a man on the
--   boundary does not open and close it every tick.
function Hold.wantOpen(standing, dist, open)
    if not standing or dist == nil then return false end
    if open then return dist <= Hold.C.STOW_R end
    return dist <= Hold.C.DEPLOY_R
end

-- doorwayAt(g, lu, lw) -> side, doorway   (nil when he is not standing in a doorway)
--   Outside the wall line up to DOOR_REACH, or a hair inside it (DOOR_IN), and along the car
--   within a doorway's span plus DOOR_SLACK.
function Hold.doorwayAt(g, lu, lw)
    local aw = math.abs(lw)
    local C = Hold.C
    if aw < g.halfWid - C.DOOR_IN or aw > g.halfWid + C.DOOR_REACH then return nil end
    for _, d in ipairs(g.doors or {}) do
        if math.abs(lu - (d.c or 0)) <= (d.half or 0) + C.DOOR_SLACK then
            return (lw < 0) and -1 or 1, d
        end
    end
    return nil
end

-- reach(g, n, lu, lw, inside, doorOpen, out) -> out = list of section indices he can reach
--   inside   -- he is on this car's deck (the adapter knows; RR_CarInteriorClient.cur)
--   doorOpen -- function(side) -> true when the door on that side is open
--   Inside: the sections beside him along the car. Outside: only from a doorway whose door
--   is open, the sections that doorway looks onto. Anywhere else: none.
-- inCabin(g, lu, lw) -> an end-door car: is the point in its cabin or inside an end doorway (the end
-- wall's thickness, |w| under the doorway's half)? RR_CarInterior.viewOpen with no hysteresis.
function Hold.inCabin(g, lu, lw)
    local au, aw = math.abs(lu or 0), math.abs(lw or 0)
    if au <= (g.halfLen or 0) and aw <= (g.halfWid or 0) then return true end
    local h = (g.endDoors and g.endDoors.half) or 0
    return au <= (g.wallOut or g.halfLen or 0) and aw < h
end

function Hold.reach(g, n, lu, lw, inside, doorOpen, out)
    out = out or {}
    for k = #out, 1, -1 do out[k] = nil end
    if not g or n < 1 then return out end
    if inside then
        -- AN END-DOOR CAR (the caboose, Task 3.F phase 4): its two-section floor is reached from
        -- anywhere in the cabin, whatever section he stands over. REACH_IN was sized for a boxcar's ten
        -- sections over 13 tiles; over a caboose's 8 it left the middle and both ends reaching nothing
        -- ...but only from the CABIN or an end doorway (owner, 2026-10-21): the floor is the cabin's,
        -- and a man on a platform or a stair is outside its walls -- the cabinets' rule
        -- (RR_CabooseFixClient.insideId), measured as RR_CarInterior.viewOpen measures it.
        if g.endDoors then
            if not Hold.inCabin(g, lu, lw) then return out end
            for i = 1, n do out[#out + 1] = i end
            return out
        end
        for i = 1, n do
            if math.abs(Hold.sectionU(g, n, i) - lu) <= Hold.C.REACH_IN then out[#out + 1] = i end
        end
        return out
    end
    local side, d = Hold.doorwayAt(g, lu, lw)
    if not side then return out end
    if doorOpen and not doorOpen(side) then return out end
    local lim = (d.half or 0) + Hold.C.DOOR_EXTRA
    for i = 1, n do
        if math.abs(Hold.sectionU(g, n, i) - (d.c or 0)) <= lim then out[#out + 1] = i end
    end
    return out
end

-- lagging(ax, ay, az, cx, cy, cz, slack) -> has the anchor fallen behind the car's centre tile?
--   slack defaults to FOLLOW_SLACK (singleplayer); a server passes LEASH
function Hold.lagging(ax, ay, az, cx, cy, cz, slack)
    if ax == nil then return true end
    if az ~= cz then return true end
    local s = tonumber(slack) or Hold.C.FOLLOW_SLACK
    return math.abs(ax - cx) > s or math.abs(ay - cy) > s
end

--------------------------------------------------------------------------
-- WHERE A FOLLOWER GOES WHEN ITS CAR IS FAR FROM THE PLAYER (player report, Drew, 2026-10-26: the
-- caboose's cabinets, fridge and sink were gone after a run -- its anchor had stayed at the depot).
--
-- A hidden object (a hold's anchor, the caboose's containers and stove, a body buffer) FOLLOWS its car
-- on a leash, and every follower was written against the car's OWN tile. The streamed window is +-52
-- tiles round the PLAYER (ENGINE_NOTES), and a caboose at the tail of a locomotive and three boxcars
-- stands ~59 tiles behind the driver: the moment he climbed into the cab the caboose's square -- and
-- the anchor on it -- left the window, the object was pooled (RR_WorldObj: a dead handle, the save
-- left in the depot's chunk), and nothing could move it after that: a move needs BOTH squares loaded.
-- The 2026-10-12 leash could not help; its target was the car's tile, loaded or not.
--
-- One rule for every follower: IT IS NEVER FURTHER THAN EDGE_R TILES FROM THE PLAYER.
--   "car"  -- the car's own tile: somebody is aboard that car (its ground is loaded, he is on it), or
--             the car stands or rolls within EDGE_R of the player on loaded ground. The caller keeps
--             its own slack (0 standing -- exact, for the sink's room test; SLACK aboard).
--   "edge" -- the car is further than EDGE_R (or its ground is not loaded): the point EDGE_R from the
--             player on the line toward the car, pulled in toward the player until it is loaded
--             ground. It moves with the player on a leash of EDGE_GAIN, so a follower is at most
--             EDGE_R + EDGE_GAIN = 48 tiles from him, inside the window, wherever he goes -- it rides
--             behind a rolling train, and it TRAILS a man walking away from a standing car, so that
--             when he comes back it is with him and goes under the car the moment the car is near.
--             (Left with the car it would die in the car's chunk and be found only from the side the
--             man left by; carried with him it is never further than a chunk from loaded ground.)
--   nil    -- nothing loaded to go to: keep still.
-- isLoaded(x, y, z) is the engine question (getGridSquare ~= nil); px may be nil (no player: the
-- car's tile if loaded, else nothing).
--------------------------------------------------------------------------
Hold.C.EDGE_R    = 40       -- tiles from the player a far car's follower is kept at (the window is 52+)
Hold.C.EDGE_GAIN = 8        -- tiles the player moves before an edge follower is moved after him (a chunk)
Hold.C.EDGE_STEP = 2        -- tiles between probes when the edge point itself is not loaded
-- ...AND NEVER FURTHER THAN CAR_R FROM ITS CAR (owner, 2026-10-26, the same day: a caboose that had
-- never moved, at the depot, had no cabinets, fridge or tank -- its anchor and stove were 600 tiles
-- away, at (12073, 9359)). The edge point trailed the PLAYER, so a man who walked or rode away from a
-- standing car took its follower with him across the map, and the first time it fell behind the
-- window it died there, as far from the car as he had gone. The edge point is now the one EDGE_R
-- from the player, but no further than CAR_R from the car: for a long train (the cab <= ~89 tiles
-- from any car) that is still on loaded ground; a man walking away leaves it CAR_R from the car,
-- which is inside the window again the moment he is back at the car.
-- A follower ALREADY further than CAR_R + EDGE_GAIN from its car (stranded by the old rule, or by a
-- run the window could not keep up with) is moved only CLOSER to the car: it comes back with a man
-- walking to the car, and never follows one walking away. Pass the follower's tile (ax, ay) for that.
Hold.C.CAR_R     = 40       -- tiles: the furthest a far car's follower is put from the car

-- followTile(cx, cy, cz, px, py, pz, moving, close, isLoaded, ax, ay) -> tx, ty, tz, mode | nil
function Hold.followTile(cx, cy, cz, px, py, pz, moving, close, isLoaded, ax, ay)
    if cx == nil or isLoaded == nil then return nil end
    local carLoaded = isLoaded(cx, cy, cz) and true or false
    if close or px == nil then
        if carLoaded then return cx, cy, cz, "car" end
        return nil
    end
    px, py, pz = math.floor(px), math.floor(py), math.floor(pz or 0)
    local dx, dy = cx - px, cy - py
    local d = math.max(math.abs(dx), math.abs(dy))
    local R = tonumber(Hold.C.EDGE_R) or 40
    if d <= R and carLoaded then return cx, cy, cz, "car" end
    if d <= 0 then return nil end
    -- the point R from the player toward the car (nearer if the car is), but within CAR_R of the
    -- car, pulled in toward the player until loaded -- never past CAR_R from the car
    local step = math.max(1, tonumber(Hold.C.EDGE_STEP) or 2)
    local CR = tonumber(Hold.C.CAR_R) or 40
    local lo = math.max(0, d - CR)
    local ad = nil
    if ax ~= nil and ay ~= nil then
        ad = math.max(math.abs(cx - ax), math.abs(cy - ay))
        if ad > CR + (tonumber(Hold.C.EDGE_GAIN) or 8) then lo = 0 else ad = nil end
    end
    local r = math.max(math.min(R, d), lo)
    while r >= lo do
        local x, y = math.floor(px + dx * (r / d) + 0.5), math.floor(py + dy * (r / d) + 0.5)
        if isLoaded(x, y, pz) then
            -- a stranded follower: only a move that brings it closer to its car
            if ad ~= nil and math.max(math.abs(cx - x), math.abs(cy - y)) >= ad then return nil end
            return x, y, pz, "edge"
        end
        r = r - step
    end
    return nil
end

-- edgeLagging(ax, ay, az, tx, ty, tz) -> has an edge follower fallen more than EDGE_GAIN behind its
-- point? No follower (ax nil) = yes.
function Hold.edgeLagging(ax, ay, az, tx, ty, tz)
    if ax == nil then return true end
    if az ~= tz then return true end
    local g = tonumber(Hold.C.EDGE_GAIN) or 8
    return math.abs(ax - tx) > g or math.abs(ay - ty) > g
end

--------------------------------------------------------------------------
-- THE HOLD ON A SERVER (step 5b, 2026-09-27, ROLLING_STOCK_DESIGN part XII, decisions 12.4.2 and
-- the cargo rule of 5b). The same numbers and the same frame for every process:
--
--   sectionTiles(g, n, pose, out) -> out[i] = { x, y, z }: the square under section i of the deck
--        for a car's DRAWN pose (RR_CarDoor.drawnPose). Singleplayer lays the sections here, the
--        server lays them here, and a connected client LOOKS for them here (one tile of slack:
--        the client measures a pose the server measured a moment ago).
--   serverWant(standing, stoodFor, open) -> should a SERVER's hold be laid out now? A server does
--        not ask who is near (decision 12.4.2): the hold is out while the car STANDS and in while it
--        rolls, so a container's address never changes under a standing car -- a transfer in flight
--        names its container by square, object index and container index (ContainerID). SETTLE
--        seconds of standing first, so a train that stops for a moment does not lay it out.
--   dumpLocal(g, n, k) -> lu, lw: where the k-th item of a DELETED car's cargo is put down (owner,
--        2026-09-27: "высыпать на землю у вагона", both modes) -- beside section ((k-1) mod n)+1,
--        DUMP_OUT past the wall line, the sides taking turns section by section.
--------------------------------------------------------------------------
function Hold.sectionTiles(g, n, pose, out)
    out = out or {}
    local Int = RR.CarInterior
    if not (g and pose and Int and Int.toWorld) then return out end
    local z = math.floor(pose.z or 0)
    for i = 1, n do
        local x, y = Int.toWorld(pose, Hold.sectionU(g, n, i), 0)
        local t = out[i] or {}
        t.x, t.y, t.z = math.floor(x), math.floor(y), z
        out[i] = t
    end
    for k = n + 1, #out do out[k] = nil end
    return out
end

function Hold.serverWant(standing, stoodFor, open)
    if not standing then return false end
    if open then return true end
    return (tonumber(stoodFor) or 0) >= Hold.C.SETTLE
end

function Hold.dumpLocal(g, n, k)
    n = math.max(1, n or 1)
    k = math.max(1, math.floor(k or 1))
    local i = ((k - 1) % n) + 1
    local side = (math.floor((k - 1) / n) % 2 == 0) and 1 or -1
    if i % 2 == 0 then side = -side end
    return Hold.sectionU(g, n, i), side * (g.halfWid + Hold.C.DUMP_OUT)
end

print("[Railroader] RR_Hold.lua: loaded OK (a boxcar's hold)")

return Hold
