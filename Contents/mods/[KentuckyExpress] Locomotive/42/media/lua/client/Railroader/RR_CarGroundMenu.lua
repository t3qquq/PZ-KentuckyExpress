--***********************************************************************
-- Railroader / RR_CarGroundMenu -- FROM INSIDE A CAR THERE IS NO GROUND TO WORK.
--
-- Owner, 2026-10-13: "изнутри вагонов при клике пкм на любом месте меша вагона (стенки, пол,
-- элементы интерьера) не должно появляться в меню пунктов, относящихся к земле и
-- садоводству -- копать, вырвать траву и т.д."
--
-- WHY THEY APPEAR: a car is an IsoAnimal, not a square, so a right-click anywhere on its mesh
-- resolves to a LEVEL-0 GROUND square under it (ballast, grass, dirt beside the rails), and
-- vanilla's world menu (ISWorldObjectContextMenuLogic, Java since B42) builds the gardening,
-- shovel, rake, farming, ashes, ore, tree and fishing entries for that ground. A car's
-- occupant is not in a vehicle as far as the engine knows (getVehicle() is nil), so none of
-- vanilla's `playerObj.getVehicle() == null` gates on those entries close them for him.
--
-- THE RULE: while the local player is aboard a car (RR.CarInteriorClient.aboardCar -- a
-- boxcar's deck, a caboose's cabin / platform / stairs, or mid-climb), every ground entry is
-- taken off the menu -- wherever the click landed, because from inside a car the ground is
-- out of reach on every side (the 2026-09-24 rule: he climbs out to touch it). Not greyed:
-- absent, as vanilla leaves them absent for a car's occupant.
--
-- WHAT IS A GROUND ENTRY, found three ways so a submenu of unknown children is not missed:
--   * its handler is one of vanilla's ground handlers (ISWorldObjectContextMenu.on*Grass /
--     *Plant / *GroundCover* / *Grave* / onRakeDung / onClearAshes / onChopTree / fishing),
--     or any function of ISFarmingMenu or ISAnimalTracksMenu -- resolved BY NAME at call time
--     (Java hands the menu the same closure it fetched with getFunctionObject);
--   * its name is one of the top-level ground parents (Gardening, Shovel, Rake, Sow seed,
--     Dig, Natural Water Source -- a rain puddle ...), translated through getText at call time;
--   * it is a submenu every option of which is a ground entry (a farm plot's crop submenu,
--     whose parent is named after the plant).
-- Registered from OnGameStart, so it runs after every handler registered at file load.
--
--   RR.CarGroundMenu.enabled    live knob; false = vanilla (the ground under the car offered)
--   RR.CarGroundMenu.report()   what the last right-click from inside a car took off
--***********************************************************************

RR = RR or {}
local G = RR.CarGroundMenu or {}
RR.CarGroundMenu = G

G.enabled = true
G.counts = G.counts or { menus = 0, removed = 0 }
G.last = G.last or {}

-- vanilla's ground handlers on ISWorldObjectContextMenu (ISWorldObjectContextMenuLogic.java)
G.FN_NAMES = {
    "onRemoveGrass", "onRemovePlant", "onScytheGrass",
    "onRemoveGroundCoverItemPickAxe", "onRemoveGroundCoverItemHammerOrPickAxe", "onPickupGroundCoverItem",
    "onDigGraves", "onFillGrave", "onBuryCorpse", "onRakeDung", "onClearAshes", "onChopTree",
    "openFishWindow", "onAddBaitToWater", "doCreateChumOptions_makeChum",
}
-- every function of these tables is about the ground under him
G.FN_TABLES = { "ISFarmingMenu", "ISAnimalTracksMenu" }
-- top-level parents and plain entries, by translation key
G.NAME_KEYS = {
    "ContextMenu_Gardening", "ContextMenu_Shovel", "ContextMenu_Rake", "ContextMenu_RakeDung",
    "ContextMenu_DigGraves", "ContextMenu_Sow_Seed", "ContextMenu_no_soil",
    "ContextMenu_Dig", "ContextMenu_DigWithHands", "ContextMenu_ScytheGrass",
    "ContextMenu_RemoveGrass", "ContextMenu_RemoveBush", "ContextMenu_RemoveWallVine",
    "ContextMenu_Remove_Stump", "ContextMenu_Clear_Ashes", "ContextMenu_Remove_Ore",
    "ContextMenu_Chop_Tree", "ContextMenu_Fishing", "ContextMenu_MakeChum",
    -- a rain PUDDLE on the ground square under the car (owner, 2026-10-15): vanilla's
    -- doWashClothingOrYourselfMenu (ISWorldObjectContextMenuLogic:1317) names any store-water
    -- object with no moveable display name "Natural Water Source" and hangs Drink / Fill / Wash
    -- under it. Our caboose tank is a fluidcontainer (that pass skips it) and is named
    -- Fluid_Container_RRCabooseTank, so it never wears this name.
    "ContextMenu_NaturalWaterSource",
}

