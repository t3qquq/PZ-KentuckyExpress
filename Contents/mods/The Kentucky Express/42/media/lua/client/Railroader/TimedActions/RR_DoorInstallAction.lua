--========================================================================
-- RR_DoorInstallAction -- HANGING A NEW END DOOR on a caboose whose door the zombies broke (Task 3.F
-- phase 8, owner 2026-10-15; ROLLING_STOCK_DESIGN 16.13). Vanilla's metal door, vanilla's job:
-- BuildWallMetal's animation (BlowTorch) and bed sound (BlowTorch), its time (200, -50 Handy), its
-- completion sound (BuildMetalStructureWallFrame) at the doorway.
--
-- EVERY RULE IS IN THE PURE RR_DoorDamage; reading his skill and bag, spending the inputs and paying
-- the XP is RR_DoorKit.install (shared -- the server runs the same code). This file is the bar.
--   from = "door"   at the doorway: its platform, or inside at it (RR_CarDoorClient.find)
--   from = "ground" beside the car (the Inspect menu's place: owner, Inspect works from the ground)
--   from = "loco"   her cab door (Task 3.H W3), from her landing at that door (RR_LocoDoorsClient)
--   from = "locoGround" her cab door, from the ground beside her through Inspect
-- MULTIPLAYER: nothing is predicted. `perform` sends `cardoorfix { car, side }` and the SERVER
-- (RR_ServerDoorWork) re-measures everything, spends, hangs it and answers `cardoorfixed` to every
-- client (the sound and the door, RR_CarDoorClient.heardFixed); a refusal comes back as `rejected`.
--========================================================================
require "TimedActions/ISBaseTimedAction"
local DD  = require("Railroader/RR_DoorDamage")
local Kit = require("Railroader/RR_DoorKit")

RR_DoorInstallAction = ISBaseTimedAction:derive("RR_DoorInstallAction")

local function DC() return RR.CarDoorClient end

-- the state the whole rule reads, his skill and bag included
local function state(self)
    local dc = DC()
    if not (dc and dc.installState) then return nil end
    local s = dc.installState(self.character, self.rec, self.unit, self.u, self.side, self.from)
    s.level, s.have = Kit.level(self.character), Kit.have(self.character)
    return s
end

local function isLoco(self) return self.from == "loco" or self.from == "locoGround" end

local function stillThere(self)
    local rec, u = self.rec, self.u
    if isLoco(self) then
        -- her cab door (Task 3.H W3): her door unit, which a coupling may have rebuilt -- the same animal
        local L = RR.LocoDoorsClient
        local cur = L and L.unit and L.unit(rec)
        if not (cur and rec.animal and cur.animal == rec.animal) then return false end
        self.u = cur
        local dead = false
        pcall(function() dead = rec.animal:isDead() end)
        return not dead
    end
    if not (rec and u and u.animal and rec.units and rec.units[self.unit] == u) then return false end
    local dead = false
    pcall(function() dead = u.animal:isDead() end)
    return not dead
end

function RR_DoorInstallAction:new(character, rec, unit, u, side, from)
    local o = ISBaseTimedAction.new(self, character)
    o.rec              = rec
    o.unit             = unit
    o.u                = u
    o.side             = side
    o.from             = (from == "ground" or from == "loco" or from == "locoGround") and from or "door"
    o.stopOnWalk       = true
    o.stopOnRun        = true
    o.caloriesModifier = 8              -- ISBuildAction's
    o.maxTime          = DD.installTime(Kit.handy(character))
    o.bedH             = 0
    o.jobType          = getText("IGUI_RR_DoorInstall")
    return o
end

function RR_DoorInstallAction:isValid()
    if not stillThere(self) then return false end
    local s = state(self)
    if not s then return false end
    local why = DD.refusal(s)
    self.why = why
    return why == nil
end

local function point(self)
    if isLoco(self) then
        local L, LD = RR.LocoDoorsClient, RR.LocoDoors
        if L and LD then return L.doorXY(self.rec, LD.ID[self.side]) end
        return nil
    end
    local dc = DC()
    if dc and dc.doorXY then return dc.doorXY(self.rec, self.u, self.side) end
    return nil
end

function RR_DoorInstallAction:waitToStart()
    local x, y = point(self)
    if x then self.character:faceLocationF(x, y) end
    return self.character:shouldBeTurning()
end

local function bedTick(self)
    local Work = RR.RerailWork
    if not (Work and Work.bedPlay) then return end
    local playing = false
    pcall(function() playing = self.bedH ~= 0 and self.character:getEmitter():isPlaying(self.bedH) end)
    if playing then return end
    self.bedH = Work.bedPlay(self.character, DD.C.WORK_SOUND) or 0
end

local function bedStop(self)
    local Work = RR.RerailWork
    if Work and Work.bedStop then Work.bedStop(self.character, self.bedH) end
    self.bedH = 0
end

function RR_DoorInstallAction:update()
    local x, y = point(self)
    if x then pcall(function() self.character:faceLocationF(x, y) end) end
    pcall(function() self.character:setMetabolicTarget(Metabolics.HeavyWork) end)
    bedTick(self)
end

function RR_DoorInstallAction:start()
    pcall(function() self:setActionAnim(DD.C.ANIM) end)
    pcall(function() self:setOverrideHandModels(Kit.torch(self.character), nil) end)
end

local function halo(self, text, good)
    pcall(function()
        if not HaloTextHelper then return end
        if good then HaloTextHelper.addText(self.character, text) else HaloTextHelper.addBadText(self.character, text) end
    end)
end

function RR_DoorInstallAction:stop()
    bedStop(self)
    if self.why then halo(self, getText(self.why), false) end
    ISBaseTimedAction.stop(self)
end

function RR_DoorInstallAction:perform()
    bedStop(self)
    if RR.MPClient then
        if self.u and (self.u.id ~= nil or isLoco(self)) then
            -- Task 3.H W7a: HER door is named by her id (her unit may be a stand-in with no id of its own)
            if isLoco(self) and self.rec and self.rec.id ~= nil then
                sendClientCommand(self.character, "RailroaderMP", "cardoorfix", { car = self.rec.id, side = self.side, loco = true })
            else
                sendClientCommand(self.character, "RailroaderMP", "cardoorfix", { car = self.u.id, side = self.side })
            end
        end
        ISBaseTimedAction.perform(self)
        return
    end
    local D = RR.CarDoor
    local hp, why, key = Kit.install(self.character, state(self) or {})
    if not hp then
        halo(self, getText(why or "IGUI_RR_RepairNotPossible"), false)
        print("[Railroader] door install refused: " .. tostring(key))
    else
        D.install(self.u, self.side, hp)
        if isLoco(self) then
            local dcc = DC()
            if dcc and dcc.persistUnit then dcc.persistUnit(self.u, self.side) end
        elseif RR.Cars and RR.Cars.persistUnit then pcall(RR.Cars.persistUnit, self.u) end
        local dc = DC()
        if dc and dc.playAt then dc.playAt(self.rec, DD.C.DONE_SOUND, point(self)) end
        halo(self, getText("IGUI_RR_DoorInstalled"), true)
        print(string.format("[Railroader] car %s: a new %s door hung (%d hp, MetalWelding %d)", tostring(self.u.id),
              D.name(D.spec(self.u.kind, self.side)), hp, Kit.level(self.character)))
    end
    ISBaseTimedAction.perform(self)
end
