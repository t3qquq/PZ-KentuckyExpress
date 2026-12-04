--***********************************************************************
-- Railroader / RR_EndBoarders -- ZOMBIES ON A CABOOSE (Task 3.F phase 8, owner 2026-10-13).
--
-- The adapter over the pure RR_EndBoard (the zones, the route, the door rule, the numbers).
-- What the spike read in the decompile (ROLLING_STOCK_DESIGN 16.12): vanilla never lifts a zombie
-- off level 0 without a stair or a sloped tile, walks it to the level-0 square under a man on the
-- deck, and drops it again through updateFalling -- so a zombie on the caboose is LED:
--
--   * ROUND TO THE STAIR -- a zombie chasing a man on the caboose and pressed against its plating is
--     slid along the outline to the nearest stair's foot (RR_CarBoard.steer, the boxcar's own lead),
--   * UP AND IN -- from the foot (the mouth) it is moved along RR_EndBoard.next's chain -- the stair's
--     top, the platform, the doorway, the cabin -- at its own pace (slower on a stair), facing the
--     way it goes, z on the ramp (RR_CarInterior.zoneHeight), gravity off for its own update
--     (OnZombieUpdate fires before updateFalling). Once it is where its man is (in the cabin with
--     nothing between them) its own walk takes over, held in the zones; vanilla's attack works at
--     |dz| < 0.2. A man higher or lower on a stair than that is bitten by our own bite
--     (vanilla's AddRandomDamageFromZombie, legs from below).
--   * A SHUT END DOOR -- it presses the door's face. SINGLEPLAYER: after PRESS_MIN a personal roll
--     against the sandbox (RR_EndBoard.opens; kept on the zombie as rrDoorRoll) opens it through the
--     player's own door path. ON A SERVER the server decides (RR_ServerEndBoard). Every one pressing
--     BANGS on it (vanilla's metal thump, on every client that sees it; the noise is SP's here and
--     the server's there).
--   * KILLED -- in the cabin: into the caboose's floor (RR_CarBoarders.tickDying, the boxcar's path);
--     on a platform or a stair: laid on the ground at that stair's foot.
--   * THE CAR MOVES OFF -- on a stair it falls off; in the cabin or on a platform it is put DOWN and
--     RIDES, pinned where it lay, its getup timer held (ZombieOnGroundState); vanilla gets it up once
--     the car stands again. A crawler rides and may bite.
--   * OBSERVERS (multiplayer): a zombie's z goes on the wire as a BYTE (ZombiePacket.realZ, the live
--     jar) -- the server's copy and every other client's stand it at 0. So every client holds a
--     zombie it does not own at the height of the car under it, by the car's geometry: a caboose's
--     zones, a boxcar's walls (that is the 5d boxcar's observer fix too), and a rider latched when
--     the car moved off.
--
--   RR.EndBoarders.report()    the cabooses, the zombies on them, the doors, the counts
--   RR.EndBoarders.enabled     live knob; false = nobody is led, those on a caboose are let go
--   RR.EndBoarders.RIDE        false = every zombie falls off a caboose that moves (no riding)
--   RR.EndBoarders.OBSERVE     false = observers do not hold anybody else's zombies (MP)
--   RR.EndBoarders.BANG        false = silence at a shut door
--***********************************************************************

RR = RR or {}
local EB = {}
RR.EndBoarders = EB

EB.enabled = true
EB.RIDE = true
EB.OBSERVE = true
EB.BANG = true
EB.MP = true
EB.REACH = 40                   -- tiles: cars further than this from the player are not looked at
EB.LOG = true                   -- one line per take-over / let-go (the report says the rest)
EB.CHASE_HEARD = true           -- a zombie at the car with no target goes for the man on the caboose
EB.STEP_OVER = true             -- a zombie lying on the caboose holds nobody up in the queue: the one
                                -- behind walks over it (2026-10-15: a walker held on a lying one kept
                                -- it from ever getting up -- vanilla restarts the getup while stood on)
