--***********************************************************************
-- Railroader / RR_RideJoypad  -- DRIVING HER WITH A CONTROLLER (Task 2.H step 2)
--
-- Owner, 2026-08-07, reversing the decision of 2026-08-05 ("document the limit,
-- build no control scheme until someone here has a pad"). Step 1 gave a pad player
-- a way IN (RR_BoardMenu) and a way into our menus; he still could not move her,
-- because throttle, brake, reverser, horn and bell were raw Keyboard.KEY_*.
--
-- THE LAYOUT AND THE REASONING BEHIND IT LIVE IN shared/Railroader/RR_JoyMap.lua.
-- Read that header first: it is where what vanilla does with each button -- and why the
-- triggers and B are ours while seated -- is written down, and it is the half the suite can
-- actually check. This file is the engine half -- the per-tick poll, the wheel
-- interception and the calls into the cab.
--
-- HOW IT WORKS, IN ONE PARAGRAPH: while the driver is seated, once per tick, we ask
-- JoypadButton[name]:isDown(joypadBind) -- and isJoypadRTPressed / isJoypadLTPressed for
-- the two triggers -- for every bound button, hand the before and after to
-- RR.JoyMap.edges, and turn the resulting presses into the SAME calls the keys make --
-- RR_Ride.control, RR_CabMenu.show, RR_Sound.hornStart/toggleBell.
-- Not one control rule is re-implemented here. That is deliberate and it is the
-- answer to "nobody here has a controller": whatever the pad can reach is code that
-- has already been driven, in game, from the keyboard.
--
-- THE FOUR DPAD DIRECTIONS ARE *INTERCEPTED*, NOT SHARED. Vanilla dispatches them in
-- Lua -- JoypadControllerData:onPressUp -> ISDPadWheels.onDisplayUp, and the same for
-- down/left/right (JoyPadSetup:691, :736, :777, :820) -- so we wrap those four
-- functions and swallow the ones we have bound WHILE SEATED. Without that, notching
-- the throttle would also open the vehicle radial on every press.
--
-- AND IT FIXES A LIVE BUG FOR PAD PLAYERS ON FOOT. ISDPadWheels.onDisplayUp calls
-- ISVehicleMenu.showRadialMenu and, if that came up empty, AnimalContextMenu.
-- showRadialMenu -- so DPad-up at the 800 opened the LIVESTOCK radial on her ("Pet",
-- "Animal Info", and with a weapon in hand "Kill Animal"). That is precisely the bug
-- RR_CabMenu fixed for the V key in Task 1.O; the fix only ever covered the keyboard,
-- because V is a key and this is not. Same rule, same shape, now on the pad path.
--
-- MP: gated like every other entry point (RR_MP). On a connected client the mod
-- stands down, and a control scheme for a locomotive that will not answer is worse
-- than no control scheme -- so we neither poll nor wrap.
--
-- FIRST PLAYED ON A REAL CONTROLLER 2026-09-09 (server admin `localhost_ru`), and what
-- it found was defect (BG): none of this ran on a dedicated server at all, because the
-- MP guard below was never relaxed for the netcode. The first full singleplayer pass
-- (SmokieyGrub, 2026-09-20) found every control working and asked, with localhost_ru,
-- for a CAR's layout -- which is what ships since 2026-09-22 (RR_JoyMap's header):
-- triggers for the throttle, held B for the brake. Every binding is one console line
-- from moving:
--     RR.RideJoypad.report()                  -- pad, seat, and the whole layout
--     RR.JoyMap.set("brake", "RightStick")     -- rebind (a list works too)
--     RR.JoyMap.reset()                       -- back to the shipped defaults
--***********************************************************************

require("Railroader/RR_JoyMap")

local Joy = {}

RR = RR or {}
RR.RideJoypad = Joy

