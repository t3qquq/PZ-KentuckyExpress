require "Items/ProceduralDistributions"

local function addNordicLoot()
    local sources = {
        CampingLockers = 2.0,
        CampingStoreGear = 2.5,
        CampingStoreTents = 2.5,
        SportStoreAccessories = 2.6,
        SportStoreSneakers = 1.4,
        GarageTools = 0.22,
        CrateCamping = 1.8,
    }
    for key, weight in pairs(sources) do
        local source = ProceduralDistributions.list[key]
        if source and source.items then
            for _, name in ipairs({"Matrix", "Hartola", "Equipe"}) do
                table.insert(source.items, "NordicGear." .. name)
                table.insert(source.items, weight)
            end
        end
    end
end

Events.OnPreDistributionMerge.Add(addNordicLoot)

local storeRooms = {
    sportstore = true, sportstorage = true, camping = true,
    campingstorage = true, outdoorsupply = true,
}
local storeFixtures = {
    counter = true, shelves = true, shelvesmetal = true, displaycase = true,
    crate = true, locker = true, clothingrack = true,
}
local colors = {"NordicGear.Matrix", "NordicGear.Hartola", "NordicGear.Equipe"}

local function stockSkiDisplay(roomName, containerType, container)
    if not storeRooms[roomName] or not storeFixtures[containerType] then return end
    local square = container:getSourceGrid()
    if not square then
        local parent = container:getParent()
        square = parent and parent:getSquare()
    end
    local room = square and square:getRoom()
    local definition = room and room:getRoomDef()
    if not definition then return end

    local stocked = ModData.getOrCreate("NordicGear.StoreStock")
    local key = roomName .. ":" .. definition:getX() .. ":" .. definition:getY() .. ":" .. square:getZ()
    if stocked[key] then return end

    local items = container:getItems()
    for i = 0, items:size()-1 do
        local itemType = items:get(i):getFullType()
        if itemType == colors[1] or itemType == colors[2] or itemType == colors[3] then
            stocked[key] = true
            return
        end
    end
    if container:AddItem(colors[1 + ZombRand(#colors)]) then stocked[key] = true end
end

Events.OnFillContainer.Add(stockSkiDisplay)
