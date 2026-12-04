--***********************************************************************
-- Railroader / RR_ParkedWall -- a car must not drive THROUGH a standing loco (Task 2.L)
--
-- FIRST PROBE. Design + the whole argument: docs/PARKED_COLLISION_DESIGN.md.
--
-- Everything else in this mod treats the locomotive as the SUBJECT of a collision:
-- RR_ObstacleSweep sweeps the span she just travelled, RR_Crush the same for bodies,
-- RR_Collider.ejectIntruders clamps CHARACTERS out of the hull. The mirror case has
-- never existed -- `Sweep.update` returns on its third line when she has not moved --
-- and an IsoAnimal is never in the vehicle's collision world at all (PolygonalMap2
-- takes a character only as the MOVER; obstacles are chunk collision + other
-- vehicles). So a car drives clean through 112 t of parked locomotive.
--
-- WHY NOT AN IMPULSE, which we already know how to apply (RR_ObstacleSweep throws cars
-- off the rails for a living): it cannot ever work in multiplayer. A dedicated server
-- creates no vehicle rigid body at all (CarController.java:85, `if (!GameServer.server)
-- Bullet.addVehicle`), and an impulse queued on a NON-AUTHORITATIVE client is dropped
-- outright (BaseVehicle.java:3748 requires hasAuthorization; the else-branch clears the
-- queue). We could never stop a car another player is driving -- the only case that
-- matters. A physics SHAPE inverts that: every client builds its chunk shapes locally
-- from synced world state, so the client that must be stopped is the one simulating
-- the collision.
--
-- HOW IT WORKS. IsoChunk.calcPhysics (IsoChunk.java:1964-2140) turns each square into
-- up to 4 shape ids and ships them to Bullet. One of the entries is the square property
-- `PhysicsShape` (:2103-2125), which comes from a SPRITE (RecalcProperties clears the
-- container and re-derives it, so a property written onto the square directly is wiped
-- by the next recalc). Placing an ordinary object gets us there with no physics call of
-- our own: AddTileObject -> RecalcAllWithNeighbours -> RecalcProperties ->
-- chunk.checkPhysicsLater(z), and native pulls the level itself through
-- Bullet.updatePhysicsForLevelIfNeeded.
--
-- THE SPRITE was chosen by scanning all 37 060 shipped tiles (tools/scan_physics_tiles.py).
-- 385 grant a vehicle physics shape; exactly TWO drag nothing else along, and
-- `signs_one-off_09_72` is the cleaner: `BlocksPlacement` + `PhysicsShape = Tree`, full
-- stop. No `solid` (so it is invisible to characters and to pathfinding -- people are
-- already handled by ejectIntruders), no `CanScrap` (nobody dismantles an invisible
-- bollard from under the locomotive), no `HitByCar` (the car cannot punch a hole in the
-- wall). The 93 near-misses are all damaged_objects_* / fencing_damaged_* carrying
-- CanScrap + CustomName.
--
-- THE BRANCH THAT WOULD HAVE KILLED IT, and why it misses us: everything from
-- IsoChunk.java:2056 onward is inside `if (!sq.getProperties().has("CarSlowFactor"))`,
-- so a square carrying that property gets no wall and no PhysicsShape at all. It occurs
-- ZERO times in the whole shipped tiledef set, and the 261 industry_railroad_* tiles
-- carry no CarSlowFactor, no solid and no PhysicsShape (their only physics contribution
-- is `solidfloor` on 16 of them). The 4-shape budget is effectively untouched.
--
-- THE SHAPE OF THE MECHANIC:
--     rolling -> the SWEEP runs (loco as subject)  ·  standing -> the WALL stands
-- The two never overlap in time and neither overrides the other. Tiles go up when she
-- comes to rest and come down when she moves, so RecalcAllWithNeighbours is paid on a
-- STATE CHANGE and never per tick -- the rule the cab locker and the cab heat source
-- both had to learn the expensive way.
--
-- NOTHING HERE IS PERSISTENT STATE. The wall is re-derived from the pose every time, so
-- any tagged object found on load is by definition a GHOST (a crash while parked) and is
-- swept, exactly like RR_Collider.sweepOrphans / RR_SwitchPlace.sweepGhosts. Note also
-- that alpha is NOT serialized (the locker learned this): a ghost would be VISIBLE, so
-- sweeping is not tidiness, it is the difference between an invisible wall and a row of
-- signposts appearing along the rails.
--
-- SEEN IN GAME 2026-08-13 AND IT STOPS THE CAR. Three passes that day fixed the hiding
-- (alpha -> doRender, see HIDE) and the margins (one pad -> PAD/PAD_END, see there).
--
-- AND THE HIDING WAS STILL BROKEN ACROSS A SAVE RELOAD (owner, 2026-08-14: white posts
-- at the nose after reloading and walking back) -- FIXED AND CONFIRMED IN GAME THE SAME
-- DAY. Found during the singleplayer pass for the multiplayer merge's step M2; NOTHING TO
-- DO WITH M2 -- this file is singleplayer client code that step never touched, which is
-- the argument for running an acceptance pass even when the diff says it cannot matter.
-- Two things, and the first is the one that made it permanent:
--   * `place` adopts a blocker that is already standing (a ghost the sweep could not
--     reach) and USED TO NOT CLAIM THE SQUARE. `liveTiles` is what onLoadSquare keys
--     off, and onLoadSquare is the only thing that re-hides after a chunk reload -- so an
--     unclaimed blocker is hidden once and draws for ever after. See `claim`.
--   * `sweepGhosts` is a ONE-SHOT that can only read LOADED squares, and reported a
--     cheerful zero for the rest -- so a locomotive re-adopted the moment her own chunk
--     arrived left part of her old wall standing in a neighbour that had not. It now
--     counts what it could not reach, says so, and arms a retry.
-- Two things ruled out first, both by reading rather than by guessing: `setDoRender(Z)V`
-- is present in the LIVE jar (not just the decompile), and `IsoObject.save` does write
-- modData (`this.table.save`, bit 4) with `load` reading it back -- so the hiding call is
-- real and the `rrWall` tag does survive a save. The bug was never in either.
-- Still unanswered, and only the game can: how wide the native `Tree` shape really is --
-- that number would let the wall shrink to the PERIMETER of the footprint instead of its
-- area, which matters because AddTileObject runs RecalcAllWithNeighbours over 27 squares
-- AND clears every player's LOS cache, ~60 times per park -- and whether a Tree reads as a
-- CRASH to the car (sound, damage) or merely as a wall it cannot pass.
--***********************************************************************

print("[Railroader] RR_ParkedWall.lua: loading...")
require("Railroader/RR_Body")

local ParkedWall = {}

