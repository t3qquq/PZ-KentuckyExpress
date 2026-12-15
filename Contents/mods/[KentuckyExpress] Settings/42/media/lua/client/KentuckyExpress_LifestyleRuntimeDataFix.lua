-- [KE LSFix] TEMPORARY hotfix for Lifestyle: Hobbies (workshop 3403870858, mod id LifestyleHobbies)
--
-- Bug: Properties/Objects/RuntimeData.lua isFar() falls back to obj:getX()/getY() when the
-- object has no square. IsoObject.getX() reads this.square -> NPE, then the subtraction on
-- nil throws "__sub not defined". It repeats every scan while a tracked object is unloaded.
--
-- Fix: re-implement the module (same logic, copied 1:1) with a nil-safe isFar, and swap the
-- functions on the cached module table so every caller (Handler.lua etc.) uses it.
--
-- Auto-off: the patch is applied ONLY while the upstream file still contains the buggy line.
-- Once the author fixes it, this file logs "skipped" and does nothing. Safe to delete then.

local MOD_ID = "LifestyleHobbies"
local MOD_FILE = "media/lua/client/Properties/Objects/RuntimeData.lua"
local BUG_PATTERN = "or obj:getX%(%)"

local function log(msg)
    print("[KE LSFix] " .. msg)
end

local function upstreamStillBuggy()
    local reader = getModFileReader(MOD_ID, MOD_FILE, false)
    if not reader then return nil end
    local found = false
    local line = reader:readLine()
    while line do
        if string.find(line, BUG_PATTERN) then
            found = true
            break
        end
        line = reader:readLine()
    end
    reader:close()
    return found
end

