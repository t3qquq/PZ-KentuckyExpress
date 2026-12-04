--***********************************************************************
-- Railroader / RR_BodyPieces -- her carbody drawn as FOUR pieces under a 3D renderer
-- (Task 3.G item 1; docs/3d/VIEWPOINT_DESIGN.md §7)
--
-- WHY. Project Viewpoint decides per character model, on the model's ORIGIN point alone,
-- whether to draw it this frame: `Characters.snapshot` skips one whose origin is more than 3
-- tiles from the camera and more than ~100 deg off the view; `ModelCull` culls one past 12
-- tiles that is outside the screen cone + 30 deg. Her carbody is ONE animal with its origin
-- in the middle of a 17.5-tile mesh, so turning away from the middle threw the whole body
-- away while half of it was on screen -- and the driver in first person, 3.95 tiles from that
-- origin, lost the whole locomotive the moment he looked forward. Nothing in Lua can change
-- the rule; what Lua CAN do is give the body more than one origin, exactly as the trucks
-- already are (Task 3.C). tools/split_loco_body.py cut RR_LocoBody into four pieces at
-- -5 / 0 / +5 tiles (tools/measure_body_cull.py chose them: at worst a half-tile sliver at the
-- edge of the screen, never a whole view), each with its own origin on the rail.
--
-- WHEN. Only while the renderer says so -- RR.View.caps().splitBody, a CAPABILITY, never a
-- renderer's name. Under iso nothing here exists: the body is drawn whole, as it always was,
-- and there is no seam for the iso depth sort to show.
--
-- THE CARRIER STAYS. The whole-body animal is the record's and the network's: position,
-- seat, sound, the API, REF and Crossing Signals all read it. It is only made INVISIBLE, and
-- not by alpha -- Viewpoint's capture writes alpha 1.0 (`Characters.fresh`), and ModelCull
-- undoes a scene cull every frame. The lever is the engine's own: `AnimalVisual.getModelTest`
-- draws `adef.bodyModelHeadless` for a live animal whose modData carries `headless = true`
-- (only vanilla butchering reads that key; our animals are never butchered), and rr_loco's
-- headless model is RR_LocoHidden -- one millimetre-sized triangle. A per-INSTANCE mesh
-- switch: set on this client's own copy, never on the wire, cleared again the moment the
-- renderer stops asking for pieces (and on load, where a save made under 3D carries it).
--
-- WHERE A PIECE STANDS. Off the CARRIER as it was just written -- its getX/Y/Z and its
-- forward direction -- never off a pose of our own: the body's facing is filtered in
-- multiplayer (Body.smoothFacing) and positioned by three different writers across the game
-- modes, and four pieces that disagree with it by a frame open seams along the cuts. So the
-- callers run this AFTER the body is posed: RR_TrainEntity after applyPose, RR_MPClient's
-- render pass after applyPoseLocal. The facing is getForwardDirection(), NOT getAnimAngle():
-- when Viewpoint culls the carrier the model's AnimationPlayer is released and its angle reads
-- 0, while the direction vector is the character's own and survives it.
--
-- LIFECYCLE: the trucks'. Built on demand by update(), removed with the trucks
-- (RR_Trucks.onRemove), swept with them (RR_Trucks.sweepOrphans), never persisted, DECORATION
-- on a connected client (RR_MPClient's DECORATION set) and never a wire id.
--
-- NOT ON A CO-OP HOST. In the host's process `GameServer.server` is true, so an animal it
-- builds is registered and REPLICATED -- every remote client would draw the host's pieces on
-- top of its own whole body. The host's own screen therefore keeps the whole body (the old
-- behaviour); a dedicated server's clients and singleplayer get the pieces.
--
-- Console: RR.BodyPieces.report() (in RR.Report.all()) · RR.BodyPieces.enabled = false (live:
-- the whole body back under 3D, for an A/B) · RR.BodyPieces.setEnabled(v) does both halves now.
--***********************************************************************

print("[Railroader] RR_BodyPieces.lua: loading...")
require("Railroader/RR_Body")
require("Railroader/RR_Glow")

RR = RR or {}

local BP = {}
BP.TYPES   = { "rr_lbody1", "rr_lbody2", "rr_lbody3", "rr_lbody4" }
BP.enabled = true
BP.HEADLESS_KEY = "headless"          -- AnimalVisual.getModelTest's own key; do not rename
-- A piece that has lost its square (a chunk took it) is rebuilt after this many checks in a
-- row; checked every LOST_EVERY ticks. Two, not one: the engine moves a character's square
-- fields at two different points of the frame (the cab-heat lesson).
BP.LOST_EVERY  = 30
BP.LOST_CHECKS = 2
-- A carrier whose `headless` flag keeps being taken off under us (a sync we did not expect)
-- would rebuild its model every frame. Past this many flips the switch stands down, loudly.
BP.FLIP_LIMIT  = 40
BP.counts = { spawned = 0, removed = 0, swept = 0, rebuilt = 0, hidden = 0, shown = 0, faceFixes = 0,
              glowSpawned = 0, glowOn = 0, glowOff = 0, mpRepins = 0, reasserted = 0, refaced = 0 }
