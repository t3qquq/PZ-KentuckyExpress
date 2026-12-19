--[[
    Fletcher: Gather Arrows (#57). One action picks up every Fletcher arrow and bolt (damaged and matched ones
    too, each keeping its fletching) within F.GATHER.radius tiles on the player's floor: lying on the ground,
    stuck in walls, trees and archery targets (all world items), and in corpses (stuck arrows move into the
    corpse's inventory when a zombie dies). Live zombies keep theirs until they die.

    It's vanilla's own pick-up, square by square on a nearest-first route: walk next to the square
    (luautils.walkAdj, keeping the queue), then FletcherGatherHereAction makes that square's pick-ups on arrival
    and queues them next: a grab per arrow (ISGrabItemAction; on a server client a transfer action, as vanilla's
    world menu does) and a transfer out of each corpse. (Made on arrival: a server transfer made before the walk
    fails after it, as vanilla's own grab from a distance does.) A last short step (FletcherStowArrowsAction)
    moves the gathered arrows into a worn quiver while there's room.

    Offered in the reload radial ("Gather Arrows" with the count, client/Fletcher/Radial.lua) and in the world
    right-click menu (also the controller's interact menu) when any are near.
]]
require "TimedActions/ISBaseTimedAction"
require "TimedActions/ISGrabItemAction"
require "TimedActions/ISInventoryTransferAction"
require "Fletcher/Core"
require "Fletcher/Gear"
local F = Fletcher

F.GATHER = {
    radius = 6,         -- tiles around the player
    grabTime = 15,      -- ticks per arrow picked up (vanilla's floor grab: 50 for most items)
    stowTime = 10,      -- ticks for the last step (into the quiver)
}

--- A Fletcher arrow or bolt item (any kind: plain, matched, special, damaged)
function F.isGatherable(item)
    if not item then return false end
    local t = item:getFullType()
    if F.ARROW_DEFS[t] then return true end
    return t:find("^Fletcher%.Damaged") ~= nil
end

--- Every arrow / bolt within F.GATHER.radius on the player's floor, grouped by where it is:
--- { { square, items = { IsoWorldInventoryObject... } }, { square, corpse, items = { InventoryItem... } } }
--- and the total count
function F.arrowsNear(player, radius)
    radius = radius or F.GATHER.radius
    local cell = getCell()
    local px, py, z = math.floor(player:getX()), math.floor(player:getY()), math.floor(player:getZ())
    local groups, total = {}, 0
    for dx = -radius, radius do
        for dy = -radius, radius do
            local sq = cell:getGridSquare(px + dx, py + dy, z)
            if sq then
                local wo = sq:getWorldObjects()
                local items
                for i = 0, wo:size() - 1 do
                    local w = wo:get(i)
                    if F.isGatherable(w:getItem()) then
                        items = items or {}
                        items[#items + 1] = w
                    end
                end
                if items then
                    groups[#groups + 1] = { square = sq, items = items }
                    total = total + #items
                end
                local bodies = sq:getDeadBodys()
                for i = 0, (bodies and bodies:size() or 0) - 1 do
                    local body = bodies:get(i)
                    local c = body:getContainer()
                    local list = c and c:getItems()
                    local found
                    for j = 0, (list and list:size() or 0) - 1 do
                        local it = list:get(j)
                        if F.isGatherable(it) then
                            found = found or {}
                            found[#found + 1] = it
                        end
                    end
                    if found then
                        groups[#groups + 1] = { square = sq, corpse = body, items = found }
                        total = total + #found
                    end
                end
            end
        end
    end
    return groups, total
end

--- The groups in a nearest-first order from the player (each next one nearest to the last)
function F.gatherRoute(player, groups)
    local left, out = {}, {}
    for _, g in ipairs(groups) do left[#left + 1] = g end
    local x, y = player:getX(), player:getY()
    while #left > 0 do
        local bi, bd = 1, nil
        for i, g in ipairs(left) do
            local d = (g.square:getX() + 0.5 - x) ^ 2 + (g.square:getY() + 0.5 - y) ^ 2
            if not bd or d < bd then bi, bd = i, d end
        end
        local g = table.remove(left, bi)
        out[#out + 1] = g
        x, y = g.square:getX() + 0.5, g.square:getY() + 0.5
    end
    return out
end

-- the last step: what was gathered goes into a worn quiver while there's room
FletcherStowArrowsAction = ISBaseTimedAction:derive("FletcherStowArrowsAction")

function FletcherStowArrowsAction:new(character)
    local o = ISBaseTimedAction.new(self, character)
    o.maxTime = F.GATHER.stowTime
    o.stopOnWalk, o.stopOnRun = false, false
    return o
end

function FletcherStowArrowsAction:isValid() return true end

function FletcherStowArrowsAction:perform()
    pcall(F.stowGathered, self.character)
    ISBaseTimedAction.perform(self)
end

--- Arrows in the main inventory into the worn quivers (hip first) while they take them. Returns how many.
function F.stowGathered(character)
    local inv = character:getInventory()
    local moved = 0
    for _, q in ipairs(F.wornQuivers(character)) do
        local qc = q:getInventory()
        local list = inv:getItems()
        for i = list:size() - 1, 0, -1 do
            local it = list:get(i)
            if F.isGatherable(it) and F.ARROW_DEFS[it:getFullType()] and qc:isItemAllowed(it) and qc:hasRoomFor(character, it) then
                ISTimedActionQueue.add(ISInventoryTransferAction:new(character, it, inv, qc))
                moved = moved + 1
            end
        end
    end
    return moved
end

-- On arriving at a square: its pick-ups, made now (not when the walk was queued: on a server a transfer made
-- before the walk takes the floor as it was then, and fails after it, as vanilla's own grab from a distance
-- does), queued to run straight after this
FletcherGatherHereAction = ISBaseTimedAction:derive("FletcherGatherHereAction")

function FletcherGatherHereAction:new(character, square)
    local o = ISBaseTimedAction.new(self, character)
    o.square = square
    o.maxTime = 1
    o.stopOnWalk, o.stopOnRun = false, false
    return o
end

function FletcherGatherHereAction:isValid() return self.square ~= nil end

function FletcherGatherHereAction:perform()
    local ok, err = pcall(F.queueGatherHere, self)
    if not ok then print("[Fletcher] gather: " .. tostring(err)) end
    ISBaseTimedAction.perform(self)
end

--- The weight the player can still pick up (the main inventory: arrows go there first)
function F.gatherRoom(player)
    local inv = player:getInventory()
    return inv:getEffectiveCapacity(player) - inv:getCapacityWeight()
end

--- Queue the pick-ups for one square right after `after` (an action in the queue). Returns how many.
function F.queueGatherHere(after)
    local player, sq = after.character, after.square
    local inv = player:getInventory()
    local last, n = after, 0
    -- the room left (arrows go to the main inventory first): stop picking up when it's full
    local room = F.gatherRoom(player)
    local full = false
    local function fits(item)
        local w = item:getActualWeight()
        if w > room then full = true; return false end
        room = room - w
        return true
    end
    local function add(action)
        local _, a = ISTimedActionQueue.addAfter(last, action)
        if a then last = a; n = n + 1 end
    end
    local wo = sq:getWorldObjects()
    local items = {}
    for i = 0, wo:size() - 1 do if F.isGatherable(wo:get(i):getItem()) then items[#items + 1] = wo:get(i) end end
    for _, w in ipairs(items) do
        if not fits(w:getItem()) then break end
        if isClient() then
            local item = w:getItem()
            add(ISInventoryTransferUtil.newInventoryTransferAction(player, item, item:getContainer(), inv))
        else
            add(ISGrabItemAction:new(player, w, F.GATHER.grabTime))
        end
    end
    local bodies = sq:getDeadBodys()
    for i = 0, (bodies and bodies:size() or 0) - 1 do
        local c = bodies:get(i):getContainer()
        local list = c and c:getItems()
        for j = (list and list:size() or 0) - 1, 0, -1 do
            local it = list:get(j)
            if F.isGatherable(it) and not full and fits(it) then add(ISInventoryTransferAction:new(player, it, c, inv)) end
        end
    end
    if full then
        HaloTextHelper.addBadText(player, getText("IGUI_Fletcher_GatherFull"))
        F.gatherFull = true
    end
    return n
end

--- Queue the gathering: walk to each square with arrows (nearest first), pick them up there, then stow them in
--- a worn quiver. Returns how many arrows are near (0: none, nothing queued).
function F.gatherArrows(player)
    local groups, total = F.arrowsNear(player)
    if total == 0 then return 0 end
    local seen, first = {}, true
    for _, g in ipairs(F.gatherRoute(player, groups)) do
        if not seen[g.square] then
            seen[g.square] = true
            -- (the first walk clears the queue, as vanilla's grab does; the rest keep it)
            if luautils.walkAdj(player, g.square, not first) then
                first = false
                ISTimedActionQueue.add(FletcherGatherHereAction:new(player, g.square))
            end
        end
    end
    if not first and #F.wornQuivers(player) > 0 then ISTimedActionQueue.add(FletcherStowArrowsAction:new(player)) end
    F.lastGather = { total = total, groups = #groups }
    return total
end

-- the world right-click menu (and the controller's interact menu)
function F.onGatherWorldMenu(playerNum, context)
    local player = getSpecificPlayer(playerNum)
    if not player or player:isDead() or player:getVehicle() then return end
    local _, total = F.arrowsNear(player)
    if total == 0 then return end
    context:addOption(getText("IGUI_Fletcher_GatherArrows", total), player, F.gatherArrows)
end

Events.OnFillWorldObjectContextMenu.Add(function(pn, context, ...) if F.onGatherWorldMenu then F.onGatherWorldMenu(pn, context) end end)

return F
