local addonName, ns = ...

-- The saved data, and which book the current character writes in.
--
-- Everything lives in one account-wide table, CreelDB. A "book" holds the
-- catches, spots, trips and sales; by default every character shares the
-- account's book, and setup offers a separate one per character. Settings
-- are account-wide either way.

-- Bumped when the shape of the saved data changes, so an older table can
-- be brought up to date in Upgrade below instead of being thrown away.
local VERSION = 1

-- How many trips a book keeps in full. Older ones fold into the totals,
-- which keeps the saved file from growing without end.
ns.MAX_TRIPS = 200

local function NewBook()
    return {
        fish = {}, -- item ID -> { caught, firstAt, firstSpot, lastAt }
        spots = {}, -- spot ID -> see Fishing/Spots.lua
        nextSpot = 1,
        trips = {}, -- newest first
        totals = { seconds = 0, catches = 0, casts = 0, trips = 0 },
        records = {}, -- name -> { value, tripStartAt }
        sales = { vendor = {}, auction = {} }, -- item ID -> copper
        -- Item ID -> the first of a catch Creel didn't know about; see
        -- Fishing/Log.lua. Older books gain it with their first such catch.
        finds = {},
    }
end

local function Upgrade(db)
    -- Nothing to do yet: version 1 is the first shape. Later versions add
    -- their steps here, oldest first, each guarded by the version it fixes.
    db.version = VERSION
end

local function Fill(target, defaults)
    for key, value in pairs(defaults) do
        if target[key] == nil then
            target[key] = value
        end
    end
end

ns.OnEvent("ADDON_LOADED", function(name)
    if name ~= addonName then
        return
    end

    CreelDB = type(CreelDB) == "table" and CreelDB or {}
    local db = CreelDB

    db.settings = type(db.settings) == "table" and db.settings or {}
    Fill(db.settings, ns.DEFAULT_SETTINGS)

    db.characters = db.characters or {} -- key -> { setupDone, ownBook }
    db.books = db.books or {}
    db.books.account = db.books.account or NewBook()
    db.saved = db.saved or {} -- CVars we've changed: name -> { value, owners }
    db.ownSound = db.ownSound or {} -- sound settings at the last clean logout

    if (db.version or 0) < VERSION then
        Upgrade(db)
    end

    ns.db = db
    ns.settings = db.settings
    ns.Send("DATA_READY")
end)

--- What Creel remembers about the current character.
---@return table  { setupDone, ownBook }
function ns.Me()
    local key = ns.CharacterKey()
    ns.db.characters[key] = ns.db.characters[key] or {}
    return ns.db.characters[key]
end

--- The book the current character writes in.
---@return table
function ns.Book()
    if ns.Me().ownBook then
        local key = ns.CharacterKey()
        ns.db.books[key] = ns.db.books[key] or NewBook()
        return ns.db.books[key]
    end
    return ns.db.books.account
end

-- What the interface shows -----------------------------------------------------
--
-- The panel, the book, the map pins and the tooltips take the book, the
-- skills, the level and the open trip they show from these, not straight
-- from ns.Book(), ns.State or UnitLevel. (The panel does look at the real
-- trip, to tell it apart from a stand-in.) Each gives the real thing;
-- something that wants the interface to show something else for a while
-- (screenshots, say) can put its own in their place without the fishing
-- code, which always writes through ns.Book() and ns.State, being any the
-- wiser. What's true right now in the game, such as the pole in hand, a
-- line in the water, the bags or where the player stands, is read as it is.

--- The book to show.
---@return table
function ns.ShownBook()
    return ns.Book()
end

--- The trip under way to show, if any.
---@return table|nil
function ns.ShownTrip()
    return ns.State.trip
end

--- Seconds of the trip under way so far.
---@return number
function ns.ShownTripSeconds()
    return ns.State.TripSeconds()
end

