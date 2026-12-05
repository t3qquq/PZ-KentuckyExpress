--[[
    Behaviour: what each species does about hunters and prey, on top of the game's own animal AI.

    The game gives every animal its wander, graze and flee, and an attack (BaseAnimalBehavior.goAttack).
    This file decides when to start an attack, when to follow, circle, stalk or wait, and when to give up,
    by each species' behaviour in tools/catalog.json (HA_Catalog.lua):

    wary      vanilla: watch, run.
    guard     moose, bison, bighorn, mountain goat: walk off at a distance, charge inside its charge range
              (a third more in the rut, or for a mother with young near); breaks off after one run.
    cornered  feral hog, javelina: run, but charge when wounded or when you get right up to it; a javelina
              charge sets the herd off.
    bear      black bear, grizzly: charge when surprised close (a sneaking player it did not see at 8 squares,
              12.8 for the grizzly), when a sow's cub is near, or when it smells
              fresh meat on you or a gut pile; a black bear often bluffs (stops short and leaves). Getting
              inside starts a siege (below).
    stalker   mountain lion: at dusk and night, shadows a lone hunter from behind; pounces when close and you
              look away; turn and face it and it slinks off (Hunting XP for spotting it). Get inside (or into
              a car) and the ambush has failed: it slinks off at once and comes back for you later that day.
    pack      wolf: follows at a distance; at night with three or more, or when you are hurt or bleeding, the
              pack closes in; also hunts deer.
    skulk     coyote: circles at night; attacks only a badly hurt hunter; hunts rabbits, raccoons, chickens.
    raider    red fox, bobcat: at night takes chickens, rabbits, turkeys, rats and mice.
    ambush    alligator: lies still by water, lunges at a person, deer or small game within 3 squares, then slides back;
              never strays far from water.
    roaming  every species but the alligator, when none of the above has it busy: walks legs across the
             country by its time of day, herds and the young together (HA_Activity.lua; the game's own
             wander alone shuffled a few squares a minute or more, and our spawns have no animal zone).
    Any grown fighter (HA_Fighting.lua) that a player hits turns on that player for about ten seconds, or
    keeps away when the Predators option is off. The young never fight. Ghost-mode and invisible players are
    ignored by all of it.

    SIEGES: a hunter who gets inside a building or a vehicle while charged (or while the wolves follow within
    25 squares) is waited out, then the animal gives up and leaves for a while. Siege clocks run only while
    the game runs (a paused game stops them; capped steps of the update, not the wall clock).
      bear     2 to 5 minutes (black), 5 to 15 (grizzly); four times (black) or twice (grizzly) as long with
               meat on you or a gut pile near. It goes to the outside door or window nearest you and batters
               it: the grizzly always, the black bear only when wounded, hungry or smelling food (otherwise it
               sniffs about the house). Every blow is a world sound that draws zombies (radius 30, grizzly 40).
               A door gives way (a 500-health door: about 2.5 minutes of a grizzly, twice that of a black
               bear) and the bear comes in; a window breaks after 2 blows (grizzly) or 4 (black bear), but no
               animal can climb through one; a barricade holds. An open ground-floor door near you: it comes
               in at once. In a car it batters the windows (the grizzly always, the black bear when wounded,
               hungry, smelling food or one time in three); the game's own window damage brings the smash,
               the glass, a car alarm and the zombie noise, and syncs. A shot from inside scares it off (the
               grizzly only two times in five).
      wolves   the pack circles 11 to 14 squares out and howls (HuntingWolfHowl every 20 to 40 s), 1 to 3
               minutes, half as long again at night.
      coyote   one circle 10 squares out, 30 to 50 seconds.
      guard    the moose (also bison, bighorn, mountain goat) stands where its charge ended, facing you,
               1 to 4 minutes.
      Mountain lion: no siege (above). Hogs and javelinas end the charge at the wall; the alligator never
      leaves the water. Step out too soon and the bear or the guard charges again. Nothing follows you
      upstairs: animals path on their own floor (canClimbStairs is off for every fighter, HA_Fighting.lua;
      the alligator clones the rat, which has it on), and a bear waits below even with the door down.
      The bear and the guard keep the charge's mark while they wait, so they never flee from you; the game
      forgets a mark after 1,100,000 game ms (about 46 real seconds at the default day length), so it is
      renewed every 15 game minutes, one more flinch each time. The wolves and the coyote drop it.
    The mountain lion's return is kept on the hunter's own record (Hunting.data: ha_cougarReturn,
    ha_cougarTill, game minutes), not on the animal, which may be thinned away: 1 to 3 game hours later,
    pushed to 17:00 if that falls in the day, with 5 game hours to find the hunter outside at dusk or night.
    The same cat if one is within 80 squares, otherwise a single new one 30 to 40 squares behind the hunter.

    WHAT THE GAME CANNOT DO (checked in the 42.22 decompile)
    Doors: an animal's own thump (AnimalAttackState) calls IsoObject.Damage(float), which lowers the
    object's "damage" field and never a map door's health (IsoDoor keeps that in health, behind a
    package-private Damage(int)); and the pathfinder sends an animal through a door only when it is
    starving (shouldBreakObstaclesDuringPathfinding). So the battering is done here: setHealth, then
    destroy(bear) at zero, which plays the break, makes its own noise and syncs the removal.
    Climbing: the game has canClimbFences, but no animal anim set has the fence-climbing state (only the
    player's), so an animal sent over a fence would hang in AnimalClimbOverFenceState waiting for its anim
    events; trees cannot be climbed at all. Black bears do not climb.
    Sound on a dedicated server: playServerSound(name, square) reaches every client whose loaded area holds
    the square (PlayWorldSoundPacket, played by event name); single player uses a world emitter.

    READING THE ANIMAL (halos to the hidden hunter, by Hunting level)
      4+   "The black bear is still out there": 8 seconds in, then every minute (every 40 s from level 8).
      6+   "It is losing interest" once the time left falls under 20% of the siege (8 points more a level
           above 6: 52% at level 10), and "It has given up" at the end.
      5+   "You feel watched" when a stalking mountain lion or following wolves are within 12 squares (4 more
           a level above 5); from level 8 it says which. Once per 10 minutes of each.
    XP (Hunting.addXP; every source has a daily cap)
      outlasting a siege (it gives up while you are still inside): bear 30, grizzly 40, wolves 25, guard 20,
          coyote 10; ha_siege, 60 a day.
      backing away from a bear: a bear that has seen you (you walked up, not sneaking) within 10 squares;
          you move at least 3 squares off without running or sprinting, until 16 away, or until it walks
          off with you 12 away; 20, ha_backoff, 40 a day. A charge cancels it.
      surviving a charge: a charge that came within reach + 2.5 squares of you ends with you alive, or
          with you getting inside (paid then, not when the siege ends; a bluff counts; killing the animal
          does not, the kill pays); 30, ha_charge, 60 a day; once per 30 s per hunter, so a pack pays once.
      spotting a stalking mountain lion: 25, spottedlion, 50 a day (as before).

    HOW A CHARGE LANDS (checked in the 42.22 decompile)
    goAttack(target) sets the FIGHTANIMAL action and paths to the target. When the path ends
    (AnimalPathFindState.exit -> doBehaviorAction -> fightAnimal) the animal swings only if its own
    fightingOpponent is set and within attackDist; goAttack never sets the attacker's fightingOpponent and
    Lua cannot write the field. The route Lua has: IsoAnimal.hitConsequences(nil, player, true, 0, false),
    a hit with no damage, sets attackedBy = player and attackedTimer = now; every update fleeFromAttacker
    then sets fightingOpponent = attackedBy, as long as the animal's adef.attackBack is on, the player is
    neither invisible nor in ghost mode, and less than 1,100,000 calendar ms (about 18 game minutes) have
    passed. With fightingOpponent on that player the animal also never flees from them (fleeFromChr).
    So a charge is four steps:
      mark     hitConsequences once, again every 15 game minutes. Side effects: one flinch (hitreact), so
               the run starts 0.7 s later; stress +20 to 40.
      go       goAttack(player), re-issued whenever the animal stands idle (path done, cut short or failed).
               goAttack does nothing while the action is FIGHTANIMAL; every path exit clears the action,
               and a stuck one is cleared here first (resetBehaviorAction), so a new target always takes.
               Out of reach it goes again at once; within reach + 1 the swings are spaced by a cooldown.
      halt     setDoingBehavior(false) + resetBehaviorAction() + stop, before any walk-off, retarget or
               wait; otherwise the running path's end would still swing.
      release  halt + setAttackedBy(nil): the charge is over and fightingOpponent goes with it. A
               behaviour that stops calling attack() in an update is released after that update.
    Only animals with attackBack are ever marked (grown ones: HA_Fighting.lua). On an animal without it the
    same mark sends it running from the player for 18 minutes.
    The bear's wait by a house keeps the mark and halts (it does not flee from that player while it waits).
    Dedicated server: there hitConsequences also sets atkTarget and calls goAttack itself, so a charge
    starts with a swing in place; it lands only if the player is already in reach (AttackConnect checks).
    In single player a player's own hit marks the animal the same way but nothing starts the attack, hence
    the turn-on-the-hitter rule above.

    Following without attacking (stalk, follow, circle, the alligator lying still) marks nothing; those
    species have a short spottingDist (HA_Fighting.lua) so the game's spotting does not send them off.

    PREY
    goAttack(prey) paths the predator and freezes the prey (the game sets the prey's blockMovement and its
    fightingOpponent). goAttack(predator) called on the prey would set the predator's fightingOpponent, but
    it also sends the prey at the predator and freezes the predator, and hitConsequences with an animal as
    the hitter makes the hit animal run from it. So the bite is done here: within 1.6 squares (reach + 0.6
    for the alligator), every 1.5 s,
    the prey loses a set share of its health (BITE; a deer takes about four wolf bites, a rabbit two from a
    fox) and flinches (HitByAnimal with no damage). The game's own animal damage (baseDmg x
    healthLossMultiplier / 0.04 with a resistance gene) would kill in one bite with these baseDmg values,
    which are set for hits on people. The prey is let go (blockMovement off, its action reset) when the
    predator gives up, after 20 s, when it gets 6 squares past the hunt range, or when the predator is
    unloaded or dies.

    Server or single player (multiplayer clients do nothing here), every half second (OnTick, throttled).
    Sandbox: HuntingAnimals.Predators (attacks on players), PredatorsHuntAnimals.
]]

