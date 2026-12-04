--***********************************************************************
-- Railroader / RR_MPRules  -- PURE: who is allowed to run the mod
--
-- Engine-free half of the multiplayer guard (client/Railroader/RR_MP.lua reads the
-- four engine flags and hands them here). Same split as RR_SleepRules/RR_Sleep and
-- RR_Cab/RR_CabClimate: the rule is a table in, a verdict out, unit-tested offline.
--
-- THE RULE. Railroader has no server authority: the loco is posed, the zombies are
-- killed, the obstacles are destroyed and the switches are thrown by client-side Lua.
-- That is the world in singleplayer, and a lie everywhere else. So:
--     singleplayer  -> run
--     co-op HOST    -> run  (his process owns the server; best-effort, unverified)
--     any other client -> stand down
-- An explicit override always wins, in both directions.
--***********************************************************************

local MPRules = {}

--------------------------------------------------------------------------
-- decide(env) -> blocked, reason
--   env.client    true if this game is a connected client (isClient())
--   env.coopHost  true if this process launched the co-op server
--   env.override  nil = follow the rule, true = force ON, false = force OFF
-- `reason` is a short stable token, meant for the log line and the tests -- not
-- for the player, who gets IGUI_RR_MPOff instead.
--------------------------------------------------------------------------
function MPRules.decide(env)
    env = env or {}
    if env.override == true  then return false, "forced-on"  end
    if env.override == false then return true,  "forced-off" end
    if not env.client        then return false, "singleplayer" end
    if env.coopHost          then return false, "coop-host" end
    return true, "client"
end

--------------------------------------------------------------------------
-- blocked(env) -- the boolean alone, for callers that don't want the reason.
--------------------------------------------------------------------------
function MPRules.blocked(env)
    local b = MPRules.decide(env)
    return b
end

