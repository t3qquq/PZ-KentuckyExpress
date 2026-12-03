--***********************************************************************
-- Railroader / RR_Wreck  -- what is left of a car a locomotive hit, and where it lands.
--
-- PURE LUA, NO ENGINE DEPENDENCIES -- unit-tested in a bare interpreter
-- (tests/run_tests.lua). One adapter reads it today: RR_ServerCollision, on a
-- dedicated server or a co-op host.
--
-- WHY THIS EXISTS AT ALL, and it is the second place the two modes deliberately
-- disagree (docs/MULTIPLAYER_ORIGIN.md §9, owner 2026-08-11 and 2026-08-14).
-- Singleplayer crumples the car and throws it off the rails. A server cannot: their
-- spike and ours both measured a server-side setX/setY on a BaseVehicle succeeding
-- and being overwritten by the vehicle sim inside a tick, because applyImpulseGeneric
-- lands on a SLEEPING Bullet body. Neither obvious answer is acceptable -- phasing
-- through is the exact defect Task 1.N exists to fix, and a plain hard stop hands
-- anybody a way to close the railway by parking a car across it, a griefing vector
-- singleplayer cannot have. So on a server the car is DESTROYED, which is closer to
-- singleplayer than either: it is wrecked there too, and only the flight is lost.
--
-- Removal is not a position write. It is a discrete lifecycle event the server owns,
-- BaseVehicle.permanentlyRemove(), and it was measured on a real 42.20.2 dedicated
-- server with a client attached before any of this was written (MP_TESTBED.md §3):
-- it sticks at 60 and at 600 ticks, replicates by itself, leaves nothing on the
-- square, and survives /save + a restart. Two things that had been guesses came back
-- as measurements, and both are why this file has the shape it does: the CONTENTS of
-- every container die with the car unless they are spilled first, and a player at the
-- wheel is put out ALIVE.
--
-- THE THRESHOLD IS Body.CRUSH.V_KILL (4.0 m/s, 14.4 km/h) and it is a reused constant
-- rather than a new one, so the rule states itself: *if she would kill a person, she
-- destroys a car.* Below it, the hard stop the server already did.
--
-- THE GAP THIS LEAVES IS KNOWN AND ACCEPTED (owner, 2026-08-15). Singleplayer wrecks
-- and throws at ANY speed; multiplayer destroys from V_KILL up and hard-stops below.
-- At a crawl the modes therefore do different things to the player and not merely to
-- his eyes -- one clears the crossing, the other closes the line until somebody moves
-- the car. Of the three ways out (removal at any speed / a hard stop in solo too /
-- accept and say so) the owner took the third, so notebook page 7 says which mode is
-- which. Do not "harmonise" it: giving multiplayer removal at any speed throws away
-- the threshold that makes the rule legible, and giving singleplayer a hard stop
-- deletes shipped, in-game-verified behaviour to buy tidiness in a document.
--***********************************************************************

local Wreck = {}

