--***********************************************************************
-- Railroader / RR_SwitchMenu  (Stage 2: throw a switch from the world menu)
--
-- Right-click a switch tile (an industry_railroad_05_* turnout piece) that sits
-- near a registered switch -> a "Railroad switch" submenu with two radio options:
--   * Main line (straight)  = NORMAL
--   * Diverging track        = REVERSE
-- the current one checked. Anchoring is by PROXIMITY to the switch's fork coord
-- (RR_TrackGraph data), gated on the clicked square carrying a turnout sprite, so
-- plain running rail (industry_railroad_01_*) never shows the menu.
--
-- Picking an option does NOT flip the switch on the spot: the survivor walks to
-- the stand and works the lever through a timed action with a progress bar
-- (RR_SwitchAction / ISRRThrowSwitch), which is where the state actually changes.
--
-- State lives in RR_TrackGraph (in memory) and is mirrored to the save's RR_World
-- ModData by RR_SwitchPersist, so a thrown switch survives reload. A loco approaching
-- the fork picks up the state via RR_TrainEntity.reanchor. Placing switch tiles on
-- bare forks is the remaining step.
--***********************************************************************

print("[Railroader] RR_SwitchMenu.lua: loading...")
require("Railroader/RR_TrackGraph")
require("Railroader/RR_Coupling")
require("Railroader/RR_Body")
require("Railroader/RR_SwitchAction")

