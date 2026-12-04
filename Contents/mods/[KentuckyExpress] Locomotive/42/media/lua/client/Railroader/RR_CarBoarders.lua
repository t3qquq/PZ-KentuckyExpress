--***********************************************************************
-- Railroader / RR_CarBoarders -- ZOMBIES THAT GET INTO A BOXCAR (singleplayer, owner 2026-09-25).
--
-- The adapter over the pure RR_CarBoard (the rules and every number). Per tick, for every
-- STANDING car that has an inside (RR_CarInterior.geom) and an OPEN doorway:
--
--   * AT THE DOORWAY -- a zombie on the ground in front of an open doorway is taken off the
--     hull clamp (RR_Collider asks claims()) and held here with its body against the floor's
--     measured edge (RR_CarBoard.holdLine) -- not in it, and not a hull + pad away, which
--     would have made the boarding step ~0.64 of a tile.
--   * THE BITE -- vanilla will not attack across the deck's 0.46 (|dz| < 0.2 in both
--     getShouldAttack and the damage check), so a zombie at the sill whose target stands on the
--     deck within BITE_R bites through vanilla's own BodyDamage.AddRandomDamageFromZombie, handed
--     a part it can reach from below (RR_CarBoard.BITE_PARTS: thighs, shins, feet, groin)
--     (RR_CarBoard.biteOk has the rule). Its own attack clip is not reachable from Lua.
--   * THE TRY -- EVERY zombie (no climber type since 2026-09-26; RR_CarBoard.tryChance) whose target is on that
--     car's deck, pressing PRESS_MIN s, rolls every TRY_EVERY s; the doorway's flow limits
--     apply (DOOR_COOLDOWN, MAX_ON_DECK).
--   * ROUND TO THE DOOR -- a zombie chasing the man in this car and pressed against its plating is
--     slid along the car's outline towards the nearest open doorway (RR_CarBoard.steer), at its
--     walking pace, facing the way it goes; vanilla re-aims it at the man every tick and its path
--     finder cannot see the car, so it would otherwise stand at the wall nearest to him.
--   * THE LANDING -- in ONE frame: straight across the sill (u kept) to LAND_DEPTH inside the
--     wall line -- deep enough that the zombies still at the doorway do not count as standing
--     on it (vanilla then never lets it up) --, z onto the deck, facing in, LYING at once: setOnFloor +
--     setFallOnFront + setHitReaction("Floor") -- vanilla's own recipe for a zombie put on the
--     floor with no fall (BentFences.java:405-407); the hit reaction takes it straight into
--     hitreaction-onfloor (Zombie_HitReact_FloorOnFront) and then onground, and ZombieOnGroundState
--     gets it up on vanilla's own reanimate timer. LAND_MODE picks another recipe for an A/B.
--     Then the tackle roll against the man, or the crawler roll (setBecomeCrawler -- vanilla
--     turns it into a crawler from onground, ZombieOnGroundState:87).
--   * ON THE DECK -- held like the man is (RR_CarInteriorClient.tickWalk): the walls by
--     RR_CarInterior.constrain, z at the deck, the fall state zeroed, and gravity switched off
--     for its own update (OnZombieUpdate fires BEFORE updateFalling, IsoZombie.java:3287; the
--     flag comes off in OnTick) so a fast-forward frame cannot drop it through the floor.
--     Walking out of an open doorway it is let go and falls the 0.46 of a level to the ground.
--     The hull clamp leaves it alone (claims()).
--
-- A STANDING car only -- the whole interior is (RR_CarInteriorClient).
-- ON A CONNECTED CLIENT TOO since step 5d (2026-09-28, ROLLING_STOCK_DESIGN XII, audit Z1-Z7): only
-- the client that OWNS a zombie may move it (a write on anybody else's is undone by its owner's next
-- packet, ENGINE_NOTES), so every zombie this file touches is filtered through RR_MPClient.ownedByMe
-- -- each client runs it for its own share of the crowd, and a zombie whose owner changes mid-way is
-- let go here and ADOPTED by the new owner from its geometry (on a deck at deck height). The man it
-- chases may be ANY player on that car's deck (RR_CarInterior.onDeck). The BITE from the ground is
-- vanilla's AddRandomDamageFromZombie, which on a client only SENDS the hit (sendZombieHit,
-- BodyDamage.java:1490) and is applied by the server -- so it bites only THIS client's own player. A
-- boarder killed on the deck is put into the hold by the SERVER (`carcorpse`), which owns the hold.
-- NOT HERE, named: a corpse on the deck stays at the deck's height when the car later drives
-- away (it is an IsoDeadBody at z 0.46); a zombie that walks along the outside into a jamb
-- from the doorway band gets one hull-clamp shove out to the pad.
--
--   RR.CarBoarders.report()     climbers, the doorway, the deck, and the counts
--   RR.CarBoarders.force()      board the nearest zombie at an open doorway NOW (no roll)
--   RR.CarBoarders.enabled      live knob; false = nobody climbs, those on a deck are let go
--   RR.CarBoarders.LAND_MODE    "floor" (default) | "plain" | "window" -- the landing recipe
--   RR.CarBoarders.DEATH_DROP   true: a boarder killed on the deck falls out of the nearest open
--                               doorway (RR_CarBoard.deathSpot); false: through the floor, as before
--***********************************************************************

RR = RR or {}
local Bo = {}
RR.CarBoarders = Bo

Bo.enabled = true
Bo.LAND_MODE = "floor"
Bo.REACH = 40                 -- tiles: cars further than this from the player are not looked at
Bo.DEATH_DROP = true
Bo.CORPSE_TO_HOLD = true      -- a boarder killed on the deck goes into the car's hold (RR_CarBoard)

Bo.board = {}                 -- zombie -> { carId, g, lastPose }
Bo.press = {}                 -- zombie -> { carId, side, t, sinceTry }
Bo.claimed = {}               -- zombie -> true   (the hull clamp leaves these alone this tick)
Bo.doorLast = {}              -- "carId:side" -> clock of the last boarder
Bo.bite = {}                  -- zombie -> { inReach, sinceBite }  (at the sill, target on the deck)
Bo.stats = { tries = 0, boarded = 0, tackles = 0, crawlers = 0, exits = 0, adopted = 0, forced = 0,
             bites = 0, biteHurt = 0, deathDrops = 0, forcedUp = 0, steered = 0,
             stowed = 0, stowFailed = 0 }
-- the tag of the invisible IsoThumpable a shut door once carried (2026-09-26; the banging did not
-- fire in game and was taken out the same day): kept only so a save made while one stood is swept
Bo.MD_THUMP = "rrThump"
Bo.steering = {}              -- zombie -> true this tick (report)
Bo.last = nil                 -- the last landing, for report()

local clock = 0
local suspended = {}          -- zombies whose gravity is off for this frame's update

local function B() return RR.CarBoard end
local function Int() return RR.CarInterior end

Bo.MP = true                  -- live: false stands the boarders down on a connected client (4f..5c)
local function blocked()
    if RR.MPClient then return Bo.MP == false end
    if RR.MP and RR.MP.blocked and RR.MP.blocked() then return true end
    return false
end

-- owned(z): may THIS client move the zombie? Singleplayer: always. On a server: its owner only.
local function owned(z)
    local C = RR.MPClient
    if not C then return true end
    if C.ownedByMe then return C.ownedByMe(z) == true end
    return true
end
Bo.owned = owned

local function say(fmt, ...)
    print("[Railroader] car boarders: " .. string.format(fmt, ...))
end

-- the cars -------------------------------------------------------------------------------------
local recs = {}

local function standing(rec)
    if rec.isCut then return true end
    local v = math.abs(rec.drive and rec.drive.v or 0)
    -- on a connected client the server's own speed counts too: the prediction may lead it
    if RR.MPClient then v = math.max(v, math.abs(tonumber(rec._sV) or 0)) end
    return v < Int().C.V_STAND
end

local function carPose(u, out)
    local p = u.pose
    if not (p and p.x) then return nil end
    out = out or {}
    out.x, out.y, out.z = p.x, p.y, p.z or 0
    if u.f == true then out.dirX, out.dirY = -(p.dirX or 1), -(p.dirY or 0)
    else out.dirX, out.dirY = p.dirX or 1, p.dirY or 0 end
    return out
end

local function copyPose(src, dst)
    dst = dst or {}
    dst.x, dst.y, dst.z, dst.dirX, dst.dirY = src.x, src.y, src.z, src.dirX, src.dirY
    return dst
end

local function doorOpen(u, side)
    local Cl = RR.CarInteriorClient
    if Cl and Cl.doorOpen then return Cl.doorOpen(u, side) end
    return true
end

local function speedType(z) return z:getSpeedType() end

