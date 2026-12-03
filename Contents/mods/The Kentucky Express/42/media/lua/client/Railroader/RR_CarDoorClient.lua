--***********************************************************************
-- Railroader / RR_CarDoorClient -- OPENING AND CLOSING A CAR'S DOOR (sliding, or a caboose's
-- hinged end door since Task 3.F phase 2 -- RR_CarDoor type "swing", reached from the ground at
-- the car's end until phase 3 builds a way up onto the platform).
--
-- The adapter over the pure RR_CarDoor (owner, 2026-09-24). Beside a boxcar's door or its
-- doorway -- on the ground or on the deck -- a single press of E (RR_CarInteriorClient's
-- shortPress, which it kept free for exactly this) or the right-click entry "Open the car door"
-- / "Close the car door" starts the door sliding along the side. It runs to the end by itself
-- (RR_CarDoor.C.TIME) to vanilla's garage-door sound, GarageDoorOpen / GarageDoorClose -- a bank
-- event, so it goes on a FREE emitter at the door (RR.Sound.oneShotAt), never the animal's,
-- which plays bank events silently (3.B-2 part 1). A press while it moves reverses it.
--
-- WHAT THE DOOR DOES TO THE DOORWAY: RR_CarInteriorClient climbs a man in or out, and lets him
-- walk out, only through a doorway whose door is open (RR_CarDoor.passable) -- a shut door is a
-- wall, from either side, and a man who shuts himself in opens it again from the inside.
--
-- THE STATE is the car's: u.doors (RR_CarDoor), the TARGET saved on the car's own animal as
-- rrDoorL / rrDoorR the moment it changes, read back the first time the car is seen. The door
-- MODELS are RR_Cars' local parts, posed from that state every tick.
--
-- SINGLEPLAYER ONLY, like standing in a car. On a connected client the doors are drawn shut and
-- cannot be moved (nothing carries their state on the wire yet), and the E key and the menu
-- stand down.
--
--   RR.CarDoorClient.report()      every door within reach: where it is going, how far open
--   RR.CarDoorClient.enabled       live knob; false = the doors cannot be moved
--***********************************************************************

RR = RR or {}
local DC = {}
RR.CarDoorClient = DC

DC.enabled = true
DC.SOUND_OPEN = "GarageDoorOpen"
DC.SOUND_CLOSE = "GarageDoorClose"
DC.CLICK_REACH = 2.5     -- tiles: a right-click this close to the door (or its doorway) is on it
DC.toggles = 0
DC.MP = true          -- live: false stands the doors down on a connected client (the 5-0 behaviour)
DC.sent, DC.heardCount = 0, 0
DC.last = nil

local function D() return RR.CarDoor end
local function Int() return RR.CarInterior end
local function Cl() return RR.CarInteriorClient end

-- STEP 5a (2026-09-27, ROLLING_STOCK_DESIGN part XII): THE DOORS WORK ON A CONNECTED CLIENT TOO.
-- There the SERVER owns where a door is going: E and the menu send it an address (`cardoor { car,
-- side }`), its answer comes back as the target in the car's wire entry and as the `cardoor` event
-- (RR_MPClient: the sound at the door, the target at once), and this file only slides the picture.
-- Nothing is read from or written to the car's modData here in multiplayer -- the server saves it.
local function mp() return RR.MPClient ~= nil end
local function blocked()
    if mp() then return DC.MP == false end
    if RR.MP and RR.MP.blocked and RR.MP.blocked() then return true end
    return false
end

local function say(fmt, ...)
    if select("#", ...) > 0 then print("[Railroader] car door: " .. string.format(fmt, ...))
    else print("[Railroader] car door: " .. tostring(fmt)) end
end

local function halo(p, key)
    if not (p and HaloTextHelper) then return end
    pcall(HaloTextHelper.addBadText, p, getText(key))
end

-- the car's drawn pose (a car turned end for end faces back) -- RR_CarDoor.drawnPose, the rule the
-- server's reach test measures in too (5a)
local function carPose(u, out)
    return D().drawnPose(u.pose, u.f == true, out)
end

