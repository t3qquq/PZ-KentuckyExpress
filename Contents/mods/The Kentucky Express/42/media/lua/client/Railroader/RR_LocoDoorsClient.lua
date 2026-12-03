--***********************************************************************
-- Railroader / RR_LocoDoorsClient -- her two cab doors in singleplayer (Task 3.H stage W3, owner
-- 2026-11-02; docs/LOCO_WALK_DESIGN.md §7). Multiplayer is W7: on a connected client this file
-- stands down, as the walk does.
--
-- THE OWNER'S RULE: a cab door is opened only to pass. E at a door on her landing opens it, a short
-- bar runs (RR_BoardAction, Ride.DOOR_BOARD_TIME ~0.5 s), he sits in the cab and the door shuts behind
-- him; leaving by a door is the mirror (RR_LeaveCabAction: the door opens, the bar, he stands on that
-- landing, it shuts). An interrupted bar shuts the door again. A broken door: the same bar, no door.
--
-- THE STATE is RR_CarDoor's, on her unit (RR_LocoDoors.unit), read off and written to HER animal by
-- RR_CarDoorClient's own reader and writer (restoreUnit / persistUnit) -- one save format with the
-- caboose. The swing is stepped here on the real clock; RR_Trucks turns the door models by it.
--
-- PHASE 8's DOOR, NOT YET ITS ZOMBIES (owner: the mechanism in W3, the zombies in W5): bang() is the
-- caboose's own blow (RR_CarDoorClient.bang + shake: min(1, n/8), 900 hp, broken = open for good), and
-- nothing calls it until W5 leads zombies up her ladders. A broken door is hung again by welding
-- (RR_DoorInstallAction), standing still only, from her landing at that door or from the ground through
-- Inspect. Collisions and derailment do not touch the doors (owner).
--
-- Console: RR.LocoDoorsClient.report() (in RR.Report.all()) · .openNearest("F"|"R") / .closeNearest(id) on
-- the nearest locomotive · .breakDoor(id) / .bangNearest(id) to try a broken door without zombies.
--***********************************************************************

RR = RR or {}
local L = {}
RR.LocoDoorsClient = L

L.enabled = true
L.counts = { opened = 0, closed = 0, bangs = 0, broken = 0 }

local function D()  return RR.CarDoor end
local function LD() return RR.LocoDoors end
local function DC() return RR.CarDoorClient end
local function W()  return RR.LocoWalkClient end

local function say(fmt, ...)
    print("[Railroader] loco door: " .. string.format(fmt, ...))
end

-- mp(): a connected client (Task 3.H W7a) -- her doors are the SERVER's: open / close ask it (`locodoor`), the
-- state arrives on the frame (`ld` / `ldh`, RR_MPClient.applyLocoDoors) and every change as `locodoor` (the
-- sound at the doorway), a blow as `locobang` (the thump and the shake). This client only swings the models.
L.MP = true
L.seq = 0
L.asked, L.heardN, L.bangsHeard = 0, 0, 0
function L.mp()
    return L.enabled and RR.MPClient ~= nil and L.MP ~= false and D() ~= nil and LD() ~= nil
end

