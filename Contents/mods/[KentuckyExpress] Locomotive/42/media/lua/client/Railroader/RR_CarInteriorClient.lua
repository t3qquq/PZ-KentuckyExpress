--***********************************************************************
-- Railroader / RR_CarInteriorClient -- WALKING INSIDE A STANDING CAR (singleplayer).
--
-- The adapter over the pure RR_CarInterior (owner, 2026-09-24). A player on the ground at a
-- car's doorway presses E: a climb plays (vanilla's window-climb clips, two halves) and ends
-- with him on the deck at the deck's height, where he walks, runs and aims as anywhere else.
-- At a doorway E climbs him down the same way; walking out of a doorway WITHOUT E drops him:
-- vanilla's own bump fall, and a chance of a light injury (RR_CarInterior.fallInjury).
--
-- WHAT HOLDS HIM THERE, per tick:
--   * height -- RR_SeatHold, the cab floor's recipe: the fall state zeroed and gravity
--     switched off for his own update (OnPlayerUpdate -> suspend, released on OnTick), so a
--     fast-forward frame cannot fall him through the deck;
--   * walls -- RR_CarInterior.constrain in the car's frame, measured from the pose the car
--     had LAST tick and written from the one it has now. For a standing car the two are the
--     same; the difference is the carry a moving car will need in multiplayer;
--   * the hull clamp (RR_Collider) leaves him alone -- exempt() -- or it would throw him off
--     the deck at the first tick, the car's bbox being exactly where he stands.
--
-- WHAT HE SEES: the car opens. The riding body is ONE mesh; while he is inside (from the
-- moment he is over the sill) its alpha dissolves to HIDDEN and the cut-away parts of the
-- S4 stand -- floor, the far walls, the far door -- are spawned on the car's origin and
-- dissolve in. Walls on the camera's side are never drawn. The dissolve is a DITHER in the
-- shader (42/media/shaders/rr_car.frag): a fragment is drawn opaque or discarded, so a
-- dissolving wall never writes depth over the interior behind it -- S4 found that any
-- visible alpha on this pipeline deletes what is drawn after it, and recorded smooth fading
-- as impossible; screen-door transparency is the way round it. ONE OWNER OF ALPHA: this file
-- writes `u._intAlpha`, RR_Cars writes it to the body (drawBodySP, pinAlpha).
--
-- A STANDING car in singleplayer (owner, 2026-09-24): in singleplayer nobody can drive while he is
-- in a car. On a server (steps 5c-1 / 5c-2) somebody can: a MOVING car carries him PINNED where he
-- stood (Cl.ride, re-projected every tick and from the MP render pass -- pinRideFor), and at the
-- open doorway he rides in E is a JUMP (Cl.jump), priced by the server.
-- A DERAILED car is a standing car too (owner, 2026-09-24: the refusal is lifted). Its
-- `u.pose` is its frozen wreck pose (RR_Cars draws a wreck at `u.wreck`, pin 0), so the deck
-- and the walls are measured where it lies. Lifted back onto the rails with him inside, the
-- walk tick carries him: it reads his place in LAST tick's frame and writes it in this one's.
--
-- NOT HERE, named: items dropped inside land on the ground square UNDER the deck (the "Car
-- floor" container, ROLLING_STOCK_DESIGN 8.4, is its own step); the loot panel still offers
-- ground containers beside the car; the multiplayer half (the server's copy is at ground z and
-- is thrown out by RR_ServerCollision).
--
--   RR.CarInteriorClient.report()     where he is, in the car's frame, and what holds him
--   RR.CarInteriorClient.enabled      live knob; false = no climbing in (a man inside is let out)
--***********************************************************************

RR = RR or {}
local Cl = {}
RR.CarInteriorClient = Cl

Cl.enabled = true
Cl.CLIMB_IN_TIME = 150    -- FALLBACK only: the climb-in ends on the clip's own end event
Cl.CLIMB_OUT_TIME = 120   -- FALLBACK only: the climb-down ends on the vault clip's 0.70 event
-- where the climb-in is CUT: RR_CarClimbOver (the window-climb end clip) reports every 5 %;
-- at this fraction his foot is in the opening and he is snapped onto the deck. Live -- tune it
-- from the console without a restart (0.05 .. 0.60, or 1.0 = the whole clip).
Cl.CLIMB_CUT_PC = 0.10
Cl.PART_LINGER = 3.0      -- s: parts stay spawned this long after he leaves (no churn at a door)
Cl.MD_PART = "rrIntPart"

-- isPartType(ty): an animal type of some kind's INSIDE SET (interiorParts: prefix .. lower(name)) --
-- this file's own decoration. RR_MPClient asks it so that an inside part is never taken for a car
-- body or a wire id (Task 3.F phase 9-0 audit). Deliberately NOT in RR_Consist.isPartType: that list
-- also feeds RR_MPClient's orphan-part sweep, which would remove the inside view this file keeps
-- for as long as he stands in the car (no unit holds those parts).
function Cl.isPartType(ty)
    if type(ty) ~= "string" then return false end
    local K = RR.Consist and RR.Consist.KINDS
    for _, k in pairs(K or {}) do
        local spec = k.interiorParts
        if spec then
            local pre = spec.prefix or ""
            for _, part in ipairs(spec.parts or {}) do
                if part.name and ty == pre .. string.lower(part.name) then return true end
            end
        end
    end
    return false
end

Cl.cur = nil       -- { id, kind, g, lastPose }  -- he is on the deck of this car
Cl.GONE_GRACE_MS = 2000   -- run 5: a car missing for a moment holds him this long before he is let go (0 = at once)
Cl.climb = nil     -- the climb action running (it owns his position)
Cl.view = nil      -- { id, kind, parts = { name -> {animal, behavior, alpha} }, closedFor }
Cl.lastFall = nil  -- for report(): the arithmetic of the last fall

local function Int() return RR.CarInterior end

-- STEP 5c-1 (2026-09-27, ROLLING_STOCK_DESIGN part XII): ON A CONNECTED CLIENT TOO. His own client
-- owns his body, so the climb, the walls and the deck height are done here exactly as in
-- singleplayer and reach the server in his own packets; the server holds its copy of him at deck
-- height and spares him the crush (RR_ServerTrain.deckHold / onDeck), and rolls the fall of a walk
-- out without E, his body damage being the server's (cardeckout -> cardeckfall).
local function mp() return RR.MPClient ~= nil end
local function blocked()
    if mp() then return Cl.MP == false end
    if RR.MP and RR.MP.blocked and RR.MP.blocked() then return true end
    return false
end
Cl.MP = true       -- live: false stands the deck down on a connected client (the 5b behaviour)

local function say(fmt, ...)
    if select("#", ...) > 0 then print("[Railroader] car interior: " .. string.format(fmt, ...))
    else print("[Railroader] car interior: " .. tostring(fmt)) end
end

local function halo(p, key, good)
    local txt = getText(key)
    if not (p and HaloTextHelper) then return end
    if good then pcall(HaloTextHelper.addGoodText, p, txt) else pcall(HaloTextHelper.addBadText, p, txt) end
end

-- the car ------------------------------------------------------------------------------------
local recs = {}

-- findUnit(id) -> rec, i, u  (the car whose animal id is `id`, in any train or cut)
local function findUnit(id)
    if id == nil or not (RR.Body and RR.Body.records) then return nil end
    RR.Body.records(recs)
    for _, rec in ipairs(recs) do
        local units = rec.units
        if units then
            for i = 1, #units do
                if units[i].id == id then return rec, i, units[i] end
            end
        end
    end
    return nil
end

-- the car's DRAWN pose: RR_Cars posed `u.pose` this tick; a car turned end for end faces back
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

local function standing(rec)
    if rec.isCut then return true end
    local v = math.abs(rec.drive and rec.drive.v or 0)
    -- on a connected client the server's own speed counts too: the prediction may lead it
    if mp() then v = math.max(v, math.abs(tonumber(rec._sV) or 0)) end
    return v < Int().C.V_STAND
end

-- speedOf(rec): the car's speed as this client believes it (5c-2: the jump is priced on it here in
-- singleplayer; the server prices it again on its own copy)
local function speedOf(rec)
    if rec.isCut then return 0 end
    local v = math.abs(rec.drive and rec.drive.v or 0)
    if mp() then v = math.max(v, math.abs(tonumber(rec._sV) or 0)) end
    return v
end

local function isCarUnit(rec, i)
    if RR.Cars and RR.Cars.isCar then return RR.Cars.isCar(rec, i) == true end
    return false
end

-- doorOpen(u, side): may he pass the doorway on this side? Its SLIDING DOOR decides
-- (RR_CarDoor, 2026-09-24): a shut door is a wall. A kind with no doors: always.
local function doorOpen(u, side)
    local D = RR.CarDoor
    if not D then return true end
    return D.passable(u, side)
end
Cl.doorOpen = doorOpen

-- endOpen(u) -> openPos, openNeg: may he WALK through the END doorway at +u / -u? (an end-door car --
-- the caboose, Task 3.F phase 3). Its hinged doors are addressed front -1 / rear +1, but the walking
-- zones are by END, so the door at c > 0 decides +u.
-- A doorway is a wall ONLY WHILE ITS DOOR IS SHUT (owner, 2026-10-09): open or still swinging, he
-- walks through it, and the leaf is not a wall either. Phase 3's first cut made the moving leaf a wall
-- (RR_CarDoor.leafPush) and the doorway passable only from PASS open -- shut from inside, the door
-- caught a man between itself and the wall. A door that shuts on him in its doorway puts him in the
-- nearest zone, cabin or platform (RR_CarInterior.zoneWalk), never inside the wall.
function Cl.endOpen(u)
    local D = RR.CarDoor
    local op, on = true, true
    if D and D.list and u then
        for _, s in ipairs(D.list(u.kind) or {}) do
            if D.isSwing(s) then
                local pass = D.frac(u, s.side) > 0
                if (tonumber(s.c) or 0) > 0 then op = pass else on = pass end
            end
        end
    end
    return op, on
end

-- noDoorGeom(g): the same interior with its doorways walled in, cached per geometry table
local noDoor = {}
function Cl.noDoorGeom(g)
    local h = noDoor[g]
    if not h then
        h = { deckZ = g.deckZ, halfLen = g.halfLen, walkLen = g.walkLen, halfWid = g.halfWid, doors = {} }
        noDoor[g] = h
    end
    return h
end

-- nearestDoor(p) -> { rec, i, u, g, pose, side, ud } for the doorway he stands at, or nil
local scratchPose = {}
local function nearestDoor(p)
    local I = Int()
    if not (RR.Body and RR.Body.records) then return nil end
    local px, py = p:getX(), p:getY()
    RR.Body.records(recs)
    local best, bw = nil, nil
    for _, rec in ipairs(recs) do
        local units = rec.units
        if units then
            for i = 1, #units do
                local u = units[i]
                local g = I.geom(u.kind)
                if g and u.animal and isCarUnit(rec, i) then
                    local pose = carPose(u, scratchPose)
                    if pose then
                        local lu, lw = I.toLocal(pose, px, py)
                        local side, ud = I.doorFromOutside(g, lu, lw)
                        if side then
                            local dw = math.abs(math.abs(lw) - g.halfWid)
                            if not bw or dw < bw then
                                best = { rec = rec, i = i, u = u, g = g, pose = copyPose(pose), side = side, ud = ud }
                                bw = dw
                            end
                        end
                    end
                end
            end
        end
    end
    return best
end

-- standAt(p) -> rec, i, u, g, pose, lu, lw: the STANDING end-door car (a caboose) on whose zones he
-- stands, at their height (RR_CarInterior.onDeck: the cabin, a doorway, a platform, a stair or its
-- mouth on the ground); nil otherwise. Nobody climbs onto a caboose: he WALKS up its stairs, and a
-- man found here is on it (the tick adopts him) -- and the hull clamp leaves him alone even before
-- that tick has run (exempt), or it would push him off the bottom step it is standing him on.
Cl._standPose = {}
function Cl.standAt(p)
    local I = Int()
    if not (p and I and I.isEnd and RR.Body and RR.Body.records) then return nil end
    local px, py, pz = p:getX(), p:getY(), p:getZ() or 0
    RR.Body.records(recs)
    for _, rec in ipairs(recs) do
        local units = rec.units
        if units and standing(rec) then
            for i = 1, #units do
                local u = units[i]
                local g = I.geom(u.kind)
                if g and I.isEnd(g) and u.animal and isCarUnit(rec, i) then
                    local pose = carPose(u, Cl._standPose)
                    if pose then
                        local dx, dy = px - pose.x, py - pose.y
                        if dx * dx + dy * dy < 64 then
                            local lu, lw = I.onDeck(g, pose, px, py, pz)
                            if lu then return rec, i, u, g, pose, lu, lw end
                        end
                    end
                end
            end
        end
    end
    return nil
end

