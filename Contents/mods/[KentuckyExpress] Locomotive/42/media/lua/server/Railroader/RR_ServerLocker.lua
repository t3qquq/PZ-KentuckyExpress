--***********************************************************************
-- Railroader / RR_ServerLocker  -- the cab container under server authority (merge step M5).
--
-- The rules are the same pure ones singleplayer uses (shared/Railroader/RR_Locker: capacity,
-- what it refuses, and Locker.plan's refusal to duplicate itself). What is different is WHO
-- owns the object, and ONE rule that had to change because the engine leaves no choice.
--
-- ==== A CONTAINER THAT MOVES CANNOT BE USED IN MULTIPLAYER ====
--
-- This is not caution, it is the wire format. In B42 an item transfer is a server-authoritative
-- TRANSACTION: the client does not move the item itself (ISInventoryTransferAction:501 --
-- `if not isClient() then self:transferItem(item) end`), it calls createItemTransaction and
-- waits for ItemTransactionPacket to come back. Both containers travel in that packet as a
-- `ContainerID` (zombie/network/fields/ContainerID.java), and for a container on a world
-- object that is:
--
--     containerType = ObjectContainer,  x, y, z,  index = square.getObjects().indexOf(o),
--                                                 containerIndex = o.getContainerIndex(c)
--
-- resolved on the SERVER, at the moment the packet is parsed, by ContainerID.findObject()
-- (:365-395) -- `currentCell.getGridSquare(x, y, z)` and then that index. The address is a
-- SQUARE. A container that crosses six tiles a second is addressed by a coordinate that is
-- already stale when the request lands, and the object sitting at that index is somebody
-- else's, or nothing. That is the classic duplication surface, and no amount of care on our
-- side closes it: we do not own the protocol.
--
-- ==== WHAT WE DO INSTEAD (owner's decision, 2026-08-15) ====
--
--     rolling -- the locker stands still and the button is not offered
--     standing -- it follows the cab, and it is the singleplayer locker again
--
-- The two never overlap in time, which is the same shape Task 2.L gave the parked wall and
-- for the same reason: the expensive, replicated act is paid on a STATE CHANGE and never per
-- tick. Concretely: the object is created and moved only while |v| <= STOPPED_SPEED and she
-- has been still for SETTLE, and RR_LockerAccess withholds the Cab button on every client
-- while she rolls -- so no transaction can be in flight at the moment an address changes.
--
-- SINGLEPLAYER IS NOT TOUCHED. There the locker follows every tile crossing as it always has
-- (RR_CabLocker), because there is no protocol between the panel and the container -- the
-- transfer is a function call. The rulesets diverge here deliberately, exactly as the car on
-- the crossing does (MULTIPLAYER_ORIGIN §9): the engine forbids the better version in
-- multiplayer, and a divergence we can explain beats a mechanic that eats people's tools.
--
-- ==== WHY THE SERVER HAS TO OWN THE OBJECT ====
--
-- A client cannot put a persistent object into the world: nothing it adds to a square is
-- written to the chunk (the server saves chunks) and nothing it adds is seen by anyone else.
-- So the server builds it, and replication is vanilla's:
--   * IsoObject.transmitCompleteItemToClients() (:4568) -> PacketType.AddItemToMap to every
--     relevant connection;
--   * IsoGridSquare.transmitRemoveItemFromSquareOnClients(o) (:6363) -> GameServer
--     .RemoveItemFromMap, for the half of a move that takes it off the old square.
-- Both are server-only by their own first line, which is why they are called from here and
-- from nowhere in client/.
--
-- HIDING IS THE CLIENT'S JOB and it is not done here: `doRender` is not serialized and alpha
-- is per-frame scratch (Task 2.L's finding), so neither survives a trip down the wire.
-- RR_CabLocker hides whatever it finds on its own screen.
--***********************************************************************

if isClient() or not isServer() then return end

require("Railroader/RR_Locker")
require("Railroader/RR_Body")
require("Railroader/RR_Consist")   -- RR_Consist.head: she is found by kind, wherever she stands (4a)
require("Railroader/RR_Training")
require("Railroader/RR_Manual")

local Locker = RR.Locker

-- The same three modData flags RR_Licence writes in singleplayer, on purpose: a world
-- must not be handed a second manual because it was carried from one mode to the other.
local SEED_FLAG    = "rrJournalSeeded"    -- her cab has been stocked
local PENDING_FLAG = "rrJournalPending"   -- ...and this one is owed it

local ServerLocker = {}
ServerLocker.enabled = true
ServerLocker.SETTLE  = 1.0        -- s at rest before the locker is allowed to move
-- (AV) THE LEASH. The locker used to stand where she last stopped, full stop -- and the
-- first journey longer than the loaded window stranded it for ever: `Locker.plan` will not
-- build a second one while the remembered square is unloaded ("unverifiable => never
-- create", the rule that stops us duplicating a live locker), and that square never loads
-- again unless somebody walks to it. Measured 2026-08-29: the locker at (12178,7392) and
-- the locomotive about two thousand tiles away, the cab with no container at all.
-- So it now follows her at a distance, moving only when it has drifted past LEASH -- far
-- enough that a move costs a packet pair every few seconds instead of six a second, close
-- enough that its chunk is never the one that unloads (the loaded window is about +-52).
ServerLocker.LEASH    = 30        -- tiles: max drift of the object from the cab
ServerLocker.HOLD_MAX = 1.0       -- s: longest we wait for the seated clients to stand clear
ServerLocker.V_PARK  = 0.05       -- m/s: RR_ServerTrain's STOPPED_SPEED, the same judgement
-- ...and how often to look once she HAS settled. Without it a parked locomotive re-scanned
-- its square and re-applied the container's capacity, explored flag and accept function
-- sixty times a second for as long as it stood there -- the upkeep is real (none of those
-- four fields is written by ItemContainer.save) but it is not a per-frame quantity, which
-- is the distinction RR_CabClimate had to learn the expensive way in the other direction.
ServerLocker.MIN_INTERVAL = 0.5

-- Same sprite and same modData tag as singleplayer, deliberately: a world could be carried
-- between the two modes, and `rrcab` is written into the save as a raw string
-- (ItemContainer.save:2424) so the container type may never be renamed at all.
local BOX_SPRITE = "industry_railroad_05_54"
local TAG        = "rrCabBox"

--------------------------------------------------------------------------
-- cabTile(e): the driver's seat square. RR_CabClimate owns this arithmetic on the client
-- and its Z is FLOORED rather than rounded -- a square's level is the truncation of a
-- character's z, so rounding puts the object one level up for any pose above z=0.5. That
-- file is in client/ and cannot be reached from here, so the two lines are repeated with
-- the reason attached rather than the reason being lost.
--------------------------------------------------------------------------
-- The HEAD unit's pose, which is what RR_ServerTrain.applyPose stamps (`u.pose`) and what
-- pinSeats reads for the same reason: there is no `e.lastPose` on this side of the mod --
-- that field is the singleplayer client's. The cab belongs to the locomotive -- and since
-- step 4a (a singleplayer save with cars at her NOSE is adopted whole) she is not always unit 1:
-- the list is in route order, so she is found by kind, through RR_Consist.head.
local function headPose(e)
    local u = e and e.units and RR.Consist.head(e.units)
    return u and u.pose or nil
end

local function cabTile(e)
    local pose = headPose(e)
    if not pose then return nil end
    local size = 0.7
    if e.animal then pcall(function() size = e.animal:getAnimalSize() end) end
    if not (RR.Body and RR.Body.seatWorld) then return nil end
    local x, y, z = RR.Body.seatWorld(pose, size)
    if not x then return nil end
    return { x = math.floor(x), y = math.floor(y), z = math.floor(z) }
end

local function squareAt(t)
    if not t then return nil end
    local sq
    pcall(function() sq = getCell():getGridSquare(t.x, t.y, t.z) end)
    return sq
end

--------------------------------------------------------------------------
-- findOn(sq): our locker on this square, by the modData tag -- never by a cached handle.
-- After a chunk unload and re-stream the object is a NEW Java object and the handle is a
-- corpse pointing at a discarded square; re-adding it would put two lockers in the world.
-- IsoObject.save writes modData (bit 4, `this.table.save`) so the tag survives.
--------------------------------------------------------------------------
local function findOn(sq)
    if not sq then return nil end
    local found
    pcall(function()
        local objs = sq:getObjects()
        if not objs then return end
        for i = 0, objs:size() - 1 do
            local o = objs:get(i)
            local md
            pcall(function() md = o and o:getModData() end)
            if md and md[TAG] == true then found = o; return end
        end
    end)
    return found
end

--------------------------------------------------------------------------
-- dress(o, sq): everything about the container that ItemContainer.save does NOT write --
-- it writes type, explored, items, hasBeenLooted and capacity and nothing else, so the
-- accept function is dropped on every reload and has to be re-applied.
--------------------------------------------------------------------------
local function dress(o, sq)
    local c
    pcall(function() c = o:getContainer() end)
    if not c then return false end
    pcall(function()
        c:setCapacity(Locker.C.CAPACITY)
        c:setExplored(true)                                  -- keep ItemPicker's loot roll out
        c:setAcceptItemFunction("RR.ServerLocker.acceptItem")
        if sq then c:setSourceGrid(sq) end
    end)
    return true
end

--------------------------------------------------------------------------
-- acceptItem: the engine's per-item veto (ItemContainer.isItemAllowed:291-300). Must return
-- exactly true. Classification needs the engine; the rule is RR_Locker's.
--
-- Registered under RR.ServerLocker rather than RR.CabLocker because dotted names are resolved
-- against the Lua state that OWNS the container (LuaManager:1403) -- here, the server's.
--------------------------------------------------------------------------
function ServerLocker.acceptItem(cont, item)
    local moveable = false
    pcall(function() moveable = instanceof(item, "Moveable") == true end)
    return Locker.accepts({ moveable = moveable }) == true
end

--------------------------------------------------------------------------
-- build(sq) / move(o, from, to): the two acts that change the world, each followed by the
-- replication vanilla gives us. THREE-ARGUMENT IsoObject.new, never two: the two-argument
-- form leaves spriteName nil and B42's Java world-context-menu pass throws on it the moment
-- anybody carries a shovel (hard rule 1; full story in RR_SwitchPlace's header).
--------------------------------------------------------------------------
local function build(sq)
    local o, c
    local ok, err = pcall(function()
        o = IsoObject.new(sq, BOX_SPRITE, BOX_SPRITE)
        c = ItemContainer.new(Locker.C.TYPE, sq, o)
        o:setContainer(c)
        o:getModData()[TAG] = true
        sq:AddTileObject(o)
    end)
    if not (ok and o and c) then
        print("[Railroader] cab locker: FAILED to build -- " .. tostring(err))
        return nil
    end
    dress(o, sq)
    pcall(function() o:transmitCompleteItemToClients() end)
    return o
end

local function move(o, fromSq, toSq)
    -- never a pooled handle: it would carry somebody's floor under the cab (RR_WorldObj)
    if not RR.WorldObj.alive(fromSq, o) then return false end
    local ok = pcall(function()
        -- Take it off the clients' copy of the OLD square first, while the server's own
        -- object still stands there: RemoveItemFromMap addresses the object through its
        -- current square, so removing it locally first would send an address nobody can
        -- resolve. (The same "which square does the engine think it is on" question the
        -- ContainerID note at the top is about, one layer down.)
        if fromSq then
            pcall(function() fromSq:transmitRemoveItemFromSquareOnClients(o) end)
            fromSq:RemoveTileObject(o)
        end
        o:setSquare(toSq)
        local c = o:getContainer()
        if c then c:setSourceGrid(toSq) end
        toSq:AddTileObject(o)
    end)
    if not ok then return false end
    dress(o, toSq)
    pcall(function() o:transmitCompleteItemToClients() end)
    return true
end

--------------------------------------------------------------------------
-- onSpawn(e, x, y, z): give a train record its locker state. Coordinates come from the
-- locomotive's own modData on a re-adopt and are nil for a fresh spawn.
--------------------------------------------------------------------------
function ServerLocker.onSpawn(e, x, y, z)
    if not (ServerLocker.enabled and e) then return end
    e.box    = (x and y and z) and { x = x, y = y, z = z } or nil
    e.boxObj = nil
    e.boxStill = 0
end

--------------------------------------------------------------------------
-- update(e, dt): the reconcile. Runs only while she is STANDING (see the header) -- so the
-- AddTileObject / RecalcAllWithNeighbours and the two packets are paid once per stop rather
-- than six times a second, and no address can go stale under a transfer in flight.
--------------------------------------------------------------------------
--------------------------------------------------------------------------
-- (AV) THE LEASH, AND WHY IT NEEDS A HANDOVER.
--
-- Moving a world container in multiplayer is not a position change, it is an ADDRESS
-- change. An item transfer is a server-authoritative transaction
-- (ISInventoryTransferAction:501 -- `if not isClient() then self:transferItem(item) end`)
-- and both containers travel in the packet as a `ContainerID`, which for a container on a
-- world object is `x, y, z` plus `square.getObjects().indexOf(o)`, resolved on the SERVER
-- at the moment the packet is PARSED (ContainerID.findObject:365-395). Move the object
-- between the send and the parse and that address points at somebody else's object, or at
-- nothing. That is the duplication surface M5 refused to open, and it is still refused:
-- what follows does not make the move safe by being rare, it makes it safe by ensuring
-- there is no transaction in flight when it happens.
--
--   1. HOLD  -- the train is flagged `lockerHold`, which goes out on the wire (`lb`). Every
--              client seated in that cab stops accepting new transfers to or from this
--              container (RR_LockerAccess wraps ISInventoryTransferAction:isValid -- the
--              choke point, not the buttons: taking the BUTTON away would empty the panel
--              and the empty-list catch would hand him the FLOOR, which is defect (AS)).
--   2. ACK   -- each of them answers `lockerack` once its own action queue holds no
--              transfer touching that container. Only a seated player can see it at all
--              (SEATED_ONLY), so when they have all answered, nothing is in flight.
--   3. MOVE  -- and the hold is released in the same tick.
--
-- `HOLD_MAX` bounds the wait, because a client can be gone, wedged or on an older build
-- that never answers: the alternative to a bounded wait is a locker that strands anyway,
-- which is the defect we came to fix. A move at the timeout is exactly as safe as the
-- pre-(AV) behaviour was at a stop.
--------------------------------------------------------------------------
function ServerLocker.releaseHold(e)
    if not e then return end
    e.lockerHold, e.lockerHoldT, e.lockerAck = nil, nil, nil
end

-- Called from RR_ServerTrain when a client answers the hold.
function ServerLocker.ack(e, onlineId)
    if not (e and e.lockerHold and onlineId) then return end
    e.lockerAck = e.lockerAck or {}
    e.lockerAck[onlineId] = true
end

-- Who must answer: everyone sitting in that cab, driver included. Nobody else can see
-- the container, so nobody else can have a transfer for it.
local function seatedIds(e)
    local ids = {}
    if e.driver then ids[#ids + 1] = e.driver end
    for onlineId in pairs(e.passengers or {}) do ids[#ids + 1] = onlineId end
    return ids
end

local function allAcked(e)
    local ids = seatedIds(e)
    if #ids == 0 then return true end               -- nobody aboard: nothing to wait for
    local ack = e.lockerAck or {}
    for _, id in ipairs(ids) do if not ack[id] then return false end end
    return true
end

local function leash(e, dt)
    if not ServerLocker.enabled then return end
    if (ServerLocker.LEASH or 0) <= 0 then return end
    local cab = cabTile(e)
    if not (cab and e.box) then return end
    local dx, dy = e.box.x - cab.x, e.box.y - cab.y
    local drift  = math.sqrt(dx * dx + dy * dy)

    if not e.lockerHold then
        if drift <= ServerLocker.LEASH then return end
        -- Only start a hold we can finish: both ends have to be reachable NOW.
        if not (squareAt(e.box) and squareAt(cab)) then return end
        e.lockerHold, e.lockerHoldT, e.lockerAck = true, 0, {}
        return
    end

    e.lockerHoldT = (e.lockerHoldT or 0) + (dt or 0)
    local timedOut = e.lockerHoldT >= (ServerLocker.HOLD_MAX or 1.0)
    if not (allAcked(e) or timedOut) then return end

    local curSq, cabSq = squareAt(e.box), squareAt(cab)
    local obj = findOn(curSq)
    if obj and curSq and cabSq then
        if move(obj, curSq, cabSq) then
            e.box = { x = cab.x, y = cab.y, z = cab.z }
            e.boxObj = obj
            print(string.format("[Railroader] cab locker leashed to (%d,%d,%d) for loco %s"
                  .. " -- drifted %.1f tiles, held %.2fs%s.",
                  cab.x, cab.y, cab.z, tostring(e.id), drift, e.lockerHoldT,
                  timedOut and " (TIMED OUT -- a seated client never answered)" or ""))
        end
    end
    ServerLocker.releaseHold(e)
end

function ServerLocker.update(e, dt)
    if not (ServerLocker.enabled and e) then return end

    local v = math.abs((e.drive and e.drive.v) or 0)
    if v > ServerLocker.V_PARK then
        e.boxStill = 0
        e.boxAcc   = ServerLocker.MIN_INTERVAL   -- armed, so the first stop reconciles at once
        leash(e, dt)                             -- (AV): keep it inside the loaded window
        return
    end
    -- Standing: nothing is being dragged, so any hold from the leash is over.
    ServerLocker.releaseHold(e)
    e.boxStill = (e.boxStill or 0) + (dt or 0)
    if e.boxStill < ServerLocker.SETTLE then return end
    -- Settled. Reconcile on the slow timer from here, and arrange it so that the FIRST
    -- reconcile after settling happens immediately: boxAcc is left at MIN_INTERVAL while
    -- she rolls, so crossing SETTLE fires at once and the locker is waiting for the driver
    -- rather than half a second behind him.
    e.boxAcc = (e.boxAcc or ServerLocker.MIN_INTERVAL) + (dt or 0)
    if e.boxAcc < ServerLocker.MIN_INTERVAL then return end
    e.boxAcc = 0

    local cab   = cabTile(e)
    local cabSq = squareAt(cab)
    local curSq = squareAt(e.box)
    local obj   = findOn(curSq)
    e.boxObj    = obj

    local action = Locker.plan({
        cur       = e.box,
        curLoaded = curSq ~= nil,
        found     = obj ~= nil,
        cab       = cab,
        cabLoaded = cabSq ~= nil,
    })

    if action == "idle" or action == "wait" then return end
    if action == "keep" then dress(obj, curSq); return end

    if action == "move" then
        if move(obj, curSq, cabSq) then
            e.box = { x = cab.x, y = cab.y, z = cab.z }
            print(string.format("[Railroader] cab locker moved to (%d,%d,%d) for loco %s.",
                  cab.x, cab.y, cab.z, tostring(e.id)))
        end
        return
    end

    if action == "create" then
        local o = build(cabSq)
        if o then
            e.boxObj = o
            e.box    = { x = cab.x, y = cab.y, z = cab.z }
            local nm
            pcall(function() nm = o:getObjectName() end)
            print(string.format("[Railroader] cab locker placed at (%d,%d,%d), capacity %d, class '%s'.",
                  cab.x, cab.y, cab.z, Locker.C.CAPACITY, tostring(nm)))
            if ServerLocker.onCreated then pcall(ServerLocker.onCreated, e, o) end
        end
    end
end

--------------------------------------------------------------------------
-- SHE IS FOUND WITH HER OWN OPERATING MANUAL ABOARD (Task 2.I, ported to the server in M5).
--
-- The journal in the cab is not loot, it is the first-contact loop: walk to her, climb in,
-- open the locker, read it, drive away. Without it a survivor who did not take the
-- Railroader profession has to hunt one out of `RailYardTools` at weight 1.5 before he can
-- move the only locomotive on the server -- and the base manual, the other book, does not
-- spawn in the world at all yet (Training.C.CONSIST_BOOK_IN_WORLD).
--
-- The flags and the "once ever" guarantee are RR_Licence's, unchanged and deliberately
-- sharing its modData keys: armed at the genuine spawn (and once for a locomotive that
-- predates the locker), stamped the moment the item is placed, so a player who reads the
-- manual and then drops, sells or burns it is never handed a fresh copy.
--
-- THE ENGINEER'S NOTEBOOK IS SEEDED HERE TOO, and the question M5 left open is answered:
-- ALWAYS LEAVE ONE (owner, 2026-09-01). The three options recorded there were always / never /
-- one per player on first boarding, and the argument that settles it is what the notebook IS:
-- not a reward and not flavour, but THE MOD'S INSTRUCTIONS -- which key starts her, what the
-- six dials read, what a switch does. Singleplayer withholds it from a Railroader only because
-- he is carrying his own; "was the finder a Railroader" has no answer on a server, and the
-- cost of guessing wrong in each direction is not symmetric. Guess ALWAYS and a Railroader
-- finds a spare copy of a book he already owns. Guess NEVER -- which is what 2.0 shipped --
-- and every player who is not a Railroader has no instructions anywhere in the game.
--
-- IT IS WRITTEN IN THE SERVER'S LANGUAGE, for everyone. The pages are baked text, not string
-- keys, so a Russian player on an English server reads English. That is a real cost and it is
-- accepted: the alternative on the table was no notebook at all. Fixing it properly means
-- writing the book per reader, which is a mechanic and not a seed.
--------------------------------------------------------------------------
function ServerLocker.arm(e, legacy)
    local T = RR.Training
    if not (T and T.C.SEED_IN_CAB) then return false end
    if legacy and not T.C.SEED_LEGACY then return false end
    if not (e and e.animal) then return false end
    local armed = false
    pcall(function()
        local md = e.animal:getModData()
        if not md then return end                      -- cannot promise "once": refuse
        if md[SEED_FLAG] or md[PENDING_FLAG] then return end
        md[PENDING_FLAG] = true
        armed = true
    end)
    return armed
end

local function seed(e, o)
    local T = RR.Training
    if not (T and T.C.SEED_IN_CAB) then return end
    if not (e and e.animal and o) then return end
    local md
    pcall(function() md = e.animal:getModData() end)
    if not md then return end                          -- no "once ever" guarantee: refuse
    if md[SEED_FLAG] or not md[PENDING_FLAG] then return end

    local item = T.journalFor(e.model or T.DEFAULT_MODEL)
    if not item then return end
    local added = false
    pcall(function() added = o:getContainer():AddItem(item) ~= nil end)

    -- ...and the notebook beside it. WHAT goes in it is RR_Manual.pageTexts, the same
    -- list the client writes into a Railroader's own copy -- one definition, so the page
    -- order, the optional-page dropping and the \n unescaping cannot drift between the
    -- two. Failing to write a page is reported and not fatal: a notebook with nine pages
    -- out of ten is worth more than none.
    local book, pagesIn = nil, 0
    pcall(function() book = o:getContainer():AddItem(RR.Manual.ITEM_TYPE) end)
    if book then
        local function lookup(key)
            local s = key
            pcall(function() s = getText(key) end)
            return s
        end
        for i, p in ipairs(RR.Manual.pageTexts(lookup)) do
            if pcall(function() book:addPage(i, p.text) end) then
                pagesIn = pagesIn + 1
            else
                print("[Railroader] cab notebook: could not write page " .. i .. " (" .. p.id .. ")")
            end
        end
        pcall(function() book:getModData().rrNotebook = pagesIn end)
    end
    md[PENDING_FLAG] = nil
    md[SEED_FLAG]    = true
    pcall(function() e.animal:transmitModData() end)
    -- The container's new contents have to reach the clients: AddItem happened after the
    -- object was announced, and AddItemToMap carries the container with it.
    pcall(function() o:transmitCompleteItemToClients() end)
    print("[Railroader] cab locker: " .. (added and ("seeded " .. item)
          or ("could NOT seed " .. tostring(item)))
          .. (book and (" + notebook, " .. pagesIn .. " pages") or " + NO notebook") .. ".")
end

ServerLocker.onCreated = seed

--------------------------------------------------------------------------
-- containerOf(e): this locomotive's locker container, or nil. The cached handle first, the
-- square re-scanned if it is missing -- a chunk reload between reconciles must not make the
-- server briefly unable to name a container it owns.
--------------------------------------------------------------------------
function ServerLocker.containerOf(e)
    if not e then return nil end
    local c
    pcall(function() c = e.boxObj and e.boxObj:getContainer() end)
    if c then return c end
    local o = findOn(squareAt(e.box))
    if o then e.boxObj = o end
    pcall(function() c = o and o:getContainer() end)
    return c
end

--------------------------------------------------------------------------
-- Server console: where does this server think each locker is, and is it really there?
--   RR.ServerLocker.report()
--------------------------------------------------------------------------
function ServerLocker.report()
    local list = (RR.ServerTrain and RR.ServerTrain.active) or {}
    print(string.format("[Railroader] cab locker: capacity %d  type '%s'  settle %.1fs  park %.2f m/s",
          Locker.C.CAPACITY, Locker.C.TYPE, ServerLocker.SETTLE, ServerLocker.V_PARK))
    if #list == 0 then print("  (no locomotive on this server)") end
    for _, e in ipairs(list) do
        local sq = squareAt(e.box)
        local o  = findOn(sq)
        local n, w = -1, -1
        pcall(function()
            local c = o and o:getContainer()
            if c then n = c:getItems():size(); w = c:getCapacityWeight() end
        end)
        print(string.format("  loco %s: box=%s  square=%s  object=%s  %d item(s), %.1f/%d used  v=%.2f still=%.1fs",
              tostring(e.id),
              e.box and string.format("(%d,%d,%d)", e.box.x, e.box.y, e.box.z) or "none",
              sq and "loaded" or "not loaded",
              o and "present" or "MISSING",
              n, w, Locker.C.CAPACITY,
              math.abs((e.drive and e.drive.v) or 0), e.boxStill or 0))
    end
end

RR = RR or {}
if not (RR and RR.WorldObj) then require("Railroader/RR_WorldObj") end   -- stale-handle-safe removal
RR.ServerLocker = ServerLocker
print("[Railroader] RR_ServerLocker.lua: loaded OK -- the cab container, server side.")

return ServerLocker
