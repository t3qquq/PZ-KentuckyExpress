--***********************************************************************
-- Railroader / RR_Manual  -- the engineer's notebook: THE MOD'S MANUAL, carried
-- in the pocket of the man who took the Railroader profession.
--
-- The Railroader starts with two things. One is the photo album (RR_Album) --
-- who he was; that one is pure flavour. This is the other, and it is the
-- opposite: a working CRIB SHEET. Eight pages, ordered by what the survivor
-- needs first -- where the 800 stands and how to get in it, how to crank it,
-- how to move it and stop it, how to read the control stand, signals and lights,
-- fuel and battery, switches and what hitting things costs, derailment and the
-- cab.
--
-- AND TWO PAGES AT THE BACK THAT TEACH NOTHING. They sit LAST for exactly that
-- reason -- the ordering rule is soonest-needed nearest the front, and a
-- thank-you is needed never.
--   * the SUPPORTERS (Task 2.G): only the handles of people who agreed to be
--     printed here (docs/SUPPORTERS.md is the roster and records who has and has
--     not agreed); the heading is translated, the handles are byte-identical in
--     every language because a handle is spelled the way its owner spells it.
--   * the TRANSLATOR of this notebook, and only if there is one: the page is
--     optional and is skipped when its string is empty, which is what EN and RU
--     carry (see Manual.visible). It is written by the volunteer who translated
--     the mod, in his language, in the pull request that brings the language --
--     which is also how he consents to being printed inside other people's
--     saves. docs/TRANSLATIONS.md is the procedure.
--
-- HOUSE STYLE, DECIDED BY THE OWNER (2026-07-29) AND NOT TO BE DRIFTED FROM:
-- ONE FACT PER LINE. No anecdotes, no dated entries, no second handwriting, no
-- character in it at all. The earlier cut was written in the voice of a 1968
-- fireman taking notes off an engineer named Hank, with the apocalypse facts
-- arriving in a second hand -- it read well and taught slowly, which is the
-- wrong trade for the one item a player opens when he does not know which key
-- starts the engine. Keep new lines terse, keep them true, and put the thing
-- the player needs soonest nearest the front.
--
-- PURE LUA, NO ENGINE DEPENDENCIES -- unit-tested in a bare interpreter
-- (tests/run_tests.lua). The client adapter (RR_ManualPlace) does the engine
-- work: create the item and write the pages into it.
--
-- WHERE THE TEXT LIVES: not here. Each page is one translation key in
-- Translate/{EN,RU}/IG_UI.json, with "\n" (a literal backslash-n) for line
-- breaks -- the convention vanilla itself uses for multi-line strings (see
-- Print_Text.json + ISReadABook:displayPrintMedia, which gsubs exactly this).
-- Manual.unescape() is that gsub. Consequence worth knowing: the pages are
-- written into the item at character creation, so they are baked into the save
-- in the language the game was in at that moment -- which is what a handwritten
-- notebook should do anyway.
--
-- THE FIT RULES (MAX_LINES/MAX_COLS) ARE NOT DECORATION. The vanilla journal UI
-- (ISUIWriteJournal, opened from ISInventoryPaneContextMenu with lineNumber=15
-- and a 350px window) hands the page to an ISTextEntryBox with setMaxLines(15)
-- and setMaxTextLength(15*80). Text past that is not scrolled to -- it is simply
-- not seen. So the unit tests wrap every authored page, in EVERY language, and
-- fail if one would spill. ulen() counts CHARACTERS, not bytes: the Russian
-- pages are UTF-8 and #s would over-count them by two.
--***********************************************************************

local Manual = {}

