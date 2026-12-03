--***********************************************************************
-- Railroader / RR_CabooseSpawn -- WHERE THE WORLD'S CABOOSES STAND, WHAT STATE THEY ARE FOUND IN,
-- AND WHAT IS IN THEM (Task 3.F phase 10a, 2026-10-15). PURE: no engine calls, no random of its own
-- (every roll takes a `rand` function returning [0, 1)), so the suite drives every branch.
--
-- THE LAW IS ROLLING_STOCK_DESIGN §16.5 (owner 2026-10-08) and §16.5b (loot, owner 2026-10-15):
--   * four SLOTS -- home (Muldraugh depot, K&L 3, 70 %), turnback (Louisville fan, 30 %), consist
--     (tail of a vanilla cut at Valley / Ekron / Irvington, 40 %), storage (dead end at Valley or
--     Brandenburg, 25 %). A slot with several SITES takes one of them.
--   * EXACTLY 2 per world (owner, 2026-10-16, revising "1..3"): the artist makes two models in two
--     colours with the number painted on the livery, so each livery stands in the world once. Two
--     different SLOTS are drawn by weight WITHOUT replacement (the old chances are the weights);
--     measured: home 73 %, consist 52 %, turnback 40 %, storage 35 %.
--   * the plan is rolled ONCE and written into RR_World (`rrCbPlan`, a SAVE FORMAT -- below).
--   * an OLD save (no plan, the world already lived) rolls only among sites the player has NOT seen:
--     a site is OPEN when the meta grid says a building within 60 tiles was visited or a room explored
--     -- explored counts (owner 2026-10-15), and explored is set from a passing train too (spike
--     S-CB5, §16.5a) -- or our own trace says so. Fewer than two unseen slots -> the rest are the open
--     sites farthest from the players (one per slot). A NEW world ignores openness.
--   * liveries and numbers: the plan is kept in SLOT ORDER and entry i wears LIVERIES[i] -- the first
--     (home, whenever it was drawn) is livery A / KL 3, the second livery B / KL 5. The number is the
--     livery's, painted on it (owner 2026-10-16: "KL 3", reporting marks, no ampersand).
--
-- Every chance and range is a live knob (CS.C). The adapters (10c singleplayer, 10d server) read the
-- world, call these, and do the placing.
--***********************************************************************

RR = RR or {}
local CS = {}
RR.CabooseSpawn = CS

--------------------------------------------------------------------------
-- THE SLOTS. `id` and the site `tag`s go into the save -- renaming one loses a planned caboose.
-- Each site is the caboose's CENTRE on the authored rail (phase 10b, 2026-10-15) in world tiles,
-- never a mileage ((T), (AB)); (hx, hy) is along the rails and only picks the route's direction for
-- RR_Cuts.spawnStanding. The suite holds every site on its `edge`, the whole coupler span on that
-- edge, clear of every switch by CLEAR_SWITCH and of every vanilla car. The openness probe measures
-- its 60-tile circle round these same points.
--------------------------------------------------------------------------
CS.C = {
    RADIUS = 60,           -- the openness circle round a site (§16.5)
    COUNT = 2,             -- cabooses per world (owner 2026-10-16)
    RICH = { home = 1.0, turnback = 0.7, consist = 0.6, storage = 0.3 },   -- loot chance multiplier
    RANSACK = 0.25,        -- an abandoned consist caboose found looted (door open)
    ZOMBIES = 0.30,        -- an abandoned consist caboose with zombies inside
    ZOMBIES_N = { 1, 3 },
    BOOK_HOME = 0.25,      -- Train Handling, home only
}

