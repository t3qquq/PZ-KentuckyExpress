--***********************************************************************
-- Railroader / RR_LeaveCabAction -- out of her cab through a door, the mirror of boarding through one
-- (Task 3.H W3, owner 2026-11-02; docs/LOCO_WALK_DESIGN.md §7).
--
-- The bar runs Ride.DOOR_LEAVE_TIME (~0.5 s) with the door SHUT while he is still in the seat; at its
-- end the door OPENS as Ride.dismount puts him on that door's landing (RR_LocoWalkClient.leaveBy) and
-- SHUTS behind him once swung open (RR_LocoDoorsClient.openBehind; owner 2026-11-02: the door opens
-- while he goes out, not before). Interrupted (he is no longer seated, the radial is used again; with
-- RR.LocoWalkClient.MOVING off also: she starts to move) nothing has opened and he stays seated. Since
-- W4 she may be ROLLING: he steps out onto the landing and walks, and the stand is left as it was.
-- A broken door: the same bar, nothing to open or shut.
-- Queued by Ride.leaveByDoor, only where the walk runs (singleplayer); elsewhere the old instant step-off.
-- FORCE (owner 2026-11-02): a zombie standing in that doorway or on its landing no longer traps him -- the
-- bar is Ride.DOOR_FORCE_TIME long, a zombie arriving does not end it, and at its end every zombie still
-- standing there is knocked down (RR_LocoBoarders.shoveOut) and he steps out over them.
--***********************************************************************

require "TimedActions/ISBaseTimedAction"

RR_LeaveCabAction = ISBaseTimedAction:derive("RR_LeaveCabAction")

local function R() return RR and RR.Ride end
local function LDC() return RR and RR.LocoDoorsClient end

function RR_LeaveCabAction:new(character, rec, door, force)
    local o = ISBaseTimedAction.new(self, character)
    o.rec        = rec
    o.door       = door
    o.force      = force == true
    o.stopOnWalk = false          -- he is seated: movement is blocked
    o.stopOnRun  = false
    if o.force then
        o.maxTime = (R() and R().DOOR_FORCE_TIME) or 72
    else
        o.maxTime = (R() and R().DOOR_LEAVE_TIME) or 24
    end
    o.jobType    = getText("IGUI_RR_LeaveCab")
    return o
end

local function standing(rec)
    local W = RR.LocoWalkClient
    if W and W.standing then return W.standing(rec) == true end
    return math.abs((rec.drive and rec.drive.v) or 0) <= 0.05
end

function RR_LeaveCabAction:isValid()
    local ride = R()
    if not (ride and ride.current == self.rec) then return false end
    -- Task 3.H W5: a zombie stepped into that doorway (or onto its landing) while the bar ran -- an
    -- ordinary bar ends; a forcing one does not (he is shoving past them)
    if not self.force and RR.LocoBoarders and RR.LocoBoarders.doorBlocked
            and RR.LocoBoarders.doorBlocked(self.rec, self.door) then return false end
    -- Task 3.H W4 (owner, 2026-11-02): out onto the landing of a MOVING loco as well, where the walk on a
    -- moving loco runs; with RR.LocoWalkClient.MOVING off, only while she stands (W3)
    local W = RR.LocoWalkClient
    if W and W.walksMoving and W.walksMoving() then return true end
    return standing(self.rec)
end

function RR_LeaveCabAction:waitToStart() return false end

function RR_LeaveCabAction:start() end

function RR_LeaveCabAction:update() end

local function release(self)
    local ride = R()
    if ride and ride._leaveBar == self then ride._leaveBar = nil end
end

function RR_LeaveCabAction:stop()
    release(self)
    ISBaseTimedAction.stop(self)
end

function RR_LeaveCabAction:perform()
    release(self)
    local ride = R()
    if ride and ride.current == self.rec then
        -- quiet: her own door opens and shuts behind him, with its sounds at the doorway
        local L = LDC()
        -- forcing: the zombies standing in the doorway / on the landing go down first, he steps over them.
        -- Asked again here whatever the bar was: one may have stepped in during an ordinary bar's last tick
        local B = RR.LocoBoarders
        if B and B.shoveOut and B.doorBlocked and (self.force or B.doorBlocked(self.rec, self.door)) then
            pcall(B.shoveOut, self.rec, self.door)
        end
        if self.door and L and L.openBehind then L.openBehind(self.rec, self.door) end
        ride.dismount(nil, { door = self.door, quiet = true })
    end
    ISBaseTimedAction.perform(self)
end

return RR_LeaveCabAction
