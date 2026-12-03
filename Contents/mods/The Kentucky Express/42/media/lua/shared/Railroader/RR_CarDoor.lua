--***********************************************************************
-- Railroader / RR_CarDoor -- A CAR'S SLIDING DOORS: where each one is, which one a man is at,
-- and whether its doorway is open to walk through.
--
-- PURE. No engine call anywhere in this file (hard rule 3); the adapter is
-- client/Railroader/RR_CarDoorClient.lua, and RR_Cars draws the door models from `offset`.
--
-- WHAT A DOOR IS (owner, 2026-09-24). A boxcar door is its OWN model -- RR_BX40_LDoor /
-- RR_BX40_RDoor, cut out of the riding body by tools/make_boxcar40_test.py -- hung on the
-- OUTSIDE of the car over its doorway, as a real boxcar door runs on a track on the outside.
-- Opening it is therefore a pure horizontal SLIDE along the car: one door length, the model
-- origin moved along the car's drawn facing. A single press of E beside the door or its doorway
-- (or the right-click entry) starts it moving; it runs to the end on its own, to the sound of
-- vanilla's garage door, and the press that arrives while it moves REVERSES it -- the way a
-- vanilla garage door answers a second click.
--
-- THE KIND DATA (RR_Consist.KINDS[kind].carDoors), in TILES, in the car frame of RR_CarInterior
-- (u along the drawn facing, w across it; side -1 = the model's -X wall, +1 = its +X wall):
--   { side, animal, c, half, slide, axis }
--     c, half -- the door's span along u when CLOSED
--     slide   -- how far along u it travels to open (signed; one door length)
--     axis    -- the model axis its outer face points along, for the interior's near rule
--
-- THE STATE, on the unit: u.doors[side] = { f = 0..1 (how far open), t = 0|1 (where it is
-- going) }. Only the TARGET is saved (rrDoorL / rrDoorR on the car's animal): a door that was
-- moving when the game saved comes back where it was going. Absent = CLOSED.
--
-- THE DOORWAY FOLLOWS THE DOOR: a man climbs in or out, or walks out, only through a doorway
-- whose door is open at least PASS of the way (RR_CarInteriorClient asks `passable`). A car
-- kind with no carDoors has no doors to shut and every doorway is open.
--
-- THE HINGED DOOR (Task 3.F phase 2, 2026-10-08, ROLLING_STOCK_DESIGN 16.2 decision 2). The
-- caboose's two END doors swing INWARD 90 degrees about a vertical hinge. They are carDoors
-- with type = "swing" and share every piece of the sliding door's machinery that is not
-- geometry -- the state, `step`, `passable`, the save, the wire bits, `cardoor`, the refusals:
--   { side, type = "swing", name, animal, u, w, width, leaf, c, half, z1 }
--     side     the ADDRESS, the same -1 / +1 a sliding door has, so the save keys (rrDoorL /
--              rrDoorR), the wire bits (1 / 2) and cardoor's argument are UNCHANGED (owner,
--              2026-10-08: front = -1 = bit 1 = rrDoorL, rear = +1 = bit 2 = rrDoorR). On a
--              swing door it names an END, not a side -- read `name`, never `side < 0 and "left"`.
--     u, w     the hinge in the car's DRAWN frame (the mesh origin, in plan)
--     width    the leaf's length
--     leaf     which way the SHUT leaf runs from the hinge along w (the mesh: -1 = model -X)
--     c, half  the doorway: c = u of the end wall's outer face (signed), half its width along w
--     z1       the doorway's lintel, levels above the car's pose (the sill is the kind's deckZ)
-- WHICH WAY IT TURNS IS DERIVED, NOT WRITTEN DOWN: shut it lies along (0, leaf), open it points
-- INWARD, (-sign(u), 0) -- the sign of the turn between them is the cross product. Measured off
-- the meshes (RR_CB_FDoor x -0.86..0 from its hinge, RR_CB_RDoor 0..+0.86) both doors turn the
-- same way: -90 degrees in the car frame, which is +90 (counter-clockwise in world x, y) on the
-- part's facing -- the car frame (u, w) is a MIRROR of world (x, y), so the two signs differ.
-- The model has no animation: the part's facing is turned by `swingFacing`, written every tick
-- as the trucks' is.
--***********************************************************************

RR = RR or {}
local Door = {}
RR.CarDoor = Door

Door.C = {
    TIME       = 1.1,    -- s: a whole slide, closed to open (owner, 2026-09-24: twice as fast as the first 2.2)
    PASS       = 0.80,   -- a doorway is walkable once its door is this far open
    REACH_OUT  = 1.30,   -- outside: how far from the wall line a man still reaches the door
    REACH_IN   = 1.00,   -- inside: how far in from the wall line
    SLACK      = 0.35,   -- along the car: how far past the door's (or doorway's) end still counts
    -- a hinged END door (Task 3.F phase 3, owner 2026-10-08): reached FROM ITS PLATFORM, or from
    -- inside the cabin within END_IN of the end wall and END_SIDE of the doorway's middle -- never
    -- from a stair and never from the ground (phase 2's temporary reach from the ballast, atEnd,
    -- is deleted: nobody on the ballast reaches a door a metre up behind the railing)
    END_IN     = 1.00,
    END_SIDE   = 0.80,
    -- the server's slack (its copy of him lagging) widens the reach ALONG the car only this far
    -- ACROSS it: the stairs begin at the platform's edge, and a full tile of slack would make a stair
    -- a place at the door
    END_SLACK_W = 0.20,
    -- s: a hinged door's whole swing (owner, 2026-10-08, after the first look in game: five times
    -- faster than the slide's TIME -- a person swings a cab-style door, not a garage-sized one)
    SWING_TIME = 0.22,
}

-- timeOf(spec) -> seconds, shut to open: the kind's own `time`, else SWING_TIME for a hinged door,
-- else the slide's TIME
function Door.timeOf(spec)
    local t = spec and tonumber(spec.time)
    if t then return t end
    if spec and spec.type == "swing" then return Door.C.SWING_TIME end
    return Door.C.TIME
end

-- soundOf(spec, open) -> the vanilla sound a door of this kind makes, or nil (the adapter's default,
-- the garage door). A caboose's hinged door is vanilla's ordinary metal door (MetalDoorOpen /
-- MetalDoorClose -- the cab door of her own boarding, owner 2026-10-08).
function Door.soundOf(spec, open)
    if not spec then return nil end
    local s = open and spec.soundOpen or spec.soundClose
    return (s and s ~= "") and s or nil
end

-- isSwing(spec) -> true for a hinged door (Task 3.F)
function Door.isSwing(spec) return spec ~= nil and spec.type == "swing" end

-- name(spec) -> what to call it in a log line: a swing door names its END, a slide door its side
function Door.name(spec)
    if not spec then return "?" end
    if spec.name then return tostring(spec.name) end
    return (spec.side or 0) < 0 and "left" or "right"
end

-- list(kind) -> the kind's doors, or nil
function Door.list(kind)
    local K = RR.Consist and RR.Consist.KINDS and RR.Consist.KINDS[kind or ""]
    local d = K and K.carDoors
    if type(d) ~= "table" or #d == 0 then return nil end
    return d
end

-- spec(kind, side) -> the door on that side, or nil
function Door.spec(kind, side)
    for _, d in ipairs(Door.list(kind) or {}) do
        if d.side == side then return d end
    end
    return nil
end

function Door.key(side) return (side or 0) < 0 and "rrDoorL" or "rrDoorR" end

-- state(u, side) -> the door's state table (created closed), or nil when the kind has no door there
function Door.state(u, side)
    if not (u and Door.spec(u.kind, side)) then return nil end
    u.doors = u.doors or {}
    local s = u.doors[side]
    if not s then
        s = { f = 0, t = 0 }
        u.doors[side] = s
    end
    return s
end

-- frac(u, side) -> how far open, 0..1 (0 for a car that has no door there)
function Door.frac(u, side)
    local s = u and u.doors and u.doors[side]
    return s and (tonumber(s.f) or 0) or 0
end

-- isOpen(u, side) -> where the door is GOING: true = open (or opening)
function Door.isOpen(u, side)
    local s = u and u.doors and u.doors[side]
    return s ~= nil and s.t == 1
end

-- moving(u, side)
function Door.moving(u, side)
    local s = u and u.doors and u.doors[side]
    return s ~= nil and s.f ~= s.t
end

--------------------------------------------------------------------------
-- A DOOR CAN BE BROKEN AND PUT BACK (Task 3.F phase 8, owner 2026-10-15; ROLLING_STOCK_DESIGN
-- 16.13). The caboose's end doors take damage from the zombies banging on them (RR_DoorDamage,
-- vanilla's IsoThumpable.Thump arithmetic) and a door at 0 is GONE: no model, the doorway open
-- and staying open until a man welds a new one in. A gone door is a door FULLY OPEN that cannot
-- be moved -- f = t = 1 -- so every reader of a door (passable, isOpen, frac, the sight walls,
-- the room, the shelter, the walking zones, the boarders, the contour) reads it as an open doorway
-- with no change of its own, and toggle / set refuse it.
--   s.hp / s.max  the door's health and what it was built with (nil = FACTORY_HP, a whole door)
--   s.gone        true while there is no door
-- SAVE (a format, named for ever): rrDoorHpL/R (absent = whole), rrDoorMaxL/R (absent =
-- FACTORY_HP), rrDoorGoneL/R (1, absent = a door is there). The L/R pair follows rrDoorL/R: on a
-- caboose L is the FRONT door (side -1), R the rear.
-- WIRE: `dh` in a car's wire entry, ABSENT while every door is whole, factory-built and present
-- (the `fc` / `hc` grammar), so the golden wire is unchanged: { hl, ml, gl, hr, mr, gr }, each
-- absent at its default.
--------------------------------------------------------------------------
Door.C.FACTORY_HP = 900        -- a MetalDoorLvl1 built at MetalWelding 3 (3 x skillBaseHealth 300)
Door.HP_KEY   = { [-1] = "rrDoorHpL",   [1] = "rrDoorHpR" }
Door.MAX_KEY  = { [-1] = "rrDoorMaxL",  [1] = "rrDoorMaxR" }
Door.GONE_KEY = { [-1] = "rrDoorGoneL", [1] = "rrDoorGoneR" }

-- isGone(u, side) -> true while there is no door on that side
function Door.isGone(u, side)
    local s = u and u.doors and u.doors[side]
    return s ~= nil and s.gone == true
end

-- health(u, side) -> hp, max (a door nobody has hit: FACTORY_HP, FACTORY_HP; a gone one: 0, max)
function Door.health(u, side)
    local s = u and u.doors and u.doors[side]
    local max = (s and tonumber(s.max)) or Door.C.FACTORY_HP
    if s and s.gone then return 0, max end
    local hp = (s and tonumber(s.hp)) or max
    return hp, max
end

-- setGone(u, side) -> true when the door was there and is gone now: open for good, hp 0
function Door.setGone(u, side)
    local s = Door.state(u, side)
    if not s or s.gone then return false end
    s.gone, s.hp, s.t, s.f = true, 0, 1, 1
    return true
end

-- install(u, side, hp) -> true: a new door, whole, built with `hp`, SHUT (it is hung shut)
function Door.install(u, side, hp)
    local s = Door.state(u, side)
    if not s then return false end
    hp = tonumber(hp) or Door.C.FACTORY_HP
    s.gone, s.hp, s.max, s.t, s.f = nil, hp, hp, 0, 0
    return true
end

-- damage(u, side, amount) -> hp left, broke: a present door loses `amount`; broke is true on the
-- hit that takes it to 0 (the door is then gone -- setGone)
function Door.damage(u, side, amount)
    local s = Door.state(u, side)
    if not s or s.gone then return 0, false end
    local hp, max = Door.health(u, side)
    hp = hp - math.max(0, tonumber(amount) or 0)
    s.max = max
    if hp <= 0 then
        Door.setGone(u, side)
        return 0, true
    end
    s.hp = hp
    return hp, false
end

-- applyHealth(u, side, hp, max, gone): a saved or wired state onto the door. A door coming back
-- from gone is hung SHUT at once (no swing)
local function applyHealth(u, side, hp, max, gone)
    local s = Door.state(u, side)
    if not s then return end
    s.max = tonumber(max)
    if gone then
        s.gone, s.hp, s.t, s.f = true, 0, 1, 1
        return
    end
    if s.gone then s.t, s.f = 0, 0 end
    s.gone = nil
    s.hp = tonumber(hp)
end

-- healthWire(u) -> the `dh` table, or nil while every door is whole, factory-built and present
function Door.healthWire(u)
    local out = nil
    for _, spec in ipairs(Door.list(u and u.kind) or {}) do
        local s = u.doors and u.doors[spec.side]
        if s then
            local hp, max = Door.health(u, spec.side)
            local k = (spec.side < 0) and "l" or "r"
            local h = (not s.gone and hp < max) and math.floor(hp + 0.5) or nil
            local m = (max ~= Door.C.FACTORY_HP) and max or nil
            local g = s.gone and 1 or nil
            if h or m or g then
                out = out or {}
                out["h" .. k], out["m" .. k], out["g" .. k] = h, m, g
            end
        end
    end
    return out
end

-- applyHealthWire(u, dh): the inverse; absent dh = every door whole, factory-built and present
function Door.applyHealthWire(u, dh)
    if type(dh) ~= "table" then dh = {} end
    for _, spec in ipairs(Door.list(u and u.kind) or {}) do
        local k = (spec.side < 0) and "l" or "r"
        applyHealth(u, spec.side, dh["h" .. k], dh["m" .. k], dh["g" .. k] ~= nil)
    end
end

-- passable(u, side): may a man pass the doorway on this side? A kind without doors: always.
function Door.passable(u, side)
    if not (u and Door.spec(u.kind, side)) then return true end
    return Door.frac(u, side) >= Door.C.PASS
end

-- farWallShown(u, side) -> true when the INNER wall on `side` is drawn from outside (owner,
-- 2026-10-03). The liveries carry lettering and graffiti on the outer skin, and the riding body
-- is cullFace NONE: through an open doorway the far wall used to show the BACK of its own outer
-- skin -- the lettering mirrored. So while the door on the OTHER side is open at all, the far
-- wall's inner face (the cut-away stand's wall, the texture a man inside sees) is drawn over it.
-- A shut car shows no inside, so nothing is drawn.
function Door.farWallShown(u, side)
    return Door.frac(u, -(side or 0)) > 0
