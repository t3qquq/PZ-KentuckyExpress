--[[
    Fletcher: Archery XP for how hard the shot was, and for what a bomb or fire arrow kills (0.12).

    A hit's XP (F.XP.shot + F.XP.hit, and F.XP.kill when it kills) is multiplied by the shot's difficulty,
    F.xpDifficulty(info): its reach for the bow, a lob (more for an advanced one, and per floor up), an upstairs
    window, a quick release of a locked ViewPoint lob, a headshot or a crippling leg shot, a moving target, a stealth
    shot; less for a target on the ground. The whole multiplier is capped (F.XP_RULES.cap). Easy shots fade as
    Archery rises (fade), and hitting the same target again pays less each time (repeatHit). A kill paid later
    (KillCredit.lua) keeps the hit's multiplier.

    Area kills: a bomb arrow's blast, or a fire a fire arrow (or an incendiary) started, records an area
    (F.xpArea); a zombie that dies in it with no archer's hit on record pays its archer a share of a kill
    (area.kill), up to area.cap kills per bomb / fire. A fire near a live fire of the same archer's joins it (fireMerge
    tiles: more time, the same cap), and an archer has at most perShooter areas at once (the oldest goes).

    Sandbox Fletcher.XPBonuses off: plain XP (no multipliers, no area kills), as before 0.12.
    Where it's decided: single player and the server (a multiplayer client never pays XP). The server works the
    distance and the lob's angle out from the flight it checked; the client reports only what the server can't see
    (an advanced lob, the release timing, a window shot, a stealth shot), and the cap bounds what that can be worth.
]]
require "Fletcher/Core"
require "Fletcher/Skill"
local F = Fletcher

