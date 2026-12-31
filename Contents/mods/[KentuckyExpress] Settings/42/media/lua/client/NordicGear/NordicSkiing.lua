require "NordicGear/NordicShared"

PZNordic = {}
local Nordic = PZNordic
local shared = PZNordicShared
local location = shared.location
local riders = {}
local approved = {}
local mountRequests = {}
local dismountRequests = {}
local remotePoses = {}
local remoteRiders = {}
local input = Vector2.new()
local max, min, abs, sqrt, sin, cos, exp = math.max, math.min, math.abs, math.sqrt, math.sin, math.cos, math.exp
local atan2 = math.atan2
local function clamp(x, lo, hi) return max(lo, min(hi, x)) end
local function mix(a, b, amount) return a + (b - a) * amount end
local DISMOUNT_HOLD_MS = 650
local ZOMBIE_CONTACT_RADIUS = 0.43
local snowSounds = {"NordicSkiSnow", "NordicSkiSnow2", "NordicSkiSnow3", "NordicSkiSnow4", "NordicSkiSnow5", "NordicSkiSnow6"}
local bareSounds = {"NordicSkiScrape", "NordicSkiScrape2", "NordicSkiScrape3"}

Nordic.isKit = shared.isKit

local function dismountProgress(player, progress)
    if UIManager then UIManager.trySetProgressBarValue(player:getPlayerNum(), progress) end
end

local function clearPose(player)
    player:clearVariable("NordicSkiing")
    player:clearVariable("NordicSkiMode")
end

local function finish(player, state)
    if state then
        if state.dismountSince then dismountProgress(player, 0) end
        player:setDeferredMovementEnabled(state.deferred)
        riders[player] = nil
    end
    clearPose(player)
end

local nextRefusalLog = 0

-- every refusal says why: these used to return silently
local function refused(what, reason)
    local now = getTimestampMs()
    if now < nextRefusalLog then return false end
    nextRefusalLog = now + 1000
    print("[NordicGear] " .. what .. " refused: " .. reason)
    return false
end

local function requestMount(player, itemId)
    local now = getTimestampMs()
    if now < (mountRequests[player] or 0) then return end
    if not shared.canRide(player) then return refused("mount request", "cannot ride (dead, in vehicle, on floor or climbing)") end
    if not shared.hasFreeHands(player) then
        player:Say(getText("IGUI_Nordic_FreeHands"))
        return refused("mount request", "hands not free")
    end
    local item = player:getInventory():getItemWithID(itemId)
    if not Nordic.isKit(item) then return refused("mount request", "ski kit id=" .. tostring(itemId) .. " not in main inventory") end
    mountRequests[player] = now + 1000
    print("[NordicGear] mount request id=" .. tostring(itemId))
    sendClientCommand(player, shared.channel, "Mount", { itemId = itemId })
end

local function requestDismount(player, itemId, now)
    dismountRequests[player] = { itemId = itemId, retryAt = now + 1250 }
    sendClientCommand(player, shared.channel, "Dismount", { itemId = itemId })
end

local function ownsItem(player, item)
    local inventory = player:getInventory()
    if isClient() then return inventory:getItemById(item:getID()) == item end
    return inventory:contains(item)
end

function Nordic.dismount(player)
    if not player or not player:isLocalPlayer() then return end
    local state = riders[player]
    local item = player:getWornItem(location)
    if isClient() then
        approved[player], mountRequests[player] = nil, nil
        if Nordic.isKit(item) and not dismountRequests[player] then
            requestDismount(player, item:getID(), getTimestampMs())
        end
    elseif item then
        player:setWornItem(location, nil)
        player:resetModelNextFrame()
        print("[NordicGear] dismounted")
    end
    finish(player, state)
end

