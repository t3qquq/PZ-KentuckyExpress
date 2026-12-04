--***********************************************************************
-- Railroader / RR_Sound  -- engine-sound adapter (Task 1.E)
--
-- Each spawned loco gets ONE world free-emitter (getWorld():getFreeEmitter),
-- which we OWN and reposition to the loco every tick. Multiple looped handles
-- ride on it (idle + run1..4 + wheel + brake apply/squeal), each with its own
-- volume/pitch set per tick from the drive state; one-shots (start/stop, clacks,
-- horn, brake release, compressor) are fired as needed.
--
-- Why a world emitter and not animal:getEmitter(): the character emitter has NO
-- playSoundLooped and its setPitch/setVolume fan out to all sub-emitters
-- (vocals/footsteps/extra) -- verified in decompiled B42. The world emitter gives
-- code-controlled loops with independent per-handle mixing. Cost: we setPos()
-- each tick (we already compute e.lastPose) and return the emitter on removal.
--
-- MP NETWORK NOTE (verified in decompiled B42, FMODSoundEmitter.playSound/
-- playSoundLooped): on a client, playSound()/playSoundLooped() ALSO emit a
-- PlaySoundPacket (emitter parent = moving object) or PlayWorldSoundPacket
-- (world free-emitter), which the server relays to EVERY OTHER client -- the
-- sender excluded. So a sound "played once per client" is heard N times per
-- listener (once local + once per other client's relay): the stacked, slightly
-- desynced duplicates drown out every other audio channel near the loco, and a
-- single event (e.g. an engine-stop on record teardown) rings out on ALL
-- clients. playSoundImpl()/playSoundLoopedImpl() queue the same FMOD playback
-- WITHOUT any network packet (the same local-only path reference mods use for
-- "transmit=false" sounds). Every playback below therefore goes through the
-- local-only helpers; events that must be heard by everyone are driven by the
-- server-authoritative state stream / event packets instead of client relays.
--
-- Pure mixing math lives in shared/RR_SoundConfig.lua (unit-tested). This file is
-- only the engine glue. All engine calls are pcall-wrapped (same defensive style
-- as the rest of the client layer) so a missing sound never aborts the tick.
--
-- Extra keys: Q = horn (tap), B = bell (toggle). Act on the loco you're driving
-- (RR_Ride.current) or, if none, the first spawned loco.
--***********************************************************************

print("[Railroader] RR_Sound.lua: loading...")
require("Railroader/RR_SoundConfig")
require("Railroader/RR_Bridges")
local Cfg = RR and RR.SoundConfig
-- The TABLE is cached, its CONTENTS are not read until they are needed: a session
-- edits `RR.Bridges.SPANS`, `.enabled` and `.C.*` live from the console, and those
-- are fields on this same table, so a live change is seen on the next tick. (Only
-- replacing RR.Bridges wholesale would be missed, and nothing does that.)
local Bridges = RR and RR.Bridges

local Sound = {}

-- EMITTERS WE ARE HOLDING RIGHT NOW (audit for defect (H), 2026-08-17). One per
-- locomotive record and no more. Kept as a counter rather than derived, so the watchdog
-- below costs one integer compare instead of a walk, and so a record that is dropped
-- WITHOUT onRemove shows up as a mismatch rather than vanishing from the arithmetic.
Sound.emitters = 0
Sound.carEmitters = 0   -- the cars' roll emitters (carUpdate): NOT in leakWatch's count, which is one per record
local leakWarned = false
-- FORWARD DECLARATION, and it is load-bearing: Sound.update calls this and is defined
-- ABOVE the definition. A Lua closure only captures a local already in scope, so without
-- this line the call site would compile as a GLOBAL lookup and be nil at run time -- the
-- same trap RR_MP's warnTick documents.
local leakWatch

--------------------------------------------------------------------------
-- Small guarded emitter helpers (handle may be nil/0 if a sound failed to load).
--------------------------------------------------------------------------
-- A HANDLE OF 0 IS A FAILURE, AND IN LUA IT IS ALSO `true`. That sentence is the whole
-- of a defect found on 2026-09-03: the bridge deck layer was completely silent in game,
-- and the reason was not the clip, the script row or the mix -- it was that
-- `playSoundLoopedImpl` returns **0** when the name resolves to no GameSound (the engine
-- logs `null sound passed to SoundEmitter.playSoundImpl` and hands back nothing), while
-- every call site here stored the result and tested it with `if h then`. Zero is truthy
-- in Lua, so a loop that never started was recorded as playing: the volume was written
-- to a handle that does not exist, the start was never retried, and nothing anywhere
-- said a word. Every other loop in this file was one unregistered name away from the
-- same silence.
--
-- The likeliest reason a name resolves to nothing is worth knowing before reaching for
-- the decompiler: `media/scripts/*.txt` is parsed when the GAME BOOTS, not when a save
-- is loaded, so a NEWLY ADDED `sound{}` row needs a full restart. Reloading a save runs
-- the new Lua against the old script table, which is exactly what a missing clip looks
-- like from the inside.
local warnedClip = {}
local function started(h, name)
    if h == nil or h == 0 then
        if name and not warnedClip[name] then
            warnedClip[name] = true
            print("[Railroader] RR_Sound: the clip `" .. tostring(name) .. "` did NOT start"
                  .. " -- the engine resolved that name to no sound at all. Check console.txt"
                  .. " for `null sound passed to SoundEmitter.playSoundImpl`. If this row was"
                  .. " only just added to media/scripts/railroader_sounds.txt, RESTART THE GAME:"
                  .. " scripts are parsed at boot, and loading a save does not re-read them.")
        end
        return nil
    end
    return h
end

local function playLooped(em, name)
    local h = nil
    -- Local-only loop start: playSoundLoopedImpl() queues the loop without the
    -- PlayWorldSoundPacket one-shot relay (10 loops per spawned loco record used
    -- to make every other client burst engine/wheel/brake clips at the loco).
    -- Fall back to playSoundLooped if the *Impl binding is missing (audible
    -- beats silent; the relay is then one transient one-shot per loop start).
    local ok = pcall(function() h = em:playSoundLoopedImpl(name) end)
    if not ok or h == nil or h == 0 then
        h = nil
        pcall(function() h = em:playSoundLooped(name) end)
    end
    return started(h, name)
end
local function playOnce(em, name, vol)
    -- Local-only one-shot: playSoundImpl() does NOT emit PlaySound/
    -- PlayWorldSound packets (the 3-arg form is proven in the WaterPump +
    -- Lifestyle reference mods; the 2-arg form is the same abstract method).
    -- Every client computes its own copy from the same server-authoritative
    -- state, so a relayed duplicate would stack -- the sound-overlap bug.
    local h = nil
    local ok = pcall(function() h = em:playSoundImpl(name, false, nil) end)
    if not ok or h == nil then
        h = nil
        local ok2 = pcall(function() h = em:playSoundImpl(name, nil) end)
        if not ok2 or h == nil then
            pcall(function() h = em:playSound(name) end)
        end
    end
    -- The player's master volume (Task 2.O) rides on every one-shot. A one-shot with no
    -- level of its own plays at the engine's default, i.e. 1, so it is only written when
    -- the slider is off 100 % -- at the default nothing about the shipped path changes.
    local g = Cfg.userGain("master")
    if vol == nil and g ~= 1 then vol = 1 end
    if vol and h and h ~= 0 then pcall(function() em:setVolume(h, vol * g) end) end
end
-- ...and on every loop level. THIS AND playOnce ARE THE FUNNEL (SOUND_DESIGN §5c): every
-- layer of the mix passes through one of the two, so one multiplier here covers them all.
local function setVol(em, h, v)
    if h and h ~= 0 then pcall(function() em:setVolume(h, v * Cfg.userGain("master")) end) end
end
-- dieselGain(): the player's diesel slider (Task 2.O). Master is applied by the funnel.
local function dieselGain()
    return Cfg.userGain("diesel")
end
local function setPitch(em, h, p)
    if h and h ~= 0 then pcall(function() em:setPitch(h, p) end) end
end
-- Move `cur` toward `tgt` at a rate that spans the full 0..1 range in `tau` seconds
-- (linear). Used for the start-sequence crossfades + the engine-layer swell.
local function approach(cur, tgt, tau, dt)
    cur = cur or 0
    local step = (dt or 0) / math.max(tau or 0.2, 1e-3)
    if cur < tgt then return math.min(tgt, cur + step)
    elseif cur > tgt then return math.max(tgt, cur - step)
    else return cur end
end

--------------------------------------------------------------------------
-- onSpawn(e): allocate the emitter, start the continuous loops (engine + wheel +
-- brake, all at volume 0 until update() sets them), fire the start one-shot.
--------------------------------------------------------------------------
function Sound.onSpawn(e)
    if not Cfg or not e or not e.animal then return end
    -- ALREADY HAS ONE: refuse, loudly (audit for defect (H), 2026-08-17).
    --
    -- Nothing in the tree does this today -- RR_MPClient checks `not e.snd` and the two
    -- RR_TrainEntity paths are behind `TrainEntity.adopted[id]` -- but the invariant was
    -- living in three callers instead of in the function that owns the resource, and the
    -- cost of one of them forgetting is not a duplicate sound: it is a LEAKED EMITTER
    -- carrying ten playing loops. The world cannot run out of emitters (IsoWorld
    -- .getFreeEmitter allocates a new FMODSoundEmitter when the pool is empty), so a leak
    -- does not fail loudly -- it quietly consumes FMOD channels until nothing anywhere in
    -- the game can start a sound. Which is exactly the shape of the (H) report, whoever
    -- turns out to have caused it.
    if e.snd then
        print("[Railroader] RR_Sound: onSpawn called on a record that already has an"
              .. " emitter -- refusing (this would leak it, ten loops and all).")
        return
    end
    local em = nil
    pcall(function()
        local x, y, z = e.animal:getX(), e.animal:getY(), e.animal:getZ()
        em = getWorld():getFreeEmitter(x, y, z)
        getWorld():takeOwnershipOfEmitter(em)   -- persist across ticks (don't let world recycle it)
    end)
    if not em then print("[Railroader] RR_Sound: could not get a free emitter"); return end

    local snd = {
        emitter       = em,
        engineIdle    = playLooped(em, Cfg.names.engineIdle),
        engineRun     = {},
        wheel         = playLooped(em, Cfg.names.wheelRoll),
        brakeApply    = playLooped(em, Cfg.names.brakeApply),
        brakeSqueal   = playLooped(em, Cfg.names.brakeSqueal),
        bell          = nil,
        bellOn        = false,
        axleIdx       = {},          -- per-axle last rail-joint index (filled on first update)
        axleOnB       = {},          -- per-axle "over a bridge" (Task 2.P; Schmitt-triggered)
        bridgeFrac    = 0,           -- fraction of axles aboard (impacts + the report)
        bridgeGate    = 0,           -- 0/1 eased over GATE_TIME: the mix is hard on/off
        bridgeEdges   = 0,           -- abutment impacts fired, for bridgeReport()
        underT        = 0,           -- s since the last steel ring under a clack (rate cap)
        compTimer     = 0,
        prevBrake     = 0,
    }
    for i, nm in ipairs(Cfg.names.engineRun) do
        snd.engineRun[i] = playLooped(em, nm)
    end

    e.snd = snd
    Sound.emitters = Sound.emitters + 1
    -- Engine-start mechanic: a spawned loco is COLD. Do NOT fire the start one-shot
    -- or an idle here -- update() keeps every engine layer silent until e.engine is
    -- running (the driver cranks it with W). The idle/run loops exist at volume 0.
    Sound.update(e, 0)                    -- set initial mix (all engine layers silent while off)
end

--------------------------------------------------------------------------
-- engineRunning(e): is the prime mover turning? Horn and bell are AIR devices on a
-- GP7 -- the compressor that feeds them hangs off the diesel -- so a dead engine
-- means a dead horn and a dead bell. (Coarse model: we don't track reservoir
-- pressure, we just require the engine.) A record with no e.engine at all is legacy
-- always-on, same convention as the audio mix below. FAILS CLOSED: a record
-- with no engine state is treated as OFF, never as "legacy always-on" -- the
-- nil-engine branch was a phantom-engine source (an MP record whose engine
-- field had not arrived yet would hum the idle/run loops on an OFF loco).
--------------------------------------------------------------------------
local function engineRunning(e)
    return (e ~= nil) and (e.engine ~= nil) and (e.engine.running == true)
end

--------------------------------------------------------------------------
-- rangeOn(): should our OWN linear distance falloff be applied on top of
-- FMOD's 3D attenuation?
--
-- MULTIPLAYER NEEDS IT. Every client computes its own copy of the mix from the
-- server's state stream, and the horn path uses the gain as a GATE
-- (hornOnLocomotive returns without starting a loop at all beyond RANGE_HORN),
-- so without it a client would spin loops up for every locomotive on the map.
--
-- SOLO DOES NOT, AND TURNING IT ON THERE IS A RE-MIX RATHER THAN A FIX. The
-- emitter is positioned every tick and FMOD already attenuates it; a second,
-- linear falloff on top is double attenuation, and it would quietly re-voice
-- the sound pass the owner signed off in game on 2026-08-01 (every notch, the
-- horn, the bell) for anyone standing off the locomotive rather than sitting in
-- her. That is the `brakeMix` decision again (MP merge log, M1): a sound-design
-- opinion with no multiplayer reason behind it in this mode, so it is the
-- owner's to make and not the netcode's.
--
-- Hence "auto": on with the netcode, off in solo. Nothing about the MP path
-- changes; nothing about the shipped solo mix changes. Live-tunable, so the two
-- can be A/B'd from the console without a restart:
--   RR.Sound.DISTANCE_GAIN = true | false | nil (nil = auto)
--------------------------------------------------------------------------
Sound.DISTANCE_GAIN = nil
function Sound.rangeOn()
    if Sound.DISTANCE_GAIN ~= nil then return Sound.DISTANCE_GAIN and true or false end
    return (RR ~= nil) and (RR.MPClient ~= nil)   -- guarded like Cfg above: this runs per tick
end

-- sayBad: the vanilla "you can't do that" channel -- a red halo over the driver's
-- head. Same call RR_Ride uses to refuse an unlicensed cab; getText returns the KEY
-- when a translation is missing, so fall back to plain text.
local function sayBad(key, fallback)
    local p = getPlayer()
    if not p then return end
    pcall(function()
        local txt = getText(key)
        if not txt or txt == "" or txt == key then txt = fallback end
        HaloTextHelper.addBadText(p, txt)
    end)
end

--------------------------------------------------------------------------
-- THE CARS ROLL TOO (owner, 2026-10-25, after a server run: riding in the last car he
-- heard "almost nothing but the world -- neither the wheel clacks nor the roll").
--
-- Every layer of this file lives on the LOCOMOTIVE's emitter, at her body or at her
-- seated driver. A car is a train-length behind her -- up to ~85 tiles (MAX_REACH) --
-- and in multiplayer rangeOn's ambient class falls to silence at 50, so a man in the
-- last car was out of earshot of his own train. Physically every unit's wheels make the
-- noise; what a listener hears loudest is the car he stands in or beside.
--
-- So ONE more emitter per record, carrying the roll and the rail-joint clatter of the
-- car NEAREST THE LISTENER: the car he is aboard (RR_CarInteriorClient.cur -- a deck, a
-- caboose's cabin, riding pinned), else the nearest car within CAR_SOUND_RANGE, unless
-- he stands nearer HER than any car (her own roll already covers him, and two beds there
-- would just be louder). Aboard, the emitter sits AT HIM -- the cab's rule above and for
-- the same reason (a body-centre emitter would orbit him round every corner); beside
-- the train, on the car's centre.
--
-- Not counted in Sound.emitters (leakWatch holds that to one per record); its own count
-- is Sound.carEmitters and onRemove returns it. Knob RR.Sound.CAR_SOUND = false.
--
-- THE BRIDGE AND THE BRAKES TOO (owner, the same day: "звук моста у вагонов тоже должен
-- быть, как и тормоз"). The bridge is hers, rule for rule -- per AXLE, one abutment impact
-- each, the deck loop hard on/off with the roll ducked under it (bridgeMix with no engine
-- to replace) and the dull steel ring under the clacks -- measured on the car's own four
-- axles. The brakes are the PROTOTYPE's (RR_SoundConfig.carBrakeMix): no lasting hiss at a
-- car (that is her cab valve), a short quick-service puff once per application, the shoes
-- scraping on the move and squealing near a stand, and the release -- each car exhausting
-- its own cylinder -- arriving CAR_RELEASE_STEP later per car from her, the wave down the
-- train. A car whose listener changes starts its axles from where they are, silently, so
-- walking along a train over a bridge fires no phantom impacts.
--------------------------------------------------------------------------
Sound.CAR_SOUND = true

local function carListenUnit(e, p)
    local units = e and e.units
    if not (units and #units > 1 and p) then return nil end
    local B = RR.Body
    if not (B and B.trainPose and B.headIndex) then return nil end
    local hi = B.headIndex(e)
    local px, py = p:getX(), p:getY()
    local Cl = RR.CarInteriorClient
    local cur = Cl and Cl.cur
    local curId = cur and cur.id
    local bi, bu, bp, bd2 = nil, nil, nil, nil
    for i = 1, #units do
        if i ~= hi then
            local u = units[i]
            local pose = u and B.trainPose(e, i)
            if pose and pose.x then
                if curId ~= nil and u.id == curId then return i, u, pose, true end
                local dx, dy = pose.x - px, pose.y - py
                local d2 = dx * dx + dy * dy
                if bd2 == nil or d2 < bd2 then bi, bu, bp, bd2 = i, u, pose, d2 end
            end
        end
    end
    if not bi then return nil end
    local R = Cfg.CAR_SOUND_RANGE or 40
    if bd2 > R * R then return nil end
    local hp = B.trainPose(e, hi)
    if hp and hp.x then
        local dx, dy = hp.x - px, hp.y - py
        if dx * dx + dy * dy <= bd2 then return nil end
    end
    return bi, bu, bp, false
end

local function carSilence(cem, snd)
    if snd.carWheel then setVol(cem, snd.carWheel, 0) end
    if snd.carDrag then setVol(cem, snd.carDrag, 0) end
    if snd.carBrakeSqueal then setVol(cem, snd.carBrakeSqueal, 0) end
    if snd.carRumble then
        pcall(function() cem:stopSound(snd.carRumble) end)
        snd.carRumble = nil
    end
end

local function pickClack()
    local names = Cfg.names.clacks
    local pick = 1
    pcall(function() pick = ZombRand(#names) + 1 end)
    if pick < 1 or pick > #names then pick = 1 end
    return names[pick]
end

local function carUpdate(e, snd, speed, dt, brakeLvl)
    local p = getPlayer()
    local i, u, pose, aboard = nil, nil, nil, false
    if Sound.CAR_SOUND ~= false and Cfg.carClackOffsets then
        i, u, pose, aboard = carListenUnit(e, p)
    end
    local cem = snd.carEm
    if not i then
        if cem then carSilence(cem, snd) end
        snd.carUnit, snd.carIdx, snd.carAxOn, snd.carAboard = nil, nil, nil, false
        snd.carPrevBrake, snd.carBridgeGate, snd.carReleaseT, snd.carPuffed = 0, 0, nil, false
        if cem then pcall(function() cem:tick() end) end
        return
    end
    if not cem then
        pcall(function()
            cem = getWorld():getFreeEmitter(pose.x, pose.y, pose.z or 0)
            getWorld():takeOwnershipOfEmitter(cem)
        end)
        if not cem then return end
        snd.carEm = cem
        snd.carWheel       = playLooped(cem, Cfg.names.wheelRoll)
        snd.carDrag        = playLooped(cem, Cfg.names.carShoeDrag)
        snd.carBrakeSqueal = playLooped(cem, Cfg.names.brakeSqueal)
        Sound.carEmitters = Sound.carEmitters + 1
    end
    if aboard and p then
        pcall(function() cem:setPos(p:getX(), p:getY(), p:getZ()) end)
    else
        pcall(function() cem:setPos(pose.x, pose.y, pose.z or 0) end)
    end
    local g, gB = 1, 1
    if not aboard and Sound.rangeOn() and p then
        local dx, dy = p:getX() - pose.x, p:getY() - pose.y
        local dist = math.sqrt(dx * dx + dy * dy)
        g  = Cfg.distanceGain(dist, Cfg.RANGE_AMBIENT)
        gB = Cfg.distanceGain(dist, Cfg.RANGE_BRAKE)
    end

    -- A new car under the listener: its own wheels, its joints and its axles start from
    -- where they are, silently (no burst of clacks, no phantom abutment impacts).
    if snd.carUnit ~= u.id then
        snd.carUnit = u.id
        snd.carIdx = {}
        snd.carAxOn = nil
        local hw = (RR.Consist and RR.Consist.halfWheelbase and RR.Consist.halfWheelbase(u, 4)) or 4
        snd.carOffs = Cfg.carClackOffsets(hw)
        snd.carAxles = Cfg.carAxles(hw)
    end
    snd.carAboard = aboard

    -- THE BRIDGE: her rule on the car's own four axles.
    local onList = snd.carAxOn
    local fresh = (onList == nil)
    if fresh then onList = {}; snd.carAxOn = onList end
    local nOn, total = 0, 0
    if Bridges and Bridges.enabled and Bridges.count() > 0 then
        local axles = snd.carAxles
        total = #axles
        for k = 1, total do
            local ax, ay = Bridges.pointAt(pose, axles[k])
            local was = (onList[k] == true)
            local now = Bridges.axleOn(was, ax, ay)
            onList[k] = now
            if now then nOn = nOn + 1 end
            if now ~= was and not fresh then
                local layers = Cfg.bridgeEdgeLayers(speed, pickClack())
                for li = 1, #layers do
                    playOnce(cem, layers[li].name, layers[li].volume * g)
                end
                if #layers > 0 then snd.carBridgeEdges = (snd.carBridgeEdges or 0) + 1 end
            end
        end
    else
        for k = 1, #onList do onList[k] = false end
    end
    local frac = (total > 0) and (nOn / total) or 0
    snd.carBridgeGate = approach(snd.carBridgeGate or 0, Cfg.bridgeGate(frac),
                                 Cfg.BRIDGE.GATE_TIME, dt or 0)
    local want = snd.carBridgeGate > 0.001 and Cfg.bridgeMotion(speed) > 0
    if Cfg.names.bridgeRumble then
        if want and not snd.carRumble then
            snd.carRumble = playLooped(cem, Cfg.names.bridgeRumble)
        elseif snd.carRumble and not want then
            pcall(function() cem:stopSound(snd.carRumble) end)
            snd.carRumble = nil
        end
    end
    local subGate = snd.carRumble and snd.carBridgeGate or 0
    -- No engine to replace on a car: the deck noise stands in for the roll alone.
    local wvol, rumbleVol, clackMaster, underMaster =
        Cfg.bridgeMix(snd.carBridgeGate, speed, 0, subGate)
    local scale = (Cfg.CAR_WHEEL_MASTER or 0.85) / math.max(Cfg.WHEEL_MASTER or 1, 1e-6)
    if snd.carWheel then setVol(cem, snd.carWheel, wvol * scale * g) end
    if snd.carRumble then setVol(cem, snd.carRumble, rumbleVol * scale * g) end

    -- THE BRAKES, as the prototype's (see the header): shoes, a puff, a delayed release.
    local bl = brakeLvl or 0
    local drag, squeal = Cfg.carBrakeMix(bl, speed)
    if snd.carDrag then setVol(cem, snd.carDrag, drag * gB) end
    if snd.carBrakeSqueal then setVol(cem, snd.carBrakeSqueal, squeal * gB) end
    if bl > Cfg.BRAKE_APPLY_MIN and not snd.carPuffed then
        snd.carPuffed = true
        playOnce(cem, Cfg.names.carBrakePuff, Cfg.CAR_PUFF_MASTER * gB)
        snd.carPuffs = (snd.carPuffs or 0) + 1
        snd.carReleaseT = nil                        -- applied again before it released
    end
    if (snd.carPrevBrake or 0) > Cfg.BRAKE_RELEASE_EDGE and bl <= Cfg.BRAKE_RELEASE_EDGE then
        local hi = (RR.Body and RR.Body.headIndex and RR.Body.headIndex(e)) or 1
        snd.carReleaseT = Cfg.carReleaseDelay(i - hi)
        snd.carPuffed = false
    end
    snd.carPrevBrake = bl
    if snd.carReleaseT then
        snd.carReleaseT = snd.carReleaseT - (dt or 0)
        if snd.carReleaseT <= 0 then
            snd.carReleaseT = nil
            playOnce(cem, Cfg.names.brakeRelease, (Cfg.CAR_BRAKE_MASTER or 0.8) * gB)
            snd.carReleases = (snd.carReleases or 0) + 1
        end
    end

    -- THE CLATTER: the same floor() logic as hers, over the car's own eight wheels and
    -- its own mileage (her distance less its offset); over a deck louder, with the ring.
    local carClack = clackMaster * (Cfg.CAR_CLACK_MASTER or Cfg.CLACK_MASTER) / math.max(Cfg.CLACK_MASTER, 1e-6)
    snd.carUnderT = (snd.carUnderT or 0) + (dt or 0)
    local d = (e.distance or 0) - (u.offset or 0)
    local moving = math.abs(speed) > Cfg.CLACK_MIN_MPS
    local idx, offs = snd.carIdx, snd.carOffs
    for k = 1, #offs do
        local jidx = math.floor((d + offs[k]) / Cfg.RAIL_LEN)
        if idx[k] == nil then
            idx[k] = jidx
        elseif jidx ~= idx[k] then
            idx[k] = jidx
            if moving then
                playOnce(cem, pickClack(), carClack * g)
                snd.carClacks = (snd.carClacks or 0) + 1
                if underMaster > 0.001 and snd.carUnderT >= Cfg.BRIDGE.UNDER_MIN_INT then
                    snd.carUnderT = 0
                    playOnce(cem, Cfg.names.bridgeEdge, underMaster * g)
                end
            end
        end
    end
    pcall(function() cem:tick() end)
end

-- FORWARD DECLARATION, and it is load-bearing. bellGain is defined ~400 lines below,
-- next to hornGain where it belongs by subject -- but update() calls it, and a local
-- declared later in the chunk is not an upvalue of code compiled earlier: the name
-- resolved to a GLOBAL, i.e. nil, and every tick with the bell ringing threw
-- "Object tried to call nil" out of update() at the bell line. Everything BELOW that
-- line then never ran, which is the whole of "air dies with the diesel" -- so a
-- locomotive whose bell was ringing when she derailed kept her engine layers playing
-- for ever. Found in the second MP evening (2026-08-23): one 26-second bell was 90 %
-- of every player's 3.5 MB console.txt. Do not turn this back into a plain
-- `local function bellGain` down there.
local bellGain

--------------------------------------------------------------------------
-- update(e, dt): reposition the emitter and set every layer's volume/pitch from
-- the current drive state. Called from RR_TrainEntity.onTick after e.lastPose.
--------------------------------------------------------------------------
function Sound.update(e, dt)
    leakWatch()
    local snd = e and e.snd
    if not snd or not snd.emitter then return end
    local em = snd.emitter

    -- Emitter position. When the player is SEATED in THIS loco, place the emitter AT the
    -- listener (the player/camera), not at the body centre. The driver sits at the cab -- a
    -- fixed offset from the body centre -- so as the loco turns, that offset rotates in world
    -- space and a body-centre emitter ORBITS the listener: the mix pans L/R and its volume
    -- swims with the loco's heading (the reported bug). Emitter == listener => distance 0,
    -- always centred and constant no matter how the loco is turned. From OUTSIDE the cab we
    -- keep it on the body so a passer-by hears it correctly positioned.
    local pose   = e.lastPose
    local seated = RR.Ride and RR.Ride.current == e
    if seated then
        local p = getPlayer()
        if p then pcall(function() em:setPos(p:getX(), p:getY(), p:getZ()) end)
        elseif pose then pcall(function() em:setPos(pose.x, pose.y, pose.z) end) end
    elseif pose then
        pcall(function() em:setPos(pose.x, pose.y, pose.z) end)
    end

    -- Simulated sound propagation (doc §7.1): each class falls off linearly to
    -- silence at its range -- ambient 50 / brake 100 / horn 200 tiles. Seated
    -- in the cab the listener IS the source, so distance 0 -> full volume.
    -- OFF IN SOLO BY DEFAULT -- see Sound.rangeOn's header.
    local dist = 0
    if not seated and Sound.rangeOn() then
        local p = getPlayer()
        if p and pose then
            local ddx, ddy = p:getX() - pose.x, p:getY() - pose.y
            dist = math.sqrt(ddx * ddx + ddy * ddy)
        end
    end
    local gA = Cfg.distanceGain(dist, Cfg.RANGE_AMBIENT)
    local gB = Cfg.distanceGain(dist, Cfg.RANGE_BRAKE)
    local gH = Cfg.distanceGain(dist, Cfg.RANGE_HORN)

    local speed    = (e.drive and e.drive.v) or 0
    local notchEff = (e.drive and e.drive.notchEff) or (e.throttle or 0)
    local brakeLvl = (e.drive and e.drive.brakeLevel) or 0

    -- The prime mover's state is needed BEFORE the bridge block below, because on a
    -- bridge the deck layer replaces the diesel and has to know how much it is replacing.
    -- (A cold/off engine keeps every engine layer silent; the starter loop covers
    -- cranking instead. The whole idle/run layer swells IN when the diesel catches and
    -- OUT on shutdown, so it doesn't snap on over the catch "vroom" or cut off dead.)
    local running = engineRunning(e)                        -- nil engine = OFF (fails closed)
    snd.engineFade = approach(snd.engineFade or 0, running and 1 or 0, Cfg.ENGINE_FADE, dt)

    -- BRIDGES (Task 2.P): which of her four axles are over a span, and one impact per
    -- axle as each takes an abutment. The geometry and the reasons are RR_Bridges; what
    -- matters here is the ORDER -- this runs before the wheel and clack blocks because
    -- both of them read the fraction it produces.
    --
    -- PER AXLE, NOT PER BODY. A bridge takes a locomotive one axle at a time, and the
    -- four impacts that come of it (2.74 m apart within a truck, 9.45 m between the two)
    -- are the "da-dum ... da-dum" this whole feature exists to be recognised by. Testing
    -- the body centre instead would give one anonymous thud.
    --
    -- Costs nothing when there is no bridge under her and nothing at all when no spans
    -- are authored: one `count()` compare and out.
    do
        local nOn, total = 0, 0
        if Bridges and Bridges.enabled and pose and Bridges.count() > 0 then
            local offs = snd.axleOff
            if not offs then
                -- Once per record, not per tick: AXLE_OFFSETS never changes and this is
                -- the only allocation the whole block makes.
                offs = Bridges.centred(Cfg.AXLE_OFFSETS)
                snd.axleOff = offs
            end
            total = #offs
            local onList = snd.axleOnB
            for i = 1, total do
                local ax, ay = Bridges.pointAt(pose, offs[i])
                local was = (onList[i] == true)
                local now = Bridges.axleOn(was, ax, ay)
                onList[i] = now
                if now then nOn = nOn + 1 end
                if now ~= was then
                    -- Entering and leaving fire the SAME impact, deliberately: an axle
                    -- dropping off a deck onto ballast is the same joint and the same
                    -- steel as one dropping onto it, and giving the two ends different
                    -- sounds would ask the player to learn a vocabulary instead of
                    -- recognising an event.
                    local names = Cfg.names.clacks
                    local pick = 1
                    pcall(function() pick = ZombRand(#names) + 1 end)
                    if pick < 1 or pick > #names then pick = 1 end
                    local layers = Cfg.bridgeEdgeLayers(speed, names[pick])
                    for li = 1, #layers do
                        playOnce(em, layers[li].name, layers[li].volume * gA)
                    end
                    if #layers > 0 then snd.bridgeEdges = (snd.bridgeEdges or 0) + 1 end
                end
            end
        else
            -- Off every span (or stood down): forget the per-axle state, so re-enabling
            -- the feature, or authoring a span from the console mid-session, cannot leave
            -- an axle latched "aboard" a bridge that is no longer there.
            local onList = snd.axleOnB
            for i = 1, #onList do onList[i] = false end
        end
        snd.bridgeFrac = (total > 0) and (nOn / total) or 0
        -- HARD ON, HARD OFF. The gate is binary (Cfg.bridgeGate) and only the EASING is
        -- gradual -- 50 ms, which is below the ~100 ms at which a step stops reading as
        -- instantaneous, and which exists solely so a loop starting at full level cannot
        -- click. The per-axle fraction above is untouched: it still fires one impact per
        -- axle and it is still what the report prints.
        snd.bridgeGate = approach(snd.bridgeGate or 0, Cfg.bridgeGate(snd.bridgeFrac),
                                  Cfg.BRIDGE.GATE_TIME, dt or 0)
    end


    -- THE MIX FOR THIS TICK, and the order of these three steps is the fail-safe.
    --
    -- On a bridge the deck noise REPLACES the diesel and the roll outright (owner,
    -- 2026-09-03: "заменить звук дизеля и качения колёс на этот, оставив стук колёс").
    -- Cfg.BRIDGE's header carries the argument for and against; what matters here is
    -- that taking them away is only safe while something is genuinely there instead.
    -- So: try to hold the deck loop FIRST, and let the substitution follow the HANDLE
    -- rather than the gate. An unregistered clip then costs the effect and never the
    -- locomotive -- without this, the silent-clip defect of 2026-09-03 would have turned
    -- a crossing into near-total silence instead of merely leaving the deck unheard.
    -- ...and she has to be ROLLING on it. A locomotive standing on a bridge is just a
    -- locomotive standing (owner, 2026-09-03), so the loop is STOPPED rather than held
    -- at zero: a silent FMOD channel is still a channel, and this layer already carries
    -- an emitter-leak watchdog for exactly that reason.
    local want = (snd.bridgeGate or 0) > 0.001 and Cfg.bridgeMotion(speed) > 0
    if Cfg.names.bridgeRumble then
        if want and not snd.bridgeRumble then
            snd.bridgeRumble = playLooped(em, Cfg.names.bridgeRumble)
        elseif snd.bridgeRumble and not want then
            pcall(function() em:stopSound(snd.bridgeRumble) end)
            snd.bridgeRumble = nil
        end
    end
    local subGate = snd.bridgeRumble and (snd.bridgeGate or 0) or 0

    -- The diesel slider (Task 2.O) goes in BEFORE bridgeMix, not only on the loops: the
    -- deck layer is sized to the power it replaces, and a player who has turned the diesel
    -- down must not have it handed back to him at full level as bridge rumble.
    local dg = dieselGain()
    local wvol, rumbleVol, clackMaster, underMaster, engKeep =
        Cfg.bridgeMix(snd.bridgeGate or 0, speed,
                      Cfg.ENGINE_MASTER * (snd.engineFade or 0) * dg, subGate)
    if snd.bridgeRumble then setVol(em, snd.bridgeRumble, rumbleVol * gA) end
    -- Engine: crossfade idle + run1..4 by throttle notch, scaled by what the bridge left
    -- of it (engKeep is 1 everywhere except on a deck).
    do
        local ef = snd.engineFade * engKeep * dg
        local w  = Cfg.engineMix(notchEff)
        setVol(em, snd.engineIdle, w[1] * ef * gA)
        for i = 1, #snd.engineRun do setVol(em, snd.engineRun[i], (w[i + 1] or 0) * ef * gA) end
    end

    -- Start-sequence layers (fuel-pump prime + starter crank), CROSSFADED by engine phase
    -- rather than hard start/stop, so prime -> crank -> catch flows as one continuous event.
    -- Each layer's volume eases toward a per-phase target; its loop is lazily started when
    -- first needed and stopped once it has faded to silence. update() is the sole driver --
    -- Sound.primeStart/crankStart/... are now no-ops kept only for call-site compatibility.
    do
        local phase    = e.engine and e.engine.phase
        -- The start sequence is a transient state of an OFF engine: prime/crank
        -- loops must never sound while the prime mover is RUNNING, and a stale
        -- client phase (the delta wire only carried ep on full/resync packets
        -- before v1.0.10) must never leave the starter humming on an OFF loco.
        -- Belt-and-braces on top of the server now sending ep change-only.
        local primeTgt = (phase == "priming")  and not running and Cfg.PRIME_MASTER or 0
        local crankTgt = (phase == "cranking") and not running and Cfg.CRANK_MASTER or 0
        snd.primeVol = approach(snd.primeVol or 0, primeTgt, Cfg.START_FADE, dt)
        snd.crankVol = approach(snd.crankVol or 0, crankTgt, Cfg.START_FADE, dt)

        if primeTgt > 0 and not snd.primeLoop then snd.primeLoop = playLooped(em, Cfg.names.enginePrime) end
        if snd.primeLoop then
            setVol(em, snd.primeLoop, snd.primeVol * gA * dg)
            if snd.primeVol <= 0.001 and primeTgt == 0 then
                pcall(function() em:stopSound(snd.primeLoop) end); snd.primeLoop = nil
            end
        end

        if crankTgt > 0 and not snd.crankLoop then snd.crankLoop = playLooped(em, Cfg.names.engineCrank) end
        if snd.crankLoop then
            setVol(em, snd.crankLoop, snd.crankVol * gA * dg)
            if snd.crankVol <= 0.001 and crankTgt == 0 then
                pcall(function() em:stopSound(snd.crankLoop) end); snd.crankLoop = nil
            end
        end
    end

    -- Wheels: volume by speed only. We deliberately DON'T setPitch here: on a shared
    -- emitter B42's setPitch appears to bleed onto the other handles (engine/horn), so
    -- pitching the wheel by speed was also raising the engine/horn pitch with throttle
    -- (wrong). Speed is already conveyed by the volume ramp + the distance-triggered
    -- clack tempo, so dropping the roll's pitch shift costs little. (If we ever want it
    -- back, give the wheel roll its OWN emitter so its pitch can't leak.)
    -- The level was decided in the bridge block above: off a deck it is exactly
    -- Cfg.wheelMix(speed), and on one it is whatever ROLL_KEEP leaves of it.
    setVol(em, snd.wheel, wvol * gA)

    -- Brakes: apply hiss + low-speed squeal; release one-shot on the falling edge.
    local apply, squeal = Cfg.brakeMix(brakeLvl, speed)
    setVol(em, snd.brakeApply, apply * gB)
    setVol(em, snd.brakeSqueal, squeal * gB)
    if snd.prevBrake > Cfg.BRAKE_RELEASE_EDGE and brakeLvl <= Cfg.BRAKE_RELEASE_EDGE then
        playOnce(em, Cfg.names.brakeRelease, gB)
    end
    snd.prevBrake = brakeLvl

    -- Rail-joint clacks: 8 wheel sources (4 axles x left/right rail, joints STAGGERED half
    -- a rail) each clack as they cross a joint -- the real dense jointed-track clatter of a
    -- 4-axle Geep, not stylised truck pairs (see RR_SoundConfig.clackOffsets). We always
    -- track each wheel's joint index (so crossing the speed threshold never dumps a burst)
    -- but only PLAY while moving above CLACK_MIN_MPS.
    do
        local d      = e.distance or 0
        local moving = math.abs(speed) > Cfg.CLACK_MIN_MPS
        local offs   = Cfg.clackOffsets()
        local names  = Cfg.names.clacks
        -- Over a deck the clacks come up (nothing under the rail damps them) and each
        -- one may carry a dull steel ring beneath it -- that ring is the "this is metal,
        -- not ballast" cue. It is RATE-CAPPED rather than played under every clack: at
        -- 8 joints a second a heavy thud on each is a wall, not a texture. Same cap, for
        -- the same reason, as the one on the run-over squelch.
        snd.underT = (snd.underT or 0) + (dt or 0)
        for i = 1, #offs do
            local jidx = math.floor((d + offs[i]) / Cfg.RAIL_LEN)
            if snd.axleIdx[i] == nil then
                snd.axleIdx[i] = jidx                     -- init: no clack on first frame
            elseif jidx ~= snd.axleIdx[i] then
                snd.axleIdx[i] = jidx
                if moving then
                    local pick = 1
                    pcall(function() pick = ZombRand(#names) + 1 end)
                    if pick < 1 or pick > #names then pick = 1 end
                    playOnce(em, names[pick], clackMaster * gA)
                    if underMaster > 0.001 and snd.underT >= Cfg.BRIDGE.UNDER_MIN_INT then
                        snd.underT = 0
                        playOnce(em, Cfg.names.bridgeEdge, underMaster * gA)
                    end
                end
            end
        end
    end

    -- Bell rides the horn's 200-tile air-device class: re-apply each tick so a
    -- ringing bell fades with distance instead of staying at full volume.
    if snd.bell then
        setVol(em, snd.bell, Cfg.BELL_MASTER * bellGain(e))
    end

    -- Air dies with the diesel: a horn held (or a bell left ringing) when the engine is
    -- shut down or stalls on empty goes quiet the same tick. Both stops play their normal
    -- release, so it reads as the driver letting go rather than the sound being cut.
    if not running then
        if snd.hornOn then Sound.hornStop() end
        -- ...AND ONLY THE DRIVER TELLS THE SERVER ABOUT IT (defect (BC), second half).
        -- `toggleBell` ends on `RR.MPClient.sendBell`, so this line had every client in
        -- earshot -- bystanders included, and from 2026-09-06 the passenger too -- send
        -- a `bell` command for a locomotive it is not driving the moment its snapshot
        -- said the diesel had stopped. The server answers a command from someone more
        -- than CONTROL_RANGE away with `IGUI_RR_Reject_LocoTooFar`, i.e. a red halo in
        -- front of a man who pressed nothing. Silencing our own loop is local work.
        if snd.bellOn then
            if RR.Ride and RR.Ride.isDriverOf and RR.Ride.isDriverOf(e) then
                Sound.toggleBell(e)
            else
                Sound.bellOffLocomotive(e)
            end
        end
    end

    -- Horn attack: swell the held horn up to full over HORN_ATTACK seconds (an air horn
    -- builds pressure; it must not slam on). Done here, not as a fade inside the loop
    -- file, which would dip on every wrap.
    if snd.hornOn and snd.hornLoop then
        local rate = Cfg.HORN_MASTER / math.max(Cfg.HORN_ATTACK, 1e-3)
        snd.hornVol = math.min(Cfg.HORN_MASTER, (snd.hornVol or 0) + rate * (dt or 0))
        setVol(em, snd.hornLoop, snd.hornVol * gH)
    elseif snd.hornReleasing and snd.hornLoop then
        -- Release: FADE the loop out (the rr_horn_stop one-shot plays the decay on top).
        -- Hard-stopping it mid-cycle was the "spike" the driver heard on Q-up.
        local rate = Cfg.HORN_MASTER / math.max(Cfg.HORN_RELEASE, 1e-3)
        snd.hornVol = math.max(0, (snd.hornVol or 0) - rate * (dt or 0))
        setVol(em, snd.hornLoop, snd.hornVol * gH)
        if snd.hornVol <= 0.001 then
            pcall(function() em:stopSound(snd.hornLoop) end)
            snd.hornLoop = nil; snd.hornReleasing = false
        end
    end

    -- Zombie attraction: emit a WorldSoundManager event (global addSound) every
    -- WORLD_SOUND_PERIOD seconds with a radius = the loudest current source. FMOD
    -- playback above is inaudible to the AI; this is what actually draws zombies.
    -- A loco is loud -- idle pulls a little, full throttle a lot, horn the horde.
    -- Impact-noise throttle (Sound.impactNoise) runs down here, where dt lives. If
    -- Sound.update never runs for this loco the cooldown just stays at 0 -- impacts
    -- then emit unthrottled, which is noisier but never wrong.
    if (e._impactNoiseCd or 0) > 0 then
        e._impactNoiseCd = math.max(0, e._impactNoiseCd - (dt or 0))
    end

    snd.noiseTimer = (snd.noiseTimer or 0) + (dt or 0)
    if snd.noiseTimer >= Cfg.WORLD_SOUND_PERIOD then
        snd.noiseTimer = 0
        if pose then
            local cranking = e.engine and e.engine.phase == "cranking"
            local priming  = e.engine and e.engine.phase == "priming"
            -- `running` gates the engine idle floor: a shut-down loco makes no engine
            -- noise (so no phantom attraction). Same flag as the engine audio above.
            local r = Cfg.worldNoiseRadius(notchEff, speed, snd.bellOn, snd.hornOn, cranking, running, priming)
            if r > 0 then   -- stopped + silent => emit nothing (no attraction)
                pcall(function()
                    addSound(e.animal, math.floor(pose.x), math.floor(pose.y), math.floor(pose.z or 0), r, r)
                end)
            end
        end
    end

    -- Air compressor: a full pump cycle every COMPRESSOR_PERIOD seconds -- but ONLY while
    -- the diesel is running. On a GP7 the compressor is belt/gear-driven off the prime
    -- mover, so a shut-down loco can't pump air (its timer just holds). Same `running`
    -- gate as the engine audio + world noise.
    if running then
        snd.compTimer = (snd.compTimer or 0) + (dt or 0)
        if snd.compTimer >= Cfg.COMPRESSOR_PERIOD then
            snd.compTimer = 0
            playOnce(em, Cfg.names.compressor, Cfg.COMPRESSOR_MASTER * gA)
        end
    end

    -- The engine state this tick finished with -- the pre-stop state for the
    -- one-shot callers, which stop the engine BEFORE calling Sound.engineStop.
    -- Gates the shutdown spin-down: an already-off loco must never play it.
    snd.lastRunning = running

    -- ...and the SPIN-DOWN CLAIM ages out here (see Sound.engineShutdownBegin). It is a
    -- countdown rather than a flag on purpose: a flag left standing by an abort path
    -- somebody forgets to cover would SWALLOW the next real shutdown's sound, and a
    -- feedback bug that hides itself is the exact defect this claim was added to fix.
    if (snd.spinClaim or 0) > 0 then
        snd.spinClaim = snd.spinClaim - 1
        -- The handle goes with the claim: a stale one handed to stopSound later could
        -- name some other sound the engine has since given that number to.
        if snd.spinClaim <= 0 then snd.spinEm, snd.spinHandle = nil, nil end
    end

    -- The car nearest the listener rolls and clatters on its own emitter (see carUpdate).
    carUpdate(e, snd, speed, dt, brakeLvl)

    pcall(function() em:tick() end)
end

--------------------------------------------------------------------------
-- Engine start/stop one-shots + starter loop (engine-start mechanic). Driven from
-- RR_Ride's crank poll (hold W) and shutdown (hold S), and from RR_TrainEntity on a
-- fuel-out stall. All emitter calls guarded; a missing sound never breaks the tick.
--   crankStart/Stop : the looped starter-motor sound while the driver cranks.
--   engineCatch     : the "vroom" when the diesel fires (crank -> warm-up).
--   engineFail      : failed catch / dead-battery click.
--   engineStop      : shutdown / stall spin-down (also used by RR_TrainEntity stall).
--------------------------------------------------------------------------
-- FUEL PRIME + CRANK loops are now CROSSFADED by engine phase inside Sound.update
-- (see the "Start-sequence layers" block) so prime -> crank -> catch flows smoothly.
-- These four are kept as NO-OPS purely so RR_Ride's existing call sites don't error;
-- the phase in e.engine drives everything.
function Sound.primeStart(e) end
function Sound.primeStop(e)  end
function Sound.crankStart(e) end
function Sound.crankStop(e)  end

-- Engine start/stop one-shots go through the loco ANIMAL's own character emitter
-- (positional + reliable), NOT our manually-ticked world free-emitter: the looped
-- layers (idle/run/brake) work on the free emitter, but a lone one-shot playSound
-- on it proved inaudible (why the catch "vroom" never sounded while the idle loop
-- did). LOCAL-ONLY (getEmitter():playSoundImpl): in MP the server-authoritative
-- transition hook in RR_MPClient.apply calls these on EVERY client, so a relayed
-- duplicate (IsoGameCharacter:playSound -> PlaySoundPacket) would stack the sound
-- on each listener once per client -- the overlap bug. Falls back to the world
-- free-emitter (also local-only), then to the transmit variant as a last resort
-- (audible beats silent).
-- The prime mover's one-shots, for the player's diesel slider (Task 2.O). Built on first
-- use from Cfg.names, so a renamed clip is followed rather than orphaned.
local dieselShots
local function isDieselShot(name)
    if not dieselShots then
        local n = Cfg.names
        dieselShots = {}
        for _, k in ipairs({ n.engineStart, n.engineStop, n.startFail }) do
            if k then dieselShots[k] = true end
        end
    end
    return dieselShots[name] == true
end

local function playEvent(e, name, vol, animal)
    -- `animal` (3.B-2): the STRIKING unit's own animal when a car led the move -- the crash
    -- belongs where the metal met, not fifteen tiles up the train at the locomotive.
    -- Returns (emitter, handle) when the engine gave one back, so the ONE clip that can
    -- turn out to be untrue -- the spin-down of a shutdown that is then cancelled -- can
    -- be stopped. Every other caller ignores the return.
    local dg = isDieselShot(name) and dieselGain() or 1
    local a = animal or (e and e.animal)
    if a then
        local em, h = nil, nil
        local ok = pcall(function()
            em = a:getEmitter()
            h = em:playSoundImpl(name, nil)
        end)
        if ok then
            -- The animal path has always played at the engine's default level (`vol` is
            -- not applied here, and that is the shipped balance), so the player's sliders
            -- are the only thing written -- and only when they are off 100 %.
            local g = Cfg.userGain("master") * dg
            if g ~= 1 and h and h ~= 0 then pcall(function() em:setVolume(h, g) end) end
            return em, h
        end
        pcall(function() a:playSound(name) end)
        return
    end
    local snd = e and e.snd
    if snd and snd.emitter then playOnce(snd.emitter, name, (vol or 1) * dg) end
end

function Sound.engineCatch(e)
    -- Only on an actual catch edge: a record that never saw the engine OFF must
    -- not "vroom" (a late joiner near a running loco, or a spurious re-call).
    -- Tested `== true` rather than `~= false` DELIBERATELY: lastRunning is
    -- written at the end of update(), and today onSpawn calls update() on the
    -- same tick it builds snd, so nil is unreachable -- but the failure mode if
    -- that ever stops being true is a SILENTLY MISSING start sound in shipped
    -- singleplayer, which no test and no console line would show. So an unknown
    -- state plays; only a known-running one is suppressed.
    local snd = e and e.snd
    if snd and snd.lastRunning == true then return end
    playEvent(e, Cfg.names.engineStart)
end

function Sound.engineFail(e)
    playEvent(e, Cfg.names.startFail, Cfg.CRANK_MASTER)
end

-- SPIN_CLAIM_TICKS: how long a spin-down started at the LATCH suppresses the one the
-- death edge would otherwise play. The latch is SHUTDOWN_HOLD (1.4 s) and the death
-- edge follows it immediately in solo; in multiplayer it comes back off the wire, so
-- the window carries a transport delay and a re-send or two. 4 s at 60 fps.
local SPIN_CLAIM_TICKS = 240

--------------------------------------------------------------------------
-- engineShutdownBegin(e): THE SPIN-DOWN IS THE CONFIRMATION, AND IT PLAYS AT THE
-- PRESS (owner, 2026-09-02, on GreenPixelPlays' *"sometimes the locomotive refuses to
-- turn off"*).
--
-- Shutting down is a LATCH held for 1.4 s, and until now those 1.4 s were completely
-- silent -- no sound, no halo, nothing on the control stand, which still read IDLE.
-- Compare the STARTER, whose own latch is a fuel pump you can hear and a PRIME / CRANK
-- bar you can watch. So a driver tapped S, was told nothing, and tapped again -- and
-- the second tap used to CANCEL. Even numbers of presses left the diesel turning,
-- which is exactly "sometimes".
--
-- The clip is 11 s of a 567 dying, so it does not have to wait for the diesel to stop
-- making power to be true: on the prototype the stop button is pressed and the engine
-- takes several seconds to come to rest. The 1.4 s latch IS that. Playing it here
-- means the first thing the driver gets is the sound of the thing he asked for.
--
-- It stakes a CLAIM so the death edge 1.4 s later does not play a second one on top of
-- the first (the edge is where RR_Ride, RR_TrainEntity and -- in multiplayer, for every
-- client in earshot -- RR_MPClient.apply all call engineStop). Observers hold no claim
-- and are unaffected: they hear it once, on the edge, as they always did.
--------------------------------------------------------------------------
function Sound.engineShutdownBegin(e)
    local snd = e and e.snd
    if not snd then return end
    if (snd.spinClaim or 0) > 0 then return end     -- one per shutdown, not one per press
    snd.spinClaim = SPIN_CLAIM_TICKS
    Sound.crankStop(e)
    Sound.primeStop(e)
    -- The handle is kept: this is the only one-shot in the file that can be made a lie
    -- after it has started (see releaseShutdownClaim).
    snd.spinEm, snd.spinHandle = playEvent(e, Cfg.names.engineStop)
end

-- releaseShutdownClaim(e): the latch was dropped without the diesel dying (the driver
-- left the cab, the server refused, the request timed out, the radial cancelled it).
-- Drop the claim so the NEXT shutdown is heard -- and so the death edge of a stall or a
-- fuel-out arriving in the meantime is not swallowed by a claim nobody is using.
--
-- ...AND THE CLIP STOPS WITH IT (owner, 2026-09-19). Every caller of this function is by
-- definition "she is NOT going to stop", and the clip is eleven seconds of her stopping:
-- left to play out it said the diesel was dying over an idle that went on turning. The
-- 2026-09-02 acceptance list already read *"leaves her running with the spin-down
-- stopped"* and nothing had ever stopped it -- there was no handle to stop.
function Sound.releaseShutdownClaim(e)
    local snd = e and e.snd
    if not snd then return end
    snd.spinClaim = 0
    local em, h = snd.spinEm, snd.spinHandle
    snd.spinEm, snd.spinHandle = nil, nil
    if em and h and h ~= 0 then pcall(function() em:stopSound(h) end) end
end

function Sound.engineStop(e)
    Sound.crankStop(e)
    Sound.primeStop(e)
    -- Only a REAL shutdown: an already-off loco must not play the spin-down
    -- (the "exit / record teardown plays engine-off sound" bug). Callers stop
    -- the engine BEFORE calling us, so lastRunning is the pre-stop state.
    local snd = e and e.snd
    if not (snd and snd.lastRunning == true) then return end
    -- Already spinning down since the latch: this is the same shutdown arriving at its
    -- own end, not a second event. Consume the claim rather than let it age out, so a
    -- stall a second later is still heard.
    -- (The handle is forgotten, NOT stopped: the clip is true now and plays out.)
    if (snd.spinClaim or 0) > 0 then
        snd.spinClaim, snd.spinEm, snd.spinHandle = 0, nil, nil
        return
    end
    playEvent(e, Cfg.names.engineStop)
end
Sound.engineStall = Sound.engineStop   -- same spin-down when it dies on empty

--------------------------------------------------------------------------
-- actionLoopStart(x,y,z, name) / actionLoopStop(h): a stoppable positional loop for a
-- timed action (refuelling etc.). Uses the WORLD free-emitter path -- the same one the
-- switch-throw fix uses -- because self.character:playSound proved silent in this B42
-- build (both our loose .wav AND vanilla fuel events went inaudible on the player
-- emitter). Vanilla fuel sounds ARE registered GameSounds, so they play fine by name on
-- a world emitter. Returns a handle (nil on failure); pass it to actionLoopStop.
--------------------------------------------------------------------------
-- IMPORTANT (verified in decompiled IsoWorld.update, ~:2881): the world only ticks
-- emitters that are in its `currentEmitters` list, and it is that TICK which actually
-- starts a queued sound. getFreeEmitter() ADDS the emitter to currentEmitters; DO NOT
-- takeOwnershipOfEmitter here -- that REMOVES it from the list, so the world never ticks
-- it, the queued sound never starts, and refuelling is silent (the bug). Left in the
-- world's list, it is ticked (sound starts), and once we stopSound it (or the loop is
-- otherwise empty) the world recycles it back to the free pool on its own -- no leak,
-- no manual tick needed. (The LOCO emitter takes ownership because RR_Sound.update ticks
-- it by hand every frame; a one-off action sound has no such per-tick driver.)
function Sound.actionLoopStart(x, y, z, name)
    local h = nil
    pcall(function()
        local em = getWorld():getFreeEmitter(x, y, z)
        h = { emitter = em, id = playLooped(em, name) }
    end)
    return h
end

function Sound.actionLoopStop(h)
    if not h or not h.emitter then return end
    pcall(function()
        if h.id then h.emitter:stopSound(h.id) end
    end)
end

--------------------------------------------------------------------------
-- cue(chr, name): a ONE-SHOT for the man who just finished (or failed) a job --
-- the repair's "it took" / "it did not", by name. RR_RerailActions.cue is the
-- precedent and the reasoning is its: playUISound rather than a world emitter,
-- because it is parked on the local player (the world path on the player emitter
-- has been silent in this build since Task 1.E), muted by his own UI-volume
-- setting -- right for a notification, wrong for a locomotive -- and makes NO
-- world noise, so a finished pass does not call zombies. Only for the man doing
-- it: a second worker's cue about HIS pass is a lie about yours. The name must
-- be one vanilla never stops (a completionSound, or FixingManager's own clips);
-- the suite holds the repair rows to that.
--------------------------------------------------------------------------
function Sound.cue(chr, name)
    if not (chr and name) then return end
    local mine = true
    pcall(function()
        if chr.isLocalPlayer then mine = chr:isLocalPlayer() == true
        else mine = (getPlayer() == nil) or (getPlayer() == chr) end
    end)
    if not mine then return end
    pcall(function() getSoundManager():playUISound(name) end)
end

--------------------------------------------------------------------------
-- onRemove(e): stop the loops and return the emitter so it doesn't leak. Called
-- from RR_TrainEntity.clear() and from RR_MPClient's stale-record prune. A
-- record teardown is NOT a shutdown: the real spin-down plays once on the
-- engine's running->off EDGE (RR_MPClient.apply / RR_Ride), so ANY one-shot here
-- is a duplicate -- and on an idling loco it rang again every approach/leave
-- cycle ("engine-off sound keeps playing after getting off"). Teardown is silent
-- by design: the loops just stop and the emitter is recycled.
--------------------------------------------------------------------------
function Sound.onRemove(e)
    local snd = e and e.snd
    if not snd then return end
    local em = snd.emitter
    -- stopAll BEFORE returning it, and the order is the engine's requirement rather than
    -- tidiness: returnOwnershipOfEmitter only puts an emitter back on the FREE list
    -- `if emitter.isEmpty()` (IsoWorld:454-466) -- a non-empty one goes to currentEmitters
    -- instead, i.e. it is never reused and its channels are never released.
    if em then pcall(function() em:stopAll() end) end
    if em then pcall(function() getWorld():returnOwnershipOfEmitter(em) end) end
    local cem = snd.carEm
    if cem then
        pcall(function() cem:stopAll() end)
        pcall(function() getWorld():returnOwnershipOfEmitter(cem) end)
        snd.carEm, snd.carWheel, snd.carRumble = nil, nil, nil
        snd.carDrag, snd.carBrakeSqueal = nil, nil
        Sound.carEmitters = math.max(0, Sound.carEmitters - 1)
    end
    e.snd = nil
    Sound.emitters = math.max(0, Sound.emitters - 1)
end

--------------------------------------------------------------------------
-- leakWatch(): one integer compare per tick, and it exists because of the shape of the
-- 2026-08-17 audio report -- ALL game sound died on two clients of three, and only
-- AFTER ABOUT THREE HOURS. That timing is the whole reason this watchdog is here rather
-- than a note in a document: a three-hour fuse is what a slow leak looks like, and a
-- leak in this layer does not fail loudly. IsoWorld.getFreeEmitter allocates a NEW
-- FMODSoundEmitter whenever the pool is empty (:424-434), so we can never be told "no
-- emitters left"; we would simply go on consuming FMOD channels until nothing in the
-- game -- ours or vanilla's -- could start a sound.
--
-- The audit of this file found no leak. This is what makes that finding keep, instead of
-- being a claim about the code as it stood one afternoon: if the count ever exceeds the
-- number of records, it says so, once, with both numbers.
--------------------------------------------------------------------------
leakWatch = function()
    if leakWarned then return end
    local n = #((RR.TrainEntity and RR.TrainEntity.active) or {})
    if Sound.emitters <= n then return end
    leakWarned = true
    print(string.format("[Railroader] RR_Sound: EMITTER LEAK -- holding %d emitters for %d"
          .. " locomotive record(s). Each carries ten looped handles, and leaked ones spend"
          .. " FMOD channels until NOTHING in the game can start a sound. Please report this"
          .. " line with RR.Sound.report().", Sound.emitters, n))
end

--------------------------------------------------------------------------
-- worldOneShot(pose, name, vol): a local-only one-shot at a world position via a
-- temporary free emitter. The world ticks (and later recycles) it; playOnce is
-- local-only, so no PlayWorldSoundPacket relay -- every client that has the loco
-- record plays its own copy from the server-authoritative impact event instead.
--------------------------------------------------------------------------
local function worldOneShot(pose, name, vol)
    if not pose then return end
    pcall(function()
        local em = getWorld():getFreeEmitter(pose.x, pose.y, pose.z or 0)
        if em then playOnce(em, name, vol) end
    end)
end

--------------------------------------------------------------------------
-- crushImpact(e): one-shot thud when the loco runs a zombie over (Task 1.H,
-- called from RR_Crush on a lethal hit). Plays on the loco's own emitter (already
-- repositioned to the loco each tick); falls back to a world sound at the last
-- pose if the emitter isn't up yet. Throttling is the caller's job (RR_Crush).
--------------------------------------------------------------------------
function Sound.crushImpact(e)
    if not Cfg then return end
    local snd = e and e.snd
    if snd and snd.emitter then
        playOnce(snd.emitter, Cfg.names.crushHit, Cfg.CRUSH_MASTER)
        return
    end
    local pose = e and e.lastPose
    if pose then
        worldOneShot(pose, Cfg.names.crushHit, Cfg.CRUSH_MASTER)
    end
end

--------------------------------------------------------------------------
-- squelch(e): the blood-splatter half of a DOWNED crush kill (v1.0.8, SP v1.0.2
-- runOverFoley): a body already on the ground is pulped, not thrown -- vanilla's
-- own car plays the BloodSplatter squelch for exactly that. A dedicated server
-- has no audio, so the impact event's `downed` flag triggers this on every client
-- instead; the blood decal itself is applied server-side before the kill.
-- Wrapped: an unregistered sound name must never break the crush.
--------------------------------------------------------------------------
function Sound.squelch(e)
    if not e then return end
    local pose = e.lastPose
    if not pose and e.animal then
        pcall(function() pose = { x = e.animal:getX(), y = e.animal:getY(), z = e.animal:getZ() } end)
    end
    if not pose then return end
    worldOneShot(pose, "BloodSplatter", 1)
end

--------------------------------------------------------------------------
-- hardImpact(e, absSpeed, derailed): tiered HARD-collision foley (Task 1.N) -- the loco
-- drives into a railcar / another loco. The layers (speed tier + a derail wreck boom) are
-- chosen by the pure RR_SoundConfig.hardImpactLayers; we just play each through the loco
-- ANIMAL's own emitter (playEvent), the reliable one-shot path the VEHICLE crash + engine
-- one-shots already use. Called ONCE per contact from RR_TrainEntity's HARD-impact block
-- (its _hardImpactDone latch dedups, so holding the throttle against a wall won't machine-gun).
--------------------------------------------------------------------------
-- `animal` / x,y,z (3.B-2, owner 2026-09-16: *"нет звука удара при остановке вагонов о
-- жёсткое препятствие"*): with a car leading the move the strike is a train-length from
-- her, so the FMOD layers play on the STRIKING unit's animal and the zombie noise is
-- placed at the contact point the sweep reported. Both optional; a bare call is hers.
-- ON THE FREE EMITTER, NOT THE ANIMAL'S (owner, 2026-09-16: `RR.Sound.impactProbe()` from
-- the cab of a running locomotive -- *"ничего не слышно"*). The probe settled it in one line:
-- these layers are vanilla FMOD BANK events, and a bank event handed to an IsoAnimal's own
-- emitter (`getEmitter():playSoundImpl`) plays nothing here, while the SAME clip --
-- `ZombieThumpMetal` is also the bridge abutment's -- is audible (too loud, the owner said)
-- off the world free-emitter `snd.emitter`. Our loose .ogg one-shots (engine start/stop)
-- play from the animal emitter fine, which is why the path was never suspected. So the
-- impact goes out through `playOnce` on the free emitter, moved to the striking unit /
-- contact point for the shot (Sound.update puts it back on her next tick); the animal
-- emitter is the fallback for a record with no `snd` yet.
-- A SHOT AT A POINT GETS AN EMITTER OF ITS OWN (owner, 2026-09-24, in the 4d run: *"при
-- расцепке звук исходит из локомотива или из места расцепки?"* -- from her). Moving HER
-- emitter to the point was right for one frame and wrong for the rest of the clip:
-- Sound.update puts it back on her (or on the seated driver) on the very next tick, and a
-- playing sound goes with its emitter, so everything but a click was heard from the
-- locomotive -- 15 tiles and a whole train away from an uncoupling. A temporary WORLD
-- free emitter parked at the point stays there; the world ticks it and recycles it once
-- the clip is over (IsoWorld.update :2881-2893), which is worldOneShot's own path and the
-- run-over squelch's, both heard in game. Only a shot with NO point still rides on her.
local function impactAt(e, x, y, z)
    if x and y then
        local own = nil
        pcall(function() own = getWorld():getFreeEmitter(x, y, z or 0) end)
        if own then return own end
    end
    local snd = e and e.snd
    local em = snd and snd.emitter
    if not em then return nil end
    if x and y then pcall(function() em:setPos(x, y, z or 0) end) end
    return em
end

-- oneShotAt(e, name, vol, x, y, z): ANY one-shot the collision code wants heard -- the break
-- of a fence, a concrete block punched through, a car shoved -- on the free emitter at the
-- contact point, for the reason above: on the animal emitter the vanilla bank clips
-- ("BreakObject", "VehicleHitObject", "VehicleCrash1") are silent (owner, 2026-09-17: the
-- buffer railcar sounded after hardImpact moved, the concrete block still did not). The
-- animal emitter remains the fallback for a record with no `snd`.
function Sound.oneShotAt(e, name, vol, x, y, z)
    if not (e and name) then return end
    local em = impactAt(e, x, y, z)
    if em then playOnce(em, name, vol) else playEvent(e, name, vol) end
end

function Sound.hardImpact(e, absSpeed, derailed, wrecked, animal, x, y, z)
    if not Cfg or not Cfg.hardImpactLayers or not e then return end
    local layers = Cfg.hardImpactLayers(absSpeed, derailed, wrecked)
    if animal and not x then
        pcall(function() x, y, z = animal:getX(), animal:getY(), animal:getZ() end)
    end
    local em = impactAt(e, x, y, z)
    for i = 1, #layers do
        if em then
            playOnce(em, layers[i].name, layers[i].volume)
        else
            playEvent(e, layers[i].name, layers[i].volume, animal)
        end
    end
    -- ...and let the ZOMBIES hear it too (the layers above are FMOD-only). NOT on a derail:
    -- there the noise depends on WHY it derailed (a strike vs simply running off a broken
    -- open end), which only TrainEntity.derail knows -- it emits its own impactNoise.
    if not derailed then
        Sound.impactNoise(e, "hard", absSpeed, x, y, z)
    end
end

--------------------------------------------------------------------------
-- impactProbe([tier]): play the HARD-impact layers of one tier ("light" / "medium" /
-- "heavy", default light) on the driven locomotive, right now, and print what was sent.
-- Owner, 2026-09-16: *"куда-то исчез звук удара при остановке на низкой скорости"* -- and
-- the console shows the HARD block ran and the call was made. Whether the CLIP is audible
-- is the engine's half: every layer here is a VANILLA FMOD bank event (VehicleCrash1/2,
-- ZombieThumpMetal), and a bank event obeys the game's own volume sliders and buses in a
-- way our loose .ogg layers do not (Task 2.O's note). One call from the cab tells the two
-- apart: silence here is the bank or a slider, sound here is a call that never came.
-- Deliberately NOT in RR.Report.SECTIONS -- it acts.
--------------------------------------------------------------------------
function Sound.impactProbe(tier, where)
    local e = (RR.Ride and RR.Ride.current) or (RR.TrainEntity and RR.TrainEntity.active and RR.TrainEntity.active[1])
    if not (e and e.animal) then print("[Railroader] impactProbe: no locomotive record with an animal"); return end
    local H = Cfg and Cfg.HARD_IMPACT
    local v = (tier == "heavy" and H and H.V_HEAVY) or (tier == "medium" and H and H.V_MED) or 1.0
    local layers = Cfg.hardImpactLayers(v, false, false)
    local names = {}
    local em = (where ~= "animal") and impactAt(e) or nil
    for i = 1, #layers do
        if em then playOnce(em, layers[i].name, layers[i].volume)
        else playEvent(e, layers[i].name, layers[i].volume) end
        names[#names + 1] = layers[i].name
    end
    print(string.format("[Railroader] impactProbe: played the %s tier on the %s -- %s. The animal emitter was"
          .. " silent for these bank events in game (2026-09-16); the free emitter is what hardImpact uses now."
          .. " impactProbe(\"light\", \"animal\") plays the old way for an A/B.",
          tostring(tier or "light"), em and "world FREE emitter" or "ANIMAL's emitter", table.concat(names, " + ")))
end

--------------------------------------------------------------------------
-- wreckDebris(e): the metal-debris COLLAPSE on its own, for a caller that has already
-- played its own speed tier. That is the singleplayer obstacle sweep, which picks a
-- car's crash clip off the OBSTACLE thresholds rather than through hardImpactLayers
-- (see Cfg.wreckLayers for why the two are not merged). Plays exactly the layer a
-- derailment plays, out of the same one definition -- so "a written-off car sounds
-- like a wreck" cannot come to mean two different noises in the two game modes.
--------------------------------------------------------------------------
function Sound.wreckDebris(e, x, y, z)
    if not (Cfg and Cfg.wreckLayers and e) then return end
    local layers = Cfg.wreckLayers(true)
    local em = impactAt(e, x, y, z)          -- the free emitter (see oneShotAt); bank clips
    for i = 1, #layers do
        if em then playOnce(em, layers[i].name, layers[i].volume)
        else playEvent(e, layers[i].name, layers[i].volume) end
    end
end

--------------------------------------------------------------------------
-- impactNoise(e, kind, absSpeed, x, y, z, derailed): the zombie-audible half of a
-- COLLISION (Task 1.N). Crash foley is FMOD playback and the AI is deaf to it, so every
-- contact also fires a ONE-SHOT WorldSoundManager event -- the same channel as the
-- periodic engine noise in Sound.update, just louder and momentary. Radius comes from
-- the pure Cfg.impactNoiseRadius (kind + speed tier + derail); kind is "smashable" /
-- "barrier" / "vehicle" / "hard".
--
-- x/y/z default to the loco itself; pass the CONTACT point where the caller has it, so
-- zombies walk to the smashed car rather than to wherever the loco ended up.
--
-- Throttled by IMPACT_NOISE.MIN_INTERVAL so ploughing through a fence line is one bang
-- instead of one per post -- but a LOUDER impact inside the window still fires (a car
-- wreck must not be swallowed by the fence it just followed).
--------------------------------------------------------------------------
function Sound.impactNoise(e, kind, absSpeed, x, y, z, derailed)
    if not (Cfg and Cfg.impactNoiseRadius and e) then return end
    local r = Cfg.impactNoiseRadius(kind, absSpeed, derailed)
    if not r or r <= 0 then return end
    if (e._impactNoiseCd or 0) > 0 and r <= (e._impactNoiseLast or 0) then return end
    e._impactNoiseCd   = (Cfg.IMPACT_NOISE and Cfg.IMPACT_NOISE.MIN_INTERVAL) or 0.15
    e._impactNoiseLast = r

    if not (x and y) then
        local a = e.animal
        if a then
            pcall(function() x, y, z = a:getX(), a:getY(), a:getZ() end)
        end
        if not (x and y) then
            local pose = e.lastPose
            if not pose then return end
            x, y, z = pose.x, pose.y, pose.z
        end
    end
    pcall(function()
        addSound(e.animal, math.floor(x), math.floor(y), math.floor(z or 0), r, r)
    end)
end

--------------------------------------------------------------------------
-- Horn (Q, tap) + bell (B, toggle). Target the ridden loco, else the first one.
--------------------------------------------------------------------------
-- Horn and bell are CAB controls: only the SEATED driver works them. (There used to be
-- a "first spawned loco" fallback, which meant pressing Q on foot honked a loco across
-- the map -- and Q is also the vanilla shout key, so it fired constantly.)
local function currentLoco()
    return (RR.Ride and RR.Ride.current) or nil
end

-- Horn = HELD (Q). Press: attack one-shot + start the sustained loop. Release:
-- stop the loop + play the release tail, so a long press = a long horn. We track
-- the horning loco so release stops the same one even if the "current" loco changes.
Sound._hornE = nil

-- All three horn phases are the REAL recording (rr_horn.wav), cut at one common gain so
-- attack -> sustain -> release stay continuous in level, exactly like the source:
--   start : the recording's true onset (fades out over its last 40 ms)
--   loop  : the recording's sustain, rebuilt as a 1 s pitch-synchronous granular loop --
--           real grains, phase-locked and wrapped circularly, so it is seamless and does
--           NOT repeat audibly (a short slice of the raw sustain tremolo'd like a siren).
--           Measured timbre match to the source: 99%.
--   stop  : the recording's true decay tail.
-- The loop swells in over HORN_ATTACK while the start one-shot fades out -> they cross
-- over cleanly instead of doubling, and no fade is baked into the loop (that would dip
-- on every wrap).
-- hornGain(e): the horn's 200-tile falloff for THIS listener (driver in the cab
-- -> 1; a remote observer -> attenuated to 0 at Cfg.RANGE_HORN tiles).
-- Honours Sound.rangeOn() like the mix does -- the horn has a SECOND copy of the
-- falloff because it is started outside update(), and a knob that only reached
-- one of the two would leave the solo mix half re-voiced.
local function hornGain(e)
    -- (AO) ABOARD HER, THE LISTENER *IS* THE SOURCE -- the same rule `Sound.update`
    -- states thirty lines up ("in the cab the listener IS the source, so distance 0
    -- -> full volume") and enforces for the engine loops, the brake and the ambient.
    -- These two compute their own gain and were the only layers that never got it,
    -- so a man sitting in her measured the bell from the BODY CENTRE and, with a
    -- stale or latched `lastPose` under him (defect (AL)), from hundreds of tiles --
    -- `distanceGain` then returned 0 and the bell played at volume zero while the
    -- log dutifully printed "bell ON". That is exactly what two passengers reported
    -- on 2026-08-27: the toggle logged, no refusal, no sound. `update` places the
    -- emitter AT the listener for a seated player; the gain has to agree with it.
    if RR.Ride and RR.Ride.current == e then return 1 end
    if not Sound.rangeOn() then return 1 end
    local snd = e and e.snd
    if not snd or not snd.emitter then return 1 end
    local p = getPlayer()
    if not p then return 1 end
    local pose = e.lastPose
    if not pose and e.animal then
        pose = { x = e.animal:getX(), y = e.animal:getY(), z = e.animal:getZ() }
    end
    if not pose then return 1 end
    local dx, dy = p:getX() - pose.x, p:getY() - pose.y
    return Cfg.distanceGain(math.sqrt(dx * dx + dy * dy), Cfg.RANGE_HORN)
end

-- The bell rides the same 200-tile air-device range class as the horn (see update()),
-- so it uses the same distance gain. Named separately because "the bell uses hornGain"
-- is the kind of line that gets refactored into a bug the day the two ranges differ.
-- The bell's own range class. It used to borrow the horn's (200 tiles) while the sound
-- script cuts the clip at 90 -- so our gain said "audible" over a band where the engine
-- had already silenced it. Same shape as hornGain, its own constant.
bellGain = function(e)   -- forward-declared above update(); see the note there
    -- (AO) ABOARD HER, THE LISTENER *IS* THE SOURCE -- the same rule `Sound.update`
    -- states thirty lines up ("in the cab the listener IS the source, so distance 0
    -- -> full volume") and enforces for the engine loops, the brake and the ambient.
    -- These two compute their own gain and were the only layers that never got it,
    -- so a man sitting in her measured the bell from the BODY CENTRE and, with a
    -- stale or latched `lastPose` under him (defect (AL)), from hundreds of tiles --
    -- `distanceGain` then returned 0 and the bell played at volume zero while the
    -- log dutifully printed "bell ON". That is exactly what two passengers reported
    -- on 2026-08-27: the toggle logged, no refusal, no sound. `update` places the
    -- emitter AT the listener for a seated player; the gain has to agree with it.
    if RR.Ride and RR.Ride.current == e then return 1 end
    if not Sound.rangeOn() then return 1 end
    local snd = e and e.snd
    if not snd or not snd.emitter then return 1 end
    local p = getPlayer()
    if not p then return 1 end
    local pose = e.lastPose
    if not pose and e.animal then
        pose = { x = e.animal:getX(), y = e.animal:getY(), z = e.animal:getZ() }
    end
    if not pose then return 1 end
    local dx, dy = p:getX() - pose.x, p:getY() - pose.y
    return Cfg.distanceGain(math.sqrt(dx * dx + dy * dy), Cfg.RANGE_BELL)
end

-- hornOnLocomotive(e): start the horn on an EXPLICIT record -- the local driver
-- (Sound.hornStart, key poll) or a remote observer who just got the server's
-- "horn" edge event. Beyond the 200-tile range nothing plays at all.
-- `remote` = this call is the SERVER'S BROADCAST, not somebody's hand on the valve.
--
-- IT IS AN ARGUMENT AND NOT A DERIVED TEST, and that is the whole of defect (BC)
-- (2026-09-06). The two gates below belong to a LOCAL PRESS -- may this seat sound it,
-- and is there air -- and the old code asked for them with `RR.Ride.current == e`,
-- which answers "is the local player aboard". Those are different questions and the
-- passenger seat is where they part company: he is aboard, he pressed nothing, and the
-- seat gate refused him the sound the server had already accepted from the driver. The
-- caller is the only thing that knows which of the two this is, so the caller says so.
function Sound.hornOnLocomotive(e, remote)
    if not e or not e.snd then return end
    local snd = e.snd
    if snd.hornOn then return end
    -- Air gate only applies to the LOCAL press: a remote observer plays the
    -- horn because the server accepted it (the diesel was running over there).
    local localPress = (not remote) and (RR.Ride and RR.Ride.current == e)
    -- The SEAT, before the air (MP beta 2026-08-17, defect (I)): a passenger sounding
    -- the horn is not the second man being helpful, it is a control that answered when
    -- it should have said whose it is. Gated on `localPress` for the same reason the
    -- air gate is -- a REPLAY plays this because the server accepted somebody else's
    -- horn, and must never be refused on the strength of our own seat.
    if localPress and RR.Ride and RR.Ride.refuseSeat and RR.Ride.refuseSeat(e) then return end
    if localPress and not engineRunning(e) then
        sayBad("IGUI_RR_NoAir", "The engine is dead -- there's no air for the horn")
        return
    end
    local g = hornGain(e)
    if g <= 0 then return end            -- beyond horn range: inaudible, skip
    -- If a previous release is still fading its loop out, stop it now so we don't orphan it.
    if snd.hornLoop then pcall(function() snd.emitter:stopSound(snd.hornLoop) end); snd.hornLoop = nil end
    snd.hornReleasing = false
    playOnce(snd.emitter, Cfg.names.hornStart, Cfg.HORN_MASTER * g)
    snd.hornLoop = playLooped(snd.emitter, Cfg.names.hornLoop)
    snd.hornVol  = 0
    setVol(snd.emitter, snd.hornLoop, 0)
    snd.hornOn = true
    Sound._hornE = e
end

function Sound.hornStart()
    Sound.hornOnLocomotive(currentLoco())
end

-- hornStop(e): e defaults to the loco that started the horn (key release). update()
-- passes an explicit record when the engine dies under a held horn.
-- hornOffLocomotive(e): stop the horn on an explicit record (driver release or a
-- remote observer's "horn off" edge event). The release tail is distance-gated too.
function Sound.hornOffLocomotive(e)
    e = e or Sound._hornE
    if Sound._hornE == e then Sound._hornE = nil end
    if not e or not e.snd or not e.snd.hornOn then return end
    local snd = e.snd
    -- Don't hard-stop the loop here -- flag it for the fade-out in update() (the abrupt
    -- mid-cycle cut was the click/spike on release). The release tail plays on top now.
    snd.hornOn        = false
    snd.hornReleasing = true
    local g = hornGain(e)
    if g > 0 then playOnce(snd.emitter, Cfg.names.hornStop, Cfg.HORN_MASTER * g) end
end

function Sound.hornStop(e)
    Sound.hornOffLocomotive(e)
end

-- toggleBell(e): e defaults to the cab you're sitting in (the L key). update() passes
-- an explicit record to silence a ringing bell when the engine dies. Silencing is
-- always allowed; only STARTING the bell needs the engine (it's air-rung too).
-- SPLIT INTO EXPLICIT ON/OFF (MP beta 2026-08-17, defect (G): the horn reaches
-- bystanders and the bell does not). The reason turned out not to be "one layer behaves
-- differently" but that THE BELL WAS NEVER ON THE WIRE AT ALL -- not one mention of it in
-- RR_MPClient or RR_ServerTrain, while the horn has a full round trip (the client states
-- it with its control packet, the server holds e.hornOn and broadcasts "horn" to every
-- client). So the bell rang on the machine that pressed L and nowhere else.
--
-- A remote observer needs to be TOLD a state, not asked to toggle: two clients toggling
-- from different starting points diverge on the first missed packet. These two are the
-- pair the horn already has (hornOnLocomotive / hornOffLocomotive), and toggleBell is now
-- just the key's own edge detector on top of them.
--
-- The AIR GATE and the SEAT GATE belong to the local occupant only, exactly as they do
-- for the horn: a remote client plays the bell because the SERVER accepted somebody
-- else's press, and must never refuse it on the strength of its own seat or of an engine
-- state it may be a snapshot behind on.
-- `remote` = the server's broadcast rather than a hand on the pull. See the note on
-- hornOnLocomotive above: defect (BC), and the same two questions being asked with one
-- test. The comment three lines up already said "the local OCCUPANT", which is what the
-- code did and not what it needed to do.
function Sound.bellOnLocomotive(e, remote)
    if not e or not e.snd then return end
    local snd = e.snd
    if snd.bellOn then return end
    local localPress = (not remote) and (RR.Ride and RR.Ride.current == e)
    if localPress and RR.Ride.refuseSeat and RR.Ride.refuseSeat(e) then return end
    if localPress and not engineRunning(e) then
        sayBad("IGUI_RR_NoAir", "The engine is dead -- there's no air for the bell")
        return
    end
    snd.bell = playLooped(snd.emitter, Cfg.names.bell)
    setVol(snd.emitter, snd.bell, Cfg.BELL_MASTER * bellGain(e))
    snd.bellOn = true
    print("[Railroader] bell ON")
end

-- Silencing is always allowed -- for anyone, from anywhere. A bell that could only be
-- stopped by the person who started it would survive him stepping off, dying, or
-- disconnecting.
function Sound.bellOffLocomotive(e)
    if not e or not e.snd then return end
    local snd = e.snd
    if not snd.bellOn then return end
    if snd.bell then pcall(function() snd.emitter:stopSound(snd.bell) end) end
    snd.bell = nil; snd.bellOn = false
    print("[Railroader] bell OFF")
end

-- toggleBell(e): e defaults to the cab you're sitting in (the L key). update() passes
-- an explicit record to silence a ringing bell when the engine dies.
function Sound.toggleBell(e)
    e = e or currentLoco()
    if not e or not e.snd then return end
    if e.snd.bellOn then Sound.bellOffLocomotive(e) else Sound.bellOnLocomotive(e) end
    -- MULTIPLAYER: state the result to the server, which owns it and tells everyone else.
    -- After the call, so what is sent is what actually happened -- a press refused by the
    -- seat or by the air must not be broadcast as a ringing bell.
    if RR.MPClient and RR.MPClient.sendBell then RR.MPClient.sendBell(e) end
end

-- Bell = toggle (L, discrete press). NOT B -- vanilla binds B to the crafting menu.
-- Horn = held: polled each tick (isKeyDown is the reliable held-state check; OnKey*
-- events only fire on edges -- same reason the brake is polled). Q is also vanilla
-- "Shout" + opens the gesture radial menu ("Emote") on a long hold -- RR_Ride mutes
-- the yell (setCanShout false) and unbinds "Emote" while seated, so in the cab Q only
-- sounds the horn.
local function onKeyDown(key)
    if key == Keyboard.KEY_L then Sound.toggleBell() end
end
Events.OnKeyStartPressed.Add(onKeyDown)

local hornWasDown = false
local function hornTick()
    -- nobody in a cab and no horn held (2026-11-04): hornStart answers a press only for the seated
    -- driver (hornOnLocomotive(nil) is a no-op), so there is nothing to poll on the rest of the map
    if not hornWasDown and not (RR.Ride and RR.Ride.current) then return end
    -- (v1.0.1) Direct call, not pcall: a per-tick `pcall(function() ... end)` allocates a
    -- closure every frame the horn is polled, and isKeyDown cannot throw (see RR_Ride).
    --
    -- (Task 2.H) ...or the joypad's horn button, held. It is OR-ed into the SAME edge
    -- detector rather than given its own, so hornStart/hornStop keep exactly one caller
    -- pair: two detectors would let a keyboard release stop a horn the pad is still
    -- holding, and the sustained loop would be left running with nothing to stop it.
    local down = Keyboard.isKeyDown(Keyboard.KEY_Q)
                 or (RR.RideJoypad and RR.RideJoypad.hornDown()) or false
    if down and not hornWasDown then
        Sound.hornStart()
    elseif (not down) and hornWasDown then
        Sound.hornStop()
    end
    hornWasDown = down
end
Events.OnTick.Add(hornTick)

print("[Railroader] RR_Sound.lua: loaded OK (Cfg=" .. tostring(Cfg ~= nil) .. "). Q(hold)=horn L=bell.")

--------------------------------------------------------------------------
-- report(): the sound layer had NO instrument at all, which is why the audio defect of
-- the 2026-08-17 beta could only be argued about (defect (H): all game sound died on two
-- clients of three, cause not established). This prints what our own layer is holding.
--
-- WHAT TO READ IT FOR. `emitters` is one per locomotive record and no more: a number that
-- climbs as you board and step off is a leak, and a leak here consumes FMOD channels
-- until nothing in the game -- ours or vanilla's -- can start a sound. That is the only
-- mechanism by which this mod could plausibly cause (H), so it is the number that either
-- indicts us or clears us.
--
-- It cannot see vanilla's own emitters, so it cannot prove the game's audio is healthy;
-- it can only show whether WE are the ones spending it.
--------------------------------------------------------------------------
function Sound.report()
    local recs = (RR.TrainEntity and RR.TrainEntity.active) or {}
    local withEmitter, loops = 0, 0
    for _, e in ipairs(recs) do
        local snd = e.snd
        if snd and snd.emitter then
            withEmitter = withEmitter + 1
            if snd.engineIdle then loops = loops + 1 end
            for _, h in ipairs(snd.engineRun or {}) do if h then loops = loops + 1 end end
            if snd.wheel then loops = loops + 1 end
            if snd.brakeApply then loops = loops + 1 end
            if snd.brakeSqueal then loops = loops + 1 end
            if snd.bell then loops = loops + 1 end
            if snd.hornLoop then loops = loops + 1 end
        end
    end
    print(string.format("[Railroader] sound: records=%d  emitters=%d (counter says %d)  looped handles=%d"
        .. "   (emitters must equal records -- a climbing count is a leak, and a leak here"
        .. " spends FMOD channels until NOTHING in the game can start a sound)",
        #recs, withEmitter, Sound.emitters, loops))
    for _, e in ipairs(recs) do
        local snd = e.snd
        print(string.format("  loco %s: emitter=%s  horn=%s%s  bell=%s  range falloff=%s",
              tostring(e.id), tostring(snd and snd.emitter ~= nil),
              tostring(snd and snd.hornOn or false),
              (snd and snd.hornReleasing) and " (releasing)" or "",
              tostring(snd and snd.bellOn or false),
              tostring(Sound.rangeOn and Sound.rangeOn())))
        if snd then
            print(string.format("    cars' roll: emitter=%s  listening to car %s%s  clacks played %d  bridge impacts %d  deck=%s  (car emitters %d; knob RR.Sound.CAR_SOUND=%s)",
                  tostring(snd.carEm ~= nil), tostring(snd.carUnit or "none"),
                  snd.carAboard and " (aboard)" or "", snd.carClacks or 0,
                  snd.carBridgeEdges or 0, tostring(snd.carRumble ~= nil),
                  Sound.carEmitters or 0, tostring(Sound.CAR_SOUND)))
        end
    end
end

--------------------------------------------------------------------------
-- bridgeReport() -- Task 2.P's instrument, and it exists because "I think it
-- sounded different there" and "the deck layer was at 0.40" are the same sentence
-- from outside the game. This project has paid for that twice already: the engine
-- start had ten identical failure lines and no arithmetic (hence Engine.startFactors),
-- and the cab heat source was a position and a temperature with only one of them on
-- screen (hence the "tiles adrift" line). So this prints the geometry, not our
-- opinion of it.
--
-- WHAT TO READ IT FOR. `axles` is the number over the span right now: on a straight
-- run onto a bridge it must go 0-1-2-3-4 over about a wheelbase, and `impacts` must
-- rise by exactly four per abutment -- more than four means the hysteresis is too
-- tight for the pose jitter on this machine, and none at all with `axles` moving
-- means the speed gate (BRIDGE.EDGE_MIN_MPS) swallowed them. `margin` is signed
-- tiles into the span from the body centre, so it also says whether a span's
-- half-width is sane: it should peak near HALF_WIDTH in the middle of a crossing.
--------------------------------------------------------------------------
function Sound.bridgeReport()
    if not Bridges then print("[Railroader] bridges: RR_Bridges did not load."); return end
    local n = Bridges.count()
    print(string.format("[Railroader] bridges: %d span(s) authored, enabled=%s,"
          .. " half-width=%.2f, exit hysteresis=%.2f",
          n, tostring(Bridges.enabled), Bridges.C.HALF_WIDTH, Bridges.C.EXIT_HYST))
    if n == 0 then
        print("  NO SPANS ARE AUTHORED, so the feature is inert -- this is a working state,"
              .. " not a fault. Drive onto a bridge, stop at one abutment and call"
              .. " RR.Sound.bridgeMark(), then drive to the far abutment and call it again;"
              .. " it prints a line to paste into RR_Bridges.SPANS.")
    end
    local B = Cfg.BRIDGE
    -- Printed at a WORKING POINT rather than as raw constants: RUMBLE_MASTER is a
    -- multiple of what the substitution removed, so on its own it says nothing. 14 m/s
    -- at full throttle is the case a reader is picturing.
    local eng = Cfg.ENGINE_MASTER
    local pRoll, pRumble, _, _, pKeep = Cfg.bridgeMix(1, 14, eng)
    local before = math.sqrt(eng * eng + Cfg.wheelMix(14) ^ 2)
    local after = math.sqrt(pRoll ^ 2 + pRumble ^ 2 + (eng * pKeep) ^ 2)
    print(string.format("  mix at 14 m/s, notch 8: the deck REPLACES the diesel and the roll"
          .. " -- diesel %.2f -> %.2f, roll %.2f -> %.2f, deck %.2f;"
          .. " total %.3f against %.3f off the bridge (the level must NOT rise, only the"
          .. " register). Clacks %.2f -> %.2f, steel ring %.2f every %.2f s.",
          eng, eng * pKeep, Cfg.wheelMix(14), pRoll, pRumble, after, before,
          Cfg.CLACK_MASTER, B.CLACK_MASTER, B.UNDER_MASTER, B.UNDER_MIN_INT))
    print(string.format("  keeps on a deck: diesel %.2f, roll %.2f  (1.00 = untouched;"
          .. " these are the knobs that undo the substitution)",
          B.ENGINE_KEEP, B.ROLL_KEEP))
    -- The abutment is printed with its power sum against the diesel, because "too loud"
    -- was the first thing the game said about this feature and the two numbers side by
    -- side are what settles it without another drive.
    print(string.format("  abutment: joint %.2f + deck %.2f = %.3f against the diesel's"
          .. " %.2f, above %.2f m/s",
          B.EDGE_CLACK, B.EDGE_MASTER,
          math.sqrt(B.EDGE_CLACK ^ 2 + B.EDGE_MASTER ^ 2),
          Cfg.ENGINE_MASTER, B.EDGE_MIN_MPS))
    print("  sustained deck layer: " .. (Cfg.names.bridgeRumble
          and ("`" .. Cfg.names.bridgeRumble .. "` -- RR.Sound.bridgeProbe() says whether the"
               .. " engine knows that name at all")
          or "NOT AUTHORED -- the impacts, the duck and the clacks are running without it;"
             .. " see Cfg.names.bridgeRumble for what the clip has to be"))

    -- The player's own square, so the geometry can be checked ON FOOT: walk to an
    -- abutment and read the margin cross zero. That is the cheapest possible proof
    -- that a span was authored where the author thought it was.
    pcall(function()
        local p = getPlayer()
        if not p then return end
        local s, m = Bridges.spanNear(p:getX(), p:getY())
        print(string.format("  you are at (%.1f, %.1f): %s", p:getX(), p:getY(),
              s and string.format("nearest span `%s`, margin %+.2f tiles (%s)",
                                  tostring(s.id), m, (m >= 0) and "ON IT" or "off it")
                or "no spans to measure against"))
    end)

    local recs = (RR.TrainEntity and RR.TrainEntity.active) or {}
    for _, e in ipairs(recs) do
        local snd = e.snd
        if snd then
            local onList = snd.axleOnB or {}
            local bits = {}
            for i = 1, #onList do bits[#bits + 1] = onList[i] and "X" or "." end
            local pose = e.lastPose
            local span, m = nil, -math.huge
            if pose then span, m = Bridges.spanNear(pose.x, pose.y) end
            -- The deck layer's handle is printed as a NUMBER, not as a yes/no: 0 is what
            -- an unregistered clip hands back, and 0 used to be stored and believed.
            local dh = "off"
            if snd.bridgeRumble then dh = tostring(snd.bridgeRumble) end
            print(string.format("  loco %s: axles [%s] frac=%.2f gate=%.2f  span=%s margin=%+.2f"
                  .. "  impacts=%d  deck handle=%s",
                  tostring(e.id), table.concat(bits, ""), snd.bridgeFrac or 0, snd.bridgeGate or 0,
                  span and tostring(span.id) or "-",
                  (m == -math.huge) and 0 or m, snd.bridgeEdges or 0, dh))
        end
    end
end

--------------------------------------------------------------------------
-- bridgeMark([id]) -- the authoring helper. Call it standing at one abutment,
-- then again at the other; the second call prints a finished RR_Bridges.SPANS row.
--
-- It reads the PLAYER's position and not the locomotive's, deliberately: an
-- abutment is a place you stand on and look at, and the pose of an 18-tile body is
-- its centre, which is nine tiles from whichever end you were looking at. (The
-- route nodes were captured the same way with the debug `J` key.)
--
-- Not gated on RR.Debug: it prints and changes nothing, like every other console
-- helper in this mod.
--------------------------------------------------------------------------
function Sound.bridgeMark(id)
    if not Bridges then print("[Railroader] bridges: RR_Bridges did not load."); return end
    local p = nil
    pcall(function() p = getPlayer() end)
    if not p then print("[Railroader] bridges: no player to take a position from."); return end
    local x, y = p:getX(), p:getY()
    if not Sound._markA then
        Sound._markA = { x = x, y = y, id = id }
        print(string.format("[Railroader] bridges: first abutment noted at (%.1f, %.1f)."
              .. " Now drive to the OTHER end of the bridge and call RR.Sound.bridgeMark()"
              .. " again. (RR.Sound.bridgeMarkCancel() forgets it.)", x, y))
        return
    end
    local a = Sound._markA
    Sound._markA = nil
    print("[Railroader] bridges: paste this into RR_Bridges.SPANS --")
    print(Bridges.markLine(a.id or id or "bridge", a.x, a.y, x, y))
end

--------------------------------------------------------------------------
-- bridgeProbe() -- does the deck clip EXIST as far as the engine is concerned?
--
-- WHY THIS IS A SEPARATE COMMAND. The first time the deck layer was in the build the
-- owner heard nothing at all, and from outside the game "the clip is not registered",
-- "the gate never opened", "the level is too low" and "the mix is wrong" are the same
-- observation. Every one of those except the first is visible in bridgeReport(); the
-- first is not, because a name that resolves to nothing produces a handle of 0 and,
-- until this was fixed, 0 was recorded as a running loop.
--
-- So this asks the engine directly: start the loop AT VOLUME ZERO, look at the handle,
-- stop it again. Inaudible, costs one emitter, and answers in one line -- including the
-- answer nobody guesses first, which is that a NEWLY ADDED `sound{}` row is not read
-- until the game is restarted (scripts are parsed at boot; loading a save is not
-- enough).
--
-- DELIBERATELY NOT IN RR_Report.SECTIONS. Every section of RR.Report.all() only PRINTS;
-- this one starts and stops a sound, and a diagnostic that acts is not something to run
-- inside the command a bug reporter is told to paste. bridgeReport() names it instead,
-- and prints the live handle as a NUMBER so the same question is usually answered
-- without it.
--------------------------------------------------------------------------
function Sound.bridgeProbe()
    local nm = Cfg and Cfg.names and Cfg.names.bridgeRumble
    if not nm then
        print("[Railroader] bridge clip: no deck layer is configured"
              .. " (Cfg.names.bridgeRumble is nil).")
        return
    end
    local em, h = nil, nil
    pcall(function()
        local p = getPlayer()
        local x, y, z = 0, 0, 0
        if p then x, y, z = p:getX(), p:getY(), p:getZ() end
        em = getWorld():getFreeEmitter(x, y, z)
    end)
    if not em then print("[Railroader] bridge clip: no emitter to test with."); return end
    pcall(function() h = em:playSoundLoopedImpl(nm) end)
    if h == nil or h == 0 then
        pcall(function() h = em:playSoundLooped(nm) end)
    end
    local ok = (h ~= nil and h ~= 0)
    if ok then
        pcall(function() em:setVolume(h, 0) end)
        pcall(function() em:stopSound(h) end)
    end
    print(string.format("[Railroader] bridge clip `%s`: %s (handle %s)", nm,
          ok and "REGISTERED -- the engine knows this sound"
              or "NOT REGISTERED -- the engine resolved it to nothing",
          tostring(h)))
    if not ok then
        print("  Two things to check, in this order. (1) Was the game RESTARTED since the"
              .. " sound{} row was added? media/scripts/*.txt is parsed at boot; loading a"
              .. " save runs the new Lua against the old script table, which looks exactly"
              .. " like this. (2) console.txt will carry `null sound passed to"
              .. " SoundEmitter.playSoundImpl` at the moment of the attempt.")
    end
    pcall(function() getWorld():returnOwnershipOfEmitter(em) end)
end

function Sound.bridgeMarkCancel()
    Sound._markA = nil
    print("[Railroader] bridges: the pending first abutment is forgotten.")
end

RR = RR or {}
RR.Sound = Sound

return Sound
