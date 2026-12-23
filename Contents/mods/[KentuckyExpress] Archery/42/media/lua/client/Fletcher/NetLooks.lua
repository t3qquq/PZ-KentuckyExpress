--[[
    [KentuckyExpress] Archery - the worn "look" items in multiplayer (client)

    Fletcher draws the bow in the hands, the nocked arrow, a bow light and the Back Quiver as hidden worn
    clothing items ("looks") that the client makes in its own inventory (inv:AddItem + setWornItem,
    client/Fletcher/Bow.lua). The server never has those items. Read from the 42.23 game code:
      - IsoGameCharacter.setWornItem always calls syncClothing(): a client sends its whole worn list
        (SyncClothingPacket); the server can't find the look's id, leaves it out and relays ITS list to every
        client, the sender too (processServer -> sendToClients(type, null)); SyncClothingPacket.process() on a
        client takes off every worn item the packet doesn't list. So each look came off one round trip after
        it was put on, and Fletcher's full sync (every F.BOW_SLOW_SYNC_MS) put it back: the flicker.
      - SyncVisualsPacket.parse refuses a packet whose visual count differs from the receiver's, so a look only
        one side has blocks that player's blood / dirt / hole updates for as long as it is worn.

    What this file does, multiplayer clients only (single player and the server run Fletcher's code as it was).
    Parts 1, 2 and the drawing in 5 follow "Fletcher MP Fix (42.23)" (Workshop 3857771782, LocalLooks.lua):
      1. bow / arrow / light looks of a local player are worn locally: WornItems.setItem / remove, no packet;
      2. after a server clothing sync (OnClothingUpdated) the looks it took off are put back at once, before
         the next frame is drawn;
      3. the Back Quiver's look is worn all the time, so it is a real item made and worn by the server
         (server/Fletcher/NetLooks.lua): every client gets it as ordinary synced clothing and the visual counts
         match. The client only asks ("quiverLook") while what it wears isn't what it should;
      4. a local player's bow / arrow / light looks are sent to the server when they change ("looks", and every
         F.netLooks.BEAT_MS while one is worn), which relays them to the players nearby;
      5. other players' looks from 4 are drawn here as local item visuals: the bow, the nocked arrow (its own
         type, a lit one's flame frames too) and the bow light. While such a player holds a bow their visual
         count is higher here than on the server, so their blood / dirt updates wait until the bow is put away
         (the game logs "Player has N itemVisuals but server tries to sync M ones"): known, and only then.
]]

if isServer() then return end

require "Fletcher/Core"

local F = Fletcher
local TAG = "[KE-Archery] "

F.netLooks = F.netLooks or {}
local M = F.netLooks

M.BEAT_MS = 4000            -- a worn look is sent again this often (players who come near later, lost state)
M.EXPIRE_MS = 12000         -- another player's looks are dropped this long after their last message
M.PUBLISH_MS = 100          -- how often a local player's looks are compared with what was last sent
M.REMOTE_MS = 250           -- how often other players' drawn looks are checked (still there, not expired)
M.QUIVER_ASK_MS = 1000      -- the least time between two "quiverLook" asks
M.stats = M.stats or { localWear = 0, localRemove = 0, restored = 0, sent = 0, received = 0, remoteAdded = 0, quiverAsks = 0 }

local logged = {}
local function logOnce(key, text)
    if logged[key] then return end
    logged[key] = true
    print(TAG .. text)
end

local locations = {}
local function loc(id)
    local l = locations[id]
    if not l then
        l = ItemBodyLocation.get(ResourceLocation.of(id))
        locations[id] = l
    end
    return l
end

local function isQuiverLook(fullType)
    return F.BACK_QUIVER_LOOKS ~= nil and F.BACK_QUIVER_LOOKS[fullType] == true
end

