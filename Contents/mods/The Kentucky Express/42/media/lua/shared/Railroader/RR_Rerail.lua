--***********************************************************************
-- Railroader / RR_Rerail  -- putting a derailed locomotive back on the rails.
--
-- PURE LUA, NO ENGINE DEPENDENCIES -- unit-tested in a bare interpreter
-- (tests/run_tests.lua). Two adapters ask this file the same questions and get the
-- same answers: the client (RR_RerailActions / RR_RerailMenu) and the server
-- (RR_ServerTrain.service, op = "rerail").
--
-- THAT SPLIT IS THE WHOLE POINT OF THE MODULE, and RR_Repair's header records what
-- it costs to get wrong: the one defect that mechanic shipped with was the two ends
-- disagreeing about what a wrench is -- the option was offered, the bar ran for five
-- minutes, and the refusal arrived at the end of it. A rule with two copies has two
-- values. This is the fifth use of the shape in this project (RR_Calib,
-- RR_Wreck.derailPose, RR_Engine.startAdvance, RR_API): the adapter duplicates, the
-- rule does not.
--
-- WHY THIS EXISTS. Derailment shipped in 1.N step 6 as a deliberate dead end, and
-- 2.K has since made the OTHER terminal state recoverable (a wrench, or a strip of
-- tape, lifts OUT OF ORDER). So this is the last way left to lose the locomotive
-- for good, and that is exactly the position 2.K argued nothing should be left in.
--
-- WHAT THE PROCEDURE IS, AND WHY IT IS THIS ONE. There is ONE class of derailment
-- and it is the one RR_Wreck.derailPose already draws: DERAIL_OFFSET 1.5 tiles and
-- DERAIL_YAW_DEG 22 degrees, so one truck ends up roughly on the rails and slightly
-- askew and the other about a tile clear of them. A tile is a metre against a
-- 1435 mm gauge, so the displaced wheels are entirely off the rail, on the tie ends
-- and the ballast, dropped the full height of the rail -- 150-170 mm.
--
-- THAT IS WHY THE JACK IS REQUIRED AND NOT AN ACCESSORY, and it is worth keeping the
-- reasons because "the frogs alone should do it" is the obvious simplification:
--   (1) a rerailing frog cannot move a wheel SIDEWAYS. It is a ramp clamped to the
--       railhead and it takes the wheel along the rail and up; its working reach is
--       a wheel standing against the rail, 30 cm at the outside.
--   (2) the tread is below railhead on ballast, where tractive effort digs in.
--   (3) the good truck is captive in the gauge, so the locomotive can only pivot
--       about it -- the derailed truck must be brought to the track, not the track
--       to it.
-- Hence five stages, and the metre is stage 3: lift, block, shift, lower, repeat.
--
-- N WORKERS BY CONSTRUCTION, AND SINCE SLICE 2 THEY REALLY HELP. Everything here is
-- a function of a JOB and a WORKER, never of "the player", and the job lives on the
-- locomotive -- which is what let the multiplayer helper cost a parameter rather than
-- a rewrite. Nothing in this file may assume the job has exactly one participant, and
-- nothing may keep progress on a worker.
--
-- OWNER'S DECISION, 2026-09-04: **a second player makes the work go faster.** Two men
-- on one wreck each work their own pass, each banks it on the same locomotive, and the
-- job advances twice as fast; nothing is locked and nothing is queued. That is why
-- `refusal`'s `busy` is still nil at every call site in the mod and is expected to stay
-- so -- it is kept because it is the one place an exclusivity rule could ever be
-- answered, and deleting it would move that answer into an adapter the day anybody
-- wants one. THE PULL IS EXCLUSIVE ANYWAY AND NOT BY THIS FIELD: stage 5 is worked
-- from the driver's seat and there is one seat, so `inCab` refuses the second man with
-- the message that tells him what to do about it.
--
-- THE ROLL IS TWO ROLLS, and collapsing them back into one is the mistake this file
-- exists to prevent. A failed pull is two unrelated events:
--   A  the SETUP holds -- frog seated square, truck on line, ballast clear, spikes
--      and chain holding. Decided by stages 1-4. The profession does NOT touch it.
--   B  the PULL is clean -- 114 t moved at walking pace onto a frog without slipping.
--      This is the engineer's craft and nothing else in the job is.
-- Success = A * B. That makes the professional's edge large (+15 points) AND
-- self-limiting: an engineer with a badly set frog fails exactly like anyone else.
-- B_PRO = 1.00 reads correctly -- he is not luckier, he simply does this part right,
-- and everything that still beats him is the setup he shares with everyone.
--
-- env.pro is deliberately a SEPARATE field from env.licensed, exactly as in
-- RR_Engine (see its startBase/drainFactor): a book must never be able to buy the
-- professional's edge. Here the licence is not a modifier at all -- it is a
-- PRECONDITION of stage 5 and of nothing else, because stage 5 is driving and an
-- unlicensed survivor's maxNotch is 0. No dead end follows: to have a derailed
-- locomotive you must first have driven her.
--***********************************************************************

local Rerail = {}

local function clamp(x, lo, hi)
    if x < lo then return lo elseif x > hi then return hi else return x end
end

local function num(x, dflt)
    x = tonumber(x)
    if x == nil then return dflt end
    return x
end

