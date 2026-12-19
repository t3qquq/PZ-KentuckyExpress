--[[
    Fletcher: the public API, for other mods. Stable: anything here keeps working across Fletcher updates
    (Fletcher.API_VERSION goes up when something is added; nothing is removed or changed in meaning).

    Is Fletcher loaded?          if Fletcher and Fletcher.API_VERSION then ... end
    Fletcher.isLauncher(item)    a Fletcher bow or crossbow (also the item tag fletcher:launcher). Fletcher's
                                 launchers are firearms to the game (SubCategory Firearm, isRanged), so a mod that
                                 treats every ranged weapon as a gun (gunshot noise, casings, gun reload / aim
                                 animations) can skip these.
    Fletcher.launcherKind(item)  "bow" or "crossbow" (nil: not a Fletcher launcher)
    Fletcher.isArrow(item)       a Fletcher arrow or bolt, damaged ones included
    Fletcher.isInternal(item)    an item Fletcher makes for its own use (also the tag fletcher:internal): the bow you
                                 see (worn, on Bip01_Prop2), the nocked arrow, the bow light, quiver looks, flight
                                 pieces, tracer keys. Never in a player's hands; leave them alone (don't hide,
                                 transmog, drop, sort or copy them).
    Fletcher.bodySlots()         the body locations Fletcher's worn looks use ("fletcher:bow", ...): a mod that hides
                                 or replaces worn models (transmog, outfits) should leave these out
    Fletcher.isSeasoned(item)    (API 2) a bow made from seasoned wood (found wooden bows count), or a seasoned stave
    Fletcher.makerOf(item)       (API 2) a crafted launcher's maker's mark: name, quality ("rough" | "sound" | "fine" |
                                 "masterwork"), or nil (found, or crafted before marks)
    Fletcher.setMaker(item, name, quality)  (API 2) mark a launcher (a story's named bowyer): quality nil = "sound"
    Fletcher.teachTechnique(character, id, quiet)  (API 2) teach a technique, kept for good (a mentor, a story's
                                 reward): "steady_draw" (less spread), "long_hold" (a draw held longer before the arm
                                 shakes), "quiet_nock" (shots heard less far), "hip_nock" (faster nocking with a
                                 quiver), "saving_arrows" (fewer broken arrows). Call it where the character's stats
                                 are decided (single player or the server: the player's game is told). True if new
    Fletcher.trainTo(character, level)  (API 2) a mentor's training: Archery raised to level (1 to 10; never lowered,
                                 nothing if it's there already), the XP past the multipliers. Single player or the
                                 server. True if it raised it. Loose Ends stories: the Fletcher_train effect
    Fletcher.knowsTechnique(character, id), Fletcher.techniques(character) (a list of ids), Fletcher.forgetTechnique
    Fletcher.registerTechnique(id, { name, desc, mul = { spreadMul = 0.9, breakChance = 0.8 }, tired, sound,
                                 quiverNock })  (API 2) another mod's technique: multipliers on the shot's stats, the
                                 held draw's time, the shot's sound radius, the nock with a quiver

    Fletcher.bestRound(character)   (API 2) the archer's best round at an Archery Target (ten arrows, out of 100), or nil
    Fletcher.clubBoardNear(x, y, z, r)  (API 2) the Club Board standing nearest, within r tiles (a world object), or nil
    Fletcher.postScore(board, name, score)  (API 2) put a round up on a club board (a story's champion to beat); kept if
                                 it's among its best ten. Returns its place (1 = top), or nil
    Fletcher.boardScores(board)  (API 2) a board's rounds, best first: { { n = name, s = score, d = day }, ... }

    Fletcher.woodOf(item)        (API 2) a stave's, limbs' or bow's wood ("redmaple", "osage"...), or nil (mixed hardwood)
    Fletcher.setWood(item, id)   (API 2) give it a wood (a story's Osage orange stave): its name or tooltip says so,
                                 and a bow's stats follow (Woods.lua F.WOODS). False if id isn't a wood
    Fletcher.registerWood(id, { name, damage, range, wear })  (API 2) another mod's wood

    Loose Ends: with it installed, Fletcher registers an Archery mechanic for its stories (shared/Fletcher/LooseEnds.lua:
    steps Fletcher_shots / _traps / _seasoned / _bench, blocks Fletcher_item / _range).

    Events (API 2), fired where shots are decided: single player, or the server (never on a multiplayer client):
    Events.OnFletcherShot.Add(function(shooter, info) ... end)
                                 every resolved shot, once: a hit, a miss, a practice shot, a trap's shot. shooter is
                                 the archer (nil for a trap's shot on a server). info, plain values only:
                                   hit, killed (on the spot), target ("zombie" | "animal" | "player" | "other" | nil),
                                   animal (its type, for an animal), practice (an Archery Target), trap, fishing,
                                   arrow (its full type), fletch, lit, launcher (full type), launcherKind,
                                   x, y, z (where it ended), dist (tiles from where it was loosed), range (the bow's),
                                   lob ("auto" | "power" | nil), floorsUp, window, zone ("head" | "legs" | nil),
                                   headshot, crippled, stealth, result (what happened to the arrow, a short text),
                                   score (a practice shot's ring at an Archery Target: 0 straw, 1 to 10),
                                   message (a Message Arrow: its note was left where it ended), rope (a Rope Arrow hung
                                   a sheet rope from an upstairs window)
    Events.OnFletcherKill.Add(function(shooter, target, info) ... end)
                                 every kill Fletcher credits, once per death. info.how: "hit" (the arrow killed it),
                                 "later" (a hit target died within 10 s of anything: bleeding, fire, someone else; info
                                 is that hit's shot), "blast" or "fire" (a bomb's or a fire arrow's area, with Archery
                                 XP Bonuses on: info has only how, x, y, z)
    Events.OnFletcherRound.Add(function(shooter, total, info) ... end)
                                 a round of ten arrows at an Archery Target finished: total out of 100; info = { scores
                                 (the ten rings), x, y, z (the target's square), best (the archer's best now), newBest,
                                 board (true: it went up on a club board) }
    Events.OnFletcherTrapSet.Add(function(character, bow, where) ... end)
                                 a tripwire trap set (the crossbow now lies in the world as bow; where = { x, y, z })
]]
require "Fletcher/Core"
require "Fletcher/Woods"
require "Fletcher/Scoring"
require "Fletcher/Techniques"
local F = Fletcher

F.API_VERSION = 2

local function fullType(item)
    if type(item) == "string" then return item end
    return item and item.getFullType and item:getFullType() or nil
end

function F.isLauncher(item)
    local t = fullType(item)
    return t ~= nil and F.BOW_DEFS ~= nil and F.BOW_DEFS[t] ~= nil
end

function F.launcherKind(item)
    local t = fullType(item)
    local def = t and F.BOW_DEFS and F.BOW_DEFS[t]
    return def and (def.kind or "bow") or nil
end

function F.isArrow(item)
    local t = fullType(item)
    if not t then return false end
    if F.ARROW_DEFS and F.ARROW_DEFS[t] then return true end
    return t:find("^Fletcher%.Damaged") ~= nil
end

local internalTag
function F.isInternal(item)
    local t = fullType(item)
    if not (t and t:find("^Fletcher%.")) then return false end
    local s = getScriptManager():getItem(t)
    if not s then return false end
    internalTag = internalTag or ItemTag.get(ResourceLocation.of("fletcher:internal"))
    local ok, has = pcall(function() return s:hasTag(internalTag) end)
    if ok and has then return true end
    return s:isHidden() == true
end

function F.isSeasoned(item)
    if type(item) ~= "userdata" or not item.getFullType then return false end
    if F.SEASONED_PARTS and F.SEASONED_PARTS[item:getFullType()] then return true end
    return F.bowSeasoned ~= nil and F.bowSeasoned(item) == true
end

function F.makerOf(item)
    local md = type(item) == "userdata" and item.getModData and item:getModData()
    if not (md and md.fl_maker) then return nil end
    return md.fl_maker, md.fl_quality or "sound"
end

--- (Techniques.lua: teachTechnique, knowsTechnique, forgetTechnique, registerTechnique are its own)
function F.techniques(character) return F.techniquesOf(character) end

function F.bodySlots()
    local out = {}
    for i, id in ipairs(F.BODY_SLOTS or {}) do out[i] = id end
    return out
end

return F
