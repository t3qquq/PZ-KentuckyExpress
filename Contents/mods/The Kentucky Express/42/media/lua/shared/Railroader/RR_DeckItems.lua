--***********************************************************************
-- Railroader / RR_DeckItems -- THINGS PUT DOWN ON A CAR'S FLOOR, AND WHAT HAPPENS TO THEM WHEN THE
-- CAR MOVES OFF (owner, 2026-10-03; docs/ROLLING_STOCK_DESIGN.md part XIV).
--
-- PURE. No engine call anywhere in this file (hard rule 3). The vanilla wrappers and the sweep
-- itself are shared/Railroader/RR_DeckItemsWork.lua; the bindings are client/RR_DeckItemsClient.lua
-- (singleplayer, and the client half in multiplayer) and server/RR_ServerDeckItems.lua.
--
-- THE OWNER'S DECISIONS (2026-10-03):
--   1. WHAT: any ITEM (Drop, a drag to the floor, 3D placement) and, of the furniture, only a
--      SLEEPING BAG (a moveable with the `bed` property and a CustomItem). Other furniture stays out:
--      multi-tile and heavy things meet the car's walls and its hidden objects.
--   2. SLEEP on a bag laid out in the car goes through vanilla's own onSleepWalkToComplete with the
--      bag as the bed (vanilla grades it: badBed) -- but never through vanilla's walk to it, whose
--      target square is the ground under the deck.
--   3. WHEN THE CAR MOVES OFF everything on its floor goes into the HOLD: the section nearest to
--      where it lay, then the next ones; when no section has room it falls OUT of an open door onto
--      the ground beside the car, and with both doors shut it goes into the nearest section OVER
--      capacity (nothing is lost).
--   4. Singleplayer and the server at once (the server owns the hold and the items of the world).
--
-- WHAT "ON THE FLOOR" IS. The deck is not a square of its own: it stands on the level-0 squares
-- under the car, deckZ of a level up. So a thing on the floor is a world item on one of those
-- squares whose world z is the deck's (IsoWorldInventoryObject.zoff -- IsoGridSquare.
-- AddWorldInventoryItem's `height`), and a sleeping bag is an IsoObject there drawn deckZ up through
-- renderYOffset (vanilla's own lift for a thing on a table: ISMoveableSpriteProps sets it before
-- the object is sent to anyone). Both carry TAG = the car's id in their modData.
--
--   isOn(g, pose, x, y, z)        -> lu, lw when (x, y, z) lies on this deck (nil otherwise)
--   zoff(g, pose, sqZ)            -> the `height` a world item on this deck takes on a level-sqZ square
--   liftPx(g)                     -> renderYOffset that puts a floor object on the deck
--   squares(g, pose, out)         -> the tiles under the deck (exact rectangle overlap)
--   dropPoint(g, pose, sx, sy, r1, r2) -> xoff, yoff of a point on the deck inside square (sx, sy)
--   allowed(f)                    -> may this item go on the floor? (f = flags the adapter reads)
--   isBag(bed, customItem)        -> is this moveable a sleeping bag we let onto the floor?
--   plan(entries, free, order)    -> which section each entry goes into (or false: no room)
--   spillSide(open, lw)           -> the open door a thing with no room falls out of, or nil
--   spillLocal(g, side, u, k)     -> where it lands, in the car's frame
--   moved(stood, pose)            -> has a standing car been put somewhere else?
--   watch(st, standing, pose)     -> the pose to sweep, on the tick the car stops standing
--***********************************************************************

RR = RR or {}
local DI = {}
RR.DeckItems = DI

DI.C = {
    Z_TOL     = 0.15,   -- levels: a world item this close to deck height lies ON the deck
    PAD       = 0.08,   -- tiles: a drop point keeps this far inside the deck's edge
    MOVE_EPS  = 0.30,   -- tiles: a standing car whose pose moved this far has moved (a wreck lifted)
    TURN_EPS  = 0.05,   -- |cross| of the two headings: turned
    SPILL_OUT = 1.20,   -- tiles outside the wall line where a thing with no room lands
    SPILL_IN  = 0.30,   -- tiles: a spilled thing keeps this far inside the doorway's jambs
    SPILL_STEP = 0.25,  -- tiles: spilled things spread along the doorway, one step each
    LEVEL_PX  = 96,     -- renderYOffset per level (ISPlace3DItemCursor: a Surface / 96)
    TAG       = "rrDeck", -- modData on an item or object on a car's floor: the car's id
    SAY_R     = 20,     -- tiles: a player this close to the car hears and is told
}

