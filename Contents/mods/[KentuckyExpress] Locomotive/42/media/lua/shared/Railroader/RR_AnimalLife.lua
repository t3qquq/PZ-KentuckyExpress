--***********************************************************************
-- Railroader / RR_AnimalLife -- A LOCOMOTIVE IS NEVER DEAD, AND IF THE ENGINE THINKS SHE
-- IS, SHE IS BROUGHT BACK AND IT IS SAID OUT LOUD.
--
-- WHY THIS FILE EXISTS (server admin Белка, co-op host, 2026-09-13; confirmed off the
-- stream recording the same day). *"Поезд не едет: заводишь, странно идёт прогрев, скорости
-- не включаются, при переключении реверса слегка сдвигается в разные стороны. Перезапуск
-- сервера и ремонт не помогли."* The control stand read STARTER / WARMING with an EMPTY bar
-- that never filled, for the whole session.
--
-- Every clause of that is ONE silent gate. The server's physics block opens on
--     if e.animal and not e.animal:isDead() and not e.derailed and not e._unloaded then
-- and everything a moving locomotive needs lives inside it -- the warm-up tick, Drive.step,
-- applyPose -- while the STARTER lives outside it (a latch has to be let go of even when
-- nothing is simulated). So with `isDead()` true: the start sequence runs and catches, the
-- phase is left at "warmup" for ever (hence the empty bar, and the quadrant never shows a
-- notch -- it only does in "running"), the client predicts a lurch and is rolled back to the
-- server's zero (hence "twitches either way"), and the animal is never posed (hence her model
-- sitting 67 degrees off the rails in the client log, re-written 360 times). No error, no
-- reject, no log line anywhere -- the two logs she sent read perfectly healthy.
--
-- WHY A RESTART AND A REPAIR DID NOTHING. `isDead()` for an IsoAnimal is
-- `health <= 0 || bodyDamage.getHealth() <= 0` (IsoGameCharacter.java:4899-4901), animal
-- health is SAVED and LOADED with the animal (IsoAnimal.java:1378 / :1490), and a repair
-- touches the ENGINE's condition, not the animal's. So a dead locomotive stayed dead.
--
-- THE HALF THE SERVER NEVER HAD. Singleplayer met "the loco died" in 2026-07 (a thrown car
-- drained her health) and answered it in RR_TrainEntity.suppressAI with TWO lines:
-- `setIsInvincible(true)` and "revive a pre-fix loco that already died". The server copy took
-- the invincibility into `add` and `rebind` and took the revive NOWHERE -- and its `adopt`,
-- the path every server START goes through, took neither. So after any restart the server's
-- animal was not invincible at all until her chunk happened to cycle, and once anything
-- brought her health to zero there was no way back. The RR_Crush / RR_ServerCollision shape,
-- `tractionMult` in (W) and the derailed re-anchor in (BF), for the fourth time: a rule fixed
-- in a client file and missing from the server file that needed the same one.
--
-- WHAT IS IN HERE AND WHAT IS NOT. Only the question "is she dead, and bring her back". The
-- three shields (forced god mode, not shootable, invincible) stay written out at each call
-- site, where the defect (N) suite already pins their exact form. What this file adds is the
-- ORDER that makes them work on a dead animal: the live jar's `setGodMod(ZZ)V` is
-- `if (!isDead()) setGodModCheat(b)`, so god mode handed to a corpse is silently dropped --
-- revive FIRST, then shield.
--
-- Two health figures, because `isDead()` reads two:
--   * the animal's own `health`, on a 0..1 scale (IsoAnimal.getHealthText bands at 0.8 /
--     0.55 / 0.3). Raised with `setHealth`, which invincibility does NOT refuse -- its guard is
--     `!isInvincible() || !(health < this.health)` (IsoAnimal.java:1192), i.e. it only blocks a
--     DROP. Singleplayer used to write 100 here; FULL is the scale's own top.
--   * the BodyDamage every IsoAnimal is built with (IsoGameCharacter.java:800-801 -- the old
--     note in suppressAI saying "no BodyDamage" was wrong about the class, right that nothing
--     we know of lowers it). Raised with `setOverallBodyHealth`, only if it is at zero.
-- Anything that is still dead after both is REPORTED, never assumed healed.
--
-- Engine calls through pcall(f, arg) with named functions only: this runs every tick per
-- locomotive, and a per-frame closure is what the v1.0.1 pass went round deleting.
--***********************************************************************

RR = RR or {}

local Life = {}
RR.AnimalLife = Life

Life.FULL      = 1.0     -- IsoAnimal health is 0..1
Life.BODY_FULL = 100.0   -- BodyDamage overall health is 0..100

