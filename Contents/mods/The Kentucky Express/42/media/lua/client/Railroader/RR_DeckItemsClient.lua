--***********************************************************************
-- Railroader / RR_DeckItemsClient -- THINGS ON A CAR'S FLOOR, this process's half (owner,
-- 2026-10-03; docs/ROLLING_STOCK_DESIGN.md part XIV). The rules are RR_DeckItems, the wrappers and
-- the sweep RR_DeckItemsWork; this file binds them.
--
-- SINGLEPLAYER: the io below, the sweep the tick a car moves off (RR_DeckItemsWork.watch over every
-- car with a hold), and the orphan settle.
-- BOTH MODES (a connected client too -- in multiplayer the server sweeps, RR_ServerDeckItems):
--   * the client's own copy of the floor-square choice (ISInventoryTransferAction:
--     getNotFullFloorSquare) and the 3D cursor's height (ISPlace3DItemCursor:getSurface)
--   * the LIFT: a sleeping bag on a deck is drawn deckZ up (renderYOffset); the server sets it on
--     its own copy after the object was already sent, so every client lifts its own copy of a
--     tagged bag on a standing car's deck (every LIFT_EVERY seconds, cars within LIFT_R)
--   * the loot panel's floor: from the ground, a thing on a deck only from an open doorway (RR_Hold's
--     rule); on a deck there is no floor button at all -- the hold is the car's floor there, and a
--     thing thrown down goes straight into it (RR_CarHold)
--   * sleep on a bag: vanilla's own Sleep entry, its confirmation routed straight to
--     onSleepWalkToComplete (vanilla would path to a square under the deck); Rest is refused
--   * a man asleep on a deck is woken when the car moves off
--   * the server's `deckswept` packet: the sound at the car and the halo for whoever is near
--
--   RR.DeckItemsClient.report()   the counters, what is on the floor of the car you stand in
--   RR.DeckItemsWork.enabled      live knob (false = the 2026-09-24 rule: the floor out of reach)
--***********************************************************************

require "Railroader/RR_DeckItems"
require "Railroader/RR_DeckItemsWork"

RR = RR or {}
local C = {}
RR.DeckItemsClient = C

C.LIFT_EVERY = 0.5      -- s
C.LIFT_R = 30           -- tiles
C.SETTLE_EVERY = 1.0    -- s
C.SOUND = "CrateWoodTransferItem"
C.SOUND_VOL = 1.0
C.lifted = 0
C.heard = 0

local W = RR.DeckItemsWork
local function DI() return RR.DeckItems end
local function Int() return RR.CarInterior end

local function mp() return RR.MPClient ~= nil end
local function blocked()
    if mp() then return false end
    if RR.MP and RR.MP.blocked and RR.MP.blocked() then return true end
    return false
end
local function nowMs() return getTimestampMs and getTimestampMs() or 0 end

local recs = {}

-- the car ------------------------------------------------------------------------------------------
local function carPose(u, out)
    local p = u.pose
    if not (p and p.x) then return nil end
    out = out or {}
    out.x, out.y, out.z = p.x, p.y, p.z or 0
    if u.f == true then out.dirX, out.dirY = -(p.dirX or 1), -(p.dirY or 0)
    else out.dirX, out.dirY = p.dirX or 1, p.dirY or 0 end
    return out
end

local function standing(rec)
    if rec.isCut then return true end
    local v = math.abs(rec.drive and rec.drive.v or 0)
    if mp() then v = math.max(v, math.abs(tonumber(rec._sV) or 0)) end
    return v < Int().C.V_STAND
end
C.standing = standing

local function isCar(rec, i)
    return RR.Cars and RR.Cars.isCar and RR.Cars.isCar(rec, i) == true
end

