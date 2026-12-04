--***********************************************************************
-- Railroader / RR_Sites  -- WHERE THE GUARANTEED RE-RAILING KIT IS LEFT.
--
-- Pure data and pure arithmetic: no engine calls, no world, no random of its own.
-- The adapter (server/Railroader/RR_ServerKit.lua) does the looking and the placing.
--
-- WHY THERE IS A BACKSTOP AT ALL. Three of the four tools the procedure needs are
-- items we created, so vanilla places none of them and loot alone cannot promise a
-- world contains one. This project has shipped that failure twice already -- the diesel
-- can has had no world source since RR_TestKit was deleted, and the 200-page manual has
-- been withheld from every loot row for over a year -- and a third would have been a
-- green suite standing over a mechanic nobody can play. The loot rows in
-- RR_Distributions are the ordinary source; this is the promise underneath them.
--
-- WHY IT MOVED (owner, 2026-09-05). Until today the promise was one fixed spot: the
-- floor of the Muldraugh engine shed, every world, for ever. That reads as a developer's
-- cache rather than as a find. It is now TWO kits -- Muldraugh always, because a first
-- recovery must not need an expedition, plus ONE rolled among the map's other railroad
-- places -- and inside each place the BUILDING is rolled too, so two worlds do not have
-- the gear on the same shelf.
--
-- THE PLACES ARE NOT INVENTED AND THEY ARE NOT ENUMERATED BY SPRITE. They are read out
-- of the map: vanilla's `.lotheader` files carry every room's name and rectangles, and
-- `railroadrepair` / `railroadstorage` -- the only two rooms that draw `RailYardTools`
-- and `RailYardSpikes` (Distributions.lua:13478-13507) -- occur in exactly THREE places
-- in the whole of Knox County, 17 rooms between them:
--
--     Muldraugh Trainyard        cells 45_38 / 45_39   7 repair + 5 storage
--     Valley Station freight     cells 49_16 / 49_17   4 repair
--     Louisville Train Station   cells 49_9  / 50_9    3 repair
--
-- (B42 cells are 256 tiles -- IsoCell.CELL_SIZE_IN_SQUARES -- and the room table is
-- parsed exactly as IsoMetaGrid.java:2185-2250 reads it. Two of the three carry
-- vanilla's own map labels: "Trainyard" at 11651,9890 and "Louisville Train Station" at
-- 12811,2472.) Every one of those rooms lies within ~15 tiles of our authored track, so
-- the loot list and the railway agree by construction rather than by luck -- and the
-- suite asserts it, the way it asserts a bridge span lies along the rails.
--
-- MATCHING ROOMS BY SPRITE AT RUN TIME WAS REJECTED, and the reason is the obstacle
-- classifier's: `solid => HARD` once parked 112 t against a barrel because enumerating
-- other people's props is never finished. Vanilla re-cuts its tilesets and a mod map
-- brings its own rooms. A hand-authored rectangle survives both, and when it stops being
-- true the suite says so instead of the mechanic quietly seeding nothing.
--
-- WHAT IS *NOT* AUTHORED HERE: which square holds a shelf. Baking container coordinates
-- would be the same losing game one level down -- the adapter walks the rectangle and
-- asks the world what it finds, and falls back to the floor when a building has nothing
-- to open.
--***********************************************************************

print("[Railroader] RR_Sites.lua: loading...")

local Sites = {}