EB.STEER_CLAIM_MS = 300         -- ms a zombie taken round the plating stays off the hull clamp
EB.QUEUE_HOLD = true            -- a zombie the steer queue holds stays ours, on the outline (not the engine's)
EB.steered = {}                 -- zombie -> EB.now when last taken round the plating
EB.BITE_DZ = 0.2                -- vanilla's own height gate (IsoZombie.java:1097)
-- a zombie killed in the cabin LIES on the floor while the caboose stands and is put into the hold
-- the moment it moves off (owner, 2026-10-15); false = into the hold at once, as before
EB.STOW_ON_MOVE = true
EB.standPose = {}               -- car id -> its pose while it last stood (the bodies lie by it)
-- ...and when it stands again they come back OUT of the hold onto the floor where they lay (owner,
-- 2026-10-15; only the ones taken off the floor -- RR_CarBoarders.MD_FLOOR; singleplayer)
EB.unstowPending = {}           -- car id -> the hold still to be emptied back onto the floor

EB.zed = {}                     -- zombie -> { carId, g, lu, lw, kind, ride, press, dying, ... }
EB.obs = {}                     -- observer latches: zombie -> { carId, u, w }
EB.obsLeft = {}                 -- zombie -> EB.now when its observer latch was let go at a stop
EB.OBS_HOLD_MS = 2000           -- ...and the crush still leaves it alone that long (RR_Crush.ROLL_GRACE 1 s)
EB.bangT = {}                   -- zombie -> s until its next bang
EB.cars = {}                    -- this tick's cabooses (and, for observers, boxcars)
EB.endN = 0                     -- how many of them are cabooses (the tick's walk needs one)
EB.zuCalls = 0                  -- OnZombieUpdate calls this session (perf: 0 while no car is near)
EB.wasStanding = {}             -- car id -> standing last tick
-- THE WATCH (owner, 2026-10-15: zombies reaching a stair "vanish from the game"). Every zombie this
-- file has led is watched until WATCH_S after it is let go; one that leaves the world while ALIVE is
-- printed with everything we last knew of it -- the engine removes a zombie with no square
-- (IsoZombie.java:3052) and virtualises one whose next point is outside the loaded area
-- (IsoMovingObject.java:825), and either looks like this from outside.
EB.WATCH_S = 5
EB.watch = {}                   -- zombie -> { t, x, y, z, nx, ny, mode, kind, car, sq, state, led }
EB.vanished = {}                -- the last few vanishings, for report()
EB.stats = { adopted = 0, steered = 0, led = 0, exits = 0, pressed = 0, opened = 0, bangs = 0,
             rideDown = 0, fellOff = 0, bites = 0, toHold = 0, toGround = 0, handedOver = 0,
             observed = 0, obsLatched = 0 }

local suspended = {}
local lastMs = nil

local function E() return RR.EndBoard end
local function Int() return RR.CarInterior end
local function H() return RR.CarBoarders and RR.CarBoarders.h end

local function blocked()
    if RR.MPClient then return EB.MP == false end
    if RR.MP and RR.MP.blocked and RR.MP.blocked() then return true end
    return false
end

local function say(fmt, ...)
    print("[Railroader] caboose zombies: " .. string.format(fmt, ...))
end

local function owned(z)
    local h = H()
    if h and h.owned then return h.owned(z) end
    return true
end

local function isServerProc() return isServer ~= nil and isServer() == true end

local function standingRec(rec)
    if rec.isCut then return true end
    local v = math.abs(rec.drive and rec.drive.v or 0)
    if RR.MPClient then v = math.max(v, math.abs(tonumber(rec._sV) or 0)) end
    return v < Int().C.V_STAND
end

local function isCarUnit(rec, i)
    return RR.Cars and RR.Cars.isCar and RR.Cars.isCar(rec, i)
end

-- the cars this tick -----------------------------------------------------------------------------
local recs = {}
local function buildCars(px, py)
    local list = EB.cars
    for k = #list, 1, -1 do list[k] = nil end
    EB.endN = 0
    if not (RR.Body and RR.Body.records) then return list end
    local I, Eb, h = Int(), E(), H()
    RR.Body.records(recs)
    for _, rec in ipairs(recs) do
        local units = rec.units
        if units then
            local st = standingRec(rec)
            for i = 1, #units do
                local u = units[i]
                local g = I.geom(u.kind)
                if g and isCarUnit(rec, i) then
                    local pose = h.carPose(u, u._ebPose)
                    if pose then
                        u._ebPose = pose
                        if (pose.x - px) ^ 2 + (pose.y - py) ^ 2 <= EB.REACH * EB.REACH then
                            local isEnd = I.isEnd(g)
                            local op, on = true, true
                            if isEnd then op, on = Eb.endOpen(u); EB.endN = EB.endN + 1 end
                            list[#list + 1] = { rec = rec, i = i, u = u, g = g, pose = pose, id = u.id,
                                                isEnd = isEnd, standing = st, op = op, on = on,
                                                hw = h.hullW(u), ha = h.hullA(u) }
                        end
                    end
                end
            end
        end
    end
    return list
end

local function findCar(id)
    for _, c in ipairs(EB.cars) do if c.id == id then return c end end
    return nil
end

-- carFar(id) -> the car entry for a caboose this client LEADS a zombie on, however far it is from the player
-- (run 4 #10, 2026-10-22). EB.cars holds only the cars within EB.REACH of the player, and a zombie lying on a
-- caboose that rolled out of that radius was let go "the car is gone" at the floor's height -- where it hung.
-- While the record is still on this client the ride goes on. Knob EB.FAR_HOLD (false = the old radius).
EB.FAR_HOLD = true
-- and a NEW owner takes a rider over on the move (owner, 2026-10-22; see the tick). false = only at a stop.
EB.TAKE_MOVING = true
local farRecs = {}
function EB.carFar(id)
    if not (EB.FAR_HOLD and id ~= nil and RR.Body and RR.Body.records) then return nil end
    local I, Eb, h = Int(), E(), H()
    RR.Body.records(farRecs)
    for _, rec in ipairs(farRecs) do
        for i, u in ipairs(rec.units or {}) do
            if u.id == id then
                local g = I.geom(u.kind)
                local pose = g and h.carPose(u, u._ebPose)
                if not (pose and I.isEnd(g)) then return nil end
                u._ebPose = pose
                local op, on = Eb.endOpen(u)
                EB.stats.farHeld = (EB.stats.farHeld or 0) + 1
                return { rec = rec, i = i, u = u, g = g, pose = pose, id = u.id, isEnd = true,
                         standing = standingRec(rec), op = op, on = on, hw = h.hullW(u), ha = h.hullA(u) }
            end
        end
    end
    return nil
end

-- targetOf(z) -> the PERSON this zombie is after, or nil. IsoZombie.spotted takes any live
-- IsoGameCharacter -- animals included -- and every part of our cars is an IsoAnimal (an IsoAnimal IS
-- an IsoPlayer, so the player test alone does not tell them apart). A zombie that flipped its target to
-- a truck or a door for a frame was walked down off the caboose and taken over again the next frame
-- (in game 2026-10-15: dozens of take-over / let-go pairs, three stairs in one frame).
local function isPerson(t)
    if not t then return false end
    if not instanceof then return true end
    return instanceof(t, "IsoPlayer") and not instanceof(t, "IsoAnimal")
end
EB.isPerson = isPerson
local function targetOf(z)
    local h = H()
    local ok, t = pcall(h.getTarget, z)
    if ok and isPerson(t) then return t end
    return nil
end

local function xyOf(o) return o:getX(), o:getY(), o:getZ() end

-- goalFor(car, target) -> RR_EndBoard goal for that target, or nil
local function goalFor(car, target)
    if not target then return nil end
    local ok, tx, ty = pcall(xyOf, target)
    if not ok then return nil end
    local tu, tw = Int().toLocal(car.pose, tx, ty)
    return E().goalOf(car.g, tu, tw, car.op, car.on)
end

-- manOn(car) -> a player standing on this caboose, or nil (this client's own; on a server the others
-- it knows of too)
local onlineScratch = {}
local function manOn(car)
    local p = getPlayer and getPlayer()
    if p then
        local g = goalFor(car, p)
        if g and g.on then return p end
    end
    if RR.MPClient and getOnlinePlayers then
        local ok, list = pcall(getOnlinePlayers)
        if ok and list then
            for k = 0, list:size() - 1 do
                local q = list:get(k)
                if q and q ~= p then
                    local g = goalFor(car, q)
                    if g and g.on then return q end
                end
            end
        end
    end
    return nil
end
EB.manOn = manOn

-- chaseTarget(z, car, near) -> who this zombie is after: its own target, or -- when it has none and
-- stands at the car (`near`) -- the man on that caboose. In game 2026-10-15 (owner): with him in the
-- cabin, behind the sight walls, a zombie loses him from sight and comes on by sound with NO target;
-- it walked in place against the plating and only climbed when it happened to drift to a stair.
function EB.chaseTarget(z, car, near)
    local t = targetOf(z)
    if t then return t end
    if near ~= false and EB.CHASE_HEARD then return manOn(car) end
    return nil
end

-- put(z, x, y): every position this file writes goes through here -- a NaN never reaches the engine
-- (fastfloor(NaN) is 0: a zombie whose next point is "not in the loaded area" is VIRTUALISED,
-- IsoMovingObject.java:825-829, i.e. taken out of the world for good)
local function put(z, x, y)
    if x ~= x or y ~= y or x == nil or y == nil then
        EB.stats.nanRefused = (EB.stats.nanRefused or 0) + 1
        say("REFUSED a NaN position for a zombie (x %s, y %s) -- not written", tostring(x), tostring(y))
        return false
    end
    pcall(H().writeXY, z, x, y)
    return true
end

local function setZ(z, h)
    local hh = H()
    pcall(hh.writeZ, z, h)
    pcall(hh.zeroFall, z)
end

local function faceTo(z, pose, du, dw)
    if du == 0 and dw == 0 then return end
    local fx = du * pose.dirX + dw * pose.dirY
    local fy = du * pose.dirY - dw * pose.dirX
    pcall(function() z:setForwardDirection(fx, fy) end)
end

local function release(z, why)
    local r = EB.zed[z]
    EB.zed[z] = nil
    if suspended[z] then pcall(H().climbOff, z); suspended[z] = nil end
    if why then EB.stats.exits = EB.stats.exits + 1 end
    if why and EB.LOG then
        local zz, x, y = 0, 0, 0
        pcall(function() zz, x, y = z:getZ(), z:getX(), z:getY() end)
        say("zombie let go%s: %s -- at (%.1f, %.1f) z %.2f", r and (" by car " .. tostring(r.carId)) or "", tostring(why), x, y, zz)
    end
    return r
end

local function adopt(z, car, lu, lw, why)
    local kind = E().where(car.g, lu, lw, car.op, car.on)
    EB.seqN = (EB.seqN or 0) + 1
    EB.zed[z] = { carId = car.id, g = car.g, lu = lu, lw = lw, kind = kind, why = why, seq = EB.seqN }
    EB.stats.adopted = EB.stats.adopted + 1
    if EB.LOG then
        say("zombie taken over on car %s: %s at (%.2f, %.2f), z %.2f -- %s", tostring(car.id), tostring(kind),
            lu, lw, tonumber(z:getZ()) or 0, tostring(why))
    end
end

-- the bite from above or below: vanilla does not bite across |dz| >= 0.2 ---------------------------
local function bite(z, r, p, dt, car)
    if not p then return end
    local t = targetOf(z)
    if t ~= p then r.reach = 0; return end
    local zx, zy, zz = z:getX(), z:getY(), z:getZ() or 0
    local dx, dy = p:getX() - zx, p:getY() - zy
    local dist = math.sqrt(dx * dx + dy * dy)
    local dz = (p:getZ() or 0) - zz
    local B = RR.CarBoard
    if not B or math.abs(dz) < EB.BITE_DZ then r.reach = 0; return end
    if dist <= B.C.BITE_R then r.reach = (r.reach or 0) + dt else r.reach = 0 end
    if r.sinceBite then r.sinceBite = r.sinceBite + dt end
    local okM, manDown = pcall(H().isOnFloor, p)
    local okZ, zDown = pcall(H().isOnFloor, z)
    local okC, crawl = pcall(H().isCrawling, z)
    local ctx = { dist = dist, manOnDeck = true, manOnFloor = okM and manDown,
                  zOnFloor = okZ and zDown and not (okC and crawl), shoveFront = false,
                  inReach = r.reach or 0, sinceBite = r.sinceBite }
    if not B.biteOk(ctx) then return end
    r.sinceBite = 0
    -- from below: what it reaches of him (legs); from above: vanilla's own pick
    local part = -1
    if dz > 0 then
        local name = B.bitePart(H().rnd())
        local okI, idx = pcall(H().partIndex, name or "")
        if okI and type(idx) == "number" and idx >= 0 then part = idx end
    end
    local ok = pcall(function()
        p:setAttackedBy(z)
        local bd = p:getBodyDamage()
        bd:AddRandomDamageFromZombie(z, "", part)
        bd:Update()
    end)
    if ok then EB.stats.bites = EB.stats.bites + 1 end
end
-- the locomotive's zombies bite across a height by this same rule (Task 3.H W5, RR_LocoBoarders)
EB.bite = bite

-- the door: SP decides, the server decides on a server ----------------------------------------------
local function doorRoll(z)
    local r = nil
    pcall(function()
        local md = z:getModData()
        r = md.rrDoorRoll
        if r == nil then r = H().rnd(); md.rrDoorRoll = r end
    end)
    return r or 1
end
EB.doorRoll = doorRoll

local function openDoor(car, s, z)
    if RR.MPClient then return false end                 -- the server's decision there
    local D, Eb = RR.CarDoor, E()
    local side = Eb.doorSide(car.u.kind, s)
    if not (side and D and RR.CarDoorClient and RR.CarDoorClient.toggle) then return false end
    if D.isOpen(car.u, side) then return false end
    -- car.pose is already the DRAWN frame (u.f applied), which is what RR_CarDoor.world measures in
    local t = { rec = car.rec, i = car.i, u = car.u, side = side, spec = D.spec(car.u.kind, side),
                pose = car.pose, g = car.g }
    local p = getPlayer()
    local ok, done = pcall(RR.CarDoorClient.toggle, p, t)
    if ok and done then
        EB.stats.opened = EB.stats.opened + 1
        say("a zombie opened car %s's end door (%s)", tostring(car.id), s > 0 and "+u" or "-u")
        return true
    end
    return false
end

-- one zombie this client leads -------------------------------------------------------------------
local function tickDead(z, r, car, dt)
    local Eb, I, h = E(), Int(), H()
    if not r.death then
        if not car then return false end
        local lu, lw = I.toLocal(car.pose, z:getX(), z:getY())
        local kind, gu, gw = Eb.corpse(car.g, lu, lw, car.hw, car.op, car.on)
        if kind == "hold" and not RR.MPClient and not EB.STOW_ON_MOVE then
            -- the floor full (or not laid out): the body goes out at the nearest stair's foot
            local okS, sec = pcall(h.pickSection, { u = car.u, g = car.g }, lu)
            if not (okS and sec) then kind = "ground"; gu, gw = Eb.groundSpot(car.g, lu, lw, car.hw) end
        end
        r.death = kind
        if kind == "ground" then
            local x, y = I.toWorld(car.pose, gu, gw)
            put(z, x, y)
            setZ(z, car.pose.z or 0)
            faceTo(z, car.pose, 0, (gw < 0) and -1 or 1)
            EB.stats.toGround = EB.stats.toGround + 1
            say("a zombie killed on car %s's platform or stairs -- laid at the stair's foot", tostring(r.carId))
            return false
        end
        EB.stats.toHold = EB.stats.toHold + 1
    end
    if RR.CarBoarders and RR.CarBoarders.tickDying then
        local okT, more = pcall(RR.CarBoarders.tickDying, z, r,
            car and { u = car.u, g = car.g, pose = car.pose, hw = car.hw, stowLater = EB.STOW_ON_MOVE,
                    standing = car.standing, id = car.id, ha = car.ha } or nil, dt)
        return okT and more
    end
    return false
end

-- queued(r, pu, pw, nu, nw): the step waits for a zombie on the same car taken over before this one
-- (RR_EndBoard.queueHold) -- one that is dying no longer holds anybody up
function EB.queued(r, pu, pw, nu, nw)
    local Eb = E()
    for _, o in pairs(EB.zed) do
        if o ~= r and o.carId == r.carId and (o.seq or 0) < (r.seq or 0) and not o.death and not o.dying
           and not (o.floor and EB.STEP_OVER) and o.lu and Eb.queueHold(pu, pw, nu, nw, o.lu, o.lw) then
            return true
        end
    end
    return false
end

local function tickZed(z, r, dt, p)
    local Eb, I, h = E(), Int(), H()
    if not r.dying and not r.death and not owned(z) then
        release(z, nil)
        EB.stats.handedOver = EB.stats.handedOver + 1
        return
    end
    local car = findCar(r.carId) or EB.carFar(r.carId)
    if r.death or not h.alive(z) then
        if not tickDead(z, r, car, dt) then release(z, nil) end
        return
    end
    if not car then
        -- the record is gone from this client: a zombie it held at the floor's height goes DOWN to the
        -- ground of its square rather than hang in the air there (run 4 #10)
        local okZ, zz = pcall(function() return z:getZ() end)
        if okZ and zz and zz - math.floor(zz) > 0.05 then
            setZ(z, math.floor(zz))
            EB.stats.droppedGone = (EB.stats.droppedGone or 0) + 1
        end
        release(z, "the car is gone")
        return
    end
    local g, pose = car.g, car.pose
    -- THE CAR MOVES: down and ride, or fall off a stair
    if not car.standing then
        if not r.ride then
            local kind = Eb.where(g, r.lu or 0, r.lw or 0, car.op, car.on)
            if EB.RIDE and Eb.rideKind(kind) == "ride" then
                local okC, crawl = pcall(h.isCrawling, z)
                if not (okC and crawl) then pcall(h.lieDown, z, "floor") end
                local pu, pw = I.zoneClamp(g, r.lu or 0, r.lw or 0, nil, true, car.op, car.on)
                r.ride = { u = pu, w = pw }
                EB.stats.rideDown = EB.stats.rideDown + 1
            else
                release(z, "fell off a stair as the car moved off")
                EB.stats.fellOff = EB.stats.fellOff + 1
                return
            end
        end
        local x, y = I.toWorld(pose, r.ride.u, r.ride.w)
        put(z, x, y)
        setZ(z, I.standZ(g, pose, r.ride.u, r.ride.w))
        pcall(function()
            if not z:isCrawling() and z:getReanimateTimer() < Eb.C.LIE_HOLD then z:setReanimateTimer(Eb.C.LIE_HOLD) end
        end)
        return
    end
    if r.ride then r.lu, r.lw = r.ride.u, r.ride.w; r.ride = nil end
    local zx, zy = z:getX(), z:getY()
    local lu, lw = I.toLocal(pose, zx, zy)
    local pu, pw = r.lu or lu, r.lw or lw
    local goal = goalFor(car, EB.chaseTarget(z, car))
    local mode, a, b = Eb.next(g, pu, pw, goal, car.op, car.on)
    local u, w = pu, pw
    local okC, crawl = pcall(h.isCrawling, z)
    crawl = okC and crawl
    local okF, down = pcall(h.isOnFloor, z)
    r.floor = okF and down and true or false
    down = okF and down and not crawl
    r.mode = mode
    if mode == "off" then
        u, w = I.zoneClamp(g, lu, lw, nil, false, car.op, car.on)
    elseif mode == "exit" and (r.exitT or 0) + dt < Eb.C.EXIT_HOLD then
        -- the man left the caboose -- or the zombie's target flickered for a frame: hold it where it is
        -- until that has lasted EXIT_HOLD, then let it walk down
        r.exitT = (r.exitT or 0) + dt
        u, w = I.zoneClamp(g, lu, lw, nil, false, car.op, car.on)
    elseif mode == "exit" then
        setZ(z, pose.z or 0)
        release(z, "walked down off the caboose")
        return
    elseif mode == "go" then
        if not down then
            local okS, st = pcall(h.speedType, z)
            local v = Eb.pace(RR.CarBoard.steerSpeed(okS and st or 3), r.kind, crawl)
            -- every waypoint is inside a zone and the chain only joins zones that overlap, so the
            -- step needs no clamp; a door shut on it mid-step is the next tick's "off"
            local nu, nw, du, dw = Eb.step(pu, pw, a, b, v * dt)
            if EB.queued(r, pu, pw, nu, nw) then
                nu, nw = pu, pw
                EB.stats.queued = (EB.stats.queued or 0) + 1
            end
            u, w = nu, nw
            faceTo(z, pose, du, dw)
            EB.stats.led = EB.stats.led + 1
        end
    elseif mode == "press" then
        local s, inside = a, b
        local pr = r.press
        if not pr or pr.s ~= s then pr = { s = s, inside = inside, t = 0 }; r.press = pr end
        pr.t = pr.t + dt
        local fu = (s > 0) and 1 or -1
        if inside then faceTo(z, pose, fu, 0) else faceTo(z, pose, -fu, 0) end
        if not RR.MPClient then
            local ctx = { roll = doorRoll(z), pressT = pr.t }
            pcall(h.sandboxCtx, ctx)
            if Eb.opens(ctx) then openDoor(car, s, z) end
        end
    else
        local cu, cw, ex = I.zoneWalk(g, pu, pw, lu, lw, car.op, car.on)
        if ex == "ground" then setZ(z, pose.z or 0); release(z, "walked down off the caboose"); return end
        u, w = cu, cw
    end
    if mode ~= "press" then r.press = nil end
    if mode ~= "exit" then r.exitT = 0 end
    local x, y = I.toWorld(pose, u, w)
    if math.abs(x - zx) > 1e-4 or math.abs(y - zy) > 1e-4 then put(z, x, y) end
    setZ(z, I.standZ(g, pose, u, w))
    r.lu, r.lw = u, w
    r.kind = Eb.where(g, u, w, car.op, car.on)
    EB.note(z, r)
    bite(z, r, p, dt, car)
end

-- note(z, r): what we last knew of a zombie we lead (the watch)
local function stateName(z) return tostring(z:getCurrentStateName()) end
local function nextXY(z) return z:getNextX(), z:getNextY() end
function EB.note(z, r)
    local w = EB.watch[z] or {}
    EB.watch[z] = w
    w.t = 0
    w.led = true
    pcall(function() w.x, w.y, w.z = z:getX(), z:getY(), z:getZ() end)
    local okN, nx, ny = pcall(nextXY, z)
    if okN then w.nx, w.ny = nx, ny end
    local okS, st = pcall(stateName, z)
    w.state = okS and st or "?"
    w.mode, w.kind, w.car = r and r.mode, r and r.kind, r and r.carId
    pcall(function() w.sq = z:getCurrentSquare() ~= nil end)
end

local function inWorld(z) return z:isExistInTheWorld() end
local function isDeadZ(z) return z:isDead() end
function EB.tickWatch(dt)
    for z, w in pairs(EB.watch) do
        if not EB.zed[z] then w.led = false; w.t = (w.t or 0) + dt end
        local okE, here = pcall(inWorld, z)
        local okD, dead = pcall(isDeadZ, z)
        if okE and not here and not (okD and dead) then
            local line = string.format("a zombie VANISHED from the world alive -- last at (%.2f, %.2f) z %.3f, next (%s, %s), state %s, our mode %s on %s of car %s, square %s, %s",
                tonumber(w.x) or 0, tonumber(w.y) or 0, tonumber(w.z) or 0, tostring(w.nx), tostring(w.ny),
                tostring(w.state), tostring(w.mode), tostring(w.kind), tostring(w.car), w.sq and "yes" or "NONE",
                w.led and "while we led it" or string.format("%.1f s after we let it go", w.t or 0))
            say("%s", line)
            table.insert(EB.vanished, 1, line)
            EB.vanished[6] = nil
            EB.stats.vanished = (EB.stats.vanished or 0) + 1
            EB.watch[z] = nil
            if EB.zed[z] then EB.zed[z] = nil end
        elseif (okD and dead) or (not w.led and (w.t or 0) > EB.WATCH_S) then
            EB.watch[z] = nil
        end
    end
end

-- leading a zombie round the plating to the nearest stair's foot ----------------------------------
local steerTargets = {}
-- the steer queues too: a step that would close on a zombie already led on this car, or on one
-- steered before it THIS tick, is not taken -- the engine moves that one this tick and its own
-- separation spreads the crowd (the steer used to bring a whole crowd to one point)
EB.steerSeen = {}
function EB.steerBlocked(carId, lu, lw, nu, nw)
    local Eb = E()
    for _, o in pairs(EB.zed) do
        if o.carId == carId and not o.death and not o.dying and not (o.floor and EB.STEP_OVER) and o.lu
           and Eb.queueHold(lu, lw, nu, nw, o.lu, o.lw) then
            return true
        end
    end
    for _, o in ipairs(EB.steerSeen) do
        if o[1] == carId and Eb.queueHold(lu, lw, nu, nw, o[2], o[3]) then return true end
    end
    return false
end
local function steerToStair(z, car, lu, lw, dt)
    local B, Eb, I, h = RR.CarBoard, E(), Int(), H()
    for k = #steerTargets, 1, -1 do steerTargets[k] = nil end
    local d = Eb.dims(car.g)
    local wt = math.min(car.hw, d.mouthW - 0.02)
    for _, s in ipairs({ 1, -1 }) do
        for _, t in ipairs({ 1, -1 }) do steerTargets[#steerTargets + 1] = { s * d.stairMid, t * wt } end
    end
    local okS, st = pcall(h.speedType, z)
    local v = B.steerSpeed(okS and st or 3)
    local nu, nw, du, dw
    if Eb.outlineDist(car.ha, car.hw, lu, lw) > B.C.STEER_CONTACT then
        nu, nw, du, dw = Eb.toOutline(car.ha, car.hw, lu, lw, v * dt)      -- back to the plating first
        EB.stats.approached = (EB.stats.approached or 0) + 1
    else
        nu, nw, du, dw = B.steer(car.ha, car.hw, lu, lw, steerTargets, v * dt)
    end
    if not nu then return false end
    if EB.steerBlocked(car.id, lu, lw, nu, nw) then
        EB.stats.steerQueued = (EB.stats.steerQueued or 0) + 1
        -- WAITING IS STILL OURS (owner, in game 2026-10-15: with the platform crowded the queued ones
        -- walked straight at him into the coupling gap and pressed at the end railing for good). On the
        -- plating it holds where it is -- snapped back onto the outline at its own place on it, claimed
        -- off the clamp, facing the way round; off the plating (being walked back) it is the engine's.
        if not EB.QUEUE_HOLD or Eb.outlineDist(car.ha, car.hw, lu, lw) > B.C.STEER_CONTACT then return false end
        local hu, hw = B.fromPerim(car.ha, car.hw, B.toPerim(car.ha, car.hw, lu, lw))
        local x, y = I.toWorld(car.pose, hu, hw)
        put(z, x, y)
        faceTo(z, car.pose, du, dw)
        EB.steered[z] = EB.now or 0
        EB.steerSeen[#EB.steerSeen + 1] = { car.id, hu, hw }
        EB.stats.steerHeld = (EB.stats.steerHeld or 0) + 1
        return true
    end
    EB.steerSeen[#EB.steerSeen + 1] = { car.id, nu, nw }
    EB.steered[z] = EB.now or 0
    local x, y = I.toWorld(car.pose, nu, nw)
    put(z, x, y)
    faceTo(z, car.pose, du, dw)
    EB.stats.steered = EB.stats.steered + 1
    EB.note(z, { mode = "steer", kind = "outline", carId = car.id })
    -- arrived at the foot: the next tick's scan takes it over there (kind "mouth", its man aboard)
    return true
end

-- nearCar(x, y): within the reach the tick's car loop tests (car.ha + 1) of any car this tick
-- (of a CABOOSE: every branch of the tick's car loop wants car.isEnd, and a boxcar is in EB.cars only
-- for the MP observers' observedZ -- a zombie near a boxcar alone is nothing for this tick, 2026-10-27)
function EB.nearCar(x, y)
    for _, car in ipairs(EB.cars) do
        local reach = car.ha + 1
        if car.isEnd and (x - car.pose.x) ^ 2 + (y - car.pose.y) ^ 2 <= reach * reach then return true end
    end
    return false
end

-- busy(): a zombie of ours is in hand (led, observed, latched, gravity off) -- the tick runs to finish
-- it even with no caboose near (RR_Near). No next() in Kahlua: a pairs() that returns on its first key.
function EB.busy()
    for _ in pairs(EB.zed) do return true end
    for _ in pairs(EB.obs) do return true end
    for _ in pairs(EB.obsLeft) do return true end
    for _ in pairs(suspended) do return true end
    return false
end

-- the tick ---------------------------------------------------------------------------------------
function EB.tick()
    -- nothing of ours near any player (RR_Near, 2026-11-04): no caboose to climb, and the car list is
    -- emptied so zuWanted lets OnZombieUpdate go (a list left from the last near frame would keep it)
    local N = RR.Near
    if N and N.idle() and not EB.busy() then
        local list = EB.cars
        for k = #list, 1, -1 do list[k] = nil end
        EB.endN = 0
        lastMs = nil
        return
    end
    local now = getTimestampMs and getTimestampMs() or 0
    local dt = lastMs and math.max(0, math.min(0.1, (now - lastMs) / 1000)) or 0
    lastMs = now
    EB.now = now
    for z, t in pairs(EB.steered) do if now - t > EB.STEER_CLAIM_MS then EB.steered[z] = nil end end
    local h = H()
    for z in pairs(suspended) do if h then pcall(h.climbOff, z) end; suspended[z] = nil end
    if not (E() and Int() and h and RR.CarBoard) then return end
    if blocked() or not E().C.ENABLED then return end
    local p = getPlayer()
    if not p then return end
    if not EB.enabled then
        for z in pairs(EB.zed) do release(z, nil) end
        return
    end
    local Eb, I = E(), Int()
    buildCars(p:getX(), p:getY())
    -- the observers' rider latches: a car that has just moved off takes the ones on it with it
    -- NO CAR NEAR THE PLAYER, NO WALK (perf, player report 2026-10-27). Everything the walks below
    -- do to a zombie happens inside `for _, car in ipairs(EB.cars)`, so with no car they only READ --
    -- yet they ran every frame anywhere on the map: this walk (alive = two pcalls, two getters) and
    -- jumpWatch's two. With zl nil both walk nothing and jumpWatch's "end" still drops its memory.
    local zl = nil
    if EB.endN > 0 then          -- a CABOOSE near: boxcars alone give this walk nothing to do (2026-10-27)
        local cell = getCell()
        pcall(function() zl = cell:getZombieList() end)
        EB.stats.listWalks = (EB.stats.listWalks or 0) + 1
    else
        EB.stats.listSkips = (EB.stats.listSkips or 0) + 1
    end
    if EB.JUMP_LOG > 0 then EB.jumpWatch(zl, "start") end
    for z, r in pairs(EB.zed) do tickZed(z, r, dt, p) end
    EB.tickWatch(dt)
    for k = #EB.steerSeen, 1, -1 do EB.steerSeen[k] = nil end
    -- the tick's one snapshot (RR_ZombieSnap): positions read once a frame for every consumer
    local sn, sobjs, sxs, sys
    if zl and RR.ZombieSnap then sn, sobjs, sxs, sys = RR.ZombieSnap.get() end
    local n = sn or (zl and zl:size() or 0)
    for k = (sn and 1 or 0), (sn and n or n - 1) do
        local z
        local zx, zy = 0, 0
        if sn then
            z, zx, zy = sobjs[k], sxs[k], sys[k]
        else
            z = zl:get(k)
            if z then zx, zy = z:getX(), z:getY() end
        end
        -- the reach test first (the same circle the car loop below uses): `alive` is two pcalls
        if z and EB.nearCar(zx, zy) and h.alive(z) then
            local led = EB.zed[z] ~= nil
            local mine = owned(z)
            local boxBoard = RR.CarBoarders and RR.CarBoarders.board and RR.CarBoarders.board[z]
            for _, car in ipairs(EB.cars) do
                local reach = car.ha + 1
                if car.isEnd and (zx - car.pose.x) ^ 2 + (zy - car.pose.y) ^ 2 <= reach * reach then
                    local lu, lw = I.toLocal(car.pose, zx, zy)
                    if car.isEnd then
                        local kind = Eb.where(car.g, lu, lw, car.op, car.on)
                        -- every client: the bang of a zombie at a shut door (it sees it press) --
                        -- the ones this client leads as well as everybody else's
                        if EB.BANG and car.standing then EB.bangTick(z, car, lu, lw, kind, dt) end
                        if mine and not led and car.standing and not boxBoard then
                            if Eb.onCar(kind) then
                                adopt(z, car, lu, lw, "found on the caboose")
                                break
                            end
                            local near = Eb.outlineDist(car.ha, car.hw, lu, lw) <= Eb.C.APPROACH
                            local goal = goalFor(car, EB.chaseTarget(z, car, near))
                            if goal and goal.on then
                                if kind == "mouth" then adopt(z, car, lu, lw, "at a stair's foot"); break end
                                local okF, fl = pcall(h.isOnFloor, z)
                                local okC, cr = pcall(h.isCrawling, z)
                                if not (okF and fl and not (okC and cr)) and near then
                                    if steerToStair(z, car, lu, lw, dt) then break end
                                end
                            end
                        end
                    end
                    -- RUN 4 #10 (owner, 2026-10-22): a zombie LYING at the floor's height on a MOVING caboose
                    -- that this client owns but does not lead (ownership changed on the move -- the old owner
                    -- rolled out of range) is taken over as a rider. Only at the floor's height: one at ground
                    -- level in the car's plan is a zombie under her, not on her.
                    if car.isEnd and mine and not led and not car.standing and EB.TAKE_MOVING and not boxBoard then
                        local kind = Eb.where(car.g, lu, lw, car.op, car.on)
                        local okF, fl = pcall(h.isOnFloor, z)
                        local okZ, zz = pcall(function() return z:getZ() end)
                        if Eb.rideKind(kind) == "ride" and okF and fl and okZ and zz
                           and zz > (car.pose.z or 0) + 0.2 then
                            EB.obs[z] = nil
                            adopt(z, car, lu, lw, "lying on her floor as she rolls (a new owner)")
                            EB.stats.takenMoving = (EB.stats.takenMoving or 0) + 1
                            led = true
                        end
                    end
                    -- observers: latch a rider when its car moves off (MP, a zombie not ours)
                    if RR.MPClient and not mine and not led and EB.OBSERVE and not car.standing and EB.wasStanding[car.id]
                       and not EB.obs[z] and car.isEnd then
                        local kind = Eb.where(car.g, lu, lw, car.op, car.on)
                        if Eb.rideKind(kind) == "ride" then
                            local pu, pw = I.zoneClamp(car.g, lu, lw, nil, true, car.op, car.on)
                            EB.obs[z] = { carId = car.id, u = pu, w = pw }
                            EB.stats.obsLatched = EB.stats.obsLatched + 1
                        end
                    end
                end
            end
        end
    end
    -- the observers' riders: pinned on the car this client draws; let go when it stands
    for z, o in pairs(EB.obs) do
        local car = findCar(o.carId)
        if not car or car.standing or not h.alive(z) then
            if car and car.standing then EB.obsLeft[z] = now end
            EB.obs[z] = nil
        else EB.pinObs(z, o, car) end
    end
    for z, t in pairs(EB.obsLeft) do if now - t > EB.OBS_HOLD_MS then EB.obsLeft[z] = nil end end
    for k in pairs(EB.bangT) do if not EB._bangSeen[k] then EB.bangT[k] = nil end end
    for k in pairs(EB._bangSeen) do EB._bangSeen[k] = nil end
    if EB.JUMP_LOG > 0 then EB.jumpWatch(zl, "end") end
    for _, car in ipairs(EB.cars) do
        if car.isEnd then
            if car.standing then
                EB.standPose[car.id] = h.copyPose(car.pose, EB.standPose[car.id])
                -- it stands again (or is seen for the first time, standing): the bodies back on the floor
                if EB.wasStanding[car.id] ~= true and EB.STOW_ON_MOVE then EB.unstowPending[car.id] = 0 end
                local due = EB.unstowPending[car.id]
                if due and now >= due and RR.CarBoarders and RR.CarBoarders.unstowBodies then
                    local okU, n = pcall(RR.CarBoarders.unstowBodies, car)
                    -- its hold not reachable yet (ground still loading): once a second until it is
                    if okU and n ~= false then EB.unstowPending[car.id] = nil else EB.unstowPending[car.id] = now + 1000 end
                end
            elseif EB.wasStanding[car.id] and EB.STOW_ON_MOVE then
                EB.stowFloor(car, EB.standPose[car.id] or car.pose)
            end
        end
        EB.wasStanding[car.id] = car.standing
    end
end
EB._bangSeen = {}

-- stowFloor(car, pose): the caboose has just moved off -- every body lying on its cabin floor (by
-- the pose it stood at) goes into the hold (RR_CarBoarders.stowBody). Only a body at FLOOR height, in
-- both modes: a CORPSE's z travels as a float (DeadZombiePacket's Position, AddCorpseToMap's save()) --
-- unlike a living zombie's, which is a byte. Until 2026-10-15 a client took every body in the footprint,
-- and the testbed's caboose brought the corpses lying on the ground under her up onto her floor at the
-- next stop (two bodies laid back for one zombie killed in the cabin).
local bodyScratch = {}
local function staticsOf(sq) return sq:getStaticMovingObjects() end
function EB.stowFloor(car, pose)
    local Eb, I = E(), Int()
    local Bo = RR.CarBoarders
    if not (Bo and Bo.stowBody) then return 0 end
    for k = #bodyScratch, 1, -1 do bodyScratch[k] = nil end
    local cell = getCell()
    local lz = math.floor(pose.z or 0)
    local r = math.ceil(car.ha + 1)
    local cx, cy = math.floor(pose.x), math.floor(pose.y)
    for dx = -r, r do
        for dy = -r, r do
            local sq = cell and cell:getGridSquare(cx + dx, cy + dy, lz)
            local ok, objs = false, nil
            if sq then ok, objs = pcall(staticsOf, sq) end
            for k = 0, (ok and objs and objs:size() or 0) - 1 do
                local o = objs:get(k)
                if o and instanceof(o, "IsoDeadBody") then
                    local lu, lw = I.toLocal(pose, o:getX(), o:getY())
                    local kind = Eb.where(car.g, lu, lw, true, true)
                    local high = (tonumber(o:getZ()) or 0) > (pose.z or 0) + 0.2
                    -- anywhere ON the car, not only the cabin: a boarder killed in a doorway falls out
                    -- onto the platform and rides away in the air there too (testbed 2026-10-15)
                    -- ...or within a pad of her outline: a body's point is not where the zombie stood
                    -- (run 4 #10: bodies at floor height at w 1.80 / u 5.00 were "left" and hung there)
                    local take = high and (Eb.onCar(kind) or (Eb.bodyOnCar and Eb.bodyOnCar(car.g, lu, lw)))
                    if EB.LOG then
                        say("move-off census on car %s: body at u=%.2f w=%.2f z=%.2f (floor %.2f) zone=%s -- %s",
                            tostring(car.id), lu, lw, tonumber(o:getZ()) or 0, (pose.z or 0) + 0.2,
                            tostring(kind), take and "taken" or "left")
                    end
                    if take then bodyScratch[#bodyScratch + 1] = o end
                end
            end
        end
    end
    local n = 0
    for _, o in ipairs(bodyScratch) do
        local okS, done = pcall(Bo.stowBody, car, o)
        if okS and done then n = n + 1 end
    end
    for k = #bodyScratch, 1, -1 do bodyScratch[k] = nil end
    if n > 0 then EB.stats.stowedOnMove = (EB.stats.stowedOnMove or 0) + n end
    return n
end

function EB.pinObs(z, o, car)
    local I, h = Int(), H()
    local x, y = I.toWorld(car.pose, o.u, o.w)
    put(z, x, y)
    setZ(z, I.standZ(car.g, car.pose, o.u, o.w))
end

-- thumpers(x, y) -> zombies within RR_DoorDamage.C.NEAR_R of (x, y) (the banger included --
-- IsoMovingObject.getSurroundingThumpers) and those on its square (ThumpState's repeat). Asked only
-- when a bang lands, so the walk over the cell's list is rare.
function EB._zxy(z) return z:getX(), z:getY() end
function EB.thumpers(x, y)
    local R = (RR.DoorDamage and RR.DoorDamage.C.NEAR_R) or 1.5
    local near, sq = 0, 0
    local zl = nil
    pcall(function() zl = getCell():getZombieList() end)
    local n = zl and zl:size() or 0
    local fx, fy = math.floor(x), math.floor(y)
    local h = H()
    for k = 0, n - 1 do
        local z = zl:get(k)
        if z and (not h or h.alive(z)) then
            local ok, zx, zy = pcall(EB._zxy, z)
            if ok then
                if (zx - x) ^ 2 + (zy - y) ^ 2 < R * R then near = near + 1 end
                if math.floor(zx) == fx and math.floor(zy) == fy then sq = sq + 1 end
            end
        end
    end
    return math.max(1, near), math.max(1, sq)
end

-- bangTick(z, car, lu, lw, kind, dt): a zombie at the face of a shut end door bangs on it
function EB.bangTick(z, car, lu, lw, kind, dt)
    local Eb = E()
    local s = (lu >= 0) and 1 or -1
    local open
    if s > 0 then open = car.op else open = car.on end
    if open then return end
    local at = (kind == "plat" and Eb.pressing(car.g, lu, lw, s, false))
            or (kind == "cab" and Eb.pressing(car.g, lu, lw, s, true))
    if not at then return end
    EB._bangSeen[z] = true
    local t = EB.bangT[z]
    if t == nil then t = Eb.bangDelay(H().rnd()) * 0.5 end
    t = t - dt
    if t <= 0 then
        t = Eb.bangDelay(H().rnd())
        local x, y, zz = z:getX(), z:getY(), z:getZ() or 0
        if RR.Sound and RR.Sound.oneShotAt then
            pcall(RR.Sound.oneShotAt, car.rec, Eb.C.BANG_SOUND, 1.0, x, y, zz)
        end
        -- the noise that calls the rest: the authority's (singleplayer here, the server there)
        if not RR.MPClient and addSound then
            pcall(addSound, z, math.floor(x), math.floor(y), 0, Eb.C.NOISE_R, Eb.C.NOISE_R)
        end
        EB.stats.bangs = EB.stats.bangs + 1
        -- and the door SHAKES, as vanilla's does under a thump (Hit_Door) -- on every client, like the sound
        if RR.CarDoorClient and RR.CarDoorClient.shake then
            local sideS = Eb.doorSide(car.u.kind, s)
            if sideS then pcall(RR.CarDoorClient.shake, car.u, sideS) end
        end
        -- phase 8 (owner 2026-10-15): the bang DAMAGES the door -- singleplayer's authority here,
        -- the server's there (RR_ServerDoorWork); vanilla's IsoThumpable.Thump arithmetic
        if not RR.MPClient and RR.CarDoorClient and RR.CarDoorClient.bang then
            local side = Eb.doorSide(car.u.kind, s)
            if side then
                local near, sq = EB.thumpers(x, y)
                pcall(RR.CarDoorClient.bang, car.rec, car.u, side, car.pose, car.g, near, sq)
            end
        end
    end
    EB.bangT[z] = t
end

-- THE JUMP WATCH (2026-10-15, owner: "zombies seem to teleport to the other side of the car"): every
-- zombie near a caboose is placed twice a tick -- at the START of our tick (after the engine and the
-- hull clamp have had their turn) and at its END (after ours). A jump of more than JUMP_DIST between
-- the last END and this START is the engine's or the clamp's; one between this START and this END is
-- ours. Each is logged with the zombie's car-frame points, its height, whether we lead / claim it, our
-- mode and its target -- at most JUMP_LOG lines a session.
EB.JUMP_LOG = 0     -- OFF since 2026-10-27 (perf): it walked the zombie list twice a frame by a caboose,
                    -- and its defect (Kahlua's truncating %) was found and fixed. 40 = arm it again.
EB.JUMP_DIST = 1.0
EB.jumpEnd, EB.jumpStart = {}, {}
EB.jumps = { engine = 0, ours = 0 }
local function jumpLine(z, who, a, b)
    EB.jumps[who] = EB.jumps[who] + 1
    if EB.JUMP_LOG <= 0 then return end
    EB.JUMP_LOG = EB.JUMP_LOG - 1
    local car = a.car and findCar(a.car)
    local I = Int()
    local function loc(q)
        if not car then return string.format("(%.2f, %.2f)", q.x, q.y) end
        local lu, lw = I.toLocal(car.pose, q.x, q.y)
        return string.format("(%.2f, %.2f) %s", lu, lw, tostring(E().where(car.g, lu, lw, car.op, car.on)))
    end
    local r = EB.zed[z]
    local okT, t = pcall(function() return z:getTarget() end)
    local tn = (okT and t) and (instanceof(t, "IsoAnimal") and "ANIMAL" or (instanceof(t, "IsoPlayer") and "player" or "other")) or "none"
    say("JUMP by %s on car %s: %s z %.2f -> %s z %.2f (%.2f tiles) led=%s mode=%s steered=%s claimed=%s target=%s dead=%s",
        who == "ours" and "OUR tick" or "the engine / the hull clamp", tostring(a.car), loc(a), a.z, loc(b), b.z,
        math.sqrt((b.x - a.x) ^ 2 + (b.y - a.y) ^ 2), tostring(r ~= nil), tostring(r and r.mode),
        tostring(EB.steered[z] ~= nil), tostring(EB.claims(z)), tn, tostring(select(2, pcall(function() return z:isDead() end))))
end
local function xyzOf(z) return z:getX(), z:getY(), z:getZ() end
function EB.jumpWatch(zl, phase)
    local n = zl and zl:size() or 0
    local seen = {}
    for k = 0, n - 1 do
        local z = zl:get(k)
        if z then
            local ok, x, y, zz = pcall(xyzOf, z)          -- no closure per zombie per frame
            if ok then
                local carId = nil
                for _, car in ipairs(EB.cars) do
                    if car.isEnd and (x - car.pose.x) ^ 2 + (y - car.pose.y) ^ 2 <= (car.ha + 3) ^ 2 then carId = car.id; break end
                end
                if carId then
                    seen[z] = true
                    local q = { x = x, y = y, z = zz, car = carId }
                    if phase == "start" then
                        local a = EB.jumpEnd[z]
                        if a and (x - a.x) ^ 2 + (y - a.y) ^ 2 > EB.JUMP_DIST ^ 2 then jumpLine(z, "engine", a, q) end
                        EB.jumpStart[z] = q
                    else
                        local a = EB.jumpStart[z]
                        if a and (x - a.x) ^ 2 + (y - a.y) ^ 2 > EB.JUMP_DIST ^ 2 then jumpLine(z, "ours", a, q) end
                        EB.jumpEnd[z] = q
                    end
                end
            end
        end
    end
    if phase == "end" then
        for z in pairs(EB.jumpEnd) do if not seen[z] then EB.jumpEnd[z] = nil end end
        for z in pairs(EB.jumpStart) do EB.jumpStart[z] = nil end
    end
end

-- claims(z): the hull clamp leaves a zombie on a caboose alone
function EB.claims(z)
    local r = EB.zed[z]
    if r and not (r.dying and r.dying.gone) then return true end
    -- one we are taking round the plating: the clamp (and the sight walls' push-out) would fight the
    -- steer and stop it a tile out
    local t = EB.steered[z]
    if t and EB.now and EB.now - t <= EB.STEER_CLAIM_MS then return true end
    return EB.obs[z] ~= nil
end

-- rides(z): a zombie ON a caboose -- the crush leaves it alone. EVERY one we hold on it, not only while
-- it moves (2026-11-02, the caboose's twin of RR_LocoBoarders.rides): RR_Crush keeps sweeping for
-- ROLL_GRACE after she stops and kills any body lying in the hull at any speed -- and at the stop the
-- riders are still lying on the floor, now with no `ride`. A dying one until it has become a body. One at
-- a stair's foot ("mouth") is on the ground beside the car, as is one we lead with no zone; an observer's
-- rider is let go at the stop (EB.obs), so its latch is remembered OBS_HOLD_MS past it.
function EB.rides(z)
    local r = EB.zed[z]
    if r ~= nil then
        if r.death == "ground" then return false end           -- laid at a stair's foot
        if r.dying ~= nil then return not r.dying.gone end
        if r.ride ~= nil then return true end
        return r.kind ~= nil and r.kind ~= "mouth"
    end
    return EB.obs[z] ~= nil or EB.obsLeft[z] ~= nil     -- obsLeft is pruned after OBS_HOLD_MS by the tick
end

-- pinRideFor(rec): the MP render pass, right after it drew the cars of `rec`
function EB.pinRideFor(rec)
    if not rec or not rec.units then return end
    local I, h = Int(), H()
    if not (I and h) then return end
    for z, r in pairs(EB.zed) do
        if r.ride then
            for _, u in ipairs(rec.units) do
                if u.id == r.carId and u._ebPose then
                    local pose = h.carPose(u, u._ebPose)
                    if pose then
                        local x, y = I.toWorld(pose, r.ride.u, r.ride.w)
                        put(z, x, y)
                    end
                end
            end
        end
    end
    for z, o in pairs(EB.obs) do
        for _, u in ipairs(rec.units) do
            if u.id == o.carId and u._ebPose then
                local pose = h.carPose(u, u._ebPose)
                if pose then
                    local x, y = I.toWorld(pose, o.u, o.w)
                    put(z, x, y)
                end
            end
        end
    end
end

-- observedZ(z) -> the z an observer holds a zombie it does not own at, or nil
function EB.observedZ(z)
    local o = EB.obs[z]
    local I, Eb = Int(), E()
    if o then
        local car = findCar(o.carId)
        if car then return I.standZ(car.g, car.pose, o.u, o.w) end
        return nil
    end
    local zx, zy = z:getX(), z:getY()
    for _, car in ipairs(EB.cars) do
        if car.standing then
            local reach = car.ha + 1
            if (zx - car.pose.x) ^ 2 + (zy - car.pose.y) ^ 2 <= reach * reach then
                local lu, lw = I.toLocal(car.pose, zx, zy)
                if car.isEnd then
                    local hgt = Eb.heightAt(car.g, lu, lw, car.op, car.on)
                    if hgt then return (car.pose.z or 0) + hgt end
                elseif I.inside(car.g, lu, lw) then
                    return I.deckZ(car.g, car.pose)       -- the 5d boxcar boarder, seen from here
                end
            end
        end
    end
    return nil
end

-- standingOn(z) -> car, lu, lw : a STANDING caboose this zombie stands on (by the plane, at that
--   zone's height within DECK_ZTOL) -- or nil
function EB.standingOn(z)
    local I, Eb = Int(), E()
    local zx, zy, zz = z:getX(), z:getY(), z:getZ() or 0
    for _, car in ipairs(EB.cars) do
        if car.isEnd and car.standing then
            local reach = car.ha + 1
            if (zx - car.pose.x) ^ 2 + (zy - car.pose.y) ^ 2 <= reach * reach then
                local lu, lw = I.toLocal(car.pose, zx, zy)
                local hgt = Eb.heightAt(car.g, lu, lw, car.op, car.on)
                if hgt and hgt > 0.05 and math.abs(zz - ((car.pose.z or 0) + hgt)) <= I.C.DECK_ZTOL then
                    return car, lu, lw
                end
            end
        end
    end
    return nil
end

-- OnZombieUpdate: gravity off for a led zombie's own update (it fires before updateFalling), and
-- an observer's hold on one it does not own
function EB.onZombieUpdate(z)
    EB.zuCalls = EB.zuCalls + 1
    local h = H()
    if not h then return end
    local r = EB.zed[z]
    if r then
        if r.dying and r.dying.gone then return end
        if RR.MPClient and not owned(z) then return end
        -- no Bullet ragdoll on the caboose: it would drop through the floor (RR_CarBoarders.noRagdoll)
        if h.noRagdoll then pcall(h.noRagdoll, z) end
        if pcall(h.climbOn, z) then suspended[z] = true end
        pcall(h.zeroFall, z)
        return
    end
    -- a zombie of ours standing ON a caboose with nobody leading it (a load, a hand-over): taken over
    -- HERE, before its update -- vanilla drops it in that update and the clamp would push it out
    -- before the tick could find it (the harness caught a loaded rider falling through the floor)
    if owned(z) then
        if not (EB.enabled and E() and E().C.ENABLED) or blocked() then return end
        local okA, car, lu, lw = pcall(EB.standingOn, z)
        if okA and car then
            adopt(z, car, lu, lw, "found standing on the caboose")
            if h.noRagdoll then pcall(h.noRagdoll, z) end
            if pcall(h.climbOn, z) then suspended[z] = true end
            pcall(h.zeroFall, z)
        end
        return
    end
    if not (RR.MPClient and EB.OBSERVE) or isServerProc() then return end
    local ok, hz = pcall(EB.observedZ, z)
    if ok and hz then
        setZ(z, hz)
        if pcall(h.climbOn, z) then suspended[z] = true end
        EB.stats.observed = EB.stats.observed + 1
    end
end

function EB.report()
    local Eb = E()
    print("[Railroader] caboose zombies: enabled=" .. tostring(EB.enabled) .. " blocked=" .. tostring(blocked())
          .. " RIDE=" .. tostring(EB.RIDE) .. " BANG=" .. tostring(EB.BANG) .. " OBSERVE=" .. tostring(EB.OBSERVE))
    print(string.format("  cost: zombie list walked on %d tick(s), skipped on %d (no car near); OnZombieUpdate calls %d",
        EB.stats.listWalks or 0, EB.stats.listSkips or 0, EB.zuCalls))
    if not Eb then print("  (RR_EndBoard not loaded)"); return end
    local ctx = {}
    if H() then pcall(H().sandboxCtx, ctx) end
    print(string.format("  sandbox cognition %s, door-opening %s%% -- %s", tostring(ctx.cognition), tostring(ctx.doorPct),
        (tonumber(ctx.cognition) == 1 and "every zombie opens a shut door") or
        (tonumber(ctx.cognition) == 4 and "a zombie opens it when its own roll is under the share") or
        "nobody opens a door; they bang on it"))
    local s = EB.stats
    print(string.format("  adopted %d, led round to a stair %d ticks, led %d ticks (waiting in a queue %d, round the plating %d -- held on it %d, walked back to the plating %d), walked off %d, handed to another owner %d",
        s.adopted, s.steered, s.led, s.queued or 0, s.steerQueued or 0, s.steerHeld or 0, s.approached or 0, s.exits, s.handedOver))
    print(string.format("  held on a caboose past EB.REACH %d tick(s) (FAR_HOLD=%s); dropped to the ground when the car was gone %d (run 4 #10)",
        s.farHeld or 0, tostring(EB.FAR_HOLD), s.droppedGone or 0))
    print(string.format("  taken over lying on a ROLLING caboose by a new owner %d (TAKE_MOVING=%s)", s.takenMoving or 0, tostring(EB.TAKE_MOVING)))
    print(string.format("  doors opened %d, bangs %d; rides lying %d, fell off a stair %d; bites across a height %d",
        s.opened, s.bangs, s.rideDown, s.fellOff, s.bites))
    print(string.format("  killed: in the cabin %d, laid at a stair's foot %d; bodies put into the hold as the car moved off %d (STOW_ON_MOVE=%s)",
        s.toHold, s.toGround, s.stowedOnMove or 0, tostring(EB.STOW_ON_MOVE)))
    print(string.format("  VANISHED alive from the world %d (a NaN position refused %d); watched now %d",
        s.vanished or 0, s.nanRefused or 0, (function() local n = 0; for _ in pairs(EB.watch) do n = n + 1 end; return n end)()))
    for _, l in ipairs(EB.vanished) do print("    " .. l) end
    if RR.MPClient then
        print(string.format("  observer: zombie-updates held at a car's height %d, riders latched %d (now %d)",
            s.observed, s.obsLatched, (function() local n = 0; for _ in pairs(EB.obs) do n = n + 1 end; return n end)()))
    end
    local nCar = 0
    for _, car in ipairs(EB.cars) do
        if car.isEnd then
            nCar = nCar + 1
            print(string.format("  caboose %s: %s, +u door %s, -u door %s", tostring(car.id),
                car.standing and "standing" or "MOVING", car.op and "open" or "shut", car.on and "open" or "shut"))
        end
    end
    if nCar == 0 then print("  no caboose within " .. EB.REACH .. " tiles") end
    for z, r in pairs(EB.zed) do
        local st = ""
        pcall(function()
            -- seen: is its square one the player sees? a zombie on a square behind a wall is not DRAWN
            -- (vanilla) -- the caboose's sight walls stand round the cabin while somebody is in it
            local sq = z:getCurrentSquare()
            local seen = sq and (sq:isCanSee(0) and "yes" or (sq:isCouldSee(0) and "could" or "NO")) or "no square"
            st = string.format("z=%.3f at (%.2f, %.2f) %s mode %s%s%s onFloor=%s seen=%s alpha=%.2f", z:getZ(), r.lu or 0, r.lw or 0,
                tostring(r.kind), tostring(r.mode), r.ride and " RIDING" or "",
                r.press and string.format(" pressing door %d for %.1f s (roll %.2f)", r.press.s, r.press.t, doorRoll(z)) or "",
                tostring(z:isOnFloor()), seen, z:getAlpha(0))
        end)
        print("    on car " .. tostring(r.carId) .. ": " .. st)
    end
    -- every zombie near a caboose, led or not: where it is, whether it is DRAWN, who it is after
    local zl = nil
    pcall(function() zl = getCell():getZombieList() end)
    local I, n = Int(), 0
    for k = 0, (zl and zl:size() or 0) - 1 do
        local z = zl:get(k)
        for _, car in ipairs(EB.cars) do
            if car.isEnd and z then
                local okP, zx, zy = pcall(function() return z:getX(), z:getY() end)
                if okP and (zx - car.pose.x) ^ 2 + (zy - car.pose.y) ^ 2 <= (car.ha + 3) ^ 2 then
                    n = n + 1
                    local st = "?"
                    pcall(function()
                        local lu, lw = I.toLocal(car.pose, zx, zy)
                        local sq = z:getCurrentSquare()
                        local seen = sq and (sq:isCanSee(0) and "yes" or (sq:isCouldSee(0) and "could" or "NO")) or "no square"
                        local okT, t = pcall(function() return z:getTarget() end)
                        local tn = (okT and t) and (instanceof(t, "IsoAnimal") and "ANIMAL" or (instanceof(t, "IsoPlayer") and "player" or tostring(t))) or "none"
                        st = string.format("(%.2f, %.2f) z=%.3f %s led=%s seen=%s alpha=%.2f target=%s exists=%s state=%s",
                            lu, lw, z:getZ(), tostring(E().where(car.g, lu, lw, car.op, car.on)),
                            tostring(EB.zed[z] ~= nil), seen, z:getAlpha(0), tn,
                            tostring(z:isExistInTheWorld()), tostring(z:getCurrentStateName()))
                    end)
                    print("    near car " .. tostring(car.id) .. ": " .. st)
                end
            end
        end
    end
    print("  zombies within reach of a caboose: " .. n)
    print(string.format("  jumps over %.1f tiles in one tick: by the engine / clamp %d, by our tick %d", EB.JUMP_DIST, EB.jumps.engine, EB.jumps.ours))
end

-- registered from OnGameStart: after RR_TrainEntity's tick has posed the cars this frame (load order
-- is alphabetical -- a load-time registration would read last frame's poses, the rider-camera lesson)
-- OnZombieUpdate only while it has work (RR_EventGate): every branch of EB.onZombieUpdate needs a car
-- of this tick, a zombie we lead, or an observer latch -- with none of them it is a per-zombie, per-frame
-- toll for nothing. zuSync runs after EB.tick, which is what builds EB.cars.
-- (no next(): Kahlua has none -- a pairs() that returns on its first key is the same test)
function EB.zuWanted()
    -- a caboose near (or, for the MP observers' boxcar plane, any car): in singleplayer a boxcar alone
    -- subscribed every zombie in the cell to this handler every frame for nothing (2026-10-27)
    if EB.endN > 0 or (RR.MPClient and EB.OBSERVE and #EB.cars > 0) then return true end
    for _ in pairs(EB.zed) do return true end
    for _ in pairs(EB.obs) do return true end
    return false
end
function EB.zuSync()
    if RR.EventGate then RR.EventGate.sync("EndBoarders", "OnZombieUpdate", EB.onZombieUpdate, EB.zuWanted()) end
end
local function start()
    Events.OnTick.Add(EB.tick)
    if RR.EventGate then
        Events.OnTick.Add(EB.zuSync)
    elseif Events.OnZombieUpdate then Events.OnZombieUpdate.Add(EB.onZombieUpdate) end
end
if Events and Events.OnGameStart then Events.OnGameStart.Add(start) end

print("[Railroader] RR_EndBoarders.lua: loaded OK (zombies on a caboose)")

return EB
