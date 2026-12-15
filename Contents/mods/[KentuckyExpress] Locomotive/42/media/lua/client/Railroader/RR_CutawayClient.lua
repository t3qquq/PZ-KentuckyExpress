--***********************************************************************
-- Railroader / RR_CutawayClient -- A STANDING CAR OR LOCOMOTIVE OPENS WHEN IT HIDES THE PLAYER.
--
-- The adapter over the pure RR_Cutaway (owner, 2026-09-25): when the character is behind a
-- standing unit -- the unit drawn in front of him, the way a vanilla building is -- it opens:
--   * a LOCOMOTIVE: her carbody dissolves away and her FRAME (sills, walkway deck, fuel tank,
--     pilots, steps; tools/split_loco_frame.py) is drawn in its place; the trucks stay;
--   * a CAR whose kind has a cut-away set (interiorParts): the body and both sliding doors
--     dissolve away and its Floor part is drawn in their place;
--   * a car with no such set (the dummy box): the body dissolves away, its trucks stay.
-- A MOVING train is never opened (owner, 2026-09-25), and one that starts moving closes -- with ONE
-- exception (Task 3.H W4, owner 2026-11-02): the locomotive the local player is WALKING ON. Her hood
-- hides him on her far walkway whether she stands or rolls, so she opens for him on the move as well
-- (knob CC.WALK_MOVING); her frame is then re-posed right after her pose (CC.followFor, from
-- RR_TrainEntity's tick) so it does not trail her by a tick.
--
-- WHAT IS SPAWNED. The frame and the floor are EXTRA animals on the unit's own origin, facing
-- with it (ROLLING_STOCK_DESIGN 8.5 rule 3: one origin, so they depth-sort by honest per-vertex
-- depth), spawned the moment a unit opens and dropped LINGER seconds after it closes. The
-- body never loses a triangle: it is the same body at alpha HIDDEN. The extra part is drawn at
-- FULL alpha from its first frame -- it lies inside the body's own volume, coincident with its
-- floor, so while the body is drawn nothing of it shows -- and only the BODY dissolves (the
-- dither in rr_loco.frag / rr_car.frag). Closing is the reverse: the body dissolves back in and
-- the part is hidden only once the body is whole.
--
-- ONE OWNER PER ALPHA. This file writes rec._cutAlpha (her body) and u._cutAlpha (a car's
-- body and doors); the pins that already hold those animals' opacity every tick write them
-- (RR_TrainEntity.pinBody, RR_MPClient.pinUnit, RR_Cars.bodyAlpha). The extra parts are this
-- file's alone. A car the player is standing IN belongs to RR_CarInteriorClient (u._intAlpha)
-- and is not touched here; the body takes the lower of the two.
--
-- WHO IT IS FOR. Player 0 (split screen: the first player decides for all -- the pins write all
-- four indices). A record he is aboard (in her cab) is never opened.
--
-- BOTH MODES. The alpha is local and never goes on the wire, so on a connected client each
-- player opens what hides HIM. The parts are client-built animals, like the trucks, and
-- DECORATION there (RR_MPClient never binds one as a unit). The co-op host's parts replicate
-- (GameServer.server in the same process) -- harmless, they are drawn inside the bodies.
--
--   RR.CutawayClient.report()     every unit near him: open, which ray hit and where, alpha
--   RR.CutawayClient.enabled      live knob; false = everything closes
--   RR.CutawayClient.LOCO / .CARS live knobs per kind of unit
--***********************************************************************

RR = RR or {}
local CC = {}
RR.CutawayClient = CC

CC.enabled = true
CC.LOCO = true
CC.CARS = true
CC.LINGER = 3.0          -- s: an extra part stays spawned this long after its unit closes
CC.FRAME_TYPE = "rr_lframe"
CC.MD_PART = "rrCutPart"
-- every animal type this file spawns: RR_MPClient treats them as decoration (never a wire id)
CC.PART_TYPES = { rr_lframe = true }

CC.views = {}            -- key (a record table, or a car's unit id) -> view

local function Cut() return RR.Cutaway end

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
local function shieldGod(a) a:setExtraInfoFlag(CheatType.GOD_MODE, true) end
local function shieldShoot(a) a:setShootable(false) end
local function shieldInv(a) a:setIsInvincible(true) end
local function markPart(a) a:getModData()[CC.MD_PART] = true end
local function readPart(a) return a:getModData()[CC.MD_PART] == true end
local function readBehavior(a) return a:getBehavior() end
local function addToWorld(a) a:addToWorld() end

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
    local adef = AnimalDefinitions and AnimalDefinitions.getDef and AnimalDefinitions.getDef(atype)
    if not adef then return nil end
    local breed = pickBreed(adef, skin)
    if not breed then return nil end
    local a = nil
    pcall(function() a = addAnimal(getCell(), math.floor(x), math.floor(y), math.floor(z), atype, breed) end)
    if not a then return nil end
    pcall(addToWorld, a)
    pcall(shieldGod, a); pcall(shieldShoot, a); pcall(shieldInv, a)
    pcall(markPart, a)
    pcall(alphaSet, a, Cut().C.HIDDEN)
    local ok, beh = pcall(readBehavior, a)
    if not ok then beh = nil end
    if beh then pcall(blockMove, beh) end
    return a, beh
end

local function despawn(a)
    if not a then return end
    -- the MODEL first (RR_Trucks.onRemove): after removeFromWorld nothing culls it any more
    pcall(function() a:setDoRender(false) end)
    pcall(function() a:setSceneCulled(true) end)
    pcall(function() a:removeFromWorld() end)
    pcall(function() a:removeFromSquare() end)
end

local function dropView(key)
    local v = CC.views[key]
    if not v then return end
    despawn(v.animal)
    CC.views[key] = nil
end

function CC.dropAll()
    for key in pairs(CC.views) do dropView(key) end
end

-- the car's DRAWN pose (RR_Cars posed u.pose this tick; a car turned end for end faces back)
local function carDrawn(u, out)
    local p = u.pose
    if not (p and p.x) then return nil end
    out.x, out.y, out.z = p.x, p.y, p.z or 0
    if u.f == true then out.dirX, out.dirY = -(p.dirX or 1), -(p.dirY or 0)
    else out.dirX, out.dirY = p.dirX or 1, p.dirY or 0 end
    return out
end

-- her DRAWN pose: a client draws her body at renderPose, singleplayer at lastPose
local function locoDrawn(rec, out)
    local p = rec.renderPose or rec.lastPose
    if not (p and p.x) then return nil end
    out.x, out.y, out.z = p.x, p.y, p.z or 0
    out.dirX, out.dirY = p.dirX or 1, p.dirY or 0
    return out
end
CC.WALK_MOVING = true      -- W4: the loco he walks on opens on the move too; false = never on the move

-- the Floor part's animal type of a car kind, or nil when the kind has no cut-away set
local function floorType(kind)
    local K = RR.Consist and RR.Consist.KINDS and RR.Consist.KINDS[kind or ""]
    local spec = K and K.interiorParts
    if not (spec and spec.parts) then return nil end
    for _, part in ipairs(spec.parts) do
        if part.name == "Floor" then
            local ty = (spec.prefix or "") .. string.lower(part.name)
            CC.PART_TYPES[ty] = true
            return ty
        end
    end
    return nil
end

-- the contour parts of a car kind (`line` / `lineDoor` entries of its cut-away set), as
-- { type, spec } -- owner, 2026-10-11: an open doorway whose door the cut-away has dissolved is
-- outlined by these meshes, not by RR_CarDoorOutline's jiggling UI overlay. Cached per kind.
-- (re-read when the kind's part list changes, so a console edit of a kind is seen)
local lineCache = {}
local function lineParts(kind)
    kind = kind or ""
    local K = RR.Consist and RR.Consist.KINDS and RR.Consist.KINDS[kind]
    local spec = K and K.interiorParts
    local n = spec and spec.parts and #spec.parts or 0
    local got = lineCache[kind]
    if got and got.spec == spec and got.n == n then return got.list or nil end
    local out = {}
    for _, part in ipairs(spec and spec.parts or {}) do
        if part.line ~= nil or part.lineDoor ~= nil then
            local ty = (spec.prefix or "") .. string.lower(part.name)
            CC.PART_TYPES[ty] = true
            out[#out + 1] = { type = ty, spec = part, name = part.name }
        end
    end
    if #out == 0 then out = false end
    lineCache[kind] = { spec = spec, n = n, list = out }
    return out or nil
end
CC.lineParts = lineParts

-- a contour's alpha in the cut-away: RR_CarInteriorClient.lineAlpha's own rule, handed the
-- cut-away's strength (a cabinet) and the unit (a doorway: its door's drawn alpha, while passable)
local lineView, lineElem = { parts = {} }, {}
local function lineAlphaFor(u, spec)
    local Cl, D = RR.CarInteriorClient, RR.CarDoor
    if not (Cl and Cl.lineAlpha and D and D.outlineStrength) then return Cut().C.HIDDEN end
    lineView.id = u.id
    lineElem.spec = spec
    return Cl.lineAlpha(lineView, lineElem, false, D.outlineStrength(u._cutAlpha or 1), u)
        or Cut().C.HIDDEN
end
CC.lineAlphaFor = lineAlphaFor

-- the roof, in tiles above the rails
local function carHeight(kind)
    local K = RR.Consist and RR.Consist.KINDS and RR.Consist.KINDS[kind or ""]
    return (K and tonumber(K.cutHeight)) or Cut().C.CAR_HEIGHT
end

local function locoHeight()
    if RR.Body and RR.Body.extents then
        local _, _, tall = RR.Body.extents(0.7)
        if tall then return tall end
    end
    return 4.73
end

-- the unit the player is standing IN (RR_CarInteriorClient owns that one), by id
local function interiorId()
    local I = RR.CarInteriorClient
    if not I then return nil end
    if I.cur then return I.cur.id end
    if I.climb and I.climb.carId then return I.climb.carId end
    if I.view and I.view.id then return I.view.id end
    return nil
end

-- cabinGauge(u) -> { hh, wh } of the caboose's CABIN when the local player stands on that caboose's
-- platform or stair (RR_CarInteriorClient: on it, the inside view shut), else nil
CC._cabG = {}
function CC.cabinGauge(u)
    local Cl, I = RR.CarInteriorClient, RR.CarInterior
    local c = Cl and Cl.cur
    if not (c and u and c.id == u.id and not c.viewOpen and I and I.isEnd and I.isEnd(c.g)) then return nil end
    CC._cabG.hh, CC._cabG.wh = c.g.halfLen, c.g.halfWid
    return CC._cabG
end

local function aboard(rec)
    local R = RR.Ride
    return R ~= nil and R.current == rec
end

-- the view: an extra part on the unit's origin, fully drawn while wanted, hidden once the body
-- is whole again, dropped after LINGER
-- lineA: a contour part's own alpha (lineAlphaFor), written over the Floor rule's 1 / HIDDEN
-- unit: the car whose livery a new part wears (nil for her frame)
local function tickView(key, atype, pose, wanted, bodyAlpha, dt, lineA, unit)
    local v = CC.views[key]
    if wanted and not v then
        local skin = unit and RR.Cars and RR.Cars.skinOf and RR.Cars.skinOf(unit) or nil
        local a, beh = spawnPart(atype, pose.x, pose.y, pose.z, skin)
        if not a then return end
        v = { animal = a, behavior = beh, type = atype, alpha = Cut().C.HIDDEN, closedFor = 0 }
        CC.views[key] = v
        CC.spawned = (CC.spawned or 0) + 1
    end
    if not v then return end
    v.seen = true
    if wanted then
        v.closedFor = 0
        v.alpha = 1
    else
        v.closedFor = v.closedFor + dt
        -- hidden only once the body has dissolved back in: until then it fills the holes
        if (bodyAlpha or 1) >= 1 then v.alpha = Cut().C.HIDDEN end
    end
    if lineA ~= nil then v.alpha = lineA end
    pcall(writePos, v.animal, pose.x, pose.y, pose.z)
    pcall(writeFace, v.animal, pose.dirX, pose.dirY)
    pcall(alphaSet, v.animal, v.alpha)
    if v.behavior then pcall(blockMove, v.behavior) end
    if not wanted and v.closedFor >= CC.LINGER and (bodyAlpha or 1) >= 1 then dropView(key) end
end

-- one unit: measure, step the trigger, fade. Returns the state for report().
local drawnPose = {}
local function measure(st, pose, g, height, px, py, pz, standing, excluded, dt)
    local C = Cut()
    if not (pose and g) or excluded or not standing then
        st.open = false; st.clearFor = 0; st.k = nil
        return false
    end
    local top = C.topLevels(pose.z, height)
    local hit, k = C.occludes(pose, g.hh, g.wh, top, px, py, pz, 0)
    -- kept open by EITHER rectangle: a ray that starts inside a rectangle does not count
    -- (RR_Cutaway.occludes), so a man hugging the far flank -- inside the padded one -- is held
    -- by the bare one, which his ray enters at once
    local hitPad = false
    if st.open then hitPad = hit or C.occludes(pose, g.hh, g.wh, top, px, py, pz, C.C.EXIT_PAD) end
    st.k = k
    return C.step(st, hit, hitPad, dt)
end

local recs = {}
local lastMs = nil
local standingHere = false   -- the unit being measured counts as standing (scratch, one per tick loop)

-- followFor(rec): RR_TrainEntity's tick, right after her pose -- her open frame is written on the pose
-- she was JUST given (CC.tick runs before her tick in a frame: on the move the frame would trail her
-- body by v*dt). Nothing when no frame is out for her.
local followPose = {}
function CC.followFor(rec)
    local v = CC.views[rec]
    if not (v and v.animal) then return end
    local dp = locoDrawn(rec, followPose)
    if not dp then return end
    pcall(writePos, v.animal, dp.x, dp.y, dp.z)
    pcall(writeFace, v.animal, dp.dirX, dp.dirY)
end

function CC.tick()
    -- no unit near any player (RR_Near, 2026-11-04) and none opened: nothing hides him, nothing to close
    local N = RR.Near
    if N and N.idle() then
        local any = false
        for _ in pairs(CC.views) do any = true; break end
        if not any then lastMs = nil; return end
    end
    local C = Cut()
    if not (C and RR.Body and RR.Body.records) then return end
    local now = getTimestampMs and getTimestampMs() or 0
    local dt = lastMs and math.max(0, math.min(0.1, (now - lastMs) / 1000)) or 0
    lastMs = now
    local p = getPlayer()
    local on = CC.enabled and p ~= nil
    -- A 3D RENDERER (Project Viewpoint, 2026-10-29): the cut-away is an ISOMETRIC idea -- a
    -- unit "in front of" the player along the (1,1) ray hides him only on an iso screen. Under
    -- a renderer whose RR_View profile says isoCutaway=false everything stays shut (and an
    -- open unit closes by the ordinary fade). No RR_View = the iso behaviour.
    if on and RR.View and RR.View.isoCutaway and not RR.View.isoCutaway() then on = false end
    local px, py, pz = 0, 0, 0
    if p then px, py, pz = p:getX(), p:getY(), p:getZ() end
    local range2 = C.C.RANGE * C.C.RANGE
    local inId = interiorId()
    for _, v in pairs(CC.views) do v.seen = false end
    RR.Body.records(recs)
    for _, rec in ipairs(recs) do
        local sv = rec._sV
        local standing = rec.isCut or C.standing(rec.drive and rec.drive.v or 0, sv)
        local mine = aboard(rec)
        local n = RR.Body.trainUnits(rec)
        local hi = (not rec.isCut) and RR.Body.headIndex(rec) or nil
        for i = 1, n do
            local pose = RR.Body.trainPose(rec, i)
            local g = RR.Body.trainGauge(rec, i)
            local u = rec.units and rec.units[i]
            local isLoco = (i == hi)
            local st, height, excluded
            standingHere = standing
            if isLoco then
                rec._cut = rec._cut or {}
                st = rec._cut
                height = locoHeight()
                excluded = not (on and CC.LOCO) or mine
                -- STANDING ON HER (Task 3.H W2): a man on her walkway is inside her hull's rectangle, and a
                -- ray that starts inside it never counts -- so she would never open for the man her own
                -- long hood hides. Measured by her HOODS instead (RR_LocoWalkClient.hoodGauge); the frame
                -- left drawn already carries the landings and their steps (FRAME_TOP 2.35).
                local W = RR.LocoWalkClient
                local hg = W and W.hoodGauge and W.hoodGauge(rec, g)
                if hg then g = hg end
                -- W4 (owner, 2026-11-02): walking on her while she ROLLS, her hood hides him just the same
                if hg and CC.WALK_MOVING then standingHere = true end
            else
                if u then
                    u._cut = u._cut or {}
                    st = u._cut
                    height = carHeight(u.kind)
                    -- ON A CABOOSE'S PLATFORM OR STAIR (owner, 2026-10-09): a man on its FAR platform is
                    -- hidden by its cabin and cannot see the door he is going through, so the car he
                    -- stands on is measured too -- by its CABIN alone (the platform he stands on is
                    -- inside the hull's rectangle, and a ray that starts inside it never counts). On the
                    -- near platform the cabin hides nothing and it stays shut (decision 8); in its
                    -- doorway or cabin the inside view owns it, as before.
                    local cabG = (inId ~= nil and u.id == inId) and CC.cabinGauge(u) or nil
                    if cabG then g = cabG end
                    excluded = not (on and CC.CARS) or mine or (inId ~= nil and u.id == inId and not cabG)
                end
            end
            if st then
                local far = true
                if pose and pose.x then
                    local dx, dy = pose.x - px, pose.y - py
                    far = (dx * dx + dy * dy) > range2
                end
                local open = measure(st, pose, g, height, px, py, pz, standingHere, excluded or far, dt)
                local target = open and C.C.HIDDEN or 1
                if isLoco then
                    rec._cutAlpha = C.fadeStep(rec._cutAlpha or 1, target, dt)
                    if rec._cutAlpha >= 1 and not open then rec._cutAlpha = nil end
                    local dp = locoDrawn(rec, drawnPose)
                    if dp and (open or CC.views[rec]) then
                        tickView(rec, CC.FRAME_TYPE, dp, open, rec._cutAlpha, dt)
                    end
                else
                    -- opening a car the inside view has already opened (he stepped out of a caboose's
                    -- doorway onto its far platform) starts where that view has it: no half-drawn flash
                    if open and u._intAlpha and (u._cutAlpha or 1) > u._intAlpha then u._cutAlpha = u._intAlpha end
                    u._cutAlpha = C.fadeStep(u._cutAlpha or 1, target, dt)
                    if u._cutAlpha >= 1 and not open then u._cutAlpha = nil end
                    local ft = floorType(u.kind)
                    local key = u.id
                    if ft and key ~= nil then
                        local dp = carDrawn(u, drawnPose)
                        if dp and (open or CC.views[key]) then
                            tickView(key, ft, dp, open, u._cutAlpha, dt, nil, u)
                        end
                        -- the contours: not on the unit he stands on (its inside view draws them)
                        local lines = lineParts(u.kind)
                        if dp and lines and not (inId ~= nil and u.id == inId) then
                            for _, lp in ipairs(lines) do
                                local lk = tostring(key) .. ":" .. lp.name
                                if open or CC.views[lk] then
                                    tickView(lk, lp.type, dp, open, u._cutAlpha, dt, lineAlphaFor(u, lp.spec), u)
                                end
                            end
                        end
                    end
                end
            end
        end
    end
    -- a view whose unit has gone (driven off out of reach, deleted, coupled into a record we did
    -- not visit) is dropped: nothing else will ever close it
    for key, v in pairs(CC.views) do
        if not v.seen then dropView(key) end
    end
    CC.ticks = (CC.ticks or 0) + 1
    if CC.ticks % 300 == 0 then CC.sweep() end
end

-- paused: OnTick does not run, rendering does, and the engine's LOS pass can still zero an
-- animal's alpha (RR_TrainEntity's pinVisibility note). Hold the parts where they were.
function CC.tickPaused()
    for _, v in pairs(CC.views) do
        if v.animal then pcall(alphaSet, v.animal, v.alpha or 1) end
    end
end

-- strays: parts this session lost track of (PZ saves animals with the world)
function CC.sweep()
    local keep = {}
    for _, v in pairs(CC.views) do if v.animal then keep[v.animal] = true end end
    local list = nil
    pcall(function() list = getCell():getAnimals() end)
    if not list then return 0 end
    local doomed = {}
    for k = 0, list:size() - 1 do
        local a = list:get(k)
        local ok, mine = pcall(readPart, a)
        if ok and mine and not keep[a] then doomed[#doomed + 1] = a end
    end
    for _, a in ipairs(doomed) do despawn(a) end
    if #doomed > 0 then
        print(string.format("[Railroader] cutaway: swept %d stray part(s)", #doomed))
    end
    return #doomed
end

-- isPartType(ty): a type this file spawns (RR_MPClient: decoration, never a wire id)
function CC.isPartType(ty)
    if CC.PART_TYPES[ty] then return true end
    return false
end

function CC.report()
    local C = Cut()
    local p = getPlayer()
    print(string.format("[Railroader] cutaway: enabled=%s loco=%s cars=%s  views=%d  spawned so far=%d",
        tostring(CC.enabled), tostring(CC.LOCO), tostring(CC.CARS),
        (function() local n = 0; for _ in pairs(CC.views) do n = n + 1 end; return n end)(),
        CC.spawned or 0))
    if not (p and C) then print("  (no player or no RR_Cutaway)"); return end
    print(string.format("  player at (%.2f, %.2f, z %.2f); rays +-%.2f, pad %.2f, hold %.2f s, range %d",
        p:getX(), p:getY(), p:getZ(), C.C.BODY_R, C.C.EXIT_PAD, C.C.EXIT_HOLD, C.C.RANGE))
    RR.Body.records(recs)
    for _, rec in ipairs(recs) do
        local n = RR.Body.trainUnits(rec)
        local hi = (not rec.isCut) and RR.Body.headIndex(rec) or nil
        local v = rec.drive and rec.drive.v or 0
        print(string.format("  record %s%s: %d unit(s), v=%.2f%s -> %s", tostring(rec.id),
            rec.isCut and " (cut)" or "", n, v, rec._sV and string.format(" (server %.2f)", rec._sV) or "",
            (rec.isCut or C.standing(v, rec._sV)) and "standing" or "MOVING, never opened"))
        for i = 1, n do
            local pose = RR.Body.trainPose(rec, i)
            local u = rec.units and rec.units[i]
            local st = (i == hi) and rec._cut or (u and u._cut)
            local alpha = (i == hi) and rec._cutAlpha or (u and u._cutAlpha)
            local body = (i == hi) and rec.animal or (u and u.animal)
            local eng = nil
            if body then pcall(function() eng = body:getAlpha(0) end) end
            local key = (i == hi) and rec or (u and u.id)
            local view = key ~= nil and CC.views[key] or nil
            local dist = -1
            if pose and pose.x then dist = math.sqrt((pose.x - p:getX()) ^ 2 + (pose.y - p:getY()) ^ 2) end
            print(string.format("    unit %d %-8s %5.1f tiles  open=%s k=%s  alpha asked %.3f engine %s  part=%s",
                i, (i == hi) and "loco" or tostring(u and u.kind), dist,
                tostring(st and st.open or false), st and st.k and string.format("%.2f", st.k) or "-",
                alpha or 1, eng and string.format("%.3f", eng) or "?",
                view and string.format("%s alpha %.3f", tostring(view.type), view.alpha or -1) or "none"))
        end
    end
end

Events.OnTick.Add(CC.tick)
if Events.OnTickEvenPaused then Events.OnTickEvenPaused.Add(CC.tickPaused) end
Events.OnGameStart.Add(function() CC.sweep() end)

print("[Railroader] RR_CutawayClient.lua: loaded OK (standing cars and locomotives open when they hide the player)")

return CC
