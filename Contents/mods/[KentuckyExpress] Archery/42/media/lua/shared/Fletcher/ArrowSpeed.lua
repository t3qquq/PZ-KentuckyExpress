-- [KentuckyExpress] Archery - arrow speed sandbox option (client and server)
--
-- Kept as a wrapper around the forked Fletcher code (it was the separate Archery Fix mod before the fork):
-- it replaces functions of Fletcher's after they load, and Fletcher's own files are not edited for it.
--
-- Fletcher 0.13.0 flies every arrow at F.PROJ.speed: 40 tiles a second from a bow,
-- 50 from a crossbow, with no option. It is read in two places only, both as F.PROJ.speed[kind]:
-- the launch (shared/Fletcher/Projectile.lua, F.newProjectile) and the server's check that a
-- reported launch is one the bow can make (server/Fletcher/Server.lua, F.serverFlight).
--
-- This file swaps that table for one that answers base speed x the sandbox option
-- KEFletcher.ArrowSpeed (page Fletcher, 0.25 to 5, default 4), read live on every shot, so the
-- client and the server always agree and a change by an admin applies to the next arrow.
-- Gravity is untouched: a faster arrow flies flatter and a lob reaches farther, a slower one drops
-- sooner (a real change of speed, not only of flight time). A bomb arrow's "heavy" factor and a
-- part-draw lob still scale from this speed.

local TAG = "[KE-Archery] "

require "Fletcher/Projectile"

local F = Fletcher
if not (F and type(F.PROJ) == "table" and type(F.PROJ.speed) == "table") then
    print(TAG .. "Fletcher.PROJ.speed not found: arrow speed option inactive (Fletcher changed?)")
    return
end
if F.ke_baseSpeed then return end               -- (already installed)

local MIN, MAX = 0.25, 5.0

-- Fletcher's own speeds, copied before the table is replaced.
local base = {}
for kind, value in pairs(F.PROJ.speed) do base[kind] = value end
F.ke_baseSpeed = base

local logged = nil

--- The sandbox multiplier, kept inside the option's own range.
local function multiplier()
    local mult = SandboxVars.KEFletcher.ArrowSpeed
    if mult < MIN then mult = MIN elseif mult > MAX then mult = MAX end
    if mult ~= logged then
        logged = mult
        print(TAG .. string.format("arrow speed multiplier=%.2f bow=%.1f crossbow=%.1f tiles/s",
            mult, (base.bow or 40) * mult, (base.crossbow or 50) * mult))
    end
    return mult
end
F.ke_arrowSpeedMultiplier = multiplier

F.PROJ.speed = setmetatable({}, {
    __index = function(_, kind)
        local value = base[kind]
        if value == nil then return nil end
        return value * multiplier()
    end,
})

print(TAG .. "arrow speed option active (sandbox KEFletcher.ArrowSpeed)")