-- M3's relaxation, and IT WAS MISSED HERE -- which is the whole of MP beta defect (BG)
-- (server admin `localhost_ru`, 2026-09-09: *"нет возможности завести двигатель ... не
-- работает газ-сброс газа ... не возможно тормозить ... по сути можно только сесть и
-- выйти"*, with DPad-up opening the livestock radial on her).
--
-- `RR.MP.blocked()` reads TRUE on a connected client the moment RR_MPClient exists, and
-- with the netcode present the cab is not one of the legacy paths that is meant to stand
-- down -- it is the mode's whole point. Nine files were relaxed for that (RR_Ride,
-- RR_CabMenu, RR_BoardMenu, RR_DieselFluidBridge, RR_SwitchMenu, RR_ServiceDepot,
-- RR_ParkedWall, RR_RerailMenu and the rest); this one was written three weeks earlier
-- and nobody came back to it. So on every server the whole controller layer stood down:
-- the tick returned on its first line (no throttle, no reverser, no brake, no horn, no
-- bell, no cab radial) and `patchWheels` returned before wrapping ISDPadWheels, which is
-- exactly why DPad-up still opened the ANIMAL radial -- the livestock-radial fix is in
-- the wrapper that was never installed.
--
-- The report is internally consistent with this and with nothing else: boarding and
-- leaving were the ONLY things that worked, and RR_BoardMenu is the one pad-facing file
-- that WAS relaxed.
--
-- Solo and the co-op host read exactly as before -- RR.MPClient is nil there.
local function blocked()
    if RR.MPClient then return false end
    return (RR.MP and RR.MP.blocked()) and true or false
end

local function asleep()
    return (RR.Sleep and RR.Sleep.isAsleep()) and true or false
end

--------------------------------------------------------------------------
-- Button lookup. JoypadButton is a Java enum exposed to Lua (@UsedFromLua), indexed
-- by its constant names -- JoypadButton.DPadUp:isDown(bind). Resolved ONCE and
-- cached: the miss case (a name that is not in the enum) must not be a per-tick
-- pcall, and a nil here has to be visible in the console at load, not swallowed
-- sixty times a second.
--------------------------------------------------------------------------
local BTN = {}

-- The two triggers are AXES, not JoypadButton constants, so they get a stand-in with the
-- same :isDown(bind) shape, answered by the Lua globals vanilla's own maps and fishing
-- call (LuaManager.GlobalObject.isJoypadLTPressed/RTPressed -> JoypadManager, pressed
-- = axis > 0.7, the threshold a car's throttle uses). RR_JoyMap's header has the rest.
local TRIGGER = {
    LeftTrigger  = { name = "LeftTrigger",
                     isDown = function(self, bind) return isJoypadLTPressed(bind) == true end },
    RightTrigger = { name = "RightTrigger",
                     isDown = function(self, bind) return isJoypadRTPressed(bind) == true end },
}

-- btn(name): the enum constant, resolved ON DEMAND and cached. Lazy rather than
-- resolved once at OnGameStart on purpose -- that would make every control in this
-- file depend on one event having fired first, and a load-order surprise (or a
-- console `RR.RideJoypad._tick()` before the world is up) would then read as "the
-- pad does nothing" with nothing in the log to say why. `false` is cached for a
-- name the enum does not have, so a miss costs one lookup, not one per tick.
local function btn(name)
    if name == nil then return nil end
    local b = BTN[name]
    if b ~= nil then return b or nil end
    local found
    if TRIGGER[name] then
        -- Present only if the engine gave us the global (it does, in the live jar);
        -- a missing one is a dead binding and is said so below, like a bad enum name.
        -- `~= nil`, not type() == "function": an exposed Java global is a Kahlua
        -- JavaFunction object, and what type() calls it is not something to bet a control on.
        if isJoypadLTPressed ~= nil and isJoypadRTPressed ~= nil then
            found = TRIGGER[name]
        end
        BTN[name] = found or false
        if not found then
            print("[Railroader] RR_RideJoypad: the trigger globals are missing -- "
                  .. tostring(name) .. " is a dead binding")
        end
        return found
    end
    pcall(function() found = JoypadButton and JoypadButton[name] end)
    BTN[name] = found or false
    if not found then
        print("[Railroader] RR_RideJoypad: JoypadButton." .. tostring(name)
              .. " does not exist -- that binding is dead")
    end
    return found
end

local function resolveButtons()
    local ok = true
    for _, name in ipairs(RR.JoyMap.BUTTONS) do
        if not btn(name) then ok = false end
    end
    return ok
end

--------------------------------------------------------------------------
-- padId(): the joypad "bind" index this player's controller sits on, or nil when he
-- is on the keyboard. -1 is vanilla's "no pad" (ISInventoryPage and the tutorial
-- both test it exactly this way), and it is the ONLY gate we need: a player with no
-- controller never reaches a single line below, so a keyboard game pays one method
-- call per tick for all of this.
--------------------------------------------------------------------------
function Joy.padId()
    local p = getPlayer()
    if not p then return nil end
    local id = -1
    pcall(function() id = p:getJoypadBind() end)
    if not id or id < 0 then return nil end
    return id
