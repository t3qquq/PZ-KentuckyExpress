--***********************************************************************
-- Railroader / RR_Condition  -- where a strike goes, once there are two things to break.
--
-- PURE LUA, NO ENGINE DEPENDENCIES -- unit-tested in a bare interpreter
-- (tests/run_tests.lua). Design: docs/REPAIR_DESIGN.md (owner decisions 2026-09-19).
--
-- A LOCOMOTIVE HAS TWO NODES AND A CAR HAS ONE. The engine (`rec.engine.condition`,
-- saved as `rrCond`, on the wire as `ec`) is what it always was; the FRAME -- running
-- gear and carbody -- is new. A car's existing `u.condition` IS its frame.
--
-- EVERY STRIKE IS BILLED TO THE FRAME, and the engine is damaged THROUGH it -- vanilla's
-- hood rule (BaseVehicle.addDamageFront: the hit lands on EngineDoor, and the Engine takes
-- damage only if the hood is gone or below 25), made continuous so a player can see it
-- coming: at or above PASS_AT the frame shields the engine completely, below it a growing
-- share of the hit passes on, all of it at frame 0. Measured AFTER the frame has taken the
-- hit, as vanilla damages the hood and then reads it.
--
-- NO WEAR FROM RUNNING HOURS. Vanilla has none (Vehicles.Update.Engine tracks a
-- temperature whose comment promises damage no code applies), and a real 567 wears over
-- years. The one future second source of engine damage is the freeze (Task 2.E).
--
-- WHY THIS IS ITS OWN FILE: five call sites in two processes write `condition -= dmg`
-- today (RR_ObstacleSweep, RR_TrainEntity, RR_Cars.debit, RR_ServerCollision x3). The
-- rule goes here ONCE and every one of them calls it -- this project has paid four times
-- for a rule fixed in a client file and forgotten in the server one.
--***********************************************************************

local Condition = {}

Condition.C = {
    PASS_AT   = 0.50,   -- frame at/above this after a hit: the engine takes nothing (D12)
    DERAIL_LO = 0.50,   -- a frame at 0 derails at this fraction of the sound threshold (D9)
}
local C = Condition.C

local function clamp(x, lo, hi)
    if x < lo then return lo elseif x > hi then return hi else return x end
end

local function num(x, dflt)
    x = tonumber(x)
    if x == nil or x ~= x then return dflt end   -- nil or NaN
    return x
end

--------------------------------------------------------------------------
-- passShare(frameAfter) -> 0..1, the share of a hit that reaches the engine.
--------------------------------------------------------------------------
function Condition.passShare(frameAfter)
    local at = num(C.PASS_AT, 0.5)
    if at <= 0 then return 0 end
    return clamp((at - clamp(num(frameAfter, 1), 0, 1)) / at, 0, 1)
end

--------------------------------------------------------------------------
-- hit(engine, frame, dmg) -> engine', frame', toEngine
--   engine  the engine's condition 0..1, or nil for a unit that has none (a car) --
--           nil in, nil out, and nothing passes anywhere
--   frame   the frame's condition 0..1 (nil reads as sound: an old save, 1.0)
--   dmg     what the strike costs, >= 0
-- `toEngine` is what the engine actually lost, for the log line.
--------------------------------------------------------------------------
function Condition.hit(engine, frame, dmg)
    dmg = math.max(0, num(dmg, 0))
    local f0 = clamp(num(frame, 1), 0, 1)
    local f1 = math.max(0, f0 - dmg)
    if engine == nil then return nil, f1, 0 end
    local e0 = clamp(num(engine, 1), 0, 1)
    local e1 = math.max(0, e0 - dmg * Condition.passShare(f1))
    return e1, f1, e0 - e1
end

--------------------------------------------------------------------------
-- outOfOrder(engine, frame) -> nil when she may work, else "engine" | "frame".
-- Either node at 0 is OUT OF ORDER (D2). The ENGINE is named first when both are dead:
-- it is the one duct tape can lift, i.e. the one a stranded player can act on soonest.
--------------------------------------------------------------------------
function Condition.outOfOrder(engine, frame)
    if engine ~= nil and num(engine, 1) <= 0 then return "engine" end
    if num(frame, 1) <= 0 then return "frame" end
    return nil
end

--------------------------------------------------------------------------
-- derailThreshold(vSound, frame) -> the impact speed that derails this unit (D9).
-- vSound (RR_Obstacle.V_DERAIL_IMPACT, 8 m/s) at a sound frame, DERAIL_LO of it at 0,
-- linear between: 8 / 6 / 4 m/s at 100 / 50 / 0 %.
--------------------------------------------------------------------------
function Condition.derailThreshold(vSound, frame)
    local lo = clamp(num(C.DERAIL_LO, 0.5), 0, 1)
    local f = clamp(num(frame, 1), 0, 1)
    return num(vSound, 0) * (lo + (1 - lo) * f)
end

--------------------------------------------------------------------------
-- strike(eng, dmg) -> what the engine lost. THE CALL every strike site makes (five of them,
-- client and server): it writes `eng.condition` (the engine) and `eng.frame` (the frame) on
-- a locomotive's engine state through `hit`, in place. A missing `frame` is an old save and
-- reads as sound. Returns 0 and touches nothing when `eng` is not a table.
--------------------------------------------------------------------------
function Condition.strike(eng, dmg)
    if type(eng) ~= "table" then return 0 end
    local e, f, lost = Condition.hit(eng.condition, eng.frame, dmg)
    if e ~= nil then eng.condition = e end
    eng.frame = f
    return lost
end

RR = RR or {}
RR.Condition = Condition

return Condition
