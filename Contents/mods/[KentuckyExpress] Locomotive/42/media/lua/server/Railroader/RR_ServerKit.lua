--***********************************************************************
-- Railroader / RR_ServerKit  -- the ENGINE ADAPTER that leaves the re-railing kit in a
-- railroad building. Which buildings, what is in a kit and how it is dealt out are pure
-- decisions in shared/Railroader/RR_Sites.lua; this file only looks at the world.
--
-- IT LIVES IN server/ AND THAT IS THE WHOLE POINT OF THE REWRITE. The old seed was
-- `RR_Depot.tryKit` -> `RR.RerailWork.seedDepot`, two CLIENT files, and it opened on
-- `if isClient() then return end` -- so **on a dedicated server the guaranteed kit was
-- never placed at all** (owner found it during the slice-2 acceptance run on 2026-09-05
-- and had to spawn the tools from the server console). `media/lua/server/` is loaded in
-- SINGLEPLAYER as well as on a server, which is exactly the two processes that own a
-- world, so one file covers both and there is no second copy of the rule to drift --
-- the failure this project has paid for twice (`RR_Crush` against `RR_ServerCollision`,
-- and `tractionMult` in MP defect (W)).
--
-- WHO RUNS IT: `not isClient()` -- singleplayer and the dedicated server. A connected
-- client returns (it has no authority over the world's containers, and every client
-- doing this would stock the same shelf N times). The co-op host returns too, because
-- `isClient()` is true in his process; that is unchanged from the old behaviour and is
-- the same limitation `RR_Depot.trySpawn` has.
--
-- WHY AN APPROACH POLL AND NOT A ONE-SHOT AT WORLD CREATION: only a LOADED square can be
-- written to. The plan is rolled once and written down immediately; each building is
-- stocked the first time somebody stands in it. A world where nobody ever visits Valley
-- Station simply carries the debt for ever, which is the honest state -- a kit in a
-- building nobody has entered is not different from a kit nobody has found.
--
-- ONCE PER BUILDING, FOR EVER. `rrKitDone` is stamped after the attempt, so a shelf the
-- player has emptied is never topped up. That is the cab journal's rule
-- (RR_Licence.armCabSeed) and the reason it exists: a container reconciled on every load
-- restocks what the player has taken.
--
-- Console: RR.ServerKit.report()  --  what was rolled, what is owed, how far away it is.
--***********************************************************************

if isClient() then return end          -- see WHO RUNS IT above

print("[Railroader] RR_ServerKit.lua: loading...")

require("Railroader/RR_Sites")

local Sites = RR and RR.Sites
local Kit = {}

Kit.enabled       = true               -- knob: false = loot only, no guaranteed kit
Kit.POLL_TICKS    = 60                 -- ~1 s; the check is a distance compare
Kit.MAX_CONTAINERS = 6                 -- how many things the kit is dealt across
Kit._placed       = {}                 -- id -> true, this session (log-once bookkeeping)

--------------------------------------------------------------------------
-- world() -> the global ModData table, or nil.
--------------------------------------------------------------------------
local function world()
    local wd
    pcall(function() wd = ModData.getOrCreate("RR_World") end)
    return wd
end

