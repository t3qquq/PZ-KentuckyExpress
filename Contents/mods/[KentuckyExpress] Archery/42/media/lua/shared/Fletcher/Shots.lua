--[[
    Fletcher: what happens to a shot arrow (placeholder until the projectile system, phase 2).
    Shared: singleplayer resolves on the client, multiplayer on the server (server/Fletcher/Server.lua).
      hit   -> into the target: a living zombie keeps it (md.fl_arrows) until it dies, then it goes
               into the corpse (F.onZombieDead: the game replaces a zombie's inventory at death);
               a dead one / a player: straight into its inventory
      miss  -> it lands on the ground along the shot line, FLIGHT tiles out (or short of a wall)
    It breaks instead with a chance set by Archery and the arrow type. Each shot pays Archery XP
    (more for a hit, more again for a kill).
    A shot: { shooter, arrow, x, y, z, dx, dy, target?, corpse?, hit?, killed?, dropAt? }
      target  a living character hit (the arrow goes into its inventory)
      corpse  an IsoDeadBody: the target died before the shot was resolved (multiplayer: the kill
              reaches the server first), the arrow goes into it
      hit / killed  what happened when there's no target object to ask
      dropAt  { x, y, z }: a hit whose target is gone: the arrow drops where it was; with
              { h, yaw, kind } (true projectiles): exactly there, at height h (floors), turned to yaw
      hitH    the height (metres) it struck a target at (which body point it sticks in)
      broken  it shattered on impact (true projectiles: the material, e.g. "Brick"): nothing left
      lit     a fire arrow that was lit on release (F.lightFire): sets alight what it hits / the spot, burns away
      lost    it came to rest out of reach (a roof with nothing to lie on)
]]

require "Fletcher/Core"
require "Fletcher/Api"
require "Fletcher/Skill"
require "Fletcher/KillCredit"
require "Fletcher/Gear"
require "Fletcher/Bombs"
require "Fletcher/Scoring"
require "Fletcher/MessageRope"
local F = Fletcher

-- breakage: F.breakChance (Archery level x arrow type), or F.BREAK_CHANCE_OVERRIDE in tests
F.FLIGHT = 8                 -- tiles, for a miss

function F.landingSquare(shot)
    local sq = nil
    for d = 1, F.FLIGHT do
        local s = getCell():getGridSquare(math.floor(shot.x + shot.dx * d), math.floor(shot.y + shot.dy * d), shot.z)
        if not s then break end
        if sq and (s:isBlockedTo(sq) or sq:isBlockedTo(s)) then break end    -- stops short of a wall
        sq = s
    end
    return sq
end

--- Percent of a shooter's arrows (of a type; nil = no type modifier) that break: Archery level x
--- the arrow's breakage x its fletching's (fl), or a fixed test override.
function F.breakChance(shooter, arrowType, fl)
    if F.BREAK_CHANCE_OVERRIDE then return F.BREAK_CHANCE_OVERRIDE end
    local def = F.ARROW_DEFS[arrowType or ""]
    local fb = F.fletchDef and F.fletchDef(fl).breakage or 1
    return math.max(F.BREAK_FLOOR or 0, F.stat("breakChance", F.level(shooter)) * (def and def.breakage or 1) * fb)
end

--- A shot's XP, and whether that includes the kill. shot.xpMult: how hard it was (XpRules.lua F.xpDifficulty, set
--- once by F.resolveShotArrow from shot.xpInfo; none: x1), on the hit and on the kill.
function F.shotXp(shot)
    local xp, killed = 0, false        -- a miss teaches nothing (shooting a wall all day did)
    local t = shot.target
    if t or shot.hit or shot.corpse then
        local m = shot.xpMult or 1
        xp = (F.XP.shot + F.XP.hit) * m
        local dead = shot.killed or shot.corpse ~= nil or (t and t.isDead and (t:isDead() or t:getHealth() <= 0))
        if dead and not shot.noKillXp then xp, killed = xp + F.XP.kill * m, true end   -- (noKillXp: another archer's kill)
    end
    return xp, killed
end

local function addTo(container, arrow, fl)
    local item = container:AddItem(arrow)
    if item and fl then F.setFletch(item, fl) end         -- (before it's sent: the client gets it with it)
    if isServer() and item then sendAddItemToContainer(container, item) end
    return item
end

--- A noisemaker landed at (x, y, z): pulses of noise there (zombies go to the noise, not the shooter),
--- with vanilla's noise maker sound. def.noise = { radius, volume, pulses, every (s) }.
F.NOISE_SOUND = "NoiseMakerActivate"
F.noises = F.noises or {}
function F.arrowNoise(arrowType, x, y, z)
    local def = F.ARROW_DEFS[arrowType or ""]
    local n = def and def.noise
    if not (n and x and y) then return false end
    z = math.floor(z or 0)
    local now = getTimestampMs()
    table.insert(F.noises, { x = x, y = y, z = z, n = n, left = n.pulses, next = now })
    if not isServer() then
        pcall(function()
            local e = getWorld():getFreeEmitter(x, y, z)
            if e then e:playSound(F.NOISE_SOUND) end
        end)
    end
    F.lastNoise = { x = x, y = y, z = z, radius = n.radius }
    F.onNoiseTick()
    return true
end

function F.onNoiseTick()
    if #F.noises == 0 then return end
    local now = getTimestampMs()
    for i = #F.noises, 1, -1 do
        local s = F.noises[i]
        if now >= s.next then
            -- (a flare in a zombie: from where the zombie is now, while it lives)
            local f = s.follow
            if f and not (f.isDead and f:isDead()) and f:getCurrentSquare() then
                s.x, s.y, s.z = f:getX(), f:getY(), math.floor(f:getZ())
            end
            addSound(nil, math.floor(s.x), math.floor(s.y), s.z, s.n.radius, s.n.volume)
            s.left = s.left - 1
            s.next = now + s.n.every * 1000
            if s.left <= 0 then table.remove(F.noises, i) end
        end
    end
end
-- (run by shared/Fletcher/Tick.lua's one OnTick)

--- Where a shot's arrow ends up, for its noise: where it rests or what it hit (true projectiles set
--- shot.noiseAt; the vanilla-hit path: the target, else where a miss lands)
local function noisePoint(shot)
    if shot.noiseAt then return shot.noiseAt.x, shot.noiseAt.y, shot.noiseAt.z end
    if shot.dropAt then return shot.dropAt.x, shot.dropAt.y, shot.dropAt.z end
    local t = shot.target or shot.corpse
    if t and t.getX then return t:getX(), t:getY(), t:getZ() end
    local sq = F.landingSquare and F.landingSquare(shot)
    if sq then return sq:getX() + 0.5, sq:getY() + 0.5, sq:getZ() end
    return shot.x, shot.y, shot.z
end

--- A fire starter the character carries with a use left (a lighter, matches, or anything tagged
--- base:startfire), or nil
function F.fireSource(character)
    local inv = character and character:getInventory()
    if not inv then return nil end
    local function usable(it) return it and (not it.getCurrentUses or it:getCurrentUses() > 0) end
    local it = ItemTag and ItemTag.START_FIRE and inv:getFirstTagRecurse(ItemTag.START_FIRE)
    if usable(it) then return it end
    for _, t in ipairs({ "Lighter", "Matches" }) do
        it = inv:getFirstTypeRecurse(t)
        if usable(it) then return it end
    end
    return nil
end

--- Light a fire arrow as it is loosed: uses up one use of the fire starter. True if lit. On a
--- server the use is synced to the shooter's client (UseAndSync, as vanilla's server code does).
function F.lightFire(character)
    local src = F.fireSource(character)
    if not src then return false end
    if isServer() and src.UseAndSync then src:UseAndSync() else src:Use() end
    return true
end

--- A lit fire arrow arrived: what it hit catches fire, else a fire starts where it rests
function F.arrowFire(shot, x, y, z)
    local def = F.ARROW_DEFS[shot.arrow or ""]
    local t = shot.target
    if t and t.SetOnFire and not (t.isDead and t:isDead()) then
        pcall(function() t:SetOnFire() end)
        -- multiplayer: a zombie's state belongs to the client that owns it (a player's to its own
        -- client); a fire set here is overwritten. The clients near it get "ignite" and the owner sets it
        -- (client/Fletcher/Arrows.lua F.onServerCommand); it syncs to everyone from there.
        if isServer() and t.getOnlineID then
            local kind = instanceof(t, "IsoZombie") and "zombie" or (F.isPerson(t) and "player" or (instanceof(t, "IsoAnimal") and "animal" or nil))
            if kind then
                local tx, ty = t:getX(), t:getY()
                F.sendNear("ignite", { id = t:getOnlineID(), kind = kind, x = tx, y = ty, z = math.floor(t:getZ()) }, tx, ty)
            end
        end
        F.lastFire = { target = t }
        if F.xpArea then F.xpArea(shot.shooter, t:getX(), t:getY(), t:getZ(), 0, true) end   -- (what burns: XpRules.lua)
        return true
    end
    local sq = x and getCell():getGridSquare(math.floor(x), math.floor(y), math.floor(z or 0))
    if not sq then return false end
    pcall(function() IsoFireManager.StartFire(getCell(), sq, true, def.fire.energy) end)
    F.lastFire = { square = sq }
    if F.xpArea then F.xpArea(shot.shooter, x, y, z, 0, true) end
    return true
