--[[
    How each fighting species hits, set on its animal types after the families are defined (the game reads
    these when the world loads). The game's own animal attack does the rest (BaseAnimalBehavior.goAttack,
    AnimalAttackState: the hit lands on the attack clip's AttackConnect event, BodyDamage.DamageFromAnimal).

    baseDmg: health a hit takes from a body part (doubled on the torso, four times on the head and neck);
    a zombie's hit is about 7, a vanilla cow 0.3. canDoLaceration: cuts and deep wounds that bleed.
    knockdownAttack: the hit knocks the player down. attackDist: reach in whole squares (the swing needs
    the path to end that close; vanilla boars attack with 1, cows and rams with 2, so the big-bodied bears,
    alligator, moose and bison get 2). attackTimer: the pause
    between hits on an animal. canThump: batters doors and fences in its way (only the grizzly and bison).
    attackBack: turns on whoever hits it (the young keep the game's default and run). HA_Behaviour.lua
    leans on attackBack to make a charge land: see its header.
]]

require "HuntingAnimals/HA_Core"
for _, f in ipairs({ "HA_DeerFamily", "HA_WestDeerFamily", "HA_SheepFamily", "HA_CowFamily", "HA_PigFamily",
                     "HA_Javelina", "HA_Predators", "HA_SmallGame", "HA_BirdFamily", "HA_GameBirds" }) do
    pcall(require, "HuntingAnimals/" .. f)
end

-- What dmg means for a player (BodyDamage.DamageFromAnimal, 42.22.2): one of 17 body parts at random,
-- x4 on the head and neck, x2 on the upper torso, then the part's share of overall health: a landed hit
-- costs about 0.55 x dmg on average (a grizzly's neck hit about 50 of 100). Clawed and toothed animals
-- also cut (1 in 3) or deep-wound (1 in 6), which bleeds until bandaged. The young hit for a quarter.
-- Set 2026-11-25 with the owner: bison and moose up (they hurt more people than bears do), the mountain
-- lion up (it kills with one bite), wolves up (they come as a pack), hogs and mountain goats up (tusks
-- and horns), the black bear down a little (real ones rarely kill).
local FIGHT = {
    -- species         dmg  lacer knock reach timer thump flee zombies
    blackbear  = { 10, true, true, 2, 1400, false, false },
    grizzly    = { 18, true, true, 2, 1200, true, false },
    cougar     = { 11, true, true, 1, 1000, false, true },
    graywolf   = { 7, true, false, 1, 900, false, true },
    coyote     = { 4, true, false, 1, 900, false, true },
    redfox     = { 2, true, false, 1, 900, false, true },
    bobcat     = { 3, true, false, 1, 900, false, true },
    alligator  = { 14, true, true, 2, 1600, false, false },
    moose      = { 12, false, true, 2, 1600, false, true },
    bison      = { 14, false, true, 2, 1600, true, false },
    bighorn    = { 6, false, true, 1, 1400, false, true },
    mountaingoat = { 7, true, true, 1, 1400, false, true },
    feralhog   = { 7, true, true, 1, 1200, false, true },
    javelina   = { 3, true, false, 1, 1000, false, true },
}

HuntingAnimals.FIGHT = FIGHT

-- spottingDist: inside it a moving person the animal spots (nearly always when it faces them) makes it
-- stare or run (the game's own check, BaseAnimalBehavior; on a deer 19). The ones that follow people
-- (HA_Behaviour.lua: mountain lion stalks 6 to 12 behind, wolves follow at 15, coyotes circle at 13, the
-- alligator lies still) would turn tail at that range, so theirs is short. Inside 3 squares a wild animal
-- still runs unless it is attacking that person; zombies within 6 send off the ones with fleeZombies.
local SPOT = { cougar = 3, graywolf = 4, coyote = 4, alligator = 2 }

for species, f in pairs(FIGHT) do
    local made = HuntingAnimals.added[species]
    if made then
        for role, typ in pairs(made) do
            local d = AnimalDefinitions.animals[typ]
            if d then
                local young = role == "baby"
                if SPOT[species] then d.spottingDist = SPOT[species] end
                d.baseDmg = young and f[1] * 0.25 or f[1]
                d.canDoLaceration = f[2]
                d.knockdownAttack = f[3] and not young
                d.attackDist = f[4]
                d.attackTimer = f[5]
                d.canThump = f[6] and not young
                d.fleeZombies = f[7]
                d.attackBack = not young
                d.alwaysFleeHumans = false
                -- nothing follows a hunter upstairs (the alligator clones the rat, which climbs stairs)
                d.canClimbStairs = false
            end
        end
    end
end

-- The moose needs an attack its base animal (the stag) lacks. Its models use our own animationsMesh HA_Moose
-- (the stag's clips under the vanilla "ram" set's names, tools/model/rigs.py), so HA_Core gives it "ram", which
-- has the attack state (a copied anim set of our own would have no action group: the game reads those only
-- from its own media folder).
