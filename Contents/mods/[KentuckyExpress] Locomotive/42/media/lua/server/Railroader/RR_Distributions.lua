--***********************************************************************
-- Railroader / RR_Distributions  -- where the two training books are found in the
-- world (see shared/Railroader/RR_Training.lua and docs/TRAINING_DESIGN.md).
--
-- THE CAB IS THE PRIMARY SOURCE and it is not in this file: RR_Licence.seedCab puts
-- a locomotive's own operating journal in her cab locker when she is first found,
-- deterministically, because that is the whole first-contact loop -- walk to her,
-- climb in, open the locker, read it where you are sitting, drive away. What is
-- below is the SECOND copy, for the player who burned the first one, and the source
-- of the base manual, which was never kept in a cab.
--
-- HOW THIS HOOKS IN (verified against vanilla):
--   * ProceduralDistributions.list is a plain Lua table of {items = {name, weight,
--     name, weight, ...}} read at merge time, so appending to an existing list adds
--     our item to every container that already draws from it. The rail-yard rooms
--     draw exactly two lists -- RailYardTools and RailYardSpikes (Distributions.lua
--     :13478-13507, rooms `railroadrepair` and `railroadstorage`) -- so RailYardTools
--     is the one that means "a railroad building".
--   * The merge is driven by SuburbsDistributions.lua, which registers
--     OnPreDistributionMerge / OnDistributionMerge / OnPostDistributionMerge
--     (:208-210; the events exist in LuaEventManager.java:783-785). We inject on
--     OnPreDistributionMerge -- before anything is compiled, so our rows are simply
--     part of the table by the time it is read.
--
-- THE TWO BOOKS ARE NOT THE SAME KIND OF LOOT and their weights are set from
-- different arguments -- see the table below. The journal is insurance against
-- losing the copy in the cab; the base manual has no other source at all.
--
-- WHY NOT A ROOM DEFINITION OF OUR OWN: appending to lists vanilla already uses
-- cannot fight another mod for a room, and it survives a map rework -- the rooms are
-- the map's business, the lists are the loot's.
--***********************************************************************

print("[Railroader] RR_Distributions.lua: loading...")
require("Items/ProceduralDistributions")
require("Railroader/RR_Training")

local Dist = {}