end

-- The public events (Api.lua, API 2), fired where shots are decided: single player, or the server (a multiplayer
-- client never resolves a shot). OnFletcherShot(shooter, info): every resolved shot, once. OnFletcherKill(shooter,
-- target, info): every kill Fletcher credits, once per death (info.how = "hit" on the spot, "later" when a hit
-- target dies within F.KILL_CREDIT_MS of anything, "blast" / "fire" for a bomb's or a fire arrow's area).
-- OnFletcherTrapSet(character, bow, where): a tripwire trap set (Trap.lua). (triggerEvent takes at most 4 values after
-- the name: more in a table.)
if LuaEventManager and not F.eventsAdded then
    F.eventsAdded = true
    for _, e in ipairs({ "OnFletcherShot", "OnFletcherKill", "OnFletcherTrapSet" }) do LuaEventManager.AddEvent(e) end
end

--- Fire a public event; a listener's error never breaks a shot
function F.emit(name, ...)
    if not F.eventsAdded then return end
    local ok, err = pcall(triggerEvent, name, ...)
    if not ok then print("[Fletcher] a listener of " .. name .. " failed: " .. tostring(err)) end
end

local function targetKind(t)
    if not t then return nil end
    if instanceof(t, "IsoAnimal") then return "animal" end
    if instanceof(t, "IsoZombie") or instanceof(t, "IsoDeadBody") then return "zombie" end
    if instanceof(t, "IsoPlayer") then return "player" end
    return "other"
