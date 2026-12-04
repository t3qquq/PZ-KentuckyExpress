-- Immersive Snow: the ground snow washed away by rain in stages (Workshop request, bigbig 2026-10-13).
--
-- Vanilla takes it in one go: ClimateManager.updateSnow adds the rain's intensity to the melt every
-- game minute it rains (whatever the temperature) and takes the whole sum off the snow at the next
-- hour change, so an hour of light rain takes a full cover to nothing at once (bytecode 42.21; its
-- melt from warmth alone is slow, about a fifteenth of the cover an hour). Here the cover follows it
-- down no faster than a full cover in RainWashHours game hours (faster in heavier rain, RAIN_FAST),
-- in steps of STAGE: the vanilla snow tiles thin out (FBORenderSnow lays a square's snow where its
-- noise is under the cover) and everything of the mod that reads ISnow.groundCover (the depth, the
-- prints, the wading, the shovelled squares, the Viewpoint add-on) goes down with them. Snow falling
-- again (vanilla's cover over the held one) is followed at once.
--
-- How: the held cover is set as the cell's snow target (IsoCell.setSnowTarget, only a field the
-- render reads) on every tick while it is over vanilla's. Vanilla sets that target at the hour change
-- in SP and on the server, and on an MP client every tick from the server's snowFracNow
-- (updateSnow); IngameState.updateInternal runs IsoWorld.update (the climate) before OnTick and
-- renders after, so the held one is what is drawn. Not with forced snow (Core.isForceSnow:
-- ISnow.snow, the debug menu), which pins vanilla's own cover. The winter sprites of the plants
-- (ErosionIceQueen) still go with vanilla's cover. A save loaded (or a server started) during a
-- washout starts from vanilla's cover.
--
-- Who works it out: SP this Lua; MP the server alone (its own cell's target too, so the server's
-- ISnow.groundCover, which drops the shovelled squares at 0 in ISnow_Cleared.lua, sees the held
-- cover), and every client draws the server's: "rainWash" { cover = percent, -1 for none } on each
-- change and every ten game minutes (ISnow_RainWashServer.lua), asked for on joining
-- (ISnow_RainWashClient.lua). Before 2026-10-23 each client held its own: the server's cover went to
-- 0 at the hour change, its shovelled squares were dropped while the clients still drew the snow,
-- and a player who joined during a washout saw none.
--
-- Console: ISnow.RainWash.stats()

require "ImmersiveSnow/ISnow_Config"

local RainWash = {}
ISnow.RainWash = RainWash

