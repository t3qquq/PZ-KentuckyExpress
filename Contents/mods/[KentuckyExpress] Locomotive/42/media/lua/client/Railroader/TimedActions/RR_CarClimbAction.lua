--***********************************************************************
-- Railroader / RR_CarClimbAction -- climbing INTO a standing car through a doorway, or DOWN
-- out of one with E (owner, 2026-09-24). One class, two directions, two different recipes.
--
-- CLIMBING IN = vanilla's window climb, cut where his FOOT IS IN THE OPENING. He stands on the
-- ground under the sill with z UNTOUCHED while the clips play: RR_CarClimbUp
-- (Bob_ClimbWindowStart: hands on the sill) and, on its own end event (RR_CarClimbUpDone),
-- RR_CarClimbOver (Bob_ClimbWindowEnd: the leg over and through). The second clip reports its
-- progress every 5 % (RR_CarClimbPc); at RR.CarInteriorClient.CLIMB_CUT_PC the action is cut
-- and perform() SNAPS him standing onto the deck. The cut is a live console knob because the
-- frame where the foot is in the opening cannot be read offline (vanilla's own LandLight in
-- that clip is at 0.10, which is where the default sits). The first cut (the start clip
-- alone) stopped at the hands on the sill -- owner, 2026-09-24 -- and the one before lerped z
-- through both clips and did not read at all.
--
-- CLIMBING DOWN = the END of vanilla's low-fence vault only (RR_CarVaultDown, Bob_VaultOver_End):
-- the part after he is already over the fence. He is put on the ground just outside the doorway
-- as it starts -- the clip itself carries his body down from fence height -- and the action ends
-- at the clip's 0.70 event (RR_CarVaultDone), vanilla's own ClimbFenceFinished point.
--
-- THE POSITION is ours, every update, off the car's drawn pose; the clips' root motion is not
-- trusted. Gravity is off for the whole climb (Cl.climb -> RR_CarInteriorClient.onPlayerUpdate)
-- and the hull clamp leaves him alone (Cl.exempt), or he would be thrown off the plating.
-- It cannot be walked out of (stopOnWalk false, as vanilla's climb states cannot); stopped any
-- other way it puts him back where he started. maxTime is only the FALLBACK for an anim node the
-- game did not load, and perform() says in the console which of the two ended it.
--***********************************************************************
require "TimedActions/ISBaseTimedAction"

RR_CarClimbAction = ISBaseTimedAction:derive("RR_CarClimbAction")

local function Cl() return RR and RR.CarInteriorClient end
local function I() return RR and RR.CarInterior end

local recs = {}
local function resolve(self)
    local cl = Cl()
    if not (cl and I() and RR.Body and RR.Body.records) then return nil end
    RR.Body.records(recs)
    for _, rec in ipairs(recs) do
        local units = rec.units
        if units then
            for i = 1, #units do
                local u = units[i]
                if u.id == self.carId and u.pose and u.pose.x then
                    local pose = self._pose or {}
                    self._pose = pose
                    pose.x, pose.y, pose.z = u.pose.x, u.pose.y, u.pose.z or 0
                    local s = (u.f == true) and -1 or 1
                    pose.dirX, pose.dirY = s * (u.pose.dirX or 1), s * (u.pose.dirY or 0)
                    return rec, u, pose
                end
            end
        end
    end
    return nil
end

function RR_CarClimbAction:new(character, carId, side, ud, dirIn)
    local o = ISBaseTimedAction.new(self, character)
    o.carId      = carId
    o.side       = side
    o.ud         = ud
    o.dirIn      = dirIn == true
    o.stopOnWalk = false
    o.stopOnRun  = false
    o.stopOnAim  = false
    local cl = Cl()
    -- NO-CLIP mode (owner, 2026-09-24): a plain bar of STEP_TIME with a sound, no player animation
    o.noAnim     = not (cl and cl.CLIMB_ANIM)
    if o.noAnim then
        o.maxTime = (cl and cl.STEP_TIME) or 45
        -- he is PINNED where he pressed E for the whole bar (holdStill): the first cut let him
        -- walk during it, and with the hull clamp off he ran through the floor into the car
        -- (owner, 2026-09-24). The bar is short; cancelling is Esc / another action.
    else
        o.maxTime = (o.dirIn and (cl and cl.CLIMB_IN_TIME) or (cl and cl.CLIMB_OUT_TIME)) or 150
    end
    o.jobType    = getText(o.dirIn and "IGUI_RR_CarClimbIn" or "IGUI_RR_CarClimbOut")
    o.phase      = nil
    o.endedBy    = nil
    return o
end

-- overSill(): is the car open to him right now? Climbing in he is on the ground until the snap
-- (the car opens when perform() puts him on the deck); climbing down he is outside from the start.
function RR_CarClimbAction:overSill()
    -- no-clip mode: the car opens as he starts in, and closes as he starts out
    if self.noAnim then return self.dirIn end
    return false
end

-- the anim variables our nodes set (RR_CarClimbUp.xml / RR_CarClimbOver.xml / RR_CarVaultDown.xml)
local UP_DONE, PC, VAULT_DONE = "RR_CarClimbUpDone", "RR_CarClimbPc", "RR_CarVaultDone"
local function readBool(chr, k) return chr:getVariableBoolean(k) == true end
local function readStr(chr, k) return chr:getVariableString(k) end
local function clearVars(chr)
    chr:setVariable(UP_DONE, false)
    chr:setVariable(VAULT_DONE, false)
    chr:setVariable(PC, "0")
end

function RR_CarClimbAction:isValid()
    local rec, u = resolve(self)
    if not (rec and u) then return false end
    if not rec.isCut and math.abs((rec.drive and rec.drive.v) or 0) >= I().C.V_STAND then return false end
    if not self.dirIn and not Cl().cur then return false end
    -- the doorway's sliding door must be open (RR_CarDoor): a queued climb -- a walk-to leg --
    -- that finds it shut is not a climb through a door
    if not self.started and Cl().doorOpen and not Cl().doorOpen(u, self.side) then return false end
    -- he must be AT the doorway: a walk-to leg that did not arrive must not end in a teleport
    if not self.started then
        local _, _, pose = resolve(self)
        local geo = pose and I().geom(u.kind)
        if geo then
            local sx, sy = I().toWorld(pose, self.ud, self.side * geo.halfWid)
            local dx, dy = self.character:getX() - sx, self.character:getY() - sy
            local reach = (Cl().CLIMB_REACH or 2.5)
            if dx * dx + dy * dy > reach * reach then return false end
        end
    end
    return true
end

function RR_CarClimbAction:waitToStart()
    return false
end

local function g(u) return I().geom(u.kind) end

local function setPhase(self, phase)
    if phase ~= self.phase then
        self.phase = phase
        self:setActionAnim(phase)
    end
end

function RR_CarClimbAction:place()
    local rec, u, pose = resolve(self)
    if not pose then return end
    local geo = g(u)
    if not geo then return end
    local lu, lw
    if self.dirIn then lu, lw = I().spotClimbIn(geo, self.side, self.ud)
    else lu, lw = I().spotOutside(geo, self.side, self.ud) end
    local x, y = I().toWorld(pose, lu, lw)
    -- z is the GROUND in both directions: climbing in, the clips lift him (the snap comes at the
    -- cut); climbing down, the vault's end carries him down from fence height by itself
    Cl().place(self.character, x, y, pose.z or 0)
    -- face the way he is going: into the car climbing in, away from it climbing down
    local s = self.dirIn and -self.side or self.side
    local fx, fy = s * pose.dirY, -s * pose.dirX        -- the car's +w direction, signed
    pcall(function() self.character:setForwardDirection(fx, fy) end)
end

local function sound(chr, name)
    if name then pcall(function() chr:playSound(name) end) end
end

-- no-clip mode: he stays EXACTLY where he pressed E until perform() -- on the ground going in,
-- on the deck coming out -- whatever the keys say
local function holdStill(self)
    local chr = self.character
    if not self.holdAt then
        local rec, u, pose = resolve(self)
        local geo = u and g(u)
        if not (pose and geo) then return end
        self.holdAt = { x = chr:getX(), y = chr:getY(),
                        z = self.dirIn and (pose.z or 0) or ((pose.z or 0) + geo.deckZ) }
    end
    local h = self.holdAt
    Cl().place(chr, h.x, h.y, h.z)
end

function RR_CarClimbAction:start()
    Cl().climb = self
    self.started = true
    if self.noAnim then
        sound(self.character, self.dirIn and Cl().SOUND_IN or Cl().SOUND_OUT)
        holdStill(self)
        return
    end
    pcall(clearVars, self.character)
    setPhase(self, self.dirIn and "RR_CarClimbUp" or "RR_CarVaultDown")
    self:place()
end

function RR_CarClimbAction:update()
    if self.noAnim then holdStill(self); return end
    self:place()
    local chr = self.character
    if self.dirIn then
        if self.phase == "RR_CarClimbUp" then
            local ok, up = pcall(readBool, chr, UP_DONE)
            if ok and up then setPhase(self, "RR_CarClimbOver") end
        elseif self.phase == "RR_CarClimbOver" then
            local ok, s = pcall(readStr, chr, PC)
            local pc = ok and tonumber(s) or 0
            if pc and pc >= (Cl().CLIMB_CUT_PC or 0.10) - 1e-6 then
                self.endedBy = string.format("the clip at %.2f (cut %.2f)", pc, Cl().CLIMB_CUT_PC or 0.10)
                self:forceComplete()
            end
        end
    else
        local ok, fin = pcall(readBool, chr, VAULT_DONE)
        if ok and fin then
            self.endedBy = "the vault clip's 0.70 event"
            self:forceComplete()
        end
    end
end

local function done(self)
    local cl = Cl()
    if cl and cl.climb == self then cl.climb = nil end
end

-- stop(): not finished -- back to where he started
function RR_CarClimbAction:stop()
    done(self)
    if self.noAnim then ISBaseTimedAction.stop(self); return end     -- nothing was moved
    pcall(clearVars, self.character)
    local rec, u, pose = resolve(self)
    local geo = u and g(u)
    if pose and geo then
        if self.dirIn then
            local lu, lw = I().spotOutside(geo, self.side, self.ud)
            local x, y = I().toWorld(pose, lu, lw)
            Cl().place(self.character, x, y, pose.z or 0)
            if RR.SeatHold then RR.SeatHold.ground(self.character) end
        else
            local lu, lw = I().spotInside(geo, self.side, self.ud)
            local x, y = I().toWorld(pose, lu, lw)
            Cl().place(self.character, x, y, (pose.z or 0) + geo.deckZ)
        end
    elseif not self.dirIn and Cl().cur then
        Cl().leave(self.character, "the car went away mid-climb")
        if RR.SeatHold then RR.SeatHold.ground(self.character) end
    end
    ISBaseTimedAction.stop(self)
end

function RR_CarClimbAction:perform()
    done(self)
    pcall(clearVars, self.character)
    print("[Railroader] car interior: climb " .. (self.dirIn and "in" or "down") .. " ended by "
          .. (self.endedBy or (self.noAnim and "the step bar (no clip, CLIMB_ANIM off)") or ("the FALLBACK timer at phase " .. tostring(self.phase)
              .. " -- an anim node did not report; are 42/media/AnimSets/player/actions/RR_Car*.xml loaded?")))
    local rec, u, pose = resolve(self)
    local geo = u and g(u)
    if pose and geo then
        if self.dirIn then
            -- THE SNAP: standing on the deck, just inside the doorway
            local lu, lw = I().spotInside(geo, self.side, self.ud)
            local x, y = I().toWorld(pose, lu, lw)
            Cl().place(self.character, x, y, (pose.z or 0) + geo.deckZ)
            local s = -self.side                                    -- facing into the car
            pcall(function() self.character:setForwardDirection(s * pose.dirY, -s * pose.dirX) end)
            Cl().enter(self.character, self.carId, u.kind, geo, pose)
        else
            if self.noAnim then
                local lu, lw = I().spotOutside(geo, self.side, self.ud)
                local x, y = I().toWorld(pose, lu, lw)
                Cl().place(self.character, x, y, pose.z or 0)
                sound(self.character, Cl().SOUND_LAND)
            end
            Cl().leave(self.character, "climbed down")
            if RR.SeatHold then RR.SeatHold.ground(self.character) end
        end
    end
    ISBaseTimedAction.perform(self)
end

return RR_CarClimbAction
