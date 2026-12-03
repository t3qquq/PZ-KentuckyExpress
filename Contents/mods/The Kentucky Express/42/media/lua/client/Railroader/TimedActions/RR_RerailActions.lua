--***********************************************************************
-- Railroader / RR_RerailActions  -- ONE PASS of putting a derailed locomotive back
-- on the rails, as a timed action, plus the world-facing half of the mechanic that
-- the menu and the console share (RR.RerailWork).
--
-- Task 2.M, SLICE 1: singleplayer and the co-op host only. The multiplayer half
-- (RR_ServerTrain.service op = "rerail", a second worker, the wire) is slice 2, and
-- the shape here is chosen so that it can land without a rewrite -- see THE PASS IS
-- THE UNIT below.
--
-- THE RULE IS NOT HERE. Every number, every order and every refusal comes out of the
-- pure shared/Railroader/RR_Rerail.lua, which is unit-tested in a bare interpreter.
-- This file counts items, spends time, draws halos and moves a locomotive; it decides
-- nothing. That is the fifth use of this project's shape (RR_Calib, RR_Wreck.derailPose,
-- RR_Engine.startAdvance, RR_API): THE ADAPTER DUPLICATES, THE RULE DOES NOT. RR_Repair's
-- header records what getting it wrong costs -- the two ends disagreeing about what a
-- wrench is, so the option was offered, the bar ran, and the refusal arrived at the end.
--
-- THE PASS IS THE UNIT OF WORK, OF SAVING AND (LATER) OF NETWORK COMMIT, and the
-- progress lives on the LOCOMOTIVE rather than inside this action. That is not style:
--   * a job that lived in one client's ISBaseTimedAction could not survive the player
--     walking away, and could not be joined by a second worker in slice 2 without the
--     mechanic being rebuilt;
--   * it is also physically where the work is -- jack her up, walk away, she stays
--     jacked;
--   * and it is vanilla's own answer to a multi-hour job: a book is resumable per PAGE
--     and keeps its progress on the ITEM (getAlreadyReadPages), not in the action.
-- Passes are our pages and the locomotive is our item. Solo is the N = 1 case.
--
-- NOTHING IS HELD BY THE JOB. The tools are required PRESENT on every pass and are never
-- taken, so an interruption can never strand a jack behind somebody and there is no item
-- list to serialise. The one consumable is the six spikes, and they are charged on the
-- LAST pass of the frog stage -- when they actually go into the ties -- because a stage
-- that charges before it delivers is how a player loses six spikes to a zombie that
-- arrived on pass one. RR_Rerail.consumesOnPass is what knows that; this file only asks.
--
-- NEVER A BARE RETURN. Every refusal names itself out loud, through RR_Rerail.refusal
-- and a red halo. A silent refusal is what made defect (R) look like a freeze for a
-- whole evening and (AZ) look like a locomotive that would not shut down; a mechanic
-- with a fourteen-minute bar cannot afford to be added to that list.
--
-- EVERYTHING HERE IS LEGIBLE WITH THE SOUND OFF (task 2.O's debt is already owed to a
-- player who asked for exactly that): the pass bar's label carries the whole map, the
-- halo after each phase says which phase just closed, and the context-menu tooltip
-- carries the process, the estimate and the odds. Nothing depends on hearing anything --
-- the cue below is a SECOND channel for the same fact, never the only one.
--
-- AND THE HALO IS SHORT BECAUSE IT IS SHORT-LIVED (owner, 2026-09-04: the phase lines
-- vanished before they could be read). HaloTextHelper exposes no duration -- none of its
-- twenty-odd overloads takes one -- so the lever taken here is LENGTH: a phase boundary
-- says "phase 3 of 5 done" and nothing else. (There IS a second lever if it is ever
-- wanted: IsoGameCharacter.setHaloNote(str, r, g, b, dispTime) writes the note directly
-- and takes the 128-tick default as an argument. It bypasses HaloTextHelper's merge and
-- dedupe, which is why it is written down here rather than used.) The
-- estimate, the odds and the kit moved to where they can be READ -- the context-menu
-- tooltip, which stands still until the player closes it. A number that has to be
-- studied does not belong in a message that fades.
--***********************************************************************

print("[Railroader] RR_RerailActions.lua: loading...")

require "TimedActions/ISBaseTimedAction"
require("Railroader/RR_Rerail")

local Rerail = RR.Rerail

local Work = {}

-- How the work is drawn. An engine string, so it lives here and not in the pure module.
Work.ANIM = "VehicleWorkOnMid"     -- the same clip RR_RepairAction uses on her trucks

--------------------------------------------------------------------------
-- txt(key, ...): getText echoes the KEY back when a string is missing, so a missing
-- translation shows as readable nonsense rather than as silence. Wrapped because a
-- context menu build must not throw.
--------------------------------------------------------------------------
local function txt(key, ...)
    local s = key
    local a = { ... }
    pcall(function() s = getText(key, unpack(a)) end)
    return s
end
Work.txt = txt

--------------------------------------------------------------------------
-- halo(chr, good, msg): the mod's own feedback channel, green or red, exactly as
-- RR_Licence.say and RR_Engine's refusals use it.
--------------------------------------------------------------------------
local function halo(chr, good, msg)
    if not (chr and msg) then return end
    pcall(function()
        if good then HaloTextHelper.addGoodText(chr, msg)
        else HaloTextHelper.addBadText(chr, msg) end
    end)
end
Work.halo = halo

