--***********************************************************************
-- Railroader / RR_VanillaCars -- THE RULES OF REPLACING THE MAP'S VANILLA BOXCARS (pure).
--
-- ROLLING_STOCK_DESIGN Part XI (V-2c, owner 2026-09-24). The map's tile boxcars on our rails are
-- replaced ONCE per save by real cars. WHERE is data (RR_VanillaCarsData, generated offline by
-- tools/make_vanilla_cars.py from the map files); HOW is this file; DOING it is the adapter
-- client/Railroader/RR_VanillaCarsPlace.lua (singleplayer). No engine call here (hard rule 3).
--
--   square(step, s, k)      the world square at along-coordinate s, k columns in from the near rail
--   eachClear(step, fn)     every square of every clear box: fn(x, y, k, s, sourceIndex, deck)
--   span(step)              lo, hi along the line: the vanilla cars AND the targets
--   removable(name, D)      a sprite this replacement takes away (a car and what came with it)
--   moveable(name)          what a moveable tile becomes in the hold: { item = } or { sprite = }
--   doorsToOpen(car, sideIsNear)   which doors a census door state opens
--   lightest(loads)         the pool's next car: the least-loaded one
--   ready(facts)            nil = go, or the reason to wait
--***********************************************************************

RR = RR or {}
local V = {}
RR.VanillaCars = V

-- world square of along-coordinate s, k columns in from the near rail (0 = the near rail; the
-- far side of a north-south track is -x, of an east-west one -y -- the camera is at +x +y)
function V.square(step, s, k)
    if step.axis == "y" then return step.line - k, s end
    return s, step.line - k
end

-- eachClear(step, fn): every square of every clear box, once, in source order. `deck` is true on
-- the rows of the car itself (a..b), false on its end-wall row (b+1) -- loot is only on the deck.
function V.eachClear(step, fn)
    for i, box in ipairs(step.clear or {}) do
        local src = step.sources and step.sources[i]
        local a, b, k0, k1 = box[1], box[2], box[3], box[4]
        for s = a, b do
            for k = k0, k1 do
                local x, y = V.square(step, s, k)
                fn(x, y, k, s, i, src ~= nil and s <= src.b)
            end
        end
    end
end

local function along(step, c) return step.axis == "y" and c.y or c.x end

-- span(unit, pitch) -> lo, hi: the along-extent of everything a conversion unit touches -- the
-- vanilla cars it clears and its new cars, couplers included (half a pitch past their centres)
function V.span(step, pitch)
    local lo, hi = nil, nil
    local function take(v)
        if lo == nil or v < lo then lo = v end
        if hi == nil or v > hi then hi = v end
    end
    for _, box in ipairs(step.clear or {}) do take(box[1]); take(box[2] + 1) end
    local h = (pitch or 0) * 0.5
    for _, c in ipairs(step.cars or {}) do take(along(step, c) - h); take(along(step, c) + h) end
    return lo, hi
end

function V.removable(name, D)
    if type(name) ~= "string" then return false end
    if D.REMOVE_EXACT and D.REMOVE_EXACT[name] then return true end
    for _, p in ipairs(D.REMOVE_PREFIX or {}) do
        if name:sub(1, #p) == p then return true end
    end
    return false
end

-- A RAIL PIECE, as a splice replaces it: the plain track (industry_railroad_01_), the turnout
-- sheets (_03_, _04_). Nothing of the car (_05_) -- that is removable() above.
V.RAIL_PREFIX = { "industry_railroad_01_", "industry_railroad_03_", "industry_railroad_04_" }
function V.isRailPiece(name)
    if type(name) ~= "string" then return false end
    for _, p in ipairs(V.RAIL_PREFIX) do
        if name:sub(1, #p) == p then return true end
    end
    return false
end

-- eachSplice(step, fn): fn(x, y, pieces) for every splice square of a unit -- a turnout the clearing
-- uncovers (owner, 2026-09-25, Valley Station s45). `pieces` is the list of sprites the square must
-- carry after it (possibly empty: the square is left bare, as the map draws it at the template).
function V.eachSplice(step, fn)
    for _, e in ipairs(step.splice or {}) do
        local pieces = {}
        for i = 3, #e do pieces[#pieces + 1] = e[i] end
        fn(e[1], e[2], pieces)
    end
end

-- WHAT A MOVEABLE TILE BECOMES, exactly as vanilla makes it when a player picks the tile up
-- (ISMoveableSpriteProps:instanceItem): a tile with CustomItem is that item; any other is
-- "Moveables.<sprite>" reading its own sprite (weight = PickUpWeight / 10). A tile stacked on
-- another (StackReplaceTileOffset = -1: _9 on _8, _11 on _10) is picked up as the tile it sits on.
V.MOVE = {
    industry_01_22 = { item = "Base.Mov_OrangeBarrel" },     -- CustomItem=Base.Mov_OrangeBarrel
    industry_01_23 = { item = "Base.Mov_OrangeBarrel" },
    vegetation_farm_01_8  = { sprite = "vegetation_farm_01_8" },    -- Single Stacked Hay
    vegetation_farm_01_9  = { sprite = "vegetation_farm_01_8" },    -- ...on top of another
    vegetation_farm_01_10 = { sprite = "vegetation_farm_01_10" },   -- Double Stacked Hay
    vegetation_farm_01_11 = { sprite = "vegetation_farm_01_10" },   -- ...on top of another
}
function V.moveable(name) return V.MOVE[name or ""] end

-- doorsToOpen(car, sideIsNear) -- which doors a census door state opens. `sideIsNear[side]` says whether the
-- door on that side faces the camera for this car as it stands; "o2" opens both, "o1" the near
-- one, anything else neither. Returns { [side] = true } for the doors to open.
function V.doorsToOpen(car, sideIsNear)
    local out = {}
    for side, isNear in pairs(sideIsNear) do
        if (isNear and car.near) or ((not isNear) and car.far) then out[side] = true end
    end
    return out
end

-- lightest(loads) -> the index of the least-loaded car (the hay pool fills them evenly)
function V.lightest(loads)
    local best, bw = 1, nil
    for i, w in ipairs(loads) do
        if bw == nil or w < bw then best, bw = i, w end
    end
    return best
end

-- ready(f) -> nil to go, or why not. The facts are the adapter's:
--   f.done        this step is done (or skipped)
--   f.waitFor     the id of an `after` step not done yet, or nil
--   f.unloaded    count of the step's squares not loaded
--   f.player      a player stands in the step's footprint
--   f.ours        one of our trains or cuts stands in the target footprint
function V.ready(f)
    if f.done then return "done" end
    if f.waitFor then return tostring(f.waitFor) .. " must come first" end
    if (f.unloaded or 0) > 0 then return string.format("%d square(s) not loaded", f.unloaded) end
    if f.player then return "a player stands in it" end
    if f.ours then return "one of our trains or cuts stands on the target" end
    return nil
end

return V
