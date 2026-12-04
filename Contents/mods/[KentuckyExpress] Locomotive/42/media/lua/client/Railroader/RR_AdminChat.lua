--***********************************************************************
-- Railroader / RR_AdminChat  --  /rrhelp  /rrrerail  /rrdump  /rrreport
--
-- WHY THIS FILE EXISTS: the multiplayer beta of 2026-08-17 ended on a derailed
-- locomotive that nobody could lift, and the recovery tools that were supposed to answer
-- that were all on the wrong side of a wall.
--   * the admin right-click entry was gated shut twice (RR_RerailMenu, defect (A));
--   * RR.ServerTrain.debugRerail() / debugDump() exist and are correct, and a DEDICATED
--     SERVER'S CONSOLE DOES NOT ACCEPT LUA, so nothing could call them all evening;
--   * the client console (RR.*) needs `-debug`, which the volunteers did not have.
-- So the server half ran blind for two hours, and the one thing everybody in the room had
-- was a chat box.
--
-- THERE IS NO SERVER-SIDE LUA HOOK FOR A SLASH COMMAND, AND THAT IS VERIFIED, NOT ASSUMED.
-- GameServer triggers exactly one Lua event a mod can answer -- OnClientCommand
-- (GameServer.java:2413) -- and a typed "/..." never reaches Lua at all: ISChat's
-- onCommandEntered hands it to SendCommandToServer, and from there it is the Java command
-- framework (zombie.commands.*, @CommandName), which cannot be extended from Lua. Searched
-- for a chat/command trigger across GameServer and zombie/chat: OnAddMessage, OnChatWindowInit,
-- OnSetDefaultTab, OnTabAdded/Removed -- all client-side UI, none of them an input hook.
--
-- SO THE COMMAND IS TYPED ON THE CLIENT AND ARRIVES AS A CLIENT COMMAND. That is not a
-- workaround, it is the better shape: the admin needs no console and no launch option, and
-- the server re-validates the access level itself (RR_ServerTrain, `name == "admin"`).
--
-- WHAT IS AND IS NOT GATED HERE, and the reason is defect (I) of the same evening.
-- Nothing is pre-gated on this side. A player who is not an admin types /rrrerail, the
-- command goes to the server, and the server answers with a REFUSAL he can read. The one
-- thing the evening proved expensive was a control that does nothing and says nothing:
-- fifteen minutes were spent on a passenger pressing W into silence. A command that
-- silently declined to send itself would be the same defect in a new place. Likewise this
-- file is NOT gated on RR_MP -- like RR_Report and RR_JournalJoypadFix, a diagnostic has no
-- authority to abuse, and a confused client is exactly where one is needed.
--
-- HOW IT ANSWERS: the vanilla halo channel (HaloTextHelper, what every other refusal and
-- confirmation in this mod uses) plus print() into console.txt. Deliberately NOT a chat
-- line: ISChat.addLineInChat wants a real Java ChatMessage (getTextWithPrefix / getAuthor),
-- and fabricating one to say "ok" is a lot of vanilla UI internals to put behind a
-- diagnostic. /rrhelp says where the answers land so nobody waits for a chat reply.
--
-- THE ONE PIECE OF ORDERING THAT MATTERS: ISChat:createChildren COPIES the function into
-- the instance (`self.textEntry.onCommandEntered = ISChat.onCommandEntered`,
-- ISChat.lua:170), so an override installed after the chat window has been built would
-- never be called. We install at FILE LOAD, i.e. at boot, long before joining a server
-- creates that instance -- which is also why this must not be deferred to OnGameStart.
--***********************************************************************

print("[Railroader] RR_AdminChat.lua: loading...")

-- Chat is a multiplayer window; in a solo session there is nothing to type into and
-- nothing to ask. Same discriminator RR_MPClient opens with.
if not isClient() then
    print("[Railroader] RR_AdminChat.lua: solo session -- no chat, no commands registered.")
    return
end

RR = RR or {}

local AdminChat = {}

AdminChat.PREFIX = "/rr"          -- what we claim; anything else falls through untouched
AdminChat.replies = 0             -- server answers received (report()/tests)

