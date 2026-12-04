--***********************************************************************
-- Railroader / RR_SoundOptions -- the player's own locomotive volume (Task 2.O)
--
-- Two sliders in Options > Mods > Railroader, 0..200 %:
--   Locomotive: all sounds   -- everything she makes
--   Diesel engine            -- the prime mover alone, on top of the first
--
-- WHY THE MOD NEEDS ITS OWN: nothing in the game's Audio options reaches our loose .ogg
-- clips (SOUND_DESIGN §5c) -- the only way to turn the locomotive down used to be to
-- turn the whole game down. Asked for as an accessibility need (MaKinV0LL, 2026-09-02),
-- and the diesel one separately by the owner (2026-09-25): the prime mover is the layer
-- that is on for the whole ride.
--
-- THE MECHANISM IS VANILLA'S: PZAPI.ModOptions (media/lua/client/PZAPI/ModOptions.lua).
-- MainOptions builds the Mods page from it, persists every value in Zomboid/ModOptions.ini
-- (per player, per machine -- never in a save, never on the wire), and calls each
-- options object's apply() when the player presses Apply/Accept. We register at file
-- load and read the values back into RR.SoundConfig.VOLUME -- the pure half, which
-- RR_Sound multiplies into its two funnels (setVol / playOnce) and the diesel layers.
--
-- NOT GATED ON RR_MP or RR.Debug: a UI preference has no world authority to abuse, and
-- a connected client is exactly where somebody wants the locomotive quieter.
--
-- Console: RR.SoundOptions.report() · RR.SoundOptions.set("diesel"|"master", percent)
-- (session-only; the slider in the menu is what persists).
--***********************************************************************

print("[Railroader] RR_SoundOptions.lua: loading...")
require("Railroader/RR_SoundConfig")

RR = RR or {}
local Opts = {}
RR.SoundOptions = Opts

Opts.ID = "Railroader"            -- the section key in ModOptions.ini; do not rename
Opts.MASTER = "masterVolume"
Opts.DIESEL = "dieselVolume"

local Cfg = RR.SoundConfig
local options = nil
Opts.registered = false
Opts.pulls = 0

local function sliderValue(id)
    local o = options and options:getOption(id)
    if not o then return nil end
    local ok, v = pcall(function() return o:getValue() end)
    return ok and tonumber(v) or nil
end

-- pull(): copy the sliders into the mix. Called when the player applies the options and
-- once at game start; cheap, so nothing is gained by being cleverer about when.
function Opts.pull()
    if not Cfg or not options then return end
    local m, d = sliderValue(Opts.MASTER), sliderValue(Opts.DIESEL)
    if m then Cfg.setUserVolume("master", m) end
    if d then Cfg.setUserVolume("diesel", d) end
    Opts.pulls = Opts.pulls + 1
end

-- set(kind, percent): the console twin of the slider, for an A/B without the menu.
function Opts.set(kind, percent)
    if not Cfg then return end
    local g = Cfg.setUserVolume(kind, percent)
    if g == nil then print("[Railroader] SoundOptions.set: kind is \"master\" or \"diesel\""); return end
    print(string.format("[Railroader] SoundOptions: %s volume %.0f %% (session only -- the menu slider persists)",
        kind, g * 100))
end

function Opts.report()
    local function pct(x) return x and string.format("%.0f %%", x * 100) or "?" end
    print("[Railroader] SoundOptions: registered in Options > Mods = " .. tostring(Opts.registered)
          .. ", pulls = " .. tostring(Opts.pulls))
    print("  slider  master=" .. tostring(sliderValue(Opts.MASTER)) .. " %  diesel="
          .. tostring(sliderValue(Opts.DIESEL)) .. " %")
    if Cfg then
        print("  in the mix  master=" .. pct(Cfg.userGain("master")) .. "  diesel=" .. pct(Cfg.userGain("diesel"))
              .. "  (diesel layers play at master x diesel)")
    end
end

-- REGISTRATION. PZAPI ships with the game in B42; a missing one is said out loud rather
-- than silently leaving a player with no slider.
if PZAPI and PZAPI.ModOptions and PZAPI.ModOptions.create then
    local ok, err = pcall(function()
        options = PZAPI.ModOptions:create(Opts.ID, "UI_RR_Opt_Title")
        options:addDescription("UI_RR_Opt_Desc")
        options:addSlider(Opts.MASTER, "UI_RR_Opt_Master", 0, 200, 5, 100)
        options:addSlider(Opts.DIESEL, "UI_RR_Opt_Diesel", 0, 200, 5, 100)
        -- MainOptions assigns every option.value from its control BEFORE it calls this.
        options.apply = function(self) Opts.pull() end
    end)
    Opts.registered = ok and options ~= nil
    if not ok then print("[Railroader] RR_SoundOptions: could not register the volume sliders: " .. tostring(err)) end
else
    print("[Railroader] RR_SoundOptions: PZAPI.ModOptions is missing -- no volume sliders this session.")
end

-- At game start, read ModOptions.ini ourselves: MainOptions only calls load() while it
-- builds its Mods page, and the mix must not depend on whether that has happened yet.
-- load() is idempotent (it re-reads every line and keeps other mods' lines intact).
Events.OnGameStart.Add(function()
    if not options then return end
    pcall(function() PZAPI.ModOptions:load() end)
    Opts.pull()
end)

print("[Railroader] RR_SoundOptions.lua: loaded")
