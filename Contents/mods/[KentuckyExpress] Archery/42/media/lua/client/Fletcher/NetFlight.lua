--[[
    Fletcher: flying arrows in multiplayer, the client's side (server/Fletcher/Server.lua F.serverFlight
    is the other half).

    The shooter's client flies the arrow exactly as in single player (Flight.lua / Projectile.lua: spread,
    matched arrows, arcs, glass, walls, glances, hit zones, stealth, crits, the cripple roll). When it
    lands, F.finishProjectile hands it to F.netFinish here instead of resolving it: the report goes to the
    server ("flight"), which checks it against ITS record of the nocked arrow and what it can see, and
    makes it so (XP, breakage, wear, where the arrow ends up, stuck arrows, fire, noise).

    Damage: a multiplayer zombie belongs to one client (its health is that client's: set anywhere else
    it's overwritten). If the shooter's client owns the zombie, the hit goes in here, with the bow, as
    vanilla's would (it syncs); otherwise the server relays it ("hit") and the owner applies it.

    From the server (OnServerCommand, module "Fletcher"), only to the players near where it happens (Core.lua
    F.sendNear; x, y, z: where the server saw the zombie, looked for round there: F.zombieById):
      flight  { shooter, x, y, z, h, vx, vy, vh, dur, ex, ey, eh, arrow, lit }  another player's shot: replayed
      hit     { id, damage, cripple, x, y, z }   a hit on a zombie this client owns: applied here
      stuck   { id, loc, arrow, x, y, z }  an arrow stuck in zombie id at attachment location loc: shown here
      unstuck { id }                       that zombie died (its corpse carries the arrows)
      hitPlayer { id, damage, zone, shooter, bow }   (PvP) this client's player was hit: the damage goes in
                                           here (a player's health is its own client's)
    Stuck arrows are attached on every client's copy of the zombie (attachments don't sync); the list is
    kept by zombie online id and put back on a zombie that comes into view later (F.netStuckScan), and
    forgotten once that zombie hasn't been seen alive for F.NET_STUCK_KEEP_MS (unloaded, or died out of reach).
]]

require "Fletcher/Core"
require "Fletcher/Gear"
require "Fletcher/Projectile"
require "Fletcher/Stuck"
local F = Fletcher

F.netStuck = F.netStuck or {}            -- zombie online id -> { [loc] = arrow type }
F.netStuckFl = F.netStuckFl or {}        -- ... -> { [loc] = its fletching (nil = feathers) }
F.netStuckSeen = F.netStuckSeen or {}    -- ... -> when it was last seen alive here (or told of)
F.pendingPlayerStuck = F.pendingPlayerStuck or {}   -- arrows that hit this client's player, waiting for the item
F.HEALTH_PER_DAMAGE = 1 / 1.5            -- vanilla takes this much health off a zombie per point of damage
-- F.TEST_AIM = { tx, ty, noSpread, aimH, aimLevel }: tests only, where the next shots fly (client/Fletcher/Arrows.lua)

local function rand() return F.PROJ_RAND and F.PROJ_RAND() or ZombRandFloat(0, 1) end

local function where(o)
    return { id = o:getOnlineID(), x = o:getX(), y = o:getY(), z = o:getZ() }
end

