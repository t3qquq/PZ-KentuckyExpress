-- Stable tile-definition identity is required by IsoThumpable save/network IO.
require "BearMod_Config"
BearMod.WardVisual = BearMod.WardVisual or {}
local V=BearMod.WardVisual
V.name="BearModSpawnWard_0"

function V.sprite()
    local s=IsoSpriteManager.instance:getSprite(V.name)
    if s and s:getName()==V.name and s:getID()>=0 then return s end
    if not V.warned then
        print("BMWARD ERROR: missing registered tile BearModSpawnWard_0; check tiledef installation on all peers")
        V.warned=true
    end
end

function V.repair(o)
    if not o or not instanceof(o,"IsoThumpable")
        or o:getModData().BearModSpawnWard~=true then return false end
    local registered=V.sprite()
    if not registered then return false end
    local current=o:getSprite()
    -- setClosedSprite updates both the displayed sprite and serialized closed ID.
    o:setClosedSprite(registered)
    if current==registered then return false end
    o:setName("Bear Deterrent Sign")
    if isServer() then o:transmitUpdatedSpriteToClients() end
    return true
end

function V.square(sq)
    if not sq then return end
    local objects=sq:getObjects()
    for i=0,objects:size()-1 do V.repair(objects:get(i)) end
end

-- Repair tagged legacy objects when terrain loads, including on MP clients.
Events.LoadGridsquare.Add(V.square)
Events.OnObjectAdded.Add(V.repair)
