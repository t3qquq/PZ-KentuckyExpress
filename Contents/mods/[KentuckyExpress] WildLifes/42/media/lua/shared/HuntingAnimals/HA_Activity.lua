--[[
    How each species moves about when nothing is after it: the game's own wander pace (wanderMul, set on the
    animal types here, read when the world loads) and the roaming legs HA_Behaviour.lua walks on top of it.

    THE GAME'S WANDER (BaseAnimalBehavior.wanderIdle, 42.22.2): an idle animal walks to a random free
    square within 8 of itself, then waits wanderMul to 5 x wanderMul ticks of a timer that counts 30 a real
    second at normal speed (three times as long in rain). Our types copy their vanilla animal's: 500 for
    the buck and the pig (17 to 83 real seconds between walks of a few squares), 1000 for the ram, 1500 for
    the cow (50 to 250 s), so before 2026-11-25 a bison stood still four minutes at a time and a coyote
    over a minute. Wild animals here have no animal zone to follow (the game's migrating deer walk the
    map's AnimalZone tracks; Real USA and our spawns have none), so that shuffle was all they did.
    wander: the adult's wanderMul here; the young get 0.6 of it (they fidget more).

    THE ROAMING LEGS (HA_Behaviour.lua, server or single player): a free, idle, wild animal now and then
    walks (or trots) a leg of leg[1] to leg[2] squares, the way it was going give or take 50 degrees, then
    pauses pause[1] to pause[2] real seconds. Whether it goes or rests is a roll on active, by time of
    day: { dawn 5-8, day 8-17, dusk 17-21, night 21-5 } (six in ten in rain). run: the share of legs it
    trots. herd: the grown ones within this many squares of one that sets off go with it, each keeping its
    place in the group (0: goes alone). The young always go with a grown one of their kind within 15 and
    never set off alone while one is near. water: stays within this many squares of water.
    Never toward a player (not inside 15 squares of one, unless already that close), never into water,
    a building or within 8 squares of one, never off the loaded ground.
]]

require "HuntingAnimals/HA_Core"
for _, f in ipairs({ "HA_DeerFamily", "HA_WestDeerFamily", "HA_SheepFamily", "HA_CowFamily", "HA_PigFamily",
                     "HA_Javelina", "HA_Predators", "HA_SmallGame", "HA_BirdFamily", "HA_GameBirds" }) do
    pcall(require, "HuntingAnimals/" .. f)
end

