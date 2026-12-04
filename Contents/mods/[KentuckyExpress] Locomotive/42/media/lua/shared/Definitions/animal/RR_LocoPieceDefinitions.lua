--***********************************************************************
-- Railroader / RR_LocoPieceDefinitions  (her carbody in four pieces, Task 3.G item 1)
--
-- Defines the animal types "rr_lbody1" .. "rr_lbody4": the locomotive's carbody cut across
-- its length by tools/split_loco_body.py (at -5 / 0 / +5 tiles; piece 1 is the short-hood end,
-- piece 2 the cab, 3 and 4 the long hood), each drawn as its OWN animal with its own origin --
-- because Project Viewpoint draws or drops a character model by its ORIGIN point alone, and one
-- 17.5-tile body with one origin vanished whole whenever that point fell behind the camera.
-- Drawn ONLY while the renderer asks for it (RR.View.caps().splitBody); under iso the body is
-- whole and none of these exists. client/Railroader/RR_BodyPieces.lua owns them.
--
-- A copy of RR_LocoFrameDefinitions (itself RR_TruckDefinitions') with the type and the model
-- renamed, for the same reasons written there: cloned from cow (a missing stage/breed/gene is an
-- NPE), no maxSize gene and size pinned to 0.7 (the loco's -- a piece at another size would not
-- meet its neighbour), not collidable, no shadow oval, silent. The SAME atlas as the carbody,
-- so the lamp/board/cab skins (RR_LightsRender) fit every piece.
--
-- NAMED rr_lbody AND NOT rr_loco_* ON PURPOSE: several places recognise the locomotive by the
-- "rr_loco" prefix. DECORATION on a connected client (RR_MPClient): locally built, never a wire id.
--***********************************************************************

AnimalDefinitions = AnimalDefinitions or {}

local SKIN = "RR_LocoTest"          -- texture: the carbody's own atlas
local PIECE_SIZE = 7.0              -- see buildPiece: ten times hers, on a mesh shrunk ten times

local function buildPiece(A, i)
    local name = "rr_lbody" .. i
    if A.animals[name] then return true end
    local model = "RR_LocoPiece" .. i      -- model script (42/media/scripts/railroader_models.txt)
    local p = copyTable(A.animals["cow"])

    p.bodyModel           = model
    p.bodyModelSkel       = model
    p.bodyModelHeadless   = model
    p.bodyModelSkelNoHead = model
    p.modelscript         = model
    p.bodyModelFleece     = nil
    p.textureSkinned      = nil
    p.animset             = "cow"

    p.stages   = { [name] = { ageToGrow = 12 * 30 } }
    p.babyType = nil
    p.minAge   = 0

    -- the cow's genes MINUS maxSize, on a copy (RR_TruckDefinitions has the argument)
    p.genes = {}
    for k, v in pairs(A.genome["cow"].genes) do
        if v ~= "maxSize" then p.genes[k] = v end
    end

    -- SIZE 7, TEN TIMES HERS, ON A MESH SHRUNK TEN TIMES IN ITS VERTICES (split_loco_body.py MESH_SHRINK):
    -- the same drawn size, but Viewpoint culls a character by a bounds SPHERE of radius 1.3 * size around
    -- its origin (ModelCapture.capture -> ModelPass.frustum.testSphere). At 0.7 that is a man's sphere on
    -- a 5-tile piece, and the cab piece vanished from inside the cab (owner, 2026-10-30). The shrink is
    -- in the vertices, not the model row's `scale` -- that was tried first and the pieces came out giant.
    -- KEEP PIECE_SIZE == 0.7 * MESH_SHRINK (split_loco_body --install refuses otherwise).
    p.minSize    = PIECE_SIZE
    p.maxSize    = PIECE_SIZE
    p.animalSize = 0.5
    p.female     = true

    p.collidable    = false
    p.collisionSize = 0.01             -- width = collisionSize * size: 0.07, as the frame's 0.1 * 0.7

    p.shadoww  = 0
    p.shadowfm = 0
    p.shadowbm = 0

    p.idleSoundVolume = 0
    p.idleSoundRadius = 0

    p.breeds = {
        ["rr"] = { name = "rr", texture = SKIN, textureMale = SKIN },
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

local function buildPieceTypes()
    local A = AnimalDefinitions
    if not (A.animals and A.animals["cow"]) then return false end
    if not (A.genome and A.genome["cow"]) then return false end
    for i = 1, 4 do buildPiece(A, i) end
    print("[Railroader] rr_lbody1..4 animal types defined (models RR_LocoPiece1..4, skin " .. SKIN .. ")")
    return true
end

if not buildPieceTypes() then
    print("[Railroader] RR_LocoPieceDefinitions: cow not ready at load; deferring to OnGameBoot")
    if Events and Events.OnGameBoot then
        Events.OnGameBoot.Add(buildPieceTypes)
    end
end
