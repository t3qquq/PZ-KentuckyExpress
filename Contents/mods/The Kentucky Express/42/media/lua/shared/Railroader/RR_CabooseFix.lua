--***********************************************************************
-- Railroader / RR_CabooseFix  --  the caboose's furniture that WORKS (Task 3.F phase 4), pure rules
--
-- docs/ROLLING_STOCK_DESIGN.md part XIII (what is inside) and §16.9 (spike S-CB1 and the owner's
-- decisions, 2026-10-09). The furniture is drawn by the car's own mesh; what makes a piece work is a
-- HIDDEN VANILLA OBJECT of the class that does the job, on the level-0 square under the piece while
-- the car STANDS (doRender false, tagged `rrFix` -- a save format), and vanilla builds its menu itself:
--   * a right-click on the drawn piece is a RAY (IsoUtils.XToIso adds 3*z to x and y, so in the car's
--     frame u and w are linear in the height along the cursor) tested against BOXES of the piece's own
--     mesh (`fixtureBoxes`, every connected component of the furniture, measured off the delivery); the
--     box hit highest is the one drawn in front -- and its piece's object is put into worldobjects;
--   * Rest / Sleep skip vanilla's walk to the piece (a path over level-0 squares walks him into the
--     wall) and start in place;
--   * vanilla's moveable machinery (Pick up, Disassemble, Rotate) is told the objects are not moveable.
-- The CONTAINERS (two cabinets, the fridge) are not on the laid objects: they live on ONE hidden
-- anchor that follows the car standing or rolling, the cab locker's mechanism, so they are reachable
-- on the move (§16.3). The STOVE is a hidden vanilla IsoFireplace that follows the car the same way
-- (standing, aboard, or burning) and the SINK's tank is a FluidContainer on that anchor (second pass,
-- 2026-10-11). Engine-free: the adapter is client/RR_CabooseFixClient.lua.
--***********************************************************************

require("Railroader/RR_Consist")

RR = RR or {}
local F = {}
RR.CabooseFix = F

F.TAG      = "rrFix"       -- a laid object's modData: "<car animal id>:<fixture key>" (SAVE FORMAT)
F.BOX_TAG  = "rrFixBox"    -- the containers' anchor: the car's animal id (SAVE FORMAT)

F.C = {
    SETTLE  = 1.0,     -- s standing before the pieces are laid (a stop at a switch costs nothing)
    V_STAND = 0.05,    -- m/s: standing
    BOX_PAD = 0.03,    -- tiles/levels added round every click box: a thin leg is still clickable
    SLACK   = 1,       -- tiles: the anchor is moved once it is further than this from the car's tile
    LEASH   = 20,      -- tiles: ...and a rolling car nobody is aboard drags it this far behind before it moves
}

--------------------------------------------------------------------------
-- the kind's numbers
--------------------------------------------------------------------------
local function def(kind)
    local K = RR.Consist and RR.Consist.KINDS and RR.Consist.KINDS[kind or ""]
    return K
end
function F.fixtures(kind) local K = def(kind); return K and K.fixtures or nil end
function F.boxes(kind)    local K = def(kind); return K and K.fixtureBoxes or nil end
function F.lockers(kind)  local K = def(kind); return K and K.fixtureLockers or nil end
-- isLockerKey(kind, key): the click box `key` is a CONTAINER (a cabinet, the fridge) -- phase 9a: what a
-- connected client may click before the pieces (9b) reach it
function F.isLockerKey(kind, key)
    for _, s in ipairs(F.lockers(kind) or {}) do if s.key == key then return true end end
    return false
