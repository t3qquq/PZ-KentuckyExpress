--[[
    [KentuckyExpress] Archery Fix - a bow slung on / taken off the back (client)

    Ported from "[B42] Fletcher Archery Fixes" 1.0.4 (Workshop 3838379817, BackEquipFix.lua) so the
    server does not need that mod. The code is the original's; only the log tag changed and it stays
    silent when Fletcher is not enabled. The guard field (ISEquipWeaponAction.fafix_backEquip) is kept,
    so if that mod is enabled too, whichever loads first installs and the other one stands down.

    The bug (Fletcher 0.13.0, any view, single player too):
      Fletcher shows a bow in the hands as a worn look item on the bow (left) hand, and gives the bow item
      itself an invisible model while held (F.HELD_SPRITE) and a back model while on the back
      (F.BACK_SPRITES), set by its sync every F.BOW_SLOW_SYNC_MS. The game's back animations move the
      weapon's own model in the hands:
      - taking it off the back (ISEquipWeaponAction from the hotbar), Fletcher shows the bow in the left
        hand from the first frame (F.onEquipStart: "the bow's rest visual while it's being taken out"),
        and at "detachConnect" the game puts the bow's model, still its back model, in BOTH hands (a
        two-handed weapon): two or three bows at once;
      - slinging it (ISUnequipAction from a hotbar slot, or ISAttachItemHotbar), the bow stays in the left
        hand all through (Fletcher's rest visual while unequipping), the right hand carries its invisible
        held model, and once on the back it shows only at Fletcher's next sync.

    The fix, what a player expects:
      - slinging: the bow leaves the left hand at once, the right hand carries it (the bow's back model,
        the only other model a bow has) to the back, and it shows on the back from "attachConnect";
      - taking it off: the bow stays on the back until "detachConnect", the right hand alone brings it
        round, and it goes to the left hand when the action ends.
      Crossbows (their own held models) and bows taken from the bags are not changed.
]]

if isServer() then return end

local fletcherOn = false
pcall(function() fletcherOn = getActivatedMods():contains("Fletcher") end)
if not fletcherOn then return end

require "TimedActions/ISEquipWeaponAction"
require "TimedActions/ISAttachItemHotbar"
require "TimedActions/ISUnequipAction"

local TAG = "[KE-FletcherFix] "
local moving = {}            -- character -> { item, at, stowed, drawn }: a bow on its way to / from the back
                             -- (stowed: on the back, the game not done taking it out of the hands yet;
                             --  drawn: off the back, the game not done putting it in the hands yet)
local MAX_MS = 5000          -- (safety: forgotten after this, whatever happened to the action)

local function movingItem(character)
    local m = moving[character]
    if not m then return nil end
    if getTimestampMs() - m.at > MAX_MS then moving[character] = nil; return nil end
    if m.stowed and not character:isEquipped(m.item) then moving[character] = nil; return nil end
    if m.drawn and character:isEquipped(m.item) then
        -- in the hand at last: the right hand's model goes and the left-hand look comes in the same sync
        moving[character] = nil
        if m.item:getWeaponSprite() ~= Fletcher.HELD_SPRITE then m.item:setWeaponSprite(Fletcher.HELD_SPRITE) end
        return nil
    end
    return m.item
end

local function setSprite(item, sprite)
    if sprite and item:getWeaponSprite() ~= sprite then item:setWeaponSprite(sprite); return true end
    return false
end

