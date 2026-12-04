-- Server-owned, transient firearm response. No damage scaling or immunity.
BearMod = BearMod or {}
BearMod.GunResponse = {}
local G = BearMod.GunResponse
G.records = {}
-- Tuning: angleDegrees = angle from the player-to-bear line (degrees).
-- replanLockMs = minimum heading hold after each plan (1000ms = 1 second).
G.config = { burstWindowMs=1100, hits=2, angleDegrees=40, travelTimeoutMsPerTile=500,
    travelTimeoutMarginMs=1100, arrivalTolerance=.01, minBurstStaggerMs=180,
    cooldownMs=4500, mobileMs=1600, pendingMs=1800, replanLockMs=500 }

function G.log(bear, phase, detail)
    if BearMod.isDebug("AI_STATE") or BearMod.isDebug("HEALTH") then
        print("BMGUNRESPONSE id="..tostring(bear:getAnimalID())
            .." phase="..phase.." "..(detail or ""))
    end
end

function G.record(bear)
    local id=bear:getAnimalID()
    local r=G.records[id]
    if not r or r.animal~=bear then
        r={animal=bear,shots={}}
        G.records[id]=r
    end
    return r
end

function G.isApproaching(ai)
    -- RETREAT wins even if an old combatPhase remains on the AI record.
    return ai and (ai.state=="CHARGE" or (ai.state=="COMBAT"
        and BearMod.Brain.isCombat(ai,"CHARGE")))
end

function G.cancel(bear,r,reason)
    if r.pending or r.active then G.log(bear,"cancel","reason="..reason) end
    r.pending=nil; r.active=nil; r.shots={}; r.side=nil
    -- Do not overwrite the destination state's movement or animation.
    -- Keep staggerAllowedAt: firearm stagger protection also covers retreat.
end