--- A look this client keeps to itself: the bow, the nocked arrow, a bow light (not the Back Quiver's: part 3)
function M.isLocalLook(item)
    if not (item and F.isLookItem) then return false end
    local ok, res = pcall(function()
        local t = item:getFullType()
        return F.isLookItem(t) and not isQuiverLook(t)
    end)
    return ok and res and true or false
end

local function isLocalPlayer(o)
    return instanceof(o, "IsoPlayer") and o:isLocalPlayer()
end

local function wornChanged(player)
    pcall(function() player:onWornItemsChanged() end)
    player:resetModelNextFrame()
end

-- 1. Local-only wearing of the bow / arrow / light looks ------------------------------------------------

local function patchClass(cls)
    local mt = cls and __classmetatables and __classmetatables[cls]
    local idx = mt and mt.__index
    if type(idx) ~= "table" then return false end
    if rawget(idx, "ke_looksWrapped") or rawget(idx, "fmpfix_wrapped") then return true end   -- (ours, or Fletcher MP Fix's)
    local origSet, origRemove = rawget(idx, "setWornItem"), rawget(idx, "removeWornItem")
    if not (origSet and origRemove) then return false end
    idx.ke_looksWrapped = true
    idx.setWornItem = function(self, location, item, ...)
        if item and location and isClient() and isLocalPlayer(self) and M.isLocalLook(item) then
            if self:getWornItem(location) ~= item then
                self:getWornItems():setItem(location, item)
                wornChanged(self)
                M.stats.localWear = M.stats.localWear + 1
            end
            return
        end
        return origSet(self, location, item, ...)
    end
    idx.removeWornItem = function(self, item, ...)
        if item and isClient() and isLocalPlayer(self) and M.isLocalLook(item) then
            if self:isEquippedClothing(item) then
                self:getWornItems():remove(item)
                wornChanged(self)
                M.stats.localRemove = M.stats.localRemove + 1
            end
            return
        end
        return origRemove(self, item, ...)
    end
    return true
end

-- 3. The Back Quiver's look: the server's item ------------------------------------------------------------

local nextQuiverAsk, quiverAsksInARow = 0, 0

local function wrapQuiverLook()
    if M.quiverWrapped then return true end
    local localSync = F.syncBackQuiverLook
    if type(localSync) ~= "function" or type(F.wantedBackQuiverLook) ~= "function" then return false end
    M.quiverWrapped = true
    F.ke_localBackQuiverLook = localSync
    F.syncBackQuiverLook = function(player, ...)
        if not isClient() then return localSync(player, ...) end
        local cur = player:getWornItem(loc("fletcher:backquiverlook"))
        local curType = cur and cur:getFullType() or nil
        local want = F.wantedBackQuiverLook(player)
        if curType == want then
            if quiverAsksInARow > 0 then
                print(TAG .. "back quiver look in line with the server: " .. tostring(want) .. " after " .. quiverAsksInARow .. " ask(s)")
            end
            quiverAsksInARow = 0
            return false
        end
        local now = getTimestampMs()
        if now >= nextQuiverAsk then
            nextQuiverAsk = now + M.QUIVER_ASK_MS
            quiverAsksInARow = quiverAsksInARow + 1
            M.stats.quiverAsks = M.stats.quiverAsks + 1
            sendClientCommand(player, "Fletcher", "quiverLook", { n = quiverAsksInARow })
            if quiverAsksInARow == 1 then
                print(TAG .. "back quiver look asked of the server: worn " .. tostring(curType) .. ", wanted " .. tostring(want))
            elseif quiverAsksInARow == 6 then
                print(TAG .. "back quiver look still not set after 6 asks: worn " .. tostring(curType) .. ", wanted " .. tostring(want)
                    .. " (is server/Fletcher/NetLooks.lua loaded on the server?)")
            end
        end
        return false
    end
    return true
end

function M.install()
    local okP, patched = pcall(function() return patchClass(IsoPlayer.class) end)
    local okQ, quiver = pcall(wrapQuiverLook)
    M.installed = okP and patched and okQ and quiver or false
    if M.installed then
        logOnce("installed", "multiplayer looks: bow / arrow / light looks stay on this client, the back quiver's is the server's")
    end
    return M.installed
end

-- 2. Put a local player's looks back after the server's clothing sync ------------------------------------

function M.restoreLocal(player)
    local inv = player:getInventory()
    local items = inv and inv:getItems()
    local n = 0
    for i = (items and items:size() or 0) - 1, 0, -1 do
        local it = items:get(i)
        if M.isLocalLook(it) and not player:isEquippedClothing(it) then
            local l = it:getBodyLocation()
            if l and player:getWornItem(l) == nil then
                player:getWornItems():setItem(l, it)
                n = n + 1
            end
        end
    end
    if n > 0 then
        wornChanged(player)
        M.stats.restored = M.stats.restored + n
        logOnce("restored", "looks put back after a server clothing sync (first time: " .. n .. " item(s); counted in Fletcher.netLooks.stats)")
    end
    -- (Fletcher's next quick sync asks the game again instead of trusting what it last wore)
    local m = F.wornMemo and F.wornMemo[player]
    if m then m.bowKnown, m.arrowKnown, m.lightKnown = nil, nil, nil end
    return n > 0
end

-- 4. A local player's looks, sent when they change --------------------------------------------------------

local SLOTS = { { key = "b", id = "fletcher:bow" }, { key = "a", id = "fletcher:arrow" }, { key = "l", id = "fletcher:bowlight" } }
local published = {}        -- player number -> { b, a, l, at }
local nextPublish = 0

local function wornType(player, id)
    local it = player:getWornItem(loc(id))
    return it and it:getFullType() or ""
end

function M.publishTick(now)
    if now < nextPublish then return end
    nextPublish = now + M.PUBLISH_MS
    for i = 0, getNumActivePlayers() - 1 do
        local p = getSpecificPlayer(i)
        if p and p:isLocalPlayer() and not p:isDead() then
            local last = published[i]
            if not last then last = { b = "", a = "", l = "", at = 0 }; published[i] = last end
            local b, a, l = wornType(p, SLOTS[1].id), wornType(p, SLOTS[2].id), wornType(p, SLOTS[3].id)
            local changed = b ~= last.b or a ~= last.a or l ~= last.l
            local any = b ~= "" or a ~= "" or l ~= ""
            if changed or (any and now - last.at >= M.BEAT_MS) then
                last.b, last.a, last.l, last.at = b, a, l, now
                sendClientCommand(p, "Fletcher", "looks", { b = b, a = a, l = l })
                M.stats.sent = M.stats.sent + 1
                logOnce("sent", "looks sent to the server (first time: bow " .. b .. ", arrow " .. a .. ", light " .. l .. ")")
            end
        end
    end
end

-- 5. Other players' looks, drawn by this client -------------------------------------------------------------

M.remoteState = M.remoteState or {}     -- online id -> { b, a, l, at }
M.remote = M.remote or {}               -- player -> { key -> { type, item, visual } }

local function newVisual(fullType)
    local ok, item = pcall(instanceItem, fullType)
    if not (ok and item) then return nil, nil end
    return item:getVisual(), item
end

local function hasVisual(visuals, vis)
    for i = 0, visuals:size() - 1 do
        if visuals:get(i) == vis then return true end
    end
    return false
end

local function wantedRemote(p, now)
    local st = M.remoteState[p:getOnlineID()]
    if not st then return nil end
    if now - st.at > M.EXPIRE_MS then
        M.remoteState[p:getOnlineID()] = nil
        return nil
    end
    return st
end

--- Bring one other player's drawn looks in line with what they last sent (none once that is too old)
function M.syncRemote(p, now)
    local want = wantedRemote(p, now)
    local drawn = M.remote[p]
    if not (want or drawn) then return false end
    local visuals = p:getItemVisuals()
    if not visuals then return false end
    if not drawn then drawn = {}; M.remote[p] = drawn end
    local changed, left = false, false
    for _, slot in ipairs(SLOTS) do
        local key = slot.key
        local t = want and want[key] or ""
        if t == "" or not F.isLookItem(t) or isQuiverLook(t) then t = nil end
        local cur = drawn[key]
        if cur and cur.type ~= t then
            if hasVisual(visuals, cur.visual) then visuals:remove(cur.visual); changed = true end
            drawn[key] = nil
            cur = nil
        end
        if t and not cur then
            local vis, item = newVisual(t)
            if vis then
                cur = { type = t, item = item, visual = vis }
                drawn[key] = cur
                visuals:add(vis)
                changed = true
                M.stats.remoteAdded = M.stats.remoteAdded + 1
                logOnce("remoteDrawn", "another player's look drawn (first time: " .. t .. " on online id " .. tostring(p:getOnlineID()) .. ")")
            else
                logOnce("noVisual " .. t, "no visual for look " .. t .. ": not drawn on other players")
            end
        elseif cur and not hasVisual(visuals, cur.visual) then
            visuals:add(cur.visual)             -- (a server clothing sync rebuilt their list without it)
            changed = true
        end
        if drawn[key] then left = true end
    end
    if changed then p:resetModelNextFrame() end
    if not left then M.remote[p] = nil end
    return changed
end

local nextRemote, nextPrune = 0, 0
function M.remoteTick(now)
    if now < nextRemote then return end
    nextRemote = now + M.REMOTE_MS
    local list = getOnlinePlayers()
    local online = now >= nextPrune and {} or nil
    for i = 0, (list and list:size() or 0) - 1 do
        local p = list:get(i)
        if p then
            if online then online[p] = true; online[p:getOnlineID()] = true end
            if not p:isLocalPlayer() and (M.remoteState[p:getOnlineID()] or M.remote[p]) then
                local ok, err = pcall(M.syncRemote, p, now)
                if not ok then logOnce("remoteErr", "drawing another player's looks failed: " .. tostring(err)) end
            end
        end
    end
    if online then
        nextPrune = now + 10000
        for p in pairs(M.remote) do if not online[p] then M.remote[p] = nil end end
        for id in pairs(M.remoteState) do if not online[id] then M.remoteState[id] = nil end end
    end
end

--- The server's relay of another player's looks: { id, b, a, l }
function M.onLooks(args)
    local id = args and tonumber(args.id)
    if not id then return end
    local p = getPlayerByOnlineID(id)
    if p and p:isLocalPlayer() then return end
    local now = getTimestampMs()
    M.remoteState[id] = { b = tostring(args.b or ""), a = tostring(args.a or ""), l = tostring(args.l or ""), at = now }
    M.stats.received = M.stats.received + 1
    if p then
        local ok, err = pcall(M.syncRemote, p, now)
        if not ok then logOnce("remoteErr", "drawing another player's looks failed: " .. tostring(err)) end
    end
end

-- Events ---------------------------------------------------------------------------------------------------

function M.onClothingUpdated(character)
    if not (isClient() and character and instanceof(character, "IsoPlayer")) then return end
    if character:isLocalPlayer() then
        local ok, err = pcall(M.restoreLocal, character)
        if not ok then logOnce("restoreErr", "putting the looks back failed: " .. tostring(err)) end
    elseif M.remote[character] then
        local ok, err = pcall(M.syncRemote, character, getTimestampMs())
        if not ok then logOnce("remoteErr", "drawing another player's looks failed: " .. tostring(err)) end
    end
end

function M.onTick()
    if not isClient() then return end
    local now = getTimestampMs()
    local ok, err = pcall(M.publishTick, now)
    if not ok then logOnce("publishErr", "sending the looks failed: " .. tostring(err)) end
    M.remoteTick(now)
end

function M.onServerCommand(module, command, args)
    if module == "Fletcher" and command == "looks" then M.onLooks(args) end
end

if not M.install() then
    Events.OnGameStart.Add(function()
        if not M.install() then
            print(TAG .. "multiplayer looks NOT installed (IsoPlayer's worn-item methods or Fletcher's back quiver sync not found):"
                .. " looks will flicker in multiplayer")
        end
    end)
end
if not M.eventsAdded then
    M.eventsAdded = true
    Events.OnClothingUpdated.Add(function(c) M.onClothingUpdated(c) end)
    Events.OnTick.Add(function() M.onTick() end)
    Events.OnServerCommand.Add(function(...) M.onServerCommand(...) end)
end
