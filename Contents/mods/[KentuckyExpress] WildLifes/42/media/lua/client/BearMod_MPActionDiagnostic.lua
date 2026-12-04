require "BearMod_ClientPerf"
-- Temporary read-only MP investigation. Enable Sandbox BearMod.DebugLogging.
require "BearMod_Config"
BearMod.MPActionDiagnostic = BearMod.MPActionDiagnostic or {}
local D = BearMod.MPActionDiagnostic
local seen = setmetatable({}, { __mode = "k" })
local nextScan, cursor, nextShot = 0, 0, 0
local disabledReads = {}
local staggerWindows = setmetatable({}, { __mode = "k" })
local motionSamples = setmetatable({}, { __mode = "k" })
local attackTrackWindows = setmetatable({}, { __mode = "k" })

local function enabled()
    return isClient() and BearMod.isDebug("RENDER")
end

local function playbackEnabled()
    return not isServer() and BearMod.isDebug("RENDER")
end

-- Use only exposed IsoAnimal/IsoGameCharacter scalar getters. ActionContext,
-- ActionGroup and AdvancedAnimator are NOT safe Lua-indexable objects here.
-- Protect method LOOKUP as well as invocation; pcall(fn, ...) is too late if
-- evaluating object[method] itself raises. Do not retry a failed getter.
local function read(object, method, ...)
    if object == nil then return nil end
    if disabledReads[method] then return disabledReads[method] end
    local args, count = {...}, select("#", ...)
    local ok, value = pcall(function()
        local fn = object[method]
        if not fn then return "unavailable:" .. method end
        return fn(object, unpack(args, 1, count))
    end)
    if not ok then
        disabledReads[method] = "read_error:" .. method
        return disabledReads[method]
    end
    return value
end

local function isBear(animal)
    local kind = read(animal, "getAnimalType")
    return kind == "bearmale" or kind == "bearfemale" or kind == "bearcub"
end

function D.snapshot(animal, phase, extra)
    if not enabled() or not isBear(animal) then return end
    local now = getTimestampMs()
    local native = read(animal, "getCurrentStateName")
    -- Public IsoGameCharacter wrapper checks both context and root for null.
    -- Unlike getActionStateName(), it does NOT substitute the default state.
    local root = read(animal, "getCurrentActionContextStateName")
    if root == "" then root = "empty" end
    local localOwner = read(animal, "isLocal")
    local md = animal:getModData()
    local stagger = read(animal, "getVariableBoolean", "BearModHitStagger") == true
    -- Native ActionContext names are not the selected Bear37 animation node.
    -- Observe engine inputs and displacement without changing movement/state.
    local moving = read(animal, "getVariableBoolean", "bMoving")
    local pathfind = read(animal, "getVariableBoolean", "bPathfind")
    local hasHit = read(animal, "getVariableBoolean", "hasHitReaction")
    local attacking = read(animal, "getVariableBoolean", "isAnimalAttacking")
    local eating = read(animal, "getVariableBoolean", "isAnimalEating")
    local window = staggerWindows[animal]
    if stagger and not window then
        window = { at = now, x = animal:getX(), y = animal:getY(), maxDrift = 0 }
        staggerWindows[animal] = window
    end
    local drift, age = 0, 0
    if window then
        local dx, dy = animal:getX() - window.x, animal:getY() - window.y
        drift = math.sqrt(dx * dx + dy * dy)
        age = now - window.at
        window.maxDrift = math.max(window.maxDrift, drift)
    end
    -- Keep native FSM and the public ActionContext state-name wrapper separate.
    local signature = " root=" .. tostring(root) .. " group=unavailable_lua"
        .. " native=" .. tostring(native) .. " localOwner=" .. tostring(localOwner)
        .. " token=" .. tostring(md.BearModNetworkToken)
        .. " epoch=" .. tostring(md.BearModNetworkEpoch)
        .. " stagger=" .. tostring(stagger)
        .. " engineMoving=" .. tostring(moving)
        .. " enginePathfind=" .. tostring(pathfind)
        .. " hasHit=" .. tostring(hasHit)
        .. " engineAttacking=" .. tostring(attacking)
        .. " engineEating=" .. tostring(eating)
    local old = seen[animal]
    if phase == "poll" then
        local interval = (stagger or (old and old.stagger)) and 100 or 1000
        if old and (old.signature == signature or now - old.at < interval) then return end
        phase = old and "changed" or "first_observed"
    end
    seen[animal] = { signature = signature, at = now, stagger = stagger }
    print("BMACTION_DIAG version=7 hitVisual=rest phase=" .. phase .. " ms=" .. tostring(now)
        .. " animal=" .. tostring(read(animal, "getAnimalID"))
        .. " online=" .. tostring(read(animal, "getOnlineID"))
        .. signature .. " pos=" .. string.format("%.2f,%.2f", animal:getX(), animal:getY())
        .. " walk=" .. tostring(read(animal, "getVariableBoolean", "bearWalk"))
        .. " chase=" .. tostring(read(animal, "getVariableBoolean", "bearChase"))
        .. " hold=" .. tostring(read(animal, "getVariableBoolean", "bearHold"))
        .. " recovery=" .. tostring(read(animal, "getVariableBoolean", "bearRecovery"))
        .. " staggerAgeMs=" .. tostring(age)
        .. " staggerDrift=" .. string.format("%.3f", drift)
        .. " staggerMaxDrift=" .. string.format("%.3f", window and window.maxDrift or 0)
        .. " " .. (extra or ""))
    if not stagger then staggerWindows[animal] = nil end