end

-- uiHasPad(): is some UI holding the joypad focus (our own radial included)? While a
-- menu owns the pad, its DPad presses are NAVIGATION -- JoypadControllerData:onPressUp
-- hands them to joypadData.focus and never reaches the wheels. If we kept polling, a
-- driver picking "Sleep in the cab" out of the radial would notch the throttle up on
-- the way to it.
local function uiHasPad()
    local p = getPlayer()
    if not p then return false end
    local has = false
    pcall(function()
        local d = getJoypadData(p:getPlayerNum())
        has = (d ~= nil) and (d.focus ~= nil)
    end)
    return has
end

--------------------------------------------------------------------------
-- State. `prev` is the previous tick's button map -- the whole memory of this file,
-- with `rep`, the throttle's repeat clocks. Both are cleared whenever we stop polling
-- (step-off, sleep, a menu taking the pad) so that resuming can never manufacture a
-- press edge -- or a repeat -- out of a button that was already held: releasing the
-- DPad inside a radial and coming back to the cab must not notch.
--------------------------------------------------------------------------
local prev  = {}
local rep   = {}
local hornDown = false
local lookX, lookY = nil, nil     -- the right stick's world direction, nil when centred

local function clearState(e)
    prev     = {}
    rep      = {}
    hornDown = false                -- RR_Sound's own edge detector reads hornDown()
    lookX, lookY = nil, nil
    -- The brake is HELD on the pad, so a pad we stop listening to is a hand off the
    -- handle. RR_Ride clears it on step-off and derailment itself; this covers the rest
    -- (asleep, a menu on the pad, the controller unplugged).
    if e then e.brakePad = nil end
end

-- Read by RR_Sound's horn tick, which OR-s it with the Q key so there is exactly one
-- pair of hornStart/hornStop callers in the mod (see the comment there).
function Joy.hornDown()
    return hornDown
end

-- Read by RR_Ride.lookHeld / lookFacing: where the right stick points the driver's gaze,
-- in WORLD terms, or nil when the stick is centred (RR_JoyMap.lookDir, LOOK_DEADZONE).
-- RR_Ride then turns him and sets isAiming, and RB + the stick pans the camera through
-- vanilla's own joypad branch -- see RR_JoyMap's header.
function Joy.lookDir()
    return lookX, lookY
end

local function nowMs()
    local t = 0
    if getTimestampMs then t = getTimestampMs() or 0 end
    return t
end

