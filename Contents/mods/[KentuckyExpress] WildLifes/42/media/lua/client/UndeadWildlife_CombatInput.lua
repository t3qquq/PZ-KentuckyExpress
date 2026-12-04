require "UndeadWildlife_Core"

local function onWeaponHitXp(owner, weapon, hitObject, damage, hitCount)
    if not isClient() or not owner or not weapon then
        return
    end
    if not instanceof(hitObject, "IsoAnimal") or not UndeadWildlife.HostileTypes or not UndeadWildlife.HostileTypes[hitObject:getAnimalType()] then
        return
    end
    if weapon:getType() == "BareHands" then
        sendClientCommand(owner, "UndeadWildlife", "BareHandHit", { id = hitObject:getOnlineID() })
    elseif damage and damage > 0 then
        sendClientCommand(owner, "UndeadWildlife", "AnimalAttackInterrupt", { id = hitObject:getOnlineID() })
    end
end

Events.OnWeaponHitXp.Add(onWeaponHitXp)
