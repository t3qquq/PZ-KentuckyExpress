require "BearMod_Config"
BearMod.ClientPerf = BearMod.ClientPerf or {}
local P = BearMod.ClientPerf
local stats = {}
local started = getTimestampMs()
local nextReport = started + 5000
local previousEnd, gapMax, depth, reportCost = nil, 0, 0, 0
local function pack(...) return {n=select("#",...), ...} end
-- Only BearMod callbacks are wrapped; no global event or engine replacement.
function P.wrap(name, fn)
    return function(...)
        if isServer() or not BearMod.isDebug("MOVEMENT") then
            return fn(...)
        end
        local begin = getTimestampMs()
        if depth == 0 and previousEnd then gapMax = math.max(gapMax, begin-previousEnd) end
        depth = depth+1
        local s = stats[name]
        if not s then s={count=0,total=0,max=0,slow=0}; stats[name]=s end
        -- Preserve nil/multiple returns and restore nesting even on errors.
        local result = pack(pcall(fn, ...))
        local finished = getTimestampMs()
        depth = depth-1
        local cost = finished-begin
        s.count=s.count+1; s.total=s.total+cost; s.max=math.max(s.max,cost)
        if cost>=50 then s.slow=s.slow+1 end
        if depth == 0 and finished>=nextReport then
            local rows={}
            for label,v in pairs(stats) do
                rows[#rows+1]=string.format("%s:calls=%d,total=%d,max=%d,slow50=%d",label,v.count,v.total,v.max,v.slow)
                v.count,v.total,v.max,v.slow=0,0,0,0
            end
            table.sort(rows)
            print(string.format("BMCLIENTPERF v=2 realm=%s sessionMs=%d callbackGapMaxMs=%d previousReportMs=%d inclusive=true callbacks={%s}",
                isClient() and "MP_CLIENT" or "SP", finished-started,gapMax,reportCost,table.concat(rows,";")))
            reportCost=getTimestampMs()-finished
            gapMax=0
            nextReport=finished+5000
        end
        if depth == 0 then previousEnd=getTimestampMs() end
        if not result[1] then error(result[2],0) end
        return unpack(result,2,result.n)
    end
end
