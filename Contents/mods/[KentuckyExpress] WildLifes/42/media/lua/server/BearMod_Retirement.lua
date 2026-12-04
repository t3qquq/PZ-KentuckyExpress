require "BearMod_SpawnWard"
-- Server-authoritative MP and SP retirement using active setWild(false) provenance. No reflection or
-- virtual movement. Legacy unprepared virtual bears must return before removal.
BearMod = BearMod or {}
BearMod.Retirement = {refs={}, runtime={}, nextPoll=0, cursor=0,
    maxRecords=128, graceHours=30/60, spawnDistance=60, boundaryDistance=60,
    hungerPerHour=1, enabledPilot=true}

function BearMod.Retirement.enabled()
    return BearMod.Retirement.enabledPilot and not isClient()
        and BearMod.isEnabled and BearMod.isEnabled()
end

function BearMod.Retirement.store()
    local s = ModData.getOrCreate("CrazyBearRetirementV1")
    s.records=s.records or {}; s.sequence=s.sequence or 0
    return s
end

-- Retirement snapshots must not depend on optional diagnostic modules.
function BearMod.Retirement.copyPersistent(value,depth,seen)
    if depth > 12 then error("archive_depth_limit") end
    local kind=type(value)
    if kind=="number" or kind=="boolean" or kind=="string" or kind=="nil" then return value end
    if kind~="table" then error("archive_nonserializable_"..kind) end
    if seen[value] then error("archive_cycle") end
    seen[value]=true
    local copy={}
    for k,v in pairs(value) do
        if type(k)~="number" and type(k)~="string" then error("archive_key_type") end
        copy[k]=BearMod.Retirement.copyPersistent(v,depth+1,seen)
    end
    seen[value]=nil
    return copy
end

function BearMod.Retirement.reportCapability()
    if BearMod.Retirement.capabilityReported then return end
    BearMod.Retirement.capabilityReported=true
    local mode=BearMod.Retirement.enabled() and (isServer() and "mp_server_retirement" or "sp_prepared_retirement")
        or ((isClient() or isServer()) and "disabled_multiplayer"
        or "disabled_config")
    BearMod.Retirement.log(nil,"capability","mode="..mode
        .." graceMinutes="..tostring(BearMod.Retirement.graceHours*60)
        .." diagnosticsRequired=false membership=active_preparation debugRequired=false")
end

function BearMod.Retirement.log(r,event,detail)
    -- Keep safety failures visible; routine lifecycle tracing is opt-in.
    if event~="error" and event~="track_error" and event~="quarantine"
            and event~="tracking_full" and not BearMod.isDebug("AI_STATE") then return end
    print("BMRETIRE token="..tostring(r and r.token).." phase="..event.." "..(detail or ""))
end

-- Only terminal records may leave the registry. Uncertain deletion and
-- archived revenge records are identity guards, never capacity-eviction candidates.
function BearMod.Retirement.pruneCompleted()
    local t=BearMod.Retirement
    local s=t.store()
    local removed,remaining=0,0
    for token,r in pairs(s.records) do
        if r.phase=="retired" then
            s.records[token]=nil
            t.refs[token]=nil
            t.runtime[token]=nil
            removed=removed+1
        else
            remaining=remaining+1
        end
    end
    if remaining<t.maxRecords then t.capLogged=false end
    if removed>0 then
        t.log(nil,"records_pruned","removed="..removed.." remaining="..remaining)
    end
    return removed
end

