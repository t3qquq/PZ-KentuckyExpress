--***********************************************************************
-- Railroader / RR_BoardMenu  -- ways into the cab that are NOT the E key
-- (player report, Steam Deck, 2026-08-05: "im on steam deck n there no way to get
-- into it if u could add a option to where u can get in like car or could u add it
-- in a action like as if you was to build n sit?")
--
-- THE PROBLEM: boarding was a raw keyboard scancode and nothing else --
-- Keyboard.KEY_E in RR_Ride.onKeyDown. A player on a controller never sends one, so
-- for him the locomotive had no door at all: he could walk up to it, right-click it
-- (nothing), press every button on the pad (nothing). A car does not behave that
-- way, and he said so.
--
-- TWO WAYS IN, both of them the vanilla channels a car already uses:
--
--   1. THE WORLD CONTEXT MENU -- "Climb into the cab" / "Leave the cab". Reached with
--      the mouse (right-click near the loco) AND with a controller: the interact
--      button builds the very same menu out of the player's own square plus the three
--      in front of him (ISButtonPrompt:interact -> getInteractOptionsButtonObjects
--      -> ISContextManager.createWorldMenu). For that path the handler MUST answer
--      the TEST call -- ISWorldObjectContextMenu.setTest() -- because the prompt only
--      opens a menu when some handler says it has something to add
--      (ISWorldObjectContextMenu.createMenu:216, and the comment at :122 says so in
--      as many words: "This is for controller users").
--
--   2. THE ON-SCREEN INTERACT PROMPT -- the same button, and the same wording, that a
--      car gets when you stand at its door. ISButtonPrompt:getBestInteractButtonAction
--      is Lua, and its FIRST act is exactly this special case for a vehicle
--      (:442-446: in one => "Exit"). We wrap it: seated in our cab, the prompt is
--      "Leave the cab"; on foot within reach of the hull it is "Climb into the cab" --
--      but ONLY if vanilla found nothing else to offer, so we never steal a door, a
--      window or a corpse from under the player's thumb.
--
-- REACH IS RR_Ride.MOUNT_REACH, THE SAME TWO TILES THE E KEY USES, measured off the
-- DRAWN HULL (RR.Body.hullDistance), never a radius from the loco's centre -- the body
-- is ~15 tiles long, so a centre radius cannot mean the same thing at the cab door and
-- off the nose. The offer and the key therefore always agree.
--
-- NO WALK-TO, on purpose. Vanilla's "walk over and get in" leans on a parked object
-- with a fixed door square; ours is a 15-tile body that may be rolling, whose cab end
-- swaps with the reverser, and whose footprint is a chord of the rails recomputed every
-- tick. Pathing to a moving target and boarding at the end of it is a mechanic, not a
-- menu entry -- so the entry appears when you are already standing at her, which is
-- what E has always required.
--
-- The ANIMAL path (right-clicking one of our own animals: the rr_loco body itself, or one
-- of the two rr_truck entities standing at its ends since Task 3.C) comes in through
-- RR_AnimalMenuFilter, the same hook RR_RerailMenu uses -- with the same de-dupe, because
-- both paths can fire for one click.
--
-- ==== MULTIPLAYER (merge step M5) ====
--
-- Two things had to change and the second one was a real defect.
--
-- 1. THE GUARD IS RELAXED, the same way M3 relaxed the four menus. `RR.MP.blocked()` reads
--    true on a connected client the moment the netcode exists, and that is what stands the
--    LEGACY singleplayer paths down -- but a door is not a legacy path. Withholding it
--    would leave a multiplayer player with no way into the cab but the E key, which is the
--    whole defect this file was opened to fix, one mode along.
--
-- 2. BOTH ENTRY POINTS SEATED THE PLAYER LOCALLY. `doBoard` called RR_Ride.mountRecord
--    directly -- the function that takes the seat -- while the server owns seats
--    (RR_ServerTrain: e.driver / e.passengers, CONTROL_RANGE, the seat pin). On a client
--    that produced a seat nobody else knew about: the controls would be refused
--    ("not the driver"), the body would be dragged wherever the server pleased, and
--    stepping off would send a release for a seat that was never taken. Both now go
--    through `RR_Ride.board`, which asks in multiplayer and seats in solo -- one function
--    owning "become a passenger of this record", the same shape Task 2.H gave the controls.
--
-- WHAT THE ENTRY SAYS depends on what the server will actually give: the driver's seat if
-- it is free, otherwise the lowest free passenger seat (1..MAX_PASSENGERS = 5). The
-- snapshot already carries `driver`, so the label can be honest without asking anybody --
-- a player who clicks "Climb into the cab" and finds himself riding on the walkway with
-- dead controls has been told the wrong thing by us, not by the server.
--
-- Gated on RR_MP everywhere else: with the mod genuinely stood down (no netcode, blocked)
-- it offers nothing.
--***********************************************************************

print("[Railroader] RR_BoardMenu.lua: loading...")

local BoardMenu = {}

--------------------------------------------------------------------------
-- txt(key, fallback): getText echoes the key back when a string is missing, so every
-- label falls back to readable English instead of "IGUI_RR_...". (Same helper as
-- RR_CabMenu / RR_RerailMenu -- one string is not worth a shared module.)
--------------------------------------------------------------------------
local function txt(key, fallback)
    local s = key
    pcall(function() s = getText(key) end)
    if not s or s == "" or s == key then return fallback or key end
    return s
end

-- M3's relaxation, applied here for the reason in the header: `blocked()` is true on a
-- connected client, and the way into the cab is not one of the legacy paths that is meant
-- to stand down. Solo and the co-op host read exactly as before -- RR.MPClient is nil there.
local function blocked()
    if RR.MPClient then return false end
    return (RR.MP and RR.MP.blocked()) and true or false
end

--------------------------------------------------------------------------
-- boardOffers(rec): the seats this player may ASK for, as { label, role } rows in the
-- order they go on the menu.
--
-- SINGLEPLAYER GETS EXACTLY ONE ROW, and no `role` with it: there is one seat, so a
-- choice would be a menu that always has the same answer. The whole of this function
-- below the first return is multiplayer's.
--
-- There, the server gives the driver's seat if it is free and the lowest free PASSENGER
-- seat otherwise (1..MAX_PASSENGERS), and both are worth asking for -- a player may well
-- want to ride while his mate drives. So:
--
--   controls free  -> "Climb into the cab" (the controls) AND "Ride along" (the walkway)
--   controls taken -> "Ride along" alone
--
-- The taken seat is not shown greyed (owner, 2026-08-15): a row that can only be refused
-- is a row that has to explain itself, and the entry that IS available already says what
-- is going on by being the only one there.
--
-- `rec.driver` comes straight off the snapshot, so this costs nothing -- but it is up to
-- one broadcast interval old, which is why the server refuses a stale "driver" request
-- rather than trusting the menu that produced it.
--------------------------------------------------------------------------
-- THE LABELS NAME THE PLACE, and that is the whole point of them (owner, 2026-08-17,
-- after the MP beta). They used to read "Climb into the cab" and "Ride along on the
-- locomotive", which say where you GO and not where you END UP -- from those two lines
-- a player cannot tell which one puts him at the controls, and defect (I) was people
-- not knowing which seat they were in. They now say it outright.
--
-- ONLY THE DRIVER'S PLACE IS CALLED A SEAT, and that is a fact about the locomotive,
-- not a style choice (owner, 2026-08-17). A GP7 cab has TWO chairs -- the engineer's
-- and the fireman's -- while MAX_PASSENGERS is 5 and RR_Body.PASSENGER_SEATS puts them
-- at 1.2, 2.3 and 3.4 tiles back from the driver: one of those is plausibly the
-- fireman's chair and the rest are the cab FLOOR. So "seat" is a promise we cannot
-- keep for a passenger, in a cab a player may well climb into simply to sleep on the
-- floor out of the rain (Task 1.P) -- which is also why no passenger label says
-- "ride". The Russian "место" carries this correctly on its own; the English needed
-- the wording to avoid furniture, hence "get in" and "spot".
--
-- The fallbacks below must match Translate/EN word for word: they are what a player
-- with a missing string actually reads.
local function boardOffers(rec)
    if not RR.MPClient then
        return { { label = txt("IGUI_RR_BoardCab", "Sit in the driver's seat") } }
    end
    local driven = false
    if rec and rec.driver then
        local me
        pcall(function() me = getPlayer():getOnlineID() end)
        driven = (me == nil or rec.driver ~= me)
    end
    local out = {}
    if not driven then
        out[#out + 1] = { label = txt("IGUI_RR_BoardCab", "Sit in the driver's seat"),
                          role = "driver" }
    end
    out[#out + 1] = { label = txt("IGUI_RR_RideAlong", "Get in the cab as a passenger"),
                      role = "passenger" }
    return out
end

-- Asleep in the cab: no interaction at all, exactly as vanilla bails out of its own
-- prompt and menu handlers on isAsleep().
local function asleep()
    return (RR.Sleep and RR.Sleep.isAsleep()) and true or false
end

function BoardMenu.seated()
    return (RR.Ride and RR.Ride.current) or nil
end

-- The loco we could climb into from where we stand, plus the distance to her hull -- or
-- nil. WRAPPED IN pcall, unlike the E key's identical call, and the reason is worth the
-- closure: this runs inside a VANILLA per-frame callback (getBestInteractButtonAction,
-- once per button binding), and it reaches into a Java IsoAnimal that a chunk unload or a
-- despawn could have taken away. A throw there is not a missing menu entry -- it is an
-- error every frame, which is exactly the bug this file was opened to fix.
function BoardMenu.boardable()
    -- Task 3.H W2 (owner, 2026-11-01): where the walk runs, the only way into her cab is a DOOR --
    -- he stands on its landing on her walkway (RR_LocoWalkClient.doorTarget). The third value is the
    -- door. On a connected client (walking there is W7) the old reach off the hull stays.
    local W = RR.LocoWalkClient
    if W and W.walkable and W.walkable() then
        local rec, door
        pcall(function() rec, door = W.doorTarget(getPlayer()) end)
        if rec then return rec, 0, door end
        return nil
    end
    if not (RR.Ride and RR.Ride.nearestBoardable) then return nil end
    local rec, dist
    pcall(function() rec, dist = RR.Ride.nearestBoardable(RR.Ride.MOUNT_REACH or 2.0) end)
    return rec, dist
end

--------------------------------------------------------------------------
-- The two commands. Both go through RR_Ride.toggle's own halves, so the menu, the
-- controller prompt and the E key are one behaviour: leaving a ROLLING loco cuts the
-- throttle, sets the brake and steps off once she is at rest (requestDismount).
--------------------------------------------------------------------------
-- RR_Ride.board, never mountRecord: on a connected client the seat is the server's to
-- give, and this is a REQUEST. See the header, point 2 -- calling mountRecord here was a
-- real defect, not a shortcut.
function BoardMenu.doBoard(e, role)
    if not (e and RR.Ride and RR.Ride.board) then return end
    -- W2: in through the door he stands at -- remembered, so the default way out is the same door
    local W = RR.LocoWalkClient
    if W and W.walkable and W.walkable() and W.doorTarget then
        local rec, door = W.doorTarget(getPlayer())
        if rec == e then
            e._doorIn = door
            -- W3: and through it -- the door opens for the short bar and shuts behind him (RR_Ride.queueBoardBar)
            e._doorWant, e._doorWantAt = door, getTimestampMs and getTimestampMs() or 0
        end
    end
    RR.Ride.board(e, role)
end

function BoardMenu.doLeave(door)
    if RR.Ride and RR.Ride.requestDismount then RR.Ride.requestDismount(door) end
end

-- leaveOptions(): the ways out a menu lists -- the two doors where the walk runs (W2), else the one
-- "Leave the cab". { { label, door } }
function BoardMenu.leaveOptions()
    local W, LW = RR.LocoWalkClient, RR.LocoWalk
    local CM = RR.CabMenu
    if W and W.walkable and W.walkable() and LW and LW.DOOR_ORDER and CM and CM.DOOR_LABELS then
        local out = {}
        for _, d in ipairs(LW.DOOR_ORDER) do
            local l = CM.DOOR_LABELS[d]
            if l then out[#out + 1] = { label = txt(l[1], l[2]), door = d } end
        end
        if #out > 0 then return out end
    end
    return { { label = txt("IGUI_RR_LeaveCab", "Leave the cab") } }
end

-- Context-menu option shapes. ISContextMenu passes the option's param1 first, so the
-- world path (param1 = worldobjects) and the animal path (param1 = the record) need
-- their own entry points into the same call.
-- ISContextMenu passes the option's param1 first, so the world path (param1 =
-- worldobjects, param2 = the record) and the animal path (param1 = the record) need
-- their own entry points into the same call; `role` rides along as the last one.
function BoardMenu.onBoard(worldobjects, e, role)  BoardMenu.doBoard(e, role) end
function BoardMenu.onBoardTarget(e, role)          BoardMenu.doBoard(e, role) end
function BoardMenu.onLeave(worldobjects, door) BoardMenu.doLeave(door) end
function BoardMenu.onLeaveTarget(door)          BoardMenu.doLeave(door) end


--------------------------------------------------------------------------
-- showSeatMenu(rec) -> true if a CHOICE was put on screen, false if there is nothing
-- to choose between and the caller should just board.
--
-- THE E KEY ASKS WHICH SEAT (owner, 2026-08-17). Until now E sent a board request with
-- no seat named and took whatever the server gave -- the driver's seat if free, the
-- lowest passenger seat otherwise -- so the commonest way into the cab was the one way
-- that could not express an intention. Two players walking up together got whatever
-- order they happened to press in.
--
-- A RADIAL, and it is the same wheel V uses. Vanilla's own V outside a car offers
-- `IGUI_EnterVehicle` and opens a seat picker (ISVehicleMenu.lua:311); inside, the
-- same wheel offers `IGUI_SwitchSeat` (:85). So a wheel is where this game puts "which
-- seat", and ours is already built the same way (RR_CabMenu.show). Reusing it also
-- means one visual language for everything the locomotive offers.
--
-- ONE OFFER IS NOT A CHOICE. With the controls taken there is only the passenger seat,
-- and in SINGLEPLAYER there is only ever one row at all -- so E boards directly and
-- solo behaves exactly as it always has. A wheel with one slice would be friction
-- charged for nothing.
--------------------------------------------------------------------------
local TEX_SEAT = "media/ui/vehicles/vehicle_changeseats.png"   -- vanilla's own seat icon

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

-- addExtras(menu, entries): the RR.API menu entries as slices, shared with RR_CabMenu.
-- `icon` may be a texture path or a Texture; RR.API.selectEntry runs the addon's callback
-- in pcall.
function BoardMenu.onExtra(entry) if RR.API then RR.API.selectEntry(entry, getPlayer()) end end
function BoardMenu.addExtras(menu, entries)
    for _, x in ipairs(entries or {}) do
        local tex = x.icon
        if type(tex) == "string" then tex = getTexture(tex) end
        slice(menu, x.label, tex, BoardMenu.onExtra, x)
    end
end

function BoardMenu.showSeatMenu(rec)
    if not rec then return false end
    if asleep() then return false end
    local offers = boardOffers(rec)
    local p = getPlayer()
    if not p then return false end
    -- ADDON ENTRIES (RR.API.onBoardMenu, 2026-10-08). An addon with something to offer at
    -- her door opens the wheel even when there is only one seat; one with nothing to offer
    -- leaves E boarding in a single press, exactly as before.
    local extras = (RR.API and RR.API.menuEntries) and RR.API.menuEntries("board", rec, p) or {}
    if #offers < 2 and #extras == 0 then return false end   -- nothing to ask: let the caller board
    if #offers + #extras == 0 then return false end
    -- Paused: the same guard RR_CabMenu carries -- a radial that cannot be dismissed
    -- because nothing ticks is worse than no radial.
    local paused = false
    pcall(function()
        paused = UIManager.getSpeedControls() and UIManager.getSpeedControls():getCurrentGameSpeed() == 0
    end)
    if paused then return false end

    local num  = p:getPlayerNum()
    local menu = getPlayerRadialMenu(num)
    if not menu then return false end
    -- Second press closes it, exactly as vanilla's vehicle radial toggles (:284-290).
    -- Returning TRUE is what stops E falling through and boarding on the way out.
    if menu:isReallyVisible() then
        if menu.joyfocus then pcall(function() setJoypadFocus(num, nil) end) end
        menu:undisplay()
        return true
    end
    menu:clear()
    for _, o in ipairs(offers) do
        slice(menu, o.label, getTexture(TEX_SEAT), BoardMenu.onBoardTarget, rec, o.role)
    end
    BoardMenu.addExtras(menu, extras)
    menu:setX(getPlayerScreenLeft(num) + getPlayerScreenWidth(num) / 2 - menu:getWidth() / 2)
    menu:setY(getPlayerScreenTop(num) + getPlayerScreenHeight(num) / 2 - menu:getHeight() / 2)
    menu:addToUIManager()
    pcall(function() getSoundManager():playUISound("UIVehicleMenuOpen") end)
    return true
end

--------------------------------------------------------------------------
-- offered(context, label): is this entry already on the menu? The animal path runs
-- first and once PER clicked animal (the engine collects them from the 3x3, and the
-- hull is lined with collider segments), then the world path runs -- so without this
-- one right-click on the flank would sprout four identical entries.
--------------------------------------------------------------------------
local function offered(context, label)
    for i = 1, (context.numOptions or 1) - 1 do
        local o = context.options and context.options[i]
        if o and o.name == label then return true end
    end
    return false
end

--------------------------------------------------------------------------
-- OnFillWorldObjectContextMenu: (playerNum, context, worldobjects, test)
--
-- Anchored on where the PLAYER stands, not on which square was clicked. That is the
-- deliberate difference from RR_RerailMenu (which has to match a click against a
-- wreck): boarding is "can I reach the door from here", the click only says "I am
-- asking about the world in front of me". It is also what makes the controller path
-- work at all -- there is no cursor there, only the squares the survivor is facing.
--------------------------------------------------------------------------
function BoardMenu.OnFill(playerNum, context, worldobjects, test)
    if blocked() or asleep() then return end
    if RR.View and RR.View.menusOff and getSpecificPlayer and RR.View.menusOff(getSpecificPlayer(playerNum)) then return end  -- 3D crosshair: no menu of ours

    local e = BoardMenu.seated()
    if e then
        -- In the cab: every click is a click at the loco, so the way out is always here.
        if test then return ISWorldObjectContextMenu.setTest() end
        for _, o in ipairs(BoardMenu.leaveOptions()) do
            if not offered(context, o.label) then
                context:addOption(o.label, worldobjects, BoardMenu.onLeave, o.door)
            end
        end
        return
    end

    local rec = BoardMenu.boardable()
    if not rec then return end
    if test then return ISWorldObjectContextMenu.setTest() end
    for _, o in ipairs(boardOffers(rec)) do
        if not offered(context, o.label) then
            context:addOption(o.label, worldobjects, BoardMenu.onBoard, rec, o.role)
        end
    end
end

--------------------------------------------------------------------------
-- addForAnimal(playerNum, context, animal, test): the ANIMAL path -- called from
-- RR_AnimalMenuFilter at the point where it drops the vanilla livestock menu for one
-- of ours, i.e. when the click landed ON the locomotive (or on one of the invisible
-- collider segments lining her). The reach test is still the player's, so clicking a
-- loco from across the yard offers nothing.
--------------------------------------------------------------------------
function BoardMenu.addForAnimal(playerNum, context, animal, test)
    if blocked() or asleep() then return end
    if not context then return end

    if BoardMenu.seated() then
        if test then return ISWorldObjectContextMenu.setTest() end
        for _, o in ipairs(BoardMenu.leaveOptions()) do
            if not offered(context, o.label) then
                context:addOption(o.label, o.door, BoardMenu.onLeaveTarget)
            end
        end
        return
    end

    local rec = BoardMenu.boardable()
    if not rec then return end
    if test then return ISWorldObjectContextMenu.setTest() end
    for _, o in ipairs(boardOffers(rec)) do
        if not offered(context, o.label) then
            context:addOption(o.label, rec, BoardMenu.onBoardTarget, o.role)
        end
    end
end

Events.OnFillWorldObjectContextMenu.Add(BoardMenu.OnFill)
-- the 3D click-menu fallback asks this handler (it decides by the player already) -- Task 3.G
if RR.View and RR.View.addMenuProbe then RR.View.addMenuProbe("cab", function(...) return BoardMenu.OnFill(...) end) end

--------------------------------------------------------------------------
-- THE CONTROLLER'S INTERACT PROMPT (path 2 in the header).
--
-- The prompt functions are methods on ISButtonPrompt (one instance per player), so the
-- patch goes on the class -- the same shape as RR_Ride's claim on ItemBindingHandler.
-- On OnGameStart, not at load: this is a vanilla global we are wrapping, and the file
-- that defines it is not guaranteed to have run when a mod's client Lua is compiled.
--
-- setButtonBindingPrompt(CharacterJoypadButtonBinding.Interact, ...) is verbatim what
-- vanilla does for "Exit Vehicle" (ISButtonPrompt:444), so a player who has rebound
-- his interact button gets the loco on the button he chose.
--------------------------------------------------------------------------

-- Did vanilla already put something on the interact button? Vanilla asks this as
-- `self.aPrompt` (:464), which is only true while Interact is bound to A -- the
-- default. We ask it of whichever button the binding actually resolves to.
local function interactPromptTaken(prompt)
    local taken = nil
    pcall(function()
        local b = CharacterJoypadButtonBinding.Interact:getJoypadButton()
        if     b == JoypadButton.A         then taken = prompt.aPrompt
        elseif b == JoypadButton.B         then taken = prompt.bPrompt
        elseif b == JoypadButton.X         then taken = prompt.xPrompt
        elseif b == JoypadButton.Y         then taken = prompt.yPrompt
        elseif b == JoypadButton.LeftBump  then taken = prompt.lbPrompt
        elseif b == JoypadButton.RightBump then taken = prompt.rbPrompt
        end
    end)
    return taken ~= nil
end

-- The prompt calls its function as a METHOD on the ISButtonPrompt (self:aFunc(...)),
-- so these take the prompt as their first argument and ignore it.
function BoardMenu.promptLeave(prompt)      BoardMenu.doLeave() end
function BoardMenu.promptBoard(prompt, e)   BoardMenu.doBoard(e) end

local function claimInteractPrompt()
    if blocked() then return end                       -- stood down: the pad stays vanilla's (RR_MP)
    if not ISButtonPrompt or ISButtonPrompt.rrBoardPatched then return end
    local vanilla = ISButtonPrompt.getBestInteractButtonAction
    if not vanilla then return end

    ISButtonPrompt.getBestInteractButtonAction = function(self, dir)
        if not asleep() then
            -- Seated: the way out, before vanilla -- exactly where vanilla puts its own
            -- "Exit Vehicle" special case, and for the same reason. A driver must never
            -- be able to look at a prompt that isn't the door.
            if BoardMenu.seated() then
                pcall(function()
                    self:setButtonBindingPrompt(CharacterJoypadButtonBinding.Interact,
                        txt("IGUI_RR_LeaveCab", "Leave the cab"), BoardMenu.promptLeave)
                end)
                return
            end
        end

        vanilla(self, dir)

        if asleep() then return end
        if interactPromptTaken(self) then return end    -- vanilla found something: leave it alone
        local rec = BoardMenu.boardable()
        if not rec then return end
        pcall(function()
            -- ONE BUTTON, so no choice: the prompt asks for "whichever seat you have"
            -- (role nil) and reads out whichever the server will actually give. A pad
            -- cannot offer two rows without becoming a submenu, which is a mechanic
            -- rather than a prompt -- so mouse and pad diverge here, deliberately.
            self:setButtonBindingPrompt(CharacterJoypadButtonBinding.Interact,
                boardOffers(rec)[1].label, BoardMenu.promptBoard, rec)
        end)
    end

    ISButtonPrompt.rrBoardPatched = true
    print("[Railroader] controller: the interact button boards / leaves the locomotive.")
end
Events.OnGameStart.Add(claimInteractPrompt)

--------------------------------------------------------------------------
-- report(): why is there no way in? Answers the whole chain in one line --
--   RR.BoardMenu.report()
--------------------------------------------------------------------------
function BoardMenu.report()
    local rec, d
    if RR.Ride and RR.Ride.nearestBoardable then rec, d = RR.Ride.nearestBoardable() end
    print(string.format("[Railroader] board menu: mpBlocked=%s  seated=%s  joypad=%s  "
          .. "promptPatched=%s  nearest hull %.1f tiles (reach %.1f)",
          tostring(blocked()),
          tostring(BoardMenu.seated() ~= nil),
          tostring(JoypadState and JoypadState.players and JoypadState.players[1] ~= nil),
          tostring(ISButtonPrompt and ISButtonPrompt.rrBoardPatched == true),
          (rec and d) or -1,
          (RR.Ride and RR.Ride.MOUNT_REACH) or -1))
end

RR = RR or {}
RR.BoardMenu = BoardMenu
print("[Railroader] RR_BoardMenu.lua: loaded OK -- right-click or the controller's interact button boards her.")
return BoardMenu
