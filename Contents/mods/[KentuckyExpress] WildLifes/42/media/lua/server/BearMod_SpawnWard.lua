-- Server-owned, destructible spawn protection. No terrain loading,
-- virtual bear relocation, periodic A*, or client-authoritative protection.
require "BearMod_Config"
require "BearMod_WardBuild"
BearMod = BearMod or {}
BearMod.SpawnWard = BearMod.SpawnWard or {}
local W = BearMod.SpawnWard
W.radius = 30
W.maxRecords = 128 -- Prototype safety limit; never evict a live installation.
W.sprite = "BearModSpawnWard_0" -- Vanilla wood-sign proportions and anchor.

function W.refreshAppearance(o)
    return BearMod.WardVisual.repair(o)
end

function W.store()
    local s = ModData.getOrCreate("CrazyBearSpawnWardsV1")
    s.records = s.records or {}
    return s.records
end

function W.key(x,y,z)
    return tostring(math.floor(x))..":"..tostring(math.floor(y))..":"..tostring(math.floor(z))
end

function W.isWard(o)
    return o and instanceof(o,"IsoThumpable")
        and o:getModData().BearModSpawnWard == true
end

function W.find(square)
    if not square then return nil end
    local objects = square:getObjects()
    for i=0,objects:size()-1 do
        local o = objects:get(i)
        if W.isWard(o) then return o end
    end
end

function W.register(o)
    if not W.isWard(o) or not o:getSquare() then return end
    W.refreshAppearance(o)
    local sq = o:getSquare()
    W.store()[W.key(sq:getX(),sq:getY(),sq:getZ())] = {
        x=sq:getX(), y=sq:getY(), z=sq:getZ(), radius=W.radius,
    }
end

function W.removed(o)
    if not W.isWard(o) or not o:getSquare() then return end
    local sq = o:getSquare()
    W.store()[W.key(sq:getX(),sq:getY(),sq:getZ())] = nil
end

function W.auditEnabled()
    return BearMod.isDebug and (BearMod.isDebug("SPAWN") or BearMod.isDebug("AI_STATE"))
end

function W.flushAudit(source,force)
    local a=W.audit and W.audit[source]
    if not a or not W.auditEnabled() then return end
    local now=getTimestampMs()
    if not force and now-a.started<10000 then return end
    print(string.format("BMWARD phase=spawn_candidates source=%s checked=%d blocked=%d outsideProtection=%d firstBlocked=%s ward=%s radius=30",
        source,a.checked,a.blocked,a.checked-a.blocked,a.firstBlocked or "none",a.ward or "none"))
    W.audit[source]=nil
end

function W.auditCandidate(source,x,y,z,ward)
    if not source or not W.auditEnabled() then return end
    W.audit=W.audit or {}
    local a=W.audit[source] or {started=getTimestampMs(),checked=0,blocked=0}
    W.audit[source]=a
    a.checked=a.checked+1
    if ward then
        a.blocked=a.blocked+1
        a.firstBlocked=a.firstBlocked or string.format("%.1f,%.1f,%d",x,y,z)
        a.ward=a.ward or W.key(ward.x,ward.y,ward.z)
    end
    -- Throttle diagnostics only, never simulation timing or spawn decisions.
    W.flushAudit(source,false)
end

function W.protected(x,y,z,source)
    -- The registry, not getGridSquare(), owns protection across terrain unload.
    for _,r in pairs(W.store()) do
        if r.z == math.floor(z) and (x-r.x-.5)^2+(y-r.y-.5)^2 <= r.radius^2 then
            W.auditCandidate(source,x,y,z,r)
            return true
        end
    end
    W.auditCandidate(source,x,y,z,nil)
    return false
end

function W.reconcile()
    if isClient() then return end
    W.flushAudit("revenge",false)
    local cell = getCell()
    if not cell then return end
    -- Event removal is immediate. This low-frequency repair covers external mods
    -- which remove an object without firing the normal removal event.
    for key,r in pairs(W.store()) do
        local sq = cell:getGridSquare(r.x,r.y,r.z)
        if sq and sq:getChunk() then
            local o=W.find(sq)
            if o then W.refreshAppearance(o) else W.store()[key]=nil end
        end
    end