-- built per menu: the handler set and the name set (cheap; a right-click is rare)
function G.groundFns()
    local set = {}
    local W = ISWorldObjectContextMenu
    if type(W) == "table" then
        for _, n in ipairs(G.FN_NAMES) do
            if type(W[n]) == "function" then set[W[n]] = true end
        end
    end
    for _, tn in ipairs(G.FN_TABLES) do
        local t = _G[tn]
        if type(t) == "table" then
            for _, v in pairs(t) do
                if type(v) == "function" then set[v] = true end
            end
        end
    end
    return set
end

function G.groundNames()
    local set = {}
    for _, k in ipairs(G.NAME_KEYS) do
        local ok, s = pcall(getText, k)
        if ok and s and s ~= k then set[s] = true end
    end
    return set
end

-- isGround(context, opt, fns, names, depth): see the header
function G.isGround(context, opt, fns, names, depth)
    if not opt then return false end
    if opt.onSelect and fns[opt.onSelect] then return true end
    if opt.name and names[opt.name] then return true end
    if opt.subOption and (depth or 0) < 4 and context and context.getSubMenu then
        local sub = context:getSubMenu(opt.subOption)
        if sub and sub.options and #sub.options > 0 then
            for _, o in ipairs(sub.options) do
                if not G.isGround(sub, o, fns, names, (depth or 0) + 1) then return false end
            end
            return true
        end
    end
    return false
end

