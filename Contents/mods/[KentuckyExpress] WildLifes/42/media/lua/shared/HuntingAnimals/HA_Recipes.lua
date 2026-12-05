--[[
    This mod's meats in the Hunting skill's preserving recipes (scripts/HuntingAnimals_recipes.txt):
    Hunting's raw-and-fresh test (HuntingRecipe.rawFreshMeat) checks only the meats it is told about.
    Also registers this mod's recipes for the Hunting XP paid in Lua (preserving and hide work).
    Before 2026-11-25 Hunting defined addHideRecipe in a server file, which loads after this shared
    file, so the pelt recipes' hide-work XP was never registered; it now lives in shared.
]]

if not Hunting then pcall(require, "Hunting/HuntingCore") end
pcall(require, "Hunting/HuntingRecipes")
if not (Hunting and Hunting.addMeat) then return end

for _, t in ipairs({ "Base.HA_CarnivoreMeat", "Base.HA_BearMeat", "Base.HA_GatorMeat", "Base.HA_WaterfowlMeat",
                     "Base.Smallbirdmeat", "Base.MuttonChop", "Base.Steak", "Base.Beef", "Base.Pork", "Base.PorkChop" }) do
    Hunting.addMeat(t)
end

-- the preserving recipes' Hunting XP is paid in Lua (Hunting's HuntingCrafts.lua), so meat from a
-- roadkill pays none; their scripts keep only the Cooking XP
if Hunting.addMeatRecipe then
    Hunting.addMeatRecipe("HAHuntingCureMeat", 4)
    Hunting.addMeatRecipe("HAHuntingMakeJerky", 5)
    Hunting.addMeatRecipe("HAHuntingSmokeMeat", 6)
end

-- the pelt recipes (scripts/HuntingAnimals_pelts.txt) give Hunting's hide-work XP like the game's own
-- (Hunting.addHideRecipe lives in Hunting's shared HuntingRecipes.lua, required above)
if Hunting.addHideRecipe then
    Hunting.addHideRecipe("HARemoveFlesh", 6)
    Hunting.addHideRecipe("HARemoveFur", 4)
    Hunting.addHideRecipe("HATanLeather", 6)
end

-- the predator skull mounts (HAMountSkull) are trophies: they keep the animal's story and give trophy XP
-- (HuntingTrophies.lua in the Hunting mod)
pcall(require, "HuntingAnimals/HA_Pelts")
pcall(require, "Hunting/HuntingTrophies")
if Hunting.addTrophyItem and HuntingAnimals and HuntingAnimals.SKULL_WALL then
    for _, wall in pairs(HuntingAnimals.SKULL_WALL) do Hunting.addTrophyItem(wall, "skull") end
end
