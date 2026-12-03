--***********************************************************************
-- Railroader / RR_ServerShelter  -- the dedicated server's half of keeping people dry and warm
-- (Task 3.F phase 7, and the loco cab's heat in multiplayer -- owner's point 5, 2026-10-13)
--
-- In multiplayer the SERVER computes every player's body: BodyDamage.Update returns at once on a
-- connected client (BodyDamage.java:2120), so the thermoregulator and the wetness run here. Two jobs:
--
-- 1. THE CABOOSE: this process's bindings of RR_Shelter -- the wetness port (RR_Wetness) and the
--    cabin's heat sources (RR_HeatPin) for every player the deck latch puts on a caboose.
--    where() reads ServerTrain.decks: riding, his pinned point (u, w) from the last standing tick
--    (5c-2); standing, his own position in the car's drawn frame. The stove (phase 9d) is
--    RR_ServerCaboose.stoveHeat: a moving cabin with the stove burning is warmed by it.
--
-- 2. THE LOCO CAB (Task 1.P), A DEFECT FOUND BY THE PHASE-7 SPIKE. RR_CabClimate places the cab's
--    heat source on the CLIENT, and RR_MPClient's comment over its call reasons that "the moodles a
--    player sees are computed from his own BodyDamage on his own client". Half true: the WINDCHILL
--    moodle is (Moodle.java:521); the body temperature is not -- it is this process's, and a heat
--    source is an in-memory list on one process's cell, never sent. So since the netcode shipped, a
--    driver on a dedicated server had the wind moodle taken away and his body cooled as outdoors. Here
--    the server keeps its own copy of the cab's cooling water (RR_Cab.tick off the engine it simulates,
--    from the outside air on the first frame -- it is not persisted) and puts RR_Cab's cab temperature
--    on the squares of every body seated in a cab, driver and passengers. A parked hot locomotive
--    warming a bystander is NOT done here (singleplayer's Cab.wants without a rider): named, not built.
--
-- Loaded only on a dedicated server: server/ is loaded in singleplayer too, so RR_ServerTrain's own
-- guard. Ticked from OnTick, after the engine's update. Knobs (live): RR.ServerShelter.CAB_HEAT.
-- Instrument: /rrdump's shelter lines.
--***********************************************************************

if isClient() or not isServer() then return end

require("Railroader/RR_Shelter")
require("Railroader/RR_Cab")
require("Railroader/RR_HeatPin")

local Sh  = RR.Shelter
local Cab = RR.Cab

local SS = {}
RR.ServerShelter = SS
SS.CAB_HEAT = true
SS.pins = RR.HeatPin.pinSet("loco cab (server)")
SS.stats = { cabWants = 0, lastCabC = nil, lastWaterC = nil }

local function ST() return RR.ServerTrain end

local whereScratch = {}
local function where(p)
    local T = ST()
    if not (T and T.onDeck and T.deckUnit) then return nil end
    local d = T.onDeck(p)
    if not d then return nil end
    local r, i, u = T.deckUnit(d)
    local Int = RR.CarInterior
    local g = u and Int and Int.geom(u.kind)
    if not (g and Int.isEnd(g)) then return nil end
    if d.riding then return g, d.u or 0, d.w or 0, u.id, u.kind end
    local pose = RR.CarDoor.drawnPose(RR.Body.trainPose(r, i), u.f == true)
    if not pose then return nil end
    local lu, lw = Int.toLocal(pose, p:getX(), p:getY())
    return g, lu, lw, u.id, u.kind
end

local function players(out)
    local list = getOnlinePlayers()
    if not list then return 0 end
    local n = 0
    for i = 0, list:size() - 1 do
        n = n + 1
        out[n] = list:get(i)
    end
    return n
end

Sh.bindWhere(where)
Sh.bindPlayers(players)
-- 9d: the stove -- lit, fuel and the DRAWN stove's point from the server's caboose half (the record owns
-- the fire on the move, the object at a stop); resolved at call time (files load alphabetically)
local function stove(id)
    local SC = RR.ServerCaboose
    if not (SC and SC.stoveHeat) then return nil end
    return SC.stoveHeat(id)
end
Sh.bindStove(stove)

-- the loco cab ---------------------------------------------------------------------------------
local tickedFrame = {}
local function cabHeat(dt, frame)
    local T = ST()
    if not (SS.CAB_HEAT and T and T.aboardOf) then return end
    local list = getOnlinePlayers()
    if not list then return end
    local amb = getClimateManager():getTemperature()
    local set = SS.pins
    for i = 0, list:size() - 1 do
        local p = list:get(i)
        local e = T.aboardOf(p)
        if e then
            if not e._srvCab then e._srvCab = Cab.newState(amb) end
            if tickedFrame[e] ~= frame then
                tickedFrame[e] = frame
                Cab.tick(e._srvCab, dt, { running = (e.engine and e.engine.running) == true, ambientC = amb })
            end
            local cabC = Cab.cabTempC(e._srvCab.waterC, amb)
            local n = RR.HeatPin.tilesOf(p, set.W)
            if n > 0 then set:want(p, Cab.heatSourceTemp(cabC, amb), n) end
            SS.stats.cabWants = SS.stats.cabWants + 1
            SS.stats.lastCabC, SS.stats.lastWaterC = cabC, e._srvCab.waterC
        end
    end
    for e in pairs(tickedFrame) do if tickedFrame[e] ~= frame then tickedFrame[e] = nil end end
end

local frameNo = 0
-- a dedicated server does not fast-forward, so the cab's water runs on real seconds (RR_Cab's dtGame)
local function realDt() return getGameTime():getRealworldSecondsSinceLastUpdate() end
local function onTick()
    frameNo = frameNo + 1
    pcall(Sh.frame)
    local okD, dt = pcall(realDt)
    if not okD or type(dt) ~= "number" then dt = 0 end
    SS.pins:beginFrame()
    local ok, err = pcall(cabHeat, dt, frameNo)
    if not ok and not SS._said then SS._said = true; print("[Railroader] RR_ServerShelter: cab heat threw -- " .. tostring(err)) end
    SS.pins:endFrame()
end
Events.OnTick.Add(onTick)

function SS.dumpLines(out)
    Sh.reportLines(out)
    out[#out + 1] = string.format("  loco cab heat on the server: CAB_HEAT=%s, %d wants; last cab %s C, water %s C",
        tostring(SS.CAB_HEAT), SS.stats.cabWants,
        SS.stats.lastCabC and string.format("%.1f", SS.stats.lastCabC) or "-",
        SS.stats.lastWaterC and string.format("%.1f", SS.stats.lastWaterC) or "-")
    out[#out + 1] = "  " .. SS.pins:line()
    return out
end

print("[Railroader] RR_ServerShelter loaded (caboose dry + warm on the move; the loco cab's heat on the server's body)")