--------------------------------------------------------------------------
-- say(text, kind): the answer channel. Halo over the player + console.txt, always both:
-- the halo is what the person typing sees, the log line is what he can send us afterwards.
--------------------------------------------------------------------------
local function say(text, kind)
    print("[Railroader] /rr: " .. tostring(text))
    local p = getPlayer()
    if not (p and HaloTextHelper) then return end
    pcall(function()
        if kind == "bad" then HaloTextHelper.addBadText(p, text)
        elseif kind == "good" then HaloTextHelper.addGoodText(p, text)
        else HaloTextHelper.addText(p, text) end
    end)
end
AdminChat.say = say

--------------------------------------------------------------------------
-- split(command) -> verb, rest: "/rrrerail 1057" -> "rrrerail", "1057".
-- Pure string work, kept separate so the dispatcher below reads as a table of commands.
--------------------------------------------------------------------------
local function split(command)
    local s = tostring(command or ""):gsub("^%s+", ""):gsub("%s+$", "")
    local verb, rest = s:match("^/(%S+)%s*(.*)$")
    return (verb or ""):lower(), rest or ""
end

--------------------------------------------------------------------------
-- derailedNear(): the derailed locomotive nearest the player, out of the client's own
-- records -- so /rrrerail with no argument means "this wreck" and needs no id typed off
-- a report line. Falls back to nil, and then the server does every derailed loco it has:
-- the case this whole file exists for is a wreck the admin may not be able to reach.
--------------------------------------------------------------------------
local function derailedNear()
    local TE = RR.TrainEntity
    local p = getPlayer()
    if not (TE and TE.active and p) then return nil end
    local best, bestD
    for _, e in ipairs(TE.active) do
        if e.derailed then
            local pose = e.derailPose or e.lastPose
            local d = 1e9
            if pose then
                local dx, dy = (pose.x or 0) - p:getX(), (pose.y or 0) - p:getY()
                d = dx * dx + dy * dy
            end
            if (not bestD) or d < bestD then best, bestD = e, d end
        end
    end
    return best
end

--------------------------------------------------------------------------
-- ask(op, args): send an admin request. The server admin-gates and answers.
--------------------------------------------------------------------------
local function ask(op, extra)
    local p = getPlayer()
    if not p then return false end
    local args = { op = op }
    for k, v in pairs(extra or {}) do args[k] = v end
    sendClientCommand(p, "RailroaderMP", "admin", args)
    return true
end

--------------------------------------------------------------------------
-- THE COMMANDS.
--------------------------------------------------------------------------
local HELP = {
    "/rrhelp    -- this list",
    "/rrdebug on|off -- verbose netcode trace into console.txt (anyone; off by default)",
    "/rrrerail [id] -- put a derailed locomotive back on the rails (admin; no id = the",
    "               nearest wreck, or every derailed one if none is in sight)",
    "/rrdump    -- the SERVER's view of every locomotive, beside this client's own (admin)",
    "/rrcruise [tiles] [notch] [id] -- DEBUG: step out of the cab ON THE MOVE and let",
    "               her run that far by herself, then stop (admin; default 200 tiles,",
    "               notch 4). She also stops if her chunk unloads, if somebody takes",
    "               the controls, or if she derails. /rrcruise off stops her now.",
    "               Negative tiles = in reverse: /rrcruise -800 8.",
    "/rrspawn [fresh] [force] -- put a locomotive on the rails where you stand (admin;",
    "               for a world whose locomotive was deleted. `fresh` gives her a full",
    "               tank and a live battery instead of a world find's roll; `force` is",
    "               needed while the server still lists one -- read its answer first)",
    "/rrcar add [n] [kind] [livery] | del | max <tiles> | cond <0..1> -- DEV (step 4a): n cars behind the",
    "               standing locomotive you are at; del takes the last one off the world; max",
    "               sets how far from her centre a train may reach, this session (admin; 85);",
    "               cond sets the LAST car's condition (0 = dead, it holds the train)",
    "/rrcar cut [joint] | cutdel [id] -- DEV (step 4d): uncouple the train you are at (default:",
    "               the last car) with no reach or switch rule -- the game action is Uncouple at",
    "               the joint; cutdel takes a standing cut (the nearest, or by id) out of the world",
    "/rrcar ahead [n] [kind] [livery] -- DEV: n cars (1-6) stood as a cut 6 tiles ahead of her",
    "               nose, to couple her nose onto (the 4e run, E2)",
    "               kind: bx40 (the 40-ft boxcar, default) | caboose (cb);",
    "               livery (boxcar): red | brown | blue",

    "               | green (+ _kl = lettered K&L) | graffiti -- e.g. /rrcar add 2 bx40 brown_kl",
    "/rrsight own|vanilla [sight glass room roof] -- DEV (Task 3.G): lay the sight walls on our own",
    "               textureless tiles or on vanilla's, for every row or the ones named (admin; this session);",
    "               no rows also switches the car floor markers, the row `floor` switches them alone",
    "/rrreport  -- write every local instrument into console.txt (anyone)",
    "Answers appear as a halo over your survivor and in console.txt, not in chat.",
}

