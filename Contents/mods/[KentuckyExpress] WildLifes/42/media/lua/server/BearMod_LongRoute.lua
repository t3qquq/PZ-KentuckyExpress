-- Optional hierarchical route guidance for long bear retreats.
--
-- The world-map forest index chooses the final habitat.  When Navigator is
-- enabled, its public road-graph API only supplies coarse long-distance
-- guidance; BearMod's collision-aware short A* remains responsible for every
-- actual movement segment.  Crazy Bear therefore stays fully standalone.

BearMod = BearMod or {}
BearMod.LongRoute = BearMod.LongRoute or {}
BearMod.LongRoute.Cache = BearMod.LongRoute.Cache or {}
BearMod.LongRoute.NavigatorChecked = BearMod.LongRoute.NavigatorChecked or false
BearMod.LongRoute.NavigatorPreloaded = BearMod.LongRoute.NavigatorPreloaded or false
BearMod.LongRoute.NavigatorPreloadAttempted =
    BearMod.LongRoute.NavigatorPreloadAttempted or false
BearMod.LongRoute.NavigatorFailureDiagnosed =
    BearMod.LongRoute.NavigatorFailureDiagnosed or false
BearMod.WorldForest = BearMod.WorldForest or {}
BearMod.WorldForest.NearestCache = BearMod.WorldForest.NearestCache or {}
BearMod.WorldForest.RejectedDestinations =
    BearMod.WorldForest.RejectedDestinations or {}
BearMod.WorldForest.ClusterEntryCache =
    BearMod.WorldForest.ClusterEntryCache or {}
BearMod.WorldForest.EntryPlans = BearMod.WorldForest.EntryPlans or {}
BearMod.WorldForest.LocalGatePlans = BearMod.WorldForest.LocalGatePlans or {}
BearMod.WorldForest.DecodedCellCache =
    BearMod.WorldForest.DecodedCellCache or {}
BearMod.WorldForest.DecodedCellCacheOrder =
    BearMod.WorldForest.DecodedCellCacheOrder or {}
BearMod.WorldWater = BearMod.WorldWater or {}

-- Gameplay deadlines must share Behaviour's pause/fast-forward aware clock.
-- Keep getTimestampMs() below only for measuring computation cost.
function BearMod.LongRoute.gameplayNow(now)
    if tonumber(now) then return tonumber(now) end
    if BearMod.Clock and BearMod.Clock.now then return BearMod.Clock.now() end
    return getTimestampMs()
end

function BearMod.WorldWater.index()
    return BearModWaterIndex
end

function BearMod.WorldWater.bitSet(encoded, bitIndex)
    local digitIndex = math.floor(bitIndex / 4) + 1
    local chunkSize = 225
    local chunkIndex = math.floor((digitIndex - 1) / chunkSize) + 1
    local chunkDigit = math.fmod(digitIndex - 1, chunkSize) + 1
    local chunk = type(encoded) == "table" and encoded[chunkIndex] or encoded
    if type(chunk) ~= "string" then return false end
    local digit = tonumber(string.sub(chunk, chunkDigit, chunkDigit), 16) or 0
    local divisor = 2 ^ (3 - math.fmod(bitIndex, 4))
    return math.floor(digit / divisor) % 2 == 1
end

function BearMod.WorldWater.contains(x, y)
    local index = BearMod.WorldWater.index()
    if not index or not index.cells then return false, false end
    local cellSize = tonumber(index.cellSize) or 300
    local resolution = tonumber(index.resolution) or 5
    local cellX, cellY = math.floor(x / cellSize), math.floor(y / cellSize)
    if cellX < (tonumber(index.minCellX) or cellX)
            or cellX > (tonumber(index.maxCellX) or cellX)
            or cellY < (tonumber(index.minCellY) or cellY)
            or cellY > (tonumber(index.maxCellY) or cellY) then
        return false, false
    end
    local encoded = index.cells[tostring(cellX) .. ":" .. tostring(cellY)]
    if not encoded then return false, true end
    local side = math.floor(cellSize / resolution)
    local localX = math.floor((x - cellX * cellSize) / resolution)
    local localY = math.floor((y - cellY * cellSize) / resolution)
    localX = math.max(0, math.min(side - 1, localX))
    localY = math.max(0, math.min(side - 1, localY))
    return BearMod.WorldWater.bitSet(encoded, localY * side + localX), true
end

-- This uses static world-map water polygons, so an unloaded river or lake can
-- invalidate a Navigator-to-forest connector before the bear starts moving.
function BearMod.WorldWater.connectorBarrier(finalRoadPoint, destination)
    if not finalRoadPoint or not destination then return nil end
    local dx, dy = destination.x - finalRoadPoint.x,
        destination.y - finalRoadPoint.y
    local distance = math.sqrt(dx * dx + dy * dy)
    if distance < 1 then return nil end
    local index = BearMod.WorldWater.index()
    local resolution = tonumber(index and index.resolution) or 5
    local steps = math.max(1, math.ceil(distance / math.max(1, resolution * 0.5)))
    local waterRun, longestWaterRun, covered = 0, 0, 0
    for i = 1, steps - 1 do
        local ratio = i / steps
        local water, known = BearMod.WorldWater.contains(
            finalRoadPoint.x + dx * ratio,
            finalRoadPoint.y + dy * ratio)
        if known then
            covered = covered + 1
            if water then
                waterRun = waterRun + 1
                longestWaterRun = math.max(longestWaterRun, waterRun)
            else
                waterRun = 0
            end
        else
            waterRun = 0
        end
    end
    if covered > 0 and longestWaterRun >= 2 then return "indexed_water" end
    return nil
end

