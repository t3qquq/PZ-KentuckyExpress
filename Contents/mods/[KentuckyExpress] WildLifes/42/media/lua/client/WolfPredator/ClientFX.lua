WolfPredatorFX = WolfPredatorFX or {}
WolfPredatorFX.attackClears = WolfPredatorFX.attackClears or {}
WolfPredatorFX.moveState = WolfPredatorFX.moveState or {}
WolfPredatorFX.nextSmoothingMs = WolfPredatorFX.nextSmoothingMs or 0
WolfPredatorFX.nextDiagnosticMs = WolfPredatorFX.nextDiagnosticMs or 0

require "WolfPredator/Config"

function WolfPredatorFX.debugEnabled()
    return SandboxVars and SandboxVars.WolfPredator and SandboxVars.WolfPredator.DebugLogs == true
end

function WolfPredatorFX.debugLog(msg)
    if WolfPredatorFX.debugEnabled() then print("[WolfPredator] " .. tostring(msg)) end
end

-- SP has neither a client nor a server network role. UI actions still run in
-- the local simulation and must call shared authority directly rather than
-- sending a command to a server that does not exist.
function WolfPredatorFX.isPureSP()
    local client = isClient and isClient() == true
    local server = isServer and isServer() == true
    return not client and not server
end

function WolfPredatorFX.isMPClient()
    return isClient and isClient() == true
end

-- onlineID is a network identity only. B42.20.3 leaves every SP IsoAnimal at
-- onlineID=1, so local tables must use the object itself outside an MP client.
function WolfPredatorFX.runtimeKey(animal)
    if not animal then return nil end
    if WolfPredatorFX.isMPClient() then
        local id = nil
        pcall(function() id = animal:getOnlineID() end)
        if id ~= nil then return "net:" .. tostring(id) end
    end
    return animal
end

-- Vanilla's normal inventory-to-floor transaction rejects heavy CorpseAnimal
-- instances before it can rebuild the IsoDeadBody. Use its dedicated animal
-- corpse action instead; it calls square:tryAddCorpseToWorld() and preserves
-- the serialized corpse data, model, butchering parts and custom weight.
require "TimedActions/Animals/ISDropAnimalCorpseAndThen"

function WolfPredatorFX.nowMs()
    if getTimestampMs then return getTimestampMs() end
    if getTimestamp then return getTimestamp() * 1000 end
    return 0
end

function WolfPredatorFX.isWolf(animal)
    if not animal then return false end
    -- Avoid probing arbitrary Java moving objects. In Kahlua, pcall still prints
    -- Java "Object tried to call nil" when a method is absent, so filter first.
    if instanceof and not instanceof(animal, "IsoAnimal") then return false end
    local t = animal:getAnimalType()
    return t == "malewolf" or t == "femalewolf" or t == "wolfpup"
end

function WolfPredatorFX.isWolfCorpse(item)
    if not item or item:getType() ~= "CorpseAnimal" then return false end
    local animalType = nil
    local data = item:getModData()
    if data then animalType = data["AnimalType"] end
    if not animalType then
        local body = nil
        pcall(function() body = item:getDeadBodyObject() end)
        if body then pcall(function() animalType = body:getAnimalType() end) end
    end
    return animalType == "malewolf" or animalType == "femalewolf" or animalType == "wolfpup"
end

function WolfPredatorFX.dropWolfCorpse(item, player)
    if not item or not player or not player:getInventory():contains(item) then return end
    ISTimedActionQueue.add(ISDropAnimalCorpseAndThen:new(player, item, nil))
end

function WolfPredatorFX.onFillInventoryContextMenu(playerNum, context, items)
    local player = getSpecificPlayer(playerNum)
    if not player or not items then return end

    -- Do not remove vanilla Drop from a mixed selection: that could hide Drop for
    -- unrelated items. A CorpseAnimal cannot stack, so a single selected Wolf is
    -- the only unambiguous case where the dedicated placement path must replace it.
    local selected, selectedCount = nil, 0
    for _, entry in ipairs(items) do
        local item = entry
        if not instanceof(entry, "InventoryItem") then
            item = entry.items and entry.items[1] or nil
        end
        if item then
            selectedCount = selectedCount + 1
            selected = item
        end
    end

    if selectedCount == 1 and WolfPredatorFX.isWolfCorpse(selected) then
        -- Generic Drop uses the normal floor transaction, which cannot rebuild a
        -- serialized heavy animal corpse reliably. Keep only the animal-specific
        -- action that calls tryAddCorpseToWorld(). This does not affect sheep,
        -- ram or any other vanilla corpse.
        context:removeOptionByName(getText("ContextMenu_Drop"))
        context:addOption(getText("IGUI_WolfPredator_PlaceCorpse"), selected,
            WolfPredatorFX.dropWolfCorpse, player)
    end
