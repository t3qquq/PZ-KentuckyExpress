--***********************************************************************
-- Railroader / RR_KindCB  --  the CABOOSE's kind, shared by every process
--
-- Task 3.F PHASE 1 (2026-10-08, ROLLING_STOCK_DESIGN part XVI): the riding car. It couples,
-- rides, uncouples, reloads and stands on a server like any car; NOTHING INSIDE IT WORKS YET --
-- no stairs to climb, no furniture, no room, no spawn (the end doors open since phase 2, from the
-- ground). In shared/ from the first
-- line, the lesson of step 5-0: a kind registered by a client file is a car a dedicated server
-- does not know.
--
-- THE MODEL is the artist's TEXTURED delivery 0.9v (DrewGoodOne, 2026-10-20, docs/cars/Caboose/
-- "CabooseCar 0.9v.rar"; the first, untextured one was CB.rar, 2026-10-08), built by
-- tools/make_caboose.py. 0.9v against the first: the inside is painted, the end walls are 0.10 m
-- thick with the door hung IN the jamb (mid-wall), both hinges are on the OTHER side of their
-- doorway, the electrical panel moved to the bunk side of the rear door, the sink got a basin and a
-- tap above the counter, the fridge is narrower and chair A sits 0.09 tiles nearer its end wall. Every number below is PRINTED by that tool -- re-run it, never retype
-- one. The set is DEV: pack_workshop.ps1 and tools/make_handout_zip.py refuse to stage while this
-- file, RR_CBDefinitions.lua, railroader_cb_models.txt or any RR_CB* mesh/texture is in 42/.
--
-- THE TRUCKS AND COUPLERS ARE THE BOXCAR'S (owner, 2026-10-08, decision 1): the delivery has
-- none. When the artist's own arrive this is one line each (truckAnimal / couplerAnimal), and
-- truckAxleHalf with them. So the caboose depends on RR_BX40Definitions -- also a dev set.
--
-- THE END DOORS ARE HINGED (decision 2) and SWING INWARD 90 degrees (phase 2, 2026-10-08):
-- `carDoors` of RR_CarDoor's type "swing", so they share the sliding door's whole path -- E and
-- the menu, `cardoor`, the wire `d`, the save, `passable`. Each mesh's origin is ON ITS HINGE in
-- plan, the wall vertex the tool binds it to, and the part turns about that vertical axis.
-- IN HEIGHT THE ORIGIN IS ON THE RAIL, like every other part (owner, 2026-10-08): the first build
-- put it on the hinge's foot, 0.46 of a level up, and a part is an IsoAnimal -- an IsoPlayer -- so
-- the engine's updateFalling dropped it between our writes and every ~0.4 s it LANDED, playing a
-- human cry from the caboose. A part above the car's z falls; none may stand there. Since phase 3
-- a door is opened FROM ITS PLATFORM or from inside at its doorway (RR_CarDoor.at); phase 2's
-- reach from the ground (atEnd) is gone. Phase 1 kept them in a field of their own, `hingeDoors`;
-- it is gone.
--
-- THE INSIDE IS LIVE SINCE PHASE 3 (2026-10-08): DEF.interior / DEF.interiorParts (K.INTERIOR and
-- K.INTERIOR_PARTS are the same tables, kept as names). Unlike the boxcar's it has NO side
-- doorways (`doors` is absent): the way in is WALKING -- up one of four corner stairs onto an end
-- platform, through the end doorway into the cabin. RR_CarInterior builds its walking ZONES from
-- `endDoors` / `platform` / `stairs` / `furniture` (RR_CarInterior.isEnd). The consumers that are
-- not for this shape yet stand down on it by that same test (the boarders -- phase 8; the hold --
-- phase 4: the kind carries no `hold`).
--***********************************************************************

require("Railroader/RR_Consist")

RR = RR or {}
local K = {}
RR.KindCB = K

K.KIND = "car_cb"

