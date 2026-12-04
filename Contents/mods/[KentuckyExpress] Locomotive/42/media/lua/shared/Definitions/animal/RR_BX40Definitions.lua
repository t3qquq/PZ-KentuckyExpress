--***********************************************************************
-- Railroader / RR_BX40Definitions  --  the 40-ft boxcar TEST SET animal types (DISPOSABLE)
--
-- Built by tools/make_boxcar40_test.py from the artist's first delivery (docs/cars/BoxcarTEST.zip):
--   rr_car_bx40          the riding car's body (shell + frame + crates, doorways open) -- kind car_bx40
--   rr_car_bx40_ldoor / _rdoor  its two sliding doors (RR_CarDoor; state on the car)   (never persisted)
--   rr_car_bx40_truck    ONE truck of it                                             (never persisted)
--   rr_car_bx40_coupler  ONE coupler of it                                           (never persisted)
--   rr_bx40s_<part>      the eight parts of the cut-away stand (RR_SpikeBoxcar), one origin
-- The riding types start with `rr_car_`, so RR_Cars' orphan sweep owns them like the dummy car's;
-- the stand's do NOT, and RR_SpikeBoxcar sweeps its own.
--
-- DELETE THIS FILE with 42/media/scripts/railroader_bx40_models.txt, RR_SpikeBoxcar.lua, every
-- RR_BX40*.fbx and both copies of RR_BX40*.png; pack_workshop.ps1 refuses to stage the set.
--
-- The recipe is RR_CarBoxDefinitions' (and RR_TruckDefinitions'), traps included: the grow
-- stage keyed by the TYPE NAME, the maxSize gene removed on a COPY of the cow's genes, no
-- shadow, silent, not collidable.
--***********************************************************************

AnimalDefinitions = AnimalDefinitions or {}
require("Railroader/RR_BX40Numbers")

local BODY, BOGEY = "RR_BX40", "RR_BX40_Bogey"
-- THE LIVERIES (V-2b, ROLLING_STOCK_DESIGN Part XI): one BREED per coat of paint, each naming its
-- own texture (media/textures/Body/, tools/make_boxcar40_test.py --skins). A painted type carries
-- all of them; RR_Consist.breedFor picks one by name. `rr` stays as the red one: it is the breed
-- every car spawned before V-2b carries in its save, and IsoAnimal.load looks a breed up BY NAME
-- (load:1416) -- a name that is gone loads as nil.
-- The final delivery (2026-10-03) brought nine coats: four colours, plain and lettered (_kl),
-- and the graffiti car. `blue` is still a breed name in saves from before it -- a brown map car
-- was painted blue then -- and keeps painting blue: a breed is a name, not a promise of colour.
local LIVERIES = { rr = BODY, red = BODY, red_kl = "RR_BX40_red_kl",
                   brown = "RR_BX40_brown", brown_kl = "RR_BX40_brown_kl",
                   blue = "RR_BX40_blue", blue_kl = "RR_BX40_blue_kl",
                   green = "RR_BX40_green", green_kl = "RR_BX40_green_kl",
                   graffiti = "RR_BX40_graffiti" }
local TYPES = {
    { "rr_car_bx40",         "RR_BX40_Body",    BODY, true },
    { "rr_car_bx40_truck",   "RR_BX40_Truck",   BOGEY },
    { "rr_car_bx40_coupler", "RR_BX40_Coupler", BOGEY },
    { "rr_car_bx40_ldoor",   "RR_BX40_LDoor",   BODY, true },
    { "rr_car_bx40_rdoor",   "RR_BX40_RDoor",   BODY, true },
    -- the far inner walls (2026-10-03): the stand's side walls, drawn through an open doorway
    { "rr_car_bx40_lwall",   "RR_BX40S_Left",   BODY },
    { "rr_car_bx40_rwall",   "RR_BX40S_Right",  BODY },
    -- the number plate (2026-10-03): one breed per number, "n<number>" (RR_Consist.numberOf)
    { "rr_car_bx40_num",     "RR_BX40_Number",  "RR_BX40_Num", "numbers" },
    -- HOLLOW BILL (2026-10-06): one decal per placement, one texture (RR_Consist.monikerOf)
    { "rr_car_bx40_bill1",   "RR_BX40_Bill1",   "RR_BX40_Bill" },
    { "rr_car_bx40_bill2",   "RR_BX40_Bill2",   "RR_BX40_Bill" },
    { "rr_car_bx40_bill3",   "RR_BX40_Bill3",   "RR_BX40_Bill" },
    { "rr_car_bx40_bill4",   "RR_BX40_Bill4",   "RR_BX40_Bill" },
    { "rr_car_bx40_bill5",   "RR_BX40_Bill5",   "RR_BX40_Bill" },
    { "rr_car_bx40_bill6",   "RR_BX40_Bill6",   "RR_BX40_Bill" },
    { "rr_car_bx40_bill7",   "RR_BX40_Bill7",   "RR_BX40_Bill" },
    { "rr_car_bx40_bill8",   "RR_BX40_Bill8",   "RR_BX40_Bill" },
    { "rr_bx40s_shell",      "RR_BX40S_Shell",  BODY },
    { "rr_bx40s_floor",      "RR_BX40S_Floor",  BODY },
    { "rr_bx40s_left",       "RR_BX40S_Left",   BODY },
    { "rr_bx40s_right",      "RR_BX40S_Right",  BODY },
    { "rr_bx40s_front",      "RR_BX40S_Front",  BODY },
    { "rr_bx40s_rear",       "RR_BX40S_Rear",   BODY },
    { "rr_bx40s_ldoor",      "RR_BX40S_LDoor",  BODY },
    { "rr_bx40s_rdoor",      "RR_BX40S_RDoor",  BODY },
    -- the doorway contours (2026-10-11): one flat colour
    { "rr_bx40s_ldoorline",  "RR_BX40S_LDoorLine", "RR_BX40_Line" },
    { "rr_bx40s_rdoorline",  "RR_BX40S_RDoorLine", "RR_BX40_Line" },
}