CS.SLOTS = {
    { id = "home",     chance = 0.70, frame = { 0.75, 0.95 }, water = { 30, 40 }, battery = { 0.50, 0.85 },
      stoveWood = 1.00, sites = {
        -- the chord between depot_siding_4 (s13) and the main (s14), 25 tiles east of the 800 in her shed
        -- door: the nearest track that is not her own, 18 tiles from either switch
        { tag = "muldraugh_depot", x = 11631.79, y = 9859.21, hx = -0.7071, hy = 0.7071, edge = "depot_siding_5" } } },
    { id = "turnback", chance = 0.30, frame = { 0.65, 0.90 }, water = { 15, 30 }, battery = { 0.35, 0.70 },
      stoveWood = 0.70, sites = {
        -- the fan's chord beside the south shop (12773-12789 x 2530-2583), 6 tiles off its wall
        { tag = "louisville_fan", x = 12795, y = 2560, hx = 0, hy = -1, edge = "terminal_branch_4" } } },
    { id = "consist",  chance = 0.40, frame = { 0.55, 0.85 }, water = { 0, 20 }, battery = { 0.10, 0.50 },
      stoveWood = 0.40, sites = {
        -- `tail` = the vanilla cut (RR_VanillaCarsData) it stands coupled to, one coupled pitch past
        -- the end car: 12.83 tiles = the boxcar's half over its couplers + the caboose's
        { tag = "valley_V3",    x = 12651, y = 4320.45, hx = 0, hy = -1, edge = "freight_terminal_1", tail = "V3/1" },
        { tag = "ekron_E1",     x = 548,   y = 9979.76, hx = 0, hy = 1,  edge = "main", tail = "E1/2" },
        -- Irvington's cut fills its own 60-tile stub (a switch 6 tiles from one end car, the rails'
        -- end past the other), so the caboose stands BESIDE it on the parallel stub (no tail)
        { tag = "irvington_I1", x = 2545,  y = 14015,   hx = 1, hy = 0,  edge = "irvington_branch_1" } } },
    { id = "storage",  chance = 0.25, frame = { 0.30, 0.60 }, water = { 0, 0 },  battery = { 0.00, 0.00 },   -- flat and dry (owner, 2026-10-16)
      stoveWood = 0.00, sites = {
        -- the freight terminal's free dead-end stub, 5.4 tiles short of its torn-up end
        { tag = "valley_terminal",   x = 12733, y = 4380, hx = 0, hy = -1, edge = "freight_terminal_4" },
        -- the Brandenburg depot road, 6.4 tiles short of its torn-up end
        { tag = "brandenburg_depot", x = 2189,  y = 6755, hx = 0, hy = 1,  edge = "brandenburg_depot_1" } } },
}

