-- Immersive Snow: the 3D snow on the ground slows you down, only with the Immersive Snow - Viewpoint
-- add-on, which lays that snow (ISnow.Viewpoint.snow3DGround: its bridge 1.3 or later and Snow3DGround
-- on). Without it the snow is vanilla's flat tiles and nothing here runs: no slowdown in vanilla (the
-- author, 2026-10-23). It goes through the game's own mechanics, nothing forced on the
-- character's movement (cutting its steps short each frame made it jerk, seen in game 2026-10-20;
-- the game's walk speed itself cannot be set from Lua: calculateWalkSpeed sets it after
-- OnPlayerUpdate and the animator reads it before any later Lua event):
--   * wading tires: moving through the snow costs endurance on top of the game's own (ENDURANCE_*
--     a second at SLOW_FULL), and the game slows a tired character down and stops it running
--     (its endurance moodles: calculateBaseSpeed, isRunning);
--   * no speed limits (the author, 2026-10-25): sprinting stays allowed (setAllowSprint took it
--     from 0.3 m until then) and a vehicle keeps its top speed (setMaxSpeed held it to 55 % at
--     0.45 m; neither is saved with the game, so nothing is left behind). A sprint costs the most
--     endurance, so one through deep snow soon runs out.
-- Cold does the rest: the snow wets the clothes (ISnow_SnowWetness.lua), and the game slows a
-- character with hypothermia (Thermoregulator.getMovementModifier).
--
-- The depth: ISnow.groundCover() (0..1, the snow level) times SnowDepth (cm at level 1, the same
-- depth the Viewpoint add-on draws), on a square under the sky on level 0 with the vanilla snow on
-- it (cell:gridSquareIsSnow, as the prints), not cleared with a shovel (ISnow.Cleared); on a
-- trampled path (ISnow.Paths.levelAt) a quarter less for each strength. The share of the way from
-- SLOW_FROM to SLOW_FULL is smoothed (SMOOTH_S): a patchy edge of the snow does not jerk it.
--
-- Local players only (each MP client its own; SnowSlowdown and SnowDepth are the server's alone in MP:
-- ISnow.MP_SERVER; in SP the player may turn it off at the top of Options > Mods).
-- Zombies are not slowed. Not checked in MP: that the server keeps a client's endurance as set here.
--
-- Console: ISnow.SnowSlowdown.stats(), ISnow.SnowSlowdown.force(metres | nil) (holds the depth everywhere
-- outdoors, to try it).

require "ImmersiveSnow/ISnow_Config"

local SnowSlowdown = {}
ISnow.SnowSlowdown = SnowSlowdown

local SLOW_FROM = 0.1            -- m of snow from which it tells ...
local SLOW_FULL = 0.45           -- ... and is at its strongest
-- endurance (0..1) a second of moving at SLOW_FULL, on top of the game's (sprinting alone costs it
-- about 0.01 a second): a few minutes of wading through the snow tire a character
local ENDURANCE_WALK = 0.0008
local ENDURANCE_RUN = 0.002
local ENDURANCE_SPRINT = 0.003
local PATH_EASE = 0.25           -- a trampled path takes this share of the depth off per strength
local SMOOTH_S = 0.4             -- s, the share follows the squares' depth this fast
local RECHECK_MS = 1000          -- the square's depth looked up again this often while standing on it
local COVER_MS = 2000            -- the snow level and the options read again this often

local states = {}                -- [player index] = state
local cover, coverAt = 0, -1
local depthFull, slowdownOn = 0.35, true
local forced = nil
local stats = { updates = 0, tired = 0, errors = 0, lastError = nil }

local function refreshCover(now)
    if coverAt >= 0 and now - coverAt < COVER_MS then return end
    coverAt = now
    cover = ISnow.groundCover()
    depthFull = (ISnow.opt("SnowDepth") or 35) / 100
    local vp = ISnow.Viewpoint
    slowdownOn = ISnow.opt("SnowSlowdown") ~= false and vp ~= nil and vp.snow3DGround ~= nil and vp.snow3DGround()
