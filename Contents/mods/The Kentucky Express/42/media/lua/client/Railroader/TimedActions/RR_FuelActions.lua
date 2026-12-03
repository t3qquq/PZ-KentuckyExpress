--***********************************************************************
-- Railroader / RR_FuelActions  -- the two timed (progress-bar) actions that move
-- diesel between a can and the loco, modelled on the vanilla vehicle fuel actions
-- (ISAddGasolineToVehicle / ISTakeGasolineFromVehicle):
--   * RR_PourDieselAction   -- can -> loco  (no tool; you tip a can in)
--   * RR_SiphonDieselAction -- loco -> can  (needs a hose, like siphoning a car)
--
-- The loco tank is the abstract RR_Engine.fuel (units); the can is a real B42
-- FluidContainer (litres). All the "how much moves" arithmetic is the pure,
-- unit-tested RR_DieselFluid; these actions only drive the animation/progress bar
-- and apply the computed transfer on perform(). SP-focused (the mod's MP path is a
-- known open item); no netAction split.
--
-- Duration scales with the litres moved (like the vanilla `take * 50` ms), so a
-- fuller can/tank takes proportionally longer. Cancels if the player walks away.
--***********************************************************************

require "TimedActions/ISBaseTimedAction"

local Diesel = require("Railroader/RR_DieselFluid")
local Engine = require("Railroader/RR_Engine")
local Refuel = require("Railroader/RR_Refuel")

--------------------------------------------------------------------------
-- A HOSE PULLED OUT HALFWAY HAS DELIVERED HALF (2026-08-23, second MP evening).
-- Every transfer in this file used to be booked in `perform()` alone -- the one
-- method an interrupted action never reaches -- so breaking off a fill "at the very
-- end" moved NOTHING and the progress bar was a promise the mechanic did not keep.
--
-- settle(self, frac, apply) is the shape all four diesel actions now share: the
-- action states what a FULL transfer would be, `Refuel.delivered` scales it by how
-- much of the bar actually ran, and this runs exactly once whichever way the action
-- ended. The guard is not belt and braces -- ISBaseTimedAction:forceStop() can reach
-- stop() after a perform(), and a second booking is diesel out of nowhere.
--------------------------------------------------------------------------
local function settle(self, frac, apply)
    if self._settled then return end
    self._settled = true
    apply(self, math.max(0, math.min(1, tonumber(frac) or 0)))
end

--------------------------------------------------------------------------
-- inCab() -- true while the survivor is sitting at a control stand.
--
-- SERVICING IS AN OUTSIDE JOB (defect (AQ), owner 2026-08-28). The full reasoning
-- and vanilla's own precedent are written once, at the menu that offers these
-- actions (RR_DieselFluidBridge.onFillWorldContextMenu); this is the other half of
-- it. The menu can only refuse to OFFER a fill, and the queue outlives the menu:
-- start pouring, press E, and without this the bar runs on and the can empties into
-- a locomotive whose cab you are now sitting in. A timed action whose isValid goes
-- false is dropped by ISTimedActionQueue, so boarding ends the pour the way walking
-- away already does.
--------------------------------------------------------------------------
local function inCab()
    return (RR and RR.Ride and RR.Ride.current) ~= nil
end

-- onWalkway(): standing on her walkway (Task 3.H W6) -- fuel is ground work, so a bar running when he
-- climbs onto her ends (RR_LocoWalk.mayFromWalkway; the menu leaves the entries out there)
local function onWalkway(character)
    local W = RR and RR.LocoWalkClient
    return W ~= nil and W.refuses ~= nil and W.refuses("fuel", character) == true
end

local MS_PER_LITRE = 150   -- feel: a full 10 L can ~= 1.5 s

local function fuelCap()
    return (Engine and Engine.C and Engine.C.FUEL_CAP) or 600
end

--------------------------------------------------------------------------
-- Fluid identity. The loco burns DIESEL ONLY, in both directions: we pour only
-- diesel in, and what comes out of the hose is diesel -- never vanilla Petrol,
-- whatever the receiving container happens to be. (This is where the "siphoned the
-- 800 into a plastic bottle and got GASOLINE" bug lived: an empty container used to
-- fall back to Fluid.Petrol, so the bottle came out labelled Gasoline.)
--------------------------------------------------------------------------
-- the modded `Diesel` FluidType object for addFluid (B42 keys modded fluids by name).
local function dieselFluid()
    return (Fluid and Fluid.Get and Fluid.Get(Diesel.FLUID)) or Diesel.FLUID
