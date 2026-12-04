--***********************************************************************
-- Railroader / RR_CarDoorOutline -- AN OPEN DOORWAY AS A CONTOUR ON A HIDDEN WALL.
--
-- The adapter over RR_CarDoor's contour (owner, 2026-09-26: "on a hidden wall the open door
-- must be shown by a contour, as vanilla doors are when the wall is hidden, so the player can
-- tell whether the door is open"). A boxcar's door dissolves with its wall whenever the car
-- opens -- it hides the player (RR_CutawayClient: body and both doors) or he stands inside and
-- the near wall goes (RR_CarInteriorClient: the near door) -- and nothing on screen said any
-- more whether the doorway was open. Vanilla keeps a thin contour of a door in the wall it cuts
-- away (media/wallcutaways.png); this draws ours: the DOORWAY as jamb, lintel, jamb -- open at
-- the sill -- and ONLY while its door is open (RR_CarDoor.passable). A shut door draws nothing.
--
-- THE OWNER'S SECOND PASS (2026-09-26, the same day: "it looks bad"): the first cut also drew
-- the DOOR LEAF as a rectangle and put a dark edge under every line. Both are DELETED: one thin,
-- single, half-transparent grey line, and only the doorway. The contour still fades in exactly
-- as fast as the door dissolves (RR_CarDoor.outlineStrength of the alpha RR_Cars drew it at).
--
-- HOW IT IS DRAWN. As SCREEN LINES over the world, from a UI element: LineDrawer (zombie.debug)
-- is not exposed to Lua (RR_BodyDebug found that), and a new model would need art, a model
-- row and a restart. The world corners come from the pose RR_Cars wrote the door models at
-- (u.parts.doorPose -- one source, so the contour cannot drift off the model), projected with
-- vanilla's own isoToScreenX / isoToScreenY (LuaManager.java:3757, z in levels). Drawn over
-- everything: the hidden wall IS in front of what it hides, which is why it was hidden.
--
-- THE ELEMENT NEVER EATS A CLICK (RR_DriveHud's RedFox lesson, 2026-08-11): wantMouseEvents =
-- false, one pixel, and HIDDEN whenever there is nothing to draw (an invisible element is not
-- dispatched to and occludes nothing -- UIManager.isOverElement :479-480). DrawLine is not
-- clipped to the element's rectangle (UIElement.java:511), so one pixel is enough.
--
-- BOTH MODES, player 0 (the cut-away's rule). Nothing goes on the wire.
--
--   RR.CarDoorOutline.report()      every door near him: open?, its alpha, the contour's strength
--   RR.CarDoorOutline.enabled       live knob; false = no contour
--   RR.CarDoorOutline.THICK / .RGBA live knobs: line width in screen px, colour and opacity
--***********************************************************************

RR = RR or {}
local O = {}
RR.CarDoorOutline = O

O.enabled = true
O.THICK = 1
O.RANGE = 40                                      -- tiles: cars further than this are not asked
O.RGBA = { 0.60, 0.60, 0.60, 0.50 }               -- grey, half transparent

-- the segments this frame, in WORLD coordinates: flat, 7 numbers each
-- (x1, y1, z1, x2, y2, z2, strength); built per tick, projected in render
O.segs = {}
O.nSegs = 0
O.drawn = 0

local function D() return RR.CarDoor end

local ui = nil

local function isCarUnit(rec, i)
    if RR.Cars and RR.Cars.isCar then return RR.Cars.isCar(rec, i) == true end
    return false
end

local function geomOf(kind)
    return RR.CarInterior and RR.CarInterior.geom and RR.CarInterior.geom(kind) or nil
end

local function push(x1, y1, z1, x2, y2, z2, s)
    local t, n = O.segs, O.nSegs * 7
    t[n + 1], t[n + 2], t[n + 3] = x1, y1, z1
    t[n + 4], t[n + 5], t[n + 6] = x2, y2, z2
    t[n + 7] = s
    O.nSegs = O.nSegs + 1
end

-- frame(q, s): the doorway's first three edges -- jamb, lintel, jamb; the sill is not drawn
local function frame(q, s)
    for k = 1, 3 do
        local a = (k - 1) * 3
        local b = k * 3
        push(q[a + 1], q[a + 2], q[a + 3], q[b + 1], q[b + 2], q[b + 3], s)
    end
end

-- meshContours(u): the car's kind draws its doorway contours as MESHES (`lineDoor` parts of its
-- cut-away set -- the caboose 2026-10-10, the boxcar 2026-10-11): the overlay leaves it alone, or the
-- two would be drawn over each other and the overlay's would still jiggle. Both ways a door dissolves
-- draw them: the inside view (RR_CarInteriorClient) and the cut-away (RR_CutawayClient).
local lineKinds = {}
function O.meshContours(u)
    if not u then return false end
    local k = u.kind or ""
    if lineKinds[k] == nil then
        local K = RR.Consist and RR.Consist.KINDS and RR.Consist.KINDS[k]
        local has = false
        for _, part in ipairs(K and K.interiorParts and K.interiorParts.parts or {}) do
            if part.lineDoor then has = true end
        end
        lineKinds[k] = has
    end
    return lineKinds[k]
end

-- build(): the doorway of every OPEN, dissolved door of every car near player 0 -> O.segs
local recs = {}
local qFrame = {}
function O.build()
    O.nSegs = 0
    local Dm = D()
    local p = getPlayer and getPlayer() or nil
    if not (O.enabled and Dm and p and RR.Body and RR.Body.records) then return 0 end
    -- the contour outlines a doorway on a wall the ISO cut-away dissolved; under a 3D renderer
    -- (RR_View: isoCutaway=false) nothing dissolves and the overlay's iso projection is wrong anyway
    if RR.View and RR.View.isoCutaway and not RR.View.isoCutaway() then return 0 end
    local px, py = p:getX(), p:getY()
    local r2 = O.RANGE * O.RANGE
    RR.Body.records(recs)
    for _, rec in ipairs(recs) do
        local units = rec.units
        if units then
            for i = 1, #units do
                local u = units[i]
                local P = u.parts
                local pose = P and P.doorPose
                if pose and P.doors and isCarUnit(rec, i) and not O.meshContours(u) then
                    local dx, dy = pose.x - px, pose.y - py
                    if dx * dx + dy * dy <= r2 then
                        local g = geomOf(u.kind)
                        for side, dr in pairs(P.doors) do
                            local s = Dm.outlineStrength(dr.alpha)
                            -- a hinged end door (Task 3.F) carries its doorway's numbers itself
                            -- and needs no `g`; doorwayOutline answers nil for a slide without one
                            if s > 0 and dr.spec and Dm.passable(u, side)
                               and Dm.doorwayOutline(pose, g, dr.spec, qFrame) then
                                frame(qFrame, s)
                            end
                        end
                    end
                end
            end
        end
    end
    return O.nSegs
end

-- the element --------------------------------------------------------------------------------
local function defineClass()
    local El = ISUIElement:derive("RR_CarDoorOutline")

    function El:new()
        local o = ISUIElement:new(0, 0, 1, 1)
        setmetatable(o, self)
        self.__index = self
        o.wantMouseEvents = false     -- a read-out: it must never consume a click (RR_DriveHud)
        return o
    end

    function El:render()
        local n = O.nSegs
        if n <= 0 then return end
        local j = self.javaObject
        if not j then return end
        local t = O.segs
        local c = O.RGBA
        local drawn = 0
        for k = 0, n - 1 do
            local b = k * 7
            local x1 = isoToScreenX(0, t[b + 1], t[b + 2], t[b + 3])
            local y1 = isoToScreenY(0, t[b + 1], t[b + 2], t[b + 3])
            local x2 = isoToScreenX(0, t[b + 4], t[b + 5], t[b + 6])
            local y2 = isoToScreenY(0, t[b + 4], t[b + 5], t[b + 6])
            j:DrawLine(nil, x1, y1, x2, y2, O.THICK, c[1], c[2], c[3], c[4] * t[b + 7])
            drawn = drawn + 1
        end
        O.drawn = drawn
    end

    return El
end

local function create()
    if ui or not ISUIElement then return end
    local ok, err = pcall(function()
        local El = defineClass()
        ui = El:new()
        ui:initialise()
        ui:addToUIManager()
        ui:backMost()                 -- under every other panel
        ui.rrShown = false
        ui:setVisible(false)          -- born hidden; the tick decides
        ui:setWantMouseEvents(false)  -- belt and braces (writes the java flag directly)
    end)
    if not ok then print("[Railroader] car door outline: could not create the overlay: " .. tostring(err)) end
end

function O.tick()
    if not ui then return end
    -- nothing of ours near any player (RR_Near, 2026-11-04): no record to outline, and the element
    -- is put away if it was up -- the old build asked getPlayer and walked the lists to learn that
    local N = RR.Near
    if N and N.idle() then
        O.nSegs = 0
        if ui.rrShown then
            ui.rrShown = false
            pcall(function() ui:setVisible(false) end)
        end
        return
    end
    local ok = pcall(O.build)
    if not ok then O.nSegs = 0 end
    local show = O.nSegs > 0
    if ui.rrShown ~= show then
        ui.rrShown = show
        pcall(function() ui:setVisible(show) end)
    end
end

function O.report()
    local Dm = D()
    print(string.format("[Railroader] car door outline: enabled=%s overlay=%s shown=%s  segments=%d drawn last frame=%d",
        tostring(O.enabled), tostring(ui ~= nil), tostring(ui and ui.rrShown or false), O.nSegs, O.drawn))
    if not (Dm and RR.Body and RR.Body.records) then print("  (RR_CarDoor not loaded)"); return end
    local p = getPlayer()
    local n = 0
    RR.Body.records(recs)
    for _, rec in ipairs(recs) do
        for i = 1, #(rec.units or {}) do
            local u = rec.units[i]
            local P = u.parts
            if P and P.doors and isCarUnit(rec, i) then
                local pose = P.doorPose
                local dist = (pose and p) and math.sqrt((pose.x - p:getX()) ^ 2 + (pose.y - p:getY()) ^ 2) or -1
                local g = geomOf(u.kind)
                for side, dr in pairs(P.doors) do
                    n = n + 1
                    local d = (Dm.isSwing(dr.spec) and { wOut = dr.spec.c }) or (g and Dm.doorwayFor(g, dr.spec))
                    print(string.format("  car %s %s door, %.1f tiles: %.0f %% open (passable=%s), drawn alpha %.3f -> contour %.2f%s%s",
                        tostring(u.id), Dm.name(dr.spec), dist, Dm.frac(u, side) * 100,
                        tostring(Dm.passable(u, side)), dr.alpha or 1, Dm.outlineStrength(dr.alpha),
                        pose and "" or "  NO doorPose (RR_Cars has not posed it)",
                        (d and tonumber(d.wOut)) and "" or "  NO doorway contour numbers on the kind"))
                end
            end
        end
    end
    if n == 0 then print("  no car with doors is posed near you") end
end

-- OnTickEvenPaused runs every frame, paused or not (IngameState.java:1311): the contour stays up
-- while the game is paused, as the cut-away itself does. OnTick only where it does not exist.
if Events.OnTickEvenPaused then Events.OnTickEvenPaused.Add(O.tick) else Events.OnTick.Add(O.tick) end
Events.OnGameStart.Add(create)

print("[Railroader] RR_CarDoorOutline.lua: loaded OK (an open doorway drawn as a contour on a hidden wall)")

return O