--------------------------------------------------------------------------
-- notch(e, what, id, first): one throttle step through RR_Ride.control, exactly what W
-- or S does. A REPEAT (first == false) is sent only when RR_JoyMap.repeatAllowed says it
-- can only move a notch -- never the starter, never the shutdown -- and any step that
-- changed nothing (the reverser interlock, a passenger's seat, the licence, Run 8)
-- stops the repeat until the trigger is let go, so a held trigger never keeps asking
-- a refusal.
--------------------------------------------------------------------------
local function notch(e, what, id, first)
    if not first then
        local eng = e.engine
        local st = { running = (eng and eng.running) == true, throttle = e.throttle or 0 }
        if not RR.JoyMap.repeatAllowed(id, st) then
            RR.JoyMap.repeatStop(rep, id)
            return
        end
    end
    local before = e.throttle or 0
    RR.Ride.control(e, what)
    if (e.throttle or 0) == before then RR.JoyMap.repeatStop(rep, id) end
end

--------------------------------------------------------------------------
-- The tick. One isDown per bound button and a table compare when a pad player is in the
-- cab; one getJoypadBind when he is not.
--------------------------------------------------------------------------
local function onTick()
    if blocked() then return end

    local e = RR.Ride and RR.Ride.current
    if not e then clearState(); return end

    local id = Joy.padId()
    if not id then clearState(e); return end

    -- Asleep: swallow everything, exactly as the key handlers do. The horn must be
    -- released first, or a driver who dozed off mid-blast would sound it all night.
    if asleep() or uiHasPad() then
        if hornDown and RR.Sound then pcall(function() RR.Sound.hornStop(e) end) end
        clearState(e)
        return
    end

    local now = {}
    for _, name in ipairs(RR.JoyMap.buttonsInUse()) do
        local b = btn(name)
        if b then
            -- pcall(f, args): no closure per button per tick (the v1.0.1 rule).
            local okd, down = pcall(b.isDown, b, id)
            now[name] = (okd and down == true) or false
        end
    end

    local ed = RR.JoyMap.edges(prev, now)
    prev = now

    -- The right stick: where he looks. The engine already applies the stick's own dead
    -- zone (getAimingAxisX answers through isAimingAxisBeingApplied); LOOK_DEADZONE is
    -- ours on top, so a stick resting slightly off-centre does not turn his head.
    local okx, ax = pcall(getJoypadAimingAxisX, id)
    local oky, ay = pcall(getJoypadAimingAxisY, id)
    if okx and oky then
        lookX, lookY = RR.JoyMap.lookDir(ax, ay)
    else
        lookX, lookY = nil, nil
    end

    -- Throttle: a press is one step, as W/S; held, it steps again every REPEAT_MS, as a
    -- car's throttle is held. Every rule (starter latch, reverser interlock, shutdown
    -- gate, licence, derailment) is inside RR_Ride.control.
    -- On the press tick repeatDue ARMS the clock (and answers false) -- before the step,
    -- so a first press that changes nothing (it started the diesel, it hit the
    -- interlock) can stop the repeat it has just armed.
    local t = nowMs()
    if ed.notchUp.pressed then
        RR.JoyMap.repeatDue(rep, "notchUp", ed.notchUp, t)
        notch(e, "up", "notchUp", true)
    elseif RR.JoyMap.repeatDue(rep, "notchUp", ed.notchUp, t) then
        notch(e, "up", "notchUp", false)
    end
    if ed.notchDown.pressed then
        RR.JoyMap.repeatDue(rep, "notchDown", ed.notchDown, t)
        notch(e, "down", "notchDown", true)
    elseif RR.JoyMap.repeatDue(rep, "notchDown", ed.notchDown, t) then
        notch(e, "down", "notchDown", false)
    end

    if ed.reverser.pressed then RR.Ride.control(e, "reverser") end

    -- The brake: HELD, as a car's B. A level, OR-ed into e.brakeInput by
    -- RR_Ride.brakeHeld in both game modes.
    e.brakePad = ed.brake.down and true or nil

    -- The cab radial: sleep, headlight, start/shut down, leave. Opened with the pad's
    -- own button so releasing it picks the highlighted slice -- vanilla's hold-and-pick
    -- gesture, and the reason CabMenu.show takes the button rather than assuming it.
    if ed.cabMenu.pressed and RR.CabMenu then
        local hideOn = btn(RR.JoyMap.get("cabMenu"))
        pcall(function() RR.CabMenu.show(e, hideOn) end)
    end

    -- Horn: HELD. We only carry the flag; RR_Sound owns start and stop.
    hornDown = ed.horn.down and true or false

    if ed.bell.pressed and RR.Sound then
        pcall(function() RR.Sound.toggleBell() end)
    end
end

--------------------------------------------------------------------------
-- The DPad wheels. Wrapped, not replaced: every direction we have NOT bound keeps
-- its vanilla wheel even in the cab (a player who moves the cab menu off DPad-right
-- gets the map wheel back there, which is what he asked for by unbinding it), and
-- off the loco nothing changes at all -- except the one thing that was broken.
--
-- Patched on OnGameStart rather than at load, for the reason RR_CabMenu documents:
-- the vanilla globals may not exist yet when a mod file runs.
--------------------------------------------------------------------------
local function isOurAnimal(a)
    if not a then return false end
    local t
    pcall(function() t = a:getAnimalType() end)
    if type(t) ~= "string" then return false end
    return t:sub(1, 3) == "rr_"
