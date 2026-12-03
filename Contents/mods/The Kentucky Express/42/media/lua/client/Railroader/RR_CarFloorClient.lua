--***********************************************************************
-- Railroader / RR_CarFloorClient -- a car's floor under foot, the client half (2026-09-27).
-- The rule and why it needs an object: shared/Railroader/RR_CarFloor.lua.
--
-- SINGLEPLAYER: this file OWNS the markers. Every tick it asks who stands on a car's deck -- the
-- local players, and the zombies RR_CarBoarders has put aboard -- lays the wooden-floor marker
-- under each of them (and on the squares they can step into), and lifts what nobody needs any
-- more after RR_CarFloor.C.LINGER. OnTick, i.e. after the engine moved him and before the next
-- frame's footstep parameter is computed.
--
-- A CONNECTED CLIENT (the co-op host included) LAYS NOTHING: the server does (RR_ServerCarFloor),
-- because a square's objects are addressed by index on the wire. This file only HIDES what
-- arrives -- OnObjectAdded fires for a transmitted object (AddItemToMapPacket:107/186) and
-- LoadGridsquare for one streamed in with its chunk; doRender is not serialized.
--
-- GHOSTS: nothing is persisted on purpose, so a marker found on a loaded square in singleplayer is
-- one a session did not lift (killed while somebody stood in a car) -- it is removed on the next
-- tick. Knob: RR.CarFloor.enabled (false lifts every marker).
--------------------------------------------------------------------------

require("Railroader/RR_CarFloor")

RR = RR or {}
if not (RR and RR.WorldObj) then require("Railroader/RR_WorldObj") end   -- stale-handle-safe removal
local Cl = {}
RR.CarFloorClient = Cl

local F = RR.CarFloor

Cl.have = {}          -- key -> { seen, sprite, obj, sq }
Cl.laid, Cl.lifted, Cl.ghosts, Cl.hidden = 0, 0, 0, 0

local ghostQ = {}
local recs = {}
local wanted = {}
local adds, drops = {}, {}

local function connected() return isClient() end

local function tagged(o)
    local ok, md = pcall(function() return o:getModData() end)
    return ok and md and md[F.TAG] == true
end

local function hide(o)
    pcall(function() o:setDoRender(false) end)
end

local function lift(k)
    local h = Cl.have[k]
    Cl.have[k] = nil
    if h and h.obj and h.sq then
        if RR.WorldObj.remove(h.sq, h.obj) then Cl.lifted = Cl.lifted + 1 end
    end
end

local function lay(k, w)
    local sq = getCell() and getCell():getGridSquare(w.x, w.y, w.z)
    if not sq then return end
    local o = IsoObject.new(sq, w.sprite, w.sprite)          -- THREE arguments (hard rule 1)
    o:getModData()[F.TAG] = true
    hide(o)
    sq:AddTileObject(o)
    Cl.have[k] = { seen = Cl.now, sprite = w.sprite, obj = o, sq = sq }
    Cl.laid = Cl.laid + 1
end

