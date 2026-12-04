WolfPredatorTerrain = WolfPredatorTerrain or {}

-- B42.20.4 BuildRecipeCode.floor / ISBuildIsoEntity creates IsoThumpable
-- floors with isFloor=true. Legacy ISWoodenFloor uses plain IsoObject instead;
-- these are the three vanilla WoodFloorLvl1/2/3 sprites (not natural ground).
local woodenFloorSprites = {
    carpentry_02_56 = true,
    carpentry_02_57 = true,
    carpentry_02_58 = true,
}

function WolfPredatorTerrain.hasConstructedFloor(square)
    if not square then return false end
    -- Inspect all objects: a construction/overlay need not be the first floor.
    -- Never use getPlayerBuiltFloor(): it also returns ordinary outdoor ground.
    local objects = square:getObjects()
    for i = 0, objects:size() - 1 do
        local object = objects:get(i)
        if object then
            if instanceof(object, "IsoThumpable") and object:isFloor() then return true end
            local sprite = object:getSprite()
            local name = sprite and sprite:getName() or nil
            if name and woodenFloorSprites[name] then return true end
        end
    end
    return false
end

return WolfPredatorTerrain