local handlers = {}

handlers.rrhelp = function()
    for _, line in ipairs(HELP) do print("[Railroader] " .. line) end
    say("Railroader commands written to console.txt (" .. tostring(#HELP - 1) .. " lines)")
end

handlers.rrrerail = function(rest)
    local id = tonumber(rest)
    if id then
        say("asking the server to re-rail locomotive " .. tostring(id) .. "...")
        return ask("rerail", { id = id })
    end
    local e = derailedNear()
    if e then
        say("asking the server to re-rail locomotive " .. tostring(e.id) .. "...")
        return ask("rerail", { id = e.id })
    end
    -- No derailed loco in THIS client's records. That is not evidence there is none --
    -- an unloaded chunk looks exactly the same -- so ask about all of them rather than
    -- refusing locally, which is the whole failure mode this file was written against.
    say("no wreck in sight here -- asking the server to re-rail every derailed locomotive...")
    return ask("rerail", {})
end

handlers.rrdump = function()
    -- Print the CLIENT's view first, and label it: the beta's most informative number was
    -- a 5,556-tile disagreement between the two sides' idea of the same locomotive's
    -- mileage, and it took reading 468 log lines to find. Side by side it is one glance.
    print("[Railroader] ---- /rrdump : THIS CLIENT ----")
    local TE = RR.TrainEntity
    if TE and TE.active and #TE.active > 0 then
        for _, e in ipairs(TE.active) do
            local pose = e.derailPose or e.lastPose or {}
            print(string.format("  loco %s  derailed=%s  route=%s  d=%.2f  v=%.2f  "
                .. "pose=(%.1f,%.1f)  seat=%s  passenger=%s",
                tostring(e.id), tostring(e.derailed and true or false), tostring(e.routeId),
                e.distance or 0, (e.drive and e.drive.v) or 0,
                pose.x or 0, pose.y or 0, tostring(e.seat), tostring(e.passenger)))
        end
    else
        print("  no locomotive records on this client")
    end
    say("client view in console.txt; asking the server for its own...")
    return ask("dump")
end

-- THE VERBOSE TRACE, REACHABLE WITHOUT A CONSOLE (2026-08-17). RR.dbgLog gates the
-- netcode's own running commentary -- record creation, seat changes, the client->server
-- `dbgState` heartbeat the runbook describes as "goes by itself". It does not go by
-- itself: it defaults to false, and `[Railroader-dbg]` appears ZERO times in all four
-- logs of the 2026-08-17 evening. The one trace that would have counted how often each
-- client re-created its locomotive record was off the whole time.
--
-- It could not simply be defaulted on -- it was turned off in v1.0.18 for being noise --
-- and the volunteers cannot type `RR.dbgLog = true` because that needs `-debug`, which
-- they must NOT have (it turns on isKnowAllRecipes and makes the permit gate read as
-- granted). A chat verb is the one channel they do have.
handlers.rrdebug = function(rest)
    local want = tostring(rest or ""):lower():gsub("%s", "")
    if want ~= "on" and want ~= "off" then
        say("usage: /rrdebug on   |   /rrdebug off", "bad")
        return
    end
    RR.dbgLog = (want == "on")
    print("[Railroader] verbose netcode trace " .. (RR.dbgLog and "ON" or "OFF")
          .. " -- lines are tagged [Railroader-dbg] in console.txt")
    -- ...AND THE SERVER'S HALF, which this verb did not have until 2026-08-26 (defect
    -- (AG)). The line above is local: it lights the trace in THIS client's console.txt
    -- and nowhere else. Thirteen dbg() lines live in RR_ServerTrain, five of them are
    -- the ones defect (X) needs, and none of them could be switched on during an evening
    -- -- the second beta ran 31 driver seatings and the server printed zero of them.
    --
    -- The neighbouring /rrchain had this right from the start and says why in its own
    -- comment: the server owns the thing, and a dedicated server takes no Lua console.
    -- Exactly the same is true of RR.dbgLog, and this verb's own rationale -- volunteers
    -- cannot type Lua because they must not run -debug -- argues for the server half
    -- more strongly than for the client one. The server answers with what it set, so a
    -- silent reply means an older build rather than a trace that quietly did not arm.
    sendClientCommand(getPlayer(), "RailroaderMP", "admin", { op = "debug", what = want })
    say("netcode trace " .. want .. " (console.txt; asking the server for its own)",
        RR.dbgLog and "good" or nil)
end

-- /rrchain on|off -- the collider chain, from the game.
--
-- It exists because the judder beside a wreck is the ENGINE pushing the player off our
-- segments (they are IsoAnimals; `separate()` is not ours to disable), so no client knob
-- could ever test it. This one can: walk past her with the chain up, then with it down.
-- The server owns the chain in multiplayer, which is why this is a chat command and not
-- a console line -- a dedicated server takes no Lua.
handlers.rrchain = function(rest)
    local want = tostring(rest or ""):lower():gsub("%s", "")
    if want ~= "on" and want ~= "off" then
        say("usage: /rrchain on   |   /rrchain off", "bad")
        return
    end
    sendClientCommand(getPlayer(), "RailroaderMP", "admin", { op = "chain", what = want })
    say("asked the server to take the collider chain " .. want, nil)
end

-- /rrsight own|vanilla [rows] -- the sight walls' sprite knob (Task 3.G), from the game. The server lays
-- the walls in multiplayer and a dedicated server takes no Lua; in singleplayer it is the console line
-- RR.SightWall.setSprites("own"). Rows: sight glass room roof, or the kinds W N gW gN cW cN R.
handlers.rrsight = function(rest)
    local words = {}
    for w in tostring(rest or ""):gmatch("%S+") do words[#words + 1] = w end
    local want = (words[1] or ""):lower()
    if want ~= "own" and want ~= "vanilla" then
        say("usage: /rrsight own|vanilla [sight glass room roof | floor]", "bad")
        return
    end
    local kinds = #words > 1 and table.concat(words, " ", 2) or nil
    sendClientCommand(getPlayer(), "RailroaderMP", "admin", { op = "sight", what = want, kinds = kinds })
    say("asked the server to lay the sight walls on " .. want .. " sprites" .. (kinds and (" (" .. kinds .. ")") or ""), nil)
end

-- /rrcruise [tiles] [notch] [id]  |  /rrcruise off [id] -- the DEBUG RUNAWAY (2026-08-22).
--
-- Singleplayer has had this since the first week: `G`, drive with nobody in the cab.
-- Multiplayer could not, and not by oversight -- the server refuses to release a driver
-- above STOPPED_SPEED and emergency-brakes an empty cab a tick later, both of which are
-- correct rules for a live server. This is the one admin verb that suspends them, and it
-- exists for a reading that cannot be taken any other way: the ghost carbodies of defect
-- (D) stand along the route ALREADY DRIVEN, so somebody has to be out there on foot while
-- she is still going, and then take /rrreport and /rrdump on the spot.
--
-- IT IS A RUN OF A GIVEN LENGTH, not an open throttle (owner, 2026-08-22: "let it drop me
-- off and drive 200 tiles, then stop -- that is enough"). The number is the whole command:
-- a diagnostic that leaves a locomotive running until somebody remembers to switch it off
-- is a worse thing to hand an admin than one that does not exist, and 200 tiles is far
-- enough to walk after and short enough to lose nothing if she is forgotten. An explicit
-- `0` is the open-ended form, which somebody has to type on purpose.
--
-- One verb does both halves -- arm the run and put the typist out of the seat -- because
-- an admin who then has to find a second way out of a moving cab is back where he
-- started. Nothing here is gated locally, like every other verb in this file: the server
-- re-checks the access level and answers with a refusal he can read.
handlers.rrcruise = function(rest)
    local a, b, c = tostring(rest or ""):lower():match("^(%S*)%s*(%S*)%s*(%S*)$")
    a = a or ""
    if a == "off" then
        say("asking the server to stop the debug cruise...")
        return ask("cruise", { what = "off", id = tonumber(b) })
    end
    if a ~= "" and tonumber(a) == nil then
        say("usage: /rrcruise [tiles] [notch] [id]   |   /rrcruise off [id]", "bad")
        return
    end
    -- a negative number of tiles is a run in REVERSE (the server reads the sign, 2026-10-23)
    say("asking the server for a debug run" .. ((a ~= "") and (" of " .. a .. " tiles") or "")
        .. ((tonumber(a) or 0) < 0 and " in reverse" or "") .. "...")
    return ask("cruise", { what = "on", run = tonumber(a),
                           notch = tonumber(b), id = tonumber(c) })
end

-- /rrspawn [fresh] [force] -- PUT A LOCOMOTIVE BACK IN THE WORLD (server admin
-- `localhost_ru`, 2026-09-10: he deleted his and nothing could give one back).
--
-- The dead end is real and is in the server's own rules: a locomotive is created in one
-- place, the `ready` handler, and only while the world has never had one. That flag is
-- written at her birth and cleared by nothing, so after a deletion every join prints
-- "saved locomotive exists but its chunk is not loaded yet" for the life of the save.
-- A restart cannot help -- the flag is in the save -- and re-rolling the world is not an
-- answer on a server that has been lived in for months.
--
-- NOTHING IS DECIDED HERE. This client cannot know how many locomotives the world has
-- (past FAR_RANGE it is told about none of them), so it does not pre-check, does not
-- count and does not refuse -- it asks, and the server answers with a line the admin
-- reads. That is this file's standing rule and the reason it exists: the beta evening
-- that produced it was lost to a client refusing on facts only the server had.
handlers.rrspawn = function(rest)
    local what = tostring(rest or ""):lower()
    for word in string.gmatch(what, "%S+") do
        if word ~= "fresh" and word ~= "force" then
            say("usage: /rrspawn [fresh] [force]", "bad")
            return
        end
    end
    say("asking the server to put a locomotive on the rails here...")
    return ask("spawn", { what = what })
end

-- /rrcar add [n] | del | max <n> | cond <0..1> -- CARS ON A SERVER (step 4a, 2026-09-21; cond
-- 4c). The server decides everything -- which train, whether she is standing, the limit -- and
-- says so; this only parses.
-- 5-0 (2026-09-27): add and ahead take a KIND and a LIVERY after the count, in that order --
-- `/rrcar add 2 bx40 blue`, `/rrcar ahead bx40` (the count may be left out). The words are sent as
-- they are; the server knows which kinds exist and refuses the rest out loud.
handlers.rrcar = function(rest)
    local words = {}
    for w in tostring(rest or ""):lower():gmatch("%S+") do words[#words + 1] = w end
    local verb, n = words[1] or "", words[2] or ""
    local usage = "usage: /rrcar add [n] [kind] [livery] | del | max <tiles> | cond <0..1> | cut [joint]"
                  .. " | cutdel [id] | ahead [n] [kind] [livery]"
    if verb == "add" or verb == "del" or verb == "max" or verb == "cond" or verb == "cut" or verb == "cutdel"
       or verb == "ahead" then
        local kind, skin
        if verb == "add" or verb == "ahead" then
            local k = 2
            if tonumber(words[2]) then k = 3 end
            kind, skin = words[k], words[k + 1]
        elseif n ~= "" and not tonumber(n) then
            say(usage, "bad")
            return
        end
        if verb == "cond" and n == "" then
            say(usage, "bad")
            return
        end
        say("asking the server: /rrcar " .. table.concat(words, " ") .. "...")
        return ask("car", { what = verb, n = tonumber(n), kind = kind, skin = skin })
    end
    say(usage, "bad")
end

handlers.rrreport = function()
    if RR.Report and RR.Report.all then
        RR.Report.all()
        say("full report written to console.txt -- send that file with your bug report", "good")
    else
        say("RR.Report is not loaded on this client", "bad")
    end
end

--------------------------------------------------------------------------
-- handle(command) -> true if it was OURS (pure dispatch over the table above, so the
-- override below stays three lines and the unit tests can drive this directly).
--------------------------------------------------------------------------
function AdminChat.handle(command)
    local verb, rest = split(command)
    local fn = handlers[verb]
    if not fn then return false end
    local ok, err = pcall(fn, rest)
    if not ok then say("command failed: " .. tostring(err), "bad") end
    return true
end

AdminChat.verbs = handlers

--------------------------------------------------------------------------
-- The override. One vanilla method, wrapped rather than replaced: anything that is not
-- ours runs the original with the original arguments, so every chat stream, every vanilla
-- slash command and the slow-mode / empty-line role checks are untouched.
--------------------------------------------------------------------------
local function install()
    if not (ISChat and ISChat.onCommandEntered) then
        print("[Railroader] RR_AdminChat.lua: ISChat.onCommandEntered not found -- no chat"
              .. " commands this session (nothing else is affected).")
        return false
    end
    local original = ISChat.onCommandEntered
    ISChat.onCommandEntered = function(...)
        local text
        pcall(function() text = ISChat.instance.textEntry:getText() end)
        if type(text) == "string" and text:lower():sub(1, #AdminChat.PREFIX) == AdminChat.PREFIX then
            -- Ours: close the entry exactly as vanilla does before it dispatches
            -- (unfocus clears the box, ISChat.lua:624-632) and keep the up-arrow history.
            local handled = false
            pcall(function() handled = AdminChat.handle(text) end)
            if handled then
                pcall(function() ISChat.instance:unfocus() end)
                pcall(function() ISChat.instance:logChatCommand(text) end)
                -- KEY HANDLING IS TURNED OFF HERE, AND SOMETHING HAS TO TURN IT BACK ON.
                -- This pair is vanilla's, and copying only the first half killed the
                -- keyboard for the rest of the session (owner, in game 2026-08-21: *"no
                -- reaction to the keys at all, even Esc"*; the log says it outright --
                -- every line reads `KEY RELEASED n doLuaKeyPressed=false`, and code 1 is
                -- Escape).
                --
                -- ISChat.lua:545-546 does BOTH:
                --     doKeyPress(false);
                --     chat.timerTextEntry = 20;
                -- and ISChat.ontick counts that timer down, calling doKeyPress(true) when
                -- it reaches 0 (:1110-1116). RJ's own comment says what the suppression is
                -- for: the Enter that submitted the command must not leak into the game as
                -- a KeyPressed. It is a 20-tick mute, not a switch -- and without the
                -- timer there is nothing anywhere that ever sets it back.
                pcall(function() doKeyPress(false) end)
                pcall(function() ISChat.instance.timerTextEntry = 20 end)
                return
            end
        end
        return original(...)
    end
    return true
end

AdminChat.installed = install()

RR.AdminChat = AdminChat

--------------------------------------------------------------------------
-- report(): registered in RR_Report like every other instrument.
--------------------------------------------------------------------------
function AdminChat.report()
    local names = {}
    for verb in pairs(handlers) do names[#names + 1] = "/" .. verb end
    table.sort(names)
    print(string.format("[Railroader] admin chat: installed=%s  commands=%s  server replies=%d",
        tostring(AdminChat.installed), table.concat(names, " "), AdminChat.replies))
end

--------------------------------------------------------------------------
-- The server's answers. Its own event handler rather than a branch inside RR_MPClient's
-- dispatcher: this file owns the round trip end to end, and MPClient's `receive` already
-- ignores commands it does not know.
--------------------------------------------------------------------------
Events.OnServerCommand.Add(function(module, command, args)
    if module ~= "RailroaderMP" then return end
    if command == "adminDump" then
        AdminChat.replies = AdminChat.replies + 1
        print("[Railroader] ---- /rrdump : THE SERVER ----")
        for _, line in ipairs((args or {}).lines or {}) do print("  " .. line) end
        say("server view written to console.txt", "good")
    elseif command == "adminSaid" then
        AdminChat.replies = AdminChat.replies + 1
        say((args and args.text) or "(no answer)", "good")
    end
end)

-- The banner names what this file ACTUALLY registered, built from the table rather than
-- typed out beside it (2026-08-22): the hand-kept list had already gone stale by one verb
-- the day /rrcruise was added, and the load banner is hard rule 2's only symptom of a
-- file that did not run -- a list in it that disagrees with the file is worse than none.
local function verbList()
    local names = {}
    for verb in pairs(handlers) do names[#names + 1] = "/" .. verb end
    table.sort(names)
    return table.concat(names, " ")
end
print("[Railroader] RR_AdminChat.lua: loaded OK -- " .. verbList()
      .. (AdminChat.installed and "" or " (NOT installed: ISChat missing)"))
return AdminChat
