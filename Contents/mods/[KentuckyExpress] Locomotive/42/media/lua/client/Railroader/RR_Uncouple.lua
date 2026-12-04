--***********************************************************************
-- Railroader / RR_Uncouple  --  "Uncouple" at the joint, from the ground (SINGLEPLAYER)
--
-- Task 3.B-2 part 2, step 3, SUB-STEP 3b (2026-09-18): the game action on top of 3a's
-- RR.Cuts.split. The design and the owner's decisions are docs/ROLLING_STOCK_DESIGN.md part IX
-- (decisions 2, 3 and 3b); the acceptance list is ROADMAP "3.B-2 PART 2 -- ORDER", item 3, 3b.
--
-- WHAT THE PLAYER DOES. Stand at a joint -- the gap between two units, within 2.0 tiles of the
-- point between their end sills -- right-click: "Uncouple". One bar of 3 game minutes
-- (RR_UncoupleAction), one halo by the result, and the cars behind that joint stay standing as
-- a cut while the train drives on. No tool (the cut lever is part of the car, the precedent is
-- our switch stand) and NO LICENCE (decision 3b: it is how a survivor who read only the GP7
-- journal gets a found train down to a light engine he may drive).
--
-- THE RULES ARE NOT HERE. What may be refused, and in which order, is the pure
-- RR_Coupling.uncoupleRefusal; where a joint IS is RR_Body.jointPoint. This file
-- only reads the world into the one `state` table those rules take (refusal() below), and both
-- the menu and the action ask THAT function -- the menu to decide whether to offer and what to
-- grey, the action every tick of its bar (the (AQ) lesson: the queue outlives the menu).
--
-- THE MENU, and which refusals it shows. From the cab: nothing at all ((AQ) -- vanilla's own
-- vehicle menu is absent for an occupant). Out of reach of every joint: nothing (the entry is
-- about the joint under your hand). Rolling: the entry is there, GREYED, with the reason -- the
-- one a player standing at the coupler needs explained, or he reads the missing entry as a
-- missing feature.
--
-- NO SWITCH RULE SINCE 2026-09-25 (owner): a cut may be left at a switch -- sorting cars into
-- the branches of a terminal is what uncoupling is for. The points are protected where they are
-- thrown instead: a standing cut holds every switch within RR_Coupling.CUT_LOCK_PAD of it
-- (switchLockedBy), and a waiting one through its registry row.
--
-- TRAINS ONLY, IN 3b. A joint inside a standing CUT (two cars left together) is not offered:
-- splitting a cut rewrites its registry row and gives the tail a new id (part IX risk 3), and
-- both halves would stand. That is its own step; the
-- menu walks RR.TrainEntity.active and nothing else, and says so here rather than failing.
--
-- MULTIPLAYER (step 4d, 2026-09-23): the menu and the bar are the SAME on a connected client, and
-- the commit is the server's. The bar runs here; its last frame sends `uncouple` { id, a, b } (the
-- locomotive and the two units at the joint -- addresses, not an index) and the server answers it
-- with the same RR_Coupling.uncoupleRefusal over its own copy of the state (RR_ServerTrain
-- .uncouple). Nothing is predicted: the cut appears when the server says so (`consist` + `cut`),
-- the lever and the hoses are heard by everybody at the joint (`uncoupled`), and a refusal comes
-- back as `rejected` with what = "uncouple". The one input read differently here is the SPEED:
-- a client's record predicts, so the gate reads the server's own speed (`_sV`) -- (AY)'s lesson,
-- a stop gate measured on the wrong clock refuses the one moment it exists for.
--***********************************************************************

print("[Railroader] RR_Uncouple.lua: loading...")
require("Railroader/RR_Consist")
require("Railroader/RR_Coupling")
require("Railroader/RR_Body")

RR = RR or {}
local Uncouple = {}

-- blocked(): nothing here runs. A connected client is NOT blocked since 4d -- the server answers.
local function blocked()
    if RR.MPClient then return false end
    if RR.MP and RR.MP.blocked and RR.MP.blocked() then return true end
    return false
end
Uncouple.blocked = blocked
Uncouple.remote = function() return RR.MPClient ~= nil end

