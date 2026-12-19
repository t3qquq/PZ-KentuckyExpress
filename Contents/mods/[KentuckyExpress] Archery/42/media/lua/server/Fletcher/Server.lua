--[[
    Fletcher: the server side of multiplayer (a dedicated or hosted server; singleplayer resolves
    everything on the client and never sends these commands).

    Client -> server commands (module "Fletcher"):
      prefer { arrow, family }   the player's arrow / bolt choice (player mod data, read by F.arrowFor when the
                         reload runs here: shared/Fletcher/Reload.lua)
      shot { x, y, z, dx, dy, target? { id, kind, x, y, z } }
                         a bow shot the client saw. The arrow is the SERVER's record of what was
                         nocked (md.fl_nocked on its copy of the bow, set by the reload), spent
                         here: no record, no arrow, so a client can't conjure or upgrade arrows.
                         Resolved after RESOLVE_MS (the hit's damage lands first, so a kill counts):
                         XP (addXp works here), breakage, the arrow into the target or onto the ground.
    Every SYNC_MS: each online player's bow gets its stats (bow + Archery + arrow) and its AmmoType
    on this side too, in case the server's copy is what combat reads.
]]

require "Fletcher/Core"
require "Fletcher/Skill"
require "Fletcher/Gear"
require "Fletcher/Shots"
require "Fletcher/Reload"
require "Fletcher/FireLight"
local F = Fletcher

if not isServer() then return F end

F.SERVER_RESOLVE_MS = 300
F.SYNC_MS = 1000
F.MAX_SHOT_OFFSET = 3          -- tiles between where the client says it shot from and the player
F.serverShots = F.serverShots or {}
F.shotLog = F.shotLog or {}    -- recent results, newest last (tests read it through the bridge)

local function log(entry)
    entry.t = getTimestampMs()
    table.insert(F.shotLog, entry)
    if #F.shotLog > 50 then table.remove(F.shotLog, 1) end
end

--- The character the client hit, found again here: a zombie by online id near where the client
--- saw it, or a player by online id.
function F.findTarget(t)
    if type(t) ~= "table" or not t.id then return nil end
    if t.kind == "player" then return getPlayerByOnlineID(t.id) end
    local cell = getCell()
    local cx, cy, cz = math.floor(t.x or 0), math.floor(t.y or 0), math.floor(t.z or 0)
    for dx = -2, 2 do
        for dy = -2, 2 do
            local sq = cell:getGridSquare(cx + dx, cy + dy, cz)
            local objs = sq and sq:getMovingObjects()
            for i = 0, (objs and objs:size() or 0) - 1 do
                local o = objs:get(i)
                if instanceof(o, "IsoZombie") and o:getOnlineID() == t.id then return o end
            end
        end
    end
    return nil
end

--- The corpse nearest where the client saw its target (within 1.5 tiles), or nil.
function F.findCorpse(t)
    if type(t) ~= "table" or not t.x then return nil end
    local cell = getCell()
    local best, bestD = nil, 1.5 * 1.5
    local cx, cy, cz = math.floor(t.x), math.floor(t.y), math.floor(t.z or 0)
    for dx = -2, 2 do
        for dy = -2, 2 do
            local sq = cell:getGridSquare(cx + dx, cy + dy, cz)
            local bodies = sq and sq:getDeadBodys()
            for i = 0, (bodies and bodies:size() or 0) - 1 do
                local b = bodies:get(i)
                local d = (b:getX() - t.x) ^ 2 + (b:getY() - t.y) ^ 2
                if d <= bestD then best, bestD = b, d end
            end
        end
    end
    return best
end

F.TARGET_WAIT_MS = 1500     -- how long a reported hit may wait for its target (or its corpse) to show up

--- The death the server saw within F.DEATH_KEEP_MS closest to where the client saw its target (within
--- 1.5 tiles), or nil. (The closest: bodies fall close together in a fight.)
function F.recentDeathNear(t, now)
    local best, bestD = nil, 1.5 * 1.5
    for _, d in pairs(F.recentDeaths) do
        local dd = (d.x - t.x) ^ 2 + (d.y - t.y) ^ 2
        if now - d.t <= F.DEATH_KEEP_MS and dd <= bestD then best, bestD = d, dd end
    end
    return best
end

