--***********************************************************************
-- Railroader / RR_Bridges  -- PURE geometry: "is this point on a bridge?"
-- (Task 2.P, the sound-design detail). NO ENGINE DEPENDENCIES, so it unit-tests
-- in a bare interpreter (tests/run_tests.lua). The client adapter is RR_Sound.
--
-- WHAT THIS IS FOR. A locomotive crossing a bridge sounds nothing like one on
-- ballast, and a player who grew up near a line knows that sound before he can
-- say why. The goal here is RECOGNITION, not acoustics: docs/SOUND_DESIGN.md
-- section 5d carries the physics and says which of it we deliberately do not
-- model. This module answers only the one question the mix needs -- for a given
-- world point, are we over a bridge -- and it answers it identically in
-- singleplayer, on a client and on a server.
--
-- WHY THIS IS DATA AND NOT TILES.  The obvious implementation is to read the
-- square under the locomotive and look for bridge sprites. That is the same
-- losing game the obstacle classifier already lost once (the `solid => HARD`
-- fallback that parked 112 t against a barrel): a sprite list is never finished,
-- vanilla re-cuts its tilesets, and a mod map brings its own. Bridges, unlike
-- props, are a HANDFUL of fixed places on a map we already describe by hand --
-- so they belong where the track itself lives, in authored data. That is the
-- locked decision from ARCHITECTURE ("the track is data, not map tiles"), applied
-- to the one other thing about the track that matters to the ear.
--
-- WHY WORLD COORDINATES AND NOT MILEAGE.  The tempting form is "route main, miles
-- 8100..8180" -- and it is wrong for a reason this project has already paid for
-- twice. buildThrough parameterises a through-route from the end the locomotive
-- faces, so one tile has two mileages (defect (T), which moved her ten thousand
-- tiles), and a client that rebuilt its route from a different anchor numbers the
-- same rails differently again (defect (AB), where the two sides were 14 240
-- tiles apart on one piece of track). The POSITION is the one fact every process
-- agrees on, absolutely and always. So a span is a world-space polyline and the
-- test is metric.
--
-- WHY A POLYLINE WITH A HALF-WIDTH AND NOT A RECTANGLE.  Our rails run at 45
-- degrees for most of their length. An axis-aligned box around a diagonal bridge
-- is either short at the ends or hangs a couple of tiles out over open ground at
-- the sides, and the second failure is the one nobody would notice until a
-- locomotive on the parallel track started sounding hollow. A segment plus a
-- half-width follows the track whatever its heading, and a span may carry more
-- than two points, so a curved or a kinked bridge needs no special case.
--
-- WHY THE STATE IS A SCHMITT TRIGGER.  A wheel sitting exactly on the abutment
-- would otherwise chatter: the drawn pose jitters by design on a client (the
-- prediction blend, and the rollbacks of defects (S)/(AC)), and every flip fires
-- a one-shot. So entering takes a positive margin and leaving takes EXIT_HYST
-- tiles of clear air. Cheap, stateless per call, and it needs no clock -- a timer
-- would have to be tuned against speed and this does not.
--
-- WHY PER AXLE.  A bridge does not accept a train all at once; it takes it one
-- axle at a time, and the "da-dum ... da-dum" of a B-B locomotive's two trucks
-- crossing an abutment two and a half metres and then nine and a half metres
-- apart is the single most recognisable thing about the whole event. The caller
-- therefore tests one point per axle rather than one point for the body, and the
-- FRACTION of axles aboard doubles as the crossfade for the sustained part of the
-- mix -- so the bed eases in over a wheelbase while the impacts stay hard. Both
-- for free, out of one array of booleans.
--
-- MULTIPLAYER.  Everything here is derived from a pose both ends already have, so
-- nothing about a bridge goes on the wire and nothing about one is persisted. A
-- dedicated server has no audio at all; this module loads there and is never
-- asked.
--***********************************************************************

local Bridges = {}

--------------------------------------------------------------------------
-- Knobs (live -- RR.Bridges.C.* from the console).
--------------------------------------------------------------------------
Bridges.enabled = true

