require "BearMod_Config"

-- Read-only, bounded death-window diagnostic. No packet/animation overrides.
local watched = setmetatable({}, { __mode = "k" })
local pending = {}
local nextScan, cursor = 0, 0
BearMod.CorpseDiagnostic = BearMod.CorpseDiagnostic or {}
function BearMod.CorpseDiagnostic.mark(phase, animal, body)
    if not (isServer() or isClient()) or not BearMod.isDebug("RENDER") then return end
    local ok, err = pcall(function()
        print("BMCORPSE_EVENT version=2 side=" .. (isServer() and "server" or "client")
            .. " ms=" .. tostring(getTimestampMs()) .. " phase=" .. phase
            .. " animal=" .. tostring(animal and animal:getAnimalID())
            .. " online=" .. tostring(animal and animal:getOnlineID())
            .. " bodyIndex=" .. tostring(body and body:getStaticMovingObjectIndex())
            .. " bodyPos=" .. (body and string.format("%.3f,%.3f,%.3f",
                body:getX(), body:getY(), body:getZ()) or "none"))
    end)
    if not ok then print("BMCORPSE_EVENT diagnostic_error=" .. tostring(err)) end
end
local function isBearType(kind)
    return kind == "bearmale" or kind == "bearfemale" or kind == "bearcub"
end

local function scan()
    if not (isServer() or isClient()) or not BearMod.isDebug("RENDER") then return end
    local now = getTimestampMs()
    if now < nextScan then return end
    nextScan = now + (#pending > 0 and 100 or 250)
    local cell = getCell()
    if not cell then return end
    local animals = cell:getAnimals()
    local count = animals and animals:size() or 0
    for i = 1, math.min(count, 64) do
        cursor = cursor % count
        local animal = animals:get(cursor)
        cursor = cursor + 1
        if animal and not watched[animal] and isBearType(animal:getAnimalType())
            and (animal:isDead() or animal:getVariableBoolean("bearDeath"))
            and #pending < 16 then
            watched[animal] = true
            local w = { at = now, animal = animal, id = animal:getAnimalID(),
                online = animal:getOnlineID(),
                x = math.floor(animal:getX()), y = math.floor(animal:getY()),
                z = math.floor(animal:getZ()) }
            pending[#pending + 1] = w
        end
    end
    for i = #pending, 1, -1 do
        local w = pending[i]
        local animal = w.animal
        -- Public character wrappers only; never index ActionContext/Animator.
        -- These are state transitions, not direct clip-progress measurements.
        local state = "root=" .. tostring(animal:getCurrentActionContextStateName())
            .. " native=" .. tostring(animal:getCurrentStateName())
            .. " world=" .. tostring(animal:isExistInTheWorld())
            .. " dead=" .. tostring(animal:isDead())
            .. " onFloor=" .. tostring(animal:getVariableBoolean("bOnFloor"))
            .. " deathSelector=" .. tostring(animal:getVariableBoolean("bearDeath"))
        if state ~= w.lastState then
            print("BMCORPSE_STATE version=2 side=" .. (isServer() and "server" or "client")
                .. " ms=" .. tostring(now) .. " animal=" .. tostring(w.id)
                .. " online=" .. tostring(w.online) .. " ageMs=" .. tostring(now - w.at)
                .. " " .. state)
            w.lastState = state
        end
        local parts = {}
        -- Only nine squares around the death position, at most 16 windows.
        for dx = -1, 1 do
            for dy = -1, 1 do
                local square = cell:getGridSquare(w.x + dx, w.y + dy, w.z)
                if square then
                    local bodies = square:getDeadBodys()
                    for j = 0, bodies:size() - 1 do
                        local body = bodies:get(j)
                        local md = body:getModData()
                        if isBearType(md.AnimalType) then
                            parts[#parts + 1] = tostring(w.x + dx) .. ","
                                .. tostring(w.y + dy) .. ":index="
                                .. tostring(body:getStaticMovingObjectIndex())
                                .. ":rot=" .. tostring(md.animalRotStage)
                        end
                    end
                else
                    parts[#parts + 1] = tostring(w.x + dx) .. ","
                        .. tostring(w.y + dy) .. ":unloaded"
                end
            end
        end
        local signature = table.concat(parts, "|")
        if signature ~= w.last or now - w.at >= 12000 then
            print("BMCORPSE_DIAG version=2 side=" .. (isServer() and "server" or "client")
                .. " ms=" .. tostring(now) .. " animal=" .. tostring(w.id)
                .. " online=" .. tostring(w.online) .. " ageMs=" .. tostring(now - w.at)
                .. " deathSquare=" .. w.x .. "," .. w.y .. "," .. w.z
                .. " bodies=" .. (signature == "" and "none" or signature))
            w.last = signature
        end
        if now - w.at >= 12000 then table.remove(pending, i) end
    end
end

local failed = false
Events.OnDeadBodySpawn.Add(function(body)
    if failed or not (isClient() or isServer()) or not BearMod.isDebug("RENDER") then return end
    local ok, err = pcall(function()
        if body and isBearType(body:getModData().AnimalType) then
            BearMod.CorpseDiagnostic.mark("client_body_spawn_event", nil, body)
        end
    end)
    if not ok then
        failed = true
        print("BMCORPSE_DIAG disabled_after_error=" .. tostring(err))
    end
end)
Events.OnTick.Add(function()
    if failed then return end
    local ok, err = pcall(scan)
    if not ok then
        failed = true
        print("BMCORPSE_DIAG disabled_after_error=" .. tostring(err))
    end
end)