local liftKeys = {}
local function liftAll()                       -- (no `next` in Kahlua: collect, then lift)
    for k = #liftKeys, 1, -1 do liftKeys[k] = nil end
    for k in pairs(Cl.have) do liftKeys[#liftKeys + 1] = k end
    for _, k in ipairs(liftKeys) do lift(k) end
end

local function wantFor(c)
    local ok, x, y, z = pcall(function() return c:getX(), c:getY(), c:getZ() end)
    if ok then F.want(recs, x, y, z, wanted) end
end

Cl.now = 0

function Cl.tick()
    if connected() then return end
    -- no car near any player (RR_Near, 2026-11-04) and nothing of ours on the ground: no step to sound.
    -- A ghost the save carried or a marker still laid keeps the tick running until it is gone.
    local N = RR.Near
    if N and N.idle() and #ghostQ == 0 then
        local laid = false
        for _ in pairs(Cl.have) do laid = true; break end
        if not laid then return end
    end
    -- the ghosts first: a marker the save carried and no entry of ours owns
    for i = #ghostQ, 1, -1 do
        local g = ghostQ[i]; ghostQ[i] = nil
        local owned = false
        for _, h in pairs(Cl.have) do if h.obj == g.o then owned = true break end end
        if not owned and RR.WorldObj.remove(g.sq, g.o) then Cl.ghosts = Cl.ghosts + 1 end
    end
    if not F.enabled then
        liftAll()
        return
    end
    Cl.now = getTimestampMs() / 1000
    for k in pairs(wanted) do wanted[k] = nil end
    if RR.Body and RR.Body.records then RR.Body.records(recs) end
    if #recs > 0 then
        for i = 0, getNumActivePlayers() - 1 do
            local p = getSpecificPlayer(i)
            if p and not p:isDead() then wantFor(p) end
        end
        local B = RR.CarBoarders
        if B and B.board then
            for z in pairs(B.board) do wantFor(z) end
        end
    end
    -- the man walking on her (Task 3.H W2, RR_LocoWalkClient): her walkways in steel, while she stands
    -- (pinned on a moving locomotive he takes no step)
    local LWC = RR.LocoWalkClient
    local c = LWC and LWC.cur
    if c and not c.ride and c.g and c.rec and c.rec.lastPose then
        local p = getPlayer()
        if p and not p:isDead() then
            local ok, x, y, z = pcall(function() return p:getX(), p:getY(), p:getZ() end)
            if ok then F.locoSquares(c.g, c.rec.lastPose, x, y, z, wanted) end
        end
    end
    for k = #adds, 1, -1 do adds[k] = nil end
    for k = #drops, 1, -1 do drops[k] = nil end
    F.reconcile(Cl.have, wanted, Cl.now, adds, drops)
    for _, k in ipairs(drops) do lift(k) end
    for _, k in ipairs(adds) do lay(k, wanted[k]) end
end

function Cl.onLoadSquare(sq)
    if not sq then return end
    -- only the square's objects WITH modData: one walk shared by every handler, and no getModData() on
    -- an object that has none (it CREATES a table there) -- RR_WorldObj.modObjects, run 4 #12
    for _, o in ipairs(RR.WorldObj.modObjects(sq)) do
        if o and tagged(o) then
            hide(o)
            if not connected() then ghostQ[#ghostQ + 1] = { sq = sq, o = o } end
        end
    end
end

function Cl.onObjectAdded(o)
    if o and connected() and tagged(o) then
        hide(o)
        Cl.hidden = Cl.hidden + 1
    end
end

function Cl.report()
    local n = 0
    for _ in pairs(Cl.have) do n = n + 1 end
    print(string.format("[Railroader] car floor: enabled=%s mode=%s sprites=%s markers=%d laid=%d lifted=%d ghosts=%d hidden(MP)=%d",
        tostring(F.enabled), connected() and "hide the server's" or "own", F.spriteMode(), n,
        Cl.laid, Cl.lifted, Cl.ghosts, Cl.hidden))
    for k, h in pairs(Cl.have) do
        print(string.format("  %s  %s  seen %.1f s ago", k, tostring(h.sprite), Cl.now - (h.seen or Cl.now)))
    end
    -- Task 3.G: are OUR tiles registered (a tiledef is read at game start), and do they carry the material
    local tl = {}
    for _, m in ipairs({ "Wood", "Metal" }) do
        local name = F.OWN_SPRITES[m]
        local ok, v = pcall(function() return getSprite(name):getProperties():get("FootstepMaterial") end)
        tl[#tl + 1] = name .. "=" .. ((ok and v) and tostring(v) or "NOT REGISTERED")
    end
    print("  own tiles: " .. table.concat(tl, " "))
    local p = getPlayer()
    if p then
        local sq = p:getCurrentSquare()
        local mat = "?"
        if sq then
            local objs = sq:getObjects()
            for i = 0, objs:size() - 1 do
                local ok, v = pcall(function() return objs:get(i):getProperties():get("FootstepMaterial") end)
                if not ok then v = nil end
                if v and v ~= "" then mat = v end
            end
        end
        print("  you: square " .. (sq and F.key(sq:getX(), sq:getY(), sq:getZ()) or "none")
            .. ", last FootstepMaterial on it = " .. tostring(mat))
    end
end

Events.OnTick.Add(Cl.tick)
if RR and RR.EventGate then RR.EventGate.onSquare("CarFloor", Cl.onLoadSquare, { modOnly = true }) else Events.LoadGridsquare.Add(Cl.onLoadSquare) end
Events.OnObjectAdded.Add(Cl.onObjectAdded)

print("[Railroader] RR_CarFloorClient.lua: loaded OK (a car's floor under foot)")

return Cl