--------------------------------------------------------------------------
-- THE PLACES. One row per railroad building, grouped by site.
--
--   id      -- stable string. It goes into the world's ModData once the roll is made,
--             so RENAMING ONE MOVES THE KIT IN AN EXISTING SAVE. Treat as a save format.
--   site    -- which of the three places it belongs to.
--   rects   -- { x1, y1, x2, y2 } inclusive, z = 0, in TRUE world tiles, straight out
--             of the map's own room table. A building may be more than one room.
--   weight  -- relative chance of being the one rolled WITHIN its site (all equal today;
--             the field exists so a shed nobody can reach can be thinned without being
--             deleted, which is how the withheld loot rows are kept honest).
--
-- The rectangles are the ROOMS, not the buildings' walls: that is what the map records
-- and it is what a container scan wants.
--------------------------------------------------------------------------
Sites.BUILDINGS = {
    -- ---- MULDRAUGH: the Trainyard, and the one place a first recovery can reach ----
    { id = "mul_enginehouse", site = "muldraugh", weight = 1,
      rects = { { 11598, 9788, 11613, 9837 }, { 11613, 9842, 11616, 9849 } } },
    { id = "mul_shop_east",   site = "muldraugh", weight = 1,
      rects = { { 11681, 9800, 11696, 9849 }, { 11712, 9825, 11719, 9842 } } },
    { id = "mul_carshop",     site = "muldraugh", weight = 1,
      rects = { { 11703, 9909, 11718, 9958 } } },
    { id = "mul_store_west",  site = "muldraugh", weight = 1,
      rects = { { 11565, 9908, 11572, 9925 } } },
    { id = "mul_store_yard",  site = "muldraugh", weight = 1,
      rects = { { 11628, 9912, 11635, 9929 } } },
    { id = "mul_store_south", site = "muldraugh", weight = 1,
      rects = { { 11605, 9982, 11608, 9989 } } },
    -- The four 28x28 hangars south of the yard. Each stands at the end of one of our
    -- own authored sidings (hangar_1..4), so a driver can put her at the door.
    { id = "mul_hangar_1",    site = "muldraugh", weight = 1,
      rects = { { 11655, 10015, 11682, 10042 } } },
    { id = "mul_hangar_2",    site = "muldraugh", weight = 1,
      rects = { { 11582, 10041, 11609, 10068 } } },
    { id = "mul_hangar_3",    site = "muldraugh", weight = 1,
      rects = { { 11655, 10090, 11682, 10117 } } },
    { id = "mul_hangar_4",    site = "muldraugh", weight = 1,
      rects = { { 11582, 10115, 11609, 10142 } } },

    -- ---- VALLEY STATION: the freight terminal, beside the Knox Boundary checkpoint ----
    { id = "val_shop_north",  site = "valley", weight = 1,
      rects = { { 12636, 4259, 12657, 4330 } } },
    { id = "val_shop_south",  site = "valley", weight = 1,
      rects = { { 12636, 4369, 12657, 4431 } } },
    { id = "val_shop_mid",    site = "valley", weight = 1,
      rects = { { 12697, 4370, 12712, 4419 } } },
    { id = "val_shop_east",   site = "valley", weight = 1,
      rects = { { 12725, 4373, 12740, 4422 } } },

    -- ---- LOUISVILLE: the passenger terminal's shops ----
    { id = "lou_shop_north",  site = "louisville", weight = 1,
      rects = { { 12773, 2467, 12788, 2516 } } },
    { id = "lou_shop_south",  site = "louisville", weight = 1,
      rects = { { 12773, 2533, 12788, 2582 } } },
    { id = "lou_shop_east",   site = "louisville", weight = 1,
      rects = { { 12833, 2489, 12848, 2538 } } },
}