Bridges.C = {
    -- Half-width of a span, in tiles, from the track centreline. The drawn hull is
    -- 1.57 tiles either side (RR_Body), so 2.5 covers the locomotive with room for
    -- the pose jitter and still cannot reach a parallel track at the usual 4-tile
    -- centres. A span may override it with its own `hw`.
    HALF_WIDTH = 2.5,

    -- Clear air an axle must find before it counts as having LEFT the bridge. See
    -- the Schmitt-trigger note in the header.
    EXIT_HYST  = 0.35,
}

--------------------------------------------------------------------------
-- THE SPANS.
--
-- One entry per bridge on the map. `pts` is the track centreline through it in
-- WORLD tiles, from one abutment to the other -- two points for a straight bridge,
-- more if it curves or kinks. Everything else is optional:
--
--   id    a short stable name; it is what RR.Sound.bridgeReport() prints. It is
--         never shown to the player, so it may be as blunt as you like.
--   hw    half-width override, tiles (default C.HALF_WIDTH)
--   kind  reserved. LEAVE IT ALONE FOR NOW -- see the note below.
--
-- HOW TO AUTHOR ONE.  Drive onto the bridge, stop at the first abutment and call
-- RR.Sound.bridgeMark() in the console; drive to the far abutment and call it
-- again. The second call prints a finished line to paste in here. It is the same
-- workflow the debug J key gave the route nodes, and for the same reason: these
-- coordinates cannot be read off anything but the running game.
--
-- EVERY BRIDGE SOUNDS THE SAME, AND THAT IS THE DESIGN.  `kind` exists so that a
-- stone arch and a steel truss COULD diverge later, but filling it in now would
-- break the only thing this feature is for. Recognition is built out of
-- REPETITION: if each of the map's bridges has its own voice, none of them ever
-- becomes "the bridge sound" -- the player just hears somewhere that is a bit
-- different, which is what vanilla's own waterside ambience already gives him.
-- Give them all one voice, let it become familiar, and only then consider a
-- second.
--
-- EMPTY IS A WORKING STATE, NOT A BUG. With no spans authored the feature is inert
-- and RR.Sound.bridgeReport() says so in as many words -- the same discipline as
-- the withheld loot rows in RR_Distributions: a thing deliberately held back has
-- to announce itself, or an empty result is indistinguishable from a broken one.
--------------------------------------------------------------------------
-- THE MILEAGES IN THE COMMENTS ARE FOR ORIENTATION AND NOTHING READS THEM. The owner's
-- first instinct on handing these over was to express them as distances along each
-- branch, which is the more readable form and is exactly the one that cannot be trusted
-- at run time -- see WHY WORLD COORDINATES above. They are measured here on the edge as
-- AUTHORED, from its own start node, purely so a person reading this table can tell which
-- end of the branch a span is at. A locomotive's `distance` will not agree with them.
--
-- ALL THREE ARE SHORTER THAN THE LOCOMOTIVE'S AXLE SPAN IS COMFORTABLE WITH, and that is
-- a fact about the map rather than a mistake: she is 17.96 tiles long over the couplers
-- with 12.19 between her outer axles, so on the 14-tile span all four axles are aboard
-- for 1.8 tiles -- about a tenth of a second at line speed. The consequence is that on
-- the two short ones the sustained deck layer barely establishes and the event IS the
-- impacts, which interleave into one continuous run of eight as the leading axle leaves
-- before the trailing one has arrived. That is what a locomotive longer than its bridge
-- actually sounds like, so it is left alone.
Bridges.SPANS = {
    -- Main line, north of the Muldraugh depot. 40 tiles, running N-S.  (edge mile ~26766-26806)
    { id = "main_1",        pts = { { 12295, 6753 }, { 12295, 6713 } } },
    -- Brandenburg branch, east end. 18 tiles, running E-W.             (edge mile ~6648-6666)
    { id = "brandenburg_1", pts = { {  6530, 6882 }, {  6512, 6882 } } },
    -- Brandenburg branch, west end. 14 tiles, running E-W.             (edge mile ~10316-10330)
    { id = "brandenburg_2", pts = { {  3332, 6225 }, {  3318, 6225 } } },
}