-- removeAt(context, i): ISContextMenu:removeOptionByName by index (names can repeat)
function G.removeAt(context, i)
    local opts = context.options
    local v = opts[i]
    if context.optionPool then table.insert(context.optionPool, v) end
    for k = i + 1, #opts do
        opts[k - 1] = opts[k]
        opts[k - 1].id = k - 1
    end
    opts[#opts] = nil
    if context.numOptions then context.numOptions = context.numOptions - 1 end
end

-- strip(context) -> how many entries came off
function G.strip(context)
    if not context or type(context.options) ~= "table" then return 0 end
    local fns, names = G.groundFns(), G.groundNames()
    local n, gone = 0, {}
    for i = #context.options, 1, -1 do
        local o = context.options[i]
        if G.isGround(context, o, fns, names, 0) then
            gone[#gone + 1] = tostring(o.name)
            G.removeAt(context, i)
            n = n + 1
        end
    end
    if n > 0 and context.calcHeight then pcall(context.calcHeight, context) end
    G.last = gone
    return n
end

function G.onFill(playerNum, context, worldobjects, test)
    if not G.enabled or test then return end
    local p = getSpecificPlayer(playerNum)
    if not p or p ~= getPlayer() then return end
    local Cl = RR.CarInteriorClient
    if not (Cl and Cl.aboardCar and Cl.aboardCar(p)) then return end
    G.counts.menus = G.counts.menus + 1
    G.counts.removed = G.counts.removed + G.strip(context)
end

-- A BODY LYING ON A CAR'S FLOOR HAS A MENU (owner, 2026-10-15: no "Grab" on a dead zombie on the
-- caboose's floor). Vanilla finds the body under the cursor two ways: the objects of the clicked
-- square, and IsoObjectPicker.PickCorpse. The clicked square is the GROUND square the cursor projects
-- to (the deck stands ~0.46 of a level up, i.e. ~1.4 tiles off in the iso view), so the body is not
-- among its objects; and the picker did not hand it back in game. So while he is aboard a car a body
-- lying at about his height under the cursor -- vanilla's own shape test, IsoDeadBody.isMouseOver --
-- is put into worldobjects first, and vanilla's fetch makes it fetch.body (Grab -> Corpse, Burn ...).
G.PICK_BODIES = true
G.counts.bodies = G.counts.bodies or 0
local function staticsOf(sq) return sq:getStaticMovingObjects() end
local function mouseOver(o, x, y) return o:isMouseOver(x, y) end
function G.bodyAt(player, sx, sy)
    local p = getSpecificPlayer(player)
    if not p or p ~= getPlayer() then return nil end
    local Cl = RR.CarInteriorClient
    if not (Cl and Cl.aboardCar and Cl.aboardCar(p)) then return nil end
    local pz = tonumber(p:getZ()) or 0
    -- UNDER A 3D RENDERER (Task 3.G, 2026-10-30) XToIso and isMouseOver describe no screen: the body
    -- is the one at his height within NO_WALK_R of HIM, nearest the FOCUS (the 3D pick point, or a
    -- point along the crosshair) -- G.bodyNear.
    local V = RR.View
    local fx, fy, how = nil, nil, "screen"
    if V and V.focus then fx, fy, how = V.focus(p) end
    G.lastHow = how
    if how == "none" then return nil end  -- the mouse looks (3D crosshair): no menu of ours
    if fx then return G.bodyNear(p, fx, fy) end
    local zoom = getCore():getZoom(player)
    local wx = IsoUtils.XToIso(player, sx * zoom, sy * zoom, pz)
    local wy = IsoUtils.YToIso(player, sx * zoom, sy * zoom, pz)
    local cell, lz = getCell(), math.floor(pz)
    local best, bd = nil, nil
    for dx = -2, 2 do
        for dy = -2, 2 do
            local sq = cell and cell:getGridSquare(math.floor(wx) + dx, math.floor(wy) + dy, lz)
            local ok, objs = false, nil
            if sq then ok, objs = pcall(staticsOf, sq) end
            for k = 0, (ok and objs and objs:size() or 0) - 1 do
                local o = objs:get(k)
                if o and instanceof(o, "IsoDeadBody") and math.abs((tonumber(o:getZ()) or 0) - pz) <= 0.3 then
                    local okM, over = pcall(mouseOver, o, sx * zoom, sy * zoom)
                    if okM and over then
                        local d = (o:getX() - wx) ^ 2 + (o:getY() - wy) ^ 2
                        if not bd or d < bd then best, bd = o, d end
                    end
                end
            end
        end
    end
    return best
end

-- bodyNear(p, fx, fy): a body lying at his height within NO_WALK_R of the player, nearest (fx, fy)
G.src = G.src or {}
function G.bodyNear(p, fx, fy)
    local pz = tonumber(p:getZ()) or 0
    local px, py = p:getX(), p:getY()
    local r = G.NO_WALK_R or 2.5
    local cell, lz = getCell(), math.floor(pz)
    local best, bd = nil, nil
    local R = math.ceil(r)
    for dx = -R, R do
        for dy = -R, R do
            local sq = cell and cell:getGridSquare(math.floor(px) + dx, math.floor(py) + dy, lz)
            local ok, objs = false, nil
            if sq then ok, objs = pcall(staticsOf, sq) end
            for k = 0, (ok and objs and objs:size() or 0) - 1 do
                local o = objs:get(k)
                if o and instanceof(o, "IsoDeadBody") and math.abs((tonumber(o:getZ()) or 0) - pz) <= 0.3 then
                    local ox, oy = o:getX(), o:getY()
                    if (ox - px) ^ 2 + (oy - py) ^ 2 <= r * r then
                        local d = (ox - fx) ^ 2 + (oy - fy) ^ 2
                        if not bd or d < bd then best, bd = o, d end
                    end
                end
            end
        end
    end
    return best
end

-- the click-menu probe (RR_ClickMenu): under a 3D renderer, aboard a car, with a body there
function G.wantsMenu(p)
    if not (G.enabled and G.PICK_BODIES and p and p == getPlayer()) then return false end
    local Cl = RR.CarInteriorClient
    if not (Cl and Cl.aboardCar and Cl.aboardCar(p)) then return false end
    if not (RR.View and RR.View.focus) then return false end
    local fx, fy = RR.View.focus(p)          -- (not `a and f()`: that keeps only the first value)
    return fx ~= nil and G.bodyNear(p, fx, fy) ~= nil
end
if RR.View and RR.View.addMenuProbe then RR.View.addMenuProbe("body on a car's floor", function(p) return G.wantsMenu(p) end, "want") end

function G.wrapCreate()
    local W = ISWorldObjectContextMenu
    if not (W and W.createMenu) or G.origCreate then return end
    G.origCreate = W.createMenu
    W.createMenu = function(player, worldobjects, x, y, test)
        if G.enabled and G.PICK_BODIES and type(worldobjects) == "table" and x and y
           and not (JoypadState and JoypadState.players[player + 1]) then
            local ok, body = pcall(G.bodyAt, player, x, y)
            if ok and body then
                local have = false
                for _, o in ipairs(worldobjects) do if o == body then have = true end end
                if not have then table.insert(worldobjects, 1, body) end
                if not test then
                    G.counts.bodies = G.counts.bodies + 1
                    if RR.View and RR.View.countSource then RR.View.countSource(G.src, G.lastHow) end
                end
            end
        end
        return G.origCreate(player, worldobjects, x, y, test)
    end
end

-- ...and Grab -> Corpse starts with ISPathFindAction:pathToGrabCorpse, a path over level-0 squares,
-- which inside a car walks into the wall (the caboose furniture's lesson, onRest). Aboard a car,
-- with the body within NO_WALK_R of him, the walk is skipped and the rest of vanilla's queue runs.
G.NO_WALK_R = 2.5
G.counts.noWalk = G.counts.noWalk or 0
function G.wrapGrab()
    local W = ISWorldObjectContextMenu
    if not (W and W.onGrabCorpseItem) or G.origGrab then return end
    G.origGrab = W.onGrabCorpseItem
    W.onGrabCorpseItem = function(worldobjects, body, player)
        local p = getSpecificPlayer(player)
        local Cl = RR.CarInteriorClient
        local aboard = p and p == getPlayer() and Cl and Cl.aboardCar and Cl.aboardCar(p)
        if not (G.enabled and aboard and body and ISGrabCorpseAction) then
            return G.origGrab(worldobjects, body, player)
        end
        local dx, dy = body:getX() - p:getX(), body:getY() - p:getY()
        if dx * dx + dy * dy > G.NO_WALK_R * G.NO_WALK_R then
            return G.origGrab(worldobjects, body, player)
        end
        G.counts.noWalk = G.counts.noWalk + 1
        local h1, h2 = p:getPrimaryHandItem(), p:getSecondaryHandItem()
        if h1 then ISTimedActionQueue.add(ISUnequipAction:new(p, h1, 50)) end
        if h2 and h2 ~= h1 then ISTimedActionQueue.add(ISUnequipAction:new(p, h2, 50)) end
        ISTimedActionQueue.add(ISGrabCorpseAction:new(p, body))
    end
end

function G.report()
    local Cl = RR.CarInteriorClient
    local p = getPlayer()
    local aboard = p and Cl and Cl.aboardCar and Cl.aboardCar(p) or false
    print(string.format("[Railroader] car ground menu: enabled=%s aboard a car=%s, menus stripped=%d, entries removed=%d, bodies on a car's floor handed to the menu=%d (PICK_BODIES=%s), grabs with no walk=%d",
        tostring(G.enabled), tostring(aboard), G.counts.menus, G.counts.removed, G.counts.bodies, tostring(G.PICK_BODIES), G.counts.noWalk))
    print("  last menu took off: " .. (#G.last > 0 and table.concat(G.last, ", ") or "(nothing)"))
    if RR.View and RR.View.sourceLine then print("  bodies handed to the menu: " .. RR.View.sourceLine(G.src)) end
end

Events.OnGameStart.Add(function()
    if G.added then return end
    G.added = true
    Events.OnFillWorldObjectContextMenu.Add(function(...) G.onFill(...) end)
    G.wrapCreate()
    G.wrapGrab()
end)

print("[Railroader] RR_CarGroundMenu loaded (no ground entries from inside a car)")