function G.shortenBurstStagger(bear,attacker,now,shotKey)
    if not shotKey then return end
    local r=G.record(bear)
    -- Independent from evasion: retreating bears also escape burst stagger.
    local shots=r.pressureShots or {}
    r.pressureShots=shots
    local key=tostring(attacker)..":"..tostring(shotKey)
    for i=#shots,1,-1 do
        if now-shots[i].at>G.config.burstWindowMs then table.remove(shots,i)
        elseif shots[i].key==key then return end
    end
    shots[#shots+1]={key=key,at=now}
    if #shots>8 then table.remove(shots,1) end
    if #shots<G.config.hits then return end
    local stagger=BearMod.HitStaggers and BearMod.HitStaggers[bear:getAnimalID()]
    if not stagger or not stagger.firearm or not stagger.startedAt then return end
    local release=math.max(now,stagger.startedAt+G.config.minBurstStaggerMs)
    if release<stagger.untilAt then
        stagger.untilAt=release
        G.log(bear,"stagger_shortened",string.format("hits=%d elapsedMs=%.0f remainingMs=%.0f",
            #shots,now-stagger.startedAt,release-now))
    end
end

function G.onHit(bear, attacker, now, shotKey)
    G.shortenBurstStagger(bear,attacker,now,shotKey)
    local r=G.record(bear)
    if not G.isApproaching(BearMod.AI[bear:getAnimalID()]) then
        G.cancel(bear,r,"not_approaching"); return
    end
    -- Only unique authoritative shots count, not pellets/native callbacks.
    if not shotKey then return end
    local key=tostring(attacker)..":"..tostring(shotKey)
    for i=#r.shots,1,-1 do
        if now-r.shots[i].at>G.config.burstWindowMs then table.remove(r.shots,i)
        elseif r.shots[i].key==key then return end
    end
    r.shots[#r.shots+1]={key=key,at=now}
    if #r.shots>8 then table.remove(r.shots,1) end
    if r.active then
        -- Ignore hits during the direction lock, without extending it or
        -- queuing a delayed turn. A fresh hit after expiry may replan.
        if r.pending or now<(r.directionLockedUntil or 0) then return end
        -- A new confirmed shot replans from the current positions. Keep active
        -- until update consumes pending, so re-planning cannot reopen stagger.
        r.pending=now
        r.target=attacker
        r.nextEvade=now+G.config.cooldownMs
        G.log(bear,"replan","reason=hit_during_approach")
        return
    end
    if #r.shots<G.config.hits or r.pending or r.active
        or now<(r.nextEvade or 0) then return end
    if BearMod.shouldIgnorePlayers() or BearMod.BallisticsTargets[bear:getAnimalID()] then return end
    -- Bind the attacker; choose the fixed heading when movement actually starts.
    local dx,dy=bear:getX()-attacker:getX(),bear:getY()-attacker:getY()
    local distance=math.sqrt(dx*dx+dy*dy)
    if distance<2.5 or math.floor(bear:getZ())~=math.floor(attacker:getZ()) then return end
    r.target=attacker
    r.pending=now
    r.nextEvade=now+G.config.cooldownMs
    G.log(bear,"queued","hits="..#r.shots)
end

function G.canStagger(bear, now)
    local r=G.record(bear)
    if r.active or now<(r.staggerAllowedAt or 0) then
        if now>=(r.nextSuppressedLog or 0) then
            r.nextSuppressedLog=now+1000
            G.log(bear,"stagger_suppressed","damage_applied=true")
        end
        return false
    end
    return true
end

function G.staggerStarted(bear, now, duration)
    G.record(bear).staggerAllowedAt=now+duration+G.config.mobileMs
end

-- A small loaded-terrain probe only. Rechecked every actual movement step;
-- no A*, destruction, unbounded search, or escape/teleport fallback here.
function G.clear(bear, dx, dy, distance)
    local x,y,z=bear:getX(),bear:getY(),math.floor(bear:getZ())
    local nav=BearMod.Navigation
    local offsets={{0,0},{.32,0},{-.32,0},{0,.32},{0,-.32}}
    for _,o in ipairs(offsets) do
        local nx,ny=nav.storageXY(x+dx*distance+o[1],y+dy*distance+o[2])
        if not nav.safeStepSquares(x+o[1],y+o[2],nx,ny,z) then return false end
    end
    return not nav.footprintBlocked(x+dx*distance,y+dy*distance,z)
end

function G.finish(bear,r,ai,reason,detail)
    r.active=nil; r.pending=nil; r.side=nil
    -- Never restore a stale pre-hit CHARGE over a later RETREAT decision.
    G.log(bear,"finish","reason="..reason.." resume="..tostring(ai and ai.state)
        ..(detail and " "..detail or ""))
    if reason=="complete" then
        -- Keep the existing run selector and acceleration. The caller falls
        -- through to pursuit this tick, before any extra displacement here.
        if ai then ai.holdVisual=false end
        return
    end
    BearMod.finishAttackAnim(bear,"hold")
    if ai then ai.holdVisual=true end
end

function G.update(bear,now)
    local r=G.records[bear:getAnimalID()]
    if not r or (not r.pending and not r.active) then return false end
    local ai=BearMod.AI[bear:getAnimalID()]
    if BearMod.shouldIgnorePlayers() or not G.isApproaching(ai) then
        G.cancel(bear,r,"state_changed"); return false
    end
    local target=r.target
    if not target or target:isDead() or ai.target~=target
            or math.floor(target:getZ())~=math.floor(bear:getZ()) then
        G.cancel(bear,r,"target_changed"); return false
    end
    local tx,ty=target:getX()-bear:getX(),target:getY()-bear:getY()
    local targetDistance=math.sqrt(tx*tx+ty*ty)
    if targetDistance<2.5 then
        G.cancel(bear,r,"close_contact"); return false
    end
    if r.pending then
        if now-r.pending>G.config.pendingMs then
            r.pending=nil; G.log(bear,"cancel","reason=expired"); return false
        end
        -- Replans keep the same side of the current player/bear line.
        -- Only a brand-new approach may choose either side.
        local lockedSide=r.active and r.side
        local side=lockedSide or (ZombRand(2)==0 and 1 or -1)
        -- Midpoint offset (D/2)*tan(angle). A fresh hit can request another
        -- snapshot; otherwise keep the selected heading fixed.
        local fx,fy=tx/targetDistance,ty/targetDistance
        local angle=G.config.angleDegrees*math.pi/180
        local forward,lateral=math.cos(angle),math.sin(angle)
        r.travelLimit=targetDistance/(2*forward)
        local found=false
        for i=1,(lockedSide and 1 or 2) do
            local dx=fx*forward-fy*side*lateral
            local dy=fy*forward+fx*side*lateral
            if G.clear(bear,dx,dy,.65) then
                r.dx,r.dy=dx,dy; r.side=side; found=true; break
            end
            side=-side
        end
        r.pending=nil
        if not found then
            G.cancel(bear,r,lockedSide and "locked_side_blocked" or "both_sides_blocked")
            return false
        end
        r.active=true
        r.directionLockedUntil=now+G.config.replanLockMs
        r.untilAt=now+G.config.travelTimeoutMarginMs
            +r.travelLimit*G.config.travelTimeoutMsPerTile
        r.x,r.y=bear:getX(),bear:getY()
        BearMod.Attacks[bear:getAnimalID()]=nil
        BearMod.ObstacleStrikes[bear:getAnimalID()]=nil
        BearMod.PathJobs.cancelAI(ai)
        ai.pursuitPath=nil; ai.pursuitPathIndex=nil; ai.pursuitRetryAt=0
        BearMod.finishAttackAnim(bear,"run")
        BearMod.setAlertAnim(bear,nil)
        G.log(bear,"start",string.format("direction=%.3f,%.3f state=%s mode=midpoint angle=%.1f lockMs=%.0f goal=%.2f,%.2f travelLimit=%.2f offset=%.2f timeoutMs=%.0f",r.dx,r.dy,ai.state,G.config.angleDegrees,G.config.replanLockMs,r.x+r.dx*r.travelLimit,r.y+r.dy*r.travelLimit,r.travelLimit,r.travelLimit*lateral,r.untilAt-now))
    end
    local distance=math.sqrt((bear:getX()-r.x)^2+(bear:getY()-r.y)^2)
    local remaining=r.travelLimit-distance
    -- Java XY floats can round the last sub-millimetre step back to the
    -- current position. Finish before requesting that unrepresentable step.
    local arrived=remaining<=G.config.arrivalTolerance
    if arrived or now>=r.untilAt then
        G.finish(bear,r,ai,"complete",string.format("cause=%s moved=%.5f remaining=%.5f",
            arrived and "arrival" or "timeout",distance,remaining)); return false
    end
    local moved=G.move(bear,r.dx,r.dy,remaining)
    if not moved then G.finish(bear,r,ai,"blocked") end
    return true
end
