--***********************************************************************
-- Railroader / RR_CBDefinitions  --  the CABOOSE's animal types (Task 3.F, a DEV set)
--
-- Built by tools/make_caboose.py from the artist's first delivery (docs/cars/Caboose/CB.rar):
--   rr_car_cb                the riding car's body (closed: frame, platforms, stairs, walls, roof,
--                            cupola and the furniture, one mesh) -- kind car_cb (RR_KindCB)
--   rr_car_cb_fdoor / _rdoor its two HINGED end doors, each mesh's origin on its hinge
--                            (RR_KindCB carDoors of type "swing", phase 2; the part is never
--                            persisted, the door's state is the car's)
--   rr_cbs_<part>            the six parts of the cut-away / inside set, one origin (phase 3)
-- Its trucks and couplers are the BOXCAR's (rr_car_bx40_truck / _coupler, RR_BX40Definitions).
-- The riding types start with `rr_car_`, so RR_Cars' orphan sweep owns them like every car's.
--
-- pack_workshop.ps1 and tools/make_handout_zip.py refuse to stage this file, RR_KindCB.lua,
-- railroader_cb_models.txt and every RR_CB* mesh and texture.
--
-- The recipe is RR_BX40Definitions' (and RR_CarBoxDefinitions'), traps included: the grow
-- stage keyed by the TYPE NAME, the maxSize gene removed on a COPY of the cow's genes, no
-- shadow, silent, not collidable.
--***********************************************************************

AnimalDefinitions = AnimalDefinitions or {}

local TEX = "RR_CB"
-- TWO liveries (v1.0.1, owner 2026-10-25): red KL 3 and yellow KL 5, the number painted on. `rr`
-- is the breed name every car type carries (and every caboose saved before 2026-10-25); `red` /
-- `yellow` are the names RR_Consist.breedFor hands addAnimal. EVERY caboose type carries all three
-- -- the doors and the inside set wear the car's livery too (RR_Cars, RR_CarInteriorClient and
-- RR_CutawayClient pick the breed BY NAME, never getRandomBreed).
local LIVERIES = { rr = TEX, red = TEX, yellow = "RR_CB_Y" }
local TYPES = {
    { "rr_car_cb",       "RR_CB_Body",   true },
    { "rr_car_cb_fdoor", "RR_CB_FDoor" },
    { "rr_car_cb_rdoor", "RR_CB_RDoor" },
    { "rr_cbs_shell",    "RR_CBS_Shell" },
    { "rr_cbs_floor",    "RR_CBS_Floor" },
    { "rr_cbs_left",     "RR_CBS_Left" },
    { "rr_cbs_right",    "RR_CBS_Right" },
    { "rr_cbs_front",    "RR_CBS_Front" },
    { "rr_cbs_rear",     "RR_CBS_Rear" },
    -- the contours (2026-10-10): a dissolved tall cabinet, an open end doorway, seen from inside
    { "rr_cbs_cabnline",  "RR_CBS_CabNLine" },
    { "rr_cbs_cabpline",  "RR_CBS_CabPLine" },
    { "rr_cbs_fdoorline", "RR_CBS_FDoorLine" },
    { "rr_cbs_rdoorline", "RR_CBS_RDoorLine" },
}

local function buildOne(A, TYPE, MODEL, PAINTED)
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

    -- the size tools/make_caboose.py builds against: 1.5 * 0.7 = 1.05 tiles per metre
    car.minSize    = 0.7
    car.maxSize    = 0.7
    car.animalSize = 0.5
    car.female     = true

    car.collidable    = false
    car.collisionSize = 0.1
    car.shadoww, car.shadowfm, car.shadowbm = 0, 0, 0
    car.idleSoundVolume = 0
    car.idleSoundRadius = 0

    car.breeds = {}
    for name, tex in pairs(LIVERIES) do
        car.breeds[name] = { name = name, texture = tex, textureMale = tex }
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
    for _, t in ipairs(TYPES) do buildOne(A, t[1], t[2], t[3]) end
    print("[Railroader] RR_CBDefinitions: " .. #TYPES .. " caboose types defined -- a DEV set")
    return true
end

if not buildTypes() then
    print("[Railroader] RR_CBDefinitions: cow not ready at load; deferring to OnGameBoot")
    if Events and Events.OnGameBoot then
        Events.OnGameBoot.Add(buildTypes)
    end
end
