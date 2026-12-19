-- Fletcher: put the bow's worn-visual slots and the quiver's (registered in media/registries.lua) into the human
-- body-location group, after vanilla's own (shared/NPCs/BodyLocations.lua loads first).
require "NPCs/BodyLocations"
require "Fletcher/Core"
local F = Fletcher

F.BODY_SLOTS = { "fletcher:bow", "fletcher:arrow", "fletcher:quiver", "fletcher:backquiver", "fletcher:backquiverlook", "fletcher:bowlight" }

for _, id in ipairs(F.BODY_SLOTS) do
    local ok, err = pcall(function()
        BodyLocations.getGroup("Human"):getOrCreateLocation(ItemBodyLocation.get(ResourceLocation.of(id)))
    end)
    if not ok then print("[Fletcher] body location " .. id .. " not added: " .. tostring(err)) end
end

--[[ Better Dressed - Transmog (EURY_TRANSMOG): at game boot it wears a "Hide Everything" item on every character
     and sets its slot to hide every body location it calls transmoggable, then draws its own copies of real
     clothing. Fletcher's looks are hidden items it never copies, so the bow, the nocked arrow and the back quiver's
     look vanished (Zimnyte's report). Its own API takes our slots out: TransmogDE.addBodyLocationToIgnore, which
     must run before its OnGameBoot setup (a hide rule can't be undone). Now if it loaded first; else from our
     OnGameBoot, which then runs before its (registered earlier). ]]
function F.transmogIgnoreSlots()
    if not (TransmogDE and TransmogDE.addBodyLocationToIgnore) then return false end
    for _, id in ipairs(F.BODY_SLOTS) do pcall(TransmogDE.addBodyLocationToIgnore, id) end
    return true
end
F.transmogIgnoreSlots()
Events.OnGameBoot.Add(function() F.transmogIgnoreSlots() end)
