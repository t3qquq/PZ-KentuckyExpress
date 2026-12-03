--***********************************************************************
-- Railroader / RR_DeadUnits -- A CAR'S ANIMAL IS NEVER LET DIE, AND A CORPSE OF ONE OF OURS IS
-- TAKEN OUT OF THE WORLD BEFORE IT CAN BE DRAWN.
--
-- WHY (player reports on the Workshop page, 2026-11-08: ERROR_CODE 509, seconded by Gabriel). On a
-- dedicated server the caboose's body animal DIED. The engine made an IsoDeadBody out of it, and
-- drawing that corpse threw every frame on every client that looked at it:
--     java.lang.ArrayIndexOutOfBoundsException: Index -1 out of bounds for length 4
--       at AnimationPlayer.getModelTransformAt <- IsoGameCharacter.calculateShadowParams
--       <- DeadBodyAtlas$RenderJob.renderMain <- IsoWorld.renderInternal
-- i.e. the world went black (our one-bone model has none of the bones the corpse shadow asks for).
-- He set the corpse removal time to near zero, the corpse went, and the record was left holding a
-- car with no body: invisible, walled, not enterable, and -- Gabriel's half -- nothing behind it can
-- be uncoupled (ServerTrain.split refuses a cut whose first car has no body).
--
-- WHAT WAS MISSING. The locomotive has been kept alive every tick since 2026-09-13 (Белка's dead
-- locomotive, RR_AnimalLife). The CARS were shielded only when they were made or bound -- nothing
-- ever brought one back. What lowers the health is not established (it was not for her either:
-- `isDead()` also reads the BodyDamage's health, which invincibility does not guard), so the fix does
-- not depend on it:
--   1. keep(rec, shield)  -- every unit that is not the head: dead -> revived, then shielded. The
--      engine turns a dead animal into a corpse only once its state machine reaches
--      AnimalOnGroundState (AnimalOnGroundState.enter/execute -> die() -> becomeCorpse), which takes
--      the fall's frames -- a check every frame wins that race, as it does for her.
--   2. sweepSquare / sweepAround -- an IsoDeadBody whose getAnimalType() starts "rr_" is OURS and has
--      no business in the world: removed (on a server with the broadcast, RemoveCorpseFromMap; on a
--      client locally). Asked round every unit that has no live body, and on every square that loads.
-- Point 3 (the record holding a unit with no body on loaded ground makes it again) is the adapters'.
--
-- Engine calls through pcall(f, args) with named functions only -- this runs every frame.
--***********************************************************************

RR = RR or {}
local D = RR.DeadUnits or {}
RR.DeadUnits = D

D.enabled = (D.enabled ~= false)          -- live knob: false = no revive of cars, no corpse sweep
D.PREFIX = "rr_"
D.SWEEP_R = D.SWEEP_R or 2                -- tiles round a bodyless unit's pose to look for its corpse
D.stats = D.stats or { revived = 0, failed = 0, corpses = 0, swept = 0, squares = 0 }
D.last = D.last or nil                    -- the last thing done, for report()

local function typeOf(b)          return b:getAnimalType() end
local function staticsOf(sq)      return sq:getStaticMovingObjects() end
local function removeCorpseOf(sq, b, remote) sq:removeCorpse(b, remote) end
local function squareOf(c, x, y, z) return c:getGridSquare(x, y, z) end

-- isOurs(o) -> true when o is a corpse of one of our animals (a locomotive, a car, a truck, a part)
function D.isOurs(o)
    if not o then return false end
    if instanceof and not instanceof(o, "IsoDeadBody") then return false end
    local ok, t = pcall(typeOf, o)
    if not (ok and type(t) == "string") then return false end
    return string.sub(t, 1, #D.PREFIX) == D.PREFIX
end

local found = {}
-- sweepSquare(sq, remote) -> how many of our corpses were taken off this square.
--   remote = false on a server (the engine broadcasts the removal), true on a client (local only:
--   a client's own removeCorpse would SEND a request).
function D.sweepSquare(sq, remote)
    if not (D.enabled and sq) then return 0 end
    local ok, list = pcall(staticsOf, sq)
    if not (ok and list) then return 0 end
    local n = list:size()
    if n == 0 then return 0 end
    local k = 0
    for i = 0, n - 1 do
        local o = list:get(i)
        if D.isOurs(o) then k = k + 1; found[k] = o end
    end
    local removed = 0
    for i = 1, k do
        local b = found[i]
        found[i] = nil
        local okT, t = pcall(typeOf, b)
        if not okT then t = "?" end
        if pcall(removeCorpseOf, sq, b, remote == true) then
            removed = removed + 1
            D.stats.corpses = D.stats.corpses + 1
            D.last = string.format("removed the corpse of one of our animals (%s) at %d,%d,%d", tostring(t),
                sq:getX(), sq:getY(), sq:getZ())
            print("[Railroader] " .. D.last .. " -- a corpse of our one-bone model throws every frame"
                .. " it is drawn (the world goes black); it is never left standing")
        end
    end
    return removed
end

-- sweepAround(x, y, z, r, remote) -> corpses removed in the (2r+1)^2 squares round a point
function D.sweepAround(x, y, z, r, remote)
    if not (D.enabled and getCell and x and y) then return 0 end
    local c = getCell()
    if not c then return 0 end
    r = r or D.SWEEP_R
    local cx, cy, cz = math.floor(x), math.floor(y), math.floor(z or 0)
    local n = 0
    D.stats.swept = D.stats.swept + 1
    for dy = -r, r do
        for dx = -r, r do
            local ok, sq = pcall(squareOf, c, cx + dx, cy + dy, cz)
            if ok and sq then
                D.stats.squares = D.stats.squares + 1
                n = n + D.sweepSquare(sq, remote)
            end
        end
    end
    return n
end

local function animalIdOf(a) return a:getAnimalID() end
local function labelOf(rec)
    local id = rec.id                                  -- a singleplayer train record carries no id
    if id == nil and rec.animal then
        local ok, v = pcall(animalIdOf, rec.animal)
        if ok then id = v end
    end
    return (rec.isCut and "cut " or "train of locomotive ") .. tostring(id)
end

-- topUp(a, id) -> true when the animal's health was raised back to full.
--   THE REVIVE ALONE LOSES THE RACE ON A SERVER (ERROR_CODE 509's second log, 2026-11-12): in the
--   live jar AnimalFalldownState.enter is `if (GameServer.server && isDead()) die()`, i.e. the corpse
--   is made in the SAME world update the health reaches zero, before any Lua runs. So the health is
--   never let run down: whatever drained it (an animal's hunger/thirst/age drain runs whenever the
--   invincible flag is off, and that flag is NOT saved -- every object a chunk load re-creates is
--   mortal until we shield it) is put back the next time we look, so one mortal frame cannot kill.
--   setHealth refuses only a DROP on an invincible animal, so raising is always allowed.
D.TOPUP_BELOW = D.TOPUP_BELOW or 0.999
D.LOW_SAY = D.LOW_SAY or 0.5              -- a top-up from below this is logged: it names the drain
local function setHealthOf(a, v) a:setHealth(v) end
local function healthOf(a) return a:getHealth() end
function D.topUp(a, id)
    if not (D.enabled and a) then return false end
    local ok, h = pcall(healthOf, a)
    h = ok and tonumber(h) or nil
    if not h or h >= D.TOPUP_BELOW or h <= 0 then return false end   -- dead: the revive's job
    if not pcall(setHealthOf, a, 1.0) then return false end
    D.stats.topped = (D.stats.topped or 0) + 1
    if h < D.LOW_SAY then
        D.last = string.format("topped up animal %s from health %.3f", tostring(id), h)
        print("[Railroader] " .. D.last .. " -- something drained one of our animals while it was not"
            .. " invincible; kept full so it cannot reach zero")
    end
    return true
end

-- keep(rec, shield) -> how many units were revived this call.
--   Every unit of the record that is NOT the head (her own keepAlive owns her) and has a body.
--   shield(a) is the adapter's combat shield (written out per process: the defect (N) suite pins its
--   exact form there). Revive first, then shield -- god mode handed to a corpse is dropped.
function D.keep(rec, shield)
    if not (D.enabled and rec and rec.units) then return 0 end
    local Life = RR.AnimalLife
    if not Life then return 0 end
    local head = rec.animal
    local n = 0
    for i = 1, #rec.units do
        local u = rec.units[i]
        local a = u and u.animal
        if a and a ~= head then D.topUp(a, u.id) end
        if a and a ~= head and Life.dead(a) then
            local _, h, bh, still = Life.revive(a)
            if shield then pcall(shield, a) end
            if still then
                D.stats.failed = D.stats.failed + 1
                if not u._deadSaid then
                    u._deadSaid = true
                    print(string.format("[Railroader] %s car %s (unit %d): its animal is DEAD and the revive did"
                        .. " NOT take (health %s, body %s) -- it will become a corpse", labelOf(rec),
                        tostring(u.id), i, tostring(h), tostring(bh)))
                end
            else
                u._deadSaid = nil
                n = n + 1
                D.stats.revived = D.stats.revived + 1
                D.last = string.format("revived car %s (unit %d of %s)", tostring(u.id), i, labelOf(rec))
                print(string.format("[Railroader] %s car %s (unit %d): its animal was DEAD (health %s, body %s)"
                    .. " -- revived before it could become a corpse", labelOf(rec), tostring(u.id), i,
                    tostring(h), tostring(bh)))
            end
        end
    end
    return n
end

-- poseOfUnit(u) -> x, y, z of where the unit stands (the physical pose; nil when unknown)
function D.poseOfUnit(u)
    local p = u and (u.wreck or u.rigid or u.pose)
    if p and type(p.x) == "number" and type(p.y) == "number" then return p.x, p.y, p.z or 0 end
    return nil
end

-- bodyless(u) -> true when the unit has no live body to show (none bound, or one the engine calls dead)
function D.bodyless(u)
    if not u then return false end
    if u.virt then return false end                  -- singleplayer's virtual car: out on purpose
    local a = u.animal
    if not a then return true end
    local Life = RR.AnimalLife
    return Life ~= nil and Life.dead(a)
end

-- sweepRecord(rec, remote) -> corpses removed round every bodyless unit of a record
function D.sweepRecord(rec, remote)
    if not (D.enabled and rec and rec.units) then return 0 end
    local n = 0
    for i = 1, #rec.units do
        local u = rec.units[i]
        if D.bodyless(u) then
            local x, y, z = D.poseOfUnit(u)
            if x then n = n + D.sweepAround(x, y, z, D.SWEEP_R, remote) end
        end
    end
    return n
end

function D.reportLines(out)
    out = out or {}
    local s = D.stats
    out[#out + 1] = string.format("dead units: %s; cars revived %d (failed %d), health topped up %d, our corpses"
        .. " removed %d (%d sweeps, %d squares)", D.enabled and "ON" or "OFF", s.revived, s.failed, s.topped or 0,
        s.corpses, s.swept, s.squares)
    if D.last then out[#out + 1] = "  last: " .. D.last end
    return out
end

function D.report()
    for _, l in ipairs(D.reportLines()) do print("[Railroader] " .. l) end
end

-- remote(): a connected client removes a corpse locally only (its own removeCorpse(b, false) would
-- send a request to the server); singleplayer and the server pass false (the server broadcasts it).
function D.remote()
    return (isClient and isClient()) == true
end

-- Every square that loads near the railway: a corpse of ours saved with its chunk (or sent with it)
-- goes before it is drawn. Through the corridor gate (RR_EventGate), so it costs nothing far away.
function D.onLoadSquare(sq)
    D.sweepSquare(sq, D.remote())
end
-- Registered at game start, not at load: this file sorts ahead of RR_EventGate.
function D.register()
    if D._registered then return end
    if RR.EventGate and RR.EventGate.onSquare then
        D._registered = true
        RR.EventGate.onSquare("DeadUnits", D.onLoadSquare)
    end
end
if Events then
    if Events.OnGameStart then Events.OnGameStart.Add(D.register) end
    if Events.OnServerStarted then Events.OnServerStarted.Add(D.register) end
end

print("[Railroader] RR_DeadUnits.lua: loaded OK (a car's animal is revived; our corpses never stay in the world)")
return D