-- along the car the outline runs to the COUPLER, the collider's reach on a free end, so a zombie
-- led round an end is never inside the collider's box (it would shove it back every tick)
local function hullA(u)
    local hb = RR.Consist and RR.Consist.halfCoupler and RR.Consist.halfCoupler(u, 6) or 6
    return hb + ((RR.Collider and RR.Collider.EJECT_PAD) or 0)
end

local function hullW(u)
    local hw = RR.Consist and RR.Consist.halfWidth and RR.Consist.halfWidth(u, 1.5) or 1.5
    return hw + ((RR.Collider and RR.Collider.EJECT_PAD) or 0)
end

-- cars(px, py) -> list of { rec, u, g, pose, hw } : standing cars with an inside, near the player
local carList = {}
local function cars(px, py)
    for k = #carList, 1, -1 do carList[k] = nil end
    if not (RR.Body and RR.Body.records) then return carList end
    local I = Int()
    RR.Body.records(recs)
    for _, rec in ipairs(recs) do
        local units = rec.units
        if units and standing(rec) then
            for i = 1, #units do
                local u = units[i]
                local g = I.geom(u.kind)
                -- not an END-DOOR car (the caboose): zombies on its stairs are Task 3.F phase 8
                if g and not (I.isEnd and I.isEnd(g)) and u.animal and RR.Cars and RR.Cars.isCar and RR.Cars.isCar(rec, i) then
                    local pose = carPose(u, {})
                    if pose and (pose.x - px) ^ 2 + (pose.y - py) ^ 2 <= Bo.REACH * Bo.REACH then
                        carList[#carList + 1] = { rec = rec, u = u, g = g, pose = pose, hw = hullW(u), ha = hullA(u),
                                                  id = u.id, standing = true,
                                                  stowLater = Bo.STOW_ON_MOVE and not RR.MPClient,
                                                  stowFloor = Bo.stowFloorBox }
                    end
                end
            end
        end
    end
    return carList
end

local function findCar(id, list)
    for _, c in ipairs(list) do if c.u.id == id then return c end end
    return nil
end

-- the zombie ------------------------------------------------------------------------------------
local function rnd() return ZombRandFloat(0, 1) end

local function sandboxCtx(ctx)
    local zl = SandboxVars and SandboxVars.ZombieLore
    ctx.cognition = zl and tonumber(zl.Cognition) or 3
    ctx.doorPct = zl and tonumber(zl.DoorOpeningPercentage) or 0
end

local function zombieCtx(z)
    local ctx = {}
    sandboxCtx(ctx)
    pcall(function() ctx.sprinter = z:getSpeedType() == 1 end)
    pcall(function() ctx.crawler = z:isCrawling() == true end)
    pcall(function() ctx.useless = z:isUseless() == true end)
    pcall(function() ctx.fakeDead = z:isFakeDead() == true end)
    return ctx
end


-- named functions for the per-tick calls: pcall(f, arg) allocates nothing (v1.0.1)
local function isDead(z) return z:isDead() end
local function getTarget(z) return z:getTarget() end
local function isOnFloor(c) return c:isOnFloor() end
local function isCrawling(z) return z:isCrawling() end
local function upNow(z) z:setReanimateTimer(0) end
local function steppedOn(z) return z:isBeingSteppedOn() end
local function stateOf(z) return tostring(z:getActionStateName()) .. "/" .. tostring(z:getCurrentStateName()) end
local function timerOf(z) return z:getReanimateTimer() end
local function climbOn(z) z:setbClimbing(true) end
local function climbOff(z) z:setbClimbing(false) end
local function isPlayer(o) return instanceof(o, "IsoPlayer") end
local function xyz(o) return o:getX(), o:getY(), o:getZ() end

-- targetIn(target, car, p, manCar): is the zombie's target a man ON this car's deck? The local
-- player by his interior state; on a server ANY player, by position (RR_CarInterior.onDeck -- the
-- rule the server and the observers ask)
local function targetIn(target, car, p, manCar)
    if target == nil then return false end
    if target == p then return manCar == car.u.id end
    if not RR.MPClient then return false end
    local okP, isP = pcall(isPlayer, target)
    if not (okP and isP) then return false end
    local okX, tx, ty, tz = pcall(xyz, target)
    return okX and Int().onDeck(car.g, car.pose, tx, ty, tz) ~= nil
end
Bo.targetIn = targetIn

-- alive(z): a zombie any of our mechanics may act on. A body a player has lifted or is dragging is
-- an IsoZombie reanimated for the grapple (IsoDeadBody.reanimate, isReanimatedForGrappleOnly) and
-- is NOT dead -- so without the second test a corpse carried to a caboose's shut door banged on it,
-- with the sound and the shake (owner, 2026-10-15). It boards nothing, bangs nothing, is led nowhere.
local function grappleOnlyZ(z) return z:isReanimatedForGrappleOnly() end
local function alive(z)
    local ok, dead = pcall(isDead, z)
    if not ok or dead then return false end
    local okG, only = pcall(grappleOnlyZ, z)
    return not (okG and only)
end

local function writeXY(z, x, y)
    z:setX(x); z:setY(y)
    z:setNextX(x); z:setNextY(y)
    z:setLastX(x); z:setLastY(y)
end

local function writeZ(z, h)
    z:setZ(h); z:setLastZ(h); z:setLlz(h)
end

local function zeroFall(z)
    z:setbFalling(false); z:setFallTime(0); z:setLastFallSpeed(0)
end

local function hold(z, h)
    pcall(writeZ, z, h)
    pcall(zeroFall, z)
end

-- noRagdoll(z): no physics hit reaction for a zombie standing on a car's floor (owner, 2026-10-31:
-- under Viewpoint a zombie shot in the caboose fell through the floor to the ground). A RANGED hit
-- sets usePhysicHitReaction (CombatManager.setUsePhysicHitReaction, singleplayer with the
-- physics-hit-reaction option on), and the anim graph then takes the *-ragdoll transitions
-- (to_falldown-ragdoll.xml: canRagdoll + usePhysicHitReaction) -- a Bullet ragdoll, and the Bullet
-- world has no floor at 0.46 of a level, so the body falls to the rails and the corpse is laid there.
-- Cleared from OnZombieUpdate, which fires BEFORE the zombie's own update (IsoZombie.java:3287), so
-- the transition sees false and the zombie falls by animation onto the floor, as a melee kill does.
Bo.NO_RAGDOLL = true
local function noRagdoll(z)
    if not Bo.NO_RAGDOLL then return end
    if z:usePhysicHitReaction() then
        z:setUsePhysicHitReaction(false)
        Bo.stats.ragdollRefused = (Bo.stats.ragdollRefused or 0) + 1
    end
end

local function lieDown(z, mode)
    if mode == "window" then
        z:setKnockedDown(true); z:setOnFloor(true); z:setFallOnFront(true)
        z:setHitReaction("FenceWindow")
    elseif mode == "plain" then
        z:setOnFloor(true); z:setFallOnFront(true)
    else
        z:setOnFloor(true); z:setFallOnFront(true)
        z:setHitReaction("Floor")
    end
end

local function thud(z) z:getEmitter():playSound("BodyHitGround") end

-- vanilla's bump fall on the man, the variables alone (RR_CarInteriorClient.bump: no
-- ActionContext, which is not in the Lua exposer)
local function bump(p, fallType)
    p:setBumpType("stagger")
    p:setBumpDone(false)
    p:setBumpFall(true)
    p:setBumpFallType(fallType)
end

local function manCtx(p, x, y)
    local ctx = { dist = math.sqrt((p:getX() - x) ^ 2 + (p:getY() - y) ^ 2) }
    pcall(function() ctx.graceful = p:hasTrait(CharacterTrait.GRACEFUL) == true end)
    pcall(function() ctx.clumsy = p:hasTrait(CharacterTrait.CLUMSY) == true end)
    pcall(function() ctx.onFloor = p:isOnFloor() == true end)
    return ctx
end