local function Int() return RR.CarInterior end

function DI.liftPx(g)
    return (tonumber(g and g.deckZ) or 0) * DI.C.LEVEL_PX
end

function DI.zoff(g, pose, sqZ)
    return Int().deckZ(g, pose) - (tonumber(sqZ) or 0)
end

function DI.isOn(g, pose, x, y, z)
    if not (g and pose and x and y) then return nil end
    local I = Int()
    if math.abs((tonumber(z) or 0) - I.deckZ(g, pose)) > DI.C.Z_TOL then return nil end
    local lu, lw = I.toLocal(pose, x, y)
    if not I.inside(g, lu, lw) then return nil end
    return lu, lw
end

-- squares(g, pose, out) -> out = { {x, y, z}, ... }: every tile whose square overlaps the deck
-- rectangle (separating axes: the tile's two and the car's two)
function DI.squares(g, pose, out)
    out = out or {}
    for k = #out, 1, -1 do out[k] = nil end
    if not (g and pose) then return out end
    local I = Int()
    local fx, fy = pose.dirX or 1, pose.dirY or 0
    local ax, ay = math.abs(fx), math.abs(fy)
    local hx = g.halfLen * ax + g.halfWid * ay      -- the rectangle's world half extents
    local hy = g.halfLen * ay + g.halfWid * ax
    local ext = 0.5 * (ax + ay)                     -- a unit tile's half extent on the car's axes
    local z = math.floor(pose.z or 0)
    for x = math.floor(pose.x - hx) - 1, math.floor(pose.x + hx) + 1 do
        for y = math.floor(pose.y - hy) - 1, math.floor(pose.y + hy) + 1 do
            local cx, cy = x + 0.5, y + 0.5
            if math.abs(cx - pose.x) < hx + 0.5 and math.abs(cy - pose.y) < hy + 0.5 then
                local lu, lw = I.toLocal(pose, cx, cy)
                if math.abs(lu) < g.halfLen + ext and math.abs(lw) < g.halfWid + ext then
                    out[#out + 1] = { x = x, y = y, z = z }
                end
            end
        end
    end
    return out
end

-- dropPoint(g, pose, sx, sy, r1, r2) -> xoff, yoff (in 0..1 of square (sx, sy)) of a point on the
-- deck, kept PAD inside its edge, starting from the square's own random point (r1, r2) -- the way
-- vanilla's GetDropItemOffset picks one. nil when the square does not reach the deck.
-- Alternating projections onto two convex sets (the square, the deck) meet in their intersection.
function DI.dropPoint(g, pose, sx, sy, r1, r2)
    if not (g and pose) then return nil end
    local I = Int()
    local lim_u, lim_w = I.walkHalf(g) - DI.C.PAD, g.halfWid - DI.C.PAD
    if lim_u <= 0 or lim_w <= 0 then return nil end
    local m = 0.02
    local x, y = sx + (tonumber(r1) or 0.5), sy + (tonumber(r2) or 0.5)
    for _ = 1, 24 do
        local lu, lw = I.toLocal(pose, x, y)
        lu = math.max(-lim_u, math.min(lim_u, lu))
        lw = math.max(-lim_w, math.min(lim_w, lw))
        x, y = I.toWorld(pose, lu, lw)
        x = math.max(sx + m, math.min(sx + 1 - m, x))
        y = math.max(sy + m, math.min(sy + 1 - m, y))
    end
    local lu, lw = I.toLocal(pose, x, y)
    if math.abs(lu) > lim_u + 1e-3 or math.abs(lw) > lim_w + 1e-3 then return nil end
    return x - sx, y - sy
end

-- allowed(f) -> true when an item may lie on the floor. f = { corpse, animal, generator, radio }:
-- each of those becomes a WORLD OBJECT of its own when it is put down (IsoDeadBody, IsoAnimal,
-- IsoGenerator, IsoRadio -- IsoGridSquare.AddWorldInventoryItem, ISTransferAction) and that object
-- stands on the ground under the deck, not on it.
function DI.allowed(f)
    f = f or {}
    return not (f.corpse or f.animal or f.generator or f.radio)
end

function DI.isBag(bed, customItem)
    return bed == true and type(customItem) == "string" and customItem ~= ""
end

-- plan(entries, free, order) -> out[k] = section index, or false when no section has room.
--   entries[k] = { lu = <along the car>, w = <weight> }; free[i] = section i's free weight (WRITTEN:
--   what the plan takes is taken off it); order(lu) -> the sections nearest first.
function DI.plan(entries, free, order)
    local out = {}
    for k, e in ipairs(entries) do
        out[k] = false
        local w = tonumber(e.w) or 0
        for _, i in ipairs(order(e.lu or 0)) do
            if (tonumber(free[i]) or 0) >= w then
                free[i] = free[i] - w
                out[k] = i
                break
            end
        end
    end
    return out
