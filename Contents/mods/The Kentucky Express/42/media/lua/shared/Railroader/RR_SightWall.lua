--***********************************************************************
-- Railroader / RR_SightWall -- A STANDING CAR, AND A PARKED EMPTY LOCOMOTIVE, BLOCK SIGHT LIKE A
-- HOUSE WALL (owner, 2026-10-06: "make it so the hero -- and the zombies -- cannot see what is
-- behind a car, and from inside a car cannot see through its walls, as with vanilla buildings;
-- and the locomotive too"). CODE ONLY, NOT YET IN GAME.
--
-- PURE: the plan, the bookkeeping and the push-out. The adapters lay the objects:
--   client/Railroader/RR_SightWallClient.lua  -- singleplayer lays them; a connected client only
--                                                hides the server's and plans (for the push-out)
--   server/Railroader/RR_ServerSightWall.lua  -- a dedicated server / co-op host lays them
--
-- THE ENGINE'S RULE, AND WHY THIS IS THE ONLY LEVER. Who sees which square is computed natively
-- (LightingJNI) from square flags; IsoGridSquare.CalculateVisionBlocked (:7403) treats an edge
-- carrying collideW / collideN as opaque. There is no Lua hook in that computation. And a ZOMBIE
-- HAS NO SIGHT TEST OF ITS OWN: IsoPlayer (:5740-5767) calls TestZombieSpotPlayer only for a
-- zombie on a square the PLAYER could see (couldSee), and a server asks ServerLOS, which is the
-- same computation over the server's own squares. So a wall the player cannot see through is a
-- wall the zombie behind it cannot see him through. Hearing is untouched: a shot, the horn, a
-- sprint still carry.
--
-- THE CARRIERS ARE SPIKE S2b's, proven in game 2026-09-14 (docs/ROLLING_STOCK_DESIGN.md §8.6):
-- crafted_02_114 carries only collideW, crafted_02_122 only collideN; laid round a rectangle by
-- RR_Body.rectTiles + perimeterEdges they were airtight at every heading, one room inside, and
-- "outside visible only through the doorway, as from a house". The same flags hold a body in
-- and out, so the wall is also a wall to walk against -- which is what decides its SHAPE below.
--
-- ONLY WHILE STANDING. Every lay and lift is AddTileObject / RemoveTileObject, i.e.
-- RecalcAllWithNeighbours over 27 squares and every player's LOS cache cleared; S2b measured
-- 51 objects in 3 ms. That is a price per STOP, never per tile of travel, so a moving train is
-- transparent as before (nobody walks a car's deck at speed anyway). SETTLE (1 s, the parked
-- wall's) keeps a stop at a switch from laying and lifting a train's walls in one breath.
--
-- THE LOCOMOTIVE ONLY WHILE NOBODY IS ABOARD. Her driver sits INSIDE her rectangle; walled in,
-- he would see nothing out of a cab that has windows. So she is walled only when her cab is
-- empty, and the walls go the tick somebody takes a seat.
--
-- THE SHAPE, AND THE TWO WAYS A TILE STAIRCASE CAN GO WRONG. Walls lie on tile edges, so round a
-- car at 45 degrees the outline is a staircase up to EXT = 0.5(|fx|+|fy|) (0.707) off the true
-- line, in or out.
--   * Cut INTO a boxcar's deck and a man standing there is outside the room his car is: he could
--     be shut off from the doorway. So a car with an interior encloses every tile a body's CENTRE
--     can reach on the deck: half-width (halfWid - BODY_R) + EXT, length (walk half - BODY_R) + EXT.
--   * Stand OUT past the hull and a man pressed against the plating when she stops is on an
--     enclosed tile, i.e. walled in with her. The push-out below (trainEject's last pass) takes
--     anybody on an enclosed tile who is not aboard to the first open tile beside it, once; after
--     that the engine's own wall keeps him out like a house wall.
--   * The ENDS never pass a sill (half-length hh - EXT): a coupled joint stays a walkable gap,
--     which is an owner decision of 3.B-2 part 1. A boxcar still encloses all its free floor --
--     the crates stand in the last 1.3 tiles of each end.
--   * A unit with no interior (the locomotive, the dummy box) is the hull rectangle, S2b's.
--   * An END-DOOR car (the caboose, Task 3.F phase 3, owner 2026-10-08: "only the cabin") is walled
--     round its CABIN: half-width (halfWid - BODY_R) + EXT, half-length halfway through the end
--     wall's thickness. Its platforms and stairs are OUTSIDE the wall and are walked on, and a tile
--     staircase cannot fit the 0.65 tiles between the cabin's floor and the platform's (it spans
--     2*EXT >= 1.0) -- so an edge that would cross a WALKING ZONE (RR_CarInterior.zoneRects: the
--     platforms, the stairs, and an end doorway while its door is passable) is never laid
--     (edgeCrossesWalk). Walking is never blocked; the price is that the wall may leak at the ends.
--     The cabin-only room (below) is unaffected: cut flags do not stop a walker.
--
-- PHASE 6 (Task 3.F, owner 2026-10-13; CODE ONLY, NOT YET IN GAME): THE CABOOSE'S WINDOWS ARE GLASS,
-- AND ITS ENDS ARE FITTED. Spike S-CB2 (read in the decompile and the live jar, §16.10):
--   * GLASS. CalculateVisionBlocked (:7466-7481) lets sight across a collideW edge whose square also
--     carries transparentW; isWallTo, CalculateCollide and the native pathfinder never read
--     transparentW. walls_special_01_0 / _1 are WallWTrans / WallNTrans + CantClimb and nothing else
--     (no material, no scrap, no window, no hoppable) -- a wall to walk against that the eye sees
--     through, and that nobody climbs (IsoPlayer.canClimbOverWall and the path bit both refuse on
--     CantClimb). Kinds gW / gN. One edge per window per side: the side edge whose projection along
--     the car overlaps that window most (windowEdges). The cupola is not counted (owner): sight in
--     PZ is two-dimensional.
--   * THE TRAP: RecalcProperties (:7691-7763) UNSETS transparentW on a square that also carries a
--     cutW without transparency -- i.e. the room's own cW tile on the same edge would make the glass
--     opaque, and the caboose's side edges are the room's side edges (both half-widths are
--     halfWid - BODY_R + EXT). So no cW/cN is laid on a glass edge: the glass carries cutW itself,
--     and IsoRegions reads cutW as the room's wall whatever its transparency.
--   * THE ENDS (fitEnds): an edge that falls inside FURNITURE (grown by BODY_R -- no body's centre is
--     ever there) does not stop a walker, so it no longer counts as crossing the cabin; and the tiles
--     near each end are toggled one at a time while that strictly reduces the edges that would cross
--     a walking zone. Measured over 40 sub-tile offsets, doors shut: open end edges at 45 degrees
--     8.8 -> 3.8, at 0/90 2.2 -> 1.6. The rest cannot be closed by tile edges without stopping him
--     (the 0.65-tile band between the cabin floor and the platform).
--
-- DOORWAYS. An edge facing a door's side whose midpoint lies within the doorway's span is left
-- open while that door is passable (RR_CarDoor.passable -- the walking rule's own test, so you
-- see out exactly where you can step out). Tiles owning an open edge are not pushed out of: that
-- is the man at the open doorway about to climb in.
--
-- MULTIPLAYER: THE SERVER LAYS THEM AND TRANSMITS THEM; IT LIFTS THEM BY COMMAND, NEVER BY INDEX.
-- A square's objects are addressed by index on the wire (RemoveItemFromSquarePacket), and a
-- connected client keeps objects of its own on the same squares (RR_ParkedWall's blockers are
-- client-local by design), so an index the server names may be another object on a client --
-- the removal would take a parked-wall blocker and leave our wall standing. Each client removes
-- ours by TAG from the server's list instead.
--------------------------------------------------------------------------

RR = RR or {}
local SW = {}
RR.SightWall = SW

SW.enabled = true      -- false lifts every wall
SW.LOCO    = true      -- the parked, empty locomotive
SW.CARS    = true      -- every car, standing in a train or a cut
-- AN END-DOOR CAR (the caboose) IS WALLED ONLY WHILE SOMEBODY IS ON IT (owner, 2026-10-09). Shut, its
-- walls hide the cabin's squares from a man outside, and the engine draws an unseen square as fog --
-- under a boxcar the hull covers every one of them, but under a caboose's open platforms the ground
-- shows through and came out DARK. With nobody aboard there is nobody to hide: the walls are not laid
-- (nor the room, since 2026-10-10 -- see SW.ROOM_EMPTY). SW.peopleOn(id) -> true if anyone stands on the car with that animal
-- id; each process binds it (RR_SightWallClient: the local player; RR_ServerSightWall: the deck
-- latch). Unbound = always walled, the old rule. Knob: SW.END_EMPTY = true walls an empty one again.
SW.END_EMPTY = false
-- A SIDE-DOOR CAR (the boxcar) THE SAME (owner, 2026-10-19: "dark tiles under the boxcars -- the whole
-- car with both doors shut, part of it with one open, none with both open"). The enclosure takes every
-- tile a body's CENTRE can reach on the deck, so its tiles stand past the plating (a sliver on a
-- straight, triangles up to EXT 0.707 at 45 degrees) and drew as fog to everyone outside; an open
-- doorway let sight in, which is why the shadow followed the doors. The engine's seen flags cannot be
-- written from Lua (LightingJNI's setters throw), so the only cure is not to enclose: an empty boxcar
-- is walled no more, and no longer hides what stands behind it. Knob: SW.CAR_EMPTY = true walls it again.
SW.CAR_EMPTY = false
SW.HULL_IN = true      -- a unit with no interior (her, the dummy box): enclose only tiles wholly under the hull
SW.peopleOn = nil
local function endWalled(u)
    -- the knob that applies is the car's own kind's: END_EMPTY for an end-door car, CAR_EMPTY otherwise
    local Int = RR.CarInterior
    local geo = Int and Int.geom and u and u.kind and Int.geom(u.kind) or nil
    local isEnd = geo ~= nil and Int.isEnd ~= nil and Int.isEnd(geo)
    if (isEnd and SW.END_EMPTY) or ((not isEnd) and SW.CAR_EMPTY) or not SW.peopleOn then return true end
    local ok, on = pcall(SW.peopleOn, u and u.id)
    return (ok and on) and true or false
end
SW.endWalled = endWalled
local function roomWanted(u)
    if not SW.ROOM then return false end
    if SW.ROOM_EMPTY then return true end
    if not SW.peopleOn then return false end
    local ok, on = pcall(SW.peopleOn, u and u.id)
    return (ok and on) and true or false
end
SW.roomWanted = roomWanted
SW.EJECT   = true      -- the push-out off enclosed tiles (trainEject's last pass)
SW.WINDOWS = true      -- phase 6: a kind's `windows` are glass (false = opaque, the phase-5 wall)
SW.END_FIT = true      -- phase 6: the furniture rule and the end-tile fit (false = the phase-3 ends)
-- THE ROOF'S RAIN COVER (owner, 2026-11-04, a screenshot under Viewpoint: snow on the cabinet tops
-- inside a manned caboose). The snow was ON OUR ROOF: FBORenderSnow.gridSquareIsSnow and Viewpoint's
-- FloorDecals.snowFloor draw snow on any square with solidfloor + exterior, no room, not in a room, not
-- water -- and the roof square (kind R, z+1) is all of that, since exterior = roomId == -1 and no
-- haveRoof (IsoGridSquare.RecalcProperties). haveRoof comes only from a RAIN-BLOCKING tile ABOVE
-- (IsoCell.checkHaveRoof: solidfloor or BlockRain at a higher z), so kind B is our textureless tile
-- rr_caboose_01_20, BlockRain and nothing else, at z+2 over every roof tile -- itself no solidfloor, so no
-- snow there -- and SW.roofCheck runs checkHaveRoof after a roof or cover is laid (AddTileObject does not;
-- RemoveTileObject does, so lifting either recomputes the column by itself). Costs: haveRoof is written
-- into the chunk header, true only while our objects stand (their removal clears it); the ground under
-- the car loses `exterior` with it (it is in our room anyway). false = no cover (the snow comes back).
SW.ROOF_RAIN = true
-- above(side): a kind laid on a square that may not exist yet (built with createNewGridSquare)
function SW.above(side) return side == "R" or side == "B" end
-- roofCheck(sq): after a roof (R) or its cover (B) is laid -- the engine's own roof recompute for the column
SW.roofChecks = 0
function SW.roofCheck(sq)
    if not (sq and getCell) then return end
    local cell = getCell()
    if not (cell and cell.checkHaveRoof) then return end
    local ok = pcall(function() cell:checkHaveRoof(sq:getX(), sq:getY()) end)
    if ok then SW.roofChecks = SW.roofChecks + 1 end
end

SW.C = {
    SETTLE     = 1.0,    -- s standing before the walls go up
    V_PARK     = 0.05,   -- m/s: slower than this is standing (RR_ParkedWall.V_PARK)
    PAD_W      = 0.0,    -- tiles added to the planned half-width (knob; may be negative)
    PAD_L      = 0.0,    -- tiles added to the planned half-length
    DOOR_SLACK = 0.0,    -- tiles past a doorway's jambs an edge midpoint still opens with it
    RETRY      = 1.0,    -- s between attempts at walls whose square was not there (unloaded/a car)
    IDLE       = 2.0,    -- s between reconciles when nothing changed (a record that went away)
    MAX        = 3000,   -- a runaway guard per process
    OUT_STEP   = 0.05,   -- the push-out's search step, tiles
    OUT_MAX    = 3.0,    -- ...and how far it searches
    OUT_CLEAR  = 0.05,   -- how far past the tile line a pushed body lands
    WIN_PAD    = 0.0,    -- tiles added to each end of a window span (knob)
    WIN_MIN    = 0.10,   -- the least overlap (tiles, along the car) an edge needs to be a window's glass
    FIT_BAND   = 1.0,    -- the end fit looks at tiles whose centre lies past halfLen - FIT_BAND
    FIT_PASSES = 4,      -- ...and makes at most this many passes over them
}

SW.VANILLA_SPRITE = { W = "crafted_02_114", N = "crafted_02_122",
              -- the ROOM (part XV): a cut-only wall IsoRegions reads, and a roof one level up
              cW = "location_community_medical_01_148", cN = "location_community_medical_01_145",
              R = "industry_01_37",
              -- GLASS (phase 6, spike S-CB2): WallWTrans / WallNTrans + CantClimb -- a wall to walk
              -- against, transparent to sight, not climbable. Also the room's cut on that edge.
              gW = "walls_special_01_0", gN = "walls_special_01_1",
              -- the roof's RAIN COVER (2026-11-04): no vanilla sprite carries BlockRain alone, so the
              -- "vanilla" row keeps our tile -- the knob has nothing to switch here
              B = "rr_caboose_01_20" }
-- OUR OWN TEXTURELESS TILES (Task 3.G, 2026-10-29; CODE ONLY, NOT YET IN GAME -- a GAME RESTART, new
-- tiles). A 3D renderer (Project Viewpoint) meshes every square object without asking getDoRender(),
-- so the vanilla sprites above are DRAWN there: the boxcar's roof as a grating, the caboose's walls,
-- the flat sprites along a parked locomotive's flank. The parked wall's spike (tile 10) proved a tile
-- with no texture is not drawn. Indices 11..17 of rr_caboose_01 (tools/make_caboose_tiles.py), each
-- EXACTLY its vanilla sprite's properties (re-read off the merged tiledefs), the roof less diamondFloor
-- and FootstepMaterial (render shape / a walker's step, neither reachable on a roof). The flags --
-- and with them the RecalcProperties trap on a glass edge (no cW/cN there, see the header) -- are
-- identical. THE DEFAULT since 2026-10-29 (owner, after section 5c sections 1-3 passed in game: singleplayer,
-- iso and Viewpoint); the vanilla sprites are one line away: RR.SightWall.setSprites("vanilla").
SW.OWN_SPRITE = { W = "rr_caboose_01_11", N = "rr_caboose_01_12",
                  gW = "rr_caboose_01_13", gN = "rr_caboose_01_14",
                  cW = "rr_caboose_01_15", cN = "rr_caboose_01_16",
                  R = "rr_caboose_01_17", B = "rr_caboose_01_20" }
-- the live table, a COPY (setSprites writes it kind by kind); the default is OURS -- a save on vanilla's
-- sprites is judged stale on load and relaid (staleSprite)
SW.SPRITE = {}
for k, v in pairs(SW.OWN_SPRITE) do SW.SPRITE[k] = v end
-- the flags each kind's object must give its square (the report reads them off getSprite(name)), and
-- the ones it must NOT -- a cutW on a sight wall would make it a room wall, and un-transparent the glass
SW.FLAGS = {
    W  = { has = { "collideW" }, hasnt = { "cutW", "transparentW", "solidfloor" } },
    N  = { has = { "collideN" }, hasnt = { "cutN", "transparentN", "solidfloor" } },
    gW = { has = { "collideW", "transparentW", "cutW", "CantClimb" }, hasnt = { "solidfloor" } },
    gN = { has = { "collideN", "transparentN", "cutN", "CantClimb" }, hasnt = { "solidfloor" } },
    cW = { has = { "cutW" }, hasnt = { "collideW", "transparentW" } },
    cN = { has = { "cutN" }, hasnt = { "collideN", "transparentN" } },
    R  = { has = { "solidfloor", "transparentFloor" }, hasnt = { "collideW", "collideN" } },
    B  = { has = { "BlockRain" }, hasnt = { "solidfloor", "collideW", "collideN" } },
}
-- the order rows are named and accepted in: sight walls, glass + room walls, roof
SW.GROUPS = { sight = { "W", "N" }, glass = { "gW", "gN" }, room = { "cW", "cN" }, roof = { "R" } }
SW.KIND_ORDER = { "W", "N", "gW", "gN", "cW", "cN", "R" }
-- the roof's rain cover B is NOT a row of the sprite knob: it has no vanilla carrier, so there is
-- nothing to switch; tileLine checks it beside the rows (SW.TILE_EXTRA)
SW.TILE_EXTRA = { "B" }
-- THE ROOF MUST CARRY transparentFloor (2026-10-08, black tiles on the ground). It was
-- construction_01_22 (solidfloor only), and a z>=1 square whose floor blocks the view down
-- OCCLUDES the ground it covers on screen: FBORenderCutaways.calculateOccludingSquares asks
-- getVisionMatrix(0,0,-1), which CalculateVisionBlocked sets for solidfloor WITHOUT
-- transparentFloor, and never asks doRender -- so FBORenderOcclusion skipped those ground squares
-- and our invisible roof drew nothing over them: black holes wherever the car's model was not
-- drawn on top (cut-away, scene-culled origin, a roof outliving its car). IsoRegions reads only
-- solidfloor (IsoRegions.calculateSquareFlags), so the room survives. industry_01_37 is
-- solidfloor + transparentFloor + diamondFloor and nothing else (tools/scan_room_tiles.py).
-- Objects saved with an older sprite are removed on load and relaid (SW.staleSprite).
SW.TAG = "rrSight"     -- modData key on every wall object; the VALUE is its kind (a SW.SPRITE key)
-- SAVE FORMAT: the tag values are written into the chunk with the objects -- never rename them.
SW.KINDS = { W = true, N = true, cW = true, cN = true, R = true, gW = true, gN = true, B = true }
-- isSight(side): a kind that is a sight-wall EDGE (opaque or glass), not the room
function SW.isSight(s) return s == "W" or s == "N" or s == "gW" or s == "gN" end
function SW.isGlass(s) return s == "gW" or s == "gN" end
function SW.isKind(s) return s ~= nil and SW.KINDS[s] == true end
-- staleSprite(side, name): a tagged wall object saved with a sprite this build no longer uses for
-- its kind -- removed on load instead of adopted. An unreadable name is not judged stale.
function SW.staleSprite(side, name)
    local want = SW.SPRITE[side]
    return name ~= nil and want ~= nil and name ~= want
end

--------------------------------------------------------------------------
-- THE SPRITE KNOB (Task 3.G). setSprites(which, spec): which = "own" | "vanilla"; spec = nil / "all"
-- (every kind), or a list of rows and kinds -- "sight", "glass", "room", "roof", or W N gW gN cW cN R
-- ("sight glass" = W N gW gN). It writes SW.SPRITE and then asks every bound adapter to take its
-- standing objects of a superseded sprite OFF (relayHooks); the next pass lays them on the new one.
-- Session-only, like every knob: a reload is back on the default, and a wall saved with the other
-- sprite is then judged stale on load and relaid (staleSprite) -- in either direction.
--------------------------------------------------------------------------
-- spriteKinds(spec) -> { kind, ... } | nil, the word not understood
function SW.spriteKinds(spec)
    if spec == nil or spec == "" or spec == "all" then return SW.KIND_ORDER end
    local out, seen = {}, {}
    for word in string.gmatch(tostring(spec), "[%w]+") do
        local g = SW.GROUPS[word]
        if g == nil and SW.KINDS[word] then g = { word } end
        if g == nil then return nil, word end
        for _, k in ipairs(g) do
            if not seen[k] then seen[k] = true; out[#out + 1] = k end
        end
    end
    if #out == 0 then return nil, tostring(spec) end
    return out
end

-- setSpriteKinds(which, spec) -> n changed, kinds | nil, error   (PURE: writes SW.SPRITE only)
function SW.setSpriteKinds(which, spec)
    local src = nil
    if which == "own" then src = SW.OWN_SPRITE
    elseif which == "vanilla" then src = SW.VANILLA_SPRITE end
    if src == nil then return nil, "own | vanilla" end
    local kinds, bad = SW.spriteKinds(spec)
    if not kinds then return nil, bad end
    local n = 0
    for _, k in ipairs(kinds) do
        if SW.SPRITE[k] ~= src[k] then SW.SPRITE[k] = src[k]; n = n + 1 end
    end
    return n, kinds
end

-- spriteMode() -> "own" | "vanilla" | "mixed (...)"
function SW.spriteMode()
    local own, van, parts = 0, 0, {}
    for _, k in ipairs(SW.KIND_ORDER) do
        local s = SW.SPRITE[k]
        if s == SW.OWN_SPRITE[k] then own = own + 1; parts[#parts + 1] = k .. "=own"
        elseif s == SW.VANILLA_SPRITE[k] then van = van + 1; parts[#parts + 1] = k .. "=vanilla"
        else parts[#parts + 1] = k .. "=" .. tostring(s) end
    end
    if own == #SW.KIND_ORDER then return "own" end
    if van == #SW.KIND_ORDER then return "vanilla" end
    return "mixed (" .. table.concat(parts, " ") .. ")"
end

-- restale(st, spriteOf) -> { { k, h, sp }, ... }: the held objects whose sprite is no longer their
-- kind's, taken out of the bookkeeping (the adapter removes the objects -- through RR.WorldObj -- and,
-- on a server, tells the clients AT ONCE, naming the old sprite, as for a stale roof on load)
-- A held handle that is no longer ALIVE (its chunk unloaded and the engine pooled the object -- RR_WorldObj)
-- is dropped too, with no sprite named (`dead`): its sprite is somebody else's now, the real wall is in
-- the save and is judged on load (dropStale below), and the adapter must neither remove it nor tell anybody.
function SW.restale(st, spriteOf)
    local out = {}
    local W = RR.WorldObj
    for k, h in pairs(st.have) do
        if h.obj and W and W.alive and not W.alive(nil, h.obj) then
            out[#out + 1] = { k = k, h = h, dead = true }
        else
            local sp = h.obj and spriteOf(h.obj)
            if SW.staleSprite(h.side, sp) then out[#out + 1] = { k = k, h = h, sp = sp } end
        end
    end
    for _, d in ipairs(out) do
        st.have[d.k] = nil
        st.haveN = st.haveN - 1
    end
    if #out > 0 then st.dirty = true; st.nextAt = 0 end
    return out
end

-- dropStale(st, x, y, z, side, obj): a stale object found on a LOADING square is being removed; if the
-- bookkeeping holds that key under THIS object or under a dead handle (the knob was switched while the
-- chunk was away), the entry goes too and the reconcile wakes -- else the key would read as held and the
-- wall would never be relaid. A LIVE different object under the key (the new wall) is left alone.
function SW.dropStale(st, x, y, z, side, obj)
    local k = SW.key(x, y, z, side)
    local h = st.have[k]
    if not h then return false end
    local W = RR.WorldObj
    if h.obj ~= obj and not (W and W.alive and not W.alive(nil, h.obj)) then return false end
    st.have[k] = nil
    st.haveN = st.haveN - 1
    st.dirty = true
    st.nextAt = 0
    return true
end

SW.relayHooks = {}   -- name -> fn() -> objects taken off; each adapter that LAYS binds one

function SW.setSprites(which, spec)
    local n, kinds = SW.setSpriteKinds(which, spec)
    if not n then
        print("[Railroader] sight walls: setSprites(\"own\" | \"vanilla\" [, \"sight glass room roof\" | \"W N gW gN cW cN R\"])"
              .. " -- not understood: " .. tostring(kinds))
        return nil, kinds
    end
    local moved = 0
    for _, fn in pairs(SW.relayHooks) do
        local ok, m = pcall(fn)
        if ok and type(m) == "number" then moved = moved + m end
    end
    print(string.format("[Railroader] sight walls: sprites -> %s for %s (%d kind(s) changed, now %s);"
          .. " %d standing object(s) taken off, relaid on the next pass",
          which, table.concat(kinds, " "), n, SW.spriteMode(), moved))
    return moved, kinds
end

-- tileLine(getSpr, hasFlag) -> one line: are OUR tiles registered, and do they give exactly the flags
-- each kind needs. getSpr(name) -> sprite | nil; hasFlag(spr, flagName) -> true | false | nil (unreadable).
-- A tiledef is read at GAME START: an unregistered name gives an object with no sprite, i.e. no flags --
-- no wall, no glass, no room -- which is why this is printed, not assumed.
function SW.tileLine(getSpr, hasFlag)
    local bad, okN = {}, 0
    local check = {}
    for _, k in ipairs(SW.KIND_ORDER) do check[#check + 1] = k end
    for _, k in ipairs(SW.TILE_EXTRA) do check[#check + 1] = k end
    for _, k in ipairs(check) do
        local name = SW.OWN_SPRITE[k]
        local spr = getSpr(name)
        if spr == nil then
            bad[#bad + 1] = k .. " NOT REGISTERED"
        else
            local f = SW.FLAGS[k]
            local miss, extra = {}, {}
            for _, fl in ipairs(f.has) do if hasFlag(spr, fl) ~= true then miss[#miss + 1] = fl end end
            for _, fl in ipairs(f.hasnt) do if hasFlag(spr, fl) == true then extra[#extra + 1] = fl end end
            if #miss == 0 and #extra == 0 then okN = okN + 1
            else
                bad[#bad + 1] = k .. (#miss > 0 and (" lacks " .. table.concat(miss, ",")) or "")
                                  .. (#extra > 0 and (" carries " .. table.concat(extra, ",")) or "")
            end
        end
    end
    if #bad == 0 then
        return string.format("own tiles rr_caboose_01_11..17, 20: all %d registered, flags as their kinds need", okN)
    end
    return string.format("own tiles rr_caboose_01_11..17, 20: %d of %d right -- %s%s", okN, #check,
        table.concat(bad, "; "), " (NOT REGISTERED = restart the game)")
end

-- liveTileLine(): tileLine over the engine (getSprite, IsoFlagType)
function SW.liveTileLine()
    local function engineSprite(name)
        if not getSprite then return nil end
        local ok, s = pcall(getSprite, name)
        if not (ok and s) then return nil end
        local okN, nm = pcall(function() return s:getName() end)
        if okN and nm ~= name then return nil end
        return s
    end
    local function engineFlag(spr, fl)
        local ok, v = pcall(function() return spr:getProperties():has(IsoFlagType[fl]) end)
        if ok then return v == true end
        return nil
    end
    return SW.tileLine(engineSprite, engineFlag)
end

-- spriteCensus(records, objectsAt, sideOf, spriteOf) -> { [sprite] = n }, nPlanned, nEmpty
-- READ OFF THE OBJECTS on every planned square (the knob says what the NEXT wall gets; an object
-- adopted from a save, or the server's arriving on a client, keeps whatever it was laid with).
-- objectsAt(x, y, z) -> a Lua list of objects or nil (an unloaded square).
function SW.spriteCensus(records, objectsAt, sideOf, spriteOf)
    local by, seen, nPlanned, nEmpty = {}, {}, 0, 0
    for _, rec in ipairs(records or {}) do
        for _, w in ipairs(rec._swList or {}) do
            if not seen[w.key] then
                seen[w.key] = true
                nPlanned = nPlanned + 1
                local found = false
                for _, o in ipairs(objectsAt(w.x, w.y, w.z) or {}) do
                    if sideOf(o) == w.side then
                        local sp = spriteOf(o) or "?"
                        by[sp] = (by[sp] or 0) + 1
                        found = true
                    end
                end
                if not found then nEmpty = nEmpty + 1 end
            end
        end
    end
    return by, nPlanned, nEmpty
end

function SW.censusLine(by, nPlanned, nEmpty)
    local parts = {}
    for sp, c in pairs(by) do parts[#parts + 1] = sp .. " x" .. c end
    table.sort(parts)
    return string.format("on the ground by sprite (read off the objects): %s  | %d planned, %d with no object yet;"
        .. " knob %s", #parts > 0 and table.concat(parts, ", ") or "none", nPlanned, nEmpty, SW.spriteMode())
end

--------------------------------------------------------------------------
-- THE ROOM -- A STANDING CAR IS A VANILLA BUILDING: DRY, AND A BUILDING'S TEMPERATURE (owner,
-- 2026-10-07; spike S-room, docs/ROLLING_STOCK_DESIGN.md part XV, passed in game). CODE ONLY,
-- NOT YET IN GAME.
--
-- Both effects key on IsoGridSquare.isInARoom(): ClimateManager.getAirTemperatureForSquare (:710)
-- pulls a room's air toward 22 C by 40-60 % (held at exactly 22 while the grid is up -- vanilla's
-- own line, accepted by the owner: the car is heated like any house) with NO wind chill, and
-- BodyDamage.UpdateWetness (:718) does not wet anybody in one. With no RoomDef, isInARoom() is an
-- IsoWorldRegion that isPlayerRoom() = enclosed AND fully roofed -- the shed a player builds
-- himself. IsoRegions reads a wall from the cutW/cutN flag (our sight walls carry collide only,
-- invisible to it) and a roof from solidfloor one level up. So a car with an interior gets, on
-- top of its sight walls:
--   cW / cN  a cut-only tile on every edge of the TIGHT contour (tile centres under the hull,
--            RR_Body.rectTiles of halfLen x halfWid -- the owner's pick over the wide staircase:
--            the rain mask's dry teeth stick out less on a car at 45 degrees);
--   R        a solidfloor-only tile one level up over every tile of that contour.
-- No doorway frames: an open doorway did not break the room in the spike. The locomotive gets
-- none (her cab has its own climate, Task 1.P). Laid, lifted, adopted and transmitted with the
-- sight walls -- the same stop, the same reconcile, the same MP rule. Knob SW.ROOM.
-- What comes with it from vanilla for free: the rain mask (and its dry tile teeth past the hull
-- at 45 degrees -- cosmetic, accepted), the dark interior of a shut car (accepted), phobias by
-- room size, the indoor gunshot sound.
--------------------------------------------------------------------------
SW.ROOM = true

-- THE ROOM ONLY WHILE SOMEBODY IS IN THE CAR (owner, 2026-10-10, after three crashes in one evening).
-- A room is a USER-DEFINED BUILDING in the metagrid, and EVERY change of the regions round it runs
-- WorldRegionToMetaGrid.clientProcessBuildings, which removes every user building in the 3x3 cells
-- (~900x900 tiles) and builds them anew -- each old IsoRoom gets def = null (removeIsoRoom).
-- updateSquares re-points the squares of chunks ALREADY in the chunk map; a chunk the streamer has
-- read in its worker thread (IsoChunk ~3558: setRoomID from the metagrid) but not yet handed to the
-- main thread keeps the dead room, and IsoLightSwitch.chunkLoaded -> IsoRoom.hasLightSwitches throws
-- an NPE on def.objects: the game closes. Laying and lifting the room on EVERY stop and start of
-- EVERY car, while a moving train keeps chunks streaming, hit that window three times in an hour
-- (console.txt 2026-10-10 18:32 / 19:23 / 19:26, each right after a train started or stopped, with a
-- cut's car still streaming in). Not reachable from Lua: the LoadGridsquare event fires after
-- loadInMainThread. So the room is laid only on a car somebody is IN -- the only one it serves (dry,
-- warm): SW.peopleOn(id), each process's own (the local player's deck / cabin in singleplayer, the
-- deck latch on a server). His squares are loaded by definition, and the rebuild happens on climbing
-- in and out, not on every stop. Unbound = no room. Knob SW.ROOM_EMPTY = true: every standing car
-- again (the crashing rule, for an A/B).
SW.ROOM_EMPTY = false

local abs, floor, sqrt = math.abs, math.floor, math.sqrt

-- tile key: numbers, not strings -- the push-out is asked for every body near a train every tick
local function tk(x, y) return x * 65536 + y end
SW.tileKey = tk

function SW.key(x, y, z, side) return x .. "," .. y .. "," .. z .. "," .. side end

-- the half-extent of a tile measured along a unit direction: 0.5 on an axis, 0.707 at 45 degrees
function SW.ext(fx, fy)
    local l = sqrt(fx * fx + fy * fy)
    if l < 1e-9 then return 0.5 end
    return 0.5 * (abs(fx) + abs(fy)) / l
end

-- occupied(rec): somebody is in her cab (driver or passenger, any process) or on her walkway
function SW.occupied(rec)
    if not rec then return false end
    if rec.driver ~= nil then return true end
    if type(rec.passengers) == "table" then
        for _ in pairs(rec.passengers) do return true end
    end
    local Ride = RR.Ride
    if Ride and Ride.current == rec then return true end
    -- ...or on her walkway (Task 3.H W2): her walls stand on her hull's squares, and a collide edge
    -- under the walkway would stop the man walking along it (RR_LocoWalkClient, singleplayer)
    local W = RR.LocoWalkClient
    if W and W.onHer and W.onHer(rec) then return true end
    -- ...on a server, a man latched on her walkway by his claim (Task 3.H W7b)
    local SL = RR.ServerLocoWalk
    if SL and SL.occupied and SL.occupied(rec) then return true end
    return false
end

-- speedOf(rec): what "standing" is measured on. A connected client reads the SERVER's speed
-- (_sV) -- its own drive.v is a prediction -- and a standing cut never moves.
function SW.speedOf(rec)
    if not rec then return 0 end
    if rec.isCut then return 0 end
    local v = rec._sV
    if v == nil then v = (rec.drive and rec.drive.v) or rec.speed or 0 end
    return abs(tonumber(v) or 0)
end

local function doorBits(u)
    local D = RR.CarDoor
    if not (D and u and D.list and D.list(u.kind)) then return 0 end
    return (D.passable(u, -1) and 1 or 0) + (D.passable(u, 1) and 2 or 0)
end

local dpScratch = {}

--------------------------------------------------------------------------
-- roomPlan(pose, geo, z, list, seen) -- appends the ROOM of one car (see THE ROOM above): a
-- cut-only wall on every edge of the tight contour, a roof over every one of its tiles at z+1.
--------------------------------------------------------------------------
SW.C.ROOM_PAD_L = 0.0     -- tiles added to the room's half-length / half-width (knobs)
SW.C.ROOM_PAD_W = 0.0

-- An END-DOOR car (the caboose) is roofed over EVERY tile a body's centre can reach in its cabin --
-- (walk half - BODY_R) + EXT along, (halfWid - BODY_R) + EXT across, the sight walls' own rule -- not
-- the tight tile-centres-under-the-hull contour: standing against an end wall a man was on a tile
-- whose centre lay past it, i.e. out of the room, in the rain and the cold (owner, 2026-10-09, read off
-- RR.CarInteriorClient.report(): "his square ... inRoom=false"). The price: at a corner, mostly on a
-- diagonal track, the roof takes a little of the platform by the door -- a caboose's roof overhangs its
-- platforms anyway. Cut walls stop no walker.
function SW.roomTiles(pose, geo)
    local Body, Int = RR.Body, RR.CarInterior
    local hl, hw = geo.halfLen, geo.halfWid
    if Int and Int.isEnd and Int.isEnd(geo) then
        local br = (Int.C and Int.C.BODY_R) or 0.3
        local e = SW.ext(pose.dirX or 0, pose.dirY or -1)
        hl = ((Int.walkHalf and Int.walkHalf(geo)) or geo.halfLen) - br + e
        hw = geo.halfWid - br + e
        if hl < geo.halfLen then hl = geo.halfLen end
        if hw < geo.halfWid then hw = geo.halfWid end
    end
    return Body.rectTiles(pose, hl + (SW.C.ROOM_PAD_L or 0), hw + (SW.C.ROOM_PAD_W or 0))
end

-- glass: { [SW.key(x, y, z, "gW"|"gN")] = true } -- edges carrying a glass wall; no cut-only tile is
-- laid on them (it would unset the square's transparentW -- see PHASE 6 above), the glass's own cutW
-- is the room's wall there.
-- A ROOM NEXT TO A MAP BUILDING IS NOT LAID (owner, 2026-10-28). The engine discards a player-built
-- building that overlaps or touches (diagonals included) a PREDEFINED one of the same basement-ness
-- (WorldRegionToMetaGrid.isAdjacentToOrOverlappingAPredefinedBuilding), and the region stays a "player
-- room" with no IsoRoom -- so IsoGridSquare.isInARoom() is true while getRoom() is nil, and vanilla's
-- IsoTree.isPlayerInsideARoom (reads getRoom() after isInARoom()) throws an NPE every frame while a tree
-- is in view. Every converted map boxcar stands on its old 'traincar' building, which stays in the meta
-- grid. So the same rule is asked here first and such a car gets no room: no shelter while it stands
-- there, and no log spam. Flagging the map building user-defined instead CRASHES the game (2026-10-28,
-- docs/shelved/stale_traincar). Knob SW.ROOM_NEAR_MAP = true lays it anyway (the spam comes back).
SW.ROOM_NEAR_MAP = false
SW.roomRefused = 0
-- pure: does any predefined, non-basement room rect, grown by one tile, take one of these tiles?
-- buildings: list of { user = bool, basement = bool, rects = { {x, y, x2, y2}, ... } } (x2/y2 exclusive)
function SW.roomTouchesMap(tiles, buildings)
    for _, b in ipairs(buildings or {}) do
        if not b.user and not b.basement then
            for _, r in ipairs(b.rects or {}) do
                local x0, y0, x1, y1 = r[1] - 1, r[2] - 1, r[3] + 1, r[4] + 1
                for _, t in ipairs(tiles) do
                    if t.x >= x0 and t.x < x1 and t.y >= y0 and t.y < y1 then return true end
                end
            end
        end
    end
    return false
end
-- adapter: the meta grid's buildings round the tiles, in the pure shape above; nil when not reachable
function SW.mapBuildingsNear(tiles)
    if not (getWorld and ArrayList) or #tiles == 0 then return nil end
    local x0, y0, x1, y1 = math.huge, math.huge, -math.huge, -math.huge
    for _, t in ipairs(tiles) do
        if t.x < x0 then x0 = t.x end
        if t.y < y0 then y0 = t.y end
        if t.x > x1 then x1 = t.x end
        if t.y > y1 then y1 = t.y end
    end
    local out = {}
    local ok = pcall(function()
        local found = ArrayList.new()
        getWorld():getMetaGrid():getBuildingsIntersecting(x0 - 1, y0 - 1, x1 - x0 + 3, y1 - y0 + 3, found)
        for i = 0, found:size() - 1 do
            local b = found:get(i)
            local rooms = b:getRooms()
            local e = { user = b:isUserDefined() == true, basement = b:isBasement() == true, rects = {} }
            for j = 0, rooms:size() - 1 do
                local rects = rooms:get(j):getRects()
                for k = 0, rects:size() - 1 do
                    local r = rects:get(k)
                    e.rects[#e.rects + 1] = { r:getX(), r:getY(), r:getX2(), r:getY2() }
                end
            end
            out[#out + 1] = e
        end
    end)
    return ok and out or nil
end

function SW.roomPlan(pose, geo, z, list, seen, glass)
    local Body = RR.Body
    local tiles = SW.roomTiles(pose, geo)
    if not SW.ROOM_NEAR_MAP and SW.roomTouchesMap(tiles, SW.mapBuildingsNear(tiles)) then
        SW.roomRefused = SW.roomRefused + 1
        return
    end
    for _, ed in ipairs(Body.perimeterEdges(tiles)) do
        local kind = "c" .. ed.side
        local k = SW.key(ed.x, ed.y, z, kind)
        if glass and glass[SW.key(ed.x, ed.y, z, "g" .. ed.side)] then
            seen[k] = true
        elseif not seen[k] then
            seen[k] = true
            list[#list + 1] = { key = k, x = ed.x, y = ed.y, z = z, side = kind }
        end
    end
    for _, t in ipairs(tiles) do
        local k = SW.key(t.x, t.y, z + 1, "R")
        if not seen[k] then
            seen[k] = true
            list[#list + 1] = { key = k, x = t.x, y = t.y, z = z + 1, side = "R" }
        end
    end
    if SW.ROOF_RAIN then
        for _, t in ipairs(tiles) do
            local k = SW.key(t.x, t.y, z + 2, "B")
            if not seen[k] then
                seen[k] = true
                list[#list + 1] = { key = k, x = t.x, y = t.y, z = z + 2, side = "B" }
            end
        end
    end
    return #tiles
end

--------------------------------------------------------------------------
-- unitPlan(rec, i, size, occ, list, seen) -> unit enclosure { tiles, door, pose } or nil
-- Appends the unit's wall edges to `list` ({key, x, y, z, side}), deduped through `seen`.
--------------------------------------------------------------------------
function SW.unitPlan(rec, i, size, occ, list, seen)
    local Body = RR.Body
    if not Body then return nil end
    local pose = Body.trainPose(rec, i)
    local g = Body.trainGauge(rec, i, size)
    if not (pose and pose.x and g) then return nil end
    local isLoco = (g.kind == "loco")
    if isLoco then
        if not SW.LOCO or occ then return nil end
    elseif not SW.CARS then
        return nil
    end

    local fx, fy = pose.dirX or 0, pose.dirY or -1
    local fl = sqrt(fx * fx + fy * fy)
    if fl < 1e-6 then fx, fy, fl = 0, -1, 1 end
    fx, fy = fx / fl, fy / fl
    local e = SW.ext(fx, fy)

    local u = rec.units and rec.units[i]
    local Int = RR.CarInterior
    local geo = (not isLoco) and Int and u and Int.geom(u.kind) or nil
    local isEnd = geo ~= nil and Int.isEnd ~= nil and Int.isEnd(geo)
    local hw, hl
    if isEnd then
        local br = (Int.C and Int.C.BODY_R) or 0.3
        hw = (geo.halfWid - br) + e
        hl = 0.5 * (geo.halfLen + (geo.wallOut or geo.halfLen))
    elseif geo then
        local br = (Int.C and Int.C.BODY_R) or 0.3
        local walk = (Int.walkHalf and Int.walkHalf(geo)) or geo.halfLen
        hw = (geo.halfWid - br) + e
        hl = (g.hh or geo.halfLen) - e
        local need = (walk - br) + e
        if hl < need then hl = need end
    else
        -- WHOLE TILES UNDER THE HULL (owner, 2026-10-19: dark tiles along her flank). A tile is taken
        -- by its CENTRE, so a centre on the hull line put half a tile (up to EXT at 45 deg) of unseen
        -- ground past the plating, drawn as fog. Pulled in by EXT across as it always was along, every
        -- enclosed tile lies wholly inside the hull rectangle; the walls still stand inside her, so
        -- sight past her is cut as before. SW.HULL_IN = false = the old (centre-on-the-hull) width.
        hw = (g.wh or g.wl or 1) - (SW.HULL_IN and e or 0)
        hl = (g.hh or g.hl or 1) - e
    end
    hw = hw + (SW.C.PAD_W or 0)
    hl = hl + (SW.C.PAD_L or 0)

    if geo and not endWalled(u) then
        -- nobody on it: the room only, no sight walls (see SW.END_EMPTY / SW.CAR_EMPTY)
        local z0 = floor((pose.z or 0) + 0.001)
        if roomWanted(u) then SW.roomPlan(pose, geo, z0, list, seen) end
        return nil
    end

    local tiles = Body.rectTiles(pose, hl, hw)
    local D = RR.CarDoor
    -- the caboose: its walking zones, in the DRAWN frame (its doorways open them by the door's test)
    local dpE, rects, fitN = nil, nil, 0
    if isEnd then
        dpE = (D and D.drawnPose and D.drawnPose(pose, u.f == true, {})) or pose
        local op, on = true, true
        if D and D.list then
            for _, s in ipairs(D.list(u.kind) or {}) do
                if D.isSwing(s) then
                    if (tonumber(s.c) or 0) > 0 then op = D.passable(u, s.side) else on = D.passable(u, s.side) end
                end
            end
        end
        rects = Int.zoneRects(geo, op, on)
        if SW.END_FIT then tiles, fitN = SW.fitEnds(tiles, dpE, rects, geo, hl) end
    end
    local edges = Body.perimeterEdges(tiles)
    local tset, dset = {}, {}
    for _, t in ipairs(tiles) do tset[tk(t.x, t.y)] = true end

    -- the doorways (a car's interior doors, in the DRAWN frame: u.f turns the car end for end)
    local specs = geo and (not isEnd) and D and u and D.list(u.kind)
    if specs then
        local dp = D.drawnPose(pose, u.f == true, dpScratch)
        local ax, ay = dp.dirX, dp.dirY
        local al = sqrt(ax * ax + ay * ay)
        if al < 1e-6 then ax, ay, al = 1, 0, 1 end
        ax, ay = ax / al, ay / al
        local wx, wy = ay, -ax                       -- RR_CarInterior's +w direction
        local slack = SW.C.DOOR_SLACK or 0
        for _, spec in ipairs(specs) do
            if D.passable(u, spec.side) then
                for _, ed in ipairs(edges) do
                    if not ed.open and (ed.nx * wx + ed.ny * wy) * (spec.side or 1) > 0.3 then
                        local mx, my = Body.edgeMid(ed)
                        local lu = (mx - dp.x) * ax + (my - dp.y) * ay
                        for _, d in ipairs(geo.doors or {}) do
                            if abs(lu - (d.c or 0)) <= (d.half or 0) + slack then
                                ed.open = true
                                dset[tk(ed.ix, ed.iy)] = true
                                break
                            end
                        end
                    end
                end
            end
        end
    end

    local nOpen = 0
    if isEnd then
        -- the caboose: no edge across a walking zone (its doorways open by the same test)
        local furn = SW.END_FIT and geo or nil
        for _, ed in ipairs(edges) do
            if not ed.open and SW.edgeCrossesWalk(ed, dpE, rects, furn) then
                ed.open = true
                nOpen = nOpen + 1
                dset[tk(ed.ix, ed.iy)] = true
            end
        end
    end

    local z = floor((pose.z or 0) + 0.001)
    local glass, nGlass = nil, 0
    if SW.WINDOWS and geo and type(geo.windows) == "table" then
        local dpW = (D and D.drawnPose and D.drawnPose(pose, u.f == true, dpScratch)) or pose
        glass, nGlass = SW.windowEdges(edges, dpW, geo, z)
    end
    if geo and roomWanted(u) then SW.roomPlan(pose, geo, z, list, seen, glass) end
    for _, ed in ipairs(edges) do
        if not ed.open then
            local side = ed.glass and ("g" .. ed.side) or ed.side
            local k = SW.key(ed.x, ed.y, z, side)
            if not seen[k] then
                seen[k] = true
                list[#list + 1] = { key = k, x = ed.x, y = ed.y, z = z, side = side }
            end
        end
    end
    return { tiles = tset, door = dset, x = pose.x, y = pose.y, z = z, fx = fx, fy = fy,
             glass = nGlass, open = nOpen, fit = fitN }
end

--------------------------------------------------------------------------
-- windowEdges(edges, dp, geo, z) -> glass, n
-- Marks ed.glass on the edges that carry a window (phase 6) and hands back their keys
-- ({ [SW.key(x, y, z, "g"..side)] = true }). For every window span of the kind (geo.windows, along u
-- in the DRAWN frame `dp`) and each side of the car, the one perimeter edge -- not left open, facing
-- that side (its outward normal at least 0.3 along w) -- whose projection along the car overlaps the
-- span most, if by at least WIN_MIN. A real window is ~0.7 tiles; one see-through tile per window is
-- the honest size. Ties go to the first edge in perimeterEdges' sorted order (deterministic).
--------------------------------------------------------------------------
function SW.windowEdges(edges, dp, geo, z)
    local Int, Body = RR.CarInterior, RR.Body
    local wins = geo and geo.windows
    if type(wins) ~= "table" then return nil, 0 end
    local pad, need = SW.C.WIN_PAD or 0, SW.C.WIN_MIN or 0
    local best = {}
    for _, ed in ipairs(edges) do
        if not ed.open then
            local x1, y1 = ed.x, ed.y
            if ed.side == "W" then y1 = ed.y + 1 else x1 = ed.x + 1 end
            local u0 = Int.toLocal(dp, ed.x, ed.y)
            local u1 = Int.toLocal(dp, x1, y1)
            local mx, my = Body.edgeMid(ed)
            local _, wm = Int.toLocal(dp, mx, my)
            local _, wn = Int.toLocal(dp, mx + 0.1 * (ed.nx or 0), my + 0.1 * (ed.ny or 0))
            local dn = (wn - wm) * 10                    -- the outward normal's w component
            if dn * wm > 0 and abs(dn) >= 0.3 then
                local a, b = math.min(u0, u1), math.max(u0, u1)
                local s = (wm >= 0) and 1 or 2
                for i, win in ipairs(wins) do
                    local ov = math.min(b, (win.u1 or 0) + pad) - math.max(a, (win.u0 or 0) - pad)
                    if ov >= need then
                        local k = i * 2 + s
                        local cur = best[k]
                        if not cur or ov > cur.ov + 1e-9 then best[k] = { ed = ed, ov = ov } end
                    end
                end
            end
        end
    end
    local glass, n = {}, 0
    for _, b in pairs(best) do
        if not b.ed.glass then
            b.ed.glass = true
            glass[SW.key(b.ed.x, b.ed.y, z, "g" .. b.ed.side)] = true
            n = n + 1
        end
    end
    return glass, n
end

--------------------------------------------------------------------------
-- fitEnds(tiles, dp, rects, geo) -> tiles, toggled
-- Phase 6: the tiles near each end of an END-DOOR car (centre past halfLen - FIT_BAND along the car,
-- in the drawn frame `dp`) are toggled in or out, one at a time, while that STRICTLY reduces the
-- number of perimeter edges that cross a walking zone (edgeCrossesWalk, with the furniture rule) --
-- i.e. the wall slides, column by column, into whatever gap the grid leaves between the cabin's floor
-- and the platform. A toggle that only adds edges can never be taken, so no tile is ever left on its
-- own. Deterministic: the candidates are visited in a sorted order, at most FIT_PASSES times.
--------------------------------------------------------------------------
-- `reach` (tiles along the car): no tile whose centre lies past it is ever ADDED -- the wall stays
-- round the CABIN (phase 3's decision), never out across the platform.
function SW.fitEnds(tiles, dp, rects, geo, reach)
    local Int = RR.CarInterior
    local T = {}
    for _, t in ipairs(tiles) do T[tk(t.x, t.y)] = { x = t.x, y = t.y } end
    local band = (geo.halfLen or 0) - (SW.C.FIT_BAND or 1)
    reach = reach or (geo.wallOut or geo.halfLen or 0)
    local badCache = {}
    local function bad(x, y, side)
        local k = SW.key(x, y, 0, side)
        local v = badCache[k]
        if v == nil then
            v = SW.edgeCrossesWalk({ x = x, y = y, side = side }, dp, rects, geo)
            badCache[k] = v
        end
        return v
    end
    -- the bad edges among the four round (x, y) when the tile is (in) or is not (not in) in T
    local function cost(x, y, inT)
        local c = 0
        if (T[tk(x - 1, y)] ~= nil) ~= inT and bad(x, y, "W") then c = c + 1 end
        if (T[tk(x + 1, y)] ~= nil) ~= inT and bad(x + 1, y, "W") then c = c + 1 end
        if (T[tk(x, y - 1)] ~= nil) ~= inT and bad(x, y, "N") then c = c + 1 end
        if (T[tk(x, y + 1)] ~= nil) ~= inT and bad(x, y + 1, "N") then c = c + 1 end
        return c
    end
    local toggled = 0
    for _ = 1, (SW.C.FIT_PASSES or 4) do
        local cand, cs = {}, {}
        for _, t in pairs(T) do
            for dx = -1, 1 do
                for dy = -1, 1 do
                    local x, y = t.x + dx, t.y + dy
                    local k = tk(x, y)
                    if not cs[k] then
                        cs[k] = true
                        local lu = Int.toLocal(dp, x + 0.5, y + 0.5)
                        if abs(lu) > band and (T[k] ~= nil or abs(lu) <= reach) then
                            cand[#cand + 1] = { x = x, y = y }
                        end
                    end
                end
            end
        end
        table.sort(cand, function(a, b) if a.y ~= b.y then return a.y < b.y end return a.x < b.x end)
        local changed = false
        for _, c in ipairs(cand) do
            local k = tk(c.x, c.y)
            local inT = T[k] ~= nil
            if cost(c.x, c.y, not inT) < cost(c.x, c.y, inT) then
                if inT then T[k] = nil else T[k] = c end
                toggled = toggled + 1
                changed = true
            end
        end
        if not changed then break end
    end
    local out = {}
    for _, t in pairs(T) do out[#out + 1] = t end
    table.sort(out, function(a, b) if a.y ~= b.y then return a.y < b.y end return a.x < b.x end)
    return out, toggled
end

--------------------------------------------------------------------------
-- edgeCrossesWalk(ed, pose, rects) -> does this tile edge (perimeterEdges' entry) pass through any
-- of the walking zones' centre rectangles (RR_CarInterior.zoneRects, in the car's frame of `pose`)?
-- Sampled at nine points along the edge: a zone is at least 0.14 tiles across, an edge 1.0 long.
-- The cabin's own rectangle counts too (an edge cut into the cabin's floor would stop him there);
-- a point ON a rectangle's boundary does not (EDGE_EPS) -- that is where a wall belongs.
SW.C.EDGE_EPS = 0.01
-- geo (optional, phase 6): the part of the CABIN's rectangle inside a piece of FURNITURE grown by BODY_R
-- does not count -- no body's centre is ever there (RR_CarInterior.pushFurniture), so a wall through it
-- stops nobody.
-- EXACT, NOT SAMPLED (phase 6). It used to test nine points along the edge, which was enough while the
-- zones were plain rectangles; with the furniture cut out of the cabin an edge can clip a sliver of
-- floor between a piece and the end wall that no sampling resolves (found at 45 degrees: 0.06 of an edge
-- through a corner 0.012 wide, missed at 129 points). So the edge, a segment, is clipped by each zone's
-- rectangle (Liang-Barsky, the rectangle shrunk by EDGE_EPS: ON its boundary is where a wall belongs),
-- the furniture's clipped spans are taken out of the cabin's, and anything left is a crossing.
--------------------------------------------------------------------------
local function inFurniture(geo, r, u, w)
    for _, f in ipairs(geo.furniture or {}) do
        if u > f.u0 - r and u < f.u1 + r and w > f.w0 - r and w < f.w1 + r then return true end
    end
    return false
end
SW.inFurniture = inFurniture

-- clipT(au, aw, bu, bw, u0, u1, w0, w1) -> t0, t1 (the part of the segment a..b inside the open
-- rectangle, as a range of the parameter 0..1) or nil
local function clipT(au, aw, bu, bw, u0, u1, w0, w1)
    local t0, t1 = 0, 1
    local du, dw = bu - au, bw - aw
    local function side(p, q)
        if abs(p) < 1e-12 then return q > 0 end
        local t = q / p
        if p < 0 then if t > t1 then return false end if t > t0 then t0 = t end
        else if t < t0 then return false end if t < t1 then t1 = t end end
        return true
    end
    if side(-du, au - u0) and side(du, u1 - au) and side(-dw, aw - w0) and side(dw, w1 - aw) then
        if t1 > t0 + 1e-9 then return t0, t1 end
    end
    return nil
end
SW.clipT = clipT

function SW.edgeCrossesWalk(ed, pose, rects, geo)
    local Int = RR.CarInterior
    local x0, y0 = ed.x, ed.y
    local x1, y1 = x0, y0
    if ed.side == "W" then y1 = y0 + 1 else x1 = x0 + 1 end
    local r = (Int.C and Int.C.BODY_R) or 0.3
    local eps = SW.C.EDGE_EPS or 0
    local au, aw = Int.toLocal(pose, x0, y0)
    local bu, bw = Int.toLocal(pose, x1, y1)
    for _, q in ipairs(rects) do
        local t0, t1 = clipT(au, aw, bu, bw, q.u0 + eps, q.u1 - eps, q.w0 + eps, q.w1 - eps)
        if t0 then
            if not (geo and q.kind == "cab" and geo.furniture) then return true end
            -- take the furniture's spans out of [t0, t1]; any remainder is floor a body can stand on
            local cuts = {}
            for _, f in ipairs(geo.furniture) do
                local c0, c1 = clipT(au, aw, bu, bw, f.u0 - r, f.u1 + r, f.w0 - r, f.w1 + r)
                if c0 then cuts[#cuts + 1] = { c0, c1 } end
            end
            table.sort(cuts, function(a, b) return a[1] < b[1] end)
            local at = t0
            for _, c in ipairs(cuts) do
                if c[1] > at + 1e-6 and at < t1 - 1e-6 then return true end
                if c[2] > at then at = c[2] end
                if at >= t1 then break end
            end
            if at < t1 - 1e-6 then return true end
        end
    end
    return false
end

--------------------------------------------------------------------------
-- The signature of a record's plan: re-planned only when one of these changed.
--------------------------------------------------------------------------
local function sigSame(rec, n, occ)
    local s = rec._swSig
    if not s or s.n ~= n or s.occ ~= occ or s.loco ~= SW.LOCO or s.cars ~= SW.CARS
       or s.pw ~= SW.C.PAD_W or s.pl ~= SW.C.PAD_L or s.ds ~= SW.C.DOOR_SLACK
       or s.room ~= SW.ROOM or s.rw ~= SW.C.ROOM_PAD_W or s.rl ~= SW.C.ROOM_PAD_L
       or s.ee ~= SW.END_EMPTY or s.ce ~= SW.CAR_EMPTY or s.hin ~= SW.HULL_IN or s.re ~= SW.ROOM_EMPTY
       or s.win ~= SW.WINDOWS or s.fit ~= SW.END_FIT or s.wp ~= SW.C.WIN_PAD or s.wm ~= SW.C.WIN_MIN
       or s.fb ~= SW.C.FIT_BAND or s.fpn ~= SW.C.FIT_PASSES then
        return false
    end
    local Body = RR.Body
    for i = 1, n do
        local p = Body.trainPose(rec, i)
        local u = rec.units and rec.units[i]
        local q = s[i]
        if not (q and p) then return false end
        if q.x ~= p.x or q.y ~= p.y or q.z ~= p.z or q.dx ~= p.dirX or q.dy ~= p.dirY
           or q.f ~= (u and u.f == true) or q.d ~= doorBits(u) or q.wk ~= endWalled(u)
           or q.rm ~= roomWanted(u) then
            return false
        end
    end
    return true
end

local function sigTake(rec, n, occ)
    local s = { n = n, occ = occ, loco = SW.LOCO, cars = SW.CARS,
                pw = SW.C.PAD_W, pl = SW.C.PAD_L, ds = SW.C.DOOR_SLACK,
                room = SW.ROOM, rw = SW.C.ROOM_PAD_W, rl = SW.C.ROOM_PAD_L, ee = SW.END_EMPTY, ce = SW.CAR_EMPTY, hin = SW.HULL_IN,
                re =SW.ROOM_EMPTY, win = SW.WINDOWS, fit = SW.END_FIT, wp = SW.C.WIN_PAD,
                wm = SW.C.WIN_MIN, fb = SW.C.FIT_BAND, fpn = SW.C.FIT_PASSES }
    local Body = RR.Body
    for i = 1, n do
        local p = Body.trainPose(rec, i)
        local u = rec.units and rec.units[i]
        if p then
            s[i] = { x = p.x, y = p.y, z = p.z, dx = p.dirX, dy = p.dirY,
                     f = (u and u.f == true), d = doorBits(u), wk = endWalled(u),
                     rm = roomWanted(u) }
        end
    end
    rec._swSig = s
end

-- headSize(rec): her render size (a car's numbers come from its kind and ignore it)
local function headSize(rec)
    local s = 0.7
    if rec.animal then pcall(function() s = rec.animal:getAnimalSize() end) end
    return s
end

--------------------------------------------------------------------------
-- planRecord(rec) -> changed. Writes rec._swList (the wall edges) and rec._swUnits (per unit
-- enclosure, what the push-out reads). Only for a record that is standing and settled.
--------------------------------------------------------------------------
function SW.planRecord(rec)
    local Body = RR.Body
    local n = Body.trainUnits(rec)
    local occ = SW.occupied(rec)
    if rec._swList and sigSame(rec, n, occ) then return false end
    local list, seen, units = {}, {}, {}
    local size = headSize(rec)
    local stats = { glass = 0, open = 0, fit = 0 }
    for i = 1, n do
        local p = SW.unitPlan(rec, i, size, occ, list, seen)
        if p then
            units[i] = p
            stats.glass = stats.glass + (p.glass or 0)
            stats.open = stats.open + (p.open or 0)
            stats.fit = stats.fit + (p.fit or 0)
        end
    end
    rec._swList, rec._swUnits, rec._swStats = list, units, stats
    sigTake(rec, n, occ)
    return true
end

function SW.clearRecord(rec)
    local had = rec._swList ~= nil
    rec._swList, rec._swUnits, rec._swSig, rec._swRestAt, rec._swStats = nil, nil, nil, nil, nil
    return had
end

--------------------------------------------------------------------------
-- planAll(records, now) -> dirty. Standing + settled records are planned, the rest cleared.
-- `now` in seconds (real time). A connected client calls this alone -- for the push-out.
--------------------------------------------------------------------------
function SW.planAll(records, now)
    local dirty = false
    for _, rec in ipairs(records or {}) do
        if not SW.enabled or SW.speedOf(rec) >= SW.C.V_PARK then
            if SW.clearRecord(rec) then dirty = true end
        else
            if not rec._swRestAt then rec._swRestAt = now end
            if now - rec._swRestAt >= SW.C.SETTLE then
                if SW.planRecord(rec) then dirty = true end
            end
        end
    end
    return dirty
end

--------------------------------------------------------------------------
-- State + reconcile. st = SW.newState(); every tick SW.step(st, records, now, io), where
--   io.lay(w) -> obj | nil            (nil: the square is not loaded, or a car stands on it)
--   io.lift(key, h)                   (h = { obj, x, y, z, side })
--   io.flush()  optional, after a reconcile (the server sends its lift list)
--------------------------------------------------------------------------
function SW.newState()
    return { have = {}, haveN = 0, dirty = true, nextAt = 0, laid = 0, lifted = 0, failed = 0,
             adopted = 0, dups = 0, planned = 0, lastWanted = 0 }
end

local wantedScratch, dropsScratch = {}, {}

function SW.step(st, records, now, io)
    local dirty = SW.planAll(records, now) or st.dirty
    local nPlanned = 0
    for _, rec in ipairs(records or {}) do if rec._swList then nPlanned = nPlanned + 1 end end
    if nPlanned ~= st.planned then dirty = true end
    st.planned = nPlanned
    if not dirty and now < st.nextAt then return false end

    local wanted = wantedScratch
    for k in pairs(wanted) do wanted[k] = nil end
    local nW = 0
    if SW.enabled then
        for _, rec in ipairs(records or {}) do
            for _, w in ipairs(rec._swList or {}) do
                if not wanted[w.key] then wanted[w.key] = w; nW = nW + 1 end
            end
        end
    end
    st.lastWanted = nW

    local drops = dropsScratch
    for k = #drops, 1, -1 do drops[k] = nil end
    for k in pairs(st.have) do
        if not wanted[k] then drops[#drops + 1] = k end
    end
    for _, k in ipairs(drops) do
        local h = st.have[k]
        st.have[k] = nil
        st.haveN = st.haveN - 1
        if io and io.lift then io.lift(k, h) end
        st.lifted = st.lifted + 1
    end

    local failed = false
    for k, w in pairs(wanted) do
        if not st.have[k] then
            if st.haveN >= SW.C.MAX then failed = true; break end
            local obj = io and io.lay and io.lay(w)
            if obj then
                st.have[k] = { obj = obj, x = w.x, y = w.y, z = w.z, side = w.side }
                st.haveN = st.haveN + 1
                st.laid = st.laid + 1
            else
                failed = true
                st.failed = st.failed + 1
            end
        end
    end
    if io and io.flush then io.flush() end
    st.dirty = false
    st.nextAt = now + (failed and SW.C.RETRY or SW.C.IDLE)
    st.pending = failed
    return true
end

-- adopt(st, key, obj) -> "adopted" | "dup" | "same"
-- A wall object found on a loading square (saved with the chunk while she was parked): taken
-- into the bookkeeping so the next reconcile keeps it if wanted and lifts it if not. A second
-- object under the same key is a duplicate the adapter removes.
function SW.adopt(st, x, y, z, side, obj)
    local k = SW.key(x, y, z, side)
    local h = st.have[k]
    if h then
        if h.obj == obj then return "same" end
        -- The handle we hold may be a CORPSE: its chunk unloaded, the engine reset the object and
        -- pooled it (RR_WorldObj's header), and the object now loading IS our wall. Keep the live
        -- one; calling it the duplicate removed our wall and kept a handle to somebody's floor.
        local W = RR.WorldObj
        if W and W.alive and not W.alive(nil, h.obj) then
            h.obj = obj
            st.adopted = st.adopted + 1
            return "adopted"
        end
        st.dups = st.dups + 1
        return "dup"
    end
    st.have[k] = { obj = obj, x = x, y = y, z = z, side = side }
    st.haveN = st.haveN + 1
    st.adopted = st.adopted + 1
    st.dirty = true
    return "adopted"
end

--------------------------------------------------------------------------
-- ejectPoint(rec, x, y) -> nx, ny, i   (nil when the point is on no enclosed tile)
--
-- The last pass of RR_Body.trainEject. A body (never one aboard -- every caller exempts the man
-- on a deck, a boarder and a seated rider before it asks) standing on an enclosed tile of a
-- walled unit is walled in with her: it goes sideways, away from her centreline, to the first
-- point past the tile line. Tiles owning an open doorway edge are left alone.
--------------------------------------------------------------------------
function SW.ejectPoint(rec, x, y)
    local units = SW.EJECT and rec and rec._swUnits
    if not (units and x and y) then return nil end
    local key = tk(floor(x), floor(y))
    for i, p in pairs(units) do
        if p.tiles[key] and not p.door[key] then
            local rx, ry = -p.fy, p.fx
            local w = (x - p.x) * rx + (y - p.y) * ry
            local s = (w >= 0) and 1 or -1
            local step, max = SW.C.OUT_STEP or 0.05, SW.C.OUT_MAX or 3
            local d = step
            while d <= max do
                local nx, ny = x + s * d * rx, y + s * d * ry
                if not p.tiles[tk(floor(nx), floor(ny))] then
                    local c = SW.C.OUT_CLEAR or 0
                    return nx + s * c * rx, ny + s * c * ry, i
                end
                d = d + step
            end
            return nil
        end
    end
    return nil
end

-- count(st) / unitsOf(rec) for the reports
function SW.count(st)
    return st and st.haveN or 0
end

-- phaseLine(st, records) -> one line for RR.SightWallClient.report() and /rrdump: the glass the
-- WORLD holds (st.have, what was really laid, by kind), against what the plans asked for, and the
-- caboose ends' open (walking) edges and fitted tiles.
function SW.phaseLine(st, records)
    local held = { W = 0, N = 0, gW = 0, gN = 0, cW = 0, cN = 0, R = 0 }
    for _, h in pairs((st and st.have) or {}) do
        if h.side and held[h.side] then held[h.side] = held[h.side] + 1 end
    end
    local g, o, f = 0, 0, 0
    for _, rec in ipairs(records or {}) do
        local s = rec._swStats
        if s then g, o, f = g + (s.glass or 0), o + (s.open or 0), f + (s.fit or 0) end
    end
    return string.format("windows=%s endfit=%s: glass held %d (planned %d), opaque %d, room cut %d, roof %d;"
        .. " caboose end edges left open for walking %d, end tiles fitted %d",
        tostring(SW.WINDOWS), tostring(SW.END_FIT), held.gW + held.gN, g, held.W + held.N,
        held.cW + held.cN, held.R, o, f)
end

print("[Railroader] RR_SightWall.lua: loaded OK (standing cars and a parked empty loco block sight)")

return SW
