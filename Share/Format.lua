-- Craftseeker: trades loot counts with every other Craftseeker user: a hidden channel, the guild, the group, friends
local _, CS = ...
local Share = CS:NewModule("Share", "AceEvent-3.0", "AceTimer-3.0", "AceBucket-3.0")
-- What the Share files use of each other's; each binds a name at load, so only one an earlier file set
local private = {}
Share.private = private

local CHUNK = 200          -- addon messages carry 255 bytes; the rest is the header
local MAX_TIMES = 1000000  -- more corpses or tries than this in one record are made up
local MAX_SEEN = 300       -- the most times one install may have seen something in a zone
local MAX_PROVEN = 1000    -- proven recipes one install sends or we keep
local MAX_MISSES = 1000    -- sources one install tried and found nothing counted in, sent or kept
local Deflate = LibStub("LibDeflate")
-- No real id goes past these: creatures, items, quests and maps stay far under a million, recipes pass one and objects
-- come near it. Damaged text joins two ids into one, and the game's functions raise an error past 32 bits
local MAX_ID, MAX_WIDE_ID = 1000000, 10000000
local CLAM_CORPSES = CS.CLAM_CORPSES -- travels among a creature's items

-- Whether a number is an id a real record may have (a creature's 0 is); wide: a recipe's or an object's
function CS.IsRealId(id, wide)
    return type(id) == "number" and id >= 0 and id < (wide and MAX_WIDE_ID or MAX_ID) and id % 1 == 0
end

local GATHER_PROFS = { Skinning = true, Mining = true, Herbalism = true, Cultivation = true, Chest = true, Container = true,
    Disenchanting = true }

-- Zone names travel with the game's area ids ("w,zone:id,..."), so each client shows them in its own language; ours are
-- read from the game a few thousand a frame after login. Older versions skip the entry
local AREA_IDS = 20000
local areaOf = {}               -- [zone name in our language] = its lowest area id
local areaKeys = {}             -- [CS.PlaceKey(name)] = true for each; CS.gameAreas once all are read

local function ScanAreas(from)
    for id = from, math.min(from + 1999, AREA_IDS) do
        local ok, name = pcall(C_Map.GetAreaInfo, id)
        if ok and name and not CS.IsSecret(name) and name ~= "" and not areaOf[name] then
            areaOf[name], areaKeys[CS.PlaceKey(name)] = id, true
        end
    end
    if from + 2000 <= AREA_IDS then
        C_Timer.After(0, function() ScanAreas(from + 2000) end)
    elseif next(areaKeys) then
        CS.gameAreas = areaKeys
    end
end

-- British and American English clients name everything alike
local function Language(locale)
    return locale == "enGB" and "enUS" or locale
end

-- Whether a copy's text is two joined: pieces of one a player sent, then of the same copy sent again in another order
-- after a reload, still unpack, into false names and counts. The length it was sent with tells, from versions that say
-- it ("a<length>", last; older versions skip it); in other texts, what none of 2,752 real ones held (a
-- creature with the id 0 is real)
local SUM = ";a%d"
function private.Summed(text)
    local sum = SUM:format(#text)
    return #text + #sum <= private.RELAY_MAX_TEXT and text .. sum or text
end

local IMPOSSIBLE = {
    "@[^;]*@", -- two places in one entry
    "^%d%d%d%d%d%d%d", ";[a-fh-npqs-z]?%d%d%d%d%d%d%d+,", -- an id past a million; recipes' are, objects' come near
    ";pr,[%d,]*%d%d%d%d%d%d%d%d", -- a recipe's past ten million
    ";%d+,%d%d%d%d%d%d", -- over 100,000 corpses
}
local function Damaged(text)
    local length = text:match(";a(%d+)$")
    if length then return tonumber(length) ~= #text - #length - 2 end
    for _, pattern in ipairs(IMPOSSIBLE) do
        if text:find(pattern) then return true end
    end
    -- one level of two, or the lowest above the highest
    for lo, hi in text:gmatch(";n%d+,[^,;]*,(%d+),(%d+),") do
        lo, hi = tonumber(lo), tonumber(hi)
        if lo > hi or lo == 0 and hi > 0 then return true end
    end
    -- prices as a name, "2320:50". Found by its ":", as a pattern that starts with a digit took 4 ms
    local at = text:find("%3A", 1, true)
    while at do
        if text:find("^%d%%3A%d", at - 1) then return true end
        at = text:find("%3A", at + 3, true)
    end
    return false
end
private.Damaged = Damaged

-- Zone names can hold the separators, so ",", ";", ":" and "%" travel as %XX
local function Escape(text)
    return (text:gsub("[%%,;:]", function(c) return ("%%%02X"):format(c:byte()) end))
end

-- Text from other players never carries "|" codes into our window
local Unescape
do
    -- one function for every call: a function written inline is a new closure each time
    local function Hex(h) return string.char(tonumber(h, 16)) end
    function Unescape(text)
        if text:find("%", 1, true) then text = text:gsub("%%(%x%x)", Hex) end
        if text == "" or #text > 60 or text:find("|", 1, true) then return nil end
        return text
    end
end

-- into: a table to fill in place of a new one
local function ParsePin(field, into)
    local m, x, y = (field or ""):match("^@(%d+):(%d+):(%d+)$")
    m, x, y = tonumber(m), tonumber(x), tonumber(y)
    if m and x > 0 and x < 1000 and y > 0 and y < 1000 then
        if not into then return { m, x, y } end
        into[1], into[2], into[3] = m, x, y
        return into
    end
end

local function ParseZones(fields, from, cap)
    local out = {}
    for i = from, #fields do
        local zone, n = fields[i]:match("^(.+):(%d+)$")
        zone, n = zone and Unescape(zone), tonumber(n)
        if zone and zone ~= "?" and n and n > 0 then out[zone] = math.min(n, cap) end
    end
    return out
end

-- A player's creatures and prices are kept as texts: as tables they took five times the memory
--   npcs[npc] = "name,lo,hi,@map:x:y,zone:times,...;rank,faction", as they travel; no ";" when neither is known
--   prices[itemID] = "npc:copper:stack:at:copper:...,npc:...", at = standing * 10 + Bartering rank; "L" ends one
--   whose stock sells out
-- pairs() with the keys in order, highest first: what we write is then the same text after a reload, and pieces of a copy
-- sent again fit those an older version kept (it joins them). Newest ids first, as a full text loses the last ones
local function Below(a, b)
    if type(a) ~= type(b) then return type(a) > type(b) end
    return a > b
end

local function Sorted(t)
    local keys, n, i = {}, 0, 0
    for k in pairs(t) do
        n = n + 1
        keys[n] = k
    end
    table.sort(keys, Below)
    return function()
        -- one may go while a paused walk waits
        repeat i = i + 1 until i > n or t[keys[i]] ~= nil
        return keys[i], t[keys[i]]
    end
end

local function NpcText(e)
    local fields = { Escape(CS.RealName(e.n) or ""), e.lo or 0, e.hi or 0,
        e.p and ("@%d:%d:%d"):format(e.p[1], e.p[2], e.p[3]) or "@" }
    for zone, n in Sorted(e.z or {}) do fields[#fields + 1] = Escape(zone) .. ":" .. n end
    local text = table.concat(fields, ",")
    return (e.r or e.f) and text .. ";" .. (e.r or 0) .. "," .. (e.f or 0) or text
end

local function PriceListText(vendors)
    local list = {}
    for npc, p in pairs(vendors) do
        local fields = { npc, p[1], p[2] }
        for at, copper in pairs(p.s or {}) do
            fields[#fields + 1] = at
            fields[#fields + 1] = copper
        end
        list[#list + 1] = table.concat(fields, ":") .. (p.l and "L" or "")
    end
    return table.concat(list, ",")
end

local function Known(text)
    local n = tonumber(text)
    return n ~= 0 and n or nil
end

-- A creature's text as the table our own have, or nil for none. reuse: one kept table refilled, good until the next
-- such read; a page reads thousands, each used and dropped at once
do
    local kept, keptZones, keptPin, onlyZones = {}, {}, {}, {}
    local function ReadZones(zones, z)
        local at = 1
        while true do
            local _, last, zone, n = zones:find(",([^,:]+):(%d+)", at)
            if not last then break end
            z[Unescape(zone) or ""] = tonumber(n)
            at = last + 1
        end
        z[""], z["?"] = nil, nil
        return z
    end

    function CS.ReadNpc(text, reuse)
        if not text then return nil end
        local name, lo, hi, pin, zones, rank, faction = text:match("^([^,]*),([^,]*),([^,]*),([^,;]*)([^;]*);?([^,]*),?(.*)$")
        local z = ReadZones(zones or "", reuse and wipe(keptZones) or {})
        local e = reuse and kept or {}
        e.n, e.lo, e.hi, e.p, e.z, e.r, e.f = name and CS.RealName(Unescape(name)), Known(lo), Known(hi), ParsePin(pin, reuse and keptPin),
            z, Known(rank), Known(faction)
        return e
    end

    -- Only a creature's zones, { [zone] = times }, one kept table refilled by the next such read: in half ReadNpc's time
    function CS.ReadNpcZones(text)
        return ReadZones(text:match("^[^,]*,[^,]*,[^,]*,[^,;]*([^;]*)") or "", wipe(onlyZones))
    end
end

-- A price text as { [npc] = { copper per stack, stack, s = { [at] = copper }, l = stock sells out } }, empty for none.
-- Read entry by entry from a position: a pattern iterator is a new closure each time
function CS.ReadPrices(text)
    local out, at = {}, 1
    text = text or ""
    while at <= #text do
        local _, last, npc, copper, stack, rest = text:find("^(%d+):(%d+):(%d+)([^,]*),?", at)
        if last then
            local p = { tonumber(copper), tonumber(stack) }
            if rest ~= "" then
                for when, paid in rest:gmatch(":(%d+):(%d+)") do
                    p.s = p.s or {}
                    p.s[tonumber(when)] = tonumber(paid)
                end
                if rest:sub(-1) == "L" then p.l = true end
            end
            out[tonumber(npc)] = p
            at = last + 1
        else
            -- not an entry: on to the next
            local comma = text:find(",", at, true)
            if not comma then break end
            at = comma + 1
        end
    end
    return out
end

-- The vendors of a price text, as ReadPrices finds them, into out as false unless already there
function CS.ReadPriceNpcs(text, out)
    local at = 1
    while at <= #text do
        local _, last, npc = text:find("^(%d+):%d+:%d+[^,]*,?", at)
        if last then
            npc = tonumber(npc)
            if out[npc] == nil then out[npc] = false end
            at = last + 1
        else
            local comma = text:find(",", at, true)
            if not comma then break end
            at = comma + 1
        end
    end
end

-- Our counts as text: "npc,opened,item:drops,...;" for creatures that matter to drop rates
-- Receivers take at most 200 chunks, so the text stops short of that, most useful entries first
local MAX_TEXT = 200 * CHUNK - 1000
-- a relayed source has no 200-piece limit to fit, only a sane ceiling; parts fit that text at 2:1 (measured 2.0-2.6)
local RELAY_MAX_TEXT, RELAY_MAX_PARTS = 300000, 1000

-- Relays and digests are compressed by the game: LibDeflate in Lua stalls frames on a source of hundreds of KB.
-- Only its addon-channel escaping is used, which costs little and adds about 1%, where Base64 would add a third.
local function Pack(text)
    local packed = C_EncodingUtil.CompressString(text)
    return packed and Deflate:EncodeForWoWAddonChannel(packed)
end

-- the game's decompression takes no output limit: a text past any real source's is a crafted one, dropped unread.
-- It raises an error on data it can't read, where nil sends the transfer to the next holder
local function Unpack(data)
    local raw = Deflate:DecodeForWoWAddonChannel(data)
    local ok, text = pcall(C_EncodingUtil.DecompressString, raw or "")
    if ok and raw and type(text) == "string" and #text <= RELAY_MAX_TEXT then return text end
end

-- A copy or digest as it arrived, or nil when it can't be read or is damaged
function private.Arrived(data)
    local text = Unpack(data)
    return text and not Damaged(text) and text or nil
end

-- One source's data (counts, prices, gather, npcs and the rest) as text: ours (own = true) in the shapes Parse returns,
-- less creatures that matter to nothing; another install's as we keep it
local function SerializeSource(src, own, cap, pause)
    local parts, size, limit, zones = {}, 0, cap or MAX_TEXT, {}
    local function Add(fields)
        local entry = table.concat(fields, ",")
        if pause then pause() end
        if size + #entry + 1 > limit then return end
        parts[#parts + 1] = entry
        size = size + #entry + 1
    end
    -- the language its names are in, as "l<locale>" (older versions skip it)
    local locale = own and GetLocale() or src.locale
    if locale then Add({ "l" .. locale }) end
    for npc, c in Sorted(src.counts or {}) do
        -- ours go out without what was skinned; other players' as they came, for the readers to clean
        local opened = c.opened or 0
        if own then opened = CS.LootedCorpses(opened, c.items) end
        if opened > 0 and (not own or c.items or CS:CountsEmpty(npc)) then
            local fields = { npc, opened }
            for item, n in Sorted(c.items or {}) do
                if not (own and CS.SKINS[item]) then fields[#fields + 1] = item .. ":" .. n end
            end
            Add(fields)
        end
    end
    -- vendor prices as "v<npc>,item:copper:stack,...": older versions skip an entry that doesn't start with a number
    -- and what each depends on as "s<npc>,item:standing * 10 + Bartering rank:copper,..." (older versions skip it),
    -- and wares whose stock sells out as "u<npc>,item,..." (older versions skip it)
    local byNpc, standings, limited = {}, {}, {}
    for item, vendors in Sorted(src.prices or {}) do
        for npc, p in pairs(own and vendors or CS.ReadPrices(vendors)) do
            byNpc[npc] = byNpc[npc] or { "v" .. npc }
            table.insert(byNpc[npc], item .. ":" .. p[1] .. ":" .. p[2])
            for at, copper in Sorted(p.s or {}) do
                standings[npc] = standings[npc] or { "s" .. npc }
                table.insert(standings[npc], item .. ":" .. at .. ":" .. copper)
            end
            if p.l then
                limited[npc] = limited[npc] or { "u" .. npc }
                table.insert(limited[npc], item)
            end
        end
        if pause then pause() end
    end
    for _, fields in Sorted(byNpc) do Add(fields) end
    for _, fields in Sorted(standings) do Add(fields) end
    for _, fields in Sorted(limited) do Add(fields) end
    -- what vendors ask besides money as "x<npc>,item:stack:i<item>:count:c<currency>:count,..." (older versions skip)
    local asks = {}
    for item, vendors in Sorted(src.costs or {}) do
        for npc, c in pairs(vendors) do
            asks[npc] = asks[npc] or { "x" .. npc }
            local field = { item, c.stack }
            for i = 1, #c, 3 do field[#field + 1] = c[i] .. c[i + 1] .. ":" .. c[i + 2] end
            table.insert(asks[npc], table.concat(field, ":"))
        end
    end
    for _, fields in Sorted(asks) do Add(fields) end
    -- recipes a game proved, as "pr,<recipe>,..." (older versions skip it); ours the built-in data hides go here
    local hidden, confirmed = {}, {}
    for id in pairs(src.proven or {}) do
        local list = (not own or CS:NeedsProof(id)) and hidden or confirmed
        list[#list + 1] = id
    end
    local sentProven = 0
    local function AddProven(list)
        table.sort(list)
        local n = math.min(#list, MAX_PROVEN - sentProven)
        for i = 1, n, 40 do Add({ "pr", table.concat(list, ",", i, math.min(i + 39, n)) }) end
        sentProven = sentProven + math.max(n, 0)
    end
    -- gathering as "k<npc>,profession,times,,item:drops,..." (corpses), "g<object>,profession,times,name,..." (nodes) and
    -- "c<item>,Container,times,,..." (containers) and "e<item>,Disenchanting,times,,..." (older versions skip both)
    for kind, book in Sorted(src.gather or {}) do
        for id, e in Sorted(book) do
            if (e.k or 0) > 0 and e.i and next(e.i) then
                -- of our own, only a name that is certain
                local name = (not own or kind ~= "g" or CS:IsSureObjectName(id, e)) and e.n or ""
                local fields = { kind .. id, e.p or "", e.k, Escape(name) }
                for item, n in Sorted(e.i) do fields[#fields + 1] = item .. ":" .. n end
                Add(fields)
            end
        end
    end
    -- object places as "o<object>,@map:x:y,zone:times,...", zone names escaped
    for id, places in Sorted(src.objects or {}) do
        local pin = src.objectPins and src.objectPins[id]
        local fields = { "o" .. id, pin and ("@%d:%d:%d"):format(pin[1], pin[2], pin[3]) or "@" }
        for zone, n in Sorted(places) do
            zones[zone] = true
            fields[#fields + 1] = Escape(zone) .. ":" .. n
        end
        Add(fields)
    end
    -- fishing as "h<item>,zone:catches,...", zone names escaped (older versions skip it)
    for item, places in Sorted(src.fish or {}) do
        if next(places) then
            local fields = { "h" .. item }
            for zone, n in Sorted(places) do
                zones[zone] = true
                fields[#fields + 1] = Escape(zone) .. ":" .. n
            end
            Add(fields)
        end
    end
    -- trainers as "t<npc>,recipe:copper,..." (older versions skip it)
    for npc, book in Sorted(src.trainers or {}) do
        local fields = { "t" .. npc }
        for id, copper in Sorted(book) do fields[#fields + 1] = id .. ":" .. copper end
        if #fields > 1 then Add(fields) end
    end
    -- and their prices by standing as "p<npc>,recipe:standing:copper,..." (older versions skip it)
    for npc, book in Sorted(src.trainerPrices or {}) do
        local fields = { "p" .. npc }
        for id, prices in Sorted(book) do
            for standing, copper in Sorted(prices) do fields[#fields + 1] = id .. ":" .. standing .. ":" .. copper end
        end
        if #fields > 1 then Add(fields) end
    end
    -- quests as "q<quest>,name,o<giver>,factions,item,...", for quests rewarding reagents or recipe items or teaching
    -- recipes; older versions send a bare giver there, which may be the creature that took the finished quest
    for id, q in Sorted(src.quests or {}) do
        local fields = { "q" .. id, Escape(q.n or ""), q.o and "o" .. q.o or 0, q.s or 0 }
        for item in Sorted(q.i) do fields[#fields + 1] = item end
        Add(fields)
    end
    -- recipes learned with no trainer, recipe item or quest as "r<recipe>,npc,name,@map:x:y,zone:times,..." (older
    -- versions skip it)
    for id, e in Sorted(src.learned or {}) do
        local pin = e.p
        local fields = { "r" .. id, e.g or 0, Escape(e.n or ""),
            pin and ("@%d:%d:%d"):format(pin[1], pin[2], pin[3]) or "@" }
        for zone, n in Sorted(e.z or {}) do
            zones[zone] = true
            fields[#fields + 1] = Escape(zone) .. ":" .. n
        end
        Add(fields)
    end
    AddProven(hidden)
    -- creatures as "n<npc>,name,lo,hi,@map:x:y,zone:times,..."
    for npc, e in Sorted(src.npcs or {}) do
        local seen, ranked = (own and NpcText(e) or e):match("^([^;]*);?(.*)$")
        for zone in seen:gmatch(",([^,:@]+):%d+") do zones[Unescape(zone) or ""] = true end
        Add({ "n" .. npc, seen })
        -- rank and faction in an entry of their own ("f<npc>,rank,faction"), which 1.0.0 skips
        if ranked ~= "" then Add({ "f" .. npc, ranked }) end
    end
    -- the area id of each zone named, where the game knows it
    local ids = {}
    for zone in pairs(zones) do
        if areaOf[zone] then ids[#ids + 1] = Escape(zone) .. ":" .. areaOf[zone] end
    end
    table.sort(ids)
    for i = 1, #ids, 40 do Add({ "w", table.concat(ids, ",", i, math.min(i + 39, #ids)) }) end
    -- ours the built-in data confirms after the creatures, so a full text loses them first: older releases still hide them
    AddProven(confirmed)
    -- tries that gave nothing counted as "z<kind>,<profession of corpses>,id:times,..." (older versions skip it). Last, so
    -- a full text loses these first, and the most tried first: those change a rate most
    local misses, missed = {}, src.misses or {}
    for key in pairs(missed) do
        if key:find("^[kgce]%d+:?%a*$") then misses[#misses + 1] = key end
    end
    table.sort(misses, function(a, b)
        if missed[a] ~= missed[b] then return missed[a] > missed[b] end
        return a < b
    end)
    for i = 1, math.min(#misses, MAX_MISSES), 40 do
        local heads, byHead = {}, {}
        for j = i, math.min(i + 39, #misses, MAX_MISSES) do
            local kind, id, prof = misses[j]:match("^([kgce])(%d+):?(%a*)$")
            local head = "z" .. kind .. "," .. prof
            if not byHead[head] then
                byHead[head] = { head }
                heads[#heads + 1] = head
            end
            table.insert(byHead[head], id .. ":" .. missed[misses[j]])
        end
        for _, head in ipairs(heads) do Add(byHead[head]) end
    end
    return table.concat(parts, ";")
end

-- Paused, it walks copies of our tables: a loot between two frames may add a key, which a walk can't take midway
function Share:Serialize(cap, pause)
    local d, fish = CS.data, {}
    for item, s in pairs(d.sources) do
        if s.fish then fish[item] = s.fish end
    end
    local function Keep(t)
        if not pause or not t then return t end
        local copy = {}
        for k, v in pairs(t) do copy[k] = v end
        return copy
    end
    local gather = d.gather
    if pause then
        gather = {}
        for kind, book in pairs(d.gather) do gather[kind] = Keep(book) end
    end
    return SerializeSource({ counts = Keep(d.counts), prices = Keep(d.prices), gather = gather,
        objects = Keep(d.objects), objectPins = d.objectPins, fish = fish, quests = Keep(d.quests), proven = d.proven,
        npcs = Keep(d.npcs), trainers = Keep(d.trainers), trainerPrices = Keep(d.trainerPrices), costs = d.costs,
        learned = Keep(d.learned),
        -- the cut replies go to older versions, which can't read these
        misses = cap and CS:OwnMisses(pause) or nil }, true, cap, pause)
end

-- Their counts and vendor prices back, checked: whole numbers only, drops never above corpses, at most MAX_TIMES
-- corpses each, prices below 10,000 gold. Counts stay as sent, so passing them on changes nothing; the rates weigh them.
-- pause(), if given, is called between entries
function Share.Parse(text, pause)
    local counts, prices, objects, objectPins, npcs, gather, quests = {}, {}, {}, {}, {}, { k = {}, g = {}, c = {}, e = {} }, {}
    local proven, nProven, fish, locale, trainers = {}, 0, {}, nil, {}
    local standings, taught, trainerPrices = {}, {}, {}
    local misses, nMisses, areas, costs, limits, learned = {}, 0, {}, {}, {}, {}
    -- an id as sent, or nil: with one no real record has the copy is damaged, and only that entry is left out. Past 14
    -- digits versions to 1.13.9 wrote one as "1.0225104702253e+54"
    local damaged = text:find("e+", 1, true) and text:find("%de%+%d") and true or nil
    local function Id(digits, wide)
        local id = tonumber(digits)
        if not id or id < (wide and MAX_WIDE_ID or MAX_ID) then return id end
        damaged = true
    end
    local function Pin(field)
        local pin = ParsePin(field)
        return pin and Id(pin[1]) and pin or nil
    end
    for entry in text:gmatch("[^;]+") do
        local fields = { strsplit(",", entry) }
        locale = locale or fields[1]:match("^l(%a%a%a%a)$")
        for i = 2, fields[1] == "w" and #fields or 0 do
            local zone, id = fields[i]:match("^(.+):(%d+)$")
            zone, id = zone and Unescape(zone), tonumber(id)
            if zone and id and id > 0 and id <= AREA_IDS then areas[zone] = id end
        end
        if fields[1] == "pr" then
            for i = 2, #fields do
                local id = Id(fields[i]:match("^%d+$"), true)
                if id and id > 0 and nProven < MAX_PROVEN and not proven[id] then
                    proven[id], nProven = true, nProven + 1
                end
            end
        end
        local gkind, gid = fields[1]:match("^([kgce])(%d+)$")
        local times = tonumber(fields[3])
        gid = Id(gid, gkind == "g")
        if gkind and gid and GATHER_PROFS[fields[2]] and times and times > 0 and times <= MAX_TIMES
            and times == math.floor(times) then
            local e = { p = fields[2], k = times, n = fields[4] and Unescape(fields[4]), i = {} }
            for i = 5, #fields do
                local item, n = fields[i]:match("^(%d+):(%d+)$")
                item, n = Id(item), tonumber(n)
                if item and n and n <= times then e.i[item] = n end
            end
            gather[gkind][gid] = e
        end
        local missed = fields[1]:match("^z([kgce])$")
        if missed and (missed ~= "k" or GATHER_PROFS[fields[2]]) then
            for i = 3, #fields do
                local id, n = fields[i]:match("^(%d+):(%d+)$")
                id, n = Id(id, missed == "g"), tonumber(n)
                if id and id > 0 and n > 0 and n <= MAX_TIMES and nMisses < MAX_MISSES then
                    local key = missed .. id .. (missed == "k" and ":" .. fields[2] or "")
                    if not misses[key] then misses[key], nMisses = n, nMisses + 1 end
                end
            end
        end
        local object = Id(fields[1]:match("^o(%d+)$"), true)
        if object then
            objectPins[object] = Pin(fields[2])
            objects[object] = ParseZones(fields, 3, MAX_SEEN)
        end
        local fished = Id(fields[1]:match("^h(%d+)$"))
        if fished then fish[fished] = ParseZones(fields, 2, MAX_SEEN) end
        local npc = Id(fields[1]:match("^n(%d+)$"))
        if npc and #fields >= 5 then
            local lo, hi = tonumber(fields[3]), tonumber(fields[4])
            local e = npcs[npc] or {}
            npcs[npc] = e
            e.n, e.lo = Unescape(fields[2]), lo and lo > 0 and lo <= 100 and lo % 1 == 0 and lo or nil
            e.hi, e.p, e.z = hi and hi > 0 and hi <= 100 and hi % 1 == 0 and hi or nil, Pin(fields[5]), ParseZones(fields, 6, MAX_SEEN)
        end
        local quest = Id(fields[1]:match("^q(%d+)$"))
        if quest and #fields >= 4 then
            local giver, sides = Id(fields[3]:match("^o(%d+)$"), true), tonumber(fields[4])
            local q = { n = Unescape(fields[2]), o = giver and giver > 0 and giver or nil,
                s = sides and sides >= 1 and sides <= 3 and sides or nil, i = {} }
            for i = 5, math.min(#fields, 20) do
                local item = Id(fields[i]:match("^%d+$"))
                if item and item > 0 then q.i[item] = true end
            end
            -- one whose name another language dropped still names its giver and rewards
            if q.s and (next(q.i) or CS:IsRecipeQuest(quest)) then quests[quest] = q end
        end
        local recipe = Id(fields[1]:match("^r(%d+)$"), true)
        if recipe and #fields >= 4 then
            local giver, name = Id(fields[2]:match("^%d+$")), Unescape(fields[3])
            learned[recipe] = { g = giver and giver > 0 and giver or nil, n = name,
                p = Pin(fields[4]), z = ParseZones(fields, 5, MAX_SEEN) }
        end
        local trainer = Id(fields[1]:match("^t(%d+)$"))
        for i = 2, trainer and math.min(#fields, 400) or 0 do
            local id, copper = fields[i]:match("^(%d+):(%d+)$")
            id, copper = Id(id, true), tonumber(copper)
            if id and copper and copper < 1e8 then
                trainers[trainer] = trainers[trainer] or {}
                trainers[trainer][id] = copper
            end
        end
        local teacher = Id(fields[1]:match("^p(%d+)$"))
        for i = 2, teacher and math.min(#fields, 1200) or 0 do
            local id, standing, copper = fields[i]:match("^(%d+):([1-8]):(%d+)$")
            id, standing, copper = Id(id, true), tonumber(standing), tonumber(copper)
            if id and copper > 0 and copper < 1e8 then taught[#taught + 1] = { teacher, id, standing, copper } end
        end
        local ranked = Id(fields[1]:match("^f(%d+)$"))
        if ranked then
            local rank, faction = tonumber(fields[2]), tonumber(fields[3])
            npcs[ranked] = npcs[ranked] or { z = {} }
            npcs[ranked].r = rank and rank >= 1 and rank <= 4 and rank or nil
            npcs[ranked].f = faction and faction >= 1 and faction <= 3 and faction or nil
        end
        local vendor = Id(fields[1]:match("^v(%d+)$"))
        for i = 2, vendor and #fields or 0 do
            local item, copper, stack = fields[i]:match("^(%d+):(%d+):(%d+)$")
            item, copper, stack = Id(item), tonumber(copper), tonumber(stack)
            if item and copper and copper > 0 and copper < 1e8 and stack and stack >= 1 and stack <= 1000 then
                prices[item] = prices[item] or {}
                prices[item][vendor] = { copper, stack }
            end
        end
        local asker = Id(fields[1]:match("^x(%d+)$"))
        for i = 2, asker and #fields or 0 do
            local item, stack, rest = fields[i]:match("^(%d+):(%d+)(.*)$")
            item, stack = Id(item), tonumber(stack)
            local c, parts = { stack = stack }, 0
            rest = (rest or "x"):gsub(":([ic])(%d+):(%d+)", function(kind, id, count)
                id, count, parts = Id(id), tonumber(count), parts + 1
                if id and id > 0 and count > 0 and count < 1e7 then
                    c[#c + 1], c[#c + 2], c[#c + 3] = kind, id, count
                end
                return ""
            end)
            if item and stack >= 1 and stack <= 1000 and rest == "" and parts >= 1 and parts <= 3
                and #c == parts * 3 then
                costs[item] = costs[item] or {}
                costs[item][asker] = c
            end
        end
        local seller = Id(fields[1]:match("^s(%d+)$"))
        for i = 2, seller and #fields or 0 do
            local item, at, copper = fields[i]:match("^(%d+):([1-8][0-2]):(%d+)$")
            item, at, copper = Id(item), tonumber(at), tonumber(copper)
            if item and copper > 0 and copper < 1e8 then standings[#standings + 1] = { item, seller, at, copper } end
        end
        local stocked = Id(fields[1]:match("^u(%d+)$"))
        for i = 2, stocked and #fields or 0 do
            local item = Id(fields[i]:match("^%d+$"))
            if item then limits[#limits + 1] = { item, stocked } end
        end
        local npc, opened = Id(fields[1]:match("^%d+$")), tonumber(fields[2])
        if npc and opened and opened > 0 and opened <= MAX_TIMES and opened == math.floor(opened) then
            local c = { opened = opened, items = {} }
            for i = 3, #fields do
                local item, n = fields[i]:match("^(%d+):(%d+)$")
                item, n = tonumber(item), tonumber(n)
                if item and item >= MAX_ID and item ~= CLAM_CORPSES then
                    damaged = true
                elseif item and n and n <= opened then
                    c.items[item] = n
                end
            end
            counts[npc] = c
        end
        if pause then pause() end
    end
    for _, e in ipairs(standings) do
        local p = prices[e[1]] and prices[e[1]][e[2]]
        if p then
            p.s = p.s or {}
            p.s[e[3]] = e[4]
        end
    end
    for _, e in ipairs(limits) do
        local p = prices[e[1]] and prices[e[1]][e[2]]
        if p then p.l = true end
    end
    for _, e in ipairs(taught) do
        local npc, id = e[1], e[2]
        if trainers[npc] and trainers[npc][id] then
            trainerPrices[npc] = trainerPrices[npc] or {}
            trainerPrices[npc][id] = trainerPrices[npc][id] or {}
            trainerPrices[npc][id][e[3]] = e[4]
        end
    end
    return counts, prices, objects, objectPins, npcs, gather, quests, proven, fish, locale, trainers, trainerPrices,
        next(misses) and misses or nil, next(areas) and areas or nil, next(costs) and costs or nil,
        next(learned) and learned or nil, damaged
end

-- A list of zones, { [name] = times }, with each name our client's (ZoneName; areas = { [name] = area id }, if sent): the
-- list itself when nothing changes. Names no table has stay if keep(name), or no keep given. Second, whether any was
-- another language's though sent as ours; third, whether any was damaged text
local function OurZones(t, keep, areas, cap)
    local function Ours(zone)
        local id = areas and areas[zone]
        local name = id and C_Map.GetAreaInfo(id)
        if name and not CS.IsSecret(name) and name ~= "" then return CS.ZoneName(name) or name, false end
        local foreign
        name, foreign = CS.ZoneName(zone)
        local garbled = not name and foreign == nil
        if foreign == nil and keep and not keep(zone) then name = nil end
        return name, foreign, garbled
    end
    local any, change, damaged = false, false, false
    for zone in pairs(t or {}) do
        local name, foreign, garbled = Ours(zone)
        any, change, damaged = any or foreign == true, change or name ~= zone, damaged or garbled == true
    end
    if not change then return t or {}, any, damaged end
    local out = {}
    for zone, n in pairs(t) do
        local name = Ours(zone)
        if name then out[name] = cap and math.min((out[name] or 0) + n, cap) or (out[name] or 0) + n end
    end
    return out, any, damaged
end
private.OurZones = OurZones

-- Whether a name can't be from a client in our language: an English one has no letters beyond A to Z
local function Strange(name)
    return name ~= nil and Language(GetLocale()) == "enUS" and name:find("[\128-\255]") ~= nil
end

-- Once any name in a player's records is another language's, so may the rest be: they changed their client's, and zones
-- like Durotar are spelled alike in all. Their creatures', quests' and nodes' names go then, but those we know are right:
-- counts stay, and rows fall back to QuestieDB's, the game's or the built-in names. Whether any was, or mixed says so
local function DropMixed(src, mixed)
    for _, book in ipairs({ "npcs", "quests", "learned" }) do
        if mixed then break end
        for _, e in pairs(src[book] or {}) do
            if Strange(e.n) then mixed = true break end
        end
    end
    if not mixed then return false end
    local english = Language(GetLocale()) == "enUS"
    for npc, e in pairs(src.npcs or {}) do
        if e.n and not (english and e.n == CS:NpcName(npc)) then e.n = nil end
    end
    for _, book in ipairs({ "quests", "learned" }) do
        for _, e in pairs(src[book] or {}) do e.n = nil end
    end
    for kind, book in pairs(src.gather or {}) do
        for id, e in pairs(book) do
            if e.n and not (english and kind == "g" and e.n == CS:ObjectName(id)) then e.n = nil end
        end
    end
    return true
end
private.DropMixed = DropMixed

-- Zones come in our language; other text in another or an unknown one is dropped, unless keep(text) allows it: counts
-- stay, and rows fall back to QuestieDB's or the built-in names
local function KeepNames(peer, keep, areas, pause)
    local same = Language(peer.locale) == Language(GetLocale())
    keep = keep or function() return same end
    local mixed = false
    local function Zones(t)
        local zones, foreign, damaged = OurZones(t, keep, areas, MAX_SEEN)
        if damaged then peer.damaged = true end
        mixed = mixed or foreign
        return zones
    end
    for _, book in pairs(peer.gather or {}) do
        for _, e in pairs(book) do
            if e.n and not keep(e.n) then e.n = nil end
        end
        if pause then pause() end
    end
    for _, e in pairs(peer.npcs or {}) do
        e.z = Zones(e.z)
        if e.n and not keep(e.n) then e.n = nil end
        if pause then pause() end
    end
    for id, zones in pairs(peer.objects or {}) do
        peer.objects[id] = Zones(zones)
        if pause then pause() end
    end
    for item, zones in pairs(peer.fish or {}) do peer.fish[item] = Zones(zones) end
    for _, q in pairs(peer.quests or {}) do
        if q.n and not keep(q.n) then q.n = nil end
    end
    for _, e in pairs(peer.learned or {}) do
        e.z = Zones(e.z)
        if e.n and not keep(e.n) then e.n = nil end
    end
    DropMixed(peer, mixed or peer.damaged)
    -- what is left is in our language, and is passed on as such
    if not same then peer.locale = GetLocale() end
    return peer
end

-- About how many bytes a value takes in 64-bit Lua 5.1, where a table's slots double as it grows
local function Bytes(v, pause)
    if type(v) == "string" then return 32 + #v end
    if type(v) ~= "table" then return 0 end
    if pause then pause() end
    local n, size, slots = 0, 64, 1
    for _, x in pairs(v) do n, size = n + 1, size + Bytes(x, pause) end
    while slots < n do slots = slots * 2 end
    return size + (n == 0 and 0 or slots * (v[1] ~= nil and v[n] ~= nil and 16 or 40))
end

-- Turns an install's creatures and prices into texts, and notes how much memory it takes
function Share.PackPeer(peer, pause)
    for npc, e in pairs(peer.npcs or {}) do
        peer.npcs[npc] = NpcText(e)
        if pause then pause() end
    end
    for item, vendors in pairs(peer.prices or {}) do peer.prices[item] = PriceListText(vendors) end
    peer.size = Bytes(peer, pause)
    return peer
end

-- An install's text added to what is known of it (stamp, at and who brought it), as we keep it. Paused, it calls the
-- functions themselves: the profiler's wrapped copies would count the frames between as their work. Given the install,
-- a newer copy of it keeps what the one we hold has and it lacks (Fill)
local ReadPeer
do
    local Parse, PackPeer = Share.Parse, Share.PackPeer

    local function Zones(new, old)
        new = new or {}
        for zone, n in pairs(old or {}) do new[zone] = new[zone] or n end
        return new
    end

    -- Older versions pass a copy on without the kinds of fact they don't know: where the newer copy has none of a kind,
    -- what we hold of it stays. Not recipes proven or learned, as an owner's newer version takes wrong ones out on purpose
    local function KeepKinds(peer, held, ours, pause)
        local stands, stocks = false, false
        for _, vendors in pairs(peer.prices) do
            for _, p in pairs(vendors) do stands, stocks = stands or p.s ~= nil, stocks or p.l ~= nil end
        end
        for item, vendors in pairs(stands and stocks and {} or held.prices or {}) do
            local new = peer.prices[item]
            for npc, old in pairs(new and (type(vendors) == "string" and CS.ReadPrices(vendors) or vendors) or {}) do
                local p = new[npc]
                if p and p[1] == old[1] and p[2] == old[2] then
                    if not stands then p.s = old.s end
                    if not stocks then p.l = old.l end
                end
            end
            if pause then pause() end
        end
        peer.costs = peer.costs or held.costs
        if not next(peer.trainers) then peer.trainers = held.trainers or {} end
        for npc, book in pairs(next(peer.trainerPrices) and {} or held.trainerPrices or {}) do
            local now, was = peer.trainers[npc] or {}, held.trainers and held.trainers[npc] or {}
            for id, prices in pairs(book) do
                if now[id] and now[id] == was[id] then
                    peer.trainerPrices[npc] = peer.trainerPrices[npc] or {}
                    peer.trainerPrices[npc][id] = prices
                end
            end
        end
        if ours and not next(peer.fish) then peer.fish = held.fish or {} end
        for key, n in pairs(not peer.misses and held.misses or {}) do
            local kind, id = key:match("^(%a)(%d+)")
            id = tonumber(id)
            -- gear once saved as a container opened counts as disenchanted
            local book, other = peer.gather[kind], kind == "e" and peer.gather.c
            if book and not book[id] and not (other and other[id]) then
                peer.misses = peer.misses or {}
                peer.misses[key] = n
            end
        end
    end

    -- An install's counts only grow, but copies passed on by other players have arrived short of some: the creatures
    -- and sources the copy we hold has and this one lacks stay. Where both have one, this newer copy's record counts.
    -- A copy that came through a client in another language has lost its names, and the zones sent without an area id:
    -- those we hold stay too. Only then: a copy with its names that lacks a zone lost it on purpose
    local function Fill(peer, install, pause)
        local held = CS.data.peers[install]
        if not held then
            local l = CS.data.lean[install]
            if not l or l.damaged then return end
            held = private.LeanWhole(install, l)
        end
        if not held then
            local packed = CS.data.lean[install].packed
            local text = type(packed) == "string" and Unpack(packed)
            if not text or Damaged(text) then return end
            held = {}
            local _, areas
            held.counts, held.prices, held.objects, _, held.npcs, held.gather, held.quests, _, held.fish, held.locale,
                held.trainers, held.trainerPrices, held.misses, areas, held.costs, held.learned =
                (pause and Parse or Share.Parse)(text, pause)
            KeepNames(held, nil, areas, pause)
        end
        if held.damaged then return end
        local ours, foreign = Language(held.locale) == Language(GetLocale()), false
        for npc, c in pairs(held.counts or {}) do
            if peer.counts[npc] == nil then peer.counts[npc] = c end
        end
        for kind, book in pairs(held.gather or {}) do
            local mine = peer.gather[kind]
            for id, e in pairs(mine and book or {}) do
                if mine[id] == nil then
                    mine[id] = e
                    if not ours then e.n = nil end
                elseif ours and e.n and not mine[id].n then
                    mine[id].n, foreign = e.n, true
                end
            end
        end
        KeepKinds(peer, held, ours, pause)
        for id, q in pairs(held.quests or {}) do
            if peer.quests[id] == nil then
                peer.quests[id] = q
                if not ours then q.n = nil end
            end
        end
        if not ours then return end
        for npc, e in pairs(peer.npcs) do
            local old = not e.n and held.npcs and held.npcs[npc]
            if type(old) == "string" then old = CS.ReadNpc(old) end
            if old then e.n, e.z, foreign = old.n, Zones(e.z, old.z), true end
            if pause then pause() end
        end
        for id, q in pairs(peer.quests) do q.n = q.n or held.quests and held.quests[id] and held.quests[id].n end
        for id, e in pairs(peer.learned or {}) do
            local old = not e.n and held.learned and held.learned[id]
            if old then e.n, e.z = old.n, Zones(e.z, old.z) end
        end
        if not foreign then return end
        for _, book in ipairs({ "objects", "fish" }) do
            for id, zones in pairs(peer[book] or {}) do peer[book][id] = Zones(zones, held[book] and held[book][id]) end
            if pause then pause() end
        end
    end

    -- With the install, an arriving copy: names known to be wrong are left out (see Share.DropWrongNames)
    function ReadPeer(text, peer, pause, install)
        local areas, falseIds
        peer.counts, peer.prices, peer.objects, peer.objectPins, peer.npcs, peer.gather, peer.quests, peer.proven,
            peer.fish, peer.locale, peer.trainers, peer.trainerPrices, peer.misses, areas, peer.costs, peer.learned, falseIds =
            (pause and Parse or Share.Parse)(text, pause)
        -- one that arrived in pieces was checked then
        peer.damaged = falseIds or not peer.sound and Damaged(text) or nil
        peer.sound = nil
        KeepNames(peer, nil, areas, pause)
        if install and install ~= CS.data.install then Fill(peer, install, pause) end
        for id, e in pairs(install and peer.gather.g or {}) do
            if e.n and CS:IsWrongObjectName(id, e.n) then e.n = nil end
        end
        if install then CS:DropSpellNamed(peer) end
        return (pause and PackPeer or Share.PackPeer)(peer, pause)
    end
end

-- Takes the ids no real record has out of a whole copy saved while any number was taken: such a copy is damaged, and the
-- rest of it stays until another one of that player comes
function Share.DropFalseIds(peer)
    local found = false
    local function Clean(book, wide, items)
        for id in pairs(book or {}) do
            if not CS.IsRealId(id, wide) and not (items and id == CLAM_CORPSES) then book[id], found = nil, true end
        end
        return book or {}
    end
    local function Pins(book)
        for _, e in pairs(book) do
            if e.p and not CS.IsRealId(e.p[1]) then e.p, found = nil, true end
        end
    end
    for _, c in pairs(Clean(peer.counts)) do Clean(c.items, false, true) end
    for kind, book in pairs(peer.gather or {}) do
        for _, e in pairs(Clean(book, kind == "g")) do Clean(e.i) end
    end
    for item, text in pairs(Clean(peer.prices)) do
        local vendors, before = CS.ReadPrices(text), found
        found = false
        Clean(vendors)
        if found then peer.prices[item] = next(vendors) and PriceListText(vendors) or nil end
        found = found or before
    end
    for _, vendors in pairs(Clean(peer.costs)) do
        for npc, cost in pairs(Clean(vendors)) do
            for i = 2, #cost, 3 do
                if not CS.IsRealId(cost[i]) then vendors[npc], found = nil, true end
            end
        end
    end
    for _, kind in ipairs({ "trainers", "trainerPrices" }) do
        for _, book in pairs(Clean(peer[kind])) do Clean(book, true) end
    end
    for _, q in pairs(Clean(peer.quests)) do
        Clean(q.i)
        if q.o and not CS.IsRealId(q.o, true) then q.o, found = nil, true end
    end
    for id, pin in pairs(Clean(peer.objectPins, true)) do
        if not CS.IsRealId(pin[1]) then peer.objectPins[id], found = nil, true end
    end
    Clean(peer.objects, true)
    Clean(peer.proven, true)
    Clean(peer.fish)
    for npc, e in pairs(Clean(peer.npcs)) do
        local map = type(e) == "string" and e:match("^[^,]*,[^,]*,[^,]*,@(%d+):")
        if map and not CS.IsRealId(tonumber(map)) then peer.npcs[npc], found = e:gsub("@[%d:]*", "@", 1), true end
    end
    Pins(Clean(peer.learned, true))
    if found then peer.damaged = true end
end

-- A whole copy we hold, saved before its names were checked: zones in our language, a creature's or node's name left in
-- another one gone, and whether it is damaged (see Damaged)
function Share.RereadNames(peer)
    local entries = { "" }
    for npc, text in pairs(peer.npcs or {}) do
        entries[#entries + 1] = "n" .. npc .. "," .. text
        peer.npcs[npc] = CS.ReadNpc(text)
    end
    for npc, c in pairs(peer.counts or {}) do entries[#entries + 1] = npc .. "," .. (c.opened or 0) end
    peer.damaged = peer.damaged or Damaged(table.concat(entries, ";")) or nil
    -- one saved without its language came before that was sent: its names were checked then
    peer.locale = peer.locale or GetLocale()
    KeepNames(peer)
    for npc, e in pairs(peer.npcs or {}) do peer.npcs[npc] = NpcText(e) end
end

-- A copy's text without the recipes a class trainer's spells were taken for (see CS:SpellNamed), and their proof
function Share.WithoutSpellNamed(text)
    local wrong, all = {}, {}
    for npc, list in (";" .. text):gmatch(";t(%d+),([^;]*)") do
        local book = {}
        for id in ("," .. list):gmatch(",(%d+):") do book[tonumber(id)] = 0 end
        wrong[npc] = CS:SpellNamed(book)
        for id in pairs(wrong[npc] or {}) do all[id] = true end
    end
    if not next(wrong) then return text end
    local out = {}
    for entry in text:gmatch("[^;]+") do
        local kind, npc, list = entry:match("^([tp])(%d+),(.*)$")
        local gone = wrong[npc]
        if not kind then
            kind, list = entry:match("^(pr),(.*)$")
            gone, npc = kind and all, ""
        end
        if gone then
            local kept = {}
            for field in list:gmatch("[^,]+") do
                if not gone[tonumber(field:match("^%d+"))] then kept[#kept + 1] = field end
            end
            entry = #kept > 0 and kind .. npc .. "," .. table.concat(kept, ",") or nil
        end
        out[#out + 1] = entry
    end
    return table.concat(out, ";")
end

-- A copy's text without the object names known to be wrong, and the game's "Unknown" for creatures
function Share.WithoutWrongNames(text)
    text = (";" .. text):gsub("(;g(%d+),%a*,%d+,)([^,;]*)", function(head, id, name)
        name = Unescape(name)
        if name and CS:IsWrongObjectName(tonumber(id), name) then return head end
    end)
    text = text:gsub("(;n%d+,)([^,;]*)", function(head, name)
        if not CS.RealName(Unescape(name)) then return head end
    end)
    return text:sub(2)
end

-- for the other Share files
private.CHUNK, private.RELAY_MAX_TEXT, private.RELAY_MAX_PARTS = CHUNK, RELAY_MAX_TEXT, RELAY_MAX_PARTS
private.Deflate, private.Pack, private.Unpack, private.ScanAreas = Deflate, Pack, Unpack, ScanAreas
private.SerializeSource, private.KeepNames, private.Bytes, private.ReadPeer = SerializeSource, KeepNames, Bytes, ReadPeer
private.Sorted = Sorted