--------------------------------------------------------------------------
-- MULTIPLAYER (owner, MP testbed 2026-11-03: "the cars are sunk into the ground, the locomotive
-- has two meshes, one of them sunk"). Two things a connected client does that singleplayer does not:
-- (1) EVERY animal on a client goes through IsoPlayer.updateRemotePlayer (IsoPlayer.java:2033-2038),
--     which puts it back on its network target -- level 0 for one we built ourselves -- inside the
--     engine's own update, i.e. AFTER our render-pass write and BEFORE the next draw. So a piece
--     (lifted pieceLift levels above the rails, its mesh lowered by the same amount) was drawn at
--     the rails' height: sunk. MP_HOLD re-writes every lifted piece from OnTick, the last word
--     before the draw (defect (O)'s remedy for the riders, IngameState order).
-- (2) The server re-sends the carrier's modData (RR_ServerTrain.save -> transmitModData), and its
--     table has no `headless` -- so our switch is wiped and the next model rebuild draws the whole
--     body beside its pieces. HL_CHECK re-asserts it every few frames (not counted as a flip:
--     it is expected here, and FLIP_LIMIT would stand the whole feature down after a few saves).
--------------------------------------------------------------------------
BP.MP_HOLD  = true   -- live: false = the render-pass write only (the sunk pieces, for an A/B)
BP.HL_CHECK = 5      -- frames between re-reads of a hidden carrier's flag; 0 = never (the defect)
BP.held = {}         -- animal -> { x, y, z, t }: the last lifted write, re-applied from OnTick in MP
-- AND SO THE RENDER PASS LEAVES THOSE WRITES TO THE TICK (2026-11-05, the MP run under Viewpoint: the
-- pieces' price was most of `render/cars draw` on the move). A connected client poses the pieces from
-- its RENDER pass, which runs after the frame is drawn; the engine's next update then moves every piece
-- (its network target, the z cap) and MP_HOLD's OnTick write is the one the draw sees. So the render
-- pass's own position, no-fall flag and cell pin never reached a frame -- each piece was written twice a
-- frame for one result. The render pass now only computes and notes (BP.held); the tick writes.
-- Knob BP.MP_RENDER_SKIP = false -> the render pass writes as well, as before.
BP.MP_RENDER_SKIP = true
local function renderSkip()
    return BP.MP_HOLD and BP.MP_RENDER_SKIP ~= false and RR.MPClient ~= nil
end
-- A carrier SHOWN again (3D -> iso; owner, MP testbed 2026-11-03: "after switching from 3D to iso the
-- body of the car and the locomotive stand at an angle to the rails and straighten only at a turn"):
-- resetModelNextFrame releases the AnimationPlayer and its successor is born at angle 0, while every
-- writer of her facing writes only on a CHANGE of heading (the deadband, defect (T)) -- so on a
-- straight nothing turned the new model. The carrier's own direction vector is still right; it is
-- handed back to the model for REFACE_FRAMES frames (setTargetAndCurrentDirection turns the model
-- only once the new player exists, IsoGameCharacter.java:2957).
BP.REFACE_FRAMES = 60  -- live: 0 = the defect, for an A/B
BP.refaceQ = {}        -- animal -> frames left
-- A carrier we hid is rebuilt when shown even if its flag is already gone (BP.setHidden's note, 2026-11-05:
-- the body that did not come back after 3D -> iso). Knob BP.SHOW_REBUILDS = false -> the old early return.
BP.SHOW_REBUILDS = true

local ISTYPE = {}
for _, t in ipairs(BP.TYPES) do ISTYPE[t] = true end
-- the glow panes (RR_Glow, VIEWPOINT_DESIGN §9) ride this file's lifecycle: spawned with the
-- pieces, swept with them, decoration with them
for _, gp in ipairs((RR.Glow and RR.Glow.PARTS) or {}) do ISTYPE[gp.type] = true end
function BP.isPartType(ty) return ISTYPE[ty] == true end

local defsOk = nil
local function definitionsReady()
    if defsOk ~= nil then return defsOk end
    defsOk = false
    if AnimalDefinitions and AnimalDefinitions.getDef then
        local all = true
        for _, t in ipairs(BP.TYPES) do
            if not AnimalDefinitions.getDef(t) then all = false end
        end
        defsOk = all
    end
    if not defsOk then
        print("[Railroader] RR_BodyPieces: the rr_lbody types are not defined (new model rows need a GAME"
              .. " RESTART) -- the body is drawn whole under a 3D renderer")
    end
    return defsOk
end

-- isCoopHost(): the mod's server half runs in this process -- RR_MPClient's isServerProcess
-- rule (`isServer() == true`). Singleplayer and a dedicated server's client answer false.
local function readIsServer() return isServer() == true end
local function isCoopHost()
    if isServer == nil then return false end
    local ok, v = pcall(readIsServer)
    return ok and v == true
end

-- wanted(rec) -> bool, reason
function BP.wanted(rec)
    if not BP.enabled then return false, "switched off (RR.BodyPieces.enabled)" end
    if not (rec and rec.animal) then return false, "no carrier" end
    if BP._stoodDown then return false, "stood down: " .. BP._stoodDown end
    local V = RR.View
    if not (V and V.caps) then return false, "no RR_View" end
    local c = V.caps()
    if not (c and c.splitBody == true) then return false, "the renderer draws the body whole (splitBody=false)" end
    if isCoopHost() then return false, "co-op host: an animal built here would replicate to every client" end
    if not definitionsReady() then return false, "rr_lbody types not defined (game restart)" end
    return true, "the renderer culls by origin (splitBody=true)"
end

--------------------------------------------------------------------------
-- The carrier's mesh switch. Reads modData once per record and whenever we change it --
-- getModData() on an object that has none CREATES a table, and the carrier always has one.
--------------------------------------------------------------------------
local function resetModel(a) a:resetModelNextFrame() end

-- THE MODEL ON SCREEN WAS BUILT FROM THE FLAG AS IT STOOD THEN, NOT AS IT STANDS NOW (owner, MP testbed
-- 2026-11-05: after 3D -> iso her body did not come back -- once for seconds while driving, once for good on
-- a standing locomotive; the report read `carrier hidden 3 / shown 1`). On a connected client the server
-- re-sends her modData every SAVE_TICKS (0.5 s; RR_ServerTrain.save -> transmitModData) and its table has no
-- `headless`; HL_CHECK puts the flag back only every few frames, and at the ~22 fps of a 3D view that left
-- it missing for half of every half-second. A switch to iso in that window found the flag already gone,
-- read "nothing to do" and left the headless STUB drawn until something else happened to rebuild the model.
-- So a carrier WE hid is cleared and rebuilt when shown, whatever its table says by then (and handed its
-- heading again, REFACE_FRAMES). carrierHidden (the cars) carries the same rule.
function BP.setHidden(rec, on)
    local a = rec and rec.animal
    if not a then return end
    if rec._hlAnimal == a and rec._hlOn == on then return end
    local md
    pcall(function() md = a:getModData() end)
    if not md then return end
    local cur = md[BP.HEADLESS_KEY] == true
    local weHid = (rec._hlAnimal == a and rec._hlOn == true)
    rec._hlAnimal, rec._hlOn = a, on
    if cur == on and not (weHid and not on and BP.SHOW_REBUILDS ~= false) then return end
    if on then md[BP.HEADLESS_KEY] = true else md[BP.HEADLESS_KEY] = nil end
    pcall(resetModel, a)
    if not on and (BP.REFACE_FRAMES or 0) > 0 then BP.refaceQ[a] = BP.REFACE_FRAMES end
    rec._hlFlips = (rec._hlFlips or 0) + 1
    if on then BP.counts.hidden = BP.counts.hidden + 1 else BP.counts.shown = BP.counts.shown + 1 end
    if rec._hlFlips > BP.FLIP_LIMIT then
        BP._stoodDown = "the carrier's headless flag flipped " .. rec._hlFlips
                        .. " times -- something keeps taking it off"
        print("[Railroader] RR_BodyPieces: STOOD DOWN -- " .. BP._stoodDown)
    end
end

-- headlessNow(rec): what the carrier's modData says right now (for the report and the check
-- below), read without writing.
local function headlessNow(rec)
    local v
    pcall(function() v = rec.animal:getModData()[BP.HEADLESS_KEY] end)
    return v == true
end

-- reassert(a): put `headless` back on a carrier we hide, if something (the server's modData)
-- took it off; the model is rebuilt only then
local function readMD(a) return a:getModData() end
local function reassert(a)
    if not a then return end
    local ok, md = pcall(readMD, a)
    if not (ok and md) then return end
    if md[BP.HEADLESS_KEY] == true then return end
    md[BP.HEADLESS_KEY] = true
    pcall(resetModel, a)
    BP.counts.reasserted = BP.counts.reasserted + 1
    BP._reassertTick = BP.tick
end
BP.reassert = reassert

--------------------------------------------------------------------------
-- Spawn / remove
--------------------------------------------------------------------------
local function dropOne(a)
    -- the MODEL before the object (RR_Trucks.sweepOrphans has the chain)
    pcall(function() a:setSceneCulled(true) end)
    pcall(function() a:removeFromWorld() end)
    pcall(function() a:removeFromSquare() end)
    -- no table keeps a dead object (the lean writes' memory, MP_HOLD's note, what it was told)
    if BP._lean then BP._lean[a] = nil end
    if BP.told then BP.told[a] = nil end
    BP.held[a] = nil
end

function BP.onRemove(rec)
    -- the still hold's baseline goes with the pieces (BP.update): a fresh set is posed in full on its
    -- first frame -- shielded, skinned -- whatever its carrier's frame (BP.spawn calls this first)
    if rec then rec._bpHold = nil end
    if not (rec and rec.bodyPieces) then return end
    for _, p in ipairs(rec.bodyPieces) do
        if p.light then BP.glowLight(p, false) end
        if p.animal then dropOne(p.animal); BP.counts.removed = BP.counts.removed + 1 end
    end
    rec.bodyPieces = nil
end

local ALONG = {}
local function sizeOf(a) return a:getAnimalSize() end
local function alongFor(rec)
    local size = 0.7
    if rec.animal then
        local ok, s = pcall(sizeOf, rec.animal)
        if ok and s then size = s end
    end
    return RR.Body.pieceAlong(size, ALONG), RR.Body.pieceLift(size)
end

-- carrierFrame(rec) -> x, y, z, fx, fy: where the body was JUST written, and its facing.
local function readXYZ(a) return a:getX(), a:getY(), a:getZ() end
local function readFwd(a)
    local v = a:getForwardDirection()
    return v:getX(), v:getY()
end
local function carrierFrame(rec)
    local a = rec.animal
    local okP, x, y, z = pcall(readXYZ, a)
    if not okP or not x then return nil end
    local okF, fx, fy = pcall(readFwd, a)
    if not okF or not fx then
        local p = rec.lastPose
        fx, fy = p and p.dirX or 0, p and p.dirY or -1
    end
    local len = math.sqrt(fx * fx + fy * fy)
    if len < 1e-6 then
        local p = rec.lastPose
        fx, fy = p and p.dirX or 0, p and p.dirY or -1
        len = math.sqrt(fx * fx + fy * fy)
        if len < 1e-6 then fx, fy, len = 0, -1, 1 end
    end
    return x, y, z or 0, fx / len, fy / len
end

function BP.spawn(rec)
    BP.onRemove(rec)
    local T = RR.Trucks
    if not (T and T._spawn) then return end
    local cell = getCell and getCell()
    if not cell then return end
    local x, y, z, fx, fy = carrierFrame(rec)
    if not x then return end
    local al = alongFor(rec)
    rec.bodyPieces = {}
    for i, ty in ipairs(BP.TYPES) do
        local a, behavior = T._spawn(cell, x + al[i] * fx, y + al[i] * fy, z, ty)
        if a then
            rec.bodyPieces[#rec.bodyPieces + 1] = { animal = a, behavior = behavior, index = i }
            BP.counts.spawned = BP.counts.spawned + 1
        end
    end
    if #rec.bodyPieces ~= #BP.TYPES then
        print(string.format("[Railroader] RR_BodyPieces: spawned %d of %d pieces -- the body is drawn whole",
              #rec.bodyPieces, #BP.TYPES))
        BP.onRemove(rec)
        return false
    end
    BP.spawnGlow(rec, cell, x, y, z, fx, fy)
    return true
end

--------------------------------------------------------------------------
-- THE GLOW PANES (RR_Glow; VIEWPOINT_DESIGN §9). Extra entries of rec.bodyPieces carrying
-- `glow = <part>` and no `index`. Optional: a type the game has not defined (a game restart
-- owed) costs only the glow, never the body. Spawned DARK (headless) -- update() decides.
--------------------------------------------------------------------------
BP.GLOW_REFACE = 15     -- frames of forced heading writes after a pane's model swap (see setGlowShown)
local glowDefs = {}
local function glowDefined(part)
    local v = glowDefs[part.type]
    if v ~= nil then return v end
    v = AnimalDefinitions ~= nil and AnimalDefinitions.getDef ~= nil
        and AnimalDefinitions.getDef(part.type) ~= nil
    glowDefs[part.type] = v
    if not v then
        print("[Railroader] RR_BodyPieces: glow type " .. part.type .. " is not defined (a GAME RESTART"
              .. " is owed) -- no glow panes")
    end
    return v
end

local function carrierSize(rec)
    local size = 0.7
    if rec.animal then
        local ok, s = pcall(sizeOf, rec.animal)
        if ok and s then size = s end
    end
    return size
end

function BP.spawnGlow(rec, cell, x, y, z, fx, fy)
    local G, T = RR.Glow, RR.Trucks
    if not (G and T and T._spawn and rec.bodyPieces) then return end
    local size = carrierSize(rec)
    for _, part in ipairs(G.partsFor("loco")) do
        if glowDefined(part) then
            local al = G.along(part, size)
            local a, behavior = T._spawn(cell, x + al * fx, y + al * fy, z, part.type)
            if a then
                rec.bodyPieces[#rec.bodyPieces + 1] = { animal = a, behavior = behavior, glow = part }
                BP.counts.glowSpawned = BP.counts.glowSpawned + 1
            end
        end
    end
end

-- skinFor(skin) -> the skin a piece wears in the current view (RR_Glow.pieceSkin)
function BP.skinFor(skin)
    local G, V = RR.Glow, RR.View
    if not (G and G.pieceSkin and V and V.caps) then return skin end
    return G.pieceSkin(skin, V.caps())
end

-- glowShown(rec, part) -> bool: the view wants panes AND the part's own light burns
function BP.glowShown(rec, part)
    local G = RR.Glow
    if not G then return false end
    local V = RR.View
    local c = V and V.caps and V.caps() or nil
    if not G.wanted(c) then return false end
    return G.lit(part, rec.lightState, rec.engine)
end

-- A pane is dark by wearing its headless model (RR_LocoHidden), the carrier's own switch;
-- written only when it changes (a model rebuild), and again for a new object.
local function setGlowShown(p, a, on)
    if p.glowOn == on and p.glowAnimal == a then return end
    local md
    pcall(function() md = a:getModData() end)
    if not md then return end
    if on then md[BP.HEADLESS_KEY] = nil else md[BP.HEADLESS_KEY] = true end
    pcall(resetModel, a)
    p.glowOn, p.glowAnimal = on, a
    -- A MODEL SWAP RESETS THE HEADING (owner, in game 2026-10-31: the panes stood at an angle,
    -- cutting through the cab). resetModelNextFrame releases the AnimationPlayer and the new one
    -- is born at angle 0 a frame LATER, while the trucks' bookkeeping still holds the old write as
    -- landed. So the heading is written again on every frame for GLOW_REFACE frames after a swap.
    p.glowReface = BP.GLOW_REFACE
    if on then BP.counts.glowOn = BP.counts.glowOn + 1 else BP.counts.glowOff = BP.counts.glowOff + 1 end
end

--------------------------------------------------------------------------
-- glowLight(p, on, x, y, z): a part that carries its OWN light (RR_Glow `light`: the lenses, the
-- caboose) keeps one small IsoLightSource in its ORIGIN's cell while it is shown -- the cell the
-- renderer reads its light from. z is the CARRIER's (the pane itself stands pieceLift higher, and a
-- light on that level hangs in the air -- measured 2026-10-31). RR_LightsRender's two rules: a light
-- moves by removeLamppost + a NEW object (the engine cannot take back one it removed), and only when
-- its cell changes.
--------------------------------------------------------------------------
BP.counts.lightsMade, BP.counts.lightsGone = 0, 0
--------------------------------------------------------------------------
-- A PIECE READS ITS LIGHT FROM ITS CARRIER'S CELL (owner, 2026-10-31: the caboose's windows glowed
-- like the cab's until he walked into the cabin and out -- then dim for good, the cabin dark too).
-- The lift puts a piece's animal pieceLift levels above its carrier (2.1 levels at size 0.7), so the
-- ENGINE gives it the highest EXISTING square under that height -- level 0 over open rails, but
-- level 1 the moment a square exists there, and our cabin ROOF creates one (createNewGridSquare,
-- kept after the roof is lifted), as does any shed or building she stands under. The renderer
-- lights a model from getCurrentSquare() (ModelCapture.capture -> OwnedLight.modelLightAt), so the
-- pane read the empty level-1 cell (0.18) instead of its lamp's (1.00): measured with cellFacts,
-- origin (11637,9853,0) before, (11637,9853,1) after. Fixed as RR_SightWallClient's light fix is:
-- IsoMovingObject.setCurrent is a bare field write, so after each pose every piece is handed the
-- square under ITS OWN x, y on the CARRIER's level; the engine re-derives it from the position on its
-- next update and we write it again. A piece is a clip-less animal that never moves on its own, so
-- nothing else of the engine's reads that field to any effect.
-- ITS OWN x, y -- NOT the carrier's square (owner, 2026-10-31, the first cut): handed the carrier's,
-- all four of her pieces and the cab pane read the body CENTRE's cell, where the lens and the number
-- boards keep their own radius-1 lights -- the whole carbody glew while the boards were lit, and the
-- cab pane read the boards' light instead of the dome's.
--------------------------------------------------------------------------
BP.CELL_PIN = true           -- live: false = the engine's square (the dim pane, for an A/B)
BP.counts.cellPins = 0
local function curSquare(a) return a:getCurrentSquare() end
local function setCur(a, sq) a:setCurrent(sq) end
-- carrierLevel(a) -> the level of the square the carrier stands on; nil with the knob off or while
-- the carrier has no square (nothing is handed on then)
local function sqLevel(sq) return sq:getZ() end
local function carrierLevel(a)
    if not (BP.CELL_PIN and a) then return nil end
    local ok, sq = pcall(curSquare, a)
    if not (ok and sq) then return nil end
    local okZ, lz = pcall(sqLevel, sq)
    if okZ then return lz end
    return nil
end
local function gridSquare(cell, x, y, z) return cell:getGridSquare(x, y, z) end
local function pinCell(q, lvl, x, y)
    if not (lvl and x) then return end
    local cell = getCell and getCell()
    if not cell then return end
    local ok, sq = pcall(gridSquare, cell, math.floor(x), math.floor(y), lvl)
    if ok and sq and pcall(setCur, q, sq) then BP.counts.cellPins = BP.counts.cellPins + 1 end
end
-- Shared with RR_Trucks (2026-11-02): her cab parts stand pieceLift above her too (their meshes are lowered
-- like a piece's, for the same relief), so they are held from falling and read their light here the same way.
BP.carrierLevel = carrierLevel
-- note(a, x, y, z): remember the lifted write for MP_HOLD (only in a connected client's process)
local function note(a, x, y, z, lvl)
    if not (BP.MP_HOLD and RR.MPClient) then return end
    local h = BP.held[a]
    if not h then h = {}; BP.held[a] = h end
    h.x, h.y, h.z, h.lvl, h.t = x, y, z, lvl, BP.tick or 0
end
BP.note = note
-- THE CAB'S MODELS READ THEIR LIGHT FROM THE DOME'S OWN CELL (owner, 2026-11-03: the dome flickered in
-- 3D while she moved). Her cab inside, doors, seat and the cab glow pane each stand a tile or so from the
-- seat, so on the move their cells crossed tile lines at other instants than the lamp's and the one light
-- value each was drawn with stepped between the lamp's own cell and a falloff step. While the dome burns
-- they are handed the cell it burns in (RR_LightsRender.domeCell) -- the full lamp, whatever the motion.
-- Knob BP.DOME_CELL = false (each its own cell, for an A/B).
BP.DOME_CELL = true
BP.counts.domePins = 0
function BP.domeCell(rec)
    local LR = RR.LightsRender
    if not (BP.DOME_CELL and rec and LR and LR.domeCell) then return nil end
    return LR.domeCell(rec)
end
-- pinLight(a, lvl, x, y, dx, dy, dz): pin the model's cell -- the dome's when dx is given, else its own
-- (after note(), so MP_HOLD's re-pin keeps the same cell; on a connected client only the note -- the
-- tick pins, renderSkip above)
function BP.pinLight(a, lvl, x, y, dx, dy, dz)
    local h = BP.held[a]
    local skip = renderSkip()
    if dx then
        if not skip then pinCell(a, dz, dx, dy) end
        BP.counts.domePins = BP.counts.domePins + 1
        if h then h.px, h.py, h.pl = dx, dy, dz end
    else
        if not skip then pinCell(a, lvl, x, y) end
        if h then h.px = nil end
    end
end
local function readZ(a) return a:getZ() end
local function climbOn(a) a:setbClimbing(true) end
function BP.holdLifted(a, lvl, x, y)
    if not a then return end
    if not renderSkip() then
        pcall(climbOn, a)
        pinCell(a, lvl, x, y)
    end
    local ok, z = pcall(readZ, a)
    if ok and z then note(a, x, y, z, lvl) end
end
local function newLamp(x, y, z, r, g, b, rad) return IsoLightSource.new(x, y, z, r, g, b, rad) end
local function addLamp(cell, ls) cell:addLamppost(ls) end
local function removeLamp(cell, ls) cell:removeLamppost(ls) end
-- MAKE BEFORE BREAK (owner, 2026-11-04: on the move at night the number boards flickered when seen
-- from outside -- the light "jumping in steps"). The lamp used to be moved the tick the pane crossed a
-- tile: the old one removed, a new one added, and the pane handed its NEW cell at once. But a light is
-- only computed on the native lighting's next pass (15 Hz, a global relight after every add/remove --
-- see RR_LightsRender's header), so for a frame or more the pane read a cell with no light yet: a dark
-- blink at every tile line, several a second at speed. Now a new lamp is added and the OLD one kept;
-- the pane reads the cell of the newest lamp that has burnt GLOW_SETTLE_MS (p.light / p.lx..lz = that
-- lamp), and only lamps older than it are removed. At line speed the read cell trails the pane by a few
-- tiles -- invisible on a self-lit pane -- and the number of adds/removes per tile is unchanged.
-- Knob BP.GLOW_SETTLE_MS = 0 (the old one-lamp move, for an A/B).
BP.GLOW_SETTLE_MS = 200
BP.GLOW_LAMPS_MAX = 8
local function nowMs()
    if getTimestampMs then
        local ok, t = pcall(getTimestampMs)
        if ok and t then return t end
    end
    return 0
end
local function dropLamp(cell, l)
    pcall(removeLamp, cell, l.ls)
    BP.counts.lightsGone = BP.counts.lightsGone + 1
end
function BP.glowLight(p, on, x, y, z)
    local part = p and p.glow
    if not (part and part.light) then return end
    local cell = getCell and getCell()
    if not cell then return end
    local lamps = p.lamps
    if not on then
        if lamps then
            for i = 1, #lamps do dropLamp(cell, lamps[i]) end
        end
        p.lamps, p.light = nil, nil
        return
    end
    if not lamps then lamps = {}; p.lamps = lamps end
    local tx, ty, tz = math.floor(x), math.floor(y), math.floor(z or 0)
    local now = nowMs()
    local newest = lamps[#lamps]
    if not (newest and newest.x == tx and newest.y == ty and newest.z == tz) then
        local r, g, b = RR.Glow.lightRGB(part)
        local okN, ls = pcall(newLamp, tx, ty, tz, r, g, b, RR.Glow.LIGHT_RADIUS or 1)
        if okN and ls and pcall(addLamp, cell, ls) then
            -- the very first lamp has nothing to wait behind: it is read at once
            lamps[#lamps + 1] = { ls = ls, x = tx, y = ty, z = tz, t = (#lamps == 0) and -1e12 or now }
            BP.counts.lightsMade = BP.counts.lightsMade + 1
        end
    end
    if #lamps == 0 then p.light = nil; return end
    -- the settled lamp = the newest one that has burnt long enough (GLOW_SETTLE_MS 0 = the newest)
    local settle = BP.GLOW_SETTLE_MS or 0
    local s = 1
    for i = #lamps, 1, -1 do
        if now - lamps[i].t >= settle then s = i; break end
    end
    -- never more than GLOW_LAMPS_MAX in flight: a stalled clock must not pile lamps up
    local maxN = BP.GLOW_LAMPS_MAX or 8
    if #lamps - s + 1 > maxN then s = #lamps - maxN + 1 end
    if s > 1 then
        local keep = {}
        for i = 1, #lamps do
            if i < s then dropLamp(cell, lamps[i]) else keep[#keep + 1] = lamps[i] end
        end
        lamps = keep
        p.lamps = keep
    end
    local l = lamps[1]
    p.light, p.lx, p.ly, p.lz = l.ls, l.x, l.y, l.z
end
-- pinGlowCell(a, p, lvl, x, y, noPin): a pane with its own lamp reads the SETTLED lamp's cell (above);
-- one with none (the cab pane is handled by the caller) reads its own. noPin: only MP_HOLD's note is
-- set (a connected client's render pass -- the tick pins, renderSkip above).
BP.counts.glowPins = 0
local function pinGlowCell(a, p, lvl, x, y, noPin)
    if not lvl then return end   -- CELL_PIN off / the carrier has no square: nothing handed on
    local h = BP.held[a]
    if p.light and p.lx and (BP.GLOW_SETTLE_MS or 0) > 0 then
        if not noPin then pinCell(a, lvl, p.lx + 0.5, p.ly + 0.5) end
        BP.counts.glowPins = BP.counts.glowPins + 1
        if h then h.px, h.py, h.pl = p.lx + 0.5, p.ly + 0.5, lvl end
    else
        if not noPin then pinCell(a, lvl, x, y) end
        if h then h.px = nil end
    end
end
BP.pinGlowCell = pinGlowCell

--------------------------------------------------------------------------
-- update(rec): called after the carrier has been posed this frame.
--------------------------------------------------------------------------
-- the position in ONE engine call where the engine takes it (RR_Cars.writePos, 2026-11-05: setPosition,
-- asked of the engine once a session); the three calls without RR_Cars
local function writeXYZ(a, x, y, z)
    local C = RR.Cars
    if C and C.writePos then return C.writePos(a, x, y, z) end
    a:setX(x); a:setY(y); a:setZ(z)
end
-- A piece stands Body.pieceLift levels above its carrier (the relief note in RR_Body), i.e.
-- in mid-air. `climbing` is the engine's own "do not fall" (IsoGameCharacter.shouldBeFalling)
-- and it also keeps IsoRoofFixer off it; a piece has no animation to be changed by it.
local function noFall(a) a:setbClimbing(true) end
BP.LIFT = true    -- false only for an A/B: the meshes are LOWERED, so off draws them sunk
local function setFace(a, dx, dy) a:setTargetAndCurrentDirection(dx, dy) end
local function alphaAll(a)
    a:setAlphaAndTarget(0, 1.0)
    a:setAlphaAndTarget(1, 1.0)
    a:setAlphaAndTarget(2, 1.0)
    a:setAlphaAndTarget(3, 1.0)
end
-- setBlockMovement(true) does NOT zero BaseAnimalBehavior.blockedFor (only false does), and wanderIdle
-- releases the block once that count passes 8000 -- GameTime.getMultiplier() adds 0.8 * 60 a second at
-- 1x whatever the frame rate, so ~2.8 min, faster under fast-forward or asleep -- and lets the animal's AI path it
-- for the rest of that call, turning it (singleplayer: a connected client never runs the behaviour,
-- IsoAnimal.updateInternal, and a co-op host builds no pieces). The owner's SP session of 2026-11-05 12:17 caught it: five
-- pieces at random angles in one frame (92, 46, 19, 156, 38 deg off), 6.8 min in. So the count is
-- zeroed on every block. Knob BP.BLOCK_RESET = false -> the old single call.
BP.BLOCK_RESET = true
local function blockMoveOn(b)
    if BP.BLOCK_RESET ~= false then b:setBlockMovement(false) end
    b:setBlockMovement(true)
end
local function shieldOff(a) a:setShootable(false) end
--------------------------------------------------------------------------
-- LEAN PIECE WRITES (2026-11-05, the MP run under Viewpoint the same day: `render/cars draw` 14 ms a
-- frame for a train with cars on the move against 4.5 in iso -- the pieces' share -- at ~13 engine calls
-- a piece on every full pose). Four of those writes hold a STATE that nothing changes between ours, or
-- that the renderer asking for pieces does not read:
--   * the alpha -- Viewpoint writes 1.0 into its own capture (Characters.fresh) and culls by its own
--     rule (ModelCull, in place of IsoWorld.sceneCullAnimals), and a piece exists only under such a
--     renderer (caps.splitBody);
--   * blockMovement -- undone by the engine only after 8 s of wandering (BaseAnimalBehavior.wanderIdle);
--   * the shield (setShootable) -- a plain field;
--   * the no-fall flag (climbing) -- cleared by the engine only in its rope states (ClimbSheetRopeState,
--     ClimbDownSheetRopeState, fallFromRope; read in the decompile 2026-11-05).
-- They are written on a piece's FIRST pose (a new object is a new key: defect (N)'s window never opens)
-- and again on its carrier's slow tick -- every SLOW_EVERY of the carrier's frames, posed or held, so the
-- cadence is the same standing or rolling (counting full poses alone would be 30 x 15 frames on a
-- standing train, 7.5 s against blockMovement's 8). Below ~4 fps 30 frames pass 8 s; a piece the engine
-- turns then is turned back by the facing heartbeat (RR_Trucks.FACING_CHECK_FRAMES). The position, the
-- facing rule, the glow and the cell pin stay per frame, and so does the skin (a change is drawn at once).
-- Knob BP.LEAN = false -> the old writes: no-fall every frame, the other three on every full pose.
--------------------------------------------------------------------------
BP.LEAN = true
BP.SLOW_EVERY = 30
BP._lean = {}          -- piece animal -> true once its four have been written (dropOne forgets it)
BP.counts.slowSets, BP.counts.leanSkips = 0, 0
-- slowTick(holder, key) -> this frame is the holder's slow tick (a count of the holder's own frames,
-- kept in holder[key]; never a shared count -- RR_Cars' lesson the same day: two records drawn a frame
-- and one count of both, and only the second ever saw a multiple of 30)
local function slowTick(holder, key)
    local n = (holder[key] or 0) + 1
    if n >= math.max(1, BP.SLOW_EVERY or 30) then n = 0 end
    holder[key] = n
    return n == 0
end
local function slowSet(p, q)
    pcall(noFall, q)
    pcall(alphaAll, q)
    if p.behavior then pcall(blockMoveOn, p.behavior) end
    pcall(shieldOff, q)
    BP._lean[q] = true
    BP.counts.slowSets = BP.counts.slowSets + 1
end
-- writeState(p, q, held, slow, skipR): a piece's four state writes for this frame (above). held: a still
-- frame (the old rule wrote the alpha, blockMovement and the shield only on a full pose); skipR: a
-- connected client's render pass, whose no-fall the tick writes (renderSkip).
-- AND IN SINGLEPLAYER THE BLOCK IS HELD EVERY FRAME (owner's SP run 2026-11-05 22:28: her pieces turned to
-- random angles, state AnimalFollowWallState / AnimalWalkState, the player 1.7-3.3 tiles off). The animal AI
-- runs in singleplayer (IsoAnimal.updateInternal), reacts to a man walking by, and only setBlockMovement's
-- stopAllMovementNow stops it -- so a block every SLOW_EVERY frames left it 29 frames to walk and turn a
-- piece. A connected client runs no AI: the lean cadence stays there. Knob BP.SP_BLOCK_EVERY_FRAME.
BP.SP_BLOCK_EVERY_FRAME = true
local function blockHold(b) b:setBlockMovement(true) end
local function writeState(p, q, held, slow, skipR)
    if BP.LEAN then
        if slow or BP._lean[q] == nil then slowSet(p, q)
        else
            BP.counts.leanSkips = BP.counts.leanSkips + 1
            if p.behavior and RR.MPClient == nil and BP.SP_BLOCK_EVERY_FRAME ~= false then
                pcall(blockHold, p.behavior)
            end
        end
        return
    end
    if not skipR then pcall(noFall, q) end
    if not held then
        pcall(alphaAll, q)
        if p.behavior then pcall(blockMoveOn, p.behavior) end
        pcall(shieldOff, q)
    end
end

--------------------------------------------------------------------------
-- ON A CONNECTED CLIENT THE TICK PUTS BACK A MOVING PIECE WHOSE MODEL LOST ITS HEADING (owner, MP testbed
-- 2026-11-05, after faceWrite's 2b: "part of her body still turns perpendicular for a moment, regularly,
-- while she moves"). Every heartbeat fix logged in eleven MP sessions under Viewpoint reads EXACTLY 90.00
-- deg off a north-south track and 180.00 off an east-west one: the model's angle was set back to 0 rad
-- (east) -- usually the whole set of one carrier at once -- while the direction we wrote was still the
-- train's. The lean rule (faceWrite: a change, a new object, a lost write, the 30-frame heartbeat) left
-- such a piece across her until the heartbeat, 1.5-4 s at a 3D view's frame rate. MP_HOLD's tick -- the
-- last word before the draw; the render pass that poses the pieces runs after it -- now reads each moving
-- piece's model and tells it again when it is off (FACE_TICK). That read REPLACES faceWrite's per-frame
-- (2b) call on a moving piece (strictly stronger: it reads the angle, not the player's presence), so the
-- fix costs about nothing per frame (the owner asked; ~1 engine call a moving piece a tick, as 2b was).
-- Singleplayer has no such tick and has not shown this; its own cause (the animal AI waking: BLOCK_RESET,
-- below) is fixed at the source. FACE_ON_MOVE = true tells a moving piece its heading every frame instead
-- (one write a piece a frame -- the trucks' rule on the rails), off by default for that cost.
-- WHAT SETS THE ANGLE TO 0 IS NOT ESTABLISHED. Read in the decompile and the live jar and ruled out: a
-- cull (ModelManager.Add hands the re-made model the character's own direction), a rebuild of the
-- piece's model (Reset keeps its AnimationPlayer; getAnimationPlayer re-makes one only when the body
-- model changes, and a piece's never does), the animal AI (IsoAnimal.updateInternal skips
-- behavior.update on a client), updateRemotePlayer's direction write (it needs the network target
-- within 0.2 tiles; a piece we built has (0,0)). FACE_WATCH records each reset with the facts that tell
-- what is left apart: the player object kept or re-made, the direction vector ours or not, seen at the
-- tick or in the render pass, the carrier's own player re-made, a flag re-assert. Its render-pass look is
-- HER pieces only (a handful of reads a frame); the tick's covers every moving piece. The counts are in
-- RR.BodyPieces.report(), the first ones in the console. A diagnostic: off once the cause is named.
-- Knobs FACE_TICK / FACE_ON_MOVE / FACE_WATCH: each its own A/B.
--------------------------------------------------------------------------
BP.FACE_ON_MOVE   = false
BP.FACE_TICK      = true
BP.FACE_TICK_TOL  = 2.0     -- deg off what it was told before the tick tells it again
BP.FACE_WATCH     = true
BP.FACE_WATCH_LOG = 40      -- resets said in full; after that every 100th
BP.told = {}                -- piece animal -> what it was last told: { dx, dy, n, mv, ap, who, car }
BP.faceCounts = { told = 0, tickFixed = 0, renderSeen = 0, apNew = 0, fwdMoved = 0, events = 0 }
local function faceAnimDeg(a) return a:getAnimAngle() end
local function faceDirDeg(a) return a:getDirectionAngle() end
local function faceAP(a) return a:getAnimationPlayer() end
local function faceType(a) return a:getAnimalType() end
local function faceActive(a) return a:hasActiveModel() end
local function faceCulled(a) return a:isSceneCulled() end
local function faceState(a) return a:getCurrentStateName() end
local function faceTurning(a) return a:isTurning() end
-- faceOff(a, dx, dy) -> degrees the MODEL is from (dx, dy), and the model's angle; nil when unread
local function faceOff(a, dx, dy)
    local ok, deg = pcall(faceAnimDeg, a)
    if not (ok and deg and RR.Body and RR.Body.facingOffDeg) then return nil, nil end
    return RR.Body.facingOffDeg(deg, dx, dy), deg
end
-- faceEvent(where, a, t, deg, off): one reset -- counted, and (the first FACE_WATCH_LOG) said with its facts
local function faceEvent(where, a, t, deg, off)
    local c = BP.faceCounts
    c.events = c.events + 1
    if where == "render" then c.renderSeen = c.renderSeen + 1 end
    local okP, ap = pcall(faceAP, a)
    local apSame = okP and ap ~= nil and t.ap ~= nil and ap == t.ap
    if not apSame then c.apNew = c.apNew + 1 end
    local okD, fdeg = pcall(faceDirDeg, a)
    local fOff = (okD and fdeg and RR.Body.facingOffDeg) and RR.Body.facingOffDeg(fdeg, t.dx, t.dy) or nil
    local tol = BP.FACE_TICK_TOL or 2.0
    if fOff and fOff > tol then c.fwdMoved = c.fwdMoved + 1 end
    if not BP.FACE_WATCH then return end
    local n = c.events
    -- every 100th after the first ones (no `%`: Kahlua truncates it, and the suite keeps this file free of it)
    if n > (BP.FACE_WATCH_LOG or 40) and math.floor(n / 100) * 100 ~= n then return end
    local _, ty = pcall(faceType, a)
    local okA, act = pcall(faceActive, a)
    local okC, cul = pcall(faceCulled, a)
    local okS, st = pcall(faceState, a)
    local okT, tu = pcall(faceTurning, a)
    local tick = BP.tick or 0
    local dist
    local p0 = getSpecificPlayer and getSpecificPlayer(0)
    if p0 then
        local okX, px, py = pcall(readXYZ, p0)
        local okQ, qx, qy = pcall(readXYZ, a)
        if okX and okQ and px and qx then dist = math.sqrt((px - qx) ^ 2 + (py - qy) ^ 2) end
    end
    local car = t.car
    print(string.format("[Railroader] RR_BodyPieces: a piece's model lost its heading (#%d, seen %s): %s of %s"
        .. " -- model %.1f deg, told (%.2f, %.2f), off %.1f; its direction vector %s; animation player %s;"
        .. " told %d tick(s) ago; active model=%s culled=%s state=%s turning=%s; the carrier's player re-made %s;"
        .. " a carrier flag put back %s; %s",
        n, where == "tick" and "at the tick (it went in the engine's update)" or "in the render pass (it went after the tick)",
        tostring(ty), tostring(t.who or "?"), deg or -1, t.dx or 0, t.dy or 0, off or -1,
        fOff and (fOff > tol and string.format("MOVED too (%.1f deg off ours)", fOff) or "still ours") or "unread",
        apSame and "the SAME object" or "RE-MADE (a different object)",
        tick - (t.n or tick),
        okA and tostring(act) or "?", okC and tostring(cul) or "?", okS and tostring(st) or "?", okT and tostring(tu) or "?",
        (car and car._faceApTick) and string.format("%d tick(s) ago", tick - car._faceApTick) or "not since watched",
        BP._reassertTick and string.format("%d tick(s) ago", tick - BP._reassertTick) or "never",
        dist and string.format("%.1f tiles from you", dist) or "distance unread"))
end
-- watchCarrier(holder, a): note the tick the carrier's own AnimationPlayer was re-made (FACE_WATCH's fact)
local function watchCarrier(holder, a)
    if not (BP.FACE_WATCH and holder and a) then return end
    local ok, ap = pcall(faceAP, a)
    if not ok then return end
    if holder._faceAp ~= nil and ap ~= holder._faceAp then holder._faceApTick = BP.tick or 0 end
    holder._faceAp = ap
end
-- tickCovers(): this process runs MP_HOLD's tick, and the tick reads a moving piece's model (FACE_TICK)
local function tickCovers() return BP.FACE_TICK and BP.MP_HOLD and RR.MPClient ~= nil end
-- tellFace(p, a, fx, fy, every, who, car, T, watchHere): the piece's heading, told by the lean rule; every:
-- the carrier moved this frame -- the tick then checks the model (or, FACE_ON_MOVE, it is told every frame);
-- what it was told is kept for the tick's check and the watch. who: what the console calls its carrier;
-- car: the holder watchCarrier keeps for that carrier; watchHere: the render-pass look (her pieces).
local function tellFace(p, a, fx, fy, every, who, car, T, watchHere)
    local t = BP.told[a]
    if watchHere and t and t.dx and BP.FACE_WATCH then
        local off, deg = faceOff(a, t.dx, t.dy)
        if off and off > (BP.FACE_TICK_TOL or 2.0) and t.flagged ~= true then
            faceEvent("render", a, t, deg, off)
            t.flagged = true
        end
    end
    local reface = p.glowReface ~= nil and p.glowReface > 0
    if reface then p.glowReface = p.glowReface - 1 end
    local covered = every and tickCovers()
    local write = reface or (every and BP.FACE_ON_MOVE == true and not covered)
        or (not T._faceWrite) or T._faceWrite(p, a, fx, fy, covered)
    if not write then
        if t and every then t.mv = BP.tick or 0 end
        return
    end
    pcall(setFace, a, fx, fy)
    if T._faceDone then T._faceDone(p, a, fx, fy) end
    if not t then t = {}; BP.told[a] = t end
    t.dx, t.dy, t.n, t.who, t.car, t.flagged = fx, fy, BP.tick or 0, who, car, nil
    if every then t.mv = BP.tick or 0 end
    if BP.FACE_WATCH then
        local okP, ap = pcall(faceAP, a)
        t.ap = okP and ap or nil
    end
    BP.faceCounts.told = BP.faceCounts.told + 1
end
-- tickFace(a): MP_HOLD's half -- a piece told while its carrier moved, whose model has turned off what
-- it was told since the render pass, is told again before the draw
local function tickFace(a)
    if not BP.FACE_TICK then return end
    local t = BP.told[a]
    if not (t and t.dx and t.mv) then return end
    if (BP.tick or 0) - t.mv > 2 then return end
    local off, deg = faceOff(a, t.dx, t.dy)
    if not (off and off > (BP.FACE_TICK_TOL or 2.0)) then return end
    if t.flagged ~= true then faceEvent("tick", a, t, deg, off) end
    pcall(setFace, a, t.dx, t.dy)
    t.flagged = nil
    BP.faceCounts.tickFixed = BP.faceCounts.tickFixed + 1
    if BP.FACE_WATCH then
        local okP, ap = pcall(faceAP, a)
        t.ap = okP and ap or nil
    end
end
-- inWorld(a) -> true / false / nil (unknown). NOT getCurrentSquare(): pinCell writes `current` every
-- tick, so a piece whose chunk unloaded (IsoChunk.removeFromWorld: off the cell's list, off its
-- square's moving list, current nulled) was handed a square again the very next tick and read as
-- present for ever -- a car's end piece gone for the session (owner, 2026-11-02, under Viewpoint).
-- The engine keeps a live character on the moving list of the square IT derives from the position
-- (postupdate -> setMovingSquare): the column under its own x, y, at some level up to its z (a
-- piece stands the relief lift above the rails). So: in that list on any level of the column, or
-- in the list of its current square, = in the world; in none of them = gone.
-- THE ENGINE'S OWN RECORD COMES FIRST (MP testbed 2026-11-05: her pieces were rebuilt every 60 frames on
-- the move under Viewpoint, and one run's report read a car's pieces "rebuilt 964" -- silently, every
-- rebuild a despawn and a spawn of the whole set). On a connected client MP_HOLD writes a piece's position
-- and pins its `current` from the TICK, after the engine's update, and this test runs in the render pass
-- after that -- while the moving list the engine put the piece on (postupdate -> setMovingSquare,
-- IsoMovingObject.java:972-974) is the one under where it stood BEFORE our write, a frame of travel behind.
-- On a frame the piece crossed a tile, neither its pinned `current` nor the column under its new position
-- lists it, and at 15-25 fps and line speed nearly every frame is such a frame. getMovingSquare() IS the
-- square postupdate put it on; a chunk unload clears that square's list and drops its chunk
-- (IsoChunk.removeFromWorld: mov.clear(), sq.chunk = null) and removeFromSquare nulls the field -- so "on
-- its own moving square's list, and that square still has a chunk" is in the world exactly. Singleplayer
-- never met it: there the test runs before the pin, on the engine's own `current`.
-- Knob BP.OWN_SQUARE = false (the column test alone -- the false rebuilds, for an A/B).
BP.OWN_SQUARE = true
local function movesOn(sq, a) return sq:getMovingObjects():contains(a) end
local function movingSqOf(a) return a:getMovingSquare() end
local function sqChunk(sq) return sq:getChunk() end
local function inWorld(a)
    if BP.OWN_SQUARE then
        local okS, ms = pcall(movingSqOf, a)
        if okS and ms then
            local okM, there = pcall(movesOn, ms, a)
            if okM and there then
                local okK, ch = pcall(sqChunk, ms)
                if okK and ch ~= nil then return true end
            end
        end
    end
    local okC, cur = pcall(curSquare, a)
    if okC and cur then
        local okM, there = pcall(movesOn, cur, a)
        if not okM then return nil end
        if there then return true end
    end
    local cell = getCell and getCell()
    if not (cell and cell.getGridSquare) then return nil end
    local okP, x, y, z = pcall(function() return a:getX(), a:getY(), a:getZ() end)
    if not (okP and x) then return nil end
    local gx, gy, top = math.floor(x), math.floor(y), math.floor(z or 0)
    for L = 0, math.max(0, top) do
        local okG, sq = pcall(gridSquare, cell, gx, gy, L)
        if okG and sq then
            local okM, there = pcall(movesOn, sq, a)
            if okM and there then return true end
        end
    end
    return false
end
BP.inWorld = inWorld
local function bindSkin(a, name)
    local vis = a:getAnimalVisual()
    vis:setSkinTextureName(name)
    a:resetModelNextFrame()
end

function BP.update(rec)
    if not rec then return end
    local on = BP.wanted(rec)
    if not on then
        if rec.bodyPieces then BP.onRemove(rec) end
        -- a carrier we hid, or one loaded from a save made under 3D, is shown again
        if rec.animal and (rec._hlOn or (rec._hlAnimal ~= rec.animal and headlessNow(rec))) then
            BP.setHidden(rec, false)
        elseif rec.animal then
            rec._hlAnimal, rec._hlOn = rec.animal, false
        end
        return
    end
    if not rec.bodyPieces and BP.spawn(rec) == false then return end
    if not rec.bodyPieces then return end
    BP.setHidden(rec, true)
    if BP.HL_CHECK and BP.HL_CHECK > 0 then
        rec._hlChk = (rec._hlChk or 0) + 1
        if rec._hlChk >= BP.HL_CHECK then rec._hlChk = 0; reassert(rec.animal) end
    end

    local x, y, z, fx, fy = carrierFrame(rec)
    if not x then return end
    watchCarrier(rec, rec.animal)
    local al, lift = alongFor(rec)
    local cz = z
    if BP.LIFT then z = z + lift end
    local T = RR.Trucks
    local writeBody = RR.MPClient and RR.MPClient.writeBody
    local check = false
    rec._bpTick = (rec._bpTick or 0) + 1
    if rec._bpTick >= BP.LOST_EVERY then rec._bpTick = 0; check = true end
    local lost = false
    local size = carrierSize(rec)
    local lvl = carrierLevel(rec.animal)
    -- A STILL CARRIER (2026-11-04, the per-frame toll; `render/body pieces` 0.3-0.4 ms of every MP frame
    -- under Viewpoint): her frame, size, skin and piece set exactly what the last full pose was made from.
    -- Only the per-frame half is kept (the POSITION, facing, the glow panes, the lost-piece check, MP_HOLD's
    -- note, the cell pin); the skin comes with a full pose every BP.HOLD_FULL_EVERY frames, and the no-fall
    -- flag, alpha, blockMovement and the shield on her slow tick, held or not (LEAN, above).
    -- THE POSITION IS PER-FRAME, AND THE FIRST CUT OF THIS HOLD SAID IT WAS NOT (owner, singleplayer under
    -- Viewpoint 2026-11-05: "after a stop parts of the locomotive sank halfway into the ground, and those
    -- parts flicker"). A piece stands pieceLift (2.1) levels above the rails, and the ENGINE's own
    -- postupdate (IsoMovingObject.java:972-973 -> snapZToCurrentSquare :994-997) caps every character's z
    -- at its current square's level + 0.99999 on every update -- the highest EXISTING square under it,
    -- level 0 over open rails. Our write, after that update and before the draw, is what holds the lift:
    -- a held frame that skipped it let the engine pull the piece down to z 1 (1.1 levels, ~2.8 m) on
    -- fourteen frames of fifteen, and the full pose put it back on the fifteenth -- the sink and the
    -- flicker. Where a level-1 or level-2 square exists (our room roof R at z+1, its rain cover B at z+2,
    -- both kept after the roof is lifted) the cap sits higher, which is why some pieces stayed up. On a
    -- connected client MP_HOLD re-writes the position from the tick (the last word before the draw), so
    -- the render pass skips it there -- on a held frame always, on a full pose too unless MP_RENDER_SKIP is off.
    local tickHold = BP.MP_HOLD and RR.MPClient ~= nil
    local skipR = renderSkip()
    local slow = slowTick(rec, "_bpSlowN")
    local hs = rec._bpHold
    local held = BP.STILL_HOLD and hs ~= nil and hs.x == x and hs.y == y and hs.z == z
        and hs.fx == fx and hs.fy == fy and hs.size == size and hs.skin == rec.skin and hs.lift == BP.LIFT
        and hs.n == #rec.bodyPieces and hs.lvl == lvl and hs.age < (BP.HOLD_FULL_EVERY or 15)
    if held then
        hs.age = hs.age + 1
        BP.counts.herHeld = (BP.counts.herHeld or 0) + 1
    else
        hs = hs or {}
        rec._bpHold = hs
        hs.x, hs.y, hs.z, hs.fx, hs.fy, hs.size, hs.skin = x, y, z, fx, fy, size, rec.skin
        hs.lift, hs.n, hs.lvl, hs.age = BP.LIFT, #rec.bodyPieces, lvl, 0
    end
    for i, p in ipairs(rec.bodyPieces) do
        local a = p.animal
        if a then
            local along = p.glow and RR.Glow.along(p.glow, size) or al[p.index or i]
            local px, py = x + along * fx, y + along * fy
            if not (skipR or (held and tickHold)) then
                if writeBody then writeBody(a, px, py, z) else pcall(writeXYZ, a, px, py, z) end
            end
            -- every frame while she moves (FACE_ON_MOVE); standing, the trucks' facing bookkeeping: write
            -- when it changed, when the object is new, when the last write did not land, and on the
            -- heartbeat when the model disagrees; and a glow pane on every frame for a while after its
            -- model was swapped (setGlowShown)
            tellFace(p, a, fx, fy, not held, "her", rec, T, true)
            writeState(p, a, held, slow, skipR)
            -- the lamps, the number boards and the lit cab windows are SKINS of the one atlas
            -- (RR_LightsRender); every piece wears whatever the carrier was last given -- but a
            -- glow pane wears its own flat colour and is shown or hidden instead
            if p.glow then
                setGlowShown(p, a, BP.glowShown(rec, p.glow))
                BP.glowLight(p, p.glowOn, px, py, cz)
            elseif not held then
                -- a lit skin's magenta key is PAINT where our shader does not run (purple
                -- windows): RR_Glow.pieceSkin hands the plain twin there
                local want = BP.skinFor(rec.skin)
                if want and p.skin ~= want then
                    if pcall(bindSkin, a, want) then p.skin = want end
                end
            end
            if check then
                local there = inWorld(a)
                if there == false then
                    p.lostChecks = (p.lostChecks or 0) + 1
                    if p.lostChecks >= BP.LOST_CHECKS then lost = true end
                else
                    p.lostChecks = 0
                end
            end
            note(a, px, py, z, lvl)
            if p.glow and p.glow.key == "cab" then
                local dx, dy, dz = BP.domeCell(rec)
                BP.pinLight(a, lvl, px, py, dx, dy, dz)
            elseif p.glow then
                pinGlowCell(a, p, lvl, px, py, skipR)
            elseif not skipR then
                pinCell(a, lvl, px, py)
            end
        end
    end
    if lost then
        BP.counts.rebuilt = BP.counts.rebuilt + 1
        print("[Railroader] RR_BodyPieces: a piece lost its square -- rebuilding the set (#"
              .. BP.counts.rebuilt .. ")")
        BP.spawn(rec)
    end
end

-- pin(rec): the paused half (OnTickEvenPaused) -- alpha only, like the couplers. It runs on EVERY frame,
-- paused or not, so under LEAN it writes on a slow tick of its own (a piece only exists under a renderer
-- that writes its own alpha -- the LEAN note).
function BP.pin(rec)
    if not (rec and rec.bodyPieces) then return end
    if BP.LEAN and not slowTick(rec, "_bpPinN") then return end
    for _, p in ipairs(rec.bodyPieces) do
        if p.animal then pcall(alphaAll, p.animal) end
    end
end

--------------------------------------------------------------------------
-- sweepOrphans(): any rr_lbody no live record owns -- a save made under 3D carries them
-- (an IsoAnimal is saved whether we want it or not), and nothing re-pins them on load.
--------------------------------------------------------------------------
function BP.sweepOrphans()
    local cell = getCell and getCell()
    if not cell then return 0 end
    local list = cell:getAnimals()
    if not list then return 0 end
    local owned = {}
    local active = (RR.TrainEntity and RR.TrainEntity.active) or {}
    for _, rec in ipairs(active) do
        for _, p in ipairs(rec.bodyPieces or {}) do
            if p.animal then owned[p.animal] = true end
        end
    end
    for _, m in pairs(BP.mirrors or {}) do
        for _, p in ipairs(m.pieces or {}) do
            if p.animal then owned[p.animal] = true end
        end
    end
    local drop = {}
    for i = 0, list:size() - 1 do
        local a = list:get(i)
        local ty; pcall(function() ty = a:getAnimalType() end)
        if BP.isPartType(ty) and not owned[a] then drop[#drop + 1] = a end
    end
    for _, a in ipairs(drop) do dropOne(a) end
    if #drop > 0 then
        BP.counts.swept = BP.counts.swept + #drop
        print("[Railroader] RR_BodyPieces: swept " .. #drop .. " orphaned body piece(s)")
    end
    return #drop
end

function BP.setEnabled(v)
    BP.enabled = v and true or false
    BP._stoodDown = nil
    local active = (RR.TrainEntity and RR.TrainEntity.active) or {}
    for _, rec in ipairs(active) do
        rec._hlFlips = 0
        BP.update(rec)
    end
    print("[Railroader] body pieces " .. (BP.enabled and "ON" or "off") .. " (" .. #active .. " loco(s))")
end

--------------------------------------------------------------------------
-- report(): the decision, the carrier's mesh switch, and where each piece really stands
-- against where it should -- read off the objects, not our bookkeeping.
--------------------------------------------------------------------------
-- glowLine: one glow pane -- shown or dark and why, where its origin stands against the cell of
-- the light it borrows, and how lit that cell reads in the engine. Off the objects, not our notes.
local function lampCell(rec, kind)
    local L = rec.lights
    for _, s in ipairs((L and L.srcs) or {}) do
        if s and s.kind == kind then return s.tx, s.ty, s.tz end
    end
    return nil
end
local function squareLight(a)
    local sq = a:getCurrentSquare()
    if not sq then return nil end
    return sq:getLightLevel(0)
end
function BP.glowLine(rec, p, x, y, fx, fy, size)
    local G = RR.Glow
    local a, part = p.animal, p.glow
    local ax, ay
    if a then pcall(function() ax, ay = a:getX(), a:getY() end) end
    local al = G.along(part, size)
    local err = (ax and x) and math.sqrt((ax - (x + al * fx)) ^ 2 + (ay - (y + al * fy)) ^ 2) or nil
    local V = RR.View
    local want, why = G.wanted(V and V.caps and V.caps() or nil)
    local lit = G.lit(part, rec.lightState, rec.engine)
    local hl
    if a then pcall(function() hl = a:getModData()[BP.HEADLESS_KEY] == true end) end
    -- a part with its own light reads it off the pane's entry, the cab off the dome lamp's slot
    local lx, ly, lz
    if part.light then
        if p.light then lx, ly, lz = p.lx, p.ly, p.lz end
    else
        lx, ly, lz = lampCell(rec, part.key)
    end
    local cell = part.light and "its own light: none burning" or "no lamp burning"
    if lx and ax then
        local same = math.floor(ax) == lx and math.floor(ay) == ly
        cell = string.format("lamp cell (%d,%d,%d), origin cell (%d,%d) -- %s", lx, ly, lz,
                             math.floor(ax), math.floor(ay), same and "SAME" or "DIFFERENT (it reads another cell's light)")
    end
    local okL, lv = false, nil
    if a then okL, lv = pcall(squareLight, a) end
    -- the MODEL's own angle against her facing (a model swap re-births it at 0: the panes at an angle)
    local off
    if a and RR.Body.facingOffDeg then
        local okD, deg = pcall(function() return a:getAnimAngle() end)
        if okD and deg then off = RR.Body.facingOffDeg(deg, fx, fy) end
    end
    print(string.format("    glow %s: %s (view: %s; light %s), headless=%s, %s off its place, model %s; %s; light at origin %s",
          part.key, p.glowOn and "SHOWN" or "dark", why, lit and "ON" or "off", tostring(hl),
          err and string.format("%.3f", err) or "?",
          off and string.format("%.1f deg off her facing", off) or "angle unread", cell,
          (okL and lv) and string.format("%.2f", lv) or "?"))
end

function BP.report()
    local V = RR.View
    local c = V and V.caps and V.caps() or {}
    print(string.format("[Railroader] body pieces: enabled=%s, renderer %s, splitBody=%s; spawned %d, removed %d,"
          .. " swept %d, rebuilt %d; carrier hidden %d / shown %d%s",
          tostring(BP.enabled), V and V.describe and V.describe() or "?", tostring(c.splitBody),
          BP.counts.spawned, BP.counts.removed, BP.counts.swept, BP.counts.rebuilt,
          BP.counts.hidden, BP.counts.shown, BP._stoodDown and (" -- STOOD DOWN: " .. BP._stoodDown) or ""))
    print(string.format("  still frames: her pieces held %d time(s), car carriers held %d time(s)%s",
          BP.counts.herHeld or 0, BP.carCounts.held or 0, BP.STILL_HOLD and "" or "  (STILL_HOLD off)"))
    print(string.format("  lean writes: %d piece state set(s) written, %d skipped (LEAN=%s, SLOW_EVERY=%s); the render pass"
          .. " leaves the position, no-fall and cell to the tick: %s (MP_RENDER_SKIP=%s)",
          BP.counts.slowSets, BP.counts.leanSkips, tostring(BP.LEAN), tostring(BP.SLOW_EVERY),
          renderSkip() and "yes" or "no", tostring(BP.MP_RENDER_SKIP)))
    local fc = BP.faceCounts
    print(string.format("  facing: told %d time(s) (FACE_ON_MOVE=%s); a model that lost its heading: %d time(s) --"
          .. " %d put back at the tick (FACE_TICK=%s), %d seen in the render pass; %d with a RE-MADE animation"
          .. " player, %d with the direction vector moved too (FACE_WATCH=%s, BLOCK_RESET=%s)",
          fc.told, tostring(BP.FACE_ON_MOVE), fc.events, fc.tickFixed, tostring(BP.FACE_TICK), fc.renderSeen,
          fc.apNew, fc.fwdMoved, tostring(BP.FACE_WATCH), tostring(BP.BLOCK_RESET)))
    local active = (RR.TrainEntity and RR.TrainEntity.active) or {}
    for i, rec in ipairs(active) do
        local on, why = BP.wanted(rec)
        print(string.format("  multiplayer: lifted pieces re-held from OnTick %d time(s) (MP_HOLD=%s), carrier flag put back %d time(s) (HL_CHECK=%s)",
              BP.counts.mpRepins, tostring(BP.MP_HOLD), BP.counts.reasserted, tostring(BP.HL_CHECK)))
        print(string.format("  loco #%d: %s (%s); carrier headless=%s (flips %d)", i,
              on and "PIECES" or "whole", why, tostring(rec.animal and headlessNow(rec)), rec._hlFlips or 0))
        if rec.bodyPieces and rec.animal then
            local x, y, _, fx, fy = carrierFrame(rec)
            local al = alongFor(rec)
            local size = carrierSize(rec)
            for k, p in ipairs(rec.bodyPieces) do
                local a = p.animal
                if p.glow then
                    BP.glowLine(rec, p, x, y, fx, fy, size)
                else
                local ax, ay
                if a then pcall(function() ax, ay = a:getX(), a:getY() end) end
                local okS, there = false, nil
                if a then okS, there = true, inWorld(a) end
                local off
                if a and RR.Body.facingOffDeg then
                    local okD, deg = pcall(function() return a:getAnimAngle() end)
                    if okD then off = RR.Body.facingOffDeg(deg, fx, fy) end
                end
                local err = (ax and x) and math.sqrt((ax - (x + al[p.index or k] * fx)) ^ 2
                                                     + (ay - (y + al[p.index or k] * fy)) ^ 2) or nil
                print(string.format("    piece %d: %s along %+.2f tiles, %s off its place, square %s, model %s, skin %s",
                      p.index or k, ax and string.format("at (%.2f, %.2f)", ax, ay) or "MISSING",
                      al[p.index or k], err and string.format("%.3f", err) or "?",
                      okS and (there == true and "in world" or there == false and "GONE" or "?") or "?",
                      off and string.format("%.1f deg off her facing", off) or "unread", tostring(p.skin)))
                end
            end
            -- the seat must stand within 3 tiles of the cab piece's origin, or first person
            -- loses the cab again: the measured reason the cut is where it is
            if RR.Body.seatOffset then
                local su = RR.Body.seatOffset(0.7)
                print(string.format("    seat %.2f tiles from the cab piece's origin (a 3D renderer that culls by origin draws within 3)",
                      math.abs(su - al[2])))
            end
        end
    end
    if BP.carLines then BP.carLines() end
end

--------------------------------------------------------------------------
-- THE CARS (owner, 2026-10-30: "do the same with the cars"; docs/3d/VIEWPOINT_DESIGN.md §7.8).
--
-- A car is not one model but several on its origin: the body, the number plate and the chalk
-- moniker (their quads stand near the car's ENDS), the sliding or swing doors, the far walls
-- behind an open door. Each is a CARRIER here when its animal type is in RR.PieceTable
-- (RR_PieceDefinitions, generated by tools/split_car_parts.py): under a 3D renderer it wears its
-- headless stub and its pieces stand at carrier + along * facing, wearing the carrier's CURRENT
-- skin (the livery, the plate's number, the caboose's lit windows -- all skins of one atlas each).
-- The existing car code writes the carriers exactly as before and knows nothing of this; RR_Cars
-- calls mirrorCars at the end of drawCars, after all of the frame's writes (trains, cuts, SP, MP).
-- A carrier that is not drawn for STALE_TICKS loses its pieces and is shown again (a deleted car,
-- a cut gone far, a chunk unloaded); RR_Cars.despawn forgets one at once.
--------------------------------------------------------------------------
BP.mirrors = {}
BP.tick = 0
BP.STALE_TICKS = 200
BP.carCounts = { spawned = 0, removed = 0, rebuilt = 0, hidden = 0, shown = 0, stale = 0, failed = 0,
                  carrierGone = 0, notSpawned = 0 }

local PTYPE, PTYPE_SRC = nil, nil
local function pieceTypes()
    -- rebuilt when the table itself changes (a cache built before RR_PieceDefinitions ran stays empty)
    if PTYPE and PTYPE_SRC == RR.PieceTable then return PTYPE end
    PTYPE, PTYPE_SRC = {}, RR.PieceTable
    for _, spec in pairs(RR.PieceTable or {}) do
        for _, pc in ipairs(spec.pieces) do PTYPE[pc.type] = true end
    end
    return PTYPE
end

local baseIsPart = BP.isPartType
function BP.isPartType(ty)
    if baseIsPart(ty) then return true end
    return pieceTypes()[ty] == true
end

-- carsWanted(spec): the locomotive's decision without a record, and the spec's types defined
function BP.carsWanted(spec)
    if not BP.enabled or BP._stoodDown then return false end
    local V = RR.View
    if not (V and V.caps) then return false end
    local c = V.caps()
    if not (c and c.splitBody == true) then return false end
    if isCoopHost() then return false end
    if spec._defs == nil then
        spec._defs = (AnimalDefinitions and AnimalDefinitions.getDef
                      and AnimalDefinitions.getDef(spec.pieces[1].type)) and true or false
        if not spec._defs then
            print("[Railroader] RR_BodyPieces: piece types for " .. tostring(spec.mesh)
                  .. " are not defined (a GAME RESTART) -- that model is drawn whole")
        end
    end
    return spec._defs
end

local function readType(a) return a:getAnimalType() end
local function readSize(a) return a:getAnimalSize() end
local function readSkin(a) return a:getAnimalVisual():getSkinTexture() end

local function carrierHidden(a, m, on)
    if m.hlOn == on then return end
    local md
    pcall(function() md = a:getModData() end)
    if not md then return end
    local weHid = (m.hlOn == true)
    m.hlOn = on
    local cur = md[BP.HEADLESS_KEY] == true
    -- her rule (BP.setHidden): a carrier WE hid is rebuilt when shown, whatever its table says by then
    if cur == on and not (weHid and not on and BP.SHOW_REBUILDS ~= false) then return end
    if on then md[BP.HEADLESS_KEY] = true else md[BP.HEADLESS_KEY] = nil end
    pcall(resetModel, a)
    if not on and (BP.REFACE_FRAMES or 0) > 0 then BP.refaceQ[a] = BP.REFACE_FRAMES end
    m.flips = (m.flips or 0) + 1
    if on then BP.carCounts.hidden = BP.carCounts.hidden + 1 else BP.carCounts.shown = BP.carCounts.shown + 1 end
    if m.flips > BP.FLIP_LIMIT then
        BP._stoodDown = "a car model's headless flag flipped " .. m.flips .. " times"
        print("[Railroader] RR_BodyPieces: STOOD DOWN -- " .. BP._stoodDown)
    end
end

local function dropPieces(m)
    for _, p in ipairs(m.pieces or {}) do
        if p.light then BP.glowLight(p, false) end
        if p.animal then dropOne(p.animal); BP.carCounts.removed = BP.carCounts.removed + 1 end
    end
    m.pieces = nil
end

local function frameOf(a)
    local okP, x, y, z = pcall(readXYZ, a)
    if not okP or not x then return nil end
    local okF, fx, fy = pcall(readFwd, a)
    if not okF or not fx then fx, fy = 0, -1 end
    local len = math.sqrt(fx * fx + fy * fy)
    if len < 1e-6 then fx, fy, len = 0, -1, 1 end
    return x, y, z or 0, fx / len, fy / len
end

local function spawnPieces(a, m)
    local T = RR.Trucks
    local cell = getCell and getCell()
    if not (T and T._spawn and cell) then return false end
    if m.retryAt and BP.tick < m.retryAt then return false end
    local x, y, z, fx, fy = frameOf(a)
    if not x then return false end
    local okS, size = pcall(readSize, a)
    if not okS or not size then size = 0.7 end
    local k = (RR.Body.RENDER_MULT or 1.5) * size
    m.pieces = {}
    for _, pc in ipairs(m.spec.pieces) do
        local al = -pc.y * k
        local p, behavior = T._spawn(cell, x + al * fx, y + al * fy, z, pc.type)
        if not p then
            dropPieces(m)
            m.retryAt = BP.tick + 600
            BP.carCounts.failed = BP.carCounts.failed + 1
            return false
        end
        m.pieces[#m.pieces + 1] = { animal = p, behavior = behavior, y = pc.y }
        BP.carCounts.spawned = BP.carCounts.spawned + 1
    end
    -- the carrier's glow panes (RR_Glow: the caboose's windows, its door windows), dark until lit;
    -- optional like hers -- a type the game has not defined costs only the glow
    local G = RR.Glow
    for _, part in ipairs((G and G.partsFor and G.partsFor(m.ty)) or {}) do
        if glowDefined(part) then
            local al = -(G.meshY(part)) * k
            local p, behavior = T._spawn(cell, x + al * fx, y + al * fy, z, part.type)
            if p then
                m.pieces[#m.pieces + 1] = { animal = p, behavior = behavior, y = G.meshY(part), glow = part }
                BP.counts.glowSpawned = BP.counts.glowSpawned + 1
            end
        end
    end
    return true
end

-- carLampsLit(id) -> the caboose's lamps switched on AND powered, as its panel knows it
-- (RR_CaboosePowerClient: `lit` once its pass has run, else the same rule off the state)
local function carLampsLit(id)
    local PC = RR.CaboosePowerClient
    if not (id and PC and PC.panelState) then return false end
    local ok, e = pcall(PC.panelState, id)
    if not (ok and e) then return false end
    if e.lit ~= nil then return e.lit == true end
    return e.st ~= nil and e.st.lamps == true and e.src ~= "none"
end
BP.carLampsLit = carLampsLit

-- holdPiece(p, q, m, px, py, z, cz, lvl, fx, fy, T, check, skipR) -> lost: the PER-FRAME half of a
-- piece's pose -- what the engine undoes between our writes, or what can change while the carrier stands:
-- the facing (the trucks' lean rule: a re-created model comes back at angle 0), a glow pane's shown / lit
-- state and its lamp, the lost-piece check on its own cadence, MP_HOLD's note and the cell pin (the engine
-- re-derives `current` from the position on every update; skipR -- a connected client's render pass --
-- leaves the pin to the tick). The no-fall flag is a state write since 2026-11-05 (writeState, LEAN).
-- posePieces runs it after the writes; a still carrier runs it alone (BP.hold), from the values the last
-- full pose left on the pieces.
local function holdPiece(p, q, m, px, py, z, cz, lvl, fx, fy, T, check, skipR, every)
    tellFace(p, q, fx, fy, every, m.who, m, T, false)
    if p.glow then
        local V = RR.View
        local on = RR.Glow.wanted(V and V.caps and V.caps() or nil)
            and RR.Glow.lit(p.glow, nil, nil, carLampsLit(m.carId), m.doorShut)
        setGlowShown(p, q, on and true or false)
        BP.glowLight(p, p.glowOn, px, py, cz)
    end
    local lost = false
    if check then
        local there = inWorld(q)
        if there == false then
            p.lostChecks = (p.lostChecks or 0) + 1
            if p.lostChecks >= BP.LOST_CHECKS then lost = true end
        else
            p.lostChecks = 0
        end
    end
    note(q, px, py, z, lvl)
    if p.glow then pinGlowCell(q, p, lvl, px, py, skipR) elseif not skipR then pinCell(q, lvl, px, py) end
    return lost
end

local function posePieces(a, m)
    local x, y, z, fx, fy = frameOf(a)
    if not x then return end
    local okS, size = pcall(readSize, a)
    if not okS or not size then size = 0.7 end
    local k = (RR.Body.RENDER_MULT or 1.5) * size
    local cz = z
    if BP.LIFT then z = z + RR.Body.pieceLift(size) end
    local okK, skin = pcall(readSkin, a)
    if not okK then skin = nil end
    skin = BP.skinFor(skin)
    local T = RR.Trucks
    local writeBody = RR.MPClient and RR.MPClient.writeBody
    m.check = (m.check or 0) + 1
    local check = m.check >= BP.LOST_EVERY
    if check then m.check = 0 end
    local lost = false
    local lvl = carrierLevel(a)
    local skipR = renderSkip()
    local slow = slowTick(m, "slowN")
    -- the carrier moved since its last full pose: its pieces are told their heading every frame (FACE_ON_MOVE)
    local moved = m.mx ~= x or m.my ~= y or m.hfx ~= fx or m.hfy ~= fy
    m.mx, m.my = x, y
    if not m.who then m.who = m.carId and ("car " .. tostring(m.carId)) or tostring(m.ty) end
    -- what a still frame re-asserts (BP.hold): the carrier frame this pose was made from
    m.hz, m.hcz, m.hlvl, m.hfx, m.hfy = z, cz, lvl, fx, fy
    for _, p in ipairs(m.pieces) do
        local q = p.animal
        if q then
            local al = -p.y * k
            local px, py = x + al * fx, y + al * fy
            p.hx, p.hy = px, py
            if not skipR then
                if writeBody then writeBody(q, px, py, z) else pcall(writeXYZ, q, px, py, z) end
            end
            writeState(p, q, false, slow, skipR)
            if not p.glow and skin and p.skin ~= skin then
                if pcall(bindSkin, q, skin) then p.skin = skin end
            end
            if holdPiece(p, q, m, px, py, z, cz, lvl, fx, fy, T, check, skipR, moved) then lost = true end
        end
    end
    m.posed = true
    if lost then
        BP.carCounts.rebuilt = BP.carCounts.rebuilt + 1
        dropPieces(m)
    end
end

-- holdPieces(a, m): a STILL carrier's frame -- only the per-frame half (holdPiece), off the values the
-- last full pose left (RR_Cars' still frame: nothing that carrier is posed from has changed since).
-- The position is part of that half (owner, 2026-11-05): the engine caps a lifted piece's z at its
-- square's level + 0.99999 on every update -- BP.update has the whole note -- so it is written here too,
-- except on a connected client, where MP_HOLD writes it from the tick. The four state writes come on the
-- carrier's slow tick as on a full pose (LEAN: the slow tick counts held frames too).
local function holdPieces(a, m)
    local T = RR.Trucks
    m.check = (m.check or 0) + 1
    local check = m.check >= BP.LOST_EVERY
    if check then m.check = 0 end
    local tickHold = BP.MP_HOLD and RR.MPClient ~= nil
    local skipR = renderSkip()
    local slow = slowTick(m, "slowN")
    local writeBody = RR.MPClient and RR.MPClient.writeBody
    local lost = false
    for _, p in ipairs(m.pieces) do
        local q = p.animal
        if q and p.hx then
            if not tickHold then
                if writeBody then writeBody(q, p.hx, p.hy, m.hz) else pcall(writeXYZ, q, p.hx, p.hy, m.hz) end
            end
            writeState(p, q, true, slow, skipR)
            if holdPiece(p, q, m, p.hx, p.hy, m.hz, m.hcz, m.hlvl, m.hfx, m.hfy, T, check, skipR, false) then lost = true end
        end
    end
    BP.carCounts.held = (BP.carCounts.held or 0) + 1
    if lost then
        BP.carCounts.rebuilt = BP.carCounts.rebuilt + 1
        dropPieces(m)
    end
end

-- A CARRIER OUT OF THE WORLD HAS NO PIECES (owner's profile, 2026-11-06, singleplayer under Viewpoint: the
-- cell held FIVE sets of a boxcar's body, plate and door pieces against ONE rr_car_bx40, and a moniker piece
-- of a placement no car in the cell wore). A record may hold a car's handle after the engine took the car out
-- of the world (its chunk unloaded -> off the cell's list; a far cut is still ticked every Cuts.FAR_EVERY and
-- draws its cars), and BP.mirror spawned and posed pieces at that dead handle's last position -- pieces no
-- carrier stood under, drawn and shadowed by the 3D renderer, kept alive because the record kept drawing it.
-- So the carrier is asked the pieces' own question (inWorld): before a spawn it must not be out, and with
-- pieces it is checked on the lost-piece cadence and loses them after LOST_CHECKS answers of "out" in a row.
-- Knob BP.CARRIER_CHECK = false -> the old rule (pieces for any handle a record draws). It asks only with
-- BP.OWN_SQUARE on: the column test alone reads a moving carrier "out" on a tile crossing (its own note).
BP.CARRIER_CHECK = true
local function checkCarrier() return BP.CARRIER_CHECK and BP.OWN_SQUARE end
local function carrierOut(a, m)
    if not checkCarrier() then return false end
    m.cchk = (m.cchk or 0) + 1
    if m.cchk < BP.LOST_EVERY then return false end
    m.cchk = 0
    if inWorld(a) == false then m.cout = (m.cout or 0) + 1 else m.cout = 0 end
    return m.cout >= BP.LOST_CHECKS
end
local function carrierDrop(m)
    dropPieces(m)
    m.cout, m.cchk = 0, 0
    BP.carCounts.carrierGone = BP.carCounts.carrierGone + 1
end

-- mirror(a): one carrier, after it has been written this frame
-- doorShut: for a car's DOOR carrier, whether that door is fully shut and not opening (its window
-- glows only then); nil for anything else
function BP.mirror(a, carId, doorShut)
    if not a then return end
    local m = BP.mirrors[a]
    if m == nil then
        local ok, ty = pcall(readType, a)
        m = { spec = ok and RR.PieceTable and RR.PieceTable[ty] or nil, ty = ty }
        BP.mirrors[a] = m
    end
    if carId ~= nil then m.carId = carId end
    m.doorShut = doorShut
    m.seen = BP.tick
    if not m.spec then return end
    if not BP.carsWanted(m.spec) then
        if m.pieces then dropPieces(m) end
        carrierHidden(a, m, false)        -- also clears a flag saved under 3D
        return
    end
    if m.pieces and carrierOut(a, m) then carrierDrop(m); return end
    if not m.pieces then
        if checkCarrier() and inWorld(a) == false then
            BP.carCounts.notSpawned = BP.carCounts.notSpawned + 1
            return
        end
        if not spawnPieces(a, m) then return end
    end
    carrierHidden(a, m, true)
    if BP.HL_CHECK and BP.HL_CHECK > 0 then
        m.hlChk = (m.hlChk or 0) + 1
        if m.hlChk >= BP.HL_CHECK then m.hlChk = 0; reassert(a) end
    end
    posePieces(a, m)
end

-- mirrorCars(rec): every car model of a train or a cut (RR_Cars.drawCars calls it last)
-- doorShut(u, d) -> the door part d of car u is fully shut and not opening (RR_CarDoor's state; a
-- door with no known side is not shut; a gone one reads f = t = 1, RR_CarDoor.setGone)
function BP.doorShut(u, d)
    local D = RR.CarDoor
    local side = d and d.spec and d.spec.side
    if not (D and side) then return false end
    return D.frac(u, side) == 0 and not D.isOpen(u, side)
end

function BP.mirrorCars(rec)
    if not (rec and rec.units) then return end
    for _, u in ipairs(rec.units) do
        if u.animal and not u.virt then
            BP.mirror(u.animal, u.id)
            local P = u.parts
            if P then
                if P.plate then BP.mirror(P.plate.animal) end
                if P.moniker then BP.mirror(P.moniker.animal) end
                for _, d in pairs(P.doors or {}) do BP.mirror(d.animal, u.id, BP.doorShut(u, d)) end
                for _, w in pairs(P.walls or {}) do BP.mirror(w.animal) end
            end
        end
    end
end

--------------------------------------------------------------------------
-- A STILL CARRIER'S PIECES ARE HELD, NOT RE-POSED (2026-11-04, the MP client's profile under Viewpoint:
-- `render/cuts` 5.2 ms of every frame, a yard's standing cuts re-mirrored sixty times a second -- every
-- piece written in full, ~16 engine calls each). When RR_Cars knows a train or a cut has not moved since its
-- last full draw (its still frame), the carriers have not moved either, so their pieces need only what the
-- engine undoes between our writes or what can change while she stands (holdPiece above, and the position
-- -- the engine pulls a lifted piece down on every update, see BP.update): ~8 calls a piece. The alpha
-- (forced to 1.0 by the 3D renderer), blockMovement, the shield and the no-fall flag come on the carrier's
-- slow tick (LEAN), the skin on the next full draw; on a connected client MP_HOLD re-writes the position from the tick,
-- off the note the hold refreshes, so holdPieces leaves it to the tick there. A carrier never posed in full (just
-- spawned, its pieces just rebuilt), one whose pieces are no longer wanted, and the knob off all fall
-- through to BP.mirror. Knob BP.STILL_HOLD = false -> every still frame mirrors in full, as before.
--------------------------------------------------------------------------
BP.STILL_HOLD = true
BP.HOLD_FULL_EVERY = 15     -- her own pieces (BP.update): a full pose at least this often while she stands
function BP.hold(a, carId, doorShut)
    if not a then return end
    local m = BP.mirrors[a]
    if not (BP.STILL_HOLD and m and m.spec and m.pieces and m.posed and BP.carsWanted(m.spec)) then
        return BP.mirror(a, carId, doorShut)
    end
    if carId ~= nil then m.carId = carId end
    m.doorShut = doorShut
    m.seen = BP.tick
    if carrierOut(a, m) then carrierDrop(m); return end
    carrierHidden(a, m, true)
    if BP.HL_CHECK and BP.HL_CHECK > 0 then
        m.hlChk = (m.hlChk or 0) + 1
        if m.hlChk >= BP.HL_CHECK then m.hlChk = 0; reassert(a) end
    end
    holdPieces(a, m)
end

-- holdCars(rec): mirrorCars' walk, holding every carrier (RR_Cars' still frame under a 3D renderer)
function BP.holdCars(rec)
    if not (rec and rec.units) then return end
    for _, u in ipairs(rec.units) do
        if u.animal and not u.virt then
            BP.hold(u.animal, u.id)
            local P = u.parts
            if P then
                if P.plate then BP.hold(P.plate.animal) end
                if P.moniker then BP.hold(P.moniker.animal) end
                for _, d in pairs(P.doors or {}) do BP.hold(d.animal, u.id, BP.doorShut(u, d)) end
                for _, w in pairs(P.walls or {}) do BP.hold(w.animal) end
            end
        end
    end
end

-- forget(a): the carrier is being removed (RR_Cars.despawn)
function BP.forget(a)
    local m = a and BP.mirrors[a]
    if not m then return end
    if m.pieces then dropPieces(m) end
    BP.mirrors[a] = nil
end

-- cellFacts(): console -- the ENGINE's own facts about the square under every glow pane's origin
-- (and the player's): exterior, open air, room, its light, and whether sight passes to each of the
-- four neighbours. A 3D renderer that lights a model from its cell reads exactly these (owner,
-- 2026-10-31: the caboose windows dim after a walk into the cabin and out, with the walls lifted
-- -- run it before and after, outside; a line that differs between the two is the culprit).
local VIS = { { 1, 0, "E" }, { -1, 0, "W" }, { 0, 1, "S" }, { 0, -1, "N" } }
local function cellLine(tag, sq)
    if not sq then return tag .. ": no square" end
    local function get(f) local ok, v = pcall(f); if ok then return tostring(v) end; return "?" end
    local vis = {}
    for _, d in ipairs(VIS) do
        vis[#vis + 1] = d[3] .. "=" .. get(function() return sq:testVisionAdjacent(d[1], d[2], 0, true, false) end)
    end
    return string.format("%s (%d,%d,%d): exterior=%s openAir=%s room=%s light=%s sight %s", tag,
        sq:getX(), sq:getY(), sq:getZ(), get(function() return sq:isOutside() end),
        get(function() return sq:getOpenAir() end), get(function() return sq:getRoomID() end),
        get(function() return string.format("%.2f", sq:getLightLevel(0)) end), table.concat(vis, " "))
end
function BP.cellFacts()
    local cell = getCell and getCell()
    if not cell then return end
    print("[Railroader] BodyPieces.cellFacts -- the engine's facts about the cells our panes read")
    local p = getSpecificPlayer and getSpecificPlayer(0)
    if p then print("  " .. cellLine("player", p:getCurrentSquare())) end
    local function one(list, who)
        for _, q in ipairs(list or {}) do
            if q.glow and q.animal then
                local okS, sq = pcall(function() return q.animal:getCurrentSquare() end)
                print("  " .. cellLine(string.format("glow %s%s origin", q.glow.key, who), okS and sq or nil))
                if q.light and q.lx then
                    print("  " .. cellLine("    its light", cell:getGridSquare(q.lx, q.ly, q.lz)))
                end
            end
        end
    end
    for _, rec in ipairs((RR.TrainEntity and RR.TrainEntity.active) or {}) do one(rec.bodyPieces, "") end
    for _, m in pairs(BP.mirrors) do one(m.pieces, m.carId and (" car " .. tostring(m.carId)) or "") end
end

-- the stale purge: a carrier nobody drew for STALE_TICKS
-- holdMP(): MP_HOLD's re-write, from OnTick (after the engine's update, before the draw)
BP.HOLD_STALE = 30
function BP.holdMP()
    if not (BP.MP_HOLD and RR.MPClient) then return end
    local wb = RR.MPClient.writeBody
    -- the no-fall flag is a state (LEAN): a piece whose four were written gets it on this pass's own
    -- slow tick; anything else noted here (her cab parts, RR_Trucks) every pass, as before
    local slow = slowTick(BP, "_mpSlowN")
    local gone
    for a, h in pairs(BP.held) do
        if BP.tick - (h.t or 0) > BP.HOLD_STALE then
            gone = gone or {}
            gone[#gone + 1] = a
        else
            if (not BP.LEAN) or slow or BP._lean[a] == nil then pcall(noFall, a) end
            if wb then wb(a, h.x, h.y, h.z) else pcall(writeXYZ, a, h.x, h.y, h.z) end
            tickFace(a)
            if h.px then pinCell(a, h.pl, h.px, h.py) else pinCell(a, h.lvl, h.x, h.y) end
            BP.counts.mpRepins = BP.counts.mpRepins + 1
        end
    end
    if gone then for _, a in ipairs(gone) do BP.held[a] = nil end end
end

-- refaceTick(): a carrier shown again is handed its own heading until the new model has taken it
function BP.refaceTick()
    local keys
    for a in pairs(BP.refaceQ) do keys = keys or {}; keys[#keys + 1] = a end
    if not keys then return end
    for _, a in ipairs(keys) do
        local x, _, _, fx, fy = frameOf(a)
        if x then
            pcall(setFace, a, fx, fy)
            BP.counts.refaced = BP.counts.refaced + 1
        end
        local left = BP.refaceQ[a] or 0
        if left <= 1 or not x then BP.refaceQ[a] = nil else BP.refaceQ[a] = left - 1 end
    end
end

function BP.onTick()
    BP.tick = BP.tick + 1
    BP.holdMP()
    BP.refaceTick()
    BP._purgeIn = (BP._purgeIn or 60) - 1
    if BP._purgeIn > 0 then return end
    BP._purgeIn = 60
    -- the lean writes' memory is emptied every ~3000 ticks (a piece swept by RR_Trucks never passed
    -- dropOne); every live piece is then written on its next frame, as a new one is
    BP._leanResetIn = (BP._leanResetIn or 50) - 1
    if BP._leanResetIn <= 0 then BP._leanResetIn = 50; BP._lean = {} end
    local gone = {}
    for a, m in pairs(BP.mirrors) do
        if BP.tick - (m.seen or 0) > BP.STALE_TICKS then gone[#gone + 1] = a end
    end
    for _, a in ipairs(gone) do
        local m = BP.mirrors[a]
        if m.pieces then dropPieces(m); BP.carCounts.stale = BP.carCounts.stale + 1 end
        if m.hlOn then pcall(carrierHidden, a, m, false) end
        BP.mirrors[a] = nil
    end
end
if Events and Events.OnTick then Events.OnTick.Add(BP.onTick) end

function BP.carLines()
    local n, withPieces, pieces, hidden = 0, 0, 0, 0
    local byType = {}
    for _, m in pairs(BP.mirrors) do
        if m.spec then
            n = n + 1
            if m.pieces then
                withPieces = withPieces + 1
                pieces = pieces + #m.pieces
                byType[m.ty] = (byType[m.ty] or 0) + 1
            end
            if m.hlOn then hidden = hidden + 1 end
        end
    end
    local c = BP.carCounts
    print(string.format("  cars: %d car model(s) seen, %d drawn as %d piece(s), %d carrier(s) hidden; spawned %d,"
          .. " removed %d, rebuilt %d, stale %d, failed %d, hidden %d / shown %d; carrier out of the world: pieces"
          .. " dropped %d, not spawned %d; still frames held %d carrier(s)%s",
          n, withPieces, pieces, hidden, c.spawned, c.removed, c.rebuilt, c.stale, c.failed, c.hidden, c.shown,
          c.carrierGone or 0, c.notSpawned or 0,
          c.held or 0, BP.STILL_HOLD and "" or " (STILL_HOLD off)"))
    for ty, k in pairs(byType) do print(string.format("    %s: %d", tostring(ty), k)) end
    -- the glow panes on cars (the caboose's windows and door windows): shown, and the light each keeps
    for _, m in pairs(BP.mirrors) do
        for _, p in ipairs(m.pieces or {}) do
            if p.glow then
                local ax, ay
                if p.animal then pcall(function() ax, ay = p.animal:getX(), p.animal:getY() end) end
                print(string.format("    glow %s on car %s: %s, lamps %s%s, origin cell %s, its light %s",
                      p.glow.key, tostring(m.carId), p.glowOn and "SHOWN" or "dark",
                      carLampsLit(m.carId) and "lit" or "off",
                      p.glow.door and (m.doorShut and ", door shut" or ", door OPEN") or "",
                      ax and string.format("(%d,%d)", math.floor(ax), math.floor(ay)) or "?",
                      p.light and string.format("(%d,%d,%d)", p.lx, p.ly, p.lz) or "none"))
            end
        end
    end
    print(string.format("    glow lights made %d, taken away %d; pieces handed their carrier's cell %d (CELL_PIN=%s)",
          BP.counts.lightsMade, BP.counts.lightsGone, BP.counts.cellPins, tostring(BP.CELL_PIN)))
    print(string.format("    glow panes read a settled lamp's cell %d (GLOW_SETTLE_MS=%s, max %s lamps per pane)",
          BP.counts.glowPins, tostring(BP.GLOW_SETTLE_MS), tostring(BP.GLOW_LAMPS_MAX)))
    local LR = RR.LightsRender
    print(string.format("    cab models handed the dome's cell %d (DOME_CELL=%s); dome re-placed per tick %d (SEAT_PER_TICK=%s, 3D=%s)",
          BP.counts.domePins, tostring(BP.DOME_CELL), LR and LR.seatMoves or 0,
          tostring(LR and LR.SEAT_PER_TICK), tostring(LR and LR.threeD and LR.threeD())))
end

RR.BodyPieces = BP
print("[Railroader] RR_BodyPieces.lua: loaded OK (RR.BodyPieces.report(); RR.BodyPieces.setEnabled(false) = A/B).")
return BP
