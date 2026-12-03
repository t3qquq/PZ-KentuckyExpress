--***********************************************************************
-- Railroader / RR_CarFloor -- WHAT A CAR'S FLOOR SOUNDS LIKE UNDER FOOT (owner, 2026-09-27).
--
-- PURE: the rule and the bookkeeping. The adapters are client/Railroader/RR_CarFloorClient.lua
-- (singleplayer; hides the server's markers on a connected client) and
-- server/Railroader/RR_ServerCarFloor.lua (a dedicated server / co-op host).
--
-- THE ENGINE'S RULE, AND WHY IT NEEDS AN OBJECT. A footstep is the FMOD event
-- HumanFootstepsCombined with the local parameter FootstepMaterial, and
-- ParameterFootstepMaterial.getMaterial (ParameterFootstepMaterial.java:30-80) reads it off the
-- character's CURRENT SQUARE and nothing else: snow first, then the LAST object in
-- square.getObjects() whose sprite carries the property, then Concrete. A man on a boxcar's deck
-- stands 0.46 of a level over a rail tile, so he walked on Gravel. The value is fixed on the event
-- when it starts (FMODLocalParameter.startEventInstance) and there is no Lua hook between -- so
-- the only lever is an object on that square. AddTileObject APPENDS (placeWallAndDoorCheck moves
-- only walls and doors), so ours is the last and wins; the other things we lay under a car --
-- the parked wall's signs_one-off_09_72 and the hold's industry_railroad_05_54 -- carry no
-- FootstepMaterial and cannot take it back.
--
-- THE SPRITE WAS VANILLA'S WOODEN RAILROAD PLATFORM until 2026-10-30 and is now OUR textureless copy of it
-- (rr_caboose_01_18 / _19, F.OWN_SPRITES below -- a 3D renderer drew the vanilla one). The original:
-- industry_railroad_05_44: FootstepMaterial =
-- Wood, solidfloor, diamondFloor, and nothing else -- no container, no scrap, no collision, no
-- walls (the full tiledefs merged with the noiseworks patch, which is where FootstepMaterial is
-- declared). solidfloor on a SECOND object changes nothing the square did not already have, and
-- getFloor() returns the first floor object, the ground. It is hidden with setDoRender(false).
--
-- ON DEMAND, NOT PER PARK. Laying the whole deck when a car stops would be ~40 more
-- AddTileObject per car (each a RecalcAllWithNeighbours over 27 squares) on top of the parked
-- wall's 40-60, for a floor nobody may ever walk on. So a marker goes only where somebody IS on a
-- deck: the square he stands on and the ones he can step into within REACH, restricted to squares
-- that reach the deck -- one to four objects per walker, and they linger LINGER seconds so a man
-- pacing the car does not lay and lift the same square every step.
--
-- MULTIPLAYER: THE SERVER LAYS THEM, NEVER A CLIENT. A square's objects are addressed BY INDEX on
-- the wire (RemoveItemFromSquarePacket.index, ContainerID's object index), so a client-local
-- object ahead of anything the server adds later -- an item dropped on the deck -- would make the
-- two ends disagree about what index N is, and a pick-up would remove the wrong thing. The server
-- lays real, transmitted objects; each client only hides them (OnObjectAdded / LoadGridsquare).
--
-- SNOW IS NOT OURS TO FIX: the engine tests gridSquareIsSnow BEFORE any object, so on a snowy
-- square a step inside the car is a step in snow. Said here so nobody chases it.
--------------------------------------------------------------------------

RR = RR or {}
local F = {}
RR.CarFloor = F

F.enabled = true

F.C = {
    REACH   = 0.45,   -- tiles: squares within this of a walker's centre are marked ahead of him
                      -- (one square in the middle of one, two near an edge, four at a corner)
    LINGER  = 1.5,    -- s: a marker nobody needs any more is lifted this long afterwards
    MAX     = 48,     -- a runaway guard: never more markers than this in one process
    DEFAULT = "Wood", -- a kind whose interior names no floor
}

-- material -> the vanilla sprite that carries it (and nothing that matters besides floor flags)
F.VANILLA_SPRITES = {
    Wood  = "industry_railroad_05_44",
    Metal = "industry_railroad_05_22",
}
-- Task 3.G (2026-10-30, owner: Project Viewpoint drew the planks under a man walking in a boxcar -- a 3D
-- renderer meshes square objects without asking doRender): OUR textureless tiles carrying EXACTLY those
-- sprites' properties (solidfloor + diamondFloor + FootstepMaterial; tools/make_caboose_tiles.py, tiles
-- 18 / 19). No texture = nothing to draw under any renderer; the footstep reads the property alone.
F.OWN_SPRITES = {
    Wood  = "rr_caboose_01_18",
    Metal = "rr_caboose_01_19",
}
-- the live table, a COPY (setSprites writes it); the default is OURS. Nothing is persisted, so a marker of
-- the other sprite is simply relaid by reconcile (a different sprite wanted on that square = lift + lay).
F.SPRITES = {}
for k, v in pairs(F.OWN_SPRITES) do F.SPRITES[k] = v end

-- setSprites("own" | "vanilla") -> true, or nil for nonsense. Session-only, live: the next tick relays
-- every marker standing (both adapters, through reconcile).
function F.setSprites(which)
    local src = (which == "own" and F.OWN_SPRITES) or (which == "vanilla" and F.VANILLA_SPRITES) or nil
    if not src then return nil end
    for k, v in pairs(src) do F.SPRITES[k] = v end
    return true
end

-- spriteMode() -> "own" | "vanilla" | "mixed"
function F.spriteMode()
    local own, van = true, true
    for k, v in pairs(F.SPRITES) do
        if v ~= F.OWN_SPRITES[k] then own = false end
        if v ~= F.VANILLA_SPRITES[k] then van = false end
    end
    return (own and "own") or (van and "vanilla") or "mixed"
end

F.TAG = "rrFloor"   -- modData key on every marker: how the ghost sweeps and the hiders find them

-- material(g) / sprite(g): what a kind's floor is. `interior.floor` in RR_Consist.KINDS.
function F.material(g)
    local m = g and g.floor
    if type(m) == "string" and F.SPRITES[m] then return m end
    return F.C.DEFAULT
end

function F.sprite(g) return F.SPRITES[F.material(g)] end

function F.key(x, y, z) return x .. "," .. y .. "," .. z end

-- squares(g, pose, x, y, z, out): add to `out` (key -> {x, y, z, sprite}) every square a walker
-- at (x, y, z) over this deck needs marked. A square counts when its point nearest the walker lies
-- within REACH of him AND over the deck -- his own square always (the nearest point is himself),
-- a neighbour only when he could step into it without leaving the floor.
function F.squares(g, pose, x, y, z, out)
    local Int = RR.CarInterior
    if not (Int and g and pose) then return out end
    local sp = F.sprite(g)
    local lz = math.floor(z or 0)
    local R = F.C.REACH
    local x0, x1 = math.floor(x - R), math.floor(x + R)
    local y0, y1 = math.floor(y - R), math.floor(y + R)
    for sx = x0, x1 do
        for sy = y0, y1 do
            local nx = math.max(sx, math.min(x, sx + 1))
            local ny = math.max(sy, math.min(y, sy + 1))
            local dx, dy = nx - x, ny - y
            if dx * dx + dy * dy <= R * R then
                local lu, lw = Int.toLocal(pose, nx, ny)
                -- a caboose (Task 3.F phase 3): its cabin, doorways, platforms and the stair treads
                -- are its floor -- the stair's mouth on the ballast (height 0) is not
                local over
                if Int.isEnd and Int.isEnd(g) then over = (Int.zoneHeight(g, lu, lw) or 0) > 0
                else over = Int.inside(g, lu, lw) end
                if over then
                    local k = F.key(sx, sy, lz)
                    if not out[k] then out[k] = { x = sx, y = sy, z = lz, sprite = sp } end
                end
            end
        end
    end
    return out
end

-- HER WALKWAYS RING LIKE STEEL (owner, 2026-11-02: "walking on the locomotive's walkways should sound like a
-- metal floor, the way walking in a car sounds like wood"). Task 3.H W2 walks a man on her standing hull --
-- the corner ladders' treads, the walkways, the landings and their steps, the pilot decks -- and he stood
-- over a rail tile there too, so he walked on Gravel. The same marker, Metal (F.LOCO_MATERIAL), on every
-- square near him that lies over one of her zones ABOVE the ground (RR_LocoWalk.heightAt > 0): a ladder's
-- mouth is level ballast and keeps the ground's own sound. The geometry and the pose are RR_LocoWalk's
-- (its frame: u along her, w model +X), so the floor and the walk cannot disagree about where she is.
F.LOCO_MATERIAL = "Metal"
F.LOCO = true             -- live: false = her walkways sound like the ground under them again
function F.locoSquares(g, pose, x, y, z, out)
    local LW = RR.LocoWalk
    if not (F.LOCO and LW and g and pose) then return out end
    local sp = F.SPRITES[F.LOCO_MATERIAL]
    local lz = math.floor(z or 0)
    local R = F.C.REACH
    local x0, x1 = math.floor(x - R), math.floor(x + R)
    local y0, y1 = math.floor(y - R), math.floor(y + R)
    for sx = x0, x1 do
        for sy = y0, y1 do
            local nx = math.max(sx, math.min(x, sx + 1))
            local ny = math.max(sy, math.min(y, sy + 1))
            local dx, dy = nx - x, ny - y
            if dx * dx + dy * dy <= R * R then
                local lu, lw = LW.toLocal(pose, nx, ny)
                local h = LW.heightAt(g, lu, lw)
                if h and h > 0 then
                    local k = F.key(sx, sy, lz)
                    if not out[k] then out[k] = { x = sx, y = sy, z = lz, sprite = sp } end
                end
            end
        end
    end
    return out
end

-- standing(rec): the deck is walked only on a standing car (riding inside is step 5c-2's)
function F.standing(rec)
    if rec.isCut then return true end
    local v = rec.drive and rec.drive.v or 0
    local vs = RR.CarInterior and RR.CarInterior.C.V_STAND or 0.05
    return math.abs(v) < vs
end

-- deckOf(records, x, y, z) -> g, pose  for the standing car whose deck (x, y, z) is on.
--   Every unit with an `interior` is asked (a locomotive kind has none, so she never answers),
--   at its PHYSICAL pose: Int.inside tests |u| and |w|, so a car turned end for end (u.f) is the
--   same floor and the drawn facing would change nothing. The deck height is onDeck's own test.
function F.deckOf(records, x, y, z)
    local Int, Body = RR.CarInterior, RR.Body
    if not (Int and Body and records) then return nil end
    for _, r in ipairs(records) do
        if r.units and F.standing(r) then
            for i, u in ipairs(r.units) do
                local g = Int.geom(u.kind)
                if g then
                    local pose = Body.trainPose(r, i)
                    if pose and pose.x and Int.onDeck(g, pose, x, y, z) then return g, pose end
                end
            end
        end
    end
    return nil
end

-- want(records, x, y, z, out): the squares a walker at (x, y, z) needs, if he is on a deck
function F.want(records, x, y, z, out)
    if not (x and y and z) then return out end
    local g, pose = F.deckOf(records, x, y, z)
    if g then F.squares(g, pose, x, y, z, out) end
    return out
end

-- reconcile(have, wanted, now, adds, drops): the bookkeeping, one rule for both adapters.
--   have[key] = { seen = <time last wanted>, ... adapter's fields }. Refreshes `seen` on what is
--   still wanted, lists the keys to lay (wanted, not had -- capped at MAX in all) and the keys to
--   lift (not wanted for LINGER, or a different sprite wanted on that square now).
function F.reconcile(have, wanted, now, adds, drops)
    local n = 0
    for _ in pairs(have) do n = n + 1 end
    for k, h in pairs(have) do
        local w = wanted[k]
        if w and w.sprite == h.sprite then
            h.seen = now
        elseif (w and w.sprite ~= h.sprite) or now - (h.seen or now) > F.C.LINGER then
            drops[#drops + 1] = k
        end
    end
    n = n - #drops
    for k, w in pairs(wanted) do
        local h = have[k]
        if (not h or h.sprite ~= w.sprite) and n < F.C.MAX then
            adds[#adds + 1] = k
            n = n + 1
        end
    end
    return adds, drops
end

print("[Railroader] RR_CarFloor.lua: loaded OK (a car's floor under foot)")

return F
