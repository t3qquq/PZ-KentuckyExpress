--========================================================================
-- Railroader / RR_DoorKit -- the ENGINE half of hanging a caboose's end door (Task 3.F phase 8):
-- reading a man's skill and bag into the plain tables RR_DoorDamage asks about, and spending what
-- a door costs. RR_RepairKit's shape and its calls, for the same reason: the singleplayer bar
-- (RR_DoorInstallAction) and the server's authority (RR_ServerDoorWork) run THIS code, so "what
-- is in his bag" and "what a door spends" have one definition in both processes.
--
--   a drainable input (BlowTorch, WeldingRods) is counted in USES across every such item he
--   carries and spent one use at a time with UseAndSync (FixingManager.useFixer's call) -- vanilla's
--   crafting takes a drainable's uses from as many items as it needs;
--   a plain input is removed by its own container's DoRemoveItem + sendRemoveItemFromContainer,
--   the container captured BEFORE the removal (RR_RepairKit.spend; the Task 2.M slice-2 note);
--   the XP is the global addXp (on a server it reaches the player's client; on a connected
--   client it does nothing -- which is why the server pays it).
-- Every engine call here is one RR_RepairKit already makes, verified in the live jar
-- (InventoryItem.getCurrentUses / UseAndSync / isBroken; GameTime.getTrueMultiplier).
--========================================================================
local DD = (RR and RR.DoorDamage) or require("Railroader/RR_DoorDamage")

local Kit = {}

local function listOf(inv, t)
    local list
    pcall(function() list = inv:getAllTypeRecurse(t) end)
    return list
end

local function usesOf(it)
    local n = 0
    pcall(function() n = it:getCurrentUses() or 0 end)
    local broken = false
    pcall(function() broken = it:isBroken() and true or false end)
    return broken and 0 or n
end

-- level(character) -> MetalWelding
function Kit.level(character)
    local v = 0
    pcall(function() v = character:getPerkLevel(Perks[DD.C.SKILL]) or 0 end)
    return v
end

-- handy(character) -> the Handy trait (the bar is 50 units shorter)
function Kit.handy(character)
    local h = false
    pcall(function() h = character:hasTrait(CharacterTrait.HANDY) and true or false end)
    return h
end

-- have(character) -> { [fullType] = count or uses }
function Kit.have(character)
    local out = {}
    local inv = character and character:getInventory()
    if not inv then return out end
    for _, r in ipairs(DD.C.INPUTS) do
        local n = 0
        if r.uses then
            local list = listOf(inv, r.type)
            if list and list.size then
                for i = 0, list:size() - 1 do n = n + usesOf(list:get(i)) end
            end
        else
            pcall(function() n = inv:getCountTypeRecurse(r.type) or 0 end)
        end
        out[r.type] = n
    end
    return out
end

-- torch(character) -> a torch with a use left (for the hand model)
function Kit.torch(character)
    local inv = character and character:getInventory()
    local list = inv and listOf(inv, "Base.BlowTorch")
    if not (list and list.size) then return nil end
    for i = 0, list:size() - 1 do
        local it = list:get(i)
        if usesOf(it) > 0 then return it end
    end
    return nil
end

-- spend(character) -> true when every input left the bag
function Kit.spend(character)
    local inv = character:getInventory()
    for _, r in ipairs(DD.C.INPUTS) do
        if r.uses then
            local left = r.n
            local list = listOf(inv, r.type)
            if list and list.size then
                for i = 0, list:size() - 1 do
                    local it = list:get(i)
                    for _ = 1, math.min(left, usesOf(it)) do
                        pcall(function()
                            if it.UseAndSync then it:UseAndSync() else it:Use() end
                        end)
                        left = left - 1
                    end
                    pcall(function() it:syncItemFields() end)
                    if left <= 0 then break end
                end
            end
            if left > 0 then return false end
        else
            local list
            pcall(function() list = inv:getSomeTypeRecurse(r.type, r.n) end)
            if not (list and list.size and list:size() >= r.n) then return false end
            for i = 0, r.n - 1 do
                local it = list:get(i)
                local c = it and it:getContainer()     -- captured BEFORE the removal
                if c then
                    c:DoRemoveItem(it)
                    pcall(function() if sendRemoveItemFromContainer then sendRemoveItemFromContainer(c, it) end end)
                end
            end
        end
    end
    return true
end

-- install(character, s) -> hp, nil   or   nil, refusalText, refusalKey
-- THE WHOLE TRANSACTION, both processes: `s` is the caller's measurement of where he stands and
-- what the door is (inCab / moving / far / present -- RR_DoorDamage.REFUSALS); his skill and bag
-- are read HERE. Nothing is spent unless every rule passes; then the inputs are spent and the XP paid.
function Kit.install(character, s)
    s = s or {}
    s.level, s.have = Kit.level(character), Kit.have(character)
    local text, key = DD.refusal(s)
    if text then return nil, text, key end
    if not Kit.spend(character) then return nil, "IGUI_RR_DoorNeedItems", "items" end
    pcall(function() addXp(character, Perks[DD.C.SKILL], DD.C.XP) end)
    return DD.installHealth(s.level), nil
end

-- mult() -> the fast-forward damage multiplier (ThumpState.getFastForwardDamageMultiplier's
-- singleplayer branch; on a server getTrueMultiplier is 1 unless the server itself fast-forwards)
function Kit.mult()
    local m = 1
    pcall(function() m = getGameTime():getTrueMultiplier() or 1 end)
    return math.max(1, math.floor(m))
end

RR = RR or {}
RR.DoorKit = Kit

return Kit
