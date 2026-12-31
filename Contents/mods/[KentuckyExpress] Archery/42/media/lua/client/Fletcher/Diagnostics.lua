--[[
    Fletcher: the compatibility check (Mod Options > Fletcher > Check compatibility). For players with big mod lists:
    it looks at what Fletcher needs from the game and from the other mods, and writes what it finds to
    Zomboid/Lua/Fletcher_diagnostics.txt (and console.txt, lines starting "[Fletcher diag]"), with a short summary
    on screen. Each finding is OK, WARN (may cause trouble) or FAIL (something Fletcher needs is broken).

      setup        game and Fletcher versions, where Fletcher sits in the load order, the mod list
      errors       anything Fletcher's per-tick work caught since the game loaded (F.recordError, Tick.lua)
      problems     what Fletcher noticed while playing (F.recordProblem): a worn item hiding one of its looks
                   (Bow.lua F.checkLookHidden), a wrapped vanilla function that stopped reaching Fletcher (F.hookCanary)
      slots        Fletcher's worn-look slots (the bow you see, the nocked arrow, quivers, bow lights) in the body
                   location group, and any slot set to hide the bow's (a worn item there hides the bow)
      hooks        the vanilla functions Fletcher wraps: still Fletcher's, or replaced later by another mod's file
      bow in hand  (with a bow or crossbow equipped) the bow sync run once for real: its error if it throws, the
                   bow's look worn, the animation switch (FletcherBow) set, the bow's model on the back
      known        mods known to interact with Fletcher, and how
    F.diagnose(player) returns { lines, counts }; F.runCompatibilityCheck(player) writes and shows it.
]]
require "Fletcher/Core"
local F = Fletcher

F.DIAG_FILE = "Fletcher_diagnostics.txt"

-- the vanilla functions Fletcher wraps ("Global.field"), and the Fletcher file that wraps each
F.DIAG_HOOKS = {
    { "ISFirearmRadialMenu.fillMenu", "Radial.lua" },
    { "ISReloadWeaponAction.initVars", "Reload.lua" },
    { "ISReloadWeaponAction.loadAmmo", "Reload.lua" },
    { "ISReloadWeaponAction.isValid", "Reload.lua" },
    { "ISReloadWeaponAction.serverStart", "Reload.lua" },
    { "ISReloadWeaponAction.BeginAutomaticReload", "Reload.lua" },
    { "ISRackFirearm.new", "Reload.lua" },
    { "ISRackFirearm.start", "Reload.lua" },
    { "ISRackFirearm.serverStart", "Reload.lua" },
    { "ISRackFirearm.rackBullet", "Reload.lua" },
    { "ISUnloadBulletsFromFirearm.animEvent", "Reload.lua" },
    { "ISInventoryPaneContextMenu.transferBullets", "Nock.lua" },
    { "ISEquipWeaponAction.start", "Bow.lua" },
    { "ISEquipWeaponAction.stop", "Bow.lua" },
    { "ISEquipWeaponAction.perform", "Bow.lua" },
    { "ISUnequipAction.start", "Bow.lua" },
    { "ISUnequipAction.stop", "Bow.lua" },
    { "ISUnequipAction.perform", "Bow.lua" },
}

-- hooks other mods replace that were checked to call the original (function -> a part of the replacing file's path):
-- reported OK, not WARN
F.DIAG_HOOK_REVIEWED = {
    ["ISRackFirearm.new"] = { "Hot_Brass_Visible_Casing_Ejection_Framework" },     -- (checked 2026-10-14: calls through)
    -- Hardship: Inertia (HI_Guns.lua, checked 2026-10-15): calls through unless the character can't handle guns (on all
    -- fours / on the back) or its Manual Magazines option takes a magazine-fed gun (bows have no magazine); its
    -- rack start only differs for its own empty rack
    ["ISReloadWeaponAction.isValid"] = { "HardshipInertia" },
    ["ISReloadWeaponAction.BeginAutomaticReload"] = { "HardshipInertia" },
    ["ISRackFirearm.start"] = { "HardshipInertia" },
}

-- the worn-look slots Fletcher uses (registries.lua)
F.DIAG_SLOTS = { "fletcher:bow", "fletcher:arrow", "fletcher:quiver", "fletcher:backquiver", "fletcher:backquiverlook",
                 "fletcher:bowlight" }

