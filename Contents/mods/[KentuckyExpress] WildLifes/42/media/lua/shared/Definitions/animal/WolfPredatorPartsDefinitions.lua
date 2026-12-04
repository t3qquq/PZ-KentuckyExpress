require "WolfPredator/Config"

AnimalPartsDefinitions = AnimalPartsDefinitions or {}
AnimalPartsDefinitions.animals = AnimalPartsDefinitions.animals or {}
AnimalPartsDefinitions.meat = AnimalPartsDefinitions.meat or {}

-- Ground butchering for a non-hook animal applies vanilla's 0.6x part
-- multiplier, then size and genetic meatRatio. Adults sit between vanilla
-- raccoon (5-8 base cuts) and deer (10-19); pups remain clearly below adults.
local maleParts = {}
table.insert(maleParts, { item = "Base.WolfMeat", minNb = 7, maxNb = 12 })
table.insert(maleParts, { item = "Base.AnimalSinew", minNb = 1, maxNb = 3 })

local femaleParts = {}
table.insert(femaleParts, { item = "Base.WolfMeat", minNb = 7, maxNb = 12 })
table.insert(femaleParts, { item = "Base.AnimalSinew", minNb = 1, maxNb = 2 })

local pupParts = {}
table.insert(pupParts, { item = "Base.WolfMeat", minNb = 3, maxNb = 5 })

-- No head item: the pelt alone is the distinctive drop. def.head intentionally
-- omitted (nil is safe here; vanilla just skips the head step entirely).
local function registerWolfCarcass(name, parts, boneMin, boneMax, leather, xpPerItem)
    local def = AnimalPartsDefinitions.animals[name] or {}
    def.parts = parts
    def.bones = {}
    table.insert(def.bones, { item = "Base.SmallAnimalBone", minNb = boneMin, maxNb = boneMax })
    def.leather = leather
    -- Keep a skeletal remains stage: ground butcher gives meat/tendon/pelt,
    -- then vanilla Get Bones consumes the skeleton and gives the registered bones.
    def.noSkeleton = false
    def.xpPerItem = xpPerItem
    AnimalPartsDefinitions.animals[name] = def
end

registerWolfCarcass("malewolfgrey", maleParts, 5, 8, "Base.WolfPelt_Full", 12)
registerWolfCarcass("femalewolfgrey", femaleParts, 4, 7, "Base.WolfPelt_Full", 12)
-- Pups yield the small hide progression and one third of the adult XP per
-- harvested part; they no longer produce a full 3 kg adult pelt.
registerWolfCarcass("wolfpupgrey", pupParts, 2, 3, "Base.WolfPelt_Full_Small", 4)

-- NOTE: the previous baseName/extraName "quality cut" variant table for
-- Base.WolfMeat is removed. In testing it displayed as the raw untranslated
-- key ("IGUI_AnimalMeat_Wolf") plus a vanilla-owned quality-tier label
-- ("Average Cut") that ignored our own IG_UI.json text entirely - strong
-- evidence extraName is read as a vanilla tier selector, not free text, and
-- is not a documented/safe field to override this way. WolfMeat now uses
-- only its own already-correct ItemName.json translation ("Carne de lobo").

if WolfPredatorConfig and WolfPredatorConfig.bool and WolfPredatorConfig.bool("DebugLogs", false) then
    print("[WolfPredator] ground butchering definitions loaded: adult 7-12 base cuts, pup 3-5 base cuts")
end