--------------------------------------------------------------------------
-- THE DEBRIS TABLE IS VANILLA'S OWN, item for item and chance for chance:
-- ISRemoveBurntVehicle:complete() (media/lua/shared/Vehicles/TimedActions/), the
-- action the mechanics panel runs when a survivor cuts up a burnt-out car. Reusing
-- it needs no new items, it is already what a written-off car leaves in this game,
-- and it means the wreck can be picked over instead of merely deleted.
--
-- IT IS THE WHOLE TABLE. The list this was specified from named ten items, which is
-- the tail of vanilla's alphabetical block; there are twenty-one, and EngineParts is
-- already one of them -- so the "engine parts are the one honest addition beyond it"
-- the plan allowed for is not an addition and is not made. Nothing is added here at
-- all: an item vanilla does not drop off a car is an item this mod invented from a
-- collision.
--
-- THE YIELD IS VANILLA'S TOO, AND IT DID NOT USED TO BE. Vanilla's loop runs
-- `max(5, MetalWelding level)` passes over the whole table (ISRemoveBurntVehicle:63),
-- two rolls per item per pass, subtracting the skill from every chance. This ran the
-- block exactly ONCE and no skill term, on the argument that nobody is dismantling
-- anything here -- 110 t of locomotive did it in one tick, no tool, no time, no one
-- to credit -- so a wrecked car should be something you can pick a piece out of and
-- not a scrapyard. Expected yield 2.52 items per car against vanilla's 12.6.
--
-- SEVEN CARS WENT UNDER HER IN THE SECOND MP EVENING (2026-08-23) AND THE ARGUMENT
-- LOST. Measured: 6, 0, 2, 4, 1, 5, 4 -- mean 3.14, i.e. the model was right and the
-- NUMBER was wrong for what it has to do on screen. Two and a half pieces strewn over
-- SPREAD (6 tiles) is not a debris field, it is three items an unusual distance
-- apart; and one car in seven left literally NOTHING, which from the cab is
-- indistinguishable from the feature not existing at all. Owner's call, same evening:
-- increase it, substantially.
--
-- So PASSES is now vanilla's own count at skill 0 -- five -- which makes the whole
-- mechanic vanilla's, yield included, instead of vanilla's table with our arithmetic
-- on top. Expected 12.6 items per car. The skill term is still NOT copied and must
-- not be: MetalWelding is paid for cutting a wreck up with a torch, and nobody here
-- is cutting anything. NO FLOOR IS ADDED for the zero case either -- at five passes
-- P(nothing) is 210 failed rolls, i.e. it stops happening on its own, and a floor
-- would be a mechanism standing in for a number.
--------------------------------------------------------------------------
Wreck.DEBRIS = {
    { type = "AluminumScrap",  chance = 12 },
    { type = "CopperScrap",    chance = 12 },
    { type = "ElectricWire",   chance = 25 },
    { type = "EngineParts",    chance = 25 },
    { type = "IronBand",       chance = 25 },
    { type = "IronBandSmall",  chance = 15 },
    { type = "IronScrap",      chance = 12 },
    { type = "MetalBar",       chance = 15 },
    { type = "MetalPipe",      chance = 15 },
    { type = "NutsBolts",      chance = 25 },
    { type = "ScrapMetal",     chance = 12 },
    { type = "Screws",         chance = 25 },
    { type = "SheetMetal",     chance = 25 },
    { type = "SmallSheetMetal", chance = 15 },
    { type = "SteelBar",       chance = 25 },
    { type = "SteelBarHalf",   chance = 15 },
    { type = "SteelBarQuarter", chance = 12 },
    { type = "SteelBlock",     chance = 25 },
    { type = "SteelChunk",     chance = 15 },
    { type = "SteelPiece",     chance = 12 },
    { type = "Wire",           chance = 25 },
}

-- Two rolls per item, as vanilla's block does. Kept as a constant rather than written
-- into the loop so the yield above can be re-derived from the file.
Wreck.ROLLS_PER_ITEM = 2

-- ...and how many times the whole table is walked. Vanilla: `max(5, MetalWelding)`,
-- so this is its value at skill 0. Live knob: expected yield is
-- PASSES * ROLLS_PER_ITEM * sum(1/chance) = PASSES * 2.52.
Wreck.PASSES = 5

-- How far along the track the wreckage is strewn, in tiles. The spike put all eleven
-- items on the single square the car stood on -- which, under a locomotive, is a heap
-- in one tile. Six tiles is about a car length either side of the impact: legible as
-- a debris field, and short enough that a player who saw the hit does not have to
-- search for what came out of it.
Wreck.SPREAD = 6

-- Half a tile to one side or the other, alternating, so two pieces landing at the
-- same point along the track do not stack on one square.
Wreck.LATERAL = 0.5

--------------------------------------------------------------------------
-- destroys(speed, vKill) -> true when the car is removed rather than merely hit.
-- `speed` is the closing speed the collision was resolved at (m/s), `vKill` the
-- threshold -- passed in, not read from RR_Body, because this file may not depend on
-- another module and because a test must be able to state it.
--------------------------------------------------------------------------
function Wreck.destroys(speed, vKill)
    return math.abs(tonumber(speed) or 0) >= (tonumber(vKill) or 4.0)