--------------------------------------------------------------------------
-- WHAT IS IN A KIT. One full kit per building -- both of them, not a half each.
--
-- WHAT WE CREATED, THE ONE CONSUMABLE, AND ONE VANILLA ITEM THE RAILWAY HAS NOT GOT.
--
-- The four `RR_` rows are items vanilla places nowhere, so the kit is the promise
-- underneath our loot rows. The six spikes are the only thing the procedure SPENDS, and
-- without them a first attempt begins with a hunt.
--
-- THE CHAIN IS HERE BECAUSE THE RAILWAY HAS NONE, WHICH IS A FACT AND NOT A FEELING
-- (owner, in game 2026-09-05: *"похоже HeavyChain не спавнится на ЖД объектах"* --
-- correct). `HeavyChain` occurs in 29 vanilla lists and **not one of them is a rail-yard
-- list**; `HeavyChain_Hook` likewise, in 13. It is not scarce -- `CrateHeavyChains` is
-- 95.6 % per container and the mechanics lists 12-16 % -- so this is not the
-- sledgehammer's problem of a tool nobody can find. It is a problem of PLACE: the mod
-- sends a player to the railroad for railroad gear, and of the nine things the job wants,
-- the chain is the only one that is neither in this kit nor in a rail yard nor lying
-- about everywhere. A shovel and planks are everywhere; a heavy chain is exactly the
-- item nobody carries on the off-chance, so its absence is discovered on stage 4, in the
-- middle of a four-hour job. One chain, ten units, and nobody else's loot table moves.
--
-- AND THE PLANKS CAME OUT IN THE SAME BREATH (owner, same session): *"досок полно в
-- вагонах, их класть специально дополнительно не надо."* They were here as a
-- convenience, never as a lifeline -- `Base.Plank` has seventeen loot rows and `SawLogs`
-- makes three from any log -- and the yard's own boxcars are full of them. A convenience
-- the world already provides is not a convenience, it is clutter in a container that a
-- player then has to sort. (They were `Base.LargePlank` until 2026-09-04, which vanilla
-- defines and never places; THAT was the lifeline, and it went with the item.)
--
-- The rest stays vanilla's business: the claw bar is in `RailYardTools` at 10 -- the
-- heaviest row in that list -- and a shovel is in seventeen tables. Seeding either would
-- be us topping up somebody else's loot for no reason.
--------------------------------------------------------------------------
Sites.KIT = {
    { "Base.RR_RailFrog",   2 },
    { "Base.RR_TrackJack",  1 },
    { "Base.RR_RailSkate",  1 },
    { "Base.RR_SpikeMaul",  1 },
    { "Base.RailroadSpike", 6 },
    { "Base.HeavyChain",    1 },
}