-- where(p) -> g, u, w, carId, kind: his point in the frame of the END-DOOR car (a caboose) he is on, or
-- nil (Task 3.F phase 7 -- RR_ShelterClient's binding of RR_Shelter.bindWhere). Riding, the point he is
-- pinned at (c.ride); walking, his own position in the car's DRAWN frame.
local wherePose = {}
function Cl.where(p)
    local c = Cl.cur
    if not (c and c.g and p == getPlayer()) then return nil end
    local I = Int()
    if not (I and I.isEnd and I.isEnd(c.g)) then return nil end
    if c.ride then return c.g, c.ride.u, c.ride.w, c.id, c.kind end
    local _, _, u = findUnit(c.id)
    local pose = u and carPose(u, wherePose)
    if not pose then return nil end
    local lu, lw = I.toLocal(pose, p:getX(), p:getY())
    return c.g, lu, lw, c.id, c.kind
end

-- writing the player ---------------------------------------------------------------------------
local function writeXY(p, x, y)
    p:setX(x); p:setY(y)
    p:setNextX(x); p:setNextY(y)
end
local function writeZ(p, z) p:setZ(z) end

function Cl.place(p, x, y, z)
    pcall(writeXY, p, x, y)
    pcall(writeZ, p, z)
    if RR.SeatHold then RR.SeatHold.hold(p, z) end
end

local function face(p, dx, dy) p:setForwardDirection(dx, dy) end

-- exempt(p): the hull clamp must not touch a man on a deck or on a sill. NOT a man still on
-- the ground waiting out the no-clip step in -- the clamp is what keeps him out of the hull.
-- aboardCar(p) -> true while the local player is ON a car: its deck, a caboose's cabin,
-- platform or stairs, or mid-climb. Servicing a car is an outside job (owner, 2026-10-09):
-- the inspect / repair menu (RR_DieselFluidBridge) and the repair bars ask this, as they
-- ask Ride.current for the cab -- (AQ) one step along.
function Cl.aboardCar(p)
    p = p or getPlayer()
    if not p or p ~= getPlayer() then return false end
    if Cl.cur ~= nil or Cl.climb ~= nil then return true end
    return Cl.enabled and Cl.standAt(p) ~= nil or false
end

function Cl.exempt(p)
    if p ~= getPlayer() then return false end
    if Cl.cur ~= nil then return true end
    local c = Cl.climb
    if c == nil then
        -- a caboose: a man walking onto its stairs is on it before the walk tick adopts him
        return Cl.enabled and not blocked() and Cl.standAt(p) ~= nil
    end
    return not (c.noAnim and c.dirIn)
end

-- the parts: the cut-away set on the car's origin ------------------------------------------------
local function alphaSet(a, v)
    a:setAlphaAndTarget(0, v); a:setAlphaAndTarget(1, v)
    a:setAlphaAndTarget(2, v); a:setAlphaAndTarget(3, v)
end
-- the position in one engine call where the engine takes it (RR_Cars.writePos, 2026-11-05)
local function writePos(a, x, y, z)
    local C = RR.Cars
    if C and C.writePos then return C.writePos(a, x, y, z) end
    a:setX(x); a:setY(y); a:setZ(z)
end
local function writeFace(a, dx, dy) a:setTargetAndCurrentDirection(dx, dy) end
local function blockMove(b) b:setBlockMovement(true) end

local function shield(a)
    pcall(function() a:setExtraInfoFlag(CheatType.GOD_MODE, true) end)
    pcall(function() a:setShootable(false) end)
    pcall(function() a:setIsInvincible(true) end)
    pcall(function() a:setNpc(true) end)
end

-- pickBreed(adef, skin): the part wears its car's livery (the caboose's two colours, 2026-10-25):
-- the breed of that name, else `rr` (every car type's), else whatever the type has -- never a
-- random coat when the type carries several.
local function pickBreed(adef, skin)
    local b = nil
    if skin then pcall(function() b = adef:getBreedByName(skin) end) end
    if not b then pcall(function() b = adef:getBreedByName("rr") end) end
    if not b then pcall(function() b = adef:getRandomBreed() end) end
    return b
end

local function spawnPart(atype, x, y, z, skin)
    local adef = AnimalDefinitions and AnimalDefinitions.getDef(atype)
    if not adef then return nil end
    local breed = pickBreed(adef, skin)
    if not breed then return nil end
    local a = nil
    pcall(function() a = addAnimal(getCell(), math.floor(x), math.floor(y), math.floor(z), atype, breed) end)
    if not a then return nil end
    pcall(function() a:addToWorld() end)
    shield(a)
    pcall(function() a:getModData()[Cl.MD_PART] = true end)
    pcall(alphaSet, a, Int().C.HIDDEN)
    local beh = nil
    pcall(function() beh = a:getBehavior() end)
    if beh then pcall(blockMove, beh) end
    return a, beh
end

local function despawn(a)
    if not a then return end
    pcall(function() a:setDoRender(false) end)
    pcall(function() a:setSceneCulled(true) end)
    pcall(function() a:removeFromWorld() end)
    pcall(function() a:removeFromSquare() end)
end

function Cl.dropView()
    local v = Cl.view
    if not v then return end
    for _, e in pairs(v.parts) do despawn(e.animal) end
    Cl.view = nil
end

local function kindParts(kind)
    local K = RR.Consist and RR.Consist.KINDS and RR.Consist.KINDS[kind or ""]
    return K and K.interiorParts
end

local function ensureView(id, kind, pose, skin)
    local v = Cl.view
    if v and v.id == id then return v end
    Cl.dropView()
    local spec = kindParts(kind)
    if not spec then return nil end
    v = { id = id, kind = kind, parts = {}, closedFor = 0 }
    for _, part in ipairs(spec.parts or {}) do
        local a, beh = spawnPart((spec.prefix or "") .. string.lower(part.name), pose.x, pose.y, pose.z, skin)
        v.parts[part.name] = { animal = a, behavior = beh, alpha = Int().C.HIDDEN, spec = part }
    end
    Cl.view = v
    return v
end

-- pinView(open, pose, dt, alphaOnly): every part on the car's origin, each fading to its target
-- THE CONTOUR PARTS (`line` = the wall a tall cabinet is drawn with, `lineDoor` = an end door's side;
-- owner, 2026-10-10): thin bars drawn as strongly as that wall / door is gone (RR_CarDoor
-- .outlineStrength) -- a door's only while its doorway is passable -- and never with the view shut.
-- They follow the faded alpha of what they outline, so they are worked out AFTER the other parts.
-- lineAlpha(v, e, open, cutS) -> the alpha of a contour part, or nil for any other part.
--   cutS: how far the CUT-AWAY has dissolved this car (0..1) while he stands on it with the inside view
--   shut -- a caboose's far platform (2026-10-10: there the end doorway was outlined by the old UI
--   overlay, jiggling, and the cabinets by nothing). Then both cabinets (gone with the body) are drawn
--   at that strength, and a doorway at its door's (whose drawn alpha already carries the cut-away's).
--   u: the unit itself when the caller has it (RR_CutawayClient, 2026-10-11), else found by v.id
function Cl.lineAlpha(v, e, open, cutS, u)
    local spec = e.spec
    if not Cl.isLinePart(spec) then return nil end
    local D = RR.CarDoor
    if not D then return Int().C.HIDDEN end
    cutS = tonumber(cutS) or 0
    if not open and cutS <= 0 then return Int().C.HIDDEN end
    local s = 0
    if spec.line ~= nil then
        if open then
            local w = v.parts[spec.line]
            s = w and D.outlineStrength(w.alpha) or 0
        else
            s = cutS
        end
    else
        if not u then
            local _, _, fu = findUnit(v.id)
            u = fu
        end
        local dr = u and u.parts and u.parts.doors and u.parts.doors[spec.lineDoor]
        if dr and D.passable(u, spec.lineDoor) then s = D.outlineStrength(dr.alpha) end
    end
    if s <= 0 then return Int().C.HIDDEN end
    return s
end

-- isLinePart(spec): a contour part. Written out with explicit tests: the first cut was the one-liner
-- `spec and (spec.line or spec.lineDoor) and true or false` compared with `(pass == 2)`, and in game the
-- two cabinet contours (line = a STRING) were skipped by BOTH passes while the door contours (lineDoor =
-- a number) were not -- pins=0 against 101 (2026-10-10). Plain Lua ran it right; Kahlua did not.
function Cl.isLinePart(spec)
    if spec == nil then return false end
    if spec.line ~= nil then return true end
    if spec.lineDoor ~= nil then return true end
    return false
end

local function pinView(open, pose, dt, alphaOnly, cutS)
    local v = Cl.view
    if not v then return end
    local I = Int()
    -- two passes: the walls and doors first, then the contours that follow their alpha
    for pass = 1, 2 do
        for _, e in pairs(v.parts) do
            local a = e.animal
            local isLine = Cl.isLinePart(e.spec)
            local doIt = false
            if a ~= nil then
                if pass == 1 and not isLine then doIt = true end
                if pass == 2 and isLine then doIt = true end
            end
            if doIt then
                if not alphaOnly then
                    e.pins = (e.pins or 0) + 1
                    local target = I.partTarget(e.spec, open, pose.dirX, pose.dirY)
                    e.alpha = I.fadeStep(e.alpha, target, dt)
                    if isLine then e.alpha = Cl.lineAlpha(v, e, open, cutS) end
                    pcall(writePos, a, pose.x, pose.y, pose.z)
                    pcall(writeFace, a, pose.dirX, pose.dirY)
                    if e.behavior then pcall(blockMove, e.behavior) end
                end
                pcall(alphaSet, a, e.alpha)
            end
        end
    end
end

