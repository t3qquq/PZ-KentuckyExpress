--***********************************************************************
-- Railroader / RR_ServiceActions  -- the depot-service timed (progress-bar) actions,
-- modelled on RR_FuelActions:
--   * RR_DepotRefuelAction   -- depot reserve -> loco tank    (RR_Refuel)
--   * RR_FillFromDepotAction -- depot reserve -> fuel container (RR_DieselFluid)
--
-- The refuel applies INCREMENTALLY across the bar (tied to getJobDelta), so an
-- interrupted action only consumes what actually flowed -- the reserve is never
-- billed for diesel the tank did not receive. Duration scales with the amount moved.
-- SP-focused. (Battery charging is gone: a flat bank is jump-started off external
-- power via the normal crank, not a timed action here.)
--***********************************************************************

require "TimedActions/ISBaseTimedAction"

local Refuel = require("Railroader/RR_Refuel")
local Engine = require("Railroader/RR_Engine")
local Diesel = require("Railroader/RR_DieselFluid")

local function fuelCap()    return (Engine and Engine.C and Engine.C.FUEL_CAP) or 600 end

local MS_PER_UNIT   = 1000 / Refuel.RATE    -- diesel units -> ms
local MS_PER_LITRE  = 150                    -- can fill feel (matches RR_FuelActions)

-- Fluid identity -- the depot reserve is DIESEL, so a container filled from it comes
-- out holding diesel, empty or not. (Same rule and same former bug as RR_FuelActions:
-- an empty container used to fall back to vanilla Petrol.)
local function dieselFluid()
    return (Fluid and Fluid.Get and Fluid.Get(Diesel.FLUID)) or Diesel.FLUID
end

local function fluidName(fc)
    local prim = fc and fc:getPrimaryFluid()
    return prim and prim:getFluidTypeString() or nil
end

-- reserveOf(action): the diesel left in THIS action's tank. Every action carries the
-- station it was opened at (there is more than one bulk tank on the line now), so a
-- fill can only ever spend the reserve of the tank the survivor walked up to. A nil
-- station falls back to the depot, which is what an old-style call meant.
local function reserveOf(a)
    if not RR.ServiceDepot then return 0 end
    return RR.ServiceDepot.getReserve(a and a.station) or 0
end

-- does the tank this action draws from still have power? Asked every tick like the
-- (AQ) seat test: the queue outlives the menu, and a generator that runs dry or is
-- switched off mid-fill stops the pump. settle() books what already flowed.
-- Fails OPEN only when RR_ServiceDepot is missing (the reserve read fails first).
local function tankPowered(a)
    if not (RR.ServiceDepot and RR.ServiceDepot.powered) then return true end
    return RR.ServiceDepot.powered(a and a.station) == true
end

--------------------------------------------------------------------------
-- settle(self, frac, apply): the part of the transfer that actually happened.
-- See the note in RR_FuelActions -- the same rule, the same guard, and the same
-- report behind it (2026-08-23: a tank fill broken off "at the very end" moved
-- nothing at all on a server, because every transfer was booked in perform()).
--------------------------------------------------------------------------
local function settle(self, frac, apply)
    if self._settled then return end
    self._settled = true
    apply(self, math.max(0, math.min(1, tonumber(frac) or 0)))
end

--------------------------------------------------------------------------
-- inCab() -- true while the survivor is sitting at a control stand. Same rule and
-- same one copy of the reasoning as RR_FuelActions.inCab: servicing is an outside
-- job (defect (AQ), owner 2026-08-28), written out in full at the menu that offers
-- these actions, RR_DieselFluidBridge.onFillWorldContextMenu. Here it closes the
-- gap the menu cannot: boarding while a bar is running would otherwise finish the
-- fill -- or the repair -- from the seat.
--------------------------------------------------------------------------
local function inCab()
    if (RR and RR.Ride and RR.Ride.current) ~= nil then return true end
    -- on / inside a car (owner, 2026-10-09): servicing is done from the ground
    local Cl = RR and RR.CarInteriorClient
    return Cl ~= nil and Cl.aboardCar ~= nil and Cl.aboardCar() == true
