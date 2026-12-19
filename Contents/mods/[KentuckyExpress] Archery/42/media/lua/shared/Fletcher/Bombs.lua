--[[
    Fletcher: bomb arrows (0.10). A payload that goes off where the arrow ends up: the game's own explosive
    (zombie.iso.objects.IsoTrap, what a thrown pipe bomb / flame trap / smoke bomb becomes), built from one of our
    payload items (Fletcher.Bomb*: Fletcher_Bombs.txt, DisplayCategory Explosives, the numbers in the script) and set
    off at once (trap:place(): adds it and, being instant, triggerExplosion). So the damage, line of sight (walls and
    closed doors stop it; one floor only), PvP zones and safety, kill credit, the sound and noise, the fire and
    smoke, and multiplayer (the server broadcasts AddExplosiveTrap; each client builds the trap from the item's
    SCRIPT, the packet carries no explosion numbers, and hits the zombies it owns) are vanilla's. The sandbox's
    blast power and the concussion's knockdown are applied in OnThrowableExplode, on every side, just before the
    blast is worked out (F.onBombExplode).
      blast      Blasting Arrow: ExplosionPower 60 in 3 tiles (no falloff: every tile in range takes the same roll,
                 p/20 .. p/10), no fire. An impact fuze: it arms after F.BOMB.arm tiles from the archer, closer a dud.
      shrapnel   Shrapnel Arrow: the blast, and nails thrown out to 5 tiles (a second, weaker trap: Fletcher.BombShrapnel)
      concussion Concussion Arrow: a small blast (20 in 2 tiles), very loud, and knocks zombies down out to
                 F.BOMB.concussion.knock tiles
      sticky     Sticky Arrow: glued in what it hits (or lying where it lands), it goes off after F.BOMB.sticky.fuse
                 seconds where that is then: walk a bomb into a horde (F.stickies, F.stickyTick)
      fire       Incendiary Arrow: a ring of fire 3 tiles; lit like a fire arrow, a dud unlit.
      smoke      Smoke Arrow: smoke 3 tiles (zombies in it lose their target), no fire; lit too. Its trap stays while it
                 smokes and shows as the spent arrow (Fletcher.BombSmoke's model).
    Runs where shots resolve (single player, or the server: needs the shooter, an IsoPlayer). Every client then
    draws it (client/Fletcher/BlastFX.lua): directly in single player, by "blast" / "sticky" commands on a server.
    Sandbox: BombArrows (off: every bomb arrow is a dud), BombArrowFire (off: no fire from them: the incendiary is a
    dud), BombArrowDamage (x the blast's power).
    Learned from the game's Explosives Diagrams (rare, survivor houses): F.onCreateExplosivesSchematic wraps
    vanilla's OnCreate so a diagram can teach one of F.BOMB_DIAGRAMS instead.
]]
require "Fletcher/Core"
require "Fletcher/Gear"
local F = Fletcher

F.BOMB = {
    arm = 5,                                            -- tiles of flight before an impact fuze arms
    -- the payload item(s) each kind sets off (their numbers are in Fletcher_Bombs.txt)
    items = { blast = { "Fletcher.BombBlast" }, shrapnel = { "Fletcher.BombBlast", "Fletcher.BombShrapnel" },
              concussion = { "Fletcher.BombConcussion" }, sticky = { "Fletcher.BombBlast" },
              fire = { "Fletcher.BombFire" }, smoke = { "Fletcher.BombSmoke" } },
    fused = { blast = true, shrapnel = true, concussion = true },        -- (impact fuzes: the arming distance)
    concussion = { knock = 4 },                                         -- tiles a concussion knocks zombies down
    sticky = { fuse = 5 },                                              -- seconds, from when it strikes
}
-- every payload item -> the kind it belongs to
F.BOMB_ITEMS = {}
for kind, list in pairs(F.BOMB.items) do
    for _, t in ipairs(list) do F.BOMB_ITEMS[t] = F.BOMB_ITEMS[t] or kind end
end
F.BOMB_ITEMS["Fletcher.BombShrapnel"] = "shrapnel"

local function sandbox(name, default)
    local sv = SandboxVars and SandboxVars.Fletcher
    local v = sv and sv[name]
    if v == nil then return default end
    return v
end
function F.bombsOn() return sandbox("BombArrows", true) ~= false end
function F.bombFireOn() return sandbox("BombArrowFire", true) ~= false end
function F.bombDamage() return tonumber(sandbox("BombArrowDamage", 1.0)) or 1.0 end

--- Did this shot's bomb go off? Why not, if not: "off" (sandbox), "unlit", "unarmed" (too close), "nofire"
function F.bombCheck(shot, def, x, y)
    if not F.bombsOn() then return false, "off" end
    if def.fire and not shot.lit then return false, "unlit" end
    if def.bomb == "fire" and not F.bombFireOn() then return false, "nofire" end
    if F.BOMB.fused[def.bomb] then
        local s = shot.shooter
        local d = s and math.sqrt((s:getX() - x) ^ 2 + (s:getY() - y) ^ 2) or 99
        if d < F.BOMB.arm then return false, "unarmed" end
    end
    return true
end

local function place(shooter, w, sq) IsoTrap.new(shooter, w, getCell(), sq):place() end

--- Set off a kind's payload(s) on square sq, for shooter. True if placed.
-- what each kind kills in, for its archer's XP (XpRules.lua F.xpArea): its payload's ExplosionRange (tiles); fire: an
-- area kills by burning count in instead; smoke: none
F.BOMB.xpRange = { blast = 3, shrapnel = 5, concussion = 2, sticky = 3, fire = "fire" }

function F.placeBomb(kind, shooter, sq)
    -- (the XP area first: the blast hits, and kills, as it's placed; dropped again if nothing went off)
    local r = F.BOMB.xpRange[kind]
    local area = r and F.xpArea and F.xpArea(shooter, sq:getX() + 0.5, sq:getY() + 0.5, sq:getZ(), r ~= "fire" and r or 0, r == "fire")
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

--- What a target is to the network: "zombie" / "animal" / "player", or nil
local function kindOf(t)
    if not (t and t.getOnlineID) then return nil end
    if instanceof(t, "IsoZombie") then return "zombie" end
    if instanceof(t, "IsoAnimal") then return "animal" end
    if F.isPerson and F.isPerson(t) then return "player" end
    return nil
end

--- A bomb arrow arrived at (x, y, z): set it off (single player / the server). Returns true if it went off (a
--- sticky arrow: armed, it goes off later).
function F.arrowBomb(shot, x, y, z)
    local def = F.ARROW_DEFS[shot.arrow or ""]
    if not (def and def.bomb and x and y) then return false end
    z = math.floor(z or 0)
    local ok, why = F.bombCheck(shot, def, x, y)
    F.lastBomb = { kind = def.bomb, x = x, y = y, z = z, went = ok, why = why }
    if not ok then return false end
    local shooter = shot.shooter
    if not shooter then F.lastBomb.why = "nowhere"; return false end
    if def.bomb == "sticky" then
        local t = shot.target
        if t and t.isDead and t:isDead() then t = nil end
        local s = { shooter = shooter, x = x, y = y, z = z, follow = t, at = getTimestampMs() + F.BOMB.sticky.fuse * 1000 }
        table.insert(F.stickies, s)
        F.lastSticky = s
        if isServer() then
            F.sendNear("sticky", { x = x, y = y, z = z, fuse = F.BOMB.sticky.fuse,      -- (the players near it)
                                   id = t and t:getOnlineID() or -1, kind = kindOf(t) or "none" }, x, y)
        elseif F.stickyFX then
            F.stickyFX(x, y, z, F.BOMB.sticky.fuse, t)
        end
        return true
    end
    local sq = getCell():getGridSquare(math.floor(x), math.floor(y), z)
    if not (sq and F.placeBomb(def.bomb, shooter, sq)) then F.lastBomb.went = false; F.lastBomb.why = "nowhere"; return false end
    tellClients(def.bomb, x, y, z)
    return true
end

-- sticky bombs counting down (single player / the server): where they are when they go off
F.stickies = F.stickies or {}
function F.stickyTick(now)
    now = now or getTimestampMs()
    for i = #F.stickies, 1, -1 do
        local s = F.stickies[i]
        local t = s.follow
        if t and t:getCurrentSquare() then
            s.x, s.y, s.z = t:getX(), t:getY(), math.floor(t:getZ())     -- (alive or a body: where it is)
        end
        if now >= s.at then
            table.remove(F.stickies, i)
            local sq = getCell():getGridSquare(math.floor(s.x), math.floor(s.y), s.z)
            s.went = sq ~= nil and F.bombsOn() and F.placeBomb("sticky", s.shooter, sq)
            if s.went then tellClients("sticky", s.x, s.y, s.z) end
            F.lastStickyBlast = s
        end
    end
end

--- OnThrowableExplode (every side, before the blast is worked out): our payloads get the sandbox's power, and a
--- concussion knocks down the zombies this side owns (single player: all; a client: its own; a server: none)
function F.onBombExplode(trap, sq)
    local w = trap and trap.getHandWeapon and trap:getHandWeapon()
    local kind = w and F.BOMB_ITEMS[w:getFullType()]
    if not kind then return end
    local mul = F.bombDamage()
    if mul ~= 1 and trap:getExplosionPower() > 0 then
        trap:setExplosionPower(math.min(100, math.floor(trap:getExplosionPower() * mul + 0.5)))
    end
    F.lastBombExplode = { kind = kind, type = w:getFullType(), power = trap:getExplosionPower() }
    if kind == "concussion" and sq and not isServer() then
        local r = F.BOMB.concussion.knock
        local cx, cy, cz = sq:getX(), sq:getY(), sq:getZ()
        local cell = getCell()
        local n = 0
        for dx = -r, r do for dy = -r, r do                  -- (the squares in range, not every zombie in the cell)
            local s = dx * dx + dy * dy <= r * r and cell:getGridSquare(cx + dx, cy + dy, cz)
            local mo = s and s:getMovingObjects()
            for i = 0, (mo and mo:size() or 0) - 1 do
                local z = mo:get(i)
                if instanceof(z, "IsoZombie") and not z:isDead() and (not isClient() or z:isLocal()) then
                    z:setStaggerBack(true)
                    z:knockDown(ZombRand(2) == 0)
                    n = n + 1
                end
            end
        end end
        F.lastBombExplode.knocked = n
    end
end
Events.OnThrowableExplode.Add(function(trap, sq) if F.onBombExplode then pcall(F.onBombExplode, trap, sq) end end)

-- ---------------------------------------------------------------------------------------------
-- Learning: the game's Explosives Diagram (Base.ExplosiveSchematic, rare: survivor houses, burglars, drug
-- labs, police evidence) teaches one random bomb recipe (vanilla: 15 of them). Its OnCreate is ours: vanilla's
-- first, then F.BOMB_DIAGRAMS.chance of the time it's one of ours instead (a diagram for one arrow teaches the
-- parts it needs too). Each of ours about as likely as one of vanilla's.
local BLASTING = { "FL_MakePayloadShaft", "FL_MakeBlastingCharge", "FL_MakeImpactFuze", "FL_MakeBlastingArrow" }
local function with(list, last)
    local out = {}
    for _, r in ipairs(list) do out[#out + 1] = r end
    out[#out + 1] = last
    return out
end
F.BOMB_DIAGRAMS = {
    chance = 6 / 21,
    { name = "BlastingArrow", recipes = BLASTING },
    { name = "ShrapnelArrow", recipes = with(BLASTING, "FL_MakeShrapnelArrow") },
    { name = "StickyArrow", recipes = with(BLASTING, "FL_MakeStickyArrow") },
    { name = "ConcussionArrow", recipes = { "FL_MakePayloadShaft", "FL_MakeImpactFuze", "FL_MakeConcussionArrow" } },
    { name = "IncendiaryArrow", recipes = { "FL_MakePayloadShaft", "FL_MakeIncendiaryArrow" } },
    { name = "SmokeArrow", recipes = { "FL_MakeSmokeArrow" } },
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