--- Fill in what the shot hit, as the server sees it now. Returns false to try again later.
function F.settleTarget(s, now)
    local t = s.targetInfo
    if not t then return true end
    local target = F.findTarget(t)
    if target and t.kind == "player" and not F.canShootPlayer(s.shot.shooter, target) then
        s.shot.passedPlayer = true                      -- PvP off (or a safe zone): it flies past them
        return true                                     -- and lands as a miss
    end
    if target and not (target.isDead and target:isDead()) then
        s.shot.target = target
        return true
    end
    if t.kind ~= "player" then
        local body = F.findCorpse(t)
        if body then
            local death = F.recentDeathNear(t, now)
            if death then
                s.shot.corpse = body
                if death.credited then s.shot.noKillXp = true else death.credited = true end
            else
                s.shot.oldCorpse = true                         -- an old corpse (or someone else's): a miss
                s.shot.dropAt = { x = t.x, y = t.y, z = t.z }
            end
            return true
        end
    end
    if now - s.at < F.TARGET_WAIT_MS then return false end
    s.shot.hit = true                                   -- hit, but its target is gone
    s.shot.dropAt = { x = t.x, y = t.y, z = t.z }
    return true
end

function F.serverShot(player, args)
    local bow = player:getPrimaryHandItem()
    if not F.isBow(bow) then return log({ player = player:getUsername(), result = "rejected: no bow in hand" }) end
    local md = bow:getModData()
    local arrow, fl = md.fl_nocked, md.fl_nockedFletch
    if not arrow then return log({ player = player:getUsername(), result = "rejected: nothing nocked" }) end
    md.fl_nocked, md.fl_nockedFletch = nil, nil
    local x, y = tonumber(args.x) or player:getX(), tonumber(args.y) or player:getY()
    if math.abs(x - player:getX()) > F.MAX_SHOT_OFFSET or math.abs(y - player:getY()) > F.MAX_SHOT_OFFSET then
        x, y = player:getX(), player:getY()
    end
    local dx, dy = tonumber(args.dx) or 0, tonumber(args.dy) or 0
    local len = math.sqrt(dx * dx + dy * dy)
    if len > 0 then dx, dy = dx / len, dy / len end
    local shot = { shooter = player, arrow = arrow, fl = fl, x = x, y = y, z = math.floor(player:getZ()), dx = dx, dy = dy }
    -- a fire arrow is lit here, from the shooter's own lighter / matches (the server's inventory;
    -- the client never lights it in multiplayer): what it hits catches fire, or the spot it lands
    local def = F.ARROW_DEFS[arrow]
    if def and def.fire then
        if F.handLighting and F.handLighting() then shot.lit = F.takeLit(bow) else shot.lit = F.lightFire(player) end
    end
    table.insert(F.serverShots, { at = getTimestampMs(), targetInfo = args.target, shot = shot })
end

