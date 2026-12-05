--[[
    How much a hit hurts each of our animals (AnimalDefinitions healthLossMultiplier).

    A weapon hit takes damage * healthLossMultiplier / 0.025 of the animal's health (IsoAnimal.
    hitConsequences, 42.22.2); starving takes health at the same multiplier. Our species copy vanilla
    animals, and the vanilla FARM adults (cow, bull, sow, boar, ewe, ram) carry 0.01, against 0.05 for
    the deer, rabbit, rat and raccoon. So everything copied from a farm animal took about five times the
    shots of a deer: a feral boar took 7 shotgun hits at 1.4 squares in the owner's test (2026-11-25).
    The animals copied from the deer, rat or doe (moose, elk, gator, cougar) were as soft as a deer.

    Each type's own value below, set for roughly this many close shotgun hits (shots ~ 0.07 / value,
    measured from the boar's 7 at 0.01): small and young animals keep their copied value.
]]

require "HuntingAnimals/HA_Core"
require "HuntingAnimals/HA_CowFamily"
require "HuntingAnimals/HA_PigFamily"
require "HuntingAnimals/HA_Javelina"
require "HuntingAnimals/HA_SheepFamily"
require "HuntingAnimals/HA_DeerFamily"
require "HuntingAnimals/HA_Predators"

local TOUGH = {
    -- bison: a bull takes about 4, a cow 3, a calf 1 to 2
    bisonbull = 0.018, bisoncow = 0.023, bisoncalf = 0.045,
    -- feral hog: boar 2 to 3, sow 2, piglet 1
    feralboar = 0.028, feralsow = 0.035, feralpiglet = 0.07,
    -- javelina: 1 to 2
    javelinaboar = 0.045, javelinasow = 0.05, javelinapiglet = 0.07,
    -- bighorn and mountain goat: rams and billies 2, ewes and nannies 1 to 2
    bighornram = 0.035, bighornewe = 0.045, bighornlamb = 0.07,
    mtgoatbilly = 0.035, mtgoatnanny = 0.045, mtgoatkid = 0.07,
    -- moose: bull 4, cow 3; elk: bull 2 to 3, cow 2
    moosebull = 0.018, moosecow = 0.023, moosecalf = 0.04,
    elkbull = 0.028, elkcow = 0.035, elkcalf = 0.05,
    -- bears: black boar 3, sow 2 to 3; grizzly boar 4 to 5, sow 3 to 4; cubs 1 to 2
    blackbearboar = 0.023, blackbearsow = 0.028, blackbearcub = 0.05,
    grizzlyboar = 0.016, grizzlysow = 0.02, grizzlycub = 0.045,
    -- alligator: bull 3 to 4, cow 2 to 3, hatchling 1
    alligatorbull = 0.02, alligatorcow = 0.028, alligatorhatchling = 0.07,
    -- mountain lion: 2
    cougarmale = 0.035, cougarfemale = 0.04,
}

local A = AnimalDefinitions and AnimalDefinitions.animals
if A then
    local n = 0
    for typ, v in pairs(TOUGH) do
        if A[typ] then A[typ].healthLossMultiplier = v; n = n + 1 end
    end
    HuntingAnimals.log(("toughness: %d types set"):format(n))
end
