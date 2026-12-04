require "BearMod_Config"
local clients = setmetatable({}, { __mode = "k" })

local function finite(n)
    return type(n) == "number" and n == n and n > -math.huge and n < math.huge
end

local function receive(module, command, player, args)
    if not isServer() or module ~= "BearModBallistics" or command ~= "shot"
        or not player or not BearMod.isEnabled() then return end
    local now = getTimestampMs()
    local state = clients[player]
    if not state then state = { seq = 0, at = now, tokens = 4, logAt = 0 }; clients[player] = state end
    local function reject(reason)
        if BearMod.isDebug("HEALTH") and now >= state.logAt then
            state.logAt = now + 1000
            print("BMBALLISTIC phase=mp_reject shooter=" .. tostring(player:getOnlineID())
                .. " reason=" .. reason)
        end
    end
    if type(args) ~= "table" or args.version ~= 1 then reject("protocol"); return end
    for _, key in ipairs({"seq", "weaponId", "x", "y", "z", "dx", "dy"}) do
        if not finite(args[key]) then reject("invalid_number"); return end
    end
    if args.seq ~= math.floor(args.seq) or args.seq > 9007199254740991
        or args.seq <= state.seq then reject("sequence"); return end
    -- Consume sequence even on rejected requests; no same-packet retry damage.
    state.seq = args.seq
    if player:isDead() or not player:getSquare() then reject("player"); return end
    local weapon = player:getPrimaryHandItem()
    if not weapon or not instanceof(weapon, "HandWeapon") or not weapon:isRanged()
        or weapon:getFullType() ~= args.weapon or weapon:getID() ~= args.weaponId then
        reject("equipped_weapon"); return
    end
    local ox, oy = args.x - player:getX(), args.y - player:getY()
    if ox * ox + oy * oy > 9 or math.abs(args.z - player:getZ()) > 0.5 then
        reject("origin"); return
    end
    local length = math.sqrt(args.dx * args.dx + args.dy * args.dy)
    if length < 0.9 or length > 1.1 then reject("direction"); return end
    -- Bounded allowance tolerates batched reliable packets. No client damage,
    -- target ID, skill, range, pellet count or critical result is accepted.
    state.tokens = math.min(4, state.tokens + math.max(0, now - state.at) / 50)
    state.at = now
    if state.tokens < 1 then reject("rate"); return end
    state.tokens = state.tokens - 1
    if not BearMod.Ballistics or not BearMod.Clock then reject("not_ready"); return end
    local shot = {
        key = "mp:" .. tostring(player:getOnlineID()) .. ":" .. tostring(args.seq),
        at = BearMod.Clock.now(), x = args.x, y = args.y, z = args.z,
        dx = args.dx / length, dy = args.dy / length,
        mpValidated = true, player = player, hits = {},
    }
    if BearMod.isDebug("HEALTH") then
        print("BMBALLISTIC phase=mp_accept key=" .. shot.key
            .. " weapon=" .. weapon:getFullType())
    end
    BearMod.Ballistics.queueShot(player, weapon, shot)
end

Events.OnClientCommand.Add(receive)
