-- Craftseeker recipes: items and their names, what is shown and filtered, uses, search and skill
local _, CS = ...
local private = CS.private
local lowerNames, StillVisible, Recorded = private.lowerNames, private.StillVisible, private.Recorded

local requested = {} -- [itemID] = GetTime() it was first asked for

-- The server leaves some requests unanswered, most of all the thousands after login, so an item the window shows is asked
-- for again, ASKS times a session: one it lacks would be asked for endlessly
local ASKS, ASK_AGAIN = 4, 5
local asks, unanswered, asking = {}, {}, false
local function AskAgain()
    asking = false
    local redraw = false
    for id in pairs(unanswered) do
        if C_Item.IsItemDataCachedByID(id) then
            unanswered[id] = nil
            -- arrived without an event of its own, as by hovering it
            if CS.missingNames[id] then
                CS.missingNames[id], redraw = nil, true
                CS:NameArrived(id)
            end
        elseif asks[id] >= ASKS then
            unanswered[id] = nil
        else
            asks[id] = asks[id] + 1
            C_Item.RequestLoadItemDataByID(id)
        end
    end
    if next(unanswered) then
        asking = true
        C_Timer.After(ASK_AGAIN, AskAgain)
    end
    if redraw then LibStub("AceEvent-3.0"):SendMessage("CRAFTSEEKER_NAMES") end
end

-- Only for an item the window shows; searches never ask, as they read thousands of names on every redraw. early: not
-- drawn yet, so asked for once. True when it asked
function CS:LoadItem(itemID, early)
    if unanswered[itemID] or early and requested[itemID] or C_Item.IsItemDataCachedByID(itemID) then return end
    requested[itemID] = requested[itemID] or GetTime()
    if not early then
        if asks[itemID] then return end
        asks[itemID], unanswered[itemID] = 1, true
        if not asking then
            asking = true
            C_Timer.After(ASK_AGAIN, AskAgain)
        end
    end
    C_Item.RequestLoadItemDataByID(itemID)
    return true
end

-- A recipe item's tooltip also shows what the recipe makes and takes, and says "Retrieving item information" until all of
-- that has loaded: asked for as its row is drawn, once a session
function CS:LoadRecipe(itemID)
    for _, id in ipairs(self.recipeItems[itemID] or {}) do
        local rec = self.recipes[id]
        if rec then
            if rec.o then self:LoadItem(rec.o, true) end
            for _, r in ipairs(rec.r) do self:LoadItem(r[1], true) end
        end
    end
end

-- Asked for and still on its way; one that takes longer than ITEM_WAIT seconds counts as never coming
CS.ITEM_WAIT = 2
function CS:ItemPending(itemID)
    if C_Item.IsItemDataCachedByID(itemID) then return false end
    self:LoadItem(itemID)
    self.missingNames[itemID] = true -- its arrival redraws
    return GetTime() - requested[itemID] < self.ITEM_WAIT
end

-- Containers opened and items disenchanted load early, so a page never shows "Item 12345" or half a disenchant list.
-- Only items the client knows, and LOAD_MAX of one player's: made-up data can't flood the server with requests
local LOAD_MAX = 200
function CS:LoadGathered(gather)
    local n = 0
    for _, kind in ipairs({ "c", "e" }) do
        for id, e in pairs(gather and gather[kind] or {}) do
            if n >= LOAD_MAX then return end
            -- a container that gave nothing counted is on no page
            if (kind == "e" or next(e.i or {})) and C_Item.GetItemInfoInstant(id) then
                n = n + 1
                self:LoadItem(id, true)
            end
        end
    end
end

-- quiet: a search reading names, which marks nothing for a redraw
-- The name built in for an item the client hasn't cached yet: reagents and recipe items, or the containers and devices
-- they come from
local function Baked(self, itemID)
    return self.BUILTIN_ITEMS and self.BUILTIN_ITEMS[itemID] or self.BUILTIN_SOURCE_ITEMS and self.BUILTIN_SOURCE_ITEMS[itemID]
        or self.BUILTIN_COST_ITEMS and self.BUILTIN_COST_ITEMS[itemID]
end

-- A cached item's name never changes in a session; searches and list sorts ask for thousands. nameEpoch moves with
-- each name learned, and named[epoch] is that item, so a search's kept matches look again at those alone
local nameCache, nameEpoch, named = {}, 0, {}
-- Items the client had no name for, asked again once their data arrives or the window opens: each search asked for
-- some 2,500 of them, 7-12 ms
local noName = {}
function CS:ItemName(itemID, quiet)
    local name = nameCache[itemID]
    if name then return name end
    -- a page asks the client itself: an item can arrive with no event that clears noName
    if not quiet or not noName[itemID] then
        name = C_Item.GetItemNameByID(itemID)
        if name then
            nameCache[itemID], nameEpoch = name, nameEpoch + 1
            named[nameEpoch] = itemID
            return name
        end
        noName[itemID] = true
    end
    if not quiet then self.missingNames[itemID] = true end
    local baked = Baked(self, itemID)
    return baked and baked[1] or self.BUILTIN_GEAR_NAMES and self.BUILTIN_GEAR_NAMES[itemID]
end

function CS:NameArrived(itemID)
    noName[itemID] = nil
end

