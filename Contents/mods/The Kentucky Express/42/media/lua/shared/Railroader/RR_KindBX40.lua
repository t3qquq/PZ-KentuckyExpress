--***********************************************************************
-- Railroader / RR_KindBX40  --  the 40-ft BOXCAR's kind, shared by every process
--
-- STEP 5-0 (2026-09-27, ROLLING_STOCK_DESIGN part XII, audit K1). This table lived in
-- client/RR_SpikeBoxcar.lua and was registered when THAT file loaded -- so a dedicated server,
-- which loads no client file, did not know the car had doors, a hold or a deck: RR_Hold.spec,
-- RR_CarDoor.list and RR_CarInterior.geom answered nil there and RR_Consist.halfCoupler 0. The
-- server half of the boxcar (step 5) stands on this table, so it is here now, and RR_SpikeBoxcar
-- reads it from RR.KindBX40 -- one definition.
--
-- THE FINAL MODEL (DrewGoodOne, docs/cars/BX40 1.0.rar, built 2026-10-03 by
-- tools/make_boxcar40_test.py) replaced the first pass's stretched mesh; the set is still DEV
-- and pack_workshop.ps1 refuses to stage while this file is in 42/, with RR_SpikeBoxcar.lua,
-- RR_BX40Definitions.lua and the RR_BX40* meshes, until it is declared shippable.
--***********************************************************************

require("Railroader/RR_Consist")
require("Railroader/RR_BX40Numbers")

RR = RR or {}
local K = {}
RR.KindBX40 = K

