--***********************************************************************
-- Railroader / RR_DieselFluidBridge  -- CLIENT adapter that puts a fuel menu ON THE
-- LOCOMOTIVE (right-click the loco in the world, exactly like a car), and moves the
-- modded `Diesel` fluid between the player's cans and the loco's abstract fuel tank
-- (RR_Engine.fuel). Two directions, both TIMED ACTIONS (RR_FuelActions):
--   * "Pour diesel into locomotive"   can -> loco  (no tool)
--   * "Siphon diesel from locomotive" loco -> can  (needs a HOSE, like a car)
--
-- Like the vehicle menu, the options live on the vehicle/loco, and the CAN + HOSE
-- are found automatically in the player's inventory. Detection of the clicked loco
-- mirrors ISVehicleMenu: `IsoObjectPicker.Instance:PickTarget(mouse)` returns the
-- IsoMovingObject under the cursor (our loco is an IsoAnimal), with a nearest-loco
-- fallback so a near-miss click still works.
--
-- All "how much moves" math is the pure, unit-tested RR_DieselFluid; this file only
-- picks the loco/can/hose, gates the menu, and hands the transfer to the timed
-- actions. Instant Bridge.*Now() helpers remain for console debugging.
--***********************************************************************

print("[Railroader] RR_DieselFluidBridge.lua: loading...")

local Diesel = require("Railroader/RR_DieselFluid")
local Engine = require("Railroader/RR_Engine")
local Repair = require("Railroader/RR_Repair")   -- M6: the wrench / duct-tape rules
require("Railroader/RR_Body")     -- hull geometry for the reach test (RR.Body)

local Bridge = {}

-- How close (tiles) the player must be to a loco to fuel it -- measured from the
-- loco's DRAWN HULL (hullDistTo below), not from the animal's centre.
--
-- ARM'S LENGTH (owner, 2026-07-30). It was 8 tiles TO THE CENTRE, which for a ~15-tile
-- body is not one reach but several: ~6.4 tiles of clear ground abeam the cab, and
-- barely half a tile past the nose. Hull-relative, one number means the same thing all
-- the way round the loco -- and it is the same number, and the same geometry, as the
-- E-key boarding reach (RR_Ride.MOUNT_REACH): if you are close enough to climb aboard,
-- you are close enough to tip a can in.
--
-- WHY 2.0 AND NOT 1.0: the collider's hard keep-out sweep (RR_Collider.ejectIntruders)
-- pushes anything that is not the driver out to the MESH BBOX edge + EJECT_MARGIN, and
-- the bbox overhangs the drawn hull by RR_Body.END_TRIM (1.5) at each end. So the
-- closest a survivor can physically stand is ~0.45 tiles off the flank but ~1.65 off
-- the nose -- a reach of 1.0 would work alongside the loco and silently refuse at the
-- ends, which reads as a bug. 2.0 clears the standoff everywhere and still means "you
-- are standing at the loco".
Bridge.REACH_TILES = 2.0

-- Any FluidContainer counts as the vessel -- not just the modded can. Vanilla
-- PetrolCan, a plastic bottle, whatever the survivor has. What is IN it is another
-- matter: the loco burns DIESEL ONLY (Diesel.isDiesel / Diesel.acceptsFluid), so
-- petrol is neither a valid source to pour nor a valid target to siphon into.

local function fuelCap()
    return (Engine and Engine.C and Engine.C.FUEL_CAP) or 600
end

-- the modded `Diesel` FluidType object to hand to FluidContainer:addFluid. B42 keys
-- modded fluids by their script name, so Fluid.Get(name) resolves ours; the raw
-- string is the last-ditch fallback if the lookup is unavailable.
function Bridge.dieselFluid()
    return (Fluid and Fluid.Get and Fluid.Get(Diesel.FLUID)) or Diesel.FLUID
end

--------------------------------------------------------------------------
-- Can inspection.
--------------------------------------------------------------------------
-- true if the item can hold fluid (has a FluidContainer). No specific item type is
-- required -- any container works; the FLUID is what we are strict about.
function Bridge.isOurCan(item)
    return item ~= nil and item.getFluidContainer ~= nil and item:getFluidContainer() ~= nil
end

-- the FluidType name currently in the container ("Diesel", "Petrol", ...), or nil
-- when it is empty / not a container at all.
function Bridge.fluidName(item)
    if not Bridge.isOurCan(item) then return nil end
    local prim = item:getFluidContainer():getPrimaryFluid()
    if not prim then return nil end
    return prim:getFluidTypeString()
end

-- litres of DIESEL currently in the container (0 if empty or holding anything else).
function Bridge.canLitres(item)
    if not Diesel.isDiesel(Bridge.fluidName(item)) then return 0 end
    return item:getFluidContainer():getAmount()
end

-- free room to siphon diesel into (litres). Only an EMPTY container or one already
-- holding diesel qualifies -- we won't top up a petrol can (or a water bottle) with
-- diesel, the same rule the fluid's empty BlendWhiteList states.
function Bridge.canFree(item)
    if not Bridge.isOurCan(item) then return 0 end
    if not Diesel.acceptsFluid(Bridge.fluidName(item)) then return 0 end
    return item:getFluidContainer():getFreeCapacity()
end

-- the diesel can in inventory with the MOST diesel (to pour), or nil.
function Bridge.bestPourCan(inv)
    if not inv then return nil end
    local items, best, bestL = inv:getItems(), nil, 0
    for i = 0, items:size() - 1 do
        local it = items:get(i)
        local l = Bridge.canLitres(it)
        if l > bestL then best, bestL = it, l end
    end
    return best
end