end

-- spillSide(open, lw) -> +1 / -1 / nil. open(side) -> is that door open. The door on the thing's
-- own side first, then the other one.
function DI.spillSide(open, lw)
    local own = ((tonumber(lw) or 0) < 0) and -1 or 1
    if open(own) then return own end
    if open(-own) then return -own end
    return nil
end

-- spillLocal(g, side, u, k) -> u', w' in the car's frame: in front of the doorway nearest u, held
-- SPILL_IN inside its jambs, the k-th thing a step along from the (k-1)-th, SPILL_OUT outside.
function DI.spillLocal(g, side, u, k)
    local best, bd = nil, nil
    for _, d in ipairs(g.doors or {}) do
        local dd = math.abs((tonumber(u) or 0) - (d.c or 0))
        if not bd or dd < bd then best, bd = d, dd end
    end
    local c, half = 0, g.halfLen
    if best then c, half = best.c or 0, best.half or 0 end
    local lim = math.max(0, half - DI.C.SPILL_IN)
    local n = math.max(1, math.floor(2 * lim / DI.C.SPILL_STEP) + 1)
    local j = ((math.max(1, math.floor(k or 1)) - 1) % n)
    local uu = c - lim + j * DI.C.SPILL_STEP
    uu = math.max(c - lim, math.min(c + lim, uu))
    return uu, ((side or 1) < 0 and -1 or 1) * (g.halfWid + DI.C.SPILL_OUT)
end

function DI.moved(stood, pose)
    if not (stood and pose) then return false end
    local dx, dy = pose.x - stood.x, pose.y - stood.y
    if dx * dx + dy * dy > DI.C.MOVE_EPS * DI.C.MOVE_EPS then return true end
    if math.floor(pose.z or 0) ~= math.floor(stood.z or 0) then return true end
    local cr = (stood.dirX or 1) * (pose.dirY or 0) - (stood.dirY or 0) * (pose.dirX or 1)
    local dt = (stood.dirX or 1) * (pose.dirX or 1) + (stood.dirY or 0) * (pose.dirY or 0)
    return math.abs(cr) > DI.C.TURN_EPS or dt < 0
end

-- watch(st, standing, pose) -> the pose a sweep is owed on, or nil.
--   st.stood is the pose of the car while it stands (copied on the first standing tick). The tick
--   it stops standing -- or stands somewhere else (a wreck lifted, a cut moved) -- the old pose is
--   handed back, ONCE, and st.stood waits for the next stand. A tick with NO pose (the car not
--   posed yet, its ground not streamed in) decides nothing: an unknown is not a move.
function DI.watch(st, standing, pose)
    if not pose then return nil end
    local due = nil
    if st.stood and (not standing or DI.moved(st.stood, pose)) then
        due, st.stood = st.stood, nil
    end
    if standing and not st.stood then
        st.stood = { x = pose.x, y = pose.y, z = pose.z or 0, dirX = pose.dirX or 1, dirY = pose.dirY or 0 }
    end
    return due
end

print("[Railroader] RR_DeckItems.lua: loaded OK (things on a car's floor)")

return DI
