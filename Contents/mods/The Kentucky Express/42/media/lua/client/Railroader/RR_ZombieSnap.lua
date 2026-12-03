-- RR_ZombieSnap.lua -- the cell's zombies, walked ONCE a tick (player report 2026-10-27: 60 -> 8 fps
-- beside the depot's boxcars, our Lua 72-78 % of the frame).
--
-- The keep-out clamp walked the whole zombie list once per RECORD per tick -- the locomotive and every
-- standing cut -- and asked each zombie two Java getters and RR_CarBoarders.claims before it ever asked
-- whether the zombie was anywhere near; the crush and the boxcar boarders did the same in their own
-- walks. With a town's population in the cell that is thousands of calls a frame for a handful of
-- zombies that matter. Here the list is read once per tick into flat arrays (object, x, y, z), and every
-- consumer culls by reach in arithmetic first, then reads the few it keeps afresh.
--
--   RR.ZombieSnap.get() -> n, objs, xs, ys, zs   (arrays 1..n; built once a tick, reused tables)
--
-- A tick is counted on OnTickEvenPaused, which the engine fires every frame BEFORE OnTick
-- (IngameState :1311 against :1657), so whatever order the consumers registered in, the first of them
-- in a frame sees a new count and rebuilds, and the rest reuse it. Positions are the
-- engine's at that moment: good for culling, and a consumer that MOVES a zombie reads it again.
-- Knob RR.ZombieSnap.enabled = false -> get() returns nothing and every consumer falls back to its own
-- list walk (the old behaviour, for an A/B).
RR = RR or {}
local Snap = RR.ZombieSnap or {}
RR.ZombieSnap = Snap

Snap.enabled = (Snap.enabled ~= false)
Snap.tick = Snap.tick or 0
Snap.built = -1
Snap.n = 0
Snap.objs, Snap.xs, Snap.ys, Snap.zs = Snap.objs or {}, Snap.xs or {}, Snap.ys or {}, Snap.zs or {}
Snap.stats = Snap.stats or { builds = 0, served = 0 }

local function listOf()
    local cell = getCell and getCell()
    if not cell then return nil end
    return cell:getZombieList()
end

-- get(): the snapshot of this tick, building it on the first call
function Snap.get()
    if not Snap.enabled then return nil end
    if Snap.built ~= Snap.tick then
        Snap.built = Snap.tick
        local ok, list = pcall(listOf)
        local n = 0
        if ok and list then
            local objs, xs, ys, zs = Snap.objs, Snap.xs, Snap.ys, Snap.zs
            local size = list:size()
            for i = 0, size - 1 do
                local z = list:get(i)
                if z then
                    n = n + 1
                    objs[n] = z
                    xs[n], ys[n], zs[n] = z:getX(), z:getY(), z:getZ() or 0
                end
            end
            for k = n + 1, Snap.n do objs[k] = nil end      -- no stale object kept alive past its tick
        end
        Snap.n = n
        Snap.stats.builds = Snap.stats.builds + 1
    end
    Snap.stats.served = Snap.stats.served + 1
    return Snap.n, Snap.objs, Snap.xs, Snap.ys, Snap.zs
end

function Snap.onTick() Snap.tick = Snap.tick + 1 end

function Snap.report()
    print(string.format("[Railroader] zombie snapshot: %s; %d zombie(s) in the last build; builds %d, served %d (%.1f per build)",
        Snap.enabled and "ON" or "OFF (consumers walk the list themselves)", Snap.n, Snap.stats.builds,
        Snap.stats.served, Snap.stats.builds > 0 and Snap.stats.served / Snap.stats.builds or 0))
end

if Events and Events.OnTickEvenPaused then Events.OnTickEvenPaused.Add(Snap.onTick) end

print("[Railroader] RR_ZombieSnap.lua: loaded OK (the cell's zombies walked once a tick)")
return Snap