function Nordic.mount(player, item)
    if isServer() or not Nordic.isKit(item) then return false end
    if not shared.canRide(player) then return refused("mount", "cannot ride (dead, in vehicle, on floor or climbing)") end
    if player:isBlockMovement() then return refused("mount", "movement blocked") end
    if not ownsItem(player, item) then return refused("mount", "ski kit not in inventory") end
    if not shared.hasFreeHands(player) then
        player:Say(getText("IGUI_Nordic_FreeHands"))
        return refused("mount", "hands not free")
    end
    if isClient() then
        if dismountRequests[player] then return refused("mount", "still waiting for the server to take the skis off") end
        local inventory = player:getInventory()
        if item:getContainer() == inventory then
            requestMount(player, item:getID())
        else
            require "TimedActions/ISInventoryTransferUtil"
            local transfer = ISInventoryTransferUtil.newInventoryTransferAction(player, item, item:getContainer(), inventory)
            transfer:setOnComplete(requestMount, player, item:getID())
            ISTimedActionQueue.add(transfer)
        end
        return true
    end
    if player:getWornItem(location) == item then return true end
    if player:getWornItem(location) then Nordic.dismount(player) end
    player:setWornItem(location, item)
    player:resetModelNextFrame()
    print("[NordicGear] mounted " .. item:getFullType() .. " id=" .. tostring(item:getID()))
    return true
end

function Nordic.state(player) return riders[player] end

local function sendPose(player, state, now)
    if not isClient() or now < (state.nextPose or 0) then return end
    local heading = state.facingX and atan2(state.facingY, state.facingX)
    local previous = state.sentHeading
    local turned = heading ~= previous and (not heading or not previous or cos(heading - previous) < 0.97)
    if not turned and state.mode == state.sentMode and now < (state.poseHeartbeat or 0) then return end
    state.nextPose = now + 140
    state.poseHeartbeat = now + 1200
    state.sentMode, state.sentHeading = state.mode, heading
    sendClientCommand(player, shared.channel, "Pose", {
        itemId = approved[player], mode = state.mode, heading = heading,
    })
end

local function receiveCommand(module, command, args)
    if not isClient() or module ~= shared.channel or not args then return end
    local id = args.playerId
    if command == "Mounted" then
        local player = getPlayerByOnlineID(id)
        if player and player:isLocalPlayer() and not dismountRequests[player] then
            approved[player] = args.itemId
            print("[NordicGear] mount approved by server id=" .. tostring(args.itemId))
        end
    elseif command == "Pose" then
        remotePoses[id] = {
            itemId = args.itemId, mode = args.mode, heading = args.heading, staleAt = getTimestampMs() + 2700,
        }
    end
end

local function squareHasSnow(square, cell)
    if not square or not cell or not square:isOutside() or square:getZ() ~= 0 then return false end
    local x, y = square:getX(), square:getY()
    if ISnow and ISnow.Cleared and ISnow.Cleared.has and ISnow.Cleared.has(x, y) then return false end
    if cell:gridSquareIsSnow(x, y, 0) then return true end
    if cell:getSnowTarget() < 100 then return false end
    local props = square:getProperties()
    return props:has(IsoFlagType.solidfloor) and not props:has(IsoFlagType.water)
end

local function surface(square, cell, climate)
    if not squareHasSnow(square, cell) then return "bare" end
    local cover = climate:getSnowFracNow()
    local packed = ISnow and ISnow.Paths and ISnow.Paths.levelAt and ISnow.Paths.levelAt(square:getX(), square:getY(), 0) or 0
    return cover > 0.65 and packed < 0.5 and "powder" or "snow"
end

local function controls(player)
    input:set(0, 0)
    player:getInputMoveVector(input)
    local x, y = input:getY() + input:getX(), input:getY() - input:getX()
    local length = sqrt(x*x + y*y)
    if length > 0.03 then return x/length, y/length, true end
    return 0, 0, false
end

local function hitsZombie(player, x, y, dx, dy, distance)
    local origin = player:getCurrentSquare()
    local cell = getCell()
    if not origin or not cell then return false end
    local radius = ZOMBIE_CONTACT_RADIUS
    local endX, endY = x + dx*distance, y + dy*distance
    local z = origin:getZ()
    local playerZ = player:getZ()
    for tileX = math.floor(min(x, endX)-radius), math.floor(max(x, endX)+radius) do
        for tileY = math.floor(min(y, endY)-radius), math.floor(max(y, endY)+radius) do
            local square = cell:getGridSquare(tileX, tileY, z)
            if square and (square == origin or (not origin:isBlockedTo(square) and not origin:isWindowTo(square))) then
                local objects = square:getMovingObjects()
                for i = 0, objects:size()-1 do
                    local mover = objects:get(i)
                    if instanceof(mover, "IsoZombie") and not mover:isDead() and abs(mover:getZ()-playerZ) < 0.35 then
                        local rx, ry = mover:getX()-x, mover:getY()-y
                        local forward = rx*dx + ry*dy
                        if forward > 0 and forward < distance+radius then
                            local along = min(forward, distance)
                            local sideX, sideY = rx-dx*along, ry-dy*along
                            if sideX*sideX + sideY*sideY < radius*radius then return true end
                        end
                    end
                end
            end
        end
    end
    return false