K.KIND = "car_bx40"
-- tools/make_boxcar40_test.py prints these (tiles, at 1.05 tiles per metre). mass: an EMPTY
-- 40-ft boxcar, ~20 t light weight.
K.DEF = { seats = 0, trucks = 2, bodyLength = 13.39, bodyWidth = 3.41, couplerOver = 0.52,
                truckFrac = 0.682, animal = "rr_car_bx40", mass = 20,
                truckAnimal = "rr_car_bx40_truck", truckAxleHalf = 0.89,
                couplerAnimal = "rr_car_bx40_coupler",
                -- THE NUMBER PLATE (owner, 2026-10-03): "KL" over the number, in the first panel
                -- of each side under the road name, its own part on the car's origin whose breed
                -- is the number (RR_Consist.numberOf; tools/make_car_numbers.py draws the pool)
                numberAnimal = "rr_car_bx40_num", numbers = RR.BX40Numbers,
                numberMarks = (RR.BX40Numbers and RR.BX40Numbers.MARKS) or "KL",
                -- HOLLOW BILL (owner, 2026-10-06): the chalk moniker of a man nobody has seen, on
                -- SOME cars -- a part like the plate, one single-quad decal per PLACEMENT (four
                -- low panels on each side; not the corrugated end walls), one shared texture
                -- (tools/make_car_moniker.py).
                -- RR_Consist.monikerOf picks which car carries it and where, from its id. `share`
                -- is the lore's number, one car in TEN (one tramp, ~25 K&L cars a year, chalk
                -- lasting ~2 years on a 400-car series). The owner tried one in five and came back
                -- to ten (2026-10-06), after a test build with the mark on every car showed it
                -- reads on every livery.
                moniker = { share = 0.10, animals = { "rr_car_bx40_bill1", "rr_car_bx40_bill2",
                    "rr_car_bx40_bill3", "rr_car_bx40_bill4", "rr_car_bx40_bill5",
                    "rr_car_bx40_bill6", "rr_car_bx40_bill7", "rr_car_bx40_bill8" } },
                -- the roof above the rails, tiles: RR_BX40_Body.fbx Z max 4.600 m at 1.05 tiles/m
                -- (RR_Cutaway: how far toward the camera the car can hide a player)
                cutHeight = 4.83,
                -- THE LIVERIES (V-2b, ROLLING_STOCK_DESIGN Part XI): one BREED per coat of paint in
                -- RR_BX40Definitions (body and doors alike), chosen by RR_Consist.breedFor. Four
                -- colours, each plain or lettered KNOX & LOUISVILLE (_kl), and the graffiti car
                -- (the final delivery, 2026-10-03). Which map car wears which is decided once, in
                -- tools/make_vanilla_cars.py, and written into RR_VanillaCarsData.
                skins = { red = true, red_kl = true, brown = true, brown_kl = true, blue = true,
                          blue_kl = true, green = true, green_kl = true, graffiti = true }, skin = "red",
                -- THE INSIDE (RR_CarInterior, 2026-09-24), measured off RR_BX40S_*.fbx and
                -- converted at 1.05 tiles/m and sqrt(6) tiles per level: the deck is the top face
                -- of Floor at Z 1.048 m above the rail (1.076 in the first pass; re-measured on the
                -- final model 2026-10-03), inner walls |X| 1.346 m, end walls |Y|
                -- 6.185 m, doorways |Y| <= 1.492 m on both sides. floorWid: in a doorway the
                -- deck's top face (Z 1.048) reaches |X| 1.429 m -- outboard of the wall line;
                -- read off RR_BX40S_Floor.fbx 2026-09-25 (RR_CarBoard: where a zombie stands).
                -- A doorway's wOut / z1 (RR_CarDoor's contour, 2026-09-26): cut in the side skin
                -- at |X| 1.429 m, from the sill to the lintel at Z 4.319 m (RR_BX40_Body.fbx).
                -- floor: what a step on the deck sounds like (RR_CarFloor, 2026-09-27) -- planks.
                -- walkLen: the CRATES (owner, 2026-10-04). The final model stands a stack of
                -- crates against BOTH end walls, the full inner width, from |Y| 6.185 m in to
                -- |Y| 4.840 m (BX40 1.1 Body, read off the FBX 2026-10-04) = 5.082 tiles. A man
                -- (and a zombie on the deck) walks only between them; halfLen stays the wall line
                -- (the hold, the cut-away, the blow through a wall, "is he on the deck").
                interior = { deckZ = 0.4492, halfLen = 6.494, walkLen = 5.082, halfWid = 1.413, floorWid = 1.500, floor = "Wood",
                             doors = { { c = 0, half = 1.567, wOut = 1.500, z1 = 1.8514 } } },
                -- THE HOLD (RR_Hold / RR_CarHold, owner 2026-09-24): 1000 units as ten
                -- sections of 100, one per tile along the deck (ROLLING_STOCK_DESIGN §4.3a).
                hold = { sections = 10, capacity = 100 },
                -- THE SLIDING DOORS (RR_CarDoor, 2026-09-24), printed by the tool: their own
                -- models on the car's origin, hung outboard and CLOSED in the mesh; `slide` is
                -- how far along u (the drawn facing) the door travels to open -- one door length,
                -- LDoor toward the car's front, RDoor toward its back. `c`/`half` = its span.
                carDoors = {
                    { side = -1, animal = "rr_car_bx40_ldoor", c = 0, half = 1.685, slide = 3.370, axis = "-X" },
                    { side = 1,  animal = "rr_car_bx40_rdoor", c = 0, half = 1.685, slide = -3.370, axis = "+X" } },
                -- THE FAR INNER WALLS (owner, 2026-10-03): the stand's side walls as riding parts,
                -- drawn from OUTSIDE while the door on the other side is open
                -- (RR_CarDoor.farWallShown) -- so the doorway shows the inside of the car, not the
                -- back of the lettered outer skin. `side` = the wall's own side (-1 = model -X).
                farWalls = {
                    { side = -1, animal = "rr_car_bx40_lwall" },
                    { side = 1,  animal = "rr_car_bx40_rwall" } },
                -- the cut-away set drawn while he is inside, on the car's origin; `axis` is the
                -- model axis a part's outward face points along (S4), nil = never near. The two
                -- doors are NOT here: the riding doors (carDoors) are drawn in and out alike,
                -- at their real position, near one hidden by the same rule.
                interiorParts = { prefix = "rr_bx40s_", parts = {
                    { name = "Shell", shell = true }, { name = "Floor" },
                    { name = "Left", axis = "-X" },   { name = "Right", axis = "+X" },
                    { name = "Front", axis = "-Y" },  { name = "Rear", axis = "+Y" },
                    -- the doorway contours (owner, 2026-10-11): an open doorway whose door has
                    -- dissolved, outlined by thin bars on the car's origin -- meshes, so they
                    -- cannot jiggle against the car the way the UI overlay did. `lineDoor` = the
                    -- door's side (RR_CarInteriorClient.lineAlpha; the cut-away draws them too)
                    { name = "LDoorLine", lineDoor = -1 }, { name = "RDoorLine", lineDoor = 1 } } } }

if RR.Consist and RR.Consist.KINDS then
    RR.Consist.KINDS[K.KIND] = K.DEF
end

print("[Railroader] RR_KindBX40 loaded (boxcar kind " .. K.KIND .. ", final model -- a DEV set, not shipped yet)")