-- sizeOf(rec): her render size (only the HEAD's gauge reads it). pcall(f, arg) and no closure:
-- the action asks this every tick of its bar (the v1.0.1 per-frame rule).
local function sizeOf(rec)
    local a = rec and rec.animal
    if a and a.getAnimalSize then
        local ok, s = pcall(a.getAnimalSize, a)
        if ok and s then return s end
    end
    return 0.7
end
Uncouple.sizeOf = sizeOf

local function inCab()
    return (RR.Ride and RR.Ride.current) ~= nil
end

--------------------------------------------------------------------------
-- nearestJoint(player) -> rec, j, dist, jx, jy : the joint of any TRAIN nearest the player
-- (straight line to RR_Body.jointPoint), however far. Whether it is near ENOUGH is the rule's
-- to say ("far"), not this lookup's.
--------------------------------------------------------------------------
function Uncouple.nearestJoint(player)
    local act = RR.TrainEntity and RR.TrainEntity.active
    if not (player and act) then return nil end
    local px, py = player:getX(), player:getY()
    local bRec, bJ, bD, bx, by = nil, nil, nil, nil, nil
    for _, rec in ipairs(act) do
        if rec.units and #rec.units > 1 and rec.animal then
            local j, d, jx, jy = RR.Body.nearestJoint(rec, sizeOf(rec), px, py)
            if j and (bD == nil or d < bD) then bRec, bJ, bD, bx, by = rec, j, d, jx, jy end
        end
    end
    return bRec, bJ, bD, bx, by
end

--------------------------------------------------------------------------
-- state(player, rec, j, cache) -> the table RR_Coupling.uncoupleRefusal reads.
-- refusal(player, rec, j, cache) -> key, why, state
--------------------------------------------------------------------------
function Uncouple.state(player, rec, j, cache)
    -- one table per bar, not per tick: the action hands the same cache every time
    local s = (cache and cache.state) or {}
    if cache then cache.state = s end
    s.inCab = inCab()
    s.dist = nil
    s.speed = math.abs((rec and rec.drive and rec.drive.v) or (rec and rec.speed) or 0)
    -- a connected client predicts: the gate is the SERVER's speed, the one it will measure (4d)
    if RR.MPClient and rec and rec._sV ~= nil then s.speed = math.abs(tonumber(rec._sV) or 0) end
    local jx, jy = nil, nil
    if rec then jx, jy = RR.Body.jointPoint(rec, j, sizeOf(rec)) end
    if jx and player then s.dist = math.sqrt((jx - player:getX()) ^ 2 + (jy - player:getY()) ^ 2) end
    return s
end

function Uncouple.refusal(player, rec, j, cache)
    local s = Uncouple.state(player, rec, j, cache)
    local key, why = RR.Coupling.uncoupleRefusal(s)
    return key, why, s
end

--------------------------------------------------------------------------
-- The feedback, in one place for the menu and the action: a bad halo, and vanilla's own
-- FixingItemFailed through RR.Sound.cue (local player, UI volume, no world noise -- the
-- repair's refusal sound, borrowed the same way).
--------------------------------------------------------------------------
Uncouple.FAIL_SOUND = "FixingItemFailed"

function Uncouple.sayRefused(player, key)
    if RR.Sound and RR.Sound.cue then RR.Sound.cue(player, Uncouple.FAIL_SOUND) end
    pcall(function()
        if HaloTextHelper then HaloTextHelper.addBadText(player, getText(key)) end
    end)
end

--------------------------------------------------------------------------
-- The menu.
--------------------------------------------------------------------------
local function greyOut(opt, why)
    opt.notAvailable = true
    local tt = ISWorldObjectContextMenu.addToolTip and ISWorldObjectContextMenu.addToolTip() or nil
    if tt then tt.description = why; opt.toolTip = tt end
end

function Uncouple.choose(player, rec, j)
    local key = Uncouple.refusal(player, rec, j)
    if key then Uncouple.sayRefused(player, key); return nil end
    if not RR_UncoupleAction then return nil end        -- the sibling file, read at click time
    local a = RR_UncoupleAction:new(player, rec, j)
    if ISTimedActionQueue then ISTimedActionQueue.add(a) end
    return a
end

local function onFillWorldContextMenu(playerNum, context, worldobjects, test)
    if blocked() then return end
    if RR.View and RR.View.menusOff and getSpecificPlayer and RR.View.menusOff(getSpecificPlayer(playerNum)) then return end  -- 3D crosshair: no menu of ours
    local player = getSpecificPlayer(playerNum)
    if not player then return end
    -- (AQ): from the seat there is no joint under your hand. ABSENT, not greyed, and above the
    -- controller's TEST pass for the same reason as RR_DieselFluidBridge's.
    if inCab() then return end
    -- ...nor from her WALKWAY (Task 3.H W6, owner 2026-11-02): the cut lever is worked from the ground
    if RR.LocoWalkClient and RR.LocoWalkClient.refuses and RR.LocoWalkClient.refuses("uncouple", player) then return end
    local rec, j = Uncouple.nearestJoint(player)
    if not rec then return end
    local key, why = Uncouple.refusal(player, rec, j)
    if why == "cab" or why == "far" then return end
    -- CONTROLLER: a handler that has something to add must say so on the TEST pass
    -- (ISWorldObjectContextMenu:122 + :216), or the pad's interact button opens nothing.
    if test then return ISWorldObjectContextMenu.setTest() end
    local cf, ct = RR.Coupling.cutSide(rec.units, j)
    local stay = cf and (ct - cf + 1) or 0
    local opt = context:addOption(getText("IGUI_RR_UncoupleOption"), player, function()
        Uncouple.choose(player, rec, j)
    end)
    if key then
        greyOut(opt, getText(key))
    else
        local tt = ISWorldObjectContextMenu.addToolTip and ISWorldObjectContextMenu.addToolTip() or nil
        if tt then tt.description = getText("IGUI_RR_Uncouple_Tip", stay); opt.toolTip = tt end
    end
end

if Events and Events.OnFillWorldObjectContextMenu then
    Events.OnFillWorldObjectContextMenu.Add(onFillWorldContextMenu)
    -- the 3D click-menu fallback asks this handler (it decides by the player already) -- Task 3.G
    if RR.View and RR.View.addMenuProbe then RR.View.addMenuProbe("uncouple", onFillWorldContextMenu) end
end

RR.Uncouple = Uncouple
print("[Railroader] RR_Uncouple.lua: loaded OK (Task 3.B-2 part 2 sub-step 3b)")
return Uncouple