end

-- Admin tool: right-click world -> "Eliminar lobos cercanos" clears every wolf
-- within a radius of the clicked tile. Client only decides whether to SHOW the
-- option (cosmetic gate); the server re-validates access level before acting.
function WolfPredatorFX.isPlayerAdminOrMod(player)
    -- Pure SP owns its local world; there is no network access level to query.
    if WolfPredatorFX.isPureSP() then return true end
    if not player then return false end
    local access = nil
    pcall(function() access = player:getAccessLevel() end)
    access = string.lower(tostring(access or ""))
    return access == "admin" or access == "moderator"
end

function WolfPredatorFX.requestClearWolves(worldobjects, player)
    if not player then return end
    local x, y, z = player:getX(), player:getY(), player:getZ()
    pcall(function()
        if worldobjects and worldobjects[1] then
            local sq = worldobjects[1]:getSquare()
            if sq then x, y, z = sq:getX(), sq:getY(), sq:getZ() end
        end
    end)
    local args = { x = x, y = y, z = z, radius = 100 }
    if WolfPredatorFX.isPureSP() then
        if WolfPredatorSpawn and WolfPredatorSpawn.clearWolvesNear then
            WolfPredatorSpawn.clearWolvesNear(x, y, z, args.radius, "singleplayer")
        end
    elseif sendClientCommand then
        sendClientCommand(player, "WolfPredator", "AdminClearWolves", args)
    end
end

function WolfPredatorFX.requestClearAllLoadedWolves(worldobjects, player)
    if not player then return end
    if WolfPredatorFX.isPureSP() then
        if WolfPredatorSpawn and WolfPredatorSpawn.clearAllLoadedWolves then
            WolfPredatorSpawn.clearAllLoadedWolves("singleplayer")
        end
    elseif sendClientCommand then
        sendClientCommand(player, "WolfPredator", "AdminClearAllLoadedWolves", {})
    end
end

function WolfPredatorFX.onFillWorldContextMenu(playerNum, context, worldobjects)
    local player = getSpecificPlayer(playerNum)
    if not WolfPredatorFX.isPlayerAdminOrMod(player) then return end
    context:addOption(getText("IGUI_WolfPredator_AdminClearNearby"), worldobjects,
        WolfPredatorFX.requestClearWolves, player)
    context:addOption(getText("IGUI_WolfPredator_AdminClearAllLoaded"), worldobjects,
        WolfPredatorFX.requestClearAllLoadedWolves, player)
end

function WolfPredatorFX.getAnimalById(id)
    id = tonumber(id)
    if not id then return nil end
    if getAnimal then
        local a = getAnimal(id)
        if a and WolfPredatorFX.isWolf(a) then return a end
    end
    local cell = getCell()
    if not cell then return nil end
    local list = nil
    pcall(function() list = cell:getAnimals() end)
    if not list then return nil end
    for i = 0, list:size() - 1 do
        local a = list:get(i)
        local oid = nil
        pcall(function() oid = a:getOnlineID() end)
        if oid == id and WolfPredatorFX.isWolf(a) then return a end
    end
    return nil
end

