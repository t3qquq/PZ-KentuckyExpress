-- [KentuckyExpress] Archery Fix - animal hits (server only)
--
-- Fletcher (id Fletcher, 0.13.0) with "Arrows Fly" on: in multiplayer the
-- shooter's client flies the arrow and calls animal:Hit() locally. On a client
-- IsoAnimal.hitConsequences never lowers health and IsoGameCharacter.Hit sends
-- no packet, while Fletcher's server only finds the animal for XP and the stuck
-- arrow. So a flying arrow never hurts an animal on a server.
--
-- This file applies that hit here, on the server, once Fletcher.serverFlight
-- has validated the report (nocked arrow, shot origin, reach, a live animal
-- near where the client saw it). The client's damage is used only up to what
-- this bow, arrow and archer can do. Zombies and players are untouched.
-- Fletcher's damage is on a zombie's scale (2 to 9 a hit), which kills any
-- animal outright through the engine's animal formula, so it is multiplied by
-- the sandbox option KEFletcher.AnimalDamage before the Hit.
-- Measured on the server (2026-12-14): the engine then takes the damage
-- x 0.12 (animals count as players: x 0.4, and a bow has no weapon level:
-- x 0.3), x 1.5 when the animal is not facing the archer, and removes that
-- x healthLossMultiplier / 0.025 x the animal's resistance gene.
--
-- Fletcher only accepts an animal within Fletcher.TARGET_NEAR (2 tiles) of
-- where the client saw it. The server-moved animals of this server (a
-- charging boar, a wolf in pursuit) are often farther than that from their
-- client copy, and half the hits were dropped. The animal is looked up by
-- its id here first, and the report is moved onto it when it is within
-- MAX_DRIFT tiles.
-- Bears take it through BearMod's own health ledger (BearMod_Behaviour.lua,
-- BearMod.Health.isFletcherFlight). Tripwire-trap bolts have no shooter on a
-- server, so they still do not hurt animals.
-- Fletcher is optional: without it this file does nothing.

if not isServer() then return end

local TAG = "[KE-FletcherFix] "

local active = false
pcall(function() active = getActivatedMods():contains("Fletcher") end)
if not active then
    print(TAG .. "Fletcher is not enabled: animal hit patch inactive")
    return
end

require "Fletcher/Server"

local F = Fletcher
if not (F and type(F.serverFlight) == "function" and type(F.resolveShot) == "function"
        and type(F.isBow) == "function" and type(F.shotStats) == "function") then
    print(TAG .. "Fletcher.serverFlight / resolveShot not found: animal hit patch inactive (Fletcher changed?)")
    return
end
if F.ke_serverFlight then return end            -- (already installed)

-- The report being checked by Fletcher.serverFlight right now (nil outside it).
local pending = nil

-- Tiles between an animal here and where the shooter's client hit it, at most.
local MAX_DRIFT = 8.0

--- The reported animal, found by its id: how far it is from where the client
--- hit it (nil: no such live animal). Moves the report onto it when Fletcher's
--- own check would miss it.
local function reconcileAnimal(m)
    local t = m.target
    local id = tonumber(t.id)
    if not id then return nil end
    local o = type(m.out) == "table" and m.out or {}
    local cx, cy = tonumber(t.x) or tonumber(o.x), tonumber(t.y) or tonumber(o.y)
    if not (cx and cy) then return nil end
    local animals = getCell().getAnimals and getCell():getAnimals()
    for i = 0, (animals and animals:size() or 0) - 1 do
        local a = animals:get(i)
        if a:getOnlineID() == id and not a:isDead() then
            local dx, dy = a:getX() - cx, a:getY() - cy
            local drift = math.sqrt(dx * dx + dy * dy)
            if drift > (F.TARGET_NEAR or 2.0) and drift <= MAX_DRIFT then t.x, t.y = a:getX(), a:getY() end
            return drift
        end
    end
    return nil
end

-- The most a single arrow can do: the bow's top roll x the vital zone x a
-- critical x a stealth shot, with a little slack for float rounding.
local function damageCap(shot, shooter, bow)
    local maxDamage, crit, vital, stealth = 2.5, 3, 2, 1.2
    pcall(function()
        local stats = F.shotStats(F.bowDef(bow) or {}, F.level(shooter), shot.arrow, bow, shot.fl, shooter)
        maxDamage = tonumber(stats.maxDamage) or maxDamage
    end)
    pcall(function() crit = math.max(1, tonumber(bow:getCriticalDamageMultiplier()) or crit) end)
    pcall(function() vital = tonumber(F.PROJ.vital) or vital end)
    pcall(function() stealth = math.max(1, tonumber(F.STEALTH.damage) or stealth) end)
    return maxDamage * vital * crit * stealth * 1.05
end