end

-- walkwayRefuses(job, character): standing on her WALKWAY (Task 3.H W6) -- fuel, a car and anything but
-- her engine are ground work (RR_LocoWalk.mayFromWalkway), so a bar running when he climbs on ends
local function walkwayRefuses(job, character)
    local W = RR and RR.LocoWalkClient
    return W ~= nil and W.refuses ~= nil and W.refuses(job, character) == true
end

--========================================================================
-- RR_DepotRefuelAction  -- depot reserve -> loco tank
--========================================================================
RR_DepotRefuelAction = ISBaseTimedAction:derive("RR_DepotRefuelAction")

function RR_DepotRefuelAction:new(character, rec, station)
    local o = ISBaseTimedAction.new(self, character)
    o.rec              = rec
    o.station          = station          -- WHICH tank pays for this fill
    o.stopOnWalk       = true
    o.stopOnRun        = true
    o.caloriesModifier = 1.5
    local reserve = reserveOf(o)
    local fuel    = (rec and rec.engine and rec.engine.fuel) or 0
    o.startReserve = reserve
    o.startFuel   = fuel
    o.total       = Refuel.fillAmount(fuel, fuelCap(), reserve)   -- units that will move
    o.applied     = 0
    o.maxTime     = math.max(1, o.total * MS_PER_UNIT)
    return o
end

function RR_DepotRefuelAction:isValid()
    if inCab() then return false end        -- (AQ): not from the seat
    if walkwayRefuses("fuel", self.character) then return false end     -- W6
    if not (self.rec and self.rec.engine and self.rec.animal and not self.rec.animal:isDead()) then return false end
    if not tankPowered(self) then return false end
    local reserve = reserveOf(self)
    return self.total > 0 and Refuel.canRefuel(self.rec.engine.fuel or 0, fuelCap(), reserve)
end

function RR_DepotRefuelAction:waitToStart()
    self.character:faceThisObject(self.rec.animal)
    return self.character:shouldBeTurning()
end

-- move the increment of diesel that "flowed" since the last frame.
local function pushFuel(self, frac)
    if RR.MPClient then return end
    local want = self.total * (tonumber(frac) or self:getJobDelta())
    local add  = want - self.applied
    if add > 1e-6 then
        self.rec.engine.fuel = math.min(fuelCap(), self.startFuel + want)
        if RR.ServiceDepot then RR.ServiceDepot.addReserve(self.station, -add) end
        self.applied = want
    end
end

function RR_DepotRefuelAction:update()
    self.character:faceThisObject(self.rec.animal)
    pushFuel(self)
    self.character:setMetabolicTarget(Metabolics.LightDomestic)
end

function RR_DepotRefuelAction:start()
    pcall(function() self:setActionAnim("TakeGasFromVehicle") end)
    -- Vanilla vehicle-at-the-pump refuel sound, via the world emitter (character:playSound
    -- is silent on the player in this B42 build -- see RR_Sound.actionLoopStart).
    if RR.Sound then
        self.sound = RR.Sound.actionLoopStart(self.character:getX(), self.character:getY(),
                     self.character:getZ(), "VehicleAddFuelFromGasPump")
    end
end

-- In SINGLEPLAYER `pushFuel` has already moved everything the bar earned, frame by
-- frame, so this only has to close the books. On a connected client it moved nothing
-- (the server owns the reserve and the tank), so the fraction goes on the wire and
-- the server scales its own arithmetic by it.
local function applyDepot(self, frac)
    if RR.MPClient and self.rec.id then
        sendClientCommand(self.character, "RailroaderMP", "fuel", {
            id = self.rec.id, op = "depot", station = self.station and self.station.id,
            frac = frac,
        })
        return
    end
    pushFuel(self, frac)
