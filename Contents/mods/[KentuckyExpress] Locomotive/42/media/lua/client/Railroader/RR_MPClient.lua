--***********************************************************************
-- Railroader / RR_MPClient -- the connected-client snapshot bridge
--
-- Server authority (RR_ServerTrain) simulates on a fixed 1/60 s tick and
-- broadcasts a delta-encoded state stream at ~20 Hz (full+resync packets on
-- join / re-board / after the relevance quiet stretch), each stamped with the
-- server tick it was produced on. This module turns those snapshots into
-- smooth, rail-following motion:
--
--   * REMOTE locos: a small snapshot queue plays the PREVIOUS segment while the
--     newest waits (one segment of latency, absorbing network jitter). Between
--     the two bracketing snapshots the ROUTE DISTANCE is cubic-Hermite
--     interpolated with the endpoint speeds, and the pose is re-sampled from
--     the shared spline -- the body rides the rails (curves, 45deg kinks,
--     switch routes) exactly, instead of the old per-snapshot teleport and
--     straight-line drift. If the queue starves (packet loss) the loco HOLDS,
--     then extrapolates at its last speed for at most EXTRAP_CAP before
--     freezing -- it never jumps.
--     (Doc §3.2 Option A, v1.0.2 render mode: the visible body is the server's
--     authoritative animal -- a SINGLE entity, no local copy. The connected
--     client re-applies this interpolated pose to that same animal every render
--     frame (applyPoseLocal, a local-only smoothing write; the co-op host skips
--     it because its in-process server half already writes the live pose). The
--     same pose also feeds HUD / sound / lights / camera, and the periodic
--     reconcile re-bases it on authority if the local write ever drifts.)
--
--   * DRIVEN loco (Ride.current): client-side prediction -- the SAME shared
--     Drive.step is re-run on the record, so input response is instant and the
--     motion follows the route. Snapshots VALIDATE the prediction: small errors
--     blend over BLEND_TIME; a large divergence (RESYNC_DIST / RESYNC_V -- loss
--     gap, obstacle stop, derail, stall) triggers an AUTHORITATIVE ROLLBACK to
--     the server snapshot, bridging the RENDER pose at RESYNC_SPEED for at most
--     ROLLBACK_DUR_MAX (teleport beyond ROLLBACK_SNAP).
--
--   * RE-BASE (`rk`): the ONE thing that legitimately throws all of the above away
--     -- join, re-entry into a distance band, a chunk re-stream, a re-rail. It is a
--     one-shot per player (MP_WIRE_PROTOCOL §3.1a) and it only ever arrives in a FULL
--     packet, because only a full packet carries an absolute distance to re-base ONTO.
--     Until 2026-08-21 the server tagged EVERY packet, which made both bullets above
--     dead code and was the whole of the judder: MP beta defect (S). Two guards below
--     keep this file correct against a server that still does.
--
--   * LOSS: a starved remote buffer (RESYNC_STARVE) asks the server for its
--     retained authoritative snapshot ring (resync -> history) and replays the
--     gap on truth instead of extrapolating indefinitely.
--
--   * Poses are APPLIED on OnRenderTick (every rendered frame) with the rider
--     pinned in the same frame, so camera and body never desync; the logic pose
--     (e.lastPose) is still refreshed every OnTick for collider/sound/lights.
--
-- The through-route (switch graph) is rebuilt on the client with the SAME
-- shared TrackGraph code as the server whenever a switch command arrives, so
-- both sides measure `distance` on the identical parameterization; a
-- pose-vs-snapshot mismatch self-heals by re-anchoring (world-space lerp only
-- as a last resort).
--
-- CARS (step 4a, 2026-09-21; ROLLING_STOCK_DESIGN part X). A train here may carry cars behind
-- her AND at her nose. What this file does with them: HER unit is found by kind, never as unit 1
-- (bindUnits, the head re-bind in apply, applyPoseLocal); every car is bound, re-bound after a
-- chunk cycle and let go of on its own timer (rebindUnits); every car is DRAWN by the shared
-- RR_Cars.draw from the render pass, after her pose -- trucks and couplers as this client's own
-- entities, ConsistPose at COUPLE_PIN, the couplers' fade, the `f` flag -- with drawCarBody as
-- the body writer; the tick re-writes every car body (repinBodies) and holds every part's
-- opacity; a car that leaves the composition, or a pruned record, takes its parts with it; the
-- combat shield covers every rr_ animal while the stray broom keeps its three types and measures
-- from every body of the train. 4b: the player's clamp and the local wall walk every unit. 4c:
-- each car's condition and wreck arrive (`c` / `w` in `u`, the `unit` event -- RR_Consist.
-- applyWire / readWire), the prediction weighs the train (RR_Train.mass) and is held by a car
-- off the rails or dead with the halo, the crash is heard at the car (`impact` u / x / y), and a
-- derailed train's cars stand on the rails at her mileage unless they came off themselves.
-- 4g: the prediction is held by the 3e permit (Client.consistEnv -- the driver by his own permit,
-- a passenger by the server's `hc`), with the halo, as in singleplayer.
-- NOT here yet: cuts (4d), coupling (4e), servicing (4f).
--***********************************************************************
if not isClient() then return end

require("Railroader/RR_Routes")
require("Railroader/RR_Spline")
require("Railroader/RR_Body")
require("Railroader/RR_Drive")
require("Railroader/RR_Engine")
require("Railroader/RR_TrackGraph")
require("Railroader/RR_Lights")
require("Railroader/RR_Consist")
require("Railroader/RR_Repair")   -- M6: the halo names the method the server applied
-- Task 2.M slice 2: the re-railing job rides the snapshot (js/jp/jf) and the attempt's
-- arithmetic comes back in `rerailwork`. Both are read through the pure rule -- the same
-- one the menu, the tooltip and the timed action use -- so a client cannot describe a
-- procedure different from the one the server is running.
require("Railroader/RR_Rerail")
-- REQUIRED, not hoped for. The stray sweep asks RR.MPRules.strayVerdict what is
-- garbage, and a nil there makes the sweep a silent no-op -- which is exactly how it
-- was first written and exactly what the harness caught: 0 of 16 leftovers removed,
-- with nothing anywhere saying why. A dependency that fails quiet is worse than one
-- that fails loud.
require("Railroader/RR_MPRules")
require("Railroader/RR_SeatHold")   -- a remote rider on the cab floor falls on OUR screen too

-- REBASE_ON_DELTA: live A/B for MP beta defect (S). true restores the pre-2026-08-21
-- client, which honoured `rk` on a delta packet -- i.e. it reproduces the judder against
-- an un-updated server without a rebuild. See the re-base block in apply().
-- FORCE_POSE: write our animals' positions the way vanilla writes a carried body
-- (setForceX/setForceY), not with a bare setX. See writeBodyForce -- MP beta defect
-- (V). false restores the pre-2026-08-22 write for a live A/B.
-- PREDICT_THROUGH_BRIDGE: keep the local sim RUNNING while a rollback's render bridge
-- plays. ON since 2026-08-22, and it is the fix for MP beta defect (V) -- turned on by a
-- MEASUREMENT rather than by an argument, after two hypotheses in this same chase were
-- changed on reasoning and both missed. The clean A/B, one minute at line speed each way,
-- counters zeroed between:
--
--                                   freeze ON (shipped)   PREDICT_THROUGH (this)
--   worst drift between writes            10.055 tiles            0.001
--   worst gap to authority                11.48  (>10!)           5.72
--   sim frozen                            22.3 %                  0.8 %
--   ground lost to the freeze            297.4  tiles            15.8
--
-- `drift` is what the ENGINE did to the body between two of our writes: past ten tiles of
-- gap it teleports a replicated animal (NetworkPlayerAI.java:470), and that teleport was
-- the judder -- on the carbody, which is replicated, and not on the bogies, which are
-- local. Ten tiles to a thousandth of one is the whole defect closed.
--
-- Set false to reproduce the old behaviour live (no restart, no rebuild).
local Client = { pending = {}, reserves = {}, REBASE_ON_DELTA = false, FORCE_POSE = true,
                 PREDICT_THROUGH_BRIDGE = true,
                 -- LEAD_TOLERANT: allow the rollback threshold to grow with speed, on the
                 -- argument that a predicting client is LEGITIMATELY ahead of a snapshot by
                 -- (its age x v). Default OFF: the argument has not survived arithmetic yet
                 -- -- burst delivery accounts for about +-1.1 tiles at line speed and the
                 -- measured offset is 3.5, so raising the threshold now would hide a
                 -- divergence rather than tolerate a known one. The counters below are here
                 -- to settle that first.
                 -- ARMED 2026-08-26 (MP beta defect (AC)), on the measurement it was
                 -- waiting for. The note above said raising the threshold while errV sat
                 -- at 5.6 m/s would hide a divergence rather than tolerate a known one --
                 -- and it would have. Defect (W) took errV to zero; defect (AB) took the
                 -- mileage frames apart. What is left is a clean, one-sided timing lead,
                 -- and the owner's log measures it: **36 rollbacks in one drive, 36 of
                 -- them with the client AHEAD, every one with |errV| < 0.4 m/s** -- mean
                 -- errD 3.76, max 6.51, against a flat threshold of 3.00. Identical
                 -- speeds and a position offset is not a divergence, it is the transport
                 -- delay plus the server's 10 Hz frame (GameServer.java:822) written in
                 -- tiles; at 14 m/s one server frame IS 1.4 of them.
                 --
                 -- So the ordinary lead goes back to the BLEND, which eases it away over
                 -- BLEND_TIME and is invisible, instead of to a rollback, which snaps the
                 -- sim and bridges the render -- and the bridge is what the player sees.
                 -- errV is deliberately NOT widened: a speed disagreement is never
                 -- explained by latency, so a real divergence (obstacle stop, stall,
                 -- derail) still trips RESYNC_V within a snapshot.
                 --
                 -- 0.30 s is sized off that log with headroom: 7.2 tiles at 14 m/s, 9.0
                 -- at 20 -- above the 6.51 worst case seen, and clamped to the bridge's
                 -- own reach. `LEAD_TOLERANT = false` restores the flat 3.0 tiles, live,
                 -- for an A/B.
                 LEAD_TOLERANT = true, LEAD_ALLOWANCE = 0.30,
                 errDSum = 0, errDN = 0, errDMax = 0, arrGapSum = 0, arrGapN = 0, arrGapMax = 0,
                 -- Freeze accounting (MP beta defect (V), 2026-08-22). See report().
                 simRan = 0, simFrozeBridge = 0, simFrozeLock = 0, simLostTiles = 0,
                 -- PREDICTION CLOCK (MP beta defect (BD), 2026-09-06) -- the measurement
                 -- the freeze accounting above could never take, because it counts
                 -- FREEZES and this defect is the sim running SLOW. `simSec` is game
                 -- seconds actually integrated, `realSec` is wall-clock seconds the
                 -- driven block was entered over; the two diverging IS the defect, and
                 -- during the run that produced it they read 0.0% frozen while the sim
                 -- was doing one second in ten.
                 simSec = 0, realSec = 0, starveFrames = 0, starveWorstMs = 0,
                 starveTiles = 0,
                 -- How long a frame may take before we stop pretending to predict.
                 --
                 -- IT IS A REAL-CLOCK NUMBER ON PURPOSE. `GameTime.getMultiplier` folds
                 -- in `fpsMultiplier = 60/fps`, which is how PZ makes a per-frame update
                 -- frame-rate independent -- but `FPSTracking.java:39-42` CLAMPS that
                 -- factor at 5.0, so below ~12 fps the engine itself stops compensating
                 -- and every consumer of the multiplier, ours included, silently runs in
                 -- slow motion. A dt derived from the multiplier therefore cannot detect
                 -- its own starvation; only a clock outside the engine's own accounting
                 -- can. 0.10 s is one frame at 10 fps, comfortably below the clamp.
                 PRED_STARVE_MS = 100,
                 -- Sub-steps a single long frame may be split into before we give up and
                 -- follow authority instead. The cap on ONE step stays DT_MAX (a 20 m
                 -- integration step tunnels the pose through a corner); what changes is
                 -- that the leftover is no longer thrown away.
                 PRED_SUBSTEPS_MAX = 8,
                 -- false = the pre-2026-09-06 behaviour (one capped step, no dead
                 -- reckoning), live, for an A/B against this fix.
                 PRED_CATCHUP = true,
                 -- 2026-10-22 (#12, solo measurement): a frame past PRED_STARVE_MS is stepped by
                 -- the REAL clock; only one past PRED_STARVE_MAX_MS follows the server. false =
                 -- (BD)'s hand-over at PRED_STARVE_MS, which jerked her back by the lead each time.
                 PRED_REALTIME = true, PRED_STARVE_MAX_MS = 1000, realtimeFrames = 0,
                 -- 2026-10-22 (#12, second solo measurement): carry the server's mileage forward by
                 -- v x `ar` (its sim's arrears) before comparing -- see the ridden branch of apply.
                 SERVER_BACKLOG = true, SERVER_BACKLOG_MAX = 1.0, backlogN = 0, backlogWorst = 0,
                 -- ...and the blend that absorbs the rest is rate-limited (see the tick's blend).
                 BLEND_RATE_CAP = true, BLEND_RATE_FRAC = 0.15, BLEND_RATE_MIN = 1.5, blendCapped = 0,
                 -- 2026-11-05: a REMOTE train's catch-up cap is at least this many times her own speed
                 -- (bufferPose) -- above RESYNC_SPEED's 25 tiles/s she used to be drawn further behind every second
                 CATCHUP_OWN_SPEED = true, CATCHUP_OWN_MARGIN = 1.25,
                 errDBig = 0,
                 rebases = 0, rebasesFull = 0, rebasesIgnored = 0,
                 -- Prediction telemetry, printed by Client.report(). Counted rather
                 -- than merely logged since 2026-08-17: the beta's decisive number was
                 -- a rollback storm, and it took reading a 3,071-line log afterwards
                 -- to see it.
                 rollbacks = 0, lastErrD = 0, lastErrV = 0,
                 -- Rollback prints are rate-limited (defect (AB): 1854 identical lines in
                 -- one evening, one per snapshot). The SUPPRESSED count is what keeps the
                 -- limiter from becoming the next thing that hides a storm.
                 rollbacksQuiet = 0,
                 -- Route re-anchors run from the packet path, and the ones we DECLINED to
                 -- run because the last one could not be healed. A rising `healsSkipped`
                 -- means this client is drawing a locomotive off the wire and knows it.
                 heals = 0, healsSkipped = 0,
                 -- Seconds a record waits before trying to re-anchor again after a heal
                 -- that did NOT fit (defect (AB)). A re-anchor is the most expensive call
                 -- on the packet path; retrying it 20 times a second against a mismatch
                 -- that cannot be healed is what three frames a second looks like.
                 -- 0 restores the old behaviour, live, for an A/B.
                 RETRY_QUIET = 5.0,
                 -- How many times the engine swapped the locomotive's Java object under
                 -- us (defect (D)). Counted because a chunk cycle is invisible from the
                 -- outside and this is the only place it shows.
                 rebinds = 0,
                 -- Interpolation health (defect (K)): snapshots dropped because the
                 -- playout queue was full. On a healthy link this should stay at 0.
                 snapDrops = 0,
                 -- Defect (O)'s two neighbours, measured rather than argued about:
                 -- how far the engine drags a replicated body between our writes,
                 -- and how near the drawn locomotive gets to the engine's own
                 -- 10-tile animal teleport. Both should stay small; see onRender.
                 worstDrift = 0, worstSnapGap = 0,
                 -- Defect (P): how often the engine's fade actually reached the screen,
                 -- and how dark it got. Both must stay at 0 / 1.00 while the locomotive
                 -- is on screen behind you; a dipping number IS the flicker, measured
                 -- (see pinAlphaAll).
                 alphaDips = 0, alphaWorst = 1.0 }

-- Defect (N) part 2, the sweep's pacing. DECLARED HERE, above `apply`, and that is not
-- tidiness: `apply` resets these on a rebind, and a Lua local referenced above its own
-- definition compiles to a nil GLOBAL -- the reset would have written somewhere nothing
-- reads, and the back-off would simply never have gone fast again. The same rake
-- `leakWatch` in RR_Sound is declared early for. The sweep itself lives further down,
-- with the note on what it costs.
local SHIELD_FAST = 30             -- ticks (~0.5 s at 60 fps) while sweeps keep finding work
-- a car's part must be missing this many walks in a row before its set is rebuilt (2026-09-22)
Client.PART_MISS_SWEEPS = 3
-- ticks between extra `ready` asks while snapshots cannot be decoded (2026-09-23)
Client.READY_RETRY_TICKS = 60
-- false = leave a car truck/coupler no record holds where it stands (the pre-2026-09-22 rule)
Client.PART_ORPHAN_SWEEP = true
local SHIELD_SLOW = 300            -- ticks (~5 s) once a sweep comes back clean
local shieldTick, shieldEvery, shieldTotal = 0, SHIELD_FAST, 0
Client.LEDGER_SWEEP_MS = 250       -- run 5: the part ledger swept on its own (0 = only with the world walk)
-- kickSweep(): a composition changed (consist / cut / coupled / uncoupled): walk the world on the next
-- tick and keep the fast cadence, rather than wait out a 5 s idle stretch with the old parts standing
function Client.kickSweep() shieldTick, shieldEvery = SHIELD_FAST, SHIELD_FAST end

-- THE STRAY SWEEP (2026-08-23). Declared here for the same reason as the three above:
-- these are read inside shieldWorld, which is compiled long before anything that sets
-- them, and a local referenced above its own definition compiles to a nil GLOBAL.
local strayTotal, truckResets = 0, 0
local carPartResets = 0          -- 4a: a car's trucks/couplers rebuilt after they left the world
local carPartOrphans = 0         -- 2026-09-22: car trucks/couplers no record owns, swept

-- v1.0.18: debug logging OFF by default. RR.dbgLog = true (client or server
-- console) re-arms the [Railroader-dbg] prints + the CLIENT heartbeat; with
-- it off, normal play logs only the mod's regular lifecycle lines.
RR.dbgLog = RR.dbgLog or false
local function dbg(fmt, ...)
    if RR.dbgLog then print(string.format("[Railroader-dbg] " .. fmt, ...)) end
end

-- Interpolation tunables.
local INTERP_QUEUE_MAX  = 6      -- pending snapshots before dropping the oldest (burst catch-up)
local BLEND_TIME        = 0.2    -- s: driven-loco correction window (distance + speed)
local RESYNC_DIST       = 3.0    -- tiles: driven-loco distance error that forces a server resync
local RESYNC_V          = 2.0    -- m/s: driven-loco speed error that forces a server resync
local RESYNC_SPEED      = 25.0   -- tiles/s cap for visual recovery (rollback bridge / catch-up)
local ROLLBACK_DUR_MIN  = 0.08   -- s
local ROLLBACK_DUR_MAX  = 0.35   -- s
local ROLLBACK_SNAP     = 10.0   -- tiles: beyond this the rollback teleports instead of bridging
local HOLD_EXTRAP_DELAY = 0.1    -- s: buffer-starved grace before extrapolating
local EXTRAP_CAP        = 0.25   -- s: max capped extrapolation past the last snapshot
local LAG_CAP           = 0.12   -- s: max remote-render playout delay per segment (sparse bands)
Client.BODYLESS_APPLY = true -- run 5: a train whose head object is missing still takes its state (apply)
-- holdsLocalDeck(rec): is the local player standing on (or riding) one of this record's cars?
function Client.holdsLocalDeck(rec)
    local c = RR.CarInteriorClient and RR.CarInteriorClient.cur
    if not (c and c.id and rec and rec.units) then return false end
    for _, u in ipairs(rec.units) do if u.id == c.id then return true end end
    return false
end
local STALE_PRUNE_TICKS = 480    -- ~8 s without a snapshot: prune a stale remote record (sound-stacking fix)
local ROUTE_TOL         = 1.5    -- tiles: client-route vs snapshot pose mismatch -> reanchor
local BIAS_TOL          = 4.0    -- tiles: how far off our centreline a snapshot may be and
                                 -- still be allowed to teach us the mileage offset

local RESYNC_STARVE     = 0.6    -- s: remote buffer starved this long -> fetch server history
local PRED_LOCK_TIME    = 1.5    -- s: hold client prediction after a rollback (released early when the server moves)
local SOUND_RANGE       = 200    -- tiles: run Sound.update up to the horn's max range (doc §7.1);
                                 -- per-class falloff inside RR_Sound (50/100/200 tiles)
local LIGHT_RANGE       = 70     -- tiles: observer renders remote headlights inside the mid band
local RENDER_RANGE      = 100    -- tiles: match the server's FAR band; beyond = no packets (doc §7 LOD)

local frameDt = 1 / 60           -- seconds since the last render frame (set in onRender)
local recAcc = 0                 -- periodic authoritative-render reconcile timer (v1.0.3f)

-- v1.0.16: client-relative tick counter (OnTick calls). Records stamp their own
-- "_lastSeen" with this. Do NOT compare it against the server's sim tick
-- (s.tick) -- the two clocks have different origins (the server's starts at
-- boot, this one at client load), so `ticks - _lastTick` was already > 8s the
-- moment any record was created, and the stale-prune deleted every record on
-- the next tick. E only worked in the same-frame window between apply() and
-- the prune -- the "you have to time E to a tick" symptom.
local clientTicks = 0

-- v1.0.3f: periodic full-authority render check. Every RECONCILE_EVERY seconds the
-- rendered model's position AND orientation are verified against the newest server
-- snapshot and re-based on it when they drifted -- heals the edge cases where the
-- server is normal but a client render got stuck (chunk re-stream, stale route
-- anchor, un-healed prediction). No-op while the render already matches, so correct
-- play never gets a periodic nudge (no jitter).
local RECONCILE_EVERY = 2.0    -- s
local RECONCILE_DIST  = 1.5    -- tiles: position error that heals
local RECONCILE_ANG   = 0.35   -- rad (~20 deg): orientation error that heals

-- pendingComp[id] = { u = <wire list or nil> }: the last composition heard for a train this
-- client has no record for yet (4a). Consumed when the record is built; cleared by a full packet.
Client.pendingComp = Client.pendingComp or {}

function Client.sendControl(e)
    local player = getPlayer()
    if not (player and e and e.id) or e.passenger then return end
    -- Doc §4.1: every control command carries a client seq; the server echoes the
    -- last accepted seq in the state stream (lastCmdSeq) as the ack.
    -- v1.0.2 (rate-limit fix): the old code re-sent the SAME state every 3rd tick
    -- (~20/s) plus one command per W/S/R/F key edge. A driver working the throttle
    -- then exceeded the server's 25/s guard ("control rejected: command rate
    -- exceeded") and every rejection rolled the levers back on the client. Control
    -- is state, not an event stream, and the channel is TCP: only send when the
    -- state actually changed. The server keeps the flood guard; this makes legit
    -- driving fit comfortably under it.
    local args = {
        id = e.id, throttle = e.throttle, reverser = e.reverser, brake = e.brakeInput,
        horn = e.snd and e.snd.hornOn and true or false,
        -- v1.0.11: stop WINS over start when both latches are held (a W then S
        -- burst, or a stale latch on a phantom remount). Sending both in one
        -- command made the server force-start then immediately stop the engine,
        -- and the retry loop re-fired the catch/stop one-shots repeatedly.
        start = e._starting and not e._stopping and true or false,
        stop = e._stopping and true or false,
        head = e.lightState and e.lightState.head, cab = e.lightState and e.lightState.cab,
    }
    local key = table.concat({ args.throttle or 0, args.reverser or 0, args.brake or 0,
        args.horn and 1 or 0, args.start and 1 or 0, args.stop and 1 or 0,
        args.head or -1, args.cab and 1 or 0 }, ":")
    if e._sentKey == key then return end
    e._sentKey = key
    e._sendSeq = (e._sendSeq or 0) + 1
    args.seq = e._sendSeq
    sendClientCommand(player, "RailroaderMP", "control", args)
end

-- sendCabLight(e): a PASSENGER's dome switch (owner, 2026-10-22). His control packet is refused at the
-- seat, so the dome goes on its own command; the server applies it for anybody aboard that cab.
function Client.sendCabLight(e)
    local player = getPlayer()
    if not (player and e and e.id and e.lightState) then return end
    sendClientCommand(player, "RailroaderMP", "cablight", { id = e.id, on = e.lightState.cab and true or false })
end

-- `role` is the seat the player ASKED for: "driver", "passenger", or nil for "whichever
-- you have" -- which is what the controller's interact prompt sends, having only one
-- button to say it with. The server is still the one that decides; this only stops it
-- having to guess, so that a man who chose to ride along is not handed the controls and a
-- man who chose the controls is not quietly seated on the walkway instead. Absent (nil)
-- is deliberately the OLD behaviour, exactly: driver's seat if free, else the lowest free
-- passenger seat.
function Client.board(e, role, door)
    local player = getPlayer()
    if player and e and e.id then
        -- Task 3.H W7c: `door` = the cab door he climbs in by (the server seats him only latched at its landing)
        sendClientCommand(player, "RailroaderMP", "board", { id = e.id, role = role, door = door })
    end
end

--------------------------------------------------------------------------
-- requestResync: ask the server for the authoritative snapshots newer than this
-- record's last accepted tick, to re-base the interpolation buffer after a loss
-- gap. Reply arrives as command "history".
--------------------------------------------------------------------------
function Client.requestResync(e)
    local player = getPlayer()
    if not (player and e and e.id) then return end
    sendClientCommand(player, "RailroaderMP", "resync", { afterTick = e._lastTick or 0 })
end

--------------------------------------------------------------------------
-- requestRerail(e): admin-only recovery -- ask the server to put a derailed loco
-- back on the rails. The right-click entry only exists for isAdmin() players
-- (RR_RerailMenu); the server re-validates the access level anyway, so a forged
-- command from a non-admin gets "rejected".
--------------------------------------------------------------------------
-- sendBell(e): state the bell to the server, which owns it and tells everyone else
-- (defect (G), 2026-08-17). Its own command rather than a field on the control packet:
-- the control packet is rate-limited and de-duplicated by a key built from the eight
-- control fields, and a bell is neither a control nor something that should be dropped
-- because the throttle happened not to move.
-- sendUncouple(e, a, b) -> true when sent (step 4d): the commit of RR_UncoupleAction's bar. `a` / `b`
-- are the animal ids of the two units at the joint -- addresses, not an index (RR_Coupling.jointOf).
function Client.sendUncouple(e, a, b)
    if not (e and e.id and a ~= nil and b ~= nil) then return false end
    local ok = pcall(function()
        sendClientCommand(getPlayer(), "RailroaderMP", "uncouple", { id = e.id, a = a, b = b })
    end)
    Client.uncoupleAsks = (Client.uncoupleAsks or 0) + 1
    return ok
end

function Client.sendBell(e)
    local player = getPlayer()
    if not (player and e and e.id) then return end
    sendClientCommand(player, "RailroaderMP", "bell",
                      { id = e.id, on = e.snd and e.snd.bellOn and true or false })
end

-- A standing CUT is named as one (step 4f, F5): it has no locomotive, and the server finds it
-- among its cuts rather than its trains. A train's lift lifts her AND her cars off the rails.
Client.liftAsked = {}            -- run 4 #17: the lifts this client asked for (the halo is his alone)
function Client.requestRerail(e)
    local player = getPlayer()
    if player and e and e.id then
        Client.liftAsked[e.id] = true
        if e.isCut then
            sendClientCommand(player, "RailroaderMP", "rerail", { cut = e.id })
        else
            sendClientCommand(player, "RailroaderMP", "rerail", { id = e.id })
        end
    end
end

--------------------------------------------------------------------------
-- Wire decode (doc §4.2): the server's hot broadcast is delta-encoded --
-- distance as an int16 millimetre delta, controls as one packed byte, engine /
-- lights fields omitted when unchanged. decodeWire() turns it back into the
-- full snapshot shape apply() expects.
--------------------------------------------------------------------------
local lastWireDist = {}

--------------------------------------------------------------------------
-- Client.decodeOrdered(s, out) -> out, or nil when the packet must not be applied (run 4 #12/#22).
-- See the note in decodeWire: our packets are RELIABLE but NOT ORDERED. Per locomotive id:
--   fullTick/fullDist -- the newest FULL packet by tick (an absolute mileage);
--   sum               -- every delta (mm) SENT AFTER it, summed whatever order they arrived in;
--   hist              -- the recent deltas by tick, so a full that arrives LATE (after deltas sent
--                        after it) re-bases on exactly the ones that follow it;
--   newest            -- the newest tick applied: an older packet is LATE and is not applied;
--   fieldTick / carry -- a late packet's change-only fields (engine, lights, job...) the newer ones
--                        did not carry are handed to the next applied packet; the server sends such a
--                        field ONCE per change, so dropping it would lose the change for good.
-- A FULL packet older than WIRE_RESET_TICKS behind the newest is a new tick origin (a harness, a server
-- that restarted under a connected client), not a late packet.
--------------------------------------------------------------------------
Client.WIRE_ORDER       = true
Client.WIRE_RESET_TICKS = 600      -- 10 s of server ticks: later than this is not "late", it is a new origin
Client.WIRE_HIST        = 64       -- deltas kept per locomotive for a late full to re-base on
Client.wire = Client.wire or {}
Client.wireLate, Client.wireLateWorst, Client.wireCarried, Client.wireStaleDeltas = 0, 0, 0, 0
Client.WIRE_CHANGE_KEYS = { "engineOn", "enginePhase", "warmupTime", "fuel", "battery", "condition",
    "fuelQuality", "primeTime", "crankTime", "frame", "consistHeld", "stranded", "head", "cab",
    "jobStage", "jobPass", "jobFails", "jobCrew" }

function Client.wireReset(id)
    Client.wire[id] = nil
    lastWireDist[id] = nil
end

function Client.decodeOrdered(s, out)
    local id, T = s.id, tonumber(s.tick) or 0
    local W = Client.wire[id]
    if W and s.dist ~= nil and W.newest and T < W.newest - (Client.WIRE_RESET_TICKS or 600) then
        Client.wireReset(id); W = nil
    end
    if not W then
        W = { hist = {}, sum = 0, fieldTick = {}, carry = {} }
        Client.wire[id] = W
    end
    if s.dist ~= nil then
        if W.fullTick == nil or T > W.fullTick then
            W.fullTick, W.fullDist = T, s.dist
            -- deltas that arrived EARLY -- sent after this full -- stay; everything older is in it
            local h, k, sum = W.hist, 1, 0
            for i = 1, #h do
                local r = h[i]
                if r.t > T then h[k] = r; k = k + 1; sum = sum + r.d end
            end
            for i = #h, k, -1 do h[i] = nil end
            W.sum = sum
        end
    elseif s.d ~= nil then
        if W.fullTick == nil then
            -- NO BASELINE: A DELTA CARRIES NO ABSOLUTE ANYTHING, so it cannot be decoded and is
            -- dropped -- and until 2026-09-23 it was dropped SILENTLY and nothing asked for the
            -- full packet that would end it (see the old decoder's note below). Counted here and
            -- asked for in the tick, where the rate limit lives. KEPT in `hist` all the same: the full
            -- packet may be OLDER than this delta (sent first, delivered later), and then it re-bases
            -- on exactly the deltas sent after it -- this one included.
            Client.noBaseDrops = (Client.noBaseDrops or 0) + 1
            Client.wantFull = true
            local h = W.hist
            h[#h + 1] = { t = T, d = s.d }
            if #h > (Client.WIRE_HIST or 64) then table.remove(h, 1) end
            return nil
        end
        if T > W.fullTick then
            W.sum = W.sum + s.d
            local h = W.hist
            h[#h + 1] = { t = T, d = s.d }
            if #h > (Client.WIRE_HIST or 64) then table.remove(h, 1) end
        else
            Client.wireStaleDeltas = Client.wireStaleDeltas + 1   -- already inside a newer full
        end
    end
    if W.fullTick then
        out.distance = W.fullDist + W.sum / 1000
        lastWireDist[id] = out.distance
    end
    local keys = Client.WIRE_CHANGE_KEYS
    if W.newest and T < W.newest then
        -- LATE: never applied. What it changed that nothing newer has re-stated waits for the next one.
        Client.wireLate = Client.wireLate + 1
        local by = W.newest - T
        if by > Client.wireLateWorst then Client.wireLateWorst = by end
        if not Client._lateSaidTick or (clientTicks - Client._lateSaidTick) >= 60 then
            Client._lateSaidTick = clientTicks
            print(string.format("[Railroader] loco %s: a state packet arrived %.0f server ticks LATE (%d so far)"
                .. " -- not applied; the wire is reliable but not ordered.", tostring(id), by, Client.wireLate))
        end
        for i = 1, #keys do
            local k = keys[i]
            local v = out[k]
            if v ~= nil and (W.fieldTick[k] == nil or W.fieldTick[k] < T) then
                W.carry[k], W.fieldTick[k] = v, T
            end
        end
        return nil
    end
    W.newest = T
    for i = 1, #keys do
        local k = keys[i]
        if out[k] ~= nil then
            W.fieldTick[k], W.carry[k] = T, nil
        elseif W.carry[k] ~= nil then
            out[k], W.carry[k] = W.carry[k], nil
            Client.wireCarried = Client.wireCarried + 1
        end
    end
    return out
end

local function decodeWire(s)
    local out = {
        id = s.id, tick = tonumber(s.tick) or 0,
        simTime = s.simTime, wall = s.wall, game = s.game,
        routeId = s.rid, rk = s.rk and true or false,
        driver = s.drv, passengers = s.pax or {}, derailed = s.dr and true or false,
        v = s.v or 0, ne = s.ne or 0, bl = s.bl or 0,
        notchEff = s.ne or 0, brakeLevel = s.bl or 0,
        x = s.x or 0, y = s.y or 0, z = s.z or 0,
        dirX = s.dx or 0, dirY = s.dy or 0,
        lastCmdSeq = tonumber(s.lc) or 0,
        -- (AV) the cab locker is about to change address -- stop accepting transfers
        -- for it and answer `lockerack` when this client holds none. Absent => false,
        -- which is the wire's grammar and the state a locomotive is in almost always.
        lockerHold = s.lb and true or false,
        -- 5c-2: the men RIDING on this train's car decks, { {o, a, u, w} } -- a frame field like `lb`:
        -- present while anybody rides, absent = nobody (never "unchanged")
        deckRiders = s.dk,
        -- Task 3.H W7-0: HER cab doors, frame fields like `dk` -- absent = both whole and shut
        locoDoors = s.ld, locoDoorHealth = s.ldh,
        -- run 4 #12: how far this snapshot's sim stands behind the server's wall clock (s); a frame
        -- field -- absent = the server is keeping up, never "unchanged"
        backlog = (tonumber(s.ar) or 0) / 1000,
    }
    -- THE WIRE IS NOT ORDERED (run 4 #12/#22, 2026-10-22). Every one of our state packets is a
    -- ClientCommand, and that packet type is PacketReliability_RELIABLE = 2 -- delivered, but NOT in
    -- order (PacketTypes.java:480 `ClientCommand(1, 2, ...)`, RakNetPeerInterface.java:43; the live
    -- 42.21 jar's <clinit> says the same). A lost packet is resent and arrives AFTER newer ones, and
    -- this decoder read every packet as the newest: the late one was decoded against the wrong base,
    -- applied with ITS old position and the current mileage, and the self-heal measured a numbering
    -- offset out of that pair -- Drew's run-4 log alternates a true bias (-0.56) with false ones
    -- (+2.17, +4.35, +6.13) packet by packet, and the driver was rolled back to where she had been
    -- half a second earlier and then forward again. So the mileage is rebuilt from the TICKS: the
    -- newest FULL packet plus every delta sent after it, whatever order they came in (a delta is
    -- relative to the previous packet SENT to this player, so the sum is exact) -- and a packet older
    -- than one already applied is never applied: its change-only fields are handed to the next one,
    -- unless a newer packet already set them (Client.decodeOrdered, at the END of this function, once
    -- every field is decoded). Knob Client.WIRE_ORDER = false -> the old decoder, below.
    if Client.WIRE_ORDER then
        -- the ordered decoder rebuilds the mileage itself
    elseif s.dist ~= nil then
        out.distance = s.dist
        lastWireDist[s.id] = s.dist
    elseif s.d ~= nil then
        local base = lastWireDist[s.id]
        if base == nil then
            -- NO BASELINE: A DELTA CARRIES NO ABSOLUTE ANYTHING, so it cannot be decoded and is
            -- dropped -- and until 2026-09-23 it was dropped SILENTLY and nothing asked for the
            -- full packet that would end it. A client joining gets its welcome from its own
            -- `ready`, and after the first one that is a 300-TICK heartbeat: on a machine at
            -- 30 fps the locomotive then stood with no bogies (and, in 2026-09-21's report, with
            -- her cars skewed) for TEN SECONDS, because the record that draws them did not exist
            -- yet. Counted here and asked for in the tick, where the rate limit lives.
            Client.noBaseDrops = (Client.noBaseDrops or 0) + 1
            Client.wantFull = true
            return nil
        end
        out.distance = base + s.d / 1000
        lastWireDist[s.id] = out.distance
    end
    if s.c ~= nil then
        out.throttle = s.c % 16
        out.reverser = math.floor(s.c / 16) % 4 - 1
        out.brakeInput = math.floor(s.c / 64) % 2
    else
        out.throttle, out.reverser, out.brakeInput = s.t or 0, s.r or 0, s.b or 0
    end
    if s.eo ~= nil then out.engineOn = s.eo and true or false end
    if s.ep ~= nil then out.enginePhase = s.ep end
    if s.wt ~= nil then out.warmupTime = s.wt end
    if s.ef ~= nil then out.fuel = s.ef end
    if s.eb ~= nil then out.battery = s.eb end
    if s.ec ~= nil then out.condition = s.ec end
    if s.eq ~= nil then out.fuelQuality = s.eq end   -- stale diesel: defect (F). The catch
                                                     -- is rolled on the SERVER since
                                                     -- 2026-08-19; this feeds the cab's
                                                     -- own RR.Ride.startReport().
    -- The start sequence's two timers, for the control stand's starter bar. A FULL
    -- packet is self-describing, so their absence there means the DEFAULT (0) and is
    -- applied as such; in a delta, absence means unchanged, like every other
    -- change-only field. `c` present is the discriminator (docs/MP_WIRE_PROTOCOL.md).
    -- `fc` = the FRAME (REPAIR_DESIGN §7), the same full/delta grammar as epr/ecr below:
    -- absent from a FULL packet = the default, 1.0; absent from a delta = unchanged.
    if s.c == nil then
        out.frame = tonumber(s.fc) or 1
    elseif s.fc ~= nil then
        out.frame = s.fc
    end
    -- `hc` = traction HELD by the 3e permit (step 4g), the same grammar: absent from a FULL
    -- packet = false (nobody is refused), absent from a delta = unchanged. The DRIVER's permit,
    -- which is what a passenger's prediction has to follow and cannot read for itself.
    if s.c == nil then
        out.consistHeld = s.hc and true or false
    elseif s.hc ~= nil then
        out.consistHeld = s.hc and true or false
    end
    -- `st` = STRANDED (Task 3.E §3.3), the same grammar: no registered rail under her, she holds.
    if s.c == nil then
        out.stranded = s.st and true or false
    elseif s.st ~= nil then
        out.stranded = s.st and true or false
    end
    if s.c == nil then
        out.primeTime, out.crankTime = tonumber(s.epr) or 0, tonumber(s.ecr) or 0
    else
        if s.epr ~= nil then out.primeTime = s.epr end
        if s.ecr ~= nil then out.crankTime = s.ecr end
    end
    if s.hd ~= nil then out.head = s.hd end
    if s.cb ~= nil then out.cab = s.cb and true or false end
    -- THE RE-RAILING JOB (Task 2.M slice 2, MP_WIRE_PROTOCOL 3.4). Exactly the
    -- `epr`/`ecr` shape and for exactly the reason set out there: a FULL packet is
    -- self-describing, so absence means the DEFAULT -- which here is a fresh job, i.e.
    -- Rerail.newJob() -- and in a DELTA absence means unchanged, like every other
    -- change-only field. `c` present is the discriminator. Getting that backwards would
    -- make a locomotive somebody has worked for four hours read as untouched on the first
    -- delta after a full packet, which is the same class of mistake as `u` in a delta.
    if s.c == nil then
        out.jobStage = tonumber(s.js) or 1
        out.jobPass  = tonumber(s.jp) or 0
        out.jobFails = tonumber(s.jf) or 0
        out.jobCrew  = s.jc or ""            -- run 4 #15: who is on her crew; absent = nobody
    else
        if s.js ~= nil then out.jobStage = tonumber(s.js) end
        if s.jp ~= nil then out.jobPass  = tonumber(s.jp) end
        if s.jf ~= nil then out.jobFails = tonumber(s.jf) end
        if s.jc ~= nil then out.jobCrew  = s.jc end
    end
    -- COMPOSITION (M2, docs/MP_WIRE_PROTOCOL.md §3). `c` is the discriminator
    -- between the two kinds of packet, and it costs nothing because it is already
    -- there: the controls byte exists ONLY in a delta. In a FULL packet, absence
    -- means default, so an absent `u` means "the consist is the head alone"; in a
    -- DELTA, absence means unchanged, and `u` is never sent at all. Getting that
    -- backwards would make a train silently shed its cars on the first delta after
    -- it coupled, so it is flagged explicitly rather than inferred at the use site.
    out.full = (s.c == nil)
    out.units = s.u
    if Client.WIRE_ORDER then return Client.decodeOrdered(s, out) end
    return out
end

-- Animal types that are DECORATION and can never be a wire id: the two bogies a client
-- builds for itself (M5, RR_Trucks) and the invisible collider segments. The scan below
-- matches on getAnimalID(), which IsoAnimal.init seeds with `Rand.Next(10000)`
-- (IsoAnimal.java:1523) -- so a locally built truck can collide with a locomotive's id
-- about once in ten thousand, and the loser would be the locomotive. Skipping the types
-- that are never addressed over the wire costs one comparison and removes the case.
-- STEP 4a (2026-09-21): a CAR's truck and coupler are decoration too -- this client builds them
-- for itself (RR_Cars.draw) and no wire ever names one. The car's BODY (rr_car_box) is not: it
-- is a server animal and its id is a unit id in the `u` list.
local DECORATION = { rr_truck = true, rr_collider = true,
                     rr_car_truck = true, rr_car_coupler = true,
                     rr_lframe = true, rr_lcoupler = true,
                     -- Task 3.H W0: her cab's inside and its two doors (RR_Trucks)
                     rr_lcabint = true, rr_ldoorf = true, rr_ldoorr = true, rr_lseate = true,
                     -- Task 3.G item 1: her body pieces under a 3D renderer (RR_BodyPieces)
                     rr_lbody1 = true, rr_lbody2 = true, rr_lbody3 = true, rr_lbody4 = true }
-- 2026-09-25: and every part the cut-away spawns (RR_CutawayClient: her frame, a car's floor) --
-- built by this client for itself, never a wire id. Asked by function because a car kind's
-- floor type is only known once the kind is.
local function decoration(ty)
    if DECORATION[ty] then return true end
    -- 5-0 (2026-09-27): every car kind's trucks, couplers and sliding doors, read off KINDS -- the
    -- 40-ft boxcar's four part types were missing from the hand-kept set above (audit W1)
    if RR.Consist and RR.Consist.isPartType and RR.Consist.isPartType(ty) then return true end
    -- Task 3.F phase 9-0: a car's INSIDE SET (rr_cbs_* / rr_bx40s_*) is decoration too -- asked of
    -- RR_CarInteriorClient and not of RR_Consist.isPartType, whose answer also arms the orphan sweep
    local CI = RR.CarInteriorClient
    if CI ~= nil and CI.isPartType ~= nil and CI.isPartType(ty) == true then return true end
    -- Task 3.G item 1: every body/car piece (RR_BodyPieces, RR_PieceDefinitions) -- built here
    local BPm = RR.BodyPieces
    if BPm ~= nil and BPm.isPartType ~= nil and BPm.isPartType(ty) == true then return true end
    local CC = RR.CutawayClient
    return CC ~= nil and CC.isPartType ~= nil and CC.isPartType(ty) == true
end

--------------------------------------------------------------------------
-- ours(a, id): is this Java object OUR locomotive with this id?
--
-- IT IS NOT ENOUGH TO ASK THE REGISTRY, AND THAT IS A REAL TRAP RATHER THAN CAUTION
-- (found 2026-08-17, while reviewing the defect (D) fix -- the question was "could we
-- delete somebody's cow?" and the answer was yes, and worse).
--
--   getAnimal(id)  =  AnimalInstanceManager.get((short)id)      (LuaManager:3441)
--                                            ^^^^^^^^ keyed by ONLINE id
--   our wire id    =  animal:getAnimalID()  =  IsoAnimal.animalId,
--                     seeded `Rand.Next(10000)` in init          (IsoAnimal:129, :1523)
--
-- Two different number spaces. Asking the onlineID registry with an animalID returns
-- whatever unrelated animal happens to hold that onlineID -- and on a server with
-- livestock that is a matter of time, not of luck: onlineIDs are handed out in
-- sequence while animalIds are random over 0..9999.
--
-- Unguarded it costs more than a wrong lookup. The record would bind a cow, pose it
-- along the rails, and -- once the re-bind check below saw the handle change -- take
-- the REAL locomotive out of the world and keep the cow. The file already knew about
-- id collisions (see DECORATION above, "about once in ten thousand") but that note is
-- about the SCAN, which at least matches on the right field; the fast path missed the
-- key space entirely.
--
-- So every candidate, from either path, has to pass the same two tests: it is one of
-- ours by TYPE, and its own getAnimalID() is the id we asked for.
--------------------------------------------------------------------------
-- named readers through pcall(f, arg): no closure per animal (the walks below read every animal in
-- the cell -- under a 3D renderer the pieces are animals too, 56 of them in a logged yard)
Client._typeOf = function(a) return a:getAnimalType() end
Client._aidOf = function(a) return a:getAnimalID() end
local function ours(a, id)
    if not a then return false end
    local okT, ty = pcall(Client._typeOf, a)
    if not okT or type(ty) ~= "string" then return false end
    if ty:sub(1, 3) ~= "rr_" then return false end       -- the cheap test first: a cow is out here
    if decoration(ty) then return false end
    local okI, aid = pcall(Client._aidOf, a)
    return okI and aid == tonumber(id)
end
Client.ours = ours          -- exposed so the re-bind below reads the same rule

--------------------------------------------------------------------------
-- THE OBJECT WE HOLD IS ASKED FIRST (2026-11-04, the per-frame toll: the MP client's packet handler
-- at 1.7-4.3 ms a snapshot, twenty snapshots a second per train). apply() looked her up on EVERY
-- snapshot, and the fast path below asks the engine's registry by ONLINE id with our ANIMAL id (two
-- number spaces -- see ours()), so it nearly always missed and fell through to getAnimals(): a fresh
-- LinkedList of the cell's whole object list, walked from Lua with a reflection call per animal.
-- The only thing that walk can ever find is a REPLACED object -- a chunk cycle hands us a new one --
-- and the engine takes the old one out of the cell's object set when it does (IsoChunk unload:
-- removeFromWorld). So the object the record already holds is asked first: IsoCell.getObjectList() is
-- that set (a HashSet, exposed to Lua), `contains` is O(1), and an object still in it is still ours.
-- Every ANIMAL_RECHECK-th call walks anyway (a second live object with her id would be found there, as
-- before). Rebind's own rule is unchanged; this is rebindUnits' "the world's list is the authority",
-- applied to her. Knob Client.ANIMAL_HINT = false -> every snapshot walks, as before.
--------------------------------------------------------------------------
Client.ANIMAL_HINT = true
Client.ANIMAL_RECHECK = 40
Client.animalHints, Client.animalWalks = 0, 0
Client._objSet = function(cell) return cell:getObjectList() end
Client._setHas = function(set, a) return set:contains(a) end
-- inCell(a) -> true / false, or nil when the cell's object set cannot be read
Client.inCell = function(a)
    if not a then return false end
    local cell = getCell and getCell()
    if not cell then return nil end
    local okS, set = pcall(Client._objSet, cell)
    if not (okS and set) then return nil end
    local okC, has = pcall(Client._setHas, set, a)
    if not okC then return nil end
    return has == true
end

local function animal(id, hint)
    if hint and Client.ANIMAL_HINT and Client.inCell(hint) == true then
        Client._hintLeft = (Client._hintLeft or Client.ANIMAL_RECHECK or 40) - 1
        if Client._hintLeft > 0 then
            Client.animalHints = Client.animalHints + 1
            return hint
        end
        Client._hintLeft = Client.ANIMAL_RECHECK or 40
    end
    Client.animalWalks = Client.animalWalks + 1
    local found
    pcall(function() found = getAnimal(tonumber(id)) end)
    -- the registry can hand back an object the world has already dropped (rebindUnits' lesson): only
    -- one still in the cell is taken from it
    if ours(found, id) and Client.inCell(found) ~= false then return found end
    local list = getCell() and getCell():getAnimals()
    if list then
        for index = 0, list:size() - 1 do
            local a = list:get(index)
            if ours(a, id) then return a end
        end
    end
end

--------------------------------------------------------------------------
-- Half the truck spacing for the rigid-body chord, cached per record.
--------------------------------------------------------------------------
local function halfWheelbase(e)
    if e.hw then return e.hw end
    local size = 0.7
    if e.animal then pcall(function() size = e.animal:getAnimalSize() end) end
    e.hw = (RR.Body and RR.Body.halfWheelbase(size)) or 0
    return e.hw
end

--------------------------------------------------------------------------
-- splinePose: route distance -> exact rail pose (world coords, chord heading).
--------------------------------------------------------------------------
-- calibrated(p): add the per-direction alignment offset to a freshly built pose.
--
-- SHARED FACT, BOTH SIDES (owner's call, 2026-08-19: the offset is a property of the
-- world, not of the viewer). Singleplayer has applied it since v1.0 in
-- RR_TrainEntity.applyPose; multiplayer applied it NOWHERE, so the carbody was drawn up
-- to 0.57 tiles off the rails and by a different amount on every heading -- the table is
-- indexed by heading. Full note in shared/Railroader/RR_Calib.lua.
--
-- IT GOES ON THE POSE PRODUCER, not on the draw, and that is the whole point of doing it
-- this way: everything downstream inherits it in one stroke -- the animals, the collider
-- chain, the crush footprint, the obstacle gauge, and (server side) the x/y that goes on
-- the wire. Correcting only where the model is drawn would have left the physical wall
-- half a tile from the visible plating.
--
-- Only ever called on a pose the caller has JUST built, never on a stored one: the offset
-- is not idempotent, and applying it twice to the same table would drift by half a tile a
-- frame. That is why it lives on the producer and not in the pose consumers.
--
-- On this side it must match the SERVER exactly, or prediction and authority disagree by
-- half a tile every frame -- which is the shape of the 468-line `prediction rollback:
-- errD` storm from the beta of 2026-08-17. Both, or neither.
local function splinePose(e, d, hw)
    if not (e and e.route and RR.Spline) then return nil end
    -- `hw` is a trailing unit's own chord half-length (Task 3.B-1, RR_Consist.halfWheelbase);
    -- absent, it is the head's -- which is every call but the consist loop below.
    local p = RR.Spline.bodyPose(e.route, d, hw or halfWheelbase(e))
    if p and RR.Calib and RR.Calib.offsetFor then
        local ox, oy, oz = RR.Calib.offsetFor(p.dirX or 0, p.dirY or 0)
        p.x, p.y, p.z = p.x + ox, p.y + oy, p.z + (oz or 0)
    end
    -- M2: stamp the pose with the distance it came from. A consist's trailing
    -- units are drawn at `d - offset` on the same route, and the render path hands
    -- poses around rather than distances (interpolated, extrapolated, blended,
    -- rolled back) -- so the distance has to travel WITH the pose or every one of
    -- those five paths would need its own copy of "which d is this". A pose built
    -- by the world-space fallback carries no `d`, and that is the signal the units
    -- fall back to a straight-line offset (see applyPoseLocal).
    if p then p.d = d end
    return p
end

--------------------------------------------------------------------------
-- bindUnits(e, list, headId): adopt a composition onto a client record. Unit
-- animals are resolved by id from the loaded cell; one that has not streamed in
-- keeps its id and is picked up on the next composition packet. The HEAD's animal
-- is the record's own, which is what keeps `e.animal` meaningful everywhere else
-- in this file.
--------------------------------------------------------------------------
local function bindUnits(e, list, headId)
    local units = RR.Consist.decode(list, headId)
    -- Unchanged composition keeps the EXISTING unit tables. Full packets arrive on
    -- every join and every re-entry into a distance band, and a rebuilt table would
    -- throw away each trailing unit's facing-smoothing state -- a visible re-snap
    -- for no reason. (The head's state lives on the record, not on unit 1, exactly
    -- so that it survives this.)
    if e.units and e._consistKey == RR.Consist.key(units) then return e.units end
    -- HER unit takes the record's animal WHEREVER SHE STANDS (step 4a, audit E1): the list is
    -- in route order since singleplayer's 3g, so with a car at her nose unit 1 is that car --
    -- and handing it her animal would pose her body where the car should be.
    local h = RR.Consist.refIndex(units)
    for i, u in ipairs(units) do
        if i == h then u.animal = e.animal
        elseif u.id ~= nil then u.animal = animal(u.id) end
    end
    -- A CAR'S TRUCKS AND COUPLERS ARE THIS CLIENT'S OWN ENTITIES (RR_Cars.draw, step 4a), hung
    -- on the unit table -- which a changed composition replaces. So a car still in the train
    -- carries its parts over by id, and a car that LEFT takes them out of the world with it:
    -- nothing else will ever collect them (RR_Trucks' header, the same fact for her bogies).
    if e.units then
        local byId = {}
        for _, u in ipairs(units) do if u.id ~= nil then byId[u.id] = u end end
        for _, ou in ipairs(e.units) do
            local nu = (ou.id ~= nil) and byId[ou.id] or nil
            if nu then nu.parts = ou.parts
            -- 4d: a car that LEFT (uncoupled) takes its parts to the stash, where the cut that
            -- gets it a moment later picks them up; nobody claims them in STASH_MS -> removed
            elseif ou.parts and RR.Cuts and RR.Cuts.stashParts then RR.Cuts.stashParts(ou)
            elseif ou.parts and RR.Cars and RR.Cars.removeParts then RR.Cars.removeParts(ou) end
        end
    end
    -- ...and a car that JOINED (4e: the server couples a cut on -- `cutgone` came first) takes its
    -- parts from the stash the cut left them in
    if RR.Cuts and RR.Cuts.takeParts then
        for _, u in ipairs(units) do
            if u.id ~= nil and not u.parts then u.parts = RR.Cuts.takeParts(u.id) end
        end
    end
    e._poseSlots, e._carLastD = nil, nil        -- ConsistPose's slots are per INDEX
    e.units = units
    e._consistKey = RR.Consist.key(units)
    -- finding #19 (run 4): a car this train now lists is in no other record of this client -- a
    -- stale cut that still did drew the car a second time, with a second set of parts
    if RR.Cuts and RR.Cuts.claimCars then pcall(RR.Cuts.claimCars, e) end
    return units
end

--------------------------------------------------------------------------
-- rebindUnits(e): EVERY CAR IS BOUND, RE-BOUND AND LET GO OF -- the head has had this since
-- defect (D); a car had nothing (step 4a, audit E2). bindUnits above looks a car up only when
-- the COMPOSITION changes, so a car whose replica had not streamed in at that moment stayed
-- unbound -- undrawn and, before item 1 of 4a, unshielded -- for the session, and a car whose
-- object a chunk cycle replaced was posed as a discarded object while the fresh one stood
-- wherever the engine put it. Called on a timer from tick(), never per packet: `animal()` falls
-- back to walking the cell's list when the registry misses, and a car that is simply not
-- loaded misses every time. Same three cases as the server's rebindCars, and the same rule for
-- the old object as the head's re-bind in apply(): model first, then the object -- and only if
-- it is still one of ours.
--------------------------------------------------------------------------
Client.CAR_BIND_TICKS = 60
Client.carBinds, Client.carRebinds, Client.carDrops = 0, 0, 0

-- THE WORLD'S LIST IS THE AUTHORITY, NOT THE REGISTRY (owner in game 2026-09-21: after a relog one
-- car "was replaced" four times in four seconds). The first cut asked `animal(id)`, whose fast path
-- is the engine's id registry -- and the registry can still hand back an object the world has
-- already dropped. The object we held was then taken for the stale one and REMOVED, the engine
-- re-created a replica, and round it went. So the question is asked of the cell's animal list:
-- if the object we hold is IN it, nothing is done; only an object that has left the world is
-- replaced, by the one of ours carrying its id. Scratch tables, reused (this runs at 1 Hz).
local carPresent, carById = {}, {}
local function readId(a) return a:getAnimalID() end
local function readType(a) return a:getAnimalType() end

local function rebindUnits(e)
    local units = e and e.units
    if not units then return end
    if not e.isCut and #units <= 1 then return end
    local list
    if not pcall(function() list = getCell() and getCell():getAnimals() end) or not list then return end
    local n = 0
    pcall(function() n = list:size() end)
    for k in pairs(carPresent) do carPresent[k] = nil end
    for k in pairs(carById) do carById[k] = nil end
    for idx = 0, n - 1 do
        local a
        pcall(function() a = list:get(idx) end)
        if a then
            local okT, ty = pcall(readType, a)
            if okT and type(ty) == "string" and ty:sub(1, 3) == "rr_" and not decoration(ty) then
                carPresent[a] = true
                local okI, id = pcall(readId, a)
                if okI and id ~= nil then carById[id] = a end
            end
        end
    end
    -- HER, wherever she stands -- and nobody in a standing cut (4d: headIndex is nil there, where
    -- refIndex would have skipped the cut's own first car for ever)
    local h = RR.Consist.headIndex(units)
    for i, u in ipairs(units) do
        if i ~= h and u.id ~= nil and not (u.animal and carPresent[u.animal]) then
            local a = carById[tonumber(u.id) or u.id]
            if a and a ~= u.animal then
                local old = u.animal
                if old then
                    Client.carRebinds = Client.carRebinds + 1
                    print(string.format("[Railroader] car %s of loco %s: the engine replaced its"
                          .. " object (chunk cycle) -- re-binding (#%d)", tostring(u.id),
                          tostring(e.id), Client.carRebinds))
                    if ours(old, u.id) then
                        pcall(function() old:setSceneCulled(true) end)
                        pcall(function() old:removeFromWorld() end)
                    end
                else
                    Client.carBinds = Client.carBinds + 1
                end
                u.animal = a
                -- the new object's model has no facing yet: the seed has to be re-earned
                u._facingLanded, u._faceAnimal = nil, nil
                u._visDirX, u._visDirY = nil, nil
                u._appliedDirX, u._appliedDirY = nil, nil
                pcall(function() a:setExtraInfoFlag(CheatType.GOD_MODE, true) end)
                pcall(function() a:setShootable(false) end)
                pcall(function() a:setIsInvincible(true) end)
                if e.isCut and i == 1 then e.animal = a end
            elseif not a and u.animal then
                Client.carDrops = Client.carDrops + 1
                u.animal = nil
                if e.isCut and i == 1 then e.animal = nil end
            end
        end
    end
end

--------------------------------------------------------------------------
-- reanchorRoute: rebuild the through-route for this loco. Mirrors the server's
-- reanchor (same shared TrackGraph code + the snapshot's world pos/heading), so
-- both sides measure `distance` on the SAME route parameterization. Non-graph
-- routes just re-pull the base route from the registry.
--------------------------------------------------------------------------
--
-- A MILEAGE WITHOUT ITS DIRECTION MEANS NOTHING, AND THIS FUNCTION USED TO GUESS
-- (owner in-game 2026-08-24, and this is defect (T) again -- on the WIRE this time
-- instead of in the save).
--
-- `buildThrough` parameterises from ONE END, and which end is decided here by the sign of
-- `dot(heading, edge tangent)`. The server decides it the same way, from its own copy of
-- the heading. When the two answers differ -- by a hair in the heading, by a switch state
-- this client has not applied, by an edge its `graphLocate` walked the other way -- the
-- client and the server are measuring the SAME rails from OPPOSITE ENDS, and every number
-- on the wire silently means something else.
--
-- Measured on the owner's client, with the numbers checked afterwards against the route
-- file offline:
--     server mileage 25298.64  +  client mileage 6420.99  =  31719.63  =  route length
-- to the second decimal. Not drift -- a clean end-flip. What he saw: she stood right where
-- he had parked her (the body comes off the wire), and the moment he SAT DOWN the carbody
-- jumped several tiles and the bogies stayed behind at 45 degrees (the seated path
-- predicts, and prediction is drawn from the route); driving did not move her but the
-- engine ran and the rail joints clacked (the simulation was rolling, on rails a quarter
-- of the county away). The log held 752 `prediction rollback: errD=18877.65` -- the same
-- number every time, which is the signature of a constant offset rather than of lag -- and
-- the stray sweep, measuring from a record pose 9,583 tiles out, deleted the SERVER's
-- entire 16-segment collider chain six times over.
--
-- THE FIX IS TO STOP GUESSING AND START MEASURING. The server's mileage is the one fact
-- both sides must agree on, so it is used as the test: build the route, ask it where
-- `wantD` lands, and compare with where the server says she IS. If the answer is wrong,
-- build from the other end and ask again. Whichever parameterisation puts the server's
-- own number on the server's own position is the server's -- by construction, and without
-- a new wire field, a re-taken golden, or any trust in a heading that survived a chunk
-- cycle. With no `wantD` to test against (a re-anchor that has no snapshot in hand) the
-- heading is still the best guess available, and nothing changes.
--------------------------------------------------------------------------
--------------------------------------------------------------------------
-- ...AND THE END-FLIP WAS ONLY THE EASY HALF: THE ROUTE ITSELF IS ANCHOR-DEPENDENT,
-- SO THE TWO SIDES CAN NUMBER THE SAME RAILS FROM DIFFERENT ORIGINS AND NOT MERELY
-- FROM OPPOSITE ENDS (owner in-game 2026-08-26, MP beta defect (AB); reproduced
-- offline from the route file before a line was changed).
--
-- The report was a frame rate: *"I drove a few hundred tiles away from her, came back,
-- and the game runs like ten FPS -- every time, and it stays that way."* Then, from the
-- cab: the carbody vanished, the bogies stood askew, and the console filled up. His log
-- holds 1854 lines of `prediction rollback: errD=14240.56` -- the SAME number every time,
-- which is a constant offset and never lag -- arriving at 20 Hz, i.e. one per snapshot,
-- for as long as he stayed.
--
-- WHAT MAKES IT DIFFERENT FROM THE FLIP ABOVE: there the two mileages summed to the route
-- length, so the same polyline was being read from both ends and building it the other way
-- round put it right. Here they sum to nothing. She was parked on `brandenburg_branch`, and
-- the route this client builds from an anchor ON THAT BRANCH is 18398.49 tiles long, while
-- the server was still driving the route it had built when she was out on the main line and
-- calling her mile 25758.35 -- a number that does not EXIST on the client's copy.
-- `Spline.sample` clamps, so every pose came out at the far end of the branch route:
-- (12885.0, 2277.0), which is 5833 tiles from where she really stood. Reproduced exactly,
-- offline, with all 61 switches normal:
--     locate -> edge=brandenburg_branch s=461.00 d=0.000
--     dir  1: sHere= 6886.76  len=18398.49  pose(25758.35) off by 9580.8   (log said 9587)
--     dir -1: sHere=11511.73  len=18398.49  pose(25758.35) off by 5964.0   (log said 5962.9)
--                                           and it lands on (12885.0,2277.0)
-- -- which is, to the tile, the phantom the stray sweep printed as *"nearest locomotive of
-- 1 is at (12885.0,2276.5)"* while deleting the server's entire 16-segment collider chain,
-- over and over, 160 segments in one evening.
--
-- `buildThrough` is a function of (net, switch states, ANCHOR EDGE, anchor direction).
-- Only the first two are on the wire. While she sits on the net's own base edge both sides
-- derive the same numbering by luck; the moment she is on a branch AND the client has to
-- rebuild her route from scratch -- which is exactly what happens when the record is
-- dropped past FAR_RANGE and re-created on the way back -- the luck runs out.
--
-- SO THE CLIENT STOPS TRYING TO ARRIVE AT THE SERVER'S NUMBER AND TRANSLATES IT INSTEAD.
-- It does not need the server's mileage to mean anything on its own route: it needs (a) a
-- route to predict along and (b) the server's position expressed in its own numbering. Both
-- sides agree on WHERE SHE IS -- that is `s.x, s.y`, and it is absolute -- so the offset
-- between the two frames is measured once, from the position, and applied to every mileage
-- that arrives afterwards:
--
--     d_client = d_server + e._distBias        (bias measured at each anchor)
--
-- It is a pure offset and never a scale, because `reanchorRoute` builds the route so that it
-- INCREASES the way the server's does (the heading on the wire is `bodyPose`'s tangent, i.e.
-- the server route's own increasing direction). That is also what makes the old end-flip
-- unnecessary: a mirrored build is prevented at the source rather than detected afterwards
-- by an absolute mileage that, as this defect shows, may not land on the client's rails at
-- all. `routeFits` and the flip are DELETED, not switched off (the WET_FAC rule) -- with the
-- bias in place they would fight it, since an additive offset cannot express a mirror.
--------------------------------------------------------------------------

--------------------------------------------------------------------------
-- routeMileageAt(route, x, y) -> arc length along `route` of the point nearest (x,y),
-- and how far that point is from it. The whole bias rests on this: it is the one
-- question whose answer is the same on both machines, because (x,y) is absolute.
--
-- ~70 segment projections on our longest route, once per anchor -- nothing beside the
-- `buildThrough` it follows, and three orders of magnitude cheaper than the per-packet
-- rebuild this defect was paying for.
--------------------------------------------------------------------------
--
-- AND (x,y) IS NOT ALWAYS ENOUGH: A ROUTE THAT RUNS THROUGH A TURNING LOOP PASSES THE SAME RAILS
-- TWICE, IN OPPOSITE DIRECTIONS (player report, a co-op host, 2026-11-04: turned on the Brandenburg
-- N2 balloon with four cars, and "after a short time the train turned itself back around -- Forward
-- was now Reverse"; she shook, and a second train stood beside her facing the right way). The
-- server re-anchors through RR_TrackGraph.buildThrough and keeps the walk's own, exact sHere; this
-- function took the FIRST segment nearest the point, which behind a balloon is the pass running
-- TOWARD the loop -- the wrong pass, with the tangent the wrong way round. Every snapshot was then
-- translated onto it: she was drawn facing back, predicted backwards, healed, and translated onto it
-- again. The trigger was ordinary: a balloon is always TRAILED against its own throat on the way
-- out, so the wheels push s56 over and the spring-back returns it once her last car is clear --
-- two switch changes, two rebuilds, and the second one lands her on the branch with s55 still
-- reverse, i.e. with the loop BEHIND her in her own route. So the heading (the server route's own
-- increasing tangent, as on the wire) and the anchor's own mileage are handed to the shared rule,
-- RR_TrackGraph.locateOnRoute, which picks the pass running with her; on a route that passes the
-- point once the answer is the old one exactly.
local function routeMileageAt(route, x, y, hx, hy, near)
    local nodes = route and route.nodes
    if not (nodes and #nodes >= 2 and RR.TrackGraph and RR.TrackGraph.locateOnRoute) then return nil end
    local s, d = RR.TrackGraph.locateOnRoute(route, x, y, hx, hy, near)
    if not s then return nil end
    return s, d
end

--------------------------------------------------------------------------
-- deriveBias(e, s): learn `d_client - d_server` from the one fact both sides share.
--
-- Said out loud the first time it is anything but zero, and again whenever it moves:
-- a client quietly running on a private numbering is precisely the state that cost this
-- project two evenings, and `errD` was the only place it ever showed.
--------------------------------------------------------------------------
-- THE SNAPSHOT IS A CHORD MIDPOINT, NOT A POINT ON THE RAILS (run 4 #12, 2026-10-22, `heals=14` in a run with
-- no switch thrown at all). The wire carries RR_Spline.bodyPose -- the midpoint of the chord between the two
-- truck points -- and on a 45-degree node that midpoint cuts the corner by up to ~1.6 tiles (the log said so:
-- "1.6 tiles from my centreline"). Projecting it onto the POLYLINE puts the mileage at the kink, up to a tile
-- and a half from the mileage whose chord midpoint it is; the bias then carried that error onto every
-- snapshot, splinePose(sd) stood that far from the wire, ROUTE_TOL (1.5) tripped on the next straight, the
-- route was rebuilt and the bias re-measured -- fourteen times a run, each a reset of the buffer, the blend
-- and the predicted mileage. So the polyline projection is only the first guess: the mileage is REFINED to
-- the d whose bodyPose (calibrated -- exactly what splinePose draws and what the ROUTE_TOL test compares) is
-- nearest the wire point: a golden-section search over +-REFINE_SPAN, ~40 bodyPose samples, at a heal only.
Client.BIAS_REFINE = true
Client.REFINE_SPAN = 8.0            -- tiles either side of the polyline guess (> a wheelbase: hw ~5.5)
local function refineMileage(e, d0, x, y)
    local function f(d)
        local p = splinePose(e, d)
        if not p then return math.huge end
        local dx, dy = p.x - x, p.y - y
        return dx * dx + dy * dy
    end
    local a, c = d0 - (Client.REFINE_SPAN or 8), d0 + (Client.REFINE_SPAN or 8)
    local g = 0.6180339887498949
    local b1, b2 = c - g * (c - a), a + g * (c - a)
    local f1, f2 = f(b1), f(b2)
    for _ = 1, 40 do
        if f1 < f2 then c, b2, f2 = b2, b1, f1; b1 = c - g * (c - a); f1 = f(b1)
        else a, b1, f1 = b1, b2, f2; b2 = a + g * (c - a); f2 = f(b2) end
    end
    local d = (f1 < f2) and b1 or b2
    local fd = math.min(f1, f2)
    local f0 = f(d0)
    if fd < f0 then return d, math.sqrt(fd) end
    return d0, math.sqrt(f0)
end
Client.refineMileage = refineMileage

local function deriveBias(e, s)
    if not (e.route and s and s.x) then return end
    local x, y = s.x, s.y
    -- The snapshot pose carries the per-direction alignment offset; take it back off
    -- before asking the rails, exactly as the server's reanchorFromWorld does.
    if RR.Calib and RR.Calib.offsetFor then
        local ox, oy = RR.Calib.offsetFor(s.dirX or 0, s.dirY or 0)
        x, y = x - (ox or 0), y - (oy or 0)
    end
    -- the heading on the wire is the server route's increasing tangent; `e.distance` is, right after
    -- a re-anchor, the walk's own exact mileage for this very point (see routeMileageAt)
    local mine, off = routeMileageAt(e.route, x, y, s.dirX, s.dirY, e.distance)
    if not mine then return end
    -- A BIAS LEARNED FROM A POSITION THAT IS NOT ON THIS ROUTE IS A LIE WITH A NUMBER IN
    -- IT, and it would be worse than admitting we do not know: the self-heal would then
    -- compare a spline point against a translation it invented and clear `_posFallback`
    -- over a locomotive it cannot place. Left unmeasured (nil) the untranslated mileage
    -- is used, the gate below fails honestly, and the fallback stands. The tolerance is
    -- deliberately looser than ROUTE_TOL: the wire carries a BODY pose (the chord between
    -- the trucks) and this measures to the CENTRELINE, and on our 45-degree nodes those
    -- are more than a tile apart with nothing wrong at all.
    if off and off > BIAS_TOL then return end
    if Client.BIAS_REFINE ~= false then
        local refined, res = refineMileage(e, mine, s.x, s.y)
        Client.biasRefined = (Client.biasRefined or 0) + 1
        local moved = math.abs(refined - mine)
        if moved > (Client.biasRefineWorst or 0) then Client.biasRefineWorst = moved end
        mine, off = refined, res
    end
    local bias = mine - (s.distance or 0)
    e._distBias = bias
    if math.abs(bias) > 0.5 and e._biasSaid ~= math.floor(bias) then
        e._biasSaid = math.floor(bias)
        print(string.format("[Railroader] loco %s: my rails are numbered differently from"
              .. " the server's -- she stands at HIS mile %.2f and MY mile %.2f (%.1f tiles"
              .. " from my centreline). Translating every mileage by %+.2f from here on;"
              .. " nothing is wrong with the train.",
              tostring(e.id), s.distance or 0, mine, off or -1, bias))
    end
end

function Client.reanchorRouteRaw(e, x, y, dx, dy)
    -- A REBUILT ROUTE IS A NEW NUMBERING, so the bias is unknown until the next
    -- snapshot measures it. nil means "not known yet", which is not the same as zero.
    e._distBias = nil
    -- STRANDED (Task 3.E §3.3): the server says no registered rail lies under her, so there is
    -- nothing on our copy of the graph to locate her on either -- the nearest rail would be
    -- somewhere else entirely. She gets the server's own answer, a straight stub through where
    -- she stands along her heading (RR_TrackExt.stub), and deriveBias measures the offset to the
    -- server's numbering on it as on any route.
    e._stubbed = false
    if e._sStranded and RR.TrackExt and RR.TrackExt.stub and x then
        local cx, cy = x, y
        if RR.Calib and RR.Calib.offsetFor then
            local ox, oy = RR.Calib.offsetFor(dx or 0, dy or 0)
            cx, cy = cx - (ox or 0), cy - (oy or 0)
        end
        local front, back = 0, 0
        for _, u in ipairs(e.units or {}) do
            local o = tonumber(u.offset) or 0
            if o > back then back = o end
            if -o > front then front = -o end
        end
        e.route, e.distance = RR.TrackExt.stub(cx, cy, 0, dx or 1, dy or 0, back + 15, front + 15)
        e._routeDir, e._stubbed = 1, true
        e.routeStateKey = (RR.TrackGraph and e.baseId and RR.TrackGraph.stateKey(e.baseId)) or ""
        return true
    end
    if not (e.baseId and RR.TrackGraph and RR.TrackGraph.has(e.baseId)) then
        e.route = (RR.Routes and RR.Routes.get(e.routeId)) or e.route
        e.routeStateKey = ""
        -- The base route is the same registered polyline on both machines, so its
        -- numbering cannot disagree: the bias is a measured zero, not an unknown.
        if e.route then e._distBias = 0 end
        return e.route ~= nil
    end
    local loc = RR.TrackGraph.graphLocate(RR.TrackGraph.netEdges(e.baseId), x, y)
    if not loc then return false end
    -- The heading on the wire is the SERVER ROUTE'S increasing tangent (unitPose ->
    -- Spline.bodyPose), so building along it is what keeps the two numberings running
    -- the same way and the translation a pure offset. With no heading in hand, keep the
    -- direction this record was last built with rather than defaulting to (1,0) -- that
    -- default is how a mileage came to be read backwards in defect (T).
    local dir = e._routeDir or 1
    if dx or dy then
        dir = ((dx or 0) * loc.tx + (dy or 0) * loc.ty) >= 0 and 1 or -1
    end
    local route, sHere = RR.TrackGraph.buildThrough(e.baseId, { edge = loc.edge, s = loc.s, dir = dir })
    if not route then return false end
    e.route = route
    e.distance = sHere
    e._routeDir = dir
    e.routeStateKey = RR.TrackGraph.stateKey(e.baseId)
    return true
end

--------------------------------------------------------------------------
-- reanchorRoute(e, x, y, dx, dy): Client.reanchorRouteRaw, and THE RIDER'S OWN PREDICTION SURVIVES IT
-- (run 4 #12, 2026-10-22). The raw rebuild hands `e.distance` the mileage of the point it was anchored
-- on -- the SNAPSHOT's position, i.e. where the server last said she was, a latency behind the
-- prediction. For a remote locomotive that is right (the buffer re-bases on it). For the one this
-- client is sitting in it threw the prediction away: every rebuild (a re-route on a reversal, a switch
-- under the route, a self-heal) put her back by `v x latency` -- four tiles at line speed -- and the
-- validator then had to drag her forward again. So the predicted point is carried across instead: the
-- old route's centreline at the old mileage, found on the new route by the same projection deriveBias
-- uses (a world point is the one thing both numberings agree on). Not carried when that point is not on
-- the new route (`MILEAGE_CARRY_TOL`) -- then the snapshot's answer is the honest one. Knob
-- Client.CARRY_MILEAGE = false restores the raw rebuild.
--------------------------------------------------------------------------
Client.CARRY_MILEAGE = true
Client.MILEAGE_CARRY_TOL = 1.0
Client.PRED_END_CLAMP = true          -- the prediction stops at the end of the rails as the server does
Client.mileageCarried, Client.mileageNotCarried = 0, 0
local function reanchorRoute(e, x, y, dx, dy)
    local oldRoute, oldD = e.route, e.distance
    local okR = Client.reanchorRouteRaw(e, x, y, dx, dy)
    if okR and Client.CARRY_MILEAGE and oldRoute and oldD and e.route and e.route ~= oldRoute
       and RR.Ride and RR.Ride.current == e and RR.Spline then
        local p = RR.Spline.sample(oldRoute, oldD)
        local mine, off
        if p then mine, off = routeMileageAt(e.route, p.x, p.y, p.dirX, p.dirY, e.distance) end
        if mine and off and off <= (Client.MILEAGE_CARRY_TOL or 1.0) then
            e.distance = mine
            e._rollback, e._authD = nil, nil     -- both are mileages in the OLD numbering
            Client.mileageCarried = Client.mileageCarried + 1
        else
            Client.mileageNotCarried = Client.mileageNotCarried + 1
        end
    end
    return okR
end

--------------------------------------------------------------------------
-- Interpolation buffer per record:
--   e.hold  -- the last applied snapshot (base when idle)
--   e.seq   -- pending snapshots, oldest first (bounded by INTERP_QUEUE_MAX)
--   e.seg   -- the segment currently playing between two snapshots
--   e.segT  -- seconds played into e.seg
--------------------------------------------------------------------------
-- keepRollback: leave a render bridge alone. A bridge is the thing that stops a
-- correction being seen as a teleport, so wiping it is the one way this function
-- can CAUSE the jump it exists to prevent -- and it did, on every packet, while
-- `rk` was true on every packet (see the re-base block in apply).
local function resetBuffer(e, keepRollback)
    e.seq = {}
    e.seg = nil
    e.segT = 0
    e.hold = nil
    e._lastTick = nil
    e._holdAge = 0
    e._extrapD, e._extrapPose = nil, nil
    if not keepRollback then e._rollback = nil end
end

-- `sd` is the snapshot's mileage ALREADY TRANSLATED into this client's numbering (see
-- deriveBias). The buffer is read by the interpolator and by the periodic reconcile, and
-- both of them hand what they find to splinePose -- our route, our numbers.
local function snapshotOf(s, sd)
    return {
        tick = tonumber(s.tick) or 0,
        distance = sd or s.distance or 0,
        v = s.v or 0,
        x = s.x or 0, y = s.y or 0, z = s.z or 0,
        dirX = s.dirX or 0, dirY = s.dirY or 0,
    }
end

local function pushSnapshot(e, snap)
    local tick = snap.tick or 0
    if tick <= 0 then tick = (e._lastTick or 0) + 1; snap.tick = tick end
    if e._lastTick and tick <= e._lastTick then return end   -- dedupe ad-hoc re-sends
    if e._lastTick and tick > e._lastTick then e._snapGap = tick - e._lastTick end
    e._lastTick = tick
    if not e.hold then
        e.hold = snap
        e._holdAge = 0
        e._extrapD, e._extrapPose = nil, nil
        return
    end
    if #e.seq >= INTERP_QUEUE_MAX then
        -- Counted, not just done. A dropped snapshot is a surge on screen (the next
        -- segment spans two intervals), and before the segment clock learned to carry
        -- its remainder this happened on a schedule rather than on packet loss. If
        -- report() shows this climbing on a healthy connection, the playback clock is
        -- losing time again and defect (K) is back.
        Client.snapDrops = Client.snapDrops + 1
        table.remove(e.seq, 1)
    end
    e.seq[#e.seq + 1] = snap
end

local function nlerp2d(ax, ay, bx, by, t)
    local x, y = ax + (bx - ax) * t, ay + (by - ay) * t
    local len = math.sqrt(x * x + y * y)
    if len < 1e-9 then return bx or 0, by or 0 end
    return x / len, y / len
end

local function worldPoseAt(a, b, t)
    local dx, dy = nlerp2d(a.dirX or 0, a.dirY or 0, b.dirX or 0, b.dirY or 0, t)
    return {
        x = a.x + (b.x - a.x) * t,
        y = a.y + (b.y - a.y) * t,
        z = (a.z or 0) + ((b.z or 0) - (a.z or 0)) * t,
        dirX = dx, dirY = dy,
    }
end

--------------------------------------------------------------------------
-- blendPose: world-space pose blend (x/y/z lerp + heading nlerp) used to bridge
-- a driven-loco rollback so the eye never sees a teleport.
--------------------------------------------------------------------------
-- THE MILEAGE HAS TO TRAVEL WITH THE POSE, and this function was the one place it did
-- not (MP beta defect (AC), 2026-08-26). Everything hung off the carbody -- the two
-- bogies, a consist's trailing cars -- is placed from `pose.d`, and `splinePose` stamps it
-- on for exactly that reason. A blended pose carried none, so during a rollback bridge the
-- BODY eased from where it was drawn to where the server says it is while the BOGIES,
-- falling back to `rec.distance` (already snapped to authority), went there at once. That
-- is the owner's report word for word: *"the trucks come away from the body ALONG THE LINE
-- OF TRAVEL for a second and then come back."* They were not sliding: they were correct,
-- and the body was still on its way.
local function blendPose(a, b, t)
    local dx, dy = nlerp2d(a.dirX or 0, a.dirY or 0, b.dirX or 0, b.dirY or 0, t)
    local d
    if a.d ~= nil and b.d ~= nil then d = a.d + (b.d - a.d) * t end
    return {
        x = a.x + (b.x - a.x) * t,
        y = a.y + (b.y - a.y) * t,
        z = (a.z or 0) + ((b.z or 0) - (a.z or 0)) * t,
        dirX = dx, dirY = dy, d = d,
    }
end

--------------------------------------------------------------------------
-- poseAt: interpolated pose between snapshots a and b at alpha in [0,1].
-- Route distance is cubic-Hermite interpolated with the endpoint speeds (so
-- acceleration/braking stays smooth) and the pose is re-sampled from the
-- spline -- the body rides the rails exactly. World-space lerp is the fallback
-- when the client route could not be matched (e._posFallback).
--------------------------------------------------------------------------
local function poseAt(e, a, b, alpha)
    local t = alpha
    if e._posFallback or not e.route then return worldPoseAt(a, b, t) end
    if t >= 1 then
        local p = splinePose(e, b.distance)
        if p then return p end
        return worldPoseAt(a, b, 1)
    end
    if t <= 0 then
        local p = splinePose(e, a.distance)
        if p then return p end
        return worldPoseAt(a, b, 0)
    end
    local dt = math.max(1e-4, (b.tick - a.tick) / 60)
    local t2, t3 = t * t, t * t * t
    local h00 = 2 * t3 - 3 * t2 + 1
    local h10 = t3 - 2 * t2 + t
    local h01 = -2 * t3 + 3 * t2
    local h11 = t3 - t2
    local d = h00 * a.distance + h10 * dt * (a.v or 0)
            + h01 * b.distance + h11 * dt * (b.v or 0)
    local lo, hi = math.min(a.distance, b.distance), math.max(a.distance, b.distance)
    if d < lo then d = lo elseif d > hi then d = hi end
    local p = splinePose(e, d)
    if p then return p end
    return worldPoseAt(a, b, t)
end

--------------------------------------------------------------------------
-- bufferPose: per-render-frame pose for a REMOTE loco. Plays the queued segment
-- (previous snapshot -> newest), then falls back to hold + capped extrapolation
-- when the queue starves -- freeze, never jump.
--------------------------------------------------------------------------
local function bufferPose(e)
    if not e.animal then return nil end
    if e.seg then
        e.segT = e.segT + frameDt
        if e.segT >= e.seg.ticks then
            -- CARRY THE REMAINDER (MP beta 2026-08-17, defect (K): she judders, and from
            -- OUTSIDE the cab as well as in it -- which is what put the fault in the pose
            -- that reaches a client rather than in the rider pin).
            --
            -- A frame almost never lands exactly on a segment boundary, so `segT` ends up
            -- past `ticks` by anything from 0 to a whole frame. That overshoot used to be
            -- thrown away and the next segment started at 0 -- i.e. the playback clock lost
            -- up to one frame at EVERY boundary. At the 20 Hz near band a segment is ~0.05 s
            -- and a frame is ~0.017 s, so playback ran roughly 15% slow, the queue backed up
            -- behind it, and at INTERP_QUEUE_MAX the enqueue path started dropping the
            -- OLDEST pending snapshot. Each drop leaves the next segment spanning two
            -- intervals of travel, which the interpolator plays as one surge -- a periodic
            -- lurch, on every observer's screen, of a locomotive that is moving perfectly
            -- steadily on the server. That is the shape of the report.
            --
            -- Carrying the remainder makes the clock conserve time: a segment that ends
            -- mid-frame hands the leftover straight to its successor, so playback tracks
            -- real time and the queue stops growing. Nothing else changes -- the same
            -- segments, in the same order, at the same speeds.
            e.segT = e.segT - e.seg.ticks
            e.hold = e.seg.to
            e.seg = nil
            e._holdAge = 0
        end
    end
    if not e.seg and #e.seq > 0 then
        local nxt = table.remove(e.seq, 1)
        local from = e.hold or nxt
        -- After a starvation gap the render is ahead of the stale snapshot (capped
        -- extrapolation); start the catch-up segment THERE so the stream resumes
        -- without a snap-back.
        if e._extrapPose then
            from = {
                tick = from.tick + math.floor((e._holdAge or 0) * 60),
                distance = e._extrapD or from.distance,
                v = from.v or 0,
                x = e._extrapPose.x, y = e._extrapPose.y, z = e._extrapPose.z or 0,
                dirX = e._extrapPose.dirX or 0, dirY = e._extrapPose.dirY or 0,
            }
        end
        e._extrapD, e._extrapPose = nil, nil
        -- Duration in SECONDS: at least the real tick gap, but stretched when the
        -- distance gap is anomalous (starvation catch-up) so the recovery never
        -- streaks -- the visual motion is capped at RESYNC_SPEED tiles/s.
        local realGap = math.max(1 / 60, (nxt.tick or 0) - (from.tick or 0)) / 60
        local dur = realGap
        local gap = math.abs((nxt.distance or 0) - (from.distance or 0))
        -- THE CAP IS FOR A CATCH-UP, NOT FOR HER OWN SPEED (testbed 2026-11-05: off the cab onto her walkway
        -- at 26.7 m/s, his client drew her -- and him on her -- further and further behind the server's train,
        -- tens of tiles in seconds, until the server lost her and parked her). RESYNC_SPEED is 25 tiles/s and
        -- V_MAX is 29, so above 25 every ordinary segment read as "anomalous" and was stretched: playback ran
        -- at 25 tiles/s behind a train doing 27-29, without bound -- the queue drops did not help, each drop
        -- only made the next segment longer. The cap now stands at least CATCHUP_OWN_MARGIN times the speed
        -- her own two snapshots carry; below 20 tiles/s nothing changed. Knob CATCHUP_OWN_SPEED = false.
        local capV = RESYNC_SPEED
        if Client.CATCHUP_OWN_SPEED ~= false then
            local own = math.max(math.abs(from.v or 0), math.abs(nxt.v or 0)) * (Client.CATCHUP_OWN_MARGIN or 1.25)
            if own > capV then capV = own end
        end
        if gap > 1e-4 then dur = math.max(dur, gap / capV) end
        -- v1.0.5 (MP render lag): a healthy buffer used to play each segment at
        -- 1x, so a sparse-band train always rendered a full packet interval
        -- behind its actual position (0.2s MID / up to 1s FAR). Bound the
        -- playout delay: on a NORMAL gap (not a stretched catch-up) jump INTO
        -- the segment so the render reaches the newest snapshot LAG_CAP after it
        -- was sent; the capped extrapolation below covers the wait for the next
        -- packet. The 20Hz NEAR band is untouched (gap <= LAG_CAP).
        if dur == realGap and dur > LAG_CAP and not e._posFallback then
            local u = 1 - LAG_CAP / dur
            from = {
                tick = from.tick + math.floor(((nxt.tick or 0) - from.tick) * u + 0.5),
                distance = (from.distance or 0) + ((nxt.distance or 0) - (from.distance or 0)) * u,
                v = (from.v or 0) + ((nxt.v or 0) - (from.v or 0)) * u,
                x = (from.x or 0) + ((nxt.x or 0) - (from.x or 0)) * u,
                y = (from.y or 0) + ((nxt.y or 0) - (from.y or 0)) * u,
                z = (from.z or 0) + ((nxt.z or 0) - (from.z or 0)) * u,
                dirX = (from.dirX or 0) + ((nxt.dirX or 0) - (from.dirX or 0)) * u,
                dirY = (from.dirY or 0) + ((nxt.dirY or 0) - (from.dirY or 0)) * u,
            }
            dur = LAG_CAP
        end
        e.seg = { from = from, to = nxt, ticks = dur }
        -- ...and the successor STARTS at that leftover rather than at zero (see the carry
        -- above). Clamped, because a long starvation hold must not fast-forward the first
        -- segment after it: the carry is meant to be a fraction of a frame, never a debt.
        e.segT = math.min(e.segT or 0, dur)
        e._holdAge = 0
    end
    if e.seg then
        return poseAt(e, e.seg.from, e.seg.to, math.min(1, e.segT / e.seg.ticks))
    end
    if not e.hold then return nil end
    e._holdAge = (e._holdAge or 0) + frameDt
    -- Starvation threshold scales with the observed snapshot cadence: a FAR-band
    -- train arrives at 1Hz, so a fixed 0.6s would spam resync requests forever.
    local starveSec = math.max(RESYNC_STARVE, (e._snapGap or 3) * 2.5 / 60)
    if e._holdAge > starveSec and not e._resyncReq and not e._posFallback then
        e._resyncReq = true
        Client.requestResync(e)
    end
    if not e._posFallback and e._holdAge > HOLD_EXTRAP_DELAY and math.abs(e.hold.v or 0) > 1e-4 then
        local over = math.min(e._holdAge - HOLD_EXTRAP_DELAY, EXTRAP_CAP)
        e._extrapD = e.hold.distance + (e.hold.v or 0) * over
        local p = splinePose(e, e._extrapD)
        if p then
            e._extrapPose = p
            return p
        end
        e._extrapD = nil
    end
    return poseAt(e, e.hold, e.hold, 0)
end

--------------------------------------------------------------------------
-- apply: fold one server state into the record. Motion fields for REMOTE locos
-- feed the interpolation buffer; for the DRIVEN loco they feed smooth blend
-- corrections (never a teleport). e.lastPose is the LOGIC pose (collider /
-- sound / lights); the visible pose is applied per render frame in onRender().
--------------------------------------------------------------------------
--------------------------------------------------------------------------
-- THE INVISIBLE LOCOMOTIVE: THE ONE STATE THIS FILE COULD REACH AND NEVER SAY
-- A WORD ABOUT (owner's MP evenings; measured out of the beta logs 2026-08-24).
--
-- The report, twice: the WHOLE locomotive goes invisible -- carbody and both bogies --
-- while her diesel is still audible, the control stand still reads, and she can still be
-- driven; a relog brings her back. Every clause of that is this state exactly.
--
-- `apply` below is handed a snapshot for a locomotive whose ANIMAL OBJECT this client
-- does not have -- `animal(s.id)` misses the registry AND misses a walk of the cell's
-- own animal list, i.e. there is nothing in this client's world to draw. It stashes the
-- record in `pending` and returns. THE RECORD LIVES: it is still in TrainEntity.active,
-- so Sound.update goes on driving her engine loops, the HUD goes on reading her, and the
-- levers go on reaching the server, which is simulating a locomotive that is perfectly
-- real everywhere except on this screen. And the branch was SILENT -- one bare `return`,
-- no counter, no line -- so the whole thing was indistinguishable from a rendering bug,
-- which is what it was taken for.
--
-- THE ENGINE HAS ITS OWN REPAIR AND IT NORMALLY WORKS. On the client,
-- AnimalUpdatePacket.parse walks the server's periodic animal update and, for every
-- onlineID it has no animal for, does `this.requested.add(onlineID)` and then
-- `AnimalSynchronizationManager.sendRequestToServer(connection)` (:231-248); the server
-- answers with a full AnimalPacket, which CONSTRUCTS the animal, re-enters it in
-- AnimalInstanceManager and calls `addToWorld()` (:158-185). So the ordinary window is
-- shorter than a second, and today's own two-chunk-cycle run measured exactly that: the
-- vanilla side of the same miss, `ObjectModDataPacket.parse: object is null` with
-- objectType 4 (MovingObject:102 -> AnimalInstanceManager.get), came in 1.5-2.0 s bursts
-- at each cycle boundary and healed itself every time.
--
-- WHAT THE BETA LOGS MEASURE IS NOT THAT. Nine console.txt files, the same grep:
-- windows of 18.5, 20.5, 21.0, 34.5, 44.0 and 44.5 seconds, and several that ended only
-- at the next `[Railroader] ready.` -- i.e. the player relogged to get his locomotive
-- back. That is the report, in seconds, out of logs we already had.
--
-- WHY THE ENGINE'S REPAIR CAN STALL: it is driven by the server's periodic update, and an
-- animal reaches that stream only if it is in `sendToClients` AND passes
-- `connection.RelevantTo(x, y, (getRelevantRange() - 2) * 10)`
-- (AnimalSynchronizationManager:124). It is put on that list by its OWN update ->
-- AnimalInstanceManager.update -> updateLocal (IsoPlayer:2035; `IsoAnimal.isLocalPlayer`
-- is `!GameClient.client`, so true on a dedicated server). A locomotive the server is not
-- updating is therefore not on the list, cannot be asked for, and the client's own
-- request loop has nothing to answer it -- until a reconnect rebuilds everything.
--
-- So this now does three things, and the third is the one that can fix it:
--   * NAMES the state, once per window, with the locomotive's id;
--   * TIMES it, and prints the duration when it heals, because "she came back" and "she
--     came back after forty seconds" are different bugs;
--   * ASKS. `resend` reaches RR_ServerTrain, which calls `sendExtraUpdateToClients()` on
--     her -- present in the LIVE jar (checked with tools/mp_spike/readclass.py, per the
--     `transmitStats` rule), and it both puts her back in `sendToClients` and sets the
--     per-connection `extraUpdate` flag that bypasses the 800 ms send timer
--     (IsoAnimal:1200-1210).
-- The ask is also the instrument: if she still does not arrive after MISS_ASK_MAX tries
-- the log says so in as many words, and what is left is on the server's side of the wire
-- rather than a mystery on this one.
--
-- The 2 s threshold is deliberate: a chunk cycle costs a window under a second and there
-- were two of them in a ten-minute test, so warning below that would print noise on every
-- ordinary reload and teach the reader to ignore the line that matters.
--------------------------------------------------------------------------
-- THE THRESHOLDS ARE LIVE KNOBS, AND THAT IS WHAT MAKES THIS TESTABLE BY ONE PERSON.
-- The state happens at EVERY chunk cycle and heals in well under a second, so at the
-- shipping threshold a solo test produces nothing to look at -- which is indistinguishable
-- from an instrument that does not work. Set `RR.MPClient.MISS_WARN_TICKS = 6` and an
-- ordinary walk away and back prints the whole chain: the name, the ask, the server's
-- answer, the duration. Put it back to 120 before playing, or every chunk cycle talks.
Client.MISS_WARN_TICKS = 120    -- 2 s with no object before a word is said
Client.MISS_ASK_TICKS  = 60     -- ...and then ask the server again at most once a second
Client.MISS_ASK_MAX    = 20     -- 20 unanswered asks and the ask itself is the suspect
Client.ASK_RESEND      = true   -- false = name and time it, never ask (the A/B of the fix)

-- BEYOND THIS THE MISSING OBJECT IS EXPECTED, AND THE ASK IS PROVABLY USELESS -- measured
-- on the testbed 2026-08-24, solo, and predicted before the run rather than after it.
--
-- The engine streams an ANIMAL to a client only while it passes
-- `connection.RelevantTo(x, y, (getRelevantRange() - 2) * 10)`
-- (AnimalSynchronizationManager:124). That is two tests OR-ed (UdpConnection:258-277): the
-- client's loaded chunk box -- `chunkGridWidth * 8` tiles wide, 19 chunks = +-76 on a
-- 1080p-or-larger screen (IsoChunkMap.CalcChunkWidth) -- and a Chebyshev square of
-- `(relevantRange - 2) * 10` around the player's last reported position, where
-- `relevantRange = clamp(chunkGridWidth, 12, 20) / 2 + 2` (GameServer:2900-2901) = 11, i.e.
-- **+-90 tiles**. We stream the TRAIN to `FAR_RANGE` = 100. Those two numbers disagree, and
-- the gap between them is a ring in which the server tells a client all about a locomotive
-- whose animal it will never send him.
--
-- MEASURED, standing ~95 tiles out along an axis: the object was missing for **395.6
-- seconds**, ended only by walking back in -- and **89 asks changed nothing**, because
-- `sendExtraUpdateToClients` sets its per-connection flag behind `isRelevantTo` (IsoAnimal
-- :1200-1210), the same test. So out here the repair path does not exist, in either
-- direction, and an ask is wire spent to no purpose plus a log line that cries wolf.
--
-- 88 rather than 90: the engine's box is Chebyshev and centred on a position that lags
-- ours by a packet, so the true edge is fuzzy by a tile or two and erring inward only
-- costs a couple of tiles of a state that is invisible at any distance over about forty.
-- NOT a fix for the ring itself -- see the entry in docs/MP_BETA_2026-08-17.md: that is a
-- question about what FAR_RANGE should be, and it is not answered by a threshold here.
Client.RELEVANCE_TILES  = 88

local missing    = {}           -- id -> { since, said, asked, asks }
local missEvents = 0            -- windows this session that crossed MISS_WARN_TICKS
local missWorst  = 0            -- the longest one, in ticks
local missAsks   = 0            -- resend requests sent this session

-- How far is the player from where the server says she is? nil when it cannot be told --
-- and an unknown distance is treated as NEAR, because the near case is the defect and the
-- far case is merely expected: guessing "far" would silence the one report worth having.
local function snapshotRange(s)
    local p = getPlayer()
    if not (p and s and s.x and s.y) then return nil end
    local px, py
    pcall(function() px, py = p:getX(), p:getY() end)
    if not px then return nil end
    local dx, dy = s.x - px, s.y - py
    return math.sqrt(dx * dx + dy * dy)
end

local function noObject(s)
    local id = s.id
    local m = missing[id]
    if not m then m = { since = clientTicks, asks = 0 }; missing[id] = m; return end
    local held = clientTicks - m.since
    if held < (Client.MISS_WARN_TICKS or 120) then return end
    -- FAR OR NEAR IS THE WHOLE MEANING OF THIS LINE, and printing one message for both
    -- would be the same mistake as the brake-hanger pass: measuring what the report NAMES
    -- instead of what it POINTS AT. Out past the engine's animal relevance there is
    -- nothing to see and nothing anyone can do; inside it, a locomotive you are looking at
    -- is not being drawn, and that is the defect.
    local range = snapshotRange(s)
    local far = range and range > (Client.RELEVANCE_TILES or 88)
    if not m.said then
        m.said = true
        missEvents = missEvents + 1
        if far then
            print(string.format("[Railroader] loco %s: no animal object -- she is %.0f"
                  .. " tiles away, past the ~%d where the engine stops streaming an animal"
                  .. " to this client, while we go on streaming the TRAIN to %d. EXPECTED"
                  .. " out here, nothing to see at this range, and no request can help:"
                  .. " measured 395.6 s and 89 asks on the testbed. She comes back on the"
                  .. " way in.", tostring(id), range, Client.RELEVANCE_TILES or 88, 100))
        else
            print(string.format("[Railroader] loco %s: THIS CLIENT HAS NO ANIMAL OBJECT"
                  .. " FOR HER at %s tiles -- she is invisible here while her sound, her"
                  .. " panel and her levers all keep working off the record. THIS is the"
                  .. " reported defect. Asking the server for an animal update.",
                  tostring(id), range and string.format("%.0f", range) or "?"))
        end
    end
    if far then return end                 -- the ask cannot reach out here; do not spend it
    if not Client.ASK_RESEND then return end
    if m.asked and clientTicks - m.asked < (Client.MISS_ASK_TICKS or 60) then return end
    m.asked  = clientTicks
    m.asks   = m.asks + 1
    missAsks = missAsks + 1
    local p = getPlayer()
    if p then
        pcall(function() sendClientCommand(p, "RailroaderMP", "resend", { id = id }) end)
    end
    if m.asks == (Client.MISS_ASK_MAX or 20) then
        print(string.format("[Railroader] loco %s: asked the server %d times over %.0f s"
              .. " and she has still not arrived -- the gap is on the SERVER's side of the"
              .. " wire (she is not in its animal update stream, or out of this"
              .. " connection's relevant range). Send this line with the server log.",
              tostring(id), m.asks, held / 60))
    end
end

local function objectBack(id)
    local m = missing[id]
    if not m then return end
    missing[id] = nil
    local held = clientTicks - m.since
    if held > missWorst then missWorst = held end
    if m.said then
        print(string.format("[Railroader] loco %s: her animal object is back after %.1f s"
              .. " (%d ask(s)) -- she is drawn again.", tostring(id), held / 60, m.asks))
    end
end

--------------------------------------------------------------------------
-- dropLocal(): PUT THIS CLIENT INTO THE INVISIBLE-LOCOMOTIVE STATE ON PURPOSE, standing
-- next to her, with nobody else on the server (2026-08-24).
--
-- The defect needs a client that has no animal object for a locomotive the server is
-- still talking about, and the only natural producer of that is a chunk cycle -- which
-- needs distance, time, and on the beta evenings several players. This does to THIS
-- client's copy exactly what a chunk unload does to it and nothing else:
-- `IsoAnimal.delete()` is `removeFromWorld` + `removeFromSquare` +
-- `AnimalInstanceManager.remove`, and its broadcast-to-everyone branch is behind
-- `if (GameServer.server ...)` (IsoAnimal:3413-3421) -- so on a client it is local, the
-- server never hears about it, and no other player's screen changes.
--
-- What it is FOR is the A/B nobody could run before:
--   RR.MPClient.ASK_RESEND = false ; RR.MPClient.dropLocal()   -- how long does the
--       ENGINE alone take to put her back, at zero distance? That number is the defect.
--   RR.MPClient.ASK_RESEND = true  ; RR.MPClient.dropLocal()   -- and with the ask.
-- Both print the duration when she returns, so the two runs are comparable numbers
-- rather than two impressions.
--
-- The bogies go with her deliberately: the report is that the WHOLE locomotive vanishes,
-- and a chunk unload takes the client-built trucks in the same pass. Their own sweep
-- rebuilds them ("a bogie was gone from the world while the record still held it"), which
-- is worth watching too -- it is the one part of the wreck this client can repair itself.
--------------------------------------------------------------------------
function Client.dropLocal()
    local T = RR.TrainEntity
    local recs = (T and T.active) or {}
    if #recs == 0 then
        print("[Railroader] dropLocal: this client has no locomotive record -- nothing to"
              .. " drop. Stand where the server is streaming her to you.")
        return
    end
    local bodies, trucks = 0, 0
    for _, rec in ipairs(recs) do
        for _, t in ipairs(rec.trucks or {}) do
            if t.animal then
                pcall(function() t.animal:delete() end)
                trucks = trucks + 1
            end
        end
        if rec.animal then
            pcall(function() rec.animal:delete() end)
            bodies = bodies + 1
        end
    end
    print(string.format("[Railroader] dropLocal: deleted %d carbody/-ies and %d bogie(s)"
          .. " FROM THIS CLIENT ONLY -- the server still has them and is still sending her"
          .. " snapshots. That is the invisible-locomotive state exactly. Watch for the"
          .. " 'NO ANIMAL OBJECT' line (threshold %.1f s), then for her coming back."
          .. "  [ask %s]",
          bodies, trucks, (Client.MISS_WARN_TICKS or 120) / 60,
          Client.ASK_RESEND and "ON" or "OFF"))
end

-- How many locomotives are missing RIGHT NOW, and for how long, for the reports below.
local function missingNow()
    local n, worst = 0, 0
    for _, m in pairs(missing) do
        n = n + 1
        local held = clientTicks - m.since
        if held > worst then worst = held end
    end
    return n, worst
end
Client.missingNow = missingNow
Client.missStats  = function() return missEvents, missWorst, missAsks end

-- sayFallback(e, offBy): "I could not put this train on my copy of the rails", said out
-- loud on the EDGE (2026-08-24). `_posFallback` decides which of two different worlds this
-- client is drawing in -- the body comes off the wire instead of the spline, and since the
-- bogies are placed from route+mileage it decides whether they can be placed at all -- and
-- until the no-bogies report nothing anywhere printed a word when it flipped. Same lesson
-- as `lc` in defect (R) and `rk` in (S): a flag that steers the picture and is written
-- nowhere a human can read costs a day the first time it is wrong. Once per transition,
-- never per packet.
local function sayFallback(e, offBy)
    local now = e._posFallback and true or false
    if e._fbSaid == now then return end
    e._fbSaid = now
    if now then
        print(string.format("[Railroader] loco %s: OFF MY COPY OF THE RAILS%s -- drawing"
              .. " her body from the wire instead of the spline, and her bogies from the"
              .. " body. A route mismatch, not a lost packet.", tostring(e.id),
              offBy and string.format(" by %.1f tiles", offBy) or " (no route here)"))
    else
        print(string.format("[Railroader] loco %s: back on my copy of the rails --"
              .. " body and bogies both off the spline again.", tostring(e.id)))
    end
end

local function apply(s)
    local T = RR.TrainEntity
    if not T then return end
    -- A RECORD IS ONLY REAL WHILE IT IS ON THE LIST (defect (AD), 2026-08-26).
    -- `pending` is a hand-off, not an ownership list: it holds a record while its animal
    -- object is missing so the next packet can resume it. The prune now clears it (see
    -- the stale-prune below), which fixes the case that was measured -- but the belt to
    -- those braces is here, and it is the half that closes the CLASS rather than the
    -- instance: whatever removes a record in future, a resurrected one that is no longer
    -- on `active` must not be treated as live. Otherwise it is handed a fresh emitter and
    -- becomes an object nothing iterates and nothing can ever tear down.
    local e = Client.pending[s.id]
    if e then
        local onList = false
        for _, candidate in ipairs(T.active) do if candidate == e then onList = true; break end end
        if not onList then
            -- It was pruned while it waited. Do not resume it: drop it and fall through
            -- to the scan, which either finds the real record or creates one.
            Client.pending[s.id] = nil
            e = nil
        end
    end
    if not e then
        for _, candidate in ipairs(T.active) do if candidate.id == s.id then e = candidate; break end end
    end
    local a = animal(s.id, e and e.animal)
    -- THE COMPOSITION IS KEPT EVEN WHEN THE PACKET IS NOT (owner in game 2026-09-21: after a
    -- load the cars stood skewed for 5-10 s and then fell into place). A player's first packet is
    -- a FULL one and it is the only thing that carries the consist (`u`) -- and it tends to arrive
    -- before her replica has streamed in, so it was parked here and its `u` went with it. Every
    -- packet after it is a delta, so the record was built as a bare locomotive and the cars went
    -- undrawn until the next full packet: the `ready` heartbeat's answer, 300 ticks later.
    if s.full then Client.pendingComp[s.id] = { u = s.units } end
    -- RUN 5 (2026-10-24): HER OBJECT MISSING IS NOT THE TRAIN MISSING. A long train puts her on the edge
    -- of this client's loaded ground while its cars are under the player, and the engine drops her
    -- replica (chunk cycle / animal relevance) for seconds at a time. This used to RETURN here without
    -- applying anything -- so the whole train froze, went stale and was PRUNED with its cars: a man in
    -- the caboose was let go ("the car is gone"), the car bodies stood on as phantoms with no walls.
    -- A record we already have keeps taking the state; only her own body waits for its object (the
    -- rebind below runs when it comes back). A record we do not have yet still waits, as before.
    if not a then
        noObject(s)
        if not (Client.BODYLESS_APPLY and e and e.animal) then Client.pending[s.id] = e or s; return end
        Client.bodylessApplied = (Client.bodylessApplied or 0) + 1
    else
        objectBack(s.id)         -- the window, if there was one, is over: time it
    end
    -- THE ENGINE REPLACES THE JAVA OBJECT UNDER US, AND THIS RECORD USED TO KEEP THE OLD
    -- ONE FOR EVER (MP beta 2026-08-17, defect (D): ghost carbodies, MANY of them, laid
    -- along the route already driven, and A DIFFERENT SET ON EVERY CLIENT).
    --
    -- The last fact is the diagnosis. Nothing server-side differs per client; chunk
    -- STREAMING does, because it follows where that player has been. And on a client a
    -- chunk cycle destroys and re-creates our locomotive:
    --   * unload: `if (obj instanceof IsoAnimal && GameClient.client)
    --     AnimalInstanceManager.remove(isoAnimal)` then `obj.removeFromWorld()`
    --     (IsoChunk.java:3200-3204) -- the client's registry forgets her;
    --   * the next update: `get(onlineID) == null` -> `animal = new IsoAnimal(...)`,
    --     `AnimalInstanceManager.add(animal, onlineID)`, `addToWorld()`
    --     (AnimalUpdatePacket:158-185) -- A BRAND NEW OBJECT with the same id.
    -- Between those two the server keeps talking about her, which is the
    -- `ObjectModDataPacket.parse: object is null` for animal 16905 that runs at ~2 Hz
    -- through all four of the beta logs.
    --
    -- `animal(s.id)` was already being called on every snapshot and its answer thrown
    -- away whenever the record had a handle -- so we went on posing, alpha-pinning and
    -- rider-pinning a discarded object for the rest of the session. THIS PROJECT ALREADY
    -- KNOWS THE RULE and wrote it down for the cab locker: after a chunk streams back the
    -- object is NEW, a cached handle is a corpse, and re-adding it puts two in the world.
    -- It was never applied here.
    --
    -- Re-binding is the fix; dropping what hung off the OLD body is the other half. The
    -- trucks especially: they are entities this client built itself, they are invisible
    -- to everyone else, and nothing in the engine will ever collect them (RR_Trucks'
    -- header: no onlineID, not in AnimalInstanceManager, AnimalPopulationManager stands
    -- down on a client). A pair left behind per chunk cycle is a trail of bogies down the
    -- line, which is what "some on the rails, some beside them" describes.
    if a and e and e.animal and a ~= e.animal then
        Client.rebinds = Client.rebinds + 1
        -- PRINTED UNCONDITIONALLY, not behind RR.dbgLog, and the beta logs are the reason.
        -- The one trace that would have counted these was `dbg("client record created")`,
        -- and `[Railroader-dbg]` appears ZERO times in all four of them because the flag
        -- defaults to false -- so the evening produced 244/290/71/69 registry misses
        -- (18/17/9/5 separate bursts, i.e. that many chunk cycles per client) and not one
        -- line saying what we did about them. This is a rare event naming a mechanism:
        -- eighteen lines in two hours for the busiest client. Same rule as the spawn line
        -- in defect (F).
        print(string.format("[Railroader] loco %s: the engine replaced the animal object"
              .. " (chunk cycle) -- re-binding (#%d this session)",
              tostring(s.id), Client.rebinds))
        -- Take the old body's followers down FIRST, while the record still points at it:
        -- each of these keys off rec.animal, and after the swap they would clean the new
        -- body instead and leave the old one's dressing standing.
        if RR.Trucks then pcall(function() RR.Trucks.onRemove(e) end) end
        if RR.ParkedWall then pcall(function() RR.ParkedWall.onRemove(e) end) end
        -- ...and put the discarded object out of the world if it is somehow still in it.
        -- removeFromWorld is idempotent enough to be safe on an object the engine has
        -- already dropped, and it is the difference between "we stopped touching the
        -- ghost" and "there is no ghost".
        -- ...and put the discarded object out of the world -- but ONLY after checking it
        -- is still one of ours. `ours()` above makes the lookup safe, and this makes the
        -- DELETION safe independently of it: `removeFromWorld` on the wrong object is not
        -- a wrong pose that the next snapshot corrects, it is somebody's animal gone. A
        -- handle that no longer passes the test is simply dropped, never deleted.
        local old = e.animal
        if ours(old, s.id) then
            -- ORDER MATTERS, AND GETTING IT WRONG MAKES THE GHOST PERMANENT (owner's
            -- symptom, 2026-08-17: "the ghost was the CARBODY, with no bogies").
            --
            --   sceneCullAnimals() walks currentCell.getObjectList()   (IsoWorld:2536)
            --   removeFromWorld()  -> getObjectList().remove(this)     (IsoAnimal:1234)
            --   setSceneCulled(true) -> ModelManager.instance.Remove   (IsoGameCharacter:1893)
            --
            -- So an object taken out of the world is never visited by the culler again,
            -- which means nothing will ever call setSceneCulled on it, which means its
            -- MODEL is never removed from ModelManager and goes on being drawn. That is
            -- what a "stuck model" is, and removeFromWorld is the call that creates it --
            -- this line used to be exactly that call, alone.
            --
            -- Drop the model FIRST, while the object is still something the engine will
            -- accept the call for, then take the object out.
            pcall(function() old:setSceneCulled(true) end)
            pcall(function() old:removeFromWorld() end)
        else
            -- Unconditional too: this line means the handle we were about to delete was
            -- NOT ours, i.e. the id collision described above actually happened. It must
            -- never be discovered later from a player wondering where his cow went.
            print(string.format("[Railroader] loco %s: the old handle is no longer one of"
                  .. " ours -- dropping it, NOT removing it from the world.", tostring(s.id)))
        end
        e.animal = a
        -- A rebind is a chunk cycle: the locomotive's Java object was replaced, and so
        -- were its collider segments' -- which arrive unshielded. Put the sweep back on
        -- its fast interval rather than waiting out the slow one.
        shieldTick, shieldEvery = 0, SHIELD_FAST
        e.hw = nil                       -- cached from the old object's size
        e._wallSize, e._cabSize = nil, nil
        -- The new object starts with no animation player of its own, so the facing seed
        -- has to be re-earned or the re-bound body stands skewed exactly as a freshly
        -- joined one did (defect (E)). Same for the smoothing filter's own state: it is
        -- about the OLD model's angle.
        e._facingLanded = nil
        e._visDirX, e._visDirY = nil, nil
        e._appliedDirX, e._appliedDirY = nil, nil
        local hu = e.units and RR.Consist.head(e.units)     -- HER unit, wherever she stands (4a)
        if hu then
            hu.animal = a
            hu._facingLanded = nil
            hu._visDirX, hu._visDirY = nil, nil
            hu._appliedDirX, hu._appliedDirY = nil, nil
        end
            -- Defect (N): NOT A COMBAT TARGET, and god mode is the FORCED overload.  A melee
        -- swing that lands on one of our animals on a connected client walks
        -- CombatManager -> HitReactionNetworkAI.CalcHitReactionWeapon -> calcHitDir ->
        -- getNextAnimationTranslationLength, which reads the TARGET's animation clips --
        -- a static one-bone mesh has none, the throw reaches IngameState.updateInternal
        -- and the client leaves the world in the same frame.  `setGodMod(true)` alone can
        -- NEVER have shielded it: the one-argument form is capability-gated and forces the
        -- flag to false for an animal.  Full note in RR_TrainEntity.suppressAI.
        pcall(function() a:setExtraInfoFlag(CheatType.GOD_MODE, true) end)
        pcall(function() a:setShootable(false) end)
        pcall(function() a:setIsInvincible(true) end)
        pcall(function() if (a:getHealth() or 1) <= 0 then a:setHealth(100) end end)
    end
    if a and (not e or not e.animal) then
        e = { id = s.id, animal = a, drive = RR.Drive.newState(), engine = RR.Engine.newState() }
        -- M5: this record's body is posed by poseOneUnit below, which adds NEITHER the
        -- route world offset NOR the RR_Calibrate per-direction render offset that
        -- singleplayer's RR_TrainEntity.applyPose adds. Anything hung off the body has
        -- to be drawn in the same frame or it slides out from under her, so the frame is
        -- stated once, here, rather than guessed at by each consumer. Today the one
        -- consumer is RR_Trucks. (That the multiplayer body is drawn uncalibrated at all
        -- is a separate gap -- see docs/MP_MERGE_LOG.md, M5.)
        -- M5 set this to `false` because the multiplayer body was posed with neither the
        -- route world offset nor the calibration, so a truck that calibrated itself would
        -- have slid against a frame that had not. Since 2026-08-19 the body IS calibrated
        -- -- splinePose above and the server's unitPose both apply it -- so the trucks
        -- must too, or they would be the ones off the rails. The route world offset is
        -- still not applied here and still does not matter: it belongs to the demo route,
        -- which multiplayer never runs (rec.ox is nil, which the trucks read as 0).
        e.calib = nil
        T.active[#T.active + 1] = e
        -- v1.0.13 (client animal protection): mirror RR_TrainEntity.suppressAI
        -- on the REPLICATED animal. The server makes the loco invincible, but the
        -- client's own copy carries its own health -- a stale/zero-health copy
        -- made e.animal:isDead() true, and RR_Ride.onTick then auto-dismounted
        -- the player right after every board. Revive + invincible here so the
        -- client copy never reports a phantom death.
            -- Defect (N): NOT A COMBAT TARGET, and god mode is the FORCED overload.  A melee
        -- swing that lands on one of our animals on a connected client walks
        -- CombatManager -> HitReactionNetworkAI.CalcHitReactionWeapon -> calcHitDir ->
        -- getNextAnimationTranslationLength, which reads the TARGET's animation clips --
        -- a static one-bone mesh has none, the throw reaches IngameState.updateInternal
        -- and the client leaves the world in the same frame.  `setGodMod(true)` alone can
        -- NEVER have shielded it: the one-argument form is capability-gated and forces the
        -- flag to false for an animal.  Full note in RR_TrainEntity.suppressAI.
        pcall(function() a:setExtraInfoFlag(CheatType.GOD_MODE, true) end)
        pcall(function() a:setShootable(false) end)
        pcall(function() a:setIsInvincible(true) end)
        pcall(function() if (a:getHealth() or 1) <= 0 then a:setHealth(100) end end)
        dbg("client record created: loco %s", tostring(s.id))
    end

    -- COMPOSITION (M2). Only a FULL packet may set it -- there, absence means
    -- "one unit", which is what every packet in this build says. A delta never
    -- carries composition at all, so it can neither add nor drop a car; between
    -- full packets the only thing that changes a consist is the discrete
    -- "consist" event (see receive). A record that has never seen a full packet
    -- still needs a list to walk, hence the second line.
    -- 4c (E8): each CAR's condition and wreck ride in the same list (`c` / `w`, absent at their
    -- defaults) and are read AFTER the bind -- bindUnits keeps the unit tables when the
    -- composition is unchanged, and the state must land on them either way. Absent = 1.0 and on
    -- the rails, so a full packet is also what heals a `unit` event this client missed.
    if s.full then
        bindUnits(e, s.units, s.id)
        if RR.Consist.applyWire then RR.Consist.applyWire(e.units, s.units) end
        Client.pendingComp[s.id] = nil
    elseif not e.units then
        -- a record built from a delta: the composition its parked full packet (or a `consist`
        -- event) carried, if one arrived before her object did -- see above
        local pc = Client.pendingComp[s.id]
        bindUnits(e, pc and pc.u, s.id)
        if RR.Consist.applyWire then RR.Consist.applyWire(e.units, pc and pc.u) end
        Client.pendingComp[s.id] = nil
    end

    -- Doc §4.2: resync-tagged packets (fresh full snapshot / wake-up after the
    -- relevance quiet stretch) re-base the buffer on truth -- no interpolation
    -- across the gap.
    --
    -- TWO GUARDS, BOTH ADDED 2026-08-21 WITH MP BETA DEFECT (S) ("she judders at
    -- speed, worse the faster she goes"). The root cause was on the server -- a
    -- resync flag set at record creation and never cleared, so EVERY packet arrived
    -- tagged `rk` and this block ran 20 times a second, which made the whole of
    -- doc §6 dead code. That is fixed in RR_ServerTrain (markResync / rebaseFor).
    -- These two are the client's own half, and they matter for the same reason the
    -- command-sequence fix (defect (R)) has a client half: a new client will meet
    -- an un-updated server, and a wire rule that only one end enforces is not a rule.
    --
    -- GUARD 1 -- a DELTA packet can never be a re-base. `rk` says "discard what you
    -- have and start again from this packet", and a delta carries no absolute
    -- anything: its distance is decoded against the very baseline it is telling us
    -- to throw away (doc §3.2). Only a full packet has `dist`. So a delta's `rk` is
    -- meaningless by the wire's own grammar, and honouring it was the whole defect.
    --
    -- GUARD 2 -- the locomotive THIS PLAYER IS SITTING IN is never re-based by a raw
    -- assignment. His camera is bolted to this pose (Ride.pinRider reads renderPose),
    -- so a snap here is a snap of the whole world around him. Everything needed to do
    -- it properly is already below: a small error blends over BLEND_TIME, a large one
    -- is an authoritative rollback with the render bridged at RESYNC_SPEED. So a
    -- genuine resync now reaches the driver the way an obstacle stop always did --
    -- through the prediction validator -- and the assignment is left to the case it
    -- was written for, a locomotive somebody else is driving.
    local seated = (RR.Ride and RR.Ride.current == e and not e.derailed) and true or false
    if s.rk and (s.full or Client.REBASE_ON_DELTA) then
        Client.rebases = Client.rebases + 1
        if s.full then Client.rebasesFull = Client.rebasesFull + 1 end
        resetBuffer(e, seated)
        e._posFallback = false
        if not seated then
            e._dCorr, e._vCorr, e._rollback = nil, nil, nil
            e._wasRidden = false
            e.distance = s.distance or 0
            e.drive.v = s.v or 0
            e.drive.notchEff = s.ne or 0
            e.drive.brakeLevel = s.bl or 0
        end
    elseif s.rk then
        -- Counted rather than silent: a stream of these means the server is on a build
        -- older than 2026-08-21 and is still tagging every delta. RR.MPClient.report().
        Client.rebasesIgnored = Client.rebasesIgnored + 1
    end

    e.routeId = s.routeId
    e.baseId = e.baseId or s.routeId
    -- Engine/lights travel only when they changed (delta wire), so update the
    -- record only when the field is present -- never regress a stale default.
    if s.engineOn ~= nil then
        local wasRunning = e.engine.running
        -- v1.0.5 (derail = dead engine): a wrecked loco's prime mover is OFF no
        -- matter what the stream says. The server stops the engine on derail; this
        -- belt-and-braces stops a stale/buffered pre-derail snapshot from
        -- resurrecting the engine hum on the wreck.
        e.engine.running = s.derailed and false or (s.engineOn and true or false)
        -- v1.0.10 (sound sync): the engine one-shots (catch "vroom" / shutdown
        -- spin-down) are played HERE on the server-authoritative running<->off
        -- EDGE, on every client, LOCAL-ONLY (RR_Sound uses playSoundImpl, so the
        -- game's PlaySound/PlayWorldSound auto-replication cannot stack the sound
        -- per client). In MP this is the only path for these one-shots (RR_Ride's
        -- key sequence early-outs); it also covers stalls / immobilize / derail,
        -- which previously were silent in MP. The FIRST engine field per record
        -- (join / first sight) never fires an edge -- a late joiner near a running
        -- loco must not hear a catch "vroom".
        if e._engineSeen and RR.Sound and RR.Sound.engineCatch and RR.Sound.engineStop then
            if e.engine.running and not wasRunning then
                pcall(function() RR.Sound.engineCatch(e) end)
            elseif not e.engine.running and wasRunning and not s.derailed then
                -- ...BUT NOT WHEN SHE JUST WRECKED (owner, 2026-08-19: on a derail the
                -- engine note faded away and the ordinary shutdown one-shot played over
                -- it, so a crash sounded like someone politely switching her off).
                --
                -- Singleplayer says this in as many words in RR_TrainEntity.derail --
                -- *"no shutdown honk here: the derail one-shot IS the sound event"* -- and
                -- it is not decoration. The two are different events: a shutdown is the
                -- prime mover spinning down because the driver asked, and a derail is
                -- 112 tonnes hitting something. Playing both makes the second sound like
                -- the first.
                --
                -- The flag is read off THIS snapshot rather than from our own record,
                -- because the server sets `derailed` and stops the engine in the same tick
                -- (RR_ServerCollision.stopHard), so `dr` and `eo` travel in one packet --
                -- the edge and the reason for it arrive together. The blast itself comes
                -- from the `impact` event, which carries the speed and the derail flag
                -- since the same day.
                --
                -- The engine LOOPS still fade rather than cut, and that is not this: they
                -- fade in singleplayer too, because Sound.update crossfades them off the
                -- moment `running` goes false. What made it read as an orderly shutdown
                -- was the honk on top.
                pcall(function() RR.Sound.engineStop(e) end)
            end
        end
        e._engineSeen = true
    end
    -- THE PHASE IS APPLIED ON ITS OWN, and it has to be (2026-08-19). It used to live
    -- inside the `eo` branch above, which was harmless while the server force-started
    -- the diesel -- `eo` and `ep` changed in the same tick, so the phase always had a
    -- packet to ride in on. It is fatal to a real start sequence: through the whole
    -- prime and the whole crank `eo` does NOT change (she is not running, and she was
    -- not running before), so `ep` -- which is change-only -- arrives ALONE, and the
    -- phase would have been thrown away every time.
    --
    -- That would have shipped the server-side starter looking exactly like the defect it
    -- fixes: no pump, no starter loop (RR_Sound crossfades those off `phase` and nothing
    -- else), a dead START bar on the control stand, and a client latch that never sees
    -- the attempt begin. Two changed lines in the file that consumes it, and none of the
    -- work upstream would have been visible.
    --
    -- A WRECK'S PRIME MOVER IS OFF -- BUT HER STARTER IS NOT, AND THE OVERRIDE COULD NOT
    -- TELL THE TWO APART (owner, 2026-09-05: *"I tried to start her many times on the
    -- server and every attempt was pure silence -- no sound, no message at all"*).
    --
    -- The blanket `s.derailed and "off"` was written when a wreck was a locomotive nobody
    -- could start, and it is still right about the DIESEL: a stale buffered snapshot must
    -- never leave a dead locomotive humming. It is wrong about the STARTER, because since
    -- Task 2.M slice 2 the last phase of putting her back on the rails is a man in her cab
    -- cranking her -- and `phase` is the only thing that carries the start sequence to a
    -- client. Everything a player can see or hear during those ~3.1 s reads this one
    -- field: RR_Sound crossfades the fuel pump and the starter motor off `priming` /
    -- `cranking` and off nothing else, and RR_HudModel fills the quadrant's PRIME / CRANK
    -- bar from it. Forced to "off", the layers sat at zero and the quadrant never left
    -- START -- so four real attempts and four refusals in one evening produced not one
    -- sound, not one moving pixel, and no way to tell a working starter from a dead key.
    --
    -- So the override now names the phases it is FOR. `running` and `warmup` on a wreck
    -- are the stale-snapshot case and stay forced off; `priming` and `cranking` are a
    -- hand on a switch the server is really turning, and they come through.
    if s.enginePhase ~= nil or s.engineOn ~= nil then
        local ph = s.enginePhase or (e.engine.running and "running" or "off")
        if s.derailed and ph ~= "priming" and ph ~= "cranking" then ph = "off" end
        e.engine.phase = ph
    end
    if s.warmupTime ~= nil then e.engine.warmupTime = s.warmupTime end
    -- The starter's own two timers. Read by nothing but the control stand's quadrant
    -- (RR_HudModel fills the START bar from them), and NOT predicted locally: see the
    -- latch below for why the starter is the one control this client does not guess at.
    if s.primeTime ~= nil then e.engine.primeTime = s.primeTime end
    if s.crankTime ~= nil then e.engine.crankTime = s.crankTime end
    if s.fuel ~= nil then e.engine.fuel = s.fuel end
    if s.battery ~= nil then e.engine.battery = s.battery end
    if s.condition ~= nil then e.engine.condition = s.condition end
    if s.frame ~= nil then e.engine.frame = s.frame end
    if s.consistHeld ~= nil then e._sHeld = s.consistHeld end
    if s.stranded ~= nil then e._sStranded = s.stranded end
    -- Stale diesel (defect (F), 2026-08-17). Applied like the other three, and it
    -- matters more than they look: Engine.tryStart runs HERE, on the driver's machine,
    -- so this field is an input to the catch roll and not a read-out. Without it every
    -- multiplayer start was resolved against fresh diesel.
    if s.fuelQuality ~= nil then e.engine.fuelQuality = s.fuelQuality end
    -- v1.0.4 (switch-route fix): a switch net's route MUST stay the through-route
    -- (TrackGraph.buildThrough, switch-aware). Overwriting it with the base
    -- registry route here silently reverted routing to the DEFAULT branch on
    -- every packet -- the client then predicted the default direction at a
    -- thrown switch and rubber-banded on every snapshot (routeStateKey still
    -- matched, so the re-anchor guard below never rebuilt it). Non-graph routes
    -- keep the registry as their source of truth.
    if not (e.baseId and RR.TrackGraph and RR.TrackGraph.has(e.baseId)) then
        e.route = RR.Routes and RR.Routes.get(s.routeId) or e.route
    end
    e.lightState = e.lightState or RR.Lights.newState()
    -- normHead: an un-updated server still sends 2 for a bright headlight (RR_Lights)
    if s.head ~= nil then e.lightState.head = RR.Lights.normHead(s.head) end
    if s.cab ~= nil then e.lightState.cab = s.cab and true or false end
    -- v1.0.3f: headlight end (faceSign) is server-authoritative for REMOTE locos.
    -- The DRIVEN loco keeps its own deadbanded local value (no RTT flicker); the
    -- periodic reconcile below re-checks it against this authoritative one.
    local riddenHere = RR.Ride and RR.Ride.current == e
    if not riddenHere then
        if s.fs ~= nil then e.faceSign = s.fs
        elseif s.faceSign ~= nil then e.faceSign = s.faceSign end
    end
    e.driver, e.passengers, e.derailed = s.driver, s.passengers or {}, s.derailed and true or false
    e.deckRiders = s.deckRiders
    if Client.applyLocoDoors then Client.applyLocoDoors(e, s.locoDoors, s.locoDoorHealth) end
    -- (AV) A HOLD IS A LEVEL, NOT AN EDGE: it stands on the wire until the server has
    -- moved the object, so `_lockerHold` is assigned from every packet rather than
    -- latched. The ack is re-sent while it stands (cheap, and a lost one must not wedge
    -- the hold until HOLD_MAX) -- but only by a client that is SEATED in that cab, since
    -- nobody else can see the container and therefore nobody else can hold a transfer
    -- for it. RR_LockerAccess reads `_lockerHold` in its ISInventoryTransferAction guard.
    e._lockerHold = s.lockerHold and true or false
    if e._lockerHold and RR.Ride and RR.Ride.current == e then
        if not (RR.LockerAccess and RR.LockerAccess.transferPending
                and RR.LockerAccess.transferPending(e)) then
            local p = getPlayer()
            if p then
                pcall(sendClientCommand, p, "RailroaderMP", "lockerack", { id = e.id })
            end
        end
    end
    -- Where AUTHORITY last said the body stands. Kept for the instrument below and
    -- for nothing else: the engine's own animal sync teleports a replicated animal
    -- whose drawn position is more than 10 tiles from the last packet it received
    -- (NetworkPlayerAI.java:470), and our interpolated write is what that distance
    -- is measured against. This snapshot is the same server pose the animal packet
    -- is built from, so it is the closest thing to `realx` a Lua file can hold.
    e._snapX, e._snapY = s.x, s.y
    if s.derailed then
        if not e._dbgDerailed then
            e._dbgDerailed = true
            dbg("loco %s is DERAILED: pos=(%.1f,%.1f,%.1f) dir=(%.3f,%.3f)",
                tostring(s.id), s.x or 0, s.y or 0, s.z or 0, s.dirX or 0, s.dirY or 0)
        end
    else
        e._dbgDerailed = nil
    end
    -- THE ACK, AND UNTIL 2026-08-21 IT WAS WRITTEN HERE AND READ NOWHERE -- an
    -- instrument that existed, cost a wire field, and was not connected to anything.
    --
    -- `lc` is the highest control sequence the server has accepted for this
    -- locomotive. Our own counter lives on THIS record and starts at zero every
    -- session, reconnect or record rebuild, while the server's mark outlives all
    -- three -- so a client can come back to a locomotive already counting past it and
    -- have every packet it sends dropped, silently, by RR_ServerTrain's staleness
    -- gate. That is exactly what the owner's testbed did on 2026-08-21: `starter
    -- engaged.` eleven times, the 90-tick "the server never picked the starter up"
    -- after each, and a normal start on the twelfth -- because a held start latch
    -- re-sends every 9 ticks and he had burned his way past the stale mark by hand.
    --
    -- One line closes it for good: never let our counter sit below the mark the server
    -- is measuring us against. Seq only has to RISE, so adopting a higher number is
    -- free -- and adopting one another driver put there is harmless for the same
    -- reason. It also heals a client talking to a server that has not been updated,
    -- which the server-side per-player fix on its own cannot do.
    e._lastAckSeq = s.lastCmdSeq or e._lastAckSeq
    if (e._lastAckSeq or 0) > (e._sendSeq or 0) then
        -- Said once per record: a jump means our input WAS being discarded (or was
        -- about to be), which is the defect above and must not be invisible again.
        if not e._seqAdopted then
            e._seqAdopted = true
            print(string.format("[Railroader] loco %s: adopting the server's command"
                .. " sequence %d (ours was %d) -- below it, every control packet is"
                .. " silently discarded.", tostring(e.id), e._lastAckSeq, e._sendSeq or 0))
        end
        e._sendSeq = e._lastAckSeq
    end
    local player = getPlayer()
    local onlineId = player and player:getOnlineID()
    local seat = onlineId and ((s.driver == onlineId and 0) or e.passengers[onlineId])
    if seat ~= nil then
        e.seat, e.passenger = seat, seat > 0
        if RR.Ride and RR.Ride.current ~= e then
            -- v1.0.11 (seat race): suppress the STALE pre-release packet. A state
            -- packet generated before the server processed our "release" still
            -- lists us as driver; auto-mounting from it re-seated the player a
            -- few frames after every dismount ("reload: re-seated driver in the
            -- cab"), so E toggled dismount instead of boarding and the follow-up
            -- release was rejected (NotAboard). Skip the auto-mount within a
            -- 2s grace of a MANUAL dismount unless the player explicitly pressed
            -- E to board again (RR_Ride.mountNearest sets _boardPending).
            local justDismounted = false
            if e._dismountAt and getTimestampMs then
                pcall(function() justDismounted = (getTimestampMs() - e._dismountAt) < 2000 end)
            end
            if not justDismounted or e._boardPending then
                dbg("seat=%s for loco %s: MOUNT", tostring(seat), tostring(s.id))
                RR.Ride.mountRecord(e, true, seat)
            else
                dbg("seat=%s for loco %s: stale re-seat SKIPPED (dismount grace)", tostring(seat), tostring(s.id))
            end
        end
        e._boardPending = nil
    elseif onlineId and RR.Ride then
        -- (AY) THE SERVER SAYS HE IS NOT ABOARD, and that is the sentence a step-off has
        -- been waiting for. It is told FIRST, above the phantom-mount branch, because
        -- both are readings of the same fact and only this one is true on every path:
        -- the branch below fires solely when the client still thinks it is seated, which
        -- is exactly the case a completed step-off is not. Without it, `Ride.leaving()`
        -- would only ever expire on its timer -- a latch nobody lets go of, which is the
        -- shape of half this register.
        if RR.Ride.leaveConfirmed then pcall(RR.Ride.leaveConfirmed, e) end
        if RR.Ride.current == e then
            -- v1.0.11 (seat race): the server no longer seats this player (release
            -- processed / kicked / seat pruned) but the client is still mounted --
            -- drop the phantom mount QUIETLY (no release command: the server already
            -- knows). Before this, the client stayed "seated" with dead controls and
            -- E kept fighting the phantom seat instead of re-boarding.
            dbg("seat=nil for loco %s while mounted: QUIET DISMOUNT", tostring(s.id))
            RR.Ride.dismount(true)
        end
    end

    local ridden = RR.Ride and RR.Ride.current == e
    -- Control fields: server truth for REMOTE locos only. The DRIVEN loco keeps
    -- its OWN lever (the player's intent) -- a lagging snapshot must not flash the
    -- HUD notch back after W/S/R. Server truth is stashed so a rejected control
    -- can roll the lever back. (The driver's v/notchEff are likewise never
    -- overwritten while riding: the local sim owns them, so the needles stay smooth.)
    e._sReverser, e._sThrottle, e._sBrake = s.reverser, s.throttle, s.brakeInput
    -- ...AND EVERYTHING ELSE `Drive.step` EATS, kept purely so the two sides can be put
    -- side by side (2026-08-22). With defect (V) closed the remaining fault is that the
    -- client's prediction is systematically SLOWER than the server's -- `errV` sits at
    -- +5.6 m/s -- and the same physics fed the same inputs cannot do that, so one of the
    -- inputs differs. Every one of these travels change-only in a delta, which is exactly
    -- how a client comes to hold a stale one for a whole session and never be told.
    -- STICKY, because both travel CHANGE-ONLY in a delta (2026-09-02). Assigning them
    -- straight wrote nil over the last known value on every packet that happened not to
    -- carry them, and every reader spells that `or 0` -- i.e. "the server is stopped",
    -- which is the one answer a speed gate must not be handed for free. RR_Ride's
    -- step-off gate (AY) and its shutdown gate both read `_sV`; a stale number is an
    -- honest one and a nil is not.
    if s.notchEff ~= nil then e._sNotchEff = s.notchEff end
    if s.v ~= nil then e._sV = s.v end
    -- THE RE-RAILING JOB, AND IT IS THE ONLY COPY THIS CLIENT HAS (Task 2.M slice 2).
    -- Everything that draws the procedure -- the menu entry's label, the tooltip's process
    -- map, the cab slice for the pull, the pass bar's own name -- is a function of this,
    -- and RR_RerailWork.saveJob deliberately writes nothing here: the animal's modData on
    -- a client is a replica the server overwrites on its own schedule, so a second writer
    -- would put one truth in two places and they would disagree for exactly as long as it
    -- took the next packet to arrive.
    --
    -- Each field is applied only when it came, because in a delta an absent field means
    -- UNCHANGED. In a full packet decodeWire has already filled all three with the default
    -- (a fresh job), so a locomotive that has been re-railed -- which VOIDS the job -- is
    -- reset here rather than left holding the phase it was lifted out of.
    if s.jobStage ~= nil or s.jobPass ~= nil or s.jobFails ~= nil then
        local j = (RR.Rerail and (e.job or RR.Rerail.newJob())) or nil
        if j then
            e.job = RR.Rerail.normalise({
                stage = s.jobStage or j.stage,
                pass  = s.jobPass  or j.pass,
                fails = s.jobFails or j.fails,
            })
        end
    end
    if s.jobCrew ~= nil then e.rerailCrew = (s.jobCrew ~= "") and s.jobCrew or nil end   -- run 4 #15
    if s.engineOn ~= nil then e._sEngineOn = s.engineOn and true or false end
    if s.enginePhase ~= nil then e._sPhase = s.enginePhase end
    if s.condition ~= nil then e._sCond = s.condition end
    -- Passengers (and remote locos) still mirror the server's lever; only the
    -- DRIVER keeps his own.
    if not ridden or (ridden and e.passenger) then
        e.reverser, e.throttle, e.brakeInput = s.reverser, s.throttle, s.brakeInput
    end

    -- Route identity: rebuild the through-route when it can have changed (first
    -- sight, switch state, route id). Re-parameterization rebases the buffer.
    local stateKey = ""
    if e.baseId and RR.TrackGraph and RR.TrackGraph.has(e.baseId) then
        stateKey = RR.TrackGraph.stateKey(e.baseId)
    end
    if (not e.route) or e.routeStateKey ~= stateKey or e._routeIdSeen ~= s.routeId
       or (e._stubbed or false) ~= (e._sStranded or false) then
        e._routeIdSeen = s.routeId
        reanchorRoute(e, s.x, s.y, s.dirX, s.dirY)
        resetBuffer(e)
        e._dCorr, e._vCorr, e._posFallback = nil, nil, false
    end

    -- FROM HERE DOWN THE FUNCTION SPEAKS THIS CLIENT'S MILEAGE, NEVER THE SERVER'S.
    -- `sd` is the snapshot's distance translated into our own route's numbering (see the
    -- header above reanchorRoute for the defect that makes the two differ). Everything
    -- that follows -- the self-heal, errD, the rollback, the interpolation buffer -- was
    -- written against a number it assumed was ours, and every one of them was wrong by a
    -- constant the moment she stood on a branch. One translation, at the top, so no reader
    -- has to remember which frame it is holding.
    if e._distBias == nil then deriveBias(e, s) end
    local sd = (s.distance or 0) + (e._distBias or 0)
    if e.distance == nil then e.distance = sd end   -- non-graph routes: distance comes from the snapshot

    -- Self-heal a route/snapshot mismatch (e.g. a switch state we haven't seen yet).
    --
    -- THE `else` BRANCH IS NEW (2026-08-21) AND IT IS A DEBT THE RE-BASE FIX CALLED IN.
    -- `_posFallback` is the "I could not put this train on my copy of the rails" flag,
    -- and it demotes the record to straight-line world-space poses. Nothing ever set it
    -- back to false from here -- it was cleared by the re-base block above, which used
    -- to run on every single packet and therefore hid the omission. With `rk` reduced to
    -- what it means, a single transient mismatch would have latched the flag for the
    -- rest of the session and taken the train off the spline for good. The flag is a
    -- statement about the CURRENT packet, so it is now written from the current answer
    -- in both directions.
    --
    -- AND IT HAS TO BE ABLE TO GIVE UP WITHOUT BURNING THE CLIENT DOWN (defect (AB),
    -- 2026-08-26). A re-anchor is `graphLocate` over every edge of the net plus a
    -- `buildThrough` -- the most expensive thing this file does -- and it sat on the
    -- packet path with nothing between it and a mismatch that could not be healed. The
    -- owner's log is the measurement: a re-anchor and a rollback on every one of 20
    -- snapshots a second, for as long as he stood there, at three frames a second. The
    -- mismatch was real and no number of retries could have fixed it, which is the whole
    -- point: when the answer does not change, asking faster only costs frames. So a
    -- failed heal stands the retry down for RETRY_QUIET seconds. The flag stays true and
    -- the degraded path (body off the wire) keeps drawing her in the right place.
    -- A WRECK IS OFF THE RAILS BY DEFINITION (owner, on the testbed 2026-09-26: after a hard
    -- strike she came off and her two cars were drawn "in one line behind her, as if they had come
    -- off with her"). Her wire pose is the frozen derail pose -- shoved ~1.5 tiles sideways and
    -- yawed (RR_Wreck.derailPose) -- which is past ROUTE_TOL from the rails at her mileage, so this
    -- heal read "not on my rails", set `_posFallback`, and with it RR_Cars.draw laid her cars along
    -- HER wreck heading, while the server holds every car she did not take with her ON THE RAILS.
    -- For a wreck the question is only whether her mileage can be translated: the bias measured
    -- off her wreck position (deriveBias refuses one past BIAS_TOL). Known -> the cars hang off
    -- her mileage on the rails, and the ones that came off lie at their own `u.wreck`.
    if e.route and e.derailed then
        if e._distBias == nil then deriveBias(e, s) end
        e._posFallback = (e._distBias == nil)
        sd = (s.distance or 0) + (e._distBias or 0)
    elseif e.route then
        local p = splinePose(e, sd)
        if p then
            local dx, dy = p.x - s.x, p.y - s.y
            if dx * dx + dy * dy > ROUTE_TOL * ROUTE_TOL then
                -- The knob is read HERE and the stamp records WHEN, not UNTIL: a
                -- deadline computed at the time of the failure cannot be shortened
                -- afterwards, so `RETRY_QUIET = 0` would not take effect until the
                -- deadline it was meant to cancel had passed anyway -- a live knob that
                -- is not live, which is the same trap as RESYNC_EVERY_PACKET being a knob
                -- on one end of a wire whose other end ignored it.
                local now = clientTicks
                local quietFor = (Client.RETRY_QUIET or 0) * 60
                if e._healFailedAt and (now - e._healFailedAt) < quietFor then
                    Client.healsSkipped = Client.healsSkipped + 1
                else
                    reanchorRoute(e, s.x, s.y, s.dirX, s.dirY)
                    deriveBias(e, s)
                    sd = (s.distance or 0) + (e._distBias or 0)
                    resetBuffer(e, seated)
                    p = splinePose(e, sd)
                    local q = p and ((p.x - s.x) * (p.x - s.x) + (p.y - s.y) * (p.y - s.y))
                             or ((ROUTE_TOL + 1) * (ROUTE_TOL + 1))
                    e._posFallback = (q > ROUTE_TOL * ROUTE_TOL)
                    e._healFailedAt = e._posFallback and now or nil
                    Client.heals = Client.heals + 1
                    sayFallback(e, e._posFallback and math.sqrt(q) or nil)
                end
            else
                e._posFallback = false
                e._healFailedAt = nil
                sayFallback(e, nil)
            end
        end
    else
        e._posFallback = true
        sayFallback(e, nil)
    end

    if e.derailed then
        -- Terminal wreck: pin the server pose; no interpolation.
        resetBuffer(e)
        e.distance = sd
        e.lastPose = { x = s.x, y = s.y, z = s.z, dirX = s.dirX, dirY = s.dirY }
        e.renderPose = e.lastPose
        -- ...AND THE DRIVE STATE COMES OFF THE WIRE TOO (owner, 2026-08-26). This branch
        -- took the pose and left `e.drive` frozen at whatever it held in the tick she
        -- wrecked -- and the two branches below both set it, so a derail was the one path
        -- that did not. A wreck does not move, so nothing ever brought it down again: the
        -- client believed she was still doing line speed for the rest of the session.
        --
        -- TWO REPORTED SYMPTOMS, ONE MISSING LINE, and neither reads as a speed bug:
        --   * "the wheel-on-rail sound went on playing" -- RR_Sound takes the roll layer's
        --     volume from the speed, so a frozen 14 m/s is a locomotive that never stops;
        --   * "the driver could not leave the cab -- it told him to stop her first" --
        --     `Ride.requestDismount` gates on `e.drive.v` and latched `pendingDismount`
        --     for ever on a wreck that can never slow down. The SERVER never refused:
        --     `IGUI_RR_Reject_StopToLeave` does not occur once in its log, and its own
        --     `e.drive.v` was zeroed by the derail. The client was refusing on its own
        --     arithmetic, which is why the log line is ours and not a reject packet.
        e.drive.v          = s.v or 0
        e.drive.notchEff   = s.notchEff or 0
        e.drive.brakeLevel = s.brakeLevel or 0
        e._dCorr, e._vCorr = nil, nil   -- nothing left to predict, so nothing to correct
    elseif ridden then
        -- Driven loco: client-side prediction validated against the server.
        if not e._wasRidden then
            e._wasRidden = true
            resetBuffer(e)
            e._dCorr, e._vCorr = nil, nil
        end
        -- THE SERVER'S SIM MAY BE BEHIND ITS OWN CLOCK (run 4 #12, the second solo measurement,
        -- 2026-10-22). A server frame past MAX_FRAME (0.25 s) is paid back over the next frames, and
        -- every snapshot sent meanwhile is `ar` old on top of the transport -- up to 1 s. Our prediction
        -- runs in real time (PRED_REALTIME), so against such a snapshot she always read ahead by v x ar:
        -- errD -9..-22 tiles at 28 m/s, errV 0.00, every few seconds, and each one a rollback that
        -- snapped her BACK to the stale point. The server will cover that ground with the same controls
        -- in the steps it still owes, so her honest position NOW is its mileage carried forward by v x ar.
        -- Knob Client.SERVER_BACKLOG = false -> compare against the stale point, as before.
        local lag = s.backlog or 0
        if Client.SERVER_BACKLOG and lag > 0 then
            lag = math.min(lag, Client.SERVER_BACKLOG_MAX or 1.0)
            sd = sd + (s.v or 0) * lag
            Client.backlogN = (Client.backlogN or 0) + 1
            if lag > (Client.backlogWorst or 0) then Client.backlogWorst = lag end
        end
        local errD = sd - (e.distance or 0)
        local errV = (s.v or 0) - (e.drive.v or 0)
        -- SAMPLED ON EVERY SNAPSHOT, not only when it trips a rollback (2026-08-22).
        -- The rollback print is a censored sample by construction: it only ever shows
        -- errD ABOVE the threshold, so reading the steady state off it is reading the
        -- tail and calling it the distribution. That is how "3.5 tiles" came to look
        -- like a constant when nothing had measured the other 95% of the packets.
        Client.errDSum = Client.errDSum + math.abs(errD)
        Client.errDN = Client.errDN + 1
        -- THE LAST SNAPSHOTS BEFORE A ROLLBACK (run 4 #12, 2026-10-22): three rollbacks of errD -9..-11 at
        -- errV 0 survived every fix, and nothing said what the twelve packets before each looked like.
        -- A ring of the last TRACE_N samples, printed with the rollback line.
        do
            local tr = Client._trace
            if not tr then tr = { n = 0 }; Client._trace = tr end
            local N = Client.TRACE_N or 12
            tr.n = tr.n + 1
            local slot = ((tr.n - 1) % N) + 1
            local r = tr[slot]
            if not r then r = {}; tr[slot] = r end
            r.tick, r.errD, r.errV, r.lag, r.sv, r.pd, r.corr =
                s.tick, errD, errV, lag, s.v or 0, e.distance or 0, e._dCorr or 0
        end
        if math.abs(errD) > Client.errDMax then Client.errDMax = math.abs(errD) end
        if math.abs(errD) > 2 then Client.errDBig = (Client.errDBig or 0) + 1 end
        -- ...and how far apart the packets actually LAND here, in wall-clock ms. The
        -- server emits at 20 Hz from inside its sim steps but its frame is capped at
        -- 10 Hz (GameServer.java:822), so they arrive in pairs: the mean says the rate,
        -- the max says the staleness a prediction has to cover.
        -- THE LAST THING THE SERVER SAID, KEPT WITH THE CLOCK IT WAS SAID AT.
        -- Defect (BD): a client whose frames are longer than the engine will compensate
        -- for cannot integrate its way to the truth, and the honest answer for that
        -- frame is the server's own mileage dead-reckoned forward at the server's own
        -- speed. Both halves are needed and only one of them was ever kept: `sd` was a
        -- local that died with this function.
        e._authD = sd
        if getTimestampMs then
            local nowMs = 0
            pcall(function() nowMs = getTimestampMs() end)
            if e._lastArrMs and nowMs > e._lastArrMs then
                local gap = nowMs - e._lastArrMs
                Client.arrGapSum = Client.arrGapSum + gap
                Client.arrGapN = Client.arrGapN + 1
                if gap > Client.arrGapMax then Client.arrGapMax = gap end
            end
            e._lastArrMs = nowMs
            e._authMs = nowMs
        end
        -- Post-rollback prediction lock: while it holds, the local sim stays
        -- frozen at the authoritative state (blend corrections still track the
        -- server). Released once the server actually moves, or after PRED_LOCK_TIME
        -- -- this stops the predict -> rollback -> predict rubber-band against a
        -- persistent obstacle stop.
        local justReleased = false
        if e._predLock and e._predLock > 0 then
            e._predLock = e._predLock - 1 / 60
            if (s.v or 0) ~= 0 then
                e._predLock = 0
                justReleased = true
            end
        end
        -- The distance threshold, optionally widened by the lead a prediction is entitled
        -- to at this speed (see LEAD_TOLERANT). errV is NOT widened: a speed disagreement
        -- is never explained by latency, and since defect (W) it reads exactly 0.00.
        --
        -- DECLARED HERE, ABOVE THE CHAIN, and that is not style. Put inside the first
        -- branch it still PARSES -- Lua is happy with statements before an `elseif` -- but
        -- the local dies with that branch and the `elseif` then reads a nil global, which
        -- throws at the first rollback and nowhere else. Parse-clean and fatal at runtime
        -- is precisely what hard rule 2 exists for, and `loadfile` said OK.
        local resyncDist = RESYNC_DIST
        if Client.LEAD_TOLERANT then
            resyncDist = RESYNC_DIST + math.abs(e.drive.v or 0) * (Client.LEAD_ALLOWANCE or 0)
            -- ...but never past the range a bridge can cover. Beyond ROLLBACK_SNAP a
            -- rollback TELEPORTS instead of easing, so a threshold above it would trade
            -- a soft correction we do not need for a hard one we cannot hide.
            resyncDist = math.min(resyncDist, ROLLBACK_SNAP - 1)
        end
        if e._rollback then
            -- render bridge in progress: the sim is frozen at the authoritative
            -- state; the next snapshot after it completes re-establishes the blend.
        elseif not justReleased and (math.abs(errD) > resyncDist or math.abs(errV) > RESYNC_V) then
            -- AUTHORITATIVE ROLLBACK: the prediction diverged (loss gap, obstacle
            -- stop, derail, stall). Snap the SIM state to the server snapshot and
            -- bridge the RENDER pose at RESYNC_SPEED for ROLLBACK_DUR_MIN..MAX
            -- (teleport past ROLLBACK_SNAP -- a bridge that long reads as slow-mo).
            local from = e.renderPose or splinePose(e, e.distance or sd)
            local fromD = e.distance                     -- mileage the bridge starts at
            e.distance = sd
            e.drive.v = s.v or 0
            e.drive.notchEff = s.notchEff or 0
            e.drive.brakeLevel = s.brakeLevel or 0
            e._dCorr, e._vCorr = nil, nil
            e._predLock = PRED_LOCK_TIME
            local to = splinePose(e, e.distance)
            local gap = math.abs(errD)
            if to and gap <= ROLLBACK_SNAP then
                e._rollback = {
                    from = from, to = to, t = 0, fromD = fromD,
                    dur = math.max(ROLLBACK_DUR_MIN, math.min(ROLLBACK_DUR_MAX, gap / RESYNC_SPEED)),
                }
            else
                e._rollback = nil
            end
            Client.rollbacks = Client.rollbacks + 1
            Client.lastErrD, Client.lastErrV = errD, errV
            -- ONE LINE A SECOND, AND IT CARRIES WHAT IT SWALLOWED (defect (AB)). A
            -- rollback is a per-snapshot event, so a bare print here is 20 lines a second
            -- for as long as anything is wrong -- 1854 of them in the log that produced
            -- this fix, all identical, which is a console nobody can read a real error
            -- out of afterwards. Rate-limited on the CLIENT clock rather than on
            -- getTimestampMs: this must not depend on a call behind a pcall.
            local n = (e._rbQuiet or 0)
            if not e._rbSaidTick or (clientTicks - e._rbSaidTick) >= 60 then
                e._rbSaidTick, e._rbQuiet = clientTicks, 0
                print(string.format("[Railroader] prediction rollback: errD=%.2f errV=%.2f%s",
                      errD, errV, n > 0 and string.format(" (+%d in the last second)", n) or ""))
                local tr = Client._trace
                if tr and Client.TRACE_PRINT ~= false then
                    local N = Client.TRACE_N or 12
                    local parts = {}
                    for k = math.max(1, tr.n - N + 1), tr.n do
                        local r = tr[((k - 1) % N) + 1]
                        if r then
                            parts[#parts + 1] = string.format("t%d e%.1f v%.2f ar%.0f c%.1f", r.tick or 0, r.errD or 0,
                                                              r.errV or 0, (r.lag or 0) * 1000, r.corr or 0)
                        end
                    end
                    print("[Railroader]   the snapshots before it (tick errD errV ar-ms blend-left): " .. table.concat(parts, " | "))
                end
            else
                e._rbQuiet = n + 1
                Client.rollbacksQuiet = Client.rollbacksQuiet + 1
            end
        else
            -- Small error: normal network lead / prediction noise -- blend.
            e._dCorr = errD
            e._vCorr = errV
        end
        if not e._posFallback then
            e.lastPose = splinePose(e, e.distance or 0) or e.lastPose
        else
            -- OFF OUR COPY OF THE RAILS: the wire is then the ONLY thing that knows where
            -- she is, and this branch used to write nothing at all -- so `lastPose` kept
            -- whatever the spline had last clamped out, five thousand tiles away, and
            -- everything downstream believed it. That phantom is what made the stray sweep
            -- delete the server's whole collider chain (defect (AB)). A degraded record must
            -- still be an HONEST one.
            e.lastPose = e.lastPose or {}
            e.lastPose.x, e.lastPose.y, e.lastPose.z = s.x, s.y, s.z
            e.lastPose.dirX, e.lastPose.dirY = s.dirX, s.dirY
            e.lastPose.d = nil
        end
    else
        if e._wasRidden then
            e._wasRidden = false
            resetBuffer(e)
            e._predLock = nil
        end
        if not e._lastTick or (s.tick or 0) > e._lastTick then
            e.distance = sd
            e.drive.v = s.v or 0
            e.drive.notchEff = s.notchEff or 0
            e.drive.brakeLevel = s.brakeLevel or 0
            pushSnapshot(e, snapshotOf(s, sd))
            e._resyncReq = false                            -- stream alive again
            if e._posFallback then
                e.lastPose = { x = s.x, y = s.y, z = s.z, dirX = s.dirX, dirY = s.dirY }
            else
                e.lastPose = splinePose(e, e.distance) or
                    { x = s.x, y = s.y, z = s.z, dirX = s.dirX, dirY = s.dirY }
            end
        end
    end

    -- v1.0.16: stamp the packet as "just seen" with the CLIENT clock so the
    -- stale-prune compares like with like (see clientTicks note).
    e._lastSeen = clientTicks
    if RR.LightsRender and not e.lights then RR.LightsRender.onSpawn(e) end
    if RR.Sound and not e.snd then RR.Sound.onSpawn(e) end
    -- M5: the two bogies. Since Task 3.C the rr_loco mesh is the CARBODY ALONE
    -- (RR_LocoBody.fbx), so without these she is drawn with no trucks under her. They
    -- carry no state and are never sent: this client derives both from the consist state
    -- it already has, and the entities it builds are local to it (RR_Trucks' header has
    -- the engine line that guarantees that). Built here rather than at record creation
    -- because onSpawn needs a pose, and e.lastPose is only set further up this function.
    if RR.Trucks and not e.trucks and e.lastPose then pcall(RR.Trucks.onSpawn, e) end
    Client.pending[s.id] = nil
end

--------------------------------------------------------------------------
-- next() is NOT available in Project Zomboid's Kahlua, so a bare
-- `next(nets)` call crashes the client ("Object tried to call nil").
-- Non-empty check via pairs() instead.
local function tableNonEmpty(t)
    if not t then return false end
    for _ in pairs(t) do return true end
    return false
end

--------------------------------------------------------------------------
-- reanchorNets(nets): rebuild the through-route of every loco on the listed
-- base nets (centred on its current world pose, so nothing jumps) and rebase
-- its interpolation buffer / corrections. v1.0.4 (far-junction fix): a switch
-- thrown AHEAD of a train leaves the shared-prefix parameterization unchanged,
-- so the buffer and distance are kept -- a player throwing a switch at a
-- faraway junction never freezes a watching client's train. Only when the
-- train already crossed the fork (old-route tail inside the buffer) do we
-- reset and re-baseline.
--------------------------------------------------------------------------
local function reanchorNets(nets)
    local T = RR.TrainEntity
    if not (T and nets and tableNonEmpty(nets)) then return end
    for _, rec in ipairs(T.active) do
        if rec.baseId and nets[rec.baseId] and rec.animal then
            local oldRoute = rec.route
            local oldDist = rec.distance
            local px, py, fx, fy = rec.animal:getX(), rec.animal:getY(), 1, 0
            if rec.lastPose then
                px, py = rec.lastPose.x, rec.lastPose.y
                fx, fy = rec.lastPose.dirX or 1, rec.lastPose.dirY or 0
            end
            if not reanchorRoute(rec, px, py, fx, fy) then
                -- route could not be rebuilt: leave everything as-is
            elseif oldRoute and oldDist ~= nil then
                local prefix = RR.TrackGraph.sharedPrefixDist(oldRoute, rec.route)
                local crossed = (rec.distance or 0) > prefix + 1e-3
                if not crossed then
                    if rec.hold and (rec.hold.distance or 0) > prefix + 1e-3 then crossed = true end
                    if rec.seq then
                        for _, snap in ipairs(rec.seq) do
                            if (snap.distance or 0) > prefix + 1e-3 then crossed = true break end
                        end
                    end
                end
                rec._rollback = nil
                if crossed then
                    resetBuffer(rec)
                    rec._dCorr, rec._vCorr = nil, nil
                end
            else
                resetBuffer(rec)
                rec._dCorr, rec._vCorr, rec._rollback = nil, nil, nil
            end
        end
    end
end

--------------------------------------------------------------------------
-- applySwitches(switches): fold the server's authoritative switch states into
-- the local TrackGraph (shape { [baseId] = { [switchId] = "normal"|"reverse" } })
-- and re-anchor the nets whose state actually changed (world pose stays
-- continuous). Used by the full "state" snapshot (late joiner / periodic ready
-- -- switch states are server-authoritative, so a client that joined after a
-- throw must not keep predicting the default branch). The one-shot "switch"
-- event re-anchors its net unconditionally via reanchorNets.
--------------------------------------------------------------------------
local function applySwitches(switches)
    if not (switches and RR.TrackGraph) then return end
    local changedNets = {}
    for baseId, states in pairs(switches) do
        if type(states) == "table" and RR.TrackGraph.has(baseId) then
            local before = RR.TrackGraph.stateKey(baseId)
            for switchId, state in pairs(states) do
                if state == "normal" or state == "reverse" then
                    RR.TrackGraph.setState(baseId, switchId, state)
                end
            end
            if RR.TrackGraph.stateKey(baseId) ~= before then changedNets[baseId] = true end
        end
    end
    reanchorNets(changedNets)
end

local function receive(module, command, args)
    if module ~= "RailroaderMP" then return end
    if command == "state" then
        Client.reserves = (args or {}).reserves or Client.reserves
        -- v1.0.4: authoritative switch states ride the full snapshot, so apply
        -- them BEFORE the entities (the state-key guard re-anchors correctly).
        applySwitches(args and args.switches)
        -- what a snapshot costs (2026-11-04: `RR_MPClient OnServerCommand` 1.7-4.3 ms a packet, unsplit)
        local Pf = RR.Prof
        local pt = (Pf and Pf._hooked and Pf.enabled) and Pf.t0() or nil
        for _, s in ipairs((args or {}).entities or {}) do
            local dec = decodeWire(s)
            if pt then Pf.add("recv/decode", pt); pt = Pf.t0() end
            if dec then apply(dec) end
            if pt then Pf.add("recv/apply", pt); pt = Pf.t0() end
        end
    elseif command == "switch" then
        -- v1.0.4: mirror the server's immediate re-anchor for this net. The
        -- thrower's own client may already hold the state (RR_SwitchAction
        -- applies it optimistically), so always re-materialize here instead of
        -- change-detecting.
        if RR.TrackGraph and RR.TrackGraph.has(args.baseId)
           and (args.state == "normal" or args.state == "reverse") then
            RR.TrackGraph.setState(args.baseId, args.switchId, args.state)
        end
        reanchorNets({ [args.baseId] = true })
        -- The lever is heard HERE, on the server's word, by every client (2026-09-21):
        -- the thrower's perform() only asks. Positional, so a player across the county
        -- hears nothing. The halo goes to the one who threw it (`by`, his online id).
        if ISRRThrowSwitch and ISRRThrowSwitch.throwSound and RR.TrackGraph then
            for _, sw in ipairs(RR.TrackGraph.switches(args.baseId) or {}) do
                if sw.id == args.switchId and sw.at then
                    local cell = getCell()
                    ISRRThrowSwitch.throwSound(cell and cell:getGridSquare(
                        math.floor(sw.at.x), math.floor(sw.at.y), math.floor(sw.at.z or 0)))
                    break
                end
            end
            local me = getPlayer()
            local myId; pcall(function() myId = me and me:getOnlineID() end)
            if args.by ~= nil and myId ~= nil and args.by == myId and ISRRThrowSwitch.sayThrown then
                ISRRThrowSwitch.sayThrown(me, args.state)
            end
        end
    elseif command == "impact" then
        local e = Client.pending[args.id]
        if not e then
            for _, candidate in ipairs((RR.TrainEntity and RR.TrainEntity.active) or {}) do
                if candidate.id == args.id then e = candidate; break end
            end
        end
        if e and RR.Sound then
            if args.kind == "crush" then
                -- v1.0.8: throttle the thud like the SP client (CRUSH_MIN_INTERVAL)
                -- -- a crowd going under together is one hit, not a wall of them.
                e._crushSndCd = (e._crushSndCd or 0) - 1 / 60
                if e._crushSndCd <= 0 then
                    e._crushSndCd = (RR.SoundConfig and RR.SoundConfig.CRUSH_MIN_INTERVAL) or 0.12
                    if RR.Sound.crushImpact then RR.Sound.crushImpact(e) end
                    -- v1.0.8 (SP v1.0.2 foley): a DOWNED body was pulped on the
                    -- ground -- play the blood-splatter squelch on top of the
                    -- thud, throttled with it (the SP caps one splat per tick).
                    if args.downed and RR.Sound.squelch then RR.Sound.squelch(e) end
                end
            elseif RR.Sound.hardImpact then
                -- The speed and the derail flag come off the wire since 2026-08-19. They
                -- used to be a hardcoded (0, false) here, and `Cfg.hardImpactLayers` picks
                -- its layers from exactly those two -- so every multiplayer impact sounded
                -- like a shunt at walking pace, and a derailment, which is the loudest
                -- thing this mod owns, made no bang at all. Old servers send neither, and
                -- the fallbacks are what they used to produce.
                -- `wr` (2026-08-23): the car was written off, not merely struck, so the
                -- derailment's debris collapse goes on top. Absent from an older server,
                -- which reads as false -- the behaviour that shipped before.
                -- 4c (E9): AT THE UNIT THAT STRUCK and at the contact point -- `u` names the car
                -- (absent: her, the old event) and `x`/`y` the contact; singleplayer's call since
                -- 2026-09-16, where a car that meets a railcar is a train's length from her.
                local hit = nil
                if args.u ~= nil and e.units then
                    for _, cu in ipairs(e.units) do
                        if cu.id == args.u then hit = cu.animal; break end
                    end
                end
                -- SAID IN THE LOG (2026-09-24: a car derailed on an obstacle and the owner heard
                -- nothing, and neither log could say whether the event even arrived). One line per
                -- strike -- rare by nature -- with how far from THIS player it was played.
                do
                    local lx, ly, pl = tonumber(args.x), tonumber(args.y), getPlayer()
                    if not lx and hit then pcall(function() lx, ly = hit:getX(), hit:getY() end) end
                    local far = -1
                    if lx and pl then pcall(function() far = math.sqrt((pl:getX() - lx) ^ 2 + (pl:getY() - ly) ^ 2) end) end
                    print(string.format("[Railroader] impact heard: %s at %.1f m/s%s%s, unit %s, %.1f tiles from you",
                          tostring(args.kind), tonumber(args.v) or 0, args.dr and " DERAIL" or "",
                          args.wr and " WRECK" or "", tostring(args.u or "her"), far))
                end
                -- A FELLED OBJECT IS A BREAK, NOT A CRASH (2026-10-25, run 6). Singleplayer's
                -- sweep plays "BreakObject" at the square for a fence, a barrier or a prop and
                -- never a hard-impact tier -- and since the server now sends her real speed with
                -- the "object" event, a sapling at line speed would otherwise pick the HEAVY
                -- tier and its boom, once per tick through a hedgerow. An older server sends no
                -- point and no speed: the old call, unchanged.
                local ox, oy = tonumber(args.x), tonumber(args.y)
                if args.kind == "object" and ox and oy and RR.Sound.oneShotAt then
                    RR.Sound.oneShotAt(e, "BreakObject", nil, ox, oy, e.lastPose and e.lastPose.z)
                else
                    RR.Sound.hardImpact(e, tonumber(args.v) or 0, args.dr and true or false,
                                        args.wr and true or false, hit, ox, oy)
                end
            end
        end
    elseif command == "consist" then
        Client.kickSweep()
        -- M2: the discrete composition event -- coupling and uncoupling, the only
        -- two moments a train's shape changes. It is sent to every client, so a
        -- player watching from the platform sees the car leave the train even
        -- though nothing he can see moved. `u` absent means the consist is now the
        -- locomotive alone, exactly as in a full packet.
        local e
        for _, candidate in ipairs((RR.TrainEntity and RR.TrainEntity.active) or {}) do
            if candidate.id == args.id then e = candidate; break end
        end
        if e then
            bindUnits(e, args.u, args.id)
            if RR.Consist.applyWire then RR.Consist.applyWire(e.units, args.u) end
            dbg("consist for loco %s is now %d unit(s)", tostring(args.id), #e.units)
        else
            -- no record yet (her object has not streamed in): keep it for the record-to-be
            Client.pendingComp[args.id] = { u = args.u }
        end
    elseif command == "cut" then
        Client.kickSweep()
        -- 4d (decision 5): the server describes a standing cut -- its anchor in world coordinates
        -- and its composition with each car's state. RR_Cuts builds the record (its shape is that
        -- file's) with its route rebuilt from the anchor; this file draws it (onRender).
        if RR.Cuts and RR.Cuts.applyRemote then
            local ok, c = pcall(RR.Cuts.applyRemote, args, animal)
            if ok and c then Client.cutPackets = (Client.cutPackets or 0) + 1
            elseif not ok then print("[Railroader] cut packet failed: " .. tostring(c)) end
        end
    elseif command == "cutgone" then
        Client.kickSweep()
        if RR.Cuts and RR.Cuts.dropRemote then pcall(RR.Cuts.dropRemote, args and args.id) end
    elseif command == "uncoupled" then
        Client.kickSweep()
        -- 4d: a train was uncoupled on the server. Everybody hears the lever and the hoses AT THE
        -- JOINT (RR_UncoupleAction's two clips, through the free emitter); the man who did it is
        -- told how many cars he left standing.
        local e
        for _, candidate in ipairs((RR.TrainEntity and RR.TrainEntity.active) or {}) do
            if candidate.id == args.id then e = candidate; break end
        end
        local jx, jy, jz = tonumber(args.x), tonumber(args.y), tonumber(args.z)
        if e and jx and RR.Sound and RR.Sound.oneShotAt then
            pcall(RR.Sound.oneShotAt, e, "RR_SwitchThrow", 1.0, jx, jy, jz)
            pcall(RR.Sound.oneShotAt, e, "RR_BrakeRelease", 1.0, jx, jy, jz)
        end
        local me = getPlayer()
        local myId; pcall(function() myId = me and me:getOnlineID() end)
        if args.by ~= nil and myId ~= nil and args.by == myId then
            pcall(function()
                local t = getText("IGUI_RR_Uncoupled", tonumber(args.n) or 1)
                if not t or t == "IGUI_RR_Uncoupled" then t = "Uncoupled - " .. tostring(args.n) .. " car(s) left standing" end
                HaloTextHelper.addText(me, t)
            end)
            print(string.format("[Railroader] uncoupled on the server: %s car(s) left standing as cut %s",
                  tostring(args.n), tostring(args.cut)))
        end
    elseif command == "coupled" then
        Client.kickSweep()
        -- 4e: A TRAIN COUPLED ONTO A STANDING CUT ON THE SERVER. This client does not predict a
        -- coupling (the outcome is the server's roll of the dice about mass, permit and length); it
        -- is TOLD, and does three things with it: everybody near hears the knuckle AT THE JOINT
        -- (singleplayer's clips, RR_Cuts.meet), the record's predicted speed is scaled by the
        -- server's own answer (momentum over the train's mass -- so the prediction does not run on at
        -- the old speed until the next snapshot rolls it back), and the driver is told.
        -- The composition itself came a moment earlier as `cutgone` + `consist`.
        Client.handleCoupled(args)
    elseif command == "couplestop" then
        -- 4e: the train stands at a cut's coupler and may not couple -- the driver's halo (the server
        -- sends it to him alone, at most once in 3 s)
        Client.handleCoupleStop(args)
    elseif command == "cardeckfall" then
        -- 5c-1: the server rolled a walk out without E -- the animation it came to
        if RR.CarInteriorClient and RR.CarInteriorClient.serverFall then pcall(RR.CarInteriorClient.serverFall, args) end
    elseif command == "cardoor" then
        -- 5a: the server moved a car's sliding door -- the target at once and the sound at the door
        -- (RR_CarDoorClient.heard); the car's wire entry carries the same target
        if RR.CarDoorClient and RR.CarDoorClient.heard then pcall(RR.CarDoorClient.heard, args) end
    elseif command == "locodoor" then
        -- Task 3.H W7a: the server moved HER cab door -- the target at once, the sound at the doorway
        if RR.LocoDoorsClient and RR.LocoDoorsClient.heard then pcall(RR.LocoDoorsClient.heard, args) end
    elseif command == "locobang" then
        -- W7e: a zombie banged on her shut door (the server took the hp) -- the thump and the shake
        if RR.LocoDoorsClient and RR.LocoDoorsClient.heardBang then pcall(RR.LocoDoorsClient.heardBang, args) end
    elseif command == "lococrash" then
        -- W7d: a full stop under him on her walkway -- the server hurt him; he goes down where he stands
        local Cl = RR.CarInteriorClient
        local p = getPlayer()
        if p and Cl and Cl.knockDown then Cl.knockDown(p) end
        print(string.format("[Railroader] loco walk: a full stop at %.1f m/s under you on her walkway (car-crash damage %s)",
            tonumber(args and args.v) or 0, tostring(args and args.dmg)))
    elseif command == "cardoorbroke" then
        -- Task 3.F phase 8: the zombies broke a caboose's end door -- gone at once, BreakDoor at it
        if RR.CarDoorClient and RR.CarDoorClient.heardBroke then pcall(RR.CarDoorClient.heardBroke, args) end
    elseif command == "cardoorfixed" then
        -- phase 8: a man hung a new door -- shut at once, the completion sound, his halo
        if RR.CarDoorClient and RR.CarDoorClient.heardFixed then pcall(RR.CarDoorClient.heardFixed, args) end
    elseif command == "unit" then
        -- 4c (E8): ONE CAR'S STATE CHANGED ON THE SERVER -- a strike (`c`), a derail (`w`), a lift
        -- (neither). `i` is its place in the train and `a` its animal id; the index is believed
        -- only when the id agrees, so an event that crosses a composition change is dropped and
        -- the next full packet (which carries the same fields) heals it. Absent c / w mean 1.0
        -- and on the rails -- RR_Consist.readWire, the rule the full packet is read by.
        local e
        for _, candidate in ipairs((RR.TrainEntity and RR.TrainEntity.active) or {}) do
            if candidate.id == args.id then e = candidate; break end
        end
        local u = e and e.units and e.units[tonumber(args.i) or 0]
        if u and (args.a == nil or u.id == args.a) and RR.Consist.readWire then
            RR.Consist.readWire(u, args)
            Client.unitEvents = (Client.unitEvents or 0) + 1
        else
            Client.unitEventsDropped = (Client.unitEventsDropped or 0) + 1
        end
    elseif command == "horn" then
        -- Server-broadcast horn edge (the driver's own client already played it
        -- locally at the key poll, so only OTHER clients replay the sound, each
        -- with its own distance falloff -- 0 at 200 tiles).
        --
        -- "THE DRIVER'S OWN CLIENT" IS WHAT THE COMMENT SAID AND `RR.Ride.current ~= e`
        -- IS NOT WHAT IT MEANS (defect (BC), owner 2026-09-06). `Ride.current` is set by
        -- `mountRecord` for seat 0 and for seat 3 alike, so this dropped the broadcast
        -- for the PASSENGER -- the one listener sitting under the tifon, who pressed
        -- nothing and had nothing to skip. Reported as "the second player heard neither
        -- the horn nor the bell for the whole run", and provable from his own log: four
        -- `bell ON` lines on the driver's console and not one on his, while
        -- `bellOnLocomotive` prints that line unconditionally.
        --
        -- `Ride.isDriverOf` is the rule, derived from `seatRefusal` so it cannot drift
        -- from what the throttle asks; `true` is passed on so `Sound` knows this is a
        -- REPLAY and does not re-ask a seat gate the presser has already passed.
        local e
        for _, candidate in ipairs((RR.TrainEntity and RR.TrainEntity.active) or {}) do
            if candidate.id == args.id then e = candidate; break end
        end
        if e and RR.Sound and RR.Ride and not RR.Ride.isDriverOf(e) then
            if args.on then RR.Sound.hornOnLocomotive(e, true)
            else RR.Sound.hornOffLocomotive(e) end
        end
    elseif command == "bell" then
        -- Server-broadcast bell state (defect (G), 2026-08-17). Same shape as the horn
        -- above and for the same reason: the client that pressed L already rang it
        -- locally, so only OTHER clients replay it, each with its own distance falloff.
        -- A STATE, not a toggle: two clients toggling from different starting points
        -- diverge on the first missed packet, and a bell is a loop -- a divergence there
        -- rings for ever rather than for a frame.
        local e
        for _, candidate in ipairs((RR.TrainEntity and RR.TrainEntity.active) or {}) do
            if candidate.id == args.id then e = candidate; break end
        end
        -- Same correction as the horn above, and the same defect (BC): the test was
        -- "is the local player in this cab", the rule is "is he the man who rang it".
        if e and RR.Sound and RR.Ride and not RR.Ride.isDriverOf(e) then
            if args.on then RR.Sound.bellOnLocomotive(e, true)
            else RR.Sound.bellOffLocomotive(e) end
        end
    elseif command == "rejected" then
        local reason = (args and args.reason) or "IGUI_RR_Reject_Unknown"
        print("[Railroader] " .. reason)
        -- Reject reasons are translation keys (IGUI_RR_Reject_*); resolve them
        -- so the player sees localised text, keep the key as a last fallback.
        pcall(function()
            local txt = getText(reason)
            if not txt or txt == "" or txt == reason then txt = reason end
            HaloTextHelper.addBadText(getPlayer(), txt)
        end)
        -- The server refused a control: roll the lever back to the last server
        -- state so the HUD can't sit on a phantom notch the server never accepted.
        local id = args and args.id
        -- (AY) ...EXCEPT THIS ONE, WHICH HAS NOBODY IN THE SEAT TO HEAR IT. A refused
        -- `release` lands after the client has already put the player on the ground, so
        -- `RR.Ride.current` is nil and every line below this is a no-op for it. Handing
        -- it to RR_Ride re-arms the stale-packet grace, so the snapshots that still name
        -- him driver cannot drag him back into the cab while he decides what to do -- and
        -- says, in his own console, what the halo could not: press E again.
        if reason == "IGUI_RR_Reject_StopToLeave" and RR.Ride and RR.Ride.releaseRefused then
            pcall(RR.Ride.releaseRefused, id)
        end
        -- A REPAIR THE SERVER REFUSED rings the failure cue, as a refused plan does in
        -- singleplayer (2026-09-17). `what` is the service op here, so a refused pour or
        -- siphon does not sound like a repair that failed.
        if args and args.what == "uncouple" and RR.Sound and RR.Sound.cue then
            pcall(function() RR.Sound.cue(getPlayer(), "FixingItemFailed") end)
        end
        if args and (args.what == "repair" or args.what == "node") and RR.Sound and RR.Sound.cue and RR.Repair then
            pcall(function() RR.Sound.cue(getPlayer(), RR.Repair.FAIL_SOUND) end)
        end
        local e = RR.Ride and RR.Ride.current
        -- NOT for a refused START (2026-10-25): that refusal is about the starter, and the
        -- levers in the same packet were ACCEPTED -- the commonest case is the reverser
        -- thrown out of N mid-crank, which the server took and then refused the starter
        -- over. Rolling it back to the last snapshot put the cab's handle in N while the
        -- server's stood in F, until the next snapshot moved it again.
        if id and e and e.id == id and e._sThrottle ~= nil
           and not (args and args.what == "start") then
            e.throttle = e._sThrottle
            e.reverser = e._sReverser or 0
            e.brakeInput = e._sBrake or 0
        end
        -- ...and drop the START latch when it was the starter that was refused. The
        -- latch is held for a whole three-second sequence, so without this the lever
        -- stays down until the "never picked the starter up" timeout, which then tells
        -- the player the opposite of what the halo just told him: the server heard him
        -- perfectly and said no.
        if id and e and e.id == id and args and args.what == "start" then
            -- Refused WHILE it was turning = the interlock cutting the starter: the
            -- contactors' click, as in singleplayer (RR_Ride's refusal branch).
            local ph = e.engine and e.engine.phase
            if (ph == "priming" or ph == "cranking") and RR.Sound and RR.Sound.engineFail then
                pcall(RR.Sound.engineFail, e)
            end
            e._starting, e._startWaitAt, e._startSeen = nil, nil, nil
        end
        -- ...AND END THE RE-RAILING BAR WHEN IT WAS A PASS THAT WAS REFUSED (Task 2.M
        -- slice 2). The bar asks once per pass, so a client whose own copy of the rule
        -- disagrees with the server's would otherwise run to the next boundary and be
        -- refused there too, for the rest of a fourteen-minute phase: one halo every
        -- thirty-seven seconds, and not one of the passes banked. `what` is what tells
        -- this rejection from any other; without it there is nothing to key on, which is
        -- exactly why the starter's refusal grew the field in the first place.
        if args and args.what == "rerail" then
            pcall(function() ISTimedActionQueue.clear(getPlayer()) end)
        end
    elseif command == "history" then
        -- Authoritative re-baseline after a loss gap: replay the server's retained
        -- snapshots into the interpolation buffer (the driven loco is skipped --
        -- it re-syncs through live snapshots + rollback).
        local riddenRec = RR.Ride and RR.Ride.current
        for _, s in ipairs((args or {}).entities or {}) do
            if not (riddenRec and riddenRec.id == s.id) then apply(s) end
        end
    elseif command == "startlog" then
        -- ONE PRESS OF THE STARTER, AS THE SERVER RESOLVED IT (2026-08-19). The roll
        -- happens on the server now, and the man who spent the charge is here -- so the
        -- arithmetic is sent to him and printed into HIS console.txt, in the wording
        -- singleplayer uses, through the same Engine.attemptLine both sides call.
        --
        -- This is the whole point of the 2026-08-10 instrument stack and the reason it
        -- was not simply left on the server: the line exists to tell a stranded player
        -- whether an input went to zero or the dice were cruel, and an answer only the
        -- host can read is an answer the reporter cannot attach to his report. The
        -- server logs it too, named by locomotive and driver -- one event, two readers,
        -- neither of them guessing.
        --
        -- The NUMBERS travel, not the finished string, so RR.Ride.startReport() can
        -- show the last authoritative attempt beside its own reading of the machine.
        local rec = RR.Ride and RR.Ride.current
        local id  = args and args.id
        if RR.Engine and args then
            local line = RR.Engine.attemptLine(tonumber(args.n) or 1, args.f,
                                               tonumber(args.roll) or 0, args.res)
            print(line)
            if rec and id and rec.id == id then
                rec._lastAttempt = { n = tonumber(args.n) or 1, roll = tonumber(args.roll) or 0,
                                     res = args.res, f = args.f }
            end
        end
        -- ...AND THE OUTCOME IS SAID OUT LOUD, through singleplayer's own definition
        -- (owner, 2026-09-05). This branch used to speak for exactly one outcome --
        -- `started` -- and print nothing for a miss, which is the outcome a player meets
        -- most often on a cold, worn locomotive: four attempts in the reporting log,
        -- every one of them resolved correctly by the server, and not one sound or
        -- message on the machine of the man who pressed the key. Ride.startOutcome is
        -- the one place that decides what a catch, a miss, a dry tank and a flat bank
        -- sound like, so the two modes cannot drift.
        if rec and id and rec.id == id then
            pcall(function() RR.Ride.startOutcome(rec, args and args.res, args and args.n) end)
        end
    elseif command == "nodeRepaired" then
        -- REPAIR_DESIGN step 5: the server did the pass. Its answer rings the same cue and
        -- halo singleplayer's bar does, out of the same ladder row -- the bar predicted nothing.
        local L = RR.Repair and RR.Repair.ladder(args and args.node)
        local p = getPlayer()
        if p and L then
            local ok = args.success == true
            pcall(function()
                if not HaloTextHelper then return end
                if ok then HaloTextHelper.addText(p, getText(L.doneKey))
                else HaloTextHelper.addBadText(p, getText("IGUI_RR_RepairFailed")) end
            end)
            if RR.Sound and RR.Sound.cue then
                pcall(function() RR.Sound.cue(p, ok and L.doneSound or RR.Repair.FAIL_SOUND) end)
            end
        end
        print(string.format("[Railroader] node repair on %s%s (%s): %s", tostring(args and args.id),
            (args and args.car ~= nil) and (" car " .. tostring(args.car)) or "",
            tostring(args and args.node), (args and args.success) and "OK" or "FAILED"))
    elseif command == "serviced" then
        -- Server confirmation for a successful repair: green halo + a log line, so
        -- the context-menu click has immediate visible feedback.
        -- M6: the halo names the METHOD the server actually applied, out of the same
        -- RR_Repair row the server planned from. Two methods now say very different
        -- things -- a wrench pass is a repair, a strip of tape is not -- and reading
        -- "repaired" after taping her is the kind of small lie that teaches a player
        -- the tape is a second wrench.
        local m = RR.Repair and RR.Repair.method(args and args.method or "wrench")
        local p = getPlayer()
        if p and HaloTextHelper then
            pcall(function() HaloTextHelper.addText(p, getText(m and m.doneKey or "IGUI_RR_Repaired")) end)
        end
        -- ...and the same CUE singleplayer rings when the pass takes, out of the same
        -- method row (2026-09-17). The bar itself predicted nothing, so this is the only
        -- place the sound of a successful repair can come from on a client.
        if p and m and RR.Sound and RR.Sound.cue then
            pcall(function() RR.Sound.cue(p, m.doneSound) end)
        end
        print(string.format("[Railroader] locomotive %s repaired by %s, condition %.3f",
            tostring(args and args.id), tostring(args and args.method or "wrench"),
            tonumber(args and args.condition) or -1))
    elseif command == "rerailwork" then
        -- ONE ATTEMPT AT THE PULL, AS THE SERVER RESOLVED IT (Task 2.M slice 2). The dice
        -- are thrown where the state is and the man who spent four hours of game time is
        -- HERE, so the arithmetic is sent to him and printed into HIS console.txt, through
        -- the same Rerail.attemptLine singleplayer prints. That is the whole point of the
        -- 2026-08-10 start-instrument stack applied to a second mechanic: a line that only
        -- the host can read is a line the reporter cannot attach to his report.
        --
        -- The NUMBERS travel, not the finished string, so a later reader can show them
        -- beside its own reading of the odds.
        --
        -- THE HALO AND THE CUE ARE FIRED HERE AND NOWHERE ELSE ON A CLIENT: the timed
        -- action deliberately does not predict this (see its perform()), because a
        -- predicted "back on the rails" the server then contradicts is the fuel pump
        -- falling silent mid-crank, one mechanic over. Success needs no message of its own
        -- -- `rerailed` arrives in the same breath and says it -- so what is said here is
        -- WHICH of the two things failed, which is the half that sends the player back to
        -- different work.
        local W = RR.RerailWork
        if RR.Rerail and args then
            print(RR.Rerail.attemptLine({
                a = tonumber(args.a), chanceA = tonumber(args.ca),
                b = tonumber(args.b), chanceB = tonumber(args.cb),
                verdict = args.verdict, fails = tonumber(args.fails), cost = tonumber(args.cost),
            }))
        end
        -- RUN 4 #17: NO halo and no cue HERE any more. The job the server sends next says what
        -- happened (RR_RerailWork.watch -> RR_Rerail.outcome -> Work.outcome), to every man on
        -- that wreck's crew -- the committer included -- and once; playing it here as well said
        -- it twice to him and never to his mates.
        if W and W.noteWorked and args then
            W.noteWorked(args.car ~= nil and { isCarTarget = true, carId = args.car } or { id = args.id })
        end
    elseif command == "rerailed" then
        -- v1.0.8: server confirmation for an admin re-rail -- green halo so the
        -- right-click click has immediate visible feedback (the state stream
        -- already dropped the wreck pose for every client).
        -- RUN 4 #17: it went to EVERY client on the server, and a lift by the procedure is said by
        -- the crew's own outcome (RR_RerailWork.watch). So: `proc` = quiet here; an admin lift is
        -- said to the man who asked for it (Client.requestRerail notes the ask).
        local p = getPlayer()
        local key = args and (args.car or args.id)
        local asked = key ~= nil and Client.liftAsked and Client.liftAsked[args.id] ~= nil
        if args and args.proc then p = nil end
        if p and not asked then p = nil end
        if Client.liftAsked and args then Client.liftAsked[args.id] = nil end
        if p and HaloTextHelper then
            pcall(function() HaloTextHelper.addGoodText(p, getText("IGUI_RR_Rerailed", "Back on the rails")) end)
        end
        print(string.format("[Railroader] %s %s re-railed%s", (args and args.car ~= nil) and "car" or
            ((args and args.cut) and "cut" or "locomotive"),
            tostring(args and (args.car or args.id)), (args and args.cars) and
            string.format(" (%d car(s))", tonumber(args.cars) or 0) or ""))
    elseif command == "tripstop" then
        -- Task 3.E C2: the server's trip stop caught her. Its latch is the server's; this client
        -- predicts the same hold (RR_TrackExt.tripControls) from here even if its own prediction
        -- had not crossed the node yet. The halo for whoever is aboard her, the brake for all.
        Client.tripsHeard = (Client.tripsHeard or 0) + 1
        for _, e in ipairs((RR.TrainEntity and RR.TrainEntity.active) or {}) do
            if e.id == (args and args.id) then
                if not e._trip then e._trip = { stopped = false } end
                if RR.Ride and RR.Ride.current == e then
                    local p = getPlayer()
                    if p then
                        pcall(function()
                            local txt = getText("IGUI_RR_TripStop")
                            if not txt or txt == "" or txt == "IGUI_RR_TripStop" then txt = "Trip stop - emergency brake" end
                            HaloTextHelper.addBadText(p, txt)
                        end)
                    end
                end
                -- the sound is her own brake layers, from the full brake the hold applies (no
                -- separate one-shot: RR_BrakeApply LOOPS, and a world emitter never stopped it)
            end
        end
    elseif command == "trackgraph" then
        -- Task 3.E B3: one chunk of a mod's track graph. Merged when every chunk of the newest
        -- registration of that prefix has arrived (RR_TrackReg.applyChunk); every route on this
        -- client is then rebuilt by the stateKey test in apply(), the frame re-measured.
        Client.trackParts = (Client.trackParts or 0) + 1
        if RR.TrackReg then pcall(RR.TrackReg.applyChunk, args) end
    elseif command == "trackgone" then
        if RR.TrackReg and args and args.prefix then pcall(RR.TrackReg.unregister, args.prefix, { fromWire = true }) end
    elseif command == "trackknob" then
        if RR.TrackReg and args then pcall(RR.TrackReg.setEnabled, args.on) end
    elseif command == "rerouted" then
        -- 2026-09-26: the server re-anchored this train's route because she REVERSED (the
        -- points ahead are faced from the other side now -- RR_ServerTrain.reroute). Its mileage
        -- has a new numbering, and this client translates it by an offset measured once per route
        -- (deriveBias, defect (AB)), so the copy here is rebuilt on the next snapshot: the route
        -- key is forgotten, and apply() rebuilds from the snapshot's own position and heading --
        -- through the same switch states -- and measures the offset afresh.
        for _, e in ipairs((RR.TrainEntity and RR.TrainEntity.active) or {}) do
            if e.id == (args and args.id) then
                e.routeStateKey = nil
                Client.reroutes = (Client.reroutes or 0) + 1
            end
        end
    elseif command == "rerailknock" then
        -- STEP 4f: a train shoved a car this player was re-railing, and the shove undid work
        -- (RR_Rerail.knockBack). Singleplayer's halo (RR_Cuts.knockBackJobs), told by the server to
        -- the men who banked a pass on that car; the job itself went back on the wire (`j`), which
        -- is what ends a bar still running on it.
        Client.knockedBack = (Client.knockedBack or 0) + 1
        if RR.RerailWork and RR.RerailWork.noteKnocked and args and args.car ~= nil then
            RR.RerailWork.noteKnocked("C" .. tostring(args.car))         -- run 4 #17: not a failed pull
        end
        local p = getPlayer()
        if p and HaloTextHelper then
            pcall(function()
                local t = getText("IGUI_RR_Rerail_KnockedBack", tonumber(args and args.stage) or 1)
                if not t or t == "IGUI_RR_Rerail_KnockedBack" then
                    t = "The shove knocked the car off - re-railing is back to phase " .. tostring(args and args.stage)
                end
                HaloTextHelper.addBadText(p, t)
            end)
        end
        print(string.format("[Railroader] car %s shoved -- its re-railing is back to phase %s",
              tostring(args and args.car), tostring(args and args.stage)))
    elseif command == "apiunseat" or command == "apiseat" then
        -- THE PUBLIC API'S SEAT ACTIONS, ON THE CLIENT THEY ARE ABOUT (2026-10-08).
        -- RR.API.releaseRider / assignRider run on the SERVER (an interior mod calls them
        -- there) and the seat is the server's to change -- but this client is bound to it,
        -- and the ordinary path from "the snapshot no longer seats me" is Ride.dismount(true),
        -- which sets the body down BESIDE the locomotive. The interior mod is about to put
        -- him somewhere else, so the server says so first, ahead of the snapshot, on the same
        -- ordered channel: by the time the snapshot lands there is no binding left to undo.
        --
        -- `apiunseat` drops the binding WITHOUT placing him, and leaves no dismount grace:
        -- the grace exists to swallow stale pre-release snapshots, and a release the server
        -- made itself has none behind it -- with one standing, an immediate re-assign (the
        -- caller's rollback) would be skipped as stale. `apiseat` marks the coming seat as
        -- intended for the same reason, so the auto-mount takes it even inside a grace a
        -- manual step-off left.
        local id = args and args.id
        local rec
        for _, r in ipairs(RR.TrainEntity and RR.TrainEntity.active or {}) do
            if r.id == id then rec = r; break end
        end
        if command == "apiunseat" then
            if rec and RR.Ride and RR.Ride.current == rec then
                RR.Ride.dismount(true, { place = false })
            end
            if rec then rec._dismountAt = nil end
            if RR.Ride and RR.Ride.leaveConfirmed then pcall(RR.Ride.leaveConfirmed, rec) end
        elseif rec then
            rec._boardPending = true
        end
        dbg("%s for loco %s (record %s)", command, tostring(id), rec and "found" or "not here")
    elseif command == "seatreturn" then
        -- HE LOGGED OUT IN THE CAB AND SHE BRAKED TO A STAND SOMEWHERE ELSE
        -- (2026-08-22, MP beta defect (X)). The server is holding his seat and is
        -- asking his own client to put him back on it.
        --
        -- IT HAS TO BE ASKED FOR, and that is the whole reason this packet exists: a
        -- client owns its own body. PlayerPacket.processServer RELAYS the owner's
        -- packet rather than broadcasting the server's copy, so a position the server
        -- writes for us is overwritten by the next update we send. This is vanilla's
        -- own TeleportPacket.processClient move -- position and last position.
        --
        -- ...AND NOT THE THIRD LINE OF IT, WHICH IS NOT REACHABLE FROM LUA AT ALL
        -- (defect (BE), owner 2026-09-06: three errors in the console at the start of a
        -- session). `TeleportPacket.processClient:69` really does call
        -- `playerObj.getNetworkCharacterAI().resetState()`, and this handler copied it.
        -- But `LuaManager.Exposer.exposeAll` lists `IsoGameCharacter` and `IsoPlayer`
        -- and does NOT list `NetworkCharacterAI` or `NetworkPlayerAI`, so Kahlua cannot
        -- index the object `getNetworkCharacterAI()` hands back:
        --     attempted index: resetState of non-table: zombie.characters.NetworkPlayerAI
        -- once per return trip, three per login (RETURN_TRIES). The `pcall` swallowed it,
        -- which is why the seat return has been confirmed working twice with this line
        -- never having run once -- and why the stack trace shipped instead of being read.
        -- `getNetworkCharacterAI` occurs ZERO times in the whole of vanilla's Lua tree,
        -- which is the strongest statement available that it is not a Lua-facing call.
        -- **A pcall around a call is not an answer** -- the `transmitStats` rule, met
        -- again in a class this project had ALREADY established was out of reach: defect
        -- (O) deleted its own `NetworkCharacterAI` probe for exactly this reason, and
        -- `riderReport` prints "unreachable from Lua" as a hardcoded string.
        --
        -- WHAT IT DID, AND WHICH PART IS WORTH REPRODUCING. `resetState` stops the
        -- action queue, clears the animation variables, resets the action context, sets
        -- the default state and resets the NetworkState. Only the first has a failure
        -- mode here -- a timed action outliving a body that has just been moved across
        -- the county, which is (AQ)'s lesson in a different door -- and it is proven
        -- reachable (five vanilla Lua call sites). The rest is deliberately NOT copied:
        -- `clearVariables()` is the one vanilla immediately follows with a re-set of the
        -- `Weapon` variable (`:77-78`), so taking it without that half is copying a
        -- sequence in pieces -- the same mistake as `consumeMaterial`'s container order.
        --
        -- The MOUNT is deliberately not forced here. Once we are standing at the seat
        -- she is inside the stream radius, her snapshot names us driver, and the
        -- ordinary auto-mount above runs -- one path into the cab, not two.
        local p = getPlayer()
        local x, y = tonumber(args and args.x), tonumber(args and args.y)
        -- At FLOOR level, never at the seat's: the seat is on the cab floor and is not his
        -- until the auto-mount lands a second from now, so a body put there now would
        -- fall most of a level and take damage on the way back into his own cab. A server
        -- that sends the seat's z (an older build) is floored here as well.
        local z = tonumber(args and args.z) or 0
        if RR.SeatHold then z = RR.SeatHold.floorZ(z) end
        if p and x and y then
            pcall(function() p:setSitOnFurnitureObject(nil) end)
            pcall(function() p:StopAllActionQueue() end)
            p:setX(x); p:setY(y); p:setZ(z)
            pcall(function() p:setLastX(x); p:setLastY(y); p:setLastZ(z) end)
            print(string.format("[Railroader] returned to the cab of locomotive %s at"
                .. " (%.1f, %.1f) -- the seat was held while we were away.",
                tostring(args and args.id), x, y))
        end
    end
end

--------------------------------------------------------------------------
-- shieldWorld(): DEFECT (N), SECOND HALF -- THE ANIMALS THIS CLIENT DID NOT MAKE.
--
-- Found in game 2026-08-19, by the acceptance pass for the first half: swinging at the
-- HULL did nothing (correct -- she is no longer a target), and swinging at the TRUCKS
-- gave a hit sound and blood on the ground. The trucks were not what got hit.
-- `RR.TrainEntity.hitReport()` read `shootable=false` on the body and on both bogies at
-- that exact moment, and it was telling the truth -- about the three objects it knew.
--
-- What is standing there as well is the COLLIDER CHAIN, and in multiplayer the SERVER
-- builds it: RR_ServerCollision.buildChain makes ~16 `rr_collider` IsoAnimals per unit
-- (the server log says so in as many words -- `wall segments: 16 for unit ...`) and
-- shields every one of them. But a shield is not a networked property. `shootable` is a
-- plain field on IsoMovingObject and `PlayerCheats` is a per-object EnumSet; neither
-- crosses the wire. The client receives its own Java objects, built by
-- AnimalUpdatePacket, with `shootable` at its default TRUE and no cheats at all -- so on
-- this client the whole invisible chain inside the hull was a perfectly good melee
-- target, while the three visible things were not.
--
-- WHY IT DID NOT ALSO THROW THE SWINGER OUT, which is the part worth keeping: the crash
-- in `getNextAnimationTranslationLength` is reached only past
-- `actionContext != null && animationPlayer != null && advancedAnimator != null`
-- (IsoGameCharacter.java:14847). The collider's model is `static=true` and never
-- rendered, so a replicated segment has no animation player and the method returns null
-- early -- and `calcHitDir` handles null perfectly well. So this half was VISIBLE
-- (a sound and blood out of nowhere) rather than fatal, and the body and the trucks --
-- which do have animation players -- were the fatal ones. Do not read that as "the
-- colliders are harmless": it is one nil away from being the same crash.
--
-- WHY A SWEEP AND NOT A HOOK. B42 fires no Lua event when an animal appears --
-- `LuaEventManager` registers `OnAnimalTracks` and `OnClickedAnimalForContext` and
-- nothing else about animals, and `AnimalUpdatePacket` triggers none. So the world has
-- to be looked at. It is looked at on an interval and not per tick: this walks the
-- cell's animal list, which is the one thing here that is not O(our stuff).
--
-- The gate is `isShootable()` -- one read, and the write only happens for an object that
-- has never been shielded. On the co-op host, where client and server share the same
-- Java object, every one of them is already false and this costs a read apiece.
--------------------------------------------------------------------------
-- WHAT THE SWEEP ACTUALLY COSTS, measured off the engine source rather than guessed --
-- the first version of this ran flat out at 2 Hz on the strength of "walking the animal
-- list is cheap", and the list is not what that phrase suggests:
--
--   IsoCell.getAnimals()  (IsoCell.java:4552-4561)
--       allocates a NEW LinkedList every call and walks `objectList` -- which is a
--       HashSet of every IsoMovingObject in the loaded cell, i.e. all the zombies --
--       adding one node per animal found.
--
-- So one sweep is: an O(all moving objects) scan, one list plus one node per animal of
-- garbage, and then our own indexed loop, which on a LINKED list is O(i) per get and
-- therefore O(N^2) node hops overall. With ~19 rr_ animals of our own (1 body + 2 trucks
-- + 16 collider segments) plus wildlife, N is 20-40 and N^2/2 is a few hundred hops --
-- nothing beside what this file already does per tick. The scan and the garbage are the
-- honest costs, and neither is large; there is simply no reason to pay them twice a
-- second for ever.
--
-- There is no cheaper source. `getZombieList()` IS a live ArrayList (which is why
-- RR_Collider.ejectIntruders walks it freely), but animals have no equivalent:
-- `getObjectListForLua()` is `objectList.stream().toList()`, i.e. allocating as well, and
-- it hands back every zombie for us to type-test one by one.
--
-- Hence: BACK OFF. The set of unshielded objects only changes when the server (re)builds
-- a chain or a chunk cycle replaces the Java objects, so sweep briskly while sweeps keep
-- FINDING something, and rarely once one comes back clean -- and go brisk again the
-- moment the locomotive's object is rebound, which is exactly when its collider chain is
-- new too. Steady state is a tenth of the old cost; the exposure window is at worst one
-- SLOW interval of a phantom hit sound on an invisible segment, which is what this whole
-- half of the defect was.

-- TWO QUESTIONS, TWO ANSWERS (step 4a, 2026-09-21, audit item E7).
--
-- WHO GETS THE SHIELD: EVERYTHING WITH OUR PREFIX. The shield used to ask the same question
-- as the broom below -- "rr_loco, rr_truck or rr_collider" -- and a car's body is none of the
-- three. So a car's replica arrived with `shootable` true and no god mode and got a shield
-- only on the frames something posed it (never god mode at all): a car nobody draws -- a
-- standing cut, a train outside the render pass -- was a melee target on a model with no clips,
-- which is defect (N)'s crash class, not a cosmetic miss. Any animal type a later build adds
-- under our prefix is shielded before anybody has to remember to list it here.
--
-- WHAT THE STRAY SWEEP MAY DELETE: STILL ONLY ITS THREE TYPES. Its licence is "a replica of
-- something no record owns, standing where no locomotive is" -- and a car can stand a train's
-- length from her, or in a cut of its own (4d), so distance says nothing about a car yet.
local function isShieldType(ty)
    return type(ty) == "string" and ty:sub(1, 3) == "rr_"
end

local function isStrayType(ty)
    return ty == "rr_loco" or ty == "rr_truck" or ty == "rr_collider"
end

-- Named locals + pcall(f, arg): this runs on a timer over a list, and a closure per
-- animal per sweep is the allocation the v1.0.1 pass went round deleting.
local function readShootable(a) return a:isShootable() end
local function shieldShoot(a) a:setShootable(false) end
local function shieldGod(a) a:setExtraInfoFlag(CheatType.GOD_MODE, true) end
local function shieldInv(a) a:setIsInvincible(true) end

local function readXYOf(a) return a:getX(), a:getY() end
local function dropModel(a) a:setSceneCulled(true) end
local function dropWorld(a) a:removeFromWorld() end
local function dropSquare(a) a:removeFromSquare() end

-- Scratch, reused: this runs on a timer over a list, and the v1.0.1 rule is that a
-- sweep allocates nothing per animal.
local strayLocos, strayLive = {}, {}
local partRecs = {}          -- RR_Body.records scratch for the part-rebuild walk (4d)
local strayOwned      = {}   -- animals a live record holds: never strays, whatever the distance

--------------------------------------------------------------------------
-- shieldWorld(): ONE walk of the cell's animal list, doing three things that all need
-- exactly that walk and must not each pay for their own.
--
--   1. the combat shield (defect (N) part 2) -- unchanged.
--
--   2. THE STRAY SWEEP -- the invisible walls standing along a route she drove an hour
--      ago, which is the defect every player met on the second MP evening. See
--      RR_MPRules.strayVerdict for what a stray is and why deleting one is free here.
--      Measured on the admin's client: all sixteen collider segments 141-160 tiles
--      behind her, with counts that otherwise read healthy and rebinds = 0. The
--      instrument had been printing that number for two sessions and nothing acted on
--      it.
--
--   3. TRUCK LIVENESS -- the mirror image of (2). `Trucks.update` rebuilds a pair only
--      `if not rec.trucks`, which is a LUA TABLE: a chunk cycle takes the bogie ANIMAL
--      out of the world and the table survives untouched, so the guard never fires and
--      she runs one bogie short until a relog. Measured 5/5 across the evening's ghost
--      reports -- rebinds = 0 gives 2 bogies, rebinds = 1 gives 1, every time. Same
--      shape as `hitReport` reading our records instead of the world, and the same
--      answer: ask the WORLD. Dropping rec.trucks is all it takes, because the
--      existing guard owns the rebuilding -- there is no second spawn path to keep in
--      step with.
--
-- getAnimals() returns a FRESH LinkedList copied out of objectList (IsoCell:4552) and
-- removeFromWorld edits objectList (IsoAnimal:1234), so removing inside this loop
-- cannot skip an entry. Verified rather than assumed -- and it is also why this walk
-- must stay on a timer and never go per frame: the copy is an allocation.
-- MOVED UP AGAIN 2026-09-04, BY A TEST RATHER THAN BY A BUG REPORT. Its own comment
-- below already says why it lives away from its first user -- and it was still 111
-- lines BELOW one: `shieldWorld` reads it, wrote `if isServerProcess and
-- isServerProcess() then`, and that guard is what hid it. The name was a nil global
-- there, so the guard was silently FALSE and the stray sweep ran with a live limit in
-- the co-op host's own process -- where these animals are the ORIGINALS and the whole
-- licence to delete one rests on them being replicas the server will re-send.
--
-- Found by the suite's static scan for this rule, the day it was written for
-- RR_CabMenu's `slice` -- on its first run, in a different file. A guard around a
-- name that may be nil is not a fix; it is the bug with the symptom removed.
--------------------------------------------------------------------------
-- isServerProcess(): is the mod's SERVER half running inside this process? True on
-- a dedicated server and on the CO-OP HOST, who connects to his own server -- which
-- is why `isClient()` cannot answer it (RR_MPRules says the same thing for the
-- guard). Everything that writes a LOCAL smoothing value -- the interpolated body
-- pose, the seated bodies -- is skipped there, because the in-process server half
-- already writes the live 60Hz truth and two writers would fight.
--
-- Declared here rather than beside its first user: `tick()` needs it now (the
-- remote-rider pin below), and a Lua local referenced above its own definition
-- compiles to a nil GLOBAL -- the same rake `leakWatch` and the shield counters
-- are declared early for.
--------------------------------------------------------------------------
local serverProc
local function isServerProcess()
    if serverProc ~= nil then return serverProc end
    serverProc = false
    pcall(function() serverProc = isServer() == true end)
    return serverProc
end

--------------------------------------------------------------------------
local function shieldWorld()
    local list
    if not pcall(function() list = getCell() and getCell():getAnimals() end) then return end
    if not list then return end
    local n = 0
    pcall(function() n = list:size() end)

    -- Where the locomotives this client KNOWS ABOUT are. An empty list is the first
    -- guard inside strayVerdict, and is left to it rather than tested twice.
    local T = RR.TrainEntity
    local nLoco = 0
    -- ...AND WHAT THIS CLIENT IS CURRENTLY HOLDING. A DISTANCE IS NOT OWNERSHIP, and that
    -- confusion cost the owner a locomotive with no bogies (in-game 2026-08-24): the log
    -- ran "a bogie was gone from the world while the record still held it -- rebuilding
    -- the pair (#27)" alternating with "swept 2 stray invisible rr_ animal(s)", twice a
    -- second, because this sweep was deleting the very pair RR_Trucks had just built and
    -- the missing-bogie check was faithfully building it again. Two of our own subsystems,
    -- each correct on its own terms, in a closed loop.
    --
    -- This sweep's licence is "anything of our type that NO RECORD OWNS is garbage" -- the
    -- broom RR_Trucks has carried since Task 3.C -- and position was only ever a proxy for
    -- that. A truck standing in the wrong place is a POSE defect (see the `_posFallback`
    -- note in RR_Trucks.truckTargets, which is the other half of this fix); it is re-pinned
    -- every tick by Trucks.update, and deleting it repairs nothing while guaranteeing the
    -- loop. So ownership is now read directly and it wins over any distance.
    local owned = strayOwned
    for k in pairs(owned) do owned[k] = nil end
    for _, rec in ipairs((T and T.active) or {}) do
        if rec.animal then owned[rec.animal] = true end
        for _, t in ipairs(rec.trucks or {}) do
            if t.animal then owned[t.animal] = true end
        end
        for _, cp in pairs(rec.lcouplers or {}) do
            if cp.animal then owned[cp.animal] = true end
        end
        for _, s in ipairs(rec.segments or {}) do
            if s.animal then owned[s.animal] = true end
        end
        -- (4d: the same for a standing cut's car, just below the loop -- a cut is not in T.active)
        -- a car's trucks and couplers (2026-09-22): owned when a record's unit holds them, so
        -- the orphan branch below can tell a live part from one a rebuild left behind
        for _, u in ipairs(rec.units or {}) do
            local P = u.parts
            if P then
                for k = 1, 2 do
                    if P.trucks[k] and P.trucks[k].animal then owned[P.trucks[k].animal] = true end
                    if P.couplers[k] and P.couplers[k].animal then owned[P.couplers[k].animal] = true end
                end
                for _, dr in pairs(P.doors or {}) do if dr.animal then owned[dr.animal] = true end end
                for _, w in pairs(P.walls or {}) do if w.animal then owned[w.animal] = true end end
                if P.plate and P.plate.animal then owned[P.plate.animal] = true end
                if P.moniker and P.moniker.animal then owned[P.moniker.animal] = true end
            end
        end
        local pose = rec.renderPose or rec.lastPose or rec.pose
        if pose and pose.x and pose.y then
            nLoco = nLoco + 1
            local slot = strayLocos[nLoco]
            if slot then slot.x, slot.y = pose.x, pose.y
            else strayLocos[nLoco] = { x = pose.x, y = pose.y } end
        end
        -- ...AND WHERE HER BODY REALLY IS (MP run 4, finding #19 part 3, 2026-10-22). The record's
        -- pose is this client's own reckoning and can run ahead of the world: in run 4 it stood at
        -- (11792.5, 9524.4) while her body and the server's collider chain round it were at 11733,
        -- and the sweep deleted the live chain as litter ("swept 13 stray ... nearest locomotive").
        -- The server's chain hangs off the server's body, and the replica of that body is the one
        -- fact here the record's arithmetic cannot drift from -- so it counts as well.
        if rec.animal then
            local okA, bx, by = pcall(readXYOf, rec.animal)
            if okA and bx and by then
                nLoco = nLoco + 1
                local slot = strayLocos[nLoco]
                if slot then slot.x, slot.y = bx, by
                else strayLocos[nLoco] = { x = bx, y = by } end
            end
        end
        -- ...AND EVERY CAR OF HERS (step 4a, audit B6). The server still builds a collider chain
        -- round each car until 4b (decision 6 takes it away), and a train of eight is ~125 tiles:
        -- measured from her alone, the chains at the tail stood past GHOST_CHAIN_TILES and were
        -- swept as strays twice a second, re-sent by the server, swept again. A stray is what
        -- stands far from EVERY body of every train this client knows.
        if rec.units and #rec.units > 1 then
            for _, u in ipairs(rec.units) do
                local ux, uy
                local up = u.rigid
                if up and up.x and up.y then
                    ux, uy = up.x, up.y
                elseif pose and pose.x and pose.y then
                    -- not drawn yet (the first frames after a load): where its offset along her
                    -- heading puts it -- close enough for a 40-tile test, and the alternative is
                    -- sweeping its chain as litter before the first frame draws it
                    local off = tonumber(u.offset) or 0
                    ux, uy = pose.x - (pose.dirX or 0) * off, pose.y - (pose.dirY or 0) * off
                end
                if ux then
                    nLoco = nLoco + 1
                    local slot = strayLocos[nLoco]
                    if slot then slot.x, slot.y = ux, uy
                    else strayLocos[nLoco] = { x = ux, y = uy } end
                end
            end
        end
    end
    for i = nLoco + 1, #strayLocos do strayLocos[i] = nil end
    -- 4d: A STANDING CUT'S CARS AND PARTS ARE OWNED TOO (it lives in RR.Cuts.active, not T.active),
    -- and so are the parts waiting in the stash between a train letting a car go and the cut taking
    -- it (RR_Cuts.stashParts) -- or the orphan-part sweep below would eat a cut's trucks as litter.
    for _, c in ipairs((RR.Cuts and RR.Cuts.active) or {}) do
        for _, u in ipairs(c.units or {}) do
            if u.animal then owned[u.animal] = true end
            local P = u.parts
            if P then
                for k = 1, 2 do
                    if P.trucks[k] and P.trucks[k].animal then owned[P.trucks[k].animal] = true end
                    if P.couplers[k] and P.couplers[k].animal then owned[P.couplers[k].animal] = true end
                end
                for _, dr in pairs(P.doors or {}) do if dr.animal then owned[dr.animal] = true end end
                for _, w in pairs(P.walls or {}) do if w.animal then owned[w.animal] = true end end
                if P.plate and P.plate.animal then owned[P.plate.animal] = true end
                if P.moniker and P.moniker.animal then owned[P.moniker.animal] = true end
            end
        end
    end
    if RR.Cuts and RR.Cuts.stashedAnimals then RR.Cuts.stashedAnimals(owned) end
    local limit = (Client.STRAY_SWEEP ~= false) and (Client.GHOST_CHAIN_TILES or 0) or 0
    -- NEVER in the server process: there these animals are the ORIGINALS, and the whole
    -- licence to delete one rests on it being a replica the server will re-send.
    if isServerProcess() then limit = 0 end

    local fixed, strays = 0, 0
    for k in pairs(strayLive) do strayLive[k] = nil end
    for i = 0, n - 1 do
        local a
        pcall(function() a = list:get(i) end)
        if a then
            local ty
            pcall(function() ty = a:getAnimalType() end)
            if isShieldType(ty) then
                local okxy, ax, ay = pcall(readXYOf, a)
                if not strayOwned[a] and okxy and isStrayType(ty) and RR.MPRules and RR.MPRules.strayVerdict
                   and RR.MPRules.strayVerdict(ax, ay, strayLocos, limit) then
                    -- SAY WHERE, not just how many. The old line reported the verdict and
                    -- withheld the measurement, so a sweep eating a live pair twice a
                    -- second and a sweep clearing real litter printed the same sentence.
                    if strays == 0 then
                        local lx, ly = strayLocos[1] and strayLocos[1].x, strayLocos[1] and strayLocos[1].y
                        print(string.format("[Railroader] stray sweep: first is a %s at"
                              .. " (%.1f,%.1f); nearest locomotive of %d is at (%s,%s)",
                              tostring(ty), ax or 0, ay or 0, nLoco,
                              lx and string.format("%.1f", lx) or "?",
                              ly and string.format("%.1f", ly) or "?"))
                    end
                    -- MODEL FIRST, THEN THE OBJECT. An object taken out of the world is
                    -- never visited by sceneCullAnimals again, so nothing would ever
                    -- unregister its model and it would go on being drawn with nothing
                    -- behind it -- the ghost this sweep exists not to create.
                    pcall(dropModel, a)
                    pcall(dropWorld, a)
                    pcall(dropSquare, a)
                    strays = strays + 1
                elseif RR.Consist and RR.Consist.isPartType and RR.Consist.isPartType(ty) and not strayOwned[a]
                       and Client.PART_ORPHAN_SWEEP ~= false
                       and RR.Cars and RR.Cars.isOwnPart and RR.Cars.isOwnPart(a) then
                    -- A CAR'S TRUCK OR COUPLER THAT NO RECORD HOLDS (owner in game 2026-09-22: two
                    -- trucks and a coupler left flickering on the rails where the train had braked,
                    -- gone after a relog). One THIS client built (RR_Cars.isOwnPart) that no unit
                    -- holds any more is litter by definition, whatever the distance -- a part with no
                    -- mark is not ours to judge (4a E7). Taken out the way RR_Cars.despawn does it.
                    if RR.Cars and RR.Cars.despawnPart then pcall(RR.Cars.despawnPart, a)
                    else pcall(dropModel, a); pcall(dropWorld, a); pcall(dropSquare, a) end
                    carPartOrphans = carPartOrphans + 1
                    strays = strays + 1
                    local okxy2, ox, oy = pcall(readXYOf, a)
                    print(string.format("[Railroader] swept a %s no car holds at (%s) -- litter from"
                          .. " a rebuild (%d this session).", tostring(ty),
                          okxy2 and string.format("%.1f,%.1f", ox or 0, oy or 0) or "?", carPartOrphans))
                else
                    strayLive[a] = true
                    local ok, shootable = pcall(readShootable, a)
                    if ok and shootable ~= false then
                        pcall(shieldShoot, a)
                        pcall(shieldGod, a)
                        pcall(shieldInv, a)
                        fixed = fixed + 1
                    end
                end
            end
        end
    end

    -- (3) A record still holding a bogie the world no longer has. Only when the walk
    -- actually saw something: an empty list is a cell we could not read, not a world
    -- with no bogies in it.
    if n > 0 and RR.Trucks and RR.Trucks.onRemove then
        for _, rec in ipairs((T and T.active) or {}) do
            -- ...but only when this same walk could see her CARBODY. If it could not,
            -- the reading of the whole list is suspect -- a cell mid-rebuild, a record
            -- bound a frame ago -- and "the bogie is missing" is then a statement about
            -- our timing rather than about the world. Seeing the body and not the bogie
            -- is the only combination that means what it says. Without this the pair
            -- would be torn down and rebuilt on every flap, with a line of log each.
            local bodySeen = rec.animal and strayLive[rec.animal]
            local lost = false
            for _, t in ipairs(rec.trucks or {}) do
                if not (t.animal and strayLive[t.animal]) then lost = true end
            end
            -- her couplers are built and removed with the pair (RR_Trucks), so one gone is
            -- the same repair
            for _, cp in pairs(rec.lcouplers or {}) do
                if not (cp.animal and strayLive[cp.animal]) then lost = true end
            end
            if lost and bodySeen then
                pcall(function() RR.Trucks.onRemove(rec) end)   -- clears rec.trucks
                truckResets = truckResets + 1
                print(string.format("[Railroader] loco %s: a bogie was gone from the world"
                      .. " while the record still held it -- rebuilding the pair (#%d).",
                      tostring(rec.id), truckResets))
            end
        end
    end

    -- (4) THE SAME FOR A CAR'S TRUCKS AND COUPLERS (owner in game 2026-09-21: "not every car had
    -- its trucks"). They are this client's own entities like her bogies, a chunk cycle takes them
    -- out of the world and leaves `u.parts` standing, and RR_Cars builds parts only `if not
    -- u.parts` -- so a car whose ground had cycled stayed without trucks until the record was
    -- dropped. Same rule as (3): only when this walk could see the car's BODY.
    if n > 0 and RR.Cars and RR.Cars.removeParts then
        -- every record with bodies (4d: a standing cut's cars too) -- RR_Body.records, bound by RR_Cuts
        for _, rec in ipairs((RR.Body and RR.Body.records and RR.Body.records(partRecs)) or (T and T.active) or {}) do
            for _, u in ipairs(rec.units or {}) do
                local P = u.parts
                if P and u.animal and strayLive[u.animal] then
                    local lost, where, missA = false, nil, nil
                    local function miss(pr, name)
                        if not (pr and pr.animal and strayLive[pr.animal]) then
                            if not lost then where, missA = name, pr and pr.animal end
                            lost = true
                        end
                    end
                    for k = 1, 2 do
                        miss(P.trucks[k], "truck " .. k)
                        miss(P.couplers[k], "coupler " .. k)
                    end
                    -- 5-0 (2026-09-27, audit W3): a door is one of these parts too (sliding, and since
                    -- Task 3.F phase 2 a caboose's hinged one -- both are carDoors)
                    for side, d in pairs(P.doors or {}) do miss(d, "door " .. tostring(side)) end
                    -- a far inner wall (2026-10-03) too, while one stands (it exists only while a door is open)
                    for side, w in pairs(P.walls or {}) do miss(w, "inner wall " .. tostring(side)) end
                    -- the number plate (2026-10-03) is one of them too
                    if P.plate then miss(P.plate, "number plate") end
                    -- and the chalk moniker (2026-10-06), on a car that carries one
                    if P.moniker then miss(P.moniker, "moniker") end
                    -- NOT ON ONE MISS (owner in game 2026-09-22): one sweep that could not see a
                    -- coupler rebuilt the whole set during a braking, and the three parts it had
                    -- just "removed" went on being drawn on the rails, flickering, until a relog.
                    -- A part has to be missing PART_MISS_SWEEPS walks in a row before the set is
                    -- torn down -- a real chunk cycle is not a flicker of one walk.
                    if lost then u._partMiss = (u._partMiss or 0) + 1 else u._partMiss = nil end
                    if lost and u._partMiss >= (Client.PART_MISS_SWEEPS or 1) then
                        u._partMiss = nil
                        local at = ""
                        local t1 = P.trucks[1] and P.trucks[1].animal
                        if t1 then
                            local okxy3, tx, ty3 = pcall(readXYOf, t1)
                            if okxy3 and tx then at = string.format("; old truck 1 at %.1f,%.1f", tx, ty3 or 0) end
                        end
                        -- what the world says about the part it could not see (2026-11-05: who took it)
                        local facts = (RR.Cars.partFacts and RR.Cars.partFacts(missA)) or "?"
                        pcall(RR.Cars.removeParts, u)          -- clears u.parts
                        carPartResets = carPartResets + 1
                        print(string.format("[Railroader] car %s of loco %s: a truck or coupler was"
                              .. " gone from the world -- rebuilding its parts (#%d). [%s missing%s; %s]",
                              tostring(u.id), tostring(rec.id), carPartResets, tostring(where), at, facts))
                    end
                end
            end
        end
    end

    -- (5) THE LEDGER (finding #19, run 4): every part this client built that no record and no stash
    -- holds, despawned -- including the ones the walk above cannot see, because the engine took them
    -- out of the world (a chunk unload) with their models still registered and drawn
    if RR.Cars and RR.Cars.sweepLedger then pcall(RR.Cars.sweepLedger) end

    if strays > 0 then
        strayTotal = strayTotal + strays
        -- Said out loud and never behind RR.dbgLog: `[Railroader-dbg]` appears ZERO
        -- times in all five logs of the second evening, and this is the line that
        -- explains a wall a player has just walked into.
        print(string.format("[Railroader] swept %d stray invisible rr_ animal(s) standing"
              .. " more than %d tiles from any locomotive (%d this session).",
              strays, math.floor(limit), strayTotal))
    end
    -- A sweep that found work is evidence there is more arriving; a clean one is evidence
    -- the world has settled. Nothing else in this file knows when a collider segment
    -- streams in, so the sweep's own result is the only signal available.
    shieldEvery = (fixed > 0) and SHIELD_FAST or SHIELD_SLOW
    if fixed > 0 then
        shieldTotal = shieldTotal + fixed
        -- Said out loud, once per batch: these are objects the server made and this
        -- client received, so a number here is the measure of how much of the train is
        -- arriving unshielded -- which is exactly what nobody could see before.
        print(string.format("[Railroader] combat shield applied to %d replicated rr_ animal(s)"
              .. " (%d this session)", fixed, shieldTotal))
    end
end
Client.shieldSweeps = function() return shieldTotal end
Client.straySweeps  = function() return strayTotal, truckResets end


--------------------------------------------------------------------------
-- THE REMOTE RIDER PIN -- beta defect (O), found by the owner 2026-08-19:
-- "a player sitting in the cab STEPS HIS FEET as if walking, then teleports, and
-- again, in a loop, while riding along with the locomotive."
--
-- WHAT THE ENGINE IS DOING, and it is doing it correctly. A client does not place
-- another player where the wire says he is -- it WALKS him there.
-- `IsoPlayer.updateRemotePlayer` (IsoPlayer.java:6805) calls
-- `pfb2.moveToPoint(target, getNetworkSpeedMul())`, and `moveToPoint`
-- (PathFindBehavior2.java:1017-1046) advances the body by the ROOT MOTION of the
-- animation it is playing, with at most a 10% catch-up allowance. The walk starts
-- itself: `isPlayerMoving = ... distance > 0.2F` (:6814) is true whenever the
-- target is further than a fifth of a tile, which flags the body as moving, which
-- plays the walk clip, which gives `moveToPoint` the root motion to move him with.
-- Those are the feet. When the gap passes SEVEN TILES,
-- `PlayerPacket.processClient` (PlayerPacket.java:97-106) teleports him. That is
-- the jump. At track speed the seat runs away at ~20 tiles/s while the body follows
-- at walking pace, so the cycle repeats two or three times a second.
--
-- VANILLA HAS THREE SEPARATE EXEMPTIONS FOR A CAR AND ALL THREE MISS US, because
-- every one of them is spelled `getVehicle()` and ours is an IsoAnimal:
--   * a seated passenger does not send a PlayerPacket at all -- his position rides
--     inside the vehicle's own packet (NetworkPlayerAI.java:270);
--   * `updateRemotePlayer` opens with `if (isSeatedInVehicle())
--     updateRemotePlayerInVehicle()` (:6664), which hard-writes setForceX/Y/Z from
--     the vehicle -- no walking at all;
--   * the 7-tile teleport is guarded by `getVehicle() == null`.
-- So this is not a defect in the netcode we wrote. It is the price of carrying
-- people on something the engine does not consider a vehicle, and the fix is to do
-- for our seats what `updateRemotePlayerInVehicle` does for a car's.
--
-- WHY THE SERVER'S OWN PIN COULD NEVER HAVE FIXED IT. RR_ServerTrain.pinSeats
-- writes every seated body each sim tick -- but that write never reaches another
-- client's screen: `PlayerPacket.processServer` RELAYS the owner's packet to the
-- other connections, it does not broadcast the server's copy. Each observer
-- rebuilds the body from that relayed packet, locally, from scratch. So the pin has
-- to exist on the observer, which is here.
--
-- WHERE IT RUNS IN THE FRAME, and that is load-bearing. `renderInternal()` is called
-- BEFORE `OnRenderTick` (GameWindow.java:712-717), so a write made in our render
-- pass only reaches the screen on the NEXT frame -- with a full engine tick, and its
-- walk step or its teleport, in between. `OnTick` fires after `IsoWorld.update` and
-- before the draw (IngameState.java:1618), so a pin placed there is the last word
-- before the frame is drawn: the engine may walk him during the update, and it is
-- undone before anyone sees it. The pose used is `renderPose` -- the pose the BODY
-- was drawn at last frame -- and not the logic pose, so the rider and the
-- locomotive he sits on can never disagree by an interpolation step.
--
-- WHAT IT DOES NOT TOUCH: the FACING. A remote body's direction is the owner's own
-- (`prediction.direction` -> `networkAi.direction`), and on his machine
-- `Ride.pinRider` has already pointed it either along the rails or at his cursor
-- (free-look). Imposing the route heading here would delete his free-look for
-- everyone else. Vanilla's in-vehicle path writes position and nothing else either.
--
-- THE SECOND HALF -- silencing the feet -- IS OPTIONAL AND PROBED. Position alone
-- ends the teleports and glues the body to the seat, but `isPlayerMoving` is
-- computed from the distance to the NETWORK target, which still lags, so the legs
-- can keep shuffling on the spot. The cure is to move that target with the body
-- (`NetworkCharacterAI.targetX/Y/Z`) -- AND THAT CHANNEL IS CLOSED FOR GOOD, so the
-- animation half is not attempted at all (defect (AF), deleted 2026-08-26).
--
-- It shipped as a PROBE -- write the field, read it back, believe the read -- because
-- whether Kahlua writes a Java field was not something this project had had to know.
-- It is known now, and the answer was written down forty lines below this on 2026-08-22
-- while chasing defect (D): **Kahlua does not index Java FIELDS at all**, only methods,
-- and that note ends "DO NOT re-add a pass that pokes these fields". This probe was such
-- a pass, still running, still answering `false` -- it had never once returned true --
-- and paying for the answer with a Java stack trace in every player's console.txt, once
-- a session: twenty-two of them across the second beta evening.
--
-- Deleted rather than switched off (the WET_FAC rule). A beta evening is read out of
-- console.txt, and a trace we KNOW is meaningless is the most expensive noise there is --
-- it teaches the reader to skim past exactly the region where a real one would appear.
-- Nothing is lost: the position pin below never depended on it, and the residue the probe
-- bought a trace to confirm -- a seated remote body whose legs keep walking -- is
-- unchanged either way and is listed in the runbook as "not a bug".
--
-- Knob: RR.MPClient.PIN_REMOTE_RIDERS = false restores the engine's own reconstruction
-- (i.e. the defect, for an A/B). Instrument: RR.MPClient.riderReport().
--------------------------------------------------------------------------
Client.PIN_REMOTE_RIDERS = true

-- The engine's own teleport threshold for a remote player (PlayerPacket.java:97).
-- Used only as a YARDSTICK by the instrument: a pin that carries a body further than
-- this is a body the engine was about to teleport anyway, so counting them is how we
-- see whether the defect is still being generated behind the fix.
local RIDER_TELEPORT_TILES = 7.0

local riderPins, riderCarries, riderWorst = 0, 0, 0
local riderRows = {}          -- onlineId -> reused row (seat, drift, loco, tick, name)
local riderSeats = {}         -- scratch seat map, refilled per record per tick
-- Who was held up on a cab floor this tick and last tick (onlineId -> true). Two tables
-- swapped per tick, never rebuilt (v1.0.1): a body in the old set and not the new one has
-- just left a seat and is grounded once.
local riderHeld, riderHeldPrev = {}, {}

-- Every guarded engine call below is `pcall(f, args)` on a NAMED function: passing the
-- function by reference allocates nothing, and this pass runs per rider per tick (the
-- v1.0.1 per-frame-closure rule -- the closure was the cost, not the pcall).
local function readXY(pl) return pl:getX(), pl:getY() end
local function writeSeatForce(pl, x, y, z)
    -- setForceX/setForceY = setX + setNextX + setLastX + setScriptNextX
    -- (IsoMovingObject.java:458-486). Exactly what vanilla writes for a body being
    -- carried by a vehicle, and the reason it is the right call here: leaving lastX
    -- behind hands the engine's own movement resolution a phantom step to undo.
    pl:setForceX(x); pl:setForceY(y); pl:setZ(z)
end
local function writeSeatPlain(pl, x, y, z)
    pl:setX(x); pl:setY(y); pl:setZ(z)
end
local function readAnimalSize(a) return a:getAnimalSize() end
local function readUsername(pl) return pl:getUsername() end
local function readOnlineId(pl) return pl:getOnlineID() end

-- The animal size the seat offset is measured in. Cached on the unit: it is constant
-- per locomotive, and otherwise this is an engine call per rider per tick.
local function unitPinSize(u)
    if u._pinSize then return u._pinSize end
    local size = 0.7
    if u.animal then
        local ok, v = pcall(readAnimalSize, u.animal)
        if ok and type(v) == "number" then size = v end
    end
    u._pinSize = size
    return size
end

local function pinOneRider(rec, pose, id, seat, meId)
    local oid = tonumber(id)
    if not oid or oid == meId then return end
    local ok, pl = pcall(getPlayerByOnlineID, oid)
    if not (ok and pl) then return end

    -- Which unit carries this seat, and where that unit is standing. Today every seat
    -- is on the head and this resolves to it; written as the walk anyway, because the
    -- alternative is a second copy of the rule the day a car gets seats -- and it is
    -- the same shared function the server pins with (RR_ServerTrain.pinSeats).
    local units = rec.units
    local head = units and units[1]
    if not head then
        rec._pinStandIn = rec._pinStandIn or {}
        rec._pinStandIn.animal = rec.animal
        head = rec._pinStandIn
    end
    local su, localSeat = head, seat
    if units and RR.Consist.seatUnit then
        local u2, s2 = RR.Consist.seatUnit(units, seat)
        if u2 then su, localSeat = u2, s2 end
    end
    local upose = pose
    if su ~= head and pose.d then upose = splinePose(rec, pose.d - (su.offset or 0)) or pose end

    local sx, sy, sz = RR.Body.seatWorld(upose, unitPinSize(su), localSeat)
    if not sx then return end

    -- Measured BEFORE the write: how far the engine had carried him away from his own
    -- seat since the last pin. That number is the defect, in tiles.
    local okxy, cx, cy = pcall(readXY, pl)
    local drift = 0
    if okxy and cx then
        local dx, dy = cx - sx, cy - sy
        drift = math.sqrt(dx * dx + dy * dy)
    end
    if not pcall(writeSeatForce, pl, sx, sy, sz) then
        pcall(writeSeatPlain, pl, sx, sy, sz)
    end
    -- sz is the CAB FLOOR. A remote IsoPlayer runs super.update() -- and with it
    -- updateFalling -- on this client as well, so without the hold every other player
    -- would watch him fall out of the cab in a loop (RR_SeatHold's header). Remembered,
    -- so the tick he leaves the seat map he is put back on the ground once.
    if RR.SeatHold then
        RR.SeatHold.hold(pl, sz)
        -- The seated pose (spike C) is an anim VARIABLE, and nothing replicates one we set
        -- from Lua: each observer seats the bodies it pins itself (released below).
        if RR.SeatHold.cabPose then
            RR.SeatHold.cabPose(pl, localSeat)   -- seated on a chair, or standing lifted onto her floor
        elseif RR.SeatHold.seatAnim then
            RR.SeatHold.seatAnim(pl, not RR.SeatHold.onChair or RR.SeatHold.onChair(localSeat))
        end
    end
    riderHeld[oid] = true
    -- No network-target write here: the field is unreachable from Lua and the probe that
    -- proved it once a session, in every player's log, was deleted (defect (AF)).

    riderPins = riderPins + 1
    if drift > RIDER_TELEPORT_TILES then riderCarries = riderCarries + 1 end
    if drift > riderWorst then riderWorst = drift end
    local row = riderRows[oid]
    if not row then row = {}; riderRows[oid] = row end
    row.seat, row.drift, row.loco, row.tick = seat, drift, rec.id, clientTicks
    if not row.name then
        local okn, nm = pcall(readUsername, pl)
        row.name = (okn and nm) or ("#" .. tostring(oid))
    end
end

-- Client.holdRemoteDecks(): 5c-1 -- another player standing on a car's deck (RR_CarInterior.onDeck,
-- the server's rule) is held at deck height between his packets: his copy here runs updateFalling
-- like anybody's and would drop the 0.46 of a level every frame in front of us. Position is his
-- packets'; only the height and the fall state are ours to hold. Not in the co-op host's process,
-- where the server half holds the same objects.
Client.HOLD_REMOTE_DECKS = true
Client.REMOTE_DECK_BY_PLAN = true
Client.remoteDeckHolds = 0
-- Task 3.F phase 9-0: WHO IS IN A CAR, FROM THIS CLIENT'S SIDE. The server walls and roofs a car somebody
-- stands in (RR_ServerSightWall's peopleOn, by its deck latch) -- but this client planned walls only for
-- the LOCAL player, so a caboose ANOTHER player sat in had no plan here: no light borrow (the dark
-- car-shaped blot, RR_SightWallClient LIGHT_FIX) and no push-out off its enclosed tiles. So every car a
-- remote player is recognised on (the hold below) is stamped with the real time it was seen, by the
-- server's own rule: on an end-door car only IN ITS CABIN OR A DOORWAY (|u| within the end wall's outer
-- face), on any other car anywhere on its deck. A stamp older than REMOTE_CABIN_MS (real milliseconds,
-- never ticks -- (BH)) no longer counts. RR_SightWallClient's peopleOn asks remoteInCabin.
Client.REMOTE_CABIN_MS = 1500
Client.remoteCabins = {}
-- Task 3.H W7-0 (LOCO_WALK_DESIGN §11): HER cab doors from the frame fields `ld` / `ldh` onto her own
-- unit (RR_LocoDoors.unit -- the head, or a stand-in on a bare record): the health first (a gone door is
-- open for good), then where each is going. Absent = both whole and shut, so a packet that says nothing
-- shuts nothing that is not already shut. A unit table met for the first time takes them where they are,
-- with no slide -- readWire's rule for a car.
Client.locoDoorApplied = 0
function Client.applyLocoDoors(e, ld, ldh)
    local LD, D = RR.LocoDoors, RR.CarDoor
    if not (LD and LD.unit and D and D.applyBits and D.applyHealthWire) then return false end
    local u = LD.unit(e)
    if not u then return false end
    local first = u.doors == nil
    D.applyHealthWire(u, ldh)
    D.applyBits(u, ld, first)
    Client.locoDoorApplied = Client.locoDoorApplied + 1
    return true
end

-- Task 3.H W7: ANOTHER PLAYER WALKING ON HER. On the move the server names him in `dk` ({ o, a = her id, u,
-- w, l = 1 }) and he is pinned on the pose THIS client drew her at, at the zone's height (defect (O)'s
-- remedy, no facing written). At a stand his packets are a packet old and right, but his z is a byte: he is
-- held at the height of the zone he stands in, by the plane (holdRemoteLocoWalkers).
Client.locoWalkerPins, Client.locoWalkerHolds = 0, 0
local function locoPoseOf(rec) return rec.renderPose or rec.lastPose end
local function locoSize(rec)
    local v = 0.7
    if rec and rec.animal then pcall(function() v = rec.animal:getAnimalSize() end) end
    return v
end
function Client.pinLocoWalker(rec, pl, d)
    local LW = RR.LocoWalk
    local pose = locoPoseOf(rec)
    if not (LW and pose) then return false end
    local g = LW.geom(locoSize(rec))
    local u, w = tonumber(d.u) or 0, tonumber(d.w) or 0
    local x, y = LW.toWorld(pose, u, w)
    local z = (pose.z or 0) + LW.standZ(g, u, w)
    if not pcall(writeSeatForce, pl, x, y, z) then pcall(writeSeatPlain, pl, x, y, z) end
    if RR.SeatHold then RR.SeatHold.hold(pl, z) end
    Client.locoWalkerPins = Client.locoWalkerPins + 1
    return true
end
Client.HOLD_REMOTE_LOCO = true
function Client.holdRemoteLocoWalkers()
    local LW = RR.LocoWalk
    if not (Client.HOLD_REMOTE_LOCO and LW) or isServerProcess() then return end
    local list
    pcall(function() list = getOnlinePlayers() end)
    if not list then return end
    local me = getPlayer()
    local T = RR.TrainEntity
    for k = 0, list:size() - 1 do
        local pl = list:get(k)
        if pl and pl ~= me then
            local x, y, z
            pcall(function() x, y, z = pl:getX(), pl:getY(), pl:getZ() end)
            local oid
            pcall(function() oid = pl:getOnlineID() end)
            if x and z then
                for _, rec in ipairs((T and T.active) or {}) do
                    local pose = locoPoseOf(rec)
                    local seated = oid ~= nil and (rec.driver == oid or (rec.passengers and rec.passengers[oid] ~= nil))
                    local v = math.abs(tonumber(rec._sV or (rec.drive and rec.drive.v)) or 0)
                    if pose and rec.animal and not seated and v <= 0.05
                       and math.floor(z + 0.01) == math.floor((pose.z or 0) + 0.01) then
                        local lu, lw = LW.toLocal(pose, x, y)
                        if math.abs(lu) < 12 and math.abs(lw) < 5 then
                            local g = LW.geom(locoSize(rec))
                            if LW.zoneOf(g, lu, lw, false, false) then
                                local dz = (pose.z or 0) + LW.standZ(g, lu, lw)
                                pcall(function() pl:setZ(dz) end)
                                if RR.SeatHold then RR.SeatHold.hold(pl, dz) end
                                Client.locoWalkerHolds = Client.locoWalkerHolds + 1
                                break
                            end
                        end
                    end
                end
            end
        end
    end
end

function Client.remoteInCabin(id)
    local t = id ~= nil and Client.remoteCabins[id] or nil
    return t ~= nil and (getTimestampMs() - t) <= Client.REMOTE_CABIN_MS
end
function Client.holdRemoteDecks()
    if not Client.HOLD_REMOTE_DECKS or isServerProcess() or not (RR.CarInterior and RR.CarDoor and RR.Body) then return end
    local list
    pcall(function() list = getOnlinePlayers() end)
    if not list then return end
    local me = getPlayer()
    for k = 0, list:size() - 1 do
        local pl = list:get(k)
        if pl and pl ~= me then
            local x, y, z
            pcall(function() x, y, z = pl:getX(), pl:getY(), pl:getZ() end)
            local fz = z and (z - math.floor(z)) or 0
            -- near ground height only a caboose can hold him (its stairs ramp to the rail: Task 3.F
            -- phase 3), so a low man is matched against those alone
            local low = fz <= 0.15
            -- RUN 4 (owner, 2026-10-21): another player inside a car was drawn on the GROUND. His z reaches
            -- this client as a BYTE (Prediction.z, the integer level -- the same fact the server's deck
            -- claim was built on in phase 9-0), so `fz` is always 0 here and onDeck's height test never
            -- matched: the hold below never ran on a real server. By PLAN instead (onDeckPlan, the
            -- server's own re-measure): over a car's deck/zones on the car's level. A body on the ground
            -- cannot be there -- his own client's hull clamp keeps him out of the hull. Knob
            -- REMOTE_DECK_BY_PLAN = false restores the height rule.
            if Client.REMOTE_DECK_BY_PLAN then low = false end
            if z and fz < 0.85 then
                for _, r in ipairs(RR.Body.records({})) do
                    local done = false
                    for i, u in ipairs(r.units or {}) do
                        local g = RR.CarInterior.geom(u.kind)
                        local endKind = g and RR.CarInterior.isEnd and RR.CarInterior.isEnd(g)
                        if g and (endKind or not low) and RR.Cars and RR.Cars.isCar and RR.Cars.isCar(r, i) then
                            local pose = RR.CarDoor.drawnPose(RR.Body.trainPose(r, i), u.f == true)
                            local lu, lw = nil, nil
                            if pose then
                                if Client.REMOTE_DECK_BY_PLAN and RR.CarInterior.onDeckPlan then
                                    if math.floor(z + 0.01) == math.floor((tonumber(pose.z) or 0) + 0.01) then
                                        lu, lw = RR.CarInterior.onDeckPlan(g, pose, x, y)
                                    end
                                else
                                    lu, lw = RR.CarInterior.onDeck(g, pose, x, y, z)
                                end
                            end
                            if lu then
                                if u.id ~= nil and (not endKind or math.abs(lu) <= (g.wallOut or g.halfLen or 0)) then
                                    Client.remoteCabins[u.id] = getTimestampMs()
                                end
                                local dz = RR.CarInterior.standZ(g, pose, lu, lw)
                                pcall(function() pl:setZ(dz) end)
                                if RR.SeatHold then RR.SeatHold.hold(pl, dz) end
                                Client.remoteDeckHolds = Client.remoteDeckHolds + 1
                                done = true
                                break
                            end
                        end
                    end
                    if done then break end
                end
            end
        end
    end
end

-- 5c-2: ANOTHER PLAYER RIDING A MOVING CAR'S DECK -- the defect (O) remedy for a deck: his packets
-- arrive late and his own client draws the car from its own clock, so at speed the position they
-- carry is tiles off the car WE draw, and our copy of him would be walked and teleported after it.
-- The server names who rides where (`dk`: online id, car id, his point in the car's frame), and he is
-- pinned there on the pose this client drew the car at, at deck height, like a seated rider.
Client.PIN_DECK_RIDERS = true
Client.deckRiderPins = 0
Client._deckPose = {}
function Client.pinDeckRiders(rec, meId)
    local deckPose = Client._deckPose
    local list = rec.deckRiders
    if not list then return end
    for _, d in ipairs(list) do
        local oid = tonumber(d.o)
        if oid and oid ~= meId then
            local ok, pl = pcall(getPlayerByOnlineID, oid)
            if ok and pl and d.l then
                Client.pinLocoWalker(rec, pl, d)                -- Task 3.H W7d: a man walking on HER
            elseif ok and pl and RR.CarInterior and RR.CarDoor then
                for ui, u in ipairs(rec.units or {}) do
                    if u.id == d.a then
                        local g = RR.CarInterior.geom(u.kind)
                        local pose = g and RR.CarDoor.drawnPose(u.pose or RR.Body.trainPose(rec, ui), u.f == true)
                        if pose then
                            deckPose.x, deckPose.y, deckPose.z = pose.x, pose.y, pose.z or 0
                            deckPose.dirX, deckPose.dirY = pose.dirX, pose.dirY
                            local x, y = RR.CarInterior.toWorld(deckPose, tonumber(d.u) or 0, tonumber(d.w) or 0)
                            -- at his point's height: a caboose's stair is a ramp (Task 3.F phase 3)
                            local z = RR.CarInterior.standZ(g, deckPose, tonumber(d.u) or 0, tonumber(d.w) or 0)
                            if not pcall(writeSeatForce, pl, x, y, z) then pcall(writeSeatPlain, pl, x, y, z) end
                            if RR.SeatHold then RR.SeatHold.hold(pl, z) end
                            Client.deckRiderPins = Client.deckRiderPins + 1
                        end
                        break
                    end
                end
            end
        end
    end
end

local function pinRemoteRiders()
    if not Client.PIN_REMOTE_RIDERS then return end
    -- The co-op host runs the server half in-process and pinSeats writes these very
    -- objects on the sim tick, before the draw. Same authority split as applyPoseLocal.
    if isServerProcess() then return end
    local T = RR.TrainEntity
    if not (T and RR.Body and RR.Body.seatWorld and RR.Consist and RR.Consist.seatMap) then return end
    if getPlayerByOnlineID == nil then return end
    local meId
    local me = getPlayer()
    if me then
        local okm, v = pcall(readOnlineId, me)
        if okm then meId = tonumber(v) end
    end
    riderHeldPrev, riderHeld = riderHeld, riderHeldPrev
    for k in pairs(riderHeld) do riderHeld[k] = nil end
    for _, rec in ipairs(T.active) do
        -- renderPose is the pose the body was DRAWN at; lastPose stands in only until
        -- the first frame has been rendered.
        local pose = rec.renderPose or rec.lastPose
        -- tableNonEmpty, NOT `next(...)`: Kahlua has no `next` and the call is a nil
        -- call that throws every tick (found in console.txt, 2026-08-19 -- the error
        -- storm at connect). The helper is thirty lines up this same file, written
        -- for this exact rake, and the suite's tripwire missed it because its file
        -- list did not name RR_MPClient.
        if pose and (rec.driver ~= nil or tableNonEmpty(rec.passengers)) then
            local seated = RR.Consist.seatMap(rec.driver, rec.passengers, riderSeats)
            for id, seat in pairs(seated) do pinOneRider(rec, pose, id, seat, meId) end
        end
        if Client.PIN_DECK_RIDERS and rec.deckRiders then Client.pinDeckRiders(rec, meId) end
    end
    -- Let go of the cab floor: whoever we held last tick and did not hold this one steps
    -- down onto the ground here, rather than dropping most of a level in front of us.
    if RR.SeatHold then
        for oid in pairs(riderHeldPrev) do
            if not riderHeld[oid] then
                local okp, pl = pcall(getPlayerByOnlineID, oid)
                if okp and pl then
                    RR.SeatHold.ground(pl)
                    if RR.SeatHold.seatAnim then RR.SeatHold.seatAnim(pl, false) end
                end
            end
        end
    end
end

--------------------------------------------------------------------------
-- THE ALPHA PIN HAS TO RUN BEFORE THE RENDER, NOT AFTER IT -- beta defect (P),
-- owner 2026-08-19: "in multiplayer the locomotive flickers, the transparency
-- changes, whenever I turn away from her; while she is inside the vision cone she
-- is solid, and singleplayer has none of it."
--
-- Every clause of that report is the diagnosis. TRANSPARENCY says the term is
-- alpha and not the scene cull (which takes the model away whole, and pops).
-- TURN AWAY names the writer: `IsoGameCharacter.updateSeenVisibility`
-- (:9223-9233) and `IsoPlayer.updateLOS` (:5762) both set targetAlpha = 0 for a
-- character the local player cannot see, and neither ever writes it back -- which
-- is why the pin exists at all. And SINGLEPLAYER HAS NONE OF IT is the whole
-- finding, because the pin is the same call in both: what differs is WHEN.
--
--   RR_TrainEntity pins from OnTick / OnTickEvenPaused -- inside logic(), i.e.
--   BEFORE renderInternal() -- so in singleplayer our 1.0 is the last value
--   written in the frame and the draw cannot see anything else.
--
--   On a connected client RR_TrainEntity.onTick is dead (RR_MP), and the only pin
--   was the one in our own render pass -- and `onRender` is `OnRenderTick`, which
--   GameWindow fires AFTER renderInternal() (GameWindow.java:712-717). So the
--   order was: engine zeroes the target -> `updateAlpha` steps alpha down toward
--   it (IsoObject.java:4110-4126, 0.28 * GameTime multiplier * 0.25 per character
--   update) -> THE FRAME IS DRAWN AT THAT VALUE -> we set it back to 1.0 half a
--   millisecond too late. Every engine step between two of our writes reaches the
--   screen; how many land per frame varies with the framerate and with the update
--   scheduler, so the dip varies with them -- which is what flicker is.
--
-- This is defect (O)'s rake, one system over: "a write made in our render pass
-- only reaches the screen on the NEXT frame -- with a full engine tick, and its
-- walk step or its teleport, in between." There it was the seated body; here it
-- is the hull's opacity.
--
-- So the pin now runs from OnTick as well, where singleplayer's does: after
-- `IsoWorld.update` (the frame's last engine write) and before the render. The
-- render-pass pin is KEPT -- it costs four array writes and it covers the frame
-- after a rebind, where the object pinned on the tick is not the object being
-- drawn -- but it is no longer the only one.
--
-- ALL FOUR PLAYER INDICES, like RR_TrainEntity: `setAlphaAndTarget(a)` with one
-- argument resolves to `IsoPlayer.getPlayerIndex()` (IsoObject.java:1771-1774),
-- i.e. ONE player, while the cull and the draw walk 0..numPlayers-1. The backing
-- arrays are `new float[4]` at construction, so 0..3 is always in range.
--
-- MEASURED, NOT ASSUMED: the alpha is READ before it is written, so `report()` can
-- say whether anything is still getting a step in after us. A climbing `alphaDips`
-- means there is a second writer left, and `RR.TrainEntity.visReport()` is then the
-- instrument for which term it is.
--
-- Named locals + pcall(f, arg) throughout: this runs per tick over every unit of
-- every record, and a closure per animal per tick is the v1.0.1 rule.
--------------------------------------------------------------------------
local function pinFull(a)
    a:setAlphaAndTarget(0, 1.0)
    a:setAlphaAndTarget(1, 1.0)
    a:setAlphaAndTarget(2, 1.0)
    a:setAlphaAndTarget(3, 1.0)
end

local function readAlpha(a) return a:getAlpha(0) end

local function pinTo(a, v)
    a:setAlphaAndTarget(0, v)
    a:setAlphaAndTarget(1, v)
    a:setAlphaAndTarget(2, v)
    a:setAlphaAndTarget(3, v)
end

-- pinUnit(a, want): `want` is the alpha this client MEANS the body to have -- 1, or the
-- cut-away's (RR_CutawayClient: her rec._cutAlpha, a car's RR_Cars.bodyAlpha). A dip is a
-- reading BELOW what we wrote last, not below 1, or our own cut-away would count as a second
-- writer on every tick it is open.
local function pinUnit(a, want)
    if not a then return end
    want = want or 1.0
    local ok, al = pcall(readAlpha, a)
    if ok and type(al) == "number" and al < want - 0.001 then
        Client.alphaDips = Client.alphaDips + 1
        if al < Client.alphaWorst then Client.alphaWorst = al end
    end
    if want >= 1.0 then pcall(pinFull, a) else pcall(pinTo, a, want) end
end

-- unitWant(rec, u): the alpha a unit's BODY is meant to have this tick
local function unitWant(rec, u)
    if u.animal == rec.animal then return rec._cutAlpha or 1.0 end
    if RR.Cars and RR.Cars.bodyAlpha then return RR.Cars.bodyAlpha(u) end
    return 1.0
end

--------------------------------------------------------------------------
-- WHY THERE IS NO "TELL THE ENGINE WHERE SHE IS" PASS HERE, and it is a fact about
-- Kahlua rather than a decision -- MP beta defect (D), 2026-08-22, third and last
-- attempt of the evening.
--
-- The diagnosis is settled and stands: the engine carries a replicated animal back to
-- the last position its own replication knows, every frame, and draws her there
-- (`worst drift between writes` and the square lag print the SAME number -- 204.1, then
-- 238.8). Vanilla's own answer for a carried body is
-- `IsoPlayer.updateRemotePlayerInVehicle` (:6664-6676): write `realx/realy/realz`, write
-- `networkAi.targetX/Y/Z`, then `setForceX/Y`.
--
-- WE CAN ONLY DO THE THIRD, AND THE GAME SAID SO OUT LOUD:
--
--     Lua((MOD:Railroader)).readBodyTargetX> Exception thrown
--     java.lang.RuntimeException: attempted index: targetX of non-table:
--         zombie.characters.NetworkPlayerAI@5a684426  at KahluaThread.tableget:1430
--
-- **THE CLASS IS OUT OF REACH, AND THEREFORE SO IS EVERYTHING ON IT.**
-- `LuaManager.Exposer.exposeAll()` lists `IsoGameCharacter` and `IsoPlayer` and does NOT
-- list `NetworkCharacterAI` or `NetworkPlayerAI`, so Kahlua never builds a table for that
-- object: `attempted index: <anything> of non-table` is the answer to a FIELD and to a
-- METHOD alike. `getNetworkCharacterAI` occurs zero times in the whole of vanilla's Lua
-- tree, which is the strongest statement available that it is not a Lua-facing call.
--
-- THIS NOTE USED TO SAY "Kahlua does not index Java FIELDS at all -- only methods", and
-- that was a true observation about `targetX` generalised in the wrong direction -- which
-- cost defect (BE) on 2026-09-06. Four hundred lines up, the seat-return handler was
-- calling `getNetworkCharacterAI():resetState()` on every login: a METHOD, so it read as
-- safe under the old wording, and it threw the identical `non-table` exception three times
-- per session for a fortnight behind a `pcall`. The rule is the CLASS, not the member.
--
-- (`realx/realy/realz` on IsoGameCharacter:692 are fields with no setter, so those stay
-- unreachable for their own separate reason.) The two channels vanilla uses are not
-- reachable from a mod at all, and the attempt to use them cost one line in a player's
-- log per session.
--
-- IT ALSO RETIRES A QUIET ASSUMPTION IN THIS FILE: the rider pin of defect (O) writes the
-- same field through the same route, and its probe has therefore been answering `false`
-- since the day it shipped -- which is why seated bodies "keep the walk animation", the
-- cosmetic residue that note describes. That was always the field being unreachable, not
-- a Kahlua that "might not" write it.
--
-- DO NOT re-add a pass that pokes these fields. The next attempt has to be a mechanism
-- that uses METHODS only -- and the shape that fits is taking this client's copy of a
-- far-away body OUT of the world (cull the model, then removeFromWorld, in that order --
-- the truck-removal rule) and letting the next AnimalUpdatePacket rebuild it when she is
-- worth drawing again. See docs/MP_BETA_2026-08-17.md (D).
--------------------------------------------------------------------------

--------------------------------------------------------------------------
-- repinBodies(): write the pose we already computed ONCE MORE, from the tick, before
-- the render -- MP beta defect (D), and the answer came out of the owner asking why the
-- proposed cure had to be so violent (2026-08-22).
--
-- THE FRAME, IN ORDER, IS THE WHOLE BUG:
--
--   IsoWorld.update        the engine drags a replicated animal back to the last
--                          position its own replication knows -- the ghost
--   OnTick        (ours)   the alpha pin; NOTHING wrote the position here
--   renderInternal         sceneCullAnimals finds her AT THE GHOST, where she is
--                          genuinely on screen -> keeps her model -> DRAWS HER THERE
--   OnRenderTick  (ours)   we write the true pose -- after the draw
--
-- `Events.OnRenderTick` fires AFTER `renderInternal()` (GameWindow.java:712-717), which
-- this file already knew: defect (P) moved the ALPHA pin into the tick for exactly that
-- reason and left the position where it was. So every frame the engine drew her where it
-- had put her, and every frame we corrected a body that had already been drawn. The
-- bogies never ghost because nothing drags them: they stay where we left them, fall off
-- screen, and the cull takes their models honestly.
--
-- So the position gets what the opacity got. With the true pose written before the
-- render, `sceneCullAnimals` measures her where she really is -- 200 tiles off screen --
-- and removes the model ITSELF. Nothing of ours fights the engine, nothing is deleted,
-- and the two attempts this replaces (culling her ourselves, poking the fields vanilla
-- writes) are both gone from the file.
--
-- IT RE-WRITES, IT DOES NOT RE-COMPUTE. The pose pass advances the interpolation clock
-- and the rollback bridge; running it twice a frame would double-advance both, which is
-- defects (K) and (S) rebuilt by hand. This writes `_pinX/_pinY/_pinZ` -- what the render
-- pass last computed -- through the same `writeBody`, and touches no clock.
--
-- The trucks are deliberately not re-POSED: they are on no wire, nothing moves them,
-- and a position write per bogie per tick would buy nothing. If that ever stops being
-- true the symptom is a bogie ghosting, which is the one thing this defect has never
-- done. Their SQUARE is another matter and is repaired below -- see pinSquare: a chunk
-- cycle destroys the square they were born on and nothing puts it back, which is the
-- "some players could not see a bogie" half of the 2026-08-23 report.
--------------------------------------------------------------------------
--------------------------------------------------------------------------
-- THE CARBODY GOES INVISIBLE AND STAYS INVISIBLE -- and the field it turns on is one
-- our own instrument has been printing since the first MP build (owner and every
-- player, second MP evening 2026-08-23; the run's headline defect).
--
-- VERIFIED IN THE LIVE 42.20.2 JAR, not in the June decompile, because it is
-- load-bearing. IsoWorld.sceneCullAnimals, offsets 89/92:
--
--     89: getfield   IsoAnimal.current : IsoGridSquare
--     92: ifnonnull  ...
--
-- The entire per-player visibility test is skipped when `current` is null. `withModel`
-- then stays false, the animal lands in animalWithoutModel and gets setSceneCulled(true)
-- -> ModelManager.Remove. Not a fade: THERE IS NO MODEL. Every frame, for as long as
-- the field is empty. And `getCurrentSquare()` is one instruction in the same jar --
-- `getfield IsoMovingObject.current` -- so the ghost report's own `square NONE` line
-- IS this defect, printed for three sessions and read as a note about a grid square.
--
-- WHY ONLY MULTIPLAYER, AND WHY THE BOGIES SURVIVE THE BODY:
--
--   bogie, client      addAnimal(cell, x, y, z)   -> `current` set at birth
--   carbody, solo      addAnimal + the movement path (DoCollide calls
--                      setCurrentSquareFromPosition) -> the engine maintains it
--   carbody, client    built by AnimalUpdatePacket, then moved by OUR setForceX --
--                      and setForceX does not touch `current`. NOBODY maintains it.
--
-- Which is the report, clause for clause: it happens to some players and not others
-- (the field is per client), a relog cures it (the animal is created afresh), and
-- singleplayer has never once shown it.
--
-- THIS IS NOT THE ACCEPTED LIMITATION OF 2026-08-13. That one is the 100-pixel screen
-- border against an origin point 9 tiles from the far end of the hull, it needs the
-- mesh split to fix, and it only bites on foot, zoomed in, off one end. This is an
-- empty field and it costs one call.
--
-- AND IT OVERTURNS A RECORDED "REJECTED", WHICH IS WORTH SAYING OUT LOUD. CLAUDE.md
-- refuses `setCurrentSquareFromPosition` -- but about the RIDER, and its reason is
-- "too large a blast radius for a heater". Three things separate this:
--   * the object is one of our own rr_ animals, not a player;
--   * the alternative is an invisible locomotive, not a cold cab;
--   * the call was READ before being trusted (jar again): a getGridSquare lookup and
--     `setCurrent(square)`, nothing else. It does NOT call setMovingSquare, which is
--     exactly the objection that note raises -- and for us skipping it is the point,
--     since we do not want vanilla's collision resolution on a locomotive (on a
--     dedicated server RR_ServerCollision is the wall). Vanilla itself calls this
--     method the same bare way from DoCollide.
-- The rider's rejection stands untouched; this is for rr_ animals only.
--
-- CHEAP BY CONSTRUCTION: the lookup runs only when the field is EMPTY (the defect) or
-- when the animal has crossed into a different tile, so a parked locomotive costs one
-- integer compare a tick and a moving one costs a hash lookup every metre or so --
-- which is less than vanilla does for every moving object every frame.
--------------------------------------------------------------------------
local function readSquareXY(a)
    local sq = a:getCurrentSquare()
    if not sq then return nil end
    return sq:getX(), sq:getY()
end
local function writeSquare(a, x, y, z) a:setCurrentSquareFromPosition(x, y, z) end
local function readXYZ(a) return a:getX(), a:getY(), a:getZ() end

local squareFixes, squareUnloaded = 0, 0
Client.PIN_SQUARE = true

local function pinSquare(a, x, y, z)
    if not (a and x and y) or Client.PIN_SQUARE == false then return end
    local ok, sx, sy = pcall(readSquareXY, a)
    -- `ok and sx` false means the field is empty -- which IS the defect -- so the
    -- repair runs. A square on a different tile is the stale case (the model would be
    -- drawn where the square is, not where she is); same repair.
    if ok and sx and sx == math.floor(x) and sy == math.floor(y) then return end
    if not pcall(writeSquare, a, x, y, math.floor((z or 0) + 0.0001)) then return end
    -- COUNT WHAT HAPPENED, NOT WHAT WAS ATTEMPTED. setCurrentSquareFromPosition writes
    -- whatever getGridSquare returned, and out past the streamed window that is nil --
    -- so a locomotive nobody is near would tick this counter up sixty times a second
    -- while repairing nothing, and the number a person reads in game would mean the
    -- opposite of what it says.
    --
    -- The split IS the diagnosis, in one line, for the man standing next to an
    -- invisible locomotive: repairs climbing with nothing skipped means the field was
    -- being emptied and is now being filled -- this defect, cured. Skipped climbing
    -- instead means her chunk is not loaded on this client at all, which is a
    -- streaming question and not this one.
    local ok2, sx2 = pcall(readSquareXY, a)
    if ok2 and sx2 then squareFixes = squareFixes + 1
    else squareUnloaded = squareUnloaded + 1 end
end
Client.squareFixes = function() return squareFixes, squareUnloaded end

local function repinBodies()
    local T = RR.TrainEntity
    if not T then return end
    -- 4d: a standing cut's bodies back where they were last DRAWN, as a train's cars are below
    if not isServerProcess() then
        for _, c in ipairs((RR.Cuts and RR.Cuts.active) or {}) do
            if c.remote then
                for _, u in ipairs(c.units or {}) do
                    local dp, ua = u._drawPose, u.animal
                    if dp and ua then
                        Client.writeBody(ua, dp.x, dp.y, dp.z or 0)
                        pinSquare(ua, dp.x, dp.y, dp.z or 0)
                    end
                end
            end
        end
    end
    for _, rec in ipairs(T.active) do
        if rec.animal and rec._pinX then
            Client.writeBody(rec.animal, rec._pinX, rec._pinY, rec._pinZ or 0)
            -- AFTER the position write, never before: the lookup has to use the pose
            -- the frame is about to be drawn at, or the repair installs last frame's
            -- square and the model is drawn a tile behind her.
            pinSquare(rec.animal, rec._pinX, rec._pinY, rec._pinZ or 0)
            -- The bogies are built here with addAnimal, so they are born with a square
            -- -- but a chunk cycle destroys it and nothing puts it back either, which
            -- is the "some players could not see a bogie" half of the same report.
            for _, t in ipairs(rec.trucks or {}) do
                local ta = t.animal
                if ta then
                    -- Named local, not a closure: this runs per bogie per tick and the
                    -- v1.0.1 pass went round deleting exactly this allocation.
                    local ok, tx, ty, tz = pcall(readXYZ, ta)
                    if ok then pinSquare(ta, tx, ty, tz) end
                end
            end
            -- ...and her two couplers, the same local entities (RR_Trucks, 2026-09-27)
            for _, cp in pairs(rec.lcouplers or {}) do
                local ca = cp.animal
                if ca then
                    local ok, cx, cy, cz = pcall(readXYZ, ca)
                    if ok then pinSquare(ca, cx, cy, cz) end
                end
            end
        end
        -- 4a (E12): EVERY CAR, the same repair: its body back where it was last DRAWN (the
        -- engine reconstructs a remote animal between our writes exactly as it does hers), and
        -- the square of each of its trucks. `_drawPose` is written only by drawCarBody, i.e.
        -- only where this process writes bodies at all.
        if rec.units and #rec.units > 1 then
            for _, u in ipairs(rec.units) do
                local dp, ua = u._drawPose, u.animal
                if dp and ua and ua ~= rec.animal then
                    Client.writeBody(ua, dp.x, dp.y, dp.z or 0)
                    pinSquare(ua, dp.x, dp.y, dp.z or 0)
                end
                local P = u.parts
                if P then
                    for k = 1, 2 do
                        local ta = P.trucks[k] and P.trucks[k].animal
                        if ta then
                            local ok, tx, ty, tz = pcall(readXYZ, ta)
                            if ok then pinSquare(ta, tx, ty, tz) end
                        end
                    end
                end
            end
        end
    end
end

local function pinAlphaAll()
    local T = RR.TrainEntity
    if not T then return end
    -- 4d: a standing cut's bodies and parts hold their opacity too (RR_Cars.pinAlpha pins every unit
    -- of a record with no locomotive)
    for _, c in ipairs((RR.Cuts and RR.Cuts.active) or {}) do
        if c.remote and RR.Cars and RR.Cars.pinAlpha then pcall(RR.Cars.pinAlpha, c) end
    end
    for _, rec in ipairs(T.active) do
        -- No LOD test, no pose test, no server-process test: those gates belong to
        -- the pose pass and say nothing about whether a body may be drawn. A record
        -- whose snapshot buffer is empty this frame, and one 101 tiles from ME that
        -- another player is standing beside, both still have to hold their opacity.
        if rec.units and #rec.units > 0 then
            for _, u in ipairs(rec.units) do pinUnit(u.animal, unitWant(rec, u)) end
        else
            pinUnit(rec.animal, rec._cutAlpha)
        end
        if rec.trucks then
            for _, t in ipairs(rec.trucks) do pinUnit(t.animal) end
        end
        -- her couplers, at the visibility they were last given (2026-09-27)
        for _, cp in pairs(rec.lcouplers or {}) do pinUnit(cp.animal, cp.vis) end
        -- 4a: every car's trucks and couplers (a coupler at the visibility it was last given)
        if rec.units and #rec.units > 1 and RR.Cars and RR.Cars.pinAlpha then
            pcall(RR.Cars.pinAlpha, rec)
        end
    end
end

--------------------------------------------------------------------------
-- adoptLockersAll(dt): find, and above all HIDE, the cab container the server owns --
-- for EVERY locomotive on this client, derailed ones included.
--
-- The call used to sit inside the driven-locomotive block below, which is gated on
-- `e and e.id and not e.derailed`, i.e. the locomotive this player is riding and only
-- while she is on the rails. Its comment argued that scanning for a locomotive nobody is
-- in would be "a square lookup for a container no one can open" -- and that reads the job
-- backwards. The scan is not what produces the BUTTON (RR_LockerAccess owns that, and it
-- drops every rrcab container the player is not seated in); the scan is what makes the
-- OBJECT invisible, because `doRender` is not serialized and the server therefore cannot
-- hide it for us. The locomotive whose cab container you can see lying on the ballast is
-- by definition the one you are NOT sitting in.
--
-- Why it surfaced at a derailment (owner, 2026-09-04): a wreck is yawed 22 degrees and
-- shoved 1.5 tiles off the rails, so her seat tile stops being covered by the hull -- and
-- the ridden record leaves that block the moment she derails, so the man who wrecked her
-- was the one who watched the object appear at his feet.
--
-- Cost: one getGridSquare plus one object-list scan per locomotive per MIN_INTERVAL
-- (0.5 s), and only while she is standing -- mpAdopt returns on its second line above
-- MP_V_PARK. A wreck counts as standing, which is the whole point.
--------------------------------------------------------------------------
local function adoptLockersAll(dt)
    if not (RR.CabLocker and RR.CabLocker.mpAdopt) then return end
    local T = RR.TrainEntity
    if not T then return end
    for _, rec in ipairs(T.active) do
        pcall(RR.CabLocker.mpAdopt, rec, dt)
    end
end

--------------------------------------------------------------------------
-- (BH) THE TWO LATCH GIVE-UPS ARE WALL-CLOCK BUDGETS, because a tick is a rendered
-- frame and a frame is whatever the player's framerate cap says it is. See the latch
-- block in tick() for what counting frames cost. Live knobs, in milliseconds.
--
-- START_ACK_MS: how long a start request may go unacknowledged (no priming/cranking
-- phase from the server) before the client stops holding the lever. 1500 is the 90
-- frames it used to be, at the 60 Hz they were written for.
-- STOP_CONFIRM_MS: how long a shutdown request may go without the server reporting her
-- stopped. Must stay well clear of the server's SHUTDOWN_HOLD (1.4 s): letting go before
-- the hold ends does not give up on the request, it CANCELS it.
--------------------------------------------------------------------------
Client.START_ACK_MS    = 1500
Client.STOP_CONFIRM_MS = 5000

-- wallMs(): the real clock in milliseconds. Falls back to frames at the nominal 60 Hz
-- only when the engine hands out no timestamp at all, which is the old behaviour exactly.
local function wallMs()
    local ms
    if getTimestampMs then pcall(function() ms = getTimestampMs() end) end
    if ms and ms > 0 then return ms end
    return clientTicks * 1000 / 60
end

-- defined further down, beside ejectLocalPlayer; declared here because tick() calls it
local clampLocalPlayer

-- Client.sayHold(e): the red halo for a train a car holds (4c, C2) -- singleplayer's sayStuck:
-- only while the throttle is open against it, at most once in 3 s, the dead car named by the
-- number the player reads (Car 1 = the first car). The strings are singleplayer's own.
Client.sayHold = function(e)
    if (e.throttle or 0) <= 0 then return end
    local now = (getTimestampMs and getTimestampMs()) or 0
    if (e._stuckSaid or -1e9) + 3000 > now then return end
    e._stuckSaid = now
    local p = getPlayer()
    if not p then return end
    Client.holdHalos = (Client.holdHalos or 0) + 1
    pcall(function()
        local key, fb, arg = "IGUI_RR_CarDerailed", "A car is off the rails - the train cannot move", nil
        if e._sStranded then
            key, fb = "IGUI_RR_NoTrack", "There is no track under her - she cannot move"
        elseif not RR.Train.wrecked(e) then
            local i = RR.Train.dead(e)
            arg = RR.Train.carNumber(e, i)
            key = "IGUI_RR_CarDead"
            fb = "Car " .. tostring(arg) .. " is broken down - the train cannot move. Weld its frame"
        end
        local txt
        if arg ~= nil then txt = getText(key, arg) else txt = getText(key) end
        if not txt or txt == "" or txt == key then txt = fb end
        HaloTextHelper.addBadText(p, txt)
    end)
end

-- Client.handleCoupled(args) / Client.handleCoupleStop(args): step 4e (see the `coupled` branch of
-- the command handler). Fields, not locals: this file's main chunk has a local budget (Kahlua, -debug).
Client.coupledHeard, Client.coupleStopsHeard = 0, 0
Client.COUPLE_STOP_HALO = {
    licence  = { "IGUI_RR_CoupleNoLicence", "The train stands at the coupler - coupling cars is in Air Brake and Train Handling Rules" },
    derailed = { "IGUI_RR_CoupleDerailed", "Those cars are off the rails - couple onto them only at a walk" },
    reach    = { "IGUI_RR_CoupleReach", "The train would be too long - it stands at the coupler" },
}
Client.handleCoupled = function(args)
    if not (args and args.id ~= nil) then return end
    Client.coupledHeard = Client.coupledHeard + 1
    local e = nil
    for _, candidate in ipairs((RR.TrainEntity and RR.TrainEntity.active) or {}) do
        if candidate.id == args.id then e = candidate; break end
    end
    local jx, jy, jz = tonumber(args.x), tonumber(args.y), tonumber(args.z)
    local v0, v1 = tonumber(args.v0), tonumber(args.v)
    if e and jx and RR.Sound then
        if args.tier == "rough" and RR.Sound.hardImpact then
            pcall(RR.Sound.hardImpact, e, math.abs(v0 or 0), false, nil, nil, jx, jy, nil)
        elseif RR.Sound.oneShotAt then
            local Cu = RR.Cuts or {}
            pcall(RR.Sound.oneShotAt, e, Cu.COUPLE_CLACK or "RR_Clack2", Cu.COUPLE_CLACK_VOL or 1.0, jx, jy, jz)
            pcall(RR.Sound.oneShotAt, e, Cu.COUPLE_THUMP or "ZombieThumpMetal", Cu.COUPLE_THUMP_VOL or 0.35, jx, jy, jz)
        end
    end
    -- the server's answer, applied to the prediction: the ratio, not the number, because this
    -- client's speed and the server's differ by the transport lead ((AC)) and the ratio is the physics
    if e and e.drive and v0 and v1 and math.abs(v0) > 1e-6 then
        local k = v1 / v0
        if k >= 0 and k <= 1 then e.drive.v = (e.drive.v or 0) * k end
        e._sV = v1
    end
    local me = getPlayer()
    local myId; pcall(function() myId = me and me:getOnlineID() end)
    if args.by ~= nil and myId ~= nil and args.by == myId then
        pcall(function()
            local t = getText("IGUI_RR_Coupled", tonumber(args.n) or 1)
            if not t or t == "IGUI_RR_Coupled" then t = "Coupled - " .. tostring(args.n) .. " car(s)" end
            HaloTextHelper.addText(me, t)
        end)
    end
    print(string.format("[Railroader] coupled on the server: loco %s took cut %s (%s car(s)), %s, %.2f -> %.2f m/s",
          tostring(args.id), tostring(args.cut), tostring(args.n), tostring(args.tier), v0 or 0, v1 or 0))
end
Client.handleCoupleStop = function(args)
    if not args then return end
    Client.coupleStopsHeard = Client.coupleStopsHeard + 1
    local row = Client.COUPLE_STOP_HALO[args.why]
    local me = getPlayer()
    if not (row and me) then return end
    pcall(function()
        local t
        if args.why == "reach" then t = getText(row[1], tostring(args.lim or "?")) else t = getText(row[1]) end
        if not t or t == "" or t == row[1] then t = row[2] end
        HaloTextHelper.addBadText(me, t)
    end)
    print(string.format("[Railroader] the train stands at cut %s's coupler -- %s", tostring(args.cut), tostring(args.why)))
end

-- Client.sweepNow(): one walk of shieldWorld on demand -- the console's way to clear litter now,
-- and the test's way to count walks (the timer's cadence is 0.5-5 s and not the test's business)
Client.sweepNow = function() shieldWorld() end

-- Client.sayConsist(e): the 3e halo (step 4g) -- singleplayer's sayConsist, on the same 3 s
-- clock as sayHold (a held W speaks once in three seconds, and only while it is held), the
-- same string: it names the book and says the cars can be cut off.
Client.sayConsist = function(e)
    if (e.throttle or 0) <= 0 then return end
    local now = (getTimestampMs and getTimestampMs()) or 0
    if (e._stuckSaid or -1e9) + 3000 > now then return end
    e._stuckSaid = now
    local p = getPlayer()
    if not p then return end
    Client.consistHalos = (Client.consistHalos or 0) + 1
    pcall(function()
        local key = "IGUI_RR_NoConsist"
        local txt = getText(key)
        if not txt or txt == "" or txt == key then
            txt = "Cars coupled: pulling a train is in Air Brake and Train Handling Rules. "
                  .. "Uncouple the cars to run light"
        end
        HaloTextHelper.addBadText(p, txt)
    end)
end

-- Client.consistEnv(e) -> the env the prediction asks Engine.maxNotch with (step 4g, audit C3).
--
-- THE SAME RULE ON BOTH ENDS, OR IT IS DEFECT (W) AGAIN: the server holds a train with cars on at
-- notch 0 when its DRIVER lacks the train-handling permit (RR_ServerTrain.consistEnv); a client
-- that predicted traction the server withholds would lurch her forward and be rolled back on
-- every snapshot. So:
--   * the DRIVER predicts from his OWN permit -- RR_Ride.mayConsist, the cache singleplayer's
--     tick and the control stand read (RR_Licence.mayConsist -> RR_Permit, the one rule), which
--     reads this client's copy of his knownRecipes; the server pushes that list down after a
--     book (ISReadABook:complete -> sendSyncPlayerFields). He also hears the halo, as in solo.
--   * a PASSENGER predicts from the server's word (`hc` on the wire), because the gate is the
--     DRIVER's permit and no other client can read it. No halo: it is not his throttle.
-- The two answers disagreeing for the driver is a fault worth a line -- the commonest cause is
-- RR.Licence.teach / .forget, which change this client's list and never reach the server.
Client.CONSIST_DISAGREE_MS = 2000
Client.consistDisagree = 0
Client.consistEnv = function(e)
    local env = { licensed = e.licensed ~= false }
    if not (RR.Train and RR.Train.hasCars and RR.Train.hasCars(e)) then
        e._heldSince, e._heldSaid = nil, nil
        return env
    end
    env.cars = true
    if e.passenger then
        env.consist = e._sHeld ~= true
        return env
    end
    env.consist = (not (RR.Ride and RR.Ride.mayConsist)) or RR.Ride.mayConsist(e)
    if (not env.consist) ~= (e._sHeld == true) then
        local now = (getTimestampMs and getTimestampMs()) or 0
        e._heldSince = e._heldSince or now
        if not e._heldSaid and now - e._heldSince >= Client.CONSIST_DISAGREE_MS then
            e._heldSaid = true
            Client.consistDisagree = Client.consistDisagree + 1
            print(string.format("[Railroader] loco %s: this client says the driver %s the train-handling permit,"
                .. " the SERVER says %s -- the server decides; a permit given or taken with"
                .. " RR.Licence.teach / .forget does not reach it", tostring(e.id),
                env.consist and "holds" or "does NOT hold",
                e._sHeld and "traction is held (no permit)" or "traction is allowed"))
        end
    else
        e._heldSince, e._heldSaid = nil, nil
    end
    if env.licensed and RR.Engine.consistBlocked and RR.Engine.consistBlocked(env) then
        Client.sayConsist(e)
    end
    return env
end

Client._multOf = function() return getGameTime():getMultiplier() end   -- pcall(f): no closure a tick
local function tick()
    clientTicks = clientTicks + 1
    -- what this tick is made of (2026-11-04: the client's profile had `RR_MPClient OnTick` at 1.7-1.8 ms a
    -- frame and no split of it; "tick/..." sub-sections, as the render pass has "render/...")
    local Pf = RR.Prof
    local pt = (Pf and Pf._hooked and Pf.enabled) and Pf.t0() or nil
    local function mark(name) if pt then Pf.add("tick/" .. name, pt); pt = Pf.t0() end end
    -- the local player's keep-out, from the tick and not the render pass (2026-09-22)
    clampLocalPlayer()
    mark("player keep-out")
    -- Defect (N), second half: the server's collider chain arrives as animals this
    -- client never made, with `shootable` at its default. See shieldWorld above.
    shieldTick = shieldTick + 1
    if shieldTick >= shieldEvery then shieldTick = 0; shieldWorld() end
    mark("shield sweep")
    -- run 5: the part ledger on its own clock (real ms): a part no car holds goes within LEDGER_SWEEP_MS,
    -- not on the world walk's 5 s idle cadence ("the ghosts flicker 5-10 s before they go")
    if Client.LEDGER_SWEEP_MS and Client.LEDGER_SWEEP_MS > 0 and RR.Cars and RR.Cars.sweepLedger then
        local now = getTimestampMs and getTimestampMs() or 0
        local last = Client._ledgerAt
        if not last or now < last or now - last >= Client.LEDGER_SWEEP_MS then
            Client._ledgerAt = now
            pcall(RR.Cars.sweepLedger)
        end
    end
    mark("part ledger")
    -- Defect (P): hold the opacity HERE, before the render, and not only in the
    -- render pass, which fires after the draw. See pinAlphaAll.
    pinAlphaAll()
    mark("alpha pin")
    -- Defect (D): and put her back where she really is BEFORE the cull pass measures
    -- her, so the engine takes the model away itself instead of drawing her at the
    -- position it dragged her to. See repinBodies.
    repinBodies()
    mark("body repin")
    -- ...and hold the cab container out of the render for EVERY locomotive, not only
    -- the one being driven. See adoptLockersAll. The dt is the same capped sim step the
    -- driven block computes below; mpAdopt only uses it to count out its 0.5 s reconcile.
    do
        local okM, lmult = pcall(Client._multOf)
        if not (okM and type(lmult) == "number") then lmult = 0.8 end
        local ldt = (RR.Drive and RR.Drive.dtSim and RR.Drive.dtSim(lmult)) or (1 / 60)
        adoptLockersAll(ldt)
    end
    mark("cab lockers")
    -- THE WELCOME, AND THE SHORT RETRY UNDER IT (2026-09-23). The heartbeat is every 300 ticks,
    -- which is 5 s at 60 fps and TEN at 30 -- far too long to be the only way out of "I am being
    -- sent deltas I cannot decode". So a dropped delta (decodeWire: no baseline) asks for a full
    -- packet as soon as the rate limit allows, at most once every READY_RETRY_TICKS, and says so
    -- once per window: a client that keeps asking is a client the server is not answering, which
    -- is a different defect and must not look like this one.
    if clientTicks == 1 or clientTicks % 300 == 0 then
        Client.wantFull = false
        sendClientCommand(getPlayer(), "RailroaderMP", "ready",
                          { cuts = (RR.Cuts and RR.Cuts.remoteCount and RR.Cuts.remoteCount()) or 0,
                            trk = RR.TrackReg and RR.TrackReg.held and RR.TrackReg.held() or nil })
    elseif Client.wantFull and (clientTicks - (Client._readyAskAt or -1e9)) >= (Client.READY_RETRY_TICKS or 60) then
        Client._readyAskAt = clientTicks
        Client.wantFull = false
        Client.readyReasks = (Client.readyReasks or 0) + 1
        sendClientCommand(getPlayer(), "RailroaderMP", "ready",
                          { cuts = (RR.Cuts and RR.Cuts.remoteCount and RR.Cuts.remoteCount()) or 0,
                            trk = RR.TrackReg and RR.TrackReg.held and RR.TrackReg.held() or nil })
        if (Client.readyReasks or 0) <= 3 or (Client.readyReasks or 0) % 20 == 0 then
            print(string.format("[Railroader] a snapshot could not be decoded without a full packet"
                  .. " (%d so far) -- asking the server for one (ask #%d).",
                  Client.noBaseDrops or 0, Client.readyReasks or 0))
        end
    end
    -- 4a (E2): every car of every train this client knows, on its own slow timer
    if clientTicks % (Client.CAR_BIND_TICKS or 60) == 0 and RR.TrainEntity then
        for _, rec in ipairs(RR.TrainEntity.active) do rebindUnits(rec) end
        -- 4d: a standing cut's cars, and the parts nobody claimed after a hand-over
        for _, c in ipairs((RR.Cuts and RR.Cuts.active) or {}) do
            if c.remote then rebindUnits(c) end
        end
        if RR.Cuts and RR.Cuts.expireStash then pcall(RR.Cuts.expireStash) end
    end
    -- v1.0.18: the CLIENT heartbeat only runs with RR.dbgLog (v1.0.15-17 ran it
    -- unconditionally while diagnosing the record-prune bug -- pure noise now).
    if RR.dbgLog and clientTicks % 300 == 0 then
        local T = RR.TrainEntity
        local ids, der = {}, {}
        if T then
            for _, rec in ipairs(T.active) do
                ids[#ids + 1] = tostring(rec.id)
                der[#der + 1] = tostring(rec.derailed and true or false)
            end
        end
        local nPending = 0
        for _ in pairs(Client.pending) do nPending = nPending + 1 end
        sendClientCommand(getPlayer(), "RailroaderMP", "dbgState",
            { active = #(T and T.active or {}), ids = table.concat(ids, ","),
              der = table.concat(der, ","), pending = nPending,
              ride = RR.Ride and RR.Ride.current and tostring(RR.Ride.current.id) or "nil" })
    end
    mark("heartbeat + car binds")
    local e = RR.Ride and RR.Ride.current
    if e and e.id and not e.derailed then
        -- Ride.onTick owns the brake poll (and its sleep/step-off overrides); only
        -- mirror it here when the DRIVER is awake so a sleeper holding Space
        -- can't drag the train. v1.0.4: passengers never poll the air brake --
        -- their local re-sim must mirror the server's controls, not their own
        -- keyboard (a passenger holding Space used to diverge the prediction
        -- and trip rollbacks).
        if not e.passenger and not (RR.Sleep and RR.Sleep.isAsleep()) then
            -- (AR) E WHILE ROLLING: the courtesy stop has to be RE-ASSERTED, and this
            -- assignment is why it was not. `Ride.requestDismount` sets `throttle = 0`,
            -- `brakeInput = 1` and latches `pendingDismount` ONCE; singleplayer's
            -- `Ride.onTick` then re-states both every tick while the latch is up
            -- (RR_Ride, the `if Ride.pendingDismount then` block). The multiplayer
            -- branch of that same function only ever asks "is she slow enough yet",
            -- and the line below -- unconditional, every tick -- put the brake back to
            -- 0 on the very next frame because the driver is not holding SPACE.
            -- So E chopped the throttle, released the brake, and left him latched in
            -- the seat of a locomotive that was now coasting: reported 2026-08-27 as
            -- "at E she stalls and does not brake".
            -- One rule, two branches, and the newer branch was missing a line: the
            -- shape of (AO), of RR_Crush/RR_ServerCollision, and of this whole evening.
            if RR.Ride and RR.Ride.pendingDismount and RR.Ride.current == e then
                e.throttle, e.brakeInput = 0, 1
            else
                -- ...AND THE PAD'S LATCH IS PART OF THAT POLL (defect (BG), 2026-09-09).
                -- This line read KEY_SPACE alone, so the controller's brake (`e.brakePad`
                -- today; a latch then) was singleplayer-only. One
                -- rule, two branches, the newer branch missing a line: (AR)'s lesson, in
                -- (AR)'s own `else`. `Ride.brakeHeld` is now the one definition.
                e.brakeInput = (RR.Ride and RR.Ride.brakeHeld(e)) and 1 or 0
            end
        end
        local mult = 0.8
        pcall(function() mult = getGameTime():getMultiplier() end)
        -- THE FRAME'S WHOLE GAME-TIME, AND HOW MANY STEPS IT HAS TO BE SPENT IN.
        --
        -- `Drive.dtSim` truncates at DT_MAX (0.05 s) and THROWS THE REST AWAY, which is
        -- right for singleplayer -- where the crush and obstacle sweeps are per tick and
        -- a 20 m integration step tunnels straight through a zombie and a 45 deg node --
        -- and wrong here, where those sweeps belong to the server and this block only
        -- moves a pose. Defect (BD), 2026-09-06: below 20 fps the truncation makes the
        -- CLIENT'S locomotive slower than the server's by exactly the fraction it drops
        -- (0.05 x fps seconds of sim per real second), the driver is pinned to that
        -- stalled pose by `Ride.pinRider`, and he is left standing on the track while the
        -- locomotive he is driving carries on without him -- which is the report.
        --
        -- Sub-stepping keeps the reason DT_MAX exists (no single step above it) and drops
        -- the side effect (the leftover vanishing). `dtGame` is what the engine says the
        -- frame was worth in game seconds; `nSteps` is how many DT_MAX-or-smaller pieces
        -- that is.
        local dtGameFrame = (RR.Drive.dtGame and RR.Drive.dtGame(mult)) or RR.Drive.dtSim(mult)
        local dt, nSteps = RR.Drive.dtSim(mult), 1
        if Client.PRED_CATCHUP ~= false and dtGameFrame > dt + 1e-9 then
            nSteps = math.ceil(dtGameFrame / (dt > 1e-9 and dt or (1 / 60)))
            if nSteps > (Client.PRED_SUBSTEPS_MAX or 8) then nSteps = Client.PRED_SUBSTEPS_MAX or 8 end
            if nSteps < 1 then nSteps = 1 end
            dt = dtGameFrame / nSteps
        end
        -- ...AND SUB-STEPPING IS ONLY HALF OF IT, BECAUSE THE ENGINE LIES BELOW 12 fps.
        -- `fpsMultiplier` is clamped at 5.0 (FPSTracking.java:39-42), so `dtGameFrame`
        -- itself tops out at 0.0833 s however long the frame really took: at 2 fps the
        -- engine hands us 0.17 s of game time for a second of the world. No amount of
        -- integrating fixes that, and pretending to is what opened the 271-tile gap this
        -- defect was found by. So we measure the frame on a clock the engine does not
        -- own, and when it is longer than the engine will account for we stop predicting
        -- and dead-reckon from the last thing the server actually said.
        local starved, frameMs, resumed = false, 0, false
        if getTimestampMs then
            local nowMs = 0
            pcall(function() nowMs = getTimestampMs() end)
            if nowMs > 0 then
                -- THE FIRST DRIVEN FRAME AFTER A GAP IS NOT A FRAME (testbed 2026-11-05: "frame 56554 ms -- too
                -- slow to predict her" the moment he sat down again after a minute on her walkway -- this stamp
                -- is written only while he is seated). It still follows the server below (a re-base on taking
                -- the seat, which is right), but it is not counted as a starved frame, its length is not the
                -- worst one, and the gap is not real time the prediction owed.
                resumed = Client._lastTickN ~= nil and clientTicks - Client._lastTickN > 1
                if Client._lastTickMs and nowMs > Client._lastTickMs then
                    frameMs = nowMs - Client._lastTickMs
                    if frameMs < 1000 and not resumed then Client.realSec = Client.realSec + frameMs / 1000 end
                end
                Client._lastTickMs, Client._lastTickN = nowMs, clientTicks
            end
        end
        if Client.PRED_CATCHUP ~= false and frameMs > (Client.PRED_STARVE_MS or 100) then
            -- A LONG FRAME IS INTEGRATED BY THE REAL CLOCK, NOT HANDED TO THE SERVER (owner, 2026-10-22,
            -- the solo #12 measurement). (BD) followed the server on every frame past PRED_STARVE_MS --
            -- and the server's mileage is a latency BEHIND the prediction, so each such frame threw her
            -- back 3-8 tiles at speed and the prediction then pulled her forward again: on a client at
            -- ~24 fps (the server on the same PC) that was 68 jerks in two minutes, the whole "it still
            -- shakes". A multiplayer sim runs in real time, so the frame's real length IS the sim time it
            -- owes: it is stepped through in DT_MAX pieces, exactly as the server steps a catch-up. Only a
            -- frame past PRED_STARVE_MAX_MS (a real hang) still follows the server. Knob
            -- Client.PRED_REALTIME = false -> (BD)'s hand-over at PRED_STARVE_MS.
            local maxMs = Client.PRED_STARVE_MAX_MS or 1000
            if Client.PRED_REALTIME and frameMs <= maxMs then
                local step = (RR.Drive.C and RR.Drive.C.DT_MAX) or 0.05
                local real = frameMs / 1000
                nSteps = math.max(1, math.ceil(real / step - 1e-9))
                dt = real / nSteps
                Client.realtimeFrames = (Client.realtimeFrames or 0) + 1
            else
                starved = true
            end
        end
        -- Local physics: the SAME shared Drive.step the server runs, so the
        -- driven loco responds instantly and follows the route (no straight-line
        -- drift, no per-snapshot snap-back). Frozen while a rollback bridge is
        -- playing or the post-rollback prediction lock holds: the sim re-predicts
        -- only once the server is moving again.
        -- WHY THIS IS COUNTED, and why the bridge is the suspect (2026-08-22).
        --
        -- A rollback snaps the sim to authority (distance and v are ASSIGNED from the
        -- snapshot, just above) and then plays a render bridge so the eye sees a movement
        -- instead of a teleport. The bridge is a RENDER device -- but the sim was frozen
        -- for its whole duration, and it had just been made correct. Freezing it makes it
        -- wrong again, at exactly the rate the train is moving.
        --
        -- The arithmetic: ROLLBACK_DUR_MAX is 0.35 s, so at 14 m/s the sim stands still
        -- for 4.9 tiles of the world's motion -- against RESYNC_DIST of 3.0. Above about
        -- 8.6 m/s (0.35 x v > 3) EVERY rollback therefore guarantees the next one, and the
        -- recovery becomes the disease. Below it the error decays and a rollback is a
        -- one-off. That is the shape of the report -- "jerks some time after accelerating",
        -- and worse the faster she goes.
        --
        -- `_predLock` is NOT the same case and is left alone: it exists against a
        -- persistent obstacle stop, where the server is standing still, and it releases
        -- itself the moment `s.v ~= 0` (see apply).
        local frozenBy
        if e._rollback and not Client.PREDICT_THROUGH_BRIDGE then frozenBy = "bridge"
        elseif e._predLock and e._predLock > 0 then frozenBy = "lock" end
        -- STARVED BEATS BOTH, AND IT IS NOT A FREEZE. A freeze is a decision this file
        -- makes about a locomotive; starvation is this machine failing to keep time, and
        -- the answer to it is not "hold still" (which is what put 271 tiles between the
        -- driver and his own cab) but "say what the server said". Dead reckoning from
        -- authority does not accumulate: every snapshot re-bases it, so a client at two
        -- frames a second draws her a packet late instead of a minute behind.
        if starved and not e.derailed then
            if resumed then
                Client.starveResumes = (Client.starveResumes or 0) + 1
            else
                Client.starveFrames = Client.starveFrames + 1
                if frameMs > Client.starveWorstMs then Client.starveWorstMs = frameMs end
            end
            local before = e.distance or 0
            local age = 0
            if e._authMs and Client._lastTickMs and Client._lastTickMs > e._authMs then
                age = (Client._lastTickMs - e._authMs) / 1000
                if age > 2 then age = 2 end          -- a stale snapshot is not a licence to invent
            end
            local sv = e._sV or e.drive.v or 0
            if e._authD then e.distance = e._authD + sv * age end
            e.drive.v = sv
            -- Nothing left to blend: the pose IS authority now, and a correction term
            -- surviving this would be applied a second time on the next good frame.
            e._dCorr, e._vCorr = nil, nil
            if not resumed then Client.starveTiles = Client.starveTiles + math.abs((e.distance or 0) - before) end
            -- One line a second at most, and it carries the frame time -- "the mod broke"
            -- and "this machine rendered four frames in the last second" look identical
            -- from the outside, and only one of them is ours to fix.
            if not resumed and (not Client._starveSaidTick or (clientTicks - Client._starveSaidTick) >= 60) then
                Client._starveSaidTick = clientTicks
                print(string.format("[Railroader] frame %d ms -- too slow to predict her;"
                    .. " following the server instead (%d frame(s) so far).",
                    math.floor(frameMs), Client.starveFrames))
            end
            frozenBy = frozenBy or "starved"
        elseif frozenBy then
            if frozenBy == "bridge" then Client.simFrozeBridge = Client.simFrozeBridge + 1
            else Client.simFrozeLock = Client.simFrozeLock + 1 end
            -- Ground the world covered while we stood still: this is the error the next
            -- snapshot will report, in tiles, before anything else has gone wrong.
            Client.simLostTiles = Client.simLostTiles + math.abs(e.drive.v or 0) * dt
        else
            Client.simRan = Client.simRan + 1
        end
        if e.route and not frozenBy then
            local effThrottle = e.throttle or 0
            local tmult = 1
            if RR.Engine and e.engine then
                effThrottle = math.min(effThrottle, RR.Engine.maxNotch(e.engine, Client.consistEnv(e)))
                tmult = RR.Engine.tractionMult(e.engine.condition or 1)
            end
            -- What the LOCAL prediction actually ran on, for the side-by-side in report().
            e._effThrottle, e._tmult = effThrottle, tmult
            -- ONE CALL PER SUB-STEP, not one call with the whole frame: `Drive.step`
            -- integrates a non-linear system (tractive effort falls with v, the brake
            -- and the drag do not), so spending 0.08 s in one go is a different answer
            -- from spending it in two. Normally nSteps is 1 and this is the old line.
            -- THE TRAIN'S MASS (step 4c, audit C1): the server's own input, from the same rule
            -- over the same units (RR_Train.mass -- kind masses off the wire's `u`). Without it
            -- this client would predict a light engine while the server drives a heavy train:
            -- defect (W)'s shape, paid for in rollbacks.
            local massKg = (RR.Train and RR.Train.mass) and RR.Train.mass(e) or nil
            e._massKg = massKg
            local brakeEff = e.brakeInput   -- the trip stop (Task 3.E C2): the server's own rule, predicted
            if RR.TrackExt then effThrottle, brakeEff = RR.TrackExt.tripControls(e, effThrottle, brakeEff) end
            local ctl = { reverser = e.reverser, throttle = effThrottle,
                          brakeInput = brakeEff, tractionMult = tmult, mass = massKg }
            local dHold = e.distance
            for _ = 1, nSteps do
                local delta = RR.Drive.step(e.drive, ctl, dt)
                e.distance = (e.distance or 0) + delta
                Client.simSec = Client.simSec + dt
            end
            -- A CAR OFF THE RAILS OR DEAD HOLDS THE TRAIN (step 4c, C2): the server's own rule
            -- (RR_Train.wrecked / dead over the SAME unit states, which ride the wire as `c`/`w`),
            -- predicted here so the throttle does not lurch her against a hold the server
            -- enforces -- and SAID, as singleplayer says it (the halo names the remedy).
            if e._sStranded or (RR.Train and (RR.Train.wrecked(e) or RR.Train.dead(e))) then
                e.distance, e.drive.v = dHold, 0
                Client.sayHold(e)
            end
            -- THE END OF THE RAILS, AS THE SERVER HAS IT (run 4 #12, item 2 of the parity audit): the
            -- server clamps her to the route's end with her speed at zero (RR_Train.endClamp in its
            -- stepOnce), and the prediction ran on past it -- off the polyline, the drawn pose clamped by
            -- the spline, the next snapshot a rollback. The same pure rule on this client's own route
            -- (its numbering, its length; the ends are the same rails). A derailment at an open end is
            -- the server's and arrives on the wire. Knob Client.PRED_END_CLAMP = false -> no clamp.
            if Client.PRED_END_CLAMP and e.route and not e.route.looped and RR.Train and RR.Train.endClamp then
                local hs, hf, cd = RR.Train.endClamp(e)
                if hs or hf then
                    e.distance, e.drive.v = cd, 0
                    Client.endClamps = (Client.endClamps or 0) + 1
                end
            end
            if RR.TrackExt then RR.TrackExt.tripAfter(e, dHold, e.distance, e.throttle) end
            -- v1.0.3f: local headlight end (deadbanded; neutral keeps the last).
            -- The server's authoritative fs comes back in snapshots and the
            -- periodic reconcile below verifies this against it.
            if RR.Lights and RR.Lights.faceSign then
                e.faceSign = RR.Lights.faceSign(e.drive.v, e.reverser, e.faceSign)
            end
        end
        -- EVERYTHING BELOW IS PER FRAME, NOT PER SUB-STEP. `dt` is now one slice of the
        -- frame (see the sub-stepping above), and a blend, a horn attack or a light
        -- fade fed a slice would run nSteps times slow -- which is the same defect as
        -- (BD) itself, rebuilt one function down. Normally nSteps is 1 and dtFrame == dt.
        local dtFrame = dt * nSteps
        -- Absorb the server's authoritative corrections smoothly (never teleport).
        if e._vCorr and math.abs(e._vCorr) > 1e-6 then
            local k = math.min(1, dtFrame / BLEND_TIME)
            e.drive.v = e.drive.v + e._vCorr * k
            e._vCorr = e._vCorr * (1 - k)
        end
        if e._dCorr and math.abs(e._dCorr) > 1e-6 then
            local k = math.min(1, dtFrame / BLEND_TIME)
            local step = e._dCorr * k
            -- A CORRECTION IS NOT ALLOWED TO BE SEEN AS A SURGE (run 4 #12, third solo measurement,
            -- 2026-10-22). With the rollbacks gone, what was left of the judder was this blend: a 6.8-tile
            -- error absorbed with a 0.2 s time constant moves her ~34 tiles/s off her own speed for a
            -- moment -- more than doubling it at line speed. The step is capped at BLEND_RATE_FRAC of her
            -- speed (floor BLEND_RATE_MIN tiles/s), so the same error is paid over a second or two at a
            -- speed change nobody sees. Every snapshot re-measures the error, so nothing accumulates, and a
            -- divergence too big for this is still a rollback (resyncDist). Client.BLEND_RATE_CAP = false ->
            -- the plain 0.2 s blend.
            if Client.BLEND_RATE_CAP then
                local rate = math.max(Client.BLEND_RATE_MIN or 1.5,
                                      math.abs(e.drive.v or 0) * (Client.BLEND_RATE_FRAC or 0.15))
                local cap = rate * dtFrame
                if step > cap then step = cap; Client.blendCapped = (Client.blendCapped or 0) + 1
                elseif step < -cap then step = -cap; Client.blendCapped = (Client.blendCapped or 0) + 1 end
            end
            e.distance = e.distance + step
            e._dCorr = e._dCorr - step
        end
        if not e._posFallback then
            e.lastPose = splinePose(e, e.distance) or e.lastPose   -- logic pose (collider/sound)
        end
        -- TWO arguments on purpose: no third `dtGame`, so nothing here bills the
        -- battery. The server owns it and re-bases e.engine.battery from every full
        -- snapshot (~5 s), so a drain applied here was wiped before it meant anything
        -- and meanwhile showed the driver a charge the server did not have. Do not
        -- "complete" this call -- see RR_LightsRender.update's header.
        if RR.LightsRender then RR.LightsRender.update(e, dtFrame) end
        if RR.Sound then RR.Sound.update(e, dtFrame) end
        -- (M5's mpAdopt call used to live HERE, and that was the 2026-09-04 defect --
        -- see adoptLockersAll, which now runs it for every locomotive this client knows
        -- about instead of only for the one under this driver's seat.)
        -- M5: THE CAB IS WARM AND OUT OF THE WIND (Task 1.P), and it costs no netcode.
        --
        -- The brief asked who places these in multiplayer, since an IsoHeatSource is world
        -- state. The engine answers it: IsoCell.addHeatSource (:4391) is an in-memory list
        -- on the cell -- not an IsoObject, not in a chunk, never saved, never sent. So a
        -- source is LOCAL to whichever process built it. The rest of this paragraph was
        -- HALF WRONG until 2026-10-13 (found by Task 3.F's phase-7 spike): "the moodles a
        -- player sees are computed from his own BodyDamage on his own client" -- only the
        -- WINDCHILL moodle is (Moodle.java:521); BodyDamage.Update returns at once on a
        -- connected client (BodyDamage.java:2120), so the body temperature is the SERVER's.
        -- This client's source takes the wind moodle away; server/RR_ServerShelter puts the
        -- same cab temperature on the server's copy of every seated body. Two clients still
        -- cannot fight over a source neither can see.
        --
        -- Driven from here because RR_TrainEntity's tick -- the singleplayer owner of this
        -- call -- returns on its first statement once the netcode exists. Only the RIDDEN
        -- locomotive: the whole mechanic is about the man in the seat, and a heat source
        -- under a locomotive nobody is in would warm the trackside.
        --
        -- The shelter marker and the claustrophobia dose already reach multiplayer by
        -- themselves and are deliberately not repeated here: the marker is asserted by
        -- Ride.mountRecord and re-asserted by pinRider (which this file calls every render
        -- frame), and the server sets its own copy in pinSeats so wetness -- which IS
        -- server-side -- sees a sheltered character too.
        if RR.CabClimate then
            pcall(RR.CabClimate.update, e, dtGameFrame)
        end
    end

    mark("driven prediction")
    -- ...AND THE TWO LATCHES ARE OUTSIDE THAT BLOCK, because a latch is a hand on a
    -- switch and a wreck has a cab (owner, 2026-09-05).
    --
    -- Everything above is PREDICTION -- the brake poll, Drive.step, the corrections, the
    -- spline pose -- and a derailed locomotive is not simulated, so `not e.derailed` is
    -- exactly right for it. The starter is not prediction: it is bookkeeping over a
    -- request the server is resolving, and since Task 2.M slice 2 the last phase of
    -- putting her back on the rails is a man in a wreck's cab cranking her. Sitting in
    -- that block, the whole of it stood down on the one locomotive that needed it:
    --
    --   * nothing cleared `_starting` when an attempt resolved (the `startlog` handler
    --     only prints, and the only other clearer is a `rejected` carrying
    --     `what = "start"`), so the level stayed true for the rest of the session;
    --   * `sendControl` below stopped re-stating it, so the server was never told the
    --     level went false either -- and the NEXT key the driver touched, any key,
    --     carried a start he had made ten seconds earlier. With the reverser out of
    --     neutral by then, that is `IGUI_RR_ReverserNeutral` out of nowhere: four of
    --     them in the owner's log of 2026-09-05, none of them asked for;
    --   * and the 90-tick "the server never picked the starter up" safety net could
    --     never fire on a wreck, because its counter is in here too.
    --
    -- The gate is therefore on the PREDICTION and not on the record. `e.id` still is,
    -- because a record with no id has nothing to send about.
    if e and e.id then
        -- THE STARTER IS THE ONE CONTROL THIS CLIENT DOES NOT PREDICT, and that is a
        -- decision rather than an omission (2026-08-19).
        --
        -- Everything else here is predicted because latency is felt as sluggishness --
        -- the throttle, the brake, the pose all run the shared Drive.step locally and
        -- let a snapshot correct them. A start is not that shape. It is a three-second
        -- event whose OUTCOME is a random roll the server owns: predicting it buys ~50 ms
        -- of a 3100 ms sequence, and getting it wrong means playing the fuel pump and
        -- then falling silent -- which is, word for word, the report this whole defect
        -- arrived as ("the start sequence resets after stage 1"). So the client latches
        -- the REQUEST, and the pump, the starter, the panel and the log line all follow
        -- the server's phase. The one thing it does predict is the REFUSAL, locally in
        -- Ride.startRefusal, which costs nothing and which the server re-checks anyway.
        --
        -- v1.0.5 kept the latch until the server's engineOn confirmed it, re-sent every
        -- few ticks, and gave up after 90 ticks. That last number was written when the
        -- server force-started instantly; against a real 1.5 s prime plus a 1.6 s crank
        -- it expires MID-SEQUENCE, and since `start` is a level rather than an edge the
        -- next packet would have said "let go" at the exact moment the starter engaged.
        -- So the latch now follows the sequence: the server's phase says whether the
        -- attempt is alive, and the timeout is only for a request that never landed at
        -- all. (`_startWaitAt` and not `_startTries`: on the server that name counts
        -- ATTEMPTS, and one word meaning two things across the wire is how a fix gets
        -- read wrong.)
        -- (BH) BOTH GIVE-UPS BELOW ARE MEASURED IN MILLISECONDS, AND UNTIL 2026-09-13 THEY
        -- WERE MEASURED IN FRAMES (players Ged Kaczynski and American Hero John Brown:
        -- *"Unable to shut down the train with the S key or the radial menu -- I'm parked
        -- and in Neutral. Dashboard plays the animation but it does not shut down."*).
        --
        -- This function is OnTick, and OnTick is one RENDERED FRAME (GameWindow.frameStep
        -- -> logic() once per frame, under `lockFPS`), not a sixtieth of a second. Vanilla's
        -- own options offer 24..244 fps and uncapped. The stop give-up was `> 180` ticks,
        -- written as "3 s", and the server holds the latch SHUTDOWN_HOLD (1.4 s) before the
        -- diesel dies -- so at 144 fps the client let go after 1.25 s, its next packet said
        -- `stop = false`, and the server's control handler read that as "he let go: abort
        -- the shutdown". EVERY TIME, above ~130 fps; a coin toss at 120; never at the
        -- default 60, which is why nobody here met it. The bar was the same mistake in the
        -- other direction (`+ 1/60` a frame), so on those machines it filled in 0.6 s and
        -- the panel promised a shutdown the client was about to retract.
        --
        -- The starter's 90 frames had the same shape and a smaller blast radius: 0.37 s at
        -- 244 fps is shorter than a busy server takes to acknowledge, and a `start = false`
        -- landing in the same server frame as the `start = true` drops the attempt unheard.
        if e._starting and e.engine then
            local phase   = e.engine.phase
            local turning = (phase == "priming" or phase == "cranking")
            local now = wallMs()
            e._startWaitAt = e._startWaitAt or now
            if e.engine.running then
                e._starting, e._startWaitAt, e._startSeen = nil, nil, nil
            elseif turning then
                e._startSeen = true          -- the server has it; it now runs on its own clock
                e._startWaitAt = now
            elseif e._startSeen then
                -- It was turning and has stopped without catching: the attempt is over.
                -- (The server drops the phase back to "off" as it resolves.)
                e._starting, e._startWaitAt, e._startSeen = nil, nil, nil
            elseif now - e._startWaitAt > (Client.START_ACK_MS or 1500) then
                -- Never acknowledged at all -- a lost packet, a board race, a refusal
                -- that arrived as something else. Give up rather than hold a lever the
                -- server is not reading.
                e._starting, e._startWaitAt = nil, nil
                print("[Railroader] the server never picked the starter up -- press W again.")
            end
        else
            e._startWaitAt, e._startSeen = nil, nil
        end
        if e._stopping and e.engine then
            local now = wallMs()
            e._stopAt = e._stopAt or now
            local heldMs = now - e._stopAt
            -- A DISPLAY CLOCK, not authority: the server owns the real 1.4 s hold and
            -- never puts it on the wire (it is a hand on a switch, not a fact about a
            -- locomotive). The panel still has to show the driver that his press landed,
            -- so the bar reads the time since the press -- real seconds, as the server's.
            e._shutdownHold = math.max(heldMs / 1000, 0.001)
            -- Wider than the start's, and for the mirror reason: the server holds the
            -- stop latch for SHUTDOWN_HOLD (1.4 s) before the diesel dies, and only a
            -- snapshot saying she stopped can end it early. This is the budget for a
            -- request that NEVER landed, so it must sit well clear of that hold plus a
            -- slow server's frame and the round trip -- a give-up inside it is not a
            -- give-up, it is the cancel (BH) was.
            if not e.engine.running then e._stopping, e._stopAt, e._shutdownHold = nil, nil, nil
            elseif heldMs > (Client.STOP_CONFIRM_MS or 5000) then
                -- ...AND IT SAYS SO NOW (2026-09-02). This gave up in silence, unlike
                -- the starter three lines above, which prints "the server never picked
                -- the starter up". The spin-down has been playing since the press, so
                -- without this the player hears her dying and then hears her idling,
                -- with nothing anywhere to tell him which of the two was real.
                e._stopping, e._stopAt, e._shutdownHold = nil, nil, nil
                if RR.Sound and RR.Sound.releaseShutdownClaim then
                    pcall(function() RR.Sound.releaseShutdownClaim(e) end)
                end
                print("[Railroader] the server never picked the shutdown up -- she is"
                      .. " still running. Press S again.")
            end
        end
        if clientTicks % 3 == 0 then
            if (e._starting or e._stopping) and clientTicks % 9 == 0 then e._sentKey = nil end
            Client.sendControl(e)
        end
    end
    mark("latches + controls")
    -- Doc §7.1: observer audio/lights are distance-gated -- a remote loco only
    -- spends world emitters / light sources while someone is within hearing/sight.
    local T = RR.TrainEntity
    if T then
        local p = getPlayer()
        local px, py = p and p:getX() or 0, p and p:getY() or 0
        for _, rec in ipairs(T.active) do
            -- `rec ~= e` skips the loco the local player is RIDING, because the driver
            -- branch above drives its audio itself. That branch is gated on
            -- `not e.derailed` -- so from the instant the server flags a derailment
            -- nothing updated the ridden loco's sound at all, and the diesel went on
            -- roaring at whatever notch was pulled at the moment of impact until the
            -- player stepped off, at which point RR.Ride.current went nil, the record
            -- fell into THIS loop, and one update silenced it. That is the owner's report
            -- word for word (2026-08-19), including why leaving the cab "fixed" it.
            --
            -- So a DERAILED loco is handled here even while ridden: it is not being
            -- simulated any more, which makes it an observer's loco as far as audio and
            -- lights are concerned. Engine.stop has already gone out on the wire, so the
            -- first update after the wreck is the one that kills the hum.
            if (rec ~= e or rec.derailed) and rec.lastPose then
                local dx, dy = (rec.lastPose.x or 0) - px, (rec.lastPose.y or 0) - py
                local d2 = dx * dx + dy * dy
                if d2 <= SOUND_RANGE * SOUND_RANGE and RR.Sound then RR.Sound.update(rec, 1 / 60) end
                -- Two arguments, like the driven path above: an observer bills no
                -- battery. This one could not even be honest about it -- 1/60 is a
                -- nominal step, not a measured one.
                if d2 <= LIGHT_RANGE * LIGHT_RANGE and RR.LightsRender then RR.LightsRender.update(rec, 1 / 60) end
            end
        end
        mark("observer sound + lights")
        -- v1.0.5 (MP sound stacking): client records were never pruned -- a loco
        -- that stopped being streamed (removed / re-spawned under a new id) kept
        -- its world emitter playing the last engine state, and re-spawns created a
        -- SECOND record for the same train -> doubled/stacked sound. Drop stale
        -- remote records (no snapshot for STALE_PRUNE_TICKS) and free their
        -- sound/light/collider assets; they re-create cleanly on the next
        -- snapshot (first sight = full).
        local rideRec = RR.Ride and RR.Ride.current
        for i = #T.active, 1, -1 do
            local rec = T.active[i]
            -- run 5: nor a train whose CAR the local player stands in (a caboose rider is no `rider`)
            if rec ~= rideRec and not rec.rider and not Client.holdsLocalDeck(rec)
               and (rec._lastSeen or 0) > 0
               and (clientTicks - rec._lastSeen) > STALE_PRUNE_TICKS then
                if RR.Sound then pcall(function() RR.Sound.onRemove(rec) end) end
                if RR.LightsRender then pcall(function() RR.LightsRender.onRemove(rec) end) end
                if RR.Collider then pcall(function() RR.Collider.onRemove(rec) end) end
                if RR.CabClimate then pcall(function() RR.CabClimate.onRemove(rec) end) end
                -- M5: take the bogies with the record. A client's trucks are entities in
                -- its own world that nothing else will ever clean up -- leaving them
                -- would strand a pair of them on the rails where the loco used to be.
                if RR.Trucks then pcall(function() RR.Trucks.onRemove(rec) end) end
                -- ...and the CARS' trucks and couplers, for the same reason (step 4a)
                if RR.Cars and RR.Cars.dropParts then pcall(RR.Cars.dropParts, rec) end
                -- ...and the parked-car wall with it (defect (M), 2026-08-17). These are
                -- world objects this client placed itself and nothing else will ever
                -- clean up: a pruned record would leave a row of invisible blockers
                -- standing on the rails where the locomotive used to be, which is worse
                -- than the defect they were added to fix.
                if RR.ParkedWall then pcall(function() RR.ParkedWall.onRemove(rec) end) end
                table.remove(T.active, i)
                -- ...AND OUT OF `pending` (defect (AD), 2026-08-26). This is the leak.
                -- While a locomotive's animal object is missing, `apply` parks the LIVE
                -- record in `pending` on every packet and returns above the `_lastSeen`
                -- stamp (defect (Y)'s branch), so the record goes stale and lands here.
                -- The prune then did everything right except forget it: `pending` still
                -- held the very record just torn down. When the object came back, `apply`
                -- reads `pending` FIRST, found the corpse, and never looked at `active`
                -- again -- and since the append below is guarded by
                -- `not e or not e.animal`, a corpse carrying a stale animal handle is
                -- never put back on the list. `onRemove` had nil'd its `snd`, so
                -- `onSpawn` handed it a FRESH emitter: ten looped FMOD handles owned by a
                -- record nothing iterates, i.e. an `onRemove` that can never be called.
                -- That is the three-hour fuse of defect (H).
                --
                -- Measured 2026-08-26 (owner, solo on the testbed, three cycles): with
                -- `dropLocal()` standing beside her the engine returns the object in ~1 s,
                -- the 8 s prune never fires and nothing leaks (cycles 1 and 3, counter
                -- steady). Walking to 94 tiles -- past the ~88 where the engine stops
                -- streaming an animal -- kept it away 32.8 s, the prune fired, and the
                -- counter went 1 -> 2 while `records` and `emitters` stayed at 1. The
                -- leak happens if and only if the prune runs.
                Client.pending[rec.id] = nil
            end
        end
        -- SWEEP ORPHAN BOGIES (defect (D), 2026-08-17). RR_Trucks has had exactly the
        -- right broom since Task 3.C -- "anything of our type that is not in a current
        -- rec.trucks pair is garbage" -- and on a connected client NOTHING EVER SWEPT
        -- WITH IT: its only caller is RR_TrainEntity.reacquire, which is dead here. So a
        -- pair orphaned by a chunk cycle (or by a pruned record, or left in the save from
        -- a previous session) stood on the rails for good, and each client accumulated
        -- its own set in its own places -- which is the shape of the ghost report.
        --
        -- On the prune's own cadence rather than per tick: it walks the whole cell animal
        -- list, and the thing it is cleaning up after happens on a chunk cycle, not on a
        -- frame.
        -- ...and NOT while we have no records at all. An empty `active` list normally
        -- means the first snapshot has not arrived yet, not that there is no locomotive
        -- -- and the sweep's rule is "any rr_truck not in a current pair is garbage", so
        -- running it in that window would delete a live pair and, on the CO-OP HOST where
        -- trucks really do replicate, take them off the other players' screens too. Same
        -- reasoning as RR_Locker refusing to act while the remembered square is unloaded:
        -- an absence of evidence is not evidence of absence.
        if #T.active > 0 and clientTicks % STALE_PRUNE_TICKS == 0
           and RR.Trucks and RR.Trucks.sweepOrphans then
            local swept = 0
            pcall(function() swept = RR.Trucks.sweepOrphans() or 0 end)
            if swept > 0 then
                print("[Railroader] swept " .. swept .. " orphan bogie(s) left by a chunk"
                      .. " cycle or an earlier session.")
            end
        end
    end
    -- NO client-side collider in MP: RR_Collider.ejectIntruders teleports zombies
    -- and the local player on this client only, which fights the server's
    -- authoritative collision (RR_ServerCollision). The server is the wall.
    --
    -- LAST, and on the TICK rather than on the render pass: the seated bodies this
    -- client does not own. The engine has just finished walking them after the train
    -- (defect (O)); this is the write that lands before the frame is drawn. See the
    -- header above pinRemoteRiders for why that ordering is the whole fix.
    mark("prune + orphan sweep")
    pinRemoteRiders()
    Client.holdRemoteDecks()          -- 5c-1
    Client.holdRemoteLocoWalkers()    -- Task 3.H W7: another player walking on her, at a stand
    mark("remote riders")
end

--------------------------------------------------------------------------
-- Per-render-frame pose computation (doc §3.2 Option A / §6.3). This pass
-- computes rec.renderPose (HUD / sound / lights / camera helper) from the
-- interpolation buffer or the driven local sim.
--------------------------------------------------------------------------
-- v1.0.2 (D1 spike fix): in-game the engine's animal sync is NOT smooth -- a
-- connected client saw the server-driven loco move in discrete jumps (one per
-- sync packet). Writing the per-frame interpolated/predicted pose to the LOCAL
-- animal object is a local-only render write: it never reaches the server, and
-- the next server packet simply refills the interpolation buffer, so the body
-- glides between authoritative positions instead of snapping. The co-op HOST
-- skips this: his server half already writes the live 60Hz pose in-process, so
-- the buffer would fight it (isServerProcess). Same reason the host keeps the
-- server-side rider pin; a connected client must pin its OWN body locally (the
-- engine does not mirror server-set positions of the local player back to the
-- owner), which is what makes the camera ride the train again.
--------------------------------------------------------------------------
-- Mirror of RR_ServerTrain.applyPose (same call set). v1.0.2 fix: the visible
-- yaw is the AnimationPlayer angle, driven ONLY by setTargetAndCurrentDirection
-- (reference RR_TrainEntity.applyPose); setForwardDirection just sets a vector
-- and is gated for AI-suppressed animals, so it never turned the model. Snapping
-- the target each frame from the (already interpolated) pose keeps the yaw glued
-- to the rails. v1.0.3e: the target is fed through Body.smoothFacing first --
-- at a crawl the heading barely moves and per-frame re-snapping re-triggers the
-- clip-less cow animation state machine (visible stutter); smoothing + deadband
-- makes the yaw glide through corners at any speed. The pose used for physics
-- (lastPose/renderPose) stays the raw spline pose.
-- Defect (N): the per-frame half of the combat shield.  On a client the locomotive's
-- IsoAnimal is built by the engine from AnimalUpdatePacket, not by us, so there is a
-- window between it appearing in the world and `apply` binding it -- and one swing
-- inside that window throws the swinger out of the game.  Named local (a Lua local
-- referenced above its definition compiles to a nil global) + pcall(f, arg), so the
-- frame allocates nothing.
-- A FROZEN WRECK IS WRITTEN ONCE, NOT SIXTY TIMES A SECOND (owner, in game 2026-08-21:
-- *"while she is derailed the FPS drop sharply; putting her back on the rails clears it
-- instantly"* -- and, decisively, *"switching the trucks off may have reduced it"*).
--
-- Five client knobs were switched off one at a time and none of them was it -- the wall,
-- the trucks, the zombie eject, the lights, the rider pin. Neither log floods: 395 lines
-- across six derailed minutes. The cost prints nothing, which is why it took a read of
-- the engine to name.
--
-- `IsoGameCharacter.setTargetAndCurrentDirection` does two things at once:
--
--     setForwardDirection(dx, dy)                      -- the exact float vector
--       -> setForwardIsoDirection(IsoDirections.fromAngle(dx, dy))   -- ...and an 8-WAY ENUM
--
-- On the rails the heading is one of those eight exactly, the two agree, and the animator
-- settles. A WRECK is yawed by DERAIL_YAW_DEG (22 deg), which is not one of the eight --
-- so the pair never agrees, and `postUpdateAnimating` re-derives it every frame:
-- `updateForwardDirection` -> `shouldBeTurning` -> `getAbsoluteExcessTwist`, the action
-- context asks for a `turning*` state, and our cow-cloned animal has no such clip. The
-- server log shows the tail of it -- `AnimState not found: turning180`, `Anim Clip not
-- found: Cow_Idle01` -- printed on state entry, while the work goes on silently in
-- between. And it scales with how many of our entities are held at that angle, which is
-- exactly why removing two of the three (the trucks) took some of it away.
--
-- THE FIX CHANGES NOTHING ABOUT THE LOOK. A wreck's heading is frozen by definition, so
-- writing it once is all it ever needed; the per-frame write exists for a MOVING
-- locomotive (the smoothing, and defect (E)'s seed, which has to keep trying until the
-- animation player exists). So: while derailed, write the direction only when it actually
-- changes. The latch clears the moment she is re-railed, so nothing about the live path
-- moves.
--
-- `WRECK_FACING_ONCE = false` restores the old per-frame write, which is what makes this
-- an A/B rather than a hope.
Client.WRECK_FACING_ONCE = true

-- faceChanged(holder, dx, dy): has the drawn heading actually moved? Compared against
-- what we last WROTE, not against the pose, so a frozen wreck answers false for ever.
local function faceChanged(holder, dx, dy)
    local ox, oy = holder._wroteDirX, holder._wroteDirY
    if ox == nil then return true end
    return math.abs(ox - dx) > 1e-6 or math.abs(oy - dy) > 1e-6
end

local function markFace(holder, dx, dy)
    holder._wroteDirX, holder._wroteDirY = dx, dy
end

--------------------------------------------------------------------------
-- ...AND THE SEED IS NOT ENOUGH, BECAUSE THE ENGINE WRITES THE FACING TOO -- EVERY
-- FRAME, AND ONLY WHILE SHE IS STANDING STILL (owner, 2026-08-21: *"the carbody sits at
-- an angle to the rails -- always the SAME angle -- while the bogies stand on them
-- correctly; it happens to a PARKED locomotive, and if you drive her the wrong angle
-- holds until the first curve and then corrects itself"*).
--
-- Defect (E) above made the seeding snap persist until it could land. That was right and
-- it is not the whole rule, because it is still ONE write per bind, and after it the
-- deadband in Body.smoothFacing keeps quiet until the heading moves 0.17 deg -- which on
-- a straight, and at a stand, is never. "Until the first curve" is that deadband opening,
-- said in the owner's words.
--
-- What writes the angle in between is the engine:
--
--     IsoPlayer.updateRemotePlayer:6890-6896
--         if (!this.isPlayerMoving || ...) {
--             this.DirectionFromVector(this.networkAi.direction);
--             this.setForwardDirection(this.networkAi.direction);
--
-- reached by every animal on a client (IsoPlayer:2033-2038 forces `remote = true`), where
-- `isPlayerMoving` means "further than 0.2 tiles from the network target". MOVING, that
-- branch never runs and our per-frame writes stand. PARKED, it runs every frame, and
-- `postUpdateAnimating` then re-targets the AnimationPlayer from that vector -- so the
-- yaw a player is looking at is `networkAi.direction`, i.e. the SERVER animal's own
-- forward direction (NetworkPlayerAI:152), not what this client last wrote.
--
-- Hence two more reasons to write, beside `changed`:
--
--   (1) THE OBJECT IS NOT THE ONE WE WROTE TO. `_faceAnimal` remembers the handle. The
--       re-bind path at the top of this file already clears the seed by hand -- this
--       makes it true of every path, including any the next engine build invents, and of
--       every unit rather than only the head. A fresh object also means a fresh
--       AnimationPlayer, pooled and reset to angle 0 (AnimationPlayer.onReleased), which
--       is precisely the "always the same angle" of the report: zero radians.
--   (2) TWICE A SECOND, THE MODEL IS ASKED WHERE IT IS ACTUALLY POINTING and told again
--       if it disagrees. `getAnimAngle` is the AnimationPlayer's own angle
--       (IsoGameCharacter:2998) -- the drawn yaw, not `getDirectionAngle`'s vector, and
--       the difference between those two is the difference between measuring the model
--       and measuring our own bookkeeping. The same rule RR.ParkedWall.report already
--       lives by, and `hitReport` had to learn.
--
-- IT DOES NOT REINSTATE THE STUTTER THE DEADBAND EXISTS FOR: this writes when the model
-- is WRONG, which on a healthy locomotive is never, and the trucks have written this same
-- call unconditionally every frame since 3.C with no stutter reported.
--
-- `FACING_CHECK_FRAMES = 0` disables the heartbeat (leaving the identity half), which is
-- what makes this an A/B rather than a hope.
--------------------------------------------------------------------------
Client.FACING_CHECK_FRAMES = 30      -- render frames between correctness checks
Client.FACING_TOLERANCE    = 2.0     -- deg: further than this and the model is re-told
Client.facingFixes         = 0       -- how often the check has had to correct a model

local function readAnimDeg(a) return a:getAnimAngle() end
local function readDirDeg(a) return a:getDirectionAngle() end

-- faceDrift(a, dx, dy) -> degrees the DRAWN model is away from the heading we mean, or
-- nil when it cannot be read.
local function faceDrift(a, dx, dy)
    if not (a and RR.Body and RR.Body.facingOffDeg) then return nil end
    local ok, deg = pcall(readAnimDeg, a)
    if not ok then return nil end
    return RR.Body.facingOffDeg(deg, dx, dy)
end

-- faceStale(holder, a, dx, dy) -> true when the model has drifted off what we wrote.
local function faceStale(holder, a, dx, dy)
    local every = Client.FACING_CHECK_FRAMES or 0
    if every <= 0 then return false end
    holder._faceCheck = (holder._faceCheck or 0) + 1
    if holder._faceCheck < every then return false end
    holder._faceCheck = 0
    local off = faceDrift(a, dx, dy)
    holder._faceOff = off
    if off and off > (Client.FACING_TOLERANCE or 2.0) then
        Client.facingFixes = (Client.facingFixes or 0) + 1
        -- SAID OUT LOUD, and throttled. A report arrives as a console.txt, and the lesson
        -- of the start-attempt incident (2026-08-10) is that the arithmetic has to be
        -- where the person who saw it is -- a silent counter is a number nobody knows to
        -- ask for. The first few name the mechanism; a writer fighting us twice a second
        -- would otherwise fill the log. The counter itself never throttles, and
        -- facingReport prints it.
        local n = Client.facingFixes
        if n <= 5 or n % 120 == 0 then
            print(string.format("[Railroader] the drawn heading did not stick -- the model"
                  .. " reads %.2f deg off the rails; re-writing it (fix #%d).", off, n))
        end
        return true
    end
    return false
end

-- faceRebound(holder, a) -> true the first time a DIFFERENT animal object turns up under
-- a holder. The seed has to be re-earned with it: the new object has no animation player
-- yet, so the write that turns the model cannot land on the frame it appears.
local function faceRebound(holder, a)
    if holder._faceAnimal == a then return false end
    holder._faceAnimal   = a
    holder._facingLanded = nil
    holder._wroteDirX, holder._wroteDirY = nil, nil
    holder._faceCheck    = 0
    return true
end

local function setShootableOff(a) a:setShootable(false) end

--------------------------------------------------------------------------
-- writeBodyForce(a, x, y, z): put one of our animals where we drew it, the way
-- vanilla puts a body that is being CARRIED.
--
-- MP BETA DEFECT (V), 2026-08-22 -- THE JUDDER, MEASURED AT LAST. This used to be
-- three bare `setX/setY/setZ` calls, and `RR.MPClient.report()` had been printing
-- the consequence since 2026-08-19 without anyone reading it:
--
--     engine vs interpolation: worst drift between writes=18.746 tiles
--                              gap to authority worst=10.90 (teleports at 10)
--
-- `drift` is how far the ENGINE moved the body between two of our writes. On a
-- static one-bone model with no root motion it must be 0.000. Eighteen tiles means
-- two writers on one body: our pose, every rendered frame, and the engine's own
-- animal replication -- every animal on a client is forced through
-- `updateRemotePlayer` (IsoPlayer.java:2033-2038), which walks it toward the last
-- AnimalUpdatePacket position and TELEPORTS it past ten tiles
-- (NetworkPlayerAI.java:470). The worst gap reached 10.90, so the teleport was
-- firing.
--
-- WHY setForce AND NOT setX: `setForceX/setForceY` is
-- `setX + setNextX + setLastX + setScriptNextX` (IsoMovingObject.java:458-486).
-- A bare `setX` leaves `lastX` and `nextX` behind, which hands the engine's own
-- movement resolution a phantom step to undo -- and undoing it is exactly the
-- drift above.
--
-- THE FIX WAS ALREADY IN THIS FILE, FOR A DIFFERENT OBJECT. Defect (O) diagnosed
-- precisely this in August and cured the RIDER (`writeSeatForce`, whose comment
-- says all of the above), then left the locomotive on `setX` -- although she is
-- the same class of object going down the same engine path. One diagnosis, two
-- patients, one treated.
--
-- AND IT IS WHY THE BODY AND THE BOGIES SHOOK INDEPENDENTLY (owner's words). The
-- carbody is a REPLICATED animal, so the engine had a network target to drag her
-- to; the trucks are built locally by whoever draws them and are on no wire at all,
-- so they followed our pose faithfully. Two objects, one write, only one of them
-- being fought over.
--
-- Knob: RR.MPClient.FORCE_POSE = false restores the bare setX for an A/B, and the
-- proof is a number rather than a screenshot -- `worst drift between writes` must
-- fall to ~0.000 with it on.
--------------------------------------------------------------------------
local function writeBodyForce(a, x, y, z)
    a:setForceX(x); a:setForceY(y); a:setZ(z)
end

local function writeBodyPlain(a, x, y, z)
    a:setX(x); a:setY(y); a:setZ(z)
end

function Client.writeBody(a, x, y, z)
    local w = Client.FORCE_POSE and writeBodyForce or writeBodyPlain
    pcall(w, a, x, y, z)
end

local function poseOneUnit(rec, u, pose, holder)
    local a = u and u.animal
    if not (a and pose) then return end
    pcall(setShootableOff, a)
    Client.writeBody(a, pose.x, pose.y, pose.z)
    if RR.Body and RR.Body.smoothFacing then
        local sx, sy, changed = RR.Body.smoothFacing(holder, pose.dirX or 0, pose.dirY or 0, frameDt)
        -- THE FIRST SNAP HAS TO LAND, AND IT USED TO BE ALLOWED TO MISS (MP beta
        -- 2026-08-17, defect (E): the carbody stands at an angle to the rails on every
        -- client load and only straightens after she has been driven through one corner).
        --
        -- `setTargetAndCurrentDirection` turns the visible model only
        -- `if (this.hasAnimationPlayer())` (IsoGameCharacter.java:2957-2962); without one
        -- it sets the direction VECTOR and the model keeps whatever angle it had. On a
        -- client the locomotive's IsoAnimal is built by AnimalUpdatePacket and its
        -- animation player does not exist in the same instant, so the seeding snap --
        -- smoothFacing's one and only `changed = true` -- was dropped on the floor.
        -- After that, on a straight, the smoothed heading never moves past
        -- FACING_DEADBAND, `changed` stays false for ever, and nothing writes the angle
        -- again until the first corner. Which is the report, word for word.
        --
        -- THE TRUCKS CORROBORATE IT AND ARE WHY THIS WAS FINDABLE: RR_Trucks writes the
        -- same call EVERY frame, unconditionally (:354), so they self-heal on the frame
        -- after the animation player appears. The evening saw exactly that -- bogies
        -- reading +0.00 deg against a body that was visibly skewed.
        --
        -- So the deadband is kept (it exists because re-snapping at a crawl re-triggers
        -- the animation state machine and reads as stutter -- see Body.smoothFacing) and
        -- the SEED is made to persist instead: assert every frame until the write can
        -- actually reach the model, then hand over to the deadband. The witness is the
        -- guard itself, so this is verified rather than hoped -- and it costs a handful of
        -- extra calls once per bind, at spawn, never during the crawl the deadband is for.
        -- A derailed record's heading is frozen: write it once and stop. See the note by
        -- WRECK_FACING_ONCE -- a non-iso angle rewritten every frame keeps the engine's
        -- turning state machine awake on a model that has no turning clip.
        --
        -- ...and before any of that: is this even the object we wrote to last time? A
        -- chunk cycle replaces it, and every branch below reasons about state that
        -- belongs to the OLD one. See the note by FACING_CHECK_FRAMES.
        local rebound = faceRebound(holder, a)
        if rec and rec.derailed and Client.WRECK_FACING_ONCE then
            -- A wreck's heading never changes, so `faceChanged` is false for ever -- which
            -- means a wreck that streams back as a fresh object would NEVER be turned, and
            -- unlike a live locomotive it has no curve to heal on. `rebound` is that case.
            if rebound or faceChanged(holder, sx, sy) or faceStale(holder, a, sx, sy) then
                pcall(function() a:setTargetAndCurrentDirection(sx, sy) end)
                markFace(holder, sx, sy)
            end
        elseif holder._facingLanded then
            if changed or faceStale(holder, a, sx, sy) then
                pcall(function() a:setTargetAndCurrentDirection(sx, sy) end)
                markFace(holder, sx, sy)
            end
        else
            pcall(function() a:setTargetAndCurrentDirection(sx, sy) end)
            markFace(holder, sx, sy)
            local ready = false
            pcall(function() ready = a:hasAnimationPlayer() end)
            if ready then holder._facingLanded = true end
        end
    else
        pcall(function() a:setTargetAndCurrentDirection(pose.dirX or 0, pose.dirY or 0) end)
    end
end

--------------------------------------------------------------------------
-- M2: pose the whole consist from the head's render pose.
--
-- The head is drawn exactly where the interpolator / predictor / rollback bridge
-- put it -- untouched, so a single-unit train renders as it did before. Each
-- trailing unit is re-sampled from the SAME route at `pose.d - offset`, which is
-- why splinePose stamps the distance onto the pose it returns.
--
-- When the pose came from the world-space fallback (no route match, e._posFallback)
-- there is no distance to offset from, so the units are laid out behind the head
-- along its heading. That is a straight line where the rails may curve -- visibly
-- wrong on a 45deg node, and deliberately preferred to the alternatives: dropping
-- the cars, or leaving them piled on the locomotive. It only happens when the
-- client has already lost the route, which is the condition the whole record is
-- degraded in.
--------------------------------------------------------------------------
local function applyPoseLocal(rec, pose)
    if not (rec and pose) then return end
    -- The head keeps its smoothing state on the RECORD, not on unit 1: this
    -- function is also reached for records built before a composition packet
    -- arrived, and the facing filter must not restart when the list appears.
    -- The stand-in unit is CACHED rather than built here -- this runs on every
    -- rendered frame, and a table per frame is the v1.0.1 per-frame-closure rule
    -- in a different coat.
    local h = rec.units and RR.Consist.refIndex(rec.units)
    local head = rec.units and rec.units[h]
    if not head then
        rec._headStandIn = rec._headStandIn or {}
        rec._headStandIn.animal = rec.animal
        head = rec._headStandIn
    end
    poseOneUnit(rec, head, pose, rec)
    -- What this client last wrote for the head. Read back at the top of the next
    -- render pass: the difference is what the ENGINE did to the body in between --
    -- one tick of its own remote-animal reconstruction (walk, pathfind or teleport,
    -- IsoPlayer.java:2033-2038 forces `remote = true` on every animal on a client).
    -- For a clip-less model that difference should be ~0; anything else means the
    -- reconstruction is fighting the interpolation, which is what a judder IS.
    rec._pinX, rec._pinY, rec._pinZ = pose.x, pose.y, pose.z
    -- THE CARS ARE NOT POSED HERE ANY MORE (step 4a, audit E3/E4). This function used to re-sample
    -- every other unit at `pose.d - offset` and write it RIGID -- no trucks, no couplers, no
    -- ConsistPose, `f` read by nobody. They are drawn by the render pass through RR_Cars.draw,
    -- the one drawing rule singleplayer uses (rigid poses as `u.rigid`, drawn poses as `u.pose`,
    -- the parts, the fade), with `drawCarBody` below as this process's way to write a body.
end

-- drawCarBody(rec, u, p, flip, z): RR_Cars.draw's writer on a connected client -- the car's
-- body goes through the same poseOneUnit as hers (setForce, the facing seed and its deadband,
-- the three reasons to write a facing), with the `f` flag turning only the FACING: every pose
-- is in the route frame. The table is reused per unit (no allocation per frame).
local function drawCarBody(rec, u, p, flip, z)
    local dp = u._drawPose or {}
    u._drawPose = dp
    dp.x, dp.y, dp.z, dp.d = p.x, p.y, z or p.z or 0, p.d
    if flip then dp.dirX, dp.dirY = -(p.dirX or 0), -(p.dirY or 0)
    else dp.dirX, dp.dirY = p.dirX, p.dirY end
    poseOneUnit(rec, u, dp, u)
end

--------------------------------------------------------------------------
-- v1.0.2 (wall fix): the server ejects REMOTE players/zombies, but the engine
-- does not mirror server-set positions of the LOCAL player back to its own
-- screen (the same authority split that forced the local seat pin) -- so on a
-- connected client the owner walked straight through a parked loco. Every render
-- frame we eject the LOCAL player from any hull they are NOT seated on, with the
-- same nearest-edge math the server uses (RR_ServerCollision.ejectTarget).
-- v1.0.2 anti-twitch: a pure per-frame teleport fought the walk input and made
-- the owner convulse at the wall. While inside the hull we now freeze the walk
-- input (setBlockMovement, exactly what a vanilla car seat does) and push out;
-- the freeze is held while movement keys stay down (hard cap 0.8 s so an "away"
-- key always escapes), then released a few frames after the keys stop. The
-- server-side player teleport was removed: it wrote the same player to a second
-- edge point (offset by one RTT) and was the real convulsion source.
--------------------------------------------------------------------------
-- THE INPUT FREEZE IS GONE, AND THE CLAMP RUNS FROM OnTick (owner, in game 2026-09-22: *"the
-- character gets stuck beside the hull and cannot move for a while -- it looks like a bug"*).
-- The freeze above was the v1.0.2 answer to a clamp written from the RENDER pass, which the
-- engine draws a frame late (renderInternal runs BEFORE OnRenderTick, GameWindow:712-717 --
-- defect (O)'s lesson), so the position fought the walk. It was released on keys-up or after 30
-- frames of pushing -- and a player still inside the box on the next frame was frozen again,
-- i.e. half-second stalls in a row while he walked along the flank. 4b grew the box from her
-- hull to the whole train, which is when it became a thing everyone met. The cure is the one
-- singleplayer has used since v1.0.2 (RR_Collider): clamp from OnTick, the last word before the
-- draw, with the target ON the test line, and never touch the input -- walking into the hull
-- then plays the walk on the spot, as at a vanilla wall, and sliding along it just works.
-- The render pass only REMEMBERS the pose it drew each train at (rec._ejectPose); the tick
-- clamps against that, so the box is where the player sees the train (see clampLocalPlayer).

-- v1.0.8 (SP v1.0.2 EJECT_PAD): the wall stands EJECT_PAD outside the raw hull for
-- BOTH the containment test and the clamp target, so a body's centre lands against
-- the plating, not half-sunk into it (the intruder's own radius).
Client.EJECT_PAD = 0.30

-- EJECT_LOCAL_PLAYER: the keep-out that holds YOU out of the hull. A knob because it is
-- the one per-frame thing that writes the player's own position, and therefore the one
-- that can make WALKING feel like lag while the frame rate is untouched (owner, in game
-- 2026-08-21: *"it is not the FPS -- that stays 55-60 -- the picture judders when the
-- character moves, and only while she is derailed"*).
--
-- Why a wreck and not a parked locomotive: the box follows the POSE, and a wreck's pose is
-- shoved 1.5 tiles sideways and yawed, so it lands on the ground beside the track -- the
-- ground people actually walk on. On the rails the same box sits over the rails.
--
-- And it does not merely clamp: it calls setBlockMovement(true), which is released only
-- once the movement keys are UP for three frames (see the release below). So while you
-- hold a direction inside the box, every frame blocks and re-writes your position. That is
-- the judder, and it is invisible to the frame counter.
Client.EJECT_LOCAL_PLAYER = true

--------------------------------------------------------------------------
-- trainEjectAt(rec, pose, size, x, y) -> nx, ny   (nil when outside every unit)
--
-- THE KEEP-OUT FOR THE WHOLE TRAIN, IN THE FRAME IT IS DRAWN IN (step 4b, audit E6). Until 4b
-- both clamps on this machine -- the local player and the zombies it owns -- were
-- RR_Body.ejectTarget over HER hull alone, so a player walked through a car on his own screen.
-- The rule is now singleplayer's RR_Body.trainEject: every unit, the passable joint with it.
--
-- WHY HER POSE IS HANDED IN rather than read. trainEject asks RR_Body.trainPose, which answers
-- her from rec.lastPose -- on this client the LOGIC pose (the prediction, or the newest
-- snapshot) -- while a car's u.rigid is written by RR_Cars.draw off the RENDER pose's mileage
-- (the 4a lesson: "her reference is the render pose"). On a moving train the two frames stand
-- tiles apart, so her box would be clamped where she is not drawn and would overlap her own
-- first car. The render pass owns `pose`; for the length of one call she answers from it, and
-- lastPose is put back whatever happens (pcall with arguments: no closure per frame).
--------------------------------------------------------------------------
local function trainEjectAt(rec, pose, size, x, y)
    local saved = rec.lastPose
    rec.lastPose = pose
    local ok, nx, ny = pcall(RR.Body.trainEject, rec, size, x, y, Client.EJECT_PAD)
    rec.lastPose = saved
    if ok then return nx, ny end
    return nil
end

-- THE KEEP-OUT IS CULLED BY REACH FIRST (2026-11-04, the per-frame toll). This runs every tick for
-- every train and standing cut the render pass drew, and RR_Body.trainEject walks every unit of the
-- record with its joint ends (each asking every record's ends) -- for a yard of cuts, every cut, every
-- tick, wherever the player stood. A player further than the record's reach (+ the pad, + a tile) from
-- its pose is outside every unit's box by construction, so he is skipped before anything is measured,
-- as the zombie eject below already does. Knob Client.EJECT_PLAYER_CULL = false -> no cull, as before.
Client.EJECT_PLAYER_CULL = true
Client.ejectPlayerSkips = 0
Client._sizeOf = function(a) return a:getAnimalSize() end
local function ejectLocalPlayer(rec, pose)
    if Client.EJECT_LOCAL_PLAYER == false then return end
    local p = getPlayer()
    if not (p and pose) then return end
    local size = 0.7
    if rec.animal then
        local okS, s = pcall(Client._sizeOf, rec.animal)
        if okS and s then size = s end
    end
    if Client.EJECT_PLAYER_CULL ~= false and RR.Body and RR.Body.trainReach and pose.x and pose.y then
        local okR, reach = pcall(RR.Body.trainReach, rec, size)
        if okR and type(reach) == "number" then
            local lim = reach + (Client.EJECT_PAD or 0) + 1
            local dx, dy = p:getX() - pose.x, p:getY() - pose.y
            if dx * dx + dy * dy > lim * lim then
                Client.ejectPlayerSkips = Client.ejectPlayerSkips + 1
                return
            end
        end
    end
    -- The clamp arithmetic is RR_Body's (2026-08-17): it used to be inline here, and inline
    -- in three other files. Since 4b it is the TRAIN's (trainEjectAt, above) -- for a bare
    -- locomotive exactly the old ejectTarget: the pad, the LAT_BIAS handling, the zero margin.
    -- 5c-1: a man on a car's deck (or climbing in or out) is IN it -- singleplayer's RR_Collider
    -- asks the same exemption
    local Cl = RR.CarInteriorClient
    if Cl and Cl.exempt and Cl.exempt(p) then return end
    -- ...and a man on HER walkway, ladders and landings (Task 3.H W7; MP testbed 2026-11-03: "I cannot
    -- climb any of her ladders -- he stops as at the hull"): singleplayer's RR_Collider has asked
    -- RR_LocoWalkClient.exempt since W2, this clamp never did -- her bbox is exactly where he stands,
    -- so it pushed him off the bottom rung every tick
    local LWc = RR.LocoWalkClient
    if LWc and LWc.exempt and LWc.exempt(p) then return end
    local nx, ny = trainEjectAt(rec, pose, size, p:getX(), p:getY())
    if not nx then return end
    if (pose.z or 0) ~= nil and math.abs(p:getZ() - (pose.z or 0)) >= 1 then return end
    -- No input freeze (2026-09-22, see the note above EJECT_PAD): the clamp is written from
    -- OnTick, so nothing moves the body between it and the draw.
    -- Clamp ONTO the test boundary (margin 0, see RR_Body.ejectTarget): with target
    -- == test there is no dead band for the walk to creep through between frames --
    -- the player stops like a vanilla wall. (The old +0.15 was the SP v1.0.1 jitter.)
    -- run 4 #9: the instrument -- a keep-out move near a caboose's stair is named (RR_CarInteriorClient)
    if Cl and Cl.noteClamp then pcall(Cl.noteClamp, rec, p:getX(), p:getY(), nx, ny) end
    pcall(function() p:setX(nx); p:setY(ny) end)
    pcall(function() p:setNextX(nx); p:setNextY(ny) end)
    -- v1.0.8 (SP EJECT_SYNC_LAST): re-stamp where the player came FROM so nothing
    -- rolls back to a position inside the hull.
    pcall(function() p:setLastX(nx); p:setLastY(ny) end)
end

--------------------------------------------------------------------------
-- ejectOwnedZombies(rec, pose) -- THE WALL FOR ZOMBIES, ON THE MACHINE THAT ACTUALLY
-- OWNS THEM.  (MP beta 2026-08-17, defect (C): "zombies walked into a parked cab and
-- ate the driver". In singleplayer he is unreachable; the keep-out sweep pushes
-- everything out of the hull.)
--
-- WHY THE SERVER'S SWEEP COULD NOT DO IT, and the guess in the report was backwards.
-- The suspicion was "the clamp is client-side and the zombies are server-side". It is
-- the other way round, and that inversion is the whole defect:
--
--   * the clamp WAS server-side -- RR_ServerCollision.ejectZombies, setX/setY/
--     setNextX/setLastX on every body inside the footprint, every sim tick;
--   * the ZOMBIES are simulated by a CLIENT. NetworkZombieManager.moveZombie hands
--     each zombie to the nearest relevant connection (`zombie.setOwner(to)`,
--     NetworkZombieManager.java:181-189) and that client runs its AI;
--   * and the server then takes that client's word for where it is. Its own
--     unpacker checks `zombie.getOwner() != connection -> return`
--     (NetworkZombiePacker.java:71-75) and otherwise applies the packet WHOLESALE:
--     `zombie.setLastX(zombie.setNextX(zombie.setX(this.packet.realX)))` (:221-223).
--
-- So the server's clamp was being erased several times a second by the owning client,
-- and the server has no way to argue: the ONLY channel it has to the owner about a
-- zombie is ZombieControlPacket, which carries a target id and nothing else -- no
-- position (zombie/network/packets/character/ZombieControlPacket.java). A server
-- cannot move a zombie a client owns. That is the engine's authority model, not a bug
-- in it.
--
-- The owning client, however, IS authoritative: whatever it writes is what the server
-- accepts. So the wall goes here. It is not fighting the engine, it is standing where
-- the engine says the truth lives.
--
-- AND THE OWNER IS USUALLY THE DRIVER HIMSELF -- ownership follows the nearest
-- relevant player, so the man in the cab is generally simulating the zombie that
-- kills him, on a machine whose singleplayer keep-out (RR_Collider) is switched off
-- (RR_TrainEntity.onTick returns on its ninth line for a connected client). Every
-- client runs this for its own share; between them they cover the whole crowd.
--
-- WHAT IT DELIBERATELY DOES NOT DO:
--   * it does not touch a zombie this client does NOT own. Writing one would be
--     undone by its owner's next packet -- exactly the failure being fixed -- and on
--     this screen it would read as a stutter. `isRemoteZombie()` is the engine's own
--     name for it (`authOwner == null`, IsoZombie.java:614-616).
--   * it does not kill anything. The crush is the server's, is authoritative, and
--     already works (a horde was ridden down on the beta evening). This is the wall
--     that stands when she is parked or creeping -- the case the crush is inert for.
--   * it does not touch the local player: ejectLocalPlayer above owns him, and
--     the server owns the other clients' players through its segment wall.
--------------------------------------------------------------------------
Client.ejectZombies = true      -- console knob: RR.MPClient.ejectZombies = false

local zombieProbe = nil         -- nil = untried, true/false = does isRemoteZombie exist
local ejectedLast = 0           -- how many were clamped on the last pass (report())

-- ownedByMe(z): true when THIS client simulates this zombie, i.e. our write sticks.
-- Probed ONCE and loudly, then cached: a per-frame pcall over a whole zombie list is
-- the allocation pattern v1.0.1 went through the tree deleting. If the method is not
-- reachable from Lua we fall back to clamping EVERYTHING, which is exactly today's
-- behaviour for the ones we do not own (harmless, just wasted) and correct for the
-- ones we do -- the safe direction to fail in.
local function ownedByMe(z)
    if zombieProbe == false then return true end
    if zombieProbe == nil then
        local remote
        local ok = pcall(function() remote = z:isRemoteZombie() end)
        zombieProbe = (ok and remote ~= nil) and true or false
        if not zombieProbe then
            print("[Railroader] zombie keep-out: isRemoteZombie() is not reachable from Lua"
                  .. " -- clamping every zombie in the hull instead of only the ones this"
                  .. " client owns (correct, but the others' owners will overrule us).")
            return true
        end
    end
    local remote = true
    pcall(function() remote = z:isRemoteZombie() end)
    return not remote
end
-- 5d: RR_CarBoarders moves only the zombies this client owns -- the one ownership test, not a copy
Client.ownedByMe = ownedByMe

-- THE ZOMBIE LIST IS READ ONCE A FRAME, AND A FAR ZOMBIE COSTS THREE GETTERS (run 4 #12, 2026-10-22: the
-- client profiler's first finding -- `render/zombie eject` 9.9 ms of EVERY frame standing at the depot in a
-- crowd, and the same walk again per standing cut; the server's own 2026-09-28 defect, met on the client).
-- Every zombie paid five pcall closures, the boarders' claim and the ownership test BEFORE any distance
-- test. Now: one walk per render frame (direct calls, one pcall round the walk; a stub that cannot answer
-- falls back to the careful per-zombie path) into a reused array of positions, shared by every train and
-- cut drawn this frame; each record culls that array by its reach circle in plain arithmetic, and only a
-- zombie inside it is asked who owns it and where it goes.
local zCache, zCacheN, zCacheFrame, zCacheBuilt = {}, 0, 0, -1
local function zFast(zlist, n, out)
    local k = 0
    for i = 0, n - 1 do
        local z = zlist:get(i)
        if z and not z:isDead() then
            k = k + 1
            local r = out[k]
            if not r then r = {}; out[k] = r end
            r.z, r.x, r.y, r.zz = z, z:getX(), z:getY(), z:getZ()
        end
    end
    return k
end
local function zCareful(zlist, n, out)
    local k = 0
    for i = 0, n - 1 do
        local z
        pcall(function() z = zlist:get(i) end)
        if z then
            local dead = true
            pcall(function() dead = z:isDead() end)
            if not dead then
                local zx, zy, zz
                if pcall(function() zx, zy, zz = z:getX(), z:getY(), z:getZ() end) and zx then
                    k = k + 1
                    local r = out[k]
                    if not r then r = {}; out[k] = r end
                    r.z, r.x, r.y, r.zz = z, zx, zy, zz or 0
                end
            end
        end
    end
    return k
end
local function zombieList(cell) return cell:getZombieList() end
local function listSize(l) return l:size() end
local function zombiesThisFrame()
    if zCacheBuilt == zCacheFrame then return zCache, zCacheN end
    zCacheBuilt = zCacheFrame
    for i = zCacheN, 1, -1 do zCache[i].z = nil end
    zCacheN = 0
    local cell = getCell()
    local okL, zlist = pcall(zombieList, cell)
    if not (okL and zlist) then return zCache, 0 end
    local okN, n = pcall(listSize, zlist)
    if not (okN and n) then return zCache, 0 end
    local ok, k = pcall(zFast, zlist, n, zCache)
    if not ok then
        for i = #zCache, 1, -1 do zCache[i].z = nil end
        k = zCareful(zlist, n, zCache)
    end
    zCacheN = k
    return zCache, k
end
local function animalSize(a) return a:getAnimalSize() end
local function writeZombie(z, nx, ny)
    z:setX(nx);     z:setY(ny)
    z:setNextX(nx); z:setNextY(ny)   -- kill the pending step
    z:setLastX(nx); z:setLastY(ny)   -- nothing rolls back inside
end
local ejectHits = {}
-- THE SAME CULLS AS SINGLEPLAYER'S CLAMP (RR_Collider, 2026-10-27). The owner's MP run at a 4x
-- population (2026-10-27): `render/zombie eject` 23-104 ms of EVERY render frame. The reach circle
-- is centred on the record's origin with the whole train's length for a radius, so in a crowd
-- dozens of zombies paid claims() + ownedByMe + trainEject, whose end units walk every record. Now:
-- a record no local player is near is skipped (this client owns only zombies near its player), a
-- zombie must be inside one UNIT's own circle before any call, and the sweep runs under the
-- end-units' memo (RR_Body.sweepBegin/End). Client.EJECT_CULL = false -> the old loop.
Client.EJECT_CULL = true
Client.EJECT_FAR_WINDOW = 80
Client.ejectFarSkips = 0
local euX, euY, euR2 = {}, {}, {}
local function ejectOwnedZombies(rec, pose)
    if not (Client.ejectZombies and pose and RR.Body and RR.Body.trainEject) then return end
    local size = 0.7
    if rec.animal then
        local okS, s = pcall(animalSize, rec.animal)
        if okS and s then size = s end
    end
    local reach = RR.Body.trainReach(rec, size) + (Client.EJECT_PAD or 0) + 1
    local reach2 = reach * reach
    local px, py, pz = pose.x, pose.y, pose.z or 0
    local cull = Client.EJECT_CULL ~= false
    if cull then
        local me = getPlayer and getPlayer() or nil
        if me then
            local okX, mx = pcall(me.getX, me)
            local okY, my = pcall(me.getY, me)
            if okX and okY and mx and my then
                local lim = reach + (Client.EJECT_FAR_WINDOW or 80)
                local dx, dy = mx - px, my - py
                if dx * dx + dy * dy > lim * lim then
                    Client.ejectFarSkips = Client.ejectFarSkips + 1
                    return
                end
            end
        end
    end
    local nU = 0
    if cull and RR.Body.trainUnits and RR.Body.trainPose and RR.Body.trainGauge then
        local saved = rec.lastPose
        rec.lastPose = pose
        local okU = pcall(function()
            local pad = Client.EJECT_PAD or 0
            for i = 1, RR.Body.trainUnits(rec) do
                local pu = RR.Body.trainPose(rec, i)
                local gu = RR.Body.trainGauge(rec, i, size)
                if pu and gu then
                    nU = nU + 1
                    local r = math.sqrt(gu.hl * gu.hl + gu.wl * gu.wl) + pad + 1.5
                    euX[nU], euY[nU], euR2[nU] = pu.x, pu.y, r * r
                end
            end
        end)
        rec.lastPose = saved
        if not okU then nU = 0 end
    end
    local list, n = zombiesThisFrame()
    local hits, nh = ejectHits, 0
    local memo = cull and RR.Body.sweepBegin and RR.Body.sweepEnd
    if memo then RR.Body.sweepBegin() end
    local okW = pcall(function()
    for i = 1, n do
        local r = list[i]
        local ddx, ddy = r.x - px, r.y - py
        if ddx * ddx + ddy * ddy <= reach2 and math.abs(r.zz - pz) < 1 then
            local near = (nU == 0)
            for k = 1, nU do
                local ux, uy = r.x - euX[k], r.y - euY[k]
                if ux * ux + uy * uy <= euR2[k] then near = true; break end
            end
            if near then
            local z = r.z
            local carHeld = RR.CarBoarders and RR.CarBoarders.claims and RR.CarBoarders.claims(z)
            if not carHeld and ownedByMe(z) then
                local nx, ny = trainEjectAt(rec, pose, size, r.x, r.y)   -- every unit (4b, E6)
                if nx then
                    nh = nh + 1
                    local h = hits[nh]
                    if not h then h = {}; hits[nh] = h end
                    h.z, h.nx, h.ny = z, nx, ny
                end
            end
            end
        end
    end
    end)
    if memo then RR.Body.sweepEnd() end
    if not okW then nh = 0 end
    ejectedLast = nh
    for k = 1, nh do
        local h = hits[k]
        pcall(writeZombie, h.z, h.nx, h.ny)
        h.z = nil
    end
end


--------------------------------------------------------------------------
-- report(): the netcode's own instrument, which it did not have on the beta evening
-- and should have. Two things it must answer, because both cost real time on
-- 2026-08-17:
--   * IS THE ZOMBIE WALL UP, and is the ownership test even working -- the fix for
--     (C) is invisible when it works, so "nothing is eating me" and "the sweep never
--     ran" look identical from a chair.
--   * WHAT IS THE PREDICTION DOING -- 468 rollbacks at a constant errD of -5,556
--     tiles were the most informative thing in the whole evening's logs, and finding
--     them meant reading 3,071 lines afterwards. The counter is live now.
--   RR.MPClient.report()
--------------------------------------------------------------------------
--------------------------------------------------------------------------
-- facingReport(): WHICH WAY IS SHE POINTING, AND WHO SAID SO.
--
-- Owner, 2026-08-21: *"the body is turned the wrong way, though at the very start it was
-- right -- look at the logs, when and why did it happen?"* Nothing in the mod logs the
-- body's heading, so the logs could not answer it, and neither could anybody reading
-- them. `RR.Trucks.report()` narrowed it by half in one line -- both bogies read +0.00
-- deg against the body, so the whole FRAME is rotated rather than the trucks having
-- slipped -- and then ran out of numbers.
--
-- THE HEADING PASSES THROUGH THREE HANDS, and telling them apart is the whole job:
--
--   1. the RAILS      -- the spline tangent at her own distance. This is the truth.
--   2. the WIRE       -- `lastPose.dirX/dirY`, i.e. what the server says (it sends
--                        e.dirX/e.dirY, written by applyPose -- or, on a wreck, by
--                        ServerTrain.wreck, which yaws it deliberately).
--   3. the DRAWN model -- the animal's own angle, which is what you actually see. It is
--                        NOT the wire heading: poseOneUnit feeds the wire through
--                        Body.smoothFacing, which carries a heading frame to frame and
--                        only writes past FACING_DEADBAND. A parked locomotive whose
--                        smoothing state was seeded wrong therefore stays wrong for
--                        ever -- the deadband is exactly what stops it self-correcting.
--
-- So: rails vs wire names the SERVER; wire vs drawn names the SMOOTHING; all three
-- agreeing while she still looks wrong names the eye, or a second locomotive.
-- Angles are compass degrees of the direction vector, and the deltas are signed and
-- wrapped to (-180, 180] so "45 deg out" reads as 45 and not as 315.
--------------------------------------------------------------------------
local function degOf(dx, dy)
    if not (dx and dy) or (dx == 0 and dy == 0) then return nil end
    -- Kahlua's math.atan takes ONE argument (Lua 5.1): atan(dy, dx) silently became atan(dy),
    -- and a loco heading north read as -45 deg, "OUT" against her own model (2026-10-23).
    if math.atan2 then return math.deg(math.atan2(dy, dx)) end
    return math.deg(math.atan(dy, dx))
end

local function wrap180(a)
    if not a then return nil end
    while a > 180 do a = a - 360 end
    while a <= -180 do a = a + 360 end
    return a
end

--------------------------------------------------------------------------
-- THE THIRD COLUMN USED TO BE A LIE, AND IT IS THE REASON THIS DEFECT SURVIVED A
-- REPORT (2026-08-21). It was headed "drawn = the model you can see" and it printed
-- `getDirectionAngle()` -- the character's forward direction VECTOR, which
-- `setForwardDirection` writes unconditionally and which the engine itself keeps
-- re-writing from the wire on a parked animal. The one number it could never show is
-- the one the header promised: the drawn yaw is the AnimationPlayer's angle,
-- `getAnimAngle()` (IsoGameCharacter:2998).
--
-- So the two are now separate columns, and which of them is out says which half is at
-- fault without a second session:
--
--   vector out, model follows it  -> the WIRE is wrong: the server's own animal is
--                                    pointing there, and every client will agree with it.
--   vector right, model out       -> the model was never told, or was told before it had
--                                    an animation player (defect (E)'s shape).
--   both right, bogies wrong      -> not this defect at all; RR.Trucks.report().
--
-- The TRUCKS are printed beside her deliberately: they write this same call every frame,
-- so they are the control group. Bogies square on the rails under a skewed carbody is the
-- fingerprint of "one write per bind" and nothing else.
--------------------------------------------------------------------------
function Client.facingReport()
    print("[Railroader] --- which way is she pointing, and who said so ---")
    print("  rails = the spline tangent (truth) | wire = what the server sent"
          .. " | vector = the animal's forwardDirection | model = getAnimAngle, what is DRAWN")
    local recs = (RR.TrainEntity and RR.TrainEntity.active) or {}
    local n = 0
    for _, rec in ipairs(recs) do
        n = n + 1
        local railA
        local sp = splinePose(rec, rec.distance or 0)
        if sp then railA = degOf(sp.dirX, sp.dirY) end
        local wireA = rec.lastPose and degOf(rec.lastPose.dirX, rec.lastPose.dirY)
        local vecA, modelA
        if rec.animal then
            local ok1, d1 = pcall(readDirDeg,  rec.animal); if ok1 then vecA  = d1 end
            local ok2, d2 = pcall(readAnimDeg, rec.animal); if ok2 then modelA = d2 end
        end

        print(string.format("  loco #%d id=%s%s  d=%.2f", n, tostring(rec.id),
              rec.derailed and " (DERAILED -- the wire heading is YAWED on purpose)" or "",
              rec.distance or 0))
        print(string.format("    rails %s   wire %s   vector %s   model %s",
              railA and string.format("%+7.2f", railA) or "   n/a ",
              wireA and string.format("%+7.2f", wireA) or "   n/a ",
              vecA and string.format("%+7.2f", vecA) or "   n/a ",
              modelA and string.format("%+7.2f", modelA) or "   n/a "))
        local dWire  = (railA and wireA) and wrap180(wireA - railA) or nil
        local dVec   = (wireA and vecA) and wrap180(vecA - wireA) or nil
        local dModel = (wireA and modelA) and wrap180(modelA - wireA) or nil
        print(string.format("    wire   vs rails %s  <- the SERVER%s",
              dWire and string.format("%+7.2f deg", dWire) or "     n/a",
              (dWire and math.abs(dWire) > 1) and "   *** OUT ***" or ""))
        print(string.format("    vector vs wire  %s  <- the animal object on THIS client"
              .. " (the engine re-writes this from the wire while she is PARKED)%s",
              dVec and string.format("%+7.2f deg", dVec) or "     n/a",
              (dVec and math.abs(dVec) > 1) and "   *** OUT ***" or ""))
        print(string.format("    model  vs wire  %s  <- the DRAWN yaw (AnimationPlayer)%s",
              dModel and string.format("%+7.2f deg", dModel) or "     n/a",
              (dModel and math.abs(dModel) > 1) and "   *** OUT ***" or ""))
        print(string.format("    seed landed=%s (nil = smoothFacing has never managed to"
              .. " write the model's angle)   re-writes forced so far=%d",
              tostring(rec._facingLanded), Client.facingFixes or 0))
        -- The control group: these write the same call EVERY frame, so a truck that is
        -- square while the body is not is this defect and not a pose error.
        for ti, t in ipairs(rec.trucks or {}) do
            local tv, tm
            if t.animal then
                local ok1, d1 = pcall(readDirDeg,  t.animal); if ok1 then tv = d1 end
                local ok2, d2 = pcall(readAnimDeg, t.animal); if ok2 then tm = d2 end
            end
            print(string.format("    truck %d: vector %s  model %s  <- written every frame",
                  ti,
                  tv and string.format("%+7.2f", tv) or "   n/a ",
                  tm and string.format("%+7.2f", tm) or "   n/a "))
        end
    end
    if n == 0 then print("  no records") end
end

--------------------------------------------------------------------------
-- faceIso() / faceWreck(): the wreck-angle EXPERIMENT, as one word.
--
-- The question is whether a heading that is not one of the eight iso directions is what
-- costs the frame rate while she is derailed. `setForwardDirection` stores the exact
-- float vector AND an 8-way `IsoDirections.fromAngle` copy beside it; a wreck is yawed
-- by DERAIL_YAW_DEG (22 deg), so the two disagree permanently and `postUpdateAnimating`
-- re-derives `shouldBeTurning` / `getAbsoluteExcessTwist` every frame -- on a model that
-- has no `turning*` clip to satisfy it.
--
-- `faceIso()` snaps the body and both trucks to the NEAREST of the eight, leaving the
-- position alone -- she stays off the rails, she just stands square. If the frame rate
-- comes back, the angle is the cause and the fix is a design choice about how a wreck
-- should look. If it does not, the idea is dead and the search moves elsewhere.
--
-- It holds because the per-frame write is gone (WRECK_FACING_ONCE): nothing overwrites
-- what this sets. `faceWreck()` puts the real wreck heading back from the wire.
--
-- Deliberately a FUNCTION rather than a snippet to paste: the Lua console runs each line
-- as its own chunk, so a `local` on line one is nil on line two -- which is how the first
-- attempt at this experiment failed.
--------------------------------------------------------------------------
local ISO8 = { {0,-1}, {0.7071,-0.7071}, {1,0}, {0.7071,0.7071},
               {0,1}, {-0.7071,0.7071}, {-1,0}, {-0.7071,-0.7071} }

local function nearestIso(dx, dy)
    local best, bestDot = ISO8[1], -2
    for _, d in ipairs(ISO8) do
        local dot = d[1] * dx + d[2] * dy
        if dot > bestDot then bestDot, best = dot, d end
    end
    return best[1], best[2]
end

local function faceAll(rec, dx, dy, what)
    local n = 0
    local function put(a)
        if not a then return end
        pcall(function() a:setTargetAndCurrentDirection(dx, dy) end)
        n = n + 1
    end
    put(rec.animal)
    for _, t in ipairs(rec.trucks or {}) do put(t.animal) end
    print(string.format("  loco %s: %s -> (%.4f, %.4f) on %d entit(ies)",
          tostring(rec.id), what, dx, dy, n))
end

function Client.faceIso()
    print("[Railroader] wreck-angle experiment: snapping to the nearest iso direction")
    local n = 0
    for _, rec in ipairs((RR.TrainEntity and RR.TrainEntity.active) or {}) do
        local p = rec.lastPose
        if p and p.dirX then
            local dx, dy = nearestIso(p.dirX, p.dirY or 0)
            faceAll(rec, dx, dy, "SNAPPED")
            n = n + 1
        end
    end
    if n == 0 then print("  no records with a pose") end
    print("  position is untouched -- she is still off the rails, just square."
          .. "  RR.MPClient.faceWreck() puts the real angle back.")
end

function Client.faceWreck()
    print("[Railroader] wreck-angle experiment: restoring the wire heading")
    for _, rec in ipairs((RR.TrainEntity and RR.TrainEntity.active) or {}) do
        local p = rec.lastPose
        if p and p.dirX then faceAll(rec, p.dirX, p.dirY or 0, "restored") end
    end
end

--------------------------------------------------------------------------
-- resetCounters(): zero every tally and every high-water mark, so the NEXT run is
-- measured on its own.
--
-- WRITTEN BECAUSE THE FIRST A/B OF DEFECT (V) COULD NOT BE READ (2026-08-22). The
-- counters were cumulative and the maxima were running, so the "after" report
-- contained the "before" one and had to be subtracted -- and the subtraction showed
-- 380 `bridge` freezes in a window where the knob was on, which that branch cannot
-- produce. Two conditions were mixed in one set of numbers and no arithmetic could
-- separate them again. `worst drift` was worse than useless: a running maximum cannot
-- go DOWN, so the one number the fix was supposed to move was structurally incapable
-- of moving.
--
-- Same shape as the sim clock's boot artefact on the server, and the same lesson as
-- the whole of this chase: AN INSTRUMENT THAT CANNOT BE ZEROED CANNOT MEASURE A
-- DIFFERENCE. Reset, run, read; change one thing; reset, run, read.
--
--   RR.MPClient.resetCounters()
--------------------------------------------------------------------------
function Client.resetCounters()
    Client.simRan, Client.simFrozeBridge, Client.simFrozeLock, Client.simLostTiles = 0, 0, 0, 0
    Client.simSec, Client.realSec = 0, 0
    Client.starveFrames, Client.starveWorstMs, Client.starveTiles = 0, 0, 0
    Client.starveResumes = 0
    Client.rollbacks, Client.lastErrD, Client.lastErrV = 0, 0, 0
    Client.rollbacksQuiet, Client.heals, Client.healsSkipped = 0, 0, 0
    Client.noBaseDrops, Client.readyReasks = 0, 0
    Client.wireLate, Client.wireLateWorst, Client.wireCarried, Client.wireStaleDeltas = 0, 0, 0, 0
    Client.rebases, Client.rebasesFull, Client.rebasesIgnored = 0, 0, 0
    Client.snapDrops, Client.rebinds = 0, 0
    Client.worstDrift, Client.worstSnapGap = 0, 0
    Client.errDSum, Client.errDN, Client.errDMax = 0, 0, 0
    Client.arrGapSum, Client.arrGapN, Client.arrGapMax = 0, 0, 0
    Client.backlogN, Client.backlogWorst = 0, 0
    Client.biasRefined, Client.biasRefineWorst = 0, 0
    Client.blendCapped, Client.errDBig = 0, 0
    Client.alphaDips, Client.alphaWorst = 0, 1
    -- Per-record high-water marks too, or the next report re-reads this run's worst.
    for _, rec in ipairs((RR.TrainEntity and RR.TrainEntity.active) or {}) do
        rec._drift, rec._snapGap = nil, nil
    end
    print("[Railroader] MP client counters zeroed -- the next report measures from here."
        .. "  PREDICT_THROUGH_BRIDGE=" .. tostring(Client.PREDICT_THROUGH_BRIDGE)
        .. "  FORCE_POSE=" .. tostring(Client.FORCE_POSE))
end

function Client.report()
    print(string.format("[Railroader] MP client: records=%d  ride=%s  seat=%s",
        #((RR.TrainEntity and RR.TrainEntity.active) or {}),
        (RR.Ride and RR.Ride.current and tostring(RR.Ride.current.id)) or "none",
        (RR.Ride and RR.Ride.current
            and ((RR.Ride.current.passenger and ("passenger " .. tostring(RR.Ride.current.seat)))
                 or "driver")) or "-"))
    print(string.format("  zombie keep-out: on=%s  ownership test=%s  clamped last pass=%d  pad=%.2f",
        tostring(Client.ejectZombies),
        (zombieProbe == nil) and "not probed yet"
            or (zombieProbe and "isRemoteZombie()" or "UNAVAILABLE -- clamping all"),
        ejectedLast, Client.EJECT_PAD))
    -- the per-frame toll (2026-11-04): a snapshot answered off the object a record already holds
    -- (`walks` should rise by about one in ANIMAL_RECHECK), the player's keep-out skipped by reach,
    -- and the still frames of the render pass (RR_Cars: standing cars and cuts; RR_Trucks: her trucks)
    print(string.format("  per-frame toll: her object off the hold %d / cell walks %d (hint=%s, recheck %d)  keep-out skipped by reach %d"
        .. "  still frames: cars %d / full %d, her trucks %d / full %d",
        Client.animalHints or 0, Client.animalWalks or 0, tostring(Client.ANIMAL_HINT), Client.ANIMAL_RECHECK or 0,
        Client.ejectPlayerSkips or 0,
        (RR.Cars and RR.Cars.stillSkips) or 0, (RR.Cars and RR.Cars.stillFull) or 0,
        (RR.Trucks and RR.Trucks.stillSkips) or 0, (RR.Trucks and RR.Trucks.stillFull) or 0))
    print(string.format("  prediction: rollbacks=%d (%d quiet)  last errD=%.2f  last errV=%.2f"
        .. "   (a CONSTANT errD means two route parameterisations, not latency)",
        Client.rollbacks, Client.rollbacksQuiet, Client.lastErrD, Client.lastErrV))
    -- WHICH NUMBERING THIS CLIENT IS RUNNING ON (defect (AB)). `bias` is what has to be
    -- added to the server's mileage to make it mean anything here; it is 0 while both
    -- sides derive the same through-route and it is thousands of tiles when she is
    -- parked on a branch. `off rails` is the record that could not be put on our copy of
    -- the rails at all, and `skipped` counts the re-anchors we declined to re-run -- the
    -- number that used to be a re-anchor per packet, at three frames a second.
    print(string.format("  route frames: heals=%d  skipped=%d  retry quiet=%.1fs",
        Client.heals, Client.healsSkipped, Client.RETRY_QUIET or 0))
    -- the welcome: how many snapshots could not be decoded for want of a full packet, and how
    -- many extra welcomes were asked for because of it (both zero on a healthy join)
    print(string.format("  welcome: deltas dropped with no baseline=%d  extra `ready` asks=%d"
        .. "  (heartbeat 300 ticks, retry %d)",
        Client.noBaseDrops or 0, Client.readyReasks or 0, Client.READY_RETRY_TICKS or 60))
    -- run 4 #12/#22: the wire is reliable but NOT ordered. `late` packets were not applied (each one used
    -- to be a backward jump of the train and a false bias); a rising count on a healthy link is packet
    -- loss being resent.
    print(string.format("  wire order: %s  late packets=%d (worst %.0f ticks)  fields carried forward=%d"
        .. "  deltas already in a newer full=%d",
        Client.WIRE_ORDER and "ON" or "OFF (the old decoder)", Client.wireLate or 0, Client.wireLateWorst or 0,
        Client.wireCarried or 0, Client.wireStaleDeltas or 0))
    for _, rec in ipairs((RR.TrainEntity and RR.TrainEntity.active) or {}) do
        print(string.format("    loco %s: bias=%s  off rails=%s  my mileage=%.2f  route=%s",
            tostring(rec.id),
            rec._distBias and string.format("%+.2f", rec._distBias) or "not measured yet",
            tostring(rec._posFallback and true or false),
            rec.distance or 0,
            rec.route and (tostring(#(rec.route.nodes or {})) .. " nodes") or "none"))
    end
    -- THE COMMAND CHANNEL, i.e. whether anything this player does reaches the server
    -- at all (2026-08-21). `sent` is our sequence counter and `ack` is the highest the
    -- server says it has accepted; `ack` BELOW `sent` for more than a snapshot means
    -- our packets are being discarded by the staleness gate and every lever in the cab
    -- is dead -- the defect that read, for a whole evening, as a starter that would not
    -- turn. `adopted` says we have already jumped our counter up to the server's mark.
    local rr = RR.Ride and RR.Ride.current
    if rr then
        print(string.format("  commands: sent=%d  server ack=%d  adopted=%s"
            .. "   (ack stuck below sent = your controls are being discarded)",
            rr._sendSeq or 0, rr._lastAckSeq or 0, tostring(rr._seqAdopted and true or false)))
    end
    -- INTERPOLATION HEALTH (defect (K)). `queue` is how many snapshots are waiting to be
    -- played: one or two is a healthy buffer, a queue that sits at INTERP_QUEUE_MAX means
    -- playback is running slower than arrival and snapshots are being thrown away -- which
    -- is a surge on screen, on every observer's, of a locomotive moving steadily on the
    -- server. `drops` counts exactly those. Both should be small; drops should be 0 on a
    -- healthy link.
    local queued, worst = 0, 0
    for _, rec in ipairs((RR.TrainEntity and RR.TrainEntity.active) or {}) do
        local n = #(rec.seq or {})
        queued = queued + n
        if n > worst then worst = n end
    end
    print(string.format("  interpolation: queued=%d (deepest %d of %d)  snapshots dropped=%d"
        .. "   (a queue pinned at the cap IS the judder)",
        queued, worst, INTERP_QUEUE_MAX, Client.snapDrops))
    -- ...AND THE LINE ABOVE READ PERFECTLY HEALTHY THROUGH THE WHOLE OF DEFECT (S),
    -- which is why this one exists (2026-08-21). While the server tagged every packet
    -- `rk`, the buffer was reset on arrival, so nothing was ever QUEUED and nothing was
    -- ever DROPPED: queued=0, dropped=0, and a 20 Hz staircase on screen. An instrument
    -- that reads zero because the machinery it measures never runs is worse than none.
    --
    --   full    -- re-bases honoured. A handful per session (join, re-entry, re-rail,
    --              a chunk re-stream). One every ~5 s means the server is still tagging
    --              its "ready" welcome, i.e. it is on a build older than 2026-08-21.
    --   ignored -- deltas that arrived tagged `rk`. On a matched pair this is 0 FOR
    --              EVER. Anything else is an un-updated SERVER, and it names the defect
    --              rather than leaving it to be re-diagnosed from a video.
    -- THE STEADY STATE, NOT THE TAIL (2026-08-22). The `prediction rollback:` lines are a
    -- CENSORED sample -- they only ever print errD above the threshold, so reading the
    -- ordinary state off them is reading the tail and calling it the distribution. `mean`
    -- here is every snapshot. `lead` turns it into the quantity that can be argued about:
    -- how far behind the authority we are IN TIME. If that is about one server frame
    -- (0.1 s, the engine's cap) the offset is honest latency and the threshold is simply
    -- too tight for this speed; if it is much more, something is creating error and
    -- widening the threshold would only hide it.
    local rr3 = RR.Ride and RR.Ride.current
    local vNow = (rr3 and rr3.drive and math.abs(rr3.drive.v or 0)) or 0
    local meanErrD = Client.errDN > 0 and (Client.errDSum / Client.errDN) or 0
    print(string.format("  errD steady: mean=%.2f max=%.2f over %d snapshots  ->  lead=%.3f s"
        .. "   packets land %.0f ms apart (worst %.0f)   threshold %s",
        meanErrD, Client.errDMax, Client.errDN,
        vNow > 0.1 and (meanErrD / vNow) or 0,
        Client.arrGapN > 0 and (Client.arrGapSum / Client.arrGapN) or 0, Client.arrGapMax,
        Client.LEAD_TOLERANT
            and string.format("%.1f tiles (lead-tolerant)", math.min(RESYNC_DIST + vNow * (Client.LEAD_ALLOWANCE or 0), ROLLBACK_SNAP - 1))
            or string.format("%.1f tiles (flat)", RESYNC_DIST)))
    -- run 4 #12: snapshots whose sim stood behind the server's clock, and how far (`ar`). Rising
    -- here while the rollbacks stay at zero is the fix working; rising rollbacks with this at 0
    -- is a server that does not send `ar` (older build) or a different cause.
    print(string.format("  bias: refined %d time(s), the chord guess moved the mileage by up to %.2f tiles  [BIAS_REFINE=%s]",
        Client.biasRefined or 0, Client.biasRefineWorst or 0, tostring(Client.BIAS_REFINE)))
    print(string.format("  server backlog (ar): %d snapshot(s) carried forward, worst %.0f ms  [SERVER_BACKLOG=%s]",
        Client.backlogN or 0, (Client.backlogWorst or 0) * 1000, tostring(Client.SERVER_BACKLOG)))
    print(string.format("  blend: %d snapshot(s) more than 2 tiles off, %d frame(s) of correction rate-capped"
        .. "  [BLEND_RATE_CAP=%s, %.0f%% of her speed, floor %.1f tiles/s]", Client.errDBig or 0, Client.blendCapped or 0,
        tostring(Client.BLEND_RATE_CAP), 100 * (Client.BLEND_RATE_FRAC or 0), Client.BLEND_RATE_MIN or 0))
    -- WHAT THE PREDICTION IS EATING, ON BOTH SIDES (2026-08-22).
    --
    -- With the freeze closed, `errV` still sits around +5.6 m/s: the server's locomotive
    -- pulls harder than ours. Both ends run the SAME pure Drive.step, so identical inputs
    -- cannot give different speeds -- one of the inputs must differ, and every one of them
    -- rides the wire CHANGE-ONLY, which is how a client comes to hold a stale value for a
    -- whole session with nothing ever saying so. This prints them beside each other:
    -- anything in this line that does not match IS the remaining defect.
    --
    -- `eff` is the notch AFTER Engine.maxNotch (0 when the engine is not running, or the
    -- licence is refused, or she is warming up) and `tract` is tractionMult(condition) --
    -- the two places a stale engine field turns into missing tractive effort.
    local rr2 = RR.Ride and RR.Ride.current
    if rr2 then
        local en = rr2.engine or {}
        print(string.format("  prediction inputs   local: notch=%s rev=%s brake=%s"
            .. "  eng=%s/%s cond=%.2f  eff=%s tract=%.2f  notchEff=%.2f v=%.2f",
            tostring(rr2.throttle), tostring(rr2.reverser), tostring(rr2.brakeInput),
            tostring(en.running), tostring(en.phase), en.condition or -1,
            tostring(rr2._effThrottle), rr2._tmult or -1,
            (rr2.drive and rr2.drive.notchEff) or -1, (rr2.drive and rr2.drive.v) or -1))
        print(string.format("                     server: notch=%s rev=%s brake=%s"
            .. "  eng=%s/%s cond=%s              notchEff=%.2f v=%.2f"
            .. "   (a mismatch here IS the remaining divergence)",
            tostring(rr2._sThrottle), tostring(rr2._sReverser), tostring(rr2._sBrake),
            tostring(rr2._sEngineOn), tostring(rr2._sPhase),
            rr2._sCond and string.format("%.2f", rr2._sCond) or "never sent",
            rr2._sNotchEff or -1, rr2._sV or -1))
        -- the 3e permit (step 4g): this client's answer beside the server's, only with cars on
        if RR.Train and RR.Train.hasCars and RR.Train.hasCars(rr2) then
            print(string.format("  permit (3e)         mine=%s  server held=%s  seat=%s"
                .. "  disagreements=%d halos=%d",
                tostring(rr2.consistOk), tostring(rr2._sHeld == true),
                rr2.passenger and "passenger" or "driver",
                Client.consistDisagree or 0, Client.consistHalos or 0))
        end
    end
    -- THE FREEZE, AS A NUMBER (MP beta defect (V), 2026-08-22). A rollback snaps the sim
    -- to authority and then freezes it for the length of the render bridge -- up to
    -- ROLLBACK_DUR_MAX = 0.35 s, which at 14 m/s is 4.9 tiles against a RESYNC_DIST of
    -- 3.0. Above ~8.6 m/s each rollback therefore guarantees the next, and `lost` is the
    -- ground the sim gave away standing still: it is the error the NEXT snapshot reports,
    -- before anything else has gone wrong. On a healthy link `frozen` is a percent or two.
    local simTotal = Client.simRan + Client.simFrozeBridge + Client.simFrozeLock
    print(string.format("  sim freeze: ran=%d  frozen=%d (bridge %d, predLock %d) = %.1f%%"
        .. "  ground lost=%.1f tiles   (bridge %s)",
        Client.simRan, Client.simFrozeBridge + Client.simFrozeLock,
        Client.simFrozeBridge, Client.simFrozeLock,
        simTotal > 0 and 100 * (Client.simFrozeBridge + Client.simFrozeLock) / simTotal or 0,
        Client.simLostTiles,
        Client.PREDICT_THROUGH_BRIDGE and "PREDICTS THROUGH -- knob on" or "freezes the sim -- shipped"))
    -- THE PREDICTION CLOCK (MP beta defect (BD), 2026-09-06) -- and it exists because the
    -- line above read `frozen = 0.0%` through an evening in which the client's locomotive
    -- was doing one second of simulation in ten. That counter measures FREEZES, which are
    -- decisions this file makes; starvation is this machine failing to keep time, and
    -- nothing was watching for it. `sim` against `real` is the whole diagnosis in one
    -- ratio: 100% is a client keeping up, and anything well under it means the driver is
    -- being pinned to a locomotive that is falling behind the server's.
    print(string.format("  prediction clock: sim %.1f s over %.1f s real = %.0f%%"
        .. "  starved frames=%d (worst %d ms)  handed to authority=%.1f tiles"
        .. "  first frames after a gap off the seat=%d (re-based, not counted)"
        .. "   (under ~100%% the client cannot integrate fast enough -- see PRED_STARVE_MS)",
        Client.simSec, Client.realSec,
        Client.realSec > 0.001 and 100 * Client.simSec / Client.realSec or 0,
        Client.starveFrames, math.floor(Client.starveWorstMs or 0), Client.starveTiles,
        Client.starveResumes or 0))
    print(string.format("  re-base: honoured=%d (full %d)  ignored on deltas=%d"
        .. "   (deltas tagged rk = server older than 2026-08-21; 20 Hz of them IS defect (S))",
        Client.rebases, Client.rebasesFull, Client.rebasesIgnored))
    -- THE ENGINE'S OWN HAND ON THE BODY (2026-08-19). Every animal on a client is run
    -- through the remote-player reconstruction each tick -- `IsoPlayer.updateInternal1`
    -- sets `remote = true` for any animal and calls `updateRemotePlayer`
    -- (IsoPlayer.java:2033-2038) -- so the locomotive is walked toward, or teleported
    -- to, the last position its AnimalUpdatePacket carried, in between our own
    -- interpolated writes. For a model with no root motion that walk moves nothing and
    -- `drift` stays at zero; a drift that is NOT zero means the engine and the
    -- interpolation are both moving the same body, which is what a judder is made of.
    -- `gap` is the same distance the engine measures for its 10-tile animal teleport
    -- (NetworkPlayerAI.java:470) -- approaching 10 means a backwards lurch is coming.
    local gapNow = 0
    for _, rec in ipairs((RR.TrainEntity and RR.TrainEntity.active) or {}) do
        if (rec._snapGap or 0) > gapNow then gapNow = rec._snapGap end
    end
    print(string.format("  engine vs interpolation: worst drift between writes=%.3f tiles"
        .. "   gap to authority now=%.2f (worst %.2f, the engine teleports the animal at 10)",
        Client.worstDrift, gapNow, Client.worstSnapGap))
    -- DEFECT (P), THE FLICKER, AS A NUMBER. `caught` counts the times one of our animals
    -- was found below full opacity at the START of a tick, i.e. the times something got a
    -- fade step in between two pins; `worst` is how far it got. With the pre-render pin
    -- these stay 0 / 1.00 with the locomotive behind you -- a climbing count IS the
    -- flicker, and RR.TrainEntity.visReport() then says which term.
    print(string.format("  opacity: engine fade steps caught=%d  worst alpha seen=%.2f"
        .. "   (0 / 1.00 = the pin is the last writer before the draw)",
        Client.alphaDips, Client.alphaWorst))
    -- Defect (D): the engine drags a replicated animal back to the last position it was
    -- told about, and draws her there. `drift` above IS this defect in tiles -- with the
    -- target pinned it must sit at ~0; anything else means the write is not landing.
    -- Defect (D): `worst drift` above IS this defect in tiles -- the engine carrying a
    -- replicated body back to where its own replication last had her, every frame, and
    -- drawing her there. Neither field vanilla uses to correct that is reachable from
    -- Lua (see the note by pinAlphaAll), so this number is a MEASUREMENT and not yet a
    -- fix: hundreds of tiles means a ghost carbody is standing somewhere behind you.
    -- The ghost census is its OWN registered section (RR_Report.SECTIONS) rather than a
    -- tail on this one, so RR.Report.all() prints it exactly once and a reporter can be
    -- asked for `RR.MPClient.ghostReport()` on its own.
end

--------------------------------------------------------------------------
-- riderReport(): are the seated bodies ON the train, and who is moving them?
--
-- The instrument defect (O) did not have. From outside, "he walks and then jumps" and
-- "the pin is off" look identical, and so do "the pin works" and "nobody is aboard".
-- So this prints, per seated body that is not ours: the seat, and the DRIFT measured
-- at the last pin -- how far the engine had carried him away from that seat since the
-- previous one. That number is the defect in tiles, and the fix is proved by it going
-- to roughly zero rather than by a screenshot.
--
--   carried  -- pins that had to bring a body back further than the engine's own
--              7-tile teleport threshold. After boarding and after a resync this is
--              expected exactly once; a stream of them means the pin is not landing.
--   walk     -- whether the network target could be moved with the body. If this says
--              NOT writable, the bodies sit still but their legs keep going, and that
--              is the known cosmetic residue, not a new bug.
--
--   RR.MPClient.riderReport()
--------------------------------------------------------------------------
function Client.riderReport()
    print(string.format("[Railroader] remote rider pin: on=%s  net target=%s  pins=%d"
        .. "  carried>%.0f tiles=%d  worst=%.2f tiles",
        tostring(Client.PIN_REMOTE_RIDERS),
        "unreachable from Lua -- legs keep walking, and that is not a bug",
        riderPins, RIDER_TELEPORT_TILES, riderCarries, riderWorst))
    if isServerProcess() then
        print("  this process runs the server half: seats are pinned by RR_ServerTrain.pinSeats,"
              .. " and this pass stands down on purpose.")
    end
    local seatedNow = 0
    for _, rec in ipairs((RR.TrainEntity and RR.TrainEntity.active) or {}) do
        local n = 0
        if rec.driver ~= nil then n = 1 end
        for _ in pairs(rec.passengers or {}) do n = n + 1 end
        seatedNow = seatedNow + n
        print(string.format("  loco %s: seated=%d  driver=%s  pose=%s",
            tostring(rec.id), n, tostring(rec.driver),
            rec.renderPose and "rendered" or (rec.lastPose and "logic only" or "NONE")))
    end
    if seatedNow == 0 then print("  nobody is aboard anything -- nothing to pin.") end
    local any = false
    for oid, row in pairs(riderRows) do
        any = true
        print(string.format("  %s (#%s): seat %s on loco %s, drift at last pin %.3f tiles,"
            .. " %d tick(s) ago",
            tostring(row.name), tostring(oid), tostring(row.seat), tostring(row.loco),
            row.drift or 0, clientTicks - (row.tick or clientTicks)))
    end
    if not any then
        print("  no remote body has been pinned yet this session (only the LOCAL rider is"
              .. " pinned by RR_Ride.pinRider -- he is never listed here).")
    end
end

--------------------------------------------------------------------------
-- ghostReport(): COUNT WHAT IS ACTUALLY STANDING IN THE WORLD, say whether it is more
-- than there should be -- and, since 2026-08-22, say WHERE THE ENGINE STILL HAS EACH
-- UNIT, which is a different question from where we put it.
--
-- This is the instrument the beta write-up asked for in so many words: "the first thing
-- to find out is whether a ghost is a LIVE rr_loco entity (then they must be counted and
-- found programmatically) or a STUCK MODEL with the entity already gone (then it is a
-- different repair entirely). You can tell them apart by walking the animals around the
-- player -- more than there should be is the first, exactly as many while a body is
-- visible is the second."
--
-- So it walks them. It deliberately counts the WORLD rather than our own bookkeeping --
-- the failure class here is exactly our record and the world disagreeing, the same
-- reason RR.ParkedWall.report re-reads its squares.
--
-- TWO THINGS THE FIRST VERSION GOT WRONG, both found by using it (owner, 2026-08-22,
-- solo on the testbed: a carbody standing 130 tiles from the locomotive he then walked
-- to and drove away).
--
-- 1. IT CRIED WOLF SIXTEEN TIMES A REPORT. Expected was "one body plus two bogies per
--    record", so every one of the SERVER's collider segments came out as an animal that
--    "belongs to NO record" -- and in multiplayer that is true and completely normal:
--    the chain is built by RR_ServerCollision, the client never owns it and has nothing
--    to bind it to. Sixteen lines of noise is how a real stray goes unread, so the chain
--    is now counted as its own thing and only its FAR members are named -- far from any
--    live locomotive being the only way, from here, that a segment can be a leftover.
--    (In singleplayer and on the co-op host the chain IS ours, `rec.segments`, and is
--    matched as such.)
--
-- 2. IT MEASURED THE WRONG DISAGREEMENT. The census was exact -- one body, two bogies,
--    nothing extra -- while a carbody stood plainly visible 130 tiles away. By its own
--    printed rule that means "the entity is gone and the model is stuck", and that was
--    not it either: the entity was alive and posed to (6720.4, 14623.5), and what had
--    stayed behind at (6590, 14623) was the square the ENGINE still had for it --
--    `getCurrentSquare()`, 130 tiles back, on the last loaded ground she ever legally
--    stood on. A character model is drawn out of its square's pass, so a unit whose
--    square stopped following it can be drawn where the square is, not where we put it.
--
--    THAT IS WHY A GHOST CARBODY HAS NO BOGIES, and the owner's answer to the question
--    confirmed it before this was written: the bogies are built by this client and
--    carry no square at all (`lit from NIL` in RR.LightsRender.lightReport), so they
--    follow the pose faithfully; the carbody is a replicated animal with a square, and
--    the square is what lagged. Body and bogies drawn in two different places is the
--    same split the owner reported as "they shook independently" in defect (V).
--
--    We never write that field -- `applyPose` is setX/setY/setZ and `current` is
--    maintained by IsoMovingObject.postupdate from nextX/nextY (:960-985) -- which is
--    the same hole RR_LightsRender documented for the LIGHTING and nobody connected to
--    a position. So the gap is now printed here, per unit, beside the thing it explains,
--    and with it whether the entity's own square is even LOADED: posing a body into
--    unloaded ground is how the square comes to be left behind in the first place.
--
-- Reading it: `square = pose` on every unit means the engine agrees with us, and a ghost
-- you can still see is genuinely a stuck model (ModelManager territory, a different
-- repair). A body whose square is N tiles behind IS the ghost, and N is where it stands.
--------------------------------------------------------------------------
-- A unit whose square is further than this from its own position is called out. A tile
-- of lag is ordinary (the field is refreshed on the engine's own schedule, not ours);
-- a ghost measures in the tens.
Client.GHOST_SQUARE_TILES = 2
-- A collider segment further than this from every live locomotive cannot be part of
-- anybody's chain. Generous on purpose: the record itself may be the thing that is
-- wrong, and a false "leftover" costs a reader more than a missed one.
Client.GHOST_CHAIN_TILES = 40

-- THE SWEEP THAT ACTS ON THE NUMBER ABOVE (2026-08-23). Two clients' worth of ghost
-- reports printed "16 of them stand more than 40 tiles from the nearest locomotive"
-- and nothing ever removed one, so every player spent the evening walking into
-- invisible walls along rails she had left an hour before. false = the behaviour they
-- met, live, for an A/B. The threshold is deliberately GHOST_CHAIN_TILES itself: what
-- the instrument calls suspicious and what the sweep removes must be ONE number.
Client.STRAY_SWEEP = true

-- Where a record believes its locomotive stands. The animal first (it is what the
-- census is about), then the poses, in the order the three processes fill them -- one
-- pose, three names, exactly as RR.API had to state for outside consumers.
local function recXY(rec)
    local x, y
    if rec.animal then pcall(function() x, y = rec.animal:getX(), rec.animal:getY() end) end
    if x then return x, y end
    local p = rec.renderPose or rec.lastPose or rec.pose
    if p then return p.x, p.y end
    return nil, nil
end

-- The engine's own square for one unit, and how far behind the unit it is. `cx` nil
-- means it has never had one -- true of every client-built bogie, and that is not a lag
-- but a different kind of object. Saying so is what makes the bogies the control group.
local function squareLag(a)
    local x, y, z = nil, nil, 0
    pcall(function() x, y, z = a:getX(), a:getY(), a:getZ() end)
    if not x then return nil end
    local cur, cx, cy, cz
    pcall(function() cur = a:getCurrentSquare() end)
    if cur then pcall(function() cx, cy, cz = cur:getX(), cur:getY(), cur:getZ() end) end
    local loaded = false
    pcall(function()
        local cell = getCell()
        loaded = (cell and cell:getGridSquare(math.floor(x), math.floor(y),
                                              math.floor(z or 0))) ~= nil
    end)
    -- WHAT THE CULL ACTUALLY DID, read off the object rather than inferred. Both are
    -- in the live 42.20.2 jar (isSceneCulled on IsoObject, hasActiveModel on
    -- IsoGameCharacter). Without them this report could say where the square was and
    -- never whether there is a model to draw -- which is the question.
    local culled, hasModel
    pcall(function() culled = a:isSceneCulled() end)
    pcall(function() hasModel = a:hasActiveModel() end)
    local d
    if cx then
        local ex, ey = cx + 0.5 - x, cy + 0.5 - y
        d = math.sqrt(ex * ex + ey * ey)
    end
    return { x = x, y = y, z = z or 0, cx = cx, cy = cy, cz = cz, d = d, loaded = loaded,
             culled = culled, hasModel = hasModel }
end

-- Returns the lag in tiles when it is worth calling a lag, 0 otherwise, so the caller
-- can print one verdict for the worst of them rather than a verdict per unit.
local function printLag(tag, a)
    if not a then return 0 end
    local L = squareLag(a)
    if not L then print(string.format("    %-16s no position", tag)); return 0 end
    local where
    if not L.cx then
        -- THIS LINE USED TO END "(never had one -- built on this client)", and for a
        -- carbody that is simply false: on a connected client she is built by
        -- AnimalUpdatePacket, not by us. An instrument that supplies a cause instead of
        -- a measurement is how this defect stayed unread for three sessions.
        --
        -- What an empty square MEANS is not a guess either. IsoWorld.sceneCullAnimals
        -- in the live 42.20.2 jar loads IsoAnimal.current at offset 89 and branches on
        -- ifnonnull at 92: with the field empty the whole visibility test is skipped,
        -- the animal goes to animalWithoutModel and gets setSceneCulled(true) ->
        -- ModelManager.Remove. There is no model, every frame, until the field is
        -- filled. So say that, here, where somebody is looking at an invisible
        -- locomotive.
        where = "square NONE  <<< THE ENGINE REMOVES THE MODEL WHILE THIS IS EMPTY"
              .. " (sceneCullAnimals gates on it)"
    elseif L.d and L.d <= Client.GHOST_SQUARE_TILES then
        where = "square = pose"
    else
        where = string.format("square (%d,%d,%d) %.1f tiles behind"
                              .. "  <<< THE MODEL CAN STILL BE DRAWN THERE",
                              L.cx, L.cy, L.cz or 0, L.d or 0)
    end
    -- The model's own state beside the square's, because "no square" and "no model"
    -- are two different facts and only printing both distinguishes this defect from
    -- the accepted screen-border limitation of 2026-08-13 (where the square is fine
    -- and the model is gone because her ORIGIN scrolled off the edge).
    local model = ""
    if L.culled ~= nil or L.hasModel ~= nil then
        model = string.format("  [model: %s%s]",
                L.culled and "CULLED" or "drawn",
                L.hasModel == false and ", none loaded" or "")
    end
    print(string.format("    %-16s at (%.1f,%.1f,%.0f)  %s%s%s", tag, L.x, L.y, L.z, where,
          L.loaded and "" or "  [its own square is NOT LOADED]", model))
    if L.cx and L.d and L.d > Client.GHOST_SQUARE_TILES then return L.d end
    return 0
end

function Client.ghostReport()
    local T = RR.TrainEntity
    local recs = (T and T.active) or {}
    local list
    pcall(function() list = getCell() and getCell():getAnimals() end)
    if not list then print("  ghosts: no animal list on this client"); return end
    local seen, extras, chain = {}, {}, {}
    local mine = {}
    local ownSegs = 0
    for _, rec in ipairs(recs) do
        if rec.animal then mine[rec.animal] = "body" end
        for _, t in ipairs(rec.trucks or {}) do
            if t.animal then mine[t.animal] = "truck" end
        end
        for _, cp in pairs(rec.lcouplers or {}) do
            if cp.animal then mine[cp.animal] = "coupler" end
        end
        -- Singleplayer and the co-op host build the collider chain themselves, so those
        -- segments ARE ours and must not be counted as strays. On a connected client
        -- this list is empty and every segment falls to the chain census below.
        for _, s in ipairs(rec.segments or {}) do
            if s.animal then mine[s.animal] = "collider"; ownSegs = ownSegs + 1 end
        end
    end
    local n = 0
    pcall(function() n = list:size() end)
    for i = 0, n - 1 do
        local a
        pcall(function() a = list:get(i) end)
        if a then
            local ty
            pcall(function() ty = a:getAnimalType() end)
            if ty == "rr_loco" or ty == "rr_truck" or ty == "rr_collider" then
                seen[ty] = (seen[ty] or 0) + 1
                if not mine[a] then
                    local x, y, ang, oid, aid = 0, 0, nil, nil, nil
                    pcall(function() x, y = a:getX(), a:getY() end)
                    pcall(function() ang = a:getDirectionAngle() end)
                    -- WHICH KIND OF OBJECT IS IT -- the biggest remaining fork, and the
                    -- one thing no amount of reading settles. An animal is entered in
                    -- AnimalInstanceManager only on the SERVER, or on a client when an
                    -- AnimalUpdatePacket creates it (AnimalUpdatePacket:158-185). So:
                    --   registry HIT  -> a server-replicated body. The server has two,
                    --                    or this client bound the wrong one.
                    --   registry MISS -> a purely local leftover -- a bogie this client
                    --                    built, or a body the engine already discarded.
                    -- The two are different repairs and the line above cannot tell them
                    -- apart; this can, in one word.
                    pcall(function() oid = a:getOnlineID() end)
                    pcall(function() aid = a:getAnimalID() end)
                    local inRegistry = false
                    if oid then
                        pcall(function() inRegistry = (getAnimal(oid) == a) end)
                    end
                    local row = { ty = ty, x = x, y = y, ang = ang,
                                  oid = oid, aid = aid, reg = inRegistry }
                    -- The server's own collider chain is not a ghost and never was: it
                    -- is built by RR_ServerCollision, replicated to us, and there is
                    -- nothing on this client for it to belong to. Counted apart so the
                    -- stray list keeps meaning what it says.
                    if ty == "rr_collider" then
                        local near
                        for _, r in ipairs(recs) do
                            local rx, ry = recXY(r)
                            if rx then
                                local dx, dy = x - rx, y - ry
                                local d = math.sqrt(dx * dx + dy * dy)
                                if not near or d < near then near = d end
                            end
                        end
                        row.d = near
                        chain[#chain + 1] = row
                    else
                        extras[#extras + 1] = row
                    end
                end
            end
        end
    end
    print(string.format("  ghosts: records=%d -> expect %d body + %d truck (+ the collider"
        .. " chain); world has %d body, %d truck, %d collider",
        #recs, #recs, #recs * 2,
        seen.rr_loco or 0, seen.rr_truck or 0, seen.rr_collider or 0))
    print(string.format("  ghosts: object rebinds this session=%d  (each one is a chunk cycle"
        .. " that replaced the locomotive's Java object)", Client.rebinds))
    -- NO ANIMAL OBJECT AT ALL is the invisible-locomotive state, and it is a different
    -- thing from a stale square: the record is alive (sound, panel, levers all read it)
    -- and there is nothing in this client's world to draw. Printed even when the count is
    -- zero, so a clean run SAYS so instead of leaving the reader to infer it from silence.
    local missNow, missHeld = missingNow()
    local missEv, missMax, missAsked = Client.missStats()
    print(string.format("  ghosts: no animal object RIGHT NOW for %d of them%s -- that state"
        .. " IS the invisible locomotive (record alive, nothing to draw). This session:"
        .. " %d window(s) past %.0f s, longest %.1f s, %d resend request(s) sent [ask %s]",
        missNow,
        (missNow > 0) and string.format(" (longest %.1f s and counting)", missHeld / 60) or "",
        missEv, (Client.MISS_WARN_TICKS or 120) / 60, missMax / 60, missAsked,
        Client.ASK_RESEND and "ON" or "OFF"))

    -- WHERE THE ENGINE STILL HAS EACH UNIT. The reading that decides this defect: a
    -- model is drawn out of its square's pass, so a unit whose square stopped following
    -- it can stand somewhere we never put it. See the header.
    local worstLag = 0
    if #recs > 0 then
        print("  ghosts: where the ENGINE still has each unit (a model is drawn from the"
              .. " square, not from x/y):")
    end
    for _, rec in ipairs(recs) do
        local d = printLag("loco " .. tostring(rec.id) .. " body", rec.animal)
        if d > worstLag then worstLag = d end
        for i, t in ipairs(rec.trucks or {}) do
            printLag("   truck " .. i, t.animal)
        end
    end
    if worstLag > 0 then
        print(string.format("  ghosts: VERDICT -- a carbody stands %.1f tiles from the square"
              .. " the engine still has for it. A ghost carbody WITH NO BOGIES is exactly"
              .. " this: the bogies are built here and carry no square, so they follow the"
              .. " pose; the body is drawn where its square was left. Measured 2026-08-22.",
              worstLag))
    end

    -- WHAT THE SWEEP HAS ACTUALLY DONE. `shieldSweeps` existed for a session with no
    -- reader at all -- an instrument nobody can ask is the same as no instrument, which
    -- is the lesson startFactors and CabClimate.report each cost a day. Both counters
    -- are printed here because this is the report a person opens when he has just
    -- walked into something he cannot see.
    do
        local strays, resets = 0, 0
        if Client.straySweeps then strays, resets = Client.straySweeps() end
        print(string.format("  ghosts: sweeps -- %d stray invisible animal(s) removed,"
              .. " %d bogie pair(s) rebuilt after the world lost one, %d shielded."
              .. "  (stray sweep %s, threshold %d tiles)",
              strays or 0, resets or 0,
              (Client.shieldSweeps and Client.shieldSweeps()) or 0,
              (Client.STRAY_SWEEP ~= false) and "ON" or "OFF",
              math.floor(Client.GHOST_CHAIN_TILES or 0)))
        -- AND THE ONE ABOVE ALL: how many times the square had to be put back. On a
        -- healthy client this ticks up once per tile of travel and no more; a number
        -- climbing while she is PARKED means something is emptying the field faster
        -- than we fill it, which would be a different defect wearing this one's face.
        local sfix, sskip = 0, 0
        if Client.squareFixes then sfix, sskip = Client.squareFixes() end
        print(string.format("  ghosts: square repairs -- %d done, %d skipped (chunk not"
              .. " loaded)  [pin %s]. An empty `current` is why a WHOLE locomotive --"
              .. " body and both bogies -- goes invisible and stays invisible;"
              .. " sceneCullAnimals gates on it. Standing next to an invisible one:"
              .. " repairs climbing and skipped at zero means this defect, being cured."
              .. " Skipped climbing instead means her chunk is not here at all.",
              sfix or 0, sskip or 0,
              (Client.PIN_SQUARE ~= false) and "ON" or "OFF"))
        -- finding #19 (run 4): the car parts in the world against what the records hold. ORPHAN or
        -- LEAK here are the phantom walls, doors, plates and trucks standing with no car under them.
        if RR.Cars and RR.Cars.censusLines then
            local okC, lines = pcall(RR.Cars.censusLines)
            if okC and lines then for _, l in ipairs(lines) do print(l) end end
        end
        print(string.format("  one record per car: %d car(s) taken from a stale record, %d set(s) found"
              .. " doubled in the stash", (RR.Cuts and RR.Cuts.claimed) or 0, (RR.Cuts and RR.Cuts.stashDoubles) or 0))
    end

    -- The collider chain: one line when it is where it should be, and the far ones named.
    if #chain > 0 then
        local far = {}
        for _, g in ipairs(chain) do
            if not g.d or g.d > Client.GHOST_CHAIN_TILES then far[#far + 1] = g end
        end
        print(string.format("  ghosts: collider chain: %d segment(s) owned by no record (in"
            .. " multiplayer the chain is the SERVER's -- that is normal); %d of them stand"
            .. " more than %d tiles from every live locomotive",
            #chain, #far, Client.GHOST_CHAIN_TILES))
        for i = 1, math.min(#far, 4) do
            print(string.format("    rr_collider at (%.1f,%.1f)  %s from the nearest locomotive"
                  .. "  <-- either a leftover, or the record is the thing that is wrong",
                  far[i].x, far[i].y,
                  far[i].d and string.format("%.1f tiles", far[i].d)
                            or "no live record to measure against"))
        end
        if #far > 4 then print("    ... and " .. (#far - 4) .. " more") end
    elseif ownSegs > 0 then
        print(string.format("  ghosts: collider chain: %d segment(s), every one matched to a"
              .. " live record (this process builds its own chain)", ownSegs))
    end

    if #extras == 0 then
        print("  ghosts: every body and bogie in the world belongs to a live record."
              .. " If you can SEE a ghost while this line prints, read the square lag"
              .. " above: a lagging square IS the ghost, and only `square = pose`"
              .. " everywhere means the entity is gone and the MODEL is stuck.")
        return
    end
    -- THE ANGLE IS PRINTED BESIDE THE LIVE ONE'S, and that is not decoration (owner,
    -- 2026-08-17). The symptom he reported is a STATIONARY ghost that TURNS IN SYNC with
    -- the real locomotive -- something writing it a heading but not a position -- and no
    -- path in this mod does that: poseOneUnit always writes the position and writes the
    -- heading only when it changed. So the chunk-cycle diagnosis, which is proven on its
    -- own terms, does NOT predict that symptom, and one of the two has to give. (The
    -- square lag above DOES predict it, and needs no second object at all: one entity,
    -- turned by us every frame, drawn out of a square that stopped moving.)
    --
    -- Printed as a pair so the question stops being a memory and becomes a reading. Take
    -- it TWICE, with the locomotive turned between the two:
    --   * the stray's angle tracks the live one   -> something is still driving it, and
    --     the cause is not the stale handle alone;
    --   * the stray's angle is frozen             -> it is an abandoned object, which is
    --     what the stale handle and the orphan bogies produce, and the fix fits.
    local live = {}
    for _, rec in ipairs(recs) do
        local ang
        if rec.animal then pcall(function() ang = rec.animal:getDirectionAngle() end) end
        live[#live + 1] = string.format("%s=%s", tostring(rec.id),
                                        ang and string.format("%.1f", ang) or "?")
    end
    print("  ghosts: " .. #extras .. " body/bogie animal(s) belong to NO record."
          .. "  live heading(s): " .. table.concat(live, " "))
    for i = 1, math.min(#extras, 12) do
        local g = extras[i]
        print(string.format("    %s at (%.1f,%.1f) heading=%s  animalID=%s onlineID=%s  %s",
              g.ty, g.x, g.y, g.ang and string.format("%.1f", g.ang) or "?",
              tostring(g.aid), tostring(g.oid),
              g.reg and "IN the network registry (server-replicated)"
                     or "NOT in the registry (local leftover)"))
    end
    if #extras > 12 then print("    ... and " .. (#extras - 12) .. " more") end
end

--------------------------------------------------------------------------
-- clampLocalPlayer(): the local player's keep-out, from OnTick (2026-09-22). Every train the
-- last render pass drew and he is not seated in is clamped against the pose it was DRAWN at
-- (rec._ejectPose, set there and cleared at the head of each pass) -- the frame the cars'
-- u.rigid are in, and the one the player sees. OnTick fires after the engine has committed
-- this frame's step and before the draw, so the clamped position is the one drawn: no fight
-- with the walk, no input freeze (the singleplayer rule since v1.0.2, RR_Collider).
--------------------------------------------------------------------------
Client._clampAll = function(T)
    local seated = RR.Ride and RR.Ride.current
    for _, rec in ipairs(T.active) do
        local pose = rec._ejectPose
        if pose and rec ~= seated then ejectLocalPlayer(rec, pose) end
    end
    -- 4d: and out of every standing cut the render pass drew (a cut's pose is its own lastPose)
    for _, c in ipairs((RR.Cuts and RR.Cuts.active) or {}) do
        local pose = c.remote and c._ejectPose
        if pose then ejectLocalPlayer(c, pose) end
    end
end
-- one sweep for the whole pass (RR_Body.sweepBegin/End: a unit's joint ends are measured once, not once
-- per record that asks -- 2026-11-04, the per-frame toll), closed whatever a clamp throws
clampLocalPlayer = function()
    local T = RR.TrainEntity
    if not T then return end
    local B = RR.Body
    local memo = Client.EJECT_PLAYER_CULL ~= false and B and B.sweepBegin and B.sweepEnd
    if memo then B.sweepBegin() end
    local okC, err = pcall(Client._clampAll, T)
    if memo then B.sweepEnd() end
    if not okC and not Client._clampErrSaid then
        Client._clampErrSaid = true
        print("[Railroader] the local player's keep-out threw: " .. tostring(err))
    end
end

local lastMs
-- Defect (AL): the LOD gate below used to measure from `rec.animal:getX()` -- the
-- OBJECT's position -- and the only code that MOVES that object lives inside the
-- gate. So the gate measured the exact quantity its own body exists to correct,
-- and that is a latch: push the object past RENDER_RANGE once (a lag spike at
-- 400-600 ping, a chunk cycle, the engine's own remote-animal reconstruction) and
-- the pose pass stops running, `_pinX` freezes at the last point she was DRAWN at,
-- `repinBodies` writes that frozen point sixty times a second for ever, and nothing
-- can bring her back, because the only thing that could is behind the closed gate.
-- Reproduced on demand at the 2026-08-27 beta run: drive her past 100 tiles and
-- return, and she is invisible to everyone who stayed -- measured hundreds of tiles
-- behind her own record, `square=NONE`, culled, while the server's dump read
-- `chain 0.0 tiles off her pose` and `wroteTo=this object`.
--
-- Measure from `_snapX/_snapY` instead: the position out of the last SNAPSHOT,
-- written by `apply()` on the network path, which has no such latch -- the server
-- decides what to send from HER real position against the player's, so when she
-- comes back into the band the packets resume and the gate reopens on its own.
-- It freezes too while she is past FAR_RANGE (nothing is sent out there), but it
-- freezes at where she LEFT, not at where this client last drew her, and it thaws
-- the moment she returns. That difference is the whole fix.
--
-- Second half, and it is not belt-and-braces: an object stranded far from where the
-- record says she is gets posed WHATEVER the gate says. Without it an object pushed
-- out while she is beyond FAR_RANGE -- where `_snapX` is stale by definition -- would
-- latch exactly as before, in the one window the first half cannot see into.
local LOD_STRAND = 12    -- tiles: object vs record. Well past ROLLBACK_SNAP; a healthy
                         -- object never approaches it, a latched one is 100s out.
local function lodNear(rec, px, py)
    local rx, ry = rec._snapX, rec._snapY
    local a = rec.animal
    if rx then
        if a then
            local sx, sy = a:getX() - rx, a:getY() - ry
            if sx * sx + sy * sy > LOD_STRAND * LOD_STRAND then return true end
        end
    else
        if not a then return false end
        rx, ry = a:getX(), a:getY()
    end
    local dx, dy = rx - px, ry - py
    return dx * dx + dy * dy <= RENDER_RANGE * RENDER_RANGE
end

local function onRender()
    local now = 0
    if getTimestampMs then pcall(function() now = getTimestampMs() end) end
    if lastMs then
        frameDt = math.min(0.1, math.max(0.001, (now - lastMs) / 1000))
    end
    lastMs = now
    zCacheFrame = zCacheFrame + 1          -- the zombie list is read once per render frame
    local T = RR.TrainEntity
    if not T then return end
    -- run 4 #12: what this render pass is made of (sub-sections; a "/" in the name is not counted twice)
    local P = RR.Prof
    local pt = (P and P._hooked and P.enabled) and P.t0() or nil
    local function mark(name) if pt then P.add("render/" .. name, pt); pt = P.t0() end end
    local p = getPlayer()
    local px, py = p and p:getX() or 0, p and p:getY() or 0
    for _, rec in ipairs(T.active) do
        -- a train not drawn this frame (out of LOD, seated in, dead) is not clamped against:
        -- a pose kept from an earlier frame would be a wall where the train no longer is
        rec._ejectPose = nil
        if rec.animal and not rec.animal:isDead() then
            -- Doc §7 LOD: a remote loco beyond RENDER_RANGE is off-screen --
            -- skip its pose pass entirely (the record and its buffer stay warm).
            -- Measured from the RECORD, never from the object -- see lodNear, (AL).
            if lodNear(rec, px, py) then
                -- Two numbers, both of which had to be guessed at before (riderReport):
                --   drift  -- how far the engine moved the body since our last write;
                --   gap    -- how far the drawn body is from the last authoritative
                --             position, i.e. how close we sit to the engine's own
                --             10-tile animal teleport.
                -- Read from the animal directly. It used to be reconstructed out of the
                -- LOD gate's own dx/dy as a free ride -- but since (AL) that gate no
                -- longer measures the object, and an instrument derived from a number
                -- that stopped meaning what its name says is how a defect hides.
                local ax, ay = rec.animal:getX(), rec.animal:getY()
                if rec._pinX then
                    local ex, ey = ax - rec._pinX, ay - rec._pinY
                    local d = math.sqrt(ex * ex + ey * ey)
                    rec._drift = d
                    if d > Client.worstDrift then Client.worstDrift = d end
                end
                if rec._snapX then
                    local gx, gy = ax - rec._snapX, ay - rec._snapY
                    rec._snapGap = math.sqrt(gx * gx + gy * gy)
                    if rec._snapGap > Client.worstSnapGap then Client.worstSnapGap = rec._snapGap end
                end
                local pose
                if rec.derailed then
                    pose = rec.lastPose                    -- frozen wreck pose
                elseif RR.Ride and RR.Ride.current == rec then
                    -- Driven loco: render the local sim (smooth; on the local
                    -- server RTT~0 so it coincides with the server wall). v1.0.2
                    -- reverted: the server-truth buffer render made driving
                    -- visibly stuttery (20Hz segments + interp delay) for no
                    -- alignment gain on a local host.
                    local rb = rec._rollback
                    if rb and rb.to then
                        rb.t = rb.t + frameDt
                        local u = math.min(1, rb.t / rb.dur)
                        local eu = 1 - (1 - u) * (1 - u)   -- ease-out bridge
                        -- THE BRIDGE HAS TO CHASE A MOVING TARGET when the sim keeps
                        -- running under it (PREDICT_THROUGH_BRIDGE). `rb.to` is the pose
                        -- captured at the moment of the rollback; if the sim advances
                        -- while the bridge plays, ending the bridge AT that stale pose
                        -- would put back the very jump the bridge exists to hide -- one
                        -- frame later, and by v x dur. Re-sampled each frame, the blend
                        -- eases from where she was drawn to where she IS, and lands on it
                        -- exactly at u = 1.
                        local target = rb.to
                        if Client.PREDICT_THROUGH_BRIDGE then
                            target = splinePose(rec, rec.distance) or rb.to
                        end
                        pose = blendPose(rb.from, target, eu)
                        -- AND THE MILEAGE THE BOGIES RIDE ON, eased with it. `rb.from` is a
                        -- RENDER pose and may carry no `d` of its own (it can be a blend, or
                        -- a wire pose), so the starting mileage is remembered at the rollback
                        -- instead of read back off the pose -- the one number the bridge
                        -- needs and the only one that was missing.
                        if pose and pose.d == nil and rb.fromD and target.d then
                            pose.d = rb.fromD + (target.d - rb.fromD) * eu
                        end
                        if u >= 1 then rec._rollback = nil end
                    elseif rec._posFallback then
                        -- OFF OUR COPY OF THE RAILS AND IN THE SEAT. `splinePose` would
                        -- clamp a mileage that does not exist on our route to its far end
                        -- and draw her there -- which is the carbody that vanished while
                        -- the bogies stayed, in defect (AB): the model was not culled by
                        -- distance from the camera, it was being drawn five thousand tiles
                        -- away. The wire is the only thing that knows where she is, so the
                        -- driver's own view comes off the wire like everyone else's.
                        pose = rec.lastPose
                    else
                        pose = splinePose(rec, rec.distance) -- driven: local sim
                    end
                else
                    pose = bufferPose(rec)                 -- remote: snapshot interp
                end
                mark("pose")
                if pose then
                    rec.renderPose = pose
                    -- M5: the bogies, every rendered frame, off the pose the CARBODY was
                    -- just given -- not off rec.distance, which is the local sim's and
                    -- differs from the drawn pose by up to a segment while interpolating.
                    -- Outside the isServerProcess gate on purpose: the co-op host's server
                    -- half poses the body but knows nothing about trucks, so his pair has
                    -- to be pinned from here like everyone else's.
                    if RR.Trucks then
                        if not rec.trucks then pcall(RR.Trucks.onSpawn, rec, pose) end
                        pcall(RR.Trucks.update, rec, frameDt, pose)
                    end
                    mark("trucks")
                    -- 4a: THE CARS, off the SAME pose and after it (the rider-camera lesson:
                    -- one pass, one frame). A wreck's pose (built off the wire's x/y) and a
                    -- fallback pose carry no mileage the cars could hang off (pose.d nil): they
                    -- are laid along her heading, as the server lays their bodies. Outside the server-process gate like the trucks,
                    -- because the parts are this client's own; the BODY writer is not handed in
                    -- the process where the server half already writes the bodies.
                    if RR.Cars and RR.Cars.draw and rec.units and #rec.units > 1 then
                        local dRef = pose.d
                        -- 4c (E8): a WRECK's pose carries no mileage, but her record still has
                        -- the one she came off at -- the cars she did not take with her stand on
                        -- the rails there, and the ones she did lie at their own `u.wreck`
                        -- (singleplayer's rule; the server pins their bodies the same way)
                        if dRef == nil and rec.derailed and rec.distance and not rec._posFallback then
                            dRef = rec.distance
                        end
                        pcall(RR.Cars.draw, rec, frameDt, pose, dRef,
                              (not isServerProcess()) and drawCarBody or nil)
                        mark("cars draw")
                        -- 5c-2: a man riding one of these cars' decks, on the pose it was just given
                        if RR.CarInteriorClient and RR.CarInteriorClient.pinRideFor then
                            pcall(RR.CarInteriorClient.pinRideFor, rec)
                        end
                        -- Task 3.F phase 8: the zombies riding a caboose lying, on the same pose
                        if RR.EndBoarders and RR.EndBoarders.pinRideFor then
                            pcall(RR.EndBoarders.pinRideFor, rec)
                        end
                    end
                    -- her couplers AFTER the cars: they read this frame's ConsistPose solve
                    -- (RR_Trucks.poseCouplers); with no cars they stand rigid on her axis
                    mark("deck riders")
                    if RR.Trucks and RR.Trucks.poseCouplers then
                        pcall(RR.Trucks.poseCouplers, rec, frameDt, pose)
                    end
                    mark("couplers")
                    if not isServerProcess() then
                        -- Smooth the visible body locally (see applyPoseLocal note).
                        applyPoseLocal(rec, pose)
                        -- Task 3.G item 1: the body pieces off the carrier JUST written
                        if RR.BodyPieces then pcall(RR.BodyPieces.update, rec) end
                        mark("body pieces")
                        -- Force full visibility, mirroring the SP client (RR_TrainEntity):
                        -- a connected client's TestIfSeen judges the animal's ORIGIN square
                        -- only, so when that point is behind the camera/player the whole
                        -- 15-tile mesh fades out like a zombie. Pin alpha every rendered
                        -- frame so the loco stays visible ("always display"). Collider
                        -- segments are separate animals, not in T.active, so untouched.
                        -- M2: every unit is its own IsoAnimal and the engine culls
                        -- them one at a time, so the pin walks the consist -- the
                        -- head alone would leave a trailing car fading out on its
                        -- own. (SP's own note on this cull is in ENGINE_NOTES: an
                        -- origin point off screen loses the model outright.)
                        -- Defect (P): the SAME four-index helper the tick pass uses.
                        -- This is no longer the only pin -- OnRenderTick fires after the
                        -- draw, so on its own it was always one frame late -- and it is
                        -- kept for the frame after a rebind, where the object pinned on
                        -- the tick is not the object being drawn.
                        for _, u in ipairs(rec.units or { { animal = rec.animal } }) do
                            pinUnit(u.animal, unitWant(rec, u))
                        end
                        -- Pin the local player to the SAME render pose this frame
                        -- (Ride.pinRider reads rec.renderPose), so the camera and
                        -- the body ride the train; the server keeps its own
                        -- authoritative pin for the OTHER clients' view.
                        -- Task 3.H W7: the man walking on her and the zombies on her, on the pose just drawn
                        -- (singleplayer calls the same two from RR_TrainEntity, after her pose)
                        if RR.LocoWalkClient and RR.LocoWalkClient.pinFor then pcall(RR.LocoWalkClient.pinFor, rec) end
                        if RR.LocoBoarders and RR.LocoBoarders.pinFor then pcall(RR.LocoBoarders.pinFor, rec) end
                        if RR.Ride and RR.Ride.current == rec and RR.Ride.pinRider then
                            RR.Ride.pinRider(rec)
                        else
                            -- Not seated on this loco: the owner is kept OUT of the
                            -- train (the server's eject does not show locally) -- from
                            -- the NEXT OnTick, against the pose drawn here (clampLocalPlayer).
                            rec._ejectPose = pose
                        end
                        -- ...and keep the zombies THIS client simulates out of it,
                        -- seated or not (defect (C) 2026-08-17). Deliberately outside
                        -- the branch above: the case that killed a driver is a man
                        -- sitting in the cab, and his own machine is usually the one
                        -- moving the zombie that reaches him. See ejectOwnedZombies.
                        mark("body+pins")
                        ejectOwnedZombies(rec, pose)
                        mark("zombie eject")
                        -- THE PARKED-CAR WALL (defect (M) 2026-08-17). It has to be
                        -- driven from here because its own call sites are inside
                        -- RR_TrainEntity.onTick, which is dead on a connected client --
                        -- so in multiplayer the wall was never built and what players
                        -- pushed through was the server's animal chain, not a physics
                        -- shape. And it has to be a CLIENT that builds it: a dedicated
                        -- server never adds a vehicle to the Bullet world at all
                        -- (CarController.java:84-95), so only the machine driving the
                        -- car can be made to stop it. See RR_ParkedWall.update.
                        --
                        -- Cheap: five float compares while she stands still, and she is
                        -- either standing (the pose gate holds) or moving (the speed
                        -- gate returns on the third line).
                        if RR.ParkedWall then
                            pcall(RR.ParkedWall.update, rec, frameDt)
                        end
                        mark("parked wall")
                    end
                end
            end
        end
    end

    -- 4d: THE STANDING CUTS the server described to us. Drawn by RR_Cars.draw -- the one drawing
    -- rule (rigid poses as u.rigid, the parts, the couplers, `f`) -- at their own mileage on the route
    -- rebuilt from their anchor; `headPose` is unused for a record with no locomotive. Then, as for a
    -- train: the wall a car stops against (RR_ParkedWall), the zombies this client owns put outside
    -- it, and the pose its keep-out is measured in for the next OnTick (clampLocalPlayer).
    for _, c in ipairs((RR.Cuts and RR.Cuts.active) or {}) do
        c._ejectPose = nil
        if c.remote and c.route and RR.Cars and RR.Cars.draw then
            local a = c.anchor
            local dx, dy = (a and a.x or 0) - px, (a and a.y or 0) - py
            if dx * dx + dy * dy <= (RENDER_RANGE + 150) * (RENDER_RANGE + 150) then
                pcall(RR.Cars.draw, c, frameDt, a, c.distance,
                      (not isServerProcess()) and drawCarBody or nil)
                if c.lastPose and not isServerProcess() then
                    c._ejectPose = c.lastPose
                    ejectOwnedZombies(c, c.lastPose)
                    if RR.ParkedWall then pcall(RR.ParkedWall.update, c, frameDt) end
                end
            end
        end
    end

    -- v1.0.3f periodic authoritative reconcile (see the constants above).
    mark("cuts")
    recAcc = recAcc + frameDt
    if recAcc >= RECONCILE_EVERY then
        recAcc = 0
        for _, rec in ipairs(T.active) do
            -- v1.0.4 (reconcile fix): a healthy interpolation buffer plays one
            -- segment behind the newest snapshot BY DESIGN; comparing the render
            -- pose against the newest snapshot then false-triggers at speed
            -- (esp. the 5Hz MID band, where one segment > RECONCILE_DIST) and
            -- re-bases/snaps the model every RECONCILE_EVERY seconds. Only heal
            -- genuinely starved buffers: nothing playing and nothing queued.
            if rec.seg or (rec.seq and #rec.seq > 0) then
                -- buffer healthy: the render is intentionally behind -- skip.
            else
                local snap = (rec.seq and rec.seq[#rec.seq]) or rec.hold
                if snap and rec.animal and not rec.animal:isDead() then
                    -- Same gate, same reason, same helper: a starved buffer on a
                    -- latched object is precisely when the heal is needed most.
                    if lodNear(rec, px, py) then
                        local authPose
                        if rec.route and not rec._posFallback then
                            authPose = splinePose(rec, snap.distance or 0)
                        end
                        if not authPose then
                            authPose = { x = snap.x or 0, y = snap.y or 0, z = snap.z or 0,
                                         dirX = snap.dirX or 0, dirY = snap.dirY or -1 }
                        end
                        local rp = rec.renderPose
                        if rp then
                            local ex = rp.x - authPose.x
                            local ey = rp.y - authPose.y
                            local distErr = math.sqrt(ex * ex + ey * ey)
                            local cross = math.abs((rp.dirX or 0) * (authPose.dirY or 0)
                                                 - (rp.dirY or 0) * (authPose.dirX or 0))
                            if distErr > RECONCILE_DIST or cross > RECONCILE_ANG then
                                if RR.Ride and RR.Ride.current == rec then
                                    -- Driven loco: snap the SIM to authority and
                                    -- bridge the RENDER (same path as the
                                    -- snapshot rollback).
                                    local from = rec.renderPose or splinePose(rec, rec.distance)
                                    local fromD = rec.distance
                                    local gap = (snap.distance or rec.distance) - (rec.distance or 0)
                                    rec.distance = snap.distance or rec.distance
                                    rec.drive.v = snap.v or rec.drive.v
                                    rec.drive.notchEff = snap.ne or rec.drive.notchEff
                                    rec.drive.brakeLevel = snap.bl or rec.drive.brakeLevel
                                    rec._dCorr, rec._vCorr = nil, nil
                                    rec._predLock = PRED_LOCK_TIME
                                    rec.faceSign = snap.fs or rec.faceSign
                                    local to = splinePose(rec, rec.distance)
                                    if to and math.abs(gap) <= ROLLBACK_SNAP then
                                        rec._rollback = {
                                            from = from, to = to, t = 0, fromD = fromD,
                                            dur = math.max(ROLLBACK_DUR_MIN,
                                                          math.min(ROLLBACK_DUR_MAX, math.abs(gap) / RESYNC_SPEED)),
                                        }
                                    else
                                        rec._rollback = nil
                                    end
                                    print(string.format("[Railroader] reconcile driven: errD=%.2f", distErr))
                                else
                                    -- Remote loco: re-base the buffer on truth and
                                    -- apply the authoritative pose (position +
                                    -- orientation) straight to the rendered model.
                                    if rec._posFallback then
                                        reanchorRoute(rec, authPose.x, authPose.y, authPose.dirX, authPose.dirY)
                                    end
                                    resetBuffer(rec)
                                    rec.hold = snap
                                    applyPoseLocal(rec, authPose)
                                    print(string.format("[Railroader] reconcile remote: errD=%.2f", distErr))
                                end
                            end
                        end
                    end
                end
            end
        end
    end
end

Events.OnServerCommand.Add(receive)
Events.OnTick.Add(tick)
Events.OnRenderTick.Add(onRender)
RR.MPClient = Client
return Client
