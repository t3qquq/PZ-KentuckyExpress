--***********************************************************************
-- Railroader / RR_Repair  -- what it takes to put condition back INTO a locomotive.
--
-- PURE LUA, NO ENGINE DEPENDENCIES -- unit-tested in a bare interpreter
-- (tests/run_tests.lua). Two adapters fill the same descriptor table and ask the
-- same questions of this file: the client (RR_ServiceActions / RR_DieselFluidBridge)
-- and the server (RR_ServerTrain.service, op = "repair"). That is the whole point of
-- the module: the ONE defect this mechanic arrived with was the two ends disagreeing
-- about what a wrench is -- the option was offered, the five-minute bar ran, and the
-- refusal came at the end of it. A rule with two copies has two values.
--
-- WHY REPAIR EXISTS AT ALL, since this project shipped for a year without it and the
-- player's notebook said so in as many words. It is RailroaderMP's mechanic, adopted
-- for BOTH modes (docs/MULTIPLAYER_ORIGIN.md §9, owner 2026-08-10): a divergent
-- ruleset is worse than either rule, and the argument that produced it on a server --
-- one mistake permanently bricking the only locomotive anyone has -- reads exactly
-- the same way alone, where she is the only locomotive you have FOUND.
--
-- TWO METHODS, AND THE SECOND IS DELIBERATELY WORSE ON EVERY AXIS.
--
--   wrench  +0.05 a pass, no ceiling. 20 passes from a dead locomotive to a sound
--           one, 1 point off the tool each time; a Base.Wrench has ConditionMax 9,
--           so that is three wrenches and 1 h 40 min of game time.
--   tape    +0.005 a pass, and it REFUSES above TAPE_CEILING. Base.DuctTape is a
--           drainable at UseDelta 0.25 -- four applications a roll -- so the honest
--           headline is five rolls to reach the ceiling and fifty to do what the
--           wrench does. That is the joke (idea: *finik*), and it needs no explaining.
--
-- The tape is not ONLY a joke, and that half costs nothing. `condition 0` is the
-- OUT OF ORDER lock and ANY non-zero value lifts it, so the first strip of tape is
-- what moves a dead locomotive when there is no wrench for twenty miles. The ceiling
-- is what stops that becoming a grind: it kills the degenerate path explicitly rather
-- than by boredom, it gives the mechanic a role ("limp to the depot") instead of a
-- worse duplicate of the wrench, and it agrees with the fact the joke rests on --
-- tape fixes wiring, not a cylinder block. Owner set it at 0.10 (2026-08-15).
--
-- What 0.10 buys, read off RR_Engine rather than asserted here: `tractionMult` is
-- ~0.80 there (she pulls, badly) and `stallChanceUp` is (STALL_AT 0.25 - 0.10) * 0.60
-- = 9 % per throttle-up. So a taped locomotive genuinely limps and genuinely stalls,
-- which is the behaviour the ceiling was chosen to produce. Nothing here reads those
-- curves -- stating the consequence is not the same as owning it.
--
-- A CAR IS REPAIRED WITH THE WRENCH AND NOT WITH THE TAPE (Task 3.B-2 part 2, owner
-- 2026-09-17). A car's condition (RR_Cars, `u.condition`) is debited by the strikes it
-- makes exactly as hers is, and at 0 the car is DEAD and holds the train the way OUT OF
-- ORDER holds her. The wrench puts it back at the same +0.05 a pass and the same point off
-- the tool; the tape REFUSES on a car outright -- not a lower ceiling, a refusal -- because
-- the joke it rests on (tape fixes wiring, not a cylinder block) has nothing to fix on a
-- box with no wiring, and a second limp-home path on a car would only move the grind. So a
-- method row carries `car = true|false` and every text key twice, once per target, and
-- `plan` takes the TARGET as its fourth argument. It is a property of the METHOD, in this
-- table, so the menu that greys the entry and the action that refuses at the end of a bar
-- read the same line -- the defect this file exists to prevent, in a new mechanic.
--
-- NEITHER METHOD ASKS FOR ANYTHING ELSE (owner): not a standstill, not a shut-down
-- engine, not a depot, not the licence, not a level of Mechanics, and neither gives
-- XP. Vanilla's own engine repair wants a skill level and eats EngineParts; ours does
-- not, because the thing being recovered is the only locomotive in the world and a
-- second gate on it is a second way to be permanently stuck.
--***********************************************************************

local Repair = {}

local function clamp(x, lo, hi)
    if x < lo then return lo elseif x > hi then return hi else return x end
end

