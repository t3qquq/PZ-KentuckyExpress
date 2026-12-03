--***********************************************************************
-- Railroader / RR_DestroyGuard -- A SLEDGEHAMMER CANNOT DESTROY OUR HIDDEN OBJECTS (owner, 2026-10-13,
-- Task 3.F phase 6; CODE ONLY, NOT YET IN GAME).
--
-- Found while reading for spike S-CB2. Vanilla's "Destroy" (any sledgehammer in the bag) opens
-- ISDestroyCursor, which offers EVERY object of the square under the cursor that passes
-- ISDestroyCursor:canDestroy -- and that test asks neither doRender nor whose object it is. So a
-- player could smash, one by one, the invisible objects this mod lays: the sight walls and the room of
-- a standing car (RR_SightWall), the parked wall's bollards (RR_ParkedWall), the boxcar's floor markers
-- (RR_CarFloor), the cab locker (RR_CabLocker), the hold's anchor and sections (RR_CarHold), the
-- caboose's furniture, its container anchor and stove (RR_CabooseFix). (The Java menu's fetch even
-- picks a hidden collideW/N object as its "destroy" candidate, ISWorldObjectContextMenuLogic:465-493.)
--
-- Two doors, both vanilla methods wrapped, nothing replaced:
--   * ISDestroyCursor:canDestroy(object) -> false for ours: the cursor never highlights or picks one;
--   * ISDestroyStuffAction:isValid() -> false for ours: an action already queued (or sent by a client
--     that does not have this file) ends -- and since it is a shared NetTimedAction, the SERVER asks the
--     same isValid, so the server refuses it too.
-- Ours = an object whose modData carries one of TAGS (a pure test, `ours`). Not gated on RR_MP: a guard
-- has no authority to abuse, and a connected client is exactly where the cursor runs.
-- Knob RR.DestroyGuard.enabled. Counts in RR.SightWallClient.report() and /rrdump.
--***********************************************************************

RR = RR or {}
local G = {}
RR.DestroyGuard = G

G.enabled = true
-- the modData keys of every hidden object we lay in a square (each a SAVE FORMAT in its own file)
G.TAGS = { "rrSight", "rrWall", "rrFloor", "rrCabBox", "rrHoldA", "rrHoldS", "rrFix", "rrFixBox",
           "rrFixStove", "rrSpikeWall", "rrSpikeGlass", "rrSpikeAnchor", "rrBodyBuf" }
G.counts = { cursor = 0, action = 0 }
G.installed = { cursor = false, action = false }

-- oursMd(md): pure -- does this modData table carry one of our tags?
function G.oursMd(md)
    if type(md) ~= "table" then return false end
    for _, t in ipairs(G.TAGS) do
        if md[t] ~= nil then return true end
    end
    return false
end

local function mdOf(o) return o:getModData() end

-- ours(o): the object's own modData, read safely. Only an object that HAS modData can be ours, and a
-- vanilla object's modData is created empty on demand -- harmless.
function G.ours(o)
    if not o then return false end
    local ok, md = pcall(mdOf, o)
    return ok and G.oursMd(md)
end

function G.install()
    local C = ISDestroyCursor
    if not G.installed.cursor and type(C) == "table" and type(C.canDestroy) == "function" then
        local orig = C.canDestroy
        C.canDestroy = function(self, object, ...)
            if G.enabled and G.ours(object) then
                G.counts.cursor = G.counts.cursor + 1
                return false
            end
            return orig(self, object, ...)
        end
        G.installed.cursor = true
    end
    local A = ISDestroyStuffAction
    if not G.installed.action and type(A) == "table" and type(A.isValid) == "function" then
        local orig = A.isValid
        A.isValid = function(self, ...)
            if G.enabled and G.ours(self and self.item) then
                G.counts.action = G.counts.action + 1
                return false
            end
            return orig(self, ...)
        end
        G.installed.action = true
    end
end

function G.line()
    return string.format("destroy guard: enabled=%s cursor=%s action=%s refused cursor %d, action %d",
        tostring(G.enabled), G.installed.cursor and "wrapped" or "NOT WRAPPED",
        G.installed.action and "wrapped" or "NOT WRAPPED", G.counts.cursor, G.counts.action)
end

-- Both vanilla classes load AFTER this file (server/BuildingObjects, shared/TimedActions sort after
-- shared/Railroader), so the wrap is made once everything has loaded, on whichever of these fires first
-- in this process (a dedicated server has no OnGameStart); install() is idempotent.
G.install()
if Events then
    if Events.OnGameBoot then Events.OnGameBoot.Add(G.install) end
    if Events.OnGameStart then Events.OnGameStart.Add(G.install) end
    if Events.OnServerStarted then Events.OnServerStarted.Add(G.install) end
end

print("[Railroader] RR_DestroyGuard.lua: loaded (a sledgehammer cannot destroy our hidden objects)")
return G
