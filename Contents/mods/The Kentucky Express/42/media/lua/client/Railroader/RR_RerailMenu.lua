--***********************************************************************
-- Railroader / RR_RerailMenu  -- "Put it back on the rails"
--   SOLO: DEBUG-GATED (`-debug`)   ·   CONNECTED CLIENT: OPEN TO EVERY PLAYER
--
-- Derailment is TERMINAL by design (Task 1.N step 6): the loco detaches from the spline,
-- freezes at a wreck pose, the engine dies and the controls refuse -- for good. A real
-- re-railing mechanic (crane, crew, hours of work) is the deferred owner-B plan, and this
-- file is NOT it. It is the development back door: one context-menu entry that calls
-- RR_TrainEntity.rerail and lifts the loco back onto the rails at the point it left them.
--
-- ============================ THE GATE IS MODE-DEPENDENT ============================
-- MULTIPLAYER_ORIGIN.md #9 adopts RailroaderMP's translation of this idea into
-- multiplayer -- the entry hangs off the server there, not off `-debug`:
--   * client: the shared rule decides whether the entry is DRAWN;
--   * server: RR_ServerTrain re-validates, so a forged command is rejected.
--
-- AND SINCE 2026-08-31 THE MULTIPLAYER HALF OF THAT RULE IS OPEN TO EVERY PLAYER, NOT
-- ONLY TO ADMINS (owner). A wreck was recoverable only by the `admin` role, which on a
-- public server means "the train is gone until the owner happens to be online" -- nobody
-- is on call around the clock and there is no rung between admin and everybody else.
-- It is a STOPGAP of the same kind as M6's wrench and duct tape, and it goes back to
-- admins the day the real re-railing mechanic lands. THE ARGUMENT LIVES IN ONE PLACE
-- AND IT IS NOT HERE: RR_MPRules.mayRerail, which both this file and the server call.
-- What is NOT widened with it: the admin chat verbs (/rrdump, /rrchain, /rrdebug,
-- /rrcruise, /rrrerail), which keep asking RR_ServerTrain.isAdminPlayer -- `/rrcruise`
-- alone drives an empty cab on a live server, and that is a different decision.
--
-- THEIR FILE CANNOT SIMPLY BE TAKEN, AND THE REASON IS ONE BYTECODE LINE. `isAdmin()`
-- opens with `if (GameClient.client)` and RETURNS FALSE otherwise (read out of the live
-- 42.20.2 jar, LuaManager$GlobalObject.isAdmin) -- there is no admin in a solo session.
-- So an admin-only gate does not merely change who sees the entry in singleplayer, it
-- deletes the entry outright, `-debug` included: the owner's own dev tool, gone. Their
-- fork could write it that way because it IS the multiplayer mod and says so in its own
-- header ("a pure singleplayer session ... the SP original mod covers that path"). This
-- file has to be both, so the gate asks which mode it is in and the two never overlap:
--
--     connected client (RR.MPClient present)  ->  every player       (2026-08-31)
--     solo / co-op host                       ->  isDebugEnabled()   (ours, unchanged)
--
-- The same fork decides who DOES the work: a client asks the server (it has no authority
-- over a derailed loco), while solo calls RR_TrainEntity.rerail directly, exactly as it
-- has since 2026-08-02. Taking their perform() whole would have made the solo entry a
-- no-op -- visible, clickable, and silently doing nothing.
--
-- Everything below about the `-debug` gate is therefore still true of solo, which is the
-- only mode it ever described:
--
-- THE GATE IS THE GAME'S OWN DEBUG MODE (`-debug`), NOT RR.Debug (owner, 2026-08-02).
-- A context-menu entry is even easier to hit by accident than a keypress -- a player who
-- wrecks his loco and then right-clicks it looking for anything at all would find a free
-- undo, and the whole weight of a derailment (the reason a driver watches his speed at a
-- broken end) would evaporate. So it must be invisible in an ordinary game; but making the
-- owner type a console command every session to see his own dev tool is friction for
-- nothing. `isDebugEnabled()` is exactly `Core.debug` (LuaManager:4222), i.e. the `-debug`
-- launch option -- the same test vanilla's own DebugContextMenu uses, and something no
-- player is in by accident. Launched normally, the entry does not exist.
--
-- This does NOT change the standing rule that RR.Debug is untied from `-debug`: that rule
-- is about the KEYS (O teleports the loco, C deletes it, G drives it), which must stay
-- inert for a tester running with the console open. It says nothing about one menu entry
-- that has to be found deliberately. RR.Debug.set(true) does not turn this on and does not
-- need to. The console twin, RR.TrainEntity.forceRerail(), is ungated like every other
-- console helper: it cannot be hit by accident, and it is how a tester reproduces a report.
--
-- FAILS CLOSED, on purpose (the opposite of the RR_MP guard's fail-open rule): if the debug
-- test can't be made at all, there is no entry. A gate whose whole job is to hide something
-- from players must not open itself when it is confused.
--
-- ANCHORING -- TWO PATHS, because neither alone covers a 17-tile body:
--   1. the WORLD-object menu (the square under the cursor) matched against the wreck's own
--      footprint box (RR.Body.hullDistance on the frozen pose, the same measure the E-key
--      boarding reach uses) rather than a radius from the loco's centre, which for a
--      15-tile body puts "arm's length at the cab door" and "two car-lengths off the nose"
--      at the same distance;
--   2. the ANIMAL path -- RR_AnimalMenuFilter calls addForAnimal() as it suppresses the
--      livestock menu on one of ours. The engine fills `clickedAnimals` from the 3x3 around
--      the clicked square (ISWorldObjectContextMenuLogic:584-596), so any of our animals
--      near the cursor answers, with no dependence on the cursor->square projection at all.
--      Which animals those are has changed twice: the hull used to be lined with
--      rr_collider segments every ~2.2 tiles (Collider.useSegments is false since v1.0.2,
--      so there are none), and since Task 3.C it carries an rr_truck at each end -- which
--      restores most of the reach the segments used to give, for free.
--
-- WHY PATH 1 NEEDS A FAT PAD: the click resolves to a GROUND square, but the hull is drawn
-- ~4.5 tiles tall. Click the roof or the long hood and the square under the cursor is several
-- tiles up-screen of the footprint the loco actually occupies -- the standard isometric height
-- offset. A 2-tile pad missed those clicks entirely; the pad is precision we have no use for
-- here (the only thing within tiles of a wreck is the wreck), so it is generous.
--***********************************************************************

print("[Railroader] RR_RerailMenu.lua: loading...")

local RerailMenu = {}

-- tiles of slack around the DRAWN hull for the world-menu path (see the isometric-offset
-- note above; also covers the ballast beside a wreck that sits at an angle).
RerailMenu.CLICK_PAD = 6.0
-- tiles from one of OUR animals (loco body or a collider segment) to the wreck it belongs
-- to, for the animal path. A segment is never more than half a body length off its own
-- loco, so this only has to beat ~9 tiles; the slack costs nothing because the search is
-- over derailed locos only.
RerailMenu.ANIMAL_RADIUS = 30.0

--------------------------------------------------------------------------
-- txt(key, fallback): getText echoes the KEY back when a translation is missing, so
-- every label falls back to readable English instead of printing "IGUI_RR_...".
-- (Same helper as RR_CabMenu -- kept local rather than shared for one string.)
--------------------------------------------------------------------------
local function txt(key, fallback)
    local s = key
    pcall(function() s = getText(key) end)
    if not s or s == "" or s == key then return fallback or key end
    return s
end

--------------------------------------------------------------------------
-- debugMode(): is the GAME in debug mode (`-debug`)? isDebugEnabled() is Core.debug
-- verbatim (LuaManager:4222); getDebug() is the same OR a debug dedicated server, which is
-- not a case we want to open a client-side world edit for. Wrapped because a missing global
-- must read FALSE (fail closed), not throw inside a context-menu build.
--------------------------------------------------------------------------
local function debugMode()
    local on = false
    pcall(function() on = isDebugEnabled() and true or false end)
    return on
end
RerailMenu.debugMode = debugMode   -- exposed for report()

--------------------------------------------------------------------------
-- adminGate(): is THIS client a server admin?
--
-- IT IS NO LONGER THE RE-RAIL GATE (2026-08-31 -- see the header): every player may lift
-- a wreck in multiplayer now. It stays because `report()` prints it, and because the
-- CHAT verbs are still admin-only -- a player wondering why `/rrrerail` refused him needs
-- this answered in the same block as everything else. The decompile trail below is the
-- reason the question is asked by NAME, and that is unchanged.
--
-- IT USED TO BE THE BARE `isAdmin()`, AND THAT IS WHAT ENDED THE MP BETA OF 2026-08-17
-- (defect (A)): the access level was granted, chat confirmed it, and this read FALSE --
-- through a full reconnect. `isAdmin()` compares the client's Role by REFERENCE against
-- the registry's admin Role, and every packet that installs a role installs a freshly
-- parsed copy, so the identity fails while the NAME is perfectly correct. The full
-- decompile trail is in RR_MPRules.isAdmin, which is now the one definition of the
-- question -- shared with the server's own gate so the two can never disagree again.
--
-- Two name sources are offered because either can be the stale one: the local player's
-- role (IsoPlayer.getAccessLevel) and the connection's (the global getAccessLevel).
-- The global has no `GameClient.client` guard of its own and NPEs in a solo session,
-- hence its own pcall; this whole gate is only ever asked on a connected client anyway.
--
-- FAILS CLOSED, like debugMode(): every read is wrapped and a missing global reads false.
--------------------------------------------------------------------------
local function adminLevels()
    local level, level2, flag
    -- THE HANDLE IS TESTED, NOT THE THROW CAUGHT -- and `pcall` is NOT what makes that
    -- unnecessary (found by an admin joining the testbed, 2026-08-18).
    --
    -- This file is run by `Core.ResetLua` from `ConnectToServerState.receiveServerOptions`
    -- (:135), i.e. while CONNECTING -- so at load time `getPlayer()` is nil, and the banner
    -- at the bottom of this file asks `allowed()`, which lands here. Indexing that nil threw
    -- `attempted index: getAccessLevel of non-table: null`.
    --
    -- The pcall DID catch it and the client joined fine. What it cannot do is keep it quiet:
    -- `KahluaThread.tableget` calls `flushErrorMessage()` ITSELF, before it throws (verified
    -- in the live jar with tools/mp_spike/readclass.py -- `calls flushErrorMessage` lands in
    -- `tableget` and in `doStacktraceProper`). So the log got a full stack trace attributed
    -- to `MOD:Railroader` on every single join, and with `-debug` the client popped the error
    -- box for it. **In B42 a pcall makes an error non-fatal, never silent.** Anywhere we
    -- index something that is nil as a matter of course, the guard has to be an `if`.
    local p
    pcall(function() p = getPlayer() end)
    if p then pcall(function() level = tostring(p:getAccessLevel() or "") end) end
    -- ...AND THE PLAIN GLOBAL NEEDS THE SAME `if`, WHICH IT DID NOT UNTIL 2026-09-05.
    -- This line used to carry a comment saying a pcall really was enough for it, because
    -- it is a call and not an index. The reasoning was right about Kahlua and wrong about
    -- the Java underneath: `getAccessLevel` is a bare
    -- `GameClient.connection.getRole().getName()` (LuaManager.java:4422-4424) with NO
    -- `GameClient.client` guard -- unlike `isAdmin()` one screen down, which short-circuits
    -- on exactly that (`:9068-9070`) and is therefore safe anywhere. So with no connection
    -- it throws a Java NPE, and the paragraph above applies word for word: the pcall makes
    -- it non-fatal and CANNOT make it quiet, because LuaJavaInvoker logs the whole trace
    -- before Kahlua ever sees it.
    --
    -- IT WAS SAFE BY ACCIDENT AND SLICE 2 TOOK THE ACCIDENT AWAY. Nothing reached this
    -- function at file scope -- the comment forty lines up says so in as many words -- until
    -- `allowed()` began asking the admin gate (2026-09-04, when the multiplayer branch went
    -- back to admins). The load banner at the bottom of this file asks `allowed()`, so every
    -- client BOOT wrote a Java stack trace attributed to MOD:Railroader into console.txt,
    -- and so did every right-click on a wreck in SOLO, where there is a player but never a
    -- connection. Found in the owner's own console.txt on 2026-09-05, three lines below the
    -- load banner that was supposed to be the file's proof it had loaded cleanly.
    --
    -- `isClient()` is the pre-test because it is the same question `isAdmin()` asks itself,
    -- and it is false in both of the cases above. The pcall stays as the belt for the window
    -- during connection when the flag is up and the connection is not yet there.
    if isClient() then
        pcall(function() level2 = tostring(getAccessLevel() or "") end)
    end
    pcall(function() flag = isAdmin() and true or false end)
    return { level = level, level2 = level2, flag = flag }
end
RerailMenu.adminLevels = adminLevels   -- exposed for report()

local function adminGate()
    local env = adminLevels()
    if RR.MPRules and RR.MPRules.isAdmin then
        return (RR.MPRules.isAdmin(env)) and true or false
    end
    -- shared module missing: the name test inline, so a load failure cannot re-close
    -- the door this function was rewritten to open.
    if env.flag == true then return true end
    return (env.level or ""):lower() == "admin" or (env.level2 or ""):lower() == "admin"
end
RerailMenu.adminGate = adminGate   -- exposed for report()

--------------------------------------------------------------------------
-- mpMode(): is the netcode live on this client? RR_MPClient.lua opens with
-- `if not isClient() then return end`, so the global exists only where there is a
-- server to ask -- the same discriminator every other taken file uses.
--
-- allowed(): the one gate both entry points ask, so the two paths cannot drift.
-- FAILS CLOSED IN SOLO, which is the mode that has something to hide -- anything but a
-- literal `true` from the debug test is a no. It cannot fail closed in multiplayer,
-- because since 2026-08-31 the rule there has no input to be confused by: that is what
-- "open to every player" means.
--------------------------------------------------------------------------
local function mpMode()
    return (RR.MPClient ~= nil) and (RR.MPClient.requestRerail ~= nil)
end
local function allowed()
    -- ONE SHARED DEFINITION, ASKED BY BOTH HALVES. The client decides whether the entry
    -- is DRAWN and the server is the authority; on 2026-08-17 those two disagreed and the
    -- beta evening ended on a wreck nobody could lift, which is why the question has
    -- exactly one implementation and both ends feed it the same shape.
    --
    -- `admin` joined the shape on 2026-09-04, when the multiplayer branch stopped being
    -- open to everybody: the real procedure landed on the server (Task 2.M slice 2), so a
    -- player earns the recovery now and this one-click command went back to being an
    -- administrator's. It is asked of the SAME MPRules.isAdmin the server asks, through
    -- the same adminGate that has always been in this file -- the entry above the tooltip
    -- is what an ordinary player has instead.
    local env = { mp = mpMode(), debug = debugMode(), admin = adminGate() }
    if RR.MPRules and RR.MPRules.mayRerail then
        return (RR.MPRules.mayRerail(env)) and true or false
    end
    -- Shared module missing: the rule inline, in both modes. FAILS CLOSED now, which it
    -- could not while multiplayer was open to everybody -- and the procedure is the thing
    -- a load failure must not be able to take away, not this.
    if env.mp then return env.admin == true end
    return env.debug == true
end

--------------------------------------------------------------------------
-- blocked(): the RR_MP guard, relaxed the way M3/M5 relaxed the four menus and
-- RR_BoardMenu. THE MISSING RELAXATION WAS THE SECOND LOCK ON DEFECT (A), and it is the
-- worse of the two: `RR.MP.blocked()` reads TRUE on a connected client the instant the
-- netcode exists (RR_MP:101, `if RR.MPClient and i.client then return true end`), and both
-- entry points below tested it BEFORE they ever asked about admin -- so the entry could
-- not be drawn in multiplayer for anybody, at any access level, and fixing isAdmin() alone
-- would have changed nothing. The report printed both halves in one line
-- (`ALLOWED=false ... isAdmin=false  mpBlocked=true`) and only the first was read.
--
-- What blocked() is FOR is standing the legacy singleplayer paths down -- the ones that
-- would pose, spawn and destroy without authority. A menu entry that asks the server to
-- do the work is not one of those: RerailMenu.perform routes to RR.MPClient.requestRerail
-- on a client and the server re-validates. Solo and the co-op host read exactly as before,
-- because RR.MPClient is nil there.
--------------------------------------------------------------------------
local function blocked()
    if RR.MPClient then return false end
    return (RR.MP and RR.MP.blocked()) and true or false
end

RerailMenu.mpMode  = mpMode
RerailMenu.allowed = allowed
RerailMenu.blocked = blocked

--------------------------------------------------------------------------
-- rerailLabel(): the entry's text, and BOTH forms carry a marker for the same reason --
-- a one-click lift that reads like an ordinary feature is a screenshot that teaches every
-- player the wrong thing about how a wreck is recovered.
--
-- `[debug]` is honest in solo: the tool only exists because the game was launched with
-- `-debug`. `[admin]` is the multiplayer half, and it is the marker's second fitting
-- (owner, 2026-09-05, from a screenshot of the menu on a server). The suffix was DROPPED
-- there on 2026-08-31 and the reasoning was right at the time -- for those four days the
-- command was open to every player, so calling it an admin's would have been a lie, and
-- calling it `[debug]` a bigger one, since nobody on a server is in debug mode and nobody
-- can get there. Slice 2 gave the recovery to the PROCEDURE and this command back to
-- administrators (2026-09-04), so the debt came back with it: on the same right-click the
-- player now sees `Rerailing: phase 1 of 5 ...` one line above, and an unmarked
-- `Put it back on the rails` under it reads as the easy way to do the same job.
--
-- `[admin]`, NOT `[debug]`: what gates it there is a ROLE, and `-debug` is unreachable on
-- a server. A test pins that the multiplayer label never says "debug" and always names the
-- role, per shipped language.
--
-- AND THE TRANSLATION FILES ONCE HAD THE TWO KEYS BACKWARDS (found 2026-08-31).
-- `IGUI_RR_Rerail` was defined WITH `[debug]` and `IGUI_RR_Rerail_Debug` nowhere at all,
-- so solo fell through to the English hardcode below and a Russian player in solo read
-- English. Both keys exist in both languages now, and the fallbacks below stay because
-- getText echoes the key back when one is missing.
--------------------------------------------------------------------------
local function rerailLabel()
    if mpMode() then return txt("IGUI_RR_Rerail", "Put it back on the rails [admin]") end
    return txt("IGUI_RR_Rerail_Debug", "Put it back on the rails [debug]")
end

--------------------------------------------------------------------------
-- derailedAt(sq): the DERAILED loco whose footprint (+ CLICK_PAD) covers this square,
-- nearest hull first, or nil. Only derailed ones are considered -- a healthy loco has
-- nothing to offer this menu.
--------------------------------------------------------------------------
-- carsWrecked(e): does this record carry a derailed CAR (3.B-2)? Her own state is
-- e.derailed; a train stuck behind a wrecked car is offered the same entry, and
-- perform() lifts whichever half is off (TrainEntity.rerail lifts both).
local function carsWrecked(e)
    return RR.Cars and RR.Cars.wrecked and RR.Cars.wrecked(e) or false
end

-- wreckDistance(e, x, y): tiles from (x, y) to the nearest derailed BODY of this train --
-- her hull if she is off, else the nearest wrecked car's (its sill half-length from its
-- frozen pose). math.huge when nothing of this train is off the rails.
local function wreckDistance(e, x, y)
    local best, bestI = math.huge, nil    -- bestI: the CAR unit that is nearest, nil = her
    -- a CUT (3f) has no locomotive: its `derailed` is about its cars, and every unit is a car
    if e.derailed and not e.isCut then
        local pose = e.derailPose or e.lastPose
        if pose and e.animal then
            local size = 1.0
            pcall(function() size = e.animal:getAnimalSize() end)
            best = RR.Body.hullDistance(pose, size, x, y)
        end
    end
    if e.units and RR.Body.trainGauge then
        local hiR = e.isCut and 0 or (RR.Body.headIndex and RR.Body.headIndex(e) or 1)
        for i = 1, #e.units do
            local u = e.units[i]
            if i ~= hiR and u.wreck then
                local g = RR.Body.trainGauge(e, i, 0.7)
                local _, uu, ww = RR.Body.containsBox(u.wreck, g.hh, g.wh, x, y)
                local du, dw = math.abs(uu) - g.hh, math.abs(ww) - g.wh
                if du < 0 then du = 0 end
                if dw < 0 then dw = 0 end
                local d = math.sqrt(du * du + dw * dw)
                if d < best then best, bestI = d, i end
            end
        end
    end
    return best, bestI
