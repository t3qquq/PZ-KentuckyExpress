--[[
    Vanilla's ranged XP stays off Fletcher's bows (#47). Vanilla's OnWeaponHitXp handler
    (server/XpSystem/XpUpdate.lua xpUpdate.onWeaponHitXp) gives any ranged weapon's hit Aiming XP
    (x2.7 below Aiming 5). Bows and crossbows are ranged weapons to the game, so a bow hit that went
    through vanilla's own hit (flying arrows off; or point-blank, inside the bow's 0.5-tile vanilla range)
    also paid Aiming XP on top of Archery. The handler is swapped for one that skips Fletcher bows and runs
    vanilla's for everything else. Archery XP is Fletcher's own (Shots.lua, KillCredit.lua).
    Kept in F and removed / re-added on every load (a reload keeps exactly one).
]]
require "Fletcher/Core"
require "Fletcher/Gear"
local F = Fletcher

if xpUpdate and xpUpdate.onWeaponHitXp then
    F.vanillaWeaponHitXp = F.vanillaWeaponHitXp or xpUpdate.onWeaponHitXp
    Events.OnWeaponHitXp.Remove(F.vanillaWeaponHitXp)
    if F.onWeaponHitXp then Events.OnWeaponHitXp.Remove(F.onWeaponHitXp) end
    F.onWeaponHitXp = function(owner, weapon, ...)
        if weapon and F.isBow and F.isBow(weapon) then return end
        return F.vanillaWeaponHitXp(owner, weapon, ...)
    end
    Events.OnWeaponHitXp.Add(F.onWeaponHitXp)
end

--- At game start: if another mod replaced vanilla's handler after this file (xpUpdate.onWeaponHitXp is a different
--- function now, and that one is registered), wrap theirs instead and take its registration off, so guns still get
--- exactly one handler (not theirs and the old vanilla one through ours) and bows still none.
function F.xpGuardCheck()
    local now = xpUpdate and xpUpdate.onWeaponHitXp
    if not (now and F.vanillaWeaponHitXp) or now == F.vanillaWeaponHitXp then return false end
    Events.OnWeaponHitXp.Remove(now)
    F.vanillaWeaponHitXp = now
    if F.recordProblem then F.recordProblem("xpUpdate.onWeaponHitXp", "replaced by another mod after Fletcher: Fletcher's bow filter now wraps the new one") end
    return true
end
Events.OnGameStart.Add(function() F.xpGuardCheck() end)

return F
