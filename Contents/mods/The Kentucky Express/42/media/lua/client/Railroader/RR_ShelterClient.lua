--***********************************************************************
-- Railroader / RR_ShelterClient  -- this process's bindings of RR_Shelter (Task 3.F phase 7)
--
-- Singleplayer / a co-op host's own process: the local player's wetness (BodyDamage runs here) and the
-- cabin's heat sources. A connected client: the heat sources only -- the WINDCHILL moodle is computed
-- on the client (Moodle.java:521), the body on the server (RR_ServerShelter places its own).
--   where   -> RR_CarInteriorClient.where (his point in the caboose he is on, riding or walking)
--   players -> the local player
--   stove   -> RR_CabooseFixClient.stoveHeat (singleplayer: the hidden stove; none on a client yet --
--              the stove reaches a server in phase 9)
-- Ticked from OnTick registered at OnGameStart: after the engine's update (the wetness step) and after
-- the interior's own OnTick has pinned a rider on a moving car (handlers fire in registration order).
--***********************************************************************

require("Railroader/RR_Shelter")

local Sh = RR.Shelter

local function where(p)
    local Cl = RR.CarInteriorClient
    if not (Cl and Cl.where) then return nil end
    return Cl.where(p)
end

local function players(out)
    local p = getPlayer()
    if not p then return 0 end
    out[1] = p
    return 1
end

local function stove(id)
    local C = RR.CabooseFixClient
    if not (C and C.stoveHeat) then return nil end
    return C.stoveHeat(id)
end

-- One process, one binding: a dedicated server never loads client/, and on a co-op host the server
-- file (RR_ServerShelter) stands down by RR_ServerTrain's own guard.
Sh.bindWhere(where)
Sh.bindPlayers(players)
Sh.bindStove(stove)

-- Not gated on RR_MP: a connected client is exactly where the moodle needs its source, and where()
-- answers nil wherever the interior stands down.
local function onTick() Sh.frame() end

Events.OnGameStart.Add(function()
    Events.OnTick.Add(RR.Prof and RR.Prof.wrap("Shelter.frame", onTick) or onTick)
end)

print("[Railroader] RR_ShelterClient loaded (a caboose keeps its people dry and warm on the move -- phase 7)")