--- The shot is over on the shooter's client: report it (multiplayer). Returns "sent".
function F.netFinish(p, out)
    local shooter = p.shooter
    local m = { arrow = p.arrow, fl = p.fl, flown = p.flown or 0, from = p.netFrom, lit = p.lit,
                out = { kind = out.kind, x = out.x, y = out.y, z = out.z, h = out.kind == "zombie" and F.stdHeight(p, out.h or 0) or (out.h or 0), material = out.material } }
    -- (for the hit's XP, what the server can't see: XpRules.lua; it works out the reach and the lob's angle itself)
    m.xp = { lob = p.lob and (p.lob.power and "power" or "auto") or nil, timing = p.lob and p.lob.timing, window = p.window == true }
    if out.kind == "zombie" then
        local t = out.target
        local dmg, zone, crit
        if instanceof(t, "IsoZombie") then
            p.stealth = F.isStealthShot(shooter, t)            -- (before the Hit: it turns the zombie)
            dmg, zone, crit = F.projectileDamage(p, t, out.h)
            local cripple = zone == "legs" and rand() * 100 < F.crippleChance(shooter, p.arrow, crit)
            m.target = where(t); m.target.kind = "zombie"
            m.cripple, m.stealth = cripple, p.stealth
            if not t:isRemoteZombie() then
                -- ours: the hit goes in here, with the bow, as vanilla's would (and syncs from here)
                if cripple then F.cripple(t, true) end
                if p.bow then pcall(function() t:Hit(p.bow, shooter, dmg, false, 1.0, false) end) end
                m.applied = true
            end
        else
            dmg, zone, crit = F.projectileDamage(p, t, out.h)
            m.target = where(t)
            m.target.kind = instanceof(t, "IsoAnimal") and "animal" or "player"
            if m.target.kind == "animal" and p.bow then
                pcall(function() t:Hit(p.bow, shooter, dmg, false, 1.0, false) end)
                m.applied = true
            end
        end
        m.damage, m.zone, m.crit = dmg, zone, crit
        p.damage, p.zone, p.crit = dmg, zone, crit
    elseif out.kind == "target" then
        local sq = out.targetItem and out.targetItem:getSquare()
        m.targetAt = sq and { x = sq:getX(), y = sq:getY(), z = sq:getZ() } or nil
        m.dropAt = F.restingPlace(p, out)
        if F.targetScore and out.targetItem then m.score = F.targetScore(out.targetItem, out.x, out.y, out.h) end   -- (its ring)
    elseif out.kind == "vehicle" then
        if rand() < F.hardBreakChance(p, F.PROJ.hardBreak) then
            m.broken = "Metal"
        else
            m.dropAt = F.restingPlace(p, { kind = "ground", x = out.x, y = out.y, z = out.z, h = 0 })
            if not m.dropAt then m.lost = "vehicle" end
        end
    elseif out.kind == "broke" then
        m.broken = out.material or "hard"
    else
        m.dropAt = F.restingPlace(p, out)
        if not m.dropAt then m.lost = out.kind end
    end
    if shooter and F.SEND_FLIGHTS ~= false then sendClientCommand(shooter, "Fletcher", "flight", m) end
    F.lastReport = m
    p.result = "sent"
    F.lastShot = "sent"
    return p.result
end

--- A zombie (by online id) on this client, or nil. With where the server saw it (x, y, z): looked for on the
--- squares round there (F.NET.findTiles), not in the whole zombie list; without, in the list.
function F.zombieById(id, x, y, z)
    local cell = getCell()
    if not cell then return nil end
    x, y = tonumber(x), tonumber(y)
    if x and y then
        local r = F.NET.findTiles
        local cx, cy, cz = math.floor(x), math.floor(y), math.floor(tonumber(z) or 0)
        for dx = -r, r do
            for dy = -r, r do
                local sq = cell:getGridSquare(cx + dx, cy + dy, cz)
                local objs = sq and sq:getMovingObjects()
                for i = 0, (objs and objs:size() or 0) - 1 do
                    local o = objs:get(i)
                    if instanceof(o, "IsoZombie") and o:getOnlineID() == id then return o end
                end
            end
        end
        -- (not there: this client's copy is further off; the whole list, as before, rather than miss the hit)
    end
    local zl = cell:getZombieList()
    for i = 0, (zl and zl:size() or 0) - 1 do
        local o = zl:get(i)
        if o:getOnlineID() == id then return o end
    end
    return nil
end

--- The server's relayed hit on a zombie this client owns: health off (it syncs from the owner), the
--- cripple, and the kill. True when applied here.
function F.netApplyHit(m)
    local z = F.zombieById(m.id, m.x, m.y, m.z)
    if not z or z:isRemoteZombie() or z:isDead() then return false end
    if m.cripple then F.cripple(z, true) end
    local hp = z:getHealth() - (tonumber(m.damage) or 0) * F.HEALTH_PER_DAMAGE
    if hp <= 0 then
        z:setHealth(0)
        -- the shooter's kill, not ours: the server has the shooter's client count it (#47)
        local killer = m.shooter and getPlayerByOnlineID(tonumber(m.shooter)) or nil
        if not pcall(function() z:Kill(killer) end) then pcall(function() z:Kill(getPlayer()) end) end
    else
        z:setHealth(hp)
    end
    return true
end

--- (PvP) The server says this client's player was hit by another's arrow: the hit goes in here
function F.netHitPlayer(m)
    for i = 0, getNumActivePlayers() - 1 do
        local p = getSpecificPlayer(i)
        if p and p:isLocalPlayer() and p:getOnlineID() == m.id then
            -- (the wound itself went in on the server, which owns players' bodies and syncs it here: Projectile.lua
            -- F.hurtPlayer; here only the arrow shown stuck)
            local ok = true
            -- the arrow is on its way into this player's inventory (the server put it there): shown
            -- stuck where it hit once it arrives (F.netStuckScan)
            if m.arrow then
                table.insert(F.pendingPlayerStuck, { player = p, arrow = m.arrow, fl = m.fl, h = tonumber(m.h) or 1.2,
                    dx = tonumber(m.dx) or 0, dy = tonumber(m.dy) or 0, untilMs = getTimestampMs() + 5000 })
            end
            return ok
        end
    end
    return false
end

--- Show the arrows the server says are stuck in a zombie (this client's copy); fls: loc -> fletching
function F.netShowStuck(z, list, fls)
    if not F.stuckRegistered then pcall(F.registerStuckPoints) end
    for loc, arrow in pairs(list) do
        if not z:getAttachedItem(loc) then
            local item = F.setFletch(instanceItem(arrow), fls and fls[loc])
            if item then z:setAttachedItem(loc, item) end
        end
    end
end

F.NET_STUCK_SCAN_MS = 500
F.NET_STUCK_KEEP_MS = 10 * 60 * 1000     -- a stuck-arrow list whose zombie hasn't been seen alive this long goes
local nextScan = 0
function F.netStuckScan()
    if not isClient() then return end
    local now = getTimestampMs()
    if now < nextScan then return end
    nextScan = now + F.NET_STUCK_SCAN_MS
    -- (no arrows reported stuck in any zombie, the usual case: no zombie to look at; Kahlua has no next())
    local any = false
    for _ in pairs(F.netStuck) do any = true; break end
    local zl = any and getCell() and getCell():getZombieList()
    for i = 0, (zl and zl:size() or 0) - 1 do
        local z = zl:get(i)
        local id = z:getOnlineID()
        local list = F.netStuck[id]
        if list and not z:isDead() then
            F.netShowStuck(z, list, F.netStuckFl[id])
            F.netStuckSeen[id] = now
        end
    end
    -- (zombies that unloaded, or died where no "unstuck" reached us: forgotten, so the scan stops once none are left)
    if any then
        for id in pairs(F.netStuck) do
            local seen = F.netStuckSeen[id]
            if not seen or now - seen > F.NET_STUCK_KEEP_MS or now < seen then
                F.netStuck[id], F.netStuckFl[id], F.netStuckSeen[id] = nil, nil, nil
            end
        end
    end
    -- an arrow that hit this player: stuck in them once the item is in the inventory
    for i = #F.pendingPlayerStuck, 1, -1 do
        local q = F.pendingPlayerStuck[i]
        local attached = {}
        local al = q.player:getAttachedItems()
        for j = 0, (al and al:size() or 0) - 1 do attached[al:get(j):getItem()] = true end
        local item
        local inv = q.player:getInventory():getItems()
        for j = 0, inv:size() - 1 do
            local it = inv:get(j)
            if it:getFullType() == q.arrow and F.fletchOf(it) == q.fl and not attached[it] then item = it end
        end
        if item then
            F.stickInPlayer(q.player, item, q.h, q.dx, q.dy)
            table.remove(F.pendingPlayerStuck, i)
        elseif now > q.untilMs then
            table.remove(F.pendingPlayerStuck, i)
        end
    end
end

function F.onNetFlightCommand(module, command, m)
    if module ~= "Fletcher" or type(m) ~= "table" then return end
    if command == "flight" then
        local me = getPlayer()
        if me and m.shooter == me:getOnlineID() then return end      -- (our own: we flew it)
        F.lastGhostMsg = m
        pcall(F.launchGhost, m)
    elseif command == "killTally" then
        local P = getPlayer()                            -- (our arrow's kill on a zombie another client owns: #47)
        if P then P:setZombieKills(P:getZombieKills() + 1) end
        F.lastKillTally = getTimestampMs()
    elseif command == "shotDist" then
        if F.recordLongest then F.recordLongest(getPlayer(), m.d) end           -- (a long hit: Records.lua)
    elseif command == "pose" then
        if F.onRemotePose then F.onRemotePose(m) end                              -- (another archer's lob pose: Bow.lua)
    elseif command == "score" then
        local P = getPlayer()
        if P and m.round and tonumber(m.best) then P:getModData().fl_bestRound = tonumber(m.best) end   -- (the board reads it)
        if F.showScore then F.showScore(P, m) end                                 -- (a practice arrow's ring: Scoring.lua)
    elseif command == "board" then
        if F.netBoard then F.netBoard(m) end                                      -- (a club board's scores)
    elseif command == "technique" then
        -- (taught on the server: Techniques.lua F.teachTechnique; recorded here too, for the reticle and the draw)
        local P = getPlayer()
        if P and F.TECHNIQUES and F.TECHNIQUES[m.id] then
            if m.forget then F.forgetTechnique(P, m.id) else F.teachTechnique(P, m.id, m.quiet) end
        end
    elseif command == "xp" then
        if F.showXpNote then F.showXpNote(tonumber(m.n) or 0, type(m.why) == "string" and m.why or nil) end
    elseif command == "hit" then
        F.lastNetHit = { id = m.id, done = F.netApplyHit(m) }
    elseif command == "stuck" then
        F.netStuck[m.id] = F.netStuck[m.id] or {}
        F.netStuck[m.id][m.loc] = m.arrow
        F.netStuckFl[m.id] = F.netStuckFl[m.id] or {}
        F.netStuckFl[m.id][m.loc] = m.fl
        F.netStuckSeen[m.id] = getTimestampMs()
        local z = F.zombieById(m.id, m.x, m.y, m.z)
        if z then F.netShowStuck(z, F.netStuck[m.id], F.netStuckFl[m.id]) end
    elseif command == "unstuck" then
        F.netStuck[m.id], F.netStuckFl[m.id], F.netStuckSeen[m.id] = nil, nil, nil
    elseif command == "hitPlayer" then
        F.lastNetHitPlayer = { id = m.id, done = F.netHitPlayer(m) }
    end
end

Events.OnServerCommand.Add(function(...) F.onNetFlightCommand(...) end)     -- by name: reloads apply
-- (run by shared/Fletcher/Tick.lua's one OnTick)

return F
