-- RR_ClickMenu.lua -- ONE fallback for every right-click menu of ours under a 3D renderer
-- (Task 3.G, 2026-10-30).
--
-- Under Project Viewpoint a right-click resolves to the square of a depth hit AT THE HIT'S LEVEL:
-- a wall above one level gives a level-1 square, a roof a level-2 one, and outdoors those squares
-- usually do not exist -- so vanilla is handed no clicked object and builds NO world menu at all
-- (it builds it on the right PRESS, UIManager:760, and refuses while the player aims, which is what
-- Viewpoint's right button does in first person). OnFillWorldObjectContextMenu never fires and the
-- switch, the tanks, the fuelling, the repair, the re-railing, the uncoupling, the cab -- every menu
-- of ours -- is simply absent.
--
-- Our menus already decide by the PLAYER under a 3D renderer (RR.View.byPlayer; each file keeps its
-- own reach rule). What is missing is the MENU. So: a right-button RELEASE on a 3D screen arms a
-- pending click; on the next tick, if vanilla built no world menu within MENU_RECENT_MS, and one of
-- our handlers has something to offer (each asked in its own TEST pass -- RR.View.addMenuProbe -- so
-- no reach rule is copied here), vanilla's own world menu is built from the PLAYER'S OWN SQUARE
-- (level 0, it always exists) with ISContextManager:createWorldMenu, the call the caboose's fallback
-- already makes. Every OnFill handler, ours and vanilla's, then runs as on any right-click.
--
-- Two older fallbacks open their own bare menus (RR_CarInteriorClient's climb entry at a doorway,
-- the caboose panel's) with ISContextMenu.get, which fires no OnFill. When one of them opened a menu
-- this tick, ours does not replace it: our entries are APPENDED to that open menu instead, by calling
-- the registered handlers on it. Our OnTick is registered from OnGameStart, i.e. after both of theirs
-- (file scope), so it always runs last in the tick.
--
-- A hold longer than CLICK_MS is aiming or looking, not a click, and opens nothing.
-- Iso: RR.View.byPlayer is false, nothing is armed, nothing changes.
-- With the cursor captured (Viewpoint's look mode) a vanilla menu cannot be clicked: see CHOOSING
-- below -- wheel / arrows / Enter / Backspace.
--   RR.ClickMenu.report()   counts: armed, held, vanilla built one, appended, opened, nothing to offer
--   RR.ClickMenu.enabled    live knob (false = no fallback)

RR = RR or {}
local CM = RR.ClickMenu or {}
RR.ClickMenu = CM

CM.enabled = (CM.enabled ~= false)
CM.MENU_RECENT_MS = 500
CM.CLICK_MS = 400
CM.counts = CM.counts or { armed = 0, held = 0, vanilla = 0, appended = 0, opened = 0, nothing = 0, failed = 0 }
CM.pending = nil
CM.menuAt = nil
CM.downAt = nil
CM.lastProbe = nil

local function now() return getTimestampMs and getTimestampMs() or nil end

local function byPlayer(p)
    local V = RR.View
    return V and V.byPlayer and p and V.byPlayer(p) or false
end

-- on3D(p): any 3D screen, the crosshair included -- the keys drive a visible menu there (a vanilla
-- one too), while OUR menus open only with a cursor (byPlayer; owner 2026-11-01)
local function on3D(p)
    local V = RR.View
    return V and V.clickPlan and p and V.clickPlan(p) ~= "screen" or false
end

-- the other fallbacks' counters, read (never written) -- a change means one of them opened a menu
local function othersOpened()
    local Cl, C = RR.CarInteriorClient, RR.CabooseFixClient
    return ((Cl and Cl.fallbacks) or 0) + ((C and C.counts and C.counts.fallback) or 0)
end

-- the objects of the player's own square, as the Lua list a world menu takes
function CM.squareObjects(p)
    local sq = p and (p:getCurrentSquare() or p:getSquare())
    if not sq then return nil end
    local out = {}
    local objs = sq:getObjects()
    for i = 0, (objs and objs:size() or 0) - 1 do out[#out + 1] = objs:get(i) end
    if #out == 0 then return nil end
    return out
end

-- a context stub for a TEST pass: no handler should touch it there, but one that does must not throw
local stub = { addOption = function() return {} end, addSubMenu = function() end,
               addOptionOnTop = function() return {} end }

-- probe(p, objs) -> the first probe's name that has something to offer, or nil
function CM.probe(p, objs)
    local V = RR.View
    local probes = V and V.menuProbes or {}
    local W = ISWorldObjectContextMenu
    local hit = nil
    local orig = W and W.setTest
    for _, pr in ipairs(probes) do
        if hit then break end
        if pr.kind == "want" then
            local ok, yes = pcall(pr.fn, p)
            if ok and yes then hit = pr.name end
        elseif W then
            local said = false
            W.setTest = function() said = true; return true end
            pcall(pr.fn, 0, stub, objs, true)
            if said then hit = pr.name end
        end
    end
    if W then W.setTest = orig end       -- the one restore: every probe ran inside a pcall
    return hit
end

-- OnFill (a real, non-test build): vanilla built a world menu -- no fallback for this click
local function onFill(playerNum, context, worldobjects, test)
    if test then return end
    CM.menuAt = now()
end

-- the cursor mode is told from the pick (RR.View.samplePick): asked every tick, and on the press,
-- since vanilla builds its world menu on the press and our handlers ask clickPlan inside it
function CM.samplePick()
    local V = RR.View
    if V and V.samplePick then pcall(V.samplePick) end
end

function CM.onRightMouseDown(x, y)
    CM.downAt = now()
    CM.samplePick()
end

function CM.onRightMouseUp(x, y)
    if not CM.enabled then return end
    local p = getPlayer()
    if not byPlayer(p) then return end
    local t = now()
    if CM.downAt and t and (t - CM.downAt) > CM.CLICK_MS then
        CM.counts.held = CM.counts.held + 1
        return
    end
    CM.counts.armed = CM.counts.armed + 1
    CM.pending = { x = x, y = y, at = t, others = othersOpened() }
end

-- append(p, objs): our handlers onto the menu another fallback opened this tick
function CM.append(p, objs)
    local ctx = getPlayerContextMenu and getPlayerContextMenu(0)
    if not ctx then return false end
    local V = RR.View
    for _, pr in ipairs((V and V.menuProbes) or {}) do
        if pr.kind == "fill" then pcall(pr.fn, 0, ctx, objs or {}, false) end
    end
    return true
end

function CM.tick()
    local pd = CM.pending
    if not pd then return end
    CM.pending = nil
    local t = now()
    if CM.menuAt and t and (t - CM.menuAt) < CM.MENU_RECENT_MS then
        CM.counts.vanilla = CM.counts.vanilla + 1
        return
    end
    local p = getPlayer()
    if not p then return end
    local objs = CM.squareObjects(p)
    if othersOpened() ~= pd.others then
        if CM.append(p, objs) then CM.counts.appended = CM.counts.appended + 1 end
        return
    end
    if not objs then CM.counts.nothing = CM.counts.nothing + 1; return end
    local name = CM.probe(p, objs)
    CM.lastProbe = name
    if not name then CM.counts.nothing = CM.counts.nothing + 1; return end
    local ok, err = pcall(function()
        ISContextManager.getInstance().createWorldMenu(0, nil, objs, pd.x, pd.y)
    end)
    CM.nav = nil
    if ok then
        CM.counts.opened = CM.counts.opened + 1
    else
        CM.counts.failed = CM.counts.failed + 1
        print("[Railroader] click-menu fallback failed: " .. tostring(err))
    end
end

-- ---------------------------------------------------------------------------------------------
-- CHOOSING FROM THE MENU WITH THE CURSOR CAPTURED (owner, 2026-10-31).
-- In Viewpoint's ordinary play the mouse is captured for looking (only its CURSOR key frees it, and
-- nothing in its Lua surface can), while a vanilla ISContextMenu is chosen with the mouse alone. So,
-- while a player-0 context menu is visible on a 3D screen: the mouse wheel and the arrow keys move
-- the highlight (up / down; right or Enter goes into a submenu; left goes back out), Enter chooses,
-- Backspace goes back and closes at the top. Any visible menu, not only ours: one vanilla built on a
-- 3D screen cannot be chosen either. The moves are vanilla's own joypad ones where they exist
-- (onJoypadDirUp/Down: wrap, scroll); choosing is vanilla's onMouseUp/onJoypadDown body. Once a key
-- moved the highlight it is re-asserted every tick, because a captured cursor sitting over the menu
-- (it opens under the crosshair) would otherwise re-pick the row under it. Iso: nothing.
--   RR.ClickMenu.NAV   live knob (false = mouse only, as vanilla)
CM.NAV = (CM.NAV ~= false)
CM.nav = nil                 -- { menu = <the menu keys move in>, idx = <its highlighted row> }
CM.counts.navKeys = CM.counts.navKeys or 0
CM.counts.navChosen = CM.counts.navChosen or 0

local function visible(m)
    if not m then return false end
    if m.isAnyVisible then
        local ok, v = pcall(m.isAnyVisible, m)
        return ok and v and true or false
    end
    return m.getIsVisible and m:getIsVisible() and true or false
end

local function singleMenu(m)
    return m.isOptionSingleMenu and m:isOptionSingleMenu() or false
end

-- the menu the keys act in: the remembered one while still visible, else the root
local pinChain                -- defined below; navMenu re-shows a submenu the cursor hid

local function navMenu()
    local root = getPlayerContextMenu and getPlayerContextMenu(0)
    if not visible(root) then CM.nav = nil; return nil end
    local n = CM.nav
    if n and n.menu and n.menu.getIsVisible and n.menu:getIsVisible() then return n.menu end
    -- hidden by vanilla re-picking the parent's row under the cursor (its own wheel scroll does that):
    -- the keys are still in it, so put the way down back first
    if n and n.menu and n.menu.parent and pinChain then
        pinChain(n.menu)
        if n.menu.getIsVisible and n.menu:getIsVisible() then return n.menu end
    end
    CM.nav = nil
    return root
end

function CM.navActive()
    if not CM.NAV then return false end
    if not on3D(getPlayer()) then return false end
    return navMenu() ~= nil
end

local function remember(m)
    CM.nav = { menu = m, idx = m.mouseOver }
end

-- keep the way down to the menu the keys are in OPEN: in the ordinary (non-single) mode vanilla shows a
-- submenu only while its parent highlights that submenu's row, and a captured cursor moving over the
-- parent re-picks the row and hides the submenu (onMouseMove -> hideSelfAndChildren2). So every
-- ancestor's row is pinned to its child and a hidden child is shown again. Single-menu mode hides the
-- ancestors on purpose: nothing to pin there.
pinChain = function(m)
    if not m or singleMenu(m) then return end
    local c, p = m, m.parent
    while c and p do
        local i = p.getIndexForSubMenu and p:getIndexForSubMenu(c) or -1
        if i and i > 0 then p.mouseOver = i end
        if c.getIsVisible and not c:getIsVisible() and c.setVisible then c:setVisible(true) end
        c, p = p, p.parent
    end
end

local function step(m, down)
    if not m.mouseOver or m.mouseOver < 1 then m.mouseOver = down and 0 or 1 end
    if down then m:onJoypadDirDown() else m:onJoypadDirUp() end
    remember(m)
end

local function enter(m, option)
    local sub = m:getSubMenu(option.subOption)
    if not sub then return end
    if singleMenu(m) then
        sub.mouseOver = 1 + (sub.getDefaultOptionCount and sub:getDefaultOptionCount() or 0)
        m:displaySubMenu(sub, option)
    else
        sub.mouseOver = 1
        pinChain(sub)
        if sub.ensureVisible then sub:ensureVisible() end
    end
    remember(sub)
end

local function back(m)
    local parent = m.parent
    if not parent then m:closeAll(); CM.nav = nil; return end
    local i = parent.getIndexForSubMenu and parent:getIndexForSubMenu(m) or -1
    if singleMenu(m) then
        m:displayAncestor(parent)
    elseif m.hideAndChildren then
        m:hideAndChildren()
    end
    if i and i > 0 then parent.mouseOver = i end
    remember(parent)
end

local function choose(m)
    local option = m.mouseOver and m.options and m.options[m.mouseOver]
    if not option then return end
    if option.onSelect == nil and option.subOption ~= nil then enter(m, option); return end
    if option.onSelect and not option.notAvailable and not option.isDisabled then
        ISContextMenu.globalPlayerContext = m.player or 0
        m:closeAll()
        CM.nav = nil
        CM.counts.navChosen = CM.counts.navChosen + 1
        option.onSelect(option.target, option.param1, option.param2, option.param3, option.param4,
            option.param5, option.param6, option.param7, option.param8, option.param9, option.param10)
    end
end

-- act(what): "up" | "down" | "in" | "out" | "choose"; true when a menu took it
function CM.act(what)
    if not CM.navActive() then return false end
    local m = navMenu()
    if not m then return false end
    CM.counts.navKeys = CM.counts.navKeys + 1
    -- act from the row the keys left, not the one under the cursor: vanilla's own onMouseWheel
    -- (the menu opens under the crosshair) re-picks mouseOver from the mouse -- -1 at the menu's edge
    -- -- before our wheel handler runs, which made every notch restart at the first or last row
    local n = CM.nav
    if n and n.menu == m and n.idx and n.idx >= 1 then m.mouseOver = n.idx end
    pinChain(m)
    if what == "up" then step(m, false)
    elseif what == "down" then step(m, true)
    elseif what == "in" then
        local option = m.mouseOver and m.options and m.options[m.mouseOver]
        if option and option.onSelect == nil and option.subOption ~= nil then enter(m, option) end
    elseif what == "out" then back(m)
    elseif what == "choose" then choose(m)
    end
    local cur = CM.nav and CM.nav.menu
    print(string.format("[Railroader] click menu keys: %s -> %s, row %s%s", what,
        cur and (cur.parent and "submenu" or "top menu") or "closed", tostring(cur and cur.mouseOver),
        cur and cur.getIsVisible and (cur:getIsVisible() and "" or " (NOT SHOWN)") or ""))
    return true
end

local function keyAct(key)
    local K = Keyboard
    if not K then return nil end
    if key == K.KEY_UP then return "up" end
    if key == K.KEY_DOWN then return "down" end
    if key == K.KEY_RIGHT then return "in" end
    if key == K.KEY_LEFT then return "out" end
    if key == K.KEY_BACK then return "out" end
    if key == K.KEY_RETURN or key == K.KEY_NUMPADENTER then return "choose" end
    return nil
end

function CM.onKey(key)
    local what = keyAct(key)
    if not what then return end
    if CM.act(what) and GameKeyboard and GameKeyboard.eatKeyPress then
        pcall(GameKeyboard.eatKeyPress, key)
    end
end

function CM.onWheel(del)
    if not del or del == 0 then return end
    if CM.wheelTaken then CM.wheelTaken = false; return end      -- the menu's own wheel already did it
    CM.act(del > 0 and "up" or "down")
end

-- the wheel over a menu goes to ISContextMenu:onMouseWheel first, which scrolls THAT menu and re-picks
-- its row under the cursor -- the menu under a captured cursor is the top one, so in a submenu the
-- wheel moved the PARENT's rows. While the keys drive a menu, that handler steps the menu the keys
-- are in instead (and consumes the wheel); otherwise vanilla's runs as before.
function CM.wrapWheel()
    local M = ISContextMenu
    if not M or CM.wheelWrapped or type(M.onMouseWheel) ~= "function" then return end
    CM.wheelWrapped = true
    local orig = M.onMouseWheel
    M.onMouseWheel = function(self, del)
        if del and del ~= 0 and CM.navActive() then
            CM.act(del > 0 and "up" or "down")
            CM.wheelTaken = true
            return true
        end
        return orig(self, del)
    end
end
CM.wrapWheel()

-- re-assert the row the keys put the highlight on (a captured cursor over the menu would move it)
function CM.navTick()
    CM.wheelTaken = false
    local n = CM.nav
    if not n then return end
    if not CM.navActive() then CM.nav = nil; return end
    local m = n.menu
    pinChain(m)
    if m and m.getIsVisible and m:getIsVisible() and n.idx and m.mouseOver ~= n.idx then
        m.mouseOver = n.idx
    end
end

-- the per-menu "where the target came from" lines, gathered here so menus without a report of their
-- own (the switch, the fuelling/repair bridge) are still said
function CM.report()
    local c = CM.counts
    local p = getPlayer()
    print(string.format("[Railroader] click menu (3D fallback): enabled=%s  by player now=%s  "
        .. "right-clicks armed %d, held (aim/look) %d, vanilla built a menu %d, appended to another "
        .. "fallback's menu %d, opened from the player's square %d, nothing of ours to offer %d, failed %d",
        tostring(CM.enabled), tostring(byPlayer(p)), c.armed, c.held, c.vanilla, c.appended, c.opened,
        c.nothing, c.failed))
    print(string.format("  choosing with the cursor captured: %s  keys/wheel taken %d, options chosen %d  "
        .. "(wheel or arrows move, Enter chooses, Backspace back)", tostring(CM.NAV), c.navKeys, c.navChosen))
    local V = RR.View
    local names = {}
    for _, pr in ipairs((V and V.menuProbes) or {}) do names[#names + 1] = pr.name .. "(" .. pr.kind .. ")" end
    print("  probes: " .. (#names > 0 and table.concat(names, ", ") or "(none registered)")
          .. "  last probe answered: " .. tostring(CM.lastProbe))
    if V and V.sourceLine then
        local rows = {
            { "switch",   RR.SwitchMenu and RR.SwitchMenu.src },
            { "fuel/repair/inspect", RR.DieselFluid and RR.DieselFluid.src },
            { "rerail",   RR.RerailMenu and RR.RerailMenu.src },
            { "car door", RR.CarDoorClient and RR.CarDoorClient.src },
            { "body on a car's floor", RR.CarGroundMenu and RR.CarGroundMenu.src },
        }
        for _, r in ipairs(rows) do
            if r[2] then print("  " .. r[1] .. ": " .. V.sourceLine(r[2])) end
        end
    end
end

if Events then
    if Events.OnRightMouseDown then Events.OnRightMouseDown.Add(CM.onRightMouseDown) end
    if Events.OnTick then Events.OnTick.Add(CM.samplePick) end
    if Events.OnRightMouseUp then Events.OnRightMouseUp.Add(CM.onRightMouseUp) end
    if Events.OnFillWorldObjectContextMenu then Events.OnFillWorldObjectContextMenu.Add(onFill) end
    if Events.OnKeyStartPressed then Events.OnKeyStartPressed.Add(CM.onKey) end
    if Events.OnMouseWheel then Events.OnMouseWheel.Add(CM.onWheel) end
    if Events.OnGameStart then
        Events.OnGameStart.Add(function()
            if CM.ticking then return end
            CM.ticking = true
            Events.OnTick.Add(CM.tick)
            Events.OnTick.Add(CM.navTick)
            CM.wrapWheel()
        end)
    end
end

print("[Railroader] RR_ClickMenu loaded (right-click menus under a 3D renderer: decided by the player, one fallback)")
