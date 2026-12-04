require "BearMod_ButcheringSupport"
require "BearMod_Config"
require "TimedActions/Animals/ISButcherAnimal"
require "TimedActions/Animals/ISPutAnimalOnHook"
require "TimedActions/Animals/ISGetAnimalBones"
require "TimedActions/Animals/ISDropAnimalCorpseAndThen"

local DEBUG_BUTCHERING = BearMod.isDebug("BUTCHERING")
local systemPrint = print
local function print(...)
    if DEBUG_BUTCHERING then systemPrint(...) end
end

print("BMBUTCH actions_loaded")

if not BearModButchering.originalGetBonesUpdate then
    BearModButchering.originalGetBonesUpdate = ISGetAnimalBones.update
    function ISGetAnimalBones:update()
        local isBear = BearModButchering.isBearCorpse(self.body)
        if not isBear then
            return BearModButchering.originalGetBonesUpdate(self)
        end
        if self.body then self.character:faceThisObject(self.body) end
    end
end

-- Timed actions complete authoritatively on the server in multiplayer. Repeat
-- normalization there instead of trusting a client-side context-menu repair.
if not BearModButchering.originalButcherIsValid then
    BearModButchering.originalButcherIsValid = ISButcherAnimal.isValid
    function ISButcherAnimal:isValid()
        BearModButchering.normalizeCorpse(self.body)
        return BearModButchering.originalButcherIsValid(self)
    end
end

if not BearModButchering.originalButcherComplete then
    BearModButchering.originalButcherComplete = ISButcherAnimal.complete
    function ISButcherAnimal:complete()
        BearModButchering.normalizeCorpse(self.body)
        local body = self.body
        local result = BearModButchering.originalButcherComplete(self)
        BearModButchering.refreshBearSkeleton(body, "butcher_complete")
        return result
    end
end

if not BearModButchering.originalGetBonesComplete then
    BearModButchering.originalGetBonesComplete = ISGetAnimalBones.complete
    function ISGetAnimalBones:complete()
        local data = self.body and self.body:getModData()
        local animalType = data and string.lower(tostring(
            data["BearModOriginalAnimalType"] or data["AnimalType"] or ""))
        local def = animalType
            and AnimalPartsDefinitions.animals[animalType .. "brown"]
        if not def or not def.bones then
            return BearModButchering.originalGetBonesComplete(self)
        end

        for _, part in ipairs(def.bones) do
            ButcheringUtil.addAnimalPart(part, self.character, self.body)
        end
        self.character:getInventory():setDrawDirty(true)
        if self.body:getSquare() then
            self.body:getSquare():removeCorpse(self.body, false)
        end
        print("BMBUTCH bear_bones_collected type=" .. tostring(animalType))
        return true
    end
end

-- Vanilla's inventory "drop then butcher/get bones" action does not expose
-- the newly-created corpse to mods.  Reproduce that short completion path for
-- bears so the reconstructed body is normalized and its dead pose invalidated
-- before the follow-up action starts.
if not BearModButchering.originalDropCorpseComplete then
    BearModButchering.originalDropCorpseComplete = ISDropAnimalCorpseAndThen.complete
    function ISDropAnimalCorpseAndThen:complete()
        local isBear = BearModButchering.isBearCorpse(self.item)
        if not isBear then
            return BearModButchering.originalDropCorpseComplete(self)
        end

        local inventory = self.character:getInventory()
        inventory:Remove(self.item)
        sendRemoveItemFromContainer(inventory, self.item)
        local square = self.character:getCurrentSquare()
        local corpse = square and square:tryAddCorpseToWorld(self.item, 0.5, 0.5)
        if not corpse then return false end

        BearModButchering.normalizeCorpse(corpse)
        BearModButchering.restoreBearCorpseRender(corpse, "inventory_drop")

        if self.andThen then
            if isServer() then
                local args = { corpse = corpse, onlineID = self.character:getOnlineID() }
                sendServerCommand(self.character, "animalCorpse", self.andThen, args)
            elseif not isClient() then
                if self.andThen == "butcher" then
                    ISTimedActionQueue.add(ISButcherAnimal:new(self.character, corpse))
                elseif self.andThen == "getBones" then
                    ISTimedActionQueue.add(ISGetAnimalBones:new(self.character, corpse))
                end
            end
        end
        print("BMBUTCH bear_corpse_dropped followup=" .. tostring(self.andThen))
        return true
    end
end

if not BearModButchering.originalHookComplete then
    BearModButchering.originalHookComplete = ISPutAnimalOnHook.complete
    function ISPutAnimalOnHook:complete()
        local isBear = BearModButchering.isBearCorpse(self.body)
        if isBear then BearModButchering.normalizeCorpse(self.body) end
        local result = BearModButchering.originalHookComplete(self)
        local animal = self.hook and self.hook:getAnimal()
        if isBear and result and animal then
            local animalType = string.lower(tostring(animal:getAnimalType() or ""))
            local avatar = AnimalAvatarDefinition and AnimalAvatarDefinition[animalType]
            local requestedSize = avatar and tonumber(avatar.animalPositionSize)
            local appliedSize = nil
            local animalSize = nil
            pcall(function()
                -- Vanilla creates the hook animal with the avatar size first,
                -- then replaces its modData with the corpse data. Bear corpses
                -- carry animalSize=1, which can overwrite the hook scale. Apply
                -- the avatar size once more after vanilla has finished.
                if requestedSize then
                    animal:getData():setSizeForced(requestedSize)
                end
                appliedSize = animal:getData():getSize()
                animalSize = animal:getAnimalSize()
                -- Select the destination first, then release locomotion.  The
                -- explicit variable mirrors vanilla's 3D hook preview and
                -- prevents Bear37 selectors from winning the first render.
                animal:setOnHook(true)
                animal:setVariable("onhook", true)
                animal:setVariable("bearOnHook", true)
                animal:getModData().BearModOnHookVisual = true
                animal:setVariable("bPathfind", false)
                animal:setVariable("bMoving", false)
                animal:setVariable("animalRunning", false)
                animal:setVariable("bearChase", false)
                animal:setVariable("bearWalk", false)
                animal:setVariable("bearHold", false)
                animal:stopAllMovementNow()
                animal:getBehavior():setBlockMovement(true)
                if animal.transmitModData then animal:transmitModData() end
            end)
            print("BMBUTCH bear_hook_pose_requested type="
                .. tostring(animal:getAnimalType())
                .. " requestedSize=" .. tostring(requestedSize)
                .. " appliedSize=" .. tostring(appliedSize)
                .. " animalSize=" .. tostring(animalSize))
        end
        return result
    end
end