-- the diesel can in inventory with the MOST free room (to siphon into), or nil.
function Bridge.bestSiphonCan(inv)
    if not inv then return nil end
    local items, best, bestF = inv:getItems(), nil, 0
    for i = 0, items:size() - 1 do
        local it = items:get(i)
        if Bridge.isOurCan(it) then
            local f = Bridge.canFree(it)
            if f > bestF then best, bestF = it, f end
        end
    end
    return best
end

--------------------------------------------------------------------------
-- findHose(inv) -> a siphon hose, or nil. Prefers the vanilla SIPHON_GAS tag (any
-- siphon-capable item counts), falls back to the concrete RubberHose type.
--------------------------------------------------------------------------
function Bridge.findHose(inv)
    if not inv then return nil end
    if ItemTag and ItemTag.SIPHON_GAS then
        local ok, h = pcall(function() return inv:getFirstTagRecurse(ItemTag.SIPHON_GAS) end)
        if ok and h then return h end
    end
    local items = inv:getItems()
    for i = 0, items:size() - 1 do
        local it = items:get(i)
        if it.getFullType and it:getFullType() == "Base.RubberHose" then return it end
        -- Tag fallback: B42 InventoryItem.hasTag takes an ItemTag ENUM ONLY -- there is
        -- no hasTag(String) overload (verified in the decompiled source). Passing a
        -- String throws "No implementation found for hasTag(Clothing, String)", and a
        -- failed Java invocation leaves the Kahlua call-frame corrupted, so EVERY later
        -- Java call in the session dies with "callFrame is null" -- which on the
        -- exit-to-menu Lua reload cascades into thousands of "derive of non-table"
        -- errors. pcall does NOT undo that VM corruption, so we must never make the
        -- bad call: use the enum. (The primary getFirstTagRecurse above already covers
        -- tagged items container-wide; this is belt-and-suspenders for a bare item.)
        if ItemTag and ItemTag.SIPHON_GAS and it.hasTag then
            local ok, tagged = pcall(function() return it:hasTag(ItemTag.SIPHON_GAS) end)
            if ok and tagged then return it end
        end
    end
    return nil
end

--------------------------------------------------------------------------
-- Loco lookup.
--------------------------------------------------------------------------
-- the active loco record whose animal is `animal`, or nil.
function Bridge.recForAnimal(animal)
    if not animal or not RR or not RR.TrainEntity or not RR.TrainEntity.active then return nil end
    for _, rec in ipairs(RR.TrainEntity.active) do
        if rec.animal == animal then return rec end
    end
    return nil
end

-- Distance (tiles) from the player to a loco record's DRAWN HULL -- 0 while standing
-- on the body itself. The pose is the one RR_TrainEntity applied this tick
-- (rec.lastPose, calibration included), so the box is where the model is; a record
-- with no pose yet (spawned this frame) falls back to centre distance less the hull
-- half-length. Same helper, same geometry and the same reasoning as the E-key boarding
-- reach in RR_Ride: for a 15-tile body, distance to the CENTRE is not a reach at all.
local function distTo(player, rec)
    if not rec.animal then return nil end
    local size = 0.7
    pcall(function() size = rec.animal:getAnimalSize() end)
    if rec.lastPose and RR.Body and RR.Body.hullDistance then
        return (RR.Body.hullDistance(rec.lastPose, size, player:getX(), player:getY()))
    end
    local dx = rec.animal:getX() - player:getX()
    local dy = rec.animal:getY() - player:getY()
    local d  = math.sqrt(dx * dx + dy * dy)
    local half = 0
    if RR.Body and RR.Body.hullExtents then half = RR.Body.hullExtents(size) * 0.5 end
    return math.max(0, d - half)
end

--------------------------------------------------------------------------
-- A UNIT OF THE TRAIN, NOT ONLY THE LOCOMOTIVE (Task 3.B-2 part 2, 2026-09-17). The wrench
-- works on a car from the ground at the CAR's hull, so the menu has to find the nearest
-- UNIT within reach -- the same REACH_TILES, measured to the same drawn hull, through
-- RR_Body.trainHullDistance (the one measure for every unit of the train). A locomotive
-- alone answers unit 1 at exactly the distance distTo always gave.
--------------------------------------------------------------------------
-- isCarUnit(rec, i): is unit i a CAR rather than her? Since sub-step 3g the list is in route
-- order and she may stand anywhere in it (cars coupled at her nose come first), so "unit 1 is
-- the locomotive" is no longer a rule: RR_Cars.isCar is, and this falls back to it only when
-- RR_Cars is absent (a harness), where the old reading is the only one there is.
local function isCarUnit(rec, i)
    if RR.Cars and RR.Cars.isCar then return RR.Cars.isCar(rec, i or 1) end
    return (i or 1) > 1
end

-- records(): every record with bodies -- the trains AND the standing cuts (sub-step 3f, owner
-- 2026-09-18: a car of a cut is inspected and repaired exactly like a car of a train). A cut has
-- no engine; `workable(rec)` is the one test for "this record can carry the menu".
local _recs = {}
local function records()
    if RR.Body and RR.Body.records then return RR.Body.records(_recs) end
    return (RR.TrainEntity and RR.TrainEntity.active) or {}
end
local function workable(rec)
    return rec and (rec.engine or rec.isCut) and rec.animal and not rec.animal:isDead()
end
Bridge.workable = workable

