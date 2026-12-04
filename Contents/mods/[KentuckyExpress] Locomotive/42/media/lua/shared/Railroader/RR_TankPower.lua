--***********************************************************************
-- Railroader / RR_TankPower  -- a bulk diesel tank dispenses only while its
-- pump has power: live grid, or a running generator in range. VANILLA'S OWN
-- RULE FOR A FUEL PUMP, taken over whole (owner, 2026-09-21).
--
-- Until 2.2 our two tanks (Muldraugh depot, Valley Station) worked for ever,
-- after the grid went down, while every gas pump in the county stood dead beside
-- them. A 1993 locomotive fuel rack is an electric pump behind a filter and a
-- meter -- nothing moves without current -- and the player has already learned
-- the rule from vanilla's pumps, so ours now obeys the same one.
--
-- THE RULE IS VANILLA'S EXPRESSION, NOT A PARAPHRASE OF IT.
-- ISWorldObjectContextMenuLogic.doFuelMenu (decompile :1936-1937):
--     fuelPower = allowExteriorGenerator && sq.haveElectricity() || sq.hasGridPower()
-- and the greyed entry it adds otherwise is ContextMenu_FuelPumpNoPower. Note the
-- sandbox gate is applied TWICE in vanilla: haveElectricity() already returns
-- false on an EXTERIOR square when the option is off (IsoGridSquare:10105), and
-- doFuelMenu adds it again for an interior one. `rule` keeps both.
--
-- One definition, two callers (the project's shape): the client menu and its two
-- timed actions (RR_ServiceDepot / RR_ServiceActions) and the server's `depot` /
-- `depotCan` ops (RR_ServerTrain.service). The server's answer is the authority.
--
-- The tank is 4x2 tiles; it counts as powered when ANY tile of its footprint is,
-- because a generator's radius is measured square by square and a player who has
-- dragged one up to the tank should not have to guess which end of it the pump is.
--
-- Knob RR.TankPower.enabled = false restores the pre-2.2 "always powered" tank
-- live, for an A/B or for a server owner who wants the old economy.
--***********************************************************************

local TankPower = {}

TankPower.enabled = true

--------------------------------------------------------------------------
-- rule(allowExterior, generator, grid) -> boolean. PURE. Vanilla's expression:
--   (allowExteriorGenerator and haveElectricity) or hasGridPower
--------------------------------------------------------------------------
function TankPower.rule(allowExterior, generator, grid)
    if grid == true then return true end
    return allowExterior == true and generator == true
end

-- the sandbox option vanilla reads. Absent => the engine default (true).
function TankPower.allowExterior()
    local ok, v = pcall(function() return SandboxVars and SandboxVars.AllowExteriorGenerator end)
    if not ok or v == nil then return true end
    return v ~= false
end

--------------------------------------------------------------------------
-- squarePowered(sq, allowExt, noGrid) -> boolean. Engine adapter over one square.
-- noGrid = true asks the GENERATOR half only: the caboose's battery (RR_CaboosePower, Task 3.F
-- phase 5) is backed by a running generator on the ground and never by the town grid -- a caboose in
-- the field has no wayside plug (owner, 2026-10-12). Same rule, the grid term held false.
--------------------------------------------------------------------------
function TankPower.squarePowered(sq, allowExt, noGrid)
    if not sq then return false end
    local gen, grid = false, false
    local ok1, g = pcall(sq.haveElectricity, sq)
    if ok1 then gen = g == true end
    if sq.hasGridPower and not noGrid then
        local ok2, r = pcall(sq.hasGridPower, sq)
        if ok2 then grid = r == true end
    end
    if allowExt == nil then allowExt = TankPower.allowExterior() end
    return TankPower.rule(allowExt, gen, grid)
end

--------------------------------------------------------------------------
-- footprintPowered(x, y, z, w, h) -> powered, loaded
-- True when any loaded tile of the w x h footprint whose NW corner is (x, y, z)
-- has power. `loaded` is how many of its squares were streamed in: 0 means the
-- question could not be asked at all, and the answer is then false (fails closed --
-- nothing can be dispensed from a tank whose chunk is not here anyway).
--------------------------------------------------------------------------
function TankPower.footprintPowered(x, y, z, w, h)
    if not TankPower.enabled then return true, -1 end
    if not (x and y) then return false, 0 end
    local cell = getCell and getCell()
    if not cell then return false, 0 end
    local allowExt = TankPower.allowExterior()
    local loaded = 0
    x, y, z = math.floor(x), math.floor(y), math.floor(z or 0)
    for dy = 0, (h or 2) - 1 do
        for dx = 0, (w or 4) - 1 do
            local sq = cell:getGridSquare(x + dx, y + dy, z)
            if sq then
                loaded = loaded + 1
                if TankPower.squarePowered(sq, allowExt) then return true, loaded end
            end
        end
    end
    return false, loaded
end

RR = RR or {}
RR.TankPower = TankPower

print("[Railroader] RR_TankPower.lua: loaded OK (a tank needs grid or generator power, as a vanilla pump)")
return TankPower