local SwitchMenu = {}
local SWITCH_SPRITE_PREFIX = "industry_railroad_05_"   -- turnout pieces (T-dump: _52.._55)
-- A turnout-sprite tile is tied to a registered switch only if that switch's fork
-- `at` is within this many tiles (a real turnout sprite sits a few tiles off the fork
-- point). This is NOT a "click near the switch" radius: the clicked tile must itself
-- be a turnout tile (or the switch's exact `place` tile) -- see switchAtSquare.
local ASSOC_RADIUS = 5

--------------------------------------------------------------------------
-- findSwitchObject(sq): the turnout IsoObject on the square, or nil. The action
-- needs the OBJECT (faceThisObject), not just the square.
--------------------------------------------------------------------------
-- getSpriteName(), not getSprite():getName(): a turnout WE placed carries its tile name
-- in the object's own field. Until 2026-08-10 the sprite behind it was anonymous and
-- nameless (see RR_SwitchPlace's header for the crash that cost), so this function
-- silently found nothing on the 45 switches the mod draws itself -- the menu still
-- appeared, through the exact-`place`-tile branch of switchAtSquare, but the survivor
-- was walked to and turned toward whatever object happened to be first on the square
-- instead of the points.
local function findSwitchObject(sq)
    if not sq then return nil end
    local objs = sq:getObjects()
    for i = 0, objs:size() - 1 do
        local o    = objs:get(i)
        local name = o.getSpriteName and o:getSpriteName()
        if not name then
            local spr = o:getSprite()
            name = spr and spr:getName()
        end
        if name and string.sub(name, 1, #SWITCH_SPRITE_PREFIX) == SWITCH_SPRITE_PREFIX then
            return o
        end
    end
    return nil
end

--------------------------------------------------------------------------
-- switchAtSquare(sq): the registered switch whose tile this square IS, or nil.
-- STRICT -- the menu appears only on the switch's own tile:
--   * a placed switch matches its exact `place` tile, and
--   * any switch matches a tile that carries a turnout sprite whose nearest fork
--     `at` is within ASSOC_RADIUS (so a stray vanilla turnout elsewhere is ignored).
-- Returns baseId, sw, how ("place" | "sprite").
--------------------------------------------------------------------------
local function switchAtSquare(sq)
    if not (sq and RR.TrackGraph and RR.TrackGraph.defs) then return nil end
    local x, y, z = math.floor(sq:getX()), math.floor(sq:getY()), math.floor(sq:getZ())
    local hasTurnout = findSwitchObject(sq) ~= nil
    local bBase, bSw, bD
    for baseId, def in pairs(RR.TrackGraph.defs) do
        for _, sw in ipairs(def.switches) do
            local p = sw.place
            if p and math.floor(p.x) == x and math.floor(p.y) == y and math.floor(p.z or 0) == z then
                return baseId, sw, "place"
            end
            if hasTurnout then
                local dx, dy = sw.at.x - x, sw.at.y - y
                local d = dx * dx + dy * dy
                if (not bD) or d < bD then bBase, bSw, bD = baseId, sw, d end
            end
        end
    end
    if hasTurnout and bSw and bD <= (ASSOC_RADIUS * ASSOC_RADIUS) then
        return bBase, bSw, "sprite"
    end
    return nil
end

--------------------------------------------------------------------------
-- lockedBy(baseId, sw) -> the record (a train or a standing cut) whose span, coupler to
-- coupler plus RR_Coupling.lockPad (2 tiles for a train, 4 for a cut), covers this switch, or
-- the registry row of a WAITING cut that holds it -- or nil. THE TRAIN HOLDS THE
-- POINTS (owner, 2026-09-18): thrown under a train, a switch re-seated every unit past it onto
-- the other leg in one tick. The rule is RR_Coupling.switchLockedBy, the same one the server's
-- `switch` command asks; this only hands it every record with bodies (RR_Body.records).
--------------------------------------------------------------------------
local lockScratch = {}
local function headHalfOf(rec)
    if RR.Cars and RR.Cars.headHalfCoupler and rec.animal then return RR.Cars.headHalfCoupler(rec) end
    return select(1, RR.Body.extents(0.7)) * 0.5
end
-- The cut registry holds the points of a cut whose first car has not streamed in (a WAITING cut,
-- 2026-09-25). A connected client has no registry of its own (the server's ModData is not sent),
-- so it asks none and the server's `switch` command, which does, answers for it.
local function cutRows()
    if RR.MPClient then return nil end
    if not (RR.Cuts and RR.Cuts.registry) then return nil end
    local ok, reg = pcall(RR.Cuts.registry)
    return ok and reg or nil
end
function SwitchMenu.lockedBy(baseId, sw)
    if not (RR.Coupling and RR.Coupling.switchLockedBy and RR.Body and RR.Body.records) then return nil end
    return RR.Coupling.switchLockedBy(RR.Body.records(lockScratch), baseId, sw, headHalfOf, nil, cutRows())
end
SwitchMenu.LOCKED_KEY = "IGUI_RR_SwitchOccupied"

local function sayLocked(playerObj)
    pcall(function()
        local t = getText(SwitchMenu.LOCKED_KEY)
        if not t or t == SwitchMenu.LOCKED_KEY then t = "A train is standing on the switch - it cannot be thrown" end
        HaloTextHelper.addBadText(playerObj, t)
    end)
end
SwitchMenu.sayLocked = sayLocked

--------------------------------------------------------------------------
-- throw(baseId, switchId, state, playerObj, sq) -> true | nil, "unknown" | "badstate" | "occupied"
--
-- THE ONE DEFINITION OF A HAND THROW IN SINGLEPLAYER (2026-10-19). It was written twice --
-- ISRRThrowSwitch:perform (the menu's bar) and TrainEntity.toggleNearestSwitch (the debug N
-- key) -- and RR.API.requestThrowSwitch would have been the third copy. All three call this:
-- the lock (a train or a standing cut holds the points -- lockedBy, asked again in the frame
-- that commits), the state, the player's lever remembered over what the wheels set
-- (forgetSprung), the save, the lever's sound at the points and the halo for whoever threw
-- it. The WALK and the BAR are deliberately not here: they belong to the man at the stand and
-- the action that models him, not to the throw. A lever already where it is asked to go
-- answers true and moves nothing. `playerObj` nil = nobody to tell (a mod); `sq` nil = the
-- square under the switch's own fork point.
--------------------------------------------------------------------------
local function switchById(baseId, switchId)
    local def = RR.TrackGraph and RR.TrackGraph.defs and RR.TrackGraph.defs[baseId]
    for _, s in ipairs((def and def.switches) or {}) do
        if s.id == switchId then return s end
    end
    return nil
end

local function squareOf(sw)
    local sq
    pcall(function()
        local cell = getCell()
        sq = cell and cell:getGridSquare(math.floor(sw.at.x), math.floor(sw.at.y), math.floor(sw.at.z or 0))
    end)
    return sq
end

function SwitchMenu.throw(baseId, switchId, state, playerObj, sq)
    if not (RR.TrackGraph and RR.TrackGraph.has(baseId)) then return nil, "unknown" end
    local sw = switchById(baseId, switchId)
    if not sw then return nil, "unknown" end
    if state ~= "normal" and state ~= "reverse" then return nil, "badstate" end
    if RR.TrackGraph.getState(baseId, switchId) == state then return true end
    if SwitchMenu.lockedBy(baseId, sw) then
        if playerObj then sayLocked(playerObj) end
        return nil, "occupied"
    end
    RR.TrackGraph.setState(baseId, switchId, state)
    if RR.SwitchPersist and RR.SwitchPersist.forgetSprung then
        pcall(RR.SwitchPersist.forgetSprung, baseId, switchId)   -- his lever now, not the wheels'
    end
    if RR.SwitchPersist then pcall(RR.SwitchPersist.save) end   -- persist across reload
    -- The points slam over: a POSITIONAL world one-shot at the turnout (see throwSound's note on
    -- why not the character's emitter). Only on a throw that happened.
    ISRRThrowSwitch.throwSound(sq or squareOf(sw))
    print(string.format("[Railroader] switch '%s' (%s) thrown to %s.",
          tostring(switchId), tostring(baseId), state))
    if playerObj then ISRRThrowSwitch.sayThrown(playerObj, state) end
    return true
end

--------------------------------------------------------------------------
-- onSet: walk to the stand, then throw it (timed action + progress bar). The
-- state is NOT changed here -- ISRRThrowSwitch:perform does it once the work is
-- actually finished, so an interrupted walk/throw leaves the switch as it was.
--------------------------------------------------------------------------
function SwitchMenu.onSet(worldobjects, playerNum, object, baseId, switchId, state)
    if not RR.TrackGraph then return end
    if RR.TrackGraph.getState(baseId, switchId) == state then return end   -- already there
    local playerObj = getSpecificPlayer(playerNum)
    if not (playerObj and object) then return end
    local sw = nil
    local def = RR.TrackGraph.defs and RR.TrackGraph.defs[baseId]
    for _, s in ipairs((def and def.switches) or {}) do if s.id == switchId then sw = s end end
    if sw and SwitchMenu.lockedBy(baseId, sw) then sayLocked(playerObj); return end
    if luautils.walkAdj(playerObj, object:getSquare()) then
        ISTimedActionQueue.add(ISRRThrowSwitch:new(playerObj, object, baseId, switchId, state))
    end
end

--------------------------------------------------------------------------
-- OnFillWorldObjectContextMenu: add the switch submenu ONLY when the clicked square
-- IS a switch's tile (switchAtSquare -- a turnout tile, or a placed switch's exact
-- stand tile). The turnout tile, if present, is what the survivor walks to / faces;
-- otherwise the first clicked object.
-- Signature: (playerNum, context, worldobjects, test).
--------------------------------------------------------------------------
--------------------------------------------------------------------------
-- UNDER A 3D RENDERER (Task 3.G, 2026-10-30; owner's rule): the clicked square lies at the hit's
-- level and is usually missing, so the switch is found by the PLAYER -- a square within REACH_3D of
-- him that IS a switch's tile by the same switchAtSquare rule, the one nearest the FOCUS (the 3D pick
-- point, or a point along the crosshair) when two qualify. SwitchMenu.src counts the source.
--------------------------------------------------------------------------
SwitchMenu.REACH_3D = 2.5          -- tiles from the player to the switch tile's centre (owner)
SwitchMenu.src = SwitchMenu.src or {}
function SwitchMenu.switchNear(p, fx, fy)
    if not (p and getCell) then return nil end
    local cell = getCell()
    if not cell then return nil end
    local px, py = p:getX(), p:getY()
    local bx, by, z = math.floor(px), math.floor(py), math.floor(p:getZ() or 0)
    local r = math.ceil(SwitchMenu.REACH_3D)
    local cands = {}
    for dx = -r, r do
        for dy = -r, r do
            local cx, cy = bx + dx + 0.5, by + dy + 0.5
            local ex, ey = cx - px, cy - py
            if ex * ex + ey * ey <= SwitchMenu.REACH_3D * SwitchMenu.REACH_3D then
                local sq = cell:getGridSquare(bx + dx, by + dy, z)
                local baseId, sw = switchAtSquare(sq)
                if sw then cands[#cands + 1] = { sq = sq, baseId = baseId, sw = sw, x = cx, y = cy } end
            end
        end
    end
    if #cands == 0 then return nil end
    local k = RR.View.nearestTo(cands, fx or px, fy or py, function(c, x, y)
        return math.sqrt((c.x - x) ^ 2 + (c.y - y) ^ 2)
    end)
    local c = cands[k or 1]
    return c.baseId, c.sw, c.sq
end

function SwitchMenu.OnFill(playerNum, context, worldobjects, test)
    -- ...unless the netcode is live: RR_SwitchAction became a sendClientCommand in M1, so a
    -- connected client no longer throws points locally -- it asks, and the server answers to
    -- everyone. That is the desync this guard was written against, now solved rather than
    -- avoided, so the menu has to exist. Solo and co-op host read exactly as before.
    if RR.MP and RR.MP.blocked() and not RR.MPClient then return end   -- points thrown
                                                     -- client-side desync (RR_MP)
    if not (RR.TrackGraph and RR.TrackGraph.defs) then return end

    -- The clicked square + a fallback object to face (all objects share the square).
    local sq, firstObj, baseId, sw
    local V = RR.View
    local pl = getSpecificPlayer and getSpecificPlayer(playerNum)
    local fx, fy, how = nil, nil, "screen"
    if V and V.focus and pl then fx, fy, how = V.focus(pl) end
    if how == "none" then return end      -- the mouse looks (3D crosshair): no menu of ours
    if fx then
        baseId, sw, sq = SwitchMenu.switchNear(pl, fx, fy)
        if not sw then return end
        local objs = sq:getObjects()
        firstObj = objs and objs:size() > 0 and objs:get(0) or nil
    else
        for _, o in ipairs(worldobjects) do
            firstObj = firstObj or o
            local s = o:getSquare()
            if s then sq = s; break end
        end
        if not sq then return end

        baseId, sw = switchAtSquare(sq)
        if not sw then return end
    end
    if not test and V and V.countSource then V.countSource(SwitchMenu.src, how) end

    local object = findSwitchObject(sq) or firstObj
    if not object then return end

    -- CONTROLLER (2026-08-05): a pad has no cursor -- its interact button builds this menu
    -- from the squares the survivor is standing on and facing, but only after a TEST pass
    -- in which some handler declares it has an entry (ISWorldObjectContextMenu:122 + :216).
    -- Without this answer a controller player could never throw a switch, i.e. could never
    -- leave the line he started on.
    if test then return ISWorldObjectContextMenu.setTest() end

    local cur   = RR.TrackGraph.getState(baseId, sw.id)
    local top   = context:addOption(getText("IGUI_RR_Switch"), worldobjects, nil)
    local sub   = ISContextMenu:getNew(context)
    context:addSubMenu(top, sub)

    local oMain = sub:addOption(getText("IGUI_RR_SwitchMain"),    worldobjects, SwitchMenu.onSet, playerNum, object, baseId, sw.id, "normal")
    local oDiv  = sub:addOption(getText("IGUI_RR_SwitchDiverge"), worldobjects, SwitchMenu.onSet, playerNum, object, baseId, sw.id, "reverse")
    sub:setOptionChecked(oMain, cur == "normal")
    sub:setOptionChecked(oDiv,  cur == "reverse")
    -- a train on the points: the position it is NOT in is greyed, with the reason
    if SwitchMenu.lockedBy(baseId, sw) then
        local other = (cur == "reverse") and oMain or oDiv
        other.notAvailable = true
        local tt = ISWorldObjectContextMenu.addToolTip and ISWorldObjectContextMenu.addToolTip() or nil
        if tt then tt.description = getText(SwitchMenu.LOCKED_KEY); other.toolTip = tt end
    end
end

Events.OnFillWorldObjectContextMenu.Add(SwitchMenu.OnFill)
if RR.View and RR.View.addMenuProbe then RR.View.addMenuProbe("switch", function(...) return SwitchMenu.OnFill(...) end) end

RR = RR or {}
RR.SwitchMenu = SwitchMenu
print("[Railroader] RR_SwitchMenu.lua: loaded OK")
return SwitchMenu
