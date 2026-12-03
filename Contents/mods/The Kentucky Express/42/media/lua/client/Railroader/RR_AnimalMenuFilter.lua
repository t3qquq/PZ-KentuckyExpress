--***********************************************************************
-- Railroader / RR_AnimalMenuFilter  -- hide the vanilla animal context menu on our animals
--
-- The loco (rr_loco) and its collider segments (rr_collider) are REAL IsoAnimals,
-- so right-clicking the locomotive pops the vanilla livestock menu -- Feed, Water,
-- Kill, Pet, Info, Attach, and every debug entry -- built per-animal by
-- AnimalContextMenu.doMenu (see ISUI/Animal/ISAnimalContextMenu.lua), fed from the
-- OnClickedAnimalForContext event. That menu is meaningless (and immersion-breaking)
-- on a diesel engine.
--
-- doMenu is the ONE funnel every world-object animal submenu passes through, so we
-- wrap it and bail out for any animal whose type carries our "rr_" prefix (rr_loco,
-- rr_collider). No header, no submenu, nothing gets added -- the loco simply has no
-- animal section in its right-click menu. Everything NOT ours falls through to the
-- original untouched.
--
-- INSTALLING IS RETRIED (from RailroaderMP, M3). It used to be a single attempt at file
-- load with a printed warning if AnimalContextMenu was not up yet -- and a warning is not
-- a fix: miss that window and the livestock menu is live on the locomotive for the whole
-- session. install() is idempotent (it flags the table) and runs again on OnGameStart.
--
-- WHAT WAS NOT TAKEN, AND IT IS THE INTERESTING HALF. Their version also replaces
-- AnimalContextMenu.clickedAnimals with one that strips our animals out of the list.
-- That override is DEAD CODE and must stay out:
--   * vanilla ends ISAnimalContextMenu.lua with
--     `Events.OnClickedAnimalForContext.Add(AnimalContextMenu.clickedAnimals)` (:1235),
--     which captures the FUNCTION VALUE. Vanilla Lua loads before any mod, so the event
--     holds the original for ever; assigning the table field later cannot reach it.
--   * and it is dead in the one direction that saves us, because the original
--     clickedAnimals (:1013-1017) is precisely what loops the clicked animals into
--     doMenu. Were the override ever live, our animals would never reach doMenu at all
--     -- deleting BOTH entries below: "Climb into the cab" on the pad (Task 2.H) and the
--     re-rail back door. A filter that removes the animal is the wrong shape here; the
--     right one is what we already do, which is to answer for it and add nothing.
--***********************************************************************

print("[Railroader] RR_AnimalMenuFilter.lua: loading...")

local OWN_PREFIX = "rr_"   -- ours: rr_loco (visual), rr_truck (bogies), rr_collider (segments)

