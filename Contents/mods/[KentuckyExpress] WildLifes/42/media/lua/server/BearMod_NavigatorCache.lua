-- Server-safe reader for Navigator's generated route caches.
--
-- Navigator normally restores graph.txt and roads.txt by compiling them as
-- Lua. Project Zomboid's server environment does not expose load/loadstring,
-- so that loader returns nil. These files are written in a stable, line-based
-- format; parse only the fields RouteSearch needs instead of executing them.

BearMod = BearMod or {}
BearMod.NavigatorCache = BearMod.NavigatorCache or {}

local Cache = BearMod.NavigatorCache

local function trim(value)
    return (string.gsub(value or "", "^%s*(.-)%s*$", "%1"))
end

local function indentOf(line)
    local prefix = string.match(line or "", "^(\t*)") or ""
    return #prefix
end

local function decodeQuotedAt(text, quoteAt)
    if not quoteAt or string.sub(text, quoteAt, quoteAt) ~= '"' then
        return nil, nil
    end
    local result, i, length = {}, quoteAt + 1, #text
    while i <= length do
        local char = string.sub(text, i, i)
        if char == '"' then
            return table.concat(result), i + 1
        end
        if char ~= "\\" then
            result[#result + 1] = char
            i = i + 1
        else
            local escaped = string.sub(text, i + 1, i + 1)
            if escaped == "n" then
                result[#result + 1] = "\n"
                i = i + 2
            elseif escaped == "r" then
                result[#result + 1] = "\r"
                i = i + 2
            elseif escaped == "t" then
                result[#result + 1] = "\t"
                i = i + 2
            elseif escaped == "\\" or escaped == '"' then
                result[#result + 1] = escaped
                i = i + 2
            elseif string.match(escaped, "%d") then
                local digits = string.match(string.sub(text, i + 1), "^(%d%d?%d?)")
                local number = tonumber(digits)
                if number then result[#result + 1] = string.char(number) end
                i = i + 1 + #(digits or "")
            else
                result[#result + 1] = escaped
                i = i + 2
            end
        end
    end
    return nil, nil
end

local function quotedAfter(text, marker, from)
    local markerAt = string.find(text, marker, from or 1, true)
    if not markerAt then return nil, nil end
    local quoteAt = string.find(text, '"', markerAt + #marker, true)
    return decodeQuotedAt(text, quoteAt)
end

local function numberAfter(text, field)
    return tonumber(string.match(text,
        field .. "%s*=%s*([%+%-]?[%d%.]+[eE]?[%+%-]?%d*)"))
end

local function bracketKey(text)
    return quotedAfter(text, "[")
end

local function openReader(path)
    if not getFileReader then return nil, "reader_api_unavailable" end
    local reader = getFileReader(path, false)
    if not reader then return nil, "file_missing:" .. tostring(path) end
    return reader, nil
end

function Cache.ParseGraph(path)
    local reader, openError = openReader(path or "Navigator/graph.txt")
    if not reader then return nil, openError end
    local graph = {
        nodes = {}, segmentNodes = {}, edges = {},
        stats = { nodes = 0, edges = 0 },
    }
    local section, currentSegment, currentFrom, currentEdge
    local lineCount = 0
    local ok, parseError = pcall(function()
        local line = reader:readLine()
        while line do
            lineCount = lineCount + 1
            local indent, text = indentOf(line), trim(line)
            if indent == 2 and text == "nodes = {" then
                section = "nodes"
            elseif indent == 2 and text == "segmentNodes = {" then
                section = "segmentNodes"
            elseif indent == 2 and text == "edges = {" then
                section = "edges"
            elseif section == "nodes" then
                if indent == 2 and text == "}," then
                    section = nil
                elseif indent == 3 then
                    local key = bracketKey(text)
                    local id = quotedAfter(text, "id =") or key
                    local x, y = numberAfter(text, "x"), numberAfter(text, "y")
                    if key and x and y then
                        graph.nodes[key] = { id = id, x = x, y = y }
                        graph.stats.nodes = graph.stats.nodes + 1
                    end
                end
            elseif section == "segmentNodes" then
                if indent == 2 and text == "}," then
                    section, currentSegment = nil, nil
                elseif indent == 3 and string.sub(text, 1, 2) == "[\"" then
                    local key = bracketKey(text)
                    if key then
                        currentSegment = {
                            a = quotedAfter(text, "a ="),
                            b = quotedAfter(text, "b ="),
                            nodes = {},
                        }
                        graph.segmentNodes[key] = currentSegment
                    end
                elseif indent == 5 and currentSegment
                        and string.sub(text, 1, 1) == "{" then
                    local id = quotedAfter(text, "id =")
                    local t = numberAfter(text, "t")
                    if id and t then
                        currentSegment.nodes[#currentSegment.nodes + 1] = {
                            id = id, t = t,
                        }
                    end
                elseif indent == 3 and text == "}," then
                    currentSegment = nil
                end
            elseif section == "edges" then
                if indent == 2 and text == "}," then
                    section, currentFrom, currentEdge = nil, nil, nil
                elseif indent == 3 and string.sub(text, 1, 2) == "[\"" then
                    currentFrom = bracketKey(text)
                    if currentFrom then graph.edges[currentFrom] = {} end
                elseif indent == 4 and text == "{" and currentFrom then
                    currentEdge = {}
                elseif indent == 5 and currentEdge then
                    if string.find(text, "from%s*=") then
                        currentEdge.from = quotedAfter(text, "from =")
                    elseif string.find(text, "to%s*=") then
                        currentEdge.to = quotedAfter(text, "to =")
                    elseif string.find(text, "length%s*=") then
                        currentEdge.length = numberAfter(text, "length")
                    elseif string.find(text, "segmentId%s*=") then
                        currentEdge.segmentId = quotedAfter(text, "segmentId =")
                    elseif string.find(text, "streetId%s*=") then
                        currentEdge.streetId = quotedAfter(text, "streetId =")
                    elseif string.find(text, "streetName%s*=") then
                        currentEdge.streetName = quotedAfter(text, "streetName =")
                    elseif string.find(text, "surface%s*=") then
                        currentEdge.surface = quotedAfter(text, "surface =")
                    end
                elseif indent == 4 and text == "}," and currentEdge then
                    local list = graph.edges[currentFrom]
                    list[#list + 1] = currentEdge
                    graph.stats.edges = graph.stats.edges + 1
                    currentEdge = nil
                elseif indent == 3 and text == "}," then
                    currentFrom = nil
                end
            end
            line = reader:readLine()
        end
    end)
    reader:close()
    if not ok then
        return nil, "parse_throw:" .. tostring(parseError)
            .. ":line=" .. tostring(lineCount)
    end
    if graph.stats.nodes < 1 or graph.stats.edges < 1 then
        return nil, string.format("incomplete:nodes=%d:edges=%d:lines=%d",
            graph.stats.nodes, graph.stats.edges, lineCount)
    end
    return graph, nil
end

function Cache.ParseRoads(path)
    local reader, openError = openReader(path or "Navigator/roads.txt")
    if not reader then return nil, openError end
    local roads = {
        cellSize = 100, segments = {}, spatialIndex = {},
        stats = { segments = 0, cells = 0 },
    }
    local section, segment, cellX, cellY
    local lineCount = 0
    local ok, parseError = pcall(function()
        local line = reader:readLine()
        while line do
            lineCount = lineCount + 1
            local indent, text = indentOf(line), trim(line)
            if indent == 2 and string.find(text, "^cellSize%s*=") then
                roads.cellSize = numberAfter(text, "cellSize") or 100
            elseif indent == 2 and text == "segments = {" then
                section = "segments"
            elseif indent == 2 and text == "spatialIndex = {" then
                section = "spatialIndex"
            elseif section == "segments" then
                if indent == 2 and text == "}," then
                    section, segment = nil, nil
                elseif indent == 3 and text == "{" then
                    segment = { bbox = {} }
                elseif indent == 4 and segment then
                    if string.find(text, "^id%s*=") then
                        segment.id = quotedAfter(text, "id =")
                    elseif string.find(text, "^streetId%s*=") then
                        segment.streetId = quotedAfter(text, "streetId =")
                    elseif string.find(text, "^streetName%s*=") then
                        segment.streetName = quotedAfter(text, "streetName =")
                    elseif string.find(text, "^source%s*=") then
                        segment.source = quotedAfter(text, "source =")
                    elseif string.find(text, "^surface%s*=") then
                        segment.surface = quotedAfter(text, "surface =")
                    elseif string.find(text, "^width%s*=") then
                        segment.width = numberAfter(text, "width")
                    elseif string.find(text, "^length%s*=") then
                        segment.length = numberAfter(text, "length")
                    elseif string.find(text, "^a%s*=") then
                        segment.a = {
                            x = numberAfter(text, "x"),
                            y = numberAfter(text, "y"),
                        }
                    elseif string.find(text, "^b%s*=") then
                        segment.b = {
                            x = numberAfter(text, "x"),
                            y = numberAfter(text, "y"),
                        }
                    end
                elseif indent == 5 and segment then
                    local field = string.match(text, "^(%a+)")
                    if field == "minX" or field == "minY"
                            or field == "maxX" or field == "maxY" then
                        segment.bbox[field] = numberAfter(text, field)
                    end
                elseif indent == 3 and text == "}," and segment then
                    roads.segments[#roads.segments + 1] = segment
                    roads.stats.segments = roads.stats.segments + 1
                    segment = nil
                end
            elseif section == "spatialIndex" then
                if indent == 2 and text == "}," then
                    section, cellX, cellY = nil, nil, nil
                elseif indent == 3 and text ~= "}," then
                    cellX = tonumber(string.match(text,
                        "^%[([%+%-]?%d+)%]%s*=%s*%{"))
                    if cellX then roads.spatialIndex[cellX] = {} end
                elseif indent == 4 and text ~= "}," and cellX then
                    cellY = tonumber(string.match(text,
                        "^%[([%+%-]?%d+)%]%s*=%s*%{"))
                    if cellY then
                        roads.spatialIndex[cellX][cellY] = {}
                        roads.stats.cells = roads.stats.cells + 1
                    end
                elseif indent == 5 and cellX and cellY then
                    local id = quotedAfter(text, "")
                    if id then
                        local cell = roads.spatialIndex[cellX][cellY]
                        cell[#cell + 1] = id
                    end
                elseif indent == 4 and text == "}," then
                    cellY = nil
                elseif indent == 3 and text == "}," then
                    cellX, cellY = nil, nil
                end
            end
            line = reader:readLine()
        end
    end)
    reader:close()
    if not ok then
        return nil, "parse_throw:" .. tostring(parseError)
            .. ":line=" .. tostring(lineCount)
    end
    if roads.stats.segments < 1 or roads.stats.cells < 1 then
        return nil, string.format("incomplete:segments=%d:cells=%d:lines=%d",
            roads.stats.segments, roads.stats.cells, lineCount)
    end
    return roads, nil
end

function Cache.LoadAll()
    if Cache.Graph and Cache.Roads then
        return Cache.Graph, Cache.Roads, nil
    end
    local graph, graphError = Cache.ParseGraph("Navigator/graph.txt")
    if not graph then return nil, nil, "graph:" .. tostring(graphError) end
    local roads, roadsError = Cache.ParseRoads("Navigator/roads.txt")
    if not roads then return nil, nil, "roads:" .. tostring(roadsError) end
    graph.roads = roads
    Cache.Graph, Cache.Roads = graph, roads
    return graph, roads, nil
end

return Cache
