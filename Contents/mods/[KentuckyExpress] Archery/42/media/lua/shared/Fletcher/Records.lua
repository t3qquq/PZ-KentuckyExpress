--[[
    Fletcher: the archer's longest shot (0.12). A hit (Shots.lua F.resolveShotArrow, single player and the server) at
    least F.LONGEST.min tiles out (across the ground, from where it was loosed: XpRules.lua's info.dist) is checked against
    the character's record (player mod data fl_longestShot, kept by the shooter's own game: on a server, the server tells
    it with a "shotDist" command). A new best shows "New longest shot: N tiles"; the record shows in a bow's context menu.
]]
require "Fletcher/Core"
local F = Fletcher

F.LONGEST = { min = 10, margin = 0.05 }

--- A hit landed dist tiles from where shooter loosed it (single player / the server)
function F.noteShotDistance(shooter, dist)
    dist = tonumber(dist)
    if not (shooter and dist and dist >= F.LONGEST.min and instanceof(shooter, "IsoPlayer")) then return end
    if isServer() then
        sendServerCommand(shooter, "Fletcher", "shotDist", { d = dist })
    else
        F.recordLongest(shooter, dist)
    end
end

--- (the shooter's own game) a new best? Kept, and said. Returns true if it was a record.
function F.recordLongest(player, dist)
    dist = tonumber(dist)
    if not (player and dist) then return false end
    local md = player:getModData()
    local best = tonumber(md.fl_longestShot) or 0
    if dist <= best + F.LONGEST.margin then return false end
    md.fl_longestShot = dist
    F.lastLongest = { player = player, dist = dist, before = best }
    if player:isLocalPlayer() and HaloTextHelper then
        HaloTextHelper.addText(player, getText("IGUI_Fletcher_LongestShot", string.format("%.1f", dist)), "[br/]", 255, 215, 90)
    end
    return true
end

--- This character's record, or nil
function F.longestShot(player)
    local d = player and tonumber(player:getModData().fl_longestShot)
    return d and d > 0 and d or nil
end

return F
