--***********************************************************************
-- Railroader / RR_VanillaCarsWork -- THE MAP'S VANILLA BOXCARS BECOME OURS (both modes).
--
-- ROLLING_STOCK_DESIGN Part XI (owner 2026-09-24/25). The adapter over the pure RR_VanillaCars
-- and the generated table RR_VanillaCarsData (tools/make_vanilla_cars.py).
--
-- ONE DEFINITION, TWO BINDINGS (step 5e, 2026-09-28, audit V1-V5). This file was
-- client/RR_VanillaCarsPlace.lua; it is shared now and does NOTHING until a process binds `VP.io`
-- and registers VP.onTick / VP.onLoadSquare: client/RR_VanillaCarsPlace.lua in singleplayer,
-- server/RR_ServerVanillaCars.lua on a dedicated server (owner's decision 12.4.6: always, as in
-- singleplayer, whoever of the players comes near). What differs between the two is only WHO the
-- players are and WHAT makes a cut, joins two, holds the loot and tells the clients -- VP.io:
--   blocked() players() fillPlayer(u) spawnStanding(spec) join(front, back) cuts()
--   holdContainers(cu) addItem(c, item) tellAdd(obj) doorOpened(cu, side) changed(cut)
--
-- ONE CAR AT A TIME (owner, 2026-09-25). A conversion UNIT is one new car and every vanilla car
-- its body will stand over -- not a whole string: a string waited for its far end to stream in
-- (up to 77 tiles of it) and the player saw vanilla cars for a minute. Each car stands as a cut
-- of its own and is JOINED (RR_Cuts.join) to the neighbours of its planned cut that already
-- stand, so the last one leaves exactly the planned cut. A vanilla car's loot goes into the new
-- car that clears it first -- often its own, sometimes a neighbour (owner accepted). Irvington is
-- one unit of three cars (its hay is pooled; one car taking two flats would overflow). A lone
-- flat no new car stands over is a unit with no car: it only clears.
--
-- ONCE PER SAVE, EVERY SAVE. RR_World.rrVanillaCars[unit id] = "done" | "skipped", set in the
-- tick the car is made and never unset. The car's animal carries rrVanCut / rrVanJ (its planned
-- cut and its place in it) so a neighbour converted later -- after a reload too -- finds it.
--
-- WHEN (owner, 2026-09-25: "when its NEAR edge comes into view, not its centre"). Once a second,
-- for each unit not done near a player: the square under each of its new cars' centres is loaded
-- (the one square the engine needs -- addAnimal; a unit with no car needs any one of its squares);
-- no player stands in its footprint; none of OUR units overlaps its new cars (a neighbour of the
-- same planned cut stands exactly coupler to coupler and does not). It no longer waits for the
-- FAR end of every vanilla car it clears -- that was up to 25 tiles past the near edge, and the
-- player watched vanilla cars on screen while it streamed in. What is loaded is cleared at once;
-- the rest is FINISHED as it loads: a loaded square is noticed on Events.LoadGridsquare and
-- worked in the next tick, before it is drawn, and a pass once a second catches anything missed.
-- The unit is "partial" until every square it clears is loaded and finished. Nothing extra is
-- saved for that: "finished" is read off the world (no car tile on it, a floor, the splice in
-- place), so a reload simply carries on. A unit whose LOADED squares carry no vanilla tile waits
-- until ALL of them are loaded before it is SKIPPED (the map lost that car) -- the vanilla car may
-- simply be in the part not loaded yet. A unit whose new car stands over nothing vanilla (it is
-- longer than the string it replaces) waits for a unit of its group to be done, and is skipped
-- only when every unit of its group that clears something was. The wait is said in the log once
-- per reason, and the conversion line says how long it waited.
--
-- NO LOOT ON THE GROUND (owner, 2026-09-25). What the vanilla cars held goes into the new car of
-- the unit that clears it; what does not fit, or a unit with no car of its own, goes into the
-- nearest of our cars with room within LOOT_REACH; what fits nowhere is NOT made (counted as
-- `lost` and said in the log). Loot found on a square finished later goes the same way.
--
-- HOW, IN ONE TICK, IN THIS ORDER (load-bearing): 1. the car(s) stand (RR_Cuts.spawnStanding;
-- a failure touches no tile); 2. the loot is taken (a crate that never rolled its loot rolls it
-- first); 3. the tiles go (a whitelist); 4. a square left with no floor gets its column's ground
-- and rail, and 4a. a turnout the clearing uncovers is spliced (every rail piece on the square
-- replaced by the pieces the generator copied off a whole turnout -- Valley Station s45, where the
-- mapper laid a flat car over the frog); 5. the doors, as a saved state; 6. the hold(s) are loaded -- AFTER the clearing, a
-- hold's anchor is an industry_railroad_05_54 tile; 7. joined to standing neighbours; 8. done.
--
-- WHERE: whichever process bound VP.io (singleplayer, or a dedicated server -- never a connected client).
--
--   RR.VanillaCarsPlace.report()        every unit: done / skipped / waiting, and why
--   RR.VanillaCarsPlace.convertNow(id)  -debug only: convert that unit now (the checks still apply)
--   RR.VanillaCarsPlace.enabled         live knob (false = convert nothing)
--***********************************************************************

RR = RR or {}
local VP = {}
RR.VanillaCarsPlace = VP