local function isCarUnit(rec, i)
    if RR.Cars and RR.Cars.isCar then return RR.Cars.isCar(rec, i) == true end
    return false
end

local function standing(rec)
    if rec.isCut then return true end
    local v = math.abs(rec.drive and rec.drive.v or 0)
    -- on a connected client the server's own speed counts too: the prediction may lead it
    if mp() then v = math.max(v, math.abs(tonumber(rec._sV) or 0)) end
    return v < ((Int() and Int().C.V_STAND) or 0.05)
end

-- restore(u): the saved targets, once per unit binding (the door already where it was going).
-- SINGLEPLAYER ONLY: on a connected client the target arrives on the wire (RR_Consist.readWire).
local function restore(u)
    if mp() then return end
    if u._doorRead == u.animal then return end
    u._doorRead = u.animal
    -- the targets AND (phase 8) each door's health / gone -- RR_CarDoor.readMd, the one reader
    local md = nil
    pcall(function() md = u.animal:getModData() end)
    if md then D().readMd(md, u) end
end

local function persist(u, side)
    if mp() then return end                     -- the server saves it (5a)
    if not (u.doors and u.animal) then return end
    -- RR_CarDoor.writeMd: the targets and (phase 8) every door's health / gone, one writer
    local md = nil
    pcall(function() md = u.animal:getModData() end)
    if not md then return end
    D().writeMd(md, u)
    -- the moved door's target as singleplayer has always written it (0 / 1, not writeMd's nil)
    local s = side and u.doors[side]
    if s then md[D().key(side)] = s.t end
end

-- every car unit with doors, bound: fn(rec, i, u)
-- Task 3.H W3: her cab doors (RR_LocoDoorsClient) read and write their state through these two,
-- the one reader and the one writer of a door on an animal -- not a copy of either.
DC.restoreUnit = restore
DC.persistUnit = persist

local recs = {}
local function eachDoorCar(fn)
    if not (RR.Body and RR.Body.records and D()) then return end
    RR.Body.records(recs)
    for _, rec in ipairs(recs) do
        local units = rec.units
        if units then
            for i = 1, #units do
                local u = units[i]
                if u.animal and isCarUnit(rec, i) and D().list(u.kind) then
                    if fn(rec, i, u) then return end
                end
            end
        end
    end
end

-- find(p) -> { rec, i, u, side, spec, pose, g } for the door he is at, or nil
local scratch = {}
function DC.find(p)
    local Dm, I = D(), Int()
    if not (p and Dm and I) then return nil end
    local px, py = p:getX(), p:getY()
    local inCar = Cl() and Cl().cur
    local best, bd = nil, nil
    eachDoorCar(function(rec, i, u)
        if inCar and inCar.id ~= u.id then return false end
        -- a caboose's hinged end door (Task 3.F phase 3) is reached only by a man ON that caboose
        -- (its platform, or inside at the doorway -- RR_CarDoor.atEndDoor): never from the ground
        local g = I.geom(u.kind)
        if g and g.endDoors and not inCar then return false end
        local pose = carPose(u, scratch)
        if not pose then return false end
        restore(u)
        local lu, lw = I.toLocal(pose, px, py)
        local side, spec = Dm.at(g, u, lu, lw, inCar ~= nil)
        if side then
            local dw
            if Dm.isSwing(spec) then dw = math.sqrt((lu - (tonumber(spec.c) or 0)) ^ 2 + lw * lw)
            else dw = math.abs(math.abs(lw) - g.halfWid) end
            if not bd or dw < bd then
                best = { rec = rec, i = i, u = u, side = side, spec = spec, g = g,
                         pose = { x = pose.x, y = pose.y, z = pose.z, dirX = pose.dirX, dirY = pose.dirY } }
                bd = dw
            end
        end
        return false
    end)
    return best
end

-- refusal(t) -> a string key when the door may not be moved now, else nil -- RR_CarDoor.refusal,
-- the ordered list the server asks too (5a); a man at the door is not `far`, and a man in a cab
-- never gets this far (the menu is absent there, E boards and leaves)
function DC.refusal(t)
    if not t then return nil end
    return (D().refusal({ moving = not standing(t.rec), gone = D().isGone(t.u, t.side) }))