end

-- Real-time sampled render displacement, NOT simulation speed or selected clip.
-- Only public scalar inputs: root state alone cannot identify the active clip.
function D.motion(animal, now, mode, sequence, packetAge, correction, fx, fy, committed)
    if not enabled() then return end
    local old = motionSamples[animal]
    if old and now - old.at < 1000 then return end
    local x, y = animal:getX(), animal:getY()
    motionSamples[animal] = { at = now, x = x, y = y }
    if not old then return end
    local dx, dy = x - old.x, y - old.y
    local distance = math.sqrt(dx * dx + dy * dy)
    local facingLength = math.sqrt((fx or 0)^2 + (fy or 0)^2)
    local dot = -2 -- undefined while stationary / no facing
    if distance > 0.01 and facingLength > 0.001 then
        dot = (dx * fx + dy * fy) / (distance * facingLength)
    end
    print(string.format(
        "BMMOTION version=1 online=%s seq=%s mode=%s root=%s pos=%.3f,%.3f windowMs=%d renderTilesPerRealSec=%.3f facingDot=%.3f facing=%.3f,%.3f attackFacing=%s packetAgeMs=%d correction=%.3f chase=%s walk=%s animalRunning=%s animalSpeed=%s stagger=%s clip=not_observed",
        tostring(read(animal, "getOnlineID")), tostring(sequence), tostring(mode),
        tostring(read(animal, "getCurrentActionContextStateName")), x, y, now-old.at,
        distance * 1000 / math.max(1, now-old.at), dot, fx or 0, fy or 0,
        tostring(committed), packetAge, correction,
        tostring(read(animal, "getVariableBoolean", "bearChase")),
        tostring(read(animal, "getVariableBoolean", "bearWalk")),
        tostring(read(animal, "getVariableBoolean", "animalRunning")),
        tostring(read(animal, "getVariableString", "animalSpeed")),
        tostring(read(animal, "getVariableBoolean", "BearModHitStagger"))))
end

