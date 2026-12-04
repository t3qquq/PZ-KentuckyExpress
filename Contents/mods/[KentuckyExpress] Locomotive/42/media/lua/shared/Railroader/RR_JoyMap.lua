--***********************************************************************
-- Railroader / RR_JoyMap  -- WHICH PAD BUTTON DOES WHAT IN THE CAB, and nothing else.
--
-- Task 2.H step 2 (owner, 2026-08-07, reversing the "document the limit" decision of
-- 2026-08-05). The driving controls were raw Keyboard.KEY_*, so a Steam Deck player
-- could board the 800, sit in her, shelter in her and get out again -- but not move
-- her. This module is the half of the fix that can be TESTED WITHOUT A CONTROLLER:
-- the mapping table, the rebinding rules, the edge/hold bookkeeping and the throttle's
-- hold-to-repeat are pure, so the suite exercises them; RR_RideJoypad does the polling
-- and the engine calls.
--
-- WHY A TABLE AND NOT SEVEN CONSTANTS: the layout is the part a player has an opinion
-- about, and a guess baked into `if button == X` needs a rebuild to correct. Every
-- action is one console line from moving -- RR.JoyMap.set("brake", "RightStick").
--
-- =====================================================================
-- THE LAYOUT IS A CAR'S (owner, 2026-09-22) -- AND THE REASON IT WAS NOT, WAS WRONG.
-- =====================================================================
-- The first layout (2026-08-07) kept the triggers and B off the cab on one argument:
-- "vanilla reads the pad in Java, CharacterInputComponent:360-368 asks Melee/Attack
-- every tick, IsoPlayer:3959-3960 turns that into a swing, and setBlockMovement does
-- NOT gate it". The last clause is false. Lines 3959-3960 are INSIDE
-- IsoPlayer.UpdateInputState, and its only call site is guarded
-- `if (!this.isBlockMovement() && !this.isNpc())` (IsoPlayer:2335-2342) -- READ IN THE
-- LIVE JAR too, not only the decompile: updateInternal2 bytecode 1505
-- `isBlockMovement(); ifne` jumps past the invokevirtual of UpdateInputState. Melee
-- (LeftTrigger), Attack and PrecisionAim (RightTrigger) and Aim (RightStick) are all
-- read there, so for a seated driver -- setBlockMovement(true), RR_Ride:663, re-asserted
-- every frame -- the triggers do nothing vanilla. The other swing path,
-- attackWhileInVehicle, wants getVehicle(), which ours never is. The first real
-- controller pass agreed (SmokieyGrub, 2026-09-20: "no overlapping commands"), and two
-- players asked for a car's layout (him, and server admin localhost_ru).
--
-- So it IS a car's, taken from CarController.java:937-946: RT is the throttle, B is the
-- brake and it is HELD. What does not carry over is the car's LT = reverse: a car has
-- no reverser, ours does, so LT closes the throttle and the direction stays on the
-- reverser (DPad-left). The DPad keeps up/down as a second way to notch, because the
-- players who already learnt it should not lose it.
--
-- LOOKING AROUND, as on foot (owner, 2026-09-22 -- SmokieyGrub: "the ability to look
-- around ... is not possible on controller"). The RIGHT STICK turns the driver's gaze
-- (his facing and vision cone, what the right mouse button does from the keyboard), and
-- RB + the right stick pans the CAMERA -- which is not ours to choose: PlayerCamera's
-- joypad branch pans only while `player.isAiming() && isRBPressed(bind)`, off the aiming
-- axis x 1500 (PlayerCamera.java, the `isJoypad` branch), and PlayerCamera is not exposed
-- to Lua, so vanilla's own gesture is the only door. RR_Ride sets isAiming while the stick
-- is out; the engine does the pan. That is why the bell left RB for the right-stick CLICK,
-- which the brake had vacated.
--
-- THE TRIGGERS ARE AXES, NOT JoypadButton CONSTANTS. They are read through the Lua
-- globals isJoypadRTPressed / isJoypadLTPressed (LuaManager.GlobalObject, present in the
-- live jar; vanilla calls them from ISWorldMap / ISMap / FishingUtils), which answer
-- JoypadManager.isRTPressed -- `getRTValue() > 0.7F` (JoypadManager:701-706) -- the SAME
-- threshold a car's throttle uses. So "RightTrigger" / "LeftTrigger" below are our own
-- names, resolved by RR_RideJoypad, not enum lookups.
--
-- B CARRIES MORE THAN THE BRAKE IN VANILLA (CharacterJoypadButtonBinding defaults:
-- CancelAction, ClosePanel, ClimbThrough, SmashWindow, Brakes -- all B):
--   * ClimbThrough / SmashWindow are PROMPTS offered by ISButtonPrompt and gated only on
--     getIgnoreMovement() (ISButtonPrompt:703, :765) -- which we do NOT set, we set
--     BlockMovement. So beside a window a seated driver pressing B for the brake would be
--     offered a climb-through. RR_RideJoypad takes those two prompts away while seated
--     (and puts vanilla's own "Apply brakes" prompt there instead, as a car does).
--   * CancelAction stops a running timed action. A car's B does the same, so a driver
--     braking while he reads stops reading -- vanilla's behaviour, kept.
--
-- The bindings could be rewritten from Lua (CharacterJoypadButtonBinding:setBinding is
-- @UsedFromLua) and that is still exactly what we do NOT do: it is global and survives
-- our own file, and one exception between "unbind while seated" and "restore on step-off"
-- breaks the player's pad for everything until he restarts. Nothing above needs it.
--
-- RISK, per button, what report() and set() go by:
--   "free"   -- the DPad. Dispatched in LUA (ISDPadWheels.onDisplay*, JoyPadSetup:691-820),
--               so RR_RideJoypad wraps it and the vanilla wheel does not open while seated.
--   "shared" -- vanilla still owns the button, but while seated what it does is inert
--               (the triggers, Sprint on the right-stick click, Crouch), needs a weapon
--               (the bumpers: RackFirearm / ReloadWeapon), or is taken care of (B's two
--               window prompts). Usable, with the caveat written down.
--   "taken"  -- A, X, Y, Back, Start, Guide. A is Interact (how the pad boards and leaves
--               our cab), X is InteractOptions (our context menus), Y the inventory. Nothing
--               may be bound here without force.
--
-- Pure: no engine calls, no globals but RR. Everything the engine touches is in
-- client/Railroader/RR_RideJoypad.lua.
--***********************************************************************

RR = RR or {}

local JoyMap = {}

--------------------------------------------------------------------------
-- The buttons. All but the two triggers are the ENUM CONSTANT NAMES of
-- zombie/input/JoypadButton (@UsedFromLua, indexed by exactly these names:
-- JoypadButton[name]:isDown(joypadBind)); keep the spelling identical to the Java or the
-- lookup silently yields nil. Vanilla's own `Joypad` table (JoyPadSetup:13-28) renames
-- them -- do not copy names from there. "LeftTrigger" / "RightTrigger" are OURS (see the
-- header): the triggers are axes and are read another way.
--------------------------------------------------------------------------
JoyMap.BUTTONS = {
    "A", "B", "X", "Y",
    "LeftStick", "RightStick",
    "LeftBump", "RightBump",
    "Back", "Start", "Guide",
    "DPadLeft", "DPadRight", "DPadUp", "DPadDown",
    "LeftTrigger", "RightTrigger",
}

-- The two that are not JoypadButton constants.
JoyMap.TRIGGERS = { LeftTrigger = true, RightTrigger = true }

-- risk -> see the header. Only "free" and "shared" may carry a default binding.
JoyMap.RISK = {
    DPadUp = "free", DPadDown = "free", DPadLeft = "free", DPadRight = "free",
    RightStick = "shared", LeftStick = "shared",
    LeftBump = "shared", RightBump = "shared",
    LeftTrigger = "shared", RightTrigger = "shared",
    B = "shared",
    A = "taken", X = "taken", Y = "taken",
    Back = "taken", Start = "taken", Guide = "taken",
}

-- What vanilla does with the button anyway, so RR.JoyMap.report() can tell a tester
-- what he is trading away before he moves something. Straight out of
-- CharacterJoypadButtonBinding (the enum's own default bindings) and ISDPadWheels.
JoyMap.VANILLA = {
    A            = "Interact (boards/leaves our cab)",
    B            = "CancelAction (stops a timed action, as in a car), ClosePanel; "
                   .. "ClimbThrough/SmashWindow prompts -- taken away while seated",
    X            = "InteractOptions (opens our context menus), Loot",
    Y            = "Inventory",
    LeftStick    = "Crouch",
    RightStick   = "Sprint, Aim (both skipped while seated -- setBlockMovement)",
    LeftBump     = "RackFirearm, ManualFloorAtk (both need a weapon/target)",
    RightBump    = "ReloadWeapon (needs a firearm); with the right stick out it pans the "
                   .. "camera -- vanilla's look gesture, kept free in the cab for that",
    LeftTrigger  = "Melee (skipped while seated -- setBlockMovement gates UpdateInputState)",
    RightTrigger = "Attack, PrecisionAim (skipped while seated -- same gate)",
    Back         = "game menus",
    Start        = "game menus",
    Guide        = "system",
    DPadUp       = "vehicle/animal radial menu",
    DPadDown     = "emote radial menu",
    DPadLeft     = "weapon + light wheel",
    DPadRight    = "map + zone wheel",
}

--------------------------------------------------------------------------
-- The actions. Order is the order RR.JoyMap.report() prints them, which is the order a
-- driver needs them in.
--
--   kind = "press"  -- acts once on the DOWN edge (a reverser step, the bell).
--   kind = "repeat" -- acts on the down edge, then again every REPEAT_MS while held,
--                      as a car's throttle is held. RR_RideJoypad decides whether a
--                      repeat may fire (repeatAllowed) -- a repeat only ever MOVES A
--                      NOTCH, it never starts or shuts down the diesel.
--   kind = "hold"   -- acts while the button is down and stops when it is released
--                      (the horn; the brake, as a car's B brake is).
--
-- `default` is a LIST: an action may sit on more than one button (the throttle is on a
-- trigger AND the DPad). No button carries two actions.
--------------------------------------------------------------------------
JoyMap.ACTIONS = {
    { id = "notchUp",   kind = "repeat", default = { "RightTrigger", "DPadUp" },
      key = "W",     label = "Throttle up / start the diesel" },
    { id = "notchDown", kind = "repeat", default = { "LeftTrigger", "DPadDown" },
      key = "S",     label = "Throttle down / shut down" },
    { id = "reverser",  kind = "press",  default = { "DPadLeft" },
      key = "R",     label = "Reverser  N - FORWARD - REVERSE" },
    { id = "brake",     kind = "hold",   default = { "B" },
      key = "Space", label = "Air brake" },
    { id = "cabMenu",   kind = "press",  default = { "DPadRight" },
      key = "V",     label = "Cab menu: sleep, headlight, leave" },
    { id = "horn",      kind = "hold",   default = { "LeftBump" },
      key = "Q",     label = "Horn" },
    { id = "bell",      kind = "press",  default = { "RightStick" },
      key = "L",     label = "Bell" },
}

--------------------------------------------------------------------------
-- The throttle's hold-to-repeat, in REAL milliseconds -- never a count of ticks: a
-- tick is one rendered frame and its length is the player's framerate cap (defect
-- (BH)). 0 -> Run 8 held is 0.45 + 7 x 0.30 = 2.55 s.
--------------------------------------------------------------------------
JoyMap.REPEAT_FIRST_MS = 450
JoyMap.REPEAT_MS       = 300
JoyMap.NOTCH_MAX       = 8

--------------------------------------------------------------------------
-- Lookups. Kept as functions rather than exposed tables so the binding state has
-- exactly one owner and a typo cannot half-write it.
--------------------------------------------------------------------------
function JoyMap.isButton(name)
    if type(name) ~= "string" then return false end
    for _, b in ipairs(JoyMap.BUTTONS) do
        if b == name then return true end
    end
    return false
end

function JoyMap.isTrigger(name)
    return JoyMap.TRIGGERS[name] == true
end

function JoyMap.action(id)
    for _, a in ipairs(JoyMap.ACTIONS) do
        if a.id == id then return a end
    end
    return nil
end

function JoyMap.risk(button)
    return JoyMap.RISK[button] or "unknown"
end

JoyMap.binding = {}   -- id -> list of button names (possibly empty = unbound)

local function copyList(t)
    local out = {}
    for i, v in ipairs(t or {}) do out[i] = v end
    return out
end

function JoyMap.reset()
    JoyMap.binding = {}
    for _, a in ipairs(JoyMap.ACTIONS) do
        JoyMap.binding[a.id] = copyList(a.default)
    end
    return JoyMap.binding
end

JoyMap.reset()

-- buttonsOf(id): every button the action sits on (a list; empty when unbound).
function JoyMap.buttonsOf(id)
    return JoyMap.binding[id] or {}
end

-- get(id): the FIRST button the action sits on, or nil when it is unbound -- the one to
-- name in a single line of text.
function JoyMap.get(id)
    local list = JoyMap.binding[id]
    return list and list[1] or nil
end

-- actionOn(button): which action owns this button right now, or nil. This is what the
-- DPad wrappers ask before swallowing a press -- an unbound direction must keep its
-- vanilla wheel, even in the cab.
function JoyMap.actionOn(button)
    for _, a in ipairs(JoyMap.ACTIONS) do
        for _, b in ipairs(JoyMap.binding[a.id] or {}) do
            if b == button then return a.id end
        end
    end
    return nil
end

--------------------------------------------------------------------------
-- set(id, button [, force]): rebind. `button` is one name or a list of names; nil /
-- "none" / "off" unbinds. The new list REPLACES the old one. Returns ok, message -- the
-- message is for the console and always non-nil, because a silent refusal in a debug
-- helper is worse than no helper. Nothing is written unless every button passes.
--------------------------------------------------------------------------
function JoyMap.set(id, button, force)
    local a = JoyMap.action(id)
    if not a then
        return false, "no such action: " .. tostring(id)
    end
    if button == nil or button == "none" or button == "off" then
        JoyMap.binding[id] = {}
        return true, id .. " unbound"
    end
    local list = (type(button) == "table") and button or { button }
    if #list == 0 then
        return false, "no button given"
    end
    local notes = {}
    for _, b in ipairs(list) do
        if not JoyMap.isButton(b) then
            return false, "no such button: " .. tostring(b) .. " (see RR.JoyMap.BUTTONS)"
        end
        local risk = JoyMap.risk(b)
        if risk == "taken" and not force then
            return false, b .. " is spoken for by vanilla -- "
                .. (JoyMap.VANILLA[b] or "?")
                .. ". Pass true as the third argument to take it anyway."
        end
        local held = JoyMap.actionOn(b)
        if held and held ~= id then
            return false, b .. " is already the " .. held .. " control -- unbind that first"
        end
        if risk == "shared" then
            notes[#notes + 1] = "  (" .. b .. ", vanilla also: " .. (JoyMap.VANILLA[b] or "?") .. ")"
        elseif risk == "taken" then
            notes[#notes + 1] = "  (" .. b .. " FORCED over vanilla: " .. (JoyMap.VANILLA[b] or "?") .. ")"
        end
    end
    JoyMap.binding[id] = copyList(list)
    return true, id .. " -> " .. table.concat(list, "+") .. table.concat(notes, "")
end

--------------------------------------------------------------------------
-- edges(prev, now): the whole of our input bookkeeping, and the reason it is here rather
-- than in the client file -- it is where an off-by-one costs you a runaway throttle, and
-- it is testable without a controller.
--
-- prev/now are button-name -> boolean maps (a missing key reads as false, so the caller
-- may poll only the buttons that are bound). An action is down when ANY of its buttons
-- is. The result is action-id keyed:
--   .down     -- the action is down THIS tick   (hold actions ride this)
--   .pressed  -- it went down between the ticks (press / repeat actions ride this)
--   .released -- it came up between the ticks   (the horn stops on this)
-- An unbound action appears with all three false, so callers never nil-check.
--------------------------------------------------------------------------
local function anyDown(map, list)
    for _, b in ipairs(list) do
        if map[b] == true then return true end
    end
    return false
end

function JoyMap.edges(prev, now)
    prev = prev or {}
    now  = now  or {}
    local out = {}
    for _, a in ipairs(JoyMap.ACTIONS) do
        local list    = JoyMap.binding[a.id] or {}
        local wasDown = anyDown(prev, list)
        local isDown  = anyDown(now, list)
        out[a.id] = {
            down     = isDown,
            pressed  = isDown and not wasDown,
            released = wasDown and not isDown,
        }
    end
    return out
end

-- buttonsInUse(): the button names to poll this tick -- every button any action sits on.
function JoyMap.buttonsInUse()
    local t = {}
    for _, a in ipairs(JoyMap.ACTIONS) do
        for _, b in ipairs(JoyMap.binding[a.id] or {}) do t[#t + 1] = b end
    end
    return t
end

--------------------------------------------------------------------------
-- The repeat. `rs` is the caller's table (one per pad), `edge` is edges()[id].
--   repeatDue(rs, id, edge, nowMs) -> true when a REPEAT is due this tick. The first
--       press is NOT a repeat (the caller acts on edge.pressed itself); it arms the
--       clock. Letting go disarms it.
--   repeatStop(rs, id) -- stop repeating until the button is let go and pressed again.
--       The caller calls it when a fire changed nothing, so a held trigger never keeps
--       re-asking a refusal (the reverser interlock, a passenger's seat, Run 8).
--------------------------------------------------------------------------
function JoyMap.repeatDue(rs, id, edge, nowMs)
    if not (rs and edge and nowMs) then return false end
    if not edge.down then rs[id] = nil; return false end
    if edge.pressed then
        rs[id] = { nextMs = nowMs + JoyMap.REPEAT_FIRST_MS, alive = true }
        return false
    end
    local s = rs[id]
    if not (s and s.alive) then return false end
    if nowMs >= s.nextMs then
        s.nextMs = nowMs + JoyMap.REPEAT_MS
        return true
    end
    return false
end

function JoyMap.repeatStop(rs, id)
    if rs and rs[id] then rs[id].alive = false end
end

--------------------------------------------------------------------------
-- lookDir(ax, ay): the right stick's SCREEN direction (x right, y DOWN -- the aiming
-- axis PlayerCamera uses as a screen offset as-is) turned into a unit WORLD direction, or
-- nil inside LOOK_DEADZONE. The iso projection puts a world step (1,0) at screen (1, 0.5)
-- and (0,1) at (-1, 0.5), so screen (sx, sy) is world ((sx + 2sy)/2, (2sy - sx)/2).
--------------------------------------------------------------------------
JoyMap.LOOK_DEADZONE = 0.30

function JoyMap.lookDir(ax, ay)
    ax, ay = ax or 0, ay or 0
    if ax * ax + ay * ay < JoyMap.LOOK_DEADZONE * JoyMap.LOOK_DEADZONE then return nil end
    local wx, wy = (ax + 2 * ay) * 0.5, (2 * ay - ax) * 0.5
    local len = math.sqrt(wx * wx + wy * wy)
    if len < 1e-6 then return nil end
    return wx / len, wy / len
end

--------------------------------------------------------------------------
-- repeatAllowed(id, st): may a REPEAT of this action be sent to the cab? st =
-- { running = diesel running, throttle = notch }. A repeat moves a notch and nothing
-- else, because the same key on its first press is also the starter (up, diesel off)
-- and the shutdown (down, notch 0 at a stand) -- and a trigger held through the moment
-- she comes to rest must never shut the diesel down (defects (AW)/(AZ): a shutdown is
-- something the driver MEANS).
--------------------------------------------------------------------------
function JoyMap.repeatAllowed(id, st)
    st = st or {}
    local n = st.throttle or 0
    if not st.running then return false end
    if id == "notchUp"   then return n < JoyMap.NOTCH_MAX end
    if id == "notchDown" then return n > 0 end
    return false
end

--------------------------------------------------------------------------
-- lines(): the console report and the "what does this pad do" answer, as plain strings
-- so the suite can read them. RR_RideJoypad prints them.
--------------------------------------------------------------------------
function JoyMap.lines()
    local out = {}
    for _, a in ipairs(JoyMap.ACTIONS) do
        local list = JoyMap.binding[a.id] or {}
        local kind = (a.kind == "hold") and " (hold)"
                  or (a.kind == "repeat") and " (hold=repeat)" or ""
        local where = (#list > 0) and table.concat(list, "+") or "-- unbound"
        out[#out + 1] = string.format("%-10s %-22s%-15s %s  [keyboard: %s]",
            a.id, where, kind, a.label, a.key)
    end
    return out
end

RR.JoyMap = JoyMap

return JoyMap
