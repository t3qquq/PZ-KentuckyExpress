--[[
    Fletcher: bomb arrows (0.10). A payload that goes off where the arrow ends up: the game's own explosive
    (zombie.iso.objects.IsoTrap, what a thrown pipe bomb / flame trap / smoke bomb becomes), built from one of our
    payload items (Fletcher.Bomb*: Fletcher_Bombs.txt, DisplayCategory Explosives, the numbers in the script) and set
    off at once (trap:place(): adds it and, being instant, triggerExplosion). So the damage, line of sight (walls and
    closed doors stop it; one floor only), PvP zones and safety, kill credit, the sound and noise, the fire and
    smoke, and multiplayer (the server broadcasts AddExplosiveTrap; each client builds the trap from the item's
    SCRIPT, the packet carries no explosion numbers, and hits the zombies it owns) are vanilla's. The sandbox's
    blast power is applied in OnThrowableExplode, on every side, just before the blast is worked out
    (F.onBombExplode).
      blast      Blasting Arrow: ExplosionPower 60 in 3 tiles (no falloff: every tile in range takes the same roll,
                 p/20 .. p/10), no fire. An impact fuze: it arms after F.BOMB.arm tiles from the archer, closer a dud.
    Runs where shots resolve (single player, or the server: needs the shooter, an IsoPlayer). Every client then
    draws it (client/Fletcher/BlastFX.lua): directly in single player, by the "blast" command on a server.
    Sandbox: BombArrows (off: every bomb arrow is a dud), BombArrowDamage (x the blast's power).
    Learned from the game's Explosives Diagrams (rare, survivor houses): F.onCreateExplosivesSchematic wraps
    vanilla's OnCreate so a diagram can teach one of F.BOMB_DIAGRAMS instead.
]]
require "Fletcher/Core"
require "Fletcher/Gear"
local F = Fletcher

F.BOMB = {
    arm = 5,                                            -- tiles of flight before an impact fuze arms
    -- the payload item(s) each kind sets off (their numbers are in Fletcher_Bombs.txt)
    items = { blast = { "Fletcher.BombBlast" } },
    fused = { blast = true },                           -- (impact fuzes: the arming distance)
}
-- every payload item -> the kind it belongs to
F.BOMB_ITEMS = {}
for kind, list in pairs(F.BOMB.items) do
    for _, t in ipairs(list) do F.BOMB_ITEMS[t] = F.BOMB_ITEMS[t] or kind end
end

local function sandbox(name, default)
    local sv = SandboxVars and SandboxVars.Fletcher
    local v = sv and sv[name]
    if v == nil then return default end
    return v
end
function F.bombsOn() return sandbox("BombArrows", true) ~= false end
function F.bombDamage() return tonumber(sandbox("BombArrowDamage", 1.0)) or 1.0 end

--- Did this shot's bomb go off? Why not, if not: "off" (sandbox), "unarmed" (too close)
function F.bombCheck(shot, def, x, y)
    if not F.bombsOn() then return false, "off" end
    if F.BOMB.fused[def.bomb] then
        local s = shot.shooter
        local d = s and math.sqrt((s:getX() - x) ^ 2 + (s:getY() - y) ^ 2) or 99
        if d < F.BOMB.arm then return false, "unarmed" end
    end
    return true
end

local function place(shooter, w, sq) IsoTrap.new(shooter, w, getCell(), sq):place() end

--- Set off a kind's payload(s) on square sq, for shooter. True if placed.
-- what each kind kills in, for its archer's XP (XpRules.lua F.xpArea): its payload's ExplosionRange (tiles)
F.BOMB.xpRange = { blast = 3 }

function F.placeBomb(kind, shooter, sq)
    -- (the XP area first: the blast hits, and kills, as it's placed; dropped again if nothing went off)
    local r = F.BOMB.xpRange[kind]
    local area = r and F.xpArea and F.xpArea(shooter, sq:getX() + 0.5, sq:getY() + 0.5, sq:getZ(), r, false)
    local ok = false
    for _, t in ipairs(F.BOMB.items[kind] or {}) do
        local w = instanceItem(t)
        if w and pcall(place, shooter, w, sq) then ok = true end
    end
    if area and not ok and F.dropXpArea then F.dropXpArea(area) end
    return ok
end

local function tellClients(kind, x, y, z)
    if isServer() then
        F.sendNear("blast", { kind = kind, x = x, y = y, z = z }, x, y)        -- (the players near it: Core.lua)
    elseif F.blastFX then
        F.blastFX(kind, x, y, z)
    end
end

--- A bomb arrow arrived at (x, y, z): set it off (single player / the server). Returns true if it went off.
function F.arrowBomb(shot, x, y, z)
    local def = F.ARROW_DEFS[shot.arrow or ""]
    if not (def and def.bomb and x and y) then return false end
    z = math.floor(z or 0)
    local ok, why = F.bombCheck(shot, def, x, y)
    F.lastBomb = { kind = def.bomb, x = x, y = y, z = z, went = ok, why = why }
    if not ok then return false end
    local shooter = shot.shooter
    if not shooter then F.lastBomb.why = "nowhere"; return false end
    local sq = getCell():getGridSquare(math.floor(x), math.floor(y), z)
    if not (sq and F.placeBomb(def.bomb, shooter, sq)) then F.lastBomb.went = false; F.lastBomb.why = "nowhere"; return false end
    tellClients(def.bomb, x, y, z)
    return true
end

--- OnThrowableExplode (every side, before the blast is worked out): our payloads get the sandbox's power
function F.onBombExplode(trap, sq)
    local w = trap and trap.getHandWeapon and trap:getHandWeapon()
    local kind = w and F.BOMB_ITEMS[w:getFullType()]
    if not kind then return end
    local mul = F.bombDamage()
    if mul ~= 1 and trap:getExplosionPower() > 0 then
        trap:setExplosionPower(math.min(100, math.floor(trap:getExplosionPower() * mul + 0.5)))
    end
    F.lastBombExplode = { kind = kind, type = w:getFullType(), power = trap:getExplosionPower() }
end
Events.OnThrowableExplode.Add(function(trap, sq) if F.onBombExplode then pcall(F.onBombExplode, trap, sq) end end)

-- ---------------------------------------------------------------------------------------------
-- Learning: the game's Explosives Diagram (Base.ExplosiveSchematic, rare: survivor houses, burglars, drug
-- labs, police evidence) teaches one random bomb recipe (vanilla: 15 of them). Its OnCreate is ours: vanilla's
-- first, then F.BOMB_DIAGRAMS.chance of the time it's one of ours instead (a diagram for one arrow teaches the
-- parts it needs too). Each of ours about as likely as one of vanilla's.
local BLASTING = { "FL_MakePayloadShaft", "FL_MakeBlastingCharge", "FL_MakeImpactFuze", "FL_MakeBlastingArrow" }
F.BOMB_DIAGRAMS = {
    chance = 1 / 16,
    { name = "BlastingArrow", recipes = BLASTING },
}