local function install()
    local F = Fletcher
    local E, H = ISEquipWeaponAction, ISAttachItemHotbar
    if not (F and E and H and type(F.wantedVisual) == "function" and type(F.isHandBow) == "function"
            and type(F.syncBowSprites) == "function" and type(F.syncAttachedSprites) == "function"
            and F.HELD_SPRITE and F.BACK_SPRITES) then
        return false
    end
    if E.fafix_backEquip then return true end
    E.fafix_backEquip = true

    local function handBow(item) return item ~= nil and F.isHandBow(item) end
    local function carried(item) return F.BACK_SPRITES[item:getFullType()] end      -- (the model the right hand carries)

    local function begin(character, item) moving[character] = { item = item, at = getTimestampMs() } end
    local function finish(character, held)
        moving[character] = nil
        pcall(function()
            if held and character:isEquipped(held) then setSprite(held, F.HELD_SPRITE) end
            if F.syncBow then F.syncBow(character, true) else F.syncBowSprites(character) end
        end)
    end

    -- taking it off the back
    local eStart, eAnim, eStop, ePerform = E.start, E.animEvent, E.stop, E.perform
    E.start = function(self, ...)
        if self.fromHotbar and handBow(self.item) then begin(self.character, self.item) end
        return eStart(self, ...)
    end
    E.animEvent = function(self, event, ...)
        local mine = event == "detachConnect" and movingItem(self.character) == self.item
        if mine then pcall(setSprite, self.item, carried(self.item)) end
        local r = eAnim(self, event, ...)
        if mine then
            pcall(function()
                self:setOverrideHandModels(self.item, nil)          -- (the right hand only)
                self.character:resetModelNextFrame()
            end)
        end
        return r
    end
    E.stop = function(self, ...)
        local mine = movingItem(self.character) == self.item and self.item ~= nil
        local r = eStop(self, ...)
        if mine then finish(self.character) end
        return r
    end
    E.perform = function(self, ...)
        local mine = movingItem(self.character) == self.item and self.item ~= nil
        local r = ePerform(self, ...)
        if mine then
            -- the right hand keeps the bow until the game has put it in the hands; then one sync swaps it for
            -- the left-hand look (movingItem, above), with one model rebuild: no frame without a bow, none with two
            local m = moving[self.character]
            if m then m.drawn, m.at = true, getTimestampMs() end
            pcall(function() if F.syncBow then F.syncBow(self.character, true) end end)
        end
        return r
    end

    -- slinging it on the back: from a hotbar slot (ISUnequipAction), or onto one (ISAttachItemHotbar)
    local function stowed(character, item)
        local m = moving[character]
        if not (m and m.item == item) then return end
        m.stowed = true
        pcall(function()
            F.fafix_syncAttachedSprites(character, nil)   -- (its back model, over a bag too, now)
            character:resetModelNextFrame()
        end)
    end
    local function wrapSling(cls, wanted)
        local cStart, cAnim, cStop, cPerform = cls.start, cls.animEvent, cls.stop, cls.perform
        cls.start = function(self, ...)
            local item = self.item
            if isClient() and item and cls == H then item = self.character:getInventory():getItemById(item:getID()) or item end
            if wanted(self, item) then
                begin(self.character, item)
                pcall(setSprite, item, carried(item))           -- (before the game puts it in the right hand)
            end
            return cStart(self, ...)
        end
        cls.animEvent = function(self, event, ...)
            local mine = event == "attachConnect" and self.item ~= nil and movingItem(self.character) == self.item
            local r = cAnim(self, event, ...)
            if mine then stowed(self.character, self.item) end
            return r
        end
        cls.stop = function(self, ...)
            local mine = self.item ~= nil and movingItem(self.character) == self.item
            if mine then moving[self.character] = nil end
            local r = cStop(self, ...)
            if mine then finish(self.character) end
            return r
        end
        cls.perform = function(self, ...)
            local mine = self.item ~= nil and movingItem(self.character) == self.item
            local r = cPerform(self, ...)
            if mine then stowed(self.character, self.item) end   -- (no animation event: on the back now)
            return r
        end
    end
    wrapSling(H, function(self, item) return handBow(item) and self.character:isEquipped(item) end)
    local U = ISUnequipAction
    if U then wrapSling(U, function(self, item) return self.fromHotbar and handBow(item) end) end

    -- Fletcher's sync leaves the moving bow's model alone, and shows no bow in the left hand meanwhile
    local syncAttached = F.syncAttachedSprites
    F.fafix_syncAttachedSprites = syncAttached
    F.syncAttachedSprites = function(character, held, ...)
        return syncAttached(character, movingItem(character) or held, ...)
    end
    local syncSprites = F.syncBowSprites
    F.fafix_syncBowSprites = syncSprites
    F.syncBowSprites = function(character, ...)
        local it = movingItem(character)
        if not it then return syncSprites(character, ...) end
        local changed = syncAttached(character, it)               -- (the other launchers on the back only)
        if changed then character:resetModelNextFrame() end
        return changed
    end
    local wanted = F.wantedVisual
    F.fafix_wantedVisual = wanted
    F.wantedVisual = function(player, bow, ...)
        local it = movingItem(player)
        if it then
            local held = bow or (F.equippedBow and F.equippedBow(player))
            if held == nil or held == it then return nil end       -- (the bow is in the right hand or on the back)
        end
        return wanted(player, bow, ...)
    end
    print(TAG .. "back sling fix active: a bow goes to / from the back in the right hand, one bow at a time")
    return true
end

if not install() then
    Events.OnGameStart.Add(function()
        if not install() then
            print(TAG .. "Fletcher's bow hooks not found: back sling fix inactive (Fletcher changed?)")
        end
    end)
end
