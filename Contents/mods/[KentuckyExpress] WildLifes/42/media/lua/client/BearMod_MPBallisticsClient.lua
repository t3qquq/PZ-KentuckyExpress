require "BearMod_ClientPerf"
require "BearMod_Config"
local sequence = getTimestampMs()

local function fired(player, weapon)
    if not isClient() or not BearMod.isEnabled() or not player
        or not player:isLocalPlayer() or not weapon or not weapon:isRanged()
        or player:isDead() or player:isDoShove() then return end
    -- SwingHitPoint is emitted at CombatManager.attackCollisionCheck, not at
    -- trigger press. Dry-fire/rack-only animation must not submit a ray.
    if player:getClickSound() ~= nil then return end
    local forward = player:getForwardDirection()
    if not forward then return end
    sequence = sequence + 1
    sendClientCommand(player, "BearModBallistics", "shot", {
        version = 1, seq = sequence,
        weapon = weapon:getFullType(), weaponId = weapon:getID(),
        x = player:getX(), y = player:getY(), z = player:getZ(),
        dx = forward:getX(), dy = forward:getY(),
    })
    if BearMod.isDebug("HEALTH") then
        print("BMBALLISTIC phase=mp_send seq=" .. tostring(sequence)
            .. " shooter=" .. tostring(player:getOnlineID())
            .. " weapon=" .. weapon:getFullType())
    end
end

Events.OnWeaponSwingHitPoint.Add(BearMod.ClientPerf.wrap("BearMod_MPBallisticsClient.OnWeaponSwingHitPoint.fired", fired))
