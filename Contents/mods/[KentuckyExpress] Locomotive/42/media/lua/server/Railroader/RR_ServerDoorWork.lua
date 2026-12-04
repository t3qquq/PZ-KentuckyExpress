--***********************************************************************
-- Railroader / RR_ServerDoorWork -- the dedicated server's half of A CABOOSE'S END DOOR BROKEN BY
-- ZOMBIES AND PUT BACK BY A MAN (Task 3.F phase 8, owner 2026-10-15; ROLLING_STOCK_DESIGN 16.13).
-- The rules are RR_DoorDamage's (pure), the bag is RR_DoorKit's (shared), the door's state
-- RR_CarDoor's; this file is the authority's adapter and nothing else decides.
--
--   * DAMAGE: RR_ServerEndBoard sees a zombie bang on a shut end door (the server owns the doors,
--     5a) and calls bang() here: the door loses RR_DoorDamage.bangDamage for that bang, measured off
--     the server's own zombie list. The save and the clients are told at most every SEND_EVERY
--     seconds while it is being hit (Inspect on a client reads it off the wire), at once when it
--     BREAKS: the door is gone, saved, `cardoorbroke { a, side, x, y, z }` to every client (the
--     BreakDoor sound at the doorway and the state at once; the car's wire entry says the same).
--   * INSTALL: C->S `cardoorfix { car, side }` -- an ADDRESS, never a conclusion. The server
--     re-measures everything (RR_DoorDamage.refusal in its order: the cab (AQ), the caboose
--     standing, him at THAT doorway (its platform or inside at it -- RR_CarDoor.at -- or on the
--     ground beside the car, which is where Inspect is offered from), a door there already), then
--     RR_DoorKit.install reads HIS skill and bag, spends the vanilla inputs, pays the XP and hands
--     back the door's health. Answer `cardoorfixed { a, side, x, y, z, hp, by }` to every client --
--     the completion sound at the doorway and the door hung, shut, at once.
-- Loaded only on a dedicated server (server/ is loaded in singleplayer too: RR_ServerTrain's guard).
-- Knobs (live): RR.ServerDoorWork.enabled / .SEND_EVERY / .GROUND_REACH / .PACE.
--***********************************************************************

if isClient() or not isServer() then return end

RR = RR or {}
local SDW = {}
RR.ServerDoorWork = SDW

SDW.enabled = true
SDW.SEND_EVERY = 2.0         -- s: a door being hit is saved and told at most this often
SDW.GROUND_REACH = 4.0       -- tiles from the car's hull a man on the ground hangs it from (the
                             -- client's 2.0 plus the server's slack -- RR_ServerTrain's REPAIR_REACH)
SDW.GROUND_Z = 0.2           -- levels: "on the ground" -- a caboose's floor is 0.46 up, so a man on
                             -- its platform is NOT beside the car (he hangs it as a man at the doorway)
SDW.PACE = 0.5               -- a man's next door no sooner than this share of the bar after his last
SDW.stats = { bangs = 0, hp = 0, broke = 0, fixed = 0, refused = 0 }

SDW.dirty = {}               -- u -> rec: hit since its last send
SDW.sentAt = setmetatable({}, { __mode = "k" })   -- u -> ms of its last send
local paceAt = {}

local function now() return getTimestampMs and getTimestampMs() or 0 end

local function send(rec, u)
    -- Task 3.H W7: HER door is saved on her animal and rides the frame (`ld` / `ldh`): no car event for it
    if u and u.kind == "loco" then
        local a = u.animal or (rec and rec.animal)
        if a and RR.CarDoor then pcall(RR.CarDoor.writeMd, a:getModData(), u) end
        return
    end
    if not (RR.ServerTrain and RR.ServerTrain.carIO) then return end
    pcall(function() RR.ServerTrain.carIO(rec).persistUnit(u) end)
    if rec.isCut and RR.ServerTrain.cutChanged then pcall(RR.ServerTrain.cutChanged, rec) end
end

-- unitId(rec, u): the id a client finds the door's unit by -- HER id for her own unit (Task 3.H W7a: a bare
-- record's door unit may be a stand-in with no id of its own; RR_CarDoorClient.findUnit falls back to her)
function SDW.unitId(rec, u)
    if u and u.kind == "loco" and rec and rec.id ~= nil then return rec.id end
    return u and u.id
end

local function doorPoint(rec, i, u, side)
    local D, Int, Body = RR.CarDoor, RR.CarInterior, RR.Body
    if u and u.kind == "loco" and RR.LocoDoors then
        local SL = RR.ServerLocoWalk
        local pose = SL and SL.pose(rec)
        if not pose then return nil end
        local x, y = RR.LocoDoors.doorPoint(pose, RR.LocoDoors.ID[side], SL.size(rec))
        return x, y, pose.z or 0, pose
    end
    local pose = D.drawnPose(Body.trainPose(rec, i), u.f == true)
    if not pose then return nil end
    local x, y = D.world(pose, u, D.spec(u.kind, side), Int.geom(u.kind))
    return x, y, pose.z or 0, pose
end

-- bang(rec, i, u, side, near, onSquare): ONE BANG of a zombie on that shut door. Returns true
-- the bang that broke it.
function SDW.bang(rec, i, u, side, near, onSquare)
    local D, DD, Kit = RR.CarDoor, RR.DoorDamage, RR.DoorKit
    if not (SDW.enabled and D and DD and Kit and DD.C.ENABLED) then return false end
    if not DD.thumpOn(SandboxVars) then return false end
    if not D.spec(u.kind, side) or D.isGone(u, side) or D.isOpen(u, side) then return false end
    local dmg = DD.bangDamage(near, onSquare, Kit.mult())
    local _, broke = D.damage(u, side, dmg)
    SDW.stats.bangs, SDW.stats.hp = SDW.stats.bangs + 1, SDW.stats.hp + dmg
    if broke then
        SDW.dirty[u] = nil
        SDW.stats.broke = SDW.stats.broke + 1
        send(rec, u)
        local x, y, z = doorPoint(rec, i, u, side)
        sendServerCommand("RailroaderMP", "cardoorbroke", { a = SDW.unitId(rec, u), side = side, x = x, y = y, z = z })
        print(string.format("[Railroader] car %s: the %s door was BROKEN by zombies", tostring(u.id),
                            D.name(D.spec(u.kind, side))))
        return true
    end
    SDW.dirty[u] = rec
    return false
end

-- flush(): every door hit since its last send and not sent for SEND_EVERY is saved and told
function SDW.flush()
    local t = now()
    for u, rec in pairs(SDW.dirty) do
        if t - (SDW.sentAt[u] or -1e12) >= SDW.SEND_EVERY * 1000 then
            send(rec, u)
            SDW.sentAt[u] = t
            SDW.dirty[u] = nil
        end
    end
end

-- installState(player, rec, i, u, side) -> the table RR_DoorDamage.refusal reads
function SDW.installState(player, rec, i, u, side)
    local ST, D = RR.ServerTrain, RR.CarDoor
    if u and u.kind == "loco" then return SDW.locoInstallState(player, rec, u, side) end
    local s, _, _ = ST.carDoorState(player, rec, i, u, side)
    -- at the doorway (its platform or inside at it -- carDoorState's own reach) OR on the ground
    -- beside the car (Inspect's place): never from a deck, so the ground reach asks onDeck
    if s.far then
        local onDeck = ST.onDeck and ST.onDeck(player) ~= nil
        local d = ST.unitHullDistance and ST.unitHullDistance(rec, i, player:getX(), player:getY())
        if not onDeck and d and d <= SDW.GROUND_REACH and (player:getZ() or 0) < SDW.GROUND_Z then s.far = false end
    end
    s.present = not D.isGone(u, side)
    return s
end

-- install(player, args) -> ok, reasonKey
function SDW.install(player, args)
    local ST, D, DD, Kit = RR.ServerTrain, RR.CarDoor, RR.DoorDamage, RR.DoorKit
    if not (SDW.enabled and ST and D and DD and Kit and ST.findCar) then return false, "IGUI_RR_CarDoorFar" end
    local rec, i, u = ST.findCar(args and args.car)
    -- Task 3.H W7a: HER cab door (args.loco: her id), from her landing at it or from the ground beside her
    if args and args.loco and ST.findUnit and ST.locoDoorUnit then
        local r2, i2, _, head = ST.findUnit(args.car)
        if r2 and head then rec, i, u = r2, i2, ST.locoDoorUnit(r2) end
    end
    local side = tonumber(args and args.side)
    if not (rec and u and (side == -1 or side == 1) and D.spec(u.kind, side)) then return false, "IGUI_RR_CarDoorFar" end
    local who = tostring(player:getUsername())
    local pid = tostring(player:getOnlineID())
    local paceMs = DD.installTime(false) / 48 * 1000 * SDW.PACE
    if paceAt[pid] and now() - paceAt[pid] < paceMs then return false, "IGUI_RR_RepairNotPossible" end
    local hp, why, key = Kit.install(player, SDW.installState(player, rec, i, u, side))
    if not hp then
        SDW.stats.refused = SDW.stats.refused + 1
        print(string.format("[Railroader] door install refused for %s at car %s side %d -- %s", who, tostring(u.id), side, tostring(key)))
        return false, why
    end
    paceAt[pid] = now()
    D.install(u, side, hp)
    SDW.dirty[u] = nil
    send(rec, u)
    SDW.stats.fixed = SDW.stats.fixed + 1
    local x, y, z = doorPoint(rec, i, u, side)
    local by = nil
    pcall(function() by = player:getOnlineID() end)
    sendServerCommand("RailroaderMP", "cardoorfixed", { a = SDW.unitId(rec, u), side = side, x = x, y = y, z = z, hp = hp, by = by })
    print(string.format("[Railroader] car %s: a new %s door hung by %s (%d hp)", tostring(u.id),
                        D.name(D.spec(u.kind, side)), who, hp))
    return true
end

-- locoInstallState(player, rec, u, side) -> RR_DoorDamage.refusal's table for HER door (Task 3.H W7a): at
-- that door's landing (latched on her walkway at it) or on the ground within GROUND_REACH of her hull; never
-- from her cab, never while she moves
function SDW.locoInstallState(player, rec, u, side)
    local SL, D = RR.ServerLocoWalk, RR.CarDoor
    local oid = SL and SL.oidOf(player)
    local s = { inCab = SL ~= nil and SL.seated(rec, oid), moving = SL ~= nil and SL.moving(rec),
                present = not D.isGone(u, side), far = true }
    local id = RR.LocoDoors and RR.LocoDoors.ID[side]
    if SL and SL.atDoor(oid, rec, id) then
        s.far = false
    elseif not (SL and SL.walkers[oid]) then
        local pose = SL and SL.pose(rec)
        local g = RR.Body and RR.Body.trainGauge and RR.Body.trainGauge(rec, nil, SL.size(rec))
        if pose and g and RR.Body.hullDistanceBox then
            local d = RR.Body.hullDistanceBox(pose, g.hh, g.wh, player:getX(), player:getY())
            if d and d <= SDW.GROUND_REACH and (player:getZ() or 0) < SDW.GROUND_Z then s.far = false end
        end
    end
    return s
end

-- dumpLines(out): /rrdump
function SDW.dumpLines(out)
    local s = SDW.stats
    local nd = 0
    for _ in pairs(SDW.dirty) do nd = nd + 1 end
    out[#out + 1] = string.format("caboose doors (phase 8): enabled=%s thump-on-construction=%s; bangs %d (%.1f hp), broken %d, hung %d, refused %d, unsent %d",
        tostring(SDW.enabled), tostring(RR.DoorDamage and RR.DoorDamage.thumpOn(SandboxVars)), s.bangs, s.hp,
        s.broke, s.fixed, s.refused, nd)
end

print("[Railroader] RR_ServerDoorWork.lua: loaded OK (a caboose's end doors, the server's half)")

return SDW
