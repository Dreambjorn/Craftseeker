-- Craftseeker: creature, vendor, object and quest sources: built in, and read from QuestieDB when it is installed
local addonName, CS = ...
local MapName = CS.private.MapName

local CONTRACT = 6 -- QuestieDB public API version this file was written against
local OLD_CONTRACT = 4 -- the one a QuestieDB from before GetLibQuestieDB is checked for
local RANK = { [1] = "Elite", [2] = "Rare Elite", [3] = "Boss", [4] = "Rare" }
local QuestieDB, refused

-- QuestieDB is optional; without it the browser falls back to the built-in data
function CS:HasQuestieDB()
    -- asked again until found; a refusal is kept, since QuestieDB already told the player why
    if not (QuestieDB or refused) then
        if GetLibQuestieDB then
            QuestieDB = GetLibQuestieDB(CONTRACT, addonName)
            refused = not QuestieDB
        else
            local lib = _G.LibQuestieDB
            QuestieDB = lib and lib.RequireContract and lib.RequireContract(OLD_CONTRACT) and lib or nil
        end
    end
    return QuestieDB ~= nil
end

-- QuestieDB's own ids for dungeon parts the client has no area for: Shadowforge City, Dire Maul's wings
local AREA_ALIAS = { [1585] = 1584, [10022] = 2557, [10023] = 2557, [10024] = 2557, [10025] = 2557, [10026] = 2557,
    [10027] = 2557 }
local function ZoneName(areaID)
    areaID = AREA_ALIAS[areaID] or areaID
    local name = areaID and areaID > 0 and C_Map.GetAreaInfo(areaID)
    return name and (CS.ZoneName(name) or name) or nil
end

