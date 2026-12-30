-- Craftseeker: addon object, saved data and slash commands
local ADDON, ns = ...
local CS = LibStub("AceAddon-3.0"):NewAddon(ns, ADDON, "AceConsole-3.0")
_G.Craftseeker = CS

-- AceConsole's Print, with the name in the minimap tooltip's orange instead of its green
function CS:Print(...)
    local parts = { "|cffff8c33[Craftseeker]|r" }
    for i = 1, select("#", ...) do parts[#parts + 1] = tostring(select(i, ...)) end
    DEFAULT_CHAT_FRAME:AddMessage(table.concat(parts, " "))
end
local loadedAt = debugprofilestop() -- for the profiler: how long the loading screen lasted after this
-- For the profiler: when the loading screen ended and the background work was done. Not by GetTime, which changes once a
-- frame and so stands still behind the loading screen
CS.readyAt = { loaded = GetTimePreciseSec() }
-- For the profiler: whether frames update behind the loading screen, where timers wait for it to go
CS.loadingUpdates = 0
local updates = CreateFrame("Frame")
updates:SetScript("OnUpdate", function(frame)
    if CS.loadingMs or debugprofilestop() - loadedAt > 60000 then return frame:SetScript("OnUpdate", nil) end
    CS.loadingUpdates = CS.loadingUpdates + 1
end)

local defaults = {
    global = {
        recipes = {},              -- [recipeID] = { n, p, o, q, r = { { itemID, qty, optional } } } from windows
        known = { ["*"] = {} },    -- [character] = { [recipeID] = true }
        sources = {},              -- [itemID] = { vendor = {}, vendorAt = {}, loot = {}, gather = {}, fish = {}, container = {} }
        verified = {},             -- [profession] = { [recipeID] = true }, the full list a window showed
        proven = {},               -- [recipeID] = true: a profession window, own or linked, showed it learned
        counts = {},               -- [npcID] = { name, opened = corpses looted, items = { [itemID] = drops } }
        -- [install] = { stamp, from or relayed, at, size, counts, npcs, prices, misses = { [source key] = tries }, ... }: other
        -- Craftseeker users' data. shared held it to 1.4.0 and stays empty, so going back to it works, only without them
        peers = {}, shared = {}, lean = {},
        objects = {},              -- [objectID] = { [zone] = times }: where we looted reagents and recipes from objects
        gather = { k = {}, g = {}, c = {}, e = {} }, -- skinning etc. by creature (k), nodes/chests by object (g), containers (c) and disenchanted items (e) by item: { p, k, i, n, l = the language the game gave n in }
        objectPins = {},           -- [objectID] = { uiMap, x, y } in thousandths, where we stood looting it
        npcs = {},                 -- [npcID] = { n = name, lo, hi = level range, z = { [zone] = times }, p = pin }
        quests = {},               -- [questID] = { n = name, g = giver npcID, s = factions (1, 2, 3 both), i = { [itemID] = true } }
        trainers = {},             -- [npcID] = { [recipeID] = copper }: what trainers we spoke to teach
        learned = {},              -- [recipeID] = { g = npcID, n = name, p = pin, z = { [zone] = times } }: learned with no trainer, recipe item or quest
        trainerPrices = {},        -- [npcID] = { [recipeID] = { [standing] = copper } }: their prices by our standing
        favorites = {},            -- [recipeID] = true: the browser's Favorites section, every character
        prices = {},               -- [itemID] = { [npc] = { copper per stack, stack, vendor name, s = { [standing * 10 + Bartering rank] = copper }, l = true when stock sells out } }: our vendor visits
        costs = {},                -- [itemID] = { [npc] = { kind, id, count, ..., stack =, name = vendor } }: what they asked besides money, kind "i" item or "c" currency
        skills = {},               -- [character] = { [profession] = rank }
        levels = {},               -- [character] = level, for poisons the rogue learns by level
        items = {},                -- [character] = { bags = { [itemID] = n }, bank = { [itemID] = n } }
        -- other loot addons' counts: dt, dtSkins [npc][install], fdSaved [player id] (Listener.lua has their layout), fdStamp
        -- the built-in copy fdSaved was compared with. fd held those players to 1.4.0 and fdLists to 1.7.0: both stay
        -- empty, so going back to those versions works, only without them
        bridges = { dt = {}, fd = {}, dtSkins = {}, fdLists = {}, fdSaved = {} },
        -- hidden: [profession] = true; dt, fd: read those addons' counts; opposite: list the other faction's recipes;
        -- unconfirmed: list recipes no player has seen on Forever yet; sorts: [table] = { column, reversed };
        -- zoneOnly, nearLevel: the reagent source switches; deByItem: disenchant chances per item, not per item type;
        -- reopen: /cs and the minimap button bring the window back as it was closed; others: the start page lists the
        -- professions you don't have; exportReminder: a chat line at inns points to /cs export;
        -- unitMenu: "Open bestiary" in the right-click menu of a mob's frame; models: 3D models on creature pages;
        -- bstSort: "level" lists creatures by level, nil by name
        settings = { share = true, hidden = {}, dt = true, fd = true, opposite = false, unconfirmed = false, filters = {},
            tooltip = true, debug = false, sorts = {}, zoneOnly = false, nearLevel = false, reopen = false,
            others = true, exportReminder = true, unitMenu = true, models = false },
        minimap = { hide = false },  -- LibDBIcon's button position and visibility
        unreachable = {},            -- [name] = time(): a whisper found them offline or on the other faction
        solo = {},                   -- [relay key] = sender: a source we took that no second player offered yet
    },
}

-- Lines for troubleshooting: always kept for /cs report, in chat only with "Show debug messages" ticked. They come
-- from sharing's messages only, so keeping them costs little
local DEBUG_KEEP = 100
-- A ring of the last DEBUG_KEEP, debugAt the newest's slot; chat lines can't be copied. Times stay numbers until
-- /cs report: date() would cost most of a line
CS.debugLines, CS.debugTimes, CS.debugAt = {}, {}, 0
function CS:Debug(text, ...)
    if not self.data then return end
    local line = select("#", ...) > 0 and text:format(...) or text
    if self.data.settings.debug then self:Print("|cff9d9d9d" .. line:gsub("[\1\2]", "") .. "|r") end
    local at = self.debugAt % DEBUG_KEEP + 1
    self.debugLines[at], self.debugTimes[at], self.debugAt = line, time(), at
end

-- A creature for debug lines, named where anything names it; looked up only with debug lines on
function CS:DebugCreature(npc)
    if not (self.data and self.data.settings.debug) then return ("creature %d"):format(npc) end
    local name = self:NpcName(npc) or self:SeenNpcName(npc)
    return name and ("%s (%d)"):format(name, npc) or ("creature %d"):format(npc)
end

-- A player's name in a debug line, marked so /cs report can hide it
function CS:DebugPlayer(name)
    return "\1" .. tostring(name) .. "\2"
end

-- Who a message came from, for debug lines: a Battle.net friend ("bn:<game account>") by their character's name,
-- looked up only with debug lines on
function CS:DebugSender(who)
    local id = type(who) == "string" and tonumber(who:match("^bn:(%d+)$"))
    if not id then return self:DebugPlayer(who) end
    if not (self.data and self.data.settings.debug) then return "a Battle.net friend" end
    local g = C_BattleNet.GetGameAccountInfoByID(id)
    local name = g and not CS.IsSecret(g.characterName) and g.characterName
    return name and name ~= "" and self:DebugPlayer(name) or "a Battle.net friend"
end

-- Safe guard for secret values (combat-restricted data)
function CS.IsSecret(...)
    if not issecretvalue then return false end
    for i = 1, select("#", ...) do
        if issecretvalue((select(i, ...))) then return true end
    end
    return false
end

-- A name the game gave, or nil for none: hidden, empty or its "Unknown", which stands in until a name has loaded
function CS.RealName(name)
    if CS.IsSecret(name) or type(name) ~= "string" or name == "" or name == UNKNOWNOBJECT then return nil end
    return name
end

-- Engineers' target dummies give back what they were made of when looted: never a drop
CS.DUMMIES = { [2673] = true, [2674] = true, [12426] = true }

-- This character's class as the built-in data names it, "Warlock" in every language
function CS.ClassName()
    local _, token = UnitClass("player")
    return token and token:sub(1, 1) .. token:sub(2):lower()
end

-- Forever returns "" for realm names; its character names are region-unique
function CS.CharKey()
    return UnitName("player") or "?"
end

-- One draw over 0..0x7fffffff gave several installs "00000000" on this client, and they replaced each other's counts:
-- two 16-bit draws, one mixed with the clock, never repeat it
CS.CLASHED_INSTALL = "00000000"
function CS.NewInstallID()
    local id
    repeat
        id = ("%04x%04x"):format(math.random(0, 0xffff), (math.random(0, 0xffff) + math.floor(debugprofilestop())) % 0x10000)
    until id ~= CS.CLASHED_INSTALL
    return id
end

function CS.Money(copper)
    if not copper or copper <= 0 then return "" end
    return C_CurrencyInfo.GetCoinTextureString(copper)
end

-- The next logout or reload moves the unread file to .bak, and the one after replaces that: two sessions to copy it
local UNREAD_SESSIONS = 2

-- Whether this session saves nothing: the saved data failed to load (a damaged file, or too many values for the game
-- to read), as none came back although this character's own file says some was saved, and it may still be on disk
function CS.SaveUnread(db, guard)
    if db ~= nil or not guard.at then return false end
    guard.unread = (guard.unread or 0) + 1
    return guard.unread <= UNREAD_SESSIONS
end

function CS:WarnUnread()
    self:Print("|cffff4040couldn't read its saved data. Before you log out or reload, copy Craftseeker.lua and"
        .. " Craftseeker.lua.bak from WTF\\Account\\<account>\\SavedVariables to a safe place, then report it."
        .. " Nothing is saved this session.|r")
end

function CS:OnInitialize()
    local guard = type(CraftseekerGuard) == "table" and CraftseekerGuard or {}
    CraftseekerGuard, self.unread = guard, CS.SaveUnread(CraftseekerDB, guard)
    -- while unread, nothing of this session is saved, so the next login warns again
    local logout = CreateFrame("Frame")
    logout:RegisterEvent("PLAYER_LOGOUT")
    logout:SetScript("OnEvent", function()
        if self.unread then CraftseekerDB = nil end
    end)
    -- Data saved before the switch to AceDB sat at the top level
    local old = CraftseekerDB
    if type(old) == "table" and old.recipes and not old.global then
        CraftseekerDB = { global = { recipes = old.recipes, known = old.known, sources = old.sources,
            verified = old.verified } }
    end
    self.db = LibStub("AceDB-3.0"):New("CraftseekerDB", defaults, true)
    self.data = self.db.global
    self.data.settings.sources = nil -- source tracking is always on now; the old switch is dropped
    self.data.profileReport = nil -- the profiler keeps its last runs now, each with its report
    self.data.settings.dt, self.data.settings.fd = true, true -- other loot addons are always read; the switch is gone
    if self.unread then
        self.data.settings.share = false -- nothing of this session is kept, so nothing is offered
    else
        guard.at, guard.unread = time(), nil
    end
    self:GetModule("Listener").Compact()
    self:GetModule("Share").Compact()
    self:ReadNamesAgain()
    self:EnglishProfessions()
    self:DropBuiltinCopies()
    self:RebuildIndex()
    self:RegisterChatCommand("cs", "SlashCommand")
    self:RegisterChatCommand("craftseeker", "SlashCommand")
end

-- What other players share later loads as it arrives (Share\)
function CS:OnEnable()
    -- the profiler's On reload: measuring starts before the work behind the loading screen, its window opens after it
    local profiling = self.data.settings.profileAtLogin
    if profiling then
        self.data.settings.profileAtLogin = nil
        self.Profiler:Start(true)
    end
    -- a few installs a frame: all 590 in one took 19 ms
    C_Timer.After(5, function()
        self:InFrames("Gathered items", function(pause)
            self:LoadGathered(self.data.gather)
            local pool = {}
            for _, peer in ipairs(self:Installs()) do
                local _, gather = self:GetModule("Share").LootView(peer, pool, "gather")
                self:LoadGathered(gather)
                pause()
            end
        end)
    end)
    C_Timer.After(60, function() self:PrefetchNames() end)
    -- behind the loading screen, where a long frame shows nothing: what the first creature under the mouse and the first
    -- reply ask for (unpacked later, up to 44 ms of a frame); data and built-in tables are ready since ADDON_LOADED
    local since = debugprofilestop()
    self:IsSourceNpc(0)
    self.listsMs = debugprofilestop() - since
    -- creatures' zones and levels as the last session left them
    self:ReadKeptSeen()
    self.db.RegisterCallback(self, "OnDatabaseShutdown", "KeepSeen")
    -- the window's first page is built from login: a piece behind the loading screen, the rest a little each frame
    self:WarmUp()
    -- then the compendium's index, so its first opening doesn't wait: a little each frame, as behind the loading screen
    -- its 0.7 s would lengthen every login and reload
    self:ReagentIndex(function()
        -- then the window's frames, hidden, out of combat
        local ticker
        ticker = C_Timer.NewTicker(0, function()
            if UnitAffectingCombat("player") then return end
            ticker:Cancel()
            self:GetModule("Browser"):Prebuild()
        end)
    end)
    local loading = CreateFrame("Frame")
    loading:RegisterEvent("PLAYER_ENTERING_WORLD")
    loading:RegisterEvent("LOADING_SCREEN_DISABLED")
    loading:SetScript("OnEvent", function(frame, event)
        -- still behind the loading screen, an event of its own apart from login's creature lists: the warm-up
        if event == "PLAYER_ENTERING_WORLD" then
            frame:UnregisterEvent(event)
            self:WarmNow(debugprofilestop())
            -- the warm-up's garbage, cleared while nothing shows: left to the game, the first seconds after the loading
            -- screen held a 300 ms frame that freed 21 MB
            local at, before = debugprofilestop(), collectgarbage("count")
            collectgarbage("collect")
            self.loadingClean = { ms = debugprofilestop() - at, kb = before - collectgarbage("count") }
            return
        end
        frame:UnregisterAllEvents()
        self.loadingMs = debugprofilestop() - loadedAt
        self.readyAt.loading = GetTimePreciseSec()
        -- entering the world closes every window (Blizzard_Game's HandlePlayerEnteringWorld), so not before
        if profiling then self.Profiler:Open() end
        if self.unread then C_Timer.After(3, function() self:WarnUnread() end) end
    end)
end

function CS:SlashCommand(input)
    local msg = strtrim(input or "")
    local cmd = (self:GetArgs(msg, 1) or ""):lower()
    local data = self.data
    if cmd == "" then
        self:GetModule("Browser"):Toggle()
    elseif cmd == "help" then
        self:Print("commands:")
        -- commands gold, what they do white, like the stats
        for _, line in ipairs({
            { "/cs", "open the browser" },
            { "/cs <item link, ID or name>", "look up a reagent, recipe or crafted item" },
            { "/cs share", "turn sharing with other Craftseeker users on/off" },
            { "/cs options", "open the settings (also under Options > AddOns)" },
            { "/cs minimap", "show or hide the minimap button" },
            { "/cs stats", "what's been learned so far" },
            { "/cs status", "whether sharing reaches other players this session" },
            { "/cs report", "details for a bug report, as text to copy" },
            { "/cs export", "your data as a code to paste on the share page, for every player's next release" },
            { "/cs reset", "wipe learned data; keeps favorites, settings and your characters' item counts and skill ranks" },
            { "/cs profiler", "open the profiler: how much time and memory Craftseeker uses" },
        }) do
            print(("  |cffffd100%s|r  |cffffffff- %s|r"):format(line[1], line[2]))
        end
        print("  |cffffd100Alt+Click|r |cffffffffan item in your bags to look it up.|r")
    elseif cmd == "share" then
        data.settings.share = not data.settings.share
        self:GetModule("Share"):Apply()
        self:Print("sharing data", data.settings.share and "on" or "off")
    elseif cmd == "options" or cmd == "config" then
        self:OpenSettings()
    elseif cmd == "minimap" then
        self:SetMinimapButton(data.minimap.hide)
    elseif cmd == "profiler" then
        self.Profiler:Open()
    elseif cmd == "report" then
        self.Report:Open()
    elseif cmd == "export" then
        self.Export:Open()
    elseif cmd == "status" then
        -- is sharing reaching anyone: the channel's self-test and what came and went this session
        for _, line in ipairs(self:GetModule("Share"):Status()) do print("  " .. line) end
    elseif cmd == "stats" then
        -- every count is of recipes seen on Forever, like the browser lists them
        local profs, unseen = {}, 0
        for id, rec in pairs(self.recipes) do
            if self:IsProven(id) then
                profs[rec.p or "?"] = (profs[rec.p or "?"] or 0) + 1
            else
                unseen = unseen + 1
            end
        end
        local reagents, srcs = 0, 0
        for _ in pairs(self.usedIn) do reagents = reagents + 1 end
        for _ in pairs(data.sources) do srcs = srcs + 1 end
        local peers = 0
        for _ in pairs(data.peers) do peers = peers + 1 end
        for install in pairs(data.lean) do
            if not data.peers[install] then peers = peers + 1 end
        end
        local dt, fd = self:GetModule("Listener"):Stats()
        -- labels gold with a colon, commands gold, numbers white, one label per line like /cs status; each recipe book
        -- is a comma list, so twenty of them never push the rest out of the chat frame
        local function N(n) return "|cffffffff" .. n .. "|r" end
        local function L(label) return "|cffffd100" .. label .. ":|r" end
        local function C(command) return "|cffffd100" .. command .. "|r" end
        self:Print(("%s %s seen on Forever."):format(L("Recipes"), N(self:CountRecipes())))
        if unseen > 0 then
            print(("  %s %s not seen on Forever yet%s"):format(L("Unconfirmed"), N(unseen),
                data.settings.unconfirmed and ", listed in grey."
                or '. Tick "Show unconfirmed recipes" in ' .. C("/cs options") .. " to list them."))
        end
        print(("  %s %s."):format(L("Reagents"), N(reagents)))
        print(("  %s Sources for %s items."):format(L("Your records"), N(srcs)))
        print(("  %s %s Craftseeker, %s Drop Tables and %s other loot addon players."):format(L("Loot counts"), N(peers),
            N(dt), N(fd)))
        local classes, groups = self:ClassBooks(), { Professions = {}, Classes = {} }
        for p in pairs(profs) do table.insert(groups[classes[p] and "Classes" or "Professions"], p) end
        for _, group in ipairs({ "Professions", "Classes" }) do
            local names = groups[group]
            table.sort(names)
            for i, p in ipairs(names) do names[i] = p .. " " .. N(profs[p]) end
            if #names > 0 then print(("  %s %s."):format(L(group), table.concat(names, ", "))) end
        end
    elseif cmd == "reset" then
        wipe(data.recipes); wipe(data.known); wipe(data.sources); wipe(data.verified); wipe(data.counts); wipe(data.peers); wipe(data.lean); wipe(data.prices); wipe(data.objects); wipe(data.objectPins); wipe(data.npcs); wipe(data.gather.k); wipe(data.gather.g); wipe(data.gather.c); wipe(data.gather.e); wipe(data.quests); wipe(data.proven); wipe(data.trainers); wipe(data.trainerPrices); wipe(data.costs); wipe(data.learned)
        wipe(data.bridges.dt); wipe(data.bridges.fd); wipe(data.bridges.dtSkins); wipe(data.bridges.fdLists); wipe(data.bridges.fdSaved)
        -- a new install id: the copies other players and the baked data hold of the old one stay valid, so a reset
        -- never takes counts back out of anyone's rates
        data.install, data.countsStamp, data.exportedCounts = CS.NewInstallID(), nil, nil
        self:GetModule("Share"):ForgetReplies() -- cached replies would still hold wiped data
        self:CountsChanged()
        self:ForgetSeenNpc()
        self:KnownChanged()
        self:RebuildIndex()
        self:GetModule("Scanner"):ReadSpellbook()
        self:Print("learned data wiped; built-in recipes remain. Known recipes are marked again from your spellbook."
            .. " Favorites, settings and your characters' item counts and skill ranks are kept.")
    else
        self:GetModule("Browser"):Show(msg)
    end
end
