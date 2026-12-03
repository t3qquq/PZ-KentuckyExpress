--***********************************************************************
-- Railroader / RR_ServerCabooseSpawn -- THE WORLD'S CABOOSES APPEAR ON A SERVER (Task 3.F phase 10d,
-- 2026-10-16). The server's binding of RR_CabooseSpawnWork: the same plan, appearance, seed, filling and
-- tail as singleplayer (client/RR_CabooseSpawnClient), only the hands are the server's.
--   * every player online counts for "a player came near" and for the old-save openness distances;
--   * the caboose is stood by RR_ServerTrain.spawnStanding (makeCut: tags, row, the `cut` packet) and its
--     state -- the K&L number, frame, an open door -- written with RR_Consist.writeUnit and re-sent
--     (ServerTrain.cutChanged; the number crosses the wire as the car's `n`, RR_Consist.wireState);
--   * the battery is the car animal's rrCbCharge / rrCbAt -- RR_ServerCaboose reads them on its first pass;
--   * the cabinets, fridge, stove and tank are RR_ServerCaboose's (containerFor / addWater), the floor is
--     the hold (RR_ServerHold.bagFor); every item made is told to the clients (sendAddItemToContainer),
--     AFTER it is aged -- ItemStats carries no food age, so an item aged after its add reaches them fresh;
--   * a tail site couples by ServerTrain.joinCuts;
--   * ZOMBIES (owner, 2026-10-16): on the GROUND at the feet of the end stairs, not on the floor -- a
--     zombie's height crosses the wire as a whole level (ZombiePacket.realZ, a byte), so a server cannot
--     stand one 0.46 up; at a stair's foot phase 8 takes it up the steps when a player comes.
--     addZombiesInOutfit on a server is vanilla's own (CreateHorde2Command:142).
-- server/ is loaded in singleplayer too: RR_ServerTrain's own guard, word for word.
--
--   /rrdump carries a `caboose spawn (10d)` line (RR.ServerCabooseSpawn.dumpLines)
--***********************************************************************

if isClient() or not isServer() then return end

require("Railroader/RR_CabooseSpawnWork")
RR = RR or {}
local W = RR.CabooseSpawnWork
local SS = {}
RR.ServerCabooseSpawn = SS

SS.EJECT_PAD = 0.3       -- RR_Collider.EJECT_PAD's number (a client file): the hull clamp's ring

local function players()
    local out = {}
    pcall(function()
        local list = getOnlinePlayers()
        for k = 0, (list and list:size() or 0) - 1 do
            local p = list:get(k)
            if p and not p:isDead() then out[#out + 1] = p end
        end
    end)
    return out
end

local function ST() return RR.ServerTrain end

local function spawnZombies(c, u, n)
    local made = 0
    for _, s in ipairs(W.stairSpots(c, u, n, SS.EJECT_PAD)) do
        pcall(function()
            local list = addZombiesInOutfit(math.floor(s.x), math.floor(s.y), s.z, 1, nil, 50)
            local z = list and list:size() > 0 and list:get(0)
            if z then
                -- the engine drops it somewhere in the square (VirtualZombieManager:631); the spot is exact
                z:setX(s.x); z:setY(s.y)
                pcall(function() z:setLastX(s.x); z:setLastY(s.y) end)
                made = made + 1
            end
        end)
    end
    return made
end

local io = {
    blocked = function() return false end,
    players = players,
    spawnStanding = function(spec)
        local S = ST()
        if not (S and S.spawnStanding) then return nil, "RR_ServerTrain not loaded" end
        return S.spawnStanding(spec, "a caboose appeared (phase 10d)")
    end,
    saved = function(c, u)
        if u.animal and RR.Consist and RR.Consist.writeUnit then
            pcall(function() RR.Consist.writeUnit(u.animal:getModData(), u) end)
        end
        local S = ST()
        if S and S.cutChanged and c.isCut then S.cutChanged(c) end
    end,
    containerFor = function(u, part)
        local SC = RR.ServerCaboose
        return SC and SC.containerFor and SC.containerFor(u, W.LOCKER[part] or "stove") or nil
    end,
    addWater = function(u, litres)
        local SC = RR.ServerCaboose
        return SC and SC.addWater and SC.addWater(u, litres) == true or false
    end,
    holdContainers = function(rec, i, u)
        local SH = RR.ServerHold
        return SH and SH.bagFor and SH.bagFor(rec, i, u) or nil
    end,
    addItem = function(cont, item, dress)
        local it = nil
        pcall(function() it = cont:AddItem(item) end)
        if it then
            if dress then dress(it) end                  -- aged BEFORE the add packet (it carries the age)
            pcall(function() sendAddItemToContainer(cont, it) end)
        end
        return it
    end,
    join = function(a, b)
        local S = ST()
        return S and S.joinCuts and (S.joinCuts(a, b)) or nil
    end,
    cuts = function() local S = ST(); return S and S.cuts or {} end,
    zombies = spawnZombies,
}
W.bind(io, "server")

function SS.dumpLines(out)
    out = out or {}
    for _, l in ipairs(W.reportLines({})) do out[#out + 1] = l end
    return out
end

Events.OnTick.Add(W.tick)
print("[Railroader] RR_ServerCabooseSpawn.lua: loaded OK (phase 10d -- the cabooses appear on this server)")
return SS