--------------------------------------------------------------------------
-- count() -> how many spans are authored. The adapter short-circuits on 0, so an
-- un-authored build costs one integer compare per tick and nothing else.
--------------------------------------------------------------------------
function Bridges.count()
    return #Bridges.SPANS
end

--------------------------------------------------------------------------
-- segMargin(px,py, ax,ay, bx,by, hw) -> how far INSIDE the capsule of half-width
-- `hw` around segment a->b the point lies. Positive inside, negative outside, and
-- the magnitude is the distance to the surface -- the number the hysteresis needs.
--
-- The ends are ROUND on purpose, and `margin` below then squares off the two
-- OUTER ends. Round joints are what stops a multi-point span opening a wedge on
-- the outside of a kink: at one of our 45-degree nodes two squared-off rectangles
-- meet with a gap about hw*tan(22.5) ~ 1 tile deep, and an axle crossing it would
-- report itself off the bridge and back on in consecutive ticks -- four spurious
-- impacts in the middle of a crossing.
--------------------------------------------------------------------------
local function segMargin(px, py, ax, ay, bx, by, hw)
    local dx, dy = bx - ax, by - ay
    local len2 = dx * dx + dy * dy
    local t = 0
    if len2 > 1e-9 then
        t = ((px - ax) * dx + (py - ay) * dy) / len2
        if t < 0 then t = 0 elseif t > 1 then t = 1 end
    end
    local cx, cy = ax + dx * t, ay + dy * t
    local ex, ey = px - cx, py - cy
    return hw - math.sqrt(ex * ex + ey * ey)
end

--------------------------------------------------------------------------
-- endMargin(px,py, ex,ey, ix,iy) -> how far the point lies PAST an outer end
-- point (ex,ey) into the span, measured along the direction of the neighbouring
-- interior point (ix,iy). Positive inside, negative beyond the abutment.
--------------------------------------------------------------------------
local function endMargin(px, py, ex, ey, ix, iy)
    local ux, uy = ix - ex, iy - ey
    local n = math.sqrt(ux * ux + uy * uy)
    if n < 1e-9 then return math.huge end
    ux, uy = ux / n, uy / n
    return (px - ex) * ux + (py - ey) * uy
end

--------------------------------------------------------------------------
-- margin(span, x, y) -> signed margin in tiles for one span.
--
-- The union of the segment capsules, CUT OFF at the two authored end points. The
-- cut matters: without it the round end adds a whole half-width of bridge past
-- each abutment (2.5 tiles at the default), so an author who carefully stood on
-- the joint and marked it would get a span five tiles longer than the thing he
-- measured -- and the entry impacts would fire out over the approach ballast. The
-- authored points ARE the abutments; that is the contract of the SPANS table.
--------------------------------------------------------------------------
function Bridges.margin(span, x, y)
    local pts = span and span.pts
    if not pts or #pts < 2 then return -math.huge end
    local hw = span.hw or Bridges.C.HALF_WIDTH
    local best = -math.huge
    for i = 1, #pts - 1 do
        local a, b = pts[i], pts[i + 1]
        local m = segMargin(x, y, a[1], a[2], b[1], b[2], hw)
        if m > best then best = m end
    end
    local n = #pts
    local mA = endMargin(x, y, pts[1][1], pts[1][2], pts[2][1], pts[2][2])
    local mZ = endMargin(x, y, pts[n][1], pts[n][2], pts[n - 1][1], pts[n - 1][2])
    if mA < best then best = mA end
    if mZ < best then best = mZ end
    return best
end

--------------------------------------------------------------------------
-- spanNear(x, y) -> span, margin : the span with the greatest margin, whether or
-- not the point is inside it. The hysteresis branch and the report use it; a
-- caller that wants "am I on a bridge" wants spanAt.
--------------------------------------------------------------------------
function Bridges.spanNear(x, y)
    local bestSpan, bestM = nil, -math.huge
    for i = 1, #Bridges.SPANS do
        local s = Bridges.SPANS[i]
        local m = Bridges.margin(s, x, y)
        if m > bestM then bestSpan, bestM = s, m end
    end
    return bestSpan, bestM
