require "NPCs/BodyLocations"

PZNordicShared = {
    location = ItemBodyLocation.get(ResourceLocation.of("pznordic:skis")),
    channel = "NordicGear",
    modes = { ready = true, stride = true, push = true, glide = true, brake = true },
}

BodyLocations.getGroup("Human"):getOrCreateLocation(PZNordicShared.location)

local kits = {
    ["NordicGear.Matrix"] = true,
    ["NordicGear.Hartola"] = true,
    ["NordicGear.Equipe"] = true,
}

function PZNordicShared.isKit(item)
    return item and kits[item:getFullType()] == true
end

function PZNordicShared.canRide(player)
    return not player:isDead() and not player:getVehicle() and
        not player:isOnFloor() and not player:isClimbing()
end

function PZNordicShared.hasFreeHands(player)
    return not player:getPrimaryHandItem() and not player:getSecondaryHandItem()
end
