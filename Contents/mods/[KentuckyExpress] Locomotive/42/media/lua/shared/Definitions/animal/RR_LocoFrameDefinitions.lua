--***********************************************************************
-- Railroader / RR_LocoFrameDefinitions  (the locomotive's frame, 2026-09-25)
--
-- Defines the animal type "rr_lframe": the FRAME of the locomotive (sills, walkway deck, fuel
-- tank, pilots, steps), drawn ONLY while a player stands behind a standing locomotive and her
-- carbody is cut away (client/Railroader/RR_CutawayClient.lua). An EXTRA model on the body's
-- own origin, cut out of RR_LocoBody by tools/split_loco_frame.py; the body is unchanged.
--
-- A copy of RR_TruckDefinitions with the type and the model renamed, for the same reasons
-- written there: cloned from cow (a missing stage/breed/gene is an NPE), no maxSize gene and
-- size pinned to 0.7 (the loco's -- a frame at another size would not sit under her body),
-- not collidable, no shadow oval, silent.
--
-- NAMED rr_lframe AND NOT rr_loco_frame ON PURPOSE: several places recognise the locomotive
-- by type, and a prefix match on "rr_loco" would one day adopt a frame as a second locomotive.
-- It is also DECORATION on a connected client (RR_MPClient): locally built, never a wire id.
--***********************************************************************

AnimalDefinitions = AnimalDefinitions or {}

local MODEL = "RR_LocoFrame"        -- model script (42/media/scripts/railroader_models.txt)
local SKIN  = "RR_LocoTest"         -- texture: THE SAME ATLAS as the carbody, not a copy

local function buildFrameType()
    local A = AnimalDefinitions
    if not (A.animals and A.animals["cow"]) then return false end   -- cow not loaded yet
    if A.animals["rr_lframe"] then return true end                   -- already built
    if not (A.genome and A.genome["cow"]) then return false end

    local frame = copyTable(A.animals["cow"])

    -- Our frame mesh on every body-model variant (the engine picks between them by state).
    frame.bodyModel           = MODEL
    frame.bodyModelSkel       = MODEL
    frame.bodyModelHeadless   = MODEL
    frame.bodyModelSkelNoHead = MODEL
    frame.modelscript         = MODEL
    frame.bodyModelFleece     = nil
    frame.textureSkinned      = nil     -- force the breed.texture path (our atlas)
    frame.animset             = "cow"   -- reuse the cow rig/animset (nothing animates)

    -- Single ADULT grow-stage keyed by the TYPE NAME -> initStage finds it and currentStage
    -- is not null. No calf, no growth, no reproduction.
    frame.stages   = { ["rr_lframe"] = { ageToGrow = 12 * 30 } }
    frame.babyType = nil
    frame.minAge   = 0

    -- Gene list: the cow's, MINUS maxSize -- and on a COPY of it.
    --
    -- The full argument is in RR_TruckDefinitions: the gene rolls a size per animal, and the
    -- frame must be drawn at exactly the size of the body it sits under.
    frame.genes = {}
    for k, v in pairs(A.genome["cow"].genes) do
        if v ~= "maxSize" then frame.genes[k] = v end
    end

    -- Same render size as the loco: both models take 1.5 * size, so this is what keeps the
    -- frame the same scale as the body it belongs to. KEEP IN SYNC with rr_loco.
    frame.minSize    = 0.7
    frame.maxSize    = 0.7
    frame.animalSize = 0.5
    frame.female     = true             -- initTexture -> breed.texture (female) list

    -- Scenery, not an obstacle: the hull's keep-out is RR_Collider's rectangle sweep.
    frame.collidable    = false
    -- Not zero: width = collisionSize * size is recomputed every update whatever `collidable`
    -- says (IsoAnimal.java:431), and a zero-width moving object is a shape no engine code was
    -- written for. A tenth of a tile is a value, not a wall -- nothing pushes off it while
    -- collidable is false.
    frame.collisionSize = 0.1

    -- No shadow (see the header). Zero w/fm/bm -> a degenerate oval, i.e. none drawn.
    frame.shadoww  = 0
    frame.shadowfm = 0
    frame.shadowbm = 0

    -- Silence at the source.
    frame.idleSoundVolume = 0
    frame.idleSoundRadius = 0

    frame.breeds = {
        ["rr"] = {
            name        = "rr",
            texture     = SKIN,
            textureMale = SKIN,
        },
    }

    frame.group = "rr_lframe"            -- debug-spawn grouping only

    A.animals["rr_lframe"] = frame

    -- Parity holders (mirror vanilla / rr_loco / rr_collider).
    A.stages = A.stages or {}
    A.stages["rr_lframe"] = { stages = frame.stages }
    A.genome = A.genome or {}
    A.genome["rr_lframe"] = A.genome["cow"]
    A.breeds = A.breeds or {}
    A.breeds["rr_lframe"] = { breeds = frame.breeds }

    print("[Railroader] rr_lframe animal type defined (model=" .. MODEL .. ", skin=" .. SKIN .. ")")
    return true
end

if not buildFrameType() then
    print("[Railroader] RR_LocoFrameDefinitions: cow not ready at load; deferring to OnGameBoot")
    if Events and Events.OnGameBoot then
        Events.OnGameBoot.Add(buildFrameType)
    end
end