local function isOurs(animal)
    if not animal then return false end
    local t
    pcall(function() t = animal:getAnimalType() end)
    return t ~= nil and string.sub(t, 1, #OWN_PREFIX) == OWN_PREFIX
end

local function install()
    if not AnimalContextMenu or AnimalContextMenu.rrAnimalMenuFiltered then return false end
    if not AnimalContextMenu.doMenu then return false end
    local origDoMenu = AnimalContextMenu.doMenu
    local origInfo   = AnimalContextMenu.onAnimalInfo
    AnimalContextMenu.doMenu = function(player, context, animal, test)
        if isOurs(animal) then
            -- Add NOTHING as a rule -- except the entries that belong on the locomotive
            -- itself. This is the hook with the best reach we have on the body: the engine
            -- collects clicked animals from the 3x3 around the clicked square, so any of our
            -- animals near the cursor answers -- where the world-object path only sees the
            -- ground square the cursor projects onto (and the hull is drawn ~4.5 tiles tall).
            -- Which animals those are has changed: the hull used to be lined with
            -- rr_collider segments (Collider.useSegments is false since v1.0.2, so there are
            -- none), and since Task 3.C it carries an rr_truck at each end instead.
            --
            --   * "Climb into the cab" / "Leave the cab" (RR_BoardMenu) -- the way in for a
            --     player who is not on a keyboard, and the obvious thing to look for when you
            --     right-click a locomotive.
            --   * "Put it back on the rails" (RR_RerailMenu) -- silent unless the animal is
            --     part of a derailed loco AND the gate is open: `-debug` in solo, server
            --     admin on a connected client (see that file's header).
            if RR and RR.BoardMenu and RR.BoardMenu.addForAnimal then
                pcall(function() RR.BoardMenu.addForAnimal(player, context, animal, test) end)
            end
            if RR and RR.RerailMenu and RR.RerailMenu.addForAnimal then
                pcall(function() RR.RerailMenu.addForAnimal(player, context, animal, test) end)
            end
            return
        end
        return origDoMenu(player, context, animal, test)
    end

    -- Defence in depth, and live where the clickedAnimals override is not: onAnimalInfo
    -- is handed to context:addOption as a CALLBACK, and those are bound when the menu is
    -- built -- i.e. after this override is in place. Unreachable for our animals today
    -- (we add no entries that could carry it), so this only matters if some future entry
    -- of ours ever sits beside a vanilla one.
    if origInfo then
        AnimalContextMenu.onAnimalInfo = function(animal, chr)
            if isOurs(animal) then return end
            return origInfo(animal, chr)
        end
    end

    AnimalContextMenu.rrAnimalMenuFiltered = true
    return true
end

-- THE E KEY'S ANIMAL INTERACTION (owner, 2026-10-09: "E at the caboose's shut door -- the door
-- moves and he walks into it, walking on the spot"). Vanilla's Interact key runs IsoPlayer.doContext
-- in Java, which -- finding no door or window -- looks for an ANIMAL on the square he faces
-- (doContextAnimalInteraction) and queues ContextualAction "AnimalsInteraction", whose Lua handler
-- (ISContextualActions.lua) begins with luautils.walkAdj: WALK to the animal, then pet / milk / shear
-- it. Every part of our trains is an IsoAnimal -- a caboose's door, a truck, a car body, her hull --
-- so E beside one walked him at it (into a shut door, on the spot), on top of whatever E meant to us.
-- The handler is looked up BY NAME at call time (ContextualActionHandlerWrapper), so a wrapper here
-- reaches it: ours do nothing, everything else goes to vanilla untouched.
RR = RR or {}
RR.AnimalMenuFilter = RR.AnimalMenuFilter or {}
RR.AnimalMenuFilter.interactSkips = 0
local function installInteract()
    local H = ContextualActionHandlers
    if not H or H.rrAnimalInteractFiltered or not H.AnimalsInteraction then return false end
    local orig = H.AnimalsInteraction
    H.AnimalsInteraction = function(action, playerObj, animal, a2, a3, a4)
        if isOurs(animal) then
            RR.AnimalMenuFilter.interactSkips = RR.AnimalMenuFilter.interactSkips + 1
            return
        end
        return orig(action, playerObj, animal, a2, a3, a4)
    end
    H.rrAnimalInteractFiltered = true
    return true
end
RR.AnimalMenuFilter.installInteract = installInteract
if not installInteract() then
    Events.OnGameStart.Add(function()
        if not installInteract() and not (ContextualActionHandlers and ContextualActionHandlers.rrAnimalInteractFiltered) then
            print("[Railroader] RR_AnimalMenuFilter: ContextualActionHandlers.AnimalsInteraction missing -- "
                  .. "E still walks the player at our animals")
        end
    end)
end

-- Try now; try again once the game is up. The retry is the fix for a miss at file load,
-- but a PERMANENT miss must still be audible -- a silently unfiltered menu means the
-- livestock radial is live on the locomotive, which is what this file exists to stop.
if not install() then
    Events.OnGameStart.Add(function()
        if not install() and not (AnimalContextMenu and AnimalContextMenu.rrAnimalMenuFiltered) then
            print("[Railroader] RR_AnimalMenuFilter: AnimalContextMenu.doMenu missing -- "
                  .. "vanilla menu NOT filtered")
        end
    end)
end
