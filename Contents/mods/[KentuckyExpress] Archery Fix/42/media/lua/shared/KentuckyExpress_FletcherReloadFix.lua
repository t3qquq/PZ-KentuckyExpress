--[[
    [KentuckyExpress] Archery Fix - reload speed crash (client and server)

    Ported from "[B42] Fletcher Archery Fixes" 1.0.4 (Workshop 3838379817, ReloadSpeedFix.lua) so the
    server does not need that mod. The code is the original's; only the log tag changed. The guard
    field (ISReloadWeaponAction.fafix_setReloadSpeed) is kept, so if that mod is enabled too, whichever
    loads first installs and the other one stands down.

    The bug (vanilla 42.22.2, ISReloadWeaponAction.setReloadSpeed, line 104):
      With a weapon that has no magazine (bows, crossbows, revolvers, bolt actions, shotguns) it reads
      the AMMO STRAP slot with strap:getClothingItemName() without checking there is a strap. So with
      a fast-reload item worn or equipped (ALICE belt / chest rig, bandoliers) but NO ammo strap, it
      throws "attempted index: getClothingItemName of non-table: null" and the action breaks: arrows
      cannot be nocked.

    The fix:
      The vanilla function is WRAPPED, not replaced. In the one situation where it would crash the
      safe version below sets ReloadSpeed instead (same formula, the strap checked first). Everywhere
      else vanilla runs as usual (and if it still throws, the safe version is the fallback).
      Not Fletcher-only: it also covers vanilla revolvers / shotguns, so it runs without Fletcher too.
]]

require "TimedActions/ISReloadWeaponAction"

local TAG = "[KE-FletcherFix] "

if not (ISReloadWeaponAction and type(ISReloadWeaponAction.setReloadSpeed) == "function") then
    print(TAG .. "ISReloadWeaponAction.setReloadSpeed not found: reload fix inactive")
    return
end
if ISReloadWeaponAction.fafix_setReloadSpeed then return end      -- (already installed)

--- vanilla 42.22.2's formula, with the ammo strap checked before it is read
local function safeReloadSpeed(character, rack)
    local speed = 0.8
    if rack then
        speed = speed + (character:getPerkLevel(Perks.Reloading) * 0.04)
    else
        speed = speed + (character:getPerkLevel(Perks.Reloading) * 0.10)
        speed = speed - (character:getMoodles():getMoodleLevel(MoodleType.PANIC) * 0.05)
    end
    local gun = character:getPrimaryHandItem()
    local strap = character:getWornItem(ItemBodyLocation.AMMO_STRAP)
    local strapName = strap and strap:getClothingItem() and strap:getClothingItemName() or nil
    local reloadFast = character:hasEquippedTag(ItemTag.RELOAD_FAST_SHELLS) or character:hasEquippedTag(ItemTag.RELOAD_FAST_BULLETS)
        or character:hasEquippedTag(ItemTag.RELOAD_FAST_MAGAZINES)
    local fast = false
    if gun and gun.getAmmoType and (reloadFast or character:hasWornTag(ItemTag.RELOAD_FAST_MAGAZINES) or strapName) then
        local shell, magazine = false, false
        if gun:getAmmoType() == AmmoType.SHOTGUN_SHELLS then
            shell = true
        elseif gun:getMagazineType() then
            magazine = true
        end
        if magazine and (character:hasEquippedTag(ItemTag.RELOAD_FAST_MAGAZINES) or character:hasWornTag(ItemTag.RELOAD_FAST_MAGAZINES)) then
            fast = true
        elseif shell and (character:hasEquippedTag(ItemTag.RELOAD_FAST_SHELLS) or character:hasWornTag(ItemTag.RELOAD_FAST_SHELLS)
                or strapName == "AmmoStrap_Shells") then
            fast = true
        elseif not shell and not magazine and (character:hasEquippedTag(ItemTag.RELOAD_FAST_BULLETS) or character:hasWornTag(ItemTag.RELOAD_FAST_BULLETS)
                or strapName == "AmmoStrap_Bullets") then
            fast = true
        end
    end
    if fast then speed = speed * 1.15 end
    local vehicle = character:getVehicle()
    if vehicle and vehicle:getDriver() == character then speed = speed * 0.8 end
    character:setVariable("ReloadSpeed", speed)
end

local original = ISReloadWeaponAction.setReloadSpeed
ISReloadWeaponAction.fafix_setReloadSpeed = original
ISReloadWeaponAction.fafix_safeReloadSpeed = safeReloadSpeed
local caught = 0

--- true when vanilla would read the missing strap: a gun in hand, a fast-reload tag equipped or worn,
--- and no ammo strap worn. (1.0.1: these cases no longer go through vanilla at all, because the game
--- still shows the error window for an error caught by pcall, even though the reload itself works.)
local function wouldCrash(character)
    if not character:getPrimaryHandItem() then return false end
    local strap = character:getWornItem(ItemBodyLocation.AMMO_STRAP)
    if strap and strap:getClothingItem() then return false end
    return character:hasEquippedTag(ItemTag.RELOAD_FAST_SHELLS) or character:hasEquippedTag(ItemTag.RELOAD_FAST_BULLETS)
        or character:hasEquippedTag(ItemTag.RELOAD_FAST_MAGAZINES) or character:hasWornTag(ItemTag.RELOAD_FAST_MAGAZINES)
end

ISReloadWeaponAction.setReloadSpeed = function(character, rack, ...)
    local ok0, risky = pcall(wouldCrash, character)
    if ok0 and risky then
        local okS = pcall(safeReloadSpeed, character, rack)
        if okS then return end
    end
    local ok, err = pcall(original, character, rack, ...)
    if ok then return end
    caught = caught + 1
    if caught == 1 or caught % 100 == 0 then
        print(TAG .. "vanilla setReloadSpeed failed (#" .. tostring(caught) .. ": " .. tostring(err) .. "), safe version used")
    end
    local ok2, err2 = pcall(safeReloadSpeed, character, rack)
    if not ok2 then
        print(TAG .. "safe setReloadSpeed failed too: " .. tostring(err2) .. " (ReloadSpeed set to 1)")
        pcall(function() character:setVariable("ReloadSpeed", 1.0) end)
    end
end

print(TAG .. "reload speed fix active")
