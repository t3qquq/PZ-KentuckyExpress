require "BearMod_ClientPerf"
-- Client-side visibility/streaming diagnostic for BearMod.
-- Once per second this distinguishes a bear missing from the client's animal
-- list from a loaded bear whose render alpha/model state is hidden.

require "BearMod_Config"
local DEBUG_RENDER = BearMod.isDebug("RENDER")

local diagnosticTick = 0
local visibilityWasDropped = {}
local visibilityHistory = {}
local visibilityEpisode = {}
local postRecoveryAt = {}
local HISTORY_LIMIT = 61

local function safeNumber(fn, fallback)
    local ok, value = pcall(fn)
    if ok and type(value) == "number" then return value end
    return fallback or -9999
end

local function safeBool(fn)
    local ok, value = pcall(fn)
    if ok then return value == true and 1 or 0 end
    return -1
end

local function safeText(fn, fallback)
    local ok, value = pcall(fn)
    if ok and value ~= nil then return tostring(value) end
    return fallback or "?"
end

local function selectorSnapshot(animal)
    local names = {
        "bearWalk", "bearChase", "bearAttackRun", "bearAttackStand",
        "bearAttackTurn", "bearEating", "bearRecovery", "bearRetreat",
        "bearHold"
    }
    local enabled = {}
    for _, name in ipairs(names) do
        local value = safeText(function() return animal:getVariableBoolean(name) end, "?")
        if value == "true" or value == "1" then enabled[#enabled + 1] = name end
    end
    return #enabled > 0 and table.concat(enabled, ",") or "none"
end

local function nearbyAnimalSnapshot(bear, animals)
    local bx, by = bear:getX(), bear:getY()
    local bearSquare = bear:getSquare()
    local nearest, nearestDist
    local sameTile = {}
    for j = 0, animals:size() - 1 do
        local other = animals:get(j)
        if other ~= bear then
            local ox = safeNumber(function() return other:getX() end)
            local oy = safeNumber(function() return other:getY() end)
            local dx, dy = ox - bx, oy - by
            local distance = math.sqrt(dx * dx + dy * dy)
            if not nearestDist or distance < nearestDist then
                nearest, nearestDist = other, distance
            end
            if bearSquare and other:getSquare() == bearSquare then
                sameTile[#sameTile + 1] = string.format(
                    "%s:%s:dead=%d",
                    safeText(function() return other:getAnimalID() end),
                    safeText(function() return other:getAnimalType() end),
                    safeBool(function() return other:isDead() end))
            end
        end
    end
    local nearestText = "none"
    if nearest then
        nearestText = string.format(
            "%s:%s d=%.3f pos=%.3f,%.3f,%.3f dead=%d",
            safeText(function() return nearest:getAnimalID() end),
            safeText(function() return nearest:getAnimalType() end),
            nearestDist or -1,
            safeNumber(function() return nearest:getX() end),
            safeNumber(function() return nearest:getY() end),
            safeNumber(function() return nearest:getZ() end),
            safeBool(function() return nearest:isDead() end))
    end
    return nearestText, (#sameTile > 0 and table.concat(sameTile, ",") or "none")
end

local function squareSnapshot(square)
    if not square then return "none" end
    local entries = {}
    local function append(object, prefix)
        if not object or #entries >= 12 then return end
        local className = safeText(function()
            return object:getClass():getSimpleName()
        end)
        local spriteName = safeText(function()
            local sprite = object:getSprite()
            return sprite and sprite:getName() or ""
        end, "")
        entries[#entries + 1] = prefix .. ":" .. className .. "[" .. spriteName .. "]"
    end
    pcall(function()
        local objects = square:getObjects()
        for i = 0, objects:size() - 1 do append(objects:get(i), "obj") end
    end)
    pcall(function()
        local moving = square:getMovingObjects()
        for i = 0, moving:size() - 1 do append(moving:get(i), "moving") end
    end)
    pcall(function()
        local bodies = square:getDeadBodys()
        for i = 0, bodies:size() - 1 do append(bodies:get(i), "corpse") end
    end)
    return #entries > 0 and table.concat(entries, "|") or "empty"
end

local function squarePosition(square)
    if not square then return "none" end
    return string.format("%s,%s,%s",
        safeText(function() return square:getX() end),
        safeText(function() return square:getY() end),
        safeText(function() return square:getZ() end))
end

local function makeVisibilitySample(player, animal, id, px, py, pz,
        x, y, z, alpha, targetAlpha, selectors)
    local forwardX, forwardY = 0, 0
    pcall(function()
        local forward = player:getForwardDirection()
        if forward then
            forwardX, forwardY = forward:getX(), forward:getY()
        end
    end)
    local toBearX, toBearY = x - px, y - py
    local distance = math.sqrt(toBearX * toBearX + toBearY * toBearY)
    local viewDot = 0
    if distance > 0.0001 then
        viewDot = (forwardX * toBearX + forwardY * toBearY) / distance
    end
    local playerNum = safeNumber(function() return player:getPlayerNum() end, 0)
    local bearSquare = animal:getSquare()
    return {
        tick = diagnosticTick,
        px = px, py = py, pz = pz,
        x = x, y = y, z = z,
        alpha = alpha, targetAlpha = targetAlpha,
        forwardX = forwardX, forwardY = forwardY, viewDot = viewDot,
        selectors = selectors,
        playerState = safeText(function() return player:getCurrentStateName() end),
        playerAction = safeText(function()
            return player:getCurrentActionContextStateName()
        end),
        playerSquare = player:getSquare(),
        bearSquare = bearSquare,
        bearSeen = safeBool(function() return bearSquare:isSeen(playerNum) end),
        bearCouldSee = safeBool(function()
            return bearSquare:isCouldSee(playerNum)
        end),
        bearCanSee = safeBool(function() return bearSquare:isCanSee(playerNum) end),
        id = id,
    }
end

local function formatSample(sample)
    if not sample then return "none" end
    return string.format(
        "t=%d a=%.3f ta=%.3f p=%.3f,%.3f b=%.3f,%.3f dir=%.3f,%.3f dot=%.3f seen=%d could=%d can=%d sel=%s ps=%s/%s",
        sample.tick, sample.alpha, sample.targetAlpha,
        sample.px, sample.py, sample.x, sample.y,
        sample.forwardX, sample.forwardY, sample.viewDot,
        sample.bearSeen, sample.bearCouldSee, sample.bearCanSee,
        tostring(sample.selectors), tostring(sample.playerState),
        tostring(sample.playerAction))
end

local function historySnapshot(id)
    local history = visibilityHistory[id]
    if not history or #history == 0 then return "none" end
    local result, used = {}, {}
    local offsets = { 60, 30, 15, 5, 1 }
    for i = 1, #offsets do
        local index = #history - offsets[i] + 1
        if index < 1 then index = 1 end
        if not used[index] then
            used[index] = true
            result[#result + 1] = formatSample(history[index])
        end
    end
    return table.concat(result, " || ")
end

local function rememberSample(id, sample)
    local history = visibilityHistory[id]
    if not history then
        history = {}
        visibilityHistory[id] = history
    end
    history[#history + 1] = sample
    if #history > HISTORY_LIMIT then table.remove(history, 1) end
end

local function printVisibilityContext(phase, sample, animal, animals, extra)
    local nearest, sameTile = nearbyAnimalSnapshot(animal, animals)
    print(string.format(
        "BMVISCTX phase=%s id=%s tick=%d a=%.3f ta=%.3f p=%.3f,%.3f,%.3f b=%.3f,%.3f,%.3f dir=%.3f,%.3f dot=%.3f seen=%d could=%d can=%d selectors=%s playerState=%s playerAction=%s pSquare=%s bSquare=%s pObjects=%s bObjects=%s nearest=%s sameTile=%s %s",
        tostring(phase), tostring(sample.id), sample.tick,
        sample.alpha, sample.targetAlpha,
        sample.px, sample.py, sample.pz, sample.x, sample.y, sample.z,
        sample.forwardX, sample.forwardY, sample.viewDot,
        sample.bearSeen, sample.bearCouldSee, sample.bearCanSee,
        tostring(sample.selectors), tostring(sample.playerState),
        tostring(sample.playerAction), squarePosition(sample.playerSquare),
        squarePosition(sample.bearSquare), squareSnapshot(sample.playerSquare),
        squareSnapshot(sample.bearSquare), nearest, sameTile,
        tostring(extra or "")))
end

local function traceBearVisibility()
    diagnosticTick = diagnosticTick + 1

    local player = getPlayer()
    local cell = getCell()
    if not player or not cell then return end
    local ok, animals = pcall(function() return cell:getAnimals() end)
    if not ok or not animals then
        print("BMVIS animals_unavailable")
        return
    end

    local px, py, pz = player:getX(), player:getY(), player:getZ()
    local found = 0
    for i = 0, animals:size() - 1 do
        local animal = animals:get(i)
        local animalType = nil
        pcall(function() animalType = animal:getAnimalType() end)
        if animalType == "bearmale" or animalType == "bearfemale"
                or animalType == "bearcub" then
            found = found + 1
            local x = safeNumber(function() return animal:getX() end)
            local y = safeNumber(function() return animal:getY() end)
            local z = safeNumber(function() return animal:getZ() end)
            local dx, dy = px - x, py - y
            local dist = math.sqrt(dx * dx + dy * dy)
            local alpha = safeNumber(function() return animal:getAlpha(0) end)
            local targetAlpha = safeNumber(function() return animal:getTargetAlpha(0) end)
            local square = safeBool(function() return animal:getSquare() ~= nil end)
            local onFloor = safeBool(function() return animal:isOnFloor() end)
            local invisible = safeBool(function() return animal:isInvisible() end)
            local id = tostring(animal:getAnimalID())
            local selectors = selectorSnapshot(animal)
            local sample = makeVisibilitySample(player, animal, id,
                px, py, pz, x, y, z, alpha, targetAlpha, selectors)
            local dropped = alpha < 0.99 or targetAlpha < 0.99
            if dropped and not visibilityWasDropped[id] then
                local nearest, sameTile = nearbyAnimalSnapshot(animal, animals)
                print(string.format(
                    "BMVISDROP id=%s type=%s tick=%d d=%.3f p=%.3f,%.3f,%.3f pos=%.3f,%.3f,%.3f alpha=%.3f targetAlpha=%.3f square=%d floor=%d invisible=%d selectors=%s nearest=%s sameTile=%s",
                    id, tostring(animalType), diagnosticTick, dist,
                    px, py, pz, x, y, z, alpha, targetAlpha,
                    square, onFloor, invisible, selectors,
                    nearest, sameTile))
                print("BMVISCTX phase=before id=" .. id
                    .. " history=" .. historySnapshot(id))
                printVisibilityContext("drop", sample, animal, animals,
                    "invisible=" .. tostring(invisible))
                visibilityEpisode[id] = {
                    startTick = diagnosticTick,
                    minAlpha = alpha,
                    lastTargetAlpha = targetAlpha,
                }
                postRecoveryAt[id] = nil
            elseif dropped then
                local episode = visibilityEpisode[id]
                if episode then
                    if alpha < episode.minAlpha then episode.minAlpha = alpha end
                    if episode.lastTargetAlpha < 0.99 and targetAlpha >= 0.99 then
                        printVisibilityContext("target_recover", sample,
                            animal, animals, "elapsed="
                                .. tostring(diagnosticTick - episode.startTick))
                    elseif episode.lastTargetAlpha >= 0.99 and targetAlpha < 0.99 then
                        printVisibilityContext("target_redrop", sample,
                            animal, animals, "elapsed="
                                .. tostring(diagnosticTick - episode.startTick))
                    end
                    episode.lastTargetAlpha = targetAlpha
                end
            elseif visibilityWasDropped[id] then
                local episode = visibilityEpisode[id]
                local elapsed = episode and diagnosticTick - episode.startTick or -1
                local minAlpha = episode and episode.minAlpha or alpha
                printVisibilityContext("visible", sample, animal, animals,
                    string.format("elapsed=%d minAlpha=%.3f", elapsed, minAlpha))
                visibilityEpisode[id] = nil
                postRecoveryAt[id] = diagnosticTick + 30
            end
            visibilityWasDropped[id] = dropped
            if postRecoveryAt[id] and diagnosticTick >= postRecoveryAt[id] then
                printVisibilityContext("post", sample, animal, animals,
                    "afterTicks=30")
                postRecoveryAt[id] = nil
            end
            rememberSample(id, sample)
            if diagnosticTick % 60 == 0 then
                print(string.format(
                    "BMVIS id=%s type=%s d=%.3f p=%.3f,%.3f,%.3f pos=%.3f,%.3f,%.3f alpha=%.3f targetAlpha=%.3f square=%d floor=%d invisible=%d selectors=%s",
                    id, tostring(animalType), dist,
                    px, py, pz, x, y, z, alpha, targetAlpha,
                    square, onFloor, invisible, selectors))
            end
        end
    end

    if found == 0 and diagnosticTick % 60 == 0 then
        print(string.format(
            "BMVIS no_client_bear animals=%d p=%.3f,%.3f,%.3f",
            animals:size(), px, py, pz))
    end
end

-- The visibility tracer performs several model/square snapshots per bear.
-- Do not even register its tick callback in release mode.
if DEBUG_RENDER then
    Events.OnTick.Add(BearMod.ClientPerf.wrap("BearMod_RenderDiagnostic.OnTick.traceBearVisibility", traceBearVisibility))
end
