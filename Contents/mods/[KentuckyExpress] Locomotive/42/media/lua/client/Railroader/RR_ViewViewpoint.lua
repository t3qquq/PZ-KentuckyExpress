--***********************************************************************
-- Railroader / RR_ViewViewpoint -- the adapter that tells RR_View about PROJECT VIEWPOINT.
--
-- Viewpoint (Workshop 3809306528, mod id `Viewpoint`, 42.21) is a Java renderer loaded by
-- ZombieBuddy. Read in its jar (2026-10-29, v0.1.6.1), not guessed:
--   * it exposes eight classes to Lua (`@Exposer.LuaClass`): `Viewpoint.View` (next, cycle,
--     nextView, cycleView), `Viewpoint.Mouse` (worldX, worldY), `Viewpoint.ModelPacks`
--     (register), FrameCaps, Keys, Loot, Pads, ReliefMap. There is NO getter for the current
--     mode: `View.next()` answers the mode the O key would switch TO. So the current mode is
--     the one BEFORE it in the cycle -- `VV.ORDER` -- and the order is a KNOB until the
--     authors confirm it or give a getter (asked 2026-10-29). `report()` prints the raw
--     answer beside the inference, so a wrong order is one console line to see.
--   * its world mesher reads getDoRender() in FloorGather / Corpses / BodyCards ONLY: our
--     hidden walls and blockers are drawn (hence honoursDoRender = false);
--   * `Patch_ModelShader` skips the game's model shaders and `ModelCapture` draws the models
--     itself (runsOurShaders = false); `ModelCull` reads getAlpha() and setSceneCulled();
--   * `Patch_CullAnimals` replaces IsoWorld.sceneCullAnimals (the 100-px border rule is theirs
--     now); `Patch_LookAngle` overrides getLookAngleRadians with the camera's yaw.
-- Its own LABELS table names the modes `first`, `third`, `isometric`; "isometric" is the
-- game's renderer again, so it maps to RR_View's "iso".
--
-- FAIL OPEN. No `Viewpoint` global, no `View.next`, a throw: not active -> the iso profile.
-- Nothing here is gated on RR_MP: a renderer is a fact about this screen, not an authority.
--
--   RR.ViewViewpoint.ORDER     the cycle `View.next()` walks (live; see above)
--   RR.ViewViewpoint.enabled   false = the adapter answers "not active" (an A/B)
--   RR.View.report()           prints this adapter's line
--***********************************************************************

RR = RR or {}
local VV = {}
RR.ViewViewpoint = VV

VV.enabled = true
-- The cycle the O key walks, as read off Viewpoint_Pad.lua's LABELS/ICONS tables. UNCONFIRMED
-- in game: if first person reads as "third" in RR.View.report(), rotate this table.
VV.ORDER = { "isometric", "first", "third" }
VV.MODE_NAMES = { isometric = "iso", first = "first", third = "third" }

VV.last = { nextRaw = nil, mode = nil, active = false, err = nil }

local function rawNext()
    local Vp = Viewpoint
    if Vp == nil then return nil, "no Viewpoint global" end
    local V = Vp.View
    if V == nil or V.next == nil then return nil, "no Viewpoint.View.next" end
    local okCall, r = pcall(V.next)
    if not okCall then return nil, "View.next threw: " .. tostring(r) end
    return r, nil
end

-- modeFromNext(nx) -> "iso" | "first" | "third" | nil: the mode BEFORE `nx` in ORDER.
function VV.modeFromNext(nx)
    if type(nx) ~= "string" then return nil end
    local n = #VV.ORDER
    for i = 1, n do
        if VV.ORDER[i] == nx then
            local prev = VV.ORDER[(i == 1) and n or (i - 1)]
            return VV.MODE_NAMES[prev] or prev
        end
    end
    return nil
end

