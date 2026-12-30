-- Craftseeker recipes: where to get things: places, trainers, creatures seen, vendors and prices
local _, CS = ...
local private = CS.private
local Recorded = private.Recorded

local FACTION_CODE = { Alliance = 1, Horde = 2 }

function CS.PlayerFaction()
    return FACTION_CODE[UnitFactionGroup("player")] or 0
end

-- True when the entry (faction code 0 = both or unknown) is open to this character
local function ForMe(faction, mine)
    return faction == 0 or faction == mine
end
CS.ForMe = ForMe

-- A map's name as rows spell it; the built-in data has Dalaran, a zone without a map, as its area's id, negative
local function MapName(uiMap)
    if uiMap and uiMap < 0 then return C_Map.GetAreaInfo(-uiMap) end
    local info = uiMap and uiMap > 0 and C_Map.GetMapInfo(uiMap)
    return info and info.name and CS.ZoneSpelling(info.name) or nil
end

-- Whether a trainer or vendor serves this character: the faction players saw when speaking to it, else the listed one,
-- else QuestieDB's. Listed 0 often means unknown: trainers outside the built-in lists never had theirs recorded
local function ServesMe(npc, listed, mine)
    local side = CS:SeenNpcFaction(npc) or listed ~= 0 and listed or CS:QuestieNpcSide(npc)
    return not side or side == 3 or side == mine
end

-- Trainers or vendors players saw, this character's faction only: { npc, name, zone, copper[, stack] }
local function SeenNpcs(list, width)
    if not list then return nil end
    local mine, out = CS.PlayerFaction(), {}
    for i = 1, #list, width do
        if ServesMe(list[i], list[i + 2], mine) then
            -- the client's own language first: some baked names came from other-language recordings
            out[#out + 1] = { npc = list[i], name = CS:NpcName(list[i]) or list[i + 1], zone = MapName(list[i + 3]),
                copper = list[i + 4], stack = width == 6 and list[i + 5] or nil, pin = CS:GetPin(list[i]) }
        end
    end
    return #out > 0 and out or nil
end

-- Where an NPC stands, for a map pin: { uiMap, x, y } with x and y from 0 to 1, or nil
function CS:GetPin(npcID)
    local p = npcID and self.BUILTIN_PINS and self.BUILTIN_PINS[npcID]
    if p then return { p[1], p[2] / 1000, p[3] / 1000 } end
end

-- How zones are compared: sources differ in capitals and in a leading article ("Deadmines", "The Deadmines"; the German
-- map's "Das Brachland" is "Brachland" in the game's text), which no two places differ in
local LEADING = { ["the "] = true, ["der "] = true, ["die "] = true, ["das "] = true }
function CS.ZoneKey(zone)
    zone = zone:lower()
    return LEADING[zone:sub(1, 4)] and zone:sub(5) or zone
end

-- A zone's name as this client has it, from its name in any of the game's languages: a player who changes their client's
-- language keeps and shares names in the old one. Second, true when it was another language's, false when ours; nil for
-- one the game's tables lack, which comes back as it is. A village, cave or inn comes as the zone around it: versions to
-- 1.11.0 saved those where the game's text names them. No name (nil) for a cave or inn only another language calls so,
-- and for one with a digit or "@" that no table has: damaged text
do
    local ARTICLES = { the = true, les = true, las = true, los = true, la = true, le = true, el = true, die = true,
        der = true, das = true, os = true, as = true }
    local MAX_KNOWN = 4000 -- made-up names can't fill memory
    local known, foreign, count, knownFor = {}, {}, 0, nil
    local spelled, spellings, spelledFor = {}, 0, nil

    local function Key(zone)
        -- A to Z only: what else counts as a capital depends on the system, and would break letters of several bytes
        zone = zone:gsub("[A-Z]", string.lower)
        local first, rest = zone:match("^([a-z]+) (.+)$")
        if first and ARTICLES[first] then return rest end
        return (zone:gsub("^l'(.)", "%1"))
    end

    -- An area's name as shown, nil when the game has none. Listed as "area", or "area:uiMap" where some language's zone map
    -- spells it another way ("Sombrivage", the area "Sombrivage (Darkshore)"): the map's spelling is shown, as ZoneHere has
    -- it. Second, the area's own name
    local function Shown(id, uiMap)
        local name = C_Map.GetAreaInfo(tonumber(id))
        if not name or CS.IsSecret(name) or name == "" then return nil end
        local info = uiMap ~= "" and C_Map.GetMapInfo(tonumber(uiMap))
        return info and info.name ~= "" and info.name or name, name
    end

    -- The first of the areas listed that the game names. Second, whether one has the key we look for
    local function Named(areas, zone, key)
        local first
        for id, uiMap in areas:gmatch("(%d+):?(%d*)") do
            local shown, name = Shown(id, uiMap)
            if shown then
                if Key(shown) == key then
                    -- "Les Hinterlands" is ours but for its article
                    local article = zone:lower():match("^(%l+) ")
                    if ARTICLES[article] and (article == "the") ~= (GetLocale():sub(1, 2) == "en")
                        and article ~= shown:lower():match("^(%l+) ") then return shown, false end
                    return zone, true
                end
                if Key(name) == key then return shown, true end
                first = first or shown
            end
        end
        return first, false
    end

    -- What the game's tables have under a key, or ""
    local function Entry(key)
        local names = CS.ZONE_NAMES
        local _, last = names:find("\n" .. key .. "=", 1, true)
        return last and names:match("^[^\n]*", last + 1) or ""
    end

    local function Find(zone)
        if not CS.ZONE_NAMES then return zone end
        local key = Key(zone)
        local at = Entry(key)
        if at ~= "" then
            -- the areas of that name, the languages that name an instance, cave or inn so, and after ">" the zone it is in
            local own, around = at:match("^([^>]*)>?(.*)$")
            local name, ours = Named(own, zone, key)
            if not ours and own:find(GetLocale():sub(1, 2), 1, true) then name, ours = zone, true end
            return Named(around) or name, not ours
        end
        if zone:find("[0-9@]") then return nil end
        -- no English place name has other letters
        if GetLocale():sub(1, 2) == "en" and zone:find("[\128-\255]") then return nil, true end
        return zone
    end

    function CS.ZoneName(zone)
        if knownFor ~= CS.ZONE_NAMES then known, foreign, count, knownFor = {}, {}, 0, CS.ZONE_NAMES end
        local name = known[zone]
        if name == nil then
            if count >= MAX_KNOWN then known, foreign, count = {}, {}, 0 end
            name, foreign[zone] = Find(zone)
            known[zone], count = name or false, count + 1
        end
        return name or nil, foreign[zone]
    end

    -- A zone as the game spells it, for showing: sources add or leave out "The" ("The Wailing Caverns"), and only the
    -- game's own spelling has a dungeon's icon. What is saved and shared stays as it came
    function CS.ZoneSpelling(zone)
        if spelledFor ~= CS.ZONE_NAMES then spelled, spellings, spelledFor = {}, 0, CS.ZONE_NAMES end
        local name = spelled[zone]
        if name then return name end
        if spellings >= MAX_KNOWN then spelled, spellings = {}, 0 end
        name = zone
        if CS.ZONE_NAMES then
            for id, uiMap in Entry(Key(zone)):match("^[^>]*"):gmatch("(%d+):?(%d*)") do
                local shown = Shown(id, uiMap)
                if shown and CS.ZoneKey(shown) == CS.ZoneKey(zone) then
                    name = shown
                    break
                end
            end
        end
        spelled[zone], spellings = name, spellings + 1
        return name
    end

    CS.PlaceKey = Key
    function CS.IsPlaceListed(zone)
        return CS.ZONE_NAMES ~= nil and Entry(Key(zone)) ~= ""
    end
end

-- Whether a name is no zone's though some record has it as one: a place inside a zone, as a crypt or a cave, or a name
-- neither our tables nor the game's areas have, as two joined by a damaged copy. Those areas are read after login
do
    local MAX_KNOWN = 4000
    local parts, count, partsFor, areasFor = {}, 0, nil, nil
    function CS.IsZonePart(zone)
        local names, areas = CS.ZONE_PARTS, CS.gameAreas
        if partsFor ~= names or areasFor ~= areas or count >= MAX_KNOWN then
            parts, count, partsFor, areasFor = {}, 0, names, areas
        end
        local part = parts[zone]
        if part == nil then
            local key = CS.PlaceKey(zone)
            part = names ~= nil and (names:find("\n" .. key .. "\n", 1, true) ~= nil
                or areas ~= nil and not areas[key] and not CS.IsPlaceListed(zone))
            parts[zone], count = part, count + 1
        end
        return part
    end