-- Condition is a 0..1 scalar and both gains are small; comparisons against a ceiling
-- need a tolerance or a locomotive sitting at exactly the ceiling reads as 1e-16 below
-- it and the option comes back for one more useless pass.
local EPS = 1e-6

--------------------------------------------------------------------------
-- THE METHOD TABLE. One row per way of putting condition back.
--
--   gain      condition added per completed pass (clamped at `ceiling`).
--   ceiling   the highest condition this method will work up to. 1.0 = no ceiling.
--   maxTime   the progress bar, in the units ISBaseTimedAction counts -- 300 is
--             about 1.7 in-game minutes on Apocalypse -- and is exactly what vanilla's own
--             ISRepairEngine takes. NOT five: maxTime units are 1/48 of a real second,
--             so a game minute is `2 * MinutesPerDay` of them (90 by default, 60 on
--             Six Months Later). See RR_Rerail.maxTime, which does the conversion
--             properly because it has to express HOURS
--             (ISVehicleMechanics.onRepairEngine passes `time = 300`). BOTH methods
--             use it: the tape is worse in what it gives, never in what it costs, so
--             the comparison a player makes is about the result and not the wait.
--   tag       the ItemTag CONSTANT NAME the adapter resolves (ItemTag[tag]). Kept as
--             a string because this file may not touch the engine -- and because the
--             constant is `WRENCH`, not `Wrench`, which is precisely how the version
--             we inherited ended up with a dead tag branch (see `qualifies`).
--   types     the concrete fullTypes, used when the tag is unavailable AND as the
--             canonical answer to "what is this, in a sentence". For the tape it is
--             the whole rule: `base:tape` also carries Scotchtape, which is a plain
--             base:normal item with no uses to spend, so the tag would admit an item
--             this mechanic cannot charge.
--   wears     "condition" -> one point off the tool (a Wrench has ConditionMax 9);
--             "uses"      -> one drainable use (DuctTape UseDelta 0.25 => 4 a roll).
--   workSound the BED -- the noise the job makes FOR ITS DURATION, started with the
--             bar and stopped with it (owner, 2026-09-17: the repair was silent from
--             the first frame to the last). Vanilla's own split, written down in
--             `scripts/generated/timedactions.txt` as `sound =` against
--             `completionSound =`, and machine-checked in the suite: a bed must be
--             one of vanilla's BEDS. `RepairWithWrench` is the Wrench tool's sound in
--             ISMoveableDefinitions and what ISPlumbItem runs under a wrench job; the
--             tape has NO bed, as vanilla's own ISFixAction has none -- the tape's
--             sound IS its completion.
--   doneSound the CUE at the end of a pass that took -- a one-shot, fired and never
--             stopped, so it may NOT be a bed (RR_RerailActions.cue carries the
--             incident that rule is written on). For the wrench it is one of
--             vanilla's own completionSounds; for the tape it is `FixWithTape`, the
--             one sound vanilla plays on a SUCCESSFUL car repair (FixingManager
--             .fixItem -> useFixer, on a duct-tape fixer, never stopped) -- the
--             player already knows exactly what it means.
--   The failure cue is shared and is Repair.FAIL_SOUND below. Both are played by the
--   adapters through RR_Sound.cue: local player only, UI volume, no world noise.
--------------------------------------------------------------------------
Repair.METHODS = {
    {
        id      = "wrench",
        gain    = 0.05,
        ceiling = 1.0,
        maxTime = 300,
        tag     = "WRENCH",                              -- = { Wrench, Ratchet }
        types   = { "Base.Wrench", "Base.Ratchet" },
        wears   = "condition",
        workSound = "RepairWithWrench",                  -- the bed: vanilla's wrench job
        doneSound = "BuildMetalStructureSmall",          -- the cue: a vanilla completionSound
        optionKey = "IGUI_RR_RepairOption",
        needKey   = "IGUI_RR_WrenchRequired",
        doneKey   = "IGUI_RR_Repaired",
        missKey   = "IGUI_RR_Reject_Wrench",
        spentKey  = "IGUI_RR_Reject_WrenchBroken",
        fullKey   = "IGUI_RR_LocoServiced",
        -- the same job on a CAR (3.B-2 part 2): allowed, its own three texts
        car           = true,
        carOptionKey  = "IGUI_RR_RepairCarOption",
        carDoneKey    = "IGUI_RR_CarRepaired",
        carFullKey    = "IGUI_RR_CarServiced",
    },
    {
        id      = "tape",
        gain    = 0.005,
        ceiling = 0.10,
        maxTime = 300,
        tag     = nil,                                   -- deliberately type-only
        types   = { "Base.DuctTape" },
        wears   = "uses",
        workSound = nil,                                 -- no bed, as vanilla's tape fix has none
        doneSound = "FixWithTape",                       -- vanilla's own successful tape repair
        optionKey = "IGUI_RR_TapeOption",
        needKey   = "IGUI_RR_TapeRequired",
        doneKey   = "IGUI_RR_Taped",
        missKey   = "IGUI_RR_Reject_Tape",
        spentKey  = "IGUI_RR_Reject_TapeEmpty",
        fullKey   = "IGUI_RR_Reject_TapeCeiling",
        -- on a CAR: refused outright (owner, 2026-09-17: wrench only), and NOT OFFERED -- the
        -- menu skips a row with car = false, so it has no car option text; carRefuseKey is what
        -- plan() answers if a tape action reaches a car by any other route
        car           = false,
        carRefuseKey  = "IGUI_RR_Reject_TapeCar",
        carDoneKey    = "IGUI_RR_Taped",                 -- unreachable; kept so key() never answers nil
        carFullKey    = "IGUI_RR_Reject_TapeCar",
    },
}

