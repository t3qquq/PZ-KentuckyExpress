--[[
    Fletcher: archery overhaul for Build 42 (design: "Fletcher Design Notes.md" at the repo root).

    Shared core: the mod table, version and logging. Systems (items, crafting, the Archery skill,
    the server-authoritative projectile system) and the animation wiring come in later phases.
]]

Fletcher = Fletcher or {}
local F = Fletcher

F.VERSION = "0.13.0"

function F.log(msg)
    print("[Fletcher] " .. tostring(msg))
end

-- Multiplayer messages about something at a place (a flight, a hit, an arrow stuck in a zombie, a flare...) go only to
-- the players near it: a client farther away has nothing there loaded to show it on (its cell is about 50 tiles
-- each way), and up to 0.12 every client replayed every shot on the server.
F.NET = { nearTiles = 70,     -- (server) a message goes to the online players this close to its spot (either end of a flight)
          findTiles = 2 }     -- (client) its zombie is looked for this many squares round where the server saw it

--- (Server) Send a "Fletcher" command to the online players within F.NET.nearTiles of (x, y) or of (x2, y2) (optional:
--- a flight's other end), except `skip`. No position: to everyone, as before. Returns how many it went to.
function F.sendNear(command, args, x, y, x2, y2, skip)
    x, y = tonumber(x), tonumber(y)
    if not (x and y) then sendServerCommand("Fletcher", command, args); return -1 end
    x2, y2 = tonumber(x2), tonumber(y2)
    local list = getOnlinePlayers()
    local r, n = F.NET.nearTiles, 0
    for i = 0, (list and list:size() or 0) - 1 do
        local p = list:get(i)
        if p ~= skip then
            local px, py = p:getX(), p:getY()
            if (math.abs(px - x) <= r and math.abs(py - y) <= r)
                    or (x2 and y2 and math.abs(px - x2) <= r and math.abs(py - y2) <= r) then
                sendServerCommand(p, "Fletcher", command, args)
                n = n + 1
            end
        end
    end
    return n
end

return F