-- deckKind(u) -> g when this car has a floor things may lie on (an inside AND a hold to sweep into)
local kindCache = {}     -- kind -> g, or false (asked once: Hold.spec builds a table per call)
local function deckKind(u)
    local k = u.kind or ""
    local g = kindCache[k]
    if g == nil then
        g = Int().geom(k)
        if not (g and RR.Hold and RR.Hold.spec(k)) then g = false end
        kindCache[k] = g
    end
    return g or nil
end

local function eachCar(fn)
    if not (RR.Body and RR.Body.records) then return end
    RR.Body.records(recs)
    for _, rec in ipairs(recs) do
        local units = rec.units
        if units then
            for i = 1, #units do
                local u = units[i]
                if isCar(rec, i) then
                    local g = deckKind(u)
                    if g and fn(rec, i, u, g) then return end
                end
            end
        end
    end
end

local function findUnit(id)
    if id == nil then return nil end
    local fr, fi, fu
    if not (RR.Body and RR.Body.records) then return nil end
    RR.Body.records(recs)
    for _, rec in ipairs(recs) do
        for i, u in ipairs(rec.units or {}) do
            if u.id == id then fr, fi, fu = rec, i, u; break end
        end
        if fu then break end
    end
    return fr, fi, fu
end

-- io ------------------------------------------------------------------------------------------------
local io = {}

function io.deckOf(chr)
    if not chr or chr ~= getPlayer() then return nil end
    local Cl = RR.CarInteriorClient
    local cur = Cl and Cl.cur
    if not cur or cur.ride then return nil end
    local rec, i, u = findUnit(cur.id)
    if not (rec and u and standing(rec)) then return nil end
    local g = deckKind(u)
    local pose = g and carPose(u, {})
    if not pose then return nil end
    return rec, i, u, g, pose
end

function io.deckAt(x, y, z)
    local I = Int()
    local hit = nil
    eachCar(function(rec, i, u, g)
        if not standing(rec) then return false end
        local pose = carPose(u, {})
        if not pose then return false end
        local ok
        if z == nil then
            local lu, lw = I.toLocal(pose, x, y)
            ok = I.inside(g, lu, lw)
        else
            ok = DI().isOn(g, pose, x, y, z) ~= nil
        end
        if ok then hit = { rec, i, u, g, pose }; return true end
        return false
    end)
    if hit then return hit[1], hit[2], hit[3], hit[4], hit[5] end
    return nil
end

io.findCar = findUnit
function io.poseOf(rec, i, u) return carPose(u, {}) end
function io.square(x, y, z)
    local cell = getCell()
    return cell and cell:getGridSquare(x, y, z) or nil
end
function io.containers(rec, i, u)
    if mp() or not (RR.CarHold and RR.CarHold.containers) then return nil end
    return (RR.CarHold.containers(u))
end
function io.doorOpen(u, side)
    if RR.CarDoor and RR.CarDoor.passable then return RR.CarDoor.passable(u, side) == true end
    return false
end

local function playAt(x, y, z, name, vol)
    pcall(function()
        local em = getWorld():getFreeEmitter(x, y, z)
        local h = nil
        pcall(function() h = em:playSoundImpl(name, false, nil) end)
        if h == nil then h = em:playSound(name) end
        if h and vol then pcall(function() em:setVolume(h, vol) end) end
    end)
end

-- told(...): the sweep happened -- heard at the car, and said to the player if he is near it
function C.tell(x, y, z, s)
    playAt(x, y, z, C.SOUND, C.SOUND_VOL)
    C.heard = C.heard + 1
    local p = getPlayer()
    if not (p and HaloTextHelper) then return end
    local dx, dy = p:getX() - x, p:getY() - y
    if dx * dx + dy * dy > DI().C.SAY_R * DI().C.SAY_R then return end
    pcall(HaloTextHelper.addText, p, getText("IGUI_RR_DeckSwept"))
    if (tonumber(s and s.spilled) or 0) > 0 then
        pcall(HaloTextHelper.addBadText, p, getText("IGUI_RR_DeckSpilled"))
    end
end

