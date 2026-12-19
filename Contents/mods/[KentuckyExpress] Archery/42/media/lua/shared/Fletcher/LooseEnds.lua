--[[
    Fletcher for Loose Ends: the archery mechanic, so any Loose Ends story can use bows and crossbows without copying
    this into its own pack. Registers only when Loose Ends is installed (through LooseEndsReady: Fletcher doesn't
    require Loose Ends and may load first). A Loose Ends pack "Fletcher", mechanic Fletcher_archery ("Archery"); every
    piece below belongs to it, so a recipe using one uses archery (Loose Ends' mechanics: nothing here runs a timer,
    the steps just listen to Fletcher's events, Api.lua).

    Steps
      Fletcher_shots     counts Fletcher's events while the step is under way. count = how many. args:
                           event = "kill" (default) | "shot" (a hit, or a Message / Rope Arrow delivered) | "practice"
                           (an arrow in an Archery Target) | "round" (a round of ten)
                           stealth, headshot, trap (a tripwire trap's), message, rope, lob = true; arrow = "<full type>";
                           minDist = n (tiles), floorsUp = n, animal = true | false, minScore = n (practice), score = n
                           (round); with `at` and `r`, only inside that circle. A trap's kill on a server has no
                           shooter: every player with such a step counts it.
      Fletcher_traps     done when the player has set `count` tripwire traps within r of the place
      Fletcher_seasoned  done when the player carries a seasoned stave, or a bow made from seasoned wood
      Fletcher_bench     done when a Fletcher's Bench stands within r of the place
    Blocks
      Fletcher_item      an item Fletcher marks, on the floor or a surface: { type, maker, quality, wood, seasoned, name }
      Fletcher_range     an Archery Target, and a Club Board beside it with a round already up: { name, score }

        Fletcher.leCounts(step, kind, info, x, y, isAnimal)   does this event count for this shots step?
        Fletcher.leNote(player, kind, info, x, y, isAnimal)   an event, to the player's shots steps
]]
require "Fletcher/Core"
require "Fletcher/Api"            -- (isSeasoned, setMaker, setWood, postScore, CLUB_BOARD_ITEM)
require "Fletcher/Shots"          -- (the OnFletcher events are made there)
local F = Fletcher

F.LE = F.LE or { STEP = "Fletcher_shots", TRAPS = "Fletcher_traps", SEASONED = "Fletcher_seasoned", BENCH = "Fletcher_bench",
                 ITEM = "Fletcher_item", RANGE = "Fletcher_range", MECHANIC = "Fletcher_archery" }
local E = F.LE
E.TRAIN = E.TRAIN or "Fletcher_train"
local EVENTS = { kill = true, shot = true, practice = true, round = true }

-- (the active steps of one kind in a player's scenarios)
local function activeOf(L, player, kind)
    local out = {}
    if not (player and L.profile and L.activeSteps) then return out end
    local ok, p = pcall(L.profile, player)
    for _, sc in ipairs(ok and p and p.active or {}) do
        for _, a in ipairs(L.activeSteps(sc)) do if a.step.kind == kind then out[#out + 1] = a.step end end
    end
    return out
end

local function inside(step, x, y)
    if not (step.x and step.r and x and y) then return true end
    local dx, dy = x - step.x, y - step.y
    return dx * dx + dy * dy <= step.r * step.r
end

function F.leCounts(step, kind, info, x, y, isAnimal)
    local a = step.args or {}
    if (a.event or "kill") ~= kind then return false end
    info = info or {}
    if a.stealth and not info.stealth then return false end
    if a.headshot and not info.headshot then return false end
    if a.trap and not info.trap then return false end
    if a.message and not info.message then return false end
    if a.rope and not info.rope then return false end
    if a.lob and not info.lob then return false end
    if a.arrow and info.arrow ~= a.arrow then return false end
    if a.minDist and (info.dist or 0) < a.minDist then return false end
    if a.floorsUp and (info.floorsUp or 0) < a.floorsUp then return false end
    if a.animal ~= nil and (isAnimal == true) ~= (a.animal == true) then return false end
    if a.minScore and (info.score or 0) < a.minScore then return false end
    if a.score and (info.total or 0) < a.score then return false end
    return inside(step, x, y)
end

function F.leNote(player, kind, info, x, y, isAnimal)
    local L = LooseEnds
    if not L then return end
    for _, step in ipairs(activeOf(L, player, E.STEP)) do
        if F.leCounts(step, kind, info, x, y, isAnimal) then step.n = (step.n or 0) + 1 end
    end
end

--- A Fletcher's Bench within r (its sprites: fletcher_01_0 to _3)
function F.benchNear(x, y, z, r)
    local cell = getCell()
    for dx = -r, r do for dy = -r, r do
        local sq = cell:getGridSquare(math.floor(x) + dx, math.floor(y) + dy, z or 0)
        local objs = sq and sq:getObjects()
        for i = 0, (objs and objs:size() or 0) - 1 do
            local sp = objs:get(i):getSprite()
            local n = sp and sp:getName()
            if n and n:match("^fletcher_01_[0-3]$") then return true end
        end
    end end
    return false
end

function F.carriesSeasoned(player)
    return player:getInventory():getFirstEvalRecurse(function(it) return F.isSeasoned ~= nil and F.isSeasoned(it) == true end) ~= nil
end

--- An item Fletcher marks (a story's named bowyer's bow, an Osage orange stave)
function F.leMakeItem(rec)
    local it = instanceItem(rec.type)
    if not it then return nil end
    if rec.maker and F.setMaker then F.setMaker(it, rec.maker, rec.quality) end
    if rec.wood and F.setWood then F.setWood(it, rec.wood) end
    if rec.seasoned then
        local md = it:getModData()
        md.fl_crafted, md.fl_seasoned = true, true
    end
    if rec.name then it:setName(rec.name); it:setCustomName(true) end
    return it
end

--- Training (a story's mentor): Archery raised to this level, never lowered, nothing for an archer already there. The
--- XP to reach it exactly, past the XP multipliers (a story's reward, not practice). True if it raised it
function F.trainTo(character, level)
    level = math.floor(tonumber(level) or 0)
    if not (character and character.getXp and level >= 1 and level <= 10) then return false end
    local pk = F.perk()
    if character:getPerkLevel(pk) >= level then return false end
    local need = pk:getTotalXpForLevel(level) - character:getXp():getXP(pk)
    if need <= 0 then return false end
    if addXpNoMultiplier then addXpNoMultiplier(character, pk, need + 0.01)
    else character:getXp():AddXPNoMultiplier(pk, need + 0.01) end
    return true
end

-- (the scenario editor's forms: each setting a field of its own; args = true: kept in the op's args)
local function woodIds()
    local out = {}
    for id in pairs(F.WOODS or {}) do out[#out + 1] = id end
    table.sort(out)
    return out
end
local SHOT_FIELDS = {
    { name = "count", type = "int", label = "How many" }, { name = "at", type = "place" }, { name = "r", type = "int" },
    { name = "event", type = "enum", values = { "kill", "shot", "practice", "round" }, args = true, label = "What counts",
      help = "kill (the default): a kill with an arrow or bolt; shot: a hit, or a Message or Rope Arrow delivered; practice: an arrow in an Archery Target; round: a round of ten at a target" },
    { name = "stealth", type = "bool", args = true, label = "Stealth shots only", help = "Shot while sneaking, unseen" },
    { name = "headshot", type = "bool", args = true, label = "Headshots only" },
    { name = "trap", type = "bool", args = true, label = "A tripwire trap's", help = "Shot by a crossbow trap the player set" },
    { name = "message", type = "bool", args = true, label = "A Message Arrow delivered" },
    { name = "rope", type = "bool", args = true, label = "A Rope Arrow hung", help = "A rope hung from an upstairs window" },
    { name = "lob", type = "bool", args = true, label = "Lobbed shots only" },
    { name = "arrow", type = "item", args = true, label = "Only this arrow" },
    { name = "minDist", type = "int", args = true, label = "From at least (tiles)" },
    { name = "floorsUp", type = "int", args = true, label = "From floors up", help = "Shot from at least this many floors above the target" },
    { name = "animal", type = "bool", args = true, label = "Animals only" },
    { name = "minScore", type = "int", args = true, label = "Practice: at least this ring", help = "1 to 10" },
    { name = "score", type = "int", args = true, label = "Round: at least this total", help = "Out of 100" },
}

local function register(L)
    if F.leRegistered or not (L and L.registerPack) then return end
    local pack = L.registerPack({ id = "Fletcher", name = "Fletcher", version = tostring(F.API_VERSION or 2), apiVersion = 1,
        author = "Fletcher",
        provides = { "mechanics", "pieces", "bridge", "stories" },
        description = "Archery for Loose Ends stories: arrow-shot and trap objectives, a marked bow or stave, an archery range." })
    if not pack then return end
    F.leRegistered, F.lePack = true, pack
    pack:mechanic(E.MECHANIC, { title = "Archery", version = 1,
        help = "Bows and crossbows from Fletcher: shots, kills, traps, practice rounds, seasoned wood and the bench." })
    pack:effect(E.TRAIN, { mechanic = E.MECHANIC,
        run = function(e, sc, player) if player then F.trainTo(player, e[E.TRAIN]) end end,
        validate = function(e)
            local n = e[E.TRAIN]
            if type(n) ~= "number" or n < 1 or n > 10 or n % 1 ~= 0 then return E.TRAIN .. " = an Archery level, 1 to 10" end
        end,
        editor = { label = "Train Archery up to", defaults = { [E.TRAIN] = 4 },
                   help = "A mentor's training: the player's Archery goes up to this level (never down; nothing if they're already there). Good after a long drill, before a chapter that needs the level.",
                   fields = { { name = E.TRAIN, type = "int", label = "Archery level", help = "1 to 10" } } } })
    pack:step(E.STEP, { mechanic = E.MECHANIC,
        editor = { label = "Arrow shots", fields = SHOT_FIELDS, defaults = { count = 3 },
                   help = "Counts Fletcher's shots while this step is under way: kills by default (event: a hit, a practice shot at an Archery Target, a round of ten), only stealth shots, headshots, a trap's, a Message or Rope Arrow delivered, lobbed, a kind of arrow, from at least so far, from floors up, animals only, a practice score or a round's total; only inside at and r if set." },
        validate = function(step)
            local a = step.args or {}
            if a.event ~= nil and not EVENTS[a.event] then return false, "args.event = kill, shot, practice or round" end
            if type(step.count) ~= "number" or step.count < 1 then return false, "count = how many" end
            return true
        end,
        check = function(step, sc, player)
            local n = step.n or 0
            if n ~= step.shown then
                step.shown = n
                if L.toScenario then L.toScenario(sc, player, "progress", { scen = sc.id, step = sc.step, kills = n }) end
            end
            return n >= step.count
        end,
    })
    pack:step(E.TRAPS, { mechanic = E.MECHANIC,
        editor = { label = "Tripwire traps", help = "Done when the player has set this many crossbow tripwire traps within r of the place.",
                   fields = { { name = "count", type = "int", label = "How many" }, { name = "at", type = "place" }, { name = "r", type = "int" } },
                   defaults = { count = 2, at = "site", r = 15 } },
        validate = function(step) return type(step.count) == "number" and step.count >= 1, "count = how many traps" end,
        check = function(step) return (step.n or 0) >= step.count end,
    })
    pack:step(E.SEASONED, { mechanic = E.MECHANIC,
        editor = { label = "Seasoned wood", help = "Done when the player carries a seasoned stave, or a bow made from seasoned wood." },
        check = function(step, sc, player) return F.carriesSeasoned(player) end,
    })
    pack:step(E.BENCH, { mechanic = E.MECHANIC,
        editor = { label = "Fletcher's Bench", help = "Done when a Fletcher's Bench stands within r of the place.",
                   fields = { { name = "at", type = "place" }, { name = "r", type = "int" } }, defaults = { at = "site", r = 10 } },
        validate = function(step) return step.x ~= nil, "needs at (where the bench is to stand)" end,
        check = function(step) return F.benchNear(step.x, step.y, step.z, step.r or 8) end,
    })
    pack:block(E.ITEM, { mechanic = E.MECHANIC,
        editor = { label = "Marked bow or stave", help = "A bow, crossbow or stave Fletcher marks: who made it and how well, its wood, seasoned or not, and a name of its own. Left on a surface near the place (a take step's of: its name).",
                   fields = { { name = "type", type = "item", label = "Item (a bow, crossbow or stave)" }, { name = "maker", type = "line", label = "Made by" },
                              { name = "quality", type = "enum", values = { "rough", "sound", "fine", "masterwork" }, label = "Quality" },
                              { name = "wood", type = "enum", values = woodIds(), label = "Wood" }, { name = "seasoned", type = "bool", label = "Seasoned" },
                              { name = "name", type = "text", label = "Its own name" } },
                   defaults = { type = "Fletcher.RecurveBow", quality = "fine" } },
        run = function(rec, sq)
            local it = F.leMakeItem(rec)
            if not it then return true end
            return L.placeHidden(rec, sq, it)
        end,
        undo = function(rec) return L.BLOCK_KINDS.item.undo(rec) end,
    })
    pack:block(E.RANGE, { mechanic = E.MECHANIC,
        editor = { label = "Archery range", help = "An Archery Target, and a Club Board beside it with a round already up (whose name and score: one to beat).",
                   fields = { { name = "name", type = "line", label = "Whose round is up" }, { name = "score", type = "int", label = "Their score (out of 100)" } },
                   defaults = { name = "A club member", score = 75 } },
        run = function(rec, sq)
            local bsq = getCell():getGridSquare(sq:getX() + 2, sq:getY() + 1, sq:getZ()) or sq
            local target = instanceItem("Fletcher.ArcheryTarget")
            target:setWorldZRotation(90)
            sq:AddWorldInventoryItem(target, 0.5, 0.5, 0)
            local board = instanceItem(F.CLUB_BOARD_ITEM)
            bsq:AddWorldInventoryItem(board, 0.5, 0.5, 0)
            if F.postScore and rec.score then F.postScore(board, rec.name or "A club member", rec.score, 1) end
            rec.targetId, rec.boardId = target:getID(), board:getID()
            rec.x, rec.y, rec.z = sq:getX(), sq:getY(), sq:getZ()
            rec.bx, rec.by = bsq:getX(), bsq:getY()
            return true
        end,
        undo = function(rec)
            if not rec.x then return true end
            for _, at in ipairs({ { rec.x, rec.y, rec.targetId }, { rec.bx, rec.by, rec.boardId } }) do
                local sq = getCell():getGridSquare(at[1], at[2], rec.z or 0)
                if not sq then return false end
                local w = sq:getWorldObjects()
                for i = w:size() - 1, 0, -1 do
                    local it = w:get(i):getItem()
                    if it and it:getID() == at[3] then sq:transmitRemoveItemFromSquare(w:get(i)) end
                end
            end
            return true
        end,
    })
    -- the tutorial (the Packs list's Learn): Range Day. A practice bow and arrows by a range; five arrows into the
    -- target, then a round of ten; one of the dead with an arrow, if you like. Never offered
    pack:template({ id = "Fletcher_range_day", title = "Range Day", category = "Skill challenge", baseDifficulty = 1, expectedHours = 1,
        premise = "Someone set up an archery range before it all went wrong, and left a practice bow by it. Learn to shoot.",
        axes = { location = { pool = "residential" } },
        recipe = {
            { op = "marker", at = "site", text = "The range" },
            { op = "block", kind = E.RANGE, at = "site", r = 6, args = { name = "Coach Dale", score = 40 } },
            { op = "container", at = "site", r = 6, place = "ground", type = "Base.Bag_Satchel", as = "kit",
              items = { "Fletcher.SimpleBow", { type = "Fletcher.WoodenArrow", count = 20 },
                        { note = { title = "Range rules", pages = {
                            "Bow in your hands, an arrow from your bag or quiver. Hold aim and wait: the longer the draw, the farther and truer. Let go to loose.",
                            "Arrows mostly survive a hit: walk over and pick them up. Ten arrows at the same target is a round, out of 100. Beat my 40. - Dale" } } } } },
            { op = "step", kind = "reach", id = "arrive", at = "site", r = 12, text = "Go to the range" },
            { op = "step", kind = "take", id = "kit", of = "kit", text = "Take the practice bow and arrows from the bag by the target" },
            { op = "step", kind = E.STEP, id = "hunt", count = 1, optional = true, args = { event = "kill" },
              text = "If one of the dead wanders in: put it down with an arrow (stealth shots, unseen, do the most)", bonus = { { tier = 1 } } },
            { op = "step", kind = E.STEP, id = "practice", count = 5, at = "site", r = 30, args = { event = "practice" },
              text = "Put five arrows into the target: equip the bow, hold aim until the draw is full, then release" },
            { op = "step", kind = E.STEP, id = "round", count = 1, at = "site", r = 30, args = { event = "round" },
              text = "Shoot a round: ten arrows at the same target. Your total goes up on the club board beside it" },
            { op = "end", at = "site" },
        },
    })
    pack:storyline("Fletcher_range_tutorial", { title = "Range Day", start = "range",
        chapters = { range = { template = "Fletcher_range_day" } },
        tutorial = { teaches = { E.MECHANIC } } })
end

-- Fletcher's events, to the steps (added once; a no-op without Loose Ends)
if not F.leHooked then
    F.leHooked = true
    Events.OnFletcherKill.Add(function(shooter, target, info)
        if not LooseEnds then return end
        local x, y = info and info.x, info and info.y
        if target and target.getX then x, y = target:getX(), target:getY() end
        local isAnimal = target ~= nil and instanceof(target, "IsoAnimal")
        if shooter then F.leNote(shooter, "kill", info, x, y, isAnimal)
        elseif info and info.trap and LooseEnds.players then
            for _, p in ipairs(LooseEnds.players()) do F.leNote(p, "kill", info, x, y, isAnimal) end
        end
    end)
    Events.OnFletcherShot.Add(function(shooter, info)
        if not (LooseEnds and shooter and info) then return end
        if info.practice then F.leNote(shooter, "practice", info, info.x, info.y, false)
        elseif info.hit or info.message or info.rope then F.leNote(shooter, "shot", info, info.x, info.y, info.target == "animal") end
    end)
    Events.OnFletcherRound.Add(function(shooter, total, info)
        if not (LooseEnds and shooter) then return end
        F.leNote(shooter, "round", { total = total }, info and info.x, info and info.y, false)
    end)
    Events.OnFletcherTrapSet.Add(function(character, bow, where)
        local L = LooseEnds
        if not (L and character) then return end
        for _, step in ipairs(activeOf(L, character, E.TRAPS)) do
            if inside(step, where and where.x, where and where.y) then step.n = (step.n or 0) + 1 end
        end
    end)
end

if LooseEnds and LooseEnds.registerPack then register(LooseEnds)
else
    LooseEndsReady = LooseEndsReady or {}
    table.insert(LooseEndsReady, register)
end

return F
