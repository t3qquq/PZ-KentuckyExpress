--***********************************************************************
-- Railroader / RR_SwitchAction  (throwing a switch is WORK, not a click)
--
-- A 1990s branch-line switch is hand-thrown: the crew walks to the stand and
-- heaves the lever over. So the context menu does not flip the state instantly --
-- it walks the survivor to the turnout (luautils.walkAdj) and queues this timed
-- action, which shows the usual progress bar for ~2.5s.
--
-- The state is applied ONLY in perform(), so an interrupted throw (the player
-- walks off, runs, or aims -- stopOnWalk/stopOnRun/stopOnAim) leaves the switch
-- exactly as it was. That is also the honest behaviour: a half-thrown switch is
-- not thrown.
--
-- Grounded in decompiled B42: IsoGameCharacter has faceThisObject(IsoObject) but
-- NOT faceLocation, hence the action holds the turnout IsoObject, not a square.
--***********************************************************************

print("[Railroader] RR_SwitchAction.lua: loading...")
require "TimedActions/ISBaseTimedAction"
require("Railroader/RR_TrackGraph")

ISRRThrowSwitch = ISBaseTimedAction:derive("ISRRThrowSwitch")

--------------------------------------------------------------------------
-- Valid while the graph still knows this switch AND it isn't already where we
-- want it (clicking the already-checked option is a no-op, not a 2.5s wait).
--------------------------------------------------------------------------
function ISRRThrowSwitch:isValid()
    if not (RR and RR.TrackGraph and RR.TrackGraph.has(self.baseId)) then return false end
    if RR.TrackGraph.getState(self.baseId, self.switchId) == self.state then return false end
    -- a train that rolls onto the points while the lever is being heaved ends the bar, saying so
    -- (the queue outlives the menu: RR_SwitchMenu.lockedBy is asked every tick, not once)
    if self:locked() then
        if not self._saidLock and RR.SwitchMenu and RR.SwitchMenu.sayLocked then RR.SwitchMenu.sayLocked(self.character) end
        self._saidLock = true
        return false
    end
    return true
end

function ISRRThrowSwitch:locked()
    if not (RR.SwitchMenu and RR.SwitchMenu.lockedBy) then return false end
    local def = RR.TrackGraph.defs and RR.TrackGraph.defs[self.baseId]
    for _, s in ipairs((def and def.switches) or {}) do
        if s.id == self.switchId then return RR.SwitchMenu.lockedBy(self.baseId, s) ~= nil end
    end
    return false
end

function ISRRThrowSwitch:start()
    self:setActionAnim("Loot")
    self.character:faceThisObject(self.object)
end

function ISRRThrowSwitch:update()
    self.character:faceThisObject(self.object)
end

function ISRRThrowSwitch:stop()
    ISBaseTimedAction.stop(self)
end

--------------------------------------------------------------------------
-- The lever goes over: this is the ONLY place the switch state changes.
--------------------------------------------------------------------------
function ISRRThrowSwitch:perform()
    if RR.MPClient then
        sendClientCommand(self.character, "RailroaderMP", "switch", {
            baseId = self.baseId, switchId = self.switchId, state = self.state,
        })
        ISBaseTimedAction.perform(self)
        return
    end
    -- THE THROW IS RR_SwitchMenu.throw's (2026-10-19): one definition for this bar, the debug
    -- N key and RR.API.requestThrowSwitch -- the lock re-asked in the frame that commits, the
    -- state, the lever remembered over the wheels', the save, the sound at the points (a
    -- POSITIONAL world one-shot, see throwSound below) and the halo. An interrupted bar never
    -- reaches this line, so an unfinished heave stays silent because nothing moved.
    local sq
    pcall(function()
        sq = (self.object and self.object.getSquare and self.object:getSquare())
             or (self.character and self.character:getSquare())
    end)
    if RR.SwitchMenu and RR.SwitchMenu.throw then
        RR.SwitchMenu.throw(self.baseId, self.switchId, self.state, self.character, sq)
    else
        print("[Railroader] ISRRThrowSwitch: RR_SwitchMenu is not loaded -- the lever cannot be thrown.")
    end
    ISBaseTimedAction.perform(self)
end

-- throwSound(sq) / sayThrown(p, state): what a thrown lever sounds and reads like, stated
-- once for both modes. NOT self.character:playSound: in B42 the character emitter went
-- silent on our loose .wav (it seems to want bank events now); getSoundManager():PlayWorldSound
-- is the path the loco engine/crush sounds use, and vanilla's ISShovelGround. In MULTIPLAYER perform() only ASKS -- the server may refuse (a train
-- on the points, too far) -- so the lever is heard when the server's `switch` broadcast
-- arrives (RR_MPClient), on EVERY client in earshot, and the halo goes to the man who threw
-- it. Until 2026-09-21 the MP branch returned above the sound and nobody heard a switch.
function ISRRThrowSwitch.throwSound(sq)
    if not sq then return end
    pcall(function() getSoundManager():PlayWorldSound("RR_SwitchThrow", sq, 0, 18, 1.0, true) end)
end

function ISRRThrowSwitch.sayThrown(p, state)
    if not p then return end
    local label = (state == "reverse") and getText("IGUI_RR_SwitchDiverge")
                                       or  getText("IGUI_RR_SwitchMain")
    pcall(function() HaloTextHelper.addText(p, getText("IGUI_RR_SwitchThrown", label)) end)
end

function ISRRThrowSwitch:new(character, object, baseId, switchId, state)
    local o = ISBaseTimedAction.new(self, character)
    o.object     = object
    o.baseId     = baseId
    o.switchId   = switchId
    o.state      = state
    o.maxTime    = 150      -- ~2.5s: a real heave on the stand
    o.stopOnWalk = true
    o.stopOnRun  = true
    return o
end

print("[Railroader] RR_SwitchAction.lua: loaded OK")
return ISRRThrowSwitch
