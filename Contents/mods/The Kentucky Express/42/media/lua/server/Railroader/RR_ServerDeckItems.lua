--***********************************************************************
-- Railroader / RR_ServerDeckItems -- THINGS ON A CAR'S FLOOR, the dedicated server's half (owner,
-- 2026-10-03, decision 4: singleplayer and the server at once; docs/ROLLING_STOCK_DESIGN.md part XIV).
--
-- The server owns the items of the world and the hold (RR_ServerHold), so the sweep is HERE: every
-- tick a car with a hold stops standing, what lies on its floor goes into the hold (RR_DeckItemsWork,
-- the same code singleplayer runs). Each item put in a section is told to the clients
-- (sendAddItemToContainer), each world item and bag taken off the floor goes by
-- transmitRemoveItemFromSquare (vanilla's own server-safe removal), and every client is sent
-- `deckswept { car, x, y, z, n, held, spilled, over }` for the sound and the halo.
-- The vanilla wrappers run here too: a man's drop arrives as a transaction and is executed on this
-- server (TransactionProcessor -> ISTransferAction:transferItem -> GetDropItemOffset), and a bag is
-- placed by the server's ISMoveablesAction. "Is he on a deck" is RR_ServerTrain's own recognition
-- (ServerTrain.decks, by position, step 5c-1).
--   RR.ServerDeckItems.report()   (also in /rrdump's text through RR.DeckItemsWork.stats)
--***********************************************************************

if isClient() or not isServer() then return end

require "Railroader/RR_DeckItems"
require "Railroader/RR_DeckItemsWork"

RR = RR or {}
local S = {}
RR.ServerDeckItems = S

S.EVERY = 3            -- OnTicks between passes (a server frame is 10 Hz already)
S.SETTLE_EVERY = 60
S.ticks = 0

local W = RR.DeckItemsWork
local function DI() return RR.DeckItems end
local function Int() return RR.CarInterior end
local function ST() return RR.ServerTrain end

local kindCache = {}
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

local function standing(rec)
    if rec.isCut then return true end
    local v = math.abs(rec.drive and rec.drive.v or 0)
    return v < Int().C.V_STAND
end

local function poseOf(rec, i, u, out)
    return RR.CarDoor.drawnPose(RR.Body.trainPose(rec, i), u.f == true, out)
end

local function isCarIndex(rec, i)
    return i ~= RR.Train.headIndex(rec)
end

local io = {}

function io.deckOf(chr)
    local T = ST()
    if not (T and chr) then return nil end
    local d = T.onDeck and T.onDeck(chr)
    if not d or d.riding then return nil end
    local rec, i, u = T.deckUnit(d)
    if not (rec and u and standing(rec)) then return nil end
    local g = deckKind(u)
    local pose = g and poseOf(rec, i, u, {})
    if not pose then return nil end
    return rec, i, u, g, pose
end

function io.deckAt(x, y, z)
    local T = ST()
    if not T then return nil end
    local I = Int()
    for _, rec in ipairs(T.records()) do
        if standing(rec) then
            for i, u in ipairs(rec.units or {}) do
                local g = isCarIndex(rec, i) and deckKind(u)
                if g then
                    local pose = poseOf(rec, i, u, {})
                    if pose then
                        local ok
                        if z == nil then
                            local lu, lw = I.toLocal(pose, x, y)
                            ok = I.inside(g, lu, lw)
                        else
                            ok = DI().isOn(g, pose, x, y, z) ~= nil
                        end
                        if ok then return rec, i, u, g, pose end
                    end
                end
            end
        end
    end
    return nil
end

function io.findCar(id) return ST().findCar(id) end
function io.poseOf(rec, i, u) return poseOf(rec, i, u, {}) end
function io.square(x, y, z)
    local cell = getCell()
    return cell and cell:getGridSquare(x, y, z) or nil
end
function io.containers(rec, i, u)
    return RR.ServerHold and RR.ServerHold.bagFor and RR.ServerHold.bagFor(rec, i, u) or nil
end
function io.doorOpen(u, side)
    return RR.CarDoor and RR.CarDoor.passable and RR.CarDoor.passable(u, side) == true or false
end
function io.added(c, item)
    pcall(function() sendAddItemToContainer(c, item) end)
end
function io.tagged(o)
    pcall(function() o:transmitModData() end)
end
function io.told(rec, i, u, pose, s)
    pcall(function()
        sendServerCommand("RailroaderMP", "deckswept", {
            car = u.id, x = pose.x, y = pose.y, z = pose.z or 0,
            n = s.n, held = s.held, spilled = s.spilled, over = s.over })
    end)
end

S.io = io
W.io = io
W.install()

local tickPose = {}
function S.tick()
    S.ticks = S.ticks + 1
    if S.ticks % S.EVERY ~= 0 then return end
    local T = ST()
    if not (T and T.records and W.enabled) then return end
    for _, rec in ipairs(T.records()) do
        local stands = standing(rec)
        local units = rec.units
        if units then
            for i = 1, #units do
                local u = units[i]
                if isCarIndex(rec, i) and deckKind(u) then
                    W.watch(rec, i, u, stands, poseOf(rec, i, u, tickPose))
                end
            end
        end
    end
    if S.ticks % S.SETTLE_EVERY == 0 then
        W.settle()
        W.prune(20000)
    end
end

function S.dumpLine()
    local s = W.stats
    return string.format("deck items (part XIV): enabled=%s put down %d + bags %d, refused %d; sweeps %d: hold %d, door %d, over %d, bags %d; no hold %d, on the track %d, orphans %d",
        tostring(W.enabled), s.drops, s.placed, s.refused, s.sweeps, s.held, s.spilled, s.over, s.bags,
        s.noHold, s.lowered, s.orphans)
end

function S.report()
    print("[Railroader] " .. S.dumpLine())
end

Events.OnTick.Add(S.tick)
if Events.OnServerStarted then Events.OnServerStarted.Add(function() W.install() end) end
-- through the one dispatcher (RR_EventGate, 2026-11-04): the railway corridor only (a deck thing is an
-- ITEM with the tag, not a modData object of the square, so not modOnly)
if RR.EventGate and RR.EventGate.onSquare then RR.EventGate.onSquare("ServerDeckItems", function(sq) W.onLoadSquare(sq) end)
elseif Events.LoadGridsquare then Events.LoadGridsquare.Add(function(sq) W.onLoadSquare(sq) end) end

print("[Railroader] RR_ServerDeckItems.lua: loaded OK (things on a car's floor: the server's sweep)")

return S