if isClient() then return end

require "HuntingAnimals/HA_Core"
require "HuntingAnimals/HA_Catalog"
require "HuntingAnimals/HA_Fighting"
require "HuntingAnimals/HA_Activity"
require "HuntingAnimals/HA_Spawns"

local HA = HuntingAnimals
local B = {}
HA.Behaviour = B

local function sb(name, default)
    local v = SandboxVars and SandboxVars.HuntingAnimals and SandboxVars.HuntingAnimals[name]
    if v == nil then return default end
    return v
end

local function now() return getTimestampMs and getTimestampMs() or 0 end
-- game time in ms, the clock the game's attackedTimer runs on
local function gameMs()
    local t = 0
    pcall(function() t = getGameTime():getCalender():getTimeInMillis() end)
    return t
end
local function hour() return getGameTime():getHour() end
local function night() local h = hour(); return h >= 19 or h < 6 end
local function dusk() local h = hour(); return h >= 17 or h < 7 end

local first = {}
local function once(key, msg) if not first[key] then first[key] = true; HA.log("behaviour: " .. msg) end end

-- ---------------------------------------------------------------------------- per-animal state
local state = {}             -- animal -> table; purged of animals no longer loaded
local function S(a)
    local s = state[a]
    if not s then s = { t = 0 }; state[a] = s end
    return s
end

-- ---------------------------------------------------------------------------- helpers
local function dist(a, b)
    local dx, dy = a:getX() - b:getX(), a:getY() - b:getY()
    return math.sqrt(dx * dx + dy * dy)
end

local function players()
    return HA.Spawns and HA.Spawns.players() or {}
end

