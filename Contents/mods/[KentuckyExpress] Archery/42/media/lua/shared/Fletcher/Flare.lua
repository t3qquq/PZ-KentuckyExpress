--[[
    Fletcher: flare arrows (#59). A flare tube on the head, struck as it's loosed (no lighter needed): it flies with a
    red glow and burns where it ends up for F.FLARE.seconds, lighting the area red and fading at the end. It never
    starts a fire. In a zombie it rides along on it. While it burns it hisses: a soft noise every few seconds
    that draws the zombies near it (F.FLARE.noise, much quieter than a noisemaker), so it's a tool, not a free light.
    The arrow is used up (a spent flare).

    Where the shot resolves (single player, or the server): F.arrowFlare from F.resolveShot (Shots.lua) starts the
    noise (F.noises, followed onto a zombie) and the light: in single player directly, on a server through a
    "flare" command to every client (lights are local to each client: client/Fletcher/FlareLight.lua). Time is
    world time, so a pause stops it and fast-forward burns it faster; every client ends it at the same moment.
]]
require "Fletcher/Core"
require "Fletcher/Shots"
local F = Fletcher

F.FLARE = {
    seconds = 60,                               -- how long it burns (at normal game speed)
    fade = 0.25,                                -- the last share of it dims to nothing
    radius = 8,                                 -- tiles of red light
    color = { 1.0, 0.18, 0.1 },
    flicker = 0.12,                             -- +- brightness, a little each update
    noise = { radius = 8, volume = 8, every = 3 },   -- a soft hiss (the noisemaker: radius 18, volume 18)
    sound = "BlowTorch",                        -- vanilla's torch hiss, while it burns
}

--- World hours a flare burns (F.FLARE.seconds of play at normal speed, whatever the day length)
function F.flareHours()
    local mpd = getGameTime() and getGameTime().getMinutesPerDay and getGameTime():getMinutesPerDay() or 60
    return F.FLARE.seconds * 24 / (math.max(1, mpd) * 60)
end

--- What a target is to the network: "zombie" / "animal" / "player", or nil
local function kindOf(t)
    if not (t and t.getOnlineID) then return nil end
    if instanceof(t, "IsoZombie") then return "zombie" end
    if instanceof(t, "IsoAnimal") then return "animal" end
    if F.isPerson and F.isPerson(t) then return "player" end
    return nil
end

--- A flare arrow arrived at (x, y, z), in `shot.target` if it hit a living one: burn there. Returns the flare.
function F.arrowFlare(shot, x, y, z)
    if not (x and y) then return nil end
    z = math.floor(z or 0)
    local t = shot and shot.target
    if t and t.isDead and t:isDead() then t = nil end
    local ends = getGameTime():getWorldAgeHours() + F.flareHours()
    local fl = { x = x, y = y, z = z, follow = t, ends = ends }
    -- the hiss draws zombies: pulses for as long as it burns, from where it is (onNoiseTick follows `follow`)
    local n = F.FLARE.noise
    table.insert(F.noises, { x = x, y = y, z = z, follow = t, n = n, left = math.max(1, math.floor(F.FLARE.seconds / n.every)),
                             next = getTimestampMs() + n.every * 1000 })
    F.lastFlare = fl
    if isServer() then
        F.sendNear("flare", { x = x, y = y, z = z, ends = ends, id = t and t:getOnlineID() or -1,   -- (the players near it)
                              kind = kindOf(t) or "none" }, x, y)
    elseif F.startFlareLight then
        F.startFlareLight(x, y, z, ends, t)
    end
    return fl
end

return F