end

--------------------------------------------------------------------------
-- spanAt(x, y) -> span, margin  (nil when the point is on no bridge).
-- The span with the greatest margin wins, so two bridges authored end to end -- a
-- causeway of short spans, say -- read as one continuous crossing instead of
-- flickering at the join.
--------------------------------------------------------------------------
function Bridges.spanAt(x, y)
    if not Bridges.enabled then return nil, -math.huge end
    local s, m = Bridges.spanNear(x, y)
    if s and m >= 0 then return s, m end
    return nil, m
end

--------------------------------------------------------------------------
-- axleOn(prevOn, x, y) -> on, span, margin
--
-- The Schmitt trigger of the header. `prevOn` is what this axle reported last
-- tick; nil on the first one, treated as "off" -- so a locomotive ADOPTED while
-- standing on a bridge fires its entry impacts once, and a record rebuilt under
-- her does the same. That is the honest answer: the mix has to be established
-- somehow, and one set of impacts on a chunk reload is a far smaller lie than a
-- silent bridge.
--------------------------------------------------------------------------
function Bridges.axleOn(prevOn, x, y)
    if not Bridges.enabled then return false, nil, -math.huge end
    local span, m = Bridges.spanNear(x, y)
    if prevOn then
        if m > -Bridges.C.EXIT_HYST then return true, span, m end
        return false, nil, m
    end
    if m >= 0 then return true, span, m end
    return false, nil, m
end

--------------------------------------------------------------------------
-- centred(offsets, out) -> the same offsets measured from the MIDDLE of the set.
--
-- RR_SoundConfig.AXLE_OFFSETS are metres from the LEADING axle (0 .. 12.19),
-- because that is the frame the rail-joint arithmetic wants. A pose, on the other
-- hand, is the body's centre. This is the one line of arithmetic between them,
-- written once so the adapter cannot get the sign wrong in one of two places.
-- (A tile is a metre -- RR_Drive.METERS_PER_TILE -- so nothing is scaled.)
-- `out` is reused by the caller: this runs every tick and must not allocate.
--------------------------------------------------------------------------
function Bridges.centred(offsets, out)
    out = out or {}
    for i = #out, 1, -1 do out[i] = nil end
    local n = #offsets
    if n == 0 then return out end
    local lo, hi = offsets[1], offsets[1]
    for i = 2, n do
        if offsets[i] < lo then lo = offsets[i] end
        if offsets[i] > hi then hi = offsets[i] end
    end
    local mid = (lo + hi) * 0.5
    for i = 1, n do out[i] = offsets[i] - mid end
    return out
end

--------------------------------------------------------------------------
-- pointAt(pose, offset) -> x, y : a point `offset` tiles along the body from the
-- pose, in the direction the pose faces. Pure, so the axle sampling is testable
-- without an engine; the adapter passes RR_TrainEntity's own pose table.
--------------------------------------------------------------------------
function Bridges.pointAt(pose, offset)
    if not pose then return 0, 0 end
    local dx, dy = pose.dirX, pose.dirY
    if not dx or not dy or (dx == 0 and dy == 0) then
        local h = pose.heading
        if h then dx, dy = math.cos(h), math.sin(h) else dx, dy = 1, 0 end
    end
    local n = math.sqrt(dx * dx + dy * dy)
    if n > 1e-9 then dx, dy = dx / n, dy / n end
    return (pose.x or 0) + dx * offset, (pose.y or 0) + dy * offset
end

--------------------------------------------------------------------------
-- markLine(id, ax, ay, bx, by) -> the finished SPANS row, ready to paste. Pure
-- string formatting, so the authoring helper in RR_Sound has no judgement of its
-- own and the format is pinned by a test rather than by a habit.
--------------------------------------------------------------------------
function Bridges.markLine(id, ax, ay, bx, by)
    return string.format('    { id = "%s", pts = { { %.1f, %.1f }, { %.1f, %.1f } } },',
                         tostring(id or "bridge"), ax, ay, bx, by)
end

RR = RR or {}
RR.Bridges = Bridges

return Bridges
