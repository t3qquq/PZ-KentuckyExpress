--***********************************************************************
-- Railroader / RR_CaboosePowerClient  --  the caboose's electricity, the engine half (SP)
--
-- The rules are shared/Railroader/RR_CaboosePower.lua (and its header carries the design); the panel's
-- click box is RR_KindCB's `panel`, found by RR_CabooseFixClient's ray. SINGLEPLAYER (and a co-op host):
-- a connected client stands down, as the rest of the caboose's furniture does -- the server half is
-- phase 9 (owner, 2026-10-12).
--
-- Every PASS seconds, for every caboose a record holds:
--   * BOOK the game hours since the last pass onto its battery (RR_CaboosePower.step): the axle when she
--     rolls above walking pace on the rails, a running generator on a square under her (RR_TankPower's
--     rule, grid held false), else the battery by the sum of the switched-on consumers. The state lives
--     on the car's own animal (rrCbCharge / rrCbLamps / rrCbFridge / rrCbAt -- a save format), so the
--     hours she stood unloaded are booked on the first pass after she streams back in.
--   * THE FRIDGE (the containers' anchor's `fridge` container): cold while it runs
--     (setCustomTemperature 0.2, set every pass -- it is not saved), and the food in it handed back the
--     age vanilla gave it for the hours it ran, by vanilla's own FridgeFactor / FoodRotSpeed
--     (RR_CaboosePower.ageCredit): vanilla's slowdown wants a real generator on the square and a
--     battery cannot pass that test. Food is credited only for passes it was IN the fridge for; after a
--     load everything there was there while she stood unloaded.
--   * THE LAMPS: while switched on and powered, a warm IsoLightSource per `cabinLamps` spot, re-made on
--     a new tile every tick she moves (a registered light cannot be moved -- RR_LightsRender).
--   * THE LIT WINDOWS (owner, 2026-10-15): while the cabin light burns (e.lit: switched on AND powered,
--     PC.litCheck) the closed body wears the kind's litSkin.on -- every pane in rr_cb's emissive key --
--     else litSkin.off (PC.applySkin, RR_LightsRender's skin swap: bound, read back, the model rebuilt
--     only when the skin really changed). Singleplayer, like all of this file.
-- THE PANEL'S MENU (addMenu, from RR_CabooseFixClient.onFill or its fallback): "Electrical panel" with
-- the lamps' and the fridge's switches and the power line as its tooltip.
-- THE INSPECT LINE (powerLine, asked by RR_DieselFluidBridge's tooltip for a car): the source and charge.
--***********************************************************************

require("Railroader/RR_CaboosePower")
require("Railroader/RR_TankPower")

RR = RR or {}
local PC = {}
RR.CaboosePowerClient = PC

local P = RR.CaboosePower

PC.enabled = true
PC.PASS = 0.25          -- s (real) between bookings
PC.GROUND_EVERY = 1.0   -- s (real) between generator probes of the squares under a standing car
PC.counts = { passes = 0, booked = 0, credited = 0, creditDays = 0, lampsMade = 0, toggles = 0, waits = 0 }

local function say(fmt, ...) print("[Railroader] caboose power: " .. string.format(fmt, ...)) end

-- TASK 3.F PHASE 9c: ON A CONNECTED CLIENT THE SERVER OWNS THE BATTERY (RR_ServerCaboose). This file then
-- books nothing, saves nothing and bills no generator: the state is the car's wire field `cb`
-- (RR_CaboosePower.unwire), and from it this client draws its own lamps, the lit windows and the panel; a
-- switch sends `cbpower { car, what }` and the server's answer comes back as `cb`. Knob PC.MP.
PC.MP = true
local function mpClient() return isClient() == true and RR.MPClient ~= nil end
local function blocked()
    if mpClient() then return not PC.MP end
    if isClient() == true then return true end
    if RR.MP and RR.MP.blocked and RR.MP.blocked() then return true end
    return false
end
PC.mpClient = mpClient
local function Fix() return RR.CabooseFixClient end
local function Int() return RR.CarInterior end

local function hoursNow()
    local h = nil
    pcall(function() h = getGameTime():getWorldAgeHours() end)
    return tonumber(h)
end

-- the car scratch lists: declared HERE, above lampTint, which reads `cars` too -- declared at the pass,
-- a function above it read the nil GLOBAL and F.cabooses built a fresh table on every call (phase 9 audit).
local cars, live = {}, {}
local function kindOf(u) return RR.Consist and RR.Consist.KINDS and RR.Consist.KINDS[u.kind or ""] end
local function hasPower(u)
    local K = kindOf(u)
    return K ~= nil and (K.fixturePanel ~= nil or K.cabinLamps ~= nil)
end

local function carPose(rec, i, u)
    local Body, Door = RR.Body, RR.CarDoor
    local bp = Body and Body.trainPose(rec, i)
    if not bp then return nil end
    return Door and Door.drawnPose(bp, u.f == true) or bp
end
local function speedOf(rec)
    if rec.isCut then return 0 end
    return (rec.drive and rec.drive.v) or 0
end

--------------------------------------------------------------------------
-- the state, cached per car id and bound to its animal's modData
--------------------------------------------------------------------------
PC.state = {}       -- car id -> { st, animal, src, ground, groundAt, seen }
local function md(u)
    if not u.animal then return nil end
    local ok, m = pcall(function() return u.animal:getModData() end)
    return ok and m or nil
end
function PC.entry(u)
    if mpClient() then
        -- the server's word, read afresh every time (the record keeps only what this client draws with)
        local e = PC.state[u.id]
        if not e then e = { src = "battery" }; PC.state[u.id] = e end
        e.animal = u.animal
        e.st, e.src = P.unwire(u.cb)
        return e
    end
    local e = PC.state[u.id]
    if e and e.animal == u.animal and u.animal ~= nil then return e end
    local m = md(u)
    if not m then return nil end
    e = { st = P.read(m), animal = u.animal, src = "none", seen = nil }
    PC.state[u.id] = e
    return e
end
--------------------------------------------------------------------------
-- THE LIT WINDOWS: the body's skin follows e.lit. A chunk cycle hands the car a fresh animal in its
-- breed's RR_CB, and PC.entry a fresh state with it, so the binding starts over by itself. The skin is
-- read back -- one that did not land is retried next tick and said once -- and the model rebuilt only
-- when the skin really changed (setSkinTextureName is cached into the ModelSlot; RR_LightsRender's
-- applySkin): wearing the wanted skin already (every fresh animal, lamps off) costs nothing.
--------------------------------------------------------------------------
PC.LIT_WINDOWS = true
PC.SKIN_WARN_AT = 60
PC.counts.skins = 0
PC.counts.skinFails = 0
function PC.applySkin(u, e)
    local K = kindOf(u)
    local a = u.animal
    -- the pair of the livery this car wears (2026-10-25); a breed with no pair of its own (`rr`, a
    -- save from before the second colour) wears the kind's default
    local L = K and K.litSkin
    if K and K.litSkins and a and RR.Cars and RR.Cars.skinOf then
        local s = e and e.breed
        if s == nil then s = RR.Cars.skinOf(u) or false; if e then e.breed = s end end
        L = (s and K.litSkins[s]) or L
    end
    if not (L and a and e) then return false end
    local want = (PC.LIT_WINDOWS and e.lit == true) and L.on or L.off
    if e.skin == want then return false end
    -- already wearing it (a fresh animal wears its breed's RR_CB): recorded, and no model rebuilt
    local bound, changed = nil, false
    pcall(function()
        local vis = a:getAnimalVisual()
        if vis:getSkinTexture() ~= want then
            vis:setSkinTextureName(want)
            changed = true
        end
        bound = vis:getSkinTexture()
    end)
    if bound ~= want then
        e.skin = nil
        e.skinTries = (e.skinTries or 0) + 1
        PC.counts.skinFails = PC.counts.skinFails + 1
        if e.skinTries == PC.SKIN_WARN_AT then
            say("caboose %s: skin '%s' will not bind (the visual says '%s') -- the windows are stuck",
                tostring(u.id), tostring(want), tostring(bound))
        end
        return false
    end
    e.skin, e.skinTries = want, 0
    if not changed then return false end
    PC.counts.skins = PC.counts.skins + 1
    pcall(a.resetModelNextFrame, a)
    return true
end

local function save(u, e)
    local m = md(u)
    if m then P.write(m, e.st) end
end

--------------------------------------------------------------------------
-- a running generator under the car: RR_TankPower's square rule, grid held false
--------------------------------------------------------------------------
local tilesSeen = {}
function PC.groundPowered(u, pose)
    local K = kindOf(u)
    local I = Int()
    if not (K and pose and I and I.toWorld) then return false end
    local cell = getCell and getCell()
    if not cell then return false end
    local half = (K.bodyLength or 10) * 0.5
    local wid = (K.bodyWidth or 3) * 0.5 - 0.3
    local z = math.floor((tonumber(pose.z) or 0) + 0.001)
    local allowExt = RR.TankPower.allowExterior()
    for k in pairs(tilesSeen) do tilesSeen[k] = nil end
    local uu = -half
    while uu <= half + 1e-6 do
        for _, ww in ipairs({ -wid, 0, wid }) do
            local x, y = I.toWorld(pose, uu, ww)
            local tx, ty = math.floor(x), math.floor(y)
            local key = tx .. "," .. ty
            if not tilesSeen[key] then
                tilesSeen[key] = true
                local sq = cell:getGridSquare(tx, ty, z)
                if sq and RR.TankPower.squarePowered(sq, allowExt, true) then return true end
            end
        end
        uu = uu + 1
    end
    return false
end

--------------------------------------------------------------------------
-- the fridge: cold while it runs, and the age handed back
--------------------------------------------------------------------------
local function sandbox(name, dflt)
    local v = nil
    pcall(function() v = SandboxVars and SandboxVars[name] end)
    return tonumber(v) or dflt
end
local function creditItem(it, days)
    local ok = pcall(function()
        if it:isFrozen() then return end
        it:updateAge()              -- vanilla's own age up to now first (lazy otherwise)
        local a = it:getAge() - days
        if a < 0 then a = 0 end
        it:setAge(a)
    end)
    if ok then PC.counts.credited = PC.counts.credited + 1 end
end
-- each(cont, fn): every item in the container and one level into a bag in it (vanilla's fridge works on
-- the outermost container, so the food in a bag in it is cooled too)
local function each(cont, fn)
    local items = cont:getItems()
    for k = 0, items:size() - 1 do
        local it = items:get(k)
        if it then
            fn(it)
            if instanceof(it, "InventoryContainer") then
                local inner = nil
                pcall(function() inner = it:getInventory() end)
                if inner then
                    local ii = inner:getItems()
                    for j = 0, ii:size() - 1 do local x = ii:get(j); if x then fn(x) end end
                end
            end
        end
    end
end
function PC.creditFridge(cont, e, hours)
    local days = P.ageCredit(hours, sandbox("FridgeFactor", 3), sandbox("FoodRotSpeed", 3))
    local seen, now = e.seen, {}
    each(cont, function(it)
        local id = nil
        pcall(function() id = it:getID() end)
        if id == nil then return end
        now[id] = true
        -- credited only for a pass it was IN the fridge for; the first pass after a load credits
        -- everything (it was all there while she stood unloaded)
        if days > 0 and instanceof(it, "Food") and (seen == nil or seen[id]) then creditItem(it, days) end
    end)
    e.seen = now
    if days > 0 then PC.counts.creditDays = PC.counts.creditDays + days end
end
local function fridgeOf(c)
    local F = Fix()
    return F and F.containerFor and F.containerFor(c.u.id, c.u.kind, "fridge") or nil
end
local function setCold(cont, on)
    pcall(function() cont:setCustomTemperature(on and P.C.COLD or 0) end)
end

--------------------------------------------------------------------------
-- THE LAMPS
--------------------------------------------------------------------------
PC.lamps = {}       -- car id -> { { ls, tx, ty, tz }, ... }
local function dropLamps(id)
    local L = PC.lamps[id]
    PC.lamps[id] = nil
    if not L then return end
    local cell = getCell and getCell()
    for _, s in ipairs(L) do
        if s.ls and cell then pcall(function() cell:removeLamppost(s.ls) end) end
    end
end
PC.dropLamps = dropLamps
function PC.lampTiles(u, pose, out)
    out = out or {}
    for k = #out, 1, -1 do out[k] = nil end
    local K = kindOf(u)
    local I = Int()
    local spots = K and K.cabinLamps
    if not (spots and pose and I) then return out end
    local deck = (K.interior and K.interior.deckZ) or 0
    local z = math.floor((tonumber(pose.z) or 0) + deck)
    for _, sp in ipairs(spots) do
        local x, y = I.toWorld(pose, sp.u or 0, sp.w or 0)
        out[#out + 1] = { tx = math.floor(x), ty = math.floor(y), tz = z }
    end
    return out
end
local tileScratch = {}
function PC.placeLamps(c, pose)
    local K = kindOf(c.u)
    local spots = K and K.cabinLamps
    local cell = getCell and getCell()
    if not (spots and cell) then return end
    local L = PC.lamps[c.u.id] or {}
    PC.lamps[c.u.id] = L
    -- only while NO window light burns in this cabin (PC.tick; with it the lamps ride on the window
    -- sources -- lampTint), so there is no daylight to match here
    local r, g, b = P.lampChannels(spots.colour, spots.level, nil)
    for k, t in ipairs(PC.lampTiles(c.u, pose, tileScratch)) do
        local cur = L[k]
        if not (cur and cur.tx == t.tx and cur.ty == t.ty and cur.tz == t.tz) then
            if cur and cur.ls then pcall(function() cell:removeLamppost(cur.ls) end) end
            local ls = nil
            pcall(function() ls = IsoLightSource.new(t.tx, t.ty, t.tz, r, g, b, spots.radius or 4) end)
            if ls and not pcall(function() cell:addLamppost(ls) end) then ls = nil end
            L[k] = ls and { ls = ls, tx = t.tx, ty = t.ty, tz = t.tz, r = r, g = g, b = b } or nil
            if ls then PC.counts.lampsMade = PC.counts.lampsMade + 1 end
        elseif cur.r ~= r or cur.g ~= g or cur.b ~= b then
            -- the colour changes IN PLACE (the engine picks it up through setLightColor)
            pcall(function() cur.ls:setR(r); cur.ls:setG(g); cur.ls:setB(b) end)
            cur.r, cur.g, cur.b = r, g, b
        end
    end
end

-- THE LAMPS AND THE WINDOW LIGHT (owner, 2026-10-12: switched on, the cabin got DARKER). Every piece of
-- the cabin is a MODEL, and a model takes at most FOUR point lights from its square's result list
-- (ModelInstance.PlayerData.updateLights) -- two lamp sources of our own in the middle of the cabin pushed
-- phase 3's brighter white window sources out of those slots. So while the window sources burn in THIS
-- cabin (the local player is in it, standing), the lamps make no source of their own: RR_CarInteriorClient
-- asks lampTint and lifts the window sources to the lamp's light, channel by channel.
function PC.windowLit(id)
    local Cl = RR.CarInteriorClient
    local d = Cl and Cl.day
    return d ~= nil and d.id == id and #(d.srcs or {}) > 0
end
-- lampTint(id, dayLevel) -> r, g, b for a window source while this car's lamps burn, else nil
function PC.lampTint(id, dayLevel)
    if not PC.enabled or blocked() then return nil end
    local e = PC.state[id]
    if not (e and e.st.lamps and e.src ~= "none") then return nil end
    local K = RR.Consist and RR.Consist.KINDS and RR.Consist.KINDS.car_cb
    local F = Fix()
    for _, c in ipairs((F and F.cabooses) and F.cabooses(cars) or {}) do
        if c.u.id == id then K = kindOf(c.u) end
    end
    local spots = K and K.cabinLamps
    if not spots then return nil end
    return P.lampChannels(spots.colour, spots.level, dayLevel)
end

--------------------------------------------------------------------------
-- THE GENERATOR'S BILL (owner, 2026-10-13): the caboose's load counts in the fuel of the generator that
-- powers it and shows in its Generator Info. Which generator: the nearest RUNNING one within its own
-- range (sandbox GeneratorTileRange) of the car, found by a scan of the squares round her and kept while
-- it still runs and stands. The load goes into IsoGenerator.totalPowerUsing through its public setter --
-- vanilla's hourly fuel draw (IsoGenerator.update) and its "Total" read that one field -- and a recompute
-- by the generator itself (anything powered near it changing) is noticed and the share added back
-- (RR_CaboosePower.genAccount). A generator met for the first time is recomputed once first, so a share
-- saved into its modData by an earlier session ("totalPowerDraw") is not counted twice.
--------------------------------------------------------------------------
PC.GEN_SCAN_EVERY = 2.0      -- s (real) between scans for a generator while none is known
PC.gens = {}                 -- "x,y,z" -> { g, rec = { set, ours }, ours, parts }
PC.counts.genScans, PC.counts.genSets, PC.counts.genRecomputed = 0, 0, 0
local function genKey(g)
    local sq = g and g:getSquare()
    if not sq then return nil end
    return sq:getX() .. "," .. sq:getY() .. "," .. sq:getZ()
end
local function genAlive(g)
    if not g then return false end
    local ok, v = pcall(function() return g:getSquare() ~= nil and g:getObjectIndex() ~= -1 and g:isActivated() end)
    return ok and v == true
end
local function fuelMult()
    local v = sandbox("GeneratorFuelConsumption", 1)
    return tonumber(v) or 1
end
function PC.genRange() return sandbox("GeneratorTileRange", 20) end
-- findGenerator(u, pose) -> the nearest running generator within its range of the car's middle (+ half
-- the car's length: its range is measured to a square under her, not to her middle)
function PC.findGenerator(u, pose)
    local K = kindOf(u)
    local cell = getCell and getCell()
    if not (K and pose and cell) then return nil end
    PC.counts.genScans = PC.counts.genScans + 1
    local R = math.ceil(PC.genRange() + (K.bodyLength or 10) * 0.5)     -- whole tiles: the loop walks squares
    local cx, cy = math.floor(pose.x), math.floor(pose.y)
    local z = math.floor((tonumber(pose.z) or 0) + 0.001)
    local best, bd = nil, nil
    for dy = -R, R do
        for dx = -R, R do
            local d2 = dx * dx + dy * dy
            if d2 <= R * R and (not bd or d2 < bd) then
                local sq = cell:getGridSquare(cx + dx, cy + dy, z)
                local g = sq and sq:getGenerator()
                if g and genAlive(g) then best, bd = g, d2 end
            end
        end
    end
    return best
end
-- the share of every caboose a generator powers this pass, then the bill
local genSum = {}
function PC.genCollect(c, e, nowS)
    -- no entry = a caboose whose body is not bound (virtual on a long run, or its chunk still loading after
    -- a reload): nothing to bill. Indexing e there threw four times a second, each with a stack dump to the
    -- log (Ricksdetrix, 2026-10-28: the stutter beside the wagons)
    if not e then return end
    if e.src ~= "ground" then e.gen = nil; return end
    if not genAlive(e.gen) then
        e.gen = nil
        if e.genScanAt == nil or nowS - e.genScanAt >= PC.GEN_SCAN_EVERY then
            e.genScanAt = nowS
            e.gen = PC.findGenerator(c.u, carPose(c.rec, c.i, c.u))
        end
    end
    local key = e.gen and genKey(e.gen)
    if not key then return end
    local raw, parts = P.genLoad(e.st)
    local s = genSum[key] or { g = e.gen, ours = 0, parts = {} }
    s.ours = s.ours + raw
    for _, p in ipairs(parts) do s.parts[p] = true end
    genSum[key] = s
end
function PC.genApply()
    local mult = fuelMult()
    -- every generator we bill, or billed last pass
    for key, s in pairs(genSum) do
        if not PC.gens[key] then
            PC.gens[key] = { g = s.g }
            pcall(function() s.g:setSurroundingElectricity() end)     -- a clean base, nothing saved of ours
        end
    end
    for key, rec in pairs(PC.gens) do
        local s = genSum[key]
        local ours = s and s.ours or 0
        rec.parts = s and s.parts or {}
        if mult > 0 and genAlive(rec.g) then
            local cur = nil
            pcall(function() cur = rec.g:getTotalPowerUsing() / mult end)
            if cur then
                if rec.rec and math.abs(cur - rec.rec.set) > 1e-5 then PC.counts.genRecomputed = PC.counts.genRecomputed + 1 end
                local total, nrec = P.genAccount(rec.rec, cur, ours)
                if math.abs(total - cur) > 1e-6 then
                    pcall(function() rec.g:setTotalPowerUsing(total) end)
                    PC.counts.genSets = PC.counts.genSets + 1
                end
                rec.rec = nrec
            end
        end
        rec.ours = ours
        if ours <= 0 then PC.gens[key] = nil end
    end
    for k in pairs(genSum) do genSum[k] = nil end
end
-- the line in the generator's info (ISGeneratorInfoWindow.getRichText -- the Info window AND the context
-- menu's tooltip both call it by name, ISWorldObjectContextMenuLogic:2112/2145): inserted above vanilla's
-- own "Gas-powered Generator (x L/h)" line, so it reads as one more powered item; the Total already holds it
function PC.genLine(g)
    local key = genKey(g)
    local rec = key and PC.gens[key]
    if not (rec and (rec.ours or 0) > 0) then return nil end
    local names = {}
    for _, p in ipairs({ "fridge", "lamps", "charge" }) do
        if rec.parts and rec.parts[p] then
            names[#names + 1] = getText(({ fridge = "IGUI_RR_CbGenFridge", lamps = "IGUI_RR_CbGenLamps",
                                           charge = "IGUI_RR_CbGenCharge" })[p])
        end
    end
    return getText("IGUI_RR_CbGenLoad", table.concat(names, ", ")) .. " (" .. P.litres(rec.ours * fuelMult()) .. " L/h)"
end
function PC.wrapGenInfo()
    local W = ISGeneratorInfoWindow
    if not (W and W.getRichText) or W.rrCabooseWrapped then return end
    W.rrCabooseWrapped = true
    local orig = W.getRichText
    W.getRichText = function(object, displayStats)
        local text = orig(object, displayStats)
        if not (PC.enabled and displayStats and type(text) == "string") then return text end
        local ok, line = pcall(PC.genLine, object)
        if not (ok and line) then return text end
        local anchor = getText("IGUI_Generator_TypeGas") .. " ("
        local at = text:find(anchor, 1, true)
        if not at then return text end
        return text:sub(1, at - 1) .. "  " .. line .. " <LINE> " .. text:sub(at)
    end
end

--------------------------------------------------------------------------
-- the pass
--------------------------------------------------------------------------
local acc = 0
local function sourceNow(c, e, pose, nowS)
    local axle = P.axle(speedOf(c.rec), c.u.wreck ~= nil)
    local ground = false
    if not axle then
        if e.groundAt == nil or nowS - e.groundAt >= PC.GROUND_EVERY then
            e.ground = PC.groundPowered(c.u, pose)
            e.groundAt = nowS
        end
        ground = e.ground == true
    else
        e.groundAt = nil      -- she rolls: the generator she stood by is behind her -- probe afresh at the next stop
    end
    return axle, ground
end
function PC.passCar(c, H, nowS)
    local e = PC.entry(c.u)
    if not e then return end
    local pose = carPose(c.rec, c.i, c.u)
    local axle, ground = sourceNow(c, e, pose, nowS)
    local st = e.st
    local cont = fridgeOf(c)
    -- a switched-on fridge whose container is not there yet (its anchor waits for its ground after a
    -- load): book nothing, or the hours she stood unloaded would be spent without crediting the food
    if st.fridge and not cont then PC.counts.waits = PC.counts.waits + 1; return end
    if st.at == nil then st.at = H end
    local dt = H - st.at
    if dt < 0 then dt = 0 end
    local powered = P.step(st, dt, axle, ground)
    st.at = H
    e.src = P.source(st, axle, ground)
    if cont then
        local on = st.fridge and e.src ~= "none"
        setCold(cont, on)
        PC.creditFridge(cont, e, st.fridge and powered or 0)
    end
    if dt > 0 then PC.counts.booked = PC.counts.booked + 1 end
    save(c.u, e)
end
function PC.tick()
    if not PC.enabled or blocked() then return end
    -- no caboose near any player (RR_Near, 2026-11-04): its battery is booked by WORLD hours (rrCbAt), so
    -- the hours spent far away are booked at the next near pass exactly as after a reload; its lamps and
    -- its generator share stand as they were
    local N = RR.Near
    if N and N.idle() then return end
    local F = Fix()
    if not (F and F.cabooses) then return end
    local list = F.cabooses(cars)
    PC.runSnaps()
    -- the lamps every tick (three integer compares unless she moved a tile)
    for k in pairs(live) do live[k] = nil end
    for _, c in ipairs(list) do
        if hasPower(c.u) then
            live[c.u.id] = true
            local e = PC.entry(c.u)
            PC.applySkin(c.u, e)
            if e and e.st.lamps and e.src ~= "none" and not PC.windowLit(c.u.id) then
                PC.placeLamps(c, carPose(c.rec, c.i, c.u))
            elseif PC.lamps[c.u.id] then
                dropLamps(c.u.id)
            end
        end
    end
    for id in pairs(PC.lamps) do if not live[id] then dropLamps(id) end end
    local dt = 0
    pcall(function() dt = getGameTime():getRealworldSecondsSinceLastUpdate() end)
    acc = acc + (dt or 0)
    if acc < PC.PASS then return end
    acc = 0
    if mpClient() then
        -- the server books; this client only notices the light changing (sharp on, sharp off)
        for _, c in ipairs(list) do
            if hasPower(c.u) then
                local e = PC.entry(c.u)
                PC.litCheck(c.u.id, e)
                PC.fireCheck(c.u.id, e)
            end
        end
        for id in pairs(PC.state) do if not live[id] then PC.state[id] = nil end end
        return
    end
    local H = hoursNow()
    if not H then return end
    local nowS = getTimestampMs() / 1000
    PC.counts.passes = PC.counts.passes + 1
    for _, c in ipairs(list) do
        if hasPower(c.u) then
            PC.passCar(c, H, nowS)
            PC.litCheck(c.u.id, PC.state[c.u.id])
            PC.fireCheck(c.u.id, PC.state[c.u.id])
            PC.genCollect(c, PC.state[c.u.id], nowS)
        end
    end
    PC.genApply()
    for id in pairs(PC.state) do if not live[id] then PC.state[id] = nil end end
end

--------------------------------------------------------------------------
-- the lines
--------------------------------------------------------------------------
local function text(key, a1, a2)
    if a2 ~= nil then return getText(key, a1, a2) end
    if a1 ~= nil then return getText(key, a1) end
    return getText(key)
end
function PC.lineFor(e)
    if not e then return nil end
    return text(P.describe(e.st, e.src))
end
-- powerLine(rec, i) -> the inspect line for a caboose unit, or nil
function PC.powerLine(rec, i)
    if not PC.enabled or blocked() then return nil end
    local u = rec and rec.units and rec.units[i]
    if not (u and u.id ~= nil and hasPower(u)) then return nil end
    return PC.lineFor(PC.entry(u))
end

--------------------------------------------------------------------------
-- THE PANEL'S MENU
--------------------------------------------------------------------------
local function carById(id)
    local F = Fix()
    for _, c in ipairs((F and F.cabooses) and F.cabooses(cars) or {}) do
        if c.u.id == id then return c end
    end
    return nil
end
--------------------------------------------------------------------------
-- THE LIGHT GOES ON AND OFF AT ONCE (owner, 2026-10-12: "it must switch sharply, not fade"). The fade is
-- the ENGINE's: a model eases a new point light in at 1/60 a frame and its ambient over ~10 frames
-- (ModelInstance.PlayerData.completeFrameLightsForFrame / updateLights), and takes the light at once only
-- on its FIRST lighting pass (bNeverDone: no playerData yet). ModelManager.Reset (resetModelNextFrame,
-- read in the live jar) releases the instance and takes a fresh one whose playerData is cleared -- so a
-- toggle resets every model of THIS caboose (and the man inside it) a moment later, after the lighting
-- (15 Hz) has the new sources in its lists: SNAP_DELAYS seconds after the click. Empty = the engine's fade.
--------------------------------------------------------------------------
PC.SNAP_DELAYS = { 0.12, 0.35 }
PC.SNAP_PLAYER = true
PC.snaps = {}          -- { { id, at }, ... }
PC.counts.snaps = 0
-- ONLY A CHARACTER IS RESET (owner's console, 2026-10-12: errors on every toggle). Something under an
-- `animal` key in the parts is not one, the call found no method, and Kahlua prints even a CAUGHT
-- exception's whole stack -- so the test comes first and nothing that could throw is called at all.
PC.counts.snapSkipped = 0
local function resetModel(a, seen)
    if a == nil or seen[a] then return end
    seen[a] = true
    if not instanceof(a, "IsoGameCharacter") then PC.counts.snapSkipped = PC.counts.snapSkipped + 1; return end
    if pcall(a.resetModelNextFrame, a) then PC.counts.snaps = PC.counts.snaps + 1 end
end
local function walkParts(t, seen, depth)
    if type(t) ~= "table" or depth > 4 then return end
    for k, v in pairs(t) do
        if k == "animal" then resetModel(v, seen)
        elseif type(v) == "table" then walkParts(v, seen, depth + 1) end
    end
end
function PC.snapModels(id)
    local c = carById(id)
    if not c then return 0 end
    local before = PC.counts.snaps
    local seen = {}
    resetModel(c.u.animal, seen)
    walkParts(c.u.parts, seen, 1)
    local Cl = RR.CarInteriorClient
    if Cl and Cl.view and Cl.view.id == id then walkParts(Cl.view.parts, seen, 1) end
    if PC.SNAP_PLAYER and Cl and Cl.cur and Cl.cur.id == id then
        local p = getSpecificPlayer and getSpecificPlayer(0)
        if p then resetModel(p, seen) end
    end
    return PC.counts.snaps - before
end
function PC.armSnap(id)
    local now = getTimestampMs() / 1000
    for _, d in ipairs(PC.SNAP_DELAYS or {}) do PC.snaps[#PC.snaps + 1] = { id = id, at = now + d } end
end
function PC.runSnaps()
    if #PC.snaps == 0 then return end
    local now = getTimestampMs() / 1000
    for k = #PC.snaps, 1, -1 do
        local s = PC.snaps[k]
        if now >= s.at then table.remove(PC.snaps, k); PC.snapModels(s.id) end
    end
end

function PC.toggle(player, id, which)
    local c = carById(id)
    local e = c and PC.entry(c.u)
    if not e then return false end
    if mpClient() then
        -- the switch is the SERVER's: asked, never flipped here; the answer arrives as `cb`. The click and
        -- the halo are the hand on the switch -- what the light then does is the server's state.
        local p = getSpecificPlayer and getSpecificPlayer(player or 0)
        if p then
            pcall(sendClientCommand, p, "RailroaderMP", "cbpower", { car = id, what = which })
            PC.counts.toggles = PC.counts.toggles + 1
            if RR.Sound and RR.Sound.cue then RR.Sound.cue(p, "LightSwitch") end
            if HaloTextHelper then
                if e.src == "none" then
                    pcall(HaloTextHelper.addBadText, p, getText("IGUI_RR_CbNoPower"))
                else
                    local on = not e.st[which]
                    local key = (which == "lamps") and (on and "IGUI_RR_CbLampsAreOn" or "IGUI_RR_CbLampsAreOff")
                        or (on and "IGUI_RR_CbFridgeIsOn" or "IGUI_RR_CbFridgeIsOff")
                    pcall(HaloTextHelper.addText, p, getText(key))
                end
            end
        end
        return true
    end
    local st = e.st
    st[which] = not st[which]
    save(c.u, e)
    PC.counts.toggles = PC.counts.toggles + 1
    local p = getSpecificPlayer and getSpecificPlayer(player or 0)
    if RR.Sound and RR.Sound.cue and p then RR.Sound.cue(p, "LightSwitch") end
    if p and HaloTextHelper then
        -- no power: the switch moves but nothing comes on or goes off -- said either way (owner, 2026-10-12:
        -- on a flat battery the OFF click said "Lights off")
        if e.src == "none" then
            pcall(HaloTextHelper.addBadText, p, getText("IGUI_RR_CbNoPower"))
        else
            local key = (which == "lamps") and (st[which] and "IGUI_RR_CbLampsAreOn" or "IGUI_RR_CbLampsAreOff")
                or (st[which] and "IGUI_RR_CbFridgeIsOn" or "IGUI_RR_CbFridgeIsOff")
            pcall(HaloTextHelper.addText, p, getText(key))
        end
    end
    -- the lamps answer at once; the fridge's cold follows on the next pass
    if which == "lamps" and not st.lamps then dropLamps(id) end
    PC.litCheck(id, e)
    PC.applySkin(c.u, e)
    return true
end
-- litCheck(id, e): the cabin light only CHANGES when whether it burns changes -- the switch on AND power.
-- Only then are the window sources made again with the new tint (a recolour in place is not relit: the
-- cached tile lighting is recalculated on the dirty flag IsoCell.addLamppost / removeLamppost set, and a
-- colour change does not) and the models snapped (SNAP_DELAYS). A click on a flat battery changes nothing
-- in the light, so it may disturb nothing (owner, 2026-10-12: it did -- the lighting moved, and settled
-- only once he walked). The same rule turns the light off sharply when the battery runs out or a
-- generator stops: PC.tick asks it after every pass. The first answer for a car only records itself.
PC.counts.litChanges = 0
function PC.litCheck(id, e)
    if not e then return false end
    local lit = e.st.lamps == true and e.src ~= "none"
    local was = e.lit
    e.lit = lit
    if was == nil or was == lit then return false end
    PC.counts.litChanges = PC.counts.litChanges + 1
    local Cl = RR.CarInteriorClient
    if Cl and Cl.dayClear and PC.windowLit(id) then Cl.dayClear() end
    PC.armSnap(id)
    return true
end
-- fireCheck(id, e): THE STOVE GOING OUT TOOK THE CABIN LAMPS WITH IT (owner, 2026-10-21: with the lamps and
-- the stove both on, a book read at night; the stove burnt out and "too dark to read" came, the lamps still
-- burning; a toggle of the lamps fixed it, with no stove at all). Same sources, different tile light --
-- the native lighting (LightingJNI, closed) loses our sources' share when the fire's own light leaves
-- (IsoFireplace.updateLightSource: removeLamppost, or life = 0 on a radius step), and only remaking them
-- puts it back, which is all the toggle did (litCheck -> dayClear). So while the lamps burn, the fire's
-- signature -- cold, or burning at vanilla's radius (F.fireRadius) -- is watched, and a change remakes the
-- cabin's light exactly as a toggle does. The first answer for a car only records itself.
PC.FIRE_RELIGHT = true     -- live: false = the fire may leave the lamps dark again
PC.counts.fireRelights = 0
function PC.fireCheck(id, e)
    if not (PC.FIRE_RELIGHT and e) then return false end
    local fix = Fix()
    local sig = "cold"
    if fix and fix.stoveHeat then
        local ok, lit, fuel = pcall(fix.stoveHeat, id)
        if ok and lit then
            local F = RR.CabooseFix
            sig = (F and F.fireRadius) and ("r" .. tostring(F.fireRadius(fuel or 0))) or "lit"
        end
    end
    local was = e.fireSig
    e.fireSig = sig
    if was == nil or was == sig or not e.lit then return false end
    PC.counts.fireRelights = PC.counts.fireRelights + 1
    local Cl = RR.CarInteriorClient
    if PC.windowLit(id) then
        if Cl and Cl.dayClear then Cl.dayClear() end
    else
        dropLamps(id)      -- PC.tick lays them again the next tick
    end
    PC.armSnap(id)
    return true
end
-- panelState(id) -> the car's power entry { st, src, ... } while its panel answers here, else nil -- the
-- V radial's two switches (RR_CabooseMenu) ask it, the same gate the panel's right-click menu has
function PC.panelState(id)
    if not PC.enabled or blocked() then return nil end
    local c = carById(id)
    return c and PC.entry(c.u) or nil
end
function PC.addMenu(context, player, id)
    if not (context and PC.enabled) or blocked() then return false end
    local c = carById(id)
    local e = c and PC.entry(c.u)
    if not e then return false end
    local st = e.st
    local line = PC.lineFor(e)
    local function tip(opt)
        local tt = ISWorldObjectContextMenu.addToolTip and ISWorldObjectContextMenu.addToolTip() or nil
        if tt and opt then tt.description = line; opt.toolTip = tt end
        return opt
    end
    local root = tip(context:addOption(getText("IGUI_RR_CbPanel"), nil, nil))
    local sub = ISContextMenu:getNew(context)
    context:addSubMenu(root, sub)
    -- the readings (owner, 2026-10-12): the source, the charge, what the switched-on things draw --
    -- greyed lines, not buttons, so the player judges the consumption before he flips a switch
    for _, ln in ipairs(P.panelLines(st, e.src)) do
        local opt = sub:addOption(text(ln[1], ln[2], ln[3]), nil, nil)
        if opt then opt.notAvailable = true end
    end
    -- each switch names its own draw, so the sum above can be checked against it
    local function sw(which, onKey, offKey)
        local label = getText(st[which] and offKey or onKey) .. " " .. getText("IGUI_RR_CbDraw", P.drawPercent(which))
        tip(sub:addOption(label, player, PC.toggle, id, which))
    end
    sw("lamps", "IGUI_RR_CbLampsOn", "IGUI_RR_CbLampsOff")
    sw("fridge", "IGUI_RR_CbFridgeOn", "IGUI_RR_CbFridgeOff")
    return true
end

--------------------------------------------------------------------------
-- report
--------------------------------------------------------------------------
function PC.report()
    print(string.format("[Railroader] caboose power: enabled=%s %s  passes %d booked %d  food credited %d (%.2f days)"
        .. "  lamps made %d  toggles %d  waited for the fridge %d  (draw: fridge %.0f %%/h, lamps %.0f %%/h; charge %.0f %%/h above %.1f m/s)",
        tostring(PC.enabled), mpClient() and "(MULTIPLAYER: the server's battery, read off `cb`)"
            or (blocked() and "(STANDING DOWN: connected client / MP guard)" or ""),
        PC.counts.passes, PC.counts.booked, PC.counts.credited, PC.counts.creditDays,
        PC.counts.lampsMade, PC.counts.toggles, PC.counts.waits,
        P.C.DRAW.fridge * 100, P.C.DRAW.lamps * 100, P.C.CHARGE * 100, P.C.V_AXLE))
    print(string.format("  relit after the stove changed: %d (FIRE_RELIGHT=%s)", PC.counts.fireRelights, tostring(PC.FIRE_RELIGHT)))
    local F = Fix()
    for _, c in ipairs((F and F.cabooses) and F.cabooses(cars) or {}) do
        if hasPower(c.u) then
            local e = PC.entry(c.u)
            if e then
                local cont = fridgeOf(c)
                local temp = "no fridge container"
                if cont then
                    pcall(function() temp = string.format("fridge %.2f (custom %.2f)", cont:getTemprature(), cont:getCustomTemperature()) end)
                end
                local h = P.hoursLeft(e.st)
                print(string.format("  caboose %s: source %s  charge %d %%  lamps %s fridge %s  load %.0f %%/h  %s  lamp sources %d  %s  at %.2f h",
                    tostring(c.u.id), e.src, P.percent(e.st), tostring(e.st.lamps), tostring(e.st.fridge),
                    P.load(e.st) * 100, h and string.format("~%.1f h on the battery", h) or "nothing on",
                    PC.lamps[c.u.id] and #PC.lamps[c.u.id] or 0, temp, e.st.at or -1))
                -- what the body WEARS, read off the animal (not our record)
                local worn = "?"
                -- not through a pcall on a nil animal: Kahlua prints a caught exception's stack (run 5:
                -- /rrreport threw here twice) -- a car whose body is not bound says so instead
                local an = c.u.animal
                if an then pcall(function() worn = tostring(an:getAnimalVisual():getSkinTexture()) end)
                else worn = "(no body bound)" end
                print(string.format("    windows: lit=%s  skin worn %s (we bound %s)  binds %d, failed %d",
                    tostring(e.lit), worn, tostring(e.skin), PC.counts.skins, PC.counts.skinFails))
            end
        end
    end
end

Events.OnTick.Add(function() if PC.enabled then PC.tick() end end)
PC.wrapGenInfo()
Events.OnGameStart.Add(PC.wrapGenInfo)

print("[Railroader] RR_CaboosePowerClient loaded (the caboose's battery, lamps and fridge -- singleplayer)")
