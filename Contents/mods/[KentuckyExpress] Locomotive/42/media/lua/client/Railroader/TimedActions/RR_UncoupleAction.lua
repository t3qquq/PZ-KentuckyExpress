--***********************************************************************
-- Railroader / RR_UncoupleAction  --  lifting the cut lever: ONE bar, ONE halo
--
-- Task 3.B-2 part 2, sub-step 3b (2026-09-18). The owner's words for the shape of it: *"можно
-- упростить UX и не грузить игрока этапами, оставив 1 прогресс бар и 1 хало по результату
-- процесса"*. So the whole prototype sequence -- hand brakes on the cars that stay, close the
-- angle cock, lift the cut lever -- is the MEANING of one bar and not three states nobody would
-- read (the train pipe is not modelled, §4.2 of the design note).
--
-- THE BAR. 3 game minutes (RR_Coupling.BAR_MINUTES), converted by RR_Rerail.maxTime -- the one
-- conversion of game minutes into maxTime units, because a flat number is a different length of
-- game time on every day-length preset. The same in singleplayer and multiplayer (decision 3).
-- Stops on walk and run, like the switch throw.
--
-- isValid RE-ASKS THE WHOLE RULE EVERY TICK (RR_Uncouple.refusal -> RR_Coupling
-- .uncoupleRefusal): a train that starts rolling, a player who boards the cab, a unit that comes
-- off the rails -- each ends the bar, because the queue outlives the menu that offered it
-- (defect (AQ)'s lesson). It also checks the joint is still the SAME joint: the first car of the
-- part that would stay is remembered by id, so a composition changed under the bar (a console
-- split, a car deleted) cannot uncouple somewhere else. A refusal that ENDS a started bar says
-- why -- a bad halo and FixingItemFailed, in stop() -- while a bar the player walks away from
-- ends in silence, as every vanilla bar does.
--
-- THE RESULT is RR.Cuts.split(j, rec) -- 3a's proven split, nothing re-implemented -- and then
-- one halo by what it returned. The sounds are ours, at the JOINT, through RR.Sound.oneShotAt
-- (the free emitter moved to the point for the shot): RR_SwitchThrow for the cut lever and the
-- knuckle, RR_BrakeRelease for the hoses parting. NOT the animal's own emitter: bank events on
-- an IsoAnimal emitter are silent in this build (3.B-2 part 1, the impact sound), and this path
-- is the one the hard impact and the obstacle one-shots were moved to after that was measured.
-- Both are loose .ogg clips already registered in railroader_sounds.txt -- no restart needed.
--
-- MULTIPLAYER (step 4d): the bar is the same bar, and its last frame ASKS -- `uncouple` { id, a, b }
-- through RR_MPClient.sendUncouple -- instead of splitting. The server re-asks the whole rule and
-- answers: `uncoupled` (every client plays the two clips at the joint; the halo is ours) or
-- `rejected` with what = "uncouple". Nothing is predicted.
--***********************************************************************

require "TimedActions/ISBaseTimedAction"
local Coupling = require("Railroader/RR_Coupling")
local Rerail   = require("Railroader/RR_Rerail")

RR_UncoupleAction = ISBaseTimedAction:derive("RR_UncoupleAction")

local function U() return RR and RR.Uncouple end

local function cue(self, name)
    if RR.Sound and RR.Sound.cue then RR.Sound.cue(self.character, name) end
end

local function refused(self, key)
    local u = U()
    if u and u.sayRefused then u.sayRefused(self.character, key)
    else
        cue(self, "FixingItemFailed")
        pcall(function() HaloTextHelper.addBadText(self.character, getText(key)) end)
    end
end

-- sameJoint(self): the joint this bar was opened on still exists, with the same two units at it
-- (the side that stays is RR_Coupling.cutSide's: behind her, or -- sub-step 3g -- in front).
local function sameJoint(self)
    local units = self.rec and self.rec.units
    local a, b = units and units[self.joint], units and units[self.joint + 1]
    return a ~= nil and b ~= nil and a.id == self.leftId and b.id == self.rightId
end

function RR_UncoupleAction:new(character, rec, j)
    local o = ISBaseTimedAction.new(self, character)
    o.rec        = rec
    o.joint      = tonumber(j) or 1
    local units  = rec and rec.units
    local cf, ct, ahead = Coupling.cutSide(units, o.joint)
    local u      = units and units[ahead and o.joint or (o.joint + 1)]
    o.cutId      = u and u.id
    o.leftId     = units and units[o.joint] and units[o.joint].id
    o.rightId    = units and units[o.joint + 1] and units[o.joint + 1].id
    o.stay       = cf and (ct - cf + 1) or 0
    o.cache      = {}
    o.stopOnWalk = true
    o.stopOnRun  = true
    local mpd = 90
    pcall(function() mpd = getGameTime():getMinutesPerDay() end)
    o.maxTime    = Rerail.maxTime(Coupling.BAR_MINUTES, mpd)
    o.jobType    = getText("IGUI_RR_UncoupleOption")
    return o
end

function RR_UncoupleAction:isValid()
    if not sameJoint(self) then
        self.refusedKey = "IGUI_RR_Uncouple_Gone"
        return false
    end
    local u = U()
    if not (u and u.refusal) then return false end
    -- he climbed onto her walkway (Task 3.H W6): uncoupling is ground work -- ended in silence, as
    -- walking away from a bar is
    local W = RR.LocoWalkClient
    if W and W.refuses and W.refuses("uncouple", self.character) then
        self.refusedKey = nil
        return false
    end
    local key = u.refusal(self.character, self.rec, self.joint, self.cache)
    if key then
        self.refusedKey = key
        return false
    end
    self.refusedKey = nil
    return true
end

local function faceJoint(self)
    local jx, jy, jz = nil, nil, nil
    local u = U()
    if RR.Body and RR.Body.jointPoint and self.rec and u and u.sizeOf then
        jx, jy, jz = RR.Body.jointPoint(self.rec, self.joint, u.sizeOf(self.rec))
    end
    if jx then self.character:facePosition(math.floor(jx), math.floor(jy)) end
    return jx, jy, jz
end

function RR_UncoupleAction:waitToStart()
    faceJoint(self)
    return self.character:shouldBeTurning()
end

function RR_UncoupleAction:update()
    faceJoint(self)
    self.character:setMetabolicTarget(Metabolics.LightWork)
end

function RR_UncoupleAction:start()
    -- a man stooping at the coupler: the switch stand's own animation
    pcall(function() self:setActionAnim("Loot") end)
end

function RR_UncoupleAction:stop()
    -- A bar ended by a REFUSAL says why; one the player walked away from does not.
    if self.refusedKey then refused(self, self.refusedKey) end
    ISBaseTimedAction.stop(self)
end

function RR_UncoupleAction:perform()
    -- the rule once more, on the frame that commits (a refusal here is said, not swallowed)
    local key = (not sameJoint(self)) and "IGUI_RR_Uncouple_Gone" or nil
    if not key then
        local u = U()
        if u and u.refusal then key = u.refusal(self.character, self.rec, self.joint, self.cache)
        else key = "IGUI_RR_Uncouple_Failed" end
    end
    if key then
        refused(self, key)
        ISBaseTimedAction.perform(self)
        return
    end
    if RR.MPClient then
        -- the server's commit (4d): it answers `uncoupled` or `rejected`, and both speak
        local sent = RR.MPClient.sendUncouple and RR.MPClient.sendUncouple(self.rec, self.leftId, self.rightId)
        if not sent then refused(self, "IGUI_RR_Uncouple_Failed") end
        print(string.format("[Railroader] uncouple: asked the server at joint %d (units %s | %s)%s",
              self.joint, tostring(self.leftId), tostring(self.rightId), sent and "" or " -- NOT SENT"))
        ISBaseTimedAction.perform(self)
        return
    end
    -- where the joint is, BEFORE the split takes it away
    local jx, jy, jz = faceJoint(self)
    local c = RR.Cuts and RR.Cuts.split and RR.Cuts.split(self.joint, self.rec) or nil
    if c then
        if RR.Sound and RR.Sound.oneShotAt and jx then
            RR.Sound.oneShotAt(self.rec, "RR_SwitchThrow", 1.0, jx, jy, jz)
            RR.Sound.oneShotAt(self.rec, "RR_BrakeRelease", 1.0, jx, jy, jz)
        end
        pcall(function()
            if HaloTextHelper then HaloTextHelper.addText(self.character, getText("IGUI_RR_Uncoupled", #c.units)) end
        end)
        print(string.format("[Railroader] uncoupled by hand at joint %d: %d car(s) left standing as cut %s",
              self.joint, #c.units, tostring(c.id)))
    else
        refused(self, "IGUI_RR_Uncouple_Failed")
        print("[Railroader] uncouple: RR.Cuts.split refused (its line above says why)")
    end
    ISBaseTimedAction.perform(self)
end

return RR_UncoupleAction
