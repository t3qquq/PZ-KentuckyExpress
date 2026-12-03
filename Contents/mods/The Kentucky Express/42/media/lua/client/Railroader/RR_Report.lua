--***********************************************************************
-- Railroader / RR_Report  --  RR.Report.all(): every instrument at once
--
-- WHAT THIS IS. One console command that runs every `RR.*.report()` in the mod and
-- prints them as a single block a tester can select and paste. Nothing new is measured
-- here -- this file owns no state and reads no engine value of its own. It exists
-- because of who runs it.
--
-- WHY IT EXISTS AT ALL. Every hard bug in this project was solved by an INSTRUMENT, and
-- every one of those instruments was built the day AFTER a report cost a day:
--   * `Engine.startFactors` / `startBudget` -- ten failed starts read as "the sequence
--     resets after stage 1", and telling a defect from a cruel streak meant reading
--     `apop_45_38.bin` out of the save by hand;
--   * `CabClimate.report`'s "tiles adrift" -- the cab froze at speed while every number
--     the old report printed was correct, because a heat source is a position AND a
--     temperature and only one of them was on screen;
--   * `TrainEntity.visReport`'s screen-window margin -- "the locomotive disappears but
--     the bogies stay" cost a day in the decompile and is now one line;
--   * `ParkedWall.report`'s reach in the body frame -- "the car noses in" and "the
--     blocker is 0.6 tiles short" look identical from outside the game, and only the
--     second one says how much to add.
-- Every one of those is useless to the person who most needs it. A player does not know
-- that a windchill complaint is a `CabClimate` question, and asking him to guess is
-- asking him to diagnose. So he runs ONE command and pastes what falls out, and the
-- guessing happens on this side, where the map is.
--
-- WHAT IT PRINTS FIRST, AND WHY THAT PART IS NOT DECORATION.
--   * the mod version and the folder it loaded from -- `getModInfoByID(id)`
--     (LuaManager:5278 -> ChooseGameInfo.getModDetails) and `getModVersion()`. The scan
--     order is Workshop -> Steam -> \mods\, first wins, so a tester who forgot to
--     unsubscribe tests the shipped build while believing he tests the candidate. This
--     is the line that catches it.
--   * every enabled mod -- `ActiveMods.getById("currentGame"):getMods()`, the call
--     vanilla's own MainScreen.lua:1007 makes. A report that says "Railroader was my
--     only mod" turned one bug into an afternoon instead of a week (RedFox, the hand
--     slots); asking for it in prose gets a screenshot of a scrolled list at best.
--   * the MP guard's decision -- on a connected client the mod stands down, so "nothing
--     spawns" is the feature working and must not be chased as a defect.
--
-- HOW IT SURVIVES ITS OWN SECTIONS. Sections are resolved BY NAME AT CALL TIME, never
-- captured at load: files load alphabetically, so `RR_Ride` and `RR_Trucks` do not exist
-- yet while this one is loading. Each section runs inside its own `pcall` -- a report
-- that throws is printed as a failure and the run continues, because the whole point is
-- that a tester gets ONE block whatever state the game is in. A section that throws is
-- itself a finding, and the footer counts them so it cannot be missed in a wall of text.
--
-- NOT GATED ON `RR_MP`, deliberately -- the same call as `RR_JournalJoypadFix`. A
-- diagnostic has no world authority to abuse, and a connected client is precisely where
-- someone needs to be told WHY nothing spawned. Standing the reporter down beside the mod
-- would make the stand-down itself unreportable.
--
-- REGISTRY. Adding a `report()` to a module and forgetting to list it here means a
-- tester never runs it -- an instrument nobody knows to ask for is the same as no
-- instrument, which is the exact failure this file exists to end. The suite therefore
-- greps the shipped tree for report functions and fails if one is missing from SECTIONS.
--
--     RR.Report.all()     -- everything, with BEGIN/END markers to select between
--     RR.Report.list()    -- which sections exist and which are loaded right now
--***********************************************************************

RR = RR or {}

local Report = {}

Report.MOD_ID = "KentuckyExpress"