end

--------------------------------------------------------------------------
-- rollDebris(randInt) -> a list of item TYPE strings (bare types, no "Base." prefix:
-- that is the form ISRemoveBurntVehicle passes to AddWorldInventoryItem).
--
-- `randInt(n)` must return an integer in [0, n-1] -- ZombRand's contract. Injected so
-- the tests are deterministic: pass a function returning 0 and every roll hits, so
-- the assertion is over the TABLE rather than over the dice.
--------------------------------------------------------------------------
function Wreck.rollDebris(randInt)
    local out = {}
    if type(randInt) ~= "function" then return out end
    for _ = 1, math.max(1, math.floor(Wreck.PASSES or 1)) do
        for _, d in ipairs(Wreck.DEBRIS) do
            for _ = 1, Wreck.ROLLS_PER_ITEM do
                if (randInt(d.chance) or 1) == 0 then out[#out + 1] = d.type end
            end
        end
    end
    return out
end

--------------------------------------------------------------------------
-- scatter(i, n, fx, fy, spread) -> dx, dy   (tiles, relative to the impact point)
--
-- Lays item `i` of `n` along the locomotive's forward axis (fx, fy), centred on the
-- impact, with an alternating half-tile step to the side. Pure geometry: the caller
-- floors (impactX + dx, impactY + dy) to a square and passes the fractional part as
-- the in-square offset AddWorldInventoryItem wants.
--
-- n <= 1 puts the single item on the impact point itself. The degenerate case still
-- has to be right even though PASSES = 5 has made it rare: it is what a caller passing
-- a hand-built one-item list gets, and it was the commonest outcome back when the
-- table was walked once.
--------------------------------------------------------------------------
function Wreck.scatter(i, n, fx, fy, spread)
    local count = math.max(1, math.floor(tonumber(n) or 1))
    local idx   = math.max(1, math.min(count, math.floor(tonumber(i) or 1)))
    local sp    = tonumber(spread) or Wreck.SPREAD
    local ax, ay = tonumber(fx) or 0, tonumber(fy) or -1
    local mag = math.sqrt(ax * ax + ay * ay)
    if mag < 1e-9 then ax, ay, mag = 0, -1, 1 end
    ax, ay = ax / mag, ay / mag
    local t = (count <= 1) and 0 or ((idx - 1) / (count - 1) - 0.5)
    local along = t * sp
    local lat   = ((idx % 2) == 0 and 1 or -1) * Wreck.LATERAL
    -- right-hand normal of (ax, ay)
    local rx, ry = -ay, ax
    return ax * along + rx * lat, ay * along + ry * lat
end

-- How far to one side she ends up, and how far the frozen heading is yawed toward that
-- side. Singleplayer keeps its own live knobs (RR.TrainEntity.DERAIL_OFFSET /
-- DERAIL_YAW_DEG) and passes them in; these are what the SERVER uses, and they are the
-- same numbers -- a unit test fails if the two drift apart.
Wreck.DERAIL_OFFSET  = 1.5     -- tiles, right of travel
Wreck.DERAIL_YAW_DEG = 22      -- degrees, nose kicked the way the body went

--------------------------------------------------------------------------
-- THE LOCOMOTIVE'S OWN WRECK POSE -- where she comes to rest once she is off the rails.
--
-- IT LIVES HERE, IN shared/, BECAUSE THE SERVER HAD NO IDEA HOW TO DO IT (owner, in game
-- on the testbed, 2026-08-19: *"I hit the railcars and the HUD said DERAILED, but the
-- locomotive just stopped on the rails instead of turning as it should"*).
--
-- Singleplayer has done this since Task 1.N step 6, inside RR_TrainEntity.derail: freeze
-- at the pose she had, shove her a little to one side, and yaw the frozen heading toward
-- the side she went, so the wreck sits at an ANGLE. A pure lateral slide reads as "still
-- on the line"; the yaw is what makes it read as a derailment. Multiplayer set the FLAG
-- and stopped there -- the server has no RR_TrainEntity, this arithmetic existed nowhere
-- it could reach, and the server tick skips posing a derailed record altogether, so the
-- animal simply stayed where it last was: on the rails, square to them, with DERAILED
-- written under the panel.
--
-- Pure by rule 3, which is what lets the server have it: two multiplies and a rotation.
-- The RANDOM SPREAD IS A PARAMETER rather than a call -- `rnd01` is anything returning
-- 0..1, and nil means no spread at all, which is what the tests use so the number they
-- assert is exact. (Wreck.rollDebris already takes its randomness the same way.)
--------------------------------------------------------------------------
--------------------------------------------------------------------------
-- impactSign(dirX, dirY, towardX, towardY) -> +1 | -1
--
-- WHICH END OF A UNIT TOOK THE BLOW (owner, in game 2026-09-19: *"the truck on the side of the
-- impact should be the one thrown sideways -- it was always the far one that stayed by the rails
-- and the one the locomotive couples to that went out"*). `dir` is the unit's pose heading (the
-- route frame); `toward` is a world vector pointing from the unit TO where the blow came from.
-- +1: the +dir end took it; -1: the -dir end. Perpendicular or unknown reads +1, which is the
-- pose every wreck took before this rule existed.
--   * a train that STRIKES (the unit that hit, the cascade behind it, a unit that runs off an
--     open rail end): toward = the direction of travel -- every unit's FRONT end takes the buff;
--   * a cut that IS STRUCK: toward = against the striking train's travel -- the end facing it.
--------------------------------------------------------------------------
function Wreck.impactSign(dirX, dirY, towardX, towardY)
    local d = (tonumber(dirX) or 0) * (tonumber(towardX) or 0) + (tonumber(dirY) or 0) * (tonumber(towardY) or 0)
    if d < 0 then return -1 end
    return 1
end

-- derailPose(pose, offTiles, yawDeg, rnd01, impactSign): `impactSign` (Wreck.impactSign; nil =
-- +1, the old pose exactly) says which END went out. The body slides `offTiles` to its side and
-- is yawed about its centre so that the end that TOOK THE IMPACT is the one kicked away from the
-- track while the other end stays near the rails -- the yaw is simply mirrored for a -1.
function Wreck.derailPose(pose, offTiles, yawDeg, rnd01, impactSign)
    if not pose then return nil end
    local off = tonumber(offTiles) or 0
    local fx, fy = tonumber(pose.dirX) or 0, tonumber(pose.dirY) or 0

    -- Right of travel. A zero heading has no side to fall off, so pick one rather than
    -- divide by zero: a wreck with no displacement at all is the bug being fixed.
    local rx, ry = -fy, fx
    local rl = math.sqrt(rx * rx + ry * ry)
    if rl > 1e-6 then rx, ry = rx / rl, ry / rl else rx, ry = 1, 0 end

    local out = { x = (pose.x or 0) + rx * off,
                  y = (pose.y or 0) + ry * off,
                  z = pose.z or 0,
                  dirX = fx, dirY = fy }

    -- Yaw toward the side she slid: +yaw rotates the tangent toward (rx, ry), so the nose
    -- kicks the way the body went. The spread matches singleplayer's ZombRandFloat(0.6,
    -- 1.15) when a 0..1 source is handed in.
    local yaw = math.rad(tonumber(yawDeg) or 0)
    if impactSign == -1 then yaw = -yaw end      -- the OTHER end goes out (see impactSign)
    if rnd01 then yaw = yaw * (0.6 + 0.55 * math.min(1, math.max(0, tonumber(rnd01) or 0))) end
    if yaw ~= 0 then
        local c, s = math.cos(yaw), math.sin(yaw)
        out.dirX = fx * c - fy * s
        out.dirY = fx * s + fy * c
    end
    return out
end

--------------------------------------------------------------------------
-- A CAR'S DERAILMENT, AND THE CASCADE (Task 3.B-2 part 1; owner decision 2026-09-16,
-- taken before the code: *"у вагона должен быть condition -- при ударе в зависимости от
-- силы удара с шансом сходит вагон, либо вагон + следующий вагон (вагоны) и локомотив,
-- каскадом с пробросом кубика и уменьшением шанса схода следующей единицы"*).
--
-- THE LEADING UNIT IS DETERMINISTIC, WHICHEVER IT IS (owner, 2026-09-16, second decision
-- the same evening: *"дадим вагону 100 % при скорости выше 8 м/с, но следующие вагоны уже
-- с убывающими шансами, зависящими от скорости"*). When SHE strikes, her rule is
-- Obstacle.shouldDerailImpact -- HARD-only, at/above V_DERAIL_IMPACT (Task 1.N step 6,
-- owner decision A) -- and the caller hands that answer in as `leadDerails`. A CAR that
-- strikes obeys the SAME threshold (CAR_V0 = V_DERAIL_IMPACT; a suite test holds the two
-- equal): at or above it the leading car ALWAYS comes off, below it never. The first
-- version rolled the leading car on a ramp starting at 25 % there; the owner saw a
-- 13.7 m/s strike stop the train with nothing off and asked for certainty at the head of
-- the strike. What ROLLS is everything behind it: once the leading unit is off, the strike
-- walks DOWN the train, each next unit at a chance that grows with the impact speed
-- (carDerailChance's ramp, CAR_P0 at CAR_V0 to CAR_P1 at CAR_V1) and shrinks by DECAY per
-- unit of distance from the strike, and the first miss ends it. The locomotive reached by a
-- cascade is rolled like any other unit -- she is being hit by her own train, not by the
-- railcar.
--
-- CONDITION IS A CONSUMER, NOT DECORATION. A unit's `condition` (1.0 new, debited by every
-- strike it makes -- RR_Cars.debit) scales its own roll: chance x (1 + COND_FAC x (1 - cond)),
-- so a worn car at condition 0 comes off (1 + COND_FAC) times as readily. Without a reader
-- the field would be exactly the kind of write this project keeps finding its next defect
-- in (`lc` in (R), `rrDirX/Y` in (T), `_sV` in (AZ)).
--
-- PURE: `rnd` is any function returning [0, 1), so the tests hand in a fixed sequence and
-- assert an exact chain; the adapter hands in ZombRandFloat. Allocates one small table per
-- call, which is once per HARD strike and never per tick.
--------------------------------------------------------------------------
Wreck.CASCADE = {
    CAR_V0   = 8.0,        -- m/s: the striking car comes off at/above this, never below (= V_DERAIL_IMPACT)
    CAR_P0   = 0.25,       -- a FOLLOWER's chance at CAR_V0, before DECAY (the ramp's foot)
    CAR_V1   = 80 / 3.6,   -- m/s: a follower's ramp reaches CAR_P1 here (the loco's own lattice top)
    CAR_P1   = 1.0,
    COND_FAC = 1.0,        -- a unit at condition 0 rolls at (1 + COND_FAC) x the fresh chance
    DECAY    = 0.5,        -- each unit further down the train rolls at the previous chance x this
}