-- tools/make_caboose.py (2026-10-08), tiles at 1.05 per metre, levels at sqrt(6) tiles:
--   bodyLength  2 x 4.852 m -- the outermost underframe (the platforms' end beams)
--   bodyWidth   2 x 1.685 m -- the cupola's eaves, the widest point of the Shell (the boxcar's rule)
--   couplerOver the BOXCAR's coupler, 0.498 m past the sill: 11.23 tiles over the couplers
--   truckFrac   bolsters at |Y| 2.7389 m / 4.852 m (two crosswise Body components under the floor)
--   cutHeight   the stovepipe's top, 4.655 m (RR_Cutaway: how far toward the camera it can hide him)
-- mass: an empty wooden caboose, ~25 t (the 3.B-1 dummy box was built to the same figure).
K.DEF = { seats = 0, trucks = 2, bodyLength = 10.19, bodyWidth = 3.54, couplerOver = 0.52,
          truckFrac = 0.5645, animal = "rr_car_cb", mass = 25,
          truckAnimal = "rr_car_bx40_truck", truckAxleHalf = 0.89,
          couplerAnimal = "rr_car_bx40_coupler",
          cutHeight = 4.89,
          -- TWO liveries (v1.0.1, 2026-10-25): red KL 3 (the default) and yellow KL 5. `rr` is
          -- the breed every car type carries; `red` / `yellow` are the names breedFor hands addAnimal.
          skins = { red = true, yellow = true }, skin = "red",
          -- THE LIT WINDOWS (owner, 2026-10-15): the closed body's skin while the cabin light BURNS
          -- (switched on and powered) -- RR_CB_lit, the same atlas with all fourteen panes in the
          -- emissive key of its shader rr_cb (tools/make_caboose.py) -- and the one it wears otherwise.
          -- RR_CaboosePowerClient.applySkin binds them.
          litSkin = { off = "RR_CB", on = "RR_CB_lit" },
          -- per livery (keyed by the breed the car's animal wears); litSkin is the default
          litSkins = { red = { off = "RR_CB", on = "RR_CB_lit" },
                       yellow = { off = "RR_CB_Y", on = "RR_CB_Y_lit" } },
          -- THE HINGED END DOORS (phase 2, RR_CarDoor type "swing"). Each is its own part whose
          -- mesh origin is the hinge IN PLAN, posed at (u, w) in the car's DRAWN frame (u along
          -- the drawn facing = model -Y, w along model +X) and at the car's own z -- no height
          -- field, on purpose (see the header). The tool's hinge = the end wall's vertex (-+0.4299,
          -- -+3.9611) m (0.9v: mid-wall, in the jamb -- u is NOT the wall's outer face any more).
          -- `front` hangs in our FRONT end wall (model -Y, end B, the stove end).
          --   side   the ADDRESS (save key, wire bit, cardoor): front -1 = rrDoorL = bit 1, rear +1
          --          = rrDoorR = bit 2 (owner, 2026-10-08)
          --   width  the leaf, 0.8598 m; leaf = which way along w the SHUT leaf runs from the hinge
          --          (measured off the FBX, 0.9v: FDoor x 0..+0.8598, RDoor -0.8598..0)
          --   c, half, z0, z1  the end doorway (the contour): the wall's outer face (4.214 since 0.9v),
          --          |w| < 0.451,
          --          floor 0.4638 to lintel 1.2784 levels
          --   soundOpen / soundClose  vanilla's ordinary metal door -- the sound of her own cab door
          --          (owner, 2026-10-08); the swing takes RR_CarDoor.C.SWING_TIME (0.22 s)
          -- axis: the end wall the door hangs in (RR_CarInterior.near) -- seen from inside, a door
          -- on the camera's side dissolves WITH its wall (phase 3; the audit found it never would)
          carDoors = {
              { side = -1, type = "swing", name = "front", animal = "rr_car_cb_fdoor", axis = "-Y",
                u = 4.1592, w = -0.4514, width = 0.9028, leaf = 1,
                c = 4.214, half = 0.451, z0 = 0.4638, z1 = 1.2784,
                soundOpen = "MetalDoorOpen", soundClose = "MetalDoorClose" },
              { side = 1, type = "swing", name = "rear", animal = "rr_car_cb_rdoor", axis = "+Y",
                u = -4.1592, w = 0.4514, width = 0.9028, leaf = -1,
                c = -4.214, half = 0.451, z0 = 0.4638, z1 = 1.2784,
                soundOpen = "MetalDoorOpen", soundClose = "MetalDoorClose" } } }

-- THE INSIDE, measured (DEF.interior since phase 3; see the header).
--   deckZ      the floor: Body's largest upward plane at 1.082 m (26.7 m2) = 0.4638 of a level
--   halfLen    the inner end walls |Y| 3.913 m; halfWid the inner side walls |X| 1.372 m
--   endDoors   the end doorways: |X| < 0.4299 m, floor to 2.9823 m, in the wall from its inner
--              face (4.109) to its outer face (4.214; 4.159 before 0.9v) -- decision 8's "in the
--              doorway" box; the door hangs between them, at 4.159
--   platforms  |u| from the wall's outer face 4.214 to the sill 5.094, |w| <= 0.925 between the
--              stairs (the floor runs full width in a 5 cm strip at each end of the platform)
--   stairs     four corners, descending SIDEWAYS: treads at 0.3352 / 0.2062 / 0.0776 of a level,
--              |w| 0.925 (the floor's edge) -> 1.624 (the bottom tread's outer edge), |u| 4.214..4.958
--   windows    both sides at u 2.871..3.565, -2.073..-1.379, -3.565..-2.871; z 0.9006..1.1840 lvl
--   walls' top 1.4069 lvl; the hinges' foot is on the floor, 0.4638 lvl (the door parts
--              themselves stand at z 0)
--   furniture  Body components standing on the floor inside the walls, merged into rectangles
--              (the tool's `furniture:` lines, u0..u1 / w0..w1 tiles, top in levels): obstacles to
--              a walker (phase 3); what each one IS is phase 4's business. By u: two chairs and their
--              backs, the table, the stove, the two cabinets to the ceiling in the middle, the bunk.
--              Since 0.9v nothing starting 0.6 m above the floor is one (the panel, the sink's basin
--              and tap, the stove's pipe): merged, the panel widened the bunk into the aisle.
--   The stairs are walked as VANILLA'S STAIRS are (owner, 2026-10-08: IsoGridSquare.getApparentZ
--   is a continuous ramp across a stair square): the height runs linearly from the rail at the
--   bottom tread's outer edge (wLow) to the floor at the platform's edge (wTop) -- and at each
--   tread's middle that ramp is within 0.06 of a level of the tread's own height (0.0776 exactly
--   at the bottom one).
K.INTERIOR = { deckZ = 0.4638, halfLen = 4.109, halfWid = 1.441, floor = "Wood",
               wallOut = 4.214, wallTop = 1.4069,
               endDoors = { half = 0.451, z1 = 1.2784 },
               platform = { u0 = 4.214, u1 = 5.094, halfW = 0.925 },
               stairs = { u0 = 4.214, u1 = 4.958, wTop = 0.925, wLow = 1.624,
                          treads = { 0.3352, 0.2062, 0.0776 } },
               windows = { { u0 = 2.871, u1 = 3.565 }, { u0 = -2.073, u1 = -1.379 },
                           { u0 = -3.565, u1 = -2.871 }, z0 = 0.9006, z1 = 1.1840 },
               furniture = {
                   { u0 = 3.699, u1 = 3.849, w0 = 0.767, w1 = 1.187, top = 0.8734 },
                   { u0 = 3.300, u1 = 3.720, w0 = 0.767, w1 = 1.187, top = 0.6567 },
                   { u0 = 1.850, u1 = 3.130, w0 = 0.507, w1 = 1.462, top = 0.7943 },
                   { u0 = 2.110, u1 = 2.635, w0 = -1.349, w1 = -0.614, top = 0.8090 },
                   { u0 = 1.383, u1 = 1.803, w0 = 0.767, w1 = 1.187, top = 0.6567 },
                   { u0 = 1.254, u1 = 1.403, w0 = 0.767, w1 = 1.187, top = 0.8734 },
                   { u0 = -1.023, u1 = 1.077, w0 = 0.622, w1 = 1.462, top = 1.4069 },
                   { u0 = -1.023, u1 = 1.077, w0 = -1.462, w1 = -0.622, top = 1.4069 },
                   { u0 = -4.109, u1 = -1.008, w0 = -1.488, w1 = -0.858, top = 0.8282 },
                   { u0 = -2.017, u1 = -1.115, w0 = 0.832, w1 = 1.462, top = 0.8282 },
                   { u0 = -4.032, u1 = -2.247, w0 = 0.727, w1 = 1.462, top = 0.8739 } } }
K.DEF.interior = K.INTERIOR
K.DEF.numberMarks = "KL"   -- phase 10c: the caboose carries its own number (u.number, rrCarNum); KL 3 / KL 5,
                            -- painted on its two liveries (owner 2026-10-16: reporting marks, no ampersand)
-- the cut-away / inside set (RR_CBS_*): drawn while he is inside (decision 8), and the cut-away's floor
K.INTERIOR_PARTS = { prefix = "rr_cbs_", parts = {
    { name = "Shell", shell = true }, { name = "Floor" },
    { name = "Left", axis = "-X" },   { name = "Right", axis = "+X" },
    { name = "Front", axis = "-Y" },  { name = "Rear", axis = "+Y" },
    -- the CONTOURS (owner, 2026-10-10): thin bars, drawn as strongly as what they outline is gone --
    -- a tall cabinet dissolved with its side wall (`line` = that wall), an end doorway whose door has
    -- dissolved while it stands open (`lineDoor` = the door's side). Meshes, so they are drawn in the
    -- world pass and cannot jiggle against the car the way the UI overlay's lines did.
    { name = "CabNLine", line = "Left" }, { name = "CabPLine", line = "Right" },
    { name = "FDoorLine", lineDoor = -1 }, { name = "RDoorLine", lineDoor = 1 } } }
K.DEF.interiorParts = K.INTERIOR_PARTS

-- THE WORKING FURNITURE (phase 4, RR_CabooseFix; spike S-CB1 and the owner's decisions, §16.9).
--   fixtures      the pieces that get a hidden VANILLA object on the level-0 square under them while
--                 the car stands: (u, w) the point the square is taken under (the piece's seat / mattress
--                 middle, off the furniture rectangles above); a chair's sprite is picked by the way its
--                 sitter faces (faceU: -1 = toward -u) -- the chairs face each other across the table
--   fixtureBoxes  the CLICK shapes: every connected component of the furniture mesh (CB Body inside the
--                 walls, the converter's own filter, the aisle chair gone) as its own box -- key, u0, u1,
--                 w0, w1 (tiles), z0, z1 (levels above the car's z) -- measured headless-Blender off the
--                 delivery, 2026-10-09; re-measured off 0.9v 2026-10-20. The flat thing on the rear end
--                 wall (first delivery: above the sink, w -1.192..-0.667; 0.9v: above the bunk, w
--                 0.569..1.094) was left out in phase 4 -- clicks on that wall opened the sink (owner, in
--                 game) -- and is back since phase 5 as the ELECTRICAL PANEL. The table, the stove, the sink and the fridge are clickable here
--                 already and get their objects in a later pass.
--   fixtureLockers the CONTAINERS, all on ONE hidden anchor that follows the car (owner's capacities,
--                 2026-10-09: cabinets 2 x 40, fridge 20; unpowered = warm until phase 5)
--   hold          "the car's floor": RR_Hold, 2 sections of 50 (part XIV wakes on it)
-- OUR OWN TILES (tools/make_caboose_tiles.py -> 42/media/rr_caboose_01.tiles, tiledef 4817 in 42/mod.info,
-- seating in common/media/seating.txt): vanilla's sit draws the sitter at the object SQUARE's level + the
-- tile's seat height, so a vanilla chair sat him on the rails (owner, in game 2026-10-09); ours carry the
-- seat height PLUS the floor. Tiles 0..3 = chair S/E/N/W, 4..7 = bed with its length along S/E/N/W, 9 = the work surface, 8 = the
-- stove (fixtureStove, below) --
-- a bed's sprite is picked by its length (faceU = +1: along +u), a chair's by where its sitter faces.
local CHAIRS = { S = "rr_caboose_01_0", E = "rr_caboose_01_1", N = "rr_caboose_01_2", W = "rr_caboose_01_3" }
K.DEF.fixtures = {
    { key = "bunk",   kind = "bed",   u = -3.140, w = 1.095, faceU = 1,
      sprites = { S = "rr_caboose_01_4", E = "rr_caboose_01_5", N = "rr_caboose_01_6", W = "rr_caboose_01_7" } },
    { key = "chairA", kind = "chair", u = 3.510,  w = 0.977, faceU = -1, sprites = CHAIRS },
    { key = "chairB", kind = "chair", u = 1.593,  w = 0.977, faceU = 1,  sprites = CHAIRS },
    -- THE WORK SURFACE (owner, 2026-10-16): vanilla AnySurfaceCraft recipes want a GenericCraftingSurface
    -- object on the player's own square or one he can reach to (IsoGridSquare.canReachTo: |dx|, |dy| <= 1),
    -- so a long piece takes one object per ~0.7 tile, near its aisle edge (RR_CabooseFix.plan lays one per
    -- square). Tile 9 = rr_caboose_01_9. Keys are not click-box keys: a click on the table opens nothing new.
    { key = "counter1", kind = "surface", u = -3.800, w = -0.950, sprite = "rr_caboose_01_9" },
    { key = "counter2", kind = "surface", u = -3.100, w = -0.950, sprite = "rr_caboose_01_9" },
    { key = "counter3", kind = "surface", u = -2.400, w = -0.950, sprite = "rr_caboose_01_9" },
    { key = "counter4", kind = "surface", u = -1.700, w = -0.950, sprite = "rr_caboose_01_9" },
    { key = "counter5", kind = "surface", u = -1.100, w = -0.950, sprite = "rr_caboose_01_9" },
    { key = "fridgetop1", kind = "surface", u = -1.900, w = 0.920, sprite = "rr_caboose_01_9" },
    { key = "fridgetop2", kind = "surface", u = -1.300, w = 0.920, sprite = "rr_caboose_01_9" },
    { key = "table1", kind = "surface", u = 2.000, w = 0.600, sprite = "rr_caboose_01_9" },
    { key = "table2", kind = "surface", u = 2.500, w = 0.600, sprite = "rr_caboose_01_9" },
    { key = "table3", kind = "surface", u = 3.000, w = 0.600, sprite = "rr_caboose_01_9" },
}
-- THE COUNTER BY THE SINK IS FOUR PIECES (owner, 2026-10-20, off the 0.9v texture): its front (w -0.858)
-- carries four painted fronts -- at the rear end wall the MINI-FRIDGE (a small door over a big one, px
-- 156..237 of the atlas), then three double-door CUPBOARDS (px 20..145) -- so its one mesh component is
-- cut into four click boxes at the fronts' own seams (u -3.721 / -2.740 / -1.874). The basin and the tap
-- above it stay "sink" (the tank). The box across the aisle at the bunk's foot, the "fridge" until 0.9v, is
-- painted as a double-door cupboard too (px 20..145 on its aisle face): cupboard4.
-- v1.0 (artist, 2026-10-25; owner in game): the FRIDGE moved -- its white door (atlas px 636..709 x 200..280)
-- is the third front from the rear end wall, u -2.740..-1.874, between two full cupboards; the narrow front
-- at the wall (px 156..237, half a cupboard's width) is a HALF-SIZE cupboard. From the rear end wall: half
-- cupboard, cupboard, fridge, cupboard. The container keys/types are unchanged (a save format); only which
-- front opens which moved.
K.DEF.fixtureBoxes = {
    { "cupboard1", -4.109, -3.721, -1.488, -0.858, 0.4638, 0.8282 },
    { "cupboard2", -3.721, -2.740, -1.488, -0.858, 0.4638, 0.8282 },
    { "fridge",    -2.740, -1.874, -1.488, -0.858, 0.4638, 0.8282 },
    { "cupboard3", -1.874, -1.008, -1.488, -0.858, 0.4638, 0.8282 },
    { "bunk",     -4.032, -2.247,  0.727,  1.462, 0.4638, 0.6139 },
    { "bunk",     -4.032, -2.247,  1.389,  1.462, 0.6226, 0.8739 },
    { "sink",     -3.846, -3.426, -1.365, -0.945, 0.8282, 1.0425 },
    { "sink",     -3.507, -3.232, -1.171, -1.139, 0.8843, 0.9199 },
    { "sink",     -3.454, -3.403, -1.189, -1.121, 0.8996, 0.9273 },
    { "sink",     -3.351, -3.304, -1.178, -1.132, 0.9199, 0.9265 },
    { "cupboard4", -2.017, -1.115,  0.832,  1.462, 0.4638, 0.8282 },
    { "cabinetN", -1.023,  1.077, -1.462, -0.622, 0.4638, 1.4069 },
    { "cabinetP", -1.023,  1.077,  0.622,  1.462, 0.4638, 1.4069 },
    { "chairB",    1.254,  1.384,  0.767,  0.809, 0.6185, 0.8734 },
    { "chairB",    1.254,  1.384,  1.145,  1.187, 0.6185, 0.8734 },
    { "chairB",    1.282,  1.403,  0.767,  1.187, 0.6889, 0.8602 },
    { "chairB",    1.383,  1.425,  0.767,  0.809, 0.4638, 0.6353 },
    { "chairB",    1.383,  1.803,  0.767,  1.187, 0.4638, 0.6567 },
    { "table",     1.850,  3.130,  0.507,  1.462, 0.4638, 0.7943 },
    { "stove",     2.110,  2.635, -1.349, -0.614, 0.4638, 0.8090 },
    { "stove",     2.211,  2.512, -0.986, -0.686, 0.8084, 0.8181 },
    { "stove",     2.281,  2.458, -1.253, -1.099, 0.7560, 1.4143 },
    { "chairA",    3.300,  3.720,  0.767,  1.187, 0.4638, 0.6567 },
    { "chairA",    3.699,  3.820,  0.767,  1.187, 0.6889, 0.8602 },
    { "chairA",    3.718,  3.849,  0.767,  0.809, 0.6185, 0.8734 },
    { "chairA",    3.718,  3.849,  1.145,  1.187, 0.6185, 0.8734 },
    -- THE ELECTRICAL PANEL (phase 5, owner 2026-10-12: "left of the end door, on the sink's side"): the
    -- flat box the artist modelled on the rear end wall -- left out of these boxes in phase 4 because a
    -- click there opened the sink. It opens the panel's own menu now (lamps, fridge). 0.9v moved it to
    -- the OTHER side of the rear door, above the bunk's head (the artist's call, with the hinges).
    { "panel",    -4.109, -4.004,  0.569,  1.094, 0.9570, 1.1713 },
}
-- the pieces drawn WITH A SIDE WALL of the inside set (tools/make_caboose.py, owner 2026-10-10): the two
-- tall cabinets dissolve with their wall when it is on the camera's side, so their click boxes are left
-- out while that wall is hidden -- a click goes through to what the cabinet no longer hides
K.DEF.fixtureWall = { cabinetN = "Left", cabinetP = "Right" }
-- type = the ItemContainer type: a SAVE FORMAT (ItemContainer.save writes it raw) -- never rename.
-- The anchor's containers are matched to these by TYPE and order within the type (RR_CabooseFix.lockerSlots),
-- never by index, so a locker may be appended: an anchor built before it gets it when next met.
-- The four cupboards (owner, 2026-10-20): three in the counter by the sink, one at the bunk's foot.
-- sound: vanilla's own container sounds (owner, 2026-10-20), the ones vanilla's tiles of the same kind carry
-- as ContainerOpenSound / ContainerCloseSound (tiledefinitions_noiseworks.patch): a wardrobe
-- (WardrobeWoodLarge*), a kitchen counter's small doors (DoorWoodSmall*, fixtures_counters_01), a fridge
-- (OpenFridge / CloseFridge). Our anchor is a bare IsoObject whose sprite carries none, and a container's own
-- sound fields are not saved, so RR_CabooseFixClient sets them on every match (ItemContainer.setOpenSound) --
-- then ISInventoryPage plays them itself, on a click in the button list and when the window opens or closes.
local CAB = { open = "WardrobeWoodLargeOpen", close = "WardrobeWoodLargeClose" }
local CUP = { open = "DoorWoodSmallOpen",     close = "DoorWoodSmallClose" }
local TOOL = { open = "LockerMetalOpen",      close = "LockerMetalClose" }    -- vanilla's metal locker (owner, 2026-10-20)
K.DEF.fixtureLockers = {
    { key = "cabinetP",  type = "rrcbcabinet",  capacity = 40, sound = CAB },
    { key = "cabinetN",  type = "rrcbcabinet",  capacity = 40, sound = CAB },
    { key = "fridge",    type = "rrcbfridge",   capacity = 20, sound = { open = "OpenFridge", close = "CloseFridge" } },
    { key = "cupboard1", type = "rrcbcupboard", capacity = 10, sound = CUP },   -- the half-width one at the rear wall (v1.0)
    { key = "cupboard2", type = "rrcbcupboard", capacity = 20, sound = CUP },
    { key = "cupboard3", type = "rrcbcupboard", capacity = 20, sound = CUP },
    { key = "cupboard4", type = "rrcbcupboard", capacity = 20, sound = CUP },
    -- THE TWO TOOLBOXES UNDER THE FRAME (owner, 2026-10-20): the flat boxes hung under the floor at the
    -- middle of each side (two identical 8-vertex components of RR_CB_Body, 1.22 x 0.49 x 0.36 m; the
    -- taller box beside the right one and the two air reservoirs on the left are not them). Reached FROM
    -- THE GROUND beside that side (RR_CabooseFix.reachOutside), never from the cabin. `outside` = the
    -- box's plan in the car frame, tiles (u along, w across; w > 0 = Right) and its height in levels,
    -- measured off the mesh: u = -Y * 1.05, w = X * 1.05, z = Z * 1.05 / sqrt(6).
    { key = "toolboxR", type = "rrcbtoolbox", capacity = 20, sound = TOOL,
      outside = { u0 = -0.126, u1 = 1.157, w0 = 1.020, w1 = 1.537, z0 = 0.207, z1 = 0.362 } },
    { key = "toolboxL", type = "rrcbtoolbox", capacity = 20, sound = TOOL,
      outside = { u0 = 0.113, u1 = 1.395, w0 = -1.537, w1 = -1.020, z0 = 0.207, z1 = 0.362 } },
}
-- THE LOOT PANEL'S ORDER (owner, 2026-10-25): the cabin's containers listed as they stand, never in the
-- order above (which is a save format: the anchor's containers are matched by type and order within a
-- type). The sink's side from the rear end wall -- half cupboard, cupboard, fridge, cupboard, the tall
-- cabinet -- then across the aisle the cupboard at the bunk's foot and the other tall cabinet; the stove
-- comes last. Numbers in the names ("Cupboard 2", "Cabinet 1") count in THIS order.
K.DEF.fixtureList = { "cupboard1", "cupboard2", "fridge", "cupboard3", "cabinetN", "cupboard4", "cabinetP" }
K.DEF.hold = { sections = 2, capacity = 50 }
-- noCargo: the floor is the crew's, not freight -- the vanilla-car replacement (RR_VanillaCarsWork,
-- VP.takesCargo) never hands a caboose another car's overflow (owner, 2026-10-12)
K.DEF.noCargo = true
-- THE STOVE AND THE SINK (phase 4 second pass, owner 2026-10-11; §16.9):
--   fixtureStove  a hidden vanilla IsoFireplace (our tile rr_caboose_01_8, container rrcbstove 15) on the
--                 level-0 square under (u, w) -- the middle of the stove's floor box. It RIDES WITH THE
--                 CAR: followed while she stands, while somebody is aboard, or while it burns -- fire, heat,
--                 light and cooking on the move. Starts cold and empty. `key` = the click box it answers.
--   fixtureTank   the water tank under the sink: a FluidContainer on the containers' anchor (`capacity`
--                 litres, starts EMPTY), `name` = its FluidContainer name (Fluids.json Fluid_Container_<name>).
--                 `key` = the click box it answers.
-- sound: vanilla's stove door (appliances_cooking_01's ContainerOpen/CloseSound), as for the lockers
K.DEF.fixtureStove = { key = "stove", u = 2.3725, w = -0.9815, sprite = "rr_caboose_01_8",
                       sound = { open = "StoveDoorOpen", close = "StoveDoorClose" } }
K.DEF.fixtureTank  = { key = "sink", capacity = 40, name = "RRCabooseTank" }
-- THE ELECTRICITY (phase 5, RR_CaboosePower; owner 2026-10-12):
--   fixturePanel  the click box that opens the panel's switches (lamps, fridge) -- `key` above
--   cabinLamps    the cabin lamps' light: warm colour, `level` the lit tile's light, `radius` in tiles,
--                 (u, w) where their own sources stand when no window light burns. LEVEL 1.0 (owner,
--                 2026-10-12: after the window light went down to 0.3 the lamps at 0.70 changed nothing --
--                 0.35 / 0.30 / 0.23 against a window source of ~0.24, per channel the brighter of the two):
--                 the most a source can be and keep its warm tint (the engine doubles a channel)
K.DEF.fixturePanel = { key = "panel" }
K.DEF.cabinLamps = { level = 1.0, radius = 4, colour = { 1.00, 0.92, 0.78 },
                     { u = 2.30, w = 0.0 }, { u = -2.10, w = 0.0 } }

if RR.Consist and RR.Consist.KINDS then
    RR.Consist.KINDS[K.KIND] = K.DEF
end

print("[Railroader] RR_KindCB loaded (caboose kind " .. K.KIND .. ", phase 3 -- a DEV set, not shipped yet)")
