--[[
    Fletcher: an arrow's fletching look (icon, ground model: F.refreshArrowLook, shared/Fletcher/
    Fletching.lua) isn't kept by a save. It is put back on the arrows of every container an inventory
    window shows (bags too), and on the arrows lying on a square when it loads (F.onSquareLoaded, which
    also sweeps flight pieces caught in a save). Only arrows that carry a fletching (md.fl_fletch) are touched.
]]

require "Fletcher/Core"
require "Fletcher/Fletching"
local F = Fletcher

-- (an item is an arrow by its type: only then is its mod data read, so other items don't get one made)
local function refreshContainer(container, depth, seen)
    if not container or depth > 3 or seen[container] then return end
    seen[container] = true
    local items = container:getItems()
    for i = 0, items:size() - 1 do
        local item = items:get(i)
        if F.ARROW_DEFS[item:getFullType()] then
            if F.fletchOf(item) then F.refreshArrowLook(item) end
        elseif F.BOW_DEFS[item:getFullType()] then
            if F.refreshMakerTooltip then F.refreshMakerTooltip(item) end   -- (its maker's mark: MakerMark.lua)
        elseif F.WOOD_NAMED and F.WOOD_NAMED[item:getFullType()] then
            if F.refreshWoodTooltip then F.refreshWoodTooltip(item) end     -- (its wood's effect: Woods.lua)
        elseif instanceof(item, "InventoryContainer") then
            refreshContainer(item:getInventory(), depth + 1, seen)
        end
    end
end

--- The inventory window's refresh: the game fires it four times per refresh (begin, beforeFloor,
--- buttonsAdded, end); the containers are all listed by the end, so once then. Each container once
--- (a bag has its own button and is inside the inventory too).
function F.onRefreshFletchLooks(page, reason)
    if reason and reason ~= "end" then return end
    -- ViewPoint's display-only flight items: off the floor list (Viewpoint.lua)
    if F.viewpointPoolHide and (F.vpPool or F.vpPoolNext) and page then pcall(F.viewpointPoolHide, page) end
    if not (page and page.backpacks) then return end
    local seen = {}
    for _, button in ipairs(page.backpacks) do refreshContainer(button.inventory, 0, seen) end
end

function F.onSquareFletchLooks(sq)
    local w = sq and sq:getWorldObjects()
    for i = 0, (w and w:size() or 0) - 1 do
        local item = w:get(i):getItem()
        if item and F.ARROW_DEFS[item:getFullType()] and F.fletchOf(item) then F.refreshArrowLook(item) end
    end
end

--- Every square that loads (thousands while walking into a new area): one handler for all of Fletcher.
--- Nothing lying on it (nearly always): one check and out. Otherwise, in one pass, a streak / trail
--- piece caught in a save mid-flight goes (Flight.lua F.TRAIL_TYPES), and a fletched arrow gets its
--- look back.
function F.onSquareLoaded(sq)
    local w = sq:getWorldObjects()
    local n = w:size()
    if n == 0 then return end
    local trails = F.TRAIL_TYPES or {}
    for i = n - 1, 0, -1 do
        local wo = w:get(i)
        local item = wo:getItem()
        if item then
            local t = item:getFullType()
            if trails[t] then sq:removeWorldObject(wo)
            elseif F.ARROW_DEFS[t] and F.fletchOf(item) then F.refreshArrowLook(item) end
        end
    end
end

Events.OnRefreshInventoryWindowContainers.Add(function(page, reason) F.onRefreshFletchLooks(page, reason) end)
Events.LoadGridsquare.Add(function(sq) F.onSquareLoaded(sq) end)
