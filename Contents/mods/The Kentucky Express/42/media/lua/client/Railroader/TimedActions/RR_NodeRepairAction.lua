--========================================================================
-- RR_NodeRepairAction -- repairing a NODE: her engine (wrench + engine parts, by
-- Mechanics), her frame or a car's (torch + mask + sheet metal, by MetalWelding).
-- docs/REPAIR_DESIGN.md steps 3-5 (owner decisions 2026-09-19).
--
-- EVERY RULE IS IN THE PURE RR_Repair, and every read of the man and the bag and every spend
-- is in RR_RepairKit (shared -- the server's authority runs the same code). This file is the
-- bar: it faces the unit, plays vanilla's animation and bed, and at the end either does the
-- pass (singleplayer) or asks the server to (multiplayer).
--
-- A PASS SPENDS ITS MATERIAL WHATEVER THE ROLL SAYS (D6) and pays XP on success only (D7).
--
-- MULTIPLAYER (step 5): nothing is predicted. `perform` sends op = "node" and the server --
-- RR_ServerTrain.service -- re-reads the player's own skills and bag, rolls, spends, writes
-- the node and pays the XP (addXp only reaches a player from the server); its `nodeRepaired`
-- answer rings the cue and the halo (RR_MPClient), a refusal comes back as `rejected` with
-- what = "node". A car is welded the same way since step 4f, named by its own animal id (`car`).
--
-- The kit and the levels are globals (RR_NodeRepair_kit / _levels / _condition) because the
-- world menu (RR_DieselFluidBridge) greys its entries on the same reading of the bag.
--========================================================================
require "TimedActions/ISBaseTimedAction"
local Repair = require("Railroader/RR_Repair")
local Kit    = require("Railroader/RR_RepairKit")

-- in the cab, or on / inside a car (owner, 2026-10-09): a bar running when he climbs in stops
local function inCab()
    if RR.Ride ~= nil and RR.Ride.current ~= nil then return true end
    local Cl = RR.CarInteriorClient
    return Cl ~= nil and Cl.aboardCar ~= nil and Cl.aboardCar() == true
end

local function isCarUnit(rec, i)
    if RR.Cars and RR.Cars.isCar then return RR.Cars.isCar(rec, i or 1) end
    return (i or 1) > 1
end

function RR_NodeRepair_kit(character, node) return Kit.read(character, node) end
function RR_NodeRepair_levels(character) return Kit.levels(character) end

-- RR_NodeRepair_condition(rec, unit, node) -> the node's condition, or nil
function RR_NodeRepair_condition(rec, unit, node)
    if not rec then return nil end
    if isCarUnit(rec, unit) then
        return (RR.Cars and RR.Cars.conditionOf and RR.Cars.conditionOf(rec, unit)) or 1
    end
    local eng = rec.engine
    if not eng then return nil end
    if node == Repair.NODE_FRAME then return tonumber(eng.frame) or 1 end
    return tonumber(eng.condition) or 0
end

RR_NodeRepairAction = ISBaseTimedAction:derive("RR_NodeRepairAction")

local function targetAnimal(self)
    if not isCarUnit(self.rec, self.unit) then return self.rec and self.rec.animal end
    local u = self.rec and self.rec.units and self.rec.units[self.unit]
    return u and u.animal or nil
end

function RR_NodeRepairAction:new(character, rec, unit, node)
    local o = ISBaseTimedAction.new(self, character)
    local L = Repair.ladder(node) or Repair.ladder(Repair.NODE_ENGINE)
    o.rec              = rec
    o.node             = Repair.ladder(node) and node or Repair.NODE_ENGINE
    o.unit             = tonumber(unit) or (RR.Cars and RR.Cars.headIndex and RR.Cars.headIndex(rec)) or 1
    o.stopOnWalk       = true
    o.stopOnRun        = true
    o.caloriesModifier = 4
    o.jobType          = getText(L.optionKey)
    o.maxTime          = L.maxTime
    o.bed              = L.workSound
    o.bedH             = 0
    return o
end

function RR_NodeRepairAction:isValid()
    if inCab() then return false end                  -- (AQ): an outside job
    local rec = self.rec
    if not (rec and (rec.engine or rec.isCut) and rec.animal and not rec.animal:isDead()) then return false end
    if isCarUnit(rec, self.unit) and not targetAnimal(self) then return false end
    -- a car has only its frame
    if isCarUnit(rec, self.unit) and self.node ~= Repair.NODE_FRAME then return false end
    -- standing on her WALKWAY (Task 3.H W6): her ENGINE yes (the hood doors open onto it); the frame
    -- and a car only from the ground (RR_LocoWalk.mayFromWalkway) -- a bar running when he climbs on ends
    local W = RR.LocoWalkClient
    if W and W.refuses then
        local job = isCarUnit(rec, self.unit) and "car" or ((self.node == Repair.NODE_FRAME) and "frame" or "engine")
        if W.refuses(job, self.character) then return false end
    end
    -- the whole rule, every frame: a tool that breaks, a torch that runs dry, the last engine
    -- part used by something else, the node already at his ceiling -- each ends the bar
    return Repair.nodeRefusal(self.node, RR_NodeRepair_condition(rec, self.unit, self.node),
                              Kit.levels(self.character), (Kit.read(self.character, self.node))) == nil
end

function RR_NodeRepairAction:waitToStart()
    local a = targetAnimal(self)
    if a then self.character:faceThisObject(a) end
    return self.character:shouldBeTurning()
end

local function bedTick(self)
    if not self.bed then return end
    local Work = RR.RerailWork
    if not (Work and Work.bedPlay) then return end
    local playing = false
    pcall(function() playing = self.bedH ~= 0 and self.character:getEmitter():isPlaying(self.bedH) end)
    if playing then return end
    self.bedH = Work.bedPlay(self.character, self.bed) or 0
end

local function bedStop(self)
    local Work = RR.RerailWork
    if Work and Work.bedStop then Work.bedStop(self.character, self.bedH) end
    self.bedH = 0
end

function RR_NodeRepairAction:update()
    local a = targetAnimal(self)
    if a then self.character:faceThisObject(a) end
    local L = Repair.ladder(self.node)
    pcall(function() self.character:setMetabolicTarget(Metabolics[L.metabolics]) end)
    bedTick(self)
end

function RR_NodeRepairAction:start()
    local L = Repair.ladder(self.node)
    local _, tool = Kit.read(self.character, self.node)
    pcall(function() self:setActionAnim(L.anim) end)
    pcall(function() self:setOverrideHandModels(tool, nil) end)
end

function RR_NodeRepairAction:stop()
    bedStop(self)
    ISBaseTimedAction.stop(self)
end

local function cue(self, name)
    if RR.Sound and RR.Sound.cue then RR.Sound.cue(self.character, name) end
end

local function halo(self, text, good)
    pcall(function()
        if not HaloTextHelper then return end
        if good then HaloTextHelper.addText(self.character, text) else HaloTextHelper.addBadText(self.character, text) end
    end)
end

-- write(self, from, to): hers on the engine state, a car's through RR_Cars.repair (the one
-- writer of a car's condition; it persists on the car's animal)
local function write(self, from, to)
    if isCarUnit(self.rec, self.unit) then
        if RR.Cars and RR.Cars.repair then RR.Cars.repair(self.rec, self.unit, to - from) end
        return
    end
    if self.node == Repair.NODE_FRAME then self.rec.engine.frame = to else self.rec.engine.condition = to end
