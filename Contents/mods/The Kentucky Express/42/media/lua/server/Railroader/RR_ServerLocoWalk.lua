--***********************************************************************
-- Railroader / RR_ServerLocoWalk -- HER WALKWAYS ON A DEDICATED SERVER (Task 3.H stage W7, owner
-- 2026-11-02; docs/LOCO_WALK_DESIGN.md §11).
--
-- The singleplayer walk (RR_LocoWalkClient, RR_LocoDoorsClient, RR_LocoBoarders) runs on the player's own
-- client in multiplayer too -- his client owns his body. What this file adds is what only the server can
-- own, by the caboose's and the boxcar's proven schemes (5c-1/5c-2, phase 8/9):
--   * THE MAN ON HER (W7b/W7d) -- his client CLAIMS it: `locodeck { id, u, w }` (her id, his point in her
--     frame; id nil = off her), on a change, ~5 Hz while she moves, every 2 s at a stand (his height is not
--     on the wire: a player's z is a byte). The server re-measures: at a stand his own copy must be within
--     PLAN_SLACK of the point he claims; on the move the claim decides (his copy lags tiles behind) and the
--     server CARRIES its copy onto that point (the boxcar's DECK_CARRY). Latched = held at the zone's height
--     (RR_SeatHold), spared the crush (RR_ServerCollision.aboard), counted by her sight walls
--     (RR_SightWall.occupied) and her steel floor markers, hurt by a full stop with no cab round him, and
--     named to the observers in `dk` while she moves ({ o, a = her id, u, w, l = 1 }).
--     Let go only by an explicit event (run 4 #11's rule): his claim says off / another loco, he jumped,
--     he is not online, she is gone, or -- standing -- no fresh claim for CLAIM_TTL_MS.
--   * HER DOORS (W7a/W7c) -- the state on her own unit (RR_ServerTrain.locoDoorUnit), saved on her animal
--     with singleplayer's keys, on the wire as `ld`/`ldh` (W7-0). `locodoor { id, door, open, seq }` from a
--     man latched on her at that door (open) or anywhere on her / in her cab (close); every change goes to
--     every client as `locodoor { id, door, t, x, y, z }` (the target at once, the sound at the doorway).
--     Boarding names its door (RR_ServerTrain's `board`): the server seats a man latched on her at that
--     door's landing and shuts it behind him. Leaving names its door (`release`): allowed on the move, the
--     control stand untouched (owner: as in singleplayer), the door opened and shut behind him; he is
--     latched on that door's landing at once (his claim follows).
--   * THE JUMP (W7d) -- `locojump { id, run, sprint }`: priced here on the server's speed of her
--     (RR_ServerTrain.jumpPrice, the boxcar's own rule), the jump grace keeping the crush off his lagging copy.
--   * ZOMBIES AT HER DOORS (W7e) -- every zombie is moved by the client that owns it (RR_LocoBoarders there);
--     the server sees each one's x, y to a packet and judges it by the PLANE (a zombie's z is a byte): at a
--     STANDING locomotive with somebody seated in her cab, a zombie at a shut door's press point presses, its
--     own roll may open it (RR_EndBoard.opens, the caboose's rule), the rest bang (RR_ServerDoorWork.bang,
--     900 hp, a noise, `locobang` to every client for the thump and the shake). A zombie standing on her
--     zones is not thrown off by the server's clamp (holdsZombie), and the ones on her when she moves off
--     are latched riders the crush spares (latchedTo).
--   * BODIES (W7e, owner's decision 5) -- `lococorpse { id, x, y }` from the clients that see a body on her as
--     she moves off: the server moves it to the ground -- beside her flank on its own side, or, from the
--     cab, outside the nearer door (a deliberate SP/MP divergence: singleplayer lays it back on the floor).
--
-- Loaded only on a dedicated server (server/ is loaded in singleplayer too: RR_ServerTrain's guard). Every
-- function is a field (RR_ServerTrain's main chunk is at Kahlua's local ceiling; this file has its own).
-- Knobs (live): RR.ServerLocoWalk.enabled / .STRICT_BOARD / .ZOMBIES / .BODIES. /rrdump: dumpLines.
--***********************************************************************

if isClient() or not isServer() then return end

RR = RR or {}
local S = {}
RR.ServerLocoWalk = S

S.enabled = true
S.STRICT_BOARD = true        -- owner's decision 6: a `board` with no door from a man not on her is refused
S.ZOMBIES = true
S.BODIES = true
S.CLAIM_TTL_MS = 6000        -- standing: a claim not refreshed for this long lets go of him
S.PLAN_SLACK = 3.0           -- tiles: standing, his copy within this of the point he claims
S.DOOR_REACH = 0.9           -- RR_LocoWalkClient.DOOR_REACH
S.DOOR_SLACK = 1.0           -- tiles past it a door request / a board is honoured (his point is a packet old)
S.CLOSE_BEHIND_MS = 600      -- RR_LocoDoorsClient.CLOSE_BEHIND_MS: the door shuts behind a man who left
S.JUMP_QUIET_MS = 1000       -- after a jump his stale claims are not taken
S.JUMP_GRACE_MAX_MS = 30000
S.JUMP_CLEAR_MS = 500
S.HURT_PROTECTION = 1.0      -- RR_LocoWalkClient.HURT_PROTECTION: no cab round a man on her walkway
S.EVERY = 0.2                -- s between zombie passes
S.PRESS_R = 0.6              -- tiles from a door's press point a zombie presses it
S.LATCH_HOLD = 1.5           -- s a rider stays latched after she stands (the crush's grace past the stop)
S.REPEAT_R, S.REPEAT_MS = 0.75, 10000

S.walkers = {}               -- online id -> { id, rec, u, w, z, at, riding, name, door }
S.claims = {}                -- online id -> { id | false, u, w, at }
S.doorSeq = {}               -- online id -> the last `locodoor` seq taken
S.behind = {}                -- { rec, door, at }
S.jumpedAt = {}              -- online id -> ms
S.jumpGrace = {}             -- online id -> { id, at, clear }
S.press = {}                 -- zombie -> { id, door, t, bang }
S.zlatch = {}                -- zombie -> her id (a rider)
S.wasStanding = {}           -- her id -> bool
S.standT = {}                -- her id -> s standing
S.taken = {}                 -- { x, y, at } bodies moved lately (another client's report of the same body)
S.stats = { claims = 0, latched = 0, dropped = {}, doors = 0, doorRefused = 0, boards = 0, boardRefused = 0,
            leaves = 0, jumps = 0, hurt = 0, pressing = 0, opened = 0, bangs = 0, ridersLatched = 0,
            bodiesMoved = 0, bodiesRepeat = 0, bodiesMissed = 0, carried = 0 }
S.COMMANDS = { locodeck = true, locodoor = true, locojump = true, lococorpse = true }

function S.now() return getTimestampMs and getTimestampMs() or 0 end
local function LW() return RR.LocoWalk end
local function LD() return RR.LocoDoors end
local function D() return RR.CarDoor end
local function ST() return RR.ServerTrain end

function S.oidOf(p)
    local oid = nil
    pcall(function() oid = p:getOnlineID() end)
    return oid
end
function S.nameOf(p)
    local n = "?"
    pcall(function() n = tostring(p:getUsername()) end)
    return n
end

-- find(id) -> her record (a locomotive, never a cut)
function S.find(id)
    id = tonumber(id)
    local T = ST()
    if not (id and T) then return nil end
    for _, e in ipairs(T.active or {}) do
        if e.id == id and not e.isCut then return e end
    end
    return nil
end

function S.size(e)
    local v = 0.7
    if e and e.animal then pcall(function() v = e.animal:getAnimalSize() end) end
    return v
end
function S.geom(e) return LW().geom(S.size(e)) end
function S.pose(e)
    if not e then return nil end
    local p = e.pose
    if p and p.x then return p end
    if e.animal then
        local x, y, z = 0, 0, 0
        pcall(function() x, y, z = e.animal:getX(), e.animal:getY(), e.animal:getZ() end)
        return { x = x, y = y, z = z, dirX = e.dirX or 1, dirY = e.dirY or 0 }
    end
    return nil
end
function S.speed(e) return math.abs((e and e.drive and e.drive.v) or 0) end
function S.moving(e)
    if not e or e.derailed then return false end
    return S.speed(e) > ((RR.LocoWalkClient and RR.LocoWalkClient.V_STAND) or 0.05)
end
function S.seated(e, oid)
    return oid ~= nil and (e.driver == oid or (e.passengers and e.passengers[oid] ~= nil))
end
function S.anySeated(e)
    if e.driver ~= nil then return true end
    if type(e.passengers) == "table" then
        for _ in pairs(e.passengers) do return true end
    end
    return false
end

--------------------------------------------------------------------------
-- THE MAN ON HER
--------------------------------------------------------------------------
-- claim(player, args): `locodeck { id, u, w }` -- id nil = off her
function S.claim(player, args)
    local oid = S.oidOf(player)
    if oid == nil then return false end
    local id = args and tonumber(args.id) or nil
    S.claims[oid] = { id = id or false, u = tonumber(args and args.u), w = tonumber(args and args.w), at = S.now() }
    S.stats.claims = S.stats.claims + 1
    return true
end

function S.drop(oid, why)
    local cur = S.walkers[oid]
    S.walkers[oid] = nil
    if not cur then return end
    local key = string.match(why, "^(.-)%s*[:(]") or why
    S.stats.dropped[key] = (S.stats.dropped[key] or 0) + 1
    print(string.format("[Railroader] off her walkway: %s (online %s) loco %s -- %s; she is at %.2f m/s",
        tostring(cur.name), tostring(oid), tostring(cur.id), why, S.speed(cur.rec)))
end

-- latch(oid, pl, e, u, w, why): he stands on her at (u, w) -- held at the zone's height
function S.latch(oid, pl, e, u, w, why)
    local g = S.geom(e)
    local r = LW().zoneOf(g, u, w, false, false)
    if not r then u, w = LW().clamp(g, u, w, false, false) end
    local cur = S.walkers[oid]
    if not (cur and cur.id == e.id) then
        cur = { id = e.id, rec = e, name = S.nameOf(pl) }
        S.walkers[oid] = cur
        S.stats.latched = S.stats.latched + 1
        print(string.format("[Railroader] %s is on her walkway (loco %s, %s) at u=%.2f w=%.2f",
            cur.name, tostring(e.id), tostring(why), u, w))
    end
    cur.rec, cur.u, cur.w, cur.at = e, u, w, S.now()
    return cur
end

-- put(pl, e, cur, carry): his copy at the zone's height; on the move ALSO on his point of her (the
-- boxcar's DECK_CARRY -- held by height alone his copy would chase her on foot and fall behind)
function S.put(pl, e, cur, carry)
    local pose = S.pose(e)
    if not pose then return end
    local g = S.geom(e)
    local dz = (pose.z or 0) + LW().standZ(g, cur.u, cur.w)
    cur.z = dz
    if carry then
        local wx, wy = LW().toWorld(pose, cur.u, cur.w)
        pcall(function() pl:setX(wx); pl:setY(wy); pl:setNextX(wx); pl:setNextY(wy) end)
        S.stats.carried = S.stats.carried + 1
    end
    pcall(function() pl:setZ(dz) end)
    if RR.SeatHold then pcall(RR.SeatHold.hold, pl, dz) end
end

-- hold(online): every sim tick (RR_ServerTrain.stepOnce, after deckHold)
function S.hold(online)
    if not (S.enabled and LW() and online) then return end
    local now = S.now()
    for oid, pl in pairs(online) do
        local c = S.claims[oid]
        if c and now - (c.at or 0) > S.CLAIM_TTL_MS then S.claims[oid], c = nil, nil end
        local cur = S.walkers[oid]
        local seated = false
        if cur and cur.rec then seated = S.seated(cur.rec, oid) end
        if seated then
            S.drop(oid, "seated in her cab")
        elseif cur and not S.find(cur.id) then
            S.drop(oid, "she is gone")
        elseif c and c.id == false and cur then
            S.drop(oid, "claim off")
        elseif c and c.id and cur and c.id ~= cur.id then
            S.drop(oid, "claim for another locomotive (" .. tostring(c.id) .. ")")
        end
        cur = S.walkers[oid]
        local jumped = S.jumpedAt[oid] and now - S.jumpedAt[oid] < S.JUMP_QUIET_MS
        if c and c.id and not jumped and c.u and c.w and not (cur and c.at <= (cur.claimAt or 0)) then
            local e = S.find(c.id)
            if e and not S.seated(e, oid) then
                local ok = S.moving(e)                    -- on the move the claim decides
                if not ok then
                    local pose = S.pose(e)
                    local x, y = pl:getX(), pl:getY()
                    local wx, wy = LW().toWorld(pose, c.u, c.w)
                    ok = (x - wx) ^ 2 + (y - wy) ^ 2 <= S.PLAN_SLACK * S.PLAN_SLACK
                end
                if ok then
                    cur = S.latch(oid, pl, e, c.u, c.w, S.moving(e) and "by his claim, she is rolling" or "re-measured in plan")
                    cur.claimAt = c.at
                elseif cur then
                    S.drop(oid, "standing: off her in plan")
                    cur = nil
                end
            end
        end
        cur = S.walkers[oid]
        if cur then
            local e = cur.rec
            local mv = S.moving(e)
            if not mv and not c and now - (cur.at or 0) > S.CLAIM_TTL_MS then
                S.drop(oid, "standing: no fresh claim")
            else
                cur.riding = mv
                S.put(pl, e, cur, mv)
            end
        end
    end
    for oid in pairs(S.walkers) do
        if not online[oid] then S.drop(oid, "not online") end
    end
    for oid in pairs(S.claims) do if not online[oid] then S.claims[oid] = nil end end
    S.tickBehind(now)
end

-- onHer(p) / spares(e, p): the crush's question (RR_ServerCollision.aboard)
function S.onHer(p)
    local oid = S.oidOf(p)
    return oid ~= nil and S.walkers[oid] or nil
end
function S.spares(e, p)
    if not S.enabled then return false end
    local oid = S.oidOf(p)
    if oid == nil then return false end
    local w = S.walkers[oid]
    if w and w.id == e.id then return true end
    -- the jump grace: his lagging copy is still under her
    local g = S.jumpGrace[oid]
    if g and g.id == e.id then
        local now = S.now()
        if now - g.at > S.JUMP_GRACE_MAX_MS then S.jumpGrace[oid] = nil; return false end
        local pad = (RR.CarInterior and RR.CarInterior.C and RR.CarInterior.C.JUMP_PAD) or 0.3
        if RR.Body and RR.Body.trainClearAt and not RR.Body.trainClearAt(e, S.size(e), p:getX(), p:getY(), pad) then
            g.clear = nil
            return true
        end
        g.clear = g.clear or now
        if now - g.clear >= S.JUMP_CLEAR_MS then S.jumpGrace[oid] = nil end
    end
    return false
end

-- occupied(rec): somebody walks on her (RR_SightWall.occupied: no walls on the squares he walks over)
function S.occupied(rec)
    if not (S.enabled and rec) then return false end
    for _, w in pairs(S.walkers) do if w.id == rec.id then return true end end
    return false
end

-- appendWire(e, out) -> out: her walkers into `dk` while she moves ({ o, a = her id, u, w, l = 1 })
function S.appendWire(e, out)
    if not (S.enabled and e and S.moving(e)) then return out end
    for oid, w in pairs(S.walkers) do
        if w.id == e.id then
            out = out or {}
            out[#out + 1] = { o = oid, a = e.id, l = 1, u = math.floor((w.u or 0) * 1000 + 0.5) / 1000,
                              w = math.floor((w.w or 0) * 1000 + 0.5) / 1000 }
        end
    end
    return out
end

-- floorWant(F, wanted): her walkways in steel under each man on a STANDING locomotive (RR_ServerCarFloor)
function S.floorWant(F, wanted)
    if not (S.enabled and F and F.locoSquares) then return end
    for _, w in pairs(S.walkers) do
        local e = w.rec
        if e and not S.moving(e) then
            local pose = S.pose(e)
            if pose then
                local x, y = LW().toWorld(pose, w.u, w.w)
                F.locoSquares(S.geom(e), pose, x, y, w.z or pose.z or 0, wanted)
            end
        end
    end
end

-- hurtWalkers(e, v, derailed, why) -> n: a FULL STOP under the men on her walkway, no cab round them
function S.hurtWalkers(e, v, derailed, why)
    local CI = RR.CrewInjury
    if not (S.enabled and CI and CI.hurt and e) or type(getOnlinePlayers) ~= "function" then return 0 end
    local n = 0
    local list = getOnlinePlayers()
    for k = 0, (list and list:size() or 0) - 1 do
        local p = list:get(k)
        local oid = S.oidOf(p)
        local w = oid ~= nil and S.walkers[oid]
        if w and w.id == e.id then
            local dmg = CI.hurt(p, v, derailed, tostring(why) .. ", standing on her walkway", S.HURT_PROTECTION,
                                CI.C and CI.C.TRAIN_FAC)
            if dmg and dmg > 0 then
                n = n + 1
                S.stats.hurt = S.stats.hurt + 1
                sendServerCommand(p, "RailroaderMP", "lococrash", { id = e.id, v = math.floor(v * 100 + 0.5) / 100, dmg = dmg })
            end
        end
    end
    return n
end

--------------------------------------------------------------------------
-- HER DOORS
--------------------------------------------------------------------------
function S.doorUnit(e)
    local T = ST()
    return T and T.locoDoorUnit and T.locoDoorUnit(e) or nil
end

-- setDoor(e, door, open, who, by) -> true when the door's target changed: saved, sent, heard
function S.setDoor(e, door, open, who, by)
    local u = S.doorUnit(e)
    local side = LD() and LD().SIDE[door or ""]
    if not (u and side) then return false end
    if not D().set(u, side, open and true or false) then return false end
    S.stats.doors = S.stats.doors + 1
    if e.animal then pcall(D().writeMd, e.animal:getModData(), u) end
    local T = ST()
    if T and T.doorsMoving then
        local listed = false
        for _, m in ipairs(T.doorsMoving) do if m.u == u then listed = true; break end end
        if not listed then T.doorsMoving[#T.doorsMoving + 1] = { rec = e, u = u } end
    end
    local pose = S.pose(e)
    local x, y = nil, nil
    if pose then x, y = LD().doorPoint(pose, door, S.size(e)) end
    sendServerCommand("RailroaderMP", "locodoor", { id = e.id, door = door, t = open and 1 or 0,
                      x = x, y = y, z = pose and pose.z or 0, by = by })
    print(string.format("[Railroader] loco %s: her %s door %s by %s", tostring(e.id), tostring(door),
                        open and "OPENING" or "CLOSING", tostring(who)))
    return true
end

-- atDoor(oid, e, door): latched on her, standing at that door's landing (his claimed point, re-measured
-- in plan when he was latched)
function S.atDoor(oid, e, door)
    local w = oid ~= nil and S.walkers[oid]
    if not (w and w.id == e.id) then return false end
    local d = LW().doorFor(S.geom(e), w.u, w.w, S.DOOR_REACH + S.DOOR_SLACK)
    return d == door
end

-- doorCommand(player, args): `locodoor { id, door, open, seq }`
function S.doorCommand(player, args)
    local e = S.find(args and args.id)
    local door = args and args.door
    if not (e and (door == "F" or door == "R")) then return false, "IGUI_RR_CarDoorFar" end
    local oid = S.oidOf(player)
    local seq = tonumber(args.seq)
    if seq and oid ~= nil then
        if S.doorSeq[oid] and seq <= S.doorSeq[oid] then return true end     -- a late packet: not ours to act on
        S.doorSeq[oid] = seq
    end
    local open = args.open == true
    local ok
    if open then
        ok = S.atDoor(oid, e, door)
    else
        ok = (oid ~= nil and S.walkers[oid] ~= nil and S.walkers[oid].id == e.id) or S.seated(e, oid)
    end
    if not ok then
        S.stats.doorRefused = S.stats.doorRefused + 1
        return false, "IGUI_RR_CarDoorFar"
    end
    S.setDoor(e, door, open, S.nameOf(player), oid)
    return true
end

-- openBehind(e, door): it opens now and shuts behind him (a man who left by it)
function S.openBehind(e, door, who)
    S.setDoor(e, door, true, who, nil)
    S.behind[#S.behind + 1] = { rec = e, door = door, at = S.now() }
end
function S.tickBehind(now)
    local i = 1
    while i <= #S.behind do
        local b = S.behind[i]
        local u = S.doorUnit(b.rec)
        local side = LD().SIDE[b.door]
        local f = (u and side) and D().frac(u, side) or 1
        if f >= 1 or now - b.at >= S.CLOSE_BEHIND_MS then
            S.setDoor(b.rec, b.door, false, "the door shutting behind him", nil)
            table.remove(S.behind, i)
        else
            i = i + 1
        end
    end
end

-- boardGate(e, player, oid, args) -> ok, reason: decision 6 -- in through a DOOR, latched at its landing
function S.boardGate(e, player, oid, args)
    if not (S.enabled and LW() and LD()) then return true end
    if S.seated(e, oid) then return true end                    -- a seat switch
    local door = args and args.door
    if door == "F" or door == "R" then
        if S.atDoor(oid, e, door) then return true end
        S.stats.boardRefused = S.stats.boardRefused + 1
        print(string.format("[Railroader] %s refused her cab by door %s: not latched at that door's landing",
                            S.nameOf(player), tostring(door)))
        return false, "IGUI_RR_UseLadders"
    end
    if S.STRICT_BOARD then
        S.stats.boardRefused = S.stats.boardRefused + 1
        return false, "IGUI_RR_UseLadders"
    end
    return true
end

-- afterBoard(e, player, oid, args): he is seated -- off her walkway, the door shut behind him
function S.afterBoard(e, player, oid, args)
    e._keepStand = nil
    S.stats.boards = S.stats.boards + 1
    if oid ~= nil and S.walkers[oid] then S.drop(oid, "seated in her cab") end
    local door = args and args.door
    if door == "F" or door == "R" then S.setDoor(e, door, false, S.nameOf(player), oid) end
end

-- viaDoor(e, args) -> "F"/"R" when this release leaves by her cab door (the stand untouched, at any speed)
function S.viaDoor(e, args)
    if not (S.enabled and LW() and LD() and e and not e.derailed) then return nil end
    local door = args and args.door
    if door == "F" or door == "R" then return door end
    return nil
end

-- afterRelease(e, player, oid, door, wasDriver): out by that door -- opened and shut behind him, and he
-- is on its landing (latched now: at speed the crush must not find his copy before his claim arrives)
function S.afterRelease(e, player, oid, door, wasDriver)
    S.stats.leaves = S.stats.leaves + 1
    if wasDriver then e._keepStand = true end
    S.openBehind(e, door, S.nameOf(player))
    local u, w = LW().doorStep(S.geom(e), door)
    if u and oid ~= nil then
        local cur = S.latch(oid, player, e, u, w, "left the cab by door " .. door)
        cur.claimAt = S.now()
        S.put(player, e, cur, S.moving(e))
    end
end

--------------------------------------------------------------------------
-- THE JUMP
--------------------------------------------------------------------------
function S.jump(player, args)
    local e = S.find(args and args.id)
    if not e then return false end
    local oid = S.oidOf(player)
    if oid ~= nil then
        if S.walkers[oid] then S.drop(oid, "jumped") end
        S.jumpedAt[oid] = S.now()
        S.jumpGrace[oid] = { id = e.id, at = S.now() }
    end
    if RR.SeatHold then pcall(RR.SeatHold.ground, player) end
    S.stats.jumps = S.stats.jumps + 1
    local T = ST()
    if T and T.jumpPrice then
        return T.jumpPrice(player, S.speed(e), args, "jumped off locomotive " .. tostring(e.id), e.id)
    end
    return true
end

--------------------------------------------------------------------------
-- BODIES
--------------------------------------------------------------------------
function S.isRepeat(x, y, now)
    for k = #S.taken, 1, -1 do
        local t = S.taken[k]
        if now - t.at > S.REPEAT_MS then table.remove(S.taken, k)
        elseif (t.x - x) ^ 2 + (t.y - y) ^ 2 <= S.REPEAT_R * S.REPEAT_R then return true end
    end
    return false
end

-- groundFor(e, lu, lw) -> x, y: where a body on her goes when she moves off -- beside her flank on its own
-- side, or (from the cab or a doorway) outside the nearer door
function S.groundFor(e, lu, lw)
    local g = S.geom(e)
    local LB = RR.LocoBoard
    local pose = S.pose(e)
    if not (LB and pose) then return nil end
    local gg = RR.Body and RR.Body.trainGauge and RR.Body.trainGauge(e, nil, S.size(e))
    local A = ((gg and gg.hl) or 9) + 0.3
    local W = ((gg and gg.wl) or 1.87) + 0.3
    local where = LB.bodyOn and LB.bodyOn(g, lu, lw)
    if where == "cab" then
        local uF, wF = LW().doorStep(g, "F")
        local uR, wR = LW().doorStep(g, "R")
        if uF and uR then
            if (lu - uF) ^ 2 + (lw - wF) ^ 2 <= (lu - uR) ^ 2 + (lw - wR) ^ 2 then lu, lw = uF, wF
            else lu, lw = uR, wR end
        end
    end
    local gu, gw = LB.groundSpot(lu, lw, A, W)
    return LW().toWorld(pose, gu, gw)
end

function S.corpse(player, args)
    if not S.BODIES then return false end
    local e = S.find(args and args.id)
    local x, y = tonumber(args and args.x), tonumber(args and args.y)
    if not (e and x and y) then return false end
    local now = S.now()
    if S.isRepeat(x, y, now) then S.stats.bodiesRepeat = S.stats.bodiesRepeat + 1; return true end
    local cell = getCell()
    local best, bd = nil, 1.5 * 1.5
    for dx = -2, 2 do
        for dy = -2, 2 do
            local sq = cell and cell:getGridSquare(math.floor(x) + dx, math.floor(y) + dy, 0)
            local list = sq and sq:getStaticMovingObjects()
            for k = 0, (list and list:size() or 0) - 1 do
                local o = list:get(k)
                if instanceof(o, "IsoDeadBody") then
                    local d = (o:getX() - x) ^ 2 + (o:getY() - y) ^ 2
                    if d < bd then best, bd = o, d end
                end
            end
        end
    end
    if not best then S.stats.bodiesMissed = S.stats.bodiesMissed + 1; return false end
    local pose = S.pose(e)
    local lu, lw = LW().toLocal(pose, best:getX(), best:getY())
    local tx, ty = S.groundFor(e, lu, lw)
    if not tx then return false end
    local item = nil
    pcall(function() item = best:becomeCorpseItem(false) end)       -- false: RemoveCorpseFromMap to the clients
    if not item then S.stats.bodiesMissed = S.stats.bodiesMissed + 1; return false end
    local sq = cell:getGridSquare(math.floor(tx), math.floor(ty), 0)
    local okP = false
    if sq then okP = pcall(function() sq:tryAddCorpseToWorld(item, tx - math.floor(tx), ty - math.floor(ty)) end) end
    S.taken[#S.taken + 1] = { x = x, y = y, at = now }
    S.stats.bodiesMoved = S.stats.bodiesMoved + 1
    print(string.format("[Railroader] a body on loco %s put on the ground at (%.1f, %.1f)%s", tostring(e.id), tx, ty,
                        okP and "" or " -- FAILED to lay it"))
    return true
end

--------------------------------------------------------------------------
-- ZOMBIES AT HER DOORS (the plane rule)
--------------------------------------------------------------------------
function S.rollOf(z)
    local r = nil
    pcall(function()
        local md = z:getModData()
        r = md.rrDoorRoll
        if r == nil then r = ZombRandFloat(0, 1); md.rrDoorRoll = r end
    end)
    return r or 1
end

function S.openings(e)
    local u = S.doorUnit(e)
    if not u then return true, true end
    local function open(side) return D().isGone(u, side) or D().frac(u, side) > 0 end
    return open(-1), open(1)
end

-- holdsZombie(e, z): a zombie standing on a STANDING locomotive's zones (by the plane) is hers -- the
-- server's clamp must not throw it off the walkway (RR_ServerCollision.carHeld). A rider: latchedTo.
function S.holdsZombie(e, z)
    if not (S.enabled and S.ZOMBIES and e and not e.isCut and LW()) then return false end
    if S.zlatch[z] == e.id then return true end
    if S.moving(e) then return false end
    local pose = S.pose(e)
    if not pose then return false end
    local zx, zy = z:getX(), z:getY()
    local lu, lw = LW().toLocal(pose, zx, zy)
    local oF, oR = S.openings(e)
    local r = LW().zoneOf(S.geom(e), lu, lw, oF, oR, true)
    return r ~= nil and r.kind ~= "ladder"
end
function S.latchedTo(e, z) return S.zlatch[z] == (e and e.id) end

local acc, lastMs = 0, nil
function S.pass(dt)
    local T, Eb, LB = ST(), RR.EndBoard, RR.LocoBoard
    if not (T and Eb and LB and LW() and LD() and D()) then return end
    local cell = getCell()
    local zl = cell and cell:getZombieList()
    local n = zl and zl:size() or 0
    local seen = {}
    local zlore = SandboxVars and SandboxVars.ZombieLore
    local cog = zlore and tonumber(zlore.Cognition) or 3
    local pct = zlore and tonumber(zlore.DoorOpeningPercentage) or 0
    for _, e in ipairs(T.active or {}) do
        local pose = S.pose(e)
        if pose and not e.isCut then
            local st = not S.moving(e)
            local g = S.geom(e)
            local reach = 12
            local oF, oR = S.openings(e)
            local u = S.doorUnit(e)
            local justMoved = (not st) and S.wasStanding[e.id] == true
            local manIn = S.anySeated(e)
            for k = 0, n - 1 do
                local z = zl:get(k)
                if z and not z:isDead() then
                    local zx, zy = z:getX(), z:getY()
                    if (zx - pose.x) ^ 2 + (zy - pose.y) ^ 2 <= reach * reach then
                        local lu, lw = LW().toLocal(pose, zx, zy)
                        if st and manIn and u then
                            for _, id in ipairs(LD().ORDER) do
                                local side = LD().SIDE[id]
                                local shut = not (D().isGone(u, side) or D().isOpen(u, side))
                                local pu, pw = LB.doorPoint(g, id)
                                if shut and pu and (lu - pu) ^ 2 + (lw - pw) ^ 2 <= S.PRESS_R * S.PRESS_R then
                                    seen[z] = true
                                    local pr = S.press[z]
                                    if not pr or pr.id ~= e.id or pr.door ~= id then
                                        pr = { id = e.id, door = id, t = 0, bang = Eb.bangDelay(ZombRandFloat(0, 1)) * 0.5 }
                                        S.press[z] = pr
                                    end
                                    pr.t = pr.t + dt
                                    pr.bang = pr.bang - dt
                                    if pr.bang <= 0 then
                                        pr.bang = Eb.bangDelay(ZombRandFloat(0, 1))
                                        S.stats.bangs = S.stats.bangs + 1
                                        local SDW = RR.ServerDoorWork
                                        local SEB = RR.ServerEndBoard
                                        local near, sq = 1, 1
                                        if SEB and SEB.thumpers then near, sq = SEB.thumpers(zl, n, zx, zy) end
                                        if SDW and SDW.bang then SDW.bang(e, nil, u, side, near, sq) end
                                        local x, y = LD().doorPoint(pose, id, S.size(e))
                                        sendServerCommand("RailroaderMP", "locobang", { id = e.id, door = id, x = x, y = y, z = pose.z or 0 })
                                        if addSound then
                                            pcall(addSound, z, math.floor(zx), math.floor(zy), 0, Eb.C.NOISE_R, Eb.C.NOISE_R)
                                        end
                                    end
                                    if Eb.opens({ cognition = cog, doorPct = pct, roll = S.rollOf(z), pressT = pr.t }) then
                                        if S.setDoor(e, id, true, string.format("a zombie (roll %.2f, cognition %d)", S.rollOf(z), cog), nil) then
                                            S.stats.opened = S.stats.opened + 1
                                        end
                                    end
                                end
                            end
                        elseif justMoved then
                            local r = LW().zoneOf(g, lu, lw, oF, oR, true)
                            if r and LB.rideKind(r) == "ride" then
                                S.zlatch[z] = e.id
                                S.stats.ridersLatched = S.stats.ridersLatched + 1
                            end
                        end
                    end
                end
            end
            if st then
                S.standT[e.id] = (S.standT[e.id] or 0) + dt
                if S.standT[e.id] > S.LATCH_HOLD then
                    for z, id in pairs(S.zlatch) do if id == e.id then S.zlatch[z] = nil end end
                end
            else
                S.standT[e.id] = 0
            end
            S.wasStanding[e.id] = st
        end
    end
    for z in pairs(S.press) do if not seen[z] then S.press[z] = nil end end
    for z in pairs(S.zlatch) do
        local ok, dead = pcall(function() return z:isDead() end)
        if not ok or dead then S.zlatch[z] = nil end
    end
    local np = 0
    for _ in pairs(S.press) do np = np + 1 end
    S.stats.pressing = np
end

function S.tick()
    if not (S.enabled and S.ZOMBIES) then return end
    local now = S.now()
    local dt = lastMs and math.max(0, math.min(1, (now - lastMs) / 1000)) or 0
    lastMs = now
    acc = acc + dt
    if acc < S.EVERY then return end
    local step = acc
    acc = 0
    local ok, err = pcall(S.pass, step)
    if not ok and not S._said then S._said = true; print("[Railroader] her zombies (server): the pass threw: " .. tostring(err)) end
end

--------------------------------------------------------------------------
-- the commands (RR_ServerTrain's dispatcher, above the per-locomotive `near()` gate)
--------------------------------------------------------------------------
function S.command(name, player, args)
    if not S.enabled then return false end
    if name == "locodeck" then return S.claim(player, args) end
    if name == "locodoor" then return S.doorCommand(player, args) end
    if name == "locojump" then return S.jump(player, args) end
    if name == "lococorpse" then return S.corpse(player, args) end
    return false
end

-- dumpLines(out): /rrdump
function S.dumpLines(out)
    local wl = {}
    for oid, w in pairs(S.walkers) do
        wl[#wl + 1] = string.format("%s@loco %s u=%.2f w=%.2f%s", tostring(oid), tostring(w.id), w.u or 0, w.w or 0,
                                    w.riding and " RIDING" or "")
    end
    local dl = {}
    for why, k in pairs(S.stats.dropped) do dl[#dl + 1] = string.format("%s=%d", why, k) end
    table.sort(dl)
    local nl = 0
    for _ in pairs(S.zlatch) do nl = nl + 1 end
    local s = S.stats
    out[#out + 1] = string.format("her walkway (W7): %s; claims heard %d, latched %d, carried %d; let go: %s",
        (#wl > 0) and table.concat(wl, ", ") or "nobody", s.claims, s.latched, s.carried,
        (#dl > 0) and table.concat(dl, ", ") or "none")
    out[#out + 1] = string.format("her doors / cab (W7): door moves %d (refused %d), boards by a door %d (refused %d), leaves by a door %d, jumps %d, hurt by a stop %d",
        s.doors, s.doorRefused, s.boards, s.boardRefused, s.leaves, s.jumps, s.hurt)
    out[#out + 1] = string.format("her zombies (W7): pressing %d, bangs %d, doors opened %d, riders latched %d (now %d); bodies moved %d (repeat %d, missed %d)",
        s.pressing, s.bangs, s.opened, s.ridersLatched, nl, s.bodiesMoved, s.bodiesRepeat, s.bodiesMissed)
end

Events.OnTick.Add(S.tick)

print("[Railroader] RR_ServerLocoWalk.lua: loaded OK (her walkways, doors and zombies, the server's half -- Task 3.H W7)")

return S