-- The two things a repair can be aimed at. `plan`'s fourth argument; nil reads as the
-- locomotive, so every caller written before 3.B-2 part 2 asks exactly what it asked.
Repair.TARGET_LOCO = "loco"
Repair.TARGET_CAR  = "car"

--------------------------------------------------------------------------
-- FAIL_SOUND: the cue for a pass that did NOT take -- the plan refused at the end of
-- the bar (the tape above its ceiling, a wrench that broke in his hands). Vanilla's
-- own: FixingManager.fixItem plays it on a failed repair and never stops it. The same
-- clip RR_RerailActions.SND_FAIL uses, on purpose -- one failure sound for every job
-- on this locomotive.
--------------------------------------------------------------------------
Repair.FAIL_SOUND = "FixingItemFailed"

--------------------------------------------------------------------------
-- method(id) -> the row, or nil. Also accepts a row (idempotent), so an adapter
-- that already has one does not have to care which it is holding.
--------------------------------------------------------------------------
function Repair.method(id)
    if type(id) == "table" then return id end
    for _, m in ipairs(Repair.METHODS) do
        if m.id == id then return m end
    end
    return nil
end

--------------------------------------------------------------------------
-- ids() -> { "wrench", "tape" } in table order. The menu builds its entries from
-- this, so adding a third method is one row above and nothing else.
--------------------------------------------------------------------------
function Repair.ids()
    local out = {}
    for _, m in ipairs(Repair.METHODS) do out[#out + 1] = m.id end
    return out
end

--------------------------------------------------------------------------
-- qualifies(methodId, desc) -> true/false
--
-- `desc` is what BOTH adapters build from one inventory item, and building it is
-- the only engine work either of them does on this question:
--     { fullType = "Base.Wrench", tagged = true, broken = false, empty = false }
--   fullType  InventoryItem:getFullType()
--   tagged    InventoryItem:hasTag(ItemTag[m.tag]) -- nil/false when the method has
--             no tag or the constant could not be resolved
--   broken    InventoryItem:isBroken()
--   empty     a drainable with no uses left
--
-- The tag is an OR over the type list, not a replacement for it: a modded wrench
-- carrying base:wrench is a wrench, and Base.Wrench is a wrench whether or not the
-- constant resolved. That belt-and-braces is not fastidiousness -- the code this
-- replaces tested `ItemTag.Wrench`, which is nil in Lua (the field is `WRENCH`,
-- verified in the shipped 42.20.2 jar, not only in the decompile), so its tag branch
-- never fired and the two ends of the mechanic agreed by accident rather than by
-- rule. Then they were one modded wrench away from disagreeing.
--
-- BROKEN AND EMPTY ARE REFUSALS HERE, NOT ELSEWHERE. Vanilla does not destroy a
-- worn-out tool: InventoryItem.setCondition(0) sets `broken` and plays the break
-- sound and the item stays in the bag; every vanilla consumer filters it with
-- isBroken() instead (ISVehicleMechanics.lua:10 is the predicate the vehicle
-- mechanics panel uses). So a broken wrench must stop QUALIFYING -- otherwise the
-- option keeps being offered, the bar keeps running and the refusal keeps arriving,
-- which is the same five wasted minutes the tool-set defect produced.
--------------------------------------------------------------------------
function Repair.qualifies(methodId, desc)
    local m = Repair.method(methodId)
    if not (m and type(desc) == "table") then return false end
    if desc.broken then return false end
    if desc.empty then return false end
    if m.tag and desc.tagged then return true end
    local ft = desc.fullType
    if type(ft) ~= "string" then return false end
    for _, t in ipairs(m.types) do
        if t == ft then return true end
    end
    return false
end

--------------------------------------------------------------------------
-- toolRefusal(methodId, desc) -> nil when the tool is usable, else the getText key
-- naming the problem. Separated from `qualifies` because the menu wants a boolean
-- and the server wants a reason, and deriving one from the other at two call sites
-- is how they drift.
--------------------------------------------------------------------------
function Repair.toolRefusal(methodId, desc)
    local m = Repair.method(methodId)
    if not m then return "IGUI_RR_Reject_Unknown" end
    if type(desc) ~= "table" then return m.missKey end
    if desc.broken or desc.empty then return m.spentKey end
    if not Repair.qualifies(m, desc) then return m.missKey end
    return nil
end

--------------------------------------------------------------------------
-- allowedOn(methodId, target) -> true when the method may be used on that target at all.
-- The locomotive takes every method; a car takes the ones whose row says `car = true`.
--------------------------------------------------------------------------
function Repair.allowedOn(methodId, target)
    local m = Repair.method(methodId)
    if not m then return false end
    if target ~= Repair.TARGET_CAR then return true end
    return m.car == true
end

--------------------------------------------------------------------------
-- key(methodId, which, target) -> the getText key for `which` ("option" | "done" | "full" |
-- "need") on that target. The menu and the action both ask here, so a car's entry cannot
-- read "Repair locomotive" over a car and its halo cannot say "Locomotive repaired" about a
-- box. `need` (the tool is missing) is the same text whatever the target: it is about the
-- bag, not the thing being repaired.
--------------------------------------------------------------------------
function Repair.key(methodId, which, target)
    local m = Repair.method(methodId)
    if not m then return "IGUI_RR_Reject_Unknown" end
    local car = (target == Repair.TARGET_CAR)
    if which == "option" then return (car and m.carOptionKey) or m.optionKey end
    if which == "done"   then return car and m.carDoneKey   or m.doneKey   end
    if which == "full"   then return car and m.carFullKey   or m.fullKey   end
    if which == "need"   then return m.needKey end
    return "IGUI_RR_Reject_Unknown"
end

--------------------------------------------------------------------------
-- HOW A CONDITION IS SHOWN TO THE PLAYER (Task 3.B-2 part 2, owner 2026-09-17: *"как у
-- частей машины, в %"*). Vanilla's vehicle mechanics panel draws a part as a WHOLE percent,
-- "(75%)", in a colour interpolated linearly from the player's BAD highlight colour at 0 to
-- the GOOD one at 100 (ISVehicleMechanics:getConditionRGB, `colorB:interp(colorG, c/100)`),
-- and the translations write it `%1%%` (IGUI_Generator_Condition). These two are that rule,
-- pure: the adapter reads the two colours out of getCore() -- which is what makes them follow
-- the player's own colour-blind settings -- and hands them in.
--------------------------------------------------------------------------
-- percent(condition) -> 0..100, a whole number, rounded to nearest (0.25 -> 25).
function Repair.percent(condition)
    local c = clamp(tonumber(condition) or 0, 0, 1)
    return math.floor(c * 100 + 0.5)
end

-- conditionRGB(pct, bad, good) -> r, g, b : vanilla's interpolation, bad at 0, good at 100.
-- `bad` / `good` are {r=, g=, b=}; missing ones fall back to red / green.
function Repair.conditionRGB(pct, bad, good)
    bad  = bad  or { r = 1.0, g = 0.2, b = 0.2 }
    good = good or { r = 0.2, g = 1.0, b = 0.2 }
    local t = clamp((tonumber(pct) or 0) / 100, 0, 1)
    return bad.r + (good.r - bad.r) * t, bad.g + (good.g - bad.g) * t, bad.b + (good.b - bad.b) * t
end

--------------------------------------------------------------------------
-- ceilingOf(methodId) -> the highest condition this method reaches.
--------------------------------------------------------------------------
function Repair.ceilingOf(methodId)
    local m = Repair.method(methodId)
    return m and m.ceiling or 1.0
end

--------------------------------------------------------------------------
-- wouldHelp(methodId, condition) -> true if a pass would move the needle.
-- The menu greys on this; the server refuses on it. `condition` at or above the
-- method's ceiling is the ONE refusal that is about the locomotive rather than the
-- tool, which is why it carries its own key per method: at the wrench's ceiling she
-- is serviced, at the tape's she is not -- she is as far as tape goes.
--------------------------------------------------------------------------
function Repair.wouldHelp(methodId, condition)
    local m = Repair.method(methodId)
    if not m then return false end
    return (tonumber(condition) or 0) < m.ceiling - EPS
end

--------------------------------------------------------------------------
-- plan(methodId, condition, desc, target) -> {
--     ok         true when the pass may be applied
--     reason     nil, or the getText key saying why not
--     from, to   the condition before and after (to == from when refused)
--     gain       to - from
--     wears      "condition" | "uses", so the adapter knows which way to charge
--                the tool WITHOUT a second copy of the method table
-- }
--
-- The whole transaction in one pure call. Both adapters run it and then do exactly
-- two engine things with the answer: write `to` onto the record, and charge the tool.
-- `target` (Repair.TARGET_LOCO / TARGET_CAR, nil = the locomotive) is asked FIRST: a
-- method the target does not take is refused before the tool is even looked at, with the
-- method's own `carRefuseKey`, so the player is told "not with tape" and not "no tape".
--------------------------------------------------------------------------
function Repair.plan(methodId, condition, desc, target)
    local m = Repair.method(methodId)
    local from = clamp(tonumber(condition) or 0, 0, 1)
    if not m then
        return { ok = false, reason = "IGUI_RR_Reject_Unknown", from = from, to = from, gain = 0 }
    end
    if not Repair.allowedOn(m, target) then
        return { ok = false, reason = m.carRefuseKey or "IGUI_RR_Reject_Unknown", from = from, to = from,
                 gain = 0, wears = m.wears }
    end
    local toolWhy = Repair.toolRefusal(m, desc)
    if toolWhy then
        return { ok = false, reason = toolWhy, from = from, to = from, gain = 0, wears = m.wears }
    end
    if not Repair.wouldHelp(m, from) then
        -- the target's own text: 'she is sound' over a car sends him back to the locomotive
        return { ok = false, reason = Repair.key(m, "full", target), from = from, to = from, gain = 0, wears = m.wears }
    end
    local to = clamp(from + m.gain, 0, m.ceiling)
    return { ok = true, reason = nil, from = from, to = to, gain = to - from, wears = m.wears }
end

--------------------------------------------------------------------------
-- passes(methodId, from, to) -> how many completed passes it takes to go from one
-- condition to another with this method, `to` defaulting to the method's ceiling.
-- Not used by the game: it is what the tests and the documentation are written
-- against, so the headline numbers in the notebook, the changelog and the store page
-- come out of the same table the mechanic runs on. Twenty for the wrench from zero;
-- twenty for the tape to its ceiling, which is five rolls.
--------------------------------------------------------------------------
function Repair.passes(methodId, from, to)
    local m = Repair.method(methodId)
    if not m then return 0 end
    local a = clamp(tonumber(from) or 0, 0, 1)
    local b = clamp(tonumber(to) or m.ceiling, 0, m.ceiling)
    if b <= a + EPS then return 0 end
    return math.ceil((b - a) / m.gain - EPS)
end

--------------------------------------------------------------------------
-- THE SKILL LADDERS (docs/REPAIR_DESIGN.md, owner decisions 2026-09-19). Step 1 of that
-- design: the pure rule only. Nothing below is read by an adapter yet -- the wrench/tape
-- mechanic above stays live until step 3 wires these in, and then its rows move onto them.
--
-- A NODE is what a pass repairs: "engine" (a locomotive's diesel) or "frame" (a
-- locomotive's running gear and carbody, and the whole of a car). Each node has a
-- LADDER: the skill level a character holds sets the CEILING he can repair it up to.
--
--   engine, by Mechanics      0 -> 10 %  1 -> 25 %  2 -> 50 %  3 -> 75 %  4 -> 90 %  5 -> 100 %
--   frame,  by MetalWelding   0 -> 10 %  1 -> 50 %  2 -> 75 %  3 -> 100 %   (and Mechanics >= 1
--                             on every rung -- variant B: the MetalWelding-0 rung exists so a
--                             dead frame is never a dead end, only a lesson on ordinary cars)
--
-- A PASS consumes its material whatever happens (D6, vanilla FixingManager.fixItem runs
-- useFixer after the success/fail branch). It FAILS with
--     p = FAIL.BASE - FAIL.STEP x (skill - tier),   floor 0
-- where `tier` is the rung the node's condition is IN (the lowest level whose ceiling it
-- is still below): working at the edge of your skill is the risky work, below it is safe.
-- BASE 15 % (D13): 15 / 10 / 5 / 0 % at a surplus of 0 / 1 / 2 / 3+. Vanilla's own base is
-- 3 %, under which a Railroader taking an engine 0 -> 50 % expects 0.24 failures in 16
-- passes -- failure on paper only; at 15 % it is ~1.9, about two extra engine parts. Not
-- taken from vanilla: its +2 % per earlier repair (our node is repaired dozens of times) and
-- its -1 condition on a failure (D10).
-- On SUCCESS the node gains GAIN.base + GAIN.step x skill (skill capped at the ladder's top
-- rung) and each skill in `xp` gets XP_MIN..XP_MAX -- vanilla's Rand(3, 6) per fixer skill.
-- A failure pays no XP, as in vanilla.
--------------------------------------------------------------------------
Repair.NODE_ENGINE = "engine"
Repair.NODE_FRAME  = "frame"

Repair.LADDERS = {
    engine = {
        skill    = "Mechanics",
        ceilings = { 0.10, 0.25, 0.50, 0.75, 0.90, 1.00 },   -- [level + 1]
        needs    = nil,
        gainBase = 0.02, gainStep = 0.006,                    -- 0.020 .. 0.050
        xp       = { "Mechanics" },
        -- the bar: vanilla's engine repair (ISRepairEngine: time 300, VehicleWorkOnMid, the
        -- wrench job's bed); the cue is the M6 wrench's, a vanilla completionSound
        maxTime  = 300, anim = "VehicleWorkOnMid", metabolics = "MediumWork",
        workSound = "RepairWithWrench", doneSound = "BuildMetalStructureSmall",
        optionKey = "IGUI_RR_RepairEngineOption", doneKey = "IGUI_RR_EngineRepaired",
        soundKey  = "IGUI_RR_EngineSound",
    },
    frame = {
        skill    = "MetalWelding",
        ceilings = { 0.10, 0.50, 0.75, 1.00 },
        needs    = { skill = "Mechanics", level = 1 },
        gainBase = 0.03, gainStep = 0.01,                     -- 0.030 .. 0.060
        xp       = { "MetalWelding", "Mechanics" },
        -- the bar: vanilla's metal-structure weld (timedactions.txt BuildMetalStructureMedium:
        -- actionAnim BlowTorch, sound BlowTorch, completionSound BuildMetalStructureMedium)
        maxTime  = 300, anim = "BlowTorch", metabolics = "HeavyWork",
        workSound = "BlowTorch", doneSound = "BuildMetalStructureMedium",
        optionKey = "IGUI_RR_WeldFrameOption", doneKey = "IGUI_RR_FrameWelded",
        soundKey  = "IGUI_RR_FrameSound",
    },
}

Repair.FAIL   = { BASE = 0.15, STEP = 0.05 }
Repair.XP_MIN = 3
Repair.XP_MAX = 5

-- What a pass spends, as data for the adapters (step 3/4). `alternatives` are OR'd, each a
-- list of { type, n } AND'd. Tool rows name ItemTag CONSTANTS (resolved by the adapter as
-- ItemTag[tag]), verified in 42.20: WRENCH, BLOW_TORCH, WELDING_MASK -- the last is carried by
-- both Base.WeldingMask and Base.Glasses_OldWeldingGoggles (D5), so the goggles need no rule.
Repair.MATERIALS = {
    engine = {
        alternatives = { { { type = "Base.EngineParts", n = 1 } } },
        tool         = { tag = "WRENCH", types = { "Base.Wrench", "Base.Ratchet" }, wears = "condition" },
    },
    frame = {
        alternatives = { { { type = "Base.SheetMetal", n = 1 } },
                         { { type = "Base.SmallSheetMetal", n = 2 } } },   -- vanilla's own ratio
        tool         = { tag = "BLOW_TORCH", types = { "Base.BlowTorch" }, wears = "uses", uses = 2 },
        kept         = { tag = "WELDING_MASK", types = { "Base.WeldingMask", "Base.Glasses_OldWeldingGoggles" } },
    },
}