end

-- The zone under the player on a continent's map, or nil
local function ZoneUnder(map)
    local ok, pos = pcall(C_Map.GetPlayerMapPosition, map, "player")
    if not ok or not pos then return nil end
    local x, y = pos:GetXY()
    if not x or CS.IsSecret(x, y) then return nil end
    local info = C_Map.GetMapInfoAtPosition(map, x, y)
    return info and info.mapType == Enum.UIMapType.Zone and info.name ~= "" and info.name or nil
end

-- The zone the player is in, as the map has it: the game's text names some towns, inns and caves instead. Instances
-- have no map of their own, and some caves and ways into a dungeon show only the continent's: those go by the text, or
-- where that is no zone ("Sunken Hollow") by the player's spot; nil when that tells none either
function CS.ZoneHere()
    local map = not IsInInstance() and C_Map.GetBestMapForUnit("player")
    local info = map and not CS.IsSecret(map) and C_Map.GetMapInfo(map)
    if info and info.mapType == Enum.UIMapType.Zone and info.name ~= "" then return info.name end
    local text = GetRealZoneText()
    local zone = text and CS.ZoneName(text) or text
    if info and zone and CS.IsZonePart(zone) then return ZoneUnder(map) end
    return zone
end

-- The same as rows spell it, for showing and comparing
function CS.ZoneHereShown()
    local here = CS.ZoneHere()
    return here and CS.ZoneSpelling(here)
end

local NO_PINS = {}
-- Of the pins given, and the others in their .all, the one in the first of the zones that has any, and which
-- zone that is: a row's pin lands where its zone column says. The first given alone when none of the zones has one
function CS.PinIn(zones, ...)
    local first, at = nil, {}
    local function Add(pin)
        local name = MapName(pin[1])
        local key = name and CS.ZoneKey(name)
        if key and not at[key] then at[key] = pin end
    end
    for i = 1, select("#", ...) do
        local pin = select(i, ...)
        if pin then
            first = first or pin
            Add(pin)
            for _, other in ipairs(pin.all or NO_PINS) do Add(other) end
        end
    end
    for i, zone in ipairs(first and zones or NO_PINS) do
        local pin = at[CS.ZoneKey(zone)]
        if pin then return pin, i end
    end
    return first
end