end

function RR_DepotRefuelAction:stop()
    if self.sound and RR.Sound then RR.Sound.actionLoopStop(self.sound); self.sound = nil end
    settle(self, self:getJobDelta(), applyDepot)
    ISBaseTimedAction.stop(self)
end

function RR_DepotRefuelAction:perform()
    if self.sound and RR.Sound then RR.Sound.actionLoopStop(self.sound); self.sound = nil end
    self:getJobDelta()             -- ensure delta is 1 at completion
    settle(self, 1, applyDepot)
    -- Say what HAPPENED (player report, 2026-11-09: a drained tank answered "Refuelled"
    -- over a gauge that did not move). Solo knows what flowed (`applied`); a connected
    -- client knows what it asked for (`total`) and the server answers a refusal itself.
    local moved = RR.MPClient and self.total or self.applied
    pcall(function()
        if not HaloTextHelper then return end
        if (moved or 0) < Refuel.MIN_DELIVERY then
            HaloTextHelper.addBadText(self.character, getText("IGUI_RR_DepotDry"))
        else
            HaloTextHelper.addText(self.character, getText("IGUI_RR_DepotRefuelled"))
            -- and the moment the tank runs out, not on the next visit
            if Refuel.isDry((self.startReserve or 0) - moved) then
                HaloTextHelper.addBadText(self.character, getText("IGUI_RR_DepotDry"))
            end
        end
    end)
    ISBaseTimedAction.perform(self)
end

--========================================================================
-- RR_FillFromDepotAction  -- depot reserve -> a fuel container (carry fuel out).
-- The depot reserve is a units source exactly like the loco tank, so this reuses
-- the pure, unit-tested Diesel.siphon (units source -> can litres).
--========================================================================
RR_FillFromDepotAction = ISBaseTimedAction:derive("RR_FillFromDepotAction")

function RR_FillFromDepotAction:new(character, item, station)
    local o = ISBaseTimedAction.new(self, character)
    o.item             = item
    o.station          = station          -- WHICH tank pays for this fill
    o.fc               = item and item:getFluidContainer() or nil
    o.stopOnWalk       = true
    o.stopOnRun        = true
    o.caloriesModifier = 1.5
    local reserve = reserveOf(o)
    local cur     = o.fc and o.fc:getAmount() or 0
    local cap     = o.fc and o.fc:getCapacity() or 0
    local plan    = Diesel.siphon(reserve, cur, cap)
    o.startReserve = reserve
    o.planDrawn   = reserve - plan.newFuel   -- units a full fill takes out of the tank
    o.planLitres  = plan.addedLitres
    o.maxTime     = math.max(1, plan.addedLitres * MS_PER_LITRE)
    return o
end

function RR_FillFromDepotAction:isValid()
    if inCab() then return false end        -- (AQ): not from the seat
    if walkwayRefuses("fuel", self.character) then return false end     -- W6
    if not (self.item and self.fc) then return false end
    if not Diesel.acceptsFluid(fluidName(self.fc)) then return false end
    if not tankPowered(self) then return false end
    local reserve = reserveOf(self)
    return reserve > 0 and Diesel.canSiphon(reserve, self.fc:getAmount(), self.fc:getCapacity())
end

function RR_FillFromDepotAction:update()
    self.item:setJobDelta(self:getJobDelta())
    self.item:setJobType(getText("IGUI_RR_DepotFillCan"))
    self.character:setMetabolicTarget(Metabolics.LightDomestic)
end

function RR_FillFromDepotAction:start()
    self.item:setJobDelta(0.0)
    pcall(function() self:setActionAnim("TakeGasFromVehicle") end)
    pcall(function() self:setOverrideHandModels(nil, self.item:getStaticModel()) end)
    -- Vanilla "fill a canister at the pump" sound, world-emitter path (see above).
    if RR.Sound then
        self.sound = RR.Sound.actionLoopStart(self.character:getX(), self.character:getY(),
                     self.character:getZ(), "CanisterAddFuelFromGasPump")
    end