end

-- offset(u, spec) -> tiles along the drawn facing the door model stands from the car's origin
function Door.offset(u, spec)
    if not spec then return 0 end
    return (spec.slide or 0) * Door.frac(u, spec.side)
end

-- toggle(u, side) -> the new target (1 open, 0 closed), or nil when there is no door there.
-- A door already moving is REVERSED from where it stands.
function Door.toggle(u, side)
    local s = Door.state(u, side)
    if not s or s.gone then return nil end          -- no door to move (phase 8)
    s.t = (s.t == 1) and 0 or 1
    return s.t
end

-- set(u, side, open) -> true when it changed where the door is going
function Door.set(u, side, open)
    local s = Door.state(u, side)
    if not s or s.gone then return false end
    local t = open and 1 or 0
    if s.t == t then return false end
    s.t = t
    return true
end

-- restore(u, side, target): a saved target, the door already there (no slide on a load)
function Door.restore(u, side, target)
    local s = Door.state(u, side)
    if not s then return end
    local t = (tonumber(target) == 1) and 1 or 0
    if s.gone then t = 1 end                         -- a doorway with no door stays open
    s.t, s.f = t, t
end

-- step(u, dt) -> true when any door of the unit moved this step
function Door.step(u, dt)
    if not (u and u.doors) then return false end
    local moved = false
    for side, s in pairs(u.doors) do
        local T = Door.timeOf(Door.spec(u.kind, side))
        local rate = (T > 0) and ((dt or 0) / T) or 1
        local f, t = tonumber(s.f) or 0, (s.t == 1) and 1 or 0
        if f ~= t then
            if f < t then f = math.min(t, f + rate) else f = math.max(t, f - rate) end
            s.f = f
            moved = true
        end
    end
    return moved
