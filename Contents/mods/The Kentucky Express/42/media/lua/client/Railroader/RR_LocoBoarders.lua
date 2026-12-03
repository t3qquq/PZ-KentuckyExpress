--***********************************************************************
-- Railroader / RR_LocoBoarders -- ZOMBIES ON THE LOCOMOTIVE, singleplayer (Task 3.H stage W5, owner
-- 2026-11-01 decisions 3 and 4 and the 2026-11-02 answers; docs/LOCO_WALK_DESIGN.md section 9).
--
-- The adapter over the pure RR_LocoBoard (her zones for zombies, the route, the cab's grid, the bodies).
-- The caboose's phase 8 (RR_EndBoarders) on her walkways, with its helpers SHARED, not copied: the zombie
-- writes, the fall reset, the lie-down, the dying-body path and the body buffer are RR_CarBoarders.h /
-- tickDying / stowBody; the bite across a height is RR_EndBoarders.bite; the door roll is
-- RR_EndBoard.opens and the zombie's own kept roll (EB.doorRoll); the door's blow is RR_LocoDoorsClient.bang.
--
--   * ROUND TO A LADDER -- a zombie after the man on her (walking on her, or seated in her cab) pressed
--     against her plating is slid along her hull's outline to the foot of a corner ladder from which he
--     can be reached (RR_CarBoard.steer; RR_LocoBoard.steerTargets);
--   * UP AND ALONG -- from a ladder's foot it is moved along RR_LocoBoard.plan's route at its own pace
--     (slower on a ladder or a step), held at the zone's height, gravity off for its own update
--     (OnZombieUpdate fires before updateFalling, through RR_EventGate). In the same zone as a walking man
--     its own walk takes over, held in her zones; vanilla's attack works at |dz| < 0.2;
--   * THE SEATED DRIVER -- through an open or broken cab door it is led round the furniture to the floor
--     nearest him, and stands there: vanilla's attack (the cab floor 0.995 against his 0.92);
--   * A SHUT CAB DOOR with him seated -- it presses the door from its landing: its own roll against
--     DoorOpeningPercentage opens it (it stays open), the rest bang on it (ZombieThumpMetal at the doorway,
--     a noise, RR_LocoDoorsClient.bang: 900 hp, broken = open for good). Nobody bangs on an empty cab;
--   * SHE MOVES -- one on a ladder falls off; the rest lie down where they are and RIDE (pinned on her
--     pose, also right after it in RR_TrainEntity -- pinFor), their getup timer held; vanilla gets them up
--     when she stands. The crush and the hull clamp leave them alone (rides / claims);
--   * KILLED -- the body lies where it fell (her floor's height); when she moves off a body on her walkways
--     drops to the ground beside her flank, a body in her cab goes into her body buffer (RR_BodyBuffer) and
--     back onto the cab floor where it lay when she stands (RR_CarBoarders.MD_FLOOR = her animal id);
--   * the man leaving the cab by a door a zombie stands in (or on whose landing it stands) is refused.
--
-- NOT ON A CONNECTED CLIENT: walking on her is W7 there, and so are her zombies.
--
--   RR.LocoBoarders.report()    her zombies, their modes, the counts
--   RR.LocoBoarders.enabled     live knob; false = nobody is led, those on her are let go
--   RR.LocoBoarders.RIDE        false = every zombie falls off her as she moves off
--   RR.LocoBoarders.BANG        false = silence at a shut door (and no damage)
--***********************************************************************

RR = RR or {}
local LBo = {}
RR.LocoBoarders = LBo

LBo.enabled = true
LBo.RIDE = true
LBo.BANG = true
LBo.REACH = 40                  -- tiles: a locomotive further than this from the player is not looked at
LBo.LOG = true
LBo.CHASE_HEARD = true          -- a zombie at her with no target goes for the man on her (behind the walls)
LBo.STEER_CLAIM_MS = 300        -- ms a zombie taken round her plating stays off the hull clamp
LBo.STEER_OWN = true
LBo.BANG_LOG = 5                -- the first N bangs of a session are printed with their sound and place
LBo.STUCK_S = 2.0               -- s a led zombie may barely move before the stuck watch prints it (once)
LBo.STUCK_MOVE = 0.05           -- tiles: less than this counts as not moving            -- a zombie taken round her is ours: the engine's walk in between is discarded
LBo.FRESH_MS = 5000             -- ms after she comes within REACH that a zombie standing on her is looked for
                                --   (a load: one saved on her walkway is taken over before it falls)
LBo.STOW_ON_MOVE = true         -- the bodies on her move off with the decision 2026-11-02 (false = left)
LBo.DOOR_BLOCK = true           -- a zombie in a doorway (or on its landing) stops the man leaving by it
LBo.LYING_BLOCKS = false        -- owner 2026-11-02: a zombie LYING there does not block -- he steps over it
                                --   (true = the first W5 rule: any zombie blocks, lying or standing)

LBo.zed = {}                    -- zombie -> { rec, carId, lu, lw, kind, mode, seq, ride, press, ... }
LBo.steered = {}                -- zombie -> ms when last taken round her plating
LBo.steerAt = {}                -- zombie -> { rec, u, w }: where the steer last PUT it (her frame)
LBo.locos = {}                  -- this tick's locomotives near the player
LBo.seen = {}                   -- rec -> true once looked at (the fresh window opens on the first look)
LBo.fresh = {}                  -- rec -> ms until which OnZombieUpdate looks for zombies standing on her
LBo.bangT = {}
LBo._bangSeen = {}
LBo.wasStanding = {}            -- rec -> standing last tick
LBo.standPose = {}              -- rec -> her pose while she last stood (the bodies lie by it)
LBo.unstowPending = {}          -- rec -> ms: the body buffer still to be emptied back onto her cab floor
LBo.zuCalls = 0
LBo.stats = { adopted = 0, steered = 0, led = 0, exits = 0, pressed = 0, opened = 0, bangs = 0,
              rideDown = 0, fellOff = 0, bites = 0, held = 0, queued = 0, toBuffer = 0, toGround = 0,
              unstowed = 0, blocked = 0, nanRefused = 0, steppedOver = 0, forcedOut = 0, shoved = 0 }

local suspended = {}
local lastMs = nil

local function LW() return RR.LocoWalk end
local function LB() return RR.LocoBoard end
local function H() return RR.CarBoarders and RR.CarBoarders.h end
local function LDC() return RR.LocoDoorsClient end

local function say(fmt, ...)
    print("[Railroader] loco zombies: " .. string.format(fmt, ...))
end

-- blocked(): this process does not run her zombies. On a connected client (Task 3.H W7e) it runs them for
-- the zombies IT OWNS (h.owned -- only the owner moves a zombie): led up her ladders and along her walkways in
-- the pose this client draws her at. The door is the SERVER's (RR_ServerLocoWalk: the press, the roll, the
-- bang, the noise), so here no roll opens a door and no bang takes hp; a body on her goes to the server
-- (`lococorpse`) as she moves off. The men: anybody on her -- this client's own, a remote one seated in her
-- cab, a remote one walking on her (by the plane). LBo.MP = false: the old stand-down there.
LBo.MP = true
local function blocked()
    if RR.MPClient then return LBo.MP == false end
    if RR.MP and RR.MP.blocked and RR.MP.blocked() then return true end
    return false
end
LBo.blocked = blocked

local function nowMs() return getTimestampMs and getTimestampMs() or 0 end

local function animalSize(a) return a:getAnimalSize() end
local function sizeOf(rec)
    if rec and rec.animal then
        local ok, s = pcall(animalSize, rec.animal)
        if ok and type(s) == "number" then return s end
    end
    return 0.7
end
local function animalId(a) return a:getAnimalID() end
-- idOf(rec): her id for the body buffer and the bodies' tag -- her animal's id (it is saved with her)
function LBo.idOf(rec)
    if rec and rec.animal then
        local ok, id = pcall(animalId, rec.animal)
        if ok and id ~= nil then return id end
    end
    return rec and rec.id
end
local function speedOf(rec) return math.abs(tonumber(rec and rec.drive and rec.drive.v) or 0) end
-- poseOf(rec): the pose she is DRAWN at (RR_LocoWalkClient.poseOf: renderPose on a connected client)
local function poseOf(rec)
    local Wc = RR.LocoWalkClient
    if Wc and Wc.poseOf then return Wc.poseOf(rec) end
    return rec and rec.lastPose
end
local function mpOn() return RR.MPClient ~= nil end
local function standing(rec)
    if rec.derailed then return true end
    local W = RR.LocoWalkClient
    local vs = (W and W.V_STAND) or 0.05
    return speedOf(rec) <= vs
end

-- doors(rec) -> openF, openR: her doorways let a body through (a door open or swinging, or broken)
local function doors(rec)
    local L = LDC()
    if not L then return true, true end
    local oF = L.isGone(rec, "F") or L.frac(rec, "F") > 0
    local oR = L.isGone(rec, "R") or L.frac(rec, "R") > 0
    return oF, oR
end

local function hullBox(rec, size)
    local g = RR.Body and RR.Body.trainGauge and RR.Body.trainGauge(rec, nil, size)
    local pad = (RR.Collider and RR.Collider.EJECT_PAD) or 0
    local A = ((g and g.hl) or 9) + pad
    local W = ((g and g.wl) or 1.87) + pad
    return A, W
end

-- the man on her: the local player walking on her (RR_LocoWalkClient.cur) or seated in her cab
local function manOf(rec, pose)
    local p = getPlayer and getPlayer()
    if not p then return nil end
    if RR.Ride and RR.Ride.current == rec then
        local u, w = LW().toLocal(pose, p:getX(), p:getY())
        return { u = u, w = w, seated = true, p = p }
    end
    local Wc = RR.LocoWalkClient
    local c = Wc and Wc.cur
    if c and c.rec == rec and c.lu then return { u = c.lu, w = c.lw, p = p } end
    if mpOn() then return LBo.remoteMan(rec, pose) end
    return nil
end

-- remoteMen(rec, pose, out) -> out: W7e -- the OTHER players on her: seated in her cab (rec.driver /
-- rec.passengers, online ids; pinned at their seat by RR_MPClient) or walking on her (by the plane: his z is a
-- byte here). remoteMan(rec, pose) -> the first, or nil.
local function playerOf(oid) return getPlayerByOnlineID(oid) end
function LBo.remoteMen(rec, pose, out)
    out = out or {}
    for k = #out, 1, -1 do out[k] = nil end
    if not (rec and pose and getPlayerByOnlineID) then return out end
    local me = getPlayer and getPlayer()
    local function addSeated(oid)
        local ok, pl = pcall(playerOf, oid)
        if ok and pl and pl ~= me then
            local u, w = LW().toLocal(pose, pl:getX(), pl:getY())
            out[#out + 1] = { u = u, w = w, seated = true, p = pl }
        end
    end
    if rec.driver ~= nil then addSeated(rec.driver) end
    if type(rec.passengers) == "table" then
        for oid in pairs(rec.passengers) do addSeated(oid) end
    end
    local list = nil
    pcall(function() list = getOnlinePlayers() end)
    if list then
        local g = LW().geom(sizeOf(rec))
        for k = 0, list:size() - 1 do
            local pl = list:get(k)
            if pl and pl ~= me then
                local oid = nil
                pcall(function() oid = pl:getOnlineID() end)
                local seated = oid ~= nil and (rec.driver == oid or (rec.passengers and rec.passengers[oid] ~= nil))
                if not seated then
                    local u, w = LW().toLocal(pose, pl:getX(), pl:getY())
                    if math.abs(u) < 12 and math.abs(w) < 5 and LW().zoneOf(g, u, w, false, false)
                       and LW().aboveGround(g, u, w) then
                        out[#out + 1] = { u = u, w = w, p = pl }
                    end
                end
            end
        end
    end
    return out
end
local remoteScratch = {}
function LBo.remoteMan(rec, pose)
    local list = LBo.remoteMen(rec, pose, remoteScratch)
    local m = list[1]
    LBo._remoteMen = list
    return m
end

-- the locomotives this tick ------------------------------------------------------------------------
local function entryFor(rec, now)
    local pose = rec.animal and poseOf(rec)
    if not pose then return nil end
    local size = sizeOf(rec)
    local g = LW().geom(size)
    local oF, oR = doors(rec)
    local A, W = hullBox(rec, size)
    local L = { rec = rec, g = g, pose = pose, id = LBo.idOf(rec), standing = standing(rec), oF = oF, oR = oR,
                A = A, W = W, man = manOf(rec, pose) }
    if not LBo.seen[rec] then
        LBo.seen[rec] = true
        LBo.fresh[rec] = now + LBo.FRESH_MS
    end
    return L
end

local function buildLocos(px, py, now)
    local list = LBo.locos
    for k = #list, 1, -1 do list[k] = nil end
    local alive = {}
    for _, rec in ipairs((RR.TrainEntity and RR.TrainEntity.active) or {}) do
        alive[rec] = true
        local pose = rec.animal and poseOf(rec)
        if pose and (pose.x - px) ^ 2 + (pose.y - py) ^ 2 <= LBo.REACH * LBo.REACH then
            local L = entryFor(rec, now)
            if L then
                list[#list + 1] = L
                LBo.warmStep(L.g)
            end
        else
            LBo.seen[rec] = nil
        end
    end
    for rec in pairs(LBo.seen) do if not alive[rec] then LBo.seen[rec] = nil; LBo.fresh[rec] = nil end end
    return list
end

-- warmStep(g): the route's one-time builds, one piece a tick from the moment she comes near (RR_LocoBoard.warm)
function LBo.warmStep(g)
    if g._lbWarmDone or not LB().warm then return end
    local k = (g._lbWarmStep or 0) + 1
    g._lbWarmStep = k
    local M = RR.Body and RR.Body.SEAT_MESH
    local su, sw = M and (-M.y * g.S), M and (M.x * g.S)
    local ok, more = pcall(LB().warm, g, k, su, sw)
    if not ok or not more then g._lbWarmDone = true end
end

local function findLoco(rec)
    for _, L in ipairs(LBo.locos) do if L.rec == rec then return L end end
    -- a zombie riding her out of REACH: her record is still on this client, so the ride goes on
    for _, r in ipairs((RR.TrainEntity and RR.TrainEntity.active) or {}) do
        if r == rec then return entryFor(rec, nowMs()) end
    end
    return nil
end

-- the zombie ---------------------------------------------------------------------------------------
local function isPerson(t)
    if not t then return false end
    if not instanceof then return true end
    return instanceof(t, "IsoPlayer") and not instanceof(t, "IsoAnimal")
end
local function targetOf(z)
    local ok, t = pcall(H().getTarget, z)
    if ok and isPerson(t) then return t end
    return nil
end

-- manFor(z, L, near) -> the man on her this zombie is after (her man, if it targets him -- or has no
-- target and stands at her: he is behind her walls, it comes by sound), or nil
local function manFor(z, L, near)
    local m = L.man
    if not m then return nil end
    local t = targetOf(z)
    if t then
        if t == m.p then return m end
        -- W7e: a connected client may have several men on her -- the one this zombie is after
        if mpOn() and LBo.remoteMen then
            for _, o in ipairs(LBo.remoteMen(L.rec, L.pose, {})) do
                if o.p == t then return o end
            end
        end
        return nil
    end
    if near ~= false and LBo.CHASE_HEARD then return m end
    return nil
end

local function put(z, x, y)
    if x ~= x or y ~= y or x == nil or y == nil then
        LBo.stats.nanRefused = LBo.stats.nanRefused + 1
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

local function faceDir(z, fx, fy) z:setForwardDirection(fx, fy) end
-- faceTo(z, pose, du, dw): face the her-frame direction (du, dw) -- RR_LocoWalk.toWorld's rotation, inline
local function faceTo(z, pose, du, dw)
    if du == 0 and dw == 0 then return end
    local c, s = pose.dirX or 1, pose.dirY or 0
    pcall(faceDir, z, du * c + dw * s, du * s - dw * c)
end

local function zxy(z) return z:getX(), z:getY(), z:getZ() end

local function release(z, why)
    local r = LBo.zed[z]
    LBo.zed[z] = nil
    if suspended[z] then pcall(H().climbOff, z); suspended[z] = nil end
    if why then LBo.stats.exits = LBo.stats.exits + 1 end
    if why and LBo.LOG then
        local ok, x, y, zz = pcall(zxy, z)
        if ok then say("zombie let go%s: %s -- at (%.1f, %.1f) z %.2f", r and (" by her " .. tostring(r.carId)) or "",
                       tostring(why), x, y, zz or 0) end
    end
    return r
end

local function adopt(z, L, lu, lw, why)
    LBo.steerAt[z] = nil
    local r = LB().where(L.g, lu, lw, L.oF, L.oR)
    LBo.seqN = (LBo.seqN or 0) + 1
    LBo.zed[z] = { rec = L.rec, carId = L.id, lu = lu, lw = lw, kind = r and r.kind, why = why, seq = LBo.seqN,
                   g = { deckZ = LB().standZ(L.g, lu, lw) } }
    LBo.stats.adopted = LBo.stats.adopted + 1
    if LBo.LOG then
        local ok, _, _, zz = pcall(zxy, z)
        say("zombie taken over on her %s: %s at (%.2f, %.2f) z %.2f -- %s", tostring(L.id), tostring(r and r.id),
            lu, lw, ok and zz or 0, tostring(why))
    end
end

-- queued(r, pu, pw, nu, nw): the step waits for a zombie on her taken over before this one (the caboose's
-- RR_EndBoard.queueHold) -- one dying, or lying on the floor, holds nobody up (the one behind steps over it)
function LBo.queued(r, pu, pw, nu, nw)
    local E = RR.EndBoard
    if not (E and E.queueHold) then return false end
    for _, o in pairs(LBo.zed) do
        if o ~= r and o.rec == r.rec and (o.seq or 0) < (r.seq or 0) and not o.death and not o.dying
           and not o.floor and o.lu and E.queueHold(pu, pw, nu, nw, o.lu, o.lw, LB().C.QUEUE_GAP) then
            return true
        end
    end
    return false
end

-- the bodies --------------------------------------------------------------------------------------
local function bodyItem(body) return body:becomeCorpseItem(true) end
local function putDown(sq, it, fx, fy) return sq:tryAddCorpseToWorld(it, fx, fy) end
local function statics(sq) return sq:getStaticMovingObjects() end
local function setBodyZ(b, z) b:setZ(z) end

-- bufferCar(L) -> the car table RR_BodyBuffer / RR_CarBoarders.stowBody read: her id, her unit (its animal's
-- modData holds the buffer's tile), her pose, her geometry
local function bufferCar(L, pose)
    local unit = (RR.LocoDoors and RR.LocoDoors.unit and RR.LocoDoors.unit(L.rec)) or { kind = "loco", animal = L.rec.animal }
    return { id = L.id, u = unit, rec = L.rec, g = L.g, pose = pose or L.pose, standing = L.standing }
end

-- dropBody(body, L, pose, lu, lw): a body lying on her walkway as she moves off -> the ground beside her
-- flank, on its side (owner, 2026-11-02)
function LBo.dropBody(body, L, pose, lu, lw)
    local gu, gw = LB().groundSpot(lu, lw, L.A, L.W)
    local x, y = LW().toWorld(pose, gu, gw)
    local cell = getCell()
    local zl = math.floor((pose.z or 0) + 0.001)
    local sq = cell and cell:getGridSquare(math.floor(x), math.floor(y), zl)
    if sq then
        local ok, it = pcall(bodyItem, body)
        if ok and it then
            local okB, nb = pcall(putDown, sq, it, x - math.floor(x), y - math.floor(y))
            if okB and nb then
                pcall(setBodyZ, nb, pose.z or 0)
                LBo.stats.toGround = LBo.stats.toGround + 1
                return true
            end
            say("a body off her walkway would not lie down beside her (%s)", tostring(nb))
            return false
        end
    end
    -- the ground beside her not loaded: at least not left in the air
    pcall(setBodyZ, body, pose.z or 0)
    LBo.stats.toGround = LBo.stats.toGround + 1
    return true
end

-- stowFloor(L, pose): she has just moved off -- every body lying on her (by the pose she stood at): in the
-- cab into her body buffer, on her walkways down beside her flank
local bodyScratch = {}
function LBo.stowFloor(L, pose)
    pose = pose or L.pose
    local Bo = RR.CarBoarders
    for k = #bodyScratch, 1, -1 do bodyScratch[k] = nil end
    local cell = getCell()
    local lz = math.floor((pose.z or 0) + 0.001)
    local r = math.ceil(L.A + 1)
    local cx, cy = math.floor(pose.x), math.floor(pose.y)
    for dx = -r, r do
        for dy = -r, r do
            local sq = cell and cell:getGridSquare(cx + dx, cy + dy, lz)
            local ok, objs = false, nil
            if sq then ok, objs = pcall(statics, sq) end
            for k = 0, (ok and objs and objs:size() or 0) - 1 do
                local o = objs:get(k)
                -- W7e: on a connected client a corpse's height is the server's copy's (z 0: the zombie's z
                -- was a byte), so a body on her is found by the plane alone -- on her cab or her decks
                local high = o and ((tonumber(o:getZ()) or 0) > (pose.z or 0) + 0.2 or mpOn())
                if o and instanceof(o, "IsoDeadBody") and high then
                    local lu, lw = LW().toLocal(pose, o:getX(), o:getY())
                    local on = LB().bodyOn(L.g, lu, lw)
                    if on and (not mpOn() or on == "cab" or on == "deck") then bodyScratch[#bodyScratch + 1] = { o, on, lu, lw } end
                end
            end
        end
    end
    local n = 0
    if mpOn() then
        -- W7e (owner's decision 5): the server moves it -- beside her flank, or from the cab outside the nearer door
        local p = getPlayer and getPlayer()
        for _, e in ipairs(bodyScratch) do
            local okX, bx, by = pcall(zxy, e[1])
            if okX and p then
                pcall(sendClientCommand, p, "RailroaderMP", "lococorpse", { id = L.rec.id, x = bx, y = by })
                n = n + 1
                LBo.stats.toServer = (LBo.stats.toServer or 0) + 1
            end
        end
        for k = #bodyScratch, 1, -1 do bodyScratch[k] = nil end
        if n > 0 and LBo.LOG then say("she moved off -- %d body(ies) on her named to the server", n) end
        return n
    end
    for _, e in ipairs(bodyScratch) do
        if e[2] == "cab" and Bo and Bo.stowBody then
            local okS, done = pcall(Bo.stowBody, bufferCar(L, pose), e[1])
            if okS and done then n = n + 1; LBo.stats.toBuffer = LBo.stats.toBuffer + 1 end
        else
            if LBo.dropBody(e[1], L, pose, e[3], e[4]) then n = n + 1 end
        end
    end
    for k = #bodyScratch, 1, -1 do bodyScratch[k] = nil end
    if n > 0 and LBo.LOG then say("she moved off -- %d body(ies) off her floor", n) end
    return n
end

-- unstow(L) -> n | false: she stands again -- the bodies her buffer took off her cab floor back where they
-- lay. false = the buffer cannot be reached yet (its ground loading): try again later.
local function itemsOf(c) return c:getItems() end
local function mdOf(it) return it:getModData() end
local function takeOut(c, it) c:DoRemoveItem(it) end
local function addTo(c, it) c:AddItem(it) end
local backScratch = {}
function LBo.unstow(L)
    if mpOn() then return 0 end                   -- W7e: no buffer of hers on a connected client
    local BB, Bo = RR.BodyBuffer, RR.CarBoarders
    if not (BB and BB.get and Bo) then return 0 end
    local car = bufferCar(L)
    if not (BB.objs and BB.objs[car.id]) then
        if BB.adoptAll then pcall(BB.adoptAll, { car }) end
        if not (BB.objs and BB.objs[car.id]) then return 0 end
    end
    local ok, c = pcall(BB.get, car, false)
    if not (ok and c) then return false end
    for k = #backScratch, 1, -1 do backScratch[k] = nil end
    local okI, items = pcall(itemsOf, c)
    for k = 0, (okI and items and items:size() or 0) - 1 do
        local it = items:get(k)
        local okM, md = pcall(mdOf, it)
        if okM and md and md[Bo.MD_FLOOR] == car.id then backScratch[#backScratch + 1] = { it, md } end
    end
    local n = 0
    local pose = L.pose
    for _, e in ipairs(backScratch) do
        local it, md = e[1], e[2]
        local u, w = tonumber(md.rrFloorU) or 0, tonumber(md.rrFloorW) or 0
        local x, y = LW().toWorld(pose, u, w)
        local sq = getCell() and getCell():getGridSquare(math.floor(x), math.floor(y), math.floor((pose.z or 0) + 0.001))
        if sq then
            md[Bo.MD_FLOOR], md.rrFloorU, md.rrFloorW = nil, nil, nil
            pcall(takeOut, c, it)
            local okB, body = pcall(putDown, sq, it, x - math.floor(x), y - math.floor(y))
            if okB and body then
                -- tryAddCorpseToWorld stands it on the square's own height (the ground): her cab floor
                pcall(setBodyZ, body, (pose.z or 0) + LB().standZ(L.g, u, w))
                n = n + 1
            else
                pcall(addTo, c, it)
            end
        end
    end
    for k = #backScratch, 1, -1 do backScratch[k] = nil end
    if BB.release then pcall(BB.release, car) end
    if n > 0 then
        LBo.stats.unstowed = LBo.stats.unstowed + n
        say("she stands -- %d body(ies) back out of her buffer onto the cab floor", n)
    end
    return n
end

-- stowFloorCar(mc, pose): RR_CarBoarders.tickDying's hook (a body that formed as she moved off)
-- In multiplayer the body of a zombie that died ON HER while she moves forms behind her (the death animation
-- plays out while she rolls on, and the body arrives from the server later still), so a scan of her CURRENT
-- plane does not find it and it was left hanging at walkway height where it died (owner, MP testbed
-- 2026-11-03). The body itself is named to the server instead -- it lays it beside her flank, as stowFloor's
-- own lococorpse does. LBo.NAME_DYING_BODY = false: the plane scan only (the defect, for an A/B).
LBo.NAME_DYING_BODY = true
function LBo.stowFloorCar(mc, pose, body)
    if body and mpOn() and LBo.NAME_DYING_BODY and mc and mc.L and mc.L.rec then
        local p = getPlayer and getPlayer()
        local okX, bx, by = pcall(zxy, body)
        if p and okX and bx then
            pcall(sendClientCommand, p, "RailroaderMP", "lococorpse", { id = mc.L.rec.id, x = bx, y = by })
            LBo.stats.toServer = (LBo.stats.toServer or 0) + 1
            LBo.stats.dyingNamed = (LBo.stats.dyingNamed or 0) + 1
            say("a zombie killed on her as she moved -- its body at (%.1f, %.1f) named to the server", bx, by)
            return 1
        end
    end
    return LBo.stowFloor(mc.L, pose)
end

-- the dying zombie: RR_CarBoarders.tickDying with stowLater (the body LIES until she moves off)
local function tickDead(z, r, L, dt)
    local Bo = RR.CarBoarders
    if not (Bo and Bo.tickDying) then return false end
    -- a rider dying on the move is carried with her until it has become a body (else it forms in the air
    -- behind her)
    if r.ride and L and not (r.dying and r.dying.gone) then
        local x, y = LW().toWorld(L.pose, r.ride.u, r.ride.w)
        put(z, x, y)
    end
    local car = L and { pose = L.pose, standing = L.standing, stowLater = LBo.STOW_ON_MOVE, id = L.id,
                        L = L, stowFloor = LBo.stowFloorCar } or nil
    local okT, more = pcall(Bo.tickDying, z, r, car, dt)
    return okT and more
end

-- planFor(r, L, pu, pw, man) -> mode, a, b: RR_LocoBoard.plan, kept on the zombie and asked again only when
-- something it depends on changed -- its zone, the doors, the man (his zone, or seated), the waypoint reached --
-- or PLAN_MS has passed (owner's log 2026-11-02: re-planning every zombie every tick was 5-7 ms of a frame)
LBo.PLAN_MS = 250
function LBo.planFor(r, L, pu, pw, man)
    local P = r.plan
    local q = LB().where(L.g, pu, pw, L.oF, L.oR)
    local zid = q and q.id or "-"
    local mkey = man and (man.seated and "S" or ((LB().where(L.g, man.u, man.w, L.oF, L.oR) or {}).id or "?")) or "-"
    local dkey = (L.oF and "F" or "f") .. (L.oR and "R" or "r")
    local now = LBo.now or 0
    if P and P.zid == zid and P.mkey == mkey and P.dkey == dkey and now - P.at < LBo.PLAN_MS then
        local m = P.mode
        if m == "go" or m == "exit" then
            if math.sqrt((pu - P.a) ^ 2 + (pw - P.b) ^ 2) > LB().C.WAY_EPS then return m, P.a, P.b end
        elseif m == "press" or m == "off" then
            return m, P.a, P.b
        end
        -- "direct" follows a walking man and "hold" a seated one: asked every tick (they cost nothing)
    end
    local mode, a, b = LB().plan(L.g, pu, pw, man, L.oF, L.oR)
    P = P or {}
    P.mode, P.a, P.b, P.zid, P.mkey, P.dkey, P.at = mode, a, b, zid, mkey, dkey, now
    r.plan = P
    LBo.stats.plans = (LBo.stats.plans or 0) + 1
    return mode, a, b
end

-- holdDown(z, t): a rider's getup timer held (a crawler rides as it is)
local function holdDown(z, t)
    if not z:isCrawling() and z:getReanimateTimer() < t then z:setReanimateTimer(t) end
end

-- lead(z, r, L, pu, pw, ta, tb, ds) -> u, w, exit: ds towards (ta, tb) -- unless a zombie taken over before it
-- stands there (the queue) -- through her own walking rule (her zones, the wedges, the cab's furniture)
local function lead(z, r, L, pu, pw, ta, tb, ds)
    local nu, nw, du, dw = RR.EndBoard.step(pu, pw, ta, tb, ds)
    r.queuedNow = false
    if LBo.queued(r, pu, pw, nu, nw) then
        nu, nw = pu, pw
        r.queuedNow = true
        LBo.stats.queued = LBo.stats.queued + 1
    end
    local cu, cw, ex = LW().walk(L.g, pu, pw, nu, nw, L.oF, L.oR, true)
    faceTo(z, L.pose, du, dw)
    r.wa, r.wb, r.wantU, r.wantW, r.gotU, r.gotW = ta, tb, nu, nw, cu, cw
    return cu, cw, ex
end

-- one zombie this client leads ---------------------------------------------------------------------
local function tickZed(z, r, dt, p)
    local h = H()
    local L = findLoco(r.rec)
    if r.death or r.dying or not h.alive(z) then
        r.death = true
        if not tickDead(z, r, L, dt) then release(z, nil) end
        return
    end
    if not L then
        local okZ, zz = pcall(function() return z:getZ() end)
        if okZ and zz and zz - math.floor(zz) > 0.05 then setZ(z, math.floor(zz)) end
        release(z, "the locomotive is gone")
        return
    end
    local g, pose = L.g, L.pose
    -- SHE MOVES: down and ride, or off a ladder
    if not L.standing then
        if not r.ride then
            local A = LB().where(g, r.lu or 0, r.lw or 0, L.oF, L.oR)
            if LBo.RIDE and LB().rideKind(A) == "ride" then
                local okC, crawl = pcall(h.isCrawling, z)
                if not (okC and crawl) then pcall(h.lieDown, z, "floor") end
                local pu, pw = r.lu or 0, r.lw or 0
                if not A then pu, pw = LW().clamp(g, pu, pw, L.oF, L.oR, true) end
                r.ride = { u = pu, w = pw }
                LBo.stats.rideDown = LBo.stats.rideDown + 1
                if LBo.LOG then say("she moved off -- a zombie lies down on her %s and rides", tostring(A and A.id)) end
            else
                release(z, "fell off a ladder as she moved off")
                LBo.stats.fellOff = LBo.stats.fellOff + 1
                return
            end
        end
        local x, y = LW().toWorld(pose, r.ride.u, r.ride.w)
        put(z, x, y)
        setZ(z, (pose.z or 0) + LB().standZ(g, r.ride.u, r.ride.w))
        pcall(holdDown, z, LB().C.LIE_HOLD)
        return
    end
    if r.ride then r.lu, r.lw = r.ride.u, r.ride.w; r.ride = nil end
    local zx, zy = z:getX(), z:getY()
    local lu, lw = LW().toLocal(pose, zx, zy)
    local pu, pw = r.lu or lu, r.lw or lw
    local okC, crawl = pcall(h.isCrawling, z)
    crawl = okC and crawl
    local okF, down = pcall(h.isOnFloor, z)
    r.floor = okF and down and true or false
    down = r.floor and not crawl
    local u, w = pu, pw
    local man = manFor(z, L)
    local mode, a, b
    if down then
        mode = "lying"                      -- on the floor until vanilla gets it up: held where it lies
    else
        mode, a, b = LBo.planFor(r, L, pu, pw, man)
    end
    r.mode = mode
    local okS, st = pcall(h.speedType, z)
    local v = LB().pace(RR.CarBoard.steerSpeed(okS and st or 3), r.kind, crawl)
    if mode == "off" then
        u, w = LW().clamp(g, lu, lw, L.oF, L.oR, true)
    elseif mode == "exit" then
        r.exitT = (r.exitT or 0) + dt
        if r.exitT >= LB().C.EXIT_HOLD then
            local cu, cw, ex = lead(z, r, L, pu, pw, a, b, v * dt)
            if ex == "ground" then setZ(z, pose.z or 0); release(z, "walked down a ladder off her"); return end
            u, w = cu, cw
            LBo.stats.led = LBo.stats.led + 1
        end
    elseif mode == "go" then
        local cu, cw, ex = lead(z, r, L, pu, pw, a, b, v * dt)
        if ex == "ground" then setZ(z, pose.z or 0); release(z, "walked down a ladder off her"); return end
        u, w = cu, cw
        LBo.stats.led = LBo.stats.led + 1
    elseif mode == "press" then
        local id = a
        local pr = r.press
        if not pr or pr.id ~= id then pr = { id = id, t = 0 }; r.press = pr; LBo.stats.pressed = LBo.stats.pressed + 1 end
        pr.t = pr.t + dt
        local pu2, pw2 = LB().doorPoint(g, id)
        local cu, cw = lead(z, r, L, pu, pw, pu2, pw2, v * dt)
        u, w = cu, cw
        local ou, ow = LW().outward(g, id)
        faceTo(z, pose, -ou, -ow)
        local ctx = { roll = RR.EndBoarders and RR.EndBoarders.doorRoll and RR.EndBoarders.doorRoll(z) or 1, pressT = pr.t }
        pcall(h.sandboxCtx, ctx)
        if not mpOn() and RR.EndBoard.opens(ctx) and LDC() and not LDC().isOpen(L.rec, id) then
            if LDC().open(L.rec, id) then
                LBo.stats.opened = LBo.stats.opened + 1
                say("a zombie opened her cab door %s (its own roll)", tostring(id))
            end
        end
    elseif mode == "hold" then
        LBo.stats.held = LBo.stats.held + 1
        if man then faceTo(z, pose, man.u - pu, man.w - pw) end
    elseif mode == "direct" then
        local cu, cw, ex = LW().walk(g, pu, pw, lu, lw, L.oF, L.oR, true)
        if ex == "ground" then setZ(z, pose.z or 0); release(z, "walked down a ladder off her"); return end
        u, w = cu, cw
    end
    -- THE STUCK WATCH (owner, in game 2026-11-02: "it seems unable to climb all the way to the cab door"): a
    -- zombie we lead that has barely moved for STUCK_S is printed once with everything that decides its step --
    -- its zone, height, mode, the waypoint, where the step wanted to go and what her walking rule gave back
    local atPoint = mode == "press" and r.wa ~= nil and math.sqrt((u - r.wa) ^ 2 + (w - r.wb) ^ 2) <= 0.1
    if (mode == "go" or (mode == "press" and not atPoint) or (mode == "exit" and (r.exitT or 0) >= LB().C.EXIT_HOLD))
       and not r.queuedNow then
        local mv = math.sqrt((u - (r.stuckU or u)) ^ 2 + (w - (r.stuckW or w)) ^ 2)
        if r.stuckU == nil or mv > LBo.STUCK_MOVE then
            r.stuckU, r.stuckW, r.stuckT, r.stuckSaid = u, w, 0, false
        else
            r.stuckT = (r.stuckT or 0) + dt
            if r.stuckT >= LBo.STUCK_S and not r.stuckSaid then
                r.stuckSaid = true
                LBo.stats.stuck = (LBo.stats.stuck or 0) + 1
                local q = LB().where(g, u, w, L.oF, L.oR)
                local okZ, zz = pcall(function() return z:getZ() end)
                local line = string.format("STUCK %.1f s on her %s: zone %s at (%.3f, %.3f) z %.3f (zone height %.3f), mode %s%s, waypoint (%s, %s), step wanted (%s, %s), her walk gave (%s, %s); doors F %s R %s; man %s",
                    r.stuckT, tostring(L.id), tostring(q and q.id), u, w, okZ and zz or -1, (pose.z or 0) + LB().standZ(g, u, w),
                    tostring(mode), r.press and (" door " .. tostring(r.press.id)) or "",
                    string.format("%.3f", tonumber(r.wa) or 0), string.format("%.3f", tonumber(r.wb) or 0),
                    string.format("%.3f", tonumber(r.wantU) or 0), string.format("%.3f", tonumber(r.wantW) or 0),
                    string.format("%.3f", tonumber(r.gotU) or 0), string.format("%.3f", tonumber(r.gotW) or 0),
                    L.oF and "open" or "shut", L.oR and "open" or "shut",
                    man and (man.seated and "SEATED" or string.format("walking at (%.2f, %.2f)", man.u, man.w)) or "none")
                say("%s", line)
                LBo.lastStuck = line
            end
        end
    else
        r.stuckU, r.stuckT = nil, 0
    end
    if mode ~= "press" then r.press = nil end
    if mode ~= "exit" then r.exitT = 0 end
    local x, y = LW().toWorld(pose, u, w)
    if math.abs(x - zx) > 1e-4 or math.abs(y - zy) > 1e-4 then put(z, x, y) end
    local hh = LB().standZ(g, u, w)
    setZ(z, (pose.z or 0) + hh)
    r.lu, r.lw = u, w
    r.g.deckZ = hh
    local q = LB().where(g, u, w, L.oF, L.oR)
    r.kind = q and q.kind
    -- our bite across a height (legs from below): a zombie ON her, its man WALKING on her (the seated
    -- driver is vanilla's, in the cab)
    if man and not man.seated and RR.EndBoarders and RR.EndBoarders.bite and LB().onBody(hh) then
        local before = RR.EndBoarders.stats and RR.EndBoarders.stats.bites or 0
        RR.EndBoarders.bite(z, r, p, dt, nil)
        local after = RR.EndBoarders.stats and RR.EndBoarders.stats.bites or 0
        if after > before then LBo.stats.bites = LBo.stats.bites + (after - before) end
    end
end

-- a zombie at a shut cab door bangs on it ---------------------------------------------------------
function LBo.bangTick(z, r, L, dt)
    if not (r.press and LBo.BANG) then return end
    local id = r.press.id
    if LDC().isOpen(L.rec, id) or LDC().isGone(L.rec, id) then return end
    LBo._bangSeen[z] = true
    local E = RR.EndBoard
    local t = LBo.bangT[z]
    if t == nil then t = E.bangDelay(H().rnd()) * 0.5 end
    t = t - dt
    if t <= 0 then
        t = E.bangDelay(H().rnd())
        local x, y, zz = LDC().doorXY(L.rec, id)
        if x and RR.Sound and RR.Sound.oneShotAt then
            pcall(RR.Sound.oneShotAt, L.rec, E.C.BANG_SOUND, 1.0, x, y, zz)
        end
        -- the first few bangs said in the log, where they sound (owner, 2026-11-02: "no sound in iso")
        if (LBo.stats.bangs or 0) < LBo.BANG_LOG then
            say("bang on her cab door %s: %s at (%.2f, %.2f, %.2f)%s", tostring(id), tostring(E.C.BANG_SOUND),
                tonumber(x) or -1, tonumber(y) or -1, tonumber(zz) or -1, x and "" or " -- NO doorway point, not played")
        end
        local okP, zx, zy = pcall(zxy, z)
        if okP and addSound then
            pcall(addSound, z, math.floor(zx), math.floor(zy), 0, E.C.NOISE_R, E.C.NOISE_R)
        end
        LBo.stats.bangs = LBo.stats.bangs + 1
        local near, sq = 1, 1
        if okP and RR.EndBoarders and RR.EndBoarders.thumpers then near, sq = RR.EndBoarders.thumpers(zx, zy) end
        local okB, broke = pcall(LDC().bang, L.rec, id, near, sq)
        if okB and broke then say("her cab door %s BROKEN by the zombies", tostring(id)) end
    end
    LBo.bangT[z] = t
end

-- round her hull to a ladder's foot -----------------------------------------------------------------
local steerScratch = {}
local steerSeen = {}
local function steerBlocked(rec, lu, lw, nu, nw)
    local E = RR.EndBoard
    for _, o in pairs(LBo.zed) do
        if o.rec == rec and not o.death and not o.dying and not o.floor and o.lu
           and E.queueHold(lu, lw, nu, nw, o.lu, o.lw, LB().C.QUEUE_GAP) then
            return true
        end
    end
    for _, o in ipairs(steerSeen) do
        if o[1] == rec and E.queueHold(lu, lw, nu, nw, o[2], o[3], LB().C.QUEUE_GAP) then return true end
    end
    return false
end
local function steerRound(z, L, lu, lw, dt)
    local B, E, h = RR.CarBoard, RR.EndBoard, H()
    if not L.targets then
        L.targets = LB().steerTargets(L.g, L.oF, L.oR, L.man, L.W, {})
    end
    if #L.targets == 0 then return false end
    -- WHILE IT IS TAKEN ROUND IT IS OURS: it starts from where the steer last put it, not from where the
    -- engine's walk moved it since. Claimed off the hull clamp, that walk goes straight at the man inside her
    -- hull at about the steer's own pace and undid it every frame -- the harness measured 0.01 tiles/s round
    -- her (the caboose's 2026-10-15 "they reach a stair only when they happen on its foot", accepted there)
    local at = LBo.steerAt[z]
    if at and at.rec == L.rec and LBo.steered[z] and LBo.STEER_OWN then lu, lw = at.u, at.w end
    local okS, st = pcall(h.speedType, z)
    local v = B.steerSpeed(okS and st or 3)
    local nu, nw, du, dw
    if E.outlineDist(L.A, L.W, lu, lw) > B.C.STEER_CONTACT then
        nu, nw, du, dw = E.toOutline(L.A, L.W, lu, lw, v * dt)
    else
        nu, nw, du, dw = B.steer(L.A, L.W, lu, lw, L.targets, v * dt)
    end
    if not nu then return false end
    if steerBlocked(L.rec, lu, lw, nu, nw) then
        if E.outlineDist(L.A, L.W, lu, lw) > B.C.STEER_CONTACT then return false end
        local hu, hw = B.fromPerim(L.A, L.W, B.toPerim(L.A, L.W, lu, lw))
        local x, y = LW().toWorld(L.pose, hu, hw)
        put(z, x, y)
        faceTo(z, L.pose, du, dw)
        LBo.steered[z] = LBo.now or 0
        LBo.steerAt[z] = { rec = L.rec, u = hu, w = hw }
        steerSeen[#steerSeen + 1] = { L.rec, hu, hw }
        return true
    end
    steerSeen[#steerSeen + 1] = { L.rec, nu, nw }
    LBo.steered[z] = LBo.now or 0
    LBo.steerAt[z] = { rec = L.rec, u = nu, w = nw }
    local x, y = LW().toWorld(L.pose, nu, nw)
    put(z, x, y)
    faceTo(z, L.pose, du, dw)
    LBo.stats.steered = LBo.stats.steered + 1
    return true
end

-- the tick -------------------------------------------------------------------------------------------
local function wantsScan(L, now)
    if L.man then return true end
    return (LBo.fresh[L.rec] or 0) > now
end

-- busy(): a zombie of ours is in hand (led, steered, gravity off): the tick runs to finish it even with
-- no locomotive near any player (RR_Near). No next() in Kahlua: a pairs() that returns on its first key.
function LBo.busy()
    for _ in pairs(LBo.zed) do return true end
    for _ in pairs(LBo.steered) do return true end
    for _ in pairs(suspended) do return true end
    return false
end

function LBo.tick()
    -- nothing of ours near any player (RR_Near, 2026-11-04): no walkway to climb; the locomotive list is
    -- emptied so zuWanted lets OnZombieUpdate go
    local N = RR.Near
    if N and N.idle() and not LBo.busy() then
        local list = LBo.locos
        for k = #list, 1, -1 do list[k] = nil end
        lastMs = nil
        return
    end
    local now = nowMs()
    local dt = lastMs and math.max(0, math.min(0.1, (now - lastMs) / 1000)) or 0
    lastMs = now
    LBo.now = now
    for z, t in pairs(LBo.steered) do
        if now - t > LBo.STEER_CLAIM_MS then LBo.steered[z] = nil; LBo.steerAt[z] = nil end
    end
    local h = H()
    for z in pairs(suspended) do if h then pcall(h.climbOff, z) end; suspended[z] = nil end
    if not (LW() and LB() and h and RR.CarBoard and RR.EndBoard) then return end
    if blocked() or not LB().C.ENABLED then
        for z in pairs(LBo.zed) do release(z, nil) end
        return
    end
    if not LBo.enabled then
        for z in pairs(LBo.zed) do release(z, nil) end
        return
    end
    local p = getPlayer()
    if not p then return end
    buildLocos(p:getX(), p:getY(), now)
    for z, r in pairs(LBo.zed) do
        tickZed(z, r, dt, p)
        local rr = LBo.zed[z]
        if rr and rr.press then
            local L = findLoco(rr.rec)
            if L and L.standing and not mpOn() then LBo.bangTick(z, rr, L, dt) end
        end
    end
    for k in pairs(LBo.bangT) do if not LBo._bangSeen[k] then LBo.bangT[k] = nil end end
    for k in pairs(LBo._bangSeen) do LBo._bangSeen[k] = nil end
    for k = #steerSeen, 1, -1 do steerSeen[k] = nil end
    -- the zombies near her: only while somebody is on her (or the fresh window after she came near)
    local any = false
    for _, L in ipairs(LBo.locos) do if L.standing and wantsScan(L, now) then any = true; break end end
    if any and RR.ZombieSnap then
        local n, objs, xs, ys, zs = RR.ZombieSnap.get()
        LBo.stats.scans = (LBo.stats.scans or 0) + 1
        for k = 1, n or 0 do
            local zx, zy = xs[k], ys[k]
            for _, L in ipairs(LBo.locos) do
                local reach = L.A + LB().C.APPROACH + 1
                if L.standing and wantsScan(L, now) and (zx - L.pose.x) ^ 2 + (zy - L.pose.y) ^ 2 <= reach * reach then
                    local z = objs[k]
                    if z and not LBo.zed[z] and h.alive(z) and h.owned(z)
                       and not (RR.CarBoarders.board and RR.CarBoarders.board[z])
                       and not (RR.EndBoarders and RR.EndBoarders.zed and RR.EndBoarders.zed[z]) then
                        LBo.scanOne(z, L, zx, zy, zs[k] or 0, dt)
                    end
                    break
                end
            end
        end
    end
    -- her edges: moving off puts the bodies away; standing again lays the buffered ones back
    for _, L in ipairs(LBo.locos) do
        local rec = L.rec
        if L.standing then
            LBo.standPose[rec] = H().copyPose(L.pose, LBo.standPose[rec])
            if LBo.wasStanding[rec] ~= true and LBo.STOW_ON_MOVE then LBo.unstowPending[rec] = 0 end
            local due = LBo.unstowPending[rec]
            if due and now >= due then
                local okU, n = pcall(LBo.unstow, L)
                if okU and n ~= false then LBo.unstowPending[rec] = nil else LBo.unstowPending[rec] = now + 1000 end
            end
        else
            if LBo.wasStanding[rec] and LBo.STOW_ON_MOVE then LBo.stowFloor(L, LBo.standPose[rec] or L.pose) end
            local BB = RR.BodyBuffer
            if BB and BB.follow and BB.objs and BB.objs[L.id] then pcall(BB.follow, bufferCar(L)) end
        end
        LBo.wasStanding[rec] = L.standing
    end
end

-- scanOne(z, L, x, y, zz, dt): a zombie near her that nobody leads -- standing on her (a load): taken over;
-- at a ladder's foot after the man on her: taken over; pressed against her plating after him: steered round
function LBo.scanOne(z, L, x, y, zz, dt)
    local lu, lw = LW().toLocal(L.pose, x, y)
    -- one being taken round is where the steer put it (the engine's walk since is not its own -- steerRound)
    local at = LBo.steerAt[z]
    if at and at.rec == L.rec and LBo.STEER_OWN then lu, lw = at.u, at.w end
    local r, hgt = LB().standOn(L.g, lu, lw, zz - (L.pose.z or 0), L.oF, L.oR)
    if r and LB().onBody(hgt) then
        adopt(z, L, lu, lw, "found standing on her")
        return
    end
    local h = H()
    local okF, fl = pcall(h.isOnFloor, z)
    local okC, cr = pcall(h.isCrawling, z)
    if okF and fl and not (okC and cr) then return end
    local near = RR.EndBoard.outlineDist(L.A, L.W, lu, lw) <= LB().C.APPROACH
    local man = manFor(z, L, near)
    if not man then return end
    if r and r.kind == "ladder" then
        -- at a ladder's foot: only one from which he can be reached (else it goes on round) -- the ladders the
        -- steer is offered, cached per locomotive per tick (a plan per zombie per tick was the cost)
        if not L.targets then L.targets = LB().steerTargets(L.g, L.oF, L.oR, L.man, L.W, {}) end
        local fu = 0.5 * (r.u0 + r.u1)
        for _, t in ipairs(L.targets) do
            if math.abs(t[1] - fu) < 1e-6 and (t[2] < 0) == (lw < 0) then
                adopt(z, L, lu, lw, "at a ladder's foot")
                return
            end
        end
    end
    if near then steerRound(z, L, lu, lw, dt) end
end

-- pinFor(rec): RR_TrainEntity's tick, right after her pose -- the riders lying on her are written on the
-- pose she was just given (the rider-camera lesson: a tick early and they trail her by v*dt)
function LBo.pinFor(rec)
    local pose = rec and poseOf(rec)
    if not pose then return end
    for z, r in pairs(LBo.zed) do
        if r.rec == rec and r.ride and not (r.dying and r.dying.gone) then
            local x, y = LW().toWorld(pose, r.ride.u, r.ride.w)
            put(z, x, y)
        end
    end
end

-- claims(z): the hull clamp leaves a zombie on her (or being taken round her) alone
function LBo.claims(z)
    local r = LBo.zed[z]
    if r and not (r.dying and r.dying.gone) then return true end
    local t = LBo.steered[z]
    return t ~= nil and LBo.now ~= nil and LBo.now - t <= LBo.STEER_CLAIM_MS
end

-- rides(z): a zombie ON her -- the crush leaves it alone. EVERY one we hold on her, not only while she moves
-- (owner, in game 2026-11-02: "they lie the whole ride, and at the stop they all die as if run over"): RR_Crush
-- keeps sweeping for ROLL_GRACE after she stops and kills any body lying in her box at any speed -- and at the
-- stop the riders are still lying there, now with no `ride`. One at a ladder's mouth is on the ground beside
-- her, outside her box.
function LBo.rides(z)
    local r = LBo.zed[z]
    if r == nil then return false end
    if r.dying ~= nil then return not r.dying.gone end
    return true
end

-- lying(z): on the floor (knocked down, riding lying, a crawler) -- a man steps over it, as vanilla's
-- zombies walk over the fallen
local function isDown(z) return z:isOnFloor() == true or z:isCrawling() == true end
local function lying(z)
    local ok, d = pcall(isDown, z)
    return ok and d == true
end

-- doorBlockers(rec, id, out) -> out, n: the zombies on her that stand in door id's doorway or on its
-- landing (owner 2026-11-02: a lying one is not counted -- LYING_BLOCKS). out is wiped and refilled.
function LBo.doorBlockers(rec, id, out)
    out = out or {}
    for i = #out, 1, -1 do out[i] = nil end
    if not (LBo.DOOR_BLOCK and rec and id) then return out, 0 end
    local g, oF, oR
    for z, r in pairs(LBo.zed) do
        if r.rec == rec and not r.death and not r.dying and r.lu then
            if not g then
                g = LW().geom(sizeOf(rec))
                oF, oR = doors(rec)
            end
            if LB().blocks(g, r.lu, r.lw, id, oF, oR) then
                if LBo.LYING_BLOCKS or not lying(z) then
                    out[#out + 1] = z
                else
                    LBo.stats.steppedOver = LBo.stats.steppedOver + 1
                end
            end
        end
    end
    return out, #out
end

-- doorBlocked(rec, id) -> true when a zombie on her STANDS in door id's doorway or on its landing: the
-- man cannot simply step out by it -- he has to force his way out (RR_LeaveCabAction, `force`)
local scratch = {}
function LBo.doorBlocked(rec, id)
    local _, n = LBo.doorBlockers(rec, id, scratch)
    for i = #scratch, 1, -1 do scratch[i] = nil end
    if n > 0 then
        LBo.stats.blocked = LBo.stats.blocked + 1
        return true
    end
    return false
end

-- shoveOut(rec, id) -> n: the man forces his way out by door id (owner 2026-11-02, the way out of the
-- trap of zombies at both doors): every zombie still standing in that doorway or on its landing is
-- knocked off its feet -- vanilla's IsoZombie.knockDown, the zombie falls and gets up on its own timer
-- -- and he steps out over them. Called at the end of the force bar.
local function knock(z) z:knockDown(false) end
function LBo.shoveOut(rec, id)
    local list, n = LBo.doorBlockers(rec, id, {})
    for i = 1, n do
        if pcall(knock, list[i]) then LBo.stats.shoved = LBo.stats.shoved + 1 end
    end
    LBo.stats.forcedOut = LBo.stats.forcedOut + 1
    say("forced out by door %s: %d zombie(s) knocked down", tostring(id), n)
    return n
end

-- standingOn(z) -> L, lu, lw: a STANDING locomotive this zombie stands on, at that zone's height
function LBo.standingOn(z)
    local zx, zy, zz = z:getX(), z:getY(), z:getZ() or 0
    for _, L in ipairs(LBo.locos) do
        if L.standing then
            local reach = L.A + 1
            if (zx - L.pose.x) ^ 2 + (zy - L.pose.y) ^ 2 <= reach * reach then
                local lu, lw = LW().toLocal(L.pose, zx, zy)
                local r, hgt = LB().standOn(L.g, lu, lw, zz - (L.pose.z or 0), L.oF, L.oR)
                if r and LB().onBody(hgt) then return L, lu, lw end
            end
        end
    end
    return nil
end

-- OnZombieUpdate: gravity off for a led zombie's own update (it fires before updateFalling); a zombie of
-- ours standing on her that nobody leads (a load) is taken over HERE, before vanilla drops it
function LBo.onZombieUpdate(z)
    LBo.zuCalls = LBo.zuCalls + 1
    local h = H()
    if not h then return end
    local r = LBo.zed[z]
    if r then
        if r.dying and r.dying.gone then return end
        if h.noRagdoll then pcall(h.noRagdoll, z) end
        if pcall(h.climbOn, z) then suspended[z] = true end
        pcall(h.zeroFall, z)
        return
    end
    if LBo.enabled and mpOn() and not blocked() and not h.owned(z) then
        LBo.observe(z, h)
        return
    end
    if not LBo.enabled or blocked() or not h.owned(z) then return end
    local okA, L, lu, lw = pcall(LBo.standingOn, z)
    if okA and L then
        adopt(z, L, lu, lw, "found standing on her")
        if h.noRagdoll then pcall(h.noRagdoll, z) end
        if pcall(h.climbOn, z) then suspended[z] = true end
        pcall(h.zeroFall, z)
    end
end

-- observe(z, h): W7e -- an OBSERVER's copy of a zombie on her (another client owns it): its z reaches us as a
-- byte, so on her zones (by the plane) it is held at the zone's height, gravity off for its own update -- as
-- an observer holds a man on a car's deck (RR_MPClient.holdRemoteDecks)
LBo.observed = 0
function LBo.observe(z, h)
    local okP, zx, zy = pcall(zxy, z)
    if not okP then return false end
    for _, L in ipairs(LBo.locos) do
        local reach = L.A + 1
        if (zx - L.pose.x) ^ 2 + (zy - L.pose.y) ^ 2 <= reach * reach then
            local lu, lw = LW().toLocal(L.pose, zx, zy)
            local r = LW().zoneOf(L.g, lu, lw, L.oF, L.oR, true)
            if r and r.kind ~= "ladder" then
                setZ(z, (L.pose.z or 0) + LW().standZ(L.g, lu, lw))
                if pcall(h.climbOn, z) then suspended[z] = true end
                pcall(h.zeroFall, z)
                LBo.observed = LBo.observed + 1
                return true
            end
        end
    end
    return false
end

-- zuWanted(): OnZombieUpdate is subscribed only while it has work (RR_EventGate): a zombie we lead, or one
-- being taken round her, or a locomotive near with somebody on her / in the fresh window after she came near
-- (no next(): Kahlua has none)
function LBo.zuWanted()
    for _ in pairs(LBo.zed) do return true end
    for _ in pairs(LBo.steered) do return true end
    local now = LBo.now or 0
    for _, L in ipairs(LBo.locos) do
        if L.man or (LBo.fresh[L.rec] or 0) > now then return true end
    end
    return false
end
function LBo.zuSync()
    if RR.EventGate then RR.EventGate.sync("LocoBoarders", "OnZombieUpdate", LBo.onZombieUpdate, LBo.zuWanted()) end
end

function LBo.report()
    print("[Railroader] loco zombies: enabled=" .. tostring(LBo.enabled) .. " blocked=" .. tostring(blocked())
          .. " RIDE=" .. tostring(LBo.RIDE) .. " BANG=" .. tostring(LBo.BANG) .. " DOOR_BLOCK=" .. tostring(LBo.DOOR_BLOCK))
    local s = LBo.stats
    print(string.format("  cost: zombie scans %d tick(s); OnZombieUpdate calls %d (subscribed now: %s)",
        s.scans or 0, LBo.zuCalls, tostring(LBo.zuWanted())))
    print(string.format("  adopted %d, taken round her plating %d ticks, led %d ticks (queued %d), held by the seated man %d, walked down %d",
        s.adopted, s.steered, s.led, s.queued, s.held, s.exits))
    print(string.format("  doors: pressed %d, opened by a roll %d, bangs %d; a standing zombie in the doorway %d",
        s.pressed, s.opened, s.bangs, s.blocked))
    print(string.format("  way out: stepped over a lying one %d, forced out %d (zombies knocked down %d); LYING_BLOCKS=%s",
        s.steppedOver, s.forcedOut, s.shoved, tostring(LBo.LYING_BLOCKS)))
    print(string.format("  she moved: rode lying %d, fell off a ladder %d; bites across a height %d",
        s.rideDown, s.fellOff, s.bites))
    print(string.format("  STUCK (led, barely moving %.1f s) %d%s", LBo.STUCK_S, s.stuck or 0,
        LBo.lastStuck and ("; last: " .. LBo.lastStuck) or ""))
    print(string.format("  bodies: into her buffer %d, down beside her %d, back onto the cab floor %d (STOW_ON_MOVE=%s); NaN refused %d",
        s.toBuffer, s.toGround, s.unstowed, tostring(LBo.STOW_ON_MOVE), s.nanRefused))
    local ctx = {}
    if H() then pcall(H().sandboxCtx, ctx) end
    print(string.format("  sandbox cognition %s, door-opening %s%%", tostring(ctx.cognition), tostring(ctx.doorPct)))
    if #LBo.locos == 0 then print("  no locomotive within " .. LBo.REACH .. " tiles") end
    for _, L in ipairs(LBo.locos) do
        print(string.format("  her %s: %s, door F %s, door R %s, man %s", tostring(L.id),
            L.standing and "standing" or "MOVING", L.oF and "open" or "shut", L.oR and "open" or "shut",
            L.man and (L.man.seated and "SEATED" or string.format("walking at (%.2f, %.2f)", L.man.u, L.man.w)) or "none"))
    end
    for z, r in pairs(LBo.zed) do
        local st = ""
        pcall(function()
            st = string.format("z=%.3f at (%.2f, %.2f) %s mode %s%s%s onFloor=%s", z:getZ(), r.lu or 0, r.lw or 0,
                tostring(r.kind), tostring(r.mode), r.ride and " RIDING" or "",
                r.press and string.format(" pressing door %s for %.1f s", tostring(r.press.id), r.press.t) or "",
                tostring(z:isOnFloor()))
        end)
        print("    on her " .. tostring(r.carId) .. ": " .. st)
    end
end

-- registered from OnGameStart: after RR_TrainEntity's tick has posed her this frame (load order is
-- alphabetical -- a load-time registration would read last frame's pose, the rider-camera lesson)
local function start()
    Events.OnTick.Add(LBo.tick)
    if RR.EventGate then
        Events.OnTick.Add(LBo.zuSync)
    elseif Events.OnZombieUpdate then Events.OnZombieUpdate.Add(LBo.onZombieUpdate) end
end
if Events and Events.OnGameStart then Events.OnGameStart.Add(start) end

print("[Railroader] RR_LocoBoarders.lua: loaded OK (zombies on the locomotive, singleplayer)")

return LBo