end

-- toggle(p, t): move the door he is at the other way; the sound, the save, the log
function DC.toggle(p, t)
    t = t or DC.find(p)
    if not t then return false end
    local why = DC.refusal(t)
    if why then halo(p, why); return false end
    local Dm = D()
    if mp() then
        -- 5a: an ADDRESS to the server, which re-measures all of it and answers with the target
        -- (the `cardoor` event) or a refusal (`rejected`, a halo) -- nothing moves here first
        sendClientCommand(p, "RailroaderMP", "cardoor", { car = t.u.id, side = t.side })
        DC.sent = DC.sent + 1
        say("car %s: asked the server to move the %s door", tostring(t.u.id), Dm.name(t.spec))
        return true
    end
    local target = Dm.toggle(t.u, t.side)
    if target == nil then return false end
    persist(t.u, t.side)
    DC.toggles = DC.toggles + 1
    local x, y = Dm.world(t.pose, t.u, t.spec, t.g)
    local z = t.pose.z or 0
    local name = Dm.soundOf(t.spec, target == 1) or ((target == 1) and DC.SOUND_OPEN or DC.SOUND_CLOSE)
    if RR.Sound and RR.Sound.oneShotAt then
        RR.Sound.oneShotAt(t.rec, name, 1.0, x, y, z)
    else
        pcall(function() getWorld():getFreeEmitter(x, y, z):playSound(name) end)
    end
    DC.last = { id = t.u.id, side = t.side, target = target }
    say("car %s: the %s door %s (was %.0f %% open)", tostring(t.u.id), Dm.name(t.spec),
        target == 1 and "OPENING" or "CLOSING", Dm.frac(t.u, t.side) * 100)
    return true
end

-- pressE(p): E tapped (RR_CarInteriorClient.shortPress) -- true when a door was his to move
function DC.pressE(p)
    if blocked() or not DC.enabled or not D() then return false end
    local t = DC.find(p)
    if not t then return false end
    DC.toggle(p, t)
    return true
end

-- at(p): is he at a door? (RR_CarInteriorClient.onE claims the E press for it)
function DC.at(p)
    if blocked() or not DC.enabled or not D() then return false end
    return DC.find(p) ~= nil
end

-- the right-click entry ----------------------------------------------------------------------
local function clickedAt(worldobjects, t)
    local sq = nil
    if worldobjects then
        for _, o in ipairs(worldobjects) do
            pcall(function() sq = o:getSquare() end)
            if sq then break end
        end
    end
    if not sq then return true end
    local R = DC.CLICK_REACH
    local function near(x, y)
        local dx, dy = sq:getX() + 0.5 - x, sq:getY() + 0.5 - y
        return dx * dx + dy * dy <= R * R
    end
    local x, y = D().world(t.pose, t.u, t.spec, t.g)
    if near(x, y) then return true end
    for _, d in ipairs((t.g and not D().isSwing(t.spec) and t.g.doors) or {}) do
        local wx, wy = Int().toWorld(t.pose, d.c or 0, t.side * t.g.halfWid)
        if near(wx, wy) then return true end
    end
    return false
end

