--***********************************************************************
-- Railroader / RR_EndBoard -- ZOMBIES ON A CABOOSE: UP ITS STAIRS, AT ITS DOORS, IN ITS CABIN
-- (Task 3.F phase 8, owner 2026-10-13; ROLLING_STOCK_DESIGN 16.12).
--
-- PURE. No engine call anywhere in this file (hard rule 3); the adapters are
-- client/Railroader/RR_EndBoarders.lua (the zombie's owner, and every observer) and
-- server/Railroader/RR_ServerEndBoard.lua (the doors, the noise and the clamp's exemption).
--
-- WHAT VANILLA CANNOT DO, READ IN THE DECOMPILE (spike S-CB6): a zombie's z changes only on stair
-- tiles (IsoMovingObject.doStairs), on a sloped-surface tile (handleSlopedSurface) or by falling;
-- its path finder reads a target's z as a LEVEL (PolygonalMap2 :574-583) and walks to the level-0
-- square under a man on the deck. A caboose has no tiles, so the zombie is LED: this file says
-- where it is (the car's ZONES, RR_CarInterior) and where it goes next -- the stair's foot (the
-- mouth), the stair's top, the platform, the doorway, the cabin -- and the adapter moves it there
-- at its own pace, z on the ramp, gravity off. Once it is in the same zone as its man (and in the
-- cabin with nothing between them) it is handed back to its own walk, held in the zones, and
-- vanilla's attack works: |dz| < 0.2 (IsoZombie.java:1097, AttackState.java:219).
--
-- OWNER'S DECISIONS (2026-10-13):
--   * every zombie chasing a man on the caboose climbs -- crawlers too; no share, no roll
--   * a SHUT end door: a personal roll against the sandbox's DoorOpeningPercentage, kept on the
--     zombie (cognition 1 = every one opens, 2/3 = none, 4 = the roll); on a server the SERVER
--     decides. The rest crowd at the door and BANG on it (vanilla's metal-door thump) -- nothing
--     breaks; vanilla's own thumping is not used (the boxcar's try never fired, cause unknown).
--   * killed in the cabin -> the caboose's floor (its RR_Hold); on a platform or a stair -> the
--     ground at that stair's foot
--   * the car moves off: one on a stair falls off; one in the cabin or on a platform is put DOWN
--     and RIDES lying (its getup timer held), and gets up by vanilla's own timer once it stands
--   * a crawler riding may bite
--
-- THE LOCATION is (kind, s, t): kind "cab" | "door" | "plat" | "stair" | "mouth"; s = the end
-- (+1 / -1 along u), t = the side (+1 / -1 along w) for a stair or a mouth. A DOORWAY is the wall's
-- thickness only (|u| between the cabin's and the platform's centre rectangles) -- not the whole
-- corridor RR_CarInterior.zoneRects draws, which overlaps both and would leave a led zombie
-- between two answers.
--***********************************************************************

RR = RR or {}
local E = {}
RR.EndBoard = E

E.C = {
    ENABLED      = true,
    PRESS_R      = 0.35,   -- tiles: this close to a shut door's face counts as pressing it
    PRESS_MIN    = 2.0,    -- s pressing before a zombie may open it
    BANG_MIN     = 1.2,    -- s between bangs of one zombie at a shut door (random in [MIN, MAX])
    BANG_MAX     = 2.4,
    BANG_SOUND   = "ZombieThumpMetal",   -- vanilla's metal door / metal thing being hit
    NOISE_R      = 20,     -- tiles: a bang calls the others (WorldSoundManager), radius and volume
    STAIR_SLOW   = 0.75,   -- a led zombie on a stair goes at this share of its pace
    CRAWL_SPEED  = 0.35,   -- tiles/s for a crawler being led
    WAY_EPS      = 0.06,   -- tiles: a waypoint is reached
    AISLE_TOL    = 0.10,   -- tiles off the aisle that still count as on it
    LIE_HOLD     = 30,     -- a riding zombie's getup timer is held at least this (30-fps frames)
    STEP_IN      = 0.05,   -- tiles past a zone's boundary a waypoint is set (so it is crossed)
    DEATH_OUT    = 0.05,   -- tiles past the hull clamp a body is laid at a stair's foot
    QUEUE_GAP    = 0.5,    -- a led zombie keeps this far behind one taken over before it (queueHold)
    EXIT_HOLD    = 0.5,    -- s a led zombie's goal must be OFF the car before it walks down
    APPROACH     = 1.2,    -- tiles off the car's outline a zombie after a man on it is still taken
                           -- round (2026-10-15: the sight walls' push-out leaves it up to a tile out)
}

local function sgn(v) return (v < 0) and -1 or 1 end
local function Int() return RR.CarInterior end

-- the numbers of the walking geometry, cached on g
local function dims(g)
    -- cached on g, keyed by the live clearances (RAIL_R / BODY_R are knobs)
    local d = g._ebDims
    if d and d._rr == Int().railR() and d.r == Int().C.BODY_R then return d end
    local I = Int()
    local r = I.C.BODY_R
    local L, W, Wo = g.halfLen, g.halfWid, g.wallOut or g.halfLen
    local P, S = g.platform, g.stairs
    local h = g.endDoors.half or 0
    local jr = I.C.JAMB_R or r
    d = {
        r = r,
        cabU = L - r,                    -- the cabin's centre rectangle, along
        cabW = W - r,
        platU0 = Wo + r,                 -- the platform's centre rectangle starts here
        platU1 = P.u1 - I.railR(),
        platW = P.halfW - I.railR(),
        doorW = math.max(0, h - jr),     -- the doorway's corridor, across
        stairU0 = S.u0 + r, stairU1 = S.u1 - I.railR(),   -- inner side: the end wall; outer: the handrail
        stairMid = (S.u0 + S.u1) / 2,
        stairW0 = P.halfW - I.railR() - (I.C.OVERLAP or 0.10),   -- a stair rect starts inside the platform
        wLow = S.wLow,
        mouthW = S.wLow + (I.C.MOUTH or 0.5),
    }
    d._rr = I.railR()
    g._ebDims = d
    return d
end
E.dims = dims

-- where(g, u, w, openPos, openNeg) -> kind, s, t   (nil off the car)
function E.where(g, u, w, openPos, openNeg)
    local d = dims(g)
    local au, aw = math.abs(u), math.abs(w)
    local s, t = sgn(u), sgn(w)
    if au <= d.cabU and aw <= d.cabW then return "cab", s, 0 end
    local open
    if s > 0 then open = openPos else open = openNeg end
    if au < d.platU0 and au > d.cabU and aw <= d.doorW and open then return "door", s, 0 end
    if au >= d.platU0 and au <= d.platU1 and aw <= d.platW then return "plat", s, 0 end
    if au >= d.stairU0 and au <= d.stairU1 and aw >= d.stairW0 and aw <= d.mouthW then
        if aw <= d.wLow then return "stair", s, t end
        return "mouth", s, t
    end
    return nil
end

-- onCar(kind): standing ON the caboose (the mouth is level ground at its foot)
function E.onCar(kind)
    return kind == "cab" or kind == "door" or kind == "plat" or kind == "stair"
end

-- bodyOnCar(g, u, w): a BODY lying at the floor's height here belongs to the car (run 4, #10, 2026-10-22).
-- A corpse's point is not where the zombie stood: it falls forward or back, and the census in the testbed's
-- logs left bodies at floor height at w 1.80 (past the side wall, 1.441) and at u 5.00 (past the platform's
-- walking line) -- "left", and hanging in the air where the car had stood. A body is the car's when it lies
-- in one of its zones OR within BODY_PAD of the hull's outline out to the platform's outer end. Both ends ask
-- this: RR_EndBoarders' move-off census (with the height, which only a client knows) and the server's
-- carCorpse (without it -- the nearest body to the reported point).
-- bodyPoint(g, u, w) -> u, w: where such a body is laid back -- inside the car's zones (a body that lay past
-- the wall would otherwise be laid back in the air beside her).
E.C.BODY_PAD = 0.6
function E.bodyOnCar(g, u, w)
    if not (g and u and w) then return false end
    if E.onCar((E.where(g, u, w, true, true))) then return true end
    local P = g.platform
    local A = (P and P.u1) or g.halfLen or 0
    local W = g.halfWid or 0
    return E.outlineDist(A, W, u, w) <= (E.C.BODY_PAD or 0)
end
function E.bodyPoint(g, u, w)
    if not (g and u and w) then return u, w end
    if E.onCar((E.where(g, u, w, true, true))) then return u, w end
    local I = Int()
    if not (I and I.zoneClamp) then return u, w end
    local ok, cu, cw = pcall(I.zoneClamp, g, u, w, nil, true, true, true)
    if ok and cu and cw then return cu, cw end
    return u, w
end

-- the stair a body is put off, or a rider drops from: "ride" | "drop"
function E.rideKind(kind)
    if kind == "cab" or kind == "door" or kind == "plat" then return "ride" end
    return "drop"
end

-- aisle(g) -> w of the cabin's free lengthwise line (the middle of the band every grown piece of
-- furniture leaves free), or 0 when they leave none
function E.aisle(g)
    if g._ebAisle then return g._ebAisle end
    local d = dims(g)
    local lo, hi = -d.cabW, d.cabW
    for _, f in ipairs(g.furniture or {}) do
        local f0, f1 = f.w0 - d.r, f.w1 + d.r
        if f1 <= 0 then lo = math.max(lo, f1)
        elseif f0 >= 0 then hi = math.min(hi, f0)
        else
            -- a piece straddling the centre line: the aisle is on its wider side
            if (-d.cabW - f0) > 0 or (d.cabW - f1) > 0 then
                if (f0 + d.cabW) >= (d.cabW - f1) then hi = math.min(hi, f0) else lo = math.max(lo, f1) end
            end
        end
    end
    local a = (lo < hi) and (lo + hi) / 2 or 0
    g._ebAisle = a
    return a
end

-- segClear(g, u0, w0, u1, w1) -> no furniture rectangle, grown by the body's radius, crosses A->B
local function segRect(u0, w0, u1, w1, a0, a1, b0, b1)
    local du, dw = u1 - u0, w1 - w0
    local t0, t1 = 0, 1
    local p = { -du, du, -dw, dw }
    local q = { u0 - a0, a1 - u0, w0 - b0, b1 - w0 }
    for k = 1, 4 do
        if p[k] == 0 then
            if q[k] < 0 then return false end
        else
            local tt = q[k] / p[k]
            if p[k] < 0 then
                if tt > t1 then return false end
                if tt > t0 then t0 = tt end
            else
                if tt < t0 then return false end
                if tt < t1 then t1 = tt end
            end
        end
    end
    return t1 - t0 > 1e-6
end
function E.segClear(g, u0, w0, u1, w1)
    local r = dims(g).r - 1e-3
    for _, f in ipairs(g.furniture or {}) do
        if segRect(u0, w0, u1, w1, f.u0 - r, f.u1 + r, f.w0 - r, f.w1 + r) then return false end
    end
    return true
end

-- the points the chain is walked through, per end s and side t
local function pt(name, g, s, t)
    local d = dims(g)
    local e = E.C.STEP_IN
    if name == "mouth" then return s * d.stairMid, t * (d.wLow + (d.mouthW - d.wLow) * 0.5) end
    if name == "stairTop" then return s * d.stairMid, t * (d.platW - e) end    -- up: onto the platform
    if name == "stairIn" then return s * d.stairMid, t * (d.platW + e) end     -- down: onto the stair
    if name == "platDoor" then return s * (d.platU0 + e), 0 end           -- before the door, on the platform
    if name == "doorMid" then return s * ((d.cabU + d.platU0) * 0.5), 0 end -- in the wall's thickness
    if name == "cabDoor" then return s * (d.cabU - e), 0 end                -- inside, at the door
    return 0, 0
end
E.point = function(name, g, s, t) return pt(name, g, s, t) end

-- pressPoint(g, s, inside) -> u, w of the face of the shut door at end s a zombie presses
function E.pressPoint(g, s, inside)
    if inside then return pt("cabDoor", g, s, 0) end
    return pt("platDoor", g, s, 0)
end

-- pressing(g, u, w, s, inside) -> is (u, w) at the face of the door at end s?
function E.pressing(g, u, w, s, inside)
    local pu, pw = E.pressPoint(g, s, inside)
    local R = E.C.PRESS_R
    return math.abs(u - pu) <= R and math.abs(w - pw) <= R
end

-- goalOf(g, tu, tw, openPos, openNeg) -> { k, s, t, u, w } for a man at (tu, tw): his own location
--   when he is on the caboose; otherwise the mouth nearest him (the zombie leaves to follow him)
function E.goalOf(g, tu, tw, openPos, openNeg)
    local k, s, t = E.where(g, tu, tw, openPos, openNeg)
    if E.onCar(k) then return { k = k, s = s, t = t, u = tu, w = tw, on = true } end
    local best, bd = nil, nil
    for _, ss in ipairs({ 1, -1 }) do
        for _, tt in ipairs({ 1, -1 }) do
            local mu, mw = pt("mouth", g, ss, tt)
            local dd = (mu - tu) ^ 2 + (mw - tw) ^ 2
            if not bd or dd < bd then best, bd = { k = "mouth", s = ss, t = tt, u = mu, w = mw, on = false }, dd end
        end
    end
    return best
end

-- a level up the chain of one end: mouth 0, stair 1, plat 2, door 3, cab 4
local LEVEL = { mouth = 0, stair = 1, plat = 2, door = 3, cab = 4 }
E.LEVEL = LEVEL

-- next(g, u, w, goal, openPos, openNeg) -> mode, a, b
--   mode "go"     -- lead it to (a, b)
--   mode "direct" -- leave its walk alone (held in the zones by the caller)
--   mode "press"  -- it stands at the shut door of end `a` (b = true when from inside): it is at
--                    (or led to) the door's face
--   mode "exit"   -- it is at the stair's foot heading off the car: let it go
--   mode "off"    -- it is not on the caboose at all
--   goal nil = no man to chase: "direct"
function E.next(g, u, w, goal, openPos, openNeg)
    local k, s, t = E.where(g, u, w, openPos, openNeg)
    if not k then
        -- a doorway that just shut on it: back to the side of the wall it is nearer
        return "off"
    end
    if not goal then
        if k == "mouth" then return "exit" end
        return "direct"
    end
    local function open(e) if e > 0 then return openPos == true end return openNeg == true end
    local d = dims(g)
    -- where the chain has to go: the end of the goal, or the cabin
    local gk, gs, gt = goal.k, goal.s, goal.t
    -- same place: walk by itself (in the cabin only with nothing in between)
    if k == gk and (k == "cab" or s == gs) and (k ~= "stair" or t == gt) and (k ~= "mouth" or t == gt) then
        if k == "mouth" and not goal.on then return "exit" end
        if k ~= "cab" then return "direct" end
        if E.segClear(g, u, w, goal.u, goal.w) then return "direct" end
        return E.aisleTo(g, u, w, goal.u, goal.w)
    end
    -- the end the zombie is on, and the end its goal is on (0 = the cabin)
    local here = (k == "cab") and 0 or s
    local there = (gk == "cab") and 0 or gs
    if here ~= 0 and here == there then
        -- along one end's chain, up or down
        local lk, lg = LEVEL[k], LEVEL[gk]
        if lg > lk then
            -- UP (towards the cabin side of this end)
            if k == "mouth" then return "go", pt("stairTop", g, s, t) end
            if k == "stair" then return "go", pt("stairTop", g, s, t) end
            if k == "plat" then
                -- (a goal in the doorway exists only while that door lets a body through, and a goal
                -- in the cabin takes the across-branch below -- so no shut door is met here)
                if math.abs(w) > E.C.AISLE_TOL or math.abs(u) > math.abs(pt("platDoor", g, s, 0)) + E.C.WAY_EPS then
                    return "go", pt("platDoor", g, s, 0)
                end
                return "go", pt("doorMid", g, s, 0)
            end
            return "go", pt("cabDoor", g, s, 0)   -- door -> cabin (a goal in the doorway is caught above)
        else
            -- DOWN towards the goal's stair, or the platform
            if k == "door" then return "go", s * (d.platU0 + E.C.STEP_IN * 2), 0 end
            if k == "plat" then
                -- the goal is on a stair (or its mouth) of side gt
                return "go", pt("stairIn", g, s, gt)
            end
            if k == "stair" then
                if t ~= gt then return "go", pt("stairTop", g, s, t) end   -- back up, round to the other
                return "go", pt("mouth", g, s, gt)
            end
            return "go", pt("stairTop", g, s, t)                          -- a mouth on the wrong side
        end
    end
    -- across the cabin: first get to the cabin (or, from it, to the goal's end)
    if here ~= 0 then
        -- climb this end to the cabin
        if k == "mouth" or k == "stair" then return "go", pt("stairTop", g, s, t) end
        if k == "plat" then
            if not open(s) then return E.pressAt(g, u, w, s, false) end
            if math.abs(w) > E.C.AISLE_TOL then return "go", pt("platDoor", g, s, 0) end
            return "go", pt("doorMid", g, s, 0)
        end
        return "go", pt("cabDoor", g, s, 0)
    end
    -- in the cabin, heading for end `there`
    local cu, cw = pt("cabDoor", g, there, 0)
    if math.abs(u - cu) <= E.C.WAY_EPS * 2 and math.abs(w - cw) <= E.C.AISLE_TOL then
        if not open(there) then return E.pressAt(g, u, w, there, true) end
        return "go", pt("doorMid", g, there, 0)
    end
    if E.segClear(g, u, w, cu, cw) then return "go", cu, cw end
    return E.aisleTo(g, u, w, cu, cw)
end

-- pressAt(g, u, w, s, inside) -> "press", s, inside -- or "go" to the door's face first
function E.pressAt(g, u, w, s, inside)
    if E.pressing(g, u, w, s, inside) then return "press", s, inside end
    return "go", E.pressPoint(g, s, inside)
end

-- aisleTo(g, u, w, qu, qw) -> "go", a, b : round the furniture by the aisle -- onto it at its own u,
--   along it to the target's u, then (the caller re-asks) straight in
function E.aisleTo(g, u, w, qu, qw)
    local a = E.aisle(g)
    if math.abs(w - a) > E.C.AISLE_TOL then return "go", u, a end
    if math.abs(u - qu) > E.C.WAY_EPS then return "go", qu, a end
    return "go", qu, qw
end

-- step(u, w, a, b, ds) -> u', w', du, dw : ds towards (a, b), never past it
function E.step(u, w, a, b, ds)
    local du, dw = a - u, b - w
    local len = math.sqrt(du * du + dw * dw)
    if len < 1e-9 then return a, b, 0, 0 end
    local m = math.min(ds, len)
    return u + du / len * m, w + dw / len * m, du / len, dw / len
end

-- queueHold(au, aw, nu, nw, bu, bw, gap) -> true: the led zombie at (au, aw) does NOT take its step to
--   (nu, nw), because zombie B (at bu, bw, taken over EARLIER) is within `gap` of where it would land
--   and the step closes on it -- or it stands right on top of B. Found in game 2026-10-15 ("they come
--   to the stairs and vanish"): the steer round the plating ends on one point and the chain is the same
--   for everybody, so a crowd was led up the steps as ONE body -- six zombies drawn where one stood, the
--   engine's own separation undone every tick by our write. Only the LATER of two waits (the adapter
--   asks against earlier ones only), so two never wait for each other; a step that moves away or past
--   B sideways is taken.
function E.queueHold(au, aw, nu, nw, bu, bw, gap)
    gap = gap or E.C.QUEUE_GAP
    local dn = (nu - bu) ^ 2 + (nw - bw) ^ 2
    if dn >= gap * gap then return false end
    local da = (au - bu) ^ 2 + (aw - bw) ^ 2
    if da < 1e-10 then return true end
    return dn < da
end

-- outlineDist(A, W, u, w) -> how far (u, w) is outside the rectangle |u| <= A, |w| <= W (0 inside)
function E.outlineDist(A, W, u, w)
    local du = math.max(math.abs(u) - A, 0)
    local dw = math.max(math.abs(w) - W, 0)
    return math.sqrt(du * du + dw * dw)
end

-- toOutline(A, W, u, w, ds) -> u', w', du, dw : ds straight towards the nearest point of the outline
--   (a zombie standing off the car -- the sight walls pushed it out -- walks back to it before it is
--   taken round; never past the outline)
function E.toOutline(A, W, u, w, ds)
    local cu = math.max(-A, math.min(A, u))
    local cw = math.max(-W, math.min(W, w))
    return E.step(u, w, cu, cw, ds)
end

-- pace(speed, kind, crawling) -> tiles/s a led zombie goes
function E.pace(speed, kind, crawling)
    if crawling then return E.C.CRAWL_SPEED end
    local v = tonumber(speed) or 0.7
    if kind == "stair" or kind == "mouth" then v = v * E.C.STAIR_SLOW end
    return v
end

-- opens(ctx) -> may this zombie open the shut door it presses?
--   ctx = { cognition = 1..4, doorPct = 0..100, roll = 0..1 (its own, kept), pressT = s }
function E.opens(ctx)
    ctx = ctx or {}
    if (tonumber(ctx.pressT) or 0) < E.C.PRESS_MIN then return false end
    local cog = tonumber(ctx.cognition)
    if cog == 1 then return true end
    if cog == 4 then
        local pct = math.max(0, math.min(100, tonumber(ctx.doorPct) or 0))
        return (tonumber(ctx.roll) or 1) < pct / 100
    end
    return false
end

-- bangDelay(r) -> s until the next bang, r uniform in [0, 1)
function E.bangDelay(r)
    local C = E.C
    return C.BANG_MIN + (C.BANG_MAX - C.BANG_MIN) * math.max(0, math.min(1, tonumber(r) or 0))
end

-- groundSpot(g, u, w, hullW) -> u', w' : the ground at the foot of the stair nearest (u, w), just
--   past the hull clamp (so the clamp does not shove the body)
function E.groundSpot(g, u, w, hullW)
    local d = dims(g)
    local out = math.max(d.wLow, tonumber(hullW) or 0) + E.C.DEATH_OUT
    return sgn(u) * d.stairMid, sgn(w) * out
end

-- corpse(g, u, w, hullW, openPos, openNeg) -> "hold" | "ground", u', w'   (where a zombie killed at
--   (u, w) goes: the cabin and its doorways -> the floor; a platform, a stair, a mouth -> the ground)
function E.corpse(g, u, w, hullW, openPos, openNeg)
    local k = E.where(g, u, w, openPos, openNeg)
    if k == "cab" or k == "door" then return "hold", u, w end
    local gu, gw = E.groundSpot(g, u, w, hullW)
    return "ground", gu, gw
end

-- heightAt(g, u, w, openPos, openNeg) -> level offset over the car's z a zombie on the caboose
--   stands at (the observer's rule, and the led one's), or nil off the car
function E.heightAt(g, u, w, openPos, openNeg)
    local k = E.where(g, u, w, openPos, openNeg)
    if not E.onCar(k) then return nil end
    return Int().zoneHeight(g, u, w)
end

-- endOpen(u) -> openPos, openNeg : the end doorway at +u / -u lets a body through (a door open or
--   moving -- RR_CarInteriorClient.endOpen's rule, here so the server asks the same thing)
function E.endOpen(u)
    local D = RR.CarDoor
    local op, on = true, true
    if D and D.list and u then
        for _, sp in ipairs(D.list(u.kind) or {}) do
            if D.isSwing(sp) then
                local pass = D.frac(u, sp.side) > 0
                if (tonumber(sp.c) or 0) > 0 then op = pass else on = pass end
            end
        end
    end
    return op, on
end

-- doorSide(kind, s) -> the RR_CarDoor side (address) of the end door at end s, or nil
function E.doorSide(kind, s)
    local D = RR.CarDoor
    if not (D and D.list) then return nil end
    for _, sp in ipairs(D.list(kind) or {}) do
        if D.isSwing(sp) and sgn(tonumber(sp.c) or 0) == s then return sp.side end
    end
    return nil
end

print("[Railroader] RR_EndBoard.lua: loaded OK (zombies on a caboose)")

return E