--------------------------------------------------------------------------
-- CONSTANTS. Everything here is live-tunable from the console through
-- RR.Rerail.C, and the suite pins the ones a balance change must not silently
-- move (the pass counts, the two roll bases, the A ceiling).
--------------------------------------------------------------------------
local C = {
    -- One PASS is the unit of work, of saving and of network commit. Ten game
    -- minutes is 1800 maxTime units on Apocalypse, i.e. 37 real seconds -- short
    -- enough that an interruption costs almost nothing, long enough not to be
    -- clicking. See Rerail.maxTime for why this is not a constant number of units.
    PASS_MINUTES        = 10,

    -- ...AND IN MULTIPLAYER IT IS HALVED, WHICH IS THE MOD'S SECOND DELIBERATE SP/MP
    -- DIVERGENCE (owner, 2026-09-10, on `Belka_pisatel`'s report from a 2.1 server:
    -- the procedure is "черезчур затянутый и муторный"). It is written down HERE, in
    -- the pure rule both ends call, because this project has twice paid for a
    -- divergence that was an accident nobody recorded -- RR_Crush against
    -- RR_ServerCollision (the v1.0.2 downed-body tiers landed in one and not the
    -- other) and `tractionMult` in defect (W) (the client capped a worn locomotive
    -- and the server did not, for a fork's worth of releases). Both read as decisions
    -- afterwards. This one IS a decision. Do not "harmonise" the two modes.
    --
    -- WHY, IN ONE LINE: a timed action spends REAL seconds as well as game minutes,
    -- and only one of the two modes can skip them. `maxTime` units advance by
    -- GameTime.getMultiplier() (BaseAction.java:107), which carries the fast-forward
    -- multiplier -- so x40 turns the whole 23-pass job into about 21 real seconds in
    -- singleplayer, and a server player pays 14 min 22 s of watching a bar. That
    -- asymmetry is roughly FORTY-FOLD and nobody designed it; it is an artefact of the
    -- medium. Measured, not felt: a pass is 10 game minutes = 10 * 2 * 90 = 1800 units
    -- on Apocalypse and a unit is 1/48 of a real second, i.e. 37.5 s a pass.
    -- (ISBaseTimedAction:adjustMaxTime then multiplies on top for unhappiness, pain and
    -- drink -- so the field figure for a man who has just wrecked a locomotive is
    -- nearer 18-21 minutes than 14.)
    --
    -- WHAT THE DIVERGENCE COSTS, said out loud rather than left to be discovered: the
    -- job consumes half the GAME time on a server too (1 h 55 instead of 3 h 50), and
    -- with it half of section 7's metabolic load. The ENDURANCE outcome is held exactly
    -- -- ENDUR_HEAVY/ENDUR_TOOL are per-unit constants and are doubled in multiplayer
    -- by the same factor, so a clean attempt still costs the -0.86 at Fitness 0 that
    -- section 7 was approved on. The metabolic tier cannot be held: `met` is a named
    -- vanilla enum ("HeavyWork"), a rate and not a total, so hunger and thirst from
    -- the job halve with the clock. That was the trade taken.
    --
    -- WHAT MUST NOT MOVE WITH IT (Task 2.Q): the pass stays the unit of saving and of
    -- network commit, the odds do not change (this is a TIME decision -- moving roll A
    -- or roll B would make failure RARER rather than cheaper, and the failure branch is
    -- where section 6 put the weight), and the conversion still goes through
    -- minutesPerDay.
    MP_TIME_FAC         = 0.5,

    -- Strength is a TIME discount and never a gate, which is vanilla's own shape
    -- for muscle work (ISDestroyStuffAction and ISDismantleAction both spend
    -- `BASE - Strength * 10`). It does not touch stage 5: the pull is a hand on a
    -- throttle, not a back.
    STRENGTH_TIME_FAC   = 0.04,   -- per level; Str 10 => 40 % faster on stages 1-4

    -- Fitness scales what the work costs, on top of vanilla's own getRecoveryMod
    -- (0.7 at Fitness 0 to 1.6 at 10) which already scales getting it back.
    FITNESS_ENDUR_FAC   = 0.04,   -- per level

    -- Roll A -- the setup. For scale, vanilla's standing endurance regen is
    -- 0.000031 on the same unit the drains below use.
    A_BASE              = 0.75,   -- required kit, Strength 0
    A_FOUR_FROGS        = 0.05,   -- both axles set at once
    -- ...and HOW MANY "both axles" is. This was the bare literal 4 inside chanceA
    -- until slice 2 needed a SECOND reader: the wire carries a claim of the kit and
    -- has to know how many frogs are worth naming (see Rerail.claimCap). It is the
    -- same number it always was -- naming a literal is not re-tuning it, and a test
    -- pins chanceA at two frogs and at four so it cannot become one.
    A_FOUR_FROGS_AT     = 4,
    A_STRENGTH          = 0.015,  -- per level, max +0.15
    A_CEILING           = 0.90,   -- the setup is never perfect: this IS the cap,
                                  -- and it replaces a separate global clamp

    -- Roll B -- the pull.
    B_SELF              = 0.80,
    B_PRO               = 1.00,
    -- ...AND THE SAME MAN WITH SOMEBODY ON THE GROUND WATCHING (owner, 2026-09-06).
    --
    -- WHY IT IS B AND NOT A, which is the whole of the decision. The man on the ground
    -- arrives when the SETUP IS ALREADY FINISHED -- roll A is the work of phases 1-4 and
    -- he could not have improved it. What he supplies is the one thing the driver does
    -- not have: he can SEE THE WHEEL. On the prototype the engineer cannot -- it is under
    -- the frame, behind the hood, fifteen metres away -- so he works on hand signals, and
    -- the groundman's whole job is to stop the move BEFORE the frog kicks out rather than
    -- report it afterwards. That event is precisely what roll B is: "she slipped off".
    --
    -- WHY HALF THE GAP AND NOT ALL OF IT. B_PRO - B_SELF is twenty points of "knowing when
    -- to stop". A spotter hands over the EYES half; the other half is the engineer's feel
    -- for the machine -- how she takes weight, where the slack is -- and no amount of
    -- watching supplies it. So the self-taught driver with a spotter lands between the two
    -- and never on top of the professional.
    --
    -- AND IT IS SELF-LIMITING BY CONSTRUCTION: B_PRO is already 1.00, so a spotter is
    -- worth EXACTLY NOTHING to a Railroader. That is the same shape this file already
    -- argues for B_PRO itself -- he is not luckier, he simply does this part right -- and
    -- it means help can never become the way to beat a qualification.
    B_SELF_HELPED       = 0.90,

    -- Endurance per multiplier-unit, the ISChopTreeAction channel.
    ENDUR_HEAVY         = 0.000025,
    ENDUR_TOOL          = 0.0000125,

    -- Strength XP per completed pass on the heavy stages. Vanilla pays for physical
    -- work in Strength and never in Fitness -- Fitness XP comes from running only
    -- (XpUpdate.onPlayerMove), and chopping a tree gives Woodcutting and Axe. The
    -- nearest precedent for "heavy work with a bar" is ISUnbarricadeAction's
    -- addXp(player, Perks.Strength, 2).
    XP_STRENGTH_HEAVY   = 2,

    -- How many spikes a single attempt drives (and bends).
    SPIKES_PER_ATTEMPT  = 6,
    -- A CAR IS LIGHTER, SO TWO STAGES ARE SHORTER (Task 3.B-2, step 3f-3; owner, 2026-09-19).
    -- A 25 t car against her 114 t: the jack comes up sooner and the skid goes over in fewer
    -- bites. Only these two stages move -- the dig, the frogs and the pull are the same work
    -- whatever the weight -- and the kit and the odds are HERS exactly: 18 passes, not 23.
    -- Keyed by stage id; a stage not listed keeps its own count. Read through
    -- Rerail.stagePasses(n, pro, kind), `kind` = job.kind = "car" (set by the adapter from the
    -- TARGET, never saved -- a car's job is the same three keys on the car's own animal).
    CAR_PASSES          = { lift = 3, skid = 5 },
}
Rerail.C = C

--------------------------------------------------------------------------
-- TOOLS. One row per thing the procedure needs. The adapter resolves `tag` and
-- `types` exactly as RR_Repair does -- the tag is an OR over the type list and
-- not a replacement for it, because a modded sledge carrying base:sledgehammer is
-- a sledge and Base.Sledgehammer is a sledge whether or not the constant resolved.
-- The same OR is what lets the maul row below accept our own item AND vanilla's.
--
-- `qty` is how many the stage needs at once. `consumed` marks the ONE consumable
-- in the whole mechanic.
--
-- THE TAG IS THE JAVA FIELD NAME, SCREAMING_SNAKE, NOT THE SCRIPT TAG. ItemTag declares
-- `public static final ItemTag DIG_GRAVE = registerBase("DigGrave")`, so Lua sees
-- ItemTag.DIG_GRAVE and `ItemTag.DIGGRAVE` is nil -- and a nil there fails SILENTLY,
-- leaving only the type list, i.e. exactly the modded-tool case the tag exists to cover.
-- RR_Repair's header records the same trap in the same words ("`ItemTag.Wrench` is nil,
-- the field is WRENCH"). Fixed 2026-09-03: two of these three were written in the script
-- tag's spelling and could never have resolved. Verified against ItemTag.java:108
-- (DIG_GRAVE), :326 (RAILROAD_SPIKE_PULLER) and :385 (SLEDGEHAMMER).
--
-- NOTHING IS HELD BY THE JOB. The tools are required-present per pass and are never
-- taken. Holding them would strand a jack behind a player who walked away, it would
-- force serialising an item list into modData, and the rule states itself in one
-- line this way: came back without the jack, the lifting stages are shut and the
-- rest is not. The realism cost -- a "jacked" truck while the jack is in his bag --
-- is invisible, because nothing renders it.
--------------------------------------------------------------------------
Rerail.TOOLS = {
    frog = {
        id = "frog", qty = 2, needKey = "IGUI_RR_Rerail_NeedFrog",
        tag = nil, types = { "Base.RR_RailFrog" },
    },
    jack = {
        id = "jack", qty = 1, needKey = "IGUI_RR_Rerail_NeedJack",
        tag = nil, types = { "Base.RR_TrackJack" },
    },
    skate = {
        id = "skate", qty = 1, needKey = "IGUI_RR_Rerail_NeedSkate",
        tag = nil, types = { "Base.RR_RailSkate" },
    },
    -- PLAIN PLANKS, NOT `Base.LargePlank` (owner, 2026-09-04): "I have never met a large
    -- plank in the game and you cannot craft one." Correct, and it is the same miss the
    -- spec's vanilla audit made about this very item -- it recorded LargePlank's weight,
    -- tags and RequiresEquippedBothHands, every fact right, about an item that occurs in
    -- the whole of 42.20.2 exactly twice: its own definition and its display name. No
    -- loot row, no recipe, no scrap result. `Base.Plank` is the opposite in every way:
    -- 17 rows in ProceduralDistributions, and `SawLogs` turns one log plus any saw into
    -- three of them. Prototypically it is also not wrong -- cribbing under a jack is
    -- stacked timber, and a survivor's crib is whatever he has sawn.
    --
    -- The count stays FOUR. It is a spec number (section 3, owner-approved 2026-09-02)
    -- and the change of item is not a licence to re-tune it.
    cribbing = {
        id = "cribbing", qty = 4, needKey = "IGUI_RR_Rerail_NeedCribbing",
        tag = nil, types = { "Base.Plank" },
    },
    bar = {
        id = "bar", qty = 1, needKey = "IGUI_RR_Rerail_NeedBar",
        tag = "RAILROAD_SPIKE_PULLER",
        types = { "Base.RailroadSpikePuller", "Base.RailroadSpikePullerOld" },
    },
    -- THE SPIKE MAUL IS OURS, AND THAT IS A BALANCE DECISION BEFORE IT IS A FIDELITY
    -- ONE (owner, 2026-09-05). This stage drives spikes, and until today it asked for a
    -- vanilla SLEDGEHAMMER -- which is the wrong tool and also the rarest one in the
    -- game. Measured rather than felt: every sledgehammer row in
    -- ProceduralDistributions weighs 0.01-0.1 against neighbours at 2-4, so with
    -- `rolls = 4` the chance one is in a given rail-yard container is 0.54 % and in a
    -- garage container 0.03 % -- about 128 rail-yard containers for even odds. The only
    -- other source is SledgehammerHead at Blacksmith 9 on an advanced forge, i.e. not a
    -- source. So the mechanic this whole task exists to build stood behind a coin that
    -- lands once in two hundred: `LargePlank`'s lesson a second time, in a vanilla item
    -- that DOES spawn -- auditing what an item IS is not auditing whether it can be GOT.
    --
    -- GUARANTEEING THE VANILLA SLEDGE WAS THE OBVIOUS FIX AND IT IS THE WRONG ONE. It is
    -- vanilla's own gate on knocking walls and barricades down, so seeding one into every
    -- world at a known place edits somebody else's balance to pay for our stage. There is
    -- no gentler variant to seed either: `Sledgehammer` and `Sledgehammer2` are the same
    -- tool (both Weight 6.0, ConditionMax 10, both displayed as "Sledgehammer") and only
    -- the icon differs.
    --
    -- AND A TRACK CREW DOES NOT USE ONE ANYWAY. Spikes go in with a SPIKE MAUL -- long
    -- handle, narrow double face. Vanilla carries RailroadSpikePuller,
    -- RailroadSpikePullerOld and RailroadSpike, so the rail-tool family is there and the
    -- DRIVING tool is the hole in it. Ours fills the hole: our loot row, our depot copy,
    -- exactly like the frog, the jack and the chock, and nothing in vanilla's economy
    -- moves a gram. The sledges stay in the type list and the SLEDGEHAMMER tag stays with
    -- them, so a player who already owns one is not sent shopping and a modded sledge
    -- still answers; our own item is FIRST because that is the order the kit list and the
    -- shopping list print in.
    maul = {
        id = "maul", qty = 1, needKey = "IGUI_RR_Rerail_NeedMaul",
        tag = "SLEDGEHAMMER",
        types = { "Base.RR_SpikeMaul", "Base.Sledgehammer", "Base.Sledgehammer2",
                  "Base.SledgehammerForged" },
    },
    spikes = {
        id = "spikes", qty = C.SPIKES_PER_ATTEMPT, needKey = "IGUI_RR_Rerail_NeedSpikes",
        tag = nil, types = { "Base.RailroadSpike" }, consumed = true,
    },
    chain = {
        id = "chain", qty = 1, needKey = "IGUI_RR_Rerail_NeedChain",
        tag = nil, types = { "Base.HeavyChain", "Base.HeavyChain_Hook" },
    },
    shovel = {
        id = "shovel", qty = 1, needKey = "IGUI_RR_Rerail_NeedShovel",
        tag = "DIG_GRAVE",
        types = { "Base.Shovel", "Base.Shovel2", "Base.SpadeWood", "Base.SnowShovel" },
    },
}

--------------------------------------------------------------------------
-- STAGES, in order. `passes` is the saved granularity: complete one and it is
-- banked on the locomotive for ever.
--
-- WHY PASSES AND NOT STAGES. Stage 3 is 75 game minutes and losing 74 of them to
-- one zombie reads as a bug rather than as risk. It is also physically the MOST
-- granular work in the job -- dozens of discrete jack-and-pack cycles, each one an
-- irreversible few centimetres. And vanilla's own answer to a multi-hour job is the
-- same: a book is resumable per PAGE and keeps its progress on the ITEM
-- (getAlreadyReadPages), not inside the timed action. Passes are our pages and the
-- locomotive is our item.
--
-- `met` is the Metabolics enum NAME, not a number, so the adapter resolves it and
-- this file stays engine-free. The scale is vanilla's: DiggingSpade 5.5,
-- HeavyWork 6.0, ForestryAxe 8.0, MAX 10.3.
--
-- `sound` IS THE SAME KIND OF THING -- a vanilla name the adapter resolves, like `met`
-- -- and `noise` is the radius in tiles the work carries to the zombies. Each phase gets
-- its OWN bed, because five identical bars sound like one bar however they are labelled,
-- and because the ear is the one channel that still works while the player is watching
-- the treeline instead of the screen (owner, 2026-09-04).
--
-- EVERY ONE OF THEM IS A **LOOP**, and that distinction is not taste -- it is the defect
-- of 2026-09-04 written down as data. Vanilla splits its own action audio in
-- `scripts/generated/timedactions.txt`: `sound =` is the bed that runs FOR THE DURATION
-- and is stopped by whoever started it, `completionSound =` is the one-shot at the end.
-- A bed used as a cue runs on for ever (that was `Dismantle`, and the owner heard it); a
-- one-shot used as a bed is a single blip over a five-minute bar. The suite reads both
-- sets out of vanilla's own files and checks each of ours is on the right side, so this
-- cannot be got wrong by eye again.
--
-- WHERE EACH CAME FROM, and none of it is a guess:
--   prep  `Shoveling`        -- what ISFillGrave plays, the action this whole job is
--                               modelled on; clearing ballast is shovel work. 12 tiles:
--                               vanilla's ISShovelGround emits addSound(..., 10, 1) and
--                               crushed rock is not soil.
--   lift  `RepairWithWrench` -- ISMoveableDefinitions' Wrench tool bed
--                               (Character/Survival/Mechanics/RepairWithWrench). A track
--                               jack IS a ratchet worked by a bar. 12: slow, and close.
--   skid  `BuildingGeneric`  -- vanilla's generic heavy-construction bed. The skid is
--                               lever, pack timber, jack, repeat, with no single voice of
--                               its own. 20: timber dropped on ballast carries.
--   frogs `Hammering`        -- a maul driving spikes: the loudest thing a track crew
--                               does short of the locomotive. 30 against vanilla's 20 for
--                               a claw hammer on wood, because this is steel on steel --
--                               and it is the phase most likely to end with company.
--   pull  none               -- the locomotive is the sound, and she has had her own
--                               since Task 1.E.
--------------------------------------------------------------------------
Rerail.STAGES = {
    {
        id = "prep", passes = 4,
        labelKey = "IGUI_RR_Rerail_Stage_Prep",
        sound = "Shoveling", noise = 12,
        met = "HeavyWork", endur = C.ENDUR_HEAVY, xp = C.XP_STRENGTH_HEAVY,
        muscle = true,
        tools = { "skate", "shovel" },
    },
    {
        id = "lift", passes = 5,
        labelKey = "IGUI_RR_Rerail_Stage_Lift",
        sound = "RepairWithWrench", noise = 12,
        met = "HeavyWork", endur = C.ENDUR_HEAVY, xp = C.XP_STRENGTH_HEAVY,
        muscle = true,
        tools = { "jack", "cribbing" },
    },
    {
        id = "skid", passes = 8,
        labelKey = "IGUI_RR_Rerail_Stage_Skid",
        sound = "BuildingGeneric", noise = 20,
        met = "HeavyWork", endur = C.ENDUR_HEAVY, xp = C.XP_STRENGTH_HEAVY,
        muscle = true,
        tools = { "jack", "cribbing", "bar" },
    },
    {
        id = "frogs", passes = 4,
        labelKey = "IGUI_RR_Rerail_Stage_Frogs",
        sound = "Hammering", noise = 30,
        met = "UsingTools", endur = C.ENDUR_TOOL, xp = 0,
        muscle = true,
        tools = { "frog", "maul", "spikes", "chain", "bar" },
        -- The spikes go into the ties at the end of this stage, not at the start:
        -- a stage that charges before it delivers is how a player loses six spikes
        -- to a zombie that arrived on pass one.
        consumes = { "spikes" },
    },
    {
        id = "pull", passes = 2,
        labelKey = "IGUI_RR_Rerail_Stage_Pull",
        sound = nil, noise = 0,
        -- THE ONE STAGE WORKED FROM INSIDE HER, and the one that needs her running
        -- (owner, 2026-09-04). Everything above is done kneeling in the ballast; the
        -- pull is a man at the control stand easing her up onto the frogs, which is
        -- what the spec's own row has said since it was approved -- "into the cab,
        -- creep, out, look" -- and what `met = DrivingCar` has been quietly recording
        -- while every stage ran from the ground.
        inCab = true, needsEngine = true,
        met = "DrivingCar", endur = 0, xp = 0,
        muscle = false,               -- Strength does not shorten a throttle hand
        tools = {},
        needsLicence = true,
        rolls = true,                 -- the attempt resolves when this stage completes
    },
}

Rerail.FINAL_STAGE = #Rerail.STAGES

--------------------------------------------------------------------------
-- stage(n) -> row or nil. Accepts a row (idempotent) and an id, so an adapter that
-- already holds one does not have to care which it is holding.
--------------------------------------------------------------------------
function Rerail.stage(n)
    if type(n) == "table" then return n end
    if type(n) == "string" then
        for _, s in ipairs(Rerail.STAGES) do
            if s.id == n then return s end
        end
        return nil
    end
    n = tonumber(n)
    if not n then return nil end
    return Rerail.STAGES[n]
end

--------------------------------------------------------------------------
-- stagePasses(n, pro) -> how many passes this stage takes for this worker.
--
-- The professional's ONLY time saving in the whole job, and it is one pass of the
-- pull: he does not need three goes at the throttle to find the moment of contact.
-- He digs and jacks and skids at everyone else's speed, and a test fails if that
-- ever changes.
--------------------------------------------------------------------------
function Rerail.stagePasses(n, pro, kind)
    local s = Rerail.stage(n)
    if not s then return 0 end
    local base = s.passes
    if kind == "car" and C.CAR_PASSES and C.CAR_PASSES[s.id] then base = C.CAR_PASSES[s.id] end
    if s.rolls and pro == true then return math.max(1, base - 1) end
    return base
end

--------------------------------------------------------------------------
-- totalPasses(pro) -> the whole job. 23 for anyone, 22 for a Railroader.
--------------------------------------------------------------------------
function Rerail.totalPasses(pro, kind)
    local t = 0
    for i = 1, #Rerail.STAGES do t = t + Rerail.stagePasses(i, pro, kind) end
    return t
end

--------------------------------------------------------------------------
-- THE JOB. Three numbers, and they live in the locomotive's modData as
-- rrJobStage / rrJobPass / rrJobFails. Nothing else is persisted: the tools are not
-- held, the participants are not a fact about the locomotive, and the elapsed time
-- is not a fact at all.
--
-- newJob() / normalise(job) exist so a caller never has to reason about a partially
-- written save. normalise CLAMPS rather than rejecting -- a job read back with a
-- stage of 9 is a save from a future version or a corrupted one, and parking the
-- worker at the last stage is a better answer than a nil that crashes a menu.
--------------------------------------------------------------------------
function Rerail.newJob()
    return { stage = 1, pass = 0, fails = 0 }
end

--------------------------------------------------------------------------
-- stageSound(n) -> the work bed's vanilla name, or nil for a phase that has none.
-- stageNoise(n) -> how far that work carries, in tiles; 0 means it draws nothing.
--------------------------------------------------------------------------
function Rerail.stageSound(n)
    local st = Rerail.stage(n)
    return st and st.sound or nil
end

function Rerail.stageNoise(n)
    local st = Rerail.stage(n)
    return (st and tonumber(st.noise)) or 0
end

function Rerail.normalise(job, pro)
    local j = type(job) == "table" and job or {}
    local stage = clamp(math.floor(num(j.stage, 1)), 1, #Rerail.STAGES)
    local pass  = clamp(math.floor(num(j.pass, 0)), 0, Rerail.stagePasses(stage, pro, j.kind))
    -- `kind` rides along (a car's job, 3f-3) and is never written to the save
    return { stage = stage, pass = pass, fails = math.max(0, math.floor(num(j.fails, 0))), kind = j.kind }
end

--------------------------------------------------------------------------
-- THE SAVE FORMAT, and it is here rather than in the adapter for two reasons.
--
-- (1) THE THREE KEY NAMES ARE A SAVE FORMAT AND MUST HAVE ONE DEFINITION. They are
-- written by RR_TrainEntity.stashState and read back by its adoptAnimal -- two
-- functions eight hundred lines apart -- and a mod that renames one of them silently
-- loses every job in progress in every save. `rrRouteId` and `TYPE = "rrcab"` are the
-- two places this project has already learned that from.
--
-- (2) IT IS THE ONLY PART OF THIS MECHANIC WHOSE FAILURE IS INVISIBLE IN A SHORT TEST.
-- Work that does not survive a chunk unload looks exactly like work that does, for
-- about five minutes. Putting the codec here means the round trip -- write, throw the
-- record away, read back -- is exercised in the bare interpreter with no engine at all,
-- which is the only place it can be exercised at all before somebody plays it.
--
-- A modData table is a plain Lua table from Kahlua's side, so nothing here touches an
-- engine and nothing here needs to.
--
-- writeJob(md, job): banks a job, normalised WITH NO `pro` -- the widest reading.
-- `pro` only ever shortens the pull, so normalising against a professional would clamp
-- a non-professional's pass 2 of the pull to 1 and bank a pass he never worked. Who is
-- doing the work is a question for the reader, not for the save.
--------------------------------------------------------------------------
Rerail.KEY_STAGE = "rrJobStage"
Rerail.KEY_PASS  = "rrJobPass"
Rerail.KEY_FAILS = "rrJobFails"

function Rerail.writeJob(md, job)
    if type(md) ~= "table" then return nil end
    local j = Rerail.normalise(job)
    md[Rerail.KEY_STAGE] = j.stage
    md[Rerail.KEY_PASS]  = j.pass
    md[Rerail.KEY_FAILS] = j.fails
    return j
end

--------------------------------------------------------------------------
-- clearJob(md): she has been moved, so the job is void (section 9). Deleting the keys
-- is not tidiness -- writeJob is only ever called while a job exists, so keys left
-- standing would be read back by the next load as work banked on a locomotive that is
-- sitting on the rails.
--------------------------------------------------------------------------
function Rerail.clearJob(md)
    if type(md) ~= "table" then return end
    md[Rerail.KEY_STAGE] = nil
    md[Rerail.KEY_PASS]  = nil
    md[Rerail.KEY_FAILS] = nil
end

--------------------------------------------------------------------------
-- readJob(md) -> a job, always. A locomotive with nothing written reads as a fresh
-- job rather than as nil, so no caller has to ask the question twice; `started` is
-- what tells "nothing banked" from "no field", and it is the same answer either way.
--------------------------------------------------------------------------
function Rerail.readJob(md)
    if type(md) ~= "table" then return Rerail.newJob() end
    return Rerail.normalise({
        stage = tonumber(md[Rerail.KEY_STAGE]),
        pass  = tonumber(md[Rerail.KEY_PASS]),
        fails = tonumber(md[Rerail.KEY_FAILS]),
    })
end

--------------------------------------------------------------------------
-- started(job) -> has any work been banked at all? The menu wants this to decide
-- between "start" and "continue", and it must NOT be `job ~= nil`: a job created
-- and never worked is indistinguishable from no job, and offering "continue" on
-- one is how a player concludes he has lost progress he never had.
--------------------------------------------------------------------------
function Rerail.started(job)
    if type(job) ~= "table" then return false end
    return (num(job.stage, 1) > 1) or (num(job.pass, 0) > 0) or (num(job.fails, 0) > 0)
end

--------------------------------------------------------------------------
-- advance(job, pro) -> newJob, event
--
-- One completed pass. `event` is "pass" while the stage runs, "stage" on the pass
-- that finishes a stage, and "roll" on the pass that finishes the LAST stage --
-- which is the only moment the attempt resolves. The caller never decides when to
-- roll; it is told.
--
-- Returns a NEW table rather than mutating, because the server commits a pass and
-- must be able to reject it: mutating in place would leave the record advanced past
-- a write that never happened.
--------------------------------------------------------------------------
function Rerail.advance(job, pro)
    local j = Rerail.normalise(job, pro)
    local need = Rerail.stagePasses(j.stage, pro, j.kind)
    j.pass = j.pass + 1
    if j.pass < need then
        return j, "pass"
    end
    if j.stage >= #Rerail.STAGES then
        j.pass = need
        return j, "roll"
    end
    j.stage = j.stage + 1
    j.pass  = 0
    return j, "stage"
end

--------------------------------------------------------------------------
-- consumesOnPass(job, pro) -> the tool ids spent by completing THIS pass, or nil.
-- Only ever the last pass of a stage that declares `consumes`, so the six spikes
-- are charged when they actually go into the ties.
--------------------------------------------------------------------------
function Rerail.consumesOnPass(job, pro)
    local j = Rerail.normalise(job, pro)
    local s = Rerail.stage(j.stage)
    if not (s and s.consumes) then return nil end
    if j.pass + 1 < Rerail.stagePasses(j.stage, pro, j.kind) then return nil end
    return s.consumes
end

--------------------------------------------------------------------------
-- CHANCE. Two rolls, multiplied.
--
-- `kit` is what the adapter counted: { frogs = 2 }. Only the frog count moves A --
-- everything else in the required list is required, so it cannot also be a bonus.
--------------------------------------------------------------------------
function Rerail.chanceA(kit, strength)
    local a = C.A_BASE
    local frogs = num(kit and kit.frogs, 2)
    if frogs >= C.A_FOUR_FROGS_AT then a = a + C.A_FOUR_FROGS end
    a = a + C.A_STRENGTH * clamp(num(strength, 0), 0, 10)
    return clamp(a, 0, C.A_CEILING)
end

-- chanceB(pro, helped): `helped` is "somebody is standing at the hull watching the
-- wheel", NOT "somebody helped earlier". The bonus is for eyes on it AT THE MOMENT OF THE
-- PULL, which is why both ends can decide it from what they can see and nothing about it
-- is persisted or put on the wire.
function Rerail.chanceB(pro, helped)
    if pro == true then return C.B_PRO end
    if helped == true then return C.B_SELF_HELPED end
    return C.B_SELF
end

function Rerail.chance(kit, strength, pro, helped)
    return Rerail.chanceA(kit, strength) * Rerail.chanceB(pro, helped)
end

--------------------------------------------------------------------------
-- resolve(rollA, rollB, kit, strength, pro) -> "ok" | "setup" | "pull"
--
-- The two rolls are handed IN rather than taken here, because the server owns the
-- dice in multiplayer and singleplayer owns them locally, and a pure function that
-- calls a random number generator cannot be tested. Same reason RR_Engine takes its
-- roll from the caller.
--
-- Order matters and is not arbitrary: the setup is tested first because a frog that
-- was never going to hold makes the quality of the pull irrelevant. A player told
-- "you slipped" about a setup failure would go away and practise the wrong thing.
--------------------------------------------------------------------------
function Rerail.resolve(rollA, rollB, kit, strength, pro, helped)
    if num(rollA, 1) >= Rerail.chanceA(kit, strength) then return "setup" end
    if num(rollB, 1) >= Rerail.chanceB(pro, helped)   then return "pull"  end
    return "ok"
end

--------------------------------------------------------------------------
-- FAILURE. The cost differs by cause, which is both what happens and what is kind:
--   setup  the frog kicked out and the truck is off line again -> back into the
--          skid, two passes short of its end, then the frogs and the pull again.
--   pull   she slipped and the frog went -> re-set the frogs and try again.
--
-- Expressed as a POSITION rather than as "go back N passes", because a position is
-- exact and a count has to be re-derived from the stage table every time somebody
-- changes a pass count. `failCost` then reports the count for the UX, derived from
-- the position and never written down twice.
--------------------------------------------------------------------------
Rerail.FAIL_POS = {
    setup = { stage = 3, back = 2 },   -- 2 passes short of the end of the skid
    pull  = { stage = 4, back = nil }, -- the whole of the frog stage again
}

function Rerail.applyFail(job, kind, pro)
    local j = Rerail.normalise(job, pro)
    local p = Rerail.FAIL_POS[kind]
    if not p then return j end
    local stage = p.stage
    local pass  = 0
    if p.back then
        pass = math.max(0, Rerail.stagePasses(stage, pro, j.kind) - p.back)
    end
    return { stage = stage, pass = pass, fails = j.fails + 1, kind = j.kind }
end

--------------------------------------------------------------------------
-- remainingPasses(job, pro) -> passes still to work, this attempt, no failure.
--------------------------------------------------------------------------
--------------------------------------------------------------------------
-- knockBack(job, tier) -> the job after a train ran into the car without coupling, or nil
-- when nothing was lost (3f-3, owner 2026-09-19: "by what was built").
--
-- A car half-way through re-railing is standing on things that a shove undoes:
--   rough (1.8-8 m/s) -- off the FROGS (phases 4-5): back to the start of phase 4, the frogs
--                        spiked down again (the pull failure's own place); off the JACK and the
--                        CRIBBING (phases 2-3): back to the start of phase 2, lifted again. The
--                        dig (phase 1) stays dug.
--   hard  (>= 8 m/s) -- the car is shoved along the ballast: everything, from phase 1.
-- Either way `fails` counts it, as any lost work does. `tier` is RR_Coupling.impactTier's
-- word; "clean" (a touch that did not couple -- no permit, a car not streamed in) loses
-- nothing. A job that loses nothing returns nil, so the caller says nothing.
--------------------------------------------------------------------------
function Rerail.knockBack(job, tier)
    if tier ~= "rough" and tier ~= "hard" then return nil end
    local j = Rerail.normalise(job)
    local stage, pass = j.stage, j.pass
    local to
    if tier == "hard" then to = 1
    elseif stage == 5 or (stage == 4 and pass > 0) then to = 4   -- frogs down: spike them again
    elseif stage >= 2 then to = 2                                 -- on the jack / the cribbing
    else return nil end
    if stage == to and pass == 0 then return nil end          -- nothing had been built yet
    if stage < to then return nil end
    return { stage = to, pass = 0, fails = j.fails + 1, kind = j.kind }
end

function Rerail.remainingPasses(job, pro)
    local j = Rerail.normalise(job, pro)
    local n = Rerail.stagePasses(j.stage, pro, j.kind) - j.pass
    for i = j.stage + 1, #Rerail.STAGES do
        n = n + Rerail.stagePasses(i, pro, j.kind)
    end
    return n
end

--------------------------------------------------------------------------
-- failCost(kind, job, pro) -> how many passes a failure of this kind costs from
-- HERE (i.e. from the end of the job). This is the number the red halo prints, and
-- it is derived so it cannot drift from FAIL_POS.
--------------------------------------------------------------------------
function Rerail.failCost(kind, pro)
    local p = Rerail.FAIL_POS[kind]
    if not p then return 0 end
    local after = Rerail.applyFail(Rerail.newJob(), kind, pro)
    after.fails = 0
    return Rerail.remainingPasses(after, pro)
end

--------------------------------------------------------------------------
-- attemptLine(f) -> the one line an attempt writes into a console.txt.
--
-- IT IS HERE, IN THE PURE FILE, FOR THE REASON RR_Engine.attemptLine IS: the roll
-- happens on the SERVER in multiplayer and the man who spent four hours of game time
-- is on a CLIENT, so the numbers travel and each end formats them -- and if each end
-- formatted them its own way, the singleplayer log and the multiplayer log would be
-- two different records of one mechanic, which is exactly what the 2026-08-10 start
-- instruments were built to stop. One wording, both ends, and a bug report reads the
-- same whichever mode it came from.
--
-- A LOG LINE IS NOT UI TEXT, which is why this file's "return DATA, never text" rule
-- does not reach it: nothing here is translated, nothing here is drawn, and
-- RR_Engine.attemptLine is the standing precedent one module over.
--
-- `f` = { a, chanceA, b, chanceB, verdict, fails, cost } -- and `cost` is passed in
-- rather than derived so the printed number is the one the caller actually applied.
--------------------------------------------------------------------------
function Rerail.attemptLine(f)
    f = type(f) == "table" and f or {}
    return string.format(
        "[Railroader] rerail attempt: A=%.3f vs %.3f  B=%.3f vs %.3f  -> %s "
        .. "(fails so far %d, this one costs %d passes)",
        num(f.a, 1), num(f.chanceA, 0), num(f.b, 1), num(f.chanceB, 0),
        tostring(f.verdict or "?"), math.floor(num(f.fails, 0)), math.floor(num(f.cost, 0)))
end

--------------------------------------------------------------------------
-- attemptFacts(a, b, kit, strength, pro, job) -> the table above, filled from the
-- rules. Both ends build it here so the numbers a player reads are the numbers the
-- roll used -- RR_Engine.startFactors' rule, where `startChance` was redefined in
-- terms of the instrument so a log line could not describe odds the roll did not use.
--------------------------------------------------------------------------
function Rerail.attemptFacts(a, b, kit, strength, pro, job, helped)
    local verdict = Rerail.resolve(a, b, kit, strength, pro, helped)
    return {
        a = a, chanceA = Rerail.chanceA(kit, strength),
        b = b, chanceB = Rerail.chanceB(pro, helped),
        helped = helped == true,
        verdict = verdict,
        fails = (type(job) == "table" and num(job.fails, 0)) or 0,
        cost = (verdict ~= "ok") and Rerail.failCost(verdict, pro) or 0,
    }
end

--------------------------------------------------------------------------
-- TIME.
--
-- maxTime is NOT minutes and a flat number is NOT a duration. Derived from
-- ISReadABook:getDuration, which spends `numPages * minutesPerPage / f` where
-- `f = 1 / minutesPerDay / 2`, and confirmed twice against the base manual: 200
-- pages at 2.0 = 400 game minutes = 72 000 units = 25 real minutes.
--
--      maxTime = gameMinutes * 2 * getGameTime():getMinutesPerDay()
--
-- Day length varies by PRESET in vanilla itself -- Apocalypse DayLength 4 is 90 real
-- minutes a day, Six Months Later 3 is 60 -- so a constant maxTime is a different
-- amount of game time on different presets. A four-hour procedure is a story about a
-- game day and has to go through this.
--------------------------------------------------------------------------
function Rerail.maxTime(gameMinutes, minutesPerDay)
    local m = math.max(0, num(gameMinutes, 0))
    local d = num(minutesPerDay, 90)
    if d <= 0 then d = 90 end
    return math.max(1, math.floor(m * 2 * d + 0.5))
end

--------------------------------------------------------------------------
-- WHICH WORLD THIS LUA IS RUNNING IN -- the one input MP_TIME_FAC needs, and the
-- only piece of state in this module.
--
-- THE PREDICATE IS THE ENGINE'S OWN LINE, NOT OUR GUESS AT ONE.
-- SpeedControls.getCurrentGameSpeed (SpeedControls.java:133) reads
--     return !GameClient.client && !GameServer.server ? this.currentSpeed : 1;
-- i.e. the game itself defines "this world cannot be fast-forwarded" as exactly
-- `isClient() or isServer()`. That includes the CO-OP HOST (GameClient.client is true
-- for him -- he connects to his own server), which is right: he cannot skip time
-- either. Nothing here is a judgement of ours, so nothing here can drift from what a
-- player can actually do.
--
-- IT DEFAULTS TO FALSE ON PURPOSE, and the direction is the fail-safe one. An adapter
-- that never calls setWorld leaves every process on the singleplayer clock -- the
-- LONGER job, i.e. the behaviour that shipped, and the direction the server's pace
-- guard tolerates (it refuses a pass that arrives too FAST, so a client running the
-- long clock is simply slow and is accepted). The opposite default would make a
-- forgotten call look like defect (R): passes silently refused, for a reason nothing
-- says out loud.
--
-- The server does not read this flag at all -- RR_ServerTrain passes `true` by hand,
-- because every line in that file is already proven to be a dedicated server by its
-- own first-line guard (`if isClient() or not isServer() then return end`). One
-- definition of the FACTOR, two adapters that state their own mode: the project's
-- shape (RR_Calib, RR_Wreck.derailPose, RR_Engine.startAdvance, RR_API,
-- RR_MPRules.mayRerail, Ride.startOutcome, Ride.isDriverOf).
--------------------------------------------------------------------------
Rerail.world = false

function Rerail.multiplayerWorld(client, server)
    return (client == true) or (server == true)
end

function Rerail.setWorld(mp)
    Rerail.world = (mp == true)
    return Rerail.world
end

--------------------------------------------------------------------------
-- timeFactor(mp) -> what one pass's clock is multiplied by. 1 in singleplayer,
-- C.MP_TIME_FAC in multiplayer. `mp` nil = ask the process (Rerail.world).
--
-- A factor outside (0, 1] is refused rather than honoured: MP_TIME_FAC is live-tunable
-- from the console for an A/B, and a zero would make every bar a single frame while a
-- number above 1 would make multiplayer the LONGER mode -- neither is a balance
-- experiment anybody meant to run, and both look like the mechanic being broken.
--------------------------------------------------------------------------
function Rerail.timeFactor(mp)
    if mp == nil then mp = Rerail.world end
    if mp ~= true then return 1 end
    local f = num(C.MP_TIME_FAC, 1)
    if f <= 0 or f > 1 then return 1 end
    return f
end

--------------------------------------------------------------------------
-- passMinutes(stageIdx, strength, mp) -> game minutes for one pass of this stage.
-- Strength shortens muscle work only; multiplayer shortens everything (see
-- C.MP_TIME_FAC). `mp` nil = this process's own world.
--
-- EVERYTHING DOWNSTREAM IS DERIVED FROM THIS ONE FUNCTION and must stay that way:
-- the client's bar (RR_RerailActions), the server's pace guard
-- (RR_ServerTrain.rerailPaceTicks), the halo estimate, the tooltip's process map and
-- RR.Rerail.report() all read it. That is what makes a re-timing free in the UX --
-- and it is exactly the claim Task 2.Q says to prove with a test rather than an eye.
--------------------------------------------------------------------------
function Rerail.passMinutes(stageIdx, strength, mp)
    local s = Rerail.stage(stageIdx)
    if not s then return C.PASS_MINUTES * Rerail.timeFactor(mp) end
    local m = C.PASS_MINUTES
    if s.muscle then
        m = m * (1 - C.STRENGTH_TIME_FAC * clamp(num(strength, 0), 0, 10))
    end
    m = m * Rerail.timeFactor(mp)
    return math.max(1, m)
end

function Rerail.passMaxTime(stageIdx, strength, minutesPerDay, mp)
    return Rerail.maxTime(Rerail.passMinutes(stageIdx, strength, mp), minutesPerDay)
end

--------------------------------------------------------------------------
-- etaMinutes(job, strength, pro) -> game minutes left IF nothing fails.
--
-- The "if" is not decoration and the UX must say it out loud: a failure adds an
-- hour, and an estimate that quietly promised otherwise would be the instrument
-- lying at exactly the moment the player checks it.
--------------------------------------------------------------------------
function Rerail.etaMinutes(job, strength, pro, mp)
    local j = Rerail.normalise(job, pro)
    local t = (Rerail.stagePasses(j.stage, pro, j.kind) - j.pass) * Rerail.passMinutes(j.stage, strength, mp)
    for i = j.stage + 1, #Rerail.STAGES do
        t = t + Rerail.stagePasses(i, pro, j.kind) * Rerail.passMinutes(i, strength, mp)
    end
    return t
end

--------------------------------------------------------------------------
-- totalMinutes(strength, pro, mp) -> the whole job from cold, no failures.
--------------------------------------------------------------------------
function Rerail.totalMinutes(strength, pro, mp)
    return Rerail.etaMinutes(Rerail.newJob(), strength, pro, mp)
end

--------------------------------------------------------------------------
-- EFFORT.
--
-- Endurance drain per multiplier-unit, the ISChopTreeAction channel:
--     getStats():remove(CharacterStat.ENDURANCE, use)
-- For scale, vanilla's standing regen is ImobileEnduranceIncrease = 0.000031 on the
-- same unit, so this work loses ground faster than rest gets it back. One clean
-- attempt costs about 0.86 at Fitness 0 and 0.51 at Fitness 10 -- a weak survivor
-- physically cannot run two attempts back to back and a fit one can, which is
-- Fitness earning its place without a gate anywhere.
--------------------------------------------------------------------------
-- ...AND THE MULTIPLAYER CLOCK DOES NOT MAKE THE WORK CHEAPER, ONLY SHORTER (owner,
-- 2026-09-10). The drain is per multiplier-unit and a multiplayer pass spends half as
-- many of them, so leaving this alone would have quietly halved the one OUTCOME
-- section 7 was approved on -- "a weak survivor physically cannot run two attempts back
-- to back and a fit one can". Dividing by the same factor holds it exactly: -0.86 at
-- Fitness 0 for a clean attempt in BOTH modes. This is Task 2.Q's lever 3 ("the honest
-- version is (1) plus an offsetting change to the section 7 constants, so the outcome
-- is held while the clock shrinks -- shorter without being cheaper"), and it is the
-- whole reason the shorter job is not a discount.
--
-- The metabolic tier is NOT held and cannot be: `met` is a named vanilla enum, a RATE
-- and not a total, so the hunger and thirst the job costs really do halve with it.
-- Said in MP_TIME_FAC's header rather than left to be found.
function Rerail.enduranceUse(stageIdx, fitness, multiplier, mp)
    local s = Rerail.stage(stageIdx)
    if not s or (s.endur or 0) <= 0 then return 0 end
    local f = 1 - C.FITNESS_ENDUR_FAC * clamp(num(fitness, 0), 0, 10)
    return s.endur * f * math.max(0, num(multiplier, 1)) / Rerail.timeFactor(mp)
end

--------------------------------------------------------------------------
-- metabolic(stageIdx) -> the Metabolics enum NAME for this stage, or nil.
--
-- The adapter must write it EVERY update, not once: Thermoregulator.setMetabolicTarget
-- only ever RAISES the target and the field is reset each frame, so a value written
-- once is gone by the next one. Same discipline the cab's shelter marker lives by.
--------------------------------------------------------------------------
function Rerail.metabolic(stageIdx)
    local s = Rerail.stage(stageIdx)
    return s and s.met or nil
end

--------------------------------------------------------------------------
-- strengthXp(stageIdx) -> XP for one completed pass.
--
-- Strength, never Fitness. Vanilla pays for physical work in Strength
-- (ISUnbarricadeAction: addXp(player, Perks.Strength, 2); XpUpdate also pays it for
-- walking loaded) and gives Fitness XP for running and sprinting alone. Chopping a
-- tree -- the nearest thing to this in feel -- pays Woodcutting and Axe and no
-- Fitness at all. Carrying two 35-unit frogs already earns Strength through
-- vanilla's own loaded-walking rule, with no code from us.
--------------------------------------------------------------------------
function Rerail.strengthXp(stageIdx)
    local s = Rerail.stage(stageIdx)
    return s and s.xp or 0
end

--------------------------------------------------------------------------
-- TOOLS AND REFUSALS.
--
-- toolsFor(stageIdx) -> the tool rows this stage needs.
--------------------------------------------------------------------------
function Rerail.toolsFor(stageIdx)
    local s = Rerail.stage(stageIdx)
    local out = {}
    if not s then return out end
    for _, id in ipairs(s.tools or {}) do
        local t = Rerail.TOOLS[id]
        if t then out[#out + 1] = t end
    end
    return out
end

--------------------------------------------------------------------------
-- kitOrder() -> every tool the whole procedure needs, ONCE each, in the order the
-- work first calls for it: chock and shovel, then the jack and its timbers, then the
-- bar, then the frogs, the maul, the spikes and the chain.
--
-- DERIVED FROM THE STAGE TABLE, never written down a second time. A hand-kept kit list
-- is a list somebody forgets to extend the day a stage gains a tool, and the player
-- would then be shown a shopping list that is missing the thing that stops him.
--
-- The order is meaningful rather than alphabetical: it is the order he will be refused
-- in, so the top of the list is what to look for first.
--------------------------------------------------------------------------
function Rerail.kitOrder()
    local out, seen = {}, {}
    for i = 1, #Rerail.STAGES do
        for _, id in ipairs(Rerail.STAGES[i].tools or {}) do
            if not seen[id] and Rerail.TOOLS[id] then
                seen[id] = true
                out[#out + 1] = id
            end
        end
    end
    return out
end

--------------------------------------------------------------------------
-- neededBy(toolId) -> the stage indices that call for this tool. What a shopping list
-- uses to say "this is what is stopping you NOW" as against "you will want this later".
--------------------------------------------------------------------------
function Rerail.neededBy(toolId)
    local out = {}
    for i = 1, #Rerail.STAGES do
        for _, id in ipairs(Rerail.STAGES[i].tools or {}) do
            if id == toolId then out[#out + 1] = i; break end
        end
    end
    return out
end

--------------------------------------------------------------------------
-- missingTools(stageIdx, have) -> array of tool rows the worker is short of.
--
-- `have` is what the adapter counted: { frog = 2, jack = 1, cribbing = 4, ... },
-- one integer per tool id. Counting is the only engine work the adapter does on
-- this question.
--
-- Returned in the stage's own declared order, so the message a player gets is
-- stable between two calls and between the two ends of the wire.
--------------------------------------------------------------------------
function Rerail.missingTools(stageIdx, have)
    local out = {}
    have = type(have) == "table" and have or {}
    for _, t in ipairs(Rerail.toolsFor(stageIdx)) do
        if num(have[t.id], 0) < t.qty then out[#out + 1] = t end
    end
    return out
end

function Rerail.hasTools(stageIdx, have)
    return #Rerail.missingTools(stageIdx, have) == 0
end

--------------------------------------------------------------------------
-- WHERE A TOOL MAY BE, AND WHO IS ALLOWED TO SAY SO (slice 2, 2026-09-04).
--
-- THE PROBLEM, and it is the only genuinely hard part of the multiplayer half. The
-- client counts the kit out of `ISInventoryPaneContextMenu.getContainers` -- a UI
-- list, in a client file, which a dedicated server does not have and cannot get.
-- Trusting it whole would let a scripted client work the procedure with an empty
-- yard; growing a second definition of "under his hand" on the server would put a
-- rule in two copies, which this project has twice paid for (RR_Crush against
-- RR_ServerCollision, `tractionMult` in defect (W)).
--
-- OWNER'S DECISION, 2026-09-04: **the client names the items by id and the server
-- re-measures.** So the wire carries addresses and never conclusions -- a list of
-- (tool, item id) and nothing else -- and the server finds each one itself, in the
-- squares this file says are within reach. Nothing the client computes is believed:
-- not the count, not the distance, not which tool an item is.
--
-- IT IS VANILLA'S OWN REACH AND NOT A NUMBER OF OURS, which is what makes one
-- definition possible at all. `ISInventoryPage:refreshBackpacks` builds the loot
-- page from `for dy=-1,1 do for dx=-1,1 do getCell():getGridSquare(cx+dx, cy+dy, cz)`
-- -- the 3x3 at the player's own level, plus his own inventory -- and `getContainers`
-- is that list. So the rule is the 3x3, stated once here, read by the client as a
-- filter (belt) and by the server as the set of squares to search (braces).
--
-- Z IS EXACT AND THE COMPARISON IS ON TILE INDICES, not on a radius: vanilla's loop
-- takes whole squares at one `cz`, so a euclidean distance of ours would disagree
-- with it at the corners and on a staircase -- and disagreeing with the list the
-- player can see is how a mechanic comes to refuse a spike he is standing on.
--------------------------------------------------------------------------
Rerail.REACH_TILES = 1        -- vanilla's 3x3: dx, dy in -1..1, same z

function Rerail.itemInReach(dx, dy, dz)
    local r = Rerail.REACH_TILES
    if math.abs(num(dx, 0)) > r then return false end
    if math.abs(num(dy, 0)) > r then return false end
    return math.floor(num(dz, 0) + 0.5) == 0
end

--------------------------------------------------------------------------
-- reachOffsets() -> every (dx, dy) the search must cover, in vanilla's own order.
-- DERIVED from REACH_TILES rather than written out, so the two halves of the rule
-- cannot drift: widen the reach and the search widens with it.
--------------------------------------------------------------------------
function Rerail.reachOffsets()
    local out, r = {}, Rerail.REACH_TILES
    for dy = -r, r do
        for dx = -r, r do out[#out + 1] = { dx = dx, dy = dy } end
    end
    return out
end

--------------------------------------------------------------------------
-- claimCap(toolId) -> how many of this tool the wire ever needs to name.
--
-- A CLAIM IS NOT AN INVENTORY. The server only has to see enough to answer the two
-- questions it is asked -- has he got the stage's kit, and which six spikes go into
-- the ties -- so naming a survivor's whole hoard of planks would put an unbounded
-- list on the wire for nothing. The cap is the stage requirement, with ONE exception
-- that is a real rule and not an optimisation: chanceA reads the frog count and pays
-- A_FOUR_FROGS at four, so a fourth frog is worth naming even though four are not
-- required. Derived from the constant, so raising the bonus threshold raises this.
--------------------------------------------------------------------------
function Rerail.claimCap(toolId)
    local t = Rerail.TOOLS[toolId]
    if not t then return 0 end
    local n = num(t.qty, 0)
    if toolId == "frog" and C.A_FOUR_FROGS_AT > n then n = C.A_FOUR_FROGS_AT end
    return n
end

--------------------------------------------------------------------------
-- tally(rows) -> { toolId = n }, the `have` table every other function here takes.
--
-- Rows are { t = toolId, i = itemId }. DEDUPED BY ITEM ID, for the reason the
-- client's own scan is: a vanilla sledgehammer matches both its tag and its type, and
-- counting it twice on a stage that needs two of something is the difference between
-- a refusal and a bar that runs on a toolbox which is not there.
--
-- A row whose `ok` is false is one the server looked for and could not find. It is
-- kept in the list rather than dropped so a caller can SAY how many were missing --
-- "he claimed six spikes and I found four" is a diagnosis and "he is short of spikes"
-- is not.
--------------------------------------------------------------------------
function Rerail.tally(rows)
    local have, seen = {}, {}
    for _, row in ipairs(type(rows) == "table" and rows or {}) do
        local id, tool = row and row.i, row and row.t
        if tool and Rerail.TOOLS[tool] and row.ok ~= false and id ~= nil and not seen[id] then
            seen[id] = true
            have[tool] = (have[tool] or 0) + 1
        end
    end
    return have
end

--------------------------------------------------------------------------
-- refusal(job, ctx) -> nil when a pass may be worked, else the getText key.
--
-- ctx = { reach = bool, have = { toolId = n }, licensed = bool, derailed = bool,
--         busy = bool, inCab = bool, engineOn = bool, driverAboard = bool, pro = bool }
--
-- `inCab` is about THIS worker; `driverAboard` is about the locomotive -- is ANYBODY in
-- her seat. The two are separate because the pull has two roles (see below), and a
-- spotter's own answer to "am I in the cab" is no while the phase is perfectly workable.
--
-- THE ORDER IS THE MESSAGE, and RR_Engine.startRefusal records why that is not
-- fussiness: the first true refusal is the one the driver is told, so putting fuel
-- above OUT OF ORDER would send a worn-out locomotive's driver looking for diesel.
-- Here: whether she is even a candidate, then whether someone else is on her, then
-- whether you can reach her, then the tools, and the licence LAST -- because the
-- licence only bites on the final stage and a man missing both a jack and a licence
-- is short of a jack first.
--
-- NEVER A BARE RETURN. Every refusal names itself. A silent one is what made defect
-- (R) look like a freeze for a whole evening and (AZ) look like a locomotive
-- refusing to shut down.
--------------------------------------------------------------------------
function Rerail.refusal(job, ctx)
    ctx = type(ctx) == "table" and ctx or {}
    if ctx.derailed == false then return "IGUI_RR_Rerail_Reject_NotDerailed" end
    -- `busy` is the crew rule's answer (run 4 #15, Rerail.crewBusy): a KEY when the crew on this
    -- wreck is full; `true` keeps the old generic "someone else is working on her". On the PULL it
    -- is asked further down, after "is anybody in the seat" -- a man alone on the ground is told to
    -- climb in, not that the ground is full.
    local bs = Rerail.stage(Rerail.normalise(job, ctx.pro).stage)
    if type(ctx.busy) == "string" and not (bs and bs.inCab) then return ctx.busy end
    if ctx.busy    == true  then return "IGUI_RR_Rerail_Reject_Busy" end
    if ctx.reach   == false then
        -- THE CAB IS NOT THE HULL FOR A CAR (3f-3, owner in game 2026-09-19: "I am in the cab
        -- and it says get closer"). Reach is measured to the unit being worked on, which for
        -- HER pull is the hull he is sitting in (distance 0) -- but a car is a car-length or
        -- more behind her cab. The man at the controls for a pull does not have to be near
        -- anything but the controls, so the pull, worked from the cab, is exempt; everybody
        -- else, the spotter included, still has to stand at the unit.
        -- ...AND REACH IS THE SPOTTER'S QUESTION ONLY (owner, in game 2026-09-19: hovering the
        -- pull on the ground said "get closer to the car"). On the pull a man is either in the
        -- cab (no reach) or the SPOTTER beside the unit (reach), and he is a spotter only while
        -- somebody else is at the controls. Alone on the ground, the thing to tell him is that
        -- the pull is made from the cab -- the cab branch below says it (NeedCab / NeedLoco).
        local jj = Rerail.normalise(job, ctx.pro)
        local ss = Rerail.stage(jj.stage)
        local pullNoReach = ss and ss.inCab and (ctx.inCab == true or ctx.driverAboard ~= true)
        if not pullNoReach then
            return (ctx.car == true) and "IGUI_RR_Rerail_Reject_TooFarCar" or "IGUI_RR_Rerail_Reject_TooFar"
        end
    end

    local j = Rerail.normalise(job, ctx.pro)
    local miss = Rerail.missingTools(j.stage, ctx.have)
    if #miss > 0 then return miss[1].needKey end

    local s = Rerail.stage(j.stage)

    -- WHERE THE WORKER HAS TO BE, and THE ORDER OF THESE REFUSALS IS A DECISION, not an
    -- accident -- RR_Engine.startRefusal's rule: the first true refusal is the one the
    -- player is told, so telling a man on the ground to start the diesel would send him
    -- looking for a starter he cannot reach.
    --
    -- The four working stages refuse the SEAT, which is defect (AQ) -- servicing is an
    -- outside job, and the driver's seat is the one place a reach test cannot fail. **The
    -- pull is the single exception in the whole mod**, and it is an exception to (AQ)'s
    -- reason rather than to its letter: the pull is not servicing, it is driving. Do not
    -- "harmonise" these two branches.
    --
    -- THE PULL HAS TWO ROLES, AND THAT IS 2026-09-06 (owner). It used to have one: be in
    -- the cab or be refused. On the prototype it is the phase that most needs two people
    -- and they are not both in the cab -- the engineer CANNOT SEE THE WHEEL, so a second
    -- man stands on the ground where he can, and the move goes on his hand signals. So:
    --
    --   in the cab  -- the hands. Licensed, with her diesel turning.
    --   on the ground -- the eyes. No qualification of his own; a spotter needs no
    --                    engineer's certificate. But somebody must be IN the cab, because
    --                    a signalman without an engineer is a man waving at nobody -- and
    --                    without that clause an unlicensed player could work the whole
    --                    pull from the ballast and the licence would gate nothing at all.
    --
    -- WHICH IS WHY `needsLicence` IS ASKED HERE AND NOT ABOVE. It used to be tested for
    -- the whole stage, a few lines up, and that was the same question while only one man
    -- could work the pull. The moment the phase has a ground role, a stage-wide test
    -- demands a locomotive engineer's certificate from the man whose entire job is to
    -- stand clear and watch. The gate is on the ROLE.
    local seated = ctx.inCab == true
    -- THE PULL OF A CAR (3f-3, owner 2026-09-19) is made by a locomotive COUPLED to it, and
    -- the two facts that say so come first: with no locomotive on the car there is nobody to
    -- climb in beside, and a locomotive that is herself off the rails pulls nothing. Only a
    -- CAR's context carries `hasLoco`; hers never does, so her pull reads exactly as it did.
    if s and s.inCab and ctx.car == true then
        if ctx.hasLoco ~= true then return "IGUI_RR_Rerail_Reject_NeedLoco" end
        if ctx.locoDerailed == true then return "IGUI_RR_Rerail_Reject_LocoDerailed" end
    end
    if s and s.inCab then
        if seated then
            if s.needsLicence and ctx.licensed ~= true then
                return "IGUI_RR_Rerail_Reject_NoLicence"
            end
            -- ...and pulling a CAR is train handling (3f-3, owner: "the licence for the
            -- locomotive plus the book about trains") -- RR_Training.mayConsist, the 3c/3e rule
            if ctx.car == true and ctx.consist ~= true then
                return "IGUI_RR_Rerail_Reject_NoConsist"
            end
        else
            -- `NeedCab` is reused deliberately rather than given a key of its own: it says
            -- "the pull is made from the cab - climb in", which is exactly the right advice
            -- to a man working alone, and it never reaches a genuine spotter because his
            -- mate is already in the seat.
            if ctx.driverAboard ~= true then return "IGUI_RR_Rerail_Reject_NeedCab" end
            if type(ctx.busy) == "string" then return ctx.busy end      -- run 4 #15: one spotter
        end
        if s.needsEngine and ctx.engineOn ~= true then
            return "IGUI_RR_Rerail_Reject_NeedEngine"
        end
    elseif seated then
        return "IGUI_RR_Reject_InCab"
    elseif s and s.needsLicence and ctx.licensed ~= true then
        -- No stage but the pull declares a licence today. The branch is kept so that a
        -- LATER stage which does would still be gated, instead of silently free because
        -- the only test lives inside the cab branch above.
        return "IGUI_RR_Rerail_Reject_NoLicence"
    end
    return nil
end

--------------------------------------------------------------------------
-- outcome(before, after, lifted) -> kind, closedStage  (run 4 #17)
-- WHAT JUST HAPPENED TO THE WORK, read off two jobs -- the one definition every signal of this
-- procedure is played from (RR_RerailActions' Work.outcome), the way Ride.startOutcome is the
-- starter's. Singleplayer's bar calls it with what it did; a connected client calls it with the
-- job it had and the job the server's snapshot brought, because there the work moves under the
-- bar (a mate's pass closes the phase, the server rolls the dice) and nobody's perform() runs.
--   "stage", n     -- phase n closed and the next opened
--   "fail_setup"   -- the attempt failed on roll A (the job is back in the skid)
--   "fail_pull"    -- ...on roll B (back to the frogs)
--   "lifted"       -- she (or the car) is back on the rails; `lifted` is the caller's fact
--   nil            -- nothing a worker is told: no change, a pass within a phase, a knock-back
--                     (a shove says its own words, RR_Cuts / `rerailknock`), a job voided
--                     with the wreck still lying
--------------------------------------------------------------------------
function Rerail.outcome(before, after, lifted)
    if not (type(before) == "table" and Rerail.started(before)) then return nil end
    if lifted then return "lifted" end
    if not (type(after) == "table" and Rerail.started(after)) then return nil end
    local b, a = Rerail.normalise(before), Rerail.normalise(after)
    if a.fails > b.fails then
        if b.stage ~= Rerail.FINAL_STAGE then return nil end
        return (a.stage == Rerail.FAIL_POS.setup.stage) and "fail_setup" or "fail_pull"
    end
    if a.stage > b.stage then return "stage", a.stage - 1 end
    return nil
end

--------------------------------------------------------------------------
-- THE CREW ON ONE WRECK (run 4 #15, owner 2026-10-21). Help stays the rule -- two or three men
-- make the work go faster, slice 2's decision -- but it is bounded: on the four working phases
-- no more than CREW_MAX men on one wreck (her or a car), on the PULL the man in the cab and ONE
-- spotter on the ground. The run had three on her pull, two of them watching one wheel.
--
-- WHO COUNTS is decided by the SERVER from what it saw: a man is on the crew while his last
-- banked pass on this wreck is younger than CREW_WINDOW_PASSES of the longest pass of that
-- phase (crewWindowSec -- derived from passMinutes, never written down). A man who walks away
-- frees his place one and a half passes later; a man working steadily banks a pass every pass
-- length and never drops out. The man in the cab is never refused for the crew -- there is one
-- seat. A man already on the crew is never counted against himself.
--
--   crewWindowSec(stage, minutesPerDay, mp)       -> real seconds a pass keeps a man on the crew
--   crewNote(log, id, now, expires, stage, cab)  -- he banked a pass (log is the wreck's)
--   crewActive(log, now)                         -> the live entries {o, s, c}, expired ones dropped
--   crewBusy(job, crew, me, inCab)                -> the refusal key, or nil
--   crewEncode(crew) / crewDecode(s)             -- the wire's string, "oid:stage[c],..."
--------------------------------------------------------------------------
C.CREW_MAX = 3
C.PULL_GROUND_MAX = 1
C.CREW_WINDOW_PASSES = 1.5

function Rerail.crewWindowSec(stageIdx, minutesPerDay, mp)
    local mpd = num(minutesPerDay, 90)
    if mpd <= 0 then mpd = 90 end
    return Rerail.passMinutes(stageIdx, 0, mp) * mpd * 60 / 1440 * C.CREW_WINDOW_PASSES
end

function Rerail.crewNote(log, id, now, expires, stage, cab)
    if type(log) ~= "table" or id == nil then return log end
    log[id] = { o = id, x = num(expires, now), s = num(stage, 1), c = cab == true }
    return log
end

function Rerail.crewActive(log, now, out)
    out = out or {}
    for k = #out, 1, -1 do out[k] = nil end
    if type(log) ~= "table" then return out end
    now = num(now, 0)
    for id, e in pairs(log) do
        if num(e.x, 0) <= now then log[id] = nil else out[#out + 1] = e end
    end
    table.sort(out, function(a, b) return tostring(a.o) < tostring(b.o) end)
    return out
end

function Rerail.crewBusy(job, crew, me, inCab)
    local j = Rerail.normalise(job)
    local s = Rerail.stage(j.stage)
    if type(crew) ~= "table" then return nil end
    if s and s.inCab then
        if inCab == true then return nil end
        local ground = 0
        for _, e in ipairs(crew) do
            if e.o ~= me and not e.c and num(e.s, 0) == j.stage then ground = ground + 1 end
        end
        if ground >= C.PULL_GROUND_MAX then return "IGUI_RR_Rerail_Reject_PullFull" end
        return nil
    end
    local others = 0
    for _, e in ipairs(crew) do
        if e.o ~= me then others = others + 1 end
    end
    if others >= C.CREW_MAX then return "IGUI_RR_Rerail_Reject_CrewFull" end
    return nil
end

function Rerail.crewEncode(crew)
    if type(crew) ~= "table" or #crew == 0 then return nil end
    local parts = {}
    for _, e in ipairs(crew) do
        parts[#parts + 1] = tostring(e.o) .. ":" .. tostring(math.floor(num(e.s, 1))) .. (e.c and "c" or "")
    end
    return table.concat(parts, ",")
end

function Rerail.crewDecode(s)
    local out = {}
    if type(s) ~= "string" then return out end
    for o, st, c in string.gmatch(s, "([^:,]+):(%d+)(c?)") do
        out[#out + 1] = { o = tonumber(o) or o, s = tonumber(st) or 1, c = c == "c" }
    end
    return out
end

--------------------------------------------------------------------------
-- UX. These return DATA, never text: the adapter does getText, so this file stays
-- engine-free and the suite can assert on the numbers.
--
-- labelParts(job, pro) is what the pass bar's label is built from, and it carries
-- the whole map on purpose -- "3/5 . Skidding the truck . pass 5 of 8" answers
-- which stage, how many stages there are, and where inside this one, and it is on
-- screen for all 37 seconds of every pass, which is also the answer to "has the
-- game frozen".
--------------------------------------------------------------------------
function Rerail.labelParts(job, pro)
    local j = Rerail.normalise(job, pro)
    local s = Rerail.stage(j.stage)
    local need = Rerail.stagePasses(j.stage, pro, j.kind)
    return {
        stage      = j.stage,
        stages     = #Rerail.STAGES,
        stageId    = s and s.id or nil,
        labelKey   = s and s.labelKey or nil,
        pass       = math.min(j.pass + 1, need),   -- the pass being worked, 1-based
        passes     = need,
        final      = j.stage >= #Rerail.STAGES,
        fails      = j.fails,
    }
end

--------------------------------------------------------------------------
-- progress(job, pro) -> 0..1 over the WHOLE job. The pass bar is vanilla's and
-- knows only about the pass; this is what any readout of the job itself uses.
--------------------------------------------------------------------------
function Rerail.progress(job, pro)
    local total = Rerail.totalPasses(pro, type(job) == "table" and job.kind or nil)
    if total <= 0 then return 0 end
    return clamp((total - Rerail.remainingPasses(job, pro)) / total, 0, 1)
end

--------------------------------------------------------------------------
-- outline(job, pro) -> one row per stage, for the context-menu tooltip that is the
-- player's map of the whole process:
--   { { stage = 1, labelKey = ..., state = "done"|"current"|"todo",
--       pass = k, passes = m, final = bool }, ... }
--
-- This is the surface that answers "which stage is the last" and "am I lost", and
-- it costs one tooltip because there is no room for a bespoke panel and none is
-- wanted.
--------------------------------------------------------------------------
function Rerail.outline(job, pro)
    local j = Rerail.normalise(job, pro)
    local out = {}
    for i, s in ipairs(Rerail.STAGES) do
        local need = Rerail.stagePasses(i, pro, j.kind)
        local state = (i < j.stage) and "done" or (i == j.stage and "current" or "todo")
        out[i] = {
            stage = i, stageId = s.id, labelKey = s.labelKey,
            state = state,
            pass  = (state == "done") and need or ((state == "current") and j.pass or 0),
            passes = need,
            final = (i == #Rerail.STAGES),
        }
    end
    return out
end

RR = RR or {}
RR.Rerail = Rerail

return Rerail