local function onFillWorld(playerNum, context, worldobjects, test)
    if blocked() or not DC.enabled or not D() or not Int() then return end
    local p = getSpecificPlayer(playerNum)
    if not p or p ~= getPlayer() then return end
    if RR.Ride and RR.Ride.current then return end      -- seated in her cab
    if Cl() and Cl().climb then return end
    local t = DC.find(p)
    if not t then return end
    -- UNDER A 3D RENDERER (Task 3.G, 2026-10-30) the clicked square lies at the hit's level, so no
    -- click is tested: standing at the door (DC.find, the rule E uses) is enough -- the climb menu's
    -- rule (RR_CarInteriorClient). DC.src counts where the decision came from.
    local V = RR.View
    local how = (V and V.clickPlan) and V.clickPlan(p) or "screen"
    if how == "none" then return end      -- the mouse looks (3D crosshair): no menu of ours
    if how == "screen" and not clickedAt(worldobjects, t) then return end
    if not test and V and V.countSource then V.countSource(DC.src, how) end
    -- CONTROLLER: say so on the TEST pass (ISWorldObjectContextMenu:122 + :216)
    if test then return ISWorldObjectContextMenu.setTest() end
    -- phase 8: a door the zombies broke -- the close entry greyed with the reason, and "Install a
    -- door" (vanilla's metal door: its materials, its skill)
    if D().isGone(t.u, t.side) then
        local optC = context:addOption(getText("IGUI_RR_CarDoorClose"), p, DC.toggle, t)
        optC.notAvailable = true
        local ttC = ISWorldObjectContextMenu.addToolTip and ISWorldObjectContextMenu.addToolTip() or nil
        if ttC then ttC.description = getText("IGUI_RR_CarDoorGone"); optC.toolTip = ttC end
        DC.addInstall(context, p, t.rec, t.i, t.u, t.side, "door", "IGUI_RR_DoorInstall")
        return
    end
    local open = D().isOpen(t.u, t.side)
    local opt = context:addOption(getText(open and "IGUI_RR_CarDoorClose" or "IGUI_RR_CarDoorOpen"),
        p, DC.toggle, t)
    local why = DC.refusal(t)
    local tt = ISWorldObjectContextMenu.addToolTip and ISWorldObjectContextMenu.addToolTip() or nil
    if why then
        opt.notAvailable = true
        if tt then tt.description = getText(why); opt.toolTip = tt end
    elseif tt then
        tt.description = getText("IGUI_RR_CarDoorTip"); opt.toolTip = tt
    end
end
DC.src = DC.src or {}
if Events and Events.OnFillWorldObjectContextMenu then Events.OnFillWorldObjectContextMenu.Add(onFillWorld) end
if RR.View and RR.View.addMenuProbe then RR.View.addMenuProbe("car door", onFillWorld) end

--------------------------------------------------------------------------
-- PHASE 8 (Task 3.F, owner 2026-10-15): THE END DOOR IS BROKEN BY ZOMBIES AND HUNG AGAIN BY A MAN.
-- The rules are RR_DoorDamage's, the bag RR_DoorKit's, the state RR_CarDoor's; on a connected
-- client the SERVER decides both (RR_ServerDoorWork) and this file only plays and draws.
--------------------------------------------------------------------------
DC.broken, DC.hung = 0, 0

function DC.doorXY(rec, u, side, pose, g)
    local Dm = D()
    local spec = Dm.spec(u.kind, side)
    pose = pose or (u.pose and carPose(u, {}))
    if not (spec and pose) then return nil end
    g = g or (Int() and Int().geom(u.kind))
    local x, y = Dm.world(pose, u, spec, g)
    return x, y, pose.z or 0
end

function DC.playAt(rec, name, x, y, z)
    if not (x and y and name) then return end
    if RR.Sound and RR.Sound.oneShotAt and rec then RR.Sound.oneShotAt(rec, name, 1.0, x, y, z)
    else pcall(function() getWorld():getFreeEmitter(x, y, z):playSound(name) end) end
end

-- bang(rec, u, side, pose, g, near, onSquare): SINGLEPLAYER -- ONE BANG of a zombie on that shut
-- door (RR_EndBoarders.bangTick). Returns true for the bang that broke it.
function DC.bang(rec, u, side, pose, g, near, onSquare)
    local Dm, DD, Kit = D(), RR.DoorDamage, RR.DoorKit
    if mp() or not (Dm and DD and Kit and DD.C.ENABLED) then return false end
    if not DD.thumpOn(SandboxVars) then return false end
    restore(u)
    if not Dm.spec(u.kind, side) or Dm.isGone(u, side) or Dm.isOpen(u, side) then return false end
    local _, broke = Dm.damage(u, side, DD.bangDamage(near, onSquare, Kit.mult()))
    persist(u, side)
    if broke then
        DC.broken = DC.broken + 1
        DC.playAt(rec, DD.C.BREAK_SOUND, DC.doorXY(rec, u, side, pose, g))
        say("car %s: the %s door was BROKEN by zombies", tostring(u.id), Dm.name(Dm.spec(u.kind, side)))
    end
    return broke