function BearMod.Retirement.track(bear)
    if not BearMod.Retirement.enabled() or not bear then return end
    local d=bear:getModData()
    if not d.BearModBear or d.BearModDead or d.BearModPairTest or bear:getHealth()<=0 then return end
    local cell=getCell()
    local sq=cell and cell:getGridSquare(math.floor(bear:getX()),math.floor(bear:getY()),math.floor(bear:getZ()))
    if not cell or not cell:getObjectList():contains(bear) then return end
    if not isServer() and (not sq or not sq:getChunk()) then return end
    local s=BearMod.Retirement.store()
    local token=d.BearModRetirementToken
    if not token or not s.records[token] then
        local count=0; for _ in pairs(s.records) do count=count+1 end
        if count>=BearMod.Retirement.maxRecords then
            if not BearMod.Retirement.capLogged then
                BearMod.Retirement.capLogged=true
                BearMod.Retirement.log(nil,"tracking_full","limit=128 noEviction=true")
            end
            return -- never evict identity guards
        end
        if not token then
            s.sequence=s.sequence+1
            token="bear-"..s.sequence.."-"..getTimestampMs()
            d.BearModRetirementToken=token; d.BearModRetirementGeneration=0
        end
    end
    local r=s.records[token]
    if not r then
        r={token=token,phase="live",generation=d.BearModRetirementGeneration or 0}
        s.records[token]=r
        BearMod.Retirement.log(r,"tracked","id="..bear:getAnimalID())
    end
    if r.phase~="live" and r.phase~="spawning" then
        r.phase="quarantine" -- old original reappeared: no replacement/re-delete
        BearMod.Retirement.log(r,"quarantine","reason=unexpected_original")
        return
    end
    local previous=BearMod.Retirement.refs[token]
    if previous and previous~=bear and getCell():getObjectList():contains(previous) then
        r.phase="quarantine"; BearMod.Retirement.log(r,"quarantine","reason=duplicate_identity"); return
    end
    BearMod.Retirement.refs[token]=bear
    r.id=bear:getAnimalID(); r.x,r.y,r.z=bear:getX(),bear:getY(),bear:getZ()
    local rt=BearMod.Retirement.runtime[token] or {}; BearMod.Retirement.runtime[token]=rt
    if rt.preparedObject~=bear then
        -- Engine setWild(false) clears migrationGroup and virtualId for this
        -- domestication-capable definition; zero-ID wrappers do not merge.
        -- Preparation must happen on a live object, never on a virtual one.
        if bear:getAnimalType()~="bearmale" then return end
        bear:setWild(false)
        if bear:isWild() then return end
        d.BearModRetirementPreparation={version=1,id=r.id,token=token,generation=r.generation}
        r.preparedId=r.id; r.preparedGeneration=r.generation
        rt.preparedObject=bear
        if not isServer() then r.farSince=nil end
        BearMod.Retirement.log(r,"prepared","id="..r.id.." generation="..r.generation.." method=active_setWild_false")
    end
end

function BearMod.Retirement.pauseAI(bear)
    if not BearMod.Retirement.enabled() or not bear then return false end
    local token=bear:getModData().BearModRetirementToken
    if not token or not BearMod.Retirement.store().records[token] then return false end
    local c=getCell()
    local sq=c and c:getGridSquare(math.floor(bear:getX()),math.floor(bear:getY()),math.floor(bear:getZ()))
    return not sq or not sq:getChunk() or not c:getObjectList():contains(bear)
end

function BearMod.Retirement.playersFar(x,y,minDistance)
    if isServer() then
        local players=BearMod.NaturalSpawn.players()
        if #players==0 then return false end
        for _,p in ipairs(players) do
            if (p:getX()-x)^2+(p:getY()-y)^2 < minDistance^2 then return false end
        end
        return true
    end
    local found=false
    for i=0,getNumActivePlayers()-1 do
        local p=getSpecificPlayer(i)
        if p then
            found=true
            if (p:getX()-x)^2+(p:getY()-y)^2 < minDistance^2 then return false end
        end
    end
    return found
end

