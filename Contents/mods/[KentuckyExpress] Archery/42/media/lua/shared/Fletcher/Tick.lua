--[[
    Fletcher: the one OnTick (and, on a client, the one OnPreUIDraw) for everything that runs per tick
    (0.9.1, for performance: there were 16 OnTick handlers, most of them with nothing to do most of the
    time). Each piece runs only when it has work, decided here with plain checks, not calls:

      bows in hand      F.localBowsTick (client/Fletcher/Bow.lua): the full bow sync every tick only
                        while a local player holds a bow / crossbow; then also the shot watch
                        (F.onArrowTick), aim steadiness, bowfishing rises and reels, re-nocking
      always, cheap     zombies' back-slung bows and stuck-arrow restore, a few zombies a tick
      when active       flights in the air, flares burning (client lights), bomb arrow blasts, noisemakers and flares sounding, a shot waiting to resolve, lit fire
                        arrows (every F.BURN_CHECK_MS), tripwire traps (every F.TRAP.every ticks),
                        kill XP owed for earlier hits (F.killCreditTick, every F.KILL_CHECK_MS)
      multiplayer       other players' bows (F.onBowTick, every 0.5 s), stuck arrows shown on this
                        client's zombies (F.netStuckScan, every 0.5 s); the server's own tick is in
                        server/Fletcher/Server.lua
      ViewPoint         its flight pool, only with ViewPoint loaded
    Everything is looked up by name each tick, so a hot reload of any file applies.
]]

require "Fletcher/Core"
local F = Fletcher

F.tickCount = F.tickCount or 0
F.anyBowHeld = false

-- Errors caught in Fletcher's per-tick work: kept (what, the error, how often, when first) for the compatibility
-- check (client/Fletcher/Diagnostics.lua) and logged once each, so another mod breaking something shows up in
-- console.txt instead of failing silently
F.errors = F.errors or {}
function F.recordError(what, err)
    local e = F.errors[what]
    if e then e.count = e.count + 1; return end
    F.errors[what] = { err = tostring(err), count = 1, at = getTimestampMs() }
    print("[Fletcher] Failed: " .. what .. ": " .. tostring(err) .. " (logged once; Mod Options > Fletcher > Check compatibility)")
end

-- Problems noticed while playing (not errors: another mod getting in the way, e.g. a worn item hiding the bow, or a
-- vanilla function Fletcher wraps replaced without calling it): kept for the compatibility check, logged once each
F.problems = F.problems or {}
function F.recordProblem(what, text)
    local p = F.problems[what]
    if p then p.count = p.count + 1; return end
    F.problems[what] = { text = tostring(text), count = 1, at = getTimestampMs() }
    print("[Fletcher] Problem: " .. what .. ": " .. tostring(text) .. " (logged once; Mod Options > Fletcher > Check compatibility)")
end

local function run(name, ...)
    local f = F[name]
    if f then
        local ok, err = pcall(f, ...)
        if not ok then F.recordError(name, err) end
    end
end

function F.onFletcherTick()
    local now = getTimestampMs()
    F.tickCount = F.tickCount + 1
    F.lastFrameMs = F.lastTickMs and (now - F.lastTickMs) or 0      -- (how long the last frame took: Flight.lua's redraw cadence)
    F.lastTickMs = now
    local client = not isServer()

    if client and F.localBowsTick then
        local ok, active = pcall(F.localBowsTick, now)
        if not ok then F.recordError("localBowsTick", active) end      -- (the bow sync: its look, animations, stats)
        F.anyBowHeld = ok and active or false
        if F.anyBowHeld then
            run("onArrowTick")
            run("aimSteadyTick", now)
            run("onBowfishingTick")
            run("onRenockTick")
        elseif F.pendingShots and #F.pendingShots > 0 then
            run("onArrowTick")
        end
        if F.flights and #F.flights > 0 then run("onFlightTick") end
        run("zombieBowsStep")
        if isClient() then
            run("onBowTick")
            run("netStuckScan")
        end
        if Viewpoint ~= nil then run("viewpointPoolTick") end
        if F.flareLightsActive and F.flareLightsActive() then run("flareLightTick", now) end     -- (FlareLight.lua)
        if F.blastsActive and F.blastsActive() then run("blastTick", now) end                   -- (BlastFX.lua)
    end

    if F.noises and #F.noises > 0 then run("onNoiseTick") end
    if F.stickies and #F.stickies > 0 then run("stickyTick", now) end                -- (Bombs.lua: sticky arrows' fuzes)
    if F.pendingKnockdowns and #F.pendingKnockdowns > 0 then run("knockdownTick", now) end
    if not isClient() then
        if F.nextBurnCheck == nil or now >= F.nextBurnCheck then run("fireLightTick") end
        run("restoreStuckStep", now)
        if F.TRAP and F.tickCount % F.TRAP.every == 0 then run("trapTick") end
        -- (also while XpRules.lua has repeat-hit records or areas to forget)
        if now >= (F.nextKillCheck or 0) and ((F.killCredits and #F.killCredits > 0) or (F.xpAreas and #F.xpAreas > 0)
                or (F.xpHitLast and now - F.xpHitLast <= F.XP_RULES.repeatHit.windowMs + 1000)) then run("killCreditTick", now) end
    end
end

--- Client: the aim mark and reticle while a bow is in hand (and once more after, to give the cursor
--- back), the flight trails while any are fading
function F.onFletcherUIDraw()
    F.uiFrame = (F.uiFrame or 0) + 1        -- (per-frame caches: AimMark.lua's target)
    if F.hidVanilla or F.aimMarkOn then
        run("drawAimMark")
    elseif F.anyBowHeld then
        local p = getPlayer()
        if p and p:isAiming() then run("drawAimMark") end         -- (the mark and reticle show only aiming)
    end
    if F.trails and #F.trails > 0 then run("drawTrails") end
    if F.flareLights and #F.flareLights > 0 then run("drawFlareGlows") end           -- (FlareLight.lua)
    if F.blasts and #F.blasts > 0 then run("drawBlasts") end                         -- (BlastFX.lua)
    if F.debugPadAim then run("drawPadAimPoint") end                                -- (a check: Projectile.lua)
end

Events.OnTick.Add(function() F.onFletcherTick() end)
if not isServer() then
    Events.OnPreUIDraw.Add(function() F.onFletcherUIDraw() end)
end

return F
