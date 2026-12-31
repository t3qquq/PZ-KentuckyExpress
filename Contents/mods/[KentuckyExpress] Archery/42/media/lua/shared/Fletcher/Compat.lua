--[[
    Fletcher: getting along with other mods. (Better Dressed - Transmog is handled in BodyLocation.lua: it has to
    happen before game boot.)

    Traits As Skills (traitsAsSkills): every ranged shot ("shoot", from OnWeaponSwingHitPoint when the weapon
    isRanged) costs Hearing, as a gunshot would; bows and crossbows are ranged weapons to the game, so archers went
    deaf. Its handler is local, but it applies changes through the global TASSpectrumSystem.addXP: wrapped once
    (TASSpectrumSystem.fl_wrapped) to drop a shot's Hearing loss (an "active_loss" to TAS.Hearing) while a Fletcher
    launcher is in hand. Shooting still raises what it raises (Vision, Belicosity). The wrapper calls
    F.tasAddXP by name, so reloads apply.

    Gunworks Framework (SWMG; Guns of Marz and other packs need it): its hooks on every ranged weapon's shot
    (ISReloadWeaponAction.canShoot / onShoot) and on every reload, rack and unload end call its
    Animations.lockActionOpen / CallAnimate, which take the weapon out of the hands and put it back
    (CallSyncHandWeaponFields: setPrimaryHandItem(nil), then the weapon, then resetEquippedHandsModels), twice per
    shot (the "action lock" opens, then closes 10 ticks later). A bow is chambered once nocked, so each shot,
    nock and let-down unequipped and re-equipped it (22 equip events in one animation tour, 2 without Gunworks):
    the character read as bare-handed for a moment and the draw, release and hand models restarted. Those three
    are looked up on the module table at each call, so wrapping them there skips Fletcher launchers (F.isLauncher)
    everywhere. (Its fire nodes need FireMode Real*, and its reload hooks only touch guns it registered.)

    Mods that replace vanilla items (Dog Tired Firearms: every Base.ShotgunShells, in loot and in every inventory
    once a game minute, becomes its Base.DTF_Shells12ga, which carries only base:ammo, not base:shotgunshell): a
    Fletcher input that takes the vanilla item would have nothing left (the Impact Fuze, and the Blasting and
    Concussion Arrows after it). F.SUBSTITUTES (vanilla full type -> other mods' items that stand in for it) is added
    at load to every Fletcher recipe input that accepts the vanilla item (F.compatSubstitutes: both of the input's
    lists, the item scripts and the full types the craft matches inventory items by; the script can't name items
    that may not exist). A new replacing mod is one line there. Diagnostics' recipe check (F.checkRecipeInputs) flags
    any input with nothing the game can find.
    Tactical Hold Complete (TacHoldFork): every update, any two-handed ranged weapon held (not aiming, moving,
    sneaking or busy) gets its right-hand mask (RightHandMask = TacGunPose...: Bob_TAC on the right arm over the
    base animation), kept up to 4 s into aiming: a bow's string arm took a rifle hold, also into the draw (found by
    tools/anim_check.py). Its update is local, but it asks the global TacHold.getRequiredAiming() for the Aiming
    level the pose needs: wrapped to answer more than anyone has while a local player holds a Fletcher launcher, so
    TacHold clears its own mask for bows and crossbows and guns keep it. (It can't tell which local player asked: in
    split screen, only when no local player holds a two-handed gun.) KE: poses it puts on other players, and leftover
    ones, are taken off in client/Fletcher/TacHoldMask.lua (replaces the separate DTG Bow Fix mod).
]]
require "Fletcher/Core"
local F = Fletcher

--- Is this change a bow shot's Hearing loss (to drop)?
function F.tasIsBowHearingLoss(player, id, amount, xpKind)
    if id ~= "TAS.Hearing" or not amount or amount >= 0 or xpKind ~= "active_loss" then return false end
    local held = player and player.getPrimaryHandItem and player:getPrimaryHandItem()
    return held ~= nil and F.BOW_DEFS ~= nil and F.BOW_DEFS[held:getFullType()] ~= nil
end

function F.tasAddXP(orig, player, id, amount, xpKind, ...)
    if F.tasIsBowHearingLoss(player, id, amount, xpKind) then
        F.tasDropped = (F.tasDropped or 0) + 1
        return false
    end
    return orig(player, id, amount, xpKind, ...)
end

--- Wrap Traits As Skills' addXP (if it's there; once). True when wrapped.
function F.compatTraitsAsSkills()
    local S = TASSpectrumSystem
    if not (S and type(S.addXP) == "function") then return false end
    if S.fl_wrapped then return true end
    S.fl_wrapped = true
    local orig = S.addXP
    S.addXP = function(...) return F.tasAddXP(orig, ...) end
    return true
