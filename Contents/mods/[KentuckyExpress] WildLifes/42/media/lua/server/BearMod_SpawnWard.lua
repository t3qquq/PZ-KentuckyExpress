-- [KentuckyExpress] Bear deterrent sign removed (hardcore server).
-- The craft recipe, the inspect/place menu and the spawn protection are gone.
-- This stub keeps the API that BearMod_Behaviour.lua / BearMod_Retirement.lua
-- still call, so the bear AI needs no edits:
--   protected()       : never blocks a natural or revenge spawn
--   tryNearbyStrike() : bears no longer seek out signs
--   isWard()/store()  : a sign left in an old test save stays a breakable prop
-- BearMod_WardVisual.lua is kept so such a leftover sign still renders.
require "BearMod_Config"
BearMod = BearMod or {}
BearMod.SpawnWard = BearMod.SpawnWard or {}
local W = BearMod.SpawnWard
W.radius = 0

function W.isWard(o)
    return o and instanceof(o, "IsoThumpable")
        and o:getModData().BearModSpawnWard == true
end

function W.store()
    local s = ModData.getOrCreate("CrazyBearSpawnWardsV1")
    s.records = s.records or {}
    return s.records
end

function W.key(x, y, z)
    return tostring(math.floor(x)) .. ":" .. tostring(math.floor(y)) .. ":" .. tostring(math.floor(z))
end

function W.protected(x, y, z, source)
    return false
end

function W.flushAudit(source, force)
end

function W.tryNearbyStrike(bear, ai, now)
    return false
end

-- Old saves may hold sign records that would otherwise linger forever.
if not isClient() then
    Events.OnGameStart.Add(function()
        local records = W.store()
        local count = 0
        for key in pairs(records) do
            records[key] = nil
            count = count + 1
        end
        if count > 0 then
            print("[KentuckyExpress] BMWARD disabled: cleared " .. tostring(count) .. " legacy sign records")
        end
    end)
end
