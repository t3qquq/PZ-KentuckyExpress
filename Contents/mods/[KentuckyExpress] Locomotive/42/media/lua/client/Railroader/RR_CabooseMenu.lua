--***********************************************************************
-- RR_CabooseMenu.lua  --  the caboose's V radial (owner, 2026-10-20)
--
-- In a caboose's CABIN (or its end doorway -- RR_CabooseFixClient.insideId, the line every cabin thing is
-- reached from) V opens a radial of its own:
--   * Sleep on the bunk / Rest on the bunk -- vanilla's own ISWorldObjectContextMenu.onSleep / onRest on the
--     bunk's hidden bed object, which RR_CabooseFixClient already turns into an in-place rest and sleep. The
--     reason: with the caboose lying up-down on the screen the tall cabinet is drawn over the bunk, and a
--     radial does not depend on the camera at all (a pad user gets it too). Sleep asks vanilla's own gates
--     first (RR_Sleep.checkBunk: tired, safe, not too soon, pain, panic) and a refusal is a CLICKABLE slice
--     that says why in the red halo, as the locomotive cab's sleep slice does.
--   * the cabin lights and the fridge -- the electrical panel's two switches (RR_CaboosePowerClient.toggle,
--     the one function the panel menu and its left click use; on a server it asks, the server flips).
-- The bunk's object exists only while the car STANDS (RR_CabooseFix lays it after SETTLE and lifts it on
-- the move), so on the move the two bunk slices say "not while the caboose is moving". Before it is laid
-- (the first second at a stop; on a server, before the server's has arrived) they are simply absent.
-- On the platform or the stairs V stays vanilla's (nothing of the cabin is reached from there).
--
-- Entry point: RR_CabMenu.handle (V), which owns the key claim and the radial plumbing.
-- Knob RR.CabooseMenu.enabled (false = V in a caboose is vanilla's again).
--***********************************************************************

RR = RR or {}
local CM = {}
RR.CabooseMenu = CM
CM.enabled = true
CM.counts = { shown = 0, sleeps = 0, rests = 0, refused = 0, toggles = 0 }

local TEX_SLEEP      = "media/ui/vehicles/vehicle_sleep.png"
local TEX_REST       = "media/ui/vehicles/vehicle_changeseats.png"
local TEX_LIGHTS_ON  = "media/ui/vehicles/vehicle_lightsON.png"
local TEX_LIGHTS_OFF = "media/ui/vehicles/vehicle_lightsOFF.png"

local function txt(key, fallback, a1)
    local s
    pcall(function() s = (a1 ~= nil) and getText(key, a1) or getText(key) end)
    if not s or s == "" or s == key then return fallback or key end
    return s
end
local function tex(path)
    local t
    pcall(function() t = getTexture(path) end)
    return t
end
local function slice(menu, ...)
    local ok = pcall(menu.addSlice, menu, ...)
    return ok
end
local function Fix() return RR.CabooseFixClient end
local function Power() return RR.CaboosePowerClient end

-- carId(p): the caboose whose cabin p stands in, or nil
function CM.carId(p)
    local C = Fix()
    if not (CM.enabled and C and C.enabled and C.insideId) then return nil end
    local ok, id = pcall(C.insideId, p)
    return ok and id or nil
end
function CM.wants(p) return CM.carId(p) ~= nil end

--------------------------------------------------------------------------
-- the slices
--------------------------------------------------------------------------
function CM.onRefused(reason)
    CM.counts.refused = CM.counts.refused + 1
    local p = getPlayer()
    if p and HaloTextHelper then pcall(HaloTextHelper.addBadText, p, txt(reason, "You can't do that now")) end
end
function CM.onSleep(bed)
    local p = getPlayer()
    if not (p and bed) then return end
    CM.counts.sleeps = CM.counts.sleeps + 1
    pcall(ISWorldObjectContextMenu.onSleep, bed, p:getPlayerNum())
end
function CM.onRest(bed)
    local p = getPlayer()
    if not (p and bed) then return end
    CM.counts.rests = CM.counts.rests + 1
    pcall(ISWorldObjectContextMenu.onRest, bed, p:getPlayerNum())
end
function CM.onToggle(id, which)
    local p = getPlayer()
    local PC = Power()
    if not (p and PC and PC.toggle) then return end
    CM.counts.toggles = CM.counts.toggles + 1
    PC.toggle(p:getPlayerNum(), id, which)
end

local function addBunk(menu, id)
    local C = Fix()
    local bed = C.bunkFor and C.bunkFor(id) or nil
    if not bed then
        if C.carMoving and C.carMoving(id) then
            local why = "IGUI_RR_NoSleepMovingCar"
            slice(menu, txt(why, "You can't lie down on the bunk while the caboose is moving"), tex(TEX_SLEEP),
                  CM.onRefused, why)
        end
        return
    end
    local Sleep = RR.Sleep
    local okSleep, reason = true, nil
    if Sleep and Sleep.checkBunk then okSleep, reason = Sleep.checkBunk() end
    if okSleep then
        slice(menu, txt("IGUI_RR_CbSleepBunk", "Sleep on the bunk"), tex(TEX_SLEEP), CM.onSleep, bed)
    elseif reason then
        slice(menu, txt(reason, "You can't sleep now"), tex(TEX_SLEEP), CM.onRefused, reason)
    end
    -- reason == nil with okSleep false: sleep switched off on this server -- no slice, as vanilla
    slice(menu, txt("IGUI_RR_CbRestBunk", "Rest on the bunk"), tex(TEX_REST), CM.onRest, bed)
end

local function addSwitches(menu, id)
    local C, PC = Fix(), Power()
    if not (PC and PC.panelState) then return end
    if C.live and not C.live("panel") then return end
    local e = PC.panelState(id)
    if not e then return end
    local st = e.st or {}
    local P = RR.CaboosePower
    local line = PC.lineFor and PC.lineFor(e) or nil
    local function label(which, onKey, offKey)
        local s = txt(st[which] and offKey or onKey, onKey)
        if P and P.drawPercent then s = s .. " " .. txt("IGUI_RR_CbDraw", "", P.drawPercent(which)) end
        if line and line ~= "" then s = s .. "\n" .. line end
        return s
    end
    slice(menu, label("lamps", "IGUI_RR_CbLampsOn", "IGUI_RR_CbLampsOff"),
          tex(st.lamps and TEX_LIGHTS_OFF or TEX_LIGHTS_ON), CM.onToggle, id, "lamps")
    local fridgeTex = (ContainerButtonIcons and ContainerButtonIcons.fridge) or nil
    slice(menu, label("fridge", "IGUI_RR_CbFridgeOn", "IGUI_RR_CbFridgeOff"), fridgeTex, CM.onToggle, id, "fridge")
end

-- build(menu, id): every slice for car `id` into `menu` (the tests drive this with a recording menu)
function CM.build(menu, id)
    addBunk(menu, id)
    addSwitches(menu, id)
end

function CM.show(p)
    p = p or getPlayer()
    local id = CM.carId(p)
    local CabMenu = RR.CabMenu
    if id == nil or not (CabMenu and CabMenu.beginMenu and CabMenu.presentMenu) then return false end
    local menu = CabMenu.beginMenu(p)
    if not menu then return true end                 -- paused, or the press closed the open radial
    CM.build(menu, id)
    CM.counts.shown = CM.counts.shown + 1
    CabMenu.presentMenu(menu, p)
    return true
end

function CM.report()
    local p = getPlayer()
    local id = p and CM.carId(p)
    local C = Fix()
    print(string.format("[Railroader] caboose V radial: enabled=%s  in a cabin: %s  bunk object: %s  moving: %s"
        .. "  -- shown %d, sleeps %d, rests %d, refusals %d, switches %d",
        tostring(CM.enabled), tostring(id), tostring(id ~= nil and C and C.bunkFor and C.bunkFor(id) ~= nil),
        tostring(id ~= nil and C and C.carMoving and C.carMoving(id)),
        CM.counts.shown, CM.counts.sleeps, CM.counts.rests, CM.counts.refused, CM.counts.toggles))
end

print("[Railroader] RR_CabooseMenu loaded (V in a caboose's cabin: the bunk, the lights, the fridge)")
return CM