local function isDeadOf(a)        return a:isDead() end
local function healthOf(a)        return a:getHealth() end
local function bodyOf(a)          return a:getBodyDamage() end
local function setHealthOf(a, v)  a:setHealth(v) end

-- read(animal) -> dead (bool or nil when unreadable), health, bodyHealth
function Life.read(a)
    if not a then return nil end
    local okD, dead = pcall(isDeadOf, a)
    local okH, h = pcall(healthOf, a)
    local okB, bd = pcall(bodyOf, a)
    local bh
    if okB and bd then
        local okBH, v = pcall(bd.getOverallBodyHealth, bd)
        if okBH then bh = v end
    end
    local deadR = nil                      -- nil = the engine would not answer
    if okD then deadR = (dead == true) end
    return deadR, okH and tonumber(h) or nil, tonumber(bh)
end

-- dead(animal) -> true only when the engine positively says so. An unreadable answer is
-- "not dead": this gate must never be the thing that invents a corpse.
function Life.dead(a)
    if not a then return false end
    local ok, dead = pcall(isDeadOf, a)
    return ok and dead == true
end

-- revive(animal) -> revived, healthBefore, bodyBefore, stillDead
--   revived   : true if the animal was dead and a raise was attempted
--   stillDead : true if, after the attempt, the engine STILL says dead -- a caller must say so
function Life.revive(a)
    if not Life.dead(a) then return false, nil, nil, false end
    local _, h, bh = Life.read(a)
    if (h or Life.FULL) <= 0 then pcall(setHealthOf, a, Life.FULL) end
    if bh ~= nil and bh <= 0 then
        local okB, bd = pcall(bodyOf, a)
        if okB and bd then pcall(bd.setOverallBodyHealth, bd, Life.BODY_FULL) end
    end
    return true, h, bh, Life.dead(a)
end

-- line(id, why, h, bh, still) -> the one sentence both adapters print.
function Life.line(id, why, h, bh, still)
    return string.format("[Railroader] loco %s: her animal was DEAD (health %s, body %s) at %s --"
        .. " %s. A dead animal skips the whole physics block in silence: she starts, never"
        .. " warms up, and will not move.",
        tostring(id), h and string.format("%.3f", h) or "?",
        bh and string.format("%.1f", bh) or "?", tostring(why),
        still and "REVIVE FAILED, she is still dead" or "revived")
end

--------------------------------------------------------------------------
-- delete(animal) -> "delete" | "fallback" | nil
--
-- TAKING ONE OF OUR ANIMALS OUT OF THE WORLD IS `delete()`, NEVER `removeFromWorld` ALONE
-- (server admin `localhost_ru`, 2026-09-14: after `/rrspawn` *"от старого остаётся остов --
-- текстура без тележек и коллайдера"*).
--
-- The server removed the superseded locomotive correctly -- on the SERVER. Every client
-- kept its copy, because the only thing that tells a client an animal is gone is
-- `AnimalSynchronizationManager.delete(onlineID)`, and the only engine path that calls it
-- is `IsoAnimal.delete()` (read in the LIVE 42.20.2 jar, not only the decompile):
--     removeFromWorld(); removeFromSquare(); AnimalInstanceManager.remove(this);
--     if (GameServer.server && !isDead()) AnimalSynchronizationManager.delete(onlineID)
-- The bare pair we called skips the last two lines, so the server's own registry still held
-- her and no client was ever told. On a client the copy is a replicated carbody that no
-- record owns: the bogies are built locally and went with the record, the collider is
-- invisible, and the stray sweep spares anything within 40 tiles of a live locomotive --
-- which is precisely where an admin spawn puts the replacement. Hence a hull with nothing
-- under it, standing beside the new one.
--
-- REVIVE FIRST, for the same reason as the shields: the broadcast is gated `!isDead()`, and a
-- corpse deleted as a corpse is deleted on the server alone -- the husk again, by the one
-- door this file already knows about.
--
-- The fallback is the old pair, for a build where `delete` is not reachable: a server that
-- forgets an animal is still better than one that keeps simulating it.
--------------------------------------------------------------------------
local function deleteOf(a)     a:delete() end
local function dropWorldOf(a)  a:removeFromWorld() end
local function dropSquareOf(a) a:removeFromSquare() end

function Life.delete(a)
    if not a then return nil end
    Life.revive(a)
    if pcall(deleteOf, a) then return "delete" end
    pcall(dropWorldOf, a)
    pcall(dropSquareOf, a)
    return "fallback"
end

print("[Railroader] RR_AnimalLife.lua: loaded OK (a dead locomotive animal is revived, and says so)")

return Life