end

-- span(u, spec) -> lo, hi: the door's CURRENT span along u
function Door.span(u, spec)
    local c = (spec.c or 0) + Door.offset(u, spec)
    local h = spec.half or 0
    return c - h, c + h
end

--------------------------------------------------------------------------
-- THE SWING (Task 3.F phase 2). All in the car's DRAWN frame (u along the drawn facing, w across
-- it: RR_CarInterior's frame), tiles.
--------------------------------------------------------------------------
local function sgn(x) return (x < 0) and -1 or 1 end

-- swingDirs(spec) -> cu, cw (the shut leaf's direction), ou, ow (the open one), turn (+1 / -1:
-- the sign of the car-frame rotation from shut to open; -1 for both caboose doors)
function Door.swingDirs(spec)
    local cu, cw = 0, sgn(tonumber(spec.leaf) or -sgn(tonumber(spec.w) or 0))
    -- INWARD: toward the car's middle -- or `openU` (+1 / -1) where the room it opens into is not
    -- the car's middle: her cab doors (Task 3.H W3) stand in the cab's two end walls, both on the
    -- same side of her centre, and door R opens toward +u, into the cab
    local ou, ow = -sgn(tonumber(spec.u) or 0), 0
    if tonumber(spec.openU) then ou = sgn(tonumber(spec.openU)) end
    local cross = cu * ow - cw * ou
    return cu, cw, ou, ow, (cross < 0) and -1 or 1
