-- BearMod-owned long-distance road router.
-- It consumes a compact graph generated from Project Zomboid's vanilla
-- streets.xml and has no runtime dependency on Navigator.

BearMod = BearMod or {}
BearMod.RoadRoute = BearMod.RoadRoute or {}

local Route = BearMod.RoadRoute
local CELL_SIZE = 100

local function distance(ax, ay, bx, by)
    local dx, dy = bx - ax, by - ay
    return math.sqrt(dx * dx + dy * dy)
end

local function cellKey(x, y)
    return tostring(math.floor(x / CELL_SIZE)) .. ":"
        .. tostring(math.floor(y / CELL_SIZE))
end

local function heapPush(heap, item)
    local index = #heap + 1
    heap[index] = item
    while index > 1 do
        local parent = math.floor(index / 2)
        if heap[parent].score <= item.score then break end
        heap[index], heap[parent] = heap[parent], item
        index = parent
    end
end

local function heapPop(heap)
    local count = #heap
    if count == 0 then return nil end
    local result = heap[1]
    local last = heap[count]
    heap[count] = nil
    count = count - 1
    if count == 0 then return result end
    heap[1] = last
    local index = 1
    while true do
        local left, right = index * 2, index * 2 + 1
        if left > count then break end
        local child = left
        if right <= count and heap[right].score < heap[left].score then
            child = right
        end
        if heap[index].score <= heap[child].score then break end
        heap[index], heap[child] = heap[child], heap[index]
        index = child
    end
    return result
end

function Route.load()
    if Route.Ready then return true end
    if Route.LoadAttempted then return false end
    Route.LoadAttempted = true
    local ok, data = pcall(require, "BearMod_RoadGraphData")
    if not ok or type(data) ~= "table" or type(data.nodes) ~= "table" then
        Route.LastError = ok and "invalid_graph" or tostring(data)
        return false
    end
    local nodes, index = data.nodes, {}
    for id = 1, #nodes do
        local node = nodes[id]
        node.neighbours = {}
        for value in string.gmatch(node[3] or "", "%d+") do
            node.neighbours[#node.neighbours + 1] = tonumber(value)
        end
        node[3] = nil
        local key = cellKey(node[1], node[2])
        local bucket = index[key]
        if not bucket then bucket = {}; index[key] = bucket end
        bucket[#bucket + 1] = id
    end
    Route.Nodes, Route.Index = nodes, index
    Route.Ready = true
    return true
end

function Route.nearest(x, y, radius)
    if not Route.load() then return nil end
    radius = math.max(1, tonumber(radius) or 40)
    local cellRadius = math.ceil(radius / CELL_SIZE)
    local cx, cy = math.floor(x / CELL_SIZE), math.floor(y / CELL_SIZE)
    local best, bestDistance = nil, radius
    for ix = cx - cellRadius, cx + cellRadius do
        for iy = cy - cellRadius, cy + cellRadius do
            local bucket = Route.Index[tostring(ix) .. ":" .. tostring(iy)]
            for i = 1, #(bucket or {}) do
                local id = bucket[i]
                local node = Route.Nodes[id]
                local current = distance(x, y, node[1], node[2])
                if current <= bestDistance then
                    best, bestDistance = id, current
                end
            end
        end
    end
    if not best then return nil end
    local node = Route.Nodes[best]
    return { id = best, x = node[1], y = node[2], distance = bestDistance }
end

local function reconstruct(cameFrom, current)
    local ids = { current }
    while cameFrom[current] do
        current = cameFrom[current]
        table.insert(ids, 1, current)
    end
    local points = {}
    for i = 1, #ids do
        local node = Route.Nodes[ids[i]]
        points[#points + 1] = { x = node[1], y = node[2] }
    end
    return points
end

function Route.find(startPoint, endPoint, options)
    if not Route.load() or not startPoint or not endPoint then return nil end
    options = options or {}
    local snapRadius = math.max(40,
        tonumber(options.maxSearchRadius) or 500)
    local start = Route.nearest(startPoint.x, startPoint.y,
        math.min(snapRadius, 80))
    local goal = Route.nearest(endPoint.x, endPoint.y, snapRadius)
    if not start or not goal then return nil end
    if start.id == goal.id then
        return {
            points = { { x = start.x, y = start.y },
                { x = goal.x, y = goal.y } },
            startSnapDistance = start.distance,
            endSnapDistance = goal.distance,
        }
    end

    local open, cameFrom, gScore, closed = {}, {}, {}, {}
    gScore[start.id] = 0
    heapPush(open, {
        id = start.id,
        score = distance(start.x, start.y, goal.x, goal.y),
    })
    local expanded, maximumExpanded = 0, 40000
    while #open > 0 and expanded < maximumExpanded do
        local item = heapPop(open)
        local current = item.id
        if not closed[current] then
            if current == goal.id then
                return {
                    points = reconstruct(cameFrom, current),
                    startSnapDistance = start.distance,
                    endSnapDistance = goal.distance,
                    expanded = expanded,
                }
            end
            closed[current] = true
            expanded = expanded + 1
            local node = Route.Nodes[current]
            for i = 1, #node.neighbours do
                local neighbour = node.neighbours[i]
                if not closed[neighbour] then
                    local nextNode = Route.Nodes[neighbour]
                    local tentative = (gScore[current] or math.huge)
                        + distance(node[1], node[2], nextNode[1], nextNode[2])
                    if tentative < (gScore[neighbour] or math.huge) then
                        cameFrom[neighbour] = current
                        gScore[neighbour] = tentative
                        heapPush(open, {
                            id = neighbour,
                            score = tentative + distance(nextNode[1],
                                nextNode[2], goal.x, goal.y),
                        })
                    end
                end
            end
        end
    end
    return nil
end

function Route.GetRouteCandidates(startPoint, endPoint, options)
    local best = Route.find(startPoint, endPoint, options)
    if not best then return nil end
    return { best = best, candidates = { best } }
end

Route.load()
return Route