end

-- the fluid name in a container, or nil when empty.
local function fluidName(fc)
    local prim = fc and fc:getPrimaryFluid()
    return prim and prim:getFluidTypeString() or nil
end

-- litres of DIESEL in the container (0 for petrol/water/empty).
local function dieselLitres(fc)
    if not fc then return 0 end
    if not Diesel.isDiesel(fluidName(fc)) then return 0 end
    return fc:getAmount()
end

--========================================================================
-- RR_PourDieselAction  -- can -> loco
--========================================================================
RR_PourDieselAction = ISBaseTimedAction:derive("RR_PourDieselAction")

function RR_PourDieselAction:new(character, item, rec)
    local o = ISBaseTimedAction.new(self, character)
    o.item        = item                                   -- the diesel can
    o.rec         = rec                                    -- loco record
    o.fc          = item and item:getFluidContainer() or nil
    o.stopOnWalk  = true
    o.stopOnRun   = true
    o.caloriesModifier = 2.0
    local fuel  = (rec and rec.engine and rec.engine.fuel) or 0
    local plan  = Diesel.pour(fuel, fuelCap(), dieselLitres(o.fc))
    o.maxTime   = math.max(1, plan.drawnLitres * MS_PER_LITRE)
    return o
end

function RR_PourDieselAction:isValid()
    if inCab() then return false end        -- (AQ): not from the seat
    if onWalkway(self.character) then return false end   -- W6: fuel from the ground
    return self.item ~= nil and self.rec ~= nil and self.rec.engine ~= nil and self.fc ~= nil
        and self.rec.animal ~= nil and not self.rec.animal:isDead()
        and Diesel.canPour(self.rec.engine.fuel, fuelCap(), dieselLitres(self.fc))
end

function RR_PourDieselAction:waitToStart()
    self.character:faceThisObject(self.rec.animal)
    return self.character:shouldBeTurning()
end

function RR_PourDieselAction:update()
    self.character:faceThisObject(self.rec.animal)
    self.item:setJobDelta(self:getJobDelta())
    self.item:setJobType(getText("IGUI_RR_DieselPourOption"))
    self.character:setMetabolicTarget(Metabolics.HeavyDomestic)
end

function RR_PourDieselAction:start()
    self.item:setJobDelta(0.0)
    pcall(function() self:setActionAnim("TakeGasFromVehicle") end)
    pcall(function() self:setOverrideHandModels(nil, self.item:getStaticModel()) end)
    -- Vanilla "pour a can into the tank" sound, via the world emitter (character:playSound
    -- is silent on the player in this B42 build -- see RR_Sound.actionLoopStart).
    if RR.Sound then
        self.sound = RR.Sound.actionLoopStart(self.character:getX(), self.character:getY(),
                     self.character:getZ(), "VehicleAddFuelFromCanister")
    end
end

-- The whole transfer, scaled to the part of the bar that ran. On a connected client
-- the server owns every number here, so all we send is the fraction; it recomputes
-- the full transfer from its own state and scales it the same way.
local function applyPour(self, frac)
    if RR.MPClient and self.rec.id then
        sendClientCommand(self.character, "RailroaderMP", "fuel", {
            id = self.rec.id, op = "pour", itemId = self.item:getID(), frac = frac,
        })
        return
    end
    local res   = Diesel.pour(self.rec.engine.fuel, fuelCap(), dieselLitres(self.fc))
    local units = Refuel.delivered(res.addedUnits, frac)
    if units > 0 then
        self.fc:removeFluid(res.drawnLitres * (units / res.addedUnits))
        self.rec.engine.fuel = math.min(fuelCap(), (self.rec.engine.fuel or 0) + units)
        pcall(function() self.item:syncItemFields() end)
    end
end

function RR_PourDieselAction:stop()
    if self.sound and RR.Sound then RR.Sound.actionLoopStop(self.sound); self.sound = nil end
    settle(self, self:getJobDelta(), applyPour)
    self.item:setJobDelta(0.0)
    ISBaseTimedAction.stop(self)
end

function RR_PourDieselAction:perform()
    if self.sound and RR.Sound then RR.Sound.actionLoopStop(self.sound); self.sound = nil end
    settle(self, 1, applyPour)
    self.item:setJobDelta(0.0)
    ISBaseTimedAction.perform(self)