-- THE TWO LIVERIES, by position in the plan. `skin` is the breed name RR_Consist.breedFor hands
-- addAnimal (v1.0.1, 2026-10-25: livery B is the artist's yellow).
CS.LIVERIES = {
    { number = 3, skin = "red" },
    { number = 5, skin = "yellow" },
}

function CS.slot(id)
    for _, s in ipairs(CS.SLOTS) do if s.id == id then return s end end
    return nil
end

function CS.site(slotId, tag)
    local s = CS.slot(slotId)
    if not s then return nil end
    for _, t in ipairs(s.sites) do if t.tag == tag then return t end end
    return nil
end

local function pickIndex(list, weightOf, rand)
    local total = 0
    for _, e in ipairs(list) do total = total + math.max(0, weightOf(e)) end
    if total <= 0 then return nil end
    local r = rand() * total
    for i, e in ipairs(list) do
        r = r - math.max(0, weightOf(e))
        if r < 0 then return i end
    end
    return #list
end

local function slotIndex(id)
    for i, s in ipairs(CS.SLOTS) do if s.id == id then return i end end
    return 99
end

--------------------------------------------------------------------------
-- roll(rand, opts) -> plan = { {slot, site}, ... } in SLOT ORDER, CS.C.COUNT entries, one per slot.
--   opts.legacy  true for an old save: only sites not in opts.open are drawn by weight
--   opts.open    { [tag] = true } -- sites the player has seen
--   opts.dist    { [tag] = tiles to the nearest player } -- the top-up when too few are unseen
-- why = "rolled" | "topped up" (some from open sites) | "farthest" (all from open sites)
--------------------------------------------------------------------------
function CS.roll(rand, opts)
    opts = opts or {}
    local open = opts.legacy and (opts.open or {}) or {}
    local n = CS.C.COUNT
    local pool = {}
    for _, s in ipairs(CS.SLOTS) do
        local free = {}
        for _, t in ipairs(s.sites) do if not open[t.tag] then free[#free + 1] = t end end
        if #free > 0 then pool[#pool + 1] = { slot = s, sites = free } end
    end
    local plan, used = {}, {}
    while #plan < n and #pool > 0 do
        local i = pickIndex(pool, function(e) return e.slot.chance end, rand)
        if not i then break end
        local a = table.remove(pool, i)
        local t = a.sites[pickIndex(a.sites, function() return 1 end, rand)]
        plan[#plan + 1] = { slot = a.slot.id, site = t.tag }
        used[a.slot.id] = true
    end
    local why = "rolled"
    if #plan < n then
        -- legacy only: too few unseen slots -- the open sites farthest from the players, one per slot
        why = (#plan == 0) and "farthest" or "topped up"
        while #plan < n do
            local best, bestD
            for _, s in ipairs(CS.SLOTS) do
                if not used[s.id] then
                    for _, t in ipairs(s.sites) do
                        local d = (opts.dist or {})[t.tag] or 0
                        if not bestD or d > bestD then best, bestD = { slot = s.id, site = t.tag }, d end
                    end
                end
            end
            if not best then break end
            plan[#plan + 1] = best
            used[best.slot] = true
        end
    end
    table.sort(plan, function(x, y) return slotIndex(x.slot) < slotIndex(y.slot) end)
    return plan, why
end

--------------------------------------------------------------------------
-- THE SAVE FORMAT. RR_World.rrCbPlan = "slot:site:number,..." -- number 0 = not yet appeared.
-- A string, not a table: world ModData round-trips scalars reliably (RR_Sites' rule).
-- decode drops an entry whose slot or site this build does not know.
--------------------------------------------------------------------------
CS.MD_PLAN = "rrCbPlan"

function CS.encode(plan)
    local out = {}
    for _, e in ipairs(plan or {}) do
        out[#out + 1] = e.slot .. ":" .. e.site .. ":" .. tostring(math.floor(tonumber(e.number) or 0))
    end
    return table.concat(out, ",")
end

function CS.decode(s)
    local out = {}
    if type(s) ~= "string" then return out end
    for item in string.gmatch(s, "[^,]+") do
        local slot, site, num = string.match(item, "^([%w_]+):([%w_]+):(%d+)$")
        if slot and CS.site(slot, site) then
            out[#out + 1] = { slot = slot, site = site, number = tonumber(num) }
        end
    end
    -- a plan from before 2026-10-16 may hold three: keep the ones that appeared, then the rest, to COUNT
    if #out > CS.C.COUNT then
        local keep = {}
        for _, e in ipairs(out) do if (e.number or 0) > 0 and #keep < CS.C.COUNT then keep[#keep + 1] = e end end
        for _, e in ipairs(out) do if (e.number or 0) == 0 and #keep < CS.C.COUNT then keep[#keep + 1] = e end end
        table.sort(keep, function(x, y) return slotIndex(x.slot) < slotIndex(y.slot) end)
        out = keep
    end
    return out
end

-- livery(plan, i) -> the LIVERIES row entry i wears: the one whose number it already appeared with,
-- else by its position in the plan (slot order). numberFor is that row's number.
function CS.livery(plan, i)
    local e = plan[i]
    if not e then return nil end
    for _, l in ipairs(CS.LIVERIES) do if l.number == e.number then return l end end
    return CS.LIVERIES[math.min(i, #CS.LIVERIES)]
end

function CS.numberFor(plan, i)
    local l = CS.livery(plan, i)
    return l and l.number
end

--------------------------------------------------------------------------
-- isLegacy(planStr, locoSpawned, worldHours) -- an old save: no plan yet AND the world has lived.
-- worldHours is GameTime.getWorldAgeHours = nights x 24 + hours since 07:00, so a NEW game is not at 0:
-- the default start (StartTime 9:00) reads 2 on its first tick and the latest start (05:00) reads 22.
-- A day is the threshold (owner's run 2026-10-16: a fresh world read as an old save at "> 1 hour").
--------------------------------------------------------------------------
CS.C.LEGACY_HOURS = 24
function CS.isLegacy(planStr, locoSpawned, worldHours)
    if type(planStr) == "string" and planStr ~= "" then return false end
    return locoSpawned == true or (tonumber(worldHours) or 0) >= CS.C.LEGACY_HOURS
end

-- siteOpen(rows, ourTrace): rows from the meta grid ({visited, explored}); explored counts
function CS.siteOpen(rows, ourTrace)
    if ourTrace == true then return true end
    for _, r in ipairs(rows or {}) do
        if r.visited or (r.explored or 0) > 0 then return true end
    end
    return false
end

--------------------------------------------------------------------------
-- rollState(slotId, rand) -> the state a caboose is found in.
--   frame 0..1 · water litres · battery 0..1 · stove firewood count · ransacked · zombies (count)
--   · doors { open = bool } (a ransacked one stands with a door open)
--------------------------------------------------------------------------
local function between(r, rand) return r[1] + (r[2] - r[1]) * rand() end

function CS.rollState(slotId, rand)
    local s = CS.slot(slotId)
    if not s then return nil end
    local st = {
        frame = between(s.frame, rand),
        water = math.floor(between(s.water, rand) + 0.5),
        battery = between(s.battery, rand),
        ransacked = false, zombies = 0, doorOpen = false,
    }
    if slotId == "consist" then
        st.ransacked = rand() < CS.C.RANSACK
        if rand() < CS.C.ZOMBIES then
            local z = CS.C.ZOMBIES_N
            st.zombies = z[1] + math.floor(rand() * (z[2] - z[1] + 1))
        end
    end
    if st.ransacked then
        st.doorOpen = true
        st.water = 0
    end
    st.stoveWood = (not st.ransacked and rand() < s.stoveWood) and (2 + math.floor(rand() * 3)) or 0
    return st
end

--------------------------------------------------------------------------
-- THE LOOT TABLE (§16.5b). One table x RICH[slot]; rows with `slots` override the chance per slot,
-- `only` restricts a row to one slot. `rot` = food aged until rotten by the adapter (owner: the
-- fridge holds rotten food, for atmosphere). Containers: cabinet1 (crew lockers), cabinet2 (service
-- and galley), fridge, stove, floor (the hold). Every item is a vanilla `Base.` item checked against
-- the game's scripts on 2026-10-15 except RR_TrainHandlingBook (ours); the adapter checks again and
-- says loudly which one it could not make.
--------------------------------------------------------------------------
CS.LOOT = {
    -- cabinet 1: the crew's things
    { c = "cabinet1", item = "Base.Shirt_Workman",      p = 0.50 },
    { c = "cabinet1", item = "Base.Trousers_Denim",     p = 0.40 },
    { c = "cabinet1", item = "Base.Boilersuit",         p = 0.25 },
    { c = "cabinet1", item = "Base.Jacket_Padded",      p = 0.30 },
    { c = "cabinet1", item = "Base.PonchoYellow",       p = 0.40 },
    { c = "cabinet1", item = "Base.Vest_HighViz",       p = 0.50 },
    { c = "cabinet1", item = "Base.Hat_Beany",          p = 0.30 },
    { c = "cabinet1", item = "Base.Hat_BaseballCapKY",  p = 0.30 },
    { c = "cabinet1", item = "Base.Gloves_LeatherGloves", p = 0.50 },
    { c = "cabinet1", item = "Base.Socks_Heavy",        p = 0.40 },
    { c = "cabinet1", item = "Base.Razor",              p = 0.30 },
    { c = "cabinet1", item = "Base.Toothbrush",         p = 0.30 },
    { c = "cabinet1", item = "Base.Toothpaste",         p = 0.25 },
    { c = "cabinet1", item = "Base.Soap2",              p = 0.40 },
    { c = "cabinet1", item = "Base.Comb",               p = 0.20 },
    { c = "cabinet1", item = "Base.CigarettePack",      p = 0.40 },
    { c = "cabinet1", item = "Base.Lighter",            p = 0.30 },
    { c = "cabinet1", item = "Base.CardDeck",           p = 0.30 },
    { c = "cabinet1", item = "Base.Magazine",           p = 0.30 },
    { c = "cabinet1", item = "Base.Newspaper",          p = 0.40 },
    { c = "cabinet1", item = "Base.Whiskey",            p = 0.10 },
    { c = "cabinet1", item = "Base.Bandage",            p = 0.40, n = { 1, 2 } },
    { c = "cabinet1", item = "Base.Pills",              p = 0.20 },
    { c = "cabinet1", item = "Base.FirstAidKit",        p = 0.10 },
    -- cabinet 2: service and galley
    { c = "cabinet2", item = "Base.Lantern_Hurricane",  p = 0.50 },
    { c = "cabinet2", item = "Base.HandTorch",          p = 0.40 },
    { c = "cabinet2", item = "Base.Battery",            p = 0.40, n = { 1, 2 } },
    { c = "cabinet2", item = "Base.WalkieTalkie2",      p = 0.15 },
    { c = "cabinet2", item = "Base.Clipboard",          p = 0.50 },
    { c = "cabinet2", item = "Base.Paperwork",          p = 0.60 },
    { c = "cabinet2", item = "Base.Pen",                p = 0.50 },
    { c = "cabinet2", item = "Base.Pencil",             p = 0.30 },
    { c = "cabinet2", item = "Base.Notebook",           p = 0.30 },
    { c = "cabinet2", item = "Base.Map",                p = 0.15 },
    { c = "cabinet2", item = "Base.Wrench",             p = 0.25 },
    { c = "cabinet2", item = "Base.Hammer",             p = 0.20 },
    { c = "cabinet2", item = "Base.Screwdriver",        p = 0.25 },
    { c = "cabinet2", item = "Base.DuctTape",           p = 0.30 },
    { c = "cabinet2", item = "Base.RailroadSpike",      p = 0.20, n = { 1, 3 } },
    { c = "cabinet2", item = "Base.Kettle",             p = 0.40 },
    { c = "cabinet2", item = "Base.MugWhite",           p = 0.60, n = { 1, 2 } },
    { c = "cabinet2", item = "Base.Pot",                p = 0.30 },
    { c = "cabinet2", item = "Base.TinOpener",          p = 0.50 },
    { c = "cabinet2", item = "Base.Coffee2",            p = 0.60 },
    { c = "cabinet2", item = "Base.Teabag2",            p = 0.30 },
    { c = "cabinet2", item = "Base.TinnedBeans",        p = 0.50, n = { 1, 2 } },
    { c = "cabinet2", item = "Base.CannedChili",        p = 0.30 },
    { c = "cabinet2", item = "Base.CannedCornedBeef",   p = 0.30 },
    { c = "cabinet2", item = "Base.TinnedSoup",         p = 0.30 },
    { c = "cabinet2", item = "Base.CannedSardines",     p = 0.25 },
    { c = "cabinet2", item = "Base.Crackers",           p = 0.30 },
    { c = "cabinet2", item = "Base.RR_TrainHandlingBook", only = "home", p = 0.25, fixed = true },
    -- the fridge: rotten food (it has stood months without power)
    { c = "fridge",   item = "Base.Cheese",             p = 0.50, rot = true },
    { c = "fridge",   item = "Base.Sandwich",           p = 0.40, rot = true },
    { c = "fridge",   item = "Base.Ham",                p = 0.30, rot = true },
    { c = "fridge",   item = "Base.Egg",                p = 0.30, rot = true, n = { 1, 3 } },
    { c = "fridge",   item = "Base.Yoghurt",            p = 0.25, rot = true },
    { c = "fridge",   item = "Base.Apple",              p = 0.25, rot = true },
    -- the stove: firewood comes from the state (stoveWood); tinder beside it
    { c = "stove",    item = "Base.Twigs",              p = 0.50, n = { 1, 3 } },
    { c = "stove",    item = "Base.Newspaper",          p = 0.50 },
    { c = "stove",    item = "Base.Matches",            p = 0.40 },
    -- the floor
    { c = "floor",    item = "Base.Firewood",           p = 0, slots = { home = 0.60 }, n = { 3, 8 }, fixed = true },
    { c = "floor",    item = "Base.Plank",              p = 0.20 },
    { c = "floor",    item = "Base.Bucket",             p = 0.20 },
    { c = "floor",    item = "Base.Log",                p = 0.15 },
}

-- a ransacked caboose: junk only (owner 2026-10-15). The fridge's rot is left -- looters do not take it.
CS.JUNK = {
    { c = "cabinet1", item = "Base.Newspaper",     p = 0.60 },
    { c = "cabinet1", item = "Base.CigarettePack", p = 0.30, empty = true },
    { c = "cabinet2", item = "Base.Paperwork",     p = 0.50 },
    { c = "cabinet2", item = "Base.SheetPaper2",   p = 0.40, n = { 1, 3 } },
    { c = "cabinet2", item = "Base.MugWhite",      p = 0.40 },
}

CS.FIREWOOD = "Base.Firewood"

-- the chance a row has in a slot: `only` / `slots` override, otherwise p x RICH (unless `fixed`)
function CS.chance(row, slotId)
    if row.only and row.only ~= slotId then return 0 end
    if row.slots then return row.slots[slotId] or 0 end
    if row.fixed then return row.p end
    return row.p * (CS.C.RICH[slotId] or 0)
end

--------------------------------------------------------------------------
-- rollLoot(slotId, state, rand) -> { [container] = { {item, n, rot, empty}, ... } }
--------------------------------------------------------------------------
function CS.rollLoot(slotId, state, rand)
    state = state or {}
    local out = { cabinet1 = {}, cabinet2 = {}, fridge = {}, stove = {}, floor = {} }
    local function add(row, n)
        out[row.c][#out[row.c] + 1] = { item = row.item, n = n, rot = row.rot == true, empty = row.empty == true }
    end
    local function count(row)
        local r = row.n
        if not r then return 1 end
        return r[1] + math.floor(rand() * (r[2] - r[1] + 1))
    end
    if state.ransacked then
        for _, row in ipairs(CS.JUNK) do
            if rand() < row.p then add(row, count(row)) end
        end
        for _, row in ipairs(CS.LOOT) do
            if row.c == "fridge" and rand() < CS.chance(row, slotId) then add(row, count(row)) end
        end
        return out
    end
    for _, row in ipairs(CS.LOOT) do
        local p = CS.chance(row, slotId)
        if p > 0 and rand() < p then add(row, count(row)) end
    end
    if (state.stoveWood or 0) > 0 then
        add({ c = "stove", item = CS.FIREWOOD }, state.stoveWood)
    end
    return out
end

-- lcg(seed) -> rand(): a fixed generator, so a caboose's state and loot are rolled ONCE from the seed
-- written on its animal (rrCbSeed) and come out the same however many passes it takes to fill them
-- (a container may not exist yet the tick the car appears).
function CS.lcg(seed)
    local s = math.floor(math.abs(tonumber(seed) or 1)) % 2147483648
    if s == 0 then s = 1 end
    return function()
        s = (s * 1103515245 + 12345) % 2147483648
        return s / 2147483648
    end
end

-- rolled(slotId, seed) -> state, loot: the one definition the adapters call
function CS.rolled(slotId, seed)
    local gen = CS.lcg(seed)
    local st = CS.rollState(slotId, gen)
    if not st then return nil end
    return st, CS.rollLoot(slotId, st, gen)
end

-- every item name the tables can produce (for the adapter's / the suite's existence check)
function CS.items()
    local seen, out = {}, {}
    local function take(list)
        for _, r in ipairs(list) do
            if not seen[r.item] then seen[r.item] = true; out[#out + 1] = r.item end
        end
    end
    take(CS.LOOT); take(CS.JUNK)
    if not seen[CS.FIREWOOD] then out[#out + 1] = CS.FIREWOOD end
    return out
end

print("[Railroader] RR_CabooseSpawn.lua: loaded OK (" .. #CS.SLOTS .. " slots, " .. #CS.LOOT .. " loot rows)")
return CS