end

-- Metres of snow on square sq (0 where it does not lie or is cleared).
function SnowSlowdown.depthAt(sq)
    if not sq or sq:getZ() ~= 0 or not sq:isOutside() then return 0 end
    local x, y = sq:getX(), sq:getY()
    if forced then return forced end
    if cover <= 0 then return 0 end
    local cell = getCell()
    if not cell or not cell:gridSquareIsSnow(x, y, 0) then return 0 end
    if ISnow.Cleared and ISnow.Cleared.has(x, y) then return 0 end
    local d = cover * depthFull
    local paths = ISnow.Paths
    if paths and paths.levelAt then
        d = d * math.max(0, 1 - PATH_EASE * paths.levelAt(x, y, 0))
    end
    return d
end

local function smooth(a, b, x)
    local t = math.max(0, math.min(1, (x - a) / (b - a)))
    return t * t * (3 - 2 * t)
end

local function onPlayerUpdate(player)
    if not player or not player:isLocalPlayer() then return end
    local now = getTimestampMs()
    refreshCover(now)
    local key = player:getPlayerNum()
    local st = states[key]
    if not st then
        st = { share = 0, target = 0, at = now, checked = -1, depth = 0 }
        states[key] = st
    end
    stats.updates = stats.updates + 1
    local dt = math.max(0, math.min(0.5, (now - st.at) / 1000))
    st.at = now
    -- in a vehicle the snow takes nothing (no speed limits, see the top)
    if not slowdownOn or player:getVehicle() or (player.isNoClip and player:isNoClip()) then
        st.share, st.target = 0, 0
        return
    end
    local sq = player:getCurrentSquare()
    if sq ~= st.sq or now - st.checked >= RECHECK_MS then
        st.sq, st.checked = sq, now
        st.depth = SnowSlowdown.depthAt(sq)
        st.target = smooth(SLOW_FROM, SLOW_FULL, st.depth)
    end
    st.share = st.share + (st.target - st.share) * math.min(1, dt / SMOOTH_S)

    -- wading tires
    if st.share > 0.001 and player:isPlayerMoving() then
        local rate = player:isSprinting() and ENDURANCE_SPRINT or (player:isRunning() and ENDURANCE_RUN or ENDURANCE_WALK)
        player:getStats():remove(CharacterStat.ENDURANCE, rate * st.share * dt)
        stats.tired = stats.tired + 1
    end
end

local function onPlayerUpdateSafe(player)
    local ok, err = pcall(onPlayerUpdate, player)
    if not ok then
        stats.errors = stats.errors + 1
        stats.lastError = tostring(err)
    end
end

-- Console: hold the depth (metres) on every outdoor square on level 0, or nil to go back.
function SnowSlowdown.force(metres)
    forced = metres and tonumber(metres) or nil
    for _, st in pairs(states) do st.checked = -1 end
    coverAt = -1
    return forced
end

function SnowSlowdown.stats()
    local st = states[0] or {}
    local p = getSpecificPlayer(0)
    local s = string.format("snow slowdown: %s, level %.2f, depth at level 1 %.2f m%s, player 0: depth %.2f m, share %.2f (%.2f smoothed), endurance %.3f; updates %d, tired %d, errors %d%s",
        slowdownOn and "on" or (ISnow.opt("SnowSlowdown") ~= false and "off (no Immersive Snow - Viewpoint 1.3 with 3D snow on the ground)" or "off"), cover, depthFull, forced and string.format(" (forced %.2f m)", forced) or "",
        st.depth or 0, st.target or 0, st.share or 0,
        p and p:getStats():get(CharacterStat.ENDURANCE) or -1,
        stats.updates, stats.tired, stats.errors, stats.lastError and (": " .. stats.lastError) or "")
    print(s)
    return s
end

ISnow.listen("OnPlayerUpdate", "SnowSlowdown", onPlayerUpdateSafe)