--------------------------------------------------------------------------
-- spreadDamage(n, lead, dmg, [decay]) -> { [i] = damage } for a train of n units struck at
-- unit `lead` (Task 3.B-2 step 3f-2; owner, 2026-09-19, after the 3f pass: "with cars leading a
-- hard strike damaged only the car that struck, not the ones behind it or the locomotive").
--
-- A blow runs through the couplers and the draft gear of the whole train and each unit takes
-- markedly less than the one before it: unit k away from the striker takes dmg * decay^k, in
-- BOTH directions of the list (a car at her nose that strikes passes the blow back through her
-- to the cars behind her). decay = DAMAGE_DECAY, the cascade's own 0.5 (owner's choice, "x0.5").
-- A share under DAMAGE_MIN is dropped -- a hundredth of a percent is noise, and a long train
-- would otherwise write every car's save on every fence.
--------------------------------------------------------------------------
Wreck.DAMAGE_DECAY = 0.5
Wreck.DAMAGE_MIN   = 0.0005

function Wreck.spreadDamage(n, lead, dmg, decay)
    local out = {}
    n = math.floor(tonumber(n) or 0)
    lead = math.floor(tonumber(lead) or 1)
    dmg = tonumber(dmg) or 0
    decay = tonumber(decay) or Wreck.DAMAGE_DECAY
    if n < 1 or dmg <= 0 or lead < 1 or lead > n then return out end
    for i = 1, n do
        local d = dmg * decay ^ math.abs(i - lead)
        if i == lead or d >= Wreck.DAMAGE_MIN then out[i] = d end
    end
    return out