end

-- swallow(dir, isRadialDir): should this DPad press be OURS this tick?
--   seated  -- yes, if RR_JoyMap has that direction bound (our tick poll acts on it)
--   on foot -- yes for the ONE direction that opens vanilla's radial, and only when
--              the "useable animal" it would open on is one of ours. Same test, same
--              reason and the same shape as RR_CabMenu's on-foot branch. The other
--              three keep their wheels on foot: swallowing the map wheel because a
--              locomotive happens to be parked nearby would be our bug, not a fix.
local function swallow(dir, isRadialDir)
    if blocked() then return false end
    if RR.Ride and RR.Ride.current then
        return RR.JoyMap.actionOn(dir) ~= nil
    end
    if not isRadialDir then return false end
    local p = getPlayer()
    if not p or p:isDead() then return false end
    local a
    pcall(function() a = p:getUseableAnimal() end)
    return isOurAnimal(a)
end

local function patchWheels()
    -- Resolve the enum first and OUTSIDE the stand-down test: report() has to be able
    -- to answer "is this button name even real" on a client where the mod is off.
    resolveButtons()
    if blocked() then return end                       -- stood down: the DPad stays vanilla's
    if not ISDPadWheels or ISDPadWheels.rrPatched then return end

    local dirs = {
        onDisplayUp    = "DPadUp",
        onDisplayDown  = "DPadDown",
        onDisplayLeft  = "DPadLeft",
        onDisplayRight = "DPadRight",
    }
    for fn, dir in pairs(dirs) do
        local vanilla = ISDPadWheels[fn]
        if vanilla then
            ISDPadWheels[fn] = function(joypadData)
                -- Only the UP wheel has an on-foot case: it is the one that falls
                -- through to the livestock radial. Down/left/right are the emote,
                -- weapon and map wheels, which have no business with our animals.
                if swallow(dir, dir == "DPadUp") then return end
                return vanilla(joypadData)
            end
        end
    end
    ISDPadWheels.rrPatched = true
    print("[Railroader] RR_RideJoypad: DPad wheels wrapped (cab controls + the livestock-radial fix)")
end
Events.OnGameStart.Add(patchWheels)

--------------------------------------------------------------------------
-- The B prompts. B is the brake (RR_JoyMap), and vanilla also hangs two PROMPTS on it --
-- ClimbThrough and SmashWindow -- which ISButtonPrompt offers whenever a window is in
-- front of the player and getIgnoreMovement() is false (ISButtonPrompt:703, :765). We
-- set BlockMovement, not IgnoreMovement, so a driver braking beside a building would be
-- offered a climb through its window. While he is seated those two answer nothing, and
-- the driver is shown vanilla's own "Apply brakes" prompt (IGUI_VehicleApplyBrakes) --
-- what a car's driver sees on B -- when the brake really is on B.
--
-- Wrapped, never replaced: on foot every one of them is vanilla's, untouched.
--------------------------------------------------------------------------
local function brakeOnB()
    for _, b in ipairs(RR.JoyMap.buttonsOf("brake")) do
        if b == "B" then return true end
    end
    return false
end

local function patchPrompts()
    if blocked() then return end
    if not ISButtonPrompt or ISButtonPrompt.rrBPatched then return end
    local seated = function() return RR.Ride and RR.Ride.current ~= nil end

    local vClimb = ISButtonPrompt.getBestClimbThroughButtonAction
    if vClimb then
        ISButtonPrompt.getBestClimbThroughButtonAction = function(self, dir)
            if seated() then return end
            return vClimb(self, dir)
        end
    end
    local vSmash = ISButtonPrompt.getBestSmashWindowButtonAction
    if vSmash then
        ISButtonPrompt.getBestSmashWindowButtonAction = function(self, dir)
            if seated() then return end
            return vSmash(self, dir)
        end
    end
    local vBrakes = ISButtonPrompt.getBestApplyBrakesButtonAction
    ISButtonPrompt.getBestApplyBrakesButtonAction = function(self, dir)
        local e = RR.Ride and RR.Ride.current
        if e then
            local driver = true
            if RR.Ride.isDriverOf then driver = RR.Ride.isDriverOf(e) == true end
            if driver and brakeOnB() and CharacterJoypadButtonBinding and self.setButtonBindingPrompt then
                self:setButtonBindingPrompt(CharacterJoypadButtonBinding.Brakes,
                                            getText("IGUI_VehicleApplyBrakes"))
            end
            return
        end
        if vBrakes then return vBrakes(self, dir) end
    end
    ISButtonPrompt.rrBPatched = true
    print("[Railroader] RR_RideJoypad: B prompts wrapped (no window climb from the cab; B = brake)")