end

-- angle(u, spec) -> the leaf's car-frame rotation from shut, radians (0 shut, +-pi/2 open)
function Door.angle(u, spec)
    local _, _, _, _, turn = Door.swingDirs(spec)
    return turn * (math.pi / 2) * Door.frac(u, spec.side)
end

-- leaf(u, spec) -> hu, hw, tu, tw: the hinge and the leaf's free end as it stands now
function Door.leaf(u, spec)
    local cu, cw = Door.swingDirs(spec)
    local a = Door.angle(u, spec)
    local ca, sa = math.cos(a), math.sin(a)
    local du, dw = cu * ca - cw * sa, cu * sa + cw * ca
    local hu, hw = tonumber(spec.u) or 0, tonumber(spec.w) or 0
    local L = tonumber(spec.width) or 0
    return hu, hw, hu + L * du, hw + L * dw
end

-- swingFacing(fx, fy, u, spec) -> the door PART's world facing: the car's drawn facing turned by
-- the leaf's angle -- the OPPOSITE sign in world (x, y), because the car frame is its mirror
-- (u -> (fx, fy), w -> (fy, -fx): a determinant of -1)
function Door.swingFacing(fx, fy, u, spec)
    local a = -Door.angle(u, spec)
    local ca, sa = math.cos(a), math.sin(a)
    return fx * ca - fy * sa, fx * sa + fy * ca