end

function Wreck.carDerailChance(absV, condition)
    local C = Wreck.CASCADE
    local v = tonumber(absV) or 0
    local p
    if v < C.CAR_V0 then
        p = 0
    elseif v >= C.CAR_V1 then
        p = C.CAR_P1
    else
        p = C.CAR_P0 + (C.CAR_P1 - C.CAR_P0) * (v - C.CAR_V0) / (C.CAR_V1 - C.CAR_V0)
    end
    local cond = tonumber(condition)
    if cond == nil then cond = 1 end
    if cond < 0 then cond = 0 elseif cond > 1 then cond = 1 end
    p = p * (1 + (C.COND_FAC or 0) * (1 - cond))
    if p > 1 then p = 1 end
    if p < 0 then p = 0 end
    return p
end

--------------------------------------------------------------------------
-- cascade(units, lead, absV, rnd, leadDerails) -> derailed, count
--   units       the consist (unit i may carry .condition; nil reads as 1.0)
--   lead        index of the unit that struck (1 = the head, #units = the last car)
--   absV        speed at impact, m/s
--   rnd         function() -> [0, 1)
--   leadDerails nil  => the lead is a CAR: off at/above CAR_V0, never below (deterministic)
--               bool => the lead's fate is DECIDED (the locomotive's deterministic rule)
-- `derailed[i] == true` for every unit that comes off, in the order the strike walked.
--------------------------------------------------------------------------
local function condOf(units, i)
    local u = units[i]
    local c = u and tonumber(u.condition)
    if c == nil then c = 1 end
    return c