-- the view's whole life, per tick: which car is open, and for how long it has been closed
local viewPose = {}
local function tickView(dt)
    local I = Int()
    local openId = nil
    -- open while he is on a deck; during a climb the climb says (it is on the ground for all
    -- of both: in, until the snap; down, from its first tick)
    if Cl.climb then
        if Cl.climb:overSill() then openId = Cl.climb.carId end
    elseif Cl.cur then
        -- a caboose opens only once he has stepped INTO its end doorway (decision 8, Cl.walkEnd);
        -- on a platform or a stair it is drawn shut
        if not (I.isEnd and I.isEnd(Cl.cur.g)) or Cl.cur.viewOpen then openId = Cl.cur.id end
    end
    -- the CUT-AWAY on the caboose he stands on (a far platform): the inside view is shut, but its contour
    -- parts are what outline the dissolved doorway and cabinets there (see Cl.lineAlpha)
    local cutId = nil
    if not openId and Cl.cur and I.isEnd and I.isEnd(Cl.cur.g) then cutId = Cl.cur.id end
    -- A 3D RENDERER (Project Viewpoint, 2026-10-29): the inside view dissolves the walls that
    -- would hide him on an ISO screen; in first or third person they hide nothing and the
    -- owner wants them standing. RR_View's profile says so (isoCutaway=false); a view already
    -- open closes by its ordinary fade. No RR_View = the iso behaviour.
    if RR.View and RR.View.isoCutaway and not RR.View.isoCutaway() then openId, cutId = nil, nil end
    local id = openId or cutId or (Cl.view and Cl.view.id)
    if not id then return end
    local rec, i, u = findUnit(id)
    if not u or not carPose(u, viewPose) then Cl.dropView(); return end
    local open = (openId ~= nil)
    local cutS = 0
    if not open and cutId == id then cutS = RR.CarDoor and RR.CarDoor.outlineStrength(u._cutAlpha or 1) or 0 end
    -- the body: one owner of its alpha (RR_Cars writes u._intAlpha to the animal). Opening a car the
    -- cut-away has ALREADY opened (he walked in off a caboose's far platform) starts from where the
    -- cut-away has it: two fades crossing would show the body half-drawn for a moment
    if open and u._cutAlpha and (u._intAlpha or 1) > u._cutAlpha then u._intAlpha = u._cutAlpha end
    u._intAlpha = I.fadeStep(u._intAlpha or 1, open and I.C.HIDDEN or 1, dt)
    if open or cutS > 0 then
        if not (Cl.view and Cl.view.id == id) then
            ensureView(id, u.kind, viewPose, RR.Cars and RR.Cars.skinOf and RR.Cars.skinOf(u))
        end
        if Cl.view then Cl.view.closedFor = 0 end
    elseif Cl.view then
        Cl.view.closedFor = Cl.view.closedFor + dt
    end
    -- the sliding doors are the riding car's own parts (RR_Cars draws them): while he is inside,
    -- the one on the camera's side dissolves as the near wall does (u._doorAlpha, one owner)
    local doors = RR.CarDoor and RR.CarDoor.list(u.kind)
    if doors then
        u._doorAlpha = u._doorAlpha or {}
        for _, d in ipairs(doors) do
            local target = open and I.partTarget(d, true, viewPose.dirX, viewPose.dirY) or 1
            u._doorAlpha[d.side] = I.fadeStep(u._doorAlpha[d.side] or 1, target, dt)
        end
    end
    pinView(open, viewPose, dt, false, cutS)
    if not open and Cl.view and Cl.view.closedFor >= Cl.PART_LINGER and (u._intAlpha or 1) >= 1 then
        Cl.dropView()
        u._intAlpha = nil
        u._doorAlpha = nil
    end
end

-- in, out, and the fall ---------------------------------------------------------------------------
function Cl.enter(p, id, kind, g, pose)
    Cl.cur = { id = id, kind = kind, g = g, lastPose = copyPose(pose) }
    say("on the deck of car %s (deck %.3f of a level)", tostring(id), g.deckZ)
end

function Cl.leave(p, why)
    if not Cl.cur then return end
    Cl.cur = nil
    say("off the car (%s)", tostring(why))
end

-- boardAt(p, id) -> x, y, z | nil, reason: RR.API.boardCar's half here (2026-10-21, the RV author).
-- The local player is put on the car's floor -- a boxcar's deck centre, a caboose's aisle clear of
-- the furniture -- and adopted IN THE SAME CALL, so gravity never gets a frame with him unclaimed at
-- floor height (readopt is a 30-tick pass, and an unclaimed body at 0.46 of a level falls). A moving
-- car is boarded too: the next walk tick pins him where he stands (5c-2). In multiplayer his own
-- client owns his body; mpClaim tells the server which car he is on, as walking aboard does.
-- leaveFor(p): let go of him, on the ground rules -- call it before moving him out of the car.
function Cl.boardAt(p, id)
    if not p or p ~= getPlayer() then return nil, "noplayer" end
    if blocked() or not Cl.enabled then return nil, "failed" end
    if Cl.climb ~= nil then return nil, "climbing" end
    local I = Int()
    local _, _, u = findUnit(id)
    if not (I and u) then return nil, "unknown" end
    local g = I.geom(u.kind)
    if not g then return nil, "nointerior" end
    local pose = carPose(u, scratchPose)
    if not pose then return nil, "notloaded" end
    local lu, lw = 0, 0
    local isEnd = I.isEnd(g)
    if isEnd then lu, lw = I.pushFurniture(g, 0, 0) end
    local x, y = I.toWorld(pose, lu, lw)
    local z = isEnd and I.standZ(g, pose, lu, lw) or I.deckZ(g, pose)
    if Cl.cur then Cl.leave(p, "boarded car " .. tostring(id) .. " through RR.API") end
    Cl.place(p, x, y, z)
    Cl.enter(p, u.id, u.kind, g, pose)
    if isEnd then Cl.cur.lu, Cl.cur.lw = lu, lw end
    Cl.apiBoards = (Cl.apiBoards or 0) + 1
    return x, y, z
end

function Cl.leaveFor(p)
    if not p or p ~= getPlayer() then return nil, "noplayer" end
    if not Cl.cur then return nil, "notaboard" end
    Cl.leave(p, "RR.API.leaveCar")
    if RR.SeatHold then RR.SeatHold.ground(p) end
    return true
end

local function fallCtx(p)
    local ctx = {}
    pcall(function() ctx.running = p:isRunning() == true end)
    pcall(function() ctx.sprinting = p:isSprinting() == true end)
    pcall(function() ctx.clumsy = p:hasTrait(CharacterTrait.CLUMSY) == true end)
    pcall(function() ctx.graceful = p:hasTrait(CharacterTrait.GRACEFUL) == true end)
    pcall(function() ctx.heavy = p:getMoodles():getMoodleLevel(MoodleType.HEAVY_LOAD) >= 2 end)
    return ctx
end

local function rnd() return ZombRandFloat(0, 1) end

-- vanilla's bump fall, the way its own debug menu starts one (DebugContextMenu.onTick): the
-- variables alone. NO getActionContext():reportEvent -- ActionContext is not in the Lua
-- exposer, and the call threw on every fall (owner, 2026-09-24; defect (BE)'s class: the
-- method is real, the class is unreachable). The `bumped` transition fires off the variables.
-- `pushedBehind`, not `pushedFront`: he steps OUT of the doorway, so he pitches forward --
-- pushedFront is the stumble-BACKWARDS clip (Bob_StumbleBackFall, walkBumpFallFront.xml).
Cl.FALL_TYPE = "pushedBehind"
local function bump(p, fall)
    p:setBumpType("stagger")
    p:setBumpDone(false)
    p:setBumpFall(fall)
    p:setBumpFallType(Cl.FALL_TYPE)
end
-- for the locomotive's walkway (Task 3.H W4, RR_LocoWalkClient): the same fall context, and the same fall
Cl.fallCtx = fallCtx
function Cl.knockDown(p) return pcall(bump, p, true) end
function Cl.stagger(p) return pcall(bump, p, false) end     -- Task 3.H W7d: her jump's step in multiplayer

local function hurt(p, inj)
    local part = p:getBodyDamage():getBodyPart(BodyPartType.FromString(inj.part))
    if inj.kind == "scratch" then
        part:setScratched(true, true)
    else
        part:setAdditionalPain(part:getAdditionalPain() + inj.pain)
    end
end

-- serverFall(args): the server's answer to a walk out without E (5c-1): the fall forward, if so
function Cl.serverFall(args)
    local p = getPlayer()
    if not (p and args) then return end
    -- a crash jump went down the moment he jumped (Cl.jump); a second bump would restart the fall
    if args.fell and not args.crash then pcall(bump, p, true) end
    Cl.lastFall = { chance = -1, roll = -1, fell = args.fell == true, ichance = -1, iroll = -1,
                    inj = args.part and { part = args.part, kind = args.kind } or nil, ctx = {} }
    say("the server says: %s%s%s", args.fell and "FELL forward" or "on his feet",
        args.part and (", " .. tostring(args.kind) .. " on " .. tostring(args.part)) or "",
        args.jump and string.format(" (jumped off at %.1f m/s%s)", tonumber(args.v) or 0,
            args.crash and string.format(", car-crash damage %.1f", tonumber(args.dmg) or 0) or "") or "")
end

-- JUMPING OFF A MOVING CAR (5c-2, owner 2026-09-27) --------------------------------------------
-- From the doorway he is riding in, with its door open: put down beside the car, clear of its hull
-- (RR_CarInterior.jumpSpot), and priced -- below JUMP_V as a step out (the light roll), from it up
-- as vanilla's car crash with the car's speed as delta-v (RR_CrewInjury, no cab round him). In
-- multiplayer the SERVER prices it (his body damage is the server's): `cardeckjump` -> `cardeckfall`.
Cl.JUMP = true            -- live: false = a moving car cannot be left (the 5c-1 refusal)
Cl.JUMP_CHECK = true      -- live: false = the 5c-2 single point beside the car, unchecked (run 4 #21)
Cl.jumps, Cl.jumpsRefused = 0, 0
local jumpRecs = {}
-- landClear(t, lu, lw) -> clear : the point (car frame of the drawn pose) is outside every record
-- this client knows -- each train's whole crush box plus RR_CarInterior.C.JUMP_PAD, now and over
-- its next jumpSweep(v) tiles either way (RR_Body.trainClearAt). Run 4 #21.
function Cl.landClear(t, lu, lw)
    local I = Int()
    if not (RR.Body and RR.Body.trainClearAt and RR.Body.records) then return true end
    local x, y = I.toWorld(t.pose, lu, lw)
    RR.Body.records(jumpRecs)
    for _, r in ipairs(jumpRecs) do
        local sw = I.jumpSweep(speedOf(r))
        if not RR.Body.trainClearAt(r, 0.7, x, y, I.C.JUMP_PAD, sw, sw) then return false end
    end
    return true
end
function Cl.jump(p, t)
    local I = Int()
    local _, _, u = findUnit(t.id)
    local hull = (u and RR.Consist and RR.Consist.halfWidth and RR.Consist.halfWidth(u, 0)) or 0
    local check = Cl.JUMP_CHECK and function(cu, cw) return Cl.landClear(t, cu, cw) end or nil
    local ju, jw = I.jumpSpot(t.g, t.side, t.ud, hull, check)
    if not ju then
        Cl.jumpsRefused = Cl.jumpsRefused + 1
        halo(p, "IGUI_RR_CarJumpNoRoom", false)
        say("jump off car %s REFUSED: no clear ground beside it at %.1f m/s (the train or another one "
            .. "would sweep every spot within reach)", tostring(t.id), tonumber(t.v) or 0)
        return
    end
    local x, y = I.toWorld(t.pose, ju, jw)
    local ctx = fallCtx(p)
    local v = tonumber(t.v) or 0
    local crash = I.jumpKind(v) == "crash"
    Cl.leave(p, string.format("jumped off the moving car at %.1f m/s", v))
    pcall(writeXY, p, x, y)
    if RR.SeatHold then RR.SeatHold.ground(p) end
    Cl.jumps = Cl.jumps + 1
    if mp() then
        -- a step staggers now and the server may turn it into the fall; a crash goes down at once
        pcall(bump, p, crash)
        sendClientCommand(p, "RailroaderMP", "cardeckjump", { car = t.id, run = ctx.running == true,
                          sprint = ctx.sprinting == true })
        say("jumped off car %s at %.1f m/s (%s): the server prices it", tostring(t.id), v, crash and "crash" or "step")
        return
    end
    local dmg = Cl.landJump(p, v, "jumped off a car", ctx)
    if crash then say("jumped off car %s at %.1f m/s: car-crash damage %s", tostring(t.id), v, tostring(dmg)) end
end

-- landJump(p, v, why, ctx) -> the car-crash damage, or nil for a step: singleplayer's price of a jump
-- off a moving unit at v m/s, after he has been put down on the ground -- below JUMP_V the walk-out's
-- light roll (rollStep), from it up he goes down and takes vanilla's car crash with delta-v = v and no
-- cab round him (JUMP_PROTECTION). One definition for a car's doorway and her walkway (Task 3.H W4).
function Cl.landJump(p, v, why, ctx)
    local I = Int()
    ctx = ctx or fallCtx(p)
    v = tonumber(v) or 0
    if I.jumpKind(v) ~= "crash" then Cl.rollStep(p, ctx); return nil end
    pcall(bump, p, true)
    local dmg = RR.CrewInjury and RR.CrewInjury.hurt(p, v, false, why or "jumped off", I.C.JUMP_PROTECTION)
    Cl.lastFall = { chance = 1, roll = 0, fell = true, ichance = -1, iroll = -1, inj = nil, ctx = ctx }
    return dmg
end

-- fallOut(p, pose, side, ud): he walked out of a doorway without E
function Cl.fallOut(p, g, pose, side, ud)
    local I = Int()
    Cl.fallCar = Cl.cur and Cl.cur.id
    Cl.leave(p, "walked out of the doorway")
    local _, ow = I.spotOutside(g, side, ud)
    local x, y = I.toWorld(pose, ud, ow)
    local ctx = fallCtx(p)                     -- read BEFORE the bump: running is his state now
    pcall(writeXY, p, x, y)                    -- over the ground now; gravity takes him down
    if mp() then
        -- 5c-1: the SERVER rolls it (his body damage is the server's). He staggers now; the answer
        -- (cardeckfall -> Cl.serverFall) turns it into the fall forward if that is what came up.
        pcall(bump, p, false)
        sendClientCommand(p, "RailroaderMP", "cardeckout", { car = Cl.fallCar, run = ctx.running == true,
                          sprint = ctx.sprinting == true })
        say("out of the doorway without E: the server rolls the fall")
        return
    end
    Cl.rollStep(p, ctx)
end

-- rollStep(p, ctx): singleplayer's roll of a step out of a doorway -- off a standing car without E,
-- or off a car crawling below JUMP_V (5c-2) -- the stagger or the fall, and the light injury
function Cl.rollStep(p, ctx)
    local I = Int()
    local r0, r1, r2, r3, r4 = rnd(), rnd(), rnd(), rnd(), rnd()
    local fell, inj = I.fallOutcome(r0, r1, r2, r3, r4, ctx)
    -- on his feet = vanilla's stagger forward (Bob_StaggerForward); a fall = the stumble forward
    pcall(bump, p, fell)
    local chance, ichance = I.fallChance(ctx), I.injuryChance(ctx)
    Cl.lastFall = { chance = chance, roll = r0, fell = fell, ichance = ichance, iroll = r1, inj = inj, ctx = ctx }
    say("out of the doorway without E: fall chance %.2f roll %.3f -> %s%s (run=%s sprint=%s clumsy=%s graceful=%s heavy=%s)",
        chance, r0, fell and "FELL forward" or "on his feet",
        fell and string.format(", hurt chance %.2f roll %.3f -> %s", ichance, r1,
            inj and (inj.kind .. " on " .. inj.part) or "unhurt") or "",
        tostring(ctx.running), tostring(ctx.sprinting), tostring(ctx.clumsy),
        tostring(ctx.graceful), tostring(ctx.heavy))
    -- no halo (owner, 2026-09-24): the injury shows where every injury shows, in the health panel
    if inj then pcall(hurt, p, inj) end
end

-- IN AND OUT WITHOUT A CLIMB CLIP (owner, 2026-09-24, third and fourth pass): "no player
-- animation for now", but not instant either -- a short bar (STEP_TIME) with vanilla's own sound
-- (ClimbThroughWindow in; ClimbOverFenceLow out, LandLight as he lands). The car starts dissolving
-- open / closed as the bar starts, and he is moved when it ends: onto the deck just inside the
-- doorway, or onto the ground just outside it. RR_CarClimbAction runs both modes; CLIMB_ANIM = true
-- brings the window-climb / fence-vault clips back.
Cl.CLIMB_ANIM = false
Cl.STEP_TIME = 45          -- timed-action units for the no-clip step, in and out
Cl.SOUND_IN = "ClimbThroughWindow"
Cl.SOUND_OUT = "ClimbOverFenceLow"
Cl.SOUND_LAND = "LandLight"

-- E, HELD -- AND THE MENU (owner, 2026-09-24) ---------------------------------------------------
-- Climbing in and down is a HOLD of E, as climbing through a window is in vanilla, and a
-- right-click entry at the doorway. A SHORT press is kept free: it will open and close the
-- car's door (a later step -- shortPress() is its seat). The threshold is vanilla's own:
-- IsoPlayer.updateUseKey counts a release inside 0.5 s of real time as a press.
Cl.HOLD_MS = 500
Cl.CLICK_REACH = 2.5      -- tiles: a right-click this close to a doorway's sill is "on the doorway"
Cl.hold = nil             -- { t0 } while E is down at a doorway

local function nowMs() return getTimestampMs and getTimestampMs() or 0 end

-- target(p) -> t, refusalKey. t = { dirIn, id, side, ud, pose, g } for the doorway he is at;
-- (nil, nil) when he is at no doorway at all -- then E and the menu are not ours.
function Cl.target(p)
    local I = Int()
    if Cl.cur and I.isEnd and I.isEnd(Cl.cur.g) then
        -- a caboose has no climb: he walks on and off. A MOVING one is left by jumping from a stair
        -- (5c-2's rule and prices); on a standing one E is the door's (shortPress) and nothing else
        local rec, _, u = findUnit(Cl.cur.id)
        local pose = u and carPose(u, scratchPose)
        if not pose or standing(rec) then return nil, nil end
        local lu, lw = I.toLocal(pose, p:getX(), p:getY())
        if Cl.cur.ride then lu, lw = Cl.cur.ride.u, Cl.cur.ride.w end
        -- off a stair he can do nothing: on a moving car he is PINNED where he stood (5c-2), so "go to
        -- the steps" would be advice he cannot follow (owner, 2026-10-09) -- the car is moving, that is all
        local side = I.stairSide(Cl.cur.g, lu, lw)
        if not side then return nil, "IGUI_RR_CarMovingIn" end
        if not Cl.JUMP then return nil, "IGUI_RR_CarMovingIn" end
        return { dirIn = false, id = Cl.cur.id, side = side, ud = lu, pose = copyPose(pose), g = Cl.cur.g,
                 jump = true, v = speedOf(rec) }, nil
    end
    if Cl.cur then
        local rec, _, u = findUnit(Cl.cur.id)
        local pose = u and carPose(u, scratchPose)
        if not pose then return nil, nil end
        local lu, lw = I.toLocal(pose, p:getX(), p:getY())
        local side, ud = I.doorFromInside(Cl.cur.g, lu, lw)
        if not side then return nil, "IGUI_RR_CarGoToDoor" end
        local t = { dirIn = false, id = Cl.cur.id, side = side, ud = ud, pose = copyPose(pose), g = Cl.cur.g }
        if not doorOpen(u, side) then return t, "IGUI_RR_CarDoorShut" end
        -- 5c-2: a MOVING car is left by jumping (owner, 2026-09-27) -- from the doorway he rides in
        if not standing(rec) then
            if not Cl.JUMP then return t, "IGUI_RR_CarMovingIn" end
            t.jump, t.v = true, speedOf(rec)
        end
        return t, nil
    end
    local d = nearestDoor(p)
    if not d then return nil, nil end
    local t = { dirIn = true, id = d.u.id, side = d.side, ud = d.ud, pose = d.pose, g = d.g }
    if not standing(d.rec) then return t, "IGUI_RR_CarMovingIn" end
    if not doorOpen(d.u, d.side) then return t, "IGUI_RR_CarDoorShut" end
    return t, nil
end

function Cl.climbTo(p, t)
    ISTimedActionQueue.add(RR_CarClimbAction:new(p, t.id, t.side, t.ud, t.dirIn))
end

-- tryClimb(p): what a completed hold and a menu click both do -- ask again, then climb or say why
function Cl.tryClimb(p)
    if Cl.climb then return end
    local t, why = Cl.target(p)
    if why then halo(p, why, false); return end
    if t and t.jump then Cl.jump(p, t); return end
    if t then Cl.climbTo(p, t) end
end

-- shortPress(p): E tapped at a doorway or a door -- the door slides open or shut (RR_CarDoorClient,
-- 2026-09-24). A hold past HOLD_MS climbs instead.
function Cl.shortPress(p)
    if RR.CarDoorClient and RR.CarDoorClient.pressE then RR.CarDoorClient.pressE(p) end
end

-- onE(): RR_Ride.toggle asks this first, when he is not in a cab, on the press. true = ours: at a
-- doorway, or on a deck (so a press there never falls through to boarding her cab).
function Cl.onE()
    if blocked() or not Cl.enabled then
        -- 5a: on a connected client the deck is not there yet (5c), but a door is -- a press at one
        -- is its toggle, asked of the server (RR_CarDoorClient.pressE), and never boards her cab
        if RR.MPClient and Cl.enabled and RR.CarDoorClient and RR.CarDoorClient.pressE then
            local p = getPlayer()
            if p and RR.CarDoorClient.pressE(p) then return true end
        end
        return false
    end
    local p = getPlayer()
    if not p or not Int() then return false end
    if Cl.climb then return true end
    local t, why = Cl.target(p)
    -- at a door that has slid clear of its doorway the press is ours too: it is for the door
    local atDoor = RR.CarDoorClient and RR.CarDoorClient.at and RR.CarDoorClient.at(p)
    -- on a caboose every press is ours: a tap opens the door he is at, a hold jumps off a moving
    -- one -- and none may fall through to boarding her cab
    local onEnd = Cl.cur and Int().isEnd and Int().isEnd(Cl.cur.g)
    if not t and not why and not atDoor and not onEnd then return false end
    Cl.hold = { t0 = nowMs() }
    return true
end

local function keyE() return Keyboard.isKeyDown(Keyboard.KEY_E) end

-- tickHold(p): per tick while a press is being timed
function Cl.tickHold(p)
    local h = Cl.hold
    if not h then return end
    local ok, held = pcall(keyE)
    held = ok and held
    if held and nowMs() - h.t0 >= Cl.HOLD_MS then
        Cl.hold = nil
        Cl.tryClimb(p)
    elseif not held then
        Cl.hold = nil
        Cl.shortPress(p)
    end
end

-- the right-click entry: he stands at a doorway AND the click was on it -- on the ground by the
-- doorway, or ON THE CAR'S BODY (owner, 2026-10-15): the cursor over the walls or the roof hands
-- the menu a ground square several tiles up-screen of the hull, so that is tested as the cursor's
-- ray against the hull (RR_CarInterior.clickHits).
Cl.CLICK_BODY = true
Cl.CLICK_BODY_PAD = 0.5   -- tiles the hull grows by for that test
Cl.CLICK_HEIGHT = 4.5     -- tiles of body above the rails, for a kind that declares no cutHeight
-- UNDER A 3D RENDERER (Task 3.G stage 2, owner in game 2026-10-29) the click is NOT tested: standing at
-- a doorway (Cl.target -- the same rule E climbs by) is enough. Measured: the depth pick is rarely fresh
-- (`asked 168, answered 9`) and absent while Viewpoint's mouse looks, the crosshair is only the body's
-- facing, and the clicked square lies at the hit's LEVEL (a wall or the roof gives a level-1/2 square
-- that outdoors usually does not exist) -- the tests below described nothing on that screen and the
-- entry appeared on a narrow strip only. The price: a right-click on anything while at the doorway
-- offers it too. RR.View.clickPlan answers "screen" on an iso screen, and only then are the tests run.
Cl.clicks3D = 0            -- right-clicks at a doorway on a 3D screen (report)
Cl.lastClick = nil
local function clickedAt(worldobjects, t)
    local V = RR.View
    local how = (V and V.clickPlan) and V.clickPlan(getPlayer()) or "screen"
    if how == "none" then return false end   -- the mouse looks (3D crosshair): no menu of ours
    if how ~= "screen" then
        Cl.clicks3D = Cl.clicks3D + 1
        return true
    end
    local sq = nil
    if worldobjects then
        for _, o in ipairs(worldobjects) do
            pcall(function() sq = o:getSquare() end)
            if sq then break end
        end
    end
    if not sq then return true end
    local I = Int()
    local cx, cy = sq:getX() + 0.5, sq:getY() + 0.5
    local x, y = I.toWorld(t.pose, t.ud, t.side * t.g.halfWid)
    local dx, dy = cx - x, cy - y
    if dx * dx + dy * dy <= Cl.CLICK_REACH * Cl.CLICK_REACH then return true end
    if not Cl.CLICK_BODY or not I.clickHits then return false end
    local _, _, u = findUnit(t.id)
    local K = u and RR.Consist and RR.Consist.KINDS and RR.Consist.KINDS[u.kind or ""]
    local h = (K and tonumber(K.cutHeight)) or Cl.CLICK_HEIGHT
    return I.clickHits(t.pose, t.g.halfLen, t.g.halfWid, h, cx, cy, Cl.CLICK_BODY_PAD)
end

-- addClimbOption(context, p, t, why): the entry itself -- put in vanilla's menu by onFillWorld, or in
-- our own (the 3D fallback below) when vanilla built none
function Cl.addClimbOption(context, p, t, why)
    local label = t.jump and "IGUI_RR_CarJumpOption" or (t.dirIn and "IGUI_RR_CarClimbInOption" or "IGUI_RR_CarClimbOutOption")
    local opt = context:addOption(getText(label), p, Cl.tryClimb)
    local tt = ISWorldObjectContextMenu.addToolTip and ISWorldObjectContextMenu.addToolTip() or nil
    if why then
        opt.notAvailable = true
        if tt then tt.description = getText(why); opt.toolTip = tt end
    elseif tt then
        tt.description = getText(t.jump and "IGUI_RR_CarJumpTip" or "IGUI_RR_CarClimbTip"); opt.toolTip = tt
    end
    return opt
end

local function onFillWorld(playerNum, context, worldobjects, test)
    if not test then                                     -- vanilla built a menu: no fallback for it
        Cl.pending = nil
        Cl.menuAt = getTimestampMs and getTimestampMs() or nil
    end
    if blocked() or not Cl.enabled or not Int() then return end
    local p = getSpecificPlayer(playerNum)
    if not p or p ~= getPlayer() then return end
    if RR.Ride and RR.Ride.current then return end      -- seated in her cab
    if Cl.climb then return end
    local t, why = Cl.target(p)
    -- THE INSTRUMENT (Task 3.G, 2026-10-29: under Viewpoint no climb entry appeared and nothing said
    -- why): on a 3D screen, one line per state -- did the right-click reach us, was he at a doorway,
    -- and did the click count
    local V = RR.View
    local is3D = V and V.caps and V.caps() and V.caps().isoScreen == false
    local hit = t and clickedAt(worldobjects, t) or false
    if is3D and not test then
        local line = string.format("climb menu, 3D click: %s; click on the car: %s",
            t and ("at a doorway of car " .. tostring(t.id)) or ("no doorway in reach" .. (why and (" (" .. tostring(why) .. ")") or "")),
            tostring(hit))
        if line ~= Cl.lastClick then print("[Railroader] " .. line); Cl.lastClick = line end
    end
    if not t or not hit then return end
    -- CONTROLLER: say so on the TEST pass (ISWorldObjectContextMenu:122 + :216)
    if test then return ISWorldObjectContextMenu.setTest() end
    Cl.addClimbOption(context, p, t, why)
end
if Events and Events.OnFillWorldObjectContextMenu then Events.OnFillWorldObjectContextMenu.Add(onFillWorld) end

-- THE 3D FALLBACK (owner in game 2026-10-29: at a boxcar's door the right-click brought no menu at
-- all, while the log said the doorway rule was met on the few clicks that did reach us). Under a 3D
-- renderer a right-click on the car's wall or roof resolves to a square at the hit's LEVEL, which
-- outdoors does not exist, and then vanilla builds no menu and OnFillWorldObjectContextMenu never
-- fires (and vanilla builds it on the PRESS, UIManager:760, refusing while he aims -- Viewpoint's right
-- button aims in first person). So a right-click RELEASE on a 3D screen while he stands at a doorway is
-- remembered; if vanilla built no menu within MENU_RECENT_MS of it, our own context menu opens on the
-- next tick with the climb entry alone -- the caboose furniture's fallback (RR_CabooseFixClient).
Cl.pending = nil
Cl.menuAt = nil
Cl.MENU_RECENT_MS = 500
Cl.fallbacks = 0
function Cl.onRightMouseUp(x, y)
    if blocked() or not Cl.enabled or not Int() then return end
    local V = RR.View
    local how = (V and V.clickPlan) and V.clickPlan(getPlayer()) or "screen"
    if how == "screen" or how == "none" then return end   -- iso, or the mouse looks (no menu of ours)
    Cl.pending = { x = x, y = y }
end
function Cl.fallbackTick()
    local pd = Cl.pending
    if not pd then return end
    Cl.pending = nil
    local now = getTimestampMs and getTimestampMs() or nil
    if Cl.menuAt and now and (now - Cl.menuAt) < Cl.MENU_RECENT_MS then return end
    local p = getPlayer()
    if not p or (RR.Ride and RR.Ride.current) or Cl.climb then return end
    local t, why = Cl.target(p)
    if not t then return end
    Cl.fallbacks = Cl.fallbacks + 1
    local okM, err = pcall(function()
        local ctx = ISContextMenu.get(0, pd.x, pd.y)
        Cl.addClimbOption(ctx, p, t, why)
    end)
    if not okM then print("[Railroader] climb menu fallback failed: " .. tostring(err)) end
end
if Events and Events.OnRightMouseUp then Events.OnRightMouseUp.Add(Cl.onRightMouseUp) end
if Events and Events.OnTick then Events.OnTick.Add(Cl.fallbackTick) end

-- WALK TO (owner, 2026-09-24) -------------------------------------------------------------------
-- Vanilla's "Walk to" cursor, when the click is on the other side of a car's wall: walk to a
-- doorway, the same climb bar as E, then walk on to the clicked tile. Out of a car the same in
-- reverse; car to car is both. Walking about INSIDE one car stays vanilla's (the wall clamp holds
-- him), and so does every click that crosses no car. ISWalkToCursor.create is wrapped, not copied:
-- anything that is not ours goes to the original untouched.
Cl.WALK_TO = true
Cl.CLIMB_REACH = 2.5      -- tiles from the doorway's sill a climb may start from (walk-to legs)

-- carAt(x, y) -> { rec, u, g, pose } for the car whose DECK covers the point, or nil
local function carAt(x, y)
    local I = Int()
    RR.Body.records(recs)
    for _, rec in ipairs(recs) do
        local units = rec.units
        if units then
            for i = 1, #units do
                local u = units[i]
                local g = I.geom(u.kind)
                if g and not I.isEnd(g) and u.animal and isCarUnit(rec, i) then
                    local pose = carPose(u, {})
                    if pose then
                        local lu, lw = I.toLocal(pose, x, y)
                        if I.inside(g, lu, lw) then return { rec = rec, u = u, g = g, pose = pose } end
                    end
                end
            end
        end
    end
    return nil
end

-- the doorway nearest `u` along the car, and u held inside it
local function doorFor(g, u)
    local best, bd = nil, nil
    for _, d in ipairs(g.doors or {}) do
        local dd = math.abs(u - (d.c or 0))
        if not bd or dd < bd then best, bd = d, dd end
    end
    if not best then return nil end
    local lim = math.max(0, (best.half or 0) - Int().C.BODY_R)
    return (best.c or 0) + math.max(-lim, math.min(lim, u - (best.c or 0)))
end

-- a square to walk to near the doorway: its CENTRE at |w| in [wMin, wMax] on `side`, within the
-- doorway along the car -- so the hull clamp (outside) or the wall clamp (inside) never stands
-- between him and the square the walk is aiming at
local function squareNear(pose, g, side, ud, wMin, wMax, z)
    local I = Int()
    local cx, cy = I.toWorld(pose, ud, side * (wMin + wMax) * 0.5)
    local best, bd = nil, nil
    for dx = -2, 2 do
        for dy = -2, 2 do
            local sx, sy = math.floor(cx) + dx, math.floor(cy) + dy
            local lu, lw = I.toLocal(pose, sx + 0.5, sy + 0.5)
            local d = doorFor(g, lu)
            if lw * side >= wMin and lw * side <= wMax and d and math.abs(lu - d) < 0.5 then
                local dist = (sx + 0.5 - cx) ^ 2 + (sy + 0.5 - cy) ^ 2
                if not bd or dist < bd then best, bd = getCell():getGridSquare(sx, sy, z), dist end
            end
        end
    end
    return best
end

local function walkTo(p, sq) ISTimedActionQueue.add(ISWalkToTimedAction:new(p, sq)) end

-- planWalk(p, x, y, z) -> true when the click was ours and the legs are queued
function Cl.planWalk(p, x, y, z)
    if blocked() or not Cl.enabled or not Cl.WALK_TO or not Int() then return false end
    if not p or p ~= getPlayer() or (RR.Ride and RR.Ride.current) or Cl.climb then return false end
    local I = Int()
    -- a caboose is walked onto: its walk-to stays vanilla's (the zones hold him), never a climb plan
    if Cl.cur and I.isEnd(Cl.cur.g) then return false end
    local tx, ty = x + 0.5, y + 0.5
    local dest = carAt(tx, ty)
    local hereId = Cl.cur and Cl.cur.id
    if dest and dest.u.id == hereId then return false end        -- inside the same car: vanilla
    if not dest and not hereId then return false end              -- crosses no car: vanilla
    local gz = math.floor(p:getZ() or 0)

    -- refuse BEFORE queueing anything: a half-queued plan is worse than none
    local from = nil
    if hereId then
        local rec, _, u = findUnit(hereId)
        local pose = u and carPose(u, {})
        if not pose then return false end
        if not standing(rec) then halo(p, "IGUI_RR_CarMovingIn", false); return true end
        from = { g = Cl.cur.g, pose = pose, u = u }
    end
    if dest then
        if not standing(dest.rec) then halo(p, "IGUI_RR_CarMovingIn", false); return true end
    end

    local legs = {}
    local ox, oy = p:getX(), p:getY()                             -- where the next leg starts
    local r = I.C.BODY_R
    if from then
        local g, pose = from.g, from.pose
        local aimX, aimY = tx, ty
        if dest then aimX, aimY = dest.pose.x, dest.pose.y end
        local _, aw = I.toLocal(pose, aimX, aimY)
        local pu = I.toLocal(pose, ox, oy)
        local side = (aw < 0) and -1 or 1
        local ud = doorFor(g, pu)
        if not doorOpen(from.u, side) then halo(p, "IGUI_RR_CarDoorShut", false); return true end
        local inSq = ud and squareNear(pose, g, side, ud, g.halfWid - 1.0, g.halfWid - r, gz)
        if not inSq then return false end
        legs[#legs + 1] = { walk = inSq }
        legs[#legs + 1] = { climb = RR_CarClimbAction:new(p, hereId, side, ud, false) }
        local _, ow = I.spotOutside(g, side, ud)
        ox, oy = I.toWorld(pose, ud, ow)
    end
    if dest then
        local g, pose = dest.g, dest.pose
        local _, pw = I.toLocal(pose, ox, oy)
        local side = (pw < 0) and -1 or 1
        local ud = doorFor(g, (I.toLocal(pose, tx, ty)))
        if not doorOpen(dest.u, side) then halo(p, "IGUI_RR_CarDoorShut", false); return true end
        local outSq = ud and squareNear(pose, g, side, ud, g.halfWid + 0.45, g.halfWid + 1.2, gz)
        if not outSq then return false end
        legs[#legs + 1] = { walk = outSq }
        legs[#legs + 1] = { climb = RR_CarClimbAction:new(p, dest.u.id, side, ud, true) }
    end
    local target = getCell():getGridSquare(x, y, gz)
    if not target then return false end
    legs[#legs + 1] = { walk = target }

    ISTimedActionQueue.clear(p)
    for _, l in ipairs(legs) do
        if l.walk then walkTo(p, l.walk) else ISTimedActionQueue.add(l.climb) end
    end
    say("walk to (%d, %d): %d leg(s)%s%s", x, y, #legs,
        hereId and (", out of car " .. tostring(hereId)) or "",
        dest and (", into car " .. tostring(dest.u.id)) or "")
    return true
end

local function wrapWalkTo()
    if not ISWalkToCursor or ISWalkToCursor._rrCarWrapped then return end
    local orig = ISWalkToCursor.create
    ISWalkToCursor.create = function(self, x, y, z, north, sprite)
        local ok, mine = pcall(Cl.planWalk, self.character, x, y, z)
        if ok and mine then return end
        if not ok then say("walk-to planner threw: %s -- vanilla walk used", tostring(mine)) end
        return orig(self, x, y, z, north, sprite)
    end
    ISWalkToCursor._rrCarWrapped = true
end
-- ISWalkToCursor lives in server/, loaded after this file: wrap it once the game is up
Events.OnGameStart.Add(wrapWalkTo)

-- EXERCISE IN A CAR (owner, 2026-10-13: "he takes the backpack off, puts it back on, and
-- that is all"). On the deck his gravity is switched off for his own update by the climbing
-- flag (onPlayerUpdate -> RR_SeatHold.suspend), and the timed action's update runs INSIDE
-- that update -- where vanilla's ISFitnessAction:update opens on `if isClimbing() ...
-- forceStop()`. So every exercise ended on its first frame and ISFitnessUI:update re-equipped
-- the bag it had taken off. The flag is OURS, not a climb: it is lowered for the length of
-- that one call and raised again, so the fall stays suspended. Only on a deck, never in the
-- cab. Live knob: Cl.FITNESS = false = the defect.
Cl.FITNESS = true
local function setClimb(p, b) p:setbClimbing(b) end
local function wrapFitness()
    if not ISFitnessAction or ISFitnessAction._rrCarWrapped then return end
    local orig = ISFitnessAction.update
    ISFitnessAction.update = function(self)
        local p = self.character
        if not (Cl.FITNESS and Cl.cur and not Cl.climb and RR.SeatHold
                and RR.SeatHold._suspended == p) then
            return orig(self)
        end
        pcall(setClimb, p, false)
        local ok, err = pcall(orig, self)
        pcall(setClimb, p, true)
        if not ok then error(err) end
    end
    ISFitnessAction._rrCarWrapped = true
end
Events.OnGameStart.Add(wrapFitness)

-- the tick --------------------------------------------------------------------------------------
local walkPose = {}
local tickN = 0

local function tickWalk(p)
    local I = Int()
    local c = Cl.cur
    local rec, i, u = findUnit(c.id)
    local pose = u and carPose(u, walkPose)
    -- RUN 5: a car that is missing for a moment is not gone. On a connected client its train record
    -- can drop out for a beat (her object lost on the edge of the loaded ground, a rebuild); letting
    -- go at once dropped him through the floor / left him behind and took his walls away. Hold him
    -- where he was for GONE_GRACE_MS, then let go as before.
    if not pose then
        local now = getTimestampMs and getTimestampMs() or 0
        c.goneAt = c.goneAt or now
        if (Cl.GONE_GRACE_MS or 0) > 0 and now - c.goneAt < Cl.GONE_GRACE_MS then
            if c.ride and c.lastPose then Cl.pinRide(p, c.lastPose)
            elseif RR.SeatHold and c.lastPose then
                RR.SeatHold.hold(p, p:getZ())
            end
            Cl.goneHeld = (Cl.goneHeld or 0) + 1
            return
        end
        c.goneAt = nil
        Cl.leave(p, "the car is gone")
        if RR.SeatHold then RR.SeatHold.ground(p) end
        return
    end
    c.goneAt = nil
    local lp = c.lastPose or pose
    local lu, lw = I.toLocal(lp, p:getX(), p:getY())
    local isEnd = I.isEnd(c.g)
    local limU = isEnd and (c.g.platform.u1 + 2) or (c.g.halfLen + 2)
    local limW = isEnd and (c.g.stairs.wLow + I.C.MOUTH + 2) or (c.g.halfWid + 2)
    -- a teleport (the O key, a death, a load elsewhere) is not a walk: let go without a fall
    if math.abs(lu) > limU or math.abs(lw) > limW then
        Cl.leave(p, "no longer anywhere near the car")
        return
    end
    -- 5c-2: THE CAR IS MOVING -- he rides PINNED where he stood (owner, 2026-09-27): his point in the
    -- car's frame is taken on the first moving tick and re-projected every tick after it
    if Cl.RIDE and not standing(rec) then
        if not c.ride then
            local pu, pw = I.ridePin(c.g, lu, lw)
            c.ride = { u = pu, w = pw }
            say("car %s moved off: riding pinned at u=%.2f w=%.2f", tostring(c.id), pu, pw)
            -- RUN 5 (owner, 2026-10-24): a man SITTING on a caboose chair or bunk is stood up as she
            -- moves off. The pieces are lifted on the move (Task 3.F 9b), and the engine left sitting on an
            -- object that is gone re-entered PlayerSitOnFurnitureState with no direction and threw (bulka,
            -- run 5). Vanilla's own way up: ISWaitWhileGettingUp sets forceGetUp, as a movement key does.
            if Cl.STAND_ON_MOVE then Cl.standUp(p) end
        end
        Cl.pinRide(p, pose)
        return
    elseif c.ride then
        c.ride = nil
        if isEnd then c.lu, c.lw = nil, nil end
        say("car %s stands: walking again", tostring(c.id))
    end
    if isEnd then return Cl.walkEnd(p, c, rec, u, pose, lu, lw) end
    -- a SHUT door makes its doorway a wall, at the SAME line as the wall beside it (BODY_R off
    -- it). Clamping only once he had walked out to the door line let him cover that last
    -- BODY_R every frame and be thrown back -- a sawtooth, i.e. the shake against a door that
    -- the wall never had (owner, 2026-09-24). So the side he is on is walked with no doorway.
    local g = c.g
    if not doorOpen(u, (lw < 0) and -1 or 1) then g = Cl.noDoorGeom(c.g) end
    local nu, nw, exit = I.constrain(g, lu, lw)
    if exit and not doorOpen(u, exit) then
        nw = exit * (c.g.halfWid - I.C.BODY_R)       -- belt: the door is shut, it is a wall
        exit = nil
    end
    if exit then
        if standing(rec) and Cl.enabled then
            Cl.fallOut(p, c.g, pose, exit, nu)
            return
        end
        nw = exit * (c.g.halfWid - I.C.BODY_R)       -- a moving car keeps him in
    end
    local x, y = I.toWorld(pose, nu, nw)
    local z = (pose.z or 0) + c.g.deckZ
    if math.abs(x - p:getX()) > 1e-4 or math.abs(y - p:getY()) > 1e-4 then pcall(writeXY, p, x, y) end
    pcall(writeZ, p, z)
    if RR.SeatHold then RR.SeatHold.hold(p, z) end
    c.lastPose = copyPose(pose, c.lastPose)
end

-- walkEnd(p, c, rec, u, pose, lu, lw): one tick of walking on a STANDING caboose (Task 3.F phase 3).
-- RR_CarInterior.zoneWalk is the whole rule: the cabin less its furniture, the end doorway while its
-- door is passable, the platforms, the stairs (a ramp, as vanilla's are) and their mouths. Out past a
-- mouth he has walked down the steps and off the car -- on foot, at ground height, no fall. A door
-- leaf is never a wall (Cl.endOpen). The view follows decision 8 (RR_CarInterior.viewOpen).
Cl.stepsDown = 0
Cl.STEP_LOG = true
Cl.STEP_LOG_MS = 1000
Cl._stepLogAt = 0
function Cl.logStepOff(p, c, pose, lu, lw)
    local now = getTimestampMs and getTimestampMs() or 0
    if now - Cl._stepLogAt < Cl.STEP_LOG_MS then return end
    Cl._stepLogAt = now
    local I = Int()
    local near = {}
    pcall(function()
        local px, py, pz = p:getX(), p:getY(), p:getZ() or 0
        local cell = getCell()
        for dx = -1, 1 do
            for dy = -1, 1 do
                local sq = cell:getGridSquare(math.floor(px) + dx, math.floor(py) + dy, math.floor(pz))
                local mo = sq and sq:getMovingObjects()
                for k = 0, (mo and mo:size() or 0) - 1 do
                    local o = mo:get(k)
                    if o ~= p then
                        -- only an IsoAnimal has getAnimalType: asking a zombie (a body being
                        -- dragged down the steps) throws, and Kahlua prints every CAUGHT throw
                        local ty = "?"
                        if instanceof(o, "IsoAnimal") then
                            pcall(function() ty = o:getAnimalType() end)
                        elseif instanceof(o, "IsoZombie") then
                            ty = "zombie"
                        elseif instanceof(o, "IsoPlayer") then
                            ty = "player"
                        end
                        local d = math.sqrt((o:getX() - px) ^ 2 + (o:getY() - py) ^ 2)
                        local w = 0
                        pcall(function() w = o:getWidth() end)
                        local ou, ow = I.toLocal(pose, o:getX(), o:getY())
                        near[#near + 1] = string.format("%s %.2f away (reach %.2f) at u=%.2f w=%.2f", tostring(ty), d, w + 0.24, ou, ow)
                    end
                end
            end
        end
    end)
    print(string.format("[Railroader] car interior: walked off caboose %s at a stair's foot: step from (u %.2f, w %.2f) to (u %.2f, w %.2f), zone was %s; near him: %s (#%d)",
        tostring(c.id), tonumber(c.lu) or 0, tonumber(c.lw) or 0, lu, lw, tostring(c.zone),
        (#near > 0) and table.concat(near, "; ") or "nothing", Cl.stepsDown))
end
function Cl.walkEnd(p, c, rec, u, pose, lu, lw)
    local I = Int()
    -- sitting on the caboose's chair or bunk (phase 4): RR_CabooseFixClient owns his point -- the zone
    -- walk would push him out of the furniture rectangle he is sitting in
    local fix = RR.CabooseFixClient
    if fix and fix.sitPoint then
        local sx, sy = fix.sitPoint(p, c, pose)
        if sx then
            local z = (pose.z or 0) + c.g.deckZ
            if math.abs(sx - p:getX()) > 1e-4 or math.abs(sy - p:getY()) > 1e-4 then pcall(writeXY, p, sx, sy) end
            pcall(writeZ, p, z)
            if RR.SeatHold then RR.SeatHold.hold(p, z) end
            c.lastPose = copyPose(pose, c.lastPose)
            return
        end
    end
    local op, on = Cl.endOpen(u)
    local nu, nw, exit, q = I.zoneWalk(c.g, c.lu or lu, c.lw or lw, lu, lw, op, on)
    if exit == "ground" then
        -- the mouth is level ground at the rail's height: he is already down there
        Cl.stepsDown = Cl.stepsDown + 1
        -- 2026-10-23 (owner: "small trouble getting onto the caboose"): taken on and walked off in alternate
        -- frames at a stair's foot. Each walk-off says where his step came FROM and went TO in the car's
        -- frame, and what moving body is within reach of him -- separate() pushes him with it
        if Cl.STEP_LOG then Cl.logStepOff(p, c, pose, lu, lw) end
        Cl.leave(p, "walked down the steps")
        if RR.SeatHold then RR.SeatHold.ground(p) end
        return
    end
    local x, y = I.toWorld(pose, nu, nw)
    local z = I.standZ(c.g, pose, nu, nw)
    if math.abs(x - p:getX()) > 1e-4 or math.abs(y - p:getY()) > 1e-4 then pcall(writeXY, p, x, y) end
    pcall(writeZ, p, z)
    if RR.SeatHold then RR.SeatHold.hold(p, z) end
    c.lu, c.lw, c.zone = nu, nw, q and q.id
    c.viewOpen = I.viewOpen(c.g, c.viewOpen, nu, nw)
    c.lastPose = copyPose(pose, c.lastPose)
end

-- DAYLIGHT THROUGH THE WINDOWS (owner, 2026-10-09: "inside it is very dark -- with windows it should
-- be lighter"). A standing caboose is a vanilla room, so the engine lights it as a building with no
-- window. While he is in its cabin (the view open, decision 8) a light source burns by each window
-- span and under the cupola (RR_CarInterior.windowSpots), at a share of the OUTDOOR ambient
-- (RR_CarInterior.windowLight over ClimateManager.getAmbient): noon is bright, rain is grey, night is
-- dark. RR_LightsRender's engine facts hold here: a registered light cannot be moved and a removed
-- one cannot be re-added, so a source is MADE FRESH at a new tile; its COLOUR is changed in place,
-- which the lighting engine picks up for free. Nothing is saved; it goes the moment he leaves.
-- Local to this client: the light is for the man inside, the others see a shut caboose.
Cl.DAYLIGHT = true        -- live: false = no window light (the dark room of the first cut)
Cl.DAY_EVERY = 0.5        -- s between re-reads of the outdoor light
-- A SOURCE IS NEVER RECOLOURED IN PLACE (owner, 2026-10-12: the cabin lamps' light changed only once he
-- moved). setR/G/B reaches the engine's light colour, but the cached tile lighting is recalculated only on
-- a dirty flag that IsoCell.addLamppost / removeLamppost set and a colour change does not -- so a changed
-- source is REMOVED AND MADE AGAIN. To keep that from relighting the world every half second as the
-- street light drifts, the level is rounded to DAY_STEP: a source is remade only when the rounded level
-- (or the lamps' tint) changes -- some fifteen times over a dawn.
Cl.DAY_STEP = 0.02
Cl.day = { srcs = {}, acc = 0, level = nil, id = nil, made = 0 }
Cl._dayPose = {}

local function ambientNow()
    local a = 0
    pcall(function() a = getClimateManager():getAmbient() end)
    return tonumber(a) or 0
end

function Cl.dayClear()
    local d, cell = Cl.day, getCell and getCell()
    for k = #d.srcs, 1, -1 do
        local s = d.srcs[k]
        if s and s.ls and cell then pcall(function() cell:removeLamppost(s.ls) end) end
        d.srcs[k] = nil
    end
    d.id, d.level = nil, nil
end

function Cl.tickDaylight(dt)
    local d = Cl.day
    local I = Int()
    local c = Cl.cur
    local pose, g = nil, nil
    if Cl.DAYLIGHT and c and I.isEnd and I.isEnd(c.g) and c.viewOpen then
        local rec, _, u = findUnit(c.id)
        if rec and standing(rec) then pose, g = u and carPose(u, Cl._dayPose), c.g end
    end
    if not pose then
        if #d.srcs > 0 then Cl.dayClear() end
        return
    end
    d.acc = d.acc + (dt or 0)
    if d.id == c.id and #d.srcs > 0 and d.acc < Cl.DAY_EVERY then return end
    d.acc = 0
    local level = I.windowLight(ambientNow())
    if (Cl.DAY_STEP or 0) > 0 then level = math.floor(level / Cl.DAY_STEP + 0.5) * Cl.DAY_STEP end
    -- THE CABIN LAMPS RIDE ON THESE SOURCES (Task 3.F phase 5, owner 2026-10-12: switched on, the cabin got
    -- DARKER). A model takes its point lights from its own square's result list and at most FOUR of them
    -- (ModelInstance.PlayerData.updateLights) -- the whole inside of the caboose is models -- so two lamp
    -- sources of their own in the middle of the cabin pushed the brighter white window sources out of
    -- those slots. While these window sources burn, the lamps add none of their own: they tint and lift
    -- these (RR_CaboosePowerClient.lampTint: per channel the brighter of the daylight and the lamp).
    local lr, lg, lb = level, level, level
    local pc = RR.CaboosePowerClient
    if pc and pc.lampTint then
        local r2, g2, b2 = pc.lampTint(c.id, level)
        if r2 then lr, lg, lb = r2, g2, b2 end
    end
    local cell = getCell and getCell()
    if not cell then return end
    local z = math.floor((pose.z or 0) + g.deckZ)
    local k = 0
    local _, _, du = findUnit(c.id)
    local op, on = Cl.endOpen(du)
    for _, sp in ipairs(I.windowSpots(g, op, on)) do
        local x, y = I.toWorld(pose, sp.u, sp.w)
        local tx, ty = math.floor(x), math.floor(y)
        k = k + 1
        local cur = d.srcs[k]
        if cur and cur.tx == tx and cur.ty == ty and cur.tz == z and cur.r == lr and cur.g == lg and cur.b == lb then
            -- unchanged: nothing to do
        else
            if cur and cur.ls then pcall(function() cell:removeLamppost(cur.ls) end) end
            local ls = nil
            pcall(function() ls = IsoLightSource.new(tx, ty, z, lr, lg, lb, I.C.WINDOW_RADIUS) end)
            if ls and not pcall(function() cell:addLamppost(ls) end) then ls = nil end
            d.srcs[k] = ls and { ls = ls, tx = tx, ty = ty, tz = z, level = level, r = lr, g = lg, b = lb } or nil
            if ls then d.made = d.made + 1 end
        end
    end
    -- fewer spots than last time (a door shut): drop the tail
    for j = #d.srcs, k + 1, -1 do
        local s = d.srcs[j]
        if s and s.ls then pcall(function() cell:removeLamppost(s.ls) end) end
        d.srcs[j] = nil
    end
    d.id, d.level = c.id, level
end

-- THE END DOOR IS LIT FROM THE CABIN (owner, 2026-10-28: "inside the caboose at night the door is
-- black with the lamp on"). A model is lit by its own square only, and a hinged door's origin is its
-- HINGE -- in the end wall, on a square outside the cabin's room: by day the street light reaches it,
-- at night nothing does (the window sources and the lamps' tint are inside the walls). While he is in
-- the cabin, each end door borrows, for one render (RR_SightWallClient's borrow), the cabin square
-- DOOR_IN inside its doorway -- where an open doorway's light source stands. Knob Cl.DOOR_LIGHT.
Cl.DOOR_LIGHT = true
Cl._doorLightPose = {}
function Cl.doorLightBorrow(out)
    if not Cl.DOOR_LIGHT then return end
    local I = Int()
    local c = Cl.cur
    if not (c and c.viewOpen and I.isEnd and I.isEnd(c.g)) then return end
    local _, _, u = findUnit(c.id)
    local P = u and u.parts
    if not (P and P.doors) then return end
    local pose = carPose(u, Cl._doorLightPose)
    local cell = getCell and getCell()
    if not (pose and cell) then return end
    local D = RR.CarDoor
    local z = math.floor((pose.z or 0) + (c.g.deckZ or 0))
    local du = (c.g.halfLen or 0) - I.C.DOOR_IN
    for _, dr in pairs(P.doors) do
        local s = dr.spec
        if dr.animal and s and D and D.isSwing and D.isSwing(s) then
            local su = ((tonumber(s.u) or 0) < 0) and -du or du
            local x, y = I.toWorld(pose, su, 0)
            local sq = cell:getGridSquare(math.floor(x), math.floor(y), z)
            if sq then out[#out + 1] = { a = dr.animal, sq = sq } end
        end
    end
end
Events.OnGameStart.Add(function()
    local SWC = RR.SightWallClient
    if SWC and SWC.addBorrower then SWC.addBorrower("caboose doors", Cl.doorLightBorrow) end
end)

-- turnWithCar(p, r, pose): a pinned rider keeps his angle TO THE CAR (owner, 2026-10-23). The pin
-- wrote only his position, so through a 45-degree node the car turned under him while his world
-- facing stood still. Each pin rotates his CURRENT facing by the yaw the car turned since the last
-- pin -- an increment, not a stored angle, so whatever he turns himself is kept, and on a straight
-- nothing is written at all (his own turning stays the engine's). setTargetAndCurrentDirection is
-- the model's angle too (setForwardDirection is the vector only -- ENGINE_NOTES).
function Cl.readFwd(p) local v = p:getForwardDirection(); return v:getX(), v:getY() end
Cl.RIDE_FACE = true       -- live: false = his world facing is left alone while the car turns
Cl.FACE_EPS = 1e-4        -- radians of car yaw below which nothing is written
Cl.faceTurns = 0
function Cl.turnWithCar(p, r, pose)
    local hx, hy = pose.dirX or 1, pose.dirY or 0
    local n = math.sqrt(hx * hx + hy * hy)
    if n < 1e-9 then return end
    hx, hy = hx / n, hy / n
    if r.hx then
        local sy, sx = r.hx * hy - r.hy * hx, r.hx * hx + r.hy * hy
        local d = math.atan2 and math.atan2(sy, sx) or math.atan(sy, sx)  -- Kahlua has atan2, 5.4 not
        if math.abs(d) > Cl.FACE_EPS then
            local ok, fx, fy = pcall(Cl.readFwd, p)
            if ok and fx and fy then
                local cs, sn = math.cos(d), math.sin(d)
                local nx, ny = fx * cs - fy * sn, fx * sn + fy * cs
                if pcall(writeFace, p, nx, ny) then Cl.faceTurns = Cl.faceTurns + 1 end
            end
        end
    end
    r.hx, r.hy = hx, hy
end

-- pinRide(p, pose): where a rider is, from the car's pose -- setForce (lastX too, as a carried body)
local function writeForce(p, x, y) p:setForceX(x); p:setForceY(y) end
Cl.RIDE = true            -- live: false = the 5c-1 carry (he walks, clamped, in a moving car)
function Cl.pinRide(p, pose)
    local c = Cl.cur
    if not (c and c.ride and pose) then return end
    local x, y = Int().toWorld(pose, c.ride.u, c.ride.w)
    local z = Int().standZ(c.g, pose, c.ride.u, c.ride.w)
    if not pcall(writeForce, p, x, y) then pcall(writeXY, p, x, y) end
    pcall(writeZ, p, z)
    if RR.SeatHold then RR.SeatHold.hold(p, z) end
    if Cl.RIDE_FACE then Cl.turnWithCar(p, c.ride, pose) end
    -- the frame he was just written in: the next tick measures him (and a teleport) against it
    c.lastPose = copyPose(pose, c.lastPose)
end

-- pinRideFor(rec): the MP render pass, right after it drew the cars of `rec` -- the rider's body on
-- the pose the car was just given (the driver is pinned the same way: the rider-camera lesson)
local ridePose = {}
function Cl.pinRideFor(rec)
    local c = Cl.cur
    if not (c and c.ride) or Cl.climb then return end
    local p = getPlayer()
    if not p then return end
    for _, u in ipairs(rec.units or {}) do
        if u.id == c.id then
            local pose = carPose(u, ridePose)
            if pose then Cl.pinRide(p, pose) end
            return
        end
    end
end

-- readopt(p): after a load he stands on a deck with no state -- find the car under him
local function readopt(p)
    local z = p:getZ() or 0
    local fz = z - math.floor(z)
    if fz < 0.3 or fz > 0.7 then return end
    local I = Int()
    RR.Body.records(recs)
    for _, rec in ipairs(recs) do
        local units = rec.units
        if units and standing(rec) then
            for i = 1, #units do
                local u = units[i]
                local g = I.geom(u.kind)
                local pose = g and not I.isEnd(g) and u.animal and isCarUnit(rec, i) and carPose(u, scratchPose)
                if pose then
                    local lu, lw = I.toLocal(pose, p:getX(), p:getY())
                    if I.inside(g, lu, lw) then Cl.enter(p, u.id, u.kind, g, pose); return end
                end
            end
        end
    end
end

local lastMs = nil
-- THE CLAIM (Task 3.F phase 9-0, testbed 2026-10-15): a server never knows his height -- z goes on the
-- wire as a BYTE, the integer level -- so it could never recognise him on a deck (`decks: nobody` through
-- the whole 5c-2 run) and a caboose's end door refused every press from the platform. His client, which
-- owns his body, SAYS which car he stands on: `cardeck { car }` (nil = none) when that changes -- at most
-- every CLAIM_MIN_MS, since at a stair's foot it can flip every frame -- and every CLAIM_BEAT_MS while on
-- a car (a lost packet, a server that restarted). The server re-measures his point in plan
-- (RR_ServerTrain.deckClaim / deckFindClaim). Real milliseconds, never ticks ((BH)).
Cl.CLAIM_MIN_MS = 250
Cl.CLAIM_BEAT_MS = 2000
Cl.claimSent, Cl.claimAt, Cl.claimsSent = nil, nil, 0
function Cl.mpClaim(p, now)
    if not (mp() and isClient()) then return false end
    local want = (Cl.cur and Cl.cur.id) or false
    local since = Cl.claimAt and (now - Cl.claimAt) or math.huge
    local changed = want ~= Cl.claimSent
    if (changed and since >= Cl.CLAIM_MIN_MS) or (want and since >= Cl.CLAIM_BEAT_MS) then
        sendClientCommand(p, "RailroaderMP", "cardeck", { car = want or nil })
        Cl.claimSent, Cl.claimAt = want, now
        Cl.claimsSent = Cl.claimsSent + 1
        return true
    end
    return false
end

-- busy(): something of this file is still in hand -- he is on a car or climbing, a view is open or
-- fading, a window light burns, or the server still holds a deck claim of his -- so the tick runs to
-- finish it even with no car near any player (RR_Near)
function Cl.busy()
    if Cl.cur or Cl.climb or Cl.view or Cl.claimSent then return true end
    local d = Cl.day
    return d ~= nil and d.srcs ~= nil and #d.srcs > 0
end

function Cl.tick()
    -- nothing of ours near any player (RR_Near, 2026-11-04): no deck to stand on, nothing to view
    local N = RR.Near
    if N and N.idle() and not Cl.busy() then lastMs = nil; return end
    if blocked() or not Int() then return end
    local p = getPlayer()
    if not p then return end
    local now = getTimestampMs and getTimestampMs() or 0
    local dt = lastMs and math.max(0, math.min(0.1, (now - lastMs) / 1000)) or 0
    lastMs = now
    tickN = tickN + 1
    Cl.tickHold(p)
    -- the knob switched off with him inside: let go (0.46 of a level is a drop with no damage)
    if Cl.cur and not Cl.enabled then Cl.leave(p, "RR.CarInteriorClient.enabled = false") end
    -- a caboose is WALKED onto: the moment he stands on one of its zones (its stair's mouth first) he
    -- is on it -- every tick, or the hull clamp's next pass would meet him unclaimed
    if not Cl.cur and not Cl.climb and Cl.enabled then
        local _, _, u, g, pose, lu, lw = Cl.standAt(p)
        if u then
            Cl.enter(p, u.id, u.kind, g, pose)
            Cl.cur.lu, Cl.cur.lw = lu, lw
        end
    end
    if Cl.cur and not Cl.climb then tickWalk(p) end
    Cl.mpClaim(p, now)                -- phase 9-0: tell the server which car he is on
    -- a no-clip step is PINNED where E was pressed: the action's own update runs inside his
    -- update, before the walk is committed, so it is re-asserted here -- OnTick is the last
    -- word before the render (owner, 2026-09-24: he could run into the car during the bar)
    local c = Cl.climb
    if c and c.holdAt then Cl.place(p, c.holdAt.x, c.holdAt.y, c.holdAt.z) end
    if not Cl.cur and not Cl.climb and Cl.enabled and tickN % 30 == 0 then readopt(p) end
    tickView(dt)
    Cl.tickDaylight(dt)
    if tickN % 300 == 0 then Cl.sweep() end
end

function Cl.tickPaused()
    if Cl.view and Cl.view.id then
        local _, _, u = findUnit(Cl.view.id)
        if u and carPose(u, viewPose) then pinView(false, viewPose, 0, true) end
    end
end

function Cl.onPlayerUpdate(p)
    if not (Cl.cur or Cl.climb) or p ~= getPlayer() or not RR.SeatHold then return end
    RR.SeatHold.hold(p, nil)
    RR.SeatHold.suspend(p)
end

-- strays: parts this session lost track of (PZ saves animals with the world)
function Cl.sweep()
    if blocked() then return 0 end
    local keep = {}
    if Cl.view then for _, e in pairs(Cl.view.parts) do if e.animal then keep[e.animal] = true end end end
    local list = nil
    pcall(function() list = getCell():getAnimals() end)
    if not list then return 0 end
    local doomed = {}
    for k = 0, list:size() - 1 do
        local a = list:get(k)
        local mine = false
        pcall(function() mine = a:getModData()[Cl.MD_PART] == true end)
        if mine and not keep[a] then doomed[#doomed + 1] = a end
    end
    for _, a in ipairs(doomed) do despawn(a) end
    if #doomed > 0 then say("swept %d stray interior part(s)", #doomed) end
    return #doomed
end

--------------------------------------------------------------------------
-- RUN 4 #9, THE INSTRUMENT (2026-10-22): "the caboose's platform at the end coupled to the locomotive cannot
-- be climbed from the ground". Not reproduced: in the harness the hull clamp never moves him on that stair,
-- the locomotive's collider chain is out of separate()'s 3x3 reach and no sight-wall edge crosses the way up
-- (0 of 3840 poses). So whatever stops him in the game is named here when it happens:
--   noteClamp(rec, x0, y0, x1, y1) -- the keep-out moved the local player near a caboose's stair (RR_MPClient
--       calls it): counted, and one line per car end per STAIR_LOG_MS
--   stairLines(p) -- in report(): for each standing caboose within 10 tiles, his point, its zone and height,
--       standAt / exempt, what the train's keep-out would do with him, the rr_ animals that separate() could
--       push him with (their square in his 3x3, dist < width + his), and the sight walls on his 3x3
--------------------------------------------------------------------------
Cl.STAIR_LOG_MS = 2000
Cl.stairClamps = 0
Cl._stairLogAt = {}
local function nearStair(p, x, y)
    local I = Int()
    if not (I and RR.Body and RR.Body.records) then return nil end
    RR.Body.records(recs)
    for _, rec in ipairs(recs) do
        for i, u in ipairs(rec.units or {}) do
            local g = I.geom(u.kind)
            if g and I.isEnd(g) then
                local pose = carPose(u, {})
                if pose and (x - pose.x) ^ 2 + (y - pose.y) ^ 2 < 100 then
                    local lu, lw = I.toLocal(pose, x, y)
                    local S = g.stairs
                    if S and math.abs(lu) >= S.u0 - 0.5 and math.abs(lu) <= S.u1 + 0.5
                       and math.abs(lw) <= S.wLow + (I.C.MOUTH or 0.5) + 0.8 then
                        return rec, i, u, g, pose, lu, lw
                    end
                end
            end
        end
    end
    return nil
end
function Cl.noteClamp(rec, x0, y0, x1, y1)
    local p = getPlayer()
    if not (p and x0 and x1) then return end
    local crec, i, u, g, pose, lu, lw = nearStair(p, x0, y0)
    if not crec then return end
    Cl.stairClamps = Cl.stairClamps + 1
    local key = tostring(u.id) .. ((lu < 0) and "-" or "+")
    local now = getTimestampMs and getTimestampMs() or 0
    if now - (Cl._stairLogAt[key] or -1e9) < Cl.STAIR_LOG_MS then return end
    Cl._stairLogAt[key] = now
    local nu, nw = Int().toLocal(pose, x1, y1)
    print(string.format("[Railroader] car interior: the keep-out of record %s moved you at caboose %s's %s stair: (u %.2f, w %.2f) -> (u %.2f, w %.2f), %.2f tiles; zone %s, exempt=%s (#%d)",
        tostring(rec and (rec.id or rec.baseId)), tostring(u.id), (lu < 0) and "-u" or "+u", lu, lw, nu, nw,
        math.sqrt((x1 - x0) ^ 2 + (y1 - y0) ^ 2), tostring(Int().zoneHeight(g, lu, lw) and "on a zone" or "off the zones"),
        tostring(Cl.exempt(p)), Cl.stairClamps))
end
function Cl.stairLines(p)
    local I = Int()
    if not (p and I and RR.Body and RR.Body.records) then return end
    local px, py, pz = p:getX(), p:getY(), p:getZ() or 0
    local crec, i, u, g, pose, lu, lw = nearStair(p, px, py)
    print(string.format("  caboose stairs (run 4 #9): keep-out moves near a stair this session %d", Cl.stairClamps))
    if not crec then print("  (no caboose stair within reach of you)"); return end
    print(string.format("  at caboose %s's %s stair: u=%.2f w=%.2f, zone height %s, standing=%s, standAt=%s, exempt=%s",
        tostring(u.id), (lu < 0) and "-u" or "+u", lu, lw, tostring(I.zoneHeight(g, lu, lw)), tostring(standing(crec)),
        tostring(Cl.standAt(p) ~= nil), tostring(Cl.exempt(p))))
    -- its neighbours in the train (the end coupled to her is the report's case)
    local a, c = crec.units[i - 1], crec.units[i + 1]
    print(string.format("  its neighbours in record %s: before %s, after %s (u.f=%s)", tostring(crec.id or crec.baseId),
        a and tostring(a.kind) or "none", c and tostring(c.kind) or "none", tostring(u.f == true)))
    -- the distances along the train, as this client has them: her centre to the caboose's, against what the
    -- coupled offsets say (a car at her nose drawn too near her would put her collider chain on its stair)
    local hi = RR.Body.headIndex and RR.Body.headIndex(crec)
    local hp = hi and RR.Body.trainPose and RR.Body.trainPose(crec, hi)
    local rp = crec.renderPose or crec.lastPose
    local hu = hi and crec.units[hi]
    print(string.format("  offsets: caboose %s, her %s -> %.2f apart by the consist; drawn: caboose (%.2f, %.2f), her rigid %s, her drawn %s",
        tostring(u.offset), tostring(hu and hu.offset), math.abs((tonumber(u.offset) or 0) - (tonumber(hu and hu.offset) or 0)),
        pose.x, pose.y,
        hp and string.format("(%.2f, %.2f) %.2f from the caboose", hp.x, hp.y, math.sqrt((hp.x - pose.x) ^ 2 + (hp.y - pose.y) ^ 2)) or "?",
        rp and string.format("(%.2f, %.2f) %.2f from the caboose", rp.x, rp.y, math.sqrt((rp.x - pose.x) ^ 2 + (rp.y - pose.y) ^ 2)) or "?"))
    -- every record's keep-out, as the clamp would take it
    RR.Body.records(recs)
    for _, rec in ipairs(recs) do
        local okE, nx, ny = pcall(RR.Body.trainEject, rec, 0.7, px, py, 0.3)
        if okE and nx then
            print(string.format("  keep-out of record %s WOULD move you %.2f tiles (to %.2f, %.2f)",
                tostring(rec.id or rec.baseId), math.sqrt((nx - px) ^ 2 + (ny - py) ^ 2), nx, ny))
        end
    end
    -- the engine's separate(): moving objects on his 3x3 that are solid for it
    local cell = getCell()
    local myW = 0.3
    pcall(function() myW = p:getWidth() end)
    for dx = -1, 1 do
        for dy = -1, 1 do
            local sq = cell and cell:getGridSquare(math.floor(px) + dx, math.floor(py) + dy, math.floor(pz))
            if sq then
                pcall(function()
                    local mo = sq:getMovingObjects()
                    for k = 0, mo:size() - 1 do
                        local o = mo:get(k)
                        if o ~= p then
                            local ty, w, solid = "?", 0, "?"
                            pcall(function() ty = o:getAnimalType() end)
                            pcall(function() w = o:getWidth() end)
                            pcall(function() solid = tostring(o:isSolidForSeparate()) end)
                            local d = math.sqrt((o:getX() - px) ^ 2 + (o:getY() - py) ^ 2)
                            print(string.format("    moving %s type=%s at %.2f tiles, width %.2f (+ yours %.2f), solidForSeparate=%s%s",
                                tostring(o), tostring(ty), d, w, myW, solid, (d < w + myW) and " -- TOUCHING" or ""))
                            -- WHERE that body stands, in the caboose's frame and in the frame of the locomotive
                            -- this client DRAWS (2026-10-23: a collider segment touched the stair 2.8 tiles nearer
                            -- her than her own chain can reach -- the server's chain or our drawing is off)
                            local ox, oy = o:getX(), o:getY()
                            local cu, cw = I.toLocal(pose, ox, oy)
                            local hl = ""
                            local hi = RR.Body.headIndex and RR.Body.headIndex(crec)
                            local hp = hi and RR.Body.trainPose and RR.Body.trainPose(crec, hi)
                            local rp = crec.renderPose or crec.lastPose
                            if hp then
                                local hu, hw = I.toLocal(hp, ox, oy)
                                hl = string.format(" | in HER frame (rigid) u=%.2f w=%.2f", hu, hw)
                            end
                            if rp then
                                local ru, rw = I.toLocal(rp, ox, oy)
                                hl = hl .. string.format(" | in her DRAWN frame u=%.2f w=%.2f", ru, rw)
                            end
                            print(string.format("      at (%.2f, %.2f): in the caboose's frame u=%.2f w=%.2f%s", ox, oy, cu, cw, hl))
                        end
                    end
                    local os = sq:getObjects()
                    for k = 0, os:size() - 1 do
                        local o = os:get(k)
                        local md = o:hasModData() and o:getModData() or nil
                        if md and (md.rrSight or md.rrWall) then
                            print(string.format("    on %d,%d: %s %s", sq:getX(), sq:getY(), md.rrSight and "sight wall" or "parked-wall blocker",
                                tostring(md.rrSight or md.rrWall)))
                        end
                    end
                end)
            end
        end
    end
end

function Cl.report()
    local I = Int()
    local p = getPlayer()
    print("[Railroader] car interior: enabled=" .. tostring(Cl.enabled) .. "  blocked=" .. tostring(blocked())
          .. "  mode=" .. (mp() and "multiplayer" or "singleplayer")
          .. "  climbing=" .. tostring(Cl.climb ~= nil))
    if not (p and I) then print("  (no player or no RR_CarInterior)"); return end
    print(string.format("  player at (%.2f, %.2f, z %.3f)", p:getX(), p:getY(), p:getZ()))
    print("  climb-menu right-clicks at a doorway on a 3D screen (no click test): " .. tostring(Cl.clicks3D or 0)
          .. "; our own menu opened where vanilla built none: " .. tostring(Cl.fallbacks or 0))
    if Cl.lastClick then print("  last 3D right-click: " .. Cl.lastClick) end
    if mp() then
        print(string.format("  claim to the server (phase 9-0): last sent %s, %d sent this session",
            Cl.claimSent and ("car " .. tostring(Cl.claimSent)) or (Cl.claimSent == false and "none" or "nothing yet"),
            Cl.claimsSent or 0))
    end
    if Cl.cur then
        local _, _, u = findUnit(Cl.cur.id)
        local pose = u and carPose(u, scratchPose)
        if pose then
            local lu, lw = I.toLocal(pose, p:getX(), p:getY())
            print(string.format("  ON car %s (%s): u=%.2f w=%.2f of %.2f x %.2f, deck %.3f -> z should be %.3f",
                tostring(Cl.cur.id), tostring(Cl.cur.kind), lu, lw, Cl.cur.g.halfLen, Cl.cur.g.halfWid,
                Cl.cur.g.deckZ, I.standZ(Cl.cur.g, pose, lu, lw)))
            if I.isEnd(Cl.cur.g) then
                -- what the ENGINE says about his square and the car's centre square: seen (couldSee /
                -- canSee), lit, in a room -- "the light goes at the far door" is either vanilla's view cone
                -- (canSee false behind him, couldSee true) or a wall cutting him off (couldSee false)
                local function sqLine(label, sx, sy, sz)
                    local sq = nil
                    pcall(function() sq = getCell():getGridSquare(math.floor(sx), math.floor(sy), math.floor(sz)) end)
                    if not sq then print("  " .. label .. ": no square"); return end
                    local cs, cn, lv, rm = "?", "?", -1, "?"
                    pcall(function() cs = tostring(sq:isCouldSee(0)) end)
                    pcall(function() cn = tostring(sq:isCanSee(0)) end)
                    pcall(function() lv = sq:getLightLevel(0) end)
                    pcall(function() rm = tostring(sq:isInARoom()) end)
                    print(string.format("  %s (%d,%d,%d): couldSee=%s canSee=%s light=%.2f inRoom=%s", label,
                        math.floor(sx), math.floor(sy), math.floor(sz), cs, cn, tonumber(lv) or -1, rm))
                end
                sqLine("his square", p:getX(), p:getY(), p:getZ())
                sqLine("the car's centre square", pose.x, pose.y, (pose.z or 0) + Cl.cur.g.deckZ)
                local dd = Cl.day
                print(string.format("  window light: %d source(s) at level %s (outdoor ambient %.2f, RR.CarInteriorClient.DAYLIGHT=%s), made this session %d",
                    #dd.srcs, tostring(dd.level), ambientNow(), tostring(Cl.DAYLIGHT), dd.made or 0))
                local op, on = Cl.endOpen(u)
                print(string.format("  caboose zone %s, height %.3f lvl, view %s, end doorways +u %s -u %s, stair side %s",
                    tostring(Cl.cur.zone), I.zoneHeight(Cl.cur.g, lu, lw) or -1,
                    Cl.cur.viewOpen and "OPEN (in the doorway / cabin)" or "shut",
                    op and "open" or "shut", on and "open" or "shut", tostring(I.stairSide(Cl.cur.g, lu, lw))))
            end
            local side = I.doorFromInside(Cl.cur.g, lu, lw)
            print("  at a doorway: " .. (side and (side > 0 and "the +X side" or "the -X side") or "no"))
            local rr = Cl.cur.ride
            print(rr and string.format("  RIDING (the car moves): pinned at u=%.2f w=%.2f", rr.u, rr.w)
                  or "  the car stands: walking")
            Cl.stairLines(p)
            print(string.format("  facing turned with the car: %d time(s) (RIDE_FACE=%s)",
                                Cl.faceTurns or 0, tostring(Cl.RIDE_FACE)))
        else
            print("  ON car " .. tostring(Cl.cur.id) .. " -- which this tick CANNOT be found (a fault)")
        end
    else
        local d = nearestDoor(p)
        print("  on the ground; at a doorway: " .. (d and ("car " .. tostring(d.u.id) .. ", side " .. d.side
            .. ", standing=" .. tostring(standing(d.rec))) or "no"))
        Cl.stairLines(p)
    end
    if Cl.view then
        print(string.format("  cut-away view of car %s, closed for %.1f s:", tostring(Cl.view.id), Cl.view.closedFor))
        -- where each part REALLY is, read off the engine (2026-10-10: the contour parts stood rotated and
        -- off their place, a new one on every re-entry): position, the model's angle and the direction
        -- vector's, against the car's own heading
        local _, _, ru = findUnit(Cl.view.id)
        local vp = ru and carPose(ru, {}) or nil
        local carDeg = vp and math.deg(math.atan2(vp.dirY or 0, vp.dirX or 1)) or 0
        for name, e in pairs(Cl.view.parts) do
            local alpha, x, y, anim, vec = nil, nil, nil, nil, nil
            local inW, aid = nil, nil
            if e.animal then
                pcall(function() inW = e.animal:isExistInTheWorld() end)
                pcall(function() aid = e.animal:getAnimalID() end)
                pcall(function() alpha = e.animal:getAlpha(0) end)
                pcall(function() x, y = e.animal:getX(), e.animal:getY() end)
                pcall(function() anim = e.animal:getAnimAngle() end)
                pcall(function() vec = e.animal:getDirectionAngle() end)
            end
            print(string.format("    %-9s spawned=%s line=%s/%s isLine=%s pins=%d inWorld=%s id=%s alpha asked %.3f engine %s  at %s  off car %s  model %s deg, vector %s deg (car %.1f)",
                name, tostring(e.animal ~= nil), tostring(e.spec and e.spec.line), tostring(e.spec and e.spec.lineDoor),
                tostring(Cl.isLinePart(e.spec)), e.pins or 0, tostring(inW), tostring(aid), e.alpha or -1, tostring(alpha),
                x and string.format("%.2f,%.2f", x, y) or "?",
                (x and vp) and string.format("%.2f", math.sqrt((x - vp.x) ^ 2 + (y - vp.y) ^ 2)) or "?",
                anim and string.format("%.1f", anim) or "?", vec and string.format("%.1f", vec) or "?", carDeg))
        end
    end
    -- every inside-set part in the cell: more than the view holds = parts left behind by an earlier view
    local n, ours = 0, 0
    pcall(function()
        local list = getCell():getAnimals()
        for k = 0, list:size() - 1 do
            local a = list:get(k)
            local t = a and a:getAnimalType()
            if t and string.sub(tostring(t), 1, 7) == "rr_cbs_" then
                n = n + 1
                if Cl.view then for _, e in pairs(Cl.view.parts) do if e.animal == a then ours = ours + 1 end end end
            end
        end
    end)
    print(string.format("  inside-set parts in the cell: %d, of them the view's own: %d%s", n, ours,
        (n > ours) and "  <-- LEFTOVERS from an earlier view" or ""))
    local f = Cl.lastFall
    if f then
        print(string.format("  last exit without E: fall chance %.2f roll %.3f -> %s; hurt chance %.2f roll %.3f -> %s",
            f.chance, f.roll, f.fell and "fell" or "feet", f.ichance or 0, f.iroll or 0,
            f.inj and (f.inj.kind .. " on " .. f.inj.part) or "unhurt"))
    end
    print(string.format("  jumps off a moving car this session: %d, refused for want of clear ground: %d  (RR.CarInteriorClient.JUMP=%s JUMP_CHECK=%s RIDE=%s); walked down a caboose's steps: %d",
        Cl.jumps or 0, Cl.jumpsRefused or 0, tostring(Cl.JUMP), tostring(Cl.JUMP_CHECK), tostring(Cl.RIDE), Cl.stepsDown or 0))
    print(string.format("  climb-in cut at %.2f of the second clip (RR.CarInteriorClient.CLIMB_CUT_PC)", Cl.CLIMB_CUT_PC or -1))
    if RR.SeatHold and RR.SeatHold.report and (Cl.cur or Cl.climb) then RR.SeatHold.report() end
end

Events.OnTick.Add(Cl.tick)
if Events.OnTickEvenPaused then Events.OnTickEvenPaused.Add(Cl.tickPaused) end
if Events.OnPlayerUpdate then Events.OnPlayerUpdate.Add(Cl.onPlayerUpdate) end
Events.OnGameStart.Add(function() Cl.sweep() end)

Cl.STAND_ON_MOVE = true
Cl.stoodUp = 0
-- standUp(p): vanilla's getting-up for a man sitting on furniture (ISMoveableSpriteProps:walkToAndEquip's
-- own recipe); nothing for anybody else
function Cl.standUp(p)
    local sitting = false
    pcall(function() sitting = p:isSittingOnFurniture() end)
    if not sitting then return false end
    if ISTimedActionQueue and ISWaitWhileGettingUp then
        pcall(ISTimedActionQueue.clear, p)
        pcall(function() ISTimedActionQueue.add(ISWaitWhileGettingUp:new(p)) end)
    else
        pcall(function() p:setVariable("forceGetUp", true) end)
    end
    Cl.stoodUp = Cl.stoodUp + 1
    say("stood up off the furniture: the car moves off and its seats are taken in")
    return true
end

-- MEDICAL CHECK IN A CAR (run 5, owner 2026-10-24: "inside a car you cannot examine another player").
-- Vanilla's ISHealthPanel.canPerformMedicalCheck asks luautils.walkAdj to the patient's square first,
-- and a path over the level-0 squares UNDER the car never forms (walls, wheels) -- the same reason our
-- caboose pieces skip vanilla's walks. Two men on the same car within MED_REACH are adjacent already:
-- the check is granted in place, and the action's own "he has not moved" test is answered the same way
-- (an observer's pin of a man on a deck can nudge his x by a hair between frames).
Cl.MED_CHECK = true
Cl.MED_REACH = 2.0
Cl.medGranted = 0
local medPose = {}
function Cl.sameCarNear(p, other)
    local c = Cl.cur
    if not (Cl.MED_CHECK and c and c.id and p and other and p ~= other) then return false end
    local _, _, u = findUnit(c.id)
    local pose = u and carPose(u, medPose)
    if not pose then return false end
    local ok, ox, oy, px, py = pcall(function() return other:getX(), other:getY(), p:getX(), p:getY() end)
    if not (ok and ox and px) then return false end
    if not Int().onDeckPlan(c.g, pose, ox, oy) then return false end
    local dx, dy = ox - px, oy - py
    return dx * dx + dy * dy <= Cl.MED_REACH * Cl.MED_REACH
end
local function wrapMedical()
    if ISHealthPanel and ISHealthPanel.canPerformMedicalCheck and not ISHealthPanel._rrCarWrapped then
        local orig = ISHealthPanel.canPerformMedicalCheck
        ISHealthPanel.canPerformMedicalCheck = function(target, requester, ...)
            if Cl.sameCarNear(requester, target) then Cl.medGranted = Cl.medGranted + 1; return true end
            return orig(target, requester, ...)
        end
        ISHealthPanel._rrCarWrapped = true
    end
    if ISMedicalCheckAction and ISMedicalCheckAction.isValid and not ISMedicalCheckAction._rrCarWrapped then
        local origV = ISMedicalCheckAction.isValid
        ISMedicalCheckAction.isValid = function(self, ...)
            if Cl.sameCarNear(self.character, self.otherPlayer) then return true end
            return origV(self, ...)
        end
        ISMedicalCheckAction._rrCarWrapped = true
    end
end
Events.OnGameStart.Add(wrapMedical)
Cl.wrapMedical = wrapMedical

print("[Railroader] RR_CarInteriorClient.lua: loaded OK (climb into a standing car with E)")

return Cl