VP.enabled = true
VP.CHECK_EVERY = 60        -- ticks between two looks
VP.NEAR = 80               -- tiles: a unit this close to a player is looked at
VP.MD_TAG, VP.KEY = "RR_World", "rrVanillaCars"
VP.MD_CUT, VP.MD_J = "rrVanCut", "rrVanJ"
-- the columns (in from the near rail) a player must not stand in: the vanilla deck (0..3) and the
-- new car's hull, which stands on the near rail and reaches about a tile and a half east of it
VP.PLAYER_K0, VP.PLAYER_K1 = -1, 3
VP.OVERLAP_SLACK = 0.5     -- tiles: how far two bodies may overlap and still count as touching
VP.LOOT_REACH = 60         -- tiles: our cars this close take what the unit's own car cannot
VP.stats = { converted = 0, skipped = 0, items = 0, lost = 0, cleared = 0, laid = 0, joined = 0,
             finished = 0, spliced = 0, intoTrain = 0 }
VP.queue = {}              -- squares loaded since the last tick that a partial unit clears
VP.why = {}                -- unit id -> the last reason it waited (report)
VP.whyKind = {}            -- unit id -> that reason with its numbers folded (said in the log once)
VP.firstSeen = {}          -- unit id -> ms it was first looked at (the log says how long it waited)

local function V() return RR.VanillaCars end
local function D() return RR.VanillaCarsData end

local function say(fmt, ...)
    if select("#", ...) > 0 then print("[Railroader] vanilla cars: " .. string.format(fmt, ...))
    else print("[Railroader] vanilla cars: " .. tostring(fmt)) end
end

local function nowMs()
    local t = 0
    pcall(function() t = getTimestampMs() end)
    return t or 0
end

-- the process's binding (VP.io); unbound = nothing happens
VP.io = VP.io or nil
local function io() return VP.io end
function VP.blocked()
    local b = io()
    if not (b and b.blocked) then return true end
    return b.blocked() == true
end

-- players() -> the players whose nearness counts here (singleplayer: one; a server: all online)
local noPlayers = {}
local function players()
    local b = io()
    return (b and b.players and b.players()) or noPlayers
end

function VP.state()
    local wd = nil
    pcall(function() wd = ModData.getOrCreate(VP.MD_TAG) end)
    if not wd then return nil end
    if type(wd[VP.KEY]) ~= "table" then wd[VP.KEY] = {} end
    return wd[VP.KEY]
end

local function sqAt(x, y, z)
    local sq = nil
    pcall(function() sq = getCell():getGridSquare(x, y, z) end)
    return sq
end

local function spriteOf(o)
    local n = nil
    pcall(function() n = o:getSpriteName() end)
    return n
end

local function mdOf(a)
    local md = nil
    if a then pcall(function() md = a:getModData() end) end
    return md
end

--------------------------------------------------------------------------
-- Geometry of a unit, along its line.
--------------------------------------------------------------------------
-- across(u, x, y) -> k, along: the column in from the near rail and the along-coordinate
local function across(u, x, y)
    if u.axis == "y" then return u.line - x, y end
    return u.line - y, x
end

local function carAlong(u, c) return u.axis == "y" and c.y or c.x end