function BearMod.Retirement.lookup(r,rt)
    local offsets={{0,0},{-8,0},{8,0},{0,-8},{0,8},{-8,-8},{-8,8},{8,-8},{8,8}}
    rt.offset=rt.offset or 0
    local d=offsets[rt.offset+1]; rt.offset=(rt.offset+1)%9
    local chunk=getAnimalChunk(math.floor(r.x)+d[1],math.floor(r.y)+d[2])
    if not chunk then return nil,nil,nil,false end
    local list=chunk:getVirtualAnimals()
    if list:size()>128 then return nil,nil,nil,true end
    for i=0,list:size()-1 do
        local v=list:get(i)
        local a=v:findAnimalById(r.id)
        if a and a:getModData().BearModRetirementToken==r.token and not v:isRemoved() then
            rt.offset=0
            return a,v,chunk,false
        end
    end
    return nil,nil,nil,false
end

function BearMod.Retirement.prepared(r,a)
    local d=a:getModData(); local p=d.BearModRetirementPreparation
    return d.BearModBear and not d.BearModPairTest and a:getAnimalType()=="bearmale"
        and a:getAnimalID()==r.id and d.BearModRetirementToken==r.token
        and d.BearModRetirementGeneration==r.generation
        and r.preparedId==r.id and r.preparedGeneration==r.generation
        and type(p)=="table" and p.version==1 and p.id==r.id
        and p.token==r.token and p.generation==r.generation and not a:isWild()
end

function BearMod.Retirement.singleton(v,a,r)
    -- Provenance guard, not public enumeration of all native members. Also
    -- reject a group containing any other tracked bear (including legacy ones).
    if not BearMod.Retirement.prepared(r,a) or v:isRemoved()
            or v:findAnimalById(r.id)~=a or getCell():getObjectList():contains(a) then return false end
    for _,other in pairs(BearMod.Retirement.store().records) do
        if other.id and other.id~=r.id and v:findAnimalById(other.id) then return false end
    end
    return true
end

function BearMod.Retirement.remove(r,a,v,chunk,activeBoundary)
    if not BearMod.Retirement.prepared(r,a) then return end
    if not activeBoundary and (not chunk:getVirtualAnimals():contains(v)
            or not BearMod.Retirement.singleton(v,a,r)) then
        r.phase="quarantine"; BearMod.Retirement.log(r,"quarantine","reason=membership"); return
    end
    if activeBoundary and (not getCell():getObjectList():contains(a)
            or a:getModData().BearModRetirementToken~=r.token) then return end
    if a:getHealth()<=0 or a:getModData().BearModDead or a:isOnHook()
        or BearMod.DamageGuards[r.id] then return end
    BearMod.AttackerMemory.maintain(a,BearMod.Clock.worldAgeHours())
    BearMod.getHungerPercent(a)
    BearMod.getThirstPercent(a)
    local revenge=BearMod.RevengeHunt.bestRecord(a)
    -- Archive before any mutation. Do not retain engine userdata or active AI.
    local saved={}
    for k,value in pairs(a:getModData()) do
        if type(k)=="string" and k:sub(1,7)=="BearMod" then
            saved[k]=BearMod.Retirement.copyPersistent(value,0,{})
        end
    end
    r.data=saved; r.kind=revenge and "revenge" or "ordinary"
    r.attackerKey=revenge and revenge.attackerKey
    r.animalType=a:getAnimalType(); r.breed=a:getBreed():getName()
    r.age=a:getData():getAge(); r.nativeHealth=a:getHealth()
    r.weight=a:getData():getWeight()
    if activeBoundary then
        r.x,r.y,r.z=a:getX(),a:getY(),a:getZ()
    else
        r.x,r.y,r.z=v:getX(),v:getY(),v:getZ()
    end
    r.removalSource=activeBoundary and "active_boundary" or "native_virtual"
    r.removedHours=BearMod.Clock.worldAgeHours(); r.updatedHours=r.removedHours
    r.startHealth=tonumber(saved.BearModHealth) or 0
    local window=tonumber(saved.BearModRecoveryWindowStartHours)
    if window and r.removedHours-window<(BearMod.Health.recoveryConfig().windowHours or 24) then
        r.healed=tonumber(saved.BearModRecoveryWindowAmount) or 0
    else
        r.healed=0; saved.BearModRecoveryWindowStartHours=r.removedHours
        saved.BearModRecoveryWindowAmount=0
    end
    for _,job in ipairs(BearMod.PathJobs.queue or {}) do
        if job.bear==a then job.status="CANCELLED"; job.reason="retired" end
    end
    r.phase="deleting" -- uncertain calls never retried automatically
    BearMod.unregisterBear(a,"retirement_auto")
    -- Active animals may have moved since their last native save: preserve
    -- that owner so delete marks the old saved cell dirty. Fresh objects have
    -- no saved owner; bind their current cell as in the validated virtual path.
    if not activeBoundary or a:getLastCellSavedToX()==-2147483648
            or a:getLastCellSavedToY()==-2147483648 then
        a:setLastCellSavedTo(math.floor(r.x/256),math.floor(r.y/256))
    end
    a:delete()
    if v then v:setRemoved(true) end
    if activeBoundary and getCell():getObjectList():contains(a) then
        r.phase="quarantine"
        BearMod.Retirement.log(r,"quarantine","reason=active_delete_incomplete")
        return
    end
    r.phase="removed_verify"
    BearMod.Retirement.runtime[r.token]={offset=0,absent=0}
    BearMod.Retirement.store().naturalSpawnAfter=r.removedHours+1
    BearMod.Retirement.refs[r.token]=nil
    BearMod.Retirement.log(r,"removed","kind="..r.kind.." id="..r.id
        .." source="..r.removalSource.." awaitSave=false verifyAbsence=true")
