require "BearMod_Config"
BearMod.HitStateRelease = {}

-- Only the server finish path (or its received visual command) calls this.
-- Do not index ActionContext/AdvancedAnimator; use exposed character wrappers.
function BearMod.HitStateRelease.finish(bear)
    if not (isClient() or isServer()) or not bear then return end
    local ok, err = pcall(function()
        local kind = bear:getAnimalType()
        if kind ~= "bearmale" and kind ~= "bearfemale" and kind ~= "bearcub" then return end
        if bear:getVariableBoolean("BearModHitStagger")
            or bear:getVariableBoolean("bearDeath")
            or bear:getVariableBoolean("bearOnHook") or bear:isDead() then return end
        local root = bear:getCurrentActionContextStateName()
        bear:setHitReaction("")
        if root == "hitreaction" then
            bear:reportEvent("ActiveAnimFinishing")
            if BearMod.isDebug("RENDER") then
                print("BMHITRELEASE id=" .. tostring(bear:getAnimalID())
                    .. " phase=finish_event root=" .. root)
            end
        end
    end)
    if not ok then print("BMHITRELEASE error=" .. tostring(err)) end
end