end

function DC.findUnit(id)
    local found = nil
    eachDoorCar(function(rec, i, u)
        if u.id == id then found = { rec = rec, i = i, u = u }; return true end
        return false
    end)
    -- Task 3.H W7a: HER door (`cardoorbroke` / `cardoorfixed` name her by her id): her own unit
    if not found and RR.LocoDoorsClient and RR.LocoDoorsClient.recOf then
        local rec = RR.LocoDoorsClient.recOf(id)
        local u = rec and RR.LocoDoorsClient.unit(rec)
        if u then found = { rec = rec, u = u } end
    end
    return found
end

-- shake(u, side): a blow on that door -- it shakes as vanilla's door does under a thump (RR_DoorDamage's
-- Hit_Door timing), unless the player switched vanilla's door effects off. Every client, nothing on the wire.
DC.SHAKE = true
function DC.shakeOn()
    if not DC.SHAKE then return false end
    local on = true
    pcall(function() on = getCore():getOptionDoDoorSpriteEffects() end)
    return on ~= false
end
function DC.rnd()
    local r = 0.5
    pcall(function() r = ZombRandFloat(0, 1) end)
    return r
end
function DC.shake(u, side)
    local Dm, DD = D(), RR.DoorDamage
    if not (Dm and DD and u and DC.shakeOn()) then return false end
    local s = Dm.state(u, side)
    if not s or s.gone or (s.f or 0) > 0 then return false end      -- only a door that is there and shut
    s.shake = s.shake or {}
    DD.shakeStart(s.shake, DC.rnd())
    DC.shakes = (DC.shakes or 0) + 1
    return true
end

-- heardBroke(args): the server says the zombies broke it -- the state at once, BreakDoor at the doorway
function DC.heardBroke(args)
    local Dm = D()
    if not (Dm and args) then return false end
    local f = DC.findUnit(args.a)
    if f then Dm.setGone(f.u, tonumber(args.side)) end
    DC.playAt(f and f.rec, (RR.DoorDamage and RR.DoorDamage.C.BREAK_SOUND) or "BreakDoor",
              tonumber(args.x), tonumber(args.y), tonumber(args.z) or 0)
    DC.broken = DC.broken + 1
    return f ~= nil
end

-- heardFixed(args): the server hung a new door -- shut, at once, with the completion sound; the man
-- who did it gets the halo
function DC.heardFixed(args)
    local Dm, DD = D(), RR.DoorDamage
    if not (Dm and args) then return false end
    local f = DC.findUnit(args.a)
    if f then Dm.install(f.u, tonumber(args.side), tonumber(args.hp)) end
    DC.playAt(f and f.rec, (DD and DD.C.DONE_SOUND) or "BuildMetalStructureWallFrame",
              tonumber(args.x), tonumber(args.y), tonumber(args.z) or 0)
    local p = getPlayer()
    local me = nil
    pcall(function() me = p and p:getOnlineID() end)
    if p and args.by ~= nil and me == args.by and HaloTextHelper then
        pcall(HaloTextHelper.addText, p, getText("IGUI_RR_DoorInstalled"))
    end
    DC.hung = DC.hung + 1
    return f ~= nil
end

-- groundDist(p, rec, i) -> tiles from him to that unit's drawn hull (Inspect's own reach)
function DC.groundDist(p, rec, i)
    local B = RR.Body
    if not (B and B.trainPose and B.trainGauge and B.hullDistanceBox) then return nil end
    local size = 0.7
    pcall(function() size = rec.animal:getAnimalSize() end)
    local pose, gg = B.trainPose(rec, i), B.trainGauge(rec, i, size)
    if not (pose and gg) then return nil end
    return B.hullDistanceBox(pose, gg.hh, gg.wh, p:getX(), p:getY())
end
DC.GROUND_REACH = 2.0      -- RR_DieselFluidBridge.REACH_TILES: where Inspect is offered from

