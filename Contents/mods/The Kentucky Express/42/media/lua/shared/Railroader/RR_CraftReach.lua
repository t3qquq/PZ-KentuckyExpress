--***********************************************************************
-- RR_CraftReach -- a recipe finishes inside a car (owner, 2026-10-20).
--
-- The report: aboard a car, open a can -- the recipe is offered, the bar runs
-- with its sound, and at the end the can is still shut. Whether the can opener
-- was in the hold or in his own hands made no difference.
--
-- WHY. HandcraftLogic.performCurrentRecipe (Java) opens on
-- BaseCraftingLogic.isContainersAccessible(containers), and that test walks
-- EVERY container of the craft's list and refuses the whole recipe if any one
-- of them stands on a square more than 2.5 tiles (DistToProper, square centre
-- to the player) from him (BaseCraftingLogic.java:776-797). The list is the
-- loot panel's (ISInventoryPaneContextMenu.getContainers), and aboard a car
-- that panel carries our hidden containers -- the hold's sections laid along
-- the car, the caboose's containers anchor under her middle, the stove -- which
-- are reached by OUR reach rule and may stand well past 2.5 of vanilla's. In
-- vanilla the panel is the 3x3 round the player, so the test never bites.
-- canPerformCurrentRecipe does not ask it, which is why the bar starts.
--
-- WHAT. ISHandcraftAction builds its logic from self.containers in start()
-- (and serverStart() in multiplayer -- the server performs the recipe there,
-- which is why this file is shared). Just before that, every container of ours
-- (type "rr..." -- every one of our container types and no vanilla one) that
-- vanilla's test would refuse is dropped from the action's list, UNLESS one of
-- the action's own input items is still in it (a recipe that can be done from
-- the floor leaves its tools where they lie -- dropping that container would
-- lose the input; such a craft stays as vanilla would judge it). Vanilla's own
-- context-menu craft has by then moved the inputs into the player's inventory
-- (OnNewCraft -> transferIfNeeded) and puts the kept ones back afterwards, so
-- nothing else changes. Vanilla's containers are never touched.
--
-- Knob: RR.CraftReach.enabled. Console: RR.CraftReach.report()
--***********************************************************************

local CR = {}
CR.enabled = true
CR.MAX_DIST = 2.5     -- BaseCraftingLogic.isContainersAccessible's own number
CR.counts = { crafts = 0, dropped = 0, keptForInput = 0 }

-- Is this container one of ours? Every container type the mod creates starts
-- with "rr" (rrcab, rrhold, rrcbcabinet, rrcbfridge, rrcbstove, rrcbbodies,
-- rrbodies, ...).
function CR.isOurs(c)
    if not c or not c.getType then return false end
    local ok, t = pcall(c.getType, c)
    return ok and type(t) == "string" and t:sub(1, 2) == "rr"
end

-- Vanilla's refusal for one container, in its own terms.
function CR.tooFar(c, player)
    local okO, outer = pcall(c.getOutermostContainer, c)
    if not okO or not outer then outer = c end
    local okV, vp = pcall(outer.getVehiclePart, outer)
    if okV and vp ~= nil then return false end
    local okS, sq = pcall(outer.getSquare, outer)
    if not okS or not sq then return false end
    local okD, d = pcall(sq.DistToProper, sq, player)
    return okD and type(d) == "number" and d > CR.MAX_DIST
end

local function addItem(set, it)
    if it then set[#set + 1] = it end
end

local function listItems(set, list)
    if not list or not list.size then return end
    for i = 0, list:size() - 1 do addItem(set, list:get(i)) end
end

-- The action's own input items: self.items, every manual input list, the
-- recipe-at-hand item.
function CR.inputsOf(a)
    local set = {}
    listItems(set, a.items)
    if type(a.manualInputs) == "table" then
        for _, l in pairs(a.manualInputs) do listItems(set, l) end
    end
    addItem(set, a.recipeItem)
    return set
end

local function holdsAny(c, items)
    for _, it in ipairs(items) do
        local ok, ic = pcall(it.getContainer, it)
        if ok and ic then
            if ic == c then return true end
            local okO, outer = pcall(ic.getOutermostContainer, ic)
            if okO and outer == c then return true end
        end
    end
    return false
end

-- Filter the action's container list in place of the old one. Returns the
-- number of containers dropped.
function CR.filter(a)
    if not CR.enabled or not a or not a.character then return 0 end
    local list = a.containers
    if not list or not list.size or not list.get then return 0 end
    local n = list:size()
    local drop, nDrop = {}, 0     -- a count: next() does not exist in Kahlua
    local inputs
    for i = 0, n - 1 do
        local c = list:get(i)
        if CR.isOurs(c) and CR.tooFar(c, a.character) then
            inputs = inputs or CR.inputsOf(a)
            if holdsAny(c, inputs) then
                CR.counts.keptForInput = CR.counts.keptForInput + 1
            else
                drop[i] = true
                nDrop = nDrop + 1
            end
        end
    end
    if nDrop == 0 then return 0 end
    local out = ArrayList.new()
    local dropped = 0
    for i = 0, n - 1 do
        if drop[i] then dropped = dropped + 1 else out:add(list:get(i)) end
    end
    a.containers = out
    CR.counts.crafts = CR.counts.crafts + 1
    CR.counts.dropped = CR.counts.dropped + dropped
    return dropped
end

function CR.install()
    if not ISHandcraftAction or ISHandcraftAction._rrCraftReachHooked then
        return ISHandcraftAction ~= nil and ISHandcraftAction._rrCraftReachHooked == true
    end
    ISHandcraftAction._rrCraftReachHooked = true
    local origStart = ISHandcraftAction.start
    local origServerStart = ISHandcraftAction.serverStart
    CR._origStart, CR._origServerStart = origStart, origServerStart
    function ISHandcraftAction:start(...)
        pcall(CR.filter, self)
        return origStart(self, ...)
    end
    if origServerStart then
        function ISHandcraftAction:serverStart(...)
            pcall(CR.filter, self)
            return origServerStart(self, ...)
        end
    end
    print("[Railroader] RR_CraftReach: craft container reach hooked")
    return true
end

function CR.report()
    print("[Railroader] CraftReach: hooked=" .. tostring(ISHandcraftAction ~= nil and ISHandcraftAction._rrCraftReachHooked == true)
          .. " enabled=" .. tostring(CR.enabled))
    print(string.format("  crafts filtered %d, our containers dropped %d, kept (an input still in them) %d",
        CR.counts.crafts, CR.counts.dropped, CR.counts.keptForInput))
    local p = getPlayer and getPlayer()
    if p and ISInventoryPaneContextMenu and ISInventoryPaneContextMenu.getContainers then
        local ok, list = pcall(ISInventoryPaneContextMenu.getContainers, p)
        if ok and list and list.size then
            local far = 0
            for i = 0, list:size() - 1 do
                local c = list:get(i)
                if CR.isOurs(c) and CR.tooFar(c, p) then far = far + 1 end
            end
            print(string.format("  your loot list now: %d containers, %d of ours past %.1f tiles (vanilla would refuse a craft over them)",
                list:size(), far, CR.MAX_DIST))
        end
    end
end

if not CR.install() and Events and Events.OnGameBoot then
    Events.OnGameBoot.Add(CR.install)
end

RR = RR or {}
RR.CraftReach = CR
print("[Railroader] RR_CraftReach loaded")
return CR
