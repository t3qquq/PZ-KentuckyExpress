--***********************************************************************
-- Railroader / RR_CabLocker -- the engine-facing half of the cab locker.
--
-- The rules (capacity 30, what it refuses, and the placement decision that must not
-- duplicate itself) live in the pure, unit-tested shared/Railroader/RR_Locker.lua.
-- This file owns the one world object behind them.
--
-- ==== WHAT IT IS ====
--
-- One invisible IsoObject per loco, carrying one real ItemContainer, standing on the
-- driver's seat tile and moved along with it. See RR_Locker's header for why item
-- storage HAS to be a world object here (IsoAnimal.save writes no inventory).
--
-- Everything downstream is vanilla and costs us nothing:
--   * the chunk saves it (IsoObject.save:1453-1464 -> ItemContainer.save ->
--     CompressIdenticalItems: full fidelity, including a can of diesel);
--   * the chunk restores it (IsoObject.load:1210-1243 rebuilds the container
--     regardless of the sprite's flags, and re-parents it to the square);
--   * the loot window finds it by itself -- ISInventoryPage:refreshBackpacks:1728-1745
--     walks the 3x3 around the player and adds a button for every container on it,
--     and the driver is pinned to this exact tile. No UI code at all.
--
-- ==== THE DUPE THIS FILE EXISTS TO NOT MAKE ====
--
-- When a chunk unloads and streams back in, the locker is a NEW Java object rebuilt
-- from disk. Any handle we cached is a corpse whose `square` points at a discarded
-- IsoGridSquare. Re-adding that corpse would put TWO lockers in the world: the real
-- one on disk and a stale copy with stale contents.
--
-- So the handle is NEVER trusted across a reconcile. Every reconcile re-finds the
-- object by scanning the remembered square for our modData tag, and RR_Locker.plan
-- refuses to create anything while the remembered square is not loaded -- an
-- unloaded chunk is not evidence of loss. Costs nothing in practice: the loco only
-- moves with a driver aboard, and that means the cab's chunk is loaded.
--
-- ==== TWO VANILLA SYSTEMS THAT WOULD OTHERWISE HELP THEMSELVES ====
--
--   * setExplored(true) at creation. Otherwise ISInventoryPage:checkExplored:1511
--     runs ItemPicker.fillContainer the first time the panel shows it and rolls
--     random loot into the cab.
--   * LootRespawn (LootRespawn.java:130-147) tops up any explored+looted container
--     in a TownZone -- and the Muldraugh depot may well be in one. Our container type
--     has no distribution, so fillContainer has nothing to put in it, but this is the
--     reason the type is ours and not "crate".
--
-- ==== HIDING IT WAS BROKEN FROM 2026-08-08 TO 2026-09-04, AND A WRECK IS WHAT SHOWED IT ====
--
-- The object was hidden with `setAlphaAndTarget(0)`, which is per-frame scratch state the
-- renderer overwrites every frame (see hide()). It read as working for a year because the
-- locker stands on the SEAT tile, under an 18-tile hull -- there was simply nothing to see
-- behind the locomotive. A derailed locomotive is yawed 22 degrees and shoved 1.5 tiles off
-- the rails, which puts her seat tile out in the open, and the owner found the cab
-- container lying on the ballast and moused over it (2026-09-04). RR_ParkedWall had already
-- met the identical fault in game on 2026-08-13, fixed it with `setDoRender(false)`, and
-- named THIS FILE in its header as where it had copied the broken lever from. A divergence
-- written down in somebody else's header is a defect with a note attached, not a note.
--***********************************************************************

print("[Railroader] RR_CabLocker.lua: loading...")
require("Railroader/RR_Locker")

local Locker = RR and RR.Locker

local CabLocker = {}
CabLocker.enabled      = true
CabLocker.MIN_INTERVAL = 0.5     -- s between reconciles; caps the move rate at 2/s
CabLocker.FOLLOW_SLACK = 1       -- tiles of drift tolerated before the locker is moved.
                                 -- 1 is free: the loot panel scans the 3x3 around the
                                 -- player, so a locker one tile off is still reachable.
CabLocker.HIDE         = true    -- keep the object out of every render pass (see hide()).
                                 -- false = SEE the locker, which is the debug view for
                                 -- "where has it actually got to".
CabLocker.NO_HIGHLIGHT = true    -- ...and keep it out of the container highlight pass.
                                 -- Belt to hide()'s braces since 2026-09-04: an object with
                                 -- doRender false is not in the picker at all
                                 -- (FBORenderObjectPicker:291), so it cannot be outlined --
                                 -- but this costs nothing and covers the frames before the
                                 -- first reconcile has run (see markNoHighlight)

-- The sprite has to EXIST (a chunk stores objects by sprite and resolves them on load)
-- and it has to be INERT. Verified against newtiledefinitions.tiles with
-- tools/dump_tiledefs.py -- this tile's ENTIRE property list is `attachedFloor`:
--   * no solid / solidtrans / collideN / collideW  => RR_ObstacleSweep's blocksMovement
--     cannot see it even before the isOurs() guard, and it never blocks a character;
--   * no `container` flag => IsoObject:5254 will not build a SECOND container over ours;
--   * nothing that maps it to an IsoDoor/IsoWindow/IsoThumpable subclass, so
--     getObjectName() falls through to "IsoObject" (:1029-1034) and the chunk rebuilds
--     it as a plain object. The create log below prints the name it actually got, so a
--     wrong pick shows up in console.txt instead of as a mystery after a reload.
-- Deliberately NOT the neighbouring _52 that RR_CabClimate uses: that one also carries
-- BlocksPlacement, and this object travels the whole county -- it must not drag a
-- "you cannot build here" square along the right-of-way behind it.
local BOX_SPRITE = "industry_railroad_05_54"
local TAG        = "rrCabBox"    -- IsoObject modData flag; IsoObject.save:1466 persists it

--------------------------------------------------------------------------
-- cabTile(rec): the driver's seat tile. Deliberately NOT re-implemented here --
-- RR_CabClimate owns it and the Z is FLOORED rather than rounded for a reason that
-- is easy to get wrong twice (see its comment). Looked up at call time, not at load
-- time, so file order cannot matter.
--------------------------------------------------------------------------
local function cabTile(rec)
    local f = RR.CabClimate and RR.CabClimate.cabTile
    if not f then return nil end
    local x, y, z = f(rec)
    if not x then return nil end
    return { x = x, y = y, z = z }
end

local function squareAt(t)
    if not t then return nil end
    local sq
    pcall(function() sq = getCell():getGridSquare(t.x, t.y, t.z) end)
    return sq
end

--------------------------------------------------------------------------
-- HIDING IS doRender, AND IT WAS ALPHA UNTIL 2026-09-04 (owner, on a derailed
-- locomotive: "the objects the cab storage is bound to are lying on the ground and
-- you can walk up to them").
--
-- ALPHA IS PER-FRAME SCRATCH STATE, NOT A PROPERTY, and this file is where that was
-- first got wrong: `FBORenderCell.renderMinusFloor` ends on
-- `object.setAlphaAndTarget(playerIndex, renderInfo.targetAlpha)` on EVERY rendered
-- frame (FBORenderCell.java:2500) and `calculateObjectTargetAlpha` returns 1.0 for an
-- ordinary object on an ordinary square -- so a zero written on our 0.5 s reconcile is
-- overwritten by the next frame and no interval can win that race. RR_ParkedWall
-- learned it in game on 2026-08-13 (white posts along the rails), wrote it into its own
-- header naming THIS FILE as where it had copied the broken lever from -- and nobody
-- came back. It survived here only because the locker normally stands on the seat tile,
-- under an 18-tile hull that draws over it. A WRECK is yawed 22 degrees and shoved 1.5
-- tiles off the rails, so the seat tile is bare ground beside her, and the object that
-- had been hiding behind the locomotive all year was suddenly in plain sight.
--
-- `doRender` IS a property. `FBORenderCell.calculateObjectRenderLayer:1681-1683` returns
-- ObjectRenderLayer.None for it, so no pass picks the object up, and it drops out of
-- `FBORenderObjectPicker:291` as well -- which is why "walk up to it and interact with
-- it" goes with it: an object that is not in the picker cannot be moused over, outlined
-- or clicked. (The loot-panel BUTTON was never the hole -- RR_LockerAccess drops every
-- rrcab container the player is not sitting in -- but a highlighted, clickable object on
-- the ballast is indistinguishable from one, and it should not be there either way.)
--
-- Two caveats, both handled: it is NOT serialized (see onLoadSquare below) and
-- `IsoObject.reset()` puts it back to true when the object is pooled, so it is
-- re-asserted on every reconcile rather than once at creation.
--------------------------------------------------------------------------
local function hide(o)
    if not (o and CabLocker.HIDE) then return end
    pcall(function() o:setDoRender(false) end)
end

--------------------------------------------------------------------------
-- The squares we have hidden a locker on, keyed "x,y,z" -- the index onLoadSquare
-- keys off. Module-level rather than per-record because its consumer is a chunk event,
-- which knows a square and nothing else, and because on a connected client the object
-- belongs to the SERVER: a client may have to re-hide a locker for a locomotive whose
-- record it has since dropped.
--
-- `claimCount` is an integer and not a `next(t) == nil` test: **`next` DOES NOT EXIST
-- IN KAHLUA** (RR_ParkedWall's header records the in-game exception that proved it), and
-- this runs for every square the world streams in.
--------------------------------------------------------------------------
local claimed, claimCount = {}, 0

-- a NUMBER, not "x,y,z": onLoadSquare asks it for every square streamed in (thousands a second), and a
-- string per square is garbage per square (run 4 #12). z may be negative (basements).
local function key3(x, y, z)
    return ((math.floor(x) * 100000) + math.floor(y)) * 64 + (math.floor(z) + 32)
end

local function claim(t)
    if not t then return end
    local k = key3(t.x, t.y, t.z)
    if claimed[k] then return end
    claimed[k] = true
    claimCount = claimCount + 1
end

local function unclaim(t)
    if not t then return end
    local k = key3(t.x, t.y, t.z)
    if not claimed[k] then return end
    claimed[k] = nil
    claimCount = claimCount - 1
end

--------------------------------------------------------------------------
-- findOn(sq): our locker object on this square, or nil. Identified by the modData
-- tag, which is what survives a save/load round trip (a Lua handle is not).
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
-- container(o): the locker's ItemContainer, or nil.
--------------------------------------------------------------------------
local function container(o)
    local c
    pcall(function() c = o and o:getContainer() end)
    return c
end

--------------------------------------------------------------------------
-- dress(o, sq): (re-)apply everything about the container that is NOT persisted, and
-- everything the owner may have retuned from the console since the last reconcile.
--
-- ItemContainer.save (:2424) writes type, explored, items, hasBeenLooted and capacity
-- -- and NOTHING else. In particular acceptItemFunction is dropped on every reload,
-- so a locker that refused furniture yesterday would happily take a fridge today if
-- this were done only at creation.
--------------------------------------------------------------------------
local function dress(o, sq)
    local c = container(o)
    if not c then return false end
    pcall(function()
        c:setCapacity(Locker.C.CAPACITY)
        c:setExplored(true)                                -- keep ItemPicker out of it
        c:setAcceptItemFunction("RR.CabLocker.acceptItem") -- dotted names resolve (LuaManager:1403)
        if sq then c:setSourceGrid(sq) end
    end)
    -- Re-asserted every reconcile rather than set once: `IsoObject.reset()` puts
    -- doRender back to true when the object comes out of the pool, and the object is
    -- rebuilt from disk on every chunk cycle. See hide()'s header for why this is not
    -- alpha any more.
    hide(o)
    if sq then
        local ok, ix, iy, iz = pcall(function()
            return math.floor(sq:getX()), math.floor(sq:getY()), math.floor(sq:getZ())
        end)
        if ok and ix then claim({ x = ix, y = iy, z = iz }) end
    end
    return true
end

--------------------------------------------------------------------------
-- markNoHighlight(rec, o): keep the locker out of the container HIGHLIGHT.
--
-- FOUND IN THE FIRST IN-GAME PASS (owner, 2026-08-08): the locker worked, but
-- selecting it lit up scenery on the track. HIDE (alpha 0) only covers the ordinary
-- render pass -- the highlight/outline pass draws the object regardless, so the one
-- thing that made the locker visible was looking at it.
--
-- Vanilla provides the escape hatch itself:
--     -- Hack to give priority to another piece of code highlighting an object.
--     function ISInventoryPage.OnObjectHighlighted(playerNum, object, isHighlighted)
-- (ISInventoryPage.lua:427-434). BOTH highlight paths consult that table and back
-- off: shouldSetOutlineHighlight:1999 (mouse-over) and updateContainerHighlight:455
-- and :466 (the selected container). So we claim ownership of the locker's highlight
-- and then simply never highlight it.
--
-- THE TRAP: that same check also stops vanilla turning a highlight OFF. Registering
-- an object that is already lit would freeze it lit forever. So the highlight is
-- cleared here first -- the same three calls as ISInventoryPage:stopHighlightContainer
-- -- and only then claimed.
--
-- Registration is per player index (split screen; harmless where a player does not
-- exist, OnObjectHighlighted nil-guards getPlayerData). The previous object is always
-- released first: after a chunk reload the locker is a NEW Java object, and the table
-- is keyed by object, so never releasing would pile up dead keys for the session.
--------------------------------------------------------------------------
local function markNoHighlight(rec, o)
    if not (CabLocker.NO_HIGHLIGHT and rec) then return end
    if rec.boxHl == o then return end

    local function tell(obj, on)
        if not obj then return end
        for pn = 0, 3 do
            pcall(function()
                if on then
                    -- Put it out ourselves before claiming it -- see THE TRAP above.
                    obj:setHighlighted(pn, false, false)
                    obj:setOutlineHighlight(pn, false)
                    obj:setOutlineHlAttached(pn, false)
                end
                ISInventoryPage.OnObjectHighlighted(pn, obj, on)
            end)
        end
    end

    tell(rec.boxHl, false)
    rec.boxHl = o
    tell(o, true)
end

--------------------------------------------------------------------------
-- build(sq): a brand-new empty locker on this square.
--------------------------------------------------------------------------
local function build(sq)
    local o, c
    local ok, err = pcall(function()
        -- THREE ARGUMENTS, NOT TWO -- and the reason is a crash, not tidiness. The
        -- two-argument IsoObject constructor builds an anonymous sprite and leaves the
        -- object's `spriteName` nil, and B42's world context menu is Java now: with any
        -- `base:clearashes` tool in the inventory (a SHOVEL, most obviously) its
        -- per-object pass does `spriteName.equals("floors_burnt_01_1")` on exactly that
        -- nil (ISWorldObjectContextMenuLogic.java:445-451) and throws -- inside `fetch`,
        -- i.e. BEFORE the OnFillWorldObjectContextMenu event every menu of ours hangs
        -- off. A survivor carrying a shovel therefore lost the entire right-click menu
        -- at the cab, "Climb into the cab" included. Full story in RR_SwitchPlace's
        -- header, where the same defect was reported (6l20a, 2026-08-10).
        --
        -- One consequence, accepted: the locker used to be invisible after a reload BY
        -- ACCIDENT -- its bogus sprite id resolved to nothing, so there was no sprite to
        -- draw. Now there is a real one, and what keeps it off the screen is dress()'s
        -- alpha, which is not persisted. So for up to MIN_INTERVAL (0.5 s) after the cab
        -- square streams back in, the object is drawable -- underneath a 15-tile
        -- locomotive parked on that very tile. It joins the accept function and the
        -- capacity, which this file has always re-applied on the same schedule.
        o = IsoObject.new(sq, BOX_SPRITE, BOX_SPRITE)
        c = ItemContainer.new(Locker.C.TYPE, sq, o)
        o:setContainer(c)
        o:getModData()[TAG] = true
        sq:AddTileObject(o)
    end)
    if not (ok and o and c) then
        print("[Railroader] cab locker: FAILED to build -- " .. tostring(err)
              .. " -- there is no storage in this cab this session.")
        return nil
    end
    dress(o, sq)
    return o
end

--------------------------------------------------------------------------
-- move(o, from, to): carry the locker to the new cab tile.
--
-- The object is re-used rather than rebuilt, so the contents never pass through our
-- hands: nothing to lose, nothing to duplicate. setSquare + setSourceGrid keep the
-- object and its container agreeing about where they are -- ItemContainer.isExistYet
-- (:3387-3391) tests the parent against sourceGrid, and while
-- SystemDisabler.doWorldSyncEnable is false that test is skipped, but a container
-- that lies about its square is a trap laid for the day it isn't.
--------------------------------------------------------------------------
local function move(o, fromSq, toSq)
    -- never a pooled handle: it would carry somebody's floor under the cab (RR_WorldObj)
    if not RR.WorldObj.alive(fromSq, o) then return false end
    local ok = pcall(function()
        if fromSq then fromSq:RemoveTileObject(o) end
        o:setSquare(toSq)
        local c = o:getContainer()
        if c then c:setSourceGrid(toSq) end
        toSq:AddTileObject(o)
    end)
    if not ok then return false end
    -- The old square is no longer ours to re-hide (nothing of ours stands on it), so
    -- drop the claim before dress() takes the new one -- otherwise the index grows by
    -- one tile per tile the locomotive travels and onLoadSquare scans dead ground.
    if fromSq then
        local okF, fx, fy, fz = pcall(function()
            return math.floor(fromSq:getX()), math.floor(fromSq:getY()), math.floor(fromSq:getZ())
        end)
        if okF and fx then unclaim({ x = fx, y = fy, z = fz }) end
    end
    dress(o, toSq)
    return true
end

--------------------------------------------------------------------------
-- acceptItem(cont, item): the engine's per-item veto, called from
-- ItemContainer.isItemAllowed (:291-300) as a plain function with (container, item).
-- Must return exactly true to accept -- Java tests `accept != Boolean.TRUE`.
--
-- Classification is the only thing that needs the engine; the rule is RR_Locker's.
--------------------------------------------------------------------------
function CabLocker.acceptItem(cont, item)
    local moveable = false
    pcall(function() moveable = instanceof(item, "Moveable") == true end)
    return Locker.accepts({ moveable = moveable }) == true
end

--------------------------------------------------------------------------
-- onSpawn(rec, x, y, z): give the record its locker state. The coordinates come from
-- the loco's modData on a re-adoption (rrBoxX/Y/Z) and are nil for a fresh spawn --
-- in which case the first reconcile builds one on the cab tile.
--------------------------------------------------------------------------
function CabLocker.onSpawn(rec, x, y, z)
    if not (CabLocker.enabled and rec) then return end
    rec.box    = (x and y and z) and { x = x, y = y, z = z } or nil
    rec.boxObj = nil
    rec.boxHl  = nil          -- no highlight claim yet; the first reconcile makes it
    rec.boxAcc = 0
end

--------------------------------------------------------------------------
-- update(rec, dt): called every tick from RR_TrainEntity (driving AND derailed -- a
-- wreck still has a cab you can reach into).
--------------------------------------------------------------------------
function CabLocker.update(rec, dt)
    if not (CabLocker.enabled and rec) then return end

    local cab = cabTile(rec)

    -- WHY THIS IS NOT ON A TIMER ANY MORE (owner report, 2026-08-08: "while driving the
    -- locker vanishes now and then and the tile container shows up instead").
    --
    -- It was reconciled every MIN_INTERVAL. At 20 m/s the cab covers ~6 tiles a second,
    -- so between two reconciles the locker was left up to TEN tiles behind -- far
    -- outside the 3x3 the loot panel scans around the player (ISInventoryPage.lua:1667).
    -- Vanilla then simply did not find it, dropped the button, and -- because the
    -- selected container had gone -- fell back to backpacks[1] (:1839-1845). That
    -- fallback is the FLOOR container, whose capacity nobody ever sets, so it reads 50
    -- (GetFloorContainer:1531 -> ItemContainer default :86). Anything moved into the
    -- panel at that moment went onto the ground under the locomotive.
    --
    -- So the position test now runs EVERY tick and is deliberately cheap: three integer
    -- compares against the remembered tile, no square lookup and no object scan. The
    -- expensive path (find / move / build) only runs when the locker has actually
    -- fallen outside FOLLOW_SLACK, or on the slow timer for the upkeep dress() does.
    local slack = CabLocker.FOLLOW_SLACK or 0
    local near  = (cab ~= nil) and (rec.box ~= nil)
                  and rec.box.z == cab.z
                  and math.abs(rec.box.x - cab.x) <= slack
                  and math.abs(rec.box.y - cab.y) <= slack

    rec.boxAcc = (rec.boxAcc or 0) + (dt or 0)
    local due  = rec.boxAcc >= CabLocker.MIN_INTERVAL
    if near and not due then return end
    if due then rec.boxAcc = 0 end

    local cabSq  = squareAt(cab)
    local curSq  = squareAt(rec.box)
    -- Re-find every reconcile. The handle from last time may be a corpse from a chunk
    -- that has since been unloaded and streamed back in; see the header.
    local obj    = findOn(curSq)
    rec.boxObj   = obj
    -- Claim (or release) the highlight as soon as we know which object is ours this
    -- reconcile -- including the nil case, so a locker that has gone away releases
    -- its claim instead of leaving a dead key behind.
    markNoHighlight(rec, obj)
    -- A locomotive keeps her own operating manual in the cab (training system, Task 2.I).
    -- Done on the reconcile as well as on "create" because a freshly spawned locomotive
    -- whose cab square was not loaded yet gets her locker a few ticks later. Whether she
    -- is OWED one at all is not decided here: RR_Licence arms that at spawn, so a
    -- locomotive re-adopted from an old save is never handed one retroactively.
    -- Cheap after the first time: seedCab returns on one modData read.
    if obj and RR.Licence and RR.Licence.seedCab then
        pcall(function() RR.Licence.seedCab(rec, obj:getContainer()) end)
    end

    local action = Locker.plan({
        cur       = rec.box,
        curLoaded = curSq ~= nil,
        found     = obj ~= nil,
        cab       = cab,
        cabLoaded = cabSq ~= nil,
    })

    if action == "idle" or action == "wait" then return end

    if action == "keep" then
        dress(obj, curSq)                      -- live knobs + the un-persisted accept fn
        return
    end

    if action == "move" then
        -- `near` was computed at the top of the tick from the same slack: a locker
        -- within FOLLOW_SLACK of the seat is still inside the loot panel's 3x3, so
        -- there is nothing to gain by moving it -- and each move costs an
        -- AddTileObject -> RecalcAllWithNeighbours on both squares. Slack must stay
        -- at 1 or below: at 2 the locker can leave the 3x3 and the button flickers,
        -- which is the bug this whole comment block exists because of.
        if near then
            dress(obj, curSq)
            return
        end
        if move(obj, curSq, cabSq) then
            rec.box = { x = cab.x, y = cab.y, z = cab.z }
        end
        return
    end

    if action == "create" then
        local o = build(cabSq)
        if o then
            rec.boxObj = o
            rec.box    = { x = cab.x, y = cab.y, z = cab.z }
            markNoHighlight(rec, o)   -- claim it now, not on the next reconcile
            -- The object name is printed because it is what the chunk writes as the
            -- class id: anything but "IsoObject" means the sprite carries a parent
            -- object name and the locker would come back as some other class after a
            -- reload. Cheap to say once, very hard to diagnose later.
            local nm
            pcall(function() nm = o:getObjectName() end)
            print(string.format("[Railroader] cab locker placed at (%d,%d,%d), capacity %d, class '%s'.",
                  cab.x, cab.y, cab.z, Locker.C.CAPACITY, tostring(nm)))
            -- The other half of the seeding above: a brand-new locker has no `obj` yet
            -- at the point that runs. RR_Licence owns the rule and the flags, and they
            -- live on the LOCO rather than on the locker precisely because "create" also
            -- fires when a locker was provably lost -- a rebuilt locker must not print a
            -- fresh manual.
            if RR.Licence and RR.Licence.seedCab then
                pcall(function() RR.Licence.seedCab(rec, o:getContainer()) end)
            end
        end
    end
end

--------------------------------------------------------------------------
-- onRemove(rec): the loco is gone (debug C / TrainEntity.clear). The locker goes with
-- it -- an invisible container full of loot left standing on the rails forever is a
-- worse outcome than losing it, and C is a debug key that already deletes the loco.
-- Says what was inside, so it is never a silent loss.
--------------------------------------------------------------------------
function CabLocker.onRemove(rec)
    if not rec then return end
    markNoHighlight(rec, nil)          -- release the highlight claim before the object goes
    local sq = squareAt(rec.box)
    local o  = rec.boxObj or findOn(sq)
    if o and sq then
        local n = 0
        pcall(function()
            local c = o:getContainer()
            if c and c:getItems() then n = c:getItems():size() end
        end)
        RR.WorldObj.remove(sq, o)
        if n > 0 then
            print("[Railroader] cab locker removed with " .. tostring(n) .. " item(s) in it.")
        end
    end
    unclaim(rec.box)
    rec.box    = nil
    rec.boxObj = nil
end

--------------------------------------------------------------------------
-- MULTIPLAYER (merge step M5): ADOPT the server's locker, do not build one.
--
-- Everything above this line is unreachable on a connected client -- onSpawn and update
-- are called from RR_TrainEntity, whose tick returns on its first statement once the
-- netcode exists. That is correct and deliberate: a client cannot put a persistent object
-- into the world (nothing it adds to a square reaches the chunk save or any other player),
-- so the object is the server's and RR_ServerLocker owns its whole life.
--
-- Two things are still ours, because neither survives the wire:
--
--   * WHERE IT IS. `rec.box` is what containerOf and RR_LockerAccess ask, and on a client
--     record nothing has ever set it. The server does not send it and does not need to:
--     while she is standing the locker is ON the seat tile by construction (that is the
--     whole rule, RR_ServerLocker's header), so the client can simply look there.
--   * THAT IT IS INVISIBLE. `doRender` is not serialized, so the server cannot hide it for
--     us -- every client has to do it for itself, from what it can see. This path has used
--     setDoRender(false) since M5 and the singleplayer path used alpha until 2026-09-04,
--     which is exactly the "one job, two implementations" split this project keeps paying
--     for (RR_Crush/RR_ServerCollision, tractionMult in defect (W)). They are one call now.
--
-- Only while she is STANDING, and that is not an optimisation: while she rolls the locker
-- is back where she last stopped, the button is withheld anyway (RR_LockerAccess), and
-- scanning a square 400 tiles away would find nothing. `rec.box` is deliberately left
-- pointing at the last place it was seen, so a driver who stops again re-finds it in one
-- reconcile instead of after a search.
--
-- CALLED FOR EVERY LOCOMOTIVE THIS CLIENT KNOWS ABOUT, DERAILED ONES INCLUDED, AND IT WAS
-- NOT UNTIL 2026-09-04 (owner: a wreck's cab container lying on the ballast). The single
-- call site was inside RR_MPClient's `if e and e.id and not e.derailed` block -- i.e. the
-- one locomotive this player is RIDING, and only while she is on the rails -- under a
-- comment reasoning that a scan for a locomotive nobody is in buys a button nobody can
-- open. That premise is wrong in both halves: the scan is not for the BUTTON, it is what
-- makes the object invisible, and the locomotive whose locker you can SEE is precisely the
-- one you are not sitting in. Derailment is where it showed because a wreck is yawed and
-- shoved off the rails, so her seat tile is bare ground beside the hull instead of under
-- it -- and because the ridden record leaves that block the instant she derails, so a
-- driver who wrecked her watched the object appear at his own feet.
-- It also fixes a second, silent half: `rec.box` is only ever written here on a client, so
-- a DERAILED locomotive's cab container could not be opened from her own seat either.
--------------------------------------------------------------------------
CabLocker.MP_V_PARK = 0.05        -- m/s: RR_ServerTrain's STOPPED_SPEED, the same judgement

function CabLocker.mpAdopt(rec, dt)
    if not (CabLocker.enabled and rec) then return end
    if math.abs((rec.drive and rec.drive.v) or 0) > CabLocker.MP_V_PARK then return end
    rec.boxAcc = (rec.boxAcc or 0) + (dt or 0)
    if rec.boxAcc < CabLocker.MIN_INTERVAL then return end
    rec.boxAcc = 0

    local cab = cabTile(rec)
    local obj = findOn(squareAt(cab))
    -- Not there yet: the server settles on its own timer and its AddItemToMap has to
    -- arrive. Keep the last known position rather than clearing it.
    if not obj then return end
    rec.boxObj = obj
    rec.box    = cab
    hide(obj)
    claim(cab)
end

--------------------------------------------------------------------------
-- containerOf(rec): this loco's locker ItemContainer, or nil.
--
-- Used by RR_LockerAccess to answer "is the button in front of me the locker of the
-- cab I am sitting in". The cached handle is tried first and the square is re-scanned
-- if it is missing, because a panel refresh can land between reconciles -- and being
-- briefly unable to name the driver's own locker would lock him out of it.
--------------------------------------------------------------------------
function CabLocker.containerOf(rec)
    if not rec then return nil end
    local o = rec.boxObj
    local c = container(o)
    if c then return c end
    o = findOn(squareAt(rec.box))
    if o then rec.boxObj = o end
    return container(o)
end

--------------------------------------------------------------------------
-- isOurs(o): identity test for RR_ObstacleSweep, which must never treat the loco's
-- own locker as something to flatten or to hard-stop against.
--
-- Deliberately an identity comparison against the live records rather than a modData
-- read: blocksMovement runs over every object on every swept square every tick, and
-- IsoObject.getModData() ALLOCATES the table when the object hasn't got one -- doing
-- that per object per frame would quietly grow the save and the heap.
--------------------------------------------------------------------------
function CabLocker.isOurs(o)
    if not o then return false end
    local list = (RR.TrainEntity and RR.TrainEntity.active) or {}
    for i = 1, #list do
        if list[i].boxObj == o then return true end
    end
    return false
end

--------------------------------------------------------------------------
-- Console helper (not gated -- it cannot be hit by accident and it is how a tester
-- answers "where did my stuff go"). Prints, per loco, where the locker is believed
-- to be, whether that square is loaded, whether the object is really on it, and how
-- full it is.
--------------------------------------------------------------------------
function CabLocker.report()
    local list = (RR.TrainEntity and RR.TrainEntity.active) or {}
    print(string.format("[Railroader] cab locker: capacity %d  type '%s'  moveables %s  hide=%s  noHighlight=%s",
          Locker.C.CAPACITY, Locker.C.TYPE,
          Locker.C.BLOCK_MOVEABLES and "REFUSED" or "allowed",
          tostring(CabLocker.HIDE), tostring(CabLocker.NO_HIGHLIGHT)))
    if #list == 0 then print("  (no loco in the world)") end
    for i, e in ipairs(list) do
        local sq  = squareAt(e.box)
        local o   = findOn(sq)
        local w, n = -1, -1
        pcall(function()
            local c = o and o:getContainer()
            if c then w = c:getCapacityWeight(); n = c:getItems():size() end
        end)
        -- `drawn` is read off the OBJECT and not off our bookkeeping, for the reason
        -- RR.ParkedWall.report() states: the bug class here is our record and the world
        -- disagreeing, so an instrument built on the record cannot find it. A `drawn=YES`
        -- IS the 2026-09-04 defect, whatever HIDE says above.
        local drawn = "n/a"
        pcall(function() if o then drawn = o:getDoRender() and "YES -- VISIBLE" or "no" end end)
        print(string.format("  loco %d: box=%s  square=%s  object=%s  drawn=%s  %d item(s), %.1f/%d used",
              i,
              e.box and string.format("(%d,%d,%d)", e.box.x, e.box.y, e.box.z) or "none",
              sq and "loaded" or "not loaded",
              o and "present" or "MISSING",
              drawn, n, w, Locker.C.CAPACITY))
    end
end

--------------------------------------------------------------------------
-- onLoadSquare(sq): re-hide a locker whose chunk has just streamed in.
--
-- `doRender` is render state and is NOT serialized (like alpha, and unlike the sprite),
-- and `IsoObject.reset()` puts it back to true when the object comes out of the pool. So
-- a square that unloads and returns hands us a locker that DRAWS. The reconcile above
-- would fix it within MIN_INTERVAL, and on a connected client a locomotive nobody is
-- standing next to may not be reconciled for much longer than that -- so this closes the
-- window to zero, exactly as RR_ParkedWall.onLoadSquare does for the blockers.
--
-- Cheap by construction: with no locker anywhere claimed it costs one integer compare
-- (`claimCount` -- and do NOT write it back as `next(t) == nil`, which is a nil call in
-- Kahlua), and only a square we have actually hidden something on is ever scanned for
-- objects.
--------------------------------------------------------------------------
function CabLocker.onLoadSquare(sq)
    if claimCount == 0 then return end
    if not sq then return end
    -- no closure per streamed square (run 4 #12): a square always answers its own coordinates
    if not claimed[key3(math.floor(sq:getX()), math.floor(sq:getY()), math.floor(sq:getZ()))] then return end
    hide(findOn(sq))
end

if RR and RR.EventGate then RR.EventGate.onSquare("CabLocker", CabLocker.onLoadSquare) else Events.LoadGridsquare.Add(CabLocker.onLoadSquare) end

RR = RR or {}
if not (RR and RR.WorldObj) then require("Railroader/RR_WorldObj") end   -- stale-handle-safe removal
RR.CabLocker = CabLocker
print("[Railroader] RR_CabLocker.lua: loaded OK.")

return CabLocker