end

--- The public record of a shot (Api.lua documents the fields): plain values only, safe to keep
function F.shotInfo(shot)
    local t = shot.target or shot.corpse
    local kind = targetKind(t)
    local xi = shot.xpInfo or {}
    local s = shot.shooter
    local dead = shot.killed == true or (shot.corpse ~= nil and not shot.target)
        or (shot.target ~= nil and shot.target.isDead ~= nil and (shot.target:isDead() or shot.target:getHealth() <= 0))
    local bow = shot.bow
    if not bow and s and s.getPrimaryHandItem then bow = s:getPrimaryHandItem() end
    if bow and not F.isLauncher(bow) then bow = nil end
    local dist = xi.dist
    if not dist and s and s.getX and shot.x then dist = IsoUtils.DistanceTo(s:getX(), s:getY(), shot.x, shot.y) end
    local animal
    if kind == "animal" then pcall(function() animal = t:getAnimalType() end) end
    return {
        hit = t ~= nil and not shot.practice, killed = t ~= nil and dead == true, target = kind, animal = animal,
        practice = shot.practice == true, trap = shot.trap == true, fishing = false, score = shot.practice and shot.score or nil,
        message = shot.message == true, rope = shot.rope == true,
        arrow = shot.arrow or F.DEFAULT_ARROW, fletch = shot.fl, lit = shot.lit == true,
        launcher = bow and bow:getFullType() or nil, launcherKind = bow and F.launcherKind(bow) or nil,
        x = shot.x, y = shot.y, z = shot.z, dist = dist, range = xi.range,
        lob = xi.lob, floorsUp = xi.floorsUp or 0, window = xi.window == true, zone = xi.zone,
        headshot = xi.zone == "head", crippled = xi.crippled == true, stealth = xi.stealth == true,
    }
end

function F.resolveShot(shot)
    local res = F.resolveShotInner(shot)
    local info = shot.info
    if info then
        info.result = res
        info.message, info.rope = shot.message == true, shot.rope == true    -- (settled with the arrow: MessageRope.lua)
        F.lastShotInfo = info
        F.emit("OnFletcherShot", shot.shooter, info)
        if info.killed and not shot.noKillXp then
            info.how = "hit"
            F.emit("OnFletcherKill", shot.shooter, shot.target or shot.corpse, info)
        end
    end
    return res