local A = {
    --              wander  active {dawn, day, dusk, night}  leg        pause      run   herd water
    moose        = { 350, { 0.8, 0.3, 0.8, 0.5 },   { 8, 20 },  { 20, 60 }, 0,    0 },
    elk          = { 300, { 0.9, 0.35, 0.9, 0.5 },  { 12, 30 }, { 15, 40 }, 0.05, 20 },
    muledeer     = { 300, { 0.9, 0.3, 0.9, 0.5 },   { 10, 25 }, { 15, 45 }, 0.05, 15 },
    pronghorn    = { 250, { 0.8, 0.7, 0.8, 0.25 },  { 15, 40 }, { 10, 30 }, 0.15, 20 },
    bighorn      = { 300, { 0.7, 0.6, 0.7, 0.15 },  { 8, 20 },  { 20, 50 }, 0,    15 },
    mountaingoat = { 350, { 0.7, 0.6, 0.7, 0.15 },  { 6, 15 },  { 20, 50 }, 0,    12 },
    bison        = { 400, { 0.6, 0.6, 0.6, 0.25 },  { 10, 25 }, { 25, 70 }, 0,    20 },
    graywolf     = { 150, { 0.9, 0.3, 0.9, 0.85 },  { 25, 50 }, { 8, 25 },  0.35, 20 },
    coyote       = { 120, { 0.85, 0.55, 0.9, 0.85 }, { 15, 40 }, { 6, 20 }, 0.3,  12 },
    cougar       = { 250, { 0.7, 0.2, 0.8, 0.7 },   { 15, 35 }, { 15, 45 }, 0,    0 },
    blackbear    = { 250, { 0.8, 0.6, 0.8, 0.2 },   { 10, 25 }, { 20, 60 }, 0,    0 },
    grizzly      = { 250, { 0.8, 0.6, 0.8, 0.2 },   { 12, 30 }, { 20, 60 }, 0,    0 },
    feralhog     = { 200, { 0.8, 0.35, 0.85, 0.75 }, { 10, 25 }, { 15, 40 }, 0.1, 12 },
    javelina     = { 200, { 0.85, 0.3, 0.85, 0.5 }, { 8, 20 },  { 15, 40 }, 0.05, 12 },
    redfox       = { 150, { 0.8, 0.3, 0.9, 0.85 },  { 12, 30 }, { 8, 25 },  0.25, 0 },
    bobcat       = { 200, { 0.8, 0.3, 0.85, 0.6 },  { 10, 25 }, { 15, 40 }, 0,    0 },
    jackrabbit   = { 200, { 0.8, 0.25, 0.85, 0.8 }, { 6, 15 },  { 10, 30 }, 0.3,  0 },
    graysquirrel = { 90,  { 0.9, 0.8, 0.7, 0 },     { 4, 10 },  { 5, 20 },  0.5,  0 },
    opossum      = { 250, { 0.3, 0.05, 0.6, 0.85 }, { 6, 15 },  { 15, 40 }, 0,    0 },
    groundhog    = { 300, { 0.6, 0.6, 0.5, 0 },     { 3, 8 },   { 20, 60 }, 0,    0 },
    armadillo    = { 150, { 0.4, 0.1, 0.7, 0.85 },  { 5, 12 },  { 10, 30 }, 0,    0 },
    porcupine    = { 400, { 0.3, 0.1, 0.6, 0.7 },   { 4, 10 },  { 30, 80 }, 0,    0 },
    beaver       = { 300, { 0.6, 0.1, 0.8, 0.8 },   { 4, 10 },  { 15, 40 }, 0,    0, 10 },
    muskrat      = { 250, { 0.6, 0.2, 0.8, 0.7 },   { 3, 8 },   { 15, 40 }, 0,    0, 8 },
    wildturkey   = { 180, { 0.9, 0.8, 0.7, 0 },     { 10, 25 }, { 10, 30 }, 0,    12 },
    pheasant     = { 200, { 0.8, 0.6, 0.7, 0 },     { 5, 12 },  { 10, 30 }, 0.1,  0 },
    ruffedgrouse = { 250, { 0.7, 0.5, 0.7, 0 },     { 4, 10 },  { 15, 40 }, 0,    0 },
    bobwhite     = { 150, { 0.8, 0.6, 0.7, 0 },     { 4, 10 },  { 10, 30 }, 0.1,  8 },
    mourningdove = { 150, { 0.8, 0.6, 0.7, 0 },     { 4, 10 },  { 10, 30 }, 0,    8 },
    mallard      = { 200, { 0.7, 0.5, 0.7, 0.2 },   { 4, 10 },  { 10, 30 }, 0,    10, 6 },
    canadagoose  = { 250, { 0.7, 0.6, 0.7, 0.1 },   { 5, 12 },  { 15, 40 }, 0,    12, 10 },
    -- the alligator: none (HA_Behaviour's ambush keeps it lying still by the water)
}

local ACTIVITY = {}
for sp, r in pairs(A) do
    ACTIVITY[sp] = { wander = r[1], active = r[2], leg = r[3], pause = r[4], run = r[5], herd = r[6], water = r[7] }
end
HuntingAnimals.ACTIVITY = ACTIVITY

for sp, r in pairs(ACTIVITY) do
    local made = HuntingAnimals.added and HuntingAnimals.added[sp]
    if made then
        for role, typ in pairs(made) do
            local d = AnimalDefinitions.animals[typ]
            if d then d.wanderMul = role == "baby" and math.floor(r.wander * 0.6) or r.wander end
        end
    end
end