-- intervals(u) -> the along-intervals this unit's NEW bodies take (coupler to coupler); a unit
-- with no car takes the boxes it clears
local function intervals(u, out)
    out = out or {}
    for k in pairs(out) do out[k] = nil end
    local h = D().pitch * 0.5
    if #u.cars > 0 then
        for _, c in ipairs(u.cars) do out[#out + 1] = { carAlong(u, c) - h, carAlong(u, c) + h } end
    else
        for _, b in ipairs(u.clear) do out[#out + 1] = { b[1], b[2] + 1 } end
    end
    return out
end

--------------------------------------------------------------------------
-- The facts.
--------------------------------------------------------------------------
-- how many squares this unit NEEDS are not loaded before it may start: the square under each new
-- car's centre, where its animal is made. Not its clear boxes (finished as they load) and not the
-- rest of a new car's length: the trucks (RR_Cars.partsOffGround) and the wall
-- (RR_ParkedWall.completeWall) wait for it by themselves. A unit with no car needs one square.
local function unloadedCount(u)
    local n = 0
    for _, c in ipairs(u.cars) do
        if not sqAt(math.floor(c.x), math.floor(c.y), 0) then n = n + 1 end
    end
    if #u.cars == 0 then
        local any = false
        V().eachClear(u, function(x, y) if not any and sqAt(x, y, 0) then any = true end end)
        if not any then n = 1 end
    end
    return n
end

-- how many of its clear squares are not loaded yet
local function clearUnloaded(u)
    local n = 0
    V().eachClear(u, function(x, y) if not sqAt(x, y, 0) then n = n + 1 end end)
    return n
end

local function playerIn(u, lo, hi)
    for _, p in ipairs(players()) do
        local k, s = across(u, p:getX(), p:getY())
        if s >= lo - 1 and s <= hi + 1 and k >= VP.PLAYER_K0 and k <= VP.PLAYER_K1 then return true end
    end
    return false
end

-- halfOf(rec, i, uu): how far a standing unit's body reaches along from its centre
local function halfOf(rec, i, uu)
    if uu.kind == "loco" or (RR.Cars and RR.Cars.headIndex and RR.Cars.headIndex(rec) == i) then
        local L = 18
        if RR.Body and RR.Body.extents then L = RR.Body.extents(0.7) end
        return L * 0.5
    end
    return (RR.Consist.halfCoupler(uu, 0)) or D().pitch * 0.5
end

-- THE FAR CAR OF A CUT A TRAIN HAS ALREADY TAKEN (owner, 2026-10-07: "the far car of a cut
-- sometimes does not go with the rest, and the train drives through it"). Measured off the log
-- before a line changed (Muldraugh M1/1, 19:01:09): cars 1-3 stood and were joined, car 4 waited
-- for its square; the train COUPLED the three at 4.43 m/s while reversing and went on pushing at
-- 2.90 -- and car 4's square loaded ONE TICK LATER. It stood where it was planned, i.e. already
-- inside the pushed car 3 (OVERLAP_SLACK let that pass), and was joined to nothing (its
-- neighbour was no longer a cut, so cutWith could not see it). A face already inside is never a
-- contact (RR_Coupling.touches), so the train went through it for good. Why it is the FAR car:
-- the player in the cab is ~13 tiles from her tail coupler, so a fourth car's centre is ~63 tiles
-- off when she couples -- past the loaded window.
-- Two rules now. (1) A unit whose planned neighbour is a TRAIN's end car (trainSlot) is made AT
-- THAT TRAIN'S END and coupled into it (io().coupleInto) -- it goes with the rest, wherever the
-- push has taken them (within APPEND_TOL of its planned place). (2) Nothing else may overlap a
-- new body: the 0.5 slack is only for a STANDING CUT of the same planned cut (the join answers
-- it), anything standing gets STRICT_SLACK (inside RR_Coupling.CONTACT_EPS, so a later contact
-- still fires), and a MOVING record is kept MOVING_CLEAR + v * MOVING_LEAD tiles off.
VP.STRICT_SLACK = 0.02     -- tiles: anything but a same-cut standing neighbour may overlap by this
VP.MOVING_V = 0.05         -- m/s: a record faster than this is moving
VP.MOVING_CLEAR = 2.0      -- tiles kept clear of a moving train's bodies ...
VP.MOVING_LEAD = 1.0       -- ... plus this many seconds of its travel
VP.APPEND_TOL = 10.0       -- tiles: how far from its planned centre a car may be made at a train's end
VP.TRAIN_SLOT = true       -- live knob (false = the car always stands at its planned place)

local function speedOf(rec)
    return math.abs(tonumber((rec.drive and rec.drive.v) or rec.speed) or 0)
end

local function sameCut(uu, u)
    local md = mdOf(uu.animal)
    return md ~= nil and u.cut ~= nil and md[VP.MD_CUT] == u.cut
end

local recs, iv = {}, {}
-- oursIn(u, ivOver, skipRec): one of our units would OVERLAP this unit's new bodies (the
-- along-intervals ivOver, else its planned ones); skipRec is not asked (the train it joins)
local function oursIn(u, ivOver, skipRec)
    if not (RR.Body and RR.Body.records) then return false end
    local ivs = ivOver or intervals(u, iv)
    RR.Body.records(recs)
    for _, rec in ipairs(recs) do
        if rec ~= skipRec then
            local v = speedOf(rec)
            local moving = v > VP.MOVING_V
            local list = rec.units
            if not (list and #list > 0) then
                list = { { kind = "loco", pose = rec.lastPose } }
            end
            for i, uu in ipairs(list) do
                local p = uu.wreck or uu.rigid or uu.pose or ((uu.kind == "loco") and rec.lastPose) or nil
                if p and p.x then
                    local k, s = across(u, p.x, p.y)
                    if k >= -3 and k <= 6 then
                        local slack
                        if moving then slack = -(VP.MOVING_CLEAR + v * VP.MOVING_LEAD)
                        elseif rec.isCut and sameCut(uu, u) then slack = VP.OVERLAP_SLACK
                        else slack = VP.STRICT_SLACK end
                        local h = halfOf(rec, i, uu) - slack
                        for _, it in ipairs(ivs) do
                            if s > it[1] - h and s < it[2] + h then return true end
                        end
                    end
                end
            end
        end
    end
    return false
end

-- trainSlot(u) -> { rec, atNose, x, y, dirX, dirY } | nil: this unit's ONE car belongs beside a
-- car of its planned cut that a TRAIN now carries at one of its ends -- the place it would take
-- coupled there, if that is within APPEND_TOL of where it was planned
local function trainSlot(u)
    if not VP.TRAIN_SLOT or not u.cut or #u.cars ~= 1 then return nil end
    if not (RR.Body and RR.Body.records and RR.Consist and RR.Spline) then return nil end
    local car = u.cars[1]
    local Cn = RR.Consist
    RR.Body.records(recs)
    for _, rec in ipairs(recs) do
        local units = rec.units
        if not rec.isCut and not rec.derailed and rec.route and units and #units >= 2 then
            for _, ie in ipairs({ #units, 1 }) do
                local eu = units[ie]
                local md = eu and mdOf(eu.animal)
                local j = md and md[VP.MD_CUT] == u.cut and tonumber(md[VP.MD_J])
                if j and math.abs(j - car.j) == 1 and not eu.wreck then
                    local sp = Cn.spacing(Cn.halfCoupler(eu, 0) or 0, Cn.halfCoupler({ kind = D().kind }, 0) or 0,
                                          Cn.COUPLER_GAP)
                    local off = (tonumber(eu.offset) or 0) + ((ie == #units) and sp or -sp)
                    local p = RR.Spline.sampleExt(rec.route, Cn.unitDistance(rec.distance, { offset = off }))
                    if p and p.x then
                        local x, y = p.x + (rec.ox or 0), p.y + (rec.oy or 0)
                        local dd = math.sqrt((x - car.x) ^ 2 + (y - car.y) ^ 2)
                        if dd <= VP.APPEND_TOL then
                            return { rec = rec, atNose = (ie == 1), x = x, y = y,
                                     dirX = p.dirX or 0, dirY = p.dirY or 0, off = dd }
                        end
                    end
                end
            end
        end
    end
    return nil
end
VP.trainSlot = trainSlot

-- how many of the unit's clear squares still carry a removable tile
local function vanillaLeft(u)
    local n = 0
    V().eachClear(u, function(x, y)
        local sq = sqAt(x, y, 0)
        -- through the one gate (run 5): a hold section of ours on the square is not "vanilla left"
        if sq then n = n + #VP.removableOn(sq) end
    end)
    return n
end

-- the group's state: anyDone, and whether every unit of it that clears something was skipped
local function groupState(u, st)
    local anyDone, allClearersSkipped, nClearers = false, true, 0
    for _, o in ipairs(D().units) do
        if o.group == u.group then
            -- a PARTIAL unit's car already stands: for its group that is as good as done
            if st[o.id] == "done" or st[o.id] == "partial" then anyDone = true end
            if #o.clear > 0 then
                nClearers = nClearers + 1
                if st[o.id] ~= "skipped" then allClearersSkipped = false end
            end
        end
    end
    return anyDone, (nClearers > 0 and allClearersSkipped)
end

function VP.facts(u, st)
    local lo, hi = V().span(u, D().pitch)
    local f = { done = st[u.id] ~= nil }
    if f.done then return f, lo, hi end
    if #u.clear == 0 then
        local anyDone = groupState(u, st)
        if not anyDone then
            f.waitFor = "a car of " .. u.group .. " that stood over the vanilla string"
            return f, lo, hi
        end
    end
    -- its neighbour rides in a train: it is made at that train's end -- that square must be loaded,
    -- nobody may stand there, and nothing but that train may overlap it
    local slot = trainSlot(u)
    if slot then
        f.slot = slot
        f.unloaded = sqAt(math.floor(slot.x), math.floor(slot.y), 0) and 0 or 1
        if f.unloaded == 0 then
            local a, h = carAlong(u, slot), D().pitch * 0.5
            f.player = playerIn(u, a - h, a + h)
            f.ours = oursIn(u, { { a - h, a + h } }, slot.rec)
        end
        return f, lo, hi
    end
    f.unloaded = unloadedCount(u)
    if f.unloaded == 0 then
        f.player = playerIn(u, lo, hi)
        f.ours = oursIn(u)
    end
    return f, lo, hi
end

--------------------------------------------------------------------------
-- The conversion.
--------------------------------------------------------------------------
-- the vanilla item for a moveable tile, made as ISMoveableSpriteProps:instanceItem makes it
local function moveableItem(plan)
    local it = nil
    pcall(function()
        if plan.item then
            it = instanceItem(plan.item)
        else
            it = instanceItem("Moveables." .. plan.sprite)
            if it then it:ReadFromWorldSprite(plan.sprite) end
        end
    end)
    return it
end

-- an item lying on the ground, taken up: vanilla's own unwinding (ISGrabItemAction), as
-- RR_RerailActions.consume does it in singleplayer
local function takeWorldItem(wo)
    local it = nil
    pcall(function() it = wo:getItem() end)
    if not it then return nil end
    pcall(function()
        local sq = wo:getSquare()
        if sq then sq:transmitRemoveItemFromSquare(wo) end
        wo:removeFromWorld()
        wo:removeFromSquare()
        wo:setSquare(nil)
        it:setWorldItem(nil)
    end)
    return it
end

-- The work on ONE square, in the load-bearing order: its loot, its tiles (z0 and z1), its ground,
-- its splice. Every step is idempotent, so a square worked twice is worked once.
local function hasSprite(sq, name)
    local objs = sq:getObjects()
    for i = 0, objs:size() - 1 do
        if spriteOf(objs:get(i)) == name then return true end
    end
    return false
end

-- ours(o): an object of OURS on a vanilla car's tile -- any "rr" modData key (RR.WorldObj's test). RUN 5
-- (2026-10-24, the hold that lost its cargo): our hidden objects share the vanilla car's sprites -- a hold
-- section, the cab locker and a caboose's anchor are industry_railroad_05_54, a car floor marker _05_44 --
-- and the prefix rule took them for the car's: a neighbour converted seconds after a car had laid its hold
-- out (or a square of it finished as it loaded) removed its sections and swept their cargo into another
-- car's loot, or made it nowhere. 17 sections on four cars in one evening. Never ours, whatever the sprite.
VP.SKIP_OURS = true
VP.oursSkipped = 0
local function ours(o)
    if not VP.SKIP_OURS then return false end
    if RR.WorldObj and RR.WorldObj.owned then return RR.WorldObj.owned(o) end
    local ok, res = pcall(function()
        if o.hasModData and not o:hasModData() then return false end
        local md = o.getModData and o:getModData()
        if not md then return false end
        for k in pairs(md) do
            if type(k) == "string" and string.sub(k, 1, 2) == "rr" then return true end
        end
        return false
    end)
    return ok and res == true
end

local function removableOn(sq)
    local out = {}
    if not sq then return out end
    local objs = sq:getObjects()
    for i = 0, objs:size() - 1 do
        local o = objs:get(i)
        if V().removable(spriteOf(o), D()) then
            if ours(o) then VP.oursSkipped = VP.oursSkipped + 1 else out[#out + 1] = o end
        end
    end
    return out
end
-- (exported for a connected client's heal: the same rule decides what is a vanilla car's tile)
VP.removableOn = removableOn

-- the loot of one square: containers of removable tiles, moveables, what lies on the deck
local function collectSquare(sq, player, bag)
    for _, o in ipairs(removableOn(sq)) do
        local name = spriteOf(o)
        local nc = 0
        pcall(function() nc = o:getContainerCount() end)
        for ci = 0, nc - 1 do
            local c = o:getContainerByIndex(ci)
            if c then
                if not c:isExplored() then
                    pcall(function() ItemPickerJava.fillContainer(c, player) end)
                    pcall(function() c:setExplored(true) end)
                end
                local items = c:getItems()
                local list = {}
                for n = 0, items:size() - 1 do list[#list + 1] = items:get(n) end
                for _, it in ipairs(list) do
                    pcall(function() c:Remove(it) end)
                    bag[#bag + 1] = it
                end
            end
        end
        local plan = V().moveable(name)
        if plan then
            local it = moveableItem(plan)
            if it then bag[#bag + 1] = it end
        end
    end
    local wos = nil
    pcall(function() wos = sq:getWorldObjects() end)
    if wos and wos:size() > 0 then
        local list = {}
        for n = 0, wos:size() - 1 do list[#list + 1] = wos:get(n) end
        for _, wo in ipairs(list) do
            local it = takeWorldItem(wo)
            if it then bag[#bag + 1] = it end
        end
    end
end

local function railsOn(sq)
    local out = {}
    local objs = sq:getObjects()
    for i = 0, objs:size() - 1 do
        local n = spriteOf(objs:get(i))
        if V().isRailPiece(n) then out[#out + 1] = n end
    end
    return out
end

local function spliceDone(sq, pieces)
    local have = railsOn(sq)
    if #have ~= #pieces then return false end
    local want = {}
    for _, n in ipairs(pieces) do want[n] = (want[n] or 0) + 1 end
    for _, n in ipairs(have) do
        if not want[n] or want[n] == 0 then return false end
        want[n] = want[n] - 1
    end
    return true
end

-- the splice squares of a unit, by "x,y" (built once per unit)
local function spliceMap(u)
    if u._spliceMap then return u._spliceMap end
    local m = {}
    V().eachSplice(u, function(x, y, pieces) m[x .. "," .. y] = pieces end)
    u._spliceMap = m
    return m
end

-- squareDone(u, x, y, k): nothing of a vanilla car left on it, its ground, its splice
local function squareDone(u, x, y, k)
    local sq = sqAt(x, y, 0)
    if not sq then return false end
    if #removableOn(sq) > 0 or #removableOn(sqAt(x, y, 1)) > 0 then return false end
    local g = u.ground and u.ground[k]
    if g and g[1] then
        local floor = nil
        pcall(function() floor = sq:getFloor() end)
        if not floor then return false end
    end
    local pieces = spliceMap(u)[x .. "," .. y]
    if pieces and not spliceDone(sq, pieces) then return false end
    return true
end

-- workSquare(u, x, y, k, player, bag, touched): do what is left to do on it
local function workSquare(u, x, y, k, player, bag, touched)
    local sq = sqAt(x, y, 0)
    if not sq then return end
    collectSquare(sq, player, bag)
    local hit = false
    for z = 0, 1 do
        local s = (z == 0) and sq or sqAt(x, y, 1)
        for _, o in ipairs(removableOn(s)) do
            pcall(function() s:transmitRemoveItemFromSquare(o) end)
            VP.stats.cleared = VP.stats.cleared + 1
            hit = true
        end
    end
    -- a square left with no floor gets its column's floor, and its rail piece
    local g = u.ground and u.ground[k]
    local floor = nil
    pcall(function() floor = sq:getFloor() end)
    if g and g[1] and not floor then
        pcall(function() sq:addFloor(g[1]) end)
        if g[2] and not hasSprite(sq, g[2]) then
            pcall(function()
                local o = IsoObject.new(sq, g[2], g[2])                      -- THREE arguments
                sq:AddTileObject(o)
                io().tellAdd(o)
            end)
        end
        VP.stats.laid = VP.stats.laid + 1
        hit = true
    end
    -- a turnout the clearing uncovers: every rail piece off, exactly the listed ones on
    local pieces = spliceMap(u)[x .. "," .. y]
    if pieces and not spliceDone(sq, pieces) then
        local objs = sq:getObjects()
        local doomed = {}
        for i = 0, objs:size() - 1 do
            local o = objs:get(i)
            if V().isRailPiece(spriteOf(o)) then doomed[#doomed + 1] = o end
        end
        for _, o in ipairs(doomed) do pcall(function() sq:transmitRemoveItemFromSquare(o) end) end
        for _, name in ipairs(pieces) do
            pcall(function()
                local o = IsoObject.new(sq, name, name)                      -- THREE arguments
                sq:AddTileObject(o)
                io().tellAdd(o)
            end)
        end
        VP.stats.spliced = VP.stats.spliced + 1
        hit = true
    end
    if hit then touched[#touched + 1] = sq end
end

-- finish(u, player) -> bag, touched, remaining: works every LOADED square of the unit that is not
-- done yet; `remaining` counts the squares not loaded
local function finish(u, player)
    local bag, touched, remaining = {}, {}, 0
    V().eachClear(u, function(x, y, k)
        if not sqAt(x, y, 0) then remaining = remaining + 1; return end
        if not squareDone(u, x, y, k) then workSquare(u, x, y, k, player, bag, touched) end
    end)
    return bag, touched, remaining
end

-- doors(cu, car): open what the census says, as a SAVED state (no slide on the spot)
local function doors(cu, car)
    local Door, Int = RR.CarDoor, RR.CarInterior
    if not (Door and Int and cu.pose) then return end
    local fx, fy = cu.pose.dirX or 1, cu.pose.dirY or 0
    if cu.f == true then fx, fy = -fx, -fy end
    local sideIsNear = {}
    for _, spec in ipairs(Door.list(cu.kind) or {}) do
        sideIsNear[spec.side] = Int.near(spec.axis, fx, fy) == true
    end
    for side in pairs(V().doorsToOpen(car, sideIsNear)) do
        pcall(function() cu.animal:getModData()[Door.key(side)] = 1 end)
        Door.restore(cu, side, 1)
        io().doorOpened(cu, side)
    end
end

local function weightOf(it)
    local w = 0
    pcall(function() w = it:getUnequippedWeight() end)
    return w or 0
end

local function putIn(conts, it)
    for _, c in ipairs(conts or {}) do
        if c and c:hasRoomFor(nil, it) then
            io().addItem(c, it)
            return true
        end
    end
    return false
end

-- takesCargo(kind) -> may a car of this kind be handed another car's overflow? Not a car whose kind
-- says `noCargo` -- the caboose: its "hold" is the crew's floor, and the yard's planks and sheet metal
-- landed there (owner, 2026-10-12: "конечно же в кабузе они не нужны").
function VP.takesCargo(kind)
    local K = RR.Consist and RR.Consist.KINDS and RR.Consist.KINDS[kind or ""]
    return not (K and K.noCargo)
end

-- nearbyHolds(u, skip) -> the holds of our cars within LOOT_REACH of the unit, nearest first
local nearRecs = {}
local function nearbyHolds(u, skip)
    local out = {}
    if not (RR.Body and RR.Body.records) then return out end
    local lo, hi = V().span(u, D().pitch)
    local mx, my = V().square(u, (lo + hi) * 0.5, 1)
    RR.Body.records(nearRecs)
    local cand = {}
    for _, rec in ipairs(nearRecs) do
        for _, uu in ipairs(rec.units or {}) do
            local p = uu.rigid or uu.pose or uu.wreck
            if p and p.x and not skip[uu] and VP.takesCargo(uu.kind) then
                local d = math.sqrt((p.x - mx) ^ 2 + (p.y - my) ^ 2)
                if d <= VP.LOOT_REACH then cand[#cand + 1] = { d = d, uu = uu } end
            end
        end
    end
    table.sort(cand, function(a, b) return a.d < b.d end)
    for _, c in ipairs(cand) do
        local conts = io().holdContainers(c.uu)
        if conts then out[#out + 1] = conts end
    end
    return out
end

-- stow(u, bag, own) -> loaded, lost. NOTHING GOES ON THE GROUND (owner, 2026-09-25). `own` is the
-- unit's own cars (the ones it made, or found standing); several (Irvington) share the bag by
-- weight. What does not fit goes into the nearest of our other cars with room; what fits nowhere
-- is not made.
local function stow(u, bag, own)
    if #bag == 0 then return 0, 0 end
    local nIn, nLost = 0, 0
    local mine, loads, skip = {}, {}, {}
    for j, cu in ipairs(own) do
        mine[j] = io().holdContainers(cu) or {}
        loads[j] = 0
        skip[cu] = true
    end
    local others = nil
    for _, it in ipairs(bag) do
        local placed = false
        if #own > 0 then
            local j = V().lightest(loads)
            if putIn(mine[j], it) then
                placed = true
                loads[j] = loads[j] + weightOf(it)
            else
                for k = 1, #own do
                    if k ~= j and putIn(mine[k], it) then placed = true; break end
                end
            end
        end
        if not placed then
            others = others or nearbyHolds(u, skip)
            for _, conts in ipairs(others) do
                if putIn(conts, it) then placed = true; break end
            end
        end
        if placed then nIn = nIn + 1 else nLost = nLost + 1 end
    end
    return nIn, nLost
end

-- cutWith(cutId, j) -> the standing cut holding place j of planned cut `cutId`, and its index there
local function cutWith(cutId, j)
    for _, c in ipairs(io().cuts() or {}) do
        if not c._merged then
            for i, cu in ipairs(c.units or {}) do
                local md = mdOf(cu.animal)
                if md and md[VP.MD_CUT] == cutId and tonumber(md[VP.MD_J]) == j then return c, i end
            end
        end
    end
    return nil
end

-- ownCars(u) -> the unit's own new cars that stand (loaded) now
local function ownCars(u)
    local out = {}
    if not u.cut then return out end
    for _, car in ipairs(u.cars) do
        local c, i = cutWith(u.cut, car.j)
        if c then out[#out + 1] = c.units[i] end
    end
    return out
end

-- joinNeighbours(u, c): couple the new cut to the ones holding the places either side of it
local function joinNeighbours(u, c)
    if not u.cut then return c end
    local jFirst, jLast = u.cars[1].j, u.cars[#u.cars].j
    local front, fi = cutWith(u.cut, jFirst - 1)
    if front and front ~= c and fi == #front.units then
        local ok, why = io().join(front, c)
        if ok then c = front; VP.stats.joined = VP.stats.joined + 1
        else say("%s: not joined to its front neighbour -- %s", u.id, tostring(why)) end
    end
    local back, bi = cutWith(u.cut, jLast + 1)
    if back and back ~= c and bi == 1 then
        local ok, why = io().join(c, back)
        if ok then VP.stats.joined = VP.stats.joined + 1
        else say("%s: not joined to its back neighbour -- %s", u.id, tostring(why)) end
    end
    return c
end

function VP.convert(u, slot)
    local player = io().fillPlayer(u)
    local Dd = D()
    -- 1. the car(s). A failure touches no tile.
    local c, made = nil, {}
    if #u.cars > 0 then
        local spec = { baseId = "main", x = u.cars[1].x, y = u.cars[1].y, hx = u.hx, hy = u.hy, cars = {} }
        -- its neighbour rides in a train: it stands at that train's end, to be coupled in (step 7)
        if slot then spec.x, spec.y = slot.x, slot.y end
        for _, car in ipairs(u.cars) do spec.cars[#spec.cars + 1] = { kind = Dd.kind, skin = car.skin } end
        local why
        c, why = io().spawnStanding(spec)
        if not c then
            say("%s: its car could not stand (%s) -- nothing changed, it will be tried again", u.id, tostring(why))
            return false
        end
        for i, car in ipairs(u.cars) do
            local cu = c.units[i]
            local md = mdOf(cu.animal)
            if md then md[VP.MD_CUT] = u.cut; md[VP.MD_J] = car.j end
            made[#made + 1] = { car = car, cu = cu }
        end
    end
    -- 2..4a. what is loaded now: its loot, its tiles, its ground, its splice
    local bag, touched, remaining = finish(u, player)
    for _, sq in ipairs(touched) do pcall(function() sq:RecalcAllWithNeighbours(true) end) end
    if #touched > 0 and io().cleared then io().cleared(touched) end     -- (optional) a server tells
    -- 5. the doors, 6. the holds
    local own = {}
    for _, t in ipairs(made) do doors(t.cu, t.car); own[#own + 1] = t.cu end
    local nIn, nLost = stow(u, bag, own)
    -- 7. coupled to the neighbours of its planned cut that already stand -- or INTO the train
    -- that carries one of them (trainSlot); a refusal leaves it standing coupler to coupler
    -- with that train's end, where a contact still couples it
    local into = nil
    if c and slot and io().coupleInto then
        local okc, whyc = io().coupleInto(slot.rec, c, slot.atNose)
        if okc then
            into = slot.rec
            VP.stats.intoTrain = VP.stats.intoTrain + 1
            say("%s: its car was coupled into the train at her %s (%.1f tiles from its planned place)",
                u.id, slot.atNose and "NOSE" or "TAIL", slot.off or 0)
            c = nil
        else
            say("%s: not coupled into the train beside it -- %s; it stands at that train's end", u.id, tostring(whyc))
        end
    end
    if c and not into then c = joinNeighbours(u, c) end
    -- 8. the process tells whoever needs telling (a server: the `cut` packet, the registry row)
    if c then io().changed(c) end
    local st = VP.state()
    if st then st[u.id] = (remaining == 0) and "done" or "partial" end
    VP.stats.converted = VP.stats.converted + 1
    VP.stats.items = VP.stats.items + nIn
    VP.stats.lost = VP.stats.lost + nLost
    local waited = VP.firstSeen[u.id] and (nowMs() - VP.firstSeen[u.id]) / 1000 or 0
    say("%s (%s): %s; %d vanilla car(s) to clear, %d item(s) loaded%s%s -- %.1f s after it first came in range",
        u.id, u.site, #made > 0 and string.format("%d car(s) stand", #made) or "cleared only",
        #u.clear, nIn, nLost > 0 and string.format(", %d fitted nowhere (not made)", nLost) or "",
        remaining > 0 and string.format(", %d square(s) finished as they load", remaining) or "", waited)
    return true
end

-- finishPartial(u, st) -> true when the unit became done: works what loaded since
function VP.finishPartial(u, st)
    local bag, touched, remaining = finish(u, io().fillPlayer(u))
    for _, sq in ipairs(touched) do pcall(function() sq:RecalcAllWithNeighbours(true) end) end
    if #touched > 0 and io().cleared then io().cleared(touched) end     -- (optional) a server tells
    if #bag > 0 then
        local nIn, nLost = stow(u, bag, ownCars(u))
        VP.stats.items = VP.stats.items + nIn
        VP.stats.lost = VP.stats.lost + nLost
        if nLost > 0 then say("%s: %d item(s) found as it loaded fitted nowhere (not made)", u.id, nLost) end
    end
    if #touched > 0 then VP.stats.finished = VP.stats.finished + #touched end
    if remaining == 0 then
        st[u.id] = "done"
        say("%s (%s): finished -- every square it clears is done", u.id, u.site)
        return true
    end
    return false
end

--------------------------------------------------------------------------
-- The tick.
--------------------------------------------------------------------------
local tickN = 0
function VP.tryUnit(u, st)
    if not VP.firstSeen[u.id] then VP.firstSeen[u.id] = nowMs() end
    local f = VP.facts(u, st)
    -- a car standing over nothing vanilla, whose whole group was skipped: the map lost the string
    if #u.clear == 0 and f.waitFor then
        local _, allSkipped = groupState(u, st)
        if allSkipped then
            st[u.id] = "skipped"
            VP.stats.skipped = VP.stats.skipped + 1
            say("%s (%s): its string is not on the map -- skipped for good", u.id, u.site)
            return false
        end
    end
    local why = V().ready(f)
    if why then
        -- said in the log when the REASON changes (digits folded) -- a wait nobody can see is a
        -- wait nobody can tell from a fault (owner, 2026-09-25)
        local kind = why:gsub("%d+", "N")
        if VP.whyKind[u.id] ~= kind then
            VP.whyKind[u.id] = kind
            say("%s (%s) waits: %s", u.id, u.site, why)
        end
        VP.why[u.id] = why
        return false
    end
    VP.whyKind[u.id] = nil
    if #u.clear > 0 and vanillaLeft(u) == 0 then
        local anyDone = groupState(u, st)
        -- nothing vanilla on what is LOADED: the car may be on what is not -- only a unit whose
        -- every square is loaded may be judged lost
        local unl = clearUnloaded(u)
        if not anyDone and unl > 0 then
            local why = string.format("its vanilla cars are not loaded yet (%d square(s) to come)", unl)
            local kind = why:gsub("%d+", "N")
            if VP.whyKind[u.id] ~= kind then VP.whyKind[u.id] = kind; say("%s (%s) waits: %s", u.id, u.site, why) end
            VP.why[u.id] = why
            return false
        end
        if not anyDone then
            st[u.id] = "skipped"
            VP.stats.skipped = VP.stats.skipped + 1
            say("%s (%s): no vanilla car is left there -- skipped for good", u.id, u.site)
            return false
        end
        -- its vanilla cars were cleared by a neighbour: its own car still stands
    end
    VP.why[u.id] = nil
    return VP.convert(u, f.slot)
end

-- squareUnits[x][y] -> the units that clear that square (built once; numbers, not strings: the
-- event below fires for every square the game streams in, thousands a second)
local squareUnits = nil
local function unitsAt(x, y)
    if not squareUnits then
        squareUnits = {}
        for _, u in ipairs((D() and D().units) or {}) do
            V().eachClear(u, function(sx, sy)
                local col = squareUnits[sx]
                if not col then col = {}; squareUnits[sx] = col end
                local l = col[sy]
                if not l then l = {}; col[sy] = l end
                if l[#l] ~= u then l[#l + 1] = u end
            end)
        end
    end
    local col = squareUnits[x]
    return col and col[y] or nil
end

-- Events.LoadGridsquare: a square a PARTIAL unit clears has come in -- worked in the next tick,
-- before it is drawn (the load itself is no place to take a container apart). Only z = 0 is
-- asked: z = 1 (the roof) of the same square is worked with it.
function VP.onLoadSquare(sq)
    if not VP.enabled or not sq then return end
    if sq:getZ() ~= 0 then return end            -- the level first: every square streamed in comes here
    local l = unitsAt(sq:getX(), sq:getY())
    if l then VP.queue[#VP.queue + 1] = l end
end

-- the queue: each unit with a queued square that is partial gets a finishing pass
local function drainQueue(st)
    if #VP.queue == 0 then return end
    local seen = {}
    for _, l in ipairs(VP.queue) do
        for _, u in ipairs(l) do
            if not seen[u] and st[u.id] == "partial" then
                seen[u] = true
                VP.finishPartial(u, st)
            end
        end
    end
    for k = #VP.queue, 1, -1 do VP.queue[k] = nil end
end

function VP.onTick()
    tickN = tickN + 1
    if not VP.enabled or VP.blocked() or not (V() and D() and D().units) then return end
    local st = (#VP.queue > 0 or tickN % VP.CHECK_EVERY == 0) and VP.state() or nil
    if #VP.queue > 0 and st then drainQueue(st) end
    if tickN % VP.CHECK_EVERY ~= 0 then return end
    local ps = players()
    if #ps == 0 then return end
    if not st then return end
    for _, u in ipairs(D().units) do
        if st[u.id] == "partial" then
            VP.finishPartial(u, st)
        elseif st[u.id] == nil then
            local lo, hi = V().span(u, D().pitch)
            local mx, my = V().square(u, (lo + hi) * 0.5, 1)
            for _, p in ipairs(ps) do
                if math.abs(mx - p:getX()) <= VP.NEAR and math.abs(my - p:getY()) <= VP.NEAR then
                    VP.tryUnit(u, st)
                    break
                end
            end
        end
    end
end

--------------------------------------------------------------------------
-- Console.
--------------------------------------------------------------------------
function VP.convertNow(id)
    local dbg = false
    pcall(function() dbg = isDebugEnabled() end)
    if not dbg then say("convertNow is a -debug tool"); return false end
    if VP.blocked() then say("not bound here (a connected client)"); return false end
    local st = VP.state()
    for _, u in ipairs((D() and D().units) or {}) do
        if u.id == id then
            if st[u.id] == "partial" then return VP.finishPartial(u, st) end
            if st[u.id] ~= nil then say("%s is already %s", id, tostring(st[u.id])); return false end
            local ok = VP.tryUnit(u, st)
            if not ok and VP.why[id] then say("%s waits: %s", id, VP.why[id]) end
            return ok
        end
    end
    say("no unit '%s'", tostring(id))
    return false
end

function VP.report()
    print("[Railroader] vanilla cars: enabled=" .. tostring(VP.enabled) .. " blocked=" .. tostring(VP.blocked())
          .. string.format("  converted=%d skipped=%d joined=%d into a train=%d items=%d lost=%d tiles cleared=%d floors laid=%d spliced=%d finished later=%d",
                           VP.stats.converted, VP.stats.skipped, VP.stats.joined, VP.stats.intoTrain or 0, VP.stats.items, VP.stats.lost,
                           VP.stats.cleared, VP.stats.laid, VP.stats.spliced, VP.stats.finished))
    if not (D() and D().units) then print("  RR_VanillaCarsData is not loaded"); return end
    local st = VP.state() or {}
    local p = players()[1]
    for _, u in ipairs(D().units) do
        local lo, hi = V().span(u, D().pitch)
        local mx, my = V().square(u, (lo + hi) * 0.5, 1)
        local dist = p and math.sqrt((mx - p:getX()) ^ 2 + (my - p:getY()) ^ 2) or -1
        print(string.format("  %-9s %-16s %-8s %5.0f tiles away  %d car(s), clears %d%s", u.id, u.site,
              tostring(st[u.id] or "pending"), dist, #u.cars, #u.clear,
              (st[u.id] == nil and VP.why[u.id]) and ("  -- " .. VP.why[u.id]) or ""))
    end
end

print("[Railroader] RR_VanillaCarsWork.lua: loaded OK (vanilla boxcars -> ours, one car at a time, once per save; bound by the process)")

return VP
