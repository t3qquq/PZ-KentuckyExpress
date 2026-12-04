--***********************************************************************
-- Railroader / RR_LockerAccess -- the cab locker is reachable ONLY from the seat.
--
-- The rule is the pure, unit-tested RR_Locker.visible. This file is the one hook
-- that applies it.
--
-- ==== WHY A UI HOOK IS THE ONLY WAY ====
--
-- The driver is pinned to the cab tile, so the locker must sit within a tile of him
-- to be reachable at all -- and vanilla's loot panel scans the 3x3 around the PLAYER
-- (ISInventoryPage.lua:1667), not around the seat. Every square in that radius is
-- open track a survivor can walk onto, so no placement reaches the seat without also
-- reaching the ground beside it. "Inside the cab" cannot be geometry. It has to be a
-- rule about who is asking.
--
-- ==== WHY REMOVING A BUTTON IS A REAL LOCK, NOT A COSMETIC ONE ====
--
-- This is the part that made the feature worth building. Vanilla's own answer to
-- "what containers are within reach" does not scan the world -- it reads the button
-- list this file edits:
--
--   ISInventoryPaneContextMenu.getContainers (:2425-2443)
--       for i,v in ipairs(getPlayerLoot(playerNum).inventoryPane.inventoryPage.backpacks)
--
-- and that function is what the inventory context menu, repairs (fixer materials),
-- evolved recipes and the hand-craft panel (ISHandCraftPanel.lua:195) all use. So
-- dropping one button closes every one of them together: from outside the cab you
-- cannot take from the locker, cook out of it, or repair out of it. (Checked on the
-- Lua side; no exhaustive sweep of Java-side scanners was done.)
--
-- ==== WHY "buttonsAdded" AND NOT A WRAP ====
--
-- OnRefreshInventoryWindowContainers is a real registered event
-- (LuaEventManager.java:621) and fires at four stages inside refreshBackpacks.
-- "buttonsAdded" (:1801) is after every button exists and BEFORE anything that
-- depends on them: the selected-container search (:1803), the fallbacks at
-- :1835-1845, the highlight pass and the scroll height (:1902). All of those
-- re-derive from self.backpacks, so a removal here is simply not seen -- and if the
-- removed container happened to be the selected one, `found` stays false and vanilla
-- falls back to self.backpacks[1] by itself. No vanilla method is overridden.
--
-- The list cannot be emptied by us: the loot branch always appends Floor (:1797) and
-- the character branch always adds the player's own inventory, so
-- self.backpacks[#self.backpacks]:getBottom() at :1902 stays safe.
--
-- No RR_MP guard: on a connected client the mod never spawns a loco, so there is no
-- locker and no container of our type for this to find. It is inert rather than
-- gated, like RR_JournalJoypadFix.
--
-- NOT VERIFIED IN-GAME (written 2026-08-08).
--***********************************************************************

print("[Railroader] RR_LockerAccess.lua: loading...")
require("Railroader/RR_Locker")

local Locker = RR and RR.Locker

local Access = {}
Access.enabled = true
Access.FREEZE_WHILE_SEATED = true   -- stop the loot panel rebuilding itself under a moving driver

-- Rebuild counter (see the note above tickFreeze). Declared here because onRefresh --
-- which does the counting -- is defined below and a later local would be invisible to it.
local rebuilds, ticks = 0, 0

--------------------------------------------------------------------------
-- seatedContainer(): the locker of the cab the player is sitting in, or nil when he
-- is not driving anything. Everything else our type owns is then hidden.
--
-- A DERAILED loco is not a special case (owner, 2026-08-08): you climb into the cab
-- of a wreck the same way, and RR.Ride.current says so the same way.
--------------------------------------------------------------------------
local function seatedContainer()
    local rec = RR.Ride and RR.Ride.current
    if not rec then return nil end
    if not (RR.CabLocker and RR.CabLocker.containerOf) then return nil end
    return RR.CabLocker.containerOf(rec)
end

--------------------------------------------------------------------------
-- parkedOnly(): does this build refuse the cab container while she is rolling?
--
-- AUTO -- on with the netcode, off in solo -- and it is an engine limit rather than a
-- taste, so it is not a divergence anybody chose to like: in multiplayer an item transfer
-- is a server-side transaction that addresses a container by SQUARE plus its index in
-- that square's object list, resolved on the server when the packet lands
-- (zombie/network/fields/ContainerID.java). A container crossing six tiles a second is
-- addressed by a coordinate that is already wrong. So the server only ever MOVES it while
-- she stands (RR_ServerLocker), and this is the other half of that bargain: while she
-- rolls the button is not offered, so no transfer can be in flight when an address
-- changes. Singleplayer keeps exactly what it has -- there the transfer is a function
-- call and there is no address to go stale (owner's decision, 2026-08-15).
--
-- Same tri-state shape as RR_Sound.rangeOn: nil = auto, true/false to A/B it live.
--------------------------------------------------------------------------
Access.PARKED_ONLY = nil          -- nil = auto (multiplayer only); true/false to force it

function Access.parkedOnly()
    if Access.PARKED_ONLY ~= nil then return Access.PARKED_ONLY == true end
    return RR.MPClient ~= nil
end

--------------------------------------------------------------------------
-- rolling(): is the cab this player is sitting in in motion? Read off the record's own
-- drive state, which on a client is the locally predicted one -- the same number the HUD
-- needle shows him, so the button goes away exactly when he can see why.
--------------------------------------------------------------------------
Access.V_PARK = 0.05              -- m/s: RR_ServerTrain's STOPPED_SPEED, the same judgement

local function rolling()
    local rec = RR.Ride and RR.Ride.current
    if not rec then return false end
    return math.abs((rec.drive and rec.drive.v) or 0) > Access.V_PARK
end

--------------------------------------------------------------------------
-- isOurType(cont): our locker, identified by CONTAINER TYPE rather than by a cached
-- object handle. The handle can be a corpse from a chunk that has been unloaded and
-- streamed back (see RR_CabLocker's header); the type survives the round trip
-- because ItemContainer.save (:2424) writes it.
--------------------------------------------------------------------------
local function isOurType(cont)
    local t
    pcall(function() t = cont and cont:getType() end)
    return t == Locker.C.TYPE
end

--------------------------------------------------------------------------
-- onRefresh(page, stage): drop the buttons the rule says this player may not use.
--------------------------------------------------------------------------
local function isFloor(cont)
    local t
    pcall(function() t = cont and cont:getType() end)
    return t == "floor"
end

local function onRefresh(page, stage)
    if stage ~= "buttonsAdded" then return end
    -- Counted before any early-out: this fires once per refreshBackpacks, which is
    -- exactly the thing that must stop happening while the driver is rolling.
    if page and page.onCharacter == false then rebuilds = rebuilds + 1 end
    if not (Access.enabled and Locker and page and page.backpacks) then return end

    local mine  = seatedContainer()
    local inCab = (RR.Ride and RR.Ride.current) ~= nil
    -- M5: both halves of the "only while she stands" rule are read ONCE per rebuild, not
    -- per button -- the rule is about the locomotive, not about any one container.
    local parked, moving = Access.parkedOnly(), rolling()

    -- The LOOT page only (onCharacter is an explicit boolean, ISInventoryPage:1959;
    -- true on the player's own panel, false on the loot panel). The world rule below
    -- drops everything that is not the cab, and on the character page those same
    -- buttons are the player's own inventory and worn bags -- removing them there
    -- would empty his backpack list. Our lockers never appear on that page anyway.
    local isLoot = (page.onCharacter == false)

    -- Two passes. Decide first, then remove -- because the floor rule needs to know
    -- whether anything would be LEFT, and vanilla nil-indexes self.backpacks[#...]
    -- at :1902 if the list ends up empty.
    local doomed, keep = {}, 0
    for i = 1, #page.backpacks do
        local b    = page.backpacks[i]
        local cont = b and b.inventory
        local drop = false
        if isOurType(cont) then
            -- "seated" is exact identity: sitting in one cab does not open another's
            -- locker, which is the only case two lockers could ever be in one 3x3.
            drop = not Locker.visible({ ours = true, seated = (cont ~= nil and cont == mine),
                                        parkedOnly = parked, moving = moving })
        elseif isFloor(cont) then
            drop = not Locker.floorVisible(inCab, false)
        elseif isLoot then
            -- Corpses, crates, bags on the ballast, a car on the crossing: a driver
            -- reaches none of them, exactly as in a vehicle (Locker.worldVisible).
            drop = not Locker.worldVisible(inCab)
        end
        doomed[i] = drop
        if not drop then keep = keep + 1 end
    end

    -- (AX) DECIDED HERE, APPLIED BELOW -- and the ORDER is the whole of this fix.
    --
    -- The injection used to happen after the empty-list catch, and while she rolls
    -- nothing survives the pass on its own: Cab is not in vanilla's 3x3 (the object
    -- stands where she last stopped), world and Floor are dropped by us. So `keep` was
    -- 0, the catch revived the FLOOR, and only then did the Cab button arrive -- leaving
    -- the driver looking at BOTH, which is exactly the confusion the whole (AS) work was
    -- meant to end (owner, 2026-08-29: "besides the cab container the tile's container
    -- shows up too, which misleads the user").
    --
    -- An injected button is a survivor like any other, so it is counted like one. The
    -- catch then fires only when there is genuinely nothing to show -- her old tile
    -- unloaded, no container to offer -- which is the one case where the floor really is
    -- better than a crash.
    local willInject = false
    if isLoot and inCab and mine then
        willInject = true
        for i = 1, #page.backpacks do
            if page.backpacks[i] and page.backpacks[i].inventory == mine then
                willInject = false; break
            end
        end
    end
    if willInject then keep = keep + 1 end

    -- Never hand vanilla an empty list: refreshBackpacks ends on
    -- self.backpacks[#self.backpacks]:getBottom() (:1902).
    -- Revive the FLOOR rather than abandoning the whole pass, which is what this used
    -- to do: the corpses are the thing the rule is for, and showing them again to save
    -- a button would give the bug back for as long as the locker is missing (a chunk
    -- reload, or the moment right after boarding). Vanilla always appends the floor
    -- (:1797), so there is nearly always something to revive; if there is not, bail.
    if keep == 0 then
        local revived = false
        for i = 1, #page.backpacks do
            local b = page.backpacks[i]
            if doomed[i] and isFloor(b and b.inventory) then
                doomed[i] = false
                revived = true
                break
            end
        end
        if not revived then return end
    end

    local removed = false
    -- Backwards: table.remove shifts everything after the index.
    for i = #page.backpacks, 1, -1 do
        if doomed[i] then
            local b = page.backpacks[i]
            pcall(function() page.containerButtonPanel:removeChild(b) end)
            if page.buttonPool then table.insert(page.buttonPool, b) end
            table.remove(page.backpacks, i)
            removed = true
        end
    end

    -- (AS) GIVE HIM THE CAB BUTTON EVEN WHEN THE OBJECT IS NOT IN VANILLA'S 3x3.
    --
    -- The locker stands where she last stopped and does not follow while she rolls
    -- (M5: the server owns the object and a move under an open panel would break a
    -- transfer in flight). `refreshBackpacks` only ever adds a button for a container
    -- it finds in the 3x3 around the player, so while she rolls there was no Cab
    -- button to keep -- which is how the driver ended up with the FLOOR and left his
    -- kit on the track.
    --
    -- Injecting is sound, and the reason is one line of vanilla:
    -- `ISInventoryTransferAction:isValid` asks
    -- `ISInventoryPaneContextMenu.getContainers(character):contains(destContainer)`
    -- -- MEMBERSHIP OF THIS VERY LIST, never a distance. So a container is reachable
    -- because it is on the list; putting it there is the whole of the permission.
    -- `addContainerButton` (:1465) is vanilla's own adder, used here exactly as
    -- `refreshBackpacks` uses it for a world object's container.
    --
    -- The honest limit, stated rather than hidden: if her old tile's chunk has
    -- unloaded (drive far enough and it will), the Java object is gone and there is
    -- nothing to offer. Then there is no Cab button -- which is the truth, not a bug,
    -- and the items are safe in a locker that will catch her up when she next stops
    -- near it. `Locker.plan` refuses to build a second one for exactly that reason.
    local added = false
    if willInject then
        local title = getTextOrNull("IGUI_ContainerTitle_" .. tostring(mine:getType())) or "Cab"
        added = pcall(function() page:addContainerButton(mine, nil, title, title) end)
    end

    if not (removed or added) then return end
    -- Re-lay out: addContainerButton (:1465) derives y from the index at creation
    -- time, so a hole in the middle of the list would leave a gap on screen -- and an
    -- injected button is appended after ours were pulled out, so it needs it too.
    for i, b in ipairs(page.backpacks) do
        pcall(function() b:setY(((i - 1) * page.buttonSize) - 1) end)
    end
end

--------------------------------------------------------------------------
-- (AV) WHILE THE SERVER IS ABOUT TO MOVE THE LOCKER, NO TRANSFER MAY START.
--
-- A world container's address on the wire is `x, y, z` plus its index in the square's
-- object list, resolved on the SERVER when the packet is parsed
-- (ContainerID.findObject:365-395). Move the object between the send and the parse and
-- that address points at something else. So before the leash moves it, the server raises
-- a hold (`lb` on the wire) and waits for every seated client to say it holds none.
--
-- THE GUARD IS ON THE ACTION, NOT ON THE BUTTON, and that is the whole of the design.
-- Taking the button away for the second of a hold would empty the panel, and the
-- empty-list catch below revives the FLOOR -- which is defect (AS), the one that put the
-- driver's kit on the track. The button stays; only the transfer is refused, and only
-- for our own container, and only while the hold is up.
--
-- Same shape as (AM): the interlock goes where every door meets, on the action's own
-- `isValid`, rather than on the twenty places that can open one.
--------------------------------------------------------------------------
local function heldRecord()
    local rec = RR.Ride and RR.Ride.current
    if rec and rec._lockerHold then return rec end
    return nil
end

-- transferPending(rec): does this client hold a transfer touching that cab's container?
-- Read by RR_MPClient before it answers `lockerack` -- the ack must mean "nothing of mine
-- is in flight", not merely "I have stopped starting new ones".
function Access.transferPending(rec)
    local mine = rec and RR.CabLocker and RR.CabLocker.containerOf and RR.CabLocker.containerOf(rec)
    if not mine then return false end
    local q
    pcall(function() q = ISTimedActionQueue.getTimedActionQueue(getPlayer()) end)
    if not (q and q.queue) then return false end
    for i = 1, #q.queue do
        local a = q.queue[i]
        if a and (a.srcContainer == mine or a.destContainer == mine) then return true end
    end
    return false
end

local function claimTransferGuard()
    if ISInventoryTransferAction == nil or ISInventoryTransferAction.rrHoldGuarded then return end
    local vanillaIsValid = ISInventoryTransferAction.isValid
    if type(vanillaIsValid) ~= "function" then return end
    ISInventoryTransferAction.isValid = function(self, ...)
        local rec = heldRecord()
        if rec and self and self.character == getPlayer() then
            local mine = RR.CabLocker and RR.CabLocker.containerOf and RR.CabLocker.containerOf(rec)
            if mine and (self.srcContainer == mine or self.destContainer == mine) then
                return false
            end
        end
        return vanillaIsValid(self, ...)
    end
    ISInventoryTransferAction.rrHoldGuarded = true
end
Events.OnGameStart.Add(claimTransferGuard)

Events.OnRefreshInventoryWindowContainers.Add(onRefresh)

--------------------------------------------------------------------------
-- Freezing the panel under a moving driver (owner report, 2026-08-08: "the locker's
-- item list flickers on the move, and picking several items to move is impossible
-- because the selection is gone after every flicker").
--
-- The cause is vanilla and it is not about our locker at all:
--
--   ISInventoryPage:update (:500-507)
--       if not self.onCharacter then
--           if self.lastDir ~= playerObj:getDir() then ... self:refreshBackpacks()
--           elseif self.lastSquare ~= playerObj:getCurrentSquare() then ... refreshBackpacks()
--
-- The loot panel rebuilds itself on every change of the player's SQUARE or FACING.
-- Standing in a kitchen that is free; being carried along at 20 m/s it fires about
-- six times a second, plus once per curve. Vanilla does try to carry the selection
-- across a rebuild (saveSelection :2033 -> restoreSelection :2176), but the list is
-- destroyed and rebuilt each time, which is the flicker itself.
--
-- We cannot remove that code, but we can make its test true: while the driver is
-- seated we keep lastSquare/lastDir up to date OURSELVES, every tick, before the UI
-- reads them. Our OnTick runs after IsoWorld.update and before the render (the same
-- ordering the collider clamp relies on), so vanilla never sees a difference and
-- never rebuilds. Nothing is overridden and nothing is patched.
--
-- The rebuild is then forced deliberately at the four moments it is actually needed:
-- climbing in, stepping off (otherwise the locker button would linger after the rule
-- says it should be gone), the locker object changing identity, and the panel being
-- opened (so it is not showing what was near the cab when the driver sat down).
--
-- Cost while seated: two field writes a tick. The trade is that a container coming
-- into range mid-journey is not noticed until one of those four moments -- which is
-- also what being in a car is like, and what the cab is meant to feel like.
--------------------------------------------------------------------------
local wasSeated, lastBox, wasVisible, wasRolling

local function lootPage()
    local p = getPlayer()
    if not p then return nil, nil end
    local pd
    pcall(function() pd = getPlayerData(p:getPlayerNum() or 0) end)
    return pd and pd.lootInventory or nil, p
end

local function freezePanel()
    if not (Access.enabled and Access.FREEZE_WHILE_SEATED) then return end
    -- nobody seated, and nobody was last tick (2026-11-04): nothing to freeze and no step-off to
    -- rebuild for -- the loot page lookup and its visibility read were paid every frame on the map
    if wasSeated == nil and not (RR.Ride and RR.Ride.current) then return end
    local page, p = lootPage()
    if not page then return end

    local rec = RR.Ride and RR.Ride.current
    -- rec.boxObj, not containerOf(): identity is all we need here and it costs no
    -- square scan, which matters in a per-tick path.
    local box = rec and rec.boxObj or nil
    local vis
    pcall(function() vis = page:getIsVisible() end)
    -- M5: a FIFTH moment worth a rebuild -- she started rolling, or came to a stop. The
    -- whole point of this function is that the panel does NOT rebuild while she moves, so
    -- without this the button would simply linger after the rule said it was gone (and
    -- never come back when she stopped). The state is a boolean crossing, not a per-tick
    -- read, so it costs one comparison; it is inert in singleplayer, where parkedOnly()
    -- is false and `roll` is always false with it.
    local roll = Access.parkedOnly() and rolling() or false

    if rec ~= wasSeated or box ~= lastBox or (vis == true and wasVisible ~= true)
       or roll ~= wasRolling then
        wasSeated, lastBox, wasVisible, wasRolling = rec, box, vis, roll
        pcall(function() page:refreshBackpacks() end)
        return
    end
    wasSeated, lastBox, wasVisible, wasRolling = rec, box, vis, roll

    if not rec then return end
    Access.stamp()
end

--------------------------------------------------------------------------
-- stamp(): tell the loot panel it already knows where the driver is and which way he
-- is looking. Cheap: two field writes.
--
-- IT MUST RUN LATE IN THE FRAME, AND THAT IS THE WHOLE POINT (owner, 2026-08-09: the
-- flicker was still there at speed after the first freeze).
--
-- The first version stamped from our own OnTick handler, and Lua event handlers fire
-- in REGISTRATION order -- which is file load order, alphabetical, so RR_LockerAccess
-- is registered before RR_TrainEntity. But it is RR_TrainEntity's tick that calls
-- Ride.pinRider, and pinRider calls setTargetAndCurrentDirection every frame, while
-- getDir() is getForwardIsoDirection() -- live, not cached (IsoObject:1908). So we
-- were stamping the heading from BEFORE the locomotive turned the driver and the
-- panel then read the one from AFTER: on every curve the two disagreed, every frame,
-- and vanilla rebuilt the list. Exactly the ordering bug that once produced the rider
-- camera jitter, and it has the same fix -- do it from RR_TrainEntity's tick, after
-- the pose and after pinRider, not from a handler that races it.
--
-- Still called from our own OnTick as well, for the frames where no locomotive ticks
-- (nobody seated). Stamping twice is harmless: the later one wins and it is the
-- correct one.
--------------------------------------------------------------------------
function Access.stamp()
    if not (Access.enabled and Access.FREEZE_WHILE_SEATED) then return end
    if not (RR.Ride and RR.Ride.current) then return end
    local page, p = lootPage()
    if not (page and p) then return end
    pcall(function()
        page.lastSquare = p:getCurrentSquare()
        page.lastDir    = p:getDir()
    end)
end

--------------------------------------------------------------------------
-- How often is the panel actually rebuilding? Counted rather than guessed, because
-- this defect has now been diagnosed twice from symptoms and once wrongly. onRefresh
-- above runs on every refreshBackpacks, so it is an exact count; report() prints the
-- rate over the last second. Seated and rolling it should read 0.
--------------------------------------------------------------------------
Access.rebuildRate = 0

local function tickFreeze()
    ticks = ticks + 1
    if ticks >= 60 then
        Access.rebuildRate, rebuilds, ticks = rebuilds, 0, 0
    end
    freezePanel()
end

Events.OnTick.Add(tickFreeze)

--------------------------------------------------------------------------
-- Dropping from the cab lands BESIDE the track, not between the rails.
--
-- Every drop route ends in the same place: the "Move To Floor" button, right-click ->
-- Drop (ISInventoryPaneContextMenu.dropItem:3868) and a drag onto the world all queue
-- an ISInventoryTransferAction whose destination is the floor container, and that
-- action picks the square in ONE method -- getNotFullFloorSquare (:611). It is used
-- both to validate (:100) and to actually place the item (transferItem :651), so
-- taking it over changes where things land rather than only whether they may.
--
-- Its first choice is the character's own square, and our driver is pinned to the cab
-- tile -- hence tools and cans sitting between the rails under the locomotive.
--
-- Vanilla has the same problem with cars and answers it the same way: dropItem
-- (:3859-3866) sends a player in a vehicle to ISDropVehicleItemAction, which drops at
-- vehicle:getSquareForArea(door:getArea()) -- the square outside the door. We cannot
-- use that action (it needs a BaseVehicle), so we do the same thing by hand: offer
-- the trackside squares from the pure RR_Locker.dropTiles and fall through to vanilla
-- untouched if none of them will take the item.
--
-- The wrapper is deliberately narrow: it does nothing unless the character IS the
-- seated driver and the destination IS the floor. Everyone else, and every other
-- transfer, reaches the original method unchanged.
--------------------------------------------------------------------------
local function squareUsable(action, sq, item)
    if not sq then return false end
    -- Vanilla's canDropOnFloor is not reused wholesale: it tests
    -- current:isBlockedTo(square), which is meant for the ADJACENT square and is not
    -- meaningful three tiles out. These are its checks that do apply out here.
    local okFloor, solid = false, true
    pcall(function()
        okFloor = sq:TreatAsSolidFloor() == true
        solid   = sq:isSolid() or sq:isSolidTrans()
    end)
    if not okFloor or solid then return false end
    local room = true
    pcall(function() room = action:floorHasRoomFor(sq, item) ~= false end)
    return room
end

function Access.trackSideSquare(action, item)
    if not (Access.enabled and Locker and Locker.C.DROP_TRACKSIDE) then return nil end
    local rec = RR.Ride and RR.Ride.current
    if not rec then return nil end
    local p = getPlayer()
    if not (p and action and action.character == p) then return nil end

    local t
    pcall(function() t = action.destContainer and action.destContainer:getType() end)
    if t ~= "floor" then return nil end

    local pose = rec.lastPose
    local f    = RR.CabClimate and RR.CabClimate.cabTile
    if not (pose and f) then return nil end
    local x, y, z = f(rec)                      -- three values, not a table
    if not x then return nil end

    local tiles = Locker.dropTiles({ x = x, y = y, z = z }, pose.dirX, pose.dirY,
                                   Locker.C.DROP_SIDE)
    for i = 1, #tiles do
        local sq
        pcall(function() sq = getCell():getGridSquare(tiles[i].x, tiles[i].y, tiles[i].z) end)
        if squareUsable(action, sq, item) then return sq end
    end
    return nil
end

local origFloorSquare = ISInventoryTransferAction.getNotFullFloorSquare
function ISInventoryTransferAction:getNotFullFloorSquare(item)
    local sq = Access.trackSideSquare(self, item)
    if sq then return sq end
    return origFloorSquare(self, item)
end

--------------------------------------------------------------------------
-- Console helper: why can (or can't) I see the locker right now?
--------------------------------------------------------------------------
function Access.report()
    print(string.format("[Railroader] locker access: enabled=%s  SEATED_ONLY=%s  HIDE_FLOOR=%s  "
          .. "HIDE_WORLD=%s  FREEZE=%s",
          tostring(Access.enabled), tostring(Locker.C.SEATED_ONLY), tostring(Locker.C.HIDE_FLOOR),
          tostring(Locker.C.HIDE_WORLD), tostring(Access.FREEZE_WHILE_SEATED)))
    -- The number that settles an argument about flicker: loot-panel rebuilds in the
    -- last second. Seated and rolling it must be 0; anything above that IS the flicker.
    print("  loot-panel rebuilds in the last second: " .. tostring(Access.rebuildRate))
    local rec = RR.Ride and RR.Ride.current
    print("  seated in a cab: " .. (rec and "yes" or "no"))
    -- M5. Printed whether or not anybody is seated, because the question this answers --
    -- "why is there no Cab button" -- is asked from outside as often as from the seat, and
    -- "she is rolling" and "the locker is missing" look identical without it.
    print(string.format("  only while parked: %s (knob %s)  rolling now: %s (park below %.2f m/s)",
          tostring(Access.parkedOnly()), tostring(Access.PARKED_ONLY),
          tostring(rolling()), Access.V_PARK))
    if rec then
        local c = seatedContainer()
        local offered = c ~= nil and not (Access.parkedOnly() and rolling())
        print("  that cab's locker: " .. (c and (offered and "found -- it is offered"
                  or "found, but WITHHELD while she rolls (see above)") or
              "NOT FOUND (not built yet, or its square is not loaded)"))
        print("  derailed: " .. tostring(rec.derailed == true) .. " (no difference by design)")
    end
end

RR = RR or {}
RR.LockerAccess = Access
print("[Railroader] RR_LockerAccess.lua: loaded OK.")

return Access