end

function Wreck.cascade(units, lead, absV, rnd, leadDerails)
    local out, count = {}, 0
    local n = units and #units or 0
    if n < 1 or not lead or lead < 1 or lead > n then return out, 0 end
    local C = Wreck.CASCADE
    local first
    if leadDerails == nil then
        -- the leading car's own frame lowers its threshold exactly as hers does (D9), so "a
        -- car that strikes comes off at her threshold" (3.B-2) stays true for a worn car too
        local v0 = C.CAR_V0
        local Cnd = RR and RR.Condition
        if Cnd and Cnd.derailThreshold then v0 = Cnd.derailThreshold(C.CAR_V0, condOf(units, lead)) end
        first = (tonumber(absV) or 0) >= v0
    else
        first = leadDerails and true or false
    end
    if not first then return out, 0 end
    out[lead] = true
    count = 1
    local step = (lead == 1) and 1 or -1
    local base = Wreck.carDerailChance(absV, 1)      -- the fresh ramp; condition per unit below
    local k = 1
    local i = lead + step
    while i >= 1 and i <= n do
        local p = base * ((C.DECAY or 0) ^ k) * (1 + (C.COND_FAC or 0) * (1 - condOf(units, i)))
        if p > 1 then p = 1 end
        if rnd() < p then
            out[i] = true
            count = count + 1
        else
            break
        end
        k = k + 1
        i = i + step
    end
    return out, count
end

RR = RR or {}
RR.Wreck = Wreck

return Wreck