end

local function updateSkiAudio(player, state, snow, moved, now)
    if state.speed < 0.28 then
        state.soundDistance = 0
        return
    end
    if moved < 0.0007 then return end
    state.soundDistance = (state.soundDistance or 0) + moved
    if now < (state.nextSound or 0) or state.soundDistance < (snow and 2.1 or 1.1) then return end

    local sounds = snow and snowSounds or bareSounds
    local choice = 1 + ZombRand(#sounds)
    if sounds[choice] == state.lastSound then
        choice = 1 + (choice + ZombRand(#sounds - 1)) % #sounds
    end
    state.lastSound = sounds[choice]
    state.soundDistance = 0
    state.nextSound = now + (snow and 1250 or 2150) + ZombRand(550)
    player:playSound(state.lastSound)
end

local function update(player)
    if isServer() or not player:isLocalPlayer() then return end
    local now = getTimestampMs()
    local climate = getClimateManager()
    local item = player:getWornItem(location)
    local state = riders[player]
    local removal = dismountRequests[player]
    if removal then
        if not Nordic.isKit(item) or item:getID() ~= removal.itemId then
            dismountRequests[player] = nil
        else
            if now >= removal.retryAt then requestDismount(player, removal.itemId, now) end
            return
        end
    end
    if not Nordic.isKit(item) then
        if state then
            approved[player] = nil
            finish(player, state)
        end
        return
    end
    -- worn through vanilla's Wear option too, so say why the skis come straight off again
    local reason = not shared.canRide(player) and "cannot ride (dead, in vehicle, on floor or climbing)"
        or not shared.hasFreeHands(player) and "hands not free"
        or isClient() and player:getInventory():getItemWithID(item:getID()) ~= item and "worn kit is not the one in main inventory"
    if reason then
        print("[NordicGear] taking skis off: " .. reason)
        if reason == "hands not free" then player:Say(getText("IGUI_Nordic_FreeHands")) end
        Nordic.dismount(player)
        return
    end
    if isClient() and approved[player] ~= item:getID() then
        if state then finish(player, state) end
        if not player:isBlockMovement() then requestMount(player, item:getID()) end
        return
    end
    if not state then
        state = {
            deferred = player:isDeferredMovementEnabled(), speed = 0,
            angle = atan2(player:getForwardDirectionY(), player:getForwardDirectionX()),
            clock = now, stroke = 0, mode = "ready",
        }
        riders[player] = state
        player:setVariable("NordicSkiing", true)
    end
    if player:getPlayerNum() == 0 and isKeyDown(Keyboard.KEY_C) then
        state.dismountSince = state.dismountSince or now
        local progress = (now - state.dismountSince) / DISMOUNT_HOLD_MS
        if progress >= 1 then
            Nordic.dismount(player)
            return
        end
        dismountProgress(player, max(0.01, progress))
    elseif state.dismountSince then
        dismountProgress(player, 0)
        state.dismountSince = nil
    end

    local dt = clamp((now - state.clock) / 1000, 0, 0.083)
    state.clock = now
    local x, y = player:getX(), player:getY()
    local moved = state.x and sqrt((x-state.x)^2 + (y-state.y)^2) or 0
    if state.sent and state.sent > 0.0007 then
        if moved < state.sent * 0.25 and player:isCollidedThisFrame() then
            state.contactTime = (state.contactTime or 0) + dt
        else
            state.contactTime = 0
        end
    end
    if (state.contactTime or 0) >= 0.12 then state.speed = min(state.speed, 0.025) end
    local stats = player:getStats()
    if state.enduranceCost and moved > 0.0007 and not player:isUnlimitedEndurance() and not player:isGodMod() then
        stats:remove(CharacterStat.ENDURANCE, state.enduranceCost * min(1, moved / state.sent))
    end
    state.enduranceCost = nil
    local square = player:getCurrentSquare()
    local terrain = surface(square, getCell(), climate)
    local snow = terrain ~= "bare"
    local snowTarget = snow and 1 or 0
    local snowGrip = mix(snowTarget, state.snowGrip or snowTarget, exp(-dt * 9))
    state.snowGrip = snowGrip
    state.surface = terrain

    local blocked = player:isBlockMovement()
    if blocked or player:isAiming() then
        state.speed, state.sent, state.mode = 0, 0, "ready"
        state.soundDistance = 0
        state.contactTime = 0
        state.facingX = nil
        player:setVariable("NordicSkiMode", state.mode)
        player:setDeferredMovementEnabled(blocked and state.deferred)
        sendPose(player, state, now)
        return
    end
    if player:getPath2() then
        player:getPathFindBehavior2():cancel()
        player:setPath2(nil)
    end
    if player:isDeferredMovementEnabled() then player:setDeferredMovementEnabled(false) end
    local sx, sy, driving = controls(player)
    local brake = false
    if driving then
        local desired = atan2(sy, sx)
        local delta = atan2(sin(desired - state.angle), cos(desired - state.angle))
        brake = state.speed > 0.62 and abs(delta) > 2.55
        if state.speed < 0.30 then
            state.angle = desired
        elseif not brake then
            local turn = dt * (9.0 - 4.7 * clamp(state.speed / 3.25, 0, 1))
            state.angle = state.angle + clamp(delta, -turn, turn)
        end
    end
    local dx, dy = cos(state.angle), sin(state.angle)
    local grade = 0

    local pushing = driving and not brake
    local sprint = pushing and snow and (player:isRunning() or player:isSprinting() or
        (player:getJoypadBind() == -1 and (isKeyDown(KeybindId.RUN) or isKeyDown(KeybindId.SPRINT))))
    local endurance = stats:get(CharacterStat.ENDURANCE)
    if endurance <= 0.18 then
        state.winded = true
    elseif endurance >= 0.32 then
        state.winded = false
    end
    local effort = sprint and not state.winded
    local fitness = clamp(player:getPerkLevel(Perks.Fitness), 0, 10) / 10
    local uphill, downhill = max(0, grade), max(0, -grade)

    if pushing then
        local flat = effort and (3.06 + 0.44 * fitness) or (2.28 + 0.36 * fitness)
        local energy = 0.63 + 0.37 * min(1, endurance / 0.55)
        local snowPace = max(0.55, (flat * (1 - 0.95 * uphill) + downhill * 2) * energy)
        local target = mix(0.65, snowPace, snowGrip)
        state.stroke = (state.stroke + dt / (effort and 1.04 or 1.24)) % 1
        local stride = 0.84 + 0.16 * cos(state.stroke * math.pi * (effort and 2 or 4))
        local rate = mix(2.75, effort and 2.15 or 1.75, snowGrip)
        state.speed = mix(target, state.speed, exp(-dt * rate * stride))
    else
        local drag = mix(3.8, 0.42 + state.speed * 0.15, snowGrip)
        local deceleration = drag + grade * 4.8 + (brake and 4.8 or 0)
        if state.speed > 0 then state.speed = clamp(state.speed - deceleration * dt, 0, 4.5) end
        if state.speed < 0.045 and deceleration >= 0 then state.speed = 0 end
    end

    player:setRunning(false)
    player:setSprinting(false)

    state.mode = brake and "brake" or (state.speed == 0 and "ready" or
        (not driving and "glide" or (effort and "push" or "stride")))
    state.facingX = (driving or state.speed > 0) and dx or nil
    state.facingY = dy
    player:setVariable("NordicSkiMode", state.mode)
    if state.audioOnSnow ~= snow then state.soundDistance = 0 end
    state.audioOnSnow = snow
    state.x, state.y, state.sent = x, y, state.speed * dt
    if state.sent > 0.0007 then
        player:setForwardDirection(dx, dy)
        if state.speed > 0.28 and hitsZombie(player, x, y, dx, dy, state.sent) then
            Nordic.dismount(player)
            player:setBumpType("trippingFromSprint")
            player:setVariable("BumpDone", false)
            player:setBumpFall(true)
            player:setBumpFallType("pushedFront")
            player:reportEvent("wasBumped")
            return
        end
        player:moveUnmodded(dx * state.sent, dy * state.sent)
        if pushing then
            local paceCost = snow and (effort and 0.0058 or 0.0028) or 0.0028
            local terrainCost = 1 + 1.85 * uphill - 0.65 * downhill
            state.enduranceCost = dt * paceCost * (1.42 - 0.80 * fitness) * terrainCost
        end
        state.worldSoundTime = (state.worldSoundTime or 0) - dt
        if state.worldSoundTime <= 0 then
            state.worldSoundTime = effort and 0.32 or 0.46
            addSound(player, math.floor(x), math.floor(y), player:getZi(), snow and 3 or 5, 3)
        end
    end
    updateSkiAudio(player, state, snow, moved, now)
    sendPose(player, state, now)
end

local function syncRemoteRiders()
    local players = getOnlinePlayers()
    if not players then return end
    local now = getTimestampMs()
    local visible = {}
    for id, pose in pairs(remotePoses) do
        if now >= pose.staleAt then remotePoses[id] = nil end
    end
    for i = 0, players:size() - 1 do
        local player = players:get(i)
        local item = not player:isLocalPlayer() and player:getWornItem(location)
        if Nordic.isKit(item) and shared.canRide(player) and shared.hasFreeHands(player) then
            local state = remoteRiders[player]
            if not state then
                state = { clock = now }
                remoteRiders[player] = state
                player:setVariable("NordicSkiing", true)
            end
            visible[player] = true
            state.clock = now
            local pose = remotePoses[player:getOnlineID()]
            if pose and pose.itemId ~= item:getID() then pose = nil end
            local mode = pose and pose.mode or (player:isPlayerMoving() and "glide" or "ready")
            if state.mode ~= mode then
                player:setVariable("NordicSkiMode", mode)
                state.mode = mode
            end
            local heading = pose and pose.heading
            local dx, dy = player:getForwardDirectionX(), player:getForwardDirectionY()
            if heading then
                dx, dy = cos(heading), sin(heading)
                if not player:isAiming() then player:setTargetAndCurrentDirection(dx, dy) end
            end
        end
    end
    for player in pairs(remoteRiders) do
        if not visible[player] then
            clearPose(player)
            remoteRiders[player] = nil
        end
    end
end

local function syncRidePose()
    for player, state in pairs(riders) do
        if state.facingX and not player:isAiming() then
            player:setTargetAndCurrentDirection(state.facingX, state.facingY)
        end
    end
    if isClient() then syncRemoteRiders() end
end

local nextErrorLog = 0

local function updateSafe(player)
    local ok, err = pcall(update, player)
    if not ok then
        local now = getTimestampMs()
        if now >= nextErrorLog then
            nextErrorLog = now + 2000
            print("[NordicGear] update failed, dismounting: " .. tostring(err))
        end
        Nordic.dismount(player)
    end
end

local function inventoryMenu(index, context, selections)
    local player = getSpecificPlayer(index)
    if not player or isServer() then return end
    for _, selection in ipairs(selections) do
        local item = instanceof(selection, "InventoryItem") and selection or selection.items and selection.items[1]
        if Nordic.isKit(item) then
            if player:getWornItem(location) == item then
                context:addOption(getText("IGUI_Nordic_Dismount"), player, Nordic.dismount)
            elseif ownsItem(player, item) then
                context:addOption(getText("IGUI_Nordic_Mount"), player, Nordic.mount, item)
            end
            return
        end
    end
end

local function resetSession()
    riders = {}
    approved, mountRequests, dismountRequests = {}, {}, {}
    remotePoses, remoteRiders = {}, {}
end

Events.OnPlayerUpdate.Add(updateSafe)
Events.OnServerCommand.Add(receiveCommand)
Events.OnTick.Add(syncRidePose)
Events.OnFillInventoryObjectContextMenu.Add(inventoryMenu)
Events.OnPlayerDeath.Add(Nordic.dismount)
Events.OnMainMenuEnter.Add(resetSession)
