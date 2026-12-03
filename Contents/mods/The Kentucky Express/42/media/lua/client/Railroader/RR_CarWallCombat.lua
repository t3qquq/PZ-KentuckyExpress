--***********************************************************************
-- Railroader / RR_CarWallCombat -- A CAR'S WALL STOPS A BLOW.
--
-- Owner, 2026-10-03: "зомби можно толкнуть изнутри вагона через закрытую дверь -- исправь, и то
-- же касается ударов и прочей атаки". A boxcar has no wall TILES (RR_CarInterior's header says
-- why), and vanilla decides whether a swing, a shove or a stomp reaches a target with
-- LosUtil.lineClear over tiles -- so through a shut door or the planking, everything landed.
--
-- THE LEVER IS `shootable`, AND IT IS THE ONE VANILLA ASKS ON EVERY MELEE PATH (CombatManager,
-- decompile): calcValidTarget (:1689 -- the target the swing is aimed at, standing or on the
-- floor), calcHitListShove (the shove and the stomp) and calculateHitListWeapon (a melee
-- weapon's hit list) each drop a target whose isShootable() is false. It is a plain field
-- (IsoMovingObject.setShootable, ungated), and a zombie puts it back to true in its own update
-- (IsoZombie.java:3386), so it cannot be left set.
--
-- THE WINDOW IS THE PLAYER'S OWN UPDATE. OnPlayerUpdate fires in IsoPlayer.updateInternal2
-- (:2259) BEFORE super.update(), where the state machine runs the swing and its anim event
-- (attackCollisionCheck), and no zombie updates inside another character's update. So a target
-- flagged here is untargetable for exactly this player's attack this frame, and is given back
-- on OnTick (after IsoWorld.update) and at the start of the next player's update (split
-- screen: one player's wall is not another's). Only what WE turned off is turned back on --
-- our own animals are non-shootable for good and are never touched (they read false already).
--
-- THE RULE IS RR_CarInterior.wallBlocks: the line from him to the target may cross a car's wall
-- line only inside a doorway whose door lets a body through (RR_CarDoor.passable, the walking
-- rule's own test). So it covers a man inside hitting out, a man outside hitting a zombie on the
-- deck, and a blow straight through a car between them. An OPEN doorway is unchanged -- a man in
-- the doorway still swings at a zombie on the ground (the 2026-09-24 decision, deckZ < 0.5).
--
-- NOT COVERED, AND WHY: an AIMED FIREARM. Its hit list skips the shootable test
-- (calculateHitListWeapon) and asks the native Bullet raycast, which knows nothing of a car;
-- no Lua lever reaches it. Nor the grapple (dragging), whose list also never asks shootable.
--
-- Both modes: on a connected client the attack is computed by the attacker's own client
-- (CombatManager.calculateHitInfoList: `GameClient.client && !owner.isLocal()` returns early),
-- so a flag written here is the one that counts.
--
--   RR.CarWallCombat.enabled     live knob; false = vanilla (blows through the planking)
--   RR.CarWallCombat.REACH       tiles around him that are looked at (melee reach 3 + lunge 1)
--   RR.CarWallCombat.report()    the cars near him and what is behind a wall right now
--***********************************************************************

RR = RR or {}
local W = {}
RR.CarWallCombat = W

W.enabled = true
W.REACH = 4
W.flaggedTotal = 0     -- targets taken out of a blow this session (for report())

local flagged = {}     -- objects we set non-shootable, to give back
local nFlagged = 0
local recs = {}
local cars = {}        -- scratch: { g, pose, openPos, openNeg } near him this frame
local nCars = 0

local function Int() return RR.CarInterior end

local function blocked()
    if not W.enabled then return true end
    if RR.MPClient ~= nil then return false end
    if RR.MP and RR.MP.blocked and RR.MP.blocked() then return true end
    return false
end

local function setOn(o) o:setShootable(true) end
local function setOff(o) o:setShootable(false) end
local function readShoot(o) return o:isShootable() end

function W.restore()
    for k = 1, nFlagged do
        local o = flagged[k]
        flagged[k] = nil
        if o then pcall(setOn, o) end
    end
    nFlagged = 0
end

-- carsNear(x, y): fill `cars` with every car that has an inside and stands within reach of (x, y)
local function carsNear(x, y)
    nCars = 0
    local I = Int()
    if not (I and RR.Body and RR.Body.records) then return 0 end
    RR.Body.records(recs)
    local D = RR.CarDoor
    for _, rec in ipairs(recs) do
        local units = rec.units
        if units then
            for i = 1, #units do
                local u = units[i]
                local g = I.geom(u.kind)
                local p = u.pose
                if g and p and p.x then
                    local dx, dy = x - p.x, y - p.y
                    local lim = ((g.platform and g.platform.u1) or g.halfLen) + W.REACH
                    if dx * dx + dy * dy <= lim * lim then
                        nCars = nCars + 1
                        local c = cars[nCars]
                        if not c then c = { pose = {} }; cars[nCars] = c end
                        c.g = g
                        local cp = c.pose
                        cp.x, cp.y = p.x, p.y
                        if u.f == true then cp.dirX, cp.dirY = -(p.dirX or 1), -(p.dirY or 0)
                        else cp.dirX, cp.dirY = p.dirX or 1, p.dirY or 0 end
                        c.openPos = (not D) or D.passable(u, 1)
                        c.openNeg = (not D) or D.passable(u, -1)
                        if I.isEnd and I.isEnd(g) and D then
                            -- a caboose (phase 3): wallBlocks reads them as the END doorways at +u / -u,
                            -- and its hinged doors are addressed front -1 / rear +1 -- by the door's end
                            c.openPos, c.openNeg = true, true
                            for _, s in ipairs(D.list(u.kind) or {}) do
                                if D.isSwing(s) then
                                    if (tonumber(s.c) or 0) > 0 then c.openPos = D.passable(u, s.side)
                                    else c.openNeg = D.passable(u, s.side) end
                                end
                            end
                        end
                    end
                end
            end
        end
    end
    return nCars
end

-- behindWall(ax, ay, bx, by): is there a car wall between the two points?
local function behindWall(ax, ay, bx, by)
    local I = Int()
    for k = 1, nCars do
        local c = cars[k]
        local au, aw = I.toLocal(c.pose, ax, ay)
        local bu, bw = I.toLocal(c.pose, bx, by)
        if I.wallBlocks(c.g, au, aw, bu, bw, c.openPos, c.openNeg) then return true end
    end
    return false
end
W.behindWall = behindWall

local function isChar(o) return instanceof(o, "IsoGameCharacter") end

function W.onPlayerUpdate(p)
    W.restore()
    -- no car near any player (RR_Near, 2026-11-04): no wall to stop a blow; nothing was flagged above
    local N = RR.Near
    if N and N.idle() then return end
    if blocked() or not p or not Int() then return end
    if not p:isLocalPlayer() then return end
    local px, py, pz = p:getX(), p:getY(), p:getZ()
    if carsNear(px, py) == 0 then return end
    local cell = getCell()
    if not cell then return end
    local R = W.REACH
    local x0, y0, lz = math.floor(px), math.floor(py), math.floor(pz)
    for gx = x0 - R, x0 + R do
        for gy = y0 - R, y0 + R do
            local sq = cell:getGridSquare(gx, gy, lz)
            local list = sq and sq:getMovingObjects()
            if list then
                for k = 0, list:size() - 1 do
                    local o = list:get(k)
                    if o and o ~= p and isChar(o) then
                        local okS, shoot = pcall(readShoot, o)
                        if okS and shoot and behindWall(px, py, o:getX(), o:getY()) then
                            if pcall(setOff, o) then
                                nFlagged = nFlagged + 1
                                flagged[nFlagged] = o
                                W.flaggedTotal = W.flaggedTotal + 1
                            end
                        end
                    end
                end
            end
        end
    end
end

function W.report()
    print("[Railroader] car walls in combat: enabled=" .. tostring(W.enabled) .. "  blocked=" .. tostring(blocked())
          .. "  targets taken out of a blow this session: " .. tostring(W.flaggedTotal))
    local p = getPlayer()
    if not (p and Int()) then print("  (no player or no RR_CarInterior)"); return end
    local n = carsNear(p:getX(), p:getY())
    print(string.format("  cars with an inside within reach: %d  (REACH %.1f)", n, W.REACH))
    for k = 1, n do
        local c = cars[k]
        local u, w = Int().toLocal(c.pose, p:getX(), p:getY())
        print(string.format("    car at (%.1f, %.1f): you at u=%.2f w=%.2f  door +w %s, -w %s", c.pose.x, c.pose.y,
            u, w, c.openPos and "open" or "SHUT", c.openNeg and "open" or "SHUT"))
    end
    local list = getCell() and getCell():getZombieList()
    local shown = 0
    if list and n > 0 then
        for k = 0, list:size() - 1 do
            local z = list:get(k)
            local dx, dy = z:getX() - p:getX(), z:getY() - p:getY()
            if dx * dx + dy * dy <= W.REACH * W.REACH and shown < 12 then
                shown = shown + 1
                print(string.format("    zombie %.1f tiles away: %s", math.sqrt(dx * dx + dy * dy),
                    behindWall(p:getX(), p:getY(), z:getX(), z:getY()) and "BEHIND A WALL (cannot be hit)" or "in reach"))
            end
        end
    end
end

Events.OnTick.Add(W.restore)
if Events.OnPlayerUpdate then Events.OnPlayerUpdate.Add(W.onPlayerUpdate) end

print("[Railroader] RR_CarWallCombat.lua: loaded OK (a car's wall stops a blow)")

return W