end

-- DEFINED ABOVE ITS CALL SITES ON PURPOSE: a `local function` is in scope only from
-- its own line down, so a stop() above this would resolve the name as a nil global and
-- throw at the one moment this exists to handle. Met twice in one day, 2026-08-23 --
-- see RR_Sound's bellGain and the suite's forward-reference scan.
local function applyDepotCan(self, frac)
    if RR.MPClient then
        sendClientCommand(self.character, "RailroaderMP", "fuel", {
            id = 0, op = "depotCan", station = self.station and self.station.id,
            itemId = self.item:getID(), frac = frac,
        })
        return
    end
    local reserve = reserveOf(self)
    local res     = Diesel.siphon(reserve, self.fc:getAmount(), self.fc:getCapacity())
    local litres  = Refuel.delivered(res.addedLitres, frac)
    if litres > 0 and Diesel.acceptsFluid(fluidName(self.fc)) then
        -- What leaves the tank scales with what reaches the can, so half a fill takes
        -- half the reserve and not all of it.
        local drawn = (reserve - res.newFuel) * (litres / res.addedLitres)
        self.fc:addFluid(dieselFluid(), litres)
        if RR.ServiceDepot then RR.ServiceDepot.setReserve(self.station, math.max(0, reserve - drawn)) end
        pcall(function() self.item:syncItemFields() end)
    end
end

function RR_FillFromDepotAction:stop()
    if self.sound and RR.Sound then RR.Sound.actionLoopStop(self.sound); self.sound = nil end
    settle(self, self:getJobDelta(), applyDepotCan)
    self.item:setJobDelta(0.0)
    ISBaseTimedAction.stop(self)
end

function RR_FillFromDepotAction:perform()
    if self.sound and RR.Sound then RR.Sound.actionLoopStop(self.sound); self.sound = nil end
    settle(self, 1, applyDepotCan)
    self.item:setJobDelta(0.0)
    pcall(function()
        if not HaloTextHelper then return end
        if (self.planLitres or 0) <= 0 then
            HaloTextHelper.addBadText(self.character, getText("IGUI_RR_DepotDry"))
            return
        end
        HaloTextHelper.addText(self.character, getText("IGUI_RR_DepotCanFilled"))
        -- the can took the last of it: say so now, not on the next visit
        if Refuel.isDry((self.startReserve or 0) - (self.planDrawn or 0)) then
            HaloTextHelper.addBadText(self.character, getText("IGUI_RR_DepotDry"))
        end
    end)
    ISBaseTimedAction.perform(self)
end