--------------------------------------------------------------------------
-- cue(chr, good): the same fact as the halo, through the ear. Added because a halo lasts
-- 128 ticks (IsoGameCharacter.haloDispTime, decremented once per update -- about two
-- seconds at 60 fps, and the last quarter of that is a fade) while a phase of this job
-- takes minutes. A player who looks away at the wrong moment gets no feedback at all
-- that the work moved.
--
-- BOTH CLIPS ARE VANILLA'S OWN, so nothing ships in the payload and the player already
-- knows what they mean. Named constants rather than literals at the call sites, because
-- "which sound is the failure" is a question that gets asked once and answered in one
-- place.
--
-- A CUE MUST BE A ONE-SHOT, AND THE FIRST CHOICE HERE WAS NOT ONE (owner, 2026-09-04:
-- *"after stage 1 finishes the crafting sounds keep going -- it sounds like taking
-- electronics apart with a screwdriver"*). It was `Dismantle`, picked because vanilla
-- plays it when a dismantle finishes -- and that is not what it is. It is an ACTION
-- sound: `ISMoveableDefinitions` registers it as the tool sound of the Screwdriver and
-- Electrician tools, in the same column as `Hammering` and `RepairWithWrench`, i.e. the
-- noise a job makes FOR ITS DURATION, started when the action starts and stopped when it
-- ends (`ISBuildAction:stop` does exactly that with its three). Fired and forgotten
-- through `playUISound`, nobody was ever going to stop it. His description named the tool
-- it belongs to.
--
-- So the rule, and it is machine-checked in the suite against vanilla's own data rather
-- than against a list somebody typed: **a cue may not be a name vanilla uses as an action
-- or tool sound** (today: BlowTorch, Dismantle, Hammering, RepairWithWrench, bushes).
--
-- What is here instead is safe BY CONSTRUCTION rather than by inspection:
--   * `BuildMetalStructureMedium` is one of vanilla's **completionSound**s -- the column
--     in `scripts/generated/timedactions.txt` that exists for precisely this job: the
--     one-shot a timed action fires when it FINISHES, as against the `sound =` column,
--     which is the bed that runs for the duration. It is not a chime but the foley of a
--     piece of steelwork coming together, which is what a phase of this job is.
--   * `FixingItemFailed` is played by `FixingManager.fixItem` (:62) on a failed repair
--     and never stopped anywhere. It was right the first time and is unchanged.
-- Vanilla has NO "it worked" chime to borrow, by the way: the same function plays nothing
-- at all on success. That is why this one had to be reasoned about instead of copied.
--
-- playUISound, not chr:playSound: the world path emits at an object and can be missed
-- or occluded, while playUISound parks the emitter on the local player and is muted by
-- the player's own UI-volume setting -- which is right for a cue and wrong for a
-- locomotive. It also makes NO world noise, so a phase boundary does not call zombies:
-- the work's noise is the work's business, not the notification's.
--
-- ONLY FOR THE MAN DOING IT. Slice 1 is singleplayer, but slice 2 puts a second worker
-- on the same locomotive, and a cue for somebody else's phase is a lie about your own.
--------------------------------------------------------------------------
Work.SND_OK   = "BuildMetalStructureMedium"   -- a phase closed / she is back on the rails
Work.SND_FAIL = "FixingItemFailed"    -- the attempt did not take

local function cue(chr, good)
    if not chr then return end
    local mine = true
    pcall(function()
        if chr.isLocalPlayer then mine = chr:isLocalPlayer() == true
        else mine = (getPlayer() == nil) or (getPlayer() == chr) end
    end)
    if not mine then return end
    pcall(function()
        getSoundManager():playUISound(good and Work.SND_OK or Work.SND_FAIL)
    end)
end
Work.cue = cue

--------------------------------------------------------------------------
-- THE WORK BED: what a phase SOUNDS like while it runs, and how far it carries.
--
-- Everything here is ISBuildAction's shape, line for line, because a long job that makes
-- noise is a solved problem in this game and solving it again would only be a new way to
-- get it wrong:
--   * the bed is a world sound on the CHARACTER's emitter -- not playUISound -- so it has
--     a position, other players hear it, and it can be stopped;
--   * it is re-started when it has run out rather than looped blindly (`isPlaying`), so a
--     finite clip fills a five-minute bar without stacking;
--   * `addSound` goes out on the same beat, which is what the zombies hear;
--   * and the whole thing is torn down in `stop()` AND in `perform()`, because a timed
--     action reaches its end through exactly one of the two and the other one is how a
--     sound outlives the job that started it.
--
-- TWO CLOCKS, AND COPYING VANILLA'S ONE WAS THE BUG (owner, 2026-09-04: *"I expected
-- sounds while a stage runs; there are none, only the completion ones"*).
-- `ISBuildAction.soundDelay` (6 s) gates the re-start AND the noise together, which is
-- right for a job that lasts as long as one clip and wrong for one that lasts five
-- minutes: it played a single clip, then held silence for six seconds, then one more --
-- an intermittent tap that reads as no work sound at all, especially with the diesel dead
-- and nothing else in the mix.
--
-- So they are separated by what each is actually for:
--   * the BED is re-started the moment it has run out (`isPlaying`, checked every update
--     -- a field read and one engine call, no allocation), so the work is CONTINUOUS for
--     as long as the bar runs. That is what a five-minute job sounds like.
--   * the NOISE keeps vanilla's beat, `NOISE_EVERY` = ISBuildAction.soundDelay = 6 s,
--     because that number is about how often a job pokes the zombies and has nothing to
--     do with the length of a clip.
--
-- AND A HANDLE OF 0 IS A FAILURE THAT LOOKS EXACTLY LIKE THIS. `playSound` returns 0 when
-- a name resolves to no GameSound -- the engine logs one line and nothing ever speaks
-- again -- and 0 is TRUTHY in Lua, which is how task 2.P's deck layer spent two in-game
-- passes silent while its code believed it was playing. It is said out loud here, once
-- per phase, and `RR.RerailWork.soundProbe()` answers the same question without a bar.
--
-- getTimestamp() is SECONDS (LuaManager.java:9319, System.currentTimeMillis()/1000), not
-- the milliseconds `getTimestampMs` gives the scan cache above. Two clocks, two units,
-- and mixing them would make this either silent or continuous.
--------------------------------------------------------------------------
Work.NOISE_EVERY = 6          -- seconds; = ISBuildAction.soundDelay
Work.WORK_SOUND  = true       -- live knob: false = a silent job, for an A/B

--------------------------------------------------------------------------
-- bedPlay(chr, name) -> handle, or 0.
--
-- WHICH CALL, AND THE ANSWER IS THIS MOD'S OWN EXPERIENCE RATHER THAN VANILLA'S LUA
-- (owner, 2026-09-04, and this is the second round on it). The first cut copied
-- `ISShovelGround` / `ISBuildAction` line for line -- `chr:getEmitter():playSound(name)`
-- -- and it returned **0 for every phase**, which the log said in as many words once the
-- handle was checked:
--     rerail: the work sound 'Shoveling' did not start (handle 0)
--     rerail: the work sound 'RepairWithWrench' did not start (handle 0)
-- No `null sound` line from the engine beside them, so the NAME resolved and the CALL
-- refused: `CharacterSoundEmitter.playSound(String)` hands off to its `extra`
-- FMODSoundEmitter, and that is not the road this mod has ever got a sound down.
--
-- What IS proven here is `getEmitter():playSoundImpl(name, nil)` -- RR_Sound's `playEvent`
-- fires every one of the locomotive's own one-shots that way and has since Task 1.E, on
-- an entity emitter, in game. So that is tried first, then RR_Sound's own next fallback,
-- then vanilla's form last: audible beats silent, and *the order is our evidence, not
-- vanilla's example.*
--
-- Returns 0 when nothing took, which the caller says out loud once -- because a handle of
-- 0 is silence with no error anywhere, and that is what cost this its first round.
--------------------------------------------------------------------------
function Work.bedPlay(chr, name)
    if not (chr and name) then return 0 end
    local em
    pcall(function() em = chr:getEmitter() end)
    if not em then return 0 end
    local h
    pcall(function() h = em:playSoundImpl(name, nil) end)
    if not h or h == 0 then
        h = nil
        pcall(function() h = em:playSoundImpl(name, false, nil) end)
    end
    if not h or h == 0 then
        h = nil
        pcall(function() h = em:playSound(name) end)
    end
    return h or 0
end

function Work.bedStop(chr, handle)
    if not (chr and handle and handle ~= 0) then return end
    pcall(function()
        local em = chr:getEmitter()
        if em and em:isPlaying(handle) then em:stopSound(handle) end
    end)
end

--------------------------------------------------------------------------
-- TIME, IN WORDS. Rerail.etaMinutes answers in GAME minutes; a player reads hours.
-- One conversion, used by the halo and by the tooltip, so the two can never quote
-- different numbers for the same job.
--------------------------------------------------------------------------
function Work.minutesText(m)
    m = math.max(0, math.floor((tonumber(m) or 0) + 0.5))
    if m < 60 then return txt("IGUI_RR_Rerail_Time_M", m) end
    return txt("IGUI_RR_Rerail_Time_HM", math.floor(m / 60), m % 60)
end

--------------------------------------------------------------------------
-- WHO IS DOING THE WORK. Three questions, and `pro` is deliberately a SEPARATE
-- question from `licensed` -- the same rule the starter lives by (RR_Engine's env.pro
-- against env.licensed), so a book can never quietly buy the professional's edge. Here
-- the professional's edge is one pass off the pull and a clean roll B, and a man who
-- read his way into the cab gets neither.
--------------------------------------------------------------------------
function Work.isPro(chr)
    local L = RR and RR.Licence
    if not L then return false end
    local v = false
    pcall(function() v = L.isPro(chr) == true end)
    return v
end

function Work.isLicensed(chr, e)
    local L = RR and RR.Licence
    if not L then return true end          -- fail OPEN, like RR_Ride: a load failure
    local v = false                        -- must not lock the only way back
    pcall(function() v = L.mayOperate(chr, L.modelOf(e)) == true end)
    return v
end

local function perk(chr, name)
    local n = 0
    pcall(function() n = chr:getPerkLevel(Perks[name]) or 0 end)
    return n
end
function Work.strength(chr) return perk(chr, "Strength") end
function Work.fitness(chr)  return perk(chr, "Fitness")  end

--------------------------------------------------------------------------
-- THE TOOLBOX. countTools(chr) -> { toolId = n }, which is the ONLY engine work this
-- mechanic does on the question "has he got it": the pure module owns what each stage
-- needs and how many of it.
--
-- TAG **OR** TYPE, NEVER TAG INSTEAD OF TYPE -- RR_Repair's rule, and the reason is the
-- same: a modded sledge carrying base:sledgehammer is a sledge, and Base.Sledgehammer is
-- a sledge whether or not the ItemTag constant resolved.
--
-- DEDUPED BY ITEM ID, because a vanilla sledgehammer matches BOTH its tag and its type
-- and would otherwise be counted twice -- which on a stage needing two of something is
-- the difference between a refusal and a bar that runs on a toolbox that is not there.
--
-- ItemTag.hasTag takes the ENUM and nothing else: passing a String corrupts the Kahlua
-- call frame for the rest of the session (see RR_DieselFluidBridge.findHose). So the
-- lookup is ItemTag[name] and a miss simply leaves the tag half unused.
--------------------------------------------------------------------------
-- A BROKEN TOOL IS NOT A TOOL, and this became visible rather than became true on
-- 2026-09-05. Four of the nine things this procedure asks for have always been vanilla
-- WEAPONS with a condition -- the claw bar, the shovel and the sledges -- and a broken
-- one counted, because we only ever asked what type it was. Our own spike maul is a
-- weapon too now, so the case is ours as well. Every vanilla predicate for a tool opens
-- on `not item:isBroken()` (ISDestroyStuffAction:6, ISWorldObjectContextMenu:81), and
-- this is the same rule in the same words.
--
-- IT FAILS OPEN. The test is inside a pcall and a THROW keeps the item: an engine call
-- that goes missing must cost us a refinement, never the whole toolbox -- the mechanic
-- refusing every tool in the game is a worse failure than counting a broken bar.
local function isUsable(it)
    local broken = false
    local okCall = pcall(function() broken = it:isBroken() and true or false end)
    return (not okCall) or (not broken)
end

local function collect(inv, t, seen, out)
    local function take(list)
        if not (list and list.size) then return end
        for i = 0, list:size() - 1 do
            local it = list:get(i)
            local id
            if it then pcall(function() id = it:getID() end) end
            if it and id and not seen[id] and isUsable(it) then
                seen[id] = true
                out[#out + 1] = it
            end
        end
    end
    if t.tag and ItemTag and ItemTag[t.tag] and inv.getAllTagRecurse and ArrayList then
        pcall(function() take(inv:getAllTagRecurse(ItemTag[t.tag], ArrayList.new())) end)
    end
    for _, ft in ipairs(t.types or {}) do
        pcall(function() take(inv:getAllTypeRecurse(ft)) end)
    end
end

--------------------------------------------------------------------------
-- WHERE WE LOOK: HIS BAG **AND** WHAT IS UNDER HIS HAND (owner, 2026-09-04).
--
-- THIS IS A CORRECTNESS FIX WEARING A CONVENIENCE'S CLOTHES, and the weights say so.
-- Two frogs are 60 units and the jack 25 -- against a survivor's base carry of 8, and
-- perhaps 30 with a good bag. **The full kit (~131) cannot be carried by anybody**, and
-- the procedure needs TWO frogs, which is 60 on its own. A well-packed survivor can just
-- about lift ONE (they were 35 until 2026-09-04 and he could not lift even that), and a
-- man who has spent his whole carry on one frog has nowhere to put the jack. So a
-- mechanic that only ever looked in his inventory was one nobody could finish; the
-- depot's own kit is left on the SHED FLOOR precisely because that is where heavy gear
-- lives.
--
-- IT IS VANILLA'S OWN REACH, NOT A NUMBER OF OURS. `ISInventoryPaneContextMenu.
-- getContainers` is the list every vanilla craft, build and repair consumes from: his
-- inventory page's containers (bag, worn, pockets) plus the loot page's -- the 3x3
-- around him, with vanilla's own `canReachTo` wall test and safehouse rule applied when
-- that list was built, and the FLOOR among them. The player has already learned what
-- that list is by crafting out of it, so nothing here has to be explained. Inventing our
-- own radius would be a second answer to a question vanilla has answered.
--
-- HIS OWN INVENTORY IS FIRST IN THE LIST AND THAT IS LOAD-BEARING, not tidiness: `spend`
-- takes the first matches it finds, so the six spikes come out of his pocket before they
-- come out of somebody's crate, and the bar's hand model prefers a tool he is actually
-- holding.
--
-- FAILS BACK TO THE BAG, NOT TO NOTHING. The list is UI-derived, so it does not exist in
-- a harness, on a headless run, or before the loot window has been built; when it cannot
-- be had we search the inventory alone, which is exactly what this did before today. A
-- reach that collapses to "no tools anywhere" would refuse the whole mechanic over a UI
-- that had not woken up yet.
--------------------------------------------------------------------------
function Work.containers(chr)
    local list = {}
    if not chr then return list end
    local inv
    pcall(function() inv = chr:getInventory() end)
    if inv then list[1] = inv end                  -- his own, always first
    local near
    pcall(function()
        near = ISInventoryPaneContextMenu.getContainers(chr)
    end)
    if near and near.size then
        pcall(function()
            for i = 0, near:size() - 1 do
                local c = near:get(i)
                if c and c ~= inv then list[#list + 1] = c end
            end
        end)
    end
    return list
end

--------------------------------------------------------------------------
-- THE SCAN IS CACHED FOR A FEW FRAMES, and that is not premature: `refusal` is asked by
-- `isValid` on EVERY FRAME of a fourteen-minute bar, and it walks nine tools over every
-- container within reach, each walk allocating a Java ArrayList. Searching one inventory
-- was already ~20 recursive scans a frame; searching the floor and a crate as well is
-- four times that, sixty times a second, for a quarter of an hour. This file's own
-- history is a list of per-frame costs paid for nothing (the closure in RR_Ride's brake,
-- the loot panel's rebuild) -- so the answer is kept for `SCAN_MS` and no longer.
--
-- IT IS A WINDOW, NOT A LATCH: anything that CHANGES the toolbox drops it on the spot
-- (`spend` is the only such thing we do), so the staleness can only ever be somebody
-- else's doing, and it costs at most a fifth of a second of a bar that then stops. Set
-- `RR.RerailWork.SCAN_MS = 0` to scan every frame -- the A/B, and the setting to use if
-- a report ever says the bar ran on a tool that had gone.
--
-- THE TABLES ARE REUSED, like RR_API's answers and for the same reason: this is asked
-- sixty times a second. Nothing may hold on to one and expect it to stop changing, and
-- nothing may write into one -- every caller here reads and forgets.
--------------------------------------------------------------------------
Work.SCAN_MS = 200
local scanChr, scanAt, scanHave, scanItems = nil, -1e9, nil, nil

-- NO CLOCK MEANS NO CACHE, not a cache that never expires. `getTimestampMs` is a real
-- B42 global (LuaManager.java:9324) and RR_MPClient already leans on it, but if it ever
-- goes missing the honest failure is to scan every frame -- slow -- rather than to
-- answer for ever out of one stale scan, which is a bar running on a toolbox that is
-- not there. The direction of a fallback is a decision, so it is written down.
local function nowMs()
    local t
    pcall(function() t = getTimestampMs() end)
    return tonumber(t)
end

function Work.invalidateScan()
    scanChr, scanAt, scanHave, scanItems = nil, -1e9, nil, nil
end

local function scan(chr)
    local t = nowMs()
    if t and scanChr == chr and scanItems and (t - scanAt) < (Work.SCAN_MS or 0) then
        return scanHave, scanItems
    end
    local conts = Work.containers(chr)
    local items, have = {}, {}
    for id, tool in pairs(Rerail.TOOLS) do
        local out, seen = {}, {}
        for _, c in ipairs(conts) do collect(c, tool, seen, out) end
        items[id] = out
        have[id]  = #out
    end
    scanChr, scanAt, scanHave, scanItems = chr, t or -1e9, have, items
    return have, items
end

-- itemsFor(chr, toolId) -> the actual items, deduped, HIS FIRST. Used both to count and,
-- for the one consumable, to spend.
function Work.itemsFor(chr, toolId)
    if not (chr and Rerail.TOOLS[toolId]) then return {} end
    local _, items = scan(chr)
    return items[toolId] or {}
end

function Work.countTools(chr)
    if not chr then return {} end
    local have = scan(chr)
    return have
end

--------------------------------------------------------------------------
-- consume(chr, it): destroy ONE item, wherever it was found.
--
-- THE GROUND IS NOT A CONTAINER, AND GETTING THAT WRONG IS SILENT. Since the search
-- reaches the floor, an item we spend may be an `IsoWorldInventoryObject` lying in the
-- shed -- and the floor "container" the loot window shows is a SYNTHETIC one
-- (`ISInventoryPage.GetFloorContainer` = `ItemContainer.new("floor", nil, nil)`, filled
-- from the 3x3's world objects on every refresh and cleared on the next). So `Remove` on
-- it takes the item out of a list that is about to be rebuilt and **leaves the object
-- lying on the ground**: the spikes would be spent and still be there, and the only
-- symptom would be a kit that never runs out.
--
-- Hence the world case is tested FIRST -- a floor item answers `getContainer()` with
-- that synthetic list, so the container branch would swallow it -- and it is unwound
-- with vanilla's own sequence, lifted from `ISGrabItemAction:transferItem`:
--   square:transmitRemoveItemFromSquare(wi) . wi:removeFromWorld() .
--   wi:removeFromSquare() . wi:setSquare(nil) . item:setWorldItem(nil)
-- ...and then the synthetic list is tidied too, so the loot window does not show a
-- phantom until its next refresh.
--
-- THAT SEQUENCE IS THE SINGLEPLAYER ONE, deliberately: `ISGrabItemAction` splits on
-- `isClient()` and posts a transaction instead, and slice 1 does not run on a connected
-- client at all (`Work.begin` returns on `RR.MP.blocked()`). Slice 2 owns the wire; this
-- is the one place in the file that will have to know about it, and it says so here
-- rather than in a design document.
--------------------------------------------------------------------------
local function consume(chr, it)
    if not it then return end
    local wi
    pcall(function() wi = it:getWorldItem() end)
    if wi then
        pcall(function()
            local sq = wi:getSquare()
            if sq then sq:transmitRemoveItemFromSquare(wi) end
            wi:removeFromWorld()
            wi:removeFromSquare()
            wi:setSquare(nil)
            it:setWorldItem(nil)
        end)
        pcall(function()
            local c = it:getContainer()
            if c then c:Remove(it); c:setDrawDirty(true) end
        end)
        pcall(function() ISInventoryPage.renderDirty = true end)
        return
    end
    pcall(function()
        local c = it:getContainer()
        if c then
            c:Remove(it)
            c:setDrawDirty(true)
        else
            chr:getInventory():Remove(it)
        end
    end)
end
Work.consume = consume

--------------------------------------------------------------------------
-- spend(chr, ids): the ONE consumable. Removed from wherever it was actually found --
-- his pocket, a bag inside his bag, a crate at his feet or the floor itself -- because
-- the count that authorised this pass was taken over all of those. His own inventory is
-- first in the search order, so his spikes go before anybody else's.
--
-- THE SCAN CACHE IS DROPPED AFTERWARDS, and that is the whole reason the cache is safe:
-- the only thing in this file that changes the toolbox is this function.
--
-- DEFINED HERE, ABOVE EVERY CALLER, AND THAT IS NOT TIDINESS. A `local function` is in
-- scope only from its own line down, so a caller written above it resolves the name as a
-- nil GLOBAL and throws at the one moment this exists to handle. Met twice in one day on
-- 2026-08-23 (RR_Sound's bellGain, RR_ServiceActions' applyDepotCan) and once more here,
-- the moment the per-pass banking moved up into the action.
--------------------------------------------------------------------------
function Work.spend(chr, ids)
    -- SLICE 2: ON A CONNECTED CLIENT THE REMOVAL IS THE SERVER'S, AND THIS IS THE ONE
    -- PLACE IN THE FILE THAT HAD TO KNOW (the header of `consume` above named it before
    -- there was a server half to name). Taking them here as well would spend twelve
    -- spikes for six: the client would delete its own copies, the server would delete
    -- the originals, and the two removals would race on the same square. The claim rows
    -- the pass was committed with are what the server takes them by, so it takes exactly
    -- the ones this client counted.
    if Work.remote() then return end
    for _, id in ipairs(ids or {}) do
        local t = Rerail.TOOLS[id]
        local list = Work.itemsFor(chr, id)
        local n = math.min(#list, (t and t.qty) or 0)
        for i = 1, n do consume(chr, list[i]) end
    end
    Work.invalidateScan()
end

-- kit(have) -> what the SETUP roll is allowed to look at, and nothing else. Only the
-- frog count moves chance A: everything else on the list is required, so it cannot also
-- be a bonus.
function Work.kit(have)
    return { frogs = (have and have.frog) or 0 }
end

--------------------------------------------------------------------------
-- THE CLAIM (slice 2, 2026-09-04) -- what this client tells the server about the kit,
-- and what it deliberately does NOT tell it.
--
-- A dedicated server has no `ISInventoryPaneContextMenu.getContainers`: that list is
-- built out of the loot window, which exists only where somebody is looking at one. So
-- the count above cannot cross the wire as a count. Owner's decision, 2026-09-04: THE
-- CLIENT NAMES THE ITEMS BY ID AND THE SERVER RE-MEASURES. What travels is a list of
-- (tool, item id) -- ADDRESSES AND NEVER CONCLUSIONS -- and the server finds each one
-- itself, in the squares RR_Rerail says are within reach. It believes nothing here: not
-- the count, not the distance, not which tool an item is.
--
-- FILTERED THROUGH THE SHARED RULE ON THE WAY OUT, WHICH IS THE BELT TO THE SERVER'S
-- BRACES. Vanilla's list is the 3x3 and our own inventory, so it agrees with
-- Rerail.itemInReach by construction -- but it is a UI list, rebuilt on a timer, and one
-- rebuild behind a player who has just walked a tile it holds a container he has left. A
-- claim the server will refuse is a pass the player loses at the end of a bar, so it is
-- dropped here instead.
--
-- CAPPED, because a claim is not an inventory: Rerail.claimCap says how many of each the
-- server ever needs to see, so a survivor with forty planks does not put forty rows on
-- the wire. THE WHOLE KIT AND NOT THIS STAGE'S, deliberately -- the setup roll reads the
-- FROG COUNT on the last pass of a stage that needs no tools at all, so a per-stage claim
-- would arrive at the one moment it is short of the one thing the dice look at.
--------------------------------------------------------------------------
function Work.itemAt(it)
    -- Where this item is, as three tile indices, or nil for "on him". Read off the world
    -- item first for the same reason `consume` tests it first: a floor item answers
    -- getContainer() with the synthetic floor list, so the container branch would swallow
    -- it and report the wrong square.
    local x, y, z
    pcall(function()
        local wi = it:getWorldItem()
        if wi then
            local sq = wi:getSquare()
            if sq then x, y, z = sq:getX(), sq:getY(), sq:getZ() end
            return
        end
        local c = it:getContainer()
        if not c then return end
        if c:getCharacter() ~= nil then return end          -- his bag, or a bag in it
        local par = c:getParent()
        if par then x, y, z = par:getX(), par:getY(), par:getZ() end
    end)
    if x == nil then return nil end
    return math.floor(x), math.floor(y), math.floor(z or 0)
end

function Work.claimRows(chr)
    local rows = {}
    if not chr then return rows end
    local px, py, pz = 0, 0, 0
    pcall(function() px, py, pz = chr:getX(), chr:getY(), chr:getZ() end)
    px, py, pz = math.floor(px), math.floor(py), math.floor(pz or 0)
    for _, toolId in ipairs(Rerail.kitOrder()) do
        local cap, n = Rerail.claimCap(toolId), 0
        for _, it in ipairs(Work.itemsFor(chr, toolId)) do
            if n >= cap then break end
            local id
            pcall(function() id = it:getID() end)
            if id then
                local ix, iy, iz = Work.itemAt(it)
                local ok = (ix == nil)
                        or Rerail.itemInReach(ix - px, iy - py, iz - pz)
                if ok then
                    n = n + 1
                    rows[#rows + 1] = { t = toolId, i = id }
                end
            end
        end
    end
    return rows
end

--------------------------------------------------------------------------
-- remote(): is the pass the SERVER's to bank? True on a connected client and nowhere
-- else -- RR_MPClient.lua opens on `if not isClient() then return end`, so the global is
-- the discriminator every taken file in this mod uses, and the co-op host (where
-- RR_ServerTrain returns on its first line) reads false and keeps the singleplayer path.
--
-- ONE DEFINITION, because four things branch on it: whether a pass is committed or
-- written, whether the spikes are taken here or there, whether the dice are thrown here
-- or there, and whether a job written into modData would be fighting the wire.
--------------------------------------------------------------------------
function Work.remote()
    return RR.MPClient ~= nil
end

--------------------------------------------------------------------------
-- worldTiming(): tell the pure module which world this client is in, so one pass is
-- C.MP_TIME_FAC of its singleplayer length on a server and its full length in solo.
--
-- IT IS NOT Work.remote(). That one asks "whose pass is this to bank" and answers off
-- RR.MPClient, which the CO-OP HOST does not have; this one asks "can this world skip
-- time", and the co-op host cannot -- SpeedControls.getCurrentGameSpeed (:133) returns
-- 1 whenever `GameClient.client || GameServer.server`, and he is the first of those.
-- Two questions that happen to be true together most of the time are still two
-- questions, and collapsing them is how RR_Ride came to test "is the local player
-- ABOARD" while meaning "is he the DRIVER" (defect (BC)).
--
-- CALLED TWICE, ON PURPOSE. On OnGameStart because a menu, a tooltip or an estimate can
-- be drawn before any bar exists -- and because at FILE LOAD the flags are not yet
-- meaningful (RR_MP caches for exactly this reason: the client has not connected). And
-- again in the action's own constructor, which is the one moment the number is actually
-- spent: a bar sized on a stale mode is a bar the server's pace guard would refuse.
--------------------------------------------------------------------------
function Work.worldTiming()
    local c, s = false, false
    pcall(function() c = isClient() == true end)
    pcall(function() s = isServer() == true end)
    return Rerail.setWorld(Rerail.multiplayerWorld(c, s))
end

--------------------------------------------------------------------------
-- commit(chr, e, job): ONE PASS, ASKED FOR. The client keeps the bar, the animation, the
-- endurance, the metabolism and the sound -- all local, all cosmetic -- and the server
-- keeps the job, the spikes and the dice.
--
-- IT NAMES THE PHASE AND NOT THE PASS NUMBER, and that is the two-worker rule in one
-- line. A pass of the skid is a pass of the skid whoever else banked one a second ago;
-- checking the pass INDEX would have made the second man's forty seconds of work a
-- rejection every time both bars crossed a boundary together, which is the opposite of
-- the help the owner asked for. The phase is what has to agree, because a pass banked
-- against the wrong phase is work credited to a job that has moved on -- which is exactly
-- what a failed attempt does to it.
--------------------------------------------------------------------------
--
-- A CAR IS NAMED BY ITS OWN ANIMAL ID (step 4f, audit F3). A car target holds no `id` of its own --
-- it is not a record -- and this used to require `e.id`, so a car's pass was SILENTLY NEVER SENT: no
-- refusal, no line, a bar that ran to its end and banked nothing (the shape of defect (R)). It is
-- sent as `car = <animal id>` now, which the server answers above its 12-tile gate on HER (a car of a
-- cut has no her) with the reach measured to the car's own hull.
--------------------------------------------------------------------------
function Work.commit(chr, e, job)
    if not (chr and e and job) then return false end
    local args
    if e.isCarTarget then
        if e.carId == nil then return false end
        args = { car = e.carId, op = "rerail", stage = job.stage, rows = Work.claimRows(chr) }
    else
        if not e.id then return false end
        args = { id = e.id, op = "rerail", stage = job.stage, rows = Work.claimRows(chr) }
    end
    local sent = false
    pcall(function()
        sendClientCommand(chr, "RailroaderMP", "fuel", args)
        sent = true
    end)
    return sent
end

--------------------------------------------------------------------------
-- WHAT A TOOL LOOKS LIKE AND WHAT IT IS CALLED -- for the context-menu shopping list.
--
-- itemName(toolId): the item's own display name, in the player's language, straight out
-- of the scripts. `getItemNameFromFullType` is vanilla's own call for this (the build
-- menu's material list uses it), so a translated name costs us nothing and no name of
-- ours can drift from the item's.
--
-- iconTag(toolId): an `<IMAGE:...>` tag for the tooltip, or nil.
--
-- THE NAME OF AN ITEM'S ICON IS `Item_ .. scriptItem:getIcon()`, not its fullType and
-- not a file path -- InventoryItem.java:1847 and :2362 resolve their own icon exactly
-- that way. It goes through Texture.getSharedTexture, which is what the Lua global
-- getTexture is (LuaManager.java:8404-8409), so it finds icons inside the .pack
-- ATLASES as well as loose files: vanilla's shovel and our RR_RailFrog.png alike. Note
-- the icon name is often NOT the item name -- Base.Sledgehammer's icon is `Sledgehamer`,
-- vanilla's own typo, and Base.RailroadSpikePullerOld's is `SpikePuller_Vintage`.
--
-- PROBED, NOT ASSUMED. getTexture returns nil for a name it cannot find, and
-- ISRichTextPanel keeps that nil and draws it a frame later, inside vanilla UI code we
-- do not control. So the texture is fetched here and the tag is only emitted if it
-- resolved; a missing icon costs its row a picture and nothing else.
--------------------------------------------------------------------------
local function firstType(toolId)
    local t = Rerail.TOOLS[toolId]
    return t and t.types and t.types[1] or nil
end

function Work.itemName(toolId)
    local ft = firstType(toolId)
    if not ft then return tostring(toolId) end
    local n
    pcall(function() n = getItemNameFromFullType(ft) end)
    if n and n ~= "" then return n end
    return (ft:gsub("^Base%.", ""))
end

function Work.iconName(toolId)
    local ft = firstType(toolId)
    if not ft then return nil end
    local icon
    pcall(function()
        local si = ScriptManager and ScriptManager.instance and ScriptManager.instance:getItem(ft)
        if not si then return end
        if si.getIcon then icon = si:getIcon() end
        -- ...AND SOME ITEMS HAVE NO `Icon` AT ALL, WHICH IS NOT THE SAME AS HAVING NO
        -- PICTURE (owner, 2026-09-04: half the shopping list came up blank). The claw bar
        -- is one: `Base.RailroadSpikePuller` declares `IconsForTexture = SpikePuller1;
        -- SpikePuller2` and no `Icon`, i.e. a set of variants the engine picks from per
        -- instance rather than one fixed name. Vanilla's own inventory falls back the same
        -- way (Item.getIconsForTexture), so the first variant is the item's picture as far
        -- as a shopping list is concerned.
        if (not icon or icon == "") and si.getIconsForTexture then
            local list
            pcall(function() list = si:getIconsForTexture() end)
            if list and list.size and list:size() > 0 then icon = list:get(0) end
        end
    end)
    if not icon or icon == "" then return nil end
    return "Item_" .. icon
end

Work.ICON_PX = 24        -- tooltip rows are one line tall; 32 makes the list crawl

-- iconLookup(toolId) -> texture, the string that resolved it.
--
-- ONE LOOKUP, TWO CONSUMERS: the tooltip's rich-text tag and the context-menu entry's
-- icon. They must not drift, and neither may guess -- see the rule below.
--
-- PROBE WITH THE CONSUMER'S OWN LOOKUP, ON THE CONSUMER'S OWN STRING -- and that is the
-- rule this cost twice in one day (owner, 2026-09-04). `ISRichTextPanel` resolves an
-- `<IMAGE:...>` tag with **`getTexture`** (ISRichTextPanel.lua:157) and keeps the nil, so
-- a tag it cannot resolve is not a missing picture: it is a nil handed to vanilla's
-- renderer a frame later. The first fix probed with `tryGetTexture`, which CAN see our
-- loose files, emitted tags for them, and the panel then failed on the lot -- every icon
-- in the tooltip disappeared, including the vanilla ones that had been working. **A probe
-- that is more capable than the consumer is worse than no probe.**
--
-- What actually separates the two cases is the STRING, not the function.
-- `Texture.getSharedTextureInternal` short-circuits to null for a name with **no dot in
-- it** (Texture.java:537) after the atlases have missed -- so a bare `Item_Spade` finds
-- vanilla's atlas entry and a bare `Item_RR_RailFrog` can never find anything. Given a
-- PATH it goes on to ZomboidFileSystem and loads the file, which is how our own
-- `TEX_SLEEP = "media/ui/vehicles/vehicle_sleep.png"` has always worked -- and how
-- vanilla's own context menu names a loose icon (ISContextMenu.lua:906).
--
-- So: the bare name (vanilla's atlas), then the path (ours), with getTexture both times.
--------------------------------------------------------------------------
function Work.iconLookup(toolId)
    local name = Work.iconName(toolId)
    if not name then return nil, nil end
    for _, cand in ipairs({ name, "media/textures/" .. name .. ".png" }) do
        local tex
        pcall(function() tex = getTexture(cand) end)
        if tex then return tex, cand end
    end
    return nil, nil
end

function Work.iconTag(toolId)
    local tex, cand = Work.iconLookup(toolId)
    if not tex then return nil end
    return "<IMAGE:" .. cand .. "," .. Work.ICON_PX .. "," .. Work.ICON_PX .. ">"
end

--------------------------------------------------------------------------
-- THE CONTEXT-MENU ENTRY'S OWN PICTURE (owner, 2026-09-04). A `Rerailing: ...` line with
-- nothing beside it sits oddly among vanilla's world entries, which mostly carry one.
--
-- It is the TRACK JACK's (owner's choice), and it is taken from the item rather than
-- drawn: the jack is the tool this job is *about* -- five of the twenty-three passes are
-- somebody standing on one -- and reusing the item's own icon means the entry, the
-- shopping list and the player's inventory can never show three different pictures of the
-- same object. `MENU_TOOL` is a live knob if a different one ever reads better; anything
-- in Rerail.TOOLS works, and a tool whose icon does not resolve costs the entry its
-- picture and nothing else.
--------------------------------------------------------------------------
Work.MENU_TOOL = "jack"

function Work.menuIcon()
    local tex = Work.iconLookup(Work.MENU_TOOL)
    return tex
end

--------------------------------------------------------------------------
-- REACH. The same measure the E key boards her by -- distance to the DRAWN HULL, not to
-- the centre of a seventeen-tile body. Ride.MOUNT_REACH is published for exactly this,
-- so the offer and the work cannot disagree about what "beside her" means.
--------------------------------------------------------------------------
Work.REACH = 2.0

--------------------------------------------------------------------------
-- A CAR AS A TARGET (Task 3.B-2, step 3f-3; owner 2026-09-19).
--
-- Everything in this file takes `e`, the record of a derailed locomotive. A derailed CAR is not
-- a record: it is unit i of a train or of a standing cut, and it CHANGES RECORD while the job
-- is under way -- a lying cut is coupled onto by the locomotive that will pull it (3c at a
-- walk), and from then on the car is a unit of HER train. So a car target holds nothing but the
-- car's animal id and finds its record and index on every read (`rec`, `unit`, `u`, `animal`
-- through __index), which is what lets a bar started on the cut run on after the coupling.
--
-- What a car target changes, and nothing else:
--   * the JOB lives on the CAR's animal (the same three keys) and carries kind = "car", which
--     is what gives it RR_Rerail.C.CAR_PASSES (18 passes, not 23);
--   * reach is to the CAR's hull (its own gauge, on its frozen wreck pose);
--   * the pull is made from the cab of the locomotive COUPLED to it, with her diesel turning,
--     by a man licensed for THAT locomotive who also holds the train-handling permit (owner:
--     "locomotives will differ, so the licence for the locomotive plus the book about trains");
--     no locomotive on the car, or one herself off the rails, is refused first (RR_Rerail);
--   * a successful pull lifts THIS car (RR_Cars.rerailUnit), not the train.
-- ON A SERVER SINCE STEP 4f: the job rides the wire as `j` (jobOf reads it), a pass is committed by
-- the car's animal id (commit), and the server answers with the same rules (RR_ServerTrain.serviceCar).
--------------------------------------------------------------------------
local _recs = {}
local function allRecords()
    if RR.Body and RR.Body.records then return RR.Body.records(_recs) end
    return (RR.TrainEntity and RR.TrainEntity.active) or {}
end
local function findCar(id)
    if id == nil then return nil end
    for _, r in ipairs(allRecords()) do
        local units = r.units
        if units then
            local hi = RR.Cars and RR.Cars.headIndex and RR.Cars.headIndex(r)
            for i, u in ipairs(units) do
                if u.id == id and i ~= hi then return r, i, u end
            end
        end
    end
    return nil
end
local CarTarget = {}
CarTarget.__index = function(t, k)
    if k == "rec" or k == "unit" or k == "u" or k == "animal" or k == "derailed" then
        local r, i, u = findCar(rawget(t, "carId"))
        if k == "rec" then return r end
        if k == "unit" then return i end
        if k == "u" then return u end
        if k == "animal" then return u and u.animal end
        return (u and u.wreck ~= nil) and true or false
    end
    return nil
end
function Work.carTarget(rec, i)
    local u = rec and rec.units and rec.units[i]
    if not (u and u.id ~= nil) then return nil end
    if RR.Cars and RR.Cars.headIndex and RR.Cars.headIndex(rec) == i then return nil end
    return setmetatable({ isCarTarget = true, carId = u.id }, CarTarget)
end
-- locoOf(e): the locomotive record a target's pull is made from -- the record itself for her,
-- the train the car is coupled into for a car, nil for a car in a standing cut.
local function locoOf(e)
    if not (e and e.isCarTarget) then return e end
    local r = e.rec
    if not r then return nil end
    -- a standing cut has no head (RR_Cars.headIndex answers nil), which is the whole test
    if RR.Cars and RR.Cars.headIndex and RR.Cars.headIndex(r) == nil then return nil end
    return r
end
Work.locoOf = locoOf

local function carHullDistance(chr, e)
    local r, i = e.rec, e.unit
    if not (r and i and RR.Body and RR.Body.trainPose and RR.Body.trainGauge) then return nil end
    local p = RR.Body.trainPose(r, i)
    local g = RR.Body.trainGauge(r, i, 0.7)
    if not (p and g) then return nil end
    local d
    pcall(function() d = RR.Body.hullDistanceBox(p, g.hh, g.wh, chr:getX(), chr:getY()) end)
    return d
end

function Work.hullDistance(chr, e)
    if chr and e and e.isCarTarget then return carHullDistance(chr, e) end
    if not (chr and e and e.animal) then return nil end
    local pose = e.derailPose or e.lastPose
    if not (pose and RR.Body and RR.Body.hullDistance) then return nil end
    local size = 0.7
    pcall(function() size = e.animal:getAnimalSize() end)
    local d
    pcall(function() d = RR.Body.hullDistance(pose, size, chr:getX(), chr:getY()) end)
    return d
end

function Work.reach(chr, e)
    local d = Work.hullDistance(chr, e)
    if d == nil then return false end
    local r = (RR.Ride and RR.Ride.MOUNT_REACH) or Work.REACH
    return d <= r
end

--------------------------------------------------------------------------
-- THE JOB, on the record. Read through the shared codec so the three key names have one
-- definition (RR_Rerail.KEY_STAGE/PASS/FAILS) -- they are a save format, and a rename
-- that reached one file and not the other would lose every job in progress in every save.
--------------------------------------------------------------------------
function Work.jobOf(e, pro)
    if not e then return Rerail.newJob() end
    -- A CAR's job is re-read from its animal every time (3f-3): something other than this file
    -- writes it -- a train shoving the car back (RR_Cuts.knockBackJobs) -- and a cached copy
    -- would let a running bar bank its passes on top of the rollback.
    --
    -- ON A CONNECTED CLIENT a car's job is the WIRE's (step 4f): the server keeps it on the car's
    -- animal and sends it as `j` in the car's wire entry, which RR_Consist.readWire puts on the unit
    -- as `u.job`. The animal's modData here is a replica nobody keeps current, exactly as for her.
    if e.isCarTarget and Work.remote() then
        local u = e.u
        e.job = Rerail.normalise(u and u.job or nil)
    elseif not e.job or e.isCarTarget then
        local md
        if e.animal then pcall(function() md = e.animal:getModData() end) end
        e.job = Rerail.readJob(md)
    end
    if e.isCarTarget then e.job.kind = "car" end
    return Rerail.normalise(e.job, pro)
end

-- saveJob(e, job): bank a pass. Writes the record AND modData in the same breath,
-- because a record advanced past a write that never happened is the one state this
-- mechanic must never be in.
function Work.saveJob(e, job)
    if not e then return end
    -- SLICE 2: ON A CONNECTED CLIENT THE JOB IS NOT OURS TO WRITE. It arrives in the
    -- snapshot (`js`/`jp`/`jf`, MP_WIRE_PROTOCOL 3.4) and the animal's modData here is a
    -- replica the server overwrites on its own schedule -- so a write would be a second
    -- source of one truth, and the two would disagree for exactly as long as it took the
    -- next packet to arrive. Everything that reads `e.job` reads the wire's copy.
    if Work.remote() then return end
    e.job = Rerail.normalise(job)
    if e.isCarTarget then e.job.kind = "car" end
    if e.animal then
        pcall(function() Rerail.writeJob(e.animal:getModData(), e.job) end)
    end
end

--------------------------------------------------------------------------
-- inCab(): SERVICING IS AN OUTSIDE JOB (defect (AQ), owner 2026-08-28). The reason
-- applies here word for word and rather harder: this whole mechanic is built on a reach
-- to the drawn hull, and the driver's seat is the one point in the world where that
-- distance is ZERO AND CANNOT FAIL -- so the strongest refusal in the procedure would
-- have been its weakest. A man in the seat would be jacking a truck he is sitting on.
--
-- It stands ABOVE Rerail.refusal rather than inside it, exactly as RR_Ride keeps one
-- line above RR_Engine.startRefusal: where a UI puts a player is a fact about a UI, not
-- a fact about a locomotive, and the pure rule must not learn about seats.
--
-- WHEN THE STAGE-5 CONTROL-STAND READOUT LANDS (slice 2, spec section 10.4) THIS IS THE
-- REVISITED 2026-09-04 AND THE LINE IS GONE: the pull IS a cab job now, which is what the
-- approved spec's own row has said all along ("into the cab, creep, out, look") and what
-- `met = DrivingCar` on that stage was quietly recording while every phase ran from the
-- ground. The rule lives in RR_Rerail.refusal; this only answers the two questions it
-- asks -- am I in THIS locomotive's cab, and is her diesel turning.
--
-- IN **THIS** ONE'S CAB, not in any cab, and that matters the day a second locomotive is
-- standing next to the wreck: sitting in a healthy engine two hundred tiles away must not
-- let you pull a derailed one onto the frogs. (The four working stages ask the weaker
-- question -- "seated at all" -- because for them the seat is a REFUSAL, and refusing a
-- man who is in the wrong cab is right too.)
--------------------------------------------------------------------------
local function inCab(e)
    local cur = RR and RR.Ride and RR.Ride.current
    if cur == nil then return false end
    if e == nil then return true end
    if e.isCarTarget then return locoOf(e) ~= nil and cur == locoOf(e) end   -- her cab, for a car
    return cur == e
end
Work.inCab = inCab

--------------------------------------------------------------------------
-- engineOn(e): is her diesel actually turning. Not "can it be started", not "is the
-- battery alive" -- the pull is a locomotive under power easing herself up a ramp, and
-- there is no other way to do it.
--------------------------------------------------------------------------
local function engineOn(e)
    e = locoOf(e)
    return (e and e.engine and e.engine.running) == true
end
Work.engineOn = engineOn

--------------------------------------------------------------------------
-- crewBusy(chr, e) -> the crew rule's refusal key, or nil (run 4 #15).
-- The SERVER decides who is on the crew (RR_ServerTrain.crewNote) and puts it on the wire --
-- her snapshot's `jc`, a car's `j.k` -- so the menu greys the entry with the reason the server
-- would answer. Solo has one worker and no such field, so it is always nil there.
--------------------------------------------------------------------------
function Work.crewBusy(chr, e)
    if not (chr and e and Rerail.crewBusy and Rerail.crewDecode) then return nil end
    local s = e.isCarTarget and (e.u and e.u.rerailCrew) or e.rerailCrew
    if type(s) ~= "string" or s == "" then return nil end
    local me
    pcall(function() me = chr:getOnlineID() end)
    return Rerail.crewBusy(Work.jobOf(e), Rerail.crewDecode(s), me, inCab(e))
end

--------------------------------------------------------------------------
-- ctx(chr, e, pro, have): everything Rerail.refusal asks about, gathered from the world.
-- `busy` is the crew rule (run 4 #15, Work.crewBusy): nil in solo, the server's crew in MP.
--------------------------------------------------------------------------
function Work.ctx(chr, e, pro, have)
    if e and e.isCarTarget then
        local loco = locoOf(e)
        local consist = false
        local L = RR and RR.Licence
        if not (L and L.mayConsist) then consist = true      -- fail OPEN, like isLicensed
        else pcall(function() consist = L.mayConsist(chr) == true end) end
        return {
            derailed = e.derailed == true,
            busy     = Work.crewBusy(chr, e),
            reach    = Work.reach(chr, e),
            have     = have or Work.countTools(chr),
            car          = true,
            hasLoco      = loco ~= nil,
            locoDerailed = (loco and loco.derailed) == true,
            licensed = loco ~= nil and Work.isLicensed(chr, loco) or false,
            consist  = consist,
            inCab    = inCab(e),
            engineOn = engineOn(e),
            driverAboard = Work.driverAboard(e),
            pro      = pro,
        }
    end
    return {
        derailed = (e and e.derailed) == true,
        busy     = Work.crewBusy(chr, e),
        reach    = Work.reach(chr, e),
        have     = have or Work.countTools(chr),
        licensed = Work.isLicensed(chr, e),
        inCab    = inCab(e),
        engineOn = engineOn(e),
        -- ...and whether ANYBODY is in her seat, which is a different question from the
        -- line above and is what lets the pull have a ground role (2026-09-06).
        driverAboard = Work.driverAboard(e),
        pro      = pro,
    }
end

--------------------------------------------------------------------------
-- driverAboard(e): is somebody in her driver's seat -- anybody, including me.
--
-- Solo reads RR_Ride's own seat; a connected client reads `drv` off the snapshot, which
-- is on the wire already (MP_WIRE_PROTOCOL 3.1) and needs nothing new. The ground role of
-- the pull is gated on this, because a signalman without an engineer is a man waving at
-- nobody -- and without it an unlicensed player could work the whole pull from the
-- ballast, which would make the licence gate nothing at all.
--------------------------------------------------------------------------
function Work.driverAboard(e)
    if e and e.isCarTarget then e = locoOf(e) end
    if not e then return false end
    if e.driver ~= nil then return true end          -- multiplayer: straight off the wire
    return (RR and RR.Ride and RR.Ride.current == e and not e.passenger) == true
end

--------------------------------------------------------------------------
-- spotter(chr, e): is there somebody ELSE standing at the hull, watching the wheel.
--
-- THE BONUS IS FOR EYES ON IT NOW, NOT FOR HAVING HELPED EARLIER, and that is what keeps
-- it out of the save and off the wire entirely: both ends answer it from what they can
-- already see, so the tooltip's odds and the server's roll cannot disagree. A flag banked
-- on the job would have needed a field in the save format AND one on the wire, and the
-- client's tooltip would have been wrong until the next packet.
--
-- The test is exactly the ground role's own admission test -- another player, not aboard,
-- within working reach of her -- so "who may help" and "whose presence counts" are one
-- question with one answer rather than two that drift.
--
-- It is deliberately NOT "he must have banked a pass". Standing where he can see the
-- wheel IS the contribution; a man who did that and nothing else has done the job the
-- prototype gives him.
--------------------------------------------------------------------------
function Work.spotter(chr, e)
    if not (chr and e) then return false end
    local found = false
    pcall(function()
        local list = getOnlinePlayers()
        if not (list and list.size) then return end
        for i = 0, list:size() - 1 do
            local p = list:get(i)
            if p and p ~= chr and not Work.aboard(p, e) and Work.reach(p, e) then
                found = true
                return
            end
        end
    end)
    return found
end

-- aboard(p, e): is this player in her cab. Multiplayer answers by online id off the
-- snapshot; solo has one player and RR_Ride's own seat answers for him.
function Work.aboard(p, e)
    if e and e.isCarTarget then e = e.rec end
    if not (p and e) then return false end
    local id
    pcall(function() id = p:getOnlineID() end)
    if id ~= nil then
        if e.driver == id then return true end
        if e.passengers and e.passengers[id] ~= nil then return true end
        return false
    end
    return (RR and RR.Ride and RR.Ride.current == e) == true
end

--------------------------------------------------------------------------
-- refusal(chr, e) -> key, job, have, pro  --  a nil key means the pass may be worked.
-- ONE function, asked by the menu (to grey the entry and say why), by the action's
-- isValid (every frame of the bar) and by the console helper. Three copies of this
-- question is how the two ends of the repair mechanic came to disagree.
--------------------------------------------------------------------------
function Work.refusal(chr, e)
    local pro  = Work.isPro(chr)
    local job  = Work.jobOf(e, pro)
    if not (chr and e) then return "IGUI_RR_Rerail_Reject_NotDerailed", job, {}, pro end
    -- The blanket "not from the seat" line used to be HERE, above everything, and it had
    -- to move: it is true of four stages out of five and false of the fifth. It is now one
    -- of the ordered refusals in Rerail.refusal, keyed on the stage, so the mod still has
    -- exactly ONE place that decides where a worker has to stand.
    local have = Work.countTools(chr)
    return Rerail.refusal(job, Work.ctx(chr, e, pro, have)), job, have, pro
end

--------------------------------------------------------------------------
-- labelText(job, pro): "3/5 . Skidding the truck to the track . pass 5 of 8".
--
-- ONE STRING THAT ANSWERS FOUR QUESTIONS -- which stage, how many stages there are,
-- where inside this one, and (because it is on screen for all thirty-seven seconds of
-- every pass) whether the game has frozen. It is the surface the owner's UX requirement
-- leans on hardest, and it costs one vanilla setJobType.
--------------------------------------------------------------------------
-- ONE NAME PER PHASE, AND IT DOES NOT MOVE WHILE THE PHASE RUNS (owner, 2026-09-03).
--
-- It used to carry the pass counter -- "3/5 . Skidding the truck . pass 5 of 8" -- and
-- the owner's report on the first screenshot is the reason that is gone: the context-menu
-- entry was named after it, so THE ENTRY RENAMED ITSELF EVERY THIRTY-SEVEN SECONDS. A
-- player who has walked away and come back is hunting for "rerailing" in a right-click
-- menu and finds a sentence about skidding a truck; he cannot even tell it is the same
-- feature. A menu entry is a NAME, and a name that changes is not one.
--
-- So: "phase 3 of 5 - Skidding the truck to the track", stable from the first pass of the
-- phase to the last, and the menu puts "Rerailing:" in front of it so every state of this
-- mechanic sorts and reads under one word. Where he is INSIDE the phase is the progress
-- bar's job, and how much is left overall is the tooltip's.
function Work.phaseText(job, pro)
    local p = Rerail.labelParts(job, pro)
    return txt("IGUI_RR_Rerail_Phase", p.stage, p.stages, txt(p.labelKey or ""))
end

-- The menu entry: always the same first word, whatever state the job is in.
function Work.menuText(job, pro)
    return txt("IGUI_RR_Rerail_Menu", Work.phaseText(job, pro))
end

--------------------------------------------------------------------------
-- nearestWreck(chr): the derailed locomotive nearest this character, by HULL. Used by
-- the console helpers; the menu has its own two anchors and does not need it.
--------------------------------------------------------------------------
function Work.nearestWreck(chr)
    local TE = RR.TrainEntity
    if not (chr and TE and TE.active) then return nil end
    local best, bestD
    for _, e in ipairs(TE.active) do
        if e.derailed then
            local d = Work.hullDistance(chr, e) or 1e9
            if (not bestD) or d < bestD then best, bestD = e, d end
        end
    end
    -- ...and a derailed CAR, of a train or of a standing cut (3f-3), when it is nearer
    for _, r in ipairs(allRecords()) do
        if r.units then
            for i, u in ipairs(r.units) do
                if u.wreck then
                    local t = Work.carTarget(r, i)
                    local d = t and carHullDistance(chr, t) or nil
                    if d and ((not bestD) or d < bestD) then best, bestD = t, d end
                end
            end
        end
    end
    return best
end

--------------------------------------------------------------------------
-- THE DEBUG OVERRIDES, published on RR.Rerail because that is the name a tester types.
-- The pure FILE stays pure: these are defined here, in the adapter, and bound onto the
-- table the shared module published -- exactly as RR_APIClient binds its record list
-- onto RR.API.
--
-- Gated on RR.Debug (a shipping build has it off), because one is a teleport through
-- three and a half hours of work and the other rigs the dice. Without them a single
-- acceptance pass costs fourteen real minutes, which is how acceptance lists come to be
-- half run and then written up as passed.
--------------------------------------------------------------------------
Work.chanceOverride = nil       -- { a = , b = } or nil, each 1 = always / 0 = never

function Rerail.setChance(a, b)
    if not (RR.Debug and RR.Debug.isOn()) then
        print("[Railroader] RR.Rerail.setChance: debug is off (RR.Debug.set(true)).")
        return
    end
    if a == nil and b == nil then
        Work.chanceOverride = nil
        print("[Railroader] rerail: rolls back to the real chances.")
        return
    end
    Work.chanceOverride = { a = tonumber(a), b = tonumber(b) }
    print(string.format("[Railroader] rerail: FORCED chances A=%s B=%s (debug).",
          tostring(Work.chanceOverride.a), tostring(Work.chanceOverride.b)))
end

function Rerail.skipTo(stage, pass)
    if not (RR.Debug and RR.Debug.isOn()) then
        print("[Railroader] RR.Rerail.skipTo: debug is off (RR.Debug.set(true)).")
        return
    end
    local p = getPlayer()
    local e = Work.nearestWreck(p)
    if not e then print("[Railroader] rerail: no derailed locomotive found."); return end
    local pro = Work.isPro(p)
    local cur = Work.jobOf(e, pro)
    local j = Rerail.normalise({ stage = stage, pass = pass or 0,
                                 fails = cur.fails, kind = cur.kind }, pro)
    Work.saveJob(e, j)
    print(string.format("[Railroader] rerail: jumped to stage %d (%s), pass %d of %d%s.",
          j.stage, tostring((Rerail.stage(j.stage) or {}).id), j.pass,
          Rerail.stagePasses(j.stage, pro, j.kind), e.isCarTarget and " (a CAR)" or ""))
end

--------------------------------------------------------------------------
-- THE GUARANTEED KIT MOVED OUT OF THIS FILE ON 2026-09-05, AND THE MOVE IS THE FIX.
--
-- `Work.SEED_ITEMS` and `Work.seedDepot` lived here and were called from
-- `RR_Depot.tryKit` -- two CLIENT files, both opening on `if isClient() then return end`
-- -- so **a dedicated server placed no kit at all**. The owner met that during the
-- slice-2 acceptance run (2026-09-05) and worked round it from the server console.
--
-- What is in a kit is pure data in shared/Railroader/RR_Sites.lua now, and the placing
-- is server/Railroader/RR_ServerKit.lua -- `media/lua/server/` is loaded in singleplayer
-- AND on a dedicated server, i.e. exactly the two processes that own a world, so one
-- definition covers both. Nothing in this file calls it, deliberately: a second entry
-- point into a once-per-world placement is how the same shelf comes to be stocked twice.
--------------------------------------------------------------------------

--========================================================================
-- RR_RerailPassAction  -- ONE pass.
--========================================================================
--========================================================================
-- RR_RerailPassAction -- ONE WHOLE PHASE, as one progress bar.
--
-- IT USED TO BE ONE BAR PER PASS, and the owner's report on the first screenshot is why
-- it is not: eight consecutive thirty-seven-second bars for the skid, each announcing
-- "pass 5 of 8", is a mechanic that looks complicated and reads as busywork. *If a thing
-- happens ten times in a row, the player does not need it numbered from one to ten -- he
-- needs to be told he is doing that thing.* So the skid is one bar, named "phase 3 of 5 -
-- Skidding the truck to the track", and it stays that from the first jack-and-pack to the
-- last.
--
-- AND IT COSTS NOTHING, BECAUSE THE PASS IS THE SAVE UNIT AND THE BAR IS A UI UNIT -- they
-- were only ever the same thing by accident. This action's bar spans the passes remaining
-- in ONE phase, and as the bar advances it BANKS a pass on the locomotive every time the
-- delta crosses the next pass boundary. So:
--   * the player sees one bar with one name per phase;
--   * an interruption still loses AT MOST ONE PASS -- ten game minutes -- exactly as
--     section 9 requires, because everything up to the last boundary is already on the
--     locomotive;
--   * and a phase resumed after a walk-away covers only the passes still owed, so the bar
--     is short when the work nearly is.
-- Vanilla's own long job works the same way: a book is one action and stores its progress
-- per PAGE on the item. Pages are not shown one bar at a time either.
--
-- update() banks up to (remaining - 1); perform() banks the last one. Keeping the stage
-- transition out of update() means "the phase finished" has exactly one place to happen.
--========================================================================
RR_RerailPassAction = ISBaseTimedAction:derive("RR_RerailPassAction")

--------------------------------------------------------------------------
-- new(character, rec, job): `job` is an OPTIONAL override, and it exists for exactly one
-- caller -- the auto-queue at the end of perform(), on a connected client.
--
-- WITHOUT IT THE MECHANIC STOPS DEAD AT EVERY PHASE BOUNDARY ON A SERVER, and it would
-- have shipped that way. The last pass of a phase is COMMITTED here and answered by the
-- server on its own frame -- a dedicated server runs its update at 10 Hz by design
-- (GameServer.java:822), so the wire is up to a tenth of a second behind at the exact
-- moment perform() queues the next bar. A bar sized from `Work.jobOf` in that instant is
-- sized for the phase that has just ENDED: its first commit names the old phase, the
-- server refuses it as PhaseMoved, and the player has to click again after every one of
-- the five. Worse, `isValid` would then end it with "Someone else finished that phase" --
-- a message that is true of the case it was written for and a lie about this one.
--
-- So the queued bar is opened from the SHADOW, which is this bar's own reckoning of the
-- passes it asked for and is therefore already past the boundary. If the server disagrees
-- (a helper closed the phase, or the attempt failed and threw the job backwards) the first
-- commit is refused and the bar ends, which is the honest outcome and the one the halo is
-- actually about. Solo passes nothing and reads the locomotive, exactly as before.
--------------------------------------------------------------------------
function RR_RerailPassAction:new(character, rec, job)
    local o = ISBaseTimedAction.new(self, character)
    -- Before anything is measured: this bar's length, the estimate it will print and the
    -- pace the server will hold it to are all functions of the world we are in.
    Work.worldTiming()
    o.rec              = rec
    o.pro              = Work.isPro(character)
    o.job              = job and Rerail.normalise(job, o.pro) or Work.jobOf(rec, o.pro)
    -- A CAR's bar is sized from the CAR's passes (3f-3). The job handed in by the auto-queue is
    -- the previous bar's shadow, and a job read off a target is already a car's -- but the kind
    -- is the TARGET's, so it is set from the target and never trusted to have survived a copy.
    -- (Owner, in game 2026-09-19: sized with HER passes, a car's 3-pass lift ended the bar at
    -- 60 %, said "someone else finished that phase" and never rang the phase-done cue.)
    if rec and rec.isCarTarget then o.job.kind = "car" end
    o.stageIdx         = o.job.stage
    o.stopOnWalk       = true
    o.stopOnRun        = true
    o.caloriesModifier = 4
    -- How many passes this bar covers: what is still owed on THIS phase, never the whole
    -- job. A phase boundary is where the work visibly changes and where the halo speaks.
    o.startPass        = o.job.pass
    o.passes           = math.max(1, Rerail.stagePasses(o.stageIdx, o.pro, o.job.kind) - o.startPass)
    o.banked           = 0
    -- The item the bar hangs its label on: the first tool this phase needs that he is
    -- actually carrying. The pull needs no tools, so it has no item and no inventory
    -- label -- the halo carries that one, and (slice 2) the control stand.
    o.item             = nil
    for _, t in ipairs(Rerail.toolsFor(o.stageIdx)) do
        local list = Work.itemsFor(character, t.id)
        if list[1] then o.item = list[1]; break end
    end
    o.jobType = Work.phaseText(o.job, o.pro)
    -- The remote branch's own reckoning of this bar's passes (see bankTo). Seeded here
    -- from the same job the bar was sized against, so the two can never start apart.
    o.shadow  = { stage = o.job.stage, pass = o.job.pass, fails = o.job.fails, kind = o.job.kind }
    -- The phase's own work bed and how far it carries. nil/0 for the pull, whose sound
    -- is the locomotive.
    local st   = Rerail.stage(o.stageIdx)
    -- WHERE **THIS** WORKER IS, not what the phase is about (2026-09-06). It used to read
    -- the stage, and that was the same answer while the pull had one role. Now it has two:
    -- the man on the ground works the pull as well, and he must be turned to face her and
    -- given the work animation like any other outside job -- reading the stage would have
    -- left him standing with his back to the locomotive doing nothing visible.
    o.inCab    = Work.inCab(rec)
    o.bed      = Rerail.stageSound(o.stageIdx)
    o.bedNoise = Rerail.stageNoise(o.stageIdx)
    o.bedH     = 0
    o.bedAt    = 0
    -- maxTime IS A CONVERSION, NEVER A CONSTANT. Day length varies by preset in vanilla
    -- itself (Apocalypse 90 real minutes to a day, Six Months Later 60), so a flat number
    -- would make the same procedure three hours on one preset and eighty minutes on
    -- another. Strength shortens the muscle stages and not the pull; the pure module owns
    -- both halves of that. Times the passes this phase still owes -- the longest bar in
    -- the job is the skid from cold, 8 x 1800 = 14 400 units, about five real minutes,
    -- comfortably inside vanilla's own 72 000 for the 200-page manual.
    local mpd = 90
    pcall(function() mpd = getGameTime():getMinutesPerDay() end)
    o.maxTime = Rerail.passMaxTime(o.stageIdx, Work.strength(character), mpd) * o.passes
    return o
end

--------------------------------------------------------------------------
-- bankTo(n): bank passes until `n` of this phase's passes are banked, never past the
-- phase's own end. Returns the last event, so perform() can tell "phase done" from
-- "the attempt resolves".
--------------------------------------------------------------------------
function RR_RerailPassAction:bankTo(n)
    local ev
    while self.banked < n do
        -- WHICH JOB THIS PASS IS A PASS OF. Solo reads the locomotive, because the
        -- locomotive is where the last pass was written a moment ago. A CONNECTED CLIENT
        -- CANNOT: its copy comes off the wire and is up to a packet behind the pass it
        -- just committed, so reading it here would ask "what did I finish" and be handed
        -- the answer from before the previous one -- and `ev` (which decides the phase
        -- halo and the roll) would be a pass out for the whole bar. So the remote branch
        -- advances a LOCAL SHADOW through the same pure rule, seeded from the wire when
        -- the bar opened. It is never persisted, never sent and never read by anything
        -- else: it exists to answer a question about THIS bar's own passes.
        local before = (Work.remote() and self.shadow) or Work.jobOf(self.rec, self.pro)
        -- The spikes are charged on the pass that actually drives them, which is the last
        -- pass of the frog phase. Asked BEFORE the advance: consumesOnPass is a question
        -- about the pass being completed.
        local spendIds = Rerail.consumesOnPass(before, self.pro)
        local after
        after, ev = Rerail.advance(before, self.pro)
        -- THE PASS IS THE UNIT OF WORK, OF SAVING **AND OF NETWORK COMMIT** (slice 2).
        -- The two branches do the same thing to the same job through the same pure rule;
        -- what differs is WHO writes it. On a connected client we ask and the answer comes
        -- back in the snapshot, so nothing is advanced locally -- an optimistic write here
        -- would show the player a phase he has not been given and then take it away on the
        -- next packet, which is the shape of every rollback defect in this register.
        -- `ev` is still computed from the pure rule because it is a QUESTION about the
        -- pass that was completed, not a claim about the job.
        if Work.remote() then
            Work.commit(self.character, self.rec, before)
            Work.noteWorked(self.rec)          -- run 4 #17: the watcher speaks to the men who worked
            self.shadow = after
        else
            Work.saveJob(self.rec, after)      -- BANKED, so an interruption cannot undo it
            if spendIds then Work.spend(self.character, spendIds) end
        end
        local xp = Rerail.strengthXp(self.stageIdx)
        if xp > 0 then
            -- addXp, not AddXP: the global routes through GameServer.addXp on a server, so
            -- slice 2 inherits the right behaviour without this line being revisited.
            pcall(function() addXp(self.character, Perks.Strength, xp) end)
        end
        self.banked = self.banked + 1
    end
    return ev
end

function RR_RerailPassAction:isValid()
    local e = self.rec
    if not (e and e.animal) then return false end
    local dead = false
    pcall(function() dead = e.animal:isDead() end)
    if dead then return false end
    -- standing on her WALKWAY (Task 3.H W6): re-railing is ground work (the pull is made SEATED, and a
    -- seated man is not on the walkway) -- a bar running when he climbs on ends
    local LWC = RR.LocoWalkClient
    if LWC and LWC.refuses and LWC.refuses("rerail", self.character) then return false end
    -- RE-CHECKED EVERY FRAME, NOT ONLY AT THE START (spec section 9): the tools may leave
    -- his bag, he may walk out of reach, somebody may lift her with the debug back door,
    -- and the stage may have moved under him. A pass that completed on a toolbox that was
    -- not there is worse than one that stops.
    if Work.refusal(self.character, e) ~= nil then return false end
    -- ...and that it is still the stage this bar was opened for. A failed attempt jumps
    -- the job backwards; finishing the bar afterwards would bank a pass of the wrong work.
    return Work.jobOf(e, self.pro).stage == self.stageIdx
end

function RR_RerailPassAction:waitToStart()
    -- A seated driver is where he is going to be, and RR_Ride owns his facing (it writes
    -- it every tick from the reverser). Turning him here would fight that for the whole
    -- of the pull.
    if self.inCab then return false end
    if self.rec and self.rec.animal then
        pcall(function() self.character:faceThisObject(self.rec.animal) end)
    end
    return self.character:shouldBeTurning()
end

function RR_RerailPassAction:start()
    self.bedH, self.bedAt = 0, 0
    if self.item then
        pcall(function()
            self.item:setJobType(self.jobType)
            self.item:setJobDelta(0.0)
        end)
    end
    -- NO WORK ANIMATION ON THE PULL. `VehicleWorkOnMid` is a man kneeling at a truck; the
    -- pull is a man sitting at the control stand, and RR_Ride has him pinned and posed
    -- already. Playing it would stand him up out of his own seat.
    if not self.inCab then
        pcall(function() self:setActionAnim(Work.ANIM) end)
        pcall(function() self:setOverrideHandModels(self.item, nil) end)
    end
end

function RR_RerailPassAction:update()
    if (not self.inCab) and self.rec and self.rec.animal then
        pcall(function() self.character:faceThisObject(self.rec.animal) end)
    end
    -- THE WORK BED AND THE NOISE, on ISBuildAction's own beat. Started here rather than in
    -- start() so a phase with no bed costs nothing and so the re-start and the noise share
    -- one gate, as vanilla's do.
    if Work.WORK_SOUND and self.bed then
        -- THE BED: re-started as soon as it has run out, so the work is continuous.
        local playing = false
        pcall(function()
            playing = self.bedH ~= 0 and self.character:getEmitter():isPlaying(self.bedH)
        end)
        if not playing then
            local h = Work.bedPlay(self.character, self.bed)
            self.bedH = h
            -- A HANDLE OF 0 IS "the engine does not know that name", and it is silent
            -- rather than an error. Said once per bar, not once per frame: the retry above
            -- is what would otherwise turn one unknown name into sixty log lines a second.
            if h == 0 and not self.bedWarned then
                self.bedWarned = true
                print("[Railroader] rerail: the work sound '" .. tostring(self.bed)
                      .. "' did not start (handle 0) -- the engine does not know that "
                      .. "name, so this phase is silent. RR.RerailWork.soundProbe() lists "
                      .. "every phase's clip.")
            end
        end
        -- THE NOISE, on vanilla's own beat and NOT tied to the clip's length.
        if self.bedNoise and self.bedNoise > 0 then
            local now = 0
            pcall(function() now = getTimestamp() end)
            if (now or 0) >= (self.bedAt or 0) + Work.NOISE_EVERY then
                self.bedAt = now
                -- Same call, same argument order as ISBuildAction:103.
                pcall(function()
                    local chr = self.character
                    addSound(chr, chr:getX(), chr:getY(), chr:getZ(),
                             self.bedNoise, self.bedNoise)
                end)
            end
        end
    end
    if self.item then
        pcall(function() self.item:setJobDelta(self:getJobDelta()) end)
    end
    -- BANK EVERY PASS THE BAR HAS EARNED, up to one short of the phase's end. This is what
    -- makes one bar per phase cost nothing: the player sees a single uninterrupted process,
    -- and the locomotive is written to every ten game minutes underneath it, so a zombie
    -- arriving four fifths of the way through the skid costs him ONE pass and not the
    -- phase. The last pass is left to perform(), so "the phase finished" happens in exactly
    -- one place.
    local d = 0
    pcall(function() d = self:getJobDelta() end)
    local earned = math.floor((d or 0) * self.passes)
    if earned > self.passes - 1 then earned = self.passes - 1 end
    if earned > self.banked then self:bankTo(earned) end
    -- METABOLIC LOAD, WRITTEN EVERY UPDATE AND NOT ONCE. setMetabolicTarget only ever
    -- RAISES the target and the field is reset each frame (Thermoregulator.java:520-523,
    -- 748), so a value written in start() is gone by the next one. Same discipline the
    -- cab's shelter marker lives by. Ninety-five minutes at MET 6 is hunger, thirst and
    -- weight -- that is the lasting cost of this job, not the moodle.
    local met = Rerail.metabolic(self.stageIdx)
    if met and Metabolics and Metabolics[met] then
        pcall(function() self.character:setMetabolicTarget(Metabolics[met]) end)
    end
    -- ENDURANCE, on the ISChopTreeAction channel. For scale, vanilla's standing regen is
    -- 0.000031 on this same unit, so one unit of this work is UNDER the regen: the cost
    -- is the four hours of it and not the instant. Fitness scales what it costs, which is
    -- what makes a weak survivor unable to run two attempts back to back and a fit one
    -- able to -- Fitness earning its place with no gate anywhere.
    local mult = 1
    pcall(function() mult = getGameTime():getMultiplier() end)
    local use = Rerail.enduranceUse(self.stageIdx, Work.fitness(self.character), mult)
    if use > 0 then
        pcall(function() self.character:getStats():remove(CharacterStat.ENDURANCE, use) end)
    end
end

function RR_RerailPassAction:stop()
    if self.item then pcall(function() self.item:setJobDelta(0.0) end) end
    Work.bedStop(self.character, self.bedH)
    self.bedH = 0
    -- SOMEBODY ELSE CLOSED THE PHASE WHILE I WAS WORKING IT, and this is the ONLY way a
    -- second worker can be surprised by the first (owner's decision, 2026-09-04: a helper
    -- makes the work go faster, so both bars run at once on one job). `isValid` ends this
    -- bar the moment the phase moves -- which is right, because the passes it has left to
    -- give belong to work that is finished -- and everything he banked is already on the
    -- locomotive. What was missing is the sentence: a bar that simply stops is the shape
    -- of every defect in this register, and "your mate finished that phase" is a mechanic.
    --
    -- It cannot fire on the ordinary ways out. Walking away, losing the kit and stepping
    -- into the cab all leave the phase where it was and are refused by name; a failed
    -- attempt jumps the phase backwards but resolves in perform(), which never comes here.
    -- only a phase that moved FORWARD was finished by someone else; one that went BACK was a
    -- train shoving the car (3f-3), and that halo is RR_Cuts' to say
    -- (run 4 #17: on a connected client Work.watch says the phase closed -- not twice)
    if self.rec and not Work.remote() and Work.jobOf(self.rec, self.pro).stage > self.stageIdx
       and Work.refusal(self.character, self.rec) == nil then
        halo(self.character, true, txt("IGUI_RR_Rerail_PhaseMoved"))
    end
    ISBaseTimedAction.stop(self)
end

--------------------------------------------------------------------------
-- roll(chr, e, job, pro): the attempt resolves. THE CALLER NEVER DECIDES WHEN -- it is
-- told, by Rerail.advance returning "roll" on the pass that finishes the last stage.
--
-- The dice are thrown HERE and handed IN to the pure resolver, for the reason RR_Engine
-- takes its catch roll from its caller: a pure function that calls a random number
-- generator cannot be tested, and in slice 2 the server owns these two numbers.
--------------------------------------------------------------------------
local function roll(chr, e, job, pro)
    local strength = Work.strength(chr)
    local kit      = Work.kit(Work.countTools(chr))
    local a, b = 1, 1
    pcall(function() a = ZombRandFloat(0, 1); b = ZombRandFloat(0, 1) end)
    local ov = Work.chanceOverride
    if ov then
        -- Debug: force the OUTCOME rather than the odds, by throwing a roll that cannot
        -- land the other side of whatever the real chance happens to be.
        if ov.a then a = (ov.a >= 1) and 0 or 1 end
        if ov.b then b = (ov.b >= 1) and 0 or 1 end
    end
    -- ...and whether anybody was standing at the hull watching the wheel. Solo answers
    -- `false` by construction (one player), so this changes nothing there; the co-op host
    -- is the reason it is wired at all, since a second man really can be stood beside her.
    local helped   = Work.spotter(chr, e)
    local verdict = Rerail.resolve(a, b, kit, strength, pro, helped)
    -- The price in passes is printed HERE and nowhere on screen (see the failure branch
    -- below). It is a diagnostic, so it belongs in the log a bug report carries -- and
    -- `failCost` keeping a reader is the point: a derived number nothing consults is how
    -- this project keeps finding its next defect (`lc` in (R), `rrDirX/Y` in (T)).
    print(string.format(
        "[Railroader] rerail attempt: A=%.3f vs %.3f  B=%.3f vs %.3f  -> %s "
        .. "(fails so far %d, this one costs %d passes)",
        a, Rerail.chanceA(kit, strength), b, Rerail.chanceB(pro, helped), verdict, job.fails or 0,
        (verdict ~= "ok") and Rerail.failCost(verdict, pro) or 0))

    if verdict == "ok" then
        local done = false
        if e.isCarTarget then
            -- a CAR's pull lifts that car and no other unit (3f-3); rerailUnit clears its job
            local r, i = e.rec, e.unit
            done = (r and i and RR.Cars and RR.Cars.rerailUnit and RR.Cars.rerailUnit(r, i)) == true
        elseif RR.TrainEntity and RR.TrainEntity.rerail then
            done = RR.TrainEntity.rerail(e) == true       -- this VOIDS the job
        end
        Work.outcome(chr, done and "lifted" or "liftfail", nil, e.isCarTarget)    -- run 4 #17: one definition
        return
    end

    -- FAILURE IS STILL NAMED -- IT IS NO LONGER ITEMISED (owner, 2026-09-04), and the
    -- distinction is the whole of this edit. The rule this file shipped with was that a
    -- player told only "it didn't work" cannot tell a mechanic from a bug, which is the
    -- history of defects (R), (S) and (AZ); so the halo carried which of the two things
    -- failed, the price in passes, the price in hours, and that the spikes were spent.
    -- Four facts in a message that lasts two seconds is nought facts, and the itemising
    -- was what pushed it past readable.
    --
    -- SO IT IS THREE WORDS, AND THE ITEMS DID NOT VANISH -- THEY MOVED SOMEWHERE THEY CAN
    -- BE READ. The context-menu tooltip standing still under the cursor already carries
    -- the estimate (which visibly JUMPS after a failure -- that is the price, shown rather
    -- than quoted), the number of failures so far, and the phase the job has fallen back
    -- to; the menu entry itself renames to that phase; the spikes are simply gone from the
    -- bag, and the next bar refuses until they are replaced, by name. The console line
    -- above carries the exact pass count for a bug report.
    --
    -- What the halo must still do is say WHICH of the two things went, because the two
    -- cost different work and send the player back to different places -- and it does,
    -- with a separate line each. That is the "named" half, and it must not be collapsed
    -- into one shared "it didn't work".
    local after = Rerail.applyFail(job, verdict, pro)
    Work.saveJob(e, after)
    Work.outcome(chr, verdict == "setup" and "fail_setup" or "fail_pull")    -- run 4 #17
end

function RR_RerailPassAction:perform()
    if self.item then pcall(function() self.item:setJobDelta(0.0) end) end
    -- A timed action ends through stop() OR through perform(), never both, and the bed has
    -- to come down either way. This is the branch the 2026-09-04 report was about: a phase
    -- that FINISHES is the commonest way out of all, and a sound left running here is one
    -- that plays for the rest of the session.
    Work.bedStop(self.character, self.bedH)
    self.bedH = 0
    local chr, e = self.character, self.rec
    local pro    = self.pro

    -- Bank whatever the bar has left owing, including the pass update() deliberately held
    -- back. The event of the LAST one is what says whether this was merely a phase ending
    -- or the whole attempt resolving.
    local event = self:bankTo(self.passes)
    local after = Work.jobOf(e, pro)

    if event == "roll" then
        -- THE DICE ARE THE SERVER'S IN MULTIPLAYER, on the engine-start precedent (defect
        -- (Q)): the roll happens where the state is, and the ARITHMETIC is sent back to
        -- the man who spent four hours on it so his own console.txt reads as singleplayer's.
        -- Nothing is predicted here -- not the verdict, not the halo, not the cue. A
        -- predicted "back on the rails" that the server then contradicts is the fuel pump
        -- falling silent mid-crank, one mechanic over.
        if not Work.remote() then roll(chr, e, after, pro) end
        ISBaseTimedAction.perform(self)
        return
    end

    -- ONE CUE PER PHASE, not one per pass. Eight of anything during one bar is noise, and
    -- the bar itself is the answer to "has the game frozen".
    --
    -- IT SAYS THE PHASE NUMBER AND NOTHING ELSE, and that is a correction (owner,
    -- 2026-09-04): this line used to name the phase that closed, the one that opens, and
    -- the estimate for the rest of the job -- three facts in a message that fades before a
    -- sentence can be read. The estimate did not go away, it went where it can be studied:
    -- the context-menu tooltip, which also carries the odds, the kit and the failures. What
    -- is left is the one thing a fading message can carry -- WHICH OF THE FIVE just closed,
    -- so the player knows the work moved and how much of it is behind him.
    --
    -- The next phase's name is not lost either: it is the bar's own label, and the next bar
    -- opens in the same breath.
    -- A CAR whose next phase is the pull is told HOW, the moment the ground work is done
    -- (3f-3): a locomotive has to be coupled to it, at a walk, and it is pulled from her cab.
    -- RUN 4 #17: ONE DEFINITION (Work.outcome). On a connected client the bar says nothing: the
    -- server's packet says it (Work.watch), to every man on that wreck's crew, exactly once.
    if not Work.remote() then
        Work.outcome(chr, "stage", self.stageIdx, self.rec and self.rec.isCarTarget)
    end

    -- CARRY ON BY ITSELF while nothing refuses, so the whole job is one decision and not
    -- five. A queued action is also how the player STOPS it: walk away, and stopOnWalk
    -- ends the bar with every banked pass kept.
    if Work.refusal(chr, e) == nil then
        -- ...FROM THE SHADOW ON A CLIENT. See RR_RerailPassAction:new -- the server's answer
        -- to the pass just committed has not arrived yet, and a bar sized from the wire in
        -- this instant is a bar for the phase that has ended.
        local nextJob = Work.remote() and self.shadow or nil
        pcall(function() self:addAfter(RR_RerailPassAction:new(chr, e, nextJob)) end)
    end
    ISBaseTimedAction.perform(self)
end

--------------------------------------------------------------------------
-- begin(chr, e): start (or carry on) the work. THE ONE DOOR -- the world-object menu
-- entry, the animal-path entry and the console helper all come through here, so a
-- refusal cannot be worded differently depending on which of them the player used.
--------------------------------------------------------------------------
--------------------------------------------------------------------------
-- workable(): may this PROCEDURE be worked in this process at all?
--
-- Slice 1 is singleplayer and the co-op host. A connected client has no authority over a
-- derailed locomotive -- the job does not exist on the server, it is not on the wire, and
-- nothing there can bank a pass -- so the mechanic stands down and the existing back-door
-- entry (RR_MPRules.mayRerail, open to every player since 2026-08-31) is what a server
-- has instead.
--
-- ABSENT, NOT GREYED, and that is the opposite of how this mechanic refuses everything
-- else: a greyed entry promises the thing exists and can be reached, and here it cannot
-- be reached by anybody on that machine. There is a different door on the same wreck two
-- lines down the menu.
--
-- ONE DEFINITION, HERE, because there are now three doors that have to agree -- the world
-- context menu, the animal path and the cab radial. The cab slice was written without this
-- check (owner's question, 2026-09-04) and only accident hid it: the phase is not on the
-- wire, so a client reads the default first phase, which is not a cab job, so the slice
-- never appeared. The day the job travels, that would have been a slice calling
-- `Work.begin` -- which returns false in SILENCE on a client.
--------------------------------------------------------------------------
function Work.workable()
    -- SLICE 2 (2026-09-04): a connected client works the procedure like anybody else. The
    -- job lives on the locomotive on the SERVER, it rides the snapshot, and every pass is
    -- committed to the server, which re-checks the kit and rolls the dice -- so there is
    -- authority behind the entry now and it is drawn.
    if RR.MPClient then return true end
    -- Everything else is the singleplayer path, the co-op host included (RR_ServerTrain
    -- returns on its first line there). RR.MP.blocked() is what stands the legacy
    -- un-authoritative paths down, and this is one of them when there is no netcode.
    return not (RR.MP and RR.MP.blocked())
end

function Work.begin(chr, e)
    chr = chr or getPlayer()
    if not (chr and e) then return false end
    -- ONE DEFINITION OF "may this be worked here", asked rather than repeated: the three
    -- doors and this function used to test two different things and only accident kept
    -- them agreeing (the cab slice, 2026-09-04).
    if not Work.workable() then return false end
    local why = Work.refusal(chr, e)
    if why then
        halo(chr, false, txt(why))
        return false
    end
    pcall(function() ISTimedActionQueue.add(RR_RerailPassAction:new(chr, e)) end)
    return true
end

--------------------------------------------------------------------------
-- RR.RerailWork.soundProbe() -- does the engine know each phase's clip?
--
-- The question `bridgeProbe` was written for, in the mechanic next door and for the same
-- reason: `playSound` answers an unknown name with 0 and one line in console.txt, and
-- everything downstream carries on believing it is playing. This starts each phase's bed
-- on the player's own emitter, reads the handle, and stops it again -- REGISTERED or NOT,
-- in one line per phase, with no bar to run and no locomotive to find.
--
-- It ACTS, so it is deliberately not in RR_Report.SECTIONS: every section of
-- RR.Report.all() only prints, and a diagnostic a bug reporter is told to paste must not
-- make a noise in his cab.
--------------------------------------------------------------------------
function Work.soundProbe()
    local chr = getPlayer()
    if not chr then print("[Railroader] rerail sound probe: no player."); return end
    print("[Railroader] rerail work sounds:")
    for i = 1, #Rerail.STAGES do
        local st   = Rerail.STAGES[i]
        local name = Rerail.stageSound(i)
        if not name then
            print(string.format("  %d %-6s (no bed -- the locomotive is the sound)",
                  i, st.id))
        else
            -- Each call reported SEPARATELY, because "it is silent" and "that one call
            -- refuses" are different answers and the first round could not tell them
            -- apart. Whatever plays is stopped again straight away.
            local em, out = nil, {}
            pcall(function() em = chr:getEmitter() end)
            for _, form in ipairs({
                { "playSoundImpl(n,nil)",   function() return em:playSoundImpl(name, nil) end },
                { "playSoundImpl(n,f,nil)", function() return em:playSoundImpl(name, false, nil) end },
                { "playSound(n)",           function() return em:playSound(name) end },
            }) do
                local h
                pcall(function() h = form[2]() end)
                pcall(function() if h and h ~= 0 then em:stopSound(h) end end)
                out[#out + 1] = form[1] .. "=" .. tostring(h or 0)
            end
            local live = Work.bedPlay(chr, name)
            pcall(function() if live ~= 0 then em:stopSound(live) end end)
            print(string.format("  %d %-6s %-20s %s  -> %s  noise %d tiles",
                  i, st.id, name, table.concat(out, "  "),
                  (live ~= 0) and "AUDIBLE" or "SILENT",
                  Rerail.stageNoise(i)))
        end
    end
    print("  (a name the engine does not know is silent, not an error -- and a sound row "
          .. "added to a script file needs a game RESTART, not a reload)")
end

--------------------------------------------------------------------------
-- THE OUTCOME, SAID ONCE (run 4 #17). Every halo and cue a worker gets for the WORK -- a phase
-- closed, the attempt failed on A or on B, she is back on the rails -- comes out of
-- Work.outcome, and what happened is decided by ONE pure rule, RR_Rerail.outcome. The starter's
-- shape (Ride.startOutcome, defect (BB)): singleplayer's bar calls it with what it did; a
-- connected client calls it from Work.watch, which reads the job the server's packets brought
-- -- there the work moves under the bar (a mate's pass closes the phase, the server rolls the
-- dice) and the bar is ended by isValid before its perform ever runs, so on a server nobody
-- heard the end of a phase at all. On a connected client the bar plays NOTHING, so nothing is
-- said twice.
--   kind: "stage" (closed = the phase that closed) | "fail_setup" | "fail_pull" | "lifted" |
--         "liftfail" (singleplayer only: the dice said yes and the lift itself did not take)
--------------------------------------------------------------------------
Work.outcomes = { stage = 0, fail_setup = 0, fail_pull = 0, lifted = 0, liftfail = 0, notMine = 0, knocked = 0 }
function Work.outcome(chr, kind, closed, isCar)
    if not (chr and kind) then return end
    Work.outcomes[kind] = (Work.outcomes[kind] or 0) + 1
    if kind == "stage" then
        local n = tonumber(closed) or 1
        local nextSt = Rerail.stage(n + 1)
        if isCar and nextSt and nextSt.inCab then
            halo(chr, true, txt("IGUI_RR_Rerail_StageDoneCarPull", n, #Rerail.STAGES))
        else
            halo(chr, true, txt("IGUI_RR_Rerail_StageDone", n, #Rerail.STAGES))
        end
        cue(chr, true)
    elseif kind == "lifted" then
        cue(chr, true)
        halo(chr, true, txt("IGUI_RR_Rerailed"))
    elseif kind == "liftfail" then
        cue(chr, false)
        halo(chr, false, txt("IGUI_RR_RerailFailed"))
    elseif kind == "fail_setup" or kind == "fail_pull" then
        cue(chr, false)
        halo(chr, false, txt(kind == "fail_setup" and "IGUI_RR_Rerail_Fail_Setup" or "IGUI_RR_Rerail_Fail_Pull"))
    end
end

-- keyOf(e) -> the wreck a bar works on, as the watcher names it ("L<id>" her, "C<animal id>" a car)
function Work.keyOf(e)
    if not e then return nil end
    if e.isCarTarget then return e.carId ~= nil and ("C" .. tostring(e.carId)) or nil end
    return e.id ~= nil and ("L" .. tostring(e.id)) or nil
end
-- "I worked on it lately": a bar of mine banked a pass there (the crew list says the same, but
-- it is the server's and a packet late -- and it is EMPTIED by the lift it has to announce)
Work.WORKED_MS = 120000
Work.workedAt, Work.knockedAt, Work.seen = {}, {}, {}
local function nowMs()
    local t = 0
    pcall(function() t = getTimestampMs() end)
    return t
end
function Work.noteWorked(e)
    local k = Work.keyOf(e)
    if k then Work.workedAt[k] = nowMs() end
end
function Work.noteKnocked(key) if key then Work.knockedAt[key] = nowMs() end end
local function recent(t, ms) return t ~= nil and (nowMs() - t) <= ms end
local function inCrew(s, me)
    if not (s and me ~= nil) then return false end
    for _, c in ipairs(Rerail.crewDecode(s)) do if c.o == me then return true end end
    return false
end
local function jobCopy(j)
    if not (type(j) == "table" and Rerail.started(j)) then return nil end
    return { stage = j.stage, pass = j.pass, fails = j.fails, kind = j.kind }
end

-- observe(key, job, derailed, crew, isCar, chr) -> kind, closed when a signal was played.
-- The first sight of a wreck is only remembered; after that a change is RR_Rerail.outcome's, and
-- it is played to THIS player only if he is on that wreck's crew (before or after) or a bar of
-- his worked there within WORKED_MS -- never to every client in earshot.
function Work.observe(key, job, derailed, crew, isCar, chr)
    if not key then return nil end
    local prev = Work.seen[key]
    local cur = { job = jobCopy(job), derailed = derailed == true, crew = crew }
    Work.seen[key] = cur
    if not prev then return nil end
    local lifted = prev.derailed and not cur.derailed and prev.job ~= nil
    local kind, closed = Rerail.outcome(prev.job, cur.job, lifted)
    if not kind then return nil end
    chr = chr or getPlayer()
    if not chr then return nil end
    local me
    pcall(function() me = chr:getOnlineID() end)
    if not (inCrew(prev.crew, me) or inCrew(cur.crew, me) or recent(Work.workedAt[key], Work.WORKED_MS)) then
        Work.outcomes.notMine = Work.outcomes.notMine + 1
        return nil
    end
    -- a knock-back moves the job like a failed pull; the shove has its own words (rerailknock)
    if (kind == "fail_setup" or kind == "fail_pull") and recent(Work.knockedAt[key], 5000) then
        Work.outcomes.knocked = Work.outcomes.knocked + 1
        return nil
    end
    Work.outcome(chr, kind, closed, isCar)
    return kind, closed
end

-- watch(): a connected client reads every wreck it knows -- her and each of her cars, and the cars
-- of a standing cut -- and says what changed (above). Singleplayer and the co-op host never run it:
-- there the bar itself knows what it did.
Work.WATCH_EVERY = 6
local watchRecs, watchN = {}, 0
function Work.watch()
    if not Work.remote() then return end
    if not (RR.Body and RR.Body.records) then return end
    RR.Body.records(watchRecs)
    for _, r in ipairs(watchRecs) do
        if not r.isCut and r.id ~= nil and r.engine ~= nil then
            Work.observe("L" .. tostring(r.id), r.job, r.derailed, r.rerailCrew, false)
        end
        for i, u in ipairs(r.units or {}) do
            if u.id ~= nil and RR.Cars and RR.Cars.isCar and RR.Cars.isCar(r, i) then
                Work.observe("C" .. tostring(u.id), u.job, u.wreck ~= nil, u.rerailCrew, true)
            end
        end
    end
end
if Events and Events.OnTick then
    Events.OnTick.Add(function()
        watchN = watchN + 1
        if watchN >= Work.WATCH_EVERY then watchN = 0; pcall(Work.watch) end
    end)
end

RR = RR or {}
RR.RerailWork = Work

-- The client has connected by the time this fires, so isClient() finally means something
-- (RR_MP's cache is cleared on the same event and says so in its own header).
Events.OnGameStart.Add(Work.worldTiming)

-- The banner names BOTH clocks and not the mode: at file load the client has not
-- connected yet, so `isClient()` here would be a measurement taken at the one moment it
-- cannot be right (RR_MP's cache carries the same note). RR.RerailMenu.report() answers
-- which of the two is in force once you are in the world.
print("[Railroader] RR_RerailActions.lua: loaded OK -- one pass = "
      .. tostring(Rerail.C.PASS_MINUTES) .. " game minutes solo / "
      .. tostring(Rerail.C.PASS_MINUTES * Rerail.C.MP_TIME_FAC) .. " in multiplayer, "
      .. tostring(Rerail.totalPasses(false)) .. " passes for the whole job."
      .. "  console (debug): RR.Rerail.skipTo(stage) / RR.Rerail.setChance(a,b)")
return Work