local function apply()
    local buggy = upstreamStillBuggy()
    if buggy == nil then
        log("LifestyleHobbies not installed or file moved; patch skipped")
        return
    end
    if not buggy then
        log("upstream RuntimeData.lua no longer has the bug; patch skipped (this file can be deleted)")
        return
    end

    local ok, RuntimeData = pcall(require, "Properties/Objects/RuntimeData")
    if not ok or type(RuntimeData) ~= "table" or not RuntimeData.pruneList or not RuntimeData.get
        or not RuntimeData.peek or not RuntimeData.isLive then
        log("LifestyleHobbies not active or RuntimeData layout changed; patch skipped")
        return
    end

    -- ===== copy of upstream module (only isFar changed) =====
    local store = {}
    local pruneRange = 100

    local function get(obj)
        local data = store[obj]
        if not data then
            data = {}
            store[obj] = data
        end
        return data
    end

    local function peek(obj)
        return store[obj]
    end

    local function isLive(obj)
        if not obj or not obj.getSquare then return false end
        local square = obj:getSquare()
        if not square then return false end
        local cell = getCell()
        local liveSquare = cell and cell:getGridSquare(square:getX(), square:getY(), square:getZ())
        if not liveSquare or liveSquare ~= square then return false end
        return obj:getObjectIndex() ~= -1
    end

    -- FIXED: an object without a square is gone from the world -> treat as far (releasable).
    local function isFar(obj, player)
        if not player then return true end
        local square = obj and obj.getSquare and obj:getSquare()
        if not square then return true end
        return math.abs(player:getX() - square:getX()) > pruneRange
            or math.abs(player:getY() - square:getY()) > pruneRange
    end

    local function releaseLights(data)
        local cell = data.Cell or getCell()
        if not cell then return end
        for _, value in pairs(data) do
            if type(value) ~= "boolean" and instanceof(value, "IsoLightSource") then
                cell:removeLamppost(value)
            end
        end
    end

    local function releaseObj(obj)
        local data = store[obj]
        if data and data.Emitter then
            local modData = obj.getModData and obj:getModData()
            local genre = modData and modData.genre
            if genre then data.Emitter:stopSoundByName(tostring(genre)) end
        end
        if data then releaseLights(data) end
        store[obj] = nil
    end

    local function findReplacement(obj)
        local square = obj.getSquare and obj:getSquare()
        local name = LSUtil.getObjSpriteName(obj)
        if not square or name == "none" then return nil end
        local cell = getCell()
        local liveSquare = cell and cell:getGridSquare(square:getX(), square:getY(), square:getZ())
        if not liveSquare then return nil end
        local objects = liveSquare:getObjects()
        for i = 0, objects:size() - 1 do
            local candidate = objects:get(i)
            if candidate ~= obj and LSUtil.getObjSpriteName(candidate) == name then return candidate end
        end
        return nil
    end

    local playbackKeys = {"genre", "OnPlayEMITTER", "OnPlayTime", "Length", "isJukePlaying"}

    local function keepSoundHandle(old, new)
        local oldModData = old.getModData and old:getModData()
        local newModData = new.getModData and new:getModData()
        if not oldModData or not newModData or oldModData.OnPlayEMITTER == nil or newModData.OnPlayEMITTER ~= nil then return end
        for key, value in pairs(oldModData) do
            if newModData[key] == nil then newModData[key] = LSUtil.deepCopy(value) end
        end
        for i = 1, #playbackKeys do
            local key = playbackKeys[i]
            if oldModData[key] ~= nil then newModData[key] = oldModData[key] end
        end
    end

    local function migrate(old, new)
        local oldData = store[old]
        store[old] = nil
        if not oldData then return end
        local newData = store[new]
        if not newData then
            oldData.pruneArmed = nil
            store[new] = oldData
            if oldData.Emitter then keepSoundHandle(old, new) end
            return
        end
        if oldData.Emitter and not newData.Emitter then keepSoundHandle(old, new) end
        local cell = oldData.Cell or getCell()
        for key, value in pairs(oldData) do
            if newData[key] == nil then
                newData[key] = value
            elseif newData[key] ~= value and type(value) ~= "boolean" then
                if key == "Emitter" then
                    local modData = old.getModData and old:getModData()
                    local genre = modData and modData.genre
                    if genre then value:stopSoundByName(tostring(genre)) end
                elseif cell and instanceof(value, "IsoLightSource") then
                    cell:removeLamppost(value)
                end
            end
        end
        newData.pruneArmed = nil
    end

    local function canRelease(obj, player)
        if isLive(obj) or not isFar(obj, player) then return false end
        local data = get(obj)
        if not data.pruneArmed then
            data.pruneArmed = true
            return false
        end
        return true
    end

    local function pruneList(objList, player)
        if not objList then return end
        for i = #objList, 1, -1 do
            local obj = objList[i]
            local replacement = obj and not isLive(obj) and findReplacement(obj)
            if replacement then
                migrate(obj, replacement)
                local listed = false
                for n = 1, #objList do
                    if objList[n] == replacement then listed = true; break end
                end
                if listed then
                    table.remove(objList, i)
                else
                    objList[i] = replacement
                end
            elseif not obj then
                table.remove(objList, i)
            elseif canRelease(obj, player) then
                releaseObj(obj)
                table.remove(objList, i)
            elseif store[obj] and store[obj].pruneArmed and isLive(obj) then
                store[obj].pruneArmed = nil
            end
        end
        local stale = {}
        for obj, _ in pairs(store) do
            if not isLive(obj) and isFar(obj, player) then
                local listed = false
                for n = 1, #objList do
                    if objList[n] == obj then listed = true; break end
                end
                if not listed then table.insert(stale, obj) end
            end
        end
        for n = 1, #stale do
            releaseObj(stale[n])
        end
    end
    -- ===== end copy =====

    RuntimeData.get = get
    RuntimeData.peek = peek
    RuntimeData.isLive = isLive
    RuntimeData.pruneList = pruneList
    log("applied nil-safe isFar to LifestyleHobbies RuntimeData (temporary; auto-off when upstream is fixed)")
end

apply()