-- active(): this process runs her doors (singleplayer / the co-op host's own client)
function L.active()
    if not (L.enabled and D() and LD()) then return false end
    if RR.MPClient then return false end
    if RR.MP and RR.MP.blocked and RR.MP.blocked() then return false end
    return true
end

local function animalSize(a) return a:getAnimalSize() end
local function sizeOf(rec)
    if rec and rec.animal then
        local ok, s = pcall(animalSize, rec.animal)
        if ok and type(s) == "number" then return s end
    end
    return 0.7
end

-- unit(rec) -> her door unit, its state read off her animal the first time this table is met
function L.unit(rec)
    local ld = LD()
    local u = ld and ld.unit(rec)
    if not u then return nil end
    local dc = DC()
    if dc and dc.restoreUnit and not L.mp() then dc.restoreUnit(u) end   -- MP: the wire, never her old save
    return u
end

local function persist(u, side)
    local dc = DC()
    if dc and dc.persistUnit then dc.persistUnit(u, side) end
end

-- doorXY(rec, id) -> x, y, z: the doorway's middle (its sound plays there)
function L.doorXY(rec, id)
    local w = W()
    local pose = rec and ((w and w.poseOf and w.poseOf(rec)) or rec.lastPose)
    if not pose then return nil end
    local x, y = LD().doorPoint(pose, id, sizeOf(rec))
    if not x then return nil end
    return x, y, pose.z or 0
end

local function play(rec, name, id)
    local x, y, z = L.doorXY(rec, id)
    local dc = DC()
    if x and name and dc and dc.playAt then dc.playAt(rec, name, x, y, z) end
end

local function sideOf(id) return LD() and LD().SIDE[id or ""] end

function L.isGone(rec, id)
    local u, side = L.unit(rec), sideOf(id)
    return (u and side and D().isGone(u, side)) and true or false
end
function L.isOpen(rec, id)
    local u, side = L.unit(rec), sideOf(id)
    return (u and side and D().isOpen(u, side)) and true or false
end
function L.frac(rec, id)
    local u, side = L.unit(rec), sideOf(id)
    return (u and side) and D().frac(u, side) or 0
end

-- ask(rec, id, open): W7a -- on a connected client a door is moved by asking the server (`seq` orders the
-- asks of one player: our wire is not ordered, and a late "open" must not undo a later "shut")
function L.ask(rec, id, open)
    local p = getPlayer()
    if not (p and rec and rec.id) then return false end
    L.seq = L.seq + 1
    L.asked = L.asked + 1
    pcall(sendClientCommand, p, "RailroaderMP", "locodoor", { id = rec.id, door = id, open = open and true or false, seq = L.seq })
    return true
end

-- open(rec, id) -> true when the door began to open (false: open already, broken, no such door)
function L.open(rec, id)
    local u, side = L.unit(rec), sideOf(id)
    if not (u and side) then return false end
    if L.mp() then
        if D().isGone(u, side) or D().isOpen(u, side) then return false end
        return L.ask(rec, id, true)
    end
    if not D().set(u, side, true) then return false end
    persist(u, side)
    L.counts.opened = L.counts.opened + 1
    play(rec, D().soundOf(LD().spec(id), true), id)
    return true
end

-- close(rec, id) -> true when the door began to shut
function L.close(rec, id)
    local u, side = L.unit(rec), sideOf(id)
    if not (u and side) then return false end
    if L.mp() then
        if D().isGone(u, side) then return false end
        return L.ask(rec, id, false)
    end
    if not D().set(u, side, false) then return false end
    persist(u, side)
    L.counts.closed = L.counts.closed + 1
    play(rec, D().soundOf(LD().spec(id), false), id)
    return true
end

-- openBehind(rec, id): the door opens NOW, as he steps through it (the leave bar's end, owner
-- 2026-11-02: not before the bar), and shuts behind him once it has swung open -- or after
-- L.CLOSE_BEHIND_MS of real time whatever the swing did. A broken door: nothing to open or shut.
L.CLOSE_BEHIND_MS = 600
L._behind = {}
function L.openBehind(rec, id)
    -- W7c: on a connected client the server opens it and shuts it behind him -- his `release { door }` says so
    if L.mp() then return true end
    if not L.open(rec, id) then return false end
    local now = getTimestampMs and getTimestampMs() or 0
    L._behind[#L._behind + 1] = { rec = rec, id = id, at = now }
    return true
end
local function closeBehindTick(now)
    local i = 1
    while i <= #L._behind do
        local b = L._behind[i]
        if L.frac(b.rec, b.id) >= 1 or now - b.at >= L.CLOSE_BEHIND_MS then
            L.close(b.rec, b.id)
            table.remove(L._behind, i)
        else
            i = i + 1
        end
    end
end

--------------------------------------------------------------------------
-- the swing and the shake, on the real clock (a client timer is never a count of OnTicks)
--------------------------------------------------------------------------
L._t = nil
function L.tick()
    -- no locomotive near any player (RR_Near, 2026-11-04) and no door waiting to shut behind a man
    local N = RR.Near
    if N and N.idle() and not (L._behind and #L._behind > 0) then L._t = nil; return end
    local now = getTimestampMs and getTimestampMs() or 0
    local dt = L._t and (now - L._t) / 1000 or 0
    L._t = now
    if dt < 0 then dt = 0 elseif dt > 0.25 then dt = 0.25 end
    if not (L.active() or L.mp()) then return end
    if L.active() and #L._behind > 0 then closeBehindTick(now) end
    local DD, dc = RR.DoorDamage, DC()
    for _, rec in ipairs((RR.TrainEntity and RR.TrainEntity.active) or {}) do
        local u = rec.animal and L.unit(rec)
        if u and u.doors then
            D().step(u, dt)
            if DD and DD.shakeStep then
                for _, s in pairs(u.doors) do
                    if s.shake and s.shake.on then DD.shakeStep(s.shake, dt, dc and dc.rnd) end
                end
            end
        end
    end
end

-- pose(rec, id) -> the door's spec and its state (for RR_Trucks: the swing and the shake)
function L.pose(rec, id)
    local u, ld = L.unit(rec), LD()
    local spec = ld and ld.spec(id)
    if not (u and spec) then return nil end
    return spec, u, u.doors and u.doors[spec.side]
end

--------------------------------------------------------------------------
-- phase 8's door, for W5: a blow (the caboose's own), and the console's way to try it
--------------------------------------------------------------------------
-- heard(args): W7a -- the server moved her door: `locodoor { id, door, t, x, y, z }` -- the target at once, its
-- sound at the doorway (every client)
function L.recOf(id)
    for _, rec in ipairs((RR.TrainEntity and RR.TrainEntity.active) or {}) do
        if rec.id == id then return rec end
    end
    return nil
end
function L.heard(args)
    if not args then return false end
    local rec = L.recOf(args.id)
    local u, side = rec and L.unit(rec), sideOf(args.door)
    local open = tonumber(args.t) == 1
    if u and side then D().set(u, side, open) end
    L.heardN = L.heardN + 1
    local name = D().soundOf(LD().spec(args.door), open)
    local dc = DC()
    if name and dc and dc.playAt and args.x and args.y then
        dc.playAt(rec, name, tonumber(args.x), tonumber(args.y), tonumber(args.z) or 0)
    end
    return u ~= nil
end
-- heardBang(args): W7e -- a zombie banged on her shut door (the server rolled it and took the hp): the thump
-- at the doorway and the shake, on every client
function L.heardBang(args)
    if not args then return false end
    local rec = L.recOf(args.id)
    local u, side, dc = rec and L.unit(rec), sideOf(args.door), DC()
    if u and side and dc and dc.shake then dc.shake(u, side) end
    L.bangsHeard = L.bangsHeard + 1
    local E = RR.EndBoard
    local name = (E and E.C and E.C.BANG_SOUND) or "ZombieThumpMetal"
    if dc and dc.playAt and args.x and args.y then
        dc.playAt(rec, name, tonumber(args.x), tonumber(args.y), tonumber(args.z) or 0)
    end
    return u ~= nil
end

function L.bang(rec, id, near, onSquare)
    local u, side, dc = L.unit(rec), sideOf(id), DC()
    if not (u and side and dc and dc.bang and rec.lastPose) then return false end
    if dc.shake then dc.shake(u, side) end
    L.counts.bangs = L.counts.bangs + 1
    local broke = dc.bang(rec, u, side, rec.lastPose, nil, near, onSquare)
    if broke then
        L.counts.broken = L.counts.broken + 1
        say("%s door BROKEN", tostring(id))
    end
    return broke
end

--------------------------------------------------------------------------
-- hanging a new door (RR_DoorInstallAction, from "loco" = her landing at that door, or
-- "locoGround" = the ground beside her through Inspect)
--------------------------------------------------------------------------
L.GROUND_REACH = 2.0       -- RR_DieselFluidBridge.REACH_TILES

function L.installState(p, rec, u, side, from)
    local w = W()
    local standing = true
    if w and w.standing then standing = w.standing(rec) == true end
    local s = { inCab = (RR.Ride and RR.Ride.current) ~= nil, moving = not standing,
                present = not D().isGone(u, side) }
    if from == "locoGround" then
        local d = RR.Ride and RR.Ride.hullDistOf and RR.Ride.hullDistOf(p, rec)
        s.far = (w and w.onHer and w.onHer()) or not (d and d <= L.GROUND_REACH)
    else
        local r, id = nil, nil
        if w and w.doorTarget then r, id = w.doorTarget(p) end
        s.far = not (r == rec and sideOf(id) == side)
    end
    return s
end

-- the context menu on her landing at a broken door: "Install a door: Front"
local function onFill(playerNum, context, worldobjects, test)
    if not (L.active() or L.mp()) then return end
    local p = getSpecificPlayer and getSpecificPlayer(playerNum)
    if not p or p ~= getPlayer() then return end
    if RR.Ride and RR.Ride.current then return end
    local V = RR.View
    local how = (V and V.clickPlan) and V.clickPlan(p) or "screen"
    if how == "none" then return end
    local w = W()
    if not (w and w.doorTarget) then return end
    local rec, id = w.doorTarget(p)
    if not rec or not L.isGone(rec, id) then return end
    local dc = DC()
    if not (dc and dc.addInstall) then return end
    if test then return ISWorldObjectContextMenu.setTest() end
    dc.addInstall(context, p, rec, nil, L.unit(rec), sideOf(id), "loco", "IGUI_RR_DoorInstallEnd",
                  getText("IGUI_RR_DoorName_" .. tostring(LD().NAME[id])))
end
L._onFill = onFill
if Events and Events.OnFillWorldObjectContextMenu then Events.OnFillWorldObjectContextMenu.Add(onFill) end
if RR.View and RR.View.addMenuProbe then RR.View.addMenuProbe("loco door", onFill) end

--------------------------------------------------------------------------
-- console
--------------------------------------------------------------------------
local function nearest()
    local p = getPlayer()
    local best, bd = nil, nil
    for _, rec in ipairs((RR.TrainEntity and RR.TrainEntity.active) or {}) do
        if rec.animal and p then
            local d = (rec.animal:getX() - p:getX()) ^ 2 + (rec.animal:getY() - p:getY()) ^ 2
            if not bd or d < bd then best, bd = rec, d end
        end
    end
    return best
end
function L.openNearest(id) local r = nearest(); return r and L.open(r, id or "F") end
function L.closeNearest(id) local r = nearest(); return r and L.close(r, id or "F") end
function L.breakDoor(id)
    local r = nearest()
    local u, side = r and L.unit(r), sideOf(id or "F")
    if not (u and side) then return false end
    D().setGone(u, side)
    persist(u, side)
    say("%s door broken from the console", tostring(id or "F"))
    return true
end
function L.bangNearest(id) local r = nearest(); return r and L.bang(r, id or "F", 8, 1) end

function L.report()
    print(string.format("[Railroader] loco doors: active=%s  opened=%d closed=%d bangs=%d broken=%d",
        tostring(L.active()), L.counts.opened, L.counts.closed, L.counts.bangs, L.counts.broken))
    -- W7-0: on a connected client her doors are the server's (frame fields ld / ldh)
    if RR.MPClient and RR.MPClient.locoDoorApplied then
        print(string.format("    multiplayer (W7): mp=%s  doors from the server's ld/ldh, applied %d time(s); asked %d, heard %d, bangs heard %d",
            tostring(L.mp()), RR.MPClient.locoDoorApplied, L.asked, L.heardN, L.bangsHeard))
    end
    for _, rec in ipairs((RR.TrainEntity and RR.TrainEntity.active) or {}) do
        local u = L.unit(rec)
        if u then
            for _, id in ipairs(LD().ORDER) do
                local side = sideOf(id)
                local hp, max = D().health(u, side)
                local md = nil
                pcall(function() md = rec.animal:getModData() end)
                print(string.format("    loco %s door %s (%s): %3.0f %% open, going %s, %s, saved %s=%s%s",
                    tostring(rec.id or "?"), id, LD().NAME[id], D().frac(u, side) * 100,
                    D().isOpen(u, side) and "OPEN" or "shut",
                    D().isGone(u, side) and "BROKEN (none)" or string.format("%d/%d hp", math.floor(hp + 0.5), math.floor(max + 0.5)),
                    D().key(side), tostring(md and md[D().key(side)]),
                    (u == rec._doorUnit) and "  [on the stand-in unit]" or ""))
            end
        end
    end
end

if Events and Events.OnTick then Events.OnTick.Add(L.tick) end

print("[Railroader] RR_LocoDoorsClient.lua: loaded OK (her cab doors, singleplayer)")
return L