-- mods known to interact (mod id -> { note, handled() }): OK when Fletcher's fix is in place, else WARN
F.DIAG_KNOWN = {
    EURY_TRANSMOG = { "Better Dressed - Transmog hides every worn slot it knows, which made the bow invisible; Fletcher takes its slots out (BodyLocation.lua).",
        function()
            local g = BodyLocations.getGroup("Human")
            local hide = ItemBodyLocation.get(ResourceLocation.of("TransmogDE:Hide_Everything_Location"))
            return not g:isHideModel(hide, ItemBodyLocation.get(ResourceLocation.of("fletcher:bow")))
        end },
    traitsAsSkills = { "Traits As Skills counts every ranged shot as a gunshot (Hearing loss); Fletcher drops it for bows and crossbows (Compat.lua).",
        function() return TASSpectrumSystem ~= nil and TASSpectrumSystem.fl_wrapped == true end },
    SWMG = { "Gunworks Framework takes every chambered gun out of the hands and puts it back on each shot, reload and rack, which broke bow animations; Fletcher skips its bows and crossbows (Compat.lua).",
        function() local A = Fletcher.gunworksAnimations(); return A ~= nil and A.fl_wrapped == true end },
    GunsOfMarz = { "Guns of Marz's bolt-action reload animations outrank vanilla's and played on bows; Fletcher's own nodes are ranked above them (m_ConditionPriority 50).",
        function() return true end },
    HardshipInertia = { "Hardship: Inertia's standing firearm animations (starting, stopping, kneeling to aim and shoot while sneaking) outrank every bow node and played rifle clips; Fletcher ships copies of its bow nodes that win while standing (HIPose=none), and leaves its floor poses alone.",
        function() return true end },
    DogTiredFirearms = { "Dog Tired Firearms turns every vanilla shotgun shell into its own, so the Impact Fuze (Blasting and Concussion Arrows) had no shell to use; Fletcher's fuze takes its 12 gauge shells too (Compat.lua F.SUBSTITUTES).",
        function()
            local r = getScriptManager():getCraftRecipe("Fletcher.FL_MakeImpactFuze")
            local it = getScriptManager():FindItem("Base.DTF_Shells12ga")
            if not (r and it) then return false end
            for i = 0, r:getInputs():size() - 1 do if r:getInputs():get(i):containsItem(it) then return true end end
            return false
        end },
    TacHoldFork = { "Tactical Hold Complete puts a rifle hold on the right arm of anyone holding a two-handed ranged weapon, bows and crossbows too; Fletcher has it skip launchers (Compat.lua).",
        function() return TacHold ~= nil and TacHold.fl_wrapped == true end },
    ["TacHold Complete"] = { "Tactical Hold Complete puts a rifle hold on the arms of anyone holding a two-handed ranged weapon, bows and crossbows too; KE Archery has it skip launchers (Compat.lua) and clears its poses off other players' (TacHoldMask.lua).",
        function() return TacHold ~= nil and TacHold.fl_wrapped == true and Fletcher.tacHoldSweep ~= nil end },
    RET_LethalStealth = { "Lethal Stealth's sneaking aim and shot played long-gun clips on bows; Fletcher ships sneaking copies of its aim and shot nodes that win (not in its prone mode).",
        function() return true end },
}

local function fileOf(fn)
    if type(fn) ~= "function" or not getFilenameOfClosure then return nil end
    local ok, path = pcall(getFilenameOfClosure, fn)
    return ok and path and tostring(path) or nil
end

--- The mod a file path belongs to (its folder under mods/ or Workshop content), for the report
function F.diagModOfPath(path)
    if not path then return "?" end
    local id = path:match("[/\\]mods[/\\]([^/\\]+)[/\\]") or path:match("[/\\]Workshop[/\\]([^/\\]+)[/\\]")
    return id or path
end

local function lookup(dotted)
    local t, k = dotted:match("^([%w_]+)%.([%w_]+)$")
    local tbl = t and _G[t]
    return tbl and tbl[k] or nil
end