--- Make this diagram teach bomb diagram `d` (one of F.BOMB_DIAGRAMS)
function F.setBombDiagram(item, d)
    local l = item:getLearnedRecipes()
    l:clear()
    for _, r in ipairs(d.recipes) do l:add(r) end
    local name = getText("IGUI_Fletcher_Diagram", item:getScriptItem():getDisplayName(), getText("ItemName_Fletcher." .. d.name))
    item:setName(name)
    item:getModData().collectibleKey = name
    item:getModData().fl_diagram = d.name
end

function F.onCreateExplosivesSchematic(item)
    ItemCodeOnCreate.onCreateExplosivesSchematic(item)
    if not F.bombsOn() then return end
    if ZombRandFloat(0, 1) < F.BOMB_DIAGRAMS.chance then
        F.setBombDiagram(item, F.BOMB_DIAGRAMS[ZombRand(#F.BOMB_DIAGRAMS) + 1])
    end
end
-- (global by name: an item script's OnCreate is a Lua path)
FletcherOnCreateExplosivesSchematic = function(item) return F.onCreateExplosivesSchematic(item) end

function F.hookExplosivesDiagram()
    local si = getScriptManager():getItem("Base.ExplosiveSchematic")
    if not si then return false end
    si:DoParam("OnCreate = FletcherOnCreateExplosivesSchematic")
    F.diagramHooked = true
    return true
end
F.hookExplosivesDiagram()

return F
