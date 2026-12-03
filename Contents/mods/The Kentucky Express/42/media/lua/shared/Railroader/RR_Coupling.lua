--***********************************************************************
-- Railroader / RR_Coupling -- coupling and uncoupling, as data (PURE)
--
-- Engine-free. The rule that turns one consist into two (and, from sub-step 3c, two into
-- one) lives here ONCE; the adapters -- client/RR_Cuts in singleplayer today, the server in
-- step 4 -- only move animals. The design and the owner's six decisions are
-- docs/ROLLING_STOCK_DESIGN.md part IX (2026-09-17).
--
-- SUB-STEP 3a (2026-09-18) BUILT splitAt. SUB-STEP 3b (2026-09-18) adds what the uncoupling
-- ACTION needs and nothing more: cutSpan (where the part that stays stands, coupler to coupler),
-- switchClear (the owner's "switch point + 5 tiles" rule, decision 2 -- that rule was lifted on
-- 2026-09-25; switchClear is now the arithmetic of switchLockedBy), and uncoupleRefusal (the
-- ordered refusals, decision 3 / 3b). SUB-STEP 3c (2026-09-18) adds coupling ON CONTACT
-- (decision 4): contact (the 1D gap along the train's route), impactTier (clean / rough / hard
-- and the wear of a rough one), postSpeed (momentum), contactOutcome (what a contact becomes,
-- in a fixed order) and mergeAt (the offsets of the units taken on). SUB-STEPS 3d + 3g
-- (2026-09-18): mergeAt takes a cut the other way round (`reversed`, each car's `f` toggled) and
-- at her NOSE (`atNose`, the cars before her in the route-order list), contactOutcome no longer
-- asks which end met which, and cutSide says once which side of a joint is left standing.
--
-- COUPLING NEEDS A LICENCE, UNCOUPLING DOES NOT (decision 3b, and the owner's 2026-09-18 answer
-- "(а)"): contactOutcome is handed `licensed` -- RR_Training.mayConsist through RR_Licence, the
-- permit's first reader -- and a train whose driver lacks it stands at the coupler as at a buffer.
-- uncoupleRefusal below still has no licence row: uncoupling is the way out for a survivor who
-- read only the GP7 journal and found her with cars behind (owner decision 3b, 2026-09-17) -- he
-- uncouples them and drives light -- and a test holds it to that.
--
-- STEP 4, SUB-STEP 4a-0 (2026-09-21) MOVED THE GEOMETRY OF A CONTACT HERE, unchanged, out of
-- client/RR_Cuts: faceOnRoute (a world point as a mileage on a route, extended past an open
-- end), projectCut (a cut's two end coupler faces on a TRAIN's route, cached per route table)
-- and findContact (which standing cut, if any, this tick's move reaches, and where). They are
-- pure -- world points and polylines -- and the server's tick will ask the same question in
-- sub-step 4e. What a contact BECOMES is still contactOutcome; what is DONE about it (merge, the
-- strike on the cut, sound, halo, the licence read) is still the adapter's. RR.Spline and
-- RR.TrackGraph are read at call time, like RR.Consist everywhere in this file.
--
-- THE SERVER HAS CUTS AND UNCOUPLES SINCE SUB-STEP 4d (2026-09-23), through THESE rules and no copy
-- of them: splitAt / cutSide / cutSpan / switchClear / uncoupleRefusal / switchLockedBy, the registry
-- row codec, and two new pure pieces the server needed -- jointOf (a joint named by the ids of its
-- two units, the `uncouple` command's address) and cutVisibility (decision 5: who is told about a cut
-- on the `cut` / `cutgone` channel). COUPLING ON CONTACT on a server is sub-step 4e (2026-09-24):
-- the server's tick asks findContact / contactOutcome / mergeAt here, and two pieces were added for
-- it -- the `reach` row of contactOutcome (the length limit, a server only) and joinAt.
--***********************************************************************

local Coupling = {}

local function isJoint(j, n)
    return type(j) == "number" and j == math.floor(j) and j >= 1 and j <= n - 1
end

--------------------------------------------------------------------------
-- cutSide(units, j) -> cutFrom, cutTo, ahead       or nil
--
-- WHICH SIDE OF JOINT j IS LEFT STANDING, stated once (sub-step 3g, 2026-09-18). The list is in
-- route order and the locomotive may stand anywhere in it; the part that keeps HER stays the
-- train, and the other part is the cut: units j+1..n behind her (as it always was), or units
-- 1..j when she stands behind the joint -- cars coupled at her nose (`ahead` true). A list with
-- no locomotive (a standing cut) splits the old way, j+1..n. splitAt, cutSpan and the uncoupling
-- action's menu and bar all ask this, so the four cannot disagree about which cars stay.
--------------------------------------------------------------------------
function Coupling.cutSide(units, j)
    local C = RR and RR.Consist
    local n = units and #units or 0
    if not (C and isJoint(j, n)) then return nil end
    local h = C.headIndex(units)
    if h ~= nil and h > j then return 1, j, true end
    return j + 1, n, false
end

--------------------------------------------------------------------------
-- splitAt(units, j) -> front, tail          or nil, why
--
-- Joint j is the coupling between unit j and unit j+1 (1 <= j <= n-1). The FRONT keeps units
-- 1..j exactly as they were -- the same unit tables, the same offsets, the head still first.
-- The TAIL is units j+1..n with their offsets re-based so its first unit stands at offset 0:
-- `offset - offset[j+1]`. That is the one piece of arithmetic in uncoupling, and it is what
-- lets a cut be described by the same scalar as a train (unit i at `distance - offset_i`,
-- RR_Consist's one idea) with its FIRST CAR as the reference.
--
-- The tail's units are SHALLOW COPIES: a new table per unit carrying every field of the old
-- one (the adapter's engine handles included -- copied, never read) with the new offset. The
-- input is never written, so the caller can refuse a split after looking at both halves and
-- the train it came from is exactly as it was. It is also what makes the ownership change
-- atomic in the adapter: the tail's unit tables are not the tables the train's list held, so
-- nothing left behind can go on writing a car that has moved to the cut.
--
-- Both halves pass RR_Consist.check, and so must the input: a malformed consist is refused
-- rather than cut into two malformed ones.
--
-- CARS IN FRONT OF HER (sub-step 3g, 2026-09-18). The list is in route order and the head may
-- stand anywhere in it. The part that KEEPS the locomotive stays the train -- the same unit
-- tables, the same offsets, her still at 0 -- and the OTHER part is the cut. So when her index
-- is greater than j the train is units j+1..n and the cut is units 1..j, re-based to its own
-- first car; the third return value, `ahead`, says so. With nothing in front of her (or in a
-- cut, which has no locomotive) it is exactly the split it always was, `ahead` false.
--------------------------------------------------------------------------
function Coupling.splitAt(units, j)
    local C = RR and RR.Consist
    if not (C and C.check) then return nil, "RR_Consist is not loaded" end
    local okIn, whyIn = C.check(units)
    if not okIn then return nil, "the consist is malformed: " .. tostring(whyIn) end
    local n = #units
    if n < 2 then return nil, "a consist of one unit has no joint to split" end
    if not isJoint(j, n) then
        return nil, string.format("joint %s does not exist (a consist of %d units has joints 1..%d)",
                                  tostring(j), n, n - 1)
    end
    local cutFrom, cutTo, ahead = Coupling.cutSide(units, j)
    local keepFrom, keepTo
    if ahead then keepFrom, keepTo = j + 1, n else keepFrom, keepTo = 1, j end
    local front = {}
    for i = keepFrom, keepTo do front[#front + 1] = units[i] end
    local base = tonumber(units[cutFrom].offset) or 0
    local tail = {}
    for i = cutFrom, cutTo do
        local src = units[i]
        local u = {}
        for k, v in pairs(src) do u[k] = v end
        u.offset = (tonumber(src.offset) or 0) - base
        tail[#tail + 1] = u
    end
    local okF, whyF = C.check(front)
    if not okF then return nil, "the front would be malformed: " .. tostring(whyF) end
    local okT, whyT = C.check(tail)
    if not okT then return nil, "the cut would be malformed: " .. tostring(whyT) end
    return front, tail, ahead
end

--------------------------------------------------------------------------
-- THE UNCOUPLING ACTION'S RULES (Task 3.B-2 part 2, sub-step 3b, 2026-09-18).
--
-- The numbers, each a decision of the owner's (docs/ROLLING_STOCK_DESIGN.md §9.3):
--   REACH        2.0 tiles from the JOINT -- the point between the two end sills, not a hull.
--                The same arm's length as every outside job (RR_DieselFluidBridge.REACH_TILES,
--                the wrench on a car); the suite holds the two equal.
--   BAR_MINUTES  3 game minutes, ONE bar, the same in singleplayer and multiplayer (decision 3:
--                a short bar needs no MP_TIME_FAC of its own). The adapter converts it through
--                RR_Rerail.maxTime -- the one conversion of game minutes into maxTime units.
--   SWITCH_PAD   5 tiles. UNTIL 2026-09-25 this was the uncoupling rule of decision 2 (the part
--                that stays, plus 5 tiles, must not cover a switch point) and that rule is
--                DELETED (owner: on a terminal with many branches cars are sorted INTO the
--                branches, and a branch always starts at a switch). What is left of the number
--                is the clearance the generated vanilla-car table keeps from a switch
--                (tools/make_vanilla_cars.py SWITCH_CLEAR, held equal by the suite). The points
--                under a standing cut are protected by switchLockedBy with CUT_LOCK_PAD below.
--   V_STOP      the train must be standing (RR_Cuts.V_SPLIT is the same number; held equal).
--------------------------------------------------------------------------
Coupling.REACH       = 2.0
Coupling.BAR_MINUTES = 3
Coupling.SWITCH_PAD  = 5
Coupling.V_STOP      = 0.05
-- A switch point counts as ON the train's route when it lies within this many tiles of the
-- built polyline. The graph's own materialize() puts sw.at on the route EXACTLY (it pushes the
-- junction point as a node), so this is a tolerance for float noise, not a fudge -- and it is
-- well under a track spacing, so a switch on the NEIGHBOURING track is not this route's.
Coupling.SWITCH_ON_ROUTE = 0.5

--------------------------------------------------------------------------
-- cutSpan(units, distance, j) -> dFront, dBack       or nil
--
-- Where the part that STAYS -- units j+1..n, the future cut -- stands on the train's route, as
-- two mileages: dFront is the coupler face of unit j+1 toward the head, dBack the rear coupler
-- face of the last unit. Coupler to coupler, because that is the length of rail the standing
-- cut occupies and so the length a switch must stay clear of. Units ride at
-- `distance - offset` (RR_Consist's one idea), so dFront > dBack.
-- With her index greater than j (cars in front of her, sub-step 3g) the part that stays is
-- units 1..j, the same way splitAt decides it.
--------------------------------------------------------------------------
function Coupling.cutSpan(units, distance, j)
    local C = RR and RR.Consist
    if not (C and units) then return nil end
    local n = #units
    if not isJoint(j, n) then return nil end
    local cutFrom, cutTo = Coupling.cutSide(units, j)
    local first, last = units[cutFrom], units[cutTo]
    local d1 = C.unitDistance(distance, first)
    local dn = C.unitDistance(distance, last)
    local h1 = C.halfCoupler(first, 0) or 0
    local hn = C.halfCoupler(last, 0) or 0
    return d1 + h1, dn - hn
end

--------------------------------------------------------------------------
-- switchClear(route, dFrom, dTo, switches, pad) -> true                      when clear
--                                              -> false, switchId, gap       when not
--
-- DECISION 2 (owner, 2026-09-17: "выбираю Б, запас 5 тайлов"): a cut may be left anywhere on
-- the rails except where the stretch it occupies, coupler to coupler, plus `pad` tiles either
-- way, covers a switch point. 45-degree nodes and the main line are allowed. Inclusive: a
-- switch exactly `pad` tiles past a coupler is refused ("накрывает").
--
-- WHERE A SWITCH IS lives in ONE place, RR_TrackGraph's registry (`sw.at`, a world point, the
-- same field the graph's own materialize walks). This does not keep a second copy of it: it
-- is handed the net's switch list and the train's BUILT route, and asks where on that route
-- each point falls -- in the route's own mileage, which is the only numbering the train's
-- distances are in (defects (T), (AB): the same tile has other mileages on other routes).
--
-- ONLY THE WINDOW IS SCANNED: the segments whose arc range meets [min - pad, max + pad], each
-- against every switch. A switch passed twice by one route (a balloon) is caught on either pass.
-- `gap` is how far the nearest offending point stands outside the cut's own stretch (0 inside).
--------------------------------------------------------------------------
local function projectOnSeg(ax, ay, bx, by, px, py)
    local dx, dy = bx - ax, by - ay
    local L2 = dx * dx + dy * dy
    if L2 < 1e-12 then
        return 0, math.sqrt((px - ax) ^ 2 + (py - ay) ^ 2)
    end
    local t = ((px - ax) * dx + (py - ay) * dy) / L2
    if t < 0 then t = 0 elseif t > 1 then t = 1 end
    local qx, qy = ax + t * dx, ay + t * dy
    return t, math.sqrt((px - qx) ^ 2 + (py - qy) ^ 2)
end

function Coupling.switchClear(route, dFrom, dTo, switches, pad)
    if not (route and route.nodes and route.cum and route.segLen) then return true end
    if not (switches and #switches > 0) then return true end
    pad = tonumber(pad) or Coupling.SWITCH_PAD
    local lo = math.min(dFrom, dTo)
    local hi = math.max(dFrom, dTo)
    local a, b = lo - pad, hi + pad
    local tol = Coupling.SWITCH_ON_ROUTE
    local EPS = 1e-6
    local bestId, bestGap = nil, nil
    local nodes = route.nodes
    for i = 1, (route.count or #nodes) - 1 do
        local c0 = route.cum[i] or 0
        local L = route.segLen[i] or 0
        if c0 <= b + EPS and c0 + L >= a - EPS then
            local p, q = nodes[i], nodes[i + 1]
            for _, sw in ipairs(switches) do
                local at = sw.at
                if at then
                    local t, d = projectOnSeg(p.x, p.y, q.x, q.y, at.x, at.y)
                    if d <= tol then
                        local s = c0 + t * L
                        if s >= a - EPS and s <= b + EPS then
                            local gap = 0
                            if s < lo then gap = lo - s elseif s > hi then gap = s - hi end
                            if bestGap == nil or gap < bestGap then bestId, bestGap = sw.id, gap end
                        end
                    end
                end
            end
        end
    end
    if bestId ~= nil then return false, bestId, bestGap end
    return true
end

--------------------------------------------------------------------------
-- A SWITCH UNDER A STANDING OR MOVING TRAIN CANNOT BE THROWN (owner, 2026-09-18, after the
-- 3d + 3g acceptance run: *"если остановиться составом посреди перевода путей у стрелки и
-- перевести стрелку, то та часть состава которая была за стрелкой моментально перемещается
-- на другой путь"*). A record rides ONE route at one scalar; throwing a switch re-anchors that
-- route from her position, so every unit standing past the points was re-seated on the other
-- leg in a single tick -- on a bare locomotive too (her rear truck), in singleplayer and on a
-- server alike. On the prototype the train itself holds the points. So does this rule.
--
-- THE SPAN (owner's pick): coupler to coupler, widened by SWITCH_LOCK_PAD (2 tiles) each way --
-- the clearance of a fouling point, so a car standing right at the points holds them too and
-- there is no "just barely on it" edge. The arithmetic is switchClear's (the uncoupling rule's
-- "switch point + pad"), so the two rules measure a switch the same way.
--
-- ONE DEFINITION, EVERY DOOR: the switch menu and its bar and the debug N key (client) and the
-- `switch` command (RR_ServerTrain) all ask switchLockedBy -- the server half matters now, not in
-- step 4, because a locomotive exists on a server today and her rear truck jumps there too.
--------------------------------------------------------------------------
Coupling.SWITCH_LOCK_PAD = 2

-- A STANDING CUT HOLDS THE POINTS FURTHER OUT THAN A TRAIN (owner, 2026-09-25: "4 тайла"). When the
-- uncoupling rule was lifted a cut could be left at a switch, and a cut whose end stands a few
-- tiles past the points on one leg still FOULS the other one: the legs part at 45 degrees, about
-- 0.7 tile sideways per tile along, and two hulls clear each other only ~4 tiles out. Nothing
-- stops a train there -- the obstacle sweep reads a cut as nothing and a contact is looked for
-- only on the train's own route -- so a train on the other leg would drive through the car's
-- corner. So a cut holds the points out to its fouling point, and the switch cannot be set for
-- the other leg until the cut is pushed clear. A TRAIN keeps SWITCH_LOCK_PAD: it is there for a
-- moment, and a run-round needs the points thrown right behind her.
Coupling.CUT_LOCK_PAD = 4

-- lockPad(rec) -> the pad a record holds the points with: CUT_LOCK_PAD for a standing cut.
function Coupling.lockPad(rec)
    if rec and rec.isCut then return Coupling.CUT_LOCK_PAD end
    return Coupling.SWITCH_LOCK_PAD
end

-- trainSpan(units, distance, headHalfCoupler) -> dFront, dBack : the mileages of a record's
-- extreme coupler faces on its own route -- the front-most unit's front coupler and the
-- rear-most unit's rear one (the list is in route order since 3g). A bare locomotive (units nil
-- or one) is her own coupler either side of `distance`.
function Coupling.trainSpan(units, distance, headHalfCoupler)
    local C = RR and RR.Consist
    local d = tonumber(distance) or 0
    local hh = tonumber(headHalfCoupler) or 0
    if not (C and units and #units >= 1) then return d + hh, d - hh end
    local first, last = units[1], units[#units]
    local dF = C.unitDistance(d, first) + (C.halfCoupler(first, hh) or hh)
    local dB = C.unitDistance(d, last) - (C.halfCoupler(last, hh) or hh)
    return dF, dB
end

-- switchLockedBy(records, netId, sw, headHalfOf, pad, rows) -> the first record whose span (+ its
-- pad) covers the switch point, or nil. `records` are anything with route/distance/units/baseId (a
-- train, a standing cut, a server record); only those on the same net count. `headHalfOf(rec)`
-- answers her centre-to-coupler (the adapter's: the render size lives there, not here). `pad`
-- overrides every record's own (lockPad) when given.
--
-- `rows` IS THE CUT REGISTRY (owner, 2026-09-25, with the uncoupling rule lifted): a cut whose
-- first car has not streamed in is WAITING -- a registry row with no record -- and a record is the
-- only thing the geometric test can measure. Thrown under a waiting cut, a switch would re-seat
-- every car past it onto the other leg the moment the cut is adopted (it rebuilds its route from
-- its anchor through the switches AS THEY ARE THEN): the bug "a train holds the points" fixed,
-- through the back door. So a row carries the ids of the switches its cut held when it was last
-- written (`sw`, heldSwitches below), and a row naming this switch holds it whether or not its cut
-- is loaded. A row with no `sw` (written before this rule) holds nothing by row; its cut, once
-- loaded, holds by geometry as ever.
local function loadedCut(records, id)
    for _, rec in ipairs(records or {}) do
        if rec and rec.isCut and rec.id == id then return true end
    end
    return false
end

function Coupling.switchLockedBy(records, netId, sw, headHalfOf, pad, rows)
    if not (sw and sw.at) then return nil end
    for _, rec in ipairs(records or {}) do
        if rec and rec.route and (netId == nil or rec.baseId == netId) then
            local hh = headHalfOf and headHalfOf(rec) or 0
            local dF, dB = Coupling.trainSpan(rec.units, rec.distance, hh)
            local p = tonumber(pad) or Coupling.lockPad(rec)
            if not Coupling.switchClear(rec.route, dB, dF, { sw }, p) then return rec end
        end
    end
    if type(rows) == "table" then
        for _, row in pairs(rows) do
            -- a cut that IS loaded is measured by its geometry above, never by its row
            if type(row) == "table" and type(row.sw) == "table" and not loadedCut(records, row.id)
               and (netId == nil or row.baseId == nil or row.baseId == netId) then
                for _, id in pairs(row.sw) do
                    if id == sw.id then return row end
                end
            end
        end
    end
    return nil
end

-- pointsToSet(rec, headHalfOf, records) -> { { sw, state }, ... }: THE WHEELS SET THE POINTS (owner,
-- 2026-10-12; the rule is RR_TrackGraph.trailedAgainst). Every switch under this record's span,
-- coupler to coupler and no pad -- the wheels are on the points or they are not -- whose lever is
-- set against the leg the record rides, with the lever position that matches it. ONE DEFINITION,
-- both callers (RR_TrainEntity's tick, the server's stepOnce) throw what it returns. A switch some
-- OTHER record in `records` holds (switchLockedBy) is left alone: throwing it would re-seat THAT
-- record on its next rebuild, which is the defect this exists to end. Knob WHEELS_SET_POINTS.
Coupling.WHEELS_SET_POINTS = true

function Coupling.pointsToSet(rec, headHalfOf, records)
    local TG = RR and RR.TrackGraph
    if not (Coupling.WHEELS_SET_POINTS and rec and rec.route and rec.baseId and TG and TG.trailedAgainst
            and TG.has(rec.baseId)) then
        return {}
    end
    local dF, dB = Coupling.trainSpan(rec.units, rec.distance, headHalfOf and headHalfOf(rec) or 0)
    local list = TG.trailedAgainst(rec.baseId, rec.route, dB, dF)
    if #list == 0 or not records then return list end
    local others = {}
    for _, r in ipairs(records) do if r ~= rec then others[#others + 1] = r end end
    local out = {}
    for _, t in ipairs(list) do
        if not Coupling.switchLockedBy(others, rec.baseId, t.sw, headHalfOf) then
            out[#out + 1] = t
        end
    end
    return out
end

-- AND THE POINTS SPRING BACK, as a trailable switch's do: once nothing holds them any more
-- (switchLockedBy over every record, each with its own lockPad) the lever goes back to where the
-- player left it. Without this the wye turn stopped working -- trail through s3, pull clear, back
-- out, and she went back the way she came, because the wheels had left s3 set for her own leg
-- (owner, 2026-09-26: backing out must obey the lever). `sprung` is the adapters' table
-- { [netId] = { [switchId] = <the player's lever position> } } -- persisted in RR_World, so a save
-- made while she stands across the points still springs back once she is clear.
-- springBack(sprung, records, headHalfOf) -> { { netId, sw, state }, ... } to apply; the caller
-- sets the states and drops the entries.
function Coupling.springBack(sprung, records, headHalfOf)
    local out = {}
    local TG = RR and RR.TrackGraph
    if type(sprung) ~= "table" or not TG then return out end
    for netId, net in pairs(sprung) do
        if type(net) == "table" then
            for swId, orig in pairs(net) do
                local sw
                for _, s in ipairs(TG.switches(netId) or {}) do if s.id == swId then sw = s end end
                if not sw then
                    out[#out + 1] = { netId = netId, swId = swId }     -- gone from the net: drop it
                elseif not Coupling.switchLockedBy(records, netId, sw, headHalfOf) then
                    out[#out + 1] = { netId = netId, swId = swId, sw = sw,
                                      state = (orig == "reverse") and "reverse" or "normal" }
                end
            end
        end
    end
    return out
end

-- heldSwitches(rec, switches, headHalf) -> the ids of every switch in `switches` this record holds
-- (its span + lockPad covers the point on its own route), in the list's order; {} when none or when
-- the record has no route. What a cut's registry row remembers (writeCutRow).
function Coupling.heldSwitches(rec, switches, headHalf)
    local out = {}
    if not (rec and rec.route and switches) then return out end
    local dF, dB = Coupling.trainSpan(rec.units, rec.distance, tonumber(headHalf) or 0)
    local p = Coupling.lockPad(rec)
    for _, s in ipairs(switches) do
        if s.at and s.id ~= nil and not Coupling.switchClear(rec.route, dB, dF, { s }, p) then
            out[#out + 1] = s.id
        end
    end
    return out
end

--------------------------------------------------------------------------
-- uncoupleRefusal(state) -> key, why          or nil when uncoupling may go ahead
--
-- THE ORDER IS THE RULE, NOT A DETAIL -- the first true refusal is the one the player is told,
-- which is RR_Engine.startRefusal's lesson (fuel above OUT OF ORDER would send a worn-out
-- locomotive's driver looking for diesel). So:
--   1. cab       -- (AQ): the job is done from the GROUND. A man in a cab is not at a coupler,
--                   and saying anything else about the joint to him answers a question he is
--                   not placed to ask. The menu is simply absent from the seat, as vanilla's
--                   vehicle menu is absent for an occupant.
--   2. rolling   -- nobody lifts a cut lever on a moving train, and a moving train also makes
--                   every answer below it stale (the joint moves).
--   3. far       -- more than REACH from the joint. After "rolling", because a rolling train's
--                   joint is moving away from him: "stop her" is the actionable one.
-- `why` is the short name ("cab", "rolling", "far"): the menu is ABSENT for "cab" and "far"
-- and greys itself with the key for "rolling".
--
-- THERE IS NO "SWITCH" REFUSAL ANY MORE (owner, 2026-09-25). Decision 2 refused a cut whose
-- stretch, plus SWITCH_PAD, covered a switch point -- and on a terminal with many branches that
-- refused exactly the job the terminal is for: pushing cars into a branch and leaving them there,
-- to clear the main. What the rule protected is kept by other means: the points under (and within
-- CUT_LOCK_PAD of) a standing cut cannot be thrown (switchLockedBy), a WAITING cut holds them
-- through its registry row, and a cut fouling the other leg therefore keeps the switch set for
-- its own. The row, its string, and cutDerailed (the wreck exemption from it, 2026-09-24) are
-- deleted, not switched off.
--
-- THERE IS NO "DERAILED" REFUSAL, AND THERE WAS ONE UNTIL SUB-STEP 3f (owner, 2026-09-18:
-- "any joint, always"). Decision 6 of ROLLING_STOCK_DESIGN part IX is that a derailed car is
-- cut off BY HAND, at the price of an ordinary uncoupling -- so a wreck anywhere in the train,
-- the locomotive included, refuses nothing here. The cars that go with the cut keep their
-- frozen wreck poses and the cut is born derailed (RR_Cuts.split); the part that stays with her
-- drives again only if nothing in it is still off the rails. Deleted, not switched off (the
-- WET_FAC rule), with its string.
--
-- FAILS CLOSED: a state that does not say where the joint is, or how fast she is going, is
-- refused -- an unknown speed reads as rolling and an unknown distance as out of reach.
--
-- state = { inCab = bool, speed = m/s, dist = tiles to the joint }
--------------------------------------------------------------------------
Coupling.REFUSALS = {
    { why = "cab",      key = "IGUI_RR_Uncouple_InCab",
      test = function(s) return s.inCab == true end },
    { why = "rolling",  key = "IGUI_RR_Uncouple_Rolling",
      test = function(s) return not (math.abs(tonumber(s.speed) or math.huge) <= Coupling.V_STOP) end },
    { why = "far",      key = "IGUI_RR_Uncouple_TooFar",
      test = function(s) return not ((tonumber(s.dist) or math.huge) <= Coupling.REACH) end },
}

function Coupling.uncoupleRefusal(state)
    state = state or {}
    for _, r in ipairs(Coupling.REFUSALS) do
        if r.test(state) then return r.key, r.why end
    end
    return nil
end

--------------------------------------------------------------------------
-- COUPLING ON CONTACT (Task 3.B-2 part 2, sub-step 3c, 2026-09-18; decision 4).
--
-- The automatic coupler closes by itself when the train runs into a standing cut: the knuckle
-- is open, the other one pushes it shut, the lock drops under its own weight. So coupling is
-- NOT an action -- it is what a contact becomes, and the only questions are how fast and
-- whether this end may take it.
--
-- THE NUMBERS:
--   V_CLEAN   1.8 m/s -- the AAR's "no more than 4 mph" (decision 4, from the rules, not
--             invented). At or under it the coupling is clean.
--   V_HARD    8.0 m/s -- at or over it there is no coupling at all: the existing HARD rule
--             (RR_Obstacle.THRESH.V_DERAIL_IMPACT, RR_Wreck.CASCADE.CAR_V0). The suite holds
--             the three equal, because a coupling that derails at one number and a buffer
--             that derails at another is two rules for one strike.
--   WEAR_MIN / WEAR_MAX -- the wear a ROUGH coupling costs EACH of the two units at the joint,
--             linear in the excess over V_CLEAN: WEAR_MIN just over 1.8 m/s, WEAR_MAX just
--             under 8.0. Decision 4 says only "the higher the excess, the more wear"; these two
--             numbers are PROPOSED KNOBS (2026-09-18), set against the one scale the mod
--             already has -- a HARD strike on a railcar costs 2 % at 10 km/h and ~8 % at
--             8 m/s (RR_Obstacle.HARD.BANDS). A coupling that WORKS costs half a strike that
--             stops her at the same speed: 0.5 % at the bottom (a few rough ones are free in
--             practice), 4 % at the top. At 3 m/s that is 1.2 % per unit. The owner may move
--             them; the suite holds only that the curve rises and stays under the strike's.
--   CONTACT_EPS -- how far a contact face may already sit past the other one on the tick
--             before and still count as "reaching it": float noise, and the split leaving the
--             two faces exactly touching. A deeper overlap is not a contact (it did not happen
--             this tick), which is what keeps a train that is somehow inside a cut from being
--             welded to it.
--------------------------------------------------------------------------
Coupling.V_CLEAN     = 1.8
Coupling.V_HARD      = 8.0
Coupling.WEAR_MIN    = 0.005
Coupling.WEAR_MAX    = 0.04
Coupling.CONTACT_EPS = 0.05

--------------------------------------------------------------------------
-- contact(trainTailFaceD, cutFaceD) -> gap, tiles
--
-- ONE DIMENSION, ALONG THE TRAIN'S OWN ROUTE (decision 4: not the obstacle sweep). Both
-- arguments are mileages on the train's route: its tail coupler face, and the near coupler face
-- of the cut projected onto that route. The gap is positive while the two stand apart and
-- reaches 0 when the knuckles touch -- `RR_Consist.COUPLER_GAP` apart, the spacing of a coupled
-- train, so a coupling made at gap 0 leaves the cars exactly where RR_Consist.append would have
-- put them. The same function measures the NOSE: contact(cutFaceD, noseFaceD) is the gap from
-- her front coupler to a cut standing ahead of her -- the higher face first, always.
--------------------------------------------------------------------------
function Coupling.contact(trainTailFaceD, cutFaceD)
    local C = RR and RR.Consist
    local g = (C and C.COUPLER_GAP) or 0
    return (tonumber(trainTailFaceD) or 0) - (tonumber(cutFaceD) or 0) - g
end

-- touches(gap0, gap1) -> true when this tick carried the face ONTO the other one: it stood at
-- or short of it (within CONTACT_EPS) and is past it now.
function Coupling.touches(gap0, gap1)
    if gap0 == nil or gap1 == nil then return false end
    return gap0 >= -Coupling.CONTACT_EPS and gap1 < 0
end

--------------------------------------------------------------------------
-- impactTier(v) -> "clean" | "rough" | "hard", wear
--
-- `v` is the closing speed in m/s (sign ignored). Clean at or under V_CLEAN; hard at or over
-- V_HARD -- inclusive, the same `>=` as RR_Wreck.cascade and RR_Obstacle.shouldDerailImpact;
-- rough between, with the wear each unit at the joint takes. Wear is 0 for clean and for hard:
-- a hard strike is not a coupling, and its damage is the HARD rule's (RR_Obstacle.impactDamage).
--------------------------------------------------------------------------
function Coupling.impactTier(v)
    local a = math.abs(tonumber(v) or 0)
    if a >= Coupling.V_HARD then return "hard", 0 end
    if a <= Coupling.V_CLEAN then return "clean", 0 end
    local span = Coupling.V_HARD - Coupling.V_CLEAN
    local t = (span > 0) and ((a - Coupling.V_CLEAN) / span) or 1
    if t < 0 then t = 0 elseif t > 1 then t = 1 end
    return "rough", Coupling.WEAR_MIN + (Coupling.WEAR_MAX - Coupling.WEAR_MIN) * t
end

--------------------------------------------------------------------------
-- postSpeed(v, massTrain, massCut) -> the speed after coupling, by momentum (decision 4):
-- v * M / (M + m). Signed: it keeps the direction the train was going. Masses in any one unit
-- (the adapter hands kg); a train with no mass, or a cut with none, leaves v as it was.
--------------------------------------------------------------------------
function Coupling.postSpeed(v, massTrain, massCut)
    local vv = tonumber(v) or 0
    local M = tonumber(massTrain) or 0
    local m = tonumber(massCut) or 0
    if M <= 0 or m < 0 or M + m <= 0 then return vv end
    return vv * M / (M + m)
end

--------------------------------------------------------------------------
-- contactOutcome(s) -> outcome, why, tier, wear
--
-- What a contact with a standing cut becomes. `outcome` is "couple", "stop" (she stands at the
-- coupler as at a buffer -- the HARD rule at that speed, which below V_HARD is a stop and a
-- little wear) or "hard" (no coupling: the HARD rule, derailments and all). THE ORDER IS THE
-- RULE (RR_Engine.startRefusal's lesson): the first true line is the one the driver is told.
--   1. hard      -- at or over V_HARD nothing couples, whoever is driving and whichever end.
--   2. derailed  -- a car of the cut is off the rails: sub-step 3f.
--   3. unbound   -- a car of the cut has not streamed in: nothing to tag, nothing to pose.
--   3a. reach    -- (step 4e, a SERVER only) the coupled train would be longer than the server
--                   keeps loaded round her (withinReach over RR.ServerTrain.MAX_REACH, above):
--                   `s.fits == false`. Singleplayer never passes `fits`, so the row cannot bite
--                   there -- the third deliberate SP / MP divergence stays one line.
--   4. licence   -- the driver may not work a consist (RR_Training.mayConsist); no driver at
--                   all (the debug cruise) is no licence either -- decision 4, "without a
--                   licence the train stands at the cut".
-- The structural refusal (3f) stands above the licence on purpose: reading the book would not
-- make it couple, so naming the book there would send him the wrong way.
-- WHICH END MET WHICH IS NOT A REFUSAL ANY MORE (sub-steps 3d + 3g, 2026-09-18): her tail or
-- her nose, the cut's first car or its last -- all four couple. Until then her nose was a stop
-- naming 3g and the cut's far end a stop naming 3d; those rows are deleted, not switched off.
--
-- s = { speed = m/s, cutDerailed = bool, cutUnbound = bool, fits = bool|nil, licensed = bool }
--------------------------------------------------------------------------
--------------------------------------------------------------------------
-- HOW LONG A TRAIN MAY BE -- AND THE MOD'S THIRD DELIBERATE SP / MP DIVERGENCE (owner's
-- decision 4 of ROLLING_STOCK_DESIGN part X, 2026-09-19, AMENDED BY MEASUREMENT 2026-09-21).
--
-- In singleplayer there is NO limit, and that is not an oversight: the price of a car there is a
-- few pose writes a tick. On a server the tail has to stay inside the ground the server keeps
-- loaded round the players, or its body is virtualised where the train left it (risk R1). The
-- design wrote the limit as a COUNT, 8 cars, "and the number may go down by measurement". The
-- measurement (owner, testbed, 2026-09-21: `/rrcar add 8`, a few hundred tiles at line speed,
-- `/rrdump`) says the limit is not a count at all: the cars whose centre stood 82.7 tiles behind
-- hers or nearer kept their bodies, and the two at 96.1 and 109.5 lost them. What the server loses
-- is a DISTANCE, so the owner chose the rule by LENGTH -- the dummy car is 13.4 tiles and a real
-- car from the art will not be, so a count would have gone wrong the day the art lands.
--
-- reach(units) -> tiles from HER centre to the farthest unit's centre, either way (a car at her
-- nose is as far from the cab as one behind her). 0 for a bare locomotive.
-- withinReach(units, maxReach) -> true when the train fits; always true when maxReach is nil
-- (singleplayer). A server passes RR.ServerTrain.MAX_REACH (85: six dummy cars, the last at
-- 82.7 as measured). The admin verb /rrcar asks it in 4a; the coupling on contact asks the same
-- function since 4e (the server measures the train joinAt would make, and hands contactOutcome
-- `fits`), never a second copy of the number.
-- The other two divergences: re-railing admin-or-procedure (RR_MPRules.mayRerail) and
-- MP_TIME_FAC (RR_Rerail.C). Do not "harmonise" any of the three.
--------------------------------------------------------------------------
function Coupling.reach(units)
    local r = 0
    for _, u in ipairs(units or {}) do
        local o = math.abs(tonumber(u.offset) or 0)
        if o > r then r = o end
    end
    return r
end

-- MAX_REACH: how far (tiles, her centre to the farthest car's) a train may reach -- R1 (2026-09-21)
-- measured a car at 82.7 kept and one at 96.1 lost on a server. SINGLEPLAYER TOO since 2026-09-25
-- (owner: a train of five took more cars on at its nose): the loaded window is the same size.
-- The server's knob (ServerTrain.MAX_REACH, `/rrcar max`) starts from this number.
Coupling.MAX_REACH = 85

function Coupling.withinReach(units, maxReach)
    local m = tonumber(maxReach)
    if m == nil then return true end
    return Coupling.reach(units) <= m
end

function Coupling.contactOutcome(s)
    s = s or {}
    local tier, wear = Coupling.impactTier(s.speed)
    if tier == "hard" then return "hard", "hard", tier, 0 end
    -- A LYING CUT COUPLES, BUT ONLY AT A WALK (3f-3, owner 2026-09-19): a locomotive has to
    -- be able to take a derailed car on to pull it back onto the rails, so a CLEAN contact
    -- couples -- the train then carries the wreck and stands, as any train with a car off the
    -- rails does. A rough one is no coupling: a train running into a car lying across the
    -- ballast is a buffer, not a coupler (and the hard tier above is the HARD rule as ever).
    if s.cutDerailed == true and tier ~= "clean" then return "stop", "derailed", tier, 0 end
    if s.cutUnbound == true then return "stop", "unbound", tier, 0 end
    -- nil = no limit asked (singleplayer); only an explicit false is a train too long
    if s.fits == false then return "stop", "reach", tier, 0 end
    if s.licensed ~= true then return "stop", "licence", tier, 0 end
    return "couple", nil, tier, wear
end

--------------------------------------------------------------------------
-- mergeAt(units, cutUnits, reversed, headHalfCoupler, gap, atNose) -> added     or nil, why
--
-- The units the train takes on, as NEW tables (shallow copies carrying every field, the
-- adapter's engine handles included -- copied, never read), IN THE ORDER THEY STAND IN THE NEW
-- LIST (route order, front to back): the caller appends them after units[n] at her tail, or
-- puts them in front of units[1] at her nose (`atNose`, sub-step 3g). The car at the joint
-- stands one coupled spacing from the train's end unit (RR_Consist.append's own rule: that
-- unit's coupler half + gap + its own), and every other car at the same distance from it as it
-- stood in the cut. Neither input is written, so a caller that refuses after looking has
-- changed nothing; and because the tables are new, nothing the cut's record still holds can go
-- on writing a car that has moved to the train -- the other half of splitAt's hand-over.
--
-- `reversed` (sub-step 3d): the cut's first car is at the LOW end of the train's route -- it
-- points against her route -- so its cars stand in the train in the OTHER order, and each one's
-- `f` (turned end for end) is toggled on the copy. The flag is kept, not recomputed at the next
-- coupling: a caboose's two ends are not the same end.
--
-- The train, the cut and the result must all pass RR_Consist.check (a car already in the
-- train -- a repeated id -- is refused; so is a locomotive in the cut).
--------------------------------------------------------------------------
function Coupling.mergeAt(units, cutUnits, reversed, headHalfCoupler, gap, atNose)
    local C = RR and RR.Consist
    if not (C and C.check) then return nil, "RR_Consist is not loaded" end
    local okT, whyT = C.check(units)
    if not okT then return nil, "the train is malformed: " .. tostring(whyT) end
    if not (cutUnits and #cutUnits >= 1) then return nil, "the cut is empty" end
    for i, u in ipairs(cutUnits) do
        if u.kind == "loco" then return nil, "unit " .. i .. " of the cut is a locomotive" end
    end
    local okC, whyC = C.check(cutUnits)
    if not okC then return nil, "the cut is malformed: " .. tostring(whyC) end
    local m = #cutUnits
    -- the cut in ROUTE order (front to back on the train's route), with each car's distance
    -- behind the front-most one as it stood in the cut
    local seq, rel = {}, {}
    for k = 1, m do
        local src = reversed and cutUnits[m + 1 - k] or cutUnits[k]
        local u = {}
        for key, v in pairs(src) do u[key] = v end
        if reversed then
            if src.f == true then u.f = nil else u.f = true end
            -- A WRECK'S HEADING IS IN THE ROUTE FRAME TOO (owner, MP 2026-09-26: no "Uncouple" at
            -- the joint between her and a derailed car coupled at her NOSE the other way round).
            -- Turning the car end for end without turning its frozen pose left the pose pointing
            -- the cut's way, so the joint was measured at the car's FAR sill, a car length off,
            -- and the menu hid as "far". The drawn facing is dir x (f and -1 or 1), so flipping
            -- both leaves the wreck exactly where it lay on screen.
            local w = src.wreck
            if w then
                u.wreck = { x = w.x, y = w.y, z = w.z, dirX = -(w.dirX or 0), dirY = -(w.dirY or 0) }
            end
        end
        local o = tonumber(src.offset) or 0
        if reversed then rel[k] = (tonumber(cutUnits[m].offset) or 0) - o
        else rel[k] = o - (tonumber(cutUnits[1].offset) or 0) end
        seq[k] = u
    end
    local g = gap or C.COUPLER_GAP
    local all = {}
    if atNose then
        local nb = units[1]
        local offAdj = (tonumber(nb.offset) or 0)
                     - C.spacing(C.halfCoupler(nb, headHalfCoupler) or 0, C.halfCoupler(seq[m], headHalfCoupler) or 0, g)
        for k = 1, m do seq[k].offset = offAdj - (rel[m] - rel[k]) end
        for k = 1, m do all[#all + 1] = seq[k] end
        for _, u in ipairs(units) do all[#all + 1] = u end
    else
        local last = units[#units]
        local base = (tonumber(last.offset) or 0)
                   + C.spacing(C.halfCoupler(last, headHalfCoupler) or 0, C.halfCoupler(seq[1], headHalfCoupler) or 0, g)
        for k = 1, m do seq[k].offset = base + rel[k] end
        for _, u in ipairs(units) do all[#all + 1] = u end
        for k = 1, m do all[#all + 1] = seq[k] end
    end
    local okA, whyA = C.check(all)
    if not okA then return nil, "the coupled train would be malformed: " .. tostring(whyA) end
    return seq
end

--------------------------------------------------------------------------
-- joinAt(units, added, atNose) -> the coupled train as a NEW list, in route order: `added`
-- (mergeAt's answer) in front of units[1] at her nose, after units[n] at her tail. Neither input
-- is written. What the server measures the length limit on before it couples (step 4e) and what
-- it hands setConsist when it does -- one statement of "the train after the coupling".
--------------------------------------------------------------------------
function Coupling.joinAt(units, added, atNose)
    local all = {}
    if atNose then
        for _, u in ipairs(added or {}) do all[#all + 1] = u end
        for _, u in ipairs(units or {}) do all[#all + 1] = u end
    else
        for _, u in ipairs(units or {}) do all[#all + 1] = u end
        for _, u in ipairs(added or {}) do all[#all + 1] = u end
    end
    return all
end

--------------------------------------------------------------------------
-- THE GEOMETRY OF A CONTACT (moved here from client/RR_Cuts in sub-step 4a-0).
--
-- A cut's end coupler faces are WORLD points on the cut's OWN route; a train meets them on
-- HERS. The two routes are never assumed to number the same rails the same way ((T), (AB)):
-- the faces are projected onto the train's route as world points, never carried over as the
-- cut's own mileage.
--
-- faceOnRoute(route, x, y) -> s, off : the arc length on `route` nearest the point, and how far
-- off it the point is. PAST AN OPEN END the projection is extended along the end segment (the
-- inverse of RR_Spline.sampleExt) rather than clamped to the end: a train backed to a buffer
-- stops with her LAST CAR'S CENTRE on the end node (RR_Consist.tailOffset), so its rear coupler
-- overhangs the rails by half a car -- and a cut uncoupled there has a face that is off the end
-- of the route but ON its line. Clamped, that face would read as "not on her track" and she
-- would pass through the cut; extended, `off` is the sideways distance only.
--------------------------------------------------------------------------
--
-- `near` (optional, 2026-11-04): HER mileage. A route that runs through a turning loop passes the
-- rails behind it twice, in opposite directions (RR_TrackGraph.locateOnRoute says why), and the
-- first pass is not necessarily the one she is on: a train turned on the Brandenburg balloon and
-- driven back toward a cut standing on the branch had its faces projected onto the pass running
-- TOWARD the loop, hundreds of tiles behind her, and she would have driven straight through it.
-- The pass nearest her is the one a contact can happen on.
function Coupling.faceOnRoute(route, x, y, near)
    local nodes = route.nodes
    local s, off, i, t, nPasses = RR.TrackGraph.locateOnRoute(route, x, y, nil, nil, near)
    local n = #nodes
    if not route.looped and n >= 2 and ((i == 1 and t <= 0) or (i == n - 1 and t >= 1)) then
        local a, b = nodes[i], nodes[i + 1]
        local dx, dy = b.x - a.x, b.y - a.y
        local L = math.sqrt(dx * dx + dy * dy)
        if L > 1e-9 then
            dx, dy = dx / L, dy / L
            local start = (i == 1 and t <= 0)
            local ex, ey = start and a.x or b.x, start and a.y or b.y
            local along = (x - ex) * dx + (y - ey) * dy
            if (start and along < 0) or ((not start) and along > 0) then
                return s + along, math.abs((y - ey) * dx - (x - ex) * dy), nPasses
            end
        end
    end
    return s, off, nPasses
end

--------------------------------------------------------------------------
-- projectCut(e, c) -> pr : the cut's two faces on the train's route, CACHED on the cut
-- (`c._proj`) until the train's route TABLE changes (a switch thrown, a re-anchor).
--   pr.on            both faces lie on her track (within SWITCH_ON_ROUTE); false = no contact
--   pr.hi / pr.lo    the higher and the lower face, as mileages on HER route
--   pr.hiFirst / pr.loFirst   which of them is the cut's FIRST car's face
--   pr.hiX, pr.hiY / pr.loX, pr.loY   the faces as world points (the joint a sound plays at)
--   pr.offF / pr.offR   how far off her track each face stands (the report's number)
-- `e` and `c` are records: route, distance, units, and the world offset ox/oy (0 when absent).
--------------------------------------------------------------------------
-- ...UNLESS her route passes a face more than once (a turning loop, faceOnRoute): then the pass is
-- the one nearest HER, and the answer is re-taken once she has moved PROJ_REUSE tiles from where it
-- was taken. The two passes of one point are a whole loop apart (the N2 balloon alone is ~180 tiles
-- round), so a re-take every 20 tiles can never pick the far one while the near one is in reach.
Coupling.PROJ_REUSE = 20
function Coupling.projectCut(e, c)
    local pr = c._proj
    if pr and pr.route == e.route
       and not (pr.multi and math.abs((e.distance or 0) - (pr.near or 0)) > Coupling.PROJ_REUSE) then
        return pr
    end
    pr = { route = e.route, on = false, near = e.distance or 0 }
    c._proj = pr
    local units = c.units
    if not (units and #units >= 1 and c.route and e.route and e.route.nodes and e.route.cum
            and RR.TrackGraph and RR.TrackGraph.locateOnRoute) then return pr end
    local u1, un = units[1], units[#units]
    local fF = c.distance + (RR.Consist.halfCoupler(u1, 0) or 0)
    local fR = RR.Consist.unitDistance(c.distance, un) - (RR.Consist.halfCoupler(un, 0) or 0)
    local pF = RR.Spline.sampleExt(c.route, fF)
    local pR = RR.Spline.sampleExt(c.route, fR)
    local wFx, wFy = pF.x + (c.ox or 0), pF.y + (c.oy or 0)
    local wRx, wRy = pR.x + (c.ox or 0), pR.y + (c.oy or 0)
    local sF, offF, nF = Coupling.faceOnRoute(e.route, wFx - (e.ox or 0), wFy - (e.oy or 0), pr.near)
    local sR, offR, nR = Coupling.faceOnRoute(e.route, wRx - (e.ox or 0), wRy - (e.oy or 0), pr.near)
    pr.multi = ((nF or 1) > 1) or ((nR or 1) > 1)
    local tol = Coupling.SWITCH_ON_ROUTE or 0.5
    pr.offF, pr.offR = offF, offR
    if offF > tol or offR > tol then return pr end        -- not on her track: no contact at all
    pr.on = true
    if sF >= sR then
        pr.hi, pr.hiFirst, pr.hiX, pr.hiY = sF, true, wFx, wFy
        pr.lo, pr.loFirst, pr.loX, pr.loY = sR, false, wRx, wRy
    else
        pr.hi, pr.hiFirst, pr.hiX, pr.hiY = sR, false, wRx, wRy
        pr.lo, pr.loFirst, pr.loX, pr.loY = sF, true, wFx, wFy
    end
    return pr
end

--------------------------------------------------------------------------
-- findContact(e, cuts, d0, d1, headHalfCoupler) -> { cut, atTail, proj, dContact }   or nil
--
-- WHICH CUT THIS TICK'S MOVE REACHES. `d0 -> d1` is HER mileage over the tick (after the
-- obstacle sweep); reversing, the train's REAR coupler face leads and meets a cut's HIGHER
-- face, forward her FRONT face -- hers, or the front car's when cars stand at her nose (3g) --
-- meets a cut's LOWER one. Of several cuts reached in one tick the NEAREST along the move wins.
-- `dContact` is HER mileage with the two faces COUPLER_GAP apart: where the adapter stands her.
-- `headHalfCoupler` is the locomotive's own centre-to-coupler length -- a fact about her animal,
-- so the adapter measures it; every car's is RR_Consist's.
-- A face already more than CONTACT_EPS inside is not a contact (touches), a cut she is backing
-- AWAY from is never reached, and a record is never its own cut.
--------------------------------------------------------------------------
function Coupling.findContact(e, cuts, d0, d1, headHalfCoupler)
    if not (e and cuts and d0 and d1) then return nil end
    local dd = d1 - d0
    if math.abs(dd) < 1e-9 then return nil end
    local C = RR and RR.Consist
    local units = e.units
    local hh = tonumber(headHalfCoupler) or 0
    local tailOff, frontOff = 0, 0
    if units and #units > 1 then
        tailOff  = C.tailOffset(units)
        frontOff = C.frontOffset(units)
    end
    local last = units and units[#units]
    local hLast = hh
    if last and last.kind ~= "loco" then hLast = C.halfCoupler(last, hh) or hh end
    -- her FRONT end is the front-most unit's coupler: hers, or a car's at her nose (3g)
    local first = units and units[1]
    local hFirst = hh
    if first and first.kind ~= "loco" then hFirst = C.halfCoupler(first, hh) or hh end
    local best, bestD, bestPr = nil, nil, nil
    for _, c in ipairs(cuts) do
        if c ~= e then
            local pr = Coupling.projectCut(e, c)
            if pr.on then
                if dd < 0 then
                    local g0 = Coupling.contact(d0 - tailOff - hLast, pr.hi)
                    local g1 = Coupling.contact(d1 - tailOff - hLast, pr.hi)
                    if Coupling.touches(g0, g1) then
                        local dc = d1 - g1
                        if not bestD or dc > bestD then best, bestD, bestPr = c, dc, pr end
                    end
                else
                    local g0 = Coupling.contact(pr.lo, d0 - frontOff + hFirst)
                    local g1 = Coupling.contact(pr.lo, d1 - frontOff + hFirst)
                    if Coupling.touches(g0, g1) then
                        local dc = d1 + g1
                        if not bestD or dc < bestD then best, bestD, bestPr = c, dc, pr end
                    end
                end
            end
        end
    end
    if not best then return nil end
    return { cut = best, atTail = (dd < 0), proj = bestPr, dContact = bestD }
end

--------------------------------------------------------------------------
-- A STANDING CUT'S ROW IN THE REGISTRY (moved here from client/RR_Cuts in sub-step 4a-0; the
-- FORMAT IS UNCHANGED). The registry is one table in the world's global ModData
-- (`RR_World.rrCuts`), keyed "c<id>" by the cut's id -- its first car's animal id. It is what
-- lets a cut whose chunk has not streamed in stay WAITING rather than lost, and what names the
-- kind of a cut of one car (which has no rrConsist). Fetching the registry table is the
-- adapter's (ModData is an engine call); what a row holds is stated here, once, so the server's
-- registry (sub-step 4d) is the same rows in the same file of the same world.
--
--   id, ids[], kinds[]        the cut and its cars, in the cut's own order
--   routeId, baseId, d        the route it stood on and its mileage there -- a HINT only:
--   x, y, z, dirX, dirY       the ANCHOR, in world coordinates, is the authority on load ((T), (AB))
--   ox, oy, oz                the record's world offset
--   tx, ty, tz                the tile it was last seen on (for the report's WAITING line)
--   derailed                  boolean, always written
--   sw[]                      the ids of the switches the cut holds (heldSwitches), so a WAITING
--                             cut holds its points too (switchLockedBy's `rows`, 2026-09-25).
--                             Written when the adapter hands the net's switch list and the cut
--                             has a route; otherwise the row's previous list is kept.
--------------------------------------------------------------------------
function Coupling.cutRowKey(id) return "c" .. tostring(id) end

--------------------------------------------------------------------------
-- jointOf(units, a, b) -> j, or nil       (step 4d, 2026-09-23)
--
-- THE `uncouple` COMMAND NAMES A JOINT BY ITS TWO UNITS, NOT BY ITS INDEX: `a` is the animal id of
-- the unit on the near side of the joint in the list's order, `b` the one on the far side -- what
-- the client's bar remembered when it opened (RR_UncoupleAction.leftId / .rightId). An index is a
-- CONCLUSION about a list the server may have changed since (a car added, a cut taken on); two
-- ids are an ADDRESS, and the change is found by the lookup failing. Either order is accepted --
-- the two sit next to each other or they do not -- and nil means the joint is gone.
--------------------------------------------------------------------------
function Coupling.jointOf(units, a, b)
    if not (units and a ~= nil and b ~= nil) then return nil end
    for j = 1, #units - 1 do
        local x, y = units[j].id, units[j + 1].id
        if (x == a and y == b) or (x == b and y == a) then return j end
    end
    return nil
end

--------------------------------------------------------------------------
-- cutVisibility(d2, toldVersion, version, far, hyst) -> "send" | "gone" | nil   (step 4d)
--
-- DECISION 5 OF ROLLING_STOCK_DESIGN part X: a client is told nothing about a cut past FAR_RANGE,
-- as about a train. A cut is described to a player ONCE when he comes within `far` of its nearest
-- unit and again on every change (`version`), and taken back (`cutgone`) when he is `hyst` past
-- that -- a band, so a man standing on the boundary is not sent the same cut and its removal
-- twice a second. Inside the band a player who already holds the cut is still told of a change:
-- he is drawing it. `d2` nil (the cut has no pose yet) is never "send".
--   toldVersion -- the version this player was last sent, nil when he holds nothing
--------------------------------------------------------------------------
function Coupling.cutVisibility(d2, toldVersion, version, far, hyst)
    far, hyst = tonumber(far) or 100, tonumber(hyst) or 0
    local inside = d2 ~= nil and d2 <= far * far
    if inside then
        if toldVersion ~= version then return "send" end
        return nil
    end
    if toldVersion == nil then return nil end
    local out = (d2 == nil) or d2 > (far + hyst) * (far + hyst)
    if out then return "gone" end
    if toldVersion ~= version then return "send" end
    return nil
end

local function tileOf(v) return math.floor((tonumber(v) or 0) + 0.001) end

-- writeCutRow(reg, c, switches) -> the row written, or nil
function Coupling.writeCutRow(reg, c, switches)
    if type(reg) ~= "table" or not (c and c.units and c.anchor) then return nil end
    local held
    if switches and c.route then
        held = Coupling.heldSwitches(c, switches, 0)
    else
        local prev = reg[Coupling.cutRowKey(c.id)]
        held = type(prev) == "table" and prev.sw or nil
    end
    local ids, kinds = {}, {}
    for i, u in ipairs(c.units) do ids[i] = u.id; kinds[i] = u.kind end
    local a = c.anchor
    local lp = c.lastPose or a
    local row = {
        id = c.id, ids = ids, kinds = kinds,
        routeId = c.routeId, baseId = c.baseId, d = c.distance,
        ox = c.ox or 0, oy = c.oy or 0, oz = c.oz or 0,
        x = a.x, y = a.y, z = a.z or 0, dirX = a.dirX, dirY = a.dirY,
        tx = tileOf(lp.x), ty = tileOf(lp.y), tz = tileOf(lp.z),
        derailed = c.derailed and true or false,
        sw = held,
    }
    reg[Coupling.cutRowKey(c.id)] = row
    return row
end

function Coupling.clearCutRow(reg, id)
    if type(reg) ~= "table" then return end
    reg[Coupling.cutRowKey(id)] = nil
end

-- readCutRow(row) -> the fields of a cut RECORD a row stands for (no units: those come from the
-- first car's rrConsist, or from kinds[1] for a cut of one), every number defaulted the way a
-- load always defaulted it. nil for something that is not a row.
function Coupling.readCutRow(row)
    if type(row) ~= "table" then return nil end
    return {
        id = row.id, baseId = row.baseId, routeId = row.routeId,
        distance = tonumber(row.d) or 0,
        ox = tonumber(row.ox) or 0, oy = tonumber(row.oy) or 0, oz = tonumber(row.oz) or 0,
        anchor = { x = tonumber(row.x) or 0, y = tonumber(row.y) or 0, z = tonumber(row.z) or 0,
                   dirX = tonumber(row.dirX) or 1, dirY = tonumber(row.dirY) or 0 },
        derailed = row.derailed and true or false,
        firstKind = row.kinds and row.kinds[1] or nil,
    }
end

RR = RR or {}
RR.Coupling = Coupling
return Coupling