-- item full-type (bare -- the loot tables are Base by default), weight, list name
Dist.ROWS = {
    -- THE MODEL JOURNAL IS A BACKSTOP, NOT A SOURCE, and the weights say so. The
    -- deterministic copy in the cab is the whole first-contact loop and it carries
    -- the design; these two rows exist only for the player who burned, dropped or
    -- lost that one, and for the day a second model needs a lead before it is found.
    -- Two lists, both meaning "railroad company property": the yard itself, and the
    -- office that served it. Deliberately NOT garages or generic crates -- a
    -- builder's manual for a locomotive did not circulate.
    --
    -- Calibration against the neighbours in each list, because a raw number means
    -- nothing on its own: RailYardTools runs 0.1 (a sledgehammer) to 10 (a spike
    -- puller) with the ordinary tools at 2-4, so 1.5 sits just under the common band.
    -- OfficeDesk's literature runs 1 (a business book) to 20 (paperwork), so 0.5 is
    -- below its rarest book. Both are "you may turn one up while searching a rail
    -- building", not "you will".
    { "RR_ModelManual_GP7",   1.5, "RailYardTools"           },
    { "RR_ModelManual_GP7",   0.5, "OfficeDesk"              },

    -- THE BASE MANUAL IS IN THE WORLD SINCE SUB-STEP 3e (2026-09-18), when its
    -- permit got its second reader (pulling a train with cars on) -- see
    -- RR.Training.C.CONSIST_BOOK_IN_WORLD, which is still the switch.
    --
    -- Its weights are NOT a backstop like the journal's: loot is its ONLY source, so
    -- thinning these later would make consist work unreachable. Two groups.
    --
    -- (1) RAILROAD AND COMPANY PROPERTY -- the rows written 2026-08-09 and withheld
    -- until now, unchanged: the yard, the offices that served it, the works lockers.
    { "RR_TrainHandlingBook", 4,   "RailYardTools"           },
    { "RR_TrainHandlingBook", 2,   "OfficeDesk"              },
    { "RR_TrainHandlingBook", 2,   "OfficeDrawers"           },
    { "RR_TrainHandlingBook", 2,   "FactoryLockers"          },
    { "RR_TrainHandlingBook", 1,   "BookstoreGeneralReference" },
    --
    -- (2) WHERE THE GAME KEEPS ITS TECHNICAL BOOKS (owner, 2026-09-18): a player
    -- looking for a manual looks where the skill books are, and a book whose only
    -- homes are rail yards is a book most players never meet. Measured in vanilla
    -- ProceduralDistributions.lua, not guessed: every list below carries
    -- BookMechanic1 / BookElectrician1, and a row's weight is roughly a percent chance
    -- per roll (ItemPickerJava.getActualSpawnChance: weight * 100 * lootModifier
    -- against Rand.Next(10000)), so it compares directly with the neighbours:
    --   * the trade shops (BookstoreBlueCollar, ToolStoreBooks) and the general
    --     bookstore at 2 -- BookMechanic1 is 10 there, a level-5 skill book 0.2-2;
    --   * LibraryBooks at 2 -- skill-book median 4, BookMechanic1 8;
    --   * UniversityLibraryBooks at 1 -- median 4;
    --   * CrateBooks and PostOfficeBooks at 1 -- median 1.5, BookMechanic1 6.
    -- I.e. it is found like a level-3-to-5 skill book: rarer than any beginner's
    -- volume, never a lucky one-off. BookstoreBlueCollar was 1 in the withheld rows
    -- and is 2 now, in line with ToolStoreBooks beside it. NOT living rooms or house
    -- shelves (vanilla's 0.1 rows for every skill book) -- a railroad company's rule
    -- book did not go home with the family, and those lists are where a "find it
    -- anywhere" weight would be spread thinnest.
    { "RR_TrainHandlingBook", 2,   "BookstoreBlueCollar"     },
    { "RR_TrainHandlingBook", 2,   "ToolStoreBooks"          },
    { "RR_TrainHandlingBook", 2,   "BookstoreBooks"          },
    { "RR_TrainHandlingBook", 2,   "LibraryBooks"            },
    { "RR_TrainHandlingBook", 1,   "UniversityLibraryBooks"  },
    { "RR_TrainHandlingBook", 1,   "CrateBooks"              },
    { "RR_TrainHandlingBook", 1,   "PostOfficeBooks"         },

    -- THE RERAILING KIT (Task 2.M, owner 2026-09-03). Same two-source shape as the
    -- model journal, and for the same reason it was chosen: the DEPOT SHED is the
    -- guaranteed copy (RR_Depot.tryKit -> RR.RerailWork.seedDepot) and these rows are
    -- the second one, for the player who left the kit at the far end of the county
    -- when she came off the rails at this one.
    --
    -- IT HAD TO EXIST AT ALL BECAUSE THE THREE ITEMS HAD NO SOURCE IN THE WORLD, so a
    -- finished, fully tested mechanic was unreachable in a real playthrough. This
    -- project already carries two of those -- RR_DieselCan since RR_TestKit was deleted
    -- in 90619d9, and the base manual above, withheld for over a year -- and a third
    -- would have been a green suite standing over a feature nobody can play.
    --
    -- ONE LIST, NOT SIX. RailYardTools is what "a railroad building" means (the
    -- `railroadrepair` / `railroadstorage` rooms draw it and RailYardSpikes and nothing
    -- else), and a rerailing frog did not circulate through garages, offices or
    -- bookshops -- the same argument that keeps the model journal out of them. Weights
    -- against the neighbours in that list, which runs 0.1 (a sledgehammer) to 10 (a
    -- spike puller) with the ordinary tools at 2-4:
    --   * the SKATE at 2.0 sits in the common band -- a wheel chock is yard furniture,
    --     there are dozens about, and it is the cheapest thing on the list;
    --   * the FROG at 1.5 just under it -- specialist gear, kept, but not one per shed;
    --   * the JACK at 1.0 rarest of the three -- one 50-tonne track jack serves a yard.
    -- Two frogs are needed and each is a separate roll, so a player who is relying on
    -- loot alone will more often find one than a pair: that is the depot copy earning
    -- its place rather than a number to be tuned away.
    { "RR_RailSkate",         2.0, "RailYardTools"           },
    { "RR_RailFrog",          1.5, "RailYardTools"           },
    { "RR_TrackJack",         1.0, "RailYardTools"           },

    -- THE SPIKE MAUL IS THE ODD ONE OUT IN THIS BLOCK AND ITS WEIGHT SAYS SO
    -- (owner, 2026-09-05). The three above are recovery gear -- a yard owns one or
    -- two and keeps them; the maul is a HAND TOOL a track gang swings every working
    -- day, and a yard has a rack of them. Vanilla says the same thing in the list we
    -- are appending to: `RailroadSpikePuller` is its heaviest row at 10, and a puller
    -- and a maul are the same kind of object -- the two halves of spiking rail.
    --
    -- So 5.0: clear of the ordinary-tool band at 2-4, and deliberately under the
    -- puller, because this is somebody else's list and vanilla's own row is its
    -- statement about what a rail yard is full of. It also has to be findable rather
    -- than merely present: it is the ONLY thing standing between a player and stage 4
    -- once the vanilla sledgehammer stopped being the answer (RR_Rerail.TOOLS.maul --
    -- 0.54 % per rail-yard container was the number that killed that idea).
    { "RR_SpikeMaul",         5.0, "RailYardTools"           },

    -- EVERY ROW HERE IS AN ITEM WE CREATED, and that is now true again. There was a
    -- fourth -- `LargePlank`, weight 4 into the same list -- added 2026-09-03 because
    -- vanilla defines that item and then never places it anywhere, so the cribbing
    -- timbers stages 2 and 3 stand on could be had from our depot shed and nowhere else
    -- in the world. The cribbing is plain `Base.Plank` since 2026-09-04 (owner: nobody
    -- has ever met a large plank, and none can be crafted), which vanilla spreads over
    -- seventeen lists and `SawLogs` makes three of from any log -- so the row's whole
    -- reason went with it and it is DELETED rather than left at some small weight.
    -- Salting a rail yard with planks on top of vanilla's own distribution would be us
    -- adjusting somebody else's loot table for no reason at all.
}

--------------------------------------------------------------------------
-- inject(): append every row, once. Guarded per list so a missing vanilla list
-- (a map/loot rework renaming one) costs that row and nothing else -- the rest of
-- the books still spawn, and the log says which one went missing.
--------------------------------------------------------------------------
function Dist.inject()
    if Dist._done then return end
    Dist._done = true

    local lists = ProceduralDistributions and ProceduralDistributions.list
    if not lists then
        print("[Railroader] distributions: ProceduralDistributions.list is missing -- "
              .. "the training books have NO world source this session.")
        return
    end

    local T = RR and RR.Training
    local added, missing, withheld = 0, 0, 0
    local placed = {}                       -- item -> lists it went into, for the log
    for _, row in ipairs(Dist.ROWS) do
        local item, weight, listName = row[1], row[2], row[3]
        -- A book switched off by its flag is not placed at all.
        if T and T.spawnsInWorld and not T.spawnsInWorld(item) then
            withheld = withheld + 1
        else
            local list = lists[listName]
            if list and list.items then
                table.insert(list.items, item)
                table.insert(list.items, weight)
                added = added + 1
                placed[item] = (placed[item] or 0) + 1
            else
                missing = missing + 1
                print("[Railroader] distributions: no such loot list '" .. tostring(listName)
                      .. "' -- '" .. tostring(item) .. "' will not spawn there.")
            end
        end
    end
    -- Say what was placed and what was held back. A silent zero reads as "covered
    -- everything" when it is exactly the opposite, and this is the line that explains
    -- an empty rail yard -- or, now, a bookshop with the manual on its shelf.
    print(string.format("[Railroader] distributions: %d loot rows added, %d skipped, %d withheld.",
                        added, missing, withheld))
    print(string.format("[Railroader] distributions: train-handling manual in %d list(s), "
                        .. "GP7 journal in %d list(s).", placed.RR_TrainHandlingBook or 0,
                        placed.RR_ModelManual_GP7 or 0))
    if withheld > 0 then
        print("[Railroader] distributions: the train-handling manual was WITHHELD -- "
              .. "RR.Training.C.CONSIST_BOOK_IN_WORLD is false.")
    end
end

Events.OnPreDistributionMerge.Add(Dist.inject)

RR = RR or {}
RR.Distributions = Dist
print("[Railroader] RR_Distributions.lua: loaded OK")

return Dist