end
Events.OnGameStart.Add(patchPrompts)
Events.OnTick.Add(onTick)

-- Exposed for tests/harness_joypad.lua, which stands a fake pad, a fake seat and a
-- fake ISDPadWheels around this file and steps the tick by hand. It is the only way
-- anything here gets exercised before someone with a controller runs it, so the two
-- entry points the harness needs are exported rather than left local. Also a usable
-- console probe: RR.RideJoypad._tick() runs exactly one input frame.
Joy._tick         = onTick
Joy._patchWheels  = patchWheels
Joy._patchPrompts = patchPrompts

--------------------------------------------------------------------------
-- report(): the console answer to "what does my controller do in this cab", and the
-- first thing to ask for in a bug report from a pad. Not gated -- a console helper
-- cannot be hit by accident, and this is how a tester tells "no pad detected" apart
-- from "the layout is wrong".
--------------------------------------------------------------------------
function Joy.report()
    print("---- Railroader / joypad ----")
    -- NAME THE MODE, not just the answer. This line read `true` on every dedicated server
    -- for three weeks -- which IS defect (BG) in one word -- and the section is registered
    -- in RR.Report.all(), so the instrument existed, was asked for in the bug-report
    -- template, and was never read. `lc` in (R) and the sim-freeze counter in (BD) again.
    print("mod stood down (MP guard): " .. tostring(blocked())
          .. (RR.MPClient and "   [netcode present: a connected client RUNS the cab]"
                           or "   [solo / co-op host]"))
    local id = Joy.padId()
    print("joypad bind: " .. (id and tostring(id) or "none (keyboard)"))
    print("seated in a cab: " .. tostring((RR.Ride and RR.Ride.current) ~= nil))
    print("a UI holds the pad: " .. tostring(uiHasPad()))
    print("wheels wrapped: " .. tostring(ISDPadWheels and ISDPadWheels.rrPatched == true)
          .. "   B prompts wrapped: " .. tostring(ISButtonPrompt and ISButtonPrompt.rrBPatched == true))
    -- The triggers are read through two globals, not the enum; say whether they are here
    -- and what they read NOW, so "the trigger does nothing" is one line to settle.
    local lt, rt = "?", "?"
    if id and isJoypadLTPressed ~= nil then
        local o1, v1 = pcall(isJoypadLTPressed, id); lt = o1 and tostring(v1) or "threw"
        local o2, v2 = pcall(isJoypadRTPressed, id); rt = o2 and tostring(v2) or "threw"
    end
    print("triggers: globals " .. ((isJoypadLTPressed ~= nil) and "present" or "MISSING")
          .. "   LT pressed=" .. lt .. "  RT pressed=" .. rt
          .. string.format("   repeat: first %d ms, then every %d ms",
                           RR.JoyMap.REPEAT_FIRST_MS, RR.JoyMap.REPEAT_MS))
    local e = RR.Ride and RR.Ride.current
    print("brake from the pad now: " .. tostring(e and e.brakePad == true))
    for _, line in ipairs(RR.JoyMap.lines()) do print("  " .. line) end
    print("rebind: RR.JoyMap.set(\"brake\", \"RightStick\")   reset: RR.JoyMap.reset()")
    print("-----------------------------")
end

print("[Railroader] RR_RideJoypad.lua: loaded OK (cab controls on a controller -- RR.RideJoypad.report())")

return Joy