end

function RR_NodeRepairAction:perform()
    bedStop(self)
    if RR.MPClient then
        if isCarUnit(self.rec, self.unit) then
            -- STEP 4f (F1): a car is welded on the server too, named by ITS animal id -- the server
            -- measures the reach to the car's hull (not to her, who may be 80 tiles off or, for a
            -- cut, nowhere), runs RR_RepairKit.pass on this player and answers `nodeRepaired`.
            local u = targetAnimal(self) and self.rec.units[self.unit]
            if u and u.id ~= nil then
                sendClientCommand(self.character, "RailroaderMP", "fuel",
                    { car = u.id, op = "node", node = self.node })
            else
                halo(self, getText("IGUI_RR_RepairNotPossible"), false)
                print("[Railroader] node repair: the car has no body on this client -- nothing sent")
            end
        elseif self.rec and self.rec.id then
            sendClientCommand(self.character, "RailroaderMP", "fuel",
                { id = self.rec.id, op = "node", node = self.node })
        end
        ISBaseTimedAction.perform(self)
        return
    end
    local L = Repair.ladder(self.node)
    local cond = RR_NodeRepair_condition(self.rec, self.unit, self.node)
    local roll = 0.5
    pcall(function() roll = ZombRandFloat(0, 1) end)
    local out, _, why = Kit.pass(self.character, self.node, cond, roll)
    if not out then
        cue(self, Repair.FAIL_SOUND)
        halo(self, getText("IGUI_RR_RepairNotPossible"), false)
        print("[Railroader] node repair refused: " .. tostring(why))
    elseif out.success then
        write(self, out.from, out.to)
        cue(self, L.doneSound)
        halo(self, getText(L.doneKey), true)
    else
        cue(self, Repair.FAIL_SOUND)
        halo(self, getText("IGUI_RR_RepairFailed"), false)
    end
    if out then
        print(string.format("[Railroader] node repair (%s, unit %d): roll %.3f vs fail %.2f -> %s, %.3f -> %.3f",
              tostring(self.node), self.unit, roll, out.p or 0, out.success and "OK" or "FAILED", out.from or 0, out.to or 0))
    end
    ISBaseTimedAction.perform(self)
end
