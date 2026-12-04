--***********************************************************************
-- Railroader / RR_LightsRender  -- puts RR_Lights' emitters on the map (Task 1.K)
--
-- The pure model (shared/Railroader/RR_Lights) says WHAT is lit and WHERE, as offsets
-- along the route. This adapter samples the spline at those offsets and keeps a real
-- IsoLightSource alive on each resulting tile. Lifecycle mirrors RR_Sound/RR_Collider:
-- RR_TrainEntity calls onSpawn / update / onRemove per loco record.
--
-- THE THREE ENGINE FACTS THIS FILE IS BUILT AROUND (all verified in the B42 decompile,
-- get them wrong and the lights silently do nothing):
--
--  1. A REGISTERED LIGHT CANNOT BE MOVED. LightingJNI hands the position to the native
--     lighting engine exactly once, in addLight(); there is no setLightPos and the
--     per-frame reconcile (LightingJNI.checkLights) diffs ONLY colour and active.
--     So setX/setY on a live IsoLightSource updates the Java object and moves nothing.
--     To move a light you must removeLamppost + addLamppost a light at the new tile.
--     COLOUR, though, *is* diffed -- so intensity changes at a standing loco are free,
--     and only actual movement costs a re-registration.
--
--  2. YOU CANNOT RE-ADD THE OBJECT YOU JUST REMOVED. IsoCell.removeLamppost(ls) does
--     not unregister anything; it only sets ls.life = 0 and leaves the reaping to the
--     next lighting pass. Vanilla (BaseVehicle.updateWorldLights, the police lightbar)
--     dodges this by double-buffering two IsoLightSource objects per lamp and resetting
--     life = -1 by hand on the one it re-adds. We do the simpler thing IsoFire does and
--     CONSTRUCT A FRESH IsoLightSource every time -- a new object already has life = -1,
--     so we never write the `life` field at all (there is no setter for it, and writing
--     a public Java field from Kahlua is not something to bet the feature on).
--
--  3. LIGHTING RUNS AT 15 Hz, NOT AT FRAME RATE (PerformanceSettings.lightingFps), and
--     every add/remove sets Core.dirtyGlobalLightsCount, which forces the native engine
--     into a full global relight instead of an incremental one. A loco at track speed
--     crosses a tile several times a second and carries up to six emitters, so
--     reconciling every tick would pin the lighting engine in permanent global-relight
--     for no visible gain. Hence MIN_INTERVAL below: we re-place lights at the rate the
--     engine can actually show them. The battery still drains every tick.
--
-- Chunk streaming: LightingJNI silently drops any light that fails isInBounds() (i.e.
-- once the loco's chunk is not loaded around a player), and there is no callback. We
-- therefore rebuild from scratch on spawn and on re-adoption; the in-session
-- chunk-unload case is the same open hole as the rest of Task 1.G and is not fixed here.
--***********************************************************************

print("[Railroader] RR_LightsRender.lua: loading...")
require("Railroader/RR_Spline")
require("Railroader/RR_Body")
require("Railroader/RR_Lights")

local LightsRender = {}
LightsRender.enabled     = true
LightsRender.MIN_INTERVAL = 1.0 / 15.0   -- s between re-placements; see fact (3) above
LightsRender.MAX_RADIUS   = 20           -- engine clamps permanent lights to this anyway

--------------------------------------------------------------------------
-- Which END of the loco is leading, as a sign in ROUTE-DISTANCE space. The loco is always
-- POSED along the +distance tangent whichever way it is rolling (it's a loco -- it has no
-- "wrong way round"), so the leading end is a property of the reverser, not of the pose.
-- Only the ground BEAM uses this; the painted lamps burn at both ends.
--------------------------------------------------------------------------
local function leadSign(rec)
    return ((rec.reverser or 0) < 0) and -1 or 1
end

--------------------------------------------------------------------------
-- THE VISIBLE LAMPS: a texture swap, and nothing more.
--
-- The lenses are painted into the loco's own texture, so there is no lamp to position, no
-- grid square to keep it in, and no depth sort to lose. Being lit is just which of the
-- three skins is bound. This is the whole feature now -- it replaces ~120 lines of entity
-- spawning, pinning and orphan-sweeping that could never keep the lamp on the hood.
--
-- setSkinTextureName caches into the ModelSlot, so the model has to be rebuilt for the
-- swap to take: resetModelNextFrame() is the supported way (the updateModelTextures dirty
-- flag is NOT -- it routes through getHumanVisual(), which is null on an animal and NPEs).
-- We therefore only touch it when the skin ACTUALLY changes, i.e. on a keypress, never per
-- tick.
--
-- WHAT WE RECORD IS WHAT THE ANIMAL IS WEARING, NOT WHAT WE ASKED FOR. `rec.skin = want`
-- used to be written BEFORE the guarded call, so a bind that threw -- `getAnimalVisual()` is
-- not usable on the tick an animal is added to the world, which is exactly the tick
-- onSpawn/rebuild arm this on -- was booked as a success and could never be retried: the
-- string compare above short-circuits from then on and the locomotive keeps whatever skin
-- her AnimalVisual happened to hold until the driver moves the switch by hand. Same shape as
-- the licence grant that read `learnRecipe`'s return value and called a real success a
-- failure (CLAUDE.md, Task 2.I): ask the object what state it is in afterwards, never assume
-- the call landed. The read-back is the test -- `AnimalVisual.getSkinTexture()` returns the
-- name we just set (AnimalVisual.java:181-193, plain field for a live animal), so if it does
-- not come back equal the bind did not happen and the next tick tries again.
--------------------------------------------------------------------------
-- A RETRY MUST NEVER BE ABLE TO REBUILD THE MODEL TWICE. The obvious shape of this fix --
-- "bind, rebuild, check, clear the record on failure" -- turns a permanently failing check
-- into `resetModelNextFrame()` EVERY TICK, i.e. the locomotive's mesh and texture torn down
-- and rebuilt sixty times a second, which is a far worse defect than the one being fixed and
-- shows up as fine detail on the hull crawling. So the rebuild is moved BEHIND the check: the
-- skin name is a plain field write (AnimalVisual.java:196) and costs nothing to repeat, while
-- the rebuild happens only on a bind that provably landed -- and after it lands the string
-- compare above short-circuits, so it cannot happen twice for one switch position.
-- `getSkinTexture()` returns the field verbatim for a live animal (`animalRotStage` is -1
-- until a corpse rots, AnimalVisual.java:22/183), so a mismatch means a real problem and is
-- said once rather than retried in silence.
local SKIN_WARN_AT = 60   -- ~1 s of failed binds before we say so, once
local function applySkin(rec)
    if not rec.animal then return end
    local want = RR.Lights.skin(rec.lightState, rec.engine)
    if want == rec.skin then return end

    local bound = nil
    pcall(function()
        local vis = rec.animal:getAnimalVisual()
        vis:setSkinTextureName(want)
        bound = vis:getSkinTexture()
    end)

    if bound ~= want then
        -- Not bound. Leave the record empty so the next tick tries again -- but do NOT
        -- rebuild the model: there is nothing new on the visual to rebuild it for.
        rec.skinTries = (rec.skinTries or 0) + 1
        if rec.skinTries == SKIN_WARN_AT then
            print("[Railroader] lights: skin '" .. tostring(want) .. "' will not bind (visual says '"
                  .. tostring(bound) .. "') -- the painted lamps are stuck.")
        end
        rec.skin = nil
        return
    end

    rec.skin      = want
    rec.skinTries = 0
    pcall(function() rec.animal:resetModelNextFrame() end)
end

--------------------------------------------------------------------------
-- Make one IsoLightSource at a tile. Fresh object every time -- see fact (2).
--------------------------------------------------------------------------
local function makeSource(cell, tx, ty, tz, r, g, b, radius)
    local ls
    local ok = pcall(function()
        ls = IsoLightSource.new(tx, ty, tz, r, g, b, radius)
    end)
    if not (ok and ls) then return nil end
    if not pcall(function() cell:addLamppost(ls) end) then return nil end
    return ls
end

--------------------------------------------------------------------------
-- Reconcile the live sources against what RR_Lights says should exist right now.
-- Emitter i keeps slot i, so a beam that stays the same length just gets its tiles
-- (or its colour) updated rather than being torn down and rebuilt.
--------------------------------------------------------------------------
local function reconcile(rec)
    local L    = rec.lights
    local cell = getCell()
    if not cell then return end

    local size = 0.7
    if rec.animal then pcall(function() size = rec.animal:getAnimalSize() end) end
    local len  = RR.Body.extents(size)
    local seat = (RR.Body.seatOffset(size))          -- along-body only; the dome light

    local ems = RR.Lights.emitters(rec.lightState, rec.engine,
                                   { halfLen = len * 0.5, lead = leadSign(rec), seatOff = seat })

    for i, em in ipairs(ems) do
        local tx, ty, tz
        if em.frame == "seat" and rec.lastPose then
            -- The dome light is the one emitter that belongs to the BODY, not the rails:
            -- its job is to light the square the driver is pinned to (so he can read in
            -- the seat at night -- see CAB_INTENSITY in RR_Lights). rec.lastPose is the
            -- pose the loco was actually DRAWN with this tick, world offsets and
            -- RR_Calibrate included, and RR_Ride pins the rider from that same pose --
            -- so this lands on his square exactly, where the spline sample below would
            -- be up to a tile out through one of our 45-degree nodes.
            -- Z FLOORED, not rounded (the beam above rounds): a square's level is the
            -- TRUNCATION of a character's z, so a seat sitting at z = 0.6 belongs to
            -- level 0 and a rounded light would burn on level 1 -- above his head and
            -- not on his square at all. Same reasoning as RR_CabClimate.cabTile.
            local sx, sy, sz = RR.Body.seatWorld(rec.lastPose, size)
            tx, ty, tz = math.floor(sx), math.floor(sy), math.floor(sz)
        else
            -- Sample the RAILS, not the body frame: the beam is supposed to follow the
            -- track round a curve (see the header of RR_Lights). sampleExt extrapolates
            -- past a buffer stop instead of piling the whole beam onto the last node.
            local p = RR.Spline.sampleExt(rec.route, rec.distance + em.dOff)
            tx = math.floor(p.x + (rec.ox or 0))
            ty = math.floor(p.y + (rec.oy or 0))
            tz = math.floor((p.z or 0) + (rec.oz or 0) + 0.5)
        end
        local radius = math.floor(em.radius)
        if radius > LightsRender.MAX_RADIUS then radius = LightsRender.MAX_RADIUS end

        local cur = L.srcs[i]
        if cur and cur.tx == tx and cur.ty == ty and cur.tz == tz and cur.radius == radius then
            -- Same tile, same radius: colour is the ONE thing the engine will pick up
            -- in place (fact 1), so an intensity change costs nothing here.
            if cur.r ~= em.r or cur.g ~= em.g or cur.b ~= em.b then
                pcall(function()
                    cur.ls:setR(em.r); cur.ls:setG(em.g); cur.ls:setB(em.b)
                end)
                cur.r, cur.g, cur.b = em.r, em.g, em.b
            end
        else
            if cur and cur.ls then pcall(function() cell:removeLamppost(cur.ls) end) end
            local ls = makeSource(cell, tx, ty, tz, em.r, em.g, em.b, radius)
            L.srcs[i] = ls and { ls = ls, tx = tx, ty = ty, tz = tz, radius = radius,
                                 r = em.r, g = em.g, b = em.b, kind = em.kind } or nil
        end
    end

    -- Fewer emitters than last time (BRIGHT -> DIM, or the battery gave out): drop the tail.
    for i = #L.srcs, #ems + 1, -1 do
        local s = L.srcs[i]
        if s and s.ls then pcall(function() cell:removeLamppost(s.ls) end) end
        L.srcs[i] = nil
    end
end

--------------------------------------------------------------------------
-- Tear down every live source and empty the slot list. Used by onRemove (the
-- loco is gone) and rebuild (re-adoption -- the old session's sources, if any,
-- must not stay burning). A fresh IsoLightSource is made on the next reconcile.
--------------------------------------------------------------------------
local function clearSources(rec)
    local L = rec and rec.lights
    if not L or not L.srcs then return end
    local cell = getCell()
    for i = #L.srcs, 1, -1 do
        local s = L.srcs[i]
        if s and s.ls and cell then pcall(function() cell:removeLamppost(s.ls) end) end
        L.srcs[i] = nil
    end
end

--------------------------------------------------------------------------
-- onSpawn: give the record its switches and an empty source list.
--------------------------------------------------------------------------
function LightsRender.onSpawn(rec)
    if not (LightsRender.enabled and rec) then return end
    rec.lightState = rec.lightState or RR.Lights.newState()
    rec.lights     = { srcs = {}, acc = 0 }
    rec.skin       = nil            -- force applySkin to bind the right texture on tick 1
end

--------------------------------------------------------------------------
-- update(rec, dt, dtGame): called each tick from RR_TrainEntity.onTick, after the
-- pose is applied. Two different clocks, and keeping them apart is the whole point
-- of this signature:
--
--   dt      -- the MOTION step (RR_Drive.dtSim, capped at DT_MAX). Everything drawn
--              runs on it: the skin compare and the re-place cadence below.
--   dtGame  -- the CLOCK step (RR_Drive.dtGame). The battery runs on it, like fuel,
--              warm-up and the cooling water. **nil means DO NOT BILL** -- that is
--              how a connected multiplayer client says "I only draw her".
--
-- WHY THE BATTERY MOVED OFF `dt` (2026-08-26). It was billed on the capped motion
-- step under the comment "the battery is spent every tick (it's physics)", which is
-- true of the pose and false of a lamp: a lamp is a clock quantity, exactly like the
-- fuel it sits beside in RR_Engine. dtSim is capped at DT_MAX 0.05 s and dtGame is
-- not, so under x40 fast-forward the tank advanced forty times over and the headlight
-- about three -- waiting out the night in the shed with the headlight burning cost
-- about a thirteenth of what standing there in real time costs. The cap exists to
-- stop the BODY teleporting through a corner; nothing about it applies to a filament.
--
-- WHY `dtGame` GATES THE BILLING AT ALL. The battery has exactly one owner per
-- process -- whoever simulates her. In singleplayer and on the co-op host that is
-- RR_TrainEntity, which passes both steps. On a dedicated server it is
-- RR_ServerTrain, which calls RR.Lights.tick itself (this file lives in client/ and
-- is never loaded there). A CONNECTED CLIENT owns nothing: its rec.engine.battery is
-- a mirror re-based from every full snapshot, so a drain applied here was erased
-- within five seconds and, in between, put a charge on the control stand that the
-- server did not have. It calls this function with two arguments and bills nothing.
--------------------------------------------------------------------------
-- bill(rec, dtGame): the battery's half alone -- what a burning lamp costs on the game clock. The full
-- update below calls it; RR_TrainEntity's far path (a locomotive far from every player, standing)
-- calls ONLY it, so a headlight left on at the depot still drains her bank while nobody is near.
function LightsRender.bill(rec, dtGame)
    if not (LightsRender.enabled and rec and rec.route and rec.lights) then return end
    if dtGame and RR.Lights.tick(rec.lightState, rec.engine, dtGame) then
        print("[Railroader] lights: battery too low -- lights cut out.")
    end
end

function LightsRender.update(rec, dt, dtGame)
    if not (LightsRender.enabled and rec and rec.route) then return end
    if not rec.lights then LightsRender.onSpawn(rec) end
    local L = rec.lights

    LightsRender.bill(rec, dtGame)

    -- The painted lenses: a cheap string compare every tick, a model rebuild only when the
    -- switch actually moves.
    applySkin(rec)

    -- The world lights re-place at the rate the lighting engine can actually show them.
    L.acc = (L.acc or 0) + (dt or 0)
    if L.acc < LightsRender.MIN_INTERVAL then
        LightsRender.followSeat(rec)
        return
    end
    L.acc = 0
    reconcile(rec)
end

--------------------------------------------------------------------------
-- THE DOME FOLLOWS THE SEAT EVERY TICK UNDER A 3D RENDERER (owner, 2026-11-03: "riding in the cab in
-- 3D with the dome on, the light flickers while she moves"). Under Viewpoint the cab's inside, doors
-- and seat are models lit by ONE value read off a cell (OwnedLight.modelLightAt), and the dome at the
-- 15 Hz cadence above lagged the seat by up to v/15 tiles -- 1.3 tiles at 20 m/s -- so the lamp's cell
-- and the models' cells disagreed by a tile every few frames and the cab blinked between full and a
-- falloff step. Under 3D the ONE seat emitter is re-placed the tick its tile changes (one re-add per
-- tile crossed, the beam keeps its 15 Hz), and RR_BodyPieces hands the cab models this very cell for
-- their light (domeCell below). Iso is untouched: a tile's light there is not read per model.
-- Knob: LightsRender.SEAT_PER_TICK = false (the 15 Hz dome, for an A/B).
--------------------------------------------------------------------------
LightsRender.SEAT_PER_TICK = true
LightsRender.seatMoves = 0
local function threeD()
    local V = RR.View
    if not (V and V.caps) then return false end
    local ok, caps = pcall(V.caps)
    return ok and caps and caps.splitBody == true or false
end
LightsRender.threeD = threeD
local function seatTile(rec)
    local size = 0.7
    if rec.animal then pcall(function() size = rec.animal:getAnimalSize() end) end
    local sx, sy, sz = RR.Body.seatWorld(rec.lastPose, size)
    return math.floor(sx), math.floor(sy), math.floor(sz)
end
function LightsRender.followSeat(rec)
    if not (LightsRender.SEAT_PER_TICK and rec and rec.lastPose and rec.lights) then return end
    local L = rec.lights
    local i, cur
    for k, s in ipairs(L.srcs) do
        if s and s.kind == "cab" then i, cur = k, s; break end
    end
    if not cur or not threeD() then return end
    local tx, ty, tz = seatTile(rec)
    if cur.tx == tx and cur.ty == ty and cur.tz == tz then return end
    local cell = getCell()
    if not cell then return end
    if cur.ls then pcall(function() cell:removeLamppost(cur.ls) end) end
    local ls = makeSource(cell, tx, ty, tz, cur.r, cur.g, cur.b, cur.radius)
    L.srcs[i] = ls and { ls = ls, tx = tx, ty = ty, tz = tz, radius = cur.radius,
                         r = cur.r, g = cur.g, b = cur.b, kind = "cab" } or nil
    LightsRender.seatMoves = LightsRender.seatMoves + 1
end

-- domeCell(rec) -> tx, ty, tz of the cell her dome lamp burns in right now; nil when it does not.
function LightsRender.domeCell(rec)
    local L = rec and rec.lights
    if not (L and L.srcs) then return nil end
    for _, s in ipairs(L.srcs) do
        if s and s.kind == "cab" and s.ls then return s.tx, s.ty, s.tz end
    end
    return nil
end

--------------------------------------------------------------------------
-- onRemove: called from TrainEntity.clear. Sources must go with the loco or they
-- stay burning on an empty patch of track.
--------------------------------------------------------------------------
function LightsRender.onRemove(rec)
    clearSources(rec)
    if rec then rec.lights = nil end
end

--------------------------------------------------------------------------
-- rebuild(rec): tear the sources down so the next update re-registers them from
-- scratch. Needed after a re-adoption (the loco's old lights, if any, belong to a
-- session that is gone) and any time we suspect the engine has culled them.
--------------------------------------------------------------------------
function LightsRender.rebuild(rec)
    if not rec then return end
    clearSources(rec)
    rec.skin       = nil                         -- re-bind the skin from the restored switches
    rec.lightState = rec.lightState or RR.Lights.newState()
    rec.lights     = rec.lights or { srcs = {}, acc = 0 }
    rec.lights.acc = LightsRender.MIN_INTERVAL   -- reconcile on the very next tick
end

--------------------------------------------------------------------------
-- Driver-facing switches. No key bindings yet (that's the next step, with the HUD) --
-- these are the entry points those keys will call, and they work from the console now:
--     RR.LightsRender.cycleHead(RR.TrainEntity.active[1])
--------------------------------------------------------------------------
-- THE SEAT GATE (MP beta 2026-08-17, defect (I)). The keyboard's F was already behind
-- a passenger check in RR_Ride, but the CAB RADIAL's headlight slice calls setHead here
-- directly and was not -- which is how a passenger's log came to carry three
-- `headlight: DIM` lines. Asked here so every route shares one answer. It also explains
-- the evening's `cab light: ON` three times with no `off` between: the toggle flipped a
-- flag the server never confirmed and the next snapshot put back, so each press printed
-- ON again. Refusing is the honest half of that; the other half is that a passenger has
-- no business at the switch. Solo is untouched -- seat is always 0 there.
local function refusedSeat(rec)
    return (RR.Ride and RR.Ride.refuseSeat and RR.Ride.current == rec and RR.Ride.refuseSeat(rec))
           and true or false
end

function LightsRender.cycleHead(rec)
    if not (rec and rec.lightState) then return end
    if refusedSeat(rec) then return end
    RR.Lights.cycleHead(rec.lightState)
    if rec.lights then rec.lights.acc = LightsRender.MIN_INTERVAL end   -- show it now
    print("[Railroader] headlight: " .. RR.Lights.headLabel(rec.lightState, rec.engine))
end

--------------------------------------------------------------------------
-- setHead(rec, mode): drop the switch straight into one position (RR.Lights.OFF /
-- DIM / BRIGHT). What the cab radial menu calls -- see RR_CabMenu for why a menu must
-- not cycle. The F key keeps cycleHead above.
--------------------------------------------------------------------------
function LightsRender.setHead(rec, mode)
    if not (rec and rec.lightState) then return end
    if refusedSeat(rec) then return end
    RR.Lights.setHead(rec.lightState, mode)
    if rec.lights then rec.lights.acc = LightsRender.MIN_INTERVAL end   -- show it now
    print("[Railroader] headlight: " .. RR.Lights.headLabel(rec.lightState, rec.engine))
end

--------------------------------------------------------------------------
-- The dome light answers with no halo (owner, 2026-10-19): the halo it carried since
-- 2026-08-10 is removed. The HUD's CAB lamp and the console line say what it did.
--------------------------------------------------------------------------
function LightsRender.toggleCab(rec)
    if not (rec and rec.lightState) then return end
    -- NO SEAT GATE (owner, 2026-10-22): a passenger switches the dome too -- it lights his book as much as
    -- the driver's. In multiplayer his switch reaches the server through `cablight` (RR_Ride's F handler);
    -- the headlight stays the driver's.
    rec.lightState.cab = not rec.lightState.cab
    if rec.lights then rec.lights.acc = LightsRender.MIN_INTERVAL end
    print("[Railroader] cab light: " .. (rec.lightState.cab and "ON" or "off"))
    -- RUN 4 #8 (owner, 2026-10-22): switched ON with no power (a dead diesel and a flat bank) it says so --
    -- the switch still lands (it comes on by itself once she has power), but silence read as a dead key
    if rec.lightState.cab and RR.Lights and not RR.Lights.powered(rec.engine) then LightsRender.sayNoPower() end
end
LightsRender.noPowerSaid = 0
function LightsRender.sayNoPower()
    LightsRender.noPowerSaid = LightsRender.noPowerSaid + 1
    print("[Railroader] cab light: no power -- it will come on when she has power")
    local p = getPlayer and getPlayer()
    if p and HaloTextHelper and HaloTextHelper.addBadText then
        pcall(HaloTextHelper.addBadText, p, getText("IGUI_RR_CabLightNoPower"))
    end
end

--------------------------------------------------------------------------
-- lightReport(): WHICH SQUARE IS THE LOCOMOTIVE LIT FROM, AND WHAT IS SHE WEARING?
--
-- Written for a report that no existing instrument could answer (owner, 2026-08-13): at dusk
-- the loco's TEXTURE stays relatively light while the ground under her goes dark, and
-- switching the headlight on and off makes her snap to the right darkness and STAY there.
-- Three facts from the decompile bound the search, and they are why this prints what it
-- prints:
--
--  1. A MODEL AND THE GROUND UNDER IT ARE LIT FROM DIFFERENT PLACES. The floor sprite is
--     drawn from the square's own vertex colours; a character model is lit from
--     `character.getCurrentSquare()` -- `ModelInstance$PlayerData.updateLights`
--     (ModelInstance.java:595-640) reads THAT square's light and, crucially, **does nothing
--     at all if it is null**: no ambient, no fill lights, and the previous value is left
--     standing. So "the ground is right and the loco is not" is exactly the shape of the
--     loco being lit from the wrong square -- or from no square.
--
--  2. WE NEVER TELL THE ENGINE WHICH SQUARE SHE IS ON. `applyPose` writes setX/setY/setZ
--     only; `current` is maintained by `IsoMovingObject.postupdate` from `nextX/nextY`
--     (:960-985), which we also never write. Every other system in the mod (crush, the
--     collider, the cab heat source, the locker) computes its own tile from the pose and so
--     could never have noticed a disagreement here.
--
--  3. A MODEL REBUILD RE-SEEDS THE LIGHT AND A REBUILD IS WHAT THE SWITCH DOES.
--     `updateLights` allocates a fresh `PlayerData` and snaps it straight to the current
--     value (`bNeverDone` -> `setCurrentToTarget`), and `applySkin` above is the only thing
--     in the mod that rebuilds the model -- which is why moving the headlight switch fixes
--     it and why it then stays fixed.
--
-- The line that matters is `lit from`: `= pose` means the model is being lit from the square
-- she is standing on and the fault is elsewhere; anything else -- a different tile, or nil --
-- is the bug, and the difference between the two light levels is how much of it you are
-- seeing. Costs nothing and changes nothing (it only reads), so it is not debug-gated, like
-- every other RR.*.report().
--
-- THE TRUCKS ARE PRINTED BESIDE HER BECAUSE THEY ARE THE CONTROL GROUP, and the owner's own
-- observation is what makes them one (2026-08-13: "проблема только с корпусом, тележки -- не
-- светлые"). A truck is posed by the same three setters, wears the SAME atlas, and runs the
-- same shader minus an emissive block that is provably inert on the unlit skin (0 texels over
-- the magenta key). The one thing done to the carbody and never to a truck is
-- setSkinTextureName + resetModelNextFrame. So two entities a few tiles apart, lit by the
-- same sky, disagreeing is not a lighting question any more -- it is "what is different about
-- THIS entity", and these lines put the two side by side instead of asking a human to
-- remember which looked darker.
--------------------------------------------------------------------------
function LightsRender.lightReport()
    local cell = getCell()
    local p    = getPlayer()
    if not cell then print("[Railroader] lights: no cell yet.") return end
    local pn = 0
    if p then pcall(function() pn = p:getPlayerNum() end) end

    local function lvl(sq)
        if not sq then return -1 end
        local v = -1
        pcall(function() v = sq:getLightLevel(pn) end)
        return v
    end

    -- One entity, one block: the same six questions asked of the carbody and of each truck,
    -- so the two can be read against each other rather than remembered against each other.
    local function say(tag, a, extra)
        if not a then print(string.format("[Railroader]   %s: no animal", tag)) return end
        local px, py, pz = 0, 0, 0
        pcall(function() px, py, pz = a:getX(), a:getY(), a:getZ() end)
        local ptx, pty, ptz = math.floor(px), math.floor(py), math.floor(pz)
        local poseSq = cell:getGridSquare(ptx, pty, ptz)

        local cur, cx, cy, cz = nil, nil, nil, nil
        pcall(function() cur = a:getCurrentSquare() end)
        if cur then pcall(function() cx, cy, cz = cur:getX(), cur:getY(), cur:getZ() end) end

        local where
        if not cur then
            where = "NIL  <-- updateLights bails: the model keeps its last light for ever"
        elseif cx == ptx and cy == pty and cz == ptz then
            where = "= pose"
        else
            where = string.format("%d,%d,%d  <-- %d tiles off the pose",
                    cx, cy, cz, math.max(math.abs(cx - ptx), math.abs(cy - pty)))
        end

        print(string.format("[Railroader]   %s  pose tile %d,%d,%d", tag, ptx, pty, ptz))
        print(string.format("[Railroader]     lit from      %s", where))
        print(string.format("[Railroader]     light level   pose %.3f | lit-from %.3f",
                lvl(poseSq), lvl(cur)))
        local worn = "?"
        pcall(function() worn = tostring(a:getAnimalVisual():getSkinTexture()) end)
        print(string.format("[Railroader]     wearing       '%s'%s", worn, extra or ""))
    end

    local act = (RR.TrainEntity and RR.TrainEntity.active) or {}
    print(string.format("[Railroader] ===== LIGHT REPORT (player %d, %d loco(s)) =====", pn, #act))
    for i, e in ipairs(act) do
        local a = e.animal
        if not a then
            print(string.format("[Railroader]   loco %d: no animal", i))
        else
            say(string.format("loco %d '%s' CARBODY", i, tostring(e.label or "?")), a,
                string.format("  (we think '%s', switch %s)",
                              tostring(e.skin), RR.Lights.headLabel(e.lightState, e.engine)))

            -- The control group. Same atlas, same posing, no skin swap, no model rebuild.
            if e.trucks then
                for ti, t in ipairs(e.trucks) do
                    say(string.format("loco %d TRUCK %d", i, ti), t.animal)
                end
            else
                print("[Railroader]     (no trucks on this record -- RR.Trucks disabled?)")
            end

            -- Open ground well clear of her: what night is supposed to read as here.
            local px, py, pz = 0, 0, 0
            pcall(function() px, py, pz = a:getX(), a:getY(), a:getZ() end)
            local ref = cell:getGridSquare(math.floor(px) + 20, math.floor(py) + 20, math.floor(pz))
            print(string.format("[Railroader]     open ground +20,+20  light %.3f", lvl(ref)))

            local n = (e.lights and e.lights.srcs and #e.lights.srcs) or 0
            local kinds = {}
            if e.lights and e.lights.srcs then
                for _, s in ipairs(e.lights.srcs) do kinds[#kinds + 1] = tostring(s.kind) end
            end
            print(string.format("[Railroader]     our lights    %d (%s)", n, table.concat(kinds, ",")))
        end
    end
    local seated = RR.Ride and RR.Ride.current
    print(string.format("[Railroader]   reading in the cab: hook=%s knob=%s  lit cab now=%s  saves=%d fails=%d",
        tostring(ISReadABook ~= nil and ISReadABook._rrCabReadHooked == true),
        tostring(LightsRender.READ_IN_CAB), tostring(p ~= nil and LightsRender.readLit(p)),
        LightsRender.readSaves, LightsRender.readFails))
    if seated and p then
        print(string.format("[Railroader]     dome switch %s, power %s, vanilla says too dark: %s",
            tostring(seated.lightState and seated.lightState.cab),
            tostring(RR.Lights.powered(seated.engine)), tostring(p:tooDarkToRead())))
    end
    print("[Railroader] ===== END LIGHT REPORT =====")
end

--------------------------------------------------------------------------
-- READING IN A LIT CAB WHILE SHE ROLLS (owner, 2026-09-28).
-- Report: at night, dome on, moving -- the book stops with "too dark". The dome light is
-- placed right; what fails is that ISReadABook:isValid asks IsoPlayer.tooDarkToRead every
-- tick, which reads the light level of the character's `square` field -- one or two tiles
-- behind the seat at speed (the RR_CabClimate chase, 2026-08-12) -- off a lighting pass
-- that only runs at 15 Hz. At line speed that square is outside the lit patch and the
-- read is refused mid-page, with a reason that is not the real one.
-- Vanilla already answers this for a car: tooDarkToRead:8532 passes anyone IN A VEHICLE
-- while its battery is not flat, because a car has an interior light. Ours has no
-- getVehicle(), so we apply the same rule here, a little stricter: seated in our cab,
-- dome switched on, power gate open (RR.Lights.cabReadable). Nothing else about reading
-- changes -- the rest of vanilla's isValid still runs, through a stand-in for the
-- character whose only difference is tooDarkToRead() == false. The vehicle branch of
-- isValid (the one line that passes the character to Java) cannot run: our rider has no
-- getVehicle(). A throw falls back to vanilla's call as it is.
-- Knob: RR.LightsRender.READ_IN_CAB (false = vanilla's test, the old behaviour).
--------------------------------------------------------------------------
LightsRender.READ_IN_CAB = true
LightsRender.readSaves = 0    -- ticks a lit cab let a book through that vanilla called dark
LightsRender.readFails = 0    -- the stand-in threw and vanilla's call was used instead

-- RUN 5 (2026-10-24): the caboose's cabin too -- its lamps are re-made tile by tile on the move and lag
-- the 15 Hz lighting the same way, so a book read at night under them stopped "too dark". In its cabin
-- (or end doorway) with the lamps burning (switched on AND powered, RR_CaboosePowerClient's e.lit).
LightsRender.READ_IN_CABOOSE = true
function LightsRender.cabooseLit(chr)
    if not LightsRender.READ_IN_CABOOSE then return false end
    local F, PC = RR.CabooseFixClient, RR.CaboosePowerClient
    if not (F and F.insideId and PC and PC.state) then return false end
    local ok, id = pcall(F.insideId, chr)
    if not (ok and id) then return false end
    local e = PC.state[id]
    return e ~= nil and e.lit == true
end

function LightsRender.readLit(chr)
    if not LightsRender.READ_IN_CAB or not chr then return false end
    if LightsRender.cabooseLit(chr) then return true end
    local Ride = RR.Ride
    if not (Ride and Ride.seatedInCab and Ride.seatedInCab(chr)) then return false end
    local e = Ride.current
    return e ~= nil and RR.Lights.cabReadable(e.lightState, e.engine)
end

local function notDark() return false end
local proxyMeta = {
    __index = function(t, k)
        local real = rawget(t, "_rrReal")
        local f = function(_, ...) return real[k](real, ...) end
        rawset(t, k, f)                  -- one closure per method, per read action
        return f
    end,
}

function LightsRender.installReadHook()
    if not ISReadABook then return false end
    if ISReadABook._rrCabReadHooked then return true end
    ISReadABook._rrCabReadHooked = true
    local orig = ISReadABook.isValid
    LightsRender._origReadValid = orig
    function ISReadABook:isValid()
        local chr = self.character
        if not LightsRender.readLit(chr) then return orig(self) end
        local px = self._rrLitProxy
        if not px or rawget(px, "_rrReal") ~= chr then
            px = setmetatable({ _rrReal = chr, tooDarkToRead = notDark }, proxyMeta)
            self._rrLitProxy = px
        end
        local dark = chr:tooDarkToRead()   -- only for the count; vanilla calls it bare too
        self.character = px
        local ok, r = pcall(orig, self)
        self.character = chr
        if ok then
            if dark and r then LightsRender.readSaves = LightsRender.readSaves + 1 end
            return r
        end
        LightsRender.readFails = LightsRender.readFails + 1
        if LightsRender.readFails == 1 then
            print("[Railroader] cab reading: the lit-cab check threw (" .. tostring(r)
                  .. ") -- vanilla's too-dark test is used instead")
        end
        return orig(self)
    end
    print("[Railroader] RR_LightsRender: reading in a lit cab hooked")
    return true
end

if not LightsRender.installReadHook() and Events and Events.OnGameBoot then
    Events.OnGameBoot.Add(LightsRender.installReadHook)
end

RR = RR or {}
RR.LightsRender = LightsRender
print("[Railroader] RR_LightsRender.lua: loaded OK.")

return LightsRender