local STAGE = 0.05      -- the cover goes down in steps of this (each one rebuilds the chunks' snow)
local RAIN_FAST = 2     -- rain at full intensity washes this many times faster than RainWashHours

local held = nil        -- the cover held (0..1), nil: vanilla's
local exact = nil       -- the same before rounding down to a stage
local lastHours = nil   -- world age hours at the last tick
local stats = { holding = false, vanilla = 0, rate = 0 }
-- MP client: the server's held cover in percent (nil: none), what this client set last, and whether
-- the server has told it anything yet
local server = { cover = nil, set = nil, heard = false }
-- MP server: told on each change of the held cover (percent, nil for none); set by ISnow_RainWashServer.lua
RainWash.onChange = nil
local told = nil        -- the last value onChange was told

local function vanillaCover(cell)
    return math.max(0, math.min(1, cell:getSnowTarget() / 100))
end

local function release()
    held, exact = nil, nil
    stats.holding = false
end

-- SP and the MP server, every tick: vanilla's cover (as it set it this tick) and the one held over it
local function hold(cell)
    local hours = getGameTime():getWorldAgeHours()
    local dt = lastHours and math.max(0, hours - lastHours) or 0
    lastHours = hours
    local washHours = ISnow.opt("RainWashHours") or 0
    if washHours <= 0 or getCore():isForceSnow() then
        -- turned off while holding: vanilla's cover back (forced snow sets its own)
        if stats.holding and not getCore():isForceSnow() then
            cell:setSnowTarget(math.floor(stats.vanilla * 100 + 0.5))
        end
        release()
        return
    end
    local target = cell:getSnowTarget()
    local vanilla = vanillaCover(cell)
    -- what we set last tick and vanilla left alone
    if held and target == math.floor(held * 100 + 0.5) then
        vanilla = stats.vanilla
    end
    stats.vanilla = vanilla
    if held == nil or vanilla >= held then
        release()
        exact = vanilla
        held = vanilla
        return
    end
    local clim = getClimateManager()
    local rain = 0
    if clim:isRaining() then rain = math.min(1, clim:getPrecipitationIntensity()) end
    local rate = (1 + (RAIN_FAST - 1) * rain) / washHours
    stats.rate = rate
    exact = math.max(vanilla, exact - rate * dt)
    -- down in stages: the next stage only once the exact cover is under it
    local stage = math.max(vanilla, math.ceil(exact / STAGE - 1e-6) * STAGE)
    if stage < held then held = stage end
    local want = math.floor(held * 100 + 0.5)
    if held <= vanilla + 1e-6 then
        -- down to vanilla's: its own target back (the last stage set is still in the cell)
        want = math.floor(vanilla * 100 + 0.5)
        if target ~= want then cell:setSnowTarget(want) end
        release()
        held, exact = vanilla, vanilla
        return
    end
    stats.holding = true
    if target ~= want then cell:setSnowTarget(want) end
end

-- MP client, every tick: the server's held cover over vanilla's (vanilla sets its own every tick here)
local function follow(cell)
    local target = cell:getSnowTarget()
    local vanilla = target
    if server.set and target == server.set then vanilla = math.floor(stats.vanilla * 100 + 0.5) end
    stats.vanilla = math.max(0, math.min(1, vanilla / 100))
    local cover = server.cover
    if cover and cover > vanilla and not getCore():isForceSnow() then
        if target ~= cover then cell:setSnowTarget(cover) end
        server.set = cover
        stats.holding = true
        return
    end
    -- let go: vanilla's own back at once (it would set it again next tick anyway)
    if server.set and target == server.set and target ~= vanilla then cell:setSnowTarget(vanilla) end
    server.set = nil
    stats.holding = false
end

local function onTick()
    local cell = getCell()
    if not cell then return end
    if isClient() then
        follow(cell)
        return
    end
    hold(cell)
    if RainWash.onChange then
        local now = stats.holding and math.floor(held * 100 + 0.5) or nil
        if now ~= told then
            told = now
            RainWash.onChange(now)
        end
    end
end

-- MP server: the held cover in percent now, nil for none
function RainWash.current()
    return told
end

-- MP client: the server's held cover (percent; nil, a negative or no number for none)
function RainWash.setServerCover(cover)
    cover = tonumber(cover)
    if cover and cover ~= cover then cover = nil end
    server.cover = (cover and cover > 0) and math.floor(math.min(100, cover) + 0.5) or nil
    server.heard = true
end

function RainWash.heard()
    return server.heard
end

function RainWash.stats()
    local s
    if isClient() then
        s = string.format("[ImmersiveSnow] rain wash (MP client): %s, server's cover %s, vanilla %.2f%s",
            stats.holding and "holding" or "vanilla", server.cover and string.format("%.2f", server.cover / 100) or "none",
            stats.vanilla, server.heard and "" or ", not heard from the server yet")
    else
        s = string.format("[ImmersiveSnow] rain wash: %s, held %.2f (exact %.3f), vanilla %.2f, %.3f cover an hour, RainWashHours %s%s",
            stats.holding and "holding" or "vanilla", held or -1, exact or -1, stats.vanilla, stats.rate,
            tostring(ISnow.opt("RainWashHours")), isServer() and string.format(", sent %s", tostring(told)) or "")
    end
    print(s)
    return s
end

-- for the tests
RainWash._onTick = onTick
function RainWash._reset()
    release()
    lastHours = nil
    stats.vanilla = 0
    server.cover, server.set, server.heard = nil, nil, false
    told = nil
end

Events.OnTick.Add(onTick)
Events.OnGameStart.Add(function() RainWash._reset() end)
