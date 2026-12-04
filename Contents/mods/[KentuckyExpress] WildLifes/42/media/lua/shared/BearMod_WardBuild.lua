-- Use B42's normal construction timed action and server material consumption.
-- There is deliberately no client command that creates a free player-built sign.
require "BearMod_Config"
require "BearMod_WardVisual"
BearMod.WardBuild = BearMod.WardBuild or {}

function BearMod.WardBuild.OnIsValid(params)
    if not BearMod.WardVisual.sprite() then return false end
    local sq=params and params.square
    if not BearMod.isEnabled() or not sq or sq:getZ()~=0
        or sq:isWaterSquare() or not sq:isFree(false) then return false end
    -- Keep normal collision, reachability and safehouse checks enabled.
    if not isClient() then
        local W=BearMod.SpawnWard
        if not W or W.find(sq) then return false end
        local count=0
        for _ in pairs(W.store()) do count=count+1 end
        if count>=W.maxRecords then return false end
    end
    return true
end

function BearMod.WardBuild.OnCreate(params)
    local o=params and params.thumpable
    if not o then return end
    o:setName("Bear Deterrent Sign")
    o:setMaxHealth(200)
    o:setHealth(200)
    o:setBreakSound("BreakObject")
    o:setCanPassThrough(false)
    o:setBlockAllTheSquare(true)
    o:setIsThumpable(true)
    o:setIsContainer(false)
    o:setIsDismantable(true)
    o:getModData().BearModSpawnWard=true
    o:getModData().BearModWardCrafted=true
    BearMod.WardVisual.repair(o)
    if not isClient() then
        BearMod.SpawnWard.register(o)
        local sq=o:getSquare()
        if BearMod.SpawnWard.auditEnabled() then
            print(string.format("BMWARD phase=crafted pos=%d,%d,%d radius=30",
                sq:getX(),sq:getY(),sq:getZ()))
        end
    end
    -- Return nil: ISBuildIsoEntity transmits the completed object itself.
end