end

function BearMod.Retirement.activeBoundaryStep(r,rt,a)
    if isServer() then
        local sq=getCell():getGridSquare(math.floor(a:getX()),math.floor(a:getY()),math.floor(a:getZ()))
        local ai=BearMod.AI[r.id]
        local stamp=ai and ai.retreatTerrainPendingAt
        local now=BearMod.Clock.now()
        local blockedRetreat=ai and ai.state=="RETREAT" and ai.retreatPhase=="ESCAPE"
            and stamp and now-stamp>=0 and now-stamp<=5000
        local eligible=(not sq or not sq:getChunk() or blockedRetreat)
            and BearMod.Retirement.playersFar(a:getX(),a:getY(),BearMod.Retirement.boundaryDistance)
            and not a:isOnHook() and not BearMod.DamageGuards[r.id]
        if not eligible then
            if r.mpFarSince then BearMod.Retirement.log(r,"boundary_cancelled","reason=loaded_or_player_near") end
            r.mpFarSince=nil
            return
        end
        local hours=BearMod.Clock.worldAgeHours()
        if not r.mpFarSince then
            r.mpFarSince=hours
            BearMod.Retirement.log(r,"boundary_grace","side=server id="..r.id.." minutes=30 terrainLoaded="..tostring(sq~=nil))
        end
        if hours-r.mpFarSince<BearMod.Retirement.graceHours then return end
        -- Same conservative identity guard as SP; native delete broadcasts removal.
        rt.offset=0
        local duplicate,_,_,capped=BearMod.Retirement.lookup(r,rt)
        if duplicate or capped then
            r.phase="quarantine"
            BearMod.Retirement.log(r,"quarantine","reason=mp_active_virtual_overlap_or_capped")
            return
        end
        BearMod.Retirement.remove(r,a,nil,nil,true)
        return
    end
    local ai=BearMod.AI[r.id]
    local stamp=ai and ai.retreatTerrainPendingAt
    local now=BearMod.Clock.now()
    local eligible=ai and ai.state=="RETREAT" and ai.retreatPhase=="ESCAPE"
        and stamp and now-stamp>=0 and now-stamp<=5000
        and BearMod.Retirement.playersFar(r.x,r.y,BearMod.Retirement.boundaryDistance)
        and not a:isOnHook() and not BearMod.DamageGuards[r.id]
    if not eligible then
        if rt.boundarySince then BearMod.Retirement.log(r,"boundary_cancelled","reason=conditions_changed") end
        rt.boundarySince=nil
        return
    end
    local hours=BearMod.Clock.worldAgeHours()
    if not rt.boundarySince then
        rt.boundarySince=hours
        BearMod.Retirement.log(r,"boundary_grace","id="..r.id
            .." minutes="..tostring(BearMod.Retirement.graceHours*60)
            .." distanceMin="..tostring(BearMod.Retirement.boundaryDistance))
    end
    if hours-rt.boundarySince<BearMod.Retirement.graceHours then return end
    -- Refuse an active/virtual overlap rather than delete a possibly shared
    -- native group. This pilot must pass save/reload testing before release.
    rt.offset=0
    local duplicate,_,_,capped=BearMod.Retirement.lookup(r,rt)
    if duplicate or capped then
        r.phase="quarantine"
        BearMod.Retirement.log(r,"quarantine","reason=active_virtual_overlap_or_capped")
        return
    end
    BearMod.Retirement.remove(r,a,nil,nil,true)