function io.told(rec, i, u, pose, s)
    C.tell(pose.x, pose.y, pose.z or 0, s)
end

C.io = io

-- the client's wrappers -----------------------------------------------------------------------------
local function installClient()
    local T = ISInventoryTransferAction
    if T and not T._rrDeck and T.getNotFullFloorSquare then
        T._rrDeck = true
        local orig = T.getNotFullFloorSquare
        T.getNotFullFloorSquare = function(self, item)
            local _, _, _, g, pose = W.deckOf(self.character)
            if g then
                return W.deckSquare(self.character, g, pose, function(sq)
                    return self:canDropOnFloor(sq) and self:floorHasRoomFor(sq, item)
                end)
            end
            return orig(self, item)
        end
    end
    local P = ISPlace3DItemCursor
    if P and not P._rrDeck and P.getSurface then
        P._rrDeck = true
        local orig = P.getSurface
        P.getSurface = function(self, square)
            local r = orig(self, square)
            if W.enabled and square and self.chr then
                local _, _, _, g, pose = W.deckOf(self.chr)
                if g then
                    local x = square:getX() + (tonumber(self.render3DItemXOffset) or 0.5)
                    local y = square:getY() + (tonumber(self.render3DItemYOffset) or 0.5)
                    local lu, lw = Int().toLocal(pose, x, y)
                    if Int().inside(g, lu, lw) then return DI().zoff(g, pose, square:getZ()) end
                end
            end
            return r
        end
    end
    local M = ISWorldObjectContextMenu
    if M and not M._rrDeck then
        M._rrDeck = true
        local origConfirm = M.onConfirmSleep
        if origConfirm then
            M.onConfirmSleep = function(this, button, player, bed)
                local id = bed and W.tagOf(bed)
                if W.enabled and id ~= nil and button and button.internal == "YES" then
                    local p = getSpecificPlayer(player)
                    local _, _, u = W.deckOf(p)
                    M.sleepDialog = nil
                    if not (u and u.id == id) then
                        pcall(HaloTextHelper.addBadText, p, getText("IGUI_RR_DeckBagFar"))
                        return
                    end
                    pcall(function()
                        p:setVariable("ExerciseStarted", false)
                        p:setVariable("ExerciseEnded", true)
                        ISTimedActionQueue.clear(p)
                    end)
                    -- straight to the bed: vanilla would walk him to a square UNDER the deck first
                    M.onSleepWalkToComplete(player, bed)
                    return
                end
                return origConfirm(this, button, player, bed)
            end
        end
        local origRest = M.onRest
        if origRest then
            M.onRest = function(bed, player, ...)
                if W.enabled and bed and W.tagOf(bed) ~= nil then
                    local p = getSpecificPlayer(player)
                    pcall(HaloTextHelper.addBadText, p, getText("IGUI_RR_DeckNoRest"))
                    return
                end
                return origRest(bed, player, ...)
            end
        end
    end
end

-- reach from the ground: a thing on a deck at (x, y) through an open doorway he stands in
local function reachFromDoor(p, u, g, pose, x, y)
    local H = RR.Hold
    if not H then return false end
    local lu, lw = Int().toLocal(pose, p:getX(), p:getY())
    local side, d = H.doorwayAt(g, lu, lw)
    if not side or not io.doorOpen(u, side) then return false end
    local iu = Int().toLocal(pose, x, y)
    return math.abs(iu - (d.c or 0)) <= (d.half or 0) + H.C.DOOR_EXTRA
end

-- mayTouch(p, wo) -> may this player take this world item? A thing on a deck: only from that deck,
-- or from an open doorway of that car. Anything else: vanilla's business (true).
function C.mayTouch(p, wo)
    if not (W.enabled and p and wo) then return true end
    local x, y, z = wo:getWorldPosX(), wo:getWorldPosY(), wo:getWorldPosZ()
    local _, _, du, g, pose = io.deckAt(x, y, z)
    local _, _, mu = W.deckOf(p)
    if mu then return du ~= nil and du.id == mu.id end
    if not du then return true end
    return reachFromDoor(p, du, g, pose, x, y)
