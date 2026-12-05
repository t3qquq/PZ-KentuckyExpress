--[[
    Viewpoint (workshop 3809306528, someone else's first-person mod) compatibility: a dead animal under
    the crosshair gets Viewpoint's own interaction menu, with the game's carcass options (Pick up, Butcher,
    Get bones, and what other mods add to that submenu, such as the Hunting skill's Quarter).

    Why this is needed: Viewpoint picks what you aim at in Java (viewpoint.interact.LootTargets). Its body
    finder skips animal carcasses on purpose (`if (body instanceof IsoDeadBody && body.isAnimal()) break;`)
    and its animal finder takes only live IsoAnimals, so a carcass is never a target and no menu is built.
    The one target source that Viewpoint asks Lua for at any time is its foraging pins: Java calls
    ViewpointForage.found(player, reach) every 100 ms for a flat list, 9 values per find
        id, x, y, z, pin texture, picture or false, poison icon or false, shown, pointed
    makes a 0.6 x 0.6 aim box over the centre of square x,y for each shown find, and when one is aimed at
    calls ViewpointForage.harvest(player, id) for the menu table (ViewpointInteract.finish's format).

    So, only while Viewpoint is there:
    - found: after Viewpoint's own finds, one entry per square around the player (3x3, same level, a square
      the player can reach, as Viewpoint's own corpse finder) with an animal carcass on it. The id is the
      IsoDeadBody itself (Java compares ids every poll, so it has to stay the same object), the pin is the
      game's fully transparent media/ui/cursor_blank.png (Viewpoint's pin shader discards alpha 0, so
      nothing is drawn).
    - harvest: an IsoDeadBody id gets the carcass's own submenu, built the way the game builds it for a
      right-click: AnimalContextMenu.doAnimalBodyMenu(context, playerNum, body) on the player's (hidden)
      context menu. That function is where every animal-corpse option comes from (the Java side of the
      world menu, ISWorldObjectContextMenuLogic.createMenuEntries, calls it once it has an "animalbody";
      the grab and burn code skips animal bodies), and the Hunting skill wraps it for Quarter. Viewpoint's
      own collect / label / finish then turn it into its menu table, as its forage harvest does. Viewpoint
      drops ISWorldObjectContextMenu.onGrabCorpseItem everywhere (its skip list); for this one menu it is
      let through, as it is the carcass's "Pick up".
      Not through ViewpointInteract.harvest (the whole world menu for { body }, ~700 options): in the
      owner's 2026-11-25 test that returned nil from ISWorldObjectContextMenu.createMenu for most carcasses
      (opossum and alligator got a menu; coyote, wolf, elk bull, moose bull, feral boar, bobcat kitten did
      not), with no error logged. The exact exit was not pinned down (fetch counts the body, so it is not
      the "fetch.c == 0" exit); building the submenu directly needs none of createMenu's gates. The old
      route stays as the fallback when one of the pieces above is missing.
    Human and zombie corpses are untouched (Viewpoint's own loot list); every other find goes to
    Viewpoint's own harvest.

    Viewpoint's files are never edited. Without Viewpoint nothing here runs: install() finds no
    ViewpointForage table and returns. The hook goes in at OnGameBoot / OnPreMapLoad (before the loading
    screen, where Viewpoint already draws frames, and the game's Java caches a Lua function the first time
    it looks one up by name) and again at OnGameStart (a server that does not list Viewpoint: its Java runs
    its Lua files at the start of IngameState.enter, which also clears that cache). Only once per table.

    Limits: the aim box sits over the middle of the carcass's square, not on the body, and Viewpoint draws
    no outline for a find; Viewpoint takes at most 32 finds, ours after its foraging pins.
    Console: "[HuntingAnimals] Viewpoint: ..." once on install, then once per animal type for each step:
    offered (square and where the body lies on it), harvest reached, the menu built (options in the
    submenu, how many Viewpoint's filter kept, their labels), or the step that failed and why.
]]

local BLANK_PIN = "media/ui/cursor_blank.png"   -- vanilla, 32x32, every pixel alpha 0 (checked in 42.22)

local function log(msg)
    print("[HuntingAnimals] Viewpoint: " .. tostring(msg))
end

local told = {}
local function tellOnce(key, msg)
    if told[key] then return end
    told[key] = true
    log(msg)
end

local blankPin = nil
local function pin()
    blankPin = blankPin or getTexture(BLANK_PIN)   -- a miss is asked again at the next install event
    return blankPin
end

local function isCarcass(o)
    return o ~= nil and instanceof(o, "IsoDeadBody") and o:isAnimal()
end

local function kindOf(body)
    local ok, t = pcall(function() return body:getAnimalType() end)
    if ok and t ~= nil then return tostring(t) end
    return "animal"
end

-- the squares Viewpoint's own corpse finder looks at (LootTargets.collect: 3x3, here or reachable)
local function carcasses(player, out)
    local here = player and player:getCurrentSquare()
    local texture = pin()
    if not here or not texture or player:getVehicle() then return end
    local cell = getCell()
    local x0, y0, z = here:getX(), here:getY(), here:getZ()
    for dy = -1, 1 do
        for dx = -1, 1 do
            local sq = cell:getGridSquare(x0 + dx, y0 + dy, z)
            if sq and (sq == here or here:canReachTo(sq)) then
                local bodies = sq:getStaticMovingObjects()
                for i = 0, (bodies and bodies:size() or 0) - 1 do
                    local o = bodies:get(i)
                    if isCarcass(o) then
                        -- one per square: they would share the square's one aim box
                        local n = #out
                        out[n + 1], out[n + 2], out[n + 3], out[n + 4] = o, sq:getX(), sq:getY(), sq:getZ()
                        out[n + 5], out[n + 6], out[n + 7], out[n + 8], out[n + 9] = texture, false, false, true, false
                        local kind = kindOf(o)
                        if not told["offered:" .. kind] then
                            tellOnce("offered:" .. kind, ("offering a dead %s to its aim: square %s,%s,%s, body at %.2f,%.2f from the square's centre (the aim box is 0.6 wide there)")
                                :format(kind, tostring(sq:getX()), tostring(sq:getY()), tostring(sq:getZ()),
                                    o:getX() - (sq:getX() + 0.5), o:getY() - (sq:getY() + 0.5)))
                        end
                        break
                    end
                end
            end
        end
    end
end

local function holds(sq, body)
    local bodies = sq and sq:getStaticMovingObjects()
    return bodies ~= nil and bodies:contains(body)
end

-- the square it still lies on (picked up, butchered away or removed since the last poll: nil)
local function lying(body)
    local sq = body:getSquare()
    if holds(sq, body) then return sq end
    sq = body:getCurrentSquare()
    if holds(sq, body) then return sq end
    sq = getCell():getGridSquare(math.floor(body:getX()), math.floor(body:getY()), math.floor(body:getZ()))
    if holds(sq, body) then return sq end
    return nil
end

local function labelsOf(list)
    local names = {}
    for i, a in ipairs(list) do names[i] = tostring(a.name) .. (a.enabled == false and " (greyed)" or "") end
    return table.concat(names, ", ")
end

-- the old route: Viewpoint's own builder, the whole world menu for { body } (only when a piece of the
-- direct build is missing)
local function viaViewpoint(player, body, kind)
    local VI = ViewpointInteract
    local state = VI.state
    VI.state = function(...)
        local s = state(...)
        local grab = ISWorldObjectContextMenu and ISWorldObjectContextMenu.onGrabCorpseItem
        if grab and type(s) == "table" and type(s.skip) == "table" then s.skip[grab] = nil end
        return s
    end
    local ok, result = pcall(VI.harvest, player, body)
    VI.state = state
    if not ok then error(result) end
    if type(result) == "table" then
        if result.why then
            tellOnce("old why:" .. kind, ("a dead %s got no menu: Viewpoint's builder (ViewpointInteract.harvest, the world menu for the body): %s")
                :format(kind, tostring(result.why)))
        else
            local labels = type(result.labels) == "table" and result.labels or {}
            tellOnce("old menu:" .. kind, ("menu for a dead %s through Viewpoint's builder: %s, %d actions of %s options seen: %s")
                :format(kind, tostring(result.title), #labels, tostring(result.seen), table.concat(labels, ", ")))
        end
    end
    return result
end

local function carcassMenu(player, body)
    local kind = kindOf(body)
    local function fail(step, why)
        tellOnce("why:" .. kind .. ":" .. step, ("a dead %s got no menu: %s: %s"):format(kind, step, tostring(why)))
        return { why = kind .. ", " .. step .. ": " .. tostring(why) }
    end

    local sq = lying(body)
    if not sq then return fail("lying", "the carcass is gone from its square") end
    tellOnce("reached:" .. kind, ("harvest reached for a dead %s (square %s,%s,%s)")
        :format(kind, tostring(sq:getX()), tostring(sq:getY()), tostring(sq:getZ())))

    local VI, W = ViewpointInteract, ISWorldObjectContextMenu
    local bodyMenu = AnimalContextMenu and AnimalContextMenu.doAnimalBodyMenu   -- now: the Hunting skill wraps it
    local missing = {}
    if type(bodyMenu) ~= "function" then missing[#missing + 1] = "AnimalContextMenu.doAnimalBodyMenu" end
    for _, name in ipairs({ "menu", "state", "collect", "label", "finish" }) do
        if type(VI[name]) ~= "function" then missing[#missing + 1] = "ViewpointInteract." .. name end
    end
    if not (ISContextMenu and type(ISContextMenu.get) == "function") then missing[#missing + 1] = "ISContextMenu.get" end
    if #missing > 0 then
        tellOnce("missing", "the direct carcass menu cannot be built (missing " .. table.concat(missing, ", ")
            .. "); using Viewpoint's own builder")
        return viaViewpoint(player, body, kind)
    end

    local playerNum = player:getPlayerNum()
    local open, why = VI.menu(playerNum)                    -- a placement cursor, or the right-click menu open
    if not open then return { why = why } end
    if player:getVehicle() then return fail("vehicle", "the player is in a vehicle (the game offers no carcass menu there)") end
    -- ISWorldObjectContextMenu.createMenu's clean exits (no menu, no error): this route needs none of them
    -- and builds anyway (while paused the actions just queue), but logs each once when it holds, so the
    -- nil the old route gave can be named
    local exits = {
        { "paused", function() return UIManager.getSpeedControls():getCurrentGameSpeed() == 0 end },
        { "disableWorldMenu", function() return ISWorldObjectContextMenu.disableWorldMenu == true end },
        { "world map open", function() return ISWorldMap_instance ~= nil and ISWorldMap_instance:isVisible() end },
        { "asleep", function() return player:isAsleep() end },
        { "trading window open", function()
            local ui = ISTradingUI and ISTradingUI.GetUIForPlayer(player)
            return ui ~= nil and ui:isVisible()
        end },
    }
    for _, e in ipairs(exits) do
        local okE, holdsNow = pcall(e[2])
        if okE and holdsNow then
            tellOnce("exit:" .. e[1], ("building a dead %s's menu while the game's world menu would refuse (%s)"):format(kind, e[1]))
        end
    end
    if SafeHouse and SafeHouse.isSafehouseAllowInteract then
        local okS, allowed = pcall(SafeHouse.isSafehouseAllowInteract, sq, player)
        if okS and allowed == false then return fail("safehouse", "a safehouse here does not let this player interact") end
    end

    -- the game's world-menu tooltips are pooled and given back at the start of every world menu
    -- (ISWorldObjectContextMenu.createMenu): do the same, the carcass menu takes one or two
    if W and type(W.tooltipsUsed) == "table" and type(W.tooltipPool) == "table" then
        for _, tip in ipairs(W.tooltipsUsed) do table.insert(W.tooltipPool, tip) end
        table.wipe(W.tooltipsUsed)
    end

    local context = ISContextMenu.get(playerNum, 0, 0)       -- the same object as open: hidden again below
    local built, buildErr = pcall(bodyMenu, context, playerNum, body)
    local list, state, top, subCount = {}, { seen = 0 }, 0, nil
    local collected, collectErr = pcall(function()
        top = (context.numOptions or 1) - 1
        local last = top > 0 and context.options[context.numOptions - 1] or nil
        if last and last.subOption then
            local sub = context:getSubMenu(last.subOption)
            subCount = sub and (sub.numOptions or 1) - 1 or nil
        end
        state = VI.state(body, nil, player)
        local grab = W and W.onGrabCorpseItem
        if grab and type(state.skip) == "table" then state.skip[grab] = nil end
        VI.collect(context, 0, nil, list, state)
    end)
    open:hideAndChildren()

    if not built then
        tellOnce("build error:" .. kind, ("AnimalContextMenu.doAnimalBodyMenu failed for a dead %s: %s (keeping what it added before that: %d top options, %s in its submenu)")
            :format(kind, tostring(buildErr), top, tostring(subCount)))
    end
    if not collected then
        return fail("collect", "Viewpoint's filter (ViewpointInteract.collect) failed: " .. tostring(collectErr))
    end
    if top == 0 then
        return fail("build", "the game's carcass menu added nothing" .. (built and "" or (" (" .. tostring(buildErr) .. ")")))
    end
    if #list == 0 then
        return fail("filter", ("the game's carcass menu had %d top options and %s in its submenu, Viewpoint's filter kept none (%d looked at)")
            :format(top, tostring(subCount), state.seen or 0))
    end

    for _, a in ipairs(list) do a.name = VI.label(a, state.title) end
    local title = state.title
    if not title then
        local okN, name = pcall(function() return body:getCustomName() end)
        title = okN and name or nil
    end
    tellOnce("menu:" .. kind, ("menu for a dead %s (%s): its submenu had %s options, Viewpoint's filter kept %d: %s")
        :format(kind, tostring(title), tostring(subCount), #list, labelsOf(list)))
    VI.target = { square = sq, object = body }
    local icon = ViewpointInteractIcons and ViewpointInteractIcons.thing and ViewpointInteractIcons.thing(body) or nil
    return VI.finish(list, title, state.seen or 0, icon)
end

local function install(last)
    local F, I = ViewpointForage, ViewpointInteract
    if type(F) ~= "table" or type(I) ~= "table" then return end
    if F.huntingAnimalsCarcasses then return end
    if type(F.found) ~= "function" or type(F.harvest) ~= "function"
            or type(I.harvest) ~= "function" or type(I.state) ~= "function" then
        tellOnce("shape", "its Lua is not the shape this was written for; dead animals get no menu")
        return
    end
    if not pin() then
        if last then tellOnce("pin", BLANK_PIN .. " did not load; dead animals get no menu") end
        return
    end

    local found, harvest = F.found, F.harvest

    F.found = function(player, reach)
        local out = found(player, reach)
        local extra = {}
        local ok, err = pcall(carcasses, player, extra)
        if not ok then
            tellOnce("found", "looking for carcasses failed: " .. tostring(err))
            return out
        end
        if #extra == 0 then return out end
        if type(out) ~= "table" then return extra end
        for i = 1, #extra do out[#out + 1] = extra[i] end
        return out
    end

    F.harvest = function(player, id)
        if isCarcass(id) then return carcassMenu(player, id) end
        return harvest(player, id)
    end

    F.huntingAnimalsCarcasses = true
    log("hooked its find targets: a dead animal under the crosshair gets the interaction menu")
end

Events.OnGameBoot.Add(function() install(false) end)
if Events.OnPreMapLoad then Events.OnPreMapLoad.Add(function() install(false) end) end
Events.OnGameStart.Add(function() install(true) end)