end

function W.command(module,command,player,args)
    if module ~= "BearModWard" or isClient() or not BearMod.isEnabled()
        or not player or player:isDead() or type(args) ~= "table" then return end
    if command ~= "place" and command ~= "remove" and command ~= "inspect" then return end
    -- Normal construction is handled by the vanilla recipe. Free place/remove
    -- remain admin testing commands; inspection is available to all players.
    if command~="inspect" then
        if not BearMod.isTestSpawnEnabled() then return end
        if isServer() and string.lower(tostring(player:getAccessLevel())) ~= "admin" then return end
    end
    local x,y,z=tonumber(args.x),tonumber(args.y),tonumber(args.z)
    if not x or not y or not z or x~=x or y~=y or z~=z
        or math.abs(x)>100000 or math.abs(y)>100000 or z~=0 then return end
    x,y=math.floor(x),math.floor(y)
    if math.floor(player:getZ())~=z or (player:getX()-x-.5)^2+(player:getY()-y-.5)^2>4^2 then return end
    local cell=getCell()
    local sq=cell and cell:getGridSquare(x,y,z)
    if not sq or not sq:getChunk() then return end
    local o=W.find(sq)
    if o then W.refreshAppearance(o) end
    if command == "inspect" then
        local message="BearMod ward: "..(W.protected(x+.5,y+.5,z) and "PROTECTED (30 tiles)" or "UNPROTECTED")
        if isServer() then sendServerCommand(player,"BearModWard","status",{message=message})
        else player:Say(message) end
        return
    end
    if command == "remove" then
        if o then
            sq:transmitRemoveItemFromSquare(o)
            if not W.find(sq) then W.store()[W.key(x,y,z)]=nil end
        end
        return
    end
    if o or sq:isWaterSquare() or not sq:isFree(false) then return end
    local count=0
    for _ in pairs(W.store()) do count=count+1 end
    if count>=W.maxRecords then return end
    if not BearMod.WardVisual.sprite() then return end
    o=IsoThumpable.new(cell,sq,W.sprite,false,{})
    o:setName("Bear Deterrent Sign")
    o:setMaxHealth(200)
    o:setHealth(200)
    o:setBreakSound("BreakObject")
    o:setBlockAllTheSquare(true)
    o:setIsThumpable(true)
    o:setIsContainer(false)
    o:getModData().BearModSpawnWard=true
    sq:AddSpecialObject(o)
    sq:RecalcAllWithNeighbours(true)
    W.register(o)
    o:transmitCompleteItemToClients()
end

function W.tryNearbyStrike(bear,ai,now)
    -- Opportunistic only: no lure, no replacement of combat/retreat/food goals.
    if ai.state~="ROAM" or ai.target or ai.recovering
        or now<(ai.wardCheckAt or 0) then return false end
    ai.wardCheckAt=now+2000
    local d=bear:getModData()
    if (tonumber(d.BearModAggression) or .5)<.7 and not d.BearModRevengeHuntActive then return false end
    local x,y,z=bear:getX(),bear:getY(),math.floor(bear:getZ())
    local cell=getCell()
    if not cell then return false end
    for _,r in pairs(W.store()) do
        local dx,dy=r.x+.5-x,r.y+.5-y
        local distanceSq=dx*dx+dy*dy
        if r.z==z and distanceSq>.01 and distanceSq<=1.8^2 then
            local o=W.find(cell:getGridSquare(r.x,r.y,z))
            -- Never strike through a wall or an intervening object. The ward
            -- itself is allowed as the first blocking object.
            if o then
                local edge=BearMod.Obstacles.classifyBetween(x,y,r.x+.5,r.y+.5,z)
                if not edge.blocksMovement or edge.object==o then
                    ai.wardCheckAt=now+10000
                    return BearMod.beginWalkObstacleStrike(bear,o,dx,dy,now)
                end
            end
        end
    end
    return false
end

if not isClient() then
    Events.OnClientCommand.Add(W.command)
    Events.OnObjectAdded.Add(W.register)
    Events.OnObjectAboutToBeRemoved.Add(W.removed)
    Events.OnDestroyIsoThumpable.Add(W.removed)
    Events.EveryOneMinute.Add(W.reconcile)
end