end

-- may he put it down HERE (a 3D placement): on his own deck, at its height
function C.mayPlaceAt(p, item, x, y, z)
    local _, _, u, g, pose = W.deckOf(p)
    if not (u and W.allowedItem(item)) then return false end
    return DI().isOn(g, pose, x, y, z) ~= nil
end

-- keepButton(p, c, inside) -> does the loot panel keep this container's button?
--   inside: a bag lying on his car's floor (never the floor: the hold is the car's floor)
--   outside: everything vanilla shows except a bag on a deck he cannot reach
function C.keepButton(p, c, inside)
    local t = nil
    pcall(function() t = c:getType() end)
    if inside then
        -- (owner, 2026-10-03) the hold IS the car's floor in the loot panel: no floor button on a deck
        if t == "floor" then return false end
    elseif t == "floor" then
        return true
    end
    local it = nil
    pcall(function() it = c:getContainingItem() end)
    local wo = nil
    if it then pcall(function() wo = it:getWorldItem() end) end
    if not wo then return not inside end
    return C.mayTouch(p, wo) and (not inside or W.deckOf(p) ~= nil)
end

-- the floor container, as vanilla filled it: only what this player may touch
local function onRefresh(page, stage)
    if not (W.enabled and page and page.onCharacter == false) then return end
    if blocked() then return end
    local p = getSpecificPlayer(page.player or 0)
    if not p then return end
    if stage == "beforeFloor" then
        local fc = ISInventoryPage.GetFloorContainer(page.player or 0)
        local items = fc and fc:getItems()
        if not items then return end
        for k = items:size() - 1, 0, -1 do
            local it = items:get(k)
            local wo = it and it:getWorldItem()
            -- mayTouch: from a deck only that car's floor (the ground under it is out of reach),
            -- from the ground a thing on a deck only through an open doorway
            if wo and not C.mayTouch(p, wo) then items:remove(it) end   -- remove(Object): never an index
        end
    end
end

-- the lift (both modes) -----------------------------------------------------------------------------
local liftAt, settleAt = 0, 0
local sqScratch, liftPose = {}, {}
function C.lift(p)
    if not (W.enabled and p) then return end
    local px, py = p:getX(), p:getY()
    local r2 = C.LIFT_R * C.LIFT_R
    eachCar(function(rec, i, u, g)
        if not standing(rec) then return false end
        local pose = carPose(u, liftPose)
        if not pose then return false end
        local dx, dy = pose.x - px, pose.y - py
        if dx * dx + dy * dy > r2 then return false end
        local want = DI().liftPx(g)
        for _, t in ipairs(DI().squares(g, pose, sqScratch)) do
            local sq = io.square(t.x, t.y, t.z)
            if sq and W.squareHasBed(sq) then
                local objs = sq:getObjects()
                for k = 0, objs:size() - 1 do
                    local o = objs:get(k)
                    if W.tagOf(o) == u.id then
                        local cur = 0
                        pcall(function() cur = o:getRenderYOffset() end)
                        if math.abs((cur or 0) - want) > 0.5 then
                            pcall(function() o:setRenderYOffset(want) end)
                            C.lifted = C.lifted + 1
                        end
                    end
                end
            end
        end
        return false
    end)
end