-- unitForAnimal(animal) -> rec, i : the record and unit index whose animal this is.
function Bridge.unitForAnimal(animal)
    if not animal or not RR or not RR.TrainEntity or not RR.TrainEntity.active then return nil end
    for _, rec in ipairs(records()) do
        local units = rec.units
        if rec.animal == animal then
            return rec, (RR.Cars and RR.Cars.headIndex and RR.Cars.headIndex(rec)) or 1
        end
        if units then
            for i = 1, #units do
                if isCarUnit(rec, i) and units[i].animal == animal then return rec, i end
            end
        end
    end
    return nil
end

-- unitDistTo(player, rec) -> i, dist : the nearest unit of this record and how far.
local function unitDistTo(player, rec)
    if not rec.animal then return nil end
    if rec.lastPose and RR.Body and RR.Body.trainHullDistance then
        local size = 0.7
        pcall(function() size = rec.animal:getAnimalSize() end)
        local i, d = RR.Body.trainHullDistance(rec, size, player:getX(), player:getY())
        if i then return i, d end
    end
    return 1, distTo(player, rec)
end

-- unitHull(rec, i, x, y) -> tiles from (x, y) to unit i's hull, or nil
local function unitHull(rec, i, x, y)
    local B = RR.Body
    if not (B and B.trainPose and B.trainGauge and B.hullDistanceBox) then return nil end
    local size = 0.7
    pcall(function() size = rec.animal:getAnimalSize() end)
    local p, g = B.trainPose(rec, i), B.trainGauge(rec, i, size)
    if not (p and g) then return nil end
    return B.hullDistanceBox(p, g.hh, g.wh, x, y)
end

