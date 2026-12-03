--***********************************************************************
-- Railroader / RR_LocoCouplerDefinitions  (the locomotive's couplers, 2026-09-27)
--
-- Defines the animal type "rr_lcoupler": ONE of the locomotive's two couplers (knuckle +
-- shank), drawn as its own entity by client/Railroader/RR_Trucks.lua so that at a joint with a
-- car it can fade out on a node, as a car's coupler does (RR_ConsistPose). Cut out of the
-- carbody by tools/split_trucks.py; the rear one is the same mesh turned end for end.
--
-- A copy of RR_LocoFrameDefinitions with the type and the model renamed, for the same reasons
-- written there: cloned from cow, no maxSize gene and size pinned to 0.7 (the loco's -- the
-- coupler's placement is in HER mesh units), not collidable, no shadow oval, silent.
--
-- NAMED rr_lcoupler AND NOT rr_loco_coupler ON PURPOSE: several places recognise the
-- locomotive by the "rr_loco" prefix. DECORATION on a connected client (RR_MPClient): locally
-- built, never a wire id.
--***********************************************************************

AnimalDefinitions = AnimalDefinitions or {}

local MODEL = "RR_LocoCoupler"        -- model script (42/media/scripts/railroader_models.txt)
-- texture: the CAR coupler's (2026-10-07, owner -- her couplers are the boxcar's now; built by
-- tools/make_loco_coupler.py, copied from RR_BX40_Bogey.png because the boxcar set is dev-only)
local SKIN  = "RR_LocoCoupler"

local function buildCouplerType()
    local A = AnimalDefinitions
    if not (A.animals and A.animals["cow"]) then return false end   -- cow not loaded yet
    if A.animals["rr_lcoupler"] then return true end                   -- already built
    if not (A.genome and A.genome["cow"]) then return false end

    local cpl = copyTable(A.animals["cow"])

    -- Our coupler mesh on every body-model variant (the engine picks between them by state).
    cpl.bodyModel           = MODEL
    cpl.bodyModelSkel       = MODEL
    cpl.bodyModelHeadless   = MODEL
    cpl.bodyModelSkelNoHead = MODEL
    cpl.modelscript         = MODEL
    cpl.bodyModelFleece     = nil
    cpl.textureSkinned      = nil     -- force the breed.texture path (our atlas)
    cpl.animset             = "cow"   -- reuse the cow rig/animset (nothing animates)

    -- Single ADULT grow-stage keyed by the TYPE NAME -> initStage finds it and currentStage
    -- is not null. No calf, no growth, no reproduction.
    cpl.stages   = { ["rr_lcoupler"] = { ageToGrow = 12 * 30 } }
    cpl.babyType = nil
    cpl.minAge   = 0

    -- Gene list: the cow's, MINUS maxSize -- and on a COPY of it.
    --
    -- The full argument is in RR_TruckDefinitions: the gene rolls a size per animal, and the
    -- coupler must be drawn at exactly the size of the body it hangs off.
    cpl.genes = {}
    for k, v in pairs(A.genome["cow"].genes) do
        if v ~= "maxSize" then cpl.genes[k] = v end
    end

    -- Same render size as the loco: both models take 1.5 * size, so this is what keeps the
    -- coupler the same scale as the body it belongs to. KEEP IN SYNC with rr_loco.
    cpl.minSize    = 0.7
    cpl.maxSize    = 0.7
    cpl.animalSize = 0.5
    cpl.female     = true             -- initTexture -> breed.texture (female) list

    -- Scenery, not an obstacle: the hull's keep-out is RR_Collider's rectangle sweep.
    cpl.collidable    = false
    -- Not zero: width = collisionSize * size is recomputed every update whatever `collidable`
    -- says (IsoAnimal.java:431), and a zero-width moving object is a shape no engine code was
    -- written for. A tenth of a tile is a value, not a wall -- nothing pushes off it while
    -- collidable is false.
    cpl.collisionSize = 0.1

    -- No shadow (see the header). Zero w/fm/bm -> a degenerate oval, i.e. none drawn.
    cpl.shadoww  = 0
    cpl.shadowfm = 0
    cpl.shadowbm = 0

    -- Silence at the source.
    cpl.idleSoundVolume = 0
    cpl.idleSoundRadius = 0

    cpl.breeds = {
        ["rr"] = {
            name        = "rr",
            texture     = SKIN,
            textureMale = SKIN,
        },
    }

    cpl.group = "rr_lcoupler"            -- debug-spawn grouping only

    A.animals["rr_lcoupler"] = cpl

    -- Parity holders (mirror vanilla / rr_loco / rr_collider).
    A.stages = A.stages or {}
    A.stages["rr_lcoupler"] = { stages = cpl.stages }
    A.genome = A.genome or {}
    A.genome["rr_lcoupler"] = A.genome["cow"]
    A.breeds = A.breeds or {}
    A.breeds["rr_lcoupler"] = { breeds = cpl.breeds }

    print("[Railroader] rr_lcoupler animal type defined (model=" .. MODEL .. ", skin=" .. SKIN .. ")")
    return true
end

if not buildCouplerType() then
    print("[Railroader] RR_LocoCouplerDefinitions: cow not ready at load; deferring to OnGameBoot")
    if Events and Events.OnGameBoot then
        Events.OnGameBoot.Add(buildCouplerType)
    end
end
