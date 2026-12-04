--***********************************************************************
-- Railroader / RR_BoardAction  --  climbing into the cab: a bar, then the door
--
-- Owner, 2026-09-18: *"прогресс бар задержки посадки в локомотив так же как при посадке в
-- машину. Со звуком закрытия металлической двери по окончании посадки."*
--
-- Getting into a car is a timed action (ISEnterVehicle); getting into the cab was instant --
-- the player was on the seat the frame E went down. So every route aboard (E, the context
-- menu, the pad's interact prompt, the seat menu) now goes through this bar first, because
-- all of them go through RR.Ride.board, and it is board() that queues it. The seating itself
-- is NOT re-implemented here: perform() calls RR.Ride.board(e, role, true), i.e. exactly the
-- code that ran before (the (AY) leave guard, the server request in MP, mountRecord in solo).
--
-- THE LENGTH is RR.Ride.BOARD_TIME in maxTime units (live; 0 or nil = board instantly, the
-- 2.1 behaviour). A fixed number, not game minutes: vanilla's car entry is an animation of
-- about a second of REAL time, not a stretch of game time, and a cab is climbed at the same
-- rate whatever the day length.
--
-- THE DOOR. RR.Ride.BOARD_DOOR_SOUND (default vanilla's "MetalDoorClose", a steel door on a
-- building -- the cab door of a GP7 is a steel door, not a car's) on the PLAYER's own emitter,
-- the path every vanilla door and car door uses. Deliberately NOT the locomotive's animal
-- emitter: bank events on an IsoAnimal emitter are silent in this build (3.B-2 part 1).
-- Played when the bar COMPLETES, i.e. "по окончании посадки"; a bar the player walks away
-- from closes nothing.
--
-- NO ANIMATION: the player turns to the cab and stands while the bar runs, exactly as he
-- does at a car door (owner, 2026-09-18).
--
-- isValid re-asks what the menu asked (the queue outlives the menu -- defect (AQ)): the record
-- is still in the world, the player is not already seated, and he is still within reach of
-- her hull (MOUNT_REACH plus a little slack, so a loco creeping past does not end the bar on
-- the exact boundary it was offered at). Walking or running ends it, as vanilla's bars do.
--***********************************************************************

require "TimedActions/ISBaseTimedAction"

RR_BoardAction = ISBaseTimedAction:derive("RR_BoardAction")

local REACH_SLACK = 0.5

local function R() return RR and RR.Ride end

local function inWorld(e)
    local active = RR and RR.TrainEntity and RR.TrainEntity.active
    if not (e and e.animal and active) then return false end
    for _, r in ipairs(active) do
        if r == e then return true end
    end
    return false
end

-- faceCab(self): turn to the CAB, the way a car's occupant turns to its door -- the driver's
-- seat point (RR_Body.seatWorld, the one definition the seat pin, the cab heat and the dome
-- light all use), not the body's centre, which on an 18-tile hull is the long hood.
local function faceCab(self)
    local e = self.rec
    local a = e and e.animal
    if not a then return end
    local x, y = a:getX(), a:getY()
    if e.lastPose and RR.Body and RR.Body.seatWorld then
        local size = 0.7
        pcall(function() size = a:getAnimalSize() end)
        local sx, sy = RR.Body.seatWorld(e.lastPose, size, 0)
        if sx then x, y = sx, sy end
    end
    pcall(function() self.character:facePosition(math.floor(x), math.floor(y)) end)
end

-- door (Task 3.H W3, owner 2026-11-02): "F" / "R" when he climbs in through one of her cab doors from
-- its landing -- the door OPENS when the bar starts, the bar is DOOR_BOARD_TIME (~0.5 s), and the door
-- SHUTS behind him when he sits down; an interrupted bar shuts it again (RR_LocoDoorsClient). A broken
-- door: the same bar, nothing to open or shut.
local function LDC() return RR and RR.LocoDoorsClient end

function RR_BoardAction:new(character, rec, role, door)
    local o = ISBaseTimedAction.new(self, character)
    o.rec        = rec
    o.role       = role
    o.door       = door
    o.stopOnWalk = true
    o.stopOnRun  = true
    o.maxTime    = (door and R() and R().DOOR_BOARD_TIME) or (R() and R().BOARD_TIME) or 30
    o.jobType    = getText("IGUI_RR_BoardCab")
    return o
end

function RR_BoardAction:isValid()
    local ride = R()
    if not ride or ride.current then return false end
    if not inWorld(self.rec) then return false end
    if self.door then
        -- through a door: he stays at THAT door on her landing (and she stands -- doorTarget is nil
        -- while she moves and he is pinned)
        local W = RR.LocoWalkClient
        local r, id = nil, nil
        if W and W.doorTarget then r, id = W.doorTarget(self.character) end
        return r == self.rec and id == self.door
    end
    local d = ride.hullDistOf and ride.hullDistOf(self.character, self.rec)
    local reach = (ride.MOUNT_REACH or 2.0) + REACH_SLACK
    return d ~= nil and d <= reach
end

function RR_BoardAction:waitToStart()
    faceCab(self)
    return self.character:shouldBeTurning()
end

-- No animation, deliberately (owner, 2026-09-18): a car's occupant plays none either --
-- he turns to the door, the bar runs, and he is in.
function RR_BoardAction:start()
    local L = LDC()
    if self.door and L and L.open then self.opened = L.open(self.rec, self.door) end
end

function RR_BoardAction:update()
    faceCab(self)
end

local function release(self)
    local ride = R()
    if ride and ride._boardBar == self then ride._boardBar = nil end
end

function RR_BoardAction:stop()
    release(self)
    local L = LDC()
    if self.door and self.opened and L and L.close then L.close(self.rec, self.door) end
    ISBaseTimedAction.stop(self)
end

function RR_BoardAction:perform()
    release(self)
    local ride = R()
    if ride and not ride.current and inWorld(self.rec) then
        self.rec._doorBoarding = self.door          -- Task 3.H W7c: the door goes with the board to the server
        ride.board(self.rec, self.role, true)
        local L = LDC()
        if self.door and L and L.close then
            -- her own door shuts behind him, with its own sound at the doorway (a broken one: nothing)
            L.close(self.rec, self.door)
        elseif ride.doorSound then
            ride.doorSound(self.character, ride.BOARD_DOOR_SOUND)
        end
    end
    ISBaseTimedAction.perform(self)
end

return RR_BoardAction
