--***********************************************************************
-- Railroader / RR_Build  --  which build is this, exactly
--
-- ONE LINE TO EDIT PER HANDOUT: `RR.Build.TAG` below.
--
-- WHY THIS EXISTS. `modversion` in mod.info cannot carry it. `pack_workshop.ps1` enforces
-- `^\d+(\.\d+){1,2}$` on that field -- deliberately, so a `-dev` suffix can never reach the
-- Workshop -- which means every release candidate of one version reads identically there.
-- Hand three builds to six testers over an evening and "which one did you run" becomes
-- unanswerable, and it is the FIRST question every report needs answered: the game scans
-- Workshop -> Steam -> \mods\, first wins, and a tester who forgot to unsubscribe is
-- testing the shipped build while believing he tests the candidate. That is not a
-- hypothetical -- it is the single most-skipped step in the install instructions.
--
-- WHY IT IS PRINTED RATHER THAN QUERIED. `RR.Report.all()` prints the version too, but
-- running it needs a way to execute Lua, i.e. the game launched with `-debug`. Most
-- players do not have that, and asking a bug reporter to install a debug launch option
-- before he can tell you what he ran is asking him to do the diagnosis. `console.txt`, on
-- the other hand, is written for every session by everybody -- so the identity goes THERE,
-- unconditionally, at load, with no action by the player at all. Collecting six logs after
-- a multiplayer evening then needs no cross-examination.
--
-- WHAT GOES IN THE TAG. Anything that distinguishes one handout from the next: `rc1`,
-- `rc2`, `MP beta 17.08`. It is free text and nothing parses it -- it exists to be
-- compared by eye against what was announced with the zip.
--
-- AT RELEASE IT IS `release <dd.mm>`, AND THAT IS NOT COSMETIC. Every other tag this file
-- has carried was read by six testers; the release one is printed into the console.txt of
-- every subscriber, so `rc10` or `modders` reaching the Workshop says the wrong thing to
-- thousands of people, and keeps saying it for the life of the release. It is also the LAST
-- thing changed before the payload is cut: re-stamping between the verification pass and
-- the upload means the build that was checked is not the build that shipped, which is the
-- exact confusion this file exists to end. pack_workshop.ps1 refuses a candidate tag now.
--
-- SHARED, not client: the dedicated server loads `shared/` too, so the server log carries
-- the same stamp and a session can be matched end to end.
--***********************************************************************

RR = RR or {}

local Build = {}

-- >>> EDIT THIS LINE WHEN YOU HAND OUT A BUILD <<<
Build.TAG = "release 14.11"

-- Set by whoever cuts the build; left as-is it simply does not appear.
Build.DATE = "2026-11-14"

--------------------------------------------------------------------------
-- string() -- the human-readable stamp. `modversion` is read from the engine rather than
-- copied here, so the two can never disagree: one of them is the file the game loaded.
--------------------------------------------------------------------------
function Build.describe()
    local version = nil
    pcall(function()
        local info = getModInfoByID("KentuckyExpress")
        if info then version = info:getModVersion() end
    end)
    local s = version or "?"
    if Build.TAG and Build.TAG ~= "" then s = s .. " · " .. Build.TAG end
    if Build.DATE and Build.DATE ~= "" then s = s .. " (" .. Build.DATE .. ")" end
    return s
end

-- Cached after the first stamp, for anything that wants it without re-querying.
Build.string = nil

--------------------------------------------------------------------------
-- isCandidate(tag) -- is this tag one the packer would REFUSE to upload? The word list is
-- pack_workshop.ps1's own ('(?i)\brc\d|candidate|modders|beta|dev|test|wip'), so a build that
-- prints the notice below is by construction one that cannot reach the Workshop -- and a
-- release never prints it. Pure, so the suite can pin the two halves.
--
-- notice(tag) -- the second banner line of a pre-release build (2026-10-19, the first build
-- handed to add-on authors): what the copy is, and that it is not to be passed on. Printed
-- under the BUILD line at load and again at OnGameStart, because console.txt is the one
-- place a recipient and the author both read. LICENSE.txt section 5 is the long form.
--------------------------------------------------------------------------
function Build.isCandidate(tag)
    local t = string.lower(tostring(tag or ""))
    if t:find("rc%d") or t:find("candidate", 1, true) or t:find("modders", 1, true)
       or t:find("beta", 1, true) or t:find("dev", 1, true) or t:find("test", 1, true)
       or t:find("wip", 1, true) then
        return true
    end
    return false
end

function Build.notice(tag)
    if not Build.isCandidate(tag) then return nil end
    return "[Railroader] PRE-RELEASE BUILD (" .. tostring(tag) .. "): handed out for testing and add-on "
        .. "development only -- not for redistribution. See LICENSE.txt, section 5."
end

local function stamp()
    Build.string = Build.describe()
    print("[Railroader] BUILD: " .. Build.string)
    local n = Build.notice(Build.TAG)
    if n then print(n) end
end

-- Printed once per session, at the point the mod list is finally readable. OnGameStart is
-- also where RR_MP prints its own decision, so the two identity lines sit together.
-- Guarded: the dedicated server loads `shared/` as well, and a missing event there must not
-- take the file down -- the load banner below has already stamped the tag by then.
pcall(function() Events.OnGameStart.Add(stamp) end)

RR.Build = Build
print("[Railroader] RR_Build.lua: loaded OK -- build tag '" .. tostring(Build.TAG) .. "'.")
do local n = Build.notice(Build.TAG); if n then print(n) end end

return Build