end

function BearMod.Retirement.advanceArchive(r)
    local now=BearMod.Clock.worldAgeHours()
    local elapsed=math.max(0,now-(r.updatedHours or now))
    if elapsed<=0 then return end
    local d=r.data
    local cfg=BearMod.Health.recoveryConfig()
    local maximum=tonumber(d.BearModMaxHealth) or 580
    local hunger=tonumber(d.BearModHunger) or 0
    local rate=BearMod.Retirement.hungerPerHour -- explicit pilot abstraction, no imaginary meals
    local available=math.max(0,(tonumber(cfg.convalescenceHungerExit) or 85)-hunger)/rate
    local duration=math.max(0,(r.removedHours+(tonumber(cfg.convalescenceMaximumHours) or 24))-r.updatedHours)
    local healHours=math.min(elapsed,available,duration)
    local pulse=tonumber(cfg.convalescencePulseHours) or 1
    local target=math.min(maximum,math.max(r.startHealth+maximum*(tonumber(cfg.convalescenceMinimumGainFraction) or .12),
        maximum*(tonumber(cfg.convalescenceExitHealthFraction) or .36)))
    -- Same convalescence rate and cap, elapsed game hours; no movement or food consumption.
    local cap=maximum*(tonumber(cfg.dailyCapFraction) or .30)
    local gain=math.min(healHours/pulse*maximum*(tonumber(cfg.convalescenceHealFraction) or .02),
        math.max(0,cap-(r.healed or 0)),math.max(0,target-(d.BearModHealth or 0)))
    d.BearModHealth=math.min(maximum,(d.BearModHealth or 0)+gain); r.healed=(r.healed or 0)+gain
    d.BearModRecoveryWindowAmount=(d.BearModRecoveryWindowAmount or 0)+gain
    d.BearModHunger=math.min(100,hunger+elapsed*rate)
    for _,m in pairs(d.BearModAttackerMemory or {}) do
        if m.emotion then
            local last=tonumber(m.lastMemoryDecayWorldHours) or r.updatedHours
            local strength=tonumber(m.memoryStrength) or 0
            local decay=tonumber(m.memoryDecayPerHour) or strength/math.max(1,tonumber(m.memoryDurationHours) or 72)
            m.memoryDecayPerHour=decay
            m.memoryStrength=math.max(0,strength-decay*math.max(0,now-last))
            m.lastMemoryDecayWorldHours=now
            if now>=(tonumber(m.expiresWorldHours) or math.huge) or m.memoryStrength<((BearMod.ATTACKER_MEMORY or {}).minEmotionStrength or .12) then m.emotion=nil end
        end
    end
    r.updatedHours=now
    if now>=(r.nextRecoveryReport or 0) then
        r.nextRecoveryReport=now+1
        BearMod.Retirement.log(r,"recovery","hp="..tostring(d.BearModHealth)
            .." hunger="..tostring(d.BearModHunger).." elapsedHours="..tostring(now-r.removedHours))
    end