--------------------------------------------------------------------------
-- kitItems() -> a flat array of full types, one entry per physical item.
-- What `spread` counts and what the adapter deals out.
--------------------------------------------------------------------------
function Sites.kitItems()
    local out = {}
    for _, row in ipairs(Sites.KIT) do
        for _ = 1, (tonumber(row[2]) or 1) do out[#out + 1] = row[1] end
    end
    return out
end

--------------------------------------------------------------------------
-- THE ROLL. Muldraugh always, plus ONE of the other two.
--
-- MULDRAUGH IS NOT IN THE LOTTERY AND THAT IS THE WHOLE SHAPE OF IT. The near kit is
-- what stops a first recovery being an expedition: the locomotive stands in that yard,
-- so the tools she needs are in walking distance of where the player meets her. The
-- rolled one exists so that two worlds are not identical, and so that a player who spent
-- or lost the first kit has somewhere real to go.
--
-- VALLEY 2 : LOUISVILLE 1, from the owner's own 40/40/20. Louisville is ~7450 tiles from
-- the shed against Valley's ~5600, and it is the far end of the county through the
-- densest part of it -- so it is the rarer answer, not the usual one.
--------------------------------------------------------------------------
Sites.FAR_WEIGHTS = { valley = 2, louisville = 1 }
Sites.NEAR_SITE   = "muldraugh"

--------------------------------------------------------------------------
-- pickWeighted(rows, r) -> row
-- `rows` is an array of tables carrying a numeric `weight` (missing = 1); `r` is a
-- float in [0,1). Returns nil for an empty list. Deterministic, so the suite can walk
-- the whole range instead of sampling it.
--------------------------------------------------------------------------
function Sites.pickWeighted(rows, r)
    if type(rows) ~= "table" or #rows == 0 then return nil end
    local total = 0
    for _, row in ipairs(rows) do total = total + (tonumber(row.weight) or 1) end
    if total <= 0 then return rows[1] end
    local t = (tonumber(r) or 0) * total
    local acc = 0
    for _, row in ipairs(rows) do
        acc = acc + (tonumber(row.weight) or 1)
        if t < acc then return row end
    end
    return rows[#rows]              -- r == 1.0, or float dust at the top
end

--------------------------------------------------------------------------
-- buildingsAt(site) -> array of rows, in table order.
--------------------------------------------------------------------------
function Sites.buildingsAt(site)
    local out = {}
    for _, b in ipairs(Sites.BUILDINGS) do
        if b.site == site then out[#out + 1] = b end
    end
    return out
end

--------------------------------------------------------------------------
-- byId(id) -> the row, or nil.
--------------------------------------------------------------------------
function Sites.byId(id)
    for _, b in ipairs(Sites.BUILDINGS) do
        if b.id == id then return b end
    end
    return nil
end

--------------------------------------------------------------------------
-- sites() -> the site ids present in the table, in first-seen order.
--------------------------------------------------------------------------
function Sites.sites()
    local seen, out = {}, {}
    for _, b in ipairs(Sites.BUILDINGS) do
        if not seen[b.site] then seen[b.site] = true; out[#out + 1] = b.site end
    end
    return out
end

--------------------------------------------------------------------------
-- rollKits(rand) -> { <near building id>, <far building id> }
--
-- `rand` is a function of no arguments returning a float in [0,1). THREE draws, always
-- in the same order -- near building, far site, far building -- so a stubbed sequence in
-- a test means the same thing every run.
--
-- It returns IDS and not rows, because what is written into the save is an id.
--------------------------------------------------------------------------
function Sites.rollKits(rand)
    local r = (type(rand) == "function") and rand or function() return 0 end
    local near = Sites.pickWeighted(Sites.buildingsAt(Sites.NEAR_SITE), r())

    local farSites = {}
    for site, w in pairs(Sites.FAR_WEIGHTS) do
        farSites[#farSites + 1] = { id = site, weight = w }
    end
    -- pairs() has no order, so sort: an unordered weighted pick would give a different
    -- answer for the same random number on two runs, which is not a roll, it is a bug
    -- that only shows up in somebody else's save.
    table.sort(farSites, function(a, b) return a.id < b.id end)
    local farSite = Sites.pickWeighted(farSites, r())
    local far = farSite and Sites.pickWeighted(Sites.buildingsAt(farSite.id), r()) or nil

    local out = {}
    if near then out[#out + 1] = near.id end
    if far  then out[#out + 1] = far.id  end
    return out
end

--------------------------------------------------------------------------
-- bounds(b) -> x1, y1, x2, y2 over every rect of a building (inclusive).
--------------------------------------------------------------------------
function Sites.bounds(b)
    if not (b and b.rects and #b.rects > 0) then return nil end
    local x1, y1, x2, y2
    for _, r in ipairs(b.rects) do
        x1 = (x1 == nil or r[1] < x1) and r[1] or x1
        y1 = (y1 == nil or r[2] < y1) and r[2] or y1
        x2 = (x2 == nil or r[3] > x2) and r[3] or x2
        y2 = (y2 == nil or r[4] > y2) and r[4] or y2
    end
    return x1, y1, x2, y2
end

--------------------------------------------------------------------------
-- centre(b) -> cx, cy  (floats; the middle of the bounding box).
-- This is the approach point AND the floor-fallback point.
--------------------------------------------------------------------------
function Sites.centre(b)
    local x1, y1, x2, y2 = Sites.bounds(b)
    if not x1 then return nil end
    return (x1 + x2) * 0.5, (y1 + y2) * 0.5
end

--------------------------------------------------------------------------
-- APPROACH. How near a player must be for us to try a building.
--
-- IT IS NOT A TASTE, IT IS THE STREAMING WINDOW. Only loaded squares can be written
-- to, and the loaded window is about +-52 tiles around a player (verified in game,
-- Task 1.G). The tallest building here is 72 tiles, i.e. +-36 from its centre, so a
-- player within 40 of the centre has all of it in hand. Larger would start the scan
-- over squares that are not there yet; the pass would then place a PART of the kit and
-- stamp the flag, which is the one outcome this design must not have.
--------------------------------------------------------------------------
Sites.APPROACH = 40

--------------------------------------------------------------------------
-- inRange(b, px, py) -> boolean. Plain distance to the centre; the buildings are small
-- enough that a box test buys nothing.
--------------------------------------------------------------------------
function Sites.inRange(b, px, py)
    local cx, cy = Sites.centre(b)
    if not (cx and px and py) then return false end
    local dx, dy = px - cx, py - cy
    return (dx * dx + dy * dy) <= (Sites.APPROACH * Sites.APPROACH)
end

--------------------------------------------------------------------------
-- squareCount(b) -> how many tiles the adapter would walk. The scan is bounded by
-- SCAN_MAX and this is what says whether a building fits under it.
--------------------------------------------------------------------------
function Sites.squareCount(b)
    local n = 0
    for _, r in ipairs((b and b.rects) or {}) do
        n = n + (r[3] - r[1] + 1) * (r[4] - r[2] + 1)
    end
    return n
end

--------------------------------------------------------------------------
-- SCAN_MAX: the ceiling on squares looked at in one pass. The biggest building here is
-- 22 x 72 = 1584, so nothing is actually clipped today -- the number exists so that a
-- rectangle mistyped by a factor of ten costs a truncated scan and a log line instead of
-- a frozen frame. The suite asserts every authored building is under it.
--------------------------------------------------------------------------
Sites.SCAN_MAX = 2500

--------------------------------------------------------------------------
-- spread(nItems, nContainers) -> array of counts, one per container.
--
-- ONE SHELF IS A CACHE; SEVERAL ARE A PLACE THAT WAS USED. The kit is dealt round-robin
-- so the player opens more than one thing, and so a container that is already full of
-- vanilla loot cannot swallow the whole kit and hide it.
--
-- Pure arithmetic on COUNTS -- the adapter owns which item goes where -- so the rule is
-- testable without a world: every item is placed exactly once, and no container gets two
-- more than another.
--------------------------------------------------------------------------
function Sites.spread(nItems, nContainers)
    local out = {}
    nItems = math.max(0, math.floor(tonumber(nItems) or 0))
    nContainers = math.max(0, math.floor(tonumber(nContainers) or 0))
    if nContainers == 0 then return out end
    for i = 1, nContainers do out[i] = 0 end
    for i = 0, nItems - 1 do
        local k = (i % nContainers) + 1
        out[k] = out[k] + 1
    end
    return out
end

--------------------------------------------------------------------------
-- MODDATA. What is written into the world, and it is a SAVE FORMAT.
--
--   rrKitPlan   -- "id,id": the buildings this world rolled. Written ONCE, the first
--                  time anything asks, and never re-rolled -- a plan re-rolled per load
--                  is not a guarantee, it is a lottery that moves the prize while the
--                  player walks to it.
--   rrKitDone   -- "id,id": the buildings already stocked. A building in the plan and
--                  not in this list is a debt; a building in both is finished for ever,
--                  which is what stops an emptied shelf being restocked (the cab
--                  journal's rule -- RR_Licence.armCabSeed).
--
-- Two strings rather than a table because animal/world ModData round-trips scalars
-- reliably and this project has been bitten by the rest of it.
--------------------------------------------------------------------------
Sites.MD_PLAN = "rrKitPlan"
Sites.MD_DONE = "rrKitDone"

--------------------------------------------------------------------------
-- encode/decode: the comma list. Order is preserved; blanks and unknown ids are
-- dropped on the way IN, so a plan written by a newer build (a site we do not have)
-- degrades to "fewer kits" rather than to an error.
--------------------------------------------------------------------------
function Sites.encode(ids)
    local out = {}
    for _, id in ipairs(ids or {}) do
        if type(id) == "string" and id ~= "" then out[#out + 1] = id end
    end
    return table.concat(out, ",")
end

function Sites.decode(s)
    local out = {}
    if type(s) ~= "string" then return out end
    for id in string.gmatch(s, "[^,]+") do
        if Sites.byId(id) then out[#out + 1] = id end
    end
    return out
end

--------------------------------------------------------------------------
-- owed(planStr, doneStr) -> array of building ids still to stock.
--------------------------------------------------------------------------
function Sites.owed(planStr, doneStr)
    local done = {}
    for _, id in ipairs(Sites.decode(doneStr)) do done[id] = true end
    local out = {}
    for _, id in ipairs(Sites.decode(planStr)) do
        if not done[id] then out[#out + 1] = id end
    end
    return out
end

RR = RR or {}
RR.Sites = Sites
print("[Railroader] RR_Sites.lua: loaded OK (" .. #Sites.BUILDINGS .. " railroad buildings, "
      .. #Sites.sites() .. " places)")

return Sites