--========================================================================
-- RR_RepairAction  -- putting condition BACK into a locomotive, with a progress
-- bar of maxTime 300 -- the same value vanilla's own engine
-- repair spends, ISVehicleMechanics.onRepairEngine passing `time = 300` into
-- ISRepairEngine). ONE action for both methods and both modes:
--
--   * WHICH METHOD -- the wrench (+0.05, no ceiling) or the duct tape (+0.005,
--     refused above RR_Repair's ceiling) is `o.method`, an id into the pure
--     RR_Repair table. The bar, the animation and the gates are identical; only
--     the arithmetic differs, and the arithmetic is not here.
--   * WHICH MODE -- on a connected client `perform` sends the request and the
--     server owns the write (RR_ServerTrain.service, op = "repair"). In
--     singleplayer THERE IS NO SERVER TO ASK: `media/lua/server/` is loaded in
--     solo, but RR_ServerTrain.lua stands down on its first line there
--     (`if isClient() or not isServer() then return end`, M1), so its service()
--     never runs and a solo repair that only sent a command would burn five
--     minutes and do nothing -- which is exactly what this action did when it
--     landed inert in M1. So solo applies the plan locally, the way pushFuel
--     above already does for diesel, and the condition rides home in
--     RR_TrainEntity's own per-tick `md.rrCond`.
--
-- Both paths run the SAME pure RR_Repair.plan. The client's copy is not a
-- prediction of the server's answer, it is the same function; what the server
-- adds is authority (it re-reads its own condition and its own copy of the item)
-- rather than a second rulebook.
--
-- THE JOB HAS A SOUND NOW, AND THE END OF IT HAS ANOTHER (owner, 2026-09-17: "when
-- the locomotive is repaired there is no sound at the end of the action -- it should
-- sound like a successful car repair in vanilla"). Until then a pass was silent from
-- the first frame to the last: no bed under the bar and nothing when it closed, which
-- is the same silence RR_RerailActions had to fix on 2026-09-04, and this is that fix
-- applied one mechanic over, through the same two proven paths:
--   * the BED (`m.workSound`, the wrench's `RepairWithWrench`) runs for the length of
--     the bar through RR.RerailWork.bedPlay / bedStop -- the ONE definition of how a
--     vanilla bed is started on the character emitter in this mod, re-started when it
--     runs out, on ISBuildAction's own guard, and stopped by whoever started it, in
--     stop() AND perform();
--   * the CUE (`m.doneSound` on a pass that took, Repair.FAIL_SOUND on one that did
--     not) is a one-shot through RR.Sound.cue -- local player, UI volume, no world
--     noise. Vanilla has no "it worked" chime for a wrench; what it HAS is the sound
--     of a tape repair taking (`FixWithTape`) and of a repair failing
--     (`FixingItemFailed`), both from FixingManager.fixItem and both borrowed here
--     as they are. The wrench's cue is one of vanilla's own completionSounds.
-- Which sound is which is a property of the METHOD and lives in the pure table, so
-- the server's `serviced` answer (RR_MPClient) rings the same cue for the same pass.
--
-- THE SAME ACTION REPAIRS A CAR (Task 3.B-2 part 2, 2026-09-17). `unit` (1 = the
-- locomotive, i >= 2 = the i-th unit of her consist) picks the target: the bar faces the
-- unit's own animal, the plan is asked with Repair.TARGET_CAR -- which is where the tape is
-- refused, by the pure table and not by a branch here -- and the write goes through
-- RR_Cars.repair, the one writer of a car's condition, while the locomotive keeps the
-- proven `eng.condition = plan.to` line below. Singleplayer only: a car does not exist on
-- a server yet, and a car unit on a connected client is refused out loud rather than sent.
--========================================================================
local Repair = require("Railroader/RR_Repair")

-- toolDesc(item, method) -> the descriptor RR_Repair.qualifies reads. This is the
-- only engine work either end does on "is this a tool": the tag is resolved by NAME
-- out of the method row, so the client cannot be looking at a different constant
-- from the server. ItemTag.hasTag takes the ENUM and nothing else -- passing a String
-- corrupts the Kahlua call frame for the rest of the session (see RR_DieselFluidBridge
-- .findHose), so the lookup is `ItemTag[name]` and a miss simply leaves `tagged` false.
local function toolDesc(item, methodId)
    if not item then return nil end
    local m = Repair.method(methodId)
    local d = { fullType = nil, tagged = false, broken = false, empty = false }
    pcall(function() d.fullType = item:getFullType() end)
    pcall(function() d.broken = item:isBroken() and true or false end)
    if m and m.tag and ItemTag and ItemTag[m.tag] and item.hasTag then
        pcall(function() d.tagged = item:hasTag(ItemTag[m.tag]) and true or false end)
    end
    if m and m.wears == "uses" then
        -- A drainable with nothing left. isEmptyUses is the engine's own test;
        -- getCurrentUsesFloat is the fallback for a build that lacks it.
        pcall(function()
            if item.isEmptyUses then d.empty = item:isEmptyUses() and true or false
            elseif item.getCurrentUsesFloat then d.empty = (item:getCurrentUsesFloat() or 0) <= 0 end
        end)
    end
    return d
end
RR_ServiceActions_toolDesc = toolDesc      -- shared with the menu (same descriptor, one copy)

-- findTool(inv, methodId) -> the first item in the bag (recursively) that qualifies.
-- Tag first where the method has one, then each concrete type. Broken/empty items are
-- rejected by RR_Repair.qualifies, so a worn-out wrench does not "count" and the menu
-- greys with "you need a wrench" rather than offering five minutes of refusal --
-- which is how vanilla treats a broken tool too (it never destroys one; every consumer
-- filters with isBroken()).
local function findTool(inv, methodId)
    if not inv then return nil end
    local m = Repair.method(methodId)
    if not m then return nil end
    local function firstOk(list)
        if not (list and list.size) then return nil end
        for i = 0, list:size() - 1 do
            local it = list:get(i)
            if it and Repair.qualifies(m, toolDesc(it, m)) then return it end
        end
        return nil
    end
    -- ALL of them, not the first: getFirstTagRecurse / getFirstTypeRecurse would hand
    -- back a BROKEN wrench and we would then report "no wrench" while a good second one
    -- sat in the same bag. The vanilla pattern is getAllTagRecurse(tag, ArrayList.new())
    -- (ISAnimalContextMenu.lua:246); both list methods are present in the shipped
    -- 42.20.2 jar. This runs on a menu build, not on a tick.
    if m.tag and ItemTag and ItemTag[m.tag] and inv.getAllTagRecurse and ArrayList then
        local hit
        pcall(function() hit = firstOk(inv:getAllTagRecurse(ItemTag[m.tag], ArrayList.new())) end)
        if hit then return hit end
    end
    for _, t in ipairs(m.types) do
        local hit
        pcall(function() hit = firstOk(inv:getAllTypeRecurse(t)) end)
        if hit then return hit end
    end
    return nil
end
RR_ServiceActions_findTool = findTool       -- shared with the menu

RR_RepairAction = ISBaseTimedAction:derive("RR_RepairAction")

-- isCarUnit(rec, i): is unit i a CAR rather than her? Since sub-step 3g the list is in route
-- order and she may stand anywhere in it (cars coupled at her nose come first), so "unit 1 is
-- the locomotive" is no longer a rule: RR_Cars.isCar is, and this falls back to it only when
-- RR_Cars is absent (a harness), where the old reading is the only one there is.
local function isCarUnit(rec, i)
    if RR.Cars and RR.Cars.isCar then return RR.Cars.isCar(rec, i or 1) end
    return (i or 1) > 1
end

-- targetAnimal(self) -> the IsoAnimal the bar faces: hers, or the car's.
local function targetAnimal(self)
    if not isCarUnit(self.rec, self.unit) then return self.rec and self.rec.animal end
    local u = self.rec and self.rec.units and self.rec.units[self.unit]
    return u and u.animal or nil
end

function RR_RepairAction:new(character, rec, tool, methodId, unit)
    local o = ISBaseTimedAction.new(self, character)
    local m = Repair.method(methodId or "wrench") or Repair.method("wrench")
    o.rec               = rec
    o.tool              = tool
    o.wrench            = tool          -- legacy field name, kept so nothing outside breaks
    o.method            = m.id
    o.unit              = tonumber(unit) or (RR.Cars and RR.Cars.headIndex and RR.Cars.headIndex(rec)) or 1
    o.target            = isCarUnit(rec, o.unit) and Repair.TARGET_CAR or Repair.TARGET_LOCO
    o.stopOnWalk        = true
    o.stopOnRun         = true
    o.caloriesModifier  = 4
    o.jobType           = getText(Repair.key(m, "option", o.target))
    o.maxTime           = m.maxTime
    o.bed               = m.workSound   -- nil for the tape: no bed, as vanilla's tape fix has none
    o.bedH              = 0
    return o
end

function RR_RepairAction:isValid()
    if inCab() then return false end        -- (AQ): not from the seat
    -- a standing CUT has no engine and is still repaired (3f); every unit of it is a car
    if not (self.rec and (self.rec.engine or self.rec.isCut) and self.rec.animal
            and not self.rec.animal:isDead()) then return false end
    -- W6: from her walkway the tape mends her ENGINE (hood doors); a car is worked from the ground
    if walkwayRefuses(isCarUnit(self.rec, self.unit) and "car" or "engine", self.character) then return false end
    -- a car that has been uncoupled, removed or not yet streamed in ends the bar
    if isCarUnit(self.rec, self.unit) and not targetAnimal(self) then return false end
    if not self.tool then return false end
    if not self.character:getInventory():containsID(self.tool:getID()) then return false end
    -- Re-asked every frame of the bar: a wrench that breaks in the player's hands
    -- mid-repair (or a roll of tape spent by something else) stops the action instead
    -- of completing it on a tool that no longer qualifies.
    return Repair.qualifies(self.method, toolDesc(self.tool, self.method))
end

function RR_RepairAction:waitToStart()
    local a = targetAnimal(self)
    if a then self.character:faceThisObject(a) end
    return self.character:shouldBeTurning()
end

-- The bed is (re)started HERE and not in start(), on RR_RerailActions' own reasoning:
-- a method with no bed costs nothing, and the re-start when the clip runs out shares
-- the frame the bar is already spending. A handle of 0 is "the engine does not know
-- that name" and is silence with no error, so it is said once per bar.
local function bedTick(self)
    if not self.bed then return end
    local Work = RR.RerailWork
    if not (Work and Work.bedPlay) then return end
    local playing = false
    pcall(function()
        playing = self.bedH ~= 0 and self.character:getEmitter():isPlaying(self.bedH)
    end)
    if playing then return end
    local h = Work.bedPlay(self.character, self.bed)
    self.bedH = h or 0
    if self.bedH == 0 and not self.bedWarned then
        self.bedWarned = true
        print("[Railroader] repair: the work sound '" .. tostring(self.bed)
              .. "' did not start (handle 0) -- the engine does not know that name, so"
              .. " this bar is silent.")
    end
end

local function bedStop(self)
    local Work = RR.RerailWork
    if Work and Work.bedStop then Work.bedStop(self.character, self.bedH) end
    self.bedH = 0
end

function RR_RepairAction:update()
    local a = targetAnimal(self)
    if a then self.character:faceThisObject(a) end
    self.character:setMetabolicTarget(Metabolics.MediumWork)
    bedTick(self)
end

function RR_RepairAction:start()
    -- Vanilla engine-repair animation, tool in hand.
    pcall(function() self:setActionAnim("VehicleWorkOnMid") end)
    pcall(function() self:setOverrideHandModels(self.tool, nil) end)
end

function RR_RepairAction:stop()
    bedStop(self)
    ISBaseTimedAction.stop(self)
end

-- charge(item, method): spend the tool, the way its own kind of wear works.
--   "condition" -- one point off. setCondition(0) does NOT remove the item: it sets
--                  `broken` and plays the break sound (InventoryItem.java:2776-2783),
--                  and vanilla leaves broken tools in the bag for every consumer to
--                  filter. So there is nothing to delete here; RR_Repair.qualifies is
--                  what stops it being offered again.
--   "uses"      -- one drainable use. DrainableComboItem.Use() decrements and, on the
--                  last one, removes the empty roll from the container itself.
local function charge(item, wears)
    if not item then return end
    if wears == "uses" then
        pcall(function() item:Use() end)
    else
        pcall(function() item:setCondition(math.max(0, (item:getCondition() or 0) - 1)) end)
    end
    pcall(function() item:syncItemFields() end)
end

-- cue(self, name): the end of the bar, through the ear. See the header: a one-shot
-- vanilla never stops, for the local player only.
local function cue(self, name)
    if RR.Sound and RR.Sound.cue then RR.Sound.cue(self.character, name) end
end

function RR_RepairAction:perform()
    bedStop(self)
    if RR.MPClient and isCarUnit(self.rec, self.unit) then
        -- A car on a server is WELDED (RR_NodeRepairAction, op = "node" with `car`, step 4f):
        -- the M6 wrench is retired there and the tape is the engine's alone, so this action has
        -- nothing to ask the server for. Said with the halo and the cue (audit F2) -- a bar that
        -- ends in silence is the defect (AZ) was made of.
        pcall(function()
            if HaloTextHelper then HaloTextHelper.addBadText(self.character, getText("IGUI_RR_RepairNotPossible")) end
        end)
        if RR.Repair and RR.Repair.FAIL_SOUND then cue(self, RR.Repair.FAIL_SOUND) end
        print("[Railroader] repair: a car on a server is welded (the frame entry), not repaired with this tool")
        ISBaseTimedAction.perform(self)
        return
    end
    if RR.MPClient then
        -- The server re-runs the same plan against its own copy of the condition and
        -- of the item, and answers with the "serviced" halo or a rejection key -- and
        -- the CUE rides on that answer (RR_MPClient's `serviced` / `rejected`), not on
        -- the bar closing: nothing is predicted here, the way the re-railing pass is not.
        if self.rec and self.rec.id and self.tool then
            sendClientCommand(self.character, "RailroaderMP", "fuel", {
                id = self.rec.id, op = "repair", method = self.method, itemId = self.tool:getID(),
            })
        end
        ISBaseTimedAction.perform(self)
        return
    end
    -- SINGLEPLAYER / co-op host: nobody else is going to do this.
    local m    = Repair.method(self.method)
    local eng  = self.rec and self.rec.engine
    local unit = self.unit or 1
    local isCar = isCarUnit(self.rec, unit)
    local cond
    -- on her the M6 methods are the ENGINE's (REPAIR_DESIGN §4: the tape reaches the engine
    -- only); the frame is welded, RR_NodeRepairAction. The server's interim weaker-node rule
    -- stands until step 5 moves the node repair there.
    local node = "engine"
    if not isCar then
        cond = eng and ((node == "frame") and (eng.frame or 1) or eng.condition) or 0
    else
        cond = (RR.Cars and RR.Cars.conditionOf and RR.Cars.conditionOf(self.rec, unit)) or 0
    end
    local plan = Repair.plan(self.method, cond, toolDesc(self.tool, self.method), self.target)
    if plan.ok and isCar then
        -- a CAR: the one writer, RR_Cars.repair (persists on the car's animal)
        if not (RR.Cars and RR.Cars.repair) then plan = { ok = false, reason = "IGUI_RR_Reject_Unknown" } end
    end
    if plan.ok and (eng or isCar) then
        if not isCar then
            if node == "frame" then eng.frame = plan.to else eng.condition = plan.to end
        else
            RR.Cars.repair(self.rec, unit, plan.gain)
        end
        charge(self.tool, plan.wears)
        cue(self, m.doneSound)
        pcall(function()
            if HaloTextHelper then HaloTextHelper.addText(self.character, getText(Repair.key(m, "done", self.target))) end
        end)
        print(string.format("[Railroader] repaired by %s (unit %d, %s): condition %.3f -> %.3f (+%.3f)",
              tostring(self.method), unit, isCar and "frame" or node, plan.from, plan.to, plan.gain))
    else
        cue(self, Repair.FAIL_SOUND)
        pcall(function()
            if HaloTextHelper then HaloTextHelper.addBadText(self.character, getText(plan.reason)) end
        end)
        print("[Railroader] repair refused: " .. tostring(plan.reason))
    end
    ISBaseTimedAction.perform(self)
end

print("[Railroader] RR_ServiceActions.lua: loaded OK")