local function buildOne(A, TYPE, MODEL, SKIN, PAINTED)
    if A.animals[TYPE] then return end
    local car = copyTable(A.animals["cow"])
    car.bodyModel           = MODEL
    car.bodyModelSkel       = MODEL
    -- Task 3.G item 1: the mesh while a 3D renderer draws this model as PIECES (RR_BodyPieces,
    -- RR_PieceDefinitions): one millimetre triangle; AnimalVisual.getModelTest picks it for a live
    -- animal whose modData has headless = true, the engine's only per-instance mesh switch
    car.bodyModelHeadless   = "RR_LocoHidden"
    car.bodyModelSkelNoHead = MODEL
    car.modelscript         = MODEL
    car.bodyModelFleece     = nil
    car.textureSkinned      = nil
    car.animset             = "cow"

    car.stages   = { [TYPE] = { ageToGrow = 12 * 30 } }
    car.babyType = nil
    car.minAge   = 0

    car.genes = {}
    for k, v in pairs(A.genome["cow"].genes) do
        if v ~= "maxSize" then car.genes[k] = v end
    end

    -- the size tools/make_boxcar40_test.py builds against: 1.5 * 0.7 = 1.05 tiles per metre
    car.minSize    = 0.7
    car.maxSize    = 0.7
    car.animalSize = 0.5
    car.female     = true

    car.collidable    = false
    car.collisionSize = 0.1
    car.shadoww, car.shadowfm, car.shadowbm = 0, 0, 0
    car.idleSoundVolume = 0
    car.idleSoundRadius = 0

    if PAINTED == "numbers" then
        car.breeds = {}
        for _, num in ipairs(RR and RR.BX40Numbers or {}) do
            local tex = "RR_BX40_N" .. num
            car.breeds["n" .. num] = { name = "n" .. num, texture = tex, textureMale = tex }
        end
    elseif PAINTED then
        car.breeds = {}
        for name, tex in pairs(LIVERIES) do
            car.breeds[name] = { name = name, texture = tex, textureMale = tex }
        end
    else
        car.breeds = { ["rr"] = { name = "rr", texture = SKIN, textureMale = SKIN } }
    end
    car.group = TYPE

    A.animals[TYPE] = car
    A.stages = A.stages or {}
    A.stages[TYPE] = { stages = car.stages }
    A.genome = A.genome or {}
    A.genome[TYPE] = A.genome["cow"]
    A.breeds = A.breeds or {}
    A.breeds[TYPE] = { breeds = car.breeds }
end

local function buildTypes()
    local A = AnimalDefinitions
    if not (A.animals and A.animals["cow"]) then return false end
    if not (A.genome and A.genome["cow"]) then return false end
    for _, t in ipairs(TYPES) do buildOne(A, t[1], t[2], t[3], t[4]) end
    print("[Railroader] RR_BX40Definitions: " .. #TYPES .. " boxcar TEST types defined -- DISPOSABLE")
    return true
end

if not buildTypes() then
    print("[Railroader] RR_BX40Definitions: cow not ready at load; deferring to OnGameBoot")
    if Events and Events.OnGameBoot then
        Events.OnGameBoot.Add(buildTypes)
    end
end
