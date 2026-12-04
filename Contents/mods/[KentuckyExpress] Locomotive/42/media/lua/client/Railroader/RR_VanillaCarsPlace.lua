--***********************************************************************
-- Railroader / RR_VanillaCarsPlace -- THE MAP'S VANILLA BOXCARS BECOME OURS: the SINGLEPLAYER binding.
--
-- The work itself is shared/RR_VanillaCarsWork.lua (ROLLING_STOCK_DESIGN Part XI, and since step 5e,
-- 2026-09-28, one definition for both modes). This file binds it for singleplayer: the one player,
-- RR_Cuts' spawnStanding / join / active list, RR_CarHold's containers, and nothing to tell anybody.
-- A connected client, a co-op host's client and a server do nothing here; a dedicated server binds
-- the same work in server/RR_ServerVanillaCars.lua.
--
--   RR.VanillaCarsPlace.report()        every unit: done / skipped / waiting, and why
--   RR.VanillaCarsPlace.convertNow(id)  -debug only: convert that unit now (the checks still apply)
--   RR.VanillaCarsPlace.enabled         live knob (false = convert nothing)
--***********************************************************************

require("Railroader/RR_VanillaCarsWork")

RR = RR or {}
local VP = RR.VanillaCarsPlace

-- singleplayer only: not a connected client, not a co-op host, not a server
local function blocked()
    if RR.MPClient then return true end
    if RR.MP and RR.MP.blocked and RR.MP.blocked() then return true end
    local mp = false
    pcall(function() mp = isClient() or isServer() end)
    return mp == true
end

local one = {}
local function noop() end

VP.io = {
    blocked = blocked,
    players = function()
        one[1] = getPlayer()
        if not one[1] then return {} end
        return one
    end,
    fillPlayer = function() return getPlayer() end,
    spawnStanding = function(spec) return RR.Cuts.spawnStanding(spec) end,
    join = function(front, back) return RR.Cuts.join(front, back) end,
    -- the new car made at a train's end goes INTO the train (trainSlot): the merge the coupling
    -- on contact does (RR_Cuts.merge), the same length limit, no speed change and no halo
    coupleInto = function(e, c, atNose)
        local C = RR.Coupling
        if not (e and e.units and c and c.units and RR.Cuts and RR.Cuts.merge) then return nil, "no train" end
        local pr = C.projectCut(e, c)
        if not pr.on then return nil, "the new car is not on the train's track" end
        local reversed = (pr.hiFirst ~= true)
        local hh = (RR.Cars and RR.Cars.headHalfCoupler) and RR.Cars.headHalfCoupler(e) or 0
        local added0, why0 = C.mergeAt(e.units, c.units, reversed, hh, nil, atNose and true or false)
        if not added0 then return nil, why0 end
        if not C.withinReach(C.joinAt(e.units, added0, atNose and true or false), C.MAX_REACH) then
            return nil, "the train would be longer than the length limit"
        end
        local added, why = RR.Cuts.merge(e, c, reversed, atNose and true or false)
        if not added then return nil, why end
        if RR.Cars.update then RR.Cars.update(e, 0) end
        return e
    end,
    cuts = function() return (RR.Cuts and RR.Cuts.active) or {} end,
    holdContainers = function(cu)
        return (RR.CarHold and RR.CarHold.containers and RR.CarHold.containers(cu)) or nil
    end,
    addItem = function(c, it) c:AddItem(it) end,
    tellAdd = noop,
    doorOpened = noop,
    changed = noop,
}