end

--========================================================================
-- RR_SiphonDieselAction  -- loco -> can (needs a hose)
--========================================================================
RR_SiphonDieselAction = ISBaseTimedAction:derive("RR_SiphonDieselAction")

function RR_SiphonDieselAction:new(character, item, rec)
    local o = ISBaseTimedAction.new(self, character)
    o.item        = item                                   -- the (empty/part) can
    o.rec         = rec                                    -- loco record
    o.fc          = item and item:getFluidContainer() or nil
    o.stopOnWalk  = true
    o.stopOnRun   = true
    o.caloriesModifier = 2.0
    local fuel  = (rec and rec.engine and rec.engine.fuel) or 0
    local cap   = o.fc and o.fc:getCapacity() or 0
    local cur   = o.fc and o.fc:getAmount() or 0
    local plan  = Diesel.siphon(fuel, cur, cap)
    o.maxTime   = math.max(1, plan.addedLitres * MS_PER_LITRE)
    return o
end

function RR_SiphonDieselAction:isValid()
    if inCab() then return false end        -- (AQ): not from the seat
    if onWalkway(self.character) then return false end   -- W6: fuel from the ground
    if not (self.item and self.rec and self.rec.engine and self.fc) then return false end
    if not self.rec.animal or self.rec.animal:isDead() then return false end
    -- an empty container or one already holding diesel; never a petrol can
    if not Diesel.acceptsFluid(fluidName(self.fc)) then return false end
    return Diesel.canSiphon(self.rec.engine.fuel, self.fc:getAmount(), self.fc:getCapacity())
end

function RR_SiphonDieselAction:waitToStart()
    self.character:faceThisObject(self.rec.animal)
    return self.character:shouldBeTurning()
end

function RR_SiphonDieselAction:update()
    self.character:faceThisObject(self.rec.animal)
    self.item:setJobDelta(self:getJobDelta())
    self.item:setJobType(getText("IGUI_RR_DieselSiphonOption"))
    self.character:setMetabolicTarget(Metabolics.HeavyDomestic)
end

function RR_SiphonDieselAction:start()
    self.item:setJobDelta(0.0)
    pcall(function() self:setActionAnim("TakeGasFromVehicle") end)
    pcall(function() self:setOverrideHandModels(nil, self.item:getStaticModel()) end)
    -- Vanilla siphon sound, world-emitter path (see RR_PourDieselAction:start).
    if RR.Sound then
        self.sound = RR.Sound.actionLoopStart(self.character:getX(), self.character:getY(),
                     self.character:getZ(), "CanisterAddFuelSiphon")
    end
end

local function applySiphon(self, frac)
    if RR.MPClient and self.rec.id then
        sendClientCommand(self.character, "RailroaderMP", "fuel", {
            id = self.rec.id, op = "siphon", itemId = self.item:getID(), frac = frac,
        })
        return
    end
    local res    = Diesel.siphon(self.rec.engine.fuel, self.fc:getAmount(), self.fc:getCapacity())
    local litres = Refuel.delivered(res.addedLitres, frac)
    if litres > 0 and Diesel.acceptsFluid(fluidName(self.fc)) then
        -- what comes out of a diesel loco is DIESEL, into any container -- an empty
        -- one included. (isValid already refused a container of anything else.)
        -- The units leaving her scale with the litres arriving, so a half-pulled hose
        -- still balances at both ends.
        local drawn = ((self.rec.engine.fuel or 0) - res.newFuel) * (litres / res.addedLitres)
        self.fc:addFluid(dieselFluid(), litres)
        self.rec.engine.fuel = math.max(0, (self.rec.engine.fuel or 0) - drawn)
        pcall(function() self.item:syncItemFields() end)
    end
end

function RR_SiphonDieselAction:stop()
    if self.sound and RR.Sound then RR.Sound.actionLoopStop(self.sound); self.sound = nil end
    settle(self, self:getJobDelta(), applySiphon)
    self.item:setJobDelta(0.0)
    ISBaseTimedAction.stop(self)
end

function RR_SiphonDieselAction:perform()
    if self.sound and RR.Sound then RR.Sound.actionLoopStop(self.sound); self.sound = nil end
    settle(self, 1, applySiphon)
    self.item:setJobDelta(0.0)
    ISBaseTimedAction.perform(self)
end

print("[Railroader] RR_FuelActions.lua: loaded OK")