-- A name that arrived without an event, read again a few a frame: forgetting them all made the next search ask for
-- every one, 11.7 ms
local rechecking = false
function CS:RecheckNoNames()
    if rechecking or not next(noName) then return end
    rechecking = true
    local ids = {}
    for id in pairs(noName) do ids[#ids + 1] = id end
    self:InFrames("Item names", function(pause)
        for _, id in ipairs(ids) do
            if noName[id] then
                noName[id] = nil
                self:ItemName(id, true)
            end
            pause()
        end
        rechecking = false
    end)
end

-- kept per name, not per key: a built-in name read before the client cached the item gives way to the client's own
local lowerOf = {}
local function Lower(key, name)
    if not name then return nil end
    local l = lowerNames[key]
    if not l or lowerOf[key] ~= name then
        l = name:lower()
        lowerNames[key], lowerOf[key] = l, name
    end
    return l
end

-- Built-in quality first: the client's answer arrives late for uncached items. Gear's own list comes last, as its texts
-- are searched; without it disenchanted items stayed white until their page was opened again
function CS:ItemQuality(itemID)
    local baked = Baked(self, itemID)
    return (baked and baked[2]) or C_Item.GetItemQualityByID(itemID) or (self:BakedGear(itemID))
end

function CS:KnownChanged()
    self.knownBy = nil
    self:VisibilityChanged("known recipes")
end

-- Who knows a recipe? returns "me", "alt" (with name), or nil. One pass over every character, kept until a window
-- scan changes what they know.
function CS:WhoKnows(recipeID)
    local by = self.knownBy
    if not by then
        local me = self.CharKey()
        by = {}
        for char, list in pairs(self.data.known) do
            if char ~= me then
                for id in pairs(list) do by[id] = by[id] or (char:match("^[^-]+") or char) end
            end
        end
        for id in pairs(rawget(self.data.known, me) or {}) do by[id] = true end
        self.knownBy = by
    end
    local v = by[recipeID]
    if v == true then return "me" end
    if v then return "alt", v end
    return nil
end

-- The other characters on this account who know a recipe, by name
function CS:AltsKnowing(recipeID)
    local me, out = self.CharKey(), {}
    for char, list in pairs(self.data.known) do
        if char ~= me and list[recipeID] then out[#out + 1] = char:match("^[^-]+") or char end
    end
    table.sort(out)
    return out
end

-- Listed when this character knows it or can get it, and its profession isn't hidden in the settings; a recipe not
-- seen on Forever yet only with "Show unconfirmed recipes" on or as a favourite
local shownCache = {}
local shownState, obtainableState = {}, {}

function CS:Shown(recipeID, who)
    if not StillVisible(self, shownState) then wipe(shownCache) end
    local hit = shownCache[recipeID]
    if hit == nil then
        hit = self:IsShown(recipeID, who)
        shownCache[recipeID] = hit
    end
    return hit
end

-- Shared proofs of these recipes changed, from version on: each kept answer asked again, true when one flipped. The
-- answers then stay with the next version, which the other kept lists start over on
function CS:ProofsChanged(ids, version)
    if shownState.vis ~= (self.visVersion or 0) or shownState.shared ~= version then return true end
    local flipped = false
    for id in pairs(ids) do
        local was = shownCache[id]
        -- one never asked is in no kept list
        if was ~= nil then
            local now = self:IsShown(id)
            if now ~= was then shownCache[id], flipped = now, true end
        end
    end
    if flipped then shownState.shared = version + 1 end
    return flipped
end

function CS:IsShown(recipeID, who)
    local rec = self.recipes[recipeID]
    local settings = self.data.settings
    if not rec or settings.hidden[rec.p or "?"] then return false end
    if not (settings.unconfirmed or self:IsFavorite(recipeID) or self:IsProven(recipeID)) then return false end
    return (who or self:WhoKnows(recipeID)) == "me" or self.data.settings.opposite or self:IsObtainable(recipeID)
end

-- The kept answers start over on any change and were asked again one by one by the next drawing: a window opened after
-- one took 28 ms, a search 8 ms more. Asked again here in the frame share once changes settle, as the warm-up asks them
-- after login
local REFILL_DELAY = 3
local refillAt, refillTimer, refillStop

local BoughtWith
local function Refill(self, pause)
    while UnitAffectingCombat("player") do coroutine.yield() end
    self:CountRecipes()
    local ids = {}
    for id in pairs(self.recipes) do ids[#ids + 1] = id end
    -- a look at the clock every 32, as each answer takes microseconds
    for i, id in ipairs(ids) do
        self:Shown(id)
        if i % 32 == 0 then pause() end
    end
    for _, pool in ipairs({ { self.usedIn, self.GetUses }, { self.recipeItems, self.GetTaught },
        { self.madeBy, self.GetMakers } }) do
        wipe(ids)
        for itemID in pairs(pool[1]) do ids[#ids + 1] = itemID end
        for i, itemID in ipairs(ids) do
            pool[2](self, itemID)
            if i % 32 == 0 then pause() end
        end
    end
    -- the Filter menu's answers each recipe keeps, so a first click doesn't work them all out in one frame (5-7 ms a
    -- filter). Only once the warm-up is done, which asks for this pass again: a source lookup before would add up every
    -- loot count at once
    if not self.readyAt.warmUp or self:WarmingUp() then return end
    BoughtWith(self, pause)
    wipe(ids)
    for id in pairs(self.recipes) do
        if self:Shown(id) then ids[#ids + 1] = id end
    end
    for i, id in ipairs(ids) do
        self:LearnSources(id)
        self:RecipeSlot(id)
        self:RecipeNeeds(id)
        -- a recipe item's first source lookup can take ms: 16 at once ran to 12 ms a frame
        if i % 4 == 0 then pause() end
    end
end

function CS:RefillVisibilitySoon()
    refillAt = GetTime() + REFILL_DELAY
    if refillTimer then return end
    local function Check()
        local wait = refillAt - GetTime()
        if wait > 0 then
            refillTimer = C_Timer.NewTimer(wait, Check)
            return
        end
        refillTimer = nil
        if refillStop then refillStop() end
        refillStop = self:InFrames("Visibility", function(pause)
            Refill(self, pause)
            refillStop = nil
        end)
    end
    refillTimer = C_Timer.NewTimer(REFILL_DELAY, Check)
end

-- The warm-up is done: the Filter menu's answers waited for it. A pass waiting or under way asks them at its end, and
-- starting it over would leave the window to answer every recipe at once if opened meanwhile (45 ms)
function CS:FilterAnswersSoon()
    if not (refillTimer or refillStop) then self:RefillVisibilitySoon() end
end

-- Favourites are ours, for any recipe and every character; tracking is the game's own objective tracker
function CS:IsFavorite(recipeID)
    return self.data.favorites[recipeID] == true
end

function CS:SetFavorite(recipeID, on)
    self.data.favorites[recipeID] = on or nil
    self:VisibilityChanged("a favorite")
end

-- Class spells and reagent-free recipes have nothing to track
function CS:CanTrack(recipeID)
    local rec = self.recipes[recipeID]
    return rec ~= nil and rec.r ~= nil and #rec.r > 0 and not (self.BUILTIN_CLASS and self.BUILTIN_CLASS[recipeID])
        and C_TradeSkillUI ~= nil and C_TradeSkillUI.SetRecipeTracked ~= nil
end

function CS:IsTracked(recipeID)
    local ok, tracked = pcall(C_TradeSkillUI.IsRecipeTracked, recipeID, false)
    return ok and tracked == true
end

function CS:SetTracked(recipeID, on)
    return (pcall(C_TradeSkillUI.SetRecipeTracked, recipeID, on, false))
end

function CS:TrackedRecipes()
    local ok, list = pcall(C_TradeSkillUI.GetRecipesTracked, false)
    return ok and type(list) == "table" and list or {}
end

-- The profession window's category of a recipe (Bags, Cloaks, ...): its name and order there
function CS:Category(recipeID)
    local id = self.BUILTIN_CATEGORY and self.BUILTIN_CATEGORY[recipeID]
    local c = id and self.BUILTIN_CATEGORIES[id]
    if c then return c[1], c[2] end
end

-- The Filter menu's Sources, as the learn data's letters; class spells come from class trainers. "none" holds the
-- recipes with no letters, so unticking another source never hides them for a gap in the data
CS.SOURCE_FILTERS = { { "t", "Trainer" }, { "v", "Vendor" }, { "d", "Drop" }, { "f", "Fishing" }, { "q", "Quest" },
    { "w", "World object" }, { "c", "Crafted by another profession" }, { "a", "Learned with the profession" },
    { "none", "Not recorded" } }

-- Kept: built-in data and QuestieDB's, neither changing in a session, and the Sources filter asks for every listed
-- recipe on each redraw. The recipe item's sources join the letters, so the filter files a recipe wherever its page
-- lists it (chests, a boss's drop, a holiday quest). Players' sightings stay out: asking them took 3 ms a redraw. The ids
-- alone: GetItemSources made 32 MB of garbage over every recipe
local sourcesOf, sourcesWithQuestie = {}, nil
local function ItemLetters(self, teach)
    local ids = self:ItemSourceIds(teach, true, true)
    return (#ids.vendors > 0 and "v" or "") .. ((#ids.drops > 0 or #ids.containers > 0) and "d" or "")
        .. (#ids.quests > 0 and "q" or "") .. (#ids.objects > 0 and "w" or "")
end

function CS:LearnSources(recipeID)
    -- QuestieDB loaded on demand knows more
    local questie = self:HasQuestieDB()
    if questie ~= sourcesWithQuestie then
        wipe(sourcesOf)
        sourcesWithQuestie = questie
    end
    local how = sourcesOf[recipeID]
    if how then return how end
    local row = self:LearnRow(recipeID)
    if self.BUILTIN_CLASS and self.BUILTIN_CLASS[recipeID] then
        how = "t"
    else
        -- a recipe learned with another (Goblin Mortar) files under Trainer, where that one is learned
        how = row and row[2]:gsub("l", "t") or ""
        if not how:find("t") and self.BUILTIN_TRAINERS and self.BUILTIN_TRAINERS[recipeID] then how = how .. "t" end
    end
    if row and row[4] > 0 then
        for letter in ItemLetters(self, row[4]):gmatch(".") do
            if not how:find(letter, 1, true) then how = how .. letter end
        end
    end
    sourcesOf[recipeID] = how
    return how
end

-- The Filter menu's Slots, from the crafted item's equip slot
local SLOT_OF = { INVTYPE_HEAD = "Head", INVTYPE_NECK = "Neck", INVTYPE_SHOULDER = "Shoulder", INVTYPE_CLOAK = "Back",
    INVTYPE_CHEST = "Chest", INVTYPE_ROBE = "Chest", INVTYPE_BODY = "Shirt", INVTYPE_TABARD = "Tabard",
    INVTYPE_WRIST = "Wrist", INVTYPE_HAND = "Hands", INVTYPE_WAIST = "Waist", INVTYPE_LEGS = "Legs", INVTYPE_FEET = "Feet",
    INVTYPE_FINGER = "Finger", INVTYPE_TRINKET = "Trinket", INVTYPE_WEAPON = "One-Hand", INVTYPE_WEAPONMAINHAND = "One-Hand",
    INVTYPE_2HWEAPON = "Two-Hand", INVTYPE_WEAPONOFFHAND = "Off Hand", INVTYPE_HOLDABLE = "Off Hand",
    INVTYPE_SHIELD = "Shield", INVTYPE_RANGED = "Ranged", INVTYPE_RANGEDRIGHT = "Ranged", INVTYPE_THROWN = "Ranged",
    INVTYPE_AMMO = "Ammo", INVTYPE_BAG = "Bag", INVTYPE_QUIVER = "Bag" }
CS.SLOT_FILTERS = { "Head", "Neck", "Shoulder", "Back", "Chest", "Shirt", "Tabard", "Wrist", "Hands", "Waist", "Legs",
    "Feet", "Finger", "Trinket", "One-Hand", "Two-Hand", "Off Hand", "Shield", "Ranged", "Ammo", "Bag", "Not equipment" }
local slotCache = {}

-- Requires and Quality, ticked like Sources: a recipe needing a hammer and an anvil shows while either is ticked
CS.QUALITY_FILTERS = { { 0, "Poor" }, { 1, "Common" }, { 2, "Uncommon" }, { 3, "Rare" }, { 4, "Epic" },
    { 5, "Legendary" }, { "none", "Not an item" } }
local needsCache, requireFilters = {}, nil

-- { [tool or station] = true } a recipe needs, or { none = true }, from the client's data a session never changes
function CS:RecipeNeeds(recipeID)
    local hit = needsCache[recipeID]
    if hit then return hit end
    hit = {}
    for _, name in ipairs(self.BUILTIN_REQUIRES and self.BUILTIN_REQUIRES[recipeID] or {}) do hit[name] = true end
    if not next(hit) then hit.none = true end
    needsCache[recipeID] = hit
    return hit
end

-- The Requires menu: Nothing, then each station and each tool any recipe needs, by name
function CS:RequireFilters()
    if requireFilters then return requireFilters end
    local stations, tools, seen = {}, {}, {}
    for _, names in pairs(self.BUILTIN_REQUIRES or {}) do
        for _, name in ipairs(names) do
            if not seen[name] then
                seen[name] = true
                table.insert(self.BUILTIN_STATIONS and self.BUILTIN_STATIONS[name] and stations or tools, name)
            end
        end
    end
    table.sort(stations)
    table.sort(tools)
    requireFilters = { { "none", "Nothing" }, { title = "Stations" } }
    for _, name in ipairs(stations) do requireFilters[#requireFilters + 1] = { name, name } end
    requireFilters[#requireFilters + 1] = { title = "Tools" }
    for _, name in ipairs(tools) do requireFilters[#requireFilters + 1] = { name, name } end
    return requireFilters
end

-- Bought with: [recipe item] = { ["currency:id" or "item:id"] = sources asking it } of what vendors ask besides money,
-- built in, ours and each copy's. Each source's part is kept apart and only a changed one is read again (a copy by its
-- costs table, ours by costsVersion): walking all 645 copies' 10,679 costs took 5-12 ms of a click. A source is
-- swapped whole, so a redraw while it pauses reads each copy's old part or its new one
local boughtWith, boughtWithFor, boughtParts = {}, nil, {}
local function BoughtWithStamp(self)
    return (self.costsVersion or 0) .. ":" .. (self.sourceVersion and self.sourceVersion.shared or 0)
end
local function CostKeys(keys, itemID, c)
    local t = keys[itemID] or {}
    keys[itemID] = t
    for i = 1, #c, 3 do t[(c[i] == "c" and "currency:" or "item:") .. c[i + 1]] = true end
end
local function BookKeys(book)
    local keys = {}
    for itemID, vendors in pairs(book or {}) do
        for _, c in pairs(vendors) do CostKeys(keys, itemID, c) end
    end
    return keys
end
local function SetPart(source, read, keys)
    local old = boughtParts[source]
    for itemID, t in pairs(old and old.keys or {}) do
        local all = boughtWith[itemID]
        for key in pairs(t) do all[key] = all[key] > 1 and all[key] - 1 or nil end
        if not next(all) then boughtWith[itemID] = nil end
    end
    boughtParts[source] = keys and { read = read, keys = keys } or nil
    for itemID, t in pairs(keys or {}) do
        local all = boughtWith[itemID] or {}
        boughtWith[itemID] = all
        for key in pairs(t) do all[key] = (all[key] or 0) + 1 end
    end
end
function BoughtWith(self, pause)
    local stamp = BoughtWithStamp(self)
    if boughtWithFor == stamp then return boughtWith end
    if not boughtParts.builtin then
        -- built in as npc, stack, parts, then the parts' kind, id, count
        local keys = {}
        for itemID, built in pairs(self.BUILTIN_COSTS or {}) do
            local i = 1
            while built[i] do
                local n = built[i + 2]
                CostKeys(keys, itemID, { unpack(built, i + 3, i + 2 + n * 3) })
                i = i + 3 + n * 3
            end
        end
        SetPart("builtin", true, keys)
    end
    local own = boughtParts.own
    if not own or own.read ~= (self.costsVersion or 0) then SetPart("own", self.costsVersion or 0, BookKeys(self.data.costs)) end
    local copies, list, n = self:Copies(), {}, 0
    -- listed first: a copy may arrive or go while this pauses
    for install in pairs(copies) do list[#list + 1] = install end
    for _, install in ipairs(list) do
        local peer, part = copies[install], boughtParts["copy:" .. install]
        if peer and (not part or part.read ~= peer.costs) then
            SetPart("copy:" .. install, peer.costs, peer.costs and BookKeys(peer.costs) or {})
            n = n + 1
            if pause and n % 8 == 0 then
                pause()
                -- costs changed meanwhile, and a click may have read them: start over, or older ones would go back in
                if BoughtWithStamp(self) ~= stamp then return BoughtWith(self, pause) end
            end
        end
    end
    for source in pairs(boughtParts) do
        local install = source:match("^copy:(.+)$")
        if install and not copies[install] then SetPart(source) end
    end
    boughtWithFor = stamp
    return boughtWith
end

-- The same read ahead, a few copies at a time: the Filter menu's first filling read them all, 27 ms. Tokens no name is
-- built in for load now, as the menu is filled once as it opens
function CS:ReadBoughtWith(pause)
    for _, keys in pairs(BoughtWith(self, pause)) do
        for key in pairs(keys) do
            local id = tonumber(key:match("^item:(%d+)$"))
            if id and not Baked(self, id) and C_Item.GetItemInfoInstant(id) then self:LoadItem(id, true) end
        end
    end
end

-- { [currency or token] = true } a recipe's recipe item costs, or { none = true }
local NO_COST = { none = true }
local function CostsOf(self, costs, recipeID)
    local row = self:LearnRow(recipeID)
    return row and row[4] > 0 and costs[row[4]] or NO_COST
end
function CS:RecipeBoughtWith(recipeID)
    return CostsOf(self, BoughtWith(self), recipeID)
end

-- The Bought with menu: No special currency, then each currency and token by name; names load as the menu opens again
function CS:BoughtWithFilters()
    local list, seen = {}, {}
    for _, keys in pairs(BoughtWith(self)) do
        for key in pairs(keys) do
            if not seen[key] then
                seen[key] = true
                local kind, id = key:match("^(%a+):(%d+)$")
                id = tonumber(id)
                local name
                if kind == "currency" then
                    local ok, info = pcall(C_CurrencyInfo.GetCurrencyInfo, id)
                    name = ok and type(info) == "table" and info.name or ("Currency " .. id)
                else
                    name = self:ItemName(id) or self:QuestieItemName(id)
                    -- a recorded token the built-in names lack: asked for, so the menu names it next time
                    if not name then self:LoadItem(id) end
                    name = name or ("Item " .. id)
                end
                list[#list + 1] = { key, name }
            end
        end
    end
    table.sort(list, function(a, b) return a[2] < b[2] end)
    table.insert(list, 1, { "none", "No special currency" })
    return list
end

-- Known, or your rank reaches what learning it asks: a recipe on the profession you have
function CS:CanLearnNow(recipeID)
    local rec, me = self.recipes[recipeID], self.CharKey()
    local rank = rec and self:SkillOf(me, rec.p)
    return rank ~= nil and self:WhoKnows(recipeID) ~= "me" and rank >= self:SkillRange(recipeID)
        and self:LevelReached(me, recipeID) ~= false
end

-- The character level a recipe asks for: poisons ask none of the skill, only the rogue's level
function CS:LevelNeeded(recipeID)
    return self.BUILTIN_POISON_LEVELS and self.BUILTIN_POISON_LEVELS[recipeID]
end

-- Whether a character's level reaches what the recipe asks; nil for an alt whose level isn't recorded yet
function CS:LevelReached(char, recipeID)
    local need = self:LevelNeeded(recipeID)
    if not need then return true end
    local level = char == self.CharKey() and UnitLevel("player") or self.data.levels[char]
    if not level then return nil end
    return level >= need
end

-- A faction standing the recipe asks for, at its vendor or trainer
function CS:NeedsReputation(recipeID)
    local row = self:LearnRow(recipeID)
    return row ~= nil and row[10] ~= nil and #row[10] > 0
end

-- A faction this character's side can hold: a recipe sold on both sides asks each side's own (the Supply factions)
function CS:ForMyFaction(factionID)
    return self.ForMe(self.BUILTIN_FACTION_SIDE and self.BUILTIN_FACTION_SIDE[factionID] or 0, self.PlayerFaction())
end

local function Hides(hidden, shown)
    for key in pairs(shown) do
        if not hidden[key] then return false end
    end
    return true
end

function CS:RecipeSlot(recipeID)
    local rec = self.recipes[recipeID]
    local item = rec and rec.o
    if not item then return "Not equipment" end
    local slot = slotCache[item]
    if not slot then
        local loc = C_Item.GetItemInfoInstant and select(4, C_Item.GetItemInfoInstant(item))
        slot = SLOT_OF[loc or ""] or "Not equipment"
        slotCache[item] = slot
    end
    return slot
end

-- Whether bags and bank hold every required reagent; optional reagents never block a craft
local NOTHING = {}
local function Makeable(rec, bags, bank)
    if not rec or not rec.r then return false end
    for _, r in ipairs(rec.r) do
        local id = r[1]
        if not r[3] and (bags[id] or 0) + (bank[id] or 0) < r[2] then return false end
    end
    return true
end

-- This character's counts, as ItemCounts reads them, without its alts list: every listed recipe asks on each redraw
local function Held(self)
    local mine = self.data.items[self.CharKey()]
    return mine and mine.bags or NOTHING, mine and mine.bank or NOTHING
end

function CS:HasMaterials(recipeID)
    return Makeable(self.recipes[recipeID], Held(self))
end

-- The browser's Filter menu as a test of one recipe: each ticked filter must hold for it to be listed; sources and slots
-- hold the unticked entries. Made once a list, so what every recipe asks alike is read once
function CS:FilterTest()
    local filters, recipes, me = self.data.settings.filters, self.recipes, self.CharKey()
    local bags, bank = Held(self)
    local hidden = filters.sources and next(filters.sources) and filters.sources
    local costs = filters.bought and BoughtWith(self)
    return function(recipeID)
        local rec = recipes[recipeID]
        if not rec then return false end
        if filters.mine and not self:SkillOf(me, rec.p) then return false end
        if filters.skillUp and not self.SKILL_ATLAS[self:Difficulty(recipeID) or ""] then return false end
        if filters.known and self:WhoKnows(recipeID) ~= "me" then return false end
        if filters.unknown and self:WhoKnows(recipeID) == "me" then return false end
        if filters.learnable and not self:CanLearnNow(recipeID) then return false end
        if filters.reputation and not self:NeedsReputation(recipeID) then return false end
        if filters.materials and not Makeable(rec, bags, bank) then return false end
        if hidden then
            local how, any = self:LearnSources(recipeID), false
            if how == "" then any = not hidden.none end
            for i = 1, #how do
                if not hidden[how:sub(i, i)] then any = true end
            end
            if not any then return false end
        end
        if filters.slots and filters.slots[self:RecipeSlot(recipeID)] then return false end
        if filters.requires and Hides(filters.requires, self:RecipeNeeds(recipeID)) then return false end
        if costs and Hides(filters.bought, CostsOf(self, costs, recipeID)) then return false end
        if filters.quality then
            local quality = rec.o and self:ItemQuality(rec.o)
            if rec.o and not quality then self.filterUnsure = true end
            if filters.quality[quality or "none"] then return false end
        end
        return true
    end
end

-- What the Filter menu's answers read besides the recipe, for lists kept filtered. An item quality the client hadn't
-- loaded sets filterUnsure, so that list isn't kept
local stampParts = {}
function CS:FilterStamp()
    local filters = self.data.settings.filters
    local parts = stampParts
    wipe(parts)
    for name, on in pairs(filters) do
        if on == true then
            parts[#parts + 1] = name
        elseif type(on) == "table" then
            for key, v in pairs(on) do
                if v then parts[#parts + 1] = name .. "." .. tostring(key) end
            end
        end
    end
    table.sort(parts)
    -- the shared counts move with each arrival, the bags with most loot: only the filters that read them follow
    local me = self.CharKey()
    parts[#parts + 1] = table.concat({ self.visVersion or 0, tostring(self.data.skills[me]), UnitLevel("player") or 0,
        filters.bought and BoughtWithStamp(self) or "", filters.materials and self.bagsVersion or "", filters.sources and tostring(self:HasQuestieDB()) or "",
        self.indexVersion or 0 }, ":")
    return table.concat(parts, "|")
end

function CS:AnyFilter()
    for _, on in pairs(self.data.settings.filters) do
        if on == true or (type(on) == "table" and next(on)) then return true end
    end
    return false
end

-- The recipes of a list this character can get: known first, then alts, then by profession and name
-- Kept per list until visibility changes: a redraw asks for the same items' recipes again and again. Callers only read
-- the lists they get
local obtainableCache = {}
local Sorted

local function Obtainable(self, list)
    if not list then return nil end
    if not StillVisible(self, obtainableState) then wipe(obtainableCache) end
    local hit = obtainableCache[list]
    if hit == nil then
        hit = Sorted(self, list) or false
        obtainableCache[list] = hit
    end
    return hit or nil
end

-- Each list by profession and name, kept until the index changes: sorted again after every visibility change, all
-- reagents' lists took 26 ms of one frame. Equal names go by recipe ID, so their order no longer varies
local byName, byNameFor = {}, nil
local function ByName(self, list)
    if byNameFor ~= self.indexVersion then wipe(byName) byNameFor = self.indexVersion end
    local sorted = byName[list]
    if sorted then return sorted end
    sorted = {}
    for i = 1, #list do sorted[i] = list[i] end
    local recipes = self.recipes
    table.sort(sorted, function(a, b)
        local A, B = recipes[a], recipes[b]
        local pa, pb = A and A.p or "", B and B.p or ""
        if pa ~= pb then return pa < pb end
        local na, nb = A and A.n or "", B and B.n or ""
        if na ~= nb then return na < nb end
        return a < b
    end)
    byName[list] = sorted
    return sorted
end

function Sorted(self, list)
    local out, alts, others = {}, nil, nil
    local sorted = ByName(self, list)
    for i = 1, #sorted do
        local id = sorted[i]
        local who = self:WhoKnows(id)
        if self:Shown(id, who) then
            if who == "me" then
                out[#out + 1] = id
            elseif who == "alt" then
                alts = alts or {}
                alts[#alts + 1] = id
            else
                others = others or {}
                others[#others + 1] = id
            end
        end
    end
    for i = 1, alts and #alts or 0 do out[#out + 1] = alts[i] end
    for i = 1, others and #others or 0 do out[#out + 1] = others[i] end
    if #out == 0 then return nil end
    return out
end

function CS:GetUses(itemID)
    return Obtainable(self, self.usedIn[itemID])
end

function CS:GetMakers(itemID)
    return Obtainable(self, self.madeBy[itemID])
end

-- The recipes a recipe item (pattern, plans, schematic...) teaches that this character can get
function CS:GetTaught(itemID)
    return Obtainable(self, self.recipeItems[itemID])
end

-- The recipe to learn from a trainer instead of from this recipe item, or nil: a trainer was seen teaching it, no other
-- way is known, and nothing says where the item comes from (Pattern: Black Slippers)
function CS:TrainerInstead(itemID)
    local taught = self.recipeItems[itemID]
    if not taught then return nil end
    for _, recipeID in ipairs(taught) do
        local row = self:LearnRow(recipeID)
        -- the list alone is no proof: it guesses "trainer" for poisons, and Deadly Poison V's handbook is a raid drop
        local seen = self.BUILTIN_TRAINERS and self.BUILTIN_TRAINERS[recipeID] or Recorded(self)[recipeID]
        if not (seen and row and row[2] == "t") then return nil end
    end
    local have, alts = self:ItemCounts(itemID)
    if have > 0 or #alts > 0 or self.data.sources[itemID] or self.BUILTIN_AH and self.BUILTIN_AH[itemID]
        or self:GetItemSources(itemID) or next(self:VendorPrices(itemID)) or self:GetVendors(itemID)
        -- until the loot counts are added up, as having a source: the search shows it, and asks again after
        or self:SumsPending() or self:GetDropRates(itemID) or self:GetGatherRates(itemID) or #(self:SeenQuests(itemID) or {}) > 0 then
        return nil
    end
    return taught[1]
end

function CS.ReagentQty(rec, itemID)
    for _, r in ipairs(rec.r or {}) do
        if r[1] == itemID then return r[2], r[3] end
    end
end

function CS.ItemIDFromText(text)
    if not text or text == "" then return nil end
    local id = text:match("item:(%d+)")
    if id then return tonumber(id) end
    if text:match("^%d+$") then return tonumber(text) end
    return nil
end

-- Each search's name matches, kept for its text until the recipes change; a name learned since rechecks only its own
-- entries (keysOf[item], else the item). Typing on narrows the last matches, as a longer text matches fewer names
local one, NO_KEYS = {}, {}
local function Matches(self, memo, text, pool, Has, keysOf)
    local vis = self.visVersion or 0
    if memo.vis ~= vis then memo.text = nil end
    if memo.text and memo.epoch ~= nameEpoch then
        local set, changed = memo.set, false
        for i = memo.epoch + 1, nameEpoch do
            local item = named[i]
            one[1] = pool[item] ~= nil and item or nil
            for _, id in ipairs(keysOf and (keysOf[item] or NO_KEYS) or one) do
                local has = pool[id] ~= nil and Has(id, memo.text) and true or nil
                if has ~= set[id] then set[id], changed = has, true end
            end
        end
        if changed then
            local ids = {}
            for id in pairs(set) do ids[#ids + 1] = id end
            memo.ids = ids
        end
        memo.epoch = nameEpoch
    end
    if memo.text == text then return memo.ids end
    local ids, set = {}, {}
    if memo.text and text:find(memo.text, 1, true) then
        for _, id in ipairs(memo.ids) do
            if Has(id, text) then ids[#ids + 1], set[id] = id, true end
        end
    else
        for id in pairs(pool) do
            if Has(id, text) then ids[#ids + 1], set[id] = id, true end
        end
    end
    memo.text, memo.ids, memo.set, memo.epoch, memo.vis = text, ids, set, nameEpoch, vis
    return ids
end

-- An item's lower-case name holds text; the kept name first, as thousands are read a search
local function ItemHas(self, itemID, text)
    local l = Lower(itemID, nameCache[itemID] or self:ItemName(itemID, true))
    return l ~= nil and l:find(text, 1, true) ~= nil
end

-- The names every search looks at, read ahead a few a frame: the session's first search read some 4,500, 12 ms.
-- A look at the clock every 32, as each name takes microseconds
function CS:WarmNames(pause)
    local ids = {}
    for _, pool in ipairs({ self.usedIn, self.recipeItems or {}, self.madeBy }) do
        for itemID in pairs(pool) do ids[#ids + 1] = itemID end
    end
    for i, itemID in ipairs(ids) do
        Lower(itemID, nameCache[itemID] or self:ItemName(itemID, true))
        if i % 32 == 0 then pause() end
    end
end

-- Recipes whose name or crafted item matches, as the reagent search does for reagents
local recipeMemo = {}
function CS:SearchRecipesByName(text)
    text = text:lower()
    local recipes = self.recipes
    local ids = Matches(self, recipeMemo, text, recipes, function(recipeID, t)
        local rec = recipes[recipeID]
        local name = Lower(-recipeID, rec.n)
        return (name and name:find(t, 1, true)) or (rec.o and ItemHas(self, rec.o, t))
    end, self.madeBy)
    local hits = {}
    for _, recipeID in ipairs(ids) do
        if self:Shown(recipeID) then hits[#hits + 1] = recipeID end
    end
    -- unsorted: the list sorts its sections itself
    return hits
end

-- Skill ---------------------------------------------------------------------

-- The skill to learn a recipe and where it turns yellow, green and grey, as the profession window colours it
function CS:SkillRange(recipeID)
    local row = self:LearnRow(recipeID)
    local learn = row and row[1] or 0
    local k = self.BUILTIN_SKILL and self.BUILTIN_SKILL[recipeID]
    if not k then return learn end
    return learn, k[1], math.floor((k[1] + k[2]) / 2), k[2]
end

-- A character's rank in a profession, or nil without the profession
function CS:SkillOf(char, prof)
    local s = self.data.skills[char]
    return s and s[prof]
end

-- "learn" (skill too low), "orange", "yellow", "green" or "grey", and the rank; nil without the profession. Kept with the
-- rank it was read for, which alone moves it: the Has skill up filter asks for every listed recipe on each redraw
local stepOf, stepAt = {}, {}
function CS:Difficulty(recipeID, char)
    local rec = self.recipes[recipeID]
    local rank = rec and self:SkillOf(char or self.CharKey(), rec.p)
    if not rank then return nil end
    if stepAt[recipeID] ~= rank then
        stepOf[recipeID], stepAt[recipeID] = self.SkillStep(rank, self:SkillRange(recipeID)), rank
    end
    return stepOf[recipeID], rank
end

-- Where a rank stands against skill levels: "learn" below the first, then orange to grey; nil when only the first
-- is known
function CS.SkillStep(rank, learn, yellow, green, grey)
    if rank < learn then return "learn" end
    if not yellow then return nil end
    if rank >= grey then return "grey" end
    if rank >= green then return "green" end
    if rank >= yellow then return "yellow" end
    return "orange"
end

-- Skill to gather a node, then where it turns yellow, green and grey when published
function CS:NodeSkill(objectID)
    local s = self.BUILTIN_NODE_SKILL and self.BUILTIN_NODE_SKILL[objectID]
    if s then return s[1], s[2], s[3], s[4] end
end

-- A fishing zone's skill by the zone's name: { base, areaID, base, ... } with the areas in it that differ
local fishByName, fishByPlace
function CS:FishSkill(zone)
    if not fishByName then
        fishByName = {}
        for uiMap, t in pairs(self.BUILTIN_FISH_SKILL or {}) do
            local info = C_Map.GetMapInfo(uiMap)
            if info and info.name then fishByName[info.name] = t end
        end
    end
    if fishByName[zone] then return fishByName[zone] end
    -- dungeons and Dalaran have no map; a dungeon's two names can differ by "The"
    if not fishByPlace then
        if not C_Map.GetAreaInfo(1) then return nil end
        fishByPlace = {}
        for area, base in pairs(self.BUILTIN_FISH_AREAS or {}) do
            local name = C_Map.GetAreaInfo(area)
            if name then fishByPlace[CS.PlaceKey(name)] = { base } end
        end
    end
    return fishByPlace[CS.PlaceKey(zone)]
end

-- Skill where fish start biting (1 at least) and where they stop getting away (cmangos-classic GameObject.cpp)
function CS.FishCatch(base)
    return math.max(base, 1), base + 95
end

-- The same for a corpse of a level; skill-ups count from 0 under level 10 (cmangos-classic Spell.cpp, Player.cpp)
function CS.CorpseSkill(level)
    local red = level < 10 and 0 or level < 20 and (level - 10) * 10 or level * 5
    return math.max(red, 1), red + 25, red + 50, red + 100
end

-- A search hit's recipes that pass the Filter menu, and whether this character has the profession of one
local function Kept(self, list, passes, me)
    if not list then return nil end
    local kept, mine = {}, false
    for _, id in ipairs(list) do
        if not passes or passes(id) then
            kept[#kept + 1] = id
            mine = mine or self:SkillOf(me, self.recipes[id].p) ~= nil
        end
    end
    return #kept > 0 and kept or nil, mine
end

-- Hits of this character's professions first, then by name
local function SortHits(hits, names, mine)
    table.sort(hits, function(a, b)
        if mine[a] ~= mine[b] then return mine[a] end
        return names[a] < names[b]
    end)
end

-- Reagent itemIDs whose name contains the search text and that this character can use
local reagentMemo = {}
function CS:SearchReagentsByName(text)
    text = text:lower()
    local hits, names, uses, mine = {}, {}, {}, {}
    local passes, me = self:AnyFilter() and self:FilterTest(), self.CharKey()
    local ids = Matches(self, reagentMemo, text, self.usedIn, function(itemID, t) return ItemHas(self, itemID, t) end)
    for _, itemID in ipairs(ids) do
        local list, ours = Kept(self, self:GetUses(itemID), passes, me)
        if list then
            hits[#hits + 1] = itemID
            names[itemID], uses[itemID], mine[itemID] = nameCache[itemID] or self:ItemName(itemID, true), #list, ours
        end
    end
    SortHits(hits, names, mine)
    return hits, uses
end

-- Recipe items (patterns, plans, schematics...) whose name contains the search text: itemIDs, and the profession each
-- teaches for
local recipeItemMemo = {}
function CS:SearchRecipeItemsByName(text)
    text = text:lower()
    local hits, names, profs, mine = {}, {}, {}, {}
    local passes, me = self:AnyFilter() and self:FilterTest(), self.CharKey()
    local ids = Matches(self, recipeItemMemo, text, self.recipeItems, function(itemID, t) return ItemHas(self, itemID, t) end)
    for _, itemID in ipairs(ids) do
        local taught, ours = Kept(self, self:GetTaught(itemID), passes, me)
        if taught and not self:TrainerInstead(itemID) then
            hits[#hits + 1] = itemID
            names[itemID], profs[itemID], mine[itemID] = nameCache[itemID] or self:ItemName(itemID, true),
                self.recipes[taught[1]].p, ours
        end
    end
    SortHits(hits, names, mine)
    return hits, profs
end