ParkedWall.enabled = true          -- master on/off (live-tunable from the console)
-- The sprite. See the header for how it was chosen; do not swap it for a prettier one
-- without re-running tools/scan_physics_tiles.py on the replacement -- `CanScrap` alone
-- would let a player dismantle the wall, and `solid` would turn the parked locomotive
-- into an obstacle for people and for zombie pathing.
ParkedWall.SPRITE = "rr_caboose_01_10"     -- OUR tile (the default since 2026-10-29, owner -- see below)
-- OUR OWN TEXTURELESS COPY of that sprite (Task 3.G spike, 2026-10-29): tile 10 of
-- rr_caboose_01 (tools/make_caboose_tiles.py), BlocksPlacement + PhysicsShape = Tree and
-- nothing else, and no picture. A 3D renderer (Project Viewpoint) meshes square objects
-- without asking getDoRender(), so the vanilla sign is drawn there as a white post; a
-- sprite with no texture has nothing to draw. THE DEFAULT since 2026-10-29 (owner, after the
-- spike passed in game: a car still stops, no white posts under Viewpoint); the vanilla sign
-- is one line away for an A/B: RR.ParkedWall.setSprite("vanilla") / setSprite("own"). A
-- blocker already standing in a save is adopted by place() whatever its sprite, so an old
-- save's vanilla posts go when she next moves off and parks (or at setSprite's rebuild).
-- setDoRender(false) stays either way (it is what hides it in the game's own renderer).
ParkedWall.OWN_SPRITE = "rr_caboose_01_10"
ParkedWall.VANILLA_SPRITE = "signs_one-off_09_72"
-- Hide the blockers. `false` = SEE the wall, which is the debug view for coverage.
--
-- NOT ALPHA. The first build used alpha 0, the way RR_CabLocker hides the cab container,
-- and the wall was plainly visible in game (owner, 2026-08-13: white posts along the
-- rails). ALPHA IS PER-FRAME SCRATCH STATE, not a property: `FBORenderCell.renderMinusFloor`
-- does `object.setAlphaAndTarget(playerIndex, renderInfo.targetAlpha)` on EVERY rendered
-- frame (FBORenderCell.java:2500), and for an ordinary object on an ordinary square
-- `calculateObjectTargetAlpha` returns 1.0 -- so a zero is overwritten on the next frame,
-- not faded. The legacy non-FBO path does the same (IsoGridSquare.java:9018). There is no
-- interval short enough to win that race; re-applying it is not a fix, it is a flicker.
--
-- `doRender` IS a property of the object. `IsoObject.render:3493` opens with
-- `if (this.getDoRender())`, and -- the part that matters under the FBO renderer that B42
-- defaults to -- `FBORenderCell.calculateObjectRenderLayer:1681-1683` returns
-- `ObjectRenderLayer.None` for it, so no pass ever picks the object up. It also drops out
-- of `FBORenderObjectPicker:291`, which means we get the HIGHLIGHT problem for free: the
-- locker had to claim vanilla's OnObjectHighlighted hatch to stop the outline pass drawing
-- it, and a wall that is not in the picker cannot be outlined at all.
--
-- Two caveats, both handled below: it is NOT serialized (a chunk that streams back returns
-- a drawable object -- see onLoadSquare), and `IsoObject.reset()` puts it back to true when
-- the object is pooled (so re-dress on re-adopt rather than assuming).
ParkedWall.HIDE   = true
-- Extra tiles beyond the DRAWN hull when choosing squares. A tile is taken when its
-- CENTRE is inside the rectangle, so 0 under-covers by up to ~0.7 tiles at the edges and
-- ~0.5 approximates full-overlap coverage.
--
-- TWO PADS, BECAUSE THE GAME SPLIT THEM. Shipped at a single 0 on the first build; the
-- car nosed in, so it went to a single 0.5; the second pass (owner, 2026-08-13) reported
-- **"сбоку границы - ок, но спереди локо машина немного заезжает внутрь"** -- flanks right,
-- ends still short. They are not the same error and must not share a number:
--   * PAD (across): erring long puts an invisible obstacle in open ground beside her,
--     where the player can walk and see there is nothing. 0.5 is measured-good, leave it.
--   * PAD_END (along): 1.0 was reported still short (owner, 2026-08-13, third pass), and
--     the arithmetic says it could not have been anything else. `Body.wallTiles` builds on
--     `hullExtents`, which is the mesh bbox less `END_TRIM` **1.5 per end**: half-length
--     8.9775 -> 7.4775. A pad of 1.0 puts the threshold at 8.4775, i.e. still HALF A TILE
--     INSIDE the outermost drawn vertex -- and the outermost drawn vertex is the coupler,
--     because a vertex bbox is by definition where the geometry stops. Then the last taken
--     tile centre is within a further tile below that. So the pad has to buy back END_TRIM
--     (1.5) before it buys anything at all, and another ~1.0 to guarantee the blocker sits
--     at or past the coupler rather than up to a tile inside it. Hence 2.5.
--     Erring long here is right: a car stopped a tile short of the carbody has hit the
--     coupler, which is where a car driving into the end of a locomotive really stops.
--     If she now stops visibly EARLY, come down in 0.5s -- `RR.ParkedWall.rebuild()`
--     applies it on the spot, no need to drive away and park again.
-- Taken FROM the pure module rather than restated here, so the two copies cannot drift --
-- the reasoning behind the end margin lives with the geometry that produced it, and a unit
-- test pins the invariant there. The literals are only the fallback if RR_Body failed to
-- load, in which case nothing else works either.
ParkedWall.PAD     = (RR and RR.Body and RR.Body.WALL_PAD)     or 0.5
ParkedWall.PAD_END = (RR and RR.Body and RR.Body.WALL_PAD_END) or 2.0
ParkedWall.V_PARK  = 0.05          -- m/s -- below this she counts as standing
ParkedWall.SETTLE  = 1.0           -- s at rest before the wall goes up (see below)
ParkedWall.MAX_TILES = 160         -- safety cap; a GP7 needs ~60
ParkedWall.SWEEP_PAD = 4           -- tiles of margin when sweeping ghosts around a loco
-- How often an INCOMPLETE wall tries to finish itself. See `completeWall` below: a
-- locomotive is adopted the instant her own chunk streams in, which is routinely a
-- second or more before the chunks her 18-tile body reaches into, so both the ghost
-- sweep and the first lay can be aimed at ground that is not there yet. 0 = never
-- retry, i.e. the pre-2026-08-26 behaviour, for an A/B.
ParkedWall.RETRY_EVERY = 1.0       -- s between completion passes while the wall is short

-- EVERY STANDING UNIT GETS A WALL (Task 3.B-2 part 1, 2026-09-16; owner's decision (6): a
-- car must not drive through a standing car either). A car's tiles come from
-- RR_Body.wallTilesBox over RR_Body.trainPose / trainGauge -- its NOMINAL pose and
-- RR_Consist's own numbers, the same five every sweep reads -- laid and lifted on the same
-- state change as the locomotive's, never per tick. The end pad is DERIVED for a car the
-- way WALL_PAD_END is for her ((coupler - sill) + 0.5); PAD_END, the live knob, is hers
-- alone. Cost: ~40-45 objects per car per park, on top of her ~57. `false` = the 2.1
-- behaviour (a car is not walled), for an A/B.
ParkedWall.CARS = true

local TAG = "rrWall"               -- modData marker on every object we place

-- Every square we currently claim, keyed "x,y,z". Module-level rather than per-record
-- because its consumer is the LoadGridsquare event, which knows a square and nothing else.
-- Empty is the normal state (she is rolling, or there is no loco) and onLoadSquare has to
-- answer that in nothing -- see there for why the event has to exist at all.
--
-- `liveCount` is that answer, and it is a COUNTER rather than a table test because
-- **`next` DOES NOT EXIST IN KAHLUA** (owner, 2026-08-13, from the in-game exception:
-- "Object tried to call nil in onLoadSquare"). Verified against
-- projectzomboid.jar -> se/krka/kahlua/stdlib/BaseLib.class, which registers print, select,
-- type, tostring, tonumber, getmetatable, setmetatable, rawequal, rawget, rawset, error,
-- unpack, pcall, setfenv, getfenv, collectgarbage, debugstacktrace -- and no `next`. So
-- `next(t) == nil` is not a slow idiom here, it is a nil call. `pairs`/`ipairs` are fine
-- (Kahlua implements them without exposing `next`), but they are not free, and this runs
-- for every square the world streams in.
local liveTiles = {}
local liveCount = 0

local function key3(ix, iy, iz) return ix .. "," .. iy .. "," .. iz end

--------------------------------------------------------------------------
-- Why SETTLE exists. A locomotive that stops at a crossing for two seconds and moves
-- on would otherwise pay a full lay + tear-down (one RecalcAllWithNeighbours per
-- square, twice). The dwell makes the wall a property of being PARKED rather than of
-- being momentarily stationary -- which also matches what it is for: a car finding her
-- standing there. It costs nothing in the case that matters, because a car cannot reach
-- a locomotive that has been rolling a second ago.
--------------------------------------------------------------------------

local function key(ix, iy) return ix .. "," .. iy end

local function squareAt(ix, iy, iz)
    local sq
    pcall(function() sq = getCell():getGridSquare(ix, iy, iz) end)
    return sq
end

--------------------------------------------------------------------------
-- tagged(sq) -> array of objects on `sq` carrying our marker.
--
-- getModData() ALLOCATES the table when an object has none, so this is deliberately
-- read through a pcall and never on a hot path -- same reason RR_CabLocker documents.
--------------------------------------------------------------------------
local function tagged(sq)
    if not sq then return nil end
    local objs
    pcall(function() objs = sq:getObjects() end)
    if not objs then return nil end
    local found
    for i = 0, objs:size() - 1 do
        local o = objs:get(i)
        local isOurs = false
        pcall(function()
            local md = o and o:getModData()
            isOurs = (md and md[TAG]) and true or false
        end)
        if isOurs then
            found = found or {}
            found[#found + 1] = o
        end
    end
    return found
end

--------------------------------------------------------------------------
-- place(ix, iy, iz) -> true if a blocker now stands on that square.
--------------------------------------------------------------------------
local function dress(o)
    if not o then return end
    -- See the HIDE knob for why this is doRender and never alpha.
    pcall(function() o:setDoRender(not ParkedWall.HIDE) end)
end

--------------------------------------------------------------------------
-- claim(ix, iy, iz): record that this session holds a blocker on that square.
--
-- SEPARATED OUT BECAUSE ONE OF THE TWO PATHS BELOW FORGOT IT, AND THAT WAS A REAL
-- BUG (owner, in-game after a save reload: white posts at the nose). `liveTiles`
-- is not bookkeeping -- it is the index `onLoadSquare` keys off, and onLoadSquare
-- is the ONLY thing that re-hides a blocker after a chunk reload, because
-- `doRender` is not serialized and `IsoObject.reset()` puts it back to true.
--
-- So an unclaimed blocker is hidden exactly ONCE and never again: walk far enough
-- for its chunk to unload, come back, and it draws -- permanently, because nothing
-- else looks at it (`update` has the wall marked UP and its pose gates
-- short-circuit). It also silently broke `redress()` (the debug view could not
-- reach those squares) and made `report()`'s liveCount under-count, i.e. the two
-- instruments that exist to catch exactly this both went blind on it.
--------------------------------------------------------------------------
-- A CLAIM IS COUNTED, NOT A FLAG (Task 3.B-2 part 2 sub-step 3a, 2026-09-18). Two RECORDS
-- can wall the same square: a cut uncoupled from a train stands coupler to coupler with it, and
-- the end pads of the two walls overlap. With a flag, the first record to tear its wall down
-- (the train driving away) cleared the shared squares and left a hole in the other's wall that
-- nothing came back for. Every place() that lands on a square claims it once more, every
-- clear() gives one claim back, and the blocker only comes off when the last holder lets go.
-- Inside one record the same holds -- her wall and a car's share the joint squares -- and a
-- teardown clears both tile lists, so the count falls to zero exactly as the flag did.
--------------------------------------------------------------------------
-- OWED SQUARES (owner, 2026-10-26: white posts left where one car of a cut had stood, after a
-- train of 2 cars coupled a cut of 3 and drove off -- "a recurring problem"). A wall comes down
-- through clear(), and clear() can only take a blocker off a LOADED square; with a long train the
-- far cars' squares are out of the window round the player (the cab is 60-80 tiles away), so the
-- claim was given back and the blocker stayed in its chunk -- unclaimed, so onLoadSquare never
-- hid it again, and nothing ever pointed at it. Their record's saved list (rrWallAt) is rewritten
-- the moment the wall is down, and a cut's record is gone altogether once it is coupled.
-- So every such square is OWED: written into RR_World (`rrWallOwed`, "x,y,z" -> true -- A SAVE
-- FORMAT, singleplayer only: a connected client's blockers are local and never saved), and the
-- blocker is taken off the moment the square loads -- unless a wall laid since holds it again.
--------------------------------------------------------------------------
ParkedWall.OWED = true          -- live: false = the old behaviour (a far blocker is forgotten)
ParkedWall.owedStats = { owed = 0, swept = 0 }
local owedCount = nil           -- nil = not read from the save yet

local function owedTable()
    if RR.MPClient then return nil end
    local store = nil
    pcall(function() store = ModData.getOrCreate("RR_World") end)
    if not store then return nil end
    if type(store.rrWallOwed) ~= "table" then store.rrWallOwed = {} end
    if owedCount == nil then
        owedCount = 0
        for _ in pairs(store.rrWallOwed) do owedCount = owedCount + 1 end
    end
    return store.rrWallOwed
end

local function owe(k)
    if not ParkedWall.OWED then return end
    local ow = owedTable()
    if not ow or ow[k] then return end
    ow[k] = true
    owedCount = owedCount + 1
    ParkedWall.owedStats.owed = ParkedWall.owedStats.owed + 1
end

local function unowe(k)
    if not owedCount or owedCount == 0 then return end
    local ow = owedTable()
    if ow and ow[k] then
        ow[k] = nil
        owedCount = owedCount - 1
    end
end

local function claim(ix, iy, iz)
    local k = key3(ix, iy, iz)
    unowe(k)                    -- a wall holds this square again: its blocker is adopted, not swept
    local c = liveTiles[k]
    if not c then
        liveTiles[k] = 1
        liveCount = liveCount + 1
    else
        liveTiles[k] = c + 1
    end
end

-- Returns placed, unloaded -- where `unloaded` is true when the square is simply not in
-- a loaded chunk, which is NOT a failure and must not be reported as one: it is the
-- normal state of half a locomotive's neighbourhood in the second after she is adopted,
-- and the tile is owed another try rather than an error line.
local function place(ix, iy, iz)
    local sq = squareAt(ix, iy, iz)
    if not sq then return false, true end
    -- (AT) NEVER LAY A BLOCKER INTO A SQUARE A CAR IS ALREADY STANDING ON.
    --
    -- The wall exists to stop a car that is MOVING; a car already standing there needs
    -- no blocker, and giving it one is actively harmful. `AddTileObject` runs
    -- `RecalcAllWithNeighbours` and `chunk.checkPhysicsLater`, so the square acquires a
    -- `PhysicsShape = Tree` under a body that is already occupying it -- and a physics
    -- engine resolves a body embedded in new static geometry by ejecting it, which is
    -- upward as often as not.
    --
    -- Two incidents, and only the second was reported as a defect of this file:
    --   * 2026-08-26 (owner): a car spawned inside her hull, sat in, then the wall went
    --     up around it -- 85 "chunk cycle" lines in 12 minutes against 1 in the previous
    --     50, the whole wall torn down and re-laid each time, and a BLACK SCREEN while
    --     the game rendered at 60 fps, because a chunk under continuous rebuild has
    --     nothing to draw. Diagnosed then, and left unfixed because relogging cleared
    --     the symptom -- which cleared the state, not the defect.
    --   * 2026-08-29 (owner): a car AND ITS TRAILER found hanging in the air over the
    --     rails, at the spot where the locomotive had been parked overnight.
    --
    -- `getVehicleContainer()` is the same test `RR_Obstacle` already uses to find a car
    -- on a crossing, so this adds no new engine dependency. A square we skip is simply
    -- not part of the wall: the car standing on it is a better obstacle than ours.
    local hasCar = false
    pcall(function() hasCar = sq:getVehicleContainer() ~= nil end)
    if hasCar then return false, false end
    local have = tagged(sq)
    if have then                                  -- already ours: a blocker whose chunk
        for _, o in ipairs(have) do dress(o) end  -- streamed back, or a ghost the sweep
        claim(ix, iy, iz)                         -- could not reach -- adopt it PROPERLY
        return true
    end
    local ok, err = pcall(function()
        -- Three arguments, never two: the two-argument constructor leaves the object
        -- NAMELESS, which breaks the Java world context menu for anyone carrying a
        -- shovel and makes the object unloadable. Hard rule 1, CLAUDE.md.
        local o = IsoObject.new(sq, ParkedWall.SPRITE, ParkedWall.SPRITE)
        o:getModData()[TAG] = true
        sq:AddTileObject(o)                       -- -> RecalcAllWithNeighbours -> physics
        dress(o)
        ParkedWall.checkFluid(o, "laid")
        claim(ix, iy, iz)
    end)
    if not ok then
        print("[Railroader] parked wall: FAILED to place at " .. ix .. "," .. iy
              .. " -- " .. tostring(err))
        return false, false
    end
    return true, false
end

--------------------------------------------------------------------------
-- clear(ix, iy, iz): remove every blocker of ours from that square.
--
-- The OBJECT handle is never cached across a reconcile -- a chunk that unloads and
-- streams back gives a NEW Java object, so a stored handle is a corpse pointing at a
-- discarded square (the cab locker paid for this lesson). We re-find by tag instead.
--------------------------------------------------------------------------
-- Returns removed, unreachable -- where `unreachable` is 1 when the square is not
-- in a loaded chunk, i.e. we cannot say whether anything of ours is standing on it.
-- Counting the REMOVALS rather than the FINDS is deliberate: the old form returned
-- `#found` whether or not RemoveTileObject actually took, so a broken removal would
-- have printed a confident "swept 60 blockers" over a wall that was still there --
-- a measurement that hides the thing it was taken for.
local function clear(ix, iy, iz)
    local k = key3(ix, iy, iz)
    local c = liveTiles[k]
    if c then
        if c > 1 then
            -- another wall still holds this square: give our claim back and leave the blocker
            liveTiles[k] = c - 1
            return 0, 0
        end
        liveTiles[k] = nil
        liveCount = liveCount - 1
    end
    local sq = squareAt(ix, iy, iz)
    if not sq then
        -- a blocker we held stands on ground that is not loaded: owed, taken off when it loads
        if c then owe(k) end
        return 0, 1
    end
    local found = tagged(sq)
    if not found then return 0, 0 end
    local removed = 0
    for _, o in ipairs(found) do
        if RR.WorldObj.remove(sq, o) then removed = removed + 1 end
    end
    return removed, 0
end

--------------------------------------------------------------------------
-- teardown(rec): take the whole wall down.
--------------------------------------------------------------------------
-- HOW OFTEN THE WALL IS ACTUALLY REBUILT (owner, 2026-08-19: *"while the locomotive is
-- derailed the FPS drop sharply; putting her back on the rails clears it"*).
--
-- This system is the one thing in the mod that can credibly cost a frame rate: a rebuild
-- is ~60 `AddTileObject` calls, each of which runs `RecalcAllWithNeighbours(true)` over 27
-- squares AND clears every player's line-of-sight cache (IsoGridSquare.java:6195-6216).
-- Once, when she stops, that is a hitch nobody notices. Ten times a second it is exactly
-- the symptom described -- and the whole design rests on the cheap five-float gate below
-- holding, which nobody has ever MEASURED while derailed.
--
-- So it is counted rather than reasoned about. That is this project's own lesson, learned
-- on the loot-panel flicker: *"this defect was diagnosed from symptoms twice and got it
-- wrong once, so it is now COUNTED."* Seated and parked, `report()` must read 0/s; a
-- non-zero rate names this system, and a zero clears it and sends the search elsewhere.
local rebuilds, rebuildMark, rebuildRate, rebuildLast = 0, 0, 0, 0

--------------------------------------------------------------------------
-- WHERE THE WALL STOOD, SAVED (owner, 2026-10-12: *"after loading, the car moved to the other
-- leg of the switch, and its colliders stayed where it had been"*). The wall is re-derived
-- from the pose and never restored -- but the GHOST SWEEP was re-derived from the pose too, so
-- whenever a reload puts a unit somewhere else (a train standing across a switch set against
-- her is rebuilt down the other leg) the sweep looked round the NEW place and the old wall
-- stood for ever, drawing as white posts. The pose cannot answer "where were the blockers";
-- only a record of them can. So the squares of every wall this record lays are written into
-- its head animal's modData (WALL_AT, "x,y,z;x,y,z;...") and dropped when the wall comes
-- down, and sweepGhosts clears those squares as well as the pose's. Never on a connected
-- client: its blockers are local and the server's save never holds them.
--------------------------------------------------------------------------
local WALL_AT = "rrWallAt"   -- a SAVE FORMAT: never rename

local function savedWallMd(rec)
    if RR.MPClient or not (rec and rec.animal) then return nil end
    local md
    pcall(function() md = rec.animal:getModData() end)
    return md
end

local function writeWallAt(rec)
    local md = savedWallMd(rec)
    if not md then return end
    local parts = {}
    if rec.wall then
        for _, t in ipairs(rec.wall.tiles) do parts[#parts + 1] = t.x .. "," .. t.y .. "," .. rec.wall.z end
    end
    if rec.wallCars then
        for _, cw in pairs(rec.wallCars) do
            for _, t in ipairs(cw.tiles) do parts[#parts + 1] = t.x .. "," .. t.y .. "," .. cw.z end
        end
    end
    -- ...and the saved squares of an EARLIER wall the ghost sweep could not reach yet (their
    -- chunk had not streamed in): still owed a sweep, so they must outlive this write.
    for _, t in ipairs(rec._wallSaved or {}) do parts[#parts + 1] = t.x .. "," .. t.y .. "," .. t.z end
    md[WALL_AT] = (#parts > 0) and table.concat(parts, ";") or nil
end

-- the saved squares as { {x,y,z}, ... }, or nil
local function readWallAt(rec)
    local md = savedWallMd(rec)
    local s = md and md[WALL_AT]
    if type(s) ~= "string" or s == "" then return nil end
    local out = {}
    for x, y, z in string.gmatch(s, "(-?%d+),(-?%d+),(-?%d+)") do
        out[#out + 1] = { x = tonumber(x), y = tonumber(y), z = tonumber(z) }
    end
    return out
end

local function teardown(rec)
    if not rec then return 0 end
    local had = rec.wall or rec.wallCars
    local n = 0
    if rec.wall then
        for _, t in ipairs(rec.wall.tiles) do
            n = n + clear(t.x, t.y, rec.wall.z)
        end
        rec.wall = nil
    end
    -- the cars' walls go with hers (3.B-2)
    if rec.wallCars then
        for _, cw in pairs(rec.wallCars) do
            for _, t in ipairs(cw.tiles) do
                n = n + clear(t.x, t.y, cw.z)
            end
        end
        rec.wallCars = nil
    end
    rec._wallCarsPending = nil
    if had then writeWallAt(rec) end   -- the wall is down: only owed ghosts stay saved
    return n
end

--------------------------------------------------------------------------
-- THE CARS' WALLS (3.B-2). One record per unit index in rec.wallCars, the same shape as
-- rec.wall (z, tiles, placed, pending), laid right after hers and torn down with hers.
--------------------------------------------------------------------------
local function carTiles(rec, i, extraPad)
    local pose = RR.Body.trainPose(rec, i)
    local g = RR.Body.trainGauge(rec, i, rec._wallSize or 0.7)
    if not (pose and g) then return nil, nil end
    local pad = (ParkedWall.PAD or 0) + (extraPad or 0)
    local padEnd = ((g.hl - g.hh) + 0.5) + (extraPad or 0)
    return RR.Body.wallTilesBox(pose, g.hh, g.wh, g.hl, pad, padEnd), pose
end

-- headTiles(rec, pose, extra): the head unit's wall (RR_Body.headIndex -- her, wherever she
-- stands in the list since sub-step 3g). Her own for a train -- RR.Body.wallTiles with the live
-- PAD / PAD_END, exactly as it always was -- and a CAR's for a standing cut (RR_Cuts, sub-step
-- 3a), whose unit 1 is a car and is measured the way every car is (carTiles).
local function headTiles(rec, pose, extra)
    local hi = RR.Body.headIndex(rec)
    local uh = rec.units and rec.units[hi]
    if uh and uh.kind ~= "loco" then
        return (carTiles(rec, hi, extra))
    end
    extra = extra or 0
    if extra == 0 then
        return RR.Body.wallTiles(pose, rec._wallSize, ParkedWall.PAD, ParkedWall.PAD_END)
    end
    return RR.Body.wallTiles(pose, rec._wallSize, (ParkedWall.PAD or 0) + extra,
                             (ParkedWall.PAD_END or 0) + extra)
end

local function layCars(rec)
    rec.wallCars, rec._wallCarsPending = nil, nil
    if not ParkedWall.CARS then return 0, 0 end
    local n = RR.Body.trainUnits(rec)
    if n <= 1 then return 0, 0 end
    local cars = {}
    local total, laid, anyPending = 0, 0, false
    local hi = RR.Body.headIndex(rec)
    for i = 1, n do
        local tiles, pose
        if i ~= hi then tiles, pose = carTiles(rec, i) end
        if tiles then
            if #tiles > (ParkedWall.MAX_TILES or 160) then
                print("[Railroader] parked wall: unit " .. i .. " would take " .. #tiles
                      .. " tiles, over MAX_TILES -- not walled. Check PAD.")
            else
                local z = math.floor((pose.z or 0) + 0.001)
                local placed, pending = 0, nil
                for _, t in ipairs(tiles) do
                    local ok, unloaded = place(t.x, t.y, z)
                    if ok then
                        placed = placed + 1
                    elseif unloaded then
                        pending = pending or {}
                        pending[#pending + 1] = t
                    end
                end
                cars[i] = { z = z, tiles = tiles, placed = placed, pending = pending }
                total, laid = total + #tiles, laid + placed
                if pending then anyPending = true end
            end
        end
    end
    rec.wallCars = cars
    rec._wallCarsPending = anyPending or nil
    if total > 0 then
        print(string.format("[Railroader] parked wall: cars -- %d/%d tiles over %d unit(s)%s",
              laid, total, n - 1, anyPending and " (some squares not streamed in yet)" or ""))
    end
    return laid, total
end

--------------------------------------------------------------------------
-- sameTiles(a, b): do two tile lists cover exactly the same squares?
-- Body.wallTiles returns a stable order, so a positional compare is enough and we
-- avoid building a set every tick just to answer "has anything moved".
--------------------------------------------------------------------------
local function sameTiles(a, b)
    if not (a and b) or #a ~= #b then return false end
    for i = 1, #a do
        if a[i].x ~= b[i].x or a[i].y ~= b[i].y then return false end
    end
    return true
end

--------------------------------------------------------------------------
-- completeWall(rec, dt): finish a wall that was laid over ground which was not there.
--
-- THE DEFECT THIS EXISTS FOR (owner, in game 2026-08-26: visible white posts at the nose
-- of a locomotive parked far away and approached for the first time since loading). The
-- console had already written the whole thing down, one line per failure:
--
--   parked wall: swept 30 leftover blocker(s) ...; 143 of 297 square(s) were not loaded
--   re-adopted loco animalId=8122 on route 'main' at distance 3734.0
--   parked wall: swept 0 leftover blocker(s) ...; 143 of 297 square(s) were not loaded
--   parked wall: 30/57 tiles at z=0
--
-- A locomotive is re-adopted the instant HER OWN chunk streams in, and an 18-tile body
-- with a 4-tile sweep pad reaches into several more that arrive later. So both halves of
-- the pass were aimed at ground that did not exist yet: the ghost sweep could not reach
-- half its squares, and the lay itself put down 30 of 57 blockers. Neither ever came back.
--
--   * The unswept ghosts are the visible defect. `onLoadSquare` cannot help -- it only
--     re-hides squares this session CLAIMS, and a square whose ghost we never touched is
--     not one of them -- so when its chunk finally arrives the leftover draws, and keeps
--     drawing for the rest of the session.
--   * The 27 missing blockers are the WORSE half, and nothing was visible at all: half a
--     parked locomotive was not a wall, which is the entire point of Task 2.L.
--
-- The old retry was a one-shot flag (`_wallGhostRetry`) consulted only on the rebuild
-- branch, and a park rebuilds exactly once -- so the second attempt happened 55 frames
-- after the first, against the same unloaded chunks, and the flag it re-armed was never
-- read again. A retry that gets one extra try at the same moment is not a retry.
--
-- This runs on a timer instead, for as long as the wall is short or a ghost is out of
-- reach, and stands itself down the moment both are clean. It is deliberately NOT a
-- rebuild: a rebuild is ~60 AddTileObject calls, each recalculating 27 squares and
-- clearing every player's LOS cache (see teardown), and doing that once a second is the
-- frame-rate complaint this file already carries a counter for. Only the tiles that are
-- actually missing are placed.
--------------------------------------------------------------------------
local function completeWall(rec, dt)
    local w = rec.wall
    if not w then return end
    local every = ParkedWall.RETRY_EVERY or 0
    if every <= 0 then return end
    rec._wallRetry = (rec._wallRetry or 0) + (dt or 0)
    if rec._wallRetry < every then return end
    rec._wallRetry = 0

    -- Ghosts first, blockers second: a square that has just streamed in may carry a
    -- leftover from an earlier session AND owe us a blocker, and placing ours before
    -- sweeping would either stack two objects on it or (with the claim in place) leave
    -- the leftover standing under it for ever.
    if rec._wallGhostRetry then ParkedWall.sweepGhosts(rec) end

    local pend = w.pending
    if pend then
        local still, gained = nil, 0
        for _, t in ipairs(pend) do
            if place(t.x, t.y, w.z) then
                gained = gained + 1
            else
                still = still or {}
                still[#still + 1] = t
            end
        end
        w.pending = still
        w.placed  = (w.placed or 0) + gained
        if still then
            local msg = string.format("%d/%d", w.placed, #w.tiles)
            if msg ~= rec._wallShortSaid then
                rec._wallShortSaid = msg
                print("[Railroader] parked wall: still short -- " .. msg
                      .. " tiles standing; the rest is in chunks that have not streamed in.")
            end
        else
            rec._wallShortSaid = nil
            print(string.format("[Railroader] parked wall: completed -- %d/%d tiles"
                  .. " standing (the neighbourhood finished streaming in).",
                  w.placed, #w.tiles))
        end
    end
    -- the cars' walls owe the same completion (3.B-2); one pass, silent until done
    if rec.wallCars and rec._wallCarsPending then
        local anyPending = false
        for _, cw in pairs(rec.wallCars) do
            local cp = cw.pending
            if cp then
                local still = nil
                for _, t in ipairs(cp) do
                    if place(t.x, t.y, cw.z) then
                        cw.placed = (cw.placed or 0) + 1
                    else
                        still = still or {}
                        still[#still + 1] = t
                    end
                end
                cw.pending = still
                if still then anyPending = true end
            end
        end
        rec._wallCarsPending = anyPending or nil
        if not anyPending then print("[Railroader] parked wall: the cars' walls are complete.") end
    end
end

--------------------------------------------------------------------------
-- update(rec, dt) -- from RR_TrainEntity.onTick, after the pose is applied.
--------------------------------------------------------------------------
function ParkedWall.update(rec, dt)
    if not (ParkedWall.enabled and rec and rec.animal and RR.Body) then return end
    -- THE GUARD IS RELAXED FOR THE NETCODE, and NOT relaxing it was defect (M) of the
    -- MP beta: "lean a car on a parked locomotive, hold the throttle, and it creeps
    -- through the hull as if through something very viscous", found by several players.
    --
    -- The wall was not soft. IT WAS NOT THERE. This system was shut twice over on a
    -- connected client -- by the line that used to be here, and again by both of its
    -- call sites living inside RR_TrainEntity.onTick, which returns on its ninth line
    -- when RR_MPClient exists. What the players were pushing through was the SERVER's
    -- engine-phase wall: a chain of invisible rr_collider ANIMALS pinned along the hull
    -- (RR_ServerCollision), built to shove characters out. A car meeting an animal takes
    -- the animal path -- breakingObjects -> IsoAnimal.testCollideWithVehicles ->
    -- hitAnimal -- which answers with a PUSH-BACK on the car. A push-back is a force,
    -- and a force is exactly what you overcome by holding the throttle. So the reported
    -- viscosity was a faithful description of a completely different mechanism.
    --
    -- AND THE WALL BELONGS ON THE CLIENT, not on the server, by the engine's own design:
    -- CarController.java:84-95 wraps Bullet.addVehicle in `if (!GameServer.server)`, so a
    -- dedicated server never puts a car in the physics world at all. Vehicle collision
    -- happens on the machine driving the car; a physics shape anywhere else is inert.
    -- That is what PARKED_COLLISION_DESIGN meant by "it works in MP by construction --
    -- every client builds the shape locally from synced world state". The intent was
    -- right and was never wired up.
    --
    -- The blockers a client places are LOCAL and are meant to be: nothing of ours is
    -- transmitted, the server owns the chunk saves, and the shape only has to exist on
    -- the machine whose Bullet world contains the car. Each client lays its own from the
    -- same synced pose, so they agree without any of them being authoritative.
    if RR.MP and RR.MP.blocked() and not RR.MPClient then return end

    local av = math.abs(rec.speed or (rec.drive and rec.drive.v) or 0)
    if av >= (ParkedWall.V_PARK or 0.05) then
        rec.wallRest = 0
        if rec.wall then teardown(rec) end
        return
    end

    rec.wallRest = (rec.wallRest or 0) + (dt or 0)
    if rec.wallRest < (ParkedWall.SETTLE or 0) then return end

    local pose = rec.lastPose
    if not pose then return end

    -- A CHUNK CAME BACK WITHOUT OUR BLOCKERS (onLoadSquare). Both gates below answer
    -- "has the LOCOMOTIVE moved", which is the wrong question when it is the GROUND that
    -- changed under her -- so the gates are skipped for one pass and the wall is rebuilt
    -- from what is actually there. Cleared here rather than in onLoadSquare so several
    -- squares arriving in one frame cost one rebuild, not one each.
    if ParkedWall._reloadGap then
        ParkedWall._reloadGap = nil
        -- A full teardown rather than just forgetting the wall: the squares that did
        -- NOT stream out still carry our blockers and still hold their claims, and
        -- dropping the record without them would leave both standing while the rebuild
        -- placed a second set beside them. teardown's clear() removes what is there,
        -- un-claims what is not, and is exact either way.
        if rec.wall then teardown(rec) end
    end

    -- CHEAP GATE FIRST. A parked loco re-derives the same pose from the same distance
    -- every tick, so five float compares answer "nothing has moved" for the whole of the
    -- time she is standing there -- which is the entire lifetime of this system. Without
    -- it we would build a ~60-entry table of tables every tick just to discover that.
    local w = rec.wall
    local pdx, pdy = pose.dirX or 0, pose.dirY or -1
    -- ...and the same five floats answer for the CARS: a car's nominal pose is a function
    -- of hers and of the composition, so the count of units is the sixth compare (3.B-2).
    local nUnits = RR.Body.trainUnits(rec)
    if w and w.px == pose.x and w.py == pose.y and w.dx == pdx and w.dy == pdy
       and w.pz == pose.z and w.n == nUnits then
        -- Nothing has moved -- but the GROUND may have arrived since we last looked.
        -- Two table lookups in the case that matters (a settled wall with nothing
        -- outstanding), which is the whole life of this system.
        if w.pending or rec._wallCarsPending or rec._wallGhostRetry then completeWall(rec, dt) end
        return
    end

    -- Animal size is a Java call behind a pcall, i.e. a closure allocation; cache it on
    -- the record the way RR_CabClimate caches _cabSize. It cannot change under us.
    if not rec._wallSize then
        local size = 0.7
        pcall(function() size = rec.animal:getAnimalSize() end)
        rec._wallSize = size
    end
    local tiles = headTiles(rec, pose, 0) or {}
    if #tiles > (ParkedWall.MAX_TILES or 160) then
        -- Latched: without the wall being built the pose gate above never short-circuits,
        -- so an unlatched print here is a line per tick for as long as she stands there --
        -- the one unconditional repeat the v1.0.1 pass went through the tree to delete.
        if not rec._wallRefused then
            rec._wallRefused = true
            print("[Railroader] parked wall: " .. #tiles .. " tiles exceeds MAX_TILES ("
                  .. tostring(ParkedWall.MAX_TILES) .. ") -- refusing to place. Check PAD.")
        end
        return
    end
    rec._wallRefused = nil

    local z = math.floor((pose.z or 0) + 0.001)

    -- SECOND GATE, the exact one: the pose moved but the SQUARES did not. A re-anchor
    -- nudges the pose by a fraction of a tile without changing a single tile of the
    -- footprint, and tearing ~60 objects down and putting them back for that is a lot of
    -- RecalcAllWithNeighbours for no change on the ground. Just re-stamp the pose.
    if w and w.z == z and w.n == nUnits and sameTiles(w.tiles, tiles) then
        w.px, w.py, w.dx, w.dy, w.pz = pose.x, pose.y, pdx, pdy, pose.z
        return
    end

    -- Squares really did change (she was re-anchored, re-railed, or this is the first
    -- wall since she stopped) -- rebuild rather than diff. A parked loco does this
    -- approximately never, so the simple path is the right one.
    --
    -- SECOND CHANCE FOR THE GHOST SWEEP. sweepGhosts runs once, at re-adopt, and can
    -- only read squares that are in a loaded chunk -- so a locomotive adopted the
    -- moment her own chunk streamed in may have left part of a previous session's
    -- wall standing in a neighbour that had not arrived yet. Here she is parked with
    -- a player close enough to be laying a wall, so the neighbourhood is loaded. Runs
    -- only when the earlier sweep actually reported a gap, i.e. approximately never.
    if rec._wallGhostRetry then
        rec._wallGhostRetry = nil
        ParkedWall.sweepGhosts(rec)
    end
    -- The cars' ghosts from an earlier session: sweepGhosts at re-adopt could not see the
    -- cars (RR_Cars had not posed them yet -- no rigid pose, no tiles), so the first park
    -- of a record sweeps their ground once here, before their walls go down (3.B-2).
    if nUnits > 1 and not rec._wallCarsSwept then
        rec._wallCarsSwept = true
        ParkedWall.sweepGhosts(rec)
    end
    if rec.wall or rec.wallCars then teardown(rec) end
    local placed, pending = 0, nil
    for _, t in ipairs(tiles) do
        local ok, unloaded = place(t.x, t.y, z)
        if ok then
            placed = placed + 1
        elseif unloaded then
            -- Owed, not failed: the chunk is not here yet. completeWall comes back for it.
            pending = pending or {}
            pending[#pending + 1] = t
        end
    end
    rec._wallRetry, rec._wallShortSaid = 0, nil
    rec.wall = { z = z, tiles = tiles, placed = placed, pending = pending,
                 px = pose.x, py = pose.y, dx = pdx, dy = pdy, pz = pose.z, n = nUnits }
    rebuilds = rebuilds + 1
    layCars(rec)
    writeWallAt(rec)
    print(string.format(
          "[Railroader] parked wall: %d/%d tiles at z=%d (pad %.2f side / %.2f end, sprite %s)%s",
          placed, #tiles, z, ParkedWall.PAD or 0, ParkedWall.PAD_END or 0,
          tostring(ParkedWall.SPRITE),
          pending and (" -- " .. #pending .. " square(s) not streamed in yet; will finish"
                       .. " them as the chunks arrive") or ""))
end

--------------------------------------------------------------------------
-- drop(rec) -> blockers removed. Take this record's wall down NOW, silently, so the next tick
-- lays it again from what the record is. RR_Cuts calls it on the train at the moment of a
-- split: the train's wall still includes the cars that have just left it, and it must come
-- down before the cut lays its own over the same squares.
--------------------------------------------------------------------------
function ParkedWall.drop(rec)
    if not rec then return 0 end
    return teardown(rec)
end

--------------------------------------------------------------------------
-- onRemove(rec): never leave a wall behind a locomotive that is gone.
--------------------------------------------------------------------------
function ParkedWall.onRemove(rec)
    local n = teardown(rec)
    if n > 0 then
        print("[Railroader] parked wall: removed " .. n .. " blocker(s) with the loco.")
    end
end

--------------------------------------------------------------------------
-- sweepGhosts(rec): clear blockers left by a session that ended while she was parked.
--
-- Deliberately narrow, because removing world objects is not a thing to do on a guess:
-- only squares within the loco's own footprint plus SWEEP_PAD, and only objects carrying
-- our own modData tag. Called on spawn/reacquire, BEFORE the first update lays a fresh
-- wall -- otherwise a ghost and a new blocker would stack on the same square.
--------------------------------------------------------------------------
-- IT CAN ONLY SWEEP WHAT IS LOADED, AND IT USED TO SAY NOTHING ABOUT THE REST.
-- The wall reaches ~13 tiles from the locomotive's centre once SWEEP_PAD is added,
-- so a locomotive parked near a chunk boundary is re-adopted with part of her old
-- wall sitting in a chunk that has not streamed yet: `getGridSquare` returns nil,
-- `clear` finds nothing, and the sweep reported a cheerful zero. Those ghosts then
-- outlive the one shot this sweep ever gets -- there is no second call.
-- Now it counts them, prints them, and arms `rec._wallGhostRetry` so the next wall
-- this locomotive lays sweeps again first, by which time the player standing next
-- to her has certainly streamed the neighbourhood in.
function ParkedWall.sweepGhosts(rec)
    if not (rec and rec.animal and RR.Body) then return 0 end
    local pose = rec.lastPose
    if not pose then
        pose = { x = rec.animal:getX(), y = rec.animal:getY(), z = rec.animal:getZ(),
                 dirX = 0, dirY = -1 }
    end
    if not rec._wallSize then
        local size = 0.7
        pcall(function() size = rec.animal:getAnimalSize() end)
        rec._wallSize = size
    end
    local z = math.floor((pose.z or 0) + 0.001)
    local sweep = ParkedWall.SWEEP_PAD or 0
    local tiles = headTiles(rec, pose, sweep) or {}
    -- ...and every car's padded rectangle, where RR_Cars has posed one (3.B-2)
    local hiS = RR.Body.headIndex(rec)
    for i = 1, RR.Body.trainUnits(rec) do
        local ct = (i ~= hiS) and carTiles(rec, i, sweep) or nil
        if ct then
            for _, t in ipairs(ct) do tiles[#tiles + 1] = t end
        end
    end
    local n, unreachable, kept = 0, 0, 0
    -- WHERE THE LAST WALL REALLY STOOD (WALL_AT above), read ONCE per record: a reload that
    -- put a unit somewhere else left that wall outside every pose-derived square here. What
    -- this pass cannot reach stays in rec._wallSaved (and in the save) for the next pass.
    if rec._wallSaved == nil then rec._wallSaved = readWallAt(rec) or false end
    if rec._wallSaved then
        local still = nil
        for _, t in ipairs(rec._wallSaved) do
            if liveTiles[key3(t.x, t.y, t.z)] then
                kept = kept + 1
            else
                local removed, missed = clear(t.x, t.y, t.z)
                n = n + removed
                if missed > 0 then
                    unreachable = unreachable + missed
                    still = still or {}
                    still[#still + 1] = t
                end
            end
        end
        rec._wallSaved = still or false
        if not still then writeWallAt(rec) end
    end
    for _, t in ipairs(tiles) do
        -- NEVER take down a blocker THIS session is holding. The sweep used to run only
        -- at re-adopt, where nothing is claimed yet, so it could clear the whole padded
        -- region unconditionally. It is now also the completion pass (see completeWall),
        -- i.e. it runs while a wall STANDS -- and an unconditional clear there would
        -- demolish the wall it was called to finish AND un-claim its squares, which is
        -- precisely how a blocker turns into a visible white post (see claim()).
        if liveTiles[key3(t.x, t.y, z)] then
            kept = kept + 1
        else
            local removed, missed = clear(t.x, t.y, z)
            n = n + removed
            unreachable = unreachable + missed
        end
    end
    rec._wallGhostRetry = unreachable > 0 or nil
    if n > 0 or unreachable > 0 then
        -- SAID ONCE PER STATE, not once per pass. This is now called on a timer while
        -- the neighbourhood streams in, and an unchanged line every second is the one
        -- unconditional repeat the v1.0.1 pass went through the tree to delete.
        local msg = string.format(
              "[Railroader] parked wall: swept %d leftover blocker(s) from an earlier"
              .. " session; %d of %d square(s) were not loaded%s",
              n, unreachable, #tiles,
              unreachable > 0 and " -- will sweep again as the chunks arrive." or ".")
        if msg ~= rec._wallSweepSaid then
            rec._wallSweepSaid = msg
            print(msg)
        end
    else
        rec._wallSweepSaid = nil
    end
    return n
end

--------------------------------------------------------------------------
-- sweepAround([r]) -> n: console. Remove every blocker of ours within r tiles (default 20) of the
-- player that this session does NOT hold -- the leftovers of a save made before walls were saved
-- (rrWallAt, 2026-10-12), which no pose and no saved list can point at any more.
--------------------------------------------------------------------------
function ParkedWall.sweepAround(r)
    r = math.floor(tonumber(r) or 20)
    local p = getPlayer()
    if not p then return 0 end
    local px, py, pz = math.floor(p:getX()), math.floor(p:getY()), math.floor(p:getZ())
    local n = 0
    for x = px - r, px + r do
        for y = py - r, py + r do
            if not liveTiles[key3(x, y, pz)] then n = n + (clear(x, y, pz)) end
        end
    end
    print("[Railroader] parked wall: sweepAround(" .. r .. ") removed " .. n .. " unclaimed blocker(s).")
    return n
end

--------------------------------------------------------------------------
-- report(): the console instrument. Prints what the wall IS, not what it should be --
-- it re-reads every square rather than trusting our own bookkeeping, because the whole
-- class of bug here is our record and the world disagreeing.
--------------------------------------------------------------------------
function ParkedWall.report()
    print("[Railroader] --- parked wall ---")
    print(string.format(
          "  enabled=%s hide=%s sprite=%s pad=%.2f side / %.2f end  vPark=%.3f settle=%.1f",
          tostring(ParkedWall.enabled), tostring(ParkedWall.HIDE),
          tostring(ParkedWall.SPRITE), ParkedWall.PAD or 0, ParkedWall.PAD_END or 0,
          ParkedWall.V_PARK or 0, ParkedWall.SETTLE or 0))
    -- The instrument has to say which of the two modes it is in, because the whole of
    -- defect (M) was a wall that did not exist and read as a wall that was too soft.
    -- Printing a bare "BLOCKED" while the netcode runs would say the opposite of the
    -- truth now, and that is how a report becomes the thing that hides the bug.
    if RR.MPClient then
        print(string.format("  keep-last=%s: blockers moved behind a server object %d time(s) (phase 9a: wire indices); blockers seen carrying a fluid container: %d",
              tostring(ParkedWall.KEEP_LAST), ParkedWall.reorders or 0, ParkedWall.fluidSeen or 0))
        -- every live blocker, looked at NOW: one carrying a fluid container is the 9a defect
        local nWet = 0
        for k in pairs(liveTiles) do
            local x, y, z = k:match("^(-?%d+),(-?%d+),(-?%d+)$")
            local sq = x and getCell():getGridSquare(tonumber(x), tonumber(y), tonumber(z))
            local objs = sq and sq:getObjects()
            if objs then
                for i = 0, objs:size() - 1 do
                    local o = objs:get(i)
                    local tagged = false
                    pcall(function() tagged = o:hasModData() and o:getModData()[TAG] == true end)
                    if tagged and ParkedWall.checkFluid(o, "report") then nWet = nWet + 1 end
                end
            end
        end
        print(string.format("  blockers found carrying a fluid container just now: %d (each said once above)", nWet))
        print("  mode: CONNECTED CLIENT -- this machine lays its own blockers, locally."
              .. " (A dedicated server has no vehicle physics at all: CarController"
              .. " wraps Bullet.addVehicle in `if (!GameServer.server)`.)")
    elseif RR.MP and RR.MP.blocked() then
        print("  MP guard: BLOCKED (nothing is placed)")
    end
    -- The claimed-square index, which is what LoadGridsquare keys off. It must fall back to
    -- 0 the moment she moves; anything left here is a wall nobody is holding.
    print("  claimed squares (liveCount): " .. liveCount)
    -- THE SPRITES ON THE GROUND, read off the blockers themselves (Task 3.G spike): the knob
    -- says what the NEXT wall gets, an adopted blocker keeps whatever it was laid with. And
    -- whether our own tile is registered at all -- a tiledef needs a GAME RESTART, and an
    -- unknown name gives an object with no sprite, i.e. no PhysicsShape and no wall.
    local bySprite, nSpr = {}, 0
    for k in pairs(liveTiles) do
        local x, y, z = k:match("^(-?%d+),(-?%d+),(-?%d+)$")
        local objs = tagged(x and squareAt(tonumber(x), tonumber(y), tonumber(z)))
        if objs then
            for _, o in ipairs(objs) do
                local nm = "?"
                pcall(function() nm = tostring(o:getSpriteName()) end)
                bySprite[nm] = (bySprite[nm] or 0) + 1
                nSpr = nSpr + 1
            end
        end
    end
    local parts = {}
    for nm, c in pairs(bySprite) do parts[#parts + 1] = nm .. " x" .. c end
    local ownOk, ownShape = false, "?"
    pcall(function()
        local spr = getSprite(ParkedWall.OWN_SPRITE)
        ownOk = spr ~= nil and spr:getName() == ParkedWall.OWN_SPRITE
        if ownOk then ownShape = tostring(spr:getProperties():get("PhysicsShape")) end
    end)
    print(string.format("  blockers on the ground by sprite: %s  | own tile %s %s (PhysicsShape=%s)",
          nSpr > 0 and table.concat(parts, ", ") or "none", tostring(ParkedWall.OWN_SPRITE),
          ownOk and "registered" or "NOT REGISTERED (restart the game)", ownShape))
    owedTable()
    print(string.format("  owed squares (a blocker left on ground that was not loaded, taken off when it loads): %s now,"
          .. " %d owed and %d swept this session  (OWED=%s)", tostring(owedCount or 0), ParkedWall.owedStats.owed,
          ParkedWall.owedStats.swept, tostring(ParkedWall.OWED)))
    -- REBUILDS, and the rate since the last time this was asked. A wall is built ONCE when
    -- she comes to rest; anything above that is ~60 AddTileObject calls per rebuild, each
    -- recalculating 27 squares and clearing every player's LOS cache -- which is what a
    -- frame-rate complaint about a stationary locomotive looks like from the inside.
    local nowMs = 0
    pcall(function() nowMs = getTimestampMs() end)
    if rebuildMark > 0 and nowMs > rebuildMark then
        rebuildRate = (rebuilds - rebuildLast) * 1000 / (nowMs - rebuildMark)
    end
    rebuildMark, rebuildLast = nowMs, rebuilds
    print(string.format("  wall rebuilds: %d total, %.1f/s since the last report"
          .. "  <- parked and settled this MUST be 0.0/s", rebuilds, rebuildRate))
    -- every record with bodies, trains and standing cuts alike (RR_Body.records)
    local recs = RR.Body.records()
    local n = 0
    for _, rec in pairs(recs) do
        n = n + 1
        local av = math.abs(rec.speed or 0)
        local live = 0
        if rec.wall then
            for _, t in ipairs(rec.wall.tiles) do
                if tagged(squareAt(t.x, t.y, rec.wall.z)) then live = live + 1 end
            end
        end
        print(string.format("  %s #%d: |v|=%.3f rest=%.1fs wall=%s planned=%d live=%d",
              rec.isCut and ("cut " .. tostring(rec.id)) or "loco", n, av, rec.wallRest or 0,
              rec.wall and "UP" or "down",
              rec.wall and #rec.wall.tiles or 0, live))
        if rec.wall and live ~= #rec.wall.tiles then
            print("    MISMATCH: the world does not carry every tile we think it does.")
        end
        -- WHAT IS STILL OWED. Both numbers must fall to zero within a second or two of
        -- walking up to her; either one stuck above zero while you stand beside her is
        -- the 2026-08-26 defect (see completeWall) rather than a chunk still arriving.
        local pendN = (rec.wall and rec.wall.pending and #rec.wall.pending) or 0
        if pendN > 0 or rec._wallGhostRetry then
            print(string.format("    outstanding: %d tile(s) waiting on a chunk, ghost"
                  .. " re-sweep %s (retry every %.1fs)", pendN,
                  rec._wallGhostRetry and "ARMED" or "clear",
                  ParkedWall.RETRY_EVERY or 0))
        end
        -- HOW FAR THE WALL ACTUALLY REACHES, against the two lines it could be aimed at.
        -- This is the number the first three tuning rounds were missing: "the car noses in"
        -- and "the blocker is 0.6 tiles short" look identical from outside the game, and
        -- only the second one says how much to add. Measured off the blockers themselves,
        -- in the body frame, so it answers for the nose and the flank separately.
        if rec.wallCars then
            local units, planned, live = 0, 0, 0
            for _, cw in pairs(rec.wallCars) do
                units = units + 1
                planned = planned + #cw.tiles
                for _, t in ipairs(cw.tiles) do
                    if tagged(squareAt(t.x, t.y, cw.z)) then live = live + 1 end
                end
            end
            print(string.format("    cars: %d unit(s) walled, planned=%d live=%d%s", units, planned, live,
                  (planned ~= live) and "  MISMATCH" or ""))
        elseif rec.wall and RR.Body.trainUnits(rec) > 1 then
            print("    cars: NOT walled (RR.ParkedWall.CARS=" .. tostring(ParkedWall.CARS) .. ")")
        end
        if rec.wall and rec.lastPose and RR.Body and not rec.isCut then
            local size = rec._wallSize or 0.7
            local bboxL, bboxW = RR.Body.extents(size)
            local hullL, hullW = RR.Body.hullExtents(size)
            local maxU, maxW = 0, 0
            for _, t in ipairs(rec.wall.tiles) do
                local u, w = RR.Body.toLocal(rec.lastPose, t.x + 0.5, t.y + 0.5)
                if math.abs(u) > maxU then maxU = math.abs(u) end
                if math.abs(w) > maxW then maxW = math.abs(w) end
            end
            print(string.format(
                  "    along: wall %.2f | carbody %.2f | coupler (bbox) %.2f  -> %+.2f vs coupler",
                  maxU, hullL * 0.5, bboxL * 0.5, maxU - bboxL * 0.5))
            print(string.format(
                  "    across: wall %.2f | hull %.2f | bbox %.2f  -> %+.2f vs hull",
                  maxW, hullW * 0.5, bboxW * 0.5, maxW - hullW * 0.5))
            print("    (negative = the blocker sits INSIDE that line; a car will nose in by"
                  .. " roughly that much, less the shape's own radius)")
        end
    end
    if n == 0 then print("  no active locomotives and no standing cuts") end
end

--------------------------------------------------------------------------
-- redress(): re-apply HIDE to every blocker standing right now.
--
-- The console knob is the point: `RR.ParkedWall.HIDE = false; RR.ParkedWall.redress()`
-- shows the wall where it actually is, which is the only way to look at coverage without
-- driving away and parking again.
--------------------------------------------------------------------------
function ParkedWall.redress()
    local n = 0
    for k in pairs(liveTiles) do
        local sx, sy, sz = string.match(k, "^(-?%d+),(-?%d+),(-?%d+)$")
        local found = tagged(squareAt(tonumber(sx), tonumber(sy), tonumber(sz)))
        if found then
            for _, o in ipairs(found) do dress(o); n = n + 1 end
        end
    end
    print("[Railroader] parked wall: re-dressed " .. n .. " blocker(s) (hide="
          .. tostring(ParkedWall.HIDE) .. ")")
    return n
end

--------------------------------------------------------------------------
-- rebuild(): drop every wall standing now so the next tick lays a fresh one.
--
-- Without this, PAD / PAD_END / SPRITE changed from the console do NOTHING until the
-- locomotive is driven away and parked again: `update` short-circuits on an unchanged
-- pose long before it looks at the knobs. Three tuning rounds went past before that was
-- obvious, which is exactly the sort of thing a console helper is for.
--------------------------------------------------------------------------
function ParkedWall.rebuild()
    local recs = RR.Body.records()
    local n = 0
    for _, rec in pairs(recs) do
        n = n + teardown(rec)
        rec._wallSize = nil
    end
    print("[Railroader] parked wall: dropped " .. n
          .. " blocker(s); the next tick re-lays with the current knobs.")
    return n
end

--------------------------------------------------------------------------
-- setSprite("own" | "vanilla" | <tile name>): the Task 3.G spike's A/B, in one line.
-- Sets ParkedWall.SPRITE and rebuilds, so every standing wall is re-laid with it (a
-- blocker already standing is ADOPTED by place() whatever its sprite, which is why the
-- rebuild is not optional). Session-only, like every knob: a reload is back on SPRITE.
--------------------------------------------------------------------------
function ParkedWall.setSprite(which)
    local name = which
    if which == "own" then name = ParkedWall.OWN_SPRITE
    elseif which == "vanilla" or which == nil then name = ParkedWall.VANILLA_SPRITE end
    ParkedWall.SPRITE = name
    print("[Railroader] parked wall: sprite -> " .. tostring(name))
    return ParkedWall.rebuild()
end

--------------------------------------------------------------------------
-- onLoadSquare(sq): re-hide a blocker whose chunk has streamed back in.
--
-- `doRender` is render state and is NOT serialized (like alpha, and unlike the sprite),
-- and `IsoObject.reset()` puts it back to true when the object comes out of the pool. So a
-- square that unloads and returns hands us a blocker that DRAWS -- a white post on the
-- rails, which is exactly the symptom this whole knob exists to prevent. Nothing else
-- notices: `update` has the wall marked UP and its pose gates short-circuit, so without
-- this event the wall silently becomes visible and stays that way.
--
-- Cheap by construction: no locomotive is parked almost all of the time, and that case
-- costs one integer compare (see `liveCount` -- and do NOT write it back as `next(t) == nil`,
-- which is a nil call in Kahlua). Only a square we actually claim is ever scanned for
-- objects. Same shape as RR_SwitchPlace.onLoadSquare, which pays an index lookup before it
-- touches anything.
--------------------------------------------------------------------------
function ParkedWall.onLoadSquare(sq)
    if liveCount == 0 and not (owedCount and owedCount > 0) then return end
    if not sq then return end
    local k = key3(math.floor(sq:getX()), math.floor(sq:getY()), math.floor(sq:getZ()))
    -- (an owed square is never also claimed: claim() takes the debt back first)
    if owedCount and owedCount > 0 then
        local ow = owedTable()
        if ow and ow[k] then
            local found = tagged(sq)
            local left = 0
            for _, o in ipairs(found or {}) do
                if RR.WorldObj.remove(sq, o) then
                    ParkedWall.owedStats.swept = ParkedWall.owedStats.swept + 1
                else
                    left = left + 1
                end
            end
            if left == 0 then unowe(k) end
            return
        end
        -- not owed: a square some wall holds goes on below and is hidden again (2026-10-26: the
        -- return stood here, so with ANY debt in the save a standing train's blockers came back
        -- drawn after their chunk streamed out and in -- white posts inside her and her cars)
    end
    if not liveTiles[k] then return end
    local found = tagged(sq)
    if not found then
        -- A SQUARE WE CLAIM CAME BACK WITHOUT OUR BLOCKER ON IT. In singleplayer this
        -- does not happen -- the object is in the chunk we saved. On a connected client
        -- it is the normal case: our blockers are local, the SERVER owns the chunk, and
        -- a square that streams out and back arrives as the server has it, i.e. empty.
        -- Without this the wall would silently die on the first stream cycle and stay
        -- dead, because update()'s pose gate short-circuits on an unchanged pose and
        -- would never look at the ground again -- exactly the class of failure the
        -- 2026-08-14 ghost-sweep pass fixed from the other direction.
        liveTiles[k] = nil
        liveCount = liveCount - 1
        ParkedWall._reloadGap = true    -- update() rebuilds instead of trusting its gates
        return
    end
    for _, o in ipairs(found) do dress(o) end
end

if RR and RR.EventGate then RR.EventGate.onSquare("ParkedWall", ParkedWall.onLoadSquare) else Events.LoadGridsquare.Add(ParkedWall.onLoadSquare) end

--------------------------------------------------------------------------
-- OUR BLOCKERS STAND LAST ON THEIR SQUARE (Task 3.F phase 9a, 2026-10-15). On a connected client
-- these blockers are LOCAL -- nobody else has them -- while a square's objects are addressed BY
-- INDEX on the wire: ContainerID (a container: square, the object's index in its list, the
-- container's index -- ContainerID.java:130/427) and transmitRemoveItemFromSquareOnClients (a
-- removal). The server lays objects under a standing car too -- a boxcar's hold sections, the floor
-- markers a step's sound comes from, a caboose's containers -- and one arriving AFTER our blocker sat
-- one index further on this client than on the server: an item put into it addressed another object,
-- and a removal by the server's index took OUR blocker off instead. So whenever a foreign object is
-- added to a square we hold, our blockers are moved back to the END of its list -- in the list
-- itself (PZArrayList.remove(Object) / add), not by RemoveTileObject + AddTileObject: the square's
-- set of objects is unchanged, so its properties and physics need no recalculation (27 squares and
-- every player's LOS cache, each time). Singleplayer has no wire and is left alone.
-- Knob ParkedWall.KEEP_LAST (false = the old order, for an A/B); ParkedWall.reorders counts the moves.
--------------------------------------------------------------------------
ParkedWall.KEEP_LAST = true
ParkedWall.reorders = 0
-- checkFluid(o, when): THE INSTRUMENT (9a, owner 2026-10-15: a caboose's sink offered a second "Water (Water
-- tank)" whose icon was THIS blocker's sprite -- a blocker carrying a FluidContainer). Said once per object.
ParkedWall.fluidSeen = 0
function ParkedWall.checkFluid(o, when)
    local has = false
    pcall(function() has = o:hasComponent(ComponentType.FluidContainer) end)
    if not has or (o:getModData() or {}).rrWallFluidSaid then return false end
    pcall(function() o:getModData().rrWallFluidSaid = true end)
    ParkedWall.fluidSeen = ParkedWall.fluidSeen + 1
    local sq = o:getSquare()
    print(string.format("[Railroader] parked wall: FAULT -- a blocker CARRIES A FLUID CONTAINER (%s) at %s,%s idx %s -- %s",
        tostring(when), sq and tostring(sq:getX()) or "?", sq and tostring(sq:getY()) or "?",
        sq and tostring(sq:getObjects():indexOf(o)) or "?", tostring(o)))
    return true
end
local function oursObj(o)
    local yes = false
    pcall(function()
        if o and o:hasModData() then yes = o:getModData()[TAG] == true end
    end)
    return yes
end
-- keepLast(sq) -> how many blockers were moved to the end (0 = already last)
function ParkedWall.keepLast(sq)
    local objs = sq and sq:getObjects()
    if not objs then return 0 end
    local mine, foreignAfter = {}, false
    for k = 0, objs:size() - 1 do
        local o = objs:get(k)
        if oursObj(o) then mine[#mine + 1] = o
        elseif #mine > 0 then foreignAfter = true end
    end
    if not foreignAfter then return 0 end
    for _, o in ipairs(mine) do objs:remove(o) end
    for _, o in ipairs(mine) do objs:add(o) end
    for _, o in ipairs(mine) do ParkedWall.checkFluid(o, "reordered") end
    ParkedWall.reorders = ParkedWall.reorders + 1
    return #mine
end
function ParkedWall.onObjectAdded(o)
    if not (ParkedWall.KEEP_LAST and RR.MPClient) or liveCount == 0 or not o then return end
    if oursObj(o) then return end
    local sq
    pcall(function() sq = o:getSquare() end)
    if not sq or not liveTiles[key3(sq:getX(), sq:getY(), sq:getZ())] then return end
    pcall(ParkedWall.keepLast, sq)
end
Events.OnObjectAdded.Add(ParkedWall.onObjectAdded)

RR = RR or {}
if not (RR and RR.WorldObj) then require("Railroader/RR_WorldObj") end   -- stale-handle-safe removal
RR.ParkedWall = ParkedWall

-- The banner used to end "NOT yet verified in game", and it was still saying that after
-- the car had been seen stopping (2026-08-13) -- so it was the wrong thing to trust and
-- the right thing to correct. What IS verified: the car stops (2026-08-13), and the wall
-- stays invisible across a save reload and a chunk unload (2026-08-14). What is NOT, and
-- is in the header: how wide the native `Tree` shape really is, and whether it reads as a
-- CRASH to the car or merely as a wall.
print("[Railroader] RR_ParkedWall.lua: loaded OK (Task 2.L -- sprite "
      .. tostring(ParkedWall.SPRITE) .. ", in-game 2026-08-13/14).")
return ParkedWall