-- installState(p, rec, i, u, side, from) -> the table RR_DoorDamage.refusal reads (his skill and bag
-- are added by RR_DoorKit.install, or by addInstall for the menu). `from` = "door" (at the doorway:
-- its platform or inside at it) or "ground" (beside the car, Inspect's place).
function DC.installState(p, rec, i, u, side, from)
    -- her cab doors (Task 3.H W3): the same refusal list, measured on her (from her landing, or the ground)
    if from == "loco" or from == "locoGround" then
        local L = RR.LocoDoorsClient
        return L and L.installState and L.installState(p, rec, u, side, from) or { far = true }
    end
    local Dm = D()
    local s = { inCab = (RR.Ride and RR.Ride.current) ~= nil, moving = not standing(rec),
                present = not Dm.isGone(u, side) }
    if from == "ground" then
        local aboard = Cl() and Cl().aboardCar and Cl().aboardCar(p)
        local d = DC.groundDist(p, rec, i)
        s.far = (aboard == true) or not (d and d <= DC.GROUND_REACH)
    else
        local t = DC.find(p)
        s.far = not (t and t.u == u and t.side == side)
    end
    return s
end

function DC.itemName(fullType)
    local n
    pcall(function() n = getItemDisplayName(fullType) end)
    return n or fullType
end

function DC.colourTag(ok)
    local c = nil
    pcall(function()
        local core = getCore()
        c = ok and core:getGoodHighlitedColor() or core:getBadHighlitedColor()
    end)
    if c then return string.format(" <RGB:%.2f,%.2f,%.2f> ", c:getR(), c:getG(), c:getB()) end
    return ok and " <RGB:0.3,1,0.3> " or " <RGB:1,0.3,0.3> "
end

-- installTooltip(p, why) -> vanilla's requirement idiom: one row per need, green met / red not, and
-- the reason first when it is not a missing skill or material (those rows say it themselves)
function DC.installTooltip(p, why)
    local DD, Kit = RR.DoorDamage, RR.DoorKit
    local lines = {}
    if why then lines[#lines + 1] = DC.colourTag(false) .. getText(why) end
    for _, r in ipairs(DD.rows(Kit.level(p), Kit.have(p))) do
        if r.kind == "skill" then
            lines[#lines + 1] = DC.colourTag(r.ok) .. getText("IGUI_perks_" .. r.skill) .. " " .. r.have .. "/" .. r.need
        else
            lines[#lines + 1] = DC.colourTag(r.ok) .. DC.itemName(r.type) .. " " .. r.have .. "/" .. r.need
        end
    end
    return table.concat(lines, " <LINE> ")
end

-- addInstall(context, p, rec, i, u, side, from, labelKey, label1): the "Install a door" entry, greyed
-- with its reason when he may not -- the doorway's own menu and Inspect's menu both
function DC.addInstall(context, p, rec, i, u, side, from, labelKey, label1)
    local DD, Kit = RR.DoorDamage, RR.DoorKit
    if not (DD and Kit and RR_DoorInstallAction) then return nil end
    local s = DC.installState(p, rec, i, u, side, from)
    s.level, s.have = Kit.level(p), Kit.have(p)
    local why, key = DD.refusal(s)
    local label = label1 and getText(labelKey, label1) or getText(labelKey)
    local opt = context:addOption(label, p, function()
        ISTimedActionQueue.add(RR_DoorInstallAction:new(p, rec, i, u, side, from))
    end)
    if why then opt.notAvailable = true end
    local tt = ISWorldObjectContextMenu.addToolTip and ISWorldObjectContextMenu.addToolTip() or nil
    if tt then
        local head = (key ~= "skill" and key ~= "items") and why or nil
        tt.description = DC.installTooltip(p, head)
        opt.toolTip = tt
    end
    return opt
end

-- heard(args): THE SERVER MOVED A DOOR (5a, the `cardoor` event from RR_MPClient) -- the target
-- on the unit at once, so every screen starts the slide in the same frame, and the garage-door
-- clip at the door. The car's wire entry says the same thing a moment later; they agree.
function DC.heard(args)
    local Dm = D()
    if not (Dm and args) then return false end
    local found = nil
    eachDoorCar(function(rec, i, u)
        if u.id == args.a then found = { rec = rec, u = u }; return true end
        return false
    end)
    local x, y, z = tonumber(args.x), tonumber(args.y), tonumber(args.z) or 0
    local open = tonumber(args.t) == 1
    local name = (open and DC.SOUND_OPEN or DC.SOUND_CLOSE)
    if found then name = Dm.soundOf(Dm.spec(found.u.kind, tonumber(args.side)), open) or name end
    if found then
        Dm.set(found.u, tonumber(args.side), tonumber(args.t) == 1)
        if x and y and RR.Sound and RR.Sound.oneShotAt then RR.Sound.oneShotAt(found.rec, name, 1.0, x, y, z) end
    elseif x and y then
        pcall(function() getWorld():getFreeEmitter(x, y, z):playSound(name) end)
    end
    DC.heardCount = (DC.heardCount or 0) + 1
    DC.last = { id = args.a, side = tonumber(args.side), target = tonumber(args.t) }
    return found ~= nil
end

-- the tick: every door slides toward where it is going -------------------------------------------
local lastMs = nil
function DC.tick()
    if not D() then return end
    -- no car near any player (RR_Near, 2026-11-04): a door far away slides on when he is back (its
    -- target and its fraction are on the car, and saved); nothing here is drawn for him meanwhile
    local N = RR.Near
    if N and N.idle() then lastMs = nil; return end
    local now = getTimestampMs and getTimestampMs() or 0
    local dt = lastMs and math.max(0, math.min(0.1, (now - lastMs) / 1000)) or 0
    lastMs = now
    if blocked() then return end
    local DD = RR.DoorDamage
    eachDoorCar(function(rec, i, u)
        restore(u)
        D().step(u, dt)
        -- a door shaking under a blow (phase 8)
        if DD and u.doors then
            for _, s in pairs(u.doors) do
                if s.shake and s.shake.on then DD.shakeStep(s.shake, dt, DC.rnd) end
            end
        end
        return false
    end)
end

function DC.report()
    local Dm, I = D(), Int()
    print("[Railroader] car doors: enabled=" .. tostring(DC.enabled) .. "  blocked=" .. tostring(blocked())
          .. "  mode=" .. (mp() and "multiplayer (the server owns the doors)" or "singleplayer")
          .. "  toggles this session=" .. DC.toggles .. "  asked of the server=" .. DC.sent
          .. "  heard from the server=" .. DC.heardCount)
    if not (Dm and I) then print("  (RR_CarDoor or RR_CarInterior not loaded)"); return end
    local p = getPlayer()
    local n = 0
    eachDoorCar(function(rec, i, u)
        n = n + 1
        local parts = u.parts and u.parts.doors
        for _, spec in ipairs(Dm.list(u.kind)) do
            local s = u.doors and u.doors[spec.side]
            local saved = nil
            pcall(function() saved = u.animal:getModData()[Dm.key(spec.side)] end)
            local pr = parts and parts[spec.side]
            print(string.format("  car %s %s door: going %s, %.0f %% open, passable=%s, saved=%s, model=%s alpha %.3f",
                tostring(u.id), Dm.name(spec),
                (s and s.t == 1) and "OPEN  " or "CLOSED", Dm.frac(u, spec.side) * 100,
                tostring(Dm.passable(u, spec.side)), tostring(saved),
                tostring(pr ~= nil and pr.animal ~= nil), (pr and pr.alpha) or -1))
        end
        return false
    end)
    if n == 0 then print("  no car with doors is loaded") end
    local t = p and DC.find(p)
    print("  you are at: " .. (t and string.format("car %s, the %s door", tostring(t.u.id),
        Dm.name(t.spec)) or "no door"))
    if RR.View and RR.View.sourceLine then print("  right-click entry " .. RR.View.sourceLine(DC.src)) end
end

Events.OnTick.Add(DC.tick)

print("[Railroader] RR_CarDoorClient.lua: loaded OK (a car's doors: tap E or right-click)")

return DC
