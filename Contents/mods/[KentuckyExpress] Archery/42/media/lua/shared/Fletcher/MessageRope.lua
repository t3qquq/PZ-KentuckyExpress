--[[
    Fletcher: Message Arrows and Rope Arrows.

    Message Arrow: a blunt arrow with a written note tied round the shaft (FL_MakeMessageArrow: an arrow, a note you
    wrote, twine; F.OnCreate.messageArrow copies the note's title and pages onto the arrow, md.fl_msg). Nocked, the
    note goes with it (the bow's md.fl_nockedMsg, set where the reload hook loads the arrow: Reload.lua). Wherever
    the shot ends (a wall, the ground, a roof, a zombie) the note is left there for whoever finds it: a Base.Note
    with the same pages. The arrow itself lands as any arrow does. OnFletcherShot's info.message is true for it.

    Rope Arrow: a grapple head on a stout shaft, trailing a rope (FL_MakeRopeArrow). Shot into an upper floor's window, or
    high against the wall within 2 tiles of one (F.ROPE.reach), it hangs a sheet rope from that window down to the ground: the game's own
    (IsoWindow / IsoWindowFrame addSheetRope: climb it, take it down, as any sheet rope). The game takes the rope
    pieces and a nail from the shooter as it hangs one: the arrow gives them the pieces it needs (and a nail) just
    before and takes back any left. The arrow is spent in the rope. No window there: it lands as any arrow does.
    OnFletcherShot's info.rope is true when one was hung.
]]
require "Fletcher/Core"
local F = Fletcher

F.MESSAGE_ARROW, F.ROPE_ARROW = "Fletcher.MessageArrow", "Fletcher.RopeArrow"
F.MESSAGE = { maxPages = 10, maxChars = 1500, note = "Base.Note" }
F.ROPE = { piece = "Base.SheetRope", maxFloors = 2, reach = 2, high = 0.7 }

-- ------------------------------------------------------------------------------------------- the message
--- A written note's title and pages: { title, pages = { ... } } (nil if nothing's written)
function F.noteText(note)
    if not (note and note.seePage) then return nil end
    local pages, chars = {}, 0
    for i = 1, F.MESSAGE.maxPages do
        local ok, t = pcall(function() return note:seePage(i) end)
        if not ok or t == nil then break end
        t = tostring(t)
        chars = chars + #t
        if chars > F.MESSAGE.maxChars then break end
        pages[#pages + 1] = t
    end
    while #pages > 0 and pages[#pages]:match("^%s*$") do table.remove(pages) end
    if #pages == 0 then return nil end
    local title = note.isCustomName and note:isCustomName() and note:getName() or nil
    return { title = title, pages = pages }
end

local function list(jl)
    local out = {}
    for i = 0, (jl and jl:size() or 0) - 1 do out[#out + 1] = jl:get(i) end
    return out
end

F.OnCreate = F.OnCreate or {}
--- FL_MakeMessageArrow: the note that went in rides on the arrow
function F.OnCreate.messageArrow(data, character)
    if F.hookImpl and F.hookImpl.OnCreate.fletchArrow then pcall(F.hookImpl.OnCreate.fletchArrow, data, character) end   -- (its fletching)
    local msg
    for _, it in ipairs(list(data:getAllConsumedItems())) do
        msg = msg or F.noteText(it)
    end
    for _, it in ipairs(list(data:getAllCreatedItems())) do
        if msg then
            it:getModData().fl_msg = msg
            if msg.title then it:setName(getText("IGUI_Fletcher_MessageArrowNamed", msg.title)); it:setCustomName(true) end
            if isServer() and syncItemModData then pcall(syncItemModData, character, it) end
        end
    end
end

--- (the reload hook, Reload.lua) a message arrow going on the string: its note goes with the bow
function F.nockMessage(gun, arrowItem)
    if not (gun and arrowItem) then return end
    local md = gun:getModData()
    if arrowItem:getFullType() == F.MESSAGE_ARROW and arrowItem:hasModData() then
        md.fl_nockedMsg = arrowItem:getModData().fl_msg
    else
        md.fl_nockedMsg = nil
    end
end

--- Where a shot ended, as a square (the target's, where it was dropped, or where it landed)
local function endSquare(shot)
    local cell = getCell()
    if shot.target and shot.target.getCurrentSquare then return shot.target:getCurrentSquare() end
    local d = shot.dropAt
    if d then return cell:getGridSquare(math.floor(d.x), math.floor(d.y), math.floor(d.z or 0)) end
    if F.landingSquare then return F.landingSquare(shot) end
    return shot.x and cell:getGridSquare(math.floor(shot.x), math.floor(shot.y), math.floor(shot.z or 0)) or nil
end

--- The note a message arrow carried, left where the shot ended. Returns the note
function F.deliverMessage(shot)
    local bow = shot.bow
    local md = bow and bow.getModData and bow:getModData()
    local msg = md and md.fl_nockedMsg
    if md then md.fl_nockedMsg = nil end
    local sq = endSquare(shot)
    if not sq then return nil end
    local note = instanceItem(F.MESSAGE.note)
    if not note then return nil end
    local pages = msg and msg.pages
    for i = 1, (pages and #pages or 0) do pcall(note.addPage, note, i, pages[i]) end
    if msg and msg.title then note:setName(msg.title); note:setCustomName(true) end
    note:getModData().fl_message = true
    sq:AddWorldInventoryItem(note, ZombRandFloat(0.3, 0.7), ZombRandFloat(0.3, 0.7), 0)
    shot.message = true
    return note
end

-- ------------------------------------------------------------------------------------------- the rope
local function windowsAt(sq)
    local out = {}
    local objs = sq and sq:getObjects()
    for i = 0, (objs and objs:size() or 0) - 1 do
        local o = objs:get(i)
        if instanceof(o, "IsoWindow") then
            if o:canAddSheetRope() then out[#out + 1] = o end
        elseif instanceof(o, "IsoWindowFrame") or (IsoWindowFrame and IsoWindowFrame.isWindowFrame and IsoWindowFrame.isWindowFrame(o)) then
            local ok, can = pcall(function() return IsoWindowFrame.canAddSheetRope(o) end)
            if ok and can then out[#out + 1] = o end
        end
    end
    return out
end

--- The upper-floor window nearest where a rope arrow stopped (x, y, at level), within F.ROPE.reach tiles: the
--- object, or nil. A window on the ground floor needs no rope.
function F.ropeWindowNear(x, y, level)
    local cell, best, bestD = getCell(), nil, nil
    local r = F.ROPE.reach
    for _, z in ipairs({ level, level + 1, level - 1 }) do
        if z >= 1 then
            for dx = -r, r do for dy = -r, r do
                local sq = cell:getGridSquare(math.floor(x) + dx, math.floor(y) + dy, z)
                for _, w in ipairs(windowsAt(sq)) do
                    local d = dx * dx + dy * dy + math.abs(z - level) * 4 + (instanceof(w, "IsoWindow") and 0 or 0.5)   -- (the window over its frame)
                    if not bestD or d < bestD then best, bestD = w, d end
                end
            end end
        end
        if best then return best end
    end
    return nil
end

local function countFor(w)
    if instanceof(w, "IsoWindow") then return w:countAddSheetRope() end
    local ok, n = pcall(function() return IsoWindowFrame.countAddSheetRope(w) end)
    return ok and n or 0
end

--- Hang a sheet rope from window w, as the shooter: the game takes the pieces and a nail from them, so they're
--- given just enough first; any left are taken back. True if a rope hangs there now.
function F.hangRope(shooter, w)
    if not (shooter and w and shooter.getInventory) then return false end
    local n = countFor(w)
    if n < 1 or n > F.ROPE.maxFloors then return false end
    local inv = shooter:getInventory()
    local given = {}
    for _ = 1, n do given[#given + 1] = inv:AddItem(F.ROPE.piece) end
    given[#given + 1] = inv:AddItem("Base.Nails")
    local ok, hung = pcall(function()
        if instanceof(w, "IsoWindow") then return w:addSheetRope(shooter, F.ROPE.piece) end
        return IsoWindowFrame.addSheetRope(w, shooter, F.ROPE.piece)
    end)
    for _, it in ipairs(given) do
        if it and it:getContainer() == inv then inv:Remove(it) end
    end
    return ok and hung == true
end

--- (Shots.lua) A message arrow's note, a rope arrow's rope, where the shot ended. Returns a result to end the
--- arrow's resolve with (the rope arrow is spent in its rope), or nil to carry on as any arrow
function F.arrowPayload(shot, arrow)
    if arrow == F.MESSAGE_ARROW then
        F.deliverMessage(shot)
        return nil
    end
    if arrow == F.ROPE_ARROW and shot.shooter then
        local d = shot.dropAt or {}
        local x, y = d.x or shot.x, d.y or shot.y
        local fM0 = (F.PROJ and F.PROJ.floorM) or 3
        local h = shot.hitH or ((d.h or 0) * fM0)                     -- (metres over its floor; dropAt.h is in floors)
        -- (its level: struck high on a ground-floor wall, under the floor above, counts as the floor above: the
        -- grapple catches the nearest upstairs sill within F.ROPE.reach tiles)
        local fM = (F.PROJ and F.PROJ.floorM) or 3
        local level = math.floor(d.z or shot.z or 0) + math.floor(math.max(0, h) / fM)
        if level < 1 and h >= F.ROPE.high * fM then level = 1 end
        local w = x and level >= 1 and F.ropeWindowNear(x, y, level)
        if w and F.hangRope(shot.shooter, w) then
            shot.rope = true
            return "hung a rope"
        end
    end
    return nil
end

-- stable wrappers (the crafting engine keeps the function it looked up: Seasoning.lua's pattern)
F.hookImpl = F.hookImpl or { OnCreate = {} }
F.hookWrapper = F.hookWrapper or { OnCreate = {} }
for _, name in ipairs({ "messageArrow" }) do
    local fn = F.OnCreate[name]
    if fn ~= F.hookWrapper.OnCreate[name] then F.hookImpl.OnCreate[name] = fn end
    if not F.hookWrapper.OnCreate[name] then
        F.hookWrapper.OnCreate[name] = function(...) return F.hookImpl.OnCreate[name](...) end
    end
    F.OnCreate[name] = F.hookWrapper.OnCreate[name]
end

return F