end

-- workTarget(e, x, y): WHICH derailed unit the Task 2.M entry is about (3f-3, owner
-- 2026-09-19): the nearest one to the click -- her, or a car of her train or of a standing cut,
-- handed over as RR_RerailActions' car target. With no car nearer than her, it is her record,
-- exactly as before.
local function workTarget(e, x, y)
    local W = RR.RerailWork
    local _, i = wreckDistance(e, x, y)
    if i and W and W.carTarget then return W.carTarget(e, i) or e end
    return e
end
RerailMenu.workTarget = workTarget

local _intactRecs = {}
-- intactDistance(x, y) -> tiles from (x, y) to the nearest unit that is ON THE RAILS, of any
-- record (run 4 #14). The click resolves to a ground square, and workTarget hands the entry to
-- the nearest DERAILED unit within CLICK_PAD -- so a right-click on a whole green car standing
-- beside a lying one offered the re-railing of the neighbour, with nothing to say which car was
-- meant. The entry is not offered when a unit on the rails is nearer the click than any wreck.
function RerailMenu.intactDistance(x, y)
    local B = RR.Body
    if not (B and B.records and B.trainPose and B.trainGauge and B.hullDistanceBox) then return math.huge end
    local best = math.huge
    for _, r in ipairs(B.records(_intactRecs)) do
        local n = B.trainUnits(r)
        local hi = (not r.isCut) and B.headIndex(r) or nil
        for i = 1, n do
            local u = r.units and r.units[i]
            local off
            if i == hi then off = r.derailed == true else off = (u ~= nil and u.wreck ~= nil) end
            if not off then
                local p, g = B.trainPose(r, i), B.trainGauge(r, i, 0.7)
                if p and g then
                    local d = B.hullDistanceBox(p, g.hh, g.wh, x, y)
                    if d < best then best = d end
                end
            end
        end
    end
    return best
end
-- unitLabel(t, label) -> "Car 2 (KL 4108): <label>" / "Locomotive: <label>" (run 4 #14): the entry
-- names the unit it works on, by the same number and marking "Inspect" uses.
function RerailMenu.unitLabel(t, label)
    local W = RR.RerailWork
    if not (W and W.txt) then return label end
    if t and t.isCarTarget then
        local r, i, u = t.rec, t.unit, t.u
        local n = (RR.Cars and RR.Cars.carNumber and r and i and RR.Cars.carNumber(r, i)) or ((i or 2) - 1)
        local mark = u and RR.Consist and RR.Consist.markingOf and RR.Consist.markingOf(u.kind, u.id, u)
        if mark then return W.txt("IGUI_RR_Rerail_UnitCarNum", n, mark, label) end
        return W.txt("IGUI_RR_Rerail_CarMenu", n, label)
    end
    return W.txt("IGUI_RR_Rerail_UnitLoco", label)
end
RerailMenu.SKIP_INTACT = true      -- live: false = the 3f-3 rule (the nearest wreck, whatever was clicked)
RerailMenu.skippedIntact = 0
-- workTargetAt(e, x, y) -> the target, or nil when a unit on the rails is nearer the click
function RerailMenu.workTargetAt(e, x, y)
    local t = workTarget(e, x, y)
    if RerailMenu.SKIP_INTACT then
        local dW = wreckDistance(e, x, y)
        if RerailMenu.intactDistance(x, y) < dW then
            RerailMenu.skippedIntact = RerailMenu.skippedIntact + 1
            return nil
        end
    end
    return t
end

-- every record with bodies: trains AND standing cuts (3f -- a cut lies off the rails with no
-- locomotive to click)
-- A connected client's copy of a server's cut is one of them again since step 4f (F5): it was kept
-- out in 4d because the server knew no `rerail` for a cut. It does now (`rerail` {cut = id}, the
-- admin lift), and the Task 2.M procedure on its car is committed by the car's own id.
local _recs = {}
local function records()
    if RR.Body and RR.Body.records then return RR.Body.records(_recs) end
    return (RR.TrainEntity and RR.TrainEntity.active) or {}
end

-- derailedNear(x, y): the derailed record whose wreck is nearest (x, y) within CLICK_PAD
local function derailedNear(x, y)
    local TE = RR.TrainEntity
    if not (x and TE and TE.active and RR.Body) then return nil end
    local best, bestD
    for _, e in ipairs(records()) do
        if e.derailed or carsWrecked(e) then
            local d = wreckDistance(e, x, y)
            if d <= RerailMenu.CLICK_PAD and ((not bestD) or d < bestD) then
                best, bestD = e, d
            end
        end
    end
    return best
end
local function derailedAt(sq)
    if not sq then return nil end
    return derailedNear(sq:getX() + 0.5, sq:getY() + 0.5)
end

--------------------------------------------------------------------------
-- nearestDerailed(x, y, radius): the derailed loco whose WRECK CENTRE is nearest (x,y)
-- within `radius`, or nil. The centre is the right measure here -- the caller already
-- knows it is touching this loco (it clicked one of its own animals), it just has to say
-- WHICH loco that was.
--------------------------------------------------------------------------
local function nearestDerailed(x, y, radius)
    local TE = RR.TrainEntity
    if not (TE and TE.active) then return nil end
    local best, bestD
    for _, e in ipairs(records()) do
        if e.derailed or carsWrecked(e) then
            local d = wreckDistance(e, x, y)
            if d <= radius and ((not bestD) or d < bestD) then best, bestD = e, d end
        end
    end
    return best
end

--------------------------------------------------------------------------
-- perform(e): do it. No walk-to and no timed action on purpose -- a timed action would be
-- pretending this is a mechanic, and the point of the tool is to get straight back to
-- whatever was being tested. The result is spoken in the player's channel (green halo)
-- and in the log, since the loco often lifts back onto rails that are off screen.
--
-- ON A CONNECTED CLIENT IT IS A REQUEST, NOT AN ACT. A client has no authority over a
-- derailed loco's state, so it asks and the server answers through the normal snapshot
-- (which is also where the halo comes from -- there is no local `ok` to report, and
-- inventing an optimistic one would show "Back on the rails" for a command the server
-- rejected). Solo keeps the direct call: there is nobody to ask.
--------------------------------------------------------------------------
function RerailMenu.perform(e)
    if mpMode() then return RR.MPClient.requestRerail(e) end
    local ok
    if e.isCut then
        -- a cut (3f): its cars, and nothing of hers is needed
        ok = (RR.Cuts and RR.Cuts.rerail and RR.Cuts.rerail(e) or 0) > 0
    elseif not (RR.TrainEntity and RR.TrainEntity.rerail) then
        return
    elseif e.derailed then
        ok = RR.TrainEntity.rerail(e)          -- lifts her AND her cars
    else
        ok = (RR.Cars and RR.Cars.rerail and RR.Cars.rerail(e) or 0) > 0   -- only the cars were off
    end
    local p = getPlayer()
    if p then
        pcall(function()
            if ok then
                HaloTextHelper.addGoodText(p, txt("IGUI_RR_Rerailed", "Back on the rails"))
            else
                HaloTextHelper.addBadText(p, txt("IGUI_RR_RerailFailed", "It won't go back on"))
            end
        end)
    end
end

-- The two option shapes. ISContextMenu passes the option's `param1` first, so the world
-- menu (param1 = worldobjects) and the animal menu (param1 = the record) need different
-- entry points into the same call.
function RerailMenu.onRerail(worldobjects, e) RerailMenu.perform(e) end
function RerailMenu.onRerailTarget(e)         RerailMenu.perform(e) end

--------------------------------------------------------------------------
-- offered(context, label): is this entry already on the menu? BOTH paths can fire for one
-- right-click -- the animal path runs first (inside createMenuEntries, which triggers
-- OnClickedAnimalForContext) and the world path second (OnFillWorldObjectContextMenu, at
-- the end of createMenu) -- and the animal one is called once PER clicked animal, i.e. once
-- per collider segment in the 3x3. Without this the wreck would sprout four identical
-- entries, which reads as broken rather than as thorough.
--------------------------------------------------------------------------
local function offered(context, label)
    for i = 1, (context.numOptions or 1) - 1 do
        local o = context.options and context.options[i]
        if o and o.name == label then return true end
    end
    return false
end

--========================================================================
-- TASK 2.M -- THE REAL MECHANIC: "Put her back on the rails", worked with frogs, a
-- jack and her own power over about three and a half hours of game time.
--
-- IT IS A SECOND ENTRY BESIDE THE BACK DOOR, AND SINCE SLICE 2 IT IS THE ONLY ONE MOST
-- PLAYERS SEE. The back door above is `-debug` in solo and, since 2026-09-04, an ADMIN in
-- multiplayer -- it went back to being an administrator's recovery tool on the day this
-- procedure began running on the server, which is what the stopgap's own comment promised
-- and what the suite's alarm clock was watching for. The procedure is what an ordinary
-- player has, in every mode: singleplayer, the co-op host and a connected client alike.
--
-- THE ENTRY IS ALWAYS OFFERED ON A WRECK AND SAYS WHY IT CANNOT RUN (acceptance item 1:
-- "a derailed locomotive with no kit offers the entry and SAYS what is missing, rather
-- than hiding it"). Hiding it would leave a player with a dead locomotive and no way to
-- discover that a mechanic exists at all -- the failure mode this project spent a whole
-- evening on in defect (R).
--
-- THE TOOLTIP IS THE PROCESS MAP. There is no room for a bespoke panel and none is
-- wanted: five stages, done / current / pending, the last one marked as the last, what
-- the current stage still needs, the estimate and the odds. It is built from the pure
-- Rerail.outline, so the menu cannot describe a procedure different from the one that
-- will actually run.
--========================================================================

-- workable(): is the PROCEDURE available in this session? Since slice 2 (2026-09-04) the
-- answer is YES EVERYWHERE -- singleplayer, the co-op host and a connected client -- and
-- the reason it can be is that the job now lives on the locomotive on the SERVER, rides
-- the snapshot and is committed a pass at a time to a server that re-checks the kit and
-- rolls the dice. There is authority behind the entry, so the entry is drawn.
local function workable()
    if not RR.RerailWork then return false end          -- the adapter failed to load
    -- ONE DEFINITION, and it lives in the adapter beside `begin` -- there are three doors
    -- to this procedure now (this menu, the animal path and the cab radial) and they have
    -- to agree about which processes may open it.
    return RR.RerailWork.workable() == true
end
RerailMenu.workable = workable

-- tip(): a fresh tooltip through whichever of the two vanilla factories exists, the
-- same defensive shape RR_DieselFluidBridge.greyOut uses.
local function tip()
    local t
    if ISWorldObjectContextMenu and ISWorldObjectContextMenu.addToolTip then
        pcall(function() t = ISWorldObjectContextMenu.addToolTip() end)
    end
    if not t and ISInventoryPaneContextMenu and ISInventoryPaneContextMenu.addToolTip then
        pcall(function() t = ISInventoryPaneContextMenu.addToolTip() end)
    end
    return t
end

--------------------------------------------------------------------------
-- workLabel(job, pro): "Rerailing: phase 3 of 5 - Skidding the truck to the track".
--
-- ONE SHAPE FOR EVERY STATE, AND IT ALWAYS BEGINS WITH THE SAME WORD (owner,
-- 2026-09-03, from the first screenshot). It used to read "Put her back on the rails"
-- before any work and then "Carry on: 3/5 . Skidding . pass 5 of 8" afterwards -- so the
-- entry renamed itself every thirty-seven seconds, and a player coming back to a
-- half-finished job right-clicks looking for "rerailing" and finds a sentence about
-- skidding a truck. A MENU ENTRY IS A NAME, and a name that moves is not one.
--
-- The phase stays in the label rather than being dropped, because it is the one thing he
-- cannot see without opening the tooltip -- but it comes AFTER the fixed word, never in
-- front of it.
--------------------------------------------------------------------------
local function workLabel(job, pro)
    return RR.RerailWork.menuText(job, pro)
end

--------------------------------------------------------------------------
-- describe(chr, e) -> description, refusalKey: the tooltip body.
--
-- Reads the WORLD -- the tools actually on the character and the job actually on the
-- locomotive -- and never our own bookkeeping. That is the ParkedWall.report / hitReport
-- lesson: when the bug class is "our record and the world disagree", an instrument built
-- on the record cannot find it.
--------------------------------------------------------------------------
local function describe(chr, e)
    local Rerail, W = RR.Rerail, RR.RerailWork
    if not (Rerail and W) then return nil end
    local why, job, have, pro = W.refusal(chr, e)
    local L = {}
    local function line(s) L[#L + 1] = s end

    -- NO HEADER LINE HERE. The tooltip's own setName() draws it immediately above this
    -- text, so writing it again put "Putting her back on the rails" on screen TWICE
    -- (owner, 2026-09-03, from the first screenshot).

    -- The five stages, in order, with the last one named as the last. This is the
    -- "see the whole thing rather than be lost inside it" surface.
    for _, row in ipairs(Rerail.outline(job, pro)) do
        local mark, rgb
        if row.state == "done" then mark, rgb = "[v]", "<RGB:0.55,0.85,0.55>"
        elseif row.state == "current" then mark, rgb = "[>]", "<RGB:1,1,1>"
        else mark, rgb = "[ ]", "<RGB:0.6,0.6,0.6>" end
        local s = rgb .. mark .. " " .. row.stage .. "/" .. #Rerail.STAGES
                  .. "  " .. W.txt(row.labelKey)
        if row.state == "current" then
            s = s .. "  (" .. (row.pass + 1) .. "/" .. row.passes .. ")"
        end
        if row.final then s = s .. "  -- " .. W.txt("IGUI_RR_Rerail_Tip_Last") end
        line(s)
    end
    line(" ")

    -- A CAR'S LAST PHASE IS A LOCOMOTIVE'S (3f-3, owner 2026-09-19: "it will not be obvious
    -- that the car has to be coupled to a train to finish"). Said HERE, on the tooltip the
    -- player reads before he commits four phases of work, and not only by the refusal he would
    -- otherwise meet at the end of them. With the live fact under it: is one coupled yet.
    if e and e.isCarTarget then
        line("<RGB:1,0.85,0.4>" .. W.txt("IGUI_RR_Rerail_Tip_CarPull"))
        line("<RGB:1,0.85,0.4>" .. W.txt("IGUI_RR_Rerail_Tip_CarPull2"))
        local loco = W.locoOf and W.locoOf(e) or nil
        if loco then
            line("<RGB:0.55,0.85,0.55>" .. W.txt("IGUI_RR_Rerail_Tip_CarLocoYes"))
        else
            line("<RGB:0.6,0.6,0.6>" .. W.txt("IGUI_RR_Rerail_Tip_CarLocoNo"))
        end
        line(" ")
    end

    -- THE KIT, WHOLE, WITH ICONS -- owner, 2026-09-03: "show the player straight away
    -- which items rerailing needs, and mark which he already has".
    --
    -- IT IS THE WHOLE LIST AND NOT JUST THIS STAGE'S, deliberately. The kit is ~131 units
    -- and two frogs alone cannot be carried together, so recovery is an expedition that
    -- has to be PLANNED before it is started; a list that only ever names the next
    -- missing thing sends the player back to town five times. What the current stage
    -- needs is marked instead of filtered, so "what stops me now" and "what must I still
    -- find" are both answered by one list.
    --
    -- ICONS WORK IN A CONTEXT-MENU TOOLTIP, and the chain is worth writing down because
    -- it is not obvious: ISToolTip renders its description through an ISRichTextPanel
    -- (ISToolTip.lua:191-192), which handles `<IMAGE:name,w,h>` by calling the Lua global
    -- getTexture (ISRichTextPanel.lua:146-157), which is Texture.getSharedTexture -- the
    -- SAME lookup InventoryItem uses for its own icon, `Item_ .. scriptItem:getIcon()`
    -- (InventoryItem.java:1847, :2362). So this resolves pack-atlas icons, i.e. vanilla's
    -- items as well as our three loose PNGs, and no icon has to be copied or re-drawn.
    --
    -- THE TEXTURE IS PROBED BEFORE THE TAG IS EMITTED. getTexture returns nil for a name
    -- it cannot find, and ISRichTextPanel stores that nil and draws it later -- inside
    -- vanilla UI code, on a frame we do not control. A missing icon must cost this row
    -- its picture and nothing else.
    do
        local kit = Rerail.kitOrder()
        if #kit > 0 then
            line("<RGB:1,1,1>" .. W.txt("IGUI_RR_Rerail_Tip_Kit"))
            for _, id in ipairs(kit) do
                local t = Rerail.TOOLS[id]
                local n, need = have[id] or 0, t.qty
                local enough = n >= need
                -- Is THIS stage waiting on it? That is the difference between "go and
                -- find this now" and "you will want this later".
                local nowNeeded = false
                for _, sIdx in ipairs(Rerail.neededBy(id)) do
                    if sIdx == job.stage then nowNeeded = true; break end
                end
                local rgb
                if enough then rgb = "<RGB:0.55,0.85,0.55>"
                elseif nowNeeded then rgb = "<RGB:1,0.4,0.4>"      -- blocking him right now
                else rgb = "<RGB:0.95,0.8,0.5>" end                -- short, but not yet
                local row = rgb .. (nowNeeded and " > " or "   ")
                            .. (enough and "[v] " or "[ ] ")
                local img = W.iconTag(id)
                if img then row = row .. img .. " " end
                row = row .. W.itemName(id) .. "   " .. n .. "/" .. need
                line(row)
            end
            line(" ")
        end
    end

    -- The estimate, and the "if it goes first time" is carried in the string itself:
    -- a failure adds an hour and the number must not quietly promise otherwise.
    local mins = Rerail.etaMinutes(job, W.strength(chr), pro)
    if Rerail.started(job) then
        line("<RGB:0.8,0.8,0.8>" .. W.txt("IGUI_RR_Rerail_Tip_Eta", W.minutesText(mins)))
    else
        line("<RGB:0.8,0.8,0.8>" .. W.txt("IGUI_RR_Rerail_Tip_Fresh", W.minutesText(mins)))
    end
    -- ...INCLUDING THE SPOTTER, or the tooltip would quote odds the roll does not use.
    -- `helped` is answered from what this client can see (another player at the hull, not
    -- aboard), which is the same test the server makes -- which is exactly why it is not on
    -- the wire: nothing has to travel for the two to agree.
    local pct = math.floor(
        Rerail.chance(W.kit(have), W.strength(chr), pro, W.spotter(chr, e)) * 100 + 0.5)
    line("<RGB:0.8,0.8,0.8>" .. W.txt("IGUI_RR_Rerail_Tip_Chance", pct))
    if (job.fails or 0) > 0 then
        line("<RGB:1,0.7,0.5>" .. W.txt("IGUI_RR_Rerail_Tip_Fails", job.fails))
    end

    -- The refusal LAST and in red, so the map above stays readable even while the
    -- answer is no.
    if why then
        line(" ")
        line("<RGB:1,0.4,0.4>" .. W.txt(why))
    end
    return table.concat(L, " <LINE> "), why
end
RerailMenu.describe = describe

-- The two option shapes, exactly as the back door has: ISContextMenu passes the
-- option's param1 first, so the world menu (param1 = worldobjects) and the animal menu
-- (param1 = the record) need different entry points into one call.
function RerailMenu.onWork(worldobjects, e)
    if RR.RerailWork then RR.RerailWork.begin(getPlayer(), e) end
end
function RerailMenu.onWorkTarget(e)
    if RR.RerailWork then RR.RerailWork.begin(getPlayer(), e) end
end

--------------------------------------------------------------------------
-- addWorkEntry(context, e, param, fn, test): the ONE builder both anchors call, so the
-- world path and the animal path cannot offer differently worded entries for the same
-- wreck. Returns true when it declared something, which is what the controller TEST
-- pass needs to know.
--------------------------------------------------------------------------
local function addWorkEntry(context, e, param, fn, test)
    if not workable() then return false end
    -- not from her WALKWAY (Task 3.H W6, owner 2026-11-02): re-railing is ground work. ABSENT, as (AQ)
    -- leaves it out of the seat; the debug lift below is a dev tool and is not touched.
    local LWC = RR.LocoWalkClient
    if LWC and LWC.refuses and LWC.refuses("rerail") then return false end
    local chr = getPlayer()
    if not chr then return false end
    local W = RR.RerailWork
    local why, job, _, pro = W.refusal(chr, e)
    local label = RerailMenu.unitLabel(e, workLabel(job, pro))     -- run 4 #14: which unit
    if offered(context, label) then return true end
    -- CONTROLLER: the pad's interact button only opens a menu when a handler declares
    -- an entry during the TEST pass (ISWorldObjectContextMenu:122 + :216).
    if test then return true end
    local opt = context:addOption(label, param, fn, e)
    -- The entry's own picture -- the track jack's, from the item (owner, 2026-09-04).
    -- `iconTexture` is vanilla's field and it is drawn scaled-to-aspect at the option's
    -- height (ISContextMenu:1058-1061), so a 32x32 item icon needs no second size. One
    -- lookup with the tooltip's, so the entry and the shopping list cannot end up showing
    -- different pictures of the same jack.
    pcall(function() opt.iconTexture = W.menuIcon() end)
    local desc = describe(chr, e)
    local t = tip()
    if t then
        pcall(function()
            t:setName(W.txt(e and e.isCarTarget and "IGUI_RR_Rerail_Tip_HeaderCar" or "IGUI_RR_Rerail_Tip_Header"))
        end)
        t.description = desc
        opt.toolTip = t
    end
    -- GREYED, NOT ABSENT, and the tooltip already says why. `notAvailable` is vanilla's
    -- own way of saying "this exists and you cannot do it yet", which is exactly the
    -- state a player standing at a wreck with no jack is in.
    if why then opt.notAvailable = true end
    return true
end
RerailMenu.addWorkEntry = addWorkEntry

--------------------------------------------------------------------------
-- addForAnimal(playerNum, context, animal, test): the ANIMAL path, called from
-- RR_AnimalMenuFilter at the exact point where it drops the vanilla livestock menu for one
-- of ours. `animal` is an rr_loco body or (far more often, since they line the whole hull)
-- an rr_collider segment; either way the wreck it belongs to is the nearest derailed loco.
-- Never adds anything twice: the world path runs on a different event, and a context menu
-- that offered "put it back on the rails" twice would just look broken -- so it checks.
--------------------------------------------------------------------------
function RerailMenu.addForAnimal(playerNum, context, animal, test)
    if not (animal and context) then return end
    local x, y
    pcall(function() x, y = animal:getX(), animal:getY() end)
    if not x then return end
    local e = nearestDerailed(x, y, RerailMenu.ANIMAL_RADIUS)
    if not e then return end

    -- TASK 2.M FIRST, because it is the mechanic and the entry below it is a back door.
    -- It has its own gate (`workable`) and its own dedupe, and it is offered even when it
    -- cannot run -- greyed, with the reason in the tooltip.
    -- ...and the Task 2.M procedure is HER job; a cut's car has only the debug lift (3f)
    local t = RerailMenu.workTargetAt(e, x, y)      -- her, or the nearest derailed car (3f-3); nil: a whole unit is nearer (#14)
    local declared = t ~= nil and addWorkEntry(context, t, t, RerailMenu.onWorkTarget, test)

    if blocked() or not allowed() then           -- solo: no `-debug`  ·  MP: the stopgap
        if declared and test then return ISWorldObjectContextMenu.setTest() end
        return
    end
    if test then return ISWorldObjectContextMenu.setTest() end   -- controller (see OnFill)
    local label = rerailLabel()
    if offered(context, label) then return end
    context:addOption(label, e, RerailMenu.onRerailTarget)
end

--------------------------------------------------------------------------
-- OnFillWorldObjectContextMenu: (playerNum, context, worldobjects, test)
--------------------------------------------------------------------------
-- UNDER A 3D RENDERER (Task 3.G, 2026-10-30; owner's rule) the clicked square lies at the hit's
-- level and is usually missing, so the wreck is looked for by the PLAYER: CLICK_PAD from where he
-- stands (the same pad), and WHICH unit (and the run 4 #14 "a unit on the rails is nearer" test) is
-- measured from the FOCUS -- the 3D pick point, or FOCUS_REACH along the crosshair -- so standing at
-- a green car beside a lying one, the one you look at decides. RerailMenu.src counts the source.
RerailMenu.src = RerailMenu.src or {}
function RerailMenu.OnFill(playerNum, context, worldobjects, test)
    local V = RR.View
    local pl = getSpecificPlayer and getSpecificPlayer(playerNum)
    local fx, fy, how = nil, nil, "screen"
    if V and V.focus and pl then fx, fy, how = V.focus(pl) end
    if how == "none" then return end      -- the mouse looks (3D crosshair): no menu of ours
    if fx then
        local e3 = derailedNear(pl:getX(), pl:getY())
        if not e3 then return end
        if not test and V.countSource then V.countSource(RerailMenu.src, how) end
        return RerailMenu.fillFor(e3, fx, fy, context, worldobjects, test)
    end
    -- THE TWO GATES ARE ASKED SEPARATELY NOW, and the order matters: the 2.M procedure is
    -- a real mechanic with its own availability rule (singleplayer and the co-op host for
    -- this slice), while the entry below it is the back door with the `-debug` / MP-stopgap
    -- rule. Testing `blocked()` at the top -- as this function used to -- would have hidden
    -- the mechanic behind the back door's gate, i.e. behind a launch option.
    local sq
    for _, o in ipairs(worldobjects) do
        local s = o:getSquare()
        if s then sq = s; break end
    end
    if not sq then return end

    local e = derailedAt(sq)
    if not e then return end
    if not test and V and V.countSource then V.countSource(RerailMenu.src, "screen") end
    return RerailMenu.fillFor(e, sq:getX() + 0.5, sq:getY() + 0.5, context, worldobjects, test)
end

-- fillFor(e, x, y, ...): the entries for wreck `e`, the target chosen nearest (x, y)
function RerailMenu.fillFor(e, x, y, context, worldobjects, test)
    local t = RerailMenu.workTargetAt(e, x, y)   -- (3f-3); nil = a whole unit is nearer (#14)
    local declared = t ~= nil and addWorkEntry(context, t, worldobjects, RerailMenu.onWork, test)

    if blocked() then                              -- stood down (RR_MP; relaxed for netcode)
        if declared and test then return ISWorldObjectContextMenu.setTest() end
        return
    end
    if not allowed() then                          -- solo: no `-debug`  ·  MP: the stopgap
        if declared and test then return ISWorldObjectContextMenu.setTest() end
        return
    end

    -- CONTROLLER: the pad's interact button only opens a menu when a handler declares an
    -- entry in the TEST pass (ISWorldObjectContextMenu:122 + :216). A tester on a pad has
    -- the same right to the dev back door as one on a keyboard.
    if test then return ISWorldObjectContextMenu.setTest() end

    local label = rerailLabel()
    if offered(context, label) then return end   -- the animal path already added it
    context:addOption(label, worldobjects, RerailMenu.onRerail, e)
end

Events.OnFillWorldObjectContextMenu.Add(RerailMenu.OnFill)
if RR.View and RR.View.addMenuProbe then RR.View.addMenuProbe("rerail", function(...) return RerailMenu.OnFill(...) end) end

--------------------------------------------------------------------------
-- report(): why is the entry not there? Answers the whole gate chain in one console line
-- each -- which gate is even in force, both flags, the MP guard, how many locos are
-- active, which of them are derailed and how far the PLAYER is from each wreck's hull
-- (the same measure the world path uses on the clicked square, so a number well over
-- CLICK_PAD tells you the click simply landed too far away).
--
-- It prints BOTH gates whichever mode it is in, deliberately: the failure this has to
-- diagnose is asking the wrong one. An admin wondering why the entry is missing needs to
-- see `mode=solo` sitting next to his `isAdmin=true`, not just a bare "hidden".
--   RR.RerailMenu.report()
--------------------------------------------------------------------------
function RerailMenu.report()
    local TE = RR.TrainEntity
    local env = adminLevels()
    print(string.format("[Railroader] rerail menu: mode=%s  ALLOWED=%s  "
        .. "(gameDebug(-debug)=%s  admin=%s -- admin decides the CHAT verbs only, not this"
        .. " entry, since 2026-08-31)  guard=%s  active=%d",
        mpMode() and "connected client (open to every player)" or "solo (-debug gate)",
        tostring(allowed()),
        tostring(debugMode()), tostring(adminGate()),
        blocked() and "BLOCKED" or "open",
        (TE and TE.active and #TE.active) or -1))
    -- The admin gate broke down into three separate reads on 2026-08-17 and only the
    -- combined verdict was printed, so the line said "isAdmin=false" over an access level
    -- that was correctly granted. Print the sources, and print the raw RR_MP verdict
    -- beside the relaxed one -- "mpBlocked=true" was true AND irrelevant, which is the
    -- worst thing a diagnostic line can be.
    print(string.format("  admin sources: player:getAccessLevel()=%s  getAccessLevel()=%s  "
        .. "engine isAdmin()=%s   (the NAME decides; the engine flag only ever says yes -- "
        .. "see RR_MPRules.isAdmin)",
        tostring(env.level), tostring(env.level2), tostring(env.flag)))
    print(string.format("  guard: RR.MP.blocked()=%s, relaxed to %s because RR.MPClient is %s",
        tostring(RR.MP and RR.MP.blocked()), blocked() and "BLOCKED" or "open",
        RR.MPClient and "present (netcode runs -- the server does the work)" or "absent (solo/host)"))
    -- THE CLOCK, because the length of this job is now a function of the mode and Task
    -- 2.Q's acceptance asks for the estimate, the tooltip and this line to agree with a
    -- STOPWATCH. They are all derived from Rerail.passMinutes -- which is exactly the
    -- kind of "derived, so it follows" claim this project has watched be silently false
    -- (the pace guard in defect (R)), so it is printed in both units and measured rather
    -- than assumed. A real-minutes figure that disagrees with a stopwatch on a server
    -- means the client and the server are on different clocks and every pass is at risk
    -- of being refused.
    do
        local Rr = RR.Rerail
        if Rr then
            local mpd = 90
            pcall(function() mpd = getGameTime():getMinutesPerDay() or 90 end)
            if not (mpd and mpd > 0) then mpd = 90 end
            local pass  = Rr.passMinutes(3, 0)          -- the skid: the longest phase
            local total = Rr.totalMinutes(0, false)
            -- %.0f, never %d: `total` is a product of game minutes and a factor, i.e. a FLOAT,
            -- and Kahlua's string.format throws on %d for one (owner, 2026-09-16: RR.Report.all()
            -- printed a stack trace out of this line -- the one command a bug reporter is told to
            -- paste, dying in the section that names the re-rail gate).
            print(string.format("  clock: world=%s  MP_TIME_FAC=%s -> factor %.2f  |  "
                .. "one skid pass %.1f game min = %.1f real s  |  whole job %.0f game min = "
                .. "%.1f real min (Strength 0, clean, minutesPerDay=%.0f)",
                Rr.world and "MULTIPLAYER (cannot fast-forward)" or "singleplayer (x40 available)",
                tostring(Rr.C and Rr.C.MP_TIME_FAC), Rr.timeFactor(),
                pass, pass * mpd * 60 / 1440,
                total, total * mpd / 1440, mpd))   -- eight specs, eight values: the line shipped
                                                    -- one short and threw "missing argument #9"
        end
    end
    if not (TE and TE.active) then return end
    local p = getPlayer()
    for i, e in ipairs(TE.active) do
        local pose = e.derailPose or e.lastPose
        local d = -1
        if p and pose and RR.Body and e.animal then
            local size = 1.0
            pcall(function() size = e.animal:getAnimalSize() end)
            d = RR.Body.hullDistance(pose, size, p:getX(), p:getY())
        end
        print(string.format("  [%d] derailed=%s at (%.1f,%.1f) -- player %.1f tiles from the hull "
              .. "(world-menu pad %.1f, animal radius %.1f)",
              i, tostring(e.derailed and true or false),
              (pose and pose.x) or 0, (pose and pose.y) or 0, d,
              RerailMenu.CLICK_PAD, RerailMenu.ANIMAL_RADIUS))
    end
    if RR.View and RR.View.sourceLine then
        print("  world menu " .. RR.View.sourceLine(RerailMenu.src)
              .. "  (3D: CLICK_PAD from the player, the unit from the focus)")
    end
end

RR = RR or {}
RR.RerailMenu = RerailMenu
-- The banner can name the real mode: files load alphabetically, so RR_MPClient is
-- already in place by the time this one runs on a connected client.
-- AND THE BANNER MUST NOT ANSWER WHAT IT CANNOT KNOW YET. On a connected client this file
-- runs during ConnectToServerState, before there is a player -- so the admin half of
-- `allowed()` is unknowable here and printing it as a verdict would be a measurement taken
-- at the one moment it cannot be right. The real gate is re-asked when the menu is built;
-- what the banner can honestly report at load is the SOLO gate, and that the other one is
-- pending. `RR.RerailMenu.report()` answers it for real, once you are in the world.
--
-- WHAT CHANGED ON 2026-08-31 AND CHANGED BACK ON 2026-09-04. For those four days the
-- multiplayer verdict did not depend on the player at all (every player could lift a
-- wreck), so it WAS knowable here and the banner said it outright. Task 2.M slice 2 put
-- the real procedure on the server, a player earns the recovery by working for it, and the
-- one-click command went back to being an administrator's -- so the multiplayer verdict
-- depends on his ROLE again and the deferral above is the honest answer once more.
--
-- AND THE PARAGRAPH ABOVE STOPPED BEING TRUE WITH IT, WHICH COST A JAVA NPE IN EVERY
-- PLAYER'S console.txt (found 2026-09-05, in the owner's). It ended "nothing at file scope
-- reaches adminLevels() any more" -- and slice 2 made `allowed()` ask the admin gate, which
-- lands there, and this banner asks `allowed()`. `adminLevels` now guards the unguarded
-- global itself, so file scope is safe again whatever a later edit does here; this branch
-- no longer asks it at all, which is the belt to that.
local bannerState
if mpMode() then
    bannerState = "the admin's (connected client; the PROCEDURE is what a player works)"
else
    bannerState = (allowed() and "LIVE" or "hidden") .. " (solo: -debug gate)"
end
print("[Railroader] RR_RerailMenu.lua: loaded OK -- re-rail entry is " .. bannerState
      .. "; console: RR.TrainEntity.forceRerail() / RR.RerailMenu.report().")
return RerailMenu
