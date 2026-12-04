--***********************************************************************
-- Railroader / RR_Glow -- the pure rules for the GLOW PANES drawn under a 3D renderer
-- (Task 3.G; docs/3d/VIEWPOINT_DESIGN.md §9)
--
-- THE PROBLEM. On an iso screen our model shaders make lamps and lit windows glow (the magenta
-- key in rr_loco.frag / rr_cb.frag). A 3D renderer that does not run them (RR.View caps
-- `runsOurShaders == false`; Project Viewpoint) draws the same texels as plain paint, and at
-- night they are as dark as the hull.
--
-- THE LEVER. Such a renderer (Viewpoint, read in its jar and measured in game 2026-10-31) lights
-- a character model with ONE value, the light of the cell its ORIGIN stands in -- not per pixel.
-- So a small model whose origin stands in a lit cell is lit whole, at any height above that
-- cell. A GLOW PANE is such a model: the lit parts cut out as plates just off the hull, with their
-- origin put in the cell of a light source that burns exactly while the part should glow -- a
-- source we already have, so no light is added to the world (no new pool on the ground, nothing
-- else lit that was not lit before).
--
--   cab   the cab's eight windows, origin AT THE SEAT: the dome lamp burns in the seat's cell
--         (RR_Lights.emitters frame "seat", RR_LightsRender puts it on floor(seatWorld)). Lit
--         while Lights.cabReadable -- the switch on and the power gate open, the dome's own rule.
--   lens  her four headlight lenses (both ends: the lit skin burns both, RR_LightsRender), origin
--         the body CENTRE, under the hull. No light of ours burns there, so this part carries its
--         OWN (`light`): a small IsoLightSource in the origin's cell while the headlight is on
--         (owner, 2026-10-31) -- its pool is under the frame, out of sight.
--   boards her four number boards ("800", two at each end), origin the body CENTRE like the lens, its
--         own light there while the boards are lit (RR_Lights.effective.boards: alive, the power gate
--         open -- the iso BOARDS skin's rule). Texture: the digits in lamp colour on a dark panel
--         (owner, 2026-10-31: "if it is cheap, light the number boards too").
--   cbwin the caboose's fourteen panes, origin the car centre; cbfd / cbrd each end door's window,
--         origin the HINGE (a piece of the door, so it swings with it). Their own light while the
--         cabin lamps burn (switched on and powered, RR_CaboosePowerClient's `lit`); a door's window
--         only while that door is SHUT as well (`door`: owner, 2026-10-31 -- an open door's window
--         never glows, whatever the lamps).
--
-- One-sided (the model row's cullFace), so from inside the cab nothing changes.
--
-- WHEN. Only while the current view does not run our shaders AND draws the body in pieces (the
-- panes ride RR_BodyPieces' lifecycle): `wanted(caps)`. A capability, never a renderer's name.
-- Iso: runsOurShaders is true and nothing here exists.
--
-- This file is pure: the numbers and the decisions. client/RR_BodyPieces spawns and poses them.
--***********************************************************************

require("Railroader/RR_Body")

RR = RR or {}

local Glow = {}
Glow.enabled = true

-- One entry per glow part. `type` is the animal (RR_GlowDefinitions); `carrier` is "loco" (spawned
-- with her body pieces) or the car animal type it is a piece of (RR_BodyPieces' car mirror);
-- `meshY` returns the origin along the carrier's MESH in metres (mesh -Y is the facing,
-- RR_Body.PIECE_MESH_Y's convention); `source` names what lights it (the report); `light`, when
-- present, is the part's OWN source: radius in tiles, level (the lit cell reads it), colour.
Glow.LIGHT_RADIUS = 1
Glow.PARTS = {
    { key = "cab",  type = "rr_lglow_cab",  carrier = "loco", source = "the dome lamp at the seat" },
    { key = "lens", type = "rr_lglow_lens", carrier = "loco", source = "its own light under the hull",
      light = { level = 1.0, colour = { 1.00, 0.95, 0.84 } } },
    { key = "boards", type = "rr_lglow_boards", carrier = "loco", source = "its own light under the hull",
      light = { level = 1.0, colour = { 1.00, 0.95, 0.84 } } },
    -- the caboose: the cab dome's colour (RR_Lights.C.CAB_COLOR) at full level, so its windows read as
    -- the cab's do (owner, 2026-10-31: "they must be like the cab's")
    { key = "cbwin", type = "rr_glow_cbwin", carrier = "rr_car_cb", source = "its own light at the car centre",
      light = { level = 1.0, colour = { 1.00, 0.86, 0.66 } } },
    { key = "cbfd", type = "rr_glow_cbfd", carrier = "rr_car_cb_fdoor", source = "its own light at the hinge",
      door = true, light = { level = 1.0, colour = { 1.00, 0.86, 0.66 } } },
    { key = "cbrd", type = "rr_glow_cbrd", carrier = "rr_car_cb_rdoor", source = "its own light at the hinge",
      door = true, light = { level = 1.0, colour = { 1.00, 0.86, 0.66 } } },
}

-- partsFor(carrier) -> the parts spawned with that carrier ("loco" or a car animal type); a list
-- built once per carrier and reused (asked per car per frame)
local byCarrier = {}
function Glow.partsFor(carrier)
    local l = byCarrier[carrier]
    if l then return l end
    l = {}
    for _, p in ipairs(Glow.PARTS) do
        if p.carrier == carrier then l[#l + 1] = p end
    end
    byCarrier[carrier] = l
    return l
end

-- lightRGB(part) -> r, g, b handed to the IsoLightSource: colour * level * 0.5 (LightingJNI doubles a
-- channel, so the lit cell reads `level` -- RR_Lights' MAX_CH arithmetic)
function Glow.lightRGB(part)
    local L = part and part.light
    if not L then return nil end
    local c, lv = L.colour or { 1, 1, 1 }, (L.level or 1) * 0.5
    return c[1] * lv, c[2] * lv, c[3] * lv
end

-- meshY(part) -> metres along the carbody mesh. The cab's is CAB_MESH_Y: the point RR_LocoGlowCab
-- was BUILT round (tools/make_glow_panes.py reads this number out of this file). It was the seat --
-- 0.22 of the length, the cab's middle -- until Task 3.H W2 (2026-11-01) moved the seat onto the
-- engineer's chair of the model (0.2053 of the length and 1.21 tiles to her right). The mesh was not
-- re-made for that, so its origin stays where its vertices were measured from; the dome lamp moved
-- 0.26 tiles along and 1.21 across, still well inside its radius of the pane's cell.
Glow.CAB_MESH_Y = -3.762
function Glow.meshY(part)
    if part and part.key == "cab" then
        return Glow.CAB_MESH_Y
    end
    return 0
end

-- along(part, size) -> tiles along her drawn facing from the carrier's origin
-- (Body.pieceAlong's arithmetic: -meshY * RENDER_MULT * size)
function Glow.along(part, size)
    return -Glow.meshY(part) * (RR.Body.RENDER_MULT or 1.5) * (size or 0.7)
end

-- lit(part, lightState, engine, lamps, doorShut) -> bool: should this part glow right now. Her parts
-- read her light switches through RR_Lights' own rules (the power gate included); the caboose's read
-- `lamps`, the caller's answer for that car (its lamps switched on AND powered), and a door's window
-- `doorShut` as well (fully shut and not opening; an unknown door is not shut).
function Glow.lit(part, l, eng, lamps, doorShut)
    if not part then return false end
    local L = RR.Lights
    if part.key == "cab" then
        return L ~= nil and L.cabReadable ~= nil and L.cabReadable(l, eng) == true
    elseif part.key == "lens" then
        if not (L and L.effective) then return false end
        return L.effective(l, eng).head ~= L.OFF
    elseif part.key == "boards" then
        if not (L and L.effective) then return false end
        return L.effective(l, eng).boards == true
    elseif part.carrier ~= "loco" then
        if part.door and doorShut ~= true then return false end
        return lamps == true
    end
    return false
end

-- wanted(caps) -> bool, reason: are glow panes drawn at all in this view
function Glow.wanted(caps)
    if not Glow.enabled then return false, "switched off (RR.Glow.enabled)" end
    if not caps then return false, "no capabilities" end
    if caps.runsOurShaders ~= false then return false, "our shaders run (the lit skins glow)" end
    if caps.splitBody ~= true then return false, "the body is not drawn in pieces" end
    return true, "our shaders do not run (runsOurShaders=false)"
end

--------------------------------------------------------------------------
-- pieceSkin(skin, caps) -> the skin a body or car PIECE wears. Our lit skins paint the lit parts
-- in the magenta KEY (the lenses and "800" digits pure magenta, the cab glass magenta-blue, the
-- caboose panes in RR_CB_lit) for our shader to turn into light; a renderer that does not run it
-- draws the key as PAINT -- purple windows (owner, in game 2026-10-31). So while our shaders do not
-- run, a piece wears the PLAIN skin: the locomotive's every lit skin -> Lights.SKIN.DEAD (its digits
-- are light paint on a dark plate -- the owner's "white digits, no light"), a car kind's lit skin ->
-- its `off` twin (RR_KindCB litSkins). Any other skin is returned as it is.
--------------------------------------------------------------------------
local plainMemo = {}
local function plainOf(skin)
    local v = plainMemo[skin]
    if v ~= nil then return v or nil end
    local L = RR.Lights
    if L and L.SKIN then
        for _, s in pairs(L.SKIN) do
            if s == skin then v = L.SKIN.DEAD end
        end
    end
    if not v then
        local K = RR.Consist and RR.Consist.KINDS
        for _, kind in pairs(K or {}) do
            local lists = { kind.litSkin }
            for _, ls in pairs(kind.litSkins or {}) do lists[#lists + 1] = ls end
            for _, ls in ipairs(lists) do
                if ls and ls.on == skin and ls.off then v = ls.off end
            end
        end
    end
    -- a plain skin is memoised as false (asked per piece per frame); only before the kinds
    -- table exists is nothing remembered
    if v then plainMemo[skin] = v elseif RR.Consist and RR.Consist.KINDS then plainMemo[skin] = false end
    return v
end

function Glow.pieceSkin(skin, caps)
    if not skin or not caps or caps.runsOurShaders ~= false then return skin end
    return plainOf(skin) or skin
end

function Glow.isType(ty)
    for _, p in ipairs(Glow.PARTS) do
        if p.type == ty then return true end
    end
    return false
end

RR.Glow = Glow
return Glow