local function lvl(levels, name)
    local v = type(levels) == "table" and tonumber(levels[name]) or 0
    if not v or v ~= v or v < 0 then return 0 end
    return math.floor(v)
end

-- ladder(node) -> the row, or nil
function Repair.ladder(node)
    return Repair.LADDERS[node]
end

-- ceilingFor(node, levels) -> ceiling, needs
--   `levels` is { Mechanics = n, MetalWelding = n, ... } -- whatever the adapter read off the
--   character. Returns 0 plus the unmet prerequisite { skill, level } when there is one.
function Repair.ceilingFor(node, levels)
    local L = Repair.LADDERS[node]
    if not L then return 0 end
    if L.needs and lvl(levels, L.needs.skill) < L.needs.level then return 0, L.needs end
    local k = math.min(lvl(levels, L.skill), #L.ceilings - 1)
    return L.ceilings[k + 1], nil
end

-- tierLevel(node, condition) -> the skill level of the rung `condition` is in, or nil when the
-- node is sound. A node at exactly a ceiling is in the NEXT rung (0.10 on the engine is rung 1).
function Repair.tierLevel(node, condition)
    local L = Repair.LADDERS[node]
    if not L then return nil end
    local c = clamp(tonumber(condition) or 0, 0, 1)
    for i, ceil in ipairs(L.ceilings) do
        if c < ceil - EPS then return i - 1 end
    end
    return nil
end

-- failChance(node, condition, levels) -> 0..1
function Repair.failChance(node, condition, levels)
    local L = Repair.LADDERS[node]
    local tier = Repair.tierLevel(node, condition)
    if not (L and tier) then return 0 end
    return clamp(Repair.FAIL.BASE - Repair.FAIL.STEP * (lvl(levels, L.skill) - tier), 0, 1)
end

-- gainFor(node, levels) -> what one successful pass adds
function Repair.gainFor(node, levels)
    local L = Repair.LADDERS[node]
    if not L then return 0 end
    local k = math.min(lvl(levels, L.skill), #L.ceilings - 1)
    return L.gainBase + L.gainStep * k
end

-- passRefusal(node, condition, levels) -> nil when a pass may be made, else reason, need
--   "unknown"  no such node
--   "sound"    the node is at 1.0 -- nothing to repair
--   "prereq"   a prerequisite skill is missing (need = { skill, level })
--   "skill"    the node is at or above this character's ceiling (need = the level of the
--              rung it is in, i.e. what he must reach to go on)
function Repair.passRefusal(node, condition, levels)
    local L = Repair.LADDERS[node]
    if not L then return "unknown" end
    local c = clamp(tonumber(condition) or 0, 0, 1)
    local tier = Repair.tierLevel(node, c)
    if not tier then return "sound" end
    local ceil, needs = Repair.ceilingFor(node, levels)
    if needs then return "prereq", { skill = needs.skill, level = needs.level } end
    if c >= ceil - EPS then return "skill", { skill = L.skill, level = tier } end
    return nil
end

-- passOutcome(node, condition, levels, failRoll) -> {
--     ok        false when the pass may not be made at all (then `reason`, `need`)
--     success   the roll: failRoll (uniform 0..1, the adapter's ZombRandFloat) >= failChance
--     from, to  condition before and after (to == from on a failure)
--     p         the failure chance that was rolled against
--     xp        the skills to pay XP_MIN..XP_MAX each, empty on a failure
-- }
-- One call for the whole transaction, so the client's bar and the server's authority cannot
-- disagree about a pass -- the reason RR_Repair exists.
function Repair.passOutcome(node, condition, levels, failRoll)
    local from = clamp(tonumber(condition) or 0, 0, 1)
    local why, need = Repair.passRefusal(node, from, levels)
    if why then
        return { ok = false, reason = why, need = need, success = false, from = from, to = from, p = 0, xp = {} }
    end
    local L = Repair.LADDERS[node]
    local p = Repair.failChance(node, from, levels)
    local roll = tonumber(failRoll) or 0
    if roll < p then
        return { ok = true, success = false, from = from, to = from, p = p, xp = {} }
    end
    local ceil = Repair.ceilingFor(node, levels)
    local to = clamp(from + Repair.gainFor(node, levels), 0, ceil)
    local xp = {}
    for i, s in ipairs(L.xp) do xp[i] = s end
    return { ok = true, success = true, from = from, to = to, p = p, xp = xp }
end

--------------------------------------------------------------------------
-- THE KIT (step 3/4). What the character is carrying, described by the adapter -- the only
-- engine work on this question -- so the menu, the bar and (step 5) the server read ONE rule:
--   kit = { tool = <a qualifying tool is in the bag>,   -- a wrench; a torch with >= uses left
--           kept = <the kept item is in the bag>,        -- the welding mask/goggles (nil = not needed)
--           have = { ["Base.EngineParts"] = n, ... } }   -- counts of every material type
--------------------------------------------------------------------------
-- pickAlternative(node, have) -> the index of the first material alternative the bag covers,
-- or nil. First in table order, so a whole SheetMetal is spent before two small ones.
function Repair.pickAlternative(node, have)
    local M = Repair.MATERIALS[node]
    if not M then return nil end
    have = type(have) == "table" and have or {}
    for i, alt in ipairs(M.alternatives) do
        local ok = true
        for _, row in ipairs(alt) do
            if (tonumber(have[row.type]) or 0) < row.n then ok = false; break end
        end
        if ok then return i end
    end
    return nil
end

-- kitRefusal(node, kit) -> nil | "tool" | "kept" | "material"
function Repair.kitRefusal(node, kit)
    local M = Repair.MATERIALS[node]
    if not M then return "tool" end
    kit = type(kit) == "table" and kit or {}
    if not kit.tool then return "tool" end
    if M.kept and not kit.kept then return "kept" end
    if not Repair.pickAlternative(node, kit.have) then return "material" end
    return nil
end

-- nodeRefusal(node, condition, levels, kit) -> nil when the entry is live, else reason, need.
-- Order: the NODE (sound), then the MAN (prerequisite, skill), then the BAG (tool, kept,
-- material) -- the first true refusal is the one the greyed entry names.
function Repair.nodeRefusal(node, condition, levels, kit)
    local why, need = Repair.passRefusal(node, condition, levels)
    if why then return why, need end
    local k = Repair.kitRefusal(node, kit)
    if k then return k end
    return nil
end

-- requirementRows(node, condition, levels, kit) -> the rows of the entry's tooltip, in
-- vanilla's own idiom (ISVehicleMechanics: "Mechanics 2/3", "Engine Parts 0/1", red/green):
--   { kind = "skill", skill = "Mechanics", have = 2, need = 3, ok = false }
--   { kind = "tool",  types = {...}, ok = true }        { kind = "kept", types = {...}, ok = true }
--   { kind = "item",  type = "Base.EngineParts", have = 0, need = 1, ok = false }
--   { kind = "chance", success = 0.85 }                  -- only when a pass may be made
function Repair.requirementRows(node, condition, levels, kit)
    local L, M = Repair.LADDERS[node], Repair.MATERIALS[node]
    local rows = {}
    if not (L and M) then return rows end
    kit = type(kit) == "table" and kit or {}
    if L.needs then
        local h = lvl(levels, L.needs.skill)
        rows[#rows + 1] = { kind = "skill", skill = L.needs.skill, have = h, need = L.needs.level, ok = h >= L.needs.level }
    end
    local tier = Repair.tierLevel(node, condition)
    if tier then
        local h = lvl(levels, L.skill)
        rows[#rows + 1] = { kind = "skill", skill = L.skill, have = h, need = tier, ok = h >= tier }
    end
    rows[#rows + 1] = { kind = "tool", types = M.tool.types, ok = kit.tool and true or false }
    if M.kept then rows[#rows + 1] = { kind = "kept", types = M.kept.types, ok = kit.kept and true or false } end
    local alt = M.alternatives[Repair.pickAlternative(node, kit.have) or 1]
    local have = type(kit.have) == "table" and kit.have or {}
    for _, row in ipairs(alt) do
        local h = tonumber(have[row.type]) or 0
        rows[#rows + 1] = { kind = "item", type = row.type, have = h, need = row.n, ok = h >= row.n }
    end
    if not Repair.nodeRefusal(node, condition, levels, kit) then
        rows[#rows + 1] = { kind = "chance", success = 1 - Repair.failChance(node, condition, levels) }
    end
    return rows
end

-- jobCost(node, from, to, levels) -> passes, expectedFails
-- What a job costs this character: successful passes to go from `from` to `to` (default his
-- ceiling), and the failures he should expect on the way (sum of p / (1 - p) per pass). Not
-- used by the game -- it is what the tests and the design doc's cost table are written
-- against, so the numbers a player is told come out of the table the mechanic runs on.
function Repair.jobCost(node, from, to, levels)
    local L = Repair.LADDERS[node]
    if not L then return 0, 0 end
    local ceil = Repair.ceilingFor(node, levels)
    local c = clamp(tonumber(from) or 0, 0, 1)
    local goal = math.min(clamp(tonumber(to) or ceil, 0, 1), ceil)
    local g = Repair.gainFor(node, levels)
    local passes, fails = 0, 0
    while c < goal - EPS and passes < 1000 do
        local p = Repair.failChance(node, c, levels)
        if p >= 1 then return passes, math.huge end
        fails = fails + p / (1 - p)
        passes = passes + 1
        c = math.min(c + g, goal)
    end
    return passes, fails
end

RR = RR or {}
RR.Repair = Repair

return Repair
