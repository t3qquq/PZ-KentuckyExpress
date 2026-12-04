require "UndeadWildlife_Core"
require "Definitions/animal/ButcheringUtil"
require "TimedActions/Animals/ISButcherAnimal"
require "TimedActions/Animals/ISGetAnimalBones"
require "TimedActions/Animals/ISPutAnimalOnHook"

local vanillaSetAnimalBodyData = setAnimalBodyData

function setAnimalBodyData(died, modData)
    vanillaSetAnimalBodyData(died, modData)
    if UndeadWildlife.SkeletalTypes[died:getAnimalType()] then
        modData.UndeadWildlifeNoButcher = true
        modData.parts = nil
        modData.leather = nil
        modData.babyLeather = nil
        modData.head = nil
        modData.BloodQty = 0
    end
end

local vanillaButcherAnimalFromGround = ButcheringUtil.butcherAnimalFromGround

function ButcheringUtil.butcherAnimalFromGround(carcass, player, keepCorpse)
    if UndeadWildlife.isNoButcherCorpse(carcass) then
        return nil
    end
    return vanillaButcherAnimalFromGround(carcass, player, keepCorpse)
end

local vanillaButcherIsValid = ISButcherAnimal.isValid

function ISButcherAnimal:isValid()
    return not UndeadWildlife.isNoButcherCorpse(self.body) and vanillaButcherIsValid(self)
end

local vanillaBonesIsValid = ISGetAnimalBones.isValid

function ISGetAnimalBones:isValid()
    return not UndeadWildlife.isNoButcherCorpse(self.body) and vanillaBonesIsValid(self)
end

local vanillaHookIsValid = ISPutAnimalOnHook.isValid

function ISPutAnimalOnHook:isValid()
    return not UndeadWildlife.isNoButcherCorpse(self.body) and vanillaHookIsValid(self)
end
