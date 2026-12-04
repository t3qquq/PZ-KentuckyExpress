require "BearMod_ClientPerf"
require "BearMod_Config"
require "BearMod_CombatTiming"
BearMod.AttackPhase = BearMod.AttackPhase or {}
local P = BearMod.AttackPhase
local clocks = setmetatable({}, { __mode = "k" })
-- Durations measured from installed GLB sampler time maxima; rates match XML.
local settings = {
    run = { selector = "bearAttackRun", duration = 1.83333333333333, rate = 1.31 },
    stand = { selector = "bearAttackStand", duration = 4, rate = 2 },
    turn = { selector = "bearAttackTurn", duration = 1.625, rate = 1.015625 },
}
function P.begin(bear, kind, swipeTiming, telegraphMs, sneakWalkSpeed)
    if isClient() and bear and (kind == "sneak" or kind == "sneak_walk") then
        clocks[bear] = { at = getTimestampMs(), config = {
            selector = "bearSneak", sneak = true,
            walking = kind == "sneak_walk",
            duration = kind == "sneak_walk" and 5.33333333333333 or 2.58333333333333,
            rate = kind == "sneak_walk" and (tonumber(sneakWalkSpeed) or 0.75)
                or 1600 / math.max(150, tonumber(telegraphMs) or 1600),
        } }
        bear:setVariable("BearModSneakPhase", 0.0)
        return
    end
    if not isClient() or not bear or not settings[kind] then return end
    clocks[bear] = { at = getTimestampMs(), config = settings[kind], swipeTiming = swipeTiming }
    -- Initialize before the destination selector creates its new track.
    bear:setVariable("BearModAttackPhase", 0.0)
    if swipeTiming then bear:setVariable("BearModSwipePhase", 0.0) end
end
local function update()
    if not isClient() then return end
    local now = getTimestampMs()
    for bear, clock in pairs(clocks) do
        if bear:getVariableBoolean(clock.config.selector) then
            -- Hold the final pose if the finish packet is late. Never release
            -- the server-owned selector or wrap the attack to its first frame.
            local phase = math.min(0.999, math.max(0, now-clock.at) * 0.001
                * clock.config.rate / clock.config.duration)
            if clock.config.sneak then
                -- Native MP idle/walk root changes must not restart sneak.
                if clock.config.walking then
                    phase = (math.max(0, now-clock.at) * 0.001
                        * clock.config.rate / clock.config.duration) % 1
                end
                bear:setVariable("BearModSneakPhase", phase)
            else
                bear:setVariable("BearModAttackPhase", phase)
            end
            if clock.swipeTiming then
                local swipePhase = BearMod.CombatTiming.swipePosition(clock.swipeTiming, now-clock.at)
                bear:setVariable("BearModSwipePhase", swipePhase)
            end
        else
            clocks[bear] = nil
        end
    end
end
Events.OnTick.Add(BearMod.ClientPerf.wrap("BearMod_AttackPhase.OnTick.update", update))
Events.OnRenderTick.Add(BearMod.ClientPerf.wrap("BearMod_AttackPhase.OnRenderTick.update", update))
