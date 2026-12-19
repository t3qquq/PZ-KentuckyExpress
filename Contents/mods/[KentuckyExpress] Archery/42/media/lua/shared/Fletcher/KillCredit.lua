--[[
    Kill XP: one rule everywhere (#39). The kill bonus (F.XP.kill) goes to the last archer who hit that
    target within F.KILL_CREDIT_MS, paid when it dies, whatever finishes it (the arrow, bleeding, fire,
    melee, another player, a Bandit). Once per death. Hit XP (F.XP.shot + F.XP.hit) is paid at the hit,
    as before; a hit that kills on the spot pays the kill at once and isn't recorded.

    Where XP is decided: single player, or the server (a multiplayer client never pays XP).
      F.creditHit(shooter, target, entry)   after a hit that didn't kill: remember it (replaces any older
                                            archer's record for that target: the last hit counts)
      F.creditDeath(target)                 it died: pay the kill to the recorded archer, if still fresh
      F.killCreditTick(now)                 every F.KILL_CHECK_MS (Tick.lua, single player and server):
                                            drop stale records, and pay any target found dead (a death the
                                            events didn't report, e.g. a player on a server)
    Deaths come from Events.OnCharacterDeath (zombies, animals, players: IsoGameCharacter.DoDeath fires it once
    per death). Not OnZombieDead as well: it fires for the same death (onKilled, before DoDeath; a burning zombie's
    also from FireCheck), so every zombie death ran F.creditDeath twice or more.
    `entry` (the server's shot log entry, optional) gets xp / killed updated when the kill is paid.
]]
require "Fletcher/Core"
require "Fletcher/Skill"
local F = Fletcher

F.KILL_CREDIT_MS = 10000
F.KILL_CHECK_MS = 500
F.killCredits = F.killCredits or {}     -- list of { target, shooter, at, entry, i (its index) }
F.nextKillCheck = F.nextKillCheck or 0
-- target -> its record in F.killCredits: every hit and death looks its target up (a linear search was a scan of
-- the whole list per death). Rebuilt when the list isn't the one it was built for (tests set F.killCredits = {}).
F.killCreditBy = F.killCreditBy or {}

local function decides() return not isClient() end

local function index()
    local L = F.killCredits
    if F.killCreditFor == L and F.killCreditN == #L then return F.killCreditBy end
    local by = {}
    for i = 1, #L do L[i].i = i; by[L[i].target] = L[i] end
    F.killCreditBy, F.killCreditFor, F.killCreditN = by, L, #L
    return by
end

local function find(target)
    local r = index()[target]
    if not r then return nil end
    local L = F.killCredits
    if L[r.i] ~= r then                                 -- (moved by someone else: find it the old way)
        r = nil
        for i = 1, #L do if L[i].target == target then L[i].i = i; r = L[i]; break end end
        F.killCreditBy[target] = r
        if not r then return nil end
    end
    return r.i, r
end

-- (out of the list: the last record takes its place, so no shifting; the order isn't used)
local function remove(i)
    local L, by = F.killCredits, index()
    local r, n = L[i], #L
    if L[n] and n ~= i then L[i] = L[n]; L[i].i = i end
    L[n] = nil
    if r and by[r.target] == r then by[r.target] = nil end
    F.killCreditN = #L
end

function F.creditHit(shooter, target, entry, mult, why, info)
    if not (decides() and shooter and target) then return end
    local i = find(target)
    if i then remove(i) end
    -- (mult / why: how hard the hit was, XpRules.lua: its kill pays the same)
    local L, by = F.killCredits, index()
    local r = { target = target, shooter = shooter, at = getTimestampMs(), entry = entry, mult = mult, why = why, info = info, i = #L + 1 }
    L[r.i] = r
    by[target] = r
    F.killCreditN = #L
end

--- Pay the kill for this target's death, if an archer hit it within F.KILL_CREDIT_MS. Returns the
--- archer paid, or nil.
function F.creditDeath(target)
    if not (decides() and target) then return nil end
    if #F.killCredits == 0 then return F.creditAreaKill and F.creditAreaKill(target) or nil end
    local i, r = find(target)
    -- no archer's hit on it: a blast or a fire an archer set off may have killed it (XpRules.lua)
    if not i then return F.creditAreaKill and F.creditAreaKill(target) or nil end
    remove(i)
    if getTimestampMs() - r.at > F.KILL_CREDIT_MS then return nil end
    -- (paid as a hit's kill: no area pays it again, XpRules.lua)
    if F.xpAreaNotePaid then F.xpAreaNotePaid(target) end
    local kxp = F.XP.kill * (r.mult or 1)
    F.awardXp(r.shooter, kxp, r.why)
    if r.entry then
        r.entry.xp = (r.entry.xp or 0) + kxp
        r.entry.killed = true
        r.entry.killedLater = true
    end
    F.lastKillCredit = { shooter = r.shooter, target = target, at = getTimestampMs() }
    if F.onKillCredited then pcall(F.onKillCredited, r.shooter, target) end      -- (server: the kill tally, #47)
    -- (the public event: the shot that earned it, as it was; Api.lua)
    local info = {}
    for k, v in pairs(r.info or {}) do info[k] = v end
    info.how, info.killed = "later", true
    if F.emit then F.emit("OnFletcherKill", r.shooter, target, info) end
    return r.shooter
end

function F.killCreditTick(now)
    F.nextKillCheck = now + F.KILL_CHECK_MS
    if F.xpRulesTick then F.xpRulesTick(now) end
    -- (backwards: a removal moves the last record, already looked at, into this place)
    for i = #F.killCredits, 1, -1 do
        local r = F.killCredits[i]
        if r and now - r.at > F.KILL_CREDIT_MS then
            remove(i)
        elseif r and r.target.isDead and r.target:isDead() then
            F.creditDeath(r.target)
        end
    end
end

-- One handler each, on every load: the old ones (kept in F) removed, new ones added. (A "hooked once" guard
-- lost them on a hot reload: the reload removes the file's handlers, then the guard skipped re-adding them.)
-- A server's own `reloadlua` may still drop them: F.killCreditTick then pays the kill within F.KILL_CHECK_MS.
-- (OnZombieDead: still removed, an older load added it there too)
if F.onKillCreditDeath then
    Events.OnCharacterDeath.Remove(F.onKillCreditDeath)
    Events.OnZombieDead.Remove(F.onKillCreditDeath)
end
F.onKillCreditDeath = function(c) if F.creditDeath then F.creditDeath(c) end end
Events.OnCharacterDeath.Add(F.onKillCreditDeath)

return F
