--[[
    Fletcher: noticing the local player's bow shots. With true projectiles on (single player,
    F.projectileMode) a shot is handed to F.launchProjectile (client/Fletcher/Flight.lua) instead.

    The shot itself is the game's ranged attack (the bow is built on it): it consumes the nocked
    arrow and resolves the hit. This file sees each shot (and what it hit) and hands it on:
      singleplayer -> F.resolveShot here (shared/Fletcher/Shots.lua: XP, breakage, where it lands)
      multiplayer  -> a "shot" command to the server, which resolves it with ITS record of the
                      nocked arrow (server/Fletcher/Server.lua), so a client can't make arrows up
]]

require "Fletcher/Core"
require "Fletcher/Skill"
require "Fletcher/Gear"
require "Fletcher/FireLight"
require "Fletcher/Shots"
local F = Fletcher

F.RESOLVE_MS = 400           -- wait this long after the release for a hit to be reported
-- F.SEND_SHOTS = false: tests only (tests/mp_archery.lua), multiplayer shots aren't reported

F.pendingShots = F.pendingShots or {}

-- (only a player: other mods fire these events with other attackers, e.g. Bandits' melee hits pass
-- getCell():getFakeZombieForHit(), an IsoZombie, which has no isLocalPlayer: calling it threw inside their
-- Hit and crashed the game to the menu, #11)
local function isBowShot(character, weapon)
    return character and weapon and instanceof(character, "IsoPlayer") and character:isLocalPlayer()
        and F.BOWS and F.BOWS[weapon:getFullType()]
end

-- One shot = the bow's nocked arrow leaving the string during an attack. OnWeaponSwing fires every
-- frame of the attack (8 times for one shot), so it only marks "attacking now"; the shot is the
-- loaded -> empty change of the bow, seen once, within SWING_WINDOW_MS of a swing (an unload action
-- also empties the bow, without a swing).
F.SWING_WINDOW_MS = 1500
F.shooters = F.shooters or {}

function F.onWeaponSwing(character, weapon)
    if not isBowShot(character, weapon) or not weapon:isRanged() then return end
    local st = F.shooters[character] or {}
    F.shooters[character] = st
    st.swingAt = getTimestampMs()
end

-- The debug cheat "Unlimited Ammunition": vanilla's onShoot (OnWeaponSwingHitPoint) returns before it
-- empties the weapon, so a bow never went loaded -> empty and no arrow left the string (a player's report).
-- Empty it here as vanilla would; in single player F.unlimitedNock then keeps the bow nocked.
function F.unlimitedAmmo(player)
    return getDebug() and player and player:isUnlimitedAmmo()
end

function F.onSwingHitPoint(character, weapon)
    if not isBowShot(character, weapon) or not F.unlimitedAmmo(character) or not weapon:isRoundChambered() then return end
    weapon:setRoundChambered(false)
    if isClient() then syncHandWeaponFields(character, weapon) end    -- (as vanilla's onShoot: the server spends it)
end

--- Single player with the cheat on: nock the arrow the bow would take (the chosen one, carried or not), without
--- taking one from the inventory. An empty bow does it on the next tick (after each shot); the radial's choice
--- (Nock.lua F.radialChooseArrow) swaps a nocked one at once. Returns true when it nocked.
function F.unlimitedNock(player, bow, st)
    if isClient() or not F.unlimitedAmmo(player) then return false end
    local arrow = F.preferredArrow(player, F.familyOf(bow)) or F.arrowFor(player, bow)    -- (chosen: carried or not)
    local md = bow:getModData()
    st = st or F.shooters[player] or {}
    local fl = (arrow == st.arrow or arrow == md.fl_nocked) and (md.fl_nockedFletch or st.fl) or nil
    F.setBowArrow(bow, arrow)
    if bow:getCurrentAmmoCount() > 0 then bow:setCurrentAmmoCount(0) end
    bow:setRoundChambered(true)
    md.fl_nocked, md.fl_nockedFletch, md.fl_lit = arrow, fl, nil
    st.arrow, st.fl, st.lit = arrow, fl, false              -- (the watcher's record of what's on the string)
    return true
end

function F.onWeaponHitCharacter(attacker, target, weapon, damage)
    if not isBowShot(attacker, weapon) then return end
    -- vanilla reports a "hit" on a player it then doesn't hurt (PvP off): the arrow flies past them
    if instanceof(target, "IsoPlayer") and not F.canShootPlayer(attacker, target) then return end
    local st = F.shooters[attacker]
    if st then st.target = target; st.targetAt = getTimestampMs() end
    local shot = F.pendingShots[#F.pendingShots]
    if shot and shot.shooter == attacker and not shot.target then shot.target = target end
end

--- Watch each local player's bow: a loaded -> empty change right after a swing is one shot.
function F.watchBow(player)
    local bow = F.equippedBow and F.equippedBow(player)
    local st = F.shooters[player] or {}
    F.shooters[player] = st
    local loaded = bow ~= nil and bow:isRoundChambered()
    if st.loaded and not loaded and st.bow == bow and st.swingAt and getTimestampMs() - st.swingAt < F.SWING_WINDOW_MS then
        F.shotCount = (F.shotCount or 0) + 1
        local lit = st.lit
        if not isClient() and F.takeLit then lit = F.takeLit(bow) or st.lit end
        if F.projectileMode and F.projectileMode() and F.launchProjectile then
            local ta = F.TEST_AIM                                -- (tests: a set aim point, no spread)
            if ta then
                F.launchFrom({ shooter = player, bow = bow, arrow = st.arrow, fl = st.fl, tx = ta.tx, ty = ta.ty, noSpread = ta.noSpread, aimH = ta.aimH, aimLevel = ta.aimLevel, lit = lit })
            else
                F.launchProjectile(player, bow, st.arrow, nil, nil, lit, st.fl)   -- it flies (client/Fletcher/Flight.lua)
            end
        else
            local dir = player:getForwardDirection()
            local shot = { at = getTimestampMs(), x = player:getX() + 0.5, y = player:getY() + 0.5,
                z = math.floor(player:getZ()), dx = dir:getX(), dy = dir:getY(), shooter = player, arrow = st.arrow, fl = st.fl }
            local adef = F.ARROW_DEFS[st.arrow or ""]
            if adef and adef.fire and not isClient() then
                if F.handLighting and F.handLighting() then shot.lit = lit == true else shot.lit = F.lightFire(player) end
            end
            if st.target and st.targetAt and getTimestampMs() - st.targetAt < F.SWING_WINDOW_MS then shot.target = st.target end
            table.insert(F.pendingShots, shot)
        end
        st.swingAt, st.target = nil, nil
    end
    if bow and not loaded and bow:getCurrentAmmoCount() == 0 then
        F.unlimitedNock(player, bow, st)
        loaded = bow:isRoundChambered()
    end
    if loaded then
        st.arrow = bow:getModData().fl_nocked or F.bowArrow(bow)    -- the shot's arrow, read before it leaves
        st.lit = bow:getModData().fl_lit == true                   -- ... and whether it was lit (FireLight.lua)
        st.fl = bow:getModData().fl_nockedFletch                   -- ... and its fletching (Fletching.lua)
    end
    st.loaded, st.bow = loaded, bow
end

--- Multiplayer: the shot as plain data for the server (it finds the target again by online id
--- near where the client saw it, and uses its own record of the nocked arrow).
function F.shotMessage(shot)
    local msg = { x = shot.x, y = shot.y, z = shot.z, dx = shot.dx, dy = shot.dy, arrow = shot.arrow }
    local t = shot.target
    if t then
        msg.target = {
            id = t:getOnlineID(), x = t:getX(), y = t:getY(), z = t:getZ(),
            kind = instanceof(t, "IsoZombie") and "zombie" or (F.isPerson(t) and "player" or (instanceof(t, "IsoAnimal") and "animal" or "other")),
        }
    end
    return msg
end

function F.onArrowTick()
    for i = 0, getNumActivePlayers() - 1 do
        local p = getSpecificPlayer(i)
        if p and p:isLocalPlayer() then pcall(F.watchBow, p) end
    end
    if #F.pendingShots == 0 then return end
    local now = getTimestampMs()
    for i = #F.pendingShots, 1, -1 do
        local shot = F.pendingShots[i]
        if now - shot.at >= F.RESOLVE_MS then
            table.remove(F.pendingShots, i)
            if isClient() then
                if F.SEND_SHOTS ~= false then     -- (tests switch it off to send their own)
                    local ok, msg = pcall(F.shotMessage, shot)
                    if ok then sendClientCommand(shot.shooter, "Fletcher", "shot", msg) end
                    F.lastShot = ok and "sent" or ("error: " .. tostring(msg))
                else
                    F.lastShot = "not sent (SEND_SHOTS off)"
                end
            else
                local ok, res = pcall(F.resolveShot, shot)
                F.lastShot = ok and res or ("error: " .. tostring(res))
            end
        end
    end
end

-- Hooks look the handlers up by name each time. No "already hooked" guard: pzbridge.py reload
-- removes a file's handlers before re-running it (a guard would leave none).
Events.OnWeaponSwing.Add(function(...) F.onWeaponSwing(...) end)
Events.OnWeaponSwingHitPoint.Add(function(...) F.onSwingHitPoint(...) end)
Events.OnWeaponHitCharacter.Add(function(...) F.onWeaponHitCharacter(...) end)
-- (run by shared/Fletcher/Tick.lua's one OnTick)

--- Server -> client commands (module "Fletcher"):
---   ignite { id, kind, x, y, z }   a lit fire arrow hit this zombie / player: its OWNER sets it alight (a
---                         multiplayer client owns the zombies near it; the fire syncs from there). x, y, z:
---                         where the server saw it (looked for round there: NetFlight.lua F.zombieById)
function F.igniteLocal(id, kind, x, y, z)
    if kind == "player" then
        for i = 0, getNumActivePlayers() - 1 do
            local p = getSpecificPlayer(i)
            if p and p:isLocalPlayer() and p:getOnlineID() == id then p:SetOnFire(); return true end
        end
        return false
    end
    local zed = F.zombieById(id, x, y, z)
    if not zed or zed:isRemoteZombie() or zed:isDead() then return false end     -- (not ours: its owner does it)
    zed:SetOnFire()
    return true
end

function F.onServerCommand(module, command, args)
    if module ~= "Fletcher" or type(args) ~= "table" then return end
    if command == "ignite" then F.lastIgnite = { id = args.id, done = F.igniteLocal(args.id, args.kind, args.x, args.y, args.z) } end
    if command == "flare" and F.onFlareCommand then F.lastFlareCommand = args; F.onFlareCommand(args) end   -- (FlareLight.lua)
    if command == "blast" and F.blastFX then F.lastBlastCommand = args; F.blastFX(args.kind, args.x, args.y, args.z) end   -- (BlastFX.lua)
    if command == "sticky" and F.onStickyCommand then F.lastStickyCommand = args; F.onStickyCommand(args) end        -- (BlastFX.lua)
end

Events.OnServerCommand.Add(function(...) F.onServerCommand(...) end)     -- by name: reloads apply

return F
