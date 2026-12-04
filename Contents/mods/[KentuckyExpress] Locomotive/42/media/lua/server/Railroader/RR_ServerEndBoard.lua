--***********************************************************************
-- Railroader / RR_ServerEndBoard -- the dedicated server's half of ZOMBIES ON A CABOOSE
-- (Task 3.F phase 8, owner 2026-10-13; ROLLING_STOCK_DESIGN 16.12).
--
-- A zombie is MOVED by the client that owns it (RR_EndBoarders there): a server write on an owned
-- zombie is undone by the owner's next packet (ENGINE_NOTES). What the server does, it does from
-- what it can see -- each zombie's x, y (accurate to a packet) and the doors, which it owns (5a):
--
--   * THE DOOR (owner: "в МП решает сервер"): a zombie at the face of a STANDING caboose's SHUT end
--     door for RR_EndBoard.C.PRESS_MIN may open it -- RR_EndBoard.opens over the sandbox's
--     ZombieLore.Cognition / DoorOpeningPercentage and the zombie's own roll, kept in its modData
--     (rrDoorRoll). The door goes through ServerTrain.zombieDoor -> applyDoorToggle, the player's own
--     path: saved, sent, heard. Never shut by a zombie.
--   * THE NOISE: a zombie banging on that door calls the others (addSound) -- this process's, since
--     sounds that steer AI are the authority's; every client plays the bang itself.
--   * THE RIDERS: the tick a caboose moves off, every zombie on its cabin, doorways or platforms (by
--     the plane -- a zombie's z is a byte on the wire, the server's copy stands at 0) is LATCHED to
--     it until it stands again; RR_ServerCollision's crush and clamp leave a latched one alone
--     (latchedTo). Its owner lays it down and pins it.
--
-- Loaded only on a dedicated server (server/ is loaded in singleplayer too: RR_ServerTrain's guard).
-- Knobs (live): RR.ServerEndBoard.enabled / .DOORS / .NOISE / .LATCH / .EVERY.
-- Instrument: /rrdump's "caboose zombies" line.
--***********************************************************************

if isClient() or not isServer() then return end

RR = RR or {}
local SEB = {}
RR.ServerEndBoard = SEB

SEB.enabled = true
SEB.DOORS = true
SEB.NOISE = true
SEB.LATCH = true
SEB.EVERY = 0.2             -- s between passes (a door and a noise are not per-frame facts)
SEB.REACH = 9               -- tiles round a caboose's centre a zombie is looked at

SEB.press = {}              -- zombie -> { carId, s, t, bang }
SEB.latch = {}              -- zombie -> car id (the caboose it rides)
SEB.wasStanding = {}        -- car id -> standing at the last pass
-- (2026-11-02) a rider stays latched this long AFTER its caboose stands: RR_ServerCollision's crush keeps
-- sweeping for ROLL_GRACE (1 s) past the stop and kills any body lying in the hull -- and the riders are
-- still lying on the floor then. The singleplayer half is RR_EndBoarders.rides, the locomotive's
-- RR_LocoBoarders.rides. 0 = let go the pass it stands (the old rule).
SEB.LATCH_HOLD = 1.5
SEB.standT = {}             -- car id -> s it has stood since it last moved
SEB.stats = { opened = 0, pressing = 0, noises = 0, latched = 0 }

local acc, lastMs = 0, nil

local function standing(rec)
    if rec.isCut then return true end
    local V = (RR.CarInterior and RR.CarInterior.C and RR.CarInterior.C.V_STAND) or 0.05
    return math.abs((rec.drive and rec.drive.v) or 0) < V
end

local function cognition()
    local zl = SandboxVars and SandboxVars.ZombieLore
    return zl and tonumber(zl.Cognition) or 3, zl and tonumber(zl.DoorOpeningPercentage) or 0
end

local function rollOf(z)
    local r = nil
    pcall(function()
        local md = z:getModData()
        r = md.rrDoorRoll
        if r == nil then r = ZombRandFloat(0, 1); md.rrDoorRoll = r end
    end)
    return r or 1
end

-- latchedTo(e, z): is this zombie riding one of e's cabooses (latched when it moved off)?
function SEB.latchedTo(e, z)
    local id = SEB.latch[z]
    if not id then return false end
    for _, u in ipairs(e.units or {}) do if u.id == id then return true end end
    return false
end

-- thumpers(zl, n, x, y) -> zombies within RR_DoorDamage.C.NEAR_R of (x, y) (the banger included:
-- IsoMovingObject.getSurroundingThumpers), and those on its square (ThumpState's repeat)
function SEB.thumpers(zl, n, x, y)
    local R = (RR.DoorDamage and RR.DoorDamage.C.NEAR_R) or 1.5
    local near, sq = 0, 0
    local fx, fy = math.floor(x), math.floor(y)
    for k = 0, n - 1 do
        local z = zl:get(k)
        if z and not z:isDead() then
            local zx, zy = z:getX(), z:getY()
            if (zx - x) ^ 2 + (zy - y) ^ 2 < R * R then near = near + 1 end
            if math.floor(zx) == fx and math.floor(zy) == fy then sq = sq + 1 end
        end
    end
    return math.max(1, near), math.max(1, sq)
end

local function pass(dt)
    local ST, Eb, I, D, Body = RR.ServerTrain, RR.EndBoard, RR.CarInterior, RR.CarDoor, RR.Body
    if not (ST and ST.records and Eb and I and D and Body) then return end
    local cell = getCell()
    local zl = cell and cell:getZombieList()
    local n = zl and zl:size() or 0
    local seen = {}
    local cog, pct = cognition()
    for _, rec in ipairs(ST.records()) do
        local st = standing(rec)
        for i, u in ipairs(rec.units or {}) do
            local g = I.geom(u.kind)
            if g and I.isEnd(g) and u.animal then
                local pose = D.drawnPose(Body.trainPose(rec, i), u.f == true)
                if pose then
                    local op, on = Eb.endOpen(u)
                    local justMoved = (not st) and SEB.wasStanding[u.id] == true
                    for k = 0, n - 1 do
                        local z = zl:get(k)
                        if z and not z:isDead() then
                            local zx, zy = z:getX(), z:getY()
                            if (zx - pose.x) ^ 2 + (zy - pose.y) ^ 2 <= SEB.REACH * SEB.REACH then
                                local lu, lw = I.toLocal(pose, zx, zy)
                                local kind = Eb.where(g, lu, lw, op, on)
                                if st and SEB.enabled then
                                    local s = (lu >= 0) and 1 or -1
                                    local open
                                    if s > 0 then open = op else open = on end
                                    local inside = (kind == "cab")
                                    if not open and (kind == "plat" or inside) and Eb.pressing(g, lu, lw, s, inside) then
                                        seen[z] = true
                                        local pr = SEB.press[z]
                                        if not pr or pr.carId ~= u.id or pr.s ~= s then
                                            pr = { carId = u.id, s = s, t = 0, bang = Eb.bangDelay(ZombRandFloat(0, 1)) * 0.5 }
                                            SEB.press[z] = pr
                                        end
                                        pr.t = pr.t + dt
                                        pr.bang = pr.bang - dt
                                        if pr.bang <= 0 then
                                            pr.bang = Eb.bangDelay(ZombRandFloat(0, 1))
                                            -- phase 8 (owner 2026-10-15): the bang DAMAGES the door,
                                            -- vanilla's IsoThumpable.Thump arithmetic (RR_ServerDoorWork)
                                            local SDW = RR.ServerDoorWork
                                            local side = Eb.doorSide(u.kind, s)
                                            if SDW and SDW.bang and side then
                                                local near, sq = SEB.thumpers(zl, n, zx, zy)
                                                SDW.bang(rec, i, u, side, near, sq)
                                            end
                                            if SEB.NOISE and addSound then
                                                pcall(addSound, z, math.floor(zx), math.floor(zy), 0, Eb.C.NOISE_R, Eb.C.NOISE_R)
                                                SEB.stats.noises = SEB.stats.noises + 1
                                            end
                                        end
                                        if SEB.DOORS and Eb.opens({ cognition = cog, doorPct = pct, roll = rollOf(z), pressT = pr.t }) then
                                            local side = Eb.doorSide(u.kind, s)
                                            if side and ST.zombieDoor and ST.zombieDoor(rec, i, u, side, string.format("roll %.2f, cognition %d", rollOf(z), cog)) then
                                                SEB.stats.opened = SEB.stats.opened + 1
                                            end
                                        end
                                    end
                                elseif justMoved and SEB.LATCH and Eb.rideKind(kind) == "ride" then
                                    SEB.latch[z] = u.id
                                    SEB.stats.latched = SEB.stats.latched + 1
                                end
                            end
                        end
                    end
                    if st then
                        -- standing again: every rider of this car is let go (its owner gets it up) -- once
                        -- the crush's grace past the stop is over (LATCH_HOLD)
                        SEB.standT[u.id] = (SEB.standT[u.id] or 0) + dt
                        if SEB.standT[u.id] > SEB.LATCH_HOLD then
                            for z, id in pairs(SEB.latch) do if id == u.id then SEB.latch[z] = nil end end
                        end
                    else
                        SEB.standT[u.id] = 0
                    end
                    SEB.wasStanding[u.id] = st
                end
            end
        end
    end
    for z in pairs(SEB.press) do if not seen[z] then SEB.press[z] = nil end end
    for z in pairs(SEB.latch) do
        local ok, dead = pcall(function() return z:isDead() end)
        if not ok or dead then SEB.latch[z] = nil end
    end
    local np = 0
    for _ in pairs(SEB.press) do np = np + 1 end
    SEB.stats.pressing = np
end
SEB.pass = pass

function SEB.tick()
    local now = getTimestampMs and getTimestampMs() or 0
    local dt = lastMs and math.max(0, math.min(1, (now - lastMs) / 1000)) or 0
    lastMs = now
    acc = acc + dt
    if acc < SEB.EVERY then return end
    local step = acc
    acc = 0
    local ok, err = pcall(pass, step)
    if RR.ServerDoorWork and RR.ServerDoorWork.flush then pcall(RR.ServerDoorWork.flush) end
    if not ok then
        if not SEB._said then SEB._said = true; print("[Railroader] server caboose zombies: the pass threw: " .. tostring(err)) end
    end
end

-- dumpLines(out): /rrdump
function SEB.dumpLines(out)
    local nl = 0
    for _ in pairs(SEB.latch) do nl = nl + 1 end
    local cog, pct = cognition()
    out[#out + 1] = string.format("caboose zombies (phase 8): enabled=%s doors=%s; cognition %d, door-opening %d%%; pressing a shut door now %d, doors opened %d, noises %d, riders latched %d (now %d)",
        tostring(SEB.enabled), tostring(SEB.DOORS), cog, pct, SEB.stats.pressing, SEB.stats.opened, SEB.stats.noises,
        SEB.stats.latched, nl)
end

Events.OnTick.Add(SEB.tick)

print("[Railroader] RR_ServerEndBoard.lua: loaded OK (zombies on a caboose, the server's half)")

return SEB
