-- [KE CryoStub] Cryogenic Winter - 4. Permanent Snow (2210760610) calls the B41 global
-- forceSnowCheck() in its OnGameStart handler. B42.23 has no such global, so the handler
-- dies with "tried to call nil" and skips triggerWinterIsComingStorm() on join.
-- A no-op stub keeps that handler running; the snow itself is driven by
-- setForceSnow(true) + triggerWinterIsComingStorm(), which still exist.

if forceSnowCheck == nil then
    forceSnowCheck = function() end
    print("[KE CryoStub] forceSnowCheck missing in this build; installed no-op stub")
else
    print("[KE CryoStub] forceSnowCheck exists; stub not needed")
end
