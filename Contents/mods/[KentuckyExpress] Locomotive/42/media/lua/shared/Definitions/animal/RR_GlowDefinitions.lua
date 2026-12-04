--***********************************************************************
-- Railroader / RR_GlowDefinitions  (glow panes for a 3D renderer, Task 3.G; VIEWPOINT_DESIGN §9)
--
-- Defines the glow types: "rr_lglow_cab" (below), "rr_lglow_lens" (her four lenses, origin the body
-- centre), "rr_glow_cbwin" (the caboose's fourteen panes) and "rr_glow_cbfd" / "rr_glow_cbrd" (its door
-- windows, origin the hinge) -- each lit by a small light RR_BodyPieces keeps in its origin's cell.
-- "rr_lglow_cab": the cab's eight window panes as one small model
-- (tools/make_glow_panes.py) whose ORIGIN is the driver's seat. A 3D renderer that lights a
-- model with the light of its origin's cell (Project Viewpoint) then lights the panes whole
-- while the dome lamp burns in that cell -- our own shader, which keys the lit glass on an iso
-- screen, does not run there. RR_BodyPieces spawns it with the body pieces, only while
-- RR_Glow.wanted says so; off it wears its headless model, RR_LocoHidden.
--
-- RR_LocoPieceDefinitions' recipe (cow clone, size pinned, no maxSize gene, not collidable,
-- no shadow, silent) at the body pieces' size 7 on a mesh shrunk ten times. NOT rr_loco_*:
-- the locomotive is recognised by that prefix. DECORATION on a connected client (RR_MPClient,
-- through RR_BodyPieces.isPartType).
--***********************************************************************

AnimalDefinitions = AnimalDefinitions or {}

local SKIN = "RR_LocoGlow"          -- 16 x 16, the window light colour
local GLOW_SIZE = 7.0               -- = the body pieces' (make_glow_panes.py MESH_SHRINK 10 x 0.7)

local function buildGlow(A, name, model, skin)
    if A.animals[name] then return true end
    local p = copyTable(A.animals["cow"])

    p.bodyModel           = model
    p.bodyModelSkel       = model
    p.bodyModelHeadless   = "RR_LocoHidden"   -- the switch RR_BodyPieces throws while it is dark
    p.bodyModelSkelNoHead = model
    p.modelscript         = model
    p.bodyModelFleece     = nil
    p.textureSkinned      = nil
    p.animset             = "cow"

    p.stages   = { [name] = { ageToGrow = 12 * 30 } }
    p.babyType = nil
    p.minAge   = 0

    p.genes = {}
    for k, v in pairs(A.genome["cow"].genes) do
        if v ~= "maxSize" then p.genes[k] = v end
    end

    p.minSize    = GLOW_SIZE
    p.maxSize    = GLOW_SIZE
    p.animalSize = 0.5
    p.female     = true

    p.collidable    = false
    p.collisionSize = 0.01

    p.shadoww  = 0
    p.shadowfm = 0
    p.shadowbm = 0

    p.idleSoundVolume = 0
    p.idleSoundRadius = 0

    p.breeds = {
        ["rr"] = { name = "rr", texture = skin or SKIN, textureMale = skin or SKIN },
    }
    p.group = name

    A.animals[name] = p
    A.stages = A.stages or {}
    A.stages[name] = { stages = p.stages }
    A.genome = A.genome or {}
    A.genome[name] = A.genome["cow"]
    A.breeds = A.breeds or {}
    A.breeds[name] = { breeds = p.breeds }
    return true
end

local function buildGlowTypes()
    local A = AnimalDefinitions
    if not (A.animals and A.animals["cow"]) then return false end
    if not (A.genome and A.genome["cow"]) then return false end
    buildGlow(A, "rr_lglow_cab", "RR_LocoGlowCab")
    buildGlow(A, "rr_lglow_lens", "RR_LocoGlowLens", "RR_LocoGlowLens")
    buildGlow(A, "rr_lglow_boards", "RR_LocoGlowBoards", "RR_LocoGlowBoards")
    buildGlow(A, "rr_glow_cbwin", "RR_CBGlowWin")
    buildGlow(A, "rr_glow_cbfd", "RR_CBGlowFDoor")
    buildGlow(A, "rr_glow_cbrd", "RR_CBGlowRDoor")
    print("[Railroader] glow types defined: rr_lglow_cab, rr_lglow_lens, rr_lglow_boards, rr_glow_cbwin, rr_glow_cbfd, rr_glow_cbrd")
    return true
end

if not buildGlowTypes() then
    print("[Railroader] RR_GlowDefinitions: cow not ready at load; deferring to OnGameBoot")
    if Events and Events.OnGameBoot then
        Events.OnGameBoot.Add(buildGlowTypes)
    end
end
