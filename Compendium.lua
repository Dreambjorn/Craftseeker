-- Craftseeker: the reagent compendium's index, which zones each reagent comes from and how
local _, CS = ...
local private = CS.private
local ServesMe, MapName = private.ServesMe, private.MapName

-- Compendium sections, alphabetical with Other last: { trade goods subclass or nil, title, item IDs placed there by hand }
CS.REAGENT_TYPES = {
    -- each "Blueprint:" camp station recipe (Master Forge, Loom...) needs one of these boss drops
    { nil, "Camping items", { 273125, 273127, 273128, 273129, 273130, 273131 } },
    { nil, "Class reagents" },
    { 5, "Cloth" },
    { 8, "Cooking ingredients", { 2678, 2692, 3713, 5051, 6358, 6359, 6522, 13422, 13755, 13890, 13893, 17194,
        251524 } },
    { nil, "Crafted items" },
    { 10, "Elemental", { 11382, 17010, 17011 } },
    { 12, "Enchanting materials" },
    { nil, "Fangs, claws and glands", { 1288, 1475, 4402, 5635, 5637, 8146, 18512, 19441, 255645 } },
    { nil, "Food and drink", { 9260 } },
    { 9, "Herbs", { 11040, 252948 } },
    { 6, "Leather and hides", { 4096, 4589, 7072 } },
    { 7, "Ore, stone and gems", { 774, 818, 1206, 1210, 1529, 1705, 3864, 4611, 5498, 5500, 7909, 7910, 7971, 11184,
        11185, 11186, 11188, 11754, 12361, 12363, 12364, 12799, 12800, 13926, 19774, 248819, 248820 } },
    { 1, "Parts" },
    { 11, "Trade goods" },
    { nil, "Trade supplies", { 2324, 2325, 2604, 2605, 2880, 3371, 3372, 3466, 4340, 4341, 4342, 4470, 6260, 6261,
        6370, 6371, 6530, 8925, 9210, 9262, 10290, 10648, 11291, 13423, 18240, 18256, 18567, 249409, 249410, 249430,
        249431, 272941 } },
    { nil, "Other" },
}
local TYPE_OF, PLACED, SECTION = {}, {}, {}
for i, t in ipairs(CS.REAGENT_TYPES) do
    if t[1] then TYPE_OF[t[1]] = i end
    for _, id in ipairs(t[3] or {}) do PLACED[id] = i end
    SECTION[t[2]] = i
end

-- What disenchanting gives: { quality, lowest item level, highest (99 = and up), true when only now and then }.
-- Item level tiers are Forever's ItemDisenchantLoot; which material each tier gives is the classic loot table
CS.DISENCHANT_RULES = {
    [10938] = { { 2, 5, 15 } }, [10939] = { { 2, 16, 20 } }, [10940] = { { 2, 5, 25 } },
    [10978] = { { 3, 21, 25 }, { 2, 16, 25, true } }, [10998] = { { 2, 21, 25 } }, [11082] = { { 2, 26, 30 } },
    [11083] = { { 2, 26, 35 } }, [11084] = { { 3, 26, 30 }, { 2, 26, 30, true } }, [11134] = { { 2, 31, 35 } },
    [11135] = { { 2, 36, 40 } }, [11137] = { { 2, 36, 45 } }, [11138] = { { 3, 31, 35 }, { 2, 31, 35, true } },
    [11139] = { { 3, 36, 40 }, { 2, 36, 40, true } }, [11174] = { { 2, 41, 45 } }, [11175] = { { 2, 46, 50 } },
    [11176] = { { 2, 46, 55 } }, [11177] = { { 3, 41, 45 }, { 4, 40, 45 }, { 2, 41, 45, true } },
    [11178] = { { 3, 46, 50 }, { 4, 46, 50 }, { 2, 46, 50, true } },
    [14343] = { { 3, 51, 55 }, { 4, 51, 55 }, { 2, 51, 55, true } }, [14344] = { { 3, 56, 99 }, { 2, 56, 99, true } },
    [16202] = { { 2, 51, 55 } }, [16203] = { { 2, 56, 99 } }, [16204] = { { 2, 56, 99 } }, [20725] = { { 4, 56, 99 } },
}
CS.DISENCHANTED = CS.DISENCHANT_RULES

