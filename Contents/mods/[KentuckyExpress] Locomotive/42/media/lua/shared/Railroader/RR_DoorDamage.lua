--========================================================================
-- Railroader / RR_DoorDamage -- A CABOOSE'S END DOOR IS BROKEN BY ZOMBIES AND WELDED BACK IN BY A
-- MAN (Task 3.F phase 8, owner 2026-10-15; ROLLING_STOCK_DESIGN 16.13). PURE: the rules and the
-- numbers, nothing that touches the game. The door's STATE (health, gone) lives in RR_CarDoor;
-- reading a man's bag and spending it is RR_DoorKit (shared, both processes).
--
-- THE OWNER'S RULE: the door is VANILLA'S METAL DOOR in every number -- as strong, broken the same
-- way, put back with the same materials and the same skill. Read out of the game, not guessed:
--
--   HEALTH  scripts/generated/entities/walls/entity_metal_doorlvl1.txt (and lvl2, identical inputs):
--           skillBaseHealth = 300, no `health`, no `bonusHealth`. ISBuildIsoEntity (server
--           BuildingObjects, :658) builds it with maxHealth = base(-1 -> 0) + bonus(0) +
--           highestRelevantSkillLevel * skillBaseHealth, i.e. MetalWelding x 300: 900 at the
--           recipe's own minimum (3), 3000 at 10. A FACTORY door is 900 (owner: "as at the minimum").
--   DAMAGE  IsoThumpable.Thump (:924-977): per thump, n = zombies within 1.5 tiles of the thumper
--           (IsoMovingObject.getSurroundingThumpers, itself included), and the door loses
--           min(1, n / thumpDmg) with thumpDmg = 8, times ThumpState.getFastForwardDamageMultiplier
--           (singleplayer: GameTime.getTrueMultiplier). ThumpState calls Thump once per moving
--           object on the thumper's square (:98-106) -- here: per zombie on that square.
--           Sandbox ZombieLore.ThumpOnConstruction = false spares it (vanilla's own gate).
--           A cognition-1 zombie opens a shut door instead of thumping it -- ours too (RR_EndBoard.opens).
--           Only a SHUT door is hit; an open one is walked through.
--   BREAK   SpriteConfig BreakSound = BreakDoor; the door is removed.
--   PUT BACK  the same entity's CraftRecipe: timedAction BuildWallMetal (anim BlowTorch, bed
--           sound BlowTorch, completion sound BuildMetalStructureWallFrame), time 200 (-50 with
--           the Handy trait, ISBuildAction:new), SkillRequired MetalWelding:3, xpAward
--           MetalWelding:30, inputs 4 BlowTorch (USES -- a drainable's count is its uses,
--           InputScript.isUsesPartialItem), 3 SmallSheetMetal, 4 WeldingRods (uses), 2 Hinge,
--           1 Doorknob. DontRecordInput only means "not refunded on disassembly". No welding mask
--           and NO LEARNED RECIPE: MetalDoorLvl1/2 carry no NeedToBeLearn (only the door FRAME
--           does), so a welder at 3 may hang one -- owner's call, as in vanilla.
--========================================================================
RR = RR or {}
local DD = {}
RR.DoorDamage = DD

DD.C = {
    ENABLED    = true,        -- live: false = the doors are never damaged (the pre-phase-8 doors)
    THUMP_MAX  = 8,           -- IsoThumpable.thumpDmg default
    NEAR_R     = 1.5,         -- getSurroundingThumpers' radius, tiles
    SKILL      = "MetalWelding",
    SKILL_NEED = 3,           -- SkillRequired MetalWelding:3
    SKILL_HP   = 300,         -- skillBaseHealth
    XP         = 30,          -- xpAward MetalWelding:30
    TIME       = 200,         -- craft time (timed-action units)
    HANDY_LESS = 50,          -- ISBuildAction: Handy builds 50 units faster
    ANIM       = "BlowTorch",
    WORK_SOUND = "BlowTorch",
    DONE_SOUND = "BuildMetalStructureWallFrame",
    BREAK_SOUND = "BreakDoor",
    -- the doors give way FIVE TIMES faster than vanilla's arithmetic (owner, 2026-11-02, in game: her cab doors and
    -- the caboose's took too long to break). One factor on every bang: her doors, the caboose's, singleplayer and the
    -- server (RR_ServerDoorWork) alike. Live; 1 = vanilla's metal door exactly.
    SPEED = 5,
    -- the inputs, in the recipe's own order; `uses` = a drainable counted in uses
    INPUTS = {
        { type = "Base.BlowTorch",      n = 4, uses = true },
        { type = "Base.SmallSheetMetal", n = 3 },
        { type = "Base.WeldingRods",    n = 4, uses = true },
        { type = "Base.Hinge",          n = 2 },
        { type = "Base.Doorknob",       n = 1 },
    },
}