--- The Fishing skill to show: rank, the cap, and what gear and lure add.
---@return number|nil rank, number|nil maxRank, number modifier
function ns.ShownSkill()
    local state = ns.State
    return state.rank, state.maxRank, state.modifier or 0
end

--- The Cooking skill to show: rank and cap, or nil without Cooking.
---@return number|nil rank, number|nil maxRank
function ns.ShownCooking()
    return ns.Cooking.Skill()
end

--- The character's level to show.
---@return number
function ns.ShownLevel()
    return UnitLevel("player") or 1
end

--- How the water underfoot compares with the skill: see Spots.Verdict.
---@return string verdict, table|nil spot, string|nil reason
function ns.ShownVerdict()
    return ns.Spots.Verdict()
end

--- Roughly how many more catches the next skill point takes: see
--- Log.ToNextPoint.
---@return number|nil
function ns.ShownToNextPoint()
    return ns.Log.ToNextPoint()
end

--- Switches the current character between the shared book and one of its
--- own. Nothing is moved or merged; each book keeps what's in it.
---@param own boolean
function ns.UseOwnBook(own)
    ns.Me().ownBook = own and true or nil
    ns.Send("BOOK_CHANGED")
end

--- Empties the book in use. Settings stay.
function ns.ForgetBook()
    if ns.Me().ownBook then
        ns.db.books[ns.CharacterKey()] = NewBook()
    else
        ns.db.books.account = NewBook()
    end
    ns.Send("BOOK_CHANGED")
end

-- Errors -----------------------------------------------------------------------

-- Errors from Creel's own code, kept for a bug report. The same error tends
-- to repeat, so each is kept once with a count.
local ERROR_LIMIT = 20

-- Whether the player has been told this session that something went wrong.
local errorMentioned = false

--- Notes an error raised in Creel's code.
---@param message string  the error text
---@param stack string    where it happened
function ns.NoteError(message, stack)
    if not ns.db then
        return
    end

    ns.db.errors = type(ns.db.errors) == "table" and ns.db.errors or {}
    local errors = ns.db.errors
    message = tostring(message)
    local now = date("%m-%d %H:%M:%S")

    for _, known in ipairs(errors) do
        if known.message == message then
            known.count = known.count + 1
            known.at = now
            return
        end
    end

    table.insert(errors, {
        message = message,
        stack = stack,
        count = 1,
        at = now,
        version = C_AddOns.GetAddOnMetadata(addonName, "Version"),
    })
    while #errors > ERROR_LIMIT do
        table.remove(errors, 1)
    end

    -- Once a session is enough. The game shows the error itself to anyone
    -- who has asked to see them; this is for everyone else.
    if not errorMentioned then
        errorMentioned = true
        DEFAULT_CHAT_FRAME:AddMessage(
            "Creel: something went wrong. Type /creel report to send in the details.",
            NORMAL_FONT_COLOR.r,
            NORMAL_FONT_COLOR.g,
            NORMAL_FONT_COLOR.b
        )
    end
end

-- Errors in Creel's event handlers are caught in Core/Init.lua and handed
-- to the game's error handler, as are the ones from a click or a timer. So
-- we stand in front of that handler: anything that names Creel is noted,
-- and everything, ours or not, is passed on exactly as it came. Done at
-- login, once the other addons that take an interest in errors have put
-- their own handlers in place.
ns.OnEvent("PLAYER_LOGIN", function()
    local passOn = geterrorhandler()

    seterrorhandler(function(message, ...)
        -- This now runs for every error in the game, so it must never be
        -- the thing that fails. Looking at the message is done under
        -- protection: in restricted content it can be a value we aren't
        -- allowed to read.
        pcall(function()
            local readable = type(message) == "string"
                and not (issecretvalue and issecretvalue(message))
            if readable and message:find(addonName, 1, true) then
                ns.NoteError(message, debugstack(3, 12, 0))
            end
        end)
        return passOn(message, ...)
    end)
end)