end
-- lockerSlots(lockers, types) -> slots, missing. WHICH CONTAINER OF THE ANCHOR IS WHICH LOCKER, by TYPE and
-- the order within a type, never by index (owner, 2026-10-20: four cupboards added to the caboose). An anchor
-- built before the cupboards carries [cabinet, cabinet, fridge, rrcbbodies]; the cupboards are appended
-- AFTER the body buffer, so an index map would hand cupboard 1 the bodies. `types` = the anchor's container
-- types in order (1-based); slots[i] = the container index (1-based) of lockers[i]; missing = the locker
-- indices with no container (to be added). Containers of a type no locker names (the body buffer) are skipped.
function F.lockerSlots(lockers, types)
    local used, slots, missing = {}, {}, {}
    for i, spec in ipairs(lockers or {}) do
        local found = nil
        for k, t in ipairs(types or {}) do
            if not used[k] and t == spec.type then found = k; break end
        end
        if found then used[found] = true; slots[i] = found else missing[#missing + 1] = i end
    end
    return slots, missing
end
-- listOrder(lockers, list) -> the locker indices in the loot panel's order: the keys `list` names first, in
-- its order, then every locker it does not name in definition order (a locker added later is never lost)
function F.listOrder(lockers, list)
    local out, seen = {}, {}
    for _, key in ipairs(list or {}) do
        for i, spec in ipairs(lockers or {}) do
            if spec.key == key and not seen[i] then out[#out + 1] = i; seen[i] = true; break end
        end
    end
    for i = 1, #(lockers or {}) do
        if not seen[i] then out[#out + 1] = i end
    end
    return out
end
function F.list(kind) local K = def(kind); return K and K.fixtureList or nil end
-- lockerOrdinal(lockers, i) -> n, of: locker i is the n-th of `of` lockers of its type (the loot panel's
-- "Cupboard 3"; a type with one locker gets no number)
function F.lockerOrdinal(lockers, i)
    local spec = lockers and lockers[i]
    if not spec then return nil, 0 end
    local n, of = 0, 0
    for k, s in ipairs(lockers) do
        if s.type == spec.type then
            of = of + 1
            if k <= i then n = n + 1 end
        end
    end
    return n, of
end
-- THE TOOLBOXES UNDER THE FRAME (owner, 2026-10-20): a locker with `outside` (its plan in the car frame,
-- RR_KindCB) is on the same anchor as the cabinets but is reached FROM THE GROUND beside its side of the
-- car, and never from the cabin. reachOutside(spec, u, w, dz) -> true when a man at (u, w) in the car's
-- drawn frame, dz levels above the car's z, can open it: on the box's side, no further than OUT_REACH_W
-- past its outer face (the hull clamp holds him ~0.5 tile beyond it), within OUT_REACH_U of its ends, and
-- on the ground (dz under OUT_DZ: a man on a platform or stair is aboard, not beside it).
F.C.OUT_REACH_W = 1.6
F.C.OUT_REACH_U = 0.8
F.C.OUT_DZ      = 0.25
function F.isOutside(spec) return spec ~= nil and spec.outside ~= nil end
function F.reachOutside(spec, u, w, dz)
    local o = spec and spec.outside
    if not (o and u and w) then return false end
    if math.abs(tonumber(dz) or 0) >= F.C.OUT_DZ then return false end
    local side = (o.w0 + o.w1 >= 0) and 1 or -1
    local wOut = math.max(math.abs(o.w0), math.abs(o.w1))
    local ws = w * side
    if ws < wOut or ws > wOut + F.C.OUT_REACH_W then return false end
    return u >= o.u0 - F.C.OUT_REACH_U and u <= o.u1 + F.C.OUT_REACH_U
end
function F.has(kind)
    local K = def(kind)
    return K ~= nil and (K.fixtures ~= nil or K.fixtureLockers ~= nil or K.fixtureStove ~= nil or K.fixtureTank ~= nil)
end

--------------------------------------------------------------------------
-- tags
--------------------------------------------------------------------------
function F.tagValue(carId, key) return tostring(carId) .. ":" .. tostring(key) end
function F.parseTag(v)
    if type(v) ~= "string" then return nil end
    local id, key = v:match("^(.-):(.+)$")
    if not id then return nil end
    return tonumber(id) or id, key
end

--------------------------------------------------------------------------
-- the click: slab(a, b, lo, hi, zlo, zhi) -> the z range where lo <= a + b*z <= hi, within
-- [zlo, zhi], or nil. hit(boxes, u0, w0, du, dw, pad) -> key, z: the box the ray crosses HIGHEST.
-- (u0, w0) is where the cursor's ray is at height 0 above the car's z, (du, dw) its change per level.
-- A box is { key, u0, u1, w0, w1, z0, z1 } (z in levels above the car's z).
--------------------------------------------------------------------------
function F.slab(a, b, lo, hi, zlo, zhi)
    if math.abs(b) < 1e-9 then
        if a < lo or a > hi then return nil end
        return zlo, zhi
    end
    local z1, z2 = (lo - a) / b, (hi - a) / b
    if z1 > z2 then z1, z2 = z2, z1 end
    if z1 > zlo then zlo = z1 end
    if z2 < zhi then zhi = z2 end
    if zlo > zhi then return nil end
    return zlo, zhi
end

function F.hit(boxes, u0, w0, du, dw, pad)
    pad = pad or F.C.BOX_PAD
    local bestKey, bestZ = nil, nil
    for _, bx in ipairs(boxes or {}) do
        local zlo, zhi = F.slab(u0, du, bx[2] - pad, bx[3] + pad, bx[6] - pad, bx[7] + pad)
        if zlo then zlo, zhi = F.slab(w0, dw, bx[4] - pad, bx[5] + pad, zlo, zhi) end
        if zlo and (not bestZ or zhi > bestZ) then bestKey, bestZ = bx[1], zhi end
    end
    return bestKey, bestZ
end

-- hits(boxes, u0, w0, du, dw, pad, out) -> { {key, z}, ... }: EVERY piece the ray crosses, one entry per
-- key at its highest crossing, front (highest) first; hits(...)[1] is hit(...). Owner, 2026-10-20: with
-- the caboose lying up-down on the screen the tall cabinet is drawn over the bunk, so the front piece alone
-- left the bunk unclickable -- the right-click menu now carries what stands behind it as well.
function F.hits(boxes, u0, w0, du, dw, pad, out)
    pad = pad or F.C.BOX_PAD
    out = out or {}
    for k = #out, 1, -1 do out[k] = nil end
    for _, bx in ipairs(boxes or {}) do
        local zlo, zhi = F.slab(u0, du, bx[2] - pad, bx[3] + pad, bx[6] - pad, bx[7] + pad)
        if zlo then zlo, zhi = F.slab(w0, dw, bx[4] - pad, bx[5] + pad, zlo, zhi) end
        if zlo then
            local found = false
            for _, e in ipairs(out) do
                if e.key == bx[1] then
                    found = true
                    if zhi > e.z then e.z = zhi end
                end
            end
            if not found then out[#out + 1] = { key = bx[1], z = zhi } end
        end
    end
    table.sort(out, function(a, b) return a.z > b.z end)
    return out
end

-- hitsAt(boxes, u, w, pad, out) -> { {key, z}, ... }: the same answer from a PLAN point (Task 3.G stage 2,
-- 2026-10-29). Under a 3D renderer the click is not a ray from the screen but the point its depth pick
-- landed on -- ON a piece's surface, so in plan inside that piece's box (BOX_PAD covers the face itself).
-- No height is known (the renderer's pick hands x, y only), so where boxes overlap in plan the one
-- whose TOP is highest goes first: it is the one standing over the others and the one the pick met. Over
-- the caboose's boxes that happens in exactly two places -- the sink stands on cupboards 1 and 2, and the
-- panel on the rear wall reaches 0.03 tile over the bunk's head -- and the suite pins that list, so a new
-- delivery that stacks something else says so. Same entry shape and order as hits(); the z is the top.
function F.hitsAt(boxes, u, w, pad, out)
    pad = pad or F.C.BOX_PAD
    out = out or {}
    for k = #out, 1, -1 do out[k] = nil end
    if u == nil or w == nil then return out end
    for _, bx in ipairs(boxes or {}) do
        if u >= bx[2] - pad and u <= bx[3] + pad and w >= bx[4] - pad and w <= bx[5] + pad then
            local found = false
            for _, e in ipairs(out) do
                if e.key == bx[1] then
                    found = true
                    if bx[7] > e.z then e.z = bx[7] end
                end
            end
            if not found then out[#out + 1] = { key = bx[1], z = bx[7] } end
        end
    end
    table.sort(out, function(a, b) return a.z > b.z end)
    return out
end

-- hitsAlong(boxes, u0, w0, du, dw, maxT, pad, out) -> { {key, z, t}, ... }: every piece a PLAN ray
-- (u0, w0) + t(du, dw), t in [0, maxT], crosses, NEAREST first (t = where it enters the padded box;
-- equal entries: the higher top first). The click under a 3D renderer's crosshair (Task 3.G, 2026-10-29):
-- no mouse pick is asked while the mouse looks, so the ray is the player's facing from where he stands,
-- with no pitch -- the first piece in front of him is the one he looks at. A piece he stands inside the
-- padded box of enters at t = 0. Same entry shape as hits(); z is the top.
function F.hitsAlong(boxes, u0, w0, du, dw, maxT, pad, out)
    pad = pad or F.C.BOX_PAD
    out = out or {}
    for k = #out, 1, -1 do out[k] = nil end
    if not (u0 and w0 and du and dw and maxT) then return out end
    for _, bx in ipairs(boxes or {}) do
        local tlo, thi = F.slab(u0, du, bx[2] - pad, bx[3] + pad, 0, maxT)
        if tlo then tlo, thi = F.slab(w0, dw, bx[4] - pad, bx[5] + pad, tlo, thi) end
        if tlo then
            local found = false
            for _, e in ipairs(out) do
                if e.key == bx[1] then
                    found = true
                    if tlo < e.t then e.t = tlo end
                    if bx[7] > e.z then e.z = bx[7] end
                end
            end
            if not found then out[#out + 1] = { key = bx[1], z = bx[7], t = tlo } end
        end
    end
    table.sort(out, function(a, b)
        if a.t ~= b.t then return a.t < b.t end
        return a.z > b.z
    end)
    return out
end

--------------------------------------------------------------------------
-- spriteFor(fx, pose) -> the sprite of a fixture laid under a car posed `pose` (the DRAWN frame).
-- A fixture with `sprites` = { S, E, N, W } and `faceU` (+1/-1: the way a sitter faces, along the
-- car) takes the one whose facing is nearest that direction in the world -- a chair's sprite is what
-- vanilla turns the sitter by. Otherwise its single `sprite`.
--------------------------------------------------------------------------
local FACING = { S = { 0, 1 }, E = { 1, 0 }, N = { 0, -1 }, W = { -1, 0 } }
function F.spriteFor(fx, pose)
    if not fx.sprites then return fx.sprite end
    local s = fx.faceU or 1
    local fxv, fyv = s * (pose.dirX or 1), s * (pose.dirY or 0)
    local best, bd = nil, nil
    for _, f in ipairs({ "S", "E", "N", "W" }) do
        local v = FACING[f]
        local d = fxv * v[1] + fyv * v[2]
        if fx.sprites[f] and (not bd or d > bd) then best, bd = fx.sprites[f], d end
    end
    return best or fx.sprite
end

--------------------------------------------------------------------------
-- plan(carId, kind, pose, toWorld) -> want: tag -> { tag, key, kind, sprite, x, y, z }
-- Every fixture of the kind on the level-0 square under its point (u, w). `toWorld(pose, u, w)` is
-- RR_CarInterior.toWorld (passed in, so this file needs nothing else loaded).
--------------------------------------------------------------------------
function F.plan(carId, kind, pose, toWorld, out)
    out = out or {}
    for k in pairs(out) do out[k] = nil end
    local list = F.fixtures(kind)
    if not (list and pose and pose.x and toWorld) then return out end
    local z = math.floor((tonumber(pose.z) or 0) + 0.001)
    local surf = F._surfSq or {}
    F._surfSq = surf
    for k in pairs(surf) do surf[k] = nil end
    for _, fx in ipairs(list) do
        local x, y = toWorld(pose, fx.u or 0, fx.w or 0)
        local sx, sy = math.floor(x), math.floor(y)
        -- a work surface is one object per SQUARE: two points of the counter on one square lay one
        local sk = (fx.kind == "surface") and (sx .. "," .. sy) or nil
        if not (sk and surf[sk]) then
            if sk then surf[sk] = true end
            local tag = F.tagValue(carId, fx.key)
            out[tag] = { tag = tag, key = fx.key, kind = fx.kind, sprite = F.spriteFor(fx, pose),
                         x = sx, y = sy, z = z }
        end
    end
    return out
end

--------------------------------------------------------------------------
-- reconcile(have, want, adds, drops): have/want are tag -> { x, y, z, sprite }. A tag laid on another
-- square or with another sprite is dropped and laid again.
--------------------------------------------------------------------------
local function same(a, b)
    return a.x == b.x and a.y == b.y and a.z == b.z and a.sprite == b.sprite
end
function F.reconcile(have, want, adds, drops)
    for tag, h in pairs(have) do
        local w = want[tag]
        if not w or not same(h, w) then drops[#drops + 1] = tag end
    end
    for tag, w in pairs(want) do
        local h = have[tag]
        if not h or not same(h, w) then adds[#adds + 1] = tag end
    end
    table.sort(adds); table.sort(drops)
end

--------------------------------------------------------------------------
-- standing(speed) / settled(restAt, now)
--------------------------------------------------------------------------
function F.standing(speed) return math.abs(tonumber(speed) or 0) < F.C.V_STAND end
function F.settled(restAt, now) return restAt ~= nil and now - restAt >= F.C.SETTLE end

--------------------------------------------------------------------------
-- anchorPlan(cur, tile, slack) -> "keep" | "move" | "create": the containers' anchor follows the car's
-- tile (cur = the tile it stands on, nil = none known).
--------------------------------------------------------------------------
function F.anchorPlan(cur, tile, slack)
    if not tile then return "keep" end
    if not cur then return "create" end
    slack = slack or F.C.SLACK
    if cur.z ~= tile.z or math.abs(cur.x - tile.x) > slack or math.abs(cur.y - tile.y) > slack then
        return "move"
    end
    return "keep"
end

-- followSlack(standing, close) -> how far a follower (the containers' anchor, the stove) may lag:
--   * NONE while the car stands -- it is put on its own square exactly (the sink's Drink/Fill/Wash
--     compare the anchor square's building with his, and a tile off may be outside the cabin's room);
--   * SLACK while somebody is aboard (or the stove burns) -- it is used on the move;
--   * the LEASH otherwise. A follower is NEVER left behind (owner, 2026-10-12: after a run the cabinets
--     and the fridge were empty). A rolling car with nobody aboard used to leave it standing to save the
--     moves; its chunk then unloaded behind the train, the code took the unloaded object for a lost one
--     and built an empty anchor, and the real one was taken for a duplicate on reload. The leash keeps it
--     within the loaded ground at one move per LEASH tiles.
function F.followSlack(standing, close)
    if standing then return 0 end
    if close then return F.C.SLACK end
    return F.C.LEASH
end

--------------------------------------------------------------------------
-- THE STOVE AND THE SINK (phase 4 second pass, owner 2026-10-11)
--------------------------------------------------------------------------
F.STOVE_TAG = "rrFixStove"   -- the stove's modData: the car's animal id (SAVE FORMAT)
function F.stove(kind) local K = def(kind); return K and K.fixtureStove or nil end
function F.tank(kind)  local K = def(kind); return K and K.fixtureTank or nil end

-- stoveTile(kind, pose, toWorld) -> { x, y, z }: the level-0 square under the stove
function F.stoveTile(kind, pose, toWorld)
    local s = F.stove(kind)
    if not (s and pose and pose.x and toWorld) then return nil end
    local x, y = toWorld(pose, s.u or 0, s.w or 0)
    return { x = math.floor(x), y = math.floor(y), z = math.floor((tonumber(pose.z) or 0) + 0.001) }
end

-- clickTarget(kind, key) -> "stove" | "tank" | "panel" | nil: what a click on the fixture box `key`
-- opens (the panel -- phase 5 -- is no object: its menu is the adapter's own, RR_CaboosePowerClient)
function F.clickTarget(kind, key)
    local s, t = F.stove(kind), F.tank(kind)
    if s and key == s.key then return "stove" end
    if t and key == t.key then return "tank" end
    local K = def(kind)
    local p = K and K.fixturePanel
    if p and key == p.key then return "panel" end
    return nil
end

--------------------------------------------------------------------------
-- THE STOVE ON THE MOVE, ON A SERVER (phase 9d, owner's decision 3 + 2026-10-15's "cold on a leash").
-- The real IsoFireplace burns only while the car STANDS where it was put; on the move the object rides
-- cold on the anchor's leash (its contents with it) and the FIRE is the car's record: lit and fuel, in
-- vanilla's own units -- fuel is MINUTES (IsoFireplace.fuelAmountMinutes), one burnt per game minute
-- while lit (IsoFireplace.update), out at zero. At the stop the record hands the fire back.
--   fireRead(md) -> fs | nil      fireWrite(md, fs)      fireBurn(fs, hours) -> burnt minutes
-- SAVE FORMAT on the car's animal: rrCbStoveV (1 while the record owns the fire), rrCbStoveLit (1),
-- rrCbStoveFuel (minutes). Absent = the object owns it.
--------------------------------------------------------------------------
F.FIRE_V, F.FIRE_LIT, F.FIRE_FUEL = "rrCbStoveV", "rrCbStoveLit", "rrCbStoveFuel"
function F.fireRead(md)
    if type(md) ~= "table" and type(md) ~= "userdata" then return nil end
    if tonumber(md[F.FIRE_V]) ~= 1 then return nil end
    local fuel = math.max(0, math.floor(tonumber(md[F.FIRE_FUEL]) or 0))
    return { lit = tonumber(md[F.FIRE_LIT]) == 1 and fuel > 0, fuel = fuel, acc = 0 }
end
function F.fireWrite(md, fs)
    if not md then return end
    if fs then
        md[F.FIRE_V] = 1
        md[F.FIRE_LIT] = fs.lit and 1 or nil
        md[F.FIRE_FUEL] = math.max(0, math.floor(fs.fuel or 0))
    else
        md[F.FIRE_V], md[F.FIRE_LIT], md[F.FIRE_FUEL] = nil, nil, nil
    end
end
-- fireBurn(fs, hours): vanilla's arithmetic -- the minutes accumulated, whole ones burnt, out at zero
function F.fireBurn(fs, hours)
    if not (fs and fs.lit) then return 0 end
    hours = tonumber(hours) or 0
    if hours <= 0 then return 0 end
    fs.acc = (fs.acc or 0) + hours * 60
    local m = math.floor(fs.acc)
    if m <= 0 then return 0 end
    fs.acc = fs.acc - m
    local used = math.min(m, fs.fuel or 0)
    fs.fuel = (fs.fuel or 0) - used
    if fs.fuel <= 0 then fs.fuel, fs.lit, fs.acc = 0, false, 0 end
    return used
end
-- fireRadius(fuel) -> vanilla's light and heat radius of a burning stove: (int)Lerp(1, 8, min(fuel,60)/60)
function F.fireRadius(fuel)
    local t = math.min(math.max(tonumber(fuel) or 0, 0), 60) / 60
    return math.floor(1 + 7 * t)
end
-- fuelForRadius(r) -> the least fuel a stove of that radius has (a client knows only the radius, `cb.t`)
function F.fuelForRadius(r)
    r = tonumber(r) or 0
    if r <= 1 then return 1 end
    return math.ceil((r - 1) * 60 / 7)
end

print("[Railroader] RR_CabooseFix loaded (the caboose's working furniture -- Task 3.F phase 4)")