--------------------------------------------------------------------------
-- A CONNECTED CLIENT'S HEAL (owner, on the testbed 2026-10-16). The server clears a vanilla car's tiles
-- with transmitRemoveItemFromSquare, which reaches a client as an object INDEX (RemoveItemFromSquarePacket);
-- where this client's list on that square is shorter the engine drops it ("index is invalid", logged only
-- under -debug) and the wall stays on this screen alone -- a relog brought the square back clean. Why the
-- lists differed is not established. The server now sends `vcclear` { s = {x, y, ...} } after each
-- clearing; HEAL_DELAY_MS later -- so every index removal sent before it has been applied, and none can
-- land on a list we have shortened -- every vanilla car tile (the server's own rule, VP.removableOn) still
-- on those squares, z 0 and 1, is removed HERE only. The server holds none of them; nothing is sent back.
--   RR.VanillaCarsPlace.healReport()        what was healed
--------------------------------------------------------------------------
VP.HEAL = true
VP.HEAL_DELAY_MS = 3000
VP.healQueue = {}
VP.healStats = { batches = 0, squares = 0, healed = 0, unloaded = 0 }

local function healNow(x, y)
    local n = 0
    for z = 0, 1 do
        local sq = nil
        pcall(function() sq = getCell():getGridSquare(x, y, z) end)
        if not sq then
            if z == 0 then VP.healStats.unloaded = VP.healStats.unloaded + 1 end
        elseif VP.removableOn then
            -- RUN 5: never the square's FLOOR. A car's floor tile is one of the removable sprites, and
            -- on a client where the server's swap to the ground did not land the heal took the only
            -- floor the square had -- a black hole on the rails (Valley Station, owner 2026-10-24).
            local floor = nil
            pcall(function() floor = sq:getFloor() end)
            for _, o in ipairs(VP.removableOn(sq)) do
                if o == floor then
                    VP.healStats.floorKept = (VP.healStats.floorKept or 0) + 1
                elseif pcall(function() sq:RemoveTileObject(o) end) then n = n + 1 end
            end
            if n > 0 then pcall(function() sq:RecalcAllWithNeighbours(true) end) end
        end
    end
    return n
end

function VP.healTick()
    if #VP.healQueue == 0 then return end
    local now = getTimestampMs()
    for k = #VP.healQueue, 1, -1 do
        local b = VP.healQueue[k]
        if now >= b.at then
            table.remove(VP.healQueue, k)
            local n, where = 0, nil
            for i = 1, #b.s - 1, 2 do
                local h = healNow(b.s[i], b.s[i + 1])
                VP.healStats.squares = VP.healStats.squares + 1
                if h > 0 then n = n + h; where = where or (b.s[i] .. "," .. b.s[i + 1]) end
            end
            VP.healStats.batches = VP.healStats.batches + 1
            if n > 0 then
                VP.healStats.healed = VP.healStats.healed + n
                print(string.format("[Railroader] vanilla cars: healed %d stale tile(s) the server had already removed "
                    .. "(first at %s) -- its removal by index did not land on this client", n, where))
            end
        end
    end
end

function VP.onServerCommand(module, command, args)
    if module ~= "RailroaderMP" or command ~= "vcclear" or not VP.HEAL then return end
    if type(args) ~= "table" or type(args.s) ~= "table" then return end
    VP.healQueue[#VP.healQueue + 1] = { at = getTimestampMs() + VP.HEAL_DELAY_MS, s = args.s }
end

function VP.healReport()
    local h = VP.healStats
    print(string.format("[Railroader] vanilla cars heal: enabled=%s batches %d over %d square(s), stale tiles healed %d, "
        .. "squares not loaded here %d, queued %d, floors kept %d", tostring(VP.HEAL), h.batches, h.squares, h.healed, h.unloaded,
        #VP.healQueue, h.floorKept or 0))
end

if Events and Events.OnServerCommand then Events.OnServerCommand.Add(VP.onServerCommand) end
if Events and Events.OnTick then Events.OnTick.Add(VP.healTick) end

if Events and Events.OnTick then Events.OnTick.Add(VP.onTick) end
if RR and RR.EventGate then RR.EventGate.onSquare("VanillaCars", VP.onLoadSquare) else if Events and Events.LoadGridsquare then Events.LoadGridsquare.Add(VP.onLoadSquare) end end
print("[Railroader] RR_VanillaCarsPlace.lua: loaded OK (the vanilla-boxcar replacement, bound for singleplayer)")

return VP