--------------------------------------------------------------------------
-- players() -> array of player objects, in BOTH processes.
--
-- `getOnlinePlayers()` is the server's list; in singleplayer it is not the call vanilla
-- makes, so `getPlayer()` is the fallback. Both are probed rather than branched on
-- `isServer()`, because the answer is the same shape and a wrong branch here is a
-- mechanic that silently never fires in one of the two modes -- which is the defect this
-- file was written to fix.
--------------------------------------------------------------------------
local function players()
    local out = {}
    local list
    pcall(function() list = getOnlinePlayers() end)
    if list and list.size then
        for i = 0, list:size() - 1 do
            local p = list:get(i)
            if p then out[#out + 1] = p end
        end
    end
    if #out == 0 then
        local p
        pcall(function() p = getPlayer() end)
        if p then out[#out + 1] = p end
    end
    return out
end

--------------------------------------------------------------------------
-- plan() -> array of building ids, rolling and writing it the first time it is asked.
--
-- ROLLED ONCE AND WRITTEN DOWN. A plan re-rolled per load is not a guarantee, it is a
-- prize that moves while the player walks to it -- and a player who visited Valley
-- Station and found nothing, because that load had rolled Louisville, has met a mechanic
-- that lies. The roll is three `ZombRandFloat` draws through the pure `Sites.rollKits`.
--------------------------------------------------------------------------
function Kit.plan()
    local wd = world()
    if not wd then return {} end
    local have = Sites.decode(wd[Sites.MD_PLAN])
    if #have > 0 then return have end
    -- THE DRAW IS PROBED ONCE, LOUDLY, BEFORE IT IS TRUSTED. A `pcall` that swallows a
    -- missing engine call would hand `rollKits` three zeroes, and three zeroes is not an
    -- error -- it is the FIRST building of each site, in every world, for ever, which is
    -- indistinguishable from the feature working. That is this project's own recurring
    -- defect (an instrument reading zero because its machinery never ran), so it says so.
    local okRand, probe = pcall(function() return ZombRandFloat(0, 1) end)
    if not okRand or type(probe) ~= "number" then
        print("[Railroader] kit: ZombRandFloat is not answering -- the buildings are NOT "
              .. "being rolled, every world would get the same two. Placing the first of "
              .. "each site instead.")
    end
    local ids = Sites.rollKits(function()
        local r = 0
        pcall(function() r = ZombRandFloat(0, 1) end)
        return r
    end)
    wd[Sites.MD_PLAN] = Sites.encode(ids)
    print("[Railroader] kit: this world's re-railing kits are at "
          .. (wd[Sites.MD_PLAN] ~= "" and wd[Sites.MD_PLAN] or "(nowhere -- no buildings)"))
    return ids
end

--------------------------------------------------------------------------
-- markDone(id): the building is finished, whatever landed in it.
--
-- STAMPED AFTER THE ATTEMPT AND NOT AFTER A SUCCESS. A partial placement that re-ran
-- would top the building up on every visit, which is the restock this flag exists to
-- prevent; the count goes in the log instead, so a short kit is answerable from
-- console.txt rather than from a save file.
--------------------------------------------------------------------------
local function markDone(id)
    local wd = world()
    if not wd then return end
    local done = Sites.decode(wd[Sites.MD_DONE])
    done[#done + 1] = id
    wd[Sites.MD_DONE] = Sites.encode(done)
end

--------------------------------------------------------------------------
-- containersIn(b) -> array of ItemContainers, EMPTIEST FIRST, and how many squares were
-- actually reachable.
--
-- WHICH SQUARE HOLDS A SHELF IS NOT AUTHORED, DELIBERATELY -- baking tile coordinates is
-- the same losing game as matching rooms by sprite, one level down. We walk the room and
-- ask the world.
--
-- EMPTIEST FIRST because the loot roll DOES respect a container's raw capacity
-- (ItemPickerJava:706 -> hasRoomFor(nil, w)) and a world container's default is 50
-- (ItemContainer:86): a rerailing frog is 30 units, so a shelf already full of vanilla
-- tools is a shelf our biggest item cannot be seen in. Note the trait multiplier is NOT
-- in play anywhere here -- `getEffectiveCapacity` only scales when a CHARACTER is
-- passed, and neither vanilla's spawner nor `AddItem` passes one, so a Disorganized
-- survivor gets exactly the same world as everybody else.
--------------------------------------------------------------------------
local function containersIn(b)
    local found, reached, walked = {}, 0, 0
    for _, r in ipairs(b.rects or {}) do
        for x = r[1], r[3] do
            for y = r[2], r[4] do
                if walked >= Sites.SCAN_MAX then break end
                walked = walked + 1
                local sq
                pcall(function() sq = getCell():getGridSquare(x, y, 0) end)
                if sq then
                    reached = reached + 1
                    local objs
                    pcall(function() objs = sq:getObjects() end)
                    if objs and objs.size then
                        for i = 0, objs:size() - 1 do
                            local o = objs:get(i)
                            local c
                            if o then pcall(function() c = o:getContainer() end) end
                            if c then
                                local w = 0
                                pcall(function() w = c:getCapacityWeight() or 0 end)
                                found[#found + 1] = { c = c, w = w }
                            end
                        end
                    end
                end
            end
        end
    end
    table.sort(found, function(p, q) return p.w < q.w end)
    local out = {}
    for i = 1, math.min(#found, Kit.MAX_CONTAINERS) do out[i] = found[i].c end
    return out, reached, walked
end

--------------------------------------------------------------------------
-- stock(b) -> placed, where  ("containers" | "floor" | nil)
--
-- Returns nil when the building is NOT REACHABLE YET -- no square of it is loaded --
-- which is a retry and not a failure. Anything else is an attempt and gets stamped.
--------------------------------------------------------------------------
function Kit.stock(b)
    local conts, reached = containersIn(b)
    if reached == 0 then return nil end          -- chunk not streamed in: try again later

    local items = Sites.kitItems()
    local placed = 0

    -- THE SERVER CHANGING A CONTAINER IS NOT THE SAME AS ANYBODY BEING TOLD (owner, in
    -- game 2026-09-05: he searched the whole yard and found ONE frog, while the log said
    -- twelve of twelve had been placed -- and both were true).
    --
    -- A client builds its copy of a world container when the chunk streams in, and after
    -- that only a packet changes it. `ItemContainer.AddItem` is a pure server-side write:
    -- vanilla never adds to a container from Lua without a transmit beside it
    -- (ISBuildUtil, ISBarbedWire, ISHutch...). And the timing here makes it certain rather
    -- than likely: the placement is TRIGGERED by a player standing within APPROACH, so his
    -- chunks are loaded BY DEFINITION -- the containers he can already see are exactly the
    -- ones that will not update. What he does see is the part of the building whose chunks
    -- streamed in AFTER the write, which is why the kit came back partial and not empty.
    --
    -- `sendAddItemToContainer` is the matching call and it is self-gating: LuaManager:12307
    -- wraps it in `if (GameServer.server)`, so in singleplayer it costs a function call and
    -- does nothing. It takes the ITEM, so the return of AddItem is what we send -- and that
    -- return is also the honest test of whether the add happened at all, which `pcall`
    -- alone is not.
    --
    -- The FLOOR fallback below needs none of this: IsoGridSquare.AddWorldInventoryItem
    -- ends in `if (GameServer.server && !synchSpawn) obj.transmitCompleteItemToClients()`
    -- (:6440), i.e. the engine transmits that one for us. Two placements, two different
    -- answers, and the difference is not guessable -- it is read.
    if #conts > 0 then
        local counts = Sites.spread(#items, #conts)
        local k = 1
        for ci = 1, #conts do
            for _ = 1, counts[ci] do
                local ft = items[k]; k = k + 1
                local it
                if ft and pcall(function() it = conts[ci]:AddItem(ft) end) and it then
                    placed = placed + 1
                    pcall(function() sendAddItemToContainer(conts[ci], it) end)
                end
            end
        end
        return placed, "containers", #conts
    end

    -- NOTHING TO OPEN. A 4x8 shed may hold no container at all, and a kit that failed to
    -- exist because the room was bare would be indistinguishable from the feature being
    -- broken. The floor of the room is the fallback -- it is what the old depot seed did
    -- for every kit, and it cannot fail for want of an object we do not own.
    local cx, cy = Sites.centre(b)
    local sq
    pcall(function() sq = getCell():getGridSquare(math.floor(cx), math.floor(cy), 0) end)
    if not sq then return nil end
    for _, ft in ipairs(items) do
        if pcall(function()
                sq:AddWorldInventoryItem(ft, ZombRandFloat(0.1, 0.9), ZombRandFloat(0.1, 0.9), 0)
            end) then
            placed = placed + 1
        end
    end
    return placed, "floor", 0
end

--------------------------------------------------------------------------
-- tick: for every building still owed, if anybody is standing in it, stock it.
--------------------------------------------------------------------------
local ticks = 0

function Kit.poll()
    if not (Kit.enabled and Sites) then return end
    local wd = world()
    if not wd then return end
    local owed = Sites.owed(wd[Sites.MD_PLAN] or Sites.encode(Kit.plan()), wd[Sites.MD_DONE])
    if #owed == 0 then return end
    local ps = players()
    if #ps == 0 then return end
    for _, id in ipairs(owed) do
        local b = Sites.byId(id)
        if b then
            for _, p in ipairs(ps) do
                local px, py
                pcall(function() px, py = p:getX(), p:getY() end)
                if px and Sites.inRange(b, px, py) then
                    local placed, where, nc = Kit.stock(b)
                    if placed ~= nil then
                        markDone(id)
                        Kit._placed[id] = true
                        print("[Railroader] kit: left a re-railing kit at " .. id .. " -- "
                              .. placed .. " item(s) in "
                              .. (where == "containers" and (nc .. " container(s)")
                                                         or "on the floor")
                              .. ".")
                    end
                    break
                end
            end
        end
    end
end

local function onTick()
    ticks = ticks + 1
    if ticks < Kit.POLL_TICKS then return end
    ticks = 0
    pcall(Kit.poll)
end
Events.OnTick.Add(RR.Prof and RR.Prof.wrap("ServerKit.onTick", onTick) or onTick)

--------------------------------------------------------------------------
-- report(): what this world rolled, what it still owes, and how far the nearest player
-- is from each debt. Reads the SAVE, not our bookkeeping -- the bug class here is the
-- two disagreeing.
--------------------------------------------------------------------------
function Kit.report()
    print("---- Railroader re-railing kits ----")
    if not Sites then print("  RR_Sites is not loaded -- no kit will ever be placed."); return end
    local wd = world()
    local planStr = wd and wd[Sites.MD_PLAN] or ""
    local doneStr = wd and wd[Sites.MD_DONE] or ""
    print("  enabled=" .. tostring(Kit.enabled)
          .. "  plan=" .. (planStr ~= "" and planStr or "(not rolled yet)")
          .. "  done=" .. (doneStr ~= "" and doneStr or "(none)"))
    local ps = players()
    for _, id in ipairs(Sites.owed(planStr, doneStr)) do
        local b = Sites.byId(id)
        local cx, cy = Sites.centre(b)
        local best = nil
        for _, p in ipairs(ps) do
            local px, py
            pcall(function() px, py = p:getX(), p:getY() end)
            if px then
                local d = math.sqrt((px - cx) ^ 2 + (py - cy) ^ 2)
                if not best or d < best then best = d end
            end
        end
        print(string.format("  OWED %-18s at (%d,%d)  nearest player %s tiles  (needs <= %d)",
                            id, cx, cy,
                            best and string.format("%.0f", best) or "none online",
                            Sites.APPROACH))
    end
    if planStr ~= "" and #Sites.owed(planStr, doneStr) == 0 then
        print("  every kit in this world's plan has been placed.")
    end
end

RR = RR or {}
RR.ServerKit = Kit
print("[Railroader] RR_ServerKit.lua: loaded OK  console: RR.ServerKit.report()")

return Kit