-- land(z, car, side, lu, lw, p, why): the one frame that puts it on the deck
function Bo.land(z, car, side, lu, lw, p, why)
    local b, I = B(), Int()
    local g, pose = car.g, car.pose
    local nu, nw = b.landSpot(g, side, lu, I.C.BODY_R)
    local x, y = I.toWorld(pose, nu, nw)
    local h = (pose.z or 0) + g.deckZ
    local ox, oy = z:getX(), z:getY()
    pcall(writeXY, z, x, y)
    hold(z, h)
    -- into the car: the -side direction of the w axis, which in the world is (dirY, -dirX)
    local ix, iy = -side * pose.dirY, side * pose.dirX
    pcall(function() z:setForwardDirection(ix, iy) end)
    pcall(lieDown, z, Bo.LAND_MODE)
    pcall(thud, z)
    Bo.board[z] = { carId = car.u.id, g = g, lastPose = copyPose(pose) }
    Bo.press[z] = nil
    Bo.doorLast[tostring(car.u.id) .. ":" .. side] = clock
    Bo.stats.boarded = Bo.stats.boarded + 1

    local tackled, crawler = false, false
    if p then
        local ctx = manCtx(p, x, y)
        local rT, rC = rnd(), rnd()
        tackled, crawler = b.outcome(rT, rC, ctx)
        if tackled then
            local fx, fy = 0, 0
            pcall(function() local v = p:getForwardDirection(); fx, fy = v:getX(), v:getY() end)
            local dot = (x - p:getX()) * fx + (y - p:getY()) * fy
            local ft = b.fallType(dot)
            pcall(bump, p, ft)
            Bo.stats.tackles = Bo.stats.tackles + 1
        end
    end
    if crawler then
        pcall(function() z:setBecomeCrawler(true) end)
        Bo.stats.crawlers = Bo.stats.crawlers + 1
    end
    local shift = math.sqrt((x - ox) ^ 2 + (y - oy) ^ 2)
    Bo.last = { car = car.u.id, side = side, shift = shift, fromW = lw, toW = nw, tackled = tackled,
                crawler = crawler, why = why, mode = Bo.LAND_MODE }
    say("zombie on the deck of car %s (%s): stepped %.2f tiles across the sill (w %.2f -> %.2f), %s%s",
        tostring(car.u.id), tostring(why), shift, lw, nw, tackled and "KNOCKED THE MAN DOWN" or "no tackle",
        crawler and ", stays down as a crawler" or "")
end

local function release(z, why)
    Bo.board[z] = nil
    if suspended[z] then pcall(climbOff, z); suspended[z] = nil end
    if why then Bo.stats.exits = Bo.stats.exits + 1 end
end

-- the deck ---------------------------------------------------------------------------------------
local tmpPose = {}
-- dropDead(z, b, car): a boarder killed on the deck, laid on the ground outside the nearest open
-- doorway, facing out -- its death animation then reads as a fall out of the door
local function writeGround(z, h)
    z:setZ(h); z:setLastZ(h); z:setLlz(h)
end
function Bo.dropDead(z, b, car)
    local I, rule = Int(), B()
    local pose = car.pose
    local lu, lw = I.toLocal(pose, z:getX(), z:getY())
    local side, nu, nw = rule.deathSpot(b.g, lu, lw, doorOpen(car.u, 1), doorOpen(car.u, -1), car.hw, I.C.BODY_R)
    if not side then
        say("zombie killed on car %s's deck with both doors shut -- it falls where it lies", tostring(b.carId))
        return false
    end
    local x, y = I.toWorld(pose, nu, nw)
    pcall(writeXY, z, x, y)
    pcall(writeGround, z, pose.z or 0)
    pcall(zeroFall, z)
    local ox, oy = side * pose.dirY, -side * pose.dirX
    pcall(function() z:setForwardDirection(ox, oy) end)
    Bo.stats.deathDrops = Bo.stats.deathDrops + 1
    say("zombie killed on car %s's deck -- laid outside the %s doorway", tostring(b.carId), side > 0 and "+X" or "-X")
    return true
end