function WolfPredatorFX.getVisibleWolves()
    local wolves = {}
    local seen = {}
    local cell = getCell()
    if not cell then return wolves end

    local function add(a)
        if not a or not WolfPredatorFX.isWolf(a) then return end
        local key = WolfPredatorFX.runtimeKey(a)
        if seen[key] then return end
        local dead = false
        local exists = true
        pcall(function() dead = a:isDead() end)
        -- B42 animal/client proxies do not expose every Java method on every tick.
        -- Missing isExistInTheWorld() was spamming Object tried to call nil from OnTick.
        pcall(function() exists = a:isExistInTheWorld() end)
        if not dead and exists then
            seen[key] = true
            wolves[#wolves + 1] = a
        end
    end

    -- Only use the animal registry here. Do NOT scan square:getMovingObjects():
    -- that list includes players/zombies/non-animal objects, and calling getAnimalType()
    -- on them creates thousands of Kahlua "Object tried to call nil" errors even inside pcall.
    local list = nil
    pcall(function() list = cell:getAnimals() end)
    if list then
        for i = 0, list:size() - 1 do add(list:get(i)) end
    end
    return wolves
end

WolfPredatorFX.REMOTE_SOUND_DISTANCE = {
    WolfPredator_Growl = 22.0,
    WolfPredator_Call = 38.0,
    WolfPredator_Pain = 32.0,
    WolfPredator_Death = 32.0,
    ZombieBite = 22.0,
}

function WolfPredatorFX.shouldPlayRemoteSound(args)
    -- Reject by authoritative source coordinates before looking up an animal
    -- proxy. This keeps out-of-range/stale commands off the registry hot path.
    local x, y, z = tonumber(args and args.x), tonumber(args and args.y), tonumber(args and args.z)
    if x == nil or y == nil then return false, nil, "no-source-position" end
    local distance = nil
    local players = IsoPlayer and IsoPlayer.getPlayers and IsoPlayer.getPlayers() or nil
    if players then
        for i = 0, players:size() - 1 do
            local player = players:get(i)
            local px, py, pz = player:getX(), player:getY(), player:getZ()
            local dx, dy, dz = x - px, y - py, (z or pz or 0) - (pz or 0)
            local candidate = math.sqrt(dx * dx + dy * dy + dz * dz)
            if not distance or candidate < distance then distance = candidate end
        end
    end
    if distance == nil then return false, nil, "no-player" end
    local maxDistance = WolfPredatorFX.REMOTE_SOUND_DISTANCE[args and args.sound] or 32.0
    if distance > maxDistance then return false, distance, "out-of-range" end
    return true, distance, "audible"
end

function WolfPredatorFX.playLocalSound(animal, args, distance)
    local sound = args and args.sound
    if not animal or not sound then return end
    WolfPredatorFX.debugLog("SOUND_PLAY id=" .. tostring(args and args.id) .. " sound=" .. tostring(sound) .. " reason=" .. tostring(args and args.reason) .. " distance=" .. string.format("%.1f", distance or 0))
    pcall(function()
        local em = animal:getEmitter()
        if em then
            local ok = pcall(function() em:playSoundImpl(sound, nil) end)
            if not ok then pcall(function() em:playSound(sound) end) end
        else
            pcall(function() animal:playSound(sound) end)
        end
    end)
end

function WolfPredatorFX.setWolfAnimBase(animal, moving, running, attacking)
    if not animal then return end
    local pursuitSpeed = 1.35
    if WolfPredatorConfig and WolfPredatorConfig.number then
        pursuitSpeed = WolfPredatorConfig.number("PursuitSpeed", pursuitSpeed)
    end
    pursuitSpeed = math.max(0.50, math.min(2.60, pursuitSpeed))
    pcall(function()
        animal:setVariable("currentAnimalWolf", true)
        animal:setVariable("bMoving", moving and true or false)
        animal:setVariable("animalRunning", running and true or false)
        -- Must match the server root-motion scalar, otherwise remote wolves
        -- visually run ahead of (or behind) their authoritative position.
        animal:setVariable("animalSpeed", running and pursuitSpeed or 1.0)
        if attacking ~= nil then animal:setVariable("attack", attacking and true or false) end
    end)
end

function WolfPredatorFX.setAttack(animal, on)
    if not animal then return end
    if on then
        WolfPredatorFX.setWolfAnimBase(animal, false, false, true)
    else
        -- Clearing attack must not overwrite replicated locomotion flags after
        -- the authority already transitioned back to chase/patrol.
        pcall(function() animal:setVariable("attack", false) end)
    end
    local key = WolfPredatorFX.runtimeKey(animal)
    if on then
        if key then
            WolfPredatorFX.attackClears[key] = {
                animal = animal,
                deadlineMs = WolfPredatorFX.nowMs() + 1200,
            }
        end
    elseif key then
        WolfPredatorFX.attackClears[key] = nil
    end
end

function WolfPredatorFX.applyLocalHurt(args)
    -- The server already mutated BodyDamage and synchronizes it. This command is
    -- cosmetic only: a client must never create, clear, or acknowledge health
    -- state for a wolf bite.
    local player = getPlayer and getPlayer() or nil
    if not player or player:isDead() then return end
    WolfPredatorFX.debugLog("CLIENT_HURT_FX wolfId=" .. tostring(args and args.wolfId) .. " serverDamage=" .. tostring(args and args.damage))
    return

end

function WolfPredatorFX.onServerCommand(module, command, args)
    if module ~= "WolfPredator" or not args then return end
    if command == "hurt" then
        WolfPredatorFX.applyLocalHurt(args)
        return
    end
    if command == "sound" then
        local allowed, distance, state = WolfPredatorFX.shouldPlayRemoteSound(args)
        if not allowed then
            WolfPredatorFX.debugLog("SOUND_SKIP id=" .. tostring(args.id)
                .. " sound=" .. tostring(args.sound) .. " reason=" .. tostring(args.reason)
                .. " state=" .. tostring(state) .. " distance=" .. tostring(distance))
            return
        end
        local animal = WolfPredatorFX.getAnimalById(args.id)
        if not animal then return end
        WolfPredatorFX.playLocalSound(animal, args, distance)
    elseif command == "anim" then
        local animal = WolfPredatorFX.getAnimalById(args.id)
        if not animal then return end
        WolfPredatorFX.setAttack(animal, args.on == true)
    end
end

function WolfPredatorFX.updateWolfAnimFlags()
    if not WolfPredatorFX.isMPClient() then return end
    local ok, wolves = pcall(function() return WolfPredatorFX.getVisibleWolves() end)
    if not ok or not wolves then return end
    local now = WolfPredatorFX.nowMs()
    local seen = {}
    for i = 1, #wolves do
        local w = wolves[i]
        local key = WolfPredatorFX.runtimeKey(w)
        if key then
            seen[key] = true
            local x, y = nil, nil
            local posOk = pcall(function() x, y = w:getX(), w:getY() end)
            if posOk and x and y then
                local rec = WolfPredatorFX.moveState[key]
                local moving = false
                local lastMovingUntil = rec and rec.movingUntil or 0
                if rec then
                    -- Remote animal positions arrive in small bursts. If we turn
                    -- animalRunning off on every sub-threshold sample, Rac_Run
                    -- constantly blends out and the legs look rigid/hoppy. Keep a
                    -- short locomotion hold so the walk/run cycle can complete.
                    if (math.abs(x - rec.x) + math.abs(y - rec.y)) > 0.01 then
                        moving = true
                        lastMovingUntil = now + 450
                    elseif now < lastMovingUntil then
                        moving = true
                    end
                end
                local dx = rec and (x - rec.x) or 0
                local dy = rec and (y - rec.y) or 0
                local sampleMs = rec and (now - (rec.t or now)) or 0
                WolfPredatorFX.moveState[key] = {
                    x = x, y = y, t = now, movingUntil = lastMovingUntil, lastSeenMs = now,
                }
                if rec then
                    WolfPredatorFX.moveState[key].wpRecvCount = (rec.wpRecvCount or 0) + 1
                end
                -- Diagnostic only: tells whether tile snaps arrive from server or are introduced by rendering.
                if not rec or not rec.wpLastPosLogMs or now - rec.wpLastPosLogMs >= 1000 then
                    local received = rec and (rec.wpRecvCount or 0) or 0
                    WolfPredatorFX.moveState[key].wpRecvCount = 0
                    WolfPredatorFX.moveState[key].wpLastPosLogMs = now
                    WolfPredatorFX.debugLog("CLIENT_POS id=" .. tostring(key)
                        .. " receives=" .. tostring(received)
                        .. " pos=" .. string.format("%.3f,%.3f", x, y)
                        .. " delta=" .. string.format("%.3f,%.3f", dx, dy)
                        .. " sampleMs=" .. tostring(math.floor(sampleMs))
                        .. " moving=" .. tostring(moving))
                else
                    WolfPredatorFX.moveState[key].wpLastPosLogMs = rec.wpLastPosLogMs
                end
                if not WolfPredatorFX.attackClears[key] then
                    -- Server AI owns animalRunning: patrol sends false (Rac_Walk),
                    -- chase/flee sends true (Rac_Run). Client position smoothing
                    -- must never overwrite that intent just because it sees motion.
                    pcall(function() w:setVariable("bMoving", moving and true or false) end)
                end
            end
        end
    end
    for key, rec in pairs(WolfPredatorFX.moveState) do
        if not seen[key] and (not rec.lastSeenMs or now - rec.lastSeenMs > 5000) then
            WolfPredatorFX.moveState[key] = nil
        end
    end
end

function WolfPredatorFX.logCarriedWolfCorpses()
    if not WolfPredatorFX.debugEnabled() then return end
    local player = getPlayer and getPlayer() or nil
    if not player then return end
    local inv = player:getInventory()
    local corpses = inv and inv:FindAll("CorpseAnimal") or nil
    if not corpses then
        WolfPredatorFX.corpseDiagnostics = nil
        return
    end
    WolfPredatorFX.corpseDiagnostics = WolfPredatorFX.corpseDiagnostics or {}
    local seen = {}
    for i = 0, corpses:size() - 1 do
        local item = corpses:get(i)
        local id = tostring(item:getID())
        seen[id] = true
        if not WolfPredatorFX.corpseDiagnostics[id] then
            WolfPredatorFX.corpseDiagnostics[id] = true
            local actual, base, custom = "?", "?", "?"
            local body, animalType, animalSize = nil, "?", "?"
            pcall(function() actual = string.format("%.3f", item:getActualWeight()) end)
            pcall(function() base = string.format("%.3f", item:getWeight()) end)
            pcall(function() custom = tostring(item:isCustomWeight()) end)
            pcall(function() body = item:getDeadBodyObject() end)
            if body then
                pcall(function() animalType = tostring(body:getAnimalType()) end)
                pcall(function() animalSize = string.format("%.3f", body:getAnimalSize()) end)
            end
            WolfPredatorFX.debugLog("CARRIED_CORPSE id=" .. id .. " type=" .. animalType
                .. " itemWeight=" .. base .. "/" .. actual
                .. " custom=" .. custom .. " animalSize=" .. animalSize)
        end
    end
    for id in pairs(WolfPredatorFX.corpseDiagnostics) do
        if not seen[id] then WolfPredatorFX.corpseDiagnostics[id] = nil end
    end
end

function WolfPredatorFX.onTick()
    local now = WolfPredatorFX.nowMs()
    for id, e in pairs(WolfPredatorFX.attackClears) do
        if now >= e.deadlineMs then
            if e.animal then WolfPredatorFX.setAttack(e.animal, false) end
            WolfPredatorFX.attackClears[id] = nil
        end
    end
    if WolfPredatorFX.isMPClient() and now >= WolfPredatorFX.nextSmoothingMs then
        WolfPredatorFX.nextSmoothingMs = now + 100
        WolfPredatorFX.updateWolfAnimFlags()
    end
    if WolfPredatorFX.debugEnabled() then
        if now >= WolfPredatorFX.nextDiagnosticMs then
            WolfPredatorFX.nextDiagnosticMs = now + 1000
            WolfPredatorFX.logCarriedWolfCorpses()
        end
    else
        WolfPredatorFX.nextDiagnosticMs = now + 1000
        WolfPredatorFX.corpseDiagnostics = nil
    end
end

Events.OnServerCommand.Add(WolfPredatorFX.onServerCommand)
Events.OnTick.Add(WolfPredatorFX.onTick)
Events.OnFillInventoryObjectContextMenu.Add(WolfPredatorFX.onFillInventoryContextMenu)
if Events.OnFillWorldObjectContextMenu then Events.OnFillWorldObjectContextMenu.Add(WolfPredatorFX.onFillWorldContextMenu) end
WolfPredatorFX.debugLog("client FX loaded: client animation vars + bite sound + persistent hurt receiver")

function WolfPredatorFX.onKeyPressedForShout(key)
    if not getCore or not getCore():isKey("Shout", key) then return end
    local player = getPlayer and getPlayer() or nil
    if not player then return end
    local now = WolfPredatorFX.nowMs()
    if WolfPredatorFX.lastShoutCommandMs and now - WolfPredatorFX.lastShoutCommandMs < 500 then return end
    WolfPredatorFX.lastShoutCommandMs = now
    local args = {}
    if WolfPredatorFX.isPureSP() then
        if WolfPredatorAI and WolfPredatorAI.handleShout then
            WolfPredatorAI.handleShout(player, args)
        end
    elseif sendClientCommand then
        sendClientCommand(player, "WolfPredator", "Shout", args)
    end
end

if Events.OnKeyPressed then Events.OnKeyPressed.Add(WolfPredatorFX.onKeyPressedForShout) end

