--========================================================================
-- Railroader / RR_RepairKit -- the ENGINE half of repairing a node: reading a character's
-- skills and bag into the plain tables RR_Repair asks about, and spending what a pass costs.
-- docs/REPAIR_DESIGN.md steps 3-5.
--
-- NOT PURE, and in shared/ on purpose: the singleplayer bar (RR_NodeRepairAction) and the
-- server's authority (RR_ServerTrain.service, op = "node") run THIS code, so "what is in
-- his bag" and "what a pass spends" have one definition in both processes -- the rule every
-- mechanic in this mod has paid for twice (RR_Crush / RR_ServerCollision, `tractionMult` in
-- defect (W)). The RULES stay in the pure RR_Repair; this file only reads and writes the game.
--
-- Everything here only touches the character it is handed, through calls vanilla's own
-- repair paths make on both sides: getCountTypeRecurse / getSomeTypeRecurse with a full type
-- (ItemContainer.compareType accepts "Base.X"), the item's OWN container's DoRemoveItem plus
-- sendRemoveItemFromContainer (ISRepairEngine:complete, the container captured before the
-- removal -- see the Task 2.M slice-2 note on vanilla's buildUtil ordering), UseAndSync for a
-- drainable (FixingManager.useFixer), and the global addXp, which on a server hands the XP to
-- the player's client itself (LuaManager.addXp -> GameServer.addXp) and on a connected
-- client does nothing -- which is exactly why XP must be paid by the server.
--========================================================================
local Repair = (RR and RR.Repair) or require("Railroader/RR_Repair")

local Kit = {}

local function javaEach(list, fn)
    if not (list and list.size) then return nil end
    for i = 0, list:size() - 1 do
        local it = list:get(i)
        if it and fn(it) then return it end
    end
    return nil
end

-- firstMatch(inv, def, accept) -> the first item matching a tool/kept row (its tag, then its
-- types) that `accept` takes, or nil
local function firstMatch(inv, def, accept)
    if not (inv and def) then return nil end
    local hit
    if def.tag and ItemTag and ItemTag[def.tag] and inv.getAllTagRecurse and ArrayList then
        pcall(function() hit = javaEach(inv:getAllTagRecurse(ItemTag[def.tag], ArrayList.new()), accept) end)
        if hit then return hit end
    end
    for _, t in ipairs(def.types or {}) do
        pcall(function() hit = javaEach(inv:getAllTypeRecurse(t), accept) end)
        if hit then return hit end
    end
    return nil
end

local function notBroken(it)
    local b = false
    pcall(function() b = it:isBroken() and true or false end)
    return not b
end

-- tool(inv, node) -> the tool this node's pass uses: a wrench that is not broken, a torch with
-- the uses a pass spends
function Kit.tool(inv, node)
    local M = Repair.MATERIALS[node]
    if not M then return nil end
    if M.tool.wears == "uses" then
        local need = M.tool.uses or 1
        return firstMatch(inv, M.tool, function(it)
            local u = 0
            pcall(function() u = it:getCurrentUses() or 0 end)
            return notBroken(it) and u >= need
        end)
    end
    return firstMatch(inv, M.tool, notBroken)
end

-- read(character, node) -> kit, toolItem, keptItem
function Kit.read(character, node)
    local M = Repair.MATERIALS[node]
    local kit = { tool = false, kept = nil, have = {} }
    if not (M and character) then return kit end
    local inv = character:getInventory()
    local tool = Kit.tool(inv, node)
    kit.tool = tool ~= nil
    local kept
    if M.kept then
        kept = firstMatch(inv, M.kept, function() return true end)
        kit.kept = kept ~= nil
    end
    for _, alt in ipairs(M.alternatives) do
        for _, row in ipairs(alt) do
            if kit.have[row.type] == nil then
                local n = 0
                pcall(function() n = inv:getCountTypeRecurse(row.type) or 0 end)
                kit.have[row.type] = n
            end
        end
    end
    return kit, tool, kept
end

-- levels(character) -> { Mechanics = n, MetalWelding = n }
function Kit.levels(character)
    local out = {}
    for _, s in ipairs({ "Mechanics", "MetalWelding" }) do
        local v = 0
        pcall(function() v = character:getPerkLevel(Perks[s]) or 0 end)
        out[s] = v
    end
    return out
end

-- spend(character, node, kit) -> true when the chosen alternative left the bag
function Kit.spend(character, node, kit)
    local M = Repair.MATERIALS[node]
    local idx = Repair.pickAlternative(node, kit and kit.have)
    if not (M and idx) then return false end
    local inv = character:getInventory()
    for _, row in ipairs(M.alternatives[idx]) do
        local list
        pcall(function() list = inv:getSomeTypeRecurse(row.type, row.n) end)
        if not (list and list.size and list:size() >= row.n) then return false end
        for i = 0, row.n - 1 do
            local it = list:get(i)
            local c = it and it:getContainer()         -- captured BEFORE the removal
            if c then
                c:DoRemoveItem(it)
                pcall(function() if sendRemoveItemFromContainer then sendRemoveItemFromContainer(c, it) end end)
            end
        end
    end
    return true
end

-- wear(item, node): a wrench a point of condition (broken at 0 and left in the bag, as vanilla
-- does); a torch the uses a pass spends
function Kit.wear(item, node)
    local M = Repair.MATERIALS[node]
    if not (item and M) then return end
    local def = M.tool
    if def.wears == "uses" then
        for _ = 1, (def.uses or 1) do
            pcall(function()
                if item.UseAndSync then item:UseAndSync() else item:Use() end
            end)
        end
    else
        pcall(function() item:setCondition(math.max(0, (item:getCondition() or 0) - 1)) end)
    end
    pcall(function() item:syncItemFields() end)
end

-- payXp(character, skills): XP_MIN..XP_MAX into each skill (vanilla's Rand(3, 6) per fixer skill)
function Kit.payXp(character, skills)
    for _, s in ipairs(skills or {}) do
        local amount = Repair.XP_MIN
        pcall(function() amount = ZombRand(Repair.XP_MIN, Repair.XP_MAX + 1) end)
        pcall(function() addXp(character, Perks[s], amount) end)
    end
end

-- pass(character, node, condition, roll) -> outcome, kit, why
-- THE WHOLE TRANSACTION, both processes: read the man and the bag, ask the pure rule, spend
-- the material and the tool WHATEVER the roll says (D6), pay XP on success. The caller writes
-- `outcome.to` onto its own record (they differ: a client's rec, the server's e, a car).
-- Returns nil, kit, why when the pass may not be made at all -- then nothing is spent.
function Kit.pass(character, node, condition, roll)
    local levels = Kit.levels(character)
    local kit, tool = Kit.read(character, node)
    local why = Repair.nodeRefusal(node, condition, levels, kit)
    if why then return nil, kit, why end
    local out = Repair.passOutcome(node, condition, levels, roll)
    Kit.spend(character, node, kit)
    Kit.wear(tool, node)
    if out.success then Kit.payXp(character, out.xp) end
    return out, kit, nil
end

RR = RR or {}
RR.RepairKit = Kit

return Kit
