HuntingStandaloneEnabled = HuntingStandaloneEnabled or {}
HuntingStandaloneEnabled["feralhog"] = true
Hunting = Hunting or {}
-- A later standalone package loads after the shared family files. Re-evaluate only
-- definition modules so every enabled species joins the same runtime without adding
-- duplicate Behaviour/Spawn event handlers.
if HuntingAnimals and HuntingAnimals.species and reloadLuaFile then
    local function refresh(name)
        pcall(reloadLuaFile, "media/lua/shared/HuntingAnimals/" .. name .. ".lua")
    end
    refresh("HA_Catalog")
    for _, name in ipairs({ "HA_DeerFamily", "HA_WestDeerFamily", "HA_SheepFamily",
        "HA_CowFamily", "HA_PigFamily", "HA_Javelina", "HA_Predators",
        "HA_SmallGame", "HA_BirdFamily", "HA_GameBirds" }) do refresh(name) end
    refresh("HA_Parts")
    refresh("HA_Fighting")
    refresh("HA_Toughness")
end
print("[Hunting: Feral Hog] standalone species enabled; original by Qmari")
