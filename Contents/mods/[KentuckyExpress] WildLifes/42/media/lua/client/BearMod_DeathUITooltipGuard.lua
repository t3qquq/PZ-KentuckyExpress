-- Build 42 can render ISEquippedItem for one more frame after the local
-- IsoPlayer / player context menu has been removed on death.  Vanilla
-- checkToolTip() dereferences both values without a nil guard and, with
-- Break On Error enabled, opens the Lua debugger.  Keep normal UI behaviour
-- untouched and skip only that transient teardown frame.
require "ISUI/ISEquippedItem"

if ISEquippedItem and not ISEquippedItem._BearModDeathGuardInstalled then
    local vanillaCheckToolTip = ISEquippedItem.checkToolTip

    function ISEquippedItem:checkToolTip()
        local player = getSpecificPlayer(self.playerNum)
        local contextMenu = getPlayerContextMenu(self.playerNum)

        if not player or not contextMenu then
            if self.toolRender then
                self.toolRender:setVisible(false)
            end
            if self.doToolTip then
                self:doToolTip(false, nil)
            end
            return
        end

        return vanillaCheckToolTip(self)
    end

    ISEquippedItem._BearModDeathGuardInstalled = true
end