-- ---------------------------------------------------------------------------------------------
-- Flying arrows in multiplayer (F.projectileMode): the shooter's client flies the arrow and reports
-- how it ended ("flight", client/Fletcher/NetFlight.lua F.netFinish); this side checks the report and
-- makes it so. Checks: the arrow is the one THIS side recorded as nocked (spent here: no record, no
-- shot); the shot starts at the shooter; it ends within the bow's reach; a hit names a target that
-- is alive here near where the client saw it, or (killed by the shooter's own hit, which can arrive
-- first) one THIS side saw die in the last F.DEATH_KEEP_MS (F.recentDeaths): a report about any
-- other corpse is a miss, so no XP can be made out of corpses. Then: fire, noise, breakage and wear
-- (this side's dice), where the arrow ends up (a wall / tree / the ground at the height and angle it
-- stopped, the straw of an archery target, stuck in the zombie: F.stickInZombie, shown on every
-- client), damage relayed to the client that owns the zombie when the shooter's doesn't ("hit"),
-- the shot replayed on the other clients near it ("flight"; F.sendNear: within F.NET.nearTiles of
-- either end). XP: the hit's at once; the kill's when it dies (shared/Fletcher/KillCredit.lua: the
-- last archer who hit it within F.KILL_CREDIT_MS, #39).
-- ---------------------------------------------------------------------------------------------
F.SERVER_MIN_LEVEL = -32    -- (B42's deepest basement level: a report below it is nonsense)
F.FLIGHT_SLACK = 2.5          -- tiles past the bow's farthest lob a report may end
F.TARGET_NEAR = 2.0           -- tiles between where the client hit its target and where it is here
F.DROP_NEAR = 1.5             -- tiles between where it stopped and where the client rests the arrow
F.DEATH_KEEP_MS = 4000
F.relayedHits = F.relayedHits or {}      -- zombie online id -> { shooter, t }: a hit its owner applied (#47)
F.recentDeaths = F.recentDeaths or {}    -- zombie online id -> { t, x, y, z, credited (its kill XP is paid) }

local function num(v, default) v = tonumber(v); if v == nil or v ~= v then return default end return v end
local function dist(ax, ay, bx, by) return math.sqrt((ax - bx) ^ 2 + (ay - by) ^ 2) end

--- A zombie by online id, alive, within `near` tiles of (x, y) here; or nil. Looked for on the squares round (x, y)
--- (z: that level, default the shooter's), not in the whole zombie list (up to 0.12: every hit walked it)
function F.liveZombieNear(id, x, y, near, z)
    local cell = getCell()
    local r = math.ceil(near)
    local cx, cy, cz = math.floor(x), math.floor(y), math.floor(z or 0)
    for dx = -r, r do
        for dy = -r, r do
            local sq = cell:getGridSquare(cx + dx, cy + dy, cz)
            local objs = sq and sq:getMovingObjects()
            for i = 0, (objs and objs:size() or 0) - 1 do
                local o = objs:get(i)
                if instanceof(o, "IsoZombie") and o:getOnlineID() == id then
                    if not o:isDead() and dist(o:getX(), o:getY(), x, y) <= near then return o end
                    return nil
                end
            end
        end
    end
    return nil
end

--- An archery target (the placed item) on or next to (x, y, z), or nil
function F.archeryTargetNear(x, y, z)
    for dx = -1, 1 do for dy = -1, 1 do
        local sq = getCell():getGridSquare(math.floor(x) + dx, math.floor(y) + dy, z)
        local w = sq and sq:getWorldObjects()
        for i = 0, (w and w:size() or 0) - 1 do
            local it = w:get(i):getItem()
            if it and it:getFullType() == "Fletcher.ArcheryTarget" then return w:get(i) end
        end
    end end
end

local function sanitizeDrop(d, ox, oy, oz)
    if type(d) ~= "table" then return nil end
    local x, y = num(d.x), num(d.y)
    if not (x and y) or dist(x, y, ox, oy) > F.DROP_NEAR then return nil end
    local kind = (d.kind == "wall" or d.kind == "tree" or d.kind == "target" or d.kind == "roof") and d.kind or nil
    local z = math.floor(num(d.z, oz))
    if math.abs(z - oz) > 1 then z = oz end
    return { x = x, y = y, z = z, h = math.max(0, math.min(1, num(d.h, 0))), yaw = num(d.yaw, 0), kind = kind }
end

function F.serverFlight(player, m)
    local name = player:getUsername()
    local bow = player:getPrimaryHandItem()
    if not F.isBow(bow) then return log({ player = name, result = "rejected: no bow in hand" }) end
    local md = bow:getModData()
    local arrow, fl = md.fl_nocked, md.fl_nockedFletch
    if not arrow then return log({ player = name, result = "rejected: nothing nocked" }) end
    md.fl_nocked, md.fl_nockedFletch = nil, nil
    local px, py, pz = player:getX(), player:getY(), math.floor(player:getZ())
    local fr = type(m.from) == "table" and m.from or {}
    local fx, fy = num(fr.x, px), num(fr.y, py)
    if dist(fx, fy, px, py) > F.MAX_SHOT_OFFSET then fx, fy = px, py end
    local o = type(m.out) == "table" and m.out or {}
    local ox, oy, oz, oh = num(o.x), num(o.y), math.floor(num(o.z, pz)), num(o.h, 0)
    local def = F.bowDef(bow) or {}
    local stats = F.shotStats(def, F.level(player), arrow, bow, fl, player)
    local reach = (stats.range or def.range or 20) * F.PROJ.maxRangeMul + F.FLIGHT_SLACK
    -- a shot launched high (ViewPoint's sky aim, #36), or from a roof down to the street (it flies on past the
    -- aim point and falls the whole drop), can land beyond the targeted lob's reach: allow what its own reported
    -- launch reaches, falling from the shooter's height to where it landed (at least 2 floors), if that launch
    -- is one this bow can make (its speed). (Up to 0.10.0: only for a launch upward, from 2 floors: from a
    -- 4-storey roof a shot at the street was refused.)
    local vx, vy, vh = num(fr.vx, 0), num(fr.vy, 0), num(fr.vh, 0)
    local speed = def.speed or F.PROJ.speed[def.kind or "bow"] or 40
    local sp = math.sqrt(vx * vx + vy * vy + vh * vh)
    local drop = math.max(0, player:getZ() - oz)
    if sp > 0 and sp <= speed * 1.05 then
        local g, h0 = F.PROJ.gravity, F.PROJ.releaseH + math.max(2, drop) * F.PROJ.floorM
        local far = math.sqrt(vx * vx + vy * vy) * (vh + math.sqrt(vh * vh + 2 * g * h0)) / g + F.FLIGHT_SLACK
        if far > reach then reach = far end
    end
    local entry = { player = name, arrow = arrow, fl = fl, target = type(m.target) == "table" and m.target.kind or nil }
    -- levels: up to F.PROJ.pickLevelsUp above (a lob onto a roof, iso aiming across levels); any way down
    -- (from a roof to the street, or past it into a basement). Up to 0.10.0 it was 2 either way, so every
    -- shot from 3+ floors up at the street, or onto a roof 3 floors up, was refused on servers.
    if not (ox and oy) or dist(fx, fy, ox, oy) > reach or oz - pz > F.PROJ.pickLevelsUp or oz < F.SERVER_MIN_LEVEL then
        -- not a shot this bow could make: the arrow drops at the shooter's feet
        local sq = getCell():getGridSquare(math.floor(px), math.floor(py), pz)
        if sq then sq:AddWorldInventoryItem(F.setFletch(instanceItem(arrow), fl), ZombRandFloat(0.2, 0.8), ZombRandFloat(0.2, 0.8), 0) end
        entry.result = "rejected: out of reach"
        return log(entry)
    end
    local shot = { shooter = player, arrow = arrow, fl = fl, x = ox, y = oy, z = oz, dx = num(fr.vx, 0), dy = num(fr.vy, 0), hitH = oh,
                   noiseAt = { x = ox, y = oy, z = oz } }
    local adef = F.ARROW_DEFS[arrow] or {}
    if adef.fire then
        -- lit by hand before the shot (FireLight.lua: this side's record of the bow), else lit here
        if F.handLighting and F.handLighting() then shot.lit = F.takeLit(bow) else shot.lit = F.lightFire(player) end
    end
    if m.broken then shot.broken = (type(m.broken) == "string" and m.broken ~= "hard") and m.broken or true end
    if m.lost then shot.lost = tostring(m.lost) end
    shot.dropAt = sanitizeDrop(m.dropAt, ox, oy, oz)
    local t = type(m.target) == "table" and m.target or nil
    local hitTarget, killedFirst
    if o.kind == "zombie" and t then
        local id = num(t.id, -1)
        if t.kind == "zombie" then
            local z = F.liveZombieNear(id, num(t.x, ox), num(t.y, oy), F.TARGET_NEAR, math.floor(num(t.z, oz)))
            local death = F.recentDeaths[id]
            if z then
                hitTarget = z
                if not m.applied then
                    -- (to the players near it: its owner is one; x, y, z: where to look for it)
                    local zx, zy = z:getX(), z:getY()
                    F.sendNear("hit", { id = id, damage = num(m.damage, 0), cripple = m.cripple == true,
                        shooter = player:getOnlineID(), x = zx, y = zy, z = math.floor(z:getZ()) }, zx, zy)
                    F.relayedHits[id] = { shooter = player, t = getTimestampMs() }   -- (its kill: the shooter's tally, #47)
                end
            elseif death and getTimestampMs() - death.t <= F.DEATH_KEEP_MS and dist(death.x, death.y, num(t.x, ox), num(t.y, oy)) <= F.TARGET_NEAR then
                killedFirst = death                                  -- the shooter's own hit killed it
                shot.corpse = F.findCorpse({ x = death.x, y = death.y, z = death.z })
                if death.credited then
                    shot.noKillXp = true                             -- (its kill already went to an archer)
                else
                    shot.killed = true
                    death.credited = true                            -- (one kill per death)
                end
            else
                entry.refused = "no such live target"               -- (a corpse it didn't see die, or nothing)
            end
        elseif t.kind == "player" then
            local victim = getPlayerByOnlineID(id)
            if victim and F.canShootPlayer(player, victim) and dist(victim:getX(), victim:getY(), num(t.x, ox), num(t.y, oy)) <= F.TARGET_NEAR then
                hitTarget = victim
                F.hurtPlayer(victim, num(m.damage, 0), (m.zone == "head" or m.zone == "legs") and m.zone or "body")   -- (the wound)
                sendServerCommand(victim, "Fletcher", "hitPlayer", { id = id, damage = num(m.damage, 0), zone = tostring(m.zone),
                    shooter = player:getOnlineID(), bow = bow:getFullType(), arrow = arrow, fl = fl, h = oh,
                    dx = num(fr.vx, 0), dy = num(fr.vy, 0) })
            else
                shot.passedPlayer = true
            end
        elseif t.kind == "animal" then
            local cell = getCell()
            local animals = cell.getAnimals and cell:getAnimals()
            for i = 0, (animals and animals:size() or 0) - 1 do
                local a = animals:get(i)
                if a:getOnlineID() == id and not a:isDead() and dist(a:getX(), a:getY(), num(t.x, ox), num(t.y, oy)) <= F.TARGET_NEAR then hitTarget = a end
            end
        end
        if hitTarget then shot.target = hitTarget end
        if not (hitTarget or killedFirst) then
            -- not a hit after all: it lies on the ground where the client said it stopped
            shot.dropAt = { x = ox, y = oy, z = oz, h = 0, yaw = math.deg(math.atan2(num(fr.vy, 0), num(fr.vx, 1))) + 90 }
        end
    elseif o.kind == "target" then
        local ta = type(m.targetAt) == "table" and m.targetAt or {}
        if F.archeryTargetNear(num(ta.x, ox), num(ta.y, oy), math.floor(num(ta.z, oz))) and shot.dropAt then
            shot.practice = true
            -- (the ring, as the client saw it: practice only, 0 to 10, at a target that's there)
            shot.score = math.max(0, math.min(10, math.floor(num(m.score, 0))))
            shot.targetAt = { x = math.floor(num(ta.x, ox)), y = math.floor(num(ta.y, oy)), z = math.floor(num(ta.z, oz)) }
        end
    end
    -- how hard the hit was (XpRules.lua): the reach and the lob's angle from the flight checked here; the client's word
    -- only for what this side can't see (an advanced lob, the release timing, a window shot, a stealth shot)
    if (hitTarget or killedFirst) and F.xpDifficulty then
        local xr = type(m.xp) == "table" and m.xp or {}
        local hv = math.sqrt(num(fr.vx, 0) ^ 2 + num(fr.vy, 0) ^ 2)
        local lobKind = (xr.lob == "power" or xr.lob == "auto") and xr.lob or nil
        local timing = tonumber(xr.timing)
        shot.xpInfo = { shooter = player, target = hitTarget, dist = dist(fx, fy, ox, oy), range = stats.range or def.range,
                        lob = lobKind, deg = math.deg(math.atan2(num(fr.vh, 0), math.max(0.01, hv))), floorsUp = oz - pz,
                        window = xr.window == true, timing = timing and math.max(0.5, math.min(2, timing)) or nil,
                        zone = (m.zone == "head" or m.zone == "legs") and m.zone or nil, crippled = m.cripple == true,
                        stealth = m.stealth == true }
    end
    F.lastFire, F.lastStuck = nil, nil
    shot.entry = entry                                  -- (a kill paid later updates its xp / killed)
    local ok, res = pcall(F.resolveShot, shot)
    entry.result = ok and res or ("error: " .. tostring(res))
    entry.lit = shot.lit
    entry.found = hitTarget ~= nil or killedFirst ~= nil
    entry.passed = shot.passedPlayer
    entry.fire = F.lastFire and (F.lastFire.target and "target" or (F.lastFire.square and
        (F.lastFire.square:getX() .. "," .. F.lastFire.square:getY()))) or nil
    entry.held = F.heldArrows(shot)
    local xp, killed = 0, false
    if not shot.noXp then xp, killed = F.shotXp(shot) end
    entry.xp, entry.killed, entry.xpMult = xp, killed, shot.xpMult
    entry.dropAt = shot.dropAt and { x = shot.dropAt.x, y = shot.dropAt.y, z = shot.dropAt.z, h = shot.dropAt.h, kind = shot.dropAt.kind } or nil
    entry.stuck = shot.target and F.lastStuck and F.lastStuck.loc or nil
    log(entry)
    -- every other client near either end sees it fly (the shooter flew it)
    F.sendNear("flight", { shooter = player:getOnlineID(), x = fx, y = fy, z = pz, h = num(fr.h, F.PROJ.releaseH),
        vx = num(fr.vx, 0), vy = num(fr.vy, 0), vh = num(fr.vh, 0), dur = math.max(0, math.min(10, num(m.flown, 0))),
        ex = ox, ey = oy, eh = oh, arrow = arrow, fl = fl, lit = shot.lit == true, rl = fr.rl == true }, fx, fy, ox, oy, player)
    return entry
end

--- A zombie died here: remembered (a report of its killing hit may arrive after), and the clients near it
--- drop its stuck-arrow list (the corpse carries the arrows; a client farther away forgets it by itself: NetFlight.lua)
--- A kill was credited to an archer (KillCredit.lua): if the zombie's owner applied that archer's hit (it
--- isn't theirs), the owner's client didn't count the kill for the shooter: the shooter's client counts it.
function F.onKillCredited(shooter, target)
    if not (instanceof(target, "IsoZombie") and instanceof(shooter, "IsoPlayer")) then return end
    local id = target:getOnlineID()
    local r = F.relayedHits[id]
    if r and r.shooter == shooter then
        sendServerCommand(shooter, "Fletcher", "killTally", { id = id })   -- (not {}: an empty table arrives as nil)
        F.lastKillTally = { shooter = shooter, id = id }
    end
    F.relayedHits[id] = nil
end

function F.onServerZombieDead(z)
    if not z then return end
    local id = z:getOnlineID()
    -- (KillCredit.lua's own OnZombieDead may have paid its kill already)
    local credited = (F.creditDeath and F.creditDeath(z) ~= nil) or (F.lastKillCredit ~= nil and F.lastKillCredit.target == z)
    F.recentDeaths[id] = { t = getTimestampMs(), x = z:getX(), y = z:getY(), z = math.floor(z:getZ()), credited = credited }
    -- clients drop the stuck arrows they show on it: only for zombies they were told have some (not every death)
    if F.stuckSent and F.stuckSent[id] then
        F.stuckSent[id] = nil
        F.sendNear("unstuck", { id = id }, z:getX(), z:getY())
    end
end

-- ---------------------------------------------------------------------------------------------
-- The server's own shots (a tripwire trap, shared/Fletcher/Trap.lua): flown at once here (the same
-- physics), then like a client's report: damage relayed to the zombie's owner, the bolt placed /
-- stuck (shown to the players near it), the flight replayed on the clients near it.
-- ---------------------------------------------------------------------------------------------
function F.serverLaunch(opt)
    local p = F.newProjectile(opt)
    local from = { x = p.x, y = p.y, z = p.z, h = p.h, vx = p.vx, vy = p.vy, vh = p.vh }
    local out, flown, dt = nil, 0, 1 / 60
    for _ = 1, 600 do
        out = F.stepProjectile(p, dt)
        flown = flown + dt
        if out then break end
    end
    out = out or { kind = "lost", x = p.x, y = p.y, z = p.z, h = p.h }
    p.netFrom, p.flown = from, flown
    F.finishProjectile(p, out)
    return p
end

function F.serverFinish(p, out)
    local shot = { shooter = p.shooter, bow = p.bow, trap = p.trap, arrow = p.arrow, fl = p.fl, x = out.x, y = out.y, z = out.z, dx = p.vx, dy = p.vy, hitH = out.h,
                   lit = p.lit, noXp = p.noXp, noiseAt = { x = out.x, y = out.y, z = out.z } }
    if out.kind == "zombie" then
        local t = out.target
        local dmg, zone, crit = F.projectileDamage(p, t, out.h)
        p.damage, p.zone, p.crit = dmg, zone, crit
        if instanceof(t, "IsoZombie") then
            local okC, chance = pcall(F.crippleChance, p.shooter, p.arrow, crit)
            local cripple = zone == "legs" and okC and ZombRandFloat(0, 100) < chance
            local zx, zy = t:getX(), t:getY()
            F.sendNear("hit", { id = t:getOnlineID(), damage = dmg, cripple = cripple, x = zx, y = zy, z = math.floor(t:getZ()) }, zx, zy)
        elseif F.isPerson(t) then
            sendServerCommand(t, "Fletcher", "hitPlayer", { id = t:getOnlineID(), damage = dmg, zone = zone,
                shooter = -1, bow = p.bow and p.bow:getFullType() or nil })
        end
        shot.target = t
    elseif out.kind == "target" then
        shot.practice = true
        shot.dropAt = F.restingPlace(p, out)
        local tsq = out.targetItem and out.targetItem:getSquare()
        if tsq and F.targetScore then
            shot.score = F.targetScore(out.targetItem, out.x, out.y, out.h)
            shot.targetAt = { x = tsq:getX(), y = tsq:getY(), z = tsq:getZ() }
        end
    elseif out.kind == "vehicle" then
        if ZombRandFloat(0, 1) < F.hardBreakChance(p, F.PROJ.hardBreak) then shot.broken = "Metal"
        else shot.dropAt = F.restingPlace(p, { kind = "ground", x = out.x, y = out.y, z = out.z, h = 0 }) end
    elseif out.kind == "broke" then
        shot.broken = out.material or true
    else
        shot.dropAt = F.restingPlace(p, out)
        if not shot.dropAt then shot.lost = out.kind end
    end
    F.lastFire, F.lastStuck = nil, nil
    local ok, res = pcall(F.resolveShot, shot)
    p.result = ok and res or ("error: " .. tostring(res))
    log({ player = p.trap and "trap" or "server", arrow = p.arrow, result = p.result, target = out.kind,
          found = shot.target ~= nil, stuck = shot.target and F.lastStuck and F.lastStuck.loc or nil,
          xp = 0, x = out.x, y = out.y })
    local fr = p.netFrom or {}
    F.sendNear("flight", { shooter = -1, x = fr.x, y = fr.y, z = fr.z, h = fr.h, vx = fr.vx, vy = fr.vy, vh = fr.vh,
        dur = p.flown or 0, ex = out.x, ey = out.y, eh = out.h or 0, arrow = p.arrow, fl = p.fl, lit = p.lit == true },
        fr.x, fr.y, out.x, out.y)
    F.lastShot = p.result
    return p.result
end

function F.onServerCommand(module, command, player, args)
    if module ~= "Fletcher" or not player then return end
    if command == "prefer" then
        F.setPreferredArrow(player, args and args.arrow, args and args.family, args and args.fletch)
    elseif command == "flight" then
        F.serverFlight(player, args or {})
    elseif command == "shot" then
        -- (the instant-hit report: only when flying arrows are off; with them on, a "shot" would be a
        -- hit the server can't check)
        if F.projectileMode() then return log({ player = player:getUsername(), result = "rejected: flying arrows are on" }) end
        F.serverShot(player, args or {})
    elseif command == "pose" then
        -- (an archer's lob pose, Lob.lua F.lobPoseUpdate: to the clients near them, which set it on that player: Bow.lua)
        local d = math.max(0, math.min(75, math.floor(tonumber(args and args.d) or 0)))
        F.sendNear("pose", { id = player:getOnlineID(), d = d }, player:getX(), player:getY(), nil, nil, player)
    elseif command == "reel" then
        -- (bowfishing: the shooter's reel ended; the outcome is decided here: Bowfishing.lua)
        if F.reelInFor then F.reelInFor(player, args or {}) end
    end
end

--- How many of the shot's arrow its target or corpse holds: in the inventory, or (a living zombie)
--- kept on it in md.fl_arrows until it dies (Shots.lua). For the log (tests).
function F.heldArrows(shot)
    local t, n = shot.target, nil
    if t and t.getInventory then n = t:getInventory():getCountTypeRecurse(shot.arrow) end
    if t and t.getModData then
        for _, a in ipairs(t:getModData().fl_arrows or {}) do if a == shot.arrow then n = (n or 0) + 1 end end
    end
    if not n and shot.corpse then n = shot.corpse:getContainer():getCountTypeRecurse(shot.arrow) end
    return n
end

-- What an empty bow should take next (F.arrowFor: a recursive count of every arrow type carried) doesn't change from
-- one sync to the next: kept per player for F.SERVER_ARROW_CACHE_MS, worked out again at once when the bow, the
-- number of items carried or the arrow chosen changes (like the client's bowCache, Bow.lua). The reload asks
-- F.arrowFor itself, uncached.
F.SERVER_ARROW_CACHE_MS = 3000
F.serverArrowCache = F.serverArrowCache or {}     -- player -> { bow, items, pref, arrow, untilMs }

function F.serverArrowFor(p, bow, now, cache)
    local items = p:getInventory():getItems():size()
    local pref = F.preferredArrow(p, F.familyOf(bow))
    local c = F.serverArrowCache[p]
    if not c or c.bow ~= bow or c.items ~= items or c.pref ~= pref or now >= c.untilMs then
        c = { bow = bow, items = items, pref = pref, arrow = F.arrowFor(p, bow), untilMs = now + F.SERVER_ARROW_CACHE_MS }
    end
    cache[p] = c
    return c.arrow
end

local nextSync, nextPrune = 0, 0
function F.onServerTick()
    local now = getTimestampMs()
    if now >= nextPrune then            -- (once a second, not every tick: a horde's deaths make this table big)
        nextPrune = now + 1000
        for id, d in pairs(F.recentDeaths) do if now - d.t > F.DEATH_KEEP_MS * 3 then F.recentDeaths[id] = nil end end
        for id, r in pairs(F.relayedHits) do if now - r.t > F.KILL_CREDIT_MS * 2 then F.relayedHits[id] = nil end end
    end
    for i = #F.serverShots, 1, -1 do
        local s = F.serverShots[i]
        if now - s.at >= F.SERVER_RESOLVE_MS then
            local okT, settled = pcall(F.settleTarget, s, now)
            if not okT or settled then
                table.remove(F.serverShots, i)
                F.lastFire = nil
                local ok, res = pcall(F.resolveShot, s.shot)
                log({ player = s.shot.shooter:getUsername(), arrow = s.shot.arrow,
                      target = s.targetInfo and s.targetInfo.kind, found = s.shot.target ~= nil or s.shot.corpse ~= nil,
                      passed = s.shot.passedPlayer, lit = s.shot.lit,
                      fire = F.lastFire and (F.lastFire.target and "target" or (F.lastFire.square and
                          (F.lastFire.square:getX() .. "," .. F.lastFire.square:getY()))) or nil,
                      xp = F.shotXp(s.shot), result = ok and res or ("error: " .. tostring(res)),
                      -- how many of this arrow the target / corpse holds now (tests)
                      held = F.heldArrows(s.shot) })
            end
        end
    end
    if now < nextSync then return end
    nextSync = now + F.SYNC_MS
    local list = getOnlinePlayers()
    local cache = {}                    -- (this sync's players only: the offline ones' entries go)
    for i = 0, (list and list:size() or 0) - 1 do
        local p = list:get(i)
        local bow = p and p:getPrimaryHandItem()
        if F.isBow(bow) then
            pcall(function()
                local md = bow:getModData()
                -- (F.prepareBowAmmo, with the empty bow's next arrow cached)
                if bow:isRoundChambered() or bow:getCurrentAmmoCount() > 0 then
                    if md.fl_nocked then F.setBowArrow(bow, md.fl_nocked) end
                else
                    F.setBowArrow(bow, F.serverArrowFor(p, bow, now, cache))
                end
                F.applyBowSkill(p, bow, md.fl_nocked or F.bowArrow(bow))
            end)
        end
    end
    F.serverArrowCache = cache
end

-- Guarded on the server (unlike the client files): the server's own `reloadlua` removes this
-- file's handlers and drops any it adds while reloading, so only a guard keeps them (they look the
-- functions up by name, so the reloaded code still runs).
if not F.serverHooked then
    F.serverHooked = true
    Events.OnClientCommand.Add(function(...) F.onServerCommand(...) end)
    Events.OnTick.Add(function() F.onServerTick() end)
    Events.OnZombieDead.Add(function(z) F.onServerZombieDead(z) end)
end

return F