-- UNDER A 3D RENDERER (Task 3.G, 2026-10-30) the screen mouse means nothing to IsoObjectPicker, so
-- the pick is skipped: every unit within REACH_TILES of the PLAYER is a candidate (the reach rule is
-- unchanged) and the one nearest the FOCUS -- the 3D pick point, or a point along the crosshair --
-- is taken; standing between her and a car, the one you look at. `Bridge.src` counts where the
-- target came from (RR.ClickMenu.report()).
Bridge.src = Bridge.src or {}
function Bridge.targetUnit3D(player, fx, fy)
    local cands = {}
    for _, rec in ipairs(records()) do
        if workable(rec) then
            local n = (rec.units and #rec.units) or 0
            if n == 0 then
                local i, d = unitDistTo(player, rec)
                if i and d and d <= Bridge.REACH_TILES then cands[#cands + 1] = { rec = rec, i = i } end
            else
                for i = 1, n do
                    local d = unitHull(rec, i, player:getX(), player:getY())
                    if d and d <= Bridge.REACH_TILES then cands[#cands + 1] = { rec = rec, i = i } end
                end
            end
        end
    end
    if #cands == 0 then return nil end
    local k = RR.View.nearestTo(cands, fx, fy, function(c, x, y)
        return unitHull(c.rec, c.i, x, y) or select(2, unitDistTo(player, c.rec))
    end)
    local c = cands[k or 1]
    return c.rec, c.i
end

-- targetUnit(player) -> rec, i : the unit under the mouse if it is ours and within reach,
-- else the nearest unit of any train within reach; nil if none is close.
function Bridge.targetUnit(player)
    if not player or not RR or not RR.TrainEntity or not RR.TrainEntity.active then return nil end
    local V = RR.View
    local fx, fy, how = nil, nil, "screen"
    if V and V.focus then fx, fy, how = V.focus(player) end
    Bridge.lastHow = how
    if how == "none" then return nil end  -- the mouse looks (3D crosshair): no menu of ours
    if fx then return Bridge.targetUnit3D(player, fx, fy) end
    if IsoObjectPicker and IsoObjectPicker.Instance and getMouseXScaled then
        local ok, picked = pcall(function()
            return IsoObjectPicker.Instance:PickTarget(getMouseXScaled(), getMouseYScaled())
        end)
        if ok and picked then
            local rec, i = Bridge.unitForAnimal(picked)
            if workable(rec) then
                local size = 0.7
                pcall(function() size = rec.animal:getAnimalSize() end)
                local p = RR.Body and RR.Body.trainPose and RR.Body.trainPose(rec, i)
                local g = RR.Body and RR.Body.trainGauge and RR.Body.trainGauge(rec, i, size)
                local d
                if p and g then d = RR.Body.hullDistanceBox(p, g.hh, g.wh, player:getX(), player:getY())
                else d = distTo(player, rec) end
                if d and d <= Bridge.REACH_TILES then return rec, i end
            end
        end
    end
    local best, bestI, bestD = nil, nil, Bridge.REACH_TILES
    for _, rec in ipairs(records()) do
        if workable(rec) then
            local i, d = unitDistTo(player, rec)
            if i and d and d <= bestD then best, bestI, bestD = rec, i, d end
        end
    end
    return best, bestI
end

-- nearest active loco within maxTiles, or nil.
function Bridge.nearestLoco(player, maxTiles)
    if not player or not RR or not RR.TrainEntity or not RR.TrainEntity.active then return nil end
    local best, bestD = nil, (maxTiles or Bridge.REACH_TILES)
    for _, rec in ipairs(RR.TrainEntity.active) do
        if rec.animal and rec.engine and not rec.animal:isDead() then
            local d = distTo(player, rec)
            if d and d <= bestD then best, bestD = rec, d end
        end
    end
    return best
end

-- the loco the player clicked on (PickTarget under the mouse), if it is one of ours
-- and within reach; else the nearest loco within reach. nil if none is close.
function Bridge.targetLoco(player)
    if RR.View and RR.View.menusOff and player and RR.View.menusOff(player) then return nil end
    local byP = RR.View and RR.View.byPlayer and player and RR.View.byPlayer(player)
    if IsoObjectPicker and IsoObjectPicker.Instance and getMouseXScaled and not byP then
        local ok, picked = pcall(function()
            return IsoObjectPicker.Instance:PickTarget(getMouseXScaled(), getMouseYScaled())
        end)
        if ok and picked then
            local rec = Bridge.recForAnimal(picked)
            if rec and rec.engine and not rec.animal:isDead() and distTo(player, rec) <= Bridge.REACH_TILES then
                return rec
            end
        end
    end
    return Bridge.nearestLoco(player, Bridge.REACH_TILES)
end

--------------------------------------------------------------------------
-- halo(player, text, good).
--------------------------------------------------------------------------
function Bridge.halo(player, text, good)
    if not player or not HaloTextHelper then return end
    if good then HaloTextHelper.addText(player, text)
    else HaloTextHelper.addBadText(player, text) end
end

--------------------------------------------------------------------------
-- Instant console/debug transfers (no timed action).
--------------------------------------------------------------------------
function Bridge.pourNow(player, item, rec)
    if not (item and rec and rec.engine) then return 0 end
    local fc = item:getFluidContainer()
    -- canLitres, not fc:getAmount() -- a container of petrol has litres but no diesel.
    local res = Diesel.pour(rec.engine.fuel, fuelCap(), Bridge.canLitres(item))
    if res.addedUnits <= 1e-6 then return 0 end
    fc:removeFluid(res.drawnLitres); rec.engine.fuel = res.newFuel
    return res.addedUnits
end

function Bridge.siphonNow(player, item, rec)
    if not (item and rec and rec.engine) then return 0 end
    if not Diesel.acceptsFluid(Bridge.fluidName(item)) then return 0 end
    local fc = item:getFluidContainer()
    local res = Diesel.siphon(rec.engine.fuel, fc:getAmount(), fc:getCapacity())
    if res.addedLitres <= 1e-6 then return 0 end
    fc:addFluid(Bridge.dieselFluid(), res.addedLitres); rec.engine.fuel = res.newFuel
    return res.drawnUnits
end

function Bridge.refuelNearestLoco(player)
    player = player or getPlayer()
    if not player then return 0 end
    local rec = Bridge.nearestLoco(player, Bridge.REACH_TILES)
    if not rec then Bridge.halo(player, getText("IGUI_RR_DieselNoLoco"), false); return 0 end
    local can = Bridge.bestPourCan(player:getInventory())
    if not can then Bridge.halo(player, getText("IGUI_RR_DieselNoCan"), false); return 0 end
    local added = Bridge.pourNow(player, can, rec)
    Bridge.halo(player, getText(added > 0 and "IGUI_RR_DieselPoured" or "IGUI_RR_DieselNoRoom"), added > 0)
    return added
end

--------------------------------------------------------------------------
-- The loco's world context menu: right-click the loco ->
--   "Pour diesel into locomotive"   (greyed: no diesel can / tank full)
--   "Siphon diesel from locomotive" (greyed: no hose / no empty can / tank empty)
-- The can + hose are found automatically in the player's inventory.
--------------------------------------------------------------------------
local function greyOut(opt, why)
    opt.notAvailable = true
    local tt = ISWorldObjectContextMenu.addToolTip and ISWorldObjectContextMenu.addToolTip() or nil
    if not tt and ISInventoryPaneContextMenu and ISInventoryPaneContextMenu.addToolTip then
        tt = ISInventoryPaneContextMenu.addToolTip()
    end
    if tt then tt.description = why; opt.toolTip = tt end
end

--------------------------------------------------------------------------
-- INSPECTING WHAT IS UNDER YOUR HAND (Task 3.B-2 part 2, owner 2026-09-17: *"раз у нас есть
-- механика, не позволяющая трогаться, если вагон сломан, надо дать игроку проверять кондицию
-- каждого вагона"* -- and *"как у частей машины, в %"*). A dead car holds the whole train, so
-- the player needs to know WHICH one. Vanilla's answer for a car is the mechanics panel: each
-- part a whole percent in a colour from the player's bad to good highlight colour.
--
-- ONE UNIT, THE ONE YOU STAND AT, NOT THE TRAIN. The first cut listed every unit of the consist
-- in one tooltip, and the owner turned it down the same evening: *"показывать только состояние
-- объекта, по которому кликает игрок -- он может осмотреть только объект рядом"*. A man
-- standing at the third car cannot see the first one. So the entry is **Inspect the car** at a
-- car and **Inspect the locomotive** at her -- with or without cars, by the same rule -- and its
-- tooltip is that unit alone: *Car 2: 25%*, *Locomotive: 85%*, plus the word that says why the
-- train will not move when it is this one (Car 1 is the one behind her -- unit 2). Clicking it
-- says the same in the halo, red when this unit is what holds the train. Finding the dead car
-- is a walk down the train, or the cab's red halo, which names it by number. The arithmetic is
-- RR_Repair.percent / conditionRGB (pure, tested); this file only reads the two colours out of
-- getCore(), which is what makes them follow the player's colour-blind settings as vanilla's do.
--------------------------------------------------------------------------
local function condColours()
    local bad, good = nil, nil
    pcall(function()
        local b, g = getCore():getBadHighlitedColor(), getCore():getGoodHighlitedColor()
        bad  = { r = b:getR(), g = b:getG(), b = b:getB() }
        good = { r = g:getR(), g = g:getG(), b = g:getB() }
    end)
    return bad, good
end

-- rich-text colour tag for a percent, as the tooltip reads it
local function rgbTag(pct, bad, good)
    local r, g, b = Repair.conditionRGB(pct, bad, good)
    return string.format(" <RGB:%.2f,%.2f,%.2f> ", r, g, b)
end

-- unitLine(rec, i) -> text, pct, sound : one unit as the player reads it.
-- `sound` is false when this unit is what holds the train (condition 0, or off the rails).
function Bridge.unitLine(rec, i)
    local pct, text, sound
    local stateKey = nil
    if not isCarUnit(rec, i) then
        -- her TWO nodes (REPAIR_DESIGN §6): the line carries both, and the colour and the
        -- "broken down" state follow the weaker one, which is what holds her
        local ePct = Repair.percent(rec.engine and rec.engine.condition or 0)
        local fPct = Repair.percent(rec.engine and rec.engine.frame or 1)
        pct  = math.min(ePct, fPct)
        text = getText("IGUI_RR_InspectLoco", ePct, fPct)
        if rec.derailed then stateKey = "IGUI_RR_InspectDerailed"
        elseif pct <= 0 then stateKey = "IGUI_RR_InspectDead" end
    else
        local u = rec.units and rec.units[i]
        local c = (RR.Cars and RR.Cars.conditionOf and RR.Cars.conditionOf(rec, i)) or 1
        pct  = Repair.percent(c)
        local n = (RR.Cars and RR.Cars.carNumber and RR.Cars.carNumber(rec, i)) or (i - 1)
        -- its painted number, as on the plate (owner, 2026-10-03): "Car 2 (KL 4108): 85%"
        local mark = u and RR.Consist and RR.Consist.markingOf and RR.Consist.markingOf(u.kind, u.id, u)
        if mark then text = getText("IGUI_RR_InspectCarNum", n, mark, pct)
        else text = getText("IGUI_RR_InspectCar", n, pct) end
        if u and u.wreck then stateKey = "IGUI_RR_InspectDerailed"
        elseif (tonumber(c) or 1) <= 0 then stateKey = "IGUI_RR_InspectDead" end
    end
    if stateKey then text = text .. " - " .. getText(stateKey) end
    sound = (stateKey == nil)
    return text, pct, sound
end

-- unitTooltip(rec, i) -> that one unit's line, in its colour.
function Bridge.unitTooltip(rec, i)
    local bad, good = condColours()
    if not isCarUnit(rec, i) and rec.engine then
        -- her: one line per node, each in its own colour, as vanilla's mechanics panel lists parts
        local ePct = Repair.percent(rec.engine.condition or 0)
        local fPct = Repair.percent(rec.engine.frame or 1)
        local tt = rgbTag(ePct, bad, good) .. getText("IGUI_RR_InspectEngine", ePct)
            .. " <LINE> " .. rgbTag(fPct, bad, good) .. getText("IGUI_RR_InspectFrame", fPct)
        if rec.derailed then tt = tt .. " <LINE> " .. rgbTag(0, bad, good) .. getText("IGUI_RR_InspectDerailed") end
        -- her two cab doors (Task 3.H W3): "Front door: 640/900" or "Front door: none (broken)"
        local L = RR.LocoDoorsClient
        local du = L and L.unit and L.unit(rec)
        if du then
            for _, line in ipairs(Bridge.doorLines(rec, i, bad, good, du)) do tt = tt .. " <LINE> " .. line end
        end
        return tt
    end
    local text, pct = Bridge.unitLine(rec, i)
    local tt = rgbTag(pct, bad, good) .. text
    -- a caboose's electricity (Task 3.F phase 5): "Power: battery 64 %, ~6 h at this load" and the like
    local pc = RR.CaboosePowerClient
    local pl = pc and pc.powerLine and pc.powerLine(rec, i)
    if pl then tt = tt .. " <LINE> <RGB:1,1,1> " .. pl end
    -- a caboose's end doors (Task 3.F phase 8): "Front door: 640/900" or "Front door: none"
    for _, line in ipairs(Bridge.doorLines(rec, i, bad, good)) do tt = tt .. " <LINE> " .. line end
    return tt
end

-- doorLines(rec, i, bad, good) -> one rich-text line per HINGED door of that unit (the caboose's end
-- doors, the ones the zombies break -- RR_DoorDamage): its health over what it was built with, or
-- "none" when it is broken
function Bridge.doorLines(rec, i, bad, good, u)
    local out = {}
    local D = RR.CarDoor
    u = u or (rec and rec.units and rec.units[i])
    if not (D and u and D.isSwing) then return out end
    for _, spec in ipairs(D.list(u.kind) or {}) do
        if D.isSwing(spec) then
            local name = getText("IGUI_RR_DoorName_" .. tostring(spec.name))
            if D.isGone(u, spec.side) then
                out[#out + 1] = rgbTag(0, bad, good) .. getText("IGUI_RR_InspectDoorGone", name)
            else
                local hp, max = D.health(u, spec.side)
                local pct = (max > 0) and math.floor(hp / max * 100 + 0.5) or 0
                out[#out + 1] = rgbTag(pct, bad, good)
                    .. getText("IGUI_RR_InspectDoor", name, math.floor(hp + 0.5), math.floor(max + 0.5))
            end
        end
    end
    return out
end

-- addInspect(context, player, rec, unit): the entry for the unit the player stands at.
local function addInspect(context, player, rec, unit)
    local key = isCarUnit(rec, unit) and "IGUI_RR_InspectCarOption" or "IGUI_RR_InspectLocoOption"
    local opt = context:addOption(getText(key), player, function()
        local text, _, sound = Bridge.unitLine(rec, unit)
        Bridge.halo(player, text, sound)
    end)
    local tt = ISWorldObjectContextMenu.addToolTip and ISWorldObjectContextMenu.addToolTip() or nil
    if tt then tt.description = Bridge.unitTooltip(rec, unit); opt.toolTip = tt end
end

--------------------------------------------------------------------------
-- REPAIRING A NODE (docs/REPAIR_DESIGN.md steps 3-4). One entry per node: her engine (wrench +
-- engine parts, by Mechanics) and her frame or a car's (torch + mask + sheet metal, by
-- MetalWelding). The tooltip is vanilla's own vehicle-mechanics idiom -- one row per
-- requirement, green when met and red when not ("Mechanics 2/3", "Engine Parts 0/1"), and the
-- chance of success last (ISInventoryPaneContextMenu's Tooltip_chanceSuccess) -- all of it
-- read out of RR_Repair.requirementRows, so what the tooltip says and what the bar does are
-- one rule. Singleplayer only until step 5: see RR_NodeRepairAction's header.
--------------------------------------------------------------------------
local function itemName(fullType)
    local n
    pcall(function() n = getItemDisplayName(fullType) end)
    return n or fullType
end

function Bridge.nodeTooltip(rec, unit, node, levels, kit)
    local bad, good = condColours()
    local L = Repair.ladder(node)
    local cond = RR_NodeRepair_condition and RR_NodeRepair_condition(rec, unit, node) or 0
    local lines = {}
    if not Repair.tierLevel(node, cond) then
        lines[#lines + 1] = rgbTag(100, bad, good) .. getText(L.soundKey)
    end
    for _, r in ipairs(Repair.requirementRows(node, cond, levels, kit)) do
        local col = rgbTag(r.ok == false and 0 or 100, bad, good)
        if r.kind == "skill" then
            lines[#lines + 1] = col .. getText("IGUI_perks_" .. r.skill) .. " " .. r.have .. "/" .. r.need
        elseif r.kind == "tool" or r.kind == "kept" then
            lines[#lines + 1] = col .. itemName(r.types[1])
        elseif r.kind == "item" then
            lines[#lines + 1] = col .. itemName(r.type) .. " " .. r.have .. "/" .. r.need
        elseif r.kind == "chance" then
            lines[#lines + 1] = rgbTag(math.floor(r.success * 100), bad, good)
                .. getText("Tooltip_chanceSuccess") .. " " .. math.floor(r.success * 100 + 0.5) .. "%"
        end
    end
    return table.concat(lines, " <LINE> ")
end

local function addNodeEntry(context, player, rec, unit, node)
    if not (RR_NodeRepair_kit and RR_NodeRepairAction) then return end
    local L = Repair.ladder(node)
    local levels = RR_NodeRepair_levels(player)
    local kit = RR_NodeRepair_kit(player, node)
    local cond = RR_NodeRepair_condition(rec, unit, node)
    local opt = context:addOption(getText(L.optionKey), player, function()
        if Repair.nodeRefusal(node, RR_NodeRepair_condition(rec, unit, node), RR_NodeRepair_levels(player),
                              RR_NodeRepair_kit(player, node)) then return end
        ISTimedActionQueue.add(RR_NodeRepairAction:new(player, rec, unit, node))
    end)
    if Repair.nodeRefusal(node, cond, levels, kit) then opt.notAvailable = true end
    local tt = ISWorldObjectContextMenu.addToolTip and ISWorldObjectContextMenu.addToolTip() or nil
    if tt then tt.description = Bridge.nodeTooltip(rec, unit, node, levels, kit); opt.toolTip = tt end
end

-- The car's wrench entry carries NO condition line of its own (owner, 2026-09-17: *"не надо
-- повторять всплывающую плашку с указанием состояния вагона при наведении на Repair car"*) --
-- the Inspect entry right above it says it, and the same number twice in one menu is noise.
-- A greyed wrench entry still says WHY it is greyed, and nothing else.

-- walkwayRefuses(job, p): HER WALKWAY (Task 3.H W6, owner 2026-11-02) -- (AQ) one step further. A man
-- standing on her walkway is neither in the cab nor on the ground, and this menu's reach to her hull is
-- zero where he stands. From there: inspect and the ENGINE (her hood doors open onto the walkway); fuel,
-- the frame, a door hung from the ground and anything at a car only from the ground. The rule and its
-- reasons are RR_LocoWalk.mayFromWalkway's; this asks RR_LocoWalkClient whether he stands there.
local function walkwayRefuses(job, p)
    local W = RR.LocoWalkClient
    return W ~= nil and W.refuses ~= nil and W.refuses(job, p) == true
end

local function onFillWorldContextMenu(playerNum, context, worldobjects, test)
    -- ...unless the netcode is live. RR.MP.blocked() returns TRUE on a connected client
    -- the moment RR.MPClient exists (M1) -- that is what stands the old singleplayer
    -- paths down -- but this menu is not one of them: the pour/siphon actions became
    -- server requests in RR_FuelActions (also M1), so there IS a loco to pour into and
    -- the entry has to be built. Solo and co-op host are unchanged: no RR.MPClient, so
    -- the guard reads exactly as it did.
    if RR.MP and RR.MP.blocked() and not RR.MPClient then return end

    local player = getSpecificPlayer(playerNum)
    if not player then return end

    -- SERVICING IS AN OUTSIDE JOB (owner, 2026-08-28, defect (AQ)). Report: "from
    -- inside the cab you can repair the locomotive and fuel her from a can". You
    -- could: this menu is built from a REACH to the hull, and the driver's seat is
    -- the one place in the world where that reach is zero and can never fail. So a
    -- man sitting at the control stand was being offered a wrench on a truck he
    -- cannot see, a hose into a fuel tank fifteen tiles behind him, and a can he
    -- would have to pour through the floor.
    --
    -- THE RULE IS VANILLA'S AND IT IS THE WHOLE OF VANILLA'S ANSWER:
    -- `ISVehicleMenu.OnFillWorldObjectContextMenu` opens on `if not vehicle then`
    -- (ISVehicleMenu.lua:21-24) -- an occupant gets NO world entries at all, so Add
    -- Gas, Siphon Gas and Vehicle Mechanics are simply not there; the mechanics
    -- radial repeats it (`showRadialMenuOutside`, :278) and the function that fills
    -- the part menu is called `FillMenuOutsideVehicle`. A car's driver climbs out to
    -- work on his car. Ours climbs out to work on his locomotive.
    --
    -- NOT GREYED, ABSENT -- which is why this stands ABOVE the TEST pass below: a
    -- greyed entry is a promise that the option exists somewhere, and a pad's
    -- interact button that opens a menu of four dead lines is worse than one that
    -- does nothing. It is `Ride.current` and not "seated in THIS locomotive", for
    -- the same reason vanilla writes `getVehicle()` and not `getVehicle() ==
    -- vehicle`: a man in a cab is not servicing anything, hers included.
    --
    -- The timed actions carry the same refusal in their `isValid` (RR_FuelActions,
    -- RR_ServiceActions) so a bar that is already running stops when he boards, and
    -- the server re-checks it (RR_ServerTrain.service) so a forged command cannot
    -- buy what the menu will not offer -- the same three-place treatment the reach
    -- test already gets, and for the same reason.
    if RR.Ride and RR.Ride.current then return end
    -- ...and the same from INSIDE A CAR (owner, 2026-10-09): standing on a boxcar's deck or in
    -- a caboose, the inspect and weld entries for that car -- and every other unit -- are absent.
    -- A man inspects and welds a car from the ground beside it.
    if RR.CarInteriorClient and RR.CarInteriorClient.aboardCar
       and RR.CarInteriorClient.aboardCar(player) then return end

    local rec, unit = Bridge.targetUnit(player)
    if rec and not test and RR.View and RR.View.countSource then RR.View.countSource(Bridge.src, Bridge.lastHow) end
    if not workable(rec) then return end
    unit = unit or 1

    -- A CAR (Task 3.B-2 part 2): standing at a car's hull there is no tank to pour into and
    -- no tank to siphon from -- only the repair, and only the methods the pure table allows
    -- on a car. A method the car does not take (the tape) is NOT OFFERED AT ALL -- not greyed
    -- (owner, in game 2026-09-17: *"the entry must not be there for a car, only the wrench"*):
    -- a greyed line promises the option exists somewhere. The pure table still refuses a tape
    -- action queued on a car by any other route (Repair.plan's target test), so removing the
    -- entry removes the promise and not the rule. The unit index rides into the action.
    if isCarUnit(rec, unit) then
        if walkwayRefuses("car", player) then return end     -- W6: a car is worked from the ground
        if test then return ISWorldObjectContextMenu.setTest() end
        local inv  = player:getInventory()
        local cond = (RR.Cars and RR.Cars.conditionOf and RR.Cars.conditionOf(rec, unit)) or 1
        addInspect(context, player, rec, unit)
        -- a car has one node, its frame, and it is WELDED (REPAIR_DESIGN D1/D4)
        addNodeEntry(context, player, rec, unit, Repair.NODE_FRAME)
        -- a caboose end door the zombies broke (Task 3.F phase 8): hung from here, beside the car
        -- (owner: Inspect works only from the ground) -- one entry per missing door
        local D, DC = RR.CarDoor, RR.CarDoorClient
        local u = rec.units and rec.units[unit]
        if D and DC and DC.addInstall and u then
            for _, spec in ipairs(D.list(u.kind) or {}) do
                if D.isSwing(spec) and D.isGone(u, spec.side) then
                    DC.addInstall(context, player, rec, unit, u, spec.side, "ground", "IGUI_RR_DoorInstallEnd",
                                  getText("IGUI_RR_DoorName_" .. tostring(spec.name)))
                end
            end
        end
        do return end
        for _, id in ipairs(Repair.ids()) do
            if Repair.allowedOn(id, Repair.TARGET_CAR) then
                local m    = Repair.method(id)
                local tool = RR_ServiceActions_findTool and RR_ServiceActions_findTool(inv, id) or nil
                local opt  = context:addOption(getText(Repair.key(m, "option", Repair.TARGET_CAR)), player, function()
                    if not (RR_ServiceActions_findTool and RR_RepairAction) then return end
                    local t = RR_ServiceActions_findTool(player:getInventory(), id)
                    if t then ISTimedActionQueue.add(RR_RepairAction:new(player, rec, t, id, unit)) end
                end)
                if not tool then
                    greyOut(opt, getText(Repair.key(m, "need", Repair.TARGET_CAR)))
                elseif not Repair.wouldHelp(id, cond) then
                    greyOut(opt, getText(Repair.key(m, "full", Repair.TARGET_CAR)))
                end
            end
        end
        return
    end
    -- CONTROLLER (2026-08-05): the interact button builds this same menu, but only after
    -- a TEST pass in which a handler has to declare it has something to add -- otherwise
    -- the button does nothing at all (ISWorldObjectContextMenu:122 + :216). Answering
    -- `return` here, as this did, is what made every menu of ours invisible on a pad.
    -- Both entries below are always added (greyed with a reason when unusable), so by
    -- this line the answer is already yes.
    -- ...unless he stands on her walkway (W6), where only some of them are offered at all.
    local function offers(job) return not walkwayRefuses(job, player) end
    if test then
        if not (offers("inspect") or offers("engine") or offers("fuel") or offers("frame") or offers("door")) then
            return
        end
        return ISWorldObjectContextMenu.setTest()
    end

    -- at her: her own condition, as at a car its own (the unit under your hand, not the train)
    if offers("inspect") then
        addInspect(context, player, rec, unit)      -- HER index: cars may stand in front of her (3g)
    end
    -- her cab door the zombies broke (Task 3.H W3): hung from here too, beside her (from the ground)
    if offers("door") then
        local L, LD, DC = RR.LocoDoorsClient, RR.LocoDoors, RR.CarDoorClient
        local du = L and L.active and L.active() and L.unit and L.unit(rec)
        if du and LD and DC and DC.addInstall then
            for _, id in ipairs(LD.ORDER) do
                if L.isGone(rec, id) then
                    DC.addInstall(context, player, rec, nil, du, LD.SIDE[id], "locoGround", "IGUI_RR_DoorInstallEnd",
                                  getText("IGUI_RR_DoorName_" .. tostring(LD.NAME[id])))
                end
            end
        end
    end

    local cap  = fuelCap()
    local fuel = rec.engine.fuel or 0
    local inv  = player:getInventory()

    -- POUR  can -> loco  (from the ground: the filler is on her tank under the frame -- W6)
    if offers("fuel") then
        local can = Bridge.bestPourCan(inv)
        local opt = context:addOption(getText("IGUI_RR_DieselPourOption"), player, function()
            local c = Bridge.bestPourCan(player:getInventory())
            if c then ISTimedActionQueue.add(RR_PourDieselAction:new(player, c, rec)) end
        end)
        if not can then
            greyOut(opt, getText("IGUI_RR_DieselNoCan"))
        elseif not Diesel.canPour(fuel, cap, Bridge.canLitres(can)) then
            greyOut(opt, getText("IGUI_RR_DieselNoRoom"))
        end
    end

    -- SIPHON  loco -> can  (needs a hose; from the ground -- W6)
    if offers("fuel") then
        local can  = Bridge.bestSiphonCan(inv)
        local hose = Bridge.findHose(inv)
        local opt = context:addOption(getText("IGUI_RR_DieselSiphonOption"), player, function()
            local c = Bridge.bestSiphonCan(player:getInventory())
            if c then ISTimedActionQueue.add(RR_SiphonDieselAction:new(player, c, rec)) end
        end)
        if not hose then
            greyOut(opt, getText("IGUI_RR_DieselNeedHose"))
        elseif not can then
            greyOut(opt, getText("IGUI_RR_DieselNeedCan"))
        elseif not Diesel.canSiphon(fuel, Bridge.canLitres(can), can:getFluidContainer():getCapacity()) then
            greyOut(opt, getText("IGUI_RR_DieselLocoEmpty"))
        end
    end

    -- REPAIR  (M6). One entry per method in the pure RR_Repair table -- the wrench
    -- and the duct tape -- built from that table rather than written out twice, so a
    -- third method is a row there and nothing here.
    --
    -- WHAT IS GREYED, AND WHAT IS NOT. The tool test is the client's to make: the
    -- player is looking at his own bag and being told "you need a wrench" is the point
    -- of the entry. Whether the LOCOMOTIVE still wants work is greyed too, unlike the
    -- version this came from -- it left that to the server on the grounds that a
    -- client's condition copy can be stale in MP. It can, by up to one broadcast
    -- interval, which is a fifth of a second and cannot cross a whole 0.05 step; and
    -- the cost of leaving it out is that a sound locomotive offers five in-game
    -- minutes of work that end in a refusal, which is the same shape as the tool-set
    -- defect. The server still re-checks and still answers -- it is authority, not a
    -- second opinion.
    -- W6: the ENGINE is worked from her walkway as well (hood doors), the FRAME only from the ground
    if offers("engine") then addNodeEntry(context, player, rec, unit, Repair.NODE_ENGINE) end
    if offers("frame") then addNodeEntry(context, player, rec, unit, Repair.NODE_FRAME) end
    for _, id in ipairs(Repair.ids()) do
      -- the M6 wrench is replaced by the two node entries above (REPAIR_DESIGN); the tape stays
      if id ~= "wrench" and offers("engine") then
        local m    = Repair.method(id)
        local tool = RR_ServiceActions_findTool and RR_ServiceActions_findTool(inv, id) or nil
        -- RR_ServiceActions is a sibling file and its globals are read at CLICK time,
        -- never at load time -- the same shape the pour/siphon entries above already
        -- use for RR_PourDieselAction, and the reason neither file has to know which
        -- of the two the game loaded first.
        local opt  = context:addOption(getText(m.optionKey), player, function()
            if not (RR_ServiceActions_findTool and RR_RepairAction) then return end
            local t = RR_ServiceActions_findTool(player:getInventory(), id)
            if t then ISTimedActionQueue.add(RR_RepairAction:new(player, rec, t, id, unit)) end
        end)
        -- the tape is the ENGINE's (REPAIR_DESIGN §4), in both modes
        local c = rec.engine.condition or 0
        if not tool then
            greyOut(opt, getText(m.needKey))
        elseif not Repair.wouldHelp(id, c) then
            greyOut(opt, getText(m.fullKey))
        end
      end
    end
end

Events.OnFillWorldObjectContextMenu.Add(onFillWorldContextMenu)
if RR.View and RR.View.addMenuProbe then RR.View.addMenuProbe("fuel/repair", onFillWorldContextMenu) end

RR = RR or {}
RR.DieselFluid = Bridge

print("[Railroader] RR_DieselFluidBridge.lua: loaded OK")
return Bridge
