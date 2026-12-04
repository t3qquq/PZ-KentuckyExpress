-- RR_DeadUnitsClient.lua -- the client's binding of RR_DeadUnits (player reports 2026-11-08,
-- ERROR_CODE 509 and Gabriel: a car's animal died, its corpse threw every frame it was drawn).
--
--   * singleplayer (and a co-op host's client half, which owns no server records): every tick, every
--     unit of every train and standing cut that is not the head is revived and shielded -- the cars'
--     half of RR_TrainEntity's keepAlive. Not on a connected client: the server owns an animal's
--     health there (RR_ServerTrain.keepUnitsFrame).
--   * every mode: every SWEEP_TICKS a corpse of ours round a unit with no live body is removed (on a
--     connected client locally -- the server broadcasts its own removal; this is the belt for a corpse
--     that reached this client anyway, since drawing one blacks the world out).
-- Opens on RR.Near.idle(): nothing to do with no railway near.
RR = RR or {}
local DC = RR.DeadUnitsClient or {}
RR.DeadUnitsClient = DC

DC.SWEEP_TICKS = DC.SWEEP_TICKS or 60
DC.ticks = 0
local recs = {}

local function connected()
    return RR.MPClient ~= nil
end

function DC.tick()
    local D = RR.DeadUnits
    if not (D and D.enabled) then return end
    local N = RR.Near
    if N and N.idle() then return end
    local B = RR.Body
    if not (B and B.records) then return end
    DC.ticks = DC.ticks + 1
    B.records(recs)
    local keep = not connected()
    local sweep = (DC.ticks % DC.SWEEP_TICKS) == 0
    local shield = RR.Cars and RR.Cars.shieldAnimal
    local remote = D.remote()
    for i = 1, #recs do
        local rec = recs[i]
        if keep then D.keep(rec, shield) end
        if sweep then D.sweepRecord(rec, remote) end
    end
end

function DC.report()
    local D = RR.DeadUnits
    if not D then print("[Railroader] dead units: RR_DeadUnits is not loaded"); return end
    D.report()
    print(string.format("[Railroader]   this client: %s, sweep every %d ticks",
        connected() and "connected (the server revives; corpses removed locally)" or "owns its records (revives cars)",
        DC.SWEEP_TICKS))
end

local function register()
    if DC._registered then return end
    DC._registered = true
    Events.OnTick.Add(DC.tick)
end
if Events and Events.OnGameStart then Events.OnGameStart.Add(register) end

print("[Railroader] RR_DeadUnitsClient.lua: loaded OK (cars kept alive; our corpses removed before they are drawn)")
return DC
