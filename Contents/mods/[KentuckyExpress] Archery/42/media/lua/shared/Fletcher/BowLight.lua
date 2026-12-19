--[[
    Fletcher: lights on bows and crossbows (#56). Vanilla's weapon-part system does the work: a part with
    PartType Canon and TorchCone (HandWeapon.setWeaponPart keeps it as the weapon's active light) lights a
    cone from the archer while it's on, drains its battery (WeaponPart.update), saves with the weapon and
    syncs on servers. Attach and detach from the launcher's inventory menu, as on a pistol.

    The lights (animation/scripts/bow_lights.py is the table and GENERATES Fletcher_BowLights.txt):
    - a strapped flashlight per vanilla flashlight (Fletcher.Strapped*: the flashlight taped to an arrow shaft,
      the stabilizer bar): its range, strength and battery; every bow and crossbow. FL_Strap<Look> keeps the
      flashlight's charge, FL_Unstrap<Look> gives the flashlight (and the shaft) back with it.
    - the Bow Light (found, made for it: Compound Bow only; loot in server/Fletcher/Distributions.lua);
    - vanilla's Gun Light: crossbows and the Compound Bow (its MountOn extended here at load).
    Where it shows: on a crossbow, ModelWeaponPart lines (Fletcher_Items.txt) at the "gunlight" attachment of
    every crossbow model. A bow's hand model is the drawing hand's, so on a bow the light is a worn look on a
    stabilizer bar out of the riser's front (F.LIGHT_LOOKS; client/Fletcher/Bow.lua F.syncLightVisual).
    Turn it on and off with the light key (F, vanilla) or the reload radial's light slice (client/Fletcher/Radial.lua).
    F.applyBowSkill (Gear.lua) sets aiming time outright, so it adds the parts' AimingTimeModifier back
    (F.partAimingTime) and re-applies when the parts change (F.partsKey).
]]
require "Fletcher/Core"
require "Fletcher/Gear"
local F = Fletcher

-- strapped part -> the flashlight it's made from (bow_lights.py LIGHTS)
F.STRAPPED = {
    ["Fletcher.StrappedFlashlight"] = "Base.HandTorch",
    ["Fletcher.StrappedTorch"] = "Base.Torch",
    ["Fletcher.StrappedPenLight"] = "Base.PenLight",
    ["Fletcher.StrappedAngleHead"] = "Base.FlashLight_AngleHead",
    ["Fletcher.StrappedAngleHeadArmy"] = "Base.FlashLight_AngleHead_Army",
    ["Fletcher.StrappedCraftedFlashlight"] = "Base.Flashlight_Crafted",
}
F.STRAP_SOURCE = {}
for part, src in pairs(F.STRAPPED) do F.STRAP_SOURCE[src] = part end
-- every light part -> its look on a bow (bow_lights.py LOOKS: Bow.lua wears BowLightVisual_<look>_<Off|On>)
F.LIGHT_LOOKS = {
    ["Fletcher.StrappedFlashlight"] = "Flashlight", ["Fletcher.StrappedTorch"] = "Torch",
    ["Fletcher.StrappedPenLight"] = "PenLight", ["Fletcher.StrappedAngleHead"] = "AngleHead",
    ["Fletcher.StrappedAngleHeadArmy"] = "AngleHeadArmy", ["Fletcher.StrappedCraftedFlashlight"] = "Crafted",
    ["Fletcher.BowLight"] = "BowLight", ["Base.GunLight"] = "Gun",
}

--- Our launchers, sorted (MountOn lists)
function F.lightLaunchers()
    local out = {}
    for t in pairs(F.BOW_DEFS) do out[#out + 1] = t end
    table.sort(out)
    return out
end

--- Where the Gun Light fits: crossbows (rails) and the Compound Bow (an accessory mount), sorted
function F.gunLightLaunchers()
    local out = {}
    for t, def in pairs(F.BOW_DEFS) do
        if def.kind ~= "bow" or t == "Fletcher.CompoundBow" then out[#out + 1] = t end
    end
    table.sort(out)
    return out
end

--- Base.GunLight mounts on F.gunLightLaunchers too (MountOn is a list on the script item, copied into each new
--- part; DoParam replaces it, so vanilla's own entries are kept). Returns the new list.
function F.extendGunLightMounts()
    local item = getScriptManager():getItem("Base.GunLight")
    if not item then return nil end
    local have, list = {}, {}
    local probe = instanceItem("Base.GunLight")      -- (the script item has no getter: a new part copies its list)
    local cur = probe and probe.getMountOn and probe:getMountOn()
    for i = 0, (cur and cur:size() or 0) - 1 do
        local t = cur:get(i)
        if not have[t] then have[t] = true; list[#list + 1] = t end
    end
    for _, t in ipairs(F.gunLightLaunchers()) do
        if not have[t] then have[t] = true; list[#list + 1] = t end
    end
    item:DoParam("MountOn = " .. table.concat(list, ";"))
    return list
end

--- The sum of the attached parts' AimingTimeModifier (vanilla adds it on attach; F.applyBowSkill sets
--- aiming time outright, so it adds this back)
function F.partAimingTime(bow)
    local parts = bow and bow.getAllWeaponParts and bow:getAllWeaponParts()
    local n = 0
    for i = 0, (parts and parts:size() or 0) - 1 do n = n + parts:get(i):getAimingTime() end
    return n
end

--- What's attached, as a string (part of F.applyBowSkill's cache key, built every frame a bow is held: no
--- table, and "" with nothing attached)
function F.partsKey(bow)
    local parts = bow and bow.getAllWeaponParts and bow:getAllWeaponParts()
    local n = parts and parts:size() or 0
    if n == 0 then return "" end
    local key = parts:get(0):getFullType()
    for i = 1, n - 1 do key = key .. "," .. parts:get(i):getFullType() end
    return key
end

--- The light on this launcher (a weapon part that lights), or nil
function F.bowLight(bow)
    if not (bow and F.bowDef(bow) and bow.getActiveLight) then return nil end
    return bow:getActiveLight()
end

--- Is the launcher's light on?
function F.bowLightOn(bow)
    local l = F.bowLight(bow)
    return l ~= nil and l:isActivated()
end

--- Turn the launcher's light on or off (on = nil: toggle), as vanilla's light key does (synced on a server).
--- False if it has no light, or no charge to turn on.
function F.setBowLight(character, bow, on)
    local l = F.bowLight(bow)
    if not l then return false end
    if on == nil then on = not l:isActivated() end
    if on and l:getCurrentUsesFloat() <= 0 then return false end
    bow:setActivated(on)
    if character and isClient() and syncItemActivated then syncItemActivated(character, bow) end
    if on then bow:playActivateSound() else bow:playDeactivateSound() end
    return true
end

--- The light's charge, 0..100
function F.bowLightCharge(bow)
    local l = F.bowLight(bow)
    return l and math.floor(l:getCurrentUsesFloat() * 100 + 0.5) or 0
end

local function list(jl)
    local out = {}
    for i = 0, (jl and jl:size() or 0) - 1 do out[#out + 1] = jl:get(i) end
    return out
end

F.OnCreate = F.OnCreate or {}

--- Strap a flashlight: the part keeps the flashlight's charge
function F.OnCreate.strapFlashlight(data, character)
    local charge
    for _, it in ipairs(list(data:getAllConsumedItems())) do
        if F.STRAP_SOURCE[it:getFullType()] then charge = it:getCurrentUsesFloat() end
    end
    if not charge then return end
    for _, it in ipairs(list(data:getAllCreatedItems())) do
        if F.STRAPPED[it:getFullType()] then it:setCurrentUsesFloat(charge) end
    end
end

--- Unstrap: the flashlight gets the part's charge back
function F.OnCreate.unstrapFlashlight(data, character)
    local charge
    for _, it in ipairs(list(data:getAllConsumedItems())) do
        if F.STRAPPED[it:getFullType()] then charge = it:getCurrentUsesFloat() end
    end
    if not charge then return end
    for _, it in ipairs(list(data:getAllCreatedItems())) do
        if F.STRAP_SOURCE[it:getFullType()] then it:setCurrentUsesFloat(charge) end
    end
end

-- stable wrappers (as Seasoning.lua: the crafting engine keeps the function object it looked up)
F.hookImpl = F.hookImpl or { OnCreate = {} }
F.hookWrapper = F.hookWrapper or { OnCreate = {} }
for name, fn in pairs(F.OnCreate) do
    if fn ~= F.hookWrapper.OnCreate[name] then F.hookImpl.OnCreate[name] = fn end
    if not F.hookWrapper.OnCreate[name] then
        F.hookWrapper.OnCreate[name] = function(...) return F.hookImpl.OnCreate[name](...) end
    end
    F.OnCreate[name] = F.hookWrapper.OnCreate[name]
end

-- at load (scripts are read by now), and again on boot in case they weren't
pcall(F.extendGunLightMounts)
Events.OnGameBoot.Remove(F.onBowLightBoot or function() end)
F.onBowLightBoot = function() pcall(F.extendGunLightMounts) end
Events.OnGameBoot.Add(F.onBowLightBoot)

return F
