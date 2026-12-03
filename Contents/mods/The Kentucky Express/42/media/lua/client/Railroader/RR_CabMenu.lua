--***********************************************************************
-- Railroader / RR_CabMenu  -- the cab's radial menu on the vehicle-radial key (V)
--
-- The driving controls are keys (they are held rituals -- crank, brake, horn), but
-- the things you do ONCE while parked belong where a driver already looks for them:
-- the radial menu a car opens on V. Same widget, same textures, same open/close
-- sound -- getPlayerRadialMenu(playerNum) is public and vanilla's own vehicle menu is
-- built from nothing but addSlice (ISVehicleMenu.showRadialMenu).
--
-- WHY WE HAVE TO TAKE THE KEY (and why this also fixes a bug):
-- V is bound TWICE in vanilla (shared/keyBinding.lua) -- "VehicleRadialMenu" and
-- "AnimalRadialMenu" are both KEY_V -- and ISUIHandler.onKeyStartPressed walks both.
-- We are not a vehicle (getVehicle() is nil for an IsoAnimal loco), so the press fell
-- through to the ANIMAL branch, which picks getUseableAnimal() -- and within two tiles
-- of the cab that is our rr_loco or one of its rr_collider segments. Result, before
-- this file: pressing V at the locomotive opened the livestock radial on it -- "Animal
-- Info", "Pet", and with a weapon in hand "Kill Animal". RR_AnimalMenuFilter only
-- wraps AnimalContextMenu.doMenu (the right-click path); the radial goes nowhere near
-- it. So we intercept the key for BOTH bindings: in the cab it opens our menu, and
-- anywhere our own animals are the useable one it opens nothing at all.
--
-- Reassigning ISUIHandler.onKeyStartPressed would NOT work: Events.*.Add captured the
-- function BY VALUE at OnGameStart, so the event keeps calling the original. We
-- remove the vanilla handlers and register guarded wrappers instead -- the same
-- proven trick RR_Ride uses for the "walk here" key. Patched on OnGameStart, which
-- runs after vanilla's own registration.
--
-- We deliberately do NOT put engine start/stop in here: those are HOLD-W / HOLD-S
-- sequences with sound and failure rolls, and a one-click slice would throw that away.
--***********************************************************************

local CabMenu = {}

local TEX_SLEEP     = "media/ui/vehicles/vehicle_sleep.png"
local TEX_LIGHTS_ON = "media/ui/vehicles/vehicle_lightsON.png"
local TEX_LIGHTS_OFF= "media/ui/vehicles/vehicle_lightsOFF.png"
local TEX_EXIT      = "media/ui/vehicles/vehicle_exit.png"
local TEX_ENG_ON    = "media/ui/vehicles/vehicle_ignitionON.png"
local TEX_ENG_OFF   = "media/ui/vehicles/vehicle_ignitionOFF.png"
local TEX_SEAT      = "media/ui/vehicles/vehicle_changeseats.png"  -- vanilla's IGUI_SwitchSeat icon

local OWN_PREFIX = "rr_"    -- ours: rr_loco (visual), rr_truck (bogies), rr_collider (segments)

--------------------------------------------------------------------------
-- txt(key, fallback): getText returns the KEY itself when a translation is missing,
-- so every label falls back to readable English rather than printing "IGUI_RR_...".
--------------------------------------------------------------------------
local function txt(key, fallback)
    local s = key
    pcall(function() s = getText(key) end)
    if not s or s == "" or s == key then return fallback or key end
    return s
end