--- Run every check. Returns { lines = { "OK ...", "WARN ...", ... }, counts = { OK = n, WARN = n, FAIL = n } }
function F.diagnose(player)
    local lines, counts = {}, { OK = 0, WARN = 0, FAIL = 0, INFO = 0 }
    local function add(level, text)
        counts[level] = (counts[level] or 0) + 1
        lines[#lines + 1] = level .. "  " .. text
    end
    local function section(name) lines[#lines + 1] = ""; lines[#lines + 1] = "== " .. name end

    -- setup
    section("Setup")
    local ver = "?"
    pcall(function() ver = tostring(getModInfoByID("Fletcher"):getModVersion()) end)
    add("INFO", "Fletcher " .. ver .. ", game " .. tostring(getCore():getVersion()) .. (isClient() and ", multiplayer client" or ", single player"))
    local mods, pos = {}, nil
    pcall(function()
        local list = getActivatedMods()
        for i = 0, list:size() - 1 do
            mods[#mods + 1] = tostring(list:get(i))
            if mods[#mods] == "Fletcher" then pos = #mods end
        end
    end)
    add("INFO", #mods .. " mods active; Fletcher loads " .. tostring(pos or "?") .. " of " .. #mods)
    add("INFO", "Mods: " .. table.concat(mods, ";"))

    -- errors caught so far
    section("Errors caught since the game loaded")
    local any = false
    for what, e in pairs(F.errors or {}) do
        any = true
        add("FAIL", what .. " failed " .. e.count .. "x: " .. e.err)
    end
    if not any then add("OK", "none") end

    -- problems noticed while playing (another mod hiding a look, a wrapped function bypassed)
    section("Problems noticed while playing")
    local anyP = false
    for what, p in pairs(F.problems or {}) do
        anyP = true
        add("WARN", what .. " (" .. p.count .. "x): " .. p.text)
    end
    if not anyP then add("OK", "none") end

    -- recipe inputs: something the game can find for each (a mod that replaces a vanilla item can leave one empty)
    section("Recipe inputs (an item the game can find for each)")
    local okR, missing = pcall(F.checkRecipeInputs)
    if not okR then
        add("WARN", "the check failed: " .. tostring(missing))
    elseif #missing == 0 then
        add("OK", "every Fletcher recipe input has an item in loot, made by a recipe, or from butchering / sawing")
    else
        for _, m in ipairs(missing) do
            add("WARN", m.recipe .. ": nothing to use for an input (" .. table.concat(m.items, ", ") .. "): not in any loot "
                .. "table and made by no recipe; another mod may have replaced it (add its item to Compat.lua F.SUBSTITUTES)")
        end
    end

    -- worn-look slots
    section("Worn-look slots (the bow you see, the nocked arrow, quivers, bow lights)")
    local group = BodyLocations and BodyLocations.getGroup and BodyLocations.getGroup("Human")
    if not group then
        add("FAIL", "the Human body location group is missing")
    else
        local all = group:getAllLocations()
        add("INFO", all:size() .. " body locations")
        for _, id in ipairs(F.DIAG_SLOTS) do
            local ok, loc = pcall(function() return ItemBodyLocation.get(ResourceLocation.of(id)) end)
            local found = ok and loc and group:getLocation(loc) ~= nil
            if found then add("OK", id .. " present (" .. group:indexOf(loc) .. ")")
            else add("FAIL", id .. " missing: another mod rebuilt the body locations without it (Fletcher's looks can't be worn)") end
        end
        -- a slot that hides the bow's look: anything worn there makes the bow invisible
        local okBow, bowLoc = pcall(function() return ItemBodyLocation.get(ResourceLocation.of("fletcher:bow")) end)
        if okBow and bowLoc then
            local hiders = {}
            for i = 0, all:size() - 1 do
                local l = all:get(i)
                local okH, hides = pcall(function() return group:isHideModel(l:getId(), bowLoc) end)
                if okH and hides then hiders[#hiders + 1] = tostring(l:getId()) end
            end
            if #hiders > 0 then add("WARN", "worn items in these slots hide the bow: " .. table.concat(hiders, ", "))
            else add("OK", "no slot hides the bow's look") end
        end
    end

    -- hooks
    section("Vanilla functions Fletcher wraps")
    for _, h in ipairs(F.DIAG_HOOKS) do
        local fn = lookup(h[1])
        local path = fileOf(fn)
        if not fn then
            add("WARN", h[1] .. " is missing")
        elseif path and path:find("Fletcher", 1, true) then
            add("OK", h[1])
        elseif path then
            local reviewed = false
            for _, part in ipairs(F.DIAG_HOOK_REVIEWED[h[1]] or {}) do
                if path:find(part, 1, true) then reviewed = true end
            end
            if reviewed then
                add("OK", h[1] .. " replaced after Fletcher by " .. F.diagModOfPath(path) .. " (reviewed: calls the original)")
            else
                add("WARN", h[1] .. " was replaced after Fletcher by " .. F.diagModOfPath(path) .. " (" .. path .. "): fine if it calls the original")
            end
        else
            add("INFO", h[1] .. ": can't tell whose")
        end
    end

    -- the bow in hand
    section("The bow in hand")
    local bow = player and F.equippedBow and F.equippedBow(player)
    if not bow then
        add("INFO", "no bow or crossbow in hand: equip one and run the check again for the live checks")
    else
        local def = F.bowDef(bow)
        add("INFO", bow:getFullType() .. " (" .. tostring(def and def.kind) .. ")")
        local ok, err = pcall(F.syncBow, player, true)
        if ok then add("OK", "the bow sync runs") else add("FAIL", "the bow sync throws: " .. tostring(err)) end
        local okV, var = pcall(function() return player:getVariableString("FletcherBow") end)
        if def and def.kind == "bow" then
            if okV and var == "true" then add("OK", "the bow animations are switched on (FletcherBow)")
            else add("FAIL", "the bow animations aren't switched on (FletcherBow = " .. tostring(var) .. ")") end
            local want = F.wantedVisual and F.wantedVisual(player, bow, def)
            local okW, worn = pcall(function() return player:getWornItem(ItemBodyLocation.get(ResourceLocation.of("fletcher:bow"))) end)
            local got = okW and worn and worn:getFullType() or nil
            if want and got == want then add("OK", "the bow's look is worn (" .. got .. ")")
            else add("FAIL", "the bow's look isn't worn: wanted " .. tostring(want) .. ", worn " .. tostring(got)) end
        end
    end
    -- a bow on the back: its back model
    local okA, attached = pcall(function() return player and player:getAttachedItems() end)
    if okA and attached and F.BACK_SPRITES then
        for i = 0, attached:size() - 1 do
            local it = attached:getItemByIndex(i)
            local back = it and F.BACK_SPRITES[it:getFullType()]
            if back and it ~= player:getPrimaryHandItem() then        -- (one both slung and held shows its hand model)
                if it:getWeaponSprite() == back or (F.BACK_BAG_SPRITES and it:getWeaponSprite() == F.BACK_BAG_SPRITES[it:getFullType()]) then
                    add("OK", it:getFullType() .. " on the back: its back model")
                else
                    add("WARN", it:getFullType() .. " on the back shows " .. tostring(it:getWeaponSprite()) .. " (another mod may draw slung weapons)")
                end
            end
        end
    end

    -- known interactions
    section("Mods known to interact with Fletcher")
    local active = {}
    for _, m in ipairs(mods) do active[m] = true end
    local known = false
    for id, k in pairs(F.DIAG_KNOWN) do
        if active[id] then
            known = true
            local note, handled = k[1], k[2]
            local ok, done = pcall(handled or function() return false end)
            if ok and done then add("OK", id .. ": handled. " .. note)
            else add("WARN", id .. ": not handled! " .. note) end
        end
    end
    if not known then add("OK", "none of the known ones") end
    return { lines = lines, counts = counts }
end

--- Run the check, write it to Zomboid/Lua/Fletcher_diagnostics.txt and console.txt, show a summary. Returns the result.
function F.runCompatibilityCheck(player)
    player = player or getPlayer()
    local r = F.diagnose(player)
    local stamp = getGameTime() and string.format("%d-%02d-%02d", getGameTime():getYear(), getGameTime():getMonth() + 1,
        getGameTime():getDay() + 1) or ""
    local header = "Fletcher compatibility check (game date " .. stamp .. "): " .. r.counts.FAIL .. " FAIL, "
        .. r.counts.WARN .. " WARN, " .. r.counts.OK .. " OK"
    pcall(function()
        local w = getFileWriter(F.DIAG_FILE, true, false)
        w:write(header .. "\n")
        for _, l in ipairs(r.lines) do w:write(l .. "\n") end
        w:close()
    end)
    print("[Fletcher diag] " .. header)
    for _, l in ipairs(r.lines) do if l ~= "" then print("[Fletcher diag] " .. l) end end
    if player and not isServer() then pcall(F.showCompatibilityResult, r, header) end
    F.lastDiagnosis = r
    return r
end

--- The summary on screen: the FAIL and WARN lines, and where the full report is
function F.showCompatibilityResult(r, header)
    local text = "<SIZE:medium>" .. header .. " <LINE> <SIZE:small> <LINE> "
    local shown = 0
    for _, l in ipairs(r.lines) do
        if (l:find("^FAIL") or l:find("^WARN")) and shown < 12 then
            shown = shown + 1
            text = text .. (l:find("^FAIL") and "<RGB:1,0.4,0.4> " or "<RGB:1,0.85,0.4> ") .. l .. " <RGB:1,1,1> <LINE> "
        end
    end
    if shown == 0 then text = text .. getText("UI_Fletcher_Diag_AllGood") .. " <LINE> " end
    text = text .. " <LINE> " .. getText("UI_Fletcher_Diag_Where", "Zomboid/Lua/" .. F.DIAG_FILE)
    local w, h = 760, 420
    local m = ISModalRichText:new((getCore():getScreenWidth() - w) / 2, (getCore():getScreenHeight() - h) / 2, w, h, text, false)
    m:initialise()
    m:addToUIManager()
    F.diagModal = m
end

-- Items that come from where the loot tables and recipes don't show: butchering (hides, sinew) and sawing logs
F.RECIPE_OTHER_SOURCES = { ["Base.AnimalSinew"] = true, ["Base.LargePlank"] = true }
F.RECIPE_OTHER_PATTERNS = { "Leather_[%w_]+_Full$" }       -- (a butchered animal's hide: Base.CalfLeather_Angus_Full...)

--- Every Fletcher recipe input with no item the game can find: { { recipe, items } }. Findable: in a loot table
--- (ProceduralDistributions, SuburbsDistributions, VehicleDistributions: read after mods changed them), made by any
--- craftRecipe, one of Fletcher's own, or from another source (F.RECIPE_OTHER_*). unfindable (tests): full types to
--- treat as nowhere to be found.
function F.checkRecipeInputs(unfindable)
    unfindable = unfindable or {}
    local found = {}
    local function add(n)
        if type(n) ~= "string" then return end
        if not n:find("%.") then n = "Base." .. n end
        found[n] = true
    end
    local function scan(t)
        if type(t) ~= "table" then return end
        for i = 1, #t, 2 do add(t[i]) end
    end
    if ProceduralDistributions and ProceduralDistributions.list then
        for _, d in pairs(ProceduralDistributions.list) do
            if type(d) == "table" then scan(d.items); if type(d.junk) == "table" then scan(d.junk.items) end end
        end
    end
    local function walk(t, depth)
        if depth > 4 or type(t) ~= "table" then return end
        for k, v in pairs(t) do
            if k == "items" then scan(v) elseif type(v) == "table" then walk(v, depth + 1) end
        end
    end
    walk(SuburbsDistributions, 0)
    walk(VehicleDistributions, 0)
    local sm = getScriptManager()
    local recipes = sm:getAllCraftRecipes()
    for i = 0, recipes:size() - 1 do
        local outs = recipes:get(i):getOutputs()
        for j = 0, outs:size() - 1 do
            local l = outs:get(j):getPossibleResultItems()
            for k = 0, (l and l:size() or 0) - 1 do found[l:get(k):getFullName()] = true end
        end
    end
    local function findable(full)
        if unfindable[full] then return false end
        if found[full] or F.RECIPE_OTHER_SOURCES[full] or full:find("^Fletcher%.") then return true end
        for _, pat in ipairs(F.RECIPE_OTHER_PATTERNS) do if full:find(pat) then return true end end
        return false
    end
    local missing = {}
    for i = 0, recipes:size() - 1 do
        local r = recipes:get(i)
        local full = tostring(r:getScriptObjectFullType())
        if full:find("^Fletcher%.") then
            local inputs = r:getInputs()
            for j = 0, inputs:size() - 1 do
                local l = inputs:get(j):getPossibleInputItems()
                if l and l:size() > 0 then
                    local any, names = false, {}
                    for k = 0, l:size() - 1 do
                        local f = l:get(k):getFullName()
                        if #names < 4 then names[#names + 1] = f end
                        if findable(f) then any = true end
                    end
                    if not any then missing[#missing + 1] = { recipe = full:gsub("^Fletcher%.", ""), items = names } end
                end
            end
        end
    end
    return missing
end

--- Once a game starts: a recipe input left with nothing is a problem the compatibility check shows
function F.recipeInputsAtStart()
    local ok, missing = pcall(F.checkRecipeInputs)
    if not ok then return end
    for _, m in ipairs(missing) do
        F.recordProblem("recipe input " .. m.recipe, "nothing the game can find for an input (" .. table.concat(m.items, ", ")
            .. "): another mod may have replaced it (Compat.lua F.SUBSTITUTES)")
    end
end
if F.recipeInputsHooked == nil then
    F.recipeInputsHooked = true
    Events.OnGameStart.Add(function() Fletcher.recipeInputsAtStart() end)
end

--- The Mod Options button: in a game, run it; at the main menu, say so
function F.onCheckCompatButton()
    local p = getPlayer()
    if not p then
        local m = ISModalRichText:new((getCore():getScreenWidth() - 420) / 2, (getCore():getScreenHeight() - 140) / 2, 420, 140,
            getText("UI_Fletcher_Diag_InGame"), false)
        m:initialise(); m:addToUIManager()
        return
    end
    F.runCompatibilityCheck(p)
end

return F
