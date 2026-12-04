--***********************************************************************
-- Railroader / RR_Permit  -- READING a survivor's qualifications off the engine.
--
-- The RULE lives in the pure RR_Training (may this man work this machine, may he work a
-- consist). The STORAGE is vanilla's -- the character's own knownRecipes list. This file
-- is the one place that asks the engine what a character holds, so that the answer cannot
-- differ between the two halves of the mod.
--
-- ==== WHY IT IS IN shared/ AND NOT IN client/ (merge step M5) ====
--
-- Because BOTH halves have to ask, and they cannot see each other's directory: Project
-- Zomboid loads media/lua/client/ on a client and media/lua/server/ on a server, and only
-- shared/ on both. Until M5 the only asker was RR_Licence, in client/, and the server's
-- own gate (RR_ServerTrain's control command) asked a different and WRONG question --
-- `RR.Profession.hasLicense(player)`, i.e. the profession trait alone. That fork predates
-- Task 2.I, so on a dedicated server a survivor who had read the operating manual, held
-- the permit, and was told by his own character sheet that he could run a GP7, sat in the
-- cab and found the controls dead. The books existed and the server had never heard of them.
--
-- It does call the engine, which the pure modules do not -- and it is beside RR_Profession,
-- which is in shared/ for exactly the same reason and has been since Task 1.F: the gate has
-- to be readable from wherever the gate is enforced. Neither is loaded by tests/run_tests.lua.
--
-- ==== THE PERMIT REACHES THE SERVER BY ITSELF, AND THAT IS WHY THIS WORKS ====
--
-- Verified in the decompile rather than assumed, because "the client learned it and the
-- server never heard" is exactly the shape a gate like this fails in:
--
--   * A timed action in multiplayer is run BY THE SERVER on its own copy of the character.
--     ActionManager -> NetTimedActionPacket.processServer -> ActionManager.start(act) ->
--     NetTimedAction.perform() (:133-135), which calls the Lua action's own `complete`.
--     So ISReadABook:complete runs on the server, IsoGameCharacter.ReadLiterature walks the
--     item's LearnedRecipes there, and the SERVER's copy calls learnRecipe.
--   * ISReadABook:complete then ends on `sendSyncPlayerFields(self.character, 0x07)` --
--     PF_Recipes | PF_Traits | PF_AlreadyReadBook. That binding is gated on
--     `GameServer.server` (LuaManager:4261) and the packet's handlingType is Client
--     (SyncPlayerFieldsPacket), i.e. it is the SERVER pushing the list DOWN. The client's
--     own list is updated by its own run of the same action.
--   * At login the server's IsoPlayer is rebuilt from the networkPlayers DB blob
--     (ServerPlayerDB.serverLoadNetworkCharacter -> player.load), and knownRecipes is in
--     IsoGameCharacter.save (:5358-5363). So it survives a reconnect as well.
--
-- Nothing of ours is needed for any of that, and nothing of ours should be added: a permit
-- pushed up from a client would be a permit a client could forge.
--
-- ==== READ IT BACK ONLY WITH isRecipeActuallyKnown ====
--
-- The plain isRecipeKnown(name) returns TRUE for everybody when the sandbox option
-- SeeNotLearntRecipe is on (IsoGameCharacter:11649), and that option DEFAULTS TO TRUE
-- (SandboxOptions:217). Used as a gate it would hand every player alive a locomotive.
-- Vanilla's own real gates use the "Actually" form (ISVehicleMechanics.lua:800).
--
-- It is still not airtight and deliberately so -- the KNOW_ALL_RECIPES cheat short-circuits
-- the whole test to true, and a cheat that says "you know every recipe" is entitled to
-- include ours. What it must not be is INVISIBLE, which is how it arrived as a bug report
-- (Cheat_ban_camp_ban, 2026-08-10). Hence rawKnows / cheatUnlocked: the same fact read twice, and
-- the two disagreeing is the fingerprint.
--
-- Engine calls only, no rules: everything here returns plain data for RR_Training to judge.
--***********************************************************************

local Permit = {}

--------------------------------------------------------------------------
-- knows(chr, recipe): does this character hold this permit, as the game answers it?
-- pcall'd: a query that throws must not lock anybody out of anything.
--------------------------------------------------------------------------
function Permit.knows(chr, recipe)
    if not (chr and recipe) then return false end
    local has = false
    pcall(function() has = chr:isRecipeActuallyKnown(recipe) == true end)
    return has
end

--------------------------------------------------------------------------
-- rawKnows(chr, recipe): is the permit ACTUALLY in this character's own list --
-- getKnownRecipes(), the thing learnRecipe appends to and save round-trips? See the
-- header: this is the second reading whose disagreement with the first names the cheat.
--------------------------------------------------------------------------
function Permit.rawKnows(chr, recipe)
    if not (chr and recipe) then return false end
    local has = false
    pcall(function()
        local list = chr:getKnownRecipes()
        if not list then return end
        for i = 0, list:size() - 1 do
            if list:get(i) == recipe then has = true; return end
        end
    end)
    return has
end

--------------------------------------------------------------------------
-- cheatUnlocked(chr): does vanilla credit this character with a permit he never
-- recorded? True == the know-all-recipes cheat (or anything else that short-circuits
-- isRecipeKnown) is answering for us, not the books.
--------------------------------------------------------------------------
function Permit.cheatUnlocked(chr)
    local T = RR and RR.Training
    if not T then return false end
    for _, r in ipairs(T.allRecipes()) do
        if Permit.knows(chr, r) and not Permit.rawKnows(chr, r) then return true end
    end
    return false
end

--------------------------------------------------------------------------
-- isPro(chr): does he hold the Railroader licence trait (Task 1.F)? The trait is still
-- the only thing that grants the START advantage (RR_Engine env.pro), so the profession
-- keeps a benefit no book can be read for.
--
-- Fails OPEN and LOUDLY when RR_Profession is missing, exactly as RR_Profession's own
-- hasLicense does: a silent yes is indistinguishable from a broken gate.
--------------------------------------------------------------------------
function Permit.isPro(chr)
    local P = RR and RR.Profession
    if not P then
        if not Permit._warnedNoProf then
            print("[Railroader] WARNING: RR_Profession is not loaded -- the licence gate is "
                  .. "DISABLED (everyone counts as a Railroader). Look for a load error above.")
            Permit._warnedNoProf = true
        end
        return true
    end
    return P.hasLicense(chr) == true
end

--------------------------------------------------------------------------
-- knowledge(chr): the plain-data view the pure rules take.
--   { pro = bool, models = { gp7 = bool, ... }, consist = bool }
--------------------------------------------------------------------------
function Permit.knowledge(chr)
    local k = { pro = Permit.isPro(chr), models = {}, consist = false }
    local T = RR and RR.Training
    if not T then return k end
    for id, m in pairs(T.MODELS) do
        k.models[id] = Permit.knows(chr, m.recipe)
    end
    k.consist = Permit.knows(chr, T.BASE.recipe)
    return k
end

--------------------------------------------------------------------------
-- modelOf(rec): which model this locomotive is. There is one today; the field on the
-- record is what a second one will set, and until then the catalogue's default answers.
--------------------------------------------------------------------------
function Permit.modelOf(rec)
    if rec and rec.model then return rec.model end
    local T = RR and RR.Training
    return (T and T.DEFAULT_MODEL) or "gp7"
end

--------------------------------------------------------------------------
-- mayOperate(chr, modelId) / mayConsist(chr): the two public answers, asked by
-- RR_Licence in the cab and by RR_ServerTrain before it will accept a control command.
--
-- The cheat note is NOT printed here: it is a once-per-session diagnostic that belongs
-- where a human is looking at a console, and the server asks this once per control
-- command. RR_Licence prints it; Permit.cheatUnlocked is the shared reading.
--------------------------------------------------------------------------
function Permit.mayOperate(chr, modelId)
    local T = RR and RR.Training
    if not T then return true end                       -- module missing: fail open
    return T.mayOperate(Permit.knowledge(chr), modelId or Permit.modelOf(nil))
end

function Permit.mayConsist(chr)
    local T = RR and RR.Training
    if not T then return true end
    return T.mayConsist(Permit.knowledge(chr))
end

RR = RR or {}
RR.Permit = Permit

return Permit