local function isOurAnimal(a)
    if not a then return false end
    local t
    pcall(function() t = a:getAnimalType() end)
    return t ~= nil and string.sub(t, 1, #OWN_PREFIX) == OWN_PREFIX
end

--------------------------------------------------------------------------
-- radialVisible(): is the shared radial menu on screen for player 0? RR_Ride asks
-- this too -- while the menu is up, the held-RMB "look at the cursor" must not swing
-- the driver around as the player picks a slice.
-- MOVED UP HERE 2026-09-04 AND THE MOVE IS THE WHOLE FIX. `slice` was declared
-- BELOW addSleepSlice, so `addSleepSlice` resolved the name as a nil GLOBAL and threw
-- `Object tried to call nil` the moment the cab radial had a sleep slice to draw
-- (owner, 2026-09-04, off console.txt: RR_CabMenu.lua:96 <- show:409 <- handle:460).
-- It arrived with the addSlice wrapper in 8e91e83 and had been throwing ever since --
-- silently, because a radial that half-builds still opens.
--
-- FIFTH TIME FOR THIS ONE RULE (RR_Sound's bellGain, RR_ServiceActions' applyDepotCan,
-- Work.spend, ServerTrain.wreck, this), so the suite now checks the WHOLE TREE for it
-- statically instead of waiting for the sixth: see "a local function is never called
-- above its own declaration" in run_tests.lua.
local sliceWarned = false
local function slice(menu, ...)
    local ok = pcall(menu.addSlice, menu, ...)
    if not ok and not sliceWarned then
        sliceWarned = true
        print("[Railroader] a radial slice was refused by another mod's addSlice "
              .. "wrapper -- that slice is missing, the rest of the menu is not. "
              .. "Check console.txt for the mod named in the trace.")
    end
    return ok
end

--------------------------------------------------------------------------
function CabMenu.radialVisible()
    local vis = false
    pcall(function()
        local p = getPlayer()
        local m = p and getPlayerRadialMenu(p:getPlayerNum())
        vis = (m ~= nil) and m:isReallyVisible()
    end)
    return vis
end

--------------------------------------------------------------------------
-- addSleepSlice: the reason for this file. Three shapes, all vanilla idiom:
--   * refused with a reason -> a DEAD slice whose text says why (that is exactly how
--     the car radial explains "Not tired enough" / "Not safe");
--   * allowed, with a caveat -> the live slice with the warning on a second line
--     (vanilla puts multi-line text in slices too);
--   * sleep switched off server-side / no cab -> no slice at all.
--------------------------------------------------------------------------
local function addSleepSlice(menu, e)
    local Sleep = RR and RR.Sleep
    if not Sleep then return end
    local ok, reason = Sleep.check(e)
    if not ok then
        if reason then
            -- A DEAD slice (nil command) is vanilla's idiom, but a radial only shows a
            -- slice's text while the cursor is ON it -- so a click landed on silence and
            -- read as "the sleep entry is broken". Ours stays CLICKABLE and answers with
            -- the same red halo every other refusal in this cab uses, plus a console line
            -- naming the gate (that is how a tester reports it).
            slice(menu, txt(reason, "You can't sleep now"), getTexture(TEX_SLEEP),
                          CabMenu.onSleepRefused, reason, e)
        end
        return
    end
    local label = txt("IGUI_RR_SleepInCab", "Sleep in the cab")
    for _, w in ipairs(Sleep.warnings(e)) do
        label = label .. "\n" .. txt(w, "")
    end
    slice(menu, label, getTexture(TEX_SLEEP), CabMenu.onSleep, e)
end

function CabMenu.onSleep(e)
    if RR.Sleep then RR.Sleep.confirm(e) end
end

--------------------------------------------------------------------------
-- onSleepRefused: the click on a refusal. Says WHY in the player's channel (red halo)
-- and dumps the numbers behind the verdict to the log, so "the sleep entry does
-- nothing" is answerable from console.txt alone. Every gate here is vanilla's own --
-- a fresh character genuinely cannot sleep (fatigue <= 0.3, and hoursSurvived minus
-- lastHourSleeped is 0 on a new save, which is vanilla's anti-pill-exploit rule).
--------------------------------------------------------------------------
function CabMenu.onSleepRefused(reason, e)
    local p = getPlayer()
    if p then
        pcall(function() HaloTextHelper.addBadText(p, txt(reason, "You can't sleep now")) end)
    end
    local Sleep = RR and RR.Sleep
    local s = Sleep and Sleep.state(e)
    if s then
        print(string.format(
            "[Railroader] sleep refused: %s  (fatigue %.2f, %.1f h since last sleep, "
            .. "zombies=%s, pain=%d, panic=%d, speed=%.2f m/s)",
            tostring(reason), s.fatigue or 0,
            (s.hoursSurvived or 0) - (s.lastHourSleeped or 0), tostring(s.zombies),
            s.painLevel or 0, s.panicLevel or 0, s.speed or 0))
    end
end

--------------------------------------------------------------------------
--------------------------------------------------------------------------
-- slice(menu, ...): menu:addSlice, and a THIRD-PARTY WRAPPER AROUND IT MUST NOT
-- COST US THE WHOLE MENU (2026-09-01, two player reports of "cannot leave the
-- cabin").
--
-- `ISRadialMenu:addSlice` is a shared vanilla method and other mods patch it.
-- "Rolling Refuge" wraps it to decide whether a slice is a vehicle's passenger
-- door, and its isPassengerDoor threw on ours -- `Object tried to call nil` --
-- because a locomotive's radial has no vehicle behind it. The throw came out of
-- OUR addSlice call, so it killed the menu being built: the cab radial never
-- opened, and one of its slices is Leave the cab. Two mods stacked above us in
-- that trace (Rolling Refuge and REF), and to the player it was our bug.
--
-- FAIL OPEN, the same rule RR_MP and Locker.accepts already follow: a slice that
-- throws is one slice lost, not a menu. Reported ONCE per session -- per frame it
-- would be a wall in console.txt while the menu is held open -- and named as
-- somebody else's wrapper, because that is what the trace shows and what the
-- player needs to hear.
--
-- This helper is duplicated in the other radial file rather than shared: it is an
-- engine call with a guard, not a rule, and a new module for six lines would buy a
-- load-order question we do not need. If a third one appears, extract it.
--------------------------------------------------------------------------
-- addHeadlightSlice: ONE slice for the headlight, walking the real three-position switch
-- OFF -> DIM (one sealed beam) -> BRIGHT (both) -> OFF, exactly as the F key does.
--
-- The bug this slice had was never the cycling -- it was the LABEL. It read
-- "Headlight: OFF", i.e. the position the switch was in and the click was about to
-- LEAVE, so it looked like "turn it off" and turned it on; and with the state named
-- rather than the action, there was nothing on screen to say that clicking again
-- would give you BRIGHT rather than darkness. Vanilla never names the state: a car's
-- slice reads "Headlights On" when they are off (ISVehicleMenu.showRadialMenu).
--
-- So we ask RR_Lights where the switch WOULD land (nextHead, which doesn't move it),
-- label the slice with that position, and hand setHead THE SAME ANSWER as the
-- command. The slice therefore cannot do anything other than what it says, and one
-- slice still reaches all three positions. Which position it is in right now is the
-- HUD's LIGHTS row -- the menu doesn't have to spend a slice restating it.
--
-- On a flat battery the slice stays LIVE: the switch is mechanical, RR_Lights
-- .effective never moves the driver's switch (it just stops answering it) and the
-- light comes back by itself once the engine runs. We say so on a second line rather
-- than pretend the click did nothing.
--
-- The CAB DOME LIGHT is deliberately NOT here (owner, 2026-07-28): it is a two-position
-- switch nobody parks to reach, it stays on Shift+F, and a radial that lists it puts a
-- second, near-identical lamp icon next to the headlight for a click that changes
-- nothing a driver needs the menu for.
--------------------------------------------------------------------------
local function addHeadlightSlice(menu, e)
    local Lights = RR and RR.Lights
    if not (Lights and RR.LightsRender and e.lightState) then return end
    -- Not a passenger's switch, and withheld rather than refused -- vanilla's own
    -- headlight slice is gated on `vehicle:isDriver(playerObj)` and simply is not added
    -- (ISVehicleMenu.lua:123). Defect (I), 2026-08-17. Nil-safe: solo never gets here
    -- with a passenger seat, so this reads false for every singleplayer driver.
    if RR.Ride and RR.Ride.seatRefusal and RR.Ride.seatRefusal(e) then return end

    -- Two positions since 2026-08-26, as in a vanilla car. The slice still names the
    -- RESULT of the click rather than the current state, which is vanilla's idiom and
    -- which is why this table is keyed by where the switch LANDS.
    local POSITION = {
        [Lights.OFF] = { key = "IGUI_RR_HeadlightOff", fb = "Turn the headlight off", tex = TEX_LIGHTS_OFF },
        [Lights.ON]  = { key = "IGUI_RR_HeadlightOn",  fb = "Turn the headlight on",  tex = TEX_LIGHTS_ON  },
    }
    local nxt = Lights.nextHead(e.lightState)
    local s   = POSITION[nxt]
    if s then
        local label = txt(s.key, s.fb)
        if nxt ~= Lights.OFF and not Lights.powered(e.engine) then
            label = label .. "\n" .. txt("IGUI_RR_HeadlightNoPower", "(no power - it won't come on)")
        end
        slice(menu, label, getTexture(s.tex), CabMenu.onSetHead, e, nxt)
    end
end

function CabMenu.onSetHead(e, mode)
    if RR.LightsRender then RR.LightsRender.setHead(e, mode) end
end

function CabMenu.onLeave(e)
    if RR.Ride then RR.Ride.requestDismount() end
end

-- Task 3.H W2 (owner, 2026-11-01): out by a DOOR of her cab, onto that door's landing on the walkway.
function CabMenu.onLeaveDoor(e, door)
    if RR.Ride then RR.Ride.requestDismount(door) end
end

-- addLeaveSlices(menu, e): the way out, last on the wheel. Where the walk runs (singleplayer) two
-- slices, "Leave by the front door" / "Leave by the rear door" (no numbers, owner's wording); on a
-- connected client, where walking on her is W7, the one "Leave the cab" that sets him down beside her.
CabMenu.DOOR_LABELS = {
    F = { "IGUI_RR_LeaveFrontDoor", "Leave by the front door" },
    R = { "IGUI_RR_LeaveRearDoor",  "Leave by the rear door" },
}
function CabMenu.addLeaveSlices(menu, e)
    local W = RR.LocoWalkClient
    local LW = RR.LocoWalk
    if W and W.walkable and W.walkable() and LW and LW.DOOR_ORDER then
        for _, d in ipairs(LW.DOOR_ORDER) do
            local l = CabMenu.DOOR_LABELS[d]
            if l then slice(menu, txt(l[1], l[2]), getTexture(TEX_EXIT), CabMenu.onLeaveDoor, e, d) end
        end
        return
    end
    slice(menu, txt("IGUI_RR_LeaveCab", "Leave the cab"), getTexture(TEX_EXIT), CabMenu.onLeave, e)
end

--------------------------------------------------------------------------
-- addSeatSlice: MOVE BETWEEN THE TWO SEATS WITHOUT GETTING OFF (owner, 2026-08-17).
--
-- This is vanilla's `IGUI_SwitchSeat`, which lives on exactly this wheel in a car
-- (ISVehicleMenu.lua:85) and opens a seat picker. Ours needs no picker -- there are
-- two roles, so the slice names the one you are NOT in and does it in one click.
--
-- WHAT IT FIXES that boarding could not: the seat you are given is the server's
-- choice, so a player who arrived second is a passenger for the rest of the session
-- unless he climbs down and back up -- including after the driver has stepped off and
-- the controls are sitting empty in front of him.
--
-- MULTIPLAYER ONLY, and not by a flag: solo has one seat, boardOffers says so, and a
-- slice offering to move to a seat that does not exist would be a lie the whole file
-- is written to avoid. The server owns the swap (RR_ServerTrain's `board` branch): it
-- refuses the controls if somebody else has taken them since the wheel was drawn, and
-- refuses to let a DRIVER leave the controls while she is rolling -- the same rule
-- stepping off obeys, for the same reason.
--------------------------------------------------------------------------
local function addSeatSlice(menu, e)
    if not RR.MPClient then return end            -- solo: one seat, nothing to swap
    if not (RR.Ride and RR.Ride.switchSeat) then return end
    if e.passenger then
        -- Only when the controls are actually free. A slice that can only be refused
        -- is the shape this file already rejected once for the boarding entry.
        local driven = false
        if e.driver then
            local me
            pcall(function() me = getPlayer():getOnlineID() end)
            driven = (me == nil or e.driver ~= me)
        end
        if driven then return end
        slice(menu, txt("IGUI_RR_TakeControls", "Take the controls"),
                      getTexture(TEX_SEAT), CabMenu.onSwitchSeat, e, "driver")
        return
    end
    -- "spot", not "seat": most of the five passenger places are the cab floor, not a
    -- chair (see RR_BoardMenu's note). The fallback matches Translate/EN word for word.
    slice(menu, txt("IGUI_RR_LeaveControls", "Move to the passenger's spot"),
                  getTexture(TEX_SEAT), CabMenu.onSwitchSeat, e, "passenger")
end

function CabMenu.onSwitchSeat(e, role)
    if RR.Ride and RR.Ride.switchSeat then RR.Ride.switchSeat(e, role) end
end

--------------------------------------------------------------------------
-- addEngineSlice: start / shut down the diesel.
--
-- This REVERSES the decision at the top of this file (owner, 2026-07-28). That
-- decision rested on start being a HOLD-W ritual "a one-click slice would throw
-- away" -- but the hold is gone: a TAP of W now latches the sequence and it runs
-- itself, because holding a key through several seconds the player cannot
-- influence taught nothing and read as "W does nothing". With the ritual already
-- one press, a slice costs the mechanic nothing and gains the driver who never
-- found the key. Nothing about the simulation changes: the slice calls the same
-- Ride.startEngine the key does, so the catch roll, the battery drain per attempt
-- and the cold penalty are all still there.
--
-- A refusal is a CLICKABLE slice naming the reason, not a dead one -- a radial
-- only shows a slice's text on hover, so a silent click reads as broken. Same
-- shape the sleep refusal uses.
--------------------------------------------------------------------------
local function addEngineSlice(menu, e)
    local Ride = RR and RR.Ride
    local eng  = e and e.engine
    if not Ride or not eng or not Ride.startEngine then return end

    -- A PASSENGER GETS NO ENGINE SLICE AT ALL (MP beta 2026-08-17, defect (I); owner's
    -- call after reading vanilla). ISVehicleMenu gates start/stop, headlights and the
    -- horn on `vehicle:isDriver(playerObj)` (:87, :109, :123, :143) and simply does not
    -- ADD the slice -- it never shows a refusing one. So neither do we: a passenger's
    -- radial is Sleep and Leave, and that short menu is itself one of the tells for
    -- which seat he is in. (A refusing slice was the first attempt here; it explained
    -- more, and it also put an entry on the wheel that does nothing, which is a shape
    -- this game does not use.) The spoken refusal still exists for the KEY and the pad,
    -- where there is no menu to leave an entry out of.
    if Ride.seatRefusal and Ride.seatRefusal(e) then return end

    if eng.running then
        -- A SHUTDOWN IS ALREADY RUNNING: the slice says CANCEL, and this is not a
        -- nicety (owner, 2026-09-02, on GreenPixelPlays' *"sometimes the locomotive
        -- refuses to turn off, I've tried S and the option in the vehicle menu"*).
        --
        -- Ride.stopEngine used to be a TOGGLE, so during the 1.4 s latch this slice
        -- still read "Shut down the diesel" and clicking it CANCELLED the shutdown --
        -- an entry doing the exact opposite of its own label, which is how a player
        -- who tried the key and then the menu ended up doing nothing twice. The key
        -- now swallows a repeat; the menu is where the deliberate cancel lives,
        -- because a labelled entry is a choice and a re-pressed key is not.
        if e._stopping then
            slice(menu, txt("IGUI_RR_CancelShutdown", "Cancel the shutdown"),
                          getTexture(TEX_ENG_ON), CabMenu.onCancelStop, e)
            return
        end
        if Ride.canStop(e) then
            slice(menu, txt("IGUI_RR_StopEngine", "Shut down the diesel"),
                          getTexture(TEX_ENG_OFF), CabMenu.onStopEngine, e)
        else
            slice(menu, txt("IGUI_RR_StopEngineBusy",
                              "Come to a stop and close the throttle first"),
                          getTexture(TEX_ENG_OFF), CabMenu.onStartRefused,
                          "IGUI_RR_StopEngineBusy")
        end
        return
    end

    local why = Ride.startRefusal(e)
    if why then
        slice(menu, txt(why, "The starter won't turn"),
                      getTexture(TEX_ENG_ON), CabMenu.onStartRefused, why)
        return
    end
    slice(menu, txt("IGUI_RR_StartEngine", "Start the diesel"),
                  getTexture(TEX_ENG_ON), CabMenu.onStartEngine, e)
end

function CabMenu.onStartEngine(e)
    if RR.Ride then RR.Ride.startEngine(e) end
end

function CabMenu.onStopEngine(e)
    if RR.Ride then RR.Ride.stopEngine(e) end
end

function CabMenu.onCancelStop(e)
    if RR.Ride and RR.Ride.cancelStop then RR.Ride.cancelStop(e) end
end

function CabMenu.onStartRefused(why)
    local p = getPlayer()
    if p then
        pcall(function()
            HaloTextHelper.addBadText(p, txt(why, "The starter won't turn"))
        end)
    end
    print("[Railroader] engine slice refused: " .. tostring(why))
end

--------------------------------------------------------------------------
-- show(e [, hideButton]): build and display the cab menu. Toggling (a second press
-- closes it) and the paused-game guard are copied from ISVehicleMenu.showRadialMenu.
--
-- hideButton (Task 2.H) is the JOYPAD button that must be RELEASED to close the
-- menu and take the highlighted slice -- vanilla's hold-the-DPad-and-pick gesture.
-- It has to be the button the menu was actually opened with, so the pad passes its
-- own (RR_JoyMap's `cabMenu` binding, DPadRight by default) and the V key keeps
-- vanilla's DPadUp, which is what every other radial in the game arms. Arm the wrong
-- one and the wheel never closes: JoyPadSetup only tells the wheel about the
-- direction that was released (:707, :750, :793, :836).
-- DECLARED ABOVE ITS CALLER, and the suite's static scan is what said so -- it failed
-- this file the first time this slice was written, with the function sitting a few
-- dozen lines below CabMenu.show. That is the same rake `slice` itself was found on
-- hours earlier, in this very file, and the check written for it caught the next one
-- before it reached the game.
--------------------------------------------------------------------------
-- THE PULL, THE ONE PHASE OF RE-RAILING WORKED FROM IN HERE (owner, 2026-09-04).
--
-- Everything else in Task 2.M is done kneeling in the ballast and is refused from the
-- seat -- servicing is an outside job, defect (AQ). The pull is the exception, because
-- it is not servicing: it is a man at this control stand easing her up onto the frogs
-- under her own power. So it belongs on this wheel, beside the other things the cab
-- does.
--
-- IT WAS REACHABLE AND UNFINDABLE, WHICH IS WHY THIS EXISTS. The only door was a right-
-- click on the locomotive you are sitting in -- and (AQ) has spent a release teaching the
-- player that the cab is precisely where her service entries are NOT. One entry behaving
-- the other way round, with nothing on the radial to say so, is a mechanic you have to be
-- told about.
--
-- NOT A SECOND COPY OF ANYTHING. `RR.RerailWork.begin` is "the one door" and this is one
-- more caller of it; the label comes from the same `menuText` the context menu uses and
-- the refusal from the same `refusal`, so the two entries cannot word the same wreck
-- differently. A GREYED slice rather than an absent one -- unlike the engine slice, which
-- a passenger simply does not get: there the short menu IS the answer, whereas here the
-- reason is a thing the driver can go and fix (start her), and the tooltip that would
-- normally say so does not exist on a radial.
--
-- ON FOOT THIS IS DELIBERATELY NOT OFFERED, and V stays silent beside her as before. The
-- shopping list -- the five phases, the kit with its ticks, the estimate and the odds --
-- exists only in the context-menu entry's TOOLTIP, and a radial has none: a slice out
-- there would be a way to start the job without ever seeing what it needs, which is the
-- failure that list was written for.
--------------------------------------------------------------------------
-- addRerailSlice(menu, e, t, carNo): the pull slice for one TARGET -- `t` is her record, or
-- (3f-3) a car coupled to her that is off the rails, as RR_RerailActions' car target, with
-- `carNo` the number the player reads for it. `e` is always HER record: the cab he sits in.
local function addRerailSliceFor(menu, e, t, carNo)
    local W = RR and RR.RerailWork
    if not (W and e and t and t.derailed and W.begin) then return end
    -- MAY THE PROCEDURE BE WORKED IN THIS PROCESS AT ALL. The same question the context
    -- menu asks, from the same definition -- there are three doors and they have to agree,
    -- and this slice was written without the check until 2026-09-04, when only accident hid
    -- it (the phase was not on the wire, so a client read the default first phase, which is
    -- not a cab job, so the slice never appeared). Since slice 2 the answer is yes on a
    -- connected client too, and this line is what makes that arrive here without an edit.
    if W.workable and not W.workable() then return end
    local p = getPlayer()
    if not p then return end
    -- Only for the phase that IS a cab job. Before it, the driver would be looking at an
    -- entry for work he has to climb out and do.
    local pro = W.isPro and W.isPro(p) or false
    local job = W.jobOf(t, pro)
    local st  = RR.Rerail and RR.Rerail.stage(job.stage)
    if not (st and st.inCab) then return end
    -- A passenger is not the driver, and the pull is driving (the engine slice's rule).
    local Ride = RR.Ride
    if Ride and Ride.seatRefusal and Ride.seatRefusal(e) then return end

    local icon = W.menuIcon and W.menuIcon() or nil
    local why  = W.refusal(p, t)
    local function label(s)
        if carNo == nil then return s end
        local out = W.txt("IGUI_RR_Rerail_CarMenu", carNo, s)
        if not out or out == "IGUI_RR_Rerail_CarMenu" then out = "Car " .. tostring(carNo) .. ": " .. s end
        return out
    end
    if why then
        -- A refusal is a CLICKABLE slice naming the reason, not a dead one -- the sleep
        -- slice's shape, and for the same reason: a radial shows a slice's text only on
        -- hover, so a silent click reads as broken. It matters more here than anywhere
        -- else on this wheel, because the refusal a driver in a derailed cab will
        -- actually meet is "start the diesel first", and that is a thing he can go and do.
        slice(menu, label(W.txt(why, "")), icon, CabMenu.onRerailRefused, why)
        return
    end
    slice(menu, label(W.menuText(job, pro)), icon, CabMenu.onRerail, t)
end

-- addRerailSlice(menu, e): her own pull when she is the wreck, and (3f-3) the pull of every
-- car coupled to her that is off the rails and whose job has reached the pull -- the car's
-- pull is made from HER cab, so it belongs on HER wheel. Before 3f-3 this read only
-- `e.derailed`, and a driver sitting in a running locomotive with a car ready for the pull
-- found nothing on V (owner, in game 2026-09-19).
local function addRerailSlice(menu, e)
    if not e then return end
    if e.derailed then addRerailSliceFor(menu, e, e, nil) end
    local W = RR and RR.RerailWork
    if not (W and W.carTarget and e.units) then return end
    for i, u in ipairs(e.units) do
        if u.wreck then
            local t = W.carTarget(e, i)
            if t then
                local no = (RR.Cars and RR.Cars.carNumber and RR.Cars.carNumber(e, i)) or i
                addRerailSliceFor(menu, e, t, no)
            end
        end
    end
end

function CabMenu.onRerail(e)
    if RR.RerailWork then RR.RerailWork.begin(getPlayer(), e) end
end

function CabMenu.onRerailRefused(why)
    local p = getPlayer()
    if p and why and HaloTextHelper then
        pcall(function()
            HaloTextHelper.addBadText(p, RR.RerailWork.txt(why, ""))
        end)
    end
end

--------------------------------------------------------------------------
-- beginMenu(p) -> menu, num: the player's radial cleared for a new build, or nil when the game is paused or
-- the press CLOSED a radial already open (V is a toggle). presentMenu(menu, p, hideButton): centre it, show
-- it, the vanilla open/close sounds, the pad's focus. Shared with the caboose's radial (RR_CabooseMenu).
function CabMenu.beginMenu(p)
    if not p then return nil end
    local paused = false
    pcall(function()
        paused = UIManager.getSpeedControls() and UIManager.getSpeedControls():getCurrentGameSpeed() == 0
    end)
    if paused then return nil end
    local num  = p:getPlayerNum()
    local menu = getPlayerRadialMenu(num)
    if not menu then return nil end
    if menu:isReallyVisible() then
        if menu.joyfocus then pcall(function() setJoypadFocus(num, nil) end) end
        menu:undisplay()
        return nil
    end
    menu:clear()
    return menu, num
end
function CabMenu.presentMenu(menu, p, hideButton)
    local num = p:getPlayerNum()
    menu:setX(getPlayerScreenLeft(num) + getPlayerScreenWidth(num) / 2 - menu:getWidth() / 2)
    menu:setY(getPlayerScreenTop(num) + getPlayerScreenHeight(num) / 2 - menu:getHeight() / 2)
    menu:addToUIManager()
    pcall(function()
        getSoundManager():playUISound("UIVehicleMenuOpen")
        menu.sounds.undisplay = "UIVehicleMenuClose"
    end)
    pcall(function()
        if JoypadState.players[num + 1] then
            menu:setHideWhenButtonReleased(hideButton or Joypad.DPadUp)
            setJoypadFocus(num, menu)
            p:setJoypadIgnoreAimUntilCentered(true)
        end
    end)
end
CabMenu.slice, CabMenu.txt = slice, txt

-- showLeave(e) -> true when the radial was put on screen: E in the seat (W2, owner 2026-11-01) -- a
-- radial holding only the ways out, the two doors. False while paused, or when the press closed a radial
-- already open (beginMenu's toggle).
function CabMenu.showLeave(e)
    local p = getPlayer()
    if not (p and e) then return false end
    local menu = CabMenu.beginMenu(p)
    if not menu then return false end
    CabMenu.addLeaveSlices(menu, e)
    CabMenu.presentMenu(menu, p)
    return true
end

function CabMenu.show(e, hideButton)
    local p = getPlayer()
    if not p or not e then return end
    local menu = CabMenu.beginMenu(p)
    if not menu then return end

    -- First slice: the diesel. It is the thing a driver who has just sat down in a
    -- cold cab needs, and the one control they cannot deduce from the panel alone.
    addEngineSlice(menu, e)

    addSleepSlice(menu, e)

    -- The headlight. Duplicating F on purpose: the radial is where a player who never
    -- read the key list will look for it. Which end it burns on still follows the
    -- reverser (RR_LightsRender.leadSign). The cab dome light and the control-stand
    -- mode are NOT slices -- Shift+F and RR.HudMode.set() own them.
    addHeadlightSlice(menu, e)

    -- The pull, when she is a wreck and the job has reached it. Above the seat and the
    -- exit because it is the reason the driver climbed into a derailed locomotive.
    addRerailSlice(menu, e)

    addSeatSlice(menu, e)

    -- ADDON SLICES (RR.API.onCabMenu, 2026-10-08), above the way out so "Leave the cab"
    -- stays the last slice whatever an addon adds. RR_BoardMenu owns the slice builder.
    if RR.API and RR.API.menuEntries and RR.BoardMenu and RR.BoardMenu.addExtras then
        local extras = RR.API.menuEntries("cab", e, p)
        if #extras > 0 then RR.BoardMenu.addExtras(menu, extras) end
    end

    CabMenu.addLeaveSlices(menu, e)

    CabMenu.presentMenu(menu, p, hideButton)
end


--------------------------------------------------------------------------
-- Key interception. `claimed(key)` answers "this press is ours" for BOTH V bindings;
-- everything else (and every press we don't claim) goes to the vanilla handler
-- unchanged, so Toggle UI / real vehicles / real animals behave exactly as before.
--------------------------------------------------------------------------
local function claimed(key)
    local hit = false
    pcall(function()
        hit = getCore():isKey("VehicleRadialMenu", key) or getCore():isKey("AnimalRadialMenu", key)
    end)
    return hit
end

-- returns true if this file handled the press (vanilla must not see it)
local function handle(key)
    if not claimed(key) then return false end
    local p = getPlayer()
    if not p or p:isDead() then return false end
    -- Asleep in the cab: no menu (vanilla blocks every UI the same way).
    if RR.Sleep and RR.Sleep.isAsleep() then return true end
    local e = RR.Ride and RR.Ride.current
    if e then
        CabMenu.show(e)
        return true
    end
    -- In a caboose's cabin: its own radial -- sleep / rest on the bunk, the lights and the fridge
    -- (RR_CabooseMenu, owner 2026-10-20). Resolved at call time: that file loads after this one.
    local CbM = RR.CabooseMenu
    if CbM and CbM.wants and CbM.wants(p) then
        CbM.show(p)
        return true
    end
    -- On foot: swallow the press when the "useable animal" is one of ours, so the
    -- livestock radial never opens on a locomotive.
    local a
    pcall(function() a = p:getUseableAnimal() end)
    if isOurAnimal(a) then return true end
    return false
end

local function claimRadialKey()
    -- Stood down on a client: leave V entirely to vanilla. Claiming a key for a mod that
    -- will never answer is the one thing worse than the mod being off (RR_MP).
    -- ...but the netcode DOES answer. RR.MP.blocked() reads true on a connected client the
    -- moment RR.MPClient exists (M1) -- that is what stands the legacy singleplayer paths
    -- down -- and the cab radial is not one of them: with the server driving the train the
    -- driver still needs V to sleep, work the headlight and leave. Withholding it there
    -- would be the "mod is off" case this comment warns about, in the mode that has the
    -- mod fully on. Solo and co-op host read exactly as before.  (RailroaderMP, M3)
    if RR.MP and RR.MP.blocked() and not RR.MPClient then return end
    if not ISUIHandler or ISUIHandler.rrRadialPatched then return end
    local vanillaStart   = ISUIHandler.onKeyStartPressed
    local vanillaPressed = ISUIHandler.onKeyPressed
    if not vanillaStart or not vanillaPressed then return end

    local function guardedStart(key)
        if handle(key) then return end
        return vanillaStart(key)
    end
    -- The release half: with "radial menu key toggle" off, vanilla re-shows/hides the
    -- menu when V comes back up. Ours is a toggle either way, so we simply swallow the
    -- release for a press we claimed -- otherwise vanilla would rebuild the ANIMAL menu
    -- over the top of ours.
    local function guardedPressed(key)
        if claimed(key) then
            local p = getPlayer()
            local ours = (RR.Ride and RR.Ride.current) ~= nil
            if not ours and p and RR.CabooseMenu and RR.CabooseMenu.wants then
                ours = RR.CabooseMenu.wants(p) == true
            end
            if not ours and p then
                local a
                pcall(function() a = p:getUseableAnimal() end)
                ours = isOurAnimal(a)
            end
            if ours then return end
        end
        return vanillaPressed(key)
    end

    pcall(function() Events.OnKeyStartPressed.Remove(vanillaStart) end)
    pcall(function() Events.OnKeyPressed.Remove(vanillaPressed) end)
    Events.OnKeyStartPressed.Add(guardedStart)
    Events.OnKeyPressed.Add(guardedPressed)
    ISUIHandler.rrRadialPatched = true
    print("[Railroader] cab radial menu: V claimed (vehicle + animal bindings).")
end
Events.OnGameStart.Add(claimRadialKey)

RR = RR or {}
RR.CabMenu = CabMenu
print("[Railroader] RR_CabMenu.lua: loaded OK.")

return CabMenu