end

function BearMod.Retirement.canReturn(r)
    local cfg=BearMod.RevengeHunt.config(); local d=r.data
    local m=(d.BearModAttackerMemory or {})[r.attackerKey]
    if not m or m.emotion~="REVENGE" or (m.memoryStrength or 0)<(cfg.minMemoryStrength or .40) then
        r.phase="retired"; r.data=nil; BearMod.Retirement.log(r,"expired"); return false
    end
    local recovery=BearMod.Health.recoveryConfig()
    local maximum=d.BearModMaxHealth or 580
    local target=math.min(maximum,math.max(r.startHealth+maximum*(recovery.convalescenceMinimumGainFraction or .12),
        maximum*(recovery.convalescenceExitHealthFraction or .36)))
    local age=BearMod.Clock.worldAgeHours()-r.removedHours
    if age<1 or (d.BearModHealth<target and age<(recovery.convalescenceMaximumHours or 24)) then return false end
    if (d.BearModHealth or 0)/math.max(1,d.BearModMaxHealth or 580)<(cfg.minHealthFraction or .35)
        or (d.BearModHunger or 0)>(cfg.maxHunger or 80) then return false end
    if not r.returnDecision then
        if m.revengeHuntDecisionEncounterHours==m.lastEncounterWorldHours
            and not d.BearModRevengeHuntActive then
            r.phase="retired"; r.data=nil
            BearMod.Retirement.log(r,"retired","reason=episode_already_decided"); return false
        end
        local chance=math.max(0,math.min(.95,(cfg.baseChance or .05)
            +(d.BearModAggression or .5)*(cfg.aggressionChance or .30)
            +(d.BearModTenacity or .5)*(cfg.tenacityChance or .28)
            +(d.BearModBoldness or .5)*(cfg.boldnessChance or .12)
            +(m.memoryStrength or 0)*(cfg.memoryChance or .25)))
        r.returnDecision=(d.BearModRevengeHuntActive or d.BearModRevengeTest or ZombRand(10000)/10000<=chance) and "accepted" or "declined"
        BearMod.Retirement.log(r,"decision","result="..r.returnDecision)
        if r.returnDecision=="declined" then r.phase="retired"; r.data=nil; return false end
    end
    local returnPlayers={}
    if isServer() then returnPlayers=BearMod.NaturalSpawn.players()
    else
        for i=0,getNumActivePlayers()-1 do returnPlayers[#returnPlayers+1]=getSpecificPlayer(i) end
    end
    for _,p in ipairs(returnPlayers) do
        if p and not p:isDead() and BearMod.AttackerMemory.identity(p)==r.attackerKey
            and tonumber(m.lastX) and tonumber(m.lastY)
            and (p:getX()-m.lastX)^2+(p:getY()-m.lastY)^2<=80^2 then return true end
    end
    return false
end

function BearMod.Retirement.spawnStep(r,rt)
    -- One small candidate per poll. Never load terrain or search a route here.
    if isServer() then
        local players=BearMod.NaturalSpawn.players()
        local active=0
        for _,bear in pairs(BearMod.Bears) do
            if BearMod.NaturalSpawn.countsActive(bear) then active=active+1 end
        end
        if #players==0 or active>=#players*2 then return end
    end
    local m=r.data.BearModAttackerMemory[r.attackerKey]
    rt.candidate=(rt.candidate or 0)+1
    local angle=(rt.candidate%24)*math.pi/12
    local radius=70+10*(math.floor(rt.candidate/24)%3)
    local x,y=math.floor(m.lastX+math.cos(angle)*radius),math.floor(m.lastY+math.sin(angle)*radius)
    if BearMod.SpawnWard.protected(x+.5,y+.5,0,"revenge") then return end
    if not BearMod.Retirement.playersFar(x,y,BearMod.Retirement.spawnDistance) then return end
    local c=getCell()
    for dx=-1,1 do for dy=-1,1 do
        local sq=c:getGridSquare(x+dx,y+dy,0)
        if not sq or not sq:getChunk() or sq:isWaterSquare() or sq:getBuilding()
            or not sq:isFree(false) then return end
    end end
    local def=AnimalDefinitions.getDef(r.animalType)
    local breed=def and def:getBreedByName(r.breed)
    if not breed then r.phase="quarantine"; return end
    r.phase="spawning"; r.spawnX,r.spawnY=x+.5,y+.5
    local a=addAnimal(c,x+.5,y+.5,0,r.animalType,breed,false)
    if not a then r.phase="quarantine"; return end
    local d=a:getModData()
    for k,value in pairs(r.data) do d[k]=BearMod.Retirement.copyPersistent(value,0,{}) end
    d.BearModStreamProbeToken=nil
    d.BearModSoloPreparation=nil
    d.BearModRetirementPreparation=nil
    d.BearModPairTest=nil
    -- Replacement has a fresh network identity; retirement identity alone persists.
    if isServer() then d.BearModNetworkToken=nil; d.BearModNetworkEpoch=nil end
    r.preparedId=nil; r.preparedGeneration=nil
    rt.preparedObject=nil
    for k in pairs(d) do
        if k:find("^BearModRetreat") or k:find("^BearModConvalesc") or k:find("^BearModRevengeHunt") then d[k]=nil end
    end
    r.generation=(r.generation or 0)+1
    d.BearModRetirementGeneration=r.generation; d.BearModRetirementToken=r.token
    a:setAgeDebug(r.age); a:setWild(false); a:setHealth(r.nativeHealth)
    a:getData():setWeight(r.weight)
    a:addToWorld()
    BearMod.setHungerPercent(a,d.BearModHunger or 0)
    if tonumber(d.BearModThirst) then BearMod.setNativeNeed(a,CharacterStat.THIRST,d.BearModThirst/100) end
    BearMod.registerBear(a)
    local record=BearMod.RevengeHunt.recordByKey(a,r.attackerKey)
    if record then
        record.revengeHuntDecisionEncounterHours=record.lastEncounterWorldHours
        record.revengeHuntDecision="accepted"
        BearMod.RevengeHunt.startReturn(a,record,BearMod.Clock.now(),false)
    end
    r.phase="live"; r.id=a:getAnimalID(); r.x,r.y,r.z=a:getX(),a:getY(),0
    r.data=nil; r.farSince=nil; r.mpFarSince=nil; r.returnDecision=nil; r.healed=nil
    rt.offset=0; rt.absent=0
    BearMod.Retirement.refs[r.token]=a
    BearMod.Retirement.log(r,"respawned","id="..r.id.." generation="..r.generation)
end

function BearMod.Retirement.step(r,rt)
    if r.phase=="retired" or r.phase=="quarantine" then return end
    if r.phase=="deleting" or r.phase=="spawning" then
        r.phase="quarantine"; BearMod.Retirement.log(r,"quarantine","reason=interrupted_operation"); return
    end
    local a=BearMod.Retirement.refs[r.token]
    -- Dead objects can leave the native active list before this round-robin
    -- poll. A positive death observation is terminal; absence alone is not.
    if r.phase=="live" and a and (a:getModData().BearModDead or a:getHealth()<=0) then
        r.phase="retired"; r.data=nil; return
    end
    if a and getCell():getObjectList():contains(a) then
        if r.phase~="live" then r.phase="quarantine"; return end
        r.x,r.y,r.z=a:getX(),a:getY(),a:getZ(); r.farSince=nil
        if a:getModData().BearModDead or a:getHealth()<=0 then r.phase="retired" end
        if r.phase=="live" then BearMod.Retirement.activeBoundaryStep(r,rt,a) end
        return
    end
    rt.boundarySince=nil
    rt.preparedObject=nil
    local virtual,chunk,capped
    a,virtual,chunk,capped=BearMod.Retirement.lookup(r,rt)
    if r.phase=="live" then
        if not a then return end
        if not BearMod.Retirement.prepared(r,a) then
            r.farSince=nil
            if not rt.unpreparedLogged then
                rt.unpreparedLogged=true
                BearMod.Retirement.log(r,"waiting_preparation","id="..r.id.." needsActiveReturn=true")
            end
            return
        end
        r.x,r.y,r.z=virtual:getX(),virtual:getY(),virtual:getZ()
        if isServer() and not BearMod.Retirement.playersFar(r.x,r.y,BearMod.Retirement.boundaryDistance) then
            r.farSince=nil; r.mpFarSince=nil
            return
        end
        -- Confirmed native virtualization starts the grace period, not distance.
        -- Keep the persisted farSince key for saves from the earlier pilot.
        local now=BearMod.Clock.worldAgeHours()
        if not r.farSince then
            r.farSince=now
            BearMod.Retirement.log(r,"virtual_grace","id="..r.id.." minutes="..(BearMod.Retirement.graceHours*60))
        end
        if now-r.farSince>=BearMod.Retirement.graceHours then BearMod.Retirement.remove(r,a,virtual,chunk) end
        return
    end
    if a then r.phase="quarantine"; BearMod.Retirement.log(r,"quarantine","reason=original_reappeared"); return end
    if capped then rt.absent=0; return end
    rt.absent=(rt.absent or 0)+1
    -- Old saves can still contain the former save-gated phase. Both versions
    -- now progress after a complete bounded absence scan, without a save event.
    if r.phase=="removed_verify" or r.phase=="removed_wait_save" then
        if rt.absent<9 then return end
        r.phase="archived"
        BearMod.Retirement.log(r,"archived","checkpoint=absence_verified awaitSave=false")
    end
    if r.kind=="ordinary" then r.phase="retired"; r.data=nil; return end
    BearMod.Retirement.advanceArchive(r)
    if rt.absent>=9 and BearMod.Retirement.canReturn(r) then BearMod.Retirement.spawnStep(r,rt) end
end

function BearMod.Retirement.tick()
    BearMod.Retirement.reportCapability()
    if not BearMod.Retirement.enabled() then return end
    local t=BearMod.Retirement
    if getTimestampMs()<t.nextPoll then return end
    t.nextPoll=getTimestampMs()+1000
    t.pruneCompleted() -- also clears terminal records restored from older saves
    for _,a in pairs(BearMod.Bears) do
        local ok,err=pcall(t.track,a)
        if not ok then t.nextPoll=getTimestampMs()+30000; t.log(nil,"track_error",tostring(err)); return end
    end
    local keys={}; for key in pairs(t.store().records) do keys[#keys+1]=key end
    table.sort(keys); if #keys==0 then return end
    t.cursor=t.cursor%#keys+1
    local key=keys[t.cursor]; local r=t.store().records[key]
    local rt=t.runtime[key] or {}; t.runtime[key]=rt
    local ok,err=pcall(t.step,r,rt)
    if not ok then r.phase="quarantine"; t.log(r,"error",tostring(err)) end
    t.pruneCompleted()
end

function BearMod.Retirement.saved()
    if not BearMod.Retirement.enabled() then return end
    for _,r in pairs(BearMod.Retirement.store().records) do
        if r.phase=="removed_verify" or r.phase=="removed_wait_save"
                or r.phase=="archived" then
            -- Diagnostic only: saving must neither unlock return nor reset
            -- recovery time, the one-time decision, or the identity generation.
            BearMod.Retirement.log(r,"checkpoint","kind=save phase="..r.phase)
        end
    end
end

Events.OnTick.Add(BearMod.Retirement.tick)
Events.OnPostSave.Add(BearMod.Retirement.saved)
-- Runtime absence proof is rebuilt naturally after loading; never treat a
-- restart as evidence that the native original has disappeared.