end

function F.resolveShotInner(shot)
    local okI, info = pcall(F.shotInfo, shot)
    shot.info = okI and info or nil                 -- (before the arrow is settled: a later kill carries it, KillCredit.lua)
    if F.fishingResolve and F.fishingResolve(shot) then
        if shot.info then shot.info.fishing = true end
        return "on its line"                        -- (bowfishing: Bowfishing.lua)
    end
    local def = F.ARROW_DEFS[shot.arrow or ""]
    if def and def.noise then pcall(function() F.arrowNoise(shot.arrow, noisePoint(shot)) end) end
    if def and def.flare then                        -- (Flare.lua: burns where it ends up; the arrow is spent)
        pcall(function() F.arrowFlare(shot, noisePoint(shot)) end)
        shot.burned = true
    end
    if def and def.bomb then                         -- (Bombs.lua: goes off where it ends up, spent; a dud drops)
        local ok, went = pcall(F.arrowBomb, shot, noisePoint(shot))
        if ok and went then shot.burned = true end
    elseif def and def.fire and shot.lit then
        pcall(function() F.arrowFire(shot, noisePoint(shot)) end)
        shot.burned = true
    end
    return F.resolveShotArrow(shot)
end

-- Practice on an archery target: XP for a hit only while Archery is under this level (like vanilla's
-- practice caps); the arrow neither breaks nor wears in the straw
F.TARGET_MAX_LEVEL = 3