function BearMod.WorldForest.rejectedForBear(bear, now)
    if not bear then return nil end
    now = BearMod.LongRoute.gameplayNow(now)
    local id = bear:getAnimalID()
    local entries = BearMod.WorldForest.RejectedDestinations[id]
    if not entries then return nil end
    local kept = {}
    for i = 1, #entries do
        if now < (entries[i].expiresAt or 0) then
            kept[#kept + 1] = entries[i]
        end
    end
    BearMod.WorldForest.RejectedDestinations[id] =
        #kept > 0 and kept or nil
    return #kept > 0 and kept or nil
end

function BearMod.WorldForest.isRejected(bear, destination, now)
    if not bear or not destination then return false end
    local entries = BearMod.WorldForest.rejectedForBear(bear, now)
    if not entries then return false end
    for i = 1, #entries do
        local entry = entries[i]
        local dx, dy = destination.x - entry.x, destination.y - entry.y
        if dx * dx + dy * dy <= (entry.radius or 0) ^ 2 then
            return true, entry.reason
        end
    end
    return false
end

-- Candidate scans already clean the rejection list once.  Reusing that list
-- avoids a timestamp lookup, animal-ID lookup, allocation and list rewrite for
-- every forest point considered by worldmap_nearest.
function BearMod.WorldForest.isRejectedInEntries(entries, x, y)
    if not entries then return false end
    for i = 1, #entries do
        local entry = entries[i]
        local dx, dy = x - entry.x, y - entry.y
        if dx * dx + dy * dy <= (entry.radius or 0) ^ 2 then
            return true, entry.reason
        end
    end
    return false
end

function BearMod.WorldForest.rejectDestination(bear, destination, reason, now)
    if not bear or not destination then return false end
    now = BearMod.LongRoute.gameplayNow(now)
    local cfg = BearMod.RETREAT or {}
    local id = bear:getAnimalID()
    local entries = BearMod.WorldForest.rejectedForBear(bear, now) or {}
    entries[#entries + 1] = {
        x = destination.x, y = destination.y,
        radius = math.max(10,
            tonumber(cfg.forestRejectedDestinationRadius) or 35),
        reason = tostring(reason or "unreachable_connector"),
        expiresAt = now + math.max(10000,
            tonumber(cfg.forestRejectedDestinationMs) or 120000),
    }
    while #entries > 8 do table.remove(entries, 1) end
    BearMod.WorldForest.RejectedDestinations[id] = entries
    -- The next lookup checks this bear's rejection list before using its
    -- cached destination. Do not flush every bear's cache here.
    if BearMod.LongRoute and BearMod.LongRoute.Cache then
        BearMod.LongRoute.Cache[id] = nil
    end
    if BearMod.isDebug("AI") or BearMod.isDebug("HEALTH") then
        print(string.format(
            "BMRETREAT id=%s phase=forest_rejected reason=%s goal=%.1f,%.1f radius=%.1f",
            tostring(id), tostring(reason or "unreachable_connector"),
            destination.x, destination.y, entries[#entries].radius))
    end
    return true
end

function BearMod.LongRoute.distance(ax, ay, bx, by)
    local dx, dy = bx - ax, by - ay
    return math.sqrt(dx * dx + dy * dy)
end

function BearMod.LongRoute.roadSegmentMap()
    local roads = BearMod.LongRoute.NavigatorRoads
    if not roads or type(roads.segments) ~= "table" then return nil end
    if roads.segmentById then return roads.segmentById end
    local result = {}
    for i = 1, #roads.segments do
        local segment = roads.segments[i]
        if segment and segment.id then result[segment.id] = segment end
    end
    roads.segmentById = result
    return result
end

function BearMod.LongRoute.projectToRoad(segment, x, y)
    if not segment or not segment.a or not segment.b then return nil end
    local vx, vy = segment.b.x - segment.a.x, segment.b.y - segment.a.y
    local lengthSq = vx * vx + vy * vy
    if lengthSq < 0.001 then return nil end
    local t = ((x - segment.a.x) * vx + (y - segment.a.y) * vy) / lengthSq
    t = math.max(0, math.min(1, t))
    local px, py = segment.a.x + vx * t, segment.a.y + vy * t
    return px, py, BearMod.LongRoute.distance(x, y, px, py)
end

-- Return the closest Navigator road projection around one indexed forest
-- sample.  This uses Navigator's already parsed spatial index and never asks
-- the live world to scan tiles.
function BearMod.LongRoute.nearestRoadProjection(x, y, radius)
    local roads = BearMod.LongRoute.NavigatorRoads
    local byId = BearMod.LongRoute.roadSegmentMap()
    if not roads or not byId or type(roads.spatialIndex) ~= "table" then
        local api = BearMod.LongRoute.navigatorAPI()
        local nearest = api and api.nearest and api.nearest(x, y, radius)
        if nearest then
            return { x = nearest.x, y = nearest.y,
                distance = nearest.distance, nodeId = nearest.id }
        end
        return nil
    end
    local cellSize = math.max(1, tonumber(roads.cellSize) or 100)
    radius = math.max(1, tonumber(radius) or 30)
    local minX, maxX = math.floor((x - radius) / cellSize),
        math.floor((x + radius) / cellSize)
    local minY, maxY = math.floor((y - radius) / cellSize),
        math.floor((y + radius) / cellSize)
    local seen, best = {}, nil
    for cellX = minX, maxX do
        local column = roads.spatialIndex[cellX]
            or roads.spatialIndex[tostring(cellX)]
        if column then
            for cellY = minY, maxY do
                local ids = column[cellY] or column[tostring(cellY)]
                local count = type(ids) == "table" and #ids or 0
                for i = 1, count do
                    local id = ids[i]
                    if not seen[id] then
                        seen[id] = true
                        local segment = byId[id]
                        local px, py, distance =
                            BearMod.LongRoute.projectToRoad(segment, x, y)
                        if px and distance <= radius
                                and (not best or distance < best.distance) then
                            best = { x = px, y = py, distance = distance,
                                segmentId = id }
                        end
                    end
                end
            end
        end
    end
    return best
end

function BearMod.WorldForest.entryPlanMatches(plan, destination)
    if not plan or not destination then return false end
    local function closeTo(x, y)
        return BearMod.LongRoute.distance(destination.x, destination.y,
            x, y) <= 25
    end
    if closeTo(plan.originX, plan.originY) then return true end
    for i = 1, #(plan.entries or {}) do
        local entry = plan.entries[i]
        if closeTo(entry.x, entry.y) then return true end
    end
    return false
end

function BearMod.WorldForest.applyCurrentEntry(plan, destination)
    local entry = plan and plan.entries and plan.entries[plan.index or 1]
    if not entry or not destination then return false end
    destination.clusterOriginX, destination.clusterOriginY =
        plan.originX, plan.originY
    destination.x, destination.y = entry.x, entry.y
    destination.entryRoadX, destination.entryRoadY = entry.roadX, entry.roadY
    destination.forestEntryIndex = plan.index
    destination.forestEntryCount = #plan.entries
    return true
end

-- Build a bounded forest cluster from the ten-square world-map index. Nearby
-- forest samples separated by a road or a narrow map gap are treated as one
-- habitat. Candidate road entries are collected around the whole cluster,
-- rather than snapping only the originally selected forest point.
function BearMod.WorldForest.buildEntryPlan(bear, destination, now)
    local startedAt = getTimestampMs()
    local index = BearMod.WorldForest.index()
    if not bear or not destination or not index or not index.cells
            or not BearMod.LongRoute.NavigatorPreloaded then return nil end
    local cfg = BearMod.RETREAT or {}
    local resolution = math.max(1, tonumber(index.resolution) or 10)
    local radius = math.max(resolution,
        tonumber(cfg.forestClusterSearchRadius) or 180)
    local maxCells = math.max(16,
        math.floor(tonumber(cfg.forestClusterMaxCells) or 900))
    -- The world-map forest index is intentionally sparse.  A road, a narrow
    -- clearing, or a map-cell seam can leave two visually continuous forest
    -- patches several samples apart, so tolerate up to forty tiles by default.
    local gap = math.max(1,
        math.floor(tonumber(cfg.forestClusterGapCells) or 4))
    local roadRadius = math.max(resolution,
        tonumber(cfg.forestClusterRoadRadius) or 30)
    local entryLimit = math.max(1,
        math.floor(tonumber(cfg.forestClusterEntryLimit) or 6))
    local spacing = math.max(resolution,
        tonumber(cfg.forestClusterEntrySpacing) or 15)
    local originX, originY = destination.x, destination.y
    local startGX, startGY = math.floor(originX / resolution),
        math.floor(originY / resolution)
    local queue = { { startGX, startGY } }
    local head, visited, cells, clusterCells = 1, {}, 0, {}
    visited[tostring(startGX) .. ":" .. tostring(startGY)] = true
    local neighborOffsets = {}
    for dx = -gap, gap do
        for dy = -gap, gap do
            if not (dx == 0 and dy == 0) then
                neighborOffsets[#neighborOffsets + 1] = { dx, dy }
            end
        end
    end
    while head <= #queue and cells < maxCells do
        local node = queue[head]
        head = head + 1
        local cx, cy = (node[1] + 0.5) * resolution,
            (node[2] + 0.5) * resolution
        if BearMod.LongRoute.distance(originX, originY, cx, cy) <= radius
                and BearMod.WorldForest.contains(cx, cy) then
            cells = cells + 1
            clusterCells[#clusterCells + 1] = {
                x = cx, y = cy, gx = node[1], gy = node[2],
            }
            for i = 1, #neighborOffsets do
                local offset = neighborOffsets[i]
                local gx, gy = node[1] + offset[1], node[2] + offset[2]
                local key = tostring(gx) .. ":" .. tostring(gy)
                if not visited[key] then
                    visited[key] = true
                    queue[#queue + 1] = { gx, gy }
                end
            end
        end
    end
    -- Road candidates belong on the forest boundary, not at the arbitrarily
    -- selected representative point deep inside the habitat.  This also lets a
    -- visually adjacent indexed patch contribute a usable gate or roadside.
    local boundaryCells = {}
    for i = 1, #clusterCells do
        local cell, boundary = clusterCells[i], false
        for dx = -1, 1 do
            for dy = -1, 1 do
                if not (dx == 0 and dy == 0) then
                    local nx = (cell.gx + dx + 0.5) * resolution
                    local ny = (cell.gy + dy + 0.5) * resolution
                    if not BearMod.WorldForest.contains(nx, ny) then
                        boundary = true
                        break
                    end
                end
            end
            if boundary then break end
        end
        if boundary then boundaryCells[#boundaryCells + 1] = cell end
    end
    if #boundaryCells < 1 then boundaryCells = clusterCells end

    local function collectRoadEntries(searchRadius)
        local result = {}
        for i = 1, #boundaryCells do
            local cell = boundaryCells[i]
            local road = BearMod.LongRoute.nearestRoadProjection(
                cell.x, cell.y, searchRadius)
            if road then
                result[#result + 1] = {
                    x = cell.x, y = cell.y,
                    roadX = road.x, roadY = road.y,
                    connectorDistance = road.distance,
                    score = BearMod.LongRoute.distance(
                        bear:getX(), bear:getY(), road.x, road.y)
                        + road.distance * 3
                        + BearMod.LongRoute.distance(
                            originX, originY, cell.x, cell.y) * 0.08,
                }
            end
        end
        return result
    end

    local raw = collectRoadEntries(roadRadius)
    local expandedRoadRadius = math.max(roadRadius,
        tonumber(cfg.forestClusterFallbackRoadRadius) or 75)
    local usedFallbackRadius = false
    if #raw < 1 and expandedRoadRadius > roadRadius then
        raw = collectRoadEntries(expandedRoadRadius)
        usedFallbackRadius = #raw > 0
    end
    -- Even an unusually sparse or modded forest index must remain a managed
    -- entry.  Without this fallback, local path failures cannot advance or
    -- reject the destination and the bear can run against one fence forever.
    if #raw < 1 then
        local road = BearMod.LongRoute.nearestRoadProjection(
            originX, originY, expandedRoadRadius)
        raw[1] = {
            x = originX, y = originY,
            roadX = road and road.x or originX,
            roadY = road and road.y or originY,
            connectorDistance = road and road.distance or 0,
            score = road and BearMod.LongRoute.distance(
                bear:getX(), bear:getY(), road.x, road.y) or 0,
            synthetic = true,
        }
    end
    table.sort(raw, function(left, right) return left.score < right.score end)
    local entries = {}
    for i = 1, #raw do
        local candidate, distinct = raw[i], true
        for j = 1, #entries do
            if BearMod.LongRoute.distance(candidate.roadX, candidate.roadY,
                    entries[j].roadX, entries[j].roadY) < spacing then
                distinct = false
                break
            end
        end
        if distinct then
            entries[#entries + 1] = candidate
            if #entries >= entryLimit then break end
        end
    end
    if #entries < 1 then return nil end
    local plan = {
        originX = originX, originY = originY, entries = entries, index = 1,
        failures = {}, cells = cells,
        expiresAt = BearMod.LongRoute.gameplayNow(now) + math.max(30000,
            tonumber(cfg.forestEntryPlanMs) or 180000),
    }
    if BearMod.isDebug("AI") or BearMod.isDebug("HEALTH") then
        print(string.format(
            "BMRETREAT id=%s phase=forest_entry_plan cells=%d boundary=%d gap=%d roadRadius=%.1f fallback=%s raw=%d entries=%d origin=%.1f,%.1f firstRoad=%.1f,%.1f firstForest=%.1f,%.1f connector=%.1f synthetic=%s elapsedMs=%d",
            tostring(bear:getAnimalID()), cells, #boundaryCells, gap,
            usedFallbackRadius and expandedRoadRadius or roadRadius,
            tostring(usedFallbackRadius), #raw, #entries,
            originX, originY, entries[1].roadX, entries[1].roadY,
            entries[1].x, entries[1].y,
            entries[1].connectorDistance or -1,
            tostring(entries[1].synthetic == true),
            math.max(0, getTimestampMs() - startedAt)))
    end
    return plan
end

function BearMod.WorldForest.prepareEntryDestination(bear, destination, now)
    if not bear or not destination then return destination end
    local id = bear:getAnimalID()
    local plan = BearMod.WorldForest.EntryPlans[id]
    if plan and (BearMod.LongRoute.gameplayNow(now) >= (plan.expiresAt or 0)
            or not BearMod.WorldForest.entryPlanMatches(plan, destination)) then
        BearMod.WorldForest.EntryPlans[id] = nil
        plan = nil
    end
    if not plan then
        plan = BearMod.WorldForest.buildEntryPlan(bear, destination, now)
        BearMod.WorldForest.EntryPlans[id] = plan
    end
    if plan then BearMod.WorldForest.applyCurrentEntry(plan, destination) end
    return destination
end

function BearMod.WorldForest.advanceEntry(bear, destination, reason, now)
    if not bear or not destination then return false end
    local id = bear:getAnimalID()
    local plan = BearMod.WorldForest.EntryPlans[id]
    if not BearMod.WorldForest.entryPlanMatches(plan, destination) then
        return false
    end
    local previous = plan.index or 1
    plan.failures[previous] = tostring(reason or "blocked")
    plan.index = previous + 1
    BearMod.LongRoute.Cache[id] = nil
    BearMod.WorldForest.LocalGatePlans[id] = nil
    if plan.index <= #plan.entries then
        BearMod.WorldForest.applyCurrentEntry(plan, destination)
        if BearMod.isDebug("AI") or BearMod.isDebug("HEALTH") then
            local entry = plan.entries[plan.index]
            print(string.format(
                "BMRETREAT id=%s phase=forest_entry_advance failed=%d/%d reason=%s nextRoad=%.1f,%.1f nextForest=%.1f,%.1f",
                tostring(id), previous, #plan.entries,
                tostring(reason or "blocked"), entry.roadX, entry.roadY,
                entry.x, entry.y))
        end
        return true, "next_entry"
    end
    BearMod.WorldForest.EntryPlans[id] = nil
    local cfg = BearMod.RETREAT or {}
    local rejected = BearMod.WorldForest.rejectedForBear(bear, now) or {}
    rejected[#rejected + 1] = {
        x = plan.originX, y = plan.originY,
        radius = math.max(50, math.min(100,
            (tonumber(cfg.forestClusterSearchRadius) or 180) * 0.6)),
        reason = "forest_entries_exhausted",
        expiresAt = BearMod.LongRoute.gameplayNow(now) + math.max(10000,
            tonumber(cfg.forestRejectedDestinationMs) or 120000),
    }
    while #rejected > 8 do table.remove(rejected, 1) end
    BearMod.WorldForest.RejectedDestinations[id] = rejected
    if BearMod.isDebug("AI") or BearMod.isDebug("HEALTH") then
        print(string.format(
            "BMRETREAT id=%s phase=forest_entry_exhausted entries=%d reason=%s origin=%.1f,%.1f",
            tostring(id), #plan.entries, tostring(reason or "blocked"),
            plan.originX, plan.originY))
    end
    -- Exhaustion is a handled transition too: the stale destination will be
    -- rejected on the next planning tick and a different forest selected.
    return true, "forest_exhausted"
end

function BearMod.WorldForest.hasTrackedEntry(bear, destination)
    if not bear or not destination then return false end
    local plan = BearMod.WorldForest.EntryPlans[bear:getAnimalID()]
    return BearMod.WorldForest.entryPlanMatches(plan, destination)
        and (plan.index or 1) <= #(plan.entries or {})
end

function BearMod.WorldForest.noteEntryFailure(bear, destination, reason, now)
    if not bear or not destination then return false end
    local plan = BearMod.WorldForest.EntryPlans[bear:getAnimalID()]
    if not BearMod.WorldForest.entryPlanMatches(plan, destination) then
        return false
    end
    local cfg = BearMod.RETREAT or {}
    local index = plan.index or 1
    local current = BearMod.LongRoute.gameplayNow(now)
    local distance = BearMod.LongRoute.distance(bear:getX(), bear:getY(),
        destination.x, destination.y)
    local state = plan.failureState
    if not state or state.index ~= index then
        state = { index = index, count = 0,
            startedAt = current, bestDistance = distance }
        plan.failureState = state
    end
    -- Walking sideways along a fence is not progress toward the entry. Reset
    -- the failure streak only when the bear establishes a meaningfully shorter
    -- distance to the actual forest point.
    if distance < (state.bestDistance or distance) - 1.25 then
        state.count = 0
        state.startedAt = current
        state.bestDistance = distance
    else
        state.bestDistance = math.min(state.bestDistance or distance, distance)
    end
    state.count = state.count + 1
    if BearMod.isDebug("AI") or BearMod.isDebug("HEALTH") then
        print(string.format(
            "BMRETREAT id=%s phase=forest_entry_failure entry=%d/%d count=%d reason=%s distance=%.1f best=%.1f elapsedMs=%d",
            tostring(bear:getAnimalID()), index, #plan.entries, state.count,
            tostring(reason or "blocked"), distance,
            state.bestDistance or distance,
            math.max(0, current - state.startedAt)))
    end
    if state.count >= math.max(1,
            tonumber(cfg.forestEntryFailureLimit) or 3)
            or current - state.startedAt >= math.max(3000,
                tonumber(cfg.forestEntryFailureWindowMs) or 12000) then
        plan.failureState = nil
        return BearMod.WorldForest.advanceEntry(
            bear, destination, reason, current)
    end
    return false
end

function BearMod.WorldForest.clearEntryPlan(bear)
    if not bear then return end
    local id = bear:getAnimalID()
    BearMod.WorldForest.EntryPlans[id] = nil
    BearMod.WorldForest.LocalGatePlans[id] = nil
    BearMod.LongRoute.Cache[id] = nil
end

function BearMod.LongRoute.navigatorAPI()
    if BearMod.LongRoute.NavigatorChecked then
        return BearMod.LongRoute.NavigatorAPI
    end
    BearMod.LongRoute.NavigatorChecked = true
    local ok, api = pcall(require, "BearMod_RoadRoute")
    if ok and type(api) == "table" and api.GetRouteCandidates then
        BearMod.LongRoute.NavigatorAPI = api
        BearMod.LongRoute.NavigatorAPILastError = nil
    elseif not ok then
        BearMod.LongRoute.NavigatorAPILastError = "require_throw:"
            .. tostring(api)
    else
        BearMod.LongRoute.NavigatorAPILastError = "invalid_api_type:"
            .. type(api)
    end
    return BearMod.LongRoute.NavigatorAPI
end

function BearMod.LongRoute.compactError(value)
    local text = tostring(value or "none")
    text = string.gsub(text, "[\r\n\t]+", " ")
    if #text > 480 then text = string.sub(text, 1, 480) end
    return text
end

-- Navigator's loader intentionally returns nil when loadstring cannot compile
-- a cache, but it discards the compiler's second return value. On a debug run,
-- reproduce only that failed compile once so the real Kahlua error reaches the
-- console instead of the ambiguous navigator_unavailable message.
function BearMod.LongRoute.diagnoseNavigatorCache(loader, path)
    if not loader or not loader.ReadUserFileText then
        return "loader_has_no_reader"
    end
    local readOK, content = pcall(loader.ReadUserFileText, path)
    if not readOK then
        return "read_throw:" .. BearMod.LongRoute.compactError(content)
    end
    if type(content) ~= "string" or content == "" then
        return "file_missing_or_empty"
    end
    local compiler = loadstring or load
    if not compiler then return "compiler_unavailable" end
    local compileOK, chunk, compileError = pcall(compiler, content)
    if not compileOK then
        return "compile_throw:" .. BearMod.LongRoute.compactError(chunk)
            .. ":bytes=" .. tostring(#content)
    end
    if not chunk then
        return "compile_nil:"
            .. BearMod.LongRoute.compactError(compileError)
            .. ":bytes=" .. tostring(#content)
    end
    return "compile_ok:bytes=" .. tostring(#content)
end

-- Load BearMod's compact vanilla-road graph during world initialization. It is
-- bundled with this mod and does not require Navigator to be installed or
-- enabled. Existing field names are retained to avoid disturbing live retreat
-- state created by earlier development builds.
function BearMod.LongRoute.preloadNavigator()
    if BearMod.LongRoute.NavigatorPreloaded then return true end
    local startedAt = getTimestampMs and getTimestampMs() or 0
    BearMod.LongRoute.NavigatorPreloadAttempted = true
    local api = BearMod.LongRoute.navigatorAPI()
    BearMod.LongRoute.NavigatorPreloaded = api ~= nil
        and (not api.load or api.load() == true)
    BearMod.LongRoute.NavigatorRoads = nil
    BearMod.LongRoute.NavigatorRouteIndex = nil
    local debugging = BearMod.isDebug("AI") or BearMod.isDebug("HEALTH")
    if debugging then
        local finishedAt = getTimestampMs and getTimestampMs() or startedAt
        print(string.format(
            "BMRETREAT phase=road_graph_preload ready=%s elapsedMs=%d nodes=%d error=%s",
            tostring(BearMod.LongRoute.NavigatorPreloaded),
            math.max(0, finishedAt - startedAt),
            api and api.Nodes and #api.Nodes or 0,
            BearMod.LongRoute.NavigatorPreloaded and "none"
                or BearMod.LongRoute.compactError(api and api.LastError
                    or BearMod.LongRoute.NavigatorAPILastError)))
    end
    return BearMod.LongRoute.NavigatorPreloaded
end

function BearMod.LongRoute.destinationKey(destination)
    return tostring(math.floor((destination.x or 0) * 2 + 0.5)) .. ":"
        .. tostring(math.floor((destination.y or 0) * 2 + 0.5)) .. ":"
        .. tostring(math.floor((destination.entryRoadX or 0) * 2 + 0.5))
        .. ":"
        .. tostring(math.floor((destination.entryRoadY or 0) * 2 + 0.5))
end

function BearMod.LongRoute.cacheFor(bear, destination, now)
    if not bear or not destination then return nil end
    now = BearMod.LongRoute.gameplayNow(now)
    local cfg = BearMod.RETREAT or {}
    local id = bear:getAnimalID()
    if cfg.navigatorGuidance ~= false
            and BearMod.LongRoute.NavigatorPreloaded then
        BearMod.WorldForest.prepareEntryDestination(bear, destination, now)
    end
    local key = BearMod.LongRoute.destinationKey(destination)
    local cached = BearMod.LongRoute.Cache[id]
    if cached and cached.key == key and now < (cached.expiresAt or 0) then
        return cached
    end

    local dx, dy = destination.x - bear:getX(), destination.y - bear:getY()
    local distance = math.sqrt(dx * dx + dy * dy)
    if cfg.navigatorGuidance == false
            or distance < math.max(24,
                tonumber(cfg.navigatorMinDistance) or 40) then
        BearMod.LongRoute.Cache[id] = nil
        return nil
    end

    -- Never trigger Navigator's lazy multi-megabyte loader from an active
    -- retreat frame. A missing preload simply falls back to segmented local
    -- pathing for this session.
    if not BearMod.LongRoute.NavigatorPreloaded then return nil end
    local api = BearMod.LongRoute.navigatorAPI()
    if not api then return nil end
    local queryStartedAt = getTimestampMs()
    local result
    local ok = pcall(function()
        result = api.GetRouteCandidates(
            { x = bear:getX(), y = bear:getY() },
            { x = destination.entryRoadX or destination.x,
                y = destination.entryRoadY or destination.y },
            {
                maxSearchRadius = math.max(100,
                    tonumber(cfg.navigatorSearchRadius) or 500),
                maxCandidates = math.max(1,
                    tonumber(cfg.navigatorCandidateLimit) or 5),
            })
    end)
    local best = ok and result and result.best or nil
    local points = best and best.points or nil
    local legacySnap = tonumber(cfg.navigatorMaxSnapDistance)
    local maxStartSnap = math.max(8,
        tonumber(cfg.navigatorMaxStartSnapDistance) or legacySnap or 35)
    local maxEndSnap = math.max(maxStartSnap,
        tonumber(cfg.navigatorMaxEndSnapDistance) or 120)
    local startSnap = tonumber(best and best.startSnapDistance) or math.huge
    local endSnap = tonumber(best and best.endSnapDistance) or math.huge
    local finalRoadPoint = type(points) == "table" and points[#points] or nil
    local finalRoadDistance = finalRoadPoint and BearMod.LongRoute.distance(
        finalRoadPoint.x, finalRoadPoint.y,
        destination.x, destination.y) or math.huge
    local progressGain = distance - finalRoadDistance
    local minimumProgress = math.max(4,
        tonumber(cfg.navigatorMinimumProgressDistance) or 12)
    local rejectionReason
    if not best then rejectionReason = "no_route"
    elseif type(points) ~= "table" or #points < 2 then
        rejectionReason = "insufficient_points"
    elseif startSnap > maxStartSnap then
        rejectionReason = "start_connector_too_long"
    elseif endSnap > maxEndSnap then
        rejectionReason = "end_connector_too_long"
    elseif progressGain < minimumProgress then
        rejectionReason = "no_distance_gain"
    end
    if rejectionReason then
        cached = {
            key = key, failed = true,
            expiresAt = now + math.max(3000,
                tonumber(cfg.navigatorFailureCacheMs) or 15000),
        }
        BearMod.LongRoute.Cache[id] = cached
        if BearMod.isDebug("AI") or BearMod.isDebug("HEALTH") then
            print(string.format(
                "BMRETREAT id=%s phase=navigator_unavailable reason=%s distance=%.1f startSnap=%s/%s endSnap=%s/%s finalRoadDistance=%s gain=%s points=%d elapsedMs=%d",
                tostring(id), tostring(rejectionReason), distance,
                tostring(best and best.startSnapDistance or "-"),
                tostring(maxStartSnap),
                tostring(best and best.endSnapDistance or "-"),
                tostring(maxEndSnap),
                finalRoadDistance < math.huge
                    and string.format("%.1f", finalRoadDistance) or "-",
                progressGain > -math.huge
                    and string.format("%.1f", progressGain) or "-",
                type(points) == "table" and #points or 0,
                math.max(0, getTimestampMs() - queryStartedAt)))
        end
        return cached
    end

    local indexedBarrier = BearMod.WorldWater.connectorBarrier(
        finalRoadPoint, destination)
    if indexedBarrier then
        local advanced = BearMod.WorldForest.advanceEntry(
            bear, destination, indexedBarrier, now)
        if not advanced then
            BearMod.WorldForest.rejectDestination(
                bear, destination, indexedBarrier, now)
        end
        cached = {
            key = key, failed = true, invalidDestination = true,
            reason = advanced and "entry_advanced" or indexedBarrier,
            expiresAt = now + math.max(3000,
                tonumber(cfg.navigatorFailureCacheMs) or 15000),
        }
        BearMod.LongRoute.Cache[id] = cached
        if BearMod.isDebug("AI") or BearMod.isDebug("HEALTH") then
            print(string.format(
                "BMRETREAT id=%s phase=forest_precheck result=rejected reason=%s road=%.1f,%.1f goal=%.1f,%.1f connector=%.1f elapsedMs=%d",
                tostring(id), tostring(indexedBarrier),
                finalRoadPoint.x, finalRoadPoint.y,
                destination.x, destination.y, finalRoadDistance,
                math.max(0, getTimestampMs() - queryStartedAt)))
        end
        return cached
    end
    if BearMod.isDebug("AI") or BearMod.isDebug("HEALTH") then
        print(string.format(
            "BMRETREAT id=%s phase=forest_precheck result=clear road=%.1f,%.1f goal=%.1f,%.1f connector=%.1f index=%s",
            tostring(id), finalRoadPoint.x, finalRoadPoint.y,
            destination.x, destination.y, finalRoadDistance,
            tostring(BearMod.WorldWater.index() ~= nil)))
    end

    cached = {
        key = key, points = points, route = best,
        expiresAt = now + math.max(15000,
            tonumber(cfg.navigatorRouteCacheMs) or 120000),
    }
    BearMod.LongRoute.Cache[id] = cached
    if BearMod.isDebug("AI") or BearMod.isDebug("HEALTH") then
        print(string.format(
            "BMRETREAT id=%s phase=navigator_ready distance=%.1f routeLength=%.1f points=%d startConnector=%.1f endConnector=%.1f finalRoadDistance=%.1f gain=%.1f elapsedMs=%d",
            tostring(id), distance, tonumber(best.length) or 0, #points,
            startSnap, endSnap, finalRoadDistance, progressGain,
            math.max(0, getTimestampMs() - queryStartedAt)))
    end
    return cached
end

-- Project the bear onto the cached polyline and return a point a short
-- distance farther along it.  This prevents route nodes with long gaps from
-- being fed directly into the bounded local A*.
function BearMod.LongRoute.lookAhead(points, x, y, distance,
        progressIndex, progressT)
    if type(points) ~= "table" or #points < 2 then return nil end
    local bestIndex, bestT, bestDistanceSq = nil, 0, math.huge
    -- Route progress is monotonic. Once projection has advanced to a later
    -- segment, including the previous segment here can make a bear oscillate
    -- across a corner forever as each side becomes alternately closer.
    local first = math.max(1, tonumber(progressIndex) or 1)
    local last = progressIndex and math.min(#points - 1, first + 32)
        or (#points - 1)
    for i = first, last do
        local a, b = points[i], points[i + 1]
        local vx, vy = b.x - a.x, b.y - a.y
        local lengthSq = vx * vx + vy * vy
        if lengthSq > 0.0001 then
            local t = ((x - a.x) * vx + (y - a.y) * vy) / lengthSq
            t = math.max(0, math.min(1, t))
            if i == first then
                t = math.max(tonumber(progressT) or 0, t)
            end
            local px, py = a.x + vx * t, a.y + vy * t
            local dx, dy = x - px, y - py
            local distanceSq = dx * dx + dy * dy
            if distanceSq < bestDistanceSq then
                bestIndex, bestT, bestDistanceSq = i, t, distanceSq
            end
        end
    end
    if not bestIndex then return nil end

    local remaining = math.max(1, distance)
    local index, t = bestIndex, bestT
    while index < #points do
        local a, b = points[index], points[index + 1]
        local sx, sy = a.x + (b.x - a.x) * t,
            a.y + (b.y - a.y) * t
        local length = BearMod.LongRoute.distance(sx, sy, b.x, b.y)
        if length >= remaining and length > 0.0001 then
            local ratio = remaining / length
            return {
                x = sx + (b.x - sx) * ratio,
                y = sy + (b.y - sy) * ratio,
            }, bestIndex, bestT
        end
        remaining = remaining - length
        index, t = index + 1, 0
    end
    return { x = points[#points].x, y = points[#points].y },
        bestIndex, bestT
end

-- The static world-map precheck above handles distant water before departure.
-- Keep this loaded-square check as a final safety net for map mods and terrain
-- changes that are not represented by the bundled Build 42 index.
function BearMod.LongRoute.connectorBarrier(finalRoadPoint, destination, z)
    if not finalRoadPoint or not destination then return nil end
    local dx, dy = destination.x - finalRoadPoint.x,
        destination.y - finalRoadPoint.y
    local distance = math.sqrt(dx * dx + dy * dy)
    if distance < 1 then return nil end
    local cell = getCell()
    if not cell then return nil end
    local steps = math.max(1, math.ceil(distance * 2))
    local waterRun, longestWaterRun, loaded = 0, 0, 0
    for i = 1, steps - 1 do
        local ratio = i / steps
        local square = cell:getGridSquare(
            math.floor(finalRoadPoint.x + dx * ratio),
            math.floor(finalRoadPoint.y + dy * ratio),
            math.floor(z or 0))
        if square then
            loaded = loaded + 1
            if square:isWaterSquare() then
                waterRun = waterRun + 1
                longestWaterRun = math.max(longestWaterRun, waterRun)
            else
                waterRun = 0
            end
        else
            waterRun = 0
        end
    end
    if loaded > 0 and longestWaterRun >= 2 then return "water" end
    return nil
end

function BearMod.LongRoute.localConnectorActive(bear, destination)
    if not bear or not destination then return false end
    local cached = BearMod.LongRoute.Cache[bear:getAnimalID()]
    return cached and not cached.failed and cached.roadComplete == true
        and cached.key == BearMod.LongRoute.destinationKey(destination)
end

-- Find loaded, physically passable transitions from non-forest ground into an
-- indexed forest cell.  Static road/forest data only supplies an approximate
-- arrival area; fences, gates and player-built obstacles must be resolved from
-- the live squares near the bear.
function BearMod.WorldForest.localGateCandidates(bear, destination, now)
    if not bear or not destination or not bear:getSquare()
            or not BearMod.LongRoute.localConnectorActive(
                bear, destination) then return nil end
    local cfg = BearMod.RETREAT or {}
    local id = bear:getAnimalID()
    local current = BearMod.LongRoute.gameplayNow(now)
    local radius = math.max(8, math.min(
        (BearMod.Pathing and BearMod.Pathing.ROAM_PATH_RADIUS or 24) - 1,
        tonumber(cfg.forestGateSearchRadius) or 24))
    local bucket = math.max(4, math.floor(radius * 0.35))
    local key = BearMod.LongRoute.destinationKey(destination) .. ":"
        .. tostring(math.floor(bear:getX() / bucket)) .. ":"
        .. tostring(math.floor(bear:getY() / bucket))
    local cached = BearMod.WorldForest.LocalGatePlans[id]
    if cached and cached.key == key and current < (cached.expiresAt or 0) then
        return cached.candidates
    end

    local startedAt = getTimestampMs()
    local cell, z = getCell(), math.floor(bear:getZ())
    local originX, originY = math.floor(bear:getX()), math.floor(bear:getY())
    local candidates, fallbackCandidates, checked = {}, {}, 0
    local gateSpacing = math.max(1,
        tonumber(cfg.forestGateCandidateSpacing) or 2)
    local directions = { { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 } }
    if cell and BearMod.Pathing and BearMod.Pathing.stepClear then
        for x = originX - radius, originX + radius do
            for y = originY - radius, originY + radius do
                local dx, dy = x + 0.5 - bear:getX(), y + 0.5 - bear:getY()
                local distanceSq = dx * dx + dy * dy
                if distanceSq <= radius * radius
                        and BearMod.WorldForest.contains(x + 0.5, y + 0.5) then
                    checked = checked + 1
                    local inside = cell:getGridSquare(x, y, z)
                    if inside and not inside:isWaterSquare()
                            and not BearMod.Navigation.squareCenterBlocked(inside)
                            and not BearMod.Navigation.footprintBlocked(
                                x + 0.5, y + 0.5, z) then
                        local boundarySeen, gateAdded = false, false
                        for i = 1, #directions do
                            local direction = directions[i]
                            local outsideX, outsideY = x - direction[1],
                                y - direction[2]
                            if not BearMod.WorldForest.contains(
                                    outsideX + 0.5, outsideY + 0.5) then
                                boundarySeen = true
                                local outside = cell:getGridSquare(
                                    outsideX, outsideY, z)
                                local clear = outside
                                    and not outside:isWaterSquare()
                                    and not BearMod.Navigation.squareCenterBlocked(
                                        outside)
                                    and not BearMod.Navigation.footprintBlocked(
                                        outsideX + 0.5, outsideY + 0.5, z)
                                if clear then
                                    clear = BearMod.Pathing.stepClear(cell, outside,
                                        x, y, direction[1], direction[2], z,
                                        false)
                                end
                                if clear then
                                    local distinct = true
                                    for j = 1, #candidates do
                                        if BearMod.LongRoute.distance(
                                                candidates[j].x,
                                                candidates[j].y,
                                                x + 0.5, y + 0.5)
                                                < gateSpacing then
                                            distinct = false
                                            break
                                        end
                                    end
                                    if distinct then
                                        candidates[#candidates + 1] = {
                                            x = x + 0.5, y = y + 0.5, z = z,
                                            localForestGate = true,
                                            score = -math.sqrt(distanceSq)
                                                - BearMod.LongRoute.distance(
                                                    x + 0.5, y + 0.5,
                                                    destination.x,
                                                    destination.y) * 0.03,
                                        }
                                    end
                                    gateAdded = true
                                    break
                                end
                            end
                        end
                        -- Map classification and a physical fence do not
                        -- always share the same tile edge. Keep boundary
                        -- squares as lower-priority A* goals; A* itself will
                        -- then discover a nearby opening or reject them.
                        if boundarySeen and not gateAdded then
                            local distinct = true
                            for j = 1, #fallbackCandidates do
                                if BearMod.LongRoute.distance(
                                        fallbackCandidates[j].x,
                                        fallbackCandidates[j].y,
                                        x + 0.5, y + 0.5)
                                        < gateSpacing then
                                    distinct = false
                                    break
                                end
                            end
                            if distinct then
                                fallbackCandidates[#fallbackCandidates + 1] = {
                                    x = x + 0.5, y = y + 0.5, z = z,
                                    localForestGate = true,
                                    gateFallback = true,
                                    score = -math.sqrt(distanceSq)
                                        - BearMod.LongRoute.distance(
                                            x + 0.5, y + 0.5,
                                            destination.x,
                                            destination.y) * 0.03 - 100,
                                }
                            end
                        end
                    end
                end
            end
        end
    end
    if #candidates < 1 then candidates = fallbackCandidates end
    table.sort(candidates,
        function(left, right) return left.score > right.score end)
    local limit = math.max(1,
        math.floor(tonumber(cfg.forestGateCandidateLimit) or 12))
    while #candidates > limit do table.remove(candidates) end
    cached = {
        key = key, candidates = candidates,
        expiresAt = current + math.max(500,
            tonumber(cfg.forestGateCacheMs) or 2500),
    }
    BearMod.WorldForest.LocalGatePlans[id] = cached
    if BearMod.isDebug("AI") or BearMod.isDebug("HEALTH") then
        local first = candidates[1]
        print(string.format(
            "BMRETREAT id=%s phase=forest_gate_scan radius=%.1f checked=%d candidates=%d fallback=%s first=%s elapsedMs=%d",
            tostring(id), radius, checked, #candidates,
            tostring(first and first.gateFallback == true),
            first and string.format("%.1f,%.1f", first.x, first.y) or "none",
            math.max(0, getTimestampMs() - startedAt)))
    end
    return candidates
end

function BearMod.LongRoute.rejectFinalConnector(bear, destination, reason, now)
    if not bear or not destination then return nil end
    local advanced, advanceResult = BearMod.WorldForest.advanceEntry(bear, destination,
        reason or "unreachable_connector", now)
    if not advanced then
        BearMod.WorldForest.rejectDestination(bear, destination,
            reason or "unreachable_connector", now)
    end
    return {
        invalidDestination = true,
        source = advanced and "navigator_entry_advanced"
            or "navigator_connector_rejected",
        reason = advanced and (advanceResult or "entry_advanced")
            or (reason or "unreachable_connector"),
    }
end

function BearMod.LongRoute.guidance(bear, destination)
    if not bear or not destination then return nil end
    local now = BearMod.LongRoute.gameplayNow()
    local cached = BearMod.LongRoute.cacheFor(bear, destination, now)
    if cached and cached.invalidDestination then
        return {
            invalidDestination = true,
            source = "navigator_forest_precheck",
            reason = cached.reason or "indexed_water",
        }
    end
    if not cached or cached.failed or not cached.points then return nil end
    local cfg = BearMod.RETREAT or {}
    local firstRoadPoint = cached.points[1]
    local finalRoadPoint = cached.points[#cached.points]
    if not cached.roadEntered and firstRoadPoint
            and BearMod.LongRoute.distance(bear:getX(), bear:getY(),
                firstRoadPoint.x, firstRoadPoint.y) <= 4 then
        cached.roadEntered = true
        if BearMod.isDebug("AI") or BearMod.isDebug("HEALTH") then
            print(string.format(
                "BMRETREAT id=%s phase=navigator_stage stage=road_entered remainingToForest=%.1f",
                tostring(bear:getAnimalID()),
                BearMod.LongRoute.distance(bear:getX(), bear:getY(),
                    destination.x, destination.y)))
        end
    end
    if cached.roadComplete then return nil end
    if finalRoadPoint and BearMod.LongRoute.distance(
            bear:getX(), bear:getY(), finalRoadPoint.x,
            finalRoadPoint.y) <= 4 then
        local barrier = BearMod.LongRoute.connectorBarrier(
            finalRoadPoint, destination, bear:getZ())
        if barrier then
            return BearMod.LongRoute.rejectFinalConnector(
                bear, destination, barrier, now)
        end
        cached.roadComplete = true
        if BearMod.isDebug("AI") or BearMod.isDebug("HEALTH") then
            print(string.format(
                "BMRETREAT id=%s phase=navigator_stage stage=road_complete localConnector=%.1f",
                tostring(bear:getAnimalID()),
                BearMod.LongRoute.distance(bear:getX(), bear:getY(),
                    destination.x, destination.y)))
        end
        return nil
    end
    local point, progressIndex, progressT = BearMod.LongRoute.lookAhead(
        cached.points,
        bear:getX(), bear:getY(),
        math.max(8, tonumber(cfg.navigatorLookaheadDistance) or 18),
        cached.progressIndex, cached.progressT)
    if progressIndex then
        local previousIndex = cached.progressIndex or 1
        if progressIndex > previousIndex then
            cached.progressIndex = progressIndex
            cached.progressT = progressT or 0
        else
            cached.progressIndex = previousIndex
            cached.progressT = math.max(cached.progressT or 0,
                progressT or 0)
        end
    end
    if point and finalRoadPoint
            and BearMod.LongRoute.distance(point.x, point.y,
                finalRoadPoint.x, finalRoadPoint.y) <= 0.25
            and BearMod.LongRoute.distance(bear:getX(), bear:getY(),
                finalRoadPoint.x, finalRoadPoint.y) <= 6 then
        local barrier = BearMod.LongRoute.connectorBarrier(
            finalRoadPoint, destination, bear:getZ())
        if barrier then
            return BearMod.LongRoute.rejectFinalConnector(
                bear, destination, barrier, now)
        end
        cached.roadComplete = true
        if BearMod.isDebug("AI") or BearMod.isDebug("HEALTH") then
            print(string.format(
                "BMRETREAT id=%s phase=navigator_stage stage=road_complete localConnector=%.1f",
                tostring(bear:getAnimalID()),
                BearMod.LongRoute.distance(bear:getX(), bear:getY(),
                    destination.x, destination.y)))
        end
        return nil
    end
    if point then
        point.source = "road_graph"
        point.routeIndex = cached.progressIndex or progressIndex or 1
        point.routeT = cached.progressT or progressT or 0
        point.routeCount = #cached.points - 1
    end
    return point
end

function BearMod.WorldForest.bitSet(encoded, bitIndex)
    local digitIndex = math.floor(bitIndex / 4) + 1
    local digit = tonumber(string.sub(encoded, digitIndex, digitIndex), 16) or 0
    local divisor = 2 ^ (3 - math.fmod(bitIndex, 4))
    return math.floor(digit / divisor) % 2 == 1
end

-- Decode only cells reached by nearest-forest searches and retain the set-bit
-- indices.  The old loop sliced and parsed the same hexadecimal character up
-- to four times per search.  A bounded cache keeps this fast without growing
-- for every world cell during a long save.
function BearMod.WorldForest.decodedCellBits(key, encoded, width)
    local cache = BearMod.WorldForest.DecodedCellCache
    local cached = cache[key]
    if cached and cached.encoded == encoded and cached.width == width then
        return cached.bits, true
    end
    local bits = {}
    local maximumBits = width * width
    for digitIndex = 1, string.len(encoded) do
        local digit = tonumber(string.sub(encoded, digitIndex, digitIndex), 16)
            or 0
        if digit ~= 0 then
            local baseBit = (digitIndex - 1) * 4
            for offset = 0, 3 do
                local bitIndex = baseBit + offset
                if bitIndex < maximumBits then
                    local divisor = 2 ^ (3 - offset)
                    if math.floor(digit / divisor) % 2 == 1 then
                        bits[#bits + 1] = bitIndex
                    end
                end
            end
        end
    end
    if not cached then
        local order = BearMod.WorldForest.DecodedCellCacheOrder
        order[#order + 1] = key
        while #order > 128 do
            local expiredKey = table.remove(order, 1)
            cache[expiredKey] = nil
        end
    end
    cache[key] = { encoded = encoded, width = width, bits = bits }
    return bits, false
end

function BearMod.WorldForest.keepNearest(candidates, candidate, limit)
    local insertAt = #candidates + 1
    for i = 1, #candidates do
        local current = candidates[i]
        if candidate.distance < current.distance
                or (candidate.distance == current.distance
                    and candidate.direction > current.direction) then
            insertAt = i
            break
        end
    end
    table.insert(candidates, insertAt, candidate)
    if #candidates > limit then table.remove(candidates) end
end

function BearMod.WorldForest.cellCandidates(index, cellX, cellY, bear,
        threat, candidates, limit, profile, rejectedEntries)
    if profile then profile.bucketVisits = profile.bucketVisits + 1 end
    local key = tostring(cellX) .. ":" .. tostring(cellY)
    local encoded = index.cells[key]
    if not encoded then return end
    local cellSize = tonumber(index.cellSize) or 300
    local resolution = tonumber(index.resolution) or 10
    local width = math.floor(cellSize / resolution)
    if profile then
        profile.encodedCells = profile.encodedCells + 1
        profile.bitsTested = profile.bitsTested + width * width
    end
    local decodeStartedAt = getTimestampMs()
    local forestBits, cacheHit = BearMod.WorldForest.decodedCellBits(
        key, encoded, width)
    if profile then
        profile.decodeMs = profile.decodeMs
            + math.max(0, getTimestampMs() - decodeStartedAt)
        if cacheHit then
            profile.decodeCacheHits = profile.decodeCacheHits + 1
        else
            profile.decodeCacheMisses = profile.decodeCacheMisses + 1
        end
    end
    local awayX, awayY = BearMod.Retreat.awayVector(bear, threat)
    local bearX, bearY = bear:getX(), bear:getY()
    local minimumDistance = math.max(1,
        tonumber((BearMod.RETREAT or {}).forestMinimumRetreatDistance) or 50)
    local minimumDistanceSquared = minimumDistance * minimumDistance
    for i = 1, #forestBits do
        local bitIndex = forestBits[i]
        if profile then profile.forestBits = profile.forestBits + 1 end
        local gridX = math.fmod(bitIndex, width)
        local gridY = math.floor(bitIndex / width)
        local x = cellX * cellSize + gridX * resolution
            + resolution * 0.5
        local y = cellY * cellSize + gridY * resolution
            + resolution * 0.5
        local dx, dy = x - bearX, y - bearY
        local distanceSquared = dx * dx + dy * dy
        if distanceSquared < minimumDistanceSquared then
            if profile then
                profile.distanceRejected = profile.distanceRejected + 1
            end
        else
            local distance = math.sqrt(distanceSquared)
            local direction = (dx * awayX + dy * awayY)
                / math.max(0.001, distance)
            if threat and direction < 0.10 then
                if profile then
                    profile.directionRejected = profile.directionRejected + 1
                end
            else
                if profile then
                    profile.rejectionChecks = profile.rejectionChecks + 1
                end
                local rejected = BearMod.WorldForest.isRejectedInEntries(
                    rejectedEntries, x, y)
                if rejected then
                    if profile then
                        profile.memoryRejected = profile.memoryRejected + 1
                    end
                else
                    if profile then profile.eligible = profile.eligible + 1 end
                    BearMod.WorldForest.keepNearest(candidates, {
                        x = x, y = y, distance = distance,
                        direction = direction,
                    }, limit)
                end
            end
        end
    end
end

function BearMod.WorldForest.ringLowerBound(bear, baseCellX, baseCellY,
        ring, cellSize)
    local left = (baseCellX - ring) * cellSize
    local right = (baseCellX + ring + 1) * cellSize
    local top = (baseCellY - ring) * cellSize
    local bottom = (baseCellY + ring + 1) * cellSize
    return math.max(0, math.min(
        bear:getX() - left, right - bear:getX(),
        bear:getY() - top, bottom - bear:getY()))
end

function BearMod.WorldForest.nearestCacheKey(bear, threat)
    local awayX, awayY = BearMod.Retreat.awayVector(bear, threat)
    local absX, absY = math.abs(awayX), math.abs(awayY)
    local octant
    if absX > absY * 2.414 then
        octant = awayX >= 0 and 0 or 4
    elseif absY > absX * 2.414 then
        octant = awayY >= 0 and 2 or 6
    elseif awayX >= 0 then
        octant = awayY >= 0 and 1 or 7
    else
        octant = awayY >= 0 and 3 or 5
    end
    return tostring(math.floor(bear:getX() / 20)) .. ":"
        .. tostring(math.floor(bear:getY() / 20)) .. ":"
        .. tostring(octant) .. ":"
        .. tostring(threat ~= nil)
end

-- Exact nearest-forest search over the pre-generated 300-square spatial
-- buckets.  Rings stop once the nearest possible point in every unvisited
-- bucket is farther than the candidates already found; there is no arbitrary
-- 60-square radius and no repeated ten-square expansion.
function BearMod.WorldForest.findDestination(bear, threat, now)
    if not bear then return nil, false end
    local startedAt = getTimestampMs()
    local covered = BearMod.WorldForest.inIndexedBounds(
        bear:getX(), bear:getY())
    if not covered then return nil, false end
    local index = BearMod.WorldForest.index()
    if not index or not index.cells then return nil, true end
    now = BearMod.LongRoute.gameplayNow(now)
    local cfg = BearMod.RETREAT or {}
    local cacheKey = BearMod.WorldForest.nearestCacheKey(bear, threat)
    local cached = BearMod.WorldForest.NearestCache[cacheKey]
    if cached and now < (cached.expiresAt or 0) then
        local value = cached.destination
        local cachedDistance = value and BearMod.LongRoute.distance(
            bear:getX(), bear:getY(), value.x, value.y) or math.huge
        local rejected = value and BearMod.WorldForest.isRejected(
            bear, value, now)
        if value and not rejected and cachedDistance > 3 then
            if BearMod.isDebug("AI") or BearMod.isDebug("HEALTH") then
                print(string.format(
                    "BMRETREAT phase=worldmap_nearest_profile result=cache_hit lookupMs=%d distance=%.1f",
                    math.max(0, getTimestampMs() - startedAt), cachedDistance))
            end
            return {
                x = value.x, y = value.y, z = value.z,
                type = value.type, forest = true,
                distance = cachedDistance,
            }, true
        end
        -- Reaching an indexed point without satisfying the live habitat check
        -- means that point was blocked or unsuitable after its chunk loaded.
        -- Re-evaluate nearby indexed cells instead of returning to it.
        BearMod.WorldForest.NearestCache[cacheKey] = nil
    end

    local cellSize = tonumber(index.cellSize) or 300
    local baseCellX = math.floor(bear:getX() / cellSize)
    local baseCellY = math.floor(bear:getY() / cellSize)
    local maxRing = math.max(
        math.abs(baseCellX - (tonumber(index.minCellX) or baseCellX)),
        math.abs(baseCellX - (tonumber(index.maxCellX) or baseCellX)),
        math.abs(baseCellY - (tonumber(index.minCellY) or baseCellY)),
        math.abs(baseCellY - (tonumber(index.maxCellY) or baseCellY)))
    local candidates, rings = {}, 0
    local profile = {
        bucketVisits = 0, encodedCells = 0, bitsTested = 0,
        forestBits = 0, distanceRejected = 0, rejectionChecks = 0,
        memoryRejected = 0, directionRejected = 0, eligible = 0,
        decodeMs = 0, decodeCacheHits = 0, decodeCacheMisses = 0,
    }
    local wanted = math.max(4,
        tonumber(cfg.forestNearestCandidateLimit) or 12)
    local rejectionPrepStartedAt = getTimestampMs()
    local rejectedEntries = BearMod.WorldForest.rejectedForBear(bear, now)
    local rejectionPrepMs = math.max(0,
        getTimestampMs() - rejectionPrepStartedAt)
    profile.rejectedEntries = rejectedEntries and #rejectedEntries or 0
    local scanStartedAt = getTimestampMs()
    for ring = 0, maxRing do
        rings = ring + 1
        for cellX = baseCellX - ring, baseCellX + ring do
            for cellY = baseCellY - ring, baseCellY + ring do
                if ring == 0 or cellX == baseCellX - ring
                        or cellX == baseCellX + ring
                        or cellY == baseCellY - ring
                        or cellY == baseCellY + ring then
                    BearMod.WorldForest.cellCandidates(index, cellX, cellY,
                        bear, threat, candidates, wanted, profile,
                        rejectedEntries)
                end
            end
        end
        if #candidates >= wanted then
            local boundary = BearMod.WorldForest.ringLowerBound(
                bear, baseCellX, baseCellY, ring, cellSize)
            if candidates[wanted].distance <= boundary then break end
        end
    end
    local scanMs = math.max(0, getTimestampMs() - scanStartedAt)

    local checked = math.min(#candidates, wanted)
    local best, rejected = nil, {}
    local validationStartedAt = getTimestampMs()
    for i = 1, checked do
        local candidate = candidates[i]
        local detail = BearMod.WorldForest.validateDestination(
            candidate.x, candidate.y, bear:getZ(), now)
        if detail.valid or detail.reason == "unloaded" then
            candidate.z = math.floor(bear:getZ())
            candidate.type = "WorldMapForest"
            candidate.forest = true
            candidate.habitat = detail
            best = candidate
            break
        end
        rejected[detail.reason] = (rejected[detail.reason] or 0) + 1
    end
    local validationMs = math.max(0, getTimestampMs() - validationStartedAt)

    local cacheWriteStartedAt = getTimestampMs()
    BearMod.WorldForest.NearestCache[cacheKey] = {
        destination = best and {
            x = best.x, y = best.y, z = best.z, type = best.type,
        } or nil,
        expiresAt = now + math.max(5000,
            tonumber(cfg.forestNearestCacheMs) or 60000),
    }
    local cacheWriteMs = math.max(0, getTimestampMs() - cacheWriteStartedAt)
    if BearMod.isDebug("AI") or BearMod.isDebug("HEALTH") then
        local reasons = {}
        for reason, count in pairs(rejected) do
            reasons[#reasons + 1] = reason .. ":" .. tostring(count)
        end
        table.sort(reasons)
        print(string.format(
            "BMRETREAT phase=worldmap_nearest rings=%d candidates=%d checked=%d selected=%s distance=%.1f goal=%.1f,%.1f rejected=%s elapsedMs=%d",
            rings, #candidates, checked,
            tostring(best and best.type or "directional"),
            best and best.distance or -1,
            best and best.x or -1, best and best.y or -1,
            table.concat(reasons, ","),
            math.max(0, getTimestampMs() - startedAt)))
        print(string.format(
            "BMRETREAT phase=worldmap_nearest_profile result=miss scanMs=%d decodeMs=%d rejectPrepMs=%d validateMs=%d cacheWriteMs=%d totalMs=%d buckets=%d encoded=%d decodeHits=%d decodeMisses=%d bits=%d forestBits=%d eligible=%d rejectDistance=%d rejectMemory=%d rejectDirection=%d rejectionChecks=%d rejectedEntries=%d",
            scanMs, profile.decodeMs, rejectionPrepMs,
            validationMs, cacheWriteMs,
            math.max(0, getTimestampMs() - startedAt),
            profile.bucketVisits, profile.encodedCells,
            profile.decodeCacheHits, profile.decodeCacheMisses,
            profile.bitsTested,
            profile.forestBits, profile.eligible, profile.distanceRejected,
            profile.memoryRejected, profile.directionRejected,
            profile.rejectionChecks, profile.rejectedEntries))
    end
    return best, true
end

-- The server/shared scripts are loaded while the game is still presenting
-- its loading screen. Try immediately, and retry once during world init in case
-- Navigator generated its cache later in the load sequence.
BearMod.LongRoute.preloadNavigator()
if Events and Events.OnInitWorld
        and not BearMod.LongRoute.PreloadEventInstalled then
    BearMod.LongRoute.PreloadEventInstalled = true
    Events.OnInitWorld.Add(BearMod.LongRoute.preloadNavigator)
end

return BearMod.LongRoute
