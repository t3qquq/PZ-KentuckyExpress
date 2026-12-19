--[[
    Fletcher: the bow while it's equipped.

    The bow item's hand model is invisible (WeaponSprite = FletcherEmpty); what you see is a worn
    piece skinned to the prop bones every clip animates (see "Bow rig" in CLAUDE.md):
      BowVisualRest  the whole bow on Bip01_Prop2, string straight: for every clip that isn't ours
                     (vanilla clips put Bip01_Prop1 in the right hand)
      BowVisualDraw  the string's nock on Bip01_Prop1: while aiming (our draw / hold / release clips)
    Each bow has its own pair (F.BOW_DEFS rest / drawVisual, shared/Fletcher/Gear.lua).
    Each tick, for the local player: set the FletcherBow animation variable (our AnimSets nodes
    require it), make sure the right visual is worn (or none when no bow is in hand), and keep the
    bow's arrow straight (F.syncArrow):
      empty bow  -> its AmmoType names the arrow to nock next (F.arrowFor), so R nocks that one
      nocked     -> md.fl_nocked remembers the arrow (the item's AmmoType may not survive a save)
    The visual items are created and removed here; they never stay in the inventory without a bow.

    The nocked arrow is worn too (fletcher:arrow, on Bip01_Prop1), one look per arrow type
    (ArrowVisual_<arrow>), and so is a light attached to the bow (fletcher:bowlight, on the riser: F.syncLightVisual). A crossbow is its own held model (WeaponSprite), swapped here between
    uncocked, cocked and loaded-with-that-bolt (F.crossbowSprite), following the cocking clip.
    Animation variables set here: FletcherBow (our bow nodes), FletcherBowEmpty (a hand bow with no arrow
    on the string: aiming shows the release's follow-through instead of a draw), FletcherXbow (the cocking clip:
    def.cock, else "none") and FletcherReloadSpeed (the load clips' speed: vanilla's ReloadSpeed x
    F.reloadFactor, i.e. Archery and a worn quiver).
]]

require "Fletcher/Core"
require "Fletcher/Skill"
require "Fletcher/Gear"
require "Fletcher/Reload"
require "Fletcher/Quiver"
require "Fletcher/FireLight"
require "Fletcher/BowLight"
local F = Fletcher

F.BOWS, F.VISUALS = {}, {}
for fullType, def in pairs(F.BOW_DEFS) do
    F.BOWS[fullType] = true                 -- every launcher (crossbows too: arrow sync, stats, shots)
    if def.rest then
        F.VISUALS[def.rest] = true
        F.VISUALS[def.drawVisual] = true
    end
end

local location
local function bowLocation()
    location = location or ItemBodyLocation.get(ResourceLocation.of("fletcher:bow"))
    return location
end

function F.equippedBow(player)
    local item = player:getPrimaryHandItem()
    if item and F.BOWS[item:getFullType()] then return item end
    return nil
end

--- The visual a player should wear now: draw while aiming a bow, rest while holding one, else none.
function F.wantedVisual(player, bow, def, loading, aiming)
    if bow == nil then bow = F.equippedBow(player) end           -- (F.syncBow passes what it worked out)
    def = bow and (def or F.bowDef(bow))
    local hand = def ~= nil and def.kind == "bow"
    local taking = F.equipping[player]
    if not hand and taking and F.BOW_DEFS[taking] then
        return F.BOW_DEFS[taking].rest                       -- being taken off the shoulder
    end
    if not hand then return nil end                              -- crossbows are their own held model
    -- nocking (also while aiming): the Rest model. The Draw model's string and bending limbs follow
    -- Bip01_Prop1, which the nock clip carries to the quiver and turns with the arrow
    if loading == nil then loading = player:getVariableBoolean("isLoading") end
    if loading then return def.rest end
    if aiming == nil then aiming = player:isAiming() end
    return aiming and def.drawVisual or def.rest
end

F.ARROW_VISUAL = "Fletcher.ArrowVisual"           -- fallback look (an arrow type without its own)
F.ARROW_VISUALS = { [F.ARROW_VISUAL] = true }     -- every arrow visual (fletcher:arrow)
for _, v in ipairs(F.FIRE_LIT_VISUALS or {}) do F.ARROW_VISUALS[v] = true; F.VISUALS[v] = true end
for _, def in pairs(F.ARROW_DEFS) do                       -- (bomb arrows' own burning looks: def.litVisuals)
    for _, v in ipairs(def.litVisuals or {}) do F.ARROW_VISUALS[v] = true; F.VISUALS[v] = true end
end
F.VISUALS[F.ARROW_VISUAL] = true
for t, def in pairs(F.ARROW_DEFS) do
    if def.family == "arrow" then
        local v = "Fletcher.ArrowVisual_" .. (def.base or t):match("%.(.+)$")
        if getScriptManager():getItem(v) then
            def.visual = v
            F.ARROW_VISUALS[v] = true
            F.VISUALS[v] = true
        end
    end
end
-- a light on a bow (#56, shared/Fletcher/BowLight.lua): worn on a stabilizer bar out of the riser (fletcher:bowlight),
-- one look per light (F.LIGHT_LOOKS), lens dark or lit (animation/scripts/bow_lights.py). Crossbows show theirs on the held model (ModelWeaponPart).
F.LIGHT_VISUALS = {}
for _, look in pairs(F.LIGHT_LOOKS or {}) do
    for _, st in ipairs({ "Off", "On" }) do F.LIGHT_VISUALS["Fletcher.BowLightVisual_" .. look .. "_" .. st] = true end
end

--- The light visual for a held bow (nil: none: no light, or not a hand bow)
function F.lightVisualFor(bow, def)
    if not (def and def.kind == "bow" and bow and bow.getActiveLight) then return nil end
    local l = bow:getActiveLight()                      -- (F.bowLight, with the def already known)
    if not l then return nil end
    local look = F.LIGHT_LOOKS[l:getFullType()]
    if not look then return nil end                     -- (another mod's light: no look of ours)
    return "Fletcher.BowLightVisual_" .. look .. "_" .. (l:isActivated() and "On" or "Off")
end

F.equipping = F.equipping or {}          -- character -> bow type being equipped / unequipped
F.loadingSince = F.loadingSince or {}

local arrowLocation
local function arrowSlot()
    arrowLocation = arrowLocation or ItemBodyLocation.get(ResourceLocation.of("fletcher:arrow"))
    return arrowLocation
end

--- The speed our load clips play at for this character and launcher (FletcherReloadSpeed)
function F.reloadSpeed(player, bow)
    return math.max(0.05, player:getVariableFloat("ReloadSpeed", 1.0)) * (bow and F.reloadFactor(player, bow) or 1.0)
end

--- How far through its load clip the character is (0..1+), or nil when not loading. Call once a
--- tick (F.syncBow does): it remembers when the load started.
function F.loadProgress(player, bow, now, loading)
    local key = player:getPlayerNum()
    if loading == nil then loading = player:getVariableBoolean("isLoading") end
    if not (bow and loading) then
        F.loadingSince[key] = nil
        return nil
    end
    F.loadingSince[key] = F.loadingSince[key] or now
    return (now - F.loadingSince[key]) / (F.loadSeconds(bow) * 1000 / F.reloadSpeed(player, bow))
end

--- Should the character show an arrow (the nocked / in-hand arrow piece on Bip01_Prop1)? While a bow
--- holds one, and while nocking once the hand has drawn it from the quiver (the nock clip takes it
--- out at F.NOCK_GRAB of its F.NOCK_SECONDS). progress: F.loadProgress.
F.NOCK_GRAB = 0.47                  -- the hand is at the quiver at frame 14 of the nock clip
function F.wantsArrow(player, bow, progress, chambered)
    if not (bow and F.isHandBow(bow)) then return false end
    if chambered == nil then chambered = bow:isRoundChambered() end
    if chambered then return true end
    -- (loaded, the rack that chambers it still to come: the arrow is on the bow. Up to 0.12.1 the look went off for
    -- those few frames between the load clip's end and the rack, and came back: two model rebuilds per nock)
    if bow:getCurrentAmmoCount() > 0 then return true end
    return progress ~= nil and progress * F.NOCK_SECONDS >= F.NOCK_GRAB
end

-- Bows and crossbows slung on the back (0.6.1: AttachmentType = Rifle, vanilla's Back slot; attached
-- weapons weigh 30 percent less). The game draws an attached weapon with its WeaponSprite, placed like a
-- rifle: each launcher gets a model built for that (bows.py / crossbows.py <prefix>_Back: a bow upright
-- with its string toward the body, a crossbow rolled so the prod lies across the back). Back in the
-- hands: a bow its invisible held model again (the worn visual is the bow you see), a crossbow its own
-- (F.syncCrossbowSprite). Every client does this for every player it sees (a WeaponSprite is the item's
-- own field: other clients' copies keep the script's).
F.BACK_SPRITES = { ["Fletcher.SimpleBow"] = "Fletcher.FletcherBow_Back", ["Fletcher.Longbow"] = "Fletcher.FletcherLongbow_Back",
                   ["Fletcher.RecurveBow"] = "Fletcher.FletcherRecurve_Back", ["Fletcher.PVCBow"] = "Fletcher.FletcherPVCBow_Back", ["Fletcher.BoardBow"] = "Fletcher.FletcherBoardBow_Back", ["Fletcher.HockeyBow"] = "Fletcher.FletcherHockeyBow_Back", ["Fletcher.TapedRecurveBow"] = "Fletcher.FletcherTapedRecurve_Back", ["Fletcher.CompoundBow"] = "Fletcher.FletcherCompound_Back",
                   ["Fletcher.HandCrossbow"] = "Fletcher.FletcherHandCrossbow_Back", ["Fletcher.LeverCrossbow"] = "Fletcher.FletcherLeverCrossbow_Back",
                   ["Fletcher.CrankCrossbow"] = "Fletcher.FletcherCrankCrossbow_Back" }
-- over a worn bag (vanilla's "Rifle On Back with Bag" turns a rifle across the pack): bows have a copy
-- turned back upright and set out onto the pack (bows.py BACK_BAG_BOW); crossbows look right as they are
F.BACK_BAG_SPRITES = { ["Fletcher.SimpleBow"] = "Fletcher.FletcherBow_BackBag", ["Fletcher.Longbow"] = "Fletcher.FletcherLongbow_BackBag",
                       ["Fletcher.RecurveBow"] = "Fletcher.FletcherRecurve_BackBag", ["Fletcher.PVCBow"] = "Fletcher.FletcherPVCBow_BackBag", ["Fletcher.BoardBow"] = "Fletcher.FletcherBoardBow_BackBag", ["Fletcher.HockeyBow"] = "Fletcher.FletcherHockeyBow_BackBag", ["Fletcher.TapedRecurveBow"] = "Fletcher.FletcherTapedRecurve_BackBag", ["Fletcher.CompoundBow"] = "Fletcher.FletcherCompound_BackBag" }
F.HELD_SPRITE = "Fletcher.FletcherEmpty"

--- Bring a character's launchers' WeaponSprites in line: on the back, the back model; a bow in the
--- hands, the invisible held one (a crossbow in the hands: F.syncCrossbowSprite). True if one changed.
--- A character's (player's or zombie's) attached launchers -> their back models (over a bag: a bow's
--- _BackBag copy). The held item is skipped. True if one changed.
function F.syncAttachedSprites(character, held)
    local changed = false
    local list = character:getAttachedItems()
    for i = 0, (list and list:size() or 0) - 1 do
        local att = list:get(i)
        local it = att:getItem()
        local back = it and F.BACK_SPRITES[it:getFullType()]
        if back and it ~= held then
            local loc = att:getLocation()
            if loc and loc:find("with Bag", 1, true) then back = F.BACK_BAG_SPRITES[it:getFullType()] or back end
            if it:getWeaponSprite() ~= back then it:setWeaponSprite(back); changed = true end
        end
    end
    return changed
end

-- The Back Quiver's worn look (0.7). The quiver item has no model of its own: a hidden look item is
-- worn with it at fletcher:backquiverlook, on the back or set out onto a worn backpack (the same line
-- further out: gear_visuals.py BACK_QUIVER_BAG), like the bow's worn visual. (An item's ItemVisual
-- can't be re-pointed: InventoryItem.getVisual() resets its clothing item from the script each call.)
-- Local players only; other clients see it as the synced clothing it is.
F.BACK_QUIVER_LOOK = { back = "Fletcher.BackQuiverLook", bag = "Fletcher.BackQuiverLookBag" }
F.BACK_QUIVER_LOOKS = { ["Fletcher.BackQuiverLook"] = true, ["Fletcher.BackQuiverLookBag"] = true }
local packLocation, lookLocation
function F.wantedBackQuiverLook(player)
    if not (F.wornBackQuiver and F.wornBackQuiver(player)) then return nil end
    packLocation = packLocation or ItemBodyLocation.get(ResourceLocation.of("base:back"))
    return player:getWornItem(packLocation) and F.BACK_QUIVER_LOOK.bag or F.BACK_QUIVER_LOOK.back
end

--- Wear the right look item (or none). True if it changed.
function F.syncBackQuiverLook(player)
    lookLocation = lookLocation or ItemBodyLocation.get(ResourceLocation.of("fletcher:backquiverlook"))
    local want = F.wantedBackQuiverLook(player)
    local cur = player:getWornItem(lookLocation)
    if (cur and cur:getFullType()) == want then return false end
    local inv = player:getInventory()
    local items = inv:getItems()
    for i = items:size() - 1, 0, -1 do                    -- the old look, and any stray copy
        local it = items:get(i)
        if F.BACK_QUIVER_LOOKS[it:getFullType()] then
            if player:isEquippedClothing(it) then player:removeWornItem(it, false) end
            inv:Remove(it)
        end
    end
    if cur and cur:getContainer() then cur:getContainer():Remove(cur) end
    if want then
        local it = inv:AddItem(want)
        player:setWornItem(lookLocation, it)
    end
    player:resetModelNextFrame()
    return true
end

function F.syncBowSprites(player)
    local changed = false
    local function want(item, sprite)
        if item:getWeaponSprite() ~= sprite then item:setWeaponSprite(sprite); changed = true end
    end
    local held = player:getPrimaryHandItem()
    if F.syncAttachedSprites(player, held) then changed = true end
    if held and F.BACK_SPRITES[held:getFullType()] then
        if F.isHandBow(held) then
            want(held, F.HELD_SPRITE)
        elseif held:getWeaponSprite() == F.BACK_SPRITES[held:getFullType()] then
            want(held, F.crossbowSprite(held) or held:getScriptItem():getWeaponSprite())   -- (off the back: its own again)
        end
    end
    if changed then player:resetModelNextFrame() end
    return changed
end

--- A warm light round an archer whose fire arrow burns (a lamppost light source moved with them)
F.fireLights = F.fireLights or {}           -- player -> { light, x, y, z }
function F.syncFireLight(player, bow)
    local want = F.showsLit(player, bow)
    local cur = F.fireLights[player]
    local x, y, z = math.floor(player:getX()), math.floor(player:getY()), math.floor(player:getZ())
    if cur and (not want or cur.x ~= x or cur.y ~= y or cur.z ~= z) then
        pcall(function() getCell():removeLamppost(cur.light) end)
        F.fireLights[player] = nil
        cur = nil
    end
    if want and not cur then
        local L = F.LIGHT.light
        local ok, light = pcall(function()
            local l = IsoLightSource.new(x, y, z, L.r, L.g, L.b, L.radius)
            getCell():addLamppost(l)
            return l
        end)
        if ok and light then F.fireLights[player] = { light = light, x = x, y = y, z = z } end
    end
end

--- Is the rag of the fire arrow on this bow burning (lit, or the light action past its catch)?
function F.showsLit(player, bow)
    if not (bow and F.fireNocked and F.fireNocked(bow)) then return false end
    if F.isLit(bow) then return true end
    local l = player and F.lighting and F.lighting[player]
    return l ~= nil and l.bow == bow and getTimestampMs() - l.at >= F.LIGHT.catchAt * F.LIGHT.seconds * 1000
end

--- The arrow visual for a bow: its nocked arrow's look (a burning fire arrow: one flame frame of
--- F.FIRE_LIT_VISUALS, cycled every F.LIT_LOOK_MS), or the one it's nocking
F.LIT_LOOK_MS = 600         -- (each frame is a worn-item swap and a model rebuild: slower than F.LIGHT.flickerMs)
function F.arrowVisualFor(bow, player, chambered)
    if chambered == nil then chambered = bow:isRoundChambered() end
    local arrow = chambered and bow:getModData().fl_nocked or F.bowArrow(bow)
    local def = F.ARROW_DEFS[arrow or ""]
    if player and F.showsLit(player, bow) then
        -- (Kahlua's % is wrong on numbers this big: the remainder by floor division)
        local frames = def and def.litVisuals or F.FIRE_LIT_VISUALS
        local n = #frames
        local t = math.floor(getTimestampMs() / F.LIT_LOOK_MS)
        return frames[t - math.floor(t / n) * n + 1]
    end
    return def and def.visual or F.ARROW_VISUAL
end

--- Wear this arrow visual (fullType; true = the fallback look), or none (nil / false)
-- What each player last wore in Fletcher's slots (F.syncBow's per-tick sync trusts it: asking the game
-- what's worn searches every worn item; a full sync, every F.BOW_SLOW_SYNC_MS, asks again)
F.wornMemo = F.wornMemo or {}
local function memoOf(player)
    local m = F.wornMemo[player]
    if not m then m = {}; F.wornMemo[player] = m end
    return m
end

--- Did a wrapped vanilla function stop reaching Fletcher? (Another mod replaced it later without calling the original:
--- the bow loads, but Fletcher never saw it.) Single player only: on a server the reload's loadAmmo runs there. A bow
--- that became loaded while a vanilla reload of that bow was running, with Fletcher's loadAmmo wrapper not run in the
--- last few seconds: recorded once, naming the file the function comes from now. From F.syncBow, every sync.
F.CANARY_MS = 5000
function F.hookCanary(player, bow, m, now, chambered)
    if isClient() or not bow then m.canaryReload, m.canaryLoaded = nil, nil return end
    if chambered == nil then chambered = bow:isRoundChambered() end
    local loaded = chambered or bow:getCurrentAmmoCount() > 0
    local reloading = m.canaryReload
    if not loaded then                      -- (the queue is read while the bow is empty: the state a load starts from)
        local q = ISTimedActionQueue.getTimedActionQueue(player).queue
        local a = q and q[1]
        reloading = a ~= nil and a.Type == "ISReloadWeaponAction" and a.gun == bow
    end
    if loaded and m.canaryLoaded == false and m.canaryReload then
        local ran = F.hookRan and F.hookRan["ISReloadWeaponAction.loadAmmo"]
        if not ran or now - ran > F.CANARY_MS then
            local path = getFilenameOfClosure and getFilenameOfClosure(ISReloadWeaponAction.loadAmmo)
            F.recordProblem("ISReloadWeaponAction.loadAmmo bypassed", "a bow loaded without Fletcher's reload hook running: "
                .. tostring(path or "?") .. " replaces it without calling the original (the nocked arrow and its fletching aren't tracked)")
        end
    end
    m.canaryReload, m.canaryLoaded = reloading, loaded
end

--- A look just put on (the bow, the nocked arrow, a bow light): is a worn item's slot set to hide its slot? (Another
--- mod's hide rule, like Better Dressed - Transmog's: the look is worn but never drawn.) Recorded once per slot and
--- hider (F.recordProblem, shown by the compatibility check). Only when a look changes, never per tick.
function F.checkLookHidden(player, look)
    local group = BodyLocations.getGroup("Human")
    local mine = look and look:getBodyLocation()
    if not (group and mine) then return nil end
    local worn = player:getWornItems()
    for i = 0, worn:size() - 1 do
        local w = worn:get(i)
        local loc = w:getLocation()
        if loc ~= mine and group:isHideModel(loc, mine) then
            local item = w:getItem()
            F.recordProblem("hidden " .. tostring(mine), "worn " .. tostring(item and item:getFullType()) .. " (slot "
                .. tostring(loc) .. ") hides Fletcher's " .. tostring(mine) .. ": " .. tostring(look:getFullType()) .. " isn't drawn")
            return item
        end
    end
    return nil
end

--- Wear the arrow visual `want` (true: the default one; nil: none). quick: the per-tick sync (the last
--- known worn one is trusted; anything else asks the game)
function F.syncArrowVisual(player, want, quick)
    if want == true then want = F.ARROW_VISUAL end
    local m = memoOf(player)
    if quick and m.arrowKnown and m.arrow == (want or false) then return false end
    local current = player:getWornItem(arrowSlot())
    m.arrowKnown, m.arrow = true, want or false
    if (current and current:getFullType() or nil) == (want or nil) then return false end
    local inv = player:getInventory()
    if current then
        player:removeWornItem(current, false)
        inv:Remove(current)
        m.arrowLooks = m.arrowLooks or {}               -- (kept to wear again: a lit arrow cycles its frames)
        m.arrowLooks[current:getFullType()] = current
    end
    if want then
        local it = m.arrowLooks and m.arrowLooks[want]
        if it and it:getContainer() == nil then
            inv:AddItem(it)                             -- (the same look item again, not a new one per swap)
        else
            it = inv:AddItem(want)
        end
        if m.arrowLooks then m.arrowLooks[want] = nil end
        player:setWornItem(it:getBodyLocation(), it)
        pcall(F.checkLookHidden, player, it)
    end
    player:resetModelNextFrame()
    return true
end

local lightLocation
local function lightSlot()
    lightLocation = lightLocation or ItemBodyLocation.get(ResourceLocation.of("fletcher:bowlight"))
    return lightLocation
end

--- Wear this bow-light visual (fullType), or none (nil). quick: as F.syncArrowVisual
function F.syncLightVisual(player, want, quick)
    local m = memoOf(player)
    if quick and m.lightKnown and m.light == (want or false) then return false end
    local current = player:getWornItem(lightSlot())
    m.lightKnown, m.light = true, want or false
    if (current and current:getFullType() or nil) == (want or nil) then return false end
    local inv = player:getInventory()
    if current then
        player:removeWornItem(current, false)
        if current:getContainer() then current:getContainer():Remove(current) end
    end
    -- (strays: a look left in the inventory by a crash or an old save)
    local items = inv:getItems()
    for i = items:size() - 1, 0, -1 do
        local it = items:get(i)
        if F.LIGHT_VISUALS[it:getFullType()] and not player:isEquippedClothing(it) then inv:Remove(it) end
    end
    if want then
        local it = inv:AddItem(want)
        player:setWornItem(it:getBodyLocation(), it)
        pcall(F.checkLookHidden, player, it)
    end
    player:resetModelNextFrame()
    return true
end

--- The held model a crossbow should show: uncocked, cocked (the string on the nut, no bolt yet), or
--- loaded with its bolt (<base>_<BoltItem>: animation/scripts/crossbows.py). progress: F.loadProgress.
F.XBOW_BASE = F.XBOW_BASE or {}
function F.crossbowSprite(bow, progress)
    local def = F.bowDef(bow)
    local cock = def and def.cock and F.COCK[def.cock]
    if not cock then return nil end
    local t = bow:getFullType()
    if not F.XBOW_BASE[t] then
        local script = getScriptManager():getItem(t)
        F.XBOW_BASE[t] = script and script:getWeaponSprite() or nil
    end
    local base = F.XBOW_BASE[t]
    if not base then return nil end
    local loaded = bow:isRoundChambered() or bow:getCurrentAmmoCount() > 0
    local bolt
    if loaded then
        bolt = bow:getModData().fl_nocked or F.bowArrow(bow)
    elseif progress and progress >= cock.bolt then
        bolt = F.bowArrow(bow)
    elseif progress and progress >= cock.cocked then
        return base .. "_Cocked"
    end
    if bolt then
        local bd = F.ARROW_DEFS[bolt]
        return base .. "_" .. ((bd and bd.base) or bolt):match("%.(.+)$")      -- (matched: its base's model)
    end
    return base
end

function F.syncCrossbowSprite(player, bow, progress)
    local want = bow and F.crossbowSprite(bow, progress)
    if not want or bow:getWeaponSprite() == want then return false end
    bow:setWeaponSprite(want)
    player:resetEquippedHandsModels()
    return true
end

-- Equip / unequip of a bow: FletcherEquip for our action nodes (the bow isn't in hand yet when
-- equipping), and the bow's rest visual while it's being taken out
function F.onEquipStart(action)
    local item = action and action.item
    if item and F.isHandBow(item) then
        F.equipping[action.character] = item:getFullType()
        action.character:setVariable("FletcherEquip", "true")
    end
end

function F.onEquipEnd(action)
    if action and action.character and F.equipping[action.character] then
        F.equipping[action.character] = nil
        action.character:setVariable("FletcherEquip", "false")
    end
end

for _, cls in ipairs({ ISEquipWeaponAction, ISUnequipAction }) do
    if cls and not cls.fl_equipWrapped then
        cls.fl_equipWrapped = true
        local start, stop, perform = cls.start, cls.stop, cls.perform
        cls.start = function(self, ...) F.onEquipStart(self); return start(self, ...) end
        cls.stop = function(self, ...) F.onEquipEnd(self); return stop(self, ...) end
        cls.perform = function(self, ...) F.onEquipEnd(self); return perform(self, ...) end
    end
end

-- Holding a draw this long switches the hold to the tired clip (aim_fletcherbow_tired.xml)
F.TIRED_SECONDS = 4.0
F.aimingSince = F.aimingSince or {}

--- FletcherBowTired for a character: true once it has held a drawn bow for F.TIRED_SECONDS.
--- Animation variables are local, so every client works it out for every character it shows.
function F.syncTired(character, now, held, chambered, aiming)
    local key = character                       -- (the character itself: no key string every tick)
    if held == nil then held = character:getPrimaryHandItem() end
    local drawn = false
    if F.isHandBow(held) then                   -- only a drawn arrow tires
        if aiming == nil then aiming = character:isAiming() end
        if aiming then
            if chambered == nil then chambered = held:isRoundChambered() end
            drawn = chambered == true
        end
    end
    if drawn then
        F.aimingSince[key] = F.aimingSince[key] or now
    else
        F.aimingSince[key] = nil
    end
    local since = F.aimingSince[key]
    local tired = since and (now - since) >= F.TIRED_SECONDS * 1000 * (F.techValue and F.techValue(character, "tired") or 1)
    local localPlayer = character:isLocalPlayer()
    if localPlayer and F.setBowVar then F.setBowVar(character, "FletcherBowTired", tired and "true" or "false")
    else F.setRemoteVar(character, "FletcherBowTired", tired and "true" or "false") end     -- (set only when it changes)
    -- holding a draw costs stamina (the local player's own; doubled once the arm starts to shake)
    if since and localPlayer then
        local last = F.drainAt[key] or now
        local dt = math.max(0, math.min(0.2, (now - last) / 1000))
        local def = F.bowDef(held)
        local rate = (def and def.drawEndurance or F.DRAW_ENDURANCE) * (tired and 2 or 1)
        if dt > 0 then pcall(function() character:getStats():remove(CharacterStat.ENDURANCE, rate * dt) end) end
        F.drainAt[key] = now
    else
        F.drainAt[key] = nil
    end
end
F.DRAW_ENDURANCE = 0.006      -- endurance (0..1) per second held drawn; per bow: def.drawEndurance
F.drainAt = F.drainAt or {}

-- What the per-tick sync asks of an empty bow (the arrow it would nock: a count of every arrow type
-- carried) and of the load clip speed (quivers worn) doesn't change from one tick to the next: kept
-- for F.BOW_CACHE_MS per player and bow. A reload asks F.arrowFor itself, uncached.
F.BOW_CACHE_MS = 2000
F.bowCache = F.bowCache or {}
local function bowCache(player, bow)
    local k = player:getPlayerNum()
    local c = F.bowCache[k]
    local now = getTimestampMs()
    -- (anything carried added or taken, in a bag too (the contents weight follows), or another arrow chosen: worked
    -- out again at once; else every F.BOW_CACHE_MS, for a change neither shows, like a quiver taken off)
    local inv = player:getInventory()
    local items = inv:getItems():size()
    local weight = inv:getContentsWeight()
    local pref = F.preferredArrow and F.preferredArrow(player, F.familyOf(bow)) or nil
    if not c or c.bow ~= bow or c.items ~= items or c.weight ~= weight or c.pref ~= pref or now >= c.untilMs then
        c = { bow = bow, items = items, weight = weight, pref = pref, untilMs = now + F.BOW_CACHE_MS }
        F.bowCache[k] = c
    end
    return c
end

function F.cachedArrowFor(player, bow, c)
    c = c or bowCache(player, bow)
    if c.arrow == nil then c.arrow = F.arrowFor(player, bow) end
    return c.arrow
end

function F.cachedReloadSpeed(player, bow, c)
    if not bow then return F.reloadSpeed(player, nil) end
    c = c or bowCache(player, bow)
    if c.speed == nil then c.speed = F.reloadSpeed(player, bow) end
    return c.speed
end

--- The arrow the bow holds or will nock, kept in line with what's carried / nocked.
function F.syncArrow(player, bow, cache, chambered, full)
    local md = bow:getModData()
    local arrow
    if chambered == nil then chambered = bow:isRoundChambered() end
    -- holding one: nocked (chambered), or just loaded and not yet chambered (vanilla puts the round in
    -- the 1-round magazine, then a rack chambers it): treating the second as empty re-pointed the bow at
    -- the best arrow left, so nocking the LAST of a chosen type recorded (and later shot) another type
    if chambered or bow:getCurrentAmmoCount() > 0 then
        md.fl_nocked = md.fl_nocked or F.bowArrow(bow) or F.DEFAULT_AMMO[F.familyOf(bow)]
        arrow = md.fl_nocked
    else
        md.fl_nocked, md.fl_nockedFletch = nil, nil
        arrow = F.cachedArrowFor(player, bow, cache)
    end
    -- (the item's AmmoType is read back and set on a full sync, or when the arrow changed: not every tick)
    if full ~= false or not cache or cache.arrowSet ~= arrow then
        F.setBowArrow(bow, arrow)
        if cache then cache.arrowSet = arrow end
    end
    return arrow
end

-- (B42: removeWornItem(item) with no second argument DROPS the item on the floor, in the inventory or not; the
-- look items are taken off with removeWornItem(item, false). Before 0.12.1 every look change (a nock, a draw, a
-- release, a light) left an invisible look item at the player's feet: found by ClaudeBridge's left-behind census,
-- 2026-10-23. F.sweepLookStrays takes those back, one square at a time, wherever the player stands)

--- Is this one of our look items (worn pieces that draw the bow, the nocked arrow, a light, the back quiver)?
function F.isLookItem(fullType)
    return F.VISUALS[fullType] or F.LIGHT_VISUALS[fullType] or F.ARROW_VISUALS[fullType]
        or (F.BACK_QUIVER_LOOKS and F.BACK_QUIVER_LOOKS[fullType]) or false
end

--- Look items lying on the player's square (dropped there by older versions): removed. Once per full sync
--- (every F.BOW_SLOW_SYNC_MS), one square: usually no world items at all
function F.sweepLookStrays(player)
    local sq = player:getCurrentSquare()
    local wos = sq and sq:getWorldObjects()
    if not wos or wos:size() == 0 then return 0 end
    local n = 0
    for i = wos:size() - 1, 0, -1 do
        local wo = wos:get(i)
        local it = wo:getItem()
        if it and F.isLookItem(it:getFullType()) then sq:transmitRemoveItemFromSquare(wo); n = n + 1 end
    end
    return n
end

local function removeStrays(player, keep)
    local inv = player:getInventory()
    local items = inv:getItems()
    for i = items:size() - 1, 0, -1 do
        local it = items:get(i)
        if F.VISUALS[it:getFullType()] and it ~= keep and not F.ARROW_VISUALS[it:getFullType()] then
            if player:isEquippedClothing(it) then player:removeWornItem(it, false) end
            inv:Remove(it)
        end
    end
end

F.skillArrowFor = F.skillArrowFor or {}     -- (the arrow the bow's stats were last set for, per player)

-- Animation variables the sync sets: sent to the game only when the value changes (or on a full sync)
F.varSent = F.varSent or {}
local function setVar(player, name, value, full)
    local k = player:getPlayerNum()
    local sent = F.varSent[k]
    if not sent then sent = {}; F.varSent[k] = sent end
    if full or sent[name] ~= value then
        player:setVariable(name, value)
        sent[name] = value
    end
end
F.setBowVar = setVar

--- Bring the player's bow state in line. Returns true when the visual changed. full (default true): also
--- the slow parts (back-slot sprites, the back quiver's look, the bow's stats) and every variable resent;
--- the per-tick sync while a bow is held passes false between full ones (F.localBowsTick).
function F.syncBow(player, full)
    full = full ~= false
    local bow = F.equippedBow(player)
    local now = getTimestampMs()
    local def = F.bowDef(bow)
    local hand = def ~= nil and def.kind == "bow"
    -- (what the pieces below ask of the game, read once a tick: each read is a Java call)
    local chambered = bow ~= nil and bow:isRoundChambered()
    local loading = bow ~= nil and player:getVariableBoolean("isLoading")
    local aiming = bow ~= nil and player:isAiming()
    setVar(player, "FletcherBow", hand and "true" or "false", full)              -- our bow AnimSets
    -- an empty bow (just shot): aiming shows the follow-through, not a draw (aim_fletcherbow_empty etc.)
    setVar(player, "FletcherBowEmpty", hand and not chambered and "true" or "false", full)
    setVar(player, "FletcherXbow", def and def.cock or "none", full)               -- our cocking clips
    local cache = bow and bowCache(player, bow)                     -- (once a tick: both below use it)
    setVar(player, "FletcherReloadSpeed", F.cachedReloadSpeed(player, bow, cache), full)
    if bow then F.syncTired(player, now, bow, chambered, aiming) elseif full then F.syncTired(player, now) end
    local progress = F.loadProgress(player, bow, now, loading)
    F.syncArrowVisual(player, F.wantsArrow(player, bow, progress, chambered) and F.arrowVisualFor(bow, player, chambered) or nil, not full)
    F.syncLightVisual(player, F.lightVisualFor(bow, def), not full)
    if F.syncFireLight and (full or F.fireLights[player] or (bow and bow:getModData().fl_lit)) then
        F.syncFireLight(player, bow)
    end
    if full then
        F.syncBowSprites(player)
        F.syncBackQuiverLook(player)
        F.healNock(player, bow, now)
        F.sweepLookStrays(player)
    end
    if def and def.cock then F.syncCrossbowSprite(player, bow, progress) end        -- (a crossbow's held model)
    if bow then
        local arrow = F.syncArrow(player, bow, cache, chambered, full)
        local k = player:getPlayerNum()
        if full or F.skillArrowFor[k] ~= arrow then
            F.skillArrowFor[k] = arrow
            F.applyBowSkill(player, bow, arrow)
        end
    end
    local want = F.wantedVisual(player, bow, def, loading, aiming)
    local m = memoOf(player)
    if hand or (def and def.kind == "crossbow") then F.hookCanary(player, bow, m, now, chambered) else m.canaryReload, m.canaryLoaded = nil, nil end
    if not full and m.bowKnown and m.bow == (want or false) then return false end
    local current = player:getWornItem(bowLocation())
    local currentType = current and current:getFullType() or nil
    m.bowKnown, m.bow = true, want or false
    if currentType == want then
        return false
    end
    if current then                          -- the worn piece itself, wherever it sits now
        player:removeWornItem(current, false)
        if current:getContainer() then current:getContainer():Remove(current) end
    end
    removeStrays(player, nil)
    if want then
        local it = player:getInventory():AddItem(want)
        player:setWornItem(it:getBodyLocation(), it)
        pcall(F.checkLookHidden, player, it)
    end
    player:resetModelNextFrame()
    return true
end

--- A bow left holding an arrow it never chambered (F.bowUnchambered, #30): once that has lasted
--- F.NOCK_HEAL_MS with nothing queued, finish the nock (the rack it missed). Checked on the full sync only.
F.NOCK_HEAL_MS = 1000
F.nockStuckSince = F.nockStuckSince or {}
function F.healNock(player, bow, now)
    if not (bow and F.bowUnchambered and F.bowUnchambered(bow)) then F.nockStuckSince[player] = nil; return end
    if #ISTimedActionQueue.getTimedActionQueue(player).queue > 0 then F.nockStuckSince[player] = nil; return end
    local since = F.nockStuckSince[player]
    if not since then F.nockStuckSince[player] = now; return end
    if now - since >= F.NOCK_HEAL_MS and F.finishNock(player, bow) then F.nockStuckSince[player] = nil end
end

function F.onBowPlayerUpdate(player, full)
    if not player:isLocalPlayer() then return end
    local ok, err = pcall(F.syncBow, player, full)
    if not ok then F.recordError("syncBow", err) end       -- (Tick.lua: kept for the compatibility check, logged once)
end

--- The player's arrow choice: kept here, and in multiplayer on the server too (its reload reads it)
function F.choosePreferredArrow(player, arrowType, family, kind)
    F.setPreferredArrow(player, arrowType, family, kind)
    F.bowCache = {}                                  -- (the next tick's sync points the bow at it)
    if isClient() then sendClientCommand(player, "Fletcher", "prefer", { arrow = arrowType, family = family, fletch = kind }) end
end

-- Other players' bows (multiplayer): our AnimSets nodes need FletcherBow on every character this
-- client animates, and animation variables are local, so set it for remote players here too
-- (their visuals arrive as synced clothing).
-- the variables last set on each remote player (sent again only when they change)
F.remoteVars = F.remoteVars or {}
local function setRemoteVar(p, name, value)
    local t = F.remoteVars[p]
    if not t then t = {}; F.remoteVars[p] = t end
    if t[name] ~= value then p:setVariable(name, value); t[name] = value end
end
F.setRemoteVar = setRemoteVar           -- (F.syncTired's, above)

-- Other archers' lob poses (Lob.lua sends its own; the server relays "pose" { id, d }): set at once, and kept for the
-- half-second sync above
F.remotePose = F.remotePose or {}
function F.onRemotePose(m)
    local id, d = tonumber(m.id), tonumber(m.d) or 0
    local me = getPlayer()
    if not id or (me and me:getOnlineID() == id) then return end
    F.remotePose[id] = d
    local p = getPlayerByOnlineID(id)
    if p and not p:isLocalPlayer() then
        setRemoteVar(p, "FletcherAimPitch", d)
        F.remoteVars[p].idle = nil              -- (the next sync looks at them again: a late pose is put back to 0 there)
    end
end

--- Has the character one of our launchers slung on the back?
function F.bowOnBack(character)
    local list = character:getAttachedItems()
    for i = 0, (list and list:size() or 0) - 1 do
        local it = list:get(i):getItem()
        if it and F.BACK_SPRITES[it:getFullType()] then return true end
    end
    return false
end

-- A remote player with no launcher of ours in hand or on the back gets the full sync once (its variables back to
-- "no bow"), then is skipped until one shows up (remoteVars[p].idle). Players gone offline are forgotten every
-- F.REMOTE_PRUNE_MS (remoteVars, aimingSince, remotePose).
F.REMOTE_PRUNE_MS = 10000
local nextRemotePrune = 0
function F.syncRemoteBows()
    local list = getOnlinePlayers()
    local now = getTimestampMs()
    local online = now >= nextRemotePrune and {} or nil
    for i = 0, (list and list:size() or 0) - 1 do
        local p = list:get(i)
        if online and p then online[p] = true; online[p:getOnlineID()] = true end
        if p and not p:isLocalPlayer() then
            local item = p:getPrimaryHandItem()
            local ours = item and F.BOWS[item:getFullType()]
            local back = not ours and F.bowOnBack(p)
            local vars = F.remoteVars[p]
            if ours or back or not (vars and vars.idle) then
                local def = ours and F.bowDef(item)
                local hand = def ~= nil and def.kind == "bow"
                setRemoteVar(p, "FletcherBow", hand and "true" or "false")
                setRemoteVar(p, "FletcherBowEmpty", hand and not item:isRoundChambered() and "true" or "false")
                setRemoteVar(p, "FletcherXbow", def and def.cock or "none")
                setRemoteVar(p, "FletcherReloadSpeed", F.reloadSpeed(p, def and item or nil))
                setRemoteVar(p, "FletcherAimPitch", hand and F.remotePose[p:getOnlineID()] or 0)     -- (a lob's raised bow)
                F.syncTired(p, now)
                F.syncBowSprites(p)
                -- (nothing of ours on them now: the next syncs skip them)
                F.remoteVars[p].idle = not (ours or back) or nil
            end
        end
    end
    if online then
        nextRemotePrune = now + F.REMOTE_PRUNE_MS
        for p in pairs(F.remoteVars) do if not online[p] then F.remoteVars[p] = nil end end
        for p in pairs(F.aimingSince) do
            if not online[p] and not (p.isLocalPlayer and p:isLocalPlayer()) then F.aimingSince[p] = nil end
        end
        for id in pairs(F.remotePose) do if not online[id] then F.remotePose[id] = nil end end
    end
end

-- Right-click a bow: which arrow to nock (player mod data; "best available" = none chosen)
function F.onBowContextMenu(playerNum, context, items)
    local player = getSpecificPlayer(playerNum)
    local bow
    for _, entry in ipairs(items) do
        local item = type(entry) == "table" and entry.items and entry.items[1] or entry
        if item and item.getFullType and F.BOWS[item:getFullType()] then bow = item; break end
    end
    if not (player and bow) then return end
    local family = F.familyOf(bow)
    local parent = context:addOption(getText(family == "bolt" and "IGUI_Fletcher_BoltsToLoad" or "IGUI_Fletcher_ArrowsToNock"), nil, nil)
    local sub = ISContextMenu:getNew(context)
    context:addSubMenu(parent, sub)
    local pref = F.preferredArrow(player, family)
    local best = sub:addOption(getText("IGUI_Fletcher_BestArrow"), player, F.choosePreferredArrow, nil, family)
    if not pref then best.iconTexture = getTexture("media/ui/Tick_Mark-10.png") end
    for _, t in ipairs(F.arrowsByRank(family)) do
        local name = getItemNameFromFullType(t) .. " (" .. F.arrowCount(player, t) .. ")"
        local opt = sub:addOption(name, player, F.choosePreferredArrow, t, family)
        if pref == t then opt.iconTexture = getTexture("media/ui/Tick_Mark-10.png") end
    end
    local best = F.longestShot and F.longestShot(getSpecificPlayer(playerNum))
    if best then
        local rec = context:addOption(getText("IGUI_Fletcher_LongestShotMenu", string.format("%.1f", best)), nil, nil)
        rec.notAvailable = true
    end
    if bow:isRoundChambered() then
        local nocked = bow:getModData().fl_nocked or F.bowArrow(bow)
        local info = sub:addOption(getText("IGUI_Fletcher_Nocked", getItemNameFromFullType(nocked)), nil, nil)
        info.notAvailable = true
    end
end

Events.OnFillInventoryObjectContextMenu.Add(function(...) F.onBowContextMenu(...) end)

local nextRemote = 0
function F.onBowTick()
    if not isClient() then return end
    local now = getTimestampMs()
    if now < nextRemote then return end
    nextRemote = now + 500
    pcall(F.syncRemoteBows)
end

-- (run by shared/Fletcher/Tick.lua's one OnTick)

-- Zombies with a bow or crossbow on the back (shared/Fletcher/ZombieGear.lua): the game draws it
-- with the script's WeaponSprite (a bow's is invisible), and every client has its own copy of the
-- item, so each side swaps in the back models itself, about once a second.
F.ZOMBIE_SPRITE_MS = 1000
local nextZombies = 0
function F.syncZombieBows()
    local zl = getCell() and getCell():getZombieList()
    local n = 0
    for i = 0, (zl and zl:size() or 0) - 1 do
        local z = zl:get(i)
        local list = z:getAttachedItems()
        if list and list:size() > 0 and F.syncAttachedSprites(z, nil) then
            z:resetModelNextFrame()
            n = n + 1
        end
    end
    return n
end

function F.onZombieBowsTick()
    local now = getTimestampMs()
    if now < nextZombies then return end
    nextZombies = now + F.ZOMBIE_SPRITE_MS
    pcall(F.syncZombieBows)
end

--- A few zombies a tick (shared/Fletcher/Tick.lua): the whole list once about every F.ZOMBIE_SPRITE_MS,
--- spread out instead of all at once (300 zombies took ~1 ms in one frame)
F.zombieBowCursor = F.zombieBowCursor or 0
function F.zombieBowsStep()
    local zl = getCell() and getCell():getZombieList()
    local n = zl and zl:size() or 0
    if n == 0 then return 0 end
    local per = math.ceil(n * 17 / F.ZOMBIE_SPRITE_MS)
    local changed = 0
    for _ = 1, per do
        local z = zl:get(F.zombieBowCursor % n)
        F.zombieBowCursor = F.zombieBowCursor + 1
        local list = z:getAttachedItems()
        if list and list:size() > 0 and F.syncAttachedSprites(z, nil) then
            z:resetModelNextFrame()
            changed = changed + 1
        end
    end
    if F.zombieBowCursor > 1000000 then F.zombieBowCursor = 0 end
    return changed
end

-- (run by shared/Fletcher/Tick.lua's one OnTick)

-- Every tick for the local player(s). Not OnPlayerUpdate: a multiplayer client never fires it for
-- its own player (counted on 42.21), so nothing here would run in multiplayer.
-- The full sync runs every tick only while a bow / crossbow is in hand (or being taken off the back),
-- on the tick the hands change, and the tick after one is put away; otherwise every F.BOW_SLOW_SYNC_MS
-- (a launcher slung on the back, the back quiver's look). Returns true while any local player has a
-- bow in hand or just put one away (shared/Fletcher/Tick.lua runs the aim / shot / reel work then).
F.BOW_SLOW_SYNC_MS = 250
F.bowSync = F.bowSync or {}
function F.localBowsTick(now)
    local active = false
    for i = 0, getNumActivePlayers() - 1 do
        local p = getSpecificPlayer(i)
        if p and p:isLocalPlayer() then
            local item = p:getPrimaryHandItem()
            local holding = item ~= nil and F.BOWS[item:getFullType()] ~= nil
            local st = F.bowSync[i]
            if not st then st = { next = 0 }; F.bowSync[i] = st end
            local busy = holding or st.holding or F.equipping[p] ~= nil
            local full = st.item ~= item or holding ~= st.holding or now >= st.next
            if full then st.next = now + F.BOW_SLOW_SYNC_MS end
            if busy or full then F.onBowPlayerUpdate(p, full) end
            if (holding or st.holding) and F.lobPoseUpdate then F.lobPoseUpdate(p, now) end   -- (the lob's raised bow, Lob.lua)
            if busy then active = true end
            st.holding, st.item = holding, item
        end
    end
    return active
end

function F.onLocalBowsTick()
    return F.localBowsTick(getTimestampMs())
end

-- (run by shared/Fletcher/Tick.lua's one OnTick)

return F