function F.resolveShotArrow(shot)
    if shot.practice then
        -- its ring, toward the archer's round (Scoring.lua)
        if shot.score and shot.targetAt and shot.shooter and not shot.trap and F.noteScore then
            pcall(F.noteScore, shot.shooter, shot.score, shot.targetAt.x, shot.targetAt.y, shot.targetAt.z)
        end
        local lvl = shot.shooter and F.level(shot.shooter) or 0
        if shot.shooter and not shot.noXp and lvl < F.TARGET_MAX_LEVEL then F.awardXp(shot.shooter, F.XP.shot + F.XP.hit) end
        F.lastPracticeXp = lvl < F.TARGET_MAX_LEVEL
        local d = shot.dropAt
        local sq = d and getCell():getGridSquare(math.floor(d.x), math.floor(d.y), math.floor(d.z or 0))
        if sq then
            local it = F.setFletch(instanceItem(shot.arrow or F.DEFAULT_ARROW), shot.fl)
            if it and d.yaw then it:setWorldZRotation(d.yaw) end
            if it then sq:AddWorldInventoryItem(it, d.x - sq:getX(), d.y - sq:getY(), d.h or 0) end
        end
        return "in archery target"
    end
    if shot.shooter and not shot.noXp then                                -- (noXp: a trap's shot)
        if shot.xpInfo and shot.xpMult == nil and F.xpDifficulty then shot.xpMult, shot.xpWhy = F.xpDifficulty(shot.xpInfo) end
        local xp, killed = F.shotXp(shot)
        F.awardXp(shot.shooter, xp, shot.xpWhy)
        -- a hit that didn't kill on the spot: its kill bonus is paid when it dies (KillCredit.lua, #39)
        if shot.target and xp > 0 and not killed and F.creditHit then
            F.creditHit(shot.shooter, shot.target, shot.entry, shot.xpMult, shot.xpWhy, shot.info)
        end
        -- (a hit: the archer's longest shot? Records.lua)
        if (shot.target or shot.corpse) and shot.xpInfo and F.noteShotDistance then F.noteShotDistance(shot.shooter, shot.xpInfo.dist) end
    end
    local arrow = shot.arrow or F.DEFAULT_ARROW     -- (shots always carry their arrow / bolt type)
    local fl = shot.fl                              -- (and their fletching, nil = feathers: Fletching.lua)
    -- a message arrow's note, a rope arrow's rope, where it ended (MessageRope.lua); a rope that hung spends the arrow
    if F.arrowPayload then
        local ok, r = pcall(F.arrowPayload, shot, arrow)
        if ok and r then return r end
    end
    if shot.broken then return type(shot.broken) == "string" and ("broke on " .. shot.broken:lower()) or "broke" end
    if shot.burned then return "burned" end            -- a lit fire arrow burns away
    if shot.lost then return "lost on " .. tostring(shot.lost) end
    if ZombRand(100) < F.breakChance(shot.shooter, arrow, fl) then return "broke" end
    -- wear: a surviving arrow may come back damaged (re-fletch it: Fletcher_Damaged.txt); a damaged
    -- arrow has lost its fletching
    local worn = F.damagedOf(arrow)
    if worn and ZombRandFloat(0, 100) < F.wearChance(shot.shooter, arrow, fl) then
        arrow = worn
        fl = nil
        shot.worn = true
    end
    local t = shot.target
    -- stuck in the zombie where it hit, visibly (shared/Fletcher/Stuck.lua): the arrow item itself,
    -- looted from the corpse later; no free point (or multiplayer) -> the record below
    if t and instanceof(t, "IsoZombie") and F.stickInZombie
            and F.stickInZombie(t, arrow, shot.hitH, shot.dx or 0, shot.dy or 0, shot.shooter, fl) then
        return (t:isDead() or t:getHealth() <= 0) and "in target" or "stuck in target"
    end
    if t and instanceof(t, "IsoZombie") and not t:isDead() and t:getHealth() > 0 then
        -- stuck in a living zombie: kept on the zombie, not in its inventory (the game replaces a
        -- zombie's inventory when it dies, which lost every non-lethal hit); F.onZombieDead puts
        -- them in the corpse
        local md = t:getModData()
        md.fl_arrows = md.fl_arrows or {}
        table.insert(md.fl_arrows, arrow)
        md.fl_arrowsFletch = md.fl_arrowsFletch or {}        -- (same index: each one's fletching, "" = feathers)
        md.fl_arrowsFletch[#md.fl_arrows] = fl or ""
        return "stuck in target"
    end
    if t and t.getInventory then
        local item = addTo(t:getInventory(), arrow, fl)
        -- a player shows it stuck where it hit (single player here; multiplayer: the player's own
        -- client, told by "hitPlayer", once the item has arrived: client/Fletcher/NetFlight.lua)
        if item and F.isPerson(t) and not isServer() and F.stickInPlayer then
            F.stickInPlayer(t, item, shot.hitH, shot.dx or 0, shot.dy or 0)
        end
        return "in target"
    end
    if shot.corpse then
        addTo(shot.corpse:getContainer(), arrow, fl)
        return "in corpse"
    end
    if shot.dropAt then
        local d = shot.dropAt
        local sq = getCell():getGridSquare(math.floor(d.x), math.floor(d.y), math.floor(d.z or 0))
        if sq and d.yaw then
            -- where it stopped (true projectiles): in a wall or tree at the height it hit, or on the
            -- ground where it landed, lying along its flight (offsets are in floors; pivot = the nock)
            -- turned BEFORE it goes down: a server sends the item as it is when added
            local item = F.setFletch(instanceItem(arrow), fl)
            if item then
                item:setWorldZRotation(d.yaw)
                sq:AddWorldInventoryItem(item, d.x - sq:getX(), d.y - sq:getY(), d.h or 0)
            end
            return d.kind and ("in " .. d.kind) or "at target"
        elseif sq then
            sq:AddWorldInventoryItem(F.setFletch(instanceItem(arrow), fl), ZombRandFloat(0.2, 0.8), ZombRandFloat(0.2, 0.8), 0)
            return "at target"
        end
    end
    local sq = F.landingSquare(shot)
    if sq then
        sq:AddWorldInventoryItem(F.setFletch(instanceItem(arrow), fl), ZombRandFloat(0.2, 0.8), ZombRandFloat(0.2, 0.8), 0)
        return "on ground"
    end
    return "lost"
end

--- A zombie dies: the arrows stuck in it go into its inventory, which becomes the corpse's (added
--- here they stay; added while it lived they were wiped). Server / singleplayer only.
function F.onZombieDead(zombie)
    if isClient() or not zombie then return end
    if zombie.hasModData and not zombie:hasModData() then return end   -- (getModData would make one for every dead zombie)
    local md = zombie:getModData()
    local stuck, fls = md.fl_arrows, md.fl_arrowsFletch or {}
    if not stuck or #stuck == 0 then return end
    md.fl_arrows, md.fl_arrowsFletch = nil, nil
    for i, arrow in ipairs(stuck) do
        local fl = fls[i]
        addTo(zombie:getInventory(), arrow, (fl ~= nil and fl ~= "") and fl or nil)
    end
end

Events.OnZombieDead.Add(function(z) F.onZombieDead(z) end)     -- by name: reloads apply

return F