-- The item, and the once-per-save flag (same global ModData table as the album's
-- and the depot loco's: "RR_World").
Manual.ITEM_TYPE = "Base.RR_EngineerNotebook"
Manual.MD_FLAG   = "rrNotebookPlaced"

-- Keep in sync with PageToWrite in media/scripts/railroader_items.txt. Blank
-- pages past our own are the survivor's to fill.
Manual.PAGE_SLOTS = 16

-- The journal UI's real limits, with a line of slack (it draws 15).
Manual.MAX_LINES = 14
Manual.MAX_COLS  = 50

--------------------------------------------------------------------------
-- The pages, IN ORDER OF NEED -- page 1 answers "where is it and how do I get
-- in", and nothing further forward than that. Each entry is an id (stable, used
-- in modData so a page can be identified later) and the translation key holding
-- the whole page.
--------------------------------------------------------------------------
Manual.PAGES = {
    { id = "place",   key = "IGUI_RR_Note_Place"   },  -- where the 800 is; board/leave (E); the cab menu (V)
    { id = "start",   key = "IGUI_RR_Note_Start"   },  -- reverser N, tap W, prime/crank/catch, tap S
    { id = "run",     key = "IGUI_RR_Note_Run"     },  -- reverser R, throttle W/S, the interlock, brake
    { id = "panel",   key = "IGUI_RR_Note_Panel"   },  -- the six dials and the five lamps (RR_HudModel)
    { id = "signals", key = "IGUI_RR_Note_Signals" },  -- horn Q, bell L (air!), headlight F, cab light
    { id = "fuel",    key = "IGUI_RR_Note_Fuel"    },  -- the can, the depot tank, the battery
    { id = "track",   key = "IGUI_RR_Note_Track"   },  -- switches; what a hit costs; OUT OF ORDER
    -- Task 3.B-2 part 2, sub-step 3e (owner, 2026-09-18). CARS: uncoupling (anyone, from the
    -- ground), coupling (back on at a walk), and the one rule a reader has to be told before
    -- he meets it -- a train with cars on takes no power without the train-handling book.
    --
    -- THIS IS THE FIRST LINE ABOUT A QUALIFICATION IN THIS BOOK, AND THE OLD REASON FOR
    -- KEEPING THEM OUT HAS EXPIRED. "Only a Railroader carries the notebook, so a licence
    -- rule is one nobody who reads it can hit" stopped being true with Task 2.I: the 800's
    -- own copy is seeded in her cab for anybody who is NOT a Railroader, and that reader is
    -- exactly the man whose throttle this rule holds at zero. The GP7 licence itself is
    -- still not mentioned -- whoever has the notebook open in her cab has met it already.
    -- Sits after the track page (switches, hits) because that is where he meets cars: at a
    -- switch, standing, and then behind her.
    { id = "cars",    key = "IGUI_RR_Note_Cars"    },  -- uncouple, couple, and the book a train needs
    -- M6. A page of its own rather than four more lines on "track", because "track"
    -- is already thirteen of its fourteen lines and because this is the page that
    -- unsays what the last one used to end on. Until now `condition` only ever went
    -- DOWN and page 7 said in as many words that no repair exists; it does now, in
    -- both modes (docs/MULTIPLAYER_ORIGIN.md §9), so the sentence had to go and
    -- something had to take its place. It sits AFTER the hits and BEFORE the derail
    -- because that is the order a player meets them: she gets hurt, she can be
    -- mended, and then there is the one thing that cannot be.
    { id = "repair",  key = "IGUI_RR_Note_Repair"  },  -- the wrench, the tape, and what each is for
    { id = "derail",  key = "IGUI_RR_Note_Derail"  },  -- the two triggers; she stops dead
    -- Task 2.M, and it is the SECOND page in this book written to unsay the one before
    -- it. Page 7 used to end on "no repair exists" until M6; page 9 ended on "she cannot
    -- be put back" until the re-railing procedure shipped in singleplayer (2026-09-04)
    -- and on a server (slice 2, the same week). A page that is merely stale is worse
    -- than a missing one: the player believes it and stops looking.
    --
    -- ITS OWN PAGE, AFTER THE DERAILMENT AND BEFORE THE BACK MATTER, for the reason the
    -- repair page has one: "derail" is a short page about a thing going wrong, this is a
    -- long one about a four-hour job, and the order a player meets them is she comes
    -- off, then she goes back on.
    --
    -- THE LINE THAT EARNS IT A PAGE IS THE LAST ONE. The gear is kept in railroad
    -- BUILDINGS, and nothing anywhere else in the game says so -- the Muldraugh yard is
    -- a scatter over ~350 tiles and the kit is in one of its shops, so a player who does
    -- not know that can walk the whole depot and find nothing (owner, in game
    -- 2026-09-05, and his decision was to answer it with this sentence rather than by
    -- widening the placement radius, which the streaming window will not allow).
    { id = "rerail",  key = "IGUI_RR_Note_Rerail"  },  -- the five phases, the kit, where it is kept
    -- Task 3.B-2 step 3f-3 (owner, 2026-09-19: "it will not be obvious that the car has to be
    -- coupled to a train to finish" -- and then "yes, a new page"). A derailed CAR: the two ways
    -- out (cut it off, or put it back), and above all that its last phase is a LOCOMOTIVE's pull,
    -- coupled at a walk. Its own page because the "cars" page is at its fourteen lines and this
    -- is the thing a player would otherwise learn only by being refused after four phases.
    -- After her re-railing page: the same procedure, told as the difference from hers.
    { id = "carrerail", key = "IGUI_RR_Note_CarRerail" },  -- a derailed car: cut off, or the pull by a locomotive
    -- Task 3.F phase 11 (owner, 2026-10-16): the caboose -- where the road kept them, how to board, what is
    -- inside, the panel and its battery, the door. Written before the dead walked (the owner struck the
    -- line about zombies at the stairs): the notebook is the engineer's own, from the world before.
    { id = "caboose", key = "IGUI_RR_Note_Caboose" },  -- the caboose: where, how in, inside, the panel, the door
    -- Out of world, and last on purpose (Task 2.G). Consent-gated: a name goes in
    -- here only after its owner says yes, so this list is SHORTER than the roster
    -- in docs/SUPPORTERS.md and its order is consent order, not donation order.
    { id = "supporters", key = "IGUI_RR_Note_Supporters" },
    -- The volunteer who translated the notebook you are holding. EMPTY IN EN AND
    -- RU -- those two are the author's own text and there is nobody to credit --
    -- and empty means the page is NOT WRITTEN AT ALL (see Manual.visible below),
    -- so a notebook in English has nine pages exactly as it did before. A
    -- translator fills the key in his own file and thereby credits himself: the
    -- page is the only credit that is inside the player's save rather than on a
    -- store page, and submitting it IS the consent to be printed there, which is
    -- what the supporters' page has to ask for one name at a time.
    { id = "translation", key = "IGUI_RR_Note_Translation", optional = true },
}

--------------------------------------------------------------------------
-- CREDIT_IDS: the pages at the back that teach NOTHING. The ordering rule for
-- this book is soonest-needed nearest the front, so these two are last and
-- nothing may be filed behind them.
--------------------------------------------------------------------------
Manual.CREDIT_IDS = { "supporters", "translation" }

--------------------------------------------------------------------------
-- unescape(s): the translation files carry "\n" as two characters (backslash,
-- n), because that is how PZ's own multi-line strings are written. Turn them
-- into real line breaks. Anything else is left alone.
--------------------------------------------------------------------------
function Manual.unescape(s)
    if type(s) ~= "string" then return "" end
    local out = string.gsub(s, "\\n", "\n")
    return out
end

--------------------------------------------------------------------------
-- ulen(s): length in CHARACTERS for UTF-8 text. A byte is a continuation byte
-- iff it is 0x80..0xBF; every other byte starts a character. (#s would count
-- Cyrillic twice and would happily "prove" a Russian page fits when it does
-- not.)
--------------------------------------------------------------------------
function Manual.ulen(s)
    if type(s) ~= "string" then return 0 end
    local n = 0
    for i = 1, #s do
        local b = string.byte(s, i)
        if b < 128 or b >= 192 then n = n + 1 end
    end
    return n
end

--------------------------------------------------------------------------
-- wrap(text, cols): the lines the journal will actually draw. Honours the
-- authored line breaks first, then word-wraps what is still too wide, the way
-- a text box does. A single word longer than the column count is left on its
-- own line (it will be clipped in-game -- the tests catch that as an overflow
-- of width, see fits()).
--------------------------------------------------------------------------
function Manual.wrap(text, cols)
    cols = cols or Manual.MAX_COLS
    local lines = {}
    text = tostring(text or "")

    -- split on newlines, keeping empty lines (they are spacing, and they cost a
    -- line of the budget just like any other)
    local paras = {}
    local start = 1
    while true do
        local i = string.find(text, "\n", start, true)
        if not i then
            paras[#paras + 1] = string.sub(text, start)
            break
        end
        paras[#paras + 1] = string.sub(text, start, i - 1)
        start = i + 1
    end

    for _, para in ipairs(paras) do
        if Manual.ulen(para) <= cols then
            lines[#lines + 1] = para
        else
            -- keep the leading indent of a wrapped paragraph, so a hanging
            -- "1. ..." list still measures the way it looks
            local cur = nil
            for word in string.gmatch(para, "%S+") do
                if cur == nil then
                    cur = word
                elseif Manual.ulen(cur) + 1 + Manual.ulen(word) <= cols then
                    cur = cur .. " " .. word
                else
                    lines[#lines + 1] = cur
                    cur = word
                end
            end
            if cur then lines[#lines + 1] = cur end
        end
    end

    return lines
end

--------------------------------------------------------------------------
-- fits(text, maxLines, cols) -> ok, lineCount, widest
-- Would this page be fully visible in the journal? ok is false if it needs more
-- lines than the UI draws, or if any single unbreakable word is wider than the
-- box.
--------------------------------------------------------------------------
function Manual.fits(text, maxLines, cols)
    maxLines = maxLines or Manual.MAX_LINES
    cols     = cols     or Manual.MAX_COLS
    local lines = Manual.wrap(text, cols)
    local widest = 0
    for _, l in ipairs(lines) do
        local n = Manual.ulen(l)
        if n > widest then widest = n end
    end
    return (#lines <= maxLines) and (widest <= cols), #lines, widest
end

--------------------------------------------------------------------------
-- pageCount() / keys(): the notebook's shape. pageCount must never exceed
-- PAGE_SLOTS, or the journal UI cannot page as far as the last page we wrote.
--------------------------------------------------------------------------
function Manual.pageCount()
    return #Manual.PAGES
end

--------------------------------------------------------------------------
-- visible(lookup) -> the pages this language actually gets, in order.
--
-- lookup(key) returns the translated string (the adapter passes getText). An
-- OPTIONAL page whose string comes back empty -- or comes back as its own key,
-- which is what a lookup does when nothing is defined -- is left out entirely,
-- and the pages after it move up: the journal is paged by index, so a blank
-- page in the middle is a page the reader stops at.
--
-- Only optional pages may vanish. A missing string for a page that TEACHES
-- something must stay visible and ugly, because that is a bug worth seeing.
--------------------------------------------------------------------------
function Manual.visible(lookup)
    local out = {}
    for _, p in ipairs(Manual.PAGES) do
        local keep = true
        if p.optional then
            local s = lookup and lookup(p.key) or nil
            keep = (type(s) == "string") and (s ~= "") and (s ~= p.key)
        end
        if keep then out[#out + 1] = p end
    end
    return out
end

function Manual.keys()
    local t = {}
    for i, p in ipairs(Manual.PAGES) do t[i] = p.key end
    return t
end

--------------------------------------------------------------------------
-- pageTexts(lookup) -> { {id=, text=}, ... } in the order they go into the
-- notebook, already unescaped and already renumbered by `visible`.
--
-- THIS EXISTS SO THERE IS ONE ANSWER TO "WHAT GOES IN THE BOOK", and it is
-- this project's usual shape: the pure half here, the adapter does nothing but
-- the engine call. Both a CLIENT (RR_ManualPlace.write, a Railroader's own
-- notebook at character creation) and a SERVER (RR_ServerLocker, the copy left
-- in the cab) fill a notebook, and a second copy of this loop is a second place
-- for the page list, the unescaping and the renumbering to drift apart -- which
-- is exactly what RR_Crush and RR_ServerCollision cost us once already.
--
-- It stays engine-free (hard rule 3): it returns TEXT, and the two-line
-- `for ... book:addPage(i, t.text)` belongs to whoever holds the book.
--
-- `lookup` is the adapter's getText. A page whose string is missing still comes
-- back -- ugly and visible -- unless `visible` dropped it for being optional.
--------------------------------------------------------------------------
function Manual.pageTexts(lookup)
    local out = {}
    for i, p in ipairs(Manual.visible(lookup)) do
        local raw = lookup and lookup(p.key) or p.key
        out[i] = { id = p.id, text = Manual.unescape(raw) }
    end
    return out
end

RR = RR or {}
RR.Manual = Manual

return Manual
