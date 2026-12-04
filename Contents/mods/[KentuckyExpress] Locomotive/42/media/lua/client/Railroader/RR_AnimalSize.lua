--***********************************************************************
-- Railroader / RR_AnimalSize  -- make an rr_ animal the size its definition says
--
-- THE DEFECT THIS EXISTS FOR (owner in-game, 2026-08-15: "после повторной загрузки
-- сейва одна из тележек -- увеличена").
--
-- Every rr_ type declares minSize == maxSize, and every comment in this mod reads that
-- number as THE size. It is not. It is a BASE:
--
--     AnimalData.getMaxSize()            -- :1751, and read out of the LIVE jar, not
--         float base = adef.maxSize;     --   only the decompile (readclass.py)
--         AnimalAllele a = parent.getUsedGene("maxSize");
--         if (a == null) return base;
--         return base * a.currentValue;  -- <-- the declared value is multiplied
--
-- and getMinSize() (:1733) is the same. Our three types clone the cow, including its
-- gene list (`genes = A.genome["cow"].genes`), and the cow's list carries `maxSize`
-- (CowDefinitions.lua:103). So each animal rolls its own multiplier:
-- AnimalGenomeDefinitions gives 0.85..0.95, and then AnimalGene.doMutation (:261) adds
-- +-0.05 about 11 % of the time and **+0.2 about 6 % of the time**. Live size is
-- therefore roughly `declared * [0.80 .. 1.20]`, rolled per animal.
--
-- WHY IT SHOWS ON THE TRUCKS AND NOT ON THE LOCOMOTIVE. The two trucks are two separate
-- animals with two independent rolls, drawn side by side on one body -- so the eye has a
-- reference and a 1.5x worst case is unmissable. And trucks are NOT persisted: RR_Trucks
-- rebuilds them on every load, so the pair is re-rolled every time the save is opened,
-- which is exactly the shape of the report. The locomotive rolls once and keeps it, so
-- nothing on screen disagrees with it -- but it is wrong too, by up to 20 %, and every
-- geometry number in RR_Body is documented as measured at size 0.7.
--
-- SIZE IS NEVER STORED IN THE SAVE -- the GENE is. There is no `size` in AnimalData's
-- save/load; it is always recomputed by initSize() (:1357) from getMinSize()/getMaxSize().
-- The genome, on the other hand, is written per animal (IsoAnimal:1318) and read back
-- (:1430-1437) -- and on load `init(breed)` runs FIRST, rebuilding the genome from the
-- definition, and the SAVED genome then overwrites it. So fixing the definitions alone
-- fixes new animals and leaves every existing save carrying its old multiplier: the
-- locomotive would keep its rolled size while the freshly-built trucks became exactly
-- 0.7, i.e. trucks permanently larger than the carbody, for everyone. That is why this
-- file exists as well as the definition fix, and not instead of it.
--
-- THE LEVER, and it is one setter. `IsoAnimal.getUsedGene(String)` returns the live
-- AnimalAllele and `AnimalAllele.setCurrentValue(F)` writes it -- both present in the
-- shipped 42.20.2 jar (checked with tools/mp_spike/readclass.py, per hard rule 1 and the
-- transmitCompleteItemToServer lesson). Set the multiplier to 1 and the declared value is
-- the size. It is DURABLE because alleles are saved: the corrected value goes into the
-- next save, so this converges rather than fighting.
--
-- IT SOLVES FOR THE ANSWER RATHER THAN ASSUMING THE FORMULA. `1.0` is only the first
-- guess; the code then measures and rescales. That costs one extra call and covers the
-- branches this file does not want to know about -- the `dwarf` genetic disorder, which
-- divides the base by 2.2 (getMaxSize:1757) and is reachable (doMutation attaches a
-- random disorder ~3 % per allele and `dwarf` is one of nine, so ~1 in 10^5 per gene:
-- rare enough to never design for, common enough to meet eventually), and any ratio a
-- future gene might apply. If a truck is ever reported as TINY rather than large, that
-- is this branch, and report() names it.
--
-- Console:
--     RR.AnimalSize.report()        -- declared vs live for every rr_ animal in play
--     RR.AnimalSize.enabled = false -- stand down (the old, rolled sizes come back on
--                                      the next reload; nothing is undone in place)
--***********************************************************************

RR = RR or {}

local AnimalSize = {}

AnimalSize.enabled = true

-- What each type's definition asks for. KEEP IN SYNC with the three
-- shared/Definitions/animal/RR_*Definitions.lua files -- a unit test fails if they drift.
AnimalSize.DECLARED = {
    rr_loco     = 0.7,
    rr_truck    = 0.7,
    rr_collider = 1.0,
}

local TOL      = 0.0005     -- float slack: a size this close to declared is right
local MAX_PASS = 3          -- solve-and-remeasure rounds (see the header)

-- Probe once, loudly, and stand down for the session if the lever is not there. Same
-- shape as RR_CabClimate.claustro: a channel that cannot work must say so once rather
-- than fail quietly on every animal, and it must not take anything else down with it.
local probed, usable = false, false

--------------------------------------------------------------------------
-- normalize(animal) -> ok, live, why
-- Make this animal the size its definition declares. Safe to call on anything: a type
-- that is not ours is left completely alone.
--------------------------------------------------------------------------
function AnimalSize.normalize(animal)
    if not animal then return false, nil, "no animal" end
    if not AnimalSize.enabled then return false, nil, "disabled" end

    local t
    pcall(function() t = animal:getAnimalType() end)
    local want = t and AnimalSize.DECLARED[t]
    if not want then return false, nil, "not one of ours" end

    local live
    pcall(function() live = animal:getAnimalSize() end)
    if live and math.abs(live - want) <= TOL then
        return true, live, "already correct"
    end
    if probed and not usable then return false, live, "lever unavailable" end

    for _ = 1, MAX_PASS do
        local allele
        local got = pcall(function() allele = animal:getUsedGene("maxSize") end)
        if not got or not allele then
            -- No gene at all is the GOOD case for a freshly built animal (the definitions
            -- no longer list it), but then the size above should already have matched. If
            -- it did not, there is nothing here to turn.
            if not probed then
                probed = true
                usable = false
                print("[Railroader] RR_AnimalSize: no maxSize allele on a " .. tostring(t)
                      .. " whose size is " .. tostring(live) .. " (declared " .. want
                      .. ") -- cannot correct it. RR.AnimalSize.report() for the detail.")
            end
            return false, live, "no allele"
        end

        -- First pass aims at the plain formula (base * value). Later passes divide out
        -- whatever else the engine applied, measured rather than modelled.
        local cur
        pcall(function() cur = allele:getCurrentValue() end)
        local target = 1.0
        if live and live > 0 and cur and cur > 0 then target = cur * (want / live) end

        local set = pcall(function() allele:setCurrentValue(target) end)
        if not set then
            probed, usable = true, false
            print("[Railroader] RR_AnimalSize: AnimalAllele.setCurrentValue is not "
                  .. "reachable from Lua -- rr_ animals keep their rolled sizes. This is "
                  .. "the one call the fix rests on; RR.AnimalSize.report() prints what "
                  .. "each animal actually is.")
            return false, live, "setCurrentValue unreachable"
        end

        -- Size is derived, so it has to be recomputed before it means anything.
        local re = pcall(function() animal:getData():initSize() end)
        if not re then
            probed, usable = true, false
            print("[Railroader] RR_AnimalSize: animal:getData():initSize() is not "
                  .. "reachable from Lua -- the allele was corrected but the size will "
                  .. "not follow until the engine re-initialises it.")
            return false, live, "initSize unreachable"
        end

        pcall(function() live = animal:getAnimalSize() end)
        probed, usable = true, true
        if live and math.abs(live - want) <= TOL then
            return true, live, "corrected"
        end
    end

    return false, live, "did not converge"
end

--------------------------------------------------------------------------
-- report(): declared against live, for the locomotive, both trucks and any collider
-- segment. The instrument the 2026-08-15 report needed and did not have -- "one truck is
-- bigger" and "one truck is 0.84 against 0.63" look identical from outside the game, and
-- only the second one says whether this file is working.
--------------------------------------------------------------------------
function AnimalSize.report()
    print(string.format("[Railroader] animal size: enabled=%s  lever=%s",
          tostring(AnimalSize.enabled),
          probed and (usable and "reachable" or "UNAVAILABLE") or "not probed yet"))

    local function line(prefix, a)
        if not a then return end
        local t, live, dwarf
        pcall(function() t = a:getAnimalType() end)
        pcall(function() live = a:getAnimalSize() end)
        pcall(function() dwarf = a:hasGeneticDisorder("dwarf") end)
        local want = t and AnimalSize.DECLARED[t]
        local flag = ""
        if want and live then
            flag = (math.abs(live - want) <= TOL) and "  OK"
                   or string.format("  <-- %+.1f%% off", (live / want - 1) * 100)
        end
        print(string.format("%s%s: live %s, declared %s%s%s", prefix, tostring(t),
              live and string.format("%.4f", live) or "?",
              want and tostring(want) or "?",
              dwarf and "  [DWARF disorder: the engine divides by 2.2]" or "", flag))
    end

    local active = (RR.TrainEntity and RR.TrainEntity.active) or {}
    if #active == 0 then print("  no locomotive in the world") end
    for i, rec in ipairs(active) do
        print(string.format("  loco #%d (%s):", i, tostring(rec.routeId)))
        line("    body  ", rec.animal)
        if rec.trucks then
            for k, t in ipairs(rec.trucks) do
                line("    truck " .. (k == 1 and "F " or "R "), t.animal)
            end
        end
    end
end

RR.AnimalSize = AnimalSize
print("[Railroader] RR_AnimalSize.lua: loaded OK -- rr_ animals are held at their "
      .. "declared size (RR.AnimalSize.report()).")

return AnimalSize