-- detect() -> active, mode  (the descriptor's detector; RR_View pcalls it)
function VV.detect()
    if not VV.enabled then VV.last.active = false; return false, nil end
    local nx, err = rawNext()
    VV.last.nextRaw, VV.last.err = nx, err
    if nx == nil then VV.last.active = false; VV.last.mode = nil; return false, nil end
    local mode = VV.modeFromNext(nx)
    VV.last.mode = mode
    if mode == "iso" then VV.last.active = false; return false, "iso" end
    -- a mode name we do not know: Viewpoint is on and not isometric; RR_View takes defaultMode
    VV.last.active = true
    return true, mode
end

-- status() -> ZombieBuddy's record for the jar, or nil (the report line; never a gate)
function VV.status()
    local ZB = ZombieBuddy
    if ZB == nil or ZB.getJavaModStatus == nil then return nil end
    local okCall, st = pcall(ZB.getJavaModStatus, "Viewpoint")
    if okCall then return st end
    return nil
end

function VV.describe()
    local st = VV.status()
    local jar = "ZombieBuddy "
    local ZB = ZombieBuddy
    if ZB == nil then
        jar = jar .. "not loaded"
    else
        local okV, ver = pcall(function() return ZB.getVersion and ZB.getVersion() end)
        jar = jar .. (okV and ver and ("v" .. tostring(ver)) or "loaded")
        -- in game 2026-10-29 getJavaModStatus("Viewpoint") answered nil with Viewpoint running:
        -- the status API is informational here, never a gate, so a nil is said and not judged
        if st == nil then jar = jar .. ", no status row for 'Viewpoint'"
        else jar = jar .. ", jar loaded=" .. tostring(st.loaded) .. " reason=" .. tostring(st.reason) end
    end
    local l = VV.last
    return string.format("enabled=%s  View.next()=%s -> mode %s (active=%s)  order=%s  %s%s",
        tostring(VV.enabled), tostring(l.nextRaw), tostring(l.mode), tostring(l.active),
        table.concat(VV.ORDER, ">"), jar, l.err and ("  [" .. l.err .. "]") or "")
end

-- mouseWorld() -> x, y | nil: Viewpoint's depth-buffer mouse pick, in world tiles (read in the jar,
-- v0.1.6.1: MouseLua.worldX/worldY -> MouseTargets.world(Z) -> MousePick.Hit.x()/y(), nil while no
-- pick is pending or the hit is stale -- `fresh()` drops it once the mouse is 3 px from where it was
-- asked). The hit's z (in LEVELS) and its normal are in the record and NOT exposed -- question 5 to
-- the authors. RR_View pcalls this.
function VV.mouseWorld()
    local Vp = Viewpoint
    local M = Vp and Vp.Mouse
    if M == nil or M.worldX == nil or M.worldY == nil then return nil end
    local x, y = M.worldX(), M.worldY()
    if x == nil or y == nil then return nil end
    return tonumber(x), tonumber(y)
end

-- aim(player) -> x, y, dx, dy: where the CROSSHAIR looks, in plan. Read in the jar (v0.1.6.1): while
-- the mouse is captured for looking -- Viewpoint's ordinary play; its CURSOR key or a pause frees it --
-- `FP.viewInput` calls `MouseTargets.frame(false)`, so no mouse pick is asked and Mouse.worldX/worldY
-- answer nil; the crosshair's own hit (`MousePick.aimHit`) is not exposed (question 6 to the authors).
-- What IS reachable is the body: `Controls.aim` puts the player's forward direction on the crosshair's
-- yaw (`CrosshairAim.yaw` = `Look.yaw`) while he aims by the crosshair, and `Controls.turn` / `face`
-- turn him toward it otherwise (smoothed). So the plan ray is the player's position along his facing.
-- An APPROXIMATION: a head turned by free-look without the body is not seen, and in third person the
-- camera stands behind him on (about) the same line.
function VV.aim(player)
    if not player then return nil end
    local f = player:getForwardDirection()
    if not f then return nil end
    return player:getX(), player:getY(), f:getX(), f:getY()
end

local function threeD(first)
    return {
        isoCutaway      = false,
        honoursDoRender = false,
        runsOurShaders  = false,
        isoScreen       = false,
        mouseWorld      = true,
        firstPerson     = first,
        modelAlpha      = false,     -- unknown; asked the authors
        -- Characters.behind + ModelCull decide on the ORIGIN (3 tiles / 100 deg; 12 tiles /
        -- the cone + 30 deg): her 17.5-tile body is drawn as four pieces (RR_BodyPieces)
        splitBody       = true,
    }
end

local function register()
    if not (RR.View and RR.View.register) then
        print("[Railroader] RR_ViewViewpoint.lua: RR_View missing -- no renderer detection")
        return
    end
    if getTimestampMs then RR.View.clock = getTimestampMs end
    local okR, why = RR.View.register({
        id = "viewpoint", name = "Project Viewpoint (ZombieBuddy)",
        defaultMode = "first",
        modes = { first = threeD(true), third = threeD(false) },
        detect = VV.detect, describe = VV.describe, mouseWorld = VV.mouseWorld, aim = VV.aim,
    })
    if not okR then print("[Railroader] RR_ViewViewpoint.lua: register refused: " .. tostring(why)) end
end
register()

-- one log line at game start: which renderer this screen has, so a report names it
if Events and Events.OnGameStart then
    Events.OnGameStart.Add(function()
        if RR.View and RR.View.invalidate then RR.View.invalidate() end
        if RR.View and RR.View.describe then print("[Railroader] renderer: " .. RR.View.describe()) end
    end)
end

print("[Railroader] RR_ViewViewpoint.lua: loaded OK -- Project Viewpoint adapter for RR.View (RR.View.report()).")
