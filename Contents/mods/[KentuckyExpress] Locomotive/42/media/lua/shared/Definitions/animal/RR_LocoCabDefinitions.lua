--***********************************************************************
-- Railroader / RR_LocoCabDefinitions  (her cab's inside and its two doors, Task 3.H W0, 2026-11-01)
--
-- Defines three animal types, each one part of her cab drawn as its own entity by
-- client/Railroader/RR_Trucks.lua (entries 3..5 of rec.lcouplers, posed rigid on her body):
--   rr_lcabint  -- the inside (RR_LocoCabInt: floor, walls, ceiling, seats, the control stand), origin
--                  at the cab's centre on the rail -- a part is culled by its ORIGIN, and at the body's
--                  centre the inside would vanish whenever her middle left the view
--   rr_ldoorf   -- the front door leaf (RR_LocoDoorF), origin on its hinge, on the rail
--   rr_ldoorr   -- the rear door leaf (RR_LocoDoorR), the same
-- A model carries ONE material and her atlas is full, hence their own texture, RR_LocoInt.png.
-- Built by tools/make_loco_cab.py from the artist's set (docs/3d/RR_LocoCAB.rar).
--
-- RR_LocoCouplerDefinitions with the type and the model renamed, for the same reasons written there
-- (cloned from cow, no maxSize gene, size pinned to hers, not collidable, no shadow, silent). NOT
-- named rr_loco_*: the locomotive is recognised by that prefix. DECORATION on a connected client.
--***********************************************************************

AnimalDefinitions = AnimalDefinitions or {}

local SKIN = "RR_LocoInt"
-- SIZE 7 ON A MESH SHRUNK TEN TIMES (tools/make_loco_cab.py CAB_SHRINK): the same drawn size as hers,
-- and Viewpoint's bounds sphere (1.3 x size) large enough to hold the whole cab -- at 0.7 the inside
-- vanished looking up from below (owner, 2026-11-01). RR_BodyPieces' trick (VIEWPOINT_DESIGN 7.7).
local PART_SIZE = 0.7 * 10.0
-- rr_lseate (2026-11-02): the engineer's swivel seat, cut out of the inside, origin on its post
local PARTS = { rr_lcabint = "RR_LocoCabInt", rr_ldoorf = "RR_LocoDoorF", rr_ldoorr = "RR_LocoDoorR",
                rr_lseate = "RR_LocoSeatE",
                -- Task 3.H W3: a broken cab door in iso, a black plate in the doorway's shape (RR_Trucks.GAP_PARTS)
                rr_lgapf = "RR_LocoGapF", rr_lgapr = "RR_LocoGapR" }
local SKINS = { rr_lgapf = "RR_LocoGap", rr_lgapr = "RR_LocoGap" }      -- the rest wear SKIN

local function buildOne(TYPE, MODEL)
    local SKIN = SKINS[TYPE] or SKIN
    local A = AnimalDefinitions
    if not (A.animals and A.animals["cow"]) then return false end   -- cow not loaded yet
    if A.animals[TYPE] then return true end                   -- already built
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
    cpl.stages   = { [TYPE] = { ageToGrow = 12 * 30 } }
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
    cpl.minSize    = PART_SIZE
    cpl.maxSize    = PART_SIZE
    cpl.animalSize = 0.5
    cpl.female     = true             -- initTexture -> breed.texture (female) list

    -- Scenery, not an obstacle: the hull's keep-out is RR_Collider's rectangle sweep.
    cpl.collidable    = false
    -- Not zero: width = collisionSize * size is recomputed every update whatever `collidable`
    -- says (IsoAnimal.java:431), and a zero-width moving object is a shape no engine code was
    -- written for. A tenth of a tile is a value, not a wall -- nothing pushes off it while
    -- collidable is false.
    cpl.collisionSize = 0.01     -- x size 7: the same tenth of a tile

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

    cpl.group = TYPE            -- debug-spawn grouping only

    A.animals[TYPE] = cpl

    -- Parity holders (mirror vanilla / rr_loco / rr_collider).
    A.stages = A.stages or {}
    A.stages[TYPE] = { stages = cpl.stages }
    A.genome = A.genome or {}
    A.genome[TYPE] = A.genome["cow"]
    A.breeds = A.breeds or {}
    A.breeds[TYPE] = { breeds = cpl.breeds }

    print("[Railroader] " .. TYPE .. " animal type defined (model=" .. MODEL .. ", skin=" .. SKIN .. ")")
    return true
end


local function buildCabTypes()
    local all = true
    for ty, model in pairs(PARTS) do
        if not buildOne(ty, model) then all = false end
    end
    return all
end

if not buildCabTypes() then
    print("[Railroader] RR_LocoCabDefinitions: cow not ready at load; deferring to OnGameBoot")
    if Events and Events.OnGameBoot then
        Events.OnGameBoot.Add(buildCabTypes)
    end
end