--------------------------------------------------------------------------
-- IS THIS PLAYER A SERVER ADMIN?  (added 2026-08-17 for the MP-beta blocker (A))
--
-- WHY THIS IS A SHARED RULE AND NOT TWO LOCAL ONES. The re-rail back door is asked
-- twice -- once on the client, to decide whether the entry is DRAWN, and once on the
-- server, which is the authority (RR_ServerTrain.isAdminPlayer). On 2026-08-17 the two
-- disagreed and the evening ended on a wreck nobody could lift: the server was ready to
-- do it, the client would not offer it. So the question now has exactly one definition
-- and both halves feed it the same shape.
--
-- THE ENGINE'S OWN isAdmin() IS NOT TRUSTWORTHY AND THAT IS THE WHOLE POINT.
-- LuaManager$GlobalObject.isAdmin() is
--     GameClient.client && GameClient.connection.getRole() == Roles.getDefaultForAdmin()
-- -- a REFERENCE-IDENTITY test against the one Role object in the registry. And the two
-- packets that install a role on a client both install a FRESHLY PARSED COPY:
--     ConnectedPacket (login)      : `Role role = new Role(""); role.parse(bb);`
--                                    then `connection.setRole(role)`   (:157-160)
--     ExtraInfoPacket (role change): the same, in parse() (:155-156) -> processClient
--                                    `GameClient.connection.setRole(this.role)` (:189)
-- so after either of them `getRole() == Roles.getDefaultForAdmin()` is FALSE even though
-- the role is named "admin" and carries every admin capability. Only RolesPacket repairs
-- it -- its updateRole() resolves through `Roles.getOrDefault(name)` (:120-122) -- and
-- that packet is sent only when the role SET is edited or on explicit request.
-- `/setaccesslevel` ends in GameServer.changeRole -> `sendPlayerExtraInfo(pl, null)`
-- (GameServer:3772), i.e. exactly the packet that breaks the identity. Hence the report:
-- access level granted, chat confirmed, `isAdmin=false`, and false again after a full
-- reconnect (login is ConnectedPacket, which is broken the same way).
--
-- So the rule is by NAME, which is what both `IsoPlayer.getAccessLevel()` (= role.getName())
-- and the global `getAccessLevel()` (= GameClient.connection.getRole().getName()) report
-- correctly through every packet. `flag` (the engine's isAdmin()) is still accepted as an
-- OR: when it is true it is right, it is only its FALSE that means nothing.
--
-- VANILLA AGREES, and that is worth more than our own reasoning: its admin-only world map
-- and minimap are gated on `isClient() and getAccessLevel() == "admin"` (ISWorldMap.lua:36,
-- :166, :911, ISMiniMap.lua:130) -- by name, not by isAdmin(). Where vanilla does use
-- isAdmin() it pairs it with a name test (AdminContextMenu.lua:23,
-- ISVehicleMechanics.lua:212). Nothing in the shipped Lua trusts isAdmin() alone to decide
-- an admin-only capability.
--
-- ONE LIMITATION, DELIBERATELY NOT CODED AROUND: a server owner who RENAMES the role that
-- `Roles.defaultForAdmin` points at gets a role that this test does not recognise. There is
-- no single "is admin" Capability to ask instead -- Role.hasAdminPower() is far too broad
-- (an `observer` holds ToggleGodModHimself/ToggleInvisibleHimself/ToggleNoclipHimself and
-- would pass it), and inventing our own capability policy for a back door is worse than
-- matching the game. Vanilla's own map gate has exactly this limitation. `/setaccesslevel`
-- resolves through `Roles.getRole("admin")`, so the default install is the case that counts.
--
-- env.level  role name from any source (string; nil/"" = unknown)
-- env.level2 a second source, so a stale one cannot lock an admin out
-- env.flag   the engine's isAdmin(), used only to say YES
--------------------------------------------------------------------------
--------------------------------------------------------------------------
-- MAY THIS SEAT WORK THE CONTROL STAND?  (added 2026-08-17 for MP-beta defect (I))
--
-- Seat 0 (or nil) is the DRIVER; 1..n are passengers, and only the netcode ever hands
-- one out -- in singleplayer there is one seat and `seat` is always 0, so this reads
-- `true` for every solo player and the branches behind it are dead code there.
--
-- WHY IT IS A SHARED RULE FOR A ONE-LINE TEST. On the beta evening the answer was
-- written down in exactly ONE of the four places that needed it -- RR_Ride's keyboard
-- handler -- so the keyboard refused (silently) while the CONTROLLER, the cab radial
-- menu and the light switches all still worked from the passenger seat. A passenger
-- could crank the diesel and cycle the headlight but not touch the throttle, which is
-- worse than either clean answer: the seat looked broken rather than occupied.
-- One rule, called at every choke point, is what stops that recurring.
--
-- The RULE ITSELF is deliberately conservative and is NOT a design change: it is the
-- rule RR_Ride's keyboard handler already carried ("a passenger is not at the controls,
-- including the light switches"). Whether a second man should ring the bell or work
-- the headlight -- which a real fireman does -- is an open design question, not
-- something to decide while fixing a legibility bug.
--------------------------------------------------------------------------
function MPRules.mayWorkControls(seat)
    if seat == nil then return true end
    if type(seat) ~= "number" then return true end   -- unknown shape: behave as solo
    return seat <= 0
end

MPRules.ADMIN_LEVEL = "admin"

function MPRules.isAdmin(env)
    env = env or {}
    if env.flag == true then return true, "engine-flag" end
    local want = MPRules.ADMIN_LEVEL
    for _, key in ipairs({ "level", "level2" }) do
        local v = env[key]
        if type(v) == "string" and v:lower() == want then return true, key end
    end
    return false, "not-admin"
end

--------------------------------------------------------------------------
-- MAY THIS PLAYER PUT A DERAILED LOCOMOTIVE BACK ON THE RAILS **BY COMMAND**?
--
-- READ THAT QUESTION CAREFULLY, because it is not "may he recover her". Since Task 2.M
-- slice 2 (2026-09-04) a player recovers her by WORKING FOR IT -- five phases, twenty-three
-- passes, a jack, two frogs and six spikes, on a server exactly as in singleplayer. This
-- function is about the one-click MENU COMMAND that lifts her for nothing, and that is a
-- recovery tool for whoever administers the world.
--
-- WHY IT CLOSED, AND THE CLOSING WAS PROMISED IN WRITING BEFORE IT WAS EARNED.
-- It was opened to every player on 2026-08-31 as a STOPGAP, announced as one: derailment
-- was terminal, the only way back on a server was somebody holding the `admin` role being
-- awake, and on a public server that reads as "the train is gone until the owner happens
-- to be online". The comment that shipped with it said, in as many words, that ON THE DAY
-- THE REAL MECHANIC LANDS THIS RIGHT GOES BACK TO ADMINS -- because at that point a player
-- has a way to earn it. That day is 2026-09-04.
--
-- AND IT IS A TEST THAT REMEMBERED, NOT A COMMENT. run_tests.lua carried an ALARM CLOCK
-- that fired the moment the server began running re-railing through the procedure
-- (`RR.Rerail.` appearing in RR_ServerTrain) and the client half stopped standing down.
-- Both belts went red in the same commit, which is exactly what they were aimed at; the
-- block is deleted with this edit, having done its whole job. "We will take this out when
-- X arrives" had failed here twice before it (`TEMP_O_TELEPORT`, promised four times;
-- `CUTOFF`, whose own comment named the condition for its deletion while that condition
-- came true TWICE with nobody coming back). A comment is not a reminder; a failing test is.
--
-- THE ANSWER IS STILL DIFFERENT IN THE TWO MODES, AND THIS COMMENT IS STILL THE ONE PLACE
-- THAT ARGUES IT. This project has twice paid for a divergence nobody wrote down --
-- RR_Crush against RR_ServerCollision (the downed-body tiers landed in one and not the
-- other) and `tractionMult` in defect (W) (the client capped a worn locomotive's speed and
-- the server did not, for a whole fork's worth of releases). Both were ACCIDENTS that read
-- as decisions afterwards. This one is a decision, so it is written down before anybody
-- has to guess: do NOT "fix" the mismatch by making the two modes agree.
--
--     singleplayer / co-op host  ->  the game's own `-debug`   (UNCHANGED since 2026-08-02)
--     connected client / server  ->  an ADMIN                  (2026-08-31 to 2026-09-04:
--                                                               every player -- the stopgap)
--
-- Solo has no admin role and needs none: the man who wrecked her IS the administrator of
-- that world, and he can launch with `-debug` any time he decides the wreck was not what he
-- wanted. There the entry is a DEV BACK DOOR and the `-debug` gate is what keeps a
-- derailment weighing something -- a free undo on the right-click menu empties the one
-- mechanic that makes a driver watch his speed at a broken end. That argument is now true
-- of a server as well, which is the whole reason this closed.
--
-- DELIBERATELY NOT CHANGED WITH IT: the admin chat verbs (/rrdump, /rrchain, /rrdebug,
-- /rrcruise and the `/rrrerail` that lifts a wreck the admin cannot walk to). They were
-- never widened and they are not narrowed; the server keeps asking `isAdminPlayer` for all
-- of them. This function still governs exactly ONE gate -- the context-menu command -- and
-- it is a SEPARATE predicate from `isAdmin` precisely so that widening or narrowing one of
-- them cannot move the other. A mutation that merges the two fails the suite in both files.
--
-- env.mp     true when the netcode is live: a connected client, or the server answering
--            one. Solo and the co-op host read false (RR.MPClient is nil there).
-- env.admin  is this player an admin? Asked of MPRules.isAdmin by both call sites, so the
--            two ends cannot be reading different definitions of the word.
-- env.debug  the game's own `-debug` (isDebugEnabled()) -- the solo gate, and only that.
--
-- FAILS CLOSED IN BOTH MODES NOW, which it could not do while multiplayer was open to
-- everybody: anything but a literal `true` is a no.
--------------------------------------------------------------------------
function MPRules.mayRerail(env)
    env = env or {}
    if env.mp == true then
        if env.admin == true then return true, "mp-admin" end
        return false, "mp-notadmin"
    end
    if env.debug == true then return true, "solo-debug" end
    return false, "solo-nodebug"
end

--------------------------------------------------------------------------
-- THE INVISIBLE WALLS ALONG A ROUTE SHE DROVE AN HOUR AGO (owner and every player,
-- second MP evening 2026-08-23; the evening's most-met defect).
--
-- A locomotive's collider chain is sixteen `rr_collider` animals, and on a dedicated
-- server they belong to the SERVER (RR_ServerCollision.buildChain). A client receives
-- them as replicated animals -- and `rr_collider` is `static = true`, i.e. NEVER
-- RENDERED, so what a client holds is a row of solid, invisible bodies.
--
-- Our own snapshots stop past FAR_RANGE (100 tiles, MP_WIRE_PROTOCOL §5) and the
-- engine stops updating those animals too; nothing takes them away. So they freeze
-- exactly where the chain last was and stand there for the session, strung out along
-- the rails she has just driven -- which is the report word for word. Measured on the
-- admin's client: all sixteen segments 141-160 tiles behind her, with counts that
-- otherwise read healthy (1 body, 2 truck, 16 collider) and rebinds = 0. The
-- instrument had been printing it for two sessions -- "16 of them stand more than 40
-- tiles from the nearest locomotive" -- and nothing acted on the number.
--
-- WHY DELETING IS SAFE, and it is the whole argument: on a connected client these are
-- REPLICAS. AnimalUpdatePacket CREATES an animal that is not there (:158-185), so a
-- copy removed in error costs one packet, while a copy kept in error is a wall a
-- player walks into. The asymmetry is what licenses a sweep at all -- it does not
-- exist in the server process, where these objects are the originals, and the adapter
-- must refuse to run there.
--
-- TWO GUARDS, both of them "absence of evidence is not evidence of absence":
--   * no locomotive known at all -> sweep NOTHING. An empty record list normally means
--     the first snapshot has not arrived, not that the railway is empty; sweeping in
--     that window would delete a live chain the instant before it was explained.
--   * limit <= 0 -> the knob is off.
--
-- `limit` is deliberately the SAME number the ghost report calls suspicious
-- (Client.GHOST_CHAIN_TILES), so what an instrument flags and what a sweep removes
-- cannot drift apart into two thresholds nobody compares.
--------------------------------------------------------------------------
function MPRules.strayVerdict(x, y, locos, limit)
    local lx, ly = tonumber(x), tonumber(y)
    local lim = tonumber(limit) or 0
    if not (lx and ly) or lim <= 0 then return false end
    if type(locos) ~= "table" or #locos == 0 then return false end
    local r2 = lim * lim
    for i = 1, #locos do
        local L = locos[i]
        local px, py = L and tonumber(L.x), L and tonumber(L.y)
        if px and py then
            local dx, dy = lx - px, ly - py
            if dx * dx + dy * dy <= r2 then return false end
        end
    end
    return true
end

RR = RR or {}
RR.MPRules = MPRules

return MPRules