-- ghost-mode and invisible players are never followed or attacked (the game's own attack skips them too)
local function usable(p)
    -- Kentucky Express: an admin with "zombies don't attack" on is left alone too (god mode is not)
    return p and not p:isDead() and p:getVehicle() == nil and not p:isGhostMode() and not p:isInvisible()
        and not p:isZombiesDontAttack()
end

local function inside(p)
    local sq = p:getCurrentSquare()
    return sq ~= nil and (not sq:isOutside() or sq:getBuilding() ~= nil)
end

local function health(p)
    local h = 100
    pcall(function() h = p:getBodyDamage():getOverallBodyHealth() end)
    return h
end

local function bleeding(p)
    local n = 0
    pcall(function() n = p:getBodyDamage():getNumPartsBleeding() end)
    return n > 0
end

-- the cosine between where the player faces and the direction to (x, y)
local function facing(p, x, y)
    local fx, fy = 0, 1
    pcall(function() local v = p:getForwardDirection(); fx, fy = v:getX(), v:getY() end)
    local dx, dy = x - p:getX(), y - p:getY()
    local d = math.sqrt(dx * dx + dy * dy)
    if d < 0.01 then return 1 end
    return (fx * dx + fy * dy) / d
end

local MEAT = { "Base.Venison", "Base.Beef", "Base.Steak", "Base.PorkChop", "Base.MuttonChop", "Base.Rabbitmeat",
               "Base.Smallanimalmeat", "Base.Chicken", "Base.Fish" }
local function smellsOfMeat(p)
    local yes = false
    pcall(function()
        local inv = p:getInventory()
        for _, t in ipairs(MEAT) do
            if inv:containsTypeRecurse(t) then yes = true; return end
        end
        pcall(function() if inv:containsTagRecurse("HA_Meat") then yes = true end end)
    end)
    return yes
end

local function gutPileNear(a, r)
    local near = false
    pcall(function()
        if Hunting and Hunting.gutPiles then
            for _, g in ipairs(Hunting.gutPiles() or {}) do
                local dx, dy = (g.x or 0) - a:getX(), (g.y or 0) - a:getY()
                if dx * dx + dy * dy < r * r then near = true; return end
            end
        end
    end)
    return near
end

local function nearestPlayer(a, maxd)
    local best, bd = nil, maxd
    for _, p in ipairs(players()) do
        if usable(p) and math.abs(p:getZ() - a:getZ()) < 1 then
            local d = dist(a, p)
            if d < bd then best, bd = p, d end
        end
    end
    return best, bd
end

local function speciesOf(o) return HA.speciesOfType(o:getAnimalType()) end
local function sameSpecies(sp) return function(o) return speciesOf(o) == sp end end

local function role(a, sp)
    local made = HA.added[sp] or {}
    local t = a:getAnimalType()
    if t == made.male then return "male" elseif t == made.female then return "female" end
    return "baby"
end

local function young(a)
    local sp = speciesOf(a)
    return sp == nil or role(a, sp) == "baby"
end

-- Kentucky Express: always on (the sandbox option is gone; these animals are hostile here)
local function playersAttacked() return true end

local function alive(p) return p ~= nil and not p:isDead() and p:getCurrentSquare() ~= nil end
local function sheltered(p) return p:getVehicle() ~= nil or inside(p) end
local function hidden(p)
    local yes = false
    pcall(function() yes = p:isGhostMode() or p:isInvisible() or p:isZombiesDontAttack() end)
    return yes
end

-- ---------------------------------------------------------------------------- the hunter (Hunting's API)
local function level(p)
    local l = 0
    pcall(function() if Hunting and Hunting.getLevel then l = Hunting.getLevel(p) or 0 end end)
    return l
end

local function giveXP(p, n, source, cap)
    local got = 0
    pcall(function() if Hunting and Hunting.addXP then got = Hunting.addXP(p, n, source, cap) or 0 end end)
    return got
end

local function tell(p, key, arg)
    pcall(function() if Hunting and Hunting.tell then Hunting.tell(p, key, arg) end end)
end

local function playerKey(p)
    local k = "?"
    pcall(function() k = (Hunting and Hunting.playerKey) and Hunting.playerKey(p) or p:getUsername() end)
    return tostring(k)
end

-- per-hunter throttles (a pack ends several charges in one update; two coyotes read the same)
local lastFor = {}
local function every(p, what, ms)
    local key = playerKey(p) .. "|" .. what
    local t = lastFor[key]
    if t and now() - t < ms then return false end
    lastFor[key] = now()
    return true
end

-- a sound at a point: to every client that has it loaded on a server, a world emitter in single player
local function sound(name, x, y, z)
    local ok, err = pcall(function()
        if isServer() then
            local sq = getCell():getGridSquare(math.floor(x), math.floor(y), math.floor(z))
            if sq then playServerSound(name, sq) end
        else
            getWorld():getFreeEmitter(x, y, z):playSound(name)
        end
    end)
    if not ok then once("fail_sound_" .. name, "sound " .. name .. " failed: " .. tostring(err)) end
end

local function survived(p)
    if not alive(p) or not every(p, "survived", 30000) then return end
    if giveXP(p, 30, "ha_charge", 60) > 0 then tell(p, "IGUI_HA_SurvivedCharge") end
    once("survived", "first charge survived")
end

-- ---------------------------------------------------------------------------- the four steps of a charge
local MARK_AGAIN = 15 * 60000       -- game ms; the game forgets the mark after 1,100,000

local function failed(what, err) once("fail_" .. what, what .. " failed: " .. tostring(err)) end

-- set by every move or stop this file orders (halt, go, walkTo, runTo) during one animal's step: an animal
-- some behaviour moved is left out of the roaming for 10 s (B.update), so a follow, a circle or a stalk
-- that re-paths every few seconds keeps it
local touched = false

local function halt(a)
    touched = true
    local ok, err = pcall(function()
        local b = a:getBehavior()
        b:setDoingBehavior(false)
        b:resetBehaviorAction()
        a:stopAllMovementNow()
    end)
    if not ok then failed("halt", err) end
end

local function mark(a, p, s)
    local ok, err = pcall(function() a:hitConsequences(nil, p, true, 0, false) end)
    if not ok then failed("mark", err) end
    s.markedAt = gameMs()
    s.goAfter = now() + 700                     -- let the flinch play out before the run
end

-- path at the target, clearing whatever action is stuck first (goAttack ignores a call while FIGHTANIMAL)
local function go(a, target)
    touched = true
    local ok, err = pcall(function()
        local b = a:getBehavior()
        b:setBlockMovement(false)
        b:setDoingBehavior(false)
        b:resetBehaviorAction()
        a:setVariable("animalRunning", true)
        b:goAttack(target)
    end)
    if not ok then failed("goAttack", err) end
    return ok
end

-- the charge is over: the one place a charge ends, so surviving it pays here (an animal that dies or is
-- unloaded never gets here: the kill pays on its own)
local function release(a, s)
    if s.eng then
        local p = s.eng
        pcall(function() if a:getAttackedBy() == p then a:setAttackedBy(nil) end end)
        halt(a)
        if s.closest and s.closest <= (s.reach or 1) + 2.5 then survived(p) end
    end
    s.eng, s.markedAt, s.goAfter, s.closest = nil, nil, nil, nil
end

local function idle(a)
    local yes = true
    pcall(function() yes = not a:isAnimalMoving() and not a:isAnimalAttacking() end)
    return yes
end

-- ---------------------------------------------------------------------------- prey
local BITE = { graywolf = 0.3, coyote = 0.4, redfox = 0.5, bobcat = 0.5, alligator = 0.6 }

-- prey a predator has frozen (startChase): never sent roaming while held (the game freezes it with
-- blockMovement, which Lua cannot read); now() when caught, dropped after a minute at most
local held = {}

local function letGo(prey)
    held[prey] = nil
    pcall(function()
        local b = prey:getBehavior()
        b:setBlockMovement(false)
        b:resetBehaviorAction()                 -- clears its fightingOpponent (the predator)
    end)
end

local function dropPrey(a, s)
    if not s.prey then return end
    letGo(s.prey)
    s.prey = nil
    halt(a)
end

-- One step of a charge at player p (the target must be a player; prey goes through startChase).
-- cooldownMs spaces the swings once within reach.
local function attack(a, target, s, cooldownMs)
    if not target or young(a) then return false end
    s.pressed = true
    if s.prey then dropPrey(a, s) end
    if s.eng ~= target then
        if s.eng then release(a, s) end
        s.eng = target
        mark(a, target, s)
        once("mark", "first charge marked")
    elseif not s.markedAt or gameMs() - s.markedAt > MARK_AGAIN then
        mark(a, target, s)
    end
    s.target, s.lastPress = target, now()
    local d = dist(a, target)
    if not s.closest or d < s.closest then s.closest = d end
    if s.goAfter and now() < s.goAfter then return true end
    if not idle(a) then return true end
    local close = d <= (s.reach or 1) + 1
    if close and s.nextHit and now() < s.nextHit then return true end
    local ok = go(a, target)
    if close then s.nextHit = now() + (cooldownMs or 1500) end
    return ok
end

-- keep the mark on p without running at them (the bear and the guard in a siege); the game forgets a mark
-- after 1,100,000 game ms, so it is renewed like a charge's
local function hold(a, p, s)
    s.pressed = true
    local marked = false
    if s.eng ~= p then
        if s.eng then release(a, s) end
        s.eng = p
        mark(a, p, s)
        marked = true
    elseif not s.markedAt or gameMs() - s.markedAt > MARK_AGAIN then
        mark(a, p, s)
        marked = true
    end
    -- halt after every mark too: on a dedicated server the mark itself starts a run at the player
    if marked or not s.held then s.held = true; halt(a) end
end

local function walkTo(a, x, y)
    touched = true
    pcall(function()
        a:setVariable("animalRunning", false)
        a:pathToLocation(math.floor(x), math.floor(y), math.floor(a:getZ()))
    end)
end

local function runTo(a, x, y)
    touched = true
    pcall(function()
        a:setVariable("animalRunning", true)
        a:pathToLocation(math.floor(x), math.floor(y), math.floor(a:getZ()))
    end)
end

local function leave(a, from, s, far)
    if s.prey then dropPrey(a, s) end
    release(a, s)
    halt(a)
    s.target, s.lastPress, s.follow, s.lastFollow = nil, nil, nil, nil
    s.siege, s.entering, s.focus, s.held = nil, nil, nil, nil
    s.mode = "leave"
    s.until_ = now() + 30000
    pcall(function()
        local dx, dy = a:getX() - from:getX(), a:getY() - from:getY()
        local d = math.sqrt(dx * dx + dy * dy)
        if d < 0.01 then dx, dy, d = 1, 0, 1 end
        runTo(a, a:getX() + dx / d * (far or 30), a:getY() + dy / d * (far or 30))
    end)
end

local function animalsNear(a, r, pred)
    local out = {}
    pcall(function()
        local list = getCell():getAnimals()
        for i = 0, list:size() - 1 do
            local o = list:get(i)
            if o ~= a and not o:isDead() and not HA.onHook(o) and math.abs(o:getZ() - a:getZ()) < 1 then
                local dx, dy = o:getX() - a:getX(), o:getY() - a:getY()
                if dx * dx + dy * dy < r * r and pred(o) then out[#out + 1] = o end
            end
        end
    end)
    return out
end

local PREY_SMALL = { rabbuck = 1, rabdoe = 1, rabkitten = 1, raccoonboar = 1, raccoonsow = 1, raccoonkit = 1,
                     hen = 1, cockerel = 1, chick = 1, rat = 1, ratfemale = 1, ratbaby = 1, mouse = 1, mousefemale = 1,
                     mousebaby = 1, turkeypoult = 1 }
local PREY_BIRDS = { hen = 1, cockerel = 1, chick = 1, turkeyhen = 1, gobblers = 1, turkeypoult = 1 }
local PREY_DEER = { doe = 1, buck = 1, fawn = 1 }

local function isSmallPrey(o)
    local t = o:getAnimalType()
    if PREY_SMALL[t] then return true end
    local sp = speciesOf(o)
    local def = sp and HA.catalog[sp]
    return def ~= nil and (def.group == "Small game" or def.group == "Birds") and def.behaviour ~= "raider"
end

local function isDeer(o)
    if PREY_DEER[o:getAnimalType()] then return true end
    local sp = speciesOf(o)
    return sp == "muledeer" or sp == "elk" or sp == "pronghorn"
end

local function toughness(o)
    return speciesOf(o) == "elk" and 1.6 or 1
end

local function startChase(a, s, prey, range)
    if young(a) or s.prey or s.eng then return false end
    s.prey, s.preyUntil, s.preyRange = prey, now() + 20000, range
    held[prey] = now()
    go(a, prey)
    once("hunt", "first predator going after an animal")
    return true
end

-- one step of a chase; false when it is over
local function chase(a, sp, s)
    local prey = s.prey
    local gone, d = true, 99
    pcall(function()
        gone = prey:isDead() or prey:getCurrentSquare() == nil or not prey:isExistInTheWorld()
        d = dist(a, prey)
    end)
    if gone or now() > s.preyUntil or d > s.preyRange + 6 then
        dropPrey(a, s)
        return false
    end
    if d <= math.max(1.6, (s.reach or 1) + 0.6) then
        s.preyUntil = math.max(s.preyUntil, now() + 4000)
        if now() >= (s.nextBite or 0) then
            s.nextBite = now() + 1500
            local bite = (BITE[sp] or 0.35) / toughness(prey)
            pcall(function()
                a:faceThisObject(prey)
                prey:HitByAnimal(a, true)       -- the flinch only
                prey:setHealth(prey:getHealth() - bite)
            end)
            once("bite", "first predator bite on an animal (" .. sp .. ")")
            local dead = false
            pcall(function() dead = prey:isDead() end)
            if dead then
                s.prey = nil
                halt(a)
                once("kill", "first animal killed by a predator (" .. sp .. ")")
                return false
            end
        end
        return true
    end
    if idle(a) then go(a, prey) end
    return true
end

local function huntPrey(a, s, r, pred, chance)
    if s.prey or s.eng or not sb("PredatorsHuntAnimals", true) or ZombRand(100) >= chance then return false end
    local prey = animalsNear(a, r, pred)
    if #prey == 0 then return false end
    return startChase(a, s, prey[ZombRand(#prey) + 1], r)
end

local function hasYoungNear(a, sp, r)
    local made = HA.added[sp]
    if not made or not made.baby then return false end
    return #animalsNear(a, r, function(o) return o:getAnimalType() == made.baby end) > 0
end

-- ---------------------------------------------------------------------------- the behaviours
local R = {}

function R.guard(a, sp, def, s)
    if role(a, sp) == "baby" then return end
    local p, d = nearestPlayer(a, 30)
    if not p or not playersAttacked() then return end
    local reach = def.charge or 4
    if (Hunting and Hunting.isRut and Hunting.isRut() and sp == "moose") or
       (role(a, sp) == "female" and hasYoungNear(a, sp, 12)) then
        reach = reach * 1.35
    end
    if s.mode == "charge" then
        if now() > s.until_ or d > reach * 2.5 or inside(p) then
            -- Kentucky Express: the rest after a charge is per species (catalog chargeRest)
            s.mode, s.cool = nil, now() + (def.chargeRest or 45000)
            release(a, s)
            walkTo(a, a:getX() + (a:getX() - p:getX()), a:getY() + (a:getY() - p:getY()))
        else
            attack(a, p, s, 1800)
        end
        return
    end
    if d < reach and not inside(p) and not (s.cool and now() < s.cool) then
        once("guard", "first guard charge (" .. sp .. ")")
        -- Kentucky Express: how long a charge lasts is per species (catalog chargeTime)
        s.mode, s.until_ = "charge", now() + (def.chargeTime or 9000)
        attack(a, p, s, 1800)
    end
end

function R.cornered(a, sp, def, s)
    if role(a, sp) == "baby" then return end
    local p, d = nearestPlayer(a, 20)
    if not p or not playersAttacked() then return end
    if s.mode == "charge" then
        if now() > s.until_ or d > 14 or inside(p) then s.mode = nil; leave(a, p, s, 25) else attack(a, p, s, 1500) end
        return
    end
    local hurt = false
    pcall(function() hurt = a:getHealth() < 0.75 end)
    -- Kentucky Express: the unprovoked charge range is per species (catalog charge; the original's 2.2)
    local reach = def.charge or 2.2
    if d < reach or (hurt and d < math.max(9, reach)) then
        s.mode, s.until_ = "charge", now() + 10000
        attack(a, p, s, 1500)
        if sp == "javelina" or def.herd then          -- the grown ones of the herd charge together
            for _, o in ipairs(animalsNear(a, 10, sameSpecies(sp))) do
                if not young(o) then
                    local os = S(o)
                    os.mode, os.until_ = "charge", now() + 8000
                    attack(o, p, os, 1500)
                end
            end
        end
        once("cornered", "first cornered charge (" .. sp .. ")")
    end
end

function R.bear(a, sp, def, s)
    local grizzly = def.aggressive == true
    local k = grizzly and 1.6 or 1.0
    if role(a, sp) == "baby" then return end
    local p, d = nearestPlayer(a, 40 * k)
    -- coming in through an open or broken door: after the hunter it lost into the house
    if s.mode == "charge" and s.entering and alive(s.target) and not hidden(s.target) then
        p, d = s.target, dist(a, s.target)
    end
    if not p then s.seen, s.backPaid = nil, nil; return end
    if not playersAttacked() then return end
    if s.mode == "charge" then
        if now() > s.until_ or d > 30 * k then s.mode, s.entering = nil, nil; leave(a, p, s, 35); s.cool = now() + 120000; return end
        if s.bluff and d < 3.5 then
            s.mode, s.bluff = nil, nil
            leave(a, p, s, 30)
            s.cool = now() + 180000
            once("bluff", "first bluff charge")
            return
        end
        if sheltered(p) and not s.entering then return end    -- the siege takes it (startSiegeIf)
        attack(a, p, s, 2200)
        return
    end
    if s.cool and now() < s.cool then return end
    local why = nil
    if d < 4.5 * k and s.seen ~= p then why = "surprise" end
    if not why and role(a, sp) == "female" and hasYoungNear(a, sp, 15) and d < 12 * k then why = "cubs" end
    if not why and d < 10 * k and (smellsOfMeat(p) or gutPileNear(a, 12)) then why = "food" end
    -- a player who walks up is noticed at 8 squares; one who sneaks in is not, and close in that is a surprise
    local sneaking = false
    pcall(function() sneaking = p:isSneaking() end)
    if d < 8 * k and not sneaking then s.seen = p end
    if d > 20 * k then s.seen, s.backPaid = nil, nil end
    if why then
        local odds = grizzly and 85 or (why == "surprise" and 55 or 75)
        if ZombRand(100) < odds then
            s.mode, s.until_ = "charge", now() + 12000
            s.bluff = (not grizzly) and ZombRand(100) < 40
            attack(a, p, s, 2200)
            once("bear", "first bear charge (" .. why .. ")")
        else
            leave(a, p, s, 30)
            s.cool = now() + 120000
        end
    end
end

-- the mountain lion that lost a hunter into a house comes back for them later the same day: kept on the
-- hunter's own record (plain numbers, game minutes), since the cat may be thinned away meanwhile
local function cougarWillReturn(p)
    if not (Hunting and Hunting.data and Hunting.gameMinutes) then
        once("noreturn", "mountain lion return needs the Hunting mod's data and gameMinutes")
        return
    end
    local ok, err = pcall(function()
        local d = Hunting.data(p)
        if not d then return end
        local gm = Hunting.gameMinutes()
        local wait = ZombRand(60, 181)
        local gt = getGameTime()
        local h = (gt:getHour() + gt:getMinutes() / 60 + wait / 60) % 24
        if h >= 7 and h < 17 then wait = wait + (17 - h) * 60 end   -- it hunts at dusk and night
        d.ha_cougarReturn = gm + wait
        d.ha_cougarTill = gm + wait + 300
    end)
    if not ok then failed("cougar return", err) end
end

-- "you feel watched": from Hunting level 5, closer in at 5 and farther out with every level
local function watched(p, what, d)
    local L = level(p)
    if L < 5 or d > 12 + 4 * (L - 5) then return end
    if not every(p, "watched_" .. what, 600000) then return end
    if L >= 8 then
        tell(p, what == "lion" and "IGUI_HA_WatchedLion" or "IGUI_HA_WatchedPack")
    else
        tell(p, "IGUI_HA_Watched")
    end
    once("watched", "first 'you feel watched' (" .. what .. ")")
end

function R.stalker(a, sp, def, s)
    if role(a, sp) == "baby" then return end
    -- the ambush failed: the hunter it was after got inside or into a car
    local was = s.stalkP
    if was and (s.mode == "stalk" or s.mode == "pounce") and alive(was) and sheltered(was) then
        s.mode = nil
        leave(a, was, s, 40)
        s.until_ = now() + 180000
        s.stalkP = nil
        cougarWillReturn(was)
        once("lionin", "first mountain lion slinking off from a hunter who got inside")
        return
    end
    local p, d = nil, 99
    -- back for the hunter it lost (cougarReturns)
    if s.focus then
        if alive(s.focus) and usable(s.focus) and math.abs(s.focus:getZ() - a:getZ()) < 1 and dist(a, s.focus) < 90 then
            p, d = s.focus, dist(a, s.focus)
        else
            s.focus = nil
        end
    end
    if not p then p, d = nearestPlayer(a, 50) end
    if not p then s.mode = nil; return end
    if not playersAttacked() or inside(p) then
        s.mode = nil
        return
    end
    s.stalkP = p
    -- the pounce, once started, runs its course
    if s.mode == "pounce" then
        if now() < s.until_ and d < 12 then attack(a, p, s, 2000); return end
        s.mode = nil
        leave(a, p, s, 30)
        s.until_ = now() + 120000
        return
    end
    if not dusk() then
        if s.mode == "stalk" then s.mode = nil end
        return
    end
    -- a lone hunter only
    for _, o in ipairs(players()) do
        if o ~= p and usable(o) and dist(o, p) < 20 then return end
    end
    local looks = facing(p, a:getX(), a:getY())
    if d < 18 and looks > 0.8 then
        s.spotted = (s.spotted or 0) + 1
        if s.spotted >= 2 then
            s.spotted = 0
            leave(a, p, s, 40)
            s.until_ = now() + 600000
            pcall(function()
                if Hunting and Hunting.addXP then Hunting.addXP(p, 25, "spottedlion", 50) end
                if Hunting and Hunting.tell then Hunting.tell(p, "IGUI_HuntingAnimals_SpottedLion") end
            end)
            once("spotted", "first mountain lion spotted and backing off")
            return
        end
    else
        s.spotted = 0
    end
    if d < 6 and looks < -0.2 then
        once("pounce", "first mountain lion pounce")
        s.mode, s.until_ = "pounce", now() + 6000
        attack(a, p, s, 2000)
        return
    end
    s.mode = "stalk"
    watched(p, "lion", d)
    if not s.repath or now() > s.repath then
        s.repath = now() + 4000
        local fx, fy = 0, 1
        pcall(function() local v = p:getForwardDirection(); fx, fy = v:getX(), v:getY() end)
        local behind = d > 9 and 12 or 6            -- never inside 3: a wild animal there runs
        walkTo(a, p:getX() - fx * behind + ZombRand(-1, 2), p:getY() - fy * behind + ZombRand(-1, 2))
    end
end

function R.pack(a, sp, def, s)
    if role(a, sp) == "baby" then return end
    local p, d = nearestPlayer(a, 45)
    local hp = 1
    pcall(function() hp = a:getHealth() end)
    if hp < 0.4 and p then leave(a, p, s, 40); return end
    if not p or not playersAttacked() then
        huntPrey(a, s, 12, isDeer, 3)
        return
    end
    local pack = #animalsNear(a, 20, sameSpecies(sp)) + 1
    local weak = health(p) < 60 or bleeding(p)
    if (night() and pack >= 3) or weak then
        if not inside(p) and d < 30 then
            once("pack", "first wolf pack closing in")
            attack(a, p, s, 1800)
            return
        end
    end
    -- following a hunter out in the open: getting inside from here starts a siege (startSiegeIf)
    if d <= 25 and not sheltered(p) then
        s.follow, s.lastFollow = p, now()
        watched(p, "pack", d)
    end
    if d < 40 and (not s.repath or now() > s.repath) then
        s.repath = now() + 5000
        local dx, dy = a:getX() - p:getX(), a:getY() - p:getY()
        local dd = math.max(0.1, math.sqrt(dx * dx + dy * dy))
        walkTo(a, p:getX() + dx / dd * 15 + ZombRand(-3, 4), p:getY() + dy / dd * 15 + ZombRand(-3, 4))
    end
end

function R.skulk(a, sp, def, s)
    if role(a, sp) == "baby" or not night() then return end
    local p, d = nearestPlayer(a, 30)
    if p and playersAttacked() and health(p) < 40 and not inside(p) and d < 18 then
        once("skulk", "first coyote going after a hurt hunter")
        attack(a, p, s, 1800)
        return
    end
    if huntPrey(a, s, 10, isSmallPrey, 6) then return end
    if p and d < 25 and (not s.repath or now() > s.repath) then
        s.repath = now() + 6000
        s.angle = (s.angle or ZombRandFloat(0, 6.28)) + 0.7
        walkTo(a, p:getX() + math.cos(s.angle) * 13, p:getY() + math.sin(s.angle) * 13)
    end
end

function R.raider(a, sp, def, s)
    if role(a, sp) == "baby" or not night() then return end
    huntPrey(a, s, 12, function(o)
        local t = o:getAnimalType()
        return PREY_BIRDS[t] or PREY_SMALL[t] or speciesOf(o) == "wildturkey"
    end, 5)
end

local waterCache = {}
local function waterNear(a, r)
    local key = math.floor(a:getX() / 4) .. "_" .. math.floor(a:getY() / 4) .. "_" .. r
    local c = waterCache[key]
    if c ~= nil then return c end
    local found = false
    local cell = getCell()
    local x0, y0 = math.floor(a:getX()), math.floor(a:getY())
    for d = 1, r do
        for _, o in ipairs({ { d, 0 }, { -d, 0 }, { 0, d }, { 0, -d }, { d, d }, { -d, -d }, { d, -d }, { -d, d } }) do
            local sq = cell:getGridSquare(x0 + o[1], y0 + o[2], 0)
            if sq and sq:isWaterSquare() then found = { sq:getX(), sq:getY() }; break end
        end
        if found then break end
    end
    waterCache[key] = found
    return found
end

function R.ambush(a, sp, def, s)
    if role(a, sp) == "baby" then return end
    local w = waterNear(a, 12)
    if not w then
        local far = waterNear(a, 30)
        if far and (not s.repath or now() > s.repath) then
            s.repath = now() + 8000
            walkTo(a, far[1], far[2])
        end
        return
    end
    local p, d = nearestPlayer(a, 6)
    if p and d < 3.2 and playersAttacked() then
        once("ambush", "first alligator lunge")
        attack(a, p, s, 2500)
        s.back = now() + 6000
        return
    end
    -- deer and small game only: a bite takes 0.6 of the health, two would fell a bison or a cow
    local prey = animalsNear(a, 3.2, function(o) return speciesOf(o) ~= sp and (isDeer(o) or isSmallPrey(o)) end)
    if #prey > 0 and sb("PredatorsHuntAnimals", true) and startChase(a, s, prey[1], 5) then
        s.back = now() + 8000
        return
    end
    if s.back and now() > s.back then
        s.back = nil
        walkTo(a, w[1], w[2])
        return
    end
    -- lie still most of the time
    if not s.lie or now() > s.lie then
        s.lie = now() + ZombRandFloat(20000, 60000)
        local still = ZombRand(100) < 75
        pcall(function() a:getBehavior():setBlockMovement(still) end)
    end
end

-- ---------------------------------------------------------------------------- roaming
-- The legs an idle wild animal walks when nothing here is after it (profiles and the rules: HA_Activity.lua).
-- One leg is a pathToLocation like the game's own wander, only longer and with a heading kept from leg to
-- leg; the game's short wander still runs in the pauses. A grown one that sets off records its leg for 25 s
-- (legs[species]); the herd within its herd radius, and the young within 15, follow it to the same place.
local ACT = HA.ACTIVITY or {}
local legs = {}              -- species -> list of { by, x, y (where it set off), tx, ty, t, run }
local LEG_KEEP = 25000
local YOUNG_FOLLOW = 15

local function slot()
    local h = hour()
    if h >= 5 and h < 8 then return 1 end
    if h >= 8 and h < 17 then return 2 end
    if h >= 17 and h < 21 then return 3 end
    return 4
end

local function raining()
    local yes = false
    pcall(function() yes = getClimateManager():getPrecipitationIntensity() > 0.1 end)
    return yes
end

-- nothing here or in the game has it busy: no charge, chase, siege, leave, stalk or follow (moved by a
-- behaviour in the last 10 s), not held as prey, standing idle, not alerted, fleeing a sound, eating,
-- sitting, penned, tied, hooked or burning
local FREE_CHECKS = {
    function(a) return a:isWild() end,
    function(a) return not a:isAnimalMoving() end,
    function(a) return not a:isAnimalAttacking() end,
    function(a) return not a:isAnimalEating() end,
    function(a) return not a:isAnimalSitting() end,
    function(a) return not a:isAlerted() end,
    function(a) return a:getLastSoundRespondedTo() == nil end,
    function(a) return a:getDZone() == nil end,
    function(a) return not a:isOnHook() end,
    function(a) return not a:isOnFire() end,
    function(a) return a:getData():getAttachedPlayer() == nil end,
    function(a) return a:getData():getAttachedTree() == nil end,
}
local function free(a, s)
    if s.eng or s.prey or s.siege or s.entering or s.focus then return false end
    if s.mode and s.mode ~= "leave" then return false end
    if s.mode == "leave" and now() < (s.until_ or 0) then return false end
    if s.claimUntil and now() < s.claimUntil then return false end
    if held[a] and now() - held[a] < 60000 then return false end
    -- one call each, so a method Lua cannot reach skips that check (logged once) instead of every animal
    for i, c in ipairs(FREE_CHECKS) do
        local ok, yes = pcall(c, a)
        if not ok then
            once("roamcheck" .. i, "roaming check " .. i .. " failed (skipped): " .. tostring(yes))
        elseif not yes then
            return false
        end
    end
    return true
end

local function nearestPlayerDist(x, y)
    local bd = nil
    for _, p in ipairs(players()) do
        if not p:isDead() then
            local dx, dy = p:getX() - x, p:getY() - y
            local d = math.sqrt(dx * dx + dy * dy)
            if not bd or d < bd then bd = d end
        end
    end
    return bd or 999
end

-- a square a leg may end on: loaded, outdoors, dry, free, no building within 8, not toward a player (not
-- inside 15 of one unless already that close), not away past 75 from every player (off the loaded ground),
-- by water for a water species
local function legEnd(a, x, y, prof, here)
    x, y = math.floor(x), math.floor(y)
    local sq = getCell():getGridSquare(x, y, math.floor(a:getZ()))
    if not sq or not sq:isOutside() or sq:isWaterSquare() or sq:getBuilding() ~= nil then return false end
    local ok = false
    pcall(function() ok = sq:isFree(false) end)
    if not ok then return false end
    local Sp = HA.Spawns
    if Sp and Sp.nearBuilding and Sp.nearBuilding(x, y) then return false end
    local there = nearestPlayerDist(x, y)
    if there < 15 and there < here then return false end
    if there > 75 and there > here then return false end
    if prof.water and Sp and Sp.nearWater and not Sp.nearWater(x, y, prof.water) then return false end
    return true
end

local function roamPath(a, x, y, run)
    pcall(function()
        a:setVariable("animalRunning", run == true)
        a:pathToLocation(math.floor(x), math.floor(y), math.floor(a:getZ()))
    end)
end

-- the newest leg of this species that set off within r of the animal (not its own), dropping old ones
local function legNear(sp, a, r)
    local list = legs[sp]
    if not list then return nil end
    local t, best, bd = now(), nil, r * r
    for i = #list, 1, -1 do
        local L = list[i]
        if t - L.t > LEG_KEEP then
            table.remove(list, i)
        elseif L.by ~= a then
            local dx, dy = L.x - a:getX(), L.y - a:getY()
            local d2 = dx * dx + dy * dy
            if d2 < bd then best, bd = L, d2 end
        end
    end
    return best
end

local function clamp(v, m) return math.max(-m, math.min(m, v)) end

-- go with leg L, keeping its place in the group (its offset from where the leader set off, at most 4)
local function follow(a, s, L, prof, here)
    local ox = clamp(a:getX() - L.x, 4) + ZombRandFloat(-1, 1)
    local oy = clamp(a:getY() - L.y, 4) + ZombRandFloat(-1, 1)
    for i = 1, 4 do
        local x, y = L.tx + ox, L.ty + oy
        if i > 1 then x, y = L.tx + ZombRandFloat(-3, 3), L.ty + ZombRandFloat(-3, 3) end
        if legEnd(a, x, y, prof, here) then
            roamPath(a, x, y, L.run)
            s.roamLeg, s.roamWalking = L, true
            s.heading = math.atan2(L.ty - L.y, L.tx - L.x)
            return true
        end
    end
    s.roamLeg = L                               -- no room by the leader's end: not tried again
    return false
end

local TURNS = { 0, 0.7, -0.7, 1.4, -1.4, 2.2, -2.2, 3.14 }

local function roam(a, sp, def, s)
    local prof = ACT[sp]
    if not prof or (def and def.behaviour == "ambush") then return end
    local t = now()
    -- in a pause with no leg of its kind to join: nothing to do yet (spares the checks below)
    if not s.roamWalking and s.roamNext and t < s.roamNext and not (legs[sp] and #legs[sp] > 0) then return end
    if not free(a, s) then return end
    if s.roamWalking then                       -- just got there (or the path ended): the pause starts
        s.roamWalking = false
        s.roamNext = t + ZombRandFloat(prof.pause[1], prof.pause[2]) * 1000
    end
    local here = nearestPlayerDist(a:getX(), a:getY())
    local baby = role(a, sp) == "baby"
    -- with the group: a leg a herd-mate (or, for the young, any grown one) set off on just now
    local L = legNear(sp, a, baby and math.max(prof.herd or 0, YOUNG_FOLLOW) or (prof.herd or 0))
    if L and s.roamLeg ~= L then
        if follow(a, s, L, prof, here) then return end
    end
    if s.roamNext == nil then s.roamNext = t + ZombRandFloat(0, prof.pause[2]) * 1000 end
    if t < s.roamNext then return end
    s.roamNext = t + ZombRandFloat(prof.pause[1], prof.pause[2]) * 1000
    -- the young set off on their own only with no grown one of their kind near
    if baby and #animalsNear(a, YOUNG_FOLLOW, function(o) return speciesOf(o) == sp and not young(o) end) > 0 then
        return
    end
    local act = prof.active[slot()] or 0
    if raining() then act = act * 0.6 end
    if ZombRandFloat(0, 1) >= act then return end              -- resting
    local x0, y0 = a:getX(), a:getY()
    local heading = s.heading or ZombRandFloat(-3.14, 3.14)
    local tx, ty = nil, nil
    -- a water species away from its water goes back to it
    local Sp = HA.Spawns
    if prof.water and Sp and Sp.nearWater and not Sp.nearWater(math.floor(x0), math.floor(y0), prof.water) then
        local w = waterNear(a, 30)
        if w then tx, ty = w[1], w[2] end
    end
    -- a straggler (more than 10 from the middle of its herd) heads back to it
    if not tx and (prof.herd or 0) > 0 then
        local mates = animalsNear(a, 30, sameSpecies(sp))
        if #mates > 0 then
            local mx, my = x0, y0
            for _, o in ipairs(mates) do mx, my = mx + o:getX(), my + o:getY() end
            mx, my = mx / (#mates + 1), my / (#mates + 1)
            if (mx - x0) * (mx - x0) + (my - y0) * (my - y0) > 100 then
                heading = math.atan2(my - y0, mx - x0)
            end
        end
    end
    if not tx then
        heading = heading + ZombRandFloat(-0.9, 0.9)
        local len = ZombRandFloat(prof.leg[1], prof.leg[2])
        if baby then len = len * 0.5 end
        for _, turn in ipairs(TURNS) do
            local h = heading + turn
            local x, y = x0 + math.cos(h) * len, y0 + math.sin(h) * len
            if legEnd(a, x, y, prof, here) then tx, ty, heading = x, y, h; break end
        end
    end
    if not tx then s.heading = ZombRandFloat(-3.14, 3.14); return end
    local run = ZombRandFloat(0, 1) < (prof.run or 0)
    roamPath(a, tx, ty, run)
    s.heading, s.roamWalking = heading, true
    local leg = { by = a, x = x0, y = y0, tx = tx, ty = ty, t = t, run = run }
    s.roamLeg = leg
    if not baby then
        legs[sp] = legs[sp] or {}
        table.insert(legs[sp], leg)
    end
    once("roam_" .. sp, ("first roaming leg (%s, %d squares%s)"):format(sp,
        math.floor(math.sqrt((tx - x0) * (tx - x0) + (ty - y0) * (ty - y0)) + 0.5), run and ", trotting" or ""))
end

-- ---------------------------------------------------------------------------- hit by a player
-- A player's hit sets attackedBy on the animal (our own mark sets it to s.eng, so that one is skipped).
local function retaliate(a, sp, s)
    if young(a) or not (HA.FIGHT and HA.FIGHT[sp]) then return false end
    local by = nil
    pcall(function()
        local o = a:getAttackedBy()
        if o ~= nil and o ~= s.eng and instanceof(o, "IsoPlayer") then by = o end
    end)
    if by then
        if s.prey then dropPrey(a, s) end
        if playersAttacked() and usable(by) and not inside(by) then
            if s.eng then release(a, s) end
            s.eng, s.markedAt, s.goAfter = by, gameMs(), nil   -- the player's hit is the mark
            s.mode, s.until_ = "retaliate", now() + 10000
            once("retaliate", "first animal turning on the player who hit it (" .. sp .. ")")
            if sp == "javelina" or (HA.catalog and HA.catalog[sp] and HA.catalog[sp].herd) then   -- the herd joins in (R.cornered charges)
                for _, o in ipairs(animalsNear(a, 10, sameSpecies(sp))) do
                    if not young(o) then
                        local os = S(o)
                        os.mode, os.until_ = "charge", now() + 8000
                    end
                end
            end
        else
            pcall(function() a:setAttackedBy(nil) end)
            leave(a, by, s, 40)
            return true
        end
    end
    if s.mode ~= "retaliate" then return false end
    local p = s.eng
    if not p or now() > s.until_ or not usable(p) or inside(p) or dist(a, p) > 25 then
        s.mode = nil
        if p then leave(a, p, s, 35) else release(a, s) end
        return true
    end
    attack(a, p, s, 1600)
    return true
end

-- ---------------------------------------------------------------------------- sieges
-- One table per siege (g), shared by the whole pack for wolves: g.p the hunter, g.kind, g.t seconds waited
-- (counted once per update, from the capped update step, so a paused game stops it), g.len seconds it
-- will wait, g.over once it ends ("gaveup", "scared", "out", "in", "lost").
local tickNo = 0
local SIEGE_OF = { bear = "bear", pack = "pack", skulk = "coyote", guard = "guard" }
local SIEGE_XP = { bear = 30, pack = 25, guard = 20, coyote = 10 }

local function isGrizzly(def) return def ~= nil and def.aggressive == true end

local function hungryOrHurt(a)
    local yes = false
    pcall(function() yes = a:getHealth() < 0.8 or a:getHunger() > 0.6 end)
    return yes
end

local function motivated(a, p)
    return hungryOrHurt(a) or smellsOfMeat(p) or gutPileNear(a, 15)
end

local function whoOf(sp)
    local def = HA.catalog and HA.catalog[sp]
    return "The " .. string.lower(def and def.name or "animal")
end

local function siegeLength(kind, a, def, p)
    if kind == "bear" then
        local g = isGrizzly(def)
        local t = g and ZombRandFloat(300, 900) or ZombRandFloat(120, 300)
        if smellsOfMeat(p) or gutPileNear(a, 15) then t = t * (g and 2 or 4) end
        return t
    elseif kind == "pack" then
        return ZombRandFloat(60, 180) * (night() and 1.5 or 1)
    elseif kind == "coyote" then
        return ZombRandFloat(30, 50)
    end
    return ZombRandFloat(60, 240)
end

-- the halos that read the animal, by the hunter's level (once per update for the siege)
local function reads(g)
    local p = g.p
    local L = level(p)
    if L < 4 then return end
    local pack = g.kind == "pack"
    local who = whoOf(g.sp)
    if L >= 6 and not g.waning and g.t >= 8 and 1 - g.t / g.len <= 0.2 + 0.08 * (L - 6) then
        g.waning = true
        if every(p, "read_waning", 20000) then tell(p, pack and "IGUI_HA_SiegeWaningPack" or "IGUI_HA_SiegeWaning", who) end
        return
    end
    if not g.waning and g.t >= (g.nextStill or 8) then
        g.nextStill = g.t + (L >= 8 and 40 or 60)
        if every(p, "read_still", 30000) then tell(p, pack and "IGUI_HA_SiegeStillPack" or "IGUI_HA_SiegeStill", who) end
    end
end

local function outlasted(p, g)
    local n = SIEGE_XP[g.kind] or 15
    if g.kind == "bear" and g.grizzly then n = 40 end
    giveXP(p, n, "ha_siege", 60)
    if level(p) >= 6 and every(p, "read_over", 20000) then
        tell(p, g.kind == "pack" and "IGUI_HA_SiegeOverPack" or "IGUI_HA_SiegeOver", whoOf(g.sp))
    end
    once("outlasted", "first siege outlasted (" .. g.sp .. ")")
end

local function startSiege(a, sp, def, s, p, kind)
    local g = { p = p, kind = kind, sp = sp, t = 0, len = siegeLength(kind, a, def, p), grizzly = isGrizzly(def),
                nextHowl = ZombRandFloat(4, 12) }
    s.siege, s.mode, s.held, s.siegeHp = g, "siege", nil, nil
    s.target, s.lastPress, s.follow, s.lastFollow, s.angle = nil, nil, nil, nil, nil
    -- the charge ended when the hunter got in: it pays now (the bear and the guard keep the mark, so their
    -- release comes only when the siege is over)
    if s.closest and s.closest <= (s.reach or 1) + 2.5 then survived(p) end
    s.closest = nil
    if kind == "bear" or kind == "guard" then
        hold(a, p, s)                   -- keep the mark from the charge (so no release, no flinch now)
    end
    if kind == "pack" then              -- the pack waits together
        for _, o in ipairs(animalsNear(a, 25, sameSpecies(sp))) do
            local os = S(o)
            if not young(o) and not os.siege then
                if os.prey then dropPrey(o, os) end
                os.siege, os.mode, os.angle, os.siegeHp = g, "siege", nil, nil
            end
        end
    end
    once("siege_" .. kind, "first siege (" .. sp .. ", " .. math.floor(g.len) .. " s)")
end

-- a charge (or the pack's following) that the hunter just escaped into a building or a vehicle
local function startSiegeIf(a, sp, def, s)
    local kind = def and SIEGE_OF[def.behaviour]
    if not kind or young(a) or not playersAttacked() then return false end
    if s.entering and now() < (s.until_ or 0) then return false end
    local p = nil
    if s.target and s.lastPress and now() - s.lastPress < 2500 then
        p = s.target
    elseif kind == "pack" and s.follow and s.lastFollow and now() - s.lastFollow < 2500 then
        p = s.follow
    end
    if not p or not alive(p) or hidden(p) or not sheltered(p) or dist(a, p) > 35 then return false end
    startSiege(a, sp, def, s, p, kind)
    return true
end

-- the doors and windows between outside and the hunter's own building, on the ground floor: whether a
-- door stands open, and the one to batter (nearest the hunter; ox, oy is the outside square in front of
-- it). Within 10 squares; a neighbour's house (row houses, a motel) does not count.
local function openings(p)
    local cell = getCell()
    local px, py = math.floor(p:getX()), math.floor(p:getY())
    local bld = nil
    pcall(function() bld = p:getCurrentSquare():getBuilding() end)
    local open, best, bestD = false, nil, 1e9
    for x = px - 10, px + 10 do
        for y = py - 10, py + 10 do
            local sq = cell:getGridSquare(x, y, 0)
            if sq then
                for _, obj in ipairs({ sq:getIsoDoor() or false, sq:getWindow() or false }) do
                    if obj then
                        local ok, err = pcall(function()
                            local other = obj:isNorth() and cell:getGridSquare(x, y - 1, 0) or cell:getGridSquare(x - 1, y, 0)
                            if not other or sq:isOutside() == other:isOutside() then return end
                            local out = sq:isOutside() and sq or other
                            local inn = sq:isOutside() and other or sq
                            if bld and inn:getBuilding() ~= bld then return end
                            local isWin = instanceof(obj, "IsoWindow")
                            if isWin then
                                if obj:isSmashed() or obj:isDestroyed() or obj:isInvincible() then return end
                            else
                                if obj:IsOpen() or obj:isDestroyed() then open = true; return end
                            end
                            local dx, dy = out:getX() - px, out:getY() - py
                            local dd = dx * dx + dy * dy
                            if dd < bestD then
                                bestD = dd
                                best = { obj = obj, window = isWin, ox = out:getX(), oy = out:getY() }
                            end
                        end)
                        if not ok then failed("openings", err) end
                    end
                end
            end
        end
    end
    return open, best
end

-- one blow at a door or window: noise that draws zombies, and the damage the game's own thump never does
local function bash(a, w, grizzly)
    local obj = w.obj
    pcall(function() a:faceThisObject(obj) end)
    local x, y, z = obj:getX(), obj:getY(), obj:getZ()
    sound(w.window and "ZombieThumpWindow" or "AnimalThumpGeneric", x, y, z)
    local ok, err = pcall(function()
        addSound(a, math.floor(x), math.floor(y), math.floor(z), grizzly and 40 or 30, grizzly and 40 or 30)
    end)
    if not ok then failed("addSound", err) end
    ok, err = pcall(function()
        if obj:isBarricaded() then return end             -- a barricade holds
        if w.window then
            w.hits = (w.hits or 0) + 1
            if w.hits >= (grizzly and 2 or 4) then obj:smashWindow(); w.done = true end
        else
            local h = obj:getHealth() - (grizzly and ZombRand(8, 13) or ZombRand(4, 7))
            if h <= 0 then obj:destroy(a); w.broke = true else obj:setHealth(h) end
        end
    end)
    if not ok then failed(w.window and "bash window" or "bash door", err); w.done = true end
end

-- the hunter in a car: the bear batters its windows (VehicleWindow.damage brings the smash, glass, alarm,
-- zombie noise and sync; a seated player is never attacked)
local function bashCar(a, s, g, car)
    local p = g.p
    if g.carWants == nil then g.carWants = g.grizzly or motivated(a, p) or ZombRand(100) < 35 end
    local cx, cy = car:getX(), car:getY()
    local dx, dy = a:getX() - cx, a:getY() - cy
    local d = math.max(0.1, math.sqrt(dx * dx + dy * dy))
    if not g.carWants then
        if not s.repath or now() > s.repath then
            s.repath = now() + 5000
            walkTo(a, cx + ZombRand(-4, 5), cy + ZombRand(-4, 5))
        end
        return
    end
    if d > 2.8 then
        if not s.repath or now() > s.repath then
            s.repath = now() + 3000
            walkTo(a, cx + dx / d * 2, cy + dy / d * 2)
        end
        return
    end
    if now() < (s.nextBash or 0) then return end
    s.nextBash = now() + ZombRandFloat(2500, 3500)
    pcall(function() a:faceThisObject(car) end)
    sound("AnimalThumpMetal", cx, cy, car:getZ())
    local ok, err = pcall(function()
        local list = {}
        for i = 0, car:getPartCount() - 1 do
            local w = car:getPartByIndex(i):getWindow()
            if w and w:isHittable() then list[#list + 1] = w end
        end
        if #list > 0 then
            list[ZombRand(#list) + 1]:damage(g.grizzly and ZombRand(35, 61) or ZombRand(20, 36))
            once("carwindow", "first bear battering a car window")
        end
    end)
    if not ok then failed("car window", err) end
end

local SIEGE = {}

function SIEGE.bear(a, sp, def, s, g)
    local p = g.p
    hold(a, p, s)
    local car = p:getVehicle()
    if car then bashCar(a, s, g, car); return end
    if not s.scanAt or now() > s.scanAt then
        s.scanAt = now() + 15000
        s.open, s.way = openings(p)
        s.wants = g.grizzly or motivated(a, p)
    end
    -- in through an open (or broken) ground-floor door; with the hunter upstairs it waits below
    if s.way and s.way.broke then g.doorDown = true end
    if (s.open or g.doorDown) and p:getZ() < 1 then
        g.over = "in"
        s.siege, s.held, s.open, s.way = nil, nil, nil, nil
        s.mode, s.until_, s.entering, s.bluff, s.target = "charge", now() + 12000, true, nil, p
        once("bearin", "first bear coming in through a door")
        return
    end
    local w = s.way
    if w and (w.done or w.broke) then s.way, s.scanAt = nil, nil; return end
    if not w or not s.wants then          -- sniffs about the house
        if not s.repath or now() > s.repath then
            s.repath = now() + 5000
            walkTo(a, p:getX() + ZombRand(-4, 5), p:getY() + ZombRand(-4, 5))
        end
        return
    end
    local dx, dy = a:getX() - (w.ox + 0.5), a:getY() - (w.oy + 0.5)
    if dx * dx + dy * dy > 1.8 * 1.8 then
        if not s.repath or now() > s.repath then
            s.repath = now() + 4000
            walkTo(a, w.ox, w.oy)
        end
        return
    end
    if now() < (s.nextBash or 0) then return end
    s.nextBash = now() + ZombRandFloat(2500, 3500)
    bash(a, w, g.grizzly)
    once("bash", "first bear battering a " .. (w.window and "window" or "door"))
end

function SIEGE.pack(a, sp, def, s, g)
    local p = g.p
    if not s.repath or now() > s.repath then
        s.repath = now() + 6000
        s.angle = (s.angle or math.atan2(a:getY() - p:getY(), a:getX() - p:getX())) + 0.6
        local r = 11 + ZombRand(0, 4)
        walkTo(a, p:getX() + math.cos(s.angle) * r, p:getY() + math.sin(s.angle) * r)
    end
    if g.t >= g.nextHowl then
        g.nextHowl = g.t + ZombRandFloat(20, 40)
        sound("HuntingWolfHowl", a:getX(), a:getY(), a:getZ())
    end
end

function SIEGE.coyote(a, sp, def, s, g)
    local p = g.p
    if not s.repath or now() > s.repath then
        s.repath = now() + 5000
        local steps = math.max(4, g.len / 5)           -- one full circle in the time it waits
        s.angle = (s.angle or math.atan2(a:getY() - p:getY(), a:getX() - p:getX())) + 6.2832 / steps
        walkTo(a, p:getX() + math.cos(s.angle) * 10, p:getY() + math.sin(s.angle) * 10)
    end
end

function SIEGE.guard(a, sp, def, s, g)
    hold(a, g.p, s)
    if not s.face or now() > s.face then
        s.face = now() + 3000
        pcall(function() a:faceThisObject(g.p) end)
    end
end

local function siegeStep(a, sp, def, s, dt)
    local g = s.siege
    local p = g.p
    -- another member ended it, or it ended for this animal last update
    if g.over then
        s.siege, s.held = nil, nil
        if g.over == "gaveup" or g.over == "scared" then
            leave(a, p, s, 45)
            s.until_, s.cool = now() + 240000, now() + 600000
        elseif g.over == "out" and (g.kind == "bear" or g.kind == "guard") then
            s.mode, s.until_ = "charge", now() + 8000
        else
            s.mode = nil
            release(a, s)
        end
        return
    end
    if not alive(p) or hidden(p) or dist(a, p) > 70 then
        g.over = "lost"
        s.siege, s.held, s.mode = nil, nil, nil
        release(a, s)
        return
    end
    -- stepped out too soon: the bear and the guard come again, the dogs go back to what they were doing
    if not sheltered(p) then
        g.over = "out"
        s.siege, s.held = nil, nil
        if g.kind == "bear" or g.kind == "guard" then
            s.mode, s.until_, s.bluff = "charge", now() + 8000, nil
        else
            s.mode = nil
        end
        return
    end
    -- a shot from inside scares it off (the grizzly only two times in five); the shot brings zombies itself
    local hp = 1
    pcall(function() hp = a:getHealth() end)
    if s.siegeHp and hp < s.siegeHp - 0.005 and (not g.grizzly or ZombRand(100) < 40) then
        pcall(function() a:setAttackedBy(nil) end)
        if g.kind ~= "pack" then g.over = "scared" end
        s.siegeHp = nil
        leave(a, p, s, 50)
        s.until_, s.cool = now() + 240000, now() + 600000
        once("scared", "first besieger shot off (" .. sp .. ")")
        return
    end
    s.siegeHp = hp
    if g.tick ~= tickNo then
        g.tick = tickNo
        g.t = g.t + dt
        reads(g)
    end
    if g.t >= g.len then
        g.over = "gaveup"
        outlasted(p, g)
        s.siege, s.held, s.siegeHp = nil, nil, nil
        leave(a, p, s, 45)
        s.until_, s.cool = now() + 240000, now() + 600000
        return
    end
    local fn = SIEGE[g.kind]
    if fn then fn(a, sp, def, s, g) end
end

-- ---------------------------------------------------------------------------- backing away from a bear
-- A bear that has seen you (s.seen: you walked up, not sneaking) within 10 squares: move at least 3 squares
-- off without running or sprinting, until 16 away, or until it walks off with you 12 away. Runs before the
-- leave skip, so a bear walking off still counts.
local function trackBackoff(a, s)
    if young(a) then return end
    if s.mode == "charge" or s.siege or s.eng then s.back = nil; return end
    local b = s.back
    if not b then
        local p = s.seen
        if p and not s.backPaid and alive(p) and usable(p) then
            local d = dist(a, p)
            if d < 10 then s.back = { p = p, d0 = d, x = p:getX(), y = p:getY(), t = now() } end
        end
        return
    end
    local p = b.p
    if not alive(p) or not usable(p) then s.back = nil; return end
    local ran = false
    pcall(function() ran = p:isRunning() or p:isSprinting() end)
    if ran then b.bad = true end
    local d = dist(a, p)
    if d >= 16 or (s.mode == "leave" and d >= 12) then
        local mx, my = p:getX() - b.x, p:getY() - b.y
        if not b.bad and mx * mx + my * my >= 9 and d > b.d0 and now() - b.t > 3000 then
            s.backPaid = true
            if every(p, "backoff", 60000) and giveXP(p, 20, "ha_backoff", 40) > 0 then tell(p, "IGUI_HA_BackedOff") end
            once("backoff", "first hunter backing away from a bear")
        end
        s.back = nil
    end
end

-- ---------------------------------------------------------------------------- the mountain lion comes back
local function nearestCougar(p, r)
    local best, bd = nil, r
    pcall(function()
        local list = getCell():getAnimals()
        for i = 0, list:size() - 1 do
            local o = list:get(i)
            if not o:isDead() and not HA.onHook(o) and speciesOf(o) == "cougar" and not young(o) then
                local d = dist(o, p)
                if d < bd then best, bd = o, d end
            end
        end
    end)
    return best
end

-- one grown mountain lion 30 to 40 squares behind the hunter, on open dry ground away from houses and the
-- places HA_Spawns keeps animals out of (Spawns.zoneInfo, read only)
local function spawnCougar(p)
    if HA.spawnAllowed and not HA.spawnAllowed("cougar") then return nil end   -- switched off in the sandbox
    local made = HA.added and HA.added["cougar"]
    local typ = made and (made.male or made.female)
    local def = typ and AnimalDefinitions.getDef(typ)
    if not def or def:getBreeds():size() == 0 then return nil end
    local breed = def:getBreeds():get(0)
    local fx, fy = 0, 1
    pcall(function() local v = p:getForwardDirection(); fx, fy = v:getX(), v:getY() end)
    local cell = getCell()
    for _ = 1, 20 do
        local ang = math.atan2(-fy, -fx) + ZombRandFloat(-1.2, 1.2)
        local r = ZombRandFloat(30, 40)
        local x, y = math.floor(p:getX() + math.cos(ang) * r), math.floor(p:getY() + math.sin(ang) * r)
        local sq = cell:getGridSquare(x, y, 0)
        local ok = false
        pcall(function() ok = sq ~= nil and sq:isOutside() and not sq:isWaterSquare() and sq:isFree(false) and sq:getBuilding() == nil end)
        if ok and HA.Spawns and HA.Spawns.zoneInfo then
            pcall(function() if HA.Spawns.zoneInfo(x, y).blocked then ok = false end end)
        end
        if ok then
            local c = nil
            local added, err = pcall(function()
                if not HA.typeHasModel(typ) then return end
                c = addAnimal(cell, x, y, 0, typ, breed)
                if c then
                    pcall(function() c:setWild(true) end)
                    c:addToWorld()
                end
            end)
            if not added then failed("spawn cougar", err) end
            if c then return c end
        end
    end
    return nil
end

local function cougarReturns()
    if not (Hunting and Hunting.data and Hunting.gameMinutes) or not playersAttacked() then return end
    local gm = Hunting.gameMinutes()
    for _, p in ipairs(players()) do
        local ok, err = pcall(function()
            local d = Hunting.data(p)
            local at = d and d.ha_cougarReturn
            if type(at) ~= "number" then return end
            if gm > (tonumber(d.ha_cougarTill) or at + 300) then
                d.ha_cougarReturn, d.ha_cougarTill = nil, nil
                return
            end
            if gm < at or not dusk() or not usable(p) or sheltered(p) then return end
            local c = nearestCougar(p, 80) or spawnCougar(p)
            if not c then return end
            local cs = S(c)
            if cs.mode == "leave" then cs.mode, cs.until_ = nil, 0 end
            cs.focus = p
            d.ha_cougarReturn, d.ha_cougarTill = nil, nil
            once("lionback", "first mountain lion back for a hunter it lost")
        end)
        if not ok then failed("cougar returns", err) end
    end
end

-- ---------------------------------------------------------------------------- the loop
local function step(a, sp, def, s, dt)
    if s.siege then siegeStep(a, sp, def, s, dt); return end
    if startSiegeIf(a, sp, def, s) then return end
    if def and def.behaviour == "bear" then trackBackoff(a, s) end
    if retaliate(a, sp, s) then return end
    if s.prey and chase(a, sp, s) then return end
    if s.mode == "leave" and now() < (s.until_ or 0) then return end
    local fn = def and R[def.behaviour]
    if fn then fn(a, sp, def, s) end
end

local lastUpdate, lastReturns = nil, 0

function B.update()
    local t = now()
    -- the step a siege clock moves: real time between updates, capped, so a pause (no OnTick) adds nothing
    local dt = lastUpdate and math.max(0, math.min(1.0, (t - lastUpdate) / 1000)) or 0.5
    lastUpdate = t
    tickNo = tickNo + 1
    if t - lastReturns > 5000 then
        lastReturns = t
        cougarReturns()
    end
    local list = nil
    pcall(function() list = getCell():getAnimals() end)
    if not list then return end
    local seen = {}
    for i = 0, list:size() - 1 do
        local a = list:get(i)
        local sp = HA.speciesOfType(a:getAnimalType())
        -- a carcass on a butcher hook is a live animal to the game: leave it be (HA.onHook)
        if sp and not a:isDead() and not HA.onHook(a) then
            seen[a] = true
            local def = HA.catalog and HA.catalog[sp]
            local s = S(a)
            s.reach = HA.FIGHT and HA.FIGHT[sp] and HA.FIGHT[sp][4] or 1
            s.pressed = false
            touched = false
            local ok, err = pcall(step, a, sp, def, s, dt)
            if not ok then once("err_" .. sp, "error for " .. sp .. ": " .. tostring(err)) end
            local moved = touched
            if moved then s.claimUntil = now() + 10000; s.roamWalking = false end
            -- a charge nobody pressed this update is over (halt + release, so no stray swing)
            if s.eng and not s.pressed then release(a, s); s.held = nil end
            -- nothing here moved it: it may roam (HA_Activity.lua)
            if not moved then
                local ok2, err2 = pcall(roam, a, sp, def, s)
                if not ok2 then once("roamerr_" .. sp, "roaming failed for " .. sp .. ": " .. tostring(err2)) end
            end
        end
    end
    for a, s in pairs(state) do
        if not seen[a] then
            if s.prey then letGo(s.prey) end
            state[a] = nil
        end
    end
    for prey, at in pairs(held) do
        if t - at > 60000 then held[prey] = nil end
    end
end

-- debug: what this file thinks of an animal
function B.describe(a)
    local s = state[a]
    if not s then return "no state" end
    local parts = { "mode " .. tostring(s.mode) }
    if s.siege then
        local g = s.siege
        parts[#parts + 1] = ("siege %s %d/%d s"):format(g.kind, math.floor(g.t), math.floor(g.len))
        if g.p and g.p:getVehicle() then parts[#parts + 1] = "hunter in a car" end
        if s.way then parts[#parts + 1] = "at a " .. (s.way.window and "window" or "door") end
    end
    if s.entering then parts[#parts + 1] = "coming in" end
    if s.focus then parts[#parts + 1] = "back for a hunter it lost" end
    if s.back then parts[#parts + 1] = "a hunter backing away" end
    if s.eng then parts[#parts + 1] = "charging a player" end
    if s.prey then
        local t = "?"
        pcall(function() t = tostring(s.prey:getAnimalType()) end)
        parts[#parts + 1] = "chasing " .. t
    end
    if s.roamWalking and s.roamLeg then
        parts[#parts + 1] = ("roaming to %d,%d%s"):format(math.floor(s.roamLeg.tx), math.floor(s.roamLeg.ty),
            s.roamLeg.by ~= a and " with its group" or "")
    elseif s.roamNext then
        parts[#parts + 1] = ("next roaming leg in %d s"):format(math.max(0, math.floor((s.roamNext - now()) / 1000)))
    end
    return table.concat(parts, ", ")
end

local last = 0
local function onTick()
    local t = now()
    if t - last < 500 then return end
    last = t
    B.update()
end

if Events then
    Events.OnTick.Add(onTick)
end