end

-- leafDistance(u, spec, lu, lw) -> how far the point (lu, lw) is from the leaf (a segment)
function Door.leafDistance(u, spec, lu, lw)
    local hu, hw, tu, tw = Door.leaf(u, spec)
    local du, dw = tu - hu, tw - hw
    local L2 = du * du + dw * dw
    local t = (L2 > 0) and (((lu - hu) * du + (lw - hw) * dw) / L2) or 0
    if t < 0 then t = 0 elseif t > 1 then t = 1 end
    local pu, pw = hu + t * du, hw + t * dw
    return math.sqrt((lu - pu) ^ 2 + (lw - pw) ^ 2), pu, pw
end

-- leafPush(u, spec, lu, lw, r) -> lu, lw, pushed: a body of radius r closer than r to the leaf is
-- moved out to r from it, away from its nearest point -- the moving leaf as a piece of WALL for a
-- clamp (phase 3 wires it; a point ON the leaf goes to the side it is already on, inward of the
-- hinge-to-tip line by the turn it is making)
function Door.leafPush(u, spec, lu, lw, r)
    local d, pu, pw = Door.leafDistance(u, spec, lu, lw)
    r = tonumber(r) or 0
    if d >= r then return lu, lw, false end
    local nu, nw = lu - pu, lw - pw
    if d < 1e-9 then
        local hu, hw, tu, tw = Door.leaf(u, spec)
        nu, nw = -(tw - hw), (tu - hu)                      -- the leaf's normal
        local n = math.sqrt(nu * nu + nw * nw)
        if n < 1e-9 then return lu, lw, false end
        nu, nw = nu / n, nw / n
    else
        nu, nw = nu / d, nw / d
    end
    return pu + nu * r, pw + nw * r, true
end

