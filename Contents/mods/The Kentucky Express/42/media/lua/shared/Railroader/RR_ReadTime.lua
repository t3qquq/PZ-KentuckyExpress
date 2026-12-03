--***********************************************************************
-- RR_ReadTime -- the train-handling book reads in 4 in-game hours in
-- singleplayer and 2 on a server (owner, 2026-09-26).
--
-- Vanilla ISReadABook:getDuration spends numPages * self.minutesPerPage game
-- minutes (then traits: Fast Reader 0.7, Slow Reader 1.3, reading glasses 0.9,
-- sitting 0.9). This takes over getDuration for OUR book only: it scales
-- self.minutesPerPage by RR_Training.readScale for the call and puts it back.
-- Every other book in the game runs vanilla's function untouched, and the page
-- count stays 200 so the per-character resume (stored in pages) is unchanged.
--
-- SHARED ON PURPOSE: in multiplayer the timed action is a NetTimedAction and the
-- server builds its own copy of it (serverStart reads self.maxTime), so the
-- client's bar and the server's clock must come out of the same arithmetic.
-- shared/TimedActions may load after us, so the hook is also tried on
-- OnGameBoot (the RR_*Definitions pattern, which fires on a dedicated server too).
--
-- Mode: isClient() or isServer() -- SpeedControls.getCurrentGameSpeed's own
-- line for "this world cannot be fast-forwarded", co-op host included.
-- Knob: RR.Training.C.CONSIST_READ_MIN_SP / _MP (nil = vanilla's time).
-- Console: RR.ReadTime.report()
--***********************************************************************

local ReadTime = {}

local function training()
    return RR and RR.Training
end

function ReadTime.isMP()
    local c = isClient and isClient() or false
    local s = isServer and isServer() or false
    return (c or s) and true or false
end

function ReadTime.install()
    if not ISReadABook or ISReadABook._rrReadTimeHooked then
        return ISReadABook ~= nil and ISReadABook._rrReadTimeHooked == true
    end
    ISReadABook._rrReadTimeHooked = true
    local orig = ISReadABook.getDuration
    ReadTime._orig = orig
    function ISReadABook:getDuration()
        local T = training()
        local item = self.item
        local scale = T and item and T.readScale(item:getFullType(), ReadTime.isMP()) or nil
        if not scale then return orig(self) end
        local keep = self.minutesPerPage or 2.0
        self.minutesPerPage = keep * scale
        local ok, t = pcall(orig, self)
        self.minutesPerPage = keep
        if not ok then error(t) end
        return t
    end
    print("[Railroader] RR_ReadTime: train-handling book read time hooked")
    return true
end

-- What the book takes to read for the local player right now, in game minutes
-- (traits included), and vanilla's figure beside it.
function ReadTime.report()
    local T = training()
    print("[Railroader] ReadTime: hooked=" .. tostring(ISReadABook ~= nil and ISReadABook._rrReadTimeHooked == true)
          .. " mode=" .. (ReadTime.isMP() and "MP" or "SP"))
    if not T then print("  RR_Training missing -- vanilla time"); return end
    local mpp = 2.0
    pcall(function() mpp = getSandboxOptions():getOptionByName("MinutesPerPage"):getValue() or 2.0 end)
    local scale = T.readScale(T.BASE.item, ReadTime.isMP())
    print(string.format("  MinutesPerPage=%.2f  scale=%s  -> %.0f game min before traits (vanilla %.0f)",
        mpp, tostring(scale), T.BASE_PAGES * mpp * (scale or 1), T.BASE_PAGES * mpp))
end

if not ReadTime.install() and Events and Events.OnGameBoot then
    Events.OnGameBoot.Add(ReadTime.install)
end

RR = RR or {}
RR.ReadTime = ReadTime
print("[Railroader] RR_ReadTime loaded")
return ReadTime