--------------------------------------------------------------------------
-- The registry. `mod` is the name under RR, `fn` the function on it. Order is the
-- order a reader wants them in: what am I running, who am I, can she start, is she
-- drawn, then the per-system detail.
--------------------------------------------------------------------------
Report.SECTIONS = {
    { mod = "MP",          fn = "report",      title = "multiplayer guard" },
    -- 2026-10-29: which renderer draws this screen (the game's, or a 3D mod such as Project
    -- Viewpoint) and the capability table the cut-away, the inside view and the overlays obey
    { mod = "View",        fn = "report",      title = "renderer: isometric or a 3D mod (RR_View capabilities)" },
    { mod = "ClickMenu",   fn = "report",      title = "right-click menus under a 3D renderer (by the player, one fallback)" },
    { mod = "MPClient",    fn = "report",      title = "netcode (zombie wall, prediction)" },
    { mod = "MPClient",    fn = "ghostReport", title = "ghost bodies (rr_ animal census)" },
    { mod = "MPClient",    fn = "facingReport", title = "which way she points (rails/wire/vector/model)" },
    { mod = "MPClient",    fn = "riderReport", title = "seated bodies (the remote rider pin)" },
    -- run 4 #12: which of OUR client handlers the frames went to (RR_Prof hooks Events.*.Add); prints and zeroes
    { mod = "Prof",        fn = "report",      title = "client frame time by handler (RR_Prof)" },
    -- 2026-10-27 (a player's "half my fps away from any train"): which per-zombie / per-square
    -- handlers are subscribed right now, and how many squares went through the one dispatcher
    -- 2026-11-04 (players: "it passively causes lag even when I'm not near the railroader"): is any of
    -- our records near a local player -- the one verdict every per-frame handler opens on
    { mod = "Near",        fn = "report",      title = "is a train near you? (RR_Near: idle = the per-frame handlers stand down)" },
    { mod = "DeadUnits",   fn = "report",      title = "dead units (a car's animal revived; our corpses removed)" },
    { mod = "DeadUnitsClient", fn = "report",  title = "dead units, this client's binding" },
    { mod = "EventGate",   fn = "report",      title = "per-zombie / per-square handlers (RR_EventGate)" },
    { mod = "ZombieSnap",  fn = "report",      title = "the cell's zombies, walked once a tick (RR_ZombieSnap)" },
    -- Placed with the multiplayer block on purpose: what it prints is which MODE we
    -- are in and which of the three pose fields each answer came out of, which is the
    -- same family of question. It is also the first thing to read when a report
    -- arrives from a player running a companion mod that reads us.
    { mod = "APIClient",   fn = "report",      title = "public API (RR.API)" },
    { mod = "TrackReg",    fn = "report",      title = "third-party track (Task 3.E)" },
    -- THE SERVER-SIDE INSTRUMENTS. `media/lua/server/` is loaded in SINGLEPLAYER as well
    -- as on a dedicated server, so in solo these answer for real; on a connected client
    -- they print "not loaded", which is the truth about that process rather than a gap.
    -- They were outside the registry's reach until 2026-09-05, because the suite's scan
    -- walked a hand-kept list of CLIENT files -- the same hand-kept-list failure this
    -- registry exists to prevent, one directory along. The scan covers server/ now.
    { mod = "ServerKit",   fn = "report",      title = "the guaranteed re-railing kits" },
    { mod = "APIServer",   fn = "report",      title = "public API (server side)" },
    { mod = "ServerLocker", fn = "report",     title = "cab containers (server side)" },
    { mod = "ServerTrain", fn = "clockReport", title = "server sim clock" },
    { mod = "Licence",     fn = "report",      title = "licence / permits" },
    { mod = "ReadTime",    fn = "report",      title = "train-handling book read time" },
    { mod = "CraftReach",  fn = "report",      title = "crafting inside a car (container reach)" },
    { mod = "Ride",        fn = "startReport", title = "engine start" },
    { mod = "Ride",        fn = "lookReport",  title = "cab free-look (camera pan)" },
    { mod = "TrainEntity", fn = "visReport",   title = "is she drawn" },
    { mod = "TrainEntity", fn = "hitReport",   title = "can a weapon find her" },
    { mod = "Trucks",      fn = "report",      title = "trucks" },
    { mod = "BodyPieces",  fn = "report",      title = "her body in pieces under a 3D renderer (Task 3.G)" },
    { mod = "Calibrate",   fn = "report",      title = "rail alignment offsets (per direction)" },
    { mod = "Cars",        fn = "report",      title = "cars behind her (Task 3.B-1)" },
    { mod = "CarInteriorClient", fn = "report", title = "standing in a car (climb in, walk, fall)" },
    { mod = "LocoWalkClient", fn = "report", title = "on her walkway (ladders, landings, cab doors)" },
    { mod = "LocoDoorsClient", fn = "report", title = "her cab doors (open, shut, broken, saved)" },
    { mod = "LocoBoarders", fn = "report", title = "zombies on her (ladders, walkways, cab doors, riders)" },
    { mod = "CutawayClient", fn = "report", title = "cut-away (a standing unit opens when it hides you)" },
    { mod = "CarDoorClient", fn = "report",    title = "car doors (open / close)" },
    { mod = "CarDoorOutline", fn = "report",   title = "car doors: the contour on a hidden wall" },
    { mod = "CarBoarders", fn = "report",      title = "zombies that climb into a boxcar" },
    { mod = "EndBoarders", fn = "report",      title = "zombies on a caboose" },
    { mod = "BodyBuffer",  fn = "report",      title = "a car's hidden body buffer" },
    { mod = "CarWallCombat", fn = "report",    title = "car walls stop a blow (melee, shove, stomp)" },
    { mod = "CarGroundMenu", fn = "report",    title = "no ground entries (dig, grass) on the menu from inside a car" },
    { mod = "CarHold",     fn = "report",      title = "boxcar holds (cargo sections)" },
    { mod = "CarFloorClient", fn = "report",   title = "car floors: what a step on the deck sounds like" },
    { mod = "SightWallClient", fn = "report", title = "sight walls: a standing car / an empty parked loco blocks sight" },
    { mod = "SightWallClient", fn = "groundReport", title = "ground probe: black tiles round the player (no floor / hidden / room / level 1)" },
    { mod = "CabooseFixClient", fn = "report", title = "caboose furniture: bunk, chairs, cabinets, fridge" },
    { mod = "CaboosePowerClient", fn = "report", title = "caboose electricity: battery, lamps, fridge" },
    { mod = "CabooseMenu", fn = "report", title = "caboose V radial: bunk, lights, fridge" },
    { mod = "CabooseSpawnClient", fn = "report", title = "caboose spawn: the plan, who appeared, what is filled" },
    { mod = "CabooseProbe", fn = "report", title = "caboose spawn slots: what the meta grid remembers (spike S-CB5)" },
    { mod = "Shelter", fn = "report", title = "caboose shelter on the move: dry + warm (wetness port vs the engine)" },
    { mod = "DeckItemsClient", fn = "report",  title = "things on a car's floor (swept into the hold on moving off)" },
    { mod = "VanillaCarsPlace", fn = "report", title = "vanilla boxcars replaced by ours (Part XI)" },
    { mod = "Cuts",        fn = "report",      title = "standing cuts (Task 3.B-2 part 2, 3a)" },
    { mod = "AnimalSize",  fn = "report",      title = "animal sizes" },
    { mod = "LightsRender",fn = "lightReport", title = "lights" },
    { mod = "Sound",       fn = "report",      title = "sound (emitter census)" },
    { mod = "Sound",       fn = "bridgeReport", title = "bridges (Task 2.P)" },
    { mod = "SoundOptions", fn = "report",     title = "the player's volume sliders (Task 2.O)" },
    { mod = "CabClimate",  fn = "report",      title = "cab climate" },
    { mod = "SeatHold",    fn = "report",      title = "seat hold (riders on the cab floor)" },
    { mod = "CrewInjury",  fn = "report",      title = "crew injury (a hard stop hurts the cab)" },
    { mod = "CabLoad",     fn = "report",      title = "cab load (an overloaded rider: discomfort, no damage)" },
    { mod = "CabLocker",   fn = "report",      title = "cab container" },
    { mod = "LockerAccess",fn = "report",      title = "loot panel access" },
    { mod = "ObstacleSweep", fn = "report",    title = "obstacle sweep (what the scrub costs)" },
    { mod = "ObstacleSweep", fn = "gateReport", title = "gates on the rails (will she go through that one?)" },
    { mod = "Crush",       fn = "report",      title = "crush (every unit, Task 3.B-2)" },
    { mod = "ParkedWall",  fn = "report",      title = "parked collision wall" },
    { mod = "ServiceDepot",fn = "report",      title = "fuelling stations" },
    { mod = "RideJoypad",  fn = "report",      title = "controller" },
    { mod = "BoardMenu",   fn = "report",      title = "boarding" },
    { mod = "RerailMenu",  fn = "report",      title = "re-rail entry" },
    { mod = "AdminChat",   fn = "report",      title = "admin chat commands" },
}

--------------------------------------------------------------------------
-- resolve() -- the section's function, or nil if its file did not load. Every lookup is
-- guarded: a module may be absent (stood down, failed to parse -- hard rule 2's only
-- symptom) and that must read as "not loaded", not as a crash inside the reporter.
--------------------------------------------------------------------------
local function resolve(sec)
    local m = RR[sec.mod]
    if type(m) ~= "table" then return nil end
    local f = m[sec.fn]
    if type(f) ~= "function" then return nil end
    return f
end

local function label(sec)
    return "RR." .. sec.mod .. "." .. sec.fn .. "()"
end

--------------------------------------------------------------------------
-- header() -- what build is this, in what world, with what else installed.
--------------------------------------------------------------------------
local function header()
    -- Version and folder. `getDir()` is printed verbatim rather than interpreted: what
    -- matters to a reader is whether two testers' lines differ, not what the string means.
    local version, dir = nil, nil
    pcall(function()
        local info = getModInfoByID(Report.MOD_ID)
        if info then
            version = info:getModVersion()
            dir     = info:getDir()
        end
    end)

    -- RR.Build is the release-candidate stamp (rc1 / rc2 / shipped), which `modversion`
    -- cannot carry: the packer enforces `^\d+(\.\d+){1,2}$` on it, so every candidate for
    -- a release reads identically there.
    local build = nil
    pcall(function()
        if RR.Build then build = RR.Build.string or RR.Build.describe() end
    end)

    print("[Railroader] mod version : " .. (version or "?")
          .. (build and ("   build " .. build) or "   (no build stamp)")
          .. (dir and ("   folder " .. tostring(dir)) or ""))

    -- Which copy of the mod actually ran is the question half of a bad report dies on.
    print("[Railroader] NOTE        : the game loads Workshop -> Steam -> \\mods\\, first"
          .. " wins. Testing a candidate means unsubscribing first; the line above is the"
          .. " proof of which copy ran.")

    local dbg = "?"
    pcall(function() dbg = (RR.Debug and RR.Debug.isOn and RR.Debug.isOn()) and "ON" or "off" end)
    -- `isDebugEnabled()` (LuaManager:4219) = Core.debug, the same test vanilla's own
    -- DebugContextMenu uses -- and a DIFFERENT gate from RR.Debug: the re-rail entry hangs
    -- off this one, the dev keys off the other, and a report that confuses them chases the
    -- wrong switch.
    local core = "?"
    pcall(function() core = tostring(isDebugEnabled()) end)
    print("[Railroader] debug       : RR.Debug=" .. dbg .. "  game -debug=" .. core)

    -- Enabled mods, the field a reporter fills in worst by hand.
    local mods = {}
    pcall(function()
        local active = ActiveMods.getById("currentGame")
        if not active then return end
        local list = active:getMods()
        if not list then return end
        for i = 0, list:size() - 1 do mods[#mods + 1] = tostring(list:get(i)) end
    end)
    if #mods == 0 then
        print("[Railroader] other mods  : could not be read (main menu, or the list is empty)")
    else
        print("[Railroader] mods enabled: " .. #mods)
        -- Wrapped rather than one per line: a 60-mod list should not bury the reports.
        local line = "    "
        for _, name in ipairs(mods) do
            if #line + #name + 2 > 100 then print(line); line = "    " end
            line = line .. name .. "  "
        end
        if line ~= "    " then print(line) end
    end

    local locos = 0
    pcall(function()
        if RR.TrainEntity and RR.TrainEntity.active then locos = #RR.TrainEntity.active end
    end)
    print("[Railroader] locomotives : " .. locos .. " active")
end

--------------------------------------------------------------------------
-- all() -- the command the pinned template in #bug-reports names.
--------------------------------------------------------------------------
function Report.all()
    print("[Railroader] ================ REPORT BEGIN -- copy from here ================")
    pcall(header)

    local ran, missing, broken = 0, {}, {}
    for _, sec in ipairs(Report.SECTIONS) do
        local f = resolve(sec)
        print("")
        print("[Railroader] ---- " .. sec.title .. "  (" .. label(sec) .. ") ----")
        if not f then
            missing[#missing + 1] = label(sec)
            print("  not loaded.")
        else
            -- The argument matters for exactly one section: Ride.startReport(e) takes the
            -- locomotive and falls back to the one you are riding. nil is that fallback.
            local okCall, err = pcall(f)
            if okCall then
                ran = ran + 1
            else
                broken[#broken + 1] = label(sec)
                print("  THIS REPORT THREW: " .. tostring(err))
                print("  ^ that is itself a finding -- please leave it in the paste.")
            end
        end
    end

    print("")
    print("[Railroader] ---- summary ----")
    print("  " .. ran .. " of " .. #Report.SECTIONS .. " sections ran"
          .. (#missing > 0 and ("; not loaded: " .. table.concat(missing, ", ")) or "")
          .. (#broken  > 0 and ("; THREW: "      .. table.concat(broken,  ", ")) or ""))
    if #broken > 0 then
        print("  A section that throws is a bug in the mod, not in your game. Thank you"
              .. " for catching it.")
    end
    print("[Railroader] ================= REPORT END -- copy to here =================")
    return #broken
end

--------------------------------------------------------------------------
-- list() -- what exists and what is loaded, without running anything. For deciding
-- whether a section is missing because the file did not load or because it stood down.
--------------------------------------------------------------------------
function Report.list()
    print("[Railroader] report sections:")
    for _, sec in ipairs(Report.SECTIONS) do
        print(string.format("  %-34s %-24s %s", label(sec), sec.title,
              resolve(sec) and "loaded" or "NOT LOADED"))
    end
    return #Report.SECTIONS
end

RR.Report = Report
print("[Railroader] RR_Report.lua: loaded OK -- RR.Report.all() prints every instrument"
      .. " at once (" .. #Report.SECTIONS .. " sections).")

return Report
