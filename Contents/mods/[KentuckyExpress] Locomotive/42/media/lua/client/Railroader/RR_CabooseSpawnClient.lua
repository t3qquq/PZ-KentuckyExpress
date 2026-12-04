--***********************************************************************
-- Railroader / RR_CabooseSpawnClient -- THE WORLD'S CABOOSES APPEAR: THE SINGLEPLAYER BINDING
-- (Task 3.F phase 10c, 2026-10-16; the work moved to shared/RR_CabooseSpawnWork for phase 10d the same
-- day). This file only says how singleplayer stands a caboose, fills a container and couples a cut; the
-- plan, the appearance, the seed, the filling and the tail are RR_CabooseSpawnWork's, run the same on a
-- server (server/RR_ServerCabooseSpawn).
--
-- A connected client AND the co-op host's process stand down: the host's own server process runs the
-- server half, and both would otherwise roll a plan and stand a caboose.
--
--   RR.CabooseSpawnClient.report()         plan, appeared, waiting, seeding
--   RR.CabooseSpawnClient.forget()         [debug] drop the plan (the next tick rolls a new one;
--                                          cabooses already standing stay)
--***********************************************************************

if isServer() and not isClient() then return end

require("Railroader/RR_CabooseSpawnWork")
RR = RR or {}
local W = RR.CabooseSpawnWork
-- SC reads through to the work (SC.tick, SC.last, SC.counts ...) and adds the singleplayer console verbs
local SC = setmetatable({}, { __index = W })
RR.CabooseSpawnClient = SC

local function blocked()
    return isClient() == true or isServer() == true
end

local function players()
    local out = {}
    pcall(function()
        for i = 0, getNumActivePlayers() - 1 do
            local p = getSpecificPlayer(i)
            if p and not p:isDead() then out[#out + 1] = p end
        end
    end)
    return out
end

local function spawnZombies(c, u, n)
    local p = (RR.Cars and RR.Cars.unitPose and RR.Cars.unitPose(c, u)) or u.rigid
    local g = RR.Consist.KINDS[W.KIND] and RR.Consist.KINDS[W.KIND].interior
    if not (p and g) then return 0 end
    local made = 0
    local spots = { -1.6, 0.0, 1.6 }
    for k = 1, math.min(n, #spots) do
        local x, y = p.x + p.dirX * spots[k], p.y + p.dirY * spots[k]
        pcall(function()
            local list = addZombiesInOutfit(math.floor(x), math.floor(y), 0, 1, nil, 50)
            local z = list and list:size() > 0 and list:get(0)
            if z then
                z:setX(x); z:setY(y); z:setZ((p.z or 0) + g.deckZ)
                pcall(function() z:setLastX(x); z:setLastY(y); z:setLastZ((p.z or 0) + g.deckZ) end)
                made = made + 1
            end
        end)
    end
    return made
end

local io = {
    blocked = blocked,
    players = players,
    spawnStanding = function(spec)
        if not (RR.Cuts and RR.Cuts.spawnStanding) then return nil, "RR_Cuts not loaded" end
        return RR.Cuts.spawnStanding(spec)
    end,
    saved = function(c, u) if RR.Cars and RR.Cars.saveUnit then RR.Cars.saveUnit(u) end end,
    containerFor = function(u, part)
        local F = RR.CabooseFixClient
        local key = W.LOCKER[part] or "stove"
        return F and F.containerFor and F.containerFor(u.id, u.kind, key) or nil
    end,
    addWater = function(u, litres)
        local F = RR.CabooseFixClient
        local b = F and F.box and F.box[u.id]
        local fc = nil
        pcall(function() fc = b and b.obj and b.obj:getFluidContainer() end)
        if not fc then return false end
        if (litres or 0) > 0 then pcall(function() fc:addFluid(FluidType.Water, litres) end) end
        return true
    end,
    holdContainers = function(rec, i, u)
        return RR.CarHold and RR.CarHold.containers and RR.CarHold.containers(u) or nil
    end,
    addItem = function(cont, item, dress)
        local it = nil
        pcall(function() it = cont:AddItem(item) end)
        if it and dress then dress(it) end
        return it
    end,
    join = function(a, b) return RR.Cuts and RR.Cuts.join and RR.Cuts.join(a, b) or nil end,
    cuts = function() return RR.Cuts and RR.Cuts.active or {} end,
    zombies = spawnZombies,
    cabooses = function(out)
        local F = RR.CabooseFixClient
        if F and F.cabooses then return F.cabooses(out) end
        for k = #out, 1, -1 do out[k] = nil end
        return out
    end,
}
W.bind(io, "singleplayer")

function SC.report() W.report() end

function SC.forget()
    if not (RR.Debug and RR.Debug.isOn and RR.Debug.isOn()) then print("[Railroader] forget() needs RR.Debug.set(true)"); return end
    W.forgetPlan()
end

Events.OnTick.Add(W.tick)
print("[Railroader] RR_CabooseSpawnClient.lua: loaded OK (phase 10 singleplayer binding -- RR.CabooseSpawnClient.report())")
return SC