-- Forever's ItemDisenchantLoot: { quality, lowest item level, highest }; each is one loot table for weapons and
-- one for armor, so items of a tier share their chances
CS.DISENCHANT_TIERS = {}
for quality = 2, 4 do
    for _, band in ipairs({ { 5, 15 }, { 16, 20 }, { 21, 25 }, { 26, 30 }, { 31, 35 }, { 36, 40 }, { 41, 45 }, { 46, 50 },
        { 51, 55 }, { 56, 60 }, { 61, 99 } }) do
        -- epics start at 40-45
        if quality < 4 or band[1] >= 41 then
            CS.DISENCHANT_TIERS[#CS.DISENCHANT_TIERS + 1] = { quality, quality == 4 and band[1] == 41 and 40 or band[1], band[2] }
        end
    end
end

-- Built-in quality and item level of gear the client hasn't cached: asking the server for each disenchanted item at
-- once, after a relog, fired hundreds of item events that many other addons handle too
function CS:BakedGear(itemID)
    local text = self.BUILTIN_GEAR and self.BUILTIN_GEAR[math.floor(itemID / 1000)]
    local at = text and text:find("," .. itemID .. ":", 1, true)
    if not at then return nil end
    local quality, level = text:match("^(%d)(%d+)", at + #tostring(itemID) + 2)
    return tonumber(quality), tonumber(level)
end

-- The tier an item disenchants by, and whether it is a weapon (2) or armor (4); nil for anything else, and until the
-- client has the item. Kept once known (false for none): a gear page's redraw asked it of every disenchanted item
local tierOf, tierClass, poolsFor = {}, {}, nil
function CS:DisenchantTier(itemID)
    local known = tierOf[itemID]
    if known ~= nil then return known or nil, tierClass[itemID] end
    local class, tier, quality, level = select(6, C_Item.GetItemInfoInstant(itemID)), false, nil, nil
    if (class == 2 or class == 4) and not C_Item.IsItemDataCachedByID(itemID) then
        quality, level = self:BakedGear(itemID)
    end
    if not level then
        quality, level = select(3, C_Item.GetItemInfo(itemID))
        if not level then return nil end
    end
    if class == 2 or class == 4 then
        for _, t in ipairs(self.DISENCHANT_TIERS) do
            if t[1] == quality and level >= t[2] and level <= t[3] then
                tier = t
                break
            end
        end
    end
    tierOf[itemID], tierClass[itemID] = tier, tier and class or nil
    return tier or nil, tierClass[itemID]
end

-- Reads an item's tier ahead only when that asks the server nothing: the warm-up's, as a gear page's first draw read
-- every disenchanted item's, 14 ms
function CS:WarmDisenchantTier(itemID)
    if tierOf[itemID] ~= nil then return end
    local class = select(6, C_Item.GetItemInfoInstant(itemID))
    if C_Item.IsItemDataCachedByID(itemID) or (class == 2 or class == 4) and self:BakedGear(itemID) then
        self:DisenchantTier(itemID)
    end
end

-- The same, and nothing for gear the game's data says can't be disenchanted
function CS:CanDisenchant(itemID)
    local tier, class = self:DisenchantTier(itemID)
    local no = self.BUILTIN_NO_DISENCHANT
    if tier and not (no and no:find("," .. itemID .. ",", 1, true)) then return tier, class end
end

-- Whether to show what it disenchants into: also for gear the client still loads, which may turn out not to
function CS:MayDisenchant(itemID)
    return self:CanDisenchant(itemID) ~= nil or (self.IsGear(itemID) and self:ItemPending(itemID))
end

-- Every counted disenchant added up by tier and class: { { tier, class, k, own, items }, ... }, and the items of no
-- known tier. While the client loads an item its tier isn't known, so the last answer stands, nil at first. Kept
-- for the disenchants read once every item's tier is known
local lastPools, lastLoose
function CS:DisenchantPools()
    local all, version = self:Disenchants()
    if poolsFor == version then return lastPools, lastLoose end
    local byKey, pools, loose, waiting, unknown = {}, {}, {}, false, false
    for id, t in pairs(all) do
        local tier, class = self:DisenchantTier(id)
        unknown = unknown or tierOf[id] == nil
        if tier then
            byKey[tier] = byKey[tier] or {}
            local p = byKey[tier][class]
            if not p then
                p = { tier = tier, class = class, k = 0, own = 0, items = {} }
                byKey[tier][class] = p
                pools[#pools + 1] = p
            end
            p.k, p.own = p.k + t.k, p.own + t.own
            for material, times in pairs(t.items) do p.items[material] = (p.items[material] or 0) + times end
        elseif self.IsGear(id) and self:ItemPending(id) then
            waiting = true
        else
            loose[id] = t
        end
    end
    if not waiting then lastPools, lastLoose = pools, loose end
    poolsFor = not (waiting or unknown) and version or nil
    return lastPools, lastLoose
end

-- The headless tests make items up and change them
function CS:ForgetDisenchantTiers()
    wipe(tierOf)
    wipe(tierClass)
    poolsFor = nil
end

-- The object a fishing catch is looted from: QuestieDB lists fish caught where it has no zone as its drops
CS.FISHING_BOBBER = 35591

-- Reagents a class ability makes: { spell, class }. Forever's Drain Soul (1284382) gives a warlock a Soul Shard
CS.ABILITY_SOURCES = { [6265] = { 1284382, "Warlock" } }

-- The compendium section an item goes in: placed by hand, else from its class, which the client always has
-- An item's class never changes: one client lookup per item a session. Only the class is kept; the section also
-- reads which items recipes make, which can grow
local classOf = {}
CS.itemClasses = classOf -- the headless tests swap item classes and start it over
function CS:ReagentType(itemID)
    if PLACED[itemID] then return PLACED[itemID] end
    local c = classOf[itemID]
    if not c then
        local _, _, _, _, _, classID, subclassID = C_Item.GetItemInfoInstant(itemID)
        c = { classID, subclassID }
        if classID then classOf[itemID] = c end
    end
    local classID, subclassID = c[1], c[2]
    if classID == 7 and TYPE_OF[subclassID] then return TYPE_OF[subclassID] end
    -- made by a recipe: potions, bombs and gear other recipes use
    if self.madeBy[itemID] then return SECTION["Crafted items"] end
    if classID == 0 and subclassID == 5 then return SECTION["Food and drink"] end
    -- class 5 is reagents (Ankh); 15/1 is the misc reagents class spells and poisons use
    if classID == 5 or (classID == 15 and subclassID == 1) then return SECTION["Class reagents"] end
    return SECTION.Other
end

local MAX_DROPPERS = 300   -- creatures read per item: cloth drops from thousands, and their zones repeat
local SURE_MISS = 100      -- corpses without the item that rule a listed creature's zone out; fewer miss a rare drop
local PROGRESS_EVERY = 0.5 -- seconds between progress calls
local REBUILD_AFTER = 300  -- seconds a finished index serves before new counts may rebuild it
local QUIET_MS = 2         -- of a frame at most, while the index before it still serves
local AHEAD_MS = 1         -- of a frame at most, for the first index while the window is closed: 4 took 20 fps for 14 s
local AREAS_WAIT = 5       -- seconds at most for the area names, which come a few thousand a frame
local COPIES_WAIT = 30     -- seconds a build waits at most for the compact copies, which arrivals may keep restarting

local index, building, builtAt, stale = nil, nil, -REBUILD_AFTER, false

-- Sources spell some zones differently (ZoneKey): the first spelling met stands for all
local spelling = {}
local listedAs = {} -- the same by name, false for no zone, for one build: it meets a hundred names again and again

-- A zone as every list spells it, or false for none: a creature only known to be somewhere on a continent, or in some
-- crypt, is in no zone
function CS.ListedZone(zone)
    if zone == "" or CS.IsNoZone(zone) then return false end
    local key = CS.ZoneKey(zone)
    spelling[key] = spelling[key] or zone
    return spelling[key]
end

-- any: every way met, with a zone or not, so a source whose zone is unknown still counts
local function Note(ways, zones, how, any)
    any[how] = true
    for _, zone in ipairs(zones or {}) do
        local as = listedAs[zone]
        if as == nil then
            as = CS.ListedZone(zone)
            listedAs[zone] = as
        end
        if as then
            local at = ways[as]
            if not at then
                at = {}
                ways[as] = at
            end
            at[how] = true
        end
    end
end

-- The index is built inside a coroutine that pauses whenever a frame's share of time is used, even mid-item
local sliceUntil = 0
local function Pause()
    if debugprofilestop() > sliceUntil then coroutine.yield() end
end

-- Many reagents share droppers (humanoids drop all the cloth) and nodes: each one's zones are read once a build
local npcZones, nodeZones = {}, {}

-- Every zone a creature is known in: players' first, then the game data's
function CS:CreatureZones(npc)
    local zones = self:GetPlaces(npc)
    if #zones == 0 then zones = self:NpcZones(npc) or {} end
    return self.JoinZones(self:SeenNpcZones(npc), zones)
end

local function NpcZones(npc)
    local hit = npcZones[npc]
    if hit then return hit end
    hit = CS:CreatureZones(npc)
    npcZones[npc] = hit
    CS:SeenNpcLevels(npc) -- read ahead for the pages' level sort and switch, or the first page to ask reads them all
    return hit
end

local function NodeZones(id)
    local hit = nodeZones[id]
    if hit then return hit end
    local _, qzones = CS:ObjectInfo(id)
    hit = CS.JoinZones(CS:SeenObjectZones(id), CS:NodeZones(id), qzones)
    nodeZones[id] = hit
    return hit
end

-- The share of finds at the low end of an item's creature levels that counts as strays: one mislabelled record must
-- not make a leather look like a low-level one
local STRAY = 0.05

-- The lowest creature level from { { level, finds }, ... } past the strays
local function SureLow(list)
    local total, below = 0, 0
    for _, e in ipairs(list) do total = total + e[2] end
    table.sort(list, function(a, b) return a[1] < b[1] end)
    for _, e in ipairs(list) do
        below = below + e[2]
        if below > total * STRAY then return e[1] end
    end
    return list[1] and list[1][1]
end

local DUMMIES = CS.DUMMIES

-- Skinned creatures repeat across reagents: each one's level is read once a build (false for none)
local npcLevels = {}
local function LowLevel(npc)
    local hit = npcLevels[npc]
    if hit == nil then
        hit = not DUMMIES[npc] and CS.LevelRange(CS:NpcLevel(npc)) or false
        npcLevels[npc] = hit
    end
    return hit or nil
end

-- The least skill each profession that gets an item needs: { [profession] = skill, or false where none is known }.
-- Herb and ore nodes by their own skill, corpses by the skinning skill of the lowest level that gave it, fishing by
-- the zone's, recipes and devices by theirs; disenchanting and class abilities take none. Cultivation for tauren only
local function ItemProfs(itemID, rates, ids, fish, tauren)
    local profs, corpses = {}, {}
    local function Add(prof, skill)
        local had = profs[prof]
        if skill and (not had or skill < had) then
            profs[prof] = skill
        elseif had == nil then
            profs[prof] = false
        end
    end
    local function Node(id, prof)
        if prof == "Mining" or prof == "Herbalism" then
            Add(prof, (CS:NodeSkill(id)))
        elseif prof == "Fishing" or (prof == "Cultivation" and tauren) then
            Add(prof)
        end
    end
    for _, g in ipairs(rates or {}) do
        if g.kind == "g" then
            Node(g.id, g.p)
        elseif g.kind == "k" and g.p ~= "Cultivation" then
            local p, level = g.p or "Skinning", LowLevel(g.id)
            corpses[p] = corpses[p] or {}
            if level then table.insert(corpses[p], { level, g.drops }) end
        elseif g.kind == "e" then
            Add("Enchanting")
        end
        Pause()
    end
    for p, list in pairs(corpses) do
        local low = SureLow(list)
        Add(p, low and CS.CorpseSkill(low))
    end
    for _, id in ipairs(ids.objects) do Node(id, id == CS.FISHING_BOBBER and "Fishing" or CS:NodeProf(id)) end
    for _, z in ipairs(fish) do
        local base = CS:FishSkill(z.zone)
        Add("Fishing", base and (CS.FishCatch(base[1])))
    end
    for _, id in ipairs(CS:GetMakers(itemID) or {}) do
        local learn = CS:SkillRange(id)
        Add(CS.recipes[id].p or "?", learn > 0 and learn or nil)
    end
    local d = CS.BUILTIN_DEVICES and CS.BUILTIN_DEVICES[itemID] or {}
    for i = 1, #d, 7 do
        if d[i + 3] > 0 then Add(d[i + 2], d[i + 3]) end
    end
    if CS.DISENCHANT_RULES[itemID] then Add("Enchanting") end
    if CS.ABILITY_SOURCES[itemID] then Add(CS.ABILITY_SOURCES[itemID][2]) end
    return profs
end

-- Every zone an item comes from, and how: { [zone] = { [way] = true } }; ways are professions, "Drops", "Fishing",
-- "Vendors", "Quest rewards" and "Chests". Also every way met, zones or not: crafting, disenchanting, containers and
-- class abilities have none. Then the skill each profession that gets it needs (ItemProfs)
local function ItemWays(itemID)
    local ways, any, tauren = {}, {}, select(2, UnitRace("player")) == "Tauren"
    if CS:GetMakers(itemID) or (CS.BUILTIN_DEVICES and CS.BUILTIN_DEVICES[itemID]) then any.Crafting = true end
    if CS.DISENCHANT_RULES[itemID] then any.Disenchanting = true end
    if CS.ABILITY_SOURCES[itemID] then any["Class abilities"] = true end
    -- each source lookup below may take several ms, so the frame's share is checked before it too
    Pause()
    local rates = CS:GetGatherRates(itemID) or nil
    for _, g in ipairs(rates or {}) do
        if g.kind == "k" then
            Note(ways, NpcZones(g.id), g.p or "Skinning", any)
        elseif g.kind == "g" and (g.p ~= "Cultivation" or tauren) then
            Note(ways, NodeZones(g.id), g.p == "Chest" and "Chests" or g.p or "Chests", any)
        elseif g.kind == "c" then
            any.Containers = true
        elseif g.kind == "e" then
            any.Disenchanting = true
        end
        Pause()
    end
    Pause()
    local ids = CS:ItemSourceIds(itemID)
    for _, id in ipairs(ids.objects) do
        local how = id == CS.FISHING_BOBBER and "Fishing" or CS:NodeProf(id)
        if how ~= "Cultivation" or tauren then Note(ways, NodeZones(id), how or "Chests", any) end
        Pause()
    end
    local npcs, listed = {}, {}
    Pause()
    for _, r in ipairs(CS:GetDropRates(itemID) or {}) do
        npcs[#npcs + 1], listed[r.npc] = r.npc, true
    end
    -- the lists are classic's: a creature many looted for nothing names no zone, yet the item still counts as a drop
    if #ids.drops > 0 then any.Drops = true end
    local at, room = 0, MAX_DROPPERS - #npcs
    while at < #ids.drops and room > 0 do
        local part = {}
        while at < #ids.drops and room > 0 and #part < 50 do
            at = at + 1
            local npc = ids.drops[at]
            if not listed[npc] then part[#part + 1], listed[npc], room = { npc = npc }, true, room - 1 end
        end
        CS:FillDropMisses(itemID, part)
        for _, e in ipairs(part) do
            if (e.kills or 0) < SURE_MISS then npcs[#npcs + 1] = e.npc end
        end
        Pause()
    end
    for _, npc in ipairs(npcs) do
        Note(ways, NpcZones(npc), "Drops", any)
        Pause()
    end
    Pause()
    local fish = CS:FishZones(itemID)
    for _, z in ipairs(fish) do Note(ways, { z.zone }, "Fishing", any) end
    for _, npc in ipairs(ids.vendors) do
        Note(ways, NpcZones(npc), "Vendors", any)
        Pause()
    end
    Pause()
    -- GetVendors' walk with a pause per vendor: an item 177 vendors sell took 27 ms in one go
    local list, mine = CS.BUILTIN_VENDORS and CS.BUILTIN_VENDORS[itemID], CS.PlayerFaction()
    for i = 1, list and #list or 0, 6 do
        if ServesMe(list[i], list[i + 2], mine) then Note(ways, { MapName(list[i + 3]) }, "Vendors", any) end
        Pause()
    end
    Pause()
    -- seen is made for this call alone, so its walk may pause
    for npc, own in pairs(CS:SeenPriceNpcs(itemID)) do
        CS:SeenNpc(npc) -- read whole here, a little at a time: the first page that lists it finds it kept
        if CS:CanBuyFrom(npc, own) then Note(ways, NpcZones(npc), "Vendors", any) end
        Pause()
    end
    if #ids.containers > 0 then any.Containers = true end
    -- quests in the giver's zone, else the quest's own; players' records add the ones the data lacks
    for _, id in ipairs(ids.quests) do
        local at = ids.questAt[id]
        Note(ways, at[1] and NpcZones(at[1]) or { at[2] }, "Quest rewards", any)
        Pause()
    end
    for _, q in ipairs(CS:SeenQuests(itemID)) do
        if not q.opposite then Note(ways, { q.zone }, "Quest rewards", any) end
    end
    return ways, any, ItemProfs(itemID, rates, ids, fish, tauren)
end

-- New counts may add zones; the next look after a while rebuilds
function CS:CompendiumStale()
    stale = true
end

-- An index built without some compact copies is built again once they are read, not minutes later: a first login after
-- an update may take longer over them than it waits
local function RenewWithCopies(short)
    local ticker
    ticker = C_Timer.NewTicker(1, function()
        if index == short and not building and not CS:GetModule("Share").LeanRead() then return end
        ticker:Cancel()
        if index ~= short or building then return end
        stale, builtAt = true, -REBUILD_AFTER
        CS:ReagentIndex(CS:GetModule("Browser").IndexReady)
    end)
end

-- In an index's coroutine, before it is built: waits for what its lookups need. True when it goes on without some
-- compact copies
function private.WaitForData()
    -- its lookups need every sum: opened in the first seconds, before the warm-up was done, they were built in one
    -- frame of 785 ms. So the warm-up starts now if it hadn't, and the index waits on it
    CS:WarmUp()
    while CS:WarmingUp() do coroutine.yield() end
    -- and on the compact copies: built before they were read, login's index lacked a tenth of its entries until a
    -- rebuild minutes later
    local since, Share = GetTime(), CS:GetModule("Share")
    while not Share.LeanRead() and GetTime() - since < COPIES_WAIT do coroutine.yield() end
    local short = not Share.LeanRead()
    -- and on the game's area names, which tell a zone from a damaged copy's text: built first, it listed those
    Share.ReadAreas()
    since = GetTime()
    while not CS.gameAreas and GetTime() - since < AREAS_WAIT do coroutine.yield() end
    return short
end

-- The index: { byZone = { [zone] = { [itemID] = { [way] = true } } }, zones = { sorted }, ways = { [itemID] = ... },
-- lookup = { [ZoneKey(zone)] = zone }, allWays = { [itemID] = { [way] = true } }, profs = { [itemID] = ItemProfs } },
-- and the share done (0 to 1) while one is built a little each frame. Until the new one is ready the old one serves, nil
-- the first time; done() runs once it is
function CS:ReagentIndex(done)
    if building then
        building.done = done or building.done
        return index, building.at / math.max(#building.items, 1)
    end
    if index and not (stale and GetTime() - builtAt > REBUILD_AFTER) then return index end
    stale = false -- counts that arrive from here on may miss the new index and ask for another
    -- every reagent; those with no recipe to show are passed over in the build: checked here, after a change to what
    -- is shown, they stalled the window's opening for up to 76 ms
    local items = {}
    for itemID in pairs(self.usedIn) do items[#items + 1] = itemID end
    building = { items = items, at = 0, ways = {}, any = {}, profs = {}, done = done }
    npcZones, nodeZones, npcLevels, listedAs = {}, {}, {}, {}
    local job, lastProgress = building, 0
    local work = coroutine.create(function()
        job.short = private.WaitForData()
        -- the window's Filter menu, filled once the index is ready, asks for these
        self:ReadBoughtWith(Pause)
        self:ReadSeenParts(Pause)
        for i, itemID in ipairs(items) do
            self:ReadHolders(Pause)
            -- or the first GetUses counts them all, 30 ms: "Proofs ahead" gets no share of the frame beside this job
            self:TallyProofsAhead(Pause)
            if self:GetUses(itemID) then job.ways[itemID], job.any[itemID], job.profs[itemID] = ItemWays(itemID) end
            job.at = i
            Pause()
        end
    end)
    local ticker
    -- profiled by name, so its slices show in /cs profiler instead of as unexplained frame time
    ticker = C_Timer.NewTicker(0, CS.Profile("Compendium index", function()
        -- waited on for the bestiary, the frame is that list's
        local hurry = CS.indexHurry and CS.indexHurry ~= "bestiary"
        -- in combat only while the player waits on it, as the warm-up
        if not hurry and UnitAffectingCombat("player") then return end
        -- in the frame share, more while the player waits on it
        local untilMs = CS:FrameShare("index", hurry)
        if not untilMs then return end
        local quiet = index and QUIET_MS or CS:SeenKept() and not CS:GetModule("Browser"):IsOpen() and AHEAD_MS
        sliceUntil = quiet and not hurry and math.min(untilMs, debugprofilestop() + quiet) or untilMs
        local ok, err = coroutine.resume(work)
        if not ok then
            ticker:Cancel()
            building = nil
            CS:ForgetHolders()
            geterrorhandler()(err)
            return
        end
        if coroutine.status(work) ~= "dead" then
            if CS.OnIndexProgress and GetTime() - lastProgress > PROGRESS_EVERY then
                lastProgress = GetTime()
                CS.OnIndexProgress()
            end
            return
        end
        ticker:Cancel()
        CS:ForgetHolders()
        npcZones, nodeZones, npcLevels, listedAs = {}, {}, {}, {}
        local byZone, zones, lookup, allWays = {}, {}, {}, {}
        for itemID, ways in pairs(job.ways) do
            allWays[itemID] = job.any[itemID]
            for zone, how in pairs(ways) do
                if not byZone[zone] then
                    byZone[zone] = {}
                    zones[#zones + 1] = zone
                    lookup[CS.ZoneKey(zone)] = zone
                end
                byZone[zone][itemID] = how
            end
        end
        -- one met before the game's areas were read may be no zone after all
        for i = #zones, 1, -1 do
            local zone = zones[i]
            if CS.IsNoZone(zone) then
                table.remove(zones, i)
                byZone[zone], lookup[CS.ZoneKey(zone)] = nil, nil
            end
        end
        table.sort(zones)
        index, builtAt = { byZone = byZone, zones = zones, ways = job.ways, lookup = lookup, allWays = allWays,
            profs = job.profs }, GetTime()
        building = nil
        CS.readyAt.index = CS.readyAt.index or GetTimePreciseSec()
        if job.short then RenewWithCopies(index) end
        if job.done then job.done() end
        if CS.OnIndexProgress then CS.OnIndexProgress() end
    end))
    return index, 0
end
