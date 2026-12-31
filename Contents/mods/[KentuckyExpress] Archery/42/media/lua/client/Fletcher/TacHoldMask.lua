--[[
    KE Archery: clears Tactical Hold's arm poses off anyone holding a bow or crossbow.

    shared/Fletcher/Compat.lua (F.compatTacHold) stops Tactical Hold from giving the local player a pose. What it can't
    reach is the poses Tactical Hold puts on characters without asking getRequiredAiming():
      - other players: it copies each one's synced pose (modData TacHoldPose / TacPHoldPose) onto them, and takes off
        only poses ticked in this client's own options, so someone who swapped a High Ready gun for a bow kept the
        rifle arms here for good when High Ready is off here
      - the local player: a pose left over while aiming, or in saved modData
    It sets the masks again every OnPlayerUpdate, so this has to run after it in the same event. This file is in
    client/ for that: client Lua loads after shared, so this OnGameStart handler (and the OnPlayerUpdate one it adds)
    is registered after Tactical Hold's.
]]
if isServer() then return end
require "Fletcher/Core"
require "Fletcher/Api"
local F = Fletcher

-- every mask value Tactical Hold sets (AnimSets/player/maskingright, maskingleft); any other mask is left alone.
-- A pose Tactical Hold adds or renames is one line here.
F.TACHOLD_MASKS = {
    RightHandMask = {
        TacGunPose = true, TacGunPoseHighReady = true, TacGunPoseLowready = true, TacGunResting = true,
        TacGunClassicStockGrip = true, Vanilla = true,
        TacPistolRight = true, TacPistolRightHigh = true, TacPistolRightLow = true, TacPistolRightVanilla = true,
    },
    LeftHandMask = {
        TacPistolLeft = true, TacPistolLeftHigh = true, TacPistolLeftLow = true, TacPistolLeftVanilla = true,
    },
}

local logged = {}       -- ("player/pose" already logged: Tactical Hold can set the same one again every update)

--- Take Tactical Hold's masks off a character holding a Fletcher launcher
function F.tacHoldClear(character)
    if not (character and F.isLauncher(character:getPrimaryHandItem())) then return end
    for name, poses in pairs(F.TACHOLD_MASKS) do
        local pose = character:getVariableString(name)
        if pose and poses[pose] then
            character:clearVariable(name)
            local key = tostring(character:getUsername()) .. "/" .. pose
            if not logged[key] then
                logged[key] = true
                print("[KE-Archery] Tactical Hold pose cleared from a bow holder: " .. key .. " (logged once each)")
            end
        end
    end
end

function F.tacHoldSweep(player)
    F.tacHoldClear(player)
    if not isClient() then return end
    local players = getOnlinePlayers()
    for i = 0, players:size() - 1 do
        local other = players:get(i)
        if other ~= player then F.tacHoldClear(other) end
    end
end

Events.OnGameStart.Add(function()
    if not (TacHold or TacPHold) then return end
    Events.OnPlayerUpdate.Add(function(player) F.tacHoldSweep(player) end)
    print("[KE-Archery] Tactical Hold found: its poses are kept off bows and crossbows")
end)