-- whyDown(z): who is standing over a lying boarder (vanilla's getup restart), for the log
local function whyDown(z)
    local zx, zy = z:getX(), z:getY()
    local best, bd, who = nil, nil, "nobody"
    local p = getPlayer()
    if p then
        local d = math.sqrt((p:getX() - zx) ^ 2 + (p:getY() - zy) ^ 2)
        best, bd, who = p, d, "the player"
    end
    local zl = nil
    pcall(function() zl = getCell():getZombieList() end)
    for k = 0, (zl and zl:size() or 0) - 1 do
        local o = zl:get(k)
        if o and o ~= z then
            local okF, fl = pcall(isOnFloor, o)
            if not (okF and fl) then
                local d = math.sqrt((o:getX() - zx) ^ 2 + (o:getY() - zy) ^ 2)
                if not bd or d < bd then best, bd, who = o, d, "a zombie" end
            end
        end
    end
    return who, bd or -1
end

-- into the hold -------------------------------------------------------------------------------
local function existsNow(z) return z:isExistInTheWorld() end
-- the LIVE jar's signature is becomeCorpseItem(boolean) (the decompile shows none): the flag is
-- handed to IsoGridSquare.removeCorpse, and vanilla's own caller passes true
local function bodyItem(body) return body:becomeCorpseItem(true) end
local function freeWeight(c) return c:getAvailableWeightCapacity() end
local function fits(c)
    local ok, w = pcall(freeWeight, c)
    return ok and B().corpseFits(w)
end
local function addTo(c, item) c:AddItem(item) end
local function statics(sq) return sq:getStaticMovingObjects() end

-- pickSection(car, lu) -> i, container : the nearest hold section with room for a corpse
local function pickSection(car, lu)
    if not (RR.CarHold and RR.CarHold.containers and RR.Hold and RR.Hold.sectionU) then return nil end
    local ok, list = pcall(RR.CarHold.containers, car.u)
    if not ok or type(list) ~= "table" then return nil end
    local n = 0
    for k in pairs(list) do if type(k) == "number" and k > n then n = k end end
    for _, i in ipairs(B().sectionOrder(car.g, n, lu, RR.Hold.sectionU)) do
        local c = list[i]
        if c and fits(c) then return i, c end
    end
    return nil
end

-- findBody(x, y) -> the IsoDeadBody nearest (x, y), within a tile, on level 0
local function findBody(x, y)
    local best, bd = nil, nil
    local cell = getCell()
    for dx = -1, 1 do
        for dy = -1, 1 do
            local sq = cell and cell:getGridSquare(math.floor(x) + dx, math.floor(y) + dy, 0)
            local ok, objs = false, nil
            if sq then ok, objs = pcall(statics, sq) end
            if ok and objs then
                for k = 0, objs:size() - 1 do
                    local o = objs:get(k)
                    if o and instanceof(o, "IsoDeadBody") then
                        local d = (o:getX() - x) ^ 2 + (o:getY() - y) ^ 2
                        if d <= 1.0 and (not bd or d < bd) then best, bd = o, d end
                    end
                end
            end
        end
    end
    return best
end

-- tickDying(z, b, car, dt) -> true while the record is still needed (dying, or the body lingering)
function Bo.tickDying(z, b, car, dt)
    local I, rule = Int(), B()
    -- a caboose (2026-10-15, owner): the body LIES on the floor while the car stands; it goes into
    -- the hold when the car moves off (RR_EndBoarders.stowFloor), not when it dies
    if not b.dying and car and car.stowLater then
        b.dying = { t = 0, later = true, x = z:getX(), y = z:getY() }
    end
    if not b.dying and car and RR.MPClient then
        -- 5d: on a server the hold is the server's -- it is asked to take the body (`carcorpse`)
        -- once the body lies there; with CORPSE_TO_HOLD off the body is left where it falls
        if not Bo.CORPSE_TO_HOLD then return false end
        b.dying = { t = 0, mp = true, x = z:getX(), y = z:getY() }
    end
    if not b.dying then
        if not car then return false end
        local lu = I.toLocal(car.pose, z:getX(), z:getY())
        local i, c = nil, nil
        if Bo.CORPSE_TO_HOLD then i, c = pickSection(car, lu) end
        if not c then
            if Bo.DEATH_DROP then pcall(Bo.dropDead, z, b, car) end
            return false
        end
        b.dying = { t = 0, sec = i, c = c, x = z:getX(), y = z:getY() }
    end
    local d = b.dying
    d.t = d.t + dt
    if not d.gone then
        local okE, here = pcall(existsNow, z)
        if okE and here then
            -- still the dying zombie: its death animation plays out ON the floor
            if car then hold(z, (car.pose.z or 0) + b.g.deckZ) end
            d.x, d.y = z:getX(), z:getY()
            if d.t < rule.C.CORPSE_MAX then return true end
            Bo.stats.stowFailed = Bo.stats.stowFailed + 1
            say("zombie killed on car %s's deck -- no body after %.1f s, let go", tostring(b.carId), d.t)
            return false
        end
        -- it has become a body: never touch the zombie object again (the engine pools them)
        d.gone = true
    end
    if not d.body then
        d.body = findBody(d.x, d.y)
        d.since = 0
        if not d.body then return d.t < rule.C.CORPSE_MAX + 2 end
    end
    if d.later then
        -- it died as the car moved off (the edge is already past): the floor is put away now --
        -- by the floor's own scan, since findBody may have found an older body on the ground
        local mc = car
        if not mc and Bo.anyCar then mc = Bo.anyCar(b.carId) end
        if mc and mc.standing == false then
            local sf = mc.stowFloor or (RR.EndBoarders and RR.EndBoarders.stowFloor)
            if sf then sf(mc, mc.pose, d.body); return false end
        end
        Bo.stats.onFloor = (Bo.stats.onFloor or 0) + 1
        say("zombie killed on car %s -- its body lies on the floor until the car moves", tostring(b.carId))
        return false
    end
    d.since = (d.since or 0) + dt
    if d.since < rule.C.CORPSE_LINGER then return true end
    if d.mp then
        local p = getPlayer()
        if p then
            sendClientCommand(p, "RailroaderMP", "carcorpse", { car = b.carId, x = d.x, y = d.y })
            Bo.stats.stowAsked = (Bo.stats.stowAsked or 0) + 1
            say("zombie killed on car %s's deck -- the server is asked to put its body into the hold", tostring(b.carId))
        end
        return false
    end
    if not fits(d.c) and car then
        local lu = I.toLocal(car.pose, d.x, d.y)
        d.sec, d.c = pickSection(car, lu)
    end
    if not d.c then
        Bo.stats.stowFailed = Bo.stats.stowFailed + 1
        say("zombie killed on car %s's deck -- the hold is full, the body stays on the deck", tostring(b.carId))
        return false
    end
    local ok, item = pcall(bodyItem, d.body)
    if ok and item then
        pcall(addTo, d.c, item)
        Bo.stats.stowed = Bo.stats.stowed + 1
        say("zombie killed on car %s's deck -- its body into hold section %d", tostring(b.carId), d.sec)
    else
        Bo.stats.stowFailed = Bo.stats.stowFailed + 1
        say("zombie killed on car %s's deck -- the body would not become an item", tostring(b.carId))
    end
    return false
end

-- bodyBuffer(car) -> the car's hidden body buffer (a caboose: RR_CabooseFixClient.bodiesFor), or nil
Bo.BODY_BUFFER = true
local function bodyBuffer(car, make)
    if not (Bo.BODY_BUFFER and car and car.id ~= nil) then return nil end
    local I = Int()
    if car.g and I and I.isEnd and I.isEnd(car.g) then
        local F = RR.CabooseFixClient
        if not (F and F.bodiesFor) then return nil end
        local ok, c = pcall(F.bodiesFor, car.id)
        return ok and c or nil
    end
    -- a boxcar: its own buffer object, made only when there is something to put in it (RR_BodyBuffer)
    local BB = RR.BodyBuffer
    if not (BB and BB.get) then return nil end
    local ok, c = pcall(BB.get, car, make)
    return ok and c or nil
end

-- a corpse item's modData key (a SAVE FORMAT): the car whose floor it was taken off as the car moved
-- off, plus rrFloorU / rrFloorW where on that floor it lay
Bo.MD_FLOOR = "rrFloorBody"

-- unstowBodies(car) -> n: the car stands again -- every body this file took off its floor goes back
-- where it lay (owner, 2026-10-15). Singleplayer only (the hold is the server's in multiplayer).
-- false when the hold could not be reached yet (its ground not loaded): try again later.
local function itemsOf(c) return c:getItems() end
local function mdOf(it) return it:getModData() end
local function takeOut(c, it) c:DoRemoveItem(it) end
local function putDown(sq, it, fx, fy) return sq:tryAddCorpseToWorld(it, fx, fy) end
local backScratch = {}
function Bo.unstowBodies(car)
    if RR.MPClient then return 0 end
    if not (RR.CarHold and RR.CarHold.containers) then return 0 end
    local I = Int()
    -- the caboose's body buffer first, then the hold (a body stowed before the buffer existed)
    local all = {}
    local buf = bodyBuffer(car, false)
    if buf then all[#all + 1] = buf end
    local ok, list = pcall(RR.CarHold.containers, car.u)
    if ok and type(list) == "table" then
        for _, c in pairs(list) do all[#all + 1] = c end
    elseif not buf then
        return false
    end
    for k = #backScratch, 1, -1 do backScratch[k] = nil end
    local seenC, seenI = {}, {}
    for _, c in ipairs(all) do
        if not seenC[c] then
            seenC[c] = true
            local okI, items = pcall(itemsOf, c)
            for k = 0, (okI and items and items:size() or 0) - 1 do
                local it = items:get(k)
                local okM, md = pcall(mdOf, it)
                if okM and md and md[Bo.MD_FLOOR] == car.id and not seenI[it] then
                    seenI[it] = true
                    backScratch[#backScratch + 1] = { c, it, md }
                end
            end
        end
    end
    local n = 0
    for _, e in ipairs(backScratch) do
        local c, it, md = e[1], e[2], e[3]
        local u, w = tonumber(md.rrFloorU) or 0, tonumber(md.rrFloorW) or 0
        local x, y = I.toWorld(car.pose, u, w)
        local sq = getCell() and getCell():getGridSquare(math.floor(x), math.floor(y), math.floor(car.pose.z or 0))
        if sq then
            md[Bo.MD_FLOOR], md.rrFloorU, md.rrFloorW = nil, nil, nil
            pcall(takeOut, c, it)
            local okB, body = pcall(putDown, sq, it, x - math.floor(x), y - math.floor(y))
            if okB and body then
                -- tryAddCorpseToWorld stands it on the square's own height: the ground
                pcall(function() body:setZ(I.standZ(car.g, car.pose, u, w)) end)
                n = n + 1
            else
                pcall(addTo, c, it)            -- could not be laid down: back into the hold
            end
        end
    end
    for k = #backScratch, 1, -1 do backScratch[k] = nil end
    -- a boxcar's buffer object goes once it is empty (a car with no bodies aboard costs nothing)
    if buf and RR.BodyBuffer and RR.BodyBuffer.release and not (car.g and Int().isEnd(car.g)) then
        pcall(RR.BodyBuffer.release, car)
    end
    if n > 0 then
        Bo.stats.unstowed = (Bo.stats.unstowed or 0) + n
        say("car %s stands -- %d body(ies) back out of the hold onto its floor", tostring(car.id), n)
    end
    return n
end

-- stowBody(car, body) -> true when the body went into the hold (or, on a server, was asked for):
-- a body lying on a car's floor, put away when the car moves off (RR_EndBoarders). car = { u, g,
-- pose, id }. No room: it is laid on the ground under where it lay, never left floating at deck
-- height over a car that is leaving.
function Bo.stowBody(car, body)
    local I = Int()
    local x, y = body:getX(), body:getY()
    if RR.MPClient then
        local p = getPlayer()
        if not (p and Bo.CORPSE_TO_HOLD) then return false end
        sendClientCommand(p, "RailroaderMP", "carcorpse", { car = car.id, x = x, y = y })
        Bo.stats.stowAsked = (Bo.stats.stowAsked or 0) + 1
        say("car %s moved off -- the server is asked to put the body on its floor into the hold", tostring(car.id))
        return true
    end
    local lu = I.toLocal(car.pose, x, y)
    local sec, c = nil, nil
    -- a caboose: its own hidden body buffer, no capacity, nobody's to open (RR_CabooseFixClient)
    local buf = bodyBuffer(car, true)
    if buf then sec, c = "buffer", buf
    elseif Bo.CORPSE_TO_HOLD then sec, c = pickSection(car, lu) end
    if c then
        local ok, item = pcall(bodyItem, body)
        if ok and item then
            -- marked: it goes back to this spot on the floor when the car stands (RR_EndBoarders.unstowFloor)
            pcall(function()
                local md = item:getModData()
                local fu, fw = lu, select(2, I.toLocal(car.pose, x, y))
                -- a caboose's body that lay past the wall goes back INSIDE (RR_EndBoard.bodyPoint, run 4 #10)
                if car.isEnd and car.g and RR.EndBoard and RR.EndBoard.bodyPoint then
                    fu, fw = RR.EndBoard.bodyPoint(car.g, fu, fw)
                end
                md[Bo.MD_FLOOR] = car.id
                md.rrFloorU, md.rrFloorW = fu, fw
            end)
            pcall(addTo, c, item)
            Bo.stats.stowed = Bo.stats.stowed + 1
            if buf then Bo.stats.buffered = (Bo.stats.buffered or 0) + 1 end
            say("car %s moved off -- the body on its floor into %s", tostring(car.id),
                buf and "its body buffer" or ("hold section " .. tostring(sec)))
            return true
        end
    end
    pcall(function() body:setZ(car.pose.z or 0) end)
    Bo.stats.stowFailed = Bo.stats.stowFailed + 1
    say("car %s moved off -- no room in the hold, the body on its floor is laid on the ground", tostring(car.id))
    return false
end

-- A BOXCAR, THE SAME (owner, 2026-10-15): a zombie killed on the deck LIES there while the car stands;
-- as it moves off every body on the deck goes into the car's hidden buffer (RR_BodyBuffer), and back
-- where it lay when it stands. Singleplayer (on a server the server takes it into the hold, 5d).
Bo.STOW_ON_MOVE = true
Bo.allCars = {}                 -- every boxcar near the player this tick, standing or not
Bo.wasStanding = {}
Bo.standPose = {}
Bo.unstowPending = {}
local deckScratch = {}
local recScratch = {}
local function staticsOfSq(sq) return sq:getStaticMovingObjects() end
-- stowFloorBox(car, pose): every body lying on this boxcar's deck (by the pose it stood at) -> its buffer
function Bo.stowFloorBox(car, pose)
    local I = Int()
    for k = #deckScratch, 1, -1 do deckScratch[k] = nil end
    local cell = getCell()
    local lz = math.floor(pose.z or 0)
    local r = math.ceil((car.g.halfLen or 6) + 1)
    local cx, cy = math.floor(pose.x), math.floor(pose.y)
    for dx = -r, r do
        for dy = -r, r do
            local sq = cell and cell:getGridSquare(cx + dx, cy + dy, lz)
            local ok, objs = false, nil
            if sq then ok, objs = pcall(staticsOfSq, sq) end
            for k = 0, (ok and objs and objs:size() or 0) - 1 do
                local o = objs:get(k)
                if o and instanceof(o, "IsoDeadBody") and (tonumber(o:getZ()) or 0) > (pose.z or 0) + 0.2 then
                    local lu, lw = I.toLocal(pose, o:getX(), o:getY())
                    if I.inside(car.g, lu, lw) then deckScratch[#deckScratch + 1] = o end
                end
            end
        end
    end
    local n = 0
    for _, o in ipairs(deckScratch) do
        local okS, done = pcall(Bo.stowBody, car, o)
        if okS and done then n = n + 1 end
    end
    for k = #deckScratch, 1, -1 do deckScratch[k] = nil end
    if n > 0 then Bo.stats.stowedOnMove = (Bo.stats.stowedOnMove or 0) + n end
    return n
end
function Bo.anyCar(id)
    for _, c in ipairs(Bo.allCars) do if c.id == id then return c end end
    return nil
end
-- tickFloors(px, py, now): the boxcars' edges -- moving off stows the deck, standing again lays it back
function Bo.tickFloors(px, py, now)
    local list = Bo.allCars
    for k = #list, 1, -1 do list[k] = nil end
    if RR.MPClient or not (RR.Body and RR.Body.records) then return end
    local I = Int()
    RR.Body.records(recScratch)
    for _, rec in ipairs(recScratch) do
        local units = rec.units
        if units then
            local st = standing(rec)
            for i = 1, #units do
                local u = units[i]
                local g = I.geom(u.kind)
                if g and not (I.isEnd and I.isEnd(g)) and u.animal and RR.Cars and RR.Cars.isCar and RR.Cars.isCar(rec, i) then
                    local pose = carPose(u, {})
                    if pose and (pose.x - px) ^ 2 + (pose.y - py) ^ 2 <= Bo.REACH * Bo.REACH then
                        list[#list + 1] = { rec = rec, u = u, g = g, pose = pose, id = u.id, standing = st,
                                            hw = hullW(u), ha = hullA(u), stowFloor = Bo.stowFloorBox }
                    elseif pose and RR.BodyBuffer and RR.BodyBuffer.followFar then
                        -- a far car's buffer still rides while the train rolls, and goes to the window's edge
                        -- toward the car when it stands (RR_Hold.followTile; Drew, 2026-10-26)
                        pcall(RR.BodyBuffer.followFar, rec, u, pose, not st)
                    end
                end
            end
        end
    end
    local BB = RR.BodyBuffer
    if BB and BB.adoptAll then pcall(BB.adoptAll, list) end
    for _, car in ipairs(list) do
        if car.standing then
            Bo.standPose[car.id] = copyPose(car.pose, Bo.standPose[car.id])
            if Bo.wasStanding[car.id] ~= true and Bo.STOW_ON_MOVE then Bo.unstowPending[car.id] = 0 end
            local due = Bo.unstowPending[car.id]
            if due and now >= due then
                local okU, n = pcall(Bo.unstowBodies, car)
                if okU and n ~= false then Bo.unstowPending[car.id] = nil else Bo.unstowPending[car.id] = now + 1000 end
            end
        else
            if Bo.wasStanding[car.id] and Bo.STOW_ON_MOVE then
                Bo.stowFloorBox(car, Bo.standPose[car.id] or car.pose)
            end
            if BB and BB.follow then pcall(BB.follow, car) end
        end
        Bo.wasStanding[car.id] = car.standing
    end
end

local function tickBoard(z, b, list, dt)
    local I, rule = Int(), B()
    -- 5d: a zombie this client no longer owns is its new owner's (adopted there from its geometry)
    if not b.dying and not owned(z) then
        Bo.board[z] = nil
        if suspended[z] then pcall(climbOff, z); suspended[z] = nil end
        Bo.stats.handedOver = (Bo.stats.handedOver or 0) + 1
        return
    end
    local car = findCar(b.carId, list)
    if b.dying or not alive(z) then
        if Bo.tickDying(z, b, car, dt) then return end
        release(z, nil); return
    end
    if not car then release(z, "the car moved or is gone"); return end
    local pose = car.pose
    local zz = z:getZ() or 0
    if zz < (pose.z or 0) + b.g.deckZ - 0.3 then release(z, "no longer on the deck"); return end
    local lp = b.lastPose or pose
    local lu, lw = I.toLocal(lp, z:getX(), z:getY())
    if math.abs(lu) > b.g.halfLen + 2 or math.abs(lw) > b.g.halfWid + 2 then
        release(z, "nowhere near the car"); return
    end
    local g = b.g
    local Cl = RR.CarInteriorClient
    if not doorOpen(car.u, (lw < 0) and -1 or 1) and Cl and Cl.noDoorGeom then g = Cl.noDoorGeom(b.g) end
    local nu, nw, exit = rule.deckRule(g, lu, lw, I)
    if exit and not doorOpen(car.u, exit) then nw = exit * (b.g.halfWid - I.C.BODY_R); exit = nil end
    if exit then
        release(z, "walked out of the doorway")
        say("zombie walked out of car %s's doorway -- it drops to the ground", tostring(b.carId))
        return
    end
    local x, y = I.toWorld(pose, nu, nw)
    if math.abs(x - z:getX()) > 1e-4 or math.abs(y - z:getY()) > 1e-4 then pcall(writeXY, z, x, y) end
    hold(z, (pose.z or 0) + b.g.deckZ)
    b.lastPose = copyPose(pose, b.lastPose)
    -- down on the deck: how long, and the optional cap (vanilla keeps a zombie down while
    -- someone stands on it -- ZombieOnGroundState:100, IsoGameCharacter.isBeingSteppedOn)
    local okF, down = pcall(isOnFloor, z)
    local okC, crawl = pcall(isCrawling, z)
    if okF and down and not (okC and crawl) then
        b.down = (b.down or 0) + dt
        local cap = rule.C.MAX_DOWN or 0
        if cap > 0 and b.down > cap then
            if not b.forced then Bo.stats.forcedUp = Bo.stats.forcedUp + 1; b.forced = true end
            pcall(upNow, z)
        end
        local logAt = rule.C.DOWN_LOG or 0
        if logAt > 0 and b.down > logAt and not b.logged then
            b.logged = true
            local okS, st = pcall(stateOf, z)
            local okT, tm = pcall(timerOf, z)
            local okO, on = pcall(steppedOn, z)
            local who, dist = whyDown(z)
            say("a boarder has been down %.1f s: state %s, reanimateTimer %s, steppedOn=%s, nearest standing: %s at %.2f tiles%s",
                b.down, okS and st or "?", okT and string.format("%.1f", tm) or "?", tostring(okO and on),
                who, dist, b.forced and " (timer already zeroed by MAX_DOWN)" or "")
        end
    else
        if b.down and b.down > 0 then b.lastDown = b.down end
        b.down = 0
        b.logged, b.forced = nil, nil
    end
end

-- claims(z): the hull clamp (RR_Collider) must leave this zombie alone -- on a deck, or held at
-- an open doorway's sill by this file
function Bo.claims(z)
    local bd = Bo.board[z]
    if bd and bd.dying and bd.dying.gone then return false end   -- a pooled object, not ours now
    if Bo.claimed[z] == true or bd ~= nil then return true end
    -- Task 3.F phase 8: a zombie on a caboose (its stairs, platforms, cabin) is RR_EndBoarders'
    local EBo = RR.EndBoarders
    if EBo ~= nil and EBo.claims ~= nil and EBo.claims(z) == true then return true end
    -- Task 3.H W5: a zombie on HER (her ladders, walkways, landings, cab), or being taken round her plating
    local LBo = RR.LocoBoarders
    return LBo ~= nil and LBo.claims ~= nil and LBo.claims(z) == true
end

-- the tick --------------------------------------------------------------------------------------
local lastMs = nil
local doorCount = {}

-- busy(): a zombie of ours is in flight (boarding, gravity switched off, a body being lifted) -- the
-- tick must run to finish it even with no train near (RR_Near). Kahlua has no next(): a pairs() that
-- returns on its first key is the same test.
function Bo.busy()
    if Bo.grabbed ~= nil or Bo.aboardP ~= nil then return true end
    for _ in pairs(Bo.board) do return true end
    for _ in pairs(suspended) do return true end
    return false
end

function Bo.tick()
    -- nothing of ours near any player (RR_Near, 2026-11-04): no car to board, no floor to watch
    local N = RR.Near
    if N and N.idle() and not Bo.busy() then lastMs = nil; return end
    if blocked() or not (B() and Int()) then return end
    local now = getTimestampMs and getTimestampMs() or 0
    local dt = lastMs and math.max(0, math.min(0.1, (now - lastMs) / 1000)) or 0
    lastMs = now
    -- gravity back on before the render (it was switched off for the zombie's own update)
    for z in pairs(suspended) do pcall(climbOff, z); suspended[z] = nil end
    local p = getPlayer()
    if not p then return end
    Bo.liftGrabbed(p)
    if not Bo.enabled then
        for z in pairs(Bo.board) do release(z, nil) end
        Bo.claimed, Bo.press = {}, {}
        return
    end
    clock = clock + dt
    local P = RR.Prof
    local timed = P and P._hooked and P.enabled
    local t = timed and P.now() or nil
    pcall(Bo.tickFloors, p:getX(), p:getY(), now)
    if timed then P.add("boxcar/floors", t); t = P.now() end
    local I, b = Int(), B()
    local list = cars(p:getX(), p:getY())
    if timed then P.add("boxcar/cars", t); t = P.now() end
    for z in pairs(Bo.claimed) do Bo.claimed[z] = nil end
    for z, bd in pairs(Bo.board) do tickBoard(z, bd, list, dt) end
    if #list == 0 then Bo.press = {}; return end

    local Cl = RR.CarInteriorClient
    local manCar = Cl and Cl.cur and Cl.cur.id or nil
    -- the tick's one snapshot (RR_ZombieSnap), and a zombie near none of these cars is dropped in
    -- arithmetic BEFORE alive()/owned() -- two pcalls each, per zombie in the cell, per frame
    -- (player report 2026-10-27)
    local sn, sobjs, sxs, sys
    if RR.ZombieSnap then sn, sobjs, sxs, sys = RR.ZombieSnap.get() end
    local zlist = nil
    if not sn then
        pcall(function() zlist = getCell():getZombieList() end)
        if not zlist then return end
    end
    for k in pairs(doorCount) do doorCount[k] = nil end
    local pressing, biting = {}, {}
    for k in pairs(Bo.steering) do Bo.steering[k] = nil end
    -- a car gives a zombie beside it work only through an OPEN door, or a steer round the plating to
    -- one (the man inside it, or any car on a server); a car shut and empty gives work only to a zombie
    -- standing at its deck's height (a reload's boarder). Everyone else near a shut car is dropped here,
    -- before alive()/owned() (2026-10-27: the depot's shut boxcars cost ~4 ms a frame of exactly that)
    -- and at a car whose only work is an open door, only a zombie IN that doorway's band has any
    -- (b.inDoorway, the walk's own test below): the rest round an open car are dropped too (2026-10-27,
    -- the depot's two open boxcars still cost ~3.7 ms a frame after the shut-car cull)
    for _, car in ipairs(list) do
        car._steer = (b.C.STEER and (manCar == car.u.id or RR.MPClient ~= nil)) or false
        car._oR = doorOpen(car.u, 1)
        car._oL = doorOpen(car.u, -1)
    end
    local szs = sn and RR.ZombieSnap.zs or nil
    local first, last = 0, (zlist and zlist:size() or 0) - 1
    if sn then first, last = 1, sn end
    for k = first, last do
        local z
        if sn then
            local sx, sy, sz = sxs[k], sys[k], szs[k] or 0
            for _, car in ipairs(list) do
                local reach = car.g.halfLen + car.hw + 1
                local dx, dy = sx - car.pose.x, sy - car.pose.y
                if dx * dx + dy * dy <= reach * reach then
                    if car._steer or math.abs(sz - ((car.pose.z or 0) + car.g.deckZ)) < 0.2 then
                        z = sobjs[k]; break
                    end
                    if car._oR or car._oL then
                        local lu, lw = I.toLocal(car.pose, sx, sy)
                        local side = b.inDoorway(car.g, lu, lw, car.hw, I.C.BODY_R)
                        if (side == 1 and car._oR) or (side == -1 and car._oL) then
                            z = sobjs[k]; break
                        end
                    end
                end
            end
        else
            z = zlist:get(k)
        end
        if z and not Bo.board[z] and alive(z) and owned(z) then
            local zx, zy, zz = z:getX(), z:getY(), z:getZ() or 0
            for _, car in ipairs(list) do
                local pose = car.pose
                local dx, dy = zx - pose.x, zy - pose.y
                local reach = car.g.halfLen + car.hw + 1
                if dx * dx + dy * dy <= reach * reach then
                    local lu, lw = I.toLocal(pose, zx, zy)
                    local fz = zz - math.floor(zz)
                    local deck = (pose.z or 0) + car.g.deckZ
                    if math.abs(zz - deck) < 0.2 and fz > 0.3 and fz < 0.7 and b.onDeck(car.g, lu, lw, I.C.BODY_R) then
                        -- on the deck with nothing holding it: a reload, or a slip -- adopt it
                        Bo.board[z] = { carId = car.u.id, g = car.g, lastPose = copyPose(pose) }
                        Bo.stats.adopted = Bo.stats.adopted + 1
                        break
                    end
                    if math.abs(zz - (pose.z or 0)) < 0.3 then
                        local side = b.inDoorway(car.g, lu, lw, car.hw, I.C.BODY_R)
                        if side and doorOpen(car.u, side) then
                            Bo.claimed[z] = true
                            local nw = b.sillClamp(car.g, lw)
                            if nw ~= lw then
                                local x, y = I.toWorld(pose, lu, nw)
                                pcall(writeXY, z, x, y)
                                lw = nw
                            end
                            local key = tostring(car.u.id) .. ":" .. side
                            doorCount[key] = (doorCount[key] or 0) + 1
                            local okT, target = pcall(getTarget, z)
                            if okT and targetIn(target, car, p, manCar) then
                                pressing[#pressing + 1] = { z = z, car = car, side = side, lu = lu, lw = lw, key = key }
                                -- the bite is this client's only for ITS player (5d, audit Z5)
                                if target == p then biting[#biting + 1] = z end
                            end
                            break
                        end
                        -- not at a doorway: pressed against the plating while chasing a man inside?
                        if b.C.STEER and (manCar == car.u.id or RR.MPClient) and b.atOutline(car.ha, car.hw, lu, lw) then
                            local okT, target = pcall(getTarget, z)
                            local okF, fl = pcall(isOnFloor, z)
                            if okT and targetIn(target, car, p, manCar) and not (okF and fl) then
                                if Bo.steer(z, car, lu, lw, dt) then break end
                            end
                        end
                    end
                end
            end
        end
    end

    if timed then P.add("boxcar/zombie walk", t); t = P.now() end
    -- the tries
    local keep = {}
    for _, e in ipairs(pressing) do
        local z = e.z
        local st = Bo.press[z]
        if not st or st.carId ~= e.car.u.id or st.side ~= e.side then
            st = { carId = e.car.u.id, side = e.side, t = 0, sinceTry = nil }
        end
        st.t = st.t + dt
        st.out = 0
        if st.sinceTry then st.sinceTry = st.sinceTry + dt end
        keep[z] = st
        if b.tryDue(st.t, st.sinceTry) then
            local onDeck = 0
            for _, bd in pairs(Bo.board) do if bd.carId == e.car.u.id then onDeck = onDeck + 1 end end
            local last = Bo.doorLast[e.key]
            if b.doorFree(last and (clock - last) or nil, onDeck) then
                st.sinceTry = 0
                Bo.stats.tries = Bo.stats.tries + 1
                local chance = b.tryChance((doorCount[e.key] or 1) - 1, zombieCtx(z))
                st.lastChance = chance
                if rnd() < chance then
                    keep[z] = nil
                    Bo.land(z, e.car, e.side, e.lu, e.lw, p, string.format("roll under %.2f", chance))
                end
            end
        end
    end
    -- a zombie jostled out of the band keeps its timer for PRESS_GRACE
    for z, st in pairs(Bo.press) do
        if keep[z] == nil and not Bo.board[z] then
            st.out = (st.out or 0) + dt
            if b.keepPress(st.out) and alive(z) then keep[z] = st end
        end
    end
    Bo.press = keep
    Bo.tickBites(p, biting, dt)
    if timed then P.add("boxcar/tries+bites", t) end
end

-- round to the door ------------------------------------------------------------------------------
local steerTargets = {}
local function faceWorld(z, dx, dy) z:setForwardDirection(dx, dy) end

-- steer(z, car, lu, lw, dt): slide a zombie pressed against the car along its outline towards the
-- nearest open doorway. true when it was moved.
function Bo.steer(z, car, lu, lw, dt)
    local I, b = Int(), B()
    for k = #steerTargets, 1, -1 do steerTargets[k] = nil end
    for _, side in ipairs({ 1, -1 }) do
        if doorOpen(car.u, side) then
            for _, d in ipairs(car.g.doors or {}) do
                steerTargets[#steerTargets + 1] = { d.c or 0, side * car.hw }
            end
        end
    end
    if #steerTargets == 0 then return false end
    local okS, st = pcall(speedType, z)
    local v = b.steerSpeed(okS and st or 3)
    local nu, nw, du, dw = b.steer(car.ha, car.hw, lu, lw, steerTargets, v * dt)
    if not nu then return false end
    local pose = car.pose
    local x, y = I.toWorld(pose, nu, nw)
    pcall(writeXY, z, x, y)
    if du ~= 0 or dw ~= 0 then
        local fx = du * pose.dirX + dw * pose.dirY
        local fy = du * pose.dirY - dw * pose.dirX
        pcall(faceWorld, z, fx, fy)
    end
    Bo.steering[z] = true
    Bo.stats.steered = Bo.stats.steered + 1
    return true
end

local function removeObj(sq, o) sq:RemoveTileObject(o) end

-- strays: an invisible thump target left in a save by the banging taken out on 2026-09-26
local function specials(sq) return sq:getSpecialObjects() end
-- Only objects that already HAVE modData are asked (RR.WorldObj.modObjects -- one shared walk per
-- square): getModData() CREATES a table on an object with none, and this ran on every door and window
-- of every square streamed in, with a closure each (perf, 2026-10-27). A thump target was a special
-- object and always carried its tag, so it is still found.
local function thumpTag(o) return o:getModData()[Bo.MD_THUMP] == true end
function Bo.onLoadSquare(sq)
    if not sq then return end
    local doomed = nil
    if RR.WorldObj and RR.WorldObj.modObjects then
        for _, o in ipairs(RR.WorldObj.modObjects(sq)) do
            local okM, mine = pcall(thumpTag, o)
            if okM and mine then doomed = doomed or {}; doomed[#doomed + 1] = o end
        end
    else
        local ok, list = pcall(specials, sq)
        if not ok or not list then return end
        for k = list:size() - 1, 0, -1 do
            local o = list:get(k)
            local okM, mine = pcall(thumpTag, o)
            if okM and mine then doomed = doomed or {}; doomed[#doomed + 1] = o end
        end
    end
    if doomed then for _, o in ipairs(doomed) do pcall(removeObj, sq, o) end end
end

-- the bite from the ground -----------------------------------------------------------------------
local function shoving(p) return p:isDoShove() end
local function fwd(c) local v = c:getForwardDirection(); return v:getX(), v:getY() end
local function faceZ(z, dx, dy) z:setForwardDirection(dx, dy) end

local function partIndex(name)
    return BodyPartType.ToIndex(BodyPartType.FromString(name))
end

local function bitePlayer(p, z)
    p:setAttackedBy(z)
    local bd = p:getBodyDamage()
    local name = B().bitePart(rnd())
    local idx = -1
    if name then
        local ok, i = pcall(partIndex, name)
        if ok and type(i) == "number" and i >= 0 then idx = i end
    end
    Bo.lastBitePart = name
    local hurt = bd:AddRandomDamageFromZombie(z, "", idx)
    bd:Update()
    if p:isDead() then p:setHealth(0) end
    return hurt
end

-- tickBites(p, list, dt): `list` = zombies at a sill this tick whose target is on that car's deck
function Bo.tickBites(p, list, dt)
    local b = B()
    local keep = {}
    local okM, manDown = pcall(isOnFloor, p)
    local px, py = p:getX(), p:getY()
    local okS, shove = pcall(shoving, p)
    local okD, fx, fy = pcall(fwd, p)
    for _, z in ipairs(list) do
        if not Bo.board[z] then
            local st = Bo.bite[z] or { inReach = 0, sinceBite = nil }
            local dx, dy = z:getX() - px, z:getY() - py
            local dist = math.sqrt(dx * dx + dy * dy)
            local okZ, zDown = pcall(isOnFloor, z)
            local front = okD and (dx * fx + dy * fy) > 0
            if dist <= b.C.BITE_R then st.inReach = st.inReach + dt else st.inReach = 0 end
            if st.sinceBite then st.sinceBite = st.sinceBite + dt end
            local ctx = { dist = dist, manOnDeck = true, manOnFloor = okM and manDown,
                          zOnFloor = okZ and zDown, shoveFront = okS and shove and front,
                          inReach = st.inReach, sinceBite = st.sinceBite }
            if b.biteOk(ctx) then
                st.sinceBite = 0
                if dist > 1e-3 then pcall(faceZ, z, -dx / dist, -dy / dist) end
                local ok, hurt = pcall(bitePlayer, p, z)
                Bo.stats.bites = Bo.stats.bites + 1
                if ok and hurt then Bo.stats.biteHurt = Bo.stats.biteHurt + 1 end
                if not ok then say("the bite threw: %s", tostring(hurt)) end
            end
            keep[z] = st
        end
    end
    Bo.bite = keep
end

-- OnZombieUpdate: gravity off for a boarder's own update (it fires before updateFalling)
-- A BODY TAKEN OUT OF A CAR'S HOLD (owner, 2026-10-15: lifting a body out of the caboose's floor,
-- the lift was drawn beside the car, outside; once he dragged it, it was inside with him).
-- ISGrabCorpseItem -> IsoGameCharacter.pickUpCorpseItem puts the body on the player's own square by
-- IsoGridSquare.tryAddCorpseToWorld, whose z is the square's apparent z -- the ground, 0.46 of a
-- level under the deck -- and IsoDeadBody.Grappled reanimates it as a zombie for the grapple there;
-- in the iso view a body half a level lower is drawn down-screen, i.e. outside the car. The drag
-- itself carries it at his height. So while the local player stands on a car and holds a grapple
-- target lower than he is, it is lifted to his z (and its gravity is off for its own update).
-- In game (owner, same day) that was not enough: getGrapplingTarget is nil until the grapple is
-- ACCEPTED, part-way through the lift animation, and the body Grappled() reanimates
-- (IsoDeadBody.reanimate: the zombie at the body's x, y, z) falls in its very first update. So any
-- zombie reanimated for the grapple (isReanimatedForGrappleOnly) within LIFT_R of him is held at his
-- height from OnZombieUpdate -- before its updateFalling -- from its first frame.
Bo.LIFT_GRABBED = true
Bo.LIFT_R = 2.5
Bo.grabbed = nil
Bo.aboardP, Bo.aboardZ = nil, nil
local function grappleOf(p) return p:getGrapplingTarget() end
local function grappleOnly(z) return z:isReanimatedForGrappleOnly() end
function Bo.liftGrabbed(p)
    Bo.grabbed = nil
    Bo.aboardP, Bo.aboardZ = nil, nil
    if not (Bo.LIFT_GRABBED and p) then return end
    local Cl = RR.CarInteriorClient
    if not (Cl and Cl.aboardCar) then return end
    local okA, aboard = pcall(Cl.aboardCar, p)
    if not (okA and aboard) then return end
    Bo.aboardP, Bo.aboardZ = p, tonumber(p:getZ()) or 0
    local ok, t = pcall(grappleOf, p)
    if not (ok and t and instanceof(t, "IsoZombie")) then return end
    local pz = tonumber(p:getZ()) or 0
    Bo.grabbed = t
    if (tonumber(t:getZ()) or 0) < pz - 0.02 then
        pcall(writeZ, t, pz)
        Bo.stats.grabLifted = (Bo.stats.grabLifted or 0) + 1
    end
    pcall(zeroFall, t)
end

Bo.zuCalls = 0                -- OnZombieUpdate calls this session (perf: 0 while nothing is boarded)
function Bo.onZombieUpdate(z)
    Bo.zuCalls = Bo.zuCalls + 1
    if z == Bo.grabbed then
        if pcall(climbOn, z) then suspended[z] = true end
        pcall(zeroFall, z)
        return
    end
    -- a body being lifted, before the grapple names it (see liftGrabbed)
    local ap = Bo.aboardP
    if ap and Bo.LIFT_GRABBED and not Bo.board[z] then
        local dx, dy = z:getX() - ap:getX(), z:getY() - ap:getY()
        if dx * dx + dy * dy <= Bo.LIFT_R * Bo.LIFT_R then
            local okG, only = pcall(grappleOnly, z)
            if okG and only then
                if (tonumber(z:getZ()) or 0) < Bo.aboardZ - 0.02 then
                    pcall(writeZ, z, Bo.aboardZ)
                    Bo.stats.grabLifted = (Bo.stats.grabLifted or 0) + 1
                end
                if pcall(climbOn, z) then suspended[z] = true end
                pcall(zeroFall, z)
                        return
            end
        end
    end
    local bd = Bo.board[z]
    if not bd or (bd.dying and bd.dying.gone) then return end
    -- on a client it fires for remote zombies too (IsoZombie.java:3274-3287): only our own
    if RR.MPClient and not owned(z) then return end
    pcall(noRagdoll, z)
    if pcall(climbOn, z) then suspended[z] = true end
    pcall(zeroFall, z)
end

-- force(): the nearest zombie at an open doorway boards now -- to look at the landing
function Bo.force()
    if blocked() or not (B() and Int()) then print("[Railroader] car boarders: not available here"); return false end
    local p = getPlayer()
    if not p then return false end
    local I, b = Int(), B()
    local list = cars(p:getX(), p:getY())
    local zlist = nil
    pcall(function() zlist = getCell():getZombieList() end)
    local best, bd = nil, nil
    for k = 0, (zlist and zlist:size() or 0) - 1 do
        local z = zlist:get(k)
        if z and not Bo.board[z] and alive(z) and owned(z) then
            for _, car in ipairs(list) do
                local lu, lw = I.toLocal(car.pose, z:getX(), z:getY())
                local side = b.inDoorway(car.g, lu, lw, car.hw, I.C.BODY_R)
                if side and doorOpen(car.u, side) then
                    local d = (z:getX() - p:getX()) ^ 2 + (z:getY() - p:getY()) ^ 2
                    if not bd or d < bd then best, bd = { z = z, car = car, side = side, lu = lu, lw = lw }, d end
                end
            end
        end
    end
    if not best then print("[Railroader] car boarders: no zombie stands in front of an open doorway"); return false end
    Bo.stats.forced = Bo.stats.forced + 1
    Bo.land(best.z, best.car, best.side, best.lu, best.lw, p, "forced from the console")
    return true
end

function Bo.report()
    local b = B()
    print("[Railroader] car boarders: enabled=" .. tostring(Bo.enabled) .. "  blocked=" .. tostring(blocked())
          .. "  landing=" .. tostring(Bo.LAND_MODE))
    print("  cost: OnZombieUpdate calls this session " .. tostring(Bo.zuCalls))
    if not b then print("  (RR_CarBoard not loaded)"); return end
    local ctx = {}
    sandboxCtx(ctx)
    print(string.format("  factor on every try: %.2f (sprinter %.2f) -- %s",
        b.share(ctx), b.share({ cognition = ctx.cognition, doorPct = ctx.doorPct, sprinter = true }),
        tonumber(b.C.SHARE) and ("RR.CarBoard.C.SHARE = " .. tostring(b.C.SHARE))
            or ("by sandbox cognition " .. tostring(ctx.cognition) .. ", door-opening " .. tostring(ctx.doorPct) .. "%")))
    print(string.format("  doorway band: %s; timer PRESS_MIN %.1f s, then a try every %.1f s; out of the band for %.1f s resets it",
        tonumber(b.C.BAND_WIDTH) and string.format("%.2f tiles (BAND_WIDTH)", b.C.BAND_WIDTH)
            or "the door less a body radius each side (boxcar 2.53 tiles)",
        b.C.PRESS_MIN, b.C.TRY_EVERY, b.C.PRESS_GRACE or 0))
    local s = Bo.stats
    print(string.format("  tries %d, boarded %d (forced %d), tackles %d, crawlers %d, walked out %d, adopted after load %d",
        s.tries, s.boarded, s.forced, s.tackles, s.crawlers, s.exits, s.adopted))
    if RR.MPClient then
        print(string.format("  multiplayer: MP=%s -- only zombies THIS client owns; handed to another owner %d; bodies asked of the server's hold %d",
            tostring(Bo.MP), s.handedOver or 0, s.stowAsked or 0))
    end
    local nBite = 0
    for _ in pairs(Bo.bite) do nBite = nBite + 1 end
    print(string.format("  bites from the ground %d (%d did damage); at a sill in reach now %d; BITE_R %.2f every %.1f s; last on %s",
        s.bites, s.biteHurt, nBite, b.C.BITE_R, b.C.BITE_EVERY, tostring(Bo.lastBitePart)))
    print(string.format("  floor edge: a zombie stands %.2f off it, drops %.2f past it; lands %.2f inside the wall line (MAX_DOWN %.1f s, 0 = vanilla)",
        b.C.ZOMBIE_R, b.C.EDGE_OUT, b.C.LAND_DEPTH, b.C.MAX_DOWN or 0))
    print(string.format("  killed on a deck: into the hold %d (failed %d, CORPSE_TO_HOLD=%s), laid outside a doorway %d (DEATH_DROP=%s); getup timers zeroed by MAX_DOWN: %d",
        s.stowed, s.stowFailed, tostring(Bo.CORPSE_TO_HOLD), s.deathDrops, tostring(Bo.DEATH_DROP), s.forcedUp))
    print(string.format("  physics hit reactions (ragdoll) refused on a car's floor: %d (NO_RAGDOLL=%s)",
        s.ragdollRefused or 0, tostring(Bo.NO_RAGDOLL)))
    local nSteer = 0
    for _ in pairs(Bo.steering) do nSteer = nSteer + 1 end
    print(string.format("  round to the door: STEER=%s, %d zombie(s) being led along the car now, %d steered ticks so far",
        tostring(b.C.STEER), nSteer, s.steered))
    local nClaim, nPress, nBoard = 0, 0, 0
    for _ in pairs(Bo.claimed) do nClaim = nClaim + 1 end
    for _ in pairs(Bo.press) do nPress = nPress + 1 end
    print("  now: held at a sill " .. nClaim)
    for z, st in pairs(Bo.press) do
        print(string.format("    pressing at car %s side %d for %.1f s, last try's chance %s", tostring(st.carId), st.side, st.t,
            st.lastChance and string.format("%.3f", st.lastChance) or "(none yet)"))
    end
    for z, bd in pairs(Bo.board) do
        nBoard = nBoard + 1
        local st = ""
        pcall(function()
            st = string.format("z=%.3f onFloor=%s crawling=%s falling=%s down %.1f s (last spell %.1f s) steppedOn=%s reanimateTimer=%.1f state %s",
                z:getZ(), tostring(z:isOnFloor()), tostring(z:isCrawling()), tostring(z:isFalling()),
                bd.down or 0, bd.lastDown or 0, tostring(z:isBeingSteppedOn()), z:getReanimateTimer(),
                stateOf(z))
            local who, dist = whyDown(z)
            st = st .. string.format(", nearest standing: %s at %.2f", who, dist)
        end)
        print("    ON the deck of car " .. tostring(bd.carId) .. ": " .. st)
    end
    print(string.format("  on decks: %d, pressing (target inside): %d", nBoard, nPress))
    local l = Bo.last
    if l then
        print(string.format("  last landing: car %s side %d, stepped %.2f tiles (w %.2f -> %.2f), %s, tackle=%s crawler=%s, mode %s",
            tostring(l.car), l.side, l.shift, l.fromW, l.toW, tostring(l.why), tostring(l.tackled),
            tostring(l.crawler), tostring(l.mode)))
    end
end

-- the helpers RR_EndBoarders (the caboose, Task 3.F phase 8) shares rather than copies -- one
-- landing recipe, one fall reset, one bite, one corpse path
Bo.h = { owned = owned, alive = alive, writeXY = writeXY, writeZ = writeZ, zeroFall = zeroFall,
         hold = hold, lieDown = lieDown, climbOn = climbOn, climbOff = climbOff, isOnFloor = isOnFloor,
         isCrawling = isCrawling, getTarget = getTarget, pickSection = pickSection, rnd = rnd,
         sandboxCtx = sandboxCtx, carPose = carPose, copyPose = copyPose, hullW = hullW, hullA = hullA,
         partIndex = partIndex, speedType = speedType, noRagdoll = noRagdoll }

-- OnZombieUpdate only while it has work (RR_EventGate): Bo.onZombieUpdate touches a zombie only if it
-- is grabbed, boarded, or the player is aboard a car (the lift hold). zuSync runs after Bo.tick.
-- (no next(): Kahlua has none -- a pairs() that returns on its first key is the same test)
function Bo.zuWanted()
    if Bo.grabbed ~= nil or Bo.aboardP ~= nil then return true end
    for _ in pairs(Bo.board) do return true end
    return false
end
function Bo.zuSync()
    if RR.EventGate then RR.EventGate.sync("CarBoarders", "OnZombieUpdate", Bo.onZombieUpdate, Bo.zuWanted()) end
end
Events.OnTick.Add(Bo.tick)
if RR.EventGate then
    Events.OnTick.Add(Bo.zuSync)
    RR.EventGate.onSquare("CarBoarders", Bo.onLoadSquare, { modOnly = true })
else
    if Events.OnZombieUpdate then Events.OnZombieUpdate.Add(Bo.onZombieUpdate) end
    if Events.LoadGridsquare then Events.LoadGridsquare.Add(Bo.onLoadSquare) end
end

print("[Railroader] RR_CarBoarders.lua: loaded OK (some zombies climb into a boxcar)")

return Bo