-- atEndDoor(g, u, lu, lw, slack) -> side, spec: the hinged door a man at (lu, lw) reaches -- on its
-- end's PLATFORM (the end wall's outer face out to the sill, |w| within the platform), or inside the
-- cabin within END_IN of that end wall and END_SIDE of the doorway's middle. g is the car's interior
-- (RR_CarInterior.isEnd): its platform and walls. `slack` widens every reach (the server's lag).
function Door.atEndDoor(g, u, lu, lw, slack)
    local C = Door.C
    local k = tonumber(slack) or 0
    if not (g and g.platform and g.halfLen) then return nil end
    local P = g.platform
    local Wo = tonumber(g.wallOut) or g.halfLen
    for _, spec in ipairs(Door.list(u and u.kind) or {}) do
        if Door.isSwing(spec) then
            local s = sgn(tonumber(spec.c) or 0)
            local su, aw = s * lu, math.abs(lw)
            local kw = math.min(k, C.END_SLACK_W)
            local onPlat = su >= Wo - k and su <= P.u1 + k and aw <= P.halfW + kw
            local inside = su >= g.halfLen - C.END_IN - k and su <= Wo + k and aw <= C.END_SIDE + kw
            if onPlat or inside then return spec.side, spec end
        end
    end
    return nil
end

-- at(g, u, lu, lw, inside) -> side, spec   (nil when he is at no door and no doorway)
--   g is the car's interior geometry (RR_CarInterior.geom) -- its wall line and doorways. A
--   man outside must be within REACH_OUT of the wall line on its outside (a hair inside is
--   allowed: the hull clamp stands him ON the plating), a man on the deck within REACH_IN of it
--   on the inside; along the car he must be at the doorway on that side, or at the door itself
--   wherever it has slid to, SLACK past either end.
--   `slack` (step 5a) widens every reach by that many tiles -- the SERVER asks the same rule with
--   room for its copy of him lagging his own screen (ServerTrain.CARDOOR_SLACK); a client passes none.
--   A HINGED end door (Task 3.F phase 3): reached from its platform or from inside at its doorway
--   (atEndDoor) -- on such a car (g has no side doorways) nothing else is a door, inside or out.
function Door.at(g, u, lu, lw, inside, slack)
    if not u then return nil end
    local doors = Door.list(u.kind)
    if not doors then return nil end
    if g and g.endDoors then return Door.atEndDoor(g, u, lu, lw, slack) end
    if not g then return nil end
    local aw = math.abs(lw)
    local C = Door.C
    local k = tonumber(slack) or 0
    if inside then
        if aw > g.halfWid + k or aw < g.halfWid - C.REACH_IN - k then return nil end
    else
        if aw < g.halfWid - 0.15 - k or aw > g.halfWid + C.REACH_OUT + k then return nil end
    end
    local side = (lw < 0) and -1 or 1
    local spec = Door.spec(u.kind, side)
    if not spec then return nil end
    local lo, hi = Door.span(u, spec)
    if lu >= lo - C.SLACK - k and lu <= hi + C.SLACK + k then return side, spec end
    for _, d in ipairs(g.doors or {}) do
        if math.abs(lu - (d.c or 0)) <= (d.half or 0) + C.SLACK + k then return side, spec end
    end
    return nil
end

-- world(pose, u, spec) -> x, y: the middle of the door as it stands, on the wall line outside
--   a hinged door: the middle of its doorway on the end wall's outer face (where the sound plays)
function Door.world(pose, u, spec, g)
    if Door.isSwing(spec) then
        local fx, fy = pose.dirX or 1, pose.dirY or 0
        local c = tonumber(spec.c) or 0
        return pose.x + c * fx, pose.y + c * fy
    end
    local lo, hi = Door.span(u, spec)
    local cu = (lo + hi) * 0.5
    local cw = (spec.side or 1) * ((g and g.halfWid) or 1.4)
    local fx, fy = pose.dirX or 1, pose.dirY or 0
    return pose.x + cu * fx + cw * fy, pose.y + cu * fy - cw * fx
end

-- THE CONTOUR ON A HIDDEN WALL (owner, 2026-09-26). When the car opens -- it hides the player
-- (RR_CutawayClient), or he stands inside it and the near wall goes (RR_CarInteriorClient) --
-- the door dissolves with the wall, and nothing on screen said any more whether the doorway
-- was open. Vanilla answers this for its own doors in the mask it cuts a wall with
-- (media/wallcutaways.png, the door rows from y 904, IsoGridSquare.java:1386): a cut-away wall
-- keeps a thin CONTOUR of its door. Ours is the same idea drawn as lines (the adapter is
-- client/Railroader/RR_CarDoorOutline.lua): the DOORWAY as a jamb-lintel-jamb frame, open at
-- the sill, drawn only while its door is OPEN (owner's second pass, the same day: the door leaf
-- the first cut also outlined is deleted -- "it looks bad").
--
-- THE NUMBERS are the kind's, measured off RR_BX40_Body.fbx, in the car frame: an interior
-- doorway (RR_CarInterior's g.doors) carries
--   wOut, z1       the side skin it is cut in (tiles across the car) and its lintel (LEVELS
--                  above the car's pose; the sill is g.deckZ)
-- A kind without them has no contour -- never a guessed one.
Door.C.OUTLINE_MIN = 0.05   -- draw once the door has dissolved at least this far (1 - alpha)

-- corners of a rectangle standing on the car's side, (u0..u1) x (z0..z1) at w, into `out` as
-- x, y, z triples: bottom-u0, top-u0, top-u1, bottom-u1
local function quad(pose, u0, u1, w, z0, z1, out)
    local fx, fy = pose.dirX or 1, pose.dirY or 0
    local bx, by, bz = pose.x or 0, pose.y or 0, pose.z or 0
    local x0, y0 = bx + u0 * fx + w * fy, by + u0 * fy - w * fx
    local x1, y1 = bx + u1 * fx + w * fy, by + u1 * fy - w * fx
    out[1], out[2], out[3] = x0, y0, bz + z0
    out[4], out[5], out[6] = x0, y0, bz + z1
    out[7], out[8], out[9] = x1, y1, bz + z1
    out[10], out[11], out[12] = x1, y1, bz + z0
    return out
end

-- doorwayFor(g, spec) -> the interior doorway a door hangs over (the one nearest its closed centre)
function Door.doorwayFor(g, spec)
    local best, bd = nil, nil
    for _, d in ipairs((g and g.doors) or {}) do
        local dd = math.abs((d.c or 0) - ((spec and spec.c) or 0))
        if not bd or dd < bd then best, bd = d, dd end
    end
    return best
end

-- doorwayOutline(pose, g, spec, out) -> out (the doorway on the door's side; the frame is the
-- first three edges -- the fourth, along the sill, is not drawn), or nil.
--   pose: the car's DRAWN pose (a car turned end for end already faces back)
--   A HINGED door's doorway is in the END wall (Task 3.F phase 2): the frame stands ACROSS the car
--   at u = spec.c, |w| < spec.half, from the sill spec.z0 (the floor: the caboose's interior is not
--   live yet, so there is no `g` to read a deckZ off) to the lintel spec.z1.
function Door.doorwayOutline(pose, g, spec, out)
    if not (pose and spec) then return nil end
    if Door.isSwing(spec) then
        local c, h, z1 = tonumber(spec.c), tonumber(spec.half), tonumber(spec.z1)
        local z0 = tonumber(spec.z0) or tonumber(g and g.deckZ)
        if not (c and h and z1 and z0) then return nil end
        out = out or {}
        local fx, fy = pose.dirX or 1, pose.dirY or 0
        local bx, by, bz = pose.x or 0, pose.y or 0, pose.z or 0
        -- along w: (fy, -fx) per tile (RR_CarInterior's +w)
        local x0, y0 = bx + c * fx - h * fy, by + c * fy + h * fx
        local x1, y1 = bx + c * fx + h * fy, by + c * fy - h * fx
        out[1], out[2], out[3] = x0, y0, bz + z0
        out[4], out[5], out[6] = x0, y0, bz + z1
        out[7], out[8], out[9] = x1, y1, bz + z1
        out[10], out[11], out[12] = x1, y1, bz + z0
        return out
    end
    if not g then return nil end
    local d = Door.doorwayFor(g, spec)
    local w, z0, z1 = d and tonumber(d.wOut), tonumber(g.deckZ), d and tonumber(d.z1)
    if not (w and z0 and z1) then return nil end
    local c, h = d.c or 0, d.half or 0
    return quad(pose, c - h, c + h, (spec.side or 1) * w, z0, z1, out or {})
end

-- outlineStrength(alpha) -> 0..1: how strongly the contour is drawn over a door drawn at `alpha`
-- (nothing while the door itself is drawn; all of it once it has dissolved)
function Door.outlineStrength(alpha)
    local s = 1 - (tonumber(alpha) or 1)
    if s < Door.C.OUTLINE_MIN then return 0 end
    if s > 1 then return 1 end
    return s
end

--------------------------------------------------------------------------
-- THE DOOR ON A SERVER (step 5a, 2026-09-27, ROLLING_STOCK_DESIGN part XII, audit D1-D8). The
-- server owns where each door is GOING (the target `t`); every process slides its own `f` toward
-- it with `step` -- the slide is a picture, and a 1.1 s picture needs no wire. What crosses:
--
--   bits(u) -> the targets as one number, bit 1 = the side -1 door is open, bit 2 = the side +1
--              one; nil when both are shut (ABSENT on the wire and in a packet = both shut, the
--              protocol's grammar -- a car nobody has opened costs nothing)
--   applyBits(u, bits, instant) -> true when a target moved. `instant` puts the door there with no
--              slide (the first time a process learns a car: a load, a join, a rebuilt unit)
--   writeMd(md, u) / readMd(md, u) -- rrDoorL / rrDoorR, the keys singleplayer has saved since
--              2026-09-24: 1 open, absent closed. One format in both modes.
--   drawnPose(p, flipped, out) -> a car's DRAWN pose: a car taken on the other way round (u.f)
--              faces back. RR_CarDoorClient's and the server's reach test measure in it.
--   REFUSALS / refusal(s) -> the first reason, in order, a door may not be moved:
--              s.inCab (he is seated in a cab -- (AQ): a job outside is done outside), s.moving
--              (the car is not standing), s.far (he is not at that door). Asked by the client
--              for its halo and its greyed menu line, and by the SERVER, which is the authority.
--------------------------------------------------------------------------
-- (A hinged door is addressed by the same `side`: on the caboose the FRONT door is -1, bit 1,
-- rrDoorL, and the REAR +1, bit 2, rrDoorR -- owner, 2026-10-08. The key names lie on a caboose;
-- they are a save format, and a second pair of keys bought nothing.)
Door.BIT = { [-1] = 1, [1] = 2 }

function Door.bits(u)
    local n = 0
    for _, spec in ipairs(Door.list(u and u.kind) or {}) do
        local s = u.doors and u.doors[spec.side]
        if s and s.t == 1 then n = n + (Door.BIT[spec.side] or 0) end
    end
    return (n ~= 0) and n or nil
end

function Door.applyBits(u, bits, instant)
    local specs = Door.list(u and u.kind)
    if not specs then return false end
    bits = math.floor(tonumber(bits) or 0)
    local changed = false
    for _, spec in ipairs(specs) do
        local b = Door.BIT[spec.side] or 0
        local want = (b > 0 and math.floor(bits / b) % 2 == 1) and 1 or 0
        local s = Door.state(u, spec.side)
        if s.gone then want = 1 end                  -- a doorway with no door stays open (phase 8)
        if s.t ~= want then s.t = want; changed = true end
        if instant then s.f = want end
    end
    return changed
end

function Door.writeMd(md, u)
    -- nothing is known before the doors were read or set: never write "shut" over a saved "open"
    if type(md) ~= "table" or not (u and u.doors) then return false end
    for _, spec in ipairs(Door.list(u and u.kind) or {}) do
        local s = u.doors and u.doors[spec.side]
        md[Door.key(spec.side)] = (s and s.t == 1) and 1 or nil
        -- phase 8: the door's health, absent at its default (a whole factory door, present)
        local hp, max = Door.health(u, spec.side)
        local gone = s ~= nil and s.gone == true
        md[Door.HP_KEY[spec.side]] = (not gone and hp < max) and hp or nil
        md[Door.MAX_KEY[spec.side]] = (max ~= Door.C.FACTORY_HP) and max or nil
        md[Door.GONE_KEY[spec.side]] = gone and 1 or nil
    end
    return true
end

function Door.readMd(md, u)
    if type(md) ~= "table" then return false end
    for _, spec in ipairs(Door.list(u and u.kind) or {}) do
        applyHealth(u, spec.side, md[Door.HP_KEY[spec.side]], md[Door.MAX_KEY[spec.side]],
                    md[Door.GONE_KEY[spec.side]] ~= nil)
        Door.restore(u, spec.side, md[Door.key(spec.side)])
    end
    return true
end

function Door.drawnPose(p, flipped, out)
    if not (p and p.x) then return nil end
    out = out or {}
    out.x, out.y, out.z = p.x, p.y, p.z or 0
    if flipped then out.dirX, out.dirY = -(p.dirX or 1), -(p.dirY or 0)
    else out.dirX, out.dirY = p.dirX or 1, p.dirY or 0 end
    return out
end

Door.REFUSALS = {
    { key = "inCab",  text = "IGUI_RR_Reject_InCab" },
    { key = "moving", text = "IGUI_RR_CarMovingIn" },
    { key = "far",    text = "IGUI_RR_CarDoorFar" },
    { key = "gone",   text = "IGUI_RR_CarDoorGone" },   -- phase 8: broken, nothing to shut
}
function Door.refusal(s)
    if not s then return nil end
    for _, r in ipairs(Door.REFUSALS) do
        if s[r.key] then return r.text, r.key end
    end
    return nil
end

print("[Railroader] RR_CarDoor.lua: loaded OK (a car's sliding and hinged doors)")

return Door