-- thumpOn(sandbox) -> false when ZombieLore.ThumpOnConstruction is off (vanilla's own gate)
function DD.thumpOn(sandbox)
    local zl = type(sandbox) == "table" and sandbox.ZombieLore or nil
    if zl and zl.ThumpOnConstruction == false then return false end
    return true
end

-- bangDamage(near, onSquare, mult) -> hp a door loses to ONE bang of a zombie: `near` zombies within
-- NEAR_R of it (itself included), `onSquare` zombies on its square (ThumpState's repeat), `mult` the
-- fast-forward multiplier (floored, at least 1, as vanilla's (int) cast)
function DD.bangDamage(near, onSquare, mult)
    local n = math.max(1, math.floor(tonumber(near) or 1))
    local k = math.max(1, math.floor(tonumber(onSquare) or 1))
    local m = math.max(1, math.floor(tonumber(mult) or 1))
    return math.min(1, n / DD.C.THUMP_MAX) * k * m * (tonumber(DD.C.SPEED) or 1)
end

-- installHealth(level) -> the new door's health: the installer's MetalWelding x SKILL_HP, the
-- recipe's minimum counted (ISBuildIsoEntity's cheat clamp: never below what the recipe asks)
function DD.installHealth(level)
    local l = math.max(DD.C.SKILL_NEED, math.floor(tonumber(level) or 0))
    return l * DD.C.SKILL_HP
end

-- installTime(handy) -> the bar's maxTime
function DD.installTime(handy)
    return DD.C.TIME - (handy and DD.C.HANDY_LESS or 0)
end

-- rows(level, have) -> the requirement rows in the recipe's order, vanilla's tooltip idiom:
--   { kind = "skill", skill, have, need, ok } then one { kind = "item", type, have, need, uses, ok }
--   per input. `have` maps a full type to the count (or the uses, for a drainable) he carries.
function DD.rows(level, have)
    local out = {}
    local lv = math.floor(tonumber(level) or 0)
    out[1] = { kind = "skill", skill = DD.C.SKILL, have = lv, need = DD.C.SKILL_NEED, ok = lv >= DD.C.SKILL_NEED }
    for _, r in ipairs(DD.C.INPUTS) do
        local h = math.floor(tonumber(have and have[r.type]) or 0)
        out[#out + 1] = { kind = "item", type = r.type, have = h, need = r.n, uses = r.uses == true, ok = h >= r.n }
    end
    return out
end

-- REFUSALS: the first reason, in order, a door may not be hung now. The client's menu greys the
-- entry with it and the bar ends on it; the SERVER asks the same list and is the authority.
--   inCab   seated in a locomotive's cab ((AQ): a job outside is done outside)
--   moving  the caboose is not standing
--   far     he is at neither the doorway (its platform, or inside at it) nor the car's side
--   present there is a door there (nothing to hang)
--   skill   MetalWelding below 3
--   items   a material is short
DD.REFUSALS = {
    { key = "inCab",   text = "IGUI_RR_Reject_InCab" },
    { key = "moving",  text = "IGUI_RR_CarMovingIn" },
    { key = "far",     text = "IGUI_RR_CarDoorFar" },
    { key = "present", text = "IGUI_RR_DoorPresent" },
    { key = "skill",   text = "IGUI_RR_DoorNeedSkill" },
    { key = "items",   text = "IGUI_RR_DoorNeedItems" },
}

-- refusal(s) -> text, key (nil when he may). `s.level` / `s.have` fill skill / items when present.
function DD.refusal(s)
    if not s then return nil end
    if s.level ~= nil or s.have ~= nil then
        for _, r in ipairs(DD.rows(s.level, s.have)) do
            if not r.ok then
                if r.kind == "skill" then s.skill = true else s.items = true end
            end
        end
    end
    for _, r in ipairs(DD.REFUSALS) do
        if s[r.key] then return r.text, r.key end
    end
    return nil
end

--------------------------------------------------------------------------
-- THE SHAKE (owner, 2026-10-15: "the door must shake as in vanilla at the sound of a blow"). Vanilla's
-- is a SPRITE effect -- ObjectRenderEffects, type Hit_Door, set by IsoThumpable/IsoDoor.Thump: it moves
-- the tile sprite's corners and never reaches a model, so ours is the same TIMING applied to the door
-- part: it lasts 15..30 units (one unit = 1/30 s, `1 * GameTime.getMultiplier()` a frame), a new random
-- target every (1 + 2 t) units (t = how far through it is: fast at first, slower as it dies), lerped
-- toward, and back to rest at the end. The sprite's offsets are +-0.005 of its width and +-0.0075 of its
-- height -- a pixel or two; a model cannot be moved up (a part above the car's floor FALLS, the
-- caboose's human cry of phase 1), so the shake is in plan and in yaw, sized to read the same:
-- SHAKE_AMP tiles across the leaf, SHAKE_YAW degrees. Off with vanilla's own option
-- (Options > Display "door effects", Core.getOptionDoDoorSpriteEffects) -- the adapter asks it.
--   shakeStart(sh, r) -- a blow: (re)starts it, as vanilla's setRenderEffect(Hit_Door, true) reuses one
--   shakeStep(sh, dt, rnd) -> du, dw, dyaw (0, 0, 0 at rest); `rnd()` -> [0, 1)
--------------------------------------------------------------------------
DD.C.SHAKE_AMP = 0.03         -- tiles, across the leaf (in / out of the doorway)
DD.C.SHAKE_ALONG = 0.02       -- tiles, along the leaf
DD.C.SHAKE_YAW = 1.5          -- degrees
DD.C.SHAKE_UNIT = 1 / 30      -- s: vanilla's effect time unit

function DD.shakeStart(sh, r)
    if type(sh) ~= "table" then return end
    sh.total = 15 + 15 * math.max(0, math.min(1, tonumber(r) or 0.5))
    sh.t, sh.cur, sh.seg = 0, 0, 0
    sh.lu, sh.lw, sh.la = sh.u or 0, sh.w or 0, sh.a or 0
    sh.tu, sh.tw, sh.ta = sh.lu, sh.lw, sh.la
    sh.finish = false
    sh.on = true
end

function DD.shakeStep(sh, dt, rnd)
    if type(sh) ~= "table" or not sh.on then return 0, 0, 0 end
    local du = math.max(0, tonumber(dt) or 0) / DD.C.SHAKE_UNIT
    sh.cur, sh.t = sh.cur + du, sh.t + du
    if sh.cur > sh.seg then
        if sh.finish then
            sh.on, sh.u, sh.w, sh.a = false, 0, 0, 0
            return 0, 0, 0
        end
        sh.cur = 0
        sh.lu, sh.lw, sh.la = sh.tu, sh.tw, sh.ta
        local t = math.max(0, math.min(1, sh.t / sh.total))
        if sh.t > sh.total then
            sh.seg, sh.finish = 3, true
            sh.tu, sh.tw, sh.ta = 0, 0, 0
        else
            sh.seg = 1 + 2 * t
            local r = rnd or function() return 0.5 end
            sh.tu = (r() * 2 - 1) * DD.C.SHAKE_ALONG
            sh.tw = (r() * 2 - 1) * DD.C.SHAKE_AMP
            sh.ta = (r() * 2 - 1) * DD.C.SHAKE_YAW
        end
    end
    local k = (sh.seg > 0) and math.min(1, sh.cur / sh.seg) or 1
    sh.u = sh.lu + (sh.tu - sh.lu) * k
    sh.w = sh.lw + (sh.tw - sh.lw) * k
    sh.a = sh.la + (sh.ta - sh.la) * k
    return sh.u, sh.w, sh.a
end

print("[Railroader] RR_DoorDamage.lua: loaded OK (a caboose's end doors: broken and put back)")

return DD
