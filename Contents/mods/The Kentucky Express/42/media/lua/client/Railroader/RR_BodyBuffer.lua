--***********************************************************************
-- Railroader / RR_BodyBuffer -- A CAR'S HIDDEN BODY BUFFER (owner, 2026-10-15).
--
-- Zombies killed on a car's floor LIE there while the car stands; the moment it moves off they go into
-- a buffer nobody can open, and when it stands again each comes back where it lay (RR_CarBoarders.stowBody
-- / unstowBodies). The caboose keeps its buffer on its containers anchor (RR_CabooseFixClient.bodiesFor).
-- A BOXCAR has no such object -- its hold's anchor hands its containers to the sections BY POSITION, and a
-- foreign container there would be handed to a section -- so this file keeps one of its own:
--
--   * ONE hidden IsoObject per car, tag `rrBodyBuf` = car id, carrying ONE container of type `rrbodies`
--     (both SAVE FORMATS); its tile in the car's animal modData (rrBodyX/Y/Z).
--   * Made only when there is something to put in it, and REMOVED when it is emptied -- a car with no
--     bodies aboard costs nothing; one with bodies drags it along (follow, on a leash of LEASH tiles, so
--     it is on loaded ground when the car stops).
--   * Hidden (setDoRender false -- not serialized, so re-hidden on adoption), out of every loot panel
--     (isOurs, asked by RR_CarHold's filter), and a sledgehammer cannot touch it (RR_DestroyGuard).
--   * ItemContainer.AddItem asks no capacity: any number of bodies.
--   * Singleplayer only (on a server the hold and the corpses are the server's).
--
--   RR.BodyBuffer.enabled    live knob
--   RR.BodyBuffer.report()   the buffers this session knows of
--***********************************************************************

RR = RR or {}
local BB = RR.BodyBuffer or {}
RR.BodyBuffer = BB

BB.enabled = true
BB.TAG = "rrBodyBuf"                    -- SAVE FORMAT
BB.TYPE = "rrbodies"                    -- SAVE FORMAT
BB.MD_X, BB.MD_Y, BB.MD_Z = "rrBodyX", "rrBodyY", "rrBodyZ"
BB.SPRITE = "industry_railroad_05_54"   -- the cab locker's: bare attachedFloor, nothing else
BB.LEASH = 20                           -- tiles behind the car before it is carried on
BB.objs = BB.objs or {}                 -- car id -> { obj, x, y, z }
BB.counts = BB.counts or { made = 0, removed = 0, carried = 0, adopted = 0 }

local function say(fmt, ...) print("[Railroader] body buffer: " .. string.format(fmt, ...)) end

local function sqAt(x, y, z)
    local cell = getCell()
    return cell and cell:getGridSquare(x, y, z) or nil
end
local function hide(o) pcall(function() o:setDoRender(false) end) end
local function tagOf(o)
    local ok, v = pcall(function() return o:getModData()[BB.TAG] end)
    return ok and v or nil
end
local function carMd(u)
    if not u then return nil end
    if RR.Cars and RR.Cars.mdOf then return RR.Cars.mdOf(u) end
    if not u.animal then return nil end
    local md = nil
    pcall(function() md = u.animal:getModData() end)
    return md
end
local function mdGet(u, k)
    local md = carMd(u)
    return md and md[k] or nil
end
local function mdSet(u, k, v)
    local md = carMd(u)
    if md then md[k] = v end
end
local function find(sq, id)
    if not sq then return nil end
    local objs = sq:getObjects()
    for k = 0, objs:size() - 1 do
        local o = objs:get(k)
        if tagOf(o) == id then return o end
    end
    return nil
end
local function alive(e)
    return e and e.obj and RR.WorldObj and RR.WorldObj.alive(nil, e.obj)
end
local function containerOf(o)
    local c = o:getContainer()
    if c and c:getType() == BB.TYPE then return c end
    return nil
end

function BB.isOurs(c)
    if not c then return false end
    local ok, t = pcall(function() return c:getType() end)
    return ok and t == BB.TYPE
end

-- the tile a car's buffer was saved on, or nil
local function savedTile(u)
    local x, y, z = tonumber(mdGet(u, BB.MD_X)), tonumber(mdGet(u, BB.MD_Y)), tonumber(mdGet(u, BB.MD_Z))
    if x and y and z then return x, y, z end
    return nil
end

-- adopt(car) -> entry, or false while its saved ground is not loaded, or nil when it has none
local function adopt(car)
    local id = car.id
    local e = BB.objs[id]
    if alive(e) then return e end
    BB.objs[id] = nil
    local x, y, z = savedTile(car.u)
    if not x then return nil end
    local sq = sqAt(x, y, z)
    if not sq then return false end
    local o = find(sq, id)
    if not o then
        mdSet(car.u, BB.MD_X, nil); mdSet(car.u, BB.MD_Y, nil); mdSet(car.u, BB.MD_Z, nil)
        return nil
    end
    hide(o)
    e = { obj = o, x = x, y = y, z = z }
    BB.objs[id] = e
    BB.counts.adopted = BB.counts.adopted + 1
    return e
end

-- get(car, make) -> the car's buffer container (made at its centre tile when `make`), or nil
function BB.get(car, make)
    if not (BB.enabled and car and car.id ~= nil and car.pose) then return nil end
    if RR.MPClient then return nil end
    local e = adopt(car)
    if e == false then return nil end
    if e then return containerOf(e.obj) end
    if not make then return nil end
    local x, y, z = math.floor(car.pose.x), math.floor(car.pose.y), math.floor((car.pose.z or 0) + 0.001)
    local sq = sqAt(x, y, z)
    if not sq then return nil end
    local o, c = nil, nil
    local ok, err = pcall(function()
        o = IsoObject.new(sq, BB.SPRITE, BB.SPRITE)          -- THREE arguments (hard rule 1)
        o:getModData()[BB.TAG] = car.id
        c = ItemContainer.new(BB.TYPE, sq, o)
        c:setExplored(true)
        c:setSourceGrid(sq)
        o:setContainer(c)
        o:setDoRender(false)
        sq:AddTileObject(o)
    end)
    if not (ok and o and c) then say("could not make car %s's buffer -- %s", tostring(car.id), tostring(err)); return nil end
    hide(o)
    BB.objs[car.id] = { obj = o, x = x, y = y, z = z }
    mdSet(car.u, BB.MD_X, x); mdSet(car.u, BB.MD_Y, y); mdSet(car.u, BB.MD_Z, z)
    BB.counts.made = BB.counts.made + 1
    return c
end

-- release(car): the buffer emptied -- the object goes (only if it really is empty)
function BB.release(car)
    local e = adopt(car)
    if not e then return false end
    local c = containerOf(e.obj)
    if c and c:getItems():size() > 0 then return false end
    local sq = sqAt(e.x, e.y, e.z)
    if RR.WorldObj and RR.WorldObj.remove(sq, e.obj) then
        BB.objs[car.id] = nil
        mdSet(car.u, BB.MD_X, nil); mdSet(car.u, BB.MD_Y, nil); mdSet(car.u, BB.MD_Z, nil)
        BB.counts.removed = BB.counts.removed + 1
        return true
    end
    return false
end

-- follow(car): carry a buffer with bodies in it on behind the car, LEASH tiles at most. A car further
-- than EDGE_R from the player (a car far down a long train -- the window is +-52 tiles round the PLAYER)
-- keeps its buffer EDGE_R from him toward the car, moved after him on a leash of EDGE_GAIN: RR_Hold.followTile,
-- the one rule the hold's anchor and the caboose's followers ask too (Drew's report, 2026-10-26: the
-- caboose's cabinets stayed in a chunk the car never stood in again).
local function sqLoaded(x, y, z) return sqAt(x, y, z) ~= nil end
BB.counts.edges = BB.counts.edges or 0
function BB.follow(car)
    local e = BB.objs[car.id]
    if not alive(e) then return end
    local cx, cy, cz = math.floor(car.pose.x), math.floor(car.pose.y), math.floor((car.pose.z or 0) + 0.001)
    local x, y, z, mode = cx, cy, cz, "car"
    local H = RR.Hold
    if H and H.followTile then
        local px, py, pz = nil, nil, nil
        pcall(function() local p = getPlayer(); px, py, pz = p:getX(), p:getY(), p:getZ() end)
        x, y, z, mode = H.followTile(cx, cy, cz, px, py, pz, car.standing == false, car.close == true, sqLoaded, e.x, e.y)
        if not x then return end
        if mode == "edge" and not H.edgeLagging(e.x, e.y, e.z, x, y, z) then return end
    end
    if mode ~= "edge" and math.abs(x - e.x) <= BB.LEASH and math.abs(y - e.y) <= BB.LEASH and z == e.z then return end
    local to, from = sqAt(x, y, z), sqAt(e.x, e.y, e.z)
    if not (to and from) then return end
    local ok = pcall(function()
        from:RemoveTileObject(e.obj)
        e.obj:setSquare(to)
        local c = containerOf(e.obj)
        if c then c:setSourceGrid(to) end
        to:AddTileObject(e.obj)
    end)
    if not ok then return end
    hide(e.obj)
    e.x, e.y, e.z = x, y, z
    mdSet(car.u, BB.MD_X, x); mdSet(car.u, BB.MD_Y, y); mdSet(car.u, BB.MD_Z, z)
    BB.counts.carried = BB.counts.carried + 1
    if mode == "edge" then BB.counts.edges = BB.counts.edges + 1 end
end

-- followFar(rec, u, pose, moving): a buffer of a car the boarders do not look at (beyond RR_CarBoarders.REACH)
-- still has to ride while the car rolls, or it dies in a chunk behind the train
function BB.followFar(rec, u, pose, moving)
    if not (u and BB.objs[u.id] and pose) then return end
    BB.follow({ id = u.id, u = u, rec = rec, pose = pose, standing = not moving })
end

-- adoptAll(cars): a saved buffer is hidden as soon as its ground is there (doRender is not serialized)
function BB.adoptAll(cars)
    for _, car in ipairs(cars) do
        if not BB.objs[car.id] and savedTile(car.u) then adopt(car) end
    end
end

function BB.report()
    local n = 0
    for _ in pairs(BB.objs) do n = n + 1 end
    print(string.format("[Railroader] body buffer: enabled=%s, buffers known %d; made %d, removed %d, carried %d (of which kept with the player, the car far: %d), adopted %d",
        tostring(BB.enabled), n, BB.counts.made, BB.counts.removed, BB.counts.carried, BB.counts.edges or 0, BB.counts.adopted))
    for id, e in pairs(BB.objs) do
        local c = e.obj and containerOf(e.obj)
        print(string.format("  car %s: at %d,%d,%d, %d body(ies), alive=%s", tostring(id), e.x, e.y, e.z,
            c and c:getItems():size() or -1, tostring(alive(e))))
    end
end

print("[Railroader] RR_BodyBuffer.lua: loaded OK (a car's hidden body buffer)")
return BB