-- the tick --------------------------------------------------------------------------------------------
local tickPose = {}     -- reused every tick (v1.0.1: no allocation per tick); watch copies what it keeps
function C.tick()
    -- no car near any player (RR_Near, 2026-11-04): no deck to watch or lift onto. A square with a
    -- deck thing on it still waiting to be settled keeps the tick running (an orphan goes down after
    -- ORPHAN_WAIT_MS whether or not its car is near). No next() in Kahlua.
    local N = RR.Near
    if N and N.idle() then
        local pending = false
        if W and W.pending then for _ in pairs(W.pending) do pending = true; break end end
        if not pending then return end
    end
    if blocked() or not (DI() and Int() and W) then return end
    local p = getPlayer()
    local now = nowMs()
    -- woken when his car moves off (both modes: in multiplayer another man may be driving)
    if p then
        local asleep = false
        pcall(function() asleep = p:isAsleep() == true end)
        local Cl = RR.CarInteriorClient
        if asleep and Cl and Cl.cur then
            local rec = findUnit(Cl.cur.id)
            if rec and not standing(rec) then pcall(function() p:forceAwake() end) end
        end
    end
    if now - liftAt >= C.LIFT_EVERY * 1000 then
        liftAt = now
        C.lift(p)
    end
    if mp() then return end
    -- singleplayer: the sweep, the tick a car moves off (no closure per tick -- v1.0.1)
    if RR.Body and RR.Body.records then
        RR.Body.records(recs)
        for _, rec in ipairs(recs) do
            local units = rec.units
            if units then
                for i = 1, #units do
                    local u = units[i]
                    if isCar(rec, i) and deckKind(u) then
                        W.watch(rec, i, u, standing(rec), carPose(u, tickPose))
                    end
                end
            end
        end
    end
    if now - settleAt >= C.SETTLE_EVERY * 1000 then
        settleAt = now
        W.settle()
        W.prune(10000)
    end
end

-- the server's word (multiplayer): `deckswept { car, x, y, z, n, held, spilled, over }`
local function onServerCommand(module, name, args)
    if module ~= "RailroaderMP" or name ~= "deckswept" or not args then return end
    C.tell(tonumber(args.x) or 0, tonumber(args.y) or 0, tonumber(args.z) or 0, args)
end

function C.report()
    local s = W.stats
    print("[Railroader] deck items (things on a car's floor): enabled=" .. tostring(W.enabled)
          .. "  mode=" .. (mp() and "connected client (the server sweeps)" or "singleplayer"))
    print(string.format("  put down %d (drops) + %d bag(s) placed, refused %d; sweeps %d: hold %d, door %d, over %d, bags %d",
        s.drops, s.placed, s.refused, s.sweeps, s.held, s.spilled, s.over, s.bags))
    print(string.format("  no hold to be had %d, put on the track %d, orphans into a hold %d; lifted here %d, heard %d",
        s.noHold, s.lowered, s.orphans, C.lifted, C.heard))
    local p = getPlayer()
    local _, _, u, g, pose = p and W.deckOf(p)
    if not u then
        print("  you are not on the floor of a standing car")
        return
    end
    local list = W.collect(g, pose, u.id, {})
    print(string.format("  on the floor of car %s: %d thing(s) (deck at z %.3f, lift %.0f px)", tostring(u.id), #list,
        Int().deckZ(g, pose), DI().liftPx(g)))
    for _, e in ipairs(list) do
        local name = "?"
        pcall(function() name = e.kind == "item" and e.item:getFullType() or (e.itemType or "?") .. (e.primary and "" or " (part)") end)
        print(string.format("    %-4s %-40s u=%6.2f w=%5.2f", e.kind, name, e.lu or 0, e.lw or 0))
    end
end

W.io = io
Events.OnGameStart.Add(function()
    W.install()
    installClient()
end)
Events.OnTick.Add(C.tick)
Events.OnRefreshInventoryWindowContainers.Add(onRefresh)
local function onLoadSquare(sq) if not mp() and not blocked() then W.onLoadSquare(sq) end end
if RR and RR.EventGate then RR.EventGate.onSquare("DeckItems", onLoadSquare)
elseif Events.LoadGridsquare then Events.LoadGridsquare.Add(onLoadSquare) end
Events.OnServerCommand.Add(onServerCommand)

print("[Railroader] RR_DeckItemsClient.lua: loaded OK (things on a car's floor: SP sweep, lift, loot, sleep)")

return C