-- Public IsoGameCharacter scalar wrappers, not AnimationTrack userdata access.
-- Diagnostic only: no track mutation and no effect on damage or movement.
function D.attackTracks(animal, now)
    if not playbackEnabled() or not isBear(animal) then return end
    local run = read(animal, "getVariableBoolean", "bearAttackRun") == true
    local stand = read(animal, "getVariableBoolean", "bearAttackStand") == true
    local turn = read(animal, "getVariableBoolean", "bearAttackTurn") == true
    local sneak = read(animal, "getVariableBoolean", "bearSneak") == true
    local sneakWalk = read(animal, "getVariableBoolean", "BearModSneakWalking") == true
    local window = attackTrackWindows[animal]
    if run or stand or turn or sneak then
        window = window or { nextAt = 0, samples = 0 }
        window.untilAt = now + 1500
        attackTrackWindows[animal] = window
    end
    if not window then return end
    if now > window.untilAt then attackTrackWindows[animal] = nil; return end
    if now < window.nextAt then return end
    window.nextAt = now + 100
    local tracks = {}
    local trackTimes = {}
    local signature = {}
    for layer = 0, 1 do
        for index = 0, 3 do
            local name = read(animal, "dbgGetAnimTrackName", layer, index)
            if name == "" or name == nil then break end
            if tostring(name):find("unavailable:", 1, true)
                    or tostring(name):find("read_error:", 1, true) then
                tracks[#tracks+1] = tostring(name)
                break
            end
            local key = tostring(layer) .. ":" .. tostring(index) .. ":" .. tostring(name)
            local time = read(animal, "dbgGetAnimTrackTime", layer, index)
            local prior = window.trackTimes and window.trackTimes[key]
            trackTimes[key] = tonumber(time)
            signature[#signature+1] = key
            tracks[#tracks+1] = key
                .. "@" .. tostring(time)
                .. "/w=" .. tostring(read(animal, "dbgGetAnimTrackWeight", layer, index))
                .. "/timeBack=" .. tostring(prior ~= nil and tonumber(time) ~= nil and tonumber(time) < prior - 0.02)
        end
    end
    local id = read(animal, "getAnimalID")
    local ai = BearMod.AI and BearMod.AI[id]
    local strike = BearMod.Attacks and BearMod.Attacks[id]
    local simNow = BearMod.Clock and BearMod.Clock.now and BearMod.Clock.now()
    local x, y = animal:getX(), animal:getY()
    local dx, dy = x - (window.x or x), y - (window.y or y)
    local elapsed = window.at and now - window.at or 0
    local sig = table.concat(signature, "|")
    window.samples = window.samples + 1
    print("BMATTACKTRACK v=2 ms=" .. tostring(now)
        .. " animal=" .. tostring(id) .. " sample=" .. tostring(window.samples)
        .. " online=" .. tostring(read(animal, "getOnlineID"))
        .. " root=" .. tostring(read(animal, "getCurrentActionContextStateName"))
        .. " run=" .. tostring(run) .. " stand=" .. tostring(stand) .. " turn=" .. tostring(turn)
        .. " sneak=" .. tostring(sneak) .. " sneakWalk=" .. tostring(sneakWalk)
        .. " hold=" .. tostring(read(animal, "getVariableBoolean", "bearHold"))
        .. " sneakSpeed=" .. tostring(read(animal, "getVariableString", "BearModSneakWalkSpeed"))
        .. " telegraphSpeed=" .. tostring(read(animal, "getVariableString", "BearModTelegraphSpeed"))
        .. " ai=" .. tostring(ai and ai.state or "remote_unavailable")
        .. " pattern=" .. tostring(ai and ai.closePattern)
        .. " runApproach=" .. tostring(ai and ai.shortRushApproachUntil ~= nil)
        .. " strike=" .. tostring(strike ~= nil) .. " resolved=" .. tostring(strike and strike.hit)
        .. " simMs=" .. tostring(simNow)
        .. " hitInMs=" .. tostring(strike and simNow and strike.hitAt - simNow)
        .. " endInMs=" .. tostring(strike and simNow and strike.clearAt - simNow)
        .. " shortRush=" .. tostring(strike and strike.shortRush)
        .. " heading=" .. tostring(strike and strike.dirX or ai and ai.dirX)
        .. "," .. tostring(strike and strike.dirY or ai and ai.dirY)
        .. " turnRadians=" .. tostring(ai and ai.turnRadians)
        .. string.format(" pos=%.3f,%.3f delta=%.3f,%.3f sampleMs=%d", x, y, dx, dy, elapsed)
        .. " trackSetChanged=" .. tostring(window.signature ~= nil and window.signature ~= sig)
        .. " moving=" .. tostring(read(animal, "getVariableBoolean", "bMoving"))
        .. " chase=" .. tostring(read(animal, "getVariableBoolean", "bearChase"))
        .. " tracks=" .. table.concat(tracks, "|"))
    window.x, window.y, window.at = x, y, now
    window.signature, window.trackTimes = sig, trackTimes
end

local function poll()
    if not playbackEnabled() then return end
    local now = getTimestampMs()
    if now < nextScan then return end
    nextScan = now + 100
    local cell = getCell()
    local animals = cell and cell:getAnimals()
    if not animals or animals:size() == 0 then cursor = 0; return end
    -- Bounded rotating scan; weak keys do not retain removed animals.
    local count = animals:size()
    for i = 1, math.min(count, 128) do
        cursor = cursor % count
        D.snapshot(animals:get(cursor), "poll")
        D.attackTracks(animals:get(cursor), now)
        cursor = cursor + 1
    end
end

local function beforeSwing(player, weapon)
    if not enabled() or not player or not player:isLocalPlayer()
        or not weapon or not weapon:isRanged() then return end
    local now = getTimestampMs()
    if now < nextShot then return end
    nextShot = now + 250
    local animals = getCell() and getCell():getAnimals()
    if not animals then return end
    local candidates = {}
    for i = 0, animals:size() - 1 do
        local animal = animals:get(i)
        if isBear(animal) then
            local dx, dy = animal:getX() - player:getX(), animal:getY() - player:getY()
            local dist2 = dx * dx + dy * dy
            if dist2 <= 3600 then candidates[#candidates + 1] = { animal = animal, dist2 = dist2 } end
        end
    end
    table.sort(candidates, function(a, b) return a.dist2 < b.dist2 end)
    print("BMACTION_DIAG phase=swing ms=" .. tostring(now)
        .. " shooter=" .. tostring(player:getOnlineID())
        .. " weapon=" .. tostring(weapon:getFullType()) .. " nearby=" .. tostring(#candidates))
    for i = 1, math.min(#candidates, 8) do
        D.snapshot(candidates[i].animal, "pre_swing",
            "distance=" .. string.format("%.2f", math.sqrt(candidates[i].dist2)))
    end
end

-- Native SwipeStatePlayer enter emits this before its later collision event.
-- Nearby bears are diagnostic candidates, not a claim about the actual hit target.
Events.OnTick.Add(BearMod.ClientPerf.wrap("BearMod_MPActionDiagnostic.OnTick.poll", poll))
Events.OnWeaponSwing.Add(BearMod.ClientPerf.wrap("BearMod_MPActionDiagnostic.OnWeaponSwing.beforeSwing", beforeSwing))