-- Adds a pin in thousandths to a list that keeps one per map, for PinIn
local function AddPin(all, p)
    for _, had in ipairs(all) do
        if had[1] == p[1] then return end
    end
    all[#all + 1] = { p[1], p[2] / 1000, p[3] / 1000, all = all }
end

-- Azeroth, its continents and Dalaran, which the built-in data names where it knows no better
local DALARAN = 279 -- the village's area; the dungeon City of Dalaran has one of the same name
local WIDE, wide = { [947] = true, [1414] = true, [1415] = true, [-DALARAN] = true }, nil
local function IsWide(zone)
    if not wide then
        wide = {}
        for uiMap in pairs(WIDE) do wide[MapName(uiMap) or 0] = true end
    end
    return wide[zone] or CS.IsZonePart(zone)
end
-- A continent, or a place inside a zone: never listed as one
function CS.IsNoZone(zone)
    return IsWide(zone) and zone ~= C_Map.GetAreaInfo(DALARAN)
end

-- Zone lists as one, each place once as first spelled; a continent, "Dalaran" or a place inside a zone only when that is
-- all there is. "?" is what earlier versions saved while the game had no zone
function CS.JoinZones(...)
    local out, has, zoned = {}, { ["?"] = true, [""] = true }, false
    for i = 1, select("#", ...) do
        for _, zone in ipairs((select(i, ...)) or {}) do
            local key = CS.ZoneKey(zone)
            if not has[key] then
                out[#out + 1], has[key] = zone, true
                zoned = zoned or not IsWide(zone)
            end
        end
    end
    for i = zoned and #out or 0, 1, -1 do
        if IsWide(out[i]) then table.remove(out, i) end
    end
    return out
end

-- Where a creature is, from the built-in data: zone names, or an instance name; a continent only when neither it nor
-- QuestieDB knows the zone
function CS:GetPlaces(npcID)
    local p = self.BUILTIN_PLACES and self.BUILTIN_PLACES[npcID]
    if type(p) == "string" then return { CS.ZoneSpelling(CS.ZoneName(p) or p) } end
    local out, continent = {}, nil
    for _, uiMap in ipairs(p or {}) do
        if WIDE[uiMap] then continent = MapName(uiMap) else out[#out + 1] = MapName(uiMap) end
    end
    return #out == 0 and continent and (self:NpcZones(npcID) or { continent }) or out
end

-- Whether a quest teaches a recipe, by the built-in list
local recipeQuests, recipeQuestsOf
function CS:IsRecipeQuest(id)
    if not recipeQuests or recipeQuestsOf ~= self.BUILTIN_QUESTS then
        recipeQuests, recipeQuestsOf = {}, self.BUILTIN_QUESTS
        for _, q in pairs(self.BUILTIN_QUESTS or {}) do
            for i = 1, #q, 7 do recipeQuests[q[i]] = true end
        end
    end
    return recipeQuests[id] == true
end

-- A quest as we or another player recorded it, ours first: { name, giver npcID }, either may be nil
local function RecordedQuest(self, id)
    local name, giver
    local function Take(q)
        if not q then return end
        name, giver = name or q.n ~= "" and q.n or nil, giver or q.o
    end
    Take(self.data.quests[id])
    if not (name and giver) then
        for _, peer in pairs(self:Copies()) do
            Take(peer.quests and peer.quests[id])
            if name and giver then break end
        end
    end
    return name, giver
end

-- Quests that teach a recipe, this character's faction only: { quest, name, giver, zone, level }
function CS:GetRecipeQuests(recipeID)
    local q = self.BUILTIN_QUESTS and self.BUILTIN_QUESTS[recipeID]
    if not q then return nil end
    local mine, out = self.PlayerFaction(), {}
    for i = 1, #q, 7 do
        if ForMe(q[i + 4], mine) then
            local e = { quest = q[i], name = q[i + 1] ~= "" and q[i + 1] or nil, giver = q[i + 2] ~= "" and q[i + 2] or nil,
                zone = MapName(q[i + 3]), level = q[i + 5] > 0 and q[i + 5] or nil, pin = self:GetPin(q[i + 6]) }
            -- AllTheThings lacks a few (the Wild Leather quests): players' records, QuestieDB's, else the game's title
            if not (e.name and e.giver) then
                local name, giver = RecordedQuest(self, q[i])
                e.name = e.name or name
                if giver and not e.giver then
                    local who, zones = self:SeenNpc(giver), self:GetPlaces(giver) or {}
                    e.giver = self:NpcName(giver) or who.name
                    e.zone = zones[1] or who.zones[1] or e.zone
                    e.pin = CS.PinIn(zones[1] and zones or who.zones, self:GetPin(giver), who.pin) or e.pin
                end
            end
            local more = not (e.name and e.giver) and self:QuestieQuest(q[i])
            if more then
                e.name, e.giver = e.name or more.name, e.giver or more.giver
                e.zone, e.pin = e.zone or more.zone, e.pin or more.pin
            end
            e.name = e.name or C_QuestLog.GetTitleForQuestID(q[i]) or ("Quest " .. q[i])
            out[#out + 1] = e
        end
    end
    return #out > 0 and out or nil
end

-- Trainers players spoke to, ours and other Craftseeker users': [recipeID] = { npc, name, faction, uiMap, copper, ... },
-- rebuilt when either changes
function CS:GetTrainers(recipeID)
    local built, seen = self.BUILTIN_TRAINERS and self.BUILTIN_TRAINERS[recipeID], Recorded(self)[recipeID]
    if not seen then return SeenNpcs(built, 5) end
    -- the built-in list first; players' records add the trainers it lacks
    local flat, has = {}, {}
    for i = 1, #(built or {}), 5 do
        has[built[i]] = true
        for k = 0, 4 do flat[#flat + 1] = built[i + k] end
    end
    for i = 1, #seen, 5 do
        if not has[seen[i]] then
            for k = 0, 4 do flat[#flat + 1] = seen[i + k] end
        end
    end
    return SeenNpcs(flat, 5)
end

-- For a trainer recipe no one saw taught that the profession's regular trainers teach (BUILTIN_TRAINED_BY 1): those
-- trainers seen teaching recipes of its skill or higher. Specializations and special trainers get none.
-- Built once: [profession] = { [npc] = { highest skill taught, row offset in a recipe's list, that list } }
local teachers
function CS:LikelyTrainers(recipeID)
    local rec, row = self.recipes[recipeID], self:LearnRow(recipeID)
    if not (rec and rec.p and row and self.BUILTIN_TRAINED_BY and self.BUILTIN_TRAINED_BY[recipeID] == 1) then return nil end
    if not teachers then
        teachers = {}
        for id, list in pairs(self.BUILTIN_TRAINERS or {}) do
            local r, lr = self.recipes[id], self:LearnRow(id)
            if r and r.p and lr then
                local byNpc = teachers[r.p] or {}
                teachers[r.p] = byNpc
                for i = 1, #list, 5 do
                    local t = byNpc[list[i]]
                    if not t or lr[1] > t[1] then byNpc[list[i]] = { lr[1], i, list } end
                end
            end
        end
    end
    -- ranks teach in bands (apprentice to 75, journeyman 150, expert 225, artisan 300): one seen teaching anything
    -- in the recipe's band teaches the whole band
    local s = row[1]
    local floor = s <= 75 and 0 or s <= 150 and 76 or s <= 225 and 151 or 226
    local flat = {}
    for _, t in pairs(teachers[rec.p] or {}) do
        if t[1] >= floor then
            local l, i = t[3], t[2]
            -- the price differs per recipe, so none is shown
            for k = 0, 3 do flat[#flat + 1] = l[i + k] end
            flat[#flat + 1] = 0
        end
    end
    return SeenNpcs(flat, 5)
end

-- Creatures whose corpses count even when they held nothing counted: a rate needs every try. Without one that gave
-- something, such corpses say nothing, and there are very many
function CS:CountsEmpty(npc)
    return self:IsRelevantNpc(npc) or self:HasFinds(npc)
end

-- Creatures whose blanks we fill: any a rate row can show, and built-in vendors and trainers
function CS:IsSourceNpc(npc)
    if not self.sourceNpcs then
        local set = {}
        for _, list in pairs(self.BUILTIN_VENDORS or {}) do
            for i = 1, #list, 6 do set[list[i]] = true end
        end
        for _, list in pairs(self.BUILTIN_TRAINERS or {}) do
            for i = 1, #list, 5 do set[list[i]] = true end
        end
        for _, list in pairs(self.BUILTIN_GATHER or {}) do
            for i = 1, #list, 5 do
                if list[i] == 1 then set[list[i + 1]] = true end
            end
        end
        self:AddBakedGathered("k", set)
        for id in ((self.BUILTIN_PLAYER_SOURCES or {})[2] or ""):gmatch(",k(%d+)") do set[tonumber(id)] = true end
        self.sourceNpcs = set
    end
    return self.sourceNpcs[npc] or self:IsRelevantNpc(npc) or self.data.npcs[npc] ~= nil or self:HasFinds(npc)
end

local SEEN_RANK = { "Elite", "Rare Elite", "Boss", "Rare" }

-- Keeps the lowest number players gave and the lowest a different player gave, so one player alone can't set that one
local function Note(t, n, who)
    if who == t.who then
        t.first = math.min(t.first, n)
    elseif not t.first or n < t.first then
        t.first, t.who, t.second = n, who, t.first
    elseif not t.second or n < t.second then
        t.second = n
    end
end

-- What we and other Craftseeker users saw of a creature: name, "lo-hi" level, zones (most seen first), pin (its .all
-- has one per map), and the lowest (sureLo) and highest (sureHi) level that we or two players saw.
-- Kept until players' data changes or we learn the creature again: a table can ask for hundreds of creatures per redraw.
-- An arrival forgets only the creatures whose texts it changed, by what was last read of each install
local seenCache, seenZones, seenFaction, seenLevels, seenRanks, seenVersion = {}, {}, {}, {}, {}, nil
local seenGeneration = 0 -- grows whenever an answer may have been forgotten
local seenNpcsOf, seenWho, seenLean = {}, {}, nil

-- Last session's zones and levels: [npc] = "level:sureLo:sureHi:zone,zone", used once the copies they were read of are
-- read again (keptOn) and split when asked for; forgotten with the rest
local kept, keptKey, keptNames, keptOn, keptFull = nil, nil, nil, false, false

-- nil forgets every creature
function CS:ForgetSeenNpc(npc)
    seenGeneration = seenGeneration + 1
    if kept then
        if npc then kept[npc] = nil else kept = nil end
    end
    for _, answers in ipairs({ seenCache, seenZones, seenFaction, seenLevels, seenRanks }) do
        if npc then answers[npc] = nil else wipe(answers) end
    end
end

local NONE = {}
local function Forget(old, new, all)
    local late = keptOn and kept
    if not (late or next(seenCache) or next(seenZones) or next(seenFaction) or next(seenLevels) or next(seenRanks)) then return end
    local function Drop(npc)
        seenCache[npc], seenZones[npc], seenFaction[npc], seenLevels[npc], seenRanks[npc] = nil, nil, nil, nil, nil
        if late then late[npc] = nil end
    end
    old, new = old or NONE, new or NONE
    for npc, text in pairs(old) do
        if all or new[npc] ~= text then Drop(npc) end
    end
    for npc, text in pairs(new) do
        if all or old[npc] ~= text then Drop(npc) end
    end
end

-- The bake holds each install's creature zones (BUILTIN_INSTALL_ZONES) and their sums (BUILTIN_SEEN_ZONES): a copy we
-- hold newer than its install's part, and our own, takes that part out of the sums and is read instead, as Installs()
-- picks. Reading every copy took the compendium's index about a second
local partOf, partsFor, leanHeld, leanHeldOf, picked = {}, nil, {}, nil, {}
local reading, readingOf = {}, {}

-- An install's part: [npc] = "zone:times,...", read once
local function Part(self, install)
    local parts = self.BUILTIN_INSTALL_ZONES
    if partsFor ~= parts then partOf, partsFor = {}, parts end
    local part = parts and parts[install]
    if not part then return nil end
    local hit = partOf[install]
    if not hit then
        hit = {}
        for npc, zones in part[2]:gmatch("(%d+)=([^;]*)") do hit[tonumber(npc)] = zones end
        partOf[install] = hit
    end
    return hit
end

-- Whether a held copy is read in place of its install's baked part
local function Newer(self, install, copy)
    local part = self.BUILTIN_INSTALL_ZONES and self.BUILTIN_INSTALL_ZONES[install]
    return not part or (copy.stamp or 0) > part[1]
end

-- The compact copies read in place of the bake, kept while the copies read stay the same: { { install, npcs }, ... }
local function LeanHeld(self)
    local lean = self:GetModule("Share").LeanCopies()
    if leanHeldOf ~= lean or partsFor ~= self.BUILTIN_INSTALL_ZONES then
        leanHeld, leanHeldOf = {}, lean
        for install, copy in pairs(lean) do
            if copy.npcs and Newer(self, install, copy) then leanHeld[#leanHeld + 1] = { install, copy.npcs } end
        end
    end
    return leanHeld
end

-- Splits ahead the parts the copies read in their place take out, pausing between installs: split on the first
-- creature read, they took one frame 30 ms. Listed first, as a copy may arrive during a pause
function CS:ReadSeenParts(pause)
    local list = { self.data.install }
    for install, peer in pairs(self.data.peers) do
        if peer.npcs and Newer(self, install, peer) then list[#list + 1] = install end
    end
    for _, e in ipairs(LeanHeld(self)) do list[#list + 1] = e[1] end
    for _, install in ipairs(list) do
        Part(self, install)
        pause()
    end
end

-- The copies read in place of their parts: { { npcs, part or false }, ... }, kept while the copies stay the same
local function Reading(self)
    local peers, lean, version = self.data.peers, LeanHeld(self), self.sourceVersion and self.sourceVersion.shared or 0
    local of = readingOf
    if of[1] ~= peers or of[2] ~= lean or of[3] ~= version or of[4] ~= partsFor then
        reading, readingOf = {}, { peers, lean, version, partsFor }
        for install, peer in pairs(peers) do
            if peer.npcs and Newer(self, install, peer) then reading[#reading + 1] = { peer.npcs, Part(self, install) or false } end
        end
        for _, e in ipairs(lean) do
            if not peers[e[1]] then reading[#reading + 1] = { e[2], Part(self, e[1]) or false } end
        end
    end
    return reading
end

-- A copy that came to be read in place of its part, or gave way to it, changes all of its creatures and the part's
local function Swap(self)
    local now = {}
    for install, peer in pairs(self.data.peers) do
        if Newer(self, install, peer) then now[install] = peer.npcs or NONE end
    end
    for _, e in ipairs(LeanHeld(self)) do
        if not self.data.peers[e[1]] then now[e[1]] = e[2] end
    end
    for install, npcs in pairs(now) do
        if not picked[install] then
            Forget(npcs, Part(self, install), true)
        end
    end
    for install, npcs in pairs(picked) do
        if not now[install] then Forget(npcs, Part(self, install), true) end
    end
    picked = now
end

local SeenZones -- SeenNpcZones' read, below

local SEEN_FORMAT = 1 -- raised by hand when the answers or their saved form change within a version
local LOGOUT_MS = 250 -- at most, reading what arriving copies made us forget: no one sees a frame then

-- What the answers depend on besides our own records, which forget theirs: the copies held and baked, the version, the
-- language, the client
local function SeenKey(self)
    local key = { SEEN_FORMAT, C_AddOns.GetAddOnMetadata("Craftseeker", "Version") or "?", self.READ_DATA or "?",
        GetLocale(), (select(2, GetBuildInfo())), self.data.install or "?" }
    for _, copies in ipairs({ self.data.peers, self.data.lean, self.BUILTIN_INSTALL_ZONES or NONE }) do
        local n, sum = 0, 0
        for install, copy in pairs(copies) do
            n, sum = n + 1, sum + (tonumber(install, 16) or 0) % 1000003 * ((copy.stamp or copy[1] or 0) % 1000033 + 1)
        end
        key[#key + 1], key[#key + 2] = n, ("%.0f"):format(sum)
    end
    return table.concat(key, ":")
end

-- At logout and reload: the copies saved beside them are the ones the next login reads, so it need not work these out
-- again
function CS:KeepSeen()
    local data = self.data
    data.seen = nil
    if not (self:GetModule("Share").LeanCurrent() and C_Map.GetAreaInfo(1)) then return end
    self:SeenGeneration()
    local untilMs, full = debugprofilestop() + LOGOUT_MS, true
    local function Fill(npcs)
        for npc in pairs(npcs or {}) do
            if not (keptOn and kept and kept[npc]) and not (seenZones[npc] and (seenLevels[npc] or seenCache[npc])) then
                if debugprofilestop() > untilMs then full = false return end
                self:SeenNpcZones(npc)
                self:SeenNpcLevels(npc)
            end
        end
    end
    Fill(self.BUILTIN_SEEN_ZONES)
    Fill(self:GetModule("Share").LeanNpcs())
    for _, peer in pairs(self.data.peers) do Fill(peer.npcs) end
    Fill(self.data.npcs)
    local names, at, out = {}, {}, {}
    local function Id(zone)
        if not at[zone] then
            names[#names + 1] = zone
            at[zone] = #names
        end
        return at[zone]
    end
    if keptOn then
        for npc, text in pairs(kept or {}) do
            out[npc] = text:gsub("[^:]*$", function(ids)
                return (ids:gsub("%d+", function(id) return Id(keptNames[tonumber(id)]) end))
            end)
        end
    end
    for npc, zones in pairs(seenZones) do
        local l = seenLevels[npc] or seenCache[npc]
        if l then
            local ids = {}
            for i, zone in ipairs(zones) do ids[i] = Id(zone) end
            out[npc] = ("%s:%s:%s:%s"):format(l.level or "", l.sureLo or "", l.sureHi or "", table.concat(ids, ","))
        end
    end
    local ok, text = pcall(C_EncodingUtil.SerializeCBOR, { names = names, npcs = out })
    text = ok and text and C_EncodingUtil.CompressString(text)
    data.seen = text and { key = SeenKey(self), data = text, full = full } or nil
end

-- Whether last session's answers are in use and were complete: pages then open fast before the index is done
function CS:SeenKept()
    return keptOn and keptFull and kept ~= nil
end

-- At login, for SeenChanged to take up or drop
function CS:ReadKeptSeen()
    local seen = self.data.seen
    if type(seen) ~= "table" or type(seen.data) ~= "string" then return end
    local ok, read = pcall(function()
        return C_EncodingUtil.DeserializeCBOR(C_EncodingUtil.DecompressString(seen.data))
    end)
    if ok and type(read) == "table" and type(read.npcs) == "table" and type(read.names) == "table" then
        kept, keptNames, keptKey, keptOn = read.npcs, read.names, seen.key, false
        keptFull = seen.full == true
    end
end

-- Moves a creature's kept answers to the session's; false when there are none
local function TakeKept(npc)
    local text = keptOn and kept and kept[npc]
    if not text then return false end
    kept[npc] = nil
    local level, lo, hi, ids = text:match("^([^:]*):(%d*):(%d*):(.*)$")
    local zones = {}
    for id in ids:gmatch("%d+") do zones[#zones + 1] = keptNames[tonumber(id)] end
    seenZones[npc] = zones
    seenLevels[npc] = { level = level ~= "" and level or nil, sureLo = tonumber(lo), sureHi = tonumber(hi) }
    return true
end

-- Stored copies are replaced whole, never changed in place, so a new npcs table is the only sign of a change
local function SeenChanged(self)
    local peers = self.data.peers
    for install in pairs(seenWho) do
        if not peers[install] then
            Forget(seenNpcsOf[install], nil)
            seenNpcsOf[install], seenWho[install] = nil, nil
        end
    end
    for install, peer in pairs(peers) do
        local who = peer.from or install
        if seenNpcsOf[install] ~= peer.npcs or seenWho[install] ~= who then
            -- another sender changes which looks count as a second player's
            Forget(seenNpcsOf[install], peer.npcs, seenWho[install] ~= nil and seenWho[install] ~= who)
            seenNpcsOf[install], seenWho[install] = peer.npcs, who
        end
    end
    local lean = self:GetModule("Share").LeanNpcs()
    if lean ~= seenLean then
        Forget(seenLean, lean)
        seenLean = lean
    end
    Swap(self)
    if kept and not keptOn and self:GetModule("Share").LeanCurrent() then
        if keptKey == SeenKey(self) then keptOn = true else kept = nil end
    end
end

local function SeenCurrent(self)
    local version = self.sourceVersion and self.sourceVersion.shared or 0
    if seenVersion ~= version then
        SeenChanged(self)
        seenVersion = version
        seenGeneration = seenGeneration + 1
    end
end

-- Unchanged while every SeenNpc answer stays the same, so a page drawn again need not ask for each of its rows
function CS:SeenGeneration()
    SeenCurrent(self)
    return seenGeneration
end

-- The levels of one creature, added up text by text from our own record
local levels = { lows = {}, highs = {} }
local function StartLevels(own)
    levels.lo, levels.hi = own and own.lo, own and own.hi
    wipe(levels.lows)
    wipe(levels.highs)
end
local function AddLevels(lo, hi, who)
    if lo then Note(levels.lows, lo, who) end
    if hi then Note(levels.highs, -hi, who) end
    if lo and (not levels.lo or lo < levels.lo) then levels.lo = lo end
    if hi and (not levels.hi or hi > levels.hi) then levels.hi = hi end
end
-- "lo-hi", then the lowest and highest that we or two players saw
local function EndLevels(own)
    local lo, hi, low, high = levels.lo, levels.hi, levels.lows.second, levels.highs.second
    local sureLo, sureHi = own and own.lo, own and own.hi
    if low then sureLo = math.min(sureLo or low, low) end
    if high then sureHi = math.max(sureHi or -high, -high) end
    return lo and (hi and hi > lo and (lo .. "-" .. hi) or tostring(lo)) or nil, sureLo, sureHi
end

-- A number in a creature's text, 0 for none, as ReadNpc has it
local function Known(text)
    local n = tonumber(text)
    return n ~= 0 and n or nil
end

function CS:SeenNpc(npc)
    if seenVersion ~= (self.sourceVersion and self.sourceVersion.shared or 0) then SeenCurrent(self) end
    local hit = seenCache[npc]
    if hit then return hit end
    local own = self.data.npcs[npc]
    local name, pins = own and own.n, {}
    if own and own.p then AddPin(pins, own.p) end
    local rank, faction = own and own.r, own and own.f
    -- SeenNpcLevels' answer, when there is one, saves working them out again
    local known = seenLevels[npc] or TakeKept(npc) and seenLevels[npc]
    if not known then StartLevels(own) end
    -- ReadNpc's answers without its zones, which SeenZones reads, and the name only until one is found
    local pinned
    local function Add(who, lo, hi, pin, r, f)
        -- players on one spot give one pin: the last is looked at once
        if pin ~= pinned then
            local m, x, y = pin:match("^@(%d+):(%d+):(%d+)$")
            m, x, y = tonumber(m), tonumber(x), tonumber(y)
            if m and x > 0 and x < 1000 and y > 0 and y < 1000 then AddPin(pins, { m, x, y }) end
            pinned = pin
        end
        rank, faction = rank or Known(r), faction or Known(f)
        if not known then AddLevels(Known(lo), Known(hi), who) end
    end
    -- by sender like SharedProof, so one player's several installs count once
    for install, peer in pairs(self.data.peers) do
        local text = peer.npcs and peer.npcs[npc]
        if text then
            if not name then name = self.ReadNpc(text, true).n end
            local lo, hi, pin, r, f = text:match("^[^,]*,([^,]*),([^,]*),([^,;]*)[^;]*;?([^,]*),?(.*)$")
            if lo then Add(peer.from or install, lo, hi, pin, r, f) end
        end
    end
    -- hundreds of players' texts in one, read in one go: taking each out first took half as long again
    local lean = self:GetModule("Share").LeanNpcs()[npc] or ""
    if not name then
        for text in lean:gmatch("\t([^\n]*)") do
            name = self.ReadNpc(text, true).n
            if name then break end
        end
    end
    for who, lo, hi, pin, r, f in lean:gmatch("([^\t\n]*)\t[^,\n]*,([^,\n]*),([^,\n]*),([^,;\n]*)[^;\n]*;?([^,\n]*),?([^\n]*)") do
        Add(who, lo, hi, pin, r, f)
    end
    if not known then
        local level, sureLo, sureHi = EndLevels(own)
        known = { level = level, sureLo = sureLo, sureHi = sureHi }
    end
    local zones = seenZones[npc] or TakeKept(npc) and seenZones[npc] or SeenZones(self, npc)
    hit = { name = name, level = known.level, zones = zones, pin = pins[1],
        rank = SEEN_RANK[rank or 0], faction = faction, sureLo = known.sureLo, sureHi = known.sureHi }
    seenCache[npc] = hit
    return hit
end

-- SeenNpc(npc).zones, reading only each text's zones: the compendium asks this of thousands of creatures, and whole
-- reads took twice the time. Kept and forgotten with SeenNpc's answers
function CS:SeenNpcZones(npc)
    -- checked here first: a call more per creature slowed the compendium's index
    if seenVersion ~= (self.sourceVersion and self.sourceVersion.shared or 0) then SeenCurrent(self) end
    local hit = seenCache[npc]
    if hit then return hit.zones end
    return seenZones[npc] or TakeKept(npc) and seenZones[npc] or SeenZones(self, npc)
end

-- 160,000 creature texts held 3,600 different zone lists, so each is read once: { zone, times, ..., as = the same as a
-- baked part has it }
local MAX_LISTS = 8000 -- kept at most, then started over
local zoneLists, zoneAt, listCount, listsFor = {}, {}, 0, nil
local function ZoneList(self, text)
    local key = text:match("^[^,]*,[^,]*,[^,]*,[^,;]*([^;]*)") or ""
    if listsFor ~= self.BUILTIN_SEEN_ZONE_NAMES or listCount >= MAX_LISTS then
        zoneLists, listCount, listsFor = {}, 0, self.BUILTIN_SEEN_ZONE_NAMES
        zoneAt = {}
        for at, zone in ipairs(listsFor or NONE) do zoneAt[zone] = at end
    end
    local list = zoneLists[key]
    if list then return list end
    list = {}
    for zone, n in pairs(self.ReadNpcZones(text)) do
        list[#list + 1] = zone
        list[#list + 1] = n
    end
    zoneLists[key], listCount = list, listCount + 1
    -- a zone the bake lacks has no number: never the same as a part
    local ats, times = {}, {}
    for i = 1, #list, 2 do
        local at = zoneAt[list[i]]
        if not at then return list end
        ats[#ats + 1], times[at] = at, list[i + 1]
    end
    table.sort(ats)
    for i, at in ipairs(ats) do ats[i] = at .. ":" .. times[at] end
    list.as = table.concat(ats, ",")
    return list
end

function SeenZones(self, npc)
    local own = self.data.npcs[npc]
    local times = {}
    local function Saw(zone, n)
        -- the bake's names are English
        zone = CS.ZoneSpelling(CS.ZoneName(zone) or zone)
        times[zone] = (times[zone] or 0) + n
    end
    for zone, n in pairs(own and own.z or {}) do Saw(zone, n) end
    local names, sum = self.BUILTIN_SEEN_ZONE_NAMES, self.BUILTIN_SEEN_ZONES and self.BUILTIN_SEEN_ZONES[npc]
    for at, n in (sum or ""):gmatch("(%d+):(%d+)") do Saw(names[tonumber(at)], tonumber(n)) end
    for _, e in ipairs(Reading(self)) do
        local text = e[1][npc]
        if text then
            local list, part = ZoneList(self, text), e[2] and e[2][npc] or ""
            -- most hold what the bake had of them, and nothing is to change
            if list.as ~= part then
                for i = 1, #list, 2 do Saw(list[i], list[i + 1]) end
                for at, n in part:gmatch("(%d+):(%d+)") do Saw(names[tonumber(at)], -tonumber(n)) end
            end
        end
    end
    local mine = self.data.install and Part(self, self.data.install)
    for at, n in (mine and mine[npc] or ""):gmatch("(%d+):(%d+)") do Saw(names[tonumber(at)], -tonumber(n)) end
    local zones = {}
    for zone, n in pairs(times) do
        if n > 0 then zones[#zones + 1] = zone end
    end
    -- ties by name: the sums come in another order than the copies did
    table.sort(zones, function(a, b) return times[a] > times[b] or times[a] == times[b] and a < b end)
    seenZones[npc] = zones
    return zones
end

-- SeenNpc's level, sureLo and sureHi alone, for CS.SeenLevel. Kept and forgotten with SeenNpc's answers
function CS:SeenNpcLevels(npc)
    if seenVersion ~= (self.sourceVersion and self.sourceVersion.shared or 0) then SeenCurrent(self) end
    local hit = seenCache[npc] or seenLevels[npc] or TakeKept(npc) and seenLevels[npc]
    if hit then return hit end
    local own = self.data.npcs[npc]
    StartLevels(own)
    for install, peer in pairs(self.data.peers) do
        local text = peer.npcs and peer.npcs[npc]
        local lo, hi = (text or ""):match("^[^,]*,([^,]*),([^,]*),")
        if lo then AddLevels(Known(lo), Known(hi), peer.from or install) end
    end
    for who, lo, hi in (self:GetModule("Share").LeanNpcs()[npc] or ""):gmatch("([^\t\n]*)\t[^,\n]*,([^,\n]*),([^,\n]*),[^\n]*") do
        AddLevels(Known(lo), Known(hi), who)
    end
    hit = {}
    hit.level, hit.sureLo, hit.sureHi = EndLevels(own)
    seenLevels[npc] = hit
    return hit
end

-- SeenNpc's rank alone: the bestiary's filter asks it of 4,000 creatures, and reading all players saw of each took the game
-- a second. Few of the compact copies' texts have one, so they are first searched for any. Kept and forgotten with
-- SeenNpc's answers
local RANK_MARKS = {}
for code in ipairs(SEEN_RANK) do RANK_MARKS[code] = ";" .. code end
function CS:SeenNpcRank(npc)
    if seenVersion ~= (self.sourceVersion and self.sourceVersion.shared or 0) then SeenCurrent(self) end
    local hit = seenCache[npc]
    if hit then return hit.rank end
    local known = seenRanks[npc]
    if known ~= nil then return known or nil end
    local own = self.data.npcs[npc]
    local rank = own and own.r
    if not rank then
        for _, peer in pairs(self.data.peers) do
            local text = peer.npcs and peer.npcs[npc]
            rank = text and Known(text:match("^[^,]*,[^,]*,[^,]*,[^;]*;([^,]*)"))
            if rank then break end
        end
    end
    local lean = not rank and self:GetModule("Share").LeanNpcs()[npc]
    if lean then
        local any = false
        for _, mark in ipairs(RANK_MARKS) do any = any or lean:find(mark, 1, true) ~= nil end
        if any then
            for r in lean:gmatch("\t[^,\n]*,[^,\n]*,[^,\n]*,[^;\n]*;([^,\n]*)") do
                rank = Known(r)
                if rank then break end
            end
        end
    end
    rank = SEEN_RANK[rank or 0]
    seenRanks[npc] = rank or false
    return rank
end

-- What a table's row shows of a creature, one column at a time: a sort or a switch asks it of every row, and reading
-- them whole took a page 345 ms. known() gives the game data's zones, asked only when players' don't settle it.
-- The first zone:
function CS:RowZone(npc, known)
    local seen = self:SeenNpcZones(npc)
    local zone = seen[1]
    if zone and zone ~= "?" and zone ~= "" and not IsWide(zone) then return zone end
    local zones = known()
    return (zone and self.JoinZones(seen, zones) or zones)[1]
end

-- Whether the zone with this ZoneKey is among them
function CS:RowInZone(npc, key, known)
    local seen = self:SeenNpcZones(npc)
    for _, zone in ipairs(seen) do
        if CS.ZoneKey(zone) == key and not IsWide(zone) then return true end
    end
    local zones = known()
    for _, zone in ipairs(seen[1] and self.JoinZones(seen, zones) or zones) do
        if CS.ZoneKey(zone) == key then return true end
    end
    return false
end

-- SeenNpc(npc).faction, reading each text only up to the first faction found: every vendor list asks it of each
-- vendor, both factions'. Kept and forgotten with SeenNpc's answers
function CS:SeenNpcFaction(npc)
    if seenVersion ~= (self.sourceVersion and self.sourceVersion.shared or 0) then SeenCurrent(self) end
    local hit = seenCache[npc]
    if hit then return hit.faction end
    local known = seenFaction[npc]
    if known ~= nil then return known or nil end
    local own = self.data.npcs[npc]
    local faction = own and own.f
    local function Read(text)
        return tonumber(text:match("^[^,]*,[^,]*,[^,]*,[^,;]*[^;]*;?[^,]*,?(.*)$"))
    end
    if not faction then
        for _, peer in pairs(self.data.peers) do
            local text = peer.npcs and peer.npcs[npc]
            local f = text and Read(text)
            if f and f ~= 0 then faction = f break end
        end
    end
    if not faction then
        for _, text in (self:GetModule("Share").LeanNpcs()[npc] or ""):gmatch("([^\n]*)\t([^\n]*)") do
            local f = Read(text)
            if f and f ~= 0 then faction = f break end
        end
    end
    seenFaction[npc] = faction or false
    return faction
end

-- Players' name for a creature, else the game's
function CS:SeenNpcName(npc)
    return npc and (self:SeenNpc(npc).name or self:GameNpcName(npc)) or nil
end

-- Quests that players saw offering an item as a reward, for this character's faction (the opposite faction's too with
-- "Show opposite faction" on): { { name, giver, zone, pin, opposite }, ... }
function CS:SeenQuests(itemID)
    local mine = self.PlayerFaction() == 2 and 2 or 1
    local both = self.data.settings.opposite
    local out, seen = {}, {}
    local function Take(id, q, own)
        local ours = q.s == mine or q.s == 3
        if not q.i[itemID] or not (ours or both) then return end
        local had = seen[id]
        if had then
            -- a copy whose name was dropped gives way to one with a name
            if had.unnamed and q.n and q.n ~= "" then had.name, had.unnamed = q.n, nil end
            return
        end
        -- o, never g: older versions saved the creature that took the finished quest as g
        local who = q.o and self:SeenNpc(q.o)
        local zones = q.o and self:GetPlaces(q.o) or {}
        -- ours, then the built-in name: others' saved by older versions may be in another language
        local built = self.BUILTIN_REWARDS and self.BUILTIN_REWARDS[id]
        local name = own and q.n ~= "" and q.n or built and built[1] ~= "" and built[1] or q.n ~= "" and q.n
        local e = { quest = id, name = name or ("Quest " .. id), unnamed = not name,
            giver = q.o and (self:NpcName(q.o) or who.name), zone = zones[1] or (who and who.zones[1]),
            pin = q.o and CS.PinIn(zones[1] and zones or who.zones, self:GetPin(q.o), who.pin), opposite = not ours }
        seen[id] = e
        out[#out + 1] = e
    end
    for id, q in pairs(self.data.quests) do Take(id, q, true) end
    for _, peer in self:Holding("quests", itemID) do
        for id, q in pairs(peer.quests or {}) do Take(id, q) end
    end
    return out
end

-- Other players' loots of an object, kept until their copies change: { order = zones as first read, n = { [zone] =
-- times }, pins = one per map }. A page of nodes read every copy for each node, up to 26 ms; the compendium, which asks
-- for hundreds, only the copies that hold it
local objectTimes, objectTimesFor = {}, nil
local function SharedObjectTimes(self, objectID)
    local version = self.sourceVersion and self.sourceVersion.shared or 0
    if objectTimesFor ~= version then
        wipe(objectTimes)
        objectTimesFor = version
    end
    local hit = objectTimes[objectID]
    if hit then return hit end
    hit = { order = {}, n = {}, pins = {} }
    for _, peer in self:Holding("objects", objectID) do
        local pin = peer.objectPins and peer.objectPins[objectID]
        if pin then AddPin(hit.pins, pin) end
        for zone, n in pairs(peer.objects and peer.objects[objectID] or NONE) do
            if not hit.n[zone] then hit.order[#hit.order + 1] = zone end
            hit.n[zone] = (hit.n[zone] or 0) + n
        end
    end
    objectTimes[objectID] = hit
    return hit
end

-- Where we stood looting an object, then where other Craftseeker users did; either can be nil
function CS:SeenObjectPin(objectID)
    local p = self.data.objectPins[objectID]
    return p and { p[1], p[2] / 1000, p[3] / 1000 } or nil, SharedObjectTimes(self, objectID).pins[1]
end

-- Zones an object was looted in, by us and other Craftseeker users, most loots first. Ours are read live: a loot
-- adds to them in place
function CS:SeenObjectZones(objectID)
    local times = {}
    local function Saw(zone, n)
        zone = CS.ZoneSpelling(zone)
        times[zone] = (times[zone] or 0) + n
    end
    for zone, n in pairs(self.data.objects[objectID] or {}) do Saw(zone, n) end
    -- zones added in the order the copies gave them, so ties sort as they did
    local shared = SharedObjectTimes(self, objectID)
    for _, zone in ipairs(shared.order) do Saw(zone, shared.n[zone]) end
    local out = {}
    for zone in pairs(times) do out[#out + 1] = zone end
    table.sort(out, function(a, b) return times[a] > times[b] end)
    return out
end

-- Zones an item is fished in: built-in ones (no count) and catches by us and other Craftseeker users;
-- { zone, n = catches, own }, most catches first
function CS:FishZones(itemID)
    local own = self.data.sources[itemID] and self.data.sources[itemID].fish or {}
    local times, ours = {}, {}
    local function Caught(zone, n)
        zone = CS.ZoneSpelling(zone)
        times[zone] = (times[zone] or 0) + n
        return zone
    end
    for _, uiMap in ipairs(self.BUILTIN_FISH and self.BUILTIN_FISH[itemID] or {}) do
        local zone = MapName(uiMap)
        if zone then times[zone] = 0 end
    end
    for zone, n in pairs(own) do
        if zone ~= "?" then
            zone = Caught(zone, n)
            ours[zone] = (ours[zone] or 0) + n
        end
    end
    for _, peer in self:Holding("fish", itemID) do
        for zone, n in pairs(peer.fish and peer.fish[itemID] or NONE) do Caught(zone, n) end
    end
    local out = {}
    for zone, n in pairs(times) do out[#out + 1] = { zone = zone, n = n, own = ours[zone] or 0 } end
    table.sort(out, function(a, b)
        if a.n ~= b.n then return a.n > b.n end
        return a.zone < b.zone
    end)
    return out
end

-- This character's rank in Bartering, the Legacy perk that cuts vendor prices (node as in the client's TraitNode).
-- No tree yet is rank 0, as in Blizzard's PlayerSpellsMicroButtonMixin:GetTalentUnlockLevel
local BARTERING_NODE = 110286
function CS.Bartering()
    local config = C_Traits.GetConfigIDByTreeID(Constants.LegacyConsts.LEGACY_TREE_PROFESSIONS_ID)
    local node = config and C_Traits.GetNodeInfo(config, BARTERING_NODE)
    return node and node.activeRank or 0
end

-- Standings that pay the same, by their lowest: full price up to Friendly (5), 10% off at Honored and Revered (6).
-- Measured on Forever's vendors and trainers up to build 71139; nobody had recorded a price at Exalted (8)
local function PriceTier(standing)
    return standing < 6 and 5 or standing < 8 and 6 or 8
end
CS.PriceTier = PriceTier

-- An empty price list by NPC, and the function that adds to it: the first price of each kind stays
local function PriceBook()
    local out = {}
    return out, function(npc, copper, stack, tier, bartering)
        if not copper or copper <= 0 then return end
        local list = out[npc] or {}
        out[npc] = list
        for _, p in ipairs(list) do
            if p.tier == tier and p.bartering == bartering then return end
        end
        list[#list + 1] = { copper = copper, stack = stack, tier = tier, bartering = bartering }
    end
end

-- One item's price texts as read, by the copy's prices table: stored copies are replaced whole, never changed. Read-only:
-- they are handed out as they are. An entry many copies share is read once, in entriesRead by its text: of Simple
-- Wood's 3,674 entries 682 differ
local pricesItem, pricesRead, entriesRead = nil, setmetatable({}, { __mode = "k" }), {}
local function CopyPrices(self, peer, itemID)
    local texts = peer.prices
    local text = texts and texts[itemID]
    if not text then return nil end
    if pricesItem ~= itemID then
        pricesItem = itemID
        wipe(pricesRead)
        wipe(entriesRead)
    end
    local hit = pricesRead[texts]
    if not hit then
        hit = {}
        for entry in text:gmatch("[^,]+") do
            local read = entriesRead[entry]
            if not read then
                read = self.ReadPrices(entry)
                entriesRead[entry] = read
            end
            local npc, p = next(read)
            if npc then hit[npc] = p end
        end
        pricesRead[texts] = hit
    end
    return hit
end

-- What the copies hold of the last item asked for, kept until one changes: walking them all, five times a draw, took a
-- third of a vendor item's page. held is started over for another item or after a change, and then true comes back
local function HeldAnew(self, held, itemID)
    local all, version = self:Copies(), self.sourceVersion and self.sourceVersion.shared or 0
    if held.itemID == itemID and held.copies == all and held.version == version then return false end
    wipe(held)
    held.itemID, held.copies, held.version = itemID, all, version
    return true
end

-- Every price other players saw for an item, as npc, price, npc, price... in Copies' order, each once
local heldPrices = {}
local function HeldPrices(self, itemID)
    local held = heldPrices
    if not HeldAnew(self, held, itemID) then return held end
    local added, n = {}, 0
    for _, peer in self:Holding("prices", itemID) do
        for npc, p in pairs(CopyPrices(self, peer, itemID) or NONE) do
            if not added[p] then
                added[p], held[n + 1], held[n + 2], n = true, npc, p, n + 2
            end
        end
    end
    return held
end

-- The same for costs, the first copy's for each vendor: { by = { [npc] = cost } }
local heldCosts = {}
local function HeldCosts(self, itemID)
    local held = heldCosts
    if not HeldAnew(self, held, itemID) then return held.by end
    held.by = {}
    for _, peer in self:Holding("costs", itemID) do
        for npc, c in pairs(peer.costs and peer.costs[itemID] or NONE) do held.by[npc] = held.by[npc] or c end
    end
    return held.by
end

-- Every price seen for an item: [npc] = { { copper, stack, tier, bartering }, ... }, built-in ones over ours over
-- other users'. One saved before standings were kept has no tier, and counts only where no other price is known
function CS:VendorPrices(itemID)
    local out, Add = PriceBook()
    local stacks, old, keys = {}, {}, {}
    -- only the standings a price holds, lowest first as the first of each kind stays: trying all 24 took 4-9 ms an item
    local function AddSeen(npc, p)
        local s, n = p.s, 0
        if not s then
            old[#old + 1] = { npc, p }
            return
        end
        for at in pairs(s) do
            if type(at) == "number" and at % 1 == 0 and at >= 10 and at < 90 and at % 10 <= 2 then
                n = n + 1
                keys[n] = at
            end
        end
        for a = 2, n do
            local v, b = keys[a], a - 1
            while b >= 1 and keys[b] > v do
                keys[b + 1] = keys[b]
                b = b - 1
            end
            keys[b + 1] = v
        end
        for k = 1, n do
            local at = keys[k]
            Add(npc, s[at], p[2], PriceTier(math.floor(at / 10)), at % 10)
        end
    end
    local vendors = self.BUILTIN_VENDORS and self.BUILTIN_VENDORS[itemID] or {}
    for i = 1, #vendors, 6 do
        stacks[vendors[i]] = vendors[i + 5]
        Add(vendors[i], vendors[i + 4], vendors[i + 5], 5, 0)
    end
    local honored = self.BUILTIN_HONORED and self.BUILTIN_HONORED[itemID] or {}
    for i = 1, #honored, 2 do Add(honored[i], honored[i + 1], stacks[honored[i]] or 1, 6, 0) end
    for npc, p in pairs(self.data.prices[itemID] or NONE) do AddSeen(npc, p) end
    local held = HeldPrices(self, itemID)
    for i = 1, #held, 2 do AddSeen(held[i], held[i + 1]) end
    for _, e in ipairs(old) do
        if not out[e[1]] then Add(e[1], e[2][1], e[2][2]) end
    end
    return out
end

-- The same for what these trainers ask to teach a recipe; Bartering doesn't cut training (measured up to build 71139)
function CS:TrainerPrices(recipeID, trainers)
    local out, Add = PriceBook()
    local built = self.BUILTIN_TRAINERS and self.BUILTIN_TRAINERS[recipeID] or {}
    for i = 1, #built, 5 do Add(built[i], built[i + 4], 1, 5, 0) end
    local honored = self.BUILTIN_TRAINERS_HONORED and self.BUILTIN_TRAINERS_HONORED[recipeID] or {}
    for i = 1, #honored, 2 do Add(honored[i], honored[i + 1], 1, 6, 0) end
    local sources = { self.data }
    for _, peer in pairs(self:Copies()) do sources[#sources + 1] = peer end
    -- those trainers alone: players' books of all of them took three times as long
    for _, src in ipairs(sources) do
        local books = src.trainerPrices
        for _, t in ipairs(books and trainers or NONE) do
            local p = books[t.npc] and books[t.npc][recipeID]
            for standing = 1, p and 8 or 0 do Add(t.npc, p[standing], 1, PriceTier(standing), 0) end
        end
    end
    for _, t in ipairs(trainers) do
        for _, src in ipairs(out[t.npc] and NONE or sources) do
            local book = src.trainers and src.trainers[t.npc]
            if book and book[recipeID] then Add(t.npc, book[recipeID], 1) end
        end
    end
    return out
end

-- The price of a vendor's or trainer's this character pays, when someone saw it, else the one with the least discount
function CS:PickPrice(list, npc)
    if not list or #list < 2 then return list and list[1] end
    local rep = self:NpcReputation(npc)
    local tier, rank = rep and PriceTier(rep.reaction) or 5, self.Bartering()
    local best, bestScore
    for _, p in ipairs(list) do
        local score = p.tier == tier and (p.bartering == rank and 3 or p.bartering == 0 and 2)
            or p.tier == 5 and p.bartering == 0 and 1 or 0
        if not best or score > bestScore or score == bestScore and p.copper > best.copper then
            best, bestScore = p, score
        end
    end
    return best
end

-- What a price takes, "Honored with Undercity and Bartering rank 2", or nil when everyone pays it
function CS:PriceNeeds(p, npc)
    local needs = {}
    if p.tier and p.tier > 5 then
        local rep = self:NpcReputation(npc)
        needs[1] = _G["FACTION_STANDING_LABEL" .. p.tier] .. " with " .. (rep and rep.name or "this vendor's faction")
    end
    if p.bartering and p.bartering > 0 then needs[#needs + 1] = "Bartering rank " .. p.bartering end
    return needs[1] and table.concat(needs, " and ") or nil
end

-- The same in a word for a table cell, from a tier or a saved standing * 10 + Bartering rank
function CS.PriceLabel(tier, bartering)
    return tier and tier > 5 and _G["FACTION_STANDING_LABEL" .. tier] or bartering and bartering > 0 and "Bartering" or nil
end

function CS.PriceLabelAt(at)
    return at and CS.PriceLabel(PriceTier(math.floor(at / 10)), at % 10)
end

-- Whether this character can buy from a vendor in the price records. Ours hold every character's visits, others' both
-- factions'. The faction players saw decides (the built-in one is wrong for some); unseen, only a visit of ours counts
function CS:CanBuyFrom(npc, visited)
    local faction = self:SeenNpcFaction(npc)
    if not faction then return visited == true end
    return faction == 3 or faction == (self.PlayerFaction() == 2 and 2 or 1)
end

-- The cheapest vendor this character can buy an item from, by price per item: name, copper per item, zone and what
-- that price takes
function CS:CheapestVendor(itemID)
    local best
    local prices, costs = self:VendorPrices(itemID), self:VendorCosts(itemID)
    local function Take(npc, name, zone)
        local p = not costs[npc] and self:PickPrice(prices[npc], npc)
        local unit = p and p.copper / p.stack
        if unit and (not best or unit < best[2]) then best = { name, unit, zone, p, npc } end
    end
    for _, v in ipairs(self:GetVendors(itemID) or {}) do Take(v.npc, v.name, v.zone) end
    for npc, p in pairs(self.data.prices[itemID] or {}) do
        if self:CanBuyFrom(npc, true) then
            Take(npc, p[3] or self:NpcName(npc) or self:GameNpcName(npc) or ("NPC " .. npc), self:GetPlaces(npc)[1])
        end
    end
    if best then return best[1], best[2], best[3], self:PriceNeeds(best[4], best[5]) end
end

-- Vendor prices players saw for an item: [npc] = { copper per stack, stack, name? }, ours over other users', and ours
function CS:SeenPrices(itemID)
    local own = self.data.prices[itemID] or {}
    local out = {}
    for npc, p in pairs(own) do out[npc] = p end
    local held = HeldPrices(self, itemID)
    for i = 1, #held, 2 do out[held[i]] = out[held[i]] or held[i + 1] end
    return out, own
end

-- Reads players' price texts of an item a copy at a time, before its page asks for them all
function CS:ReadPricesAhead(itemID, pause)
    local peers = {} -- listed first: a copy may arrive while this pauses
    for _, peer in pairs(self:Copies()) do
        if peer.prices and peer.prices[itemID] then peers[#peers + 1] = peer end
    end
    for _, peer in ipairs(peers) do
        CopyPrices(self, peer, itemID)
        pause()
    end
    HeldPrices(self, itemID)
end

-- The vendors players saw selling an item, [npc] = true where we did: SeenPrices' walk without reading each price,
-- for the compendium, which asks it of every reagent
function CS:SeenPriceNpcs(itemID)
    local out = {}
    for npc in pairs(self:HeldVendors(itemID)) do out[npc] = false end
    for npc in pairs(self.data.prices[itemID] or NONE) do out[npc] = true end
    return out
end

-- The vendors the built-in data, we or another player saw with an item's stock limited, [npc] = true
function CS:VendorsLimited(itemID)
    local out = {}
    for _, id in ipairs(self.BUILTIN_LIMITED and self.BUILTIN_LIMITED[itemID] or NONE) do out[id] = true end
    for npc, p in pairs(self.data.prices[itemID] or NONE) do
        if p.l then out[npc] = true end
    end
    local held = HeldPrices(self, itemID)
    for i = 1, #held, 2 do
        if held[i + 1].l then out[held[i]] = true end
    end
    return out
end

function CS:VendorLimited(itemID, npc)
    return self:VendorsLimited(itemID)[npc] == true
end

-- Vendors the classic lists name for a reagent that every recorded visit showed without it, [npc] = true; one a
-- player has since seen selling it is left out. Callers keep them when hiding them would leave no vendor
function CS:NotSoldBy(itemID)
    local list = self.BUILTIN_NOT_SOLD and self.BUILTIN_NOT_SOLD[itemID]
    if not list then return NONE end
    -- the vendors alone for the compendium: reading every price took up to 21 ms of its frame. A page reads them anyway
    local seen = self:HoldersRead() and self:SeenPriceNpcs(itemID) or self:SeenPrices(itemID)
    local costs, out = self:VendorCosts(itemID), {}
    for _, npc in ipairs(list) do
        if seen[npc] == nil and not costs[npc] then out[npc] = true end
    end
    return out
end

-- What vendors ask for an item besides money, [npc] = { kind, id, count, ..., stack = }, ours over others' over the
-- built-in ones; and ours
function CS:VendorCosts(itemID)
    local own, out = self.data.costs[itemID] or {}, {}
    for npc, c in pairs(own) do out[npc] = c end
    for npc, c in pairs(HeldCosts(self, itemID)) do out[npc] = out[npc] or c end
    -- built in as npc, stack, parts, then the parts' kind, id, count
    local built, i = self.BUILTIN_COSTS and self.BUILTIN_COSTS[itemID], 1
    while built and built[i] do
        local npc, n = built[i], built[i + 2]
        if not out[npc] then
            local c = { stack = built[i + 1] }
            for j = i + 3, i + 2 + n * 3 do c[#c + 1] = built[j] end
            out[npc] = c
        end
        i = i + 3 + n * 3
    end
    return out, own
end

function CS:GetVendors(itemID)
    return SeenNpcs(self.BUILTIN_VENDORS and self.BUILTIN_VENDORS[itemID], 6)
end

-- Vendors whose wares were recorded (reagents and recipe items), built in or ours; rebuilt when ours change
local stores, storesFor
local function Stores(self)
    if stores and storesFor == self.ownVersion then return stores end
    stores, storesFor = {}, self.ownVersion
    for _, list in pairs(self.BUILTIN_VENDORS or {}) do
        for i = 1, #list, 6 do stores[list[i]] = true end
    end
    for _, kind in ipairs({ "prices", "costs" }) do
        for _, book in pairs(self.data[kind]) do
            for npc in pairs(book) do stores[npc] = true end
        end
    end
    return stores
end

-- True when a vendor's recorded wares leave the item out. Asked only of a quest giver listed as the vendor of the
-- quest's reward (Fimbo Greasemitz): 36 limited recipes are missing from some recorded stores yet sold
function CS:StoreLacks(npc, itemID)
    if not Stores(self)[npc] then return false end
    local built = self.BUILTIN_VENDORS and self.BUILTIN_VENDORS[itemID]
    for i = 1, built and #built or 0, 6 do
        if built[i] == npc then return false end
    end
    return not self:SeenPrices(itemID)[npc] and not self:VendorCosts(itemID)[npc]
end

-- False for recipes only the opposite faction can learn; the factions can't trade with each other.
function CS:IsObtainable(recipeID)
    local row = self:LearnRow(recipeID)
    if not row then
        local side = self.BUILTIN_CLASS_SIDE and self.BUILTIN_CLASS_SIDE[recipeID]
        return not side or ForMe(side, self.PlayerFaction())
    end
    local how, teach, vendors, quests = row[2], row[4], row[8], row[9]
    -- a recipe item seen on the auction house reaches either faction, whoever sells it
    if teach > 0 and self.BUILTIN_AH and self.BUILTIN_AH[teach] then return true end
    local mine = self.PlayerFaction()
    if not ForMe(row[7], mine) then return false end
    -- vendors and quests are the only faction-bound ways to learn a recipe
    if how:find("[tdfwcal]") or how == "" then return true end
    local seen = teach > 0 and self.BUILTIN_VENDORS and self.BUILTIN_VENDORS[teach]
    for i = 3, seen and #seen or 0, 6 do
        if ForMe(seen[i], mine) then return true end
    end
    for i = 2, #vendors, 2 do
        if ForMe(vendors[i], mine) then return true end
    end
    for i = 2, #quests, 3 do
        if ForMe(quests[i], mine) then return true end
    end
    return false
end

-- Where players learned a recipe with no trainer, recipe item or quest, one entry per NPC or object name: built in
-- (npc, name, zone, uiMap, x, y), ours, then other players'. Each: { npc, name, zones = { [zone] = times }, pin }
function CS:LearnedAt(recipeID)
    local out, byKey = {}, {}
    if self:IsQuestTaught(recipeID) then return out end
    local byItem = self:IsItemTaught(recipeID)
    local function Take(npc, name, zones, pin)
        if byItem and not npc then return end
        local key = npc or name or "?"
        local e = byKey[key]
        if not e then
            e = { npc = npc, zones = {} }
            byKey[key], out[#out + 1] = e, e
        end
        e.name, e.pin = e.name or name, e.pin or pin
        for zone, n in pairs(zones or NONE) do e.zones[zone] = (e.zones[zone] or 0) + n end
    end
    local built = self.BUILTIN_LEARNED_AT and self.BUILTIN_LEARNED_AT[recipeID]
    for i = 1, built and #built or 0, 6 do
        local zone, map = built[i + 2], built[i + 3]
        Take(built[i] > 0 and built[i] or nil, built[i + 1] ~= "" and built[i + 1] or nil, zone ~= "" and { [zone] = 1 } or nil,
            map > 0 and { map, built[i + 4], built[i + 5] } or nil)
    end
    local own = self.data.learned[recipeID]
    if own then Take(own.g, own.n, own.z, own.p) end
    for _, peer in pairs(self:Copies()) do
        local e = peer.learned and peer.learned[recipeID]
        if e then Take(e.g, e.n, e.z, e.p) end
    end
    return out
end

CS.missingNames = {} -- [itemID] = true: shown before the client had its name

-- for the compendium
private.ServesMe, private.MapName = ServesMe, MapName