-- Zones an NPC or object spawns in, most spawns first, falling back to its main zone; empty when nothing is recorded
local function Zones(spawns, mainZone)
    local out, count = {}, {}
    if type(spawns) == "table" then
        for areaID, points in pairs(spawns) do
            local name = ZoneName(areaID)
            if name then
                if not count[name] then out[#out + 1] = name end
                count[name] = (count[name] or 0) + (type(points) == "table" and #points or 0)
            end
        end
    end
    if #out == 0 then out[1] = ZoneName(mainZone) end
    table.sort(out, function(a, b)
        if count[a] ~= count[b] then return (count[a] or 0) > (count[b] or 0) end
        return a < b
    end)
    return out
end

local function FriendlyToMe(flag)
    if not flag or flag == "AH" then return true end
    return flag == (UnitFactionGroup("player") == "Horde" and "H" or "A")
end

local function MoreSpawns(a, b)
    if a.n ~= b.n then return a.n > b.n end
    return a[1] < b[1]
end

-- A map pin from QuestieDB spawns ({ [areaID] = { { x, y }, ... } }): one per zone the built-in data can map, most
-- spawns first, then the built-in pin. The first is returned; all of them are in its .all, which CS.PinIn chooses from
local function SpawnPin(spawns, builtin)
    local maps, all = CS.BUILTIN_AREAMAPS or {}, {}
    for areaID, points in pairs(type(spawns) == "table" and spawns or {}) do
        local p = maps[areaID] and type(points) == "table" and points[1]
        if type(p) == "table" and p[1] and p[2] and p[1] > 0 then
            all[#all + 1] = { maps[areaID], p[1] / 100, p[2] / 100, n = #points, all = all }
        end
    end
    table.sort(all, MoreSpawns)
    if builtin then
        builtin.all = all
        all[#all + 1] = builtin
    end
    return all[1]
end

-- A creature's pin from QuestieDB's spawns alone, or nil
function CS:QuestiePin(npcID)
    return self:HasQuestieDB() and SpawnPin(QuestieDB.Npc.Get(npcID, "spawns")) or nil
end

-- Corrections empty the spawns of 24 herb and ore nodes in QuestieDB, which its own addon never maps;
-- the uncorrected base data still holds them
local function ObjectSpawns(id)
    local spawns = QuestieDB.Object.Get(id, "spawns")
    if type(spawns) == "table" and next(spawns) then return spawns end
    return QuestieDB.Object.GetRaw and QuestieDB.Object.GetRaw(id, "spawns") or spawns
end

-- QuestieDB's name for a creature, else the built-in one; QuestieDB calls a few placeholders "Unknown", in English
function CS:NpcName(npcID)
    if not npcID then return nil end
    local name = self:HasQuestieDB() and CS.RealName(QuestieDB.Npc.Get(npcID, "name"))
    if name and name ~= "Unknown" then return name end
    return self.BUILTIN_NAMES and self.BUILTIN_NAMES[npcID] or nil
end

-- The game's own name for a creature, in the player's language, from a creature tooltip. One the client hasn't cached
-- answers later with no event, so it is asked again after a redraw: three times at most, a few new ones a frame
local gameNames, nameTries, nameFrame, nameBudget, nameRedraw = {}, {}, nil, 0, nil
local NAME_TRIES, NAMES_PER_FRAME = 3, 20

local function AskGame(npcID)
    -- the format raises an error past 32 bits
    if not CS.IsRealId(npcID) then return nil end
    local data = C_TooltipInfo.GetHyperlink(("unit:Creature-0-0-0-0-%d-0000000000"):format(npcID))
    local line = data and not CS.IsSecret(data) and data.lines and data.lines[1]
    local name = line and CS.RealName(line.leftText)
    if name then
        gameNames[npcID] = name
        return name
    end
end

function CS:GameNpcName(npcID)
    local name = npcID and gameNames[npcID]
    if name or not npcID or (nameTries[npcID] or 0) >= NAME_TRIES or not C_TooltipInfo then return name end
    if nameFrame ~= GetTime() then nameFrame, nameBudget = GetTime(), NAMES_PER_FRAME end
    if nameBudget > 0 then
        nameBudget, nameTries[npcID] = nameBudget - 1, (nameTries[npcID] or 0) + 1
        name = AskGame(npcID)
        if name then return name end
    end
    if not nameRedraw then
        nameRedraw = C_Timer.NewTimer(2, function()
            nameRedraw = nil
            LibStub("AceEvent-3.0"):SendMessage("CRAFTSEEKER_NAMES")
        end)
    end
    return nil
end

-- Whether the client has a creature's data; one it lacks it then asks its server for
function CS:GameHasNpc(npcID)
    return gameNames[npcID] ~= nil or C_TooltipInfo ~= nil and AskGame(npcID) ~= nil
end

-- Creatures rows can show that no data names, asked of the game after login, five a second: the first ask makes the
-- game fetch a name, the second reads it, so pages open named. The game keeps them between sessions. The list is made
-- over frames, pausing only between tables nothing changes in place: in one go it took 30 ms of a frame
local PREFETCH_GAP = 0.2
function CS:PrefetchNames()
    if not C_TooltipInfo then return end
    self:InFrames("Name prefetch", function(pause)
        local list, seen = {}, {}
        local function Add(npc)
            if seen[npc] then return end
            seen[npc] = true
            local own = self.data.npcs[npc]
            if not self:NpcName(npc) and not (own and own.n) then list[#list + 1] = npc end
        end
        for _, r in pairs(self.BUILTIN_RATES or {}) do
            for i = 1, #r, 4 do Add(r[i]) end
            pause()
        end
        for _, gather in pairs(self.BUILTIN_GATHER or {}) do
            for i = 1, #gather, 5 do
                if gather[i] == 1 then Add(gather[i + 1]) end
            end
            pause()
        end
        -- taken first: copies are replaced whole, never changed
        local pool = {}
        for _, copy in ipairs(self:Installs()) do
            local counts, gather = self:GetModule("Share").LootView(copy, pool)
            for npc in pairs(counts or {}) do Add(npc) end
            for npc in pairs(gather and gather.k or {}) do Add(npc) end
            pause()
        end
        for npc in pairs(self.data.counts) do Add(npc) end
        for npc in pairs(self.data.bridges.dt) do Add(npc) end
        for npc in pairs(self.data.bridges.dtSkins) do Add(npc) end
        self:AskNames(list)
    end)
end

-- Asks the game for each name in list, PREFETCH_GAP apart, twice over
function CS:AskNames(list)
    local i, pass = 0, 1
    local ticker
    ticker = C_Timer.NewTicker(PREFETCH_GAP, function()
        i = i + 1
        if i > #list then
            LibStub("AceEvent-3.0"):SendMessage("CRAFTSEEKER_NAMES")
            if pass == 2 then return ticker:Cancel() end
            pass, i = 2, 1
        end
        local npc = list[i]
        if npc and not gameNames[npc] then AskGame(npc) end
    end)
end

-- The reputation a creature belongs to, as the game's FactionData, or nil: QuestieDB knows its faction template
function CS:NpcReputation(npcID)
    local template = npcID and self:HasQuestieDB() and QuestieDB.Npc.Get(npcID, "factionID")
    local faction = template and self.BUILTIN_FACTIONS and self.BUILTIN_FACTIONS[template]
    return faction and C_Reputation.GetFactionDataByID(faction) or nil
end

local SIDE = { A = 1, H = 2, AH = 3 }

-- Which faction a creature serves by QuestieDB: 1 Alliance, 2 Horde, 3 both, or nil
function CS:QuestieNpcSide(npcID)
    return npcID and self:HasQuestieDB() and SIDE[QuestieDB.Npc.Get(npcID, "friendlyToFaction")] or nil
end

-- An item's name from QuestieDB, so a chest the client hasn't cached yet never shows as "Item 6353" first
function CS:QuestieItemName(itemID)
    return itemID and self:HasQuestieDB() and QuestieDB.Item.Get(itemID, "name") or nil
end

-- Herb nodes only the tauren Cultivation opens (lock 4522, spell 1312650). Which lock a node has is server data, not
-- in DB2, so the ids are listed; each was checked on its object page (2026-11-27)
CS.CULTIVATION_NODES = {}
for _, range in ipairs({ { 657380, 657380 }, { 657382, 657406 }, { 657408, 657411 }, { 657454, 657468 } }) do
    for id = range[1], range[2] do CS.CULTIVATION_NODES[id] = true end
end

local NODE_PROF = { [2] = "Mining", [3] = "Herbalism" }

-- The maps a herb or ore node grows on in Forever, most spots first, or nil when the built-in data lacks it
function CS:NodeZones(objectID)
    local z = self.BUILTIN_NODE_ZONES and self.BUILTIN_NODE_ZONES[objectID]
    if not z then return nil end
    local out, has = {}, {}
    for i = 1, #z, 2 do
        local name = MapName(z[i])
        if name and not has[name] then out[#out + 1], has[name] = name, true end
    end
    return out
end

-- The profession that opens a herb or ore node, or nil for anything else
function CS:NodeProf(objectID)
    if self.CULTIVATION_NODES[objectID] then return "Cultivation" end
    return NODE_PROF[self.BUILTIN_NODES and self.BUILTIN_NODES[objectID]]
end

-- A node's or chest's name, zones and map pin, from QuestieDB or the built-in data, or nil. QuestieDB's are kept: a
-- node's spawns run to thousands, and decoding them made 90 KB of garbage a look
local objectInfo = {}
function CS:ObjectInfo(objectID)
    if not objectID then return nil end
    local hit = objectInfo[objectID]
    if hit then return hit[1], hit[2], hit[3] end
    local name = self:HasQuestieDB() and QuestieDB.Object.Get(objectID, "name")
    local o = self.BUILTIN_OBJECTS and self.BUILTIN_OBJECTS[objectID]
    local pin = o and o[3] > 0 and { o[2], o[3] / 1000, o[4] / 1000 } or nil
    if name then
        local spawns = ObjectSpawns(objectID)
        hit = { name, Zones(spawns, QuestieDB.Object.Get(objectID, "zoneID")), SpawnPin(spawns, pin) }
        objectInfo[objectID] = hit
        return hit[1], hit[2], hit[3]
    end
    if not o then return nil end
    local map = o[2] > 0 and C_Map.GetMapInfo(o[2])
    return o[1], { map and map.name or nil }, pin
end

-- ObjectInfo's name alone, without reading the spawns
function CS:ObjectName(objectID)
    local name = objectID and self:HasQuestieDB() and QuestieDB.Object.Get(objectID, "name")
    if name then return name end
    local o = objectID and self.BUILTIN_OBJECTS and self.BUILTIN_OBJECTS[objectID]
    return o and o[1] or nil
end

-- True for a node's or chest's name that neither the built-in data nor QuestieDB has for it, where one of them has one.
-- Only on an English client: the built-in names are English
local ENGLISH = { enUS = true, enGB = true }
function CS:IsWrongObjectName(objectID, name)
    if not ENGLISH[GetLocale()] then return false end
    local known = self:ObjectName(objectID)
    local o = self.BUILTIN_OBJECTS and self.BUILTIN_OBJECTS[objectID]
    return known ~= nil and name ~= known and not (o and o[1] == name)
end

-- True for the built-in (English) name of any node or chest
local objectNames, objectNamesFor
function CS:IsObjectName(name)
    if not objectNames or objectNamesFor ~= self.BUILTIN_OBJECTS then
        objectNames, objectNamesFor = {}, self.BUILTIN_OBJECTS
        for _, o in pairs(self.BUILTIN_OBJECTS or {}) do objectNames[o[1]] = true end
    end
    return objectNames[name] == true
end

-- True when the name in our own record e of a node or chest is certain: the game gave it in this language (e.l, set by
-- Recorder), or on an English client a known name fits. Versions before 1.9.0 could save a healed player's name
function CS:IsSureObjectName(objectID, e)
    if not e.n then return false end
    local locale = GetLocale()
    if e.l == locale then return true end
    if not ENGLISH[locale] then return false end
    if ENGLISH[e.l] then return true end
    if self:ObjectName(objectID) then return not self:IsWrongObjectName(objectID, e.n) end
    return self:IsObjectName(e.n)
end

-- Recipes named like a spell class trainers teach, in every language: versions to 1.9.0 took one for the other
local SPELL_NAMED = { [16985] = true, [461718] = true } -- Corruption, Tranquility

-- Which of those recipes a trainer's book, [recipeID] = copper, holds without one more recipe of their profession: a
-- class trainer's, as a profession's trainer teaches others
function CS:SpellNamed(book)
    local found
    for id in pairs(SPELL_NAMED) do
        local prof, real = self.recipes[id] and self.recipes[id].p, not book[id]
        for other in pairs(real and {} or book) do
            real = real or not SPELL_NAMED[other] and self.recipes[other] ~= nil and self.recipes[other].p == prof
        end
        if not real then
            found = found or {}
            found[id] = true
        end
    end
    return found
end

-- Takes those out of ours or another install's records, and the proof they gave. True when there were any
function CS:DropSpellNamed(src)
    local any = false
    for npc, book in pairs(src.trainers or {}) do
        for id in pairs(self:SpellNamed(book) or {}) do
            any, book[id] = true, nil
            if src.proven then src.proven[id] = nil end
            local prices = src.trainerPrices and src.trainerPrices[npc]
            if prices then
                prices[id] = nil
                if not next(prices) then src.trainerPrices[npc] = nil end
            end
        end
        if not next(book) then src.trainers[npc] = nil end
    end
    return any
end

-- { npc = { [name] = id }, object = { [name] = id } }: whom the names we saved stand for, the lowest id of two
local function OwnNames(data)
    local ids = { npc = {}, object = {} }
    local function Take(kind, name, id)
        if name and (ids[kind][name] or math.huge) > id then ids[kind][name] = id end
    end
    for npc, e in pairs(data.npcs) do Take("npc", e.n, npc) end
    for npc, c in pairs(data.counts) do Take("npc", c.name, npc) end
    for _, vendors in pairs(data.prices) do
        for npc, p in pairs(vendors) do Take("npc", p[3], npc) end
    end
    for _, vendors in pairs(data.costs) do
        for npc, c in pairs(vendors) do Take("npc", c.name, npc) end
    end
    for id, e in pairs(data.gather.g) do Take("object", e.n, id) end
    return ids
end

-- Our source texts ("Copper Vein (Westfall)") with the zone in our language. ids (OwnNames), after a language change
-- only: creatures become "NPC #id", which the page names, and objects take the name we know
local function ReadTexts(self, ids)
    local function Again(text)
        local head, zone = text:match("^(.-) %((.+)%)$")
        if not head then return text end
        local name, foreign = CS.ZoneName(zone)
        if foreign == nil then
            -- a name with brackets of its own
            local h, z = text:match("^(.*) %((.-)%)$")
            local n, f = CS.ZoneName(z)
            if f ~= nil then head, zone, name = h, z, n end
        end
        if ids then
            local job, who = head:match("^(%a+) (.+)$")
            if ids.npc[head] then
                head = "NPC #" .. ids.npc[head]
            elseif who and ids.npc[who] and CS.IsPlainGather(text) then
                head = job .. " NPC #" .. ids.npc[who]
            elseif ids.object[head] then
                head = self:ObjectName(ids.object[head]) or head
            end
        end
        return head .. " (" .. (name or zone) .. ")"
    end
    for _, s in pairs(self.data.sources) do
        for _, kind in ipairs({ "loot", "gather" }) do
            local out = s[kind] and {}
            for text, n in pairs(s[kind] or {}) do
                text = Again(text)
                out[text] = (out[text] or 0) + n
            end
            s[kind] = out
        end
        if s.vendor then
            local vendor, at = {}, {}
            for text, copper in pairs(s.vendor) do
                local now = Again(text)
                -- of two that are one now, the one that had the name already
                if vendor[now] == nil or now == text then vendor[now], at[now] = copper, s.vendorAt and s.vendorAt[text] end
            end
            s.vendor, s.vendorAt = vendor, s.vendorAt and at
        end
    end
end

-- After a language change the names saved beside an id go: the id finds the one in ours. Recipes a window showed are spells
local function DropOldNames(self)
    local data = self.data
    for _, c in pairs(data.counts) do c.name = nil end
    for _, vendors in pairs(data.prices) do
        for _, p in pairs(vendors) do p[3] = nil end
    end
    for _, vendors in pairs(data.costs) do
        for _, c in pairs(vendors) do c.name = nil end
    end
    for id, rec in pairs(data.recipes) do
        local built = self.BUILTIN and self.BUILTIN[id]
        local name = C_Spell.GetSpellName(id)
        rec.n = name and name ~= "" and name or built and built[1] or rec.n
    end
end

-- Once per language the client is used in, and once from versions before this one: our records' zones in the client's
-- language, and names saved in another one gone, as the game gives them again; then the same for the whole copies we
-- hold. Compact ones are read again anyway (Share\Copies.lua)
function CS:ReadNamesAgain()
    local data, locale, FORMAT = self.data, GetLocale(), ":5"
    if data.namesRead == locale .. FORMAT then return end
    local Share = self:GetModule("Share")
    for _, peer in pairs(data.peers) do Share.DropFalseIds(peer) end
    -- no zone named yet: next login then
    if not CS.ZONE_NAMES or not C_Map.GetAreaInfo(1) then return end
    local was = data.namesRead and data.namesRead:match("^%a+")
    local switched, changed = was ~= nil and not (was == locale or ENGLISH[was] and ENGLISH[locale]), false
    local function Zones(t)
        local zones, foreign = Share.private.OurZones(t)
        switched, changed = switched or foreign, changed or zones ~= t
        return zones
    end
    for _, e in pairs(data.npcs) do e.z = Zones(e.z or {}) end
    for id, zones in pairs(data.objects) do data.objects[id] = Zones(zones) end
    for _, s in pairs(data.sources) do
        if s.fish then s.fish = Zones(s.fish) end
    end
    for _, e in pairs(data.learned) do e.z = Zones(e.z or {}) end
    -- the records of nodes say themselves which language their name is in
    local ids = OwnNames(data)
    local mixed = Share.private.DropMixed({ npcs = data.npcs, quests = data.quests, learned = data.learned }, switched)
    if mixed or changed then self:News() end
    ReadTexts(self, mixed and ids)
    if mixed then DropOldNames(self) end
    for _, peer in pairs(data.peers) do Share.RereadNames(peer) end
    data.namesRead = locale .. FORMAT
end

-- Our own wrong names, cleared at login. A record's goes when a known name disproves it. A source text
-- ("Copper Vein (Westfall)") was saved with the record of the object looted, so one that fits none of the objects that
-- gave its item is wrong, if all their names are sure; its place and times stay. Versions to 1.9.0 also saved the game's
-- "Unknown" for creatures
function CS:CleanOwnNames()
    local data, byItem = self.data, {}
    local unsure = self:DropSpellNamed(data)
    for _, e in pairs(data.npcs) do
        if e.n and not self.RealName(e.n) then e.n, unsure = nil, true end
    end
    for _, c in pairs(data.counts) do c.name = self.RealName(c.name) end
    -- 1.9.0 took some recipes a quest taught for learned in the world, versions to 1.11.0 some an item did
    for id, e in pairs(data.learned) do
        if self:IsQuestTaught(id) or not e.g and self:IsItemTaught(id) then data.learned[id] = nil end
    end
    for id, e in pairs(data.gather.g) do
        local sure = self:IsSureObjectName(id, e)
        unsure = unsure or e.n ~= nil and not sure
        -- one the game gave in another language is right, only not here
        local foreign = e.l and not sure
        if e.n and not sure and not foreign and self:IsWrongObjectName(id, e.n) then e.n = nil end
        local name = not foreign and (sure and e.n or ENGLISH[GetLocale()] and self:ObjectName(id))
        for item in pairs(e.i or {}) do
            local from = byItem[item] or { names = {}, all = true }
            byItem[item] = from
            if name then
                from.only = (from.only == nil or from.only == name) and name
                from.names[name], from.names[self:ObjectName(id) or name] = true, true
            else
                from.all = false
            end
        end
    end
    local function Fits(text, names)
        for name in pairs(names) do
            if text:sub(1, #name + 2) == name .. " (" then return true end
        end
        return self.IsPlainGather(text) or self:IsObjectName(text:match("^(.-) %(")) or self:IsObjectName(text:match("^(.*) %("))
    end
    for item, from in pairs(byItem) do
        local texts = from.all and data.sources[item] and data.sources[item].gather
        local wrong = {}
        for text in pairs(texts or {}) do
            if text:find(" (", 1, true) and not Fits(text, from.names) then wrong[#wrong + 1] = text end
        end
        for _, text in ipairs(wrong) do
            local right = (from.only or "Node/object") .. text:match(" %(.*$")
            texts[right], texts[text] = (texts[right] or 0) + texts[text], nil
        end
    end
    -- those sent before this version replace them: once, as unsure names are no longer sent
    if unsure and not data.ownNamesSent then self:News() end
    data.ownNamesSent = true
end

-- An item's gather records as its page shows them. In other languages nothing tells a wrong name in one from a
-- translated one, so it stays saved; but when one object gave the item, each names that object, and its known name shows
function CS:ShownGather(itemID)
    local texts = self.data.sources[itemID].gather
    local id, own
    for object, e in pairs(self.data.gather.g) do
        if e.i and e.i[itemID] then
            if id then return texts end
            id, own = object, e
        end
    end
    local known = id and (self:IsSureObjectName(id, own) and own.n or self:ObjectName(id))
    if not known then return texts end
    local shown = {}
    for text, times in pairs(texts) do
        if not self.IsPlainGather(text) then
            -- past the saved name, which may have brackets of its own
            local from = own.n and text:sub(1, #own.n + 2) == own.n .. " (" and #own.n + 1 or text:find(" (", 1, true)
            text = from and known .. text:sub(from) or text
        end
        shown[text] = (shown[text] or 0) + times
    end
    return shown
end

-- QuestieDB's zones for a creature (dungeon bosses have a main zone but often no spawns), or nil
-- Read once a creature: each copy that came rebuilt a page's drop list, and Wool Cloth's 58 took 19 ms. Not while the
-- game names no zones yet; each caller gets its own list
local npcZones = {}
function CS:NpcZones(npcID)
    if not npcID or not self:HasQuestieDB() then return nil end
    local zones = npcZones[npcID]
    if zones == nil then
        zones = Zones(QuestieDB.Npc.Get(npcID, "spawns"), QuestieDB.Npc.Get(npcID, "zoneID"))
        zones = #zones > 0 and zones or false
        if C_Map.GetAreaInfo(1) then npcZones[npcID] = zones end
    end
    return zones and { unpack(zones) } or nil
end

local function Level(id)
    local minL, maxL = QuestieDB.Npc.Get(id, "minLevel"), QuestieDB.Npc.Get(id, "maxLevel")
    return minL and minL > 0 and (maxL and maxL > minL and (minL .. "-" .. maxL) or tostring(minL)) or nil
end

-- A creature's level range ("16-17") and rank, from QuestieDB or the built-in data, for rows from drop counts alone
function CS:NpcLevel(npcID)
    if not npcID then return nil end
    if self:HasQuestieDB() and Level(npcID) then return Level(npcID), RANK[QuestieDB.Npc.Get(npcID, "rank")] end
    local l = self.BUILTIN_LEVELS and self.BUILTIN_LEVELS[npcID]
    if not l then return nil end
    return l[1] > 0 and (l[2] > l[1] and (l[1] .. "-" .. l[2]) or tostring(l[1])) or nil, RANK[l[3]]
end

local function NpcEntry(id)
    local name = CS:NpcName(id)
    if not name then return nil end
    local level = Level(id)
    local spawns = QuestieDB.Npc.Get(id, "spawns")
    local zones = Zones(spawns, QuestieDB.Npc.Get(id, "zoneID"))
    return { npc = id, name = name, level = level, rank = RANK[QuestieDB.Npc.Get(id, "rank")], zones = zones,
        pin = CS.PinIn(zones, SpawnPin(spawns, CS:GetPin(id))) }
end

-- A quest's name, giver, zone and pin from QuestieDB, or nil
function CS:QuestieQuest(id)
    local name = self:HasQuestieDB() and QuestieDB.Quest.Get(id, "name")
    if not name then return nil end
    local starters = QuestieDB.Quest.Get(id, "startedBy") -- { npcs, objects, items }
    local giver = starters and starters[1] and starters[1][1] and NpcEntry(starters[1][1])
    local sort = QuestieDB.Quest.Get(id, "zoneOrSort") -- positive is a zone, negative a quest category
    return { name = name, giver = giver and giver.name, pin = giver and giver.pin,
        zone = giver and giver.zones[1] or (sort and sort > 0 and ZoneName(sort)) or nil }
end

local function NpcEntries(ids, onlyFriendly)
    local out = {}
    for _, id in ipairs(ids or {}) do
        if not onlyFriendly or FriendlyToMe(QuestieDB.Npc.Get(id, "friendlyToFaction")) then
            out[#out + 1] = NpcEntry(id)
        end
    end
    return out
end

-- A dropper by name and main zone alone: an item can drop from 1,700 creatures, and reading every one's spawns took
-- 60 ms on the first look. CS:FillDropper reads the rest for the rows shown
local function LightNpcs(ids)
    local out = {}
    local built, get = CS.BUILTIN_NAMES or {}, QuestieDB.Npc.Get
    for _, id in ipairs(ids or {}) do
        -- CS:NpcName, whose calls took half of a long list's time; the game keeps no secrets in QuestieDB
        local name = get(id, "name")
        if not name or name == "" or name == UNKNOWNOBJECT or name == "Unknown" then name = built[id] end
        if name then
            out[#out + 1] = { npc = id, name = name, main = ZoneName(get(id, "zoneID")), lazy = true }
        end
    end
    return out
end

-- Places, map pin, level and rank of a dropper listed light
function CS:FillDropper(e)
    if not e.lazy then return end
    e.lazy = nil
    local spawns = QuestieDB.Npc.Get(e.npc, "spawns")
    e.zones, e.pin = Zones(spawns, QuestieDB.Npc.Get(e.npc, "zoneID")), SpawnPin(spawns, CS:GetPin(e.npc))
    -- QuestieDB has no place for some of Forever's creatures; the built-in data has
    if #e.zones == 0 then e.zones = CS:GetPlaces(e.npc) end
    e.level, e.rank = Level(e.npc), RANK[QuestieDB.Npc.Get(e.npc, "rank")]
end

local function QuestForMe(id)
    local races = QuestieDB.Quest.Get(id, "requiredRaces")
    if not races or races == 0 then return true end
    local masks = QuestieDB.Enum and QuestieDB.Enum.factionRaceMasks
    local mine = masks and masks[UnitFactionGroup("player")]
    return not mine or bit.band(races, mine) ~= 0
end

-- Where an item comes from, per QuestieDB; nil when QuestieDB is missing or knows nothing.
-- drops and vendors: { npc, name, level, rank, zones }; objects: { name, zones }; quests: { name, level, zone };
-- containers: { id } of the items that hold it when opened
local function Lookup(self, itemID)
    if not QuestieDB.Item.Exists(itemID) then return nil end
    local out = {
        drops = LightNpcs(QuestieDB.Item.Get(itemID, "npcDrops")),
        vendors = NpcEntries(QuestieDB.Item.Get(itemID, "vendors"), true),
        objects = {},
        quests = {},
        containers = {},
    }
    for _, id in ipairs(QuestieDB.Item.Get(itemID, "itemDrops") or {}) do out.containers[#out.containers + 1] = { id = id } end
    -- through ObjectInfo's kept answers: QuestieDB decodes a fresh copy of a node's spawns on every read
    -- (src/read/baked.lua, tableProducer), and a gem's veins took 10 ms and 4 MB a page
    for _, id in ipairs(QuestieDB.Item.Get(itemID, "objectDrops") or {}) do
        local name, zones, pin = CS:ObjectInfo(id)
        if name then out.objects[#out.objects + 1] = { id = id, name = name, zones = zones, pin = pin } end
    end
    -- a list of our own: QuestieDB's tables are its own, and read-only
    local quests = { unpack(QuestieDB.Item.Get(itemID, "questRewards") or {}) }
    local givers = {}
    for _, id in ipairs(quests) do
        local starters = QuestieDB.Quest.Get(id, "startedBy") -- { npcs, objects, items }
        for _, npc in ipairs(starters and starters[1] or {}) do givers[npc] = true end
    end
    local start = QuestieDB.Item.Get(itemID, "startQuest")
    if start and start > 0 then quests[#quests + 1] = start end
    for _, id in ipairs(quests) do
        local name = QuestieDB.Quest.Get(id, "name")
        if name and QuestForMe(id) then
            local level = QuestieDB.Quest.Get(id, "questLevel") or QuestieDB.Quest.Get(id, "requiredLevel")
            local sort = QuestieDB.Quest.Get(id, "zoneOrSort") -- positive is a zone, negative a quest category
            local starters = QuestieDB.Quest.Get(id, "startedBy")
            local giver = starters and starters[1] and starters[1][1] and NpcEntry(starters[1][1])
            out.quests[#out.quests + 1] = { quest = id, name = name, level = level and level > 0 and level or nil,
                giver = giver and giver.name, zone = giver and giver.zones[1] or (sort and sort > 0 and ZoneName(sort)) or nil,
                pin = giver and giver.pin }
        end
    end
    -- a reward quest's giver listed as its vendor may only give it: CS:StoreLacks decides when shown
    for _, e in ipairs(out.vendors) do e.givesIt = givers[e.npc] end
    if #out.drops + #out.vendors + #out.objects + #out.quests + #out.containers == 0 then return nil end
    return out
end

-- The built-in sources (from AllTheThings), shaped like QuestieDB's, so either works alone
local function MySide()
    return UnitFactionGroup("player") == "Horde" and 2 or 1
end

local MAP_ASPECT = 1.5 -- a map is half again as wide as it is tall, while x and y both run the same length

-- The known spot nearest the player of the creature at.npc, or of any object in at.objects, in the zones at.zones:
-- { uiMap, x, y }. One in the zone the player is in comes first, then the nearest on their continent; nil when there is
-- none. It reads every player's copy, so only a click asks
function CS:NearestPin(at)
    local here = self.PlayerPin()
    if not here then return nil end
    local listed = {}
    for _, name in ipairs(at.zones or {}) do listed[self.ZoneKey(name)] = true end
    -- a map's corner and size in the world, for the maps of listed zones; read at 0 and 0.5, as 1 is off on some maps
    local function Measure(map)
        local continent, corner = C_Map.GetWorldPosFromMapPos(map, CreateVector2D(0, 0))
        local _, middle = C_Map.GetWorldPosFromMapPos(map, CreateVector2D(0.5, 0.5))
        if not corner or not middle then return false end
        local x, y = corner:GetXY()
        local midX, midY = middle:GetXY()
        return { continent = continent, x = x, y = y, down = (midX - x) * 2, across = (midY - y) * 2 }
    end
    local frames, home = {}, nil
    local function Frame(map)
        local frame = frames[map]
        if frame == nil then
            local zone = MapName(map)
            frame = zone ~= nil and listed[self.ZoneKey(zone)] ~= nil and (map == here[1] or Measure(map))
            -- the player's own place is only needed for spots elsewhere
            if frame and map ~= here[1] then
                if home == nil then
                    home = Measure(here[1])
                    if home then
                        home.atX, home.atY = home.x + home.down * here[3] / 1000, home.y + home.across * here[2] / 1000
                    end
                end
                frame = home and home.continent == frame.continent and frame or false
            end
            frames[map] = frame
        end
        return frame
    end
    local areas = self.BUILTIN_AREAMAPS or {}
    local best, spot, bestHere, spotHere -- elsewhere, and in the player's zone
    local function Try(map, x, y)
        local frame = Frame(map)
        if not frame then return end
        if map == here[1] then
            local dx, dy = (x - here[2]) * MAP_ASPECT, y - here[3]
            local distance = dx * dx + dy * dy
            if not bestHere or distance < bestHere then bestHere, spotHere = distance, { map, x / 1000, y / 1000 } end
        elseif not bestHere then
            local dx, dy = frame.x + frame.down * y / 1000 - home.atX, frame.y + frame.across * x / 1000 - home.atY
            local distance = dx * dx + dy * dy
            if not best or distance < best then best, spot = distance, { map, x / 1000, y / 1000 } end
        end
    end
    local function TryPin(p)
        if p then Try(p[1], p[2], p[3]) end
    end
    local function TrySpawns(spawns)
        for areaID, points in pairs(type(spawns) == "table" and spawns or {}) do
            local map = areas[areaID]
            for _, p in ipairs(map and type(points) == "table" and points or {}) do
                if p[1] and p[2] and p[1] > 0 then Try(map, p[1] * 10, p[2] * 10) end
            end
        end
    end
    local npc, questie = at.npc, self:HasQuestieDB()
    if npc then
        local own = self.data.npcs[npc]
        TryPin(own and own.p)
        TryPin(self.BUILTIN_PINS and self.BUILTIN_PINS[npc])
        local function TryText(text)
            local e = text and self.ReadNpc(text, true)
            TryPin(e and e.p)
        end
        for _, peer in pairs(self.data.peers) do TryText(peer.npcs and peer.npcs[npc]) end
        for text in (self:GetModule("Share").LeanNpcs()[npc] or ""):gmatch("[^\n]*\t([^\n]*)") do TryText(text) end
        if questie then TrySpawns(QuestieDB.Npc.Get(npc, "spawns")) end
    end
    for _, id in ipairs(at.objects or {}) do
        TryPin(self.data.objectPins[id])
        for _, peer in pairs(self:Copies()) do TryPin(peer.objectPins and peer.objectPins[id]) end
        local o = self.BUILTIN_OBJECTS and self.BUILTIN_OBJECTS[id]
        if o and o[3] > 0 then Try(o[2], o[3], o[4]) end
        if questie then TrySpawns(ObjectSpawns(id)) end
    end
    return spotHere or spot
end

local function BuiltinNpc(id)
    local name = CS:NpcName(id)
    if not name then return nil end
    local l = CS.BUILTIN_LEVELS and CS.BUILTIN_LEVELS[id]
    local level = l and l[1] > 0 and (l[2] > l[1] and (l[1] .. "-" .. l[2]) or tostring(l[1])) or nil
    local zones = CS:GetPlaces(id)
    if #zones == 0 then zones = CS:NpcZones(id) or {} end
    return { npc = id, name = name, level = level, rank = l and RANK[l[3]], zones = zones, pin = CS:GetPin(id),
        side = l and l[4] or 0 }
end

local function BuiltinLookup(itemID)
    local src = CS.BUILTIN_ITEM_SOURCES and CS.BUILTIN_ITEM_SOURCES[itemID]
    if not src then return nil end
    local mine = MySide()
    local out = { drops = {}, vendors = {}, objects = {}, quests = {}, containers = {} }
    for _, id in ipairs(src[1]) do out.drops[#out.drops + 1] = BuiltinNpc(id) end
    for _, id in ipairs(src[2]) do
        local e = BuiltinNpc(id)
        if e and (e.side == 0 or e.side == mine) then out.vendors[#out.vendors + 1] = e end
    end
    for _, id in ipairs(src[3]) do
        local o = CS.BUILTIN_OBJECTS and CS.BUILTIN_OBJECTS[id]
        if o then
            out.objects[#out.objects + 1] = { id = id, name = o[1], zones = { MapName(o[2]) },
                pin = o[3] > 0 and { o[2], o[3] / 1000, o[4] / 1000 } or nil }
        end
    end
    for _, id in ipairs(src[4]) do
        local q = CS.BUILTIN_REWARDS and CS.BUILTIN_REWARDS[id]
        if q and (q[4] == 0 or q[4] == mine) then
            local giver = q[2] > 0 and BuiltinNpc(q[2])
            out.quests[#out.quests + 1] = { quest = id, name = q[1] ~= "" and q[1] or ("Quest " .. id),
                giver = giver and giver.name, zone = giver and giver.zones[1] or MapName(mine == 2 and q[5] or q[3]),
                pin = giver and giver.pin }
        end
    end
    for _, id in ipairs(src[5] or {}) do out.containers[#out.containers + 1] = { id = id } end
    return out
end

-- The ids alone of what an item comes from, built-in and QuestieDB's, this faction's vendors only: { drops, vendors,
-- objects }. Cheap where GetItemSources reads every creature's spawns, which takes tens of ms for cloth. givers keeps a
-- quest giver's store recorded without the item: limited stock (Briny Seafood Stew) is sold while no one saw it.
-- kinds: at most the first id of each kind, for the Sources filter's letters; whole lists for every recipe took 85 ms
function CS:ItemSourceIds(itemID, givers, kinds)
    -- questAt: [questID] = { giver npcID, zone name } of this faction's reward quests, for the zones they're given in
    local out, seen = { drops = {}, vendors = {}, objects = {}, containers = {}, quests = {}, questAt = {} }, {}
    local function Add(kind, id)
        if kinds then
            out[kind][1] = id
        elseif id and not seen[kind .. id] then
            seen[kind .. id] = true
            out[kind][#out[kind] + 1] = id
        end
    end
    local src, mine = self.BUILTIN_ITEM_SOURCES and self.BUILTIN_ITEM_SOURCES[itemID], MySide()
    local notSold, held = self:NotSoldBy(itemID), {}
    if src then
        for _, id in ipairs(src[1]) do Add("drops", id) end
        for _, id in ipairs(src[2]) do
            if kinds and out.vendors[1] then break end
            local l = self.BUILTIN_LEVELS and self.BUILTIN_LEVELS[id]
            if not l or l[4] == 0 or l[4] == mine then
                if notSold[id] then held[#held + 1] = id else Add("vendors", id) end
            end
        end
        for _, id in ipairs(src[3]) do Add("objects", id) end
        for _, id in ipairs(src[5] or {}) do Add("containers", id) end
        for _, id in ipairs(src[4]) do
            if kinds and out.quests[1] then break end
            local q = self.BUILTIN_REWARDS and self.BUILTIN_REWARDS[id]
            if q and (q[4] == 0 or q[4] == mine) then
                Add("quests", id)
                -- q[5]: Horde's place when each faction starts it in its own city
                if not kinds then out.questAt[id] = { q[2] > 0 and q[2] or nil, MapName(mine == 2 and q[5] or q[3]) } end
            end
        end
    end
    if self:HasQuestieDB() and QuestieDB.Item.Exists(itemID) then
        if not (kinds and out.drops[1]) then
            for _, id in ipairs(QuestieDB.Item.Get(itemID, "npcDrops") or {}) do Add("drops", id) end
        end
        -- the quests' givers only matter to the vendors below, and only without givers
        local giverOf = {}
        for _, q in ipairs(QuestieDB.Item.Get(itemID, "questRewards") or {}) do
            if kinds and givers and out.quests[1] then break end
            local starters = not (kinds and givers) and QuestieDB.Quest.Get(q, "startedBy")
            for _, npc in ipairs(starters and starters[1] or {}) do giverOf[npc] = true end
            if not (kinds and out.quests[1]) and (kinds or not seen["quests" .. q]) and QuestForMe(q) then
                Add("quests", q)
                if not kinds then
                    local sort = QuestieDB.Quest.Get(q, "zoneOrSort") -- positive is a zone, negative a quest category
                    local giver = starters and starters[1] and starters[1][1]
                    out.questAt[q] = { giver, sort and sort > 0 and ZoneName(sort) or nil }
                end
            end
        end
        if not (kinds and out.vendors[1]) then
            for _, id in ipairs(QuestieDB.Item.Get(itemID, "vendors") or {}) do
                if kinds and out.vendors[1] then break end
                if FriendlyToMe(QuestieDB.Npc.Get(id, "friendlyToFaction"))
                    and not (giverOf[id] and not givers and self:StoreLacks(id, itemID)) then
                    if notSold[id] then held[#held + 1] = id else Add("vendors", id) end
                end
            end
        end
        if not (kinds and out.objects[1]) then
            for _, id in ipairs(QuestieDB.Item.Get(itemID, "objectDrops") or {}) do Add("objects", id) end
        end
        if not (kinds and out.containers[1]) then
            for _, id in ipairs(QuestieDB.Item.Get(itemID, "itemDrops") or {}) do Add("containers", id) end
        end
    end
    -- as the item page: vendors recorded without it stay when no other is left
    if #held > 0 and #out.vendors == 0 and #(self:GetVendors(itemID) or {}) == 0 and not next((self:SeenPrices(itemID)))
        and not next((self:VendorCosts(itemID))) then
        for _, id in ipairs(held) do Add("vendors", id) end
    end
    return out
end

-- Both sources together, QuestieDB's rows added where the built-in ones lack them
local function Merge(a, b)
    if not a then return b end
    if not b then return a end
    for _, kind in ipairs({ "drops", "vendors" }) do
        local have = {}
        for _, e in ipairs(a[kind]) do have[e.npc] = true end
        for _, e in ipairs(b[kind]) do
            if not have[e.npc] then a[kind][#a[kind] + 1] = e end
        end
    end
    local objects, quests = {}, {}
    for _, o in ipairs(a.objects) do objects[o.id] = o end
    for _, o in ipairs(b.objects) do
        local have = objects[o.id]
        if not have then
            a.objects[#a.objects + 1] = o
        elseif not have.pin then
            have.pin = o.pin
        elseif o.pin then
            have.pin.all = o.pin.all
        end
    end
    for _, q in ipairs(a.quests) do quests[q.quest] = true end
    for _, q in ipairs(b.quests) do
        if not quests[q.quest] then a.quests[#a.quests + 1] = q end
    end
    local containers = {}
    for _, c in ipairs(a.containers) do containers[c.id] = true end
    for _, c in ipairs(b.containers) do
        if not containers[c.id] then a.containers[#a.containers + 1] = c end
    end
    return a
end

-- Neither source changes during a session, and an item can drop from hundreds of creatures, so an item is looked up
-- once; callers copy what they change. The 50 items with sources used last are kept, most recent last in order (250
-- pages held 7 MB); an item without any stays known for good
local SOURCES_KEPT = 50
local cache, order, cachedWithQuestie = {}, {}, nil
function CS:GetItemSources(itemID)
    if not itemID then return nil end
    -- QuestieDB showing up later (loaded on demand) starts the cache over
    local questie = self:HasQuestieDB()
    if questie ~= cachedWithQuestie then
        wipe(cache)
        wipe(order)
        cachedWithQuestie = questie
    end
    local hit = cache[itemID]
    if hit == nil then
        hit = Merge(BuiltinLookup(itemID), questie and Lookup(self, itemID) or nil)
        if hit and #hit.drops + #hit.vendors + #hit.objects + #hit.quests + #hit.containers == 0 then hit = nil end
        cache[itemID] = hit or false
    end
    if hit then
        for i = #order, 1, -1 do
            if order[i] == itemID then
                table.remove(order, i)
                break
            end
        end
        order[#order + 1] = itemID
        if #order > SOURCES_KEPT then cache[table.remove(order, 1)] = nil end
    end
    return hit or nil
end