end

--- Gunworks' Animations module (nil without Gunworks)
function F.gunworksAnimations()
    local am = getActivatedMods and getActivatedMods()
    if not (am and am:contains("SWMG")) then return nil end
    local ok, A = pcall(require, "WeaponSystems/Utils/Animations")
    return ok and type(A) == "table" and A or nil
end

--- Make Gunworks' re-equip calls skip Fletcher launchers (once). True when wrapped.
function F.compatGunworks()
    local A = F.gunworksAnimations()
    if not A then return false end
    if A.fl_wrapped then return true end
    for _, name in ipairs({ "lockActionOpen", "CallAnimate", "CallSyncHandWeaponFields" }) do
        local orig = A[name]
        if type(orig) == "function" then
            A[name] = function(player, weapon, ...)
                if F.isLauncher(weapon) then
                    F.gunworksSkipped = (F.gunworksSkipped or 0) + 1
                    return
                end
                return orig(player, weapon, ...)
            end
        end
    end
    A.fl_wrapped = true
    return true
end

F.SUBSTITUTES = {
    ["Base.ShotgunShells"] = { "Base.DTF_Shells12ga", "Base.DTF_Shells12Slug" },     -- (Dog Tired Firearms)
}

--- Add F.SUBSTITUTES to every Fletcher recipe input that takes the vanilla item (once each). Returns how many items
--- were added (0 when there's nothing to add: a substitute's mod isn't loaded, or already done).
function F.compatSubstitutes()
    local sm = getScriptManager()
    if not (sm.getAllCraftRecipes and sm.FindItem) then return 0 end
    local wanted = {}
    for vanilla, subs in pairs(F.SUBSTITUTES) do
        local v = sm:FindItem(vanilla)
        local have = {}
        for _, t in ipairs(subs) do
            local it = sm:FindItem(t)
            if it then have[#have + 1] = { t = t, it = it } end
        end
        if v and #have > 0 then wanted[#wanted + 1] = { v = v, subs = have } end
    end
    if #wanted == 0 then return 0 end
    local added = 0
    local recipes = sm:getAllCraftRecipes()
    for i = 0, recipes:size() - 1 do
        local r = recipes:get(i)
        if tostring(r:getScriptObjectFullType()):find("^Fletcher%.") then
            local inputs = r:getInputs()
            for j = 0, inputs:size() - 1 do
                local input = inputs:get(j)
                local list = input:getPossibleInputItems()
                for _, w in ipairs(wanted) do
                    if list and list:contains(w.v) then
                        -- (both of the input's lists: the item scripts, and the full types it matches items by)
                        local names = input:getItems()
                        for _, s in ipairs(w.subs) do
                            if not list:contains(s.it) then list:add(s.it); added = added + 1 end
                            if names and not names:contains(s.t) then names:add(s.t) end
                        end
                    end
                end
            end
        end
    end
    return added
end

--- Is a local player holding a Fletcher launcher, and none a two-handed gun (Tactical Hold's question)?
function F.tacHoldSkip()
    local launcher, gun = false, false
    for pn = 0, getNumActivePlayers() - 1 do
        local p = getSpecificPlayer(pn)
        local w = p and p:getPrimaryHandItem()
        if w and F.isLauncher(w) then launcher = true
        elseif w and instanceof(w, "HandWeapon") and w:isRanged() and w:isTwoHandWeapon() then gun = true end
    end
    return launcher and not gun
end

--- Make Tactical Hold leave launchers alone (once). True when wrapped.
function F.compatTacHold()
    local T = TacHold
    if not (T and type(T.getRequiredAiming) == "function") then return false end
    if T.fl_wrapped then return true end
    local orig = T.getRequiredAiming
    T.getRequiredAiming = function(...)
        if F.tacHoldSkip() then return 1000 end
        return orig(...)
    end
    T.fl_wrapped = true
    return true
end

F.compatTraitsAsSkills()                 -- (it loaded first)
F.compatGunworks()
F.compatTacHold()
F.compatSubstitutes()
Events.OnGameBoot.Add(function() F.compatSubstitutes() end)
Events.OnGameStart.Add(function() F.compatTraitsAsSkills(); F.compatGunworks(); F.compatSubstitutes(); F.compatTacHold() end)
if Events.OnServerStarted then Events.OnServerStarted.Add(function() F.compatTraitsAsSkills(); F.compatGunworks(); F.compatSubstitutes() end) end

return F