F.XP_RULES = {
    cap = 3.0,                                   -- the most a shot's difficulty multiplies its XP by
    -- reach, as a share of the bow's range: x1 up to `near`, rising to atRange at the range, to beyond at the
    -- farthest lob (F.PROJ.maxRangeMul ranges); horizontal only (a roof's height already makes a shot safe)
    distance = { near = 0.5, atRange = 2.0, beyond = 2.5 },
    lob = { auto = 1.25, power = 1.5, minDeg = 25, perFloor = 0.15, maxFloors = 3 },
    window = 1.25,
    quick = { best = 1.25, timing = 0.6 },       -- a locked lob let go at once (its spread x0.6) -> x1.25, fading to x1
    zone = { head = 1.5, legs = 1.25 },          -- legs: only when the shot crippled
    moving = { walk = 1.1, run = 1.3 },
    stealth = 1.15,
    downed = 0.5,                                -- a target already on the ground
    repeatHit = { factor = 0.6, windowMs = 20000, min = 0.2 },
    -- easy shots (difficulty under easyBelow) pay less from Archery `from` on, perLevel a level, down to min
    fade = { from = 4, perLevel = 0.07, min = 0.5, easyBelow = 1.3 },
    -- fireNear: tiles around a fire its burning zombies are looked for (every fireScanMs, while it lasts; at most
    -- scansPerTick fires a tick, the others the tick after); fireMerge: a new fire this close to a live one of the
    -- same archer's joins it; perShooter: live areas an archer can have; sweepMs: how often old records are forgotten
    area = { kill = 0.5, cap = 6, blastMs = 4000, fireMs = 90000, blastPad = 1.5, fireNear = 6, fireScanMs = 2000,
             scansPerTick = 2, fireMerge = 3, perShooter = 8, sweepMs = 5000 },
}

function F.xpBonusesOn()
    return not (SandboxVars and SandboxVars.Fletcher and SandboxVars.Fletcher.XPBonuses == false)
end

-- (is the target moving, and running? false / "walk" / "run")
function F.xpTargetMotion(t)
    if not (t and instanceof(t, "IsoGameCharacter")) then return false end     -- (a pcall'd error still logs)
    local ok, moving = pcall(function() return t:isMoving() end)
    if not (ok and moving) then return false end
    local okR, run = pcall(function() return t:isRunning() or (t.isSprinting and t:isSprinting()) end)
    return (okR and run) and "run" or "walk"
end

local function downed(t)
    if not (t and instanceof(t, "IsoZombie")) then return false end
    local ok, v = pcall(function() return F.onGround and F.onGround(t) end)
    return ok and v == true
end

F.xpHits = F.xpHits or {}       -- target -> { n (hits so far), t (last) }: the repeat-hit fall-off

--- How hard a hit was: the XP multiplier and the reasons (translation key suffixes, IGUI_Fletcher_XpWhy_*).
--- info = { shooter, target, dist (tiles, horizontal), range (the bow's), lob ("auto" | "power" | nil), deg (its
--- launch angle), floorsUp, window, timing (a locked lob's spread multiplier), zone, crippled, stealth }.
--- Counts the hit for the repeat fall-off (call once per hit).
function F.xpDifficulty(info)
    local R = F.XP_RULES
    if not (info and F.xpBonusesOn()) then return 1, {} end
    local m, why = 1, {}
    local function bonus(x, key) if x and x ~= 1 then m = m * x; if x > 1 then why[#why + 1] = key end end end
    -- reach
    local range = info.range or 20
    local s = (info.dist or 0) / math.max(1, range)
    local D, far = R.distance, F.PROJ and F.PROJ.maxRangeMul or 2
    local dm = 1
    if s > 1 then dm = D.atRange + (D.beyond - D.atRange) * math.min(1, (s - 1) / math.max(0.01, far - 1))
    elseif s > D.near then dm = 1 + (D.atRange - 1) * (s - D.near) / (1 - D.near) end
    bonus(dm, "long")
    -- a lob (its angle must make it one), up floors
    if info.lob and (info.deg or 90) >= R.lob.minDeg then bonus(R.lob[info.lob] or R.lob.auto, info.lob == "power" and "power" or "lob") end
    local up = math.min(R.lob.maxFloors, math.max(0, math.floor(info.floorsUp or 0)))
    if up > 0 then bonus(1 + R.lob.perFloor * up, "up") end
    if info.window then bonus(R.window, "window") end
    if info.timing then
        local k = math.max(0, math.min(1, (1 - info.timing) / (1 - R.quick.timing)))
        if k > 0 then bonus(1 + (R.quick.best - 1) * k, "quick") end
    end
    if info.zone == "head" then bonus(R.zone.head, "head")
    elseif info.zone == "legs" and info.crippled then bonus(R.zone.legs, "cripple") end
    local motion = F.xpTargetMotion(info.target)
    if motion then bonus(R.moving[motion], motion == "run" and "runner" or "moving") end
    if info.stealth then bonus(R.stealth, "stealth") end
    if downed(info.target) then m = m * R.downed end
    m = math.min(R.cap, m)
    -- easy shots fade with Archery
    local F_ = R.fade
    local lvl = info.shooter and F.level(info.shooter) or 0
    if m < F_.easyBelow and lvl > F_.from then m = m * math.max(F_.min, 1 - F_.perLevel * (lvl - F_.from)) end
    -- the same target again
    local t, now = info.target, getTimestampMs()
    if t then
        local h = F.xpHits[t]
        local n = (h and now - h.t <= R.repeatHit.windowMs) and h.n or 0
        if n > 0 then m = m * math.max(R.repeatHit.min, R.repeatHit.factor ^ n) end
        if h then h.n, h.t = n + 1, now else F.xpHits[t] = { n = n + 1, t = now } end
        F.xpHitLast = now                                   -- (Tick.lua runs the clean-up while it's recent)
    end
    return m, why
end

-- (zombies on the squares within r of (x, y) on level z: the area's candidates; squares, not the zombie list.
-- burningOnly: only those on fire. One already listed costs nothing more: a fire's area scans every fireScanMs.)
local function zombiesNear(x, y, z, r, burningOnly, into)
    local cell = getCell()
    local cx, cy, n = math.floor(x), math.floor(y), math.ceil(r)
    for gx = cx - n, cx + n do
        for gy = cy - n, cy + n do
            local sq = cell:getGridSquare(gx, gy, z)
            local objs = sq and sq:getMovingObjects()
            local k = objs and objs:size() or 0
            for i = 0, k - 1 do
                local o = objs:get(i)
                if not into[o] and instanceof(o, "IsoZombie") and not o:isDead() and (not burningOnly or o:isOnFire()) then
                    into[o] = true
                end
            end
        end
    end
end
local function burning(o) return instanceof(o, "IsoGameCharacter") and o:isOnFire() == true end

F.xpAreaPaid = F.xpAreaPaid or {}       -- zombie -> when an area (or a hit's kill, KillCredit.lua) paid its death
local function areaPaid(o, now)
    local at = F.xpAreaPaid[o]
    return at ~= nil and now - at <= F.XP_RULES.area.fireMs
end

--- (KillCredit.lua F.creditDeath: a kill paid to the archer who hit it; no area pays it as well)
function F.xpAreaNotePaid(target)
    if #F.xpAreas > 0 then F.xpAreaPaid[target] = getTimestampMs() end
end

--- (every half second while there's anything to do: Tick.lua via F.killCreditTick) pay areas' candidates found dead
--- (a server isn't told every death: a zombie a client runs dies there), note who's burning near a fire, and forget
--- old repeat-hit records and spent areas
function F.xpRulesTick(now)
    local R, A = F.XP_RULES, F.XP_RULES.area
    -- old records: all of them at once when the last hit is old, else every sweepMs (each is checked when used)
    if F.xpHitLast and now - F.xpHitLast > R.repeatHit.windowMs then F.xpHits, F.xpHitLast = {}, nil end
    if now >= (F.xpSweepAt or 0) then
        F.xpSweepAt = now + A.sweepMs
        for t, h in pairs(F.xpHits) do
            if now - h.t > R.repeatHit.windowMs then F.xpHits[t] = nil end
        end
        if #F.xpAreas == 0 then F.xpAreaPaid = {}
        else for o, at in pairs(F.xpAreaPaid) do if now - at > A.fireMs then F.xpAreaPaid[o] = nil end end end
    end
    -- (a death is looked at once: a dead candidate leaves the list, paid or not; F.creditDeath pays a hit's kill
    -- first, as an event would have)
    local pay, scans = F.creditDeath or F.creditAreaKill, 0
    for i = #F.xpAreas, 1, -1 do
        local a = F.xpAreas[i]
        if now > a.untilMs or a.kills >= A.cap then
            table.remove(F.xpAreas, i)                      -- (spent, or paid all it can)
        else
            if a.fire and now >= (a.nextScan or 0) and scans < A.scansPerTick then
                scans = scans + 1
                a.nextScan = now + A.fireScanMs
                zombiesNear(a.x, a.y, a.z, A.fireNear, true, a.cands)
            end
            for o in pairs(a.cands) do
                if o:isDead() then
                    a.cands[o] = nil
                    if not areaPaid(o, now) then pay(o) end
                end
            end
        end
    end
end

-- ------------------------------------------------------------------------------------------- area kills
local WHY_FIRE, WHY_BLAST = { "fire" }, { "blast" }
F.xpAreas = F.xpAreas or {}      -- { shooter, x, y, z, r, untilMs, fire, kills, cands = { [zombie] = true } }

--- A bomb went off (Bombs.lua F.placeBomb) or a fire started (F.arrowFire): kills in it are this archer's.
--- Returns the area, or for a fire that joined one, { merged = that area, untilMs (its old end), setMs } (for
--- F.dropXpArea).
function F.xpArea(shooter, x, y, z, r, fire)
    if isClient() or not (shooter and x and y) or not F.xpBonusesOn() then return end
    local A, now, areas = F.XP_RULES.area, getTimestampMs(), F.xpAreas
    z, fire = math.floor(z or 0), fire == true
    -- (every fire arrow starts a fire: a volley made dozens of areas, each scanning its squares)
    local mine, oldest, join = 0, nil, nil
    for i = #areas, 1, -1 do
        local a = areas[i]
        if a.shooter == shooter and now <= a.untilMs and a.kills < A.cap then
            if fire and a.fire and a.z == z and (a.x - x) ^ 2 + (a.y - y) ^ 2 <= A.fireMerge ^ 2 then join = a; break end
            mine, oldest = mine + 1, i
        end
    end
    if join then
        local h = { merged = join, untilMs = join.untilMs, setMs = now + A.fireMs }
        join.untilMs = h.setMs
        F.lastXpArea = join
        return h
    end
    if oldest and mine >= A.perShooter then table.remove(areas, oldest) end
    local a = { shooter = shooter, x = x, y = y, z = z, r = r, fire = fire,
                untilMs = now + (fire and A.fireMs or A.blastMs), kills = 0, cands = {} }
    -- (a blast: who's in it now; a fire: who's burning near it, from the tick on)
    if not fire then zombiesNear(x, y, z, r + A.blastPad, false, a.cands) end
    areas[#areas + 1] = a
    F.lastXpArea = a
    return a
end

function F.dropXpArea(a)
    if a and a.merged then                              -- (a fire that joined one: its time back, unless extended since)
        if a.merged.untilMs == a.setMs then a.merged.untilMs = a.untilMs end
        return
    end
    for i = #F.xpAreas, 1, -1 do if F.xpAreas[i] == a then table.remove(F.xpAreas, i) end end
end

--- A zombie died with no archer's hit on record (KillCredit.lua F.creditDeath): if it was in a recent blast, or
--- burning near a fire an archer started, pay that archer a share of a kill (newest area first). Returns the
--- archer paid, or nil.
function F.creditAreaKill(target)
    if #F.xpAreas == 0 or not (target and instanceof(target, "IsoZombie")) then return nil end
    local A, now = F.XP_RULES.area, getTimestampMs()
    if areaPaid(target, now) then return nil end                   -- (a second death event, or paid as a hit's kill)
    -- (where it is, and whether it burns, only asked once an area needs it: a listed candidate doesn't)
    local tx, ty, tz, onFire
    local hit
    for i = #F.xpAreas, 1, -1 do
        local a = F.xpAreas[i]
        if now <= a.untilMs and a.kills < A.cap then
            if a.cands[target] then hit = a; break end
            if not tx then tx, ty, tz = target:getX(), target:getY(), math.floor(target:getZ()) end
            if tz == a.z then
                local reach = a.fire and A.fireNear or (a.r + A.blastPad)
                if (tx - a.x) ^ 2 + (ty - a.y) ^ 2 <= reach * reach then
                    if a.fire and onFire == nil then onFire = burning(target) end
                    if not a.fire or onFire then hit = a; break end
                end
            end
        end
    end
    if not hit then return nil end
    F.xpAreaPaid[target] = now
    hit.kills = hit.kills + 1
    F.awardXp(hit.shooter, F.XP.kill * A.kill, hit.fire and WHY_FIRE or WHY_BLAST)
    F.lastAreaKill = { shooter = hit.shooter, target = target, fire = hit.fire, n = hit.kills }
    if F.emit then
        F.emit("OnFletcherKill", hit.shooter, target, { how = hit.fire and "fire" or "blast", killed = true, hit = false,
            target = "zombie", x = tx or target:getX(), y = ty or target:getY(), z = tz or math.floor(target:getZ()) })
    end
    return hit.shooter
end

--- The difficulty inputs for a single-player (or a server's own) flight p that ended at out
function F.xpInfoFromFlight(p, out, target)
    local lob = p.lob and (p.lob.power and "power" or "auto") or nil
    return { shooter = p.shooter, target = target,
             dist = (p.x0 and out.x) and IsoUtils.DistanceTo(p.x0, p.y0, out.x, out.y) or 0,
             range = p.stats and p.stats.range or (p.def and p.def.range), lob = lob, deg = p.lob and p.lob.deg,
             floorsUp = (out.z or 0) - (p.z0 or out.z or 0), window = p.window == true,
             timing = p.lob and p.lob.timing, zone = p.zone, crippled = p.crippled == true, stealth = p.stealth == true }
end

return F