local function applyAnimalHit(shot, report)
    local animal, shooter, bow = shot.target, report.shooter, report.bow
    local animalType, id = "?", "?"
    pcall(function() animalType = tostring(animal:getAnimalType()) end)
    pcall(function() id = tostring(animal:getOnlineID()) end)
    if not shooter or not bow or not F.isBow(bow) then
        print(TAG .. "animal hit skipped type=" .. animalType .. " id=" .. id .. " reason=no_shooter_or_bow")
        return
    end
    if animal:isDead() then return end
    local damage = tonumber(report.damage) or 0
    if damage ~= damage or damage <= 0 then
        print(TAG .. "animal hit skipped type=" .. animalType .. " id=" .. id .. " reason=no_damage")
        return
    end
    local cap = damageCap(shot, shooter, bow)
    local capped = damage > cap
    if capped then damage = cap end
    local raw, scale = damage, SandboxVars.KEFletcher.AnimalDamage
    damage = raw * scale
    local before, after, dead = -1, -1, false
    pcall(function() before = animal:getHealth() end)
    -- (the arrow's own damage, for BearMod's health ledger: BearMod_Behaviour.lua)
    F.ke_animalHitRaw = raw
    local ok, err = pcall(function() animal:Hit(bow, shooter, damage, false, 1.0, false) end)
    F.ke_animalHitRaw = nil
    pcall(function() after = animal:getHealth() end)
    pcall(function() dead = animal:isDead() end)
    print(TAG .. "animal hit type=" .. animalType .. " id=" .. id
        .. " shooter=" .. tostring(shooter:getUsername())
        .. " bow=" .. tostring(bow:getFullType()) .. " arrow=" .. tostring(shot.arrow)
        .. string.format(" raw=%.3f scale=%.3f damage=%.3f cap=%.3f capped=%s drift=%.2f hp=%.3f->%.3f dead=%s",
            raw, scale, damage, cap, tostring(capped), report.drift or -1, before, after, tostring(dead))
        .. (ok and "" or (" ERROR " .. tostring(err))))
end

F.ke_serverFlight = F.serverFlight
F.ke_resolveShot = F.resolveShot

-- Fletcher keeps what it did with each report in F.shotLog and prints nothing,
-- so a refused shot (its arrow dropped at the shooter's feet) leaves no trace
-- in the server log. Say it here, with what the refusal was judged on.
local function logRefusal(player, m, entry)
    local result, refused = tostring(entry.result), entry.refused
    if string.sub(result, 1, 8) ~= "rejected" and string.sub(result, 1, 5) ~= "error" and refused == nil then return end
    local line = TAG .. "flight refused shooter=" .. tostring(player:getUsername())
        .. " result=" .. result .. " refused=" .. tostring(refused)
        .. " arrow=" .. tostring(entry.arrow) .. " target=" .. tostring(entry.target)
    pcall(function()
        local fr = type(m.from) == "table" and m.from or {}
        local o = type(m.out) == "table" and m.out or {}
        local vx, vy, vh = tonumber(fr.vx) or 0, tonumber(fr.vy) or 0, tonumber(fr.vh) or 0
        local dx, dy = (tonumber(o.x) or 0) - player:getX(), (tonumber(o.y) or 0) - player:getY()
        local bow = player:getPrimaryHandItem()
        local def = F.bowDef(bow) or {}
        line = line .. string.format(" out=%s flown=%.1f launch=%.1f bowSpeed=%.1f range=%s",
            tostring(o.kind), math.sqrt(dx * dx + dy * dy), math.sqrt(vx * vx + vy * vy + vh * vh),
            F.PROJ.speed[def.kind or "bow"] or 0, tostring(def.range))
    end)
    print(line)
end

F.serverFlight = function(player, m, ...)
    pending = nil
    if player and type(m) == "table" and type(m.target) == "table" and m.target.kind == "animal" then
        -- (the bow now: Fletcher spends the nocked arrow before it resolves the shot)
        pending = { shooter = player, bow = player:getPrimaryHandItem(), damage = m.damage }
        local ok, drift = pcall(reconcileAnimal, m)
        if ok then pending.drift = drift else print(TAG .. "animal lookup failed: " .. tostring(drift)) end
    end
    local report = pending
    local newest = F.shotLog and F.shotLog[#F.shotLog]
    local result = F.ke_serverFlight(player, m, ...)
    pending = nil
    local entry = F.shotLog and F.shotLog[#F.shotLog]
    if entry == newest then entry = nil end      -- (nothing was logged for this report)
    if player and type(m) == "table" and entry then
        local ok, err = pcall(logRefusal, player, m, entry)
        if not ok then print(TAG .. "flight refusal log failed: " .. tostring(err)) end
    end
    if report and not report.applied then
        -- Fletcher refused the report or found no live animal there: say why.
        print(TAG .. "animal report not applied shooter=" .. tostring(player:getUsername())
            .. " id=" .. tostring(m.target.id) .. " drift=" .. tostring(report.drift)
            .. " reached_resolve=" .. tostring(report.reached == true)
            .. " result=" .. tostring(entry and entry.result) .. " refused=" .. tostring(entry and entry.refused))
    end
    return result
end

-- Before Fletcher settles the arrow, so a kill counts for its XP and the corpse.
F.resolveShot = function(shot, ...)
    local report = pending
    pending = nil
    if report then report.reached = true end
    if report and type(shot) == "table" and shot.target and instanceof(shot.target, "IsoAnimal") then
        report.applied = true
        local ok, err = pcall(applyAnimalHit, shot, report)
        if not ok then print(TAG .. "animal hit failed: " .. tostring(err)) end
    end
    return F.ke_resolveShot(shot, ...)
end

print(TAG .. "animal hit patch active: validated arrow hits on animals are applied on the server")
