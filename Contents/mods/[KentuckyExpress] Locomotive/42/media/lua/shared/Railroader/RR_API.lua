--***********************************************************************
-- Railroader / RR_API  --  THE PUBLIC SURFACE. Other people's mods live on this.
--
-- Everything else in this tree is ours to move. This file is not: it is the one
-- table a third-party mod is invited to read, and the promise attached to it is
-- written down in docs/PUBLIC_API.md and versioned by `API.VERSION`.
--
-- WHY IT EXISTS, IN ONE SENTENCE. "Railroad Crossing Signals" (Workshop 3785340139,
-- by Texas Ranger) shipped 2026-08-18 reading `RR.TrainEntity.active` -- an internal
-- list whose client half MOVES in 2.0 -- so the next release breaks a published mod
-- and the reports arrive here. A companion mod pinned to our internals is a bug
-- report addressed to us.
--
-- WHY `RR.API` AND NOT `RR.Track`. `RR.TrackData` and `RR.TrackGraph` already exist
-- and are both internal; a third `RR.Track*` would put the supported surface in a
-- family of unsupported ones, told apart by a suffix. `RR.Trains` is worse: it is one
-- grep away from `RR.TrainEntity`, which is precisely the name we are telling people
-- to stop using, and a reader skimming somebody's mod would have to know which of the
-- two is the promise. `RR.API` names the GUARANTEE rather than the subject, has no
-- sibling anywhere in the tree, and a feature-detect reads as what it is:
--
--     if RR and RR.API and RR.API.VERSION >= 1 then ... end
--
-- ------------------------------------------------------------------------------
-- THE THREE NAMES FOR ONE POSE -- the fact this module was built to hide.
--
-- The pose of a locomotive is stored under a DIFFERENT FIELD NAME in each of the
-- three processes that can own one:
--
--     singleplayer / co-op host   rec.lastPose     (RR_TrainEntity, per tick)
--     connected client            rec.renderPose   (RR_MPClient, per RENDER frame)
--                                 rec.lastPose     (the logic pose, per tick)
--     dedicated server            rec.pose         (RR_ServerTrain, per tick)
--
-- `renderPose` does not occur once in RR_TrainEntity, and `pose` does not occur in
-- either client file. So a mod reading a pose field directly has to branch on the
-- game mode to be correct, and the shipped consumer does not branch -- it reads
-- `record.distance` and `record.speed` and nothing else. Which brings us to:
--
-- `rec.speed` IS SINGLEPLAYER-ONLY, AND THAT IS A LIVE DEFECT IN THE SHIPPED
-- CONSUMER. RR_TrainEntity writes `e.speed = e.drive.v` once a tick; RR_MPClient
-- never writes the field at all, and neither does RR_ServerTrain. The truth in all
-- three is `rec.drive.v` -- signed, metres per second, positive = distance
-- increasing. So on a multiplayer client the crossing detector reads speed 0, both
-- arms of its `CrossedBoundary` test are `speed > 0` / `speed < 0`, and the ENTER
-- and EXIT edges therefore never fire; only the "is she between the anchors" test
-- survives. That is not a hypothetical -- it is in the build on the Workshop today,
-- and `API.speedOf` is the whole fix.
--
-- ONE DEFINITION, TWO CALLERS. `poseOf` / `speedOf` / `view` / `relate` are the rule
-- and they live here, once. `client/RR_APIClient.lua` and `server/RR_APIServer.lua`
-- are ADAPTERS: each does nothing but hand this module its own process's record list
-- and a way to ask an animal its size. That is the same shape as RR_Calib,
-- RR_Wreck.derailPose and RR_Engine.startAdvance -- the adapter duplicates, the rule
-- does not -- and it is why `RR.API.nearestTrain` is defined in exactly one place
-- even though it answers in three processes.
--
-- ------------------------------------------------------------------------------
-- WHAT THIS MODULE DOES NOT DO
--
-- * It does not gate on `RR.Debug` (a read has nothing to abuse) and it does not
--   gate on `RR_MP` (a connected client is exactly where a crossing needs it).
-- * It never writes. Nothing here moves a train, and nothing here is authoritative.
--   The two seat ACTIONS (assignRider / releaseRider) are no exception: this file only
--   hands them to the adapter of the process that owns the seats, see their header.
-- * It promises no field that is not on the wire (docs/MP_WIRE_PROTOCOL.md 3.1).
--   Fields derived locally from the mesh -- `halfLength` -- are marked as such.
--
-- ENGINE-FREE, like every other file in shared/: this one is unit-tested by
-- tests/run_tests.lua against hand-built records, and it must stay callable in a
-- bare Lua interpreter. Every engine call the answer needs (an animal's size) is
-- passed IN by the adapter.
--***********************************************************************

local API = {}

--------------------------------------------------------------------------
-- VERSION is an INTEGER and it is the feature-detect. It goes up by one when a
-- guarantee already made is broken or removed; adding a field or a function does
-- NOT bump it, because a consumer written against 1 keeps working. A consumer
-- should test `>=`, never `==`.
--------------------------------------------------------------------------
API.VERSION = 1
API.MOD_ID  = "KentuckyExpress"

-- How many distinct routes, and how many distinct query points per route, the
-- projection memo below will hold before it throws the lot away and starts again.
-- Deliberately small: a crossing has two anchors, and a graph-built through-route is
-- replaced on every switch throw.
API.CACHE_ROUTES = 4
API.CACHE_POINTS = 64

--------------------------------------------------------------------------
-- THE SOURCE BINDING.
--
-- One slot, not a list, and it REFUSES to be overwritten. The two adapters are
-- mutually exclusive by process -- media/lua/client/ is not loaded on a dedicated
-- server, and RR_ServerTrain (whose list the server adapter binds) stands itself
-- down in singleplayer with `if isClient() or not isServer() then return end`. So a
-- second bind is an impossible state, and last-wins would make it a silent one.
--
--   desc = { mode = "singleplayer" | "client" | "server",
--            list = function() -> array of records,
--            size = function(rec) -> render size, may be nil,
--            ... and the optional seat/geometry hooks listed above assignRider,
--            board / throwSwitch -- the two player-request actions (below routeIds) }
--------------------------------------------------------------------------
API._source = nil

function API.bind(desc)
    if type(desc) ~= "table" or type(desc.list) ~= "function" then
        print("[Railroader] RR_API.bind: refused a malformed source descriptor.")
        return false
    end
    if API._source and API._source ~= desc then
        -- Loud, because it cannot happen and therefore means one of the two process
        -- guards has been changed. Answering from the wrong list is worse than not
        -- answering: the server's records and the client's are different objects.
        print("[Railroader] RR_API.bind: a source is ALREADY bound ('"
              .. tostring(API._source.mode) .. "') and '" .. tostring(desc.mode)
              .. "' tried to replace it. KEEPING THE FIRST -- two live sources means a"
              .. " process guard has drifted; see RR_APIClient / RR_APIServer.")
        return false
    end
    API._source = desc
    return true
end

function API.unbind() API._source = nil end

--------------------------------------------------------------------------
-- available(): can this process answer at all? False where no source is bound --
-- which is a legitimate state, not an error, and is what a consumer should test
-- before its first call rather than pcall-ing blind.
--------------------------------------------------------------------------
function API.available()
    return API._source ~= nil and API._source.list ~= nil
end

--------------------------------------------------------------------------
-- mode(): "singleplayer" | "client" | "server" | "none".
--
-- A consumer needs this for ONE reason and it is documented in PUBLIC_API.md: in
-- multiplayer a client is told nothing at all about a train more than 100 tiles away
-- (MP_WIRE_PROTOCOL 5), so `trains()` is a list of the trains THIS CLIENT CAN SEE,
-- while in singleplayer it is every train in the world. That is a property of the
-- wire, not a defect, and a mod that flashes a crossing must not read an empty list
-- as "the line is clear" -- it should hold its last state until it hears otherwise.
--------------------------------------------------------------------------
function API.mode()
    return (API._source and API._source.mode) or "none"
end

--------------------------------------------------------------------------
-- poseOf(rec) -> pose, fieldName
--
-- THE ONE DEFINITION of "where is she", across all three field names. The order is
-- deliberate and is not alphabetical:
--
--   renderPose first -- on a connected client it is the pose the body was DRAWN at,
--     computed in the render pass from the interpolation buffer. It is what a player
--     is looking at, which is what a crossing should react to.
--   lastPose next    -- the LOGIC pose (collider / sound / lights). It is the only
--     one singleplayer has, and on a client it stands in until the first render
--     frame has run.
--   pose last        -- the dedicated server's name for the same thing.
--
-- RENDER VERSUS TICK, stated because the contract names it: a value read from a tick
-- handler carries the pose of the PREVIOUS frame when it comes from `renderPose`.
-- At 20 m/s that is a third of a tile. For a level crossing it is nothing; for
-- anything that wants to be exact, `distance` is the authoritative scalar and the
-- pose is derived from it.
--
-- Returns nil for a record that has no pose yet (a client record created from a
-- packet whose animal has not streamed in). A nil pose means "not known yet", never
-- "at the origin" -- do not substitute zeros for it.
--------------------------------------------------------------------------
function API.poseOf(rec)
    if type(rec) ~= "table" then return nil, nil end
    if rec.renderPose then return rec.renderPose, "renderPose" end
    if rec.lastPose   then return rec.lastPose,   "lastPose"   end
    if rec.pose       then return rec.pose,       "pose"       end
    return nil, nil
end

--------------------------------------------------------------------------
-- speedOf(rec) -> signed metres per second along the route.
--
-- Positive means `distance` is increasing. `drive.v` is the truth in all three
-- processes -- both halves run the same pure RR_Drive.step, which is the whole
-- reason the client can predict -- and `rec.speed` is a singleplayer-only mirror
-- written once a tick by RR_TrainEntity. Reading the mirror is what makes a
-- multiplayer client see every train as stationary; see the header.
--------------------------------------------------------------------------
function API.speedOf(rec)
    if type(rec) ~= "table" then return 0 end
    local d = rec.drive
    if type(d) == "table" and type(d.v) == "number" then return d.v end
    return tonumber(rec.speed) or 0
end

--------------------------------------------------------------------------
-- logicPoseOf(rec) -> the LOGIC pose: the one the E key's reach, the seat pin and the
-- collider are measured from -- `lastPose` (singleplayer and a connected client, per
-- tick) or `pose` (the dedicated server). NOT poseOf(): on a client that prefers the
-- RENDER pose, which is up to a frame and a prediction blend away from what E measures,
-- and a boarding menu built on it would disagree with the key at the edge of the reach.
--------------------------------------------------------------------------
function API.logicPoseOf(rec)
    if type(rec) ~= "table" then return nil end
    return rec.lastPose or rec.pose
end

--------------------------------------------------------------------------
-- crewedOf(rec) -> is somebody at the controls.
-- Another field named differently on the two sides: singleplayer sets the boolean
-- `rec.rider` (persisted into modData so a reload re-seats the driver), multiplayer
-- carries `rec.driver`, the driver's online id, off the wire.
--------------------------------------------------------------------------
function API.crewedOf(rec)
    if type(rec) ~= "table" then return false end
    if rec.rider then return true end
    if rec.driver ~= nil then return true end
    return false
end

--------------------------------------------------------------------------
-- engineOnOf(rec) -> is the diesel running, or nil if this process has not been
-- told yet. NIL IS A REAL ANSWER: on a client the engine flag is a change-only wire
-- field, so a record built from a delta before its first full packet genuinely does
-- not know. Returning false there would say "shut down" about a running locomotive.
--------------------------------------------------------------------------
function API.engineOnOf(rec)
    if type(rec) ~= "table" then return nil end
    local e = rec.engine
    if type(e) ~= "table" then return nil end
    if e.running == nil then return nil end
    return e.running and true or false
end

--------------------------------------------------------------------------
-- routeOf(rec) -> the BUILT route the record's `distance` is measured along, and
-- the id to report for it.
--
-- These are two different things and conflating them is the subtle way to get a
-- wrong answer. Through a switch, RR_TrackGraph.buildThrough hands the record a
-- freshly built route and RE-PARAMETERIZES `distance` onto it -- so `rec.distance`
-- is a number on `rec.route` and on no other object. It is NOT comparable with a
-- distance measured on `RR.Routes.get(rec.routeId)`, which is why every projection
-- in this file is done against `rec.route` and never against the registered route
-- of the same name.
--------------------------------------------------------------------------
function API.routeOf(rec)
    if type(rec) ~= "table" then return nil, nil end
    return rec.route, rec.routeId or rec.baseId
end

--------------------------------------------------------------------------
-- halfLengthOf(size) -> half the DRAWN hull along the route, in tiles.
--
-- Derived locally from the mesh, not sent on the wire -- which is fine on every
-- process, because whoever has a record also has the animal. It is the hull, not
-- the bounding box: RR_Body.hullExtents takes END_TRIM off each end, so this is the
-- carbody a player sees and not the couplers.
--
-- Falls back to 0 with no RR_Body loaded, which degrades `occupying` to a point test
-- rather than producing a nonsense span.
--------------------------------------------------------------------------
function API.halfLengthOf(size)
    local Body = RR and RR.Body
    if not (Body and Body.hullExtents) then return 0 end
    local len = Body.hullExtents(size or 0.7)
    return (len or 0) * 0.5
end

--------------------------------------------------------------------------
-- idOf(rec) -> the locomotive's animal id, in every mode.
--
-- THE CONTRACT ALWAYS PROMISED THIS AND SINGLEPLAYER NEVER DELIVERED IT (2026-10-08,
-- asked for by two interior mods). The server's record carries `id` (its animal id) and
-- a client's record carries the same number off the wire, but RR_TrainEntity's records
-- never set the field, so `view.id` was nil in singleplayer and every consumer fell back
-- to `animal:getAnimalID()` -- i.e. to the internals this module exists to hide. The
-- record is not changed (nothing in singleplayer has ever tested `e.id`, and several
-- multiplayer branches use its presence to mean "this is a networked record"); the
-- adapter answers instead, through `desc.idOf`.
--------------------------------------------------------------------------
function API.idOf(rec)
    if type(rec) ~= "table" then return nil end
    if rec.id ~= nil then return rec.id end
    local s = API._source
    if s and s.idOf then
        local ok, id = pcall(s.idOf, rec)
        if ok then return id end
    end
    return nil
end

--------------------------------------------------------------------------
-- view(rec, size, out) -> out
--
-- One record, normalized into the public shape. `out` is filled in place and
-- returned; pass your own table to own it (see the reuse note on trains()).
--
-- GUARANTEED (all of these ride the wire -- MP_WIRE_PROTOCOL 3.1/3.2):
--     id routeId distance x y z dirX dirY heading speed derailed
-- BEST EFFORT (may be nil, and nil means "not known here", never a default):
--     engineOn units crewed
-- DERIVED LOCALLY (always present where an animal is):
--     halfLength absSpeed poseField
--
-- `poseField` is the diagnostic this module exists for: it names WHICH of the three
-- pose fields the answer came out of, so a report can say so instead of a reader
-- having to know the mode.
--------------------------------------------------------------------------
function API.view(rec, size, out)
    if type(rec) ~= "table" then return nil end
    out = out or {}

    local pose, field = API.poseOf(rec)
    local route, routeId = API.routeOf(rec)
    local v = API.speedOf(rec)

    out.id          = API.idOf(rec)
    out.routeId     = routeId
    out.baseId      = rec.baseId
    out.distance    = tonumber(rec.distance) or 0
    out.routeLength = route and route.length or nil
    out.looped      = (route and route.looped) and true or false

    if pose then
        out.x, out.y, out.z = pose.x, pose.y, pose.z
        out.dirX, out.dirY  = pose.dirX, pose.dirY
        out.heading         = pose.heading
        if out.heading == nil and RR and RR.Geom then
            out.heading = RR.Geom.heading2d(0, 0, pose.dirX or 1, pose.dirY or 0)
        end
    else
        out.x, out.y, out.z = nil, nil, nil
        out.dirX, out.dirY  = nil, nil
        out.heading         = nil
    end
    out.poseField = field

    out.speed      = v
    out.absSpeed   = (v < 0) and -v or v
    out.derailed   = rec.derailed and true or false
    out.engineOn   = API.engineOnOf(rec)
    out.crewed     = API.crewedOf(rec)
    out.halfLength = API.halfLengthOf(size)
    out.units      = rec.units and #rec.units or nil
    out.isCut      = rec.isCut and true or false
    if out.isCut then
        -- a standing cut has no locomotive: its length is its first car's, never hers
        local Body = RR and RR.Body
        local g = Body and Body.trainGauge and Body.trainGauge(rec, 1)
        out.halfLength = (g and g.hh) or 0
    end

    return out
end

--------------------------------------------------------------------------
-- alongGap(route, a, b) -> signed a - b, measured ALONG the route.
--
-- On an open route that is plain subtraction. On a LOOPED one it is the short way
-- round, wrapped into (-L/2, L/2]: a train two metres behind the point on a closed
-- circuit is two metres behind it, not one lap minus two ahead of it. Lua's `%` is
-- floored (`-3 % 10 == 7`), which is exactly the wrap wanted here.
--------------------------------------------------------------------------
function API.alongGap(route, a, b)
    local d = (tonumber(a) or 0) - (tonumber(b) or 0)
    if route and route.looped then
        local L = route.length or 0
        if L > 0 then
            d = d - math.floor(d / L) * L    -- floored on both VMs (Kahlua's % truncates)
            if d > L * 0.5 then d = d - L end
        end
    end
    return d
end

--------------------------------------------------------------------------
-- projectPoint(route, x, y, out) -> out { distance, offTrack, x, y, z, seg, t }
--
-- A world point onto a built route: the distance along it of the nearest point of
-- the polyline, and how far off the rail the query point actually lies. This is the
-- step a consumer currently writes by hand at load time, and doing it by hand is
-- what makes it wrong after a switch throw -- see routeOf().
--
-- `offTrack` is the honest error term, in tiles. A crossing anchor should be within
-- a tile or so of the rail; a large number means the point was never on this route
-- and the answer is meaningless. Nothing here rejects it -- the caller is told and
-- decides.
--------------------------------------------------------------------------
function API.projectPoint(route, x, y, out)
    if type(route) ~= "table" or type(route.nodes) ~= "table" then return nil end
    local n = route.count or #route.nodes
    if not n or n < 2 then return nil end
    x, y = tonumber(x), tonumber(y)
    if not (x and y) then return nil end

    local segs = route.looped and n or (n - 1)
    local bestD, bestOff, bestSeg, bestT, bx, by, bz

    for i = 1, segs do
        local a = route.nodes[i]
        local b = (i == n) and route.nodes[1] or route.nodes[i + 1]
        if a and b then
            local dx, dy = b.x - a.x, b.y - a.y
            local len2 = dx * dx + dy * dy
            local t
            if len2 <= 1e-9 then
                t = 0
            else
                t = ((x - a.x) * dx + (y - a.y) * dy) / len2
                if t < 0 then t = 0 elseif t > 1 then t = 1 end
            end
            local qx, qy = a.x + t * dx, a.y + t * dy
            local ex, ey = x - qx, y - qy
            local off = math.sqrt(ex * ex + ey * ey)
            if bestOff == nil or off < bestOff then
                bestOff = off
                bestSeg, bestT = i, t
                bestD = (route.cum[i] or 0) + (route.segLen[i] or 0) * t
                bx, by = qx, qy
                bz = (a.z or 0) + ((b.z or 0) - (a.z or 0)) * t
            end
        end
    end

    if bestD == nil then return nil end
    out = out or {}
    out.distance = bestD
    out.offTrack = bestOff
    out.x, out.y, out.z = bx, by, bz
    out.seg, out.t = bestSeg, bestT
    return out
end

--------------------------------------------------------------------------
-- THE PROJECTION MEMO.
--
-- A crossing asks the same question about the same two anchor points sixty times a
-- second, and projectPoint is O(segments) over a route with hundreds of nodes. So
-- the answer is remembered, keyed by the route TABLE (identity: a switch throw
-- builds a new one, which is exactly when the memo must miss) and then by x and by
-- y as raw number keys -- no string concatenation, so a hit allocates nothing.
--
-- NO WEAK TABLES. `__mode` would be the idiomatic way to let a replaced route fall
-- out, and Kahlua's support for it is not something this project has verified;
-- guessing wrong leaks a route object per switch throw for the session. Instead the
-- memo is BOUNDED and thrown away whole when it overflows -- deterministic, testable
-- in a bare interpreter, and cheap: rebuilding it costs one projection per anchor.
--------------------------------------------------------------------------
local memoRoutes, memoCount = {}, 0

function API.clearCache()
    memoRoutes, memoCount = {}, 0
end

local function memoFor(route)
    local slot = memoRoutes[route]
    if slot then return slot end
    if memoCount >= API.CACHE_ROUTES then API.clearCache() end
    slot = { n = 0 }
    memoRoutes[route] = slot
    memoCount = memoCount + 1
    return slot
end

--------------------------------------------------------------------------
-- pointDistance(route, x, y, near) -> distance, offTrack   (memoized projectPoint)
--
-- `near` (optional, 2026-11-04): a mileage on `route` -- the train's own. A route that runs
-- through a turning loop passes the rails behind it TWICE, in opposite directions
-- (RR_TrackGraph.locateOnRoute says why), so a crossing there has two distances on it, and
-- projectPoint answers the first. With `near` the answer is the pass nearest it: the one the
-- train will actually meet. The passes are found once and memoized with the point, so a hit
-- still allocates nothing; on a route that passes the point once nothing changes.
--------------------------------------------------------------------------
local scratchPasses = {}
function API.pointDistance(route, x, y, near)
    if type(route) ~= "table" then return nil end
    local slot = memoFor(route)
    local byX = slot[x]
    if byX then
        local hit = byX[y]
        if hit then
            local passes = hit[3]
            if near and passes then
                local best = passes[1]
                for k = 2, #passes do
                    if math.abs(passes[k] - near) < math.abs(best - near) then best = passes[k] end
                end
                return best, hit[2]
            end
            return hit[1], hit[2]
        end
    end
    if slot.n >= API.CACHE_POINTS then
        API.clearCache()
        slot = memoFor(route)
        byX = nil
    end
    if not byX then
        byX = {}
        slot[x] = byX
    end
    local p = API.projectPoint(route, x, y)
    if not p then return nil end
    -- the other passes of the same rails, if any (a looped route is a circle, passed once)
    local passes
    local TG = RR and RR.TrackGraph
    if not route.looped and TG and TG.locateOnRoute then
        local _, _, _, _, nP = TG.locateOnRoute(route, x, y, nil, nil, nil, scratchPasses)
        if nP and nP > 1 then
            passes = {}
            for k = 1, nP do passes[k] = scratchPasses[k] end
        end
    end
    byX[y] = { p.distance, p.offTrack, passes }
    slot.n = slot.n + 1
    if near and passes then return API.pointDistance(route, x, y, near) end
    return p.distance, p.offTrack
end

--------------------------------------------------------------------------
-- relate(rec, size, x, y, out) -> out, or nil if the record cannot be related to
-- that point (no route, or no distance).
--
-- The whole question a level crossing asks, answered for ONE train. On top of every
-- field of view() it adds:
--
--   pointDistance  where the query point sits along that train's own route
--   offTrack       how far the query point was from the rail (see projectPoint)
--   along          signed distance along the route from the POINT to the train's
--                  centre. Positive = the train sits at a larger route distance.
--   range          distance from the point to the NEAREST PART of the train, in
--                  tiles/metres, floored at 0. This is "how far away is she", and it
--                  accounts for her length: while any of her is over the point the
--                  range is zero.
--   occupying      range == 0, i.e. the point is under the train.
--   closingSpeed   how fast the range is shrinking, m/s; negative while opening.
--   approaching    the range is shrinking. False when she is stopped, false when she
--                  is going away, and false while she is on top of the point (there
--                  is nothing left to approach).
--   eta            seconds until she reaches the point, or nil when she never will
--                  (stopped, receding, or already there). Constant-speed arithmetic;
--                  nothing is predicted about the throttle.
--------------------------------------------------------------------------
function API.relate(rec, size, x, y, out)
    local route = rec and rec.route
    if type(route) ~= "table" then return nil end
    if API.pointDistance(route, x, y) == nil then return nil end

    out = API.view(rec, size, out)
    if not out then return nil end
    -- on HER pass of the point (a route through a turning loop passes it twice; pointDistance)
    local pd, off = API.pointDistance(route, x, y, out.distance)

    local along = API.alongGap(route, out.distance, pd)
    local half  = out.halfLength or 0
    local absAlong = (along < 0) and -along or along
    local range = absAlong - half
    if range < 0 then range = 0 end

    local v = out.speed or 0
    -- Which way she is moving relative to the point; positive = closing on it.
    local closing
    if along > 0 then closing = -v
    elseif along < 0 then closing = v
    else closing = 0 end

    out.pointDistance = pd
    out.offTrack      = off
    out.along         = along
    out.range         = range
    out.occupying     = (range <= 0)
    out.closingSpeed  = closing
    out.approaching   = (range > 0) and (closing > 0)
    if out.approaching and closing > 1e-6 then
        out.eta = range / closing
    else
        out.eta = nil
    end
    return out
end

--------------------------------------------------------------------------
-- SCRATCH. Returned tables are REUSED -- read them or copy them before the next
-- call, or pass your own `out`. This is the v1.0.1 rule (nothing allocates in a
-- tick) applied to a surface somebody else calls sixty times a second; the
-- alternative is a table per crossing per frame, for ever, for nothing.
--------------------------------------------------------------------------
local scratchNear  = {}
local scratchList  = {}
local scratchLoc   = {}
local scratchProbe = {}

local function sourceList()
    local s = API._source
    if not s then return nil end
    local okList, list = pcall(s.list)
    if not okList or type(list) ~= "table" then return nil end
    return list, s
end

local function sizeOf(s, rec)
    if not (s and s.size) then return 0.7 end
    local okSize, size = pcall(s.size, rec)
    if okSize and type(size) == "number" then return size end
    return 0.7
end

--------------------------------------------------------------------------
-- routeMatches(rec, routeId): does this train run on the route the caller named?
-- Both the through-route's id and the BASE route it was built from count -- through
-- a switch the graph hands the record a route whose id is the base's, and a caller
-- who authored his anchors against "main" means the main line either way. A nil
-- filter matches everything.
--------------------------------------------------------------------------
local function routeMatches(rec, routeId)
    if routeId == nil then return true end
    return rec.routeId == routeId or rec.baseId == routeId
end

--------------------------------------------------------------------------
-- trains(out) -> array of views, one entry per LOCOMOTIVE.
--
-- IN MULTIPLAYER THIS IS "THE TRAINS THIS CLIENT HAS BEEN TOLD ABOUT", NOT "THE
-- TRAINS IN THE WORLD". Past 100 tiles the server sends a client nothing at all
-- (MP_WIRE_PROTOCOL 5), so a train beyond it is absent from this list -- and absent
-- is not the same as "not there". In singleplayer the list is global. A consumer
-- that switches something OFF on an empty list will switch it off in multiplayer
-- every time the player walks away; hold the last known state instead.
--------------------------------------------------------------------------
-- The entry tables are reused IN PLACE rather than cleared and rebuilt: clearing
-- first would throw away the tables and allocate a fresh one per train per call,
-- which is the thing the v1.0.1 rule exists to stop. So the list is filled from the
-- front and only the tail beyond the new count is dropped.
function API.trains(out)
    out = out or scratchList
    local list, s = sourceList()
    local n = 0
    if list then
        for i = 1, #list do
            local rec = list[i]
            if type(rec) == "table" then
                local slot = out[n + 1]
                if type(slot) ~= "table" then slot = {}; out[n + 1] = slot end
                if API.view(rec, sizeOf(s, rec), slot) then n = n + 1 end
            end
        end
    end
    for i = #out, n + 1, -1 do out[i] = nil end
    return out
end

--------------------------------------------------------------------------
-- UNITS: EVERY VEHICLE OF A TRAIN, AND THE CARS STANDING ON THEIR OWN (2026-10-20, asked
-- for by the Railroader RV author: "the API doesn't expose the internal unit id and pose").
-- Until now a train view carried `units` as a COUNT and nothing about the cars, and a
-- standing cut was not in any list at all -- so a mod putting something into each car had
-- to read `rec.units[i].rigid` / `.wreck` / `.pose` itself, i.e. the internals this module
-- exists to hide, under three names that differ by process.
--
-- THE POSE IS THE PHYSICAL ONE (RR_Body.trainPose): the locomotive's logic pose, a car's
-- rigid pose square on the rails at its own mileage, a derailed car's frozen wreck pose.
-- It is what the crush, the clamp and the walls measure, and it is the same in all three
-- processes -- the car the RENDER pass draws may stand a few hundredths of a tile off it on
-- a node (RR_ConsistPose); `drawnX/drawnY` carry that where this process draws.
--
-- EVERY POSE IS IN THE ROUTE FRAME (dirX/dirY point toward rising mileage). A car turned
-- end for end (`flipped`, coupled the other way round) points the other way: `facingX/Y`
-- is the way ITS front points, which is the frame to place anything inside it in.
--
-- The list a source binds for cuts is `desc.cuts` (a function -> array of cut records);
-- a process without it simply has no cuts to report.
--------------------------------------------------------------------------
local scratchCuts  = {}
local scratchUnits = {}

-- cutList() -> the bound source's standing cuts, or nil.
local function cutList()
    local s = API._source
    if not (s and s.cuts) then return nil end
    local ok, list = pcall(s.cuts)
    if not ok or type(list) ~= "table" then return nil end
    return list
end

-- anyRecord(id) -> rec, isCut : a train (by its locomotive's id) or a standing cut (by the
-- cut's id) visible in this process.
local function anyRecord(id)
    if id == nil then return nil end
    local list = sourceList()
    if list then
        for i = 1, #list do
            local r = list[i]
            if type(r) == "table" and API.idOf(r) == id then return r, false end
        end
    end
    local cl = cutList()
    if cl then
        for i = 1, #cl do
            local c = cl[i]
            if type(c) == "table" and not c.ghost and c.id == id then return c, true end
        end
    end
    return nil
end

-- cuts(out) -> array of views (section 3.2's shape, with isCut = true), one per standing
-- cut this process can see. Same multiplayer caveat as trains(): an empty list is not an
-- empty railway.
function API.cuts(out)
    out = out or scratchCuts
    local n = 0
    local cl = cutList()
    if cl then
        for i = 1, #cl do
            local c = cl[i]
            if type(c) == "table" and not c.ghost then
                local slot = out[n + 1]
                if type(slot) ~= "table" then slot = {}; out[n + 1] = slot end
                if API.view(c, 0.7, slot) then
                    slot.isCut = true
                    slot.speed, slot.absSpeed = 0, 0
                    n = n + 1
                end
            end
        end
    end
    for i = #out, n + 1, -1 do out[i] = nil end
    return out
end

-- unitView(rec, i, unit, headId, out) -> out, one vehicle in the public shape.
function API.unitView(rec, i, unit, headId, out)
    out = out or {}
    local Body = RR and RR.Body
    local isLoco = (unit == nil) or unit.kind == "loco"
    out.index    = i
    out.id       = (unit and unit.id) or headId
    out.kind     = (unit and unit.kind) or "loco"
    out.isLoco   = isLoco and true or false
    out.offset   = (unit and tonumber(unit.offset)) or 0
    out.distance = (tonumber(rec.distance) or 0) - out.offset
    out.flipped  = (unit and unit.f == true) and true or false
    out.derailed = (isLoco and rec.derailed or (unit and unit.wreck ~= nil)) and true or false
    out.condition = (unit and not isLoco and tonumber(unit.condition)) or nil
    local C = RR and RR.Consist
    out.marking = (not isLoco and C and C.markingOf and out.id ~= nil
                   and C.markingOf(out.kind, out.id, unit)) or nil

    local p = Body and Body.trainPose and Body.trainPose(rec, i) or nil
    -- a bare locomotive on the dedicated server has no unit to carry her rigid pose: her
    -- logic pose is the same thing under that process's name
    if not p and isLoco then p = API.logicPoseOf(rec) end
    if p then
        out.x, out.y, out.z = p.x, p.y, p.z or 0
        out.dirX, out.dirY  = p.dirX or 1, p.dirY or 0
    else
        out.x, out.y, out.z, out.dirX, out.dirY = nil, nil, nil, nil, nil
    end
    if out.dirX then
        local s = out.flipped and -1 or 1
        out.facingX, out.facingY = out.dirX * s, out.dirY * s
        out.heading = (RR.Geom and RR.Geom.heading2d(0, 0, out.facingX, out.facingY)) or nil
    else
        out.facingX, out.facingY, out.heading = nil, nil, nil
    end

    -- the pose this process DRAWS the car at (a client / singleplayer); nil where nothing is
    -- drawn (the dedicated server) and for her (her drawn pose is the train view's)
    local dp = (unit and not isLoco and not unit.wreck and unit.pose) or nil
    if dp and API.mode() ~= "server" then
        out.drawnX, out.drawnY, out.drawnZ = dp.x, dp.y, dp.z
    else
        out.drawnX, out.drawnY, out.drawnZ = nil, nil, nil
    end

    local g = Body and Body.trainGauge and Body.trainGauge(rec, i) or nil
    out.halfLength   = g and g.hh or nil     -- centre to end sill (the body)
    out.couplerHalf  = g and g.hl or nil     -- centre to the coupler face
    out.halfWidth    = g and g.wh or nil
    local K = C and C.KINDS and C.KINDS[out.kind]
    local ig = K and K.interior
    out.deckZ = (type(ig) == "table" and tonumber(ig.deckZ)) or nil   -- levels above z
    out.floorZ = (out.deckZ and out.z) and (out.z + out.deckZ) or nil
    return out
end

-- units(id, out) -> array of unit views in the consist's own order (route order: index 1 is
-- the unit furthest toward rising mileage -- a car at her nose comes before her), or nil,
-- "unavailable" | "unknown".
-- `id` is a train's id (its locomotive's animal id, the view's `id`) or a standing cut's id
-- (the view's `id` from cuts()). A bare locomotive is a list of one.
function API.units(id, out)
    if not API.available() then return nil, "unavailable" end
    local rec, isCut = anyRecord(id)
    if not rec then return nil, "unknown" end
    out = out or scratchUnits
    local headId = (not isCut) and API.idOf(rec) or nil
    local units = rec.units
    local n = (units and #units > 0) and #units or 1
    for i = 1, n do
        local slot = out[i]
        if type(slot) ~= "table" then slot = {}; out[i] = slot end
        API.unitView(rec, i, units and units[i] or nil, headId, slot)
        slot.trainId, slot.isCut = id, isCut and true or false
    end
    for i = #out, n + 1, -1 do out[i] = nil end
    return out
end

-- unitOf(animalId) -> trainId, index, isCut | nil, "unavailable" | "unknown"
-- Which train or standing cut a vehicle belongs to, by the vehicle's own animal id (a car's
-- `id` in units(), or a locomotive's). Also answers for her: (her id, her index, false).
function API.unitOf(animalId)
    if not API.available() then return nil, "unavailable" end
    if animalId == nil then return nil, "unknown" end
    local list = sourceList()
    if list then
        for i = 1, #list do
            local rec = list[i]
            if type(rec) == "table" then
                local tid = API.idOf(rec)
                local units = rec.units
                if units and #units > 0 then
                    for k = 1, #units do
                        local u = units[k]
                        if u.id == animalId then
                            return tid, k, false
                        end
                    end
                elseif tid == animalId then
                    return tid, 1, false
                end
            end
        end
    end
    local cl = cutList()
    if cl then
        for i = 1, #cl do
            local c = cl[i]
            if type(c) == "table" and not c.ghost and c.units then
                for k = 1, #c.units do
                    if c.units[k].id == animalId then return c.id, k, true end
                end
            end
        end
    end
    return nil, "unknown"
end

--------------------------------------------------------------------------
-- THE LAST-KNOWN REGISTRY (2026-10-21, the Railroader RV author after a server restart: "a
-- player who logs in inside an RV cannot get out -- the API cannot find the car until its chunk
-- loads"). A record exists only while its animal is in the loaded cell, and after a restart a
-- train nobody stands near has NO record at all: her position lives in her animal's modData,
-- inside an apop file nobody has read. So the process that owns the world (singleplayer, the
-- dedicated server) keeps one row per VEHICLE in its global ModData:
--
--   RR_World.rrUnitsAt["<animal id>"] = { x, y, z, dx, dy, k = kind, o = owner id,
--                                         c = owner is a cut, d = derailed, t = world hours }
--   -- A SAVE FORMAT: the key and the field names are read back after a restart.
--
-- noteUnits() refreshes the rows of every loaded record: written when a vehicle moved more than
-- NOTE_MOVE tiles, changed owner or came off the rails -- a table write, saved with the world.
-- A row whose owner is LOADED but no longer lists that vehicle is dropped (detached, deleted),
-- and a row whose owner is a standing cut that no longer exists anywhere (no record, no row in
-- RR_World.rrCuts) is dropped too. After a restart a train stands where she was saved (reacquire
-- parks her), so her row is where she is.
--
-- Never written on a connected client: its ModData is local and never sent.
--------------------------------------------------------------------------
API.UNITS_AT_KEY = "rrUnitsAt"
API.NOTE_EVERY   = 15      -- ticks between refreshes
API.NOTE_MOVE    = 1.0     -- tiles a vehicle moves before its row is rewritten

-- worldTable() -> the RR_World ModData table, or nil. `desc.world` (a function) overrides it.
function API.worldTable()
    local s = API._source
    if s and s.world then
        local ok, t = pcall(s.world)
        if ok and type(t) == "table" then return t end
        return nil
    end
    if ModData and ModData.getOrCreate then
        local ok, t = pcall(ModData.getOrCreate, "RR_World")
        if ok and type(t) == "table" then return t end
    end
    return nil
end

-- worldHours() -> the world's age in game hours (nil where no game clock); `desc.hours` overrides
local function gameHours() return getGameTime():getWorldAgeHours() end
function API.worldHours()
    local s = API._source
    if s and s.hours then
        local ok, h = pcall(s.hours)
        if ok then return tonumber(h) end
        return nil
    end
    if getGameTime then
        local ok, h = pcall(gameHours)
        if ok then return tonumber(h) end
    end
    return nil
end

local noteSeen, notePresent = {}, {}

-- the physical pose of unit i, hers falling back to her logic pose (a bare server record)
local function unitPhysPose(rec, i, unit)
    local Body = RR and RR.Body
    local p = Body and Body.trainPose and Body.trainPose(rec, i) or nil
    if not p and (unit == nil or unit.kind == "loco") then p = API.logicPoseOf(rec) end
    return p
end

local function noteRecord(reg, rec, isCut, hours)
    local owner = isCut and rec.id or API.idOf(rec)
    if owner == nil then return 0 end
    noteSeen[tostring(owner)] = true
    local units = rec.units
    local n = (units and #units > 0) and #units or 1
    local wrote = 0
    for i = 1, n do
        local u = units and units[i] or nil
        local id = (u and u.id) or ((not isCut) and owner) or nil
        local p = unitPhysPose(rec, i, u)
        if id ~= nil and p and p.x then
            local key = tostring(id)
            notePresent[key] = true
            local kind = (u and u.kind) or "loco"
            local der = ((kind == "loco") and rec.derailed or (u and u.wreck ~= nil)) and true or false
            local row = reg[key]
            local move = API.NOTE_MOVE
            if type(row) ~= "table" or row.o ~= owner or (row.c == true) ~= (isCut == true)
               or (row.d == true) ~= der or row.k ~= kind
               or math.abs((row.x or 0) - p.x) > move or math.abs((row.y or 0) - p.y) > move then
                row = (type(row) == "table") and row or {}
                row.x, row.y, row.z = p.x, p.y, p.z or 0
                row.dx, row.dy = p.dirX or 1, p.dirY or 0
                row.k, row.o, row.t = kind, owner, hours
                row.c = isCut and true or nil
                row.d = der or nil
                reg[key] = row
                wrote = wrote + 1
            end
        end
    end
    return wrote
end

-- noteUnits() -> rows written, rows dropped. Called by both adapters' tick every NOTE_EVERY ticks.
function API.noteUnits()
    local mode = API.mode()
    if not API.available() or mode == "client" or mode == "none" then return 0, 0 end
    local w = API.worldTable()
    if not w then return 0, 0 end
    local reg = w[API.UNITS_AT_KEY]
    if type(reg) ~= "table" then reg = {}; w[API.UNITS_AT_KEY] = reg end
    for k in pairs(noteSeen) do noteSeen[k] = nil end
    for k in pairs(notePresent) do notePresent[k] = nil end
    local hours = API.worldHours()
    local wrote = 0
    local list = sourceList()
    if list then
        for i = 1, #list do
            if type(list[i]) == "table" then wrote = wrote + noteRecord(reg, list[i], false, hours) end
        end
    end
    local cl = cutList()
    if cl then
        for i = 1, #cl do
            local c = cl[i]
            if type(c) == "table" and not c.ghost then wrote = wrote + noteRecord(reg, c, true, hours) end
        end
    end
    local cutRows = w.rrCuts
    local C = RR and RR.Coupling
    local doomed = nil
    for key, row in pairs(reg) do
        local drop = false
        if type(row) ~= "table" then
            drop = true
        elseif not notePresent[key] then
            if noteSeen[tostring(row.o)] then
                drop = true                       -- its owner is loaded and no longer lists it
            elseif row.c and type(cutRows) == "table"
                   and cutRows[(C and C.cutRowKey) and C.cutRowKey(row.o) or ("c" .. tostring(row.o))] == nil then
                drop = true                       -- a standing cut that exists nowhere any more
            end
        end
        if drop then doomed = doomed or {}; doomed[#doomed + 1] = key end
    end
    local dropped = 0
    if doomed then
        for _, key in ipairs(doomed) do reg[key] = nil; dropped = dropped + 1 end
    end
    API._noteWrote = (API._noteWrote or 0) + wrote
    API._noteDropped = (API._noteDropped or 0) + dropped
    return wrote, dropped
end

-- registryLine() -> one line for the reports: how many rows, written / dropped this session
function API.registryLine()
    local w = API.worldTable()
    local reg = w and w[API.UNITS_AT_KEY]
    local n = 0
    if type(reg) == "table" then for _ in pairs(reg) do n = n + 1 end end
    return string.format("last-known registry (RR_World.%s): %d vehicle row(s); %d written, %d dropped this session%s",
        API.UNITS_AT_KEY, n, API._noteWrote or 0, API._noteDropped or 0,
        (API.mode() == "client") and " -- a connected client never writes it" or "")
end

-- lastKnown(animalId, out) -> out { x, y, z, dirX, dirY, kind, trainId, isCut, derailed,
--                                   loaded, ageHours } | nil, "unavailable" | "unknown" | "client"
-- Where a vehicle is: its live physical pose while it is loaded, else the registry's row. On a
-- connected client only loaded vehicles answer (its ModData is local); an unloaded one is
-- `nil, "client"` -- ask the server.
local scratchLast = {}
local scratchOne  = {}
function API.lastKnown(animalId, out)
    if not API.available() then return nil, "unavailable" end
    if animalId == nil then return nil, "unknown" end
    out = out or scratchLast
    local tid, idx, isCut = API.unitOf(animalId)
    if tid ~= nil then
        local us = API.units(tid, scratchOne)
        local v = us and us[idx]
        if v and v.x then
            out.x, out.y, out.z = v.x, v.y, v.z
            out.dirX, out.dirY = v.dirX, v.dirY
            out.kind, out.trainId, out.isCut = v.kind, tid, isCut and true or false
            out.derailed, out.loaded, out.ageHours = v.derailed, true, 0
            return out
        end
    end
    if API.mode() == "client" then return nil, "client" end
    local w = API.worldTable()
    local reg = w and w[API.UNITS_AT_KEY]
    local row = type(reg) == "table" and reg[tostring(animalId)] or nil
    if type(row) ~= "table" then return nil, "unknown" end
    out.x, out.y, out.z = row.x, row.y, row.z or 0
    out.dirX, out.dirY = row.dx or 1, row.dy or 0
    out.kind, out.trainId, out.isCut = row.k, row.o, row.c == true
    out.derailed, out.loaded = row.d == true, false
    local h = API.worldHours()
    out.ageHours = (h and row.t) and math.max(0, h - row.t) or nil
    return out
end

--------------------------------------------------------------------------
-- BOARDING A CAR (2026-10-21, the RV author: "put players inside the car instead of aside it").
-- A boxcar or a caboose has no seats: aboard is STANDING ON ITS FLOOR, and the car interior code
-- (RR_CarInteriorClient) walks, holds and carries whoever it has adopted there.
--
--   carBoardPoint(animalId, out) -> out { x, y, z, u, w, kind } | nil, reason
--       a spot on the car's floor a body can stand on: a boxcar's deck centre (between the
--       crates), a caboose's cabin aisle (clear of the furniture). z is the floor. Measured on
--       the DRAWN pose where this process draws the car, else the physical one.
--   carExitPoint(animalId, side, out) -> out { x, y, z, side, blocked } | nil, reason
--       a spot on the GROUND beside the car, clear of its hull and of every other vehicle near
--       it; `side` 1 / -1 picks a flank, nil = an open door's side first, then whichever is
--       clear. For a vehicle that is not loaded it is worked out from its last-known row and
--       nothing else is checked.
--   boardCar(animalId, player) -> { x, y, z } | nil, reason      (the PLAYER'S OWN CLIENT only)
--   leaveCar(player)            -> true | nil, reason            (the PLAYER'S OWN CLIENT only)
--       boardCar puts the local player on the floor and hands him to the interior code in the
--       same call, so he does not fall through before it adopts him; leaveCar lets go of him
--       (call it BEFORE you move him out: within two tiles of the car the walk would put him
--       back inside). On a connected client his client then tells the server which car he is
--       on, as walking aboard does. A dedicated server answers `nil, "server"`.
-- Reasons: unavailable unknown nointerior notloaded client server noplayer failed.
--------------------------------------------------------------------------
API.EXIT_CLEAR = 0.8     -- tiles between the hull's flank and the exit spot

local function unitIn(animalId)
    local tid, idx = API.unitOf(animalId)
    if tid == nil then return nil end
    local rec = anyRecord(tid)
    if not rec then return nil end
    return rec, idx, (rec.units and rec.units[idx]) or nil
end

-- the car's frame for placing things in it: the drawn pose (u.pose, turned for `f`) where this
-- process draws, else the physical one turned the same way
local framePose = {}
function API.carFrame(rec, idx, u)
    local p = (u and API.mode() ~= "server" and not u.wreck and u.pose) or unitPhysPose(rec, idx, u)
    if not (p and p.x) then return nil end
    local s = (u and u.f == true) and -1 or 1
    framePose.x, framePose.y, framePose.z = p.x, p.y, p.z or 0
    framePose.dirX, framePose.dirY = (p.dirX or 1) * s, (p.dirY or 0) * s
    return framePose
end

local scratchBoard = {}
function API.carBoardPoint(animalId, out)
    if not API.available() then return nil, "unavailable" end
    local rec, idx, u = unitIn(animalId)
    if not rec then return nil, "unknown" end
    local I = RR and RR.CarInterior
    local g = I and u and I.geom(u.kind)
    if not g then return nil, "nointerior" end
    local pose = API.carFrame(rec, idx, u)
    if not pose then return nil, "notloaded" end
    local lu, lw = 0, 0
    local isEnd = I.isEnd and I.isEnd(g)
    if isEnd and I.pushFurniture then lu, lw = I.pushFurniture(g, 0, 0) end
    out = out or scratchBoard
    out.x, out.y = I.toWorld(pose, lu, lw)
    if isEnd and I.standZ then out.z = I.standZ(g, pose, lu, lw) else out.z = I.deckZ(g, pose) end
    out.u, out.w, out.kind = lu, lw, u.kind
    return out
end

-- is (x, y) clear of every vehicle this process can see (each box padded by `pad`)? The API's own
-- two lists, trains and standing cuts -- the same vehicles units() describes.
local function boxesClear(list, x, y, pad)
    local Body = RR.Body
    for _, r in ipairs(list) do
        if type(r) == "table" and not r.ghost then
            local n = Body.trainUnits(r)
            for i = 1, n do
                local p = unitPhysPose(r, i, r.units and r.units[i] or nil)
                local g = Body.trainGauge(r, i)
                if p and g and Body.containsBox(p, g.hl + pad, g.wl + pad, x, y) then return false end
            end
        end
    end
    return true
end
local function clearOfVehicles(x, y, pad)
    local Body = RR and RR.Body
    if not (Body and Body.trainGauge and Body.containsBox) then return true end
    local list = sourceList()
    if list and not boxesClear(list, x, y, pad) then return false end
    local cl = cutList()
    if cl and not boxesClear(cl, x, y, pad) then return false end
    return true
end

local scratchExit = {}
local scratchExitLk = {}
function API.carExitPoint(animalId, side, out)
    if not API.available() then return nil, "unavailable" end
    out = out or scratchExit
    local Body = RR and RR.Body
    local rec, idx, u = unitIn(animalId)
    local px, py, pz, fx, fy, kind
    if rec then
        local p = unitPhysPose(rec, idx, u)
        if not (p and p.x) then return nil, "notloaded" end
        px, py, pz, fx, fy = p.x, p.y, p.z or 0, p.dirX or 1, p.dirY or 0
        kind = (u and u.kind) or "loco"
    else
        local lk, why = API.lastKnown(animalId, scratchExitLk)
        if not lk then return nil, why end
        px, py, pz, fx, fy, kind = lk.x, lk.y, lk.z or 0, lk.dirX or 1, lk.dirY or 0, lk.kind
    end
    local g = Body and Body.unitGauge and Body.unitGauge({ kind = kind }, 0.7) or nil
    if kind == "loco" and Body and Body.extents then
        local _, wid = Body.extents(0.7)
        g = { wl = wid * 0.5 }
    end
    local half = (g and g.wl) or 1.5
    local dist = half + API.EXIT_CLEAR
    -- the order of the two flanks: the one asked for; else a door that is open on it first.
    -- A flank is a side of the ROUTE frame; a door's side is in the car's DRAWN frame, which a
    -- car turned end for end (`f`) mirrors.
    local order = { 1, -1 }
    if side == 1 or side == -1 then
        order = { side }
    else
        local D = RR and RR.CarDoor
        if rec and u and D and D.passable then
            local f = (u.f == true) and -1 or 1
            if D.passable(u, -1) and not D.passable(u, 1) then order = { -f, f }
            elseif D.passable(u, 1) then order = { f, -f } end
        end
    end
    out.blocked = nil
    for _, s in ipairs(order) do
        -- (u, w) -> world as RR_CarInterior.toWorld: x = u*fx + w*fy, y = u*fy - w*fx
        local x, y = px + s * dist * fy, py - s * dist * fx
        if not rec or clearOfVehicles(x, y, 0.3) then
            out.x, out.y, out.z, out.side = x, y, pz, s
            return out
        end
    end
    -- both flanks blocked (cars on the tracks either side): the first one anyway, and say so
    local s = order[1]
    out.x, out.y, out.z, out.side = px + s * dist * fy, py - s * dist * fx, pz, s
    out.blocked = true
    return out
end

function API.boardCar(animalId, player)
    if not API.available() then return nil, "unavailable" end
    local s = API._source
    if not (s and s.boardCar) then return nil, (API.mode() == "server") and "server" or "failed" end
    local ok, a, b = pcall(s.boardCar, animalId, player)
    if not ok then return nil, "failed" end
    return a, b
end

function API.leaveCar(player)
    if not API.available() then return nil, "unavailable" end
    local s = API._source
    if not (s and s.leaveCar) then return nil, (API.mode() == "server") and "server" or "failed" end
    local ok, a, b = pcall(s.leaveCar, player)
    if not ok then return nil, "failed" end
    return a, b
end

--------------------------------------------------------------------------
-- locate(x, y, opts, out) -> out { routeId, distance, offTrack, x, y, z }
--
-- A world point to a route distance. `opts.routeId` picks the route; with none, all
-- REGISTERED routes are tried and the nearest rail wins.
--
-- This answers the question a consumer asks once, at load. It is offered so nobody
-- has to reimplement the projection -- but the distance it returns is a number on
-- the REGISTERED route, and a train that has gone through a switch is measured on a
-- graph-built one. Do not compare the two. `nearestTrain` takes a world point for
-- exactly this reason and does its own projection per train, against that train's
-- own route.
--------------------------------------------------------------------------
function API.locate(x, y, opts, out)
    local Routes = RR and RR.Routes
    if not Routes then return nil end
    local wantId = opts and opts.routeId

    out = out or scratchLoc
    local bestOff = nil
    local ids = wantId and { wantId } or Routes.ids()
    for i = 1, #ids do
        local id = ids[i]
        local route = Routes.get(id)
        if route then
            local p = API.projectPoint(route, x, y, scratchProbe)
            if p and (bestOff == nil or p.offTrack < bestOff) then
                bestOff = p.offTrack
                out.routeId  = id
                out.distance = p.distance
                out.offTrack = p.offTrack
                out.x, out.y, out.z = p.x, p.y, p.z
            end
        end
    end
    if bestOff == nil then return nil end
    return out
end

--------------------------------------------------------------------------
-- nearestTrain(x, y, opts, out) -> out, or nil when nothing qualifies.
--
-- THE ONE CALL A LEVEL CROSSING NEEDS. Pass the world point of the crossing every
-- tick -- not a distance you cached at load -- and the projection is done against
-- whichever route each train is actually on, so the answer survives a switch throw
-- and a re-anchor with no work by the caller.
--
--   opts.routeId          only trains on this route (or built from it). nil = any.
--   opts.maxRange         ignore anything further than this many tiles away.
--   opts.includeDerailed  a wreck counts as a train (default false: a derailed
--                         locomotive is off the rails and is never going to arrive).
--   opts.approachingOnly  only a train that is closing on the point.
--
-- Nearest is by `range` -- distance to the nearest part of the train, not to its
-- centre -- so a long consist standing on the crossing beats a light engine a
-- hundred tiles off, which is the answer a crossing wants.
--------------------------------------------------------------------------
function API.nearestTrain(x, y, opts, out)
    local list, s = sourceList()
    if not list then return nil end
    x, y = tonumber(x), tonumber(y)
    if not (x and y) then return nil end

    local wantId       = opts and opts.routeId
    local maxRange     = opts and opts.maxRange
    local withDerailed = opts and opts.includeDerailed
    local onlyApproach = opts and opts.approachingOnly

    out = out or scratchNear
    local bestRange, found = nil, false

    for i = 1, #list do
        local rec = list[i]
        if type(rec) == "table"
           and (withDerailed or not rec.derailed)
           and routeMatches(rec, wantId) then
            local probe = API.relate(rec, sizeOf(s, rec), x, y, scratchProbe)
            if probe
               and (not maxRange or probe.range <= maxRange)
               and (not onlyApproach or probe.approaching)
               and (bestRange == nil or probe.range < bestRange) then
                bestRange = probe.range
                found = true
                -- WIPE BEFORE COPYING. `out` is reused between calls, and a field
                -- that is legitimately NIL this time -- `eta` on a stopped train is
                -- the one that bites -- is simply absent from `probe`, so a plain
                -- copy would leave the PREVIOUS call's number standing. A crossing
                -- reading a stale eta would count down to an arrival that is not
                -- coming. Assigning nil to live keys during pairs() is legal.
                for k in pairs(out) do out[k] = nil end
                for k, val in pairs(probe) do out[k] = val end
            end
        end
    end

    if not found then return nil end
    return out
end

--------------------------------------------------------------------------
-- SEATS AND GEOMETRY (2026-10-08). Asked for by two locomotive-interior mods
-- (Railroader RV, Mano's RV Interior) that were reading RR.Ride, RR.Body and the
-- server's seat tables directly. Docs: PUBLIC_API.md section 3.8.
--
-- Two of these READ (riderState, seatOf, locomotiveGeometry) and follow every rule of
-- this file. Two ACT (assignRider, releaseRider), and the header's "it never writes" is
-- true of them in the only sense that matters: nothing here writes. Each is handed to
-- the adapter of the process that OWNS the seats -- singleplayer's client adapter, or
-- the dedicated server's -- and a connected client is refused, because it owns nothing.
-- That is policy layer 4 of PUBLIC_API.md section 10: an action as a player's request,
-- passing the owner's rules, never around them.
--
-- The adapter may supply, in the source descriptor:
--   idOf(rec)                 -> animal id              (singleplayer records carry none)
--   seatOf(rec, player)       -> role, seatIndex | nil  (default: rec.driver/passengers)
--   passengerSeats(rec)       -> how many passenger seats (default #RR.Body.PASSENGER_SEATS)
--   assign(rec, player, role, seatIndex) -> result | nil, reason
--   release(rec, player)                 -> result | nil, reason
--------------------------------------------------------------------------

-- MOUNT_REACH: the E key's reach off her hull, in tiles. RR_Ride owns the number
-- (RR.Ride.MOUNT_REACH) and is preferred; this copy is what a process without RR_Ride
-- -- the dedicated server -- answers with, and the suite holds the two equal.
API.MOUNT_REACH = 2.0

-- record(id) -> the record in this process's list with that id, or nil.
local function record(id)
    if id == nil then return nil end
    local list, s = sourceList()
    if not list then return nil end
    for i = 1, #list do
        local rec = list[i]
        if type(rec) == "table" and API.idOf(rec) == id then return rec, s end
    end
    return nil, s
end

local function onlineIdOf(player)
    if player == nil then return nil end
    local ok, id = pcall(function() return player:getOnlineID() end)
    if ok then return id end
    return nil
end

-- The default seat reading: the networked fields, which the server and a connected
-- client both hold (driver = online id, passengers = online id -> seat 1..n).
local function seatFromFields(rec, player)
    local oid = onlineIdOf(player)
    if oid == nil then return nil end
    if rec.driver ~= nil and rec.driver == oid then return "driver", 0 end
    local p = rec.passengers and rec.passengers[oid]
    if p ~= nil then return "passenger", tonumber(p) end
    return nil
end

local function seatIn(s, rec, player)
    if s and s.seatOf then
        local ok, role, seat = pcall(s.seatOf, rec, player)
        if ok then return role, seat end
        return nil
    end
    return seatFromFields(rec, player)
end

--------------------------------------------------------------------------
-- riderState(id, player, out) -> out { role, seatIndex } | nil, reason
--
--   role "driver" (seatIndex 0) | "passenger" (1..n) | "outside" (seatIndex nil).
-- nil only when this process cannot answer: reason "unavailable" (no source bound) or
-- "unknown" (no locomotive with that id is visible HERE -- on a connected client a
-- distant one simply is not, see section 6). On a connected client the answer is a
-- snapshot for DISPLAY; a decision that changes the world is the server's.
--------------------------------------------------------------------------
local scratchRider = {}
function API.riderState(id, player, out)
    if not API.available() then return nil, "unavailable" end
    local rec, s = record(id)
    if not rec then return nil, "unknown" end
    out = out or scratchRider
    local role, seat = seatIn(s, rec, player)
    if role then
        out.role, out.seatIndex = role, seat
    else
        out.role, out.seatIndex = "outside", nil
    end
    return out
end

--------------------------------------------------------------------------
-- seatOf(player, out) -> out { id, role, seatIndex } | nil
-- Which locomotive this player sits in, if any visible one. nil = not aboard anything
-- this process can see.
--------------------------------------------------------------------------
local scratchSeat = {}
function API.seatOf(player, out)
    local list, s = sourceList()
    if not list then return nil end
    for i = 1, #list do
        local rec = list[i]
        if type(rec) == "table" then
            local role, seat = seatIn(s, rec, player)
            if role then
                out = out or scratchSeat
                out.id, out.role, out.seatIndex = API.idOf(rec), role, seat
                return out
            end
        end
    end
    return nil
end

--------------------------------------------------------------------------
-- locomotiveGeometry(id, x, y, out) -> out | nil, reason
--
--   hullDistanceTiles   from (x, y) to the nearest point of her DRAWN hull, 0 inside.
--                       nil when x/y are not given.
--   mountReachTiles     the reach E boards within, measured the same way. Compare the
--                       two; do not copy the number, it is ours to change.
--   passengerSeatCount  passenger seats (0 in singleplayer, which has one seat).
--   seatPositions       [0] the driver, [1..n] the passengers: { x, y, z } world points,
--                       z in LEVELS (the cab floor, most of a level up).
--
-- DERIVED LOCALLY, not sent on the wire: every process with the record has the pose
-- and the model. Measured from the LOGIC pose -- the one E's reach uses -- and not the
-- render pose `view()` prefers, so a menu built on this agrees with the key. Tables
-- are reused; pass your own `out` to keep them.
--------------------------------------------------------------------------
local scratchGeom = { seatPositions = {} }
function API.locomotiveGeometry(id, x, y, out)
    if not API.available() then return nil, "unavailable" end
    local rec, s = record(id)
    if not rec then return nil, "unknown" end
    local pose = API.logicPoseOf(rec)
    if not pose then return nil, "nopose" end
    local Body = RR and RR.Body
    if not (Body and Body.hullDistance and Body.seatWorld) then return nil, "unavailable" end
    local size = sizeOf(s, rec)

    out = out or scratchGeom
    out.seatPositions = out.seatPositions or {}
    x, y = tonumber(x), tonumber(y)
    if x and y then
        out.hullDistanceTiles = (Body.hullDistance(pose, size, x, y))
    else
        out.hullDistanceTiles = nil
    end
    out.mountReachTiles = (RR.Ride and RR.Ride.MOUNT_REACH) or API.MOUNT_REACH

    local n
    if s and s.passengerSeats then
        local ok, k = pcall(s.passengerSeats, rec)
        if ok then n = tonumber(k) end
    end
    if n == nil then n = Body.PASSENGER_SEATS and #Body.PASSENGER_SEATS or 0 end
    out.passengerSeatCount = n

    local seats = out.seatPositions
    for k = 0, n do
        local sx, sy, sz = Body.seatWorld(pose, size, k)
        local slot = seats[k]
        if type(slot) ~= "table" then slot = {}; seats[k] = slot end
        slot.x, slot.y, slot.z = sx, sy, sz
    end
    for k = #seats, n + 1, -1 do seats[k] = nil end
    return out
end

--------------------------------------------------------------------------
-- assignRider(id, player, role, seatIndex) -> { role, seatIndex, position } | nil, reason
-- releaseRider(id, player)                 -> { role, seatIndex }           | nil, reason
--
-- Seat lifecycle for a mod that moves the player somewhere else (an interior) and back.
-- AUTHORITATIVE PROCESS ONLY: singleplayer, or the dedicated server. A connected client
-- gets nil, "client" -- it owns no seat, and the server is where the call belongs.
--
-- NEITHER MOVES THE PLAYER on his own client; that is the caller's job, and `position`
-- is where the seat is. Railroader does its own bookkeeping and nothing else: the seat,
-- the controls, the seat claim, the start latch, the horn, the player's seated flags,
-- the client's binding (told by a server command BEFORE the next snapshot, so it never
-- puts him down beside the locomotive), and a resync.
--
-- SPEED IS NOT A GATE HERE, and that is a decision (owner, 2026-10-08), not a bypass.
-- The stop-to-leave rule exists so that we never put a body on the ground beside 114 t
-- in motion; a seat released for an interior does not. The rule kept instead is that
-- AN EMPTY CAB BRAKES: a driver released on the move leaves her throttle closed and the
-- brake full on, in both modes, so she comes to a stand on her own.
--
-- Reasons: "unavailable" "unknown" "client" "notseated" "aboard" "badrole" "badseat"
--          "seattaken" "seatsfull" "noseat" "failed".
-- The result tables are YOURS (fresh each call; these are rare).
--------------------------------------------------------------------------
function API.assignRider(id, player, role, seatIndex)
    if not API.available() then return nil, "unavailable" end
    if role ~= "driver" and role ~= "passenger" then return nil, "badrole" end
    if seatIndex ~= nil then
        seatIndex = tonumber(seatIndex)
        if not seatIndex then return nil, "badseat" end
        if role == "driver" and seatIndex ~= 0 then return nil, "badseat" end
        if role == "passenger" and seatIndex < 1 then return nil, "badseat" end
    end
    local rec, s = record(id)
    if not rec then return nil, "unknown" end
    if not (s and s.assign) then return nil, "client" end
    local ok, res, why = pcall(s.assign, rec, player, role, seatIndex)
    if not ok then
        print("[Railroader] RR.API.assignRider threw: " .. tostring(res))
        return nil, "failed"
    end
    return res, why
end

function API.releaseRider(id, player)
    if not API.available() then return nil, "unavailable" end
    local rec, s = record(id)
    if not rec then return nil, "unknown" end
    if not (s and s.release) then return nil, "client" end
    local ok, res, why = pcall(s.release, rec, player)
    if not ok then
        print("[Railroader] RR.API.releaseRider threw: " .. tostring(res))
        return nil, "failed"
    end
    return res, why
end

--------------------------------------------------------------------------
-- MENU EXTENSION POINTS (2026-10-08): onBoardMenu(fn) / onCabMenu(fn).
--
-- Policy layer 3 of PUBLIC_API.md section 10: another mod ADDS to our radials and never
-- replaces them. Asked for by Railroader RV, whose "refill" action could not be offered
-- because E boards in one press whenever there is only one seat to give (RR_BoardMenu:
-- one offer is not a choice) -- and by two mods that override RR.CabMenu.show to get a
-- slice into the cab radial, which this replaces.
--
--   fn(train, player, add)   called each time that radial is BUILT, never per tick.
--     train   a view() of the locomotive (yours to keep)
--     player  the IsoPlayer opening it
--     add(label, icon, onSelect, arg)
--             label     string, already translated
--             icon      a texture path ("media/ui/...png") or a Texture, or nil
--             onSelect  function(trainId, player, arg), called when the slice is picked
--
-- THE RULE THAT MAKES onBoardMenu WORTH HAVING: if any hook adds an entry, the E radial
-- opens even with one seat to give; if none does, E boards in one press exactly as before.
-- So an addon with nothing to offer here costs nobody a key press.
--
-- Safety, because it is somebody else's code inside our menu: every hook and every
-- onSelect runs in pcall, a hook that throws is reported ONCE and costs only its own
-- entries, and at most MENU_MAX entries are taken per radial so a misbehaving hook cannot
-- crowd the seats and "Leave the cab" off the wheel.
--------------------------------------------------------------------------
API.MENU_MAX = 6
API._menuHooks = { board = {}, cab = {} }
local menuWarned = {}

local function hookList(kind)
    return API._menuHooks[kind]
end

local function addHook(kind, fn)
    if type(fn) ~= "function" then return false end
    local list = hookList(kind)
    for i = 1, #list do if list[i] == fn then return true end end
    list[#list + 1] = fn
    return true
end

local function removeHook(kind, fn)
    local list = hookList(kind)
    for i = #list, 1, -1 do
        if list[i] == fn then table.remove(list, i); return true end
    end
    return false
end

function API.onBoardMenu(fn) return addHook("board", fn) end
function API.onCabMenu(fn)   return addHook("cab", fn) end
function API.offBoardMenu(fn) return removeHook("board", fn) end
function API.offCabMenu(fn)   return removeHook("cab", fn) end

--------------------------------------------------------------------------
-- menuEntries(kind, rec, player) -> array of { label, icon, onSelect, arg, trainId }
-- What the radial adapters (RR_BoardMenu, RR_CabMenu) call while building. A fresh list
-- each time: a radial is built on a key press, not sixty times a second.
--------------------------------------------------------------------------
function API.menuEntries(kind, rec, player)
    local entries = {}
    local list = hookList(kind)
    if not (list and #list > 0 and type(rec) == "table") then return entries end
    local s = API._source
    local train = API.view(rec, sizeOf(s, rec), {})
    local trainId = train and train.id
    local function add(label, icon, onSelect, arg)
        if #entries >= API.MENU_MAX then return false end
        if type(label) ~= "string" or label == "" or type(onSelect) ~= "function" then
            return false
        end
        entries[#entries + 1] = { label = label, icon = icon, onSelect = onSelect,
                                  arg = arg, trainId = trainId }
        return true
    end
    for i = 1, #list do
        local fn = list[i]
        local ok, err = pcall(fn, train, player, add)
        if not ok and not menuWarned[fn] then
            menuWarned[fn] = true
            print("[Railroader] RR.API." .. (kind == "cab" and "onCabMenu" or "onBoardMenu")
                  .. ": an addon's hook threw (" .. tostring(err) .. ") -- its entries are"
                  .. " missing, the rest of the menu is not. Reported once.")
        end
    end
    return entries
end

-- selectEntry(entry, player): what a slice calls when it is picked. pcall'd, reported.
function API.selectEntry(entry, player)
    if type(entry) ~= "table" or type(entry.onSelect) ~= "function" then return false end
    local ok, err = pcall(entry.onSelect, entry.trainId, player, entry.arg)
    if not ok then
        print("[Railroader] RR.API menu entry '" .. tostring(entry.label)
              .. "' threw when picked: " .. tostring(err))
    end
    return ok
end

--------------------------------------------------------------------------
-- ACTIONS AS A PLAYER'S REQUESTS (2026-10-19): requestBoard / requestThrowSwitch.
--
-- Policy layer 4 of PUBLIC_API.md section 10, and NOT assignRider's kind of action:
-- assignRider seats a man because an interior mod says so, skipping the rules a player
-- at the cab door meets. These two pass EXACTLY the rules the player's own key press
-- does -- the same reach off her hull, the same speed gate, the same seat rule, the same
-- "a train holds the points" -- and the same server authority. They never bypass one.
--
-- WHO ANSWERS. The rules live where the key's handler lives; this file only hands the
-- request to that adapter, as it does for the seat actions:
--   requestBoard        singleplayer: RR_Ride.board, E's own road, climbing bar included;
--                       connected client: the same road, which ASKS the server and takes
--                       its answer from the next snapshot -- so `true` means "requested",
--                       and a refusal arrives as the player's own halo, not as a return;
--                       dedicated server: the `board` command's own rules, for a player
--                       object the mod names (ServerTrain.boardRequest).
--   requestThrowSwitch  singleplayer: RR_SwitchMenu.throw, the ONE definition the menu's
--                       bar and the debug N key go through; dedicated server:
--                       ServerTrain.throwSwitch, the `switch` command's body; a connected
--                       client is refused ("client") -- it owns no points, and in this mod
--                       a client always asks.
--
-- NO WALK AND NO BAR FOR THE SWITCH, DELIBERATELY. A player heaves the lever for 2.5 s
-- because he is standing at the stand; a mod throwing points from a cab (what this was
-- promised for, 2026-09-19) is a different act, and a bar it cannot see would be a delay
-- it cannot explain. What is kept is every rule about the WORLD: the switch exists, the
-- state is a real one, and no train or standing cut holds the points. The range is the
-- mod's to decide -- it knows where its cab is.
--------------------------------------------------------------------------

--------------------------------------------------------------------------
-- edges(netId, out) -> array of { id, prefix, closed, nodes, x1, y1, z1, x2, y2, z2 } | nil, "unknown"
-- edgeNodes(edgeId, netId, out) -> array of { x, y, z } | nil, "unknown" | "closed"
--
-- Every edge of a net (`main` when nil): ours (`prefix` nil) and each registered mod's
-- (`prefix` its id), sorted by id; `nodes` is the node count and (x1..z2) its two ends. Asked for
-- by Mano (2026-10-21) to pick a switch leg from the edges that exist instead of reading
-- RR.TrackGraph.defs. A leg may name one of OUR edges or one of the mod's own (§3.12); another
-- mod's edges are listed for drawing, not for legs. A mod's CLOSED edge is registered as two
-- halves joined by an invisible joint (`<id>#a`, `<id>#b`): it is listed ONCE under its own id with
-- `closed = true`, and edgeNodes answers `closed` for it. Reads only; the tables are reused.
--------------------------------------------------------------------------
local edgeScratch = {}
local edgeNodeScratch = {}

local function edgeRow(out, n, id, prefix, closed, nodes, tail)
    local row = out[n]
    if type(row) ~= "table" then row = {}; out[n] = row end
    local a, b = nodes[1], tail or nodes[#nodes]
    row.id, row.prefix, row.closed = id, prefix, closed and true or false
    row.nodes = #nodes
    row.x1, row.y1, row.z1 = a and a.x, a and a.y, a and (a.z or 0)
    row.x2, row.y2, row.z2 = b and b.x, b and b.y, b and (b.z or 0)
    return row
end

function API.edges(netId, out)
    netId = netId or "main"
    local TG = RR and RR.TrackGraph
    if not (TG and TG.defs and TG.defs[netId]) then return nil, "unknown" end
    out = out or edgeScratch
    local n = 0
    local base = TG.baseEdges(netId)
    local ids = {}
    for id in pairs(base) do ids[#ids + 1] = id end
    table.sort(ids)
    for _, id in ipairs(ids) do
        n = n + 1
        edgeRow(out, n, id, nil, false, base[id])
    end
    for _, prefix in ipairs(TG.overlayPrefixes(netId)) do
        local ov = TG.overlay(netId, prefix)
        local oe = (ov and ov.edges) or {}
        local oids, halves = {}, {}
        for id in pairs(oe) do
            local root, half = tostring(id):match("^(.*)#([ab])$")
            if root then
                if not halves[root] then halves[root] = {}; oids[#oids + 1] = root end
                halves[root][half] = oe[id]
            else
                oids[#oids + 1] = id
            end
        end
        table.sort(oids)
        for _, id in ipairs(oids) do
            local h = halves[id]
            n = n + 1
            if h then
                local a, b = h.a or {}, h.b or {}
                local row = edgeRow(out, n, id, prefix, true, a)
                row.nodes = #a + math.max(0, #b - 1)
            else
                edgeRow(out, n, id, prefix, false, oe[id])
            end
        end
    end
    for k = #out, n + 1, -1 do out[k] = nil end
    return out
end

function API.edgeNodes(edgeId, netId, out)
    netId = netId or "main"
    local TG = RR and RR.TrackGraph
    if not (TG and TG.defs and TG.defs[netId]) or type(edgeId) ~= "string" then return nil, "unknown" end
    local all = TG.netEdges(netId)
    local nodes = all[edgeId]
    if not nodes then
        if all[edgeId .. "#a"] then return nil, "closed" end
        return nil, "unknown"
    end
    out = out or edgeNodeScratch
    for i = 1, #nodes do
        local p = out[i]
        if type(p) ~= "table" then p = {}; out[i] = p end
        p.x, p.y, p.z = nodes[i].x, nodes[i].y, nodes[i].z or 0
    end
    for k = #out, #nodes + 1, -1 do out[k] = nil end
    return out
end

--------------------------------------------------------------------------
-- switches(out) -> array of { netId, id, state, x, y, z }   (reused; pass `out` to keep)
-- switchState(netId, switchId) -> "normal" | "reverse" | nil (no such switch)
--
-- Every registered switch, by its authored id and the id of the net it belongs to --
-- which is also how it is saved (`rrSwitches`) and sent (the `switch` event), so the
-- pair is stable across saves and versions. Nets sorted, switches in authored order.
-- On a connected client the states are the server's, mirrored off the wire.
--------------------------------------------------------------------------
local switchScratch = {}
function API.switches(out)
    out = out or switchScratch
    local n = 0
    local TG = RR and RR.TrackGraph
    if TG and TG.defs then
        local nets = {}
        for netId in pairs(TG.defs) do nets[#nets + 1] = netId end
        table.sort(nets)
        for _, netId in ipairs(nets) do
            local d = TG.defs[netId]
            for _, sw in ipairs(d.switches or {}) do
              if not sw.joint then   -- a closed edge's invisible joint (RR_TrackExt) is not a lever
                n = n + 1
                local row = out[n]
                if type(row) ~= "table" then row = {}; out[n] = row end
                row.netId, row.id = netId, sw.id
                row.state = (d.states and d.states[sw.id]) or "normal"
                row.x = sw.at and sw.at.x
                row.y = sw.at and sw.at.y
                row.z = sw.at and (sw.at.z or 0)
              end
            end
        end
    end
    for k = #out, n + 1, -1 do out[k] = nil end
    return out
end

function API.switchState(netId, switchId)
    local TG = RR and RR.TrackGraph
    if not (TG and TG.defs and netId ~= nil and TG.defs[netId]) then return nil end
    for _, sw in ipairs(TG.defs[netId].switches or {}) do
        if sw.id == switchId then return TG.getState(netId, switchId) end
    end
    return nil
end

--------------------------------------------------------------------------
-- requestThrowSwitch(netId, switchId, state, player) -> true | nil, reason
--
--   state   "normal" (the through track) | "reverse" (the diverging track)
--   player  optional: the player it is done for -- he gets the halo a hand throw gives,
--           and on a server his client's `switch` event names him. nil = a mod.
--
-- Reasons: "unavailable" "badstate" "unknown" (no such net/switch here) "client"
--          "occupied" (a train or a standing cut holds the points) "failed".
-- A lever already in the asked position answers `true` and moves nothing.
--------------------------------------------------------------------------
function API.requestThrowSwitch(netId, switchId, state, player)
    if not API.available() then return nil, "unavailable" end
    if state ~= "normal" and state ~= "reverse" then return nil, "badstate" end
    local cur = API.switchState(netId, switchId)
    if cur == nil then return nil, "unknown" end
    local s = API._source
    if not (s and s.throwSwitch) then return nil, "client" end
    if cur == state then return true end
    local ok, res, why = pcall(s.throwSwitch, netId, switchId, state, player)
    if not ok then
        print("[Railroader] RR.API.requestThrowSwitch threw: " .. tostring(res))
        return nil, "failed"
    end
    if res then return true end
    return nil, why or "failed"
end

--------------------------------------------------------------------------
-- requestBoard(id, player, role) -> true | nil, reason
--
--   role  nil (any seat, the E key's own meaning) | "driver" | "passenger"
--
-- The player presses E at her door, as far as every rule is concerned: within the
-- E key's reach of her drawn hull, not already aboard, the seat the server gives. `true`
-- is "the request went the way E's would" -- in singleplayer the climbing bar runs and
-- he is seated when it ends; on a connected client the server answers in its snapshot
-- (a refusal reaches the player as his own halo); on a dedicated server he is seated at
-- once or refused here. On a client only the LOCAL player can be boarded ("notlocal").
--
-- Reasons: "unavailable" "unknown" "badrole" "noplayer" "notlocal" "aboard" "toofar"
--          "moving" (the server's speed gate) "seattaken" "seatsfull"
--          "noseat" (a passenger seat in singleplayer) "failed".
--------------------------------------------------------------------------
function API.requestBoard(id, player, role)
    if not API.available() then return nil, "unavailable" end
    if role ~= nil and role ~= "driver" and role ~= "passenger" then return nil, "badrole" end
    if player == nil then return nil, "noplayer" end
    local rec, s = record(id)
    if not rec then return nil, "unknown" end
    if not (s and s.board) then return nil, "unavailable" end
    local ok, res, why = pcall(s.board, rec, player, role)
    if not ok then
        print("[Railroader] RR.API.requestBoard threw: " .. tostring(res))
        return nil, "failed"
    end
    if res then return true end
    return nil, why or "failed"
end

--------------------------------------------------------------------------
-- NODES ALONG THE ROUTE (Task 3.E package C, the half that needs no third-party
-- track, 2026-10-19; PUBLIC_API 3.11).
--
-- Two reads promised to Mano (2026-09-19/25) for stations and signals, built on OUR
-- nodes ahead of his track (package B) and his tags (C1):
--
--   RR.API.nextNode(id, { maxDist = <tiles>, tag = <key>?, value = ?, dir = 1|-1? })
--   Events.OnRailroaderNodePassed(train, node, dir)       -- fired by the adapters
--
-- A NODE IS A VERTEX OF THE BUILT ROUTE the record rides -- the polyline RR_TrackGraph
-- materialised for her under the switch positions of the moment, the same object every
-- projection in this file is measured on (routeOf). It is NOT a node of the authored
-- file: through a switch the graph hands her a fresh polyline, and `index` on it means
-- nothing on any other route. What survives materialisation is the authored NAME
-- ("louisville", "cw_end", "s1_at" at a fork point); what does not is the `open` flag,
-- so -- exactly as RR_TrainEntity's broken-end rule -- that one is re-derived by
-- COORDINATE through RR.Obstacle.isOpenEndNear, and a switch's fork point by coordinate
-- against the net's own switch list. All of that lands in a `tags` table on the node
-- view, and ONLY OUR tags exist today (`name`, `open`, `switch`); C1 will put a mod's
-- own prefixed keys beside them, with no meaning given to them by us (PUBLIC_API 10,
-- layer 2). An unnamed node is a bend in the rails and nothing else.
--
-- `maxDist` IS MANDATORY. A route has up to 4096 vertices and a looped one has no end:
-- an unbounded "next station" is a walk over the whole map per call, sixty times a
-- second if somebody puts it in a tick. A caller who asks without a bound is told
-- `maxdist` rather than served slowly.
--
-- DIRECTION is the direction of TRAVEL: the sign of the speed while she moves, the
-- reverser while she stands (both are signed along the route -- RR_Drive applies the
-- reverser's sign to `v`), and with the reverser centred there is no "ahead", so the
-- answer is `nodir` unless the caller names one in `opts.dir`.
--
-- THE EVENT IS DERIVED FROM MILEAGE BETWEEN TWO TICKS and nothing else: a node is
-- passed when the record's `distance` reaches or crosses the node's own mileage --
-- the same arithmetic whichever process owns her, which is why the rule is here and
-- the adapters only fire. Three consequences, stated in the contract rather than
-- hidden:
--   * a route REPLACED under her (a switch throw, a reversal's re-anchor, a reload)
--     fires nothing: the mileage is re-parameterised and the old number means nothing
--     on the new polyline, so the first tick on a route only PRIMES;
--   * a jump of more than PASS_MAX_STEP tiles in one tick is a teleport or a re-anchor
--     and never a drive (29 m/s is under 3 tiles per server frame), and fires nothing;
--   * on a CONNECTED CLIENT the prediction may be rolled back across a node and then
--     cross it again, which fires that node twice (dir -1, then +1). The server never
--     does. An observation, not a guarantee -- and past the 100-tile window a client
--     is told nothing (section 6), so nothing fires there.
--
-- Nothing here writes to the world; `_apiNodeD` / `_apiNodeRoute` are this module's
-- own memo on the record, like `_apiSize`.
--------------------------------------------------------------------------
API.PASS_MAX_STEP   = 20     -- tiles per tick beyond which a mileage change is a re-base, not a drive
API.NODE_SWITCH_TOL = 0.5    -- tiles: a built node this close to a switch's fork point IS that fork
API.NODE_EPS        = 1e-3   -- a node at the record's own mileage is neither ahead nor passed

--------------------------------------------------------------------------
-- travelDir(rec) -> 1 | -1 | nil: which way "ahead" is, along the route.
--------------------------------------------------------------------------
function API.travelDir(rec)
    if type(rec) ~= "table" then return nil end
    local v = API.speedOf(rec)
    if v > API.NODE_EPS then return 1 elseif v < -API.NODE_EPS then return -1 end
    local r = tonumber(rec.reverser) or 0
    if r > 0 then return 1 elseif r < 0 then return -1 end
    return nil
end

-- The switch whose fork point this node is, by coordinate against the net's own list
-- (materialize names the point "<id>_at", but a name is a convention and the
-- coordinate is a fact).
local function switchAt(rec, x, y)
    local TG = RR and RR.TrackGraph
    if not (TG and TG.switches) then return nil end
    local netId = rec.baseId or rec.routeId
    if netId == nil then return nil end
    local list = TG.switches(netId)
    local tol2 = API.NODE_SWITCH_TOL * API.NODE_SWITCH_TOL
    for k = 1, #list do
        local sw = list[k]
        local at = sw and sw.at
        if at then
            local dx, dy = (at.x or 0) - x, (at.y or 0) - y
            if dx * dx + dy * dy <= tol2 then return sw.id end
        end
    end
    return nil
end

-- An authored broken rail end at this point (the flag does not survive materialize;
-- the coordinate does -- RR_Obstacle's rule, called and not copied).
local function openAt(x, y)
    local Ob = RR and RR.Obstacle
    if not (Ob and Ob.isOpenEndNear) then return nil end
    local okO, open = pcall(Ob.isOpenEndNear, x, y)
    if okO and open then return true end
    return nil
end

--------------------------------------------------------------------------
-- nodeView(rec, route, i, out) -> out { index, name, x, y, z, distance, tags }
--
-- `distance` is the node's mileage on THIS route (comparable with the record's own
-- `distance` and with nothing else). `ahead` / `toNose` / `dir` are filled by the two
-- callers below and cleared here, so a reused view never carries a stale one.
--------------------------------------------------------------------------
function API.nodeView(rec, route, i, out)
    if type(route) ~= "table" or type(route.nodes) ~= "table" then return nil end
    local p = route.nodes[i]
    if type(p) ~= "table" then return nil end
    out = out or {}
    local tags = out.tags
    if type(tags) ~= "table" then tags = {}; out.tags = tags end
    for k in pairs(tags) do tags[k] = nil end
    out.index    = i
    out.name     = p.name
    out.x, out.y = p.x, p.y
    out.z        = p.z or 0
    out.distance = (route.cum and route.cum[i]) or 0
    -- A MOD'S OWN TAGS (Task 3.E C1): stored on its nodes by RR.API.registerTrack, carried onto
    -- the built route by RR_TrackGraph, handed back here and given no meaning by us -- except
    -- `brake`, ours (the trip stop). Copied FIRST, so our three keys below are always ours.
    if type(p.tags) == "table" then
        for k, v in pairs(p.tags) do tags[k] = v end
    end
    tags.name    = p.name
    tags.open    = openAt(p.x, p.y)
    tags.switch  = switchAt(rec, p.x, p.y)
    out.ahead, out.toNose, out.dir = nil, nil, nil
    return out
end

-- aheadOf(route, c, d, dir, L): how far node mileage `c` lies ahead of `d` travelling
-- `dir`, wrapped onto a loop. <= NODE_EPS means "not ahead" (behind, or under her).
local function aheadOf(route, c, d, dir, L)
    local a = (dir > 0) and (c - d) or (d - c)
    if route.looped and L > 0 then
        a = a - math.floor(a / L) * L       -- floored on both VMs (Kahlua's % truncates)
    end
    return a
end

--------------------------------------------------------------------------
-- nextNode(id, opts, out) -> out | nil, reason
--
--   opts.maxDist   tiles along the route to look (REQUIRED)
--   opts.tag       only a node whose tags[tag] is set ("name", "open", "switch")
--   opts.value     ... and equals this (e.g. tag = "name", value = "louisville")
--   opts.dir       1 | -1 to look the other way than she travels
--
-- Reasons: unavailable unknown maxdist noroute nodir none. The view carries
-- `ahead` (tiles from her CENTRE, positive), `toNose` (from the drawn hull's end --
-- negative while the node is under her) and `dir`.
--------------------------------------------------------------------------
local scratchNext = {}

function API.nextNode(id, opts, out)
    if not API.available() then return nil, "unavailable" end
    local maxDist = (type(opts) == "table") and tonumber(opts.maxDist) or nil
    if not maxDist or maxDist <= 0 then return nil, "maxdist" end
    local rec, s = record(id)
    if not rec then return nil, "unknown" end
    local route, d = rec.route, tonumber(rec.distance)
    if type(route) ~= "table" or type(route.nodes) ~= "table"
       or type(route.cum) ~= "table" or d == nil then
        return nil, "noroute"
    end
    local dir = opts.dir
    if dir ~= 1 and dir ~= -1 then dir = API.travelDir(rec) end
    if dir == nil then return nil, "nodir" end

    local n = route.count or #route.nodes
    local L = route.length or 0
    local tag, value = opts.tag, opts.value
    out = out or scratchNext
    local best, bestA
    for i = 1, n do
        local c = route.cum[i]
        if c then
            local a = aheadOf(route, c, d, dir, L)
            if a > API.NODE_EPS and a <= maxDist and (bestA == nil or a < bestA) then
                if tag == nil then
                    best, bestA = i, a
                else
                    local nv = API.nodeView(rec, route, i, out)
                    local tv = nv and nv.tags[tag]
                    if tv ~= nil and (value == nil or tv == value) then best, bestA = i, a end
                end
            end
        end
    end
    if not best then return nil, "none" end
    local nv = API.nodeView(rec, route, best, out)
    nv.ahead  = bestA
    nv.toNose = bestA - API.halfLengthOf(sizeOf(s, rec))
    nv.dir    = dir
    return nv
end

--------------------------------------------------------------------------
-- nodesPassed(rec, out) -> count, dir
--
-- The nodes whose mileage the record reached or crossed since the previous call,
-- in order of travel, as node views in out[1..count] (`ahead` = tiles from where she
-- was at the previous call); `dir` is the direction of that travel. 0 on the first
-- call for a route (priming), on a stand, and on a re-base (see the header). The
-- adapters call this once per record per tick and fire the event per entry; a
-- consumer never needs to.
--------------------------------------------------------------------------
local scratchPassed = {}
local passIdx, passA = {}, {}

function API.nodesPassed(rec, out)
    out = out or scratchPassed
    if type(rec) ~= "table" then return 0, nil end
    local route, d = rec.route, tonumber(rec.distance)
    if type(route) ~= "table" or type(route.nodes) ~= "table"
       or type(route.cum) ~= "table" or d == nil then
        rec._apiNodeRoute, rec._apiNodeD = nil, nil
        return 0, nil
    end
    local d0 = rec._apiNodeD
    if rec._apiNodeRoute ~= route or d0 == nil then
        rec._apiNodeRoute, rec._apiNodeD = route, d        -- primed; a fresh route fires nothing
        return 0, nil
    end
    rec._apiNodeD = d
    local step = API.alongGap(route, d, d0)                 -- signed; the short way round a loop
    local absStep = (step < 0) and -step or step
    if absStep <= API.NODE_EPS or absStep > API.PASS_MAX_STEP then return 0, nil end
    local dir = (step > 0) and 1 or -1

    local n = route.count or #route.nodes
    local L = route.length or 0
    local count = 0
    for i = 1, n do
        local c = route.cum[i]
        if c then
            local a = aheadOf(route, c, d0, dir, L)
            if a > API.NODE_EPS and a <= absStep + API.NODE_EPS then
                -- insertion by `a`, on two reused number arrays: nothing allocates
                count = count + 1
                local k = count
                while k > 1 and passA[k - 1] > a do
                    passIdx[k], passA[k] = passIdx[k - 1], passA[k - 1]
                    k = k - 1
                end
                passIdx[k], passA[k] = i, a
            end
        end
    end
    for k = 1, count do
        local nv = API.nodeView(rec, route, passIdx[k], out[k])
        out[k] = nv
        nv.ahead = passA[k]
        nv.dir   = dir
    end
    for k = #out, count + 1, -1 do out[k] = nil end
    return count, dir
end

--------------------------------------------------------------------------
-- routeIds(out) -> the ids a consumer may pass as opts.routeId. Registered routes
-- only: a graph-built through-route is not a thing anyone can name.
--------------------------------------------------------------------------
function API.routeIds(out)
    out = out or {}
    for i = #out, 1, -1 do out[i] = nil end
    local Routes = RR and RR.Routes
    if not Routes then return out end
    local ids = Routes.ids()
    for i = 1, #ids do out[i] = ids[i] end
    return out
end

--------------------------------------------------------------------------
-- YOUR OWN TRACK (Task 3.E package B, PUBLIC_API §3.12; docs/TRACK_EXTENSION_DESIGN.md).
--
-- registerTrack(prefix, def)  -> true | nil, reason, detail
-- unregisterTrack(prefix)     -> true | nil, reason
-- trackPrefixes()             -> { prefix, ... }
--
-- Layer 2 of §10: DECLARED configuration, validated, merged into our net `main` under your
-- prefix. Re-registering REPLACES your prefix whole and never touches ours or another mod's.
-- Refused on a connected client ("client"): the server registers and sends it to everyone.
-- Register from Events.OnRailroaderRegisterTrack (before any train is placed) or at any time
-- later -- every train and cut then re-anchors from where it stands, and never moves.
--------------------------------------------------------------------------
function API.registerTrack(prefix, def)
    local TR = RR and RR.TrackReg
    if not TR then return nil, "unavailable" end
    return TR.register(prefix, def)
end

function API.unregisterTrack(prefix)
    local TR = RR and RR.TrackReg
    if not TR then return nil, "unavailable" end
    return TR.unregister(prefix)
end

function API.trackPrefixes()
    local TR = RR and RR.TrackReg
    if not TR then return {} end
    return TR.prefixes()
end

RR = RR or {}
RR.API = API

return API
